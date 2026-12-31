program TestFxThreads;

(*
  FMXPaint - 16-bit compositing of documents with layer effects in row
  bands on several threads (ImgLayersHi: the effects prepared before the
  bands, units with effects drawn inside their bounds).

  Every document is rendered the way it was drawn before the effects were
  prepared (HiFxPrepare off: one band, groups and clipping bases with
  effects over the whole document) and must come out bit for bit the
  same:
  - prepared, on one thread, with and without unit bounds;
  - in bands of a few rows on four threads (HiBandMinPixels = 1), with and
    without bounds;
  - inside sub-rectangles (HiLayersRender and the 8-bit display path
    LayersComposite), equal to the whole render there.
  Documents: drop shadows at a large distance past the canvas, glows,
  strokes, bevel / emboss, satin, overlays, inner effects in a mode other
  than Normal, layer masks, fill opacity (also in a special mode);
  effects inside isolated and Pass Through groups, groups with effects
  (nested too); clipping groups with effects on the base (on the
  composite, or under the clipped layers) and on clipped layers, a group
  as a base, a clipped adjustment; knockout next to effects; a fill layer
  with a shadow; an adjustment layer whose mask has a density and a
  feather, artboards (shapemask); and random structured documents with
  random effects.
  (compose32) Every set also runs in the linear-light working space of a
  32-bit file, with a Pass Through group whose fill opacity is under 100 %
  around an adjustment (drawn isolated) and a Color Dodge layer with
  effects, fill opacity and "Transparency shapes layer" off.
  Bevels lit in special modes (the neutral mix), pillow and outer bevels,
  inner shadows and satin near the canvas edge (fxbevel).
  Gradient glows with jitter and contours, Precise / Center inner glows
  with a choke, inner glows and shadows in special modes, satin with a
  curved contour (fxglow).
  (compose2) Per-channel blending (Advanced Blending's channel boxes) on
  layers with effects, an adjustment and a group; a special-mode fill with
  effects over a half-transparent backdrop (drawn in two halves, so in one
  band); an HDR document (LinearScale) in the linear space.
  (shapestroke) Strokes that knock the layer out under them, a Classic
  gradient stroke with a turning stop, a half-turn pattern scaled up.
  (bevel11) Chisel hard and soft bevels with a contour and its range, a
  corner point, a gloss contour, a bevel texture, soften, past the edge.
  (frame12) Frames: an ellipse frame (Pass Through) with an outside
  stroke and a rectangle frame (Normal) with a centred one, with a layer
  in each, cut to the frame, the stroke drawn over the group.
  (bevel12) An anti-aliased gloss contour with soften, an unlinked outer
  bevel texture with a phase (drawn beside the layer), a contoured pillow
  emboss lit with 3 x 3 normals, at the canvas edge.
  (bevel13) Stroke emboss over a centred stroke, an anti-aliased bevel
  contour, a softened chisel-soft pillow, satin, inner glow, inner shadow
  and outer glow with anti-aliased curves, a Precise inner glow and a
  gradient outer glow.

  (cmyk12) A CMYK document whose layers keep their inks (ImgCmykPlane),
  with shadows, glows, an inner shadow, overlays, a stroke, a bevel and
  satin, composited on the inks (ImgCmykComp / ImgCmykFx), 8 and 16 bits.
  (cmyk14) Effects in Darker / Lighter Color and Dissolve on the inks.
  (cmyk15) Clipped knockouts to the base in a Pass Through group, a
  'clips over' base that knocks out, adjustments with clipped layers, in
  Dissolve and through RGB, on the inks.
  (cmyk13) The same with effects on a group and a clipping base, a deep
  knockout with effects, overlays in Hue and Luminosity and a frame.
  (comp13) A Pass Through group with only outer effects (not isolated:
  its Multiply layer blends with what is below the group), and layers in
  Multiply / Screen with a drop shadow and an outer glow (the layer and
  its outer effects added against the backdrop), with fill under 100 %.
  (prec14) Half-transparent Normal, Darken and Multiply layers in nested
  Pass Through groups under a steep curve (the rounded 8-bit mixes), a
  clipping group on a half-transparent base, a clip on an adjustment, and
  the same with the truncating mixes (BlendTrunc8).
  (comp16) Clipped shallow and deep knockouts to the clipping base, at the
  top level, in Pass Through and isolated groups, and with "Blend clipped
  layers as group" off.
  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgHiBit, ImgAdjust, ImgLayerFx, ImgBlendOpts,
  ImgLayersHi, ImgHiPar, ImgFxPrep, ImgWorkSpace, ImgMacro, ImgAdjustCmd,
  ImgLabPlane, (* lab13 *)
  ImgLabStore, ImgVecFill, ImgLabFillX, ImgNoiseGrad, (* lab14 *)
  ImgGradMap, (* lab15 *)
  ImgMask, ImgArtboard, (* shapemask *)
  ImgFrame, (* frame12 *)
  ImgCmykPlane, ImgCmykComp; (* cmyk12 *)

var
  NPass, NFail: Integer;
  Seed: Cardinal = 4242;
  RandKo: Boolean;
  Bits: Integer = 16;             (* the documents' depth *)
  Space: TWorkSpace = wsRGB;      (* and working space *)

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(NPass)
  else
  begin
    Inc(NFail);
    WriteLn('FAIL ', Msg);
  end;
end;

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

(* an elliptic blob with a soft edge and a colour ramp *)
function Blob(D: TImgDocument; const Name: string; W, H, L, T: Integer; const C: TPixel): TImgObject;
var
  X, Y: Integer;
  FX, FY, R: Double;
  A: Integer;
begin
  Result := TImgObject.Create(Name, W, H);
  Result.Left := L;
  Result.Top := T;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      FX := (X + 0.5) / W * 2 - 1;
      FY := (Y + 0.5) / H * 2 - 1;
      R := Sqrt(FX * FX + FY * FY);
      if R >= 1 then A := 0
      else if R < 0.75 then A := 255
      else A := Round((1 - R) / 0.25 * 255);
      Result.Raster[X, Y] := MakePixel(EnsureRange(C.R + X mod 40 - 20, 0, 255),
        EnsureRange(C.G + Y mod 30 - 15, 0, 255), C.B, A);
    end;
  D.AddObject(Result);
end;

function AddFx(O: TImgObject; K: TFxKind): TLayerEffect;
begin
  Result := EnsureObjFx(O).AddNew(K);
  Result.UseGlobal := False;
end;

procedure SetOpts(O: TImgObject; Fill, Ko: Byte);
var
  B: TBlendOptions;
begin
  B := GetBlendOptions(O);
  B.Fill := Fill;
  B.Knockout := Ko;
  SetBlendOptions(O, B);
end;

function NewDoc(W, H: Integer): TImgDocument;
var
  X, Y: Integer;
begin
  Result := TImgDocument.Create(W, H, MakePixel(230, 230, 220));
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[0].Raster[X, Y] := MakePixel(200 + (X * 50) div W, 180 + (Y * 60) div H, 160);
end;

(* the document as the tests want it: working space, depth *)
procedure Finish(D: TImgDocument);
var
  Icc: TBytes;
begin
  Icc := nil;
  if Space <> wsRGB then SetDocWorkSpace(D, Space, Icc);
  if Bits = 16 then HiSetDocumentDepth(D, 16);
end;

function Tag: string;
begin
  Result := Format(' [%d-bit %s]', [Bits, WorkSpaceNames[Space]]);
end;

{ ---------- the comparisons ---------- }

procedure Render(D: TImgDocument; Threads: Integer; Bounds, Prep: Boolean; const R: TIntRect;
  Dest: TRaster16);
begin
  HiParallelInstall(Threads);
  HiLayersBounds := Bounds;
  HiFxPrepare := Prep;
  try
    HiLayersRender(D, Dest, R);
  finally
    HiParallelInstall(1);
    HiLayersBounds := True;
    HiFxPrepare := True;
  end;
end;

function SameRect(Whole, Part: TRaster16; const R: TIntRect): Boolean;
var
  Y: Integer;
begin
  Result := (Part.Width = RectWidth(R)) and (Part.Height = RectHeight(R));
  if not Result then Exit;
  for Y := 0 to Part.Height - 1 do
    if not CompareMem(Whole.PixelPtr(R.Left, R.Top + Y), Part.PixelPtr(0, Y),
      Part.Width * SizeOf(TPixel16)) then
    begin
      Result := False;
      Exit;
    end;
end;

function Same(A, B: TRaster16): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((Length(A.Data) = 0) or CompareMem(@A.Data[0], @B.Data[0], Length(A.Data) * SizeOf(TPixel16)));
end;

function Same8(A, B: TRaster; const R: TIntRect): Boolean;
var
  Y: Integer;
begin
  Result := True;
  for Y := R.Top to R.Bottom - 1 do
    if not CompareMem(A.PixelPtr(R.Left, Y), B.PixelPtr(R.Left, Y), RectWidth(R) * SizeOf(TPixel)) then
    begin
      Result := False;
      Exit;
    end;
end;

(* an 8-bit document: LayersComposite in bands against one band *)
procedure CheckDoc8(D: TImgDocument; const What: string; Quick: Boolean);
var
  Ref, B: TRaster;
  Whole, R: TIntRect;
  I: Integer;
  Rects: array[0..3] of TIntRect;

  procedure Comp(Threads: Integer; Prep: Boolean; const R: TIntRect; Dest: TRaster);
  begin
    Dest.SetSize(D.Width, D.Height);
    Dest.Clear(clTransparentPx);
    HiParallelInstall(Threads);
    HiFxPrepare := Prep;
    try
      LayersComposite(D, Dest, R, False);
    finally
      HiParallelInstall(1);
      HiFxPrepare := True;
    end;
  end;

begin
  D.Changed;
  Whole := IntRect(0, 0, D.Width, D.Height);
  Ref := TRaster.Create(0, 0);
  B := TRaster.Create(0, 0);
  try
    Comp(1, False, Whole, Ref);
    Comp(1, True, Whole, B);
    Check(Same8(Ref, B, Whole), What + Tag + ': prepared, one thread');
    HiFxMisses := 0;
    Comp(4, True, Whole, B);
    Check(Same8(Ref, B, Whole), What + Tag + ': four threads');
    Check(HiFxMisses = 0, What + Tag + ': every object with effects prepared');
    if Quick then Exit;
    Rects[0] := IntRect(13, 7, D.Width - 20, D.Height div 2);
    Rects[1] := IntRect(D.Width div 3, D.Height div 3, D.Width div 3 + 57, D.Height div 3 + 41);
    Rects[2] := IntRect(0, D.Height - 9, D.Width, D.Height);
    Rects[3] := IntRect(D.Width div 2, 0, D.Width, D.Height);
    for I := 0 to High(Rects) do
    begin
      R := IntersectIntRect(Rects[I], Whole);
      if RectIsEmpty(R) then Continue;
      Comp(4, True, R, B);
      Check(Same8(Ref, B, R), What + Tag + Format(': four threads inside %d,%d-%d,%d',
        [R.Left, R.Top, R.Right, R.Bottom]));
    end;
  finally
    Ref.Free;
    B.Free;
  end;
end;

procedure CheckDoc(D: TImgDocument; const What: string; Quick: Boolean = False);
var
  Ref, B: TRaster16;
  Old8, New8: TRaster;
  Whole, R: TIntRect;
  I: Integer;
  Rects: array[0..4] of TIntRect;
begin
  if not D.IsHiBit then
  begin
    CheckDoc8(D, What, Quick);
    Exit;
  end;
  D.Changed;
  Whole := IntRect(0, 0, D.Width, D.Height);
  Ref := TRaster16.Create(0, 0);
  B := TRaster16.Create(0, 0);
  Old8 := TRaster.Create(0, 0);
  New8 := TRaster.Create(0, 0);
  try
    Render(D, 1, True, False, Whole, Ref);
    Render(D, 1, True, True, Whole, B);
    Check(Same(Ref, B), What + Tag + ': prepared, one thread');
    HiFxMisses := 0;
    Render(D, 4, True, True, Whole, B);
    Check(Same(Ref, B), What + Tag + ': four threads, bounds');
    Check(HiFxMisses = 0, What + Tag + ': every object with effects prepared');
    if not Quick then
    begin
      Render(D, 1, False, True, Whole, B);
      Check(Same(Ref, B), What + Tag + ': prepared, one thread, no bounds');
      Render(D, 4, False, True, Whole, B);
      Check(Same(Ref, B), What + Tag + ': four threads, no bounds');
      Render(D, 1, False, False, Whole, B);
      Check(Same(Ref, B), What + Tag + ': as before, no bounds');
    end;
    Rects[0] := IntRect(13, 7, D.Width - 20, D.Height div 2);
    Rects[1] := IntRect(D.Width div 3, D.Height div 3, D.Width div 3 + 57, D.Height div 3 + 41);
    Rects[2] := IntRect(0, D.Height - 9, D.Width, D.Height);
    Rects[3] := IntRect(5, 5, 6, 6);
    Rects[4] := IntRect(D.Width div 2, 0, D.Width, D.Height);
    for I := 0 to High(Rects) do
    begin
      R := IntersectIntRect(Rects[I], Whole);
      if RectIsEmpty(R) then Continue;
      Render(D, 4, True, True, R, B);
      Check(SameRect(Ref, B, R), What + Tag + Format(': four threads inside %d,%d-%d,%d',
        [R.Left, R.Top, R.Right, R.Bottom]));
    end;
    (* the 8-bit display path: inside a rectangle, as the whole picture *)
    HiFxPrepare := False;
    LayersComposite(D, Old8, Whole, False);
    HiFxPrepare := True;
    HiParallelInstall(4);
    try
      R := IntersectIntRect(Rects[1], Whole);
      New8.SetSize(D.Width, D.Height);
      LayersComposite(D, New8, R, False);
      Check(Same8(Old8, New8, R), What + Tag + ': 8-bit display, four threads, a rectangle');
      LayersComposite(D, New8, Whole, False);
      Check(Same8(Old8, New8, Whole), What + Tag + ': 8-bit display, four threads');
    finally
      HiParallelInstall(1);
    end;
  finally
    Ref.Free;
    B.Free;
    Old8.Free;
    New8.Free;
  end;
end;

{ ---------- documents ---------- }

procedure TestPlain;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  D := NewDoc(400, 300);
  try
    (* a shadow far away, off the canvas past the left edge *)
    O := Blob(D, 'Far shadow', 90, 70, 250, 20, MakePixel(220, 40, 40));
    E := AddFx(O, fxDropShadow);
    E.Distance := 160;
    E.Angle := 15;
    E.Size := 14;
    E.Spread := 20;
    (* glows *)
    O := Blob(D, 'Glow', 80, 80, 20, 150, MakePixel(40, 200, 60));
    E := AddFx(O, fxOuterGlow);
    E.Size := 24;
    E.Spread := 10;
    E := AddFx(O, fxInnerGlow);
    E.Size := 9;
    E.Color := MakePixel(255, 0, 0);
    (* strokes *)
    O := Blob(D, 'Stroke', 70, 100, 120, 160, MakePixel(40, 40, 220));
    E := AddFx(O, fxStroke);
    E.Size := 7;
    E.Position := 0;
    E.Color := MakePixel(255, 255, 0);
    O := Blob(D, 'Centre stroke', 60, 60, 340, 250, MakePixel(120, 40, 220));
    E := AddFx(O, fxStroke);
    E.Size := 9;
    E.Position := 2;
    (* bevel, emboss and satin *)
    O := Blob(D, 'Bevel', 90, 60, 200, 110, MakePixel(160, 160, 40));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 0;
    E.Size := 12;
    E.Angle := 60;
    E := AddFx(O, fxSatin);
    E.Size := 10;
    E.Distance := 8;
    O := Blob(D, 'Emboss', 60, 60, 60, 20, MakePixel(160, 90, 40));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 2;
    E.Size := 8;
    (* overlays and inner shadow, in Multiply: interior effects on their own *)
    O := Blob(D, 'Overlays', 110, 80, 270, 160, MakePixel(90, 200, 200));
    O.BlendMode := bmMultiply;
    E := AddFx(O, fxColorOverlay);
    E.Color := MakePixel(255, 128, 0);
    E.Opacity := 40;
    E := AddFx(O, fxGradientOverlay);
    E.Opacity := 50;
    E.GradStyle := 1;
    E := AddFx(O, fxInnerShadow);
    E.Distance := 6;
    E.Size := 8;
    (* a layer mask *)
    O := Blob(D, 'Masked', 100, 90, 150, 0, MakePixel(250, 250, 250));
    AddLayerMask(D, D.Count - 1, miRevealAll);
    for Y := 0 to O.LayerMask.Raster.Height - 1 do
      for X := 0 to O.LayerMask.Raster.Width - 1 do
        if (X div 13 + Y div 17) mod 2 = 0 then O.LayerMask.Raster[X, Y] := MakePixel(60, 60, 60);
    E := AddFx(O, fxDropShadow);
    E.Distance := 25;
    E.Size := 6;
    (* fill opacity: plain and in a special mode *)
    O := Blob(D, 'Fill 40', 80, 50, 10, 240, MakePixel(250, 30, 120));
    E := AddFx(O, fxStroke);
    E.Size := 4;
    SetOpts(O, 102, KnockNone);
    O := Blob(D, 'Dodge fill', 90, 90, 300, 60, MakePixel(120, 120, 250));
    O.BlendMode := bmColorDodge;
    E := AddFx(O, fxOuterGlow);
    E.Size := 12;
    SetOpts(O, 128, KnockNone);
    O.Opacity := 200;
    (* ---- fxedge ---- soft shadows and glows in the special modes, spread,
       a Precise glow *)
    O := Blob(D, 'Soft modes', 70, 60, 200, 200, MakePixel(60, 120, 250));
    E := AddFx(O, fxDropShadow);
    E.Mode := bmColorBurn;
    E.Size := 9;
    E.Spread := 50;
    E.Distance := 7;
    E := AddFx(O, fxOuterGlow);
    E.Mode := bmHardMix;
    E.Size := 11;
    E.Technique := 1;
    E.Spread := 25;
    (* ---- end fxedge ---- *)
    Finish(D);
    CheckDoc(D, 'plain');
  finally
    D.Free;
  end;
end;

(* ---- fxbevel ---- bevels lit in the special modes (the neutral
   colour mix), pillow and outer bevels beside the layer, inner shadows
   and satin on padded planes, at the canvas edge *)
procedure TestBevelModes;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
begin
  D := NewDoc(260, 200);
  try
    O := Blob(D, 'Linear bevel', 100, 80, -20, 10, MakePixel(220, 180, 30));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 0;
    E.Size := 14;
    E.HiMode := bmAdd;
    E.ShMode := bmLinearBurn;
    E.ShColor := MakePixel(240, 200, 20);
    E.ShOpacity := 70;
    O := Blob(D, 'Pillow', 90, 70, 120, 20, MakePixel(40, 120, 220));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 3;
    E.Size := 10;
    E.HiMode := bmColorDodge;
    E.ShMode := bmColorBurn;
    O := Blob(D, 'Outer', 80, 80, 200, 130, MakePixel(200, 60, 160));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 1;
    E.Size := 9;
    E.HiMode := bmVividLight;
    E := AddFx(O, fxInnerShadow);
    E.Distance := 30;
    E.Size := 20;
    E.Mode := bmAdd;
    E.Color := MakePixel(255, 255, 255);
    O := Blob(D, 'Satin', 120, 60, 40, 130, MakePixel(90, 200, 90));
    E := AddFx(O, fxSatin);
    E.Size := 25;
    E.Distance := 15;
    E.Angle := -60;
    E := AddFx(O, fxBevel);
    E.BevelStyle := 2;
    E.Size := 16;
    E.Up := False;
    Finish(D);
    CheckDoc(D, 'bevel modes');
  finally
    D.Free;
  end;
end;
(* ---- end fxbevel ---- *)

(* ---- bevel11 ---- chisel hard and soft bevels with their own contour
   and range, a gloss contour, a texture, soften, at the canvas edge *)
procedure Curve3(var C: TFxContour; X1, Y1: Double; Corner: Boolean);
begin
  SetLength(C.Pts, 3);
  C.Pts[0].X := 0; C.Pts[0].Y := 0; C.Pts[0].Corner := False;
  C.Pts[1].X := X1; C.Pts[1].Y := Y1; C.Pts[1].Corner := Corner;
  C.Pts[2].X := 255; C.Pts[2].Y := 255; C.Pts[2].Corner := False;
end;

procedure TestBevel11Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  D := NewDoc(260, 200);
  try
    O := Blob(D, 'Chisel cone', 100, 80, -15, 10, MakePixel(200, 170, 60));
    E := AddFx(O, fxBevel);
    E.Technique := 1;
    E.BevelStyle := 1;
    E.Size := 16;
    E.UseShape := True;
    E.Range := 55;
    SetLength(E.Contour.Pts, 3);
    E.Contour.Pts[0].X := 0; E.Contour.Pts[0].Y := 0;
    E.Contour.Pts[1].X := 128; E.Contour.Pts[1].Y := 255;
    E.Contour.Pts[2].X := 255; E.Contour.Pts[2].Y := 0;
    O := Blob(D, 'Chisel soft outer', 70, 60, 120, 15, MakePixel(60, 120, 200));
    E := AddFx(O, fxBevel);
    E.Technique := 2;
    E.BevelStyle := 0;
    E.Size := 7;
    E.Soften := 4;
    E.UseShape := True;
    E.Range := 25;
    Curve3(E.Contour, 159, 129, True);
    O := Blob(D, 'Ring gloss pillow', 80, 70, 200, 120, MakePixel(150, 90, 60));
    E := AddFx(O, fxBevel);
    E.Technique := 1;
    E.BevelStyle := 3;
    E.Size := 10;
    E.Depth := 282;
    E.Up := False;
    Curve3(E.Gloss, 128, 30, False);
    O := Blob(D, 'Texture', 120, 70, 30, 125, MakePixel(220, 220, 200));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 1;
    E.Size := 5;
    E.UseTexture := True;
    E.TexDepth := 95;
    E.TexScale := 162;
    E.TexPattern := TRaster.Create(9, 7);
    for Y := 0 to 6 do
      for X := 0 to 8 do
        E.TexPattern[X, Y] := MakePixel((X * 29 + Y * 61) mod 256, (X * 29 + Y * 61) mod 256, 128, 255);
    O := Blob(D, 'Emboss contour', 70, 60, 160, 20, MakePixel(90, 200, 120));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 2;
    E.Size := 16;
    E.UseShape := True;
    E.Range := 100;
    Curve3(E.Contour, 80, 190, False);
    E.Soften := 2;
    Finish(D);
    CheckDoc(D, 'bevel11 chisels, contours, gloss, texture');
  finally
    D.Free;
  end;
end;
(* ---- end bevel11 ---- *)

(* ---- bevel12 ---- *)
procedure TestBevel12Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  D := NewDoc(240, 180);
  try
    O := Blob(D, 'AA gloss', 70, 60, 20, 20, MakePixel(220, 180, 90));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 0;
    E.Size := 7;
    E.Soften := 7;
    E.GlossAA := True;
    SetLength(E.Gloss.Pts, 4);
    E.Gloss.Pts[0].X := 0; E.Gloss.Pts[0].Y := 0; E.Gloss.Pts[0].Corner := False;
    E.Gloss.Pts[1].X := 96; E.Gloss.Pts[1].Y := 240; E.Gloss.Pts[1].Corner := False;
    E.Gloss.Pts[2].X := 160; E.Gloss.Pts[2].Y := 60; E.Gloss.Pts[2].Corner := True;
    E.Gloss.Pts[3].X := 255; E.Gloss.Pts[3].Y := 255; E.Gloss.Pts[3].Corner := False;
    O := Blob(D, 'Outer texture', 60, 70, 120, 30, MakePixel(200, 140, 210));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 0;
    E.Size := 7;
    E.UseTexture := True;
    E.TexDepth := -37;
    E.TexScale := 152;
    E.TexInvert := True;
    E.TexLink := False;
    E.TexPhaseX := -3;
    E.TexPhaseY := 5;
    E.TexPattern := TRaster.Create(8, 8);
    for Y := 0 to 7 do
      for X := 0 to 7 do
        E.TexPattern[X, Y] := MakePixel((X * 37 + Y * 53) mod 256, (Y * 31) mod 256, 90, 255);
    O := Blob(D, 'Pillow cone', 90, 70, 170, 110, MakePixel(90, 160, 210));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 3;
    E.Size := 16;
    E.UseShape := True;
    E.Range := 55;
    Curve3(E.Contour, 128, 255, False);
    Finish(D);
    CheckDoc(D, 'bevel12 AA gloss, outer texture, 3 x 3 normals');
  finally
    D.Free;
  end;
end;
(* ---- end bevel12 ---- *)

(* ---- bevel13 ---- *)
procedure TestBevel13Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
begin
  D := NewDoc(260, 200);
  try
    O := Blob(D, 'Stroke emboss', 80, 60, -10, 20, MakePixel(90, 200, 140));
    E := AddFx(O, fxStroke);
    E.Size := 10;
    E.Position := 2;
    E.Color := MakePixel(60, 190, 130);
    E := AddFx(O, fxBevel);
    E.BevelStyle := 4;
    E.Technique := 2;
    E.Size := 8;
    O := Blob(D, 'AA contour', 70, 60, 90, 20, MakePixel(220, 180, 90));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 1;
    E.Size := 14;
    E.UseShape := True;
    E.AntiAlias := True;
    E.Range := 70;
    E.Contour := FxTextToContour('0,0 64,255 128,40 192,255 255,0');
    E.GlossAA := True;
    E.Gloss := FxTextToContour('0,0 128,255 255,0');
    O := Blob(D, 'Soft pillow', 70, 70, 180, 10, MakePixel(90, 160, 210));
    E := AddFx(O, fxBevel);
    E.BevelStyle := 3;
    E.Technique := 2;
    E.Size := 10;
    E.Soften := 3;
    O := Blob(D, 'AA satin', 80, 70, 20, 110, MakePixel(200, 60, 160));
    E := AddFx(O, fxSatin);
    E.Size := 8;
    E.Distance := 20;
    E.AntiAlias := True;
    E.Contour := FxTextToContour('0,0 128,255 255,0');
    E := AddFx(O, fxInnerShadow);
    E.Size := 9;
    E.AntiAlias := True;
    E.Contour := FxTextToContour('0,0 128,255 255,0');
    O := Blob(D, 'Precise', 80, 70, 110, 110, MakePixel(40, 120, 220));
    E := AddFx(O, fxInnerGlow);
    E.Size := 18;
    E.Spread := 30;
    E.Technique := 1;
    E.Source := 1;
    E := AddFx(O, fxOuterGlow);
    E.Size := 20;
    E.AntiAlias := True;
    E.Contour := FxTextToContour('0,0 64,255 128,40 192,255 255,0');
    O := Blob(D, 'Gradient glow', 60, 60, 210, 130, MakePixel(250, 190, 30));
    E := AddFx(O, fxOuterGlow);
    E.Size := 20;
    E.UseGradient := True;
    E.Gradient := FxGradientDefault(MakePixel(255, 0, 0), MakePixel(0, 0, 255));
    Finish(D);
    CheckDoc(D, 'bevel13 stroke emboss, AA contours, soften, Precise glow, gradient glow');
  finally
    D.Free;
  end;
end;
(* ---- end bevel13 ---- *)

(* ---- fxglow ---- gradient glows (outer and inner, with jitter and a
   contour), Precise and Center inner glows with a choke, inner glows and
   shadows in special modes, satin with a curved contour, at the edge *)
procedure TestGlows;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
begin
  D := NewDoc(260, 200);
  try
    O := Blob(D, 'Gradient glow', 90, 80, -15, 15, MakePixel(250, 190, 30));
    E := AddFx(O, fxOuterGlow);
    E.Size := 30;
    E.Range := 43;
    E.Jitter := 20;
    E.Mode := bmHardLight;
    E.UseGradient := True;
    E.Gradient := FxGradientDefault(MakePixel(255, 200, 40), MakePixel(250, 250, 130));
    E.Contour := FxTextToContour('0,0 164,104 255,255');
    O := Blob(D, 'Inner gradient', 90, 70, 110, 20, MakePixel(40, 120, 220));
    E := AddFx(O, fxInnerGlow);
    E.Size := 12;
    E.Spread := 30;
    E.UseGradient := True;
    E.Gradient := FxGradientDefault(MakePixel(255, 255, 255), MakePixel(255, 0, 0));
    O := Blob(D, 'Precise centre', 80, 80, 200, 120, MakePixel(200, 60, 160));
    E := AddFx(O, fxInnerGlow);
    E.Technique := 1;
    E.Source := 1;
    E.Size := 15;
    E.Spread := 20;
    E.Mode := bmColorDodge;
    E := AddFx(O, fxInnerShadow);
    E.Distance := 25;
    E.Size := 12;
    E.Spread := 25;
    E.Mode := bmLinearLight;
    O := Blob(D, 'Satin curve', 120, 60, 40, 130, MakePixel(90, 200, 90));
    E := AddFx(O, fxSatin);
    E.Size := 14;
    E.Distance := 11;
    E.Angle := 19;
    E.Contour := FxTextToContour('0,0 32,7 64,38 96,101 128,166 159,209 191,235 223,248 255,255');
    Finish(D);
    CheckDoc(D, 'glows');
  finally
    D.Free;
  end;
end;
(* ---- end fxglow ---- *)

procedure TestGroups;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  P: TAdjustParams;
  N: Integer;
  BO: TBlendOptions; (* compose32 *)
begin
  D := NewDoc(360, 260);
  try
    (* an isolated group: two layers with effects *)
    O := Blob(D, 'In 1', 80, 70, 20, 20, MakePixel(220, 40, 40));
    E := AddFx(O, fxDropShadow);
    E.Distance := 40;
    E.Size := 10;
    O := Blob(D, 'In 2', 70, 60, 70, 60, MakePixel(40, 40, 220));
    O.BlendMode := bmScreen;
    E := AddFx(O, fxStroke);
    E.Size := 5;
    GroupRange(D, 1, 2, 'Isolated');
    D[3].BlendMode := bmNormal;
    D[3].Opacity := 210;
    (* a Pass Through group with an adjustment *)
    O := Blob(D, 'PT 1', 90, 60, 200, 20, MakePixel(40, 200, 60));
    E := AddFx(O, fxOuterGlow);
    E.Size := 18;
    P := AdjustDefaults(akHueSat);
    P.Hue := 30;
    D.ActiveIndex := D.Count - 1;
    AddAdjustmentLayer(D, P, 'Hue');
    N := D.Count - 1;
    GroupRange(D, N - 1, N, 'Pass');
    D[D.Count - 1].BlendMode := bmPassThrough;
    (* compose32: its fill under 100 % (drawn isolated) *)
    BO := GetBlendOptions(D[D.Count - 1]);
    BO.Fill := 150;
    SetBlendOptions(D[D.Count - 1], BO);
    (* compose32: Color Dodge with fill, effects, transparency shapes off *)
    O := Blob(D, 'Dodge', 70, 60, 150, 90, MakePixel(90, 60, 200));
    O.BlendMode := bmColorDodge;
    E := AddFx(O, fxColorOverlay);
    E.Opacity := 150;
    E.Color := MakePixel(255, 0, 0);
    E := AddFx(O, fxDropShadow);
    E.Distance := 12;
    E.Size := 6;
    BO := GetBlendOptions(O);
    BO.Fill := 128;
    BO.TransShapes := False;
    SetBlendOptions(O, BO);
    (* a group with effects holding a group with effects *)
    O := Blob(D, 'Deep 1', 60, 60, 120, 150, MakePixel(200, 200, 40));
    E := AddFx(O, fxInnerShadow);
    E.Size := 5;
    O := Blob(D, 'Deep 2', 50, 70, 170, 170, MakePixel(200, 60, 200));
    N := D.Count - 1;
    GroupRange(D, N - 1, N, 'Inner');
    N := D.Count - 1;
    E := AddFx(D[N], fxStroke);
    E.Size := 4;
    E.Color := MakePixel(0, 0, 255);
    O := Blob(D, 'Deep 3', 60, 40, 240, 200, MakePixel(60, 200, 200));
    GroupRange(D, N - 2, N + 1, 'Outer');
    N := D.Count - 1;
    D[N].BlendMode := bmNormal;
    E := AddFx(D[N], fxDropShadow);
    E.Distance := 30;
    E.Angle := 135;
    E.Size := 8;
    E := AddFx(D[N], fxOuterGlow);
    E.Size := 10;
    (* a Pass Through group with effects (drawn as Normal) *)
    O := Blob(D, 'PTfx', 80, 80, 270, 150, MakePixel(250, 120, 0));
    N := D.Count - 1;
    GroupRange(D, N, N, 'PassFx');
    D[D.Count - 1].BlendMode := bmPassThrough;
    E := AddFx(D[D.Count - 1], fxBevel);
    E.Size := 6;
    Finish(D);
    CheckDoc(D, 'groups');
  finally
    D.Free;
  end;
end;

procedure TestClipping;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  P: TAdjustParams;
  N: Integer;
begin
  D := NewDoc(380, 280);
  try
    (* a base whose effects go on the clipping group's composite *)
    O := Blob(D, 'Base 1', 120, 100, 10, 10, MakePixel(40, 40, 220));
    E := AddFx(O, fxDropShadow);
    E.Distance := 50;
    E.Size := 12;
    E := AddFx(O, fxStroke);
    E.Size := 5;
    O := Blob(D, 'Clip 1a', 200, 50, 0, 40, MakePixel(250, 250, 0));
    SetClipped(D, D.Count - 1, True);
    O := Blob(D, 'Clip 1b', 60, 160, 60, 0, MakePixel(0, 250, 0));
    O.BlendMode := bmMultiply;
    E := AddFx(O, fxInnerShadow);
    E.Size := 6;
    SetClipped(D, D.Count - 1, True);
    (* a base whose effects go under the clipped layers *)
    O := Blob(D, 'Base 2', 110, 90, 200, 20, MakePixel(220, 40, 40));
    E := AddFx(O, fxColorOverlay);
    E.Color := MakePixel(255, 255, 255);
    E.Opacity := 30;
    E := AddFx(O, fxOuterGlow);
    E.Size := 15;
    EnsureObjFx(O).ClipsOver := True;
    EnsureObjFx(O).BlendInterior := True;
    O := Blob(D, 'Clip 2', 150, 40, 190, 50, MakePixel(0, 200, 250));
    E := AddFx(O, fxStroke);
    E.Size := 3;
    SetClipped(D, D.Count - 1, True);
    (* a clipped adjustment *)
    P := AdjustDefaults(akInvert);
    D.ActiveIndex := D.Count - 1;
    AddAdjustmentLayer(D, P, 'Invert');
    SetClipped(D, D.Count - 1, True);
    (* a group as a base, with effects *)
    O := Blob(D, 'GB 1', 70, 70, 60, 160, MakePixel(200, 100, 50));
    O := Blob(D, 'GB 2', 70, 70, 110, 190, MakePixel(50, 100, 200));
    E := AddFx(O, fxDropShadow);
    E.Distance := 20;
    N := D.Count - 1;
    GroupRange(D, N - 1, N, 'Group base');
    N := D.Count - 1;
    D[N].BlendMode := bmNormal;
    E := AddFx(D[N], fxStroke);
    E.Size := 6;
    O := Blob(D, 'Clip 3', 200, 60, 40, 190, MakePixel(250, 0, 250));
    O.Opacity := 160;
    SetClipped(D, D.Count - 1, True);
    (* a base without effects, a clipped layer with them *)
    O := Blob(D, 'Base 4', 100, 80, 260, 180, MakePixel(100, 250, 100));
    O := Blob(D, 'Clip 4', 80, 80, 290, 170, MakePixel(100, 0, 0));
    E := AddFx(O, fxDropShadow);
    E.Distance := 15;
    SetClipped(D, D.Count - 1, True);
    Finish(D);
    CheckDoc(D, 'clipping');
  finally
    D.Free;
  end;
end;

(* ---- comp12 ---- a base whose clipped layers are not blended as a
   group, its interior effects blended as a group: the Inner Shadow goes
   over the clipped layers (LayerFxOverClips), Fill fades the folded
   overlay and Inner Glow but not the clipped layers (ImgClipFill) *)
procedure TestComp12Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
begin
  D := NewDoc(300, 220);
  try
    O := Blob(D, 'Base', 160, 130, 30, 30, MakePixel(40, 60, 200));
    SetOpts(O, 70, 0);
    E := AddFx(O, fxColorOverlay);
    E.Color := MakePixel(250, 200, 40);
    E.Opacity := 80;
    E := AddFx(O, fxInnerShadow);
    E.Size := 9;
    E.Distance := 6;
    E.Mode := bmAdd;
    E.Color := MakePixel(255, 255, 255);
    E := AddFx(O, fxInnerGlow);
    E.Size := 12;
    E.Mode := bmScreen;
    E := AddFx(O, fxOuterGlow);
    E.Size := 10;
    EnsureObjFx(O).ClipsOver := True;
    EnsureObjFx(O).BlendInterior := True;
    O := Blob(D, 'Clip a', 120, 50, 10, 60, MakePixel(0, 0, 0));
    SetClipped(D, D.Count - 1, True);
    O := Blob(D, 'Clip b', 50, 150, 120, 20, MakePixel(250, 20, 20));
    O.BlendMode := bmSoftLight;
    SetClipped(D, D.Count - 1, True);
    Finish(D);
    CheckDoc(D, 'comp12 clipping');
  finally
    D.Free;
  end;
end;
(* ---- end comp12 ---- *)

(* ---- comp13 ---- *)
procedure TestComp13Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  N: Integer;
begin
  D := NewDoc(300, 220);
  try
    O := Blob(D, 'Under', 200, 60, 20, 80, MakePixel(40, 160, 220));
    O := Blob(D, 'PT a', 90, 70, 30, 30, MakePixel(230, 40, 40));
    O := Blob(D, 'PT b', 70, 80, 90, 60, MakePixel(200, 200, 60));
    O.BlendMode := bmMultiply;
    N := D.Count - 1;
    GroupRange(D, N - 1, N, 'PassOuter');
    D[D.Count - 1].BlendMode := bmPassThrough;
    E := AddFx(D[D.Count - 1], fxDropShadow);
    E.Distance := 14;
    E.Size := 8;
    E := AddFx(D[D.Count - 1], fxOuterGlow);
    E.Size := 10;
    O := Blob(D, 'Mul', 70, 60, 180, 30, MakePixel(250, 120, 60));
    O.BlendMode := bmMultiply;
    E := AddFx(O, fxOuterGlow);
    E.Size := 12;
    E.Color := MakePixel(255, 0, 0);
    O := Blob(D, 'Scr', 70, 60, 200, 130, MakePixel(60, 90, 200));
    O.BlendMode := bmScreen;
    SetOpts(O, 140, 0);
    E := AddFx(O, fxDropShadow);
    E.Distance := 9;
    E.Size := 6;
    Finish(D);
    CheckDoc(D, 'comp13 outer effects');
  finally
    D.Free;
  end;
end;
(* ---- end comp13 ---- *)


procedure TestKnockout;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  N: Integer;
begin
  D := NewDoc(300, 220);
  try
    O := Blob(D, 'Under', 200, 150, 40, 30, MakePixel(40, 40, 220));
    E := AddFx(O, fxDropShadow);
    E.Distance := 30;
    (* a shallow knockout in a Pass Through group, beside effects *)
    O := Blob(D, 'KO shallow', 90, 80, 60, 50, MakePixel(250, 250, 0));
    SetOpts(O, 60, KnockShallow);
    O := Blob(D, 'Fx in', 70, 60, 120, 90, MakePixel(250, 0, 0));
    E := AddFx(O, fxStroke);
    E.Size := 4;
    N := D.Count - 1;
    GroupRange(D, N - 1, N, 'KO group');
    D[D.Count - 1].BlendMode := bmPassThrough;
    (* a deep knockout with effects of its own *)
    O := Blob(D, 'KO deep fx', 80, 80, 190, 100, MakePixel(0, 250, 0));
    E := AddFx(O, fxOuterGlow);
    E.Size := 10;
    SetOpts(O, 255, KnockDeep);
    (* a group with effects holding a knockout *)
    O := Blob(D, 'In fx', 80, 60, 20, 140, MakePixel(250, 120, 0));
    O := Blob(D, 'KO in fx group', 50, 50, 50, 150, MakePixel(0, 120, 250));
    SetOpts(O, 255, KnockShallow);
    N := D.Count - 1;
    GroupRange(D, N - 1, N, 'Fx group');
    N := D.Count - 1;
    D[N].BlendMode := bmNormal;
    E := AddFx(D[N], fxDropShadow);
    E.Distance := 12;
    Finish(D);
    CheckDoc(D, 'knockout');
  finally
    D.Free;
  end;
end;

(* ---- comp16 ---- layers clipped to a base whose clipped layers blend
   as a group knock out to the base (shallow and deep; at the top level, in
   a Pass Through group, in an isolated group), and with the option off to
   the real backdrop - in every depth and working space *)
procedure TestComp16Docs;
var
  D: TImgDocument;
  O: TImgObject;
  Bo: TBlendOptions;
  N: Integer;
begin
  D := NewDoc(220, 160);
  try
    D[0].Name := 'Background';
    Blob(D, 'Under', 200, 140, 10, 10, MakePixel(40, 160, 220));
    (* the top level: a shallow and a deep clipped knockout *)
    Blob(D, 'Base', 90, 70, 10, 10, MakePixel(220, 60, 160));
    Blob(D, 'C1', 80, 50, 20, 20, MakePixel(240, 230, 40)).Clipped := True;
    O := Blob(D, 'Ko sh', 40, 60, 30, 15, MakePixel(20, 20, 230));
    O.Clipped := True;
    SetOpts(O, 128, KnockShallow);
    O := Blob(D, 'Ko dp', 30, 60, 60, 15, MakePixel(20, 220, 30));
    O.Clipped := True;
    O.BlendMode := bmMultiply;
    SetOpts(O, 200, KnockDeep);
    (* a Pass Through group holding a clipping group with a knockout *)
    Blob(D, 'PBase', 80, 60, 110, 10, MakePixel(200, 200, 60));
    O := Blob(D, 'PKo', 50, 50, 120, 20, MakePixel(60, 20, 200));
    O.Clipped := True;
    SetOpts(O, 90, KnockDeep);
    N := D.Count - 1;
    GroupRange(D, N - 1, N, 'PT');
    D[D.Count - 1].BlendMode := bmPassThrough;
    (* an isolated group: a clipped shallow knockout inside *)
    Blob(D, 'IBase', 80, 60, 20, 90, MakePixel(90, 220, 200));
    O := Blob(D, 'IKo', 50, 50, 30, 95, MakePixel(230, 90, 20));
    O.Clipped := True;
    SetOpts(O, 160, KnockShallow);
    N := D.Count - 1;
    GroupRange(D, N - 1, N, 'Iso');
    D[D.Count - 1].BlendMode := bmNormal;
    (* "Blend clipped layers as group" off: to the real backdrop *)
    O := Blob(D, 'Sep', 80, 60, 120, 90, MakePixel(160, 90, 240));
    Bo := GetBlendOptions(O);
    Bo.BlendClips := False;
    SetBlendOptions(O, Bo);
    O := Blob(D, 'SKo', 50, 50, 130, 95, MakePixel(250, 250, 120));
    O.Clipped := True;
    SetOpts(O, 110, KnockShallow);
    Finish(D);
    CheckDoc(D, 'comp16 clipped knockouts');
  finally
    D.Free;
  end;
end;
(* ---- end comp16 ---- *)

(* ---- compose2 ---- *)
procedure SetChans(O: TImgObject; Off: Cardinal);
var
  B: TBlendOptions;
begin
  B := GetBlendOptions(O);
  B.ChanOff := Off;
  SetBlendOptions(O, B);
end;

procedure TestCompose2Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  P: TAdjustParams;
  N, X, Y: Integer;
  B: TBlendOptions;
begin
  (* channels left out *)
  D := NewDoc(240, 180);
  try
    O := Blob(D, 'Chan fx', 150, 110, 20, 20, MakePixel(40, 200, 90));
    E := AddFx(O, fxDropShadow);
    E.Distance := 20;
    SetChans(O, 2);
    O := Blob(D, 'Chan multiply', 120, 100, 90, 50, MakePixel(250, 60, 30));
    O.BlendMode := bmMultiply;
    E := AddFx(O, fxStroke);
    E.Size := 3;
    SetChans(O, 5);
    O := Blob(D, 'In group', 80, 70, 40, 90, MakePixel(0, 90, 250));
    E := AddFx(O, fxInnerGlow);
    E.Size := 8;
    SetChans(O, 1);
    N := D.Count - 1;
    GroupRange(D, N, N, 'Chan group');
    SetChans(D[D.Count - 1], 4);
    D.ActiveIndex := D.Count - 1;
    P := AdjustDefaults(akInvert);
    SetChans(AddAdjustmentLayer(D, P), 2);
    Finish(D);
    CheckDoc(D, 'channels off');
  finally
    D.Free;
  end;
  (* a special fill with effects over a half-transparent backdrop *)
  D := NewDoc(200, 150);
  try
    for Y := 0 to 149 do
      for X := 0 to 199 do
        D[0].Raster[X, Y] := MakePixel(200, 120 + X div 4, 60, 64 + (Y * 191) div 149);
    O := Blob(D, 'Dodge fill', 140, 100, 30, 25, MakePixel(90, 140, 200));
    O.BlendMode := bmAdd;
    E := AddFx(O, fxInnerShadow);
    E.Distance := 6;
    E := AddFx(O, fxStroke);
    E.Size := 4;
    B := GetBlendOptions(O);
    B.Fill := 128;
    B.TransShapes := True;
    SetBlendOptions(O, B);
    O := Blob(D, 'Burn fill', 90, 80, 90, 60, MakePixel(200, 90, 40));
    O.BlendMode := bmColorDodge;
    E := AddFx(O, fxOuterGlow);
    E.Size := 9;
    SetOpts(O, 100, 0);
    Finish(D);
    CheckDoc(D, 'special fill over transparency');
  finally
    D.Free;
  end;
  (* HDR: a scaled linear document *)
  if (Space = wsLinear) and (Bits = 16) then
  begin
    D := NewDoc(200, 150);
    try
      O := Blob(D, 'HDR screen', 140, 100, 30, 25, MakePixel(90, 140, 200));
      O.BlendMode := bmScreen;
      E := AddFx(O, fxDropShadow);
      E.Distance := 10;
      O := Blob(D, 'HDR add', 90, 80, 90, 60, MakePixel(200, 90, 40));
      O.BlendMode := bmAdd;
      E := AddFx(O, fxBevel);
      E.Size := 6;
      Finish(D);
      D.LinearScale := 4;
      CheckDoc(D, 'HDR scale 4');
    finally
      D.Free;
    end;
  end;
end;
(* ---- end compose2 ---- *)

procedure TestFillLayer;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  D := NewDoc(200, 160);
  try
    O := TImgObject.Create('Fill', 200, 160);
    O.Raster.Clear(MakePixel(30, 120, 200));
    O.PsdKind := 3;
    D.AddObject(O);
    AddLayerMask(D, D.Count - 1, miRevealAll);
    for Y := 0 to 159 do
      for X := 0 to 199 do
        if (X > 40) and (X < 150) and (Y > 30) and (Y < 120) then
          O.LayerMask.Raster[X, Y] := MakePixel(0, 0, 0);
    E := AddFx(O, fxDropShadow);
    E.Distance := 20;
    E.Size := 10;
    Finish(D);
    CheckDoc(D, 'fill layer');
  finally
    D.Free;
  end;
end;

(* this round's adjustment types under the banded compositors: a gradient
   map, Hue/Saturation with colour ranges, and filter layers that read
   neighbouring pixels (Gaussian Blur, Shadows/Highlights) over layers with
   effects *)
procedure AddAdj(D: TImgDocument; const Kind, Settings: string);
var
  MP: TMacroParams;
begin
  MP := TMacroParams.Create;
  try
    MP.SetStr('kind', Kind);
    MP.SetStr('settings', Settings);
    ExecuteMacroCommand(D, AdjustAddId, MP);
  finally
    MP.Free;
  end;
end;

procedure TestNewAdjustments;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  Step: Integer;
begin
  for Step := 0 to 3 do
  begin
    D := NewDoc(260, 200);
    try
      O := Blob(D, 'Red', 90, 70, 30, 40, MakePixel(220, 40, 40));
      E := AddFx(O, fxDropShadow);
      E.Distance := 30;
      E.Size := 12;
      O := Blob(D, 'Green', 80, 90, 140, 80, MakePixel(40, 200, 60));
      E := AddFx(O, fxOuterGlow);
      E.Size := 16;
      case Step of
        0: AddAdj(D, 'gradient-map', '{"stops":[{"location":0,"color":"#200040"},' +
             '{"location":40,"color":"#E04020"},{"location":100,"color":"#FFF0C0"}],"smoothness":80}');
        1: AddAdj(D, 'hue-saturation', '{"hue":10,"ranges":{"reds":{"hue":60,"saturation":-30},' +
             '"greens":{"lightness":20}}}');
        2: AddAdj(D, 'filter', '{"filter":"Gaussian Blur","params":{"radius":6}}');
        3: AddAdj(D, 'filter', '{"filter":"Shadows/Highlights","shadows_highlights":{"shadow_amount":60,' +
             '"highlight_amount":25,"midtone":10}}');
      end;
      Check(D[D.Count - 1].IsAdjustment, Format('new adjustment %d added', [Step]));
      Finish(D);
      CheckDoc(D, Format('new adjustment %d', [Step]));
    finally
      D.Free;
    end;
  end;
end;

(* ---- shapemask ---- an adjustment layer whose mask has a density and a
   feather (its effective mask is built before the bands), and artboards
   (Normal and Pass Through: the background painted into the group, the
   layers cut to the rectangle) with effects inside *)
procedure TestShapeMaskDocs;
var
  D: TImgDocument;
  O: TImgObject;
  A: TAdjustmentObject;
  E: TLayerEffect;
  Ab: TArtboard;
  Step: Integer;
begin
  D := NewDoc(240, 180);
  try
    O := Blob(D, 'Red', 90, 70, 30, 40, MakePixel(220, 40, 40));
    E := AddFx(O, fxDropShadow);
    E.Distance := 20;
    E.Size := 10;
    A := AddAdjustmentLayer(D, AdjustParamsFromJson('{"kind":"invert"}'));
    MaskRect(D.Mask, IntRect(50, 30, 190, 150), moReplace, 0);
    AdjustMaskFromSelection(D, A);
    D.Mask.Clear;
    A.MaskDensity := 170;
    A.MaskFeather := 7;
    Finish(D);
    CheckDoc(D, 'adjustment mask density and feather');
  finally
    D.Free;
  end;
  for Step := 0 to 1 do
  begin
    D := NewDoc(240, 180);
    try
      O := Blob(D, 'Green', 120, 90, 10, 50, MakePixel(40, 200, 60));
      E := AddFx(O, fxOuterGlow);
      E.Size := 14;
      D.ActiveIndex := D.Count - 1;
      GroupActive(D, 'Artboard');
      O := D[D.Count - 1];
      if Step = 1 then O.BlendMode := bmPassThrough;
      Ab := TArtboard.Create;
      Ab.BgType := ArtBgColor;
      Ab.Color := MakePixel(20, 90, 200, 255);
      SetObjArtboard(O, Ab);
      SetArtRect(O, IntRect(40, 30, 200, 140));
      Blob(D, 'Over', 60, 60, 150, 100, MakePixel(240, 220, 30));
      Finish(D);
      CheckDoc(D, Format('artboard %d', [Step]));
    finally
      D.Free;
    end;
  end;
end;
(* ---- end shapemask ---- *)

(* ---- frame12 ---- frames: the stroke (built before the bands) over the
   group, past its vector mask *)
procedure TestFrameDocs;
var
  D: TImgDocument;
  G: TImgObject;
  Step: Integer;
begin
  for Step := 0 to 1 do
  begin
    D := NewDoc(240, 180);
    try
      Blob(D, 'Photo', 120, 90, 30, 30, MakePixel(200, 60, 40));
      D.ActiveIndex := D.Count - 1;
      GroupActive(D, 'Frame');
      G := D[D.Count - 1];
      if Step = 0 then MakeFrame(G, FrameEllipse, IntRect(40, 35, 140, 105), 3, 2, MakePixel(10, 20, 200))
      else
      begin
        MakeFrame(G, FrameRect_, IntRect(20, 20, 200, 150), 5.5, 1, MakePixel(0, 120, 0));
        G.BlendMode := bmNormal;
        G.Opacity := 200;
      end;
      Blob(D, 'Over', 60, 60, 150, 100, MakePixel(240, 220, 30));
      Finish(D);
      CheckDoc(D, Format('frame %d', [Step]));
    finally
      D.Free;
    end;
  end;
end;
(* ---- end frame12 ---- *)

(* ---- shapestroke ---- strokes that knock the layer out (inside, not
   opaque Normal; centred), a Classic gradient stroke whose middle stop
   turns the colour back, a pattern overlay at a half turn scaled up *)
procedure TestShapeStrokeDocs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
begin
  D := NewDoc(260, 200);
  try
    O := Blob(D, 'Inside multiply', 90, 80, 10, 10, MakePixel(240, 240, 240));
    E := AddFx(O, fxStroke);
    E.Size := 5;
    E.Position := 1;
    E.Mode := bmMultiply;
    E.Opacity := 45;
    E.Color := MakePixel(20, 40, 200);
    O := Blob(D, 'Centre thin', 80, 70, 120, 20, MakePixel(250, 250, 250));
    O.Opacity := 180;
    E := AddFx(O, fxStroke);
    E.Size := 1;
    E.Position := 2;
    E.Opacity := 30;
    O := Blob(D, 'Turning gradient', 90, 90, 30, 100, MakePixel(60, 160, 60));
    E := AddFx(O, fxStroke);
    E.Size := 6;
    E.Position := 0;
    E.FillType := 1;
    E.GradStyle := 0;
    E.Angle := 90;
    E.Gradient.Smooth := 100;
    SetLength(E.Gradient.Stops, 3);
    E.Gradient.Stops[0].Loc := 410;
    E.Gradient.Stops[0].Mid := 50;
    E.Gradient.Stops[0].Color := MakePixel(10, 0, 180);
    E.Gradient.Stops[1].Loc := 2048;
    E.Gradient.Stops[1].Mid := 50;
    E.Gradient.Stops[1].Color := MakePixel(250, 250, 0);
    E.Gradient.Stops[2].Loc := 3686;
    E.Gradient.Stops[2].Mid := 50;
    E.Gradient.Stops[2].Color := MakePixel(10, 0, 170);
    O := Blob(D, 'Half-turn pattern', 100, 80, 150, 110, MakePixel(200, 80, 40));
    E := AddFx(O, fxPatternOverlay);
    E.Pattern := TRaster.Create(13, 11);
    for Y := 0 to 10 do
      for X := 0 to 12 do
        E.Pattern[X, Y] := MakePixel((X * 37 + Y * 11) mod 256, (X * 7 + Y * 53) mod 256, 90, 255);
    E.Scale := 200;
    E.PatAngle := 180;
    E.Opacity := 80;
    Finish(D);
    CheckDoc(D, 'shapestroke strokes and patterns');
  finally
    D.Free;
  end;
end;
(* ---- end shapestroke ---- *)

(* ---- pat11 ---- patterns at other turns (ImgFxStroke FxPatternTurned):
   copies of one turned tile, scaled up and down, as overlays, a stroke's
   fill and a bevel's texture *)
procedure TestTurnedPatternDocs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;

  procedure SetPat(E: TLayerEffect; W, H: Integer);
  var
    X, Y: Integer;
  begin
    E.Pattern := TRaster.Create(W, H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        E.Pattern[X, Y] := MakePixel((X * 41 + Y * 13) mod 256, (X * 5 + Y * 61) mod 256, 70 + X * 3,
          155 + (X + Y) mod 100);
  end;

begin
  D := NewDoc(260, 200);
  try
    O := Blob(D, 'Turned 30', 100, 80, 10, 10, MakePixel(200, 80, 40));
    E := AddFx(O, fxPatternOverlay);
    SetPat(E, 13, 11);
    E.PatAngle := 30;
    E.Opacity := 85;
    O := Blob(D, 'Turned -60 at 200 %', 90, 80, 120, 15, MakePixel(40, 80, 200));
    E := AddFx(O, fxPatternOverlay);
    SetPat(E, 9, 12);
    E.Scale := 200;
    E.PatAngle := -60;
    O := Blob(D, 'Turned 45 at 50 %', 110, 80, 20, 105, MakePixel(90, 200, 40));
    E := AddFx(O, fxPatternOverlay);
    SetPat(E, 16, 14);
    E.Scale := 50;
    E.PatAngle := 45;
    E.Mode := bmMultiply;
    O := Blob(D, 'Stroke turned', 90, 70, 150, 110, MakePixel(240, 240, 240));
    E := AddFx(O, fxStroke);
    E.Size := 7;
    E.Position := 2;
    E.FillType := 2;
    SetPat(E, 10, 10);
    E.Scale := 150;
    E.PatAngle := 120;
    Finish(D);
    CheckDoc(D, 'pat11 turned patterns');
  finally
    D.Free;
  end;
end;
(* ---- end pat11 ---- *)

(* ---- pat12 ---- Smooth gradients with opacity stops (ImgFxStroke
   FxSmoothAlphaTable) and a half turn at 300 % (its held edge pixels) *)
procedure TestPat12Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;

  procedure SmoothGrad(E: TLayerEffect);
  begin
    E.FillType := 1;
    E.Method := 'Smoo';
    E.Angle := 60;
    SetLength(E.Gradient.Stops, 2);
    E.Gradient.Stops[0].Loc := 0;
    E.Gradient.Stops[0].Mid := 50;
    E.Gradient.Stops[0].Color := MakePixel(250, 30, 0);
    E.Gradient.Stops[1].Loc := 4096;
    E.Gradient.Stops[1].Mid := 50;
    E.Gradient.Stops[1].Color := MakePixel(0, 60, 240);
    SetLength(E.Gradient.Alphas, 3);
    E.Gradient.Alphas[0].Loc := 0;
    E.Gradient.Alphas[0].Mid := 50;
    E.Gradient.Alphas[0].Opacity := 100;
    E.Gradient.Alphas[1].Loc := 1800;
    E.Gradient.Alphas[1].Mid := 50;
    E.Gradient.Alphas[1].Opacity := 15;
    E.Gradient.Alphas[2].Loc := 4096;
    E.Gradient.Alphas[2].Mid := 50;
    E.Gradient.Alphas[2].Opacity := 70;
  end;

begin
  D := NewDoc(260, 200);
  try
    O := Blob(D, 'Smooth overlay', 100, 80, 10, 10, MakePixel(200, 200, 60));
    E := AddFx(O, fxGradientOverlay);
    SmoothGrad(E);
    O := Blob(D, 'Smooth stroke', 90, 70, 130, 15, MakePixel(240, 240, 240));
    E := AddFx(O, fxStroke);
    E.Size := 6;
    E.Position := 0;
    SmoothGrad(E);
    O := Blob(D, 'Half turn 300 %', 110, 80, 60, 110, MakePixel(40, 90, 200));
    E := AddFx(O, fxPatternOverlay);
    E.Pattern := TRaster.Create(7, 9);
    for Y := 0 to 8 do
      for X := 0 to 6 do
        E.Pattern[X, Y] := MakePixel((X * 59 + Y * 17) mod 256, (X * 13 + Y * 47) mod 256, 120, 200 + X * 5);
    E.Scale := 300;
    E.PatAngle := 180;
    E.Opacity := 90;
    Finish(D);
    CheckDoc(D, 'pat12 smooth opacity and half turn');
  finally
    D.Free;
  end;
end;
(* ---- end pat12 ---- *)

(* ---- pat13 ---- noise gradients (ImgNoiseGrad), Smooth hard edges and
   turning stops, Classic Catmull-Rom tangents, the half-covered box of a
   soft layer's stroke gradient *)
procedure TestPat13Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;

  procedure Stops3(E: TLayerEffect; const A, B, C: TPixel; Loc1, Loc2: Integer);
  begin
    SetLength(E.Gradient.Stops, 4);
    E.Gradient.Stops[0].Loc := 0;
    E.Gradient.Stops[0].Mid := 50;
    E.Gradient.Stops[0].Color := A;
    E.Gradient.Stops[1].Loc := Loc1;
    E.Gradient.Stops[1].Mid := 40;
    E.Gradient.Stops[1].Color := B;
    E.Gradient.Stops[2].Loc := Loc2;
    E.Gradient.Stops[2].Mid := 50;
    E.Gradient.Stops[2].Color := C;
    E.Gradient.Stops[3].Loc := 4096;
    E.Gradient.Stops[3].Mid := 60;
    E.Gradient.Stops[3].Color := A;
  end;

begin
  D := NewDoc(260, 200);
  try
    O := Blob(D, 'Noise overlay', 100, 80, 10, 10, MakePixel(200, 200, 60));
    E := AddFx(O, fxGradientOverlay);
    E.FillType := 1;
    E.Angle := 30;
    E.Gradient.Noise := True;
    E.Gradient.NSeed := 2126732;
    E.Gradient.NRough := 0.5;
    E.Gradient.NRestrict := True;
    E.Gradient.NTransp := True;
    O := Blob(D, 'Noise stroke HSB', 90, 70, 130, 15, MakePixel(240, 240, 240));
    for Y := 0 to O.Raster.Height - 1 do
      for X := 0 to O.Raster.Width - 1 do
        if (Y = 0) or (Y = O.Raster.Height - 1) then O.Raster[X, Y] := MakePixel(240, 240, 240, 90);
    E := AddFx(O, fxStroke);
    E.Size := 5;
    E.Position := 0;
    E.FillType := 1;
    E.Gradient.Noise := True;
    E.Gradient.NSeed := 9052369;
    E.Gradient.NModel := 1;
    E.Gradient.NRough := 1;
    O := Blob(D, 'Smooth hard edge', 110, 40, 60, 110, MakePixel(40, 90, 200));
    E := AddFx(O, fxGradientOverlay);
    E.FillType := 1;
    E.Method := 'Smoo';
    Stops3(E, MakePixel(255, 0, 0), MakePixel(0, 255, 0), MakePixel(0, 0, 255), 2048, 2048);
    O := Blob(D, 'Classic three', 110, 40, 60, 155, MakePixel(40, 90, 200));
    E := AddFx(O, fxGradientOverlay);
    E.FillType := 1;
    E.Method := 'Gcls';
    Stops3(E, MakePixel(20, 40, 60), MakePixel(200, 120, 0), MakePixel(30, 250, 90), 1300, 2900);
    E := AddFx(O, fxOuterGlow);
    E.UseGradient := True;
    E.Size := 12;
    E.Range := 50;
    Stops3(E, MakePixel(255, 0, 0), MakePixel(255, 255, 0), MakePixel(0, 0, 255), 1500, 3000);
    Finish(D);
    CheckDoc(D, 'pat13 noise, smooth edge, classic tangents, gradient glow ramp');
  finally
    D.Free;
  end;
end;
(* ---- end pat13 ---- *)

(* random structured documents with random effects *)
(* ---- cmyk12 ---- layer effects drawn on a CMYK document's inks *)
procedure InkPlane(D: TImgDocument; O: TImgObject; Seed: Integer);
var
  P: TCmykPlane;
  X, Y, C, Mx: Integer;
begin
  if D.IsHiBit then P := TCmykPlane.CreatePlane(O.Raster.Width, O.Raster.Height, 16)
  else P := TCmykPlane.CreatePlane(O.Raster.Width, O.Raster.Height, 8);
  Mx := P.MaxValue;
  for Y := 0 to O.Raster.Height - 1 do
    for X := 0 to O.Raster.Width - 1 do
      for C := 0 to 3 do
        P.Data[(Y * O.Raster.Width + X) * 4 + C] :=
          Mx - (((X * (3 + C) + Y * (5 + Seed) + C * 40 + Seed * 17) mod 200) * Mx) div 255;
  SetObjCmykPlane(O, P);
end;

procedure TestCmykInkFx;
var
  D: TImgDocument;
  A, B, G, C: TImgObject;
  E: TLayerEffect;
  I, SaveBits: Integer;
begin
  if Space <> wsCmyk then Exit;
  SaveBits := Bits;
  try
    for I := 0 to 1 do
    begin
      if I = 0 then Bits := 8 else Bits := 16;
      D := NewDoc(160, 120);
      try
        A := Blob(D, 'A', 70, 50, 10, 12, MakePixel(200, 60, 40));
        E := AddFx(A, fxDropShadow);
        E.Distance := 9;
        E.Size := 6;
        E.Color := MakePixel(20, 10, 40);
        E := AddFx(A, fxOuterGlow);
        E.Size := 5;
        E.Mode := bmScreen;
        B := Blob(D, 'B', 60, 60, 60, 40, MakePixel(40, 160, 90));
        B.BlendMode := bmMultiply;
        E := AddFx(B, fxInnerShadow);
        E.Distance := 4;
        E.Size := 5;
        E := AddFx(B, fxColorOverlay);
        E.Mode := bmScreen;
        E.Opacity := 40;
        E.Color := MakePixel(250, 200, 10);
        E := AddFx(B, fxStroke);
        E.Size := 3;
        E.Color := MakePixel(10, 10, 200);
        E := AddFx(B, fxBevel);
        E.Size := 6;
        C := Blob(D, 'C', 50, 40, 100, 70, MakePixel(90, 90, 220));
        E := AddFx(C, fxSatin);
        E.Size := 8;
        E := AddFx(C, fxGradientOverlay);
        E.Opacity := 50;
        GroupRange(D, D.Count - 1, D.Count - 1, 'G');
        G := D[D.Count - 1];
        G.Opacity := 200;
        Finish(D);
        if Space = wsCmyk then
        begin
          InkPlane(D, A, 1);
          InkPlane(D, B, 2);
          InkPlane(D, C, 3);
        end;
        D.Changed;
        Check(CmykCompositeSupported(D), 'CMYK inks with effects: composited on the inks' + Tag);
        CheckDoc(D, 'CMYK inks with effects');
      finally
        D.Free;
      end;
    end;
  finally
    Bits := SaveBits;
  end;
end;
(* ---- end cmyk12 ---- *)

(* ---- lab13 ---- layers composited from their own Lab values
   (ImgLabPlane): plain, partly painted, clipping bases, in a group, with
   effects (drawn in RGB) and in modes Lab mixes natively and in RGB *)
procedure LabPlaneFor(O: TImgObject; Seed: Integer);
var
  P: TLabPlane;
  X, Y, I, Mx: Integer;
begin
  if Bits = 16 then P := TLabPlane.CreatePlane(O.Raster.Width, O.Raster.Height, 16)
  else P := TLabPlane.CreatePlane(O.Raster.Width, O.Raster.Height, 8);
  if P.Bits = 16 then Mx := 65535 else Mx := 255;
  for Y := 0 to P.Height - 1 do
    for X := 0 to P.Width - 1 do
    begin
      I := (Y * P.Width + X) * 3;
      P.Codes[I] := (Mx * (20 + (X * 7 + Seed * 13) mod 70)) div 100;
      P.Codes[I + 1] := (Mx * ((Y * 5 + Seed * 31) mod 101)) div 100;
      P.Codes[I + 2] := (Mx * ((X * 3 + Y * 2 + Seed * 17) mod 101)) div 100;
    end;
  SetObjLabPlane(O, P);
end;

procedure TestLab13Docs;
var
  D: TImgDocument;
  A, B, C, E2: TImgObject;
  E: TLayerEffect;
  X, Y: Integer;
  H: TRaster16;
begin
  if Space <> wsLab then Exit;
  D := NewDoc(150, 110);
  try
    A := Blob(D, 'A', 70, 50, 10, 12, MakePixel(200, 60, 40));
    B := Blob(D, 'B', 60, 60, 40, 30, MakePixel(40, 160, 90));
    B.BlendMode := bmMultiply;
    B.Opacity := 200;
    C := Blob(D, 'C', 40, 30, 30, 20, MakePixel(90, 90, 220));
    SetClipped(D, D.Count - 1, True);
    E2 := Blob(D, 'E', 50, 40, 90, 60, MakePixel(250, 200, 10));
    E2.BlendMode := bmDifference;
    E := AddFx(E2, fxDropShadow);
    E.Distance := 5;
    E.Size := 4;
    GroupRange(D, D.Count - 1, D.Count - 1, 'G');
    Finish(D);
    LabPlaneFor(A, 1);
    LabPlaneFor(B, 2);
    LabPlaneFor(C, 3);
    LabPlaneFor(E2, 4);
    (* a stroke painted over part of B: those pixels fall back to RGB *)
    for Y := 5 to 25 do
      for X := 5 to 40 do
        B.Raster.PixelPtr(X, Y)^ := MakePixel(10, 220, 240, B.Raster.PixelPtr(X, Y)^.A);
    H := ObjHi(B);
    if H <> nil then H.SyncFrom(B.Raster);
    D.Changed;
    Check(LabPlaneCount(D) = 4, 'Lab planes: every layer composited from its plane' + Tag);
    CheckDoc(D, 'Lab planes');
  finally
    D.Free;
  end;
end;
(* ---- end lab13 ---- *)

(* ---- prec14 ---- rounded 8-bit mixes: half-transparent Normal, Darken
   and Multiply layers over an opaque backdrop under a steep curve, nested
   Pass Through groups, a clipping group on a half-transparent base (its
   clips keep the truncating mix there), a clip on an adjustment, and the
   same document with the truncating mixes (BlendTrunc8) *)
procedure TestPrec14Docs;
var
  D: TImgDocument;
  O: TImgObject;
  N, Pass: Integer;
begin
  for Pass := 0 to 1 do
  begin
    D := NewDoc(260, 200);
    try
      D.BlendTrunc8 := Pass = 1;
      O := Blob(D, 'Soft', 180, 120, 20, 30, MakePixel(250, 30, 20));
      O.Opacity := 141;
      O := Blob(D, 'Dark', 150, 110, 70, 60, MakePixel(20, 240, 250));
      O.BlendMode := bmDarken;
      O := Blob(D, 'Mul', 120, 90, 40, 90, MakePixel(240, 140, 60));
      O.BlendMode := bmMultiply;
      O.Opacity := 170;
      N := D.Count - 1;
      GroupRange(D, N - 1, N, 'PT inner');
      D[D.Count - 1].BlendMode := bmPassThrough;
      AddAdj(D, 'curves', '{"rgb":[[0,0],[90,10],[100,240],[255,255]]}');
      N := D.Count - 1;
      GroupRange(D, N - 1, N, 'PT outer');
      D[D.Count - 1].BlendMode := bmPassThrough;
      O := Blob(D, 'Base', 110, 90, 130, 20, MakePixel(90, 90, 200));
      O.Opacity := 255;
      O := Blob(D, 'Clip', 90, 140, 150, 10, MakePixel(10, 200, 40));
      O.Opacity := 128;
      SetClipped(D, D.Count - 1, True);
      AddAdj(D, 'invert', '');
      O := Blob(D, 'On adj', 60, 60, 20, 120, MakePixel(0, 0, 0));
      O.Opacity := 120;
      SetClipped(D, D.Count - 1, True);
      Finish(D);
      CheckDoc(D, Format('prec14 rounded mixes (truncating %d)', [Pass]));
    finally
      D.Free;
    end;
  end;
end;
(* ---- end prec14 ---- *)
(* ---- lab14 ---- effects, knockouts drawn in Lab (ImgLabFx): one- and
   two-pass effects (Multiply / Screen) on layers, on a group, on a
   clipping base, nested, partly off the canvas, with a knockout and its
   own Lab planes *)
(* a fill layer over D (the canvas), Overlay at half opacity, its Lab from
   ImgLabFillX *)
procedure LabFillDoc(D: TImgDocument; const Method: string; Noise: Boolean);
var
  O, Own: TImgObject;
  E: TLayerEffect;
  Cv: TIntRect;
begin
  Own := TImgObject.Create('fx', 1, 1);
  try
    E := EnsureObjFx(Own).AddNew(fxGradientOverlay);
    E.Gradient := FxGradientDefault(MakePixel(230, 30, 20), MakePixel(20, 60, 230));
    E.Method := Method;
    E.Angle := 30;
    if Noise then
    begin
      E.Gradient.Noise := True;
      E.Gradient.NModel := NoiseModelLab;
      E.Gradient.NSeed := 11;
      E.Gradient.NRough := 0.7;
      E.Gradient.NMin[0] := 0; E.Gradient.NMin[1] := 0; E.Gradient.NMin[2] := 0; E.Gradient.NMin[3] := 0;
      E.Gradient.NMax[0] := 1; E.Gradient.NMax[1] := 1; E.Gradient.NMax[2] := 1; E.Gradient.NMax[3] := 1;
    end;
    O := Blob(D, 'Fill ' + Method, 10, 10, 0, 0, MakePixel(0, 0, 0));
    O.BlendMode := bmOverlay;
    O.Opacity := 128;
    Cv := IntRect(0, 0, D.Width, D.Height);
    RenderVecFill(O, nil, 0, 0, E, nil, nil, 0, Cv, Cv, 0, 0, Bits = 16, False);
    Check(LabFillPlaneAll(O, nil, 0, 0, E, nil, nil, 0, Cv, Cv, 0, 0, Bits = 16, nil),
      'lab14: a ' + Method + ' fill layer drawn in Lab' + Tag);
    D.Changed;
  finally
    Own.Free;
  end;
end;

procedure TestLab14Docs;
var
  D: TImgDocument;
  O, B: TImgObject;
  E: TLayerEffect;
  N: Integer;
begin
  if Space <> wsLab then Exit;
  D := NewDoc(170, 120);
  try
    O := Blob(D, 'Under', 160, 50, 5, 60, MakePixel(40, 160, 220));
    O := Blob(D, 'Mul', 60, 50, -20, 10, MakePixel(220, 80, 40));
    E := AddFx(O, fxDropShadow);
    E.Mode := bmMultiply;
    E.Distance := 7;
    E.Size := 5;
    E := AddFx(O, fxStroke);
    E.Size := 3;
    E.Color := MakePixel(20, 200, 90);
    O := Blob(D, 'Scr', 50, 50, 60, 30, MakePixel(60, 60, 200));
    E := AddFx(O, fxOuterGlow);
    E.Mode := bmScreen;
    E.Size := 9;
    E := AddFx(O, fxColorOverlay);
    E.Mode := bmOverlay;
    E.Opacity := 60;
    E.Color := MakePixel(250, 220, 0);
    N := D.Count - 1;
    O := Blob(D, 'G in', 40, 40, 110, 20, MakePixel(200, 200, 60));
    E := AddFx(O, fxInnerShadow);
    E.Mode := bmMultiply;
    E.Size := 4;
    GroupRange(D, N + 1, N + 1, 'G');
    E := AddFx(D[D.Count - 1], fxStroke);
    E.Size := 4;
    E.Color := MakePixel(250, 0, 120);
    E := AddFx(D[D.Count - 1], fxDropShadow);
    E.Mode := bmMultiply;
    E.Distance := 6;
    E.Size := 3;
    B := Blob(D, 'Base', 60, 40, 100, 75, MakePixel(100, 250, 100));
    E := AddFx(B, fxStroke);
    E.Size := 2;
    E := AddFx(B, fxInnerGlow);
    E.Mode := bmScreen;
    E.Size := 5;
    O := Blob(D, 'Clip', 50, 60, 120, 70, MakePixel(150, 0, 0));
    SetClipped(D, D.Count - 1, True);
    O := Blob(D, 'Ko', 30, 30, 20, 70, MakePixel(250, 250, 250));
    SetOpts(O, 128, 2);
    Finish(D);
    (* fill layers drawn in Lab (ImgLabFillX): a Perceptual gradient, a
       noise gradient in the Lab model *)
    LabFillDoc(D, 'Perc', False);
    LabFillDoc(D, 'Gcls', True);
    Check(LabStoreFor(D), 'lab14: a Lab document with a knockout composites in Lab' + Tag);
    CheckDoc(D, 'lab14 effects in Lab');
  finally
    D.Free;
  end;
end;

(* ---- lab15 ---- drawn in Lab now: effects in Color / Luminosity, a
   knockout with effects, a knockout base with a clipped layer, Hue/Sat,
   Photo Filter and Perceptual Gradient Map adjustments (ImgLabAdjX,
   ImgLabAdj) *)
procedure TestLab15Docs;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  P: TAdjustParams;
begin
  if Space <> wsLab then Exit;
  D := NewDoc(170, 120);
  try
    O := Blob(D, 'Under', 160, 50, 5, 60, MakePixel(40, 160, 220));
    O := Blob(D, 'Col', 60, 50, -20, 10, MakePixel(220, 80, 40));
    E := AddFx(O, fxColorOverlay);
    E.Mode := bmColor;
    E.Opacity := 70;
    E.Color := MakePixel(20, 200, 90);
    E := AddFx(O, fxDropShadow);
    E.Mode := bmLuminosity;
    E.Distance := 7;
    E.Size := 5;
    E.Color := MakePixel(250, 250, 250);
    O := Blob(D, 'KoFx', 50, 50, 60, 30, MakePixel(60, 60, 200));
    SetOpts(O, 60, 2);
    E := AddFx(O, fxOuterGlow);
    E.Size := 9;
    E := AddFx(O, fxStroke);
    E.Size := 3;
    E.Color := MakePixel(250, 0, 120);
    O := Blob(D, 'KoBase', 60, 40, 100, 75, MakePixel(100, 250, 100));
    SetOpts(O, 100, 1);
    O := Blob(D, 'Clip', 50, 60, 120, 70, MakePixel(150, 0, 0));
    SetClipped(D, D.Count - 1, True);
    P := AdjustDefaults(akHueSat);
    P.Hue := 40;
    P.Saturation := 30;
    AddAdjustmentLayer(D, P, 'Hue');
    P := AdjustDefaults(akPhotoFilter);
    P.PhotoColor := MakePixel(236, 138, 0);
    P.PhotoDensity := 40;
    AddAdjustmentLayer(D, P, 'Photo');
    P := AdjustDefaults(akGradientMap);
    P.GradX := GmTwoStops(MakePixel(20, 0, 90), MakePixel(250, 230, 120));
    P.GradX.Method := GmMethodPerceptual;
    P.GradStart := GmFirstColor(P.GradX);
    P.GradEnd := GmLastColor(P.GradX);
    AddAdjustmentLayer(D, P, 'Map');
    D[D.Count - 1].Opacity := 90;
    Finish(D);
    Check(LabStoreFor(D), 'lab15: composites in Lab' + Tag);
    CheckDoc(D, 'lab15 Lab effects, knockouts, adjustments');
  finally
    D.Free;
  end;
end;
(* ---- end lab15 ---- *)
(* ---- end lab14 ---- *)

function RandomDoc: TImgDocument;
const
  Kinds: array[0..5] of TAdjustKind = (akLevels, akCurves, akBrightContrast, akHueSat, akInvert,
    akPosterize);
  FxKinds: array[0..9] of TFxKind = (fxDropShadow, fxInnerShadow, fxOuterGlow, fxInnerGlow, fxBevel,
    fxSatin, fxColorOverlay, fxGradientOverlay, fxStroke, fxDropShadow);
var
  I, N, K, J: Integer;
  O: TImgObject;
  P: TAdjustParams;
  E: TLayerEffect;
  W, H: Integer;
begin
  W := 40 + Rnd(60);
  H := 30 + Rnd(50);
  Result := NewDoc(W, H);
  N := 3 + Rnd(6);
  for I := 1 to N do
  begin
    if Rnd(5) = 0 then
    begin
      P := AdjustDefaults(Kinds[Rnd(Length(Kinds))]);
      if P.Kind = akHueSat then P.Hue := 40;
      if P.Kind = akPosterize then P.PosterizeLevels := 5;
      Result.ActiveIndex := Result.Count - 1;
      AddAdjustmentLayer(Result, P).Opacity := 128 + Rnd(128);
      Continue;
    end;
    O := Blob(Result, 'L' + IntToStr(I), 8 + Rnd(W), 8 + Rnd(H), Rnd(W) - 10, Rnd(H) - 10,
      MakePixel(Rnd(256), Rnd(256), Rnd(256)));
    O.BlendMode := TBlendMode(Rnd(Ord(bmLuminosity) + 1));
    if O.BlendMode = bmPassThrough then O.BlendMode := bmNormal;
    O.Opacity := 100 + Rnd(156);
    if Rnd(2) = 0 then
      for J := 0 to Rnd(3) do
      begin
        E := AddFx(O, FxKinds[Rnd(Length(FxKinds))]);
        E.Size := 1 + Rnd(10);
        E.Distance := Rnd(30);
        E.Angle := Rnd(360);
        if E.Kind = fxStroke then E.Position := Rnd(3);
        if E.Kind = fxBevel then E.BevelStyle := Rnd(4);
      end;
    if Rnd(4) = 0 then
      if RandKo then SetOpts(O, 60 + Rnd(196), Rnd(3)) else SetOpts(O, 60 + Rnd(196), KnockNone);
    if Rnd(4) = 0 then
    begin
      AddLayerMask(Result, Result.Count - 1, miRevealAll);
      O.LayerMask.Raster[Rnd(O.LayerMask.Raster.Width), Rnd(O.LayerMask.Raster.Height)] :=
        MakePixel(0, 0, 0);
    end;
    if (Result.Count > 2) and (Rnd(3) = 0) then SetClipped(Result, Result.Count - 1, True);
  end;
  for K := 0 to Rnd(3) do
  begin
    I := 1 + Rnd(Max(1, Result.Count - 2));
    if GroupRange(Result, I, Min(Result.Count - 1, I + Rnd(3)), 'G' + IntToStr(K)) then
      for I := 0 to Result.Count - 1 do
        if Result[I].IsGroup and (Result[I].Name = 'G' + IntToStr(K)) then
        begin
          O := Result[I];
          if Rnd(2) = 0 then O.BlendMode := bmPassThrough
          else O.BlendMode := TBlendMode(Rnd(Ord(bmLuminosity) + 1));
          O.Opacity := 120 + Rnd(136);
          if Rnd(2) = 0 then
          begin
            E := AddFx(O, FxKinds[Rnd(Length(FxKinds))]);
            E.Size := 1 + Rnd(8);
            E.Distance := Rnd(20);
          end;
          if Rnd(4) = 0 then
          begin
            EnsureObjFx(O).ClipsOver := Rnd(2) = 0;
            EnsureObjFx(O).BlendInterior := Rnd(2) = 0;
          end;
          if (I + 1 < Result.Count) and (Rnd(2) = 0) then SetClipped(Result, I + 1, True);
        end;
  end;
  for I := 1 to Result.Count - 1 do
    if (ObjFx(Result[I]) <> nil) and (Rnd(4) = 0) then
    begin
      ObjFx(Result[I]).ClipsOver := True;
      ObjFx(Result[I]).BlendInterior := Rnd(2) = 0;
    end;
  (* compose2: channels left out of the blend *)
  for I := 1 to Result.Count - 1 do
    if Rnd(6) = 0 then SetChans(Result[I], 1 + Rnd(6));
  Finish(Result);
end;
(* ---- cmyk13 ---- a CMYK document's inks: effects on a group and on a
   clipping base, a deep knockout with effects, overlays in Hue and
   Luminosity, a frame's stroke *)
procedure TestCmyk13Docs;
var
  D: TImgDocument;
  A, B, C, K, T, G, F: TImgObject;
  E: TLayerEffect;
  I, SaveBits: Integer;
begin
  if Space <> wsCmyk then Exit;
  SaveBits := Bits;
  try
    for I := 0 to 1 do
    begin
      if I = 0 then Bits := 8 else Bits := 16;
      D := NewDoc(170, 130);
      try
        D[0].Name := 'Background';
        A := Blob(D, 'A', 90, 60, 10, 10, MakePixel(200, 60, 40));
        E := AddFx(A, fxColorOverlay);
        E.Color := MakePixel(30, 160, 200);
        E.Opacity := 70;
        E := AddFx(A, fxDropShadow);
        E.Distance := 6;
        E.Size := 4;
        B := Blob(D, 'B', 70, 70, 40, 20, MakePixel(40, 160, 90));
        B.BlendMode := bmMultiply;
        B.Clipped := True;
        C := Blob(D, 'C', 60, 50, 80, 40, MakePixel(90, 90, 220));
        E := AddFx(C, fxColorOverlay);
        E.Mode := bmHue;
        E.Color := MakePixel(250, 200, 10);
        E := AddFx(C, fxStroke);
        E.Size := 2;
        D.ActiveIndex := D.Count - 1;
        GroupActive(D, 'G');
        G := D[D.Count - 1];
        G.BlendMode := bmNormal;
        E := AddFx(G, fxStroke);
        E.Size := 3;
        E.Color := MakePixel(10, 10, 200);
        E := AddFx(G, fxInnerShadow);
        E.Distance := 3;
        E.Size := 4;
        K := Blob(D, 'K', 50, 40, 60, 60, MakePixel(240, 220, 30));
        SetOpts(K, 60, KnockDeep);
        E := AddFx(K, fxStroke);
        E.Size := 2;
        E := AddFx(K, fxColorOverlay);
        E.Mode := bmLuminosity;
        E.Color := MakePixel(20, 20, 20);
        T := Blob(D, 'Photo', 60, 50, 100, 70, MakePixel(120, 30, 150));
        D.ActiveIndex := D.Count - 1;
        GroupActive(D, 'Frame');
        F := D[D.Count - 1];
        MakeFrame(F, FrameRect_, IntRect(100, 70, 160, 120), 3, 2, MakePixel(0, 120, 0));
        Finish(D);
        InkPlane(D, A, 4);
        InkPlane(D, B, 5);
        InkPlane(D, C, 6);
        InkPlane(D, K, 7);
        InkPlane(D, T, 8);
        D.Changed;
        Check(CmykCompositeSupported(D), 'cmyk13 groups, clipping bases, knockout: composited on the inks' + Tag);
        CheckDoc(D, 'cmyk13 groups, clipping bases, knockout');
      finally
        D.Free;
      end;
    end;
  finally
    Bits := SaveBits;
  end;
end;
(* ---- end cmyk13 ---- *)
(* ---- cmyk14 ---- a CMYK document's inks: effects in Darker / Lighter
   Color (ImgCmykFxMix: both stand-ins painted together) and Dissolve, an
   object in Darker Color with interior effects, a 'clips over' base with
   a clipped knockout, a group with effects that knocks out *)
procedure TestCmyk14Docs;
var
  D: TImgDocument;
  A, B, C, P, Q, H, Kg, G: TImgObject;
  Bo: TBlendOptions;
  E: TLayerEffect;
  I, SaveBits: Integer;
begin
  if Space <> wsCmyk then Exit;
  SaveBits := Bits;
  try
    for I := 0 to 1 do
    begin
      if I = 0 then Bits := 8 else Bits := 16;
      D := NewDoc(160, 120);
      try
        A := Blob(D, 'A', 70, 50, 10, 12, MakePixel(200, 60, 40));
        E := AddFx(A, fxDropShadow);
        E.Distance := 9;
        E.Size := 6;
        E.Mode := bmDarkerColor;
        E.Color := MakePixel(20, 10, 40);
        E := AddFx(A, fxColorOverlay);
        E.Mode := bmLighterColor;
        E.Color := MakePixel(250, 230, 40);
        E := AddFx(A, fxStroke);
        E.Size := 4;
        E.Mode := bmDissolve;
        E.Opacity := 60;
        B := Blob(D, 'B', 60, 60, 60, 40, MakePixel(40, 160, 90));
        B.BlendMode := bmDarkerColor;
        E := AddFx(B, fxInnerShadow);
        E.Distance := 4;
        E.Size := 5;
        E := AddFx(B, fxInnerGlow);
        E.Mode := bmLighterColor;
        E.Size := 6;
        E := AddFx(B, fxOuterGlow);
        E.Mode := bmDarkerColor;
        E.Size := 7;
        C := Blob(D, 'C', 50, 40, 100, 70, MakePixel(90, 90, 220));
        C.BlendMode := bmDissolve;
        C.Opacity := 170;
        E := AddFx(C, fxBevel);
        E.Size := 6;
        E.HiMode := bmLighterColor;
        E.ShMode := bmDarkerColor;
        (* a 'clips over' base, a layer clipped to it that knocks out to
           the Background; a group with effects that knocks out *)
        D[0].Name := 'Background';
        P := Blob(D, 'P', 70, 50, 40, 60, MakePixel(60, 200, 120));
        E := AddFx(P, fxInnerShadow);
        E.Distance := 5;
        E.Size := 4;
        E := AddFx(P, fxStroke);
        E.Size := 3;
        Bo := GetBlendOptions(P);
        Bo.BlendClips := False;
        Bo.BlendInterior := True;
        Bo.Fill := 180;
        SetBlendOptions(P, Bo);
        Q := Blob(D, 'Q', 30, 80, 60, 40, MakePixel(200, 200, 40));
        Q.BlendMode := bmMultiply;
        Q.Clipped := True;
        H := Blob(D, 'H', 70, 20, 10, 100, MakePixel(20, 20, 200));
        H.Clipped := True;
        SetOpts(H, 0, KnockDeep);
        Kg := Blob(D, 'Kg', 40, 40, 110, 70, MakePixel(220, 120, 20));
        D.ActiveIndex := D.Count - 1;
        GroupActive(D, 'KG');
        G := D[D.Count - 1];
        G.BlendMode := bmNormal;
        E := AddFx(G, fxStroke);
        E.Size := 2;
        SetOpts(G, 120, KnockDeep);
        Finish(D);
        InkPlane(D, A, 9);
        InkPlane(D, B, 10);
        InkPlane(D, C, 11);
        InkPlane(D, P, 12);
        InkPlane(D, Q, 13);
        InkPlane(D, H, 14);
        InkPlane(D, Kg, 15);
        D.Changed;
        Check(LayerFxClipsOver(P), 'cmyk14: clips over' + Tag);
        Check(CmykCompositeSupported(D), 'cmyk14 Darker / Lighter Color, Dissolve: composited on the inks' + Tag);
        CheckDoc(D, 'cmyk14 Darker / Lighter Color, Dissolve');
      finally
        D.Free;
      end;
    end;
  finally
    Bits := SaveBits;
  end;
end;
(* ---- end cmyk14 ---- *)
(* ---- cmyk15 ---- a CMYK document's inks: layers clipped to a base that
   knock out to it, in a Pass Through group; a 'clips over' base that
   knocks out; a stroke in Dissolve; an adjustment with a layer clipped
   to it, one in Dissolve, one through RGB *)
procedure TestCmyk15Docs;
var
  D: TImgDocument;
  A, B, H, P, Q, G, M: TImgObject;
  Bo: TBlendOptions;
  E: TLayerEffect;
  Pr: TAdjustParams;
  I, SaveBits: Integer;
begin
  if Space <> wsCmyk then Exit;
  SaveBits := Bits;
  try
    for I := 0 to 1 do
    begin
      if I = 0 then Bits := 8 else Bits := 16;
      D := NewDoc(160, 120);
      try
        D[0].Name := 'Background';
        M := Blob(D, 'M', 90, 70, 5, 5, MakePixel(220, 120, 60));
        M.BlendMode := bmMultiply;
        A := Blob(D, 'A', 70, 50, 20, 20, MakePixel(60, 200, 120));
        E := AddFx(A, fxOuterGlow);
        E.Size := 6;
        B := Blob(D, 'B', 60, 60, 30, 10, MakePixel(200, 200, 40));
        B.Clipped := True;
        H := Blob(D, 'H', 30, 80, 40, 15, MakePixel(20, 20, 200));
        H.Clipped := True;
        SetOpts(H, 100, KnockShallow);
        D.ActiveIndex := D.Count - 1;
        GroupActive(D, 'PT');
        G := D[D.Count - 1];
        G.BlendMode := bmPassThrough;
        P := Blob(D, 'P', 60, 50, 90, 50, MakePixel(90, 90, 220));
        E := AddFx(P, fxInnerShadow);
        E.Distance := 5;
        E.Size := 4;
        E := AddFx(P, fxStroke);
        E.Size := 4;
        E.Mode := bmDissolve;
        E.Opacity := 60;
        Bo := GetBlendOptions(P);
        Bo.BlendClips := False;
        Bo.BlendInterior := True;
        SetBlendOptions(P, Bo);
        SetOpts(P, 0, KnockDeep);
        Q := Blob(D, 'Q', 30, 70, 100, 40, MakePixel(200, 60, 40));
        Q.Clipped := True;
        D.ActiveIndex := D.Count - 1;
        D.AddObject(TAdjustmentObject.CreateAdjust('Inv', 160, 120, AdjustDefaults(akInvert))).Opacity := 180;
        Blob(D, 'R', 40, 40, 60, 60, MakePixel(250, 230, 40)).Clipped := True;
        D.ActiveIndex := D.Count - 1;
        D.AddObject(TAdjustmentObject.CreateAdjust('Dis', 160, 120, AdjustDefaults(akInvert))).Opacity := 120;
        D[D.Count - 1].BlendMode := bmDissolve;
        Pr := AdjustDefaults(akHueSat);
        Pr.Hue := 40;
        Pr.Saturation := -25;
        D.ActiveIndex := D.Count - 1;
        D.AddObject(TAdjustmentObject.CreateAdjust('HueSat', 160, 120, Pr)).Opacity := 200;
        Finish(D);
        InkPlane(D, M, 9);
        InkPlane(D, A, 10);
        InkPlane(D, B, 11);
        InkPlane(D, H, 12);
        InkPlane(D, P, 13);
        InkPlane(D, Q, 14);
        D.Changed;
        Check(LayerFxClipsOver(P), 'cmyk15: clips over' + Tag);
        Check(CmykCompositeSupported(D), 'cmyk15 clipped knockouts, adjustments: composited on the inks' + Tag);
        CheckDoc(D, 'cmyk15 clipped knockouts, adjustments');
      finally
        D.Free;
      end;
    end;
  finally
    Bits := SaveBits;
  end;
end;
(* ---- end cmyk15 ---- *)


procedure TestRandom;
var
  I: Integer;
  D: TImgDocument;
begin
  for I := 0 to 149 do
  begin
    RandKo := I mod 3 = 0;
    if I mod 2 = 0 then Bits := 16 else Bits := 8;
    case (I div 2) mod 4 of
      1: Space := wsLab;
      2: if Bits = 16 then Space := wsLinear else Space := wsRGB; (* compose32 *)
      3: Space := wsCmyk;
    else
      Space := wsRGB;
    end;
    D := RandomDoc;
    try
      CheckDoc(D, 'random ' + IntToStr(I), I mod 4 <> 0);
    finally
      D.Free;
    end;
  end;
end;

var
  I: Integer;
begin
  NPass := 0;
  NFail := 0;
  HiBandMinPixels := 1;
  try
    for I := 0 to 5 do
    begin
      if I mod 2 = 0 then Bits := 16 else Bits := 8;
      if I < 2 then Space := wsRGB else Space := wsLab;
      if I = 3 then Space := wsCmyk;
      if I = 4 then Space := wsLinear; (* compose32: a 32-bit file's *)
      (* I = 5: lab12: an 8-bit Lab document (Lab buffers, ImgLabStore) *)
      TestPlain;
      TestBevelModes; (* fxbevel *)
      TestGlows; (* fxglow *)
      TestGroups;
      TestClipping;
      TestKnockout;
      TestFillLayer;
      TestNewAdjustments;
      TestShapeMaskDocs; (* shapemask *)
      TestFrameDocs; (* frame12 *)
      TestCompose2Docs; (* compose2 *)
      TestShapeStrokeDocs; (* shapestroke *)
      TestBevel11Docs; (* bevel11 *)
      TestBevel12Docs; (* bevel12 *)
      TestBevel13Docs; (* bevel13 *)
      TestTurnedPatternDocs; (* pat11 *)
      TestPat12Docs; (* pat12 *)
      TestPat13Docs; (* pat13 *)
      TestCmykInkFx; (* cmyk12 *)
      TestCmyk13Docs; (* cmyk13 *)
      TestCmyk14Docs; (* cmyk14 *)
      TestCmyk15Docs; (* cmyk15 *)
      TestComp12Docs; (* comp12 *)
      TestLab13Docs; (* lab13 *)
      TestLab14Docs; (* lab14 *)
      TestLab15Docs; (* lab15 *)
      TestComp13Docs; (* comp13 *)
      TestPrec14Docs; (* prec14 *)
      TestComp16Docs; (* comp16 *)
    end;
    TestRandom;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestFxThreads: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
