program TestFx19;

(*
  FMXPaint - fx19: Chisel Soft's outside distance seeded by the partly
  covered pixels outside the cut (ImgFxBevel.FxChiselSoftOuter,
  ImgLayerFx.BevelCoverage), and the shared chamfer sweep
  (FxChamferSweep, used by FxChamferChisel), on small synthetic planes and
  documents.

  The rule was fitted on Photoshop-made files (the PhotoCraft corpus,
  MIT / Apache-2.0, bevel-*-chisel-soft; references only, not shipped);
  these checks pin it down without the files:
  - a pixel of alpha a below the cut (0 < a < 0.5) starts the outside
    distance at (0.465 - a) x 10, at most half a pixel either way: alpha
    124 sits 0.21 px inside, so the pixel beyond it is 0.79 px out (the
    binary cut put it at 1.5); alpha 99 and less start at half a pixel,
    as far as the binary cut's own pixels already reached them;
  - the pixels inside the cut still start it at -0.5, and the pixels at or
    above the cut keep the distance they had;
  - the chamfer itself (5 x 5, Euclidean steps) is unchanged: it equals a
    relaxation of the same steps run to convergence;
  - on a document, an outer Chisel Soft beside a column of alpha 124 is
    nearer the cut than beside 99, and 8 and 16 bits agree within a level.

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

(* one row: an opaque pixel, then alpha P, then clear pixels *)
procedure Row(P: Double; out A, D: TFxSingleArray);
var
  I: Integer;
begin
  SetLength(A, 7);
  SetLength(D, 7);
  for I := 0 to 6 do
  begin
    A[I] := 0;
    D[I] := 7;
  end;
  A[0] := 1;
  A[1] := P;
  FxChiselSoftOuter(A, 7, 1, D);
end;

procedure TestSeeds;
var
  A, D: TFxSingleArray;
begin
  Row(124 / 255, A, D);
  Check(D[0] = 7, 'an opaque pixel keeps its distance');
  Check(Abs(D[1] - (0.465 - 124 / 255) * 10) < 1e-5, Format('alpha 124 starts at (0.465 - a) x 10 = -0.21 (%.4f)', [D[1]]));
  Check(Abs(D[2] - (1 + (0.465 - 124 / 255) * 10)) < 1e-5, Format('beyond alpha 124: 0.79 px (%.4f)', [D[2]]));
  Check(Abs(D[3] - (2 + (0.465 - 124 / 255) * 10)) < 1e-5, Format('two beyond alpha 124: 1.79 px (%.4f)', [D[3]]));
  Row(0.45, A, D);
  Check(Abs(D[2] - 1.15) < 1e-5, Format('beyond alpha 0.45: 1.15 px (%.4f)', [D[2]]));
  Row(99 / 255, A, D);
  Check(Abs(D[1] - 0.5) < 1e-6, Format('alpha 99 starts half a pixel out (%.4f)', [D[1]]));
  Check(Abs(D[2] - 1.5) < 1e-6, Format('beyond alpha 99: 1.5 px, as the binary cut had it (%.4f)', [D[2]]));
  Row(0.3, A, D);
  Check(Abs(D[2] - 1.5) < 1e-6, Format('beyond alpha 0.3: 1.5 px (%.4f)', [D[2]]));
  Row(128 / 255, A, D);
  Check(D[1] = 7, 'alpha 128 (at the cut) keeps its distance');
  Check(Abs(D[2] - 0.5) < 1e-6, Format('beyond alpha 128: half a pixel (%.4f)', [D[2]]));
  Row(0.02, A, D);
  Check(Abs(D[2] - 1.5) < 1e-6, Format('beyond a faint pixel: 1.5 px (%.4f)', [D[2]]));
  (* diagonal: the seed reaches the next row by sqrt 2 *)
  SetLength(A, 9);
  SetLength(D, 9);
  FillChar(A[0], 9 * SizeOf(Single), 0);
  FillChar(D[0], 9 * SizeOf(Single), 0);
  A[0] := 124 / 255;
  FxChiselSoftOuter(A, 3, 3, D);
  Check(Abs(D[4] - (Sqrt(2) + (0.465 - 124 / 255) * 10)) < 1e-5, Format('diagonal: sqrt 2 beyond alpha 124 (%.4f)', [D[4]]));
  Check(Abs(D[7] - (Sqrt(5) + (0.465 - 124 / 255) * 10)) < 1e-5, Format('knight step: sqrt 5 beyond alpha 124 (%.4f)', [D[7]]));
end;

(* FxChamferChisel on a pseudo-random binary plane equals the same
   5 x 5 steps relaxed until nothing changes *)
procedure TestChamferUnchanged;
const
  W = 23;
  H = 17;
var
  A, D, R: TFxSingleArray;
  I, X, Y, DX, DY, NX, NY, Seed: Integer;
  Changed: Boolean;
  T, MaxErr: Double;
begin
  SetLength(A, W * H);
  SetLength(D, W * H);
  SetLength(R, W * H);
  Seed := 12345;
  for I := 0 to W * H - 1 do
  begin
    Seed := (Seed * 1103515245 + 12345) and $7FFFFFFF;
    if (Seed shr 16) mod 9 = 0 then A[I] := 1 else A[I] := 0;
    D[I] := 0;
    if A[I] > 0 then R[I] := -0.5 else R[I] := 1e9;
  end;
  FxChamferChisel(A, W, H, True, False, D);
  repeat
    Changed := False;
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        for DY := -2 to 2 do
          for DX := -2 to 2 do
          begin
            if (DX = 0) and (DY = 0) then Continue;
            if (Abs(DX) = 2) and (Abs(DY) <> 1) then Continue;
            if (Abs(DY) = 2) and (Abs(DX) <> 1) then Continue;
            NX := X + DX;
            NY := Y + DY;
            if (NX < 0) or (NY < 0) or (NX >= W) or (NY >= H) then Continue;
            T := R[NY * W + NX] + Sqrt(DX * DX + DY * DY);
            if T < R[Y * W + X] - 1e-6 then
            begin
              R[Y * W + X] := T;
              Changed := True;
            end;
          end;
  until not Changed;
  MaxErr := 0;
  for I := 0 to W * H - 1 do
    if A[I] <= 0 then MaxErr := Max(MaxErr, Abs(D[I] - R[I]));
  Check(MaxErr < 1e-4, Format('FxChamferChisel: the 5 x 5 chamfer, as a relaxation to convergence (max %.6f)', [MaxErr]));
end;

(* a grey 64 x 64 document: an opaque square 20..43 with a column of alpha
   CA at x = 44, an outer Chisel Soft of size 6, light from the left;
   16 bits when Hi *)
function SoftCol(CA: Integer; Hi: Boolean): TRaster;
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
      for X := 20 to 43 do O.Raster[X, Y] := MakePixel(90, 120, 170, 255);
      O.Raster[44, Y] := MakePixel(90, 120, 170, CA);
    end;
    E := EnsureObjFx(O).AddNew(fxBevel);
    E.BevelStyle := 0;
    E.Technique := 2;
    E.Size := 6;
    E.UseGlobal := False;
    E.Angle := 180;
    D.Changed;
    Result := TRaster.Create(64, 64);
    if Hi then
    begin
      HiSetDocumentDepth(D, 16);
      H := TRaster16.Create(64, 64);
      try
        HiLayersRender(D, H, IntRect(0, 0, 64, 64));
        Raster16ToRaster(H, Result);
      finally
        H.Free;
      end;
    end
    else
      D.Composite(Result, False);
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

procedure TestDoc;
var
  C124, C99, C60, H124: TRaster;
begin
  C124 := SoftCol(124, False);
  C99 := SoftCol(99, False);
  C60 := SoftCol(60, False);
  H124 := SoftCol(124, True);
  try
    Check(MaxDiff(C99, C60, 45, 60) = 0, Format('outer Chisel Soft: beyond alpha 99 as beyond 60 (%d)', [MaxDiff(C99, C60, 45, 60)]));
    Check(MaxDiff(C124, C99, 45, 46) > 4, Format('outer Chisel Soft: beyond alpha 124 nearer the cut than beyond 99 (%d)', [MaxDiff(C124, C99, 45, 46)]));
    Check(MaxDiff(C124, H124, 0, 63) <= 1, Format('alpha 124 column: 8 and 16 bits within a level (%d)', [MaxDiff(C124, H124, 0, 63)]));
  finally
    C124.Free;
    C99.Free;
    C60.Free;
    H124.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  TestSeeds;
  TestChamferUnchanged;
  TestDoc;
  WriteLn(Format('TestFx19: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
