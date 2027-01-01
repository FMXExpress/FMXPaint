program TestWarp;

(*
  FMXPaint - engine tests for ImgWarp (perspective, skew, mesh, lens,
  straighten, red-eye). Prints PASS/FAIL lines, exit code 1 on failure.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTransform, ImgWarp;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS  ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL  ', Msg);
  end;
end;

function MakeImage(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[X, Y] := MakePixel(Clamp255(20 + X * 200 div W), Clamp255(30 + Y * 190 div H),
        ((X div 7) xor (Y div 5)) and 1 * 150 + 50);
end;

function SameRaster(A, B: TRaster; Tol: Integer): Boolean;
var
  I: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for I := 0 to A.Width * A.Height - 1 do
    if (Abs(A.Data[I].R - B.Data[I].R) > Tol) or (Abs(A.Data[I].G - B.Data[I].G) > Tol) or
       (Abs(A.Data[I].B - B.Data[I].B) > Tol) or (Abs(A.Data[I].A - B.Data[I].A) > Tol) then
      Exit(False);
end;

function Near(const P: TFPoint; X, Y: Double; Tol: Double = 1E-3): Boolean;
begin
  Result := (Abs(P.X - X) < Tol) and (Abs(P.Y - Y) < Tol);
end;

procedure TestHomography;
var
  S, D: TWarpQuad;
  H, Inv: THomography;
  I: Integer;
  P: TFPoint;
  Ok: Boolean;
begin
  S := RectQuad(0, 0, 100, 50);
  D[0] := FPoint(10, 20); D[1] := FPoint(130, 5);
  D[2] := FPoint(120, 90); D[3] := FPoint(-5, 70);
  Check(ComputeHomography(S, D, H), 'homography computed');
  Ok := True;
  for I := 0 to 3 do
  begin
    P := ApplyHomography(H, S[I].X, S[I].Y);
    if not Near(P, D[I].X, D[I].Y) then Ok := False;
  end;
  Check(Ok, 'known homography maps all four corners');
  Check(InvertHomography(H, Inv), 'homography invertible');
  Ok := True;
  for I := 0 to 3 do
  begin
    P := ApplyHomography(Inv, D[I].X, D[I].Y);
    if not Near(P, S[I].X, S[I].Y) then Ok := False;
  end;
  Check(Ok, 'inverse maps corners back');
  P := ApplyHomography(H, 50, 25);
  Check((P.X > 10) and (P.X < 120) and (P.Y > 10) and (P.Y < 80), 'centre maps inside the quad');
  D[2] := FPoint(70, 30); D[3] := FPoint(40, 20); (* collinear-ish degenerate check *)
  D[0] := FPoint(10, 10); D[1] := FPoint(20, 10); D[2] := FPoint(30, 10); D[3] := FPoint(40, 10);
  Check(not ComputeHomography(S, D, H), 'degenerate quad rejected');
  Check(QuadIsConvex(RectQuad(0, 0, 5, 5)), 'rect quad convex');
end;

procedure TestPerspective;
var
  Src, R, R2: TRaster;
  NL, NT, X: Integer;
  Q: TWarpQuad;
  Ok: Boolean;
begin
  Src := MakeImage(40, 30);
  try
    R := PerspectiveWarp(Src, 5, 7, RectQuad(5, 7, 45, 37), rqBicubic, NL, NT);
    Check((NL = 5) and (NT = 7) and SameRaster(R, Src, 0), 'identity quad is exact');
    R.Free;
    R := PerspectiveWarp(Src, 5, 7, RectQuad(8, 2, 48, 32), rqBilinear, NL, NT);
    Check((NL = 8) and (NT = 2) and SameRaster(R, Src, 0), 'integer translation is exact');
    R.Free;
    (* sub-pixel quad equal to source rect: general path, tiny tolerance *)
    Q := RectQuad(0, 0, 40, 30);
    Q[1].X := 40.0000001;
    R := PerspectiveWarp(Src, 0, 0, Q, rqBilinear, NL, NT);
    Check(SameRaster(R, Src, 1), 'general path near-identity matches (+-1)');
    R.Free;
    (* scale 2x: bbox doubles, corners keep colour *)
    R := PerspectiveWarp(Src, 0, 0, RectQuad(0, 0, 80, 60), rqBilinear, NL, NT);
    Check((R.Width = 80) and (R.Height = 60) and (NL = 0) and (NT = 0), 'scale-2 quad bbox 80x60');
    Check((Abs(R[40, 30].R - Src[20, 15].R) <= 4) and (R[40, 30].A = 255), 'scale-2 samples the source');
    R.Free;
    (* trapezoid: tight bbox, transparent outside, opaque inside, AA edge *)
    Q[0] := FPoint(20, 0); Q[1] := FPoint(60, 0); Q[2] := FPoint(80, 50); Q[3] := FPoint(0, 50);
    R := PerspectiveWarp(Src, 0, 0, Q, rqBicubic, NL, NT);
    Check((NL = 0) and (NT = 0) and (R.Width = 80) and (R.Height = 50), 'trapezoid tight bbox');
    Check((R[1, 1].A = 0) and (R[78, 1].A = 0), 'outside the trapezoid is transparent');
    Check(R[40, 25].A = 255, 'inside the trapezoid is opaque');
    Ok := False;
    for X := 0 to 20 do
      if (R[X, 25].A > 0) and (R[X, 25].A < 255) then Ok := True;
    Check(Ok, 'slanted edge is antialiased');
    R2 := PerspectiveWarp(Src, 0, 0, Q, rqNearest, NL, NT);
    Check(R2.Width = 80, 'nearest quality works');
    R2.Free;
    R.Free;
    (* skew bbox *)
    R := SkewRaster(Src, 0, 0, 45, 0, rqBilinear, NL, NT);
    Check((R.Width = 70) and (R.Height = 30), Format('skew 45 deg horizontal bbox 70x30 (got %dx%d)', [R.Width, R.Height]));
    Check(NL = -15, Format('skew is centred (left %d)', [NL]));
    R.Free;
    R := SkewRaster(Src, 0, 0, 0, -45, rqBilinear, NL, NT);
    Check((R.Width = 40) and (R.Height = 70), Format('skew 45 deg vertical bbox 40x70 (got %dx%d)', [R.Width, R.Height]));
    R.Free;
    R := SkewRaster(Src, 0, 0, 0, 0, rqBilinear, NL, NT);
    Check(SameRaster(R, Src, 0), 'skew 0 is identity');
    R.Free;
  finally
    Src.Free;
  end;
end;

procedure TestMesh;
var
  Src, R, R2: TRaster;
  M: TWarpMesh;
  OX, OY: Integer;
  P: TFPoint;
  Ok: Boolean;
  I, J: Integer;
begin
  Src := MakeImage(60, 40);
  try
    M := MakeMesh(60, 40, 4, 3);
    Check(MeshIsIdentity(M), 'new mesh is identity');
    R := MeshWarp(Src, M, rqBilinear, OX, OY);
    Check((OX = 0) and (OY = 0) and SameRaster(R, Src, 0), 'identity mesh exact');
    R.Free;
    (* translate all points by +10.0,+5.0 -> output equals input up to rounding *)
    for I := 0 to High(M.Pts) do
    begin
      M.Pts[I].X := M.Pts[I].X + 0.25;
      M.Pts[I].Y := M.Pts[I].Y;
    end;
    R := MeshWarp(Src, M, rqBilinear, OX, OY);
    Check((OX = 0) and (R.Width = 61) and (R.Height = 40), 'translated mesh bbox');
    Ok := True;
    for J := 2 to 37 do
      for I := 2 to 57 do
        if Abs(R[I, J].G - Src[I, J].G) > 3 then Ok := False;
    Check(Ok, 'sub-pixel translated mesh keeps content (no cracks)');
    R.Free;
    (* pull the centre point: output bbox unchanged, content moved *)
    M := MakeMesh(60, 40, 2, 2);
    P := MeshPoint(M, 1, 1);
    SetMeshPoint(M, 1, 1, FPoint(P.X + 10, P.Y + 5));
    R := MeshWarp(Src, M, rqBicubic, OX, OY);
    Check((R.Width = 60) and (R.Height = 40), 'inner-point mesh keeps bbox');
    Ok := True;
    for J := 0 to R.Height - 1 do
      for I := 0 to R.Width - 1 do
        if R[I, J].A <> 255 then Ok := False;
    Check(Ok, 'inner-point mesh has no holes');
    Check(Abs(R[40, 25].R - Src[30, 20].R) <= 6, 'centre of source lands at moved point');
    R.Free;
    (* strongly bent mesh (regression: root choice of the bilinear inverse) *)
    R := TRaster.Create(480, 340, MakePixel(200, 200, 200));
    M := MakeMesh(480, 340, 4, 4);
    P := MeshPoint(M, 2, 2); SetMeshPoint(M, 2, 2, FPoint(P.X + 61.6, P.Y + 48.8));
    P := MeshPoint(M, 2, 0); SetMeshPoint(M, 2, 0, FPoint(P.X, P.Y - 57.8));
    P := MeshPoint(M, 4, 2); SetMeshPoint(M, 4, 2, FPoint(P.X + 71.9, P.Y));
    P := MeshPoint(M, 1, 3); SetMeshPoint(M, 1, 3, FPoint(P.X - 30.8, P.Y + 41.1));
    P := MeshPoint(M, 3, 1); SetMeshPoint(M, 3, 1, FPoint(P.X + 44.9, P.Y - 33.4));
    R2 := MeshWarp(R, M, rqBicubic, OX, OY);
    Ok := True;
    for J := 200 to 299 do
      for I := 150 to 349 do
        if R2[I - OX, J - OY].A <> 255 then Ok := False;
    Check(Ok, 'bent mesh interior has no cracks');
    R2.Free;
    R.Free;
    (* outer corner pulled out: bbox grows *)
    M := MakeMesh(60, 40, 2, 2);
    SetMeshPoint(M, 2, 2, FPoint(80, 50));
    R := MeshWarp(Src, M, rqBilinear, OX, OY);
    Check((R.Width = 80) and (R.Height = 50), 'outer-point mesh grows bbox');
    R.Free;
  finally
    Src.Free;
  end;
end;

procedure TestLens;
var
  Src, R: TRaster;
  CR: TIntRect;
begin
  Src := MakeImage(50, 40);
  try
    R := LensCorrect(Src, 0, 0, 1, rqBicubic);
    Check(SameRaster(R, Src, 0), 'lens k=0 identity');
    R.Free;
    R := LensCorrect(Src, 0, 0, 1.0000001, rqBilinear);
    Check(SameRaster(R, Src, 1), 'lens near-identity general path');
    R.Free;
    R := LensCorrect(Src, 0.3, 0, 1, rqBilinear);
    Check((R.Width = 50) and (R.Height = 40), 'lens keeps size');
    Check(R[0, 0].A < 128, 'k1>0 leaves corners outside the source transparent');
    Check(Abs(R[25, 20].R - Src[25, 20].R) <= 2, 'lens keeps the centre');
    R.Free;
    R := LensCorrect(Src, -0.3, 0, 1, rqBilinear);
    Check(R[0, 0].A = 255, 'k1<0 keeps corners filled');
    R.Free;
    CR := StraightenCropRect(100, 60, 0);
    Check((CR.Left = 0) and (CR.Right = 100) and (CR.Bottom = 60), 'straighten 0 crop = full');
    CR := StraightenCropRect(100, 60, 10);
    Check((RectWidth(CR) < 100) and (RectHeight(CR) < 60) and (RectWidth(CR) > 70), 'straighten 10 crop shrinks');
    R := StraightenRaster(Src, 8, True, rqBilinear);
    CR := StraightenCropRect(50, 40, 8);
    Check((R.Width = RectWidth(CR)) and (R.Height = RectHeight(CR)), 'straighten raster crop size');
    Check((R[0, 0].A = 255) and (R[R.Width - 1, R.Height - 1].A = 255), 'auto-crop leaves no transparent corners');
    R.Free;
    R := StraightenRaster(Src, 8, False, rqBilinear);
    Check((R.Width = 50) and (R.Height = 40) and (R[0, 0].A = 0), 'no crop keeps size, corners transparent');
    R.Free;
  finally
    Src.Free;
  end;
end;

procedure TestStraightenDoc;
var
  D: TImgDocument;
  CR: TIntRect;
begin
  D := TImgDocument.Create(120, 80, clWhitePx);
  try
    D.AddObject('Top');
    StraightenDocument(D, 5, True, rqBilinear);
    CR := StraightenCropRect(120, 80, 5);
    Check((D.Width = RectWidth(CR)) and (D.Height = RectHeight(CR)), 'document straighten crops canvas');
    Check((D[0].Raster.Width = D.Width) and (D[0].Raster[0, 0].A = 255), 'base object fills cropped canvas');
  finally
    D.Free;
  end;
end;

procedure TestRedEye;
var
  R: TRaster;
  X, Y, N: Integer;
  D: Single;
  SumBefore, SumAfter, SkinChange: Integer;
  Before: TRaster;
  M: TMask;
begin
  (* synthetic eye: skin, white sclera disc, red pupil *)
  R := TRaster.Create(60, 60, MakePixel(220, 170, 140));
  for Y := 0 to 59 do
    for X := 0 to 59 do
    begin
      D := Sqrt(Sqr(X - 30) + Sqr(Y - 30));
      if D < 22 then R[X, Y] := MakePixel(235, 230, 225);
      if D < 12 then R[X, Y] := MakePixel(200, 45, 40);
      if D < 3 then R[X, Y] := MakePixel(250, 250, 250); (* catch light *)
    end;
  Before := R.Clone;
  try
    SumBefore := 0;
    for Y := 20 to 40 do
      for X := 20 to 40 do
        Inc(SumBefore, Integer(R[X, Y].R) - Max(R[X, Y].G, R[X, Y].B));
    Check(RedEyeWeight(MakePixel(200, 45, 40), 60) = 1, 'red pupil detected');
    Check(RedEyeWeight(MakePixel(220, 170, 140), 60) = 0, 'skin not detected');
    N := RemoveRedEye(R, IntRect(10, 10, 50, 50), nil, 0, 0, 1, 60);
    Check(N > 200, Format('red-eye changed pixels (%d)', [N]));
    SumAfter := 0;
    for Y := 20 to 40 do
      for X := 20 to 40 do
        Inc(SumAfter, Integer(R[X, Y].R) - Max(R[X, Y].G, R[X, Y].B));
    Check(SumAfter < SumBefore div 5, Format('red reduced in the pupil (%d -> %d)', [SumBefore, SumAfter]));
    Check((R[30, 30].R = 250), 'catch light untouched');
    Check((R[26, 30].R < 80) and (Abs(R[26, 30].R - R[26, 30].G) < 20), 'pupil becomes dark neutral');
    SkinChange := 0;
    for Y := 0 to 59 do
      for X := 0 to 59 do
        if Sqrt(Sqr(X - 30) + Sqr(Y - 30)) >= 23 then
          Inc(SkinChange, Abs(R[X, Y].R - Before[X, Y].R));
    Check(SkinChange = 0, 'skin untouched');
    (* mask limits the effect *)
    R.Assign(Before);
    M := TMask.Create(60, 60);
    try
      for Y := 0 to 59 do
        for X := 0 to 29 do
          M[X, Y] := 255;
      RemoveRedEye(R, IntRect(0, 0, 60, 60), M, 0, 0, 1, 60);
      Check((R[24, 30].R < 100) and (R[36, 30].R = 200), 'mask restricts red-eye');
    finally
      M.Free;
    end;
    R.Assign(Before);
    RemoveRedEye(R, IntRect(10, 10, 50, 50), nil, 0, 0, 0.5, 60);
    Check((R[26, 30].R > 80) and (R[26, 30].R < 200), 'half strength is partial');
  finally
    Before.Free;
    R.Free;
  end;
end;

procedure TestObjects;
var
  O: TImgObject;
  Q: TWarpQuad;
begin
  O := TImgObject.Create('o', 20, 10);
  try
    O.Raster.Clear(clBlackPx);
    O.Left := 3; O.Top := 4;
    Q := RectQuad(0, 0, 40, 20);
    PerspectiveObject(O, Q, rqBilinear);
    Check((O.Left = 0) and (O.Top = 0) and (O.Raster.Width = 40), 'PerspectiveObject updates Left/Top/raster');
    SkewObject(O, 0, 0, rqBilinear);
    Check(O.Raster.Width = 40, 'SkewObject 0 keeps size');
  finally
    O.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestHomography;
  TestPerspective;
  TestMesh;
  TestLens;
  TestStraightenDoc;
  TestRedEye;
  TestObjects;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
