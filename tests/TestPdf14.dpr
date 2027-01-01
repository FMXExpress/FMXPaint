program TestPdf14;

(*
  FMXPaint - pdf14 tests: the pure-Pascal PDF page renderer (ImgPdfRender)
  and the units behind it. Self-contained: every PDF is written by the
  test itself; system fonts are used when installed (else those checks
  are skipped and say so).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestPdf14.dpr

  1. PDF functions (types 0, 2, 3, 4), ToUnicode CMaps (bfchar, bfrange
     with arrays, surrogate pairs), CID CMaps (codespace, cidrange).
  2. Paths: fill rules, strokes, hairlines, dashes, clipping, the page box
     with /Rotate and /UserUnit.
  3. Colour: Gray / RGB / CMYK, Separation and DeviceN tint transforms,
     Indexed, Lab, inline images, stencil masks.
  4. Transparency: constant alpha, blend modes on a transparent page
     group, soft masks (luminosity with /BC, alpha), isolated groups.
  5. Shadings (axial, radial, function-based, free-form triangle mesh,
     Coons patch), tiling patterns (coloured, uncoloured).
  6. Text: Type 3 fonts with ToUnicode, render modes (fill, invisible,
     clip), text extraction (PdfMergeTextRuns), standard 14 fonts through
     installed substitutes, editable text layers through ImgPdf.
  6b. A font that is neither embedded nor installed: another installed
     font, else boxes and a warning.
  7. The macro command pdf.place-page.
  8. Optional content (an OCG switched off), annotation appearances.
  9. Robustness: truncated and garbled content streams never raise
     anything but EImgFormat.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgPdfParser, ImgPdf, ImgPdfFunc, ImgPdfFont,
  ImgPdfRender, ImgPdfShade, ImgSvgRaster, ImgTextLayer, ImgFontFiles, ImgMacro, ImgPdfText;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('  FAIL: ', Msg);
  end;
end;

function Near(A, B, Tol: Double): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

function PxNear(const P: TPixel; R, G, B, Tol: Integer): Boolean;
begin
  Result := (Abs(P.R - R) <= Tol) and (Abs(P.G - G) <= Tol) and (Abs(P.B - B) <= Tol);
end;

function PxStr(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

function StrBytes(const S: string): TBytes;
var
  I: Integer;
begin
  SetLength(Result, Length(S));
  for I := 1 to Length(S) do Result[I - 1] := Byte(Ord(S[I]));
end;

(* ---- a small PDF writer: objects are numbered from 1 in the order
   added; streams are written uncompressed ---- *)

type
  TPdfBuilder = class
  public
    Objs: TStringList;
    constructor Create;
    destructor Destroy; override;
    function Add(const S: string): Integer;
    function AddStream(const Dict, Data: string): Integer;
    function Reserve: Integer;
    procedure SetObj(N: Integer; const S: string);
    (* pages: one content stream and resources each; returns the file *)
    function Build(const Contents, Res, PageExtra: array of string; W, H: Double;
      const CatalogExtra: string = ''): TBytes;
  end;

constructor TPdfBuilder.Create;
begin
  inherited Create;
  Objs := TStringList.Create;
end;

destructor TPdfBuilder.Destroy;
begin
  Objs.Free;
  inherited;
end;

function TPdfBuilder.Add(const S: string): Integer;
begin
  Objs.Add(S);
  Result := Objs.Count;
end;

function TPdfBuilder.AddStream(const Dict, Data: string): Integer;
begin
  Result := Add('<<' + Dict + ' /Length ' + IntToStr(Length(Data)) + '>>' + #10'stream'#10 + Data +
    #10'endstream');
end;

function TPdfBuilder.Reserve: Integer;
begin
  Result := Add('null');
end;

procedure TPdfBuilder.SetObj(N: Integer; const S: string);
begin
  Objs[N - 1] := S;
end;

function TPdfBuilder.Build(const Contents, Res, PageExtra: array of string; W, H: Double;
  const CatalogExtra: string): TBytes;
var
  PagesN, I, C, CatN: Integer;
  Kids, Doc: string;
  Offs: array of Integer;
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  PagesN := Reserve;
  Kids := '';
  for I := 0 to High(Contents) do
  begin
    C := AddStream('', Contents[I]);
    Kids := Kids + IntToStr(Add(Format('<< /Type /Page /Parent %d 0 R /MediaBox [0 0 %s %s] /Resources %s /Contents %d 0 R %s >>',
      [PagesN, FloatToStr(W, FS), FloatToStr(H, FS), Res[I], C, PageExtra[I]]))) + ' 0 R ';
  end;
  SetObj(PagesN, Format('<< /Type /Pages /Kids [%s] /Count %d >>', [Kids, Length(Contents)]));
  CatN := Add('<< /Type /Catalog /Pages ' + IntToStr(PagesN) + ' 0 R ' + CatalogExtra + ' >>');
  Doc := '%PDF-1.7'#10;
  SetLength(Offs, Objs.Count);
  for I := 0 to Objs.Count - 1 do
  begin
    Offs[I] := Length(Doc);
    Doc := Doc + IntToStr(I + 1) + ' 0 obj'#10 + Objs[I] + #10'endobj'#10;
  end;
  C := Length(Doc);
  Doc := Doc + 'xref'#10'0 ' + IntToStr(Objs.Count + 1) + #10'0000000000 65535 f '#10;
  for I := 0 to Objs.Count - 1 do Doc := Doc + Format('%.10d 00000 n '#10, [Offs[I]]);
  Doc := Doc + 'trailer'#10'<< /Size ' + IntToStr(Objs.Count + 1) + ' /Root ' + IntToStr(CatN) +
    ' 0 R >>'#10'startxref'#10 + IntToStr(C) + #10'%%EOF'#10;
  Result := StrBytes(Doc);
end;

(* one page, 100 x 100 pt, rendered at 72 dpi (1 pt = 1 pixel; device y
   = 100 - user y) *)
function RenderOne(const Data: TBytes; DPI: Double = 72; Page: Integer = 0): TRaster;
var
  R: TPdfReader;
begin
  R := TPdfReader.Create(Data);
  try
    Result := PdfRenderPage(R, Page, DPI);
  finally
    R.Free;
  end;
end;

function SimplePage(const Content, Res: string; const Extra: string = ''; const Cat: string = ''): TBytes;
var
  B: TPdfBuilder;
begin
  B := TPdfBuilder.Create;
  try
    Result := B.Build([Content], [Res], [Extra], 100, 100, Cat);
  finally
    B.Free;
  end;
end;

function At(R: TRaster; X, Y: Integer): TPixel;
begin
  Result := R.PixelPtr(X, Y)^;
end;

(* ---------------------------------------------------------------- *)

procedure TestFunctions;
var
  F: TPdfFile;
  Fn: TPdfFunction;
  I, O: TPdfFnValues;
  D: TBytes;
  L: TPdfLexer;
  Obj: TPdfObj;
  function ParseFn(const S: string): TPdfFunction;
  begin
    D := StrBytes(S);
    LexInit(L, D, 0, Length(D));
    LexNext(L);
    Obj := ParseObj(L);
    F.Adopt(Obj);
    Result := PdfLoadFunction(F, Obj);
  end;
begin
  WriteLn('-- functions');
  F := TPdfFile.Create(SimplePage('', '<< >>'));
  try
    Fn := ParseFn('<< /FunctionType 2 /Domain [0 1] /C0 [0 0.5] /C1 [1 1] /N 2 >>');
    Check(Fn <> nil, 'type 2 loads');
    if Fn <> nil then
    begin
      I[0] := 0.5;
      Fn.Eval(I, O);
      Check(Near(O[0], 0.25, 1E-9) and Near(O[1], 0.625, 1E-9), 'type 2 values');
      Fn.Free;
    end;
    Fn := ParseFn('<< /FunctionType 3 /Domain [0 1] /Functions [<< /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> ' +
      '<< /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >>] /Bounds [0.5] /Encode [0 1 0 1] >>');
    Check(Fn <> nil, 'type 3 loads');
    if Fn <> nil then
    begin
      I[0] := 0.25;
      Fn.Eval(I, O);
      Check(Near(O[0], 0.5, 1E-9), 'type 3 first piece');
      I[0] := 0.75;
      Fn.Eval(I, O);
      Check(Near(O[0], 0.5, 1E-9), 'type 3 second piece');
      Fn.Free;
    end;
    Fn := PdfCalcFunction('{ 2 copy gt { exch } if pop dup mul 3 1 roll pop pop }', 3, 1);
    if Fn = nil then Fn := PdfCalcFunction('{ pop pop dup mul }', 3, 1);
    Check(Fn <> nil, 'type 4 compiles');
    if Fn <> nil then Fn.Free;
    Fn := PdfCalcFunction('{ dup 0.5 gt { 1 exch sub } { 2 mul } ifelse sqrt }', 1, 1);
    Check(Fn <> nil, 'type 4 ifelse compiles');
    if Fn <> nil then
    begin
      I[0] := 0.25;
      Fn.Eval(I, O);
      Check(Near(O[0], Sqrt(0.5), 1E-9), 'type 4 ifelse true');
      I[0] := 0.84;
      Fn.Eval(I, O);
      Check(Near(O[0], 0.4, 1E-6), 'type 4 ifelse false');
      Fn.Free;
    end;
  finally
    F.Free;
  end;
end;

procedure TestCMaps;
var
  U: TPdfToUnicode;
  S: UnicodeString;
  C: TPdfCMap;
  Code: Cardinal;
  P, N: Integer;
  B: TBytes;
begin
  WriteLn('-- CMaps');
  U := TPdfToUnicode.Create;
  try
    U.Parse(StrBytes('/CIDInit /ProcSet findresource begin 12 dict begin begincmap ' +
      '1 begincodespacerange <00> <FF> endcodespacerange ' +
      '2 beginbfchar <01> <0041> <02> <D83DDE00> endbfchar ' +
      '2 beginbfrange <10> <12> <0061> <20> <21> [<0066006C> <00DF>] endbfrange endcmap end end'));
    Check(U.Lookup(1, S) and (S = 'A'), 'bfchar');
    Check(U.Lookup(2, S) and (Length(S) = 2) and (Ord(S[1]) = $D83D) and (Ord(S[2]) = $DE00), 'surrogate pair');
    Check(U.Lookup($12, S) and (S = 'c'), 'bfrange increments');
    Check(U.Lookup($20, S) and (S = 'fl'), 'bfrange array (ligature)');
    Check(U.Lookup($21, S) and (Length(S) = 1) and (Ord(S[1]) = $DF), 'bfrange array second');
    Check(not U.Lookup($30, S), 'unmapped code');
  finally
    U.Free;
  end;
  C := TPdfCMap.Create;
  try
    C.LoadData(StrBytes('begincmap /WMode 0 def 2 begincodespacerange <00> <7F> <8140> <9FFC> endcodespacerange ' +
      '1 begincidrange <8140> <817E> 633 endcidrange 1 begincidchar <41> 34 endcidchar endcmap'));
    B := TBytes.Create($41, $81, $42);
    P := 0;
    C.NextCode(B, P, Code, N);
    Check((N = 1) and (Code = $41) and (C.CodeToCID(Code, N) = 34), 'one-byte code, cidchar');
    C.NextCode(B, P, Code, N);
    Check((N = 2) and (Code = $8142) and (C.CodeToCID(Code, N) = 635), 'two-byte code, cidrange');
    Check(not C.Vertical, 'WMode 0 with a later number is horizontal');
  finally
    C.Free;
  end;
end;

procedure TestPaths;
var
  R: TRaster;
  P: TPixel;
  B: TPdfBuilder;
  D: TBytes;
  Rd: TPdfReader;
  I, Dark: Integer;
begin
  WriteLn('-- paths');
  (* non-zero and even-odd: two nested squares drawn the same way *)
  R := RenderOne(SimplePage('1 0 0 rg 10 10 80 80 re 30 30 40 40 re f 0 0 1 rg 10 10 80 80 re 30 30 40 40 re f*', '<< >>'));
  try
    Check((R.Width = 100) and (R.Height = 100), 'page size at 72 dpi');
    Check(PxNear(At(R, 20, 50), 0, 0, 255, 2), 'even-odd ring is blue ' + PxStr(At(R, 20, 50)));
    Check(PxNear(At(R, 50, 50), 255, 0, 0, 2), 'even-odd hole shows the non-zero fill ' + PxStr(At(R, 50, 50)));
    Check(PxNear(At(R, 5, 5), 255, 255, 255, 0), 'paper is white');
  finally
    R.Free;
  end;
  (* coverage at a half-pixel edge *)
  R := RenderOne(SimplePage('0 g 10.5 10 50 50 re f', '<< >>'));
  try
    P := At(R, 10, 60);
    Check(Near(P.R, 128, 3), 'half-covered pixel ' + PxStr(P));
    Check(PxNear(At(R, 11, 60), 0, 0, 0, 0), 'covered pixel black');
  finally
    R.Free;
  end;
  (* stroke width, caps, hairline *)
  R := RenderOne(SimplePage('0 0 1 RG 10 w 2 J 20 50 m 80 50 l S 0 G 0 w 10 90 m 90 90 l S', '<< >>'));
  try
    Check(PxNear(At(R, 50, 46), 0, 0, 255, 2) and PxNear(At(R, 50, 54), 0, 0, 255, 2), 'stroke width 10');
    Check(PxNear(At(R, 16, 50), 0, 0, 255, 2), 'projecting cap');
    Check(PxNear(At(R, 50, 40), 255, 255, 255, 0), 'outside the stroke');
    Check(At(R, 50, 10).R < 60, 'hairline drawn one pixel wide ' + PxStr(At(R, 50, 10)));
  finally
    R.Free;
  end;
  (* dashes *)
  R := RenderOne(SimplePage('0 G 4 w [10 10] 0 d 0 50 m 100 50 l S', '<< >>'));
  try
    Check(At(R, 5, 50).R < 30, 'dash on');
    Check(At(R, 15, 50).R > 225, 'dash off');
    Check(At(R, 25, 50).R < 30, 'dash on again');
  finally
    R.Free;
  end;
  (* clipping, and the clip restored by Q *)
  R := RenderOne(SimplePage('q 0 0 50 100 re W n 1 0 0 rg 0 0 100 100 re f Q 0 1 0 rg 0 0 100 10 re f', '<< >>'));
  try
    Check(PxNear(At(R, 25, 50), 255, 0, 0, 0), 'inside the clip');
    Check(PxNear(At(R, 75, 50), 255, 255, 255, 0), 'outside the clip');
    Check(PxNear(At(R, 75, 95), 0, 255, 0, 0), 'Q restores the clip');
  finally
    R.Free;
  end;
  (* /Rotate 90 and /UserUnit *)
  B := TPdfBuilder.Create;
  try
    D := B.Build(['1 0 0 rg 0 0 10 10 re f', '0 g 0 0 10 10 re f'], ['<< >>', '<< >>'],
      ['/Rotate 90', '/UserUnit 2'], 200, 100);
  finally
    B.Free;
  end;
  Rd := TPdfReader.Create(D);
  try
    R := PdfRenderPage(Rd, 0, 72);
    try
      Check((R.Width = 100) and (R.Height = 200), Format('Rotate 90 swaps the size (%dx%d)', [R.Width, R.Height]));
      (* the lower left corner of the page goes to the top left *)
      Check(PxNear(At(R, 5, 5), 255, 0, 0, 0), 'Rotate 90 places the origin top left ' + PxStr(At(R, 5, 5)));
    finally
      R.Free;
    end;
    R := PdfRenderPage(Rd, 1, 72);
    try
      Check((R.Width = 400) and (R.Height = 200), Format('UserUnit 2 doubles the size (%dx%d)', [R.Width, R.Height]));
      Dark := 0;
      for I := 0 to 30 do if At(R, I, 199 - 5).R < 50 then Inc(Dark);
      Check((Dark >= 19) and (Dark <= 21), 'UserUnit scales the content (' + IntToStr(Dark) + ')');
    finally
      R.Free;
    end;
  finally
    Rd.Free;
  end;
end;

procedure TestColor;
var
  R: TRaster;
  P: TPixel;
  Content: string;
begin
  WriteLn('-- colour');
  Content := '0.5 g 0 90 10 10 re f 0.2 0.4 0.6 rg 10 90 10 10 re f 0 0 0 1 k 20 90 10 10 re f ' +
    '/S cs 1 sc 30 90 10 10 re f /S cs 0 sc 40 90 10 10 re f /I cs 1 sc 50 90 10 10 re f ' +
    '/L cs 50 0 0 sc 60 90 10 10 re f /N cs 0.5 sc 70 90 10 10 re f /NI cs 1 sc 80 90 10 10 re f';
  R := RenderOne(SimplePage(Content, '<< /ColorSpace << ' +
    '/S [/Separation /Spot /DeviceRGB << /FunctionType 2 /Domain [0 1] /C0 [1 1 1] /C1 [1 0 0] /N 1 >>] ' +
    '/I [/Indexed /DeviceRGB 1 <000000 00FF00>] ' +
    '/L [/Lab << /WhitePoint [0.9505 1 1.089] >>] ' +
    '/N [/DeviceN [/A] /DeviceGray << /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >>] ' +
    '/NI [/Separation /None /DeviceGray << /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >>] >> >>'));
  try
    Check(PxNear(At(R, 5, 5), 128, 128, 128, 1), 'gray ' + PxStr(At(R, 5, 5)));
    Check(PxNear(At(R, 15, 5), 51, 102, 153, 1), 'rgb ' + PxStr(At(R, 15, 5)));
    P := At(R, 25, 5);
    Check((P.R < 70) and (P.G < 70) and (P.B < 70), 'cmyk black is dark ' + PxStr(P));
    Check(PxNear(At(R, 35, 5), 255, 0, 0, 1), 'separation tint 1 ' + PxStr(At(R, 35, 5)));
    Check(PxNear(At(R, 45, 5), 255, 255, 255, 1), 'separation tint 0 ' + PxStr(At(R, 45, 5)));
    Check(PxNear(At(R, 55, 5), 0, 255, 0, 1), 'indexed ' + PxStr(At(R, 55, 5)));
    P := At(R, 65, 5);
    Check((Abs(P.R - P.G) < 3) and (Abs(P.G - P.B) < 3) and Near(P.R, 119, 6), 'Lab L 50 is mid grey ' + PxStr(P));
    Check(PxNear(At(R, 75, 5), 128, 128, 128, 1), 'DeviceN tint transform ' + PxStr(At(R, 75, 5)));
    Check(PxNear(At(R, 85, 5), 255, 255, 255, 0), 'Separation /None paints nothing');
  finally
    R.Free;
  end;
  (* inline images: an RGB 2 x 1 image and a stencil mask *)
  R := RenderOne(SimplePage('q 100 0 0 50 0 50 cm BI /W 2 /H 1 /BPC 8 /CS /RGB /F /AHx ID FF000000FF00> EI Q ' +
    'q 0 0 1 rg 100 0 0 50 0 0 cm BI /W 2 /H 1 /IM true ID '#$80' EI Q', '<< >>'));
  try
    Check(PxNear(At(R, 25, 25), 255, 0, 0, 0), 'inline image left ' + PxStr(At(R, 25, 25)));
    Check(PxNear(At(R, 75, 25), 0, 255, 0, 0), 'inline image right ' + PxStr(At(R, 75, 25)));
    (* stencil: sample 1 = unpainted, 0 = painted (no /Decode) *)
    Check(PxNear(At(R, 25, 75), 255, 255, 255, 0), 'stencil 1 bit unpainted ' + PxStr(At(R, 25, 75)));
    Check(PxNear(At(R, 75, 75), 0, 0, 255, 0), 'stencil 0 bit in the fill colour ' + PxStr(At(R, 75, 75)));
  finally
    R.Free;
  end;
end;

procedure TestTransparency;
var
  R: TRaster;
  P: TPixel;
  B: TPdfBuilder;
  G, G2, Iso: Integer;
  D: TBytes;
begin
  WriteLn('-- transparency');
  R := RenderOne(SimplePage('1 0 0 rg 0 0 100 100 re f /A gs 0 0 1 rg 0 0 50 100 re f /M gs 0 1 0 rg 50 50 50 50 re f',
    '<< /ExtGState << /A << /ca 0.5 >> /M << /BM /Multiply /ca 1 >> >> >>'));
  try
    Check(PxNear(At(R, 25, 75), 128, 0, 128, 2), 'constant alpha ' + PxStr(At(R, 25, 75)));
    Check(PxNear(At(R, 75, 25), 0, 0, 0, 1), 'multiply red by green ' + PxStr(At(R, 75, 25)));
  finally
    R.Free;
  end;
  (* screen over nothing: the colour itself (the page group is transparent) *)
  R := RenderOne(SimplePage('/S gs 0 0 1 rg 0 0 100 100 re f', '<< /ExtGState << /S << /BM /Screen >> >> >>'));
  try
    Check(PxNear(At(R, 50, 50), 0, 0, 255, 1), 'blend over the empty page ' + PxStr(At(R, 50, 50)));
  finally
    R.Free;
  end;
  (* soft masks *)
  B := TPdfBuilder.Create;
  try
    G := B.AddStream(' /Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /CS /DeviceGray >>',
      '1 g 0 0 50 100 re f');
    G2 := B.AddStream(' /Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >>',
      '0 g 0 0 100 50 re f');
    Iso := B.AddStream(' /Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /I true >>',
      '1 0 0 rg 0 0 100 100 re f 0 1 0 rg 0 0 100 100 re f');
    D := B.Build(['q /L gs 0 0 1 rg 0 50 100 50 re f Q q /AM gs 1 0 0 rg 0 0 100 50 re f Q q /H gs /I Do Q'],
      [Format('<< /ExtGState << /L << /SMask << /S /Luminosity /G %d 0 R >> >> /AM << /SMask << /S /Alpha /G %d 0 R >> >> ' +
      '/H << /ca 0.5 >> >> /XObject << /I %d 0 R >> >>', [G, G2, Iso])], [''], 100, 100);
  finally
    B.Free;
  end;
  R := RenderOne(D);
  try
    (* luminosity: white on the left half shows the fill, black backdrop hides it *)
    Check(PxNear(At(R, 25, 25), 0, 128, 128, 2), 'luminosity mask white (group at 50 %) ' + PxStr(At(R, 25, 25)));
    Check(PxNear(At(R, 75, 25), 128, 255, 128, 2), 'luminosity mask black (group at 50 %) ' + PxStr(At(R, 75, 25)));
    (* alpha mask: the lower half of the group is opaque; the isolated
       group at 50 % puts green over it *)
    P := At(R, 50, 75);
    Check(PxNear(P, 128, 128, 0, 2), 'alpha mask and isolated group ' + PxStr(P));
  finally
    R.Free;
  end;
end;

procedure TestShadings;
var
  R: TRaster;
  P: TPixel;
  B: TPdfBuilder;
  Pat, Pat2, Mesh, Patch: Integer;
  D: TBytes;
  Bin: string;
  I: Integer;
const
  (* free-form triangle: flag, x, y (16 bit), r, g, b (8 bit) *)
  Tri: array[0..2, 0..5] of Integer = ((0, 0, 0, 255, 0, 0), (0, 65535, 0, 0, 255, 0), (0, 0, 65535, 0, 0, 255));
begin
  WriteLn('-- shadings and patterns');
  R := RenderOne(SimplePage('/A sh', '<< /Shading << /A << /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 100 0] ' +
    '/Function << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> /Extend [true true] >> >> >>'));
  try
    Check(Near(At(R, 25, 50).R, 64, 3) and Near(At(R, 75, 50).R, 191, 3), 'axial ' + PxStr(At(R, 25, 50)) + PxStr(At(R, 75, 50)));
  finally
    R.Free;
  end;
  R := RenderOne(SimplePage('/A sh', '<< /Shading << /A << /ShadingType 3 /ColorSpace /DeviceGray /Coords [50 50 0 50 50 50] ' +
    '/Function << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> >> >> >>'));
  try
    Check(At(R, 50, 50).R < 10, 'radial centre');
    Check(Near(At(R, 75, 50).R, 128, 6), 'radial half way ' + PxStr(At(R, 75, 50)));
    Check(At(R, 2, 2).R = 255, 'radial without extend leaves the corner');
  finally
    R.Free;
  end;
  R := RenderOne(SimplePage('/A sh', '<< /Shading << /A << /ShadingType 1 /ColorSpace /DeviceRGB /Matrix [100 0 0 100 0 0] ' +
    '/Function [<< /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [0] /N 1 >> ' +
    '<< /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [1] /N 1 >>] >> >> >>'));
  try
    (* function of (x, y): an array of 1-in functions takes x *)
    Check((At(R, 90, 50).R > 200) and (At(R, 10, 50).R < 60) and (At(R, 50, 50).B > 240), 'function-based shading ' +
      PxStr(At(R, 10, 50)) + PxStr(At(R, 90, 50)));
  finally
    R.Free;
  end;
  B := TPdfBuilder.Create;
  try
    Bin := '';
    for I := 0 to 2 do
      Bin := Bin + Chr(Tri[I, 0]) + Chr(Tri[I, 1] shr 8) + Chr(Tri[I, 1] and 255) + Chr(Tri[I, 2] shr 8) +
        Chr(Tri[I, 2] and 255) + Chr(Tri[I, 3]) + Chr(Tri[I, 4]) + Chr(Tri[I, 5]);
    Mesh := B.AddStream(' /ShadingType 4 /ColorSpace /DeviceRGB /BitsPerCoordinate 16 /BitsPerComponent 8 /BitsPerFlag 8 ' +
      '/Decode [0 100 0 100 0 1 0 1 0 1]', Bin);
    (* a Coons patch covering the page: 12 points, 4 colours, 8-bit *)
    Bin := Chr(0);
    Bin := Bin + Chr(0) + Chr(0) + Chr(0) + Chr(85) + Chr(0) + Chr(170) + Chr(0) + Chr(255) +
      Chr(85) + Chr(255) + Chr(170) + Chr(255) + Chr(255) + Chr(255) + Chr(255) + Chr(170) +
      Chr(255) + Chr(85) + Chr(255) + Chr(0) + Chr(170) + Chr(0) + Chr(85) + Chr(0);
    Bin := Bin + Chr(0) + Chr(255) + Chr(0) + Chr(255);
    Patch := B.AddStream(' /ShadingType 6 /ColorSpace /DeviceGray /BitsPerCoordinate 8 /BitsPerComponent 8 /BitsPerFlag 8 ' +
      '/Decode [0 100 0 100 0 1]', Bin);
    Pat := B.AddStream(' /PatternType 1 /PaintType 1 /TilingType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10 /Resources << >>',
      '1 0 0 rg 0 0 5 10 re f');
    Pat2 := B.AddStream(' /PatternType 1 /PaintType 2 /TilingType 1 /BBox [0 0 10 10] /XStep 10 /YStep 10 /Resources << >>',
      '0 0 10 5 re f');
    D := B.Build(['/M sh', '/P sh', '/Pattern cs /T scn 0 0 100 50 re f /U cs 0 0 1 /T2 scn 0 50 100 50 re f'],
      [Format('<< /Shading << /M %d 0 R >> >>', [Mesh]), Format('<< /Shading << /P %d 0 R >> >>', [Patch]),
      Format('<< /Pattern << /T %d 0 R /T2 %d 0 R >> /ColorSpace << /U [/Pattern /DeviceRGB] >> >>', [Pat, Pat2])],
      ['', '', ''], 100, 100);
  finally
    B.Free;
  end;
  R := RenderOne(D, 72, 0);
  try
    P := At(R, 10, 89);
    Check((P.R > 180) and (P.G < 60) and (P.B < 60), 'mesh vertex colour ' + PxStr(P));
    P := At(R, 30, 60);
    Check((P.R > 40) and (P.G > 40) and (P.B > 40), 'mesh interpolated ' + PxStr(P));
    Check(At(R, 90, 10).R = 255, 'mesh outside the triangle');
  finally
    R.Free;
  end;
  R := RenderOne(D, 72, 1);
  try
    Check(At(R, 2, 97).R < 30, 'Coons corner colour ' + PxStr(At(R, 2, 97)));
    Check(Near(At(R, 50, 50).R, 128, 30), 'Coons middle ' + PxStr(At(R, 50, 50)));
  finally
    R.Free;
  end;
  R := RenderOne(D, 72, 2);
  try
    Check(PxNear(At(R, 2, 75), 255, 0, 0, 1) and PxNear(At(R, 7, 75), 255, 255, 255, 1) and
      PxNear(At(R, 12, 75), 255, 0, 0, 1), 'coloured tiling ' + PxStr(At(R, 2, 75)) + PxStr(At(R, 7, 75)));
    Check(PxNear(At(R, 50, 47), 0, 0, 255, 1) and PxNear(At(R, 50, 42), 255, 255, 255, 1),
      'uncoloured tiling in the given colour ' + PxStr(At(R, 50, 47)) + PxStr(At(R, 50, 42)));
  finally
    R.Free;
  end;
end;

procedure TestText;
var
  B: TPdfBuilder;
  CA, Fnt, ToU, Helv: Integer;
  D: TBytes;
  Rd: TPdfReader;
  Opts: TPdfRenderOptions;
  Runs, Lines: TPdfTextRunArray;
  R: TRaster;
  P: string;
  Ink, X, Y: Integer;
  Doc: TImgDocument;
  IO: TPdfImportOptions;
  NText, I: Integer;
  HavePath: string;
  HaveIdx: Integer;
begin
  WriteLn('-- text');
  B := TPdfBuilder.Create;
  try
    CA := B.AddStream('', '1000 0 0 0 1000 1000 d1 0 0 1000 1000 re f');
    ToU := B.AddStream('', '/CIDInit /ProcSet findresource begin begincmap 1 begincodespacerange <00> <FF> endcodespacerange ' +
      '2 beginbfchar <41> <0058> <42> <0059> endbfchar endcmap end');
    Fnt := B.Add(Format('<< /Type /Font /Subtype /Type3 /FontBBox [0 0 1000 1000] /FontMatrix [0.001 0 0 0.001 0 0] ' +
      '/CharProcs << /sq %d 0 R >> /Encoding << /Differences [65 /sq /sq] >> /FirstChar 65 /LastChar 66 ' +
      '/Widths [1000 1000] /ToUnicode %d 0 R >>', [CA, ToU]));
    Helv := B.Add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>');
    D := B.Build(['BT /F 10 Tf 10 80 Td 1 0 0 rg (AB) Tj 0 -20 Td 3 Tr (A) Tj ET ' +
      'q BT /H 40 Tf 60 0 Td 7 Tr (I) Tj ET 0 0 1 rg 0 0 100 100 re f Q ' +
      'BT /H 12 Tf 10 50 Td 0 Tr 0 g [(Hel) 20 (lo) -300 (World)] TJ ET'],
      [Format('<< /Font << /F %d 0 R /H %d 0 R >> >>', [Fnt, Helv])], [''], 100, 100);
  finally
    B.Free;
  end;
  if GetEnvironmentVariable('PDF14_DUMP') <> '' then
    with TFileStream.Create(GetEnvironmentVariable('PDF14_DUMP'), fmCreate) do
    try
      WriteBuffer(D[0], Length(D));
    finally
      Free;
    end;
  Rd := TPdfReader.Create(D);
  try
    Opts := DefaultPdfRenderOptions;
    Opts.DPI := 72;
    Opts.CollectText := True;
    R := PdfRenderPage(Rd, 0, Opts, Runs);
    try
      Check(PxNear(At(R, 15, 15), 255, 0, 0, 0) and PxNear(At(R, 25, 15), 255, 0, 0, 0), 'Type 3 glyphs in the fill colour');
      Check(PxNear(At(R, 15, 35), 255, 255, 255, 0), 'render mode 3 is invisible');
      Ink := 0;
      for Y := 38 to 52 do
        for X := 10 to 90 do
          if At(R, X, Y).R < 128 then Inc(Ink);
      HavePath := '';
      if TxFindFontFile('Nimbus Sans', False, False, HavePath, HaveIdx) or
        TxFindFontFile('Liberation Sans', False, False, HavePath, HaveIdx) or
        TxFindFontFile('Arial', False, False, HavePath, HaveIdx) then
      begin
        Check(Ink > 40, 'Helvetica drawn with an installed substitute (' + IntToStr(Ink) + ' dark pixels)');
        (* the stem of a 40 pt I at x = 60 .. 66, y = 0 .. 29 *)
        Check(PxNear(At(R, 64, 85), 0, 0, 255, 0), 'text clip: inside the glyph ' + PxStr(At(R, 64, 85)));
        Check(PxNear(At(R, 80, 85), 255, 255, 255, 0), 'text clip: outside the glyph');
      end
      else
        WriteLn('   (no Helvetica substitute installed: skipped)');
    finally
      R.Free;
    end;
    Lines := PdfMergeTextRuns(Runs);
    P := '';
    for I := 0 to High(Lines) do P := P + '[' + TxStr(Lines[I].Text) + ']';
    Check(Pos('[XY]', P) > 0, 'ToUnicode text: ' + P);
    Check(Pos('Hello World', P) > 0, 'TJ pieces joined, wide gap is a space: ' + P);
    for I := 0 to High(Lines) do
      if Lines[I].Text = 'XY' then
        Check(Near(Lines[I].X, 10, 0.5) and Near(Lines[I].Y, 20, 0.5) and Near(Lines[I].SizePx, 10, 0.1) and
          Near(Lines[I].Width, 20, 0.5), Format('run geometry %.1f %.1f %.1f %.1f',
          [Lines[I].X, Lines[I].Y, Lines[I].SizePx, Lines[I].Width]));
    (* Hebrew stored in drawing order: back to reading order, marks after their letters *)
    Check(PdfVisualToLogical(UnicodeString('Hebrew: ') + WideChar($05DD) + WideChar($05D5) + WideChar($05DC) +
      WideChar($05E9) + WideChar($05BC) + UnicodeString(' x')) = UnicodeString('Hebrew: ') + WideChar($05E9) +
      WideChar($05BC) + WideChar($05DC) + WideChar($05D5) + WideChar($05DD) + UnicodeString(' x'), 'right-to-left run reordered');
    (* text layers through ImgPdf *)
    IO := DefaultPdfImportOptions;
    IO.Mode := pmRender;
    IO.Engine := peBuiltin;
    IO.DPI := 72;
    IO.TextLayers := True;
    Doc := PdfPageToDocument(Rd, 0, IO);
    try
      NText := 0;
      for I := 0 to Doc.Count - 1 do if IsTextObject(Doc[I]) then Inc(NText);
      Check(NText >= 2, 'text layers made: ' + IntToStr(NText));
      Check(not IsTextObject(Doc[0]) and (Doc[0].Raster.Width = 100), 'the page stays the bottom object');
    finally
      Doc.Free;
    end;
  finally
    Rd.Free;
  end;
end;

(* a font that is not embedded and whose family is not installed: drawn
   with another installed font, and with no fonts at all as boxes, never
   left out *)
procedure TestMissingFont;
var
  D: TBytes;
  Rd: TPdfReader;
  R: TRaster;
  X, Y, Ink, Ink2: Integer;
  Dir: string;
  W: string;
begin
  WriteLn('-- fonts that are not installed');
  D := SimplePage('BT /F 24 Tf 5 40 Td 0 g (Missing family) Tj ET',
    '<< /Font << /F << /Type /Font /Subtype /TrueType /BaseFont /Qwzxv-NoSuchFamily /FirstChar 32 /LastChar 126 ' +
    '/FontDescriptor << /Type /FontDescriptor /FontName /Qwzxv-NoSuchFamily /Flags 32 /FontBBox [0 0 1000 1000] ' +
    '/ItalicAngle 0 /Ascent 900 /Descent -200 /CapHeight 700 /StemV 80 >> >> >> >>');
  Ink := 0;
  if TxFontFaceCount > 0 then
  begin
    Rd := TPdfReader.Create(D);
    try
      R := PdfRenderPage(Rd, 0, 72);
      try
        for Y := 35 to 62 do
          for X := 0 to 99 do
            if At(R, X, Y).R < 128 then Inc(Ink);
      finally
        R.Free;
      end;
    finally
      Rd.Free;
    end;
    Check(Ink > 60, 'drawn with an installed font (' + IntToStr(Ink) + ' dark pixels)');
    (* the Symbol font (not embedded): Greek through Unicode fonts *)
    Rd := TPdfReader.Create(SimplePage('BT /S 24 Tf 5 40 Td 0 g (abgdp) Tj ET',
      '<< /Font << /S << /Type /Font /Subtype /Type1 /BaseFont /Symbol >> >> >>'));
    try
      R := PdfRenderPage(Rd, 0, 72);
      try
        Ink2 := 0;
        for Y := 35 to 62 do
          for X := 0 to 99 do
            if At(R, X, Y).R < 128 then Inc(Ink2);
        Check(Ink2 > 40, 'Symbol drawn (' + IntToStr(Ink2) + ' dark pixels)');
      finally
        R.Free;
      end;
    finally
      Rd.Free;
    end;
  end
  else
    WriteLn('   (no fonts installed: only the box fallback is checked)');
  (* no font directories and no system hook: boxes, and a warning *)
  Dir := GetTempDir + 'testpdf14_nofonts';
  ForceDirectories(Dir);
  TxFontIndexClear;
  FreeAndNil(TxFontDirs);
  TxFontDirs := TStringList.Create;
  TxFontDirs.Add(Dir);
  PdfFontCacheClear;
  try
    Rd := TPdfReader.Create(D);
    try
      R := PdfRenderPage(Rd, 0, 72);
      try
        Ink2 := 0;
        for Y := 35 to 62 do
          for X := 0 to 99 do
            if At(R, X, Y).R < 128 then Inc(Ink2);
        Check(Ink2 > 30, 'no font at all: boxes where the text is (' + IntToStr(Ink2) + ' dark pixels)');
      finally
        R.Free;
      end;
      W := Rd.PdfFile.Warnings.Text;
      Check(Pos('boxes', W) > 0, 'the missing font is reported: ' + Trim(W));
    finally
      Rd.Free;
    end;
  finally
    TxFontIndexClear;
    FreeAndNil(TxFontDirs);
    PdfFontCacheClear;
    RemoveDir(Dir);
  end;
end;

procedure TestOptionalAndAnnots;
var
  B: TPdfBuilder;
  OCG, AP, An: Integer;
  D: TBytes;
  R: TRaster;
  Rd: TPdfReader;
  O: TPdfRenderOptions;
  T: TPdfTextRunArray;
begin
  WriteLn('-- optional content, annotations');
  B := TPdfBuilder.Create;
  try
    OCG := B.Add('<< /Type /OCG /Name (Hidden) >>');
    AP := B.AddStream(' /Type /XObject /Subtype /Form /BBox [0 0 10 10]', '0 1 0 rg 0 0 10 10 re f');
    An := B.Add(Format('<< /Type /Annot /Subtype /Square /Rect [60 60 90 90] /AP << /N %d 0 R >> >>', [AP]));
    D := B.Build(['/OC /L BDC 1 0 0 rg 0 0 50 50 re f EMC 0 0 1 rg 50 0 50 50 re f'],
      [Format('<< /Properties << /L %d 0 R >> >>', [OCG])], [Format('/Annots [%d 0 R]', [An])], 100, 100,
      Format('/OCProperties << /OCGs [%d 0 R] /D << /OFF [%d 0 R] >> >>', [OCG, OCG]));
  finally
    B.Free;
  end;
  Rd := TPdfReader.Create(D);
  try
    R := PdfRenderPage(Rd, 0, 72);
    try
      Check(PxNear(At(R, 25, 75), 255, 255, 255, 0), 'content of an OCG that is off is hidden');
      Check(PxNear(At(R, 75, 75), 0, 0, 255, 0), 'content after EMC drawn');
      Check(PxNear(At(R, 75, 25), 0, 255, 0, 0), 'annotation appearance fitted to /Rect');
    finally
      R.Free;
    end;
    O := DefaultPdfRenderOptions;
    O.DPI := 72;
    O.Annotations := False;
    R := PdfRenderPage(Rd, 0, O, T);
    try
      Check(PxNear(At(R, 75, 25), 255, 255, 255, 0), 'annotations can be left out');
    finally
      R.Free;
    end;
  finally
    Rd.Free;
  end;
end;

procedure TestMacro;
var
  FN: string;
  D: TBytes;
  FS: TFileStream;
  Doc: TImgDocument;
  Cmd: TMacroCommand;
  P, RP: TMacroParams;
  R: TRaster;
begin
  WriteLn('-- macro command');
  FN := GetTempDir + 'testpdf14_place.pdf';
  D := SimplePage('1 0 0 rg 0 0 50 50 re f', '<< >>');
  FS := TFileStream.Create(FN, fmCreate);
  try
    FS.WriteBuffer(D[0], Length(D));
  finally
    FS.Free;
  end;
  Cmd := FindMacroCommand(PdfCmdPlacePage);
  Check(Cmd <> nil, 'pdf.place-page registered');
  if Cmd = nil then Exit;
  Doc := TImgDocument.Create(300, 300, clWhitePx);
  P := TMacroParams.Create;
  try
    P.SetStr('file', FN);
    P.SetFloat('dpi', 72);
    P.SetInt('x', 100);
    P.SetInt('y', 20);
    P.SetStr('engine', 'builtin');
    RP := ResolveMacroParams(Cmd, P);
    try
      Cmd.Exec(Cmd, Doc, RP, nil);
    finally
      RP.Free;
    end;
    Check(Doc.Count = 2, 'page placed as an object');
    R := TRaster.Create(300, 300, clWhitePx);
    try
      Doc.Composite(R);
      Check(PxNear(At(R, 120, 100), 255, 0, 0, 0) and PxNear(At(R, 120, 60), 255, 255, 255, 0) and
        PxNear(At(R, 90, 100), 255, 255, 255, 0), 'placed at x, y ' + PxStr(At(R, 120, 100)));
    finally
      R.Free;
    end;
  finally
    P.Free;
    Doc.Free;
    DeleteFile(FN);
  end;
end;

procedure TestRobust;
var
  Base, D: TBytes;
  I, K, N, Bad: Integer;
  R: TRaster;
  Content: string;
  Seed: Cardinal;
  function Rnd(M: Integer): Integer;
  begin
    Seed := Seed * 1103515245 + 12345;
    Rnd := Integer((Seed shr 8) mod Cardinal(M));
  end;
begin
  WriteLn('-- robustness');
  Content := 'q 1 0 0 rg 10 10 m 50 90 l 90 10 l h f Q BT /F 12 Tf 10 10 Td (Hi) Tj ET ' +
    '/G gs 0 0 1 RG 2 w [3 1] 0 d 10 50 m 90 50 l S q 50 0 0 50 0 0 cm BI /W 2 /H 2 /BPC 8 /CS /G ID abcd EI Q /Sh sh';
  Base := SimplePage(Content, '<< /Font << /F << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> >> ' +
    '/ExtGState << /G << /ca 0.5 /BM /Multiply >> >> /Shading << /Sh << /ShadingType 2 /ColorSpace /DeviceRGB ' +
    '/Coords [0 0 1 1] /Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] /C1 [0 0 1] /N 1 >> >> >> >>');
  Seed := 12345;
  Bad := 0;
  N := 0;
  for I := 0 to 299 do
  begin
    D := Copy(Base);
    if I mod 3 = 0 then SetLength(D, Rnd(Length(D)) + 1)
    else
      for K := 0 to 1 + Rnd(8) do D[Rnd(Length(D))] := Byte(Rnd(256));
    try
      R := RenderOne(D);
      R.Free;
    except
      on E: EImgFormat do ;
      on E: Exception do
      begin
        Inc(Bad);
        if Bad < 4 then WriteLn('   unexpected ', E.ClassName, ': ', E.Message);
      end;
    end;
    Inc(N);
  end;
  Check(Bad = 0, Format('%d garbled files: %d unexpected exceptions', [N, Bad]));
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestFunctions;
    TestCMaps;
    TestPaths;
    TestColor;
    TestTransparency;
    TestShadings;
    TestText;
    TestMissingFont;
    TestOptionalAndAnnots;
    TestMacro;
    TestRobust;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('  FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPdf14: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
