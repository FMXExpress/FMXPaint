program TestJpx19;

(*
  FMXPaint - jpx19 tests: the CPU count of ImgHiPar (FPC on Unix reads it
  itself: affinity, online CPUs, cgroup quota), the FMXPAINT_THREADS
  variable; the JPEG 2000 decoder's faster tier 1 / wavelet transform on
  the coding modes they specialise (bypass, termination on each pass,
  reset, vertically causal contexts, predictable termination,
  segmentation symbols, code-blocks cut by the image edge and by a short
  last stripe, 5-3 and 9-7) with 1 and 4 threads; JPX (ISO 15444-2
  Annex M) boxes: the 'jpx ' brand, rreq, colour specifications by
  precedence (enumerated, ICC), a compositing layer's colour, unknown
  boxes, and EJpx for the Part 2 / Part 15 codestream features the
  decoder does not do (ImgPdfJpx; jpx20: with the MCT, CAP markers and
  the HT flags now read); the JPX colour space's channel count
  for a page image without /ColorSpace (ImgPdf).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestJpx19.dpr
  Run:
    TestJpx19
  (the FMXPAINT_THREADS and affinity checks start the program again
  with --child; FPC on Linux only, taskset optional)
  The codestreams below were written by OpenJPEG 2.5 (opj_compress) from
  the pattern Pat: J2kGrey 37 x 23 grey, lossless, all six code-block
  modes (-M 63), 16 x 16 code-blocks, 2 levels; J2kRgb9 21 x 19 RGB, 9-7
  irreversible, bypass + reset + causal (-M 11), 8 x 8 code-blocks, 1
  level (its FNV-1a hash is the pdf18 decoder's output, within 1 of
  OpenJPEG's). The JPX files are built here around J2kGrey.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgPdf, ImgPdfJpx, ImgHiPar
  {$IFDEF FPC}, Process{$ENDIF};

type
  TJxStrArr = array of string;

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

function HexBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do Result[I] := StrToInt('$' + Copy(S, I * 2 + 1, 2));
end;

function Pat(X, Y, C, Modulo: Integer): Integer;
begin
  Result := (X * (13 + 7 * C) + Y * (5 + 11 * C) + ((X * Y) shr (2 + C))) mod Modulo;
end;

function Fnv(const B: TBytes): Cardinal;
var
  I: Integer;
begin
  Result := 2166136261;
  for I := 0 to High(B) do Result := (Result xor B[I]) * 16777619;
end;

(* ------------------------------------------------------ CPU count *)

{$IFDEF FPC}{$IFDEF LINUX}
(* runs Exe with Args (and the extra environment variable Env, if any);
   its output, '' when it can't be started *)
function RunOut(const Exe: string; const Args: TJxStrArr; const Env: string): string;
var
  P: TProcess;
  I: Integer;
  L: TStringList;
begin
  Result := '';
  P := TProcess.Create(nil);
  L := TStringList.Create;
  try
    P.Executable := Exe;
    for I := 0 to High(Args) do P.Parameters.Add(Args[I]);
    if Env <> '' then
    begin
      for I := 1 to GetEnvironmentVariableCount do
        if Pos('FMXPAINT_THREADS=', GetEnvironmentString(I)) <> 1 then
          P.Environment.Add(GetEnvironmentString(I));
      P.Environment.Add(Env);
    end;
    P.Options := [poUsePipes, poWaitOnExit, poStderrToOutPut];
    try
      P.Execute;
      L.LoadFromStream(P.Output);
      Result := Trim(L.Text);
    except
      Result := '';
    end;
  finally
    L.Free;
    P.Free;
  end;
end;

function Args1(const A: string): TJxStrArr;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := A;
end;

function FindTool(const Name: string): string;
begin
  Result := ExeSearch(Name, GetEnvironmentVariable('PATH'));
end;
{$ENDIF}{$ENDIF}

procedure TestCpuCount;
var
  N: Integer;
  {$IFDEF FPC}{$IFDEF LINUX}
  S, Tool: string;
  A: TJxStrArr;
  {$ENDIF}{$ENDIF}
begin
  WriteLn('-- ImgHiPar: CPU count, FMXPAINT_THREADS');
  N := HiCpuCount;
  Check((N >= 1) and (N <= 1024), Format('HiCpuCount = %d', [N]));
  Check(HiCpuCount = N, 'HiCpuCount is stable');
  Check(HiThreadSupport, 'thread support (cthreads)');
  {$IFNDEF FPC}
  Check(N = TThread.ProcessorCount, Format('HiCpuCount %d = TThread.ProcessorCount %d',
    [N, TThread.ProcessorCount]));
  {$ENDIF}
  {$IFDEF FPC}{$IFDEF LINUX}
  (* nproc counts the affinity mask; a cgroup quota can only lower ours *)
  Tool := FindTool('nproc');
  if Tool <> '' then
  begin
    S := RunOut(Tool, nil, '');
    Check((StrToIntDef(S, 0) >= N), Format('HiCpuCount %d <= nproc %s', [N, S]));
  end
  else
    WriteLn('  (no nproc: skipped)');
  S := RunOut(ParamStr(0), Args1('--child'), 'FMXPAINT_THREADS=3');
  Check(Pos('threads 3 runner 1', S) > 0, 'FMXPAINT_THREADS=3: ' + S);
  S := RunOut(ParamStr(0), Args1('--child'), 'FMXPAINT_THREADS=1');
  Check(Pos('threads 1 runner 0', S) > 0, 'FMXPAINT_THREADS=1: ' + S);
  S := RunOut(ParamStr(0), Args1('--child'), 'FMXPAINT_THREADS=x');
  Check(Pos('threads 0 runner 0', S) > 0, 'FMXPAINT_THREADS=x (ignored): ' + S);
  Tool := FindTool('taskset');
  if Tool <> '' then
  begin
    SetLength(A, 4);
    A[0] := '-c';
    A[1] := '0';
    A[2] := ParamStr(0);
    A[3] := '--child';
    S := RunOut(Tool, A, '');
    Check(Pos('cpus 1 ', S) = 1, 'taskset -c 0: ' + S);
    if N >= 2 then
    begin
      A[1] := '0,1';
      S := RunOut(Tool, A, '');
      Check(Pos('cpus 2 ', S) = 1, 'taskset -c 0,1: ' + S);
    end;
  end
  else
    WriteLn('  (no taskset: affinity skipped)');
  {$ENDIF}{$ENDIF}
end;

(* ------------------------------------------------------ JPEG 2000 *)

const
  J2kGrey =
    'FF4FFF510029000000000025000000170000000000000000000000250000001700000000000000000001070101FF5200' +
    '0C00000001000202023F01FF5C000A4040484850484850FF640025000143726561746564206279204F70656E4A504547' +
    '2076657273696F6E20322E352E30FF90000A0000000002EB0001FF93DF84B426C82AC24E24E23023021208363C7FCD2F' +
    '0B7A417B3A17FB864C3FC9BDB66D8AA26F84097A1360B6C8BA8F8FD93EC845A7128CB6116A6BE99313D2ADC5B6EE2A5E' +
    'AA9D6E02822AB62A00225CF4DA441ACAB6D5001076F42CDA656AB6CFC1A14D18CC6632E154CFC0898CCCD665D2F158C7' +
    'E0B0E8CC6642E170C840247835EEE6427EB82F195891F2602D546675C3A06F5BD6AE503EB31A0000125DA18A8B0141A3' +
    '18678125500340DA2E35330D500603E380E26C4A503F0A1600D019C4661156306E2478AF390190DDA989CF4D1756C361' +
    '0DDC1A244CD505D2E8F70083DC7EE09C4A555003839549942B8B962A50060A50D347DDFD025033648809D3808FCCAC34' +
    '1EB229E4D7C891ED7198C2869555A12E29A401AE54F7030033258C6A172A50004002BEA7AA0250060005F3E5ABB15024' +
    '8F0F2AB5F5B1509AE7F0A584D0C5D0E186186186186FB4D128924A251289C7EDAE489CCC885D85D85D87F6A225124948' +
    'A45238FE15C91908908BA0BA0BA0BA0FF0325124928944A251203F07CBED3A790181A15C0359E499AB70D2BE35930D5F' +
    'C53279EAEE894B12AADFE877D987CE38971AAE000000000000002A00000000000AB6000000000000002A00000000000A' +
    'B6000000000000002A00000000000AB6000000000000002A00000000000AB605243B82303453068C44A7A39D4A001500' +
    '4A0015004A0015004A3D4E963ECF96ABCA156AA45BD49A116EE3352A72BD9AFDD8A6A8EA81CD8C8F2854A39718F6A9E4' +
    'A4C9DD0000000000000A000000000000DD0000000000000A000000000000DD0000000000000A000000000000DD051F3A' +
    'F5813234591C7B4777A89F5300020015530002001553000200155338FF2BA148A28FD180CA638EB754CB5BA1A04DDC20' +
    '0099AA23A97BA8B9A97B95B90000000000000100000001B90000000000000100000001B90000000000000100000001B9' +
    '0000000000000100000001B902764F3EC66E89A5924EA5584E002A024E002A024E002A024E002A024EFFD9';
  J2kRgb9 =
    'FF4FFF51002F000000000015000000130000000000000000000000150000001300000000000000000003070101070101' +
    '070101FF52000C00000001010101010B00FF5C000B42482457D357D35762FF640025000143726561746564206279204F' +
    '70656E4A5045472076657273696F6E20322E352E30FF90000A00000000061E0001FF93E7F04D2A54A85FC07223488D7F' +
    '01648D12257DA1050A14111E9411B88D2731CC4BC2483B8FA08677CC1C715C57CE2E077A39196ABC0245BEE2F7C8375F' +
    '54C11215E80C013D25FF7FC6EA0CAAB09885BD2AFF7F2DA8B34355D5825B2AFF7F014028295434904AFF7F2315D53713' +
    'BE5A280081A8668CA941259BAAFF7F6A9028FF7FD0CA3E2AFF7FC22633FF7F1BEC8D84216D101DC2D19F4E4DFF7FF8DE' +
    'AAFF7FFA8AFF7F893FFF7F0ED27064CEFF7FC5FF7FBDFF7FE7F04D2A54285FC07224468D7F0146891A253EA0A2850027' +
    'EC2A06C1D11A292CA55C333D35EA9D55ED3D1EDF37768B40EE5531E5430A079184F8197D717B08E91913F80F32D5FF7F' +
    '94332D031F9A528D2AFF7FA9FCA5D1474355E6FF7F8FA8705186825AAFFF7F07D6467B1110BAD5C65E39ACDD3F497031' +
    '8AFF7FF8E4ECEAFF7FCFE0B0FF7F1A4A18FF7F0558669A101B9D58D04F9C0A2AFF7F74B1FF7FE71EAAFF7FDACDFF7F0B' +
    '1DF677E03DFF7FB5FF7FE7F0432A54285FC06A24488D7F01248912253EA082850036ACDACBD052A9FC0F89B4A2824EA4' +
    '8B3D2F635913CF56985FBAE04E60F5585F1E5D5C1DBC5307B7972AFF7FF560710A8123154A2AFF7F97571C062708D0B9' +
    'FF7F033061CE2196C1C3FF7F187F436130BA54445EAF18C38288A1EA2AFF7F81D6712AFF7FF942432AFF7F96041DFF7F' +
    '219253A1160AE3863FD54CFF7FAF70FF7FB2DBFF7F4D85FF7F106D75B6E0FF7FCDFF7FE1FB4E4A952AFA849A35FB441A' +
    '346A1F08783F521932AF9C822FD4185128F843C3F69CA32657ED10489129F386250F84204AA523519D7E39D3C2FD4785' +
    'A6FB8CB58F4921C2D4D2801B817F073F45A8FDBF3C8B4B413501DF1B5C082088534BC06AFF7F891ED3BEA1CDF8476AFF' +
    '7F1603899A09C10EA61A27212AFF7FA69BD5FF7F217155AA5BF9F82F06432AFF7FE883A5FF7FF3CD55FF7F0DD7BF30F4' +
    'D15BA0CC6B6CAAAC05B02C387638F0F7FD307B59F71E20B3547ABB2FD71F3F4F3B9435C583AB824ACF455D931036EA0B' +
    'D44AFF7F0810432E3A63CF0AC40BE80AD4DA67ED6D43BBD5FF7F14B760F3607F12FF7FC2AAFF7F0BAA2F28321916BF80' +
    '2F3AEEFF25B814EA99926D5E16AD8846D2AD6F4DA5851EF96A9715574918D02A9F3408AD8F7FFF14AE2A7F25BD110C20' +
    '6B4054CAFF7F19C1ABC9303DB4BCC3A6FF7F6A86FF7F2A99FF7F037E90B0E1BFF6D5FF7F0C1FE17D48A4CABEA164897E' +
    'D1068D12BEA08285617D48A4CAFDA2D122457D41890ABEA0428561FB50C9952AFA849A257D41450A9F3821404B4683E4' +
    '5FC1ABE8FB3D9435C5E155246875C931D438391A5B8C827D2DD467B11B134A54D15D8BF2C6964A7F8AB3EF604BE344D7' +
    '15FF7F12D33B3BBD95027FACF8BF182EFF7F0A23FF7F1E9B6CA51E905357D68965FF7FE38A95FF7F22DEFF7F0FD9FF7F' +
    '65FF7F55FF7F31A0C091E4E9B38E29A5174F65F3D114481C63301B9855907CCF1754744B3FF0027F2AF033D5E94A322A' +
    '257F9743D9243ADF139495FF7F20ECE104F3979E4A2133054B1BCB05FF7F714BB255FF7FDE8070D5FF7F038F07E985C7' +
    'FE15FF7F18FF7F0D7B4AFF7F4AFF7F1A5BBFAF3057F847328DF3EAA8E7F519294B7CC373497BF37D4B0128998511949B' +
    '4AABC2873530569A3F7F0E7BB7EA0FE74DDDD5FF7F08266B328414A295AAFF7F150008DFE349711AE1D4E78AFF7F1D73' +
    'FF7F03899C1DFA38FF7F8BFF7F0C1BD5FF7FE1FB4D499326FA851A25FB4412346A1F08783F51E9527F50C448AF9C30A8' +
    'F842C1FA924993FA851225FA8292250E82576034659FBD3FEF5CF3416CE9B18B36EED66C9400BE9CB4930F6D81525A9B' +
    '204A28457F129FFD83D2D492CA887FF82C15127E8A5017357F07E4F6F9BDD17378EA034CB9AAFF7F18C0FF7F1B5E987E' +
    '4491DB72005FFF7FEF3122FF7F6C5C2AFF7F10683F31A0D36AB93D40C9AF183E7992B50551088C546E423F7E792C7CC9' +
    '5A5B77427A2F4433164D1264FF7F6B3884BC370E297235CF09E5B1406B68942FB27D0B57D810C2AAFF7F2596F315FF7F' +
    '14CDF481AF1F0FFF7F0DCA246D7E37D65AD563CE533A25FCDF2230C0A3E7A7A67EB46C45549897DF9359306F6BE10F49' +
    '21ECCD1E5A69A5257F1856582564694EC98A7F0F94104EA299A2D4CBD344D2FF7F1F71FF7F13CDD9563FD815FF7F90AA' +
    'FF7F0AFFD9';
  J2kRgb9Hash = $257D84FA;

function Decode(const B: TBytes; out Img: TJpxImage; const Msg: string): Boolean;
begin
  Img := nil;
  try
    Img := JpxDecode(B);
  except
    on E: Exception do
    begin
      Check(False, Msg + ': ' + E.ClassName + ': ' + E.Message);
      Img := nil;
    end;
  end;
  Result := Img <> nil;
end;

(* the grey pattern of J2kGrey in Img *)
function GreyOk(Img: TJpxImage): Boolean;
var
  X, Y: Integer;
begin
  Result := (Img.Width = 37) and (Img.Height = 23) and (Img.NComp = 1) and (Length(Img.Data) = 37 * 23);
  if Result then
    for Y := 0 to 22 do
      for X := 0 to 36 do
        if Img.Data[Y * 37 + X] <> Pat(X, Y, 0, 256) then Result := False;
end;

procedure CheckDecoders(const Label_: string);
var
  Img: TJpxImage;
  X, Y, C, Worst: Integer;
begin
  if Decode(HexBytes(J2kGrey), Img, Label_ + ' grey') then
  try
    Check(GreyOk(Img), Label_ + ': grey 5-3, all code-block modes: the pattern');
  finally
    Img.Free;
  end;
  if Decode(HexBytes(J2kRgb9), Img, Label_ + ' rgb') then
  try
    Check((Img.Width = 21) and (Img.Height = 19) and (Img.NComp = 3), Label_ + ': rgb 9-7 size');
    Worst := 0;
    if Length(Img.Data) = 21 * 19 * 3 then
      for Y := 0 to 18 do
        for X := 0 to 20 do
          for C := 0 to 2 do
            Worst := Max(Worst, Abs(Img.Data[(Y * 21 + X) * 3 + C] - Pat(X, Y, C, 256)));
    Check(Worst <= 3, Format('%s: rgb 9-7 within %d of the pattern', [Label_, Worst]));
    Check(Fnv(Img.Data) = J2kRgb9Hash, Format('%s: rgb 9-7 hash %.8x (pdf18: %.8x)',
      [Label_, Fnv(Img.Data), Cardinal(J2kRgb9Hash)]));
  finally
    Img.Free;
  end;
end;

procedure TestTier1;
var
  SavedPar: THiParallelProc;
  SavedN: Integer;
begin
  WriteLn('-- JPEG 2000: tier 1 / wavelet fast paths, 1 and 4 threads');
  SavedPar := HiParallel;
  SavedN := HiParallelThreads;
  HiParallelInstall(1);
  CheckDecoders('1 thread');
  HiParallel := HiThreadRunner;
  HiParallelThreads := 4;
  CheckDecoders('4 threads');
  HiParallel := SavedPar;
  HiParallelThreads := SavedN;
end;

(* ------------------------------------------------------ JPX boxes *)

function BE32(V: Cardinal): string;
begin
  Result := Chr(V shr 24) + Chr((V shr 16) and $FF) + Chr((V shr 8) and $FF) + Chr(V and $FF);
end;

function Box(const Typ, Payload: string): string;
begin
  Result := BE32(8 + Length(Payload)) + Typ + Payload;
end;

function StrToB(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S));
  for I := 1 to Length(S) do Result[I - 1] := Ord(S[I]);
end;

function BToStr(const B: TBytes): string;
var
  I: Integer;
begin
  SetLength(Result, Length(B));
  for I := 0 to High(B) do Result[I + 1] := Chr(B[I]);
end;

function Ftyp(const Brand, Compat: string): string;
begin
  Result := Box('ftyp', Brand + BE32(0) + Compat);
end;

function Ihdr: string;
begin
  (* 23 x 37, 1 component, 8 bits, JPEG 2000, no unknown space / IPR *)
  Result := Box('ihdr', BE32(23) + BE32(37) + #0#1 + #7 + #7 + #0 + #0);
end;

function ColrEnum(Prec: Integer; Cs: Cardinal): string;
begin
  Result := Box('colr', #1 + Chr(Prec and $FF) + #0 + BE32(Cs));
end;

(* an ICC profile's 128-byte header with the colour space Space *)
function ColrIcc(Meth, Prec: Integer; const Space: string): string;
var
  H: string;
begin
  H := BE32(128) + 'none' + BE32($02100000) + 'mntr' + Space + 'XYZ ';
  while Length(H) < 128 do H := H + #0;
  Result := Box('colr', Chr(Meth) + Chr(Prec and $FF) + #0 + H);
end;

function Sig: string;
begin
  Result := Box('jP  ', #13#10#$87#10);
end;

function Jpx(const Body: string): TBytes;
begin
  Result := StrToB(Sig + Body);
end;

(* the codestream with Ins inserted at Pos (0-based) *)
function CsInsert(Pos: Integer; const Ins: string): TBytes;
var
  S: string;
begin
  S := BToStr(HexBytes(J2kGrey));
  Insert(Ins, S, Pos + 1);
  Result := StrToB(S);
end;

(* the offset of marker Code in the main header *)
function MarkerAt(const B: TBytes; Code: Integer): Integer;
var
  P: Integer;
begin
  Result := -1;
  P := 2;
  while P + 4 <= Length(B) do
  begin
    if (B[P] shl 8) or B[P + 1] = Code then
    begin
      Result := P;
      Exit;
    end;
    if (B[P] shl 8) or B[P + 1] = $FF90 then Exit;
    Inc(P, 2 + ((B[P + 2] shl 8) or B[P + 3]));
  end;
end;

procedure ExpectJpxFail(const B: TBytes; const Part, Msg: string);
var
  Img: TJpxImage;
  Got: string;
begin
  Got := '';
  Img := nil;
  try
    Img := JpxDecode(B);
  except
    on E: EJpx do Got := E.Message;
    on E: Exception do Got := E.ClassName + ': ' + E.Message;
  end;
  Img.Free;
  Check((Got <> '') and (Pos(Part, Got) > 0), Msg + ': EJpx "' + Got + '"');
end;

procedure CheckColr(const B: TBytes; Want: Integer; const Msg: string);
var
  Img: TJpxImage;
begin
  if Decode(B, Img, Msg) then
  try
    Check(GreyOk(Img), Msg + ': the pattern');
    Check(Img.ColorSpace = Want, Format('%s: colour space %d, expected %d', [Msg, Img.ColorSpace, Want]));
  finally
    Img.Free;
  end;
end;

procedure TestJpxBoxes;
var
  Cs, Jp2c, Rreq: string;
  B: TBytes;
  P: Integer;
  N, W, H: Integer;
  Smp, Alpha: TBytes;
  Err: string;
begin
  WriteLn('-- JPX boxes');
  Cs := BToStr(HexBytes(J2kGrey));
  Jp2c := Box('jp2c', Cs);
  (* rreq: mask length 1, one standard feature (18: no opacity), no vendor
     features *)
  Rreq := Box('rreq', #1#$80#$80 + #0#1 + #0#18 + #$80 + #0#0);
  CheckColr(Jpx(Ftyp('jp2 ', 'jp2 ') + Box('jp2h', Ihdr + ColrEnum(0, 17)) + Jp2c), 17, 'JP2 grey');
  CheckColr(Jpx(Ftyp('jpx ', 'jp2 jpx ') + Rreq + Box('jp2h', Ihdr + ColrEnum(0, 17)) + Jp2c),
    17, 'jpx brand, rreq');
  (* precedence: JPX the highest, JP2 the first *)
  CheckColr(Jpx(Ftyp('jpx ', 'jpx ') + Rreq + Box('jp2h', Ihdr + ColrIcc(2, 0, 'RGB ') + ColrEnum(1, 17)) +
    Jp2c), 17, 'JPX precedence (enumerated over ICC)');
  CheckColr(Jpx(Ftyp('jpx ', 'jpx ') + Box('jp2h', Ihdr + ColrEnum(-1, 16) + ColrIcc(3, 2, 'GRAY')) + Jp2c),
    17, 'JPX precedence (ICC method 3 over enumerated)');
  CheckColr(Jpx(Ftyp('jp2 ', 'jp2 ') + Box('jp2h', Ihdr + ColrIcc(2, 0, 'GRAY') + ColrEnum(1, 16)) + Jp2c),
    17, 'JP2: the first colr');
  CheckColr(Jpx(Ftyp('jp2 ', 'jp2 ') + Box('jp2h', Ihdr + ColrIcc(2, 0, 'CMYK')) + Jp2c), 12, 'ICC CMYK');
  CheckColr(Jpx(Ftyp('jp2 ', 'jp2 ') + Box('jp2h', Ihdr + ColrIcc(2, 0, 'Lab ')) + Jp2c), 0,
    'ICC Lab (not used)');
  (* a vendor colour (method 4) is skipped *)
  CheckColr(Jpx(Ftyp('jpx ', 'jpx ') + Box('jp2h', Ihdr + Box('colr', #4#9#0 + StringOfChar('v', 16)) +
    ColrEnum(0, 17)) + Jp2c), 17, 'vendor colour skipped');
  (* the compositing layer's colour group, when jp2h has none *)
  CheckColr(Jpx(Ftyp('jpx ', 'jpx ') + Box('jp2h', Ihdr) + Box('jpch', Ihdr) +
    Box('jplh', Box('cgrp', ColrEnum(0, 12))) + Box('jplh', Box('cgrp', ColrEnum(0, 16))) + Jp2c),
    12, 'jplh / cgrp colour');
  CheckColr(Jpx(Ftyp('jpx ', 'jpx ') + Box('jp2h', Ihdr + ColrEnum(0, 17)) +
    Box('jplh', Box('cgrp', ColrEnum(5, 16))) + Jp2c), 17, 'jp2h colour before jplh');
  (* unknown and informational boxes *)
  CheckColr(Jpx(Ftyp('jpx ', 'jpx ') + Box('zzzz', 'unknown') + Box('xml ', '<a/>') +
    Box('uuid', StringOfChar('u', 20)) + Box('jp2h', Ihdr + Box('qqqq', '') + ColrEnum(0, 17)) +
    Box('asoc', Box('lbl ', 'x')) + Box('res ', Box('resc', StringOfChar(#1, 10))) + Jp2c +
    Box('jp2c', #$FF#$4F)), 17, 'unknown boxes, a second codestream');
  (* a box of length 0 (to the end of the file) *)
  CheckColr(Jpx(Ftyp('jp2 ', 'jp2 ') + Box('jp2h', Ihdr + ColrEnum(0, 17)) + BE32(0) + 'jp2c' + Cs),
    17, 'jp2c to the end');
  ExpectJpxFail(Jpx(Ftyp('jpx ', 'jpx ') + Box('jp2h', Ihdr) + Box('ftbl', Box('flst', #0#1 +
    StringOfChar(#0, 14)))), 'ftbl', 'fragmented codestream');

  WriteLn('-- JPX: Part 2 / Part 15 codestream features');
  B := HexBytes(J2kGrey);
  P := MarkerAt(B, $FF52);
  Check(P > 0, 'COD found');
  if P > 0 then
  begin
    (* a Part 2 marker segment after SIZ *)
    (* jpx20: MCT / CAP read; a truncated MCT, the mixed HT mode fail *)
    ExpectJpxFail(CsInsert(P, #$FF#$74#0#5#0#0#0), 'truncated MCT', 'MCT marker');
    ExpectJpxFail(CsInsert(P, #$FF#$79#0#4#0#0), 'Part 2 marker FF79', 'ATK marker');
    ExpectJpxFail(CsInsert(P, #$FF#$70#0#4#0#0), 'Part 2 marker FF70', 'DCO marker');
    CheckColr(CsInsert(P, #$FF#$50#0#8#0#0#0#0#0#0), 0, 'CAP marker skipped');
    (* COD: Scod at P + 4, SGcod MCT at P + 8, code-block style at P + 12,
       transform at P + 13 *)
    B := HexBytes(J2kGrey);
    B[P + 13] := 2;
    ExpectJpxFail(B, 'wavelet kernel', 'ATK transform');
    B := HexBytes(J2kGrey);
    B[P + 12] := B[P + 12] or $C0;
    ExpectJpxFail(B, 'mixed mode', 'HT mixed code-blocks');
    B := HexBytes(J2kGrey);
    B[P + 8] := 2;
    (* jpx20: array-based transforms are read; with no MCO marker, none *)
    CheckColr(B, 0, 'array MCT without MCO');
    B := HexBytes(J2kGrey);
    B[P + 8] := 3;
    ExpectJpxFail(B, 'component transform', 'MCT 3');
    B := HexBytes(J2kGrey);
    B[P + 4] := B[P + 4] or 8;
    ExpectJpxFail(B, 'anchors', 'code-block anchor points');
  end;
  (* Rsiz at 6: jpx20: the Part 15 flag alone, the Part 2 flag alone do
     not fail *)
  B := HexBytes(J2kGrey);
  B[6] := $40;
  CheckColr(B, 0, 'Rsiz HTJ2K flag without HT code-blocks');
  B := HexBytes(J2kGrey);
  B[6] := $80;
  CheckColr(B, 0, 'Rsiz Part 2 flag without Part 2 features');

  WriteLn('-- ImgPdf: JPX colour space channel counts');
  (* the enumerated space picks the colour channels when the page gives no
     /ColorSpace: a grey space over the one component *)
  N := 0;
  B := Jpx(Ftyp('jpx ', 'jpx ') + Box('jp2h', Ihdr + ColrEnum(0, 15)) + Jp2c);
  Check(PdfJpxSamples(B, N, False, W, H, Smp, Alpha, Err) and (N = 1) and (W = 37) and (H = 23),
    Format('bilevel (15) space: %d channel(s) %s', [N, Err]));
end;

begin
  Passed := 0;
  Failed := 0;
  {$IFDEF FPC}{$IFDEF LINUX}
  if ParamStr(1) = '--child' then
  begin
    WriteLn(Format('cpus %d threads %d runner %d', [HiCpuCount, HiParallelThreads, Ord(Assigned(HiParallel))]));
    Halt(0);
  end;
  {$ENDIF}{$ENDIF}
  TestCpuCount;
  TestTier1;
  TestJpxBoxes;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
