unit ImgTransform;

(*
  FMXPaint - free transform of objects (scale, rotate, flip).

  A transform maps a document point p to
      p' = Pivot + Rotate(Angle) * Scale(ScaleX, ScaleY) * (p - Pivot)
  with Angle in degrees, clockwise on screen (y axis pointing down).

  TransformRaster works by inverse mapping: every output pixel centre is
  mapped back into the source and sampled there (nearest, bilinear or
  Catmull-Rom bicubic). The source coordinates are stepped incrementally
  along each output row. Sampling is done on premultiplied colour, so
  transparent pixels never bleed dark fringes into opaque ones. The outer
  edges of the transformed rectangle get an analytic one-pixel coverage
  ramp, which antialiases them at any scale. Strong reductions (scale
  below 1/2) are pre-filtered with a box average so they do not alias.

  When the transform is an exact quarter turn and/or flip at unit scale,
  pixels are copied one to one (no resampling, the result is bit exact);
  the output position is then rounded to whole pixels.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  TResampleQuality = (rqNearest, rqBilinear, rqBicubic);

  TObjTransform = record
    ScaleX, ScaleY: Single;   (* 1 = unchanged; negative = flip *)
    Angle: Single;            (* degrees, clockwise on screen (y down) *)
    PivotX, PivotY: Single;   (* DOCUMENT coords of the rotate/scale pivot *)
  end;

function IdentityTransform(PivotX, PivotY: Single): TObjTransform;

(* Returns a NEW raster = Src transformed, plus the doc-space Left/Top where it goes.
   SrcLeft/SrcTop = the object's current doc position. Output is the tight bounding box of
   the transformed rectangle; pixels outside the source are transparent. Edges antialiased.
   Bicubic is premultiplied-alpha correct (no dark fringes). *)
function TransformRaster(Src: TRaster; SrcLeft, SrcTop: Integer; const T: TObjTransform;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster;

(* Applies to an object in place (replaces Obj.Raster, updates Left/Top) *)
procedure TransformObject(Obj: TImgObject; const T: TObjTransform; Quality: TResampleQuality);

(* Maps a point through T (doc coords): for drawing handles/outline previews *)
function TransformPoint(const T: TObjTransform; X, Y: Single): TFPoint;

(* The 4 transformed corners of rect (L,T,R,B) in doc coords, order TL,TR,BR,BL *)
procedure TransformedCorners(const T: TObjTransform; L, T0, R, B: Single; out P: array of TFPoint);

(* Convenience: scale object to new size with its top-left fixed *)
procedure ResizeObject(Obj: TImgObject; NewW, NewH: Integer; Quality: TResampleQuality);
procedure RotateObject(Obj: TImgObject; AngleDeg: Single; Quality: TResampleQuality); (* around object centre *)

implementation

type
  TFloatPix = record
    R, G, B, A: Single;   (* premultiplied, 0..255 *)
  end;
  TFloatPixArray = array of TFloatPix;

  TMat = record
    A, B, C, D: Double;   (* forward linear part: x' = A*x + B*y, y' = C*x + D*y *)
    PX, PY: Double;
  end;

function IdentityTransform(PivotX, PivotY: Single): TObjTransform;
begin
  Result.ScaleX := 1;
  Result.ScaleY := 1;
  Result.Angle := 0;
  Result.PivotX := PivotX;
  Result.PivotY := PivotY;
end;

function Snap(V: Double): Double;
begin
  if Abs(V) < 1E-9 then Result := 0
  else if Abs(V - 1) < 1E-9 then Result := 1
  else if Abs(V + 1) < 1E-9 then Result := -1
  else Result := V;
end;

function MakeMat(const T: TObjTransform): TMat;
var
  Ang, CS, SN: Double;
begin
  Ang := T.Angle * Pi / 180;
  CS := Snap(Cos(Ang));
  SN := Snap(Sin(Ang));
  Result.A := CS * T.ScaleX;
  Result.B := -SN * T.ScaleY;
  Result.C := SN * T.ScaleX;
  Result.D := CS * T.ScaleY;
  Result.PX := T.PivotX;
  Result.PY := T.PivotY;
end;

procedure MapPoint(const M: TMat; X, Y: Double; out OX, OY: Double);
var
  DX, DY: Double;
begin
  DX := X - M.PX;
  DY := Y - M.PY;
  OX := M.PX + M.A * DX + M.B * DY;
  OY := M.PY + M.C * DX + M.D * DY;
end;

function TransformPoint(const T: TObjTransform; X, Y: Single): TFPoint;
var
  M: TMat;
  OX, OY: Double;
begin
  M := MakeMat(T);
  MapPoint(M, X, Y, OX, OY);
  Result.X := OX;
  Result.Y := OY;
end;

procedure TransformedCorners(const T: TObjTransform; L, T0, R, B: Single; out P: array of TFPoint);
var
  M: TMat;
  I: Integer;
  CX, CY: array[0..3] of Double;
  OX, OY: Double;
begin
  M := MakeMat(T);
  CX[0] := L; CY[0] := T0;
  CX[1] := R; CY[1] := T0;
  CX[2] := R; CY[2] := B;
  CX[3] := L; CY[3] := B;
  for I := 0 to Min(3, High(P)) do
  begin
    MapPoint(M, CX[I], CY[I], OX, OY);
    P[I].X := OX;
    P[I].Y := OY;
  end;
end;

function IsUnit(V: Double): Boolean;
begin
  Result := (Abs(V) < 1E-6) or (Abs(Abs(V) - 1) < 1E-6);
end;

function SgnI(V: Double): Integer;
begin
  if V > 0.5 then Result := 1
  else if V < -0.5 then Result := -1
  else Result := 0;
end;

(* Premultiplied float copy of a raster *)
function PremulPlane(Src: TRaster): TFloatPixArray;
var
  I: Integer;
  S: PPixel;
  F: Single;
begin
  Result := nil;
  SetLength(Result, Src.Width * Src.Height);
  if Length(Result) = 0 then Exit;
  S := Src.PixelPtr(0, 0);
  for I := 0 to High(Result) do
  begin
    F := S^.A / 255;
    Result[I].R := S^.R * F;
    Result[I].G := S^.G * F;
    Result[I].B := S^.B * F;
    Result[I].A := S^.A;
    Inc(S);
  end;
end;

(* Box average by integer factors; the source is padded with transparency
   up to a multiple of the factors, so geometry stays exact *)
function ShrinkPlane(const Src: TFloatPixArray; W, H, KX, KY: Integer;
  out NW, NH: Integer): TFloatPixArray;
var
  X, Y, SX, SY, X0, Y0: Integer;
  Acc: TFloatPix;
  Inv: Single;
begin
  NW := (W + KX - 1) div KX;
  NH := (H + KY - 1) div KY;
  Result := nil;
  SetLength(Result, NW * NH);
  Inv := 1 / (KX * KY);
  for Y := 0 to NH - 1 do
  begin
    Y0 := Y * KY;
    for X := 0 to NW - 1 do
    begin
      X0 := X * KX;
      Acc.R := 0; Acc.G := 0; Acc.B := 0; Acc.A := 0;
      for SY := Y0 to Min(Y0 + KY, H) - 1 do
        for SX := X0 to Min(X0 + KX, W) - 1 do
        begin
          Acc.R := Acc.R + Src[SY * W + SX].R;
          Acc.G := Acc.G + Src[SY * W + SX].G;
          Acc.B := Acc.B + Src[SY * W + SX].B;
          Acc.A := Acc.A + Src[SY * W + SX].A;
        end;
      Result[Y * NW + X].R := Acc.R * Inv;
      Result[Y * NW + X].G := Acc.G * Inv;
      Result[Y * NW + X].B := Acc.B * Inv;
      Result[Y * NW + X].A := Acc.A * Inv;
    end;
  end;
end;

(* Writes a premultiplied sample, scaled by Cov, as a straight-alpha pixel *)
procedure StorePremul(var D: TPixel; R, G, B, A, Cov: Single); inline;
var
  F: Single;
begin
  if A > 255 then A := 255;
  if A <= 0.002 then
  begin
    D := clTransparentPx;
    Exit;
  end;
  if R < 0 then R := 0 else if R > A then R := A;
  if G < 0 then G := 0 else if G > A then G := A;
  if B < 0 then B := 0 else if B > A then B := A;
  F := 255 / A;
  D.R := Round(R * F);
  D.G := Round(G * F);
  D.B := Round(B * F);
  D.A := Round(A * Cov);
  if D.A = 0 then D := clTransparentPx;
end;

procedure CubicWeights(T: Single; out W0, W1, W2, W3: Single); inline;
begin
  (* Catmull-Rom *)
  W0 := ((-0.5 * T + 1.0) * T - 0.5) * T;
  W1 := (1.5 * T - 2.5) * T * T + 1;
  W2 := ((-1.5 * T + 2.0) * T + 0.5) * T;
  W3 := (0.5 * T - 0.5) * T * T;
end;

(* Exact quarter-turn / flip path: one-to-one pixel copy *)
function ExactRemap(Src: TRaster; const M: TMat; MinX, MinY: Double;
  out NewLeft, NewTop: Integer): TRaster;
var
  W, H, NW, NH, OX, OY, IA, IB, IC, ID, KU, KV, U, V: Integer;
  Det: Double;
  D: PPixel;
begin
  W := Src.Width; H := Src.Height;
  if Abs(M.A) > 0.5 then
  begin
    NW := W; NH := H;
  end
  else
  begin
    NW := H; NH := W;
  end;
  NewLeft := Round(MinX);
  NewTop := Round(MinY);
  (* inverse of a signed permutation matrix is its transpose *)
  Det := M.A * M.D - M.B * M.C;
  IA := SgnI(M.D / Det); IB := SgnI(-M.B / Det);
  IC := SgnI(-M.C / Det); ID := SgnI(M.A / Det);
  KU := -(Min(0, IA * (NW - 1)) + Min(0, IB * (NH - 1)));
  KV := -(Min(0, IC * (NW - 1)) + Min(0, ID * (NH - 1)));
  Result := TRaster.Create(NW, NH);
  for OY := 0 to NH - 1 do
  begin
    D := Result.PixelPtr(0, OY);
    U := KU + IB * OY;
    V := KV + ID * OY;
    for OX := 0 to NW - 1 do
    begin
      D^ := Src.Data[V * W + U];
      Inc(U, IA);
      Inc(V, IC);
      Inc(D);
    end;
  end;
end;

function TransformRaster(Src: TRaster; SrcLeft, SrcTop: Integer; const T: TObjTransform;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster;
var
  M: TMat;
  W, H, NW, NH, I, OX, OY, KX, KY, SW, SH, IX, IY, X0, X1, Y0, Y1, J: Integer;
  CX, CY: array[0..3] of Double;
  MinX, MinY, MaxX, MaxY, Det, IA, IB, IC, ID, U0, V0, RU, RV, GU, GV: Double;
  U, V, DU, DV, CovU, CovV, Cov, US, VS, FX, FY, IKX, IKY: Double;
  SR, SG, SB, SA, WX0, WX1, WY0, WY1, WT: Single;
  RowR, RowG, RowB, RowA: Single;
  WXs, WYs: array[0..3] of Single;
  XIdx: array[0..3] of Integer;
  Plane: TFloatPixArray;
  D: PPixel;
  Q: TPixel;
  Exact: Boolean;
begin
  NewLeft := SrcLeft;
  NewTop := SrcTop;
  W := Src.Width; H := Src.Height;
  if (W = 0) or (H = 0) then
  begin
    Result := TRaster.Create(0, 0);
    Exit;
  end;
  M := MakeMat(T);
  MapPoint(M, SrcLeft, SrcTop, CX[0], CY[0]);
  MapPoint(M, SrcLeft + W, SrcTop, CX[1], CY[1]);
  MapPoint(M, SrcLeft + W, SrcTop + H, CX[2], CY[2]);
  MapPoint(M, SrcLeft, SrcTop + H, CX[3], CY[3]);
  MinX := CX[0]; MaxX := CX[0]; MinY := CY[0]; MaxY := CY[0];
  for I := 1 to 3 do
  begin
    if CX[I] < MinX then MinX := CX[I];
    if CX[I] > MaxX then MaxX := CX[I];
    if CY[I] < MinY then MinY := CY[I];
    if CY[I] > MaxY then MaxY := CY[I];
  end;

  Det := M.A * M.D - M.B * M.C;
  Exact := IsUnit(M.A) and IsUnit(M.B) and IsUnit(M.C) and IsUnit(M.D) and
    (Abs(Abs(Det) - 1) < 1E-6);
  if Exact then
  begin
    Result := ExactRemap(Src, M, MinX, MinY, NewLeft, NewTop);
    Exit;
  end;

  NewLeft := Floor(MinX + 2E-3);
  NewTop := Floor(MinY + 2E-3);
  NW := Max(1, Ceil(MaxX - 2E-3) - NewLeft);
  NH := Max(1, Ceil(MaxY - 2E-3) - NewTop);
  Result := TRaster.Create(NW, NH);
  if Abs(Det) < 1E-12 then Exit; (* degenerate: nothing visible *)

  (* inverse linear part *)
  IA := M.D / Det; IB := -M.B / Det;
  IC := -M.C / Det; ID := M.A / Det;
  (* source pixel-index coordinates of output pixel (0,0)'s centre *)
  U0 := M.PX + IA * (NewLeft + 0.5 - M.PX) + IB * (NewTop + 0.5 - M.PY) - SrcLeft - 0.5;
  V0 := M.PY + IC * (NewLeft + 0.5 - M.PX) + ID * (NewTop + 0.5 - M.PY) - SrcTop - 0.5;
  (* output pixels per source pixel across the u = const and v = const edges *)
  GU := 1 / Sqrt(IA * IA + IB * IB);
  GV := 1 / Sqrt(IC * IC + ID * ID);

  Plane := nil;
  KX := 1; KY := 1;
  SW := W; SH := H;
  if Quality <> rqNearest then
  begin
    Plane := PremulPlane(Src);
    if Abs(T.ScaleX) < 0.5 then KX := Trunc(1 / Abs(T.ScaleX));
    if Abs(T.ScaleY) < 0.5 then KY := Trunc(1 / Abs(T.ScaleY));
    if (KX > 1) or (KY > 1) then
      Plane := ShrinkPlane(Plane, W, H, KX, KY, SW, SH);
  end;
  IKX := 1 / KX;
  IKY := 1 / KY;

  for OY := 0 to NH - 1 do
  begin
    D := Result.PixelPtr(0, OY);
    RU := U0 + IB * OY;
    RV := V0 + ID * OY;
    for OX := 0 to NW - 1 do
    begin
      U := RU + IA * OX;
      V := RV + IC * OX;
      (* distance (in output pixels) from the sample to the source rectangle edge *)
      DU := Min(U + 0.5, W - 0.5 - U) * GU;
      DV := Min(V + 0.5, H - 0.5 - V) * GV;
      if (DU > -0.5) and (DV > -0.5) then
      begin
        if DU >= 0.5 then CovU := 1 else CovU := DU + 0.5;
        if DV >= 0.5 then CovV := 1 else CovV := DV + 0.5;
        Cov := CovU * CovV;
        case Quality of
          rqNearest:
            begin
              IX := Floor(U + 0.5);
              IY := Floor(V + 0.5);
              if IX < 0 then IX := 0 else if IX >= W then IX := W - 1;
              if IY < 0 then IY := 0 else if IY >= H then IY := H - 1;
              Q := Src.Data[IY * W + IX];
              Q.A := Round(Q.A * Cov);
              if Q.A = 0 then Q := clTransparentPx;
              D^ := Q;
            end;
          rqBilinear:
            begin
              US := (U + 0.5) * IKX - 0.5;
              VS := (V + 0.5) * IKY - 0.5;
              X0 := Floor(US); Y0 := Floor(VS);
              FX := US - X0; FY := VS - Y0;
              X1 := X0 + 1; Y1 := Y0 + 1;
              if X0 < 0 then X0 := 0 else if X0 >= SW then X0 := SW - 1;
              if X1 < 0 then X1 := 0 else if X1 >= SW then X1 := SW - 1;
              if Y0 < 0 then Y0 := 0 else if Y0 >= SH then Y0 := SH - 1;
              if Y1 < 0 then Y1 := 0 else if Y1 >= SH then Y1 := SH - 1;
              WX0 := (1 - FX) * (1 - FY); WX1 := FX * (1 - FY);
              WY0 := (1 - FX) * FY; WY1 := FX * FY;
              I := Y0 * SW; J := Y1 * SW;
              SR := Plane[I + X0].R * WX0 + Plane[I + X1].R * WX1 + Plane[J + X0].R * WY0 + Plane[J + X1].R * WY1;
              SG := Plane[I + X0].G * WX0 + Plane[I + X1].G * WX1 + Plane[J + X0].G * WY0 + Plane[J + X1].G * WY1;
              SB := Plane[I + X0].B * WX0 + Plane[I + X1].B * WX1 + Plane[J + X0].B * WY0 + Plane[J + X1].B * WY1;
              SA := Plane[I + X0].A * WX0 + Plane[I + X1].A * WX1 + Plane[J + X0].A * WY0 + Plane[J + X1].A * WY1;
              StorePremul(D^, SR, SG, SB, SA, Cov);
            end;
        else
          begin
            US := (U + 0.5) * IKX - 0.5;
            VS := (V + 0.5) * IKY - 0.5;
            X0 := Floor(US); Y0 := Floor(VS);
            CubicWeights(US - X0, WXs[0], WXs[1], WXs[2], WXs[3]);
            CubicWeights(VS - Y0, WYs[0], WYs[1], WYs[2], WYs[3]);
            for I := 0 to 3 do
            begin
              IX := X0 - 1 + I;
              if IX < 0 then IX := 0 else if IX >= SW then IX := SW - 1;
              XIdx[I] := IX;
            end;
            SR := 0; SG := 0; SB := 0; SA := 0;
            for J := 0 to 3 do
            begin
              IY := Y0 - 1 + J;
              if IY < 0 then IY := 0 else if IY >= SH then IY := SH - 1;
              IY := IY * SW;
              RowR := 0; RowG := 0; RowB := 0; RowA := 0;
              for I := 0 to 3 do
              begin
                WT := WXs[I];
                RowR := RowR + Plane[IY + XIdx[I]].R * WT;
                RowG := RowG + Plane[IY + XIdx[I]].G * WT;
                RowB := RowB + Plane[IY + XIdx[I]].B * WT;
                RowA := RowA + Plane[IY + XIdx[I]].A * WT;
              end;
              WT := WYs[J];
              SR := SR + RowR * WT;
              SG := SG + RowG * WT;
              SB := SB + RowB * WT;
              SA := SA + RowA * WT;
            end;
            StorePremul(D^, SR, SG, SB, SA, Cov);
          end;
        end;
      end;
      Inc(D);
    end;
  end;
end;

procedure TransformObject(Obj: TImgObject; const T: TObjTransform; Quality: TResampleQuality);
var
  R: TRaster;
  NL, NT: Integer;
begin
  if (Obj = nil) or (Obj.Raster = nil) then Exit;
  R := TransformRaster(Obj.Raster, Obj.Left, Obj.Top, T, Quality, NL, NT);
  try
    Obj.Raster.Assign(R);
  finally
    R.Free;
  end;
  Obj.Left := NL;
  Obj.Top := NT;
end;

procedure ResizeObject(Obj: TImgObject; NewW, NewH: Integer; Quality: TResampleQuality);
var
  T: TObjTransform;
begin
  if (Obj = nil) or (NewW < 1) or (NewH < 1) then Exit;
  if (Obj.Raster.Width = 0) or (Obj.Raster.Height = 0) then Exit;
  if (NewW = Obj.Raster.Width) and (NewH = Obj.Raster.Height) then Exit;
  T := IdentityTransform(Obj.Left, Obj.Top);
  T.ScaleX := NewW / Obj.Raster.Width;
  T.ScaleY := NewH / Obj.Raster.Height;
  TransformObject(Obj, T, Quality);
end;

procedure RotateObject(Obj: TImgObject; AngleDeg: Single; Quality: TResampleQuality);
var
  T: TObjTransform;
begin
  if Obj = nil then Exit;
  T := IdentityTransform(Obj.Left + Obj.Raster.Width / 2, Obj.Top + Obj.Raster.Height / 2);
  T.Angle := AngleDeg;
  TransformObject(Obj, T, Quality);
end;

end.
