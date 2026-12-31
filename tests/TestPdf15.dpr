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


begin
  Passed := 0;
  Failed := 0;
  if ParamCount >= 1 then WorkDir := IncludeTrailingPathDelimiter(ParamStr(1))
  else WorkDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'pdf15test' + PathDelim;
  ForceDirectories(WorkDir);
  if ParamCount >= 2 then ScriptPath := ParamStr(2) else ScriptPath := '';
  try
    TestBilevelUnits;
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
