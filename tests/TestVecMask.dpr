program TestVecMask;

(*
  FMXPaint - vector masks on ordinary layers (ImgVecMask), fill and shape
  layers drawn from their path (ImgVecFill), a clipping base's own stroke.

  - vector masks: a pixel layer's path masks it in the 8 and 16-bit
    compositors (exact half-pixel edges), with invert, disable, density
    and feather, times a raster mask; the same with row bands on four
    threads and for a part of the image; a mask path past the layer and a
    group's mask
  - .fxp and PSD: the mask and its parameters survive both
  - fills: solid and linear gradient fills against hand values; the
    whole canvas without a path; the shape's own stroke (centre, inside,
    outside, miter and bevel joins, a dash) by its coverage
  - corpus (FMX_PSD_CORPUS): vector-mask2.psd and 300dpi.psd draw their
    pixel-less fill layers and match their merged images; a clipping base's
    own stroke lies over its clipped layers (effects/stroke-composite.psd)

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPsd, ImgPsdLayers, ImgLayers, ImgHiBit,
  ImgHiPar, ImgLayerFx, ImgLayerFxPsd, ImgLayersHi, ImgPsdVector, ImgVecMask, ImgVecFill;

var
  NPass, NFail: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(NPass);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(NFail);
    WriteLn('FAIL ', Msg);
  end;
end;

function PS(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

function Near(V, Want, Tol: Integer): Boolean;
begin
  Result := Abs(V - Want) <= Tol;
end;

procedure SetKnot(var K: TVecKnot; X, Y: Double);
begin
  K.X := X;
  K.Y := Y;
  K.InX := X;
  K.InY := Y;
  K.OutX := X;
  K.OutY := Y;
  K.Linked := False;
end;

procedure AddRect(V: TVecShape; X0, Y0, X1, Y1: Double; Op: Integer);
var
  N: Integer;
begin
  N := Length(V.Subpaths);
  SetLength(V.Subpaths, N + 1);
  V.Subpaths[N].Closed := True;
  V.Subpaths[N].Op := Op;
  V.Subpaths[N].Rest := nil;
  SetLength(V.Subpaths[N].Knots, 4);
  SetKnot(V.Subpaths[N].Knots[0], X0, Y0);
  SetKnot(V.Subpaths[N].Knots[1], X1, Y0);
  SetKnot(V.Subpaths[N].Knots[2], X1, Y1);
  SetKnot(V.Subpaths[N].Knots[3], X0, Y1);
  V.Changed;
end;

(* white 64 x 48 over which a red layer (Lw x Lh at L, T) has a vector mask:
   the rectangle 16.5,8 - 40.5,32 in the document *)
function MaskDoc(L, T, Lw, Lh: Integer): TImgDocument;
var
  O: TImgObject;
  V: TVecShape;
begin
  Result := TImgDocument.Create(64, 48, MakePixel(255, 255, 255));
  O := TImgObject.Create('Masked', Lw, Lh);
  O.Raster.Clear(MakePixel(255, 0, 0));
  O.Left := L;
  O.Top := T;
  Result.AddObject(O);
  V := TVecShape.Create;
  V.Key := 'vmsk';
  AddRect(V, 16.5 - L, 8 - T, 40.5 - L, 32 - T, 1);
  SetObjVecShape(O, V);
  VecMaskSetup(O, 255, 0, 255, 0);
end;

function Comp8(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

(* the 16-bit composite, to 8 bits *)
function Comp16(D: TImgDocument; const CR: TIntRect): TRaster;
var
  H: TRaster16;
begin
  H := TRaster16.Create(0, 0);
  try
    HiLayersRender(D, H, CR);
    Result := TRaster.Create(H.Width, H.Height);
    H.ToRaster(Result);
  finally
    H.Free;
  end;
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((Length(A.Data) = 0) or CompareMem(@A.Data[0], @B.Data[0], Length(A.Data) * SizeOf(TPixel)));
end;

procedure CheckEdges(R: TRaster; const What: string);
var
  P: TPixel;
begin
  P := R.PixelPtr(30, 20)^;
  Check((P.R = 255) and (P.G = 0), What + ': inside the path the layer shows ' + PS(P));
  P := R.PixelPtr(8, 20)^;
  Check((P.R = 255) and (P.G = 255), What + ': outside it, hidden ' + PS(P));
  P := R.PixelPtr(16, 20)^;
  Check(Near(P.G, 128, 2), What + ': half a pixel on the left edge ' + PS(P));
  P := R.PixelPtr(40, 20)^;
  Check(Near(P.G, 128, 2), What + ': half a pixel on the right edge ' + PS(P));
  P := R.PixelPtr(30, 32)^;
  Check(P.G = 255, What + ': the bottom edge is exact ' + PS(P));
end;

procedure TestMasks;
var
  D: TImgDocument;
  R, R2, R3: TRaster;
  V: TVecShape;
  P: TPixel;
  M: TLayerMask;
  G: TImgGroup;
  O: TImgObject;
begin
  (* 8 bits *)
  D := MaskDoc(0, 0, 64, 48);
  try
    R := Comp8(D);
    try
      CheckEdges(R, '8-bit');
    finally
      R.Free;
    end;
    V := ObjVecShapeRaw(D[1]);
    V.Invert := True;
    V.Changed;
    R := Comp8(D);
    try
      P := R.PixelPtr(30, 20)^;
      Check(P.G = 255, 'inverted: the inside is hidden ' + PS(P));
      P := R.PixelPtr(8, 20)^;
      Check(P.G = 0, 'inverted: the outside shows ' + PS(P));
    finally
      R.Free;
    end;
    V.Invert := False;
    V.Disabled := True;
    V.Changed;
    R := Comp8(D);
    try
      P := R.PixelPtr(8, 20)^;
      Check(P.G = 0, 'disabled: the whole layer shows ' + PS(P));
    finally
      R.Free;
    end;
    V.Disabled := False;
    V.VDensity := 128;
    V.Changed;
    R := Comp8(D);
    try
      P := R.PixelPtr(8, 20)^;
      Check(Near(P.G, 128, 2), 'density 50%: the outside half hidden ' + PS(P));
      P := R.PixelPtr(30, 20)^;
      Check(P.G = 0, 'density 50%: the inside shows ' + PS(P));
    finally
      R.Free;
    end;
    V.VDensity := 255;
    V.VFeather := 4;
    V.Changed;
    R := Comp8(D);
    try
      P := R.PixelPtr(16, 20)^;
      Check(Near(P.G, 128, 6), 'feather 4: the edge stays at half ' + PS(P));
      Check((R.PixelPtr(13, 20)^.G > 150) and (R.PixelPtr(13, 20)^.G < 250) and
        (R.PixelPtr(19, 20)^.G > 5) and (R.PixelPtr(19, 20)^.G < 105),
        Format('feather 4: soft on both sides (%d, %d)', [R.PixelPtr(13, 20)^.G, R.PixelPtr(19, 20)^.G]));
      Check(R.PixelPtr(30, 20)^.G <= 3, Format('feather 4: the middle is solid (%d)', [R.PixelPtr(30, 20)^.G]));
    finally
      R.Free;
    end;
    V.VFeather := 0;
    V.Changed;
    (* times a raster mask: its left half hidden *)
    M := TLayerMask.CreateMask(32, 48, 0);
    M.Left := 0;
    M.Top := 0;
    M.DefaultColor := 255;
    M.Enabled := True;
    D[1].LayerMask := M;
    R := Comp8(D);
    try
      P := R.PixelPtr(20, 20)^;
      Check(P.G = 255, 'raster mask x vector mask: hidden by the raster mask ' + PS(P));
      P := R.PixelPtr(36, 20)^;
      Check(P.G = 0, 'raster mask x vector mask: shown by both ' + PS(P));
    finally
      R.Free;
    end;
    D[1].LayerMask := nil;
    M.Free;
  finally
    D.Free;
  end;
  (* 16 bits, one thread and four, the whole image and a part *)
  D := MaskDoc(0, 0, 64, 48);
  try
    ObjVecShapeRaw(D[1]).UFeather := 0;
    HiSetDocumentDepth(D, 16);
    HiParallelInstall(1);
    R := Comp16(D, IntRect(0, 0, 64, 48));
    try
      CheckEdges(R, '16-bit');
      HiBandMinPixels := 1;
      HiParallelInstall(4);
      R2 := Comp16(D, IntRect(0, 0, 64, 48));
      try
        Check(SameRaster(R, R2), '16-bit: four threads in bands give the same image');
      finally
        R2.Free;
      end;
      R2 := Comp16(D, IntRect(10, 5, 37, 29));
      try
        Check((R2.Width = 27) and (R2.PixelPtr(6, 15)^.G = R.PixelPtr(16, 20)^.G) and
          (R2.PixelPtr(20, 15)^.G = 0), '16-bit: a part of the image matches the whole');
      finally
        R2.Free;
      end;
      HiParallelInstall(1);
      HiBandMinPixels := 65536;
      (* density in 16 bits *)
      ObjVecShapeRaw(D[1]).VDensity := 64;
      ObjVecShapeRaw(D[1]).Changed;
      R3 := Comp16(D, IntRect(0, 0, 64, 48));
      try
        Check(Near(R3.PixelPtr(8, 20)^.G, 64, 2), '16-bit: density 25%, the outside 75% shown ' + PS(R3.PixelPtr(8, 20)^));
      finally
        R3.Free;
      end;
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
  (* a layer smaller than the path; the path's origin follows a move *)
  D := MaskDoc(20, 10, 30, 30);
  try
    R := Comp8(D);
    try
      P := R.PixelPtr(30, 20)^;
      Check(P.G = 0, 'small layer: shown inside ' + PS(P));
      P := R.PixelPtr(18, 20)^;
      Check(P.G = 255, 'small layer: nothing past its pixels ' + PS(P));
      P := R.PixelPtr(40, 20)^;
      Check(Near(P.G, 128, 2), 'small layer: the path''s edge ' + PS(P));
    finally
      R.Free;
    end;
    D[1].Left := D[1].Left + 2;
    R := Comp8(D);
    try
      P := R.PixelPtr(42, 20)^;
      Check(Near(P.G, 128, 2), 'moved layer: the mask moves with it ' + PS(P));
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
  (* a group's vector mask *)
  D := TImgDocument.Create(64, 48, MakePixel(255, 255, 255));
  try
    O := TImgObject.Create('In', 64, 48);
    O.Raster.Clear(MakePixel(0, 0, 255));
    O.Depth := 1;
    D.AddObject(O);
    (* the group sits above its contents *)
    G := TImgGroup.CreateGroup('Group');
    D.AddObject(G);
    V := TVecShape.Create;
    V.Key := 'vmsk';
    AddRect(V, 0, 0, 32, 48, 1);
    V.NotLink := True;
    SetObjVecShape(G, V);
    VecMaskSetup(G, 255, 0, 255, 0);
    V.AnchorX := 0;
    V.AnchorY := 0;
    R := Comp8(D);
    try
      Check((R.PixelPtr(10, 10)^.B = 255) and (R.PixelPtr(10, 10)^.R = 0) and
        (R.PixelPtr(50, 10)^.R = 255), 'a group''s vector mask ' + PS(R.PixelPtr(10, 10)^) + PS(R.PixelPtr(50, 10)^));
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestFiles;
var
  D, B: TImgDocument;
  S: TMemoryStream;
  V, W: TVecShape;
  R, R2: TRaster;
begin
  D := MaskDoc(0, 0, 64, 48);
  S := TMemoryStream.Create;
  try
    V := ObjVecShapeRaw(D[1]);
    V.VDensity := 200;
    V.VFeather := 1.5;
    V.Changed;
    R := Comp8(D);
    try
      SaveImageToStream(D, S, '.fxp');
      S.Position := 0;
      B := LoadImageFromStream(S, '.fxp');
      try
        W := ObjVecMask(B[1]);
        Check((W <> nil) and (W.VDensity = 200) and (Abs(W.VFeather - 1.5) < 1e-9) and W.IsMask,
          '.fxp: the vector mask and its parameters come back');
        R2 := Comp8(B);
        try
          Check(SameRaster(R, R2), '.fxp: the same image');
        finally
          R2.Free;
        end;
      finally
        B.Free;
      end;
      S.Clear;
      SavePsdToStream(D, S);
      S.Position := 0;
      B := LoadPsdFromStream(S);
      try
        W := ObjVecMask(B[B.Count - 1]);
        Check((W <> nil) and (W.VDensity = 200) and (Abs(W.VFeather - 1.5) < 1e-6),
          'PSD: the vector mask and its parameters come back');
        Check(Pos('vector masks', PsdLastReasons) = 0, 'PSD: no reason given for it: ' + PsdLastReasons);
        R2 := Comp8(B);
        try
          Check(SameRaster(R, R2), 'PSD: the same image');
        finally
          R2.Free;
        end;
      finally
        B.Free;
      end;
    finally
      R.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

procedure TestFills;
var
  O: TImgObject;
  V: TVecShape;
  E: TLayerEffect;
  P: TPixel;
  C: TFxSingleArray;
  Dash: TFxSingleArray;
  W: Integer;
begin
  O := TImgObject.Create('Fill', 1, 1);
  V := TVecShape.Create;
  E := TLayerEffect.Create(fxColorOverlay);
  try
    V.Key := 'vsms';
    AddRect(V, 10.5, 10, 30.5, 20, 1);
    E.Color := MakePixel(0, 128, 255);
    RenderVecFill(O, V, 0, 0, E, nil, nil, 0, IntRect(0, 0, 64, 48), IntRect(0, 0, 0, 0), 0, 0, False, False);
    Check((O.Left = 10) and (O.Top = 10) and (O.Raster.Width = 21) and (O.Raster.Height = 10),
      Format('solid fill: drawn over the path''s pixels (%d,%d %dx%d)', [O.Left, O.Top, O.Raster.Width, O.Raster.Height]));
    P := O.Raster.PixelPtr(5, 5)^;
    Check((P.R = 0) and (P.G = 128) and (P.B = 255) and (P.A = 255), 'solid fill: its colour ' + PS(P));
    P := O.Raster.PixelPtr(0, 5)^;
    Check(Near(P.A, 128, 1) and (P.G = 128), 'solid fill: a half-covered edge pixel ' + PS(P));
    (* no path: the whole canvas *)
    RenderVecFill(O, nil, 0, 0, E, nil, nil, 0, IntRect(0, 0, 64, 48), IntRect(0, 0, 0, 0), 0, 0, True, False);
    Check((O.Raster.Width = 64) and (O.Raster.Height = 48) and (O.Raster.PixelPtr(63, 47)^.A = 255) and (O.Hi <> nil),
      'fill without a path: the whole canvas, with its 16-bit pixels');
  finally
    E.Free;
  end;
  (* a linear gradient, black to white, left to right over the path *)
  E := TLayerEffect.Create(fxGradientOverlay);
  try
    E.Angle := 0;
    E.GradStyle := 0;
    E.Scale := 100;
    E.Align := True;
    SetLength(E.Gradient.Stops, 2);
    E.Gradient.Stops[0].Loc := 0;
    E.Gradient.Stops[0].Mid := 50;
    E.Gradient.Stops[0].Color := MakePixel(0, 0, 0);
    E.Gradient.Stops[1].Loc := 4096;
    E.Gradient.Stops[1].Mid := 50;
    E.Gradient.Stops[1].Color := MakePixel(255, 255, 255);
    SetLength(E.Gradient.Alphas, 2);
    E.Gradient.Alphas[0].Loc := 0;
    E.Gradient.Alphas[0].Mid := 50;
    E.Gradient.Alphas[0].Opacity := 100;
    E.Gradient.Alphas[1].Loc := 4096;
    E.Gradient.Alphas[1].Mid := 50;
    E.Gradient.Alphas[1].Opacity := 100;
    E.Method := 'Gcls';
    V.Subpaths := nil;
    AddRect(V, 0, 0, 40, 10, 1);
    RenderVecFill(O, V, 0, 0, E, nil, nil, 0, IntRect(0, 0, 64, 48), IntRect(0, 0, 0, 0), 0, 0, False, False);
    P := O.Raster.PixelPtr(0, 5)^;
    Check(P.R < 8, 'gradient fill: dark at the left ' + PS(P));
    P := O.Raster.PixelPtr(20, 5)^;
    Check(Near(P.R, 134, 6), 'gradient fill: middle grey in the middle ' + PS(P));
    P := O.Raster.PixelPtr(39, 5)^;
    Check(P.R > 247, 'gradient fill: light at the right ' + PS(P));
  finally
    E.Free;
  end;
  (* the shape's own stroke: a 20 x 20 square at 10, 10, width 4 *)
  V.Subpaths := nil;
  AddRect(V, 10, 10, 30, 30, 1);
  V.Stroke.Present := True;
  V.Stroke.Enabled := True;
  V.Stroke.FillEnabled := True;
  V.Stroke.Width := 4;
  V.Stroke.Align := 1;
  V.Stroke.Join := 0;
  V.Stroke.MiterLimit := 100;
  W := 40;
  VecStrokePlane(V, 0, 0, IntRect(0, 0, 40, 40), nil, 0, C);
  Check((C[20 * W + 7] = 0) and (Abs(C[20 * W + 8] - 1) < 1e-3) and (Abs(C[20 * W + 11] - 1) < 1e-3) and
    (C[20 * W + 12] = 0), 'centred stroke: two pixels each side of the edge');
  Check(Abs(C[8 * W + 8] - 1) < 1e-3, 'miter join: the corner is square');
  V.Stroke.Join := 2;
  VecStrokePlane(V, 0, 0, IntRect(0, 0, 40, 40), nil, 0, C);
  Check(C[8 * W + 8] < 0.6, Format('bevel join: the corner is cut (%.2f)', [C[8 * W + 8]]));
  V.Stroke.Join := 0;
  V.Stroke.Align := 0;
  VecStrokePlane(V, 0, 0, IntRect(0, 0, 40, 40), nil, 0, C);
  Check((C[20 * W + 9] = 0) and (Abs(C[20 * W + 10] - 1) < 1e-3) and (Abs(C[20 * W + 13] - 1) < 1e-3) and
    (C[20 * W + 14] < 1e-3), 'inside stroke: four pixels inside the path');
  V.Stroke.Align := 2;
  VecStrokePlane(V, 0, 0, IntRect(0, 0, 40, 40), nil, 0, C);
  Check((Abs(C[20 * W + 6] - 1) < 1e-3) and (Abs(C[20 * W + 9] - 1) < 1e-3) and (C[20 * W + 10] < 1e-3) and
    (C[20 * W + 5] < 1e-3), 'outside stroke: four pixels outside the path');
  (* a dash of 1 width on, 1 off along the top edge (centred) *)
  V.Stroke.Align := 1;
  V.Stroke.Width := 2;
  SetLength(Dash, 2);
  Dash[0] := 1;
  Dash[1] := 1;
  VecStrokePlane(V, 0, 0, IntRect(0, 0, 40, 40), Dash, 0, C);
  Check((C[10 * W + 13] < 1e-3) and (Abs(C[10 * W + 15] - 1) < 1e-3) and (C[10 * W + 17] < 1e-3),
    Format('dashed stroke: 2 pixels on, 2 off (%.2f %.2f %.2f)', [C[10 * W + 13], C[10 * W + 15], C[10 * W + 17]]));
  (* fill and stroke together: the stroke over the fill *)
  E := TLayerEffect.Create(fxColorOverlay);
  try
    E.Color := MakePixel(255, 0, 0);
    V.Stroke.Width := 4;
    V.Stroke.Align := 0;
    RenderVecFill(O, V, 0, 0, E, E, nil, 0, IntRect(0, 0, 64, 48), IntRect(0, 0, 0, 0), 0, 0, False, False);
    P := O.Raster.PixelPtr(10 - O.Left, 20 - O.Top)^;
    Check((P.A = 255) and (P.R = 255), 'fill and inside stroke: the edge pixel is whole ' + PS(P));
  finally
    E.Free;
  end;
  V.Free;
  O.Free;
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Length(A.Data) - 1 do
    Result := Max(Result, Max(Max(Abs(A.Data[I].R - B.Data[I].R), Abs(A.Data[I].G - B.Data[I].G)),
      Abs(A.Data[I].B - B.Data[I].B)));
end;

procedure TestCorpus(const Root: string);
var
  D, Pv: TImgDocument;
  F: string;
  R, R2: TRaster;
  MaxD, X, Y, K: Integer;
  P: TPixel;
begin
  for K := 0 to 1 do
  begin
    if K = 0 then F := Root + 'vector-mask2.psd' else F := Root + '300dpi.psd';
    if not FileExists(F) then
    begin
      WriteLn('NOTE: ', F, ' missing');
      Continue;
    end;
    D := LoadImageFile(F);
    try
      Check(Pos('without pixels', PsdLastReasons) = 0, ExtractFileName(F) + ': fill layers drawn (' + PsdLastReasons + ')');
      PsdForcePreview := True;
      try
        Pv := LoadImageFile(F);
      finally
        PsdForcePreview := False;
      end;
      try
        R := Comp8(D);
        R2 := Comp8(Pv);
        try
          MaxD := MaxDiff(R, R2);
          Check(MaxD <= 12, Format('%s: drawn like the merged image (max %d)', [ExtractFileName(F), MaxD]));
        finally
          R.Free;
          R2.Free;
        end;
      finally
        Pv.Free;
      end;
    finally
      D.Free;
    end;
  end;
  F := Root + 'effects' + PathDelim + 'stroke-composite.psd';
  if FileExists(F) then
  begin
    D := LoadImageFile(F);
    try
      R := Comp8(D);
      try
        (* the right edge of the first base: its red stroke over the blue
           layer clipped to it *)
        MaxD := 0;
        for Y := 25 to 40 do
          for X := 115 to 121 do
          begin
            P := R.PixelPtr(X, Y)^;
            if (P.R > 200) and (P.G < 60) and (P.B < 60) then Inc(MaxD);
          end;
        Check(MaxD >= 16, Format('clipping base: its own stroke over the clipped layer (%d red pixels)', [MaxD]));
      finally
        R.Free;
      end;
    finally
      D.Free;
    end;
  end;
end;

var
  Root: string;
begin
  TestMasks;
  TestFiles;
  TestFills;
  Root := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if Root = '' then Root := GetEnvironmentVariable('PSD_CORPUS');
  if (Root <> '') and DirectoryExists(Root) then TestCorpus(IncludeTrailingPathDelimiter(Root))
  else WriteLn('NOTE: FMX_PSD_CORPUS not set, corpus checks skipped');
  WriteLn(Format('TestVecMask: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
