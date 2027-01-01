program TestPdf17;

(*
  FMXPaint - pdf17 tests: the overprint preview's colourant planes with
  blend modes in colourant space (separable modes on complemented
  colourants, non-separable ones on the process colourants, Normal for
  spot colourants), shadings (types 1 - 7) and JPEG 2000 images painting
  their own colourants, the image colourant cache (ImgPdfRender,
  ImgPdfShade); the JPEG 2000 decoder (ImgPdfJpx) and JPXDecode images in
  pages (ImgPdf).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestPdf17.dpr
  Run:
    TestPdf17 [workdir [fixture-script]]
  The fixture section runs TestPdf17_fixtures.py (found next to the
  program, in ../tests, in tests/ of the working directory or in
  $FMX_TESTS_DIR; it imports TestPdf15_fixtures.py from the same folder);
  it needs python3 and is skipped, saying so, when missing. Its JPEG 2000
  fixtures need Pillow with OpenJPEG and are left out without it.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgPdfParser, ImgPdf, ImgPdfRender, ImgPdfJpx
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
  Cands[0] := ExeDir + 'TestPdf17_fixtures.py';
  Cands[1] := ExeDir + '..' + PathDelim + 'tests' + PathDelim + 'TestPdf17_fixtures.py';
  Cands[2] := ExeDir + 'tests' + PathDelim + 'TestPdf17_fixtures.py';
  Cands[3] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'tests' + PathDelim + 'TestPdf17_fixtures.py';
  Cands[4] := '';
  if GetEnvironmentVariable('FMX_TESTS_DIR') <> '' then
    Cands[4] := IncludeTrailingPathDelimiter(GetEnvironmentVariable('FMX_TESTS_DIR')) + 'TestPdf17_fixtures.py';
  Cands[5] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'TestPdf17_fixtures.py';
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
  OpGS = '/ExtGState << /OP << /OP true /op true >> /N << /OP false /op false >> ' +
    '/Mu << /BM /Multiply >> /Hu << /BM /Hue >> /Lu << /BM /Luminosity >> /Di << /BM /Difference >> ' +
    '/Sc << /BM /Screen /ca 0.5 >> >>';

function HexBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do Result[I] := StrToInt('$' + Copy(S, I * 2 + 1, 2));
end;

function Pct(V: Double): Integer;
begin
  Result := Floor(V * 255 + 0.5);
end;

(* ------------------------------------------------------ blend modes *)

procedure TestBlendInks;
var
  P: TInkPage;
  Body: string;
begin
  WriteLn('-- blend modes in colourant space');
  (* backdrop C .2 M .7 Y .4 K .3 and Gold .5 (overprinted); sources in
     five columns *)
  Body := '0.2 0.7 0.4 0.3 k 0 0 100 100 re f /OP gs /Gd cs 0.5 scn 0 0 100 100 re f /N gs ' +
    (* 1. Multiply, CMYK: 1 - (1 - b)(1 - s) on each colourant; Gold,
       a zero source colourant, keeps the backdrop's *)
    '/Mu gs 0.6 0.3 0.1 0.5 k 0 0 20 100 re f ' +
    (* 2. Multiply, the spot: 1 - (1 - .5)(1 - .8) = .9; process kept
       by the overprint *)
    '/OP gs /Mu gs /Gd cs 0.8 scn 20 0 20 100 re f /N gs ' +
    (* 3. Hue, CMYK: non-separable on CMY as 1 - RGB, K of the backdrop *)
    '/Hu gs 0.6 0.3 0.1 0.5 k 40 0 20 100 re f ' +
    (* 4. Luminosity: K of the source *)
    '/Lu gs 0.6 0.3 0.1 0.5 k 60 0 20 100 re f ' +
    (* 5. Difference on a spot paints it as Normal; Screen at 50 % *)
    '/OP gs /Di gs /Gd cs 0.8 scn 80 50 20 50 re f /N gs /OP gs /Sc gs /Gd cs 0.8 scn 80 0 20 50 re f';
  P := RenderInks(SimplePage(Body, '<< ' + OpGS + ' /ColorSpace << /Gd ' + SepSpace('Gold', 0, 0.3, 0.9, 0.1) +
    ' >> >>'));
  try
    CheckInk(P, 10, 50, 'C', Pct(1 - 0.8 * 0.4), 'Multiply cyan');
    CheckInk(P, 10, 50, 'M', Pct(1 - 0.3 * 0.7), 'Multiply magenta');
    CheckInk(P, 10, 50, 'K', Pct(1 - 0.7 * 0.5), 'Multiply black');
    CheckInk(P, 10, 50, 'Gold', Pct(0.5), 'Multiply: the zero spot of a CMYK colour leaves the backdrop''s');
    CheckInk(P, 30, 50, 'Gold', Pct(0.9), 'Multiply on a spot');
    CheckInk(P, 30, 50, 'C', Pct(0.2), 'overprinted cyan');
    CheckInk(P, 50, 50, 'K', Pct(0.3), 'Hue keeps the backdrop black');
    CheckInk(P, 70, 50, 'K', Pct(0.5), 'Luminosity takes the source black');
    CheckInk(P, 50, 50, 'Gold', 0, 'Hue paints spots as Normal (a CMYK colour: none)');
    CheckInk(P, 70, 50, 'Gold', 0, 'Luminosity paints spots as Normal');
    CheckInk(P, 90, 25, 'Gold', Pct(0.8), 'Difference paints a spot as Normal');
    (* Screen on complements: 1 - (1 - (1 - b)(1 - s))... = b s on the
       colourant; at 50 % half of it over half the backdrop *)
    CheckInk(P, 90, 75, 'Gold', Pct(0.5 * 0.5 + 0.5 * (0.5 * 0.8)), 'Screen at 50 % on a spot');
  finally
    FreeInks(P);
  end;
end;

(* ------------------------------------------------------ shadings *)

procedure TestShadingInks;
var
  P: TInkPage;
  B: TPdfBuilder;
  Sh: Integer;
  Doc: TBytes;
begin
  WriteLn('-- shadings paint their own colourants');
  (* an axial DeviceCMYK shading: the planes get the interpolated CMYK *)
  B := TPdfBuilder.Create;
  try
    Sh := B.Add('<< /ShadingType 2 /ColorSpace /DeviceCMYK /Coords [0 0 100 0] /Function << /FunctionType 2 ' +
      '/Domain [0 1] /C0 [0 1 0 0.2] /C1 [1 0 0.5 0] /N 1 >> >>');
    Doc := B.Build(['/Sh sh'], ['<< /Shading << /Sh ' + IntToStr(Sh) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    CheckInk(P, 10, 50, 'C', Pct(0.105), 'axial cyan');
    CheckInk(P, 10, 50, 'M', Pct(0.895), 'axial magenta');
    CheckInk(P, 90, 50, 'Y', Pct(0.4525), 'axial yellow');
    CheckInk(P, 90, 50, 'K', Pct(0.019), 'axial black');
  finally
    FreeInks(P);
  end;
  (* a radial Separation shading overprinting cyan: the spot only *)
  B := TPdfBuilder.Create;
  try
    Sh := B.Add('<< /ShadingType 3 /ColorSpace ' + SepSpace('Gold', 0, 0.3, 0.9, 0.1) +
      ' /Coords [50 50 0 50 50 50] /Function << /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >> >>');
    Doc := B.Build(['1 0 0 0 k 0 0 100 100 re f /OP gs /Sh sh'],
      ['<< ' + OpGS + ' /Shading << /Sh ' + IntToStr(Sh) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    CheckInk(P, 50, 50, 'Gold', 250, 'radial spot at the centre');
    CheckInk(P, 75, 50, 'Gold', 125, 'radial spot half way');
    CheckInk(P, 75, 50, 'C', 255, 'cyan kept under the spot shading');
    CheckInk(P, 2, 2, 'Gold', 0, 'outside the circle');
  finally
    FreeInks(P);
  end;
end;

(* ------------------------------------------------------ JPEG 2000 *)

const
  (* 16 x 8 RGB, two 8 x 8 tiles, RPCL, two resolutions (OpenJPEG 2.5,
     reversible): R = 16 x, G = 32 y, B = (7 x + 11 y) mod 256 *)
  J2kRgb =
    'FF4FFF51002F000000000010000000080000000000000000000000080000000800000000000000000003070101070101' +
    '070101FF52000C00020001000104040001FF5C00074040484850FF640025000143726561746564206279204F70656E4A' +
    '5045472076657273696F6E20322E352E34FF90000A0000000000570001FF93DF805811622C7D99F7062868FF7FDF8048' +
    '128163AC1E2950087FDF8088120A4AAE6DE77BA6ADDC43340D2A6425AFC1F38300221A13A1F50180037FEBC07C21C0F9' +
    '018022187F037FBFFF90000A0001000000540001FF93CFB4281CF30913D5A8F2F1FF7FDF8048128163AC1E2950087FCF' +
    'B43C120F33DC29B7808E9E63DB3C8D6C5FC1F38300221A13A1F50180037FEBC07C21C0F9018022187F037FBFFFD9';

procedure TestJpx;
var
  Img: TJpxImage;
  D, E: TBytes;
  X, Y, Bad, I, Raised: Integer;
  P: TInkPage;
  B: TPdfBuilder;
  G: Integer;
  Doc: TBytes;
  R: TRaster;
  S: string;
begin
  WriteLn('-- JPEG 2000 decoder');
  D := HexBytes(J2kRgb);
  Img := JpxDecode(D);
  try
    Check((Img.Width = 16) and (Img.Height = 8) and (Img.NComp = 3),
      Format('codestream: %d x %d x %d', [Img.Width, Img.Height, Img.NComp]));
    Bad := 0;
    if Length(Img.Data) >= 16 * 8 * 3 then
      for Y := 0 to 7 do
        for X := 0 to 15 do
          if (Img.Data[(Y * 16 + X) * 3] <> X * 16) or (Img.Data[(Y * 16 + X) * 3 + 1] <> Y * 32) or
            (Img.Data[(Y * 16 + X) * 3 + 2] <> (X * 7 + Y * 11) mod 256) then Inc(Bad);
    Check(Bad = 0, Format('lossless samples: %d differ', [Bad]));
  finally
    Img.Free;
  end;
  (* damaged data raises EJpx, never anything else *)
  Raised := 0;
  for I := 1 to 60 do
  begin
    E := Copy(D, 0, Length(D));
    if I mod 3 = 0 then SetLength(E, (Length(D) * I) div 61)
    else
    begin
      E[(I * 37) mod Length(E)] := (I * 91) and $FF;
      E[(I * 53 + 7) mod Length(E)] := (I * 29) and $FF;
    end;
    try
      Img := JpxDecode(E);
      Img.Free;
    except
      on Ex: EJpx do Inc(Raised);
      on Ex: Exception do Check(False, 'damaged data: ' + Ex.ClassName + ': ' + Ex.Message);
    end;
  end;
  Check(Raised > 0, 'damaged data is reported');
  (* in a page: a JPXDecode image with no /ColorSpace (RGB from the data) *)
  S := '';
  for I := 0 to High(D) do S := S + Chr(D[I]);
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Image /Width 16 /Height 8 /BitsPerComponent 8 /Filter /JPXDecode', S);
    Doc := B.Build(['q 80 0 0 40 10 30 cm /Im Do Q'], ['<< /XObject << /Im ' + IntToStr(G) + ' 0 R >> >>'],
      [''], 100, 100);
  finally
    B.Free;
  end;
  R := RenderOne(Doc);
  try
    (* sample (5, 3) covers x 35..40, y 45..50 *)
    Check(PxNear(At(R, 37, 47), 80, 96, 68, 2), 'JPX image in a page: ' + PxStr(At(R, 37, 47)));
    Check(PxNear(At(R, 5, 5), 255, 255, 255, 0), 'outside the image: ' + PxStr(At(R, 5, 5)));
  finally
    R.Free;
  end;
  (* overprint preview: an RGB JPX image still paints its RGB-derived
     process colourants, and the page's own data are unaffected *)
  P := RenderInks(Doc);
  try
    Check(InkAt(P, 37, 47, 'K') + InkAt(P, 37, 47, 'C') > 0, 'RGB JPX image paints process colourants');
  finally
    FreeInks(P);
  end;
end;

(* ------------------------------------------------------ the image cache *)

procedure TestImageCache;
var
  P: TInkPage;
  B: TPdfBuilder;
  G: Integer;
  Doc: TBytes;
  Data, Body: string;
  I: Integer;
begin
  WriteLn('-- image colourants cached');
  (* one CMYK image drawn six times, one inline image twice: every
     placement paints the same colourants *)
  Data := Chr(26) + Chr(0) + Chr(0) + Chr(153) + Chr(0) + Chr(255) + Chr(51) + Chr(0);
  Body := '';
  for I := 0 to 5 do Body := Body + Format('q 16 0 0 20 %d 60 cm /Im Do Q ', [I * 16]);
  Body := Body + 'q 40 0 0 20 0 10 cm BI /W 2 /H 1 /CS /CMYK /BPC 8 ID ' + Data + ' EI Q ';
  Body := Body + 'q 40 0 0 20 50 10 cm BI /W 2 /H 1 /CS /CMYK /BPC 8 ID ' + Data + ' EI Q';
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Image /Width 2 /Height 1 /ColorSpace /DeviceCMYK /BitsPerComponent 8', Data);
    Doc := B.Build([Body], ['<< /XObject << /Im ' + IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    for I := 0 to 5 do
    begin
      CheckInk(P, I * 16 + 4, 30, 'K', 153, Format('placement %d, left sample', [I]));
      CheckInk(P, I * 16 + 12, 30, 'M', 255, Format('placement %d, right sample', [I]));
    end;
    CheckInk(P, 10, 80, 'K', 153, 'inline image');
    CheckInk(P, 80, 80, 'Y', 51, 'second inline image');
  finally
    FreeInks(P);
  end;
end;

(* ------------------------------------------------------ fixtures *)

procedure TestFixtures;
var
  L, Parts, Kv: TStringList;
  I, J, K, X, Y, Bad, NOk, NRun, Want: Integer;
  Dir, Name, Kind, S, XY: string;
  P: TInkPage;
begin
  WriteLn('-- fixtures');
  Dir := WorkDir + 'fx17' + PathDelim;
  if not FileExists(Dir + 'manifest.txt') then
  begin
    if ScriptPath = '' then ScriptPath := FindScript;
    if (ScriptPath <> '') and ToolExists('python3') then
      RunPython(ScriptPath, Dir);
  end;
  if not FileExists(Dir + 'manifest.txt') then
  begin
    WriteLn('   (skipped: TestPdf17_fixtures.py or python3 not found)');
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
      if Kind <> 'inks' then Continue;
      Inc(NRun);
      try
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
  else WorkDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'pdf17test' + PathDelim;
  ForceDirectories(WorkDir);
  if ParamCount >= 2 then ScriptPath := ParamStr(2) else ScriptPath := '';
  try
    TestBlendInks;
    TestShadingInks;
    TestJpx;
    TestImageCache;
    TestFixtures;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('  FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPdf17: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
