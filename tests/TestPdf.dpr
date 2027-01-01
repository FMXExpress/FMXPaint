program TestPdf;

(*
  FMXPaint - PDF export / import tests (console, Free Pascal).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestPdf.dpr
  Run:
    TestPdf [workdir] [fixture-script]
  workdir defaults to ./pdftest; the fixture script defaults to
  TestPdf_fixtures.py next to the executable, in ../tests, ./tests below
  the executable or the current folder, or in $FMX_TESTS_DIR; without
  python3 (with Pillow, pikepdf and img2pdf) the fixtures are skipped.

  1. Baseline JPEG encoder: decoded by FPC's independent IJG-based reader
     (fcl-image), PSNR checked for qualities, 4:2:0 / 4:4:4 and grey.
  2. Crypto primitives against published test vectors.
  3. Filters: LZW, ASCII85, ASCIIHex, RunLength, predictors.
  4. Export: Flate/JPEG, grey, alpha (SMask), ICC, paper sizes, margins,
     objects and frames as pages. When installed, every file must pass
     qpdf --check, have the expected page size (pdfinfo) and render with
     pdftoppm close to the source pixels. Our own reader must read every
     exported file back (Flate: exactly).
  5. Import of files made by Pillow, img2pdf, pikepdf, qpdf (object
     streams, linearised, RC4/AES encrypted), incremental updates and
     damaged xrefs (manifest written by TestPdf_fixtures.py).
  6. Fuzzing: truncated and corrupted files must raise EImgFormat (or load);
     never another exception, never a hang.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, DateUtils, ImgCore, ImgGif, ImgFile, ImgPng, ImgZlib,
  ImgJpegEnc, ImgPdfCrypt, ImgPdfParser, ImgPdf, ImgAnim,
  FPImage, FPReadJPEG;

var
  Passed, Failed: Integer;
  WorkDir, ScriptPath: string;
  HaveQpdf, HavePdftoppm, HavePdfinfo, HavePython: Boolean;
  Seed: Cardinal = 4242;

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

function Rnd(N: Integer): Integer;
begin
  Seed := Cardinal((UInt64(Seed) * 1103515245 + 12345) and $FFFFFFFF);
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function Sh(const Cmd: string): Integer;
begin
  try
    Result := ExecuteProcess('/bin/sh', ['-c', Cmd]);
  except
    Result := -1;
  end;
end;

function ToolExists(const Name: string): Boolean;
begin
  Result := Sh('command -v ' + Name + ' >/dev/null 2>&1') = 0;
end;

function ReadFileBytes(const FN: string): TBytes;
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

procedure WriteFileBytes(const FN: string; const B: TBytes);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FN, fmCreate);
  try
    if Length(B) > 0 then F.WriteBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
end;

function S2B(const S: string): TBytes;
begin
  Result := PdfStrToBytes(S);
end;

function LoadPngFile(const FN: string): TRaster;
var
  F: TFileStream;
  D: Integer;
begin
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    Result := ReadPNG(F, D);
  finally
    F.Free;
  end;
end;

(* PPM P6 (pdftoppm output) *)
function LoadPPM(const FN: string): TRaster;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    Result := ReadPNM(F);
  finally
    F.Free;
  end;
end;

(* JPEG decoding for the tests through fcl-image (independent of our encoder) *)
function FpcDecodeJpeg(const Data: TBytes): TRaster;
var
  Img: TFPMemoryImage;
  Rd: TFPReaderJPEG;
  MS: TMemoryStream;
  X, Y: Integer;
  C: TFPColor;
begin
  Result := nil;
  Img := TFPMemoryImage.Create(0, 0);
  Rd := TFPReaderJPEG.Create;
  MS := TMemoryStream.Create;
  try
    try
      if Length(Data) > 0 then MS.WriteBuffer(Data[0], Length(Data));
      MS.Position := 0;
      Img.LoadFromStream(MS, Rd);
      Result := TRaster.Create(Img.Width, Img.Height);
      for Y := 0 to Img.Height - 1 do
        for X := 0 to Img.Width - 1 do
        begin
          C := Img.Colors[X, Y];
          Result.PixelPtr(X, Y)^ := MakePixel(C.Red shr 8, C.Green shr 8, C.Blue shr 8);
        end;
    except
      FreeAndNil(Result);
    end;
  finally
    MS.Free;
    Rd.Free;
    Img.Free;
  end;
end;

function MaxDiff(A, B: TRaster; out Mean: Double): Integer;
var
  X, Y, D: Integer;
  P, Q: PPixel;
  Sum: Int64;
begin
  Mean := 999;
  Result := 999;
  if (A = nil) or (B = nil) or (A.Width <> B.Width) or (A.Height <> B.Height) then Exit;
  Result := 0;
  Sum := 0;
  for Y := 0 to A.Height - 1 do
  begin
    P := A.PixelPtr(0, Y);
    Q := B.PixelPtr(0, Y);
    for X := 0 to A.Width - 1 do
    begin
      D := Max(Abs(P^.R - Q^.R), Max(Abs(P^.G - Q^.G), Abs(P^.B - Q^.B)));
      Inc(Sum, Abs(P^.R - Q^.R) + Abs(P^.G - Q^.G) + Abs(P^.B - Q^.B));
      if D > Result then Result := D;
      Inc(P);
      Inc(Q);
    end;
  end;
  Mean := Sum / (3.0 * A.Width * A.Height);
end;

function PSNR(A, B: TRaster): Double;
var
  X, Y: Integer;
  P, Q: PPixel;
  Sum: Double;
begin
  Result := 0;
  if (A = nil) or (B = nil) or (A.Width <> B.Width) or (A.Height <> B.Height) then Exit;
  Sum := 0;
  for Y := 0 to A.Height - 1 do
  begin
    P := A.PixelPtr(0, Y);
    Q := B.PixelPtr(0, Y);
    for X := 0 to A.Width - 1 do
    begin
      Sum := Sum + Sqr(P^.R - Q^.R) + Sqr(P^.G - Q^.G) + Sqr(P^.B - Q^.B);
      Inc(P);
      Inc(Q);
    end;
  end;
  Sum := Sum / (3.0 * A.Width * A.Height);
  if Sum < 1E-9 then Result := 99 else Result := 10 * Log10(255 * 255 / Sum);
end;

(* a smooth test picture (pdftoppm smooths images, so avoid hard detail) *)
function SmoothImage(W, H: Integer; Alpha: Boolean): TRaster;
var
  X, Y: Integer;
  A: Byte;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      if Alpha then A := Clamp255(Round(255 * X / Max(1, W - 1))) else A := 255;
      Result.PixelPtr(X, Y)^ := MakePixel(Clamp255(Round(255 * X / Max(1, W - 1))),
        Clamp255(Round(255 * Y / Max(1, H - 1))), Clamp255(128 + Round(100 * Sin(X / 9 + Y / 13))), A);
    end;
end;

function DetailImage(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result.PixelPtr(X, Y)^ := MakePixel((X * 7 + Y) and 255, (X xor Y) and 255, Rnd(256));
end;

function OverWhite(R: TRaster): TRaster;
begin
  Result := TRaster.Create(R.Width, R.Height, clWhitePx);
  Result.Draw(R, 0, 0);
end;

(* ====================================================================== *)

function IfThenStr(C: Boolean; const A, B: string): string;
begin
  if C then Result := A else Result := B;
end;

function IfThenF(C: Boolean; A, B: Double): Double;
begin
  if C then Result := A else Result := B;
end;

procedure TestJpeg;
const
  Q: array[0..3] of Integer = (30, 60, 90, 100);
  MinPsnr: array[0..3] of Double = (28, 31, 36, 40);
var
  Src, Dec, G: TRaster;
  B: TBytes;
  I, Sub, X, Y: Integer;
  P: Double;
  Lum: Byte;
begin
  WriteLn('-- JPEG encoder');
  Src := SmoothImage(203, 117, False);
  try
    for I := 0 to High(Q) do
      for Sub := 0 to 1 do
      begin
        B := EncodeJpeg(Src, Q[I], Sub = 1, False, 150);
        Dec := FpcDecodeJpeg(B);
        try
          P := PSNR(Src, Dec);
          WriteLn(Format('   q%d %s: %d bytes, PSNR %.2f dB', [Q[I], IfThenStr(Sub = 1, '4:2:0', '4:4:4'), Length(B), P]));
          Check((Dec <> nil) and (P >= MinPsnr[I] - IfThenF(Sub = 1, 2, 0)),
            Format('jpeg q%d sub%d psnr %.2f', [Q[I], Sub, P]));
        finally
          Dec.Free;
        end;
      end;
    (* grey *)
    G := Src.Clone;
    try
      for Y := 0 to G.Height - 1 do
        for X := 0 to G.Width - 1 do
        begin
          Lum := Luminance(G.PixelPtr(X, Y)^);
          G.PixelPtr(X, Y)^ := MakePixel(Lum, Lum, Lum);
        end;
      Check(RasterIsGray(G), 'RasterIsGray');
      B := EncodeJpeg(G, 90, False, True);
      Dec := FpcDecodeJpeg(B);
      try
        P := PSNR(G, Dec);
        WriteLn(Format('   grey q90: %d bytes, PSNR %.2f dB', [Length(B), P]));
        Check((Dec <> nil) and (P > 38), 'jpeg grey');
      finally
        Dec.Free;
      end;
    finally
      G.Free;
    end;
    (* 1x1 and odd sizes *)
    for I := 1 to 3 do
    begin
      G := DetailImage(I * 7 - 6, I * 5 - 4);
      try
        Dec := FpcDecodeJpeg(EncodeJpeg(G, 95, I = 2));
        Check((Dec <> nil) and (Dec.Width = G.Width) and (Dec.Height = G.Height), 'jpeg odd size ' + IntToStr(I));
        Dec.Free;
      finally
        G.Free;
      end;
    end;
  finally
    Src.Free;
  end;
end;

function Hex(const B: TBytes): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(B) do Result := Result + LowerCase(IntToHex(B[I], 2));
end;

procedure TestCrypto;
var
  K, Z, D: TBytes;
  I: Integer;
begin
  WriteLn('-- crypto');
  Check(Hex(MD5Bytes(S2B('abc'))) = '900150983cd24fb0d6963f7d28e17f72', 'md5');
  Check(Hex(MD5Bytes(nil)) = 'd41d8cd98f00b204e9800998ecf8427e', 'md5 empty');
  Check(Hex(SHA256Bytes(S2B('abc'))) = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', 'sha256');
  Check(Copy(Hex(SHA384Bytes(S2B('abc'))), 1, 16) = 'cb00753f45a35e8b', 'sha384');
  Check(Copy(Hex(SHA512Bytes(S2B('abc'))), 1, 16) = 'ddaf35a193617aba', 'sha512');
  Check(Hex(RC4Crypt(S2B('Key'), S2B('Plaintext'))) = 'bbf316e8d940af0ad3', 'rc4');
  SetLength(K, 32);
  for I := 0 to 31 do K[I] := I;
  SetLength(D, 16);
  for I := 0 to 15 do D[I] := I * 17;
  SetLength(Z, 16);
  FillChar(Z[0], 16, 0);
  Check(Hex(AesCbcEncryptNoPad(K, Z, D)) = '8ea2b7ca516745bfeafc49904b496089', 'aes256');
  Check(Hex(AesCbcDecryptIV(K, Z, AesCbcEncryptNoPad(K, Z, D))) = Hex(D), 'aes256 inverse');
  SetLength(K, 16);
  Check(Hex(AesCbcEncryptNoPad(K, Z, D)) = '69c4e0d86a7b0430d8cdb78070b4c55a', 'aes128');
end;

procedure TestFilters;
var
  B: TBytes;
begin
  WriteLn('-- filters');
  Check(PdfBytesToStr(PdfDecodeAsciiHex(S2B('48 65 6c6C6f7>'))) = 'Hellop', 'asciihex');
  Check(PdfBytesToStr(PdfDecodeAscii85(S2B('87cURD]i,"Ebo80~>'))) = 'Hello World!', 'ascii85');
  Check(PdfBytesToStr(PdfDecodeAscii85(S2B('<~z~>'))) = #0#0#0#0, 'ascii85 z');
  B := PdfDecodeRunLength(TBytes.Create(2, 65, 66, 67, 254, 68, 128));
  Check(PdfBytesToStr(B) = 'ABCDDD', 'runlength');
  (* spec example of LZW: 45 45 45 45 45 65 45 45 45 66 *)
  B := PdfDecodeLZW(TBytes.Create($80, $0B, $60, $50, $22, $0C, $0C, $85, $01), 1);
  Check(Hex(B) = '2d2d2d2d2d412d2d2d42', 'lzw spec example ' + Hex(B));
  (* PNG predictor Sub on 1 colour *)
  B := PdfApplyPredictor(TBytes.Create(1, 10, 1, 1, 2, 5, 5, 5), 12, 1, 8, 3);
  Check(Hex(B) = '0a0b0c0f1011', 'png predictor ' + Hex(B));
end;

(* ---------------------------------------------------------------- export *)

function PdfPageSize(const FN: string; out W, H: Double): Boolean;
var
  L: TStringList;
  I, P: Integer;
  S: string;
  FS: TFormatSettings;
  Parts: TStringList;
begin
  Result := False;
  W := 0; H := 0;
  if not HavePdfinfo then Exit;
  if Sh('pdfinfo "' + FN + '" > "' + WorkDir + 'info.txt" 2>/dev/null') <> 0 then Exit;
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  L := TStringList.Create;
  Parts := TStringList.Create;
  try
    L.LoadFromFile(WorkDir + 'info.txt');
    for I := 0 to L.Count - 1 do
      if Pos('Page size:', L[I]) = 1 then
      begin
        S := Trim(Copy(L[I], 11, MaxInt));
        P := Pos(' pts', S);
        if P > 0 then S := Copy(S, 1, P - 1);
        Parts.Delimiter := ' ';
        Parts.StrictDelimiter := True;
        Parts.DelimitedText := S;
        if Parts.Count >= 3 then
        begin
          W := StrToFloatDef(Parts[0], 0, FS);
          H := StrToFloatDef(Parts[2], 0, FS);
          Result := True;
        end;
      end;
  finally
    Parts.Free;
    L.Free;
  end;
end;

function QpdfOk(const FN: string): Boolean;
begin
  Result := True;
  if not HaveQpdf then Exit;
  Result := Sh('qpdf --check "' + FN + '" > "' + WorkDir + 'qpdf.txt" 2>&1') = 0;
  if not Result then Sh('cat "' + WorkDir + 'qpdf.txt"');
end;

function RenderPoppler(const FN: string; DPI, Page: Integer): TRaster;
begin
  Result := nil;
  if not HavePdftoppm then Exit;
  DeleteFile(WorkDir + 'pp.ppm');
  if Sh(Format('pdftoppm -r %d -f %d -l %d -singlefile "%s" "%spp"', [DPI, Page, Page, FN, WorkDir])) <> 0 then Exit;
  if FileExists(WorkDir + 'pp.ppm') then Result := LoadPPM(WorkDir + 'pp.ppm');
end;

function SaveTestPdf(Doc: TImgDocument; const Name: string; const Opts: TPdfExportOptions): string;
begin
  Result := WorkDir + Name + '.pdf';
  SavePdfFile(Doc, Result, Opts);
end;

function ReadBack(const FN: string; Page: Integer): TRaster;
var
  R: TPdfReader;
begin
  Result := nil;
  R := TPdfReader.Create(ReadFileBytes(FN));
  try
    Result := R.RenderPageImages(Page, 0, clWhitePx);
  finally
    R.Free;
  end;
end;

function MakeDoc(R: TRaster; DPI: Integer): TImgDocument;
begin
  Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
  Result[0].Raster.Assign(R);
  Result.DPI := DPI;
end;

procedure TestExport;
var
  Src, Ref, Got, G: TRaster;
  Doc: TImgDocument;
  Opts: TPdfExportOptions;
  FN: string;
  W, H, Mean: Double;
  D, I, X, Y: Integer;
  Rd: TPdfReader;
  Info: TPdfPageInfo;
  O: TImgObject;
  Icc: TBytes;
  Lum: Byte;
begin
  WriteLn('-- export');
  Src := SmoothImage(150, 100, False);
  Doc := MakeDoc(Src, 72);
  try
    (* 1. Flate, page = image size at 72 dpi *)
    Opts := DefaultPdfExportOptions;
    Opts.Title := 'Test (1) \ ü';
    FN := SaveTestPdf(Doc, 'exp_flate', Opts);
    Check(QpdfOk(FN), 'qpdf flate');
    if PdfPageSize(FN, W, H) then Check((Abs(W - 150) < 0.01) and (Abs(H - 100) < 0.01), 'page size flate');
    Got := ReadBack(FN, 0);
    Check(MaxDiff(Src, Got, Mean) = 0, 'read back flate exact');
    Got.Free;
    Got := RenderPoppler(FN, 72, 1);
    if Got <> nil then
    begin
      D := MaxDiff(Src, Got, Mean);
      WriteLn(Format('   pdftoppm flate: max %d mean %.2f', [D, Mean]));
      Check((D <= 24) and (Mean < 4), 'pdftoppm flate');
      Got.Free;
    end;
    (* 2. same at 144 dpi: half the size in points *)
    Doc.DPI := 144;
    FN := SaveTestPdf(Doc, 'exp_144', Opts);
    if PdfPageSize(FN, W, H) then Check((Abs(W - 75) < 0.01) and (Abs(H - 50) < 0.01), 'page size 144dpi');
    Got := RenderPoppler(FN, 144, 1);
    if Got <> nil then
    begin
      D := MaxDiff(Src, Got, Mean);
      Check((D <= 24) and (Mean < 4), Format('pdftoppm 144 dpi %d %.2f', [D, Mean]));
      Got.Free;
    end;
    Rd := TPdfReader.Create(ReadFileBytes(FN));
    try
      Info := Rd.PageInfo(0);
      Check(Abs(Info.NativeDPI - 144) < 0.01, 'native dpi 144');
      Check(Info.IsImagePage and (Info.ImageCount = 1) and not Info.HasText, 'image page');
    finally
      Rd.Free;
    end;
    Doc.DPI := 72;
    (* 3. JPEG *)
    Opts.Compression := pcJpeg;
    Opts.JpegQuality := 92;
    FN := SaveTestPdf(Doc, 'exp_jpeg', Opts);
    Check(QpdfOk(FN), 'qpdf jpeg');
    Got := ReadBack(FN, 0);
    Check(PSNR(Src, Got) > 36, Format('read back jpeg psnr %.1f', [PSNR(Src, Got)]));
    Got.Free;
    Got := RenderPoppler(FN, 72, 1);
    if Got <> nil then
    begin
      WriteLn(Format('   pdftoppm jpeg: PSNR %.2f', [PSNR(Src, Got)]));
      Check(PSNR(Src, Got) > 30, 'pdftoppm jpeg');
      Got.Free;
    end;
    Opts.Compression := pcFlate;
  finally
    Doc.Free;
    Src.Free;
  end;

  (* 4. alpha -> SMask, rendered over white *)
  Src := SmoothImage(120, 80, True);
  Doc := MakeDoc(Src, 72);
  try
    FN := SaveTestPdf(Doc, 'exp_alpha', Opts);
    Check(QpdfOk(FN), 'qpdf alpha');
    Ref := OverWhite(Src);
    Got := ReadBack(FN, 0);
    D := MaxDiff(Ref, Got, Mean);
    Check(D <= 1, 'read back alpha ' + IntToStr(D));
    Got.Free;
    Got := RenderPoppler(FN, 72, 1);
    if Got <> nil then
    begin
      D := MaxDiff(Ref, Got, Mean);
      WriteLn(Format('   pdftoppm alpha: max %d mean %.2f', [D, Mean]));
      Check((D <= 24) and (Mean < 4), 'pdftoppm alpha');
      Got.Free;
    end;
    Ref.Free;
    (* JPEG + SMask *)
    Opts.Compression := pcJpeg;
    FN := SaveTestPdf(Doc, 'exp_alpha_jpeg', Opts);
    Check(QpdfOk(FN), 'qpdf alpha jpeg');
    Opts.Compression := pcFlate;
  finally
    Doc.Free;
    Src.Free;
  end;

  (* 5. grey image -> DeviceGray *)
  Src := SmoothImage(64, 64, False);
  for Y := 0 to 63 do
    for X := 0 to 63 do
    begin
      Lum := Luminance(Src.PixelPtr(X, Y)^);
      Src.PixelPtr(X, Y)^ := MakePixel(Lum, Lum, Lum);
    end;
  Doc := MakeDoc(Src, 72);
  try
    FN := SaveTestPdf(Doc, 'exp_gray', Opts);
    Check(Pos('/DeviceGray', PdfBytesToStr(ReadFileBytes(FN))) > 0, 'grey colour space');
    Got := ReadBack(FN, 0);
    Check(MaxDiff(Src, Got, Mean) = 0, 'read back grey');
    Got.Free;
  finally
    Doc.Free;
    Src.Free;
  end;

  (* 6. paper sizes, fit / centre, margins *)
  Src := SmoothImage(300, 200, False);
  Doc := MakeDoc(Src, 150);
  try
    Opts := DefaultPdfExportOptions;
    Opts.Paper := ppA4;
    Opts.Orientation := poPortrait;
    Opts.Placement := plFit;
    Opts.MarginMM := 10;
    FN := SaveTestPdf(Doc, 'exp_a4_fit', Opts);
    Check(QpdfOk(FN), 'qpdf a4');
    if PdfPageSize(FN, W, H) then
      Check((Abs(W - 595.28) < 0.05) and (Abs(H - 841.89) < 0.05), Format('A4 size %.2f %.2f', [W, H]));
    Rd := TPdfReader.Create(ReadFileBytes(FN));
    try
      Info := Rd.PageInfo(0);
      (* fitted into 190 mm: 300 px over 538.58 pt *)
      Check(Abs(Info.NativeDPI - 300 / (190 / 25.4)) < 0.5, Format('fit dpi %.2f', [Info.NativeDPI]));
    finally
      Rd.Free;
    end;
    Opts.Orientation := poAuto;
    FN := SaveTestPdf(Doc, 'exp_a4_auto', Opts);
    if PdfPageSize(FN, W, H) then Check(W > H, 'auto orientation picks landscape');
    Opts.Placement := plCentre;
    Opts.Paper := ppLetter;
    Opts.Orientation := poPortrait;
    FN := SaveTestPdf(Doc, 'exp_letter_centre', Opts);
    if PdfPageSize(FN, W, H) then Check((Abs(W - 612) < 0.05) and (Abs(H - 792) < 0.05), 'letter size');
    Rd := TPdfReader.Create(ReadFileBytes(FN));
    try
      Check(Abs(Rd.PageInfo(0).NativeDPI - 150) < 0.01, 'centre keeps 150 dpi');
      Got := Rd.RenderPageImages(0, 150, clWhitePx);
      try
        (* the image sits in the middle of the page *)
        X := (Got.Width - 300) div 2;
        Y := (Got.Height - 200) div 2;
        Check((Got.Width = 1275) and (Got.Height = 1650), Format('letter at 150 dpi %dx%d', [Got.Width, Got.Height]));
        Check((Got.PixelPtr(5, 5)^.R = 255) and (Abs(Got.PixelPtr(X + 150, Y + 100)^.R - Src.PixelPtr(150, 100)^.R) <= 2),
          'centred image');
      finally
        Got.Free;
      end;
    finally
      Rd.Free;
    end;
    Opts := DefaultPdfExportOptions;
    Opts.MarginMM := 25.4;
    FN := SaveTestPdf(Doc, 'exp_margin', Opts);
    if PdfPageSize(FN, W, H) then
      Check((Abs(W - (144 + 144)) < 0.05) and (Abs(H - (96 + 144)) < 0.05), Format('margins %.2f %.2f', [W, H]));
    Opts.Paper := ppCustom;
    Opts.CustomWmm := 100;
    Opts.CustomHmm := 50;
    Opts.Orientation := poPortrait;
    FN := SaveTestPdf(Doc, 'exp_custom', Opts);
    if PdfPageSize(FN, W, H) then
      Check((Abs(W - 50 / 25.4 * 72) < 0.05) and (Abs(H - 100 / 25.4 * 72) < 0.05), 'custom portrait');
  finally
    Doc.Free;
    Src.Free;
  end;

  (* 7. objects as pages, frames as pages *)
  Src := SmoothImage(80, 60, False);
  Doc := MakeDoc(Src, 72);
  try
    O := TImgObject.Create('Second [200ms]', 30, 20);
    O.Raster.Clear(MakePixel(200, 10, 10));
    O.Left := 10;
    O.Top := 15;
    Doc.AddObject(O);
    O := TImgObject.Create('Hidden', 10, 10);
    O.Visible := False;
    Doc.AddObject(O);
    Opts := DefaultPdfExportOptions;
    Opts.Pages := psObjects;
    FN := SaveTestPdf(Doc, 'exp_objects', Opts);
    Check(QpdfOk(FN), 'qpdf objects');
    Rd := TPdfReader.Create(ReadFileBytes(FN));
    try
      Check(Rd.PageCount = 2, 'two visible objects -> two pages');
      Got := Rd.RenderPageImages(1, 0, clWhitePx);
      try
        Check((Got.Width = 80) and (Got.PixelPtr(12, 17)^.R = 200) and (Got.PixelPtr(2, 2)^.R = 255),
          'object page content');
      finally
        Got.Free;
      end;
    finally
      Rd.Free;
    end;
    Opts.Pages := psFrames;
    FN := SaveTestPdf(Doc, 'exp_frames', Opts);
    Rd := TPdfReader.Create(ReadFileBytes(FN));
    try
      Check(Rd.PageCount = AnimFrameCount(Doc), 'frames -> pages');
    finally
      Rd.Free;
    end;
    G := TRaster.Create(1, 1);
    AnimRenderFrame(Doc, 1, G);
    Got := ReadBack(FN, 1);
    Check(MaxDiff(OverWhite(G), Got, Mean) = 0, 'frame page pixels');
    Got.Free;
    G.Free;
    (* 8. ICC profile *)
    SetLength(Icc, 200);
    for I := 0 to High(Icc) do Icc[I] := I and 255;
    Icc[16] := Ord('R'); Icc[17] := Ord('G'); Icc[18] := Ord('B'); Icc[19] := Ord(' ');
    Opts := DefaultPdfExportOptions;
    Opts.IccProfile := Icc;
    FN := SaveTestPdf(Doc, 'exp_icc', Opts);
    Check(Pos('/ICCBased', PdfBytesToStr(ReadFileBytes(FN))) = 0, 'ICCBased referenced indirectly');
    Check(Pos('/N 3 /Alternate /DeviceRGB', PdfBytesToStr(ReadFileBytes(FN))) > 0, 'ICC stream written');
    Got := ReadBack(FN, 0);
    Check(Got <> nil, 'ICC file readable');
    Got.Free;
  finally
    Doc.Free;
    Src.Free;
  end;

  (* 9. big detail image, exact round trip through our reader and pdfimages *)
  Src := DetailImage(613, 407);
  Doc := MakeDoc(Src, 300);
  try
    FN := SaveTestPdf(Doc, 'exp_detail', DefaultPdfExportOptions);
    Got := ReadBack(FN, 0);
    Check(MaxDiff(Src, Got, Mean) = 0, 'detail exact');
    Got.Free;
    if ToolExists('pdfimages') then
    begin
      Sh('pdfimages -png "' + FN + '" "' + WorkDir + 'pi"');
      Got := LoadPngFile(WorkDir + 'pi-000.png');
      Check(MaxDiff(Src, Got, Mean) = 0, 'pdfimages extracts identical pixels');
      Got.Free;
    end;
  finally
    Doc.Free;
    Src.Free;
  end;
end;

(* ---------------------------------------------------------------- fixtures *)

procedure TestFixtures;
var
  L: TStringList;
  I, K, Tol, D, N: Integer;
  Name, Kind, FN, PI: string;
  Parts: TStringList;
  Rd: TPdfReader;
  Got, Ref: TRaster;
  Mean: Double;
  Info: TPdfPageInfo;
  Msg: string;
  DocP: TImgDocument;   (* pdf14 *)
  Inked: Boolean;       (* pdf14 *)
begin
  WriteLn('-- import fixtures');
  if not FileExists(WorkDir + 'fx' + PathDelim + 'manifest.txt') then
  begin
    (* pdf15: skipped cleanly without python3, the script or its modules *)
    if not FileExists(ScriptPath) then
    begin
      WriteLn('   (no fixtures: TestPdf_fixtures.py not found; pass it as the second argument)');
      Exit;
    end;
    if HavePython then
      if Sh('python3 -c "import PIL, pikepdf, img2pdf" > /dev/null 2>&1') = 0 then
        Sh('python3 "' + ScriptPath + '" "' + WorkDir + 'fx" > /dev/null')
      else
        WriteLn('   (python3 has no Pillow / pikepdf / img2pdf)');
  end;
  if not FileExists(WorkDir + 'fx' + PathDelim + 'manifest.txt') then
  begin
    WriteLn('   (no fixtures: python3 with Pillow/pikepdf/img2pdf needed)');
    Exit;
  end;
  L := TStringList.Create;
  Parts := TStringList.Create;
  try
    L.LoadFromFile(WorkDir + 'fx' + PathDelim + 'manifest.txt');
    Parts.Delimiter := ' ';
    for I := 0 to L.Count - 1 do
    begin
      Parts.DelimitedText := L[I];
      if Parts.Count < 3 then Continue;
      Name := Parts[0];
      Kind := Parts[1];
      Tol := StrToIntDef(Parts[2], 0);
      FN := WorkDir + 'fx' + PathDelim + Name + '.pdf';
      Msg := '';
      Rd := nil;
      try
        try
          Rd := TPdfReader.Create(ReadFileBytes(FN));
          if Kind = 'encrypt' then
            Check(False, Name + ': opened although it needs a password')
          else if Kind = 'page' then
          begin
            Ref := LoadPngFile(WorkDir + 'fx' + PathDelim + Name + '.ref.png');
            Got := Rd.RenderPageImages(0, 0, clWhitePx);
            try
              D := MaxDiff(Ref, Got, Mean);
              if D > Tol then
                WriteLn(Format('   %s: %dx%d vs %dx%d max %d mean %.2f', [Name, Got.Width, Got.Height,
                  Ref.Width, Ref.Height, D, Mean]));
              Check(D <= Tol, Name);
            finally
              Ref.Free;
              Got.Free;
            end;
          end
          else if Kind = 'images' then
          begin
            Info := Rd.PageInfo(0);
            N := 0;
            for K := 0 to Info.ImageCount - 1 do
            begin
              PI := WorkDir + 'fx' + PathDelim + Name + Format('-%.3d.png', [K]);
              if not FileExists(PI) then Continue;
              Ref := LoadPngFile(PI);
              Got := Rd.DecodePageImage(0, K);
              try
                D := MaxDiff(Ref, Got, Mean);
                if D > Tol then WriteLn(Format('   %s image %d: max %d mean %.2f', [Name, K, D, Mean]));
                Check(D <= Tol, Name + ' image ' + IntToStr(K));
                Inc(N);
              finally
                Ref.Free;
                Got.Free;
              end;
            end;
            Check(N > 0, Name + ': no images compared');
          end
          else if Kind = 'noimg' then
          begin
            Info := Rd.PageInfo(0);
            Check((Info.ImageCount = 0) and Info.HasVector and not Info.IsImagePage, Name + ' vector page');
            (* ---- pdf14: the built-in renderer draws vector pages ---- *)
            DocP := PdfPageToDocument(Rd, 0, DefaultPdfImportOptions);
            try
              Check((DocP.Count = 1) and (DocP.Width > 10) and (DocP.Height > 10), Name + ' rendered');
              Got := DocP[0].Raster;
              Inked := False;
              for K := 0 to Got.Height - 1 do
                for N := 0 to Got.Width - 1 do
                  if (Got.PixelPtr(N, K)^.R < 200) or (Got.PixelPtr(N, K)^.G < 200) then Inked := True;
              Check(Inked, Name + ': the drawing is visible');
            finally
              DocP.Free;
            end;
            (* ---- end pdf14 ---- *)
          end
          else
          begin
            Check(Rd.PageCount > 0, Name + ' open');
            for K := 0 to Rd.PageCount - 1 do
            begin
              try
                Got := Rd.RenderPageImages(K, 0, clWhitePx);
                Got.Free;
              except
                on E: EImgFormat do Msg := E.Message;
              end;
            end;
            if Name = 'pil_multi' then Check(Rd.PageCount = 3, 'pil_multi 3 pages');
            (* pdf15: CCITT fax is decoded now; damaged data fails gracefully *)
            if Name = 'pk_ccitt' then
              Check(Rd.PageInfo(0).Unsupported = '', 'ccitt no longer reported unsupported');
          end;
          if Rd.PdfFile.Warnings.Count > 0 then
            WriteLn('   ', Name, ' warnings: ', Rd.PdfFile.Warnings[0]);
        except
          on E: EPdfEncrypted do
            Check(Kind = 'encrypt', Name + ': ' + E.Message);
          on E: EImgFormat do
            Check(False, Name + ': ' + E.Message);
          on E: Exception do
            Check(False, Name + ': unexpected ' + E.ClassName + ': ' + E.Message);
        end;
      finally
        Rd.Free;
      end;
    end;
  finally
    Parts.Free;
    L.Free;
  end;
end;

(* ---------------------------------------------------------------- fuzz *)

function TryLoad(const B: TBytes; out Bad: string): Boolean;
var
  Rd: TPdfReader;
  K: Integer;
  R: TRaster;
begin
  Result := True;
  Bad := '';
  Rd := nil;
  try
    try
      Rd := TPdfReader.Create(B);
      for K := 0 to Min(Rd.PageCount, 4) - 1 do
      begin
        try
          R := Rd.RenderPageImages(K, 0, clWhitePx);
          R.Free;
        except
          on E: EImgFormat do ;
        end;
      end;
    except
      on E: EImgFormat do ;
      on E: Exception do
      begin
        Result := False;
        Bad := E.ClassName + ': ' + E.Message;
      end;
    end;
  finally
    Rd.Free;
  end;
end;

procedure TestFuzz;
var
  Files: TStringList;
  SR: TSearchRec;
  I, K, J, Bad, Runs, N: Integer;
  B, C: TBytes;
  Msg: string;
  T0: TDateTime;
  MaxMs: Int64;
begin
  WriteLn('-- fuzz');
  Files := TStringList.Create;
  try
    if FindFirst(WorkDir + '*.pdf', faAnyFile, SR) = 0 then
    begin
      repeat
        Files.Add(WorkDir + SR.Name);
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    if FindFirst(WorkDir + 'fx' + PathDelim + '*.pdf', faAnyFile, SR) = 0 then
    begin
      repeat
        Files.Add(WorkDir + 'fx' + PathDelim + SR.Name);
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    Bad := 0;
    Runs := 0;
    MaxMs := 0;
    for I := 0 to Files.Count - 1 do
    begin
      B := ReadFileBytes(Files[I]);
      if Length(B) > 400000 then Continue;
      (* truncations *)
      for K := 1 to 24 do
      begin
        N := (Int64(Length(B)) * K) div 25;
        C := Copy(B, 0, N);
        T0 := Now;
        if not TryLoad(C, Msg) then
        begin
          Inc(Bad);
          if Bad < 10 then WriteLn('   ', ExtractFileName(Files[I]), ' truncated at ', N, ': ', Msg);
        end;
        MaxMs := Max(MaxMs, MilliSecondsBetween(Now, T0));
        Inc(Runs);
      end;
      (* random corruption *)
      for K := 1 to 40 do
      begin
        C := Copy(B, 0, Length(B));
        for J := 1 to 1 + Rnd(12) do
          case Rnd(4) of
            0: C[Rnd(Length(C))] := Rnd(256);
            1: C[Rnd(Length(C))] := Ord('0') + Rnd(10);
            2: C[Rnd(Length(C))] := Ord(' ');
            3: C[Rnd(Length(C))] := Ord('<');
          end;
        T0 := Now;
        if not TryLoad(C, Msg) then
        begin
          Inc(Bad);
          if Bad < 10 then WriteLn('   ', ExtractFileName(Files[I]), ' corrupted #', K, ': ', Msg);
        end;
        MaxMs := Max(MaxMs, MilliSecondsBetween(Now, T0));
        Inc(Runs);
      end;
    end;
    (* hostile constructs *)
    C := S2B('%PDF-1.4'#10'1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj'#10 +
      '2 0 obj << /Type /Pages /Kids [2 0 R 3 0 R] /Count 2 >> endobj'#10 +
      '3 0 obj << /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << /XObject << /X 5 0 R >> >> >> endobj'#10 +
      '4 0 obj << /Length 6 0 R >> stream'#10'/X Do /X Do'#10'endstream endobj'#10 +
      '5 0 obj << /Type /XObject /Subtype /Form /Length 5 >> stream'#10'/X Do'#10'endstream endobj'#10 +
      '6 0 obj 4 0 R endobj'#10'trailer << /Root 1 0 R >>'#10'%%EOF');
    Check(TryLoad(C, Msg), 'loops: ' + Msg);
    SetLength(C, 0);
    Msg := '%PDF-1.4'#10'1 0 obj ';
    for K := 1 to 5000 do Msg := Msg + '[';
    C := S2B(Msg);
    Check(TryLoad(C, Msg), 'deep nesting: ' + Msg);
    WriteLn(Format('   %d runs over %d files, %d unexpected, slowest %d ms', [Runs, Files.Count, Bad, MaxMs]));
    Check(Bad = 0, 'fuzz: only EImgFormat');
    Check(MaxMs < 20000, 'fuzz: no hang');
  finally
    Files.Free;
  end;
end;

procedure TestRegistry;
var
  Src: TRaster;
  Doc, D2: TImgDocument;
  FN: string;
  Mean: Double;
begin
  WriteLn('-- registry');
  Check(CanLoadExt('.pdf') and CanSaveExt('.pdf'), 'pdf registered');
  Src := SmoothImage(40, 30, False);
  Doc := MakeDoc(Src, 96);
  try
    FN := WorkDir + 'reg.pdf';
    SaveImageFile(Doc, FN);
    D2 := LoadImageFile(FN);
    try
      Check((D2.Width = 40) and (D2.Height = 30) and (D2.DPI = 96), 'registry round trip size/dpi');
      Check(MaxDiff(Src, D2[0].Raster, Mean) = 0, 'registry round trip pixels');
    finally
      D2.Free;
    end;
  finally
    Doc.Free;
    Src.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  if ParamCount >= 1 then WorkDir := IncludeTrailingPathDelimiter(ParamStr(1))
  else WorkDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'pdftest' + PathDelim;
  ForceDirectories(WorkDir);
  if ParamCount >= 2 then ScriptPath := ParamStr(2)
  else
  begin
    ScriptPath := ExtractFilePath(ParamStr(0)) + 'TestPdf_fixtures.py';
    if not FileExists(ScriptPath) then
      ScriptPath := ExtractFilePath(ParamStr(0)) + '..' + PathDelim + 'tests' + PathDelim + 'TestPdf_fixtures.py';
    (* pdf15: also the tests folder below the executable, $FMX_TESTS_DIR
       and ./tests, so a run without arguments finds the script *)
    if not FileExists(ScriptPath) then
      ScriptPath := ExtractFilePath(ParamStr(0)) + 'tests' + PathDelim + 'TestPdf_fixtures.py';
    if not FileExists(ScriptPath) and (GetEnvironmentVariable('FMX_TESTS_DIR') <> '') then
      ScriptPath := IncludeTrailingPathDelimiter(GetEnvironmentVariable('FMX_TESTS_DIR')) + 'TestPdf_fixtures.py';
    if not FileExists(ScriptPath) then
      ScriptPath := IncludeTrailingPathDelimiter(GetCurrentDir) + 'tests' + PathDelim + 'TestPdf_fixtures.py';
  end;
  PdfJpegDecoder := FpcDecodeJpeg;
  HaveQpdf := ToolExists('qpdf');
  HavePdftoppm := ToolExists('pdftoppm');
  HavePdfinfo := ToolExists('pdfinfo');
  HavePython := ToolExists('python3');
  WriteLn('qpdf: ', HaveQpdf, '  pdftoppm: ', HavePdftoppm, '  pdfinfo: ', HavePdfinfo, '  python3: ', HavePython);
  try
    TestCrypto;
    TestFilters;
    TestJpeg;
    TestExport;
    TestRegistry;
    TestFixtures;
    TestFuzz;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPdf: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
