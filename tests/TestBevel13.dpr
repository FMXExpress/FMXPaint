program TestBevel13;

(*
  FMXPaint - bevel13: anti-aliased contours (bevel, gloss, satin, glows,
  shadows), Soften on the shading, the chisels' ramps, stroke emboss, the
  Precise inner glow and the gradient outer glow's alpha (ImgFxBevel,
  ImgFxGlow, ImgLayerFx), on small synthetic planes and documents.

  The rules were fitted on Photoshop-made reference files (Patchy and the
  PhotoCraft corpus, both MIT; see the headers of ImgFxBevel and
  ImgFxGlow); these checks pin them down without the files:
  - a bevel contour's "Anti-aliased" moves the contoured height a third
    of a pixel towards +x, then +y;
  - Soften blurs the signed shading by a tent of max(2, soften) pixels,
    zero stays zero, Soften 1 and 2 alike;
  - an emboss reaches half its size rounded half up;
  - Chisel Soft is the hard ramp with the outside a pixel further away;
  - a stroke emboss draws nothing without a stroke, nothing inside the
    layer under an outside stroke, and shades the stroke's band;
  - a satin with a curve maps each blurred, moved matte before their
    difference; anti-aliased contours on planes average the curve at
    3 x 3 points a third of a pixel apart;
  - a Precise inner glow ramps on the exact distance;
  - a gradient outer glow's alpha is the lower of the gradient's opacity
    and the raw coverage / 0.12.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgFxBevel, ImgFxGlow, ImgLayers;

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

procedure TestContourAA;
const
  W = 6;
  H = 4;
var
  Ht: TFxSingleArray;
  X, Y: Integer;
  Ok: Boolean;
begin
  (* a step along x: the pixel before the step takes a third of it *)
  SetLength(Ht, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if X >= 3 then Ht[Y * W + X] := 1 else Ht[Y * W + X] := 0;
  FxBevelContourAA(Ht, W, H);
  Ok := True;
  for Y := 0 to H - 1 do
    Ok := Ok and (Abs(Ht[Y * W + 2] - 1 / 3) < 1e-6) and (Abs(Ht[Y * W + 1]) < 1e-6) and
      (Abs(Ht[Y * W + 3] - 1) < 1e-6);
  Check(Ok, Format('contour AA: a third of the next pixel (%.3f)', [Ht[2]]));
  (* a step along y, likewise *)
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if Y >= 2 then Ht[Y * W + X] := 1 else Ht[Y * W + X] := 0;
  FxBevelContourAA(Ht, W, H);
  Check((Abs(Ht[1 * W + 2] - 1 / 3) < 1e-6) and (Abs(Ht[0 * W + 2]) < 1e-6), 'contour AA: towards +y too');
end;

procedure TestSoften;
const
  W = 9;
var
  Hi, Sh, Hi2, Sh2: TFxSingleArray;
  I: Integer;
  Ok: Boolean;
begin
  SetLength(Hi, W * W);
  SetLength(Sh, W * W);
  for I := 0 to W * W - 1 do
  begin
    Hi[I] := 0;
    Sh[I] := 0;
  end;
  Hi[4 * W + 4] := 1;
  Sh[4 * W + 6] := 1;
  Hi2 := Copy(Hi, 0, W * W);
  Sh2 := Copy(Sh, 0, W * W);
  FxBevelSoftenShading(Hi, Sh, W, W, 2);
  (* tent N = 2: weights 1/4, 1/2, 1/4 each way *)
  Check(Abs(Hi[4 * W + 4] - 0.25) < 1e-6, Format('soften 2: centre 1/4 (%.4f)', [Hi[4 * W + 4]]));
  Check(Abs(Hi[4 * W + 3] - 0.125) < 1e-6, 'soften 2: beside 1/8');
  Check(Abs(Hi[3 * W + 3] - 0.0625) < 1e-6, 'soften 2: corner 1/16');
  (* the signed plane: the highlight and the shadow meet and cancel *)
  Check((Hi[4 * W + 5] = 0) and (Sh[4 * W + 5] = 0), 'soften: highlight and shadow cancel between them');
  Check(Abs(Sh[4 * W + 6] - 0.25) < 1e-6, 'soften: the shadow keeps its sign');
  Ok := True;
  for I := 0 to W - 1 do Ok := Ok and (Hi[I] = 0) and (Sh[I] = 0);
  Check(Ok, 'soften: flat ground stays exactly zero');
  FxBevelSoftenShading(Hi2, Sh2, W, W, 1);
  Ok := True;
  for I := 0 to W * W - 1 do Ok := Ok and (Abs(Hi2[I] - Hi[I]) < 1e-9) and (Abs(Sh2[I] - Sh[I]) < 1e-9);
  Check(Ok, 'soften 1 = soften 2');
end;

procedure TestReachAndChisel;
var
  D, H1, H2: TFxSingleArray;
  K1, K2: Double;
begin
  Check(FxEmbossReach(7) = 4, 'emboss reach of size 7: 4');
  Check(FxEmbossReach(10) = 5, 'emboss reach of size 10: 5');
  Check(FxEmbossReach(5) = 3, 'emboss reach of size 5: 3');
  SetLength(D, 4);
  D[0] := -2.5; D[1] := -0.5; D[2] := 0.5; D[3] := 1.5;
  FxBevelChiselHeight(D, 4, 1, 1, 10, 100, True, H1, K1);
  FxBevelChiselHeight(D, 4, 1, 2, 10, 100, True, H2, K2);
  Check((Abs(H1[0] - H2[0]) < 1e-9) and (Abs(H1[1] - H2[1]) < 1e-9), 'chisel soft = hard inside');
  Check(Abs(H2[2] - H1[3]) < 1e-9, Format('chisel soft: outside a pixel further (%.4f / %.4f)', [H2[2], H1[3]]));
  Check(Abs(K1 - K2) < 1e-9, 'chisel soft: same slope factor');
end;

procedure TestPlaneAA;
const
  W = 6;
var
  P: TFxSingleArray;
  C: TFxContour;
  I: Integer;
  Ok: Boolean;
begin
  C := FxTextToContour('0,0 128,255 255,0');
  SetLength(P, W * W);
  for I := 0 to W * W - 1 do P[I] := 0.3;
  FxContourPlaneAA(P, W, W, C);
  Ok := True;
  for I := 0 to W * W - 1 do Ok := Ok and (Abs(P[I] - FxContourEval(C, 0.3)) < 1e-6);
  Check(Ok, 'plane AA: a flat plane maps as it is');
  for I := 0 to W * W - 1 do
    if I mod W >= 3 then P[I] := 0.5 else P[I] := 0;
  FxContourPlaneAA(P, W, W, C);
  Check((P[2] > 0.2) and (P[2] < 0.5) and (Abs(P[1]) < 1e-6) and (Abs(P[3] - 1) < 1e-6),
    Format('plane AA: the pixel before a step takes part of it (%.3f)', [P[2]]));
end;

procedure TestSatin;
const
  W = 40;
var
  Shape, Cov: TFxSingleArray;
  C: TFxContour;
  X, Y: Integer;
  Mx: Double;
begin
  SetLength(Shape, W * W);
  for Y := 0 to W - 1 do
    for X := 0 to W - 1 do
      if (X >= 10) and (X < 30) and (Y >= 10) and (Y < 30) then Shape[Y * W + X] := 1 else Shape[Y * W + X] := 0;
  (* a flat curve maps both mattes alike: nothing is left *)
  C := FxTextToContour('0,200 255,200');
  FxGlowSatin(Shape, W, W, 4, 3, 2, C, False, False, Cov);
  Mx := 0;
  for X := 0 to W * W - 1 do Mx := Max(Mx, Cov[X]);
  Check(Mx < 1e-6, Format('satin: the curve maps each matte before the difference (%.4f)', [Mx]));
end;

procedure TestPrecise;
const
  W = 30;
var
  Shape, Cov: TFxSingleArray;
  X, Y: Integer;
begin
  SetLength(Shape, W * W);
  for Y := 0 to W - 1 do
    for X := 0 to W - 1 do
      if (X >= 5) and (X < 25) and (Y >= 5) and (Y < 25) then Shape[Y * W + X] := 1 else Shape[Y * W + X] := 0;
  (* size 4, no choke, range 100 (gain 1): (size + 1 - d) / (size + 1) / 2 *)
  FxGlowInner(Shape, W, W, 4, 0, 1, FxLinearContour, False, True, False, Cov);
  Check(Abs(Cov[15 * W + 5] - 0.4) < 1e-4, Format('precise: first pixel inside, d = 1 (%.4f)', [Cov[15 * W + 5]]));
  Check(Abs(Cov[15 * W + 7] - 0.2) < 1e-4, Format('precise: d = 3 (%.4f)', [Cov[15 * W + 7]]));
  Check(Cov[15 * W + 15] = 0, 'precise: nothing past the size');
  (* beside a hole: the exact (Euclidean) distance, sqrt(2) and sqrt(5) *)
  Shape[15 * W + 15] := 0;
  FxGlowInner(Shape, W, W, 4, 0, 1, FxLinearContour, False, True, False, Cov);
  Check(Abs(Cov[16 * W + 16] - (5 - Sqrt(2)) / 10) < 1e-4, Format('precise: Euclidean, diagonal (%.4f)', [Cov[16 * W + 16]]));
  Check(Abs(Cov[16 * W + 17] - (5 - Sqrt(5)) / 10) < 1e-4, Format('precise: Euclidean, knight''s move (%.4f)', [Cov[16 * W + 17]]));
end;

procedure TestGradientAlpha;
var
  G: TFxGradient;
  Cov, Raw, Col: TFxSingleArray;
begin
  G := FxGradientDefault(MakePixel(255, 0, 0), MakePixel(0, 0, 255));
  SetLength(Cov, 3);
  SetLength(Raw, 3);
  Cov[0] := 1; Raw[0] := 1;
  Cov[1] := 0.1; Raw[1] := 0.06;
  Cov[2] := 0; Raw[2] := 0;
  FxGlowGradientMap(G, Cov, Raw, 3, 1, 0, 0, Col, Sqr(20) / 100); (* round 13 merge: pat13's ramp law, size 20 *)
  Check(Abs(Cov[0] - 1) < 1e-6, 'gradient glow: full where the matte is');
  Check((Cov[1] > 0) and (Cov[1] < 1), Format('gradient glow: partial alpha at the matte''s edge (%.3f)', [Cov[1]]));
  Check(Cov[2] = 0, 'gradient glow: none past the matte');
  Check(Col[0] > 0.99, 'gradient glow: the near stop at full strength');
end;

function NewStrokeDoc(StrokeOn: Boolean; Position: Integer; Bevel: Boolean): TImgDocument;
var
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  Result := TImgDocument.Create(64, 64, MakePixel(255, 255, 255, 255));
  O := Result.AddObject('s');
  O.Raster.Clear(MakePixel(0, 0, 0, 0));
  for Y := 20 to 43 do
    for X := 20 to 43 do O.Raster[X, Y] := MakePixel(90, 120, 170, 255);
  E := EnsureObjFx(O).AddNew(fxStroke);
  E.Size := 6;
  E.Position := Position;
  E.Color := MakePixel(60, 190, 130);
  E.Enabled := StrokeOn;
  if Bevel then
  begin
    E := EnsureObjFx(O).AddNew(fxBevel);
    E.BevelStyle := 4;
    E.Size := 10;
    E.UseGlobal := False;
    E.Angle := 120;
  end;
end;

function Render(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

procedure TestStrokeEmboss;
var
  D0, D1: TImgDocument;
  R0, R1: TRaster;
  X, Y: Integer;
  Same, Inside, Band: Boolean;
begin
  (* no stroke: nothing *)
  D0 := NewStrokeDoc(False, 0, False);
  D1 := NewStrokeDoc(False, 0, True);
  R0 := Render(D0);
  R1 := Render(D1);
  Same := True;
  for X := 0 to 64 * 64 - 1 do Same := Same and (Cardinal(R0.Data[X]) = Cardinal(R1.Data[X]));
  Check(Same, 'stroke emboss without a stroke draws nothing');
  R0.Free; R1.Free; D0.Free; D1.Free;
  (* an outside stroke: the layer itself untouched, the band shaded *)
  D0 := NewStrokeDoc(True, 0, False);
  D1 := NewStrokeDoc(True, 0, True);
  R0 := Render(D0);
  R1 := Render(D1);
  Inside := True;
  for Y := 20 to 43 do
    for X := 20 to 43 do Inside := Inside and (Cardinal(R0[X, Y]) = Cardinal(R1[X, Y]));
  Check(Inside, 'stroke emboss: an outside stroke leaves the layer itself as it is');
  Band := (Cardinal(R0[17, 31]) <> Cardinal(R1[17, 31])) and (Cardinal(R0[46, 31]) <> Cardinal(R1[46, 31]));
  Check(Band, 'stroke emboss: the stroke band is shaded');
  Check(Cardinal(R0[5, 5]) = Cardinal(R1[5, 5]), 'stroke emboss: nothing past the band');
  R0.Free; R1.Free; D0.Free; D1.Free;
  (* an inside stroke: the band inside the layer is shaded, the middle not *)
  D0 := NewStrokeDoc(True, 1, False);
  D1 := NewStrokeDoc(True, 1, True);
  R0 := Render(D0);
  R1 := Render(D1);
  Check(Cardinal(R0[22, 31]) <> Cardinal(R1[22, 31]), 'stroke emboss: an inside band is shaded');
  Check(Cardinal(R0[31, 31]) = Cardinal(R1[31, 31]), 'stroke emboss: the middle of the layer is not');
  Check(Cardinal(R0[16, 31]) = Cardinal(R1[16, 31]), 'stroke emboss: outside an inside stroke nothing');
  R0.Free; R1.Free; D0.Free; D1.Free;
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestContourAA;
    TestSoften;
    TestReachAndChisel;
    TestPlaneAA;
    TestSatin;
    TestPrecise;
    TestGradientAlpha;
    TestStrokeEmboss;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestBevel13: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
