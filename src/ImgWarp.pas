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

uses
  ImgHiBit, ImgHiFx; (* hifx: Straighten keeps 16 bits in a 16-bit document *)

(* The resampling kernels (perspective, mesh, lens, straighten) live in
   ImgWarpBody.inc, written once against the TFx* names below; this unit
   compiles them for 8 bits per channel and ImgHiFx compiles the same
   source for 16 bits (TRaster16). *)
type
  TFxRaster = TRaster;
  TFxPixel = TPixel;
  PFxPixel = PPixel;

const
  FXMAX = 255;
  FXS = 1;
  FxTransparent: TPixel = (B: 0; G: 0; R: 0; A: 0);

{$I ImgWarpBody.inc}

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

procedure StraightenDocument(Doc: TImgDocument; AngleDeg: Single; AutoCrop: Boolean;
  Quality: TResampleQuality);
var
  T: TObjTransform;
  I, NL, NT, X, Y: Integer;
  Obj: TImgObject;
  R, MR, Clip: TRaster;
  CR: TIntRect;
  MP: PByte;
  Hi, R16, Clip16: TRaster16;
begin
  if Abs(AngleDeg) < 1E-6 then Exit;
  T := IdentityTransform(Doc.Width / 2, Doc.Height / 2);
  T.Angle := AngleDeg;
  if HiDocIs16(Doc) then Doc.SyncHi; (* hifx *)
  Doc.BeginUpdate;
  try
    for I := 0 to Doc.Count - 1 do
    begin
      Obj := Doc[I];
      (* hifx: an object with 16-bit data is resampled at 16 bits, its proxy
         is the rounding of the result *)
      if HiDocIs16(Doc) then Hi := ObjHi(Obj) else Hi := nil;
      if Hi <> nil then
      begin
        R16 := TransformRaster16(Hi, Obj.Left, Obj.Top, T, Quality, NL, NT);
        if I = 0 then
        begin
          Clip16 := TRaster16.Create(Doc.Width, Doc.Height);
          Clip16.CopyRect(R16, IntRect(0, 0, R16.Width, R16.Height), NL, NT);
          R16.Free;
          R16 := Clip16;
          NL := 0; NT := 0;
        end;
        Hi.Assign(R16);
        R16.Free;
        Obj.Left := NL;
        Obj.Top := NT;
        HiUpdateProxy(Obj);
        Continue;
      end;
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
