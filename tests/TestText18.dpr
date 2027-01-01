program TestText18;

(*
  FMXPaint - engine tests for the text18 work (Photoshop's text engine
  languages):

  1. the tables: the TySh numbers 0..37 (19 Ukrainian, 32 Belarusian and
     33 Albanian now filled in), the Txt2 numbers 0..63 (the Adobe Text
     Engine's enumeration: Chinese 29, Japanese 30, Estonian 40, Farsi 41,
     Korean 63...), the TySh table being the Txt2 one without Chinese and
     Japanese, and the picker listing every language of both.
  2. the Txt2 block reader and patcher (ImgPsdTxt2) on synthetic blocks:
     objects, texts, run languages through the sparse sheet, its parent
     sheet and the document default; a patch that splits a run, sets and
     adds /38, empties the object's layout cache and keeps every other
     byte; the old named format counted; a broken block refused.
  3. PSD round trips of every language of the picker: the TySh number
     Photoshop has for it (0 for the languages without one), FMXPaint's
     own 'fxLn' block where the TySh cannot hold it (Farsi, Chinese...),
     and the language read back; a layer of several languages; the
     'fxLn' block ignored where the TySh no longer reads what it was
     written with; psd-tools (TestText18_check.py) reads the files.
  4. the Txt2 block in a PSD: its languages read (over the TySh's), a
     language-only edit written into the layer's object, an edit of more
     than the languages giving the layer an index no object has (its
     TySh then read), a new layer too.
  5. with FMX_TEXT18_REFS (a list of 'file<TAB>layer text<TAB>tag'
     lines): Photoshop-made files read with the expected languages.

  Working files go to FMX_TEST_OUT (default /tmp/fxt_text18/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPsd, ImgPsdLayers, ImgTextLayer, ImgTextShape,
  ImgPsdText, ImgPsdTxt2, ImgEngineData;

var
  Passed, Failed: Integer;
  OutDir, TestsDir: string;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

function AsBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S));
  for I := 1 to Length(S) do Result[I - 1] := Byte(Ord(S[I]));
end;

function AsStr(const B: TBytes; Ofs, Len: Integer): string;
var
  I: Integer;
begin
  SetLength(Result, Len);
  for I := 1 to Len do Result[I] := Char(B[Ofs + I - 1]);
end;

(* a Txt2 string: (FE FF UTF-16BE), parentheses and backslashes escaped *)
function T2Str(const U: UnicodeString): string;
var
  I, K: Integer;
  C: Byte;
begin
  Result := '(' + #$FE + #$FF;
  for I := 1 to Length(U) do
    for K := 0 to 1 do
    begin
      if K = 0 then C := Ord(U[I]) shr 8 else C := Ord(U[I]) and $FF;
      if (C = Ord('(')) or (C = Ord(')')) or (C = Ord('\')) then Result := Result + '\';
      Result := Result + Char(C);
    end;
  Result := Result + ')';
end;

(* a run: << /0 << /0 << /5 0 /6 << /1 12.0 [/38 L] /53 1 >> >> >> /1 Len >> *)
function T2Run(Len, Lang: Integer): string;
begin
  Result := '<< /0 << /0 << /5 0 /6 << /1 12.0 ';
  if Lang >= 0 then Result := Result + '/38 ' + IntToStr(Lang) + ' ';
  Result := Result + '/53 1 >> >> >> /1 ' + IntToStr(Len) + ' >>';
end;

(* an object: the text (a CR added) and its runs *)
function T2Obj(const Txt: UnicodeString; const Runs: string): string;
begin
  Result := '<< /0 << /0 ' + T2Str(Txt + #13) +
    ' /5 << /0 [ << /0 << /0 << /5 << >> /6 1 >> >> /1 ' + IntToStr(Length(Txt) + 1) + ' >> ] >>' +
    ' /6 << /0 [ ' + Runs + ' ] >> /10 << /0 1 /2 true >> >>' +
    ' /1 << /0 [ << /0 0 >> ] /2 [ << /99 /PC /5 0 /6 [ << /99 /F >> ] >> ] >> >>';
end;

(* a numbered block: the sheet set (Normal /38 SheetLang, None), objects,
   the document default /38 DefLang *)
function T2Block(const Objs: string; SheetLang, DefLang: Integer): string;
begin
  Result := ' /98 << /0 14 >> /0 << /5 << /0 [ << /0 ' + T2Str('Normal RGB') + ' /6 << /0 1 /38 ' +
    IntToStr(SheetLang) + ' /53 1 >> >> << /0 ' + T2Str('None') + ' /5 0 /6 << >> >> ] >> >>' +
    ' /1 << /1 [ ' + Objs + ' ] /2 << /0 1 /38 ' + IntToStr(DefLang) + ' >> >>';
end;

function NewBlock(const S: string): TTx2Block;
var
  B: TBytes;
begin
  B := AsBytes(S);
  Result := TTx2Block.Create(B, 0, Length(B));
end;

function RunsStr(B: TTx2Block; I: Integer): string;
var
  L, G: TTx2IntArray;
  K: Integer;
begin
  Result := '';
  if not B.ObjectRuns(I, L, G) then
  begin
    Result := 'none';
    Exit;
  end;
  for K := 0 to High(L) do
  begin
    if K > 0 then Result := Result + ' ';
    Result := Result + IntToStr(L[K]) + '/' + IntToStr(G[K]);
  end;
end;

function DefStyle(const Lang: string): TTxStyle;
begin
  Result := DefaultTxStyle;
  Result.Size := 24;
  Result.Lang := Lang;
end;

function LangsOf(M: TTxModel): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to Length(M.Text) - 1 do
  begin
    if I > 0 then Result := Result + ',';
    Result := Result + Trim(M.StyleAt(I).Lang);
  end;
end;

function FirstText(D: TImgDocument): TImgTextObject;
var
  I: Integer;
begin
  Result := nil;
  if D = nil then Exit;
  for I := 0 to D.Count - 1 do
    if D[I] is TImgTextObject then
    begin
      Result := TImgTextObject(D[I]);
      Exit;
    end;
end;

function TextLayer(D: TImgDocument; const Txt: UnicodeString): TImgTextObject;
var
  I: Integer;
begin
  Result := nil;
  if D = nil then Exit;
  for I := 0 to D.Count - 1 do
    if (D[I] is TImgTextObject) and (Copy(TImgTextObject(D[I]).Model.Text, 1, Length(Txt)) = Txt) then
    begin
      Result := TImgTextObject(D[I]);
      Exit;
    end;
end;

function AddText(D: TImgDocument; const Txt: UnicodeString; const Lang: string): TImgTextObject;
begin
  Result := TImgTextObject.CreateText('Text', NewPointTextModel(Txt, DefStyle(Lang), 10, 40));
  Result.Render;
  D.AddObject(Result);
end;

(* the Language numbers of the layer's TySh runs ('18,0'; '-' when none) *)
function TyShLangs(T: TImgTextObject; out Idx: Integer): string;
var
  Ofs, Len, I: Integer;
  Ty: TPsdTySh;
  Root, RA, SSD: TEdNode;
begin
  Result := '?';
  Idx := -2;
  if not PsdKeptTySh(T, Ofs, Len) then Exit;
  Ty := PsdParseTySh(T.PsdKeep, Ofs, Len);
  Idx := PsdTyShTextIndex(Ty);
  Root := PsdTyShEngine(Ty);
  if Root = nil then Exit;
  try
    Result := '';
    RA := Root.Path('EngineDict/StyleRun/RunArray');
    if RA = nil then Exit;
    for I := 0 to RA.Count - 1 do
    begin
      if I > 0 then Result := Result + ',';
      SSD := RA[I].Path('StyleSheet/StyleSheetData');
      if (SSD <> nil) and (SSD.Get('Language') <> nil) then Result := Result + IntToStr(SSD.IntOf('Language', 0))
      else Result := Result + '-';
    end;
  finally
    Root.Free;
  end;
end;

function HasKeepBlock(const K: TBytes; const Key: string): Boolean;
var
  I, Ofs, Len: Integer;
  Sig, BKey: string;
begin
  Result := False;
  I := 0;
  while PsdKeepBlock(K, I, Sig, BKey, Ofs, Len) do
  begin
    if BKey = Key then
    begin
      Result := True;
      Exit;
    end;
    Inc(I);
  end;
end;

(* the Txt2 block of a document (caller frees), nil if none *)
function DocBlock(D: TImgDocument): TTx2Block;
var
  I, Ofs, Len: Integer;
  Sig, Key: string;
begin
  Result := nil;
  I := 0;
  while PsdKeepBlock(D.PsdGlobalKeep, I, Sig, Key, Ofs, Len) do
  begin
    if Key = 'Txt2' then
    begin
      Result := TTx2Block.Create(D.PsdGlobalKeep, Ofs, Len);
      Exit;
    end;
    Inc(I);
  end;
end;

(* ------------------------------------------------------------------------ *)
(* 1. the tables                                                            *)
(* ------------------------------------------------------------------------ *)

procedure TestTables;
var
  I, Bad, J: Integer;
  Ok: Boolean;
begin
  (* every TySh number 0..37 has a language (English as none) *)
  Bad := 0;
  for I := 1 to 37 do
    if (I <> 14) and (TxsPsdLangTag(I) = '') then Inc(Bad);
  Check(Bad = 0, Format('every TySh number 1..37 but 14 (English UK) has a language (%d without)', [Bad]));
  Check((TxsPsdLangTag(19) = 'UKR ') and (TxsPsdLangTag(32) = 'BEL ') and (TxsPsdLangTag(33) = 'SQI ') and
    (TxsPsdLangTag(38) = '') and (TxsPsdLangTag(-1) = ''), 'TySh: 19 Ukrainian, 32 Belarusian, 33 Albanian, none past 37');
  Check((TxsPsdLangIndex('uk') = 19) and (TxsPsdLangIndex('be') = 32) and (TxsPsdLangIndex('SQI') = 33) and
    (TxsPsdLangIndex('fa') = 37) and (TxsPsdLangIndex('zh') = -1) and (TxsPsdLangIndex('ko') = -1) and
    (TxsPsdLangIndex('et') = -1), 'TySh index: Ukrainian 19, Belarusian 32, Albanian 33, Farsi 37 (Arabic''s), Chinese / Korean / Estonian none');
  (* the Txt2 numbers *)
  Check((TxsPsdTxt2LangTag(29) = 'ZHS ') and (TxsPsdTxt2LangTag(30) = 'JAN ') and (TxsPsdTxt2LangTag(31) = 'HRV ') and
    (TxsPsdTxt2LangTag(34) = 'BEL ') and (TxsPsdTxt2LangTag(35) = 'SQI ') and (TxsPsdTxt2LangTag(39) = 'ARA ') and
    (TxsPsdTxt2LangTag(40) = 'ETI ') and (TxsPsdTxt2LangTag(41) = 'FAR ') and (TxsPsdTxt2LangTag(42) = 'DEU ') and
    (TxsPsdTxt2LangTag(46) = 'THA ') and (TxsPsdTxt2LangTag(62) = 'IND ') and (TxsPsdTxt2LangTag(63) = 'KOR ') and
    (TxsPsdTxt2LangTag(0) = '') and (TxsPsdTxt2LangTag(14) = '') and (TxsPsdTxt2LangTag(45) = '') and
    (TxsPsdTxt2LangTag(64) = ''), 'Txt2: Chinese 29, Japanese 30, Croatian 31, Belarusian 34, Albanian 35, Arabic 39, ' +
    'Estonian 40, Farsi 41, German 42, Thai 46, Indonesian 62, Korean 63; English 0 / 14 / 45 as none');
  Check((TxsPsdTxt2LangIndex('de') = 42) and (TxsPsdTxt2LangIndex('nl') = 43) and (TxsPsdTxt2LangIndex('fa') = 41) and
    (TxsPsdTxt2LangIndex('zh') = 29) and (TxsPsdTxt2LangIndex('ko') = 63) and (TxsPsdTxt2LangIndex('') = 0) and
    (TxsPsdTxt2LangIndex('en') = 0) and (TxsPsdTxt2LangIndex('uk') = 19) and (TxsPsdTxt2LangIndex('hi') = 49) and
    (TxsPsdTxt2LangIndex('ur') = -1), 'Txt2 index: German 42, Dutch 43 (as Photoshop 2026 writes), Farsi 41, ' +
    'Chinese 29, Korean 63, English / none 0; Urdu none');
  (* the TySh table is the Txt2 one without Chinese and Japanese *)
  Ok := True;
  for I := 0 to 37 do
  begin
    if I < 29 then J := I else J := I + 2;
    if TxsPsdLangTag(I) <> TxsPsdTxt2LangTag(J) then Ok := False;
  end;
  Check(Ok, 'TySh 0..28 = Txt2 0..28, TySh 29..37 = Txt2 31..39 (the enumeration without Chinese and Japanese)');
  (* every language of either table is in the picker, and back *)
  Ok := True;
  for I := 0 to TxsPsdTxt2MaxLang do
    if (TxsPsdTxt2LangTag(I) <> '') and ((TxsLangFind(TxsPsdTxt2LangTag(I)) < 0) or
      (TxsPsdTxt2LangTag(TxsPsdTxt2LangIndex(TxsPsdTxt2LangTag(I))) <> TxsPsdTxt2LangTag(I))) then Ok := False;
  Check(Ok, 'every Txt2 language is in the picker and its number reads back as it');
  Check((TxsLangCount = 68) and (TxsLangName(TxsLangFind('sq')) = 'Albanian') and
    (TxsLangName(TxsLangFind('LAO')) = 'Lao') and (TxsLangName(TxsLangFind('id')) = 'Indonesian') and
    (TxsLangName(TxsLangFind('km')) = 'Khmer') and (TxsLangName(TxsLangFind('my')) = 'Burmese'),
    Format('the picker: 68 languages with Albanian, Burmese, Indonesian, Khmer, Lao (%d)', [TxsLangCount]));
end;

(* ------------------------------------------------------------------------ *)
(* 2. the Txt2 block                                                        *)
(* ------------------------------------------------------------------------ *)

procedure TestBlock;
var
  B, B2: TTx2Block;
  S: UnicodeString;
  Tags: TTx2StrArray;
  Src, Out1: TBytes;
  Ch: Boolean;
  I, Obj1: Integer;
  Txt: string;
begin
  (* object 0: 'Hello' as Chinese then (inherited) the sheet's Russian;
     object 1: 'a(b)' with the sheet's language; default UK English *)
  Txt := T2Block(T2Obj('Hello', T2Run(2, 29) + ' ' + T2Run(4, -1)) + ' ' +
    T2Obj('a(b)', T2Run(5, -1)), 18, 14);
  B := NewBlock(Txt);
  try
    Check(B.Ok and B.Numbered and (B.ObjectCount = 2), 'Txt2: a numbered block of two objects');
    Check(B.ObjectText(0, S) and (S = 'Hello') and B.ObjectText(1, S) and (S = 'a(b)'),
      'Txt2: the objects'' texts (the final CR dropped, escapes read)');
    Check((RunsStr(B, 0) = '2/29 4/18') and (RunsStr(B, 1) = '5/18') and (B.DefaultLang = 14),
      'Txt2: run languages from the run''s sheet and its parent sheet (' + RunsStr(B, 0) + '; ' + RunsStr(B, 1) + ')');
    (* patch object 0: H e Chinese still, l l Japanese, o CR Farsi *)
    SetLength(Tags, 6);
    Tags[0] := 'ZHS '; Tags[1] := 'ZHS '; Tags[2] := 'JAN '; Tags[3] := 'JAN '; Tags[4] := 'FAR '; Tags[5] := 'fa';
    Src := Copy(B.Data, 0, Length(B.Data));
    Out1 := Tx2PatchLangs(B, 0, Tags, Ch);
    B2 := TTx2Block.Create(Out1, 0, Length(Out1));
    try
      Check(Ch and B2.Ok and (B2.ObjectCount = 2) and (RunsStr(B2, 0) = '2/29 2/30 2/41') and (RunsStr(B2, 1) = '5/18'),
        'Txt2 patch: a run split where the language changes, /38 set and added (' + RunsStr(B2, 0) + ')');
      Check(B2.ObjectText(0, S) and (S = 'Hello'), 'Txt2 patch: the text kept');
      Obj1 := B2.ObjectNode(0);
      I := B2.Child(B2.Child(Obj1, '1'), '2');
      Check((I >= 0) and (B2.Nodes[I].Kind = t2Array) and (B2.Nodes[I].Count = 0) and
        (AsStr(B2.Data, B2.Nodes[I].VOfs, B2.Nodes[I].VEnd - B2.Nodes[I].VOfs) = '[ ]'),
        'Txt2 patch: the object''s cached layout emptied to [ ]');
      (* the bytes before the object's runs and the second object unchanged *)
      I := B.Nodes[B.Child(B.Child(B.Child(B.ObjectNode(0), '0'), '6'), '0')].VOfs;
      Check((Length(Out1) > I) and CompareMem(@Out1[0], @Src[0], I) and
        (Pos(AsStr(B.Data, B.Nodes[B.ObjectNode(1)].VOfs, B.Nodes[B.ObjectNode(1)].VEnd - B.Nodes[B.ObjectNode(1)].VOfs),
        AsStr(Out1, 0, Length(Out1))) > 0), 'Txt2 patch: every other byte kept');
    finally
      B2.Free;
    end;
    (* the same languages: no change *)
    SetLength(Tags, 6);
    Tags[0] := 'ZHS '; Tags[1] := 'ZHS ';
    for I := 2 to 5 do Tags[I] := 'RUS ';
    Tx2PatchLangs(B, 0, Tags, Ch);
    Check(not Ch, 'Txt2 patch: languages as they were change nothing');
    (* none over Russian: the default (UK English) *)
    for I := 0 to 5 do Tags[I] := '';
    Out1 := Tx2PatchLangs(B, 0, Tags, Ch);
    B2 := TTx2Block.Create(Out1, 0, Length(Out1));
    try
      Check(Ch and (RunsStr(B2, 0) = '2/14 4/14'), 'Txt2 patch: no language written as the document default (' +
        RunsStr(B2, 0) + ')');
    finally
      B2.Free;
    end;
  finally
    B.Free;
  end;
  (* the named format of Photoshop CS: counted, not read *)
  B := NewBlock(#10#10'<<'#10#9'/DocumentResources << /FontSet [ ] >>'#10#9'/DocumentObjects'#10#9'<<'#10#9#9 +
    '/TextObjects [ << /Model << /Text ' + T2Str('x') + ' >> >> << >> << >> ] >> >>'#0#0);
  try
    Check(B.Ok and not B.Numbered and (B.ObjectCount = 3), Format('Txt2: the old named format, three objects (%d)', [B.ObjectCount]));
  finally
    B.Free;
  end;
  B := NewBlock(' /98 << /0 14 >> /1 << /1 [ << /0 ( >> ] >>');
  try
    Check(not B.Ok and (B.ObjectCount = -1), 'Txt2: a broken block is refused');
  finally
    B.Free;
  end;
end;

(* ------------------------------------------------------------------------ *)
(* 3. PSD round trips                                                       *)
(* ------------------------------------------------------------------------ *)

procedure TestPsdLangs(Expect: TStringList);
var
  I, N, Idx, Bad, BadNum, BadBlock: Integer;
  Tag, F, Want, Got, Why: string;
  D, D2: TImgDocument;
  T: TImgTextObject;
  Need: Boolean;
  M: TTxModel;
  St: TTxStyle;
  K: TBytes;
  Ofs, Len: Integer;
  Sig, Key: string;
  NewK, TyB: TBytes;
  Ty: TPsdTySh;
begin
  Bad := 0;
  BadNum := 0;
  BadBlock := 0;
  Why := '';
  for I := 0 to TxsLangCount - 1 do
  begin
    Tag := TxsLangTag(I);
    F := OutDir + 'lang_' + Trim(Tag) + '.psd';
    D := TImgDocument.Create(120, 60, MakePixel(255, 255, 255, 255));
    try
      AddText(D, 'Abc', Tag);
      SaveImageFile(D, F);
    finally
      D.Free;
    end;
    N := TxsPsdLangIndex(Tag);
    if N < 0 then N := 0;
    Need := TxsPsdLangTag(N) <> Tag;
    Expect.Add(F + #9 + IntToStr(N) + #9 + IntToStr(Ord(Need)));
    D2 := LoadImageFile(F);
    try
      T := FirstText(D2);
      if (T = nil) or (T.Model.Runs[0].Style.Lang <> Tag) then
      begin
        Inc(Bad);
        if T <> nil then Why := Why + ' ' + Trim(Tag) + '>' + Trim(T.Model.Runs[0].Style.Lang);
      end;
      if (T = nil) or (TyShLangs(T, Idx) <> IntToStr(N)) then Inc(BadNum);
      if (T = nil) or (HasKeepBlock(T.PsdKeep, 'fxLn') <> Need) then Inc(BadBlock);
    finally
      D2.Free;
    end;
  end;
  Check(Bad = 0, Format('PSD: every one of the picker''s %d languages reads back (%d not%s)', [TxsLangCount, Bad, Why]));
  Check(BadNum = 0, Format('PSD: the TySh number Photoshop has for each (0 for the languages without one; %d not)', [BadNum]));
  Check(BadBlock = 0, Format('PSD: the ''fxLn'' block exactly where the TySh cannot hold the language (%d not)', [BadBlock]));
  (* Farsi: 37 in the TySh (as Photoshop), Farsi in FMXPaint *)
  D2 := LoadImageFile(OutDir + 'lang_FAR.psd');
  try
    T := FirstText(D2);
    Check((T <> nil) and (TyShLangs(T, Idx) = '37') and (T.Model.Runs[0].Style.Lang = 'FAR '),
      'PSD: Farsi written as Photoshop does (TySh 37) and read back as Farsi, not Arabic');
    (* a layer Photoshop set to Russian: the TySh reads 18, the 'fxLn' block
       (Farsi over Arabic) no longer applies *)
    if T <> nil then
    begin
      M := T.Model.Clone;
      try
        St := M.Runs[0].Style;
        St.Lang := 'RUS ';
        M.SetStyle(0, M.Len, St, [sfLang]);
        Ty.Ok := False;
        TyB := PsdBuildTySh(Ty, M);
      finally
        M.Free;
      end;
      K := T.PsdKeep;
      NewK := nil;
      I := 0;
      while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
      begin
        if Key = 'TySh' then PsdKeepAdd(NewK, Sig, Key, TyB, 0, Length(TyB))
        else PsdKeepAdd(NewK, Sig, Key, K, Ofs, Len);
        Inc(I);
      end;
      T.PsdKeep := NewK;
      PsdKeepSeal(T);
      SaveImageFile(D2, OutDir + 'lang_FAR_ru.psd');
    end;
  finally
    D2.Free;
  end;
  D2 := LoadImageFile(OutDir + 'lang_FAR_ru.psd');
  try
    T := FirstText(D2);
    Check((T <> nil) and HasKeepBlock(T.PsdKeep, 'fxLn') and (T.Model.Runs[0].Style.Lang = 'RUS '),
      'PSD: an ''fxLn'' block whose TySh reads another language now is not applied (Russian, not Farsi)');
  finally
    D2.Free;
  end;
  (* several languages in one layer *)
  D := TImgDocument.Create(200, 60, MakePixel(255, 255, 255, 255));
  try
    T := AddText(D, 'abcdefgh', 'ZHS ');
    St := T.Model.Runs[0].Style;
    St.Lang := 'FAR ';
    T.Model.SetStyle(2, 2, St, [sfLang]);
    St.Lang := 'RUS ';
    T.Model.SetStyle(4, 2, St, [sfLang]);
    St.Lang := '';
    T.Model.SetStyle(6, 1, St, [sfLang]);
    T.Render;
    F := OutDir + 'lang_mixed.psd';
    SaveImageFile(D, F);
    Expect.Add(F + #9 + '0' + #9 + '1');
  finally
    D.Free;
  end;
  D2 := LoadImageFile(F);
  try
    T := FirstText(D2);
    Want := 'ZHS,ZHS,FAR,FAR,RUS,RUS,,ZHS';
    if T <> nil then Got := LangsOf(T.Model) else Got := '';
    Check((T <> nil) and (Got = Want) and (TyShLangs(T, Idx) = '0,37,18,-,0'),
      'PSD: a layer of Chinese, Farsi, Russian and none reads back (' + Got + '; TySh ' + TyShLangs(T, Idx) + ')');
  finally
    D2.Free;
  end;
end;

procedure TestPsdTools(Expect: TStringList);
var
  LF: string;
  A: array of string;
begin
  LF := OutDir + 'expect.txt';
  Expect.SaveToFile(LF);
  if (Python = '') or not FileExists(TestsDir + 'TestText18_check.py') or
    (ExecuteProcess(Python, ['-c', 'import psd_tools']) <> 0) then
  begin
    WriteLn('SKIP: psd-tools check');
    Exit;
  end;
  SetLength(A, 2);
  A[0] := TestsDir + 'TestText18_check.py';
  A[1] := LF;
  Flush(Output);
  Check(ExecuteProcess(Python, A) = 0, Format('psd-tools reads the %d files: their TySh Language and the ''fxLn'' block',
    [Expect.Count]));
end;

(* ------------------------------------------------------------------------ *)
(* 4. the Txt2 block in a PSD                                               *)
(* ------------------------------------------------------------------------ *)

procedure TestPsdTxt2;
var
  D, D2: TImgDocument;
  T, T2: TImgTextObject;
  B: TTx2Block;
  G: TBytes;
  Blk: string;
  Idx, Idx2, I: Integer;
  St: TTxStyle;
  S: UnicodeString;
  Before: TBytes;
begin
  (* a file with one layer; then a block whose object 0 is it, Chinese then
     Farsi *)
  D := TImgDocument.Create(160, 60, MakePixel(255, 255, 255, 255));
  try
    AddText(D, 'Hello', 'RUS ');
    SaveImageFile(D, OutDir + 'txt2_0.psd');
  finally
    D.Free;
  end;
  D := LoadImageFile(OutDir + 'txt2_0.psd');
  try
    Blk := T2Block(T2Obj('Hello', T2Run(3, 29) + ' ' + T2Run(3, 41)) + ' ' + T2Obj('Other', T2Run(6, 0)), 0, 0);
    G := AsBytes(Blk);
    PsdKeepAdd(D.PsdGlobalKeep, '8BIM', 'Txt2', G, 0, Length(G));
    SaveImageFile(D, OutDir + 'txt2_1.psd');
  finally
    D.Free;
  end;
  D := LoadImageFile(OutDir + 'txt2_1.psd');
  try
    T := FirstText(D);
    Check((T <> nil) and (LangsOf(T.Model) = 'ZHS,ZHS,ZHS,FAR,FAR') and (TyShLangs(T, Idx) = '18') and (Idx = 0),
      'Txt2 in a PSD: the layer''s object gives its languages over the TySh''s Russian (' + LangsOf(T.Model) + ')');
    (* a language-only edit: Japanese for all *)
    if T <> nil then
    begin
      St := T.Model.Runs[0].Style;
      St.Lang := 'JAN ';
      T.Model.SetStyle(0, T.Model.Len, St, [sfLang]);
      T.Render;
      SaveImageFile(D, OutDir + 'txt2_2.psd');
    end;
  finally
    D.Free;
  end;
  D := LoadImageFile(OutDir + 'txt2_2.psd');
  try
    T := FirstText(D);
    B := DocBlock(D);
    try
      Check((T <> nil) and (B <> nil) and (RunsStr(B, 0) = '3/30 3/30') and (RunsStr(B, 1) = '6/0') and
        (TyShLangs(T, Idx) = '0') and (Idx = 0) and (LangsOf(T.Model) = 'JAN,JAN,JAN,JAN,JAN'),
        'Txt2 in a PSD: a language-only edit goes into the layer''s object (Japanese 30), its TextIndex kept (' +
        RunsStr(B, 0) + ')');
      I := B.Child(B.Child(B.ObjectNode(0), '1'), '2');
      Check((I >= 0) and (B.Nodes[I].Count = 0) and (B.Nodes[B.Child(B.Child(B.ObjectNode(1), '1'), '2')].Count = 1),
        'Txt2 in a PSD: that object''s cached layout emptied, the other''s kept');
      if B <> nil then Before := Copy(B.Data, 0, Length(B.Data)) else Before := nil;
    finally
      B.Free;
    end;
    (* more than the language: the text *)
    if T <> nil then
    begin
      T.Model.ReplaceRange(0, 1, 'J');
      T.Render;
    end;
    (* and a new layer *)
    T2 := AddText(D, 'New', 'ETI ');
    SaveImageFile(D, OutDir + 'txt2_3.psd');
  finally
    D.Free;
  end;
  D := LoadImageFile(OutDir + 'txt2_3.psd');
  try
    T := TextLayer(D, 'Jello');
    T2 := TextLayer(D, 'New');
    B := DocBlock(D);
    Idx := -9;
    Idx2 := -9;
    if T <> nil then Blk := TyShLangs(T, Idx) else Blk := '';
    if T2 <> nil then TyShLangs(T2, Idx2);
    try
      Check((T <> nil) and (B <> nil) and (Blk = '0') and (Idx = 2) and
        (Length(B.Data) = Length(Before)) and CompareMem(@B.Data[0], @Before[0], Length(Before)),
        Format('Txt2 in a PSD: an edited text gets an index no object has (%d), the block unchanged', [Idx]));
      Check((T <> nil) and (LangsOf(T.Model) = 'JAN,JAN,JAN,JAN,JAN'), 'Txt2 in a PSD: its Japanese read back from ' +
        'the ''fxLn'' block (' + LangsOf(T.Model) + ')');
      Check((T2 <> nil) and (TyShLangs(T2, I) = '0') and (Idx2 = 3) and (T2.Model.Runs[0].Style.Lang = 'ETI '),
        Format('Txt2 in a PSD: a new layer gets the next free index (%d), its Estonian read back', [Idx2]));
      Check((B <> nil) and B.ObjectText(0, S) and (S = 'Hello'), 'Txt2 in a PSD: the old object stays (Photoshop drops it)');
    finally
      B.Free;
    end;
  finally
    D.Free;
  end;
  (* no block: nothing changes (TextIndex 0, no block written) *)
  D := TImgDocument.Create(160, 60, MakePixel(255, 255, 255, 255));
  try
    AddText(D, 'One', 'ZHS ');
    AddText(D, 'Two', '');
    SaveImageFile(D, OutDir + 'txt2_none.psd');
  finally
    D.Free;
  end;
  D := LoadImageFile(OutDir + 'txt2_none.psd');
  try
    B := DocBlock(D);
    T := TextLayer(D, 'One');
    T2 := TextLayer(D, 'Two');
    Check((B = nil) and (T <> nil) and (T2 <> nil) and (TyShLangs(T, Idx) = '0') and (Idx = 0) and
      (TyShLangs(T2, Idx2) <> '?') and (Idx2 = 0) and (T.Model.Runs[0].Style.Lang = 'ZHS ') and
      (T2.Model.Runs[0].Style.Lang = ''), 'PSD without a Txt2 block: TextIndex 0 as before, no block written, Chinese kept');
    B.Free;
  finally
    D.Free;
  end;
end;

(* ------------------------------------------------------------------------ *)
(* 5. Photoshop-made files                                                  *)
(* ------------------------------------------------------------------------ *)

(* a Photoshop file's layer set to another language: its Txt2 object gets
   it, its TextIndex and the other objects stay *)
procedure RefEdit(const F, Layer, Tag: string);
var
  D: TImgDocument;
  T: TImgTextObject;
  B, B2: TTx2Block;
  St: TTxStyle;
  Idx, Idx2, N, I, Same: Integer;
  S, S2: UnicodeString;
  L1, G1, L2, G2: TTx2IntArray;
  Out1: string;
begin
  Out1 := OutDir + 'edited_' + ChangeFileExt(ExtractFileName(F), '.psd');
  Idx := -1;
  N := -1;
  B := nil;
  D := LoadImageFile(F);
  try
    T := TextLayer(D, TxUni(Layer));
    if T = nil then
    begin
      Check(False, F + ': no layer ' + Layer);
      Exit;
    end;
    TyShLangs(T, Idx);
    B := DocBlock(D);
    St := T.Model.Runs[0].Style;
    St.Lang := Tag;
    T.Model.SetStyle(0, T.Model.Len, St, [sfLang]);
    T.Render;
    SaveImageFile(D, Out1);
  finally
    D.Free;
  end;
  D := LoadImageFile(Out1);
  try
    T := TextLayer(D, TxUni(Layer));
    B2 := DocBlock(D);
    try
      if T <> nil then TyShLangs(T, Idx2) else Idx2 := -9;
      Check((T <> nil) and (B <> nil) and (B2 <> nil) and (Idx2 = Idx) and (Idx >= 0) and
        (B2.ObjectCount = B.ObjectCount) and B2.ObjectRuns(Idx, L2, G2) and (Length(G2) > 0) and
        (G2[0] = TxsPsdTxt2LangIndex(Tag)) and (Trim(T.Model.Runs[0].Style.Lang) = Tag),
        Format('%s: layer "%s" set to %s: its Txt2 object %d has it (%d), TextIndex kept', [ExtractFileName(F), Layer,
        Tag, Idx, TxsPsdTxt2LangIndex(Tag)]));
      (* every other object as it was *)
      Same := 0;
      if (B <> nil) and (B2 <> nil) then
        for I := 0 to B.ObjectCount - 1 do
          if (I <> Idx) and B.ObjectText(I, S) and B2.ObjectText(I, S2) and (S = S2) and B.ObjectRuns(I, L1, G1) and
            B2.ObjectRuns(I, L2, G2) and (Length(L1) = Length(L2)) then Inc(Same);
      Check((B <> nil) and (Same = B.ObjectCount - 1), Format('%s: the other %d objects kept', [ExtractFileName(F), Same]));
    finally
      B2.Free;
    end;
  finally
    D.Free;
    B.Free;
  end;
end;

procedure TestRefs;
var
  L, P: TStringList;
  I, Done: Integer;
  D: TImgDocument;
  T: TImgTextObject;
  F, Last: string;
begin
  F := GetEnvironmentVariable('FMX_TEXT18_REFS');
  if (F = '') or not FileExists(F) then
  begin
    WriteLn('SKIP: Photoshop-made files (FMX_TEXT18_REFS)');
    Exit;
  end;
  L := TStringList.Create;
  P := TStringList.Create;
  D := nil;
  Last := '';
  try
    L.LoadFromFile(F);
    Done := 0;
    for I := 0 to L.Count - 1 do
    begin
      P.Delimiter := #9;
      P.StrictDelimiter := True;
      P.DelimitedText := L[I];
      (* 'EDIT<TAB>file<TAB>layer text<TAB>tag': the layer set to that
         language, written and read back *)
      if (P.Count >= 4) and (P[0] = 'EDIT') then
      begin
        if FileExists(P[1]) then
        begin
          Inc(Done);
          FreeAndNil(D);
          Last := '';
          RefEdit(P[1], P[2], P[3]);
        end;
        Continue;
      end;
      if (P.Count < 3) or not FileExists(P[0]) then Continue;
      Inc(Done);
      (* each file read once *)
      if P[0] <> Last then
      begin
        FreeAndNil(D);
        Last := P[0];
        try
          D := LoadImageFile(P[0]);
        except
          D := nil;
        end;
      end;
      T := TextLayer(D, TxUni(P[1]));
      Check((T <> nil) and (Trim(T.Model.Runs[0].Style.Lang) = P[2]),
        Format('%s: layer "%s" reads as "%s"', [ExtractFileName(P[0]), P[1], P[2]]));
    end;
    Check(Done > 0, Format('Photoshop-made files found: %d', [Done]));
  finally
    D.Free;
    L.Free;
    P.Free;
  end;
end;

var
  Expect: TStringList;
begin
  Passed := 0;
  Failed := 0;
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir = '' then TestsDir := ExtractFilePath(ParamStr(0));
  TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_text18/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  TestTables;
  TestBlock;
  Expect := TStringList.Create;
  try
    TestPsdLangs(Expect);
    TestPsdTools(Expect);
  finally
    Expect.Free;
  end;
  TestPsdTxt2;
  TestRefs;
  WriteLn(Format('TestText18: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
