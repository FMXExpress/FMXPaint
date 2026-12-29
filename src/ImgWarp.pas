unit ImgWarp;

(*
  FMXPaint - geometric distortion and photo retouch engine.

  - Perspective / free distort: maps an object's rectangle onto an
    arbitrary quadrilateral (4 corners in document coordinates, order
    TL, TR, BR, BL) with a projective transform (homography).
  - Skew: horizontal and vertical shear by an angle.
  - Mesh warp: an N x M grid of control points; each grid cell is a
    bilinear patch.
  - Lens correction: radial barrel / pincushion model (k1, k2) + scale.
  - Straighten: rotate by an angle and (optionally) auto-crop to the
    largest axis-aligned rectangle inside the rotated image.
  - Red-eye removal: red-dominant pixels (R - max(G, B)) inside a rect or
    mask are desaturated and darkened with a feathered weight.

  All resampling is inverse mapping: every output pixel centre is mapped
  back into the source and sampled there on PREMULTIPLIED colour
  (nearest, bilinear or Catmull-Rom bicubic - the quality enum is shared
  with ImgTransform), so transparent pixels never bleed dark fringes.
  The outer edge of the warped image gets an analytic coverage ramp: the
  distance (in output pixels) of the pixel centre to the source border is
  estimated from the source coordinate and its gradient, which
  antialiases edges at any scale and for any warp. The output raster is
  the tight bounding box of the warped shape.

  Coordinates: pixel (i, j) covers [i, i+1) x [j, j+1); its centre is at
  (i + 0.5, j + 0.5). Object rectangles span [0, W] x [0, H] locally.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTransform;

type
  (* four corners, order TL, TR, BR, BL *)
  TWarpQuad = array[0..3] of TFPoint;

  (* 3x3 projective matrix, row major: x' = (M0 x + M1 y + M2) / (M6 x + M7 y + M8) *)
  THomography = record
    M: array[0..8] of Double;
  end;

  (* Mesh warp grid. Cols x Rows cells, (Cols+1) x (Rows+1) points, row major:
     Pts[J * (Cols + 1) + I]. Points are in the raster's LOCAL coordinates;
     the undistorted point (I, J) is at (I * W / Cols, J * H / Rows). *)
  TWarpMesh = record
    Cols, Rows: Integer;
    Width, Height: Integer;   (* size of the raster the mesh was made for *)
    Pts: TFPointArray;
  end;

(* ---------- homography ---------- *)

(* H maps Src[i] onto Dst[i]; False when degenerate (three collinear points) *)
function ComputeHomography(const Src, Dst: TWarpQuad; out H: THomography): Boolean;
function InvertHomography(const H: THomography; out Inv: THomography): Boolean;
function ApplyHomography(const H: THomography; X, Y: Double): TFPoint;
function RectQuad(L, T, R, B: Single): TWarpQuad;
(* True when the quad is convex and not self-intersecting *)
function QuadIsConvex(const Q: TWarpQuad): Boolean;

(* ---------- perspective / free distort ---------- *)

(* Returns a NEW raster: Src (placed at SrcLeft/SrcTop in the document) mapped
   onto Corners (document coordinates, TL TR BR BL). NewLeft/NewTop is the
   document position of the result (tight bounding box). Returns an empty
   (0 x 0) raster when the quad is degenerate. *)
function PerspectiveWarp(Src: TRaster; SrcLeft, SrcTop: Integer; const Corners: TWarpQuad;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster;
procedure PerspectiveObject(Obj: TImgObject; const Corners: TWarpQuad; Quality: TResampleQuality);

(* ---------- skew ---------- *)

(* Corners of the rectangle (L,T,R,B) after a skew around its centre.
   AngleX shears horizontally (x += tan(AngleX) * (y - cy)), AngleY
   vertically (y += tan(AngleY) * (x - cx)); degrees, |angle| < 85. *)
function SkewQuad(L, T, R, B: Single; AngleXDeg, AngleYDeg: Single): TWarpQuad;
function SkewRaster(Src: TRaster; SrcLeft, SrcTop: Integer; AngleXDeg, AngleYDeg: Single;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster;
procedure SkewObject(Obj: TImgObject; AngleXDeg, AngleYDeg: Single; Quality: TResampleQuality);

(* ---------- mesh warp ---------- *)

function MakeMesh(W, H, Cols, Rows: Integer): TWarpMesh;
function MeshPoint(const Mesh: TWarpMesh; I, J: Integer): TFPoint;
procedure SetMeshPoint(var Mesh: TWarpMesh; I, J: Integer; const P: TFPoint);
(* Undistorted position of grid point (I, J) *)
function MeshRestPoint(const Mesh: TWarpMesh; I, J: Integer): TFPoint;
function MeshIsIdentity(const Mesh: TWarpMesh): Boolean;
(* Same mesh for a raster scaled by S (for previews) *)
function ScaleMesh(const Mesh: TWarpMesh; S: Single; NewW, NewH: Integer): TWarpMesh;
(* Returns a NEW raster; OffX/OffY = position of the result relative to Src's
   top-left (add the object's Left/Top for document coordinates). *)
function MeshWarp(Src: TRaster; const Mesh: TWarpMesh; Quality: TResampleQuality;
  out OffX, OffY: Integer): TRaster;
procedure MeshWarpObject(Obj: TImgObject; const Mesh: TWarpMesh; Quality: TResampleQuality);

(* ---------- lens correction ---------- *)

(* Output pixel at normalised radius r (1 = half the diagonal) samples the
   source at radius r * (1 + K1 r^2 + K2 r^4) / Scale.
   K1 > 0 pulls the picture in towards the centre at the edges (adds barrel,
   corrects pincushion); K1 < 0 pushes it out (corrects barrel).
   Scale > 1 zooms in. Output has the size of Src; areas mapped from outside
   the source are transparent. K1 = K2 = 0, Scale = 1 returns an exact copy. *)
function LensCorrect(Src: TRaster; K1, K2, Scale: Single; Quality: TResampleQuality): TRaster;
procedure LensCorrectObject(Obj: TImgObject; K1, K2, Scale: Single; Quality: TResampleQuality);

(* ---------- straighten ---------- *)

(* Largest axis-aligned rectangle inside a W x H rectangle rotated by
   AngleDeg about its centre; returned centred, in the W x H frame. *)
function StraightenCropRect(W, H: Integer; AngleDeg: Single): TIntRect;
(* Rotates Src about its centre (clockwise on screen for positive angles).
   AutoCrop: result is the inner crop rect; otherwise Src's size with
   transparent corners. *)
function StraightenRaster(Src: TRaster; AngleDeg: Single; AutoCrop: Boolean;
  Quality: TResampleQuality): TRaster;
(* Whole document: every object and the selection rotate about the document
   centre; the base object is clipped to the canvas. AutoCrop crops the
   canvas to StraightenCropRect. *)
procedure StraightenDocument(Doc: TImgDocument; AngleDeg: Single; AutoCrop: Boolean;
  Quality: TResampleQuality);

(* ---------- red-eye ---------- *)

(* Per-pixel red-eye weight 0..1 for P with threshold Threshold (0..255):
   ramps from 0 at R - max(G,B) = Threshold to 1 at Threshold + 40. *)
function RedEyeWeight(const P: TPixel; Threshold: Single): Single;
(* Removes red eye in R inside Area (raster coordinates). When Mask is not
   nil it limits and feathers the effect; Mask coordinates are raster
   coordinates + (MaskOffX, MaskOffY) (pass the object's Left/Top for the
   document selection). Without a mask the effect fades out towards an
   ellipse inscribed in Area. Strength 0..1. Returns changed pixel count. *)
function RemoveRedEye(R: TRaster; const Area: TIntRect; Mask: TMask; MaskOffX, MaskOffY: Integer;
  Strength, Threshold: Single): Integer;

implementation

type
  TWFPix = record
    R, G, B, A: Single;   (* premultiplied 0..255 *)
  end;
  TWFPixArray = array of TWFPix;

  TPlane = record
    W, H: Integer;
    P: TWFPixArray;
  end;

const
  MaxOutSide = 16384;

(* ---------- sampling helpers ---------- *)

function MakePlane(Src: TRaster): TPlane;
var
  I: Integer;
  S: PPixel;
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
    F := S^.A / 255;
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

function ClampI(V, Lo, Hi: Integer): Integer; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;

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

procedure StoreSample(var D: TPixel; const S: TWFPix; Cov: Single);
var
  A, F, R, G, B: Single;
begin
  A := S.A;
  if A > 255 then A := 255;
  if (A <= 0.002) or (Cov <= 0) then
  begin
    D := clTransparentPx;
    Exit;
  end;
  if Cov > 1 then Cov := 1;
  R := S.R; G := S.G; B := S.B;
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

(* ---------- homography ---------- *)

function RectQuad(L, T, R, B: Single): TWarpQuad;
begin
  Result[0] := FPoint(L, T);
  Result[1] := FPoint(R, T);
  Result[2] := FPoint(R, B);
  Result[3] := FPoint(L, B);
end;

function ComputeHomography(const Src, Dst: TWarpQuad; out H: THomography): Boolean;
var
  A: array[0..7, 0..8] of Double;
  I, J, K, P: Integer;
  X, Y, U, V, F, T: Double;
begin
  FillChar(H, SizeOf(H), 0);
  for I := 0 to 3 do
  begin
    X := Src[I].X; Y := Src[I].Y;
    U := Dst[I].X; V := Dst[I].Y;
    A[I * 2, 0] := X; A[I * 2, 1] := Y; A[I * 2, 2] := 1;
    A[I * 2, 3] := 0; A[I * 2, 4] := 0; A[I * 2, 5] := 0;
    A[I * 2, 6] := -X * U; A[I * 2, 7] := -Y * U; A[I * 2, 8] := U;
    A[I * 2 + 1, 0] := 0; A[I * 2 + 1, 1] := 0; A[I * 2 + 1, 2] := 0;
    A[I * 2 + 1, 3] := X; A[I * 2 + 1, 4] := Y; A[I * 2 + 1, 5] := 1;
    A[I * 2 + 1, 6] := -X * V; A[I * 2 + 1, 7] := -Y * V; A[I * 2 + 1, 8] := V;
  end;
  (* Gauss-Jordan with partial pivoting *)
  for K := 0 to 7 do
  begin
    P := K;
    for I := K + 1 to 7 do
      if Abs(A[I, K]) > Abs(A[P, K]) then P := I;
    if Abs(A[P, K]) < 1E-12 then Exit(False);
    if P <> K then
      for J := 0 to 8 do
      begin
        T := A[K, J]; A[K, J] := A[P, J]; A[P, J] := T;
      end;
    F := A[K, K];
    for J := K to 8 do A[K, J] := A[K, J] / F;
    for I := 0 to 7 do
      if (I <> K) and (A[I, K] <> 0) then
      begin
        F := A[I, K];
        for J := K to 8 do A[I, J] := A[I, J] - F * A[K, J];
      end;
  end;
  for I := 0 to 7 do H.M[I] := A[I, 8];
  H.M[8] := 1;
  Result := True;
end;

function InvertHomography(const H: THomography; out Inv: THomography): Boolean;
var
  M: array[0..8] of Double;
  Det: Double;
  I: Integer;
begin
  for I := 0 to 8 do M[I] := H.M[I];
  Det := M[0] * (M[4] * M[8] - M[5] * M[7])
       - M[1] * (M[3] * M[8] - M[5] * M[6])
       + M[2] * (M[3] * M[7] - M[4] * M[6]);
  if Abs(Det) < 1E-15 then
  begin
    FillChar(Inv, SizeOf(Inv), 0);
    Exit(False);
  end;
  Inv.M[0] := (M[4] * M[8] - M[5] * M[7]) / Det;
  Inv.M[1] := (M[2] * M[7] - M[1] * M[8]) / Det;
  Inv.M[2] := (M[1] * M[5] - M[2] * M[4]) / Det;
  Inv.M[3] := (M[5] * M[6] - M[3] * M[8]) / Det;
  Inv.M[4] := (M[0] * M[8] - M[2] * M[6]) / Det;
  Inv.M[5] := (M[2] * M[3] - M[0] * M[5]) / Det;
  Inv.M[6] := (M[3] * M[7] - M[4] * M[6]) / Det;
  Inv.M[7] := (M[1] * M[6] - M[0] * M[7]) / Det;
  Inv.M[8] := (M[0] * M[4] - M[1] * M[3]) / Det;
  Result := True;
end;

function ApplyHomography(const H: THomography; X, Y: Double): TFPoint;
var
  W: Double;
begin
  W := H.M[6] * X + H.M[7] * Y + H.M[8];
  if Abs(W) < 1E-15 then W := 1E-15;
  Result.X := (H.M[0] * X + H.M[1] * Y + H.M[2]) / W;
  Result.Y := (H.M[3] * X + H.M[4] * Y + H.M[5]) / W;
end;

function QuadIsConvex(const Q: TWarpQuad): Boolean;
var
  I, Pos, Neg: Integer;
  C: Double;
  A, B, D: TFPoint;
begin
  Pos := 0; Neg := 0;
  for I := 0 to 3 do
  begin
    A := Q[I]; B := Q[(I + 1) and 3]; D := Q[(I + 2) and 3];
    C := (B.X - A.X) * (D.Y - B.Y) - (B.Y - A.Y) * (D.X - B.X);
    if C > 1E-9 then Inc(Pos)
    else if C < -1E-9 then Inc(Neg);
  end;
  Result := ((Pos = 4) or (Neg = 4));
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

function PerspectiveWarp(Src: TRaster; SrcLeft, SrcTop: Integer; const Corners: TWarpQuad;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster;
var
  W, H, BL, BT, BR, BB, NW, NH, OX, OY: Integer;
  SrcQ: TWarpQuad;
  Fwd, Inv: THomography;
  Pl: TPlane;
  X, Y, NumX, NumY, Den, SX, SY, GXx, GXy, GYx, GYy, GX, GY, Cov, DenSign, DenC: Double;
  C: TFPoint;
  D: PPixel;
begin
  NewLeft := SrcLeft;
  NewTop := SrcTop;
  W := Src.Width; H := Src.Height;
  if (W = 0) or (H = 0) or not QuadBounds(Corners, BL, BT, BR, BB) then
    Exit(TRaster.Create(0, 0));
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
    Exit(TRaster.Create(0, 0));
  NW := BR - BL; NH := BB - BT;
  NewLeft := BL; NewTop := BT;
  (* the sign of the projective denominator inside the quad *)
  C.X := (Corners[0].X + Corners[1].X + Corners[2].X + Corners[3].X) / 4;
  C.Y := (Corners[0].Y + Corners[1].Y + Corners[2].Y + Corners[3].Y) / 4;
  DenC := Inv.M[6] * C.X + Inv.M[7] * C.Y + Inv.M[8];
  if DenC < 0 then DenSign := -1 else DenSign := 1;
  Pl := MakePlane(Src);
  Result := TRaster.Create(NW, NH);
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

procedure PerspectiveObject(Obj: TImgObject; const Corners: TWarpQuad; Quality: TResampleQuality);
var
  R: TRaster;
  NL, NT: Integer;
begin
  R := PerspectiveWarp(Obj.Raster, Obj.Left, Obj.Top, Corners, Quality, NL, NT);
  if (R.Width = 0) or (R.Height = 0) then
  begin
    R.Free;
    Exit;
  end;
  Obj.Raster.Free;
  Obj.Raster := R;
  Obj.Left := NL;
  Obj.Top := NT;
end;

(* ---------- skew ---------- *)

function SkewQuad(L, T, R, B: Single; AngleXDeg, AngleYDeg: Single): TWarpQuad;
var
  CX, CY, TX, TY: Double;
  I: Integer;
  P: TFPoint;
begin
  AngleXDeg := EnsureRange(AngleXDeg, -85, 85);
  AngleYDeg := EnsureRange(AngleYDeg, -85, 85);
  TX := Tan(AngleXDeg * Pi / 180);
  TY := Tan(AngleYDeg * Pi / 180);
  CX := (L + R) / 2;
  CY := (T + B) / 2;
  Result := RectQuad(L, T, R, B);
  for I := 0 to 3 do
  begin
    P := Result[I];
    Result[I].X := P.X + TX * (P.Y - CY);
    Result[I].Y := P.Y + TY * (P.X - CX);
  end;
end;

function SkewRaster(Src: TRaster; SrcLeft, SrcTop: Integer; AngleXDeg, AngleYDeg: Single;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster;
begin
  Result := PerspectiveWarp(Src, SrcLeft, SrcTop,
    SkewQuad(SrcLeft, SrcTop, SrcLeft + Src.Width, SrcTop + Src.Height, AngleXDeg, AngleYDeg),
    Quality, NewLeft, NewTop);
end;

procedure SkewObject(Obj: TImgObject; AngleXDeg, AngleYDeg: Single; Quality: TResampleQuality);
begin
  PerspectiveObject(Obj, SkewQuad(Obj.Left, Obj.Top, Obj.Left + Obj.Raster.Width,
    Obj.Top + Obj.Raster.Height, AngleXDeg, AngleYDeg), Quality);
end;

(* ---------- mesh ---------- *)

function MakeMesh(W, H, Cols, Rows: Integer): TWarpMesh;
var
  I, J: Integer;
begin
  Result.Cols := Max(1, Cols);
  Result.Rows := Max(1, Rows);
  Result.Width := W;
  Result.Height := H;
  Result.Pts := nil;
  SetLength(Result.Pts, (Result.Cols + 1) * (Result.Rows + 1));
  for J := 0 to Result.Rows do
    for I := 0 to Result.Cols do
      Result.Pts[J * (Result.Cols + 1) + I] := MeshRestPoint(Result, I, J);
end;

function MeshRestPoint(const Mesh: TWarpMesh; I, J: Integer): TFPoint;
begin
  Result.X := I * Mesh.Width / Mesh.Cols;
  Result.Y := J * Mesh.Height / Mesh.Rows;
end;

function MeshPoint(const Mesh: TWarpMesh; I, J: Integer): TFPoint;
begin
  Result := Mesh.Pts[J * (Mesh.Cols + 1) + I];
end;

procedure SetMeshPoint(var Mesh: TWarpMesh; I, J: Integer; const P: TFPoint);
begin
  Mesh.Pts[J * (Mesh.Cols + 1) + I] := P;
end;

function MeshIsIdentity(const Mesh: TWarpMesh): Boolean;
var
  I, J: Integer;
  P, Q: TFPoint;
begin
  for J := 0 to Mesh.Rows do
    for I := 0 to Mesh.Cols do
    begin
      P := MeshPoint(Mesh, I, J);
      Q := MeshRestPoint(Mesh, I, J);
      if (Abs(P.X - Q.X) > 1E-4) or (Abs(P.Y - Q.Y) > 1E-4) then Exit(False);
    end;
  Result := True;
end;

function ScaleMesh(const Mesh: TWarpMesh; S: Single; NewW, NewH: Integer): TWarpMesh;
var
  I: Integer;
begin
  Result.Cols := Mesh.Cols;
  Result.Rows := Mesh.Rows;
  Result.Width := NewW;
  Result.Height := NewH;
  Result.Pts := nil;
  SetLength(Result.Pts, Length(Mesh.Pts));
  for I := 0 to High(Mesh.Pts) do
  begin
    Result.Pts[I].X := Mesh.Pts[I].X * S;
    Result.Pts[I].Y := Mesh.Pts[I].Y * S;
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

function MeshWarp(Src: TRaster; const Mesh: TWarpMesh; Quality: TResampleQuality;
  out OffX, OffY: Integer): TRaster;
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
    Exit(TRaster.Create(0, 0));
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
    Exit(TRaster.Create(0, 0));
  Pl := MakePlane(Src);
  Result := TRaster.Create(NW, NH);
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

procedure MeshWarpObject(Obj: TImgObject; const Mesh: TWarpMesh; Quality: TResampleQuality);
var
  R: TRaster;
  OX, OY: Integer;
begin
  R := MeshWarp(Obj.Raster, Mesh, Quality, OX, OY);
  if (R.Width = 0) or (R.Height = 0) then
  begin
    R.Free;
    Exit;
  end;
  Obj.Raster.Free;
  Obj.Raster := R;
  Obj.Left := Obj.Left + OX;
  Obj.Top := Obj.Top + OY;
end;

(* ---------- lens ---------- *)

function LensCorrect(Src: TRaster; K1, K2, Scale: Single; Quality: TResampleQuality): TRaster;
var
  W, H, OX, OY: Integer;
  CX, CY, Norm, DX, DY, R2, F, SX, SY, G, Cov: Double;
  Pl: TPlane;
  D: PPixel;
begin
  W := Src.Width; H := Src.Height;
  if (W = 0) or (H = 0) or ((K1 = 0) and (K2 = 0) and (Abs(Scale - 1) < 1E-6)) then
    Exit(Src.Clone);
  if Scale < 0.05 then Scale := 0.05;
  Pl := MakePlane(Src);
  Result := TRaster.Create(W, H);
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
        D^ := clTransparentPx;
      Inc(D);
    end;
  end;
end;

procedure LensCorrectObject(Obj: TImgObject; K1, K2, Scale: Single; Quality: TResampleQuality);
var
  R: TRaster;
begin
  R := LensCorrect(Obj.Raster, K1, K2, Scale, Quality);
  Obj.Raster.Free;
  Obj.Raster := R;
end;

(* ---------- straighten ---------- *)

function StraightenCropRect(W, H: Integer; AngleDeg: Single): TIntRect;
var
  SA, CA, Long, Short, X, WR, HR, C2: Double;
  WideFirst: Boolean;
  RW, RH, L, T: Integer;
begin
  if (W <= 0) or (H <= 0) then Exit(IntRect(0, 0, 0, 0));
  SA := Abs(Sin(AngleDeg * Pi / 180));
  CA := Abs(Cos(AngleDeg * Pi / 180));
  if SA < 1E-9 then Exit(IntRect(0, 0, W, H));
  WideFirst := W >= H;
  if WideFirst then begin Long := W; Short := H; end
  else begin Long := H; Short := W; end;
  if (Short <= 2 * SA * CA * Long) or (Abs(SA - CA) < 1E-10) then
  begin
    X := 0.5 * Short;
    if WideFirst then begin WR := X / SA; HR := X / CA; end
    else begin WR := X / CA; HR := X / SA; end;
  end
  else
  begin
    C2 := CA * CA - SA * SA;
    WR := (W * CA - H * SA) / C2;
    HR := (H * CA - W * SA) / C2;
  end;
  (* one pixel safety margin for the antialiased edge *)
  RW := Max(1, Min(W, Floor(WR) - 2));
  RH := Max(1, Min(H, Floor(HR) - 2));
  L := (W - RW) div 2;
  T := (H - RH) div 2;
  Result := IntRect(L, T, L + RW, T + RH);
end;

function StraightenRaster(Src: TRaster; AngleDeg: Single; AutoCrop: Boolean;
  Quality: TResampleQuality): TRaster;
var
  T: TObjTransform;
  R: TRaster;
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
    Result := TRaster.Create(RectWidth(CR), RectHeight(CR));
    Result.CopyRect(R, IntRect(0, 0, R.Width, R.Height), NL - CR.Left, NT - CR.Top);
  finally
    R.Free;
  end;
end;

procedure StraightenDocument(Doc: TImgDocument; AngleDeg: Single; AutoCrop: Boolean;
  Quality: TResampleQuality);
var
  T: TObjTransform;
  I, NL, NT, X, Y: Integer;
  Obj: TImgObject;
  R, MR, Clip: TRaster;
  CR: TIntRect;
  MP: PByte;
begin
  if Abs(AngleDeg) < 1E-6 then Exit;
  T := IdentityTransform(Doc.Width / 2, Doc.Height / 2);
  T.Angle := AngleDeg;
  Doc.BeginUpdate;
  try
    for I := 0 to Doc.Count - 1 do
    begin
      Obj := Doc[I];
      R := TransformRaster(Obj.Raster, Obj.Left, Obj.Top, T, Quality, NL, NT);
      if I = 0 then
      begin
        Clip := TRaster.Create(Doc.Width, Doc.Height);
        Clip.CopyRect(R, IntRect(0, 0, R.Width, R.Height), NL, NT);
        R.Free;
        R := Clip;
        NL := 0; NT := 0;
      end;
      Obj.Raster.Free;
      Obj.Raster := R;
      Obj.Left := NL;
      Obj.Top := NT;
    end;
    if Doc.HasSelection then
    begin
      MR := TRaster.Create(Doc.Width, Doc.Height);
      try
        for Y := 0 to Doc.Height - 1 do
        begin
          MP := Doc.Mask.RowPtr(Y);
          for X := 0 to Doc.Width - 1 do
          begin
            MR.PixelPtr(X, Y)^ := MakePixel(255, 255, 255, MP^);
            Inc(MP);
          end;
        end;
        R := TransformRaster(MR, 0, 0, T, rqBilinear, NL, NT);
        try
          Doc.Mask.Clear;
          for Y := 0 to Doc.Height - 1 do
          begin
            MP := Doc.Mask.RowPtr(Y);
            for X := 0 to Doc.Width - 1 do
            begin
              if R.InBounds(X - NL, Y - NT) then MP^ := R.PixelPtr(X - NL, Y - NT)^.A;
              Inc(MP);
            end;
          end;
        finally
          R.Free;
        end;
      finally
        MR.Free;
      end;
    end;
    if AutoCrop then
    begin
      CR := StraightenCropRect(Doc.Width, Doc.Height, AngleDeg);
      Doc.CropTo(CR);
    end;
  finally
    Doc.EndUpdate;
  end;
  Doc.Changed;
end;

(* ---------- red-eye ---------- *)

function RedEyeWeight(const P: TPixel; Threshold: Single): Single;
var
  Red: Integer;
begin
  Red := Integer(P.R) - Max(P.G, P.B);
  Result := (Red - Threshold) / 40;
  if Result < 0 then Result := 0
  else if Result > 1 then Result := 1;
  (* very dark pixels carry little colour: fade them in gently *)
  if P.R < 50 then Result := Result * P.R / 50;
end;

function RemoveRedEye(R: TRaster; const Area: TIntRect; Mask: TMask; MaskOffX, MaskOffY: Integer;
  Strength, Threshold: Single): Integer;
var
  A: TIntRect;
  AW, AH, X, Y, I, J, N: Integer;
  Wt, Blur: array of Single;
  CX, CY, RX, RY, E, S, WV, Target, Dark: Single;
  P: PPixel;
  MX, MY: Integer;
  NR, NG, NB: Single;
begin
  Result := 0;
  A := IntersectIntRect(Area, R.BoundsRect);
  if RectIsEmpty(A) or (Strength <= 0) then Exit;
  if Strength > 1 then Strength := 1;
  AW := RectWidth(A); AH := RectHeight(A);
  SetLength(Wt, AW * AH);
  SetLength(Blur, AW * AH);
  CX := (Area.Left + Area.Right) / 2;
  CY := (Area.Top + Area.Bottom) / 2;
  RX := Max(1, RectWidth(Area)) / 2 * 1.1;
  RY := Max(1, RectHeight(Area)) / 2 * 1.1;
  for Y := 0 to AH - 1 do
    for X := 0 to AW - 1 do
    begin
      P := R.PixelPtr(A.Left + X, A.Top + Y);
      WV := RedEyeWeight(P^, Threshold);
      if WV > 0 then
      begin
        if Mask <> nil then
        begin
          MX := A.Left + X + MaskOffX;
          MY := A.Top + Y + MaskOffY;
          if (MX >= 0) and (MY >= 0) and (MX < Mask.Width) and (MY < Mask.Height) then
            WV := WV * Mask[MX, MY] / 255
          else
            WV := 0;
        end
        else
        begin
          E := Sqr((A.Left + X + 0.5 - CX) / RX) + Sqr((A.Top + Y + 0.5 - CY) / RY);
          (* full effect inside 0.75, fading out to the ellipse *)
          if E >= 1 then WV := 0
          else if E > 0.75 then WV := WV * (1 - (E - 0.75) / 0.25);
        end;
      end;
      Wt[Y * AW + X] := WV;
    end;
  (* 3x3 smoothing of the weight map: soft, speckle-free transitions; it
     never spreads the effect onto non-red pixels by more than half *)
  for Y := 0 to AH - 1 do
    for X := 0 to AW - 1 do
    begin
      S := 0; N := 0;
      for J := Max(0, Y - 1) to Min(AH - 1, Y + 1) do
        for I := Max(0, X - 1) to Min(AW - 1, X + 1) do
        begin
          S := S + Wt[J * AW + I];
          Inc(N);
        end;
      Blur[Y * AW + X] := Max(Wt[Y * AW + X], S / N * 0.5 + Wt[Y * AW + X] * 0.5);
      if Wt[Y * AW + X] = 0 then Blur[Y * AW + X] := Min(Blur[Y * AW + X], 0.5 * S / N);
    end;
  for Y := 0 to AH - 1 do
  begin
    P := R.PixelPtr(A.Left, A.Top + Y);
    for X := 0 to AW - 1 do
    begin
      WV := Blur[Y * AW + X] * Strength;
      if WV > 0.001 then
      begin
        (* replace red by the mean of the other channels (a neutral pupil)
           and darken a little, more for brighter pixels *)
        Target := (P^.G + P^.B) / 2;
        Dark := 1 - 0.25 * WV;
        NR := (P^.R + (Target - P^.R) * WV) * Dark;
        NG := P^.G * Dark;
        NB := P^.B * Dark;
        P^.R := ClampF255(NR);
        P^.G := ClampF255(NG);
        P^.B := ClampF255(NB);
        Inc(Result);
      end;
      Inc(P);
    end;
  end;
end;

end.
