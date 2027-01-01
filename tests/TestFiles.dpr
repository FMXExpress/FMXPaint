program TestFiles;

(*
  FMXPaint - file format tests (console).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestFiles.dpr
  Exit code 1 when any check fails.

  Optional: if /tmp/lumbuild_c/ext/ exists, every <name>.<ext> in it that
  has a <name>.ref.ppm sibling is loaded and compared (RGB) with that
  reference. Those fixtures are produced by an external tool (e.g. PIL).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgFile;

const
  OutDir = '/tmp/lumbuild_c/';

var
  Passed, Failed: Integer;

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
      (* mix of runs and noise so RLE paths get exercised *)
      if (X div 5 + Y) mod 3 = 0 then
        Result[X, Y] := MakePixel(200, 30, 90, A)
      else
        Result[X, Y] := MakePixel(Random(256), Random(256), Random(256), A);
    end;
end;

function RastersEqual(A, B: TRaster; CompareAlpha: Boolean): Boolean;
var
  X, Y: Integer;
  P, Q: TPixel;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A[X, Y]; Q := B[X, Y];
      if (P.R <> Q.R) or (P.G <> Q.G) or (P.B <> Q.B) or (CompareAlpha and (P.A <> Q.A)) then
        Exit(False);
    end;
end;

function MaxChannelDiff(A, B: TRaster): Integer;
var
  X, Y: Integer;
  P, Q: TPixel;
begin
  Result := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A[X, Y]; Q := B[X, Y];
      Result := Max(Result, Abs(P.R - Q.R));
      Result := Max(Result, Abs(P.G - Q.G));
      Result := Max(Result, Abs(P.B - Q.B));
    end;
end;

function MeanChannelDiff(A, B: TRaster): Double;
var
  X, Y: Integer;
  P, Q: TPixel;
  Sum: Int64;
begin
  Sum := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A[X, Y]; Q := B[X, Y];
      Inc(Sum, Abs(P.R - Q.R) + Abs(P.G - Q.G) + Abs(P.B - Q.B));
    end;
  Result := Sum / Max(1, 3 * A.Width * A.Height);
end;

(* writes each char as one byte (code page independent) *)
procedure WS(M: TStream; const A: string);
var
  B: TBytes;
  I: Integer;
begin
  SetLength(B, Length(A));
  for I := 1 to Length(A) do B[I - 1] := Byte(Ord(A[I]));
  if Length(B) > 0 then M.WriteBuffer(B[0], Length(B));
end;

function StreamBytes(M: TMemoryStream): TBytes;
begin
  Result := nil;
  SetLength(Result, M.Size);
  if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
end;

function BytesStream(const B: TBytes; Len: Integer): TMemoryStream;
begin
  Result := TMemoryStream.Create;
  if Len > 0 then Result.WriteBuffer(B[0], Len);
  Result.Position := 0;
end;

(* ---------- 1. native round trip ---------- *)

function BuildDoc: TImgDocument;
var
  X, Y: Integer;
  O: TImgObject;
begin
  Result := TImgDocument.Create(40, 30, clWhitePx);
  for Y := 0 to 29 do
    for X := 0 to 39 do
      Result[0].Raster[X, Y] := MakePixel(X * 6, Y * 8, 128);
  Result.DPI := 300;
  O := TImgObject.Create('Red square', 10, 10);
  O.Raster.Clear(MakePixel(255, 0, 0, 255));
  O.Left := 5; O.Top := 3;
  O.Opacity := 128;
  O.BlendMode := bmMultiply;
  Result.ActiveIndex := Result.Count - 1;
  Result.AddObject(O);
  O := TImgObject.Create('Ünïcødé ✓ name', 17, 9);
  for Y := 0 to 8 do
    for X := 0 to 16 do
      O.Raster[X, Y] := MakePixel(X * 15, 255 - Y * 20, (X * Y) and 255, (X * 37 + Y * 11) and 255);
  O.Left := -4; O.Top := 20;
  O.Opacity := 200;
  O.Visible := False;
  O.Locked := True;
  O.BlendMode := bmScreen;
  Result.ActiveIndex := Result.Count - 1;
  Result.AddObject(O);
  (* elliptical soft selection *)
  for Y := 0 to 29 do
    for X := 0 to 39 do
      if Sqr(X - 20) / 225 + Sqr(Y - 15) / 100 < 1 then
        Result.Mask[X, Y] := 255 - Abs(X - 20) * 5;
  Result.ActiveIndex := 1;
end;

function DocsEqual(A, B: TImgDocument): Boolean;
var
  I, X, Y: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and (A.Count = B.Count) and
    (A.DPI = B.DPI) and (A.ActiveIndex = B.ActiveIndex);
  if not Result then Exit;
  for I := 0 to A.Count - 1 do
  begin
    if (A[I].Name <> B[I].Name) or (A[I].Left <> B[I].Left) or (A[I].Top <> B[I].Top) or
      (A[I].Opacity <> B[I].Opacity) or (A[I].Visible <> B[I].Visible) or
      (A[I].Locked <> B[I].Locked) or (A[I].BlendMode <> B[I].BlendMode) then
    begin
      WriteLn('  object ', I, ' properties differ');
      Exit(False);
    end;
    if not RastersEqual(A[I].Raster, B[I].Raster, True) then
    begin
      WriteLn('  object ', I, ' pixels differ');
      Exit(False);
    end;
  end;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
      if A.Mask[X, Y] <> B.Mask[X, Y] then
      begin
        WriteLn('  mask differs');
        Exit(False);
      end;
end;

procedure TestNative;
var
  Doc, Doc2: TImgDocument;
  M: TMemoryStream;
begin
  Doc := BuildDoc;
  M := TMemoryStream.Create;
  try
    SaveNativeToStream(Doc, M);
    M.Position := 0;
    Doc2 := LoadNativeFromStream(M);
    try
      Check(DocsEqual(Doc, Doc2), 'LMI stream round trip exact');
      Check(not Doc2.Modified, 'LMI loaded doc not modified');
    finally
      Doc2.Free;
    end;
    SaveImageFile(Doc, OutDir + 'test.fxp');
    Doc2 := LoadImageFile(OutDir + 'test.fxp');
    try
      Check(DocsEqual(Doc, Doc2), 'LMI file round trip exact');
      Check(Doc2.FileName = OutDir + 'test.fxp', 'LMI FileName set');
    finally
      Doc2.Free;
    end;
    (* an unknown chunk inserted before END must be skipped *)
    M.Size := M.Size - 8; (* drop 'END ' chunk *)
    M.Position := M.Size;
    WS(M, 'ZZZZ');
    WS(M, #5#0#0#0'hello');
    WS(M, 'END '#0#0#0#0);
    M.Position := 0;
    Doc2 := LoadNativeFromStream(M);
    try
      Check(DocsEqual(Doc, Doc2), 'LMI unknown chunk skipped');
    finally
      Doc2.Free;
    end;
  finally
    M.Free;
    Doc.Free;
  end;
end;

(* ---------- 2. flat format round trips ---------- *)

procedure RoundTrip(R: TRaster; const Ext: string; CompareAlpha: Boolean; const Name: string);
var
  M: TMemoryStream;
  R2: TRaster;
begin
  M := TMemoryStream.Create;
  try
    SaveRasterToStream(R, M, Ext);
    M.Position := 0;
    R2 := LoadRasterFromStream(M, Ext);
    try
      Check(RastersEqual(R, R2, CompareAlpha), Name);
      if not CompareAlpha then
        Check((R2.Width * R2.Height = 0) or (R2[0, 0].A = 255), Name + ' (opaque result)');
    finally
      R2.Free;
    end;
  finally
    M.Free;
  end;
end;

procedure TestFlat;
var
  RA, RO, R2: TRaster;
  M: TMemoryStream;
  Doc: TImgDocument;
  Hdr: TBytes;
  I: Integer;
begin
  RA := RandomRaster(37, 23, True);
  RO := RandomRaster(37, 23, False);
  try
    RoundTrip(RA, '.bmp', True, 'BMP 32-bit alpha round trip');
    RoundTrip(RO, '.bmp', True, 'BMP 24-bit round trip');
    RoundTrip(RA, '.tga', True, 'TGA 32-bit RLE alpha round trip');
    RoundTrip(RO, '.tga', True, 'TGA 24-bit RLE round trip');
    RoundTrip(RA, '.pcx', False, 'PCX 24-bit RGB round trip');
    RoundTrip(RO, '.pcx', True, 'PCX 24-bit opaque round trip');
    RoundTrip(RA, '.ppm', False, 'PPM P6 RGB round trip');
    RoundTrip(RA, '.fxp', True, 'LMI raster round trip');

    (* uncompressed TGA *)
    M := TMemoryStream.Create;
    try
      WriteTGA(RA, M, False);
      M.Position := 0;
      R2 := ReadTGA(M);
      Check(RastersEqual(RA, R2, True), 'TGA uncompressed round trip');
      R2.Free;
    finally
      M.Free;
    end;

    (* even/odd widths, 1x1 *)
    for I := 1 to 4 do
    begin
      R2 := RandomRaster(I, 3, True);
      RoundTrip(R2, '.bmp', True, 'BMP width ' + IntToStr(I));
      RoundTrip(R2, '.tga', True, 'TGA width ' + IntToStr(I));
      RoundTrip(R2, '.pcx', False, 'PCX width ' + IntToStr(I));
      RoundTrip(R2, '.ppm', False, 'PPM width ' + IntToStr(I));
      R2.Free;
    end;

    (* grey / bitmap *)
    M := TMemoryStream.Create;
    try
      SaveRasterToStream(RO, M, '.pgm');
      M.Position := 0;
      R2 := LoadRasterFromStream(M, '.pgm');
      Check((R2.Width = 37) and (R2[3, 4].R = Luminance(RO[3, 4])) and (R2[3, 4].G = R2[3, 4].R),
        'PGM P5 grey round trip');
      R2.Free;
      M.Clear;
      SaveRasterToStream(RO, M, '.pbm');
      M.Position := 0;
      R2 := LoadRasterFromStream(M, '.pbm');
      Check((R2.Width = 37) and ((R2[5, 6].R = 0) = (Luminance(RO[5, 6]) < 128)), 'PBM P4 round trip');
      R2.Free;
    finally
      M.Free;
    end;

    (* DPI via documents *)
    Doc := TImgDocument.Create(8, 8, clWhitePx);
    try
      Doc.DPI := 150;
      SaveImageFile(Doc, OutDir + 'dpi.bmp');
    finally
      Doc.Free;
    end;
    Doc := LoadImageFile(OutDir + 'dpi.bmp');
    Check(Doc.DPI = 150, 'BMP DPI round trip');
    Doc.Free;
  finally
    RA.Free;
    RO.Free;
  end;

  (* ASCII PNM variants *)
  M := TMemoryStream.Create;
  try
    WS(M, 'P1 # comment'#10'3 2'#10'010'#10'1 0 1');
    M.Position := 0;
    R2 := ReadPNM(M);
    Check((R2.Width = 3) and (R2[1, 0].R = 0) and (R2[0, 0].R = 255) and (R2[2, 1].R = 0), 'PNM P1 ascii');
    R2.Free;
    M.Clear;
    WS(M, 'P3'#10'2 1'#10'15'#10'15 0 0  0 15 7');
    M.Position := 0;
    R2 := ReadPNM(M);
    Check((R2.Width = 2) and (R2[0, 0].R = 255) and (R2[1, 0].G = 255) and (R2[1, 0].B = 119), 'PNM P3 ascii maxval 15');
    R2.Free;
    M.Clear;
    WS(M, 'P2 2 1 65535 65535 0');
    M.Position := 0;
    R2 := ReadPNM(M);
    Check((R2[0, 0].R = 255) and (R2[1, 0].R = 0), 'PNM P2 16-bit');
    R2.Free;
    M.Clear;
    WS(M, 'P6 1 1 65535 '#$FF#$FF#$80#$00#$00#$00);
    M.Position := 0;
    R2 := ReadPNM(M);
    Check((R2[0, 0].R = 255) and (R2[0, 0].G = 128) and (R2[0, 0].B = 0), 'PNM P6 16-bit');
    R2.Free;
  finally
    M.Free;
  end;

  (* hand-made 8-bit paletted BMP and RLE8 BMP: 4x2, palette 0=red 1=green 2=blue *)
  M := TMemoryStream.Create;
  try
    SetLength(Hdr, 0);
    (* BITMAPFILEHEADER + INFOHEADER + 3-colour palette *)
    WS(M, 'BM');
    WS(M, #0#0#0#0 + #0#0#0#0 + #66#0#0#0);
    WS(M, #40#0#0#0 + #4#0#0#0 + #2#0#0#0 + #1#0 + #8#0 + #0#0#0#0 +
      #0#0#0#0 + #0#0#0#0 + #0#0#0#0 + #3#0#0#0 + #0#0#0#0);
    WS(M, #0#0#255#0 + #0#255#0#0 + #255#0#0#0);
    (* bottom row first: row1 = 2 2 2 2, row0 = 0 1 2 0 *)
    WS(M, #2#2#2#2 + #0#1#2#0);
    M.Position := 0;
    R2 := LoadRasterFromStream(M, '.bmp');
    Check((R2.Width = 4) and (R2.Height = 2) and (R2[0, 0].R = 255) and (R2[1, 0].G = 255) and
      (R2[2, 0].B = 255) and (R2[3, 1].B = 255) and (R2[0, 1].B = 255), 'BMP 8-bit paletted');
    R2.Free;
    (* same as RLE8 *)
    M.Clear;
    WS(M, 'BM');
    WS(M, #0#0#0#0 + #0#0#0#0 + #66#0#0#0);
    WS(M, #40#0#0#0 + #4#0#0#0 + #2#0#0#0 + #1#0 + #8#0 + #1#0#0#0 +
      #0#0#0#0 + #0#0#0#0 + #0#0#0#0 + #3#0#0#0 + #0#0#0#0);
    WS(M, #0#0#255#0 + #0#255#0#0 + #255#0#0#0);
    (* row 0 (bottom): run 4 x idx2; EOL; row 1: absolute 0 1 2 then run 1 x 0; EOB *)
    WS(M, #4#2 + #0#0 + #0#3#0#1#2#0 + #1#0 + #0#1);
    M.Position := 0;
    R2 := LoadRasterFromStream(M, '.bmp');
    Check((R2.Width = 4) and (R2[0, 0].R = 255) and (R2[1, 0].G = 255) and (R2[2, 0].B = 255) and
      (R2[3, 0].R = 255) and (R2[0, 1].B = 255) and (R2[3, 1].B = 255), 'BMP RLE8');
    R2.Free;
  finally
    M.Free;
  end;
end;

(* ---------- 3. GIF ---------- *)

procedure TestGif;
var
  Doc: TImgDocument;
  O: TImgObject;
  Anim, Anim2: TGifAnimation;
  M: TMemoryStream;
  Expected, R, R2: TRaster;
  I, X, Y, N, K: Integer;
  Pal16: array[0..15] of TPixel;
  Doc2: TImgDocument;
  Ok: Boolean;
begin
  (* 4-frame animation: gradient background + 3 objects *)
  Doc := TImgDocument.Create(64, 48, clWhitePx);
  try
    for Y := 0 to 47 do
      for X := 0 to 63 do
        Doc[0].Raster[X, Y] := MakePixel(X * 4, Y * 5, 255 - X * 2);
    for I := 1 to 3 do
    begin
      O := TImgObject.Create('Obj ' + IntToStr(I), 16, 16);
      O.Raster.Clear(MakePixel(255 * Ord(I = 1), 255 * Ord(I = 2), 255 * Ord(I = 3)));
      O.Left := I * 12; O.Top := I * 8;
      Doc.ActiveIndex := Doc.Count - 1;
      Doc.AddObject(O);
    end;
    Anim := AnimationFromObjects(Doc, 150, True);
    try
      Check(Anim.FrameCount = 4, 'AnimationFromObjects gives 4 frames');
      Check(not Anim.Transparent, 'opaque animation not transparent');
      Anim.LoopCount := 0;
      M := TMemoryStream.Create;
      try
        Anim.SaveToStream(M);
        M.SaveToFile(OutDir + 'sample.gif');
        M.Position := 0;
        Anim2 := TGifAnimation.Create;
        try
          Anim2.LoadFromStream(M);
          Check((Anim2.Width = 64) and (Anim2.Height = 48), 'GIF canvas size');
          Check(Anim2.FrameCount = 4, 'GIF frame count 4');
          Check(Anim2.LoopCount = 0, 'GIF loop forever');
          Check(Anim2.Frame(2).DelayMs = 150, 'GIF delay 150ms');
          for I := 0 to Min(3, Anim2.FrameCount - 1) do
          begin
            R := Anim.Frame(I).Raster;
            R2 := Anim2.Frame(I).Raster;
            Check((R2.Width = 64) and (R2.Height = 48), 'GIF frame size ' + IntToStr(I));
            Check(MeanChannelDiff(R, R2) < 6, Format('GIF frame %d approx colours (mean %.2f)', [I, MeanChannelDiff(R, R2)]));
            Check(MaxChannelDiff(R, R2) < 80, Format('GIF frame %d max diff %d', [I, MaxChannelDiff(R, R2)]));
            (* the solid object colour should be close to exact *)
            if I > 0 then
            begin
              Expected := R;
              Check(Abs(R2[I * 12 + 8, I * 8 + 8].R - Expected[I * 12 + 8, I * 8 + 8].R) < 16, 'GIF object colour ' + IntToStr(I));
            end;
          end;
        finally
          Anim2.Free;
        end;
      finally
        M.Free;
      end;
    finally
      Anim.Free;
    end;

    (* load GIF as document: frames become objects *)
    Doc2 := LoadImageFile(OutDir + 'sample.gif');
    try
      Check(Doc2.Count = 4, 'GIF doc has 4 objects');
      Check((Doc2[0].Name = 'Frame 1') and (Doc2[3].Name = 'Frame 4'), 'GIF object names');
      Check(Doc2[0].Visible and not Doc2[1].Visible and not Doc2[3].Visible, 'GIF only frame 1 visible');
    finally
      Doc2.Free;
    end;

    (* transparent animation: objects alone *)
    Anim := AnimationFromObjects(Doc, 100, False);
    try
      Check(Anim.FrameCount = 4, 'AnimationFromObjects (no bg) 4 frames');
      Check(Anim.Transparent, 'object-only frames are transparent');
      M := TMemoryStream.Create;
      try
        Anim.SaveToStream(M);
        M.Position := 0;
        Anim2 := TGifAnimation.Create;
        try
          Anim2.LoadFromStream(M);
          Check(Anim2.FrameCount = 4, 'transparent GIF frame count');
          Check(Anim2.Transparent, 'transparent GIF flag');
          R2 := Anim2.Frame(2).Raster;
          Check((R2[0, 0].A = 0) and (R2[2 * 12 + 3, 2 * 8 + 3].A = 255) and
            (R2[2 * 12 + 3, 2 * 8 + 3].G = 255) and (R2[12 + 3, 8 + 3].A = 0),
            'transparent GIF frame pixels (disposal works)');
        finally
          Anim2.Free;
        end;
      finally
        M.Free;
      end;
    finally
      Anim.Free;
    end;

    (* sample.bmp with alpha: object-only composite of the doc *)
    R := TRaster.Create(0, 0);
    try
      Doc[0].Visible := False;
      Doc.Composite(R);
      SaveRasterToFile(R, OutDir + 'sample.bmp');
      R2 := LoadRasterFromFile(OutDir + 'sample.bmp');
      Check(RastersEqual(R, R2, True), 'sample.bmp round trip');
      R2.Free;
    finally
      R.Free;
    end;
  finally
    Doc.Free;
  end;

  (* a 16-colour image must survive exactly *)
  for I := 0 to 15 do Pal16[I] := MakePixel(Random(256), Random(256), Random(256));
  R := TRaster.Create(50, 40);
  try
    for Y := 0 to 39 do
      for X := 0 to 49 do
        if (X + Y) mod 7 < 3 then R[X, Y] := Pal16[(X div 6) mod 16]
        else R[X, Y] := Pal16[Random(16)];
    RoundTrip(R, '.gif', True, 'GIF 16-colour exact round trip');
    Doc2 := TImgDocument.Create(50, 40, clWhitePx);
    try
      Doc2[0].Raster.Assign(R);
      SaveImageFile(Doc2, OutDir + 'c16.gif');
    finally
      Doc2.Free;
    end;
    Doc2 := LoadImageFile(OutDir + 'c16.gif');
    try
      Check((Doc2.Count = 1) and RastersEqual(R, Doc2[0].Raster, True), 'GIF 16-colour via SaveImageFile/LoadImageFile');
    finally
      Doc2.Free;
    end;
  finally
    R.Free;
  end;

  (* exact round trips for every palette size and LZW table resets *)
  Ok := True;
  for N := 1 to 256 do
  begin
    if (N > 20) and (N mod 17 <> 0) and not ((N in [31, 32, 33, 63, 64, 65, 127, 128, 129, 255]) or (N = 256)) then Continue;
    if N <= 20 then K := 23 else K := 211;
    R := TRaster.Create(K, K div 2 + 1);
    try
      for Y := 0 to R.Height - 1 do
        for X := 0 to R.Width - 1 do
        begin
          I := Random(N);
          R[X, Y] := MakePixel(I, 255 - I, (I * 7) and 255);
        end;
      M := TMemoryStream.Create;
      try
        SaveRasterToStream(R, M, '.gif');
        M.Position := 0;
        R2 := LoadRasterFromStream(M, '.gif');
        if not RastersEqual(R, R2, True) then
        begin
          Ok := False;
          WriteLn('  GIF exact failed for ', N, ' colours');
        end;
        R2.Free;
      finally
        M.Free;
      end;
    finally
      R.Free;
    end;
  end;
  Check(Ok, 'GIF exact for palette sizes 1..256 (incl. LZW resets)');

  (* a 1x1 and a large flat image (long LZW strings) *)
  R := TRaster.Create(1, 1, MakePixel(1, 2, 3));
  RoundTrip(R, '.gif', True, 'GIF 1x1');
  R.Free;
  R := TRaster.Create(700, 300, MakePixel(9, 99, 199));
  RoundTrip(R, '.gif', True, 'GIF 700x300 flat');
  R.Free;

  (* many colours: lossy single frame stays close *)
  R := TRaster.Create(120, 90);
  try
    for Y := 0 to 89 do
      for X := 0 to 119 do
        R[X, Y] := MakePixel(X * 2, Y * 2 + X div 3, (X * Y) div 42);
    M := TMemoryStream.Create;
    try
      SaveRasterToStream(R, M, '.gif');
      M.Position := 0;
      R2 := LoadRasterFromStream(M, '.gif');
      Check(MeanChannelDiff(R, R2) < 4, Format('GIF gradient approx (mean %.2f)', [MeanChannelDiff(R, R2)]));
      R2.Free;
    finally
      M.Free;
    end;
  finally
    R.Free;
  end;
end;

(* ---------- 4. quantizer ---------- *)

procedure TestQuantizer;
var
  R: TRaster;
  X, Y, I, MC: Integer;
  D: TGifDither;
  Pal: TPixelDynArray;
  Idx: TBytes;
  Ok: Boolean;
  Res: Boolean;
const
  Counts: array[0..6] of Integer = (2, 3, 7, 16, 64, 200, 256);
begin
  R := TRaster.Create(160, 120);
  try
    for Y := 0 to 119 do
      for X := 0 to 159 do
        R[X, Y] := MakePixel(X * 255 div 159, Y * 255 div 119, Random(256), 255 * Ord((X + Y) mod 11 <> 0));
    for Res := False to True do
      for D := Low(TGifDither) to High(TGifDither) do
        for I := 0 to High(Counts) do
        begin
          MC := Counts[I];
          QuantizeRaster(R, MC, D, Pal, Idx, Res);
          Ok := (Length(Pal) <= MC) and (Length(Pal) >= 1) and (Length(Idx) = 160 * 120);
          for X := 0 to High(Idx) do
            if Idx[X] >= Length(Pal) then Ok := False;
          if Res then
          begin
            Ok := Ok and (Pal[0].A = 0) and (Idx[0] = 0); (* pixel (0,0) is transparent *)
            for X := 1 to High(Pal) do
              if Pal[X].A <> 255 then Ok := False;
          end;
          Check(Ok, Format('quantizer <= %d colours (dither %d, reserve %s)', [MC, Ord(D), BoolToStr(Res, True)]));
        end;
    (* quality: 256 colours on a smooth gradient without noise *)
    for Y := 0 to 119 do
      for X := 0 to 159 do
        R[X, Y] := MakePixel(X * 255 div 159, Y * 255 div 119, 128);
    QuantizeRaster(R, 256, gdNone, Pal, Idx, False);
    MC := 0;
    for Y := 0 to 119 do
      for X := 0 to 159 do
        MC := Max(MC, Abs(R[X, Y].R - Pal[Idx[Y * 160 + X]].R) + Abs(R[X, Y].G - Pal[Idx[Y * 160 + X]].G));
    Check(MC <= 24, Format('quantizer 256 quality (max err %d)', [MC]));
  finally
    R.Free;
  end;
end;

(* ---------- 5. corrupt input ---------- *)

function TryLoad(const B: TBytes; Len: Integer; const Ext: string; out Msg: string): Integer;
(* 0 = loaded, 1 = EImgFormat, 2 = other exception *)
var
  M: TMemoryStream;
  R: TRaster;
begin
  Msg := '';
  M := BytesStream(B, Len);
  try
    try
      R := LoadRasterFromStream(M, Ext);
      R.Free;
      Result := 0;
    except
      on E: EImgFormat do Result := 1;
      on E: Exception do
      begin
        Msg := E.ClassName + ': ' + E.Message;
        Result := 2;
      end;
    end;
  finally
    M.Free;
  end;
end;

procedure TestCorrupt;
const
  Exts: array[0..6] of string = ('.fxp', '.bmp', '.tga', '.pcx', '.ppm', '.gif', '.pgm');
var
  R: TRaster;
  M: TMemoryStream;
  Good, Bad: TBytes;
  I, K, Len, Res, Iter, Others: Integer;
  Msg: string;
  Doc: TImgDocument;
begin
  R := RandomRaster(29, 17, True);
  try
    for I := 0 to High(Exts) do
    begin
      M := TMemoryStream.Create;
      try
        if Exts[I] = '.fxp' then
        begin
          Doc := BuildDoc;
          SaveNativeToStream(Doc, M);
          Doc.Free;
        end
        else
          SaveRasterToStream(R, M, Exts[I]);
        Good := StreamBytes(M);
      finally
        M.Free;
      end;
      Check(TryLoad(Good, Length(Good), Exts[I], Msg) = 0, 'valid ' + Exts[I] + ' loads');
      (* truncations that must fail *)
      for K := 0 to 5 do
      begin
        case K of
          0: Len := 0;
          1: Len := 1;
          2: Len := 7;
          3: Len := 20;
          4: Len := Length(Good) div 2;
        else
          Len := Length(Good) * 3 div 4;
        end;
        Res := TryLoad(Good, Len, Exts[I], Msg);
        Check(Res = 1, Format('truncated %s (%d of %d bytes) raises EImgFormat (got %d %s)',
          [Exts[I], Len, Length(Good), Res, Msg]));
      end;
      (* losing the last byte: either loads or EImgFormat *)
      Res := TryLoad(Good, Length(Good) - 1, Exts[I], Msg);
      Check(Res <> 2, 'last byte missing ' + Exts[I] + ' ' + Msg);
      (* pure garbage *)
      SetLength(Bad, 3000);
      for K := 0 to High(Bad) do Bad[K] := Random(256);
      Res := TryLoad(Bad, Length(Bad), Exts[I], Msg);
      Check(Res = 1, 'garbage ' + Exts[I] + ' raises EImgFormat ' + Msg);
      (* fuzz: random byte mutations of a valid file *)
      Others := 0;
      for Iter := 1 to 400 do
      begin
        Bad := Copy(Good, 0, Length(Good));
        for K := 1 to 1 + Random(6) do
          if Random(3) = 0 then
            Bad[Random(Min(Length(Bad), 64))] := Random(256)
          else
            Bad[Random(Length(Bad))] := Random(256);
        Res := TryLoad(Bad, Length(Bad), Exts[I], Msg);
        if Res = 2 then
        begin
          Inc(Others);
          if Others <= 3 then WriteLn('  fuzz ', Exts[I], ': ', Msg);
        end;
      end;
      Check(Others = 0, 'fuzzed ' + Exts[I] + ' only raises EImgFormat');
    end;
  finally
    R.Free;
  end;

  (* absurd sizes must be refused without allocating *)
  M := TMemoryStream.Create;
  try
    WS(M, 'P6 30000 30000 255 ');
    Good := StreamBytes(M);
    Check(TryLoad(Good, Length(Good), '.ppm', Msg) = 1, 'PPM 30000x30000 with no data refused');
    M.Clear;
    WS(M, 'P6 30001 2 255 ');
    Good := StreamBytes(M);
    Check(TryLoad(Good, Length(Good), '.ppm', Msg) = 1, 'PPM wider than 30000 refused');
    M.Clear;
    (* RLE TGA claiming 30000x30000 *)
    WS(M, #0#0#10#0#0#0#0#0#0#0#0#0 + #$30#$75#$30#$75 + #24#$20 + #$FF#1#2#3);
    Good := StreamBytes(M);
    Check(TryLoad(Good, Length(Good), '.tga', Msg) = 1, 'TGA RLE 30000x30000 tiny refused');
    M.Clear;
    WS(M, 'GIF89a'#$30#$75#$30#$75#0#0#0';');
    Good := StreamBytes(M);
    Check(TryLoad(Good, Length(Good), '.gif', Msg) = 1, 'GIF 30000x30000 tiny refused');
    Check(TryLoad(Good, Length(Good), '.xyz', Msg) = 1, 'unknown ext sniffed as GIF and refused');
  finally
    M.Free;
  end;
  Check(not CanLoadExt('.png') and not CanLoadExt('.jpg'), 'PNG/JPEG left to FMX');
  Check(CanLoadExt('.BMP') and CanLoadExt('gif') and CanSaveExt('.Fxp') and CanSaveExt('.pcx'), 'CanLoad/SaveExt');
  Check((Pos('FMXPaint Image (*.fxp)|*.fxp|Windows Bitmap', LoadFilterString) = 1) and
    (Pos('|*.gif', SaveFilterString) > 0), 'filter strings');
end;

(* ---------- 6. external fixtures (optional) ---------- *)

procedure TestExternal;
var
  SR: TSearchRec;
  Dir, Base, RefName: string;
  R, Ref: TRaster;
  Count: Integer;
  Doc: TImgDocument;
  Anim: TGifAnimation;
begin
  Dir := OutDir + 'ext/';
  if not DirectoryExists(Dir) then
  begin
    WriteLn('(no external fixtures, skipped)');
    Exit;
  end;
  Count := 0;
  if FindFirst(Dir + '*', faAnyFile, SR) = 0 then
  begin
    repeat
      if (SR.Name = '.') or (SR.Name = '..') or (Pos('.ref.', SR.Name) > 0) then Continue;
      Base := ChangeFileExt(SR.Name, '');
      RefName := Dir + Base + '.ref.ppm';
      if not FileExists(RefName) then Continue;
      Ref := LoadRasterFromFile(RefName);
      try
        try
          R := LoadRasterFromFile(Dir + SR.Name);
          try
            Check(RastersEqual(R, Ref, False), 'external fixture ' + SR.Name);
          finally
            R.Free;
          end;
        except
          on E: Exception do Check(False, 'external fixture ' + SR.Name + ': ' + E.Message);
        end;
      finally
        Ref.Free;
      end;
      Inc(Count);
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  (* animated external GIF: frame count file <name>.frames *)
  if FileExists(Dir + 'anim.gif') then
  begin
    Anim := TGifAnimation.Create;
    try
      Anim.LoadFromFile(Dir + 'anim.gif');
      Doc := LoadImageFile(Dir + 'anim.gif');
      Check(Doc.Count = Anim.FrameCount, 'external anim.gif frames as objects');
      Doc.Free;
      if FileExists(Dir + 'anim_last.ppm') then
      begin
        Ref := LoadRasterFromFile(Dir + 'anim_last.ppm');
        Check(RastersEqual(Anim.Frame(Anim.FrameCount - 1).Raster, Ref, False), 'external anim.gif last frame composited');
        Ref.Free;
      end;
      WriteLn('external anim.gif: ', Anim.FrameCount, ' frames');
    finally
      Anim.Free;
    end;
  end;
  WriteLn('external fixtures checked: ', Count);
end;

begin
  RandSeed := 12345;
  Passed := 0;
  Failed := 0;
  ForceDirectories(OutDir);
  try
    TestNative;
    TestFlat;
    TestGif;
    TestQuantizer;
    TestCorrupt;
    TestExternal;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: unexpected exception ', E.ClassName, ': ', E.Message);
      {$IFDEF FPC}DumpExceptionBackTrace(Output);{$ENDIF}
    end;
  end;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
  begin
    WriteLn('FAIL');
    Halt(1);
  end;
  WriteLn('PASS');
end.
