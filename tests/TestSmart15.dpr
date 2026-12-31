program TestSmart15;

(*
  FMXPaint - tests for the smart15 workstream:

  * ImgSmartResample: an upright 1:1 placement gives the picture back; a
    quarter turn gives the picture turned; an edge half a pixel into a
    pixel covers it half; a 2:1 reduction averages; a flat grid gives the
    picture back with exact bounds, a bent one keeps its bounds (the
    antialiasing ring adds nothing outside a straight edge).
  * ImgSmartWarp split grids ('quiltWarp'): a flat grid changes nothing,
    a moved point is drawn, the corners stay, the descriptor and the .fxp
    bytes come back, the control box and Trnf corners round-trip, a PSD
    keeps the grid.
  * Filter masks: written into a PSD and read back pixel for pixel, 8 and
    16 bits, the mask partly off the canvas.
  * Lens Blur's iris (sides, curvature, rotation) and noise kinds; Oil
    Paint keeps the size and is repeatable.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPsd, ImgLayers, ImgHiBit, ImgTransform,
  ImgWarp, ImgPsdDesc, ImgSmartObj, ImgSmartFx, ImgSmartWarp, ImgSmartResample;

var
  Passed, Failed: Integer;
  Seed: Cardinal = 1515;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function MakePhoto(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[X, Y] := MakePixel(Clamp255((X * 255) div Max(1, W - 1) + Rnd(40) - 20),
        Clamp255((Y * 255) div Max(1, H - 1) + Rnd(40) - 20),
        Clamp255(128 + Round(100 * Sin((X + Y) / 5)) + Rnd(30)), 255);
end;

function PixDiff(const A, B: TPixel): Integer;
begin
  Result := Max(Max(Abs(A.R - B.R), Abs(A.G - B.G)), Max(Abs(A.B - B.B), Abs(A.A - B.A)));
end;

function Quad(X0, Y0, X1, Y1, X2, Y2, X3, Y3: Double): TWarpQuad;
begin
  Result[0] := FPoint(X0, Y0);
  Result[1] := FPoint(X1, Y1);
  Result[2] := FPoint(X2, Y2);
  Result[3] := FPoint(X3, Y3);
end;

(* ---- ImgSmartResample ---- *)

procedure TestResample;
var
  Pic, R: TRaster;
  L, T, X, Y, MaxD, I, J, N: Integer;
  G: TSmartGridPoints;
  Sum: Double;
  Ok: Boolean;
begin
  Pic := MakePhoto(20, 14);
  try
    (* 1:1 upright *)
    R := SmartResampleQuad(Pic, Quad(5, 7, 25, 7, 25, 21, 5, 21), L, T);
    try
      MaxD := 0;
      Ok := (R <> nil) and (L = 5) and (T = 7) and (R.Width = 20) and (R.Height = 14);
      if Ok then
        for Y := 0 to 13 do
          for X := 0 to 19 do MaxD := Max(MaxD, PixDiff(R[X, Y], Pic[X, Y]));
      Check(Ok and (MaxD <= 2), Format('resample: an upright 1:1 quad gives the picture back (max %d)', [MaxD]));
    finally
      R.Free;
    end;
    (* a quarter turn clockwise: picture (x, y) lands at (13 - y, x) *)
    R := SmartResampleQuad(Pic, Quad(14, 0, 14, 20, 0, 20, 0, 0), L, T);
    try
      MaxD := 0;
      Ok := (R <> nil) and (L = 0) and (T = 0) and (R.Width = 14) and (R.Height = 20);
      if Ok then
        for Y := 0 to 13 do
          for X := 0 to 19 do MaxD := Max(MaxD, PixDiff(R[13 - Y, X], Pic[X, Y]));
      Check(Ok and (MaxD <= 3), Format('resample: a quarter turn gives the picture turned (max %d)', [MaxD]));
    finally
      R.Free;
    end;
    (* the edge half a pixel into a column: half covered *)
    SmartXformShift := 0;
    R := SmartResampleQuad(Pic, Quad(2.5, 3, 22.5, 3, 22.5, 17, 2.5, 17), L, T);
    try
      Check((R <> nil) and (L = 2) and (Abs(R[0, 5].A - 128) <= 3) and (R[1, 5].A = 255) and
        (Abs(R[R.Width - 1, 5].A - 128) <= 3),
        Format('resample: an edge half a pixel in covers the pixel half (%d)', [R[0, 5].A]));
    finally
      R.Free;
      SmartXformShift := 0.25;
    end;
    (* 2:1 reduction, upright: each pixel the mean of its 2 x 2 *)
    SmartXformShift := 0;
    R := SmartResampleQuad(Pic, Quad(0, 0, 10, 0, 10, 7, 0, 7), L, T);
    try
      MaxD := 0;
      if R <> nil then
        for Y := 1 to 5 do
          for X := 1 to 8 do
          begin
            Sum := (Pic[2 * X, 2 * Y].G + Pic[2 * X + 1, 2 * Y].G + Pic[2 * X, 2 * Y + 1].G + Pic[2 * X + 1, 2 * Y + 1].G) / 4;
            MaxD := Max(MaxD, Round(Abs(R[X, Y].G - Sum)));
          end;
      Check((R <> nil) and (R.Width = 10) and (R.Height = 7) and (MaxD <= 30),
        Format('resample: a 2:1 reduction stays near the 2 x 2 mean (max %d)', [MaxD]));
    finally
      R.Free;
      SmartXformShift := 0.25;
    end;
    (* a flat grid: the picture back, exact bounds *)
    N := 16;
    SetLength(G, (N + 1) * (N + 1));
    for J := 0 to N do
      for I := 0 to N do G[J * (N + 1) + I] := FPoint(30 + 20 * I / N, 10 + 14 * J / N);
    R := SmartResampleGrid(Pic, G, N, N, L, T);
    try
      MaxD := 0;
      Ok := (R <> nil) and (L = 30) and (T = 10) and (R.Width = 20) and (R.Height = 14);
      if Ok then
        for Y := 0 to 13 do
          for X := 0 to 19 do MaxD := Max(MaxD, PixDiff(R[X, Y], Pic[X, Y]));
      Check(Ok and (MaxD <= 2), Format('grid: a flat grid gives the picture back, same bounds (max %d)', [MaxD]));
    finally
      R.Free;
    end;
    (* bent inside, straight edges: no pixel outside the rectangle *)
    for J := 0 to N do
      for I := 0 to N do
        G[J * (N + 1) + I] := FPoint(30 + 20 * I / N + 2 * Sin(J * Pi / N) * Sin(I * 2 * Pi / N), 10 + 14 * J / N);
    R := SmartResampleGrid(Pic, G, N, N, L, T);
    try
      Check((R <> nil) and (L = 30) and (T = 10) and (R.Width = 20) and (R.Height = 14),
        Format('grid: a grid bent inside keeps its bounds (%d,%d %dx%d)', [L, T, R.Width, R.Height]));
    finally
      R.Free;
    end;
    (* a grid turned 30 degrees: antialiased edges, the middle solid *)
    for J := 0 to N do
      for I := 0 to N do
        G[J * (N + 1) + I] := FPoint(40 + (20 * I / N) * Cos(Pi / 6) - (14 * J / N) * Sin(Pi / 6),
          10 + (20 * I / N) * Sin(Pi / 6) + (14 * J / N) * Cos(Pi / 6));
    R := SmartResampleGrid(Pic, G, N, N, L, T);
    try
      Ok := R <> nil;
      N := 0;
      if Ok then
        for Y := 0 to R.Height - 1 do
          for X := 0 to R.Width - 1 do
            if (R[X, Y].A > 0) and (R[X, Y].A < 255) then Inc(N);
      Check(Ok and (N > 20) and (R[R.Width div 2, R.Height div 2].A = 255),
        Format('grid: a turned grid has partly covered edge pixels (%d)', [N]));
    finally
      R.Free;
    end;
  finally
    Pic.Free;
  end;
end;

(* ---- split grids ---- *)

function SameWarp(const A, B: TSmartWarp; Tol: Double): Boolean;
var
  I: Integer;
begin
  Result := (A.QCols = B.QCols) and (A.QRows = B.QRows) and (Length(A.QMesh) = Length(B.QMesh)) and
    (Length(A.SliceX) = Length(B.SliceX)) and (Length(A.SliceY) = Length(B.SliceY));
  if not Result then Exit;
  for I := 0 to High(A.QMesh) do
    if (Abs(A.QMesh[I].X - B.QMesh[I].X) > Tol) or (Abs(A.QMesh[I].Y - B.QMesh[I].Y) > Tol) then Exit(False);
  for I := 0 to High(A.SliceX) do
    if Abs(A.SliceX[I] - B.SliceX[I]) > Tol then Exit(False);
  for I := 0 to High(A.SliceY) do
    if Abs(A.SliceY[I] - B.SliceY[I]) > Tol then Exit(False);
end;

function Bent(PW, PH: Integer): TSmartWarp;
begin
  Result := SmartWarpNone;
  Result.Style := 'warpCustom';
  Result.BoundsR := PW;
  Result.BoundsB := PH;
  SmartWarpMakeQuilt(Result, 3, 2);
  (* one inner point of the 10 x 7 grid moved *)
  Result.QMesh[3 * 10 + 4].X := Result.QMesh[3 * 10 + 4].X + 4;
  Result.QMesh[3 * 10 + 4].Y := Result.QMesh[3 * 10 + 4].Y - 2;
end;

procedure TestQuilt;
var
  W, W2: TSmartWarp;
  Pt: TFPoint;
  Pic, R: TRaster;
  L, T, P: Integer;
  N: TPsdDescNode;
  Why: string;
  B: TBytes;
  Q, Q2, Q3: TWarpQuad;
  Ok: Boolean;
  I: Integer;
  Doc, Doc2: TImgDocument;
  O: TImgObject;
  S, S2: TSmartObject;
  Ms: TMemoryStream;
begin
  W := SmartWarpNone;
  W.Style := 'warpCustom';
  W.BoundsR := 30;
  W.BoundsB := 20;
  SmartWarpMakeQuilt(W, 3, 2);
  Check(SmartWarpIsQuilt(W) and (Length(W.QMesh) = 10 * 7) and (Length(W.SliceX) = 4) and (Length(W.SliceY) = 3),
    'quilt: a 3 x 2 grid has 10 x 7 points and 4 / 3 slices');
  Check(not SmartWarpActive(W), 'quilt: a flat grid changes nothing');
  W := Bent(30, 20);
  Check(SmartWarpActive(W), 'quilt: a moved point is drawn');
  Pt := SmartWarpEval(W, 0, 0);
  Ok := (Abs(Pt.X) < 1E-3) and (Abs(Pt.Y) < 1E-3);
  Pt := SmartWarpEval(W, 1, 1);
  Ok := Ok and (Abs(Pt.X - 30) < 1E-3) and (Abs(Pt.Y - 20) < 1E-3);
  Check(Ok, 'quilt: the corners stay');
  Pt := SmartWarpEval(W, 0.5, 0);
  Check((Abs(Pt.X - 15) < 1E-3) and (Abs(Pt.Y) < 1E-3), 'quilt: the top edge stays');
  (* descriptor round trip *)
  N := TPsdDescNode.Create('quiltWarp', 'Objc');
  try
    N.ClassId := 'quiltWarp';
    SmartWarpToDesc(W, N);
    Check((N.Find('deformNumCols') <> nil) and (N.Find('customEnvelopeWarp') <> nil),
      'quilt descriptor: deformNumCols and customEnvelopeWarp written');
    Ok := SmartWarpFromDesc(N, 30, 20, W2, Why);
    Check(Ok and SameWarp(W, W2, 1E-3), 'quilt descriptor: read back the same (' + Why + ')');
  finally
    N.Free;
  end;
  (* .fxp bytes *)
  B := SmartWarpToBytes(W);
  P := 0;
  Ok := SmartWarpFromBytes(B, P, Length(B), W2);
  Check(Ok and (P = Length(B)) and SameWarp(W, W2, 1E-4), '.fxp: the split grid comes back');
  (* the control box and the Trnf corners *)
  Q := Quad(10, 5, 50, 9, 46, 35, 12, 30);
  Ok := not SmartWarpCornersToPsd(W, 30, 20, Q, Q2);
  Check(Ok, 'quilt: points inside the bounds: Trnf is the placement itself');
  W2 := SmartWarpCopy(W);
  W2.QMesh[1].Y := -3; (* a top edge point out: the control box grows *)
  W2.QMesh[10 * 6 + 9].X := 33;
  Ok := SmartWarpCornersToPsd(W2, 30, 20, Q, Q2) and SmartWarpCornersFromPsd(W2, 30, 20, Q2, Q2, Q3);
  if Ok then
    for I := 0 to 3 do
      if (Abs(Q3[I].X - Q[I].X) > 1E-3) or (Abs(Q3[I].Y - Q[I].Y) > 1E-3) then Ok := False;
  Check(Ok, 'quilt: corners to Trnf and back');
  (* drawn: the bounds of the placement *)
  Pic := MakePhoto(30, 20);
  try
    R := SmartWarpRender(Pic, W, Quad(4, 6, 34, 6, 34, 26, 4, 26), L, T);
    try
      Check((R <> nil) and (L = 4) and (T = 6) and (R.Width = 30) and (R.Height = 20) and
        (PixDiff(R[0, 0], Pic[0, 0]) <= 24) and (PixDiff(R[29, 19], Pic[29, 19]) <= 24),
        Format('quilt: drawn in place, the corners kept (%d,%d)', [L, T]));
    finally
      R.Free;
    end;
  finally
    Pic.Free;
  end;
  (* through a PSD *)
  Doc := TImgDocument.Create(64, 48, MakePixel(240, 240, 250));
  Doc2 := nil;
  Ms := TMemoryStream.Create;
  try
    O := TImgObject.Create('Picture', 0, 0);
    Pic := MakePhoto(30, 20);
    O.Raster.Assign(Pic);
    Pic.Free;
    O.Left := 8;
    O.Top := 6;
    Doc.AddObject(O);
    Doc.ActiveIndex := Doc.Count - 1;
    S := SmartConvertToSmart(Doc, Doc.ActiveIndex);
    S.Warp := Bent(30, 20);
    Check(S.Render, 'quilt smart object: renders');
    SavePsdToStream(Doc, Ms);
    Ms.Position := 0;
    Doc2 := LoadPsdFromStream(Ms);
    S2 := nil;
    for I := 0 to Doc2.Count - 1 do
      if Doc2[I] is TSmartObject then S2 := TSmartObject(Doc2[I]);
    Check((S2 <> nil) and SmartWarpIsQuilt(S2.Warp) and SameWarp(S.Warp, S2.Warp, 1E-2),
      'PSD: the split grid is written and read back');
    Ok := S2 <> nil;
    if Ok then
      for I := 0 to 3 do
        if (Abs(S2.Corners[I].X - S.Corners[I].X) > 1E-2) or (Abs(S2.Corners[I].Y - S.Corners[I].Y) > 1E-2) then Ok := False;
    Check(Ok, 'PSD: the placement comes back through the control box');
  finally
    Ms.Free;
    Doc.Free;
    Doc2.Free;
  end;
end;

(* ---- filter masks through a PSD ---- *)

procedure TestFilterMask(Deep: Boolean);
var
  Doc, Doc2: TImgDocument;
  O: TImgObject;
  Pic: TRaster;
  S, S2: TSmartObject;
  F: TSmartFilter;
  Ms: TMemoryStream;
  X, Y, I, V: Integer;
  Ok: Boolean;
  Tag: string;
begin
  if Deep then Tag := '16 bits' else Tag := '8 bits';
  Doc := TImgDocument.Create(64, 48, MakePixel(240, 240, 250));
  Doc2 := nil;
  Ms := TMemoryStream.Create;
  try
    O := TImgObject.Create('Picture', 0, 0);
    Pic := MakePhoto(30, 20);
    O.Raster.Assign(Pic);
    Pic.Free;
    O.Left := -5;
    O.Top := 4;
    Doc.AddObject(O);
    Doc.ActiveIndex := Doc.Count - 1;
    S := SmartConvertToSmart(Doc, Doc.ActiveIndex);
    if Deep then
    begin
      Doc.BitDepth := 16;
      Doc.SyncHi;
    end;
    SmartFilterNew('Invert', F);
    SetLength(S.Filters, 1);
    S.Filters[0] := F;
    S.FilterMask := TLayerMask.CreateMask(26, 17, 0);
    S.FilterMask.Left := -7;
    S.FilterMask.Top := 5;
    for Y := 0 to 16 do
      for X := 0 to 25 do
      begin
        V := Rnd(256);
        S.FilterMask.Raster[X, Y] := MakePixel(V, V, V, 255);
      end;
    S.FilterMaskEnabled := True;
    S.Render;
    if Deep then Doc.SyncHi;
    SavePsdToStream(Doc, Ms);
    Ms.Position := 0;
    Doc2 := LoadPsdFromStream(Ms);
    S2 := nil;
    for I := 0 to Doc2.Count - 1 do
      if Doc2[I] is TSmartObject then S2 := TSmartObject(Doc2[I]);
    Ok := (S2 <> nil) and (S2.FilterMask <> nil) and S2.FilterMaskEnabled and
      (S2.FilterMask.Left = -7) and (S2.FilterMask.Top = 5) and (S2.FilterMask.Raster.Width = 26) and
      (S2.FilterMask.Raster.Height = 17) and (S2.FilterMask.DefaultColor = 0);
    if Ok then
      for Y := 0 to 16 do
        for X := 0 to 25 do
          if S2.FilterMask.Raster[X, Y].R <> S.FilterMask.Raster[X, Y].R then Ok := False;
    Check(Ok, 'filter mask (' + Tag + ', off the canvas, black outside): written and read back pixel for pixel');
  finally
    Ms.Free;
    Doc.Free;
    Doc2.Free;
  end;
end;

(* ---- Lens Blur and Oil Paint ---- *)

function LitCount(R: TRaster): Integer;
var
  X, Y: Integer;
begin
  Result := 0;
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
      if R[X, Y].R > 0 then Inc(Result);
end;

function Impulse: TRaster;
begin
  Result := TRaster.Create(41, 41);
  Result.Clear(MakePixel(0, 0, 0, 255));
  Result[20, 20] := MakePixel(255, 255, 255, 255);
end;

procedure TestFilters;
var
  R, R2: TRaster;
  NDisc, NHex, NTri, X, Y, Diff: Integer;
  Mono, Same: Boolean;
begin
  (* the impulse response is the iris: a disc (curvature 100) as before *)
  R := Impulse; R2 := Impulse;
  try
    PsLensBlurEx(R, 10, 100, 128, 0, 6, 100, 0, False, True);
    PsLensBlur(R2, 10, 100, 128, 0);
    NDisc := LitCount(R);
    Same := True;
    for Y := 0 to 40 do
      for X := 0 to 40 do
        if PixDiff(R[X, Y], R2[X, Y]) > 0 then Same := False;
    Check(Same, 'lens blur: curvature 100 is the disc of PsLensBlur');
  finally
    R.Free; R2.Free;
  end;
  R := Impulse;
  try
    PsLensBlurEx(R, 10, 100, 128, 0, 6, 0, 0, False, True);
    NHex := LitCount(R);
  finally
    R.Free;
  end;
  R := Impulse;
  try
    PsLensBlurEx(R, 10, 100, 128, 0, 3, 0, 0, False, True);
    NTri := LitCount(R);
  finally
    R.Free;
  end;
  Check((NTri < NHex) and (NHex < NDisc) and (NTri > 0),
    Format('lens blur: triangle < hexagon < disc (%d / %d / %d)', [NTri, NHex, NDisc]));
  R := Impulse; R2 := Impulse;
  try
    PsLensBlurEx(R, 10, 100, 128, 0, 5, 0, 0, False, True);
    PsLensBlurEx(R2, 10, 100, 128, 0, 5, 0, 36, False, True);
    Diff := 0;
    for Y := 0 to 40 do
      for X := 0 to 40 do
        if (R[X, Y].R > 0) <> (R2[20 - (X - 20), 20 - (Y - 20)].R > 0) then Inc(Diff);
    Check(Diff <= 6, Format('lens blur: a pentagon turned 36 degrees is the pentagon upside down (%d)', [Diff]));
  finally
    R.Free; R2.Free;
  end;
  (* noise: monochromatic keeps grey grey *)
  R := TRaster.Create(16, 16);
  R2 := TRaster.Create(16, 16);
  try
    R.Clear(MakePixel(128, 128, 128, 255));
    R2.Clear(MakePixel(128, 128, 128, 255));
    PsLensBlurEx(R, 0, 0, 255, 40, 6, 0, 0, True, True);
    PsLensBlurEx(R2, 0, 0, 255, 40, 6, 0, 0, False, False);
    Mono := True;
    Same := True;
    for Y := 0 to 15 do
      for X := 0 to 15 do
      begin
        if (R[X, Y].R <> R[X, Y].G) or (R[X, Y].G <> R[X, Y].B) then Mono := False;
        if (R2[X, Y].R <> R2[X, Y].G) or (R2[X, Y].G <> R2[X, Y].B) then Same := False;
      end;
    Check(Mono and not Same, 'lens blur: monochromatic noise stays grey, colour noise does not');
  finally
    R.Free; R2.Free;
  end;
  (* Oil Paint: the size, the alpha, repeatable *)
  R := MakePhoto(40, 30);
  R2 := R.Clone;
  try
    PsOilPaint(R, 4, 5, 1, 3, True, -60, 1);
    PsOilPaint(R2, 4, 5, 1, 3, True, -60, 1);
    Same := (R.Width = 40) and (R.Height = 30);
    for Y := 0 to 29 do
      for X := 0 to 39 do
        if (PixDiff(R[X, Y], R2[X, Y]) <> 0) or (R[X, Y].A <> 255) then Same := False;
    Check(Same, 'oil paint: same size, opaque, the same twice');
  finally
    R.Free; R2.Free;
  end;
end;

begin
  TestResample;
  TestQuilt;
  TestFilterMask(False);
  TestFilterMask(True);
  TestFilters;
  WriteLn(Format('TestSmart15: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
