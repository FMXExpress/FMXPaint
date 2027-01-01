program TestHiBit;

(*
  FMXPaint - 16 bits per channel tests (console).
  Build:
    fpc -Mdelphi -O2 -Fu../src -Fi../src TestHiBit.dpr
  Exit code 1 when any check fails.

  Environment (all optional):
    HIBIT_WORK    scratch directory (default: <temp>/fxt_hibit)
    FMX_TESTS_DIR directory of TestHiBit_xcheck.py (default: next to the
                  executable, then ./tests)
    AVIF_CORPUS   the avifenc corpus used by TestAvif: its 10/12-bit files
                  are opened at 16 bits and compared with AVIF_REF16
    AVIF_REF16    a libavif decoder writing 16-bit RGBA PAM
                  (usage: avifref16 in.avif out.pam)

  1. Value conversions (all 65536 values), dithering.
  2. TRaster16 geometry against TRaster on widened data.
  3. Documents: bit depth change, SyncHi (8-bit edits lose precision only
     where they changed the proxy), merge down / flatten against a
     floating point reference, image geometry, the 8-bit proxy is always
     the rounding of the 16-bit data.
  4. Tone: levels / curves against a floating point reference, Adjust
     effects against the 8-bit effects, precision kept (distinct values).
  5. Undo restores the 16-bit data and the bit depth.
  6. Files: .fxp, PNG, TIFF, PSD and AVIF (10 / 12-bit) round trips; the
     8-bit entry points are unchanged; with python3 (numpy, imagecodecs,
     tifffile, psd-tools) our files are decoded by those libraries and their
     16-bit files by us; with avifdec our AVIF files are decoded by libavif.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgUndo, ImgTone, ImgFilters, ImgTransform,
  ImgHiBit, ImgPng, ImgTiff, ImgPsd, ImgAvif, ImgAv1Image,
  ImgLayers, ImgLayersHi, (* layers at 16 bits *)
  ImgLevelsPs; (* greyadj *)

var
  Passed, Failed, Skipped: Integer;
  WorkDir, Script, Py: string;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Msg);
  end;
end;

(* ---------------------------------------------------------------- helpers *)

function Gradient16(W, H: Integer; Alpha: Boolean; Seed: Integer): TRaster16;
var
  X, Y: Integer;
  P: PPixel16;
begin
  RandSeed := Seed;
  Result := TRaster16.Create(W, H);
  for Y := 0 to H - 1 do
  begin
    P := Result.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      P^.R := Int64(X) * 65535 div Max(1, W - 1);
      P^.G := Int64(Y) * 65535 div Max(1, H - 1);
      P^.B := (X * 977 + Y * 4099 + 12345) and $FFFF;
      if Alpha then P^.A := Random(65536) else P^.A := 65535;
      Inc(P);
    end;
  end;
end;

function Same16(A, B: TRaster16): Boolean;
var
  I: Integer;
begin
  Result := (A <> nil) and (B <> nil) and (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for I := 0 to A.Width * A.Height - 1 do
    if (A.Data[I].R <> B.Data[I].R) or (A.Data[I].G <> B.Data[I].G) or
      (A.Data[I].B <> B.Data[I].B) or (A.Data[I].A <> B.Data[I].A) then Exit(False);
end;

(* largest channel difference, alpha 0 pixels compare alpha only when IgnoreClear *)
function MaxDiff16(A, B: TRaster16; IgnoreClear: Boolean = False): Integer;
var
  I: Integer;
  P, Q: TPixel16;
begin
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(MaxInt);
  Result := 0;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    Result := Max(Result, Abs(P.A - Q.A));
    if IgnoreClear and (P.A = 0) and (Q.A = 0) then Continue;
    Result := Max(Result, Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Abs(P.B - Q.B))));
  end;
end;

function MaxDiff8(A, B: TRaster): Integer;
var
  I: Integer;
  P, Q: TPixel;
begin
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(MaxInt);
  Result := 0;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    Result := Max(Result, Max(Max(Abs(P.R - Q.R), Abs(P.G - Q.G)), Max(Abs(P.B - Q.B), Abs(P.A - Q.A))));
  end;
end;

(* every object's 8-bit raster is the rounding of its 16-bit data *)
function ProxyOK(Doc: TImgDocument): Boolean;
var
  I, J: Integer;
  H: TRaster16;
  P: TPixel;
  Q: TPixel16;
begin
  Result := True;
  for I := 0 to Doc.Count - 1 do
  begin
    H := ObjHi(Doc[I]);
    if H = nil then Exit(False);
    if (H.Width <> Doc[I].Raster.Width) or (H.Height <> Doc[I].Raster.Height) then Exit(False);
    for J := 0 to H.Width * H.Height - 1 do
    begin
      P := Doc[I].Raster.Data[J];
      Q := H.Data[J];
      if (P.R <> To8(Q.R)) or (P.G <> To8(Q.G)) or (P.B <> To8(Q.B)) or (P.A <> To8(Q.A)) then Exit(False);
    end;
  end;
end;

function Doc16Of(Hi: TRaster16): TImgDocument;
begin
  Result := HiNewDocument(Hi.Clone);
end;

procedure WriteRaw16(const FileName: string; R: TRaster16);
var
  F: TFileStream;
  Hdr: array[0..3] of AnsiChar;
  W, I: Integer;
  Buf: array of Word;
begin
  F := TFileStream.Create(FileName, fmCreate);
  try
    Hdr[0] := 'R'; Hdr[1] := '1'; Hdr[2] := '6'; Hdr[3] := ' ';
    F.WriteBuffer(Hdr, 4);
    W := R.Width;
    F.WriteBuffer(W, 4);
    W := R.Height;
    F.WriteBuffer(W, 4);
    SetLength(Buf, R.Width * R.Height * 4);
    for I := 0 to R.Width * R.Height - 1 do
    begin
      Buf[I * 4] := R.Data[I].R;
      Buf[I * 4 + 1] := R.Data[I].G;
      Buf[I * 4 + 2] := R.Data[I].B;
      Buf[I * 4 + 3] := R.Data[I].A;
    end;
    if Length(Buf) > 0 then F.WriteBuffer(Buf[0], Length(Buf) * 2);
  finally
    F.Free;
  end;
end;

function ReadRaw16(const FileName: string): TRaster16;
var
  F: TFileStream;
  Hdr: array[0..3] of AnsiChar;
  W, H, I: Integer;
  Buf: array of Word;
begin
  F := TFileStream.Create(FileName, fmOpenRead);
  try
    F.ReadBuffer(Hdr, 4);
    F.ReadBuffer(W, 4);
    F.ReadBuffer(H, 4);
    Result := TRaster16.Create(W, H);
    SetLength(Buf, W * H * 4);
    if Length(Buf) > 0 then F.ReadBuffer(Buf[0], Length(Buf) * 2);
    for I := 0 to W * H - 1 do
      Result.Data[I] := MakePixel16(Buf[I * 4], Buf[I * 4 + 1], Buf[I * 4 + 2], Buf[I * 4 + 3]);
  finally
    F.Free;
  end;
end;

procedure SaveStreamFile(S: TMemoryStream; const FileName: string);
begin
  S.SaveToFile(FileName);
end;

function FindScript: string;
var
  C: array[0..2] of string;
  I: Integer;
begin
  C[0] := ExtractFilePath(ParamStr(0)) + 'TestHiBit_xcheck.py';
  C[1] := GetEnvironmentVariable('FMX_TESTS_DIR') + '/TestHiBit_xcheck.py';
  C[2] := GetCurrentDir + '/tests/TestHiBit_xcheck.py';
  for I := 0 to High(C) do
    if FileExists(C[I]) then Exit(C[I]);
  Result := '';
end;

function FindExe(const Name: string): string;
var
  Paths: TStringList;
  I: Integer;
begin
  Result := '';
  Paths := TStringList.Create;
  try
    Paths.Delimiter := ':';
    Paths.StrictDelimiter := True;
    Paths.DelimitedText := GetEnvironmentVariable('PATH');
    for I := 0 to Paths.Count - 1 do
      if FileExists(IncludeTrailingPathDelimiter(Paths[I]) + Name) then
        Exit(IncludeTrailingPathDelimiter(Paths[I]) + Name);
  finally
    Paths.Free;
  end;
end;

function HaveXCheck: Boolean;
begin
  Result := (Script <> '') and (Py <> '');
end;

(* python cmp: 0 = the file decodes (by the reference library) to Raw *)
function XCmp(const Mode, FileName: string; R: TRaster16; Tol: Integer): Boolean;
var
  RawName: string;
begin
  RawName := FileName + '.ours.r16';
  WriteRaw16(RawName, R);
  Result := ExecuteProcess(Py, [Script, Mode, FileName, RawName, IntToStr(Tol)]) = 0;
end;

(* ---------------------------------------------------------- 1. values *)

procedure TestValues;
var
  V, Bad, BadRound, Sum8, I: Integer;
  R16: TRaster16;
  R8, D8: TRaster;
  Mean16, MeanD: Double;
  Dith: THiDither;
begin
  WriteLn('-- values');
  Bad := 0;
  BadRound := 0;
  for V := 0 to 65535 do
  begin
    if To8(V) <> Round(V * 255 / 65535) then Inc(Bad);
    if Abs(To8(V) * 257 - V) > 128 then Inc(BadRound);
  end;
  Check(Bad = 0, Format('To8 = round(v * 255 / 65535) for every value (%d differ)', [Bad]));
  Check(BadRound = 0, 'To8 is the nearest 8-bit level');
  Bad := 0;
  for V := 0 to 255 do
    if (To16(V) <> V * 257) or (To8(To16(V)) <> V) then Inc(Bad);
  Check(Bad = 0, '8 -> 16 -> 8 is exact');
  (* dithering: ordered / diffusion stay within one level of the rounding
     and keep the mean of a smooth ramp *)
  R16 := TRaster16.Create(256, 64);
  R8 := TRaster.Create(0, 0);
  D8 := TRaster.Create(0, 0);
  try
    for I := 0 to R16.Width * R16.Height - 1 do
      R16.Data[I] := MakePixel16((I mod 256) * 64 + 3000, 20000 + (I div 256) * 7, 40000, 65535);
    Raster16ToRaster(R16, R8, hdNone);
    Bad := 0;
    for I := 0 to R16.Width * R16.Height - 1 do
      if (R8.Data[I].R <> To8(R16.Data[I].R)) or (R8.Data[I].G <> To8(R16.Data[I].G)) or
        (R8.Data[I].A <> 255) then Inc(Bad);
    Check(Bad = 0, 'Raster16ToRaster without dithering rounds');
    for Dith := hdOrdered to hdDiffusion do
    begin
      Raster16ToRaster(R16, D8, Dith);
      Check(MaxDiff8(R8, D8) <= 1, Format('dither %d within one level of the rounding', [Ord(Dith)]));
      Mean16 := 0;
      MeanD := 0;
      Sum8 := 0;
      for I := 0 to R16.Width * R16.Height - 1 do
      begin
        Mean16 := Mean16 + R16.Data[I].G / 257;
        MeanD := MeanD + D8.Data[I].G;
        if D8.Data[I].G <> R8.Data[I].G then Inc(Sum8);
      end;
      Mean16 := Mean16 / (R16.Width * R16.Height);
      MeanD := MeanD / (R16.Width * R16.Height);
      Check(Abs(Mean16 - MeanD) < 0.05, Format('dither %d keeps the mean (%.4f vs %.4f)', [Ord(Dith), Mean16, MeanD]));
      Check(Sum8 > 0, Format('dither %d changes some pixels', [Ord(Dith)]));
    end;
  finally
    R16.Free;
    R8.Free;
    D8.Free;
  end;
end;

(* ------------------------------------------------------- 2. geometry *)

procedure TestGeometry;
var
  R8, C8, P8: TRaster;
  H, HC: TRaster16;
  Op: Integer;
  Name: string;
begin
  WriteLn('-- geometry');
  R8 := TRaster.Create(23, 17);
  H := TRaster16.Create(0, 0);
  C8 := TRaster.Create(0, 0);
  P8 := TRaster.Create(0, 0);
  try
    RandSeed := 7;
    for Op := 0 to R8.Width * R8.Height - 1 do
      R8.Data[Op] := MakePixel(Random(256), Random(256), Random(256), Random(256));
    for Op := 0 to 7 do
    begin
      RasterToRaster16(R8, H);
      C8.Assign(R8);
      case Op of
        0: begin Name := 'flip h'; C8.FlipHorizontal; H.FlipHorizontal; end;
        1: begin Name := 'flip v'; C8.FlipVertical; H.FlipVertical; end;
        2: begin Name := 'rotate cw'; C8.Rotate90CW; H.Rotate90CW; end;
        3: begin Name := 'rotate ccw'; C8.Rotate90CCW; H.Rotate90CCW; end;
        4: begin Name := 'rotate 180'; C8.Rotate180; H.Rotate180; end;
        5: begin Name := 'crop'; C8.Crop(IntRect(3, 2, 19, 15)); H.Crop(IntRect(3, 2, 19, 15)); end;
        6:
          begin
            Name := 'resize canvas';
            C8.ResizeCanvas(30, 20, 4, -2, MakePixel(10, 20, 30, 40));
            H.ResizeCanvas(30, 20, 4, -2, Px8To16(MakePixel(10, 20, 30, 40)));
          end;
      else
        begin
          Name := 'resample';
          C8.Resample(41, 9);
          H.Resample(41, 9);
        end;
      end;
      Raster16ToRaster(H, P8);
      if Op < 7 then
        Check(MaxDiff8(C8, P8) = 0, 'TRaster16 ' + Name + ' = TRaster ' + Name)
      else
        Check(MaxDiff8(C8, P8) <= 1, Format('TRaster16 resample within 1 of TRaster (%d)', [MaxDiff8(C8, P8)]));
    end;
    (* resample keeps 16-bit precision *)
    HC := Gradient16(300, 3, False, 1);
    try
      HC.Resample(1000, 3);
      Check(CountValues16(HC, 2) > 900, Format('upsampled ramp keeps 16-bit levels (%d)', [CountValues16(HC, 2)]));
    finally
      HC.Free;
    end;
  finally
    R8.Free;
    H.Free;
    C8.Free;
    P8.Free;
  end;
end;

(* ------------------------------------------------------ 3. documents *)

procedure RefOver(var D: TPixel16; const S: TPixel16; Opacity: Integer);
var
  As_, Ad, Ao: Double;
begin
  As_ := S.A / 65535 * Opacity / 255;
  Ad := D.A / 65535;
  Ao := As_ + Ad * (1 - As_);
  if Ao <= 0 then
  begin
    D := MakePixel16(0, 0, 0, 0);
    Exit;
  end;
  D.R := Round((S.R * As_ + D.R * Ad * (1 - As_)) / Ao);
  D.G := Round((S.G * As_ + D.G * Ad * (1 - As_)) / Ao);
  D.B := Round((S.B * As_ + D.B * Ad * (1 - As_)) / Ao);
  D.A := Round(Ao * 65535);
end;

function RotT(Angle, PX, PY: Single): TObjTransform;
begin
  Result := IdentityTransform(PX, PY);
  Result.Angle := Angle;
end;

function FlipT(PX, PY: Single): TObjTransform;
begin
  Result := IdentityTransform(PX, PY);
  Result.ScaleX := -1;
end;

procedure TestDocuments;
var
  Doc, D2: TImgDocument;
  G, G2, Ref, H: TRaster16;
  O: TImgObject;
  X, Y, I, Bad: Integer;
  P: TPixel16;
  Keep: TPixel16;
begin
  WriteLn('-- documents');
  (* depth change *)
  Doc := TImgDocument.Create(19, 11, MakePixel(200, 100, 50, 255));
  try
    Doc[0].Raster.Data[5] := MakePixel(1, 2, 3, 4);
    HiSetDocumentDepth(Doc, 16);
    Check(Doc.BitDepth = 16, '8 -> 16: BitDepth');
    Check((ObjHi(Doc[0]) <> nil) and (ObjHi(Doc[0]).Data[5].R = 257) and (ObjHi(Doc[0]).Data[5].A = 4 * 257) and
      (ObjHi(Doc[0]).Data[0].R = 200 * 257), '8 -> 16 widens exactly');
    Check(ProxyOK(Doc), '8 -> 16: proxy');
    HiSetDocumentDepth(Doc, 8);
    Check((Doc.BitDepth = 8) and (Doc[0].Hi = nil), '16 -> 8 drops the 16-bit data');
    Check(Doc[0].Raster.Data[0].R = 200, '16 -> 8 keeps the pixels');
  finally
    Doc.Free;
  end;

  (* SyncHi: an 8-bit edit loses precision only where it changed the proxy *)
  G := Gradient16(64, 32, True, 3);
  Doc := Doc16Of(G);
  try
    Check(Doc.IsHiBit and ProxyOK(Doc), 'new 16-bit document');
    Doc.HiPrecisionLost := 0;
    Keep := ObjHi(Doc[0])[10, 10];
    Doc[0].Raster.PixelPtr(10, 10)^.R := (Doc[0].Raster[10, 10].R + 50) mod 256;
    Doc[0].Raster.PixelPtr(20, 5)^ := Doc[0].Raster[20, 5]; (* no change *)
    Doc.SyncHi;
    P := ObjHi(Doc[0])[10, 10];
    Check(P.R = To16(Doc[0].Raster[10, 10].R), 'SyncHi rebuilds the changed sample');
    Check((P.G = Keep.G) and (P.B = Keep.B) and (P.A = Keep.A), 'SyncHi keeps the other channels of the pixel');
    Bad := 0;
    for I := 0 to G.Width * G.Height - 1 do
      if I <> 10 * 64 + 10 then
        if (ObjHi(Doc[0]).Data[I].R <> G.Data[I].R) or (ObjHi(Doc[0]).Data[I].B <> G.Data[I].B) then Inc(Bad);
    Check(Bad = 0, 'SyncHi keeps every pixel the 8-bit tool left alone');
    Check(Doc.HiPrecisionLost = 1, Format('HiPrecisionLost counts one pixel (%d)', [Doc.HiPrecisionLost]));
    Check(ProxyOK(Doc), 'SyncHi: proxy');
    (* a new 8-bit object (paste, text...) gets 16-bit data silently *)
    O := Doc.AddObject('new');
    O.Raster.Data[0] := MakePixel(9, 8, 7, 6);
    Doc.HiPrecisionLost := 0;
    Doc.SyncHi;
    Check((ObjHi(O) <> nil) and (ObjHi(O).Data[0].R = 9 * 257) and (Doc.HiPrecisionLost = 0),
      'SyncHi widens a new object without counting it');
    (* duplicate keeps the data *)
    Doc.ActiveIndex := 0;
    O := Doc.DuplicateObject(0);
    Check(Same16(ObjHi(O), ObjHi(Doc[0])), 'duplicate copies the 16-bit data');
  finally
    Doc.Free;
  end;

  (* merge down / flatten against a floating point reference *)
  G := Gradient16(40, 30, True, 4);
  G2 := Gradient16(25, 20, True, 5);
  G2.FlipHorizontal;
  Doc := Doc16Of(G);
  Ref := G.Clone;
  try
    O := TImgObject.Create('upper', G2.Width, G2.Height);
    O.Hi := G2.Clone;
    HiUpdateProxy(O);
    O.Left := 7;
    O.Top := 4;
    O.Opacity := 180;
    Doc.ActiveIndex := 0;
    Doc.AddObject(O);
    for Y := 0 to G2.Height - 1 do
      for X := 0 to G2.Width - 1 do
      begin
        P := Ref[X + 7, Y + 4];
        RefOver(P, G2[X, Y], 180);
        Ref[X + 7, Y + 4] := P;
      end;
    D2 := Doc.Clone;
    try
      D2.Flatten;
      Check((D2.Count = 1) and (D2.BitDepth = 16), 'flatten keeps 16 bits');
      Check(MaxDiff16(ObjHi(D2[0]), Ref, True) <= 2,
        Format('flatten = float reference (max %d / 65535)', [MaxDiff16(ObjHi(D2[0]), Ref, True)]));
      Check(ProxyOK(D2), 'flatten: proxy');
    finally
      D2.Free;
    end;
    Doc.MergeDown(1);
    Check(Doc.Count = 1, 'merge down');
    H := ObjHi(Doc[0]);
    Check((H <> nil) and (MaxDiff16(H, Ref, True) <= 2),
      Format('merge down = float reference (max %d / 65535)', [MaxDiff16(H, Ref, True)]));
    Check(ProxyOK(Doc), 'merge down: proxy');
  finally
    Doc.Free;
    Ref.Free;
    G.Free;
    G2.Free;
  end;

  (* image geometry *)
  G := Gradient16(33, 21, True, 6);
  Doc := Doc16Of(G);
  try
    Doc.RotateImage90CW;
    Ref := G.Clone;
    Ref.Rotate90CW;
    Check(Same16(ObjHi(Doc[0]), Ref), 'rotate image keeps 16 bits');
    Doc.FlipImageHorizontal;
    Ref.FlipHorizontal;
    Doc.FlipImageVertical;
    Ref.FlipVertical;
    Doc.RotateImage180;
    Ref.Rotate180;
    Check(Same16(ObjHi(Doc[0]), Ref), 'flip / rotate 180 keep 16 bits');
    Doc.CropTo(IntRect(2, 3, 18, 30));
    Ref.Crop(IntRect(2, 3, 18, 30));
    Check(Same16(ObjHi(Doc[0]), Ref), 'crop keeps 16 bits');
    Doc.ResizeCanvas(30, 40, 5, 2);
    Ref.ResizeCanvas(30, 40, 5, 2, MakePixel16(65535, 65535, 65535, 65535));
    Check(Same16(ObjHi(Doc[0]), Ref), 'resize canvas keeps 16 bits');
    Ref.Resample(50, 70);
    Doc.ResizeImage(50, 70);
    Check(Same16(ObjHi(Doc[0]), Ref), 'resize image = TRaster16.Resample');
    Check(ProxyOK(Doc), 'geometry: proxy');
  finally
    Doc.Free;
    G.Free;
    Ref.Free;
  end;

  (* exact object transforms keep 16 bits *)
  G := Gradient16(20, 14, True, 9);
  Doc := Doc16Of(G);
  try
    O := Doc[0];
    HiTransformObject(Doc, O, IdentityTransform(10, 7), rqBicubic);
    Check(Same16(ObjHi(O), G), 'identity object transform keeps 16 bits');
    Ref := G.Clone;
    Ref.Rotate90CW;
    HiTransformObject(Doc, O, RotT(90, 10, 7), rqBicubic);
    Check(Same16(ObjHi(O), Ref), 'object rotate 90 keeps 16 bits');
    Check(ProxyOK(Doc), 'object rotate: proxy');
    Ref.FlipHorizontal;
    HiTransformObject(Doc, O, FlipT(O.Left + O.Raster.Width / 2, O.Top + O.Raster.Height / 2), rqBicubic);
    Check(Same16(ObjHi(O), Ref), 'object flip keeps 16 bits');
    Ref.Free;
    (* a free rotation goes through the 8-bit path; SyncHi rebuilds *)
    HiTransformObject(Doc, O, RotT(30, 10, 7), rqBicubic);
    Doc.SyncHi;
    Check(ProxyOK(Doc), 'object free rotation: proxy after SyncHi');
  finally
    Doc.Free;
    G.Free;
  end;
end;

(* ----------------------------------------------------------- 4. tone *)

function RefLevels(V: Double; B, W: Integer; G: Double; OB, OW: Integer): Double;
var
  T: Double;
begin
  T := (V / 257 - B) / (W - B);
  if T < 0 then T := 0;
  if T > 1 then T := 1;
  (* greyadj: Photoshop's midtone curve (ImgLevelsPs: a straight toe for G > 1) *)
  if (T > 0) and (T < 1) and (G <> 1) then T := PsLevelsGamma(T, G);
  Result := (OB + T * (OW - OB)) * 257;
  if Result < 0 then Result := 0;
  if Result > 65535 then Result := 65535;
end;

function DefLevels: TLevelsParams;
begin
  LevelsReset(Result);
end;

(* layers at 16 bits: a Pass Through group with opacity holding a layer
   with a layer mask, composited by the 16-bit compositor, against the
   same mixing done by hand; the result keeps its 16-bit values; Flatten
   gives the same *)
procedure TestStructured16;
var
  D: TImgDocument;
  Bg, L, Ref, H: TRaster16;
  O: TImgObject;
  X, Y, E, Fine, Cov, M: Integer;
  P: TPixel16;
begin
  Bg := Gradient16(32, 24, False, 11);
  L := Gradient16(20, 16, True, 12);
  D := Doc16Of(Bg);
  Ref := nil;
  H := nil;
  try
    O := TImgObject.Create('L', 20, 16);
    O.Left := 6;
    O.Top := 4;
    D.AddObject(O);
    HiSetDocumentDepth(D, 16);
    (ObjHi(O) as TRaster16).Assign(L);
    Raster16ToRaster(L, O.Raster);
    AddLayerMask(D, 1, miRevealAll);
    for Y := 0 to O.LayerMask.Raster.Height - 1 do
      for X := 0 to O.LayerMask.Raster.Width - 1 do
        O.LayerMask.Raster[X, Y] := MakePixel((X * 37 + Y * 11) and 255, (X * 37 + Y * 11) and 255, (X * 37 + Y * 11) and 255);
    Check(GroupRange(D, 1, 1, 'G'), '16-bit: group a masked layer');
    D[2].BlendMode := bmPassThrough;
    D[2].Opacity := 200;
    H := TRaster16.Create(0, 0);
    HiComposite(D, H);
    Ref := Bg.Clone;
    for Y := 0 to 15 do
      for X := 0 to 19 do
      begin
        M := O.LayerMask.ValueAt(X + 6, Y + 4);
        Cov := (200 * M * 65535 + 32512) div 65025;
        P := L.PixelPtr(X, Y)^;
        BlendPixel16(Ref.PixelPtr(X + 6, Y + 4)^, P, bmNormal, Cov);
      end;
    E := 0;
    Fine := 0;
    for Y := 0 to 23 do
      for X := 0 to 31 do
      begin
        P := H.PixelPtr(X, Y)^;
        E := Max(E, Abs(P.R - Ref.PixelPtr(X, Y)^.R));
        E := Max(E, Abs(P.G - Ref.PixelPtr(X, Y)^.G));
        E := Max(E, Abs(P.B - Ref.PixelPtr(X, Y)^.B));
        if To16(To8(P.R)) <> P.R then Inc(Fine);
      end;
    Check(E <= 4, Format('16-bit: Pass Through group, opacity and layer mask mixed at 16 bits (max %d of 65535)', [E]));
    Check(Fine > 32 * 24 div 2, Format('16-bit: the layered composite keeps 16-bit values (%d of %d pixels)', [Fine, 32 * 24]));
    D.Flatten;
    D.SyncHi;
    Check((D.Count = 1) and (ObjHi(D[0]) <> nil) and (MaxDiff16(ObjHi(D[0]) as TRaster16, H) = 0),
      Format('16-bit: Flatten keeps the 16-bit layered composite (max %d)', [MaxDiff16(ObjHi(D[0]) as TRaster16, H)]));
  finally
    D.Free;
    Bg.Free;
    L.Free;
    Ref.Free;
    H.Free;
  end;
end;

procedure TestTone;
var
  P: TLevelsParams;
  S: TLevelsSet;
  Ch: TToneChannel;
  L: THiLut;
  LL: THiLuts;
  L8: TToneLut;
  T8: TToneLuts;
  V, Bad, MaxD, Distinct, I, Fi, D, Over: Integer;
  Pts: TCurvePoints;
  CS: TCurveSet;
  Seen: array of Boolean;
  G, Src16, R16: TRaster16;
  R8, Out8, P8: TRaster;
  Doc: TImgDocument;
  Info: TFilterInfo;
  Params: TFilterParamArray;
begin
  WriteLn('-- tone');
  P.InBlack := 20;
  P.InWhite := 230;
  P.Gamma := 1.4;
  P.OutBlack := 10;
  P.OutWhite := 250;
  HiLevelsLut(P, L);
  MaxD := 0;
  SetLength(Seen, 65536);
  Distinct := 0;
  for V := 0 to 65535 do
  begin
    MaxD := Max(MaxD, Round(Abs(L[V] - RefLevels(V, 20, 230, 1.4, 10, 250)) * 100));
    if not Seen[L[V]] then
    begin
      Seen[L[V]] := True;
      Inc(Distinct);
    end;
  end;
  Check(MaxD <= 50, Format('16-bit levels = float reference (max %.2f / 65535)', [MaxD / 100]));
  Check(Distinct > 40000, Format('16-bit levels keeps %d distinct levels', [Distinct]));
  BuildLevelsLut(P, L8);
  Bad := 0;
  for V := 0 to 255 do
    if Abs(To8(L[V * 257]) - L8[V]) > 1 then Inc(Bad);
  Check(Bad = 0, '16-bit levels agrees with the 8-bit levels');
  (* a set: master composed with the channel *)
  for Ch := Low(TToneChannel) to High(TToneChannel) do
    S[Ch] := DefLevels;
  S[tcMaster] := P;
  S[tcRed].Gamma := 0.8;
  HiLevelsSetToLuts(S, LL);
  MaxD := 0;
  for V := 0 to 65535 do
    MaxD := Max(MaxD, Round(Abs(LL.R[V] - RefLevels(RefLevels(V, 0, 255, 0.8, 0, 255),
      20, 230, 1.4, 10, 250)) * 100));
  Check(MaxD <= 50, Format('16-bit levels set (master after red) = float reference (max %.2f)', [MaxD / 100]));
  (* curves *)
  SetLength(Pts, 4);
  Pts[0].X := 0; Pts[0].Y := 0;
  Pts[1].X := 64; Pts[1].Y := 90;
  Pts[2].X := 192; Pts[2].Y := 170;
  Pts[3].X := 255; Pts[3].Y := 255;
  HiCurveLut(Pts, L);
  MaxD := 0;
  FillChar(Seen[0], Length(Seen), 0);
  Distinct := 0;
  for V := 0 to 65535 do
  begin
    MaxD := Max(MaxD, Round(Abs(L[V] - EnsureRange(EvalCurve(CurveNormalize(Pts), V / 257) * 257, 0, 65535)) * 100));
    if not Seen[L[V]] then
    begin
      Seen[L[V]] := True;
      Inc(Distinct);
    end;
  end;
  Check(MaxD <= 50, Format('16-bit curve = float reference (max %.2f / 65535)', [MaxD / 100]));
  Check(Distinct > 40000, Format('16-bit curve keeps %d distinct levels', [Distinct]));
  for Ch := Low(TToneChannel) to High(TToneChannel) do
    CS.Points[Ch] := nil;
  CS.Points[tcMaster] := Pts;
  HiCurveSetToLuts(CS, LL);
  CurveSetToLuts(CS, T8);
  Bad := 0;
  for V := 0 to 255 do
    if (Abs(To8(LL.G[V * 257]) - T8.G[V]) > 1) or (LL.A[V * 257] <> V * 257) then Inc(Bad);
  Check(Bad = 0, '16-bit curve set agrees with the 8-bit curve set');
  (* on a document *)
  G := Gradient16(97, 13, True, 11);
  Doc := Doc16Of(G);
  try
    HiLevelsSetToLuts(S, LL);
    HiApplyLutsToObject(Doc, Doc[0], LL);
    Bad := 0;
    for I := 0 to G.Width * G.Height - 1 do
      if (ObjHi(Doc[0]).Data[I].R <> LL.R[G.Data[I].R]) or (ObjHi(Doc[0]).Data[I].B <> LL.B[G.Data[I].B]) or
        (ObjHi(Doc[0]).Data[I].A <> G.Data[I].A) then Inc(Bad);
    Check(Bad = 0, 'levels on a 16-bit object');
    Check(ProxyOK(Doc), 'levels: proxy');
    HiDocToGrayscale(Doc);
    Check(ProxyOK(Doc) and (ObjHi(Doc[0]).Data[50].R = ObjHi(Doc[0]).Data[50].G), 'grayscale in 16 bits');
    Check(CountValues16(ObjHi(Doc[0]), 1) > 256, 'grayscale keeps more than 256 levels');
    HiDocToSepia(Doc);
    Check(ProxyOK(Doc), 'sepia: proxy');
    HiFillObject(Doc, Doc[0], MakePixel(10, 20, 30, 255));
    Check((ObjHi(Doc[0]).Data[0].R = 10 * 257) and (ObjHi(Doc[0]).Data[0].B = 30 * 257) and ProxyOK(Doc),
      'fill in 16 bits');
  finally
    Doc.Free;
    G.Free;
  end;
  (* Adjust effects: 16-bit result rounded = the 8-bit effect (within a
     level), and a 16-bit ramp keeps its precision *)
  R8 := TRaster.Create(61, 29);
  Out8 := TRaster.Create(0, 0);
  P8 := TRaster.Create(0, 0);
  Src16 := TRaster16.Create(0, 0);
  try
    RandSeed := 21;
    for I := 0 to R8.Width * R8.Height - 1 do
      R8.Data[I] := MakePixel(Random(256), Random(256), Random(256), 128 + Random(128));
    for Fi := 0 to FilterCount - 1 do
    begin
      if not HiFilterSupported(Fi) then Continue;
      if FilterInfo(Fi).Category <> 'Adjust' then Continue; (* hifx: the other effects: TestHiFx *)
      Info := FilterInfo(Fi);
      Params := FilterDefaults(Fi);
      Out8.Assign(R8);
      ApplyFilter(Fi, Out8, nil, 0, 0, Params, MakePixel(200, 120, 40, 255));
      RasterToRaster16(R8, Src16);
      Check(HiApplyFilterRaster(Fi, Src16, nil, 0, 0, Params, MakePixel(200, 120, 40, 255)), Info.Name + ': runs');
      Raster16ToRaster(Src16, P8);
      MaxD := 0;
      Over := 0;
      for I := 0 to R8.Width * R8.Height - 1 do
      begin
        D := Max(Max(Abs(P8.Data[I].R - Out8.Data[I].R), Abs(P8.Data[I].G - Out8.Data[I].G)),
          Max(Abs(P8.Data[I].B - Out8.Data[I].B), Abs(P8.Data[I].A - Out8.Data[I].A)));
        MaxD := Max(MaxD, D);
        if D > 2 then Inc(Over);
      end;
      if (Info.Name = 'Threshold') or (Info.Name = 'Posterize') then
        Check(Over * 100 <= R8.Width * R8.Height, Format('%s: 16-bit = 8-bit effect (%d pixels on a step edge)',
          [Info.Name, Over]))
      else
        Check(MaxD <= 2, Format('%s: 16-bit = 8-bit effect within %d levels', [Info.Name, MaxD]));
      if (Info.Name <> 'Threshold') and (Info.Name <> 'Posterize') then
      begin
        R16 := Gradient16(4096, 2, False, 1);
        try
          HiApplyFilterRaster(Fi, R16, nil, 0, 0, Params, MakePixel(200, 120, 40, 255));
          Distinct := Max(CountValues16(R16, 0), Max(CountValues16(R16, 1), CountValues16(R16, 2)));
          Check(Distinct > 1000, Format('%s: keeps 16-bit precision (%d levels)', [Info.Name, Distinct]));
        finally
          R16.Free;
        end;
      end;
    end;
  finally
    R8.Free;
    Out8.Free;
    P8.Free;
    Src16.Free;
  end;
end;

(* ----------------------------------------------------------- 5. undo *)

procedure TestUndo;
var
  Doc: TImgDocument;
  U: TUndoStack;
  G, After: TRaster16;
  LL: THiLuts;
  S: TLevelsSet;
  Ch: TToneChannel;
begin
  WriteLn('-- undo');
  G := Gradient16(50, 40, True, 31);
  Doc := Doc16Of(G);
  U := TUndoStack.Create(Doc);
  try
    for Ch := Low(TToneChannel) to High(TToneChannel) do
      S[Ch] := DefLevels;
    S[tcMaster].Gamma := 1.7;
    HiLevelsSetToLuts(S, LL);
    U.Push('Levels');
    HiApplyLutsToObject(Doc, Doc[0], LL);
    Doc.Changed;
    After := ObjHi(Doc[0]).Clone;
    Check(not Same16(After, G), 'levels changed the 16-bit data');
    U.Undo;
    Check(Same16(ObjHi(Doc[0]), G), 'undo restores the 16-bit data');
    Check(ProxyOK(Doc), 'undo: proxy');
    U.Redo;
    Check(Same16(ObjHi(Doc[0]), After), 'redo restores the 16-bit result');
    (* bit depth *)
    U.Push('Bit Depth');
    HiSetDocumentDepth(Doc, 8);
    Doc.Changed;
    Check((Doc.BitDepth = 8) and (Doc[0].Hi = nil), '16 -> 8');
    U.Undo;
    Check((Doc.BitDepth = 16) and Same16(ObjHi(Doc[0]), After), 'undo of 16 -> 8 brings the 16-bit data back');
    U.Redo;
    Check((Doc.BitDepth = 8) and (Doc[0].Hi = nil), 'redo of 16 -> 8');
    U.Undo;
    (* geometry through undo *)
    U.Push('Rotate');
    Doc.RotateImage90CW;
    U.Undo;
    Check(Same16(ObjHi(Doc[0]), After), 'undo of a rotation');
    (* an 8-bit tool, then undo: the original 16-bit data comes back *)
    U.Push('Paint');
    Doc[0].Raster.Data[0] := MakePixel(1, 2, 3, 4);
    Doc.SyncHi;
    U.Undo;
    Check(Same16(ObjHi(Doc[0]), After), 'undo of an 8-bit edit restores full precision');
  finally
    U.Free;
    Doc.Free;
    G.Free;
    After.Free;
  end;
end;

(* ---------------------------------------------------------- 6. files *)

function RoundTrip(Doc: TImgDocument; const Ext: string; const KeepAs: string = ''): TImgDocument;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SaveImageToStream(Doc, M, Ext);
    if KeepAs <> '' then SaveStreamFile(M, KeepAs);
    M.Position := 0;
    Result := LoadImageFromStream(M, Ext);
  finally
    M.Free;
  end;
end;

function Quantize(R: TRaster16; Bits: Integer): TRaster16;
var
  I, MaxC: Integer;
  P: TPixel16;

  function Q(V: Integer): Word;
  begin
    Q := Round(Round(V * MaxC / 65535) * 65535 / MaxC);
  end;

begin
  MaxC := (1 shl Bits) - 1;
  Result := R.Clone;
  for I := 0 to R.Width * R.Height - 1 do
  begin
    P := R.Data[I];
    Result.Data[I] := MakePixel16(Q(P.R), Q(P.G), Q(P.B), Q(P.A));
  end;
end;

procedure TestNative;
var
  Doc, D2: TImgDocument;
  G, G2: TRaster16;
  O: TImgObject;
  M: TMemoryStream;
  S: AnsiString;
begin
  WriteLn('-- .fxp');
  G := Gradient16(45, 33, True, 41);
  G2 := Gradient16(20, 10, True, 42);
  Doc := Doc16Of(G);
  try
    O := TImgObject.Create('two', 20, 10);
    O.Hi := G2.Clone;
    HiUpdateProxy(O);
    O.Left := -3;
    O.Top := 5;
    Doc.AddObject(O);
    M := TMemoryStream.Create;
    try
      SaveNativeToStream(Doc, M);
      M.Position := 0;
      D2 := LoadNativeFromStream(M);
      try
        Check(D2.BitDepth = 16, '.fxp keeps the bit depth');
        Check((D2.Count = 2) and Same16(ObjHi(D2[0]), G) and Same16(ObjHi(D2[1]), G2), '.fxp keeps the 16-bit data');
        Check(ProxyOK(D2), '.fxp: proxy');
      finally
        D2.Free;
      end;
      (* an 8-bit document has no 16-bit chunks *)
      HiSetDocumentDepth(Doc, 8);
      M.Clear;
      SaveNativeToStream(Doc, M);
      SetString(S, PAnsiChar(M.Memory), M.Size);
      Check((Pos('BITD', S) = 0) and (Pos('HI16', S) = 0), '8-bit .fxp has no 16-bit chunks');
      M.Position := 0;
      D2 := LoadNativeFromStream(M);
      try
        Check((D2.BitDepth = 8) and (D2[0].Hi = nil), '8-bit .fxp loads at 8 bits');
      finally
        D2.Free;
      end;
    finally
      M.Free;
    end;
  finally
    Doc.Free;
    G.Free;
    G2.Free;
  end;
end;

procedure TestPngTiffPsd;
const
  Exts: array[0..2] of string = ('.png', '.tif', '.psd');
var
  Doc, D2: TImgDocument;
  G, Grey: TRaster16;
  I, E: Integer;
  Alpha: Boolean;
  FN: string;
  M: TMemoryStream;
  R8: TRaster;
  DPI: Integer;
  O: TImgObject;
  Bytes: TBytes;
  Hi: TRaster16;
begin
  WriteLn('-- PNG / TIFF / PSD');
  for E := 0 to High(Exts) do
    for Alpha := False to True do
    begin
      G := Gradient16(37, 23, Alpha, 50 + E);
      Doc := Doc16Of(G);
      try
        FN := WorkDir + 'ours_' + IntToStr(Ord(Alpha)) + Exts[E];
        D2 := RoundTrip(Doc, Exts[E], FN);
        try
          Check(D2.BitDepth = 16, Exts[E] + ': opens at 16 bits');
          Check((D2.Count >= 1) and Same16(ObjHi(D2[D2.Count - 1]), G),
            Format('%s alpha=%d: 16-bit round trip is lossless', [Exts[E], Ord(Alpha)]));
          Check(ProxyOK(D2), Exts[E] + ': proxy');
        finally
          D2.Free;
        end;
        if HaveXCheck then
          Check(XCmp('cmp', FN, G, 0), FN + ': the reference library reads our 16-bit file')
        else
          Inc(Skipped);
      finally
        Doc.Free;
        G.Free;
      end;
    end;
  (* grey PNG: the encoder picks 16-bit grey (+ alpha) *)
  Grey := Gradient16(30, 20, False, 60);
  for I := 0 to Grey.Width * Grey.Height - 1 do
    Grey.Data[I] := MakePixel16(Grey.Data[I].B, Grey.Data[I].B, Grey.Data[I].B, 65535 - I * 50);
  Doc := Doc16Of(Grey);
  try
    D2 := RoundTrip(Doc, '.png');
    try
      Check(Same16(ObjHi(D2[0]), Grey), 'PNG grey + alpha 16-bit round trip');
    finally
      D2.Free;
    end;
    Bytes := EncodePNG16(Grey);
    Check((Length(Bytes) > 26) and (Bytes[24] = 16) and (Bytes[25] = 4), 'PNG16 grey + alpha colour type');
  finally
    Doc.Free;
    Grey.Free;
  end;
  (* multi-object PSD keeps every layer at 16 bits; multi-page TIFF too *)
  G := Gradient16(40, 30, True, 70);
  Doc := Doc16Of(G);
  try
    O := TImgObject.Create('layer 2', 15, 12);
    O.Hi := Gradient16(15, 12, True, 71);
    HiUpdateProxy(O);
    O.Left := 4;
    O.Top := 6;
    Doc.AddObject(O);
    D2 := RoundTrip(Doc, '.psd');
    try
      Check((D2.Count = 2) and (D2.BitDepth = 16) and Same16(ObjHi(D2[0]), G) and
        Same16(ObjHi(D2[1]), ObjHi(O)) and (D2[1].Left = 4) and (D2[1].Top = 6), 'PSD: 16-bit layers');
    finally
      D2.Free;
    end;
    M := TMemoryStream.Create;
    try
      SaveTiff(Doc, M, True, TiffCompDeflate);
      M.Position := 0;
      D2 := LoadTiff16(M);
      try
        Check((D2.Count = 2) and (D2.BitDepth = 16) and Same16(ObjHi(D2[0]), G) and
          Same16(ObjHi(D2[1]), ObjHi(O)), 'TIFF: 16-bit pages');
      finally
        D2.Free;
      end;
      (* the 8-bit entry point still reduces to the high byte *)
      M.Position := 0;
      D2 := LoadTiff(M);
      try
        Check((D2.BitDepth = 8) and (D2[0].Raster.Data[1].R = G.Data[1].R shr 8), 'LoadTiff stays 8-bit (high byte)');
      finally
        D2.Free;
      end;
      SaveTiff(Doc, M, True, TiffCompPackBits);
    finally
      M.Free;
    end;
    (* saving at 8 bits on request *)
    PngSave8 := True;
    try
      D2 := RoundTrip(Doc, '.png');
      try
        Check(D2.BitDepth = 8, 'PngSave8 writes an 8-bit PNG');
      finally
        D2.Free;
      end;
    finally
      PngSave8 := False;
    end;
  finally
    Doc.Free;
    G.Free;
  end;
  (* DecodePNG keeps its 8-bit behaviour *)
  G := Gradient16(9, 5, False, 80);
  try
    Bytes := EncodePNG16(G);
    R8 := DecodePNG(Bytes, 0, Length(Bytes), DPI);
    try
      Check(R8.Data[3].R = G.Data[3].R shr 8, 'DecodePNG stays 8-bit (high byte)');
    finally
      R8.Free;
    end;
    R8 := DecodePNG16(Bytes, 0, Length(Bytes), DPI, Hi);
    try
      Check(Same16(Hi, G), 'DecodePNG16');
    finally
      R8.Free;
      Hi.Free;
    end;
  finally
    G.Free;
  end;
end;

procedure TestForeignFiles;
var
  L, Parts: TStringList;
  I: Integer;
  Doc: TImgDocument;
  Ref: TRaster16;
  Tol: Integer;
begin
  WriteLn('-- files made by other tools');
  if not HaveXCheck then
  begin
    WriteLn('SKIP: python3 / TestHiBit_xcheck.py not available');
    Inc(Skipped);
    Exit;
  end;
  if ExecuteProcess(Py, [Script, 'gen', WorkDir + 'x']) <> 0 then
  begin
    WriteLn('SKIP: fixture generation failed (numpy / imagecodecs / tifffile missing?)');
    Inc(Skipped);
    Exit;
  end;
  L := TStringList.Create;
  Parts := TStringList.Create;
  try
    L.LoadFromFile(WorkDir + 'x/fixtures.txt');
    for I := 0 to L.Count - 1 do
    begin
      Parts.Delimiter := ' ';
      Parts.DelimitedText := L[I];
      if Parts.Count < 3 then Continue;
      Tol := StrToInt(Parts[2]);
      try
        Doc := LoadImageFile(WorkDir + 'x/' + Parts[0]);
        Ref := ReadRaw16(WorkDir + 'x/' + Parts[1]);
        try
          Check(Doc.BitDepth = 16, Parts[0] + ': opens at 16 bits');
          Check(MaxDiff16(ObjHi(Doc[0]), Ref) <= Tol,
            Format('%s: = reference (max %d)', [Parts[0], MaxDiff16(ObjHi(Doc[0]), Ref)]));
          Check(ProxyOK(Doc), Parts[0] + ': proxy');
        finally
          Doc.Free;
          Ref.Free;
        end;
      except
        on Ex: Exception do Check(False, Parts[0] + ': ' + Ex.Message);
      end;
    end;
  finally
    L.Free;
    Parts.Free;
  end;
end;

(* within one level; un-premultiplied colour of the 8-bit decode is only
   good to 255 / alpha, so that much more is allowed there *)
function ProxyNear8(A, B: TRaster): Boolean;
var
  I, T: Integer;
  P, Q: TPixel;
begin
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(False);
  Result := True;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    if Abs(P.A - Q.A) > 1 then Exit(False);
    if Q.A = 0 then Continue;
    T := 1;
    if Q.A < 255 then T := 1 + 255 div Q.A;
    if (Abs(P.R - Q.R) > T) or (Abs(P.G - Q.G) > T) or (Abs(P.B - Q.B) > T) then Exit(False);
  end;
end;

procedure TestAvif16;
var
  Doc, D2, D3, D8: TImgDocument;
  G, Q, H: TRaster16;
  Bits, I, Sum, N, MaxD, Distinct: Integer;
  M, M2: TMemoryStream;
  FN, Corpus, Ref16, AvifDec: string;
  SR: TSearchRec;
  Mean: Double;
begin
  WriteLn('-- AVIF');
  G := Gradient16(48, 32, True, 90);
  AvifDec := FindExe('avifdec');
  try
    for Bits := 10 to 12 do
    begin
      if Bits = 11 then Continue;
      (* lossless: data at Bits precision comes back exactly *)
      Q := Quantize(G, Bits);
      Doc := Doc16Of(Q);
      M := TMemoryStream.Create;
      try
        AvifSaveBitDepth := Bits;
        SaveAvif(Doc, M, 100, 8, False);
        FN := WorkDir + Format('ours_lossless_%d.avif', [Bits]);
        M.SaveToFile(FN);
        M.Position := 0;
        D2 := LoadAvifDoc16(M);
        try
          Check(D2.BitDepth = 16, Format('AVIF %d-bit opens at 16 bits', [Bits]));
          Check(LastAvifInfo.BitDepth = Bits, Format('AVIF bit depth in the file (%d)', [LastAvifInfo.BitDepth]));
          (* libavif's single precision maths may put a code one 16-bit step
             off round(code * 65535 / max); the codes themselves survive *)
          Check(MaxDiff16(ObjHi(D2[0]), Q) <= 1, Format('AVIF %d-bit lossless: within 1 / 65535 of the source (%d)',
            [Bits, MaxDiff16(ObjHi(D2[0]), Q)]));
          H := Quantize(ObjHi(D2[0]), Bits);
          Check(Same16(H, Q), Format('AVIF %d-bit lossless keeps every %d-bit code', [Bits, Bits]));
          H.Free;
          (* and a second generation is exact *)
          M2 := TMemoryStream.Create;
          try
            SaveAvif(D2, M2, 100, 8, False);
            M2.Position := 0;
            D3 := LoadAvifDoc16(M2);
            try
              Check(Same16(ObjHi(D3[0]), ObjHi(D2[0])), Format('AVIF %d-bit lossless: second generation exact', [Bits]));
            finally
              D3.Free;
            end;
          finally
            M2.Free;
          end;
        finally
          D2.Free;
        end;
        if HaveXCheck and (AvifDec <> '') then
        begin
          ExecuteProcess('/bin/sh', ['-c', AvifDec + ' --depth 16 "' + FN + '" "' + FN + '.png" > /dev/null 2>&1']);
          Check(XCmp('cmp', FN + '.png', Q, 1), Format('libavif decodes our %d-bit lossless file', [Bits]));
        end
        else
          Inc(Skipped);
        (* lossy *)
        M.Clear;
        SaveAvif(Doc, M, 80, 8, False);
        FN := WorkDir + Format('ours_lossy_%d.avif', [Bits]);
        M.SaveToFile(FN);
        M.Position := 0;
        D2 := LoadAvifDoc16(M);
        try
          H := ObjHi(D2[0]);
          Sum := 0;
          N := 0;
          for I := 0 to G.Width * G.Height - 1 do
            if G.Data[I].A > 60000 then
            begin
              Inc(Sum, Abs(H.Data[I].G - G.Data[I].G));
              Inc(N);
            end;
          Mean := Sum / Max(1, N);
          Distinct := CountValues16(H, 1);
          Check((D2.BitDepth = 16) and (Mean < 1500), Format('AVIF %d-bit q80: mean error %.1f / 65535', [Bits, Mean]));
          Check(Distinct > 256, Format('AVIF %d-bit q80 keeps more than 256 levels (%d)', [Bits, Distinct]));
        finally
          D2.Free;
        end;
      finally
        M.Free;
        Doc.Free;
        Q.Free;
      end;
    end;
    (* AvifSaveBitDepth = 8 writes an 8-bit file *)
    Doc := Doc16Of(G);
    M := TMemoryStream.Create;
    try
      AvifSaveBitDepth := 8;
      SaveAvif(Doc, M, 100, 8, False);
      M.Position := 0;
      D2 := LoadAvifDoc16(M);
      try
        Check(D2.BitDepth = 8, 'AvifSaveBitDepth 8 writes an 8-bit AVIF');
      finally
        D2.Free;
      end;
    finally
      AvifSaveBitDepth := 10;
      M.Free;
      Doc.Free;
    end;
  finally
    G.Free;
  end;
  (* corpus: 8-bit files load exactly as before; 10/12-bit files open at
     16 bits and match libavif's 16-bit output *)
  Corpus := GetEnvironmentVariable('AVIF_CORPUS');
  Ref16 := GetEnvironmentVariable('AVIF_REF16');
  if (Corpus = '') or not DirectoryExists(Corpus) then
  begin
    WriteLn('SKIP: AVIF corpus (AVIF_CORPUS not set)');
    Inc(Skipped);
    Exit;
  end;
  Corpus := IncludeTrailingPathDelimiter(Corpus);
  if FindFirst(Corpus + '*.avif', faAnyFile, SR) = 0 then
  try
    repeat
      FN := Corpus + SR.Name;
      try
        M := TMemoryStream.Create;
        try
          M.LoadFromFile(FN);
          D2 := LoadAvifDoc16(M);
          try
            M.Position := 0;
            D8 := LoadAvif(M);
            try
              if LastAvifInfo.BitDepth > 8 then
              begin
                Check(D2.BitDepth = 16, SR.Name + ': opens at 16 bits');
                Check(ProxyNear8(D2[0].Raster, D8[0].Raster), SR.Name + ': 16-bit proxy within 1 of the 8-bit decode');
                Check(ProxyOK(D2), SR.Name + ': proxy');
                if (Ref16 <> '') and HaveXCheck then
                begin
                  if ExecuteProcess(Ref16, [FN, WorkDir + 'ref.pam']) = 0 then
                    Check(XCmp('pam', WorkDir + 'ref.pam', ObjHi(D2[0]), 1), SR.Name + ': = libavif 16-bit output')
                  else
                    Inc(Skipped);
                end;
              end
              else
              begin
                MaxD := MaxDiff8(D2[0].Raster, D8[0].Raster);
                Check((D2.BitDepth = 8) and (MaxD = 0), SR.Name + ': 8-bit file loads exactly as LoadAvif');
              end;
            finally
              D8.Free;
            end;
          finally
            D2.Free;
          end;
        finally
          M.Free;
        end;
      except
        on E: EImgFormat do ; (* files our decoder rejects are TestAvif's business *)
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  Skipped := 0;
  WorkDir := GetEnvironmentVariable('HIBIT_WORK');
  if WorkDir = '' then WorkDir := IncludeTrailingPathDelimiter(GetTempDir) + 'fxt_hibit';
  WorkDir := IncludeTrailingPathDelimiter(WorkDir);
  ForceDirectories(WorkDir);
  Script := FindScript;
  Py := FindExe('python3');
  try
    TestValues;
    TestGeometry;
    TestDocuments;
    TestStructured16;
    TestTone;
    TestUndo;
    TestNative;
    TestPngTiffPsd;
    TestForeignFiles;
    TestAvif16;
  except
    on E: Exception do begin Check(False, 'unexpected ' + E.ClassName + ': ' + E.Message); {$IFDEF FPC}DumpExceptionBacktrace(Output);{$ENDIF} end;
  end;
  WriteLn(Format('TestHiBit: %d passed, %d failed (%d skipped)', [Passed, Failed, Skipped]));
  if Failed > 0 then ExitCode := 1;
end.
