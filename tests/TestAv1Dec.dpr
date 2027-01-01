program TestAv1Dec;

(*
  FMXPaint - native AV1 still picture decoder tests (ImgAv1Dec).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestAv1Dec.dpr
  Run:
    TestAv1Dec [corpus-dir] [--fuzz N] [--big file.obu]
  1. Embedded streams (aomenc / avifenc output, 8/10/12 bit, 400/420/422/444, palette, CDEF, LR,
     superres, film grain, hidden key frame + show_existing_frame): decoded output is compared with an FNV-1a hash of dav1d 1.4.1's output.
  2. API / error checks: inter frames, truncated / damaged data, bad ranges -> EImgFormat only.
  3. Fuzzing of the embedded streams (and of the corpus streams, if given).
  4. Corpus: every <name>.obu in corpus-dir (or $AV1DEC_CORPUS) with a <name>.yuv (dav1d raw output:
     planes in order, 16 bit little endian above 8 bit) is decoded and compared sample by sample.
     Without a corpus dir, if avifenc and dav1d are on PATH (Unix, FPC), a small corpus is
     generated in a temporary directory; otherwise this part is skipped.
  5. --big file.obu (or $AV1DEC_BIG): decode timing (and comparison with file.yuv if present).
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgGif, ImgAv1Image, ImgAv1Dec;

const
  EMB_COUNT = 11;
  EMB_0 = (* ll_tiny *)
    '120012000A083810E10C2021A0043214100000001F793CC9ACE46E68DF01A66F0F1D9C8C';
  EMB_1 = (* a_odd *)
    '12000A053810E10D823210180000005000000010DFF13301E80AC0';
  EMB_2 = (* tiny_q *)
    '120012000A083810E10C2021A0D2321018000A28A2840001D20DBD323A7F6880';
  EMB_3 = (* tiny_q422 *)
    '120012000A085810E10C1010D069320F18000A28A2840001D20530F0824062';
  EMB_4 = (* e_s420 *)
    '12000A06181527BB601032DD031500000048400040EB778DAF6E31C6DD9B2F03EB48666BF13D53CC10817039D354A804285378E88149018DC7DF269E' +
    'EEEB5485C4C771F9EE08AE50C3EDD101F559A786BE03B956142DFD35E3CC95E71E70AE680A24041EA73BEA3AFCEB2175BE3E1041163B5273BA5BC8DD' +
    '314612BC945B5E570862A847F7FB309EFC35A6D39C7B0E7F5E5556B40859F3296E9723BC77241349B19636B3A559C3C3DD47588D72A2EFFF78CDF5B2' +
    '9B13AB86CF6B80E4D4140908B1064179CFA60693018AE710AF96DA61E5B7A09D69C2ABB21D515D16FB1B4C49E8B3EF54CCA2900AF49D14B53BDEEB31' +
    '4F977267CC3A096A5EA5DB623EF95EA09B801F3756CB1CA6FBF659642B89B31BAFAA716B4597C25BCB71CFF7796F260F28B3BDF3FDD5A199D1873C7A' +
    'D2F2E912ED904E4CD5ECC159BD5141AC22F118DA1B3A7D067B6A11BBD8A77F35478B0FA121766AF9CBBF65D1F251E38F8B43EBB85C05B1AC459F7F56' +
    'B7D63EEC5F52A8150631BB090C3A92A6953EF1213C9A92CCDB7A4E1ACADD5121D6597EAC47857773E741FB813CFC5DF4A442474916662D694700A47A' +
    '3D063F12EA68C4B4E4C37EF50A15FB2118204F7AC639BF4762EBA21663F6581BDBF9C05625773B8ACAE240D15C562826B545C6CC421A7B7B9C7B684A' +
    '0BBCBE1C09DD86A07C65';
  EMB_5 = (* e_s444_10 *)
    '12000A06381527BF718032D104178000004820805B0AFE10001988219029A030A83888438052906198719080B08FA89EB0B2B8408000A200E2C1E342' +
    'D4434D043545468488000E301C282130283436303D3844B854D874040234040401A722AC026E9404027C040402E4B31402D43D3C04028C0404030CFB' +
    '3C030468E47BE004B97006C8EB778DA4E509BE7B1BFF27E34947E48A471C97FD3DD898E6EC4C1AA0A5BB0383D3DE3CEF776BF83951BE9DA0865CA520' +
    'F4A757168C55C12B589967BD1A747018174CCE28E96ECF53B2D3529C97478C2CB8FEC70054BCBC9D9A5F6459D94F16E2F35EE4FEE2FFB9860169D823' +
    '51ED2B6D3901BD3E3C0DDDA8BB8B1F2640CF68305928BCBFF4826756E5967B55E9D2382A61F3FD4209C6A2741E6BD46E22E50CD185494718D6040718' +
    'BAAA9ED60E6E87AB68DC705753160F94D44099DB9C4344B51ECBAF97A2702D63B76DE8F8EF1B1687521E7F1340948256911A9C18A8C59859AA74DE05' +
    '1E0B454F81574EBA784491DACB445334C44A514AB696941AC9F24BB0DC13383121FC6E89FC00EA40AD261BFCB6D608852E79E814284DEE80A31A036A' +
    '8C77803C146DE4A3B06C32572FE3BE5E02868ECED7C54B1A490425C95E9680ACC99F7DE223FAB10F72B6A93DF10B0182AEB9B640FEA29E446AC2853D' +
    '0A7623964FA2BB8799C742D33A89B938CA4572382315420CBC6466BF0647A94ACF63DE572A597453B566F056A39B47E7BD4DD54145D31054409D8543' +
    'BD0BC98F202772E0666C438AA2BC802A5994F2F2E6F544E4206F0371601CA90DC74966BDABEBED74D2D0433BE7A680ABBF8C5CC1174559ECF12D4536' +
    'F03A73647F80';
  EMB_6 = (* e_scr *)
    '12000A06381527BF208032880644A0000011F8D17A8E4BDC7E8D441281A95989C037B015EBA10B4A839EF30A58AB6DF1B0BF5B913AFCCFAE56231B9F' +
    '607F5B81919B4A617ABD82E25BB756C34C4A2E175BC21238EB6EDC69949435DB5FCF2E87619B7645719C0517806B2DEB4203856E30B3BA606CAE6580' +
    'CCFDC1AAF51E7B234ABE549FE4645B6ADB376E206A33F52D09B923BC4FCE1E97D160FFB684012D90F0471067E3F896BF4246896F324DD097BE17B1FE' +
    '2909A3840E31AA754BE1BE250514DE4B21D5C7EF1E9C5F913112F10D46DFEDB10BCDA2BE811A8D53B0756CAAA59BDBFC464F4AF798610C7613C39FB5' +
    '16BB48F640CC8E0D559956114FB5AE380365B5141DFF27A1494B1E08FBA0F96BE9858EAA8B45F4735CA2D26E9C74BF697029A5A272F078E262E445CD' +
    '79EB19142D77283AA1BF31452A577DD1BFCA11E0488987712A0095DDF8330A8D48544BBB8F23572B08C19B55E9D624B2DE741735E96C6576DBC9C0D3' +
    'C679D23FA982BC610982380A12858A452E1A6AB677FCCDFC2F2BF79CBC7AD1973A7B42A90EC4CD68A96B376FF504DE660B9140CFD64733FBA9A1F7F4' +
    'B725E1F1EE2E57A7BCB2DE15876163ADA3DFA2D5040CF1AD1D13414549F632997B4FC944F6697AD8A55A379C88532CA82464EFB6668F269D62A476B1' +
    '9B69262907B03D71FE42EE12034664FFD8C96CB1B8AB8D150FB3F05E36B41C733E250E70E6AA43DCE2CFDC01A6278422BE4A81F77A417AEDF248956A' +
    'C5885A7497331F9ECF1569C753F9602A75AFFA50727B15957FFD7CB07FCBCFEB763CE745E80D6B34D945BFDEA612628535CAFDE13F8DBFED48EA888D' +
    '687D2A48D8F4BB9502CF606B54AD1E6A5AE38EE0B02F2BE311CA43A11A3379F48D4658FF2408B5E3B88380F48FF7488FE77C42C04AB535334FDCB0B8' +
    'F31FBA0CD7F236C47CB3F6DFA2FAD0FE5CA13C836EB282623D99664ACDA206A1F8E9AC41BBCC3A1030CDDCB020D5AFE025AFCF01F4F3595AD67BF6CA' +
    'D08EFF8138611854EF91CA8F10182A28AAE1EE94DAA78E16D642A0C9714871878077407FAA76E02CA9C44311CF03B8F722EC73F7F5326017EA98A9C4' +
    '06C5EC437CE61F6C12';
  EMB_7 = (* e_mono12 *)
    '12000A06581527BFFC4032B50135640000120160F043998B992985DC20BE73A037642FB62ED5742A3384948B6F3E28748FA0517369055B61D22EA39F' +
    '1CAB65650786232A0E92980729BB2ADC13B7D94BF871E485CE22128521CC543CC8EA3F3EC3F32419E3321E875D640E843FBE0D3224981B382AA145C3' +
    '5B278B6965FAE4CF94F67A467FD32CA447A44D59C44F69FDD685BF9CDCF3616668807E69A225F955042FB0622E2EA832C3867D9AE20F5D86547A0740' +
    'AFDD568300E633CA95065467703C';
  EMB_8 = (* e_pal *)
    '12000A0638157F9F904032A5044540010818011F80B993344CDD3F7ACBC4331AA0664D0302B5AED056C0EE509A4B97EB0B0CBB464D20A82A7E634270' +
    '4241826959C1BBC77427DA51C1F99C0C4AC5E3F5C1DC68C43CA4E7297CCE6711B01686D818FF8971F4C8FE2270CAA447960A2D06B82CC981F5739B96' +
    '1DBDCCBC6B25B29119D937115F8FECBF0DD97248FF661C63B4A31F9CF31A6CF7D8B10BB3DEB5F0CE8B5C125E2E874A870890D38CE3C40A71731C360E' +
    '73619970C073474F430B30E7E6F8F6543725ED12E9B3BF5DCC6170617DDE91B45B665B905C3252ACBE83DC1428EDBAFC1AE8A6593F4B5D6DD12E3367' +
    '0F8077342D54BC56AB6B9FBACA307DC7599DF51DDDD7E1AA4768B5BEAECB7D3612339D4EE40653653263F8DF04B04177B0A9C2F58D96CF2C670E3E78' +
    '6936ED7C9FAB63714054A8EFECF4F2BD56CB85AEC93C0950BFBBE98605C1F9F0D2CB8BFE496099D46FEFBE8ECA87A3E303D1E3305D7E0652927B2CE4' +
    '00D71F4CAA51F4AABAFFB5F83CB716A743300B950560F208D918A8C9F73AA7A4DDDCE3C993E92C222457AF5BDD6A3C18B8536B6CC5875FD5EEF67812' +
    'DBA8FD0B95A9C4CB98881B828AC21521E1AAE0124ADC761A7A438056077BDD81AE15F9C8AC712913827D8DF4AA5E0FF48BCCA4D3397F62ED8C4E0894' +
    '83F6D8FDB5999DDA993090A405A91402BAF66E577DD1B6FFFEE6E05C360CAD2E2A743023DB1BBE093DB860BC2A0E8BC1CF0B42F963E316DB4E3129E6' +
    '6A64BC643F7C1B358DDCBC222456D5DBC379ACF88802';
  EMB_9 = (* e_pal420 *)
    '12000A0618157F9F9008328A0345E0000414410540D82EE2468E75E079342DF709C9FBE8BAEE458CDCAF97FEED741D8F3941A6E57C0170ED44647581' +
    '88E8E475D475A0FABFD5208D2EF8F56D371647A392AD05BD0ADA4C7826166ACDCE9E1C0E86D0FCCAA1235EDF58C877DF5AD4A4FBBC6617FA6844E329' +
    '86117E66777C339E26B0B2F416254B20E9FF73F303044606BA2DABB63AD0A5AF3C97A7EC0C8F9AFBCC4CF283E8EEC3C41B6D447F1FBFD62A2B19FE89' +
    '3966F0EA8B35D87ABDA9B47A98F4C5863B35D9B96B6A481331EE4319632C473F0284D808B5D1F6098712159227CFE14B7D8248B178CBE2A82BFA308E' +
    'F4A507F4B7B2D563C0ECFAAAF6622CEA5D2CED42AAF0D2567149080F6FE7534ED39ADE78720BB66991AD1EA8A926DD1182AF1957CBC211675B57E4C6' +
    'BDDC9C3FFA00C3C3EFB186843E99E0DBF50732ACB61F8934BBFAADB8F38CEC62ABD211BDE8569A9C171FFA2CAC16D2DF8D4A0CCEBC90E8C7C43A376A' +
    '9383A361FFCC419005DF0BBAC6F92D5524ED40D04F48B10F0F8E27EC3AF2C3B18D10D4C18AA516078A7AC6DD67A340';
  EMB_10 = (* hid_k2b1 *)
    '12000A0A00000002A4F77FFE601032EA030C00FF2A00000090400080E0B2C72544FC839FD0A4B1107DF9E5AAEE228D8E489F6AC488FDCA2A74BD3F4F' +
    '33E92CFB2D1846F2F467D94CCCB7401A020F0A8C386C98851B80CEEE6D4BAA1E0B90ECB6E8DFD228714CC3B7C9124C038836852DE189EAD8DE6AAEC6' +
    '6CA615DA1AFF3371951275E0C4EFDB20B1AB881DFBFB3E862DB44B2CFF491B83EB9CBE0D4ECCA95B3C20A5F236DD18498DFB416AA29FCB5F6808E644' +
    'EFBA9B2BA8849962F14927AF3134E511639665C45948BD58F160720B0263A1B30A1771694B1629D0929EB55E1914D409A5A89680336DBD34066D409E' +
    '34FA1DBFFFFD9E067EFFD4DC636D2A4AB745648B94346B21BFFFFC13FB207F9D96829155B26CA2F4724EA0983E540C8C802A53881632DE4C1E51677B' +
    'E7FBAB4333A30E78F5A5E5D225DB209C99ABD982B37AA2835845E232730375E12A3970C5CEC618C63873AAD7FFA5AEA3484F348A8DAA73EB260468CE' +
    'F5764AFB12F08DD38119C3D1F9F9CA6522AFE01F573D61C0DA8BEF2948107CC8866F7E2586B2EDEB91F9D5F4D428DF77AA62F4C151539952EF184FBB' +
    '94BA010E9EDC849D2C9F269DA6B23EF47A7CF2F22BC44BF8EED801952723B4ECD646FE3BE253748A6DA81ED3F0DF2512CDB2D4362387EAAE892A402F' +
    'CADBD5EECEF8555BAF91475D52D2D8E9A25F5B319A500D44584B3A12001A0188';
  EmbNames: array[0..EMB_COUNT - 1] of string = ('ll_tiny', 'a_odd', 'tiny_q', 'tiny_q422', 'e_s420', 'e_s444_10', 'e_scr', 'e_mono12', 'e_pal', 'e_pal420', 'hid_k2b1');
  EmbHex: array[0..EMB_COUNT - 1] of string = (EMB_0, EMB_1, EMB_2, EMB_3, EMB_4, EMB_5, EMB_6, EMB_7, EMB_8, EMB_9, EMB_10);
  EmbW: array[0..EMB_COUNT - 1] of Integer = (17, 17, 17, 17, 40, 40, 40, 40, 64, 64, 40);
  EmbH: array[0..EMB_COUNT - 1] of Integer = (9, 9, 9, 9, 24, 24, 24, 24, 40, 40, 24);
  EmbBd: array[0..EMB_COUNT - 1] of Integer = (8, 8, 8, 8, 8, 10, 8, 12, 8, 8, 8);
  EmbSamples: array[0..EMB_COUNT - 1] of Integer = (459, 459, 459, 315, 1440, 2880, 2880, 960, 7680, 3840, 1440);
  EmbHash: array[0..EMB_COUNT - 1] of Cardinal = ($7706FA9A, $93AEC362, $4A4C025E, $4BCBA7A7, $883A589E, $7817EAEF, $6C9E3683, $A98955EB, $8ECBB26D, $B324F1AD, $106D66C9);
  EMB_INTER = (* sequence header + inter frame only *)
    '12000A0A00000002A4F77FFE601032C20732133003C080000046BC0000024000008000DD1064';

var
  Passed, Failed, Skipped: Integer;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

function IMin(A, B: Integer): Integer;
begin
  if A < B then Result := A else Result := B;
end;

function HexToBytes(const S: string): TBytes;
var
  I, N: Integer;
begin
  N := Length(S) div 2;
  Result := nil;
  SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := StrToInt('$' + Copy(S, I * 2 + 1, 2));
end;

function ReadFileBytes(const FileName: string): TBytes;
var
  F: TFileStream;
begin
  Result := nil;
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then
      F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

procedure WriteFileBytes(const FileName: string; const B: TBytes);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmCreate);
  try
    if Length(B) > 0 then
      F.WriteBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
end;

function NumPlanes(const Img: TAv1Image): Integer;
begin
  if Img.Mono then Result := 1 else Result := 3;
end;

(* FNV-1a over all samples (planes in order, each sample as 2 bytes little endian) *)
function ImageHash(const Img: TAv1Image; out Samples: Integer): Cardinal;
var
  P, X, Y, V: Integer;
  H: Cardinal;
begin
  H := $811C9DC5;
  Samples := 0;
  for P := 0 to NumPlanes(Img) - 1 do
    for Y := 0 to Img.Planes[P].Height - 1 do
      for X := 0 to Img.Planes[P].Width - 1 do
      begin
        V := Img.Planes[P].Data[Y * Img.Planes[P].Stride + X];
        H := Cardinal((Int64(H xor Cardinal(V and 255)) * 16777619) and $FFFFFFFF);
        H := Cardinal((Int64(H xor Cardinal(V shr 8)) * 16777619) and $FFFFFFFF);
        Inc(Samples);
      end;
  Result := H;
end;

(* compares with dav1d raw output; returns number of differing samples, -1 on size mismatch *)
function CompareYuv(const Img: TAv1Image; const Ref: TBytes; out Msg: string): Integer;
var
  P, X, Y, V, Bpp, Ofs, W, H: Integer;
begin
  Result := 0;
  Msg := '';
  if Img.BitDepth > 8 then Bpp := 2 else Bpp := 1;
  Ofs := 0;
  for P := 0 to NumPlanes(Img) - 1 do
  begin
    W := Img.Planes[P].Width;
    H := Img.Planes[P].Height;
    if Ofs + W * H * Bpp > Length(Ref) then
    begin
      Result := -1;
      Msg := 'reference too short';
      Exit;
    end;
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        if Bpp = 1 then
          V := Ref[Ofs]
        else
          V := Ref[Ofs] or (Ref[Ofs + 1] shl 8);
        Inc(Ofs, Bpp);
        if Img.Planes[P].Data[Y * Img.Planes[P].Stride + X] <> V then
        begin
          if Result = 0 then
            Msg := Format('first diff plane %d at %d,%d: %d vs %d',
              [P, X, Y, Img.Planes[P].Data[Y * Img.Planes[P].Stride + X], V]);
          Inc(Result);
        end;
      end;
  end;
  if Ofs <> Length(Ref) then
  begin
    Result := -1;
    Msg := Format('size mismatch: reference %d bytes, image %d', [Length(Ref), Ofs]);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Embedded streams                                                        *)
(* ---------------------------------------------------------------------- *)

procedure TestEmbedded;
var
  I, N: Integer;
  D, D2: TBytes;
  Img: TAv1Image;
  St: TAv1DecodeStats;
  O: TAv1DecodeOptions;
  Info: TAv1StreamInfo;
  H: Cardinal;
  Ok: Boolean;
begin
  for I := 0 to EMB_COUNT - 1 do
  begin
    D := HexToBytes(EmbHex[I]);
    Ok := True;
    try
      Av1DecodeStill(D, 0, Length(D), Img);
    except
      on E: Exception do
      begin
        Ok := False;
        WriteLn('  ', EmbNames[I], ': ', E.ClassName, ': ', E.Message);
      end;
    end;
    Check(Ok, 'decode ' + EmbNames[I]);
    if not Ok then
      Continue;
    Check((Img.Width = EmbW[I]) and (Img.Height = EmbH[I]), 'size ' + EmbNames[I]);
    Check(Img.BitDepth = EmbBd[I], 'bit depth ' + EmbNames[I]);
    H := ImageHash(Img, N);
    Check(N = EmbSamples[I], 'sample count ' + EmbNames[I]);
    Check(H = EmbHash[I], 'bit exact vs dav1d: ' + EmbNames[I]);
    (* strict padding: conformant encoders produce exact padding *)
    FillChar(O, SizeOf(O), 0);
    O.StrictPadding := True;
    Ok := True;
    try
      Av1DecodeStillEx(D, 0, Length(D), O, Img, St);
    except
      Ok := False;
    end;
    Check(Ok and (St.PaddingErrors = 0) and (St.Tiles >= 1), 'symbol padding ' + EmbNames[I]);
    (* parse only and no post filter paths *)
    O.ParseOnly := True;
    Ok := True;
    try
      Av1DecodeStillEx(D, 0, Length(D), O, Img, St);
    except
      Ok := False;
    end;
    Check(Ok and (Img.Width = EmbW[I]), 'parse only ' + EmbNames[I]);
    FillChar(O, SizeOf(O), 0);
    O.NoPostFilter := True;
    O.NoFilmGrain := True;
    Ok := True;
    try
      Av1DecodeStillEx(D, 0, Length(D), O, Img, St);
    except
      Ok := False;
    end;
    Check(Ok and (Img.Height = EmbH[I]), 'no post filter ' + EmbNames[I]);
    (* offset inside a larger buffer *)
    SetLength(D2, Length(D) + 37);
    FillChar(D2[0], Length(D2), $5A);
    Move(D[0], D2[17], Length(D));
    Ok := True;
    try
      Av1DecodeStill(D2, 17, Length(D), Img);
    except
      Ok := False;
    end;
    Check(Ok and (ImageHash(Img, N) = EmbHash[I]), 'decode at offset ' + EmbNames[I]);
    (* sequence header *)
    Check(Av1ParseSequenceHeader(D2, 17, Length(D), Info), 'seq header ' + EmbNames[I]);
    Check((Info.BitDepth = EmbBd[I]) and (Length(Info.SeqHeaderObu) > 2) and
      ((Info.SeqHeaderObu[0] shr 3) and 15 = 1), 'seq header fields ' + EmbNames[I]);
  end;
end;

procedure ExpectFormatError(const D: TBytes; Ofs, Len: Integer; const Name: string);
var
  Img: TAv1Image;
  Cls: string;
begin
  Cls := 'none';
  try
    Av1DecodeStill(D, Ofs, Len, Img);
  except
    on E: Exception do
      Cls := E.ClassName;
  end;
  Check(Cls = EImgFormat.ClassName, Name + ' -> EImgFormat (got ' + Cls + ')');
end;

procedure TestErrors;
var
  D, E: TBytes;
  Info: TAv1StreamInfo;
begin
  D := HexToBytes(EMB_INTER);
  ExpectFormatError(D, 0, Length(D), 'inter frame');
  Check(Av1ParseSequenceHeader(D, 0, Length(D), Info), 'seq header of inter stream');
  SetLength(E, 0);
  ExpectFormatError(E, 0, 0, 'empty');
  D := HexToBytes(EmbHex[0]);
  ExpectFormatError(D, -1, 4, 'negative offset');
  ExpectFormatError(D, 0, Length(D) + 1, 'length beyond buffer');
  ExpectFormatError(D, 0, 6, 'sequence header only');
  ExpectFormatError(D, 2, Length(D) - 2 - 12, 'truncated frame');
  SetLength(E, 64);
  FillChar(E[0], 64, $FF);
  ExpectFormatError(E, 0, 64, 'garbage $FF');
  FillChar(E[0], 64, 0);
  ExpectFormatError(E, 0, 64, 'zeros');
  Check(not Av1ParseSequenceHeader(E, 0, 64, Info), 'no seq header in zeros');
  Check(not Av1ParseSequenceHeader(E, 10, 100, Info), 'seq header bad range');
end;

(* ---------------------------------------------------------------------- *)
(* Fuzzing                                                                 *)
(* ---------------------------------------------------------------------- *)

var
  FuzzSeed: Cardinal = 12345;
  FuzzOk, FuzzFmt, FuzzOther, FuzzInternal: Integer;

function FuzzRand(N: Integer): Integer;
begin
  FuzzSeed := Cardinal((Int64(FuzzSeed) * 1103515245 + 12345) and $FFFFFFFF);
  Result := Integer((FuzzSeed shr 8) mod Cardinal(N));
end;

procedure FuzzOne(const D: TBytes; const Name: string);
var
  Img: TAv1Image;
  T0: TDateTime;
  Ms: Int64;
begin
  T0 := Now;
  try
    Av1DecodeStill(D, 0, Length(D), Img);
    Inc(FuzzOk);
  except
    on E: EImgFormat do
    begin
      Inc(FuzzFmt);
      (* a range check / access violation converted to EImgFormat by the decoder: a robustness bug *)
      if Pos('(internal ', E.Message) > 0 then
      begin
        Inc(FuzzInternal);
        if FuzzInternal <= 20 then
          WriteLn('  fuzz internal error ', Name, ': ', E.Message);
      end;
    end;
    on E: Exception do
    begin
      Inc(FuzzOther);
      WriteLn('FAIL fuzz ', Name, ': ', E.ClassName, ': ', E.Message);
    end;
  end;
  Ms := Round((Now - T0) * 86400000.0);
  if Ms > 20000 then
    WriteLn('WARN fuzz ', Name, ' took ', Ms, ' ms');
end;

procedure FuzzStream(const Src: TBytes; const Name: string; Iter: Integer);
var
  D: TBytes;
  I, K, N, P: Integer;
begin
  if Length(Src) < 4 then
    Exit;
  (* truncations *)
  N := Length(Src);
  for I := 1 to IMin(Iter, N - 1) do
  begin
    if N <= Iter then K := I else K := 1 + FuzzRand(N - 1);
    D := Copy(Src, 0, K);
    FuzzOne(D, Name + ' trunc ' + IntToStr(K));
  end;
  (* bit flips, byte damage, bursts *)
  for I := 1 to Iter do
  begin
    D := Copy(Src, 0, N);
    case FuzzRand(4) of
      0: begin
           P := FuzzRand(N);
           D[P] := D[P] xor (1 shl FuzzRand(8));
         end;
      1: for K := 0 to FuzzRand(8) do
           D[FuzzRand(N)] := FuzzRand(256);
      2: begin
           P := FuzzRand(N);
           for K := P to IMin(N - 1, P + FuzzRand(32)) do
             D[K] := FuzzRand(256);
         end;
    else
      begin
        (* damage the headers (first 24 bytes) *)
        P := FuzzRand(IMin(N, 24));
        D[P] := D[P] xor (1 shl FuzzRand(8));
      end;
    end;
    FuzzOne(D, Name + ' damage ' + IntToStr(I));
  end;
end;


procedure TestFuzzEmbedded(Iter: Integer);
var
  I: Integer;
begin
  FuzzOk := 0;
  FuzzFmt := 0;
  FuzzOther := 0;
  FuzzInternal := 0;
  for I := 0 to EMB_COUNT - 1 do
    FuzzStream(HexToBytes(EmbHex[I]), EmbNames[I], Iter);
  FuzzStream(HexToBytes(EMB_INTER), 'inter', Iter div 4);
  WriteLn(Format('  fuzz (embedded): %d decoded, %d EImgFormat (%d of them internal errors), %d other exceptions',
    [FuzzOk, FuzzFmt, FuzzInternal, FuzzOther]));
  Check(FuzzOther = 0, 'fuzz embedded: only EImgFormat');
  Check(FuzzInternal = 0, 'fuzz embedded: no internal (range / access) errors');
end;

(* ---------------------------------------------------------------------- *)
(* Corpus                                                                  *)
(* ---------------------------------------------------------------------- *)

procedure TestCorpus(const Dir: string; FuzzIter: Integer);
var
  SR: TSearchRec;
  Name, Msg: string;
  D, Ref: TBytes;
  Img: TAv1Image;
  N, Count, Bad: Integer;
  T0: TDateTime;
  Ok: Boolean;
begin
  Count := 0;
  Bad := 0;
  T0 := Now;
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*.obu', faAnyFile, SR) = 0 then
  begin
    repeat
      Name := IncludeTrailingPathDelimiter(Dir) + SR.Name;
      if not FileExists(ChangeFileExt(Name, '.yuv')) then
        Continue;
      D := ReadFileBytes(Name);
      Ref := ReadFileBytes(ChangeFileExt(Name, '.yuv'));
      Ok := True;
      Msg := '';
      try
        Av1DecodeStill(D, 0, Length(D), Img);
      except
        on E: Exception do
        begin
          Ok := False;
          Msg := E.ClassName + ': ' + E.Message;
        end;
      end;
      if Ok then
      begin
        N := CompareYuv(Img, Ref, Msg);
        Ok := N = 0;
        if N > 0 then
          Msg := IntToStr(N) + ' samples differ, ' + Msg;
      end;
      Inc(Count);
      if not Ok then
      begin
        Inc(Bad);
        WriteLn('  corpus ', SR.Name, ': ', Msg);
      end;
      Check(Ok, 'corpus bit exact: ' + SR.Name);
      if FuzzIter > 0 then
        FuzzStream(D, SR.Name, FuzzIter);
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  WriteLn(Format('  corpus %s: %d streams, %d bit exact, %d failed (%.1f s)',
    [Dir, Count, Count - Bad, Bad, (Now - T0) * 86400.0]));
  if FuzzIter > 0 then
  begin
    WriteLn(Format('  fuzz (corpus): %d decoded, %d EImgFormat (%d of them internal errors), %d other exceptions',
      [FuzzOk, FuzzFmt, FuzzInternal, FuzzOther]));
    Check(FuzzOther = 0, 'fuzz corpus: only EImgFormat');
    Check(FuzzInternal = 0, 'fuzz corpus: no internal (range / access) errors');
  end;
  if Count = 0 then
  begin
    WriteLn('SKIP: no <name>.obu + <name>.yuv pairs in ', Dir);
    Inc(Skipped);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Corpus generation with avifenc + dav1d (Unix / FPC only)                *)
(* ---------------------------------------------------------------------- *)

{$IFDEF FPC}{$IFDEF UNIX}
{$DEFINE CAN_GENERATE}
{$ENDIF}{$ENDIF}

{$IFDEF CAN_GENERATE}
function FindTool(const Name: string): string;
begin
  Result := FileSearch(Name, GetEnvironmentVariable('PATH'));
end;

function Sh(const Cmd: string): Boolean;
begin
  Result := ExecuteProcess('/bin/sh', ['-c', Cmd + ' >/dev/null 2>&1']) = 0;
end;

function BE32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or
    (Cardinal(D[P + 2]) shl 8) or Cardinal(D[P + 3]);
end;

function BEn(const D: TBytes; P, N: Integer): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to N - 1 do
    Result := (Result shl 8) or D[P + I];
end;

(* minimal AVIF primary item extraction (meta / pitm / iloc, construction method 0) *)
function ExtractPrimaryItem(const F: TBytes): TBytes;
var
  P, E, Sz, MS, ME, BP, BE, Ver, OffSz, LenSz, BaseSz, IdxSz, Cnt, I, J, ExtCnt, Item,
  Pitm, DataRef, Q, R: Integer;
  Base, ExtOfs, ExtLen: Int64;
  Typ: string;
begin
  Result := nil;
  P := 0;
  MS := -1;
  ME := -1;
  while P + 8 <= Length(F) do
  begin
    Sz := BE32(F, P);
    Typ := Chr(F[P + 4]) + Chr(F[P + 5]) + Chr(F[P + 6]) + Chr(F[P + 7]);
    if Sz < 8 then Exit;
    if Typ = 'meta' then
    begin
      MS := P + 12;
      ME := P + Sz;
    end;
    Inc(P, Sz);
  end;
  if MS < 0 then Exit;
  Pitm := 1;
  P := MS;
  while P + 8 <= ME do
  begin
    Sz := BE32(F, P);
    Typ := Chr(F[P + 4]) + Chr(F[P + 5]) + Chr(F[P + 6]) + Chr(F[P + 7]);
    if Sz < 8 then Exit;
    if Typ = 'pitm' then
    begin
      if F[P + 8] = 0 then Pitm := BEn(F, P + 12, 2) else Pitm := BE32(F, P + 12);
    end;
    Inc(P, Sz);
  end;
  P := MS;
  while P + 8 <= ME do
  begin
    Sz := BE32(F, P);
    Typ := Chr(F[P + 4]) + Chr(F[P + 5]) + Chr(F[P + 6]) + Chr(F[P + 7]);
    BP := P + 8;
    BE := P + Sz;
    if Typ = 'iloc' then
    begin
      Ver := F[BP];
      Q := BP + 4;
      OffSz := F[Q] shr 4;
      LenSz := F[Q] and 15;
      BaseSz := F[Q + 1] shr 4;
      if Ver >= 1 then IdxSz := F[Q + 1] and 15 else IdxSz := 0;
      Inc(Q, 2);
      if Ver < 2 then
      begin
        Cnt := BEn(F, Q, 2);
        Inc(Q, 2);
      end
      else
      begin
        Cnt := BE32(F, Q);
        Inc(Q, 4);
      end;
      for I := 0 to Cnt - 1 do
      begin
        if Ver < 2 then
        begin
          Item := BEn(F, Q, 2);
          Inc(Q, 2);
        end
        else
        begin
          Item := BE32(F, Q);
          Inc(Q, 4);
        end;
        if Ver >= 1 then Inc(Q, 2);  (* construction method *)
        DataRef := BEn(F, Q, 2);
        Inc(Q, 2);
        Base := BEn(F, Q, BaseSz);
        Inc(Q, BaseSz);
        ExtCnt := BEn(F, Q, 2);
        Inc(Q, 2);
        for J := 0 to ExtCnt - 1 do
        begin
          Inc(Q, IdxSz);
          ExtOfs := BEn(F, Q, OffSz);
          Inc(Q, OffSz);
          ExtLen := BEn(F, Q, LenSz);
          Inc(Q, LenSz);
          if (Item = Pitm) and (DataRef = 0) then
          begin
            R := Length(Result);
            SetLength(Result, R + Integer(ExtLen));
            Move(F[Integer(Base + ExtOfs)], Result[R], Integer(ExtLen));
          end;
        end;
      end;
    end;
    Inc(P, Sz);
    if BE = 0 then ;
  end;
end;

(* synthetic Y4M source: Fmt = 0 mono, 1 420, 2 422, 3 444 *)
procedure WriteY4M(const FileName: string; W, H, Fmt, Depth: Integer; Screen: Boolean);
const
  FmtName: array[0..3] of string = ('mono', '420', '422', '444');
var
  S: TFileStream;
  Hdr: AnsiString;
  P, X, Y, PW, PH, V, Mx: Integer;
  Row: TBytes;
  Seed: Cardinal;
begin
  Hdr := 'YUV4MPEG2 W' + AnsiString(IntToStr(W)) + ' H' + AnsiString(IntToStr(H)) +
    ' F25:1 Ip A1:1 C' + AnsiString(FmtName[Fmt]);
  if Depth > 8 then
    Hdr := Hdr + 'p' + AnsiString(IntToStr(Depth));
  Hdr := Hdr + #10 + 'FRAME' + #10;
  Mx := (1 shl Depth) - 1;
  Seed := 7;
  S := TFileStream.Create(FileName, fmCreate);
  try
    S.WriteBuffer(Hdr[1], Length(Hdr));
    for P := 0 to 2 do
    begin
      if (P > 0) and (Fmt = 0) then Break;
      PW := W;
      PH := H;
      if P > 0 then
      begin
        if Fmt <= 2 then PW := (W + 1) div 2;
        if Fmt = 1 then PH := (H + 1) div 2;
      end;
      if Depth > 8 then SetLength(Row, PW * 2) else SetLength(Row, PW);
      for Y := 0 to PH - 1 do
      begin
        for X := 0 to PW - 1 do
        begin
          Seed := Cardinal((Int64(Seed) * 1103515245 + 12345) and $FFFFFFFF);
          if Screen then
          begin
            if ((X div 6 + Y div 9) mod 5 = 0) or ((X * 7 + Y * 3) mod 23 < 2) then
              V := (P * 80 + 30)
            else if (X div 20 + Y div 16) mod 3 = 0 then
              V := 230 - P * 40
            else
              V := 250;
            V := V * Mx div 255;
          end
          else
            V := Round((Sin(X / (9.0 + P) + Y / 23.0) * 0.35 + 0.5 + (Y / (PH + 1.0)) * 0.1) * Mx) +
              Integer((Seed shr 16) mod 9) * (Mx div 255 + 1) - 4;
          if V < 0 then V := 0;
          if V > Mx then V := Mx;
          if Depth > 8 then
          begin
            Row[X * 2] := V and 255;
            Row[X * 2 + 1] := V shr 8;
          end
          else
            Row[X] := V;
        end;
        S.WriteBuffer(Row[0], Length(Row));
      end;
    end;
  finally
    S.Free;
  end;
end;

function GenerateCorpus(const Dir: string): Boolean;
type
  TGenCase = record
    Name: string;
    W, H, Fmt, Depth: Integer;
    Screen: Boolean;
    Args: string;
  end;
const
  NCASES = 14;
  Cases: array[0..NCASES - 1] of TGenCase = (
    (Name: 'g_ll444'; W: 99; H: 67; Fmt: 3; Depth: 8; Screen: False; Args: '-l -s 6'),
    (Name: 'g_ll444_10'; W: 64; H: 50; Fmt: 3; Depth: 10; Screen: False; Args: '-l -s 6'),
    (Name: 'g_q420'; W: 161; H: 97; Fmt: 1; Depth: 8; Screen: False; Args: '-q 50 -s 6'),
    (Name: 'g_q422_10'; W: 130; H: 70; Fmt: 2; Depth: 10; Screen: False; Args: '-q 40 -s 6'),
    (Name: 'g_q444_12'; W: 90; H: 90; Fmt: 3; Depth: 12; Screen: False; Args: '-q 60 -s 6'),
    (Name: 'g_mono'; W: 120; H: 77; Fmt: 0; Depth: 8; Screen: False; Args: '-q 40 -s 6'),
    (Name: 'g_scr444'; W: 160; H: 96; Fmt: 3; Depth: 8; Screen: True; Args: '-q 60 -s 4 -a tune-content=screen'),
    (Name: 'g_scr420'; W: 160; H: 96; Fmt: 1; Depth: 8; Screen: True; Args: '-q 40 -s 4 -a tune-content=screen'),
    (Name: 'g_tiles'; W: 300; H: 280; Fmt: 1; Depth: 8; Screen: False;
      Args: '-q 50 -s 8 --tilerowslog2 1 --tilecolslog2 1'),
    (Name: 'g_grain'; W: 128; H: 96; Fmt: 1; Depth: 8; Screen: False; Args: '-q 50 -s 6 -a denoise-noise-level=25'),
    (Name: 'g_qm'; W: 128; H: 96; Fmt: 1; Depth: 8; Screen: False; Args: '-q 50 -s 6 -a enable-qm=1'),
    (Name: 'g_s0'; W: 64; H: 48; Fmt: 1; Depth: 8; Screen: False; Args: '-q 50 -s 0'),
    (Name: 'g_s10'; W: 200; H: 120; Fmt: 3; Depth: 8; Screen: False; Args: '-q 30 -s 10'),
    (Name: 'g_dq'; W: 200; H: 150; Fmt: 1; Depth: 8; Screen: False; Args: '-q 40 -s 6 -a deltaq-mode=3'));
var
  Enc, Dav, Base, Avif, Obu: string;
  I, N: Integer;
  F, D: TBytes;
begin
  Result := False;
  Enc := FindTool('avifenc');
  Dav := FindTool('dav1d');
  if (Enc = '') or (Dav = '') then
    Exit;
  ForceDirectories(Dir);
  N := 0;
  for I := 0 to NCASES - 1 do
  begin
    Base := IncludeTrailingPathDelimiter(Dir) + Cases[I].Name;
    WriteY4M(Base + '.y4m', Cases[I].W, Cases[I].H, Cases[I].Fmt, Cases[I].Depth, Cases[I].Screen);
    Avif := Base + '.avif';
    Obu := Base + '.obu';
    if not Sh(Enc + ' ' + Cases[I].Args + ' "' + Base + '.y4m" "' + Avif + '"') then
    begin
      WriteLn('  (avifenc failed for ', Cases[I].Name, ')');
      Continue;
    end;
    F := ExtractPrimaryItem(ReadFileBytes(Avif));
    if Length(F) = 0 then
      Continue;
    (* temporal delimiter first, as dav1d's section 5 demuxer expects *)
    SetLength(D, Length(F) + 2);
    D[0] := $12;
    D[1] := 0;
    Move(F[0], D[2], Length(F));
    WriteFileBytes(Obu, D);
    if not Sh(Dav + ' -q -i "' + Obu + '" --demuxer section5 -o "' + Base + '.yuv"') then
    begin
      WriteLn('  (dav1d failed for ', Cases[I].Name, ')');
      DeleteFile(Obu);
      Continue;
    end;
    DeleteFile(Base + '.y4m');
    Inc(N);
  end;
  Result := N > 0;
end;

procedure RemoveCorpus(const Dir: string);
var
  SR: TSearchRec;
begin
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + 'g_*', faAnyFile, SR) = 0 then
  begin
    repeat
      DeleteFile(IncludeTrailingPathDelimiter(Dir) + SR.Name);
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  RemoveDir(Dir);
end;
{$ENDIF}

(* ---------------------------------------------------------------------- *)
(* Timing                                                                  *)
(* ---------------------------------------------------------------------- *)

procedure TestBig(const FileName: string);
var
  D, Ref: TBytes;
  Img: TAv1Image;
  St: TAv1DecodeStats;
  O: TAv1DecodeOptions;
  T0: TDateTime;
  TParse, TNoPost, TFull: Double;
  Msg: string;
  N: Integer;
begin
  D := ReadFileBytes(FileName);
  FillChar(O, SizeOf(O), 0);
  O.ParseOnly := True;
  T0 := Now;
  Av1DecodeStillEx(D, 0, Length(D), O, Img, St);
  TParse := (Now - T0) * 86400.0;
  O.ParseOnly := False;
  O.NoPostFilter := True;
  T0 := Now;
  Av1DecodeStillEx(D, 0, Length(D), O, Img, St);
  TNoPost := (Now - T0) * 86400.0;
  T0 := Now;
  Av1DecodeStill(D, 0, Length(D), Img);
  TFull := (Now - T0) * 86400.0;
  WriteLn(Format('  big %s: %dx%d %d-bit, %d tiles, %d blocks', [ExtractFileName(FileName),
    Img.Width, Img.Height, Img.BitDepth, St.Tiles, St.Blocks]));
  WriteLn(Format('  timing: parse %.2f s, parse+reconstruct %.2f s, full decode %.2f s',
    [TParse, TNoPost, TFull]));
  if FileExists(ChangeFileExt(FileName, '.yuv')) then
  begin
    Ref := ReadFileBytes(ChangeFileExt(FileName, '.yuv'));
    N := CompareYuv(Img, Ref, Msg);
    if N <> 0 then
      WriteLn('  ', Msg);
    Check(N = 0, 'big bit exact');
  end;
end;

(* ---------------------------------------------------------------------- *)

var
  I, FuzzIter: Integer;
  CorpusDir, BigFile, TmpDir: string;
begin
  Passed := 0;
  Failed := 0;
  Skipped := 0;
  FuzzIter := 0;
  CorpusDir := GetEnvironmentVariable('AV1DEC_CORPUS');
  BigFile := GetEnvironmentVariable('AV1DEC_BIG');
  I := 1;
  while I <= ParamCount do
  begin
    if ParamStr(I) = '--fuzz' then
    begin
      Inc(I);
      FuzzIter := StrToIntDef(ParamStr(I), 0);
    end
    else if ParamStr(I) = '--big' then
    begin
      Inc(I);
      BigFile := ParamStr(I);
    end
    else
      CorpusDir := ParamStr(I);
    Inc(I);
  end;

  WriteLn('embedded streams');
  TestEmbedded;
  WriteLn('errors');
  TestErrors;
  WriteLn('fuzz');
  TestFuzzEmbedded(300);

  if CorpusDir <> '' then
  begin
    WriteLn('corpus');
    TestCorpus(CorpusDir, FuzzIter);
  end
  else
  begin
{$IFDEF CAN_GENERATE}
    TmpDir := IncludeTrailingPathDelimiter(GetTempDir) + 'testav1dec_' + IntToStr(GetProcessID);
    WriteLn('corpus (generated with avifenc + dav1d in ', TmpDir, ')');
    if GenerateCorpus(TmpDir) then
    begin
      TestCorpus(TmpDir, FuzzIter);
      RemoveCorpus(TmpDir);
    end
    else
    begin
      WriteLn('SKIP: avifenc / dav1d not found, no corpus test');
      Inc(Skipped);
    end;
{$ELSE}
    TmpDir := '';
    WriteLn('SKIP: no corpus dir given (corpus generation needs FPC on Unix)');
    Inc(Skipped);
{$ENDIF}
  end;

  if BigFile <> '' then
  begin
    WriteLn('big');
    if FileExists(BigFile) then
      TestBig(BigFile)
    else
    begin
      WriteLn('SKIP: ', BigFile, ' not found');
      Inc(Skipped);
    end;
  end;

  WriteLn(Format('passed %d, failed %d, skipped %d', [Passed, Failed, Skipped]));
  if Failed > 0 then
    Halt(1);
end.
