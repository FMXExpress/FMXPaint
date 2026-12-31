unit ImgSmartWarp;

(*
  FMXPaint - warped smart objects (smartplus workstream).

  Photoshop keeps a smart object's warp in the 'warp' descriptor of its
  'SoLd' block:

    warpStyle            enum: warpNone, warpCustom, or a preset (warpArc,
                         warpArcLower, warpArcUpper, warpArch, warpBulge,
                         warpShellLower, warpShellUpper, warpFlag,
                         warpWave, warpFish, warpRise, warpFisheye,
                         warpInflate, warpSqueeze, warpTwist)
    warpValue            the preset's bend, percent -100..100
    warpPerspective      the preset's horizontal distortion, percent
    warpPerspectiveOther the preset's vertical distortion, percent
    warpRotate           enum Ornt: Hrzn / Vrtc (the preset's orientation)
    bounds               the warped rectangle in the embedded file's pixels
                         ('Top ', 'Left', 'Btom', 'Rght')
    uOrder, vOrder       4, 4
    customEnvelopeWarp   'meshPoints': 'Hrzn' and 'Vrtc' unit-float lists
                         of 16 values - the 4 x 4 control points of a
                         bicubic Bezier patch, row by row from the top,
                         in the embedded file's pixels

  The warp acts on the embedded picture first; the smart object's corners
  (Trnf / nonAffineTransform) then place the warped picture, a projective
  map from the picture's rectangle to the corners.

  Rendering (SmartWarpRender): the patch is evaluated on a dense grid
  (8 to 64 cells a side), each grid point is taken through the corners'
  homography, and ImgWarp's mesh warp draws the picture through that grid
  (bilinear cells, inverse mapping with premultiplied sampling and an
  antialiased outer edge). With 16 cells to the patch's 3 the bilinear
  cells follow the cubic within a small fraction of a pixel.

  Custom warps use the 16 control points exactly. A preset whose mesh is
  in the file is drawn from the mesh too; a preset without one is drawn
  from this unit's own formula for the style, which is close in kind but
  not Photoshop's (Photoshop's preset formulas are not published).
  warp11: a preset without a mesh now uses ImgTextWarp's envelopes, fitted
  to Photoshop-made warped text (the same presets); the unit-square
  formulas below (PresetMap) are only the fallback.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTransform, ImgWarp, ImgPsdDesc,
  ImgTextWarp, (* warp11 *)
  ImgSmartResample; (* smart15: filtered warps *)

type
  TSmartWarpMesh = array[0..15] of TFPoint;
  (* smart15: a split grid's points and slices *)
  TSmartWarpPoints = array of TFPoint;
  TSmartWarpSlices = array of Double;

  TSmartWarp = record
    Style: string;          (* 'warpNone', 'warpCustom', 'warpArc', ... *)
    Value: Single;          (* bend, percent *)
    PerspH, PerspV: Single; (* horizontal / vertical distortion, percent *)
    Vertical: Boolean;      (* warpRotate = Vrtc *)
    BoundsL, BoundsT, BoundsR, BoundsB: Single;
    HasMesh: Boolean;
    Mesh: TSmartWarpMesh;   (* row major, 4 x 4, picture pixels *)
    (* ---- smart15: a split grid (Photoshop's 'quiltWarp'): QCols x QRows
       bicubic patches sharing their edges; QMesh holds (3 QCols + 1) x
       (3 QRows + 1) points row by row, SliceX / SliceY the QCols + 1 /
       QRows + 1 patch borders in picture pixels (the outer ones as
       Photoshop stores them, half a pixel or so outside the bounds).
       QCols = 0: the plain 4 x 4 mesh above. ---- *)
    QCols, QRows: Integer;
    QMesh: TSmartWarpPoints;
    SliceX, SliceY: TSmartWarpSlices;
  end;

var
  (* smart15: True: a split grid's outer patches run from the stored outer
     slices (PhotoshopAPI's reading); False: from the bounds (where the
     grid's flat points lie) *)
  SmartQuiltRawSlices: Boolean = False;
  (* smart15: True: warps are drawn through ImgSmartResample's filtered
     grid (each output pixel over its footprint); False: ImgWarp's
     bilinear mesh warp, as before *)
  SmartWarpFiltered: Boolean = True;
  (* smart15: True: a mesh's control points are placed first, the patch
     evaluated after (Photoshop's order); False: the old order *)
  SmartWarpPointsFirst: Boolean = True;

function SmartWarpNone: TSmartWarp;
(* smart15: a copy that shares no arrays with W *)
function SmartWarpCopy(const W: TSmartWarp): TSmartWarp;
(* smart15: True for a split grid (QCols > 0) *)
function SmartWarpIsQuilt(const W: TSmartWarp): Boolean;
(* smart15: an even split grid of Cols x Rows patches over the bounds (flat) *)
procedure SmartWarpMakeQuilt(var W: TSmartWarp; Cols, Rows: Integer);
(* smart15: every point and slice scaled (the 'Sz  ' units to picture pixels) *)
procedure SmartWarpScale(var W: TSmartWarp; SX, SY: Double);
(* smart15: the 'warp' descriptor Photoshop writes beside a 'quiltWarp':
   warpNone, the bounds and orders, no mesh *)
procedure SmartWarpQuiltPlainToDesc(const W: TSmartWarp; N: TPsdDescNode);
(* smart15: the box of the warp's control points (picture pixels):
   Photoshop's 'Trnf' places THIS box, not the picture's rectangle *)
procedure SmartWarpControlBox(const W: TSmartWarp; out L, T, R, B: Double);
(* smart15: Corners for the picture's rectangle (PW x PH) when Photoshop's
   Trnf / nonAffineTransform (QT, QN) place the control box *)
function SmartWarpCornersFromPsd(const W: TSmartWarp; PW, PH: Integer; const QT, QN: TWarpQuad;
  out Q: TWarpQuad): Boolean;
(* smart15: the quad to write as Trnf / nonAffineTransform for Corners *)
function SmartWarpCornersToPsd(const W: TSmartWarp; PW, PH: Integer; const Corners: TWarpQuad;
  out Q: TWarpQuad): Boolean;
(* True when the warp changes anything *)
function SmartWarpActive(const W: TSmartWarp): Boolean;
(* the control points of a flat warp over the bounds *)
function SmartWarpFlatMesh(L, T, R, B: Single): TSmartWarpMesh;
(* True when the preset style is one this unit knows (or none / custom) *)
function SmartWarpStyleKnown(const Style: string): Boolean;
(* the warped position (picture pixels) of the bounds point at U, V (0..1) *)
function SmartWarpEval(const W: TSmartWarp; U, V: Double): TFPoint;
(* the picture warped and placed on Corners (document coordinates, the
   picture's TL TR BR BL); NewLeft / NewTop: the result's position *)
function SmartWarpRender(Pic: TRaster; const W: TSmartWarp; const Corners: TWarpQuad;
  out NewLeft, NewTop: Integer): TRaster;

(* the 'warp' descriptor object; False when it is not one this unit can
   draw (then Why says what) *)
function SmartWarpFromDesc(N: TPsdDescNode; PicW, PicH: Integer; out W: TSmartWarp; out Why: string): Boolean;
(* fills the 'warp' descriptor object N (members set, others kept) *)
procedure SmartWarpToDesc(const W: TSmartWarp; N: TPsdDescNode);

(* .fxp payload *)
function SmartWarpToBytes(const W: TSmartWarp): TBytes;
function SmartWarpFromBytes(const B: TBytes; var P: Integer; E: Integer; out W: TSmartWarp): Boolean;

implementation

const
  StyleNames: array[0..16] of string = ('warpNone', 'warpCustom', 'warpArc', 'warpArcLower',
    'warpArcUpper', 'warpArch', 'warpBulge', 'warpShellLower', 'warpShellUpper', 'warpFlag',
    'warpWave', 'warpFish', 'warpRise', 'warpFisheye', 'warpInflate', 'warpSqueeze', 'warpTwist');

function SmartWarpNone: TSmartWarp;
begin
  Result.Style := 'warpNone';
  Result.Value := 0;
  Result.PerspH := 0;
  Result.PerspV := 0;
  Result.Vertical := False;
  Result.BoundsL := 0;
  Result.BoundsT := 0;
  Result.BoundsR := 0;
  Result.BoundsB := 0;
  Result.HasMesh := False;
  Result.Mesh := SmartWarpFlatMesh(0, 0, 0, 0);
  Result.QCols := 0;
  Result.QRows := 0;
  Result.QMesh := nil;
  Result.SliceX := nil;
  Result.SliceY := nil;
end;

(* ---- smart15: split grids ---- *)
function SmartWarpCopy(const W: TSmartWarp): TSmartWarp;
begin
  Result := W;
  Result.QMesh := Copy(W.QMesh);
  Result.SliceX := Copy(W.SliceX);
  Result.SliceY := Copy(W.SliceY);
end;

function SmartWarpIsQuilt(const W: TSmartWarp): Boolean;
begin
  Result := (W.QCols > 0) and (W.QRows > 0) and
    (Length(W.QMesh) = (3 * W.QCols + 1) * (3 * W.QRows + 1)) and
    (Length(W.SliceX) = W.QCols + 1) and (Length(W.SliceY) = W.QRows + 1);
end;

(* the border of patch I (0..N) along one axis, the outer ones on the bounds *)
function SliceAt(const S: TSmartWarpSlices; I: Integer; Lo, Hi: Double): Double;
begin
  if SmartQuiltRawSlices then
  begin
    Result := S[Max(0, Min(High(S), I))];
    Exit;
  end;
  if I <= 0 then Result := Lo
  else if I >= High(S) then Result := Hi
  else Result := S[I];
end;

(* the flat (rest) position of grid line K (0 .. 3 N) *)
function QuiltRest(const S: TSmartWarpSlices; K: Integer; Lo, Hi: Double): Double;
var
  I: Integer;
  A, B: Double;
begin
  I := Min(K div 3, High(S) - 1);
  A := SliceAt(S, I, Lo, Hi);
  B := SliceAt(S, I + 1, Lo, Hi);
  Result := A + (B - A) * (K - 3 * I) / 3;
end;

procedure SmartWarpMakeQuilt(var W: TSmartWarp; Cols, Rows: Integer);
var
  I, J, NX: Integer;
begin
  if (Cols < 1) or (Rows < 1) then Exit;
  W.QCols := Cols;
  W.QRows := Rows;
  SetLength(W.SliceX, Cols + 1);
  SetLength(W.SliceY, Rows + 1);
  for I := 0 to Cols do W.SliceX[I] := W.BoundsL + (W.BoundsR - W.BoundsL) * I / Cols;
  for J := 0 to Rows do W.SliceY[J] := W.BoundsT + (W.BoundsB - W.BoundsT) * J / Rows;
  (* Photoshop stores the outer slices 0.6 px outside the bounds *)
  W.SliceX[0] := W.BoundsL - 0.6;
  W.SliceX[Cols] := W.BoundsR + 0.6;
  W.SliceY[0] := W.BoundsT - 0.6;
  W.SliceY[Rows] := W.BoundsB + 0.6;
  NX := 3 * Cols + 1;
  SetLength(W.QMesh, NX * (3 * Rows + 1));
  for J := 0 to 3 * Rows do
    for I := 0 to 3 * Cols do
      W.QMesh[J * NX + I] := FPoint(QuiltRest(W.SliceX, I, W.BoundsL, W.BoundsR),
        QuiltRest(W.SliceY, J, W.BoundsT, W.BoundsB));
end;

procedure SmartWarpScale(var W: TSmartWarp; SX, SY: Double);
var
  K: Integer;
begin
  W.BoundsL := W.BoundsL * SX;
  W.BoundsR := W.BoundsR * SX;
  W.BoundsT := W.BoundsT * SY;
  W.BoundsB := W.BoundsB * SY;
  for K := 0 to 15 do W.Mesh[K] := FPoint(W.Mesh[K].X * SX, W.Mesh[K].Y * SY);
  W.QMesh := Copy(W.QMesh);
  W.SliceX := Copy(W.SliceX);
  W.SliceY := Copy(W.SliceY);
  for K := 0 to High(W.QMesh) do W.QMesh[K] := FPoint(W.QMesh[K].X * SX, W.QMesh[K].Y * SY);
  for K := 0 to High(W.SliceX) do W.SliceX[K] := W.SliceX[K] * SX;
  for K := 0 to High(W.SliceY) do W.SliceY[K] := W.SliceY[K] * SY;
end;

procedure SmartWarpControlBox(const W: TSmartWarp; out L, T, R, B: Double);
var
  K: Integer;
  P: TFPoint;
begin
  L := W.BoundsL; T := W.BoundsT; R := W.BoundsR; B := W.BoundsB;
  if SmartWarpIsQuilt(W) then
  begin
    if Length(W.QMesh) = 0 then Exit;
    L := W.QMesh[0].X; R := L; T := W.QMesh[0].Y; B := T;
    for K := 1 to High(W.QMesh) do
    begin
      P := W.QMesh[K];
      L := Min(L, P.X); R := Max(R, P.X); T := Min(T, P.Y); B := Max(B, P.Y);
    end;
  end
  else if W.HasMesh then
  begin
    L := W.Mesh[0].X; R := L; T := W.Mesh[0].Y; B := T;
    for K := 1 to 15 do
    begin
      P := W.Mesh[K];
      L := Min(L, P.X); R := Max(R, P.X); T := Min(T, P.Y); B := Max(B, P.Y);
    end;
  end;
end;

function BoxDiffers(const W: TSmartWarp; PW, PH: Integer; out L, T, R, B: Double): Boolean;
begin
  Result := False;
  if not SmartWarpActive(W) or not (SmartWarpIsQuilt(W) or W.HasMesh) then Exit;
  SmartWarpControlBox(W, L, T, R, B);
  Result := (R - L > 1E-6) and (B - T > 1E-6) and ((Abs(L) > 1E-3) or (Abs(T) > 1E-3) or
    (Abs(R - PW) > 1E-3) or (Abs(B - PH) > 1E-3));
end;

function SmartWarpCornersFromPsd(const W: TSmartWarp; PW, PH: Integer; const QT, QN: TWarpQuad;
  out Q: TWarpQuad): Boolean;
var
  L, T, R, B: Double;
  H1, H2: THomography;
  I: Integer;
  C: TWarpQuad;
begin
  Q := QN;
  Result := False;
  if not BoxDiffers(W, PW, PH, L, T, R, B) then Exit;
  if not ComputeHomography(RectQuad(L, T, R, B), QT, H1) or not ComputeHomography(QT, QN, H2) then Exit;
  C := RectQuad(0, 0, PW, PH);
  for I := 0 to 3 do Q[I] := ApplyHomography(H2, ApplyHomography(H1, C[I].X, C[I].Y).X,
    ApplyHomography(H1, C[I].X, C[I].Y).Y);
  Result := True;
end;

function SmartWarpCornersToPsd(const W: TSmartWarp; PW, PH: Integer; const Corners: TWarpQuad;
  out Q: TWarpQuad): Boolean;
var
  L, T, R, B: Double;
  H: THomography;
  I: Integer;
  C: TWarpQuad;
begin
  Q := Corners;
  Result := False;
  if not BoxDiffers(W, PW, PH, L, T, R, B) then Exit;
  if not ComputeHomography(RectQuad(0, 0, PW, PH), Corners, H) then Exit;
  C := RectQuad(L, T, R, B);
  for I := 0 to 3 do Q[I] := ApplyHomography(H, C[I].X, C[I].Y);
  Result := True;
end;

function QuiltIsFlat(const W: TSmartWarp): Boolean;
var
  I, J, NX: Integer;
begin
  Result := True;
  NX := 3 * W.QCols + 1;
  for J := 0 to 3 * W.QRows do
    for I := 0 to 3 * W.QCols do
      if (Abs(W.QMesh[J * NX + I].X - QuiltRest(W.SliceX, I, W.BoundsL, W.BoundsR)) > 1E-3) or
        (Abs(W.QMesh[J * NX + I].Y - QuiltRest(W.SliceY, J, W.BoundsT, W.BoundsB)) > 1E-3) then
        Exit(False);
end;

(* the patch along one axis holding X, and X's parameter in it *)
procedure QuiltLocate(const S: TSmartWarpSlices; X, Lo, Hi: Double; out I: Integer; out T: Double);
var
  A, B: Double;
begin
  I := 0;
  while (I < High(S) - 1) and (X >= SliceAt(S, I + 1, Lo, Hi)) do Inc(I);
  A := SliceAt(S, I, Lo, Hi);
  B := SliceAt(S, I + 1, Lo, Hi);
  if B - A < 1E-9 then T := 0 else T := (X - A) / (B - A);
end;
(* ---- end smart15 ---- *)

function SmartWarpFlatMesh(L, T, R, B: Single): TSmartWarpMesh;
var
  I, J: Integer;
begin
  for J := 0 to 3 do
    for I := 0 to 3 do
      Result[J * 4 + I] := FPoint(L + (R - L) * I / 3, T + (B - T) * J / 3);
end;

function MeshIsFlat(const W: TSmartWarp): Boolean;
var
  F: TSmartWarpMesh;
  I: Integer;
begin
  F := SmartWarpFlatMesh(W.BoundsL, W.BoundsT, W.BoundsR, W.BoundsB);
  Result := True;
  for I := 0 to 15 do
    if (Abs(F[I].X - W.Mesh[I].X) > 1E-3) or (Abs(F[I].Y - W.Mesh[I].Y) > 1E-3) then Exit(False);
end;

function SmartWarpStyleKnown(const Style: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(StyleNames) do
    if StyleNames[I] = Style then Exit(True);
end;

function SmartWarpActive(const W: TSmartWarp): Boolean;
begin
  if (W.BoundsR - W.BoundsL < 1E-6) or (W.BoundsB - W.BoundsT < 1E-6) then Exit(False);
  if SmartWarpIsQuilt(W) then Exit(not QuiltIsFlat(W)); (* smart15 *)
  if W.Style = 'warpNone' then Exit(False);
  if W.Style = 'warpCustom' then Exit(W.HasMesh and not MeshIsFlat(W));
  if W.HasMesh and not MeshIsFlat(W) then Exit(True);
  Result := (W.Value <> 0) or (W.PerspH <> 0) or (W.PerspV <> 0);
end;

function Bern(I: Integer; T: Double): Double;
var
  S: Double;
begin
  S := 1 - T;
  case I of
    0: Result := S * S * S;
    1: Result := 3 * T * S * S;
    2: Result := 3 * T * T * S;
  else
    Result := T * T * T;
  end;
end;

(* a preset in the unit square: (U, V) -> (X, Y), horizontal orientation *)
procedure PresetMap(const Style: string; B: Double; U, V: Double; out X, Y: Double);
var
  S, Th, Rt, Rho, Phi, Cx, Cy, Dx, Dy, D, F: Double;
begin
  X := U;
  Y := V;
  S := 1 - Sqr(2 * U - 1);  (* 0 at the sides, 1 in the middle *)
  if Style = 'warpArc' then
  begin
    (* the rectangle bent onto rings round a centre below (B > 0) *)
    if Abs(B) < 1E-6 then Exit;
    Phi := B * Pi;
    Rt := 1 / Abs(Phi);
    Th := (U - 0.5) * Abs(Phi);
    if B > 0 then
    begin
      Rho := Rt - V * 0.5;
      X := 0.5 + Rho * Sin(Th);
      Y := Rt - Rho * Cos(Th);
    end
    else
    begin
      Rho := Rt - (1 - V) * 0.5;
      X := 0.5 + Rho * Sin(Th);
      Y := 1 - (Rt - Rho * Cos(Th));
    end;
  end
  else if Style = 'warpArcLower' then Y := V + B * 0.5 * S * V
  else if Style = 'warpArcUpper' then Y := V - B * 0.5 * S * (1 - V)
  else if Style = 'warpArch' then Y := V - B * 0.5 * S
  else if Style = 'warpBulge' then Y := 0.5 + (V - 0.5) * (1 + B * S)
  else if Style = 'warpShellLower' then
  begin
    Y := V + B * 0.5 * S * V;
    X := 0.5 + (U - 0.5) * (1 - B * 0.3 * V);
  end
  else if Style = 'warpShellUpper' then
  begin
    Y := V - B * 0.5 * S * (1 - V);
    X := 0.5 + (U - 0.5) * (1 - B * 0.3 * (1 - V));
  end
  else if Style = 'warpFlag' then Y := V + B * 0.25 * Sin(2 * Pi * U)
  else if Style = 'warpWave' then Y := V + B * 0.25 * Sin(2 * Pi * U) * (0.5 + 0.5 * (1 - V))
  else if Style = 'warpFish' then Y := V + B * 0.25 * Sin(2 * Pi * U) * (2 * V - 1)
  else if Style = 'warpRise' then Y := V - B * 0.5 * (U - 0.5) * 2 * 0.5
  else if (Style = 'warpFisheye') or (Style = 'warpInflate') then
  begin
    Dx := U - 0.5;
    Dy := V - 0.5;
    D := Sqrt(Dx * Dx + Dy * Dy) / Sqrt(0.5);
    F := 1 + B * 0.4 * (1 - D * D);
    if Style = 'warpFisheye' then
    begin
      (* the middle grows vertically *)
      Y := 0.5 + Dy * (1 + B * 0.5 * S);
    end
    else
    begin
      X := 0.5 + Dx * F;
      Y := 0.5 + Dy * F;
    end;
  end
  else if Style = 'warpSqueeze' then
  begin
    X := 0.5 + (U - 0.5) * (1 - B * 0.4 * (1 - Sqr(2 * V - 1)));
    Y := 0.5 + (V - 0.5) * (1 + B * 0.3 * S);
  end
  else if Style = 'warpTwist' then
  begin
    Cx := U - 0.5;
    Cy := V - 0.5;
    D := Sqrt(Cx * Cx + Cy * Cy) / Sqrt(0.5);
    Th := B * Pi / 2 * (1 - D);
    X := 0.5 + Cx * Cos(Th) - Cy * Sin(Th);
    Y := 0.5 + Cx * Sin(Th) + Cy * Cos(Th);
  end;
end;

function SmartWarpEval(const W: TSmartWarp; U, V: Double): TFPoint;
var
  I, J: Integer;
  X, Y, Bu, Bv, PU, PV, BW, BH: Double;
  TW: TTxWarp; (* warp11 *)
  PI0, PJ0, NX: Integer; (* smart15 *)
begin
  BW := W.BoundsR - W.BoundsL;
  BH := W.BoundsB - W.BoundsT;
  (* ---- smart15: a split grid: the patch under the point ---- *)
  if SmartWarpIsQuilt(W) then
  begin
    QuiltLocate(W.SliceX, W.BoundsL + U * BW, W.BoundsL, W.BoundsR, PI0, PU);
    QuiltLocate(W.SliceY, W.BoundsT + V * BH, W.BoundsT, W.BoundsB, PJ0, PV);
    NX := 3 * W.QCols + 1;
    X := 0;
    Y := 0;
    for J := 0 to 3 do
    begin
      Bv := Bern(J, PV);
      for I := 0 to 3 do
      begin
        Bu := Bern(I, PU) * Bv;
        X := X + Bu * W.QMesh[(3 * PJ0 + J) * NX + 3 * PI0 + I].X;
        Y := Y + Bu * W.QMesh[(3 * PJ0 + J) * NX + 3 * PI0 + I].Y;
      end;
    end;
    Exit(FPoint(X, Y));
  end;
  (* ---- end smart15 ---- *)
  if (W.Style = 'warpCustom') or (W.HasMesh and not MeshIsFlat(W)) then
  begin
    X := 0;
    Y := 0;
    for J := 0 to 3 do
    begin
      Bv := Bern(J, V);
      for I := 0 to 3 do
      begin
        Bu := Bern(I, U) * Bv;
        X := X + Bu * W.Mesh[J * 4 + I].X;
        Y := Y + Bu * W.Mesh[J * 4 + I].Y;
      end;
    end;
    Exit(FPoint(X, Y));
  end;
  (* ---- warp11: presets are Photoshop's envelopes (ImgTextWarp) ---- *)
  if (BW > 0) and (BH > 0) and (TxWarpStyleFromName(W.Style) <> twNone) then
  begin
    FillChar(TW, SizeOf(TW), 0);
    TW.Style := TxWarpStyleFromName(W.Style);
    TW.Bend := W.Value / 100;
    TW.HDist := W.PerspH / 100;
    TW.VDist := W.PerspV / 100;
    TW.Vertical := W.Vertical;
    TW.L := W.BoundsL;
    TW.T := W.BoundsT;
    TW.R := W.BoundsR;
    TW.B := W.BoundsB;
    TxWarpPoint(TW, W.BoundsL + U * BW, W.BoundsT + V * BH, X, Y);
    Exit(FPoint(X, Y));
  end;
  (* ---- end warp11 ---- *)
  (* a preset in the unit square, turned for the vertical orientation *)
  if W.Vertical then
  begin
    (* the square turned a quarter: (u, v) -> (v, 1 - u), and back *)
    PresetMap(W.Style, W.Value / 100, V, 1 - U, PU, PV);
    X := 1 - PV;
    Y := PU;
  end
  else
    PresetMap(W.Style, W.Value / 100, U, V, X, Y);
  (* horizontal distortion: one side taller than the other; vertical:
     one end wider *)
  if W.PerspH <> 0 then Y := 0.5 + (Y - 0.5) * (1 + W.PerspH / 100 * (X - 0.5));
  if W.PerspV <> 0 then X := 0.5 + (X - 0.5) * (1 + W.PerspV / 100 * (Y - 0.5));
  Result := FPoint(W.BoundsL + X * BW, W.BoundsT + Y * BH);
end;

(* smart15: the mesh points (and nothing else) through H; False when the
   warp has no mesh (a preset drawn from its formula) *)
function SmartWarpMapPoints(var W: TSmartWarp; const H: THomography): Boolean;
var
  K: Integer;
begin
  Result := SmartWarpIsQuilt(W) or (W.Style = 'warpCustom') or (W.HasMesh and not MeshIsFlat(W));
  if not Result or not SmartWarpPointsFirst then Exit(False);
  for K := 0 to 15 do W.Mesh[K] := ApplyHomography(H, W.Mesh[K].X, W.Mesh[K].Y);
  for K := 0 to High(W.QMesh) do W.QMesh[K] := ApplyHomography(H, W.QMesh[K].X, W.QMesh[K].Y);
end;

function SmartWarpRender(Pic: TRaster; const W: TSmartWarp; const Corners: TWarpQuad;
  out NewLeft, NewTop: Integer): TRaster;
var
  H: THomography;
  M: TWarpMesh;
  N, I, J, PW, PH: Integer;
  SX, SY, U, V: Double;
  P, D: TFPoint;
  G: TSmartGridPoints; (* smart15 *)
  TW: TSmartWarp; (* smart15 *)
  Direct: Boolean; (* smart15 *)
begin
  NewLeft := 0;
  NewTop := 0;
  PW := Pic.Width;
  PH := Pic.Height;
  if (PW = 0) or (PH = 0) or not ComputeHomography(RectQuad(0, 0, PW, PH), Corners, H) then
    Exit(TRaster.Create(0, 0));
  N := EnsureRange(Ceil(Max(PW, PH) / 16), 8, 64);
  if SmartWarpIsQuilt(W) then N := Max(N, Min(128, 12 * Max(W.QCols, W.QRows))); (* smart15 *)
  M := MakeMesh(PW, PH, N, N);
  (* ---- smart15: a mesh's control points go through the corners' map
     first and the patch is evaluated in document space (as Photoshop:
     the warp and a perspective placement do not commute) ---- *)
  TW := SmartWarpCopy(W);
  Direct := SmartWarpMapPoints(TW, H);
  (* ---- end smart15 ---- *)
  for J := 0 to N do
    for I := 0 to N do
    begin
      SX := I * PW / N;
      SY := J * PH / N;
      U := (SX - W.BoundsL) / (W.BoundsR - W.BoundsL);
      V := (SY - W.BoundsT) / (W.BoundsB - W.BoundsT);
      if Direct then D := SmartWarpEval(TW, U, V) (* smart15 *)
      else
      begin
        P := SmartWarpEval(W, U, V);
        D := ApplyHomography(H, P.X, P.Y);
      end;
      SetMeshPoint(M, I, J, D);
    end;
  (* ---- smart15: filtered ---- *)
  if SmartWarpFiltered then
  begin
    SetLength(G, (N + 1) * (N + 1));
    for J := 0 to N do
      for I := 0 to N do G[J * (N + 1) + I] := MeshPoint(M, I, J);
    Result := SmartResampleGrid(Pic, G, N, N, NewLeft, NewTop);
    if Result <> nil then Exit;
  end;
  (* ---- end smart15 ---- *)
  Result := MeshWarp(Pic, M, rqBilinear, NewLeft, NewTop);
end;

(* ---- descriptors ---- *)

function Num(N: TPsdDescNode; const Key: string; Def: Double): Double;
var
  C: TPsdDescNode;
begin
  Result := Def;
  if N = nil then Exit;
  C := N.Find(Key);
  if C = nil then Exit;
  if (C.Typ = 'UntF') or (C.Typ = 'doub') then Result := C.DblVal
  else if (C.Typ = 'long') or (C.Typ = 'comp') then Result := C.IntVal;
end;

(* ---- smart15: the slices and points of a 'quiltWarp' ---- *)
function SliceValues(C: TPsdDescNode; const Key: string): TPsdDescNode;
var
  A: TPsdDescNode;
begin
  Result := nil;
  A := C.Find(Key);
  if A = nil then Exit;
  if A.Typ = 'UnFl' then Result := A
  else Result := A.Find(Key);
  if (Result <> nil) and (Result.Typ <> 'UnFl') then Result := nil;
end;

function QuiltFromDesc(N, C, HX, VY: TPsdDescNode; var W: TSmartWarp): Boolean;
var
  SX, SY: TPsdDescNode;
  Cols, Rows, NX, NY, I: Integer;
begin
  Result := False;
  SX := SliceValues(C, 'quiltSliceX');
  SY := SliceValues(C, 'quiltSliceY');
  if (SX = nil) or (SY = nil) or (HX = nil) or (VY = nil) then Exit;
  Cols := Length(SX.Doubles) - 1;
  Rows := Length(SY.Doubles) - 1;
  if (Cols < 1) or (Rows < 1) or (Cols > 64) or (Rows > 64) then Exit;
  NX := 3 * Cols + 1;
  NY := 3 * Rows + 1;
  if (Integer(N.GetInt('deformNumCols', NX)) <> NX) or (Integer(N.GetInt('deformNumRows', NY)) <> NY) then Exit;
  if (Length(HX.Doubles) <> NX * NY) or (Length(VY.Doubles) <> NX * NY) then Exit;
  for I := 1 to Cols do if SX.Doubles[I] <= SX.Doubles[I - 1] then Exit;
  for I := 1 to Rows do if SY.Doubles[I] <= SY.Doubles[I - 1] then Exit;
  W.QCols := Cols;
  W.QRows := Rows;
  SetLength(W.SliceX, Cols + 1);
  SetLength(W.SliceY, Rows + 1);
  for I := 0 to Cols do W.SliceX[I] := SX.Doubles[I];
  for I := 0 to Rows do W.SliceY[I] := SY.Doubles[I];
  SetLength(W.QMesh, NX * NY);
  for I := 0 to NX * NY - 1 do W.QMesh[I] := FPoint(HX.Doubles[I], VY.Doubles[I]);
  W.HasMesh := True;
  (* the plain mesh: the grid's four outer corners' patch, for old readers *)
  for I := 0 to 15 do
    W.Mesh[I] := FPoint(W.BoundsL + (W.BoundsR - W.BoundsL) * (I mod 4) / 3,
      W.BoundsT + (W.BoundsB - W.BoundsT) * (I div 4) / 3);
  Result := True;
end;
(* ---- end smart15 ---- *)

function SmartWarpFromDesc(N: TPsdDescNode; PicW, PicH: Integer; out W: TSmartWarp; out Why: string): Boolean;
var
  B, C, MP, HX, VY: TPsdDescNode;
  I: Integer;
begin
  W := SmartWarpNone;
  W.BoundsR := PicW;
  W.BoundsB := PicH;
  Why := '';
  Result := True;
  if N = nil then Exit;
  W.Style := N.GetEnum('warpStyle', 'warpNone');
  W.Value := Num(N, 'warpValue', 0);
  W.PerspH := Num(N, 'warpPerspective', 0);
  W.PerspV := Num(N, 'warpPerspectiveOther', 0);
  W.Vertical := N.GetEnum('warpRotate', 'Hrzn') = 'Vrtc';
  B := N.Find('bounds');
  if B <> nil then
  begin
    W.BoundsL := Num(B, 'Left', 0);
    W.BoundsT := Num(B, 'Top ', 0);
    W.BoundsR := Num(B, 'Rght', PicW);
    W.BoundsB := Num(B, 'Btom', PicH);
  end;
  W.Mesh := SmartWarpFlatMesh(W.BoundsL, W.BoundsT, W.BoundsR, W.BoundsB);
  C := N.Find('customEnvelopeWarp');
  if C <> nil then
  begin
    MP := C.Find('meshPoints');
    if MP <> nil then
    begin
      HX := MP.Find('Hrzn');
      VY := MP.Find('Vrtc');
      (* ---- smart15: a split grid ('quiltWarp') ---- *)
      if (C.Find('quiltSliceX') <> nil) or (C.Find('quiltSliceY') <> nil) then
      begin
        if not QuiltFromDesc(N, C, HX, VY, W) then
        begin
          Why := 'a warp with a split grid this program cannot read';
          Result := False;
        end;
      end
      else
      (* ---- end smart15 ---- *)
      if (HX <> nil) and (VY <> nil) and (Length(HX.Doubles) = 16) and (Length(VY.Doubles) = 16) then
      begin
        for I := 0 to 15 do W.Mesh[I] := FPoint(HX.Doubles[I], VY.Doubles[I]);
        W.HasMesh := True;
      end
      else if (HX <> nil) or (VY <> nil) then
      begin
        Why := 'a warp with a split grid';
        Result := False;
      end;
    end
    else if (C.Find('quiltSliceX') <> nil) or (C.Find('quiltSliceY') <> nil) then
    begin
      Why := 'a warp with a split grid';
      Result := False;
    end;
  end;
  if (Integer(N.GetInt('uOrder', 4)) <> 4) or (Integer(N.GetInt('vOrder', 4)) <> 4) then
  begin
    Why := 'a warp of another order';
    Result := False;
  end;
  if not SmartWarpStyleKnown(W.Style) then
  begin
    Why := 'the warp style ' + W.Style;
    Result := False;
  end;
  if (W.Style = 'warpCustom') and not W.HasMesh then
  begin
    Why := 'a custom warp without its mesh';
    Result := False;
  end;
end;

procedure SetUnitFloats(Parent: TPsdDescNode; const Key: string; const V: array of Double);
var
  N: TPsdDescNode;
  I, K: Integer;
begin
  K := Parent.IndexOf(Key);
  if K >= 0 then Parent.Delete(K);
  N := TPsdDescNode.Create(Key, 'UnFl');
  N.Units := '#Pxl';
  SetLength(N.Doubles, Length(V));
  for I := 0 to High(V) do N.Doubles[I] := V[I];
  Parent.Add(N);
end;

(* ---- smart15 ---- *)
procedure QuiltToDesc(const W: TSmartWarp; N: TPsdDescNode);
var
  C, A: TPsdDescNode;
  HX, VY: array of Double;
  I: Integer;
begin
  N.SetInt('deformNumRows', 3 * W.QRows + 1);
  N.SetInt('deformNumCols', 3 * W.QCols + 1);
  C := N.AddObj('customEnvelopeWarp', 'customEnvelopeWarp');
  A := C.AddObj('quiltSliceX', 'UntF');
  A.Typ := 'ObAr';
  SetUnitFloats(A, 'quiltSliceX', W.SliceX);
  A := C.AddObj('quiltSliceY', 'UntF');
  A.Typ := 'ObAr';
  SetUnitFloats(A, 'quiltSliceY', W.SliceY);
  A := C.AddObj('meshPoints', 'rationalPoint');
  A.Typ := 'ObAr';
  SetLength(HX, Length(W.QMesh));
  SetLength(VY, Length(W.QMesh));
  for I := 0 to High(W.QMesh) do
  begin
    HX[I] := W.QMesh[I].X;
    VY[I] := W.QMesh[I].Y;
  end;
  SetUnitFloats(A, 'Hrzn', HX);
  SetUnitFloats(A, 'Vrtc', VY);
end;

procedure SmartWarpQuiltPlainToDesc(const W: TSmartWarp; N: TPsdDescNode);
var
  B: TPsdDescNode;
begin
  N.SetEnum('warpStyle', 'warpStyle', 'warpNone');
  N.SetDbl('warpValue', W.Value);
  N.SetDbl('warpPerspective', W.PerspH);
  N.SetDbl('warpPerspectiveOther', W.PerspV);
  if W.Vertical then N.SetEnum('warpRotate', 'Ornt', 'Vrtc') else N.SetEnum('warpRotate', 'Ornt', 'Hrzn');
  B := N.AddObj('bounds', 'classFloatRect');
  B.SetUnit('Top ', '#Pxl', W.BoundsT);
  B.SetUnit('Left', '#Pxl', W.BoundsL);
  B.SetUnit('Btom', '#Pxl', W.BoundsB);
  B.SetUnit('Rght', '#Pxl', W.BoundsR);
  N.SetInt('uOrder', 4);
  N.SetInt('vOrder', 4);
end;
(* ---- end smart15 ---- *)

procedure SmartWarpToDesc(const W: TSmartWarp; N: TPsdDescNode);
var
  B, C, MP: TPsdDescNode;
  HX, VY: array[0..15] of Double;
  I: Integer;
begin
  N.SetEnum('warpStyle', 'warpStyle', W.Style);
  N.SetDbl('warpValue', W.Value);
  N.SetDbl('warpPerspective', W.PerspH);
  N.SetDbl('warpPerspectiveOther', W.PerspV);
  if W.Vertical then N.SetEnum('warpRotate', 'Ornt', 'Vrtc') else N.SetEnum('warpRotate', 'Ornt', 'Hrzn');
  B := N.AddObj('bounds', 'classFloatRect');
  B.SetUnit('Top ', '#Pxl', W.BoundsT);
  B.SetUnit('Left', '#Pxl', W.BoundsL);
  B.SetUnit('Btom', '#Pxl', W.BoundsB);
  B.SetUnit('Rght', '#Pxl', W.BoundsR);
  N.SetInt('uOrder', 4);
  N.SetInt('vOrder', 4);
  (* ---- smart15: a split grid: 'deformNumRows' / 'Cols', the slices ---- *)
  if SmartWarpIsQuilt(W) then
  begin
    QuiltToDesc(W, N);
    Exit;
  end;
  (* ---- end smart15 ---- *)
  C := N.AddObj('customEnvelopeWarp', 'customEnvelopeWarp');
  MP := C.AddObj('meshPoints', 'rationalPoint');
  MP.Typ := 'ObAr'; (* smartui: Photoshop writes an object array *)
  for I := 0 to 15 do
  begin
    HX[I] := W.Mesh[I].X;
    VY[I] := W.Mesh[I].Y;
  end;
  SetUnitFloats(MP, 'Hrzn', HX);
  SetUnitFloats(MP, 'Vrtc', VY);
end;

(* ---- .fxp ---- *)

procedure WF(var B: TBytes; V: Single);
var
  N: Integer;
begin
  N := Length(B);
  SetLength(B, N + 4);
  Move(V, B[N], 4);
end;

function RF(const B: TBytes; var P: Integer; E: Integer; out V: Single): Boolean;
begin
  Result := P + 4 <= E;
  if not Result then
  begin
    V := 0;
    Exit;
  end;
  Move(B[P], V, 4);
  Inc(P, 4);
end;

(* version byte, style as a length-prefixed ASCII string, the numbers *)
function SmartWarpToBytes(const W: TSmartWarp): TBytes;
var
  I, N: Integer;
  S: AnsiString;
begin
  S := AnsiString(W.Style);
  Result := nil;
  SetLength(Result, 2 + Length(S));
  Result[0] := 1;
  Result[1] := Length(S);
  for I := 1 to Length(S) do Result[1 + I] := Ord(S[I]);
  WF(Result, W.Value);
  WF(Result, W.PerspH);
  WF(Result, W.PerspV);
  WF(Result, W.BoundsL);
  WF(Result, W.BoundsT);
  WF(Result, W.BoundsR);
  WF(Result, W.BoundsB);
  N := Length(Result);
  SetLength(Result, N + 1);
  Result[N] := Ord(W.Vertical) or (Ord(W.HasMesh) shl 1);
  for I := 0 to 15 do
  begin
    WF(Result, W.Mesh[I].X);
    WF(Result, W.Mesh[I].Y);
  end;
  (* ---- smart15: a split grid follows ('Q', columns, rows, slices,
     points; older readers stop before it) ---- *)
  if SmartWarpIsQuilt(W) then
  begin
    N := Length(Result);
    SetLength(Result, N + 1);
    Result[N] := Ord('Q');
    WF(Result, W.QCols);
    WF(Result, W.QRows);
    for I := 0 to High(W.SliceX) do WF(Result, W.SliceX[I]);
    for I := 0 to High(W.SliceY) do WF(Result, W.SliceY[I]);
    for I := 0 to High(W.QMesh) do
    begin
      WF(Result, W.QMesh[I].X);
      WF(Result, W.QMesh[I].Y);
    end;
  end;
  (* ---- end smart15 ---- *)
end;

function SmartWarpFromBytes(const B: TBytes; var P: Integer; E: Integer; out W: TSmartWarp): Boolean;
var
  I, L: Integer;
  S: string;
  X, Y: Single;
  Fl: Byte;
  Q: TSmartWarp; (* smart15 *)
begin
  W := SmartWarpNone;
  Result := False;
  if (P + 2 > E) or (B[P] <> 1) then Exit;
  L := B[P + 1];
  Inc(P, 2);
  if P + L > E then Exit;
  S := '';
  for I := 0 to L - 1 do S := S + Chr(B[P + I]);
  Inc(P, L);
  W.Style := S;
  if not (RF(B, P, E, W.Value) and RF(B, P, E, W.PerspH) and RF(B, P, E, W.PerspV) and
    RF(B, P, E, W.BoundsL) and RF(B, P, E, W.BoundsT) and RF(B, P, E, W.BoundsR) and
    RF(B, P, E, W.BoundsB)) then Exit;
  if P + 1 > E then Exit;
  Fl := B[P];
  Inc(P);
  W.Vertical := (Fl and 1) <> 0;
  W.HasMesh := (Fl and 2) <> 0;
  for I := 0 to 15 do
  begin
    if not (RF(B, P, E, X) and RF(B, P, E, Y)) then Exit;
    W.Mesh[I] := FPoint(X, Y);
  end;
  Result := True;
  (* ---- smart15: a split grid ---- *)
  if (P < E) and (B[P] = Ord('Q')) then
  begin
    Inc(P);
    if not (RF(B, P, E, X) and RF(B, P, E, Y)) then Exit;
    if (X < 1) or (Y < 1) or (X > 64) or (Y > 64) then Exit;
    Q := W;
    Q.QCols := Round(X);
    Q.QRows := Round(Y);
    SetLength(Q.SliceX, Q.QCols + 1);
    SetLength(Q.SliceY, Q.QRows + 1);
    SetLength(Q.QMesh, (3 * Q.QCols + 1) * (3 * Q.QRows + 1));
    for I := 0 to Q.QCols do begin if not RF(B, P, E, X) then Exit; Q.SliceX[I] := X; end;
    for I := 0 to Q.QRows do begin if not RF(B, P, E, X) then Exit; Q.SliceY[I] := X; end;
    for I := 0 to High(Q.QMesh) do
    begin
      if not (RF(B, P, E, X) and RF(B, P, E, Y)) then Exit;
      Q.QMesh[I] := FPoint(X, Y);
    end;
    W := Q;
  end;
  (* ---- end smart15 ---- *)
end;

end.
