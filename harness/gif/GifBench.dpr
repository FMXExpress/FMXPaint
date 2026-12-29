program GifBench;

(*
  FMXPaint GIF benchmark tool (Free Pascal console, not part of the app).
    GifBench enc <raw.rgb> <w> <h> <frames> <delayms> <out.gif> [opts]
      raw.rgb: interleaved 8-bit RGB frames (ffmpeg -pix_fmt rgb24 -f rawvideo)
      opts: lossy=N colors=N dither=none|ordered|fs opt=0|1 pal=auto|global|local
    GifBench reopt <in.gif> <out.gif> [opts]   (decode, then re-encode)
    GifBench scan <in.gif>
  Prints bytes and milliseconds.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

uses
  SysUtils, Classes, Math, DateUtils, ImgCore, ImgGif;

procedure ApplyOpts(A: TGifAnimation; First: Integer);
var
  I: Integer;
  K, V: string;
begin
  A.Optimize := True;
  A.Lossy := 0;
  A.Dither := gdFloydSteinberg;
  A.MaxColors := 256;
  for I := First to ParamCount do
  begin
    K := ParamStr(I);
    V := Copy(K, Pos('=', K) + 1, MaxInt);
    K := Copy(K, 1, Pos('=', K) - 1);
    if K = 'lossy' then A.Lossy := StrToInt(V)
    else if K = 'colors' then A.MaxColors := StrToInt(V)
    else if K = 'opt' then A.Optimize := V = '1'
    else if K = 'dither' then
    begin
      if V = 'none' then A.Dither := gdNone
      else if V = 'ordered' then A.Dither := gdOrdered
      else A.Dither := gdFloydSteinberg;
    end
    else if K = 'pal' then
    begin
      if V = 'global' then A.PaletteMode := gpGlobal
      else if V = 'local' then A.PaletteMode := gpLocal
      else A.PaletteMode := gpAuto;
    end;
  end;
end;

procedure Report(A: TGifAnimation; const OutFN: string; T0: TDateTime);
var
  M: TMemoryStream;
  T1: TDateTime;
begin
  M := TMemoryStream.Create;
  try
    A.SaveToStream(M);
    T1 := Now;
    M.SaveToFile(OutFN);
    WriteLn(Format('bytes=%d ms=%d frames=%d local=%d hold=%d lossyframes=%d written=%d full=%d',
      [M.Size, MilliSecondsBetween(T1, T0), A.FrameCount, A.LastStats.LocalPalettes,
       A.LastStats.HoldPixels, A.LastStats.LossyFrames, A.LastStats.PixelsWritten, A.LastStats.PixelsFull]));
  finally
    M.Free;
  end;
end;

procedure DoEnc;
var
  FS: TFileStream;
  W, H, N, Delay, I, K: Integer;
  A: TGifAnimation;
  Buf: TBytes;
  R: TRaster;
  P: PPixel;
  T0: TDateTime;
begin
  W := StrToInt(ParamStr(3)); H := StrToInt(ParamStr(4));
  N := StrToInt(ParamStr(5)); Delay := StrToInt(ParamStr(6));
  A := TGifAnimation.Create;
  FS := TFileStream.Create(ParamStr(2), fmOpenRead);
  try
    SetLength(Buf, W * H * 3);
    for I := 0 to N - 1 do
    begin
      if FS.Read(Buf[0], Length(Buf)) < Length(Buf) then Break;
      R := TRaster.Create(W, H);
      P := R.PixelPtr(0, 0);
      for K := 0 to W * H - 1 do
      begin
        P^ := MakePixel(Buf[K * 3], Buf[K * 3 + 1], Buf[K * 3 + 2]);
        Inc(P);
      end;
      A.AddFrame(R, Delay);
    end;
    ApplyOpts(A, 8);
    T0 := Now;
    Report(A, ParamStr(7), T0);
  finally
    FS.Free;
    A.Free;
  end;
end;

procedure DoReopt;
var
  A: TGifAnimation;
  T0: TDateTime;
begin
  A := TGifAnimation.Create;
  try
    A.LoadFromFile(ParamStr(2));
    A.Transparent := A.HasTransparentPixels;
    ApplyOpts(A, 4);
    T0 := Now;
    Report(A, ParamStr(3), T0);
  finally
    A.Free;
  end;
end;

procedure DoScan;
var
  Info: TGifInfo;
  T0: TDateTime;
begin
  T0 := Now;
  if not GifScanFile(ParamStr(2), Info) then WriteLn('not a GIF');
  WriteLn(Format('w=%d h=%d frames=%d loop=%d dur=%d trunc=%d decoded=%d ms=%d',
    [Info.Width, Info.Height, Info.FrameCount, Info.LoopCount, Info.TotalDurationMs,
     Ord(Info.Truncated), Info.DecodedBytes, MilliSecondsBetween(Now, T0)]));
end;

begin
  if ParamStr(1) = 'enc' then DoEnc
  else if ParamStr(1) = 'reopt' then DoReopt
  else if ParamStr(1) = 'scan' then DoScan
  else WriteLn('usage: see source');
end.
