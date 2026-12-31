program TestText16;

(*
  FMXPaint - engine tests for the text16 work:

  1. text of the other Indic scripts (Gurmukhi, Gujarati, Oriya, Telugu,
     Kannada, Malayalam), of the Universal Shaping Engine scripts
     (Sinhala, Tibetan, Javanese, Balinese, Tai Tham, Sundanese, Buginese,
     Batak, Cham), Mongolian (joining, free variation selectors) and text
     with a language (the font's language system, 'locl': Serbian and
     Macedonian Cyrillic, Polish, Turkish, Marathi, Nepali) laid out by
     the text layer, against HarfBuzz (uharfbuzz's glyphs and positions,
     Pillow's raqm drawing; TestText16_hbref.py): the same glyphs at the
     same positions, and the drawing's alpha IoU against the drawing
     without the shaping (TxShapeComplex15 False).
  2. every word of TestText16_words.txt (syllable patterns, real words and
     random syllables of each block, from its Unicode categories) shaped
     by TxsShape alone: the glyphs, advances and placements HarfBuzz gives
     (font units).
  3. the USE categories, shapers and language tags; the language in the
     model text, the PSD EngineData and the text style command.

  The fonts are read from FMX_TEXT16_FONTS (a directory; the tests of a
  font not there are skipped): the Noto fonts of the scripts (notofonts.
  github.io), Fira Sans, Source Serif 4 and TaiTham-lana-test.ttf, Noto
  Sans Tai Tham with its default language system copied under the script
  tag 'lana' (Noto's has only 'DFLT', with which HarfBuzz uses its default
  shaper; made with fontTools); DejaVu where installed. Working files go
  to FMX_TEST_OUT (default /tmp/fxt_text16/).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTextLayer, ImgOtKern, ImgOtGsub, ImgGlyphOutline, ImgTextShape,
  ImgPsdText, ImgEngineData, ImgMacro, ImgTextCmds, ImgTxGrapheme;

var
  Passed, Failed: Integer;
  OutDir, TestsDir, FontsDir, Fonts15Dir: string;
  CurLang: string; (* the language of the models NewModel makes *)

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

function U(C: Cardinal): UnicodeString;
begin
  if C >= $10000 then
    Result := WideChar($D800 + ((C - $10000) shr 10)) + WideChar($DC00 + ((C - $10000) and $3FF))
  else Result := WideChar(C);
end;

function StrOf(const Hex: string): UnicodeString;
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Delimiter := '.';
    L.StrictDelimiter := True;
    L.DelimitedText := Hex;
    Result := '';
    for I := 0 to L.Count - 1 do Result := Result + U(StrToInt('$' + L[I]));
  finally
    L.Free;
  end;
end;

function ReadBytes(const F: string): TBytes;
var
  S: TFileStream;
begin
  S := TFileStream.Create(F, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, S.Size);
    if S.Size > 0 then S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function HexBytes(const S: string): TBytes;
var
  I: Integer;
begin
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do Result[I] := StrToInt('$' + Copy(S, I * 2 + 1, 2));
end;

type
  TOutlineRast = class(TTxRasterizer)
  public
    Path: string;
    Ot: TOtKern;
    Outl: TGlyfOutlines;
    Asc, Desc: Integer;
    function HasFont(const Family: string): Boolean; override;
    procedure Metrics(const F: TTxFont; out Ascent, Descent: Single); override;
    function Advance(const F: TTxFont; const Ch: UnicodeString): Single; override;
    procedure DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster); override;
    function FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean; override;
    function Load(const APath: string): Boolean;
    destructor Destroy; override;
  end;

function TOutlineRast.Load(const APath: string): Boolean;
var
  Fnt, Gl, Lo, Hd, Mx, Hh: TBytes;
begin
  Path := APath;
  Fnt := ReadBytes(APath);
  Ot := TOtKern.Create;
  Ot.LoadFont(Fnt);
  SfntTable(Fnt, 'glyf', 0, Gl);
  SfntTable(Fnt, 'loca', 0, Lo);
  SfntTable(Fnt, 'head', 0, Hd);
  SfntTable(Fnt, 'maxp', 0, Mx);
  SfntTable(Fnt, 'hhea', 0, Hh);
  Asc := OtS16(Hh, 4);
  Desc := -OtS16(Hh, 6);
  Outl := TGlyfOutlines.Create;
  Result := Outl.Load(Gl, Lo, Hd, Mx);
  if not Result then
  begin
    (* text15: CFF outlines *)
    SfntTable(Fnt, 'CFF ', 0, Gl);
    Result := Outl.LoadCff(Gl, Hd);
  end;
end;

destructor TOutlineRast.Destroy;
begin
  Ot.Free;
  Outl.Free;
  inherited;
end;

function TOutlineRast.HasFont(const Family: string): Boolean;
begin
  Result := True;
end;

procedure TOutlineRast.Metrics(const F: TTxFont; out Ascent, Descent: Single);
begin
  Ascent := Asc * F.Size / Ot.UnitsPerEm;
  Descent := Desc * F.Size / Ot.UnitsPerEm;
end;

function TOutlineRast.Advance(const F: TTxFont; const Ch: UnicodeString): Single;
var
  I, N: Integer;
  C: Cardinal;
begin
  Result := 0;
  I := 1;
  while I <= Length(Ch) do
  begin
    C := TxCodeAt(Ch, I, N);
    Result := Result + Ot.GlyphAdvance(Ot.GlyphOf(C)) * F.Size / Ot.UnitsPerEm;
    Inc(I, N);
  end;
end;

(* each character's glyph at the pen, advancing by the font's advances (a
   cluster as a basic, unshaped layout draws it) *)
procedure TOutlineRast.DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster);
var
  P: TGlyphPath;
  I, J, N, Gl: Integer;
  X: Double;
  C: Cardinal;
begin
  P := TGlyphPath.Create;
  try
    for I := 0 to High(G) do
    begin
      X := G[I].X;
      J := 1;
      while J <= Length(G[I].Ch) do
      begin
        C := TxCodeAt(G[I].Ch, J, N);
        Inc(J, N);
        if (C = 13) or (C = 32) or (C = 9) then
        begin
          X := X + Ot.GlyphAdvance(Ot.GlyphOf(C)) * F.Size / Ot.UnitsPerEm;
          Continue;
        end;
        Gl := Ot.GlyphOf(C);
        Outl.AddGlyph(Gl, X, G[I].Y, F.Size / Ot.UnitsPerEm, P);
        X := X + Ot.GlyphAdvance(Gl) * F.Size / Ot.UnitsPerEm;
      end;
    end;
    P.Fill(Cov);
  finally
    P.Free;
  end;
end;

function TOutlineRast.FontFile(const F: TTxFont; out APath: string; out Index: Integer): Boolean;
begin
  APath := Path;
  Index := 0;
  Result := True;
end;

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

const
  Size = 24;
  RefW = 1100;

function LoadRef(const Fn: string; out W, H: Integer): TBytes;
var
  L: TStringList;
  K: Integer;
begin
  L := TStringList.Create;
  try
    L.LoadFromFile(Fn);
    K := Pos(' ', L[0]);
    W := StrToInt(Copy(L[0], 1, K - 1));
    H := StrToInt(Copy(L[0], K + 1, 9));
    Result := HexBytes(L[1]);
  finally
    L.Free;
  end;
end;

(* Flags: 1 no kerning, 2 no ligatures, 4 discretionary ligatures *)
function NewModel(const S: UnicodeString; Flags: Integer): TTxModel;
var
  St: TTxStyle;
begin
  St := DefaultTxStyle;
  St.Lang := CurLang;
  St.Family := 'Test';
  St.Size := Size;
  if (Flags and 1) <> 0 then St.KernMode := tkNone;
  if (Flags and 2) <> 0 then St.Ligatures := False;
  if (Flags and 4) <> 0 then St.DLigatures := True;
  Result := NewPointTextModel(S, St, 16, 48);
end;

procedure Compare(R: TTxRasterizer; const S: UnicodeString; Flags: Integer; const RefFile: string; out IoU: Double);
var
  M: TTxModel;
  Ras: TRaster;
  Ref: TBytes;
  W, H, AL, AT, X, Y: Integer;
  A, B, Inter, Uni: Double;
begin
  Ref := LoadRef(RefFile, W, H);
  M := NewModel(S, Flags);
  try
    Ras := RenderTextModel(M, R, AL, AT);
    try
      Inter := 0;
      Uni := 0;
      for Y := 0 to H - 1 do
        for X := 0 to W - 1 do
        begin
          A := 0;
          if (X - AL >= 0) and (Y - AT >= 0) and (X - AL < Ras.Width) and (Y - AT < Ras.Height) then
            A := Ras.PixelPtr(X - AL, Y - AT)^.A;
          B := Ref[Y * W + X];
          Inter := Inter + Min(A, B);
          Uni := Uni + Max(A, B);
        end;
      IoU := Inter / Max(Uni, 1e-9);
    finally
      Ras.Free;
    end;
  finally
    M.Free;
  end;
end;

function FirstCodeOf(const S: UnicodeString): Cardinal;
var
  N: Integer;
begin
  Result := TxCodeAt(S, 1, N);
end;

(* two glyphs drawn alike: the same, or the same advance and outline
   (a presentation form's glyph and the nominal letter's, as HarfBuzz
   picks it) *)
function GlyphsAlike(R: TOutlineRast; A, B: Integer): Boolean;
var
  PA, PB: TGlyphPath;
  L1, T1, R1, B1, L2, T2, R2, B2: Double;
begin
  Result := A = B;
  if Result or (R.Ot.GlyphAdvance(A) <> R.Ot.GlyphAdvance(B)) then Exit;
  PA := TGlyphPath.Create;
  PB := TGlyphPath.Create;
  try
    R.Outl.AddGlyph(A, 0, 0, 1, PA);
    R.Outl.AddGlyph(B, 0, 0, 1, PB);
    Result := PA.Bounds(L1, T1, R1, B1) and PB.Bounds(L2, T2, R2, B2) and (Abs(L1 - L2) < 0.5) and
      (Abs(T1 - T2) < 0.5) and (Abs(R1 - R2) < 0.5) and (Abs(B1 - B2) < 0.5);
  finally
    PA.Free;
    PB.Free;
  end;
end;

(* our glyphs against HarfBuzz's: every HarfBuzz glyph (id, pen + offset)
   has one of ours with the same id within Tol font units *)
function ComparePositions(R: TOutlineRast; const S: UnicodeString; Flags: Integer; const PosFile: string;
  out NMatch, NHb, NOurs: Integer; out MaxErr: Double): Boolean;
var
  L, Parts: TStringList;
  M: TTxModel;
  Fl: TTxFlow;
  I, J, Best, Upem, Gid: Integer;
  Pen, HX, HY, D, BD, Sc: Double;
  Used: array of Boolean;
begin
  Result := False;
  NMatch := 0;
  NHb := 0;
  NOurs := 0;
  MaxErr := 0;
  if not FileExists(PosFile) then Exit;
  L := TStringList.Create;
  Parts := TStringList.Create;
  M := NewModel(S, Flags);
  Fl := nil;
  try
    Parts.Delimiter := ' ';
    L.LoadFromFile(PosFile);
    Upem := StrToInt(Trim(L[0]));
    Fl := LayoutText(M, R, 1);
    Sc := Upem / Size;
    NOurs := 0;
    for J := 0 to High(Fl.Glyphs) do
      if not Fl.Glyphs[J].Brk and (Fl.Glyphs[J].Ch <> '') then Inc(NOurs);
    SetLength(Used, Length(Fl.Glyphs));
    for J := 0 to High(Used) do Used[J] := False;
    Pen := 0;
    for I := 1 to L.Count - 1 do
    begin
      Parts.DelimitedText := L[I];
      if Parts.Count < 4 then Continue;
      Inc(NHb);
      Gid := StrToInt(Parts[0]);
      HX := Pen + StrToInt(Parts[2]);
      HY := StrToInt(Parts[3]);
      Pen := Pen + StrToInt(Parts[1]);
      Best := -1;
      BD := 1E9;
      for J := 0 to High(Fl.Glyphs) do
      begin
        if Used[J] or Fl.Glyphs[J].Brk or (Fl.Glyphs[J].Ch = '') then Continue;
        if Fl.Glyphs[J].Gid > 0 then
        begin
          if not GlyphsAlike(R, Fl.Glyphs[J].Gid, Gid) then Continue;
        end
        else if (Length(Fl.Glyphs[J].Ch) > 2) or not GlyphsAlike(R, R.Ot.GlyphOf(FirstCodeOf(Fl.Glyphs[J].Ch)), Gid) then
          Continue;
        D := Max(Abs((Fl.Glyphs[J].X + Fl.Glyphs[J].OffX) * Sc - HX), Abs(Fl.Glyphs[J].OffY * Sc - HY));
        if D < BD then
        begin
          BD := D;
          Best := J;
        end;
      end;
      if Best >= 0 then
      begin
        Used[Best] := True;
        MaxErr := Max(MaxErr, BD);
        if BD <= 1.5 then Inc(NMatch);
      end
      else MaxErr := 1E9;
    end;
    Result := (NMatch = NHb) and (NOurs = NHb);
    if not Result then
    begin
      Write('    HarfBuzz:');
      for I := 1 to L.Count - 1 do Write(' [', L[I], ']');
      WriteLn;
      Write('    ours:');
      for J := 0 to High(Fl.Glyphs) do
        if not Fl.Glyphs[J].Brk and (Fl.Glyphs[J].Ch <> '') then
        begin
          Gid := Fl.Glyphs[J].Gid;
          if Gid <= 0 then Gid := R.Ot.GlyphOf(FirstCodeOf(Fl.Glyphs[J].Ch));
          Write(Format(' [%d %.0f %.0f]', [Gid, (Fl.Glyphs[J].X + Fl.Glyphs[J].OffX) * Sc, Fl.Glyphs[J].OffY * Sc]));
        end;
      WriteLn;
    end;
  finally
    Fl.Free;
    M.Free;
    L.Free;
    Parts.Free;
  end;
end;


type
  TCase = record
    Script: string;
    Font: string;   (* a path, or a file of FMX_TEXT16_FONTS *)
    What: string;
    Str: string;    (* hex code points; 'dl:' discretionary ligatures, 'xx:' a language *)
  end;

const
  NCases = 26;
  Cases: array[0..NCases - 1] of TCase = (
    (Script: 'guru'; Font: 'NotoSansGurmukhi-Regular.ttf'; What: 'Gurmukhi: words';
      Str: '0A2A.0A70.0A1C.0A3E.0A2C.0A40.20.0A17.0A41.0A30.0A2E.0A41.0A16.0A40.20.0A38.0A3C.0A3E.0A02.0A24.0A40.20.' +
      '0A15.0A4D.0A30.0A3F.0A2A.0A3E.20.0A2A.0A4D.0A30.0A40.0A24.20.0A38.0A71.0A1A.20.0A26.0A41.0A71.0A27'),
    (Script: 'guru'; Font: 'NotoSerifGurmukhi-Regular.ttf'; What: 'Gurmukhi (Serif): clusters';
      Str: '0A16.0A4D.0A19.20.0A22.0A70.0A22.0A4D.0A30.0A41.0A39.0A4D.0A18.0A3E.20.0A15.0A4D.0A2A.0A4D.0A18.20.' +
      '0A5A.0A4D.0A2D.0A40.20.0A15.0A4D.0A35.20.0A15.0A4D.0A2F.0A3E'),
    (Script: 'gujr'; Font: 'NotoSansGujarati-Regular.ttf'; What: 'Gujarati: words';
      Str: '0A97.0AC1.0A9C.0AB0.0ABE.0AA4.0AC0.20.0AB6.0ACD.0AB0.0AC0.20.0A95.0ACD.0AB7.20.0AA6.0ACD.0AB5.0ABE.0AB0.0ABE.20.' +
      '0AAA.0ACD.0AB0.0AC7.0AAE.20.0A9C.0ACD.0A9E.20.0AB0.0ACD.0A95.0ACC'),
    (Script: 'orya'; Font: 'NotoSansOriya-Regular.ttf'; What: 'Oriya: words';
      Str: '0B13.0B21.0B3C.0B3F.0B06.20.0B15.0B4D.0B37.20.0B2A.0B4D.0B30.0B47.0B2E.20.0B36.0B4D.0B30.0B40.20.' +
      '0B1C.0B4D.0B5F.0B4B.0B24.0B3F.20.0B30.0B4D.0B15.0B3F.20.0B38.0B4D.0B24.0B4D.0B30.0B40'),
    (Script: 'telu'; Font: 'NotoSansTelugu-Regular.ttf'; What: 'Telugu: words';
      Str: '0C24.0C46.0C32.0C41.0C17.0C41.20.0C36.0C4D.0C30.0C40.20.0C15.0C4D.0C37.20.0C2A.0C4D.0C30.0C47.0C2E.20.' +
      '0C38.0C4D.0C24.0C4D.0C30.0C40.20.0C15.0C3E.0C30.0C4D.0C2F.0C15.0C4D.0C30.0C2E.0C02.20.0C30.0C4D.0C15.0C3F'),
    (Script: 'knda'; Font: 'NotoSerifKannada-Regular.ttf'; What: 'Kannada (Serif): words';
      Str: '0C95.0CA8.0CCD.0CA8.0CA1.20.0CB6.0CCD.0CB0.0CC0.20.0C95.0CBE.0CB0.0CCD.0CAF.20.0CB8.0CCD.0CA4.0CCD.0CB0.0CC0.20.' +
      '0C95.0CCD.0CB7.20.0CB0.0CCD.0C95.0CC0.20.0C95.0CC6.0CD5'),
    (Script: 'mlym'; Font: 'NotoSansMalayalam-Regular.ttf'; What: 'Malayalam: words, chillus';
      Str: '0D2E.0D32.0D2F.0D3E.0D33.0D02.20.0D15.0D4D.0D37.20.0D28.0D4D.0D31.0D46.20.0D15.0D3E.0D30.0D4D.0D2F.0D02.20.' +
      '0D7D.20.0D36.0D4D.0D30.0D40.20.0D15.0D4A.20.0D23.0D4D.0D7A.20.0D4E.0D15.0D3E'),
    (Script: 'sinh'; Font: 'NotoSansSinhala-Regular.ttf'; What: 'Sinhala: words, rakaransaya, yansaya';
      Str: '0DC1.0DCA.200D.0DBB.0DD3.20.0DBD.0D82.0D9A.0DCF.20.0DC3.0DD2.0D82.0DC4.0DBD.20.0D9A.0DCA.200D.0DC2.20.' +
      '0D9A.0DCA.200D.0DBA.20.0D9A.0DDC.20.0D9A.0DD9.0DCF.20.0DBB.0DCA.200D.0D9A'),
    (Script: 'sinh'; Font: 'NotoSerifSinhala-Regular.ttf'; What: 'Sinhala (Serif): split vowels, touching letters';
      Str: '0D9A.0DDD.20.0D9A.0DDE.20.0D9A.0DD9.0DDF.20.0DB1.0DCA.200D.0DAF.20.0DA4.0DCA.200D.0DA2.20.0D9A.0DCA.0DC2'),
    (Script: 'tibt'; Font: 'NotoSerifTibetan-Regular.ttf'; What: 'Tibetan: stacks';
      Str: '0F56.0F7C.0F51.0F0B.0F61.0F72.0F42.20.0F40.0FA1.0F96.20.0F41.0F55.0FAA.0F8D.20.0F60.0FAC.0F5C.0FB4.0F42.20.' +
      '0F5B.0FB0.0F64.0FA1.0FA3.0F61.0F7A.20.0F66.0F92.0FB2.0F74.0F56'),
    (Script: 'java'; Font: 'NotoSansJavanese-Regular.ttf'; What: 'Javanese: pangkon, pasangan, pre-base vowels';
      Str: 'A9A8.A9C0.A998.A9BD.A993.A9BA.A98D.A9C0.A984.A9BD.20.A9A4.A981.A987.A982.A985.A9B3.20.A9A9.A9B3.A9B6.A999.A9C0.A9A7.A9BB.20.' +
      'A98E.A9C0.A997.A9BC.A9AF.A981.A9B1.A981.A9B5.20.A98D.A9C0.A9A6'),
    (Script: 'bali'; Font: 'NotoSansBalinese-Regular.ttf'; What: 'Balinese: adeg-adeg, gantungan';
      Str: '1B2D.1B44.1B13.20.1B30.1B34.1B04.1B26.1B1B.1B44.1B45.20.1B24.1B41.1B36.1B09.1B44.1B17.1B3D.1B43.20.' +
      '1B10.1B44.1B1F.1B44.1B14.1B44.1B0B.1B05.20.1B2C.1B3E.1B13.1B40'),
    (Script: 'lana'; Font: 'TaiTham-lana-test.ttf'; What: 'Tai Tham (lana tables): sakot, medials';
      Str: '1A2F.1A45.1A69.1A75.20.1A21.1A77.1A7F.20.1A40.1A33.1A53.20.1A41.1A60.1A36.1A69.20.1A29.1A79.1A24.1A61.20.1A20.1A60.1A26'),
    (Script: 'lana'; Font: 'NotoSansTaiTham-Regular.ttf'; What: 'Tai Tham (Noto, DFLT tables): default shaping';
      Str: '1A2F.1A45.1A69.1A75.20.1A21.1A77.1A7F.20.1A40.1A33.1A53.20.1A41.1A60.1A36.1A69'),
    (Script: 'sund'; Font: 'NotoSansSundanese-Regular.ttf'; What: 'Sundanese: words';
      Str: '1BBB.1B8D.1BAB.1BBC.1BA8.1BA2.1B8C.1B82.20.1BBC.1BA8.1BA3.20.1B96.1BAE.1BA4.1B81.1B8F.1BAB.1B9D.1B82.20.' +
      '1B8E.1BA5.1BA5.1BBF.1BAB.1B9D.1BAF.1B80.20.1B8D.1B82.1BA4'),
    (Script: 'bugi'; Font: 'NotoSansBuginese-Regular.ttf'; What: 'Buginese: pre-base e';
      Str: '1A11.1A1B.1A17.1A0E.1A17.1A1A.1A03.1A18.1A1B.20.1A03.1A19.1A1B.20.1A0F.1A15.1A1B.1A12.1A18.20.1A14.1A0F.1A18.1A19.1A12.1A18.1A1A'),
    (Script: 'batk'; Font: 'NotoSansBatak-Regular.ttf'; What: 'Batak: pangolat, panongonan';
      Str: '1BC8.1BF3.1BEA.20.1BCB.1BEF.1BC9.1BE8.1BEF.20.1BC2.1BF3.1BE5.1BF3.1BDB.20.1BD1.1BE6.1BE3.1BF1.20.1BE1.1BDA.1BED.1BEC'),
    (Script: 'cham'; Font: 'NotoSansCham-Regular.ttf'; What: 'Cham: medials, finals';
      Str: 'AA00.AA35.AA24.AA07.AA2C.AA4D.20.AA25.AA48.AA32.AA2D.AA1B.AA29.AA36.20.AA16.AA30.AA29.20.AA09.AA36.AA07.AA2A.20.' +
      'AA1F.AA4D.AA2A.AA48.AA30.AA33'),
    (Script: 'mong'; Font: 'NotoSansMongolian-Regular.ttf'; What: 'Mongolian: joining, free variation selectors';
      Str: '182E.1823.1829.182D.1823.182F.20.1820.183B.1820.20.1858.1862.1854.20.182E.180F.1820.20.1820.1837.180C.20.' +
      '182A.1820.180B.1820.1828'),
    (Script: 'locl'; Font: '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'; What: 'Serbian Cyrillic (DejaVu Sans): locl';
      Str: 'sr:0431.0435.043E.0433.0440.0430.0434.20.0433.0434.0435.20.043F.0443.0442'),
    (Script: 'locl'; Font: '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'; What: 'Macedonian Cyrillic (DejaVu Sans): locl';
      Str: 'mk:0431.0438.0442.043E.043B.0430.20.0433.0434.0435'),
    (Script: 'locl'; Font: 'FiraSans-Regular.ttf'; What: 'Polish (Fira Sans): kreska accents';
      Str: 'pl:4B.72.61.6B.F3.77.20.17A.64.17A.62.142.6F.20.107.6D.61.20.15A.77.69.119.74.79'),
    (Script: 'locl'; Font: 'FiraSans-Regular.ttf'; What: 'Turkish (Fira Sans): fi without ligature';
      Str: 'tr:6F.66.66.69.63.65.20.66.69.15F.20.44.69.79.61.72.62.61.6B.131.72'),
    (Script: 'locl'; Font: 'FiraSans-Regular.ttf'; What: 'Turkish text without a language: ligatures';
      Str: '6F.66.66.69.63.65.20.66.69.15F'),
    (Script: 'locl'; Font: 'NotoSansDevanagari-Regular.ttf'; What: 'Marathi (Noto Sans Devanagari): locl';
      Str: 'mr:0936.094D.0930.0940.20.0932.0939.093E.0928.20.091D.0947.0902.0921.093E.20.0967.0968.0969.096A.096B'),
    (Script: 'locl'; Font: 'NotoSansDevanagari-Regular.ttf'; What: 'Nepali (Noto Sans Devanagari): locl';
      Str: 'ne:0936.094D.0930.0940.20.091D.0942.0920.20.0967.0968.0969.096A.096B.096C.096D.096E.096F'));

function FontPath(const F: string): string;
begin
  if (F <> '') and (F[1] = '/') then Result := F
  else if (FontsDir <> '') and FileExists(FontsDir + F) then Result := FontsDir + F
  else if (Fonts15Dir <> '') and FileExists(Fonts15Dir + F) then Result := Fonts15Dir + F
  else Result := '';
end;

(* the case's flags (NewModel), language and string without its prefixes *)
procedure CaseFlags(const Str: string; out Hex, Lang: string; out Flags: Integer);
begin
  Hex := Str;
  Flags := 0;
  Lang := '';
  while (Length(Hex) > 3) and (Hex[3] = ':') do
  begin
    if Copy(Hex, 1, 3) = 'dl:' then Flags := Flags or 4
    else Lang := Copy(Hex, 1, 2);
    Delete(Hex, 1, 3);
  end;
end;

function RunPy(const Args: array of string): Boolean;
var
  A: array of string;
  K: Integer;
begin
  SetLength(A, 2 + Length(Args));
  A[0] := '-I';
  A[1] := TestsDir + 'TestText16_hbref.py';
  for K := 0 to High(Args) do A[2 + K] := Args[K];
  Flush(Output);
  Result := ExecuteProcess(Python, A) = 0;
end;

(* ====================================================================== *)
(* 1. text laid out by the layer against HarfBuzz                          *)
(* ====================================================================== *)

type
  TScriptSum = record
    Script: string;
    Cases, PosOk: Integer;
    IoU, IoU0: Double;
    Words, WordsOk: Integer;
  end;

var
  Sums: array[0..31] of TScriptSum;
  NSums: Integer;

function SumOf(const Script: string): Integer;
var
  I: Integer;
begin
  for I := 0 to NSums - 1 do
    if Sums[I].Script = Script then
    begin
      Result := I;
      Exit;
    end;
  Result := NSums;
  Sums[NSums].Script := Script;
  Sums[NSums].Cases := 0;
  Sums[NSums].PosOk := 0;
  Sums[NSums].IoU := 0;
  Sums[NSums].IoU0 := 0;
  Sums[NSums].Words := 0;
  Sums[NSums].WordsOk := 0;
  Inc(NSums);
end;

procedure TestShaped;
var
  K, Flags, NM, NH, NO, Si: Integer;
  P, Dir, Hex, Lang: string;
  R: TOutlineRast;
  IoU, IoU0, Err: Double;
  S: UnicodeString;
  PosOk: Boolean;
begin
  for K := 0 to NCases - 1 do
  begin
    P := FontPath(Cases[K].Font);
    if (P = '') or not FileExists(P) then
    begin
      WriteLn('SKIP: ', Cases[K].What, ' (', Cases[K].Font, ' not found)');
      Continue;
    end;
    Dir := OutDir + 'case' + IntToStr(K);
    ForceDirectories(Dir);
    if not RunPy(['draw', P, IntToStr(Size), IntToStr(RefW), Dir, Cases[K].Str]) then
    begin
      Check(False, 'HarfBuzz references (TestText16_hbref.py) for ' + Cases[K].What);
      Continue;
    end;
    CaseFlags(Cases[K].Str, Hex, Lang, Flags);
    CurLang := TxsOtLangTag(Lang);
    S := StrOf(Hex);
    R := TOutlineRast.Create;
    try
      R.Load(P);
      TxShapeComplex15 := True;
      PosOk := ComparePositions(R, S, Flags, Dir + '/pos0.txt', NM, NH, NO, Err);
      Compare(R, S, Flags, Dir + '/ref0.txt', IoU);
      TxShapeComplex15 := False;
      Compare(R, S, Flags, Dir + '/ref0.txt', IoU0);
      TxShapeComplex15 := True;
      WriteLn(Format('  %-55s IoU %.4f (without the shaping %.4f)  glyphs %d/%d (ours %d), max error %.2f units',
        [Cases[K].What, IoU, IoU0, NM, NH, NO, Err]));
      Check(PosOk, Cases[K].What + ': HarfBuzz''s glyphs at HarfBuzz''s positions');
      Check(IoU >= IoU0 - 1e-6, Cases[K].What + Format(': not worse than without the shaping (%.4f >= %.4f)', [IoU, IoU0]));
      Check(IoU > 0.85, Cases[K].What + ': near HarfBuzz and FreeType''s (hinted) drawing');
      Si := SumOf(Cases[K].Script);
      Inc(Sums[Si].Cases);
      Inc(Sums[Si].PosOk, Ord(PosOk));
      Sums[Si].IoU := Sums[Si].IoU + IoU;
      Sums[Si].IoU0 := Sums[Si].IoU0 + IoU0;
    finally
      R.Free;
    end;
  end;
  CurLang := '';
end;

(* ====================================================================== *)
(* 2. words by TxsShape against HarfBuzz                                   *)
(* ====================================================================== *)

procedure TestWordsFont(const Section, FontFile: string; Known: Integer; Words, Langs: TStringList);
var
  I, J, Si, Fl, Mism: Integer;
  P, OutF, Hex, Scr, Line, Lang: string;
  L, Parts, Hb, HbG: TStringList;
  Fnt, Gs, Gd: TBytes;
  Ot: TOtKern;
  G: TOtGsub;
  Codes: TOtCardArray;
  Gl: TTxsGlyphArray;
  Ok: Boolean;
begin
  P := FontPath(FontFile);
  if (P = '') or not FileExists(P) then
  begin
    WriteLn('SKIP: words of ', Section, ' (', FontFile, ' not found)');
    Exit;
  end;
  OutF := OutDir + 'words_' + Section + '_' + ChangeFileExt(ExtractFileName(P), '.txt');
  if not RunPy(['words', P, TestsDir + 'TestText16_words.txt', Section, OutF]) then
  begin
    Check(False, 'HarfBuzz references for the words of ' + Section + ' in ' + FontFile);
    Exit;
  end;
  L := TStringList.Create;
  Parts := TStringList.Create;
  Hb := TStringList.Create;
  HbG := TStringList.Create;
  Fnt := ReadBytes(P);
  Ot := TOtKern.Create;
  G := TOtGsub.Create;
  try
    L.Delimiter := '.';
    L.StrictDelimiter := True;
    Parts.Delimiter := ' ';
    HbG.Delimiter := '|';
    HbG.StrictDelimiter := True;
    Hb.LoadFromFile(OutF);
    Ot.LoadFont(Fnt);
    Ot.Features := OtAllGposFeatures;
    SfntTable(Fnt, 'GSUB', 0, Gs);
    SfntTable(Fnt, 'GDEF', 0, Gd);
    G.Load(Gs, Gd);
    Mism := 0;
    Si := SumOf(Section);
    for I := 0 to Words.Count - 1 do
    begin
      Hex := Words[I];
      Lang := Langs[I];
      Fl := TxsKern or TxsLiga;
      if Copy(Hex, 1, 3) = 'dl:' then
      begin
        Fl := Fl or TxsDLig;
        Delete(Hex, 1, 3);
      end;
      L.DelimitedText := Hex;
      SetLength(Codes, L.Count);
      Scr := 'DFLT';
      for J := 0 to L.Count - 1 do
      begin
        Codes[J] := StrToInt('$' + L[J]);
        if (Scr = 'DFLT') and (OtScriptOf(Codes[J]) <> 'DFLT') then Scr := OtScriptOf(Codes[J]);
      end;
      if Lang = '-' then Lang := '';
      Ok := TxsShape(G, Ot, Codes, 0, 0, Scr, Lang, Fl, Gl) and (I < Hb.Count);
      if Ok then
      begin
        HbG.DelimitedText := Hb[I];
        Ok := HbG.Count = Length(Gl);
      end;
      if Ok then
        for J := 0 to High(Gl) do
        begin
          Parts.DelimitedText := HbG[J];
          if (StrToInt(Parts[0]) <> Gl[J].Gid) or (Abs(StrToInt(Parts[1]) - Gl[J].XAdv) > 1) or
            (Abs(StrToInt(Parts[2]) - Gl[J].XOff) > 1) or (Abs(StrToInt(Parts[3]) - Gl[J].YOff) > 1) then Ok := False;
        end;
      Inc(Sums[Si].Words);
      if Ok then Inc(Sums[Si].WordsOk)
      else
      begin
        Inc(Mism);
        Line := '';
        for J := 0 to High(Gl) do Line := Line + Format(' [%d %d %d %d]', [Gl[J].Gid, Gl[J].XAdv, Gl[J].XOff, Gl[J].YOff]);
        WriteLn('    word ', Langs[I], ' ', Words[I], ': ours', Line);
        if I < Hb.Count then WriteLn('      HarfBuzz ', Hb[I]);
      end;
    end;
    WriteLn(Format('  %-5s %-36s words %d/%d', [Section, ExtractFileName(P), Words.Count - Mism, Words.Count]));
    Check(Mism <= Known, Format('%s (%s): %d words HarfBuzz''s glyphs, advances and placements (%d differ, %d known)',
      [Section, ExtractFileName(P), Words.Count, Mism, Known]));
  finally
    G.Free;
    Ot.Free;
    L.Free;
    Parts.Free;
    Hb.Free;
    HbG.Free;
  end;
end;

procedure TestWords;
var
  F, Words, Langs, Parts: TStringList;
  I, K, Known: Integer;
  Section: string;
  Fonts: array of string;

  procedure FlushSection;
  var
    Q: Integer;
  begin
    if Section <> '' then
      for Q := 0 to High(Fonts) do TestWordsFont(Section, Fonts[Q], Known, Words, Langs);
    Words.Clear;
    Langs.Clear;
  end;

begin
  F := TStringList.Create;
  Words := TStringList.Create;
  Langs := TStringList.Create;
  Parts := TStringList.Create;
  try
    Parts.Delimiter := ' ';
    Parts.StrictDelimiter := False;
    F.LoadFromFile(TestsDir + 'TestText16_words.txt');
    Section := '';
    Known := 0;
    for I := 0 to F.Count - 1 do
    begin
      Parts.DelimitedText := Trim(F[I]);
      if Parts.Count = 0 then Continue;
      if Parts[0] = '#' then
      begin
        if (Parts.Count > 3) and (StrToIntDef(Parts[2], -1) >= 0) then
        begin
          FlushSection;
          Section := Parts[1];
          Known := StrToInt(Parts[2]);
          SetLength(Fonts, Parts.Count - 3);
          for K := 3 to Parts.Count - 1 do Fonts[K - 3] := Parts[K];
        end;
        Continue;
      end;
      if (Section = '') or (Parts.Count < 2) then Continue;
      Langs.Add(Parts[0]);
      Words.Add(Parts[1]);
    end;
    FlushSection;
  finally
    F.Free;
    Words.Free;
    Langs.Free;
    Parts.Free;
  end;
end;

(* ====================================================================== *)
(* 3. tables and settings                                                  *)
(* ====================================================================== *)

procedure TestTables;
begin
  Check((TxsShaperOf('sinh') = TxsUse) and (TxsShaperOf('tibt') = TxsUse) and (TxsShaperOf('java') = TxsUse) and
    (TxsShaperOf('bali') = TxsUse) and (TxsShaperOf('lana') = TxsUse) and (TxsShaperOf('guru') = TxsIndic) and
    (TxsShaperOf('knda') = TxsIndic) and (TxsShaperOf('mong') = TxsArabic) and (TxsShaperOf('thai') = TxsThai),
    'the shaper of each script: USE for Sinhala, Tibetan, Javanese, Balinese, Tai Tham');
  Check((TxsUseCategory($1B13) = UxB) and (TxsUseCategory($1B44) = UxH) and (TxsUseCategory($1B3E) = UxVPre) and
    (TxsUseCategory($A9C0) = UxH) and (TxsUseCategory($A9BE) = UxMPst) and (TxsUseCategory($1A60) = UxSk) and
    (TxsUseCategory($0F90) = UxSUB) and (TxsUseCategory($0DCA) = UxHVM) and
    (TxsUseCategory($200C) = UxZWNJ) and (TxsUseCategory($034F) = UxCGJ),
    'USE categories (UCD 15.1 with Microsoft''s overrides): Balinese ka B, adeg-adeg H, taling VPre; Javanese pangkon H, ' +
    'cakra MPst; Tai Tham sakot Sk; Tibetan subjoined SUB; Sinhala al-lakuna HVM; ZWNJ; CGJ');
  Check(TxsIsUseScript('java') and TxsIsUseScript('tibt') and not TxsIsUseScript('deva') and not TxsIsUseScript('latn'),
    'USE scripts');
  Check((TxsOtLangTag('sr') = 'SRB ') and (TxsOtLangTag('sr-Cyrl') = 'SRB ') and (TxsOtLangTag('mk') = 'MKD ') and
    (TxsOtLangTag('pl') = 'PLK ') and (TxsOtLangTag('tr') = 'TRK ') and (TxsOtLangTag('mr') = 'MAR ') and
    (TxsOtLangTag('ne') = 'NEP ') and (TxsOtLangTag('SRB') = 'SRB ') and (TxsOtLangTag('srb') = 'SRB ') and
    (TxsOtLangTag('') = '') and (TxsOtLangTag('xx') = ''), 'language tags: BCP 47 to OpenType');
  Check((TxsPsdLangTag(0) = '') and (TxsPsdLangTag(14) = '') and (TxsPsdLangTag(21) = 'SRB ') and
    (TxsPsdLangTag(23) = 'PLK ') and (TxsPsdLangTag(26) = 'TRK ') and (TxsPsdLangTag(18) = 'RUS ') and
    (TxsPsdLangTag(4) = 'DEU ') and (TxsPsdLangTag(99) = '') and (TxsPsdLangIndex('PLK') = 23) and
    (TxsPsdLangIndex('tr') = 26) and (TxsPsdLangIndex('MKD') = -1),
    'Photoshop language numbers: Serbian 21, Polish 23, Turkish 26 (English as none)');
end;

procedure TestSettings;
var
  M, M2: TTxModel;
  S: TTxStyle;
  Ty: TPsdTySh;
  B: TBytes;
  Root, SSD: TEdNode;
  MP: TMacroParams;
begin
  S := DefaultTxStyle;
  Check(S.Lang = '', 'no language by default');
  S.Size := 20;
  M := NewPointTextModel(StrOf('62.62.20.62.62'), S, 0, 0);
  M2 := TTxModel.Create;
  try
    S := M.Runs[0].Style;
    S.Lang := TxsOtLangTag('pl');
    M.SetStyle(0, 2, S, [sfLang]);
    Check((M.Runs[0].Style.Lang = 'PLK ') and (M.Runs[1].Style.Lang = ''), 'language: set on a range');
    Check(M2.FromText(M.ToText) and M2.SameAs(M) and (M2.Runs[0].Style.Lang = 'PLK ') and (M2.Runs[1].Style.Lang = ''),
      'language: model text round trip');
    Ty.Ok := False;
    B := PsdBuildTySh(Ty, M);
    Ty := PsdParseTySh(B, 0, Length(B));
    Root := PsdTyShEngine(Ty);
    try
      SSD := nil;
      if Root <> nil then SSD := Root.Path('EngineDict/StyleRun/RunArray/0/StyleSheet/StyleSheetData');
      Check((SSD <> nil) and (SSD.IntOf('Language', -1) = 23), 'language: EngineData Language 23 (Polish)');
    finally
      Root.Free;
    end;
    M2.Free;
    M2 := nil;
    Check(PsdTyShToModel(Ty, M2) and (M2.Runs[0].Style.Lang = 'PLK ') and (M2.Runs[1].Style.Lang = ''),
      'language: read back from the TySh');
    MP := TMacroParams.Create;
    try
      MP.SetInt('start', 3);
      MP.SetInt('length', 2);
      MP.SetStr('lang', 'sr');
      TextApplySet(M, MP);
      Check((M.StyleAt(3).Lang = 'SRB ') and (M.StyleAt(0).Lang = 'PLK '), 'language: the text style command sets it');
    finally
      MP.Free;
    end;
  finally
    M.Free;
    M2.Free;
  end;
end;

procedure Report;
var
  I: Integer;
begin
  WriteLn('  per script (cases: HarfBuzz''s glyphs at its positions; mean IoU with / without the shaping; words):');
  for I := 0 to NSums - 1 do
    with Sums[I] do
      if Cases > 0 then
        WriteLn(Format('    %-5s cases %d/%d  IoU %.4f / %.4f  words %d/%d',
          [Script, PosOk, Cases, IoU / Cases, IoU0 / Cases, WordsOk, Words]))
      else
        WriteLn(Format('    %-5s words %d/%d', [Script, WordsOk, Words]));
end;

begin
  Passed := 0;
  Failed := 0;
  NSums := 0;
  CurLang := '';
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir = '' then TestsDir := ExtractFilePath(ParamStr(0));
  TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_text16/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  FontsDir := GetEnvironmentVariable('FMX_TEXT16_FONTS');
  if FontsDir <> '' then FontsDir := IncludeTrailingPathDelimiter(FontsDir);
  Fonts15Dir := GetEnvironmentVariable('FMX_TEXT15_FONTS');
  if Fonts15Dir <> '' then Fonts15Dir := IncludeTrailingPathDelimiter(Fonts15Dir);
  TestTables;
  TestSettings;
  if (Python = '') or
    (ExecuteProcess(Python, ['-I', '-c', 'import uharfbuzz; from PIL import features; import sys; sys.exit(0 if features.check("raqm") else 1)']) <> 0) then
    WriteLn('SKIP: against HarfBuzz and FreeType (python3 with uharfbuzz, Pillow and raqm needed)')
  else
  begin
    TestShaped;
    TestWords;
    Report;
  end;
  WriteLn(Format('TestText16: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
