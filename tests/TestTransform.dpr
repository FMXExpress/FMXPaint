program TestTransform;

(*
  FMXPaint - engine tests for ImgTransform and the Spatial filter-parameter flags.
  Console program; prints PASS/FAIL lines and exits with code 1 on failure.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgTransform;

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

function MsNow: Double;
begin
  Result := Now * 86400000.0;
end;

(* deterministic, fully opaque structured image with some alpha regions *)
function MakeImage(W, H: Integer; WithAlpha: Boolean): TRaster;
var
  X, Y: Integer;
  P: TPixel;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      P.R := Clamp255(20 + X * 200 div Max(1, W));
      P.G := Clamp255(30 + Y * 190 div Max(1, H));
      P.B := Clamp255(((X div 7) xor (Y div 5)) and 1 * 150 + 50);
      P.A := 255;
      if Sqr(X - W div 3) + Sqr(Y - H div 2) < Sqr(Min(W, H) div 5) then
      begin
        P.R := 230; P.G := 40; P.B := 40;
      end;
      if WithAlpha then
      begin
        if (X > W * 3 div 4) and (Y < H div 4) then P := MakePixel(0, 0, 0, 0)
        else if (Y > H * 3 div 4) and (X > W div 2) then P.A := 128;
      end;
      Result[X, Y] := P;
    end;
end;

function SameRaster(A, B: TRaster): Boolean;
var
  I: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for I := 0 to A.Width * A.Height - 1 do
    if (A.Data[I].R <> B.Data[I].R) or (A.Data[I].G <> B.Data[I].G) or
       (A.Data[I].B <> B.Data[I].B) or (A.Data[I].A <> B.Data[I].A) then Exit(False);
end;

(* mean and max abs channel difference over the rectangle inset by Border.
   Colours are compared premultiplied, so the (meaningless) colour of nearly
   transparent pixels does not count *)
procedure RasterDiff(A, B: TRaster; Border: Integer; out MeanD: Double; out MaxD: Integer);
var
  X, Y, N, D: Integer;
  PA, PB: TPixel;
  Sum: Double;
begin
  Sum := 0; N := 0; MaxD := 0;
  for Y := Border to Min(A.Height, B.Height) - 1 - Border do
    for X := Border to Min(A.Width, B.Width) - 1 - Border do
    begin
      PA := A[X, Y]; PB := B[X, Y];
      D := Abs(Integer(PA.R) * PA.A - Integer(PB.R) * PB.A) div 255; Sum := Sum + D; if D > MaxD then MaxD := D;
      D := Abs(Integer(PA.G) * PA.A - Integer(PB.G) * PB.A) div 255; Sum := Sum + D; if D > MaxD then MaxD := D;
      D := Abs(Integer(PA.B) * PA.A - Integer(PB.B) * PB.A) div 255; Sum := Sum + D; if D > MaxD then MaxD := D;
      D := Abs(PA.A - PB.A); Sum := Sum + D; if D > MaxD then MaxD := D;
      Inc(N, 4);
    end;
  if N > 0 then MeanD := Sum / N else MeanD := 0;
end;

function Near(A, B, Tol: Single): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

(* ---------------------------------------------------------------------- *)

procedure TestIdentity;
var
  Src, R: TRaster;
  Q: TResampleQuality;
  NL, NT: Integer;
  T: TObjTransform;
begin
  WriteLn('--- identity');
  Src := MakeImage(37, 23, True);
  try
    for Q := Low(TResampleQuality) to High(TResampleQuality) do
    begin
      T := IdentityTransform(5.5, -3.25);
      R := TransformRaster(Src, 10, 20, T, Q, NL, NT);
      try
        Check(SameRaster(R, Src) and (NL = 10) and (NT = 20),
          Format('identity exact, quality %d', [Ord(Q)]));
      finally
        R.Free;
      end;
    end;
  finally
    Src.Free;
  end;
end;

procedure TestQuarterTurns;
var
  Src, Ref, R: TRaster;
  T: TObjTransform;
  NL, NT: Integer;
  P: array[0..3] of TFPoint;
  Q: TResampleQuality;
begin
  WriteLn('--- quarter turns and flips');
  Src := MakeImage(40, 26, True);
  try
    for Q := Low(TResampleQuality) to High(TResampleQuality) do
    begin
      (* 90 CW around the object centre (40x26 at 0,0: centre 20,13) *)
      T := IdentityTransform(20, 13);
      T.Angle := 90;
      R := TransformRaster(Src, 0, 0, T, Q, NL, NT);
      Ref := Src.Clone;
      try
        Ref.Rotate90CW;
        Check(SameRaster(R, Ref), Format('90 deg matches Rotate90CW (q%d)', [Ord(Q)]));
        Check((NL = 7) and (NT = -7), Format('90 deg position (%d,%d)', [NL, NT]));
      finally
        R.Free; Ref.Free;
      end;
      T.Angle := -90;
      R := TransformRaster(Src, 0, 0, T, Q, NL, NT);
      Ref := Src.Clone;
      try
        Ref.Rotate90CCW;
        Check(SameRaster(R, Ref), Format('-90 deg matches Rotate90CCW (q%d)', [Ord(Q)]));
      finally
        R.Free; Ref.Free;
      end;
      T.Angle := 180;
      R := TransformRaster(Src, 3, 4, T, Q, NL, NT);
      Ref := Src.Clone;
      try
        Ref.Rotate180;
        TransformedCorners(T, 3, 4, 43, 30, P);
        Check(SameRaster(R, Ref), Format('180 deg matches Rotate180 (q%d)', [Ord(Q)]));
        Check((NL = Round(Min(P[0].X, P[2].X))) and (NT = Round(Min(P[0].Y, P[2].Y))),
          '180 deg position matches corners');
      finally
        R.Free; Ref.Free;
      end;
    end;

    (* flips via negative scale *)
    T := IdentityTransform(20, 13);
    T.ScaleX := -1;
    R := TransformRaster(Src, 0, 0, T, rqBicubic, NL, NT);
    Ref := Src.Clone;
    try
      Ref.FlipHorizontal;
      Check(SameRaster(R, Ref) and (NL = 0) and (NT = 0), 'ScaleX = -1 is a horizontal flip in place');
    finally
      R.Free; Ref.Free;
    end;
    T := IdentityTransform(0, 0);
    T.ScaleY := -1;
    R := TransformRaster(Src, 0, 0, T, rqBilinear, NL, NT);
    Ref := Src.Clone;
    try
      Ref.FlipVertical;
      Check(SameRaster(R, Ref) and (NL = 0) and (NT = -26), 'ScaleY = -1 about y=0 flips to top -26');
    finally
      R.Free; Ref.Free;
    end;
    (* flip with scale 2: mirror of the 2x upscale *)
    T := IdentityTransform(0, 0);
    T.ScaleX := -2; T.ScaleY := 2;
    R := TransformRaster(Src, 0, 0, T, rqBilinear, NL, NT);
    try
      Ref := TransformRaster(Src, 0, 0, IdentityTransform(0, 0), rqBilinear, NL, NT);
      Ref.Free;
      T.ScaleX := 2;
      Ref := TransformRaster(Src, 0, 0, T, rqBilinear, NL, NT);
      Ref.FlipHorizontal;
      Check(SameRaster(R, Ref) and (R.Width = 80) and (R.Height = 52),
        'ScaleX = -2 is the mirror image of ScaleX = 2');
      Ref.Free;
    finally
      R.Free;
    end;
  finally
    Src.Free;
  end;
end;

procedure TestScaleRoundTrip;
var
  Src, Up, Down: TRaster;
  T: TObjTransform;
  NL, NT, MaxD: Integer;
  MeanD: Double;
  Q: TResampleQuality;
begin
  WriteLn('--- scale round trip');
  Src := MakeImage(60, 44, False);
  try
    for Q := rqBilinear to rqBicubic do
    begin
      T := IdentityTransform(0, 0);
      T.ScaleX := 2; T.ScaleY := 2;
      Up := TransformRaster(Src, 0, 0, T, Q, NL, NT);
      try
        Check((Up.Width = 120) and (Up.Height = 88) and (NL = 0) and (NT = 0),
          Format('2x size %dx%d at (%d,%d)', [Up.Width, Up.Height, NL, NT]));
        T.ScaleX := 0.5; T.ScaleY := 0.5;
        Down := TransformRaster(Up, 0, 0, T, Q, NL, NT);
        try
          Check((Down.Width = 60) and (Down.Height = 44), '0.5x back to original size');
          RasterDiff(Src, Down, 0, MeanD, MaxD);
          WriteLn(Format('      q%d mean diff %.2f, max %d', [Ord(Q), MeanD, MaxD]));
          Check(MeanD < 4, Format('2x then 0.5x roughly original (q%d mean %.2f)', [Ord(Q), MeanD]));
          Check(Down[0, 0].A = 255, 'edge pixel stays opaque after round trip');
        finally
          Down.Free;
        end;
      finally
        Up.Free;
      end;
    end;
  finally
    Src.Free;
  end;
end;

procedure TestBoundingBox45;
var
  Src, R: TRaster;
  T: TObjTransform;
  NL, NT, I, X, Y: Integer;
  P: array[0..3] of TFPoint;
  MinX, MinY, MaxX, MaxY, Expect: Single;
  CornerClear, CentreOpaque: Boolean;
begin
  WriteLn('--- 45 degree bounding box');
  Src := TRaster.Create(100, 100, clWhitePx);
  try
    T := IdentityTransform(50 + 10, 50 + 20);
    T.Angle := 45;
    R := TransformRaster(Src, 10, 20, T, rqBilinear, NL, NT);
    try
      Expect := 100 * Sqrt(2);
      Check((R.Width = Ceil(60 + Expect / 2 - 2E-3) - Floor(60 - Expect / 2 + 2E-3)) and
        (Abs(R.Width - Expect) < 2) and (Abs(R.Height - Expect) < 2),
        Format('45 deg bbox %dx%d (ideal %.1f)', [R.Width, R.Height, Expect]));
      TransformedCorners(T, 10, 20, 110, 120, P);
      MinX := P[0].X; MaxX := P[0].X; MinY := P[0].Y; MaxY := P[0].Y;
      for I := 1 to 3 do
      begin
        MinX := Min(MinX, P[I].X); MaxX := Max(MaxX, P[I].X);
        MinY := Min(MinY, P[I].Y); MaxY := Max(MaxY, P[I].Y);
      end;
      Check((NL = Floor(MinX)) and (NT = Floor(MinY)) and
        (NL + R.Width = Ceil(MaxX)) and (NT + R.Height = Ceil(MaxY)),
        Format('NewLeft/Top (%d,%d) agree with TransformedCorners (%.2f,%.2f)', [NL, NT, MinX, MinY]));
      (* the top-left corner of the box is outside the rotated square *)
      CornerClear := (R[0, 0].A = 0) and (R[R.Width - 1, 0].A = 0) and
        (R[0, R.Height - 1].A = 0) and (R[R.Width - 1, R.Height - 1].A = 0);
      Check(CornerClear, 'bbox corners are transparent');
      CentreOpaque := True;
      for Y := R.Height div 2 - 20 to R.Height div 2 + 20 do
        for X := R.Width div 2 - 20 to R.Width div 2 + 20 do
          if (R[X, Y].A <> 255) or (R[X, Y].R <> 255) then CentreOpaque := False;
      Check(CentreOpaque, 'centre stays solid white');
      (* clockwise: TR corner of the source (110,20) goes to the right of centre *)
      Check(P[1].X > 60 + 60, Format('positive angle is clockwise (TR -> %.1f,%.1f)', [P[1].X, P[1].Y]));
      (* antialiased edge: some partial alpha exists along the diagonal *)
      I := 0;
      for X := 0 to R.Width - 1 do
        if (R[X, R.Height div 4].A > 0) and (R[X, R.Height div 4].A < 255) then Inc(I);
      Check((I >= 2) and (I <= 6), Format('edge is antialiased (%d partial px on a row)', [I]));
    finally
      R.Free;
    end;
  finally
    Src.Free;
  end;
end;

procedure TestPointsAgree;
var
  Src, R: TRaster;
  T: TObjTransform;
  NL, NT, I, K: Integer;
  P: array[0..3] of TFPoint;
  Pt: TFPoint;
  MinX, MinY, MaxX, MaxY: Single;
  Ok: Boolean;
const
  Angles: array[0..4] of Single = (10, 33, 120, -71, 200);
begin
  WriteLn('--- TransformPoint / corners vs TransformRaster');
  Src := MakeImage(50, 30, True);
  try
    Ok := True;
    for K := 0 to High(Angles) do
    begin
      T := IdentityTransform(17.3, 41.9);
      T.Angle := Angles[K];
      T.ScaleX := 1.3; T.ScaleY := -0.8;
      R := TransformRaster(Src, 7, 11, T, rqBicubic, NL, NT);
      try
        TransformedCorners(T, 7, 11, 57, 41, P);
        MinX := P[0].X; MaxX := P[0].X; MinY := P[0].Y; MaxY := P[0].Y;
        for I := 1 to 3 do
        begin
          MinX := Min(MinX, P[I].X); MaxX := Max(MaxX, P[I].X);
          MinY := Min(MinY, P[I].Y); MaxY := Max(MaxY, P[I].Y);
        end;
        (* same 2E-3 px tolerance as the engine uses against float noise *)
        if (NL <> Floor(MinX + 2E-3)) or (NT <> Floor(MinY + 2E-3)) or
           (NL + R.Width <> Ceil(MaxX - 2E-3)) or (NT + R.Height <> Ceil(MaxY - 2E-3)) then
        begin
          Ok := False;
          WriteLn(Format('  angle %.0f: raster (%d,%d,%d,%d) corners (%.2f,%.2f,%.2f,%.2f)',
            [Angles[K], NL, NT, NL + R.Width, NT + R.Height, MinX, MinY, MaxX, MaxY]));
        end;
        Pt := TransformPoint(T, 7, 11);
        if not (Near(Pt.X, P[0].X, 1E-3) and Near(Pt.Y, P[0].Y, 1E-3)) then Ok := False;
        Pt := TransformPoint(T, 57, 41);
        if not (Near(Pt.X, P[2].X, 1E-3) and Near(Pt.Y, P[2].Y, 1E-3)) then Ok := False;
      finally
        R.Free;
      end;
    end;
    Check(Ok, 'bounding box of TransformedCorners = TransformRaster output rect (5 transforms)');
    Pt := TransformPoint(T, T.PivotX, T.PivotY);
    Check(Near(Pt.X, T.PivotX, 1E-4) and Near(Pt.Y, T.PivotY, 1E-4), 'pivot is a fixed point');
    T := IdentityTransform(0, 0);
    T.Angle := 90;
    Pt := TransformPoint(T, 10, 0);
    Check(Near(Pt.X, 0, 1E-4) and Near(Pt.Y, 10, 1E-4), '90 deg maps +x to +y (clockwise, y down)');
    T := IdentityTransform(100, 100);
    T.ScaleX := 2; T.ScaleY := 3;
    TransformedCorners(T, 90, 90, 110, 120, P);
    Check(Near(P[0].X, 80, 1E-4) and Near(P[0].Y, 70, 1E-4) and Near(P[1].X, 120, 1E-4) and
      Near(P[2].Y, 160, 1E-4) and Near(P[3].X, 80, 1E-4), 'corners order TL,TR,BR,BL with scale');
  finally
    Src.Free;
  end;
end;

procedure TestNoFringe;
var
  Src, R: TRaster;
  T: TObjTransform;
  NL, NT, X, Y, Bad, Partial: Integer;
  Q: TPixel;
  Qual: TResampleQuality;
begin
  WriteLn('--- premultiplied edges');
  (* opaque white square inside a transparent BLACK surround *)
  Src := TRaster.Create(40, 40);
  try
    for Y := 10 to 29 do
      for X := 10 to 29 do
        Src[X, Y] := clWhitePx;
    for Qual := rqBilinear to rqBicubic do
    begin
      T := IdentityTransform(20, 20);
      T.Angle := 17; T.ScaleX := 2.7; T.ScaleY := 2.7;
      R := TransformRaster(Src, 0, 0, T, Qual, NL, NT);
      try
        Bad := 0; Partial := 0;
        for Y := 0 to R.Height - 1 do
          for X := 0 to R.Width - 1 do
          begin
            Q := R[X, Y];
            if (Q.A > 0) and (Q.A < 255) then Inc(Partial);
            if (Q.A > 0) and ((Q.R < 250) or (Q.G < 250) or (Q.B < 250)) then Inc(Bad);
          end;
        Check((Bad = 0) and (Partial > 50),
          Format('no dark fringe on alpha edge (q%d: %d dark of %d partial)', [Ord(Qual), Bad, Partial]));
      finally
        R.Free;
      end;
    end;
    (* reduction also stays clean *)
    T := IdentityTransform(0, 0);
    T.Angle := 30; T.ScaleX := 0.3; T.ScaleY := 0.3;
    R := TransformRaster(Src, 0, 0, T, rqBicubic, NL, NT);
    try
      Bad := 0;
      for Y := 0 to R.Height - 1 do
        for X := 0 to R.Width - 1 do
        begin
          Q := R[X, Y];
          if (Q.A > 0) and ((Q.R < 250) or (Q.G < 250) or (Q.B < 250)) then Inc(Bad);
        end;
      Check(Bad = 0, Format('no dark fringe at 0.3x bicubic (%d)', [Bad]));
    finally
      R.Free;
    end;
  finally
    Src.Free;
  end;
end;

procedure TestObjectHelpers;
var
  Obj, Ref: TImgObject;
  MaxD: Integer;
  MeanD: Double;
  C: TPixel;
begin
  WriteLn('--- ResizeObject / RotateObject / TransformObject');
  Obj := TImgObject.Create('o', 0, 0);
  try
    Obj.Raster.Free;
    Obj.Raster := MakeImage(80, 50, False);
    Obj.Left := 13; Obj.Top := -7;
    ResizeObject(Obj, 160, 75, rqBicubic);
    Check((Obj.Raster.Width = 160) and (Obj.Raster.Height = 75) and (Obj.Left = 13) and (Obj.Top = -7),
      Format('ResizeObject -> %dx%d at (%d,%d)', [Obj.Raster.Width, Obj.Raster.Height, Obj.Left, Obj.Top]));
    C := Obj.Raster[2, 2];
    Check(C.A = 255, 'resized object corner stays opaque');
    ResizeObject(Obj, 37, 23, rqBilinear);
    Check((Obj.Raster.Width = 37) and (Obj.Raster.Height = 23) and (Obj.Left = 13) and (Obj.Top = -7),
      Format('ResizeObject odd ratio -> %dx%d', [Obj.Raster.Width, Obj.Raster.Height]));
    ResizeObject(Obj, 1000, 3, rqNearest);
    Check((Obj.Raster.Width = 1000) and (Obj.Raster.Height = 3), 'ResizeObject 1000x3 nearest');
  finally
    Obj.Free;
  end;

  Obj := TImgObject.Create('o', 0, 0);
  Ref := TImgObject.Create('r', 0, 0);
  try
    Obj.Raster.Free;
    Obj.Raster := MakeImage(60, 40, False);
    Obj.Left := 100; Obj.Top := 200;
    Ref.Raster.Assign(Obj.Raster);
    RotateObject(Obj, 90, rqBicubic);
    Ref.Raster.Rotate90CW;
    Check(SameRaster(Obj.Raster, Ref.Raster) and (Obj.Left = 110) and (Obj.Top = 190),
      Format('RotateObject 90 around centre = Rotate90CW at (%d,%d)', [Obj.Left, Obj.Top]));
    RotateObject(Obj, -90, rqBicubic);
    Ref.Raster.Rotate90CCW;
    Check(SameRaster(Obj.Raster, Ref.Raster) and (Obj.Left = 100) and (Obj.Top = 200),
      'RotateObject -90 restores original position');
    RotateObject(Obj, 30, rqBicubic);
    Check((Obj.Raster.Width >= 70) and (Obj.Raster.Width <= 74) and (Obj.Raster.Height >= 64) and
      (Obj.Raster.Height <= 66), Format('RotateObject 30 size %dx%d', [Obj.Raster.Width, Obj.Raster.Height]));
    Check(Abs((Obj.Left + Obj.Raster.Width / 2) - 130) <= 1 + 1E-6, 'RotateObject keeps the centre (x)');
    Check(Abs((Obj.Top + Obj.Raster.Height / 2) - 220) <= 1 + 1E-6, 'RotateObject keeps the centre (y)');
    RotateObject(Obj, -30, rqBicubic);
    (* back to a box around the original; compare the middle region *)
    Ref.Raster.Assign(Obj.Raster);
    Obj.Raster.Crop(IntRect(Obj.Raster.Width div 2 - 15, Obj.Raster.Height div 2 - 10,
      Obj.Raster.Width div 2 + 15, Obj.Raster.Height div 2 + 10));
    Ref.Raster.Free;
    Ref.Raster := MakeImage(60, 40, False);
    Ref.Raster.Crop(IntRect(15, 10, 45, 30));
    RasterDiff(Obj.Raster, Ref.Raster, 0, MeanD, MaxD);
    Check(MeanD < 12, Format('rotate 30 then -30 roughly original (mean %.2f)', [MeanD]));
  finally
    Obj.Free;
    Ref.Free;
  end;
end;

procedure TestSpeed;
var
  Src, R: TRaster;
  T: TObjTransform;
  NL, NT: Integer;
  T0: Double;
begin
  WriteLn('--- speed');
  Src := MakeImage(1000, 1000, True);
  try
    T := IdentityTransform(500, 500);
    T.Angle := 30;
    T0 := MsNow;
    R := TransformRaster(Src, 0, 0, T, rqBicubic, NL, NT);
    T0 := MsNow - T0;
    R.Free;
    WriteLn(Format('TIME  1000x1000 rotate 30 bicubic: %.0f ms', [T0]));
    Check(T0 < 1000, 'bicubic rotate of 1000x1000 under 1 s');
    T0 := MsNow;
    R := TransformRaster(Src, 0, 0, T, rqBilinear, NL, NT);
    T0 := MsNow - T0;
    R.Free;
    WriteLn(Format('TIME  1000x1000 rotate 30 bilinear: %.0f ms', [T0]));
    T.ScaleX := 0.2; T.ScaleY := 0.2;
    T0 := MsNow;
    R := TransformRaster(Src, 0, 0, T, rqBicubic, NL, NT);
    T0 := MsNow - T0;
    WriteLn(Format('TIME  1000x1000 rotate 30 + 0.2x bicubic: %.0f ms (%dx%d)', [T0, R.Width, R.Height]));
    R.Free;
  finally
    Src.Free;
  end;
end;

procedure TestSpatialFlags;
var
  I, J, NSp: Integer;
  Info: TFilterInfo;
  P, S: TFilterParamArray;
  Ok, OkMin: Boolean;

  function Flag(const FName, PName: string): Integer;
  var
    F, K: Integer;
    Inf: TFilterInfo;
  begin
    Result := -1;
    F := FindFilter(FName);
    if F < 0 then Exit;
    Inf := FilterInfo(F);
    for K := 0 to Inf.ParamCount - 1 do
      if Inf.Params[K].Name = PName then Result := Ord(Inf.Params[K].Spatial);
  end;

begin
  WriteLn('--- Spatial flags');
  Check(FilterCount = 56, Format('56 filters (%d)', [FilterCount])); (* adjmore: + Shadows/Highlights *)
  NSp := 0;
  for I := 0 to FilterCount - 1 do
  begin
    Info := FilterInfo(I);
    for J := 0 to Info.ParamCount - 1 do
      if Info.Params[J].Spatial then Inc(NSp);
  end;
  WriteLn(Format('      %d spatial params', [NSp]));
  Check(NSp = 25, Format('25 spatial params in total (%d)', [NSp])); (* adjmore: + its radius *)
  Check(Flag('Gaussian Blur', 'Radius') = 1, 'Gaussian Radius spatial');
  Check(Flag('Box Blur', 'Radius') = 1, 'Box Blur Radius spatial');
  Check((Flag('Motion Blur', 'Angle') = 0) and (Flag('Motion Blur', 'Distance') = 1), 'Motion Blur angle/distance');
  Check((Flag('Zoom Blur', 'Amount') = 0) and (Flag('Zoom Blur', 'Center X %') = 0), 'Zoom Blur not spatial');
  Check((Flag('Unsharp Mask', 'Radius') = 1) and (Flag('Unsharp Mask', 'Amount') = 0) and
    (Flag('Unsharp Mask', 'Threshold') = 0), 'Unsharp radius only');
  Check((Flag('Mosaic', 'Cell Size') = 1) and (Flag('Crystallize', 'Cell Size') = 1) and
    (Flag('Halftone', 'Cell Size') = 1) and (Flag('Halftone', 'Angle') = 0), 'cell sizes spatial');
  Check((Flag('Bevel', 'Width') = 1) and (Flag('Bevel', 'Depth') = 0) and
    (Flag('Button Bevel', 'Width') = 1), 'bevel width spatial');
  Check((Flag('Drop Shadow', 'Offset X') = 1) and (Flag('Drop Shadow', 'Offset Y') = 1) and
    (Flag('Drop Shadow', 'Blur') = 1), 'drop shadow offsets and blur spatial');
  Check((Flag('Ripple', 'Amplitude') = 1) and (Flag('Ripple', 'Wavelength') = 1), 'ripple lengths spatial');
  Check((Flag('Swirl', 'Angle') = 0) and (Flag('Swirl', 'Radius %') = 0) and
    (Flag('Offset', 'Offset X %') = 0) and (Flag('Vignette', 'Size') = 0), 'percent params not spatial');
  Check((Flag('Brightness/Contrast', 'Brightness') = 0) and (Flag('Threshold', 'Level') = 0) and
    (Flag('Emboss', 'Angle') = 0), 'adjustments not spatial');

  (* ScaleSpatialParams *)
  Ok := True; OkMin := True;
  for I := 0 to FilterCount - 1 do
  begin
    Info := FilterInfo(I);
    P := FilterDefaults(I);
    S := ScaleSpatialParams(I, P, 0.5);
    if Length(S) <> Length(P) then Ok := False;
    for J := 0 to Info.ParamCount - 1 do
    begin
      if Info.Params[J].Spatial then
      begin
        if not Near(S[J], Max(Info.Params[J].MinValue, P[J] * 0.5), 1E-5) then Ok := False;
      end
      else if S[J] <> P[J] then Ok := False;
    end;
    S := ScaleSpatialParams(I, P, 0.001);
    for J := 0 to Info.ParamCount - 1 do
      if Info.Params[J].Spatial then
      begin
        if S[J] < Info.Params[J].MinValue then OkMin := False;
        if (Info.Params[J].MinValue > 0) and (S[J] <= 0) then OkMin := False;
      end;
  end;
  Check(Ok, 'ScaleSpatialParams scales only spatial params, same length');
  Check(OkMin, 'ScaleSpatialParams keeps MinValue (and > 0 when MinValue > 0)');
  I := FindFilter('Drop Shadow');
  S := ScaleSpatialParams(I, [-40, 20, 10], 0.25);
  Check(Near(S[0], -10, 1E-5) and Near(S[1], 5, 1E-5) and Near(S[2], 2.5, 1E-5), 'negative offsets scale too');
  S := ScaleSpatialParams(I, [8], 0.5);
  Check((Length(S) = 1) and Near(S[0], 4, 1E-5), 'short P array handled');
  S := ScaleSpatialParams(-1, [8, 9], 0.5);
  Check((Length(S) = 2) and (S[0] = 8) and (S[1] = 9), 'bad index returns a plain copy');
  I := FindFilter('Gaussian Blur');
  S := ScaleSpatialParams(I, [0.6], 0.1);
  Check(Near(S[0], 0.5, 1E-6), 'gaussian radius clamps to MinValue 0.5');
end;

procedure HalfSizeEquivalence(const FName: string; const Prm: array of Single; MeanTol: Double; MaxTol: Integer);
var
  Full, Half, Ref: TRaster;
  F, MaxD, MaxRaw: Integer;
  MeanD, MeanRaw: Double;
  S: TFilterParamArray;
begin
  F := FindFilter(FName);
  Full := MakeImage(400, 300, True);
  Half := Full.Clone;
  try
    Half.Resample(200, 150);
    ApplyFilter(F, Full, nil, 0, 0, Prm, clBlackPx);
    Full.Resample(200, 150);
    Ref := Half.Clone;
    try
      S := ScaleSpatialParams(F, Prm, 0.5);
      ApplyFilter(F, Half, nil, 0, 0, S, clBlackPx);
      RasterDiff(Full, Half, 2, MeanD, MaxD);
      (* the unscaled params on the half-size image, for contrast *)
      ApplyFilter(F, Ref, nil, 0, 0, Prm, clBlackPx);
      RasterDiff(Full, Ref, 2, MeanRaw, MaxRaw);
      WriteLn(Format('      %s: scaled mean %.2f max %d; unscaled mean %.2f max %d',
        [FName, MeanD, MaxD, MeanRaw, MaxRaw]));
      Check((MeanD <= MeanTol) and (MaxD <= MaxTol),
        Format('%s on half size with scaled params = full-size downscaled (mean %.2f, max %d)',
        [FName, MeanD, MaxD]));
      Check(MeanD < MeanRaw * 0.6, Format('%s scaled params beat unscaled ones', [FName]));
    finally
      Ref.Free;
    end;
  finally
    Full.Free;
    Half.Free;
  end;
end;

procedure TestHalfSize;
begin
  WriteLn('--- half-size preview equivalence');
  HalfSizeEquivalence('Gaussian Blur', [3], 1.0, 20);
  HalfSizeEquivalence('Gaussian Blur', [8], 1.0, 8);
  HalfSizeEquivalence('Gaussian Blur', [20], 1.0, 6);
  HalfSizeEquivalence('Box Blur', [6], 1.0, 20);
  HalfSizeEquivalence('Drop Shadow', [16, 12, 10], 0.5, 64);
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestIdentity;
    TestQuarterTurns;
    TestScaleRoundTrip;
    TestBoundingBox45;
    TestPointsAgree;
    TestNoFringe;
    TestObjectHelpers;
    TestSpeed;
    TestSpatialFlags;
    TestHalfSize;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL  exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
