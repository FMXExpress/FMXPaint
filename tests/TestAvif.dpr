program TestAvif;

(*
  FMXPaint - AVIF / HEIF container and colour conversion tests (console).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestAvif.dpr
  Exit code 1 when any check fails.

  Environment:
    AVIF_CORPUS  directory with *.avif fixtures made by avifenc (see the
                 avifbox scratch scripts); sections that need it are skipped
                 when it is not set or missing.
    AVIF_REF     path of the 'avifref' helper (libavif decode + built-in,
                 non-libyuv YUV->RGB, written as RGBA PAM); optional.
    AVIF_WORK    scratch directory (default: the system temp dir).

  1. In-process: RGB->YUV->RGB round trips (identity = exact, BT.601 4:4:4
     / 4:2:0 small error), alpha range expansion, av1C build/parse,
     container writer -> reader round trip, HEVC detection message,
     brand detection (major 'mif1' + compatible 'avif').
  2. Container parse of every corpus file.
  3. Full load path with the AV1 decode step done by the dav1d CLI (an
     item decoder registered through RegisterHeifItemDecoder): grid,
     alpha (incl. its grid), prem, ispe crop, clap/irot/imir and every
     CICP/range/depth/subsampling, compared with avifref (libavif's float
     conversion, bilinear upsampling) and, for irot/imir, with Pillow +
     exif_transpose. Max/mean differences are printed.
  4. Writer: AV1 data taken from avifenc files is re-wrapped by
     AvifAssemble; avifref and Pillow must decode it identically to the
     original.
  5. Track path: an 'avis' file whose meta box is removed loads from the
     first sample of its tracks (colour + alpha).
  6. Fuzzing: truncated / damaged files raise EImgFormat only.
  7. With the real native decoder / encoder (ImgAv1Dec / ImgAv1Enc), when
     they work: end-to-end loads vs avifref, and SaveAvif round trips
     (decoded by avifref / Pillow and by LoadAvif).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, DateUtils, ImgCore, ImgGif, ImgFile, ImgAv1Image, ImgHeif, ImgAvif,
  ImgAv1Dec, ImgAv1Enc;

var
  Passed, Failed, Skipped: Integer;
  WorkDir, CorpusDir, RefExe: string;
  HaveDav1d, HavePython, HaveRef: Boolean;
  Seed: Cardinal = 4711;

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

function Run(const Exe: string; const Args: array of string): Boolean;
var
  A: array of string;
  I: Integer;
begin
  SetLength(A, Length(Args));
  for I := 0 to High(Args) do A[I] := Args[I];
  try
    Result := ExecuteProcess(Exe, A) = 0;
  except
    Result := False;
  end;
end;

function FindExe(const Name: string): string;
var
  P, Dir: string;
  I: Integer;
begin
  Result := '';
  P := GetEnvironmentVariable('PATH');
  while P <> '' do
  begin
    I := Pos(PathSep, P);
    if I = 0 then I := Length(P) + 1;
    Dir := Copy(P, 1, I - 1);
    Delete(P, 1, I);
    if (Dir <> '') and FileExists(IncludeTrailingPathDelimiter(Dir) + Name) then
      Exit(IncludeTrailingPathDelimiter(Dir) + Name);
  end;
end;

function ReadFileBytes(const FN: string): TBytes;
var
  F: TFileStream;
begin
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

(* ---------- PAM (P7) / PPM reader ---------- *)

function ReadPam(const FN: string): TRaster;
var
  B: TBytes;
  P, W, H, D, I: Integer;
  Line, Key: string;
begin
  Result := nil;
  if not FileExists(FN) then Exit;
  B := ReadFileBytes(FN);
  P := 0;
  W := 0;
  H := 0;
  D := 0;
  repeat
    Line := '';
    while (P < Length(B)) and (B[P] <> 10) do
    begin
      Line := Line + Char(B[P]);
      Inc(P);
    end;
    Inc(P);
    I := Pos(' ', Line);
    if I > 0 then Key := Copy(Line, 1, I - 1) else Key := Line;
    if Key = 'WIDTH' then W := StrToInt(Copy(Line, I + 1, 20));
    if Key = 'HEIGHT' then H := StrToInt(Copy(Line, I + 1, 20));
    if Key = 'DEPTH' then D := StrToInt(Copy(Line, I + 1, 20));
  until (Line = 'ENDHDR') or (P >= Length(B));
  if (W = 0) or (H = 0) or ((D <> 3) and (D <> 4)) or (P + W * H * D > Length(B)) then Exit;
  Result := TRaster.Create(W, H);
  for I := 0 to W * H - 1 do
  begin
    Result.Data[I].R := B[P + I * D];
    Result.Data[I].G := B[P + I * D + 1];
    Result.Data[I].B := B[P + I * D + 2];
    if D = 4 then Result.Data[I].A := B[P + I * D + 3] else Result.Data[I].A := 255;
  end;
end;

procedure WritePam(R: TRaster; const FN: string);
var
  S: TFileStream;
  H: AnsiString;
  B: TBytes;
  I: Integer;
begin
  H := AnsiString(Format('P7'#10'WIDTH %d'#10'HEIGHT %d'#10'DEPTH 4'#10'MAXVAL 255'#10'TUPLTYPE RGB_ALPHA'#10'ENDHDR'#10,
    [R.Width, R.Height]));
  SetLength(B, R.Width * R.Height * 4);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    B[I * 4] := R.Data[I].R;
    B[I * 4 + 1] := R.Data[I].G;
    B[I * 4 + 2] := R.Data[I].B;
    B[I * 4 + 3] := R.Data[I].A;
  end;
  S := TFileStream.Create(FN, fmCreate);
  try
    S.WriteBuffer(H[1], Length(H));
    S.WriteBuffer(B[0], Length(B));
  finally
    S.Free;
  end;
end;

(* max / mean absolute difference over R,G,B (and A when WithAlpha) *)
function Diff(A, B: TRaster; WithAlpha: Boolean; out MaxD: Integer; out MeanD: Double): Boolean;
var
  I, D: Integer;
  Sum: Int64;
  N: Int64;
  PA, PB: TPixel;
begin
  MaxD := 999;
  MeanD := 999;
  Result := (A <> nil) and (B <> nil) and (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  MaxD := 0;
  Sum := 0;
  N := 0;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    PA := A.Data[I];
    PB := B.Data[I];
    D := Abs(PA.R - PB.R); Inc(Sum, D); if D > MaxD then MaxD := D;
    D := Abs(PA.G - PB.G); Inc(Sum, D); if D > MaxD then MaxD := D;
    D := Abs(PA.B - PB.B); Inc(Sum, D); if D > MaxD then MaxD := D;
    Inc(N, 3);
    if WithAlpha then
    begin
      D := Abs(PA.A - PB.A); Inc(Sum, D); if D > MaxD then MaxD := D;
      Inc(N);
    end;
  end;
  if N > 0 then MeanD := Sum / N else MeanD := 0;
end;

(* ---------- test-only AV1 sequence header colour_config parser ---------- *)

type
  TBitRd = record
    D: TBytes;
    Pos, Lim: Integer; (* in bits *)
  end;

function RB(var R: TBitRd; N: Integer): Cardinal;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to N do
  begin
    if R.Pos >= R.Lim then raise EImgFormat.Create('seq hdr truncated');
    Result := (Result shl 1) or ((R.D[R.Pos shr 3] shr (7 - (R.Pos and 7))) and 1);
    Inc(R.Pos);
  end;
end;

procedure RUvlc(var R: TBitRd);
var
  Lz: Integer;
begin
  Lz := 0;
  while RB(R, 1) = 0 do Inc(Lz);
  if Lz < 32 then RB(R, Lz);
end;

(* fills Img.CICP / FullRange from the first sequence header in Obus *)
procedure ParseSeqColor(const Obus: TBytes; var Img: TAv1Image);
var
  Sh: TBytes;
  R: TBitRd;
  P, Prof, I, N, BufLen: Integer;
  Reduced, Timing, DecModel, InitDisp, Mono, OrderHint, ForceSct: Boolean;
  CP, TC, MC: Integer;
begin
  Sh := AvifFindSequenceHeaderObu(Obus);
  if Length(Sh) < 2 then Exit;
  P := 1;
  if (Sh[0] and 4) <> 0 then Inc(P);
  if (Sh[0] and 2) <> 0 then
    while Sh[P] and $80 <> 0 do Inc(P);
  if (Sh[0] and 2) <> 0 then Inc(P);
  R.D := Sh;
  R.Pos := P * 8;
  R.Lim := Length(Sh) * 8;
  Prof := RB(R, 3);
  RB(R, 1);
  Reduced := RB(R, 1) = 1;
  BufLen := 0;
  DecModel := False;
  if Reduced then
    RB(R, 5)
  else
  begin
    Timing := RB(R, 1) = 1;
    if Timing then
    begin
      RB(R, 32);
      RB(R, 32);
      if RB(R, 1) = 1 then RUvlc(R);
      DecModel := RB(R, 1) = 1;
      if DecModel then
      begin
        BufLen := RB(R, 5) + 1;
        RB(R, 32);
        RB(R, 5);
        RB(R, 5);
      end;
    end;
    InitDisp := RB(R, 1) = 1;
    N := RB(R, 5) + 1;
    for I := 0 to N - 1 do
    begin
      RB(R, 12);
      if RB(R, 5) > 7 then RB(R, 1);
      if DecModel then
        if RB(R, 1) = 1 then
        begin
          RB(R, BufLen);
          RB(R, BufLen);
          RB(R, 1);
        end;
      if InitDisp then
        if RB(R, 1) = 1 then RB(R, 4);
    end;
  end;
  I := RB(R, 4) + 1;
  N := RB(R, 4) + 1;
  RB(R, I);
  RB(R, N);
  if not Reduced then
    if RB(R, 1) = 1 then
    begin
      RB(R, 4);
      RB(R, 3);
    end;
  RB(R, 3);
  OrderHint := False;
  if not Reduced then
  begin
    RB(R, 4);
    OrderHint := RB(R, 1) = 1;
    if OrderHint then RB(R, 2);
    if RB(R, 1) = 1 then ForceSct := True else ForceSct := RB(R, 1) = 1;
    if ForceSct then
      if RB(R, 1) = 0 then RB(R, 1);
    if OrderHint then RB(R, 3);
  end;
  RB(R, 3);
  (* color_config *)
  if RB(R, 1) = 1 then
    if Prof = 2 then RB(R, 1);
  if Prof = 1 then Mono := False else Mono := RB(R, 1) = 1;
  CP := 2;
  TC := 2;
  MC := 2;
  if RB(R, 1) = 1 then
  begin
    CP := RB(R, 8);
    TC := RB(R, 8);
    MC := RB(R, 8);
  end;
  Img.ColorPrimaries := CP;
  Img.TransferCharacteristics := TC;
  Img.MatrixCoefficients := MC;
  if Mono then
    Img.FullRange := RB(R, 1) = 1
  else if (CP = 1) and (TC = 13) and (MC = 0) then
    Img.FullRange := True
  else
    Img.FullRange := RB(R, 1) = 1;
end;

(* ---------- dav1d-backed item decoder ---------- *)

var
  DecodeCalls: Integer;

procedure PutLE(var B: TBytes; P: Integer; V: Cardinal; N: Integer);
var
  I: Integer;
begin
  for I := 0 to N - 1 do B[P + I] := (V shr (8 * I)) and $FF;
end;

procedure Dav1dDecode(const Data, Config: TBytes; out Img: TAv1Image);
var
  Ivf, Y4m: TBytes;
  D: TBytes;
  FIvf, FY4m, Hdr, Tok: string;
  P, W, H, Depth, SubX, SubY, Pl, X, Y, BPS, PW, PH, Q: Integer;
  Mono: Boolean;
  Info: TAv1StreamInfo;
begin
  Inc(DecodeCalls);
  D := Data;
  if (Length(Config) > 4) and (Length(AvifFindSequenceHeaderObu(Data)) = 0) then
  begin
    SetLength(D, Length(Config) - 4 + Length(Data));
    Move(Config[4], D[0], Length(Config) - 4);
    Move(Data[0], D[Length(Config) - 4], Length(Data));
  end;
  SetLength(Ivf, 32 + 12 + Length(D));
  FillChar(Ivf[0], 44, 0);
  Ivf[0] := Ord('D'); Ivf[1] := Ord('K'); Ivf[2] := Ord('I'); Ivf[3] := Ord('F');
  PutLE(Ivf, 6, 32, 2);
  Ivf[8] := Ord('A'); Ivf[9] := Ord('V'); Ivf[10] := Ord('0'); Ivf[11] := Ord('1');
  PutLE(Ivf, 16, 1, 4);
  PutLE(Ivf, 20, 1, 4);
  PutLE(Ivf, 24, 1, 4);
  PutLE(Ivf, 32, Length(D), 4);
  Move(D[0], Ivf[44], Length(D));
  FIvf := WorkDir + 'dec.ivf';
  FY4m := WorkDir + 'dec.y4m';
  WriteFileBytes(FIvf, Ivf);
  DeleteFile(FY4m);
  if not Run(FindExe('dav1d'), ['-q', '-i', FIvf, '-o', FY4m]) then
    raise EImgFormat.Create('dav1d failed');
  Y4m := ReadFileBytes(FY4m);
  P := 0;
  Hdr := '';
  while (P < Length(Y4m)) and (Y4m[P] <> 10) do
  begin
    Hdr := Hdr + Char(Y4m[P]);
    Inc(P);
  end;
  Inc(P);
  W := 0;
  H := 0;
  Depth := 8;
  SubX := 1;
  SubY := 1;
  Mono := False;
  Hdr := Hdr + ' ';
  while Hdr <> '' do
  begin
    Q := Pos(' ', Hdr);
    Tok := Copy(Hdr, 1, Q - 1);
    Delete(Hdr, 1, Q);
    if Tok = '' then Continue;
    case Tok[1] of
      'W': W := StrToInt(Copy(Tok, 2, 10));
      'H': H := StrToInt(Copy(Tok, 2, 10));
      'C':
        begin
          Tok := Copy(Tok, 2, 20);
          if Copy(Tok, 1, 4) = 'mono' then
          begin
            Mono := True;
            Delete(Tok, 1, 4);
            if Tok <> '' then Depth := StrToInt(Tok);
          end
          else
          begin
            if Copy(Tok, 1, 3) = '420' then begin SubX := 1; SubY := 1; end;
            if Copy(Tok, 1, 3) = '422' then begin SubX := 1; SubY := 0; end;
            if Copy(Tok, 1, 3) = '444' then begin SubX := 0; SubY := 0; end;
            if (Length(Tok) > 4) and (Tok[4] = 'p') then Depth := StrToInt(Copy(Tok, 5, 5));
          end;
        end;
    end;
  end;
  (* skip "FRAME\n" *)
  while (P < Length(Y4m)) and (Y4m[P] <> 10) do Inc(P);
  Inc(P);
  if Mono then Av1InitImage(Img, W, H, Depth, True, 1, 1)
  else Av1InitImage(Img, W, H, Depth, False, SubX, SubY);
  if Depth > 8 then BPS := 2 else BPS := 1;
  for Pl := 0 to 2 do
  begin
    if Mono and (Pl > 0) then Break;
    PW := Img.Planes[Pl].Width;
    PH := Img.Planes[Pl].Height;
    for Y := 0 to PH - 1 do
      for X := 0 to PW - 1 do
      begin
        if BPS = 1 then
          Img.Planes[Pl].Data[Y * PW + X] := Y4m[P]
        else
          Img.Planes[Pl].Data[Y * PW + X] := Y4m[P] or (Word(Y4m[P + 1]) shl 8);
        Inc(P, BPS);
      end;
  end;
  ParseSeqColor(D, Img);
end;

(* fast fake decoder for fuzzing: a grey image of the av1C/ispe-less size *)
procedure FakeDecode(const Data, Config: TBytes; out Img: TAv1Image);
var
  Info: TAv1StreamInfo;
  W, H: Integer;
begin
  if Length(Data) < 4 then raise EImgFormat.Create('fake: too short');
  W := 1 + Data[Length(Data) div 2] mod 300;
  H := 1 + Data[Length(Data) div 3] mod 300;
  if AvifParseAv1C(Config, Info) and not Info.Mono then
    Av1InitImage(Img, W + 512, H + 512, 8, False, 1, 1)
  else
    Av1InitImage(Img, W + 512, H + 512, 8, True, 1, 1);
end;

(* ---------- helpers ---------- *)

function LoadBytesDoc(const B: TBytes): TRaster;
var
  D: TImgDocument;
begin
  D := LoadAvifFromBytes(B);
  try
    Result := D[0].Raster.Clone;
  finally
    D.Free;
  end;
end;

function RefDecode(const FN: string): TRaster;
var
  Pam: string;
begin
  Result := nil;
  if not HaveRef then Exit;
  Pam := WorkDir + 'ref.pam';
  DeleteFile(Pam);
  if Run(RefExe, [FN, Pam]) then Result := ReadPam(Pam);
end;

function PillowDecode(const FN: string; Transpose: Boolean): TRaster;
var
  Py, Pam: string;
  L: TStringList;
begin
  Result := nil;
  if not HavePython then Exit;
  Py := WorkDir + 'pil_dec.py';
  Pam := WorkDir + 'pil.pam';
  L := TStringList.Create;
  try
    L.Add('import sys');
    L.Add('from PIL import Image, ImageOps');
    L.Add('im = Image.open(sys.argv[1])');
    L.Add('if sys.argv[3] == "1": im = ImageOps.exif_transpose(im)');
    L.Add('im = im.convert("RGBA")');
    L.Add('f = open(sys.argv[2], "wb")');
    L.Add('f.write(b"P7\nWIDTH %d\nHEIGHT %d\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n" % im.size)');
    L.Add('f.write(im.tobytes()); f.close()');
    L.SaveToFile(Py);
  finally
    L.Free;
  end;
  DeleteFile(Pam);
  if Run(FindExe('python3'), ['-I', Py, FN, Pam, IntToStr(Ord(Transpose))]) then
    Result := ReadPam(Pam);
end;

(* ---------- 1. in-process tests ---------- *)

function TestPhoto(W, H: Integer; Alpha: Boolean): TRaster;
var
  X, Y, A: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      if Alpha then A := Clamp255(255 * (X + Y) div Max(1, W + H - 2) + Rnd(11) - 5) else A := 255;
      Result[X, Y] := MakePixel(Clamp255(Round(128 + 100 * Sin(X / 7) + Rnd(25) - 12)),
        Clamp255(Round(128 + 90 * Cos(Y / 5 + X / 40) + Rnd(25) - 12)),
        Clamp255((X * 255) div Max(1, W - 1) div 2 + (Y * 255) div Max(1, H - 1) div 2), A);
    end;
end;

procedure TestColour;
var
  R, R2: TRaster;
  Img, AImg: TAv1Image;
  C: TAvifCicp;
  M: Integer;
  Mean: Double;
  I, V: Integer;
begin
  R := TestPhoto(37, 23, True);
  R2 := TRaster.Create(0, 0);
  try
    FillChar(AImg, SizeOf(AImg), 0);
    (* identity: exact *)
    AvifRasterToYuv(R, 0, True, 1, 1, Img);
    Check((Img.SubX = 0) and (Img.SubY = 0), 'identity forces 4:4:4');
    C.Primaries := 1; C.Transfer := 13; C.Matrix := 0; C.FullRange := True;
    AvifRasterAlphaToImage(R, AImg);
    AvifYuvToRaster(Img, C, True, AImg, False, R2);
    Diff(R, R2, True, M, Mean);
    Check(M = 0, 'identity round trip exact');
    (* BT.601 full 4:4:4 *)
    AvifRasterToYuv(R, 6, True, 0, 0, Img);
    C.Matrix := 6;
    AvifYuvToRaster(Img, C, False, AImg, False, R2);
    Diff(R, R2, False, M, Mean);
    WriteLn(Format('  BT.601 full 4:4:4 8-bit round trip: max %d mean %.3f', [M, Mean]));
    Check(M <= 2, 'BT.601 444 round trip');
    (* BT.709 limited 4:4:4 *)
    AvifRasterToYuv(R, 1, False, 0, 0, Img);
    C.Matrix := 1;
    C.FullRange := False;
    AvifYuvToRaster(Img, C, False, AImg, False, R2);
    Diff(R, R2, False, M, Mean);
    WriteLn(Format('  BT.709 limited 4:4:4 round trip: max %d mean %.3f', [M, Mean]));
    Check(M <= 3, 'BT.709 limited round trip');
    (* YCgCo *)
    AvifRasterToYuv(R, 8, True, 0, 0, Img);
    C.Matrix := 8;
    C.FullRange := True;
    AvifYuvToRaster(Img, C, False, AImg, False, R2);
    Diff(R, R2, False, M, Mean);
    Check(M <= 2, 'YCgCo round trip');
    (* 4:2:0 runs *)
    AvifRasterToYuv(R, 6, True, 1, 1, Img);
    Check((Img.Planes[1].Width = 19) and (Img.Planes[1].Height = 12), '420 chroma size');
    C.Matrix := 6;
    AvifYuvToRaster(Img, C, False, AImg, False, R2);
    Diff(R, R2, False, M, Mean);
    WriteLn(Format('  BT.601 4:2:0 round trip (photo with high-frequency chroma): max %d mean %.3f', [M, Mean]));
    Check(Mean < 12, '420 round trip mean');
    (* limited-range alpha expansion *)
    Av1InitImage(AImg, 4, 1, 8, True, 1, 1);
    AImg.Planes[0].Data[0] := 16; AImg.Planes[0].Data[1] := 235;
    AImg.Planes[0].Data[2] := 0; AImg.Planes[0].Data[3] := 126;
    AvifLimitedToFullAlpha(AImg);
    Check((AImg.Planes[0].Data[0] = 0) and (AImg.Planes[0].Data[1] = 255) and
      (AImg.Planes[0].Data[2] = 0) and (AImg.Planes[0].Data[3] = 128), 'limited alpha -> full');
    (* 10-bit grey ramp, mono limited: matches formula *)
    Av1InitImage(Img, 1024, 1, 10, True, 1, 1);
    for I := 0 to 1023 do Img.Planes[0].Data[I] := I;
    C.Matrix := 2; C.FullRange := False;
    AvifYuvToRaster(Img, C, False, AImg, False, R2);
    M := 0;
    for I := 0 to 1023 do
    begin
      V := Round(EnsureRange((I - 64) / 876, 0, 1) * 255);
      M := Max(M, Abs(V - R2.Data[I].G));
    end;
    Check(M <= 1, '10-bit limited mono ramp');
  finally
    R.Free;
    R2.Free;
  end;
end;

procedure TestSpeed;
var
  Img, A: TAv1Image;
  C: TAvifCicp;
  R: TRaster;
  I: Integer;
  T0: TDateTime;
  Ms: Int64;
begin
  Av1InitImage(Img, 4000, 3000, 10, False, 1, 1);
  for I := 0 to High(Img.Planes[0].Data) do Img.Planes[0].Data[I] := (I * 7) and 1023;
  for I := 0 to High(Img.Planes[1].Data) do
  begin
    Img.Planes[1].Data[I] := (I * 3) and 1023;
    Img.Planes[2].Data[I] := (I * 5) and 1023;
  end;
  Av1InitImage(A, 4000, 3000, 10, True, 1, 1);
  C.Primaries := 1; C.Transfer := 13; C.Matrix := 6; C.FullRange := False;
  R := TRaster.Create(0, 0);
  try
    T0 := Now;
    AvifYuvToRaster(Img, C, True, A, False, R);
    Ms := MilliSecondsBetween(Now, T0);
    WriteLn('  YUV->RGB 4000x3000 10-bit 4:2:0 + alpha (bilinear): ', Ms, ' ms');
    Check(Ms < 5000, 'YUV->RGB speed');
  finally
    R.Free;
  end;
end;

procedure TestContainerWriter;
var
  Col, Alp: TAvifCodedImage;
  B: TBytes;
  HF: THeifFile;
  P, A, K: Integer;
  Info: TAv1StreamInfo;
  Refs: TCardinalArray;
  W: THeifWriter;
  S: TMemoryStream;
  Ok: Boolean;
  Msg: string;
  Doc: TImgDocument;
begin
  FillChar(Col, SizeOf(Col), 0);
  FillChar(Alp, SizeOf(Alp), 0);
  Col.Width := 33; Col.Height := 17;
  SetLength(Col.Obus, 5);
  Col.Obus[0] := $0A; Col.Obus[1] := 3; Col.Obus[2] := 1; Col.Obus[3] := 2; Col.Obus[4] := 3;
  Col.Info.SeqProfile := 1; Col.Info.SeqLevelIdx := 8; Col.Info.BitDepth := 10;
  Col.Info.SubX := 0; Col.Info.SubY := 0;
  Col.Cicp.Primaries := 9; Col.Cicp.Transfer := 16; Col.Cicp.Matrix := 9; Col.Cicp.FullRange := False;
  Alp := Col;
  Alp.Info.Mono := True; Alp.Info.SeqProfile := 0;
  B := AvifAssemble(Col, True, Alp, True);
  Check(IsAvifHeader(B), 'written file detected as AVIF');
  HF := THeifFile.Create;
  try
    HF.LoadFromBytes(B);
    P := HF.PrimaryIndex;
    Check(P >= 0, 'writer: primary');
    if P >= 0 then
    begin
      Check(HF.Items[P].ItemType = FCC_av01, 'writer: av01');
      Check(Length(HF.ItemData(P)) = 5, 'writer: item data');
      Check(HF.ItemData(P)[4] = 3, 'writer: item bytes');
      K := HF.ItemProperty(P, FCC_av1C);
      Check((K >= 0) and AvifParseAv1C(HF.Properties[K].Payload, Info) and (Info.BitDepth = 10) and
        (Info.SeqProfile = 1) and (Info.SeqLevelIdx = 8) and (Length(Info.SeqHeaderObu) = 5),
        'writer: av1C round trip (+ configOBUs extracted)');
      Check(HF.ItemPropertyEssential(P, FCC_av1C), 'av1C essential');
      K := HF.ItemProperty(P, FCC_colr);
      Check((K >= 0) and (HF.Properties[K].MatrixCoefficients = 9) and
        (HF.Properties[K].TransferCharacteristics = 16) and not HF.Properties[K].FullRange, 'writer: nclx');
      K := HF.ItemProperty(P, FCC_ispe);
      Check((K >= 0) and (HF.Properties[K].Width = 33) and (HF.Properties[K].Height = 17), 'writer: ispe');
      Refs := HF.RefsTo(HF.Items[P].Id, FCC_auxl);
      Check(Length(Refs) = 1, 'writer: auxl');
      if Length(Refs) = 1 then
      begin
        A := HF.FindItem(Refs[0]);
        K := HF.ItemProperty(A, FCC_auxC);
        Check((K >= 0) and (HF.Properties[K].AuxType = AuxTypeAlphaAvif), 'writer: auxC');
        Check(Length(HF.RefsFrom(HF.Items[P].Id, FCC_prem)) = 1, 'writer: prem');
        K := HF.ItemProperty(A, FCC_pixi);
        Check((K >= 0) and (Length(HF.Properties[K].BitsPerChannel) = 1), 'writer: alpha pixi');
      end;
    end;
  finally
    HF.Free;
  end;
  (* HEVC file: the clear message; HeifPrimaryItemType *)
  W := THeifWriter.Create;
  try
    W.SetBrands(FCC_heic, [FCC_mif1, FCC_heic]);
    K := W.AddItem(FCC_hvc1, '', Col.Obus);
    W.Associate(K, W.AddProperty(FCC_ispe, HeifIspePayload(16, 16)), False);
    B := W.SaveToBytes;
  finally
    W.Free;
  end;
  Check(not IsAvifHeader(B), 'heic not detected as avif');
  Check(IsHeifHeader(B), 'heic detected as heif');
  S := TMemoryStream.Create;
  try
    S.WriteBuffer(B[0], 3); (* 3 junk bytes: the file starts at position 3 *)
    S.WriteBuffer(B[0], Length(B));
    S.Position := 3;
    Check(HeifPrimaryItemType(S) = 'hvc1', 'HeifPrimaryItemType hvc1');
    Check(S.Position = 3, 'HeifPrimaryItemType restores position');
    S.Clear;
    S.WriteBuffer(B[0], Length(B));
    S.Position := 0;
    Ok := False;
    Msg := '';
    try
      Doc := LoadAvif(S);
      Doc.Free;
    except
      on E: EImgFormat do
      begin
        Ok := True;
        Msg := E.Message;
      end;
    end;
    Check(Ok and (Msg = HeicUnsupportedMsg), 'HEVC message: ' + Msg);
  finally
    S.Free;
  end;
  (* major mif1 + compatible avif *)
  W := THeifWriter.Create;
  try
    W.SetBrands(FCC_mif1, [FCC_mif1, FCC_avif, FCC_miaf]);
    W.AddItem(FCC_av01, '', Col.Obus);
    B := W.SaveToBytes;
  finally
    W.Free;
  end;
  Check(IsAvifHeader(B), 'mif1 major + avif compatible detected');
  S := TMemoryStream.Create;
  try
    S.WriteBuffer(B[0], Length(B));
    S.Position := 0;
    Check(DetectImageFormat(S) = '.avif', 'DetectImageFormat -> .avif');
    Check(HeifPrimaryItemType(S) = 'av01', 'HeifPrimaryItemType av01');
    S.Position := 0;
    S.Size := 10;
    Check(HeifPrimaryItemType(S) = '', 'HeifPrimaryItemType on garbage');
  finally
    S.Free;
  end;
end;

(* ---------- 2./3. corpus ---------- *)

var
  Corpus: TStringList;

procedure ListCorpus;
var
  SR: TSearchRec;
begin
  Corpus := TStringList.Create;
  if (CorpusDir = '') or not DirectoryExists(CorpusDir) then Exit;
  if FindFirst(CorpusDir + '*.avif', faAnyFile, SR) = 0 then
  begin
    repeat
      Corpus.Add(SR.Name);
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  Corpus.Sort;
end;

procedure TestCorpusParse;
var
  I, P: Integer;
  HF: THeifFile;
  Ok: Boolean;
begin
  for I := 0 to Corpus.Count - 1 do
  begin
    HF := THeifFile.Create;
    Ok := False;
    try
      try
        HF.LoadFromBytes(ReadFileBytes(CorpusDir + Corpus[I]));
        P := HF.PrimaryIndex;
        Ok := (P >= 0) and ((HF.Items[P].ItemType = FCC_av01) or (HF.Items[P].ItemType = FCC_grid)) and
          (Length(HF.ItemData(P)) > 0) and IsAvifHeader(HF.Data);
      except
        on E: Exception do WriteLn('  ', Corpus[I], ': ', E.Message);
      end;
    finally
      HF.Free;
    end;
    Check(Ok, 'parse ' + Corpus[I]);
  end;
end;

function HasTransform(const N: string): Boolean;
begin
  Result := (Pos('irot', N) = 1) or (Pos('imir', N) = 1) or (Pos('clap', N) = 1);
end;

(* variant_X.avif / variantb_X.avif (re-encoded containers) -> X.avif *)
function BaseName(const N: string): string;
begin
  Result := N;
  if Pos('variantb_', N) = 1 then Result := Copy(N, 10, MaxInt)
  else if Pos('variant_', N) = 1 then Result := Copy(N, 9, MaxInt);
end;

procedure TestCorpusLoad(Native: Boolean);
var
  I, M, MaxAll: Integer;
  Mean: Double;
  Mine, Ref, Ref2: TRaster;
  FN, RefFN, Nm, Tag: string;
  Lim: Integer;
begin
  MaxAll := 0;
  for I := 0 to Corpus.Count - 1 do
  begin
    FN := CorpusDir + Corpus[I];
    Nm := BaseName(Corpus[I]);
    RefFN := CorpusDir + Nm;
    Mine := nil;
    Ref := nil;
    try
      try
        Mine := LoadBytesDoc(ReadFileBytes(FN));
      except
        on E: Exception do WriteLn('  ', Corpus[I], ': ', E.ClassName, ' ', E.Message);
      end;
      Check(Mine <> nil, 'load ' + Corpus[I]);
      if Mine = nil then Continue;
      Tag := '';
      if HasTransform(Nm) then
      begin
        (* irot/imir vs Pillow + exif_transpose (Pillow ignores clap) *)
        if Pos('clap', Nm) = 1 then
        begin
          Ref := RefDecode(RefFN);
          if Ref <> nil then
          begin
            if Nm = 'clap_444.avif' then
              Ref.Crop(IntRect(10, 20, 111, 81))
            else
            begin
              Ref.Crop(IntRect(10, 20, 110, 80));
              Ref.Rotate90CCW;
              Ref.FlipHorizontal;
            end;
          end;
          Tag := 'avifref+crop';
        end
        else
        begin
          Ref := PillowDecode(RefFN, True);
          Tag := 'Pillow exif_transpose';
          Ref2 := PillowDecode(RefFN, False);
          (* Pillow uses libyuv: compare the geometry with a loose limit, and
             the colour exactly against avifref after the same transform *)
          if (Ref2 <> nil) and HaveRef then
          begin
            Ref2.Free;
            Ref2 := RefDecode(RefFN);
            if Ref2 <> nil then
            begin
              case LastAvifInfo.Rotation of
                1: Ref2.Rotate90CCW;
                2: Ref2.Rotate180;
                3: Ref2.Rotate90CW;
              end;
              if LastAvifInfo.Mirror = 0 then Ref2.FlipVertical;
              if LastAvifInfo.Mirror = 1 then Ref2.FlipHorizontal;
              Diff(Mine, Ref2, True, M, Mean);
              Check(M <= 1, 'colour vs avifref (transformed) ' + Corpus[I]);
            end;
          end;
          Ref2.Free;
        end;
      end
      else
      begin
        Ref := RefDecode(RefFN);
        Tag := 'avifref';
      end;
      if Ref = nil then
      begin
        Inc(Skipped);
        Continue;
      end;
      Diff(Mine, Ref, True, M, Mean);
      if Tag = 'Pillow exif_transpose' then Lim := 4
      (* libavif hands the 8-bit un-premultiply (no chroma upsampling) to
         libyuv's fixed-point ARGBUnattenuate even with avoidLibYUV *)
      else if Pos('prem_444', Nm) = 1 then Lim := 2
      else Lim := 1;
      WriteLn(Format('  %-26s %4dx%-4d vs %-22s max %3d mean %.4f', [Corpus[I], Mine.Width,
        Mine.Height, Tag, M, Mean]));
      Check(M <= Lim, 'pixels ' + Corpus[I]);
      if M > Lim then WritePam(Mine, WorkDir + 'fail_' + ChangeFileExt(Corpus[I], '.pam'));
      if Tag <> 'Pillow exif_transpose' then MaxAll := Max(MaxAll, M);
    finally
      Mine.Free;
      Ref.Free;
    end;
  end;
  if Native then
    WriteLn('  native decoder: overall max difference vs avifref: ', MaxAll)
  else
    WriteLn('  dav1d planes + our container/YUV->RGB: overall max difference vs avifref: ', MaxAll);
end;

(* ---------- 4. writer: re-wrap avifenc AV1 data ---------- *)

function ExtractCoded(HF: THeifFile; Idx: Integer; out C: TAvifCodedImage): Boolean;
var
  K: Integer;
begin
  FillChar(C, SizeOf(C), 0);
  Result := HF.Items[Idx].ItemType = FCC_av01;
  if not Result then Exit;
  C.Obus := HF.ItemData(Idx);
  K := HF.ItemProperty(Idx, FCC_av1C);
  if K >= 0 then AvifParseAv1C(HF.Properties[K].Payload, C.Info);
  K := HF.ItemProperty(Idx, FCC_ispe);
  if K >= 0 then
  begin
    C.Width := HF.Properties[K].Width;
    C.Height := HF.Properties[K].Height;
  end;
  C.Cicp.Primaries := 2; C.Cicp.Transfer := 2; C.Cicp.Matrix := 2; C.Cicp.FullRange := True;
  K := HF.ItemProperty(Idx, FCC_colr);
  if (K >= 0) and (HF.Properties[K].Kind = hpkColrNclx) then
  begin
    C.Cicp.Primaries := HF.Properties[K].ColourPrimaries;
    C.Cicp.Transfer := HF.Properties[K].TransferCharacteristics;
    C.Cicp.Matrix := HF.Properties[K].MatrixCoefficients;
    C.Cicp.FullRange := HF.Properties[K].FullRange;
  end;
end;

procedure TestRewrap;
var
  I, P, A, K, M, N: Integer;
  Mean: Double;
  HF: THeifFile;
  Col, Alp: TAvifCodedImage;
  HasA, Prem: Boolean;
  Refs: TCardinalArray;
  B: TBytes;
  FN, Out: string;
  R1, R2: TRaster;
begin
  N := 0;
  for I := 0 to Corpus.Count - 1 do
  begin
    if HasTransform(BaseName(Corpus[I])) then Continue;
    FN := CorpusDir + Corpus[I];
    HF := THeifFile.Create;
    try
      HF.LoadFromBytes(ReadFileBytes(FN));
      P := HF.PrimaryIndex;
      if not ExtractCoded(HF, P, Col) then Continue; (* grids *)
      HasA := False;
      Prem := False;
      Refs := HF.RefsTo(HF.Items[P].Id, FCC_auxl);
      if Length(Refs) > 0 then
      begin
        A := HF.FindItem(Refs[0]);
        HasA := ExtractCoded(HF, A, Alp);
        Prem := Length(HF.RefsFrom(HF.Items[P].Id, FCC_prem)) > 0;
      end;
      B := AvifAssemble(Col, HasA, Alp, Prem);
    finally
      HF.Free;
    end;
    Out := WorkDir + 'rewrap.avif';
    WriteFileBytes(Out, B);
    Inc(N);
    R1 := RefDecode(CorpusDir + BaseName(Corpus[I]));
    R2 := RefDecode(Out);
    try
      if (R1 <> nil) then
      begin
        Diff(R1, R2, True, M, Mean);
        Check(M = 0, 'rewrap avifref identical ' + Corpus[I]);
      end;
    finally
      R1.Free;
      R2.Free;
    end;
    R1 := PillowDecode(CorpusDir + BaseName(Corpus[I]), False);
    R2 := PillowDecode(Out, False);
    try
      if R1 <> nil then
      begin
        Diff(R1, R2, True, M, Mean);
        Check(M = 0, 'rewrap Pillow identical ' + Corpus[I]);
      end;
    finally
      R1.Free;
      R2.Free;
    end;
    (* avifdec (strict mode) must accept it *)
    if FindExe('avifdec') <> '' then
      Check(Run('/bin/sh', ['-c', 'avifdec "' + Out + '" "' + WorkDir + 'rewrap.png" >/dev/null 2>&1']),
        'avifdec accepts ' + Corpus[I]);
  end;
  WriteLn('  re-wrapped ', N, ' files');
end;

(* ---------- 5. track path ---------- *)

procedure TestTrack;
var
  B: TBytes;
  I: Integer;
  Mine, Ref: TRaster;
  M: Integer;
  Mean: Double;
begin
  if not FileExists(CorpusDir + 'seq.avif') then Exit;
  B := ReadFileBytes(CorpusDir + 'seq.avif');
  (* turn the meta box into 'free' *)
  I := 0;
  while I + 8 <= Length(B) do
  begin
    if (B[I + 4] = Ord('m')) and (B[I + 5] = Ord('e')) and (B[I + 6] = Ord('t')) and
      (B[I + 7] = Ord('a')) then
    begin
      B[I + 4] := Ord('f'); B[I + 5] := Ord('r'); B[I + 6] := Ord('e'); B[I + 7] := Ord('e');
      Break;
    end;
    I := I + Integer((Cardinal(B[I]) shl 24) or (Cardinal(B[I + 1]) shl 16) or
      (Cardinal(B[I + 2]) shl 8) or B[I + 3]);
  end;
  Mine := nil;
  try
    Mine := LoadBytesDoc(B);
  except
    on E: Exception do WriteLn('  track: ', E.Message);
  end;
  Check((Mine <> nil) and LastAvifInfo.FromTrack and LastAvifInfo.HasAlpha, 'avis track load');
  Ref := RefDecode(CorpusDir + 'seq.avif');
  try
    if (Mine <> nil) and (Ref <> nil) then
    begin
      Diff(Mine, Ref, True, M, Mean);
      WriteLn(Format('  avis first sample (colour+alpha tracks) vs avifref: max %d mean %.4f', [M, Mean]));
      Check(M <= 1, 'avis track pixels');
    end;
  finally
    Mine.Free;
    Ref.Free;
  end;
end;

(* ---------- 6. fuzzing ---------- *)

procedure TestFuzz(Iter: Integer; Native: Boolean);
var
  Wrapped: Integer;
  FirstWrapped: string;
  I, J, K, N, Bad, Good: Integer;
  Src, B: TBytes;
  R: TRaster;
  Names: array of string;
begin
  if Native then
    RegisterHeifItemDecoder(FCC_av01, DecodeAv1Item)
  else
    RegisterHeifItemDecoder(FCC_av01, FakeDecode);
  Wrapped := 0;
  FirstWrapped := '';
  Bad := 0;
  Good := 0;
  SetLength(Names, 0);
  for I := 0 to Corpus.Count - 1 do
    if (Pos('grid', Corpus[I]) = 1) or (Pos('alpha', Corpus[I]) = 1) or (Pos('clap', Corpus[I]) = 1) or
      (Pos('prem', Corpus[I]) = 1) or (Corpus[I] = 'seq.avif') or (Corpus[I] = 'irotimir_1_0.avif') then
    begin
      SetLength(Names, Length(Names) + 1);
      Names[High(Names)] := Corpus[I];
    end;
  for K := 0 to High(Names) do
  begin
    Src := ReadFileBytes(CorpusDir + Names[K]);
    for I := 0 to Iter - 1 do
    begin
      B := Copy(Src, 0, Length(Src));
      case I mod 4 of
        0: SetLength(B, Rnd(Length(B) + 1));
        1: for J := 0 to Rnd(4) do B[Rnd(Length(B))] := Rnd(256);
        2: for J := 0 to Rnd(20) do B[Rnd(Min(Length(B), 1200))] := Rnd(256);
        3: begin
             N := Rnd(Min(Length(B), 900));
             B[N] := $FF; if N + 1 < Length(B) then B[N + 1] := $FF;
           end;
      end;
      try
        R := LoadBytesDoc(B);
        R.Free;
        Inc(Good);
      except
        on E: EImgFormat do
        begin
          Inc(Bad);
          (* a non-EImgFormat exception from inside, converted by LoadAvif *)
          if Pos('AVIF: corrupt data (', E.Message) = 1 then
          begin
            Inc(Wrapped);
            if FirstWrapped = '' then FirstWrapped := Names[K] + ' #' + IntToStr(I) + ': ' + E.Message;
          end;
        end;
        on E: Exception do
        begin
          Check(False, 'fuzz ' + Names[K] + ' #' + IntToStr(I) + ': ' + E.ClassName + ' ' + E.Message);
        end;
      end;
    end;
  end;
  WriteLn(Format('  fuzz (native=%d): %d files x %d mutations: %d loaded, %d EImgFormat (%d of them converted from other exceptions)',
    [Ord(Native), Length(Names), Iter, Good, Bad, Wrapped]));
  if FirstWrapped <> '' then WriteLn('    first converted: ', FirstWrapped);
  if not Native then Check(Wrapped = 0, 'container code raises EImgFormat itself');
  Check(Good + Bad = Length(Names) * Iter, 'fuzz only EImgFormat');
end;

(* ---------- HEIC (HEVC) files made by libheif, $AVIF_HEIC ---------- *)

procedure TestHeic(const Dir: string);
var
  SR: TSearchRec;
  B: TBytes;
  S: TMemoryStream;
  Msg, T: string;
  HF: THeifFile;
  I, K, N: Integer;
  AuxOk: Boolean;
begin
  N := 0;
  if FindFirst(Dir + '*.heic', faAnyFile, SR) = 0 then
  begin
    repeat
      B := ReadFileBytes(Dir + SR.Name);
      Inc(N);
      Check(IsHeifHeader(B) and not IsAvifHeader(B), 'heic brands ' + SR.Name);
      S := TMemoryStream.Create;
      try
        S.WriteBuffer(B[0], Length(B));
        S.Position := 0;
        T := HeifPrimaryCodedItemType(S);
        Check((T = 'hvc1') or (T = 'hev1'), 'heic primary coded type ' + SR.Name + ' = ' + T);
        Msg := '';
        try
          LoadAvif(S).Free;
        except
          on E: Exception do Msg := E.ClassName + ':' + E.Message;
        end;
        Check(Msg = 'EImgFormat:' + HeicUnsupportedMsg, 'heic message ' + SR.Name + ' ' + Msg);
      finally
        S.Free;
      end;
      HF := THeifFile.Create;
      try
        HF.LoadFromBytes(B);
        AuxOk := True;
        for I := 0 to High(HF.Items) do
        begin
          K := HF.ItemProperty(I, FCC_auxC);
          if K >= 0 then
            AuxOk := AuxOk and (HF.Properties[K].AuxType = AuxTypeAlphaHevc);
          if HF.Items[I].ItemType = FCC_hvc1 then
            AuxOk := AuxOk and (HF.ItemProperty(I, FCC_hvcC) >= 0) and
              (HF.Properties[HF.ItemProperty(I, FCC_hvcC)].Kind = hpkHvcC);
        end;
        Check(AuxOk, 'heic hvcC / HEVC alpha auxC ' + SR.Name);
      finally
        HF.Free;
      end;
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  WriteLn('  ', N, ' HEIC files');
end;

(* ---------- 7. native codec ---------- *)

function NativeDecoderWorks: Boolean;
var
  HF: THeifFile;
  Img: TAv1Image;
begin
  Result := False;
  if not FileExists(CorpusDir + 'fmt_420_8_full.avif') then Exit;
  HF := THeifFile.Create;
  try
    try
      HF.LoadFromBytes(ReadFileBytes(CorpusDir + 'fmt_420_8_full.avif'));
      DecodeAv1Item(HF.ItemData(HF.PrimaryIndex), nil, Img);
      Result := Img.Width = 199;
    except
      on E: Exception do WriteLn('  native decoder not usable yet: ', E.Message);
    end;
  finally
    HF.Free;
  end;
end;

function NativeEncoderWorks: Boolean;
var
  Img: TAv1Image;
  Opts: TAv1EncodeOptions;
  Info: TAv1StreamInfo;
  B: TBytes;
begin
  Result := False;
  Av1InitImage(Img, 16, 16, 8, False, 1, 1);
  FillChar(Opts, SizeOf(Opts), 0);
  Opts.Quality := 50;
  Opts.Speed := 8;
  try
    B := Av1EncodeStill(Img, Opts, Info);
    Result := Length(B) > 0;
  except
    on E: Exception do WriteLn('  native encoder not usable yet: ', E.Message);
  end;
end;

(* av1C and colr of a written file agree with the coded sequence headers *)
procedure CheckWrittenMeta(const FN: string);
var
  HF: THeifFile;
  I, K: Integer;
  A, P: TAv1StreamInfo;
  Img: TAv1Image;
  D: TBytes;
begin
  HF := THeifFile.Create;
  try
    HF.LoadFromBytes(ReadFileBytes(FN));
    for I := 0 to High(HF.Items) do
    begin
      K := HF.ItemProperty(I, FCC_av1C);
      Check(K >= 0, 'written item has av1C');
      if K < 0 then Continue;
      Check(AvifParseAv1C(HF.Properties[K].Payload, A), 'av1C parses');
      D := HF.ItemData(I);
      Check(Av1ParseSequenceHeader(D, 0, Length(D), P), 'seq header parses');
      Check((A.SeqProfile = P.SeqProfile) and (A.SeqLevelIdx = P.SeqLevelIdx) and (A.SeqTier = P.SeqTier) and
        (A.BitDepth = P.BitDepth) and (A.Mono = P.Mono) and (A.SubX = P.SubX) and (A.SubY = P.SubY) and
        (Length(A.SeqHeaderObu) > 0), 'av1C matches sequence header');
      K := HF.ItemProperty(I, FCC_colr);
      if K >= 0 then
      begin
        FillChar(Img, SizeOf(Img), 0);
        ParseSeqColor(D, Img);
        Check((Img.MatrixCoefficients = HF.Properties[K].MatrixCoefficients) and
          (Img.FullRange = HF.Properties[K].FullRange) and
          (Img.ColorPrimaries = HF.Properties[K].ColourPrimaries) and
          (Img.TransferCharacteristics = HF.Properties[K].TransferCharacteristics),
          Format('colr nclx matches sequence header (seq %d/%d/%d full=%d)', [Img.ColorPrimaries,
          Img.TransferCharacteristics, Img.MatrixCoefficients, Ord(Img.FullRange)]));
      end;
    end;
  finally
    HF.Free;
  end;
end;

procedure TestNativeSave(HaveDec: Boolean);
const
  Qs: array[0..3] of Integer = (100, 90, 60, 20);
var
  R, Ref, Mine: TRaster;
  Doc: TImgDocument;
  S: TMemoryStream;
  QI, M, Pass: Integer;
  Mean: Double;
  FN: string;
  Alpha, C444: Boolean;
  T0: TDateTime;
begin
  for Pass := 0 to 3 do
  begin
    Alpha := Odd(Pass);
    C444 := Pass >= 2;
    R := TestPhoto(67, 45, Alpha);
    Doc := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    Doc[0].Raster.Assign(R);
    try
      for QI := 0 to High(Qs) do
      begin
        S := TMemoryStream.Create;
        try
          try
            T0 := Now;
            SaveAvif(Doc, S, Qs[QI], 6, C444);
          except
            on E: Exception do
            begin
              Check(False, 'SaveAvif q' + IntToStr(Qs[QI]) + ': ' + E.Message);
              Continue;
            end;
          end;
          FN := WorkDir + 'save.avif';
          S.SaveToFile(FN);
          CheckWrittenMeta(FN);
          Ref := RefDecode(FN);
          try
            Check((Ref <> nil) or not HaveRef, 'libavif decodes our file q' + IntToStr(Qs[QI]));
            if Ref <> nil then
            begin
              Diff(R, Ref, True, M, Mean);
              WriteLn(Format('  SaveAvif q%-3d alpha=%d 444=%d -> %6d bytes, libavif decode vs source: max %3d mean %.3f',
                [Qs[QI], Ord(Alpha), Ord(C444), S.Size, M, Mean]));
              if Qs[QI] = 100 then Check(M = 0, 'lossless save exact');
              Mine := PillowDecode(FN, False);
              try
                if HavePython then
                begin
                  Check(Mine <> nil, 'Pillow opens our file');
                  if Mine <> nil then
                  begin
                    Diff(Mine, Ref, True, M, Mean);
                    Check(M <= 8, 'Pillow decode of our file ~ libavif: max ' + IntToStr(M));
                    if M > 3 then WriteLn('    Pillow (libyuv upsampling) vs libavif float: max ', M, ' mean ', Mean:0:3);
                  end;
                end;
              finally
                Mine.Free;
              end;
              if FindExe('avifdec') <> '' then
                Check(Run('/bin/sh', ['-c', 'avifdec "' + FN + '" "' + WorkDir + 'save.png" >/dev/null 2>&1']),
                  'avifdec (strict) accepts our file');
              if HaveDec then
              begin
                Mine := LoadBytesDoc(ReadFileBytes(FN));
                try
                  Diff(Mine, Ref, True, M, Mean);
                  Check(M <= 1, 'our decode of our file vs libavif');
                finally
                  Mine.Free;
                end;
              end;
            end;
          finally
            Ref.Free;
          end;
        finally
          S.Free;
        end;
      end;
    finally
      Doc.Free;
      R.Free;
    end;
  end;
end;

var
  HaveDec, HaveEnc: Boolean;
  T0: TDateTime;
  BigR: TRaster;
  Doc, Doc2: TImgDocument;
  MS: TMemoryStream;
begin
  Passed := 0;
  Failed := 0;
  Skipped := 0;
  WorkDir := GetEnvironmentVariable('AVIF_WORK');
  if WorkDir = '' then WorkDir := GetTempDir(False);
  WorkDir := IncludeTrailingPathDelimiter(WorkDir);
  ForceDirectories(WorkDir);
  CorpusDir := GetEnvironmentVariable('AVIF_CORPUS');
  if CorpusDir <> '' then CorpusDir := IncludeTrailingPathDelimiter(CorpusDir);
  RefExe := GetEnvironmentVariable('AVIF_REF');
  HaveRef := (RefExe <> '') and FileExists(RefExe);
  HaveDav1d := FindExe('dav1d') <> '';
  HavePython := (FindExe('python3') <> '') and
    Run(FindExe('python3'), ['-I', '-c', 'from PIL import Image, features; assert features.check("avif")']);
  WriteLn('TestAvif: dav1d=', HaveDav1d, ' avifref=', HaveRef, ' Pillow-AVIF=', HavePython);

  WriteLn('[1] in-process');
  TestColour;
  TestSpeed;
  TestContainerWriter;

  ListCorpus;
  if Corpus.Count = 0 then
  begin
    WriteLn('[2-6] skipped: no corpus (set AVIF_CORPUS)');
    Inc(Skipped);
  end
  else
  begin
    WriteLn('[2] container parse of ', Corpus.Count, ' corpus files');
    TestCorpusParse;
    if HaveDav1d then
    begin
      WriteLn('[3] load path with dav1d planes');
      RegisterHeifItemDecoder(FCC_av01, Dav1dDecode);
      TestCorpusLoad(False);
      WriteLn('[5] avis track');
      TestTrack;
      WriteLn('  dav1d invocations: ', DecodeCalls);
    end
    else
    begin
      WriteLn('[3,5] skipped: no dav1d');
      Inc(Skipped);
    end;
    WriteLn('[4] writer re-wrap');
    TestRewrap;
    WriteLn('[6] fuzz');
    TestFuzz(StrToIntDef(GetEnvironmentVariable('AVIF_FUZZ'), 400), False);
    RegisterHeifItemDecoder(FCC_av01, DecodeAv1Item);
  end;

  if GetEnvironmentVariable('AVIF_HEIC') <> '' then
  begin
    WriteLn('[HEIC] real HEVC files');
    TestHeic(IncludeTrailingPathDelimiter(GetEnvironmentVariable('AVIF_HEIC')));
  end;

  WriteLn('[7] native codec');
  HaveDec := NativeDecoderWorks;
  HaveEnc := NativeEncoderWorks;
  if HaveDec and (Corpus.Count > 0) then
    TestCorpusLoad(True)
  else
    Inc(Skipped);
  if HaveEnc then TestNativeSave(HaveDec) else Inc(Skipped);
  if HaveDec and HaveEnc then
  begin
    (* through the ImgFile registry *)
    BigR := TestPhoto(31, 29, True);
    Doc := TImgDocument.Create(31, 29, clTransparentPx);
    Doc[0].Raster.Assign(BigR);
    MS := TMemoryStream.Create;
    try
      Check(CanSaveExt('.avif') and CanLoadExt('.avif'), 'registry knows .avif');
      Check(not CanSaveExt('.heic'), 'no .heic save registered here');
      SaveImageToStream(Doc, MS, '.avif');
      MS.Position := 0;
      Check(DetectImageFormat(MS) = '.avif', 'registry detect');
      Doc2 := LoadImageFromStream(MS, '');
      Check((Doc2.Width = 31) and (Doc2.Height = 29), 'registry load');
      Doc2.Free;
    finally
      MS.Free;
      Doc.Free;
      BigR.Free;
    end;
  end;
  if HaveDec and (Corpus.Count > 0) then
    TestFuzz(StrToIntDef(GetEnvironmentVariable('AVIF_FUZZ_NATIVE'), 100), True);
  if HaveDec and (GetEnvironmentVariable('AVIF_BIG') <> '') then
  begin
    T0 := Now;
    BigR := LoadBytesDoc(ReadFileBytes(GetEnvironmentVariable('AVIF_BIG')));
    WriteLn(Format('  native load of %s: %dx%d in %d ms', [ExtractFileName(GetEnvironmentVariable('AVIF_BIG')),
      BigR.Width, BigR.Height, MilliSecondsBetween(Now, T0)]));
    BigR.Free;
  end;

  Corpus.Free;
  WriteLn(Format('TestAvif: %d passed, %d failed, %d sections skipped', [Passed, Failed, Skipped]));
  if Failed > 0 then Halt(1);
end.
