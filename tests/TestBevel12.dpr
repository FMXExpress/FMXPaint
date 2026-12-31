program TestBevel12;

(*
  FMXPaint - bevel12: the bevel's 3 x 3 normals, the anti-aliased gloss
  contour, and the texture beside the layer (ImgFxBevel, ImgLayerFx), on
  small synthetic planes and documents.

  The rules were fitted on Photoshop-made reference files (Patchy, MIT;
  see ImgFxBevel); these checks pin them down without the files:
  - contoured and chisel bevels take their slope over 3 x 3 pixels
    (Prewitt): on a straight ramp it equals the central difference, at a
    mitred corner the pixels beside the mitre mix both faces;
  - the anti-aliased gloss contour is the curve's mean over +- 0.27 of
    its input, clamped at the ends; with the flag off the curve is used
    as it is;
  - an outer bevel's texture shows beside the layer as far as the bevel
    reaches, and not past it;
  - an unlinked texture is drawn from the document's origin whatever its
    phase; a linked one moves with the phase;
  - the flag survives JSON and PSD ('antialiasGloss').

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgFxBevel, ImgLayerFxPsd, ImgLayers, ImgPsd,
  ImgPsdLayers;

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

procedure Curve(var C: TFxContour; const Xs, Ys: array of Double; CornerAt: Integer);
var
  I: Integer;
begin
  C.Name := '';
  SetLength(C.Pts, Length(Xs));
  for I := 0 to High(Xs) do
  begin
    C.Pts[I].X := Xs[I];
    C.Pts[I].Y := Ys[I];
    C.Pts[I].Corner := I = CornerAt;
  end;
end;

procedure TestNormals;
const
  W = 16;
var
  Ht, H1, S1, H2, S2: TFxSingleArray;
  Lin: TFxContour;
  X, Y, I: Integer;
  Same: Boolean;
begin
  Lin.Name := 'Linear';
  Lin.Pts := nil;
  (* a straight ramp: both stencils agree *)
  SetLength(Ht, W * W);
  for Y := 0 to W - 1 do
    for X := 0 to W - 1 do Ht[Y * W + X] := X / W;
  FxBevelLightTexAA(Ht, nil, nil, W, W, 4, 0, 120, 30, Lin, False, False, True, False, H1, S1);
  FxBevelLightTexAA(Ht, nil, nil, W, W, 4, 0, 120, 30, Lin, False, True, True, False, H2, S2);
  Same := True;
  for Y := 1 to W - 2 do
    for X := 1 to W - 2 do
    begin
      I := Y * W + X;
      if (Abs(H1[I] - H2[I]) > 1e-6) or (Abs(S1[I] - S2[I]) > 1e-6) then Same := False;
    end;
  Check(Same, 'a straight ramp: 3 x 3 normals = central differences');
  (* a mitred corner: h = min(x, y) / W *)
  for Y := 0 to W - 1 do
    for X := 0 to W - 1 do Ht[Y * W + X] := Min(X, Y) / W;
  (* light from the right (0 degrees): only the x slope lights it *)
  FxBevelLightTexAA(Ht, nil, nil, W, W, 4, 0, 0, 30, Lin, False, False, True, False, H1, S1);
  FxBevelLightTexAA(Ht, nil, nil, W, W, 4, 0, 0, 30, Lin, False, True, True, False, H2, S2);
  (* (9, 8): just off the mitre, on the face that rises in y; the central
     difference lights it as that face ((12, 4)), the 3 x 3 stencil sees
     a third of the other face's x slope too *)
  I := 8 * W + 9;
  Check(Abs(S1[I] - S1[4 * W + 12]) < 1e-6, Format('central: beside the mitre = the face (%.3f / %.3f)', [S1[I], S1[4 * W + 12]]));
  Check(Abs(S2[I] - S2[4 * W + 12]) > 0.02, Format('3 x 3: beside the mitre it takes some of the other face (%.3f / %.3f)', [S2[I], S2[4 * W + 12]]));
  Check(Abs(S2[4 * W + 12] - S1[4 * W + 12]) < 1e-6, 'away from the mitre both agree');
end;

procedure TestGlossAA;
var
  G: TFxContour;
  V, A: Double;
  K: Integer;
  S: Double;
begin
  (* a notch: 0 -> 240 -> 60 (corner) -> 255 *)
  Curve(G, [0, 96, 160, 255], [0, 240, 60, 255], 2);
  V := 160 / 255;
  A := FxBevelGlossAA(G, V);
  Check(A > FxContourEval(G, V) + 0.1, Format('AA fills the notch (%.3f > %.3f)', [A, FxContourEval(G, V)]));
  S := 0;
  for K := 0 to 999 do S := S + FxContourEval(G, EnsureRange(0.5 + ((K + 0.5) / 1000 - 0.5) * 2 * FxGlossAAWidth, 0, 1));
  Check(Abs(FxBevelGlossAA(G, 0.5) - S / 1000) < 0.01, 'AA = the mean over +- 0.27');
  (* clamped at the ends: at 0 half the window reads G(0) = 0 *)
  S := 0;
  for K := 0 to 999 do S := S + FxContourEval(G, EnsureRange(((K + 0.5) / 1000 - 0.5) * 2 * FxGlossAAWidth, 0, 1));
  Check(Abs(FxBevelGlossAA(G, 0) - S / 1000) < 0.01, 'AA clamps at the ends');
  (* a straight line keeps its middle *)
  Curve(G, [0, 255], [0, 255], -1);
  Check(Abs(FxBevelGlossAA(G, 0.5) - 0.5) < 1e-3, 'AA of a line keeps its middle');
end;

function NewTexDoc(Link: Boolean; PX, PY: Double): TImgDocument;
var
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  Result := TImgDocument.Create(64, 64, MakePixel(128, 128, 128, 255));
  O := Result.AddObject('textured');
  O.Raster.Clear(MakePixel(0, 0, 0, 0));
  for Y := 16 to 47 do
    for X := 16 to 47 do O.Raster[X, Y] := MakePixel(128, 128, 128, 255);
  E := EnsureObjFx(O).AddNew(fxBevel);
  E.BevelStyle := 0;
  E.Size := 6;
  E.Angle := 180;
  E.UseGlobal := False;
  E.HiMode := bmNormal;
  E.ShMode := bmNormal;
  E.HiOpacity := 100;
  E.ShOpacity := 100;
  E.UseTexture := True;
  E.TexDepth := 100;
  E.TexLink := Link;
  E.TexPhaseX := PX;
  E.TexPhaseY := PY;
  E.TexPattern := TRaster.Create(16, 16);
  for Y := 0 to 15 do
    for X := 0 to 15 do E.TexPattern[X, Y] := MakePixel(X * 16, Y * 16, (X * Y) mod 256, 255);
end;

function Render(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

function SameRaster(A, B: TRaster): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to A.Width * A.Height - 1 do
    if Cardinal(A.Data[I]) <> Cardinal(B.Data[I]) then
    begin
      Result := False;
      Exit;
    end;
end;

procedure TestTexture;
var
  D0, D1, D2, D3: TImgDocument;
  R0, R1, R2, R3: TRaster;
  E: TLayerEffect;
begin
  D0 := NewTexDoc(False, 0, 0);
  D1 := NewTexDoc(False, -3, 5);
  D2 := NewTexDoc(True, 0, 0);
  D3 := NewTexDoc(True, -3, 5);
  R0 := Render(D0);
  R1 := Render(D1);
  R2 := Render(D2);
  R3 := Render(D3);
  try
    Check(SameRaster(R0, R1), 'unlinked: the phase does not move the texture');
    Check(not SameRaster(R2, R3), 'linked: the phase moves the texture');
    (* beside the layer, in the bevel: the texture shows; past it: not *)
    E := ObjFx(D0[D0.Count - 1])[0];
    E.UseTexture := False;
    R1.Free;
    R1 := Render(D0);
    Check(R0[24, 13].R <> R1[24, 13].R, Format('the texture shows beside the layer (%d / %d)', [R0[24, 13].R, R1[24, 13].R]));
    Check((R0[24, 3].R = R1[24, 3].R) and (R0[3, 30].R = R1[3, 30].R), 'past the bevel: no texture');
  finally
    R0.Free; R1.Free; R2.Free; R3.Free;
    D0.Free; D1.Free; D2.Free; D3.Free;
  end;
end;

procedure TestFlag;
var
  E, E2: TLayerEffect;
  D, D2: TImgDocument;
  O: TImgObject;
  M: TMemoryStream;
  F: TLayerFx;
  Found: Boolean;
  I, J, X, Y: Integer;
begin
  E := TLayerEffect.Create(fxBevel);
  try
    Check(not E.GlossAA, 'off by default');
    E.GlossAA := True;
    E2 := FxEffectFromJsonText(FxEffectToJsonText(E));
    try
      Check(E2.GlossAA, 'JSON keeps the anti-aliased gloss');
    finally
      E2.Free;
    end;
    E2 := E.Clone;
    try
      Check(E2.GlossAA, 'Clone keeps it');
    finally
      E2.Free;
    end;
  finally
    E.Free;
  end;
  D := TImgDocument.Create(40, 40, MakePixel(255, 255, 255, 255));
  M := TMemoryStream.Create;
  try
    O := D.AddObject('glossy');
    O.Raster.Clear(MakePixel(0, 0, 0, 0));
    for Y := 10 to 29 do
      for X := 10 to 29 do O.Raster[X, Y] := MakePixel(200, 160, 80, 255);
    E := EnsureObjFx(O).AddNew(fxBevel);
    Curve(E.Gloss, [0, 96, 160, 255], [0, 240, 60, 255], 2);
    E.GlossAA := True;
    SavePsdToStream(D, M);
    M.Position := 0;
    D2 := LoadPsdFromStream(M);
    try
      Found := False;
      for I := 0 to D2.Count - 1 do
      begin
        F := ObjFx(D2[I]);
        if F = nil then Continue;
        for J := 0 to F.Count - 1 do
          if (F[J].Kind = fxBevel) and F[J].GlossAA then Found := True;
      end;
      Check(Found, 'PSD keeps antialiasGloss');
    finally
      D2.Free;
    end;
  finally
    M.Free;
    D.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestNormals;
    TestGlossAA;
    TestTexture;
    TestFlag;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestBevel12: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
