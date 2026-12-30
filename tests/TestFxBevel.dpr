program TestFxBevel;

(*
  FMXPaint - Bevel and Emboss, inner shadows and satin as Photoshop draws
  them (ImgFxBevel, ImgLayerFx).

  - the smooth height: box radius per style, two box passes, the slope
    factor (negative for Down)
  - the lighting: a flat face takes no light; a face turned to the light
    is lit, one turned away is shaded, by the formulas of ImgFxBevel
  - the special modes' neutral mix: the colour moves to the neutral colour
    and the weight becomes 1; plain modes are left alone
  - drawing: 8 and 16 bits agree for bevels lit in Linear Dodge / Burn and
    for a pillow emboss; a pillow's outside is lit turned over; an inner
    shadow and satin do not change when the layer moves near the canvas
    edge (their planes are padded)
  - PSD: a descriptor mode named by the layer record's key ('lddg') reads
    as that mode
  - reference renders: when FMX_PSD_CORPUS (or PSD_CORPUS) names
    psd-tools' test files, the bevel, emboss, inner shadow and satin layers
    of layer_effects.psd match Photoshop's merged image (mean < 1.5
    levels, max < 10, over each layer's box)

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPsd, ImgPsdLayers, ImgLayers, ImgHiBit,
  ImgLayerFx, ImgLayerFxPsd, ImgLayersHi, ImgFxBevel;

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

function Disc(D: TImgDocument; const Name: string; L, T, Sz: Integer; const C: TPixel): TImgObject;
var
  X, Y: Integer;
  R, V: Double;
begin
  Result := TImgObject.Create(Name, Sz, Sz);
  Result.Left := L;
  Result.Top := T;
  for Y := 0 to Sz - 1 do
    for X := 0 to Sz - 1 do
    begin
      R := Sqrt(Sqr(X + 0.5 - Sz / 2) + Sqr(Y + 0.5 - Sz / 2));
      V := EnsureRange(Sz * 0.4 - R + 0.5, 0, 1);
      Result.Raster[X, Y] := MakePixel(C.R, C.G, C.B, Round(V * 255));
    end;
  D.AddObject(Result);
end;

function NewDoc(W, H: Integer): TImgDocument;
begin
  Result := TImgDocument.Create(W, H, MakePixel(128, 140, 150));
end;

function Render(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

{ ---- the formulas ---- }

procedure TestHeight;
var
  P, Ht: TFxSingleArray;
  I, X, Y, W: Integer;
  K, S: Double;
begin
  Check(FxBevelRadius(0, 41) = 20, 'inner bevel radius trunc(S / 2)');
  Check(FxBevelRadius(1, 9) = 4, 'outer bevel radius trunc(S / 2)');
  Check(FxBevelRadius(2, 41) = 10, 'emboss radius trunc(S / 4)');
  Check(FxBevelRadius(3, 5) = 1, 'pillow radius trunc(S / 4)');
  (* an impulse in the middle keeps its mass, spread over (4 R + 1)^2 *)
  W := 21;
  SetLength(P, W * W);
  for I := 0 to High(P) do P[I] := 0;
  P[10 * W + 10] := 1;
  FxBoxBlur2(P, W, W, 2);
  S := 0;
  for I := 0 to High(P) do S := S + P[I];
  Check(Abs(S - 1) < 1e-5, 'two box passes keep the mass');
  Check((P[10 * W + 18] = 0) and (P[10 * W + 14] > 0), 'two box passes of radius 2 reach 4 pixels');
  Check(Abs(P[10 * W + 10] - 25 / 625) < 1e-5, 'the tent''s peak');
  (* a square: the height is 1 deep inside and 0 far outside, half at the edge *)
  W := 60;
  SetLength(P, W * W);
  for Y := 0 to W - 1 do
    for X := 0 to W - 1 do
      if (X >= 15) and (X < 45) and (Y >= 15) and (Y < 45) then P[Y * W + X] := 1 else P[Y * W + X] := 0;
  FxBevelSmoothHeight(P, W, W, 0, 10, 100, True, Ht, K);
  Check(Abs(Ht[30 * W + 30] - 1) < 1e-5, 'smooth height: 1 inside');
  Check(Abs(Ht[30 * W + 2]) < 1e-5, 'smooth height: 0 outside');
  Check(Abs(Ht[30 * W + 15] - Ht[30 * W + 14] - (Ht[30 * W + 16] - Ht[30 * W + 13]) / 3) < 0.2,
    'smooth height: a slope across the edge');
  Check(Abs(K - 10) < 1e-9, 'slope factor (R + R2 + 1) x depth (bevel11: boxes 11 and 9 for size 10)');
  FxBevelSmoothHeight(P, W, W, 0, 10, 50, False, Ht, K);
  Check(Abs(K + 5) < 1e-9, 'Down turns the slope over');
end;

procedure TestLight;
var
  Ht, Hi, Sh: TFxSingleArray;
  X, Y, W: Integer;
  Lin: TFxContour;
  Shade, Flat, NX, NZ, L: Double;
begin
  W := 20;
  SetLength(Ht, W * W);
  (* a ramp rising to the right (x) *)
  for Y := 0 to W - 1 do
    for X := 0 to W - 1 do
      Ht[Y * W + X] := X / W;
  Lin.Name := '';
  Lin.Pts := nil;
  (* light from the right (0 degrees), at 30 degrees: the ramp faces away *)
  FxBevelLight(Ht, nil, W, W, 4, 0, 0, 30, Lin, True, False, Hi, Sh);
  NX := -4 / W;
  NZ := 1;
  L := Sqrt(NX * NX + NZ * NZ);
  Shade := (NX / L) * Cos(30 * Pi / 180) + (NZ / L) * Sin(30 * Pi / 180);
  Flat := Sin(30 * Pi / 180);
  Check(Hi[10 * W + 10] < 1e-6, 'a face turned from the light takes no highlight');
  Check(Abs(Sh[10 * W + 10] - (Flat - Shade) / Flat) < 1e-3, 'shadow = (flat - shade) / flat');
  (* light from the left (180 degrees): the ramp faces it *)
  FxBevelLight(Ht, nil, W, W, 4, 0, 180, 30, Lin, True, False, Hi, Sh);
  Shade := (-NX / L) * Cos(30 * Pi / 180) + (NZ / L) * Sin(30 * Pi / 180);
  Check(Sh[10 * W + 10] < 1e-6, 'a face turned to the light takes no shadow');
  Check(Abs(Hi[10 * W + 10] - (Shade - Flat) / (1 - Flat)) < 1e-3, 'highlight = (shade - flat) / (1 - flat)');
  (* flat *)
  for X := 0 to High(Ht) do Ht[X] := 0.5;
  FxBevelLight(Ht, nil, W, W, 4, 0, 120, 30, Lin, True, False, Hi, Sh);
  Check((Hi[10 * W + 10] < 1e-6) and (Sh[10 * W + 10] < 1e-6), 'a flat face takes neither');
end;

procedure TestNeutral;
var
  R, G, B, Wt: Double;
begin
  R := 1;
  G := 0.5;
  B := 0;
  Wt := 0.25;
  Check(not FxNeutralMix(bmMultiply, R, G, B, Wt) and (Wt = 0.25) and (R = 1), 'Multiply fades as before');
  Check(not FxNeutralMix(bmScreen, R, G, B, Wt), 'Screen fades as before');
  Check(FxNeutralMix(bmAdd, R, G, B, Wt) and (Abs(Wt - 1) < 1e-9) and (Abs(R - 0.25) < 1e-6) and
    (Abs(G - 0.125) < 1e-6), 'Linear Dodge: towards black, in full');
  R := 0;
  G := 0;
  B := 0;
  Wt := 0.5;
  Check(FxNeutralMix(bmLinearBurn, R, G, B, Wt) and (Abs(R - 0.5) < 1e-6), 'Linear Burn: towards white');
  R := 1;
  G := 1;
  B := 1;
  Wt := 0.5;
  Check(FxNeutralMix(bmVividLight, R, G, B, Wt) and (Abs(R - 0.75) < 1e-6), 'Vivid Light: towards grey');
end;

{ ---- drawing ---- }

function Max816(D: TImgDocument): Integer;
var
  A: TRaster;
  B: TRaster16;
  I: Integer;
  P: TPixel;
  Q: TPixel16;
begin
  A := Render(D);
  HiSetDocumentDepth(D, 16);
  B := TRaster16.Create(D.Width, D.Height);
  try
    HiComposite(D, B);
    Result := 0;
    for I := 0 to D.Width * D.Height - 1 do
    begin
      P := A.Data[I];
      Q := B.Data[I];
      Result := Max(Result, Abs(P.R - Round(Q.R / 257)));
      Result := Max(Result, Abs(P.G - Round(Q.G / 257)));
      Result := Max(Result, Abs(P.B - Round(Q.B / 257)));
    end;
  finally
    A.Free;
    B.Free;
  end;
end;

procedure TestDepths;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  M: Integer;
begin
  D := NewDoc(160, 100);
  try
    O := Disc(D, 'Linear', 5, 5, 80, MakePixel(220, 190, 40));
    E := EnsureObjFx(O).AddNew(fxBevel);
    E.UseGlobal := False;
    E.Size := 20;
    E.HiMode := bmAdd;
    E.HiOpacity := 15;
    E.ShMode := bmLinearBurn;
    E.ShColor := MakePixel(244, 210, 21);
    E.ShOpacity := 70;
    O := Disc(D, 'Pillow', 80, 10, 70, MakePixel(60, 120, 220));
    E := EnsureObjFx(O).AddNew(fxBevel);
    E.UseGlobal := False;
    E.BevelStyle := 3;
    E.Size := 12;
    M := Max816(D);
    Check(M <= 2, Format('8 and 16 bits agree on bevels in special modes (max %d)', [M]));
  finally
    D.Free;
  end;
end;

procedure TestPillow;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  A: TRaster;
  InTop, OutTop: Integer;
begin
  (* light from above (90 degrees): inside, the top rim rises to it (light);
     the outside dips, so just outside the top it faces away (dark) *)
  D := NewDoc(100, 100);
  try
    O := Disc(D, 'Pillow', 10, 10, 80, MakePixel(128, 128, 128));
    E := EnsureObjFx(O).AddNew(fxBevel);
    E.UseGlobal := False;
    E.BevelStyle := 3;
    E.Size := 16;
    E.Angle := 90;
    E.Altitude := 30;
    A := Render(D);
    try
      InTop := A[50, 21].R;
      OutTop := A[50, 15].R;
      Check(InTop > 128, Format('pillow: lit inside the top rim (%d)', [InTop]));
      Check(OutTop < 128, Format('pillow: shaded just outside the top (%d)', [OutTop]));
    finally
      A.Free;
    end;
  finally
    D.Free;
  end;
end;

(* an effect of one disc must look the same wherever the disc lies, also
   when it touches the canvas' edge (the effect's plane is padded) *)
procedure TestPadding(K: TFxKind; const What: string);
var
  D1, D2: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  A, B: TRaster;
  X, Y, M: Integer;

  procedure Setup(D: TImgDocument; L, T: Integer);
  begin
    O := Disc(D, 'Disc', L, T, 60, MakePixel(200, 200, 200));
    E := EnsureObjFx(O).AddNew(K);
    E.UseGlobal := False;
    E.Distance := 20;
    E.Size := 25;
    E.Angle := -60;
    E.Color := MakePixel(0, 0, 0);
    E.Opacity := 60;
  end;

begin
  D1 := NewDoc(200, 200);
  D2 := NewDoc(200, 200);
  try
    Setup(D1, 70, 70);
    Setup(D2, 0, 0);
    A := Render(D1);
    B := Render(D2);
    try
      M := 0;
      for Y := 6 to 53 do
        for X := 6 to 53 do
          M := Max(M, Abs(A[X + 70, Y + 70].R - B[X, Y].R));
      Check(M <= 1, Format('%s: the same at the canvas edge (max %d)', [What, M]));
    finally
      A.Free;
      B.Free;
    end;
  finally
    D1.Free;
    D2.Free;
  end;
end;

{ ---- PSD ---- }

function CorpusDir: string;
begin
  Result := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if Result = '' then Result := GetEnvironmentVariable('PSD_CORPUS');
  if Result <> '' then Result := IncludeTrailingPathDelimiter(Result);
end;

procedure TestModeKey;
var
  F: string;
  D: TImgDocument;
  Fx: TLayerFx;
  I, J: Integer;
  Found: Boolean;
begin
  F := CorpusDir + 'clipping-order' + PathDelim + 'smart-complex-four-10.psd';
  if (CorpusDir = '') or not FileExists(F) then
  begin
    WriteLn('SKIP mode keys: no corpus');
    Exit;
  end;
  D := LoadImageFile(F);
  try
    Found := False;
    for I := 0 to D.Count - 1 do
    begin
      Fx := ObjFx(D[I]);
      if Fx <> nil then
        for J := 0 to Fx.Count - 1 do
          if (Fx[J].Kind = fxInnerShadow) and (Fx[J].Mode = bmAdd) then Found := True;
    end;
    Check(Found, 'an inner shadow in ''lddg'' reads as Linear Dodge');
  finally
    D.Free;
  end;
end;

procedure TestReference;
var
  F: string;
  D, P: TImgDocument;
  A, B: TRaster;
  I, X, Y, Mx, N: Integer;
  Sum: Double;
  Names: array[0..3] of string;
  O: TImgObject;
  R: TIntRect;
begin
  F := CorpusDir + 'layer_effects.psd';
  if (CorpusDir = '') or not FileExists(F) then
  begin
    WriteLn('SKIP reference: no corpus');
    Exit;
  end;
  Names[0] := 'Bevel';
  Names[1] := 'Emboss';
  Names[2] := 'Inner Shadow';
  Names[3] := 'Satin';
  D := LoadImageFile(F);
  PsdForcePreview := True;
  try
    P := LoadImageFile(F);
  finally
    PsdForcePreview := False;
  end;
  A := Render(D);
  B := Render(P);
  try
    for I := 0 to 3 do
    begin
      O := nil;
      for X := 0 to D.Count - 1 do
        if D[X].Name = Names[I] then O := D[X];
      Check(O <> nil, 'layer ' + Names[I]);
      if O = nil then Continue;
      R := IntRect(Max(0, O.Left - 6), Max(0, O.Top - 6), Min(D.Width, O.Left + O.Raster.Width + 6),
        Min(D.Height, O.Top + O.Raster.Height + 6));
      Mx := 0;
      Sum := 0;
      N := 0;
      for Y := R.Top to R.Bottom - 1 do
        for X := R.Left to R.Right - 1 do
        begin
          Mx := Max(Mx, Abs(A[X, Y].R - B[X, Y].R));
          Mx := Max(Mx, Abs(A[X, Y].G - B[X, Y].G));
          Mx := Max(Mx, Abs(A[X, Y].B - B[X, Y].B));
          Sum := Sum + Abs(A[X, Y].R - B[X, Y].R) + Abs(A[X, Y].G - B[X, Y].G) + Abs(A[X, Y].B - B[X, Y].B);
          Inc(N, 3);
        end;
      Check((Mx < 10) and (Sum / Max(N, 1) < 1.5),
        Format('layer_effects.psd %s matches Photoshop (max %d, mean %.2f)', [Names[I], Mx, Sum / Max(N, 1)]));
    end;
  finally
    A.Free;
    B.Free;
    D.Free;
    P.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestHeight;
    TestLight;
    TestNeutral;
    TestDepths;
    TestPillow;
    TestPadding(fxInnerShadow, 'inner shadow');
    TestPadding(fxSatin, 'satin');
    TestModeKey;
    TestReference;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestFxBevel: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
