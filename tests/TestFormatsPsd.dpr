program TestFormatsPsd;

(*
  FMXPaint - tests for ImgZlib, ImgPng, ImgPsd and ImgIco (console, FPC).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestFormatsPsd.dpr
  Exit code 1 when any check fails.

  Cross-checks: when python3 with PIL (and optionally psd-tools and
  ImageMagick's convert) is available, TestFormatsPsd_xcheck.py (next to
  this file) generates fixtures with those tools, which we load and compare,
  and verifies that files written by us open there with the same pixels.
  Working files go to /tmp/fxt_fmtpsd/x/ (override with FMX_TEST_OUT).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgZlib, ImgPng, ImgPsd, ImgIco, ImgLayers;

var
  Passed, Failed: Integer;
  OutDir: string;
  OursList: TStringList;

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

(* ---------------------------------------------------------------- helpers *)

function RandomRaster(W, H: Integer; WithAlpha: Boolean): TRaster;
var
  X, Y: Integer;
  A: Byte;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      if WithAlpha then A := Random(256) else A := 255;
      if WithAlpha and (X mod 7 = 0) then A := 0;
      if (X div 5 + Y) mod 3 = 0 then
        Result[X, Y] := MakePixel(200, 30, 90, A)
      else
        Result[X, Y] := MakePixel(Random(256), Random(256), Random(256), A);
    end;
end;

function PaletteRaster(W, H, NCol: Integer; WithAlpha: Boolean): TRaster;
var
  X, Y, I: Integer;
  Pal: array of TPixel;
begin
  SetLength(Pal, NCol);
  for I := 0 to NCol - 1 do
    if WithAlpha and (I mod 3 = 0) then
      Pal[I] := MakePixel(Random(256), Random(256), Random(256), Random(256))
    else
      Pal[I] := MakePixel(Random(256), Random(256), Random(256), 255);
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[X, Y] := Pal[(X * 7 + Y * 3 + Random(2)) mod NCol];
  (* make sure every colour is used *)
  for I := 0 to Min(NCol, W * H) - 1 do
    Result.Data[I] := Pal[I];
end;

(* number of differing pixels; channels may differ by Tol. Matted: colours
   recovered from a white matte (PSD merged image) lose precision as alpha
   shrinks, so their tolerance grows with 255/alpha. *)
function DiffCount(A, B: TRaster; Tol: Integer; IgnoreClearRGB: Boolean;
  Matted: Boolean = False): Integer;
var
  I, T: Integer;
  P, Q: TPixel;
begin
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(MaxInt);
  Result := 0;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    if IgnoreClearRGB and (P.A = 0) and (Q.A = 0) then Continue;
    T := Tol;
    if Matted and (Q.A > 0) and (Q.A < 255) then T := Tol + 255 div Q.A + 1;
    if (Abs(P.R - Q.R) > T) or (Abs(P.G - Q.G) > T) or (Abs(P.B - Q.B) > T) or
      (Abs(P.A - Q.A) > Tol) then Inc(Result);
  end;
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := DiffCount(A, B, 0, False) = 0;
end;

function StreamBytes(M: TMemoryStream): TBytes;
begin
  SetLength(Result, M.Size);
  if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
end;

function SaveDoc(Doc: TImgDocument; const Ext: string): TBytes;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SaveImageToStream(Doc, M, Ext);
    Result := StreamBytes(M);
  finally
    M.Free;
  end;
end;

function LoadDoc(const B: TBytes; const Ext: string): TImgDocument;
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

function DetectBytes(const B: TBytes): string;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    if Length(B) > 0 then M.WriteBuffer(B[0], Length(B));
    M.Position := 0;
    Result := DetectImageFormat(M);
  finally
    M.Free;
  end;
end;

function DocFrom(R: TRaster): TImgDocument;
begin
  Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
  Result[0].Raster.Assign(R);
end;

procedure SaveBytes(const B: TBytes; const FileName: string);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmCreate);
  try
    if Length(B) > 0 then F.WriteBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
end;

function LoadBytes(const FileName: string): TBytes;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

procedure PutI32(var B: TBytes; P, V: Integer);
begin
  B[P] := V and $FF;
  B[P + 1] := (V shr 8) and $FF;
  B[P + 2] := (V shr 16) and $FF;
  B[P + 3] := (V shr 24) and $FF;
end;

function GetI32(const B: TBytes; P: Integer): Integer;
begin
  Result := Integer(Cardinal(B[P]) or (Cardinal(B[P + 1]) shl 8) or (Cardinal(B[P + 2]) shl 16) or
    (Cardinal(B[P + 3]) shl 24));
end;

(* raw reference: i32 w, h, left, top, then RGBA *)
procedure WriteRaw(R: TRaster; Left, Top: Integer; const FileName: string);
var
  B: TBytes;
  I: Integer;
begin
  SetLength(B, 16 + R.Width * R.Height * 4);
  PutI32(B, 0, R.Width);
  PutI32(B, 4, R.Height);
  PutI32(B, 8, Left);
  PutI32(B, 12, Top);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    B[16 + I * 4] := R.Data[I].R;
    B[17 + I * 4] := R.Data[I].G;
    B[18 + I * 4] := R.Data[I].B;
    B[19 + I * 4] := R.Data[I].A;
  end;
  SaveBytes(B, FileName);
end;

function ReadRaw(const FileName: string; out Left, Top: Integer): TRaster;
var
  B: TBytes;
  I, W, H: Integer;
begin
  B := LoadBytes(FileName);
  W := GetI32(B, 0);
  H := GetI32(B, 4);
  Left := GetI32(B, 8);
  Top := GetI32(B, 12);
  Result := TRaster.Create(W, H);
  for I := 0 to W * H - 1 do
    Result.Data[I] := MakePixel(B[16 + I * 4], B[17 + I * 4], B[18 + I * 4], B[19 + I * 4]);
end;

(* Loads corrupt data: must give a document or EImgFormat, never anything
   else (range errors and AVs inside our code would surface as a wrapped
   message, so the message is inspected too). *)
function TryCorrupt(const B: TBytes; const Ext: string; out Msg: string): Boolean;
var
  Doc: TImgDocument;
begin
  Msg := '';
  Result := True;
  try
    Doc := LoadDoc(B, Ext);
    Doc.Free;
  except
    on E: EImgFormat do
    begin
      if (Pos('Range check', E.Message) > 0) or (Pos('Access violation', E.Message) > 0) or
        (Pos('Invalid pointer', E.Message) > 0) then
      begin
        Msg := E.Message;
        Result := False;
      end;
    end;
    on E: Exception do
    begin
      Msg := E.ClassName + ': ' + E.Message;
      Result := False;
    end;
  end;
end;

procedure FuzzFormat(const Good: TBytes; const Ext, Tag: string);
var
  I, K, N, P, Bad: Integer;
  B: TBytes;
  Msg, FirstMsg: string;
  Rejected: Integer;
  Doc: TImgDocument;
begin
  Bad := 0;
  FirstMsg := '';
  (* truncations *)
  Rejected := 0;
  N := Length(Good);
  I := 0;
  while I < N do
  begin
    B := Copy(Good, 0, I);
    if not TryCorrupt(B, Ext, Msg) then
    begin
      Inc(Bad);
      if FirstMsg = '' then FirstMsg := 'truncate ' + IntToStr(I) + ': ' + Msg;
    end;
    try
      Doc := LoadDoc(B, Ext);
      Doc.Free;
    except
      Inc(Rejected);
    end;
    if I < 200 then Inc(I, 1 + I div 16) else Inc(I, 1 + N div 150);
  end;
  Check(Rejected > 0, Tag + ': truncated files are rejected');
  (* random byte damage *)
  for K := 1 to 300 do
  begin
    B := Copy(Good, 0, N);
    for I := 1 to 1 + Random(6) do
    begin
      P := Random(N);
      case Random(4) of
        0: B[P] := Random(256);
        1: B[P] := $FF;
        2: B[P] := 0;
      else
        B[P] := B[P] xor (1 shl Random(8));
      end;
    end;
    if not TryCorrupt(B, Ext, Msg) then
    begin
      Inc(Bad);
      if FirstMsg = '' then FirstMsg := 'damage #' + IntToStr(K) + ': ' + Msg;
    end;
  end;
  (* garbage *)
  for K := 1 to 50 do
  begin
    SetLength(B, Random(300));
    for I := 0 to High(B) do B[I] := Random(256);
    if Length(B) > 8 then
      for I := 0 to 7 do B[I] := Good[I];
    if not TryCorrupt(B, Ext, Msg) then
    begin
      Inc(Bad);
      if FirstMsg = '' then FirstMsg := 'garbage: ' + Msg;
    end;
  end;
  Check(Bad = 0, Tag + ': corrupt input raises only EImgFormat (' + IntToStr(Bad) + ' bad; ' + FirstMsg + ')');
end;

procedure AddOurs(const FileName, Kind: string);
begin
  OursList.Add(FileName + '|' + Kind);
end;

(* ---------------------------------------------------------------- zlib *)

procedure TestZlib;
var
  Sizes: array[0..4] of Integer;
  Levels: array[0..3] of Integer;
  SI, LI, I, N: Integer;
  Data, Z, U: TBytes;
  Raw: Boolean;
  Ok: Boolean;
  Msg: string;
begin
  Sizes[0] := 0; Sizes[1] := 1; Sizes[2] := 1000; Sizes[3] := 70001; Sizes[4] := 400000;
  Levels[0] := 0; Levels[1] := 1; Levels[2] := 6; Levels[3] := 9;
  for SI := 0 to High(Sizes) do
  begin
    N := Sizes[SI];
    SetLength(Data, N);
    for I := 0 to N - 1 do
      if (I div 100) mod 2 = 0 then Data[I] := Random(256) else Data[I] := I mod 7;
    for LI := 0 to High(Levels) do
      for Raw := False to True do
      begin
        if Raw then Z := DeflateRaw(Data, Levels[LI]) else Z := ZCompress(Data, Levels[LI]);
        if Raw then U := InflateRaw(Z) else U := ZDecompress(Z);
        Ok := (Length(U) = N) and ((N = 0) or CompareMem(@U[0], @Data[0], N));
        if Raw then U := InflateRaw(Z, N) else U := ZDecompress(Z, N);
        Ok := Ok and (Length(U) = N) and ((N = 0) or CompareMem(@U[0], @Data[0], N));
        Check(Ok, Format('zlib round trip size %d level %d raw %s', [N, Levels[LI], BoolToStr(Raw, True)]));
      end;
  end;
  (* compression actually compresses *)
  SetLength(Data, 100000);
  for I := 0 to High(Data) do Data[I] := (I div 10) mod 5;
  Check(Length(ZCompress(Data, 9)) < 2000, 'zlib compresses repetitive data');
  Check((ZCompress(Data, 9)[0] = $78), 'zlib header byte');
  (* ExpectedSize smaller than the data: returns that many *)
  U := ZDecompress(ZCompress(Data, 6), 500);
  Check((Length(U) = 500) and CompareMem(@U[0], @Data[0], 500), 'zlib partial decompression');
  (* corrupt *)
  Z := ZCompress(Data, 6);
  Ok := False;
  try ZDecompress(Copy(Z, 0, Length(Z) div 2), Length(Data)); except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'zlib truncated with ExpectedSize -> EImgFormat');
  Ok := False;
  try ZDecompress(Copy(Z, 0, Length(Z) div 2)); except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'zlib truncated -> EImgFormat');
  Z[Length(Z) - 2] := Z[Length(Z) - 2] xor $55; (* Adler-32 *)
  Ok := False;
  try ZDecompress(Z); except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'zlib bad checksum -> EImgFormat');
  Ok := False;
  try ZDecompress(nil); except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'zlib empty input -> EImgFormat');
  SetLength(Z, 64);
  for I := 0 to High(Z) do Z[I] := Random(256);
  Ok := False;
  try ZDecompress(Z); except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'zlib garbage -> EImgFormat');
  Ok := True;
  for I := 1 to 200 do
  begin
    Z := DeflateRaw(Data, 6);
    Z[Random(Length(Z))] := Random(256);
    try
      InflateRaw(Z, Length(Data));
    except
      on E: EImgFormat do ;
      on E: Exception do
      begin
        Ok := False;
        Msg := E.ClassName + ' ' + E.Message;
      end;
    end;
  end;
  Check(Ok, 'raw inflate of damaged data raises only EImgFormat ' + Msg);
  (* data for python *)
  SetLength(Data, 50000);
  for I := 0 to High(Data) do Data[I] := (I * 13) mod 251;
  SaveBytes(Data, OutDir + 'ours_z.zlib.raw');
  SaveBytes(ZCompress(Data, 9), OutDir + 'ours_z.zlib');
  SaveBytes(Data, OutDir + 'ours_z.deflate.raw');
  SaveBytes(DeflateRaw(Data, 6), OutDir + 'ours_z.deflate');
  AddOurs('ours_z.zlib', 'zlib');
  AddOurs('ours_z.deflate', 'deflate');
end;

(* ---------------------------------------------------------------- PNG *)

function PngColorType(const B: TBytes): Integer;
begin
  Result := B[25];
end;

function PngDepth(const B: TBytes): Integer;
begin
  Result := B[24];
end;

procedure PngRoundTrip(R: TRaster; WantCT, WantDepth: Integer; const Tag: string);
var
  Doc, Back: TImgDocument;
  B: TBytes;
begin
  Doc := DocFrom(R);
  try
    B := SaveDoc(Doc, '.png');
    Check(PngColorType(B) = WantCT, Tag + ': colour type ' + IntToStr(PngColorType(B)) +
      ' (want ' + IntToStr(WantCT) + ')');
    if WantDepth > 0 then
      Check(PngDepth(B) = WantDepth, Tag + ': bit depth ' + IntToStr(PngDepth(B)));
    Back := LoadDoc(B, '.png');
    try
      Check((Back.Count = 1) and SameRaster(Back[0].Raster, R), Tag + ': exact round trip');
    finally
      Back.Free;
    end;
  finally
    Doc.Free;
  end;
end;

procedure TestPng;
var
  R, R2: TRaster;
  Doc, Back: TImgDocument;
  B, Rgba: TBytes;
  W, I: Integer;
  Ok: Boolean;
  DPI: Integer;
  M: TMemoryStream;
begin
  Check(CanLoadExt('.png') and CanSaveExt('.png'), 'png registered');
  R := RandomRaster(61, 37, True);
  PngRoundTrip(R, 6, 8, 'png rgba');
  R.Free;
  R := RandomRaster(64, 33, False);
  PngRoundTrip(R, 2, 8, 'png rgb opaque');
  R.Free;
  for W := 1 to 13 do
  begin
    R := PaletteRaster(W, 5, 2, False);
    PngRoundTrip(R, 3, 1, 'png 2 colours w=' + IntToStr(W));
    R.Free;
  end;
  R := PaletteRaster(13, 9, 4, True);
  PngRoundTrip(R, 3, 2, 'png 4 colours + alpha');
  R.Free;
  R := PaletteRaster(11, 7, 16, True);
  PngRoundTrip(R, 3, 4, 'png 16 colours + alpha');
  R.Free;
  R := PaletteRaster(40, 40, 200, True);
  PngRoundTrip(R, 3, 8, 'png 200 colours + alpha');
  (* the palette file is smaller than the same picture as RGBA *)
  B := EncodePNG(R, 96, 9);
  R2 := R.Clone;
  R2.Data[0] := MakePixel(1, 2, 3, 4); (* still <= 256 *)
  for I := 0 to 60 do R2.Data[40 * 20 + I] := MakePixel(I, 255 - I, I * 2, 128 + I);
  Rgba := EncodePNG(R2, 96, 9);
  Check(PngColorType(Rgba) = 6, 'png >256 colours falls back to RGBA');
  Check(Length(B) < Length(Rgba), Format('png palette file smaller (%d < %d)', [Length(B), Length(Rgba)]));
  R2.Free;
  R.Free;
  R := TRaster.Create(1, 1, MakePixel(9, 8, 7, 255));
  PngRoundTrip(R, 3, 1, 'png 1x1');
  R.Free;
  (* DPI *)
  R := RandomRaster(20, 10, False);
  Doc := DocFrom(R);
  Doc.DPI := 300;
  B := SaveDoc(Doc, '.png');
  Back := LoadDoc(B, '.png');
  Check(Back.DPI = 300, 'png pHYs DPI round trip (' + IntToStr(Back.DPI) + ')');
  Check(DetectBytes(B) = '.png', 'png detected');
  Back.Free;
  Doc.Free;
  R.Free;
  (* multi-object document saves the composite *)
  Doc := TImgDocument.Create(30, 20, clWhitePx);
  Doc.AddObject('top').Raster.Clear(MakePixel(255, 0, 0, 128));
  R := TRaster.Create(0, 0);
  Doc.Composite(R, False);
  Back := LoadDoc(SaveDoc(Doc, '.png'), '.png');
  Check(SameRaster(Back[0].Raster, R), 'png saves the composite');
  Back.Free;
  Doc.Free;
  R.Free;
  (* raster API *)
  R := RandomRaster(17, 3, True);
  M := TMemoryStream.Create;
  WritePNG(R, M, 72);
  M.Position := 0;
  R2 := ReadPNG(M, DPI);
  Check(SameRaster(R, R2) and (DPI = 72), 'png ReadPNG/WritePNG');
  R2.Free;
  M.Free;
  (* files for PIL *)
  WriteRaw(R, 0, 0, OutDir + 'ours_rgba.png.rgba');
  SaveBytes(EncodePNG(R, 96, 9), OutDir + 'ours_rgba.png');
  AddOurs('ours_rgba.png', 'png');
  R.Free;
  R := RandomRaster(33, 21, False);
  WriteRaw(R, 0, 0, OutDir + 'ours_rgb.png.rgba');
  SaveBytes(EncodePNG(R, 96, 9), OutDir + 'ours_rgb.png');
  AddOurs('ours_rgb.png', 'png');
  R.Free;
  R := PaletteRaster(29, 13, 37, True);
  WriteRaw(R, 0, 0, OutDir + 'ours_pal.png.rgba');
  SaveBytes(EncodePNG(R, 96, 9), OutDir + 'ours_pal.png');
  AddOurs('ours_pal.png', 'png');
  R.Free;
  R := PaletteRaster(13, 5, 3, True);
  WriteRaw(R, 0, 0, OutDir + 'ours_pal2.png.rgba');
  SaveBytes(EncodePNG(R, 96, 9), OutDir + 'ours_pal2.png');
  AddOurs('ours_pal2.png', 'png');
  R.Free;
  (* corrupt input *)
  R := RandomRaster(23, 19, True);
  B := EncodePNG(R, 96, 6);
  R.Free;
  FuzzFormat(B, '.png', 'png');
  (* CRC damage in IDAT *)
  B[Length(B) - 20] := B[Length(B) - 20] xor 1;
  Ok := False;
  try LoadDoc(B, '.png').Free; except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'png CRC error -> EImgFormat');
  (* huge claimed size, tiny data *)
  R := TRaster.Create(2, 2);
  B := EncodePNG(R, 0, 6);
  R.Free;
  B[16] := 0; B[17] := 0; B[18] := $75; B[19] := $30; (* width 30000 *)
  B[20] := 0; B[21] := 0; B[22] := $75; B[23] := $30;
  (* fix the IHDR CRC so only the size is wrong *)
  I := Integer(Crc32Update($FFFFFFFF, B, 12, 17) xor $FFFFFFFF);
  B[29] := (Cardinal(I) shr 24) and $FF; B[30] := (I shr 16) and $FF; B[31] := (I shr 8) and $FF; B[32] := I and $FF;
  Ok := False;
  try LoadDoc(B, '.png').Free; except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'png huge size with tiny data -> EImgFormat');
end;

(* ---------------------------------------------------------------- PSD *)

const
  UniName = 'Ebene '#$C3#$BC' '#$E6#$97#$A5#$E6#$9C#$AC; (* UTF-8: Ebene u-umlaut + 2 CJK *)

function BuildLayeredDoc: TImgDocument;
var
  O: TImgObject;
  M: TBlendMode;
  R: TRaster;
  K: Integer;
begin
  R := RandomRaster(50, 40, False);
  Result := DocFrom(R);
  R.Free;
  Result.DPI := 150;
  Result[0].Name := 'Background';
  O := TImgObject.Create(UniName, 0, 0);
  R := RandomRaster(20, 15, True);
  O.Raster.Assign(R);
  R.Free;
  O.Left := -5;
  O.Top := 30;
  O.Opacity := 128;
  O.Visible := False;
  O.BlendMode := bmMultiply;
  Result.ActiveIndex := Result.Count - 1;
  Result.AddObject(O);
  K := 0;
  for M := Low(TBlendMode) to High(TBlendMode) do
  begin
    if M = bmPassThrough then Continue; (* for groups only *)
    O := TImgObject.Create('Mode ' + BlendModeName(M), 0, 0);
    R := RandomRaster(3 + K, 2 + K mod 3, True);
    O.Raster.Assign(R);
    R.Free;
    O.Left := K * 4;
    O.Top := K * 3 - 2;
    O.Opacity := 255 - K * 10;
    O.BlendMode := M;
    Result.ActiveIndex := Result.Count - 1;
    Result.AddObject(O);
    Inc(K);
  end;
  Result.Modified := False;
end;

function SameObjects(A, B: TImgDocument; out Why: string): Boolean;
var
  I: Integer;
begin
  Why := '';
  Result := False;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then begin Why := 'size'; Exit; end;
  if A.Count <> B.Count then begin Why := 'count ' + IntToStr(B.Count); Exit; end;
  for I := 0 to A.Count - 1 do
  begin
    if A[I].Name <> B[I].Name then begin Why := 'name ' + IntToStr(I) + ' "' + B[I].Name + '"'; Exit; end;
    if (A[I].Left <> B[I].Left) or (A[I].Top <> B[I].Top) then begin Why := 'pos ' + IntToStr(I); Exit; end;
    if A[I].Opacity <> B[I].Opacity then begin Why := 'opacity ' + IntToStr(I); Exit; end;
    if A[I].Visible <> B[I].Visible then begin Why := 'visible ' + IntToStr(I); Exit; end;
    if A[I].BlendMode <> B[I].BlendMode then begin Why := 'blend ' + IntToStr(I); Exit; end;
    if not SameRaster(A[I].Raster, B[I].Raster) then begin Why := 'pixels ' + IntToStr(I); Exit; end;
  end;
  Result := True;
end;

procedure WriteMeta(Doc: TImgDocument; const FileName: string);
var
  L: TStringList;
  I: Integer;
  V: string;
begin
  L := TStringList.Create;
  try
    for I := 0 to Doc.Count - 1 do
    begin
      if Doc[I].Visible then V := '1' else V := '0';
      L.Add(Doc[I].Name + '|' + IntToStr(Doc[I].Left) + '|' + IntToStr(Doc[I].Top) + '|' +
        IntToStr(Doc[I].Opacity) + '|' + V + '|' + BlendToPsdKey(Doc[I].BlendMode));
      WriteRaw(Doc[I].Raster, Doc[I].Left, Doc[I].Top, FileName + '.L' + IntToStr(I) + '.rgba');
    end;
    L.SaveToFile(FileName + '.meta');
  finally
    L.Free;
  end;
end;

procedure TestPsd;
var
  Doc, Back: TImgDocument;
  B: TBytes;
  Why: string;
  R, C: TRaster;
  Ok: Boolean;
  M: TBlendMode;
begin
  Check(CanLoadExt('.psd') and CanSaveExt('.psd'), 'psd registered');
  for M := Low(TBlendMode) to High(TBlendMode) do
    Check(PsdKeyToBlend(BlendToPsdKey(M)) = M, 'psd blend key ' + BlendModeName(M));
  Check(PsdKeyToBlend('xxxx') = bmNormal, 'psd unknown blend -> normal');
  Doc := BuildLayeredDoc;
  try
    B := SaveDoc(Doc, '.psd');
    Check(DetectBytes(B) = '.psd', 'psd detected');
    Back := LoadDoc(B, '.psd');
    try
      Check(SameObjects(Doc, Back, Why), 'psd layered exact round trip ' + Why);
      Check(Back.DPI = 150, 'psd DPI round trip (' + IntToStr(Back.DPI) + ')');
      Check(not Back.Modified, 'psd loaded doc not modified');
    finally
      Back.Free;
    end;
    (* files for PIL / psd-tools *)
    SaveBytes(B, OutDir + 'ours_layers.psd');
    C := TRaster.Create(0, 0);
    Doc.Composite(C, False);
    WriteRaw(C, 0, 0, OutDir + 'ours_layers.psd.rgba');
    C.Free;
    WriteMeta(Doc, OutDir + 'ours_layers.psd');
    AddOurs('ours_layers.psd', 'psd');
    FuzzFormat(B, '.psd', 'psd');
  finally
    Doc.Free;
  end;
  (* single object, with transparency *)
  R := RandomRaster(31, 17, True);
  Doc := DocFrom(R);
  Doc[0].Name := 'Only';
  B := SaveDoc(Doc, '.psd');
  Back := LoadDoc(B, '.psd');
  Check(SameObjects(Doc, Back, Why), 'psd single object round trip ' + Why);
  Back.Free;
  SaveBytes(B, OutDir + 'ours_single.psd');
  WriteRaw(R, 0, 0, OutDir + 'ours_single.psd.rgba');
  WriteMeta(Doc, OutDir + 'ours_single.psd');
  AddOurs('ours_single.psd', 'psd');
  Doc.Free;
  R.Free;
  (* raster save goes through the registry too *)
  R := RandomRaster(8, 8, False);
  B := nil;
  try
    SaveRasterToFile(R, OutDir + 'ours_raster.psd');
    C := LoadRasterFromFile(OutDir + 'ours_raster.psd');
    Check(SameRaster(R, C), 'psd SaveRasterToFile/LoadRasterFromFile');
    C.Free;
  except
    on E: Exception do Check(False, 'psd raster API: ' + E.Message);
  end;
  R.Free;
  (* bad version / PSB *)
  Doc := BuildLayeredDoc;
  B := SaveDoc(Doc, '.psd');
  Doc.Free;
  B[5] := 2;
  Ok := False;
  try LoadDoc(B, '.psd').Free; except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'psd: a .psd body marked version 2 (PSB) is corrupt -> EImgFormat');
  B[5] := 1;
  (* huge size claimed *)
  B[14] := 0; B[15] := 0; B[16] := $75; B[17] := $30;
  B[18] := 0; B[19] := 0; B[20] := $75; B[21] := $30;
  Ok := False;
  try LoadDoc(B, '.psd').Free; except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'psd huge size -> EImgFormat');
end;

(* ------------------------------------------- PSD / PSB layer structure *)

(* groups (normal and pass through, nested, one collapsed), layer masks
   (default colours, disabled, unlinked, on a group) and clipping (onto a
   layer and onto a pass-through group) *)
function BuildStructuredDoc: TImgDocument;
var
  O: TImgObject;
  G: TImgGroup;
  V: TBytes;
  I: Integer;
begin
  Result := TImgDocument.Create(48, 40, clWhitePx);
  Result[0].Raster.Free;
  Result[0].Raster := RandomRaster(48, 40, False);
  O := TImgObject.Create('Base', 0, 0);
  O.Raster.Free;
  O.Raster := RandomRaster(30, 20, True);
  O.Left := 4;
  O.Top := 6;
  Result.AddObject(O);
  O := TImgObject.Create('Clipped', 0, 0);
  O.Raster.Free;
  O.Raster := RandomRaster(20, 30, True);
  O.Left := 10;
  O.Top := 2;
  O.BlendMode := bmMultiply;
  O.Clipped := True;
  Result.AddObject(O);
  O := TImgObject.Create('Inner', 0, 0);
  O.Raster.Free;
  O.Raster := RandomRaster(16, 16, True);
  O.Left := 20;
  O.Top := 18;
  O.BlendMode := bmScreen;
  O.Opacity := 180;
  SetLength(V, 16 * 12);
  for I := 0 to Length(V) - 1 do V[I] := (I * 7) and 255;
  O.LayerMask := MakeLayerMask(V, IntRect(22, 20, 38, 32), 255);
  Result.AddObject(O);
  O := TImgObject.Create('Masked off', 0, 0);
  O.Raster.Free;
  O.Raster := RandomRaster(12, 12, True);
  O.Left := 30;
  O.Top := 4;
  O.BlendMode := bmDifference;
  O.LayerMask := MakeLayerMask(V, IntRect(28, 4, 44, 16), 0);
  O.LayerMask.Enabled := False;
  O.LayerMask.Linked := False;
  Result.AddObject(O);
  (* 0 Background, 1 Base, 2 Clipped, 3 Inner, 4 Masked off *)
  GroupRange(Result, 3, 4, 'Inside');
  G := TImgGroup(Result[5]);
  G.BlendMode := bmNormal;
  G.Opacity := 200;
  G.Collapsed := True;
  G.LayerMask := MakeLayerMask(V, IntRect(0, 0, 16, 12), 255);
  GroupRange(Result, 3, 5, 'Outer');
  TImgGroup(Result[6]).BlendMode := bmPassThrough;
  O := TImgObject.Create('On the group', 0, 0);
  O.Raster.Free;
  O.Raster := RandomRaster(40, 30, True);
  O.Left := 2;
  O.Top := 2;
  O.BlendMode := bmOverlay;
  O.Clipped := True;
  Result.AddObject(O);
  (* 0 Background, 1 Base, 2 Clipped, 3 Inner, 4 Masked off, 5 Inside,
     6 Outer, 7 On the group *)
  Result.Modified := False;
end;

function StructureOf(D: TImgDocument): string;
var
  I: Integer;
  O: TImgObject;
  M: TLayerMask;
begin
  Result := '';
  for I := 0 to D.Count - 1 do
  begin
    O := D[I];
    Result := Result + Format('%s d%d g%d c%d %s %d', [O.Name, O.Depth, Ord(O.IsGroup), Ord(O.Clipped),
      BlendModeName(O.BlendMode), O.Opacity]);
    if O.IsGroup then Result := Result + Format(' col%d', [Ord(TImgGroup(O).Collapsed)]);
    M := O.LayerMask;
    if M <> nil then
      Result := Result + Format(' mask def%d en%d ln%d', [M.DefaultColor, Ord(M.Enabled), Ord(M.Linked)]);
    Result := Result + '; ';
  end;
end;

function MaskSame(A, B: TLayerMask): Boolean;
var
  X, Y: Integer;
begin
  Result := False;
  for Y := -2 to 41 do
    for X := -2 to 49 do
      if A.ValueAt(X, Y) <> B.ValueAt(X, Y) then Exit;
  Result := True;
end;

procedure TestPsdStructure;
var
  Doc, Back: TImgDocument;
  S: TMemoryStream;
  RA, RB: TRaster;
  I, Big: Integer;
  Ok: Boolean;
  Tag: string;
begin
  Doc := BuildStructuredDoc;
  try
    Check(Doc.HasLayerStructure, 'psd structure: test document has groups, masks and clipping');
    RA := TRaster.Create(0, 0);
    Doc.Composite(RA, False);
    for Big := 0 to 1 do
    begin
      if Big = 1 then Tag := 'psb' else Tag := 'psd';
      S := TMemoryStream.Create;
      try
        if Big = 1 then SavePsbToStream(Doc, S) else SavePsdToStream(Doc, S);
        Check((PByte(S.Memory)[5] = Big + 1), Tag + ' structure: header version ' + IntToStr(Big + 1));
        S.Position := 0;
        Back := LoadPsdFromStream(S);
        try
          Check(StructureOf(Back) = StructureOf(Doc), Tag + ' structure: groups, clipping, blend, opacity, masks kept' +
            #10'   want ' + StructureOf(Doc) + #10'   got  ' + StructureOf(Back));
          Ok := Back.Count = Doc.Count;
          if Ok then
            for I := 0 to Doc.Count - 1 do
            begin
              if Doc[I].IsGroup then Continue;
              if not SameRaster(Doc[I].Raster, Back[I].Raster) or (Doc[I].Left <> Back[I].Left) or
                (Doc[I].Top <> Back[I].Top) then Ok := False;
            end;
          Check(Ok, Tag + ' structure: object pixels and positions exact');
          Ok := Back.Count = Doc.Count;
          if Ok then
            for I := 0 to Doc.Count - 1 do
              if (Doc[I].LayerMask <> nil) and ((Back[I].LayerMask = nil) or
                not MaskSame(Doc[I].LayerMask, Back[I].LayerMask)) then Ok := False;
          Check(Ok, Tag + ' structure: mask values exact, inside and outside the mask rectangle');
          RB := TRaster.Create(0, 0);
          Back.Composite(RB, False);
          Check(SameRaster(RA, RB), Tag + ' structure: composite identical after the round trip');
          RB.Free;
        finally
          Back.Free;
        end;
      finally
        S.Free;
      end;
    end;
    RA.Free;
  finally
    Doc.Free;
  end;
end;

(* ---------------------------------------------------------------- ICO *)

procedure TestIco;
var
  R, C: TRaster;
  Doc, Back: TImgDocument;
  B: TBytes;
  I, HX, HY: Integer;
  L: TStringList;
  Ok: Boolean;
begin
  Check(CanLoadExt('.ico') and CanSaveExt('.ico') and CanLoadExt('.cur') and CanSaveExt('.cur'),
    'ico/cur registered');
  R := RandomRaster(48, 48, True);
  Doc := DocFrom(R);
  B := SaveDoc(Doc, '.ico');
  Check(DetectBytes(B) = '.ico', 'ico detected');
  Back := LoadDoc(B, '.ico');
  try
    Check(Back.Count = 4, 'ico 48x48 -> 4 sizes (' + IntToStr(Back.Count) + ')');
    Check((Back.Width = 48) and (Back.Height = 48), 'ico canvas is the largest size');
    Check(Back[0].Name = '48x48 32bpp', 'ico object name "' + Back[0].Name + '"');
    Check(Back[0].Visible and not Back[1].Visible, 'ico only the largest is visible');
    Check(SameRaster(Back[0].Raster, R), 'ico largest image exact');
    if Back.Count = 4 then
      Check((Back[1].Name = '32x32 32bpp') and (Back[2].Name = '24x24 32bpp') and
        (Back[3].Name = '16x16 32bpp'), 'ico sizes in descending order');
    (* files for PIL: sizes and their pixels as we read them *)
    SaveBytes(B, OutDir + 'ours.ico');
    L := TStringList.Create;
    for I := 0 to Back.Count - 1 do
    begin
      L.Add(IntToStr(Back[I].Raster.Width) + 'x' + IntToStr(Back[I].Raster.Height));
      WriteRaw(Back[I].Raster, 0, 0, OutDir + 'ours.ico.S' + IntToStr(Back[I].Raster.Width) + '.rgba');
    end;
    L.SaveToFile(OutDir + 'ours.ico.meta');
    L.Free;
    AddOurs('ours.ico', 'ico');
  finally
    Back.Free;
  end;
  FuzzFormat(B, '.ico', 'ico');
  Doc.Free;
  R.Free;
  (* big, non-square: all sizes up to 256, 256 stored as PNG *)
  R := RandomRaster(300, 260, True);
  Doc := DocFrom(R);
  B := SaveDoc(Doc, '.ico');
  Back := LoadDoc(B, '.ico');
  Check(Back.Count = 7, 'ico 300x260 -> 7 sizes (' + IntToStr(Back.Count) + ')');
  Check((Back.Width = 256) and (Back.Height = 256) and (Back[0].Name = '256x256 32bpp'),
    'ico 256 image ' + Back[0].Name);
  Ok := False;
  for I := 0 to Length(B) - 4 do
    if (B[I] = 137) and (B[I + 1] = 80) and (B[I + 2] = 78) and (B[I + 3] = 71) then Ok := True;
  Check(Ok, 'ico 256 entry stored as PNG');
  (* content is the downscaled picture: corners of the letterbox are clear *)
  Check(Back[0].Raster[128, 0].A = 0, 'ico letterbox transparent');
  Back.Free;
  Doc.Free;
  R.Free;
  (* tiny: single image of its own size *)
  R := RandomRaster(10, 12, True);
  Doc := DocFrom(R);
  Back := LoadDoc(SaveDoc(Doc, '.ico'), '.ico');
  Check((Back.Count = 1) and SameRaster(Back[0].Raster, R) and (Back[0].Name = '10x12 32bpp'),
    'ico small image kept as is');
  Back.Free;
  Doc.Free;
  R.Free;
  (* cursor with hotspot *)
  R := RandomRaster(32, 32, True);
  Doc := DocFrom(R);
  Doc[0].Name := 'Arrow hotspot 5,7';
  Check(FindHotspot(Doc, HX, HY) and (HX = 5) and (HY = 7), 'cur FindHotspot');
  B := SaveDoc(Doc, '.cur');
  Check(DetectBytes(B) = '.cur', 'cur detected');
  Back := LoadDoc(B, '.cur');
  Check((Back.Count = 3) and (Back[0].Name = '32x32 32bpp hotspot 5,7'), 'cur hotspot kept: ' + Back[0].Name);
  Check(SameRaster(Back[0].Raster, R), 'cur largest exact');
  (* saving the loaded cursor again keeps the hotspot *)
  C := nil;
  Doc.Free;
  Doc := LoadDoc(SaveDoc(Back, '.cur'), '.cur');
  Check(Doc[0].Name = '32x32 32bpp hotspot 5,7', 'cur hotspot survives a second save');
  Doc.Free;
  SaveBytes(B, OutDir + 'ours.cur');
  L := TStringList.Create;
  L.Add('32x32@5,7');
  L.Add('24x24@4,5');
  L.Add('16x16@2,4');
  L.SaveToFile(OutDir + 'ours.cur.meta');
  L.Free;
  AddOurs('ours.cur', 'cur');
  Back.Free;
  R.Free;
  C.Free;
  (* default hotspot *)
  R := RandomRaster(16, 16, False);
  Doc := DocFrom(R);
  Back := LoadDoc(SaveDoc(Doc, '.cur'), '.cur');
  Check(Back[0].Name = '16x16 32bpp hotspot 0,0', 'cur default hotspot: ' + Back[0].Name);
  Back.Free;
  Doc.Free;
  R.Free;
  (* bad directory *)
  R := RandomRaster(16, 16, False);
  Doc := DocFrom(R);
  B := SaveDoc(Doc, '.ico');
  Doc.Free;
  R.Free;
  PutI32(B, 18, $7FFFFFF0);
  Ok := False;
  try LoadDoc(B, '.ico').Free; except on E: EImgFormat do Ok := True; end;
  Check(Ok, 'ico bad offset -> EImgFormat');
end;

(* ---------------------------------------------------------------- cross-checks *)

function FindScript: string;
var
  C: array[0..4] of string;
  I: Integer;
begin
  C[0] := ExtractFilePath(ParamStr(0)) + 'TestFormatsPsd_xcheck.py';
  C[1] := GetCurrentDir + '/TestFormatsPsd_xcheck.py';
  C[2] := GetCurrentDir + '/tests/TestFormatsPsd_xcheck.py';
  C[3] := GetEnvironmentVariable('FMX_TESTS_DIR') + '/TestFormatsPsd_xcheck.py';
  C[4] := '/home/user/fmxpaint/tests/TestFormatsPsd_xcheck.py';
  for I := 0 to High(C) do
    if FileExists(C[I]) then Exit(C[I]);
  Result := '';
end;

function Python: string;
begin
  if FileExists('/usr/bin/python3') then Result := '/usr/bin/python3'
  else if FileExists('/usr/local/bin/python3') then Result := '/usr/local/bin/python3'
  else Result := '';
end;

function ParseMetaLine(const S: string; out Name: string; out L, T, Op, Vis: Integer;
  out Key: string): Boolean;
var
  Parts: TStringList;
begin
  Parts := TStringList.Create;
  try
    Parts.StrictDelimiter := True;
    Parts.Delimiter := '|';
    Parts.DelimitedText := S;
    Result := Parts.Count >= 6;
    if not Result then Exit;
    Name := Parts[0];
    L := StrToInt(Parts[1]);
    T := StrToInt(Parts[2]);
    Op := StrToInt(Parts[3]);
    Vis := StrToInt(Parts[4]);
    Key := Parts[5];
  finally
    Parts.Free;
  end;
end;

procedure CheckFixture(const FileName, Kind: string; Tol: Integer);
var
  Doc: TImgDocument;
  Ref, C: TRaster;
  L, T, Op, Vis, I, N: Integer;
  Meta: TStringList;
  Name, Key, Tag: string;
  Payload, Got: TBytes;
begin
  Tag := 'fixture ' + FileName;
  try
    if (Kind = 'zlib') or (Kind = 'deflate') then
    begin
      Payload := LoadBytes(OutDir + 'z_payload.bin');
      if Kind = 'zlib' then Got := ZDecompress(LoadBytes(OutDir + FileName))
      else Got := InflateRaw(LoadBytes(OutDir + FileName));
      Check((Length(Got) = Length(Payload)) and CompareMem(@Got[0], @Payload[0], Length(Got)),
        Tag + ': decodes python ' + Kind + ' data');
      Exit;
    end;
    Doc := LoadImageFile(OutDir + FileName);
    try
      if (Kind = 'flat') or (Kind = 'flatm') then
      begin
        Ref := ReadRaw(OutDir + FileName + '.rgba', L, T);
        C := TRaster.Create(0, 0);
        Doc.Composite(C, False);
        N := DiffCount(C, Ref, Tol, True, Kind = 'flatm');
        Check(N = 0, Tag + Format(': matches reference (%d px differ, %dx%d vs %dx%d)',
          [N, C.Width, C.Height, Ref.Width, Ref.Height]));
        C.Free;
        Ref.Free;
      end
      else
      begin
        Meta := TStringList.Create;
        try
          Meta.LoadFromFile(OutDir + FileName + '.meta');
          for I := Meta.Count - 1 downto 0 do
            if Trim(Meta[I]) = '' then Meta.Delete(I);
          (* groups are compared through their children, layer masks as alpha *)
          for I := Doc.Count - 1 downto 0 do
            if Doc[I].IsGroup then Doc.ExtractObjectAt(I).Free
            else if Doc[I].LayerMask <> nil then ApplyLayerMask(Doc, I);
          Check(Doc.Count = Meta.Count, Tag + Format(': %d objects (want %d)', [Doc.Count, Meta.Count]));
          for I := 0 to Min(Doc.Count, Meta.Count) - 1 do
          begin
            if not ParseMetaLine(Meta[I], Name, L, T, Op, Vis, Key) then Continue;
            if Name <> '*' then
              Check(Doc[I].Name = Name, Tag + Format(': object %d name "%s" (want "%s")', [I, Doc[I].Name, Name]));
            Check((Doc[I].Left = L) and (Doc[I].Top = T), Tag + Format(': object %d at %d,%d (want %d,%d)',
              [I, Doc[I].Left, Doc[I].Top, L, T]));
            Check(Doc[I].Opacity = Op, Tag + Format(': object %d opacity %d (want %d)', [I, Doc[I].Opacity, Op]));
            Check(Doc[I].Visible = (Vis <> 0), Tag + Format(': object %d visibility', [I]));
            Check(BlendToPsdKey(Doc[I].BlendMode) = BlendToPsdKey(PsdKeyToBlend(Key)),
              Tag + Format(': object %d blend', [I]));
            Ref := ReadRaw(OutDir + FileName + '.L' + IntToStr(I) + '.rgba', L, T);
            N := DiffCount(Doc[I].Raster, Ref, Tol, True);
            Check(N = 0, Tag + Format(': object %d pixels (%d differ, %dx%d vs %dx%d)',
              [I, N, Doc[I].Raster.Width, Doc[I].Raster.Height, Ref.Width, Ref.Height]));
            Ref.Free;
          end;
        finally
          Meta.Free;
        end;
      end;
    finally
      Doc.Free;
    end;
  except
    on E: Exception do Check(False, Tag + ': ' + E.ClassName + ': ' + E.Message);
  end;
end;

procedure CrossChecks;
var
  Script, Py: string;
  Code, I, P1, P2: Integer;
  L: TStringList;
  Line: string;
begin
  Script := FindScript;
  Py := Python;
  if (Script = '') or (Py = '') then
  begin
    WriteLn('SKIP: cross-checks (python3 or TestFormatsPsd_xcheck.py not found)');
    Exit;
  end;
  if ExecuteProcess(Py, ['-c', 'import PIL']) <> 0 then
  begin
    WriteLn('SKIP: cross-checks (PIL not installed)');
    Exit;
  end;
  if ExecuteProcess(Py, ['-c', 'import psd_tools']) <> 0 then
    WriteLn('NOTE: psd-tools not installed, its checks are skipped');
  (* fixtures made by other tools, read by us *)
  Code := ExecuteProcess(Py, [Script, 'gen', OutDir]);
  Check(Code = 0, 'xcheck gen ran');
  if FileExists(OutDir + 'fixtures.txt') then
  begin
    L := TStringList.Create;
    try
      L.LoadFromFile(OutDir + 'fixtures.txt');
      WriteLn('cross-check: ', L.Count, ' fixtures from PIL/ImageMagick/psd-tools');
      for I := 0 to L.Count - 1 do
      begin
        Line := Trim(L[I]);
        if Line = '' then Continue;
        P1 := Pos('|', Line);
        P2 := P1 + Pos('|', Copy(Line, P1 + 1, MaxInt));
        CheckFixture(Copy(Line, 1, P1 - 1), Copy(Line, P1 + 1, P2 - P1 - 1),
          StrToIntDef(Copy(Line, P2 + 1, MaxInt), 0));
      end;
    finally
      L.Free;
    end;
  end;
  (* our files, read by PIL / psd-tools / python zlib *)
  OursList.SaveToFile(OutDir + 'ours.txt');
  Code := ExecuteProcess(Py, [Script, 'check', OutDir]);
  Check(Code = 0, 'xcheck: our files open correctly in PIL/psd-tools/zlib (see FAIL lines above)');
end;

begin
  Randomize;
  RandSeed := 12345;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := '/tmp/fxt_fmtpsd/x/';
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  OursList := TStringList.Create;
  try
    Check(RegisteredFormatCount >= 4, 'formats registered');
    TestZlib;
    TestPng;
    TestPsd;
    TestPsdStructure;
    TestIco;
    CrossChecks;
  except
    on E: Exception do Check(False, 'unexpected ' + E.ClassName + ': ' + E.Message);
  end;
  OursList.Free;
  WriteLn(Format('TestFormatsPsd: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
