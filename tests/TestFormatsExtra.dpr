program TestFormatsExtra;

(*
  FMXPaint - tests for ImgTiff and ImgFormatsExtra (console, FPC).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestFormatsExtra.dpr
  Exit code 1 when any check fails.

  Covers exact round trips, hand-built TIFF variants, hand-built BC1/BC2/BC3
  blocks with expected colours from the block-compression rules, corrupt
  input fuzzing (only EImgFormat may escape a loader) and, when python3 with
  Pillow is available, cross-checks in both directions (files written by
  Pillow read by us, files written by us read by Pillow).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgFile, ImgTiff, ImgFormatsExtra;

type
  TLoadFn = function(S: TStream): TImgDocument;
  TSaveFn = procedure(Doc: TImgDocument; S: TStream);
  TCardArr = array of Cardinal;

var
  Passed, Failed: Integer;
  WorkDir: string;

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

(* ---------- helpers ---------- *)

function PatternRaster(W, H: Integer; WithAlpha: Boolean): TRaster;
var
  X, Y: Integer;
  A: Byte;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      if WithAlpha then A := Random(256) else A := 255;
      if (X div 5 + Y) mod 3 = 0 then
        Result[X, Y] := MakePixel(200, 30, 90, A)
      else if (X + Y) mod 7 = 0 then
        Result[X, Y] := MakePixel(Byte(X * 3), Byte(Y * 5), 7, A)  (* small diffs for QOI *)
      else
        Result[X, Y] := MakePixel(Random(256), Random(256), Random(256), A);
    end;
end;

function SameRaster(A, B: TRaster; CompareAlpha: Boolean; Tol: Integer = 0): Boolean;
var
  X, Y: Integer;
  P, Q: TPixel;
begin
  Result := (A <> nil) and (B <> nil) and (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A[X, Y]; Q := B[X, Y];
      if (Abs(P.R - Q.R) > Tol) or (Abs(P.G - Q.G) > Tol) or (Abs(P.B - Q.B) > Tol) or
        (CompareAlpha and (Abs(P.A - Q.A) > Tol)) then
        Exit(False);
    end;
end;

function DocOf(R: TRaster): TImgDocument;
begin
  Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
  Result[0].Raster.Assign(R);
end;

function SaveToMem(Save: TSaveFn; R: TRaster): TMemoryStream;
var
  D: TImgDocument;
begin
  D := DocOf(R);
  try
    Result := TMemoryStream.Create;
    Save(D, Result);
    Result.Position := 0;
  finally
    D.Free;
  end;
end;

function LoadFromMem(Load: TLoadFn; M: TStream): TRaster;
var
  D: TImgDocument;
begin
  M.Position := 0;
  D := Load(M);
  try
    Result := D[0].Raster.Clone;
  finally
    D.Free;
  end;
end;

function RoundTrip(Save: TSaveFn; Load: TLoadFn; R: TRaster): TRaster;
var
  M: TMemoryStream;
begin
  M := SaveToMem(Save, R);
  try
    Result := LoadFromMem(Load, M);
  finally
    M.Free;
  end;
end;

function BytesOf(const A: array of Byte): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(A));
  for I := 0 to High(A) do Result[I] := A[I];
end;

function MemOf(const B: TBytes): TMemoryStream;
begin
  Result := TMemoryStream.Create;
  if Length(B) > 0 then Result.WriteBuffer(B[0], Length(B));
  Result.Position := 0;
end;

function StrStream(const S: string): TMemoryStream;
var
  B: TBytes;
  I: Integer;
begin
  SetLength(B, Length(S));
  for I := 1 to Length(S) do B[I - 1] := Ord(S[I]);
  Result := MemOf(B);
end;

function PxEq(const P: TPixel; R, G, B, A: Integer): Boolean;
begin
  Result := (P.R = R) and (P.G = G) and (P.B = B) and (P.A = A);
end;

function PxStr(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

(* ====================================================================== *)
(* tiny TIFF builder for hand-made variants                               *)
(* ====================================================================== *)

type
  TTBTag = record
    Tag, Typ: Integer;
    Vals: TCardArr;
  end;

var
  TBBE: Boolean;
  TBTags: array of TTBTag;
  TBChunks: array of TBytes;

procedure TBBegin(BE: Boolean);
begin
  TBBE := BE;
  SetLength(TBTags, 0);
  SetLength(TBChunks, 0);
end;

procedure TBTag(Tag, Typ: Integer; const Vals: array of Cardinal);
var
  N, I: Integer;
begin
  N := Length(TBTags);
  SetLength(TBTags, N + 1);
  TBTags[N].Tag := Tag;
  TBTags[N].Typ := Typ;
  SetLength(TBTags[N].Vals, Length(Vals));
  for I := 0 to High(Vals) do TBTags[N].Vals[I] := Vals[I];
end;

procedure TBChunk(const B: TBytes);
begin
  SetLength(TBChunks, Length(TBChunks) + 1);
  TBChunks[High(TBChunks)] := B;
end;

procedure TBW16(M: TStream; V: Cardinal);
var
  A: array[0..1] of Byte;
begin
  if TBBE then begin A[0] := (V shr 8) and $FF; A[1] := V and $FF; end
  else begin A[0] := V and $FF; A[1] := (V shr 8) and $FF; end;
  M.WriteBuffer(A, 2);
end;

procedure TBW32(M: TStream; V: Cardinal);
begin
  if TBBE then begin TBW16(M, V shr 16); TBW16(M, V and $FFFF); end
  else begin TBW16(M, V and $FFFF); TBW16(M, V shr 16); end;
end;

function TBTypeSize(T: Integer): Integer;
begin
  case T of
    1, 2: Result := 1;
    3: Result := 2;
    5: Result := 8;
  else
    Result := 4;
  end;
end;

procedure TBWriteVals(M: TStream; const T: TTBTag);
var
  I: Integer;
  B: Byte;
begin
  for I := 0 to High(T.Vals) do
    case T.Typ of
      1, 2: begin B := T.Vals[I]; M.WriteBuffer(B, 1); end;
      3: TBW16(M, T.Vals[I]);
    else
      TBW32(M, T.Vals[I]);
    end;
end;

function TBCount(const T: TTBTag): Integer;
begin
  if T.Typ = 5 then Result := Length(T.Vals) div 2 else Result := Length(T.Vals);
end;

(* OffsTag/CountTag: 273/279 for strips, 324/325 for tiles *)
function TBBuild(OffsTag, CountTag: Integer): TMemoryStream;
var
  M: TMemoryStream;
  Offs, Cnts: array of Cardinal;
  ValOfs: array of Cardinal;
  I, J, Sz: Integer;
  Z: Byte;
  T: TTBTag;
begin
  M := TMemoryStream.Create;
  Z := 0;
  if TBBE then begin Z := Ord('M'); M.WriteBuffer(Z, 1); M.WriteBuffer(Z, 1); end
  else begin Z := Ord('I'); M.WriteBuffer(Z, 1); M.WriteBuffer(Z, 1); end;
  TBW16(M, 42);
  TBW32(M, 0);
  SetLength(Offs, Length(TBChunks));
  SetLength(Cnts, Length(TBChunks));
  for I := 0 to High(TBChunks) do
  begin
    Offs[I] := M.Position;
    Cnts[I] := Length(TBChunks[I]);
    if Cnts[I] > 0 then M.WriteBuffer(TBChunks[I][0], Cnts[I]);
  end;
  TBTag(OffsTag, 4, Offs);
  TBTag(CountTag, 4, Cnts);
  (* sort by tag *)
  for I := 1 to High(TBTags) do
  begin
    T := TBTags[I];
    J := I - 1;
    while (J >= 0) and (TBTags[J].Tag > T.Tag) do
    begin
      TBTags[J + 1] := TBTags[J];
      Dec(J);
    end;
    TBTags[J + 1] := T;
  end;
  SetLength(ValOfs, Length(TBTags));
  for I := 0 to High(TBTags) do
  begin
    Sz := TBCount(TBTags[I]) * TBTypeSize(TBTags[I].Typ);
    if Sz > 4 then
    begin
      Z := 0;
      if (M.Position and 1) <> 0 then M.WriteBuffer(Z, 1);
      ValOfs[I] := M.Position;
      TBWriteVals(M, TBTags[I]);
    end;
  end;
  Z := 0;
  if (M.Position and 1) <> 0 then M.WriteBuffer(Z, 1);
  J := M.Position;
  TBW16(M, Length(TBTags));
  for I := 0 to High(TBTags) do
  begin
    TBW16(M, TBTags[I].Tag);
    TBW16(M, TBTags[I].Typ);
    TBW32(M, TBCount(TBTags[I]));
    Sz := TBCount(TBTags[I]) * TBTypeSize(TBTags[I].Typ);
    if Sz > 4 then
      TBW32(M, ValOfs[I])
    else
    begin
      TBWriteVals(M, TBTags[I]);
      Z := 0;
      while Sz < 4 do begin M.WriteBuffer(Z, 1); Inc(Sz); end;
    end;
  end;
  TBW32(M, 0);
  M.Position := 4;
  TBW32(M, J);
  M.Position := 0;
  Result := M;
end;

function LoadTiffMem(M: TStream; out Doc: TImgDocument; const Name: string): Boolean;
begin
  Result := False;
  Doc := nil;
  try
    M.Position := 0;
    Doc := LoadTiff(M);
    Result := True;
  except
    on E: Exception do WriteLn('  ', Name, ': ', E.ClassName, ': ', E.Message);
  end;
  M.Free;
end;

(* ====================================================================== *)
(* TIFF                                                                   *)
(* ====================================================================== *)

procedure TestLZW;
var
  Src, Enc, Dec: TBytes;
  Sizes: array[0..6] of Integer;
  I, K, N: Integer;
  Ok: Boolean;
begin
  Sizes[0] := 0; Sizes[1] := 1; Sizes[2] := 2; Sizes[3] := 1000; Sizes[4] := 70000;
  Sizes[5] := 300000; Sizes[6] := 300000;
  for K := 0 to High(Sizes) do
  begin
    N := Sizes[K];
    SetLength(Src, N);
    for I := 0 to N - 1 do
      if K = 6 then Src[I] := (I div 300) and $FF   (* long runs *)
      else if K = 4 then Src[I] := (I * 7 + I div 13) and $FF
      else Src[I] := Random(256);
    Enc := TiffLZWEncode(Src, N);
    Dec := TiffLZWDecode(Enc, 0, Length(Enc), N);
    Ok := Length(Dec) = N;
    for I := 0 to N - 1 do
      if Ok and (Dec[I] <> Src[I]) then Ok := False;
    Check(Ok, 'LZW round trip size ' + IntToStr(N) + ' kind ' + IntToStr(K));
  end;
  (* a known vector: "ABAB..." style - encode, then check first code is Clear *)
  Src := BytesOf([7, 7, 7, 7, 7, 7, 7, 7]);
  Enc := TiffLZWEncode(Src, 8);
  Check((Length(Enc) > 1) and (Enc[0] = $80), 'LZW stream starts with Clear code');
end;

procedure TestTiffRoundTrip;
var
  R, Back: TRaster;
  M: TMemoryStream;
  D, D2: TImgDocument;
  Comp, A: Integer;
  Comps: array[0..3] of Integer;
  Obj: TImgObject;
begin
  Comps[0] := TiffCompNone; Comps[1] := TiffCompLZW; Comps[2] := TiffCompPackBits;
  Comps[3] := TiffCompDeflate;
  for A := 0 to 1 do
    for Comp := 0 to 3 do
    begin
      R := PatternRaster(301, 197, A = 1);
      D := DocOf(R);
      D.DPI := 300;
      M := TMemoryStream.Create;
      try
        SaveTiff(D, M, False, Comps[Comp]);
        M.Position := 0;
        D2 := LoadTiff(M);
        try
          Check(SameRaster(R, D2[0].Raster, True),
            Format('TIFF round trip alpha=%d comp=%d', [A, Comps[Comp]]));
          Check(D2.DPI = 300, 'TIFF DPI round trip');
          Check(D2.Count = 1, 'TIFF single page');
        finally
          D2.Free;
        end;
      finally
        M.Free;
        D.Free;
        R.Free;
      end;
    end;

  (* multi-page from objects *)
  R := PatternRaster(40, 30, False);
  D := DocOf(R);
  R.Free;
  Obj := TImgObject.Create('Second', 0, 0);
  R := PatternRaster(17, 11, True);
  Obj.Raster.Assign(R);
  D.AddObject(Obj);
  Obj := TImgObject.Create('Third', 0, 0);
  Back := PatternRaster(64, 5, False);
  Obj.Raster.Assign(Back);
  D.AddObject(Obj);
  M := TMemoryStream.Create;
  try
    SaveTiff(D, M, True, TiffCompLZW);
    M.Position := 0;
    D2 := LoadTiff(M);
    try
      Check(D2.Count = 3, 'TIFF multi-page count');
      if D2.Count = 3 then
      begin
        Check(SameRaster(D[0].Raster, D2[0].Raster, True), 'TIFF page 1');
        Check(SameRaster(R, D2[1].Raster, True), 'TIFF page 2 (own size, alpha)');
        Check(SameRaster(Back, D2[2].Raster, True), 'TIFF page 3');
        Check((D2[1].Name = 'Page 2') and (D2[0].Name = 'Page 1'), 'TIFF page names');
        Check((D2.Width = 40) and (D2.Height = 30), 'TIFF doc size = first page');
      end;
    finally
      D2.Free;
    end;
    M.Clear;
    SaveTiff(D, M, True, TiffCompNone, True);
    M.Position := 0;
    D2 := LoadTiff(M);
    try
      Check(D2.Count = 4, 'TIFF multi-page with flattened first page');
    finally
      D2.Free;
    end;
  finally
    M.Free;
    D.Free;
    R.Free;
    Back.Free;
  end;

  (* via the registry and detection *)
  R := PatternRaster(20, 20, True);
  M := TMemoryStream.Create;
  try
    SaveRasterToStream(R, M, '.tif');
    M.Position := 0;
    Check(DetectImageFormat(M) = '.tif', 'TIFF detected');
    Back := LoadRasterFromStream(M, '');
    Check(SameRaster(R, Back, True), 'TIFF registry round trip');
    Back.Free;
  finally
    M.Free;
    R.Free;
  end;
end;

procedure TestTiffHandMade;
var
  D: TImgDocument;
  B, B2: TBytes;
  I, X, Y, V: Integer;
  Ok: Boolean;
  P: TPixel;
begin
  (* a. big-endian 16-bit RGB, 2 strips, uncompressed *)
  TBBegin(True);
  TBTag(256, 3, [3]); TBTag(257, 3, [2]); TBTag(258, 3, [16, 16, 16]);
  TBTag(259, 3, [1]); TBTag(262, 3, [2]); TBTag(277, 3, [3]); TBTag(278, 3, [1]);
  TBChunk(BytesOf([$12, $34, $00, $00, $FF, $FF,  $80, $00, $7F, $FF, $01, $00,  0, 0, 0, 0, 0, 0]));
  TBChunk(BytesOf([$AB, $CD, $EF, $01, $23, $45,  0, 0, 0, 0, 0, 0,  $FF, $00, $FF, $00, $FF, $00]));
  if LoadTiffMem(TBBuild(273, 279), D, 'MM RGB16') then
  begin
    Check(PxEq(D[0].Raster[0, 0], $12, 0, $FF, 255) and PxEq(D[0].Raster[1, 0], $80, $7F, 1, 255) and
      PxEq(D[0].Raster[0, 1], $AB, $EF, $23, 255) and PxEq(D[0].Raster[2, 1], $FF, $FF, $FF, 255),
      'TIFF MM 16-bit RGB ' + PxStr(D[0].Raster[0, 0]));
    D.Free;
  end
  else Check(False, 'TIFF MM 16-bit RGB load');

  (* b. 1-bit min-is-white, width 10 (padded rows), resolution in cm *)
  TBBegin(False);
  TBTag(256, 3, [10]); TBTag(257, 3, [2]); TBTag(258, 3, [1]);
  TBTag(259, 3, [1]); TBTag(262, 3, [0]); TBTag(277, 3, [1]);
  TBTag(282, 5, [11811, 100]); TBTag(283, 5, [11811, 100]); TBTag(296, 3, [3]);
  TBChunk(BytesOf([$A0, $40, $FF, $C0]));
  if LoadTiffMem(TBBuild(273, 279), D, '1-bit') then
  begin
    Ok := True;
    for X := 0 to 9 do
    begin
      (* row 0 bits: 1010 0000 01 -> 1 = black for min-is-white *)
      if X in [0, 2, 9] then V := 0 else V := 255;
      if not PxEq(D[0].Raster[X, 0], V, V, V, 255) then Ok := False;
      if not PxEq(D[0].Raster[X, 1], 0, 0, 0, 255) then Ok := False;
    end;
    Check(Ok, 'TIFF 1-bit min-is-white');
    Check(D.DPI = 300, 'TIFF resolution in centimetres -> DPI (' + IntToStr(D.DPI) + ')');
    D.Free;
  end
  else Check(False, 'TIFF 1-bit load');

  (* c. 4-bit palette *)
  TBBegin(False);
  TBTag(256, 3, [3]); TBTag(257, 3, [1]); TBTag(258, 3, [4]);
  TBTag(259, 3, [1]); TBTag(262, 3, [3]); TBTag(277, 3, [1]);
  SetLength(B, 0);
  begin
    (* colour map: 16 R, 16 G, 16 B; entry i = (i*16, 255-i*16, i) * 257 *)
    TBTag(320, 3, [0]);
    SetLength(TBTags[High(TBTags)].Vals, 48);
    for I := 0 to 15 do
    begin
      TBTags[High(TBTags)].Vals[I] := (I * 16) * 257;
      TBTags[High(TBTags)].Vals[16 + I] := (255 - I * 16) * 257;
      TBTags[High(TBTags)].Vals[32 + I] := I * 257;
    end;
  end;
  TBChunk(BytesOf([$1F, $50]));
  if LoadTiffMem(TBBuild(273, 279), D, 'palette') then
  begin
    Check(PxEq(D[0].Raster[0, 0], 16, 239, 1, 255) and PxEq(D[0].Raster[1, 0], 240, 15, 15, 255) and
      PxEq(D[0].Raster[2, 0], 80, 175, 5, 255), 'TIFF 4-bit palette ' + PxStr(D[0].Raster[1, 0]));
    D.Free;
  end
  else Check(False, 'TIFF palette load');

  (* d. CMYK 8-bit *)
  TBBegin(False);
  TBTag(256, 3, [4]); TBTag(257, 3, [1]); TBTag(258, 3, [8, 8, 8, 8]);
  TBTag(259, 3, [1]); TBTag(262, 3, [5]); TBTag(277, 3, [4]);
  TBChunk(BytesOf([0, 0, 0, 0,  255, 0, 0, 0,  0, 0, 0, 255,  128, 0, 64, 51]));
  if LoadTiffMem(TBBuild(273, 279), D, 'CMYK') then
  begin
    P := D[0].Raster[3, 0];
    Check(PxEq(D[0].Raster[0, 0], 255, 255, 255, 255) and PxEq(D[0].Raster[1, 0], 0, 255, 255, 255) and
      PxEq(D[0].Raster[2, 0], 0, 0, 0, 255) and
      PxEq(P, (127 * 204 + 127) div 255, 204, (191 * 204 + 127) div 255, 255),
      'TIFF CMYK naive conversion ' + PxStr(P));
    D.Free;
  end
  else Check(False, 'TIFF CMYK load');

  (* e. RGBA associated alpha, planar, PackBits *)
  TBBegin(False);
  TBTag(256, 3, [2]); TBTag(257, 3, [1]); TBTag(258, 3, [8, 8, 8, 8]);
  TBTag(259, 3, [32773]); TBTag(262, 3, [2]); TBTag(277, 3, [4]); TBTag(284, 3, [2]);
  TBTag(338, 3, [1]);
  TBChunk(BytesOf([1, 100, 64]));     (* R plane: literal 2 *)
  TBChunk(BytesOf([$FF, 50]));        (* G plane: run of 2 *)
  TBChunk(BytesOf([1, 0, 128]));
  TBChunk(BytesOf([1, 128, 128]));    (* alpha *)
  if LoadTiffMem(TBBuild(273, 279), D, 'assoc alpha') then
  begin
    Check(PxEq(D[0].Raster[0, 0], (100 * 255 + 64) div 128, (50 * 255 + 64) div 128, 0, 128) and
      PxEq(D[0].Raster[1, 0], (64 * 255 + 64) div 128, (50 * 255 + 64) div 128, 255, 128),
      'TIFF planar PackBits associated alpha ' + PxStr(D[0].Raster[0, 0]) + PxStr(D[0].Raster[1, 0]));
    D.Free;
  end
  else Check(False, 'TIFF assoc alpha load');

  (* f. tiled RGB, 20x20 with 16x16 tiles, LZW + predictor *)
  TBBegin(False);
  TBTag(256, 3, [20]); TBTag(257, 3, [20]); TBTag(258, 3, [8, 8, 8]);
  TBTag(259, 3, [5]); TBTag(262, 3, [2]); TBTag(277, 3, [3]); TBTag(317, 3, [2]);
  TBTag(322, 3, [16]); TBTag(323, 3, [16]);
  for I := 0 to 3 do
  begin
    SetLength(B, 16 * 16 * 3);
    for Y := 0 to 15 do
      for X := 0 to 15 do
      begin
        B[(Y * 16 + X) * 3] := ((I mod 2) * 16 + X) * 10 and $FF;
        B[(Y * 16 + X) * 3 + 1] := ((I div 2) * 16 + Y) * 10 and $FF;
        B[(Y * 16 + X) * 3 + 2] := I * 60;
      end;
    for Y := 0 to 15 do
      for X := 15 * 3 + 2 downto 3 do
        B[Y * 48 + X] := (B[Y * 48 + X] - B[Y * 48 + X - 3]) and $FF;
    B2 := TiffLZWEncode(B, Length(B));
    TBChunk(B2);
  end;
  if LoadTiffMem(TBBuild(324, 325), D, 'tiled') then
  begin
    Ok := (D.Width = 20) and (D.Height = 20);
    for Y := 0 to 19 do
      for X := 0 to 19 do
        if Ok and not PxEq(D[0].Raster[X, Y], X * 10 and $FF, Y * 10 and $FF,
          ((X div 16) + (Y div 16) * 2) * 60, 255) then
        begin
          Ok := False;
          WriteLn('  tiled mismatch at ', X, ',', Y, ' ', PxStr(D[0].Raster[X, Y]));
        end;
    Check(Ok, 'TIFF tiled LZW + predictor');
    D.Free;
  end
  else Check(False, 'TIFF tiled load');

  (* g. 16-bit gray, little endian, LZW + predictor, gray+unassociated alpha *)
  TBBegin(False);
  TBTag(256, 3, [3]); TBTag(257, 3, [1]); TBTag(258, 3, [16, 16]);
  TBTag(259, 3, [5]); TBTag(262, 3, [1]); TBTag(277, 3, [2]); TBTag(317, 3, [2]);
  TBTag(338, 3, [2]);
  (* samples: (1000,65535) (40000,32768) (65535,0) -> differenced *)
  (* 40000-1000 = 39000 = $9858 ; 32768-65535 = -32767 = $8001 ;
     65535-40000 = 25535 = $63BF ; 0-32768 = $8000 *)
  B := BytesOf([$E8, $03, $FF, $FF,  $58, $98, $01, $80,  $BF, $63, $00, $80]);
  TBChunk(TiffLZWEncode(B, Length(B)));
  if LoadTiffMem(TBBuild(273, 279), D, 'gray16') then
  begin
    Check(PxEq(D[0].Raster[0, 0], 3, 3, 3, 255) and PxEq(D[0].Raster[1, 0], 156, 156, 156, 128) and
      PxEq(D[0].Raster[2, 0], 255, 255, 255, 0),
      'TIFF 16-bit gray + alpha, predictor ' + PxStr(D[0].Raster[1, 0]) + PxStr(D[0].Raster[2, 0]));
    D.Free;
  end
  else Check(False, 'TIFF gray16 load');

  (* h. JPEG compression must be a clean EImgFormat *)
  TBBegin(False);
  TBTag(256, 3, [1]); TBTag(257, 3, [1]); TBTag(258, 3, [8]);
  TBTag(259, 3, [7]); TBTag(262, 3, [1]); TBTag(277, 3, [1]);
  TBChunk(BytesOf([0, 0, 0]));
  try
    D := LoadTiff(TBBuild(273, 279));
    D.Free;
    Check(False, 'TIFF JPEG compression rejected');
  except
    on E: EImgFormat do Check(Pos('JPEG', E.Message) > 0, 'TIFF JPEG message');
  end;
end;

(* ====================================================================== *)
(* DDS                                                                    *)
(* ====================================================================== *)

procedure W32LE(M: TStream; V: Cardinal);
var
  A: array[0..3] of Byte;
begin
  A[0] := V and $FF; A[1] := (V shr 8) and $FF; A[2] := (V shr 16) and $FF; A[3] := V shr 24;
  M.WriteBuffer(A, 4);
end;

(* builds a DDS: FourCC <> '' -> compressed, else mask-based with BitCount/masks *)
function MakeDDS(W, H: Integer; const FourCC: string; Dxgi: Integer; BitCount: Cardinal;
  RM, GM, BM, AM, PfFlags: Cardinal; const Data: TBytes): TMemoryStream;
var
  I: Integer;
  FC: Cardinal;
begin
  Result := TMemoryStream.Create;
  Result.WriteBuffer(BytesOf([Ord('D'), Ord('D'), Ord('S'), Ord(' ')])[0], 4);
  W32LE(Result, 124);
  W32LE(Result, $1007);
  W32LE(Result, H);
  W32LE(Result, W);
  W32LE(Result, 0);
  W32LE(Result, 0);
  W32LE(Result, 1);
  for I := 1 to 11 do W32LE(Result, 0);
  W32LE(Result, 32);
  FC := 0;
  if FourCC <> '' then
  begin
    FC := Ord(FourCC[1]) or (Ord(FourCC[2]) shl 8) or (Ord(FourCC[3]) shl 16) or (Cardinal(Ord(FourCC[4])) shl 24);
    W32LE(Result, 4);
  end
  else
    W32LE(Result, PfFlags);
  W32LE(Result, FC);
  W32LE(Result, BitCount);
  W32LE(Result, RM); W32LE(Result, GM); W32LE(Result, BM); W32LE(Result, AM);
  W32LE(Result, $1000);
  for I := 1 to 4 do W32LE(Result, 0);
  if FourCC = 'DX10' then
  begin
    W32LE(Result, Dxgi);
    W32LE(Result, 3);
    W32LE(Result, 0);
    W32LE(Result, 1);
    W32LE(Result, 0);
  end;
  if Length(Data) > 0 then Result.WriteBuffer(Data[0], Length(Data));
  Result.Position := 0;
end;

procedure TestDDS;
var
  R, Back: TRaster;
  M: TMemoryStream;
  Blk, Data: TBytes;
  Px: TBlockPixels;
  D: TImgDocument;
  I, Idx: Integer;
  Ok: Boolean;
  Exp: array[0..3] of TPixel;
  AExp: array[0..7] of Integer;
begin
  R := PatternRaster(33, 21, True);
  Back := RoundTrip(SaveDDS, LoadDDS, R);
  Check(SameRaster(R, Back, True), 'DDS uncompressed BGRA round trip');
  R.Free; Back.Free;

  (* BC1, 4-colour mode: c0 = pure red 565 ($F800) > c1 = pure blue ($001F)
     palette: c0 (255,0,0), c1 (0,0,255), c2 = (2c0+c1)/3 = (170,0,85),
     c3 = (c0+2c1)/3 = (85,0,170). Indices: pixel i uses i mod 4. *)
  Blk := BytesOf([$00, $F8, $1F, $00, $E4, $E4, $E4, $E4]);
  Exp[0] := MakePixel(255, 0, 0); Exp[1] := MakePixel(0, 0, 255);
  Exp[2] := MakePixel(170, 0, 85); Exp[3] := MakePixel(85, 0, 170);
  DecodeBC1Block(Blk, 0, Px);
  Ok := True;
  for I := 0 to 15 do
    if not PxEq(Px[I], Exp[I mod 4].R, Exp[I mod 4].G, Exp[I mod 4].B, 255) then Ok := False;
  Check(Ok, 'BC1 four-colour block ' + PxStr(Px[2]));

  (* BC1, 3-colour mode: c0 = blue <= c1 = red: c2 = (c0+c1)/2 = (127,0,127), c3 transparent *)
  Blk := BytesOf([$1F, $00, $00, $F8, $E4, $E4, $E4, $E4]);
  DecodeBC1Block(Blk, 0, Px);
  Check(PxEq(Px[0], 0, 0, 255, 255) and PxEq(Px[1], 255, 0, 0, 255) and PxEq(Px[2], 127, 0, 127, 255) and
    PxEq(Px[3], 0, 0, 0, 0), 'BC1 three-colour block with transparency ' + PxStr(Px[2]));

  (* green with mid-level 565 values: c0 = (r=16,g=32,b=8) -> expand (132,130,66) *)
  Blk := BytesOf([$08, $84, $00, $00, $00, $00, $00, $00]);
  DecodeBC1Block(Blk, 0, Px);
  Check(PxEq(Px[0], 132, 130, 66, 255), '565 expansion ' + PxStr(Px[0]));

  (* BC2: explicit 4-bit alpha i -> i*17; colour block always 4-colour even if c0 <= c1 *)
  Blk := BytesOf([$10, $32, $54, $76, $98, $BA, $DC, $FE,  $1F, $00, $00, $F8, $E4, $E4, $E4, $E4]);
  DecodeBC2Block(Blk, 0, Px);
  Ok := True;
  for I := 0 to 15 do
    if Px[I].A <> I * 17 then Ok := False;
  (* 4-colour mode: c2 = (2*blue + red)/3 = (85,0,170) *)
  Check(Ok and PxEq(Px[2], 85, 0, 170, 34) and PxEq(Px[3], 170, 0, 85, 51), 'BC2 block ' + PxStr(Px[2]));

  (* BC3 eight-alpha mode: a0=255 > a1=0 -> 255,0,218,182,145,109,72,36
     index i for pixel i mod 8 *)
  AExp[0] := 255; AExp[1] := 0;
  for I := 1 to 6 do AExp[I + 1] := ((7 - I) * 255) div 7;
  SetLength(Blk, 16);
  Blk[0] := 255; Blk[1] := 0;
  (* indices 0..7,0..7 packed 3 bits each: bits = sum (i mod 8) << (3i) *)
  Data := BytesOf([$88, $C6, $FA, $88, $C6, $FA]);
  for I := 0 to 5 do Blk[2 + I] := Data[I];
  Blk[8] := $00; Blk[9] := $F8; Blk[10] := $1F; Blk[11] := 0;
  Blk[12] := 0; Blk[13] := 0; Blk[14] := 0; Blk[15] := 0;
  DecodeBC3Block(Blk, 0, Px);
  Ok := True;
  for I := 0 to 15 do
    if (Px[I].A <> AExp[I mod 8]) or not PxEq(Px[I], 255, 0, 0, Px[I].A) then
    begin
      Ok := False;
      WriteLn('  BC3 px ', I, ' ', PxStr(Px[I]), ' want a=', AExp[I mod 8]);
    end;
  Check(Ok, 'BC3 eight-alpha block');
  (* six-alpha mode: a0=0 <= a1=255 -> 0,255,51,102,153,204,0,255 *)
  Blk[0] := 0; Blk[1] := 255;
  DecodeBC3Block(Blk, 0, Px);
  Check((Px[0].A = 0) and (Px[1].A = 255) and (Px[2].A = 51) and (Px[3].A = 102) and (Px[4].A = 153) and
    (Px[5].A = 204) and (Px[6].A = 0) and (Px[7].A = 255), 'BC3 six-alpha block');

  (* full files: 5x3 DXT1 (2x1 blocks), via FourCC and via DX10 *)
  Data := BytesOf([$00, $F8, $1F, $00, $E4, $E4, $E4, $E4,   $E0, $07, $E0, $07, 0, 0, 0, 0]);
  for Idx := 0 to 1 do
  begin
    if Idx = 0 then M := MakeDDS(5, 3, 'DXT1', 0, 0, 0, 0, 0, 0, 0, Data)
    else M := MakeDDS(5, 3, 'DX10', 71, 0, 0, 0, 0, 0, 0, Data);
    try
      D := LoadDDS(M);
      try
        Check((D.Width = 5) and (D.Height = 3) and PxEq(D[0].Raster[2, 1], 170, 0, 85, 255) and
          PxEq(D[0].Raster[4, 2], 0, 255, 0, 255), 'DDS DXT1 file ' + IntToStr(Idx));
      finally
        D.Free;
      end;
    finally
      M.Free;
    end;
  end;
  (* DXT5 file *)
  M := MakeDDS(4, 4, 'DXT5', 0, 0, 0, 0, 0, 0, 0, Blk);
  try
    D := LoadDDS(M);
    Check(PxEq(D[0].Raster[2, 0], 255, 0, 0, 51), 'DDS DXT5 file');
    D.Free;
  finally
    M.Free;
  end;
  (* DX10 RGBA8 *)
  M := MakeDDS(2, 1, 'DX10', 28, 0, 0, 0, 0, 0, 0, BytesOf([1, 2, 3, 4, 5, 6, 7, 8]));
  try
    D := LoadDDS(M);
    Check(PxEq(D[0].Raster[0, 0], 1, 2, 3, 4) and PxEq(D[0].Raster[1, 0], 5, 6, 7, 8), 'DDS DX10 RGBA8');
    D.Free;
  finally
    M.Free;
  end;
  (* mask based 16-bit 565 and 24-bit BGR *)
  M := MakeDDS(2, 1, '', 0, 16, $F800, $07E0, $001F, 0, $40, BytesOf([$00, $F8, $E0, $07]));
  try
    D := LoadDDS(M);
    Check(PxEq(D[0].Raster[0, 0], 255, 0, 0, 255) and PxEq(D[0].Raster[1, 0], 0, 255, 0, 255), 'DDS R5G6B5');
    D.Free;
  finally
    M.Free;
  end;
  M := MakeDDS(2, 1, '', 0, 24, $FF0000, $FF00, $FF, 0, $40, BytesOf([1, 2, 3, 4, 5, 6]));
  try
    D := LoadDDS(M);
    Check(PxEq(D[0].Raster[0, 0], 3, 2, 1, 255) and PxEq(D[0].Raster[1, 0], 6, 5, 4, 255), 'DDS 24-bit BGR');
    D.Free;
  finally
    M.Free;
  end;
end;

(* ====================================================================== *)
(* QOI, XPM, XBM, SGI, Sun, WBMP, Farbfeld                                *)
(* ====================================================================== *)

function BWRaster(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if ((X * X + Y * 3) mod 5 < 2) or (Random(4) = 0) then Result[X, Y] := clBlackPx
      else Result[X, Y] := clWhitePx;
end;

(* colours from a small set, some fully transparent (stored as 0,0,0,0) *)
function PaletteRaster(W, H, NColors: Integer): TRaster;
var
  X, Y, K: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      K := Random(NColors + 1);
      if K = NColors then Result[X, Y] := MakePixel(0, 0, 0, 0)
      else Result[X, Y] := MakePixel((K * 37) and $FF, (K * 91) and $FF, K div 3, 255);
    end;
end;

procedure TestSimpleFormats;
var
  R, Back: TRaster;
  D: TImgDocument;
  M: TMemoryStream;
  Ok: Boolean;
  P: TPixel;
begin
  (* QOI *)
  R := PatternRaster(150, 61, True);
  Back := RoundTrip(SaveQOI, LoadQOI, R);
  Check(SameRaster(R, Back, True), 'QOI RGBA round trip');
  R.Free; Back.Free;
  R := PatternRaster(150, 61, False);
  Back := RoundTrip(SaveQOI, LoadQOI, R);
  Check(SameRaster(R, Back, True), 'QOI RGB round trip');
  R.Free; Back.Free;
  R := TRaster.Create(300, 3, MakePixel(9, 9, 9));  (* long runs *)
  Back := RoundTrip(SaveQOI, LoadQOI, R);
  Check(SameRaster(R, Back, True), 'QOI runs round trip');
  R.Free; Back.Free;

  (* XPM *)
  R := PaletteRaster(31, 17, 40);
  Back := RoundTrip(SaveXPM, LoadXPM, R);
  Check(SameRaster(R, Back, True), 'XPM round trip (1 char per pixel)');
  R.Free; Back.Free;
  R := PaletteRaster(64, 40, 600);
  Back := RoundTrip(SaveXPM, LoadXPM, R);
  Check(SameRaster(R, Back, True), 'XPM round trip (2 chars per pixel)');
  R.Free; Back.Free;
  M := StrStream('/* XPM */'#10'static const char * x_xpm[] = {'#10 +
    '/* w h n cpp */ "4 2 5 2",'#10 +
    '"aa c #FF0000", "bb s bg c None",'#10'"cc g4 #000 g gray50 c light gray",'#10 +
    '"dd m white c #00000000FFFF", "ee c navy",'#10 +
    '"aabbccdd", /* comment */'#10'"eeaabbcc"};'#10);
  try
    D := LoadXPM(M);
    try
      Ok := PxEq(D[0].Raster[0, 0], 255, 0, 0, 255) and (D[0].Raster[1, 0].A = 0) and
        PxEq(D[0].Raster[2, 0], 211, 211, 211, 255) and PxEq(D[0].Raster[3, 0], 0, 0, 255, 255) and
        PxEq(D[0].Raster[0, 1], 0, 0, 128, 255);
      Check(Ok, 'XPM hand-written (names, None, 12-digit hex) ' + PxStr(D[0].Raster[2, 0]));
    finally
      D.Free;
    end;
  finally
    M.Free;
  end;
  Check(XPMParseColor('gray50', P) and PxEq(P, 128, 128, 128, 255), 'XPM grayNN');
  Check(XPMParseColor('#abc', P) and PxEq(P, $AA, $BB, $CC, 255), 'XPM #RGB');

  (* XBM *)
  R := BWRaster(13, 9);
  Back := RoundTrip(SaveXBM, LoadXBM, R);
  Check(SameRaster(R, Back, True), 'XBM round trip');
  R.Free; Back.Free;
  M := StrStream('#define t_width 3'#10'#define t_height 2'#10'static short t_bits[] = {'#10' 0x0005, 0x0002};'#10);
  try
    D := LoadXBM(M);
    Check(PxEq(D[0].Raster[0, 0], 0, 0, 0, 255) and PxEq(D[0].Raster[1, 0], 255, 255, 255, 255) and
      PxEq(D[0].Raster[1, 1], 0, 0, 0, 255), 'XBM X10 short');
    D.Free;
  finally
    M.Free;
  end;

  (* SGI *)
  R := PatternRaster(70, 33, False);
  Back := RoundTrip(SaveSGI, LoadSGI, R);
  Check(SameRaster(R, Back, True), 'SGI RGB round trip');
  R.Free; Back.Free;
  R := PatternRaster(70, 33, True);
  Back := RoundTrip(SaveSGI, LoadSGI, R);
  Check(SameRaster(R, Back, True), 'SGI RGBA round trip');
  R.Free; Back.Free;
  (* verbatim 16-bit 2x2 gray, rows bottom-up *)
  M := TMemoryStream.Create;
  try
    M.WriteBuffer(BytesOf([$01, $DA, 0, 2, 0, 2, 0, 2, 0, 2, 0, 1])[0], 12);
    while M.Size < 512 do M.WriteBuffer(BytesOf([0])[0], 1);
    M.WriteBuffer(BytesOf([$10, 0, $20, 0, $30, 0, $FF, $FF])[0], 8);
    M.Position := 0;
    D := LoadSGI(M);
    Check(PxEq(D[0].Raster[0, 1], $10, $10, $10, 255) and PxEq(D[0].Raster[1, 0], 255, 255, 255, 255) and
      PxEq(D[0].Raster[0, 0], $30, $30, $30, 255), 'SGI verbatim 16-bit gray, bottom-up');
    D.Free;
  finally
    M.Free;
  end;

  (* Sun *)
  R := PatternRaster(37, 13, False);
  Back := RoundTrip(SaveSunRaster, LoadSunRaster, R);
  Check(SameRaster(R, Back, True), 'Sun 24-bit round trip (odd width padding)');
  R.Free; Back.Free;
  R := PatternRaster(37, 13, True);
  Back := RoundTrip(SaveSunRaster, LoadSunRaster, R);
  Check(SameRaster(R, Back, True), 'Sun 32-bit round trip');
  R.Free; Back.Free;
  (* RLE 8-bit gray, 5x1 (+1 pad byte): 0x80 n v and 0x80 0 escapes *)
  M := TMemoryStream.Create;
  try
    M.WriteBuffer(BytesOf([$59, $A6, $6A, $95, 0, 0, 0, 5, 0, 0, 0, 1, 0, 0, 0, 8,
      0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0,
      $80, 2, 7, $80, 0, 9, 0])[0], 39);
    M.Position := 0;
    D := LoadSunRaster(M);
    Check(PxEq(D[0].Raster[0, 0], 7, 7, 7, 255) and PxEq(D[0].Raster[2, 0], 7, 7, 7, 255) and
      PxEq(D[0].Raster[3, 0], $80, $80, $80, 255) and PxEq(D[0].Raster[4, 0], 9, 9, 9, 255), 'Sun RLE');
    D.Free;
  finally
    M.Free;
  end;

  (* WBMP *)
  R := BWRaster(130, 7);  (* width > 127 -> multi-byte integer *)
  Back := RoundTrip(SaveWBMP, LoadWBMP, R);
  Check(SameRaster(R, Back, True), 'WBMP round trip');
  R.Free; Back.Free;

  (* Farbfeld *)
  R := PatternRaster(19, 23, True);
  Back := RoundTrip(SaveFarbfeld, LoadFarbfeld, R);
  Check(SameRaster(R, Back, True), 'Farbfeld round trip');
  R.Free; Back.Free;
end;

procedure TestRegistry;
const
  Exts: array[0..12] of string = ('.tif', '.tiff', '.qoi', '.dds', '.xpm', '.xbm', '.sgi', '.rgb',
    '.rgba', '.bw', '.ras', '.wbmp', '.ff');
  DetExts: array[0..7] of string = ('.tif', '.qoi', '.dds', '.xpm', '.xbm', '.sgi', '.ras', '.ff');
var
  I: Integer;
  R, Back: TRaster;
  M: TMemoryStream;
begin
  for I := 0 to High(Exts) do
    Check(CanLoadExt(Exts[I]) and CanSaveExt(Exts[I]), 'registered ' + Exts[I]);
  Check(Pos('TIFF (native)', LoadFilterString) > 0, 'TIFF in load filter');
  R := PaletteRaster(9, 8, 3);
  for I := 0 to High(R.Data) do
    if R.Data[I].A = 0 then R.Scanline(0)^[I] := clBlackPx;
  for I := 0 to High(DetExts) do
  begin
    M := TMemoryStream.Create;
    try
      SaveRasterToStream(R, M, DetExts[I]);
      M.Position := 0;
      Check(DetectImageFormat(M) = DetExts[I], 'detect ' + DetExts[I] + ' got "' + DetectImageFormat(M) + '"');
      Back := LoadRasterFromStream(M, '');
      Check((Back.Width = 9) and (Back.Height = 8), 'load by detection ' + DetExts[I]);
      Back.Free;
    finally
      M.Free;
    end;
  end;
  R.Free;
end;

(* ====================================================================== *)
(* fuzzing                                                                *)
(* ====================================================================== *)

var
  FuzzOther: Integer;

procedure FuzzOne(const Name: string; Load: TLoadFn; const Valid: TBytes; Iter: Integer);
var
  I, K, N, Pos_, Mode: Integer;
  B: TBytes;
  M: TMemoryStream;
  D: TImgDocument;
  Bad, Ok: Integer;
begin
  Bad := 0;
  Ok := 0;
  for I := 1 to Iter do
  begin
    B := Copy(Valid);
    Mode := Random(6);
    N := Length(B);
    if (Mode = 0) or (Mode = 4) then
      SetLength(B, Random(N + 1));
    if (Mode >= 1) and (Length(B) > 0) then
      for K := 1 to 1 + Random(8) do
      begin
        (* mode 2: header area, mode 5: file tail (where TIFF directories live) *)
        if Mode = 2 then Pos_ := Random(Min(Length(B), 160))
        else if Mode = 5 then Pos_ := Length(B) - 1 - Random(Min(Length(B), 256))
        else Pos_ := Random(Length(B));
        case Random(4) of
          0: B[Pos_] := Random(256);
          1: B[Pos_] := $FF;
          2: B[Pos_] := 0;
        else
          B[Pos_] := B[Pos_] xor (1 shl Random(8));
        end;
      end;
    M := MemOf(B);
    try
      try
        D := Load(M);
        D.Free;
        Inc(Ok);
      except
        on E: EImgFormat do ;
        on E: Exception do
        begin
          Inc(Bad);
          if Bad <= 3 then WriteLn('  fuzz ', Name, ' #', I, ': ', E.ClassName, ': ', E.Message);
          {$IFDEF FPC}
          if Bad = 1 then DumpExceptionBacktrace(Output);
          {$ENDIF}
        end;
      end;
    finally
      M.Free;
    end;
  end;
  Inc(FuzzOther, Bad);
  Check(Bad = 0, 'fuzz ' + Name + ' raises only EImgFormat (' + IntToStr(Ok) + ' of ' +
    IntToStr(Iter) + ' still loaded)');
end;

function ToBytes(M: TMemoryStream): TBytes;
begin
  Result := nil;
  SetLength(Result, M.Size);
  if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
  M.Free;
end;

procedure SaveTiffUncomp(Doc: TImgDocument; S: TStream);
begin
  SaveTiff(Doc, S, True, TiffCompNone);
end;

procedure SaveTiffPack(Doc: TImgDocument; S: TStream);
begin
  SaveTiff(Doc, S, False, TiffCompPackBits);
end;

procedure SaveTiffZip(Doc: TImgDocument; S: TStream);
begin
  SaveTiff(Doc, S, False, TiffCompDeflate);
end;

procedure TestFuzz;
const
  DefaultIter = 400;
var
  R: TRaster;
  B: TBytes;
  Iter: Integer;
begin
  (* FUZZ_ITER=<n> runs longer fuzzing *)
  Iter := StrToIntDef(GetEnvironmentVariable('FUZZ_ITER'), DefaultIter);
  FuzzOther := 0;
  R := PatternRaster(23, 17, True);
  try
    FuzzOne('TIFF lzw', LoadTiff, ToBytes(SaveToMem(SaveTiffDoc, R)), Iter * 2);
    FuzzOne('TIFF raw multipage', LoadTiff, ToBytes(SaveToMem(SaveTiffUncomp, R)), Iter);
    FuzzOne('TIFF packbits', LoadTiff, ToBytes(SaveToMem(SaveTiffPack, R)), Iter);
    FuzzOne('TIFF deflate', LoadTiff, ToBytes(SaveToMem(SaveTiffZip, R)), Iter);
    TBBegin(False);
    TBTag(256, 3, [20]); TBTag(257, 3, [20]); TBTag(258, 3, [4]);
    TBTag(259, 3, [1]); TBTag(262, 3, [3]); TBTag(277, 3, [1]);
    TBTag(322, 3, [16]); TBTag(323, 3, [16]); TBTag(320, 3, [0]);
    SetLength(TBTags[High(TBTags)].Vals, 48);
    SetLength(B, 128);
    TBChunk(B); TBChunk(B); TBChunk(B); TBChunk(B);
    FuzzOne('TIFF tiled palette', LoadTiff, ToBytes(TBBuild(324, 325)), Iter);
    FuzzOne('QOI', LoadQOI, ToBytes(SaveToMem(SaveQOI, R)), Iter);
    FuzzOne('DDS', LoadDDS, ToBytes(SaveToMem(SaveDDS, R)), Iter);
    FuzzOne('DDS DXT5', LoadDDS, ToBytes(MakeDDS(8, 8, 'DXT5', 0, 0, 0, 0, 0, 0, 0, Copy(B, 0, 64))), Iter);
    FuzzOne('XPM', LoadXPM, ToBytes(SaveToMem(SaveXPM, R)), Iter);
    FuzzOne('XBM', LoadXBM, ToBytes(SaveToMem(SaveXBM, R)), Iter);
    FuzzOne('SGI', LoadSGI, ToBytes(SaveToMem(SaveSGI, R)), Iter);
    FuzzOne('Sun', LoadSunRaster, ToBytes(SaveToMem(SaveSunRaster, R)), Iter);
    FuzzOne('WBMP', LoadWBMP, ToBytes(SaveToMem(SaveWBMP, R)), Iter);
    FuzzOne('Farbfeld', LoadFarbfeld, ToBytes(SaveToMem(SaveFarbfeld, R)), Iter);
    (* empty input *)
    SetLength(B, 0);
    FuzzOne('empty TIFF', LoadTiff, B, 1);
    FuzzOne('empty QOI', LoadQOI, B, 1);
    FuzzOne('empty XPM', LoadXPM, B, 1);
    FuzzOne('empty WBMP', LoadWBMP, B, 1);
  finally
    R.Free;
  end;
end;

(* ====================================================================== *)
(* Pillow cross-checks                                                    *)
(* ====================================================================== *)

const
  PyScript =
    'import sys, os'#10 +
    'from PIL import Image'#10 +
    'mode, d = sys.argv[1], sys.argv[2]'#10 +
    'def rawwrite(im, path):'#10 +
    '    im = im.convert("RGBA"); w, h = im.size'#10 +
    '    open(path, "wb").write(w.to_bytes(4, "little") + h.to_bytes(4, "little") + im.tobytes())'#10 +
    'def rawread(path):'#10 +
    '    b = open(path, "rb").read(); w = int.from_bytes(b[0:4], "little"); h = int.from_bytes(b[4:8], "little")'#10 +
    '    return Image.frombytes("RGBA", (w, h), b[8:])'#10 +
    'def pattern(w, h, alpha):'#10 +
    '    im = Image.new("RGBA", (w, h)); px = []'#10 +
    '    for y in range(h):'#10 +
    '        for x in range(w):'#10 +
    '            a = (x * 37 + y * 11) % 256 if alpha else 255'#10 +
    '            if (x // 4 + y) % 3 == 0: px.append((200, 30, 90, a))'#10 +
    '            else: px.append(((x * 13 + y * 7) % 256, (x * 5 + y * 29) % 256, (x * y * 3 + 17) % 256, a))'#10 +
    '    im.putdata(px); return im'#10 +
    'if mode == "gen":'#10 +
    '    man = open(os.path.join(d, "pil.txt"), "w")'#10 +
    '    def save(name, im, fmt, expect="ok", tol=0, ref=None, **kw):'#10 +
    '        p = os.path.join(d, name)'#10 +
    '        try:'#10 +
    '            if "append_images" in kw: im.save(p, fmt, save_all=True, **kw)'#10 +
    '            else: im.save(p, fmt, **kw)'#10 +
    '            r = Image.open(p); r.load(); n = getattr(r, "n_frames", 1)'#10 +
    '            rawwrite(ref if ref is not None else r, p + ".raw")'#10 +
    '        except Exception as e:'#10 +
    '            print("  PIL cannot write", name, e); return'#10 +
    '        man.write("%s|%s|%d|%d\n" % (name, expect, tol, n))'#10 +
    '    rgb = pattern(37, 23, False).convert("RGB"); rgba = pattern(37, 23, True); g = rgb.convert("L")'#10 +
    '    for c in ["raw", "tiff_lzw", "packbits"]:'#10 +
    '        save("rgb_%s.tif" % c, rgb, "TIFF", compression=c)'#10 +
    '        save("rgba_%s.tif" % c, rgba, "TIFF", compression=c)'#10 +
    '        save("l_%s.tif" % c, g, "TIFF", compression=c)'#10 +
    '    save("rgb_pred.tif", rgb, "TIFF", compression="tiff_lzw", tiffinfo={317: 2})'#10 +
    '    save("l_pred.tif", g, "TIFF", compression="tiff_lzw", tiffinfo={317: 2})'#10 +
    '    save("rgb_deflate.tif", rgb, "TIFF", expect="deflate", compression="tiff_adobe_deflate")'#10 +
    '    save("bilevel.tif", g.convert("1"), "TIFF", compression="raw")'#10 +
    '    save("bilevel_g4.tif", g.convert("1"), "TIFF", expect="fail", compression="group4")'#10 +
    '    save("pal.tif", rgb.convert("P", palette=Image.ADAPTIVE, colors=200), "TIFF")'#10 +
    '    save("pal16.tif", rgb.convert("P", palette=Image.ADAPTIVE, colors=16), "TIFF", bits=4)'#10 +
    '    save("cmyk.tif", rgb.convert("CMYK"), "TIFF", tol=2)'#10 +
    '    save("la.tif", rgba.convert("LA"), "TIFF")'#10 +
    '    le = b"".join((v * 257).to_bytes(2, "little") for v in g.tobytes())'#10 +
    '    be = b"".join((v * 257).to_bytes(2, "big") for v in g.tobytes())'#10 +
    '    save("i16.tif", Image.frombytes("I;16", g.size, le), "TIFF", ref=g)'#10 +
    '    save("i16b.tif", Image.frombytes("I;16B", g.size, be), "TIFF", ref=g)'#10 +
    '    save("multi.tif", rgb, "TIFF", compression="tiff_lzw", append_images=[rgba, g])'#10 +
    '    save("rgb.qoi", rgb, "QOI"); save("rgba.qoi", rgba, "QOI")'#10 +
    '    save("rgba.dds", rgba, "DDS"); save("rgb.dds", rgb, "DDS"); save("l.dds", g, "DDS")'#10 +
    '    save("dxt1.dds", rgb, "DDS", pixel_format="DXT1")'#10 +
    '    save("dxt3.dds", rgba, "DDS", pixel_format="DXT3")'#10 +
    '    save("dxt5.dds", rgba, "DDS", pixel_format="DXT5")'#10 +
    '    save("bw.xbm", g.convert("1"), "XBM", expect="inv")'#10 +
    '    save("rgb.sgi", rgb, "SGI"); save("rgba.sgi", rgba, "SGI"); save("l.bw", g, "SGI")'#10 +
    'else:'#10 +
    '    for line in open(os.path.join(d, "ours.txt")):'#10 +
    '        name, tol, pages, inv = line.strip().split("|"); tol = int(tol); pages = int(pages)'#10 +
    '        p = os.path.join(d, name)'#10 +
    '        try:'#10 +
    '            im = Image.open(p); im.load(); n = getattr(im, "n_frames", 1)'#10 +
    '            a = im.convert("RGBA"); r = rawread(p + ".raw")'#10 +
    '            if a.size != r.size: print("FAIL", name, "size", a.size, r.size); continue'#10 +
    '            bad = 0; first = ""; ab = a.tobytes(); rb = r.tobytes()'#10 +
    '            for i in range(0, len(ab), 4):'#10 +
    '                pa = list(ab[i:i + 4]); pr = rb[i:i + 4]'#10 +
    '                if inv == "1": pa = [255 - pa[0], 255 - pa[1], 255 - pa[2], pa[3]]'#10 +
    '                if pr[3] == 0 and pa[3] == 0: continue'#10 +
    '                if max(abs(pa[i] - pr[i]) for i in range(4)) > tol:'#10 +
    '                    bad += 1'#10 +
    '                    if not first: first = "%s vs %s" % (pa, pr)'#10 +
    '            if bad: print("FAIL", name, bad, "pixels differ, e.g. PIL", first)'#10 +
    '            elif n != pages: print("FAIL", name, "pages", n, "expected", pages)'#10 +
    '            else: print("OK", name)'#10 +
    '        except Exception as e: print("FAIL", name, "PIL error", e)'#10;

function RunPy(const Args: string; const OutFile: string): Integer;
begin
  try
    Result := ExecuteProcess('/bin/sh', ['-c', 'python3 -I ' + Args + ' > ' + OutFile + ' 2>&1']);
  except
    Result := -1;
  end;
end;

function ReadRaw(const FileName: string): TRaster;
var
  FS: TFileStream;
  W, H: Cardinal;
begin
  FS := TFileStream.Create(FileName, fmOpenRead);
  try
    FS.ReadBuffer(W, 4);
    FS.ReadBuffer(H, 4);
    Result := TRaster.Create(W, H);
    FS.ReadBuffer(Result.Scanline(0)^[0], W * H * 4);
  finally
    FS.Free;
  end;
  (* RGBA bytes -> BGRA pixels *)
  for W := 0 to Result.Width * Result.Height - 1 do
    with Result.Scanline(0)^[W] do
    begin
      H := R; R := B; B := H;
    end;
end;

procedure WriteRaw(R: TRaster; const FileName: string);
var
  FS: TFileStream;
  W: Cardinal;
  I: Integer;
  B: TBytes;
begin
  FS := TFileStream.Create(FileName, fmCreate);
  try
    W := R.Width; FS.WriteBuffer(W, 4);
    W := R.Height; FS.WriteBuffer(W, 4);
    SetLength(B, R.Width * R.Height * 4);
    for I := 0 to R.Width * R.Height - 1 do
    begin
      B[I * 4] := R.Data[I].R; B[I * 4 + 1] := R.Data[I].G;
      B[I * 4 + 2] := R.Data[I].B; B[I * 4 + 3] := R.Data[I].A;
    end;
    FS.WriteBuffer(B[0], Length(B));
  finally
    FS.Free;
  end;
end;

function SameIgnoringTransparent(A, B: TRaster; Tol: Integer; out Info: string): Boolean;
var
  I, Bad: Integer;
  P, Q: TPixel;
begin
  Info := '';
  if (A.Width <> B.Width) or (A.Height <> B.Height) then
  begin
    Info := Format('size %dx%d vs %dx%d', [A.Width, A.Height, B.Width, B.Height]);
    Exit(False);
  end;
  Bad := 0;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I]; Q := B.Data[I];
    if (P.A = 0) and (Q.A = 0) then Continue;
    if (Abs(P.R - Q.R) > Tol) or (Abs(P.G - Q.G) > Tol) or (Abs(P.B - Q.B) > Tol) or (Abs(P.A - Q.A) > Tol) then
    begin
      if Bad = 0 then Info := Format('px %d ours %s PIL %s', [I, PxStr(P), PxStr(Q)]);
      Inc(Bad);
    end;
  end;
  Result := Bad = 0;
end;

procedure TestPillow;
var
  SL, Parts, Ours: TStringList;
  I, Tol, Pages: Integer;
  Name, Expect, Info: string;
  D: TImgDocument;
  Ref, R: TRaster;
  FS: TFileStream;
  Loaded: Boolean;
  Obj: TImgObject;
  Doc: TImgDocument;

  procedure AddOurs(const FileName: string; Doc: TImgDocument; ATol, APages: Integer;
    MultiPage: Boolean = False; Comp: Integer = TiffCompLZW; Inverted: Boolean = False);
  var
    Flat: TRaster;
    FS2: TFileStream;
  begin
    FS2 := TFileStream.Create(WorkDir + FileName, fmCreate);
    try
      if ExtractFileExt(FileName) = '.tif' then SaveTiff(Doc, FS2, MultiPage, Comp)
      else SaveImageToStream(Doc, FS2, ExtractFileExt(FileName));
    finally
      FS2.Free;
    end;
    Flat := TRaster.Create(0, 0);
    try
      if MultiPage then Flat.Assign(Doc[0].Raster) else Doc.Composite(Flat, False);
      WriteRaw(Flat, WorkDir + FileName + '.raw');
    finally
      Flat.Free;
    end;
    Ours.Add(FileName + '|' + IntToStr(ATol) + '|' + IntToStr(APages) + '|' + IntToStr(Ord(Inverted)));
  end;

begin
  SL := TStringList.Create;
  Parts := TStringList.Create;
  Ours := TStringList.Create;
  try
    if RunPy('-c "import PIL"', WorkDir + 'py0.txt') <> 0 then
    begin
      WriteLn('SKIP: python3 with Pillow not available, no cross-checks');
      Exit;
    end;
    SL.Text := PyScript;
    SL.LineBreak := #10;
    SL.SaveToFile(WorkDir + 'xcheck.py');

    (* 1. Pillow writes, we read *)
    RunPy(WorkDir + 'xcheck.py gen ' + WorkDir, WorkDir + 'pygen.txt');
    SL.LoadFromFile(WorkDir + 'pygen.txt');
    if SL.Count > 0 then Write(SL.Text);
    SL.LoadFromFile(WorkDir + 'pil.txt');
    Check(SL.Count > 20, 'Pillow wrote its test files (' + IntToStr(SL.Count) + ')');
    Parts.Delimiter := '|';
    Parts.StrictDelimiter := True;
    for I := 0 to SL.Count - 1 do
    begin
      Parts.DelimitedText := SL[I];
      if Parts.Count < 4 then Continue;
      Name := Parts[0];
      Expect := Parts[1];
      Tol := StrToInt(Parts[2]);
      Pages := StrToInt(Parts[3]);
      if Expect = 'deflate' then
        if TiffDeflateSupported then Expect := 'ok' else Expect := 'fail';
      D := nil;
      Loaded := False;
      Info := '';
      FS := TFileStream.Create(WorkDir + Name, fmOpenRead);
      try
        try
          D := LoadImageFromStream(FS, ExtractFileExt(Name));
          Loaded := True;
        except
          on E: EImgFormat do Info := E.Message;
          on E: Exception do Info := 'NOT EImgFormat: ' + E.ClassName + ' ' + E.Message;
        end;
      finally
        FS.Free;
      end;
      if Expect = 'fail' then
      begin
        Check((not Loaded) and (Pos('NOT EImgFormat', Info) = 0), 'PIL ' + Name + ' rejected cleanly: ' + Info);
        D.Free;
        Continue;
      end;
      if not Loaded then
      begin
        Check(False, 'PIL ' + Name + ' load: ' + Info);
        Continue;
      end;
      try
        Ref := ReadRaw(WorkDir + Name + '.raw');
        try
          if Expect = 'inv' then
            for Tol := 0 to Ref.Width * Ref.Height - 1 do
              with Ref.Scanline(0)^[Tol] do
              begin
                R := 255 - R; G := 255 - G; B := 255 - B;
              end;
          Tol := StrToInt(Parts[2]);
          Loaded := SameIgnoringTransparent(D[0].Raster, Ref, Tol, Info);
          Check(Loaded, 'PIL->ours ' + Name + ' ' + Info);
          Check(D.Count = Pages, 'PIL->ours ' + Name + ' page count ' + IntToStr(D.Count));
        finally
          Ref.Free;
        end;
      finally
        D.Free;
      end;
    end;

    (* 2. we write, Pillow reads *)
    R := PatternRaster(41, 19, False);
    Doc := DocOf(R);
    AddOurs('o_rgb_none.tif', Doc, 0, 1, False, TiffCompNone);
    AddOurs('o_rgb_lzw.tif', Doc, 0, 1, False, TiffCompLZW);
    AddOurs('o_rgb_pack.tif', Doc, 0, 1, False, TiffCompPackBits);
    AddOurs('o_rgb_zip.tif', Doc, 0, 1, False, TiffCompDeflate);
    AddOurs('o_rgb.qoi', Doc, 0, 1);
    AddOurs('o_rgb.dds', Doc, 0, 1);
    AddOurs('o_rgb.sgi', Doc, 0, 1);
    AddOurs('o_rgb.ras', Doc, 0, 1);
    Doc.Free;
    R.Free;
    R := PatternRaster(41, 19, True);
    Doc := DocOf(R);
    AddOurs('o_rgba_lzw.tif', Doc, 0, 1, False, TiffCompLZW);
    AddOurs('o_rgba_none.tif', Doc, 0, 1, False, TiffCompNone);
    AddOurs('o_rgba_zip.tif', Doc, 0, 1, False, TiffCompDeflate);
    AddOurs('o_rgba.qoi', Doc, 0, 1);
    AddOurs('o_rgba.dds', Doc, 0, 1);
    AddOurs('o_rgba.sgi', Doc, 0, 1);
    Obj := TImgObject.Create('p2', 0, 0);
    Obj.Raster.Assign(R);
    Doc.AddObject(Obj);
    Obj := TImgObject.Create('p3', 0, 0);
    Obj.Raster.SetSize(5, 9);
    Doc.AddObject(Obj);
    AddOurs('o_multi.tif', Doc, 0, 3, True, TiffCompLZW);
    Doc.Free;
    R.Free;
    R := PaletteRaster(30, 12, 50);
    Doc := DocOf(R);
    AddOurs('o_pal1.xpm', Doc, 0, 1);
    Doc.Free;
    R.Free;
    R := PaletteRaster(30, 12, 300);
    Doc := DocOf(R);
    AddOurs('o_pal2.xpm', Doc, 0, 1);
    Doc.Free;
    R.Free;
    R := BWRaster(21, 10);
    Doc := DocOf(R);
    (* Pillow maps XBM 1-bits to white; X11 (and we) treat them as ink (black) *)
    AddOurs('o_bw.xbm', Doc, 0, 1, False, TiffCompLZW, True);
    Doc.Free;
    R.Free;
    Ours.LineBreak := #10;
    Ours.SaveToFile(WorkDir + 'ours.txt');
    RunPy(WorkDir + 'xcheck.py check ' + WorkDir, WorkDir + 'pycheck.txt');
    SL.LoadFromFile(WorkDir + 'pycheck.txt');
    Check(SL.Count >= Ours.Count, 'Pillow checked our files');
    for I := 0 to SL.Count - 1 do
      Check(Copy(SL[I], 1, 3) = 'OK ', 'ours->PIL ' + SL[I]);
  finally
    SL.Free;
    Parts.Free;
    Ours.Free;
  end;
end;

begin
  RandSeed := 20261229;
  WorkDir := '/tmp/fxt_fmtextra_work/';
  ForceDirectories(WorkDir);
  TestLZW;
  TestTiffRoundTrip;
  TestTiffHandMade;
  TestDDS;
  TestSimpleFormats;
  TestRegistry;
  TestFuzz;
  TestPillow;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
  begin
    WriteLn('FAIL');
    Halt(1);
  end;
  WriteLn('PASS');
end.
