program TestStroke15;

(*
  FMXPaint - stroke15: a masked layer's alpha as an 8-bit value under its
  effects, and the reach of the emboss and pillow emboss chisels
  (ImgLayerFx, ImgFxBevel), on small synthetic documents and planes.

  The rules were fitted on Photoshop-made files (TwelveMonkeys
  fruit-cmyk-MeSa-resource.psd, BSD; psd-tools' effects/effect-enums.psd,
  MIT); these checks pin them down without the files:
  - a layer's alpha times its mask under half an 8-bit level is no shape
    at all (no stroke round it); at a level or more it is;
  - a Chisel Hard / Soft emboss or pillow emboss reaches half its size
    rounded half up, as the smooth ones do (size 7: 4); the other styles
    reach their whole size;
  - Chisel Soft measures its distance on the layer's alpha thresholded at
    a half (PhotoCraft chisel-soft files, MIT): a fringe under half
    coverage leaves its shading on the layer unchanged, while Chisel
    Hard's (the least distance plus each edge pixel's own offset) moves.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgFxBevel, ImgLayers;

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

(* a white document; a layer of alpha LA in 20..43 x 20..43 under a mask
   of MV there (255 elsewhere), with a black 3 px outside stroke *)
function MaskedDoc(LA, MV: Byte): TImgDocument;
var
  O: TImgObject;
  E: TLayerEffect;
  M: TLayerMask;
  X, Y: Integer;
begin
  Result := TImgDocument.Create(64, 64, MakePixel(255, 255, 255, 255));
  O := Result.AddObject('s');
  O.Raster.Clear(MakePixel(0, 0, 0, 0));
  for Y := 20 to 43 do
    for X := 20 to 43 do O.Raster[X, Y] := MakePixel(90, 120, 170, LA);
  M := TLayerMask.CreateMask(64, 64, 255);
  M.Left := 0;
  M.Top := 0;
  M.DefaultColor := 255;
  M.OwnerLeft := O.Left;
  M.OwnerTop := O.Top;
  for Y := 20 to 43 do
    for X := 20 to 43 do M.Raster[X, Y] := MakePixel(MV, MV, MV, 255);
  O.LayerMask := M;
  E := EnsureObjFx(O).AddNew(fxStroke);
  E.Size := 3;
  E.Position := 0;
  E.Color := MakePixel(0, 0, 0);
  Result.Changed;
end;

(* the darkest pixel of the composite outside the layer's square *)
function DarkestBeside(LA, MV: Byte): Integer;
var
  D: TImgDocument;
  R: TRaster;
  X, Y: Integer;
  P: TPixel;
begin
  Result := 255;
  D := MaskedDoc(LA, MV);
  R := TRaster.Create(D.Width, D.Height);
  try
    D.Composite(R, False);
    for Y := 0 to R.Height - 1 do
      for X := 0 to R.Width - 1 do
        if (X < 20) or (X > 43) or (Y < 20) or (Y > 43) then
        begin
          P := R[X, Y];
          Result := Min(Result, Min(P.R, Min(P.G, P.B)));
        end;
  finally
    R.Free;
    D.Free;
  end;
end;

procedure TestMaskedAlpha;
begin
  (* 100/255 x 1/255: 0.39 of a level -> nothing *)
  Check(DarkestBeside(100, 1) = 255, Format('masked alpha under half a level: no stroke (darkest %d)', [DarkestBeside(100, 1)]));
  (* 100/255 x 3/255: 1.18 levels -> a shape, stroked *)
  Check(DarkestBeside(100, 3) < 128, Format('masked alpha of a level: stroked (darkest %d)', [DarkestBeside(100, 3)]));
  (* no mask in the way: an opaque layer is stroked in full *)
  Check(DarkestBeside(255, 255) = 0, 'opaque layer: a solid stroke');
end;

function ChiselK(Style: Integer; Size: Double): Double;
var
  D, Ht: TFxSingleArray;
begin
  SetLength(D, 1);
  D[0] := 0;
  FxBevelChiselHeight(D, 1, Style, 1, Size, 100, True, Ht, Result);
end;

procedure TestChiselReach;
begin
  Check(Abs(ChiselK(3, 7) - 4) < 1e-9, Format('pillow chisel size 7 reaches 4 (%.2f)', [ChiselK(3, 7)]));
  Check(Abs(ChiselK(2, 7) - 4) < 1e-9, Format('emboss chisel size 7 reaches 4 (%.2f)', [ChiselK(2, 7)]));
  Check(Abs(ChiselK(3, 10) - 5) < 1e-9, Format('pillow chisel size 10 reaches 5 (%.2f)', [ChiselK(3, 10)]));
  Check(Abs(ChiselK(0, 7) - 7) < 1e-9, Format('outer chisel size 7 reaches 7 (%.2f)', [ChiselK(0, 7)]));
  Check(Abs(ChiselK(1, 5) - 5) < 1e-9, Format('inner chisel size 5 reaches 5 (%.2f)', [ChiselK(1, 5)]));
  Check(Abs(FxEmbossReach(7) - 4) < 1e-9, 'FxEmbossReach(7) = 4');
end;

(* a white document, an opaque square 20..43 with (Fringe) a column of
   alpha 40 % at x = 44, an inner chisel bevel of Technique, size 6 *)
function ChiselDoc(Technique: Integer; Fringe: Boolean): TRaster;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  D := TImgDocument.Create(64, 64, MakePixel(255, 255, 255, 255));
  try
    O := D.AddObject('s');
    O.Raster.Clear(MakePixel(0, 0, 0, 0));
    for Y := 20 to 43 do
    begin
      for X := 20 to 43 do O.Raster[X, Y] := MakePixel(90, 120, 170, 255);
      if Fringe then O.Raster[44, Y] := MakePixel(90, 120, 170, 102);
    end;
    E := EnsureObjFx(O).AddNew(fxBevel);
    E.BevelStyle := 1;
    E.Technique := Technique;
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

(* the largest channel difference on the square, the fringe's rows *)
function ChiselFringeMoves(Technique: Integer): Integer;
var
  A, B: TRaster;
  X, Y: Integer;
  P, Q: TPixel;
begin
  Result := 0;
  A := ChiselDoc(Technique, False);
  B := ChiselDoc(Technique, True);
  try
    for Y := 26 to 37 do
      for X := 20 to 43 do
      begin
        P := A[X, Y];
        Q := B[X, Y];
        Result := Max(Result, Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Abs(P.B - Q.B))));
      end;
  finally
    A.Free;
    B.Free;
  end;
end;

procedure TestChiselSoftThreshold;
begin
  Check(ChiselFringeMoves(2) = 0, Format('Chisel Soft: a fringe under half coverage changes nothing on the layer (%d)', [ChiselFringeMoves(2)]));
  Check(ChiselFringeMoves(1) > 0, 'Chisel Hard: the same fringe moves its edge');
end;

begin
  NPass := 0;
  NFail := 0;
  TestMaskedAlpha;
  TestChiselReach;
  TestChiselSoftThreshold;
  WriteLn(Format('TestStroke15: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
