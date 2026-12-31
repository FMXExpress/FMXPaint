unit ImgSmartResample;

(*
  FMXPaint - a smart object's picture resampled through any placement
  (smart15 workstream).

  ImgSmartPlace (smart13) filters an UPRIGHT reduction (two separable
  passes with a cubic widened by the scale). This unit does the same for
  a placement turned, skewed or in perspective, and for warps: every
  output pixel reads the picture over its own footprint.

  The method is a clamped elliptical footprint (in the spirit of Heckbert's
  EWA, "Fundamentals of Texture Mapping and Image Warping", 1989): at the
  output pixel's centre the inverse map (output -> picture) has the
  Jacobian J (picture pixels per output pixel). J is split by its singular
  value decomposition, J = R(phi) diag(s1, s2) R(theta); a singular value
  below 1 (an enlargement along that axis) is raised to 1, so the
  footprint is never smaller than a picture pixel; J' is the clamped
  matrix. A picture pixel at offset d (picture pixels, from the sampling
  point) then lies at u = J'^-1 d in OUTPUT pixel units, and weighs
    k(u.x) * k(u.y)
  where k is the same cubic as the upright reduction,
    k(t) = (a + 2)|t|^3 - (a + 3)|t|^2 + 1        |t| < 1
         = a|t|^3 - 5a|t|^2 + 8a|t| - 4a          1 <= |t| < 2,
  along an output axis that is reduced (|J' column| > 1), and the
  enlargement kernel along one that is not. For an upright placement J'
  is diagonal and this is exactly ImgSmartPlace's filter; for a turn by
  any angle at one scale it is that filter turned with the output grid.
  When nothing is reduced (both singular values <= 1) the picture is
  interpolated in its own axes (bilinear, or the enlargement cubic).
  Weights are normalised; taps past the picture repeat its edge pixel;
  the output pixel's alpha is scaled by the part of its footprint that
  lies on the picture (as ImgWarp's perspective warp does).

  Very strong reductions read a 2x box-reduced copy of the picture
  (premultiplied), as many halvings as keep the smaller singular value at
  4 or more on it, so a footprint never needs more than a few hundred
  taps.

  The constants are FITTED on Photoshop-made files (Photoshop publishes
  no formula; mean / max-channel difference against the pixels Photoshop
  stored, premultiplied):
    SmartXformA = 0 (turns and perspective; -0.5 .. -1.6 were no better,
      the kernel's shape matters little);
    SmartXformShift = 0.25: Photoshop's turned / perspective REDUCTIONS
      sit about a quarter of an output pixel right and down of the exact
      mapping (PhotoshopAPI smart_objects_transformed.psd, ag-psd werps
      distort / perspective); a 1:1 turn (patchy
      photoshop-reset-transform.psd) matches the exact edges unshifted,
      so 1:1 and enlargements are not shifted. Not explained, only
      measured;
    SmartEnlargeA = -0.5 (Photoshop's "Bicubic Automatic" enlarges with a
      smoother cubic than bilinear: 18 upright enlargements, mean 2.35 ->
      2.16; two files got worse);
    warps (SmartResampleGrid): no shift (0.25 / 0.125 were worse).
  Edges: exact pixel-square coverage of the placed quad
  (Sutherland-Hodgman clipping); for grids a 1.5 pixel ring outside the
  picture's edge, each pixel covered by its distance to the edge line.
  Sources: Heckbert (above); the warp order (control points placed by
  Trnf first, the Bezier patch evaluated after) from PhotoshopAPI
  (EmilDohne/PhotoshopAPI, BSD-3-Clause: SmartObjectWarp.cpp, read, not
  copied). Tests: tests/TestSmart15.dpr.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgWarp;

var
  (* False: turned / perspective placements are sampled as before
     (bilinear at the pixel centre), for comparisons *)
  SmartXformEnabled: Boolean = True;
  (* the reduction cubic's a for turned / perspective placements *)
  SmartXformA: Double = 0;
  (* > 0: the reduction kernel is a tent of this radius (output pixels) *)
  SmartXformTent: Double = 0;
  (* the enlargement kernel: 0 = tent (bilinear), < 0 = a cubic with this a *)
  SmartEnlargeA: Double = -0.5;
  (* True: an edge pixel's alpha is the share of its square inside the
     placed quad (exact); False: the footprint estimate *)
  SmartXformAreaEdge: Boolean = True;
  (* a turned / perspective REDUCTION is drawn moved right and down by this
     many output pixels (fitted, see the unit's header) *)
  SmartXformShift: Double = 0.25;
  (* the same for warps drawn through SmartResampleGrid *)
  SmartWarpShift: Double = 0;

type
  TSmartFPix = record
    R, G, B, A: Single; (* premultiplied, 0..255 *)
  end;
  TSmartFPixArray = array of TSmartFPix;

  TSmartLevel = record
    W, H: Integer;
    P: TSmartFPixArray;
  end;
  TSmartLevels = array of TSmartLevel;

  (* a picture, premultiplied, with its 2x reductions made on demand *)
  TSmartPlane = class
  private
    FLevels: TSmartLevels;
    procedure AddLevel;
  public
    constructor Create(Src: TRaster);
    function Level(K: Integer): Integer; (* the level actually there (<= K) *)
    property Levels: TSmartLevels read FLevels;
  end;

(* the picture's premultiplied colour over the footprint at (SX, SY)
   (picture pixels; pixel I spans [I, I + 1]) with the Jacobian
   (JXx = dSX/dX, JXy = dSX/dY, JYx = dSY/dX, JYy = dSY/dY) *)
function SmartFootSample(Pl: TSmartPlane; SX, SY, JXx, JXy, JYx, JYy: Double): TSmartFPix;

(* the share of the output pixel's footprint on the picture (0..1) *)
function SmartFootCover(Pl: TSmartPlane; SX, SY, JXx, JXy, JYx, JYy: Double): Double;

(* a premultiplied sample stored into a straight-alpha pixel *)
procedure SmartStorePix(var D: TPixel; const S: TSmartFPix; Cov: Double);

(* Src drawn onto any quad Q (document coordinates of the picture's TL,
   TR, BR, BL) through its homography, each output pixel filtered over its
   footprint; nil when Q is degenerate. *)
function SmartResampleQuad(Src: TRaster; const QIn: TWarpQuad; out ALeft, ATop: Integer): TRaster;

type
  TSmartGridPoints = array of TFPoint;

(* Src drawn through a grid of (NX + 1) x (NY + 1) points, row by row: point
   (I, J) is where the picture's point (I PW / NX, J PH / NY) lands
   (document coordinates). Each grid cell is drawn as two triangles, every
   output pixel filtered over its footprint (the triangle's affine map);
   the outer edge is antialiased from a thin ring of cells extrapolated
   outside the picture. Where the grid folds, the cell drawn first (row by
   row from the top) wins. nil when the grid is degenerate. *)
function SmartResampleGrid(Src: TRaster; const G: TSmartGridPoints; NX, NY: Integer;
  out ALeft, ATop: Integer): TRaster;

(* True when Q is an upright, unmirrored rectangle *)
function SmartQuadUpright(const Q: TWarpQuad): Boolean;

(* the smart object's placement when it is not an upright reduction
   (ImgSmartPlace handles those): turned, skewed or in perspective, or an
   upright enlargement when SmartEnlargeA < 0; nil otherwise *)
function SmartPlaceXform(Src: TRaster; const Q: TWarpQuad; out ALeft, ATop: Integer): TRaster;

implementation

const
  MaxSide = 16384;
  RingOut = 1.5; (* smart15: the antialiasing ring's width, output pixels *)

function KCubic(T, A: Double): Double;
begin
  T := Abs(T);
  if T < 1 then Result := ((A + 2) * T - (A + 3)) * T * T + 1
  else if T < 2 then Result := ((A * T - 5 * A) * T + 8 * A) * T - 4 * A
  else Result := 0;
end;

function KEnl(T: Double): Double;
begin
  if SmartEnlargeA < 0 then Result := KCubic(T, SmartEnlargeA)
  else
  begin
    T := Abs(T);
    if T < 1 then Result := 1 - T else Result := 0;
  end;
end;

function KRed(T: Double): Double;
begin
  if SmartXformTent > 0 then
  begin
    T := Abs(T) / SmartXformTent;
    if T < 1 then Result := 1 - T else Result := 0;
  end
  else Result := KCubic(T, SmartXformA);
end;

function RedRadius: Double;
begin
  if SmartXformTent > 0 then Result := SmartXformTent
  else if SmartXformA = 0 then Result := 1
  else Result := 2;
end;

function EnlRadius: Double;
begin
  if SmartEnlargeA < 0 then Result := 2 else Result := 1;
end;

{ TSmartPlane }

constructor TSmartPlane.Create(Src: TRaster);
var
  I: Integer;
  S: PPixel;
  F: Single;
begin
  inherited Create;
  SetLength(FLevels, 1);
  FLevels[0].W := Src.Width;
  FLevels[0].H := Src.Height;
  SetLength(FLevels[0].P, Src.Width * Src.Height);
  if Length(FLevels[0].P) = 0 then Exit;
  S := Src.PixelPtr(0, 0);
  for I := 0 to High(FLevels[0].P) do
  begin
    F := S^.A / 255;
    FLevels[0].P[I].R := S^.R * F;
    FLevels[0].P[I].G := S^.G * F;
    FLevels[0].P[I].B := S^.B * F;
    FLevels[0].P[I].A := S^.A;
    Inc(S);
  end;
end;

procedure TSmartPlane.AddLevel;
var
  N, X, Y, W, H, SW, SH, X0, X1, Y0, Y1: Integer;
  A, B, C, D: TSmartFPix;
begin
  N := Length(FLevels);
  SW := FLevels[N - 1].W;
  SH := FLevels[N - 1].H;
  W := Max(1, (SW + 1) div 2);
  H := Max(1, (SH + 1) div 2);
  SetLength(FLevels, N + 1);
  FLevels[N].W := W;
  FLevels[N].H := H;
  SetLength(FLevels[N].P, W * H);
  for Y := 0 to H - 1 do
  begin
    Y0 := Min(SH - 1, 2 * Y);
    Y1 := Min(SH - 1, 2 * Y + 1);
    for X := 0 to W - 1 do
    begin
      X0 := Min(SW - 1, 2 * X);
      X1 := Min(SW - 1, 2 * X + 1);
      A := FLevels[N - 1].P[Y0 * SW + X0];
      B := FLevels[N - 1].P[Y0 * SW + X1];
      C := FLevels[N - 1].P[Y1 * SW + X0];
      D := FLevels[N - 1].P[Y1 * SW + X1];
      FLevels[N].P[Y * W + X].R := (A.R + B.R + C.R + D.R) * 0.25;
      FLevels[N].P[Y * W + X].G := (A.G + B.G + C.G + D.G) * 0.25;
      FLevels[N].P[Y * W + X].B := (A.B + B.B + C.B + D.B) * 0.25;
      FLevels[N].P[Y * W + X].A := (A.A + B.A + C.A + D.A) * 0.25;
    end;
  end;
end;

function TSmartPlane.Level(K: Integer): Integer;
begin
  while (Length(FLevels) <= K) and ((FLevels[High(FLevels)].W > 1) or (FLevels[High(FLevels)].H > 1)) do
    AddLevel;
  Result := Min(K, High(FLevels));
end;

(* 2 x 2 singular values of J = [[A, B], [C, D]] and the clamped matrix *)
procedure ClampJacobian(A, B, C, D: Double; out S1, S2: Double; out PA, PB, PC, PD: Double);
var
  E, F, G, H, Q, R, A1, A2, Th, Ph, T1, T2, CP, SP, CT, ST: Double;
begin
  E := (A + D) / 2;
  F := (A - D) / 2;
  G := (C + B) / 2;
  H := (C - B) / 2;
  Q := Sqrt(E * E + H * H);
  R := Sqrt(F * F + G * G);
  S1 := Q + R;
  S2 := Q - R; (* signed: negative for a mirrored map *)
  A1 := ArcTan2(G, F);
  A2 := ArcTan2(H, E);
  Th := (A2 - A1) / 2;
  Ph := (A2 + A1) / 2;
  (* J = R(Ph) diag(S1, S2) R(Th) *)
  T1 := Max(S1, 1);
  if S2 < 0 then T2 := -Max(-S2, 1) else T2 := Max(S2, 1);
  CP := Cos(Ph); SP := Sin(Ph);
  CT := Cos(Th); ST := Sin(Th);
  (* R(Ph) diag(T1, T2) = [[CP T1, -SP T2], [SP T1, CP T2]]; times R(Th) = [[CT, -ST], [ST, CT]] *)
  PA := CP * T1 * CT - SP * T2 * ST;
  PB := -CP * T1 * ST - SP * T2 * CT;
  PC := SP * T1 * CT + CP * T2 * ST;
  PD := -SP * T1 * ST + CP * T2 * CT;
  S2 := Abs(S2);
end;

function SmartFootSample(Pl: TSmartPlane; SX, SY, JXx, JXy, JYx, JYy: Double): TSmartFPix;
var
  S1, S2, PA, PB, PC, PD, Det, MA, MB, MC, MD, RX, RY, EX, EY, CX, CY: Double;
  F, DX, DY, UX, UY, W, WX, Sum: Double;
  Lv, X, Y, X0, X1, Y0, Y1, XI, YI, LW, LH, Row: Integer;
  RedX, RedY: Boolean;
  WXs: array[0..7] of Double;
  P: TSmartFPix;
  R, G, B, A: Double;
begin
  Result.R := 0; Result.G := 0; Result.B := 0; Result.A := 0;
  ClampJacobian(JXx, JXy, JYx, JYy, S1, S2, PA, PB, PC, PD);
  R := 0; G := 0; B := 0; A := 0; Sum := 0;
  if S1 <= 1 + 1E-9 then
  begin
    (* nothing reduced: interpolate in the picture's own axes *)
    LW := Pl.Levels[0].W;
    LH := Pl.Levels[0].H;
    CX := SX - 0.5;
    CY := SY - 0.5;
    RX := EnlRadius;
    X0 := Floor(CX - RX) + 1;
    X1 := Ceil(CX + RX) - 1;
    Y0 := Floor(CY - RX) + 1;
    Y1 := Ceil(CY + RX) - 1;
    if X1 - X0 > 7 then X1 := X0 + 7;
    for X := X0 to X1 do WXs[X - X0] := KEnl(X - CX);
    for Y := Y0 to Y1 do
    begin
      W := KEnl(Y - CY);
      if W = 0 then Continue;
      Row := Min(LH - 1, Max(0, Y)) * LW;
      for X := X0 to X1 do
      begin
        WX := W * WXs[X - X0];
        if WX = 0 then Continue;
        P := Pl.Levels[0].P[Row + Min(LW - 1, Max(0, X))];
        R := R + WX * P.R; G := G + WX * P.G; B := B + WX * P.B; A := A + WX * P.A;
        Sum := Sum + WX;
      end;
    end;
  end
  else
  begin
    (* a reduced copy when the footprint is very large *)
    Lv := 0;
    while (S2 / (1 shl (Lv + 1)) >= 4) and (Lv < 12) do Inc(Lv);
    if Lv > 0 then
    begin
      Lv := Pl.Level(Lv);
      F := 1 / (1 shl Lv);
      SX := SX * F; SY := SY * F;
      PA := PA * F; PB := PB * F; PC := PC * F; PD := PD * F;
    end;
    LW := Pl.Levels[Lv].W;
    LH := Pl.Levels[Lv].H;
    (* reduced along an output axis when that column of J' is longer than 1 *)
    RedX := Sqrt(PA * PA + PC * PC) > 1 + 1E-6;
    RedY := Sqrt(PB * PB + PD * PD) > 1 + 1E-6;
    if RedX then RX := RedRadius else RX := EnlRadius;
    if RedY then RY := RedRadius else RY := EnlRadius;
    Det := PA * PD - PB * PC;
    if Abs(Det) < 1E-12 then Exit;
    MA := PD / Det; MB := -PB / Det; MC := -PC / Det; MD := PA / Det;
    EX := Abs(PA) * RX + Abs(PB) * RY;
    EY := Abs(PC) * RX + Abs(PD) * RY;
    X0 := Floor(SX - EX - 0.5);
    X1 := Ceil(SX + EX - 0.5);
    Y0 := Floor(SY - EY - 0.5);
    Y1 := Ceil(SY + EY - 0.5);
    for Y := Y0 to Y1 do
    begin
      DY := Y + 0.5 - SY;
      YI := Min(LH - 1, Max(0, Y));
      Row := YI * LW;
      for X := X0 to X1 do
      begin
        DX := X + 0.5 - SX;
        UX := MA * DX + MB * DY;
        if Abs(UX) >= RX then Continue;
        UY := MC * DX + MD * DY;
        if Abs(UY) >= RY then Continue;
        if RedX then W := KRed(UX) else W := KEnl(UX);
        if W = 0 then Continue;
        if RedY then W := W * KRed(UY) else W := W * KEnl(UY);
        if W = 0 then Continue;
        XI := Min(LW - 1, Max(0, X));
        P := Pl.Levels[Lv].P[Row + XI];
        R := R + W * P.R; G := G + W * P.G; B := B + W * P.B; A := A + W * P.A;
        Sum := Sum + W;
      end;
    end;
  end;
  if Abs(Sum) < 1E-12 then
  begin
    LW := Pl.Levels[0].W;
    LH := Pl.Levels[0].H;
    XI := Min(LW - 1, Max(0, Floor(SX)));
    YI := Min(LH - 1, Max(0, Floor(SY)));
    Result := Pl.Levels[0].P[YI * LW + XI];
    Exit;
  end;
  Result.R := R / Sum;
  Result.G := G / Sum;
  Result.B := B / Sum;
  Result.A := A / Sum;
end;

function Clamp01(V: Double): Double;
begin
  if V < 0 then Result := 0 else if V > 1 then Result := 1 else Result := V;
end;

function SmartFootCover(Pl: TSmartPlane; SX, SY, JXx, JXy, JYx, JYy: Double): Double;
var
  GX, GY, DX, DY: Double;
begin
  GX := Sqrt(JXx * JXx + JXy * JXy);
  GY := Sqrt(JYx * JYx + JYy * JYy);
  if GX < 1E-9 then GX := 1E-9;
  if GY < 1E-9 then GY := 1E-9;
  DX := Min(SX, Pl.Levels[0].W - SX);
  DY := Min(SY, Pl.Levels[0].H - SY);
  Result := Clamp01(DX / GX + 0.5) * Clamp01(DY / GY + 0.5);
end;

procedure SmartStorePix(var D: TPixel; const S: TSmartFPix; Cov: Double);
var
  A, R, G, B: Double;
begin
  A := S.A;
  if A > 255 then A := 255;
  if (A * Cov < 0.5) or (Cov <= 0) then
  begin
    D := MakePixel(0, 0, 0, 0);
    Exit;
  end;
  if Cov > 1 then Cov := 1;
  R := S.R; G := S.G; B := S.B;
  if R < 0 then R := 0 else if R > A then R := A;
  if G < 0 then G := 0 else if G > A then G := A;
  if B < 0 then B := 0 else if B > A then B := A;
  D.R := Byte(Min(255, Round(R * 255 / A)));
  D.G := Byte(Min(255, Round(G * 255 / A)));
  D.B := Byte(Min(255, Round(B * 255 / A)));
  D.A := Byte(Min(255, Round(A * Cov)));
end;

function SmartQuadUpright(const Q: TWarpQuad): Boolean;
const
  Eps = 1E-4;
begin
  Result := (Abs(Q[1].Y - Q[0].Y) <= Eps) and (Abs(Q[3].X - Q[0].X) <= Eps) and
    (Abs(Q[1].X - Q[2].X) <= Eps) and (Abs(Q[3].Y - Q[2].Y) <= Eps) and
    (Q[2].X > Q[0].X + Eps) and (Q[2].Y > Q[0].Y + Eps);
end;

(* the area of the unit pixel square at (PX, PY) inside the convex polygon
   Q (clipped against the square's four sides, Sutherland-Hodgman) *)
function QuadPixelArea(const Q: TWarpQuad; PX, PY: Double): Double;
type
  TPolyBuf = array[0..15] of TFPoint;
var
  A, B: TPolyBuf;
  NA, NB, I, Side: Integer;
  P, C: TFPoint;
  DP, DC, T, Ar: Double;
  function Dist(const Pt: TFPoint; S: Integer): Double;
  begin
    case S of
      0: Dist := Pt.X - PX;         (* inside when >= 0 *)
      1: Dist := PX + 1 - Pt.X;
      2: Dist := Pt.Y - PY;
    else
      Dist := PY + 1 - Pt.Y;
    end;
  end;
begin
  for I := 0 to 3 do A[I] := Q[I];
  NA := 4;
  for Side := 0 to 3 do
  begin
    NB := 0;
    for I := 0 to NA - 1 do
    begin
      C := A[I];
      P := A[(I + NA - 1) mod NA];
      DC := Dist(C, Side);
      DP := Dist(P, Side);
      if DC >= 0 then
      begin
        if DP < 0 then
        begin
          T := DP / (DP - DC);
          B[NB] := FPoint(P.X + (C.X - P.X) * T, P.Y + (C.Y - P.Y) * T);
          Inc(NB);
        end;
        B[NB] := C;
        Inc(NB);
      end
      else if DP >= 0 then
      begin
        T := DP / (DP - DC);
        B[NB] := FPoint(P.X + (C.X - P.X) * T, P.Y + (C.Y - P.Y) * T);
        Inc(NB);
      end;
    end;
    A := B;
    NA := NB;
    if NA < 3 then Exit(0);
  end;
  Ar := 0;
  for I := 0 to NA - 1 do
    Ar := Ar + A[I].X * A[(I + 1) mod NA].Y - A[(I + 1) mod NA].X * A[I].Y;
  Result := Min(1.0, Abs(Ar) / 2);
end;

(* True when the inverse map Inv reduces the picture at Q's centre *)
function ReducedAt(const Inv: THomography; const Q: TWarpQuad): Boolean;
var
  X, Y, Den, SX, SY, S1, S2, PA, PB, PC, PD: Double;
begin
  X := (Q[0].X + Q[1].X + Q[2].X + Q[3].X) / 4;
  Y := (Q[0].Y + Q[1].Y + Q[2].Y + Q[3].Y) / 4;
  Den := Inv.M[6] * X + Inv.M[7] * Y + Inv.M[8];
  if Abs(Den) < 1E-12 then Exit(False);
  SX := (Inv.M[0] * X + Inv.M[1] * Y + Inv.M[2]) / Den;
  SY := (Inv.M[3] * X + Inv.M[4] * Y + Inv.M[5]) / Den;
  ClampJacobian((Inv.M[0] - SX * Inv.M[6]) / Den, (Inv.M[1] - SX * Inv.M[7]) / Den,
    (Inv.M[3] - SY * Inv.M[6]) / Den, (Inv.M[4] - SY * Inv.M[7]) / Den, S1, S2, PA, PB, PC, PD);
  Result := S1 > 1 + 1E-3;
end;

function SmartResampleQuad(Src: TRaster; const QIn: TWarpQuad; out ALeft, ATop: Integer): TRaster;
var
  Q: TWarpQuad;
  Fwd, Inv: THomography;
  Pl: TSmartPlane;
  MinX, MinY, MaxX, MaxY, X, Y, Den, DenC, DenSign, NumX, NumY, SX, SY, Cov: Double;
  JXx, JXy, JYx, JYy: Double;
  I, W, H, OX, OY: Integer;
  D: PPixel;
  Convex: Boolean;
begin
  Result := nil;
  ALeft := 0;
  ATop := 0;
  if (Src = nil) or (Src.Width <= 0) or (Src.Height <= 0) then Exit;
  Q := QIn;
  Convex := QuadIsConvex(Q);
  if not ComputeHomography(RectQuad(0, 0, Src.Width, Src.Height), Q, Fwd) or
    not InvertHomography(Fwd, Inv) then Exit;
  (* a reduction is drawn moved by SmartXformShift (see there) *)
  Q := QIn;
  if (SmartXformShift <> 0) and ReducedAt(Inv, Q) then
  begin
    for I := 0 to 3 do
    begin
      Q[I].X := Q[I].X + SmartXformShift;
      Q[I].Y := Q[I].Y + SmartXformShift;
    end;
    if not ComputeHomography(RectQuad(0, 0, Src.Width, Src.Height), Q, Fwd) or
      not InvertHomography(Fwd, Inv) then Exit;
  end;
  MinX := Q[0].X; MaxX := Q[0].X; MinY := Q[0].Y; MaxY := Q[0].Y;
  for I := 1 to 3 do
  begin
    MinX := Min(MinX, Q[I].X); MaxX := Max(MaxX, Q[I].X);
    MinY := Min(MinY, Q[I].Y); MaxY := Max(MaxY, Q[I].Y);
  end;
  ALeft := Floor(MinX + 1E-6);
  ATop := Floor(MinY + 1E-6);
  W := Ceil(MaxX - 1E-6) - ALeft;
  H := Ceil(MaxY - 1E-6) - ATop;
  if (W <= 0) or (H <= 0) or (W > MaxSide) or (H > MaxSide) then Exit;
  X := (Q[0].X + Q[1].X + Q[2].X + Q[3].X) / 4;
  Y := (Q[0].Y + Q[1].Y + Q[2].Y + Q[3].Y) / 4;
  DenC := Inv.M[6] * X + Inv.M[7] * Y + Inv.M[8];
  if DenC < 0 then DenSign := -1 else DenSign := 1;
  Pl := TSmartPlane.Create(Src);
  try
    Result := TRaster.Create(W, H);
    Result.Clear(MakePixel(0, 0, 0, 0));
    for OY := 0 to H - 1 do
    begin
      D := Result.PixelPtr(0, OY);
      Y := ATop + OY + 0.5;
      for OX := 0 to W - 1 do
      begin
        X := ALeft + OX + 0.5;
        Den := Inv.M[6] * X + Inv.M[7] * Y + Inv.M[8];
        if Den * DenSign > 1E-12 then
        begin
          NumX := Inv.M[0] * X + Inv.M[1] * Y + Inv.M[2];
          NumY := Inv.M[3] * X + Inv.M[4] * Y + Inv.M[5];
          SX := NumX / Den;
          SY := NumY / Den;
          JXx := (Inv.M[0] - SX * Inv.M[6]) / Den;
          JXy := (Inv.M[1] - SX * Inv.M[7]) / Den;
          JYx := (Inv.M[3] - SY * Inv.M[6]) / Den;
          JYy := (Inv.M[4] - SY * Inv.M[7]) / Den;
          if SmartXformAreaEdge and Convex then
            Cov := QuadPixelArea(Q, ALeft + OX, ATop + OY)
          else
            Cov := SmartFootCover(Pl, SX, SY, JXx, JXy, JYx, JYy);
          if Cov > 0 then
            SmartStorePix(D^, SmartFootSample(Pl, SX, SY, JXx, JXy, JYx, JYy), Cov);
        end;
        Inc(D);
      end;
    end;
  finally
    Pl.Free;
  end;
end;

type
  TGridVert = record
    X, Y, U, V: Double; (* document, picture *)
  end;
  TGridVerts = array of TGridVert;

function SmartResampleGrid(Src: TRaster; const G: TSmartGridPoints; NX, NY: Integer;
  out ALeft, ATop: Integer): TRaster;
var
  V: TGridVerts;
  Done: array of Boolean;
  Pl: TSmartPlane;
  MW, MH, I, J, K, W, H, X0, Y0, X1, Y1: Integer;
  MinX, MinY, MaxX, MaxY, PW, PH: Double;
  T: TRaster;

  function Idx(I, J: Integer): Integer;
  begin
    Idx := (J + 1) * (NX + 3) + I + 1;
  end;

  (* the ring point beyond Edge: RingOut output pixels along the edge's
     outward normal (the tangent from Prev to Next, turned away from
     Inner); it keeps Edge's picture point (the colour is the edge's) *)
  procedure Ring(D, Edge, Inner, Prev, Next: Integer);
  var
    TX, TY, NXx, NYy, L: Double;
  begin
    TX := V[Next].X - V[Prev].X;
    TY := V[Next].Y - V[Prev].Y;
    L := Sqrt(TX * TX + TY * TY);
    if L < 1E-9 then
    begin
      NXx := V[Edge].X - V[Inner].X;
      NYy := V[Edge].Y - V[Inner].Y;
      L := Sqrt(NXx * NXx + NYy * NYy);
      if L < 1E-9 then L := 1;
      NXx := NXx / L; NYy := NYy / L;
    end
    else
    begin
      NXx := TY / L; NYy := -TX / L;
      if NXx * (V[Edge].X - V[Inner].X) + NYy * (V[Edge].Y - V[Inner].Y) < 0 then
      begin
        NXx := -NXx; NYy := -NYy;
      end;
    end;
    V[D].X := V[D].X + NXx * RingOut;
    V[D].Y := V[D].Y + NYy * RingOut;
    V[D].U := V[Edge].U;
    V[D].V := V[Edge].V;
  end;

  (* the outward unit normal of the edge segment A..B (Out a point outside) *)
  procedure SegNormal(const A, B, Out: TGridVert; out P: TGridVert; out NXx, NYy: Double);
  var
    L: Double;
  begin
    P := A;
    NXx := B.Y - A.Y;
    NYy := -(B.X - A.X);
    L := Sqrt(NXx * NXx + NYy * NYy);
    if L < 1E-12 then
    begin
      NXx := Out.X - A.X; NYy := Out.Y - A.Y;
      L := Sqrt(NXx * NXx + NYy * NYy);
      if L < 1E-12 then L := 1;
    end;
    NXx := NXx / L; NYy := NYy / L;
    if NXx * (Out.X - A.X) + NYy * (Out.Y - A.Y) < 0 then
    begin
      NXx := -NXx; NYy := -NYy;
    end;
  end;

  (* Mode 0: inside the picture, coverage from the picture's edges;
     1: a ring cell, coverage from the distance to the edge line (L1);
     2: a corner cell, from both lines *)
  procedure Tri(const A, B, C: TGridVert; Mode: Integer; const L1P: TGridVert; L1X, L1Y: Double;
    const L2P: TGridVert; L2X, L2Y: Double);
  var
    Det, IA, IB, IC, ID, X0, Y0, X1, Y1, X, Y, L0, L1, L2, SX, SY: Double;
    JXx, JXy, JYx, JYy, Cov: Double;
    OX, OY, PX0, PX1, PY0, PY1: Integer;
    DPx: PPixel;
  begin
    (* doc -> barycentric *)
    Det := (B.X - A.X) * (C.Y - A.Y) - (C.X - A.X) * (B.Y - A.Y);
    if Abs(Det) < 1E-12 then Exit;
    IA := (C.Y - A.Y) / Det; IB := -(C.X - A.X) / Det;
    IC := -(B.Y - A.Y) / Det; ID := (B.X - A.X) / Det;
    (* picture = A.UV + L1 (B - A) + L2 (C - A); L1 = IA dx + IB dy, L2 = IC dx + ID dy *)
    JXx := (B.U - A.U) * IA + (C.U - A.U) * IC;
    JXy := (B.U - A.U) * IB + (C.U - A.U) * ID;
    JYx := (B.V - A.V) * IA + (C.V - A.V) * IC;
    JYy := (B.V - A.V) * IB + (C.V - A.V) * ID;
    X0 := Min(A.X, Min(B.X, C.X)); X1 := Max(A.X, Max(B.X, C.X));
    Y0 := Min(A.Y, Min(B.Y, C.Y)); Y1 := Max(A.Y, Max(B.Y, C.Y));
    PX0 := Max(0, Ceil(X0 - 0.5) - ALeft);
    PX1 := Min(W - 1, Floor(X1 - 0.5) - ALeft);
    PY0 := Max(0, Ceil(Y0 - 0.5) - ATop);
    PY1 := Min(H - 1, Floor(Y1 - 0.5) - ATop);
    for OY := PY0 to PY1 do
    begin
      Y := ATop + OY + 0.5;
      for OX := PX0 to PX1 do
      begin
        if Done[OY * W + OX] then Continue;
        X := ALeft + OX + 0.5;
        L1 := IA * (X - A.X) + IB * (Y - A.Y);
        L2 := IC * (X - A.X) + ID * (Y - A.Y);
        L0 := 1 - L1 - L2;
        if (L0 < -1E-9) or (L1 < -1E-9) or (L2 < -1E-9) then Continue;
        Done[OY * W + OX] := True;
        SX := A.U + L1 * (B.U - A.U) + L2 * (C.U - A.U);
        SY := A.V + L1 * (B.V - A.V) + L2 * (C.V - A.V);
        if Mode = 0 then Cov := SmartFootCover(Pl, SX, SY, JXx, JXy, JYx, JYy)
        else
        begin
          (* the picture's footprint across the edge (inside cells' own
             cover at the edge, half a pixel) *)
          Cov := Clamp01(0.5 - ((X - L1P.X) * L1X + (Y - L1P.Y) * L1Y));
          if Mode = 2 then Cov := Cov * Clamp01(0.5 - ((X - L2P.X) * L2X + (Y - L2P.Y) * L2Y));
        end;
        if Cov <= 0 then Continue;
        DPx := Result.PixelPtr(OX, OY);
        SmartStorePix(DPx^, SmartFootSample(Pl, SX, SY, JXx, JXy, JYx, JYy), Cov);
      end;
    end;
  end;

  procedure Cell(I, J: Integer);
  var
    Z: TGridVert;
  begin
    Z := V[0];
    Tri(V[Idx(I, J)], V[Idx(I + 1, J)], V[Idx(I + 1, J + 1)], 0, Z, 0, 0, Z, 0, 0);
    Tri(V[Idx(I, J)], V[Idx(I + 1, J + 1)], V[Idx(I, J + 1)], 0, Z, 0, 0, Z, 0, 0);
  end;

  (* a ring cell outside edge segment EA..EB *)
  procedure RingCell(I, J, EA, EB, Outer: Integer);
  var
    P, Z: TGridVert;
    NXx, NYy: Double;
  begin
    SegNormal(V[EA], V[EB], V[Outer], P, NXx, NYy);
    Z := V[0];
    Tri(V[Idx(I, J)], V[Idx(I + 1, J)], V[Idx(I + 1, J + 1)], 1, P, NXx, NYy, Z, 0, 0);
    Tri(V[Idx(I, J)], V[Idx(I + 1, J + 1)], V[Idx(I, J + 1)], 1, P, NXx, NYy, Z, 0, 0);
  end;

  (* a corner cell: Corner the picture's corner, RA / RB its ring points
     on the two edges *)
  procedure CornerCell(I, J, Corner, RA, RB: Integer);
  var
    P, Q: TGridVert;
    AX, AY, BX, BY, L: Double;
  begin
    P := V[Corner];
    Q := P;
    AX := V[RA].X - P.X; AY := V[RA].Y - P.Y;
    L := Sqrt(AX * AX + AY * AY); if L < 1E-12 then Exit;
    AX := AX / L; AY := AY / L;
    BX := V[RB].X - P.X; BY := V[RB].Y - P.Y;
    L := Sqrt(BX * BX + BY * BY); if L < 1E-12 then Exit;
    BX := BX / L; BY := BY / L;
    Tri(V[Idx(I, J)], V[Idx(I + 1, J)], V[Idx(I + 1, J + 1)], 2, P, AX, AY, Q, BX, BY);
    Tri(V[Idx(I, J)], V[Idx(I + 1, J + 1)], V[Idx(I, J + 1)], 2, P, AX, AY, Q, BX, BY);
  end;

begin
  Result := nil;
  ALeft := 0;
  ATop := 0;
  if (Src = nil) or (Src.Width <= 0) or (Src.Height <= 0) or (NX < 1) or (NY < 1) or
    (Length(G) <> (NX + 1) * (NY + 1)) then Exit;
  PW := Src.Width;
  PH := Src.Height;
  MW := NX + 3;
  MH := NY + 3;
  SetLength(V, MW * MH);
  for J := 0 to NY do
    for I := 0 to NX do
    begin
      K := Idx(I, J);
      V[K].X := G[J * (NX + 1) + I].X + SmartWarpShift;
      V[K].Y := G[J * (NX + 1) + I].Y + SmartWarpShift;
      V[K].U := I * PW / NX;
      V[K].V := J * PH / NY;
    end;
  (* the ring: each edge point moved out along its normal; a corner's
     ring point out along both *)
  for K := 0 to High(V) do V[K] := V[Idx(Max(0, Min(NX, (K mod MW) - 1)), Max(0, Min(NY, (K div MW) - 1)))];
  for I := 0 to NX do
  begin
    Ring(Idx(I, -1), Idx(I, 0), Idx(I, 1), Idx(Max(0, I - 1), 0), Idx(Min(NX, I + 1), 0));
    Ring(Idx(I, NY + 1), Idx(I, NY), Idx(I, NY - 1), Idx(Max(0, I - 1), NY), Idx(Min(NX, I + 1), NY));
  end;
  for J := 0 to NY do
  begin
    Ring(Idx(-1, J), Idx(0, J), Idx(1, J), Idx(0, Max(0, J - 1)), Idx(0, Min(NY, J + 1)));
    Ring(Idx(NX + 1, J), Idx(NX, J), Idx(NX - 1, J), Idx(NX, Max(0, J - 1)), Idx(NX, Min(NY, J + 1)));
  end;
  (* corners: both offsets *)
  V[Idx(-1, -1)].X := V[Idx(-1, 0)].X + V[Idx(0, -1)].X - V[Idx(0, 0)].X;
  V[Idx(-1, -1)].Y := V[Idx(-1, 0)].Y + V[Idx(0, -1)].Y - V[Idx(0, 0)].Y;
  V[Idx(NX + 1, -1)].X := V[Idx(NX + 1, 0)].X + V[Idx(NX, -1)].X - V[Idx(NX, 0)].X;
  V[Idx(NX + 1, -1)].Y := V[Idx(NX + 1, 0)].Y + V[Idx(NX, -1)].Y - V[Idx(NX, 0)].Y;
  V[Idx(-1, NY + 1)].X := V[Idx(-1, NY)].X + V[Idx(0, NY + 1)].X - V[Idx(0, NY)].X;
  V[Idx(-1, NY + 1)].Y := V[Idx(-1, NY)].Y + V[Idx(0, NY + 1)].Y - V[Idx(0, NY)].Y;
  V[Idx(NX + 1, NY + 1)].X := V[Idx(NX + 1, NY)].X + V[Idx(NX, NY + 1)].X - V[Idx(NX, NY)].X;
  V[Idx(NX + 1, NY + 1)].Y := V[Idx(NX + 1, NY)].Y + V[Idx(NX, NY + 1)].Y - V[Idx(NX, NY)].Y;
  MinX := V[0].X; MaxX := MinX; MinY := V[0].Y; MaxY := MinY;
  for K := 0 to High(V) do
  begin
    MinX := Min(MinX, V[K].X); MaxX := Max(MaxX, V[K].X);
    MinY := Min(MinY, V[K].Y); MaxY := Max(MaxY, V[K].Y);
  end;
  ALeft := Floor(MinX);
  ATop := Floor(MinY);
  W := Ceil(MaxX) - ALeft;
  H := Ceil(MaxY) - ATop;
  if (W <= 0) or (H <= 0) or (W > MaxSide) or (H > MaxSide) then Exit;
  SetLength(Done, W * H);
  Pl := TSmartPlane.Create(Src);
  try
    Result := TRaster.Create(W, H);
    Result.Clear(MakePixel(0, 0, 0, 0));
    for J := 0 to NY - 1 do
      for I := 0 to NX - 1 do Cell(I, J);
    (* the ring last: the picture's own cells win *)
    for I := 0 to NX - 1 do
    begin
      RingCell(I, -1, Idx(I, 0), Idx(I + 1, 0), Idx(I, -1));
      RingCell(I, NY, Idx(I, NY), Idx(I + 1, NY), Idx(I, NY + 1));
    end;
    for J := 0 to NY - 1 do
    begin
      RingCell(-1, J, Idx(0, J), Idx(0, J + 1), Idx(-1, J));
      RingCell(NX, J, Idx(NX, J), Idx(NX, J + 1), Idx(NX + 1, J));
    end;
    CornerCell(-1, -1, Idx(0, 0), Idx(0, -1), Idx(-1, 0));
    CornerCell(NX, -1, Idx(NX, 0), Idx(NX, -1), Idx(NX + 1, 0));
    CornerCell(-1, NY, Idx(0, NY), Idx(0, NY + 1), Idx(-1, NY));
    CornerCell(NX, NY, Idx(NX, NY), Idx(NX, NY + 1), Idx(NX + 1, NY));
  finally
    Pl.Free;
  end;
  (* trim to the drawn pixels *)
  X0 := W; Y0 := H; X1 := -1; Y1 := -1;
  for J := 0 to H - 1 do
    for I := 0 to W - 1 do
      if Result.PixelPtr(I, J)^.A > 0 then
      begin
        if I < X0 then X0 := I;
        if I > X1 then X1 := I;
        if J < Y0 then Y0 := J;
        if J > Y1 then Y1 := J;
      end;
  if X1 < 0 then
  begin
    Result.Free;
    Result := nil;
    Exit;
  end;
  if (X0 > 0) or (Y0 > 0) or (X1 < W - 1) or (Y1 < H - 1) then
  begin
    T := TRaster.Create(X1 - X0 + 1, Y1 - Y0 + 1);
    for J := Y0 to Y1 do
      Move(Result.PixelPtr(X0, J)^, T.PixelPtr(0, J - Y0)^, (X1 - X0 + 1) * SizeOf(TPixel));
    Result.Free;
    Result := T;
    ALeft := ALeft + X0;
    ATop := ATop + Y0;
  end;
end;

function SmartPlaceXform(Src: TRaster; const Q: TWarpQuad; out ALeft, ATop: Integer): TRaster;
begin
  Result := nil;
  ALeft := 0;
  ATop := 0;
  if not SmartXformEnabled or (Src = nil) then Exit;
  if SmartQuadUpright(Q) and (SmartEnlargeA >= 0) then Exit;
  Result := SmartResampleQuad(Src, Q, ALeft, ATop);
end;

end.
