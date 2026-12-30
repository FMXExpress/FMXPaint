program TestTextLayer;

(*
  FMXPaint - engine tests for live text objects (ImgTextLayer, ImgEngineData,
  ImgPsdText, ImgTextCmds).

  - the text model: replacing text, character runs, paragraphs, the text
    serialisation;
  - layout with the built-in box rasterizer: line breaks (spaces, long
    words, paragraphs), alignment (point and box text, justified), runs of
    different sizes, tracking, leading, caps, caret positions and hit
    testing;
  - rendering: positions, colours per run, fractional origins, rotation,
    scale, anti-aliasing off, underline;
  - the text object: clone, moving, "stale" pixels, conversion;
  - .fxp round trip (and what a reader without the TEXT chunk sees);
  - the macro commands (text.create / replace / set / model / to-pixels),
    undo / redo, macro replay and the edit-session diff;
  - PSD: the EngineData parser against psd-tools on the corpus files with
    text (FMX_PSD_CORPUS, e.g. the psd-tools test files: text.psd,
    layers/type-layer.psd, layers-minimal/type-layer.psd, pen-text.psd,
    masks.psd, masks2.psd, effect-stroke-gradient.psd, adjustment-fillers.psd,
    blend-and-clipping.psd, clip-adjustment.psd, layer_effects.psd,
    artboard.psd, ...), unedited TySh bytes kept byte for byte, edited text
    re-read here and by psd-tools, text made here written as a type layer.

  Working files go to FMX_TEST_OUT (default /tmp/fxt_textlayer/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgUndo, ImgMacro, ImgPsd, ImgPsdLayers,
  ImgHiBit, ImgLayers, ImgEngineData, ImgTextLayer, ImgPsdText, ImgTextCmds, ImgTextWarp;

var
  Passed, Failed: Integer;
  OutDir, Corpus, TestsDir: string;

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

function U(const S: string): UnicodeString;
begin
  Result := TxUni(S);
end;

function Utf8Of(const S: UnicodeString): string;
var
  I, C: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    C := Ord(S[I]);
    if (C >= $D800) and (C <= $DBFF) and (I < Length(S)) then
    begin
      C := $10000 + ((C - $D800) shl 10) + (Ord(S[I + 1]) - $DC00);
      Inc(I);
    end;
    if C < $80 then Result := Result + Chr(C)
    else if C < $800 then Result := Result + Chr($C0 or (C shr 6)) + Chr($80 or (C and $3F))
    else if C < $10000 then
      Result := Result + Chr($E0 or (C shr 12)) + Chr($80 or ((C shr 6) and $3F)) + Chr($80 or (C and $3F))
    else
      Result := Result + Chr($F0 or (C shr 18)) + Chr($80 or ((C shr 12) and $3F)) +
        Chr($80 or ((C shr 6) and $3F)) + Chr($80 or (C and $3F));
    Inc(I);
  end;
end;

function Style(Size: Single): TTxStyle;
begin
  Result := DefaultTxStyle;
  Result.Size := Size;
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(A.PixelPtr(0, 0), B.PixelPtr(0, 0), A.Width * A.Height * 4));
end;

(* ====================================================================== *)

procedure TestModel;
var
  M, M2: TTxModel;
  S: TTxStyle;
  P: TTxPara;
  A, B: Integer;
begin
  M := NewPointTextModel(U('Hello world'), Style(20), 0, 0);
  try
    Check((M.Len = 11) and (Length(M.Runs) = 1) and (M.Runs[0].Len = 11), 'model: one run covers the text');
    S := Style(20);
    S.Bold := True;
    M.SetStyle(6, 5, S, [sfBold]);
    Check((Length(M.Runs) = 2) and (M.Runs[0].Len = 6) and M.Runs[1].Style.Bold and
      not M.Runs[0].Style.Bold, 'model: bold on "world" splits the run');
    M.ReplaceRange(11, 0, U('!'));
    Check((M.Text = U('Hello world!')) and M.StyleAt(11).Bold, 'model: typed text takes the style before the caret');
    M.ReplaceRange(0, 0, U('Oh, '));
    Check((M.Text = U('Oh, Hello world!')) and not M.StyleAt(0).Bold, 'model: text typed at the start takes the first style');
    M.ReplaceRange(3, 7, U(''));
    Check(M.Text = U('Oh,world!'), 'model: delete across runs');
    Check((Length(M.Runs) = 2) and (M.Runs[0].Len = 3), 'model: the runs follow the delete');
    M.SetStyle(0, 3, S, [sfBold]);
    Check(Length(M.Runs) = 1, 'model: equal neighbours merge');
    M.ReplaceRange(3, 0, U(#10'second'#13#10'third'));
    Check((M.ParaCount = 3) and (Length(M.Paras) = 3) and (M.Text = U('Oh,'#13'second'#13'third' + 'world!')),
      'model: line feeds become paragraph ends');
    M.ParaRange(1, A, B);
    Check((A = 4) and (B = 11), 'model: paragraph range includes its end');
    P := DefaultTxPara;
    P.Align := tjCenter;
    M.SetPara(5, 0, P, [pfAlign]);
    Check((M.Paras[1].Align = tjCenter) and (M.Paras[0].Align = tjLeft) and (M.Paras[2].Align = tjLeft),
      'model: paragraph settings for the caret''s paragraph');
    M.ReplaceRange(2, 4, U(''));
    Check((M.ParaCount = 2) and (Length(M.Paras) = 2), 'model: deleting a paragraph end merges paragraphs');
    M.ReplaceRange(0, M.Len, U('x;y|z\'#$0416#$D83D#$DE00));
    M.IsBox := True;
    M.BoxR := 123.5;
    M.BoxB := 40;
    M.XX := 2;
    M.TX := 11.25;
    M.AntiAlias := taCrisp;
    S := M.Runs[0].Style;
    S.Family := 'Times New Roman';
    S.PsName := 'TimesNewRomanPSMT';
    S.Tracking := -50;
    S.Color := MakePixel(10, 20, 30, 200);
    S.Caps := tcSmallCaps;
    M.SetStyle(1, 2, S, [sfFamily, sfTracking, sfColor, sfCaps]);
    M2 := TTxModel.Create;
    try
      Check(M2.FromText(M.ToText) and M2.SameAs(M), 'model: text serialisation round trip (unicode, specials)');
      Check(M2.Runs[1].Style.PsName = 'TimesNewRomanPSMT', 'model: PostScript name kept');
      M2.Runs[0].Style.Size := 21;
      Check(not M2.SameAs(M), 'model: SameAs sees a size change');
    finally
      M2.Free;
    end;
  finally
    M.Free;
  end;
end;

(* ====================================================================== *)

procedure TestLayout;
var
  R: TTxBoxRasterizer;
  M: TTxModel;
  F: TTxFlow;
  X, T, B: Single;
  L, Tp, Rt, Bt: Single;
  S2: TTxStyle;
begin
  R := TTxBoxRasterizer.Create;
  try
    (* point text: H e l l o = 12 12 6 6 12 *)
    M := NewPointTextModel(U('Hello'), Style(20), 0, 0);
    F := LayoutText(M, R);
    Check((Length(F.Lines) = 1) and Near(F.Lines[0].Width, 48) and Near(F.Lines[0].X0, 0) and
      Near(F.Lines[0].Baseline, 0), 'layout: point text, left, baseline at the origin');
    Check(Near(F.Glyphs[2].X, 24) and Near(F.Glyphs[4].X, 36), 'layout: glyph positions');
    F.Free;
    M.Paras[0].Align := tjCenter;
    F := LayoutText(M, R);
    Check(Near(F.Lines[0].X0, -24), 'layout: point text centred on the origin');
    F.Free;
    M.Paras[0].Align := tjRight;
    F := LayoutText(M, R);
    Check(Near(F.Lines[0].X0, -48), 'layout: point text right-aligned to the origin');
    F.Free;
    M.Free;
    (* box text wraps at spaces: a=6 space=3 at size 10 *)
    M := NewBoxTextModel(U('aaaa bbbb cccc'), Style(10), 0, 0, 60, 100);
    F := LayoutText(M, R);
    Check(Length(F.Lines) = 2, 'layout: box text wraps');
    Check((F.Lines[1].Start = 10) and Near(F.Lines[0].Width, 51) and Near(F.Lines[1].Width, 24),
      'layout: break after the space, hanging space not counted');
    Check(Near(F.Lines[0].Baseline, 7.5) and Near(F.Lines[1].Baseline, 7.5 + 12),
      'layout: first baseline = ascent, auto leading 1.2');
    F.Free;
    M.Paras[0].Align := tjRight;
    F := LayoutText(M, R);
    Check(Near(F.Lines[0].X0, 9) and Near(F.Lines[1].X0, 36), 'layout: box text right-aligned');
    F.Free;
    M.Paras[0].Align := tjCenter;
    F := LayoutText(M, R);
    Check(Near(F.Lines[1].X0, 18), 'layout: box text centred');
    F.Free;
    M.Paras[0].Align := tjJustifyLeft;
    F := LayoutText(M, R);
    Check(Near(F.Lines[0].Width, 60) and Near(F.Glyphs[5].X, 24 + 3 + 9) and Near(F.Lines[1].X0, 0),
      'layout: justified line fills the box, last line left');
    F.Free;
    M.Paras[0].Align := tjLeft;
    M.Paras[0].StartIndent := 5;
    M.Paras[0].FirstIndent := 10;
    F := LayoutText(M, R);
    Check(Near(F.Lines[0].X0, 15) and Near(F.Lines[1].X0, 5), 'layout: start and first-line indents');
    F.Free;
    M.Free;
    (* a word longer than the box breaks between characters *)
    M := NewBoxTextModel(U('aaaaaa'), Style(10), 0, 0, 20, 100);
    F := LayoutText(M, R);
    Check((Length(F.Lines) = 2) and (F.Lines[1].Start = 3), 'layout: long word broken at the box width');
    F.Free;
    M.Free;
    (* paragraphs, leading, space before *)
    M := NewPointTextModel(U('ab'#13'cd'#13), Style(10), 0, 0);
    F := LayoutText(M, R);
    Check((Length(F.Lines) = 3) and Near(F.Lines[1].Baseline, 12) and Near(F.Lines[2].Baseline, 24),
      'layout: three paragraphs (the last empty), auto leading');
    F.Free;
    S2 := Style(10);
    S2.AutoLeading := False;
    S2.Leading := 30;
    M.SetStyle(0, M.Len, S2, [sfLeading]);
    M.Paras[1].SpaceBefore := 4;
    F := LayoutText(M, R);
    Check(Near(F.Lines[1].Baseline, 34), 'layout: fixed leading plus space before');
    (* caret and hit testing *)
    F.CaretPos(1, X, T, B);
    Check(Near(X, 6) and Near(T, -7.5) and Near(B, 2.5), 'layout: caret position and height');
    F.CaretPos(3, X, T, B);
    Check(Near(X, 0) and Near(T, 34 - 7.5), 'layout: caret at the start of the second paragraph');
    F.CaretPos(2, X, T, B);
    Check(Near(X, 12) and Near(T, -7.5), 'layout: caret at the end of the first line');
    Check((F.HitTest(7, 0) = 1) and (F.HitTest(10, 0) = 2) and (F.HitTest(100, 0) = 2) and
      (F.HitTest(1, 33) = 3), 'layout: hit test');
    Check((F.LineMove(1, 1, 6) = 4) and (F.LineMove(4, -1, 6) = 1) and (F.LineMove(1, -1, 6) = 0),
      'layout: caret up and down');
    Check((F.LineEndIndex(0) = 2) and (F.LineStartIndex(1) = 3), 'layout: line start / end');
    F.Free;
    M.Free;
    (* runs of different sizes, tracking, caps *)
    M := NewPointTextModel(U('aaBB'), Style(10), 0, 0);
    S2 := Style(20);
    M.SetStyle(2, 2, S2, [sfSize]);
    F := LayoutText(M, R);
    Check(Near(F.Glyphs[2].X, 12) and Near(F.Glyphs[3].X, 24) and Near(F.Lines[0].Ascent, 15),
      'layout: runs of two sizes share the line');
    F.Free;
    S2.Tracking := 100;
    M.SetStyle(0, 2, S2, [sfTracking]);
    F := LayoutText(M, R);
    Check(Near(F.Glyphs[1].X, 7), 'layout: tracking adds 1/1000 em per character');
    F.Free;
    S2.Caps := tcAllCaps;
    M.SetStyle(0, 4, S2, [sfCaps]);
    F := LayoutText(M, R);
    Check(F.Glyphs[0].Ch = U('A'), 'layout: all caps draws upper case');
    F.Free;
    S2.Caps := tcSmallCaps;
    M.SetStyle(0, 4, S2, [sfCaps]);
    F := LayoutText(M, R);
    Check((F.Glyphs[0].Ch = U('A')) and Near(F.Glyphs[0].Font.Size, 7), 'layout: small caps at 70%');
    Check(F.Bounds(L, Tp, Rt, Bt) and Near(L, 0) and Near(Bt, 5), 'layout: bounds');
    F.Free;
    M.Free;
    (* scale *)
    M := NewPointTextModel(U('ab'), Style(10), 0, 0);
    F := LayoutText(M, R, 2);
    Check(Near(F.Lines[0].Width, 24), 'layout: scaled layout');
    F.Free;
    M.Free;
  finally
    R.Free;
  end;
end;

(* ====================================================================== *)

procedure TestRender;
var
  R: TTxBoxRasterizer;
  M: TTxModel;
  Ras: TRaster;
  L, T, X, Y, N: Integer;
  S: TTxStyle;
  Ok: Boolean;
begin
  R := TTxBoxRasterizer.Create;
  try
    (* "H" at 20 px: a box from x+1 to x+11, cap height 14 *)
    S := Style(20);
    S.Color := MakePixel(255, 0, 0, 255);
    M := NewPointTextModel(U('H'), S, 10, 30);
    Ras := RenderTextModel(M, R, L, T);
    Check((L = 11) and (T = 16) and (Ras.Width = 10) and (Ras.Height = 14), 'render: position and size');
    Ok := True;
    for Y := 0 to Ras.Height - 1 do
      for X := 0 to Ras.Width - 1 do
        if (Ras[X, Y].R <> 255) or (Ras[X, Y].A <> 255) or (Ras[X, Y].G <> 0) then Ok := False;
    Check(Ok, 'render: solid colour');
    Ras.Free;
    M.TX := 10.5;
    Ras := RenderTextModel(M, R, L, T);
    Check((L = 11) and (Ras.Width = 11) and (Abs(Ras[0, 5].A - 128) <= 1) and (Ras[1, 5].A = 255),
      'render: a fractional origin gives partial coverage');
    Ras.Free;
    M.AntiAlias := taNone;
    Ras := RenderTextModel(M, R, L, T);
    Ok := True;
    for X := 0 to Ras.Width - 1 do
      if not (Ras[X, 5].A in [0, 255]) then Ok := False;
    Check(Ok, 'render: anti-aliasing off');
    Ras.Free;
    M.Free;
    (* two runs, two colours *)
    M := NewPointTextModel(U('HH'), S, 0, 20);
    S.Color := MakePixel(0, 0, 255, 255);
    M.SetStyle(1, 1, S, [sfColor]);
    Ras := RenderTextModel(M, R, L, T);
    Check((Ras[2, 5].R = 255) and (Ras[Ras.Width - 2, 5].B = 255) and (Ras[Ras.Width - 2, 5].R = 0),
      'render: colour per run');
    Ras.Free;
    S.Underline := True;
    M.SetStyle(0, 2, S, [sfUnderline]);
    Ras := RenderTextModel(M, R, L, T);
    Check(T + Ras.Height > 21, 'render: underline below the baseline');
    Ras.Free;
    M.Free;
    (* scale 2 and rotation 90 degrees *)
    M := NewPointTextModel(U('H'), Style(20), 0, 40);
    M.XX := 2;
    M.YY := 2;
    Ras := RenderTextModel(M, R, L, T);
    Check((Ras.Width = 20) and (Ras.Height = 28) and (L = 2) and (T = 12), 'render: transform scale 2');
    Ras.Free;
    M.XX := 0;
    M.XY := 1;
    M.YX := -1;
    M.YY := 0;
    M.TX := 50;
    M.TY := 10;
    Ras := RenderTextModel(M, R, L, T);
    N := 0;
    for Y := 0 to Ras.Height - 1 do
      for X := 0 to Ras.Width - 1 do
        if Ras[X, Y].A > 128 then Inc(N);
    Check((Abs(Ras.Width - 14) <= 1) and (Abs(Ras.Height - 10) <= 1) and (L >= 50) and (T >= 10) and
      (N >= 120), 'render: transform rotated 90 degrees');
    Ras.Free;
    M.Free;
    (* empty text *)
    M := NewPointTextModel(U(''), Style(20), 5, 6);
    Ras := RenderTextModel(M, R, L, T);
    Check((Ras.Width = 1) and (Ras[0, 0].A = 0) and (L = 5) and (T = 6), 'render: empty text');
    Ras.Free;
    M.Free;
    (* missing fonts *)
    ClearMissingFonts;
    S := Style(20);
    S.Family := 'Missing Font';
    M := NewPointTextModel(U('H'), S, 0, 20);
    Ras := RenderTextModel(M, R, L, T);
    Check((Pos('Missing Font', TextMissingFonts) > 0) and (Ras.Width = 10), 'render: a missing font is noted and replaced');
    Ras.Free;
    M.Free;
  finally
    R.Free;
  end;
end;

(* ====================================================================== *)

function MakeTextDoc: TImgDocument;
var
  T: TImgTextObject;
  S: TTxStyle;
begin
  Result := TImgDocument.Create(200, 100, MakePixel(255, 255, 255, 255));
  S := Style(20);
  S.Color := MakePixel(0, 128, 0, 255);
  T := TImgTextObject.CreateText('Text', NewPointTextModel(U('Ab c'#13'de'), S, 20, 40));
  T.Render;
  Result.AddObject(T);
end;

procedure TestObject;
var
  D: TImgDocument;
  T, C: TImgTextObject;
  L: Integer;
begin
  D := MakeTextDoc;
  try
    T := TextObjectAt(D, 1);
    Check((T <> nil) and not T.IsStale and T.Rendered and (T.PsdKind = PsdKindText), 'object: rendered and sealed');
    C := TImgTextObject(T.Clone);
    try
      Check(C.Model.SameAs(T.Model) and SameRaster(C.Raster, T.Raster) and not C.IsStale, 'object: clone');
    finally
      C.Free;
    end;
    L := T.Left;
    T.Left := T.Left + 7;
    T.Top := T.Top - 3;
    Check(not T.IsStale, 'object: moving keeps the text live');
    T.Render;
    Check((T.Left = L + 7) and Near(T.Model.TX, 27) and Near(T.Model.TY, 37), 'object: the text follows the move');
    Check(TextObjectIndexAt(D, T.Left + 2, T.Top + 2) = 1, 'object: hit test in the document');
    T.Raster.PixelPtr(0, 0)^ := MakePixel(1, 2, 3, 255);
    Check(T.IsStale, 'object: painting makes the pixels stale');
    T.Render;
    Check(not T.IsStale, 'object: redrawing seals again');
    Check(ConvertTextToPixels(D, 1) and not (D[1] is TImgTextObject) and (D[1].PsdKind = 0),
      'object: convert to pixels');
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)

function StripChunk(S: TMemoryStream; const Id: string): TMemoryStream;
var
  B: TBytes;
  P, L: Integer;
  K: string;
begin
  SetLength(B, S.Size);
  S.Position := 0;
  S.ReadBuffer(B[0], S.Size);
  Result := TMemoryStream.Create;
  Result.WriteBuffer(B[0], 8);
  P := 8;
  while P + 8 <= Length(B) do
  begin
    K := Chr(B[P]) + Chr(B[P + 1]) + Chr(B[P + 2]) + Chr(B[P + 3]);
    L := B[P + 4] or (B[P + 5] shl 8) or (B[P + 6] shl 16) or (B[P + 7] shl 24);
    if K <> Id then Result.WriteBuffer(B[P], 8 + L);
    P := P + 8 + L;
  end;
  Result.Position := 0;
end;

procedure TestFxp;
var
  D, D2: TImgDocument;
  S, S2: TMemoryStream;
  T, T2: TImgTextObject;
begin
  D := MakeTextDoc;
  S := TMemoryStream.Create;
  D2 := nil;
  try
    T := TextObjectAt(D, 1);
    T.Left := T.Left + 3; (* moved, not redrawn *)
    SaveNativeToStream(D, S);
    S.Position := 0;
    D2 := LoadNativeFromStream(S);
    T2 := TextObjectAt(D2, 1);
    Check(T2 <> nil, 'fxp: the text object reads back');
    if T2 <> nil then
    begin
      Check(T2.Model.SameAs(T.Model), 'fxp: same model');
      Check(SameRaster(T2.Raster, T.Raster) and (T2.Left = T.Left) and not T2.IsStale and T2.Rendered,
        'fxp: same pixels, still live');
    end;
    FreeAndNil(D2);
    S2 := StripChunk(S, FxpChunkText);
    try
      D2 := LoadNativeFromStream(S2);
      Check((D2.Count = 2) and not (D2[1] is TImgTextObject) and SameRaster(D2[1].Raster, T.Raster),
        'fxp: a reader without the TEXT chunk keeps the pixels');
    finally
      S2.Free;
    end;
  finally
    S.Free;
    D.Free;
    D2.Free;
  end;
end;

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

function ActiveText(D: TImgDocument): TImgTextObject;
begin
  if D.ActiveLayer is TImgTextObject then Result := TImgTextObject(D.ActiveLayer) else Result := nil;
end;

procedure TestCommands;
var
  D, D2: TImgDocument;
  Un: TUndoStack;
  T: TImgTextObject;
  Mac: TMacro;
  L: TStringList;
  Before, After: TTxModel;
  S: TTxStyle;
  Raised: Boolean;
  I: Integer;
  HasModel: Boolean;
begin
  D := TImgDocument.Create(300, 120, MakePixel(255, 255, 255, 255));
  Un := TUndoStack.Create(D);
  Mac := TMacro.Create;
  try
    Run(D, Un, 'text.create', 'x=10 y=50 text=Hi font=Arial size=30 color=#FF0000 name=Greeting');
    Mac.Add('text.create', nil);
    Mac[0].Params.Decode('x=10 y=50 text=Hi font=Arial size=30 color=#FF0000 name=Greeting');
    T := ActiveText(D);
    Check((D.Count = 2) and (T <> nil) and (T.Model.Text = U('Hi')) and (T.Name = 'Greeting'),
      'cmd: text.create adds an active text object');
    Check((T <> nil) and (T.Raster[T.Raster.Width div 2, T.Raster.Height div 2].R = 255), 'cmd: drawn in its colour');
    Run(D, Un, 'text.replace', 'start=2 length=0 text=" there"');
    Mac.Add('text.replace', nil).Params.Decode('start=2 length=0 text=" there"');
    T := ActiveText(D);
    Check(T.Model.Text = U('Hi there'), 'cmd: text.replace inserts');
    Run(D, Un, 'text.set', 'start=0 length=2 bold=true size=40');
    Mac.Add('text.set', nil).Params.Decode('start=0 length=2 bold=true size=40');
    T := ActiveText(D);
    Check((Length(T.Model.Runs) = 2) and T.Model.Runs[0].Style.Bold and Near(T.Model.Runs[0].Style.Size, 40),
      'cmd: text.set styles a range');
    Run(D, Un, 'text.set', 'align=center first-indent=5');
    T := ActiveText(D);
    Check((T.Model.Paras[0].Align = tjCenter) and Near(T.Model.Paras[0].FirstIndent, 5), 'cmd: text.set paragraph settings');
    Run(D, Un, 'text.set', 'kind=box box-width=150 box-height=60');
    T := ActiveText(D);
    Check(T.Model.IsBox and Near(T.Model.BoxR - T.Model.BoxL, 150), 'cmd: text.set turns point text into box text');
    Un.Undo;
    Un.Undo;
    T := ActiveText(D);
    Check((T <> nil) and not T.Model.IsBox and (T.Model.Paras[0].Align = tjLeft) and (Length(T.Model.Runs) = 2),
      'undo: two steps back');
    Un.Undo;
    T := ActiveText(D);
    Check((T <> nil) and (Length(T.Model.Runs) = 1) and (T.Model.Text = U('Hi there')) and not T.IsStale,
      'undo: style change undone, object still live');
    Un.Undo;
    T := ActiveText(D);
    Check((T <> nil) and (T.Model.Text = U('Hi')), 'undo: replace undone');
    Un.Redo;
    T := ActiveText(D);
    Check((T <> nil) and (T.Model.Text = U('Hi there')), 'redo');
    Un.Redo;
    Run(D, Un, 'text.to-pixels', '');
    Check(not (D.ActiveLayer is TImgTextObject), 'cmd: text.to-pixels');
    Un.Undo;
    Check(D.ActiveLayer is TImgTextObject, 'undo: back to a text object');
    (* replaying the recorded macro on a fresh document gives the same object *)
    L := TStringList.Create;
    try
      Mac.SaveToStrings(L);
      Mac.Clear;
      Mac.LoadFromStrings(L);
    finally
      L.Free;
    end;
    D2 := TImgDocument.Create(300, 120, MakePixel(255, 255, 255, 255));
    try
      PlayMacro(Mac, D2);
      Check((ActiveText(D2) <> nil) and ActiveText(D2).Model.SameAs(ActiveText(D).Model) and
        SameRaster(ActiveText(D2).Raster, ActiveText(D).Raster), 'macro: replay gives the same text and pixels');
    finally
      D2.Free;
    end;
    (* errors *)
    D.ActiveIndex := 0;
    Raised := False;
    try
      Run(D, nil, 'text.replace', 'text=x');
    except
      on EMacroError do Raised := True;
    end;
    Check(Raised, 'cmd: refuses a non-text object');
    D.ActiveIndex := 1;
    (* textplus: warped text is drawn here now, so it can be edited *)
    ActiveText(D).Model.SetWarp(twArc, 30, 0, 0, False);
    Raised := False;
    try
      Run(D, nil, 'text.replace', 'text=x');
    except
      on EMacroError do Raised := True;
    end;
    Check(not Raised and (ActiveText(D).Model.Text = 'x') and not ActiveText(D).IsStale,
      'cmd: edits warped text and draws it again');
    ActiveText(D).Model.Warped := False;
    (* edit-session diff *)
    Before := ActiveText(D).Model.Clone;
    After := Before.Clone;
    try
      After.ReplaceRange(3, 5, U('world'#13'line two'));
      S := After.StyleAt(0);
      S.Italic := True;
      S.Color := MakePixel(0, 0, 255, 255);
      After.SetStyle(4, 3, S, [sfItalic, sfColor]);
      After.Paras[1].Align := tjRight;
      Mac.Clear;
      TextEditSteps(Before, After, Mac);
      HasModel := False;
      for I := 0 to Mac.Count - 1 do
        if Mac[I].CommandId = TextCmdModel then HasModel := True;
      Check((Mac.Count >= 3) and (Mac[0].CommandId = TextCmdReplace) and not HasModel,
        'edit: a session becomes replace + set steps');
      PlayMacro(Mac, D);
      Check(ActiveText(D).Model.SameAs(After), 'edit: the steps reproduce the session');
      Mac.Clear;
      Before.Assign(ActiveText(D).Model);
      After.Assign(Before);
      After.TY := After.TY + 9;
      TextEditSteps(Before, After, Mac);
      Check((Mac.Count = 1) and (Mac[0].CommandId = TextCmdModel), 'edit: text.model when nothing shorter fits');
      PlayMacro(Mac, D);
      Check(ActiveText(D).Model.SameAs(After), 'edit: text.model reproduces the model');
      Mac.Clear;
      TextEditSteps(After, After, Mac);
      Check(Mac.Count = 0, 'edit: no change, no steps');
    finally
      Before.Free;
      After.Free;
    end;
  finally
    Mac.Free;
    Un.Free;
    D.Free;
  end;
  (* 16-bit documents *)
  D := TImgDocument.Create(100, 60, MakePixel(255, 255, 255, 255));
  try
    D.BitDepth := 16;
    D.SyncHi;
    Run(D, nil, 'text.create', 'x=5 y=30 text=Deep size=20');
    T := ActiveText(D);
    Check((T <> nil) and (T.Hi <> nil) and (T.Hi.HiWidth = T.Raster.Width), 'cmd: 16-bit document gets the widened pixels');
    Run(D, nil, 'text.replace', 'text="Deeper text"');
    T := ActiveText(D);
    Check((T.Hi <> nil) and (T.Hi.HiWidth = T.Raster.Width) and (D.HiPrecisionLost = 0), 'cmd: 16-bit redraw');
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

function HavePsdTools: Boolean;
begin
  Result := (Python <> '') and FileExists(TestsDir + 'TestTextLayer_xcheck.py') and
    (ExecuteProcess(Python, ['-c', 'import psd_tools']) = 0);
end;

procedure FindPsds(const Dir: string; L: TStringList);
var
  SR: TSearchRec;
  Ext: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, SR) = 0 then
  begin
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) <> 0 then FindPsds(IncludeTrailingPathDelimiter(Dir) + SR.Name, L)
      else
      begin
        Ext := LowerCase(ExtractFileExt(SR.Name));
        if Ext = '.psd' then L.Add(IncludeTrailingPathDelimiter(Dir) + SR.Name);
      end;
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
end;

function FileHasTySh(const F: string): Boolean;
var
  S: TMemoryStream;
  B: TBytes;
  I: Integer;
begin
  Result := False;
  S := TMemoryStream.Create;
  try
    S.LoadFromFile(F);
    SetLength(B, S.Size);
    if S.Size > 0 then Move(S.Memory^, B[0], S.Size);
  finally
    S.Free;
  end;
  for I := 0 to Length(B) - 8 do
    if (B[I] = Ord('8')) and (B[I + 1] = Ord('B')) and (B[I + 2] = Ord('I')) and (B[I + 3] = Ord('M')) and
      (B[I + 4] = Ord('T')) and (B[I + 5] = Ord('y')) and (B[I + 6] = Ord('S')) and (B[I + 7] = Ord('h')) then
    begin
      Result := True;
      Exit;
    end;
end;

function EscLine(const S: UnicodeString): string;
var
  T: string;
  I: Integer;
begin
  T := Utf8Of(S);
  Result := '';
  for I := 1 to Length(T) do
    if T[I] = '\' then Result := Result + '\\'
    else if T[I] = #13 then Result := Result + '\n'
    else if T[I] = '|' then Result := Result + '\p'
    else Result := Result + T[I];
end;

function NumList(A: TEdNode): string;
var
  I: Integer;
begin
  Result := '';
  if A = nil then Exit;
  for I := 0 to A.Count - 1 do
  begin
    if I > 0 then Result := Result + ',';
    Result := Result + IntToStr(Round(A[I].Num));
  end;
end;

(* our parse of a type layer, in the reference line's format (sizes as
   numbers to compare separately) *)
function OurLine(const FName: string; T: TImgObject; out Sizes: string): string;
var
  Ofs, Len, I, K: Integer;
  Ty: TPsdTySh;
  Root, ED, RD, SR, PR, A, FS: TEdNode;
  Just, Fonts: string;
begin
  Result := '';
  Sizes := '';
  if not PsdKeptTySh(T, Ofs, Len) then Exit;
  Ty := PsdParseTySh(T.PsdKeep, Ofs, Len);
  Root := PsdTyShEngine(Ty);
  if Root = nil then Exit;
  try
    ED := Root.Get('EngineDict');
    RD := Root.Get('ResourceDict');
    SR := ED.Get('StyleRun');
    PR := ED.Get('ParagraphRun');
    FS := RD.Get('FontSet');
    A := SR.Get('RunArray');
    Fonts := '';
    for I := 0 to A.Count - 1 do
    begin
      if I > 0 then
      begin
        Sizes := Sizes + ',';
        Fonts := Fonts + ',';
      end;
      Sizes := Sizes + FloatToStr(A[I].Path('StyleSheet/StyleSheetData').NumOf('FontSize', 0));
      K := A[I].Path('StyleSheet/StyleSheetData').IntOf('Font', -1);
      if (K >= 0) and (FS[K] <> nil) then Fonts := Fonts + Utf8Of(FS[K].StrOf('Name', ''));
    end;
    A := PR.Get('RunArray');
    Just := '';
    for I := 0 to A.Count - 1 do
    begin
      if I > 0 then Just := Just + ',';
      Just := Just + IntToStr(A[I].Path('ParagraphSheet/Properties').IntOf('Justification', 0));
    end;
    Result := FName + '|' + EscLine(ED.Path('Editor').StrOf('Text', '')) + '|' + NumList(SR.Get('RunLengthArray')) +
      '|' + Just + '|' + IntToStr(ED.Path('Rendered/Shapes/Children/0/Cookie/Photoshop').IntOf('ShapeType', -1)) +
      '|' + Fonts;
  finally
    Root.Free;
  end;
end;

function SizesEqual(const A, B: string): Boolean;
var
  LA, LB: TStringList;
  I: Integer;
begin
  LA := TStringList.Create;
  LB := TStringList.Create;
  try
    LA.CommaText := A;
    LB.CommaText := B;
    Result := LA.Count = LB.Count;
    if Result then
      for I := 0 to LA.Count - 1 do
        if Abs(StrToFloatDef(LA[I], -1) - StrToFloatDef(LB[I], -2)) > 1e-3 then Result := False;
  finally
    LA.Free;
    LB.Free;
  end;
end;

(* all TySh blocks of a document's text objects, concatenated *)
function TyShBlocks(D: TImgDocument; out N: Integer): TBytes;
var
  I, Ofs, Len, P: Integer;
begin
  SetLength(Result, 0);
  N := 0;
  for I := 0 to D.Count - 1 do
    if (D[I] is TImgTextObject) and PsdKeptTySh(D[I], Ofs, Len) then
    begin
      P := Length(Result);
      SetLength(Result, P + Len);
      if Len > 0 then Move(D[I].PsdKeep[Ofs], Result[P], Len);
      Inc(N);
    end;
end;

procedure TestPsdCorpus;
var
  Files, Ref, Ours, Args, Edited: TStringList;
  I, J, K, N1, N2, NText, NTySh: Integer;
  D, D2: TImgDocument;
  F, Line, Sz, RefSz: string;
  B1, B2: TBytes;
  Parts: TStringList;
  Found, AllOk, Have: Boolean;
  Out1: string;
  ArgArr: array of string;
  M: TTxModel;
  Ty: TPsdTySh;
  Ofs, Len: Integer;
begin
  if (Corpus = '') or not DirectoryExists(Corpus) then
  begin
    WriteLn('SKIP: PSD corpus tests (set FMX_PSD_CORPUS)');
    Exit;
  end;
  Files := TStringList.Create;
  Ref := TStringList.Create;
  Ours := TStringList.Create;
  Parts := TStringList.Create;
  Edited := TStringList.Create;
  Parts.StrictDelimiter := True;
  Parts.Delimiter := '|';
  try
    FindPsds(Corpus, Files);
    for I := Files.Count - 1 downto 0 do
      if not FileHasTySh(Files[I]) then Files.Delete(I);
    Files.Sort;
    WriteLn('corpus files with text: ', Files.Count);
    for I := 0 to Files.Count - 1 do WriteLn('  ', ExtractFileName(Files[I]));
    Check(Files.Count >= 5, 'corpus: files with type layers found');
    Have := HavePsdTools;
    if Have then
    begin
      Out1 := OutDir + 'textref.txt';
      SetLength(ArgArr, Files.Count + 2);
      ArgArr[0] := TestsDir + 'TestTextLayer_xcheck.py';
      ArgArr[1] := 'ref';
      SetLength(ArgArr, Files.Count + 3);
      ArgArr[2] := Out1;
      for I := 0 to Files.Count - 1 do ArgArr[I + 3] := Files[I];
      Flush(Output);
      if ExecuteProcess(Python, ArgArr) = 0 then Ref.LoadFromFile(Out1)
      else Have := False;
    end;
    if not Have then WriteLn('SKIP: psd-tools reference (python3 / psd-tools missing)');
    for I := 0 to Files.Count - 1 do
    begin
      F := Files[I];
      try
        D := LoadImageFile(F);
      except
        on E: Exception do
        begin
          Check(False, 'corpus: ' + ExtractFileName(F) + ' loads: ' + E.Message);
          Continue;
        end;
      end;
      try
        NText := 0;
        NTySh := 0;
        AllOk := True;
        for J := 0 to D.Count - 1 do
        begin
          if PsdKeptTySh(D[J], Ofs, Len) then
          begin
            Inc(NTySh);
            if not (D[J] is TImgTextObject) then AllOk := False;
          end;
          if D[J] is TImgTextObject then
          begin
            Inc(NText);
            if TImgTextObject(D[J]).IsStale or TImgTextObject(D[J]).Rendered or
              not TImgTextObject(D[J]).TextGammaBlend then AllOk := False;
            (* the model's text is the engine's *)
            Ty := PsdParseTySh(D[J].PsdKeep, Ofs, Len);
            if PsdTyShToModel(Ty, M) then
            begin
              if not M.SameAs(TImgTextObject(D[J]).Model) then AllOk := False;
              M.Free;
            end
            else AllOk := False;
            if Have then
            begin
              Line := OurLine(ExtractFileName(F), D[J], Sz);
              Found := False;
              for K := 0 to Ref.Count - 1 do
              begin
                Parts.DelimitedText := Ref[K];
                if Parts.Count < 8 then Continue;
                if Line = Parts[0] + '|' + Parts[2] + '|' + Parts[3] + '|' + Parts[5] + '|' + Parts[6] + '|' + Parts[7] then
                begin
                  RefSz := Parts[4];
                  if SizesEqual(Sz, RefSz) then
                  begin
                    Found := True;
                    Ref.Delete(K);
                    Break;
                  end;
                end;
              end;
              Check(Found, 'engine data vs psd-tools: ' + Line);
            end;
          end;
        end;
        Check((NText > 0) and (NText = NTySh) and AllOk, Format('corpus: %s: %d type layers are live text, ' +
          'Photoshop''s pixels kept', [ExtractFileName(F), NText]));
        (* unedited: the same TySh bytes after a save *)
        B1 := TyShBlocks(D, N1);
        SaveImageFile(D, OutDir + 'rt.psd');
        D2 := LoadImageFile(OutDir + 'rt.psd');
        try
          B2 := TyShBlocks(D2, N2);
          Check((N1 = N2) and (Length(B1) = Length(B2)) and ((Length(B1) = 0) or CompareMem(@B1[0], @B2[0], Length(B1))),
            'corpus: ' + ExtractFileName(F) + ': unedited TySh bytes identical after saving');
        finally
          D2.Free;
        end;
        (* every type layer edited: appended text, a bold first character *)
        Edited.Clear;
        for J := 0 to D.Count - 1 do
          if (D[J] is TImgTextObject) and not TImgTextObject(D[J]).Model.Warped then
          begin
            D.ActiveIndex := J;
            Run(D, nil, 'text.replace', 'start=' + IntToStr(TImgTextObject(D[J]).Model.Len) + ' length=0 text=" ok"');
            Run(D, nil, 'text.set', 'start=0 length=1 bold=true');
            Edited.Add(TxStr(TImgTextObject(D[J]).Model.Text));
          end;
        SaveImageFile(D, OutDir + 'ed_' + ExtractFileName(F));
        D2 := LoadImageFile(OutDir + 'ed_' + ExtractFileName(F));
        try
          K := 0;
          AllOk := True;
          for J := 0 to D2.Count - 1 do
            if D2[J] is TImgTextObject then
            begin
              if (K >= Edited.Count) or (TxStr(TImgTextObject(D2[J]).Model.Text) <> Edited[K]) or
                not TImgTextObject(D2[J]).Model.Runs[0].Style.Bold then AllOk := False;
              Inc(K);
            end;
          Check(AllOk and (K = Edited.Count), Format('corpus: %s: %d edited type layers read back',
            [ExtractFileName(F), K]));
        finally
          D2.Free;
        end;
        if Have then
        begin
          SetLength(ArgArr, 3 + Edited.Count);
          ArgArr[0] := TestsDir + 'TestTextLayer_xcheck.py';
          ArgArr[1] := 'check';
          ArgArr[2] := OutDir + 'ed_' + ExtractFileName(F);
          for J := 0 to Edited.Count - 1 do
            ArgArr[3 + J] := StringReplace(Edited[J], #13, '\n', [rfReplaceAll]);
          Flush(Output);
          Check(ExecuteProcess(Python, ArgArr) = 0, 'corpus: psd-tools reads the edited ' + ExtractFileName(F));
        end;
      finally
        D.Free;
      end;
    end;
    if Have then Check(Ref.Count = 0, Format('engine data vs psd-tools: every reference layer matched (%d left)', [Ref.Count]));
  finally
    Files.Free;
    Ref.Free;
    Ours.Free;
    Parts.Free;
    Edited.Free;
  end;
end;

function FirstText(D: TImgDocument): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to D.Count - 1 do
    if D[I] is TImgTextObject then
    begin
      Result := I;
      Exit;
    end;
end;

procedure PsdToolsCheck(const F: string; const Texts: array of string; const What: string);
var
  A: array of string;
  I: Integer;
begin
  if not HavePsdTools then
  begin
    WriteLn('SKIP: psd-tools check of ', What);
    Exit;
  end;
  SetLength(A, 3 + Length(Texts));
  A[0] := TestsDir + 'TestTextLayer_xcheck.py';
  A[1] := 'check';
  A[2] := F;
  for I := 0 to High(Texts) do A[3 + I] := Texts[I];
  Flush(Output);
  Check(ExecuteProcess(Python, A) = 0, 'psd-tools reads ' + What);
end;

(* a PSD's text layers become live text objects with their effects, vector
   mask and inks kept: layer_effects.psd has a text layer per effect *)
procedure TestPsdKeepsFx;
var
  D: TImgDocument;
  I, NText, NFx: Integer;
  F: string;
begin
  F := IncludeTrailingPathDelimiter(Corpus) + 'layer_effects.psd';
  if (Corpus = '') or not FileExists(F) then
  begin
    WriteLn('SKIP: layer_effects.psd (set FMX_PSD_CORPUS)');
    Exit;
  end;
  D := LoadImageFile(F);
  try
    NText := 0;
    NFx := 0;
    for I := 0 to D.Count - 1 do
      if D[I] is TImgTextObject then
      begin
        Inc(NText);
        if D[I].LayerFx <> nil then Inc(NFx);
      end;
    Check(NText >= 9, Format('layer_effects.psd: text layers read as live text (%d)', [NText]));
    Check(NFx = NText, Format('layer_effects.psd: every text layer keeps its effects (%d of %d)', [NFx, NText]));
  finally
    D.Free;
  end;
end;

procedure TestPsdEdit;
var
  D, D2: TImgDocument;
  I, L0: Integer;
  T, T2: TImgTextObject;
  F: string;
  TX0: Double;
  Ty: TPsdTySh;
  Ofs, Len: Integer;
begin
  (* text made here, written as a type layer *)
  D := MakeTextDoc;
  try
    F := OutDir + 'native.psd';
    SaveImageFile(D, F);
    D2 := LoadImageFile(F);
    try
      I := FirstText(D2);
      Check(I >= 0, 'psd: FMXPaint text is written as a type layer');
      if I >= 0 then
      begin
        T2 := TImgTextObject(D2[I]);
        Check(T2.Model.Text = U('Ab c'#13'de'), 'psd: its text reads back');
        Check(Near(T2.Model.TX, 20) and Near(T2.Model.Runs[0].Style.Size, 20) and
          (T2.Model.Runs[0].Style.Color.G = 128) and (T2.Model.Runs[0].Style.Family = 'Arial'),
          'psd: position, size, colour and font read back');
        Check(SameRaster(T2.Raster, D[1].Raster) and not T2.Rendered, 'psd: pixels read back as written');
      end;
    finally
      D2.Free;
    end;
    PsdToolsCheck(F, ['Ab c'#10'de'], 'FMXPaint text');
  finally
    D.Free;
  end;
  if (Corpus = '') or not FileExists(IncludeTrailingPathDelimiter(Corpus) + 'text.psd') then
  begin
    WriteLn('SKIP: PSD edit tests (corpus text.psd missing)');
    Exit;
  end;
  (* edit a Photoshop type layer *)
  D := LoadImageFile(IncludeTrailingPathDelimiter(Corpus) + 'text.psd');
  try
    I := FirstText(D);
    D.ActiveIndex := I;
    T := TImgTextObject(D[I]);
    Check(T.Model.Text = U('Line 1'#13'Line 2'#13'Line 3 and text'), 'psd edit: text.psd reads three paragraphs');
    Check((T.Model.Runs[0].Style.PsName = 'ArialMT') and (T.Model.Runs[0].Style.Family = 'Arial') and
      Near(T.Model.Runs[0].Style.Size, 13), 'psd edit: font and size');
    Run(D, nil, 'text.replace', 'start=0 length=6 text="Hello world"');
    Run(D, nil, 'text.set', 'start=0 length=5 bold=true');
    T := TImgTextObject(D[I]);
    Check(T.Rendered and not T.IsStale, 'psd edit: redrawn on the first edit');
    F := OutDir + 'edited.psd';
    SaveImageFile(D, F);
    D2 := LoadImageFile(F);
    try
      T2 := TextObjectAt(D2, FirstText(D2));
      Check((T2 <> nil) and (T2.Model.Text = U('Hello world'#13'Line 2'#13'Line 3 and text')),
        'psd edit: the new text reads back');
      if T2 <> nil then
      begin
        Check((Length(T2.Model.Runs) = 2) and T2.Model.Runs[0].Style.Bold and (T2.Model.Runs[0].Len = 5) and
          not T2.Model.Runs[1].Style.Bold, 'psd edit: the new runs read back');
        Check((T2.Model.Runs[0].Style.PsName = 'Arial-BoldMT') and Near(T2.Model.TX, T.Model.TX),
          'psd edit: bold font name and position');
        Check(SameRaster(T2.Raster, T.Raster), 'psd edit: our pixels are saved');
        Check(T2.TextGammaBlend, 'psd edit: text gamma flag kept');
        Check(PsdKeptTySh(T2, Ofs, Len), 'psd edit: TySh kept');
        Ty := PsdParseTySh(T2.PsdKeep, Ofs, Len);
        Check(Ty.Ok and (PsdDescItemIndex(Ty.Items, 'textGridding') >= 0), 'psd edit: other descriptor keys kept');
      end;
    finally
      D2.Free;
    end;
    PsdToolsCheck(F, ['Hello world'#10'Line 2'#10'Line 3 and text'], 'the edited text');
  finally
    D.Free;
  end;
  (* moved, not edited: only the translation changes *)
  D := LoadImageFile(IncludeTrailingPathDelimiter(Corpus) + 'text.psd');
  try
    I := FirstText(D);
    T := TImgTextObject(D[I]);
    TX0 := T.Model.TX;
    L0 := T.Left;
    T.Left := T.Left + 5;
    F := OutDir + 'moved.psd';
    SaveImageFile(D, F);
    D2 := LoadImageFile(F);
    try
      T2 := TextObjectAt(D2, FirstText(D2));
      Check((T2 <> nil) and Near(T2.Model.TX, TX0 + 5) and (T2.Left = L0 + 5) and not T2.Rendered,
        'psd: a moved type layer keeps Photoshop''s pixels, translation updated');
    finally
      D2.Free;
    end;
  finally
    D.Free;
  end;
  (* painted over: written as pixels *)
  D := LoadImageFile(IncludeTrailingPathDelimiter(Corpus) + 'text.psd');
  try
    I := FirstText(D);
    D[I].Raster.PixelPtr(0, 0)^ := MakePixel(9, 9, 9, 255);
    F := OutDir + 'painted.psd';
    SaveImageFile(D, F);
    D2 := LoadImageFile(F);
    try
      Check(FirstText(D2) < 0, 'psd: a type layer painted over is saved as pixels');
    finally
      D2.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestEngineData;
var
  S: string;
  B, B2: TBytes;
  N, N2: TEdNode;
  I: Integer;
begin
  S := #10#10'<<'#10#9'/A 1'#10#9'/B -.5'#10#9'/C [ 1 2.0 /N true ]'#10#9'/D (abc\)\\)'#10 +
    #9'/E <<'#10#9#9'/F false'#10#9'>>'#10#9'/G [ << /H 3 >> << /H 4 >> ]'#10#9'/T (' + #$FE#$FF#0'A'#0'\('#0'\)' + ')'#10'>>';
  SetLength(B, Length(S));
  for I := 1 to Length(S) do B[I - 1] := Ord(S[I]);
  N := EdParse(B, 0, Length(B));
  Check(N <> nil, 'enginedata: parses');
  if N = nil then Exit;
  try
    Check((N.IntOf('A', 0) = 1) and Near(N.NumOf('B', 0), -0.5) and (N.Get('C').Count = 4) and
      (N.Get('C')[2].Kind = ekName) and N.Get('C')[3].Bool, 'enginedata: numbers, names, booleans, arrays');
    Check(N.StrOf('D', '') = U('abc)\'), 'enginedata: escaped bytes');
    Check(N.StrOf('T', '') = U('A()'), 'enginedata: UTF-16 strings');
    Check((N.Path('G/1').IntOf('H', 0) = 4) and not N.Get('E').BoolOf('F', True), 'enginedata: nested paths');
    B2 := EdWrite(N);
    N2 := EdParse(B2, 0, Length(B2));
    try
      Check((N2 <> nil) and (N2.Count = N.Count) and (N2.StrOf('T', '') = U('A()')) and
        (N2.StrOf('D', '') = U('abc)\')) and (N2.Path('G/0').IntOf('H', 0) = 3),
        'enginedata: written and read back');
      Check((N2 <> nil) and (N2.Get('B').NumText = '-.5'), 'enginedata: number spelling kept');
    finally
      N2.Free;
    end;
    Check((EdFormatNum(0.5, False) = '.5') and (EdFormatNum(-0.59346, False) = '-.59346') and
      (EdFormatNum(12, False) = '12.0') and (EdFormatNum(3, True) = '3'), 'enginedata: Photoshop number format');
  finally
    N.Free;
  end;
end;

procedure TestFontNames;
var
  F: string;
  B, I: Boolean;
begin
  PsdFontNameToFamily('Arial-BoldMT', F, B, I);
  Check((F = 'Arial') and B and not I, 'font: Arial-BoldMT');
  PsdFontNameToFamily('TimesNewRomanPSMT', F, B, I);
  Check((F = 'Times New Roman') and not B, 'font: TimesNewRomanPSMT');
  PsdFontNameToFamily('MyriadPro-BoldIt', F, B, I);
  Check((F = 'Myriad Pro') and B and I, 'font: MyriadPro-BoldIt');
  Check((PsdFamilyToFontName('Arial', True, False) = 'Arial-BoldMT') and
    (PsdFamilyToFontName('Segoe UI', False, True) = 'SegoeUI-Italic') and
    (PsdFamilyToFontName('Times New Roman', False, False) = 'TimesNewRomanPSMT'), 'font: names from families');
end;

begin
  Passed := 0;
  Failed := 0;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_textlayer/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  Corpus := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if ParamCount >= 1 then Corpus := ParamStr(1);
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir = '' then TestsDir := ExtractFilePath(ParamStr(0));
  TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  try
    TestModel;
    TestLayout;
    TestRender;
    TestObject;
    TestFxp;
    TestCommands;
    TestEngineData;
    TestFontNames;
    TestPsdEdit;
    TestPsdCorpus;
    TestPsdKeepsFx;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestTextLayer: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then ExitCode := 1;
end.
