program TestText15;

(*
  FMXPaint - engine tests for the text15 work:

  1. CFF outlines (ImgGlyphOutline over ImgCff) against FreeType: text in
     OpenType-CFF fonts drawn by glyph index.
  2. text shaped by the font's tables (ImgTextShape): Arabic joining from
     the font's GSUB (init / medi / fina / isol, rlig, calt, mset), Indic
     (Devanagari, Bengali, Tamil: syllables, reordering, reph, half and
     below-base forms), Thai and Lao (sara am), Khmer (coeng, pre-base
     vowels), Myanmar (kinzi, medial ra), and ligatures in ordinary text
     with the layer's ligature settings, against HarfBuzz (uharfbuzz's
     glyphs and positions, Pillow's raqm drawing; TestText15_hbref.py):
     the same glyphs at the same positions, and the drawing's alpha IoU
     against the drawing without the shaping (TxShapeComplex15 False).
  3. every word of those texts shaped by TxsShape alone: the glyphs,
     advances and placements HarfBuzz gives (font units).
  4. the joining types and shapers by script; the ligature settings in
     the model text, the PSD EngineData and the text style command.

  The Noto and Source fonts are read from FMX_TEXT15_FONTS (a directory;
  the tests of a font not there are skipped); DejaVu, FreeFont, URW,
  Inter and TLWG where installed. Working files go to FMX_TEST_OUT
  (default /tmp/fxt_text15/).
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
    Font: string;   (* a path, or a file of FMX_TEXT15_FONTS *)
    What: string;
    Str: string;    (* hex code points; 'nl:' no ligatures, 'dl:' discretionary *)
  end;

const
  NCases = 33;
  Cases: array[0..NCases - 1] of TCase = (
    (Script: 'deva'; Font: 'NotoSansDevanagari-Regular.ttf'; What: 'Devanagari: UDHR article 1';
      Str: '938.92D.940.20.92E.928.941.937.94D.92F.94B.902.20.915.94B.20.917.94C.930.935.20.914.930.' +
      '20.905.927.93F.915.93E.930.94B.902.20.915.947.20.92E.93E.92E.932.947.20.92E.947.902.20.' +
      '91C.928.94D.92E.91C.93E.924.20.938.94D.935.924.928.94D.924.94D.930.924.93E.20.914.930.20.' +
      '938.92E.93E.928.924.93E.20.92A.94D.930.93E.92A.94D.924.20.939.948.964'),
    (Script: 'deva'; Font: 'NotoSansDevanagari-Regular.ttf'; What: 'Devanagari: conjuncts, reph, eyelash ra';
      Str: '915.94D.937.924.94D.930.93F.92F.20.936.94D.930.943.902.917.93E.930.20.926.94D.935.93E.930.' +
      '93E.20.939.94D.930.926.92F.20.930.94D.200D.92F.20.915.930.94D.924.94D.924.935.94D.92F.20.' +
      '909.926.94D.918.93E.91F.928.20.91F.94D.930.915.20.915.94D.930.93F.915.947.91F.20.92A.94D.' +
      '930.93E.930.94D.925.928.93E'),
    (Script: 'deva'; Font: 'NotoSansDevanagari-Regular.ttf'; What: 'Devanagari: ZWJ / ZWNJ half forms';
      Str: '915.94D.200D.937.20.915.94D.200C.937'),
    (Script: 'beng'; Font: 'NotoSansBengali-Regular.ttf'; What: 'Bengali: UDHR article 1';
      Str: '9B8.9AE.9B8.9CD.9A4.20.9AE.9BE.9A8.9C1.9B7.20.9B8.9CD.9AC.9BE.9A7.9C0.9A8.9AD.9BE.9AC.9C7.' +
      '20.9B8.9AE.9BE.9A8.20.9AE.9B0.9CD.9AF.9BE.9A6.9BE.20.98F.9AC.982.20.985.9A7.9BF.995.9BE.' +
      '9B0.20.9A8.9BF.9AF.9BC.9C7.20.99C.9A8.9CD.9AE.997.9CD.9B0.9B9.9A3.20.995.9B0.9C7.964'),
    (Script: 'beng'; Font: 'NotoSansBengali-Regular.ttf'; What: 'Bengali: split vowels, reph, ya-phala';
      Str: '995.9CB.20.995.9CC.20.9B0.9CD.995.9CD.9AF.20.9B6.9CD.9B0.9C0.20.995.9CD.9B7.9CD.9AE'),
    (Script: 'taml'; Font: 'NotoSansTamil-Regular.ttf'; What: 'Tamil: UDHR article 1';
      Str: 'BAE.BA9.BBF.BA4.BAA.BCD.20.BAA.BBF.BB1.BB5.BBF.BAF.BBF.BA9.BB0.BCD.20.B9A.B95.BB2.BB0.BC1.' +
      'BAE.BCD.20.B9A.BC1.BA4.BA8.BCD.BA4.BBF.BB0.BAE.BBE.B95.BB5.BC7.20.BAA.BBF.BB1.B95.BCD.B95.' +
      'BBF.BA9.BCD.BB1.BA9.BB0.BCD.3B'),
    (Script: 'taml'; Font: 'NotoSansTamil-Regular.ttf'; What: 'Tamil: split vowels, shri, ksha';
      Str: 'B95.BCA.20.B95.BCB.20.B95.BCC.20.BB8.BCD.BB0.BC0.20.B95.BCD.BB7'),
    (Script: 'thai'; Font: 'NotoSansThai-Regular.ttf'; What: 'Thai: UDHR article 1';
      Str: 'E21.E19.E38.E29.E22.E4C.E17.E31.E49.E07.E2B.E25.E32.E22.E40.E01.E34.E14.E21.E32.E21.E35.' +
      'E2D.E34.E2A.E23.E30.E41.E25.E30.E40.E2A.E21.E2D.E20.E32.E04.E01.E31.E19.E43.E19.E40.E01.' +
      'E35.E22.E23.E15.E34.E28.E31.E01.E14.E34.E4C.E41.E25.E30.E2A.E34.E17.E18.E34'),
    (Script: 'thai'; Font: 'NotoSansThai-Regular.ttf'; What: 'Thai: sara am after tone marks';
      Str: 'E19.E49.E33.20.E17.E33.20.E01.E48.E33'),
    (Script: 'lao'; Font: 'NotoSansLao-Regular.ttf'; What: 'Lao: am, tone marks';
      Str: 'E81.EB3.20.E81.EC9.EB3.20.EAA.EB0.E9A.EB2.E8D.E94.EB5'),
    (Script: 'khmr'; Font: 'NotoSansKhmer-Regular.ttf'; What: 'Khmer: UDHR article 1';
      Str: '1798.1793.17BB.179F.17D2.179F.1791.17B6.17C6.1784.17A2.179F.17CB.20.1780.17BE.178F.1798.' +
      '1780.1798.17B6.1793.179F.17C1.179A.17B8.1797.17B6.1796.20.1793.17B7.1784.179F.1798.1797.' +
      '17B6.1796.20.1780.17D2.1793.17BB.1784.1795.17D2.1793.17C2.1780.179F.17C1.1785.1780.17D2.' +
      '178A.17B8.1790.17D2.179B.17C3.1790.17D2.1793.17BC.179A'),
    (Script: 'khmr'; Font: 'NotoSansKhmer-Regular.ttf'; What: 'Khmer: coeng ro, pre-base vowels';
      Str: '1780.17D2.179A.17BB.1798.20.179F.17D2.179A.17B8.20.1781.17D2.1798.17C2.179A'),
    (Script: 'mymr'; Font: 'NotoSansMyanmar-Regular.ttf'; What: 'Myanmar: UDHR article 1';
      Str: '101C.1030.1010.102D.102F.1004.103A.1038.101E.100A.103A.20.1010.1030.100A.102E.20.101C.' +
      '103D.1010.103A.101C.1015.103A.101E.1031.102C.20.1002.102F.100F.103A.101E.102D.1000.1039.' +
      '1001.102C.1016.103C.1004.1037.103A.20.101C.100A.103A.1038.1000.1031.102C.1004.103A.1038.' +
      '104A'),
    (Script: 'mymr'; Font: 'NotoSansMyanmar-Regular.ttf'; What: 'Myanmar: kinzi, medial ra';
      Str: '101E.1004.103A.1039.1001.103B.102D.102F.1004.103A.1038.20.1019.103C.1014.103A.1019.102C.' +
      '20.1000.103C.1031.102C.103A'),
    (Script: 'arab'; Font: 'NotoNaskhArabic-Regular.ttf'; What: 'Arabic (Naskh): UDHR article 1';
      Str: '64A.648.644.62F.20.62C.645.64A.639.20.627.644.646.627.633.20.623.62D.631.627.631.64B.627.' +
      '20.645.62A.633.627.648.64A.646.20.641.64A.20.627.644.643.631.627.645.629.20.648.627.644.' +
      '62D.642.648.642.2E'),
    (Script: 'arab'; Font: 'NotoNaskhArabic-Regular.ttf'; What: 'Arabic (Naskh): basmala, lam-alef';
      Str: '628.650.633.652.645.650.20.627.644.644.64E.651.647.650.20.627.644.631.64E.651.62D.652.645.' +
      '64E.670.646.650.20.627.644.631.64E.651.62D.650.64A.645.650.20.644.627.20.625.644.647.20.' +
      '625.644.627.20.627.644.644.647'),
    (Script: 'arab'; Font: 'NotoNaskhArabic-Regular.ttf'; What: 'Arabic (Naskh): ZWNJ, ZWJ, tatweel';
      Str: '643.62A.200C.628.20.628.200D.20.628.640.640.640.628'),
    (Script: 'arab'; Font: 'NotoSansArabic-Regular.ttf'; What: 'Arabic (Noto Sans): Persian UDHR';
      Str: '647.645.647.20.627.641.631.627.62F.20.628.634.631.20.622.632.627.62F.20.628.647.20.62F.' +
      '646.6CC.627.20.645.6CC.200C.622.6CC.646.62F.20.648.20.627.632.20.644.62D.627.638.20.62D.' +
      '6CC.62B.6CC.62A.20.648.20.62D.642.648.642.20.628.627.20.647.645.20.628.631.627.628.631.' +
      '646.62F.2E'),
    (Script: 'arab'; Font: '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'; What: 'Arabic (DejaVu Sans): joining forms';
      Str: '64A.648.644.62F.20.62C.645.64A.639.20.627.644.646.627.633.20.623.62D.631.627.631.64B.627'),
    (Script: 'arab'; Font: '/usr/share/fonts/truetype/freefont/FreeSerif.ttf'; What: 'Arabic (FreeSerif): joining forms';
      Str: '64A.648.644.62F.20.62C.645.64A.639.20.627.644.646.627.633.20.623.62D.631.627.631.64B.627.' +
      '20.645.62A.633.627.648.64A.646'),
    (Script: 'deva'; Font: '/usr/share/fonts/truetype/freefont/FreeSans.ttf'; What: 'Devanagari (FreeSans): UDHR';
      Str: '938.92D.940.20.92E.928.941.937.94D.92F.94B.902.20.915.94B.20.917.94C.930.935.20.914.930.' +
      '20.905.927.93F.915.93E.930.94B.902.20.915.947.20.92E.93E.92E.932.947.20.92E.947.902'),
    (Script: 'deva'; Font: '/usr/share/fonts/truetype/freefont/FreeSerif.ttf'; What: 'Devanagari (FreeSerif): conjuncts';
      Str: '915.94D.937.924.94D.930.93F.92F.20.936.94D.930.943.902.917.93E.930.20.926.94D.935.93E.930.' +
      '93E.20.92A.94D.930.93E.930.94D.925.928.93E'),
    (Script: 'beng'; Font: '/usr/share/fonts/truetype/freefont/FreeSerif.ttf'; What: 'Bengali (FreeSerif): UDHR';
      Str: '9B8.9AE.9B8.9CD.9A4.20.9AE.9BE.9A8.9C1.9B7.20.9B8.9CD.9AC.9BE.9A7.9C0.9A8.9AD.9BE.9AC.9C7.' +
      '20.9B8.9AE.9BE.9A8.20.9AE.9B0.9CD.9AF.9BE.9A6.9BE'),
    (Script: 'taml'; Font: '/usr/share/fonts/truetype/freefont/FreeSerif.ttf'; What: 'Tamil (FreeSerif): UDHR';
      Str: 'BAE.BA9.BBF.BA4.BAA.BCD.20.BAA.BBF.BB1.BB5.BBF.BAF.BBF.BA9.BB0.BCD.20.B9A.B95.BB2.BB0.BC1.' +
      'BAE.BCD.20.B95.BCA.20.B95.BCB'),
    (Script: 'thai'; Font: '/usr/share/fonts/truetype/freefont/FreeSerif.ttf'; What: 'Thai (FreeSerif): UDHR';
      Str: 'E21.E19.E38.E29.E22.E4C.E17.E31.E49.E07.E2B.E25.E32.E22.E40.E01.E34.E14.E21.E32.E21.E35.' +
      'E2D.E34.E2A.E23.E30.20.E19.E49.E33'),
    (Script: 'thai'; Font: '/usr/share/fonts/opentype/tlwg/Loma.otf'; What: 'Thai (Loma, CFF): UDHR';
      Str: 'E21.E19.E38.E29.E22.E4C.E17.E31.E49.E07.E2B.E25.E32.E22.E40.E01.E34.E14.E21.E32.E21.E35.' +
      'E2D.E34.E2A.E23.E30.20.E19.E49.E33.20.E17.E33'),
    (Script: 'liga'; Font: 'SourceSans3-Regular.otf'; What: 'Latin (Source Sans 3, CFF): fi ffl ligatures';
      Str: '54.68.65.20.6F.66.66.69.63.65.20.61.66.66.6C.75.65.6E.74.20.66.69.72.65.66.6C.79.20.6F.66.' +
      '66.65.72.73.20.66.6C.61.77.6C.65.73.73.20.66.6A.6F.72.64.73'),
    (Script: 'liga'; Font: 'SourceSans3-Regular.otf'; What: 'Latin (Source Sans 3): ligatures off';
      Str: 'nl:54.68.65.20.6F.66.66.69.63.65.20.61.66.66.6C.75.65.6E.74.20.66.69.72.65.66.6C.79'),
    (Script: 'liga'; Font: 'SourceSerif4-Regular.otf'; What: 'Latin (Source Serif 4, CFF): ligatures';
      Str: '54.68.65.20.6F.66.66.69.63.65.20.61.66.66.6C.75.65.6E.74.20.66.69.72.65.66.6C.79.20.6F.66.' +
      '66.65.72.73'),
    (Script: 'liga'; Font: '/usr/share/fonts/opentype/urw-base35/NimbusSans-Regular.otf'; What: 'Latin (Nimbus Sans, CFF): fi fl';
      Str: '54.68.65.20.66.69.6E.65.20.66.6C.6F.77.65.72.20.6F.66.20.66.6C.75.66.66.79.20.66.69.65.6C.' +
      '64.73'),
    (Script: 'liga'; Font: '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'; What: 'Latin (DejaVu Sans): ligatures';
      Str: '54.68.65.20.6F.66.66.69.63.65.20.61.66.66.6C.75.65.6E.74.20.66.69.72.65.66.6C.79'),
    (Script: 'liga'; Font: '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'; What: 'Latin (DejaVu Sans): discretionary ligatures';
      Str: 'dl:54.68.65.20.6F.66.66.69.63.65.20.63.74.20.73.74'),
    (Script: 'liga'; Font: '/usr/share/fonts/opentype/inter/Inter-Regular.otf'; What: 'Latin (Inter, CFF): contextual alternates';
      Str: '48.65.6C.6C.6F.20.2D.3E.20.57.6F.72.6C.64.20.31.32.3A.33.30.20.78.2A.79'));


function FontPath(const F: string): string;
begin
  if (F <> '') and (F[1] = '/') then Result := F
  else if FontsDir <> '' then Result := FontsDir + F
  else Result := '';
end;

(* the case's flags (NewModel) and string without its prefixes *)
procedure CaseFlags(const Str: string; out Hex: string; out Flags: Integer);
begin
  Hex := Str;
  Flags := 0;
  while (Length(Hex) > 3) and (Hex[3] = ':') do
  begin
    if Copy(Hex, 1, 3) = 'nl:' then Flags := Flags or 2
    else if Copy(Hex, 1, 3) = 'dl:' then Flags := Flags or 4
    else if Copy(Hex, 1, 3) = 'nk:' then Flags := Flags or 1;
    Delete(Hex, 1, 3);
  end;
end;

function RunRefs(const Font, Dir: string; const Strs: array of string): Boolean;
var
  Args: array of string;
  K: Integer;
begin
  ForceDirectories(Dir);
  SetLength(Args, 6 + Length(Strs));
  Args[0] := '-I';
  Args[1] := TestsDir + 'TestText15_hbref.py';
  Args[2] := Font;
  Args[3] := IntToStr(Size);
  Args[4] := IntToStr(RefW);
  Args[5] := Dir;
  for K := 0 to High(Strs) do Args[6 + K] := Strs[K];
  Flush(Output);
  Result := ExecuteProcess(Python, Args) = 0;
end;

(* ====================================================================== *)
(* 1. CFF outlines                                                         *)
(* ====================================================================== *)

procedure TestCff;
const
  NF = 6;
  Fs: array[0..NF - 1] of string = ('SourceSans3-Regular.otf', 'SourceSerif4-Regular.otf',
    '/usr/share/fonts/opentype/inter/Inter-Regular.otf', '/usr/share/fonts/opentype/urw-base35/NimbusSans-Regular.otf',
    '/usr/share/fonts/opentype/urw-base35/P052-Roman.otf', '/usr/share/fonts/opentype/tlwg/Loma.otf');
var
  I: Integer;
  P, Dir: string;
  R: TOutlineRast;
  IoU: Double;
begin
  for I := 0 to NF - 1 do
  begin
    P := FontPath(Fs[I]);
    if (P = '') or not FileExists(P) then
    begin
      WriteLn('SKIP: ', Fs[I], ' not found');
      Continue;
    end;
    Dir := OutDir + 'cff' + IntToStr(I);
    if not RunRefs(P, Dir, ['nl:nk:48.61.6D.62.75.72.67.65.66.6F.6E.74.73.20.51.52.26.40.31.32.33']) then
    begin
      Check(False, 'FreeType reference for ' + P);
      Continue;
    end;
    R := TOutlineRast.Create;
    try
      Check(R.Load(P) and R.Outl.IsCff, 'CFF: ' + ExtractFileName(P) + ' outlines load');
      Compare(R, StrOf('48.61.6D.62.75.72.67.65.66.6F.6E.74.73.20.51.52.26.40.31.32.33'), 3, Dir + '/ref0.txt', IoU);
      WriteLn(Format('  %-28s IoU %.4f (against FreeType, hinted)', [ExtractFileName(P), IoU]));
      Check(IoU > 0.85, 'CFF: ' + ExtractFileName(P) + ' text drawn by glyph near FreeType''s drawing');
    finally
      R.Free;
    end;
  end;
end;

(* ====================================================================== *)
(* 2. shaped text against HarfBuzz                                         *)
(* ====================================================================== *)

type
  TScriptSum = record
    Script: string;
    Cases, PosOk: Integer;
    IoU, IoU0: Double;
    Words, WordsOk: Integer;
  end;

var
  Sums: array[0..15] of TScriptSum;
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
  P, Dir, Hex: string;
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
    if not RunRefs(P, Dir, [Cases[K].Str]) then
    begin
      Check(False, 'HarfBuzz references (TestText15_hbref.py) for ' + Cases[K].What);
      Continue;
    end;
    CaseFlags(Cases[K].Str, Hex, Flags);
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
end;

(* ====================================================================== *)
(* 3. words by TxsShape against HarfBuzz                                   *)
(* ====================================================================== *)

procedure TestWords;
var
  K, I, J, N, Flags, Si, Upem, Fl, Mism: Integer;
  P, Dir, Hex, W, Scr: string;
  Words: array of string;
  L, Parts, Hb: TStringList;
  Fnt, Gs, Gd: TBytes;
  Ot: TOtKern;
  G: TOtGsub;
  Codes: TOtCardArray;
  Gl: TTxsGlyphArray;
  Ok, Rtl: Boolean;
  Line: string;
begin
  L := TStringList.Create;
  Parts := TStringList.Create;
  Hb := TStringList.Create;
  try
    L.Delimiter := '.';
    L.StrictDelimiter := True;
    Parts.Delimiter := ' ';
    for K := 0 to NCases - 1 do
    begin
      P := FontPath(Cases[K].Font);
      if (P = '') or not FileExists(P) then Continue;
      CaseFlags(Cases[K].Str, Hex, Flags);
      (* the words *)
      SetLength(Words, 0);
      W := '';
      L.DelimitedText := Hex;
      for I := 0 to L.Count - 1 do
        if L[I] = '20' then
        begin
          if W <> '' then
          begin
            SetLength(Words, Length(Words) + 1);
            Words[High(Words)] := W;
          end;
          W := '';
        end
        else if W = '' then W := L[I]
        else W := W + '.' + L[I];
      if W <> '' then
      begin
        SetLength(Words, Length(Words) + 1);
        Words[High(Words)] := W;
      end;
      for I := 0 to High(Words) do
        if (Flags and 2) <> 0 then Words[I] := 'nl:' + Words[I]
        else if (Flags and 4) <> 0 then Words[I] := 'dl:' + Words[I];
      Dir := OutDir + 'words' + IntToStr(K);
      if not RunRefs(P, Dir, Words) then
      begin
        Check(False, 'HarfBuzz references for the words of ' + Cases[K].What);
        Continue;
      end;
      Fnt := ReadBytes(P);
      Ot := TOtKern.Create;
      G := TOtGsub.Create;
      try
        Ot.LoadFont(Fnt);
        Ot.Features := OtAllGposFeatures;
        SfntTable(Fnt, 'GSUB', 0, Gs);
        SfntTable(Fnt, 'GDEF', 0, Gd);
        G.Load(Gs, Gd);
        Mism := 0;
        Si := SumOf(Cases[K].Script);
        for I := 0 to High(Words) do
        begin
          W := Words[I];
          CaseFlags(W, Hex, Flags);
          L.DelimitedText := Hex;
          SetLength(Codes, L.Count);
          Scr := 'DFLT';
          for J := 0 to L.Count - 1 do
          begin
            Codes[J] := StrToInt('$' + L[J]);
            if (Scr = 'DFLT') and (OtScriptOf(Codes[J]) <> 'DFLT') then Scr := OtScriptOf(Codes[J]);
          end;
          Fl := TxsKern;
          if (Flags and 2) = 0 then Fl := Fl or TxsLiga;
          if (Flags and 4) <> 0 then Fl := Fl or TxsDLig;
          Ok := TxsShape(G, Ot, Codes, 0, 0, Scr, '', Fl, Gl);
          Hb.LoadFromFile(Dir + '/pos' + IntToStr(I) + '.txt');
          Upem := StrToInt(Trim(Hb[0]));
          Rtl := Scr = 'arab';
          N := Hb.Count - 1;
          Ok := Ok and (N = Length(Gl)) and (Upem = Ot.UnitsPerEm);
          if Ok then
            for J := 0 to N - 1 do
            begin
              if Rtl then Parts.DelimitedText := Hb[N - J] else Parts.DelimitedText := Hb[1 + J];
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
            WriteLn('    word ', W, ': ours', Line);
            Line := '';
            for J := 1 to Hb.Count - 1 do Line := Line + ' [' + Hb[J] + ']';
            WriteLn('      HarfBuzz', Line);
          end;
        end;
        Check(Mism = 0, Format('%s: each of %d words HarfBuzz''s glyphs, advances and placements (%d differ)',
          [Cases[K].What, Length(Words), Mism]));
      finally
        G.Free;
        Ot.Free;
      end;
    end;
  finally
    L.Free;
    Parts.Free;
    Hb.Free;
  end;
end;

(* ====================================================================== *)
(* 4. tables and settings                                                  *)
(* ====================================================================== *)

procedure TestTables;
var
  C, Ps: Integer;
begin
  Check((TxsJoiningType($0628) = 2) and (TxsJoiningType($0627) = 1) and (TxsJoiningType($0621) = 0) and
    (TxsJoiningType($0640) = 3) and (TxsJoiningType($064E) = 5) and (TxsJoiningType($200D) = 3) and
    (TxsJoiningType($200C) = 0) and (TxsJoiningType($0710) = 1) and (TxsJoiningType($A872) = 4) and
    (TxsJoiningType($0041) = 0), 'joining types (ArabicShaping.txt): beh D, alef R, hamza U, tatweel C, fatha T, ZWJ C, ZWNJ U, alaph R, Phags-pa L');
  Check((TxsShaperOf('arab') = TxsArabic) and (TxsShaperOf('deva') = TxsIndic) and (TxsShaperOf('taml') = TxsIndic) and
    (TxsShaperOf('khmr') = TxsKhmer) and (TxsShaperOf('mymr') = TxsMyanmar) and (TxsShaperOf('thai') = TxsThai) and
    (TxsShaperOf('lao ') = TxsThai) and (TxsShaperOf('latn') = TxsDefault), 'the shaper of each script');
  Check(TxsIndicInfo($0915, C, Ps) and (C = TxsIcC) and TxsIndicInfo($093F, C, Ps) and (C = TxsIcM) and (Ps = 1) and
    TxsIndicInfo($094D, C, Ps) and (C = TxsIcH) and TxsIndicInfo($0930, C, Ps) and (C = TxsIcRa) and
    TxsIndicInfo($17D2, C, Ps) and TxsIndicInfo($103A, C, Ps) and not TxsIndicInfo($0041, C, Ps),
    'Indic categories (IndicSyllabicCategory.txt / IndicPositionalCategory.txt): ka, the i matra on the left, virama, ra');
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
  Check(S.Ligatures and not S.DLigatures, 'ligatures on, discretionary ligatures off by default (as Photoshop)');
  S.Size := 20;
  M := NewPointTextModel(StrOf('66.69.20.6F.66.66.69.63.65'), S, 0, 0);
  M2 := TTxModel.Create;
  try
    S := M.Runs[0].Style;
    S.Ligatures := False;
    S.DLigatures := True;
    M.SetStyle(0, 2, S, [sfLigatures]);
    Check((M.Runs[0].Style.Ligatures = False) and M.Runs[0].Style.DLigatures and M.Runs[1].Style.Ligatures,
      'ligatures: set on a range');
    Check(M2.FromText(M.ToText) and M2.SameAs(M) and not M2.Runs[0].Style.Ligatures and M2.Runs[0].Style.DLigatures and
      M2.Runs[1].Style.Ligatures and not M2.Runs[1].Style.DLigatures, 'ligatures: model text round trip');
    Ty.Ok := False;
    B := PsdBuildTySh(Ty, M);
    Ty := PsdParseTySh(B, 0, Length(B));
    Root := PsdTyShEngine(Ty);
    try
      SSD := nil;
      if Root <> nil then SSD := Root.Path('EngineDict/StyleRun/RunArray/0/StyleSheet/StyleSheetData');
      Check((SSD <> nil) and not SSD.BoolOf('Ligatures', True) and SSD.BoolOf('DLigatures', False),
        'ligatures: EngineData Ligatures false, DLigatures true');
    finally
      Root.Free;
    end;
    M2.Free;
    M2 := nil;
    Check(PsdTyShToModel(Ty, M2) and not M2.Runs[0].Style.Ligatures and M2.Runs[0].Style.DLigatures and
      M2.Runs[1].Style.Ligatures, 'ligatures: read back from the TySh');
    MP := TMacroParams.Create;
    try
      MP.SetInt('start', 3);
      MP.SetInt('length', 6);
      MP.SetBool('dligatures', True);
      TextApplySet(M, MP);
      Check(M.StyleAt(4).DLigatures and M.StyleAt(4).Ligatures and not M.StyleAt(0).Ligatures,
        'ligatures: the text style command sets discretionary ligatures and keeps ligatures');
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
  TestsDir := GetEnvironmentVariable('FMX_TESTS_DIR');
  if TestsDir = '' then TestsDir := ExtractFilePath(ParamStr(0));
  TestsDir := IncludeTrailingPathDelimiter(TestsDir);
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_text15/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  FontsDir := GetEnvironmentVariable('FMX_TEXT15_FONTS');
  if FontsDir <> '' then FontsDir := IncludeTrailingPathDelimiter(FontsDir);
  TestTables;
  TestSettings;
  if (Python = '') or
    (ExecuteProcess(Python, ['-I', '-c', 'import uharfbuzz; from PIL import features; import sys; sys.exit(0 if features.check("raqm") else 1)']) <> 0) then
    WriteLn('SKIP: against HarfBuzz and FreeType (python3 with uharfbuzz, Pillow and raqm needed)')
  else
  begin
    TestCff;
    TestShaped;
    TestWords;
    Report;
  end;
  WriteLn(Format('TestText15: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
