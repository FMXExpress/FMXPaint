program TestText17;

(*
  FMXPaint - engine tests for the text17 work:

  1. GPOS mark attachment as HarfBuzz 15 applies it (its issue 5514): a
     mark takes the cross-direction (y) offset its base has when it
     attaches, with the offsets along the base's cursive chain; later
     moves of the base across the line do not carry it, moves along the
     line do. Synthetic fonts (TestText17_ref.py, fontTools) with a mark
     to mark lookup with a mark filtering set, one with a mark attachment
     type, single adjustments of a base before and after the mark
     attachment and cursive chains before and after it; TxsShape's
     glyphs, advances and offsets against uharfbuzz's. With
     FMX_TEXT16_FONTS: the Tibetan word 0F65.0F37.0FC6 of Noto Serif
     Tibetan (HarfBuzz y -3; round 16 drew 47).
  2. the languages of the text options bar's picker (TxsLangCount /
     TxsLangName / TxsLangTag / TxsLangFind), and Photoshop's text engine
     language numbers corrected after Photoshop 2026's own files (Patchy's
     docs/txt2.md): Croatian 29, Hebrew 30, Slovenian 31, Lithuanian 34,
     Latvian 35, Slovak 36, Arabic 37; Chinese and Japanese none.
  3. the language through the text style command ('text.set lang=', what
     the picker runs on a selected text layer) with undo and redo, its
     macro text, and the TySh round trip of the new numbers.

  Working files go to FMX_TEST_OUT (default /tmp/fxt_text17/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgMacro, ImgTextLayer, ImgOtKern, ImgOtGsub, ImgTextShape,
  ImgPsdText, ImgEngineData, ImgTextCmds;

var
  Passed, Failed: Integer;
  OutDir, TestsDir, FontsDir: string;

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

function ReadBytes(const F: string): TBytes;
var
  S: TFileStream;
begin
  Result := nil;
  S := TFileStream.Create(F, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, S.Size);
    if S.Size > 0 then S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

function RunPy(const Script: string; const Args: array of string): Boolean;
var
  A: array of string;
  K: Integer;
begin
  SetLength(A, 2 + Length(Args));
  A[0] := '-I';
  A[1] := Script;
  for K := 0 to High(Args) do A[2 + K] := Args[K];
  Flush(Output);
  Result := ExecuteProcess(Python, A) = 0;
end;

(* the glyphs of TxsShape as HarfBuzz's lines: 'gid adv xoff yoff|...' *)
function ShapeLine(G: TOtGsub; Ot: TOtKern; const Hex: string): string;
var
  L: TStringList;
  Codes: TOtCardArray;
  Gl: TTxsGlyphArray;
  J: Integer;
  Scr: string;
begin
  Result := '';
  L := TStringList.Create;
  try
    L.Delimiter := '.';
    L.StrictDelimiter := True;
    L.DelimitedText := Hex;
    SetLength(Codes, L.Count);
    Scr := 'DFLT';
    for J := 0 to L.Count - 1 do
    begin
      Codes[J] := StrToInt('$' + L[J]);
      if (Scr = 'DFLT') and (OtScriptOf(Codes[J]) <> 'DFLT') then Scr := OtScriptOf(Codes[J]);
    end;
    if not TxsShape(G, Ot, Codes, 0, 0, Scr, '', TxsKern or TxsLiga, Gl) then Exit;
    for J := 0 to High(Gl) do
    begin
      if J > 0 then Result := Result + '|';
      Result := Result + Format('%d %d %d %d', [Gl[J].Gid, Gl[J].XAdv, Gl[J].XOff, Gl[J].YOff]);
    end;
  finally
    L.Free;
  end;
end;

(* the words against HarfBuzz's lines in RefFile; the number that match *)
function CompareFont(const FontFile, What: string; const Words: array of string): Integer;
var
  Fnt, Gs, Gd: TBytes;
  Ot: TOtKern;
  G: TOtGsub;
  Hb: TStringList;
  I: Integer;
  Ours, RefF: string;
  A: array of string;
begin
  Result := 0;
  RefF := OutDir + ChangeFileExt(ExtractFileName(FontFile), '') + '_hb.txt';
  SetLength(A, 3 + Length(Words));
  A[0] := 'shape';
  A[1] := FontFile;
  A[2] := RefF;
  for I := 0 to High(Words) do A[3 + I] := Words[I];
  if not RunPy(TestsDir + 'TestText17_ref.py', A) then
  begin
    Check(False, What + ': HarfBuzz''s references');
    Exit;
  end;
  Hb := TStringList.Create;
  Fnt := ReadBytes(FontFile);
  Ot := TOtKern.Create;
  G := TOtGsub.Create;
  try
    Hb.LoadFromFile(RefF);
    Ot.LoadFont(Fnt);
    Ot.Features := OtAllGposFeatures;
    SfntTable(Fnt, 'GSUB', 0, Gs);
    SfntTable(Fnt, 'GDEF', 0, Gd);
    G.Load(Gs, Gd);
    for I := 0 to High(Words) do
    begin
      Ours := ShapeLine(G, Ot, Words[I]);
      if (I < Hb.Count) and (Ours = Hb[I]) then Inc(Result)
      else
      begin
        WriteLn('    ', Words[I], ': ours ', Ours);
        if I < Hb.Count then WriteLn('      HarfBuzz ', Hb[I]);
      end;
    end;
  finally
    G.Free;
    Ot.Free;
    Hb.Free;
  end;
end;

(* ====================================================================== *)
(* 1. mark attachment                                                      *)
(* ====================================================================== *)

procedure TestMarks;
const
  W1: array[0..9] of string = (
    '61.301.302',          (* m2 on m1 (filtering set), m1 then on the base *)
    '61.301.303.302',      (* m3 (not in the set) skipped *)
    '61.301.303.304',      (* mark attachment type: m3 skipped, m4 on m1 *)
    '61.302',              (* m2 alone: no mark before it *)
    '61.303.301.302',      (* m1 after m3 *)
    '62.301.302',          (* the base moved up before: the marks follow *)
    '63.301.302',          (* the base moved up after: they do not *)
    '64.64.64.301',        (* a cursive chain before: the mark follows it *)
    '64.64.301.302',
    '62.301.304.302');
  W2: array[0..2] of string = ('64.64.64.301', '64.64.301.302', '61.301.302');
var
  N: Integer;
  P: string;
begin
  if not RunPy(TestsDir + 'TestText17_ref.py', ['fonts', OutDir]) then
  begin
    WriteLn('SKIP: the synthetic mark fonts (python3 with fontTools and uharfbuzz needed)');
    Exit;
  end;
  N := CompareFont(OutDir + 'marks1.ttf', 'marks1', W1);
  Check(N = Length(W1), Format('marks1.ttf: %d/%d strings HarfBuzz''s glyphs, advances and offsets ' +
    '(mark filtering set, mark attachment type, base moves before / after, cursive chain first)', [N, Length(W1)]));
  N := CompareFont(OutDir + 'marks2.ttf', 'marks2', W2);
  Check(N = Length(W2), Format('marks2.ttf: %d/%d strings (the cursive chain after the mark attachment)', [N, Length(W2)]));
  P := '';
  if FontsDir <> '' then P := FontsDir + 'NotoSerifTibetan-Regular.ttf';
  if (P = '') or not FileExists(P) then
    WriteLn('SKIP: the Tibetan word (NotoSerifTibetan-Regular.ttf not found; set FMX_TEXT16_FONTS)')
  else
  begin
    N := CompareFont(P, 'tibt', ['F65.F37.FC6', 'F40.F37.FC6', 'F65.FC6', 'F65.F37']);
    Check(N = 4, Format('Noto Serif Tibetan: 0F65.0F37.0FC6 and its neighbours as HarfBuzz (%d/4)', [N]));
  end;
end;

(* ====================================================================== *)
(* 2. the languages                                                        *)
(* ====================================================================== *)

procedure TestLangs;
var
  I: Integer;
  Sorted, Back, Distinct: Boolean;
  Codes: array[0..7] of string;
begin
  (* text18: 68 with Albanian, Burmese, Indonesian, Khmer and Lao *)
  Check(TxsLangCount = 68, Format('the picker lists 68 languages (%d)', [TxsLangCount]));
  Sorted := True;
  Back := True;
  Distinct := True;
  for I := 0 to TxsLangCount - 1 do
  begin
    if (I > 0) and (CompareText(TxsLangName(I - 1), TxsLangName(I)) >= 0) then Sorted := False;
    if (Length(TxsLangTag(I)) <> 4) or (TxsOtLangTag(TxsLangTag(I)) <> TxsLangTag(I)) or
      (TxsLangFind(TxsLangTag(I)) <> I) then Back := False;
    if (I > 0) and (TxsLangFind(TxsLangTag(I)) < I) then Distinct := False;
  end;
  Check(Sorted, 'the languages in alphabetical order');
  Check(Back and Distinct, 'each language''s tag is its own and finds it back');
  Codes[0] := 'sr'; Codes[1] := 'ru'; Codes[2] := 'mr'; Codes[3] := 'hi';
  Codes[4] := 'mk'; Codes[5] := 'pl'; Codes[6] := 'tr'; Codes[7] := 'nb';
  Back := True;
  for I := 0 to High(Codes) do
    if (TxsLangFind(Codes[I]) < 0) or (TxsLangTag(TxsLangFind(Codes[I])) <> TxsOtLangTag(Codes[I])) then Back := False;
  Check(Back, 'BCP 47 codes find their language (sr, ru, mr, hi, mk, pl, tr, nb)');
  Check((TxsLangName(TxsLangFind('sr')) = 'Serbian') and (TxsLangName(TxsLangFind('MAR')) = 'Marathi') and
    (TxsLangName(TxsLangFind('nn')) = 'Norwegian Nynorsk') and (TxsLangFind('') = -1) and (TxsLangFind('xx') = -1) and
    (TxsLangFind('KSH') = -1) and (TxsLangName(-1) = '') and (TxsLangTag(68) = ''),
    'names: Serbian, Marathi, Norwegian Nynorsk; none for empty and unknown');
  (* every language Photoshop has a number for is listed *)
  Back := True;
  for I := 0 to 37 do
    if (TxsPsdLangTag(I) <> '') and (TxsLangFind(TxsPsdLangTag(I)) < 0) then Back := False;
  Check(Back, 'every Photoshop language number has its language in the picker');
  Check((TxsPsdLangTag(29) = 'HRV ') and (TxsPsdLangTag(30) = 'IWR ') and (TxsPsdLangTag(31) = 'SLV ') and
    (TxsPsdLangTag(34) = 'LTH ') and (TxsPsdLangTag(35) = 'LVI ') and (TxsPsdLangTag(36) = 'SKY ') and
    (TxsPsdLangTag(37) = 'ARA ') and (TxsPsdLangTag(32) = 'BEL ') and (TxsPsdLangTag(33) = 'SQI ') and
    (TxsPsdLangTag(38) = ''), 'Photoshop 2026''s numbers: Croatian 29, Hebrew 30, Slovenian 31, Lithuanian 34, ' +
    'Latvian 35, Slovak 36, Arabic 37 (text18: 32 Belarusian, 33 Albanian, inferred)');
  Check((TxsPsdLangIndex('hr') = 29) and (TxsPsdLangIndex('he') = 30) and (TxsPsdLangIndex('SLV') = 31) and
    (TxsPsdLangIndex('lt') = 34) and (TxsPsdLangIndex('ar') = 37) and (TxsPsdLangIndex('fa') = 37) and
    (TxsPsdLangIndex('zh') = -1) and (TxsPsdLangIndex('ja') = -1) and (TxsPsdLangIndex('ko') = -1),
    'numbers written: Farsi as Arabic (37) as Photoshop; Chinese, Japanese, Korean none');
  Check((TxsPsdLangTag(1) = 'FIN ') and (TxsPsdLangTag(3) = 'FRA ') and (TxsPsdLangTag(6) = 'DEU ') and
    (TxsPsdLangTag(9) = 'NYN ') and (TxsPsdLangTag(15) = 'NLD ') and (TxsPsdLangTag(17) = 'CAT ') and
    (TxsPsdLangTag(21) = 'SRB ') and (TxsPsdLangTag(28) = 'HUN ') and (TxsPsdLangTag(14) = ''),
    'the numbers 0 to 28 as before (Finnish 1, Canadian French 3, Swiss German 6, Nynorsk 9, Dutch 15, ' +
    'Catalan 17, Serbian 21, Hungarian 28; English UK as none)');
end;

(* ====================================================================== *)
(* 3. the style command and PSD                                            *)
(* ====================================================================== *)

procedure Run(D: TImgDocument; U1: TUndoStack; const Id, Params: string);
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.Decode(Params);
    if U1 <> nil then U1.Push(Id);
    ExecuteMacroCommand(D, Id, P);
  finally
    P.Free;
  end;
end;

function TextOf(D: TImgDocument): TImgTextObject;
begin
  if D.ActiveLayer is TImgTextObject then Result := TImgTextObject(D.ActiveLayer) else Result := nil;
end;

procedure TestCommand;
var
  D: TImgDocument;
  Un: TUndoStack;
  T: TImgTextObject;
  S: TTxStyle;
  P: TMacroParams;
  Ok: Boolean;
  I: Integer;
begin
  D := TImgDocument.Create(200, 100, MakePixel(255, 255, 255, 255));
  Un := TUndoStack.Create(D);
  try
    S := DefaultTxStyle;
    S.Size := 20;
    T := TImgTextObject.CreateText('Text', NewPointTextModel('abcd', S, 10, 50));
    T.Render;
    D.AddObject(T);
    (* what the picker runs: Serbian on the whole layer *)
    P := TMacroParams.Create;
    try
      P.SetStr('lang', Trim(TxsLangTag(TxsLangFind('sr'))));
      Check(P.Encode = 'lang=SRB', 'the picker''s macro: ' + P.Encode);
      Un.Push(TextCmdSet);
      ExecuteMacroCommand(D, TextCmdSet, P);
    finally
      P.Free;
    end;
    T := TextOf(D);
    Ok := T <> nil;
    if Ok then
      for I := 0 to High(T.Model.Runs) do
        if T.Model.Runs[I].Style.Lang <> 'SRB ' then Ok := False;
    Check(Ok, 'text.set lang=SRB: the whole layer Serbian');
    Run(D, Un, TextCmdSet, 'lang=');
    T := TextOf(D);
    Check((T <> nil) and (T.Model.Runs[0].Style.Lang = ''), 'text.set lang= (Default): no language');
    Un.Undo;
    T := TextOf(D);
    Check((T <> nil) and (T.Model.Runs[0].Style.Lang = 'SRB '), 'undo: Serbian again');
    Un.Undo;
    T := TextOf(D);
    Check((T <> nil) and (T.Model.Runs[0].Style.Lang = ''), 'undo: no language again');
    Un.Redo;
    T := TextOf(D);
    Check((T <> nil) and (T.Model.Runs[0].Style.Lang = 'SRB '), 'redo: Serbian');
    Run(D, Un, TextCmdSet, 'start=1 length=2 lang=mr');
    T := TextOf(D);
    Check((T <> nil) and (T.Model.StyleAt(0).Lang = 'SRB ') and (T.Model.StyleAt(1).Lang = 'MAR ') and
      (T.Model.StyleAt(3).Lang = 'SRB '), 'text.set on a range: Marathi inside Serbian');
  finally
    Un.Free;
    D.Free;
  end;
end;

procedure TestPsd;
const
  Tags: array[0..5] of string = ('HRV ', 'IWR ', 'SLV ', 'LTH ', 'SKY ', 'ARA ');
  Nums: array[0..5] of Integer = (29, 30, 31, 34, 36, 37);
var
  M, M2: TTxModel;
  S: TTxStyle;
  Ty: TPsdTySh;
  B: TBytes;
  Root, SSD: TEdNode;
  K: Integer;
  Ok: Boolean;
begin
  for K := 0 to High(Tags) do
  begin
    S := DefaultTxStyle;
    S.Size := 20;
    S.Lang := Tags[K];
    M := NewPointTextModel('abc', S, 0, 0);
    M2 := nil;
    try
      Ty.Ok := False;
      B := PsdBuildTySh(Ty, M);
      Ty := PsdParseTySh(B, 0, Length(B));
      Root := PsdTyShEngine(Ty);
      try
        SSD := nil;
        if Root <> nil then SSD := Root.Path('EngineDict/StyleRun/RunArray/0/StyleSheet/StyleSheetData');
        Ok := (SSD <> nil) and (SSD.IntOf('Language', -1) = Nums[K]);
      finally
        Root.Free;
      end;
      Ok := Ok and PsdTyShToModel(Ty, M2) and (M2.Runs[0].Style.Lang = Tags[K]);
      Check(Ok, Format('PSD: %s written as Language %d and read back', [Trim(Tags[K]), Nums[K]]));
    finally
      M.Free;
      M2.Free;
    end;
  end;
  (* Chinese has no number: not written, read back as none *)
  S := DefaultTxStyle;
  S.Size := 20;
  S.Lang := 'ZHS ';
  M := NewPointTextModel('abc', S, 0, 0);
  M2 := nil;
  try
    Ty.Ok := False;
    B := PsdBuildTySh(Ty, M);
    Ty := PsdParseTySh(B, 0, Length(B));
    Ok := PsdTyShToModel(Ty, M2) and (M2.Runs[0].Style.Lang = '');
    Check(Ok, 'PSD: Chinese (no Photoshop number) not written as Croatian');
  finally
    M.Free;
    M2.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir = '' then TestsDir := ExtractFilePath(ParamStr(0));
  TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_text17/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  FontsDir := GetEnvironmentVariable('FMX_TEXT16_FONTS');
  if FontsDir <> '' then FontsDir := IncludeTrailingPathDelimiter(FontsDir);
  TestLangs;
  TestCommand;
  TestPsd;
  if Python = '' then WriteLn('SKIP: against HarfBuzz (python3 needed)')
  else TestMarks;
  WriteLn(Format('TestText17: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
