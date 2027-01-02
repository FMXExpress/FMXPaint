program TestJpx20;

(*
  FMXPaint - jpx20 tests for the JPEG 2000 decoder (ImgPdfJpx): Part 15
  (HTJ2K) code-blocks, grey / RGB, lossless and lossy; a Part 2 array-
  based component transform (MCT / MCC / MCO); sYCC 4:2:0 to RGB, as a
  PDF image without /ColorSpace (ImgPdf's PdfJpxSamples); a CIELab colr
  box, with and without its EP parameters; a JPX file with two
  codestreams (the first is decoded); EJpx for the HT mixed mode; each
  with 1 and 4 threads.
  Build:
    fpc -Mdelphi -O2 -Fu../src TestJpx20.dpr
  Run:
    TestJpx20
  The fixtures were made for this test: HtGrey (19 x 14, 8 x 8 code-
  blocks, 2 levels), HtRgb (13 x 11, lossless) and HtRgbQ (the same,
  lossy) by OpenJPH (through imagecodecs' htj2k_encode) from the pattern
  (7x + 13y + 29c + xy mod 11) mod 256; Ycc420 (16 x 12, Cb / Cr 8 x 6,
  colr 18), LabCs (9 x 7, three components, no component transform) and
  MctRev (40 x 28: a Part 1 stream by OpenJPEG 2.5, 5-3, into which the
  MCT, MCC and MCO markers of a 32-bit float decorrelation matrix with
  offsets 128 were put) by OpenJPEG's opj_compress. The expected hashes
  (FNV-1a of the samples) are OpenJPEG 2.5's output (opj_decompress; for
  MctRev a build that lets MCT = 2 through, the same as the float
  computation of the transform), except HtRgbQ's, this decoder's, which
  equals OpenJPEG's too.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgPdf, ImgPdfJpx, ImgHiPar;

const
  HtGrey =
    'FF4FFF5100294000000000130000000E0000000000000000000000130000000E00000000' +
    '000000000001070101FF500008000200000002FF52000C00020001000201014001FF5C00' +
    '0A2048505050484848FF64001700014F70656E4A50482056657220302E33332E302EFF90' +
    '000A0000000001060001FF93C02DC0FF0FBFE72053C5445C0968E11B65066882BA089D0E' +
    '82378000073A00C0169C015F005A20C11004163838781A25210006786F587F1899000105' +
    '43BAFC40102D237FF0AC34DA003F36782106F0F240C1691F7FCDE96B9A00E01BA1D6601B' +
    'A7DA1806E835A0A4C80E4E258784AF50340772F1181CF84105BBDEB5C980F97D7A42D29E' +
    'D43FD101AA3280F00011FC42FF6B780072940A94B104F78162043251903BA1C64C2469C7' +
    'DF62D64BDCC02A45535874858ED84F49C7D201900E0578A24093418C0070027673970050' +
    'A9B452ABF51F5205C710FE03FD231FC938012FB7FA9D55FCDF69532ED7D2012482737FF9' +
    '027F00BF3F4B7800FFD9';
  HtRgb =
    'FF4FFF51002F40000000000D0000000B00000000000000000000000D0000000B00000000' +
    '000000000003070101070101070101FF500008000200000002FF52000C00020001010104' +
    '044001FF5C00072050505050FF64001700014F70656E4A50482056657220302E33332E30' +
    '2EFF90000A00000000010B0001FF93C01762C591D4BA715CC79E6A665ABAA35760C36CCF' +
    'A15526C1116017EA37830840159F46FE069ABA947CB3075AD0F80000073F00C0175A18C7' +
    '31C618638C31C618C731C618638C31C618C731C618C3D0803A8602000999DEB27FFEBF59' +
    '7243E62431B001C0175439CF73CE39E79C73CE39CF73CE39E79C73CE39CF73CE39E79C73' +
    'CE1FFD7EB27FFEBF597243E62431BF00C016BC016BC016A0A4C88253C921918AEE2A8ED0' +
    '411501FAF485A6D43FDB0072940A8C25B80F440BE34410167EF64163B41749C7DD0050A9' +
    'B456EB3F24F4FD030FEF63A737DD2ED7DB00C01530055401381F5F1FBFFA0041D5001F3C' +
    'FEFC801181FEB7007FFEFA0042B50000FFD9';
  HtRgbQ =
    'FF4FFF51002F40000000000D0000000B00000000000000000000000D0000000B00000000' +
    '000000000003070101070101070101FF500008000200000020FF52000C00020001010104' +
    '044000FF5C000B223FA03F303F303EC3FF64001700014F70656E4A50482056657220302E' +
    '33332E302EFF90000A0000000000A50001FF93C0BA606F497BCCDDE676DCD44242A0381A' +
    '2BB091C31470244C84FE257F85292396721AE0A492073E00C0B700DAAAAAAAB6AA86ADDA' +
    'DAB0218778632CE5F0BEFEAF597A3E6A31BE00C0B680FF7FFF7FFF7FFF7FFF7FFF6B74B5' +
    '7EB27FFEBF597A3E6A31BE00C09A04D024E3D91568C500E8BC0800A500FEFA2300C09A04' +
    'F02531C1FA11D40003FCF6181F450085FA12B400A048FC802400FFD9';
  Ycc420 =
    '0000000C6A5020200D0A870A00000014667479706A703220000000006A7032200000002D' +
    '6A70326800000016696864720000000C000000100003070700000000000F636F6C720100' +
    '0000000012000001876A703263FF4FFF51002F0000000000100000000C00000000000000' +
    '00000000100000000C00000000000000000003070101070202070202FF52000C00000001' +
    '000104040001FF5C00074040484850FF640025000143726561746564206279204F70656E' +
    '4A5045472076657273696F6E20322E352E34FF90000A00000000010C0001FF93DF815812' +
    '275240182AF41E12D788C28E98E186BBF035DE70BDD6FA849121CC8E94B5B480C3FAD42A' +
    'BBEC835E726BC3E7180DBB506CEEAE4F6F3672D0CFC3E7160BA0E5B86AE7B025F1FE9FC0' +
    'F90E40F90DC07C868038144FC540AF4F41E90E7DCA0A11BD3079AC4E0AD84A986428CEE5' +
    '9F40C401C997EF052315A754DFA329906DF255BBD3486F825EFD620F1693B9257B091D8C' +
    '55180BB29E05198BDDA7D7CFF039BD28FF7FC1F38B87D41B07D4160C09E41277C79969FD' +
    '036B1696BECD97C818869A758C8BCF103256E050D004A09E6BD7C3EA0B83E7190FB43019' +
    '1D0F06F558C0015B43D0057B208AB59CDBBA2D501E3F0E7DD6576D5A37AB5B4FC77FFFD9';
  MctRev =
    'FF4FFF51002F8100000000280000001C0000000000000000000000280000001C00000000' +
    '000000000003070101070101070101FF52000C00000001020204040001FF74002C000009' +
    '0100003F800000BF8000003F8000003F8000003FD55555BEAAAAAB3F8000003EAAAAABBF' +
    'D55555FF74001400000A020000430000004300000043000000FF75001700000100000001' +
    '0100030001020003000102000201FF7700040101FF5C000A4040484850484850FF640025' +
    '000143726561746564206279204F70656E4A5045472076657273696F6E20322E352E34FF' +
    '90000A0000000006820001FF93CFB51411501583A58668E9108C0750E97CFE12DEDB75D1' +
    '9AB9B5516643DA56CC10420DA41B77A1E35350007274344C4DE69569CEC563A8AEDCACF0' +
    '1C079180EAD7C43AEF7C4D9A37CFB50439CFBB8DC6D59D4B587835925DAE674CD3952F8F' +
    '202C2EE3D48481D168A31CBB15F131F44F4BD4F578C6535663EF4CD6186269BDA598A220' +
    'DED7F0240095DE5BE7CFB50C82E544E2C95F6E5AE5CC9E63AB49F4CCF10218778708BE33' +
    '6F5D8C618BC112E20AC73E412FDF3E763B4DD4411977EB26249DA3BB14359B2857F890A2' +
    '6773225EDEFF7FC3EA2787D45D07D4667205CDE9E1265F2EADE990ACC4892B2EBABBF6E3' +
    '7420069E404446B0070CBB9E787AF8BBFEF27F28FB6BB40E30AE4D9AE98ABF2FA9CB90F8' +
    'A2FF5645A898C3D97D89982E95B7FA316C85387AC77ED1DC70CA7DA10F292F14F4A6F7B8' +
    'ABF76E7DEE70392C8066518E1C4B67759D634CDB11330B20157E8A5B40C7A0402C0456EE' +
    '0B659A38AA342FDFC3EA2887D46107D45A76A0F4FAD23E64DAA867833DEDF533BF017AF7' +
    '4F5CCDD7ED567F9AB4B44A429EA3A32FB9D1F250EF29CB3E5A07185721C8684F91919536' +
    '0B935C0961711BB6F1B7978AA9703EC22F961578D7A4902CEC71F9C3BC07DC2CAA42BF40' +
    '4CD1D4FBE468FA1670D8235612C56BA0194A42E5C064E880225320F138C41D1C0305F36B' +
    '23D5A7E1EB49C7DA551F69743ED31076A0F4F4F0BCB00286AEC27BA581A5BDFE6D82A1E2' +
    'D3E3610041A7F7FD63181EEB48D6007067EA20B18F29CB3E5A0718571C730F58553D71A9' +
    'D7E5AEAD0156B743D2A83BADFD8D3CE332767B27D5C3905A2A621536EDC07F42BF404CD1' +
    'D4FBE468FA1DF60028CC4C38D462BC1DFA71BE60DFA797E7B240E7E2BD7409385D149142' +
    'A2797263A1AFC2F5C7DAA90FA9BA1F6B10A956809E697AEE127C514BF8FB132F3C216090' +
    '400E56F19F05488CF6313F644941A4A72FFD2F4DB8C2D7A18055580E61E5CEE72C8D4B48' +
    '78B7DFFEEE80ECD38B73670F6C7BF4331AB9761ABD904E19EEC56F730F6BD21FE76C94D2' +
    '5541DEAAB47EDBE911A5995A5C1CB9F3A59B0C2AD6927457C680BD70E90B0172E644F450' +
    '3EEBD0E9A183A57955C3AF52949A28BB7B84D9950B64E6AF6D13DDBEC8CEA89417E0D061' +
    '4FDB56320EA4FE66F07BFF3217C90AD8ECD28F279C3E8794A8D12AEC1A9A7FA98E90D71E' +
    '11AB8C1F786F6278FB8493960F51BC847F1BA2DC30E16F95CFE12B06AF32E3DAF7EEB705' +
    '8E2103711A9517F2BBEFC589665F3EAFD69F40643123C325452A8A63CF2FFB133B92A09B' +
    '22B69A32F1CE6E2FF5C6623A685EF7108FEC070E0BC3EAA061F537C3ED589A653EA9308C' +
    '90F0D84E00EF77964BD1BC5BF6CED73E74A5FF025C3ADB6AD8BC013B3FAD2FC3658AAACA' +
    '696813C1BF278C3D81065A49B95F388D91F448D3C681F9030C14C4A1B62C8415F4B478EB' +
    'E3827DAE9F1BE600770FA72AD2F5812B3853F2DFB0584FA6922A3690AA460F9512BF15B2' +
    '557EF46F77C4932990F57FEFA8FABF6C8E8129FD38412A7601B554B1E8362BD402AAB176' +
    'A394CF17B62A3E26EC2D7B1C8C9087D26BC2949E5DDB294F768395734642B5E9FD8BA3CA' +
    '6611DCD7476DD6DACD86EB4DE2C66C7C5A6B95AEFCE17DA6883A63E05A5BB194D0B8222B' +
    '55A95D9DBD60EC41063F3640383A09B4EA19A97ED3A174354E718B3D1BF68B6659024BBC' +
    '3DDB03116D35A39EC0CDAC8B8950128673241FB1C1C3C5BEAF5753D93FE4C85BB6DDCC80' +
    'E77047CC1C6BBE6C68F7FEE3150D8692226045F3DC987DA9551FCA0156E86A0B0990C7DA' +
    'F91F6BD47E0E809A653EA90493DE0B022717CDDD6E5A908480A01DEE994CBCFF49E9E24B' +
    '34BD28CA8F497258E211C09CE0B3EF6EC17136A98799DDBBB4E1BE6F9766F3EB36D1B1B5' +
    '960BF671C1A89B0CE81D6046797CB1BE05E872AA472FC000051025AB56AFC574773A77CF' +
    'A40D53028366826EC0AB9DE6BC6068ABBC9FB3B9D1EC7E762A3BEC4F0C20B93CFC63D3E8' +
    '05DBC978736267894630498F3BCADA7053DA5599F65E5C64F055B68FCE9409D39708F888' +
    '17AFE39210BA2FEF62948891AF0BC8FD369F388DEF67DD524047DD2E855D4A885D031EE9' +
    'D1A360120039EE1FB4A0ED97DD0ED5F29DD6197D1DC44D5CC2ABF6DE5732BDDE0EDC0174' +
    '5FC6568D832AC1D3AEA1B920440AAF75F679BBD4E1BF5EECA394393F9AA0D9FCCD163FC7' +
    'D09BB24FBB071FB5FF7EAF8E27A86ABD31051004BB5EFF16DDD387CB16D1C84C1B40E3B5' +
    '34BDC6884F9A57B96D7728065AB42EE9C33E58C33A56C6EFDE045B10FB1DACF4E7F6D20D' +
    'F280D42C8F809CC353FFD9';
  LabCs =
    'FF4FFF51002F000000000009000000070000000000000000000000090000000700000000' +
    '000000000003070101070101070101FF52000C00000001000004040001FF5C00044040FF' +
    '640025000143726561746564206279204F70656E4A5045472076657273696F6E20322E35' +
    '2E34FF90000A0000000000B90001FF93DF81B8122BBB205416E747EEE12324C35023D48C' +
    '3C48C1590042A9FB3EF89F9913AF1C54ED957ADA2D34B73E0301B99CDA745C1E64EDAB29' +
    'C4C3CFB4D0111DF07A4B4A297ABF699F9371271D2B3CD5F2F94F83EDCCAB1FFCECE1ECA5' +
    '4F6C8357B0081C469A872FB3FA1307F27146D980C3CFB4DC122939ED16A7635270307ADE' +
    'C2A33ABD607986AC9DACAC120C1B926BC7D6C50391406A556E36DB6A742E382407C67B27' +
    '5E99EC7B38987FFFD9';
  HtGreyHash = $BD550E5F;
  HtRgbHash = $0D51E97C;
  HtRgbQHash = $22C5F8BC;
  Ycc420Hash = $77DD34B9;
  MctRevHash = $5FB4DE5C;
  LabCsHash = $78ACF00D;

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

function Fnv(const B: TBytes): Cardinal;
var
  I: Integer;
begin
  Result := 2166136261;
  for I := 0 to High(B) do Result := (Result xor B[I]) * 16777619;
end;

function Pat(X, Y, C: Integer): Integer;
begin
  Result := (X * 7 + Y * 13 + C * 29 + (X * Y) mod 11) mod 256;
end;

function BToStr(const B: TBytes): string;
var
  I: Integer;
begin
  SetLength(Result, Length(B));
  for I := 0 to High(B) do Result[I + 1] := Chr(B[I]);
end;

function StrToB(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S));
  for I := 1 to Length(S) do Result[I - 1] := Ord(S[I]);
end;

function BE32(V: Cardinal): string;
begin
  Result := Chr(V shr 24) + Chr((V shr 16) and $FF) + Chr((V shr 8) and $FF) + Chr(V and $FF);
end;

function Box(const Typ, Payload: string): string;
begin
  Result := BE32(8 + Length(Payload)) + Typ + Payload;
end;

(* a JP2 / JPX file: signature, ftyp, jp2h (ihdr for W x H x 3, 8 bits,
   and Colr), then Body *)
function Jp2(const Brand: string; W, H: Integer; const Colr, Body: string): TBytes;
var
  Ih: string;
begin
  Ih := BE32(H) + BE32(W) + #0#3 + #7 + #7 + #0 + #0;
  Result := StrToB(Box('jP  ', #$0D#$0A#$87#$0A) + Box('ftyp', Brand + #0#0#0#0 + Brand) +
    Box('jp2h', Box('ihdr', Ih) + Colr) + Body);
end;

function Decode(const B: TBytes; Ycc: Boolean; out Img: TJpxImage; const Msg: string): Boolean;
begin
  Img := nil;
  try
    Img := JpxDecodeEx2(B, True, True, Ycc, False);
  except
    on E: Exception do
    begin
      Check(False, Msg + ': ' + E.ClassName + ': ' + E.Message);
      Img := nil;
    end;
  end;
  Result := Img <> nil;
end;

procedure CheckHash(const Hex: string; W, H, N: Integer; Want: Cardinal; const Msg: string);
var
  Img: TJpxImage;
begin
  if Decode(HexBytes(Hex), False, Img, Msg) then
  try
    Check((Img.Width = W) and (Img.Height = H) and (Img.NComp = N),
      Format('%s: %d x %d x %d', [Msg, Img.Width, Img.Height, Img.NComp]));
    Check(Fnv(Img.Data) = Want, Format('%s: hash %.8x (want %.8x)', [Msg, Fnv(Img.Data), Want]));
  finally
    Img.Free;
  end;
end;

procedure TestHt(const Label_: string);
var
  Img: TJpxImage;
  B: TBytes;
  X, Y, C, Worst, P: Integer;
  Got: string;
begin
  WriteLn('-- HTJ2K (', Label_, ')');
  CheckHash(HtGrey, 19, 14, 1, HtGreyHash, Label_ + ' HT grey');
  CheckHash(HtRgb, 13, 11, 3, HtRgbHash, Label_ + ' HT RGB');
  CheckHash(HtRgbQ, 13, 11, 3, HtRgbQHash, Label_ + ' HT RGB lossy');
  if Decode(HexBytes(HtGrey), False, Img, 'HT grey') then
  try
    Worst := 0;
    if Length(Img.Data) = 19 * 14 then
      for Y := 0 to 13 do
        for X := 0 to 18 do
          Worst := Max(Worst, Abs(Img.Data[Y * 19 + X] - Pat(X, Y, 0)));
    Check(Worst = 0, Format('%s: HT grey is the pattern (%d)', [Label_, Worst]));
  finally
    Img.Free;
  end;
  if Decode(HexBytes(HtRgbQ), False, Img, 'HT lossy') then
  try
    Worst := 0;
    if Length(Img.Data) = 13 * 11 * 3 then
      for Y := 0 to 10 do
        for X := 0 to 12 do
          for C := 0 to 2 do
            Worst := Max(Worst, Abs(Img.Data[(Y * 13 + X) * 3 + C] - Pat(X, Y, C)));
    Check(Worst <= 16, Format('%s: HT lossy within %d of the pattern', [Label_, Worst]));
  finally
    Img.Free;
  end;
  (* the mixed mode (code-block style bit 7) fails; a truncated block too *)
  B := HexBytes(HtGrey);
  P := 0;
  while (P + 1 < Length(B)) and not ((B[P] = $FF) and (B[P + 1] = $52)) do Inc(P);
  Check(P + 12 < Length(B), 'COD found');
  if P + 12 < Length(B) then
  begin
    Check((B[P + 12] and $40) <> 0, 'HT code-block style');
    B[P + 12] := B[P + 12] or $80;
    Got := '';
    try
      JpxDecode(B).Free;
    except
      on E: EJpx do Got := E.Message;
    end;
    Check(Pos('mixed mode', Got) > 0, 'HT mixed mode: EJpx "' + Got + '"');
  end;
  B := HexBytes(HtRgb);
  SetLength(B, Length(B) - 40);
  Got := 'no exception';
  try
    JpxDecode(B).Free;
    Got := '';
  except
    on E: EJpx do Got := '';
    on E: Exception do Got := E.ClassName + ': ' + E.Message;
  end;
  Check(Got = '', 'HT truncated: ' + Got);
end;

procedure TestMct(const Label_: string);
var
  Img: TJpxImage;
  X, Y, Worst: Integer;
  B: TBytes;
  P: Integer;
  Got: string;
begin
  WriteLn('-- Part 2 array-based component transform (', Label_, ')');
  CheckHash(MctRev, 40, 28, 3, MctRevHash, Label_ + ' MCT float matrix');
  if Decode(HexBytes(MctRev), False, Img, 'MCT') then
  try
    Worst := 0;
    if Length(Img.Data) = 40 * 28 * 3 then
      for Y := 0 to 27 do
        for X := 0 to 39 do
        begin
          Worst := Max(Worst, Abs(Img.Data[(Y * 40 + X) * 3] - (X * 6 + Y) mod 256));
          Worst := Max(Worst, Abs(Img.Data[(Y * 40 + X) * 3 + 1] - (Y * 9) mod 256));
          Worst := Max(Worst, Abs(Img.Data[(Y * 40 + X) * 3 + 2] - (X * Y) mod 256));
        end;
    Check(Worst <= 1, Format('%s: MCT within %d of the image', [Label_, Worst]));
  finally
    Img.Free;
  end;
  (* the MCC's transform type (Xmcc) 3, a wavelet-based transform: EJpx *)
  B := HexBytes(MctRev);
  P := 0;
  while (P + 1 < Length(B)) and not ((B[P] = $FF) and (B[P + 1] = $75)) do Inc(P);
  Check(P + 8 < Length(B), 'MCC found');
  if P + 8 < Length(B) then
  begin
    (* Lmcc, Zmcc (2), Imcc, Ymcc (2), Qmcc (2), Xmcc *)
    Check(B[P + 11] = 1, 'MCC Xmcc is 1');
    B[P + 11] := 3;
    Got := '';
    try
      JpxDecode(B).Free;
    except
      on E: EJpx do Got := E.Message;
    end;
    Check(Pos('component transform', Got) > 0, 'MCC type 3: EJpx "' + Got + '"');
  end;
end;

procedure TestColour(const Label_: string);
var
  Img: TJpxImage;
  N, W, H, K: Integer;
  Smp, Alpha: TBytes;
  Err, Cs, Ep: string;
  B: TBytes;
  Ok: Boolean;
begin
  WriteLn('-- sYCC, CIELab, several codestreams (', Label_, ')');
  (* sYCC 4:2:0: RGB with ConvertYcc (OpenJPEG's sycc420_to_rgb), the
     components as they are without *)
  if Decode(HexBytes(Ycc420), True, Img, 'sYCC') then
  try
    Check((Img.Width = 16) and (Img.Height = 12) and (Img.NComp = 3) and (Img.ColorSpace = 16),
      Format('%s: sYCC 4:2:0 converted: %d x %d x %d, space %d', [Label_, Img.Width, Img.Height,
      Img.NComp, Img.ColorSpace]));
    Check(Fnv(Img.Data) = Ycc420Hash, Format('%s: sYCC 4:2:0 hash %.8x', [Label_, Fnv(Img.Data)]));
  finally
    Img.Free;
  end;
  if Decode(HexBytes(Ycc420), False, Img, 'sYCC kept') then
  try
    Check((Img.ColorSpace = 18) and (Img.NComp = 3) and (Img.Data[0] = Pat(0, 0, 0)),
      Format('%s: sYCC kept: space %d, Y %d', [Label_, Img.ColorSpace, Img.Data[0]]));
  finally
    Img.Free;
  end;
  N := 0;
  Ok := PdfJpxSamples(HexBytes(Ycc420), N, False, W, H, Smp, Alpha, Err);
  Check(Ok and (N = 3) and (W = 16) and (H = 12) and (Fnv(Smp) = Ycc420Hash),
    Format('%s: PDF image without /ColorSpace: sYCC as RGB (%d, %s)', [Label_, N, Err]));
  N := 3;
  Ok := PdfJpxSamples(HexBytes(Ycc420), N, False, W, H, Smp, Alpha, Err);
  Check(Ok and (N = 3) and (Length(Smp) = 16 * 12 * 3) and (Smp[0] = Pat(0, 0, 0)),
    Format('%s: PDF image with /ColorSpace: the samples as they are (%s)', [Label_, Err]));

  (* CIELab: the default ranges (ISO 15444-2 M.11.7.4.1) and the EP's *)
  Cs := Box('colr', #1#0#0 + BE32(14));
  B := Jp2('jp2 ', 9, 7, Cs, Box('jp2c', BToStr(HexBytes(LabCs))));
  if Decode(B, True, Img, 'Lab') then
  try
    Check((Img.ColorSpace = 14) and (Fnv(Img.Data) = LabCsHash), Format('%s: Lab samples as they are (%d)',
      [Label_, Img.ColorSpace]));
    Check((Abs(Img.LabMin[0]) < 1E-9) and (Abs(Img.LabMax[0] - 100) < 1E-9) and
      (Abs(Img.LabMin[1] + 170 * 128 / 255) < 1E-9) and (Abs(Img.LabMax[1] - (170 - 170 * 128 / 255)) < 1E-9) and
      (Abs(Img.LabMin[2] + 200 * 96 / 255) < 1E-9) and (Abs(Img.LabMax[2] - (200 - 200 * 96 / 255)) < 1E-9) and
      (Img.LabIllum = $00443530), Format('%s: Lab default ranges a %.3f..%.3f b %.3f..%.3f', [Label_,
      Img.LabMin[1], Img.LabMax[1], Img.LabMin[2], Img.LabMax[2]]));
  finally
    Img.Free;
  end;
  Ep := BE32(100) + BE32(0) + BE32(255) + BE32(128) + BE32(255) + BE32(96) + BE32($00443635);
  B := Jp2('jp2 ', 9, 7, Box('colr', #1#0#0 + BE32(14) + Ep), Box('jp2c', BToStr(HexBytes(LabCs))));
  if Decode(B, True, Img, 'Lab EP') then
  try
    Check((Abs(Img.LabMin[1] + 128) < 1E-9) and (Abs(Img.LabMax[1] - 127) < 1E-9) and
      (Abs(Img.LabMin[2] + 96) < 1E-9) and (Abs(Img.LabMax[2] - 159) < 1E-9) and (Img.LabIllum = $00443635),
      Format('%s: Lab EP ranges a %.3f..%.3f b %.3f..%.3f', [Label_, Img.LabMin[1], Img.LabMax[1],
      Img.LabMin[2], Img.LabMax[2]]));
  finally
    Img.Free;
  end;

  (* two codestreams: the first is decoded, as PDF renderers show *)
  for K := 0 to 1 do
  begin
    if K = 0 then
      B := Jp2('jpx ', 9, 7, Box('colr', #1#0#0 + BE32(16)), Box('jp2c', BToStr(HexBytes(LabCs))) +
        Box('jp2c', BToStr(HexBytes(HtRgb))))
    else
      B := Jp2('jpx ', 13, 11, Box('colr', #1#0#0 + BE32(16)), Box('jp2c', BToStr(HexBytes(HtRgb))) +
        Box('jp2c', BToStr(HexBytes(LabCs))));
    if Decode(B, False, Img, 'two codestreams') then
    try
      if K = 0 then
        Check((Img.Width = 9) and (Fnv(Img.Data) = LabCsHash), Label_ + ': two codestreams: the first (9 x 7)')
      else
        Check((Img.Width = 13) and (Fnv(Img.Data) = HtRgbHash), Label_ + ': two codestreams: the first (13 x 11)');
    finally
      Img.Free;
    end;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  HiParallelInstall(1);
  TestHt('1 thread');
  TestMct('1 thread');
  TestColour('1 thread');
  HiParallel := HiThreadRunner;
  HiParallelThreads := 4;
  TestHt('4 threads');
  TestMct('4 threads');
  TestColour('4 threads');
  WriteLn(Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then Halt(1);
end.
