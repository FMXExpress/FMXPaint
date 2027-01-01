unit ImgPsdText;

(*
  FMXPaint - Photoshop type layers (the 'TySh' block) <-> live text
  objects (ImgTextLayer).

  TySh: u16 version (1), 6 big-endian doubles (the transform xx, xy, yx,
  yy, tx, ty), u16 text version (50), u32 descriptor version (16), the
  text descriptor ('Txt ' the text, 'AntA' anti-aliasing, 'bounds',
  'boundingBox', 'EngineData' the text engine's data, ...), u16 warp
  version (1), u32 descriptor version (16), the warp descriptor
  ('warpStyle' ...), then 16 bytes Photoshop leaves at 0 here.

  Reading (PsdTextAfterRead, run by ImgPsd after a file was read): every
  object with a TySh block becomes a TImgTextObject. Its model comes from
  the EngineData: the text (Editor/Text), the character runs (StyleRun:
  RunArray / RunLengthArray over the normal style sheet of the
  ResourceDict; fonts by index into its FontSet), the paragraph runs
  (ParagraphRun over the normal paragraph sheet), point or box text and
  the box (Rendered/Shapes/.../Photoshop: ShapeType, BoxBounds) and the
  anti-aliasing; the transform comes from the block and warp from the
  warp descriptor. The pixels stay Photoshop's until the text is edited.

  textplus: the kerning of each run (AutoKerning: the font's pairs or
  none; Kerning: manual kerning) and the warp's style, bend (warpValue),
  distortions (warpPerspective, warpPerspectiveOther) and orientation
  (warpRotate) are read and written; so is the warp box after the warp
  descriptor (four big-endian 32-bit floats: left, top, right, bottom of
  the text's bounds, zero when not warped). Optical kerning is written as
  AutoKerning true (the classic EngineData has no optical flag).

  Writing (PsdTextBeforeWrite, run by ImgPsd before a file is written):
    - unchanged objects keep their original TySh bytes;
    - moved but not edited ones get the new translation only;
    - edited ones get a TySh rebuilt from the original: the EngineData
      tree with the new text, runs, paragraph runs, fonts and box, and
      the descriptor's text, bounds and transform; every other key is
      kept as it was;
    - text objects made in FMXPaint get a new TySh (built from scratch,
      in the layout of the files Photoshop writes).
  Objects whose pixels were changed by other tools ("stale") are left
  alone: ImgPsd then writes them as pixel layers.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgEngineData, ImgTextLayer;

type
  TPsdTySh = record
    Ok: Boolean;
    D: TBytes;             (* the block's bytes *)
    TextDescOfs, TextDescEnd: Integer;
    Items: TPsdDescItems;  (* of the text descriptor *)
    WarpDescOfs, WarpDescEnd: Integer;
    WarpItems: TPsdDescItems;
  end;

function PsdParseTySh(const D: TBytes; Ofs, Len: Integer): TPsdTySh;
(* the EngineData tree of a parsed block (caller frees), nil if none *)
function PsdTyShEngine(const T: TPsdTySh): TEdNode;
(* builds the model; False when the block cannot be read *)
function PsdTyShToModel(const T: TPsdTySh; out M: TTxModel): Boolean;
(* a new TySh for the model: from Orig (Ok) or from scratch *)
function PsdBuildTySh(const Orig: TPsdTySh; M: TTxModel): TBytes;
(* the EngineData tree updated for the model (Root is changed) *)
procedure PsdApplyModelToEngine(Root: TEdNode; M: TTxModel);
(* a new EngineData tree for the model *)
function PsdNewEngine(M: TTxModel): TEdNode;

(* PostScript font names <-> family and style *)
procedure PsdFontNameToFamily(const PsName: string; out Family: string; out Bold, Italic: Boolean);
function PsdFamilyToFontName(const Family: string; Bold, Italic: Boolean): string;

(* the TySh block kept in Obj.PsdKeep: Ofs / Len in it; False if none *)
function PsdKeptTySh(Obj: TImgObject; out Ofs, Len: Integer): Boolean;
(* the hooks ImgPsd calls *)
procedure PsdTextAfterRead(Doc: TImgDocument);
procedure PsdTextBeforeWrite(Doc: TImgDocument);
(* brings the object's kept TySh in step with its model (see above) *)
procedure PsdTextUpdateKeep(T: TImgTextObject);
(* text18: the TySh's TextIndex (its object in the Txt2 block), -1 if none *)
function PsdTyShTextIndex(const Ty: TPsdTySh): Integer;

implementation

uses
  ImgPsd, ImgPsdLayers, ImgTextWarp, ImgTextShape,
  ImgPsdTxt2; (* text18 *)

(* ---------------- helpers ---------------- *)

function BE16(const D: TBytes; P: Integer): Integer;
begin
  if P + 2 > Length(D) then Result := 0 else Result := (D[P] shl 8) or D[P + 1];
end;

procedure Put32(var O: TBytes; var N: Integer; V: Cardinal);
begin
  if N + 4 > Length(O) then SetLength(O, N * 2 + 64);
  O[N] := (V shr 24) and $FF;
  O[N + 1] := (V shr 16) and $FF;
  O[N + 2] := (V shr 8) and $FF;
  O[N + 3] := V and $FF;
  Inc(N, 4);
end;

procedure PutBytes(var O: TBytes; var N: Integer; const B: TBytes);
begin
  if Length(B) = 0 then Exit;
  if N + Length(B) > Length(O) then SetLength(O, N + Length(B) + 1024);
  Move(B[0], O[N], Length(B));
  Inc(N, Length(B));
end;

procedure Put16(var O: TBytes; var N: Integer; V: Integer);
begin
  if N + 2 > Length(O) then SetLength(O, N * 2 + 64);
  O[N] := (V shr 8) and $FF;
  O[N + 1] := V and $FF;
  Inc(N, 2);
end;

procedure PutDouble(var O: TBytes; var N: Integer; V: Double);
begin
  if N + 8 > Length(O) then SetLength(O, N * 2 + 64);
  EdPutBEDouble(O, N, V);
  Inc(N, 8);
end;

procedure PutKey4(var O: TBytes; var N: Integer; const K: string);
var
  I: Integer;
begin
  if N + 4 > Length(O) then SetLength(O, N * 2 + 64);
  for I := 1 to 4 do O[N + I - 1] := Ord(K[I]);
  Inc(N, 4);
end;

(* an id: 0 + 4 chars, or the length and the long key *)
procedure PutId(var O: TBytes; var N: Integer; const K: string);
var
  I: Integer;
begin
  if Length(K) = 4 then
  begin
    Put32(O, N, 0);
    PutKey4(O, N, K);
  end
  else
  begin
    Put32(O, N, Length(K));
    if N + Length(K) > Length(O) then SetLength(O, N + Length(K) + 64);
    for I := 1 to Length(K) do O[N + I - 1] := Ord(K[I]);
    Inc(N, Length(K));
  end;
end;

procedure PutUni(var O: TBytes; var N: Integer; const S: UnicodeString);
var
  I: Integer;
begin
  Put32(O, N, Length(S));
  for I := 1 to Length(S) do Put16(O, N, Ord(S[I]));
end;

(* ---------------- parsing ---------------- *)

function PsdParseTySh(const D: TBytes; Ofs, Len: Integer): TPsdTySh;
var
  P, E: Integer;
begin
  Result.Ok := False;
  SetLength(Result.D, 0);
  if (Ofs < 0) or (Len < 70) or (Ofs + Len > Length(D)) then Exit;
  Result.D := Copy(D, Ofs, Len);
  E := Len;
  if BE16(Result.D, 0) <> 1 then Exit;
  P := 2 + 48;
  if BE16(Result.D, P) <> 50 then Exit;
  Inc(P, 2);
  if EdBE32(Result.D, P) <> 16 then Exit;
  Inc(P, 4);
  Result.TextDescOfs := P;
  P := PsdDescScan(Result.D, P, E, Result.Items);
  if P < 0 then Exit;
  Result.TextDescEnd := P;
  Result.WarpDescOfs := -1;
  Result.WarpDescEnd := -1;
  if (P + 6 <= E) and (BE16(Result.D, P) = 1) and (EdBE32(Result.D, P + 2) = 16) then
  begin
    Result.WarpDescOfs := P + 6;
    P := PsdDescScan(Result.D, P + 6, E, Result.WarpItems);
    if P >= 0 then Result.WarpDescEnd := P
    else Result.WarpDescOfs := -1;
  end;
  Result.Ok := True;
end;

function PsdTyShEngine(const T: TPsdTySh): TEdNode;
var
  I: Integer;
begin
  Result := nil;
  if not T.Ok then Exit;
  I := PsdDescItemIndex(T.Items, 'EngineData');
  if (I < 0) or (T.Items[I].TypeKey <> 'tdta') then Exit;
  Result := EdParse(T.D, T.Items[I].Ofs + 4, Integer(EdBE32(T.D, T.Items[I].Ofs)));
end;

(* ---------------- fonts ---------------- *)

function SpaceCamel(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    if (I > 1) and (S[I] >= 'A') and (S[I] <= 'Z') and (S[I - 1] >= 'a') and (S[I - 1] <= 'z') then
      Result := Result + ' ';
    Result := Result + S[I];
  end;
end;

function EndsWith(const S, Suffix: string): Boolean;
begin
  Result := (Length(S) > Length(Suffix)) and (Copy(S, Length(S) - Length(Suffix) + 1, MaxInt) = Suffix);
end;

procedure PsdFontNameToFamily(const PsName: string; out Family: string; out Bold, Italic: Boolean);
var
  Base, Style: string;
  K: Integer;
  LS: string;
begin
  K := Pos('-', PsName);
  if K > 0 then
  begin
    Base := Copy(PsName, 1, K - 1);
    Style := Copy(PsName, K + 1, MaxInt);
  end
  else
  begin
    Base := PsName;
    Style := '';
  end;
  LS := LowerCase(Style);
  Bold := (Pos('bold', LS) > 0) or (Pos('black', LS) > 0) or (Pos('heavy', LS) > 0) or
    (Pos('semibold', LS) > 0) or (Pos('demi', LS) > 0);
  Italic := (Pos('italic', LS) > 0) or (Pos('oblique', LS) > 0) or EndsWith(Style, 'It');
  if EndsWith(Base, 'PSMT') then Base := Copy(Base, 1, Length(Base) - 4)
  else if EndsWith(Base, 'PS') then Base := Copy(Base, 1, Length(Base) - 2)
  else if EndsWith(Base, 'MT') then Base := Copy(Base, 1, Length(Base) - 2);
  if Base = 'TimesNewRoman' then Family := 'Times New Roman'
  else if Base = 'CourierNew' then Family := 'Courier New'
  else if Base = 'Courier' then Family := 'Courier New'
  else if Base = 'Helvetica' then Family := 'Arial'
  else if Base = 'ComicSansMS' then Family := 'Comic Sans MS'
  else if Base = 'TrebuchetMS' then Family := 'Trebuchet MS'
  else Family := SpaceCamel(Base);
  if Family = '' then Family := 'Arial';
end;

function PsdFamilyToFontName(const Family: string; Bold, Italic: Boolean): string;
var
  Base: string;
  I: Integer;
begin
  Base := '';
  for I := 1 to Length(Family) do
    if Family[I] <> ' ' then Base := Base + Family[I];
  if SameText(Family, 'Arial') or SameText(Family, 'Times New Roman') or SameText(Family, 'Courier New') then
  begin
    if SameText(Family, 'Arial') then Base := 'Arial'
    else if SameText(Family, 'Times New Roman') then Base := 'TimesNewRomanPS'
    else Base := 'CourierNewPS';
    if Bold and Italic then Result := Base + '-BoldItalicMT'
    else if Bold then Result := Base + '-BoldMT'
    else if Italic then Result := Base + '-ItalicMT'
    else Result := Base + 'MT';
    Exit;
  end;
  if Bold and Italic then Result := Base + '-BoldItalic'
  else if Bold then Result := Base + '-Bold'
  else if Italic then Result := Base + '-Italic'
  else Result := Base + '-Regular';
end;

(* ---------------- EngineData -> model ---------------- *)

function ColorFromNode(N: TEdNode; const Def: TPixel): TPixel;
var
  V: TEdNode;
  A, R, G, B: Double;
begin
  Result := Def;
  if N = nil then Exit;
  V := N.Get('Values');
  if (V = nil) or (V.Kind <> ekArray) then Exit;
  if V.Count >= 4 then
  begin
    A := V[0].Num;
    R := V[1].Num;
    G := V[2].Num;
    B := V[3].Num;
  end
  else if V.Count >= 2 then
  begin
    A := V[0].Num;
    R := V[1].Num;
    G := R;
    B := R;
  end
  else Exit;
  Result := MakePixel(EnsureRange(Round(R * 255), 0, 255), EnsureRange(Round(G * 255), 0, 255),
    EnsureRange(Round(B * 255), 0, 255), EnsureRange(Round(A * 255), 0, 255));
end;

function FontNameAt(RD: TEdNode; Index: Integer): string;
var
  FS, F: TEdNode;
begin
  Result := '';
  FS := RD.Get('FontSet');
  if (FS = nil) or (FS.Kind <> ekArray) then Exit;
  F := FS[Index];
  if F <> nil then Result := TxStr(F.StrOf('Name', ''));
end;

(* the style of one style-sheet data dict over Base *)
function StyleFromSheet(SSD: TEdNode; RD: TEdNode; const Base: TTxStyle; BaseFauxB, BaseFauxI: Boolean): TTxStyle;
var
  B, I: Boolean;
  Fam: string;
  K: Integer;
begin
  Result := Base;
  if SSD = nil then Exit;
  K := SSD.IntOf('Font', -1);
  if K >= 0 then
  begin
    Result.PsName := FontNameAt(RD, K);
    if Result.PsName <> '' then
    begin
      PsdFontNameToFamily(Result.PsName, Fam, B, I);
      Result.Family := Fam;
      Result.Bold := B;
      Result.Italic := I;
    end;
  end;
  if SSD.BoolOf('FauxBold', BaseFauxB) then Result.Bold := True;
  if SSD.BoolOf('FauxItalic', BaseFauxI) then Result.Italic := True;
  Result.Size := SSD.NumOf('FontSize', Result.Size);
  Result.AutoLeading := SSD.BoolOf('AutoLeading', Result.AutoLeading);
  Result.Leading := SSD.NumOf('Leading', Result.Leading);
  Result.Tracking := SSD.IntOf('Tracking', Result.Tracking);
  Result.BaselineShift := SSD.NumOf('BaselineShift', Result.BaselineShift);
  Result.Underline := SSD.BoolOf('Underline', Result.Underline);
  Result.Strike := SSD.BoolOf('Strikethrough', Result.Strike);
  Result.Caps := TTxCaps(EnsureRange(SSD.IntOf('FontCaps', Ord(Result.Caps)), 0, 2));
  Result.HScale := SSD.NumOf('HorizontalScale', Result.HScale);
  Result.VScale := SSD.NumOf('VerticalScale', Result.VScale);
  Result.Color := ColorFromNode(SSD.Get('FillColor'), Result.Color);
  (* textplus: kerning *)
  if SSD.Get('AutoKerning') <> nil then
  begin
    if SSD.BoolOf('AutoKerning', True) then
    begin
      if Result.KernMode = tkNone then Result.KernMode := tkMetrics;
    end
    else Result.KernMode := tkNone;
  end;
  Result.Kern := SSD.IntOf('Kerning', Result.Kern);
  (* ---- text15: Ligatures, DLigatures (discretionary; AlternateLigatures
     in later engine data) ---- *)
  Result.Ligatures := SSD.BoolOf('Ligatures', Result.Ligatures);
  Result.DLigatures := SSD.BoolOf('DLigatures', Result.DLigatures);
  if SSD.Get('AlternateLigatures') <> nil then
    Result.DLigatures := Result.DLigatures or SSD.BoolOf('AlternateLigatures', False);
  (* ---- end text15 ---- *)
  (* text16: the language, as an OpenType language tag *)
  if SSD.Get('Language') <> nil then Result.Lang := TxsPsdLangTag(SSD.IntOf('Language', 0));
end;

function ParaFromProps(Pr: TEdNode; const Base: TTxPara): TTxPara;
begin
  Result := Base;
  if Pr = nil then Exit;
  Result.Align := TTxJustify(EnsureRange(Pr.IntOf('Justification', Ord(Base.Align)), 0, 6));
  Result.FirstIndent := Pr.NumOf('FirstLineIndent', Base.FirstIndent);
  Result.StartIndent := Pr.NumOf('StartIndent', Base.StartIndent);
  Result.EndIndent := Pr.NumOf('EndIndent', Base.EndIndent);
  Result.SpaceBefore := Pr.NumOf('SpaceBefore', Base.SpaceBefore);
  Result.SpaceAfter := Pr.NumOf('SpaceAfter', Base.SpaceAfter);
  Result.AutoLeadFactor := Pr.NumOf('AutoLeading', Base.AutoLeadFactor);
end;

function NormalSheet(RD: TEdNode; out FauxB, FauxI: Boolean): TTxStyle;
var
  Sets, S: TEdNode;
  K: Integer;
  Z: TTxStyle;
begin
  Z := DefaultTxStyle;
  Z.Size := 12;
  FauxB := False;
  FauxI := False;
  Result := Z;
  if RD = nil then Exit;
  K := RD.IntOf('TheNormalStyleSheet', 0);
  Sets := RD.Get('StyleSheetSet');
  if (Sets = nil) or (Sets.Kind <> ekArray) then Exit;
  S := Sets[K];
  if S = nil then S := Sets[0];
  if S = nil then Exit;
  S := S.Get('StyleSheetData');
  if S = nil then Exit;
  Result := StyleFromSheet(S, RD, Z, False, False);
  FauxB := S.BoolOf('FauxBold', False);
  FauxI := S.BoolOf('FauxItalic', False);
end;

function NormalPara(RD: TEdNode): TTxPara;
var
  Sets, S: TEdNode;
  K: Integer;
begin
  Result := DefaultTxPara;
  if RD = nil then Exit;
  K := RD.IntOf('TheNormalParagraphSheet', 0);
  Sets := RD.Get('ParagraphSheetSet');
  if (Sets = nil) or (Sets.Kind <> ekArray) then Exit;
  S := Sets[K];
  if S = nil then S := Sets[0];
  if S = nil then Exit;
  Result := ParaFromProps(S.Get('Properties'), Result);
end;

function EngineAA(V: Integer): TTxAntiAlias;
begin
  case V of
    0: Result := taNone;
    1: Result := taCrisp;
    2: Result := taStrong;
    4: Result := taSharp;
  else
    Result := taSmooth;
  end;
end;

function AAToEngine(A: TTxAntiAlias): Integer;
begin
  case A of
    taNone: Result := 0;
    taCrisp: Result := 1;
    taStrong: Result := 2;
    taSharp: Result := 4;
  else
    Result := 3;
  end;
end;

function DescAA(const S: string): TTxAntiAlias;
begin
  if S = 'Anno' then Result := taNone
  else if S = 'AnCr' then Result := taCrisp
  else if S = 'AnSt' then Result := taStrong
  else if S = 'antiAliasSharp' then Result := taSharp
  else Result := taSmooth;
end;

function PsdTyShToModel(const T: TPsdTySh; out M: TTxModel): Boolean;
var
  Root, ED, RD, SR, RA, RL, PR, PA, PL, Shp, Bb, N: TEdNode;
  I, K, P, Start, Stop, Pos0, AAv: Integer;
  Base, St: TTxStyle;
  BasePara: TTxPara;
  FauxB, FauxI: Boolean;
  Lens: array of Integer;
  Txt: UnicodeString;
  W: string;
begin
  Result := False;
  M := nil;
  if not T.Ok then Exit;
  Root := PsdTyShEngine(T);
  if Root = nil then Exit;
  try
    ED := Root.Get('EngineDict');
    RD := Root.Get('ResourceDict');
    if RD = nil then RD := Root.Get('DocumentResources');
    if ED = nil then Exit;
    M := TTxModel.Create;
    (* text *)
    Txt := ED.Path('Editor').StrOf('Text', '');
    if (Length(Txt) > 0) and (Txt[Length(Txt)] = #13) then SetLength(Txt, Length(Txt) - 1);
    for I := 1 to Length(Txt) do
      if Txt[I] = #3 then Txt[I] := TxLineBreak; (* text4: a forced line break, not a paragraph *)
    M.Text := Txt;
    (* character runs *)
    Base := NormalSheet(RD, FauxB, FauxI);
    SetLength(M.Runs, 0);
    SR := ED.Get('StyleRun');
    RA := SR.Get('RunArray');
    RL := SR.Get('RunLengthArray');
    if (RA <> nil) and (RL <> nil) and (RA.Kind = ekArray) and (RL.Kind = ekArray) then
      for I := 0 to Min(RA.Count, RL.Count) - 1 do
      begin
        St := StyleFromSheet(RA[I].Path('StyleSheet/StyleSheetData'), RD, Base, FauxB, FauxI);
        SetLength(M.Runs, Length(M.Runs) + 1);
        M.Runs[High(M.Runs)].Len := Round(RL[I].Num);
        M.Runs[High(M.Runs)].Style := St;
      end;
    if Length(M.Runs) = 0 then
    begin
      SetLength(M.Runs, 1);
      M.Runs[0].Len := Length(Txt);
      M.Runs[0].Style := Base;
    end;
    (* paragraphs: the run covering each paragraph's start *)
    SetLength(M.Paras, 0);
    BasePara := NormalPara(RD);
    PR := ED.Get('ParagraphRun');
    PA := PR.Get('RunArray');
    PL := PR.Get('RunLengthArray');
    M.Normalize;
    SetLength(Lens, 0);
    if (PA <> nil) and (PL <> nil) and (PA.Kind = ekArray) and (PL.Kind = ekArray) then
    begin
      SetLength(Lens, Min(PA.Count, PL.Count));
      for I := 0 to High(Lens) do Lens[I] := Round(PL[I].Num);
    end;
    SetLength(M.Paras, M.ParaCount);
    for P := 0 to M.ParaCount - 1 do
    begin
      M.ParaRange(P, Start, Stop);
      K := 0;
      Pos0 := 0;
      while (K < High(Lens)) and (Start >= Pos0 + Lens[K]) do
      begin
        Inc(Pos0, Lens[K]);
        Inc(K);
      end;
      if Length(Lens) > 0 then
        M.Paras[P] := ParaFromProps(PA[K].Path('ParagraphSheet/Properties'), BasePara)
      else
        M.Paras[P] := BasePara;
    end;
    (* point / box *)
    Shp := ED.Path('Rendered/Shapes/Children/0');
    N := nil;
    if Shp <> nil then N := Shp.Path('Cookie/Photoshop');
    if (N <> nil) and (N.IntOf('ShapeType', 0) = 1) then
    begin
      Bb := N.Get('BoxBounds');
      if (Bb <> nil) and (Bb.Kind = ekArray) and (Bb.Count >= 4) then
      begin
        M.IsBox := True;
        M.BoxL := Bb[0].Num;
        M.BoxT := Bb[1].Num;
        M.BoxR := Bb[2].Num;
        M.BoxB := Bb[3].Num;
      end;
    end;
    (* anti-aliasing *)
    AAv := ED.IntOf('AntiAlias', -1);
    if AAv >= 0 then M.AntiAlias := EngineAA(AAv)
    else
    begin
      K := PsdDescItemIndex(T.Items, 'AntA');
      if K >= 0 then M.AntiAlias := DescAA(PsdDescEnum(T.D, T.Items[K]));
    end;
    (* transform *)
    M.XX := EdBEDouble(T.D, 2);
    M.XY := EdBEDouble(T.D, 10);
    M.YX := EdBEDouble(T.D, 18);
    M.YY := EdBEDouble(T.D, 26);
    M.TX := EdBEDouble(T.D, 34);
    M.TY := EdBEDouble(T.D, 42);
    if (M.XX = 0) and (M.XY = 0) and (M.YX = 0) and (M.YY = 0) then
    begin
      M.XX := 1;
      M.YY := 1;
    end;
    (* warp *)
    K := PsdDescItemIndex(T.WarpItems, 'warpStyle');
    if K >= 0 then
    begin
      W := PsdDescEnum(T.D, T.WarpItems[K]);
      M.WarpStyle := W;
      M.Warped := (W <> '') and (W <> 'warpNone');
      (* textplus *)
      K := PsdDescItemIndex(T.WarpItems, 'warpValue');
      if (K >= 0) and (T.WarpItems[K].TypeKey = 'doub') then M.WarpBend := PsdDescDoub(T.D, T.WarpItems[K]);
      K := PsdDescItemIndex(T.WarpItems, 'warpPerspective');
      if (K >= 0) and (T.WarpItems[K].TypeKey = 'doub') then M.WarpHDist := PsdDescDoub(T.D, T.WarpItems[K]);
      K := PsdDescItemIndex(T.WarpItems, 'warpPerspectiveOther');
      if (K >= 0) and (T.WarpItems[K].TypeKey = 'doub') then M.WarpVDist := PsdDescDoub(T.D, T.WarpItems[K]);
      K := PsdDescItemIndex(T.WarpItems, 'warpRotate');
      if K >= 0 then M.WarpVertical := PsdDescEnum(T.D, T.WarpItems[K]) = 'Vrtc';
    end;
    M.Normalize;
    Result := True;
  finally
    Root.Free;
    if not Result then FreeAndNil(M);
  end;
end;

(* ---------------- model -> EngineData ---------------- *)

(* text4: the text as Photoshop stores it: paragraphs end with CR (#13),
   forced line breaks are U+0003 *)
function PsdTextOf(M: TTxModel): UnicodeString;
var
  I: Integer;
begin
  Result := M.Text;
  for I := 1 to Length(Result) do
    if Result[I] = TxLineBreak then Result[I] := #3;
end;

function FontIndexFor(Root: TEdNode; const PsName: string): Integer;
var
  RD, DR, FS, F: TEdNode;
  I: Integer;

  procedure AddTo(Res: TEdNode);
  var
    L, E: TEdNode;
  begin
    if Res = nil then Exit;
    L := Res.Get('FontSet');
    if L = nil then L := Res.Put('FontSet', EdArray);
    E := EdDict;
    E.SetStr('Name', TxUni(PsName));
    E.SetInt('Script', 0);
    E.SetInt('FontType', 1);
    E.SetInt('Synthetic', 0);
    L.Add(E);
  end;

begin
  RD := Root.Get('ResourceDict');
  DR := Root.Get('DocumentResources');
  if RD = nil then RD := DR;
  if RD = nil then RD := Root.Put('ResourceDict', EdDict);
  FS := RD.Get('FontSet');
  if FS <> nil then
    for I := 0 to FS.Count - 1 do
    begin
      F := FS[I];
      if (F <> nil) and (TxStr(F.StrOf('Name', '')) = PsName) then
      begin
        Result := I;
        Exit;
      end;
    end;
  if FS = nil then Result := 0 else Result := FS.Count;
  AddTo(RD);
  if (DR <> nil) and (DR <> RD) then AddTo(DR);
end;

procedure SetColorNode(SSD: TEdNode; const Key: string; const C: TPixel);
var
  N: TEdNode;
begin
  N := EdDict;
  N.SetInt('Type', 1);
  N.SetNumArray('Values', [C.A / 255, C.R / 255, C.G / 255, C.B / 255]);
  SSD.Put(Key, N);
end;

function SameColorNode(N: TEdNode; const C: TPixel): Boolean;
var
  P: TPixel;
begin
  Result := False;
  if N = nil then Exit;
  P := ColorFromNode(N, MakePixel(0, 0, 0, 0));
  Result := (P.R = C.R) and (P.G = C.G) and (P.B = C.B) and (P.A = C.A);
end;

procedure WriteStyle(Root, SSD: TEdNode; const S: TTxStyle; Orig: TEdNode);
var
  Ps, Fam: string;
  B, I: Boolean;
  LangN: Integer; (* text18 *)
begin
  Ps := S.PsName;
  if Ps = '' then Ps := PsdFamilyToFontName(S.Family, S.Bold, S.Italic);
  SSD.SetInt('Font', FontIndexFor(Root, Ps));
  PsdFontNameToFamily(Ps, Fam, B, I);
  (* the face does not carry the style: Photoshop's faux styles *)
  SSD.SetBool('FauxBold', S.Bold and not B);
  SSD.SetBool('FauxItalic', S.Italic and not I);
  SSD.SetNum('FontSize', S.Size);
  SSD.SetBool('AutoLeading', S.AutoLeading);
  SSD.SetNum('Leading', S.Leading);
  SSD.SetInt('Tracking', S.Tracking);
  SSD.SetNum('BaselineShift', S.BaselineShift);
  SSD.SetInt('FontCaps', Ord(S.Caps));
  SSD.SetBool('Underline', S.Underline);
  SSD.SetBool('Strikethrough', S.Strike);
  SSD.SetNum('HorizontalScale', S.HScale);
  SSD.SetNum('VerticalScale', S.VScale);
  SSD.SetBool('AutoKerning', S.KernMode <> tkNone); (* textplus *)
  SSD.SetInt('Kerning', S.Kern);
  (* text15 *)
  SSD.SetBool('Ligatures', S.Ligatures);
  SSD.SetBool('DLigatures', S.DLigatures);
  (* text16: the language where Photoshop has a number for it and the
     original's is another; text18: a language without one (Chinese,
     Japanese, Estonian, Thai...) as 0, as Photoshop writes it (the
     language itself goes to the Txt2 block or to FMXPaint's own 'fxLn'
     block), and none as 0 over an original with a language *)
  LangN := TxsPsdLangIndex(S.Lang);
  if LangN < 0 then LangN := 0;
  if ((Orig = nil) and (S.Lang <> '')) or ((Orig <> nil) and
    (TxsPsdLangTag(Orig.IntOf('Language', 0)) <> TxsPsdLangTag(LangN))) then
    SSD.SetInt('Language', LangN);
  if (Orig = nil) or not SameColorNode(Orig.Get('FillColor'), S.Color) then
    SetColorNode(SSD, 'FillColor', S.Color);
end;

procedure WritePara(Pr: TEdNode; const P: TTxPara);
begin
  Pr.SetInt('Justification', Ord(P.Align));
  Pr.SetNum('FirstLineIndent', P.FirstIndent);
  Pr.SetNum('StartIndent', P.StartIndent);
  Pr.SetNum('EndIndent', P.EndIndent);
  Pr.SetNum('SpaceBefore', P.SpaceBefore);
  Pr.SetNum('SpaceAfter', P.SpaceAfter);
  Pr.SetNum('AutoLeading', P.AutoLeadFactor);
end;

(* the run of the old array that covers character Index *)
function OldRunAt(RA, RL: TEdNode; Index: Integer): TEdNode;
var
  I, P: Integer;
begin
  Result := nil;
  if (RA = nil) or (RL = nil) or (RA.Count = 0) then Exit;
  P := 0;
  for I := 0 to Min(RA.Count, RL.Count) - 1 do
  begin
    if Index < P + Round(RL[I].Num) then
    begin
      Result := RA[I];
      Exit;
    end;
    Inc(P, Round(RL[I].Num));
  end;
  Result := RA[RA.Count - 1];
end;

function EnsureDict(Parent: TEdNode; const Key: string): TEdNode;
begin
  Result := Parent.Get(Key);
  if (Result = nil) or (Result.Kind <> ekDict) then Result := Parent.Put(Key, EdDict);
end;

procedure PsdApplyModelToEngine(Root: TEdNode; M: TTxModel);
var
  ED, SR, PR, OldRA, OldRL, NewRA, NewRL, Run, SSD, Props, Shp, Ph, Base, Tmp: TEdNode;
  I, Pos0, Start, Stop, L: Integer;
begin
  M.Normalize;
  ED := EnsureDict(Root, 'EngineDict');
  EnsureDict(ED, 'Editor').SetStr('Text', PsdTextOf(M) + #13);
  (* character runs *)
  SR := EnsureDict(ED, 'StyleRun');
  OldRA := SR.Get('RunArray');
  OldRL := SR.Get('RunLengthArray');
  NewRA := EdArray;
  NewRL := EdArray;
  Pos0 := 0;
  for I := 0 to High(M.Runs) do
  begin
    Tmp := OldRunAt(OldRA, OldRL, Pos0);
    if Tmp <> nil then Run := Tmp.Clone else Run := EdDict;
    SSD := EnsureDict(EnsureDict(Run, 'StyleSheet'), 'StyleSheetData');
    if Tmp <> nil then
      WriteStyle(Root, SSD, M.Runs[I].Style, Tmp.Path('StyleSheet/StyleSheetData'))
    else
      WriteStyle(Root, SSD, M.Runs[I].Style, nil);
    NewRA.Add(Run);
    L := M.Runs[I].Len;
    if I = High(M.Runs) then Inc(L); (* the closing #13 *)
    NewRL.Add(EdInt(L));
    Inc(Pos0, M.Runs[I].Len);
  end;
  SR.Put('RunArray', NewRA);
  SR.Put('RunLengthArray', NewRL);
  (* paragraph runs *)
  PR := EnsureDict(ED, 'ParagraphRun');
  OldRA := PR.Get('RunArray');
  OldRL := PR.Get('RunLengthArray');
  NewRA := EdArray;
  NewRL := EdArray;
  for I := 0 to M.ParaCount - 1 do
  begin
    M.ParaRange(I, Start, Stop);
    Tmp := OldRunAt(OldRA, OldRL, Start);
    if Tmp <> nil then Run := Tmp.Clone else Run := EdDict;
    if Tmp = nil then
    begin
      Base := EnsureDict(Run, 'ParagraphSheet');
      Base.SetInt('DefaultStyleSheet', 0);
      Tmp := EnsureDict(Run, 'Adjustments');
      Tmp.SetNumArray('Axis', [1, 0, 1]);
      Tmp.SetNumArray('XY', [0, 0]);
    end;
    Props := EnsureDict(EnsureDict(Run, 'ParagraphSheet'), 'Properties');
    WritePara(Props, M.Paras[Min(I, High(M.Paras))]);
    NewRA.Add(Run);
    L := Stop - Start;
    if I = M.ParaCount - 1 then Inc(L);
    NewRL.Add(EdInt(L));
  end;
  PR.Put('RunArray', NewRA);
  PR.Put('RunLengthArray', NewRL);
  (* anti-aliasing *)
  if EngineAA(ED.IntOf('AntiAlias', 3)) <> M.AntiAlias then ED.SetInt('AntiAlias', AAToEngine(M.AntiAlias));
  (* point / box *)
  Shp := ED.Path('Rendered/Shapes/Children/0');
  if Shp <> nil then
  begin
    Ph := Shp.Path('Cookie/Photoshop');
    if M.IsBox then
    begin
      Shp.SetInt('ShapeType', 1);
      if Ph <> nil then
      begin
        Ph.SetInt('ShapeType', 1);
        Ph.Remove('PointBase');
        Ph.SetNumArray('BoxBounds', [M.BoxL, M.BoxT, M.BoxR, M.BoxB]);
        Base := Ph.Get('Base');
        if Base <> nil then Base.SetInt('ShapeType', 1);
      end;
    end
    else
    begin
      Shp.SetInt('ShapeType', 0);
      if Ph <> nil then
      begin
        Ph.SetInt('ShapeType', 0);
        Ph.Remove('BoxBounds');
        if Ph.Get('PointBase') = nil then Ph.SetNumArray('PointBase', [0, 0]);
        Base := Ph.Get('Base');
        if Base <> nil then Base.SetInt('ShapeType', 0);
      end;
    end;
  end;
end;

function NewSheetData: TEdNode;
var
  C: TEdNode;
begin
  Result := EdDict;
  Result.SetInt('Font', 0);
  Result.SetNum('FontSize', 12);
  Result.SetBool('FauxBold', False);
  Result.SetBool('FauxItalic', False);
  Result.SetBool('AutoLeading', True);
  Result.SetNum('Leading', 0);
  Result.SetNum('HorizontalScale', 1);
  Result.SetNum('VerticalScale', 1);
  Result.SetInt('Tracking', 0);
  Result.SetBool('AutoKerning', True);
  Result.SetInt('Kerning', 0);
  Result.SetNum('BaselineShift', 0);
  Result.SetInt('FontCaps', 0);
  Result.SetInt('FontBaseline', 0);
  Result.SetBool('Underline', False);
  Result.SetBool('Strikethrough', False);
  Result.SetBool('Ligatures', True);
  Result.SetBool('DLigatures', False);
  Result.SetInt('BaselineDirection', 2);
  Result.SetNum('Tsume', 0);
  Result.SetInt('StyleRunAlignment', 2);
  Result.SetInt('Language', 0);
  Result.SetBool('NoBreak', False);
  C := Result.Put('FillColor', EdDict);
  C.SetInt('Type', 1);
  C.SetNumArray('Values', [1, 0, 0, 0]);
  C := Result.Put('StrokeColor', EdDict);
  C.SetInt('Type', 1);
  C.SetNumArray('Values', [1, 0, 0, 0]);
  Result.SetBool('FillFlag', True);
  Result.SetBool('StrokeFlag', False);
  Result.SetBool('FillFirst', True);
  Result.SetInt('YUnderline', 1);
  Result.SetNum('OutlineWidth', 1);
  Result.SetInt('CharacterDirection', 0);
  Result.SetBool('HindiNumbers', False);
  Result.SetInt('Kashida', 1);
  Result.SetInt('DiacriticPos', 2);
end;

function NewParaProps: TEdNode;
begin
  Result := EdDict;
  Result.SetInt('Justification', 0);
  Result.SetNum('FirstLineIndent', 0);
  Result.SetNum('StartIndent', 0);
  Result.SetNum('EndIndent', 0);
  Result.SetNum('SpaceBefore', 0);
  Result.SetNum('SpaceAfter', 0);
  Result.SetBool('AutoHyphenate', True);
  Result.SetInt('HyphenatedWordSize', 6);
  Result.SetInt('PreHyphen', 2);
  Result.SetInt('PostHyphen', 2);
  Result.SetInt('ConsecutiveHyphens', 8);
  Result.SetNum('Zone', 36);
  Result.SetNumArray('WordSpacing', [0.8, 1, 1.33]);
  Result.SetNumArray('LetterSpacing', [0, 0, 0]);
  Result.SetNumArray('GlyphSpacing', [1, 1, 1]);
  Result.SetNum('AutoLeading', 1.2);
  Result.SetInt('LeadingType', 0);
  Result.SetBool('Hanging', False);
  Result.SetBool('Burasagari', False);
  Result.SetInt('KinsokuOrder', 0);
  Result.SetBool('EveryLineComposer', False);
end;

function NewResources: TEdNode;
var
  L, E: TEdNode;
  I: Integer;
begin
  Result := EdDict;
  L := Result.Put('KinsokuSet', EdArray);
  E := L.Add(EdDict);
  E.SetStr('Name', 'PhotoshopKinsokuHard');
  E.SetStr('NoStart', '');
  E.SetStr('NoEnd', '');
  E.SetStr('Keep', '');
  E.SetStr('Hanging', '');
  E := L.Add(EdDict);
  E.SetStr('Name', 'PhotoshopKinsokuSoft');
  E.SetStr('NoStart', '');
  E.SetStr('NoEnd', '');
  E.SetStr('Keep', '');
  E.SetStr('Hanging', '');
  L := Result.Put('MojiKumiSet', EdArray);
  for I := 1 to 4 do
    L.Add(EdDict).SetStr('InternalName', TxUni('Photoshop6MojiKumiSet' + IntToStr(I)));
  Result.SetInt('TheNormalStyleSheet', 0);
  Result.SetInt('TheNormalParagraphSheet', 0);
  L := Result.Put('ParagraphSheetSet', EdArray);
  E := L.Add(EdDict);
  E.SetStr('Name', 'Normal RGB');
  E.SetInt('DefaultStyleSheet', 0);
  E.Put('Properties', NewParaProps);
  L := Result.Put('StyleSheetSet', EdArray);
  E := L.Add(EdDict);
  E.SetStr('Name', 'Normal RGB');
  E.Put('StyleSheetData', NewSheetData);
  L := Result.Put('FontSet', EdArray);
  E := L.Add(EdDict);
  E.SetStr('Name', 'AdobeInvisFont');
  E.SetInt('Script', 0);
  E.SetInt('FontType', 0);
  E.SetInt('Synthetic', 0);
  Result.SetNum('SuperscriptSize', 0.583);
  Result.SetNum('SuperscriptPosition', 0.333);
  Result.SetNum('SubscriptSize', 0.583);
  Result.SetNum('SubscriptPosition', 0.333);
  Result.SetNum('SmallCapSize', 0.7);
end;

function PsdNewEngine(M: TTxModel): TEdNode;
var
  ED, N, Sh, Ch, Ph, B, C: TEdNode;
begin
  Result := EdDict;
  ED := Result.Put('EngineDict', EdDict);
  ED.Put('Editor', EdDict).SetStr('Text', '');
  N := ED.Put('ParagraphRun', EdDict);
  N.Put('RunArray', EdArray);
  N.Put('RunLengthArray', EdArray);
  N.SetInt('IsJoinable', 1);
  N := ED.Put('StyleRun', EdDict);
  N.Put('RunArray', EdArray);
  N.Put('RunLengthArray', EdArray);
  N.SetInt('IsJoinable', 2);
  N := ED.Put('GridInfo', EdDict);
  N.SetBool('GridIsOn', False);
  N.SetBool('ShowGrid', False);
  N.SetNum('GridSize', 18);
  N.SetNum('GridLeading', 22);
  C := N.Put('GridColor', EdDict);
  C.SetInt('Type', 1);
  C.SetNumArray('Values', [0, 0, 0, 1]);
  C := N.Put('GridLeadingFillColor', EdDict);
  C.SetInt('Type', 1);
  C.SetNumArray('Values', [0, 0, 0, 1]);
  N.SetBool('AlignLineHeightToGridFlags', False);
  ED.SetInt('AntiAlias', AAToEngine(M.AntiAlias));
  ED.SetBool('UseFractionalGlyphWidths', True);
  N := ED.Put('Rendered', EdDict);
  N.SetInt('Version', 1);
  Sh := N.Put('Shapes', EdDict);
  Sh.SetInt('WritingDirection', 0);
  Ch := Sh.Put('Children', EdArray).Add(EdDict);
  Ch.SetInt('ShapeType', 0);
  Ch.SetInt('Procession', 0);
  B := Ch.Put('Lines', EdDict);
  B.SetInt('WritingDirection', 0);
  B.Put('Children', EdArray);
  Ph := Ch.Put('Cookie', EdDict).Put('Photoshop', EdDict);
  Ph.SetInt('ShapeType', 0);
  Ph.SetNumArray('PointBase', [0, 0]);
  B := Ph.Put('Base', EdDict);
  B.SetInt('ShapeType', 0);
  B.SetNumArray('TransformPoint0', [1, 0]);
  B.SetNumArray('TransformPoint1', [0, 1]);
  B.SetNumArray('TransformPoint2', [0, 0]);
  Result.Put('ResourceDict', NewResources);
  Result.Put('DocumentResources', NewResources);
  PsdApplyModelToEngine(Result, M);
end;

(* ---------------- TySh ---------------- *)

type
  TSplice = record
    Ofs, Len: Integer;
    Data: TBytes;
  end;
  TSpliceArray = array of TSplice;

procedure AddSplice(var S: TSpliceArray; Ofs, Len: Integer; const Data: TBytes);
begin
  SetLength(S, Length(S) + 1);
  S[High(S)].Ofs := Ofs;
  S[High(S)].Len := Len;
  S[High(S)].Data := Data;
end;

function ApplySplices(const D: TBytes; S: TSpliceArray): TBytes;
var
  I, J, P, N: Integer;
  T: TSplice;
begin
  (* sort by offset *)
  for I := 1 to High(S) do
  begin
    T := S[I];
    J := I - 1;
    while (J >= 0) and (S[J].Ofs > T.Ofs) do
    begin
      S[J + 1] := S[J];
      Dec(J);
    end;
    S[J + 1] := T;
  end;
  SetLength(Result, Length(D) + 1024);
  N := 0;
  P := 0;
  for I := 0 to High(S) do
  begin
    if S[I].Ofs < P then Continue; (* overlapping: skip *)
    if S[I].Ofs > P then
    begin
      if N + S[I].Ofs - P > Length(Result) then SetLength(Result, N + S[I].Ofs - P + 1024);
      Move(D[P], Result[N], S[I].Ofs - P);
      Inc(N, S[I].Ofs - P);
    end;
    PutBytes(Result, N, S[I].Data);
    P := S[I].Ofs + S[I].Len;
  end;
  if P < Length(D) then
  begin
    if N + Length(D) - P > Length(Result) then SetLength(Result, N + Length(D) - P);
    Move(D[P], Result[N], Length(D) - P);
    Inc(N, Length(D) - P);
  end;
  SetLength(Result, N);
end;

function DoubleBytes(V: Double): TBytes;
begin
  SetLength(Result, 8);
  EdPutBEDouble(Result, 0, V);
end;

(* the layout's boxes (text space) *)
procedure TextBounds(M: TTxModel; out BL, BT, BR, BB, IL, IT, IR, IB: Double);
var
  F: TTxFlow;
  L, T, R, B: Single;
begin
  F := LayoutText(M, ActiveRasterizer, 1);
  try
    if not F.Bounds(L, T, R, B) then
    begin
      L := 0;
      T := 0;
      R := 0;
      B := 0;
    end;
  finally
    F.Free;
  end;
  IL := L;
  IT := T;
  IR := R;
  IB := B;
  if M.IsBox then
  begin
    BL := M.BoxL;
    BT := M.BoxT;
    BR := M.BoxR;
    BB := M.BoxB;
  end
  else
  begin
    BL := L;
    BT := T;
    BR := R;
    BB := B;
  end;
end;

(* splices for the Left / Top / Rght / Btom items of a nested 'Objc' *)
procedure SpliceRect(const T: TPsdTySh; const It: TPsdDescItem; L, Tp, R, B: Double;
  var S: TSpliceArray);
var
  Sub: TPsdDescItems;
  K: Integer;
  V: Double;
begin
  if It.TypeKey <> 'Objc' then Exit;
  if PsdDescScan(T.D, It.Ofs, It.Ofs + It.Len, Sub) < 0 then Exit;
  for K := 0 to High(Sub) do
  begin
    if Sub[K].Key = 'Left' then V := L
    else if Sub[K].Key = 'Top ' then V := Tp
    else if Sub[K].Key = 'Rght' then V := R
    else if Sub[K].Key = 'Btom' then V := B
    else Continue;
    if Sub[K].TypeKey = 'UntF' then AddSplice(S, Sub[K].Ofs + 4, 8, DoubleBytes(V))
    else if Sub[K].TypeKey = 'doub' then AddSplice(S, Sub[K].Ofs, 8, DoubleBytes(V));
  end;
end;

procedure PutRectObj(var O: TBytes; var N: Integer; const Cls: string; L, T, R, B: Double);
begin
  PutUni(O, N, '');
  PutId(O, N, Cls);
  Put32(O, N, 4);
  PutId(O, N, 'Left');
  PutKey4(O, N, 'UntF');
  PutKey4(O, N, '#Pnt');
  PutDouble(O, N, L);
  PutId(O, N, 'Top ');
  PutKey4(O, N, 'UntF');
  PutKey4(O, N, '#Pnt');
  PutDouble(O, N, T);
  PutId(O, N, 'Rght');
  PutKey4(O, N, 'UntF');
  PutKey4(O, N, '#Pnt');
  PutDouble(O, N, R);
  PutId(O, N, 'Btom');
  PutKey4(O, N, 'UntF');
  PutKey4(O, N, '#Pnt');
  PutDouble(O, N, B);
end;

function AADescName(A: TTxAntiAlias): string;
begin
  case A of
    taNone: Result := 'Anno';
    taCrisp: Result := 'AnCr';
    taStrong: Result := 'AnSt';
    taSharp: Result := 'antiAliasSharp';
  else
    Result := 'AnSm';
  end;
end;

(* textplus: the warp box after the warp descriptor: 4 big-endian floats
   (left, top, right, bottom), zero when the text is not warped *)
function WarpBoxBytes(M: TTxModel): TBytes;
var
  F: TTxFlow;
  W: TTxWarp;
  V: array[0..3] of Single;
  I: Integer;
  C: Cardinal;
begin
  SetLength(Result, 16);
  FillChar(Result[0], 16, 0);
  if not M.Warped then Exit;
  F := LayoutText(M, ActiveRasterizer, 1);
  try
    W := TxModelWarp(M, F);
  finally
    F.Free;
  end;
  if W.Style = twNone then Exit;
  V[0] := W.L;
  V[1] := W.T;
  V[2] := W.R;
  V[3] := W.B;
  for I := 0 to 3 do
  begin
    Move(V[I], C, 4);
    Result[I * 4] := (C shr 24) and $FF;
    Result[I * 4 + 1] := (C shr 16) and $FF;
    Result[I * 4 + 2] := (C shr 8) and $FF;
    Result[I * 4 + 3] := C and $FF;
  end;
end;

(* textplus: splices for the warp descriptor's items and the warp box *)
procedure SpliceWarp(const Orig: TPsdTySh; M: TTxModel; var S: TSpliceArray);
var
  K, I: Integer;
  B: TBytes;
begin
  if Orig.WarpDescOfs < 0 then Exit;
  K := PsdDescItemIndex(Orig.WarpItems, 'warpStyle');
  if (K >= 0) and (Orig.WarpItems[K].TypeKey = 'enum') then
  begin
    I := 0;
    SetLength(B, 128);
    PutId(B, I, 'warpStyle');
    PutId(B, I, TxWarpPsdNames[M.WarpStyleId]);
    SetLength(B, I);
    AddSplice(S, Orig.WarpItems[K].Ofs, Orig.WarpItems[K].Len, B);
  end;
  K := PsdDescItemIndex(Orig.WarpItems, 'warpValue');
  if (K >= 0) and (Orig.WarpItems[K].TypeKey = 'doub') then
    AddSplice(S, Orig.WarpItems[K].Ofs, 8, DoubleBytes(M.WarpBend));
  K := PsdDescItemIndex(Orig.WarpItems, 'warpPerspective');
  if (K >= 0) and (Orig.WarpItems[K].TypeKey = 'doub') then
    AddSplice(S, Orig.WarpItems[K].Ofs, 8, DoubleBytes(M.WarpHDist));
  K := PsdDescItemIndex(Orig.WarpItems, 'warpPerspectiveOther');
  if (K >= 0) and (Orig.WarpItems[K].TypeKey = 'doub') then
    AddSplice(S, Orig.WarpItems[K].Ofs, 8, DoubleBytes(M.WarpVDist));
  K := PsdDescItemIndex(Orig.WarpItems, 'warpRotate');
  if (K >= 0) and (Orig.WarpItems[K].TypeKey = 'enum') then
  begin
    I := 0;
    SetLength(B, 64);
    PutId(B, I, 'Ornt');
    if M.WarpVertical then PutId(B, I, 'Vrtc') else PutId(B, I, 'Hrzn');
    SetLength(B, I);
    AddSplice(S, Orig.WarpItems[K].Ofs, Orig.WarpItems[K].Len, B);
  end;
  if (Orig.WarpDescEnd >= 0) and (Orig.WarpDescEnd + 16 <= Length(Orig.D)) then
    AddSplice(S, Orig.WarpDescEnd, 16, WarpBoxBytes(M));
end;

function NewTySh(M: TTxModel): TBytes;
var
  O: TBytes;
  N: Integer;
  Root: TEdNode;
  ED: TBytes;
  BL, BT, BR, BB, IL, IT, IR, IB: Double;
begin
  SetLength(O, 4096);
  N := 0;
  Put16(O, N, 1);
  PutDouble(O, N, M.XX);
  PutDouble(O, N, M.XY);
  PutDouble(O, N, M.YX);
  PutDouble(O, N, M.YY);
  PutDouble(O, N, M.TX);
  PutDouble(O, N, M.TY);
  Put16(O, N, 50);
  Put32(O, N, 16);
  (* text descriptor *)
  PutUni(O, N, '');
  PutId(O, N, 'TxLr');
  Put32(O, N, 8);
  PutId(O, N, 'Txt ');
  PutKey4(O, N, 'TEXT');
  PutBytes(O, N, PsdDescTextBytes(PsdTextOf(M)));
  PutId(O, N, 'textGridding');
  PutKey4(O, N, 'enum');
  PutId(O, N, 'textGridding');
  PutId(O, N, 'None');
  PutId(O, N, 'Ornt');
  PutKey4(O, N, 'enum');
  PutId(O, N, 'Ornt');
  PutId(O, N, 'Hrzn');
  PutId(O, N, 'AntA');
  PutKey4(O, N, 'enum');
  PutId(O, N, 'Annt');
  PutId(O, N, AADescName(M.AntiAlias));
  TextBounds(M, BL, BT, BR, BB, IL, IT, IR, IB);
  PutId(O, N, 'bounds');
  PutKey4(O, N, 'Objc');
  PutRectObj(O, N, 'bounds', BL, BT, BR, BB);
  PutId(O, N, 'boundingBox');
  PutKey4(O, N, 'Objc');
  PutRectObj(O, N, 'boundingBox', IL, IT, IR, IB);
  PutId(O, N, 'TextIndex');
  PutKey4(O, N, 'long');
  Put32(O, N, 0);
  Root := PsdNewEngine(M);
  try
    ED := EdWrite(Root);
  finally
    Root.Free;
  end;
  PutId(O, N, 'EngineData');
  PutKey4(O, N, 'tdta');
  PutBytes(O, N, PsdDescRawBytes(ED));
  (* warp *)
  Put16(O, N, 1);
  Put32(O, N, 16);
  PutUni(O, N, '');
  PutId(O, N, 'warp');
  Put32(O, N, 5);
  PutId(O, N, 'warpStyle');
  PutKey4(O, N, 'enum');
  (* textplus: the model's warp *)
  PutId(O, N, 'warpStyle');
  PutId(O, N, TxWarpPsdNames[M.WarpStyleId]);
  PutId(O, N, 'warpValue');
  PutKey4(O, N, 'doub');
  PutDouble(O, N, M.WarpBend);
  PutId(O, N, 'warpPerspective');
  PutKey4(O, N, 'doub');
  PutDouble(O, N, M.WarpHDist);
  PutId(O, N, 'warpPerspectiveOther');
  PutKey4(O, N, 'doub');
  PutDouble(O, N, M.WarpVDist);
  PutId(O, N, 'warpRotate');
  PutKey4(O, N, 'enum');
  PutId(O, N, 'Ornt');
  if M.WarpVertical then PutId(O, N, 'Vrtc') else PutId(O, N, 'Hrzn');
  (* left, top, right, bottom *)
  PutBytes(O, N, WarpBoxBytes(M));
  while N mod 4 <> 0 do
  begin
    if N + 1 > Length(O) then SetLength(O, N + 16);
    O[N] := 0;
    Inc(N);
  end;
  SetLength(O, N);
  Result := O;
end;

function PsdBuildTySh(const Orig: TPsdTySh; M: TTxModel): TBytes;
var
  S: TSpliceArray;
  K, I: Integer;
  Root: TEdNode;
  ED: TBytes;
  BL, BT, BR, BB, IL, IT, IR, IB: Double;
begin
  if not Orig.Ok then
  begin
    Result := NewTySh(M);
    Exit;
  end;
  SetLength(S, 0);
  (* transform *)
  AddSplice(S, 2, 8, DoubleBytes(M.XX));
  AddSplice(S, 10, 8, DoubleBytes(M.XY));
  AddSplice(S, 18, 8, DoubleBytes(M.YX));
  AddSplice(S, 26, 8, DoubleBytes(M.YY));
  AddSplice(S, 34, 8, DoubleBytes(M.TX));
  AddSplice(S, 42, 8, DoubleBytes(M.TY));
  (* text *)
  K := PsdDescItemIndex(Orig.Items, 'Txt ');
  if (K >= 0) and (Orig.Items[K].TypeKey = 'TEXT') then
    AddSplice(S, Orig.Items[K].Ofs, Orig.Items[K].Len, PsdDescTextBytes(PsdTextOf(M)));
  (* bounds *)
  TextBounds(M, BL, BT, BR, BB, IL, IT, IR, IB);
  K := PsdDescItemIndex(Orig.Items, 'bounds');
  if K >= 0 then SpliceRect(Orig, Orig.Items[K], BL, BT, BR, BB, S);
  K := PsdDescItemIndex(Orig.Items, 'boundingBox');
  if K >= 0 then SpliceRect(Orig, Orig.Items[K], IL, IT, IR, IB, S);
  (* anti-aliasing *)
  K := PsdDescItemIndex(Orig.Items, 'AntA');
  if (K >= 0) and (DescAA(PsdDescEnum(Orig.D, Orig.Items[K])) <> M.AntiAlias) then
  begin
    I := 0;
    SetLength(ED, 64);
    PutId(ED, I, 'Annt');
    PutId(ED, I, AADescName(M.AntiAlias));
    SetLength(ED, I);
    AddSplice(S, Orig.Items[K].Ofs, Orig.Items[K].Len, ED);
  end;
  (* engine data *)
  K := PsdDescItemIndex(Orig.Items, 'EngineData');
  if (K >= 0) and (Orig.Items[K].TypeKey = 'tdta') then
  begin
    Root := PsdTyShEngine(Orig);
    if Root = nil then Root := PsdNewEngine(M)
    else PsdApplyModelToEngine(Root, M);
    try
      ED := EdWrite(Root);
    finally
      Root.Free;
    end;
    AddSplice(S, Orig.Items[K].Ofs, Orig.Items[K].Len, PsdDescRawBytes(ED));
  end;
  SpliceWarp(Orig, M, S); (* textplus *)
  Result := ApplySplices(Orig.D, S);
  (* padding to 4 *)
  K := Length(Result);
  if K mod 4 <> 0 then
  begin
    SetLength(Result, K + 4 - K mod 4);
    for I := K to High(Result) do Result[I] := 0;
  end;
end;

(* ---------------- kept blocks ---------------- *)

function PsdKeptTySh(Obj: TImgObject; out Ofs, Len: Integer): Boolean;
var
  I: Integer;
  Sig, Key: string;
begin
  Result := False;
  I := 0;
  while PsdKeepBlock(Obj.PsdKeep, I, Sig, Key, Ofs, Len) do
  begin
    if Key = 'TySh' then
    begin
      Result := True;
      Exit;
    end;
    Inc(I);
  end;
end;

(* a new keep with the TySh block replaced (or added) *)
function KeepWithTySh(const K: TBytes; const T: TBytes): TBytes;
var
  I, Ofs, Len: Integer;
  Sig, Key: string;
  Done: Boolean;
begin
  SetLength(Result, 0);
  Done := False;
  I := 0;
  while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
  begin
    if Key = 'TySh' then
    begin
      if not Done then PsdKeepAdd(Result, Sig, 'TySh', T, 0, Length(T));
      Done := True;
    end
    else
      PsdKeepAdd(Result, Sig, Key, K, Ofs, Len);
    Inc(I);
  end;
  if not Done then PsdKeepAdd(Result, '8BIM', 'TySh', T, 0, Length(T));
end;

procedure Reseal(O: TImgObject);
begin
  (* undo snapshots share the array: never change it in place *)
  O.PsdKeep := Copy(O.PsdKeep, 0, Length(O.PsdKeep));
  PsdKeepSeal(O);
end;

(* ---- text18: the languages beyond the TySh's numbers ----
   Photoshop reads a type layer from the document's Txt2 block when the
   block has the layer's object (its TySh TextIndex) and trusts it over
   the TySh (Patchy's docs/ps-compat.md, MIT); the block's /38 has every
   language (ImgPsdTxt2). So:
     - reading: a layer whose object's text is its text takes the
       object's run languages (Chinese, Japanese, Farsi... that the TySh
       has as 0 or Arabic);
     - writing an edited layer: when only its languages changed, its
       object's runs get them (Tx2PatchLangs); when more changed, its
       object no longer describes it and the layer is given a TextIndex
       no object has, so Photoshop reads its TySh (Patchy's
       kRegeneratedTextIndexBase rule; Photoshop then offers to update
       the text layers); a new layer in a document with a block too (its
       TextIndex 0 would be another layer's object);
     - FMXPaint's own 'fxLn' block, in the layer: the run languages the
       TySh cannot hold (those without a number, Farsi, English set
       explicitly), each with the language FMXPaint reads back from the
       TySh; read back only where the TySh still reads that (a layer
       Photoshop changed keeps Photoshop's). Layout: u32 version (1), u32
       the text's length in UTF-16 units, u32 its FNV-1a hash, u32 run
       count, then per run u32 length, the tag (4 ASCII characters, four
       spaces for none) and the TySh's read-back tag. ---- *)
const
  LangBlockKey = 'fxLn';

function TyShTextIndexItem(const Ty: TPsdTySh): Integer;
begin
  Result := -1;
  if not Ty.Ok then Exit;
  Result := PsdDescItemIndex(Ty.Items, 'TextIndex');
  if (Result >= 0) and ((Ty.Items[Result].TypeKey <> 'long') or
    (Ty.Items[Result].Ofs + 4 > Length(Ty.D))) then Result := -1;
end;

function TyShTextIndex(const Ty: TPsdTySh): Integer;
var
  K: Integer;
begin
  Result := -1;
  K := TyShTextIndexItem(Ty);
  if K >= 0 then Result := Integer(EdBE32(Ty.D, Ty.Items[K].Ofs));
end;

(* the TySh's language for a tag, as FMXPaint reads it back *)
function TyShReadBack(const Tag: string): string;
begin
  Result := TxsPsdLangTag(Max(TxsPsdLangIndex(Tag), 0));
end;

function TagBytes4(const Tag: string): string;
begin
  Result := Copy(TxsOtLangTag(Tag) + '    ', 1, 4);
end;

function TextHash(const S: UnicodeString): Cardinal;
var
  I: Integer;
begin
  Result := 2166136261;
  for I := 1 to Length(S) do
    Result := (Result xor Cardinal(Ord(S[I]))) * 16777619;
end;

procedure PutBE32(var B: TBytes; var N: Integer; V: Cardinal);
begin
  if N + 4 > Length(B) then SetLength(B, N * 2 + 64);
  B[N] := (V shr 24) and $FF;
  B[N + 1] := (V shr 16) and $FF;
  B[N + 2] := (V shr 8) and $FF;
  B[N + 3] := V and $FF;
  Inc(N, 4);
end;

procedure PutTag4(var B: TBytes; var N: Integer; const Tag: string);
var
  I: Integer;
  T: string;
begin
  T := TagBytes4(Tag);
  if N + 4 > Length(B) then SetLength(B, N * 2 + 64);
  for I := 1 to 4 do B[N + I - 1] := Byte(Ord(T[I]));
  Inc(N, 4);
end;

(* the 'fxLn' data for the model; empty when the TySh holds every run's
   language *)
function LangBlockOf(M: TTxModel): TBytes;
var
  I, N: Integer;
  Need: Boolean;
begin
  Result := nil;
  Need := False;
  for I := 0 to High(M.Runs) do
    if TyShReadBack(M.Runs[I].Style.Lang) <> TxsOtLangTag(M.Runs[I].Style.Lang) then Need := True;
  if not Need then Exit;
  N := 0;
  SetLength(Result, 16 + 12 * Length(M.Runs));
  PutBE32(Result, N, 1);
  PutBE32(Result, N, Cardinal(Length(M.Text)));
  PutBE32(Result, N, TextHash(M.Text));
  PutBE32(Result, N, Cardinal(Length(M.Runs)));
  for I := 0 to High(M.Runs) do
  begin
    PutBE32(Result, N, Cardinal(M.Runs[I].Len));
    PutTag4(Result, N, M.Runs[I].Style.Lang);
    PutTag4(Result, N, TyShReadBack(M.Runs[I].Style.Lang));
  end;
  SetLength(Result, N);
end;

function TagAt(const D: TBytes; P: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to 3 do Result := Result + Char(D[P + I]);
  if Trim(Result) = '' then Result := '' else Result := TxsOtLangTag(Result);
end;

(* sets the model's languages from a layer's 'fxLn' data *)
procedure ApplyLangBlock(M: TTxModel; const D: TBytes; Ofs, Len: Integer);
var
  N, I, P, Pos, RL, C: Integer;
  Tag, Back: string;
  Ok: Boolean;
  St: TTxStyle;
  Tags: array of string;
begin
  if (Len < 16) or (EdBE32(D, Ofs) <> 1) then Exit;
  if (Integer(EdBE32(D, Ofs + 4)) <> Length(M.Text)) or (EdBE32(D, Ofs + 8) <> TextHash(M.Text)) then Exit;
  N := Integer(EdBE32(D, Ofs + 12));
  if (N < 0) or (16 + Int64(N) * 12 > Len) then Exit;
  SetLength(Tags, Length(M.Text));
  for C := 0 to High(Tags) do Tags[C] := M.StyleAt(C).Lang;
  Pos := 0;
  P := Ofs + 16;
  for I := 0 to N - 1 do
  begin
    RL := Integer(EdBE32(D, P));
    Tag := TagAt(D, P + 4);
    Back := TagAt(D, P + 8);
    Inc(P, 12);
    if (RL < 0) or (Pos + RL > Length(M.Text)) then Exit;
    (* only where the TySh still reads what it was written with *)
    Ok := True;
    for C := Pos to Pos + RL - 1 do
      if TxsOtLangTag(Tags[C]) <> Back then Ok := False;
    if Ok and (RL > 0) and (Tag <> Back) then
    begin
      St := M.StyleAt(Pos);
      St.Lang := Tag;
      M.SetStyle(Pos, RL, St, [sfLang]);
    end;
    Inc(Pos, RL);
  end;
end;

procedure ApplyKeepLangBlock(M: TTxModel; const K: TBytes);
var
  I, Ofs, Len: Integer;
  Sig, Key: string;
begin
  I := 0;
  while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
  begin
    if Key = LangBlockKey then
    begin
      ApplyLangBlock(M, K, Ofs, Len);
      Exit;
    end;
    Inc(I);
  end;
end;

(* a keep with block Key replaced by T (removed when T is empty) *)
function KeepWithBlock(const K: TBytes; const Key: string; const T: TBytes): TBytes;
var
  I, Ofs, Len: Integer;
  Sig, BKey: string;
  Done: Boolean;
begin
  Result := nil;
  Done := False;
  I := 0;
  while PsdKeepBlock(K, I, Sig, BKey, Ofs, Len) do
  begin
    if BKey = Key then
    begin
      if not Done and (Length(T) > 0) then PsdKeepAdd(Result, Sig, Key, T, 0, Length(T));
      Done := True;
    end
    else
      PsdKeepAdd(Result, Sig, BKey, K, Ofs, Len);
    Inc(I);
  end;
  if not Done and (Length(T) > 0) then PsdKeepAdd(Result, '8BIM', Key, T, 0, Length(T));
  (* the signature of the original *)
  if (Length(Result) >= 8) and (Length(K) >= 8) then Move(K[0], Result[0], 8);
end;

(* the document's Txt2 block (caller frees), nil if none *)
function DocTxt2(Doc: TImgDocument): TTx2Block;
var
  I, Ofs, Len: Integer;
  Sig, Key: string;
begin
  Result := nil;
  I := 0;
  while PsdKeepBlock(Doc.PsdGlobalKeep, I, Sig, Key, Ofs, Len) do
  begin
    if Key = 'Txt2' then
    begin
      Result := TTx2Block.Create(Doc.PsdGlobalKeep, Ofs, Len);
      Exit;
    end;
    Inc(I);
  end;
end;

(* the model's text as the Txt2 object holds it (without the final CR) *)
function Txt2TextOf(M: TTxModel): UnicodeString;
begin
  Result := PsdTextOf(M);
end;

(* sets the model's languages from Txt2 object Idx, when it is this text *)
procedure ApplyTxt2Langs(M: TTxModel; B: TTx2Block; Idx: Integer);
var
  S: UnicodeString;
  Lens, Langs: TTx2IntArray;
  I, Pos, L: Integer;
  St: TTxStyle;
begin
  if (B = nil) or (Idx < 0) or not B.Numbered or (Idx >= B.ObjectCount) then Exit;
  if not B.ObjectText(Idx, S) or (S <> Txt2TextOf(M)) then Exit;
  if not B.ObjectRuns(Idx, Lens, Langs) then Exit;
  Pos := 0;
  for I := 0 to High(Lens) do
  begin
    L := Min(Lens[I], Length(M.Text) - Pos);
    if L > 0 then
    begin
      St := M.StyleAt(Pos);
      (* Photoshop's German 4 or 42 and the like: the model's if the same *)
      if TxsPsdTxt2LangTag(Langs[I]) <> TxsOtLangTag(St.Lang) then
      begin
        St.Lang := TxsPsdTxt2LangTag(Langs[I]);
        M.SetStyle(Pos, L, St, [sfLang]);
      end;
    end;
    Inc(Pos, Max(Lens[I], 0));
    if Pos >= Length(M.Text) then Break;
  end;
end;

(* M and M0 alike but for the languages (and the position, which the
   TySh alone holds) *)
function SameButLangs(M, M0: TTxModel): Boolean;
var
  M1: TTxModel;
  I, Pos: Integer;
begin
  Result := False;
  if (M = nil) or (M0 = nil) or (M.Text <> M0.Text) then Exit;
  M1 := M.Clone;
  try
    Pos := 0;
    for I := 0 to High(M0.Runs) do
    begin
      if M0.Runs[I].Len > 0 then M1.SetStyle(Pos, M0.Runs[I].Len, M0.Runs[I].Style, [sfLang]);
      Inc(Pos, M0.Runs[I].Len);
    end;
    M1.TX := M0.TX;
    M1.TY := M0.TY;
    Result := M1.SameAs(M0);
  finally
    M1.Free;
  end;
end;

(* the layer's model as its kept blocks and the Txt2 block describe it *)
function KeptModel(T: TImgTextObject; B: TTx2Block; out Idx: Integer): TTxModel;
var
  Ofs, Len: Integer;
  Ty: TPsdTySh;
begin
  Result := nil;
  Idx := -1;
  if not PsdKeptTySh(T, Ofs, Len) then Exit;
  Ty := PsdParseTySh(T.PsdKeep, Ofs, Len);
  Idx := TyShTextIndex(Ty);
  if not PsdTyShToModel(Ty, Result) then
  begin
    Result := nil;
    Exit;
  end;
  ApplyKeepLangBlock(Result, T.PsdKeep);
  ApplyTxt2Langs(Result, B, Idx);
end;

(* sets the TextIndex of the layer's TySh *)
procedure SetKeptTextIndex(T: TImgTextObject; V: Integer);
var
  Ofs, Len, K, P: Integer;
  Ty: TPsdTySh;
  NewK: TBytes;
begin
  if not PsdKeptTySh(T, Ofs, Len) then Exit;
  Ty := PsdParseTySh(T.PsdKeep, Ofs, Len);
  K := TyShTextIndexItem(Ty);
  if K < 0 then Exit;
  NewK := Copy(T.PsdKeep, 0, Length(T.PsdKeep));
  P := Ofs + Ty.Items[K].Ofs;
  NewK[P] := (V shr 24) and $FF;
  NewK[P + 1] := (V shr 16) and $FF;
  NewK[P + 2] := (V shr 8) and $FF;
  NewK[P + 3] := V and $FF;
  T.PsdKeep := NewK;
  PsdKeepSeal(T);
end;

function PsdTyShTextIndex(const Ty: TPsdTySh): Integer;
begin
  Result := TyShTextIndex(Ty);
end;

(* the character tags Tx2PatchLangs takes: the model's, and for the final
   CR the last character's *)
function Txt2Tags(M: TTxModel): TTx2StrArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(M.Text) + 1);
  for I := 0 to Length(M.Text) - 1 do Result[I] := M.StyleAt(I).Lang;
  if Length(M.Text) > 0 then Result[Length(M.Text)] := Result[Length(M.Text) - 1]
  else Result[0] := M.TypingStyleAt(0).Lang;
end;
(* ---- end text18 ---- *)

procedure PsdTextUpdateKeep(T: TImgTextObject);
var
  Ofs, Len: Integer;
  Ty: TPsdTySh;
  NewT: TBytes;
  Moved: Boolean;
begin
  if T.IsStale then Exit;
  Moved := (T.Left <> T.RenderLeft) or (T.Top <> T.RenderTop);
  T.SyncPosition;
  if PsdKeptTySh(T, Ofs, Len) then
  begin
    if not T.Rendered and not Moved and PsdKeepValid(T) then Exit; (* original bytes *)
    Ty := PsdParseTySh(T.PsdKeep, Ofs, Len);
    if not T.Rendered and Ty.Ok then
    begin
      (* moved only: the translation *)
      NewT := Copy(Ty.D, 0, Length(Ty.D));
      EdPutBEDouble(NewT, 34, T.Model.TX);
      EdPutBEDouble(NewT, 42, T.Model.TY);
    end
    else
      NewT := PsdBuildTySh(Ty, T.Model);
  end
  else
  begin
    Ty.Ok := False;
    NewT := PsdBuildTySh(Ty, T.Model);
  end;
  T.PsdKeep := KeepWithTySh(T.PsdKeep, NewT);
  T.PsdKeep := KeepWithBlock(T.PsdKeep, LangBlockKey, LangBlockOf(T.Model)); (* text18 *)
  T.PsdKind := PsdKindText;
  Reseal(T);
end;

procedure PsdTextAfterRead(Doc: TImgDocument);
var
  I, Ofs, Len: Integer;
  O: TImgObject;
  Ty: TPsdTySh;
  M: TTxModel;
  T: TImgTextObject;
  Tx2: TTx2Block; (* text18 *)
begin
  Tx2 := nil;
  try
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    if O.IsGroup or O.IsAdjustment or (O is TImgTextObject) then Continue;
    if O.PsdKind <> PsdKindText then Continue;
    if not PsdKeptTySh(O, Ofs, Len) then Continue;
    Ty := PsdParseTySh(O.PsdKeep, Ofs, Len);
    if not PsdTyShToModel(Ty, M) then Continue;
    (* text18: the languages of FMXPaint's own block and of the Txt2 block *)
    ApplyKeepLangBlock(M, O.PsdKeep);
    if Tx2 = nil then Tx2 := DocTxt2(Doc);
    ApplyTxt2Langs(M, Tx2, TyShTextIndex(Ty));
    T := MakeTextObject(Doc, I, M);
    if T <> nil then
    begin
      T.FromPsd := True;
      T.Rendered := False;
    end;
  end;
  finally
    Tx2.Free; (* text18 *)
  end;
end;

procedure PsdTextBeforeWrite(Doc: TImgDocument);
var
  I: Integer;
  (* text18 *)
  Tx2: TTx2Block;
  T: TImgTextObject;
  M0: TTxModel;
  Idx, Count, NextIdx, Ofs, Len: Integer;
  HasKeep, Rebuilt, Changed, Dirty: Boolean;
  S: UnicodeString;
  NewB: TBytes;
  Ty: TPsdTySh;
begin
  (* ---- text18: the Txt2 block's objects for edited and new layers ---- *)
  Tx2 := DocTxt2(Doc);
  Dirty := False;
  Count := 0;
  NextIdx := 0;
  if Tx2 <> nil then
  begin
    Count := Tx2.ObjectCount;
    (* a block that cannot be read: indices far past its objects *)
    if Count < 0 then NextIdx := 100000 else NextIdx := Count;
    for I := 0 to Doc.Count - 1 do
      if (Doc[I] is TImgTextObject) and PsdKeptTySh(Doc[I], Ofs, Len) then
      begin
        Ty := PsdParseTySh(Doc[I].PsdKeep, Ofs, Len);
        NextIdx := Max(NextIdx, TyShTextIndex(Ty) + 1);
      end;
  end;
  try
  (* ---- end text18 ---- *)
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TImgTextObject then
    begin
      (* ---- text18 ---- *)
      T := TImgTextObject(Doc[I]);
      M0 := nil;
      Idx := -1;
      HasKeep := PsdKeptTySh(T, Ofs, Len);
      Rebuilt := (Tx2 <> nil) and not T.IsStale and (T.Rendered or not HasKeep);
      if Rebuilt and HasKeep then M0 := KeptModel(T, Tx2, Idx);
      try
      (* ---- end text18 ---- *)
        PsdTextUpdateKeep(T);
      (* ---- text18 ---- *)
        if Rebuilt and ((Count > 0) or (Count < 0)) then
        begin
          if (M0 <> nil) and Tx2.Numbered and (Idx >= 0) and (Idx < Count) and
            Tx2.ObjectText(Idx, S) and (S = Txt2TextOf(T.Model)) and SameButLangs(T.Model, M0) then
          begin
            (* only the languages changed: the object gets them *)
            NewB := Tx2PatchLangs(Tx2, Idx, Txt2Tags(T.Model), Changed);
            if Changed then
            begin
              Tx2.Free;
              Tx2 := TTx2Block.Create(NewB, 0, Length(NewB));
              Dirty := True;
            end;
          end
          else if (not HasKeep) or (Count < 0) or ((Idx >= 0) and (Idx < Count)) then
          begin
            (* the object is not this layer any more: its TySh, read by Photoshop *)
            SetKeptTextIndex(T, NextIdx);
            Inc(NextIdx);
          end;
        end;
      finally
        M0.Free;
      end;
      (* ---- end text18 ---- *)
    end;
  (* ---- text18 ---- *)
  if Dirty then Doc.PsdGlobalKeep := KeepWithBlock(Doc.PsdGlobalKeep, 'Txt2', Tx2.Data);
  finally
    Tx2.Free;
  end;
  (* ---- end text18 ---- *)
end;

procedure TextRendered(Obj: TImgTextObject);
begin
  (* the kept blocks stay valid for the new pixels; the TySh itself is
     brought up to date when the file is written *)
  if Length(Obj.PsdKeep) >= 8 then Reseal(Obj);
end;

initialization
  PsdTextAfterReadHook := PsdTextAfterRead;
  PsdTextBeforeWriteHook := PsdTextBeforeWrite;
  TextRenderedHook := TextRendered;
end.
