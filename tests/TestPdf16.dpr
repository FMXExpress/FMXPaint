program TestPdf16;

(*
  FMXPaint - pdf16 tests: JBIG2 refinement inside Huffman-coded text
  regions and symbol dictionaries (ImgPdfJbig2); the overprint preview's
  colourant planes: transparency groups with their own colourants, more
  than eight spot colours, CMYK / DeviceN / Separation images feeding
  their colourants (ImgPdfRender); vertical text with embedded TrueType
  fonts and Identity-V (no 'vert' substitution, as the reference
  renderers).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestPdf16.dpr
  Run:
    TestPdf16 [workdir [fixture-script]]
  The fixture section runs TestPdf16_fixtures.py (found next to the
  program, in ../tests, in tests/ of the working directory or in
  $FMX_TESTS_DIR; it imports TestPdf15_fixtures.py and TestPdf15_jbig2.py
  from the same folder); it needs python3 and is skipped, saying so, when
  missing. The vertical text fixture also needs fontTools and the IPA
  Gothic font and is skipped without them.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgPdfParser, ImgPdf, ImgPdfRender, ImgPdfJbig2
  {$IFDEF FPC}, Process{$ENDIF};

var
  Passed, Failed: Integer;
  WorkDir, ScriptPath: string;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('  FAIL: ', Msg);
  end;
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
  Result := nil;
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

(* ---------------------------------------------------------------- helpers *)

function LoadFile(const FN: string): TBytes;
var
  F: TFileStream;
begin
  Result := nil;
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

(* a P4 PBM as rows of 0 (white) / 1 (black) bytes *)
function LoadPbm(const FN: string; out W, H: Integer): TBytes;
var
  D: TBytes;
  P, Field, X, Y, RB: Integer;
  Num: array[0..1] of Integer;
begin
  Result := nil;
  D := LoadFile(FN);
  W := 0; H := 0;
  if (Length(D) < 3) or (D[0] <> Ord('P')) or (D[1] <> Ord('4')) then Exit;
  P := 2;
  for Field := 0 to 1 do
  begin
    while (P < Length(D)) and (D[P] in [9, 10, 13, 32]) do Inc(P);
    Num[Field] := 0;
    while (P < Length(D)) and (D[P] in [48..57]) do
    begin
      Num[Field] := Num[Field] * 10 + D[P] - 48;
      Inc(P);
    end;
  end;
  Inc(P);
  W := Num[0]; H := Num[1];
  RB := (W + 7) div 8;
  if Length(D) < P + RB * H then raise Exception.Create('short PBM');
  SetLength(Result, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[Y * W + X] := (D[P + Y * RB + X shr 3] shr (7 - X and 7)) and 1;
end;

function ToolExists(const Name: string): Boolean;
var
  Path, Dir: string;
  I: Integer;
  L: TStringList;
begin
  Result := False;
  Path := GetEnvironmentVariable('PATH');
  L := TStringList.Create;
  try
    L.Delimiter := PathSep;
    L.StrictDelimiter := True;
    L.DelimitedText := Path;
    for I := 0 to L.Count - 1 do
    begin
      Dir := IncludeTrailingPathDelimiter(L[I]);
      if FileExists(Dir + Name) or FileExists(Dir + Name + '.exe') then
      begin
        Result := True;
        Exit;
      end;
    end;
  finally
    L.Free;
  end;
end;

function RunPython(const Script, Arg: string): Boolean;
{$IFDEF FPC}
var
  P: TProcess;
begin
  Result := False;
  P := TProcess.Create(nil);
  try
    P.Executable := 'python3';
    P.Parameters.Add(Script);
    P.Parameters.Add(Arg);
    P.Options := [poWaitOnExit];
    try
      P.Execute;
      Result := P.ExitStatus = 0;
    except
      Result := False;
    end;
  finally
    P.Free;
  end;
end;
{$ELSE}
begin
  Result := False;
end;
{$ENDIF}

function FindScript: string;
var
  Cands: array[0..5] of string;
  I: Integer;
  ExeDir: string;
begin
  ExeDir := ExtractFilePath(ParamStr(0));
  Cands[0] := ExeDir + 'TestPdf16_fixtures.py';
  Cands[1] := ExeDir + '..' + PathDelim + 'tests' + PathDelim + 'TestPdf16_fixtures.py';
  Cands[2] := ExeDir + 'tests' + PathDelim + 'TestPdf16_fixtures.py';
  Cands[3] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'tests' + PathDelim + 'TestPdf16_fixtures.py';
  Cands[4] := '';
  if GetEnvironmentVariable('FMX_TESTS_DIR') <> '' then
    Cands[4] := IncludeTrailingPathDelimiter(GetEnvironmentVariable('FMX_TESTS_DIR')) + 'TestPdf16_fixtures.py';
  Cands[5] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'TestPdf16_fixtures.py';
  Result := '';
  for I := 0 to High(Cands) do
    if (Cands[I] <> '') and FileExists(Cands[I]) then
    begin
      Result := Cands[I];
      Exit;
    end;
end;

function RenderFile(const FN: string; DPI: Double): TRaster;
var
  R: TPdfReader;
begin
  R := TPdfReader.Create(LoadFile(FN));
  try
    Result := PdfRenderPage(R, 0, DPI);
  finally
    R.Free;
  end;
end;

function Lum(const P: TPixel): Integer;
begin
  Result := (P.R * 299 + P.G * 587 + P.B * 114) div 1000;
end;

(* ---------------------------------------------------------------- inks *)

type
  TInkPage = record
    Ras: TRaster;
    Inks: TBytes;
    NCh: Integer;
    Names: TStringList;      (* C M Y K names and the spots *)
  end;

function RenderInks(const Data: TBytes): TInkPage;
var
  R: TPdfReader;
  O: TPdfRenderOptions;
begin
  Result.Names := TStringList.Create;
  R := TPdfReader.Create(Data);
  try
    O := DefaultPdfRenderOptions;
    O.DPI := 72;
    Result.Ras := PdfRenderPageInks(R, 0, O, Result.Inks, Result.NCh, Result.Names);
  finally
    R.Free;
  end;
  Result.Names.Insert(0, 'Black');
  Result.Names.Insert(0, 'Yellow');
  Result.Names.Insert(0, 'Magenta');
  Result.Names.Insert(0, 'Cyan');
end;

procedure FreeInks(var P: TInkPage);
begin
  P.Ras.Free;
  P.Ras := nil;
  P.Names.Free;
  P.Names := nil;
end;

(* the amount of a colourant (C, M, Y, K or a spot name) at a pixel; 0
   for a colourant the page does not have *)
function InkAt(const P: TInkPage; X, Y: Integer; const Name: string): Integer;
var
  Ch: Integer;
  N: string;
begin
  N := Name;
  if N = 'C' then N := 'Cyan'
  else if N = 'M' then N := 'Magenta'
  else if N = 'Y' then N := 'Yellow'
  else if N = 'K' then N := 'Black';
  Ch := P.Names.IndexOf(N);
  if (Ch < 0) or (Ch >= P.NCh) or (Length(P.Inks) < (Int64(Y) * P.Ras.Width + X + 1) * P.NCh) then
    Result := 0
  else
    Result := P.Inks[(Y * P.Ras.Width + X) * P.NCh + Ch];
end;

procedure CheckInk(const P: TInkPage; X, Y: Integer; const Name: string; Want: Integer; const Msg: string);
var
  V: Integer;
begin
  V := InkAt(P, X, Y, Name);
  Check(Abs(V - Want) <= 3, Format('%s: %s at %d,%d = %d, expected %d', [Msg, Name, X, Y, V, Want]));
end;

function SepSpace(const Name: string; C, M, Y, K: Double): string;
var
  FS: TFormatSettings;
begin
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  Result := Format('[/Separation /%s /DeviceCMYK << /FunctionType 2 /Domain [0 1] /C0 [0 0 0 0] ' +
    '/C1 [%.2f %.2f %.2f %.2f] /N 1 >>]', [Name, C, M, Y, K], FS);
end;

const
  OpGS = '/ExtGState << /OP << /OP true /op true /OPM 1 >> /H << /ca 0.5 /CA 0.5 >> >>';

procedure TestManySpots;
var
  P: TInkPage;
  I: Integer;
  Cs, Body: string;
begin
  WriteLn('-- more than eight spot colours');
  Cs := '';
  Body := '/OP gs ';
  for I := 0 to 19 do
  begin
    Cs := Cs + Format('/S%d %s ', [I, SepSpace('Ink' + IntToStr(I), 0.05 * (I mod 4), 0.1, 0.03 * (I mod 7), 0)]);
    Body := Body + Format('/S%d cs 1 scn %d 0 5 100 re f ', [I, I * 5]);
  end;
  (* a horizontal band of the first spot over all of them *)
  Body := Body + '/S0 cs 0.5 scn 0 40 100 20 re f';
  P := RenderInks(SimplePage(Body, '<< ' + OpGS + ' /ColorSpace << ' + Cs + ' >> >>'));
  try
    Check(P.NCh = 24, Format('20 spots: %d channels', [P.NCh]));
    for I := 1 to 19 do
    begin
      CheckInk(P, I * 5 + 2, 20, 'Ink' + IntToStr(I), 255, 'stripe');
      CheckInk(P, I * 5 + 2, 50, 'Ink' + IntToStr(I), 255, 'stripe under the band');
      CheckInk(P, I * 5 + 2, 50, 'Ink0', 128, 'band over a stripe');
    end;
    CheckInk(P, 2, 50, 'Ink0', 128, 'band over its own stripe');
    CheckInk(P, 2, 20, 'Ink0', 255, 'first stripe');
  finally
    FreeInks(P);
  end;
end;

procedure TestGroupInks;
var
  P: TInkPage;
  B: TPdfBuilder;
  G: Integer;
  Doc: TBytes;
begin
  WriteLn('-- transparency groups with their own colourants');
  (* a spot inside a non-isolated group at 50 %: it reaches the page's
     planes (it did not through the group's RGB result) *)
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >> ' +
      '/Resources << /ColorSpace << /Sp ' + SepSpace('Gold', 0, 0.3, 0.9, 0) + ' >> >>',
      '/Sp cs 1 scn 30 30 40 40 re f');
    Doc := B.Build(['1 0 0 0 k 0 0 100 100 re f q /H gs /G Do Q'],
      ['<< ' + OpGS + ' /XObject << /G ' + IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    CheckInk(P, 50, 50, 'Gold', 128, 'spot in a group at 50 %');
    CheckInk(P, 50, 50, 'C', 128, 'cyan under the group');
    CheckInk(P, 10, 10, 'C', 255, 'cyan outside the group');
    CheckInk(P, 10, 10, 'Gold', 0, 'no spot outside the group');
  finally
    FreeInks(P);
  end;
  (* an overprinting CMYK paint inside an isolated group with a soft mask
     and a pattern on the page: the mask and pattern draw without planes *)
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /I true >> ' +
      '/Resources << ' + OpGS + ' >>', '0 0 1 0 k 20 20 60 60 re f /OP gs 0 1 0 0 k 40 40 40 40 re f');
    Doc := B.Build(['0.5 0 0 0 k 0 0 100 100 re f /G Do'],
      ['<< /XObject << /G ' + IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    CheckInk(P, 30, 70, 'Y', 255, 'isolated group: its yellow');
    CheckInk(P, 30, 70, 'C', 0, 'isolated group replaces the cyan');
    CheckInk(P, 50, 50, 'Y', 255, 'overprint keeps the group''s yellow');
    CheckInk(P, 50, 50, 'M', 255, 'the magenta');
    CheckInk(P, 70, 30, 'C', 0, 'no backdrop cyan inside an isolated group');
    CheckInk(P, 10, 90, 'C', 128, 'cyan outside');
  finally
    FreeInks(P);
  end;
end;

procedure TestImageInks;
var
  P: TInkPage;
  B: TPdfBuilder;
  G, I: Integer;
  Doc: TBytes;
  Data: string;
begin
  WriteLn('-- images feed their colourants');
  (* 2 x 1 DeviceCMYK, 8 bits: (C 10 %, K 60 %) and (M 100 %, Y 20 %):
     the planes get the image's values, not ones derived from its RGB *)
  Data := Chr(26) + Chr(0) + Chr(0) + Chr(153) + Chr(0) + Chr(255) + Chr(51) + Chr(0);
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceCMYK /BitsPerComponent 8', Data);
    Doc := B.Build(['q 100 0 0 100 0 0 cm /Im Do Q'], ['<< /XObject << /Im ' + IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    CheckInk(P, 25, 50, 'C', 26, 'CMYK image');
    CheckInk(P, 25, 50, 'K', 153, 'CMYK image');
    CheckInk(P, 25, 50, 'M', 0, 'CMYK image');
    CheckInk(P, 75, 50, 'M', 255, 'CMYK image');
    CheckInk(P, 75, 50, 'Y', 51, 'CMYK image');
    CheckInk(P, 75, 50, 'K', 0, 'CMYK image');
  finally
    FreeInks(P);
  end;
  (* a 1-bit Separation image with a Decode array, overprinting cyan *)
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Image /Width 8 /Height 1 /BitsPerComponent 1 /Decode [1 0] ' +
      '/ColorSpace ' + SepSpace('Teal', 0.8, 0, 0.4, 0), Chr($0F));
    Doc := B.Build(['1 0 0 0 k 0 0 100 100 re f /OP gs q 80 0 0 80 10 10 cm /Im Do Q'],
      ['<< ' + OpGS + ' /XObject << /Im ' + IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    for I := 0 to 7 do
    begin
      if I < 4 then CheckInk(P, 15 + I * 10, 50, 'Teal', 255, 'separation image (decoded 1)')
      else CheckInk(P, 15 + I * 10, 50, 'Teal', 0, 'separation image (decoded 0)');
      CheckInk(P, 15 + I * 10, 50, 'C', 255, 'cyan kept under the overprinting image');
    end;
  finally
    FreeInks(P);
  end;
  (* a stencil mask paints the fill colour's colourants *)
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Image /Width 8 /Height 1 /ImageMask true /Decode [1 0]', Chr($F0));
    Doc := B.Build(['/OP gs /Sp cs 0.6 scn q 80 0 0 80 10 10 cm /Im Do Q'],
      ['<< ' + OpGS + ' /ColorSpace << /Sp ' + SepSpace('Rose', 0, 0.5, 0.1, 0) + ' >> /XObject << /Im ' +
       IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    CheckInk(P, 15, 50, 'Rose', 153, 'stencil mask paints the spot');
    CheckInk(P, 85, 50, 'Rose', 0, 'stencil mask hole');
  finally
    FreeInks(P);
  end;
end;

(* ---------------------------------------------- sweep fixes *)

procedure TestSweepFixes;
var
  R: TRaster;
  B: TPdfBuilder;
  G, I: Integer;
  Doc: TBytes;
  Bits: string;
begin
  WriteLn('-- fixes from the corpus sweep');
  (* a stencil mask filled with a shading pattern *)
  Bits := '';
  for I := 0 to 7 do Bits := Bits + Chr($00);
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Image /Width 8 /Height 8 /ImageMask true /BitsPerComponent 1', Bits);
    Doc := B.Build(['/Pattern cs /P scn q 80 0 0 80 10 10 cm /Im Do Q'],
      ['<< /XObject << /Im ' + IntToStr(G) + ' 0 R >> /Pattern << /P << /PatternType 2 /Shading << /ShadingType 2 ' +
       '/ColorSpace /DeviceRGB /Coords [0 0 100 0] /Function << /FunctionType 2 /Domain [0 1] /C0 [1 0 0] ' +
       '/C1 [0 0 1] /N 1 >> /Extend [true true] >> >> >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  R := RenderOne(Doc);
  try
    Check(PxNear(At(R, 15, 50), 215, 0, 40, 4), 'stencil with a shading pattern, left ' + PxStr(At(R, 15, 50)));
    Check(PxNear(At(R, 85, 50), 37, 0, 218, 4), 'stencil with a shading pattern, right ' + PxStr(At(R, 85, 50)));
    Check(PxNear(At(R, 5, 50), 255, 255, 255, 0), 'outside the stencil');
  finally
    R.Free;
  end;
  (* a shading pattern's shading /BBox clips it *)
  R := RenderOne(SimplePage('/Pattern cs /P scn 0 0 100 100 re f',
    '<< /Pattern << /P << /PatternType 2 /Shading << /ShadingType 2 /ColorSpace /DeviceRGB /Coords [0 0 100 0] ' +
    '/BBox [25 0 75 100] /Function << /FunctionType 2 /Domain [0 1] /C0 [0 1 0] /C1 [0 1 0] /N 1 >> ' +
    '/Extend [true true] >> >> >> >>'));
  try
    Check(PxNear(At(R, 50, 50), 0, 255, 0, 2), 'shading inside its BBox ' + PxStr(At(R, 50, 50)));
    Check(PxNear(At(R, 10, 50), 255, 255, 255, 0), 'shading clipped by its BBox ' + PxStr(At(R, 10, 50)));
  finally
    R.Free;
  end;
  (* a luminosity soft mask of a DeviceCMYK group without /BC: the
     backdrop is CMYK zero (white), so an empty mask shows everything *)
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency /CS /DeviceCMYK >>', 'q Q');
    Doc := B.Build(['/M gs 1 0 0 rg 10 10 80 80 re f'],
      ['<< /ExtGState << /M << /SMask << /S /Luminosity /G ' + IntToStr(G) + ' 0 R >> >> >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  R := RenderOne(Doc);
  try
    Check(PxNear(At(R, 50, 50), 255, 0, 0, 2), 'CMYK soft mask without BC ' + PxStr(At(R, 50, 50)));
  finally
    R.Free;
  end;
  (* Lab with a D50 white point: its white is white *)
  R := RenderOne(SimplePage('/L cs 100 0 0 sc 10 10 80 80 re f 0.5 g 0 0 5 5 re f',
    '<< /ColorSpace << /L [/Lab << /WhitePoint [0.9642 1 0.8249] /Range [-128 127 -128 127] >>] >> >>'));
  try
    Check(PxNear(At(R, 50, 50), 255, 255, 255, 1), 'Lab D50 white ' + PxStr(At(R, 50, 50)));
  finally
    R.Free;
  end;
end;

(* ---------------------------------------------------------------- fixtures *)

function PbmPacked(const FN: string; out W, H: Integer; out Off: Integer; out D: TBytes): Boolean;
var
  P, Field: Integer;
  Num: array[0..1] of Integer;
begin
  Result := False;
  D := LoadFile(FN);
  W := 0; H := 0; Off := 0;
  if (Length(D) < 3) or (D[0] <> Ord('P')) or (D[1] <> Ord('4')) then Exit;
  P := 2;
  for Field := 0 to 1 do
  begin
    while (P < Length(D)) and (D[P] in [9, 10, 13, 32]) do Inc(P);
    Num[Field] := 0;
    while (P < Length(D)) and (D[P] in [48..57]) do
    begin
      Num[Field] := Num[Field] * 10 + D[P] - 48;
      Inc(P);
    end;
  end;
  Inc(P);
  W := Num[0]; H := Num[1];
  Off := P;
  Result := Length(D) >= P + ((W + 7) div 8) * H;
end;

procedure TestFixtures;
var
  L, Parts, Kv: TStringList;
  I, J, K, X, Y, W, H, PW, PH, Off, Bad, NOk, NRun, Want: Integer;
  Dir, Name, Kind, S, XY: string;
  Got, Truth: TBytes;
  P: TInkPage;
  A, B: TRaster;
begin
  WriteLn('-- fixtures');
  Dir := WorkDir + 'fx16' + PathDelim;
  if not FileExists(Dir + 'manifest.txt') then
  begin
    if ScriptPath = '' then ScriptPath := FindScript;
    if (ScriptPath <> '') and ToolExists('python3') then
      RunPython(ScriptPath, Dir);
  end;
  if not FileExists(Dir + 'manifest.txt') then
  begin
    WriteLn('   (skipped: TestPdf16_fixtures.py or python3 not found)');
    Exit;
  end;
  L := TStringList.Create;
  Parts := TStringList.Create;
  Kv := TStringList.Create;
  NOk := 0;
  NRun := 0;
  try
    L.LoadFromFile(Dir + 'manifest.txt');
    Parts.Delimiter := ' ';
    Parts.StrictDelimiter := True;
    for I := 0 to L.Count - 1 do
    begin
      Parts.DelimitedText := L[I];
      if Parts.Count < 2 then Continue;
      Name := Parts[0];
      Kind := Parts[1];
      Inc(NRun);
      try
        if Kind = 'jbig2' then
        begin
          (* the decoder's packed rows against the PBM's *)
          Got := Jbig2DecodeFile(LoadFile(Dir + 'jbig2' + PathDelim + Name + '.jb2'), W, H);
          if not PbmPacked(Dir + 'jbig2' + PathDelim + Name + '.pbm', PW, PH, Off, Truth) then
          begin
            Check(False, Name + ': bad PBM');
            Continue;
          end;
          if (W <> PW) or (H <> PH) then
          begin
            Check(False, Format('%s: size %dx%d, expected %dx%d', [Name, W, H, PW, PH]));
            Continue;
          end;
          Bad := 0;
          for K := 0 to Min(Length(Got), Length(Truth) - Off) - 1 do
            if Got[K] <> Truth[Off + K] then Inc(Bad);
          Check(Bad = 0, Format('%s: %d bytes differ', [Name, Bad]));
          if Bad = 0 then Inc(NOk);
        end
        else if Kind = 'inks' then
        begin
          P := RenderInks(LoadFile(Dir + Name + '.pdf'));
          try
            Bad := 0;
            Kv.Delimiter := ',';
            Kv.StrictDelimiter := True;
            for J := 2 to Parts.Count - 1 do
            begin
              S := Parts[J];
              XY := Copy(S, 1, Pos('=', S) - 1);
              X := StrToInt(Copy(XY, 1, Pos(',', XY) - 1));
              Y := StrToInt(Copy(XY, Pos(',', XY) + 1, 9));
              Kv.DelimitedText := Copy(S, Pos('=', S) + 1, Length(S));
              for K := 0 to Kv.Count - 1 do
              begin
                Want := StrToInt(Copy(Kv[K], Pos(':', Kv[K]) + 1, 9));
                if Abs(InkAt(P, X, Y, Copy(Kv[K], 1, Pos(':', Kv[K]) - 1)) - Want) > 3 then
                begin
                  Inc(Bad);
                  WriteLn(Format('   %s: %s at %s = %d', [Name, Kv[K], XY,
                    InkAt(P, X, Y, Copy(Kv[K], 1, Pos(':', Kv[K]) - 1))]));
                end;
              end;
            end;
            Check(Bad = 0, Format('%s: %d colourant values differ', [Name, Bad]));
            if Bad = 0 then Inc(NOk);
          finally
            FreeInks(P);
          end;
        end
        else if Kind = 'vert' then
        begin
          (* <name>_h.pdf shows the horizontal glyphs' CIDs with Identity-V,
             <name>_v.pdf the vertical forms' CIDs: no renderer substitutes
             the embedded font's 'vert' forms, so the two differ *)
          A := RenderFile(Dir + Name + '_h.pdf', 72);
          B := RenderFile(Dir + Name + '_v.pdf', 72);
          try
            Bad := 0;
            for Y := 0 to Min(A.Height, B.Height) - 1 do
              for X := 0 to Min(A.Width, B.Width) - 1 do
                if Abs(Lum(At(A, X, Y)) - Lum(At(B, X, Y))) > 64 then Inc(Bad);
            Check(Bad > 50, Format('%s: Identity-V keeps the embedded font''s glyphs (%d pixels differ)', [Name, Bad]));
            if Bad > 50 then Inc(NOk);
          finally
            A.Free;
            B.Free;
          end;
        end
        else
          Dec(NRun);
      except
        on E: Exception do Check(False, Name + ': ' + E.ClassName + ': ' + E.Message);
      end;
    end;
  finally
    Kv.Free;
    Parts.Free;
    L.Free;
  end;
  WriteLn(Format('   %d of %d fixtures match', [NOk, NRun]));
end;

begin
  Passed := 0;
  Failed := 0;
  if ParamCount >= 1 then WorkDir := IncludeTrailingPathDelimiter(ParamStr(1))
  else WorkDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'pdf16test' + PathDelim;
  ForceDirectories(WorkDir);
  if ParamCount >= 2 then ScriptPath := ParamStr(2) else ScriptPath := '';
  try
    TestManySpots;
    TestGroupInks;
    TestImageInks;
    TestSweepFixes;
    TestFixtures;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('  FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPdf16: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
