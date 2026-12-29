(* TestIcc: profile round trips through every container ImgIccIO handles.
   Included by TestIcc.dpr. *)

function FmtDoc(const Icc: TBytes): TImgDocument;
var
  X, Y: Integer;
  Px: TPixel;
begin
  Result := TImgDocument.Create(24, 16, clTransparentPx);
  for Y := 0 to 15 do
    for X := 0 to 23 do
    begin
      Px.R := X * 10; Px.G := Y * 15; Px.B := 128; Px.A := 255;
      Result[0].Raster.Pixels[X, Y] := Px;
    end;
  Result.IccProfile := Icc;
end;

function SaveToBytes(Doc: TImgDocument; const Ext: string): TBytes;
var
  M: TMemoryStream;
begin
  Result := nil;
  M := TMemoryStream.Create;
  try
    SaveImageToStream(Doc, M, Ext);
    SetLength(Result, M.Size);
    if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
  finally
    M.Free;
  end;
end;

function LoadFromBytesExt(const B: TBytes; const Ext: string): TImgDocument;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    if Length(B) > 0 then M.WriteBuffer(B[0], Length(B));
    M.Position := 0;
    Result := LoadImageFromStream(M, Ext);
  finally
    M.Free;
  end;
end;

procedure RoundTrip(const Ext: string; const Icc: TBytes; const What: string);
var
  D, L: TImgDocument;
  B, Got: TBytes;
  Src: string;
  SamePx, Ok: Boolean;
begin
  D := FmtDoc(Icc);
  try
    B := SaveToBytes(D, Ext);
    Ok := IccExtract(B, Ext, Got, Src) and IccSameProfile(Got, Icc);
    Check(Ok, Format('%s %s: profile found in the saved bytes (%d bytes, %s)', [Ext, What, Length(B), Src]));
    L := LoadFromBytesExt(B, Ext);
    try
      Check(IccSameProfile(L.IccProfile, Icc), Format('%s %s: loaded document has the profile', [Ext, What]));
      SamePx := (L.Width = D.Width) and (L.Height = D.Height);
      if SamePx and (Ext <> '.avif') then
        SamePx := (L[0].Raster.Pixels[5, 5].R = D[0].Raster.Pixels[5, 5].R) and
          (L[0].Raster.Pixels[5, 5].G = D[0].Raster.Pixels[5, 5].G);
      Check(SamePx, Format('%s %s: pixels unchanged by embedding', [Ext, What]));
    finally
      L.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestSRGBNotEmbedded(const Ext: string);
var
  D, L: TImgDocument;
  B, Got: TBytes;
  Src: string;
begin
  D := FmtDoc(nil);
  try
    IccEmbedSRGB := False;
    B := SaveToBytes(D, Ext);
    Check(not IccExtract(B, Ext, Got, Src), Ext + ': sRGB document saves no profile');
    IccEmbedSRGB := True;
    B := SaveToBytes(D, Ext);
    IccEmbedSRGB := False;
    Check(IccExtract(B, Ext, Got, Src) and IccIsSRGB(Got), Ext + ': with IccEmbedSRGB the sRGB profile is embedded');
    L := LoadFromBytesExt(B, Ext);
    try
      Check(Length(L.IccProfile) = 0, Ext + ': loading an sRGB profile leaves the document untagged');
    finally
      L.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestJpegContainer(const Icc: TBytes);
var
  J, Res, Got, Big: TBytes;
  I: Integer;
  Cv: TIccCurve;
begin
  (* a minimal SOI / APP0 / DQT / SOS / EOI stream: only the markers matter *)
  J := nil;
  SetLength(J, 2 + 18 + 6 + 8 + 2);
  FillChar(J[0], Length(J), 0);
  J[0] := $FF; J[1] := $D8;
  J[2] := $FF; J[3] := $E0; J[4] := 0; J[5] := 16; J[6] := Ord('J'); J[7] := Ord('F'); J[8] := Ord('I'); J[9] := Ord('F');
  J[20] := $FF; J[21] := $DB; J[22] := 0; J[23] := 4; J[24] := 1; J[25] := 2;
  J[26] := $FF; J[27] := $DA; J[28] := 0; J[29] := 2; J[30] := 1; J[31] := 2; J[32] := 3; J[33] := 4;
  J[34] := $FF; J[35] := $D9;
  Check(IccEmbedJpeg(J, Icc, Res), 'JPEG: APP2 inserted');
  Check((Res[2] = $FF) and (Res[3] = $E0) and (Res[20] = $FF) and (Res[21] = $E2), 'JPEG: APP2 follows APP0');
  Check(IccExtractJpeg(Res, Got) and IccSameProfile(Got, Icc), 'JPEG: profile read back');
  Check(IccEmbedJpeg(Res, Icc, J) and (Length(J) = Length(Res)), 'JPEG: re-embedding replaces the old APP2');
  (* a profile larger than one segment *)
  Cv := IccCurveGamma(2.2);
  Cv.Kind := ckTable;
  SetLength(Cv.Table, 40000);
  for I := 0 to High(Cv.Table) do Cv.Table[I] := Power(I / High(Cv.Table), 2.2);
  Big := IccMakeRGBProfile('big table', 0.68, 0.32, 0.265, 0.69, 0.15, 0.06, 0.3127, 0.329, Cv, 40000);
  Check(Length(Big) > 70000, Format('JPEG: big profile is %d bytes', [Length(Big)]));
  Check(IccEmbedJpeg(Res, Big, J), 'JPEG: big profile embedded');
  I := 0;
  Check(IccExtractJpeg(J, Got) and IccSameProfile(Got, Big), 'JPEG: big profile joined from several APP2 segments');
  if Length(Got) > 0 then I := 1;
  Check(I = 1, 'JPEG: big profile not empty');
end;

procedure TestGifExtension(const Icc: TBytes);
var
  G, Got: TBytes;
  P, K, N: Integer;
begin
  (* header, 1x1 logical screen without colour table, ICCRGBG1 extension, trailer *)
  G := nil;
  SetLength(G, 13);
  G[0] := Ord('G'); G[1] := Ord('I'); G[2] := Ord('F'); G[3] := Ord('8'); G[4] := Ord('9'); G[5] := Ord('a');
  G[6] := 1; G[7] := 0; G[8] := 1; G[9] := 0; G[10] := 0; G[11] := 0; G[12] := 0;
  P := Length(G);
  SetLength(G, P + 14);
  G[P] := $21; G[P + 1] := $FF; G[P + 2] := 11;
  for K := 1 to 11 do G[P + 2 + K] := Ord(AnsiString('ICCRGBG1012')[K]);
  K := 0;
  while K < Length(Icc) do
  begin
    N := Min(255, Length(Icc) - K);
    P := Length(G);
    SetLength(G, P + 1 + N);
    G[P] := N;
    Move(Icc[K], G[P + 1], N);
    Inc(K, N);
  end;
  P := Length(G);
  SetLength(G, P + 2);
  G[P] := 0; G[P + 1] := $3B;
  Got := nil;
  Check(IccExtractGif(G, Got) and IccSameProfile(Got, Icc), 'GIF: ICCRGBG1 extension read');
end;

procedure TestPngChunks;
var
  D: TImgDocument;
  B, Got, Pay: TBytes;
  Src: string;
  M: TMemoryStream;
  Ok: Boolean;

  procedure InsertChunk(const T: AnsiString; const Data: array of Byte);
  var
    C: TBytes;
    I: Integer;
  begin
    C := nil;
    SetLength(C, Length(Data));
    for I := 0 to High(Data) do C[I] := Data[I];
    (* rebuild: signature, IHDR, new chunk, rest *)
    M.Clear;
    M.WriteBuffer(B[0], 33);
    I := Length(C);
    M.WriteBuffer(AnsiString(AnsiChar(I shr 24) + AnsiChar((I shr 16) and $FF) + AnsiChar((I shr 8) and $FF) +
      AnsiChar(I and $FF))[1], 4);
    M.WriteBuffer(T[1], 4);
    if I > 0 then M.WriteBuffer(C[0], I);
    M.WriteBuffer(AnsiString(#0#0#0#0)[1], 4); (* CRC is not checked by the extractor *)
    M.WriteBuffer(B[33], Length(B) - 33);
    SetLength(Got, M.Size);
    Move(M.Memory^, Got[0], M.Size);
  end;

begin
  D := FmtDoc(nil);
  M := TMemoryStream.Create;
  try
    B := SaveToBytes(D, '.png');
    (* sRGB chunk: no profile *)
    InsertChunk('sRGB', [0]);
    Pay := Got;
    Ok := not IccExtractPng(Pay, Got, Src) and (Src = 'PNG sRGB chunk');
    Check(Ok, 'PNG: sRGB chunk means sRGB');
    (* gAMA 1/1.8 only: a gamma profile with sRGB primaries *)
    InsertChunk('gAMA', [0, 0, $D9, $03]); (* 55555 *)
    Pay := Got;
    Ok := IccExtractPng(Pay, Got, Src) and (IccColorSpaceOf(Got) = IccSigRGB) and not IccIsSRGB(Got);
    Check(Ok, 'PNG: gAMA 1/1.8 gives a non-sRGB profile (' + Src + ')');
    (* gAMA 1/2.2 only: treated as sRGB *)
    InsertChunk('gAMA', [0, 0, $B1, $8F]); (* 45455 *)
    Pay := Got;
    Check(not IccExtractPng(Pay, Got, Src), 'PNG: gAMA 1/2.2 alone is sRGB');
  finally
    M.Free;
    D.Free;
  end;
end;

procedure TestNclx;
var
  D: TImgDocument;
  B, Got: TBytes;
  Src: string;
  Ok: Boolean;
begin
  (* an AVIF saved without a profile carries nclx 1/13: sRGB *)
  D := FmtDoc(nil);
  try
    B := SaveToBytes(D, '.avif');
    Ok := not IccExtract(B, '.avif', Got, Src) and (Pos('nclx', Src) > 0);
    Check(Ok, 'AVIF: nclx sRGB gives no profile (' + Src + ')');
  finally
    D.Free;
  end;
end;

procedure WriteTiffTag(M: TStream; Tag, Typ: Word; Count, Value: Cardinal);
begin
  M.WriteBuffer(Tag, 2);
  M.WriteBuffer(Typ, 2);
  M.WriteBuffer(Count, 4);
  M.WriteBuffer(Value, 4);
end;

procedure TestTiffCmyk;
var
  F, D: TImgDocument;
  P: TIccProfile;
  B, Res, Icc: TBytes;
  M: TMemoryStream;
  FN: string;
begin
  FN := '/usr/share/color/icc/colord/FOGRA39L_coated.icc';
  if not FileExists(FN) then
  begin
    WriteLn('SKIP TIFF CMYK (no FOGRA39 profile)');
    Exit;
  end;
  Icc := ReadFileBytes(FN);
  (* hand-made 1x1 CMYK TIFF, 100% cyan *)
  B := nil;
  SetLength(B, 8 + 2 + 8 * 12 + 4 + 4);
  FillChar(B[0], Length(B), 0);
  B[0] := Ord('I'); B[1] := Ord('I'); B[2] := 42; B[4] := 8;
  B[8] := 8;
  (* tags: 256 W, 257 H, 258 BPS, 259 comp, 262 photometric, 273 offset, 277 spp, 279 count *)
  M := TMemoryStream.Create;
  try
    M.WriteBuffer(B[0], 10);
    WriteTiffTag(M, 256, 3, 1, 1);
    WriteTiffTag(M, 257, 3, 1, 1);
    WriteTiffTag(M, 258, 3, 1, 8);
    WriteTiffTag(M, 259, 3, 1, 1);
    WriteTiffTag(M, 262, 3, 1, 5);
    WriteTiffTag(M, 273, 4, 1, 8 + 2 + 8 * 12 + 4);
    WriteTiffTag(M, 277, 3, 1, 4);
    WriteTiffTag(M, 279, 4, 1, 4);
    B[0] := 0; B[1] := 0; B[2] := 0; B[3] := 0;
    M.WriteBuffer(B[0], 4); (* next IFD *)
    B[0] := 255; B[1] := 0; B[2] := 0; B[3] := 0;
    M.WriteBuffer(B[0], 4); (* C M Y K *)
    SetLength(B, M.Size);
    Move(M.Memory^, B[0], M.Size);
  finally
    M.Free;
  end;
  Check(IccEmbedTiff(B, Icc, Res), 'TIFF CMYK: profile embedded');
  F := LoadFromBytesExt(Res, '.tif');
  D := LoadFromBytesExt(B, '.tif');
  P := TIccProfile.FromBytes(Icc);
  try
    (* LittleCMS 2.14, FOGRA39L perceptual + BPC: C=100% -> sRGB (0,159,227) *)
    with F[0].Raster.Pixels[0, 0] do
      Check((Abs(R - 0) <= 3) and (Abs(G - 159) <= 3) and (Abs(B - 227) <= 3),
        Format('TIFF CMYK: cyan through FOGRA39 = %d,%d,%d (lcms 0,159,227)', [R, G, B]));
    Check(Length(F.IccProfile) = 0, 'TIFF CMYK: converted document is sRGB');
    (* untagged: the built-in generic CMYK profile (FOGRA39-like), so not
       the naive 0,255,255 but close to the FOGRA39 result *)
    with D[0].Raster.Pixels[0, 0] do
      Check((Abs(R - 0) <= 10) and (Abs(G - 159) <= 10) and (Abs(B - 227) <= 10),
        Format('TIFF CMYK without profile: generic CMYK profile gives %d,%d,%d (FOGRA39 0,159,227)', [R, G, B]));
  finally
    P.Free;
    F.Free;
    D.Free;
  end;
end;

procedure TestFxpChunk(const Icc: TBytes);
var
  D, L: TImgDocument;
  B: TBytes;
begin
  D := FmtDoc(Icc);
  try
    B := SaveToBytes(D, '.fxp');
    L := LoadFromBytesExt(B, '.fxp');
    try
      Check(IccSameProfile(L.IccProfile, Icc), '.fxp: ICCP chunk round trip');
    finally
      L.Free;
    end;
    D.IccProfile := nil;
    B := SaveToBytes(D, '.fxp');
    L := LoadFromBytesExt(B, '.fxp');
    try
      Check(Length(L.IccProfile) = 0, '.fxp: untagged document stays untagged');
    finally
      L.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestFormats;
var
  P3, Pro: TBytes;
begin
  P3 := IccBuiltinProfile(ibDisplayP3);
  Pro := IccBuiltinProfile(ibProPhoto);
  RoundTrip('.png', P3, 'Display P3');
  RoundTrip('.png', Pro, 'ProPhoto');
  RoundTrip('.tif', P3, 'Display P3');
  RoundTrip('.webp', P3, 'Display P3');
  RoundTrip('.psd', P3, 'Display P3');
  RoundTrip('.avif', P3, 'Display P3');
  TestSRGBNotEmbedded('.png');
  TestSRGBNotEmbedded('.tif');
  TestJpegContainer(P3);
  TestGifExtension(Pro);
  TestPngChunks;
  TestNclx;
  TestTiffCmyk;
  TestFxpChunk(P3);
end;
