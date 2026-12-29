(* Depth-generic warp kernels: included by ImgWarp (8 bits per channel)
   and ImgHiFx (16 bits); see the TFx* names in either unit. *)

type
  TWFPix = record
    R, G, B, A: Single;   (* premultiplied 0..FXMAX *)
  end;
  TWFPixArray = array of TWFPix;

  TPlane = record
    W, H: Integer;
    P: TWFPixArray;
  end;

const
  MaxOutSide = 16384;

(* ---------- sampling helpers ---------- *)

function MakePlane(Src: TFxRaster): TPlane;
var
  I: Integer;
  S: PFxPixel;
  F: Single;
begin
  Result.W := Src.Width;
  Result.H := Src.Height;
  Result.P := nil;
  SetLength(Result.P, Result.W * Result.H);
  if Length(Result.P) = 0 then Exit;
  S := Src.PixelPtr(0, 0);
  for I := 0 to High(Result.P) do
  begin
    F := S^.A / FXMAX;
    Result.P[I].R := S^.R * F;
    Result.P[I].G := S^.G * F;
    Result.P[I].B := S^.B * F;
    Result.P[I].A := S^.A;
    Inc(S);
  end;
end;

procedure CubicW(T: Single; out W0, W1, W2, W3: Single); inline;
begin
  W0 := ((-0.5 * T + 1.0) * T - 0.5) * T;
  W1 := (1.5 * T - 2.5) * T * T + 1;
  W2 := ((-1.5 * T + 2.0) * T + 0.5) * T;
  W3 := (0.5 * T - 0.5) * T * T;
end;

{$IFNDEF FX16} (* ImgHiFx has the same ClampI from ImgFxBody.inc *)
function ClampI(V, Lo, Hi: Integer): Integer; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;
{$ENDIF}

(* FX/FY in pixel-index coordinates (pixel centre = integer); edge clamped *)
function SamplePlane(const Pl: TPlane; FX, FY: Double; Q: TResampleQuality): TWFPix;
var
  X0, Y0, I, J, XI, YI: Integer;
  TX, TY: Single;
  WX, WY: array[0..3] of Single;
  P00, P10, P01, P11: TWFPix;
  W: Single;
  Row: Integer;
begin
  if Q = rqNearest then
  begin
    XI := ClampI(Floor(FX + 0.5), 0, Pl.W - 1);
    YI := ClampI(Floor(FY + 0.5), 0, Pl.H - 1);
    Result := Pl.P[YI * Pl.W + XI];
    Exit;
  end;
  X0 := Floor(FX);
  Y0 := Floor(FY);
  TX := FX - X0;
  TY := FY - Y0;
  if Q = rqBilinear then
  begin
    P00 := Pl.P[ClampI(Y0, 0, Pl.H - 1) * Pl.W + ClampI(X0, 0, Pl.W - 1)];
    P10 := Pl.P[ClampI(Y0, 0, Pl.H - 1) * Pl.W + ClampI(X0 + 1, 0, Pl.W - 1)];
    P01 := Pl.P[ClampI(Y0 + 1, 0, Pl.H - 1) * Pl.W + ClampI(X0, 0, Pl.W - 1)];
    P11 := Pl.P[ClampI(Y0 + 1, 0, Pl.H - 1) * Pl.W + ClampI(X0 + 1, 0, Pl.W - 1)];
    Result.R := (P00.R + (P10.R - P00.R) * TX) * (1 - TY) + (P01.R + (P11.R - P01.R) * TX) * TY;
    Result.G := (P00.G + (P10.G - P00.G) * TX) * (1 - TY) + (P01.G + (P11.G - P01.G) * TX) * TY;
    Result.B := (P00.B + (P10.B - P00.B) * TX) * (1 - TY) + (P01.B + (P11.B - P01.B) * TX) * TY;
    Result.A := (P00.A + (P10.A - P00.A) * TX) * (1 - TY) + (P01.A + (P11.A - P01.A) * TX) * TY;
    Exit;
  end;
  CubicW(TX, WX[0], WX[1], WX[2], WX[3]);
  CubicW(TY, WY[0], WY[1], WY[2], WY[3]);
  Result.R := 0; Result.G := 0; Result.B := 0; Result.A := 0;
  for J := 0 to 3 do
  begin
    YI := ClampI(Y0 - 1 + J, 0, Pl.H - 1);
    Row := YI * Pl.W;
    for I := 0 to 3 do
    begin
      XI := ClampI(X0 - 1 + I, 0, Pl.W - 1);
      W := WX[I] * WY[J];
      Result.R := Result.R + Pl.P[Row + XI].R * W;
      Result.G := Result.G + Pl.P[Row + XI].G * W;
      Result.B := Result.B + Pl.P[Row + XI].B * W;
      Result.A := Result.A + Pl.P[Row + XI].A * W;
    end;
  end;
end;

procedure StoreSample(var D: TFxPixel; const S: TWFPix; Cov: Single);
var
  A, F, R, G, B: Single;
begin
  A := S.A;
  if A > FXMAX then A := FXMAX;
  if (A <= 0.002 * FXS) or (Cov <= 0) then
  begin
    D := FxTransparent;
    Exit;
  end;
  if Cov > 1 then Cov := 1;
  R := S.R; G := S.G; B := S.B;
  if R < 0 then R := 0 else if R > A then R := A;
  if G < 0 then G := 0 else if G > A then G := A;
  if B < 0 then B := 0 else if B > A then B := A;
  F := FXMAX / A;
  D.R := Round(R * F);
  D.G := Round(G * F);
  D.B := Round(B * F);
  D.A := Round(A * Cov);
  if D.A = 0 then D := FxTransparent;
end;

function Clamp01(V: Double): Double; inline;
begin
  if V < 0 then Result := 0
  else if V > 1 then Result := 1
  else Result := V;
end;

(* coverage of an output pixel whose centre maps to source (SX, SY) (local,
   0..W x 0..H). GX/GY = length of the gradient of SX/SY per output pixel. *)
function EdgeCoverage(SX, SY, W, H, GX, GY: Double): Double; inline;
var
  DX, DY: Double;
begin
  DX := Min(SX, W - SX);
  DY := Min(SY, H - SY);
  if GX < 1E-9 then GX := 1E-9;
  if GY < 1E-9 then GY := 1E-9;
  Result := Clamp01(DX / GX + 0.5) * Clamp01(DY / GY + 0.5);
end;

(* ---------- perspective ---------- *)

function QuadBounds(const Q: TWarpQuad; out L, T, R, B: Integer): Boolean;
var
  I: Integer;
  MinX, MinY, MaxX, MaxY: Double;
begin
  MinX := Q[0].X; MaxX := Q[0].X; MinY := Q[0].Y; MaxY := Q[0].Y;
  for I := 1 to 3 do
  begin
    MinX := Min(MinX, Q[I].X); MaxX := Max(MaxX, Q[I].X);
    MinY := Min(MinY, Q[I].Y); MaxY := Max(MaxY, Q[I].Y);
  end;
  (* tolerate float noise so an integer-aligned quad does not grow a pixel *)
  L := Floor(MinX + 1E-6); T := Floor(MinY + 1E-6);
  R := Ceil(MaxX - 1E-6); B := Ceil(MaxY - 1E-6);
  Result := (R > L) and (B > T) and (R - L <= MaxOutSide) and (B - T <= MaxOutSide);
end;

function IsAxisRect(const Q: TWarpQuad; L, T, R, B: Double): Boolean;
const
  E = 1E-4;
begin
  Result := (Abs(Q[0].X - L) < E) and (Abs(Q[0].Y - T) < E) and
            (Abs(Q[1].X - R) < E) and (Abs(Q[1].Y - T) < E) and
            (Abs(Q[2].X - R) < E) and (Abs(Q[2].Y - B) < E) and
            (Abs(Q[3].X - L) < E) and (Abs(Q[3].Y - B) < E);
end;

function PerspectiveWarp(Src: TFxRaster; SrcLeft, SrcTop: Integer; const Corners: TWarpQuad;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TFxRaster;
var
  W, H, BL, BT, BR, BB, NW, NH, OX, OY: Integer;
  SrcQ: TWarpQuad;
  Fwd, Inv: THomography;
  Pl: TPlane;
  X, Y, NumX, NumY, Den, SX, SY, GXx, GXy, GYx, GYy, GX, GY, Cov, DenSign, DenC: Double;
  C: TFPoint;
  D: PFxPixel;
begin
  NewLeft := SrcLeft;
  NewTop := SrcTop;
  W := Src.Width; H := Src.Height;
  if (W = 0) or (H = 0) or not QuadBounds(Corners, BL, BT, BR, BB) then
    Exit(TFxRaster.Create(0, 0));
  (* exact copy when the quad is the source rectangle moved by whole pixels *)
  if IsAxisRect(Corners, Corners[0].X, Corners[0].Y, Corners[0].X + W, Corners[0].Y + H) and
     (Abs(Corners[0].X - Round(Corners[0].X)) < 1E-4) and
     (Abs(Corners[0].Y - Round(Corners[0].Y)) < 1E-4) then
  begin
    NewLeft := Round(Corners[0].X);
    NewTop := Round(Corners[0].Y);
    Exit(Src.Clone);
  end;
  (* homography from local source rect to local output coords (relative to BL,BT) *)
  SrcQ := RectQuad(0, 0, W, H);
  if not ComputeHomography(SrcQ, Corners, Fwd) or not InvertHomography(Fwd, Inv) then
    Exit(TFxRaster.Create(0, 0));
  NW := BR - BL; NH := BB - BT;
  NewLeft := BL; NewTop := BT;
  (* the sign of the projective denominator inside the quad *)
  C.X := (Corners[0].X + Corners[1].X + Corners[2].X + Corners[3].X) / 4;
  C.Y := (Corners[0].Y + Corners[1].Y + Corners[2].Y + Corners[3].Y) / 4;
  DenC := Inv.M[6] * C.X + Inv.M[7] * C.Y + Inv.M[8];
  if DenC < 0 then DenSign := -1 else DenSign := 1;
  Pl := MakePlane(Src);
  Result := TFxRaster.Create(NW, NH);
  for OY := 0 to NH - 1 do
  begin
    D := Result.PixelPtr(0, OY);
    Y := BT + OY + 0.5;
    for OX := 0 to NW - 1 do
    begin
      X := BL + OX + 0.5;
      Den := Inv.M[6] * X + Inv.M[7] * Y + Inv.M[8];
      if Den * DenSign <= 1E-12 then
      begin
        Inc(D);
        Continue;
      end;
      NumX := Inv.M[0] * X + Inv.M[1] * Y + Inv.M[2];
      NumY := Inv.M[3] * X + Inv.M[4] * Y + Inv.M[5];
      SX := NumX / Den;
      SY := NumY / Den;
      (* gradient of the source coordinates per output pixel *)
      GXx := (Inv.M[0] - SX * Inv.M[6]) / Den;
      GXy := (Inv.M[1] - SX * Inv.M[7]) / Den;
      GYx := (Inv.M[3] - SY * Inv.M[6]) / Den;
      GYy := (Inv.M[4] - SY * Inv.M[7]) / Den;
      GX := Sqrt(GXx * GXx + GXy * GXy);
      GY := Sqrt(GYx * GYx + GYy * GYy);
      Cov := EdgeCoverage(SX, SY, W, H, GX, GY);
      if Cov > 0 then
        StoreSample(D^, SamplePlane(Pl, SX - 0.5, SY - 0.5, Quality), Cov);
      Inc(D);
    end;
  end;
end;


(* Analytic inverse of the bilinear patch
     P(u,v) = P00 + u E + v F + u v G,  E = P10-P00, F = P01-P00, G = P00-P10+P11-P01
   (a quadratic in v). Of the two roots the one closest to the unit square is
   returned. IU0..IV1 = inverse Jacobian rows at (U,V), for gradient estimates. *)
function SolveU(HX, HY, FX, FY, EX, EY, GX, GY, V: Double; out U: Double): Boolean;
var
  DX, DY: Double;
begin
  DX := EX + GX * V;
  DY := EY + GY * V;
  if Abs(DX) >= Abs(DY) then
  begin
    Result := Abs(DX) > 1E-12;
    if Result then U := (HX - FX * V) / DX;
  end
  else
  begin
    Result := Abs(DY) > 1E-12;
    if Result then U := (HY - FY * V) / DY;
  end;
end;

function OutDist(U, V: Double): Double;
begin
  Result := Max(0, Max(-U, U - 1)) + Max(0, Max(-V, V - 1));
end;

function InvBilinear(const P00, P10, P11, P01: TFPoint; X, Y: Double;
  out U, V: Double; out IU0, IU1, IV0, IV1: Double): Boolean;
var
  EX, EY, FX, FY, GX, GY, HX, HY, K0, K1, K2, W, V1, V2, U1, U2: Double;
  Ok1, Ok2: Boolean;
  DUX, DUY, DVX, DVY, Det: Double;
begin
  Result := False;
  U := 0; V := 0;
  IU0 := 0; IU1 := 0; IV0 := 0; IV1 := 0;
  EX := P10.X - P00.X; EY := P10.Y - P00.Y;
  FX := P01.X - P00.X; FY := P01.Y - P00.Y;
  GX := P00.X - P10.X + P11.X - P01.X; GY := P00.Y - P10.Y + P11.Y - P01.Y;
  HX := X - P00.X; HY := Y - P00.Y;
  K2 := GX * FY - GY * FX;
  K1 := (EX * FY - EY * FX) + (HX * GY - HY * GX);
  K0 := HX * EY - HY * EX;
  if Abs(K2) < 1E-9 * (Abs(K1) + 1E-12) then
  begin
    if Abs(K1) < 1E-12 then Exit;
    V := -K0 / K1;
    if not SolveU(HX, HY, FX, FY, EX, EY, GX, GY, V, U) then Exit;
  end
  else
  begin
    W := K1 * K1 - 4 * K0 * K2;
    if W < 0 then Exit;
    W := Sqrt(W);
    V1 := (-K1 - W) / (2 * K2);
    V2 := (-K1 + W) / (2 * K2);
    Ok1 := SolveU(HX, HY, FX, FY, EX, EY, GX, GY, V1, U1);
    Ok2 := SolveU(HX, HY, FX, FY, EX, EY, GX, GY, V2, U2);
    if Ok1 and (not Ok2 or (OutDist(U1, V1) <= OutDist(U2, V2))) then
    begin
      U := U1; V := V1;
    end
    else if Ok2 then
    begin
      U := U2; V := V2;
    end
    else Exit;
  end;
  DUX := EX + GX * V; DUY := EY + GY * V;
  DVX := FX + GX * U; DVY := FY + GY * U;
  Det := DUX * DVY - DVX * DUY;
  if Abs(Det) < 1E-12 then Exit;
  IU0 := DVY / Det; IU1 := -DVX / Det;
  IV0 := -DUY / Det; IV1 := DUX / Det;
  Result := True;
end;

function MeshWarp(Src: TFxRaster; const Mesh: TWarpMesh; Quality: TResampleQuality;
  out OffX, OffY: Integer): TFxRaster;
var
  W, H, NW, NH, I, CI, CJ, X0, Y0, X1, Y1, OX, OY: Integer;
  MinX, MinY, MaxX, MaxY, CW, CH, X, Y, U, V, IU0, IU1, IV0, IV1: Double;
  SX, SY, GX, GY, Cov, ULo, UHi, VLo, VHi, Margin: Double;
  P00, P10, P11, P01: TFPoint;
  Pl: TPlane;
  CovBuf: array of Single;
  K: Integer;
  Q: TWarpQuad;
  SMesh: TWarpMesh;
begin
  OffX := 0; OffY := 0;
  W := Src.Width; H := Src.Height;
  if (W = 0) or (H = 0) or (Length(Mesh.Pts) <> (Mesh.Cols + 1) * (Mesh.Rows + 1)) then
    Exit(TFxRaster.Create(0, 0));
  if (Mesh.Width <> W) or (Mesh.Height <> H) then
    SMesh := ScaleMesh(Mesh, W / Max(1, Mesh.Width), W, H)
  else
    SMesh := Mesh;
  if MeshIsIdentity(SMesh) then Exit(Src.Clone);
  MinX := SMesh.Pts[0].X; MaxX := MinX; MinY := SMesh.Pts[0].Y; MaxY := MinY;
  for I := 1 to High(SMesh.Pts) do
  begin
    MinX := Min(MinX, SMesh.Pts[I].X); MaxX := Max(MaxX, SMesh.Pts[I].X);
    MinY := Min(MinY, SMesh.Pts[I].Y); MaxY := Max(MaxY, SMesh.Pts[I].Y);
  end;
  (* bilinear patches stay inside the hull of their corners *)
  OffX := Floor(MinX + 1E-6); OffY := Floor(MinY + 1E-6);
  NW := Ceil(MaxX - 1E-6) - OffX; NH := Ceil(MaxY - 1E-6) - OffY;
  if (NW <= 0) or (NH <= 0) or (NW > MaxOutSide) or (NH > MaxOutSide) then
    Exit(TFxRaster.Create(0, 0));
  Pl := MakePlane(Src);
  Result := TFxRaster.Create(NW, NH);
  SetLength(CovBuf, NW * NH);
  for K := 0 to High(CovBuf) do CovBuf[K] := 0;
  CW := W / SMesh.Cols;
  CH := H / SMesh.Rows;
  for CJ := 0 to SMesh.Rows - 1 do
    for CI := 0 to SMesh.Cols - 1 do
    begin
      P00 := MeshPoint(SMesh, CI, CJ);
      P10 := MeshPoint(SMesh, CI + 1, CJ);
      P11 := MeshPoint(SMesh, CI + 1, CJ + 1);
      P01 := MeshPoint(SMesh, CI, CJ + 1);
      Q[0] := P00; Q[1] := P10; Q[2] := P11; Q[3] := P01;
      MinX := Q[0].X; MaxX := MinX; MinY := Q[0].Y; MaxY := MinY;
      for I := 1 to 3 do
      begin
        MinX := Min(MinX, Q[I].X); MaxX := Max(MaxX, Q[I].X);
        MinY := Min(MinY, Q[I].Y); MaxY := Max(MaxY, Q[I].Y);
      end;
      X0 := Max(0, Floor(MinX) - 1 - OffX);
      Y0 := Max(0, Floor(MinY) - 1 - OffY);
      X1 := Min(NW - 1, Ceil(MaxX) + 1 - OffX);
      Y1 := Min(NH - 1, Ceil(MaxY) + 1 - OffY);
      (* outer cells accept a little beyond the border for the AA ramp,
         inner cell edges overlap by a hair so no cracks appear *)
      Margin := 1E-4;
      ULo := -Margin; UHi := 1 + Margin; VLo := -Margin; VHi := 1 + Margin;
      if CI = 0 then ULo := -2 / Max(1E-3, CW);
      if CI = SMesh.Cols - 1 then UHi := 1 + 2 / Max(1E-3, CW);
      if CJ = 0 then VLo := -2 / Max(1E-3, CH);
      if CJ = SMesh.Rows - 1 then VHi := 1 + 2 / Max(1E-3, CH);
      for OY := Y0 to Y1 do
      begin
        Y := OffY + OY + 0.5;
        for OX := X0 to X1 do
        begin
          X := OffX + OX + 0.5;
          if not InvBilinear(P00, P10, P11, P01, X, Y, U, V, IU0, IU1, IV0, IV1) then
            Continue;
          if (U < ULo) or (U > UHi) or (V < VLo) or (V > VHi) then Continue;
          SX := (CI + U) * CW;
          SY := (CJ + V) * CH;
          GX := CW * Sqrt(IU0 * IU0 + IU1 * IU1);
          GY := CH * Sqrt(IV0 * IV0 + IV1 * IV1);
          Cov := EdgeCoverage(SX, SY, W, H, GX, GY);
          K := OY * NW + OX;
          if Cov > CovBuf[K] then
          begin
            CovBuf[K] := Cov;
            StoreSample(Result.Data[K], SamplePlane(Pl, SX - 0.5, SY - 0.5, Quality), Cov);
          end;
        end;
      end;
    end;
end;

(* ---------- lens ---------- *)

function LensCorrect(Src: TFxRaster; K1, K2, Scale: Single; Quality: TResampleQuality): TFxRaster;
var
  W, H, OX, OY: Integer;
  CX, CY, Norm, DX, DY, R2, F, SX, SY, G, Cov: Double;
  Pl: TPlane;
  D: PFxPixel;
begin
  W := Src.Width; H := Src.Height;
  if (W = 0) or (H = 0) or ((K1 = 0) and (K2 = 0) and (Abs(Scale - 1) < 1E-6)) then
    Exit(Src.Clone);
  if Scale < 0.05 then Scale := 0.05;
  Pl := MakePlane(Src);
  Result := TFxRaster.Create(W, H);
  CX := W / 2; CY := H / 2;
  Norm := Sqrt(CX * CX + CY * CY);
  for OY := 0 to H - 1 do
  begin
    D := Result.PixelPtr(0, OY);
    DY := (OY + 0.5 - CY) / Norm;
    for OX := 0 to W - 1 do
    begin
      DX := (OX + 0.5 - CX) / Norm;
      R2 := DX * DX + DY * DY;
      F := (1 + K1 * R2 + K2 * R2 * R2) / Scale;
      SX := CX + DX * F * Norm;
      SY := CY + DY * F * Norm;
      (* local scale ~ derivative of r*F(r) *)
      G := Abs((1 + 3 * K1 * R2 + 5 * K2 * R2 * R2) / Scale);
      if G < Abs(F) then G := Abs(F);
      Cov := EdgeCoverage(SX, SY, W, H, G, G);
      if Cov > 0 then
        StoreSample(D^, SamplePlane(Pl, SX - 0.5, SY - 0.5, Quality), Cov)
      else
        D^ := FxTransparent;
      Inc(D);
    end;
  end;
end;

function StraightenRaster(Src: TFxRaster; AngleDeg: Single; AutoCrop: Boolean;
  Quality: TResampleQuality): TFxRaster;
var
  T: TObjTransform;
  R: TFxRaster;
  NL, NT: Integer;
  CR: TIntRect;
begin
  if (Src.Width = 0) or (Src.Height = 0) or (Abs(AngleDeg) < 1E-6) then
    Exit(Src.Clone);
  T := IdentityTransform(Src.Width / 2, Src.Height / 2);
  T.Angle := AngleDeg;
  R := TransformRaster(Src, 0, 0, T, Quality, NL, NT);
  try
    if AutoCrop then CR := StraightenCropRect(Src.Width, Src.Height, AngleDeg)
    else CR := IntRect(0, 0, Src.Width, Src.Height);
    Result := TFxRaster.Create(RectWidth(CR), RectHeight(CR));
    Result.CopyRect(R, IntRect(0, 0, R.Width, R.Height), NL - CR.Left, NT - CR.Top);
  finally
    R.Free;
  end;
end;

