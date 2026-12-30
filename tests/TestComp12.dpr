program TestComp12;

(*
  FMXPaint - checks for the comp12 work, at 8 and 16 bits:
  - Photo Filter (ImgPhotoFilter, Patchy's calibrated model, MIT): an
    adjustment layer over flat colours, with and without Preserve
    Luminosity, against the model's values computed independently
    (a Python port of the model);
  - Color Balance (ImgColorBalancePs, Patchy's model): one record per
    channel, with and without Preserve Luminosity;
  - Vibrance (ImgVibrance, Patchy's legacy model): a reduction and the
    Saturation slider, directly and through an adjustment layer;
  - a clipping base whose clipped layers are not blended as a group and
    whose interior effects are (clbl off, infx on): its Inner Shadow
    paints over the clipped layers, its Inner Glow goes under them
    (Photoshop; smart-complex-four-10.psd);
  - the same base with Fill under 100 %: Fill fades the folded Color
    Overlay, not the clipped layers (Photoshop; advanced-blending.psd);
  - an adjustment layer in Multiply at 50 % honours its blend mode
    (Photoshop 28's flattening of Patchy's adjustment-records/rgb.psd
    agrees with it, not with the mode ignored).
  All fixtures are made here; no external file is read.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgHiBit, ImgLayersHi, ImgAdjust, ImgAdjustMore,
  ImgLayerFx, ImgBlendOpts, ImgVibrance, ImgPhotoFilter;

var
  Passed, Failed: Integer;
  Bits: Integer = 8;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Tag: string;
begin
  Result := Format(' [%d-bit]', [Bits]);
end;

function Near(const P: TPixel; R, G, B, Tol: Integer): Boolean;
begin
  Result := (Abs(P.R - R) <= Tol) and (Abs(P.G - G) <= Tol) and (Abs(P.B - B) <= Tol);
end;

function PxStr(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d)', [P.R, P.G, P.B]);
end;

function FlatDoc(const C: TPixel): TImgDocument;
begin
  Result := TImgDocument.Create(8, 8, C);
  Result[0].Raster.Clear(C);
end;

function Render(D: TImgDocument; X, Y: Integer): TPixel;
var
  R: TRaster;
begin
  if Bits = 16 then HiSetDocumentDepth(D, 16);
  R := TRaster.Create(D.Width, D.Height);
  try
    D.Composite(R, False);
    Result := R[X, Y];
  finally
    R.Free;
  end;
end;

procedure CheckPhotoFilter(const C, F: TPixel; Density: Integer; Preserve: Boolean;
  ER, EG, EB: Integer);
var
  D: TImgDocument;
  P: TAdjustParams;
  Px: TPixel;
begin
  D := FlatDoc(C);
  try
    P := AdjustDefaults(akPhotoFilter);
    P.PhotoColor := F;
    P.PhotoDensity := Density;
    P.PhotoPreserveLum := Preserve;
    AddAdjustmentLayer(D, P, 'Photo Filter');
    Px := Render(D, 3, 3);
    Check(Near(Px, ER, EG, EB, 1), Format('photo filter %s by %s %d%% preserve %s: %s, model (%d,%d,%d)%s',
      [PxStr(C), PxStr(F), Density, BoolToStr(Preserve, True), PxStr(Px), ER, EG, EB, Tag]));
  finally
    D.Free;
  end;
end;

procedure TestPhotoFilter;
begin
  CheckPhotoFilter(MakePixel(150, 180, 200), MakePixel(236, 138, 0), 25, True, 163, 176, 188);
  CheckPhotoFilter(MakePixel(150, 180, 200), MakePixel(236, 138, 0), 25, False, 151, 164, 176);
  CheckPhotoFilter(MakePixel(40, 200, 90), MakePixel(0, 80, 255), 60, False, 25, 141, 101);
end;

procedure CheckBalance(Grey: Integer; Preserve: Boolean; ER, EG, EB: Integer);
const
  Bal: TBalanceRanges = ((-4, 2, -5), (10, 4, -9), (1, -9, -3));
var
  D: TImgDocument;
  P: TAdjustParams;
  Px: TPixel;
begin
  D := FlatDoc(MakePixel(Grey, Grey, Grey));
  try
    P := AdjustDefaults(akColorBalance);
    P.Balance := Bal;
    P.BalancePreserveLum := Preserve;
    AddAdjustmentLayer(D, P, 'Color Balance');
    Px := Render(D, 3, 3);
    Check(Near(Px, ER, EG, EB, 1), Format('color balance grey %d preserve %s: %s, model (%d,%d,%d)%s',
      [Grey, BoolToStr(Preserve, True), PxStr(Px), ER, EG, EB, Tag]));
  finally
    D.Free;
  end;
end;

procedure TestBalance;
begin
  CheckBalance(209, True, 219, 210, 211);
  CheckBalance(60, True, 64, 63, 51);
  CheckBalance(209, False, 211, 209, 204);
  CheckBalance(60, False, 62, 61, 49);
end;

procedure CheckVib(const C: TPixel; Vib, Sat, ER, EG, EB: Integer);
var
  R, G, B: Double;
  D: TImgDocument;
  P: TAdjustParams;
  Px: TPixel;
begin
  if Bits = 8 then
  begin
    R := C.R / 255;
    G := C.G / 255;
    B := C.B / 255;
    VibranceLegacy(Vib, Sat, R, G, B);
    Check((Floor(R * 255 + 0.5) = ER) and (Floor(G * 255 + 0.5) = EG) and (Floor(B * 255 + 0.5) = EB),
      Format('VibranceLegacy %s %d/%d: (%d,%d,%d), model (%d,%d,%d)', [PxStr(C), Vib, Sat,
      Floor(R * 255 + 0.5), Floor(G * 255 + 0.5), Floor(B * 255 + 0.5), ER, EG, EB]));
  end;
  D := FlatDoc(C);
  try
    P := AdjustDefaults(akVibrance);
    P.More.Vibrance := Vib;
    P.More.VibSaturation := Sat;
    AddAdjustmentLayer(D, P, 'Vibrance');
    Px := Render(D, 3, 3);
    Check(Near(Px, ER, EG, EB, 1), Format('vibrance layer %s %d/%d: %s, model (%d,%d,%d)%s',
      [PxStr(C), Vib, Sat, PxStr(Px), ER, EG, EB, Tag]));
  finally
    D.Free;
  end;
end;

procedure TestVibrance;
begin
  (* values of the Python port of Patchy's model *)
  CheckVib(MakePixel(200, 150, 100), -60, 0, 194, 160, 132);
  CheckVib(MakePixel(40, 120, 200), -60, 0, 95, 137, 199);
  CheckVib(MakePixel(230, 40, 60), -60, 0, 230, 108, 114);
  CheckVib(MakePixel(200, 150, 100), 0, 30, 209, 145, 64);
  CheckVib(MakePixel(40, 120, 200), 0, -40, 74, 114, 170);
  CheckVib(MakePixel(230, 40, 60), 0, -40, 199, 93, 99);
end;

(* a white document, an opaque blue square base (10..49) with the given
   interior effects, clipped layers not blended as a group, interior
   effects blended as a group; a black layer clipped over all of it *)
function ClipDoc(Shadow, Glow, Overlay: Boolean; Fill: Byte): TImgDocument;
var
  O: TImgObject;
  E: TLayerEffect;
  B: TBlendOptions;
begin
  Result := TImgDocument.Create(60, 60, MakePixel(255, 255, 255));
  Result[0].Raster.Clear(MakePixel(255, 255, 255));
  O := TImgObject.Create('Base', 40, 40);
  O.Left := 10;
  O.Top := 10;
  O.Raster.Clear(MakePixel(0, 0, 255));
  Result.AddObject(O);
  if Fill < 255 then
  begin
    B := GetBlendOptions(O);
    B.Fill := Fill;
    SetBlendOptions(O, B);
  end;
  if Overlay then
  begin
    E := EnsureObjFx(O).AddNew(fxColorOverlay);
    E.Color := MakePixel(38, 47, 55);
    E.Opacity := 100;
  end;
  if Shadow then
  begin
    E := EnsureObjFx(O).AddNew(fxInnerShadow);
    E.UseGlobal := False;
    E.Mode := bmAdd;
    E.Color := MakePixel(255, 255, 255);
    E.Opacity := 100;
    E.Angle := 180; (* light from the left: the shadow along the left edge *)
    E.Distance := 6;
    E.Size := 0;
  end;
  if Glow then
  begin
    E := EnsureObjFx(O).AddNew(fxInnerGlow);
    E.Mode := bmScreen;
    E.Color := MakePixel(255, 255, 255);
    E.Opacity := 100;
    E.Size := 6;
  end;
  EnsureObjFx(O).ClipsOver := True;
  EnsureObjFx(O).BlendInterior := True;
  O := TImgObject.Create('Clip', 60, 20);
  O.Left := 0;
  O.Top := 20;
  O.Raster.Clear(MakePixel(0, 0, 0));
  Result.AddObject(O);
  SetClipped(Result, Result.Count - 1, True);
end;

procedure TestClipsOver;
var
  D: TImgDocument;
  P: TPixel;
begin
  (* the Inner Shadow over the black clipped layer: its band at the left *)
  D := ClipDoc(True, False, False, 255);
  try
    P := Render(D, 12, 30);
    Check(Near(P, 255, 255, 255, 2), 'inner shadow over the clipped layer: ' + PxStr(P) + Tag);
    P := Render(D, 30, 30);
    Check(Near(P, 0, 0, 0, 0), 'clipped layer inside, past the shadow: ' + PxStr(P) + Tag);
    P := Render(D, 30, 14);
    Check(Near(P, 0, 0, 255, 0), 'base outside the clipped layer: ' + PxStr(P) + Tag);
  finally
    D.Free;
  end;
  (* the Inner Glow under it *)
  D := ClipDoc(False, True, False, 255);
  try
    P := Render(D, 11, 30);
    Check(Near(P, 0, 0, 0, 0), 'inner glow under the clipped layer: ' + PxStr(P) + Tag);
    P := Render(D, 11, 14);
    Check(P.R > 100, 'inner glow on the base: ' + PxStr(P) + Tag);
  finally
    D.Free;
  end;
end;

procedure TestFoldFill;
var
  D: TImgDocument;
  P: TPixel;
begin
  (* 28/255 Fill: white + 28/255 of the overlay's (38,47,55) *)
  D := ClipDoc(False, False, True, 28);
  try
    P := Render(D, 30, 14);
    Check(Near(P, 231, 232, 233, 1), 'Fill fades the folded overlay: ' + PxStr(P) + Tag);
    P := Render(D, 30, 30);
    Check(Near(P, 0, 0, 0, 1), 'Fill does not fade the clipped layer: ' + PxStr(P) + Tag);
    P := Render(D, 5, 30);
    Check(Near(P, 255, 255, 255, 0), 'clipped layer outside the base: ' + PxStr(P) + Tag);
  finally
    D.Free;
  end;
end;

procedure TestAdjustMode;
var
  D: TImgDocument;
  P: TAdjustParams;
  Px: TPixel;
  O: TImgObject;
begin
  (* Invert in Multiply at 50 %: 200 -> 200 * 55 / 255 = 43, half way: 122 *)
  D := FlatDoc(MakePixel(200, 200, 200));
  try
    P := AdjustDefaults(akInvert);
    O := AddAdjustmentLayer(D, P, 'Invert');
    O.BlendMode := bmMultiply;
    O.Opacity := 128;
    Px := Render(D, 3, 3);
    Check(Near(Px, 122, 122, 122, 1), 'Invert in Multiply at 50 %: ' + PxStr(Px) + Tag);
  finally
    D.Free;
  end;
end;

var
  I: Integer;
begin
  Passed := 0;
  Failed := 0;
  try
    for I := 0 to 1 do
    begin
      if I = 0 then Bits := 8 else Bits := 16;
      TestPhotoFilter;
      TestBalance;
      TestVibrance;
      TestClipsOver;
      TestFoldFill;
      TestAdjustMode;
    end;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestComp12: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
