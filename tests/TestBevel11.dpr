program TestBevel11;

(*
  FMXPaint - bevel11: Photoshop's bevel contours, gloss contours, chisel
  bevels, bevel textures and contour corner points (ImgFxBevel,
  ImgLayerFx), on small synthetic planes.

  The formulas were fitted on Photoshop-made reference files (see
  ImgFxBevel); these checks pin them down without the files:
  - the gloss contour takes the shade N . L itself (0..1), so a curve
    that is the identity near the flat shade leaves a flat face alone;
  - the smooth bevel's two boxes: trunc(S / 2) and ceil(S / 2) - 1;
  - the bevel's own contour: Range 50 % maps the profile as it is, the
    range counts from the far end, below the curve it goes on along its
    first slope;
  - a corner point ends a smooth run of the contour;
  - the chisels: a straight ramp from the exact distance, half a pixel
    out, one pixel longer than the size;
  - the texture's light parts sink, and the layer's edge makes no step in
    it (its slope counts on the layer and, beside it, where the bevel
    reaches: bevel12);
  - a multichannel pattern with one channel reads as grey.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgFxBevel, ImgLayerFxPsd, ImgLayers;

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

procedure Curve(var C: TFxContour; const Xs, Ys: array of Double);
var
  I: Integer;
begin
  C.Name := '';
  SetLength(C.Pts, Length(Xs));
  for I := 0 to High(Xs) do
  begin
    C.Pts[I].X := Xs[I];
    C.Pts[I].Y := Ys[I];
    C.Pts[I].Corner := False;
  end;
end;

procedure Flat(out Ht: TFxSingleArray; N: Integer; V: Double);
var
  I: Integer;
begin
  SetLength(Ht, N);
  for I := 0 to N - 1 do Ht[I] := V;
end;

procedure TestGloss;
var
  Ht, Hi, Sh: TFxSingleArray;
  G: TFxContour;
  W: Integer;
begin
  W := 8;
  Flat(Ht, W * W, 0.7);
  (* half up: g(x) = 0.5 + x / 2; the flat shade at altitude 30 is 0.5, so
     g = 0.75: half way to full highlight *)
  Curve(G, [0, 255], [128, 255]);
  FxBevelLight(Ht, nil, W, W, 5, 0, 120, 30, G, True, False, Hi, Sh);
  Check(Abs(Hi[27] - 0.5) < 0.01, Format('gloss on the shade itself: highlight %.3f', [Hi[27]]));
  Check(Sh[27] = 0, 'no shadow on a raised flat face');
  (* a curve through (128, 128) and the ends leaves the flat face alone *)
  Curve(G, [0, 128, 255], [0, 128, 255]);
  G.Pts[1].Y := 127.5;
  G.Pts[1].X := 127.5;
  FxBevelLight(Ht, nil, W, W, 5, 0, 120, 30, G, True, False, Hi, Sh);
  Check((Hi[27] < 0.01) and (Sh[27] < 0.01), 'identity at the flat shade: the face stays flat');
  (* altitude 60: the flat shade is sin 60; a curve that halves it makes a
     shadow of 1 / 2 *)
  Curve(G, [0, 255], [0, 127.5]);
  FxBevelLight(Ht, nil, W, W, 5, 0, 120, 60, G, True, False, Hi, Sh);
  Check(Abs(Sh[27] - 0.5) < 0.01, Format('gloss darkens the flat face: shadow %.3f', [Sh[27]]));
end;

procedure TestBoxes;
var
  P, Ht: TFxSingleArray;
  W, X, Y, Last: Integer;
  K: Double;
begin
  Check((FxBevelRadius(1, 10) = 5) and (FxBevelRadius2(1, 10) = 4), 'size 10: boxes 11 and 9');
  Check((FxBevelRadius(1, 5) = 2) and (FxBevelRadius2(1, 5) = 2), 'size 5: boxes 5 and 5');
  Check((FxBevelRadius(2, 16) = 4) and (FxBevelRadius2(2, 16) = 3), 'emboss 16: boxes 9 and 7');
  Check((FxBevelRadius(1, 41) = 20) and (FxBevelRadius2(1, 41) = 20), 'size 41: boxes 41 and 41');
  (* the slope of a size 10 bevel reaches 9 pixels into the shape *)
  W := 60;
  SetLength(P, W * W);
  for Y := 0 to W - 1 do
    for X := 0 to W - 1 do
      if (X >= 15) and (X < 45) and (Y >= 15) and (Y < 45) then P[Y * W + X] := 1 else P[Y * W + X] := 0;
  FxBevelSmoothHeight(P, W, W, 1, 10, 100, True, Ht, K);
  Check(Abs(K - 10) < 1e-9, 'slope factor: the size');
  Last := -1;
  for X := 15 to 29 do
    if Ht[30 * W + X] < 1 - 1e-6 then Last := X;
  Check(Last = 15 + 8, Format('the height reaches 1 nine pixels in (last below 1: %d)', [Last]));
end;

procedure TestShapeContour;
var
  Ht: TFxSingleArray;
  C: TFxContour;
begin
  C.Pts := nil;
  Curve(C, [0, 255], [0, 255]);
  (* range 50 %: inner 0.5 .. 1 -> 0 .. 1, outer 0 .. 0.5 -> 0 .. 1 *)
  Flat(Ht, 1, 0.75);
  FxBevelShapeContour(Ht, 1, 1, 50, C, False);
  Check(Abs(Ht[0] - 0.5) < 1e-6, 'inner, range 50: the profile as it is');
  Flat(Ht, 1, 0.25);
  FxBevelShapeContour(Ht, 1, 0, 50, C, False);
  Check(Abs(Ht[0] - 0.5) < 1e-6, 'outer, range 50: the profile as it is');
  (* inner, range 25: the inner half of the profile spans the curve *)
  Flat(Ht, 1, 0.9);
  FxBevelShapeContour(Ht, 1, 1, 25, C, False);
  Check(Abs(Ht[0] - 0.6) < 1e-6, Format('inner, range 25: from the far end (%.3f)', [Ht[0]]));
  Flat(Ht, 1, 0.6);
  FxBevelShapeContour(Ht, 1, 1, 25, C, False);
  Check(Abs(Ht[0] + 0.6) < 1e-3, Format('inner below the curve: on along its slope (%.3f)', [Ht[0]]));
  (* outer, range 25: flat next to the edge *)
  Flat(Ht, 1, 0.4);
  FxBevelShapeContour(Ht, 1, 0, 25, C, False);
  Check(Abs(Ht[0] - 1) < 1e-6, 'outer, range 25: flat beside the edge');
  (* inner, range 100: a cone falls inward (its second half) *)
  Curve(C, [0, 128, 255], [0, 255, 0]);
  Flat(Ht, 1, 0.5);
  FxBevelShapeContour(Ht, 1, 1, 100, C, False);
  Check(Ht[0] > 0.98, 'inner, range 100: the edge at the cone''s peak');
  Flat(Ht, 1, 1);
  FxBevelShapeContour(Ht, 1, 1, 100, C, False);
  Check(Ht[0] < 0.02, 'inner, range 100: the inside at the cone''s end');
end;

procedure TestCorner;
var
  C: TFxContour;
  V: Double;
begin
  C.Name := '';
  Curve(C, [0, 159, 255], [0, 129, 255]);
  V := FxContourEval(C, 0.5);
  Check(Abs(V - 0.5) > 0.02, 'smooth: a spline');
  C.Pts[1].Corner := True;
  V := FxContourEval(C, 0.5);
  Check(Abs(V - 127.5 * 129 / 159 / 255) < 0.005, Format('a corner point: straight runs (%.4f)', [V]));
  V := FxContourEval(C, 0.8);
  Check(Abs(V - (129 + (204 - 159) * 126 / 96) / 255) < 0.005, 'a corner point: the second run');
  (* a corner inside a smooth run: smooth on each side *)
  Curve(C, [0, 64, 128, 192, 255], [0, 100, 30, 200, 255]);
  C.Pts[2].Corner := True;
  V := FxContourEval(C, 128 / 255);
  Check(Abs(V - 30 / 255) < 0.005, 'the corner itself');
end;

procedure TestChisel;
var
  D, Ht: TFxSingleArray;
  K: Double;
begin
  SetLength(D, 4);
  D[0] := 0.5;          (* the first pixel out *)
  D[1] := 0.5 + 8;      (* the end of a size 7 ramp *)
  D[2] := 0.5 - 8;      (* the inner end *)
  D[3] := 0.5 + 4;
  FxBevelChiselHeight(D, 4, 0, 1, 7, 100, True, Ht, K);
  Check(Abs(Ht[0] - 0.5) < 1e-6, 'chisel: the middle half a pixel out');
  Check(Abs(Ht[1]) < 1e-6, 'chisel: the outer end one pixel past the size');
  Check(Abs(Ht[2] - 1) < 1e-6, 'chisel: the inner end');
  Check(Abs(Ht[3] - 0.25) < 1e-6, 'chisel: a straight ramp');
  Check(Abs(K - 7) < 1e-9, 'chisel: slope factor the size');
  FxBevelChiselHeight(D, 4, 2, 1, 14, 100, False, Ht, K);
  Check(Abs(K + 7) < 1e-9, 'emboss chisel: half the size, Down turns it over');
end;

(* an inner bevel with a texture of vertical stripes of rising lightness
   over the whole plane: the light parts sink, and no ring at the edge *)
procedure TestTexture;
var
  Doc: TImgDocument;
  O: TImgObject;
  Fx: TLayerFx;
  E: TLayerEffect;
  R, R2: TRaster;
  X, Y: Integer;
  A, B, C, C2: TPixel;
begin
  Doc := TImgDocument.Create(64, 64, MakePixel(128, 128, 128, 255));
  try
    O := Doc.AddObject('textured');
    O.Raster.Clear(MakePixel(128, 128, 128, 255));
    Fx := EnsureObjFx(O);
    E := Fx.AddNew(fxBevel);
    E.BevelStyle := 1;
    E.Size := 3;
    E.Angle := 180;      (* light from the left *)
    E.UseGlobal := False;
    E.HiMode := bmNormal;
    E.ShMode := bmNormal;
    E.HiOpacity := 100;
    E.ShOpacity := 100;
    E.UseTexture := True;
    E.TexDepth := 100;
    E.TexLink := False;
    E.TexPattern := TRaster.Create(16, 16);
    for Y := 0 to 15 do
      for X := 0 to 15 do
        E.TexPattern[X, Y] := MakePixel(X * 16, X * 16, X * 16, 255);
    R := TRaster.Create(64, 64);
    R2 := TRaster.Create(64, 64);
    try
      Doc.Composite(R, False);
      (* lightness rising to the right sinks to the right: the face turns
         away from the light (from the left) *)
      A := R[24, 32];
      Check(A.R < 121, Format('the texture''s light parts sink (%d)', [A.R]));
      E.UseTexture := False;
      Doc.Composite(R2, False);
      B := R2[24, 32];
      Check(A.R < B.R - 20, Format('the texture shows (%d / %d)', [A.R, B.R]));
      (* an outer bevel: beside the layer the texture shows where the
         bevel reaches (bevel12, photoshop-bevel-subs.psd textureSub), and
         not past it *)
      O.Raster.Clear(MakePixel(0, 0, 0, 0));
      for Y := 16 to 47 do
        for X := 16 to 47 do O.Raster[X, Y] := MakePixel(128, 128, 128, 255);
      E.BevelStyle := 0;
      E.Size := 6;
      Doc.Composite(R2, False);
      E.UseTexture := True;
      Doc.Composite(R, False);
      C := R[24, 13];
      C2 := R2[24, 13];
      Check(C.R <> C2.R, Format('beside the layer: the texture shows in the bevel (%d / %d)', [C.R, C2.R]));
      Check((R[24, 3].R = R2[24, 3].R) and (R[3, 30].R = R2[3, 30].R), 'past the bevel: no texture');
    finally
      R.Free;
      R2.Free;
    end;
  finally
    Doc.Free;
  end;
end;

procedure PutI32(var B: TBytes; V: Integer);
var
  N: Integer;
begin
  N := Length(B);
  SetLength(B, N + 4);
  B[N] := (V shr 24) and $FF;
  B[N + 1] := (V shr 16) and $FF;
  B[N + 2] := (V shr 8) and $FF;
  B[N + 3] := V and $FF;
end;

procedure PutByte(var B: TBytes; V: Integer);
begin
  SetLength(B, Length(B) + 1);
  B[High(B)] := V;
end;

procedure TestMultichannelPattern;
var
  P, V: TBytes;
  I: Integer;
  Ids, Names: TStringList;
  L: TList;
  R: TRaster;
const
  Id = 'abc';
begin
  (* one pattern: version 1, mode 7 (multichannel), 4 x 2, name "M", id,
     its image with one channel written of three *)
  P := nil;
  PutI32(P, 1);
  PutI32(P, 7);
  PutByte(P, 0); PutByte(P, 2); PutByte(P, 0); PutByte(P, 4);
  PutI32(P, 1);
  PutByte(P, 0); PutByte(P, Ord('M'));
  PutByte(P, Length(Id));
  for I := 1 to Length(Id) do PutByte(P, Ord(Id[I]));
  V := nil;
  PutI32(V, 0); PutI32(V, 0); PutI32(V, 2); PutI32(V, 4);
  PutI32(V, 3);
  PutI32(V, 1);
  PutI32(V, 23 + 8);
  PutI32(V, 8);
  PutI32(V, 0); PutI32(V, 0); PutI32(V, 2); PutI32(V, 4);
  PutByte(V, 0); PutByte(V, 8);
  PutByte(V, 0);
  for I := 0 to 7 do PutByte(V, I * 30);
  for I := 1 to 4 do PutI32(V, 0);
  PutI32(P, 3);
  PutI32(P, Length(V));
  I := Length(P);
  SetLength(P, I + Length(V));
  Move(V[0], P[I], Length(V));
  V := nil;
  PutI32(V, Length(P));
  I := Length(V);
  SetLength(V, I + Length(P));
  Move(P[0], V[I], Length(P));
  Ids := TStringList.Create;
  Names := TStringList.Create;
  L := PsdReadPatterns(V, 0, Length(V), Ids, Names);
  try
    Check(L.Count = 1, 'a multichannel pattern is read');
    if L.Count = 1 then
    begin
      R := TRaster(L[0]);
      Check((R.Width = 4) and (R.Height = 2), 'its size');
      Check((R[1, 1].R = 150) and (R[1, 1].G = 150) and (R[1, 1].B = 150), 'one channel: grey');
      Check(Ids[0] = Id, 'its id');
    end;
  finally
    for I := 0 to L.Count - 1 do TObject(L[I]).Free;
    L.Free;
    Ids.Free;
    Names.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestGloss;
    TestBoxes;
    TestShapeContour;
    TestCorner;
    TestChisel;
    TestTexture;
    TestMultichannelPattern;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestBevel11: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
