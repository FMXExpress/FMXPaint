program TestPlugIn16;

(*
  FMXPaint - filter plug-ins (.8bf) on 16-bit images (Img8bfHi, used by
  app/FP8bf.pas): PiPL mode flags and enable expressions, the 0..32768
  scale of 16-bit plug-in data, plane buffers in and out (tiles, padding,
  untouched samples keep their exact value), and the result blended into
  the 16-bit object through a selection with the proxy rounded from it.
  A simulated plug-in (invert, on the red plane only, in tiles) stands in
  for a real one; app/FP8bf.pas drives harness/pshost/TestFilter.8bf the
  same way on Windows.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgHiBit, Img8bfHi;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

procedure TestPipl;
var
  B: array[0..1] of Byte;
begin
  (* RGB (mode 3) and RGB48 (mode 11), the first mode in the high bit *)
  B[0] := $10;
  B[1] := $10;
  Check(PiplModeSupports(@B[0], 2, PsModeRGB) and PiplModeSupports(@B[0], 2, PsModeRGB48),
    'mode flags $10 $10: RGB and RGB48');
  B[1] := $00;
  Check(PiplModeSupports(@B[0], 2, PsModeRGB) and not PiplModeSupports(@B[0], 2, PsModeRGB48),
    'mode flags $10 $00: RGB only');
  B[0] := $FF;
  B[1] := $EF;
  Check(not PiplModeSupports(@B[0], 2, PsModeRGB48), 'every mode but RGB48: not RGB48');
  Check(not PiplModeSupports(@B[0], 1, PsModeRGB48), 'a one-byte mode property has no RGB48 flag');
  Check(PiplEnableSupportsRGB48('in (PSHOP_ImageMode, RGBMode, RGB48Mode)'), 'enable expression with RGB48Mode');
  Check(not PiplEnableSupportsRGB48('PSHOP_ImageMode == RGBMode'), 'enable expression for 8-bit RGB only');
  Check(PiplEnableSupportsRGB48('PSHOP_ImageMode == RGBMode && PSHOP_ImageDepth == 16'),
    'enable expression with RGB and depth 16');
end;

procedure TestScale;
var
  V, E, Bad: Integer;
begin
  Check((Ps16FromHi(0) = 0) and (Ps16FromHi(65535) = PsMax16) and (Ps16ToHi(PsMax16) = 65535) and
    (Ps16ToHi(0) = 0) and (Ps16FromHi(32768) = 16384), 'black, white and middle grey on the 0..32768 scale');
  E := 0;
  for V := 0 to 65535 do E := Max(E, Abs(Ps16ToHi(Ps16FromHi(V)) - V));
  Check(E <= 1, Format('16 bits -> plug-in -> 16 bits within 1 (max %d)', [E]));
  Bad := 0;
  for V := 0 to PsMax16 do
    if Ps16FromHi(Ps16ToHi(V)) <> V then Inc(Bad);
  Check(Bad = 0, 'every plug-in value comes back unchanged');
end;

function MakeHi(W, H: Integer): TRaster16;
var
  X, Y: Integer;
begin
  Result := TRaster16.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result.Pixels[X, Y] := MakePixel16((X * 1311 + Y * 7) and $FFFF, (Y * 1601 + X * 3) and $FFFF,
        ((X + Y) * 811) and $FFFF, 40000 + X * 13);
end;

(* the simulated plug-in: rows of planes Lo..Hi through the buffers in
   tiles of TileRows; red := 32768 - red, other planes copied *)
procedure RunInvertRed(Src, Dst: TRaster16; Lo, Hi, TileRows: Integer);
var
  Y0, Y1, X, Y, N, K: Integer;
  InB, OutB: TWordBuf;
begin
  N := Hi - Lo + 1;
  Y0 := 0;
  while Y0 < Src.Height do
  begin
    Y1 := Min(Src.Height, Y0 + TileRows);
    PsFill16(Src, 0, Y0, Src.Width, Y1, Lo, Hi, True, -1, InB);
    PsFill16(Dst, 0, Y0, Src.Width, Y1, Lo, Hi, True, -1, OutB);
    for Y := 0 to Y1 - Y0 - 1 do
      for X := 0 to Src.Width - 1 do
      begin
        K := (Y * Src.Width + X) * N;
        if Lo = 0 then OutB[K] := PsMax16 - InB[K];
      end;
    PsFlush16(Dst, Src, 0, Y0, Src.Width, Y1, Lo, Hi, OutB, Src.Width * N);
    Y0 := Y1;
  end;
end;

procedure TestBuffers;
var
  Src, Dst: TRaster16;
  Buf: TWordBuf;
  X, Y, E, Bad: Integer;
  P, Q: TPixel16;
begin
  Src := MakeHi(50, 37);
  Dst := Src.Clone;
  try
    (* a tile reaching past the edges: repeated edge pixels, or the pad value *)
    PsFill16(Src, -2, -1, 3, 2, 0, 3, True, -1, Buf);
    Check(Length(Buf) = 5 * 3 * 4, 'a 5 x 3 tile of 4 planes holds 60 samples');
    Check((Buf[0] = Ps16FromHi(Src.Pixels[0, 0].R)) and (Buf[3] = Ps16FromHi(Src.Pixels[0, 0].A)) and
      (Buf[(1 * 5 + 4) * 4 + 1] = Ps16FromHi(Src.Pixels[2, 0].G)), 'samples and repeated edges, planes interleaved R G B A');
    PsFill16(Src, -2, 0, 1, 1, 0, 2, False, 255, Buf);
    Check((Buf[0] = PsMax16) and (Buf[6] = Ps16FromHi(Src.Pixels[0, 0].R)), 'pad value 255 = 32768 outside the image');
    RunInvertRed(Src, Dst, 0, 2, 16);
    E := 0;
    Bad := 0;
    for Y := 0 to Src.Height - 1 do
      for X := 0 to Src.Width - 1 do
      begin
        P := Src.Pixels[X, Y];
        Q := Dst.Pixels[X, Y];
        E := Max(E, Abs(Integer(Q.R) - (65535 - Integer(P.R))));
        if (Q.G <> P.G) or (Q.B <> P.B) or (Q.A <> P.A) then Inc(Bad);
      end;
    Check(E <= 2, Format('inverted red at 16 bits within 2 of 65535 - v (max %d)', [E]));
    Check(Bad = 0, 'the planes the plug-in left alone keep their exact 16-bit values');
    Check(CountValues16(Dst, 2) > 256, Format('the result keeps more than 256 levels (%d red values)',
      [CountValues16(Dst, 2)]));
  finally
    Src.Free;
    Dst.Free;
  end;
end;

procedure TestCommit;
var
  D: TImgDocument;
  O: TImgObject;
  Src, Dst: TRaster16;
  Mask: TMaskBytes;
  X, Y, W, H: Integer;
  Ok, OkProxy: Boolean;
  S, T, R: TPixel16;
begin
  W := 30;
  H := 20;
  D := TImgDocument.Create(W, H, clWhitePx);
  try
    HiSetDocumentDepth(D, 16);
    O := D[0];
    Src := MakeHi(W, H);
    ObjHi(O).Assign(Src);
    HiUpdateProxy(O);
    Dst := Src.Clone;
    RunInvertRed(Src, Dst, 0, 3, 7);
    SetLength(Mask, W * H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        if X < 10 then Mask[Y * W + X] := 0
        else if X < 20 then Mask[Y * W + X] := 128
        else Mask[Y * W + X] := 255;
    PsCommit16(O, Src, Dst, Mask, True);
    Ok := True;
    OkProxy := True;
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        S := Src.Pixels[X, Y];
        T := Dst.Pixels[X, Y];
        R := ObjHi(O).Pixels[X, Y];
        if X < 10 then Ok := Ok and CompareMem(@R, @S, SizeOf(R))
        else if X >= 20 then Ok := Ok and CompareMem(@R, @T, SizeOf(R))
        else Ok := Ok and (Abs(Integer(R.R) - (Integer(S.R) * 127 + Integer(T.R) * 128) div 255) <= 1) and
          (R.G = S.G);
        if (O.Raster[X, Y].R <> To8(R.R)) or (O.Raster[X, Y].A <> To8(R.A)) then OkProxy := False;
      end;
    Check(Ok, 'committed through a selection: unselected = before, selected = the result, half = the mix');
    Check(OkProxy, 'the 8-bit proxy is rounded from the new 16-bit pixels');
    Src.Free;
    Dst.Free;
  finally
    D.Free;
  end;
end;

begin
  TestPipl;
  TestScale;
  TestBuffers;
  TestCommit;
  WriteLn(Format('TestPlugIn16: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
