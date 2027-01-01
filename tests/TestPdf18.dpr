program TestPdf18;

(*
  FMXPaint - pdf18 tests: non-isolated transparency groups in the
  overprint preview's colourant planes and in RGB (ISO 32000-2 11.4.8:
  the backdrop taken out of the group's result, the group composited with
  its own alpha and blend mode; nested, knockout and soft-masked groups)
  (ImgPdfRender); the JPEG 2000 decoder's progression changes (POC),
  packed packet headers (PPM / PPT), regions of interest (RGN), channel
  definitions (cdef), deep palettes, many components and parallel
  decoding (ImgPdfJpx, ImgHiPar); premultiplied JPEG 2000 opacity
  (/SMaskInData) in pages (ImgPdf).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestPdf18.dpr
  Run:
    TestPdf18 [workdir [fixture-script]]
  The fixture section runs TestPdf18_fixtures.py (found next to the
  program, in ../tests, in tests/ of the working directory or in
  $FMX_TESTS_DIR; it imports TestPdf15_fixtures.py and
  TestPdf17_fixtures.py from the same folder); it needs python3 and is
  skipped, saying so, when missing.
  The JPEG 2000 codestreams below were written by OpenJPEG 2.5
  (opj_compress, lossless) from the patterns the tests check, then
  repacked (PPM / PPT, POC) or wrapped in JP2 boxes by the pdf18 scripts.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, ImgCore, ImgPdf, ImgPdfRender, ImgPdfJpx, ImgHiPar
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
  Cands[0] := ExeDir + 'TestPdf18_fixtures.py';
  Cands[1] := ExeDir + '..' + PathDelim + 'tests' + PathDelim + 'TestPdf18_fixtures.py';
  Cands[2] := ExeDir + 'tests' + PathDelim + 'TestPdf18_fixtures.py';
  Cands[3] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'tests' + PathDelim + 'TestPdf18_fixtures.py';
  Cands[4] := '';
  if GetEnvironmentVariable('FMX_TESTS_DIR') <> '' then
    Cands[4] := IncludeTrailingPathDelimiter(GetEnvironmentVariable('FMX_TESTS_DIR')) + 'TestPdf18_fixtures.py';
  Cands[5] := IncludeTrailingPathDelimiter(GetCurrentDir) + 'TestPdf18_fixtures.py';
  Result := '';
  for I := 0 to High(Cands) do
    if (Cands[I] <> '') and FileExists(Cands[I]) then
    begin
      Result := Cands[I];
      Exit;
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

function HexBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do Result[I] := StrToInt('$' + Copy(S, I * 2 + 1, 2));
end;

(* ------------------------------------------------------ JPEG 2000 *)

const
  (* 24 x 16 RGB (the pattern below), two 16 x 16 tiles, progression changes in both tiles (RPCL /
    LRCP, CPRL / PCRL) *)
  J2kPoc =
    'FF4FFF51002F000000000018000000100000000000000000000000100000001000000000000000000003070101070101' +
    '070101FF52000C00000001010101010001FF5C00074040484850FF640025000143726561746564206279204F70656E4A' +
    '5045472076657273696F6E20322E352E30FF90000A0000000002C00002FF5F00100000000102030201000001020300FF' +
    '93DF8200122B062C1CA125C6B3D23E95C8BB657A882C8120DB1AE83D815EA6C3E78F5D05A6FF09D439EDC9597EA6EA2E' +
    'FF28C6550BBFF0ABD3357242EBD35A5936B478AEDF82381F728FA45BEF740D193C1DD2A3DA44CB9BB12786A29B0C5AD6' +
    'EA1129D1E2664A39B51C6C9B25E586C61EDF6AD884A53AE7C5AB47EB8315382C7BB41AA8D7EF7485E4D4C199AE27DF82' +
    '302836DCFED445F0BC618D91C998339A79ED77808431E7259822B15DA7C1A34519AF44B7938F311052E31C493EB26FAB' +
    '3EAB6337411B3BE7ADB29B3543739DF7CED213FA6ADD11C7DA5B0FA8AE3F02B04A9A73CC6AC95196ED6F0EB1EDD72702' +
    '678C83E7C86A74ABEAA95A6A7588BC2986ACE631285A47F917235125E728DF38B782FC9778A0E0D8BE6E8A094AC9B63D' +
    '75226210D64349CF5D7874CEBD7306A7204F91381A48477C3E6E08D9BE66CBF27A9223E36EE6C4AEFE708D163CC2011D' +
    '7EC3CF54A44485C251BAD43C16126ABC405C7FCFC0EE7E0753F3343769AC2BBC3DA64268C77F511C0B3D0975FA55C0F2' +
    '8B08E6A10F54237937D3915F069327CFC5888B4DD851DABEAE41FF6929657AC668699F187E173DA9312A4D17649034D0' +
    '3E28CF6384955D4FAE0A6B416276C0EDDC28813D51F2FE5FCC53FA98DE81BE50588B29B1E04D3F9F897D81FF53CA397F' +
    '3DC59AB759586FAD7F468589BC6B1E956AE1DF992EF8DA79F7DC8C563B4580D666E949B6CDDF284BBF57C99303B4A435' +
    '95FBE53FDF99847DA5B3F3285F2BDB768A9B5C2FDC67FE983CEC946F106BC5B6FBA3DCF49FF8051B02218992940B1663' +
    'D90BB45BE6EA7B951D593D7F283336B782EB3E442C806030D4206EF75B9E25E47529C28B6960736A40E845007DF97880' +
    '8C95804B6B766350DF3DB4B11D3524C6507E662F551170C451043ECF4ED75E3CAB1149CAB8B95C5CD532299FB80BEF12' +
    '7FFF90000A0000000001D80102FF93C7DA5B0FA8AE3F02B04A9A73CC6AC95196ED6F0EB1EDD72702678C83E7C86A74AB' +
    'EAA95A6A7588BC2986ACE631285A47F917235125E728DF38B782FC9778A0E0D8BE6E8A094AC9B63D75226210D64349CF' +
    '5D7874CEBD7306A7204F91381A48477C3E6E08D9BE66CBF27A9223E36EE6C4AEFE708D163CC2011D7EC3CF54A44485C2' +
    '51BAD43C16126ABC405C7FCFC0EE7E0753F3343769AC2BBC3DA64268C77F511C0B3D0975FA55C0F28B08E6A10F542379' +
    '37D3915F069327CFC5888B4DD851DABEAE41FF6929657AC668699F187E173DA9312A4D17649034D03E28CF6384955D4F' +
    'AE0A6B416276C0EDDC28813D51F2FE5FCC53FA98DE81BE50588B29B1E04D3F9F897D81FF53CA397F3DC59AB759586FAD' +
    '7F468589BC6B1E956AE1DF992EF8DA79F7DC8C563B4580D666E949B6CDDF284BBF57C99303B4A43595FBE53FDF99847D' +
    'A5B3F3285F2BDB768A9B5C2FDC67FE983CEC946F106BC5B6FBA3DCF49FF8051B02218992940B1663D90BB45BE6EA7B95' +
    '1D593D7F283336B782EB3E442C806030D4206EF75B9E25E47529C28B6960736A40E845007DF978808C95804B6B766350' +
    'DF3DB4B11D3524C6507E662F551170C451043ECF4ED75E3CAB1149CAB8B95C5CD532299FB80BEF127FFF90000A000100' +
    '00019F0002FF5F00100000000102030201000001020300FF93CFB488280B55F2343A59AA1A196537F556EE0219B5CE25' +
    'E4E05911E6F192DC82F1960DF10CDF8128144D315D403A7EEB46D11FACF57A876B3CBA496D992EE080AA5F42B89453F7' +
    '0A979601895BDF8130137C5AFB57C8FF76C9009F5C8F45730470D6A53EDEB58EA5B9C4CAA34F7BE2E38320D92442AFC3' +
    'EA1C87D42F1F80D015F02702366E985E6F864D23DC587863C53E85F0EE3AA6EC03D9FF7F2764AA3F405A089596C83C24' +
    '5C9FED21C7F7E9C631E87F20612308D24E9C76E606FBC2A4EF3CCECD9D74D9E8A135ADF27FCFC07EFCC7E7E6361EC73D' +
    '2BA4219D4808A762BCDE4F2722CF3E607140EE07FC3D85BA68A6E31F26138645453F491457743A0CE85882D618645483' +
    'F0435051C033E11DE8C29F20E2346A36BCE2744A7699922CDF70819394D75FB261EF8EACB39FCFC06E3ED189F98B0015' +
    'F6A9317F41850714E6628ECB304B7B39011E2AB8CE46FBB5DBC90E363A141850B74A31470C5FCD9A2B5FAA9BEDF86B3A' +
    'D02721171F80B7AE113AAC3B1C6853AF2D15BB08451CAB3FFF90000A0001000001170102FF93C3EA1C87D42F1F80D015' +
    'F02702366E985E6F864D23DC587863C53E85F0EE3AA6EC03D9FF7F2764AA3F405A089596C83C245C9FED21C7F7E9C631' +
    'E87F20612308D24E9C76E606FBC2A4EF3CCECD9D74D9E8A135ADF27FCFC07EFCC7E7E6361EC73D2BA4219D4808A762BC' +
    'DE4F2722CF3E607140EE07FC3D85BA68A6E31F26138645453F491457743A0CE85882D618645483F0435051C033E11DE8' +
    'C29F20E2346A36BCE2744A7699922CDF70819394D75FB261EF8EACB39FCFC06E3ED189F98B0015F6A9317F41850714E6' +
    '628ECB304B7B39011E2AB8CE46FBB5DBC90E363A141850B74A31470C5FCD9A2B5FAA9BEDF86B3AD02721171F80B7AE11' +
    '3AAC3B1C6853AF2D15BB08451CAB3FFFD9';
  (* the same image, tile-parts by resolution, two layers; packet headers packed in three PPM
    segments stored in reversed Zppm order, no SOP *)
  J2kPpm =
    'FF4FFF51002F000000000018000000100000000000000000000000100000001000000000000000000003070101070101' +
    '070101FF52000C04000002010101010001FF5C00074040484850FF640025000143726561746564206279204F70656E4A' +
    '5045472076657273696F6E20322E352E30FF600047020000000980FF9280FF9280FF920000000FCFB488FF92DF8128FF' +
    '92FDE400FF9200000020C3EA1C87D42F1F80D0FF92CFC07EFCC7E7E636FF92CFC06E3ED189F98B00FF92FF6000470100' +
    '00000FDF8200FF92DF8238FF92DF8230FF920000001FC7DA5B0FA8AE3F02B0FF92CFC0EE7E0753F334FF92DF99847DA5' +
    'B3F328FF920000000A80FF9280FF92D300FF92FF60001D000000000980FF9280FF9280FF920000000980FF9280FF9280' +
    'FF92FF90000A00000000000E0004FF93FF90000A00000000000E0104FF93FF90000A0000000000DB0204FF93122B062C' +
    '1CA125C6B3D23E95C8BB657A882C8120DB1AE83D815EA6C3E78F5D05A6FF09D439EDC9597EA6EA2EFF28C6550BBFF0AB' +
    'D3357242EBD35A5936B478AE1F728FA45BEF740D193C1DD2A3DA44CB9BB12786A29B0C5AD6EA1129D1E2664A39B51C6C' +
    '9B25E586C61EDF6AD884A53AE7C5AB47EB8315382C7BB41AA8D7EF7485E4D4C199AE272836DCFED445F0BC618D91C998' +
    '339A79ED77808431E7259822B15DA7C1A34519AF44B7938F311052E31C493EB26FAB3EAB6337411B3BE7ADB29B354373' +
    '9DF7CED213FA6ADD11FF90000A0000000001BF0304FF934A9A73CC6AC95196ED6F0EB1EDD72702678C83E7C86A74ABEA' +
    'A95A6A7588BC2986ACE631285A47F917235125E728DF38B782FC9778A0E0D8BE6E8A094AC9B63D75226210D64349CF5D' +
    '7874CEBD7306A7204F91381A48477C3E6E08D9BE66CBF27A9223E36EE6C4AEFE708D163CC2011D7EC3CF54A44485C251' +
    'BAD43C16126ABC405C7F3769AC2BBC3DA64268C77F511C0B3D0975FA55C0F28B08E6A10F54237937D3915F069327CFC5' +
    '888B4DD851DABEAE41FF6929657AC668699F187E173DA9312A4D17649034D03E28CF6384955D4FAE0A6B416276C0EDDC' +
    '28813D51F2FE5FCC53FA98DE81BE50588B29B1E04D3F9F897D81FF53CA397F3DC59AB759586FAD7F468589BC6B1E956A' +
    'E1DF992EF8DA79F7DC8C563B4580D666E949B6CDDF284BBF57C99303B4A43595FBE53F5F2BDB768A9B5C2FDC67FE983C' +
    'EC946F106BC5B6FBA3DCF49FF8051B02218992940B1663D90BB45BE6EA7B951D593D7F283336B782EB3E442C806030D4' +
    '206EF75B9E25E47529C28B6960736A40E845007DF978808C95804B6B766350DF3DB4B11D3524C6507E662F551170C451' +
    '043ECF4ED75E3CAB1149CAB8B95C5CD532299FB80BEF127FFF90000A0001000000140004FF93137C5AFB57C8FF90000A' +
    '00010000000E0104FF93FF90000A0001000000750204FF93280B55F2343A59AA1A196537F556EE0219B5CE25E4E05911' +
    'E6F192DC82F1960DF10C144D315D403A7EEB46D11FACF57A876B3CBA496D992EE080AA5F42B89453F70A979601895BFF' +
    '76C9009F5C8F45730470D6A53EDEB58EA5B9C4CAA34F7BE2E38320D92442AFFF90000A0001000000FD0304FF9315F027' +
    '02366E985E6F864D23DC587863C53E85F0EE3AA6EC03D9FF7F2764AA3F405A089596C83C245C9FED21C7F7E9C631E87F' +
    '20612308D24E9C76E606FBC2A4EF3CCECD9D74D9E8A135ADF27F1EC73D2BA4219D4808A762BCDE4F2722CF3E607140EE' +
    '07FC3D85BA68A6E31F26138645453F491457743A0CE85882D618645483F0435051C033E11DE8C29F20E2346A36BCE274' +
    '4A7699922CDF70819394D75FB261EF8EACB39F15F6A9317F41850714E6628ECB304B7B39011E2AB8CE46FBB5DBC90E36' +
    '3A141850B74A31470C5FCD9A2B5FAA9BEDF86B3AD02721171F80B7AE113AAC3B1C6853AF2D15BB08451CAB3FFFD9';
  (* the same, packet headers in two PPT segments a tile-part (reversed Zppt), SOP kept *)
  J2kPpt =
    'FF4FFF51002F000000000018000000100000000000000000000000100000001000000000000000000003070101070101' +
    '070101FF52000C06000002010101010001FF5C00074040484850FF640025000143726561746564206279204F70656E4A' +
    '5045472076657273696F6E20322E352E30FF90000A0000000000330004FF61000801FF9280FF92FF6100070080FF9280' +
    'FF93FF9100040000FF9100040001FF9100040002FF90000A0000000000330104FF61000803FF9280FF92FF6100070280' +
    'FF9280FF93FF9100040003FF9100040004FF9100040005FF90000A0000000001060204FF61000B0538FF92DF8230FF92' +
    'FF61000A04DF8200FF92DF82FF93FF9100040006122B062C1CA125C6B3D23E95C8BB657A882C8120DB1AE83D815EA6C3' +
    'E78F5D05A6FF09D439EDC9597EA6EA2EFF28C6550BBFF0ABD3357242EBD35A5936B478AEFF91000400071F728FA45BEF' +
    '740D193C1DD2A3DA44CB9BB12786A29B0C5AD6EA1129D1E2664A39B51C6C9B25E586C61EDF6AD884A53AE7C5AB47EB83' +
    '15382C7BB41AA8D7EF7485E4D4C199AE27FF91000400082836DCFED445F0BC618D91C998339A79ED77808431E7259822' +
    'B15DA7C1A34519AF44B7938F311052E31C493EB26FAB3EAB6337411B3BE7ADB29B3543739DF7CED213FA6ADD11FF9000' +
    '0A0000000001FA0304FF610013070753F334FF92DF99847DA5B3F328FF92FF61001206C7DA5B0FA8AE3F02B0FF92CFC0' +
    'EE7EFF93FF91000400094A9A73CC6AC95196ED6F0EB1EDD72702678C83E7C86A74ABEAA95A6A7588BC2986ACE631285A' +
    '47F917235125E728DF38B782FC9778A0E0D8BE6E8A094AC9B63D75226210D64349CF5D7874CEBD7306A7204F91381A48' +
    '477C3E6E08D9BE66CBF27A9223E36EE6C4AEFE708D163CC2011D7EC3CF54A44485C251BAD43C16126ABC405C7FFF9100' +
    '04000A3769AC2BBC3DA64268C77F511C0B3D0975FA55C0F28B08E6A10F54237937D3915F069327CFC5888B4DD851DABE' +
    'AE41FF6929657AC668699F187E173DA9312A4D17649034D03E28CF6384955D4FAE0A6B416276C0EDDC28813D51F2FE5F' +
    'CC53FA98DE81BE50588B29B1E04D3F9F897D81FF53CA397F3DC59AB759586FAD7F468589BC6B1E956AE1DF992EF8DA79' +
    'F7DC8C563B4580D666E949B6CDDF284BBF57C99303B4A43595FBE53FFF910004000B5F2BDB768A9B5C2FDC67FE983CEC' +
    '946F106BC5B6FBA3DCF49FF8051B02218992940B1663D90BB45BE6EA7B951D593D7F283336B782EB3E442C806030D420' +
    '6EF75B9E25E47529C28B6960736A40E845007DF978808C95804B6B766350DF3DB4B11D3524C6507E662F551170C45104' +
    '3ECF4ED75E3CAB1149CAB8B95C5CD532299FB80BEF127FFF90000A00010000003A0004FF6100080192D300FF92FF6100' +
    '080080FF9280FFFF93FF9100040000FF9100040001FF9100040002137C5AFB57C8FF90000A0001000000330104FF6100' +
    '0803FF9280FF92FF6100070280FF9280FF93FF9100040003FF9100040004FF9100040005FF90000A0001000000A00204' +
    'FF61000B0528FF92FDE400FF92FF61000A04CFB488FF92DF81FF93FF9100040006280B55F2343A59AA1A196537F556EE' +
    '0219B5CE25E4E05911E6F192DC82F1960DF10CFF9100040007144D315D403A7EEB46D11FACF57A876B3CBA496D992EE0' +
    '80AA5F42B89453F70A979601895BFF9100040008FF76C9009F5C8F45730470D6A53EDEB58EA5B9C4CAA34F7BE2E38320' +
    'D92442AFFF90000A0001000001390304FF61001307E7E636FF92CFC06E3ED189F98B00FF92FF61001306C3EA1C87D42F' +
    '1F80D0FF92CFC07EFCC7FF93FF910004000915F02702366E985E6F864D23DC587863C53E85F0EE3AA6EC03D9FF7F2764' +
    'AA3F405A089596C83C245C9FED21C7F7E9C631E87F20612308D24E9C76E606FBC2A4EF3CCECD9D74D9E8A135ADF27FFF' +
    '910004000A1EC73D2BA4219D4808A762BCDE4F2722CF3E607140EE07FC3D85BA68A6E31F26138645453F491457743A0C' +
    'E85882D618645483F0435051C033E11DE8C29F20E2346A36BCE2744A7699922CDF70819394D75FB261EF8EACB39FFF91' +
    '0004000B15F6A9317F41850714E6628ECB304B7B39011E2AB8CE46FBB5DBC90E363A141850B74A31470C5FCD9A2B5FAA' +
    '9BEDF86B3AD02721171F80B7AE113AAC3B1C6853AF2D15BB08451CAB3FFFD9';
  (* 12 x 10 grey (the pattern), region of interest by maximum shift 9 (RGN) *)
  J2kRoi =
    'FF4FFF51002900000000000C0000000A00000000000000000000000C0000000A00000000000000000001070101FF5200' +
    '0C00000001000104040001FF5C00074040484850FF5E0005000009FF640025000143726561746564206279204F70656E' +
    '4A5045472076657273696F6E20322E352E30FF90000A00000000003C0001FF93DF80E0121E841F763BC9B8A9E8CECC89' +
    '53B04D5270F89BEFD176395AD37061C0F902407C22002C6001AA30701AD3FFD9';
  (* 6 x 4 RGBA, the components stored A B G R, cdef: opacity premultiplied *)
  Jp2Cdef =
    '0000000C6A5020200D0A870A00000014667479706A703220000000006A7032200000004F6A7032680000001669686472' +
    '00000004000000060004070700000000000F636F6C720100000000001000000022636465660004000000020000000100' +
    '000003000200000002000300000001000000ED6A703263FF4FFF51003200000000000600000004000000000000000000' +
    '0000060000000400000000000000000004070101070101070101070101FF52000C00000001010004040001FF5C000440' +
    '40FF640025000143726561746564206279204F70656E4A5045472076657273696F6E20322E352E30FF90000A00000000' +
    '00720001FF93DF80C8172A8280C1B9FAC32B6D6ED38F32ABFF1251D0A51FE391DDDFC7D42201112894A5ADA4E54848FA' +
    '4370BACB396FDF80B814183FC1B2CA5A3FF23B4C24527BE7F50AAFD5D9FE73DFDF80B81247E2C6091D2A2AB80293F7BF' +
    '7C78F7993FC6A752D8ACFFD9';
  (* 8 x 6, 10-bit indices into a pclr palette of 40 entries of 16, 16, 16 and 4 bits *)
  Jp2Pal16 =
    '0000000C6A5020200D0A870A00000014667479706A703220000000006A7032200000016C6A7032680000001669686472' +
    '00000006000000080001090700000000000F636F6C72010000000000100000012770636C720028040F0F0F0300000005' +
    'FFFF0006AD03D6FFC2010D5A07A7FF850214070B78FF48031AB40F49FF0B042161131AFECE05280E16EBFE91062EBB1A' +
    'BCFE540735681E8DFE17083C15225EFDDA0942C2262FFD9D0A496F2A00FD600B501C2DD1FD230C56C931A2FCE60D5D76' +
    '3573FCA90E64233944FC6C0F6AD03D15FC2F00717D40E6FBF201782A44B7FBB5027ED74888FB780385844C59FB3B048C' +
    '31502AFAFE0592DE53FBFAC106998B57CCFA8407A0385B9DFA4708A6E55F6EFA0A09AD92633FF9CD0AB43F6710F9900B' +
    'BAEC6AE1F9530CC1996EB2F9160DC8467283F8D90ECEF37654F89C0FD5A07A25F85F00DC4D7DF6F82201E2FA81C7F7E5' +
    '02E9A78598F7A803F0548969F76B04F7018D3AF72E05FDAE910BF6F106045B94DCF6B40700000018636D617000000100' +
    '000001010000010200000103000000A86A703263FF4FFF51002900000000000800000006000000000000000000000008' +
    '0000000600000000000000000001050101FF52000C00000001000004040001FF5C00044030FF64002500014372656174' +
    '6564206279204F70656E4A5045472076657273696F6E20322E352E30FF90000A0000000000360001FF93DF512812281B' +
    '1AA984E4B8FE35B607BBFBA581C0F706B4341374932D82B2F306040452D92425F84DFFD9';
  (* 1 x 1, 260 components: component c = (37 c + 11) mod 256 *)
  J2kC260 =
    'FF4FFF510332000000000001000000010000000000000000000000010000000100000000000000000104070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101070101' +
    '070101070101FF52000C00000001010004040001FF5C00044040FF640025000143726561746564206279204F70656E4A' +
    '5045472076657273696F6E20322E352E30FF90000A0000000004EC0001FF93CFB4080587C7D404043FC7D40406EFC0F8' +
    '4108C3E70200CFB408047FCFB40801BFCFB408096BCFB40806BFC7D404057FC0741009C7D404047FCFB4080471CFB408' +
    '0167CFB4080837CFB40806E7C7D40406EF80C7D404043FCFB4080437CFB408017FCFB408081FCFB4080721C7D404072F' +
    'C0741001C7D40402CFCFB408040FCFB4080007CFB408086FCFB408072FC3E70209C0F84101C7D40202CFB40802D7CFB4' +
    '08002FCFB408087BCFB408075FC3E704096FC1F202043FC7D404033FCFB40802BFCFB4080069CFB4080893C7D40409D7' +
    'C3E704087FC1F20101C7D40401DFCFB408030FCFB408007FCFB40408C7D404098FC3E70405DFC1F20100C7D40401BFCF' +
    'B408031BCFB408009FCFB40805EFC7D4040977C3E70406BFC3E704043FC7D404017FCFB4080333CFB40409CFB40805CF' +
    'C7D404083FC3E70207C3E70202C7D404003FCFB40403CFB40809D1CFB40805AFC7D404087FC1F202083FC3E70201C7D4' +
    '04007FCFB40801DFCFB408099FCFB408059FC7D40205C1F202057FC3E704017FCFB40404CFB40801C7CFB4080997CFB4' +
    '08057FC7D40405CBC0F84109C3E704007FCFB408048BCFB408019FCFB408096FCFB40806CFC7D404056FC0F84107C7D4' +
    '04049FCFB4080473CFB408018FCFB408097BCFB40806EFC7D40406BFC02107C7D404045FCFB408045FCFB408016FCFB4' +
    '080817CFB40C06FF7FC7D4040723C0741003C7D404041FCFB4080417CFB408001FCFB408083FCFB4080727C7D40207C0' +
    'F84103C7D40402DFCFB408042FCFB408003FCFB4080879CFB408073FC3E704097FC1F20104C7D404031FCFB40802B7CF' +
    'B408004FCFB408088FC7D40209C3E704083FC1F20103C7D40201CFB40802DFCFB408006FCFB40808BFC7D404099FC3E7' +
    '0205C1F202003FC7D40401C3CFB4080319CFB408008FCFB40C05FF7FC7D404096FC3E704057FC3E704047FC7D404015F' +
    'CFB408032FDF800807CFB40805DFC7D404081FC3E704072FC3E70402BFC7D404000FCFB408035FCFB40809D7CFB40805' +
    'C9C7D404087BC1F202097FC3E70203C7D404006BCFB40C01FF7FCFB40809B7CFB408058FC7D40208C1F20105C3E70401' +
    'BFC7D40200CFB40801CFCFB408098FCFB4080567C7D40405DFC1F20107C3E704003FCFB408049FCFB40801C1CFB40809' +
    '87CFB40806DFC7D404059FC0F84105C7D40204CFB4080477CFB4080187CFB4080977CFB40806C7C7D40406DFC0741007' +
    'C7D4040473CFB408044FCFB408015FCFB408082FCFB408071FC7D40206C02103C7D404040FCFB408043FCFB4080027CF' +
    'B408084FCFB4080723C7D404073FC0F84104C7D40402BFCFB408041FCFB408000FCFB408085FCFB408073BC3E70409BF' +
    'C0F84100C7D404031BCFB40802CFCFB408005FCFB408087FCFB40407C3E704081FC1F20102C7D40203CFB40802EFCFB4' +
    '08006BCFB408089FC7D40409BFC3E70208C1F202017FC7D40401CFCFB40C02FF7FCFB4080083CFB408067FC7D404097F' +
    'C3E70405BFC3E70204C7D404018FCFB408031FCFB40400CFB40805E3C7D404082FC3E70206C3E704041FC7D404001FCF' +
    'B408033FCFB40809DFCFB40805CBC7D404085FC1F20109C3E704031FC7D404005FCFB408027FCFB40809BFCFB40805BF' +
    'C7D404089FC1F20108C3E70401CFC7D404008FCFB40801DBCFB40809AFCFB408056FC7D40405EFC1F20106C3E704001F' +
    'CFB40804AFCFB40801C3CFB408097FCFB4080587C7D40405BFC0F84108FFD9';

(* the test pattern of the codestreams: component C at (X, Y) *)
function Pat(X, Y, C, Modulo: Integer): Integer;
begin
  Result := (X * (13 + 7 * C) + Y * (5 + 11 * C) + ((X * Y) shr (2 + C))) mod Modulo;
end;

function DecodeHex(const S: string; out Img: TJpxImage; const Msg: string): Boolean;
begin
  Img := nil;
  try
    Img := JpxDecode(HexBytes(S));
  except
    on E: Exception do
    begin
      Check(False, Msg + ': ' + E.ClassName + ': ' + E.Message);
      Img := nil;
    end;
  end;
  Result := Img <> nil;
end;

(* the image is the W x H x N pattern *)
procedure CheckPattern(const S: string; W, H, N: Integer; const Msg: string);
var
  Img: TJpxImage;
  X, Y, C, Bad: Integer;
begin
  if not DecodeHex(S, Img, Msg) then Exit;
  try
    Check((Img.Width = W) and (Img.Height = H) and (Img.NComp = N),
      Format('%s: %d x %d x %d', [Msg, Img.Width, Img.Height, Img.NComp]));
    if Length(Img.Data) < W * H * N then Exit;
    Bad := 0;
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        for C := 0 to N - 1 do
          if Img.Data[(Y * W + X) * N + C] <> Pat(X, Y, C, 256) then Inc(Bad);
    Check(Bad = 0, Format('%s: %d samples differ', [Msg, Bad]));
  finally
    Img.Free;
  end;
end;

procedure TestJpxFeatures;
const
  (* cdef.jp2: straight R G B, A of the six columns *)
  CdA: array[0..5] of Integer = (255, 0, 128, 64, 200, 30);
var
  Img: TJpxImage;
  X, Y, C, Bad, E, V, Ix: Integer;
  Want: array[0..3] of Integer;
begin
  WriteLn('-- JPEG 2000: POC, PPM, PPT, RGN');
  CheckPattern(J2kPoc, 24, 16, 3, 'POC');
  CheckPattern(J2kPpm, 24, 16, 3, 'PPM');
  CheckPattern(J2kPpt, 24, 16, 3, 'PPT');
  CheckPattern(J2kRoi, 12, 10, 1, 'RGN');
  WriteLn('-- JPEG 2000: cdef, deep palette, 260 components');
  if DecodeHex(Jp2Cdef, Img, 'cdef') then
  try
    Check((Img.NComp = 4) and (Img.AlphaChannel = 3) and Img.AlphaPremultiplied,
      Format('cdef: %d channels, opacity %d', [Img.NComp, Img.AlphaChannel]));
    Bad := 0;
    if Length(Img.Data) >= 6 * 4 * 4 then
      for Y := 0 to 3 do
        for X := 0 to 5 do
          for C := 0 to 3 do
          begin
            (* the stored (premultiplied) values, in R G B A order *)
            if C = 3 then V := CdA[X]
            else V := (Pat(X, Y, C, 256) * CdA[X] + 127) div 255;
            if Img.Data[(Y * 6 + X) * 4 + C] <> V then Inc(Bad);
          end;
    Check(Bad = 0, Format('cdef: %d samples differ', [Bad]));
  finally
    Img.Free;
  end;
  if DecodeHex(Jp2Pal16, Img, 'pclr') then
  try
    Check((Img.NComp = 4) and Img.HasPalette, Format('pclr: %d channels', [Img.NComp]));
    Bad := 0;
    if Length(Img.Data) >= 8 * 6 * 4 then
      for Y := 0 to 5 do
        for X := 0 to 7 do
        begin
          E := Pat(X, Y, 0, 1024) mod 40;
          Want[0] := ((E * 1709) mod 65536) shr 8;
          Want[1] := ((E * 977 + 5) mod 65536) shr 8;
          Want[2] := ((65535 - E * 61) mod 65536) shr 8;
          Want[3] := ((E mod 16) * 255 + 7) div 15;
          for C := 0 to 3 do
            if Img.Data[(Y * 8 + X) * 4 + C] <> Want[C] then Inc(Bad);
        end;
    Check(Bad = 0, Format('pclr 16-bit entries: %d samples differ', [Bad]));
  finally
    Img.Free;
  end;
  (* the palette's indices kept (an Indexed colour space) *)
  try
    Img := JpxDecodeEx(HexBytes(Jp2Pal16), False, False);
    try
      Bad := 0;
      if Length(Img.Data) >= 8 * 6 * Img.NComp then
        for Y := 0 to 5 do
          for X := 0 to 7 do
          begin
            Ix := (Y * 8 + X) * Img.NComp;
            if Img.Data[Ix] <> Pat(X, Y, 0, 1024) mod 40 then Inc(Bad);
          end
      else
        Bad := -1;
      Check(Bad = 0, Format('pclr indices kept: %d differ', [Bad]));
    finally
      Img.Free;
    end;
  except
    on Ex: Exception do Check(False, 'pclr indices: ' + Ex.Message);
  end;
  if DecodeHex(J2kC260, Img, '260 components') then
  try
    Check(Img.NComp = 260, Format('260 components: %d', [Img.NComp]));
    Bad := 0;
    if Length(Img.Data) >= 260 then
      for C := 0 to 259 do
        if Img.Data[C] <> (C * 37 + 11) mod 256 then Inc(Bad);
    Check(Bad = 0, Format('260 components: %d differ', [Bad]));
  finally
    Img.Free;
  end;
end;

(* the same samples with code-blocks decoded by four threads; damaged
   data raise EJpx only *)
procedure TestJpxParallel;
const
  Streams: array[0..3] of string = (J2kPoc, J2kPpm, J2kPpt, J2kRoi);
var
  A, B: TJpxImage;
  I, J, K, Raised, Other: Integer;
  D, E: TBytes;
  Same: Boolean;
begin
  WriteLn('-- JPEG 2000: parallel decoding, damaged data');
  for I := 0 to High(Streams) do
  begin
    D := HexBytes(Streams[I]);
    HiParallelInstall(1);
    A := JpxDecode(D);
    HiParallelInstall(4);
    try
      B := JpxDecode(D);
      try
        Same := (Length(A.Data) = Length(B.Data)) and (Length(A.Data) > 0) and
          CompareMem(@A.Data[0], @B.Data[0], Length(A.Data));
        Check(Same, Format('stream %d: the same with 4 threads', [I]));
      finally
        B.Free;
      end;
    finally
      A.Free;
      HiParallelInstall(1);
    end;
  end;
  Raised := 0;
  Other := 0;
  for I := 0 to High(Streams) do
  begin
    D := HexBytes(Streams[I]);
    for J := 1 to 150 do
    begin
      E := Copy(D, 0, Length(D));
      if J mod 5 = 0 then SetLength(E, (Length(D) * J) div 151)
      else
        for K := 0 to J mod 4 do
          E[(J * 131 + K * 977 + I * 17) mod Length(E)] := (J * 91 + K * 37) and $FF;
      if J mod 2 = 0 then HiParallelInstall(4) else HiParallelInstall(1);
      try
        A := JpxDecode(E);
        A.Free;
      except
        on Ex: EJpx do Inc(Raised);
        on Ex: Exception do
        begin
          Inc(Other);
          if Other <= 3 then WriteLn('   damaged data: ', Ex.ClassName, ': ', Ex.Message);
        end;
      end;
    end;
  end;
  HiParallelInstall(1);
  Check(Other = 0, Format('damaged data: %d errors other than EJpx', [Other]));
  Check(Raised > 0, 'damaged data are reported');
end;

(* /SMaskInData: the opacity of the data, premultiplied colour divided *)
procedure TestSMaskInData;
var
  B: TPdfBuilder;
  G, I, Smi: Integer;
  Doc, D: TBytes;
  R: TRaster;
  S: string;
  P: TPixel;
begin
  WriteLn('-- JPEG 2000 opacity in pages (/SMaskInData)');
  D := HexBytes(Jp2Cdef);
  S := '';
  for I := 0 to High(D) do S := S + Chr(D[I]);
  for Smi := 0 to 2 do
  begin
    B := TPdfBuilder.Create;
    try
      G := B.AddStream(Format('/Type /XObject /Subtype /Image /Width 6 /Height 4 /BitsPerComponent 8 ' +
        '/ColorSpace /DeviceRGB /SMaskInData %d /Filter /JPXDecode', [Smi]), S);
      Doc := B.Build(['q 60 0 0 40 20 30 cm /Im Do Q'], ['<< /XObject << /Im ' + IntToStr(G) + ' 0 R >> >>'],
        [''], 100, 100);
    finally
      B.Free;
    end;
    R := RenderOne(Doc);
    try
      (* column 4 (x 60..70), row 0 (y 30..40): straight (52, 80, 108),
         opacity 200, premultiplied (41, 63, 85) *)
      P := At(R, 65, 35);
      case Smi of
        0: Check(PxNear(P, 41, 63, 85, 2), '/SMaskInData 0: the samples, opaque: ' + PxStr(P));
      else
        Check(PxNear(P, 96, 118, 140, 3), Format('/SMaskInData %d: straight colour over white: %s',
          [Smi, PxStr(P)]));
      end;
      (* column 1: opacity 0 *)
      if Smi > 0 then
        Check(PxNear(At(R, 35, 35), 255, 255, 255, 1), 'transparent column: ' + PxStr(At(R, 35, 35)));
    finally
      R.Free;
    end;
  end;
end;

(* ------------------------------------------------------ groups *)

const
  GoldCS = '[/Separation /Gold /DeviceCMYK << /FunctionType 2 /Domain [0 1] /C0 [0 0 0 0] ' +
    '/C1 [0 0.3 0.9 0.1] /N 1 >>]';
  BackOps = '/N gs 0.3 0.2 0.1 0.25 k 0 0 100 100 re f /OPa gs /Gd cs 0.5 scn 0 0 100 100 re f /N gs ';
  PageGS = '/N << /BM /Normal /OP false /op false >> /OPa << /op true /OP true >> ';

function GroupForm(B: TPdfBuilder; const Content, GS, GroupExtra: string): Integer;
begin
  Result := B.AddStream('/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency ' +
    GroupExtra + ' >> /Resources << /ColorSpace << /Gd ' + GoldCS + ' >> /ExtGState << ' + GS + ' >> >>',
    Content);
end;

procedure CheckInks(const P: TInkPage; X, Y: Integer; const Want: array of Integer; const Msg: string);
const
  Nm: array[0..4] of string = ('C', 'M', 'Y', 'K', 'Gold');
var
  I: Integer;
begin
  for I := 0 to High(Want) do CheckInk(P, X, Y, Nm[I], Want[I], Msg);
end;

procedure TestNonIsolated;
var
  B: TPdfBuilder;
  G: Integer;
  Doc: TBytes;
  P: TInkPage;
  R: TRaster;
begin
  WriteLn('-- non-isolated groups');
  (* a non-isolated group (Multiply, 70 %): a Normal fill at 60 % over its
     top, a Multiply fill at 80 % over its bottom, over CMYK and a spot *)
  B := TPdfBuilder.Create;
  try
    G := GroupForm(B, '/E0 gs 0.6 0.1 0 0.2 k 2 40 21 60 re f /E1 gs 0.1 0.7 0.5 0 k 2 0 21 60 re f',
      '/E0 << /BM /Normal /ca 0.6 >> /E1 << /BM /Multiply /ca 0.8 >>', '');
    Doc := B.Build([BackOps + '/G0 gs /F0 Do'], ['<< /ColorSpace << /Gd ' + GoldCS + ' >> /ExtGState << ' +
      PageGS + '/G0 << /BM /Multiply /ca 0.7 >> >> /XObject << /F0 ' + IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    CheckInks(P, 12, 20, [121, 60, 26, 80, 128], 'first fill');
    CheckInks(P, 12, 50, [139, 137, 92, 91, 142], 'both fills');
    CheckInks(P, 12, 80, [113, 138, 96, 91, 163], 'Multiply fill');
    CheckInks(P, 50, 50, [77, 51, 26, 64, 128], 'outside');
  finally
    FreeInks(P);
  end;
  (* a non-isolated knockout group (Multiply, 80 %) *)
  B := TPdfBuilder.Create;
  try
    G := GroupForm(B, '/E0 gs 0.6 0.3 0 0.1 k 0 30 70 70 re f /E1 gs 0 0.5 0.6 0.2 k 30 0 70 70 re f',
      '/E0 << /BM /Normal /ca 0.7 >> /E1 << /BM /Multiply /ca 0.6 >>', '/K true');
    Doc := B.Build([BackOps + '/GK gs /K Do'], ['<< /ColorSpace << /Gd ' + GoldCS + ' >> /ExtGState << ' +
      PageGS + '/GK << /BM /Multiply /ca 0.8 >> >> /XObject << /K ' + IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  P := RenderInks(Doc);
  try
    CheckInks(P, 15, 15, [136, 85, 25, 74, 128], 'knockout: first fill');
    CheckInks(P, 50, 50, [102, 110, 96, 100, 158], 'knockout: the second fill knocks out the first');
    CheckInks(P, 85, 85, [102, 110, 96, 100, 158], 'knockout: second fill alone');
  finally
    FreeInks(P);
  end;
  (* RGB: a Multiply fill inside a non-isolated Screen group blends with
     the backdrop: Screen(Cb, Cb x Cs) = (0.832, 0.696, 0.64), not
     Screen(Cb, Cs) as an isolated group would give *)
  B := TPdfBuilder.Create;
  try
    G := B.AddStream('/Type /XObject /Subtype /Form /BBox [0 0 100 100] /Group << /S /Transparency >> ' +
      '/Resources << /ExtGState << /M << /BM /Multiply >> >> >>', '/M gs 0.2 0.4 1 rg 20 20 60 60 re f');
    Doc := B.Build(['0.8 0.6 0.4 rg 0 0 100 100 re f /S gs /F Do'], ['<< /ExtGState << /S << /BM /Screen >> >> ' +
      '/XObject << /F ' + IntToStr(G) + ' 0 R >> >>'], [''], 100, 100);
  finally
    B.Free;
  end;
  R := RenderOne(Doc);
  try
    Check(PxNear(At(R, 50, 50), 212, 177, 163, 2), 'RGB non-isolated Screen group: ' + PxStr(At(R, 50, 50)));
    Check(PxNear(At(R, 5, 5), 204, 153, 102, 1), 'RGB backdrop: ' + PxStr(At(R, 5, 5)));
  finally
    R.Free;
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
  Dir := WorkDir + 'fx18' + PathDelim;
  if not FileExists(Dir + 'manifest.txt') then
  begin
    if ScriptPath = '' then ScriptPath := FindScript;
    if (ScriptPath <> '') and ToolExists('python3') then
      RunPython(ScriptPath, Dir);
  end;
  if not FileExists(Dir + 'manifest.txt') then
  begin
    WriteLn('   (skipped: TestPdf18_fixtures.py or python3 not found)');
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
  else WorkDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'pdf18test' + PathDelim;
  ForceDirectories(WorkDir);
  if ParamCount >= 2 then ScriptPath := ParamStr(2) else ScriptPath := '';
  try
    TestJpxFeatures;
    TestJpxParallel;
    TestSMaskInData;
    TestNonIsolated;
    TestFixtures;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('  FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPdf18: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
