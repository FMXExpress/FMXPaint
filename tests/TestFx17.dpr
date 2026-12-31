program TestFx17;

(*
  FMXPaint - fx17: the chisel bevels' distance (ImgFxBevel.FxChamferChisel,
  ImgLayerFx.BevelCoverage), on small synthetic planes and documents.

  The rules were fitted on Photoshop-made files (the PhotoCraft corpus,
  MIT / Apache-2.0, bevel-*-chisel-hard / -soft; references only, not
  shipped); these checks pin them down without the files:
  - the distance is a 5 x 5 chamfer with Euclidean steps (1, sqrt 2,
    sqrt 5): exact along the axes, the diagonals and the (2, 1) knight
    lines, longer in between ((10, 2): 2 sqrt 5 + 6, not sqrt 104), from
    each edge pixel's own offset (0.5 - a outside, a - 0.5 inside);
  - Chisel Soft takes a pixel of alpha 128 as its cut: outside for the
    inside's distance (an inner bevel's shading on the layer is as if it
    were clear), inside for the outside's (an outer bevel's shading beside
    the layer is as if it were opaque); 127 and 129 are not.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgFxBevel, ImgLayers;

const
  PW = 40;
  PH = 40;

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

(* a clear PW x PH plane with one pixel of alpha V at (5, 5) *)
procedure OnePixel(V: Double; out A, D: TFxSingleArray);
var
  I: Integer;
begin
  SetLength(A, PW * PH);
  SetLength(D, PW * PH);
  for I := 0 to PW * PH - 1 do
  begin
    A[I] := 0;
    D[I] := 0;
  end;
  A[5 * PW + 5] := V;
end;

procedure TestChamferOutside;
var
  A, D: TFxSingleArray;
begin
  OnePixel(1, A, D);
  FxChamferChisel(A, PW, PH, True, False, D);
  Check(Abs(D[5 * PW + 15] - 9.5) < 1e-4, Format('axis (10, 0): 10 - 0.5 (%.4f)', [D[5 * PW + 15]]));
  Check(Abs(D[12 * PW + 12] - (7 * Sqrt(2) - 0.5)) < 1e-4, Format('diagonal (7, 7): exact (%.4f)', [D[12 * PW + 12]]));
  Check(Abs(D[9 * PW + 13] - (4 * Sqrt(5) - 0.5)) < 1e-4, Format('knight line (8, 4): exact (%.4f)', [D[9 * PW + 13]]));
  Check(Abs(D[7 * PW + 15] - (2 * Sqrt(5) + 6 - 0.5)) < 1e-4,
    Format('(10, 2): 2 sqrt 5 + 6, not sqrt 104 (%.4f)', [D[7 * PW + 15]]));
  Check(D[7 * PW + 15] > Sqrt(104) - 0.5 + 0.2, '(10, 2) measured longer than the exact distance');
  Check(Abs(D[5 * PW + 5]) < 1e-9, 'the opaque pixel itself untouched by the outside');
  (* a partial edge pixel carries its own offset, 0.5 - a *)
  OnePixel(0.25, A, D);
  D[5 * PW + 5] := 0.25;
  FxChamferChisel(A, PW, PH, True, False, D);
  Check(Abs(D[5 * PW + 15] - 10.25) < 1e-4, Format('partial seed: 10 + 0.5 - a (%.4f)', [D[5 * PW + 15]]));
  Check(Abs(D[5 * PW + 5] - 0.25) < 1e-6, 'a partial pixel keeps its own value');
end;

procedure TestChamferInside;
var
  A, D: TFxSingleArray;
  I: Integer;
begin
  OnePixel(0, A, D);
  for I := 0 to PW * PH - 1 do A[I] := 1;
  A[5 * PW + 5] := 0;
  FxChamferChisel(A, PW, PH, False, True, D);
  Check(Abs(D[7 * PW + 15] + (2 * Sqrt(5) + 6 - 0.5)) < 1e-4, Format('inside (10, 2): -(2 sqrt 5 + 5.5) (%.4f)', [D[7 * PW + 15]]));
  Check(Abs(D[5 * PW + 6] + 0.5) < 1e-4, Format('inside next to the hole: -0.5 (%.4f)', [D[5 * PW + 6]]));
  Check(Abs(D[5 * PW + 5]) < 1e-9, 'the clear pixel itself untouched by the inside');
end;

(* a grey document, an opaque square 20..43 with a column of alpha FA at
   x = 44 (none when FA = 0), a Chisel Soft bevel of Style, size 6, light
   from the left *)
function SoftDoc(Style: Integer; FA: Byte): TRaster;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  D := TImgDocument.Create(64, 64, MakePixel(128, 128, 128, 255));
  try
    O := D.AddObject('s');
    O.Raster.Clear(MakePixel(0, 0, 0, 0));
    for Y := 20 to 43 do
    begin
      for X := 20 to 43 do O.Raster[X, Y] := MakePixel(90, 120, 170, 255);
      if FA > 0 then O.Raster[44, Y] := MakePixel(90, 120, 170, FA);
    end;
    E := EnsureObjFx(O).AddNew(fxBevel);
    E.BevelStyle := Style;
    E.Technique := 2;
    E.Size := 6;
    E.UseGlobal := False;
    E.Angle := 180;
    D.Changed;
    Result := TRaster.Create(D.Width, D.Height);
    D.Composite(Result, False);
  finally
    D.Free;
  end;
end;

(* the largest channel difference between two renders over x0..x1 on the
   rows 26..37 *)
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

procedure TestSoftCut;
var
  N0, N127, N128, N129, N255: TRaster;
  O128, O127, O255: TRaster;
begin
  (* inner bevel: on the layer (x 20..42) a column of 128 is as clear *)
  N0 := SoftDoc(1, 0);
  N128 := SoftDoc(1, 128);
  N129 := SoftDoc(1, 129);
  N127 := SoftDoc(1, 127);
  try
    Check(MaxDiff(N0, N128, 20, 42) = 0, Format('inner Chisel Soft: alpha 128 counts as clear inside (%d)', [MaxDiff(N0, N128, 20, 42)]));
    Check(MaxDiff(N0, N127, 20, 42) = 0, 'inner Chisel Soft: alpha 127 is clear');
    Check(MaxDiff(N0, N129, 20, 42) > 0, 'inner Chisel Soft: alpha 129 moves the edge');
  finally
    N0.Free;
    N128.Free;
    N129.Free;
    N127.Free;
  end;
  (* outer bevel: beside the layer (x 46..60) a column of 128 is as opaque *)
  O255 := SoftDoc(0, 255);
  O128 := SoftDoc(0, 128);
  O127 := SoftDoc(0, 127);
  try
    Check(MaxDiff(O255, O128, 46, 60) = 0, Format('outer Chisel Soft: alpha 128 counts as opaque outside (%d)', [MaxDiff(O255, O128, 46, 60)]));
    Check(MaxDiff(O255, O127, 46, 60) > 0, 'outer Chisel Soft: alpha 127 does not');
  finally
    O255.Free;
    O128.Free;
    O127.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  TestChamferOutside;
  TestChamferInside;
  TestSoftCut;
  WriteLn(Format('TestFx17: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
