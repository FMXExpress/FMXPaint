program AvifCheck;

(* Cross-compiler check for the native AVIF codec: decodes every .avif in a
   folder and prints a pixel hash, then encodes each picture at quality 100
   and 60 and prints the hash of the encoded bytes. Run the FPC and the
   Delphi Win32/Win64 builds on the same folder; all output must be equal.
   Lossless round trips are also checked for exactness. *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgAv1Image in '..\..\src\ImgAv1Image.pas',
  ImgAv1Tables in '..\..\src\ImgAv1Tables.pas',
  ImgAv1Recon in '..\..\src\ImgAv1Recon.pas',
  ImgAv1Post in '..\..\src\ImgAv1Post.pas',
  ImgAv1Dec in '..\..\src\ImgAv1Dec.pas',
  ImgAv1Enc in '..\..\src\ImgAv1Enc.pas',
  ImgHeif in '..\..\src\ImgHeif.pas',
  ImgAvif in '..\..\src\ImgAvif.pas';

function Fnv(H: Cardinal; P: PByte; N: Integer): Cardinal;
var
  I: Integer;
begin
  {$Q-}{$R-}
  for I := 0 to N - 1 do
  begin
    H := (H xor P^) * 16777619;
    Inc(P);
  end;
  Result := H;
end;

function RasterHash(R: TRaster): Cardinal;
var
  Y: Integer;
begin
  Result := 2166136261;
  for Y := 0 to R.Height - 1 do
    Result := Fnv(Result, PByte(R.PixelPtr(0, Y)), R.Width * 4);
end;

function ImageHash(const Img: TAv1Image): Cardinal;
var
  P, Y: Integer;
begin
  Result := 2166136261;
  for P := 0 to 2 do
    if Length(Img.Planes[P].Data) > 0 then
      for Y := 0 to Img.Planes[P].Height - 1 do
        Result := Fnv(Result, PByte(@Img.Planes[P].Data[Y * Img.Planes[P].Stride]), Img.Planes[P].Width * 2);
end;

(* integer-only input: isolates the encoder from the colour conversion *)
procedure EncoderOnly;
var
  Img: TAv1Image;
  Opts: TAv1EncodeOptions;
  Info: TAv1StreamInfo;
  B: TBytes;
  P, X, Y, Q, Sp: Integer;
begin
  Av1InitImage(Img, 160, 120, 8, False, 1, 1);
  for P := 0 to 2 do
    for Y := 0 to Img.Planes[P].Height - 1 do
      for X := 0 to Img.Planes[P].Width - 1 do
        Img.Planes[P].Data[Y * Img.Planes[P].Stride + X] :=
          ((X * 7 + Y * 3 + P * 50) xor (X * Y)) and 255;
  for Q := 0 to 4 do
    for Sp := 0 to 2 do
    begin
      Opts.Quality := 20 + Q * 20;
      Opts.Speed := 2 + Sp * 4;
      B := Av1EncodeStill(Img, Opts, Info);
      Writeln('enc-only q', Opts.Quality, ' s', Opts.Speed, ': ', IntToHex(Fnv(2166136261, @B[0], Length(B)), 8), '/', Length(B));
    end;
end;

function SameRaster(A, B: TRaster): Boolean;
var
  Y: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if Result then
    for Y := 0 to A.Height - 1 do
      if not CompareMem(A.PixelPtr(0, Y), B.PixelPtr(0, Y), A.Width * 4) then
        Exit(False);
end;

var
  SR: TSearchRec;
  Dir: string;
  FS: TFileStream;
  MS: TMemoryStream;
  R, R2: TRaster;
  Fails, Files: Integer;
  T0: TDateTime;
  Yuv: TAv1Image;
(* AvifCheck --big file.avif: decode, encode at quality 85 speed 10 with
   the default thread count, print hash, size and time *)
procedure BigFile(const FN: string);
var
  FS: TFileStream;
  MS: TMemoryStream;
  R: TRaster;
  T0: Int64;
begin
  FS := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    R := LoadAvifRaster(FS);
  finally
    FS.Free;
  end;
  MS := TMemoryStream.Create;
  try
    T0 := TThread.GetTickCount64;
    SaveAvifRaster(R, MS, 85, 10, False);
    T0 := Int64(TThread.GetTickCount64) - T0;
    Writeln(ExtractFileName(FN), ' ', R.Width, 'x', R.Height, ' dec=', IntToHex(RasterHash(R), 8),
      ' threads=', Av1EncodeThreads,
      ' q85 s10: ', MS.Size, ' bytes hash=', IntToHex(Fnv(2166136261, MS.Memory, MS.Size), 8), ' ', T0, ' ms');
  finally
    MS.Free;
    R.Free;
  end;
end;

begin
  if ParamStr(1) = '--big' then
  begin
    if ParamStr(3) <> '' then
      Av1EncodeThreads := StrToIntDef(ParamStr(3), 0);
    BigFile(ParamStr(2));
    Exit;
  end;
  EncoderOnly;
  Dir := IncludeTrailingPathDelimiter(ParamStr(1));
  Fails := 0;
  Files := 0;
  if FindFirst(Dir + '*.avif', faAnyFile, SR) = 0 then
  try
    repeat
      Inc(Files);
      Write(SR.Name, ': ');
      try
        FS := TFileStream.Create(Dir + SR.Name, fmOpenRead or fmShareDenyNone);
        try
          T0 := Now;
          R := LoadAvifRaster(FS);
        finally
          FS.Free;
        end;
        try
          Write(R.Width, 'x', R.Height, ' dec=', IntToHex(RasterHash(R), 8));
          if R.Width * R.Height <= 1000000 then
          begin
            MS := TMemoryStream.Create;
            try
              SaveAvifRaster(R, MS, 100, 8, False);
              Write(' q100=', IntToHex(Fnv(2166136261, MS.Memory, MS.Size), 8));
              MS.Position := 0;
              R2 := LoadAvifRaster(MS);
              try
                if SameRaster(R, R2) then Write(' lossless-ok')
                else
                begin
                  Write(' LOSSLESS-MISMATCH');
                  Inc(Fails);
                end;
              finally
                R2.Free;
              end;
              AvifRasterToYuv(R, 6, True, 1, 1, Yuv);
              Write(' yuv=', IntToHex(ImageHash(Yuv), 8));
              MS.Clear;
              SaveAvifRaster(R, MS, 60, 8, False);
              Write(' q60=', IntToHex(Fnv(2166136261, MS.Memory, MS.Size), 8), '/', MS.Size);
            finally
              MS.Free;
            end;
          end;
        finally
          R.Free;
        end;
        Writeln;
      except
        on E: Exception do
          Writeln(E.ClassName, ': ', E.Message);
      end;
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  Writeln(Files, ' files, ', Fails, ' failures');
end.
