program TestText4;

(*
  FMXPaint - engine tests for the text4 work:

  1. OpenType GPOS positioning (ImgOtKern.TOtKern.Position): every case of
     TestText4_hb.inc, HarfBuzz's positions (uharfbuzz; kern on / off) of
     strings in fonts installed here (class pairs, both value records,
     right-to-left placements) and in a synthetic font built by
     TestText4_mkfont.py with fontTools (single adjustment, pairs with a
     second value record, contextual positioning formats 1 to 3, chained
     contextual formats 1 to 3, lookup flags with GDEF marks and a mark
     filtering set, a language system); fonts not installed and a missing
     fontTools are skipped. Script tags and script selection.
  2. the layout uses them (TTxRasterizer.FontPositions): advances and
     placements of the glyphs, the drawn pixels move with the placement.
  3. font files (ImgFontFiles): faces read from the installed fonts' name
     / OS/2 tables, the family and style matched as fontconfig does
     (checked against fc-match when it is installed), collections; the
     rasterizer's default FontTable reads the file TextFontFileHook names.
  4. paragraph and line breaks: U+2029, CR LF and LF end paragraphs,
     U+2028 (and Photoshop's U+0003) start a new line in the paragraph:
     layout, drawing, editing, caret moves, .fxp and PSD round trips (the
     EngineData keeps CR for paragraphs, U+0003 for the line breaks;
     also read back by psd-tools when installed).

  Working files go to FMX_TEST_OUT (default /tmp/fxt_text4/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgUndo, ImgMacro, ImgPsd, ImgPsdLayers,
  ImgLayers, ImgEngineData, ImgTextLayer, ImgPsdText, ImgTextCmds, ImgOtKern, ImgFontFiles;

{$I TestText4_hb.inc}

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

function Near(A, B: Double; Tol: Double = 1e-3): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

function Style(Size: Single): TTxStyle;
begin
  Result := DefaultTxStyle;
  Result.Family := 'Arial';
  Result.Size := Size;
end;

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

function ReadBytes(const F: string): TBytes;
var
  S: TFileStream;
begin
  SetLength(Result, 0);
  if not FileExists(F) then Exit;
  S := TFileStream.Create(F, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, S.Size);
    if S.Size > 0 then S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function ReadText(const F: string): string;
var
  L: TStringList;
begin
  Result := '';
  if not FileExists(F) then Exit;
  L := TStringList.Create;
  try
    L.LoadFromFile(F);
    Result := Trim(L.Text);
  finally
    L.Free;
  end;
end;

function Split(const S: string; Sep: Char): TStringList;
begin
  Result := TStringList.Create;
  Result.Delimiter := Sep;
  Result.StrictDelimiter := True;
  Result.DelimitedText := S;
end;

(* ====================================================================== *)
(* 1. GPOS against HarfBuzz                                                *)
(* ====================================================================== *)

var
  SynthFont: string = '';

(* builds the synthetic font with TestText4_mkfont.py (fontTools) *)
function MakeSynthFont: string;
begin
  Result := OutDir + 'fx_kerntest.ttf';
  if FileExists(Result) then DeleteFile(Result);
  if (Python = '') or not FileExists(TestsDir + 'TestText4_mkfont.py') or
    (ExecuteProcess(Python, ['-c', 'import fontTools.feaLib']) <> 0) then
  begin
    Result := '';
    Exit;
  end;
  Flush(Output);
  if (ExecuteProcess(Python, ['-I', TestsDir + 'TestText4_mkfont.py', Result]) <> 0) or not FileExists(Result) then
    Result := '';
end;

(* the case's changes of the drawn positions from our positions *)
function CaseMatches(K: TOtKern; const C: string; var Shown: Integer): Boolean;
var
  F, Cs, Ds: TStringList;
  Codes: TOtCardArray;
  P: TOtPosArray;
  I, J, X, ExpX, ExpY, Tot, Sum: Integer;
  Rtl: Boolean;
  Lang, Msg: string;
begin
  Result := False;
  F := Split(C, '|');
  Cs := Split(F[3], ' ');
  Ds := Split(F[4], ' ');
  try
    Lang := F[1];
    if Lang = '-' then Lang := '';
    Rtl := F[2] = '1';
    SetLength(Codes, Cs.Count);
    for I := 0 to Cs.Count - 1 do Codes[I] := StrToInt('$' + Cs[I]);
    if not K.PositionChars(Codes, Lang, P) then
    begin
      SetLength(P, Length(Codes));
      for I := 0 to High(P) do FillChar(P[I], SizeOf(P[I]), 0);
    end;
    Result := True;
    Msg := '';
    Tot := 0;
    for I := 0 to High(P) do Inc(Tot, P[I].XAdv);
    for I := 0 to Ds.Count - 1 do
    begin
      J := Pos(',', Ds[I]);
      ExpX := StrToInt(Copy(Ds[I], 1, J - 1));
      ExpY := StrToInt(Copy(Ds[I], J + 1, MaxInt));
      (* the pen before the glyph: the advances drawn before it *)
      Sum := 0;
      if Rtl then
      begin
        for J := I + 1 to High(P) do Inc(Sum, P[J].XAdv);
      end
      else
        for J := 0 to I - 1 do Inc(Sum, P[J].XAdv);
      X := Sum + P[I].XPlace;
      if (X <> ExpX) or (P[I].YPlace <> ExpY) then
      begin
        Result := False;
        Msg := Msg + Format(' [%d: %d,%d expected %d,%d]', [I, X, P[I].YPlace, ExpX, ExpY]);
      end;
    end;
    if Tot <> StrToInt(F[5]) then
    begin
      Result := False;
      Msg := Msg + Format(' [total %d expected %s]', [Tot, F[5]]);
    end;
    if (not Result) and (Shown < 8) then
    begin
      Inc(Shown);
      WriteLn('  ', C, ':', Msg);
    end;
  finally
    F.Free;
    Cs.Free;
    Ds.Free;
  end;
end;

procedure TestGposHarfBuzz;
var
  Fi, I, Ok, Bad, N, Shown: Integer;
  K: TOtKern;
  B: TBytes;
  Name: string;
begin
  SynthFont := MakeSynthFont;
  if SynthFont = '' then WriteLn('SKIP: the synthetic font (python3 with fontTools needed)');
  for Fi := -1 to High(HbFonts) do
  begin
    if Fi < 0 then Name := SynthFont else Name := HbFonts[Fi];
    if (Name = '') or not FileExists(Name) then
    begin
      if Fi >= 0 then WriteLn('SKIP: GPOS cases of ', Name, ' (not installed)');
      Continue;
    end;
    B := ReadBytes(Name);
    K := TOtKern.Create;
    try
      Check(K.LoadFont(B), 'gpos: loads ' + ExtractFileName(Name));
      Ok := 0;
      Bad := 0;
      N := 0;
      Shown := 0;
      for I := 0 to High(HbCases) do
        if StrToInt(Copy(HbCases[I], 1, Pos('|', HbCases[I]) - 1)) = Fi then
        begin
          Inc(N);
          if CaseMatches(K, HbCases[I], Shown) then Inc(Ok) else Inc(Bad);
        end;
      Check((Bad = 0) and (N > 0), 'gpos: ' + IntToStr(Ok) + ' of ' + IntToStr(N) + ' strings of ' +
        ExtractFileName(Name) + ' positioned as HarfBuzz');
    finally
      K.Free;
    end;
  end;
end;

procedure TestScripts;
var
  T: TStringList;
begin
  Check((OtScriptOf(Ord('A')) = 'latn') and (OtScriptOf($416) = 'cyrl') and (OtScriptOf($5D0) = 'hebr') and
    (OtScriptOf($628) = 'arab') and (OtScriptOf($915) = 'deva') and (OtScriptOf($4E2D) = 'hani') and
    (OtScriptOf($3042) = 'kana') and (OtScriptOf($AC00) = 'hang') and (OtScriptOf(Ord('1')) = 'DFLT') and
    (OtScriptOf($301) = 'DFLT'), 'script: characters to OpenType scripts');
  T := TStringList.Create;
  try
    T.Text := OtScriptTags('deva');
    Check((T.Count = 6) and (T[0] = 'dev3') and (T[1] = 'dev2') and (T[2] = 'deva') and (T[3] = 'DFLT') and
      (T[4] = 'dflt') and (T[5] = 'latn'), 'script: Devanagari tags in HarfBuzz order');
    T.Text := OtScriptTags('mymr');
    Check((T[0] = 'mym2') and (T[1] = 'mymr'), 'script: Myanmar has no 3 tag');
    T.Text := OtScriptTags('latn');
    Check((T[0] = 'latn') and (T[1] = 'DFLT'), 'script: Latin');
  finally
    T.Free;
  end;
  Check(OtIsMark($301) and OtIsMark($5B4) and not OtIsMark(Ord('a')), 'script: non-spacing marks');
end;

(* language systems and scripts in the synthetic font *)
procedure TestGposSelect;
var
  K: TOtKern;
  P: TOtPosArray;
  Codes: TOtCardArray;
  G, Mk: TOtIntArray;
begin
  if SynthFont = '' then
  begin
    WriteLn('SKIP: GPOS selection (no synthetic font)');
    Exit;
  end;
  K := TOtKern.Create;
  try
    K.LoadFont(ReadBytes(SynthFont));
    SetLength(Codes, 2);
    Codes[0] := Ord('A');
    Codes[1] := Ord('V');
    K.PositionChars(Codes, '', P);
    Check(P[0].XAdv = -50, 'gpos: A V in the default language');
    K.PositionChars(Codes, 'TRK', P);
    Check(P[0].XAdv = 50, 'gpos: A V in Turkish (its own lookup on top)');
    K.PositionChars(Codes, 'XYZ', P);
    Check(P[0].XAdv = -50, 'gpos: an unknown language uses the default one');
    (* the script DFLT has no kern feature: a font with only latn kerning
       still kerns digits next to Latin letters through CharKern *)
    SetLength(G, 2);
    G[0] := K.GlyphOf(Ord('A'));
    G[1] := K.GlyphOf(Ord('V'));
    SetLength(Mk, 0);
    Check(K.Position(G, Mk, 'latn', '', P) and (P[0].XAdv = -50), 'gpos: Position by glyphs and script tag');
    Check(Length(K.LookupsFor('latn')) >= Length(K.LookupsFor('latn', 'XYZ')), 'gpos: lookups of a script');
    Check(K.GlyphKern(G[0], G[1], 'latn') = -50, 'gpos: GlyphKern');
    (* single adjustment at the end of a run, both value records *)
    SetLength(Codes, 3);
    Codes[0] := Ord('y');
    Codes[1] := Ord('T');
    Codes[2] := Ord('o');
    K.PositionChars(Codes, '', P);
    Check((P[1].XPlace = 5) and (P[1].YPlace = 10) and (P[1].XAdv = -60) and (P[2].YPlace = -20) and
      (P[2].XAdv = 15), 'gpos: a pair with both value records through a chained context');
  finally
    K.Free;
  end;
end;

(* ====================================================================== *)
(* 2. layout                                                               *)
(* ====================================================================== *)

type
  (* the box rasterizer with a font file's tables *)
  TFileFontRasterizer = class(TTxBoxRasterizer)
  public
    Path: string;
    function FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean; override;
  end;

function TFileFontRasterizer.FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean;
begin
  APath := Path;
  Index := 0;
  Result := FileExists(Path);
end;

function InkLeft(R: TRaster; Y0, Y1: Integer): Integer;
var
  X, Y: Integer;
begin
  for X := 0 to R.Width - 1 do
    for Y := Max(0, Y0) to Min(R.Height - 1, Y1) do
      if R.PixelPtr(X, Y)^.A > 0 then
      begin
        Result := X;
        Exit;
      end;
  Result := -1;
end;

function InkTop(R: TRaster): Integer;
var
  X, Y: Integer;
begin
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
      if R.PixelPtr(X, Y)^.A > 0 then
      begin
        Result := Y;
        Exit;
      end;
  Result := -1;
end;

procedure TestLayoutPositions;
var
  R: TFileFontRasterizer;
  Box: TTxBoxRasterizer;
  M: TTxModel;
  Fl, F0: TTxFlow;
  S: TTxStyle;
  Img0, Img1: TRaster;
  L0, T0, L1, T1: Integer;
  Adj: TTxGlyphAdjArray;
  Ch: TTxStrArray;
  Tf: TTxFont;
begin
  if SynthFont = '' then
  begin
    WriteLn('SKIP: layout with GPOS placements (no synthetic font)');
    Exit;
  end;
  R := TFileFontRasterizer.Create;
  R.Path := SynthFont;
  Box := TTxBoxRasterizer.Create;
  try
    Tf.Family := 'Arial';
    Tf.Bold := False;
    Tf.Italic := False;
    Tf.Size := 100;
    SetLength(Ch, 3);
    Ch[0] := 'y';
    Ch[1] := 'T';
    Ch[2] := 'o';
    Check(R.FontPositions(Tf, Ch, '', Adj) and Near(Adj[1].DX, 0.5) and Near(Adj[1].DY, 1) and
      Near(Adj[1].DAdv, -6) and Near(Adj[2].DY, -2) and Near(Adj[2].DAdv, 1.5), 'rasterizer: FontPositions in pixels');
    Check(not Box.FontPositions(Tf, Ch, '', Adj), 'rasterizer: no tables, no positions');
    S := Style(100);
    M := NewPointTextModel('yTo', S, 0, 0);
    try
      F0 := LayoutText(M, Box, 1);
      Fl := LayoutText(M, R, 1);
      try
        Check(Near(Fl.Glyphs[1].X, F0.Glyphs[1].X) and Near(Fl.Glyphs[2].X, F0.Glyphs[2].X - 6) and
          Near(Fl.Glyphs[2].Adv, F0.Glyphs[2].Adv + 1.5), 'layout: GPOS advances');
        Check(Near(Fl.Glyphs[1].OffX, 0.5) and Near(Fl.Glyphs[1].OffY, 1) and Near(Fl.Glyphs[2].OffY, -2),
          'layout: GPOS placements kept for drawing');
      finally
        Fl.Free;
        F0.Free;
      end;
      (* no kerning: no positions *)
      S.KernMode := tkNone;
      M.SetStyle(0, 3, S, [sfKernMode]);
      Fl := LayoutText(M, R, 1);
      try
        Check(Near(Fl.Glyphs[1].OffX, 0) and Near(Fl.Glyphs[2].OffY, 0), 'layout: kerning off, no placements');
      finally
        Fl.Free;
      end;
    finally
      M.Free;
    end;
    (* drawn: "x." raises the period by 30 units (3 px at 100 px) *)
    S := Style(100);
    M := NewPointTextModel('x.', S, 50, 150);
    try
      S.KernMode := tkNone;
      M.SetStyle(0, 2, S, [sfKernMode]);
      Img0 := RenderTextModel(M, R, L0, T0);
      S.KernMode := tkMetrics;
      M.SetStyle(0, 2, S, [sfKernMode]);
      Img1 := RenderTextModel(M, R, L1, T1);
      try
        Check((Img0 <> nil) and (Img1 <> nil) and (T1 + InkTop(Img1) = T0 + InkTop(Img0) - 3),
          'drawing: the placement raises the glyph (' + IntToStr(T0 + InkTop(Img0)) + ' -> ' +
          IntToStr(T1 + InkTop(Img1)) + ')');
      finally
        Img0.Free;
        Img1.Free;
      end;
    finally
      M.Free;
    end;
  finally
    R.Free;
    Box.Free;
  end;
end;

(* ====================================================================== *)
(* 3. font files                                                           *)
(* ====================================================================== *)

function FcMatch(const Pattern: string): string;
var
  F: string;
begin
  Result := '';
  if not FileExists('/usr/bin/fc-match') then Exit;
  F := OutDir + 'fcmatch.txt';
  if FileExists(F) then DeleteFile(F);
  ExecuteProcess('/bin/sh', ['-c', 'fc-match -f "%{file}" "' + Pattern + '" > ' + F]);
  Result := ReadText(F);
end;

procedure TestFontFiles;
const
  Cases: array[0..7] of string = ('DejaVu Sans|0|0', 'DejaVu Sans|1|0', 'DejaVu Sans|0|1', 'DejaVu Sans|1|1',
    'Liberation Serif|1|1', 'Carlito|1|0', 'FreeSans|0|1', 'Inter|1|0');
var
  I, Idx, Ok, N: Integer;
  F: TStringList;
  Path, Fc, Pat: string;
  L: TList;
  R: TTxBoxRasterizer;
  Tf: TTxFont;
  Kv: Single;
  Old: TTxFontFileHook;
  Data: TBytes;
begin
  Check(TxFontFaceCount > 0, 'font files: ' + IntToStr(TxFontFaceCount) + ' faces in the font directories');
  Ok := 0;
  N := 0;
  for I := 0 to High(Cases) do
  begin
    F := Split(Cases[I], '|');
    try
      Pat := F[0];
      if F[1] = '1' then Pat := Pat + ':bold';
      if F[2] = '1' then Pat := Pat + ':italic';
      Fc := FcMatch(Pat);
      if not TxFindFontFile(F[0], F[1] = '1', F[2] = '1', Path, Idx) then
      begin
        WriteLn('SKIP: ', Pat, ' not installed');
        Continue;
      end;
      Inc(N);
      if Fc = '' then
      begin
        Inc(Ok);
        Continue;
      end;
      if ExpandFileName(Fc) = ExpandFileName(Path) then Inc(Ok)
      else WriteLn('  ', Pat, ': ', Path, ', fc-match ', Fc);
    finally
      F.Free;
    end;
  end;
  Check((N > 0) and (Ok = N), 'font files: ' + IntToStr(Ok) + ' of ' + IntToStr(N) + ' families and styles found as fc-match finds them');
  Check(not TxFindFontFile('No Such Font Family 4', False, False, Path, Idx), 'font files: a missing family is not found');
  Check(TxFindFontFile('DejaVuSans-Bold', False, False, Path, Idx) and SameText(ExtractFileName(Path), 'DejaVuSans-Bold.ttf'),
    'font files: by PostScript name');
  (* a collection *)
  L := TList.Create;
  try
    Path := '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc';
    if not FileExists(Path) then Path := '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc';
    if FileExists(Path) and TxReadFontFaces(Path, L) then
      Check((L.Count > 1) and (TTxFontFace(L[1]).Index = 1) and (TTxFontFace(L[0]).Family <> ''),
        'font files: ' + IntToStr(L.Count) + ' faces of a collection')
    else WriteLn('SKIP: no font collection');
    for I := 0 to L.Count - 1 do TObject(L[I]).Free;
  finally
    L.Free;
  end;
  if TxFindFontFile('WenQuanYi Zen Hei Mono', False, False, Path, Idx) then
  begin
    Fc := FcMatch('WenQuanYi Zen Hei Mono');
    Check((Idx = 1) and ((Fc = '') or (ExpandFileName(Fc) = ExpandFileName(Path))),
      'font files: the second face of a collection (index ' + IntToStr(Idx) + ')');
  end
  else WriteLn('SKIP: WenQuanYi Zen Hei Mono not installed');
  (* the rasterizer's default FontTable reads the hook's file *)
  Old := TextFontFileHook;
  R := TTxBoxRasterizer.Create;
  try
    Tf.Family := 'DejaVu Sans';
    Tf.Bold := False;
    Tf.Italic := False;
    Tf.Size := 100;
    Check(not R.FontTable(Tf, 'GPOS', Data), 'font files: no hook, no tables');
    TextFontFileHook := TxFindFontFile;
    if TxFindFontFile('DejaVu Sans', False, False, Path, Idx) then
    begin
      R.Free;
      R := TTxBoxRasterizer.Create;
      Check(R.FontTable(Tf, 'GPOS', Data) and (Length(Data) > 1000), 'font files: FontTable from the file');
      Check(R.FontKerning(Tf, 'A', 'V', Kv) and Near(Kv, -131 * 100 / 2048, 1e-3),
        'font files: kerning from the file (DejaVu Sans A V)');
    end
    else WriteLn('SKIP: DejaVu Sans not installed');
  finally
    TextFontFileHook := Old;
    R.Free;
  end;
end;

(* ====================================================================== *)
(* 4. paragraph and line breaks                                            *)
(* ====================================================================== *)

function CountLines(M: TTxModel): Integer;
var
  Fl: TTxFlow;
  Box: TTxBoxRasterizer;
begin
  Box := TTxBoxRasterizer.Create;
  Fl := LayoutText(M, Box, 1);
  try
    Result := Length(Fl.Lines);
  finally
    Fl.Free;
    Box.Free;
  end;
end;

function FirstTextIndex(D: TImgDocument): Integer;
var
  I: Integer;
begin
  for I := 0 to D.Count - 1 do
    if IsTextObject(D.Objects[I]) then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

procedure TestBreaks;
var
  M: TTxModel;
  Box: TTxBoxRasterizer;
  Fl: TTxFlow;
  S: TTxStyle;
  D, D2: TImgDocument;
  T, T2: TImgTextObject;
  F: string;
  P: TTxPara;
  X, Tp, Bt: Single;
  L: Integer;
begin
  S := Style(20);
  M := NewPointTextModel('one' + WideChar($2029) + 'two', S, 0, 0);
  try
    Check((M.Text = 'one'#13'two') and (M.ParaCount = 2) and (CountLines(M) = 2), 'breaks: U+2029 ends a paragraph');
  finally
    M.Free;
  end;
  M := NewPointTextModel('a'#13#10'b'#10'c', S, 0, 0);
  try
    Check((M.Text = 'a'#13'b'#13'c') and (M.ParaCount = 3) and (CountLines(M) = 3), 'breaks: CR LF and LF end paragraphs');
  finally
    M.Free;
  end;
  M := NewPointTextModel('one' + TxLineBreak + 'two' + #3 + 'three'#13'four', S, 0, 0);
  Box := TTxBoxRasterizer.Create;
  try
    Check((M.ParaCount = 2) and (M.Text = 'one' + TxLineBreak + 'two' + TxLineBreak + 'three'#13'four'),
      'breaks: U+2028 and U+0003 are line breaks inside the paragraph');
    Fl := LayoutText(M, Box, 1);
    try
      Check(Length(Fl.Lines) = 4, 'breaks: a line per break (' + IntToStr(Length(Fl.Lines)) + ')');
      Check((Fl.Lines[0].Para = 0) and (Fl.Lines[1].Para = 0) and (Fl.Lines[2].Para = 0) and (Fl.Lines[3].Para = 1),
        'breaks: the three lines belong to the first paragraph');
      Check(Near(Fl.Lines[1].Baseline - Fl.Lines[0].Baseline, 24) and Near(Fl.Lines[1].X0, 0) and
        (Fl.Lines[1].Start = 4) and (Fl.LineEndIndex(0) = 3), 'breaks: the next line starts below at the left');
      Check(Fl.Glyphs[3].Brk and Near(Fl.Glyphs[3].Adv, 0) and Near(Fl.Lines[0].Width, Fl.Glyphs[3].X),
        'breaks: the break takes no width');
      L := Fl.CaretPos(4, X, Tp, Bt);
      Check((L = 1) and Near(X, 0), 'breaks: the caret after a line break is at the next line''s start');
      Check(Fl.LineMove(1, 1, Fl.Glyphs[1].X) = 5, 'breaks: caret down moves into the next line');
    finally
      Fl.Free;
    end;
    (* space after in the paragraph only after its last line *)
    P := M.Paras[0];
    P.SpaceAfter := 10;
    M.SetPara(0, 1, P, [pfSpaceAfter]);
    Fl := LayoutText(M, Box, 1);
    try
      Check(Near(Fl.Lines[1].Baseline - Fl.Lines[0].Baseline, 24) and Near(Fl.Lines[3].Baseline - Fl.Lines[2].Baseline, 34),
        'breaks: space after the paragraph, not after its lines');
    finally
      Fl.Free;
    end;
    (* centred: each line on its own *)
    P.Align := tjCenter;
    M.SetPara(0, 1, P, [pfAlign]);
    Fl := LayoutText(M, Box, 1);
    try
      Check(Near(Fl.Lines[0].X0, -Fl.Lines[0].Width / 2) and Near(Fl.Lines[2].X0, -Fl.Lines[2].Width / 2),
        'breaks: centred lines of one paragraph');
    finally
      Fl.Free;
    end;
    (* editing: typing a paragraph separator or a pasted line break *)
    M.ReplaceRange(3, 1, WideChar($2029));
    Check((M.ParaCount = 3) and (Length(M.Paras) = 3) and (M.Text[4] = #13), 'breaks: replacing a line break with U+2029');
    Check(ParamToText(TextToParam('a' + TxLineBreak + 'b'#13'c')) = 'a' + TxLineBreak + 'b'#10'c',
      'breaks: macro parameters keep the line break');
    M.ReplaceRange(0, 0, 'x' + #3);
    Check((M.ParaCount = 3) and (Copy(M.Text, 1, 2) = 'x' + TxLineBreak), 'breaks: inserted U+0003 becomes U+2028');
  finally
    Box.Free;
    M.Free;
  end;
  (* box text: a break inside a paragraph that also wraps *)
  M := NewBoxTextModel('aa bb' + TxLineBreak + 'cc', S, 0, 0, 1000, 500);
  try
    Check(CountLines(M) = 2, 'breaks: box text');
  finally
    M.Free;
  end;
  (* drawing: the second line's ink is below the first *)
  M := NewPointTextModel('ab' + TxLineBreak + 'cd', S, 10, 40);
  try
    D := TImgDocument.Create(200, 200, MakePixel(255, 255, 255, 255));
    T := TImgTextObject.CreateText('Text', M.Clone);
    T.Render;
    D.AddObject(T);
    Check(T.Raster.Height > 30, 'breaks: drawn on two lines (' + IntToStr(T.Raster.Height) + ' px high)');
    (* .fxp *)
    F := OutDir + 'breaks.fxp';
    SaveImageFile(D, F);
    D2 := LoadImageFile(F);
    try
      T2 := TextObjectAt(D2, FirstTextIndex(D2));
      Check((T2 <> nil) and (T2.Model.Text = M.Text), 'breaks: .fxp keeps the line break');
    finally
      D2.Free;
    end;
    (* PSD: U+0003 in the EngineData, CR for paragraphs *)
    T.Model.ReplaceRange(T.Model.Len, 0, #13'ef');
    T.Render;
    F := OutDir + 'breaks.psd';
    SaveImageFile(D, F);
    D2 := LoadImageFile(F);
    try
      T2 := TextObjectAt(D2, FirstTextIndex(D2));
      Check((T2 <> nil) and (T2.Model.Text = 'ab' + TxLineBreak + 'cd'#13'ef') and (T2.Model.ParaCount = 2),
        'breaks: PSD keeps the line break and the paragraph');
    finally
      D2.Free;
    end;
    if (Python <> '') and (ExecuteProcess(Python, ['-c', 'import psd_tools']) = 0) then
    begin
      Flush(Output);
      Check(ExecuteProcess(Python, ['-c', 'import sys;from psd_tools import PSDImage;' +
        'l=[x for x in PSDImage.open(sys.argv[1]).descendants() if x.kind=="type"][0];' +
        'p=l.engine_dict["ParagraphRun"]["RunLengthArray"];' +
        'sys.exit(0 if list(p)==[6,3] and l.text=="ab\x03cd\ref" else 1)', F]) = 0,
        'psd-tools reads U+0003 and CR in the EngineData, two paragraph runs')
    end
    else WriteLn('SKIP: psd-tools check of the breaks');
    D.Free;
  finally
    M.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_text4/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir = '' then TestsDir := ExtractFilePath(ParamStr(0));
  TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  try
    TestScripts;
    TestGposHarfBuzz;
    TestGposSelect;
    TestLayoutPositions;
    TestFontFiles;
    TestBreaks;
  except
    on E: Exception do
    begin
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
      Inc(Failed);
    end;
  end;
  WriteLn('TestText4: ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then Halt(1);
end.
