program TestPdf15;

(*
  FMXPaint - pdf15 tests: CCITT fax and JBIG2 images (ImgPdfCcitt,
  ImgPdfJbig2), knockout groups, overprint, transfer functions and the
  other graphics state parameters, stroke adjustment, vertical CJK text
  (ImgPdfRender, ImgPdfFont, ImgPdfCMaps).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestPdf15.dpr
  Run:
    TestPdf15 [workdir [fixture-script]]
  The fixture section runs TestPdf15_fixtures.py (found next to the
  program, in ../tests, in tests/ of the working directory or in
  $FMX_TESTS_DIR); it needs python3 with Pillow and is skipped, saying so,
  when they are missing. The fixtures carry their exact expected images.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgPdfParser, ImgPdf, ImgPdfFunc, ImgPdfFont,
  ImgPdfRender, ImgPdfCcitt, ImgPdfJbig2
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
  Cands[0] := ExeDir + 'TestPdf15_fixtures.py';
  Cands[1] := ExeDir + '..' + PathDelim + 'tests' + PathDelim + 'TestPdf15_fixtures.py';
  Cands[2] := ExeDir + 'tests' + PathDelim + 'TestPdf15_fixtures.py';
  Cands[3] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'tests' + PathDelim + 'TestPdf15_fixtures.py';
  Cands[4] := '';
  if GetEnvironmentVariable('FMX_TESTS_DIR') <> '' then
    Cands[4] := IncludeTrailingPathDelimiter(GetEnvironmentVariable('FMX_TESTS_DIR')) + 'TestPdf15_fixtures.py';
  Cands[5] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'TestPdf15_fixtures.py';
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

(* ---------------------------------------------------------------- fixtures *)

procedure TestFixtures;
var
  L, Parts: TStringList;
  I, X, Y, W, H, Bad, NOk, NRun: Integer;
  Dir, Name, Kind: string;
  Truth: TBytes;
  R: TRaster;
  Black: Boolean;
begin
  WriteLn('-- fixtures');
  Dir := WorkDir + 'fx15' + PathDelim;
  if not FileExists(Dir + 'manifest.txt') then
  begin
    if ScriptPath = '' then ScriptPath := FindScript;
    if (ScriptPath <> '') and ToolExists('python3') then
      RunPython(ScriptPath, Dir);
  end;
  if not FileExists(Dir + 'manifest.txt') then
  begin
    WriteLn('   (skipped: TestPdf15_fixtures.py, python3 or Pillow not found)');
    Exit;
  end;
  L := TStringList.Create;
  Parts := TStringList.Create;
  NOk := 0;
  NRun := 0;
  try
    L.LoadFromFile(Dir + 'manifest.txt');
    Parts.Delimiter := ' ';
    for I := 0 to L.Count - 1 do
    begin
      Parts.DelimitedText := L[I];
      if Parts.Count < 2 then Continue;
      Name := Parts[0];
      Kind := Parts[1];
      if Kind = 'exact' then
      begin
        Inc(NRun);
        R := nil;
        try
          try
            Truth := LoadPbm(Dir + Name + '.pbm', W, H);
            R := RenderFile(Dir + Name + '.pdf', 72);
            if (R.Width <> W) or (R.Height <> H) then
            begin
              Check(False, Format('%s: size %dx%d, expected %dx%d', [Name, R.Width, R.Height, W, H]));
              Continue;
            end;
            Bad := 0;
            for Y := 0 to H - 1 do
              for X := 0 to W - 1 do
              begin
                Black := Lum(At(R, X, Y)) < 128;
                if Black <> (Truth[Y * W + X] <> 0) then Inc(Bad);
              end;
            Check(Bad = 0, Format('%s: %d of %d pixels differ', [Name, Bad, W * H]));
            if Bad = 0 then Inc(NOk);
          except
            on E: Exception do Check(False, Name + ': ' + E.ClassName + ': ' + E.Message);
          end;
        finally
          R.Free;
        end;
      end;
    end;
  finally
    Parts.Free;
    L.Free;
  end;
  WriteLn(Format('   %d of %d exact fixtures match', [NOk, NRun]));
end;

(* ---------------------------------------------------------------- JBIG2 / CCITT units *)

procedure TestBilevelUnits;
var
  D, R: TBytes;
  P: TCcittParams;
  W, H: Integer;
  Raised: Boolean;
begin
  WriteLn('-- CCITT / JBIG2 units');
  (* T.4 1-D: EOL, a white run of 8 ("10011"), a black run of 0 ... *)
  P := DefaultCcittParams;
  P.Columns := 8;
  P.Rows := 1;
  P.K := 0;
  SetLength(D, 2);
  D[0] := $98; D[1] := $00;     (* 10011 = white 8 *)
  R := PdfCcittDecode(D, P);
  Check((Length(R) = 1) and (R[0] = $FF), 'CCITT 1-D white row');
  P.BlackIs1 := True;
  R := PdfCcittDecode(D, P);
  Check((Length(R) = 1) and (R[0] = $00), 'CCITT BlackIs1');
  (* garbage never raises anything but EJbig2 *)
  SetLength(D, 64);
  FillChar(D[0], 64, $A5);
  Raised := False;
  try
    W := 16; H := 16;
    Jbig2DecodeEmbedded(D, nil, W, H);
  except
    on E: EJbig2 do Raised := True;
  end;
  Check(Raised, 'JBIG2 garbage raises EJbig2');
end;

(* ---------------------------------------------- pdf15 rendering features *)

function RenderOpts(const Data: TBytes; Overprint, StrokeAdj: Boolean): TRaster;
var
  R: TPdfReader;
  O: TPdfRenderOptions;
  T: TPdfTextRunArray;
begin
  R := TPdfReader.Create(Data);
  try
    O := DefaultPdfRenderOptions;
    O.DPI := 72;
    O.OverprintPreview := Overprint;
    O.StrokeAdjust := StrokeAdj;
    Result := PdfRenderPage(R, 0, O, T);
  finally
    R.Free;
  end;
end;

function SamePx(const A, B: TPixel; Tol: Integer): Boolean;
begin
  Result := (Abs(A.R - B.R) <= Tol) and (Abs(A.G - B.G) <= Tol) and (Abs(A.B - B.B) <= Tol);
end;

function GroupPage(const GroupDict, Body: string): TBytes;
var
  B: TPdfBuilder;
  G: Integer;
begin
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency ' +
      GroupDict + ' >> /Resources << /ExtGState << /A << /ca 0.6 >> >> >>', Body);
    Result := B.Build(['0 1 0 rg 0 0 100 30 re f /G Do'], ['<< /XObject << /G ' + IntToStr(G) + ' 0 R >> >>'],
      [''], 100, 100);
  finally
    B.Free;
  end;
end;

procedure TestKnockout;
const
  Body = '/A gs 1 0 0 rg 10 10 50 50 re f 0 0 1 rg 40 40 50 50 re f';
var
  R: TRaster;
begin
  WriteLn('-- knockout groups');
  (* isolated knockout: the blue square replaces the red one where they
     overlap: blue at 0.6 over white *)
  R := RenderOne(GroupPage('/K true /I true', Body));
  try
    Check(PxNear(At(R, 50, 50), 102, 102, 255, 3), 'isolated knockout overlap ' + PxStr(At(R, 50, 50)));
    Check(PxNear(At(R, 20, 55), 255, 102, 102, 3), 'isolated knockout red alone ' + PxStr(At(R, 20, 55)));
  finally
    R.Free;
  end;
  (* non-isolated knockout: over the initial backdrop (green below y 30) *)
  R := RenderOne(GroupPage('/K true', '/A gs 1 0 0 rg 10 10 50 50 re f 0 0 1 rg 20 10 50 50 re f'));
  try
    Check(PxNear(At(R, 40, 80), 0, 102, 153, 3), 'non-isolated knockout over the backdrop ' + PxStr(At(R, 40, 80)));
    Check(PxNear(At(R, 40, 40), 102, 102, 255, 3), 'non-isolated knockout over white ' + PxStr(At(R, 40, 40)));
  finally
    R.Free;
  end;
  (* without /K the two compose *)
  R := RenderOne(GroupPage('/I true', Body));
  try
    Check(PxNear(At(R, 50, 50), 102, 41, 194, 3), 'no knockout: both show ' + PxStr(At(R, 50, 50)));
  finally
    R.Free;
  end;
end;

procedure TestOverprint;
const
  GS = '/ExtGState << /OP << /OP true /op true /OPM 1 >> /OP0 << /OP true /op true /OPM 0 >> >>';
  Sp = '/ColorSpace << /S [/Separation /Spot /DeviceCMYK << /FunctionType 2 /Domain [0 1] /C0 [0 0 0 0] ' +
    '/C1 [0 0.9 0.7 0] /N 1 >>] /M [/Separation /Magenta /DeviceCMYK << /FunctionType 2 /Domain [0 1] ' +
    '/C0 [0 0 0 0] /C1 [0 1 0 0] /N 1 >>] >>';
var
  A, B, C: TRaster;
  Doc: TBytes;
begin
  WriteLn('-- overprint');
  Doc := SimplePage('1 0 0 0 k 10 10 80 80 re f /OP gs 0 1 0 0 k 30 30 40 40 re f', '<< ' + GS + ' >>');
  A := RenderOpts(Doc, True, True);
  B := RenderOpts(SimplePage('1 1 0 0 k 10 10 80 80 re f', '<< >>'), True, True);
  C := RenderOpts(Doc, False, True);
  try
    Check(SamePx(At(A, 50, 50), At(B, 50, 50), 2), 'OPM 1: magenta over cyan keeps the cyan ' + PxStr(At(A, 50, 50)) +
      ' ' + PxStr(At(B, 50, 50)));
    Check(not SamePx(At(C, 50, 50), At(B, 50, 50), 20), 'without the preview: knocks out');
    Check(SamePx(At(A, 15, 15), At(C, 15, 15), 2), 'cyan alone unchanged by the preview');
  finally
    A.Free; B.Free; C.Free;
  end;
  (* OPM 0: the zero components are painted too *)
  Doc := SimplePage('1 0 0 0 k 10 10 80 80 re f /OP0 gs 0 1 0 0 k 30 30 40 40 re f', '<< ' + GS + ' >>');
  A := RenderOpts(Doc, True, True);
  B := RenderOpts(SimplePage('0 1 0 0 k 10 10 80 80 re f', '<< >>'), True, True);
  try
    Check(SamePx(At(A, 50, 50), At(B, 50, 50), 2), 'OPM 0: CMYK paints every process colourant');
  finally
    A.Free; B.Free;
  end;
  (* a Separation spot over cyan: both inks, as its alternate CMYK *)
  Doc := SimplePage('1 0 0 0 k 10 10 80 80 re f /OP0 gs /S cs 1 scn 30 30 40 40 re f', '<< ' + GS + ' ' + Sp + ' >>');
  A := RenderOpts(Doc, True, True);
  B := RenderOpts(SimplePage('1 0.9 0.7 0 k 10 10 80 80 re f', '<< >>'), True, True);
  try
    Check(SamePx(At(A, 50, 50), At(B, 50, 50), 3), 'spot overprints cyan ' + PxStr(At(A, 50, 50)) + ' ' +
      PxStr(At(B, 50, 50)));
  finally
    A.Free; B.Free;
  end;
  (* a Separation of a process colourant leaves the others alone even
     with OPM 0 *)
  Doc := SimplePage('0 0 1 0 k 10 10 80 80 re f /OP0 gs /M cs 1 scn 30 30 40 40 re f', '<< ' + GS + ' ' + Sp + ' >>');
  A := RenderOpts(Doc, True, True);
  B := RenderOpts(SimplePage('0 1 1 0 k 10 10 80 80 re f', '<< >>'), True, True);
  try
    Check(SamePx(At(A, 50, 50), At(B, 50, 50), 2), 'Magenta separation over yellow');
  finally
    A.Free; B.Free;
  end;
  (* the stroke uses OP, the fill op *)
  Doc := SimplePage('1 0 0 0 k 10 10 80 80 re f /S2 gs 0 1 0 0 K 0 1 0 0 k 10 w 20 50 m 80 50 l S 40 70 20 10 re f',
    '<< /ExtGState << /S2 << /OP true /op false /OPM 1 >> >> >>');
  A := RenderOpts(Doc, True, True);
  B := RenderOpts(SimplePage('1 1 0 0 k 10 10 80 80 re f', '<< >>'), True, True);
  C := RenderOpts(SimplePage('0 1 0 0 k 10 10 80 80 re f', '<< >>'), True, True);
  try
    Check(SamePx(At(A, 50, 50), At(B, 50, 50), 2), 'stroke overprints (OP)');
    Check(SamePx(At(A, 50, 25), At(C, 50, 25), 2), 'fill knocks out (op false)');
  finally
    A.Free; B.Free; C.Free;
  end;
end;

procedure TestTransfer;
var
  R: TRaster;
begin
  WriteLn('-- transfer functions, halftones, BG / UCR');
  R := RenderOne(SimplePage('/T gs 1 0 0 rg 10 10 30 30 re f /I gs 0 0 1 rg 60 10 30 30 re f ' +
    '/D gs 0 1 0 rg 10 60 30 30 re f /A gs 0.5 0.5 0.5 rg 60 60 30 30 re f',
    '<< /ExtGState << /T << /TR << /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >> >> ' +
    '/I << /TR << /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >> /TR2 /Identity >> /D << /TR /Default >> ' +
    '/A << /TR [<< /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 2 >> /Identity ' +
    '<< /FunctionType 2 /Domain [0 1] /C0 [1] /C1 [0] /N 1 >> /Identity] ' +
    '/HT << /Type /Halftone /HalftoneType 1 /Frequency 60 /Angle 45 /SpotFunction /Round >> ' +
    '/BG << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> /UCR << /FunctionType 2 /Domain [0 1] /C0 [0] /C1 [1] /N 1 >> /SA true >> >> >>'));
  try
    Check(PxNear(At(R, 25, 75), 0, 255, 255, 1), 'TR inverts red ' + PxStr(At(R, 25, 75)));
    Check(PxNear(At(R, 75, 75), 0, 0, 255, 1), 'TR2 /Identity overrides TR ' + PxStr(At(R, 75, 75)));
    Check(PxNear(At(R, 25, 25), 0, 255, 0, 1), 'TR /Default resets ' + PxStr(At(R, 25, 25)));
    Check(PxNear(At(R, 75, 25), 64, 128, 127, 2), 'TR per channel, halftone ignored ' + PxStr(At(R, 75, 25)));
  finally
    R.Free;
  end;
end;

procedure TestStrokeAdjust;
var
  R, R2: TRaster;
  Doc: TBytes;
begin
  WriteLn('-- stroke adjustment');
  (* 2.3 wide at x 10.3 covers 9.15 .. 11.45: snapped to pixels 9 and 10 *)
  Doc := SimplePage('0 0 0 RG 2.3 w 10.3 10 m 10.3 90 l S 2.6 w 30 40.4 m 90 40.4 l S', '<< >>');
  R := RenderOpts(Doc, False, True);
  R2 := RenderOpts(Doc, False, False);
  try
    Check(PxNear(At(R, 9, 50), 0, 0, 0, 0) and PxNear(At(R, 10, 50), 0, 0, 0, 0) and
      PxNear(At(R, 8, 50), 255, 255, 255, 0) and PxNear(At(R, 11, 50), 255, 255, 255, 0),
      'vertical stroke on whole pixels ' + PxStr(At(R, 8, 50)) + PxStr(At(R, 9, 50)) + PxStr(At(R, 10, 50)) +
      PxStr(At(R, 11, 50)));
    (* y 40.4 in a 100 pt page: device 59.6, 58.3 .. 60.9 -> rows 58 .. 60 *)
    Check(PxNear(At(R, 60, 58), 0, 0, 0, 0) and PxNear(At(R, 60, 60), 0, 0, 0, 0) and
      PxNear(At(R, 60, 57), 255, 255, 255, 0) and PxNear(At(R, 60, 61), 255, 255, 255, 0),
      'horizontal stroke on whole pixels ' + PxStr(At(R, 60, 57)) + PxStr(At(R, 60, 58)) + PxStr(At(R, 60, 61)));
    (* butt cap ends on pixel edges too: 30 .. 90 *)
    Check(PxNear(At(R, 29, 59), 255, 255, 255, 0) and PxNear(At(R, 30, 59), 0, 0, 0, 0),
      'cap end snapped');
    Check(not PxNear(At(R2, 9, 50), 0, 0, 0, 10), 'StrokeAdjust off: anti-aliased edge ' + PxStr(At(R2, 9, 50)));
  finally
    R.Free; R2.Free;
  end;
  (* /SA false in the graphics state turns it off *)
  R := RenderOpts(SimplePage('/N gs 0 0 0 RG 2.3 w 10.3 10 m 10.3 90 l S', '<< /ExtGState << /N << /SA false >> >> >>'),
    False, True);
  try
    Check(not PxNear(At(R, 9, 50), 0, 0, 0, 10), '/SA false ' + PxStr(At(R, 9, 50)));
  finally
    R.Free;
  end;
end;


begin
  Passed := 0;
  Failed := 0;
  if ParamCount >= 1 then WorkDir := IncludeTrailingPathDelimiter(ParamStr(1))
  else WorkDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'pdf15test' + PathDelim;
  ForceDirectories(WorkDir);
  if ParamCount >= 2 then ScriptPath := ParamStr(2) else ScriptPath := '';
  try
    TestBilevelUnits;
    TestKnockout;
    TestOverprint;
    TestTransfer;
    TestStrokeAdjust;
    TestFixtures;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('  FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPdf15: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
