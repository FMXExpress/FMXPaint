program TestWebP;

(*
  FMXPaint - WebP codec tests (console).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestWebP.dpr
  Exit code 1 when any check fails.

  1. Lossless round trips (photo-like, flat graphics, alpha, 1x1, odd sizes,
     palettes of 1..256 colours), animation and lossy round trips.
  2. Fuzzing: truncated and corrupted files must raise EImgFormat (never an
     access violation or another exception).
  3. Cross-validation, when the libwebp tools are installed (Debian/Ubuntu
     package "webp": cwebp, dwebp, img2webp, anim_dump):
     - files made by cwebp / img2webp are decoded and compared with dwebp /
       anim_dump: lossless must be exact; lossy YUV planes must be exact and
       RGB is reported (max/mean error; libwebp's fancy upsampler rounds a
       little differently);
     - files written by this codec are decoded by dwebp / anim_dump and must
       match exactly (lossy: the YUV planes must match our decoder exactly).
     Optional extra fixtures: every <name>.webp in $WEBP_FIXTURES (made e.g.
     with PIL) that has <name>.pam (or <name>.f<N>.pam per animation frame).
  4. Timing of a 1920x1080 lossy and lossless decode.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, DateUtils, ImgCore, ImgGif, ImgFile, ImgWebPLossless,
  ImgWebPLossy, ImgWebP;

const
  PalSizes: array[0..7] of Integer = (2, 3, 4, 5, 16, 17, 200, 256);
  Qualities: array[0..5] of Integer = (5, 30, 60, 75, 90, 100);
  OddSizes: array[0..3] of Integer = (1, 2, 17, 31);

var
  Passed, Failed: Integer;
  OutDir: string;
  HaveTools, HaveAnimTools: Boolean;
  Seed: Cardinal = 12345;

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

(* ---------- test images ---------- *)

function Photo(W, H: Integer; Alpha: Boolean): TRaster;
var
  X, Y, A: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      if Alpha then A := Clamp255(255 * (X + Y) div Max(1, W + H - 2) + Rnd(11) - 5) else A := 255;
      Result[X, Y] := MakePixel(Clamp255(Round(128 + 100 * Sin(X / 17) + Rnd(25) - 12)),
        Clamp255(Round(128 + 90 * Cos(Y / 13 + X / 40) + Rnd(25) - 12)),
        Clamp255((X * 255) div Max(1, W - 1) div 2 + (Y * 255) div Max(1, H - 1) div 2), A);
    end;
end;

function Flat(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H, MakePixel(240, 240, 255));
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      if ((X div 8) + (Y div 8)) mod 3 = 0 then Result[X, Y] := MakePixel(200, 30, 40);
      if Sqr(X - W / 2) + Sqr(Y - H / 2) < Sqr(Min(W, H) / 3) then Result[X, Y] := MakePixel(20, 120, 220);
    end;
end;

function Palette(W, H, N: Integer; Alpha: Boolean): TRaster;
var
  X, Y, I: Integer;
  Pal: array of TPixel;
begin
  SetLength(Pal, N);
  for I := 0 to N - 1 do
    if Alpha then Pal[I] := MakePixel(Rnd(256), Rnd(256), Rnd(256), Rnd(256))
    else Pal[I] := MakePixel(Rnd(256), Rnd(256), Rnd(256));
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if Rnd(4) = 0 then Result[X, Y] := Pal[Rnd(N)]
      else Result[X, Y] := Pal[((X div 3) + Y) mod N];
end;

function Noise(W, H: Integer): TRaster;
var
  I: Integer;
begin
  Result := TRaster.Create(W, H);
  for I := 0 to W * H - 1 do
    Result.Data[I] := MakePixel(Rnd(256), Rnd(256), Rnd(256), Rnd(256));
end;

function SameRaster(A, B: TRaster): Boolean;
var
  I: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if Result then
    for I := 0 to A.Width * A.Height - 1 do
      if PCardinal(@A.Data[I])^ <> PCardinal(@B.Data[I])^ then Exit(False);
end;

(* equal, except that the colour of fully transparent pixels is ignored *)
function SameVisible(A, B: TRaster): Boolean;
var
  I: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if Result then
    for I := 0 to A.Width * A.Height - 1 do
      if (PCardinal(@A.Data[I])^ <> PCardinal(@B.Data[I])^) and
        ((A.Data[I].A <> 0) or (B.Data[I].A <> 0)) then Exit(False);
end;

procedure Diff(A, B: TRaster; out MaxE: Integer; out MeanE: Double; WithAlpha: Boolean = True);
var
  I, D: Integer;
  S: Int64;
begin
  MaxE := 0;
  S := 0;
  MeanE := 1E9;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then
  begin
    MaxE := 999;
    Exit;
  end;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    D := Abs(A.Data[I].R - B.Data[I].R); Inc(S, D); if D > MaxE then MaxE := D;
    D := Abs(A.Data[I].G - B.Data[I].G); Inc(S, D); if D > MaxE then MaxE := D;
    D := Abs(A.Data[I].B - B.Data[I].B); Inc(S, D); if D > MaxE then MaxE := D;
    if WithAlpha then
    begin
      D := Abs(A.Data[I].A - B.Data[I].A); Inc(S, D); if D > MaxE then MaxE := D;
    end;
  end;
  MeanE := S / (A.Width * A.Height * (3 + Ord(WithAlpha)));
end;

function PSNR(A, B: TRaster): Double;
var
  I: Integer;
  S: Double;
begin
  S := 0;
  for I := 0 to A.Width * A.Height - 1 do
    S := S + Sqr(A.Data[I].R - B.Data[I].R) + Sqr(A.Data[I].G - B.Data[I].G) + Sqr(A.Data[I].B - B.Data[I].B);
  S := S / (3.0 * A.Width * A.Height);
  if S = 0 then Result := 99 else Result := 10 * Log10(255 * 255 / S);
end;

(* PSNR over RGBA, treating all fully transparent pixels as equal *)
function PSNRVisible(A, B: TRaster): Double;
var
  I: Integer;
  S: Double;
begin
  S := 0;
  for I := 0 to A.Width * A.Height - 1 do
    if (A.Data[I].A <> 0) or (B.Data[I].A <> 0) then
      S := S + Sqr(A.Data[I].R - B.Data[I].R) + Sqr(A.Data[I].G - B.Data[I].G) +
        Sqr(A.Data[I].B - B.Data[I].B) + Sqr(A.Data[I].A - B.Data[I].A);
  S := S / (4.0 * A.Width * A.Height);
  if S = 0 then Result := 99 else Result := 10 * Log10(255 * 255 / S);
end;

function DocOf(R: TRaster): TImgDocument;
begin
  Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
  Result[0].Raster.Assign(R);
end;

function EncodeDoc(Doc: TImgDocument; Lossless: Boolean; Quality: Integer): TMemoryStream;
begin
  Result := TMemoryStream.Create;
  SaveWebP(Doc, Result, Lossless, Quality);
  Result.Position := 0;
end;

function EncodeRaster(R: TRaster; Lossless: Boolean; Quality: Integer): TMemoryStream;
begin
  Result := TMemoryStream.Create;
  WriteWebPRaster(R, Result, Lossless, Quality);
  Result.Position := 0;
end;

(* ---------- PAM files ---------- *)

procedure WritePAM(R: TRaster; const FN: string);
var
  F: TFileStream;
  Hdr: AnsiString;
  Buf: TBytes;
  I: Integer;
begin
  Hdr := AnsiString(Format('P7'#10'WIDTH %d'#10'HEIGHT %d'#10'DEPTH 4'#10'MAXVAL 255'#10 +
    'TUPLTYPE RGB_ALPHA'#10'ENDHDR'#10, [R.Width, R.Height]));
  SetLength(Buf, R.Width * R.Height * 4);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    Buf[I * 4] := R.Data[I].R;
    Buf[I * 4 + 1] := R.Data[I].G;
    Buf[I * 4 + 2] := R.Data[I].B;
    Buf[I * 4 + 3] := R.Data[I].A;
  end;
  F := TFileStream.Create(FN, fmCreate);
  try
    F.WriteBuffer(Hdr[1], Length(Hdr));
    F.WriteBuffer(Buf[0], Length(Buf));
  finally
    F.Free;
  end;
end;

function ReadFileBytes(const FN: string): TBytes;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    Result := nil;
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

function ReadPAM(const FN: string): TRaster;
var
  B: TBytes;
  P, W, H, D, I, LineStart: Integer;
  Line, Key: string;
begin
  Result := nil;
  if not FileExists(FN) then Exit;
  B := ReadFileBytes(FN);
  P := 0;
  W := 0; H := 0; D := 0;
  while P < Length(B) do
  begin
    LineStart := P;
    while (P < Length(B)) and (B[P] <> 10) do Inc(P);
    SetString(Line, PAnsiChar(@B[LineStart]), P - LineStart);
    Inc(P);
    if Line = 'ENDHDR' then Break;
    I := Pos(' ', Line);
    if I > 0 then
    begin
      Key := Copy(Line, 1, I - 1);
      if Key = 'WIDTH' then W := StrToInt(Copy(Line, I + 1, 20))
      else if Key = 'HEIGHT' then H := StrToInt(Copy(Line, I + 1, 20))
      else if Key = 'DEPTH' then D := StrToInt(Copy(Line, I + 1, 20));
    end;
  end;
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

function LoadFileDoc(const FN: string): TImgDocument;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    Result := LoadWebP(F);
  finally
    F.Free;
  end;
end;

procedure SaveStream(M: TMemoryStream; const FN: string);
begin
  M.Position := 0;
  M.SaveToFile(FN);
  M.Position := 0;
end;

(* ====================================================================== *)

procedure TestLosslessRoundTrips;
var
  Imgs: array of TRaster;
  Names: array of string;
  I, N, K: Integer;
  M: TMemoryStream;
  Doc, Back: TImgDocument;

  procedure Add(R: TRaster; const Nm: string);
  begin
    SetLength(Imgs, N + 1);
    SetLength(Names, N + 1);
    Imgs[N] := R;
    Names[N] := Nm;
    Inc(N);
  end;

begin
  N := 0;
  Add(Photo(203, 151, False), 'photo 203x151');
  Add(Photo(97, 83, True), 'photo+alpha 97x83');
  Add(Flat(160, 120), 'flat 160x120');
  Add(Photo(1, 1, False), '1x1');
  Add(Photo(1, 1, True), '1x1 alpha');
  Add(Photo(2, 1, False), '2x1');
  Add(Photo(1, 7, True), '1x7');
  Add(Photo(33, 17, False), '33x17');
  Add(Photo(257, 3, True), '257x3');
  Add(Noise(61, 45), 'noise 61x45');
  Add(Noise(1, 1), 'noise 1x1');
  Add(TRaster.Create(40, 30, MakePixel(1, 2, 3, 4)), 'single colour');
  Add(TRaster.Create(5, 5, clTransparentPx), 'transparent');
  for K := 0 to High(PalSizes) do
    Add(Palette(53, 29, PalSizes[K], Odd(PalSizes[K])), Format('%d colours', [PalSizes[K]]));
  Add(Palette(41, 23, 257, False), '257 colours');
  Add(Palette(1, 1, 1, False), '1 colour 1x1');
  for I := 0 to N - 1 do
  begin
    Doc := DocOf(Imgs[I]);
    try
      M := EncodeDoc(Doc, True, 100);
      try
        Back := LoadImageFromStream(M, '.webp');
        try
          Check((Back.Count = 1) and SameRaster(Back[0].Raster, Imgs[I]), 'lossless round trip ' + Names[I]);
        finally
          Back.Free;
        end;
        if HaveTools then
        begin
          SaveStream(M, OutDir + 'ours_ll.webp');
          DeleteFile(OutDir + 'ours_ll.pam');
          if Run('/usr/bin/dwebp', ['-quiet', OutDir + 'ours_ll.webp', '-pam', '-o', OutDir + 'ours_ll.pam']) then
          begin
            Back := DocOf(ReadPAM(OutDir + 'ours_ll.pam'));
            try
              Check(SameRaster(Back[0].Raster, Imgs[I]), 'dwebp decodes our lossless file exactly: ' + Names[I]);
            finally
              Back.Free;
            end;
          end
          else
            Check(False, 'dwebp failed on our lossless file: ' + Names[I]);
        end;
      finally
        M.Free;
      end;
    finally
      Doc.Free;
    end;
  end;
  for I := 0 to N - 1 do Imgs[I].Free;
  (* registry *)
  Check(CanLoadExt('.webp') and CanSaveExt('.webp'), 'registered with ImgFile');
end;

procedure TestAnimationRoundTrip(Lossless: Boolean);
var
  Doc, Back: TImgDocument;
  Obj: TImgObject;
  M: TMemoryStream;
  I, J, Ms, MaxE: Integer;
  R: TRaster;
  Mean: Double;
  Tag: string;
  Ok: Boolean;
begin
  if Lossless then Tag := 'lossless' else Tag := 'lossy';
  Doc := TImgDocument.Create(48, 32, clTransparentPx);
  try
    R := Photo(48, 32, True);
    Doc[0].Raster.Assign(R);
    R.Free;
    Doc[0].Name := 'Frame 1 [120ms]';
    for I := 2 to 4 do
    begin
      Obj := TImgObject.Create(Format('Frame %d [%dms]', [I, I * 50]), 20, 10);
      Obj.Raster.Assign(Flat(20, 10));
      Obj.Left := I * 5;
      Obj.Top := I * 3;
      Obj.Visible := False;
      Doc.ActiveIndex := Doc.Count - 1;
      Doc.AddObject(Obj);
    end;
    M := EncodeDoc(Doc, Lossless, 90);
    try
      Back := LoadImageFromStream(M, '.webp');
      try
        Check(Back.Count = 4, 'animation frame count ' + Tag);
        if Back.Count = 4 then
        begin
          Check(Back[0].Visible and not Back[1].Visible, 'only first frame visible ' + Tag);
          Check(FrameDurationFromName(Back[0].Name, Ms) and (Ms = 120), 'frame 1 duration ' + Tag);
          Check(FrameDurationFromName(Back[3].Name, Ms) and (Ms = 200), 'frame 4 duration ' + Tag);
          Check(Back[2].Name = 'Frame 3 [150ms]', 'frame name ' + Tag);
          for I := 0 to 3 do
          begin
            R := TRaster.Create(48, 32, clTransparentPx);
            R.CopyRect(Doc[I].Raster, Doc[I].Raster.BoundsRect, Doc[I].Left, Doc[I].Top);
            if Lossless then
              Check(SameRaster(Back[I].Raster, R), Format('animation frame %d exact', [I + 1]))
            else
            begin
              Diff(Back[I].Raster, R, MaxE, Mean, False);
              Ok := True;
              for J := 0 to 48 * 32 - 1 do
                if Back[I].Raster.Data[J].A <> R.Data[J].A then Ok := False;
              Check(Ok and (Mean < 6), Format('lossy animation frame %d (mean %.2f, alpha exact)', [I + 1, Mean]));
            end;
            R.Free;
          end;
        end;
      finally
        Back.Free;
      end;
      if HaveAnimTools then
      begin
        SaveStream(M, OutDir + 'ours_anim.webp');
        for I := 0 to 3 do DeleteFile(OutDir + Format('oa_%.4d.pam', [I]));
        if Run('/usr/bin/anim_dump', ['-folder', OutDir, '-prefix', 'oa_', '-pam', OutDir + 'ours_anim.webp']) then
        begin
          Back := LoadFileDoc(OutDir + 'ours_anim.webp');
          try
            for I := 0 to Back.Count - 1 do
            begin
              R := ReadPAM(OutDir + Format('oa_%.4d.pam', [I]));
              if Lossless then
                Check((R <> nil) and SameVisible(R, Back[I].Raster),
                  Format('anim_dump matches our %s animation frame %d', [Tag, I + 1]))
              else
                (* same bitstream; only the RGB upsampling may differ by 1 *)
                Check((R <> nil) and (PSNRVisible(R, Back[I].Raster) > 45),
                  Format('anim_dump matches our %s animation frame %d', [Tag, I + 1]));
              R.Free;
            end;
          finally
            Back.Free;
          end;
        end
        else
          Check(False, 'anim_dump failed on our animation');
      end;
    finally
      M.Free;
    end;
  finally
    Doc.Free;
  end;
end;

procedure TestLossyRoundTrip;
var
  R: TRaster;
  M: TMemoryStream;
  Back: TRaster;
  Q, I, QIdx: Integer;
  P: Double;
  Ok: Boolean;
  Y, U, V, Y2, U2, V2: TBytes;
  W, H, LastSize: Integer;
  YuvFile: TBytes;
  Data: TBytes;
  Sizes: string;
begin
  R := Photo(203, 151, True);
  try
    LastSize := 0;
    Sizes := '';
    for QIdx := 0 to High(Qualities) do
    begin
      Q := Qualities[QIdx];
      M := EncodeRaster(R, False, Q);
      try
        Back := ReadWebPRaster(M);
        try
          P := PSNR(R, Back);
          Ok := True;
          for I := 0 to R.Width * R.Height - 1 do
            if Back.Data[I].A <> R.Data[I].A then Ok := False;
          Check(Ok, Format('lossy q%d keeps alpha exactly', [Q]));
          if Q >= 60 then Check(P > 30, Format('lossy q%d PSNR %.1f dB', [Q, P]))
          else Check(P > 20, Format('lossy q%d PSNR %.1f dB', [Q, P]));
          Sizes := Sizes + Format(' q%d=%d bytes/%.1f dB', [Q, M.Size, P]);
        finally
          Back.Free;
        end;
        if HaveTools then
        begin
          (* our lossy bitstream decoded by dwebp: YUV planes must match ours *)
          SaveStream(M, OutDir + 'ours_lossy.webp');
          DeleteFile(OutDir + 'ours_lossy.yuv');
          if Run('/usr/bin/dwebp', ['-quiet', '-yuv', OutDir + 'ours_lossy.webp', '-o', OutDir + 'ours_lossy.yuv']) then
          begin
            SetLength(Data, M.Size);
            M.Position := 0;
            M.ReadBuffer(Data[0], M.Size);
            (* find the VP8 chunk *)
            I := 12;
            while (I + 8 < Length(Data)) and not ((Data[I] = Ord('V')) and (Data[I + 1] = Ord('P')) and
              (Data[I + 2] = Ord('8')) and (Data[I + 3] = Ord(' '))) do
              I := I + 8 + Integer(PCardinal(@Data[I + 4])^) + Integer(PCardinal(@Data[I + 4])^ and 1);
            VP8DecodeYUV(Data, I + 8, Integer(PCardinal(@Data[I + 4])^), W, H, Y, U, V);
            YuvFile := ReadFileBytes(OutDir + 'ours_lossy.yuv');
            Ok := (Length(YuvFile) = Length(Y) + Length(U) + Length(V)) or
              (Length(YuvFile) = 2 * Length(Y) + Length(U) + Length(V)); (* YUVA *)
            if Ok then
            begin
              Y2 := Copy(YuvFile, 0, Length(Y));
              U2 := Copy(YuvFile, Length(Y), Length(U));
              V2 := Copy(YuvFile, Length(Y) + Length(U), Length(V));
              Ok := CompareMem(@Y[0], @Y2[0], Length(Y)) and CompareMem(@U[0], @U2[0], Length(U)) and
                CompareMem(@V[0], @V2[0], Length(V));
            end;
            Check(Ok, Format('dwebp decodes our lossy q%d file to the same YUV', [Q]));
          end
          else
            Check(False, 'dwebp failed on our lossy file');
        end;
        if QIdx > 0 then Check(M.Size >= LastSize, Format('lossy size grows with quality (q%d)', [Q]));
        LastSize := M.Size;
      finally
        M.Free;
      end;
    end;
    WriteLn('  lossy sizes (203x151 photo + alpha):', Sizes);
  finally
    R.Free;
  end;
  (* odd sizes, 1x1 *)
  for H := 0 to High(OddSizes) do
  begin
    W := OddSizes[H];
    R := Photo(W, W + 3, False);
    M := EncodeRaster(R, False, 80);
    try
      Back := ReadWebPRaster(M);
      Check((Back.Width = W) and (Back.Height = W + 3) and ((PSNR(R, Back) > 22) or (W <= 2)),
        Format('lossy %dx%d (PSNR %.1f)', [W, W + 3, PSNR(R, Back)]));
      Back.Free;
    finally
      M.Free;
      R.Free;
    end;
  end;
end;

(* ---------- fuzzing ---------- *)

procedure FuzzOne(const Src: TBytes; const Name: string);
var
  I, K, N, Bad, Pos: Integer;
  B: TBytes;
  M: TMemoryStream;
  Doc: TImgDocument;
  Msg: string;
begin
  Bad := 0;
  Msg := '';
  N := 0;
  for K := 0 to 260 do
  begin
    if K < 120 then
    begin
      (* truncation *)
      if K < 60 then Pos := K else Pos := Rnd(Length(Src));
      B := Copy(Src, 0, Pos);
    end
    else
    begin
      (* random byte corruption *)
      B := Copy(Src, 0, Length(Src));
      for I := 0 to Rnd(6) do
      begin
        Pos := Rnd(Length(B));
        if K mod 3 = 0 then Pos := Rnd(Min(Length(B), 64));
        B[Pos] := Rnd(256);
      end;
    end;
    M := TMemoryStream.Create;
    try
      if Length(B) > 0 then M.WriteBuffer(B[0], Length(B));
      M.Position := 0;
      try
        Doc := LoadWebP(M);
        Doc.Free;
      except
        on E: EImgFormat do Inc(N);
        on E: Exception do
        begin
          Inc(Bad);
          Msg := E.ClassName + ': ' + E.Message;
        end;
      end;
    finally
      M.Free;
    end;
  end;
  Check(Bad = 0, 'fuzz ' + Name + ' only raises EImgFormat ' + Msg);
end;

procedure TestFuzz;
var
  R: TRaster;
  M: TMemoryStream;
  B: TBytes;
  Doc: TImgDocument;
  I, J: Integer;
  Obj: TImgObject;

  function Bytes(S: TMemoryStream): TBytes;
  begin
    Result := nil;
    SetLength(Result, S.Size);
    S.Position := 0;
    S.ReadBuffer(Result[0], S.Size);
  end;

begin
  R := Photo(40, 30, True);
  M := EncodeRaster(R, True, 100);
  FuzzOne(Bytes(M), 'lossless');
  M.Free;
  M := EncodeRaster(R, False, 70);
  FuzzOne(Bytes(M), 'lossy+alpha');
  M.Free;
  R.Free;
  R := Palette(30, 20, 7, False);
  M := EncodeRaster(R, True, 100);
  FuzzOne(Bytes(M), 'palette');
  M.Free;
  R.Free;
  Doc := TImgDocument.Create(20, 20, clTransparentPx);
  Doc[0].Name := 'a [10ms]';
  Obj := TImgObject.Create('b [20ms]', 20, 20);
  Doc.AddObject(Obj);
  M := EncodeDoc(Doc, True, 100);
  FuzzOne(Bytes(M), 'animation');
  M.Free;
  Doc.Free;
  (* pure random data behind a RIFF/WEBP header *)
  for J := 0 to 40 do
  begin
    SetLength(B, 20 + Rnd(400));
    for I := 0 to High(B) do B[I] := Rnd(256);
    B[0] := Ord('R'); B[1] := Ord('I'); B[2] := Ord('F'); B[3] := Ord('F');
    B[4] := (Length(B) - 8) and $FF; B[5] := (Length(B) - 8) shr 8; B[6] := 0; B[7] := 0;
    B[8] := Ord('W'); B[9] := Ord('E'); B[10] := Ord('B'); B[11] := Ord('P');
    case J mod 3 of
      0: begin B[12] := Ord('V'); B[13] := Ord('P'); B[14] := Ord('8'); B[15] := Ord('L'); B[20] := $2F; end;
      1: begin B[12] := Ord('V'); B[13] := Ord('P'); B[14] := Ord('8'); B[15] := Ord(' '); B[20] := Rnd(256) and $FE; end;
    end;
    B[16] := (Length(B) - 20) and $FF; B[17] := (Length(B) - 20) shr 8; B[18] := 0; B[19] := 0;
    if J mod 3 = 1 then
    begin
      B[23] := $9D; B[24] := $01; B[25] := $2A;
    end;
    FuzzOne(B, 'random ' + IntToStr(J));
  end;
end;

(* ---------- cross-validation with libwebp ---------- *)

var
  WorstLossyMax: Integer;
  WorstLossyMean: Double;

procedure CompareWithReference(const WebP, Pam, Yuv: string; Exact: Boolean; const Name: string);
var
  Doc: TImgDocument;
  R: TRaster;
  MaxE: Integer;
  Mean: Double;
  Data, YuvFile: TBytes;
  Y, U, V: TBytes;
  W, H, I: Integer;
  Ok: Boolean;
begin
  R := ReadPAM(Pam);
  if R = nil then
  begin
    Check(False, 'missing reference ' + Pam);
    Exit;
  end;
  try
    try
      Doc := LoadFileDoc(WebP);
    except
      on E: Exception do
      begin
        Check(False, Name + ': decode failed: ' + E.Message);
        Exit;
      end;
    end;
    try
      if Exact then
        Check(SameRaster(Doc[0].Raster, R), Name + ' decodes exactly like dwebp')
      else
      begin
        Diff(Doc[0].Raster, R, MaxE, Mean);
        if MaxE > WorstLossyMax then WorstLossyMax := MaxE;
        if Mean > WorstLossyMean then WorstLossyMean := Mean;
        WriteLn(Format('  %-34s RGB vs dwebp: max %d, mean %.3f', [Name, MaxE, Mean]));
        Check((MaxE <= 8) and (Mean < 0.6), Name + ' close to dwebp');
      end;
    finally
      Doc.Free;
    end;
    if (Yuv <> '') and FileExists(Yuv) then
    begin
      Data := ReadFileBytes(WebP);
      I := 12;
      if (Length(Data) > 20) and (Data[12] = Ord('V')) and (Data[15] = Ord('X')) then
      begin
        I := 30;
        while (I + 8 < Length(Data)) and not ((Data[I] = Ord('V')) and (Data[I + 3] = Ord(' '))) do
          I := I + 8 + Integer(PCardinal(@Data[I + 4])^) + Integer(PCardinal(@Data[I + 4])^ and 1);
      end;
      VP8DecodeYUV(Data, I + 8, Integer(PCardinal(@Data[I + 4])^), W, H, Y, U, V);
      YuvFile := ReadFileBytes(Yuv);
      (* dwebp appends the alpha plane (YUVA) for images with alpha *)
      Ok := (Length(YuvFile) = Length(Y) + Length(U) + Length(V)) or
        (Length(YuvFile) = 2 * Length(Y) + Length(U) + Length(V));
      if Ok then
        Ok := CompareMem(@Y[0], @YuvFile[0], Length(Y)) and
          CompareMem(@U[0], @YuvFile[Length(Y)], Length(U)) and
          CompareMem(@V[0], @YuvFile[Length(Y) + Length(U)], Length(V));
      Check(Ok, Name + ' YUV planes identical to dwebp');
    end;
  finally
    R.Free;
  end;
end;

procedure TestCrossValidation;
type
  TSrc = record
    Name: string;
    R: TRaster;
  end;
var
  Srcs: array[0..4] of TSrc;
  I, J, K: Integer;
  Base, Opt: string;
  Lossy: array[0..10] of string;
  Doc: TImgDocument;
  R: TRaster;
  Args: array of string;
begin
  Srcs[0].Name := 'photo'; Srcs[0].R := Photo(203, 151, False);
  Srcs[1].Name := 'photoa'; Srcs[1].R := Photo(97, 83, True);
  Srcs[2].Name := 'flat'; Srcs[2].R := Flat(160, 120);
  Srcs[3].Name := 'tiny'; Srcs[3].R := Photo(1, 1, False);
  Srcs[4].Name := 'odd'; Srcs[4].R := Photo(33, 17, True);
  WorstLossyMax := 0;
  WorstLossyMean := 0;
  for I := 0 to High(Srcs) do
  begin
    WritePAM(Srcs[I].R, OutDir + Srcs[I].Name + '.pam');
    (* lossless at several efforts *)
    for J := 0 to 2 do
    begin
      Base := OutDir + Format('%s_ll%d', [Srcs[I].Name, J]);
      Opt := IntToStr(J * 4 + 1);
      if Run('/usr/bin/cwebp', ['-quiet', '-lossless', '-exact', '-z', Opt, OutDir + Srcs[I].Name + '.pam', '-o', Base + '.webp']) and
        Run('/usr/bin/dwebp', ['-quiet', Base + '.webp', '-pam', '-o', Base + '.ref.pam']) then
      begin
        CompareWithReference(Base + '.webp', Base + '.ref.pam', '', True, ExtractFileName(Base));
        Doc := LoadFileDoc(Base + '.webp');
        Check(SameRaster(Doc[0].Raster, Srcs[I].R), ExtractFileName(Base) + ' equals the source');
        Doc.Free;
      end
      else
        Check(False, 'cwebp lossless ' + Base);
    end;
    (* lossy: qualities and encoder options *)
    Lossy[0] := '-q 10'; Lossy[1] := '-q 50'; Lossy[2] := '-q 75'; Lossy[3] := '-q 95';
    Lossy[4] := '-q 75 -segments 1'; Lossy[5] := '-q 60 -sns 100 -segments 4 -sharpness 5';
    Lossy[6] := '-q 70 -f 60 -nostrong'; Lossy[7] := '-q 70 -m 0';
    Lossy[8] := '-q 85 -m 6 -partition_limit 70'; Lossy[9] := '-q 75 -f 0';
    Lossy[10] := '-q 70 -alpha_filter best -alpha_q 90';
    for J := 0 to High(Lossy) do
    begin
      Base := OutDir + Format('%s_lossy%d', [Srcs[I].Name, J]);
      Opt := Lossy[J];
      SetLength(Args, 0);
      while Opt <> '' do
      begin
        K := Pos(' ', Opt);
        if K = 0 then K := Length(Opt) + 1;
        SetLength(Args, Length(Args) + 1);
        Args[High(Args)] := Copy(Opt, 1, K - 1);
        Delete(Opt, 1, K);
      end;
      SetLength(Args, Length(Args) + 5);
      Args[High(Args) - 4] := '-quiet';
      Args[High(Args) - 3] := OutDir + Srcs[I].Name + '.pam';
      Args[High(Args) - 2] := '-o';
      Args[High(Args) - 1] := Base + '.webp';
      Args[High(Args)] := '-noalpha';
      if Srcs[I].R.Data[0].A <> 255 then SetLength(Args, Length(Args) - 1);
      if Run('/usr/bin/cwebp', Args) and
        Run('/usr/bin/dwebp', ['-quiet', Base + '.webp', '-pam', '-o', Base + '.ref.pam']) and
        Run('/usr/bin/dwebp', ['-quiet', '-yuv', Base + '.webp', '-o', Base + '.yuv']) then
        CompareWithReference(Base + '.webp', Base + '.ref.pam', Base + '.yuv', False,
          ExtractFileName(Base) + ' (' + Lossy[J] + ')')
      else
        Check(False, 'cwebp lossy ' + Base);
    end;
  end;
  WriteLn(Format('  lossy RGB vs dwebp (fancy upsampling): worst max %d, worst mean %.3f',
    [WorstLossyMax, WorstLossyMean]));
  (* animations made by img2webp, reference frames from anim_dump *)
  if HaveAnimTools then
    for J := 0 to 2 do
    begin
      for I := 0 to 4 do
      begin
        R := TRaster.Create(64, 48, clTransparentPx);
        for K := 0 to 64 * 48 - 1 do
          if (Abs(K mod 64 - 10 - I * 10) < 8) and (Abs(K div 64 - 24) < 8) then
            R.Data[K] := MakePixel(255, 50 * I, 0)
          else if ((K mod 64) + (K div 64) + I) mod 7 = 0 then
            R.Data[K] := MakePixel(0, 0, 255, 128)
          else if J = 2 then
            R.Data[K] := MakePixel(30, 30, 30, 255);
        WritePAM(R, OutDir + Format('af%d.pam', [I]));
        R.Free;
      end;
      Base := OutDir + Format('img2webp%d', [J]);
      case J of
        0: Opt := '-lossless';
        1: Opt := '-lossy';
      else
        Opt := '-mixed';
      end;
      if Run('/usr/bin/img2webp', ['-min_size', Opt, '-d', '80', OutDir + 'af0.pam', OutDir + 'af1.pam',
        '-d', '150', OutDir + 'af2.pam', OutDir + 'af3.pam', OutDir + 'af4.pam', '-o', Base + '.webp']) and
        Run('/usr/bin/anim_dump', ['-folder', OutDir, '-prefix', Format('ad%d_', [J]), '-pam', Base + '.webp']) then
      begin
        Doc := LoadFileDoc(Base + '.webp');
        try
          Check(Doc.Count = 5, 'img2webp animation has 5 frames ' + Opt);
          for I := 0 to Doc.Count - 1 do
          begin
            R := ReadPAM(OutDir + Format('ad%d_%.4d.pam', [J, I]));
            if R = nil then Check(False, 'anim_dump frame missing')
            else
            begin
              if J = 0 then
                Check(SameVisible(R, Doc[I].Raster), Format('img2webp %s frame %d exact', [Opt, I + 1]))
              else
                Check(SameVisible(R, Doc[I].Raster) or (PSNRVisible(R, Doc[I].Raster) > 40),
                  Format('img2webp %s frame %d (PSNR vs anim_dump %.1f)', [Opt, I + 1, PSNRVisible(R, Doc[I].Raster)]));
              R.Free;
            end;
          end;
        finally
          Doc.Free;
        end;
      end
      else
        Check(False, 'img2webp/anim_dump failed');
    end;
  for I := 0 to High(Srcs) do Srcs[I].R.Free;
end;

(* optional fixture directory, e.g. files written by PIL *)
procedure TestFixtureDir(const Dir: string);
var
  SR: TSearchRec;
  Base: string;
  Doc: TImgDocument;
  R: TRaster;
  I, MaxE, N: Integer;
  Mean: Double;
  Exact: Boolean;
begin
  N := 0;
  if FindFirst(Dir + '*.webp', faAnyFile, SR) = 0 then
  begin
    repeat
      Base := Dir + ChangeFileExt(SR.Name, '');
      Exact := Pos('_ll', SR.Name) > 0;
      if FileExists(Base + '.pam') then
      begin
        CompareWithReference(Dir + SR.Name, Base + '.pam', '', Exact, SR.Name);
        Inc(N);
      end
      else if FileExists(Base + '.f0.pam') then
      begin
        Doc := LoadFileDoc(Dir + SR.Name);
        try
          I := 0;
          while FileExists(Base + Format('.f%d.pam', [I])) do
          begin
            R := ReadPAM(Base + Format('.f%d.pam', [I]));
            if I < Doc.Count then
            begin
              Diff(Doc[I].Raster, R, MaxE, Mean);
              if Exact then Check(MaxE = 0, Format('%s frame %d exact', [SR.Name, I + 1]))
              else Check((MaxE <= 12) and (Mean < 1), Format('%s frame %d (max %d mean %.3f)', [SR.Name, I + 1, MaxE, Mean]));
            end;
            R.Free;
            Inc(I);
          end;
          Check(I = Doc.Count, SR.Name + ' frame count');
          Inc(N);
        finally
          Doc.Free;
        end;
      end;
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  WriteLn('  fixture files checked in ', Dir, ': ', N);
end;

(* ---------- timing ---------- *)

procedure TestTiming;
var
  R, Back: TRaster;
  M: TMemoryStream;
  T0: TDateTime;
  I, Runs: Integer;
  Ms: Double;
  Src: string;
  F: TFileStream;
begin
  R := Photo(1920, 1080, False);
  try
    Src := OutDir + 'big.pam';
    M := nil;
    if HaveTools then
    begin
      WritePAM(R, Src);
      if Run('/usr/bin/cwebp', ['-quiet', '-q', '75', Src, '-o', OutDir + 'big_q75.webp']) then
      begin
        M := TMemoryStream.Create;
        M.LoadFromFile(OutDir + 'big_q75.webp');
      end;
    end;
    if M = nil then M := EncodeRaster(R, False, 75);
    try
      Runs := 3;
      T0 := Now;
      for I := 1 to Runs do
      begin
        M.Position := 0;
        Back := ReadWebPRaster(M);
        Back.Free;
      end;
      Ms := MilliSecondsBetween(Now, T0) / Runs;
      M.Position := 0;
      Back := ReadWebPRaster(M);
      WriteLn(Format('  decode 1920x1080 lossy (%d KB, PSNR %.2f dB): %.0f ms', [M.Size div 1024, PSNR(R, Back), Ms]));
      Back.Free;
      Check(Ms < 1000, 'lossy 1920x1080 decode under 1 s');
    finally
      M.Free;
    end;
    T0 := Now;
    M := EncodeRaster(R, False, 75);
    Ms := MilliSecondsBetween(Now, T0);
    Back := ReadWebPRaster(M);
    WriteLn(Format('  encode 1920x1080 lossy q75 (ours): %.0f ms, %d KB, PSNR %.2f dB', [Ms, M.Size div 1024, PSNR(R, Back)]));
    Back.Free;
    M.Free;
    T0 := Now;
    M := EncodeRaster(R, True, 100);
    WriteLn(Format('  encode 1920x1080 lossless (ours): %d ms, %d KB', [MilliSecondsBetween(Now, T0), M.Size div 1024]));
    try
      T0 := Now;
      M.Position := 0;
      Back := ReadWebPRaster(M);
      WriteLn(Format('  decode 1920x1080 lossless (ours): %d ms', [MilliSecondsBetween(Now, T0)]));
      Check(SameRaster(Back, R), 'big lossless round trip');
      Back.Free;
    finally
      M.Free;
    end;
    if HaveTools and Run('/usr/bin/cwebp', ['-quiet', '-lossless', Src, '-o', OutDir + 'big_ll.webp']) then
    begin
      F := TFileStream.Create(OutDir + 'big_ll.webp', fmOpenRead);
      try
        T0 := Now;
        Back := ReadWebPRaster(F);
        WriteLn(Format('  decode 1920x1080 lossless (cwebp, %d KB): %d ms', [F.Size div 1024, MilliSecondsBetween(Now, T0)]));
        Check(SameRaster(Back, R), 'cwebp big lossless decodes exactly');
        Back.Free;
      finally
        F.Free;
      end;
    end;
  finally
    R.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  OutDir := IncludeTrailingPathDelimiter(GetTempDir) + 'fmxpaint_webp_test' + PathDelim;
  if ParamCount > 0 then OutDir := IncludeTrailingPathDelimiter(ParamStr(1));
  ForceDirectories(OutDir);
  HaveTools := FileExists('/usr/bin/cwebp') and FileExists('/usr/bin/dwebp');
  HaveAnimTools := FileExists('/usr/bin/img2webp') and FileExists('/usr/bin/anim_dump');
  if not HaveTools then WriteLn('NOTE: cwebp/dwebp not found - cross-validation skipped (apt-get install webp)');
  if GetEnvironmentVariable('WEBP_ONLY') = 'cross' then
  begin
    TestCrossValidation;
    WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
    Halt(Ord(Failed > 0));
  end;
  WriteLn('lossless round trips...');
  TestLosslessRoundTrips;
  WriteLn('animation round trips...');
  TestAnimationRoundTrip(True);
  TestAnimationRoundTrip(False);
  WriteLn('lossy round trips...');
  TestLossyRoundTrip;
  WriteLn('fuzzing...');
  TestFuzz;
  if HaveTools then
  begin
    WriteLn('cross-validation with libwebp...');
    TestCrossValidation;
  end;
  if GetEnvironmentVariable('WEBP_FIXTURES') <> '' then
    TestFixtureDir(IncludeTrailingPathDelimiter(GetEnvironmentVariable('WEBP_FIXTURES')));
  WriteLn('timing...');
  TestTiming;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
  begin
    WriteLn('FAILED');
    Halt(1);
  end;
  WriteLn('PASS');
end.
