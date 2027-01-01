program TestFx18;

(*
  FMXPaint - fx18: Chisel Soft's edge pixels (ImgFxBevel.FxChiselSoftEdge,
  ImgLayerFx.BevelCoverage) and its cut at 16 bits, on small synthetic
  planes and documents.

  The rule was fitted on Photoshop-made files (the PhotoCraft corpus,
  MIT / Apache-2.0, bevel-*-chisel-soft; references only, not shipped);
  these checks pin it down without the files:
  - a pixel of partial alpha a sits (0.5 - a) x 4.5 from the cut, at most
    half a pixel either way: alpha 117 is 0.19 px outside, alpha 99 and
    less a full half pixel (as the binary distance had every edge pixel);
    the binary cut (alpha 128 both ways, fx17) still seeds the distance
    of the pixels beyond;
  - at 16 bits the cut is the 8-bit one: a 16-bit alpha is "128" when it
    rounds to 128 of 255 (32768 .. 33023 of 65535), so an 8-bit document
    and the same document at 16 bits render within a level, and 32767 is
    127.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgFxBevel, ImgLayers, ImgHiBit, ImgLayersHi;

var
  NPass, NFail: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(NPass)
  else
  begin
    Inc(NFail);
    WriteLn('FAIL: ', Msg);
  end;
end;

procedure TestEdgeRule;
const
  N = 7;
  Alpha: array[0..N - 1] of Double = (0, 0.25, 90 / 255, 117 / 255, 128 / 255, 0.75, 1);
var
  A, D: TFxSingleArray;
  I: Integer;
begin
  SetLength(A, N);
  SetLength(D, N);
  for I := 0 to N - 1 do
  begin
    A[I] := Alpha[I];
    D[I] := 7;
  end;
  FxChiselSoftEdge(A, N, D);
  Check(D[0] = 7, 'a clear pixel keeps its distance');
  Check(D[6] = 7, 'an opaque pixel keeps its distance');
  Check(Abs(D[1] - 0.5) < 1e-6, Format('alpha 0.25: half a pixel outside (%.4f)', [D[1]]));
  Check(Abs(D[2] - 0.5) < 1e-6, Format('alpha 90: half a pixel outside (%.4f)', [D[2]]));
  Check(Abs(D[3] - (0.5 - 117 / 255) * 4.5) < 1e-5, Format('alpha 117: (0.5 - a) x 4.5 = 0.185 (%.4f)', [D[3]]));
  Check((D[4] < 0) and (D[4] > -0.01), Format('alpha 128: just inside the cut (%.4f)', [D[4]]));
  Check(Abs(D[5] + 0.5) < 1e-6, Format('alpha 0.75: half a pixel inside (%.4f)', [D[5]]));
end;

(* a grey document, 72 x 72, one layer: an anti-aliased ring (outer
   radius 24, inner 11, centre 36.3, 35.7; 4 x 4 samples a pixel) with a
   Chisel Soft bevel of Style, size 10, light from 120 degrees *)
function RingDoc(Style: Integer): TImgDocument;
var
  O: TImgObject;
  E: TLayerEffect;
  X, Y, SX, SY, C: Integer;
  PX, PY, R: Double;
begin
  Result := TImgDocument.Create(72, 72, MakePixel(128, 128, 128, 255));
  O := Result.AddObject('ring');
  O.Raster.Clear(MakePixel(0, 0, 0, 0));
  for Y := 0 to 71 do
    for X := 0 to 71 do
    begin
      C := 0;
      for SY := 0 to 3 do
        for SX := 0 to 3 do
        begin
          PX := X + (SX + 0.5) / 4 - 36.3;
          PY := Y + (SY + 0.5) / 4 - 35.7;
          R := Sqrt(PX * PX + PY * PY);
          if (R <= 24) and (R >= 11) then Inc(C);
        end;
      if C > 0 then O.Raster[X, Y] := MakePixel(90, 120, 170, (C * 255 + 8) div 16);
    end;
  E := EnsureObjFx(O).AddNew(fxBevel);
  E.BevelStyle := Style;
  E.Technique := 2;
  E.Size := 10;
  E.UseGlobal := False;
  E.Angle := 120;
  Result.Changed;
end;

function Render8(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

function Render16(D: TImgDocument): TRaster;
var
  H: TRaster16;
begin
  H := TRaster16.Create(D.Width, D.Height);
  try
    HiLayersRender(D, H, IntRect(0, 0, D.Width, D.Height));
    Result := TRaster.Create(D.Width, D.Height);
    Raster16ToRaster(H, Result);
  finally
    H.Free;
  end;
end;

function MaxDiffAll(A, B: TRaster; out Count: Integer): Integer;
var
  I, V: Integer;
  P, Q: TPixel;
begin
  Result := 0;
  Count := 0;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    V := Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Abs(P.B - Q.B)));
    if V > 1 then Inc(Count);
    Result := Max(Result, V);
  end;
end;

function CountAlpha(D: TImgDocument; Lo, Hi: Integer): Integer;
var
  I: Integer;
  O: TImgObject;
begin
  O := D[1];
  Result := 0;
  for I := 0 to O.Raster.Width * O.Raster.Height - 1 do
    if (O.Raster.Data[I].A >= Lo) and (O.Raster.Data[I].A <= Hi) then Inc(Result);
end;

procedure TestDepths;
const
  Names: array[0..3] of string = ('outer', 'inner', 'emboss', 'pillow');
var
  St, N, M: Integer;
  D: TImgDocument;
  A8, A16: TRaster;
begin
  for St := 0 to 3 do
  begin
    D := RingDoc(St);
    try
      if St = 0 then
        Check(CountAlpha(D, 100, 160) > 8, Format('the ring has edge pixels near the cut (%d)', [CountAlpha(D, 100, 160)]));
      A8 := Render8(D);
      HiSetDocumentDepth(D, 16);
      A16 := Render16(D);
      try
        M := MaxDiffAll(A8, A16, N);
        Check(M <= 1, Format('%s Chisel Soft: 8 and 16 bits within a level (max %d, %d pixels over 1)', [Names[St], M, N]));
      finally
        A8.Free;
        A16.Free;
      end;
    finally
      D.Free;
    end;
  end;
end;

(* a grey 64 x 64 document at 16 bits: an opaque square 20..43 with a
   column of 16-bit alpha FA at x = 44, a Chisel Soft bevel of Style, size
   6, light from the left *)
function Soft16(Style: Integer; FA: Word): TRaster;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
  H: TRaster16;
begin
  D := TImgDocument.Create(64, 64, MakePixel(128, 128, 128, 255));
  try
    O := D.AddObject('s');
    O.Raster.Clear(MakePixel(0, 0, 0, 0));
    for Y := 20 to 43 do
    begin
      for X := 20 to 44 do O.Raster[X, Y] := MakePixel(90, 120, 170, 255);
    end;
    E := EnsureObjFx(O).AddNew(fxBevel);
    E.BevelStyle := Style;
    E.Technique := 2;
    E.Size := 6;
    E.UseGlobal := False;
    E.Angle := 180;
    HiSetDocumentDepth(D, 16);
    H := ObjHi(O);
    for Y := 20 to 43 do H.PixelPtr(44, Y)^.A := FA;
    if FA = 0 then
      for Y := 20 to 43 do H.PixelPtr(44, Y)^ := H.PixelPtr(50, Y)^;
    D.Changed;
    Result := Render16(D);
  finally
    D.Free;
  end;
end;

function MaxDiff(A, B: TRaster; X0, X1: Integer): Integer;
var
  X, Y: Integer;
  P, Q: TPixel;
begin
  Result := 0;
  for Y := 26 to 37 do
    for X := X0 to X1 do
    begin
      P := A[X, Y];
      Q := B[X, Y];
      Result := Max(Result, Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Abs(P.B - Q.B))));
    end;
end;

procedure TestCut16;
var
  O255, O32768, O32896, O33023, O33024, O32767, I0, I32767: TRaster;
begin
  (* outer bevel: beside the layer (x 46..60) every 16-bit alpha that
     rounds to 128 is as opaque; 32767 (127) is not *)
  O255 := Soft16(0, 65535);
  O32768 := Soft16(0, 32768);
  O32896 := Soft16(0, 32896);
  O33023 := Soft16(0, 33023);
  O32767 := Soft16(0, 32767);
  O33024 := Soft16(0, 33024);
  I0 := Soft16(1, 0);
  I32767 := Soft16(1, 32767);
  try
    Check(MaxDiff(O255, O32896, 46, 60) <= 1, Format('16-bit outer: 32896 (128) as opaque beside the layer (%d)', [MaxDiff(O255, O32896, 46, 60)]));
    Check(MaxDiff(O255, O32768, 46, 60) <= 1, Format('16-bit outer: 32768 rounds to 128 (%d)', [MaxDiff(O255, O32768, 46, 60)]));
    Check(MaxDiff(O255, O33023, 46, 60) <= 1, Format('16-bit outer: 33023 rounds to 128 (%d)', [MaxDiff(O255, O33023, 46, 60)]));
    Check(MaxDiff(O255, O32767, 46, 60) > 4, Format('16-bit outer: 32767 (127) is outside the cut (%d)', [MaxDiff(O255, O32767, 46, 60)]));
    Check(MaxDiff(O255, O33024, 46, 60) <= 1, Format('16-bit outer: 33024 (129) inside (%d)', [MaxDiff(O255, O33024, 46, 60)]));
    Check(MaxDiff(I0, I32767, 20, 42) = 0, Format('16-bit inner: 32767 (127) as clear on the layer (%d)', [MaxDiff(I0, I32767, 20, 42)]));
  finally
    O255.Free;
    O32768.Free;
    O32896.Free;
    O33023.Free;
    O32767.Free;
    O33024.Free;
    I0.Free;
    I32767.Free;
  end;
end;

(* the rule on a document: beside an edge column (x = 45, outer bevel),
   a column of alpha 117 is nearer the cut than one of 99 (seen on the
   column and the two pixels beside it, x = 44 .. 46), which is as far
   as one of 60 *)
procedure TestEdgeDoc;
var
  C117, C99, C60: TRaster;
begin
  C117 := Soft16(0, 117 * 257);
  C99 := Soft16(0, 99 * 257);
  C60 := Soft16(0, 60 * 257);
  try
    Check(MaxDiff(C99, C60, 45, 45) = 0, Format('outer Chisel Soft: beside alpha 99 as beside 60 (%d)', [MaxDiff(C99, C60, 45, 45)]));
    Check(MaxDiff(C117, C99, 44, 46) > 4, Format('outer Chisel Soft: alpha 117 nearer the cut than 99 (%d)', [MaxDiff(C117, C99, 44, 46)]));
  finally
    C117.Free;
    C99.Free;
    C60.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  TestEdgeRule;
  TestEdgeDoc;
  TestDepths;
  TestCut16;
  WriteLn(Format('TestFx18: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
