program TestJpegCmyk;

(*
  FMXPaint - tests for the Pascal JPEG decoder (ImgJpegDec), CMYK -> sRGB
  conversion (ImgCmyk) and colour-managed CMYK / YCCK JPEG loading
  (ImgJpegCmyk).

    TestJpegCmyk                 self-contained tests (incl. a fuzz run)
    TestJpegCmyk --dump DIR      writes the generic CMYK and sRGB profiles
    TestJpegCmyk DIR             also compares against libjpeg-turbo and
                                 LittleCMS results made by
                                 tests/TestJpegCmyk_ref.py DIR
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgIcc, ImgIccIO, ImgTiff, ImgCmyk, ImgJpegDec, ImgJpegCmyk, ImgPdf;

var
  Passed, Failed: Integer;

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

function ReadFileBytes(const FN: string): TBytes;
var
  FS: TFileStream;
begin
  Result := nil;
  FS := TFileStream.Create(FN, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, FS.Size);
    if Length(Result) > 0 then FS.ReadBuffer(Result[0], Length(Result));
  finally
    FS.Free;
  end;
end;

procedure WriteFileBytes(const FN: string; const B: TBytes);
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FN, fmCreate);
  try
    if Length(B) > 0 then FS.WriteBuffer(B[0], Length(B));
  finally
    FS.Free;
  end;
end;

var
  CrcTab: array[0..255] of Cardinal;

function Crc32(const B: TBytes): Cardinal;
var
  I, K: Integer;
  C: Cardinal;
begin
  if CrcTab[1] = 0 then
    for I := 0 to 255 do
    begin
      C := I;
      for K := 0 to 7 do
        if C and 1 <> 0 then C := $EDB88320 xor (C shr 1) else C := C shr 1;
      CrcTab[I] := C;
    end;
  C := $FFFFFFFF;
  for I := 0 to High(B) do C := CrcTab[(C xor B[I]) and $FF] xor (C shr 8);
  Result := C xor $FFFFFFFF;
end;

function HexToBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do Result[I] := StrToInt('$' + Copy(S, I * 2 + 1, 2));
end;

const
  (* 21x13 YCCK JPEG (ImageMagick, sampling 2x2,1x1,1x1,2x2, jpegtran
     -progressive -restart 1, i.e. every 2 MCUs); libjpeg-turbo's raw CMYK has CRC32 1133649846 *)
  TinyHex =
    'FFD8FFEE000E41646F626500640000000002FFDB0043000D090A0B0A080D0B0A0B0E0E0D0F13201513121213271C1E17' +
    '202E2931302E292D2C333A4A3E333646372C2D405741464C4E525352323E5A615A50604A51524FFFDB0043010E0E0E13' +
    '1113261515264F352D354F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F4F' +
    '4F4F4F4F4F4F4F4F4F4F4F4FFFC2001408000D001504012200021101031101042200FFC4001600010101000000000000' +
    '00000000000000000405FFC400160101010100000000000000000000000000000203FFDD00040002FFDA000E04010002' +
    '1003100400000001952A37D25AA928896BFFC40017100100030000000000000000000000000000011214FFDD00040003' +
    'FFDA0008010100010502D8D8D8FFD0AC2B0AC3FFC4001511010100000000000000000000000000000013FFDD00040002' +
    'FFDA0008010201010502A28FFFC400161100030000000000000000000000000000000114FFDA00080103010105028911' +
    '23FFC4001810000203000000000000000000000000000001021314FFDD00040003FFDA0008010400010502D0CD0CD0CF' +
    'FFD0AA25512A89FFC400161001010100000000000000000000000000004110FFDA0008010100063F02AAAFFFD0DFFFC4' +
    '0014110100000000000000000000000000000010FFDD00040002FFDA0008010201063F023FFFC4001411010000000000' +
    '0000000000000000000010FFDA0008010301063F023FFFC40014100100000000000000000000000000000010FFDD0004' +
    '0003FFDA0008010400063F027FFFD07FFFC4001710000301000000000000000000000000000011F110FFDA0008010100' +
    '013F2148120483FFD0DABFFFC4001511010100000000000000000000000000000011FFDD00040002FFDA000801020101' +
    '3F21B5BFFFC40014110100000000000000000000000000000010FFDA0008010301013F2117FFC4001610010101000000' +
    '00000000000000000000007110FFDD00040003FFDA0008010400013F21A28A3FFFD0DABFFFDD00040002FFDA000E0401' +
    '00020003000400000010380E0FFFC400161001010100000000000000000000000000006191FFDD00040003FFDA000801' +
    '0100013F10968968968FFFD082083FFFC40014110100000000000000000000000000000010FFDD00040002FFDA000801' +
    '0201013F1003FFC4001511010100000000000000000000000000000061FFDA0008010301013F10BAEFFFC40018100002' +
    '030000000000000000000000000000610191A1FFDD00040003FFDA0008010400013F105D645D645D64FFD05E0BC1787F' +
    'FFD9';
  TinyCrc = 1133649846;

function TinyJpeg: TBytes;
begin
  Result := HexToBytes(TinyHex);
end;

procedure TestTiny;
var
  Info: TJpegInfo;
  S: TBytes;
  R: TRaster;
  Note: string;
begin
  Check(JpegReadInfo(TinyJpeg, Info) and (Info.Components = 4) and (Info.Width = 21) and (Info.Height = 13),
    'tiny: header read (21x13, 4 components)');
  Check(Info.Progressive and (Info.Color = jcYCCK) and Info.Inverted and (Info.RestartInterval = 2),
    'tiny: progressive YCCK with Adobe marker and restart interval');
  Check(JpegIsFourComponent(TinyJpeg), 'tiny: JpegIsFourComponent');
  JpegDecode(TinyJpeg, Info, S);
  Check(Length(S) = 21 * 13 * 4, 'tiny: sample count');
  Check(Crc32(S) = TinyCrc, Format('tiny: raw CMYK matches libjpeg-turbo bit for bit (crc %u)', [Crc32(S)]));
  R := JpegCmykDecode(TinyJpeg, Note);
  try
    Check((R <> nil) and (R.Width = 21) and (Pos(CmykDefaultProfileName, Note) > 0),
      'tiny: converted through the generic profile: ' + Note);
    if R <> nil then
    begin
      with R.Pixels[10, 0] do
        Check((R > 200) and (G < 90) and (B < 90) and (A = 255),
          Format('tiny: top (gradient start) is red (%d,%d,%d)', [R, G, B]));
      with R.Pixels[10, 12] do
        Check((R < 90) and (G > 150) and (B > 150),
          Format('tiny: bottom (gradient end) is cyan (%d,%d,%d)', [R, G, B]));
    end;
  finally
    R.Free;
  end;
end;

procedure TestModelAndProfile;
var
  P: TIccProfile;
  B: TBytes;
  L, A, Bb: Double;
  Src: array[0..15] of Byte;
  Px: array[0..3] of TPixel;
  I: Integer;
begin
  CmykModelLab(0, 0, 0, 0, L, A, Bb);
  Check((Abs(L - 100) < 0.01) and (Abs(A) < 0.01) and (Abs(Bb) < 0.01), 'model: paper is Lab 100,0,0');
  CmykModelLab(0, 0, 0, 1, L, A, Bb);
  Check((L > 10) and (L < 25), Format('model: K 100%% has L %.1f (FOGRA39 about 17)', [L]));
  CmykModelLab(1, 0, 0, 0, L, A, Bb);
  Check((L > 50) and (L < 62) and (A < -30) and (Bb < -40), Format('model: cyan Lab %.1f %.1f %.1f', [L, A, Bb]));
  B := CmykDefaultProfile;
  Check(IccIsValid(B) and (IccColorSpaceOf(B) = IccSigCMYK), 'generic profile: valid CMYK ICC');
  Check(IccDescription(B) = CmykDefaultProfileName, 'generic profile: description ' + IccDescription(B));
  P := TIccProfile.FromBytes(B);
  Check((P <> nil) and P.HasLut(True, iiPerceptual) and P.HasLut(True, iiRelative) and (P.PCS = ipLab),
    'generic profile: A2B0/A2B1 to Lab');
  P.Free;
  Check(CmykProfileUsable(B), 'generic profile usable');
  Check(not CmykProfileUsable(IccBuiltinProfile(ibSRGB)), 'an RGB profile is not a CMYK profile');
  (* conversion: white, black, alpha kept, inverted input *)
  FillChar(Src, SizeOf(Src), 0);
  Src[7] := 255;                         (* pixel 1: K 100% *)
  Src[8] := 255; Src[9] := 255; Src[10] := 255; Src[11] := 255;  (* pixel 2: all ink *)
  Src[12] := 255;                        (* pixel 3: cyan *)
  for I := 0 to 3 do Px[I] := MakePixel(1, 2, 3, 77);
  Check(CmykToBGRA(@Src[0], @Px[0], 4, nil, False, True), 'CmykToBGRA (generic profile)');
  Check((Px[0].R = 255) and (Px[0].G = 255) and (Px[0].B = 255), Format('paper -> white (%d,%d,%d)', [Px[0].R, Px[0].G, Px[0].B]));
  Check((Px[2].R < 8) and (Px[2].G < 8) and (Px[2].B < 8), Format('all inks -> black with BPC (%d,%d,%d)', [Px[2].R, Px[2].G, Px[2].B]));
  Check((Px[3].R < 30) and (Px[3].G > 130) and (Px[3].B > 200), Format('cyan (%d,%d,%d)', [Px[3].R, Px[3].G, Px[3].B]));
  Check((Px[0].A = 77) and (Px[3].A = 77), 'KeepAlpha keeps alpha');
  Src[0] := 255; Src[1] := 255; Src[2] := 255; Src[3] := 255;  (* inverted: no ink *)
  Check(CmykToBGRA(@Src[0], @Px[0], 1, nil, True), 'CmykToBGRA inverted');
  Check((Px[0].R = 255) and (Px[0].G = 255) and (Px[0].B = 255) and (Px[0].A = 255), 'inverted 255 = paper, A = 255');
end;

procedure TestTiffUntagged;
var
  M: TMemoryStream;
  Doc: TImgDocument;
  I: Integer;
  B: TBytes;

  procedure Tag(T, Ty, N, V: Cardinal);
  begin
    M.WriteBuffer(T, 2); M.WriteBuffer(Ty, 2); M.WriteBuffer(N, 4); M.WriteBuffer(V, 4);
  end;

begin
  (* a 2x1 untagged CMYK TIFF goes through the generic profile *)
  M := TMemoryStream.Create;
  try
    B := HexToBytes('49492A0008000000');
    M.WriteBuffer(B[0], 8);
    I := 8;
    M.WriteBuffer(I, 2);
    Tag(256, 3, 1, 2); Tag(257, 3, 1, 1); Tag(258, 3, 1, 8); Tag(259, 3, 1, 1);
    Tag(262, 3, 1, 5); Tag(273, 4, 1, 8 + 2 + 8 * 12 + 4); Tag(277, 3, 1, 4); Tag(279, 4, 1, 8);
    I := 0;
    M.WriteBuffer(I, 4);
    B := HexToBytes('00000000FF000000');
    M.WriteBuffer(B[0], 8);
    M.Position := 0;
    Doc := LoadImageFromStream(M, '.tif');
    try
      with Doc[0].Raster.Pixels[0, 0] do
        Check((R = 255) and (G = 255) and (B = 255), 'untagged CMYK TIFF: paper white');
      with Doc[0].Raster.Pixels[1, 0] do
        Check((R < 30) and (G > 130) and (B > 200) and (G < 200), Format('untagged CMYK TIFF: cyan via generic profile (%d,%d,%d)', [R, G, B]));
    finally
      Doc.Free;
    end;
  finally
    M.Free;
  end;
end;

(* malformed input: must raise EJpegDec or decode, never crash or hang *)
procedure Fuzz(const Seeds: array of TBytes; Iter: Integer);
var
  I, J, K, N, Ok, Err, Other, Slow: Integer;
  D: TBytes;
  Info: TJpegInfo;
  S: TBytes;
  T0: QWord;
  Note: string;
  R: TRaster;
  OldMax: Int64;
begin
  OldMax := JpegMaxPixels;
  JpegMaxPixels := 4 * 1000 * 1000;
  RandSeed := 1234;
  Ok := 0; Err := 0; Other := 0; Slow := 0;
  for I := 0 to Iter - 1 do
  begin
    D := Copy(Seeds[I mod Length(Seeds)], 0, MaxInt);
    case Random(6) of
      0: (* flip random bytes *)
        for J := 0 to Random(8) do
          D[Random(Length(D))] := Random(256);
      1: (* truncate *)
        SetLength(D, Random(Length(D)));
      2: (* zero a run *)
        begin
          K := Random(Length(D));
          for J := K to Min(High(D), K + Random(64)) do D[J] := 0;
        end;
      3: (* insert a random marker *)
        begin
          K := 2 + Random(Max(1, Length(D) - 4));
          D[K] := $FF; D[K + 1] := $C0 + Random(64);
        end;
      4: (* damage the header region heavily *)
        for J := 0 to 20 do D[Random(Min(Length(D), 700))] := Random(256);
    else
      (* duplicate a chunk *)
      begin
        K := Random(Length(D));
        N := Random(200);
        SetLength(D, Length(D) + N);
        for J := High(D) downto K + N do D[J] := D[J - N];
      end;
    end;
    T0 := GetTickCount64;
    try
      JpegDecode(D, Info, S);
      if Info.Components = 4 then
      begin
        R := JpegCmykDecode(D, Note);
        R.Free;
      end;
      Inc(Ok);
    except
      on E: EJpegDec do Inc(Err);
      on E: Exception do
      begin
        Inc(Other);
        if Other <= 5 then WriteLn('  fuzz ', I, ': ', E.ClassName, ': ', E.Message);
      end;
    end;
    if GetTickCount64 - T0 > 2000 then Inc(Slow);
  end;
  JpegMaxPixels := OldMax;
  Check(Other = 0, Format('fuzz: %d malformed files, %d decoded, %d rejected, %d other exceptions', [Iter, Ok, Err, Other]));
  Check(Slow = 0, Format('fuzz: no file took over 2 s (%d did)', [Slow]));
end;

procedure TestNotJpeg;
var
  Info: TJpegInfo;
  Note: string;
  R: TRaster;
  B: TBytes;
begin
  B := HexToBytes('89504E470D0A1A0A0000');
  Check(not JpegReadInfo(B, Info), 'a PNG is not a JPEG');
  R := JpegCmykDecode(B, Note);
  Check(R = nil, 'JpegCmykDecode: nil for a non-JPEG');
  B := nil;
  Check(not JpegReadInfo(B, Info), 'empty data is not a JPEG');
end;

(* ---------------------------------------------------------------------- *)
(* against libjpeg-turbo and LittleCMS                                    *)
(* ---------------------------------------------------------------------- *)

(* a CMYK DCT image in a PDF (Adobe-inverted samples, /Decode [1 0 ...]) *)
procedure TestPdfCmyk(const Dir: string);
var
  L: TStringList;
  FS: TFileStream;
  Doc: TImgDocument;
  I, N, PW, PH, MaxD: Integer;
  Parts: TStringList;
  P: TPixel;
  Flat: TRaster;
begin
  if not FileExists(Dir + 'patches_cmyk.pdf') then Exit;
  PdfJpegDecoder := JpegDecodeManaged;
  PdfJpegCmykDecoder := JpegDecodePdfCmyk;
  L := TStringList.Create;
  Parts := TStringList.Create;
  FS := TFileStream.Create(Dir + 'patches_cmyk.pdf', fmOpenRead or fmShareDenyWrite);
  try
    L.LoadFromFile(Dir + 'patches_cmyk.txt');
    Parts.Delimiter := ' ';
    Parts.DelimitedText := L[0];
    N := StrToInt(Parts[0]); PW := StrToInt(Parts[1]); PH := StrToInt(Parts[2]);
    Doc := LoadPdfDoc(FS);
    try
      Check((Doc.Width = N * PW) and (Doc.Height = PH), Format('PDF CMYK: page image %dx%d', [Doc.Width, Doc.Height]));
      Flat := TRaster.Create(Doc.Width, Doc.Height);
      Doc.Composite(Flat, False);
      MaxD := 0;
      for I := 0 to N - 1 do
      begin
        Parts.DelimitedText := L[I + 1];
        P := Flat.Pixels[I * PW + PW div 2, PH div 2];
        MaxD := Max(MaxD, Max(Abs(P.R - StrToInt(Parts[0])), Max(Abs(P.G - StrToInt(Parts[1])), Abs(P.B - StrToInt(Parts[2])))));
        WriteLn(Format('   patch %d: %d,%d,%d (lcms %s)', [I, P.R, P.G, P.B, L[I + 1]]));
      end;
      Flat.Free;
      Check(MaxD <= 4, Format('PDF CMYK DCT image (/Decode inverted) through the generic profile: max diff vs LittleCMS %d', [MaxD]));
    finally
      Doc.Free;
    end;
  finally
    FS.Free;
    Parts.Free;
    L.Free;
  end;
end;

procedure CompareRef(const Dir: string);
var
  L, Parts: TStringList;
  I, J, Px, MaxRaw, MaxEx, MaxOut, D, AllRaw, AllEx, AllOut, NCmyk, NAll, W, H: Integer;
  Name, Kind, Note: string;
  Data, Raw, S, Ex, Op: TBytes;
  Info: TJpegInfo;
  R: TRaster;
  SumEx, SumOut, SumRaw, TotEx, TotOut, TotRaw: Double;
  CntEx, CntRaw: Int64;
  Seeds: array of TBytes;
  T0: QWord;
  Mine, Pil: Double;
  ML: TStringList;
begin
  if not FileExists(Dir + 'cases.txt') then
  begin
    WriteLn('no reference data in ', Dir, ' (run tests/TestJpegCmyk_ref.py)');
    Exit;
  end;
  L := TStringList.Create;
  Parts := TStringList.Create;
  try
    L.LoadFromFile(Dir + 'cases.txt');
    Parts.Delimiter := '|';
    Parts.StrictDelimiter := True;
    AllRaw := 0; AllEx := 0; AllOut := 0; NCmyk := 0; NAll := 0;
    TotEx := 0; TotOut := 0; TotRaw := 0; CntEx := 0; CntRaw := 0;
    SetLength(Seeds, 0);
    for I := 0 to L.Count - 1 do
    begin
      if Trim(L[I]) = '' then Continue;
      Parts.DelimitedText := L[I];
      Name := Parts[0];
      Kind := Parts[1];
      W := StrToInt(Parts[2]);
      H := StrToInt(Parts[3]);
      Data := ReadFileBytes(Dir + Name);
      if Length(Seeds) < 24 then
      begin
        SetLength(Seeds, Length(Seeds) + 1);
        Seeds[High(Seeds)] := Data;
      end;
      Raw := ReadFileBytes(Dir + ChangeFileExt(Name, '.raw'));
      Inc(NAll);
      try
        JpegDecode(Data, Info, S);
      except
        on E: Exception do
        begin
          Check(False, Name + ': ' + E.Message);
          Continue;
        end;
      end;
      MaxRaw := -1;
      SumRaw := 0;
      if (Length(S) = Length(Raw)) and (Info.Width = W) and (Info.Height = H) then
      begin
        MaxRaw := 0;
        for J := 0 to High(S) do
        begin
          D := Abs(S[J] - Raw[J]);
          SumRaw := SumRaw + D;
          if D > MaxRaw then MaxRaw := D;
        end;
        TotRaw := TotRaw + SumRaw;
        Inc(CntRaw, Length(S));
      end;
      if MaxRaw > AllRaw then AllRaw := MaxRaw;
      Check(MaxRaw = 0, Format('%s (%s %dx%d%s): decoded samples vs libjpeg-turbo max %d mean %.5f',
        [Name, Kind, W, H, BoolToStr(Info.Progressive, ' progressive', ''), MaxRaw, SumRaw / Max(1, Length(S))]));
      if Kind <> 'cmyk' then Continue;
      Inc(NCmyk);
      Ex := ReadFileBytes(Dir + ChangeFileExt(Name, '.ex'));
      Op := ReadFileBytes(Dir + ChangeFileExt(Name, '.out'));
      R := JpegCmykDecode(Data, Note);
      try
        MaxEx := -1; MaxOut := -1;
        SumEx := 0; SumOut := 0;
        if (R <> nil) and (Length(Ex) = W * H * 3) then
        begin
          MaxEx := 0; MaxOut := 0;
          for Px := 0 to W * H - 1 do
            for J := 0 to 2 do
            begin
              case J of
                0: D := R.Data[Px].R;
                1: D := R.Data[Px].G;
              else
                D := R.Data[Px].B;
              end;
              SumEx := SumEx + Abs(D - Ex[Px * 3 + J]);
              SumOut := SumOut + Abs(D - Op[Px * 3 + J]);
              MaxEx := Max(MaxEx, Abs(D - Ex[Px * 3 + J]));
              MaxOut := Max(MaxOut, Abs(D - Op[Px * 3 + J]));
            end;
          TotEx := TotEx + SumEx;
          TotOut := TotOut + SumOut;
          Inc(CntEx, W * H * 3);
        end;
        AllEx := Max(AllEx, MaxEx);
        AllOut := Max(AllOut, MaxOut);
        (* the engine interpolates a 21^4 grid in 8 bits, as in TestIcc *)
        Check((MaxEx >= 0) and (MaxEx <= 4), Format('%s: sRGB vs LittleCMS exact max %d mean %.4f; optimised max %d mean %.4f [%s]',
          [Name, MaxEx, SumEx / Max(1, W * H * 3), MaxOut, SumOut / Max(1, W * H * 3), Note]));
      finally
        R.Free;
      end;
    end;
    WriteLn(Format('SUMMARY %d JPEGs: decoded samples vs libjpeg-turbo max %d mean %.6f', [NAll, AllRaw, TotRaw / Max(1, CntRaw)]));
    WriteLn(Format('SUMMARY %d CMYK/YCCK JPEGs: sRGB vs LittleCMS exact max %d mean %.4f; optimised max %d mean %.4f',
      [NCmyk, AllEx, TotEx / Max(1, CntEx), AllOut, TotOut / Max(1, CntEx)]));
    if FileExists(Dir + 'model.txt') then
    begin
      ML := TStringList.Create;
      try
        ML.LoadFromFile(Dir + 'model.txt');
        WriteLn('SUMMARY generic CMYK profile vs FOGRA39 (LittleCMS, relative, 6^4 grid) dE76 mean/p95/max: ', ML[0]);
      finally
        ML.Free;
      end;
    end;
    (* fuzz with the real files as seeds too *)
    if Length(Seeds) > 0 then Fuzz(Seeds, 1000);   (* damaged profiles rebuild transforms: slow *)
    (* speed, for the report *)
    if FileExists(Dir + 'src2_pil_cmyk_s0_p.jpg') then
    begin
      Data := ReadFileBytes(Dir + 'src2_pil_cmyk_s0_p.jpg');
      T0 := GetTickCount64;
      for J := 1 to 20 do JpegDecode(Data, Info, S);
      Mine := (GetTickCount64 - T0) / 20;
      Pil := Info.Width * Info.Height / 1000000;
      WriteLn(Format('INFO decode 4:4:4 CMYK %dx%d: %.1f ms (%.0f Mpixel/s)', [Info.Width, Info.Height, Mine, Pil / Max(0.001, Mine / 1000)]));
    end;
  finally
    Parts.Free;
    L.Free;
  end;
end;

var
  Dir: string;
begin
  Passed := 0;
  Failed := 0;
  if (ParamCount >= 2) and (ParamStr(1) = '--dump') then
  begin
    Dir := IncludeTrailingPathDelimiter(ParamStr(2));
    ForceDirectories(Dir);
    WriteFileBytes(Dir + 'generic_cmyk.icc', CmykDefaultProfile);
    WriteFileBytes(Dir + 'builtin_srgb.icc', IccBuiltinProfile(ibSRGB));
    WriteLn('dumped the generic CMYK and sRGB profiles to ', Dir);
    Exit;
  end;
  try
    TestTiny;
    TestModelAndProfile;
    TestTiffUntagged;
    TestNotJpeg;
    Fuzz([TinyJpeg], 3000);
    if ParamCount >= 1 then
    begin
      TestPdfCmyk(IncludeTrailingPathDelimiter(ParamStr(1)));
      CompareRef(IncludeTrailingPathDelimiter(ParamStr(1)));
    end;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestJpegCmyk: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
