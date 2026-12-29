unit ImgSvgRaster;

(*
  FMXPaint - vector geometry and anti-aliased scan conversion for the SVG
  renderer (pure Pascal).

  - TCurvePath: move / line / cubic / close commands; quadratic curves and
    SVG elliptical arcs (endpoint parametrisation, SVG 1.1 appendix F.6)
    become cubics.
  - Flattening to polylines with a device-space tolerance; vertices that
    are real path corners are flagged so the stroker only puts line joins
    there.
  - Stroker: every segment, join (miter with miter limit / round / bevel)
    and cap (butt / round / square) becomes a small polygon with the same
    orientation; filling them all with the non-zero rule gives their exact
    union, so translucent strokes are not doubled where pieces overlap.
    Dash arrays with offsets are applied along the flattened path first.
  - Scan conversion: 16 sub-scanlines per pixel row with exact horizontal
    area coverage, non-zero and even-odd rules, into an 8-bit coverage
    mask clipped to the output.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Math;

type
  TDPoint = record
    X, Y: Double;
  end;
  TDPointArray = array of TDPoint;
  TDoubleArray = array of Double;
  TIntArray = array of Integer;
  TBoolArray = array of Boolean;
  TByteArr = array of Byte;

  TAffine = record
    A, B, C, D, E, F: Double;   (* x' = A x + C y + E ; y' = B x + D y + F *)
  end;

  TLineJoin = (ljMiter, ljRound, ljBevel);
  TLineCap = (lcButt, lcRound, lcSquare);

  (* flattened polylines *)
  TPolyPath = class
  public
    Pts: TDPointArray;
    Corner: TBoolArray;       (* vertex is a real corner of the source path *)
    NPts: Integer;
    SubStart: TIntArray;      (* index of the first point of each subpath *)
    SubClosed: TBoolArray;
    NSub: Integer;
    procedure Clear;
    procedure MoveTo(X, Y: Double);
    procedure LineTo(X, Y: Double; IsCorner: Boolean = True);
    procedure Close;
    function SubEnd(I: Integer): Integer;   (* exclusive *)
    procedure Transform(const M: TAffine);
    procedure AddPolygon(const P: array of TDPoint);
    procedure Append(Src: TPolyPath);
    procedure Bounds(out X0, Y0, X1, Y1: Double);
  end;

  TCurvePath = class
  public
    Ops: TByteArr;            (* 0 move, 1 line, 2 cubic, 3 close *)
    Coords: TDoubleArray;
    NOps, NCoords: Integer;
    CurX, CurY, StartX, StartY: Double;
    HasCurrent: Boolean;
    (* ---- svgplus ---- *)
    (* ArcPiece[i]: op i is a later cubic of one elliptical arc command, so
       its start is not a path vertex (markers); shorter than NOps = False *)
    ArcPiece: TBoolArray;
    (* ---- end svgplus ---- *)
    procedure Clear;
    procedure MoveTo(X, Y: Double);
    procedure LineTo(X, Y: Double);
    procedure CubicTo(X1, Y1, X2, Y2, X, Y: Double);
    procedure QuadTo(X1, Y1, X, Y: Double);
    procedure ArcTo(RX, RY, XRot: Double; LargeArc, Sweep: Boolean; X, Y: Double);
    procedure Close;
    procedure AddEllipse(CX, CY, RX, RY: Double);
    procedure AddRect(X, Y, W, H, RX, RY: Double);
    function IsEmpty: Boolean;
    (* flattens after applying M; Tol is the maximum deviation after M *)
    function Flatten(const M: TAffine; Tol: Double): TPolyPath;
  end;

  TAlphaMask = record
    X0, Y0, W, H: Integer;   (* placement in the output *)
    Data: TByteArr;          (* W*H coverage values *)
  end;

  TStrokeStyle = record
    Width: Double;
    Join: TLineJoin;
    Cap: TLineCap;
    MiterLimit: Double;
    Dashes: TDoubleArray;    (* empty = solid *)
    DashOffset: Double;
  end;

function Affine(A, B, C, D, E, F: Double): TAffine;
function AffIdentity: TAffine;
(* M1 first, then M2 *)
function AffMul(const M1, M2: TAffine): TAffine;
function AffInvert(const M: TAffine; out R: TAffine): Boolean;
procedure AffApply(const M: TAffine; X, Y: Double; out OX, OY: Double); inline;
function AffScale(const M: TAffine): Double;   (* sqrt |det| *)
function DPt(X, Y: Double): TDPoint; inline;

(* Coverage of the polygons of P (device coordinates, every subpath closed)
   inside 0..ClipW x 0..ClipH. *)
procedure RasterizePoly(P: TPolyPath; ClipW, ClipH: Integer; EvenOdd: Boolean;
  out Mask: TAlphaMask);
(* Polygons that cover the stroke of P (same coordinate space as P). Tol is
   the flattening tolerance for round joins and caps in that space. *)
function StrokePolyPath(P: TPolyPath; const S: TStrokeStyle; Tol: Double): TPolyPath;
(* Applies a dash pattern; returns open subpaths *)
function DashPolyPath(P: TPolyPath; const Dashes: TDoubleArray; Offset: Double): TPolyPath;

implementation

const
  SubSamples = 16;

function DPt(X, Y: Double): TDPoint;
begin
  Result.X := X;
  Result.Y := Y;
end;

function Affine(A, B, C, D, E, F: Double): TAffine;
begin
  Result.A := A; Result.B := B; Result.C := C; Result.D := D; Result.E := E; Result.F := F;
end;

function AffIdentity: TAffine;
begin
  Result := Affine(1, 0, 0, 1, 0, 0);
end;

function AffMul(const M1, M2: TAffine): TAffine;
begin
  Result.A := M1.A * M2.A + M1.B * M2.C;
  Result.B := M1.A * M2.B + M1.B * M2.D;
  Result.C := M1.C * M2.A + M1.D * M2.C;
  Result.D := M1.C * M2.B + M1.D * M2.D;
  Result.E := M1.E * M2.A + M1.F * M2.C + M2.E;
  Result.F := M1.E * M2.B + M1.F * M2.D + M2.F;
end;

function AffInvert(const M: TAffine; out R: TAffine): Boolean;
var
  Det: Double;
begin
  Det := M.A * M.D - M.B * M.C;
  Result := Abs(Det) > 1E-14;
  if not Result then
  begin
    R := AffIdentity;
    Exit;
  end;
  R.A := M.D / Det;
  R.B := -M.B / Det;
  R.C := -M.C / Det;
  R.D := M.A / Det;
  R.E := -(M.E * R.A + M.F * R.C);
  R.F := -(M.E * R.B + M.F * R.D);
end;

procedure AffApply(const M: TAffine; X, Y: Double; out OX, OY: Double);
begin
  OX := M.A * X + M.C * Y + M.E;
  OY := M.B * X + M.D * Y + M.F;
end;

function AffScale(const M: TAffine): Double;
begin
  Result := Sqrt(Abs(M.A * M.D - M.B * M.C));
end;

{ TPolyPath }

procedure TPolyPath.Clear;
begin
  NPts := 0;
  NSub := 0;
end;

procedure TPolyPath.MoveTo(X, Y: Double);
begin
  if NSub >= Length(SubStart) then
  begin
    SetLength(SubStart, NSub * 2 + 4);
    SetLength(SubClosed, NSub * 2 + 4);
  end;
  SubStart[NSub] := NPts;
  SubClosed[NSub] := False;
  Inc(NSub);
  LineTo(X, Y, True);
end;

procedure TPolyPath.LineTo(X, Y: Double; IsCorner: Boolean);
begin
  if NSub = 0 then
  begin
    MoveTo(X, Y);
    Exit;
  end;
  if NPts >= Length(Pts) then
  begin
    SetLength(Pts, NPts * 2 + 16);
    SetLength(Corner, NPts * 2 + 16);
  end;
  Pts[NPts].X := X;
  Pts[NPts].Y := Y;
  Corner[NPts] := IsCorner;
  Inc(NPts);
end;

procedure TPolyPath.Close;
begin
  if NSub > 0 then SubClosed[NSub - 1] := True;
end;

function TPolyPath.SubEnd(I: Integer): Integer;
begin
  if I + 1 < NSub then Result := SubStart[I + 1] else Result := NPts;
end;

procedure TPolyPath.Transform(const M: TAffine);
var
  I: Integer;
  X, Y: Double;
begin
  for I := 0 to NPts - 1 do
  begin
    X := Pts[I].X;
    Y := Pts[I].Y;
    Pts[I].X := M.A * X + M.C * Y + M.E;
    Pts[I].Y := M.B * X + M.D * Y + M.F;
  end;
end;

procedure TPolyPath.AddPolygon(const P: array of TDPoint);
var
  I: Integer;
begin
  if Length(P) < 3 then Exit;
  MoveTo(P[0].X, P[0].Y);
  for I := 1 to High(P) do LineTo(P[I].X, P[I].Y);
  Close;
end;

procedure TPolyPath.Append(Src: TPolyPath);
var
  I, J: Integer;
begin
  for I := 0 to Src.NSub - 1 do
  begin
    for J := Src.SubStart[I] to Src.SubEnd(I) - 1 do
      if J = Src.SubStart[I] then MoveTo(Src.Pts[J].X, Src.Pts[J].Y)
      else LineTo(Src.Pts[J].X, Src.Pts[J].Y, Src.Corner[J]);
    if Src.SubClosed[I] then Close;
  end;
end;

procedure TPolyPath.Bounds(out X0, Y0, X1, Y1: Double);
var
  I: Integer;
begin
  if NPts = 0 then
  begin
    X0 := 0; Y0 := 0; X1 := 0; Y1 := 0;
    Exit;
  end;
  X0 := Pts[0].X; X1 := X0; Y0 := Pts[0].Y; Y1 := Y0;
  for I := 1 to NPts - 1 do
  begin
    if Pts[I].X < X0 then X0 := Pts[I].X;
    if Pts[I].X > X1 then X1 := Pts[I].X;
    if Pts[I].Y < Y0 then Y0 := Pts[I].Y;
    if Pts[I].Y > Y1 then Y1 := Pts[I].Y;
  end;
end;

{ TCurvePath }

procedure TCurvePath.Clear;
begin
  NOps := 0;
  NCoords := 0;
  HasCurrent := False;
  ArcPiece := nil;
end;

procedure AddOp(P: TCurvePath; Op: Byte);
begin
  if P.NOps >= Length(P.Ops) then SetLength(P.Ops, P.NOps * 2 + 16);
  P.Ops[P.NOps] := Op;
  Inc(P.NOps);
end;

procedure AddCoord(P: TCurvePath; V: Double);
begin
  if P.NCoords >= Length(P.Coords) then SetLength(P.Coords, P.NCoords * 2 + 32);
  P.Coords[P.NCoords] := V;
  Inc(P.NCoords);
end;

procedure TCurvePath.MoveTo(X, Y: Double);
begin
  AddOp(Self, 0);
  AddCoord(Self, X);
  AddCoord(Self, Y);
  CurX := X; CurY := Y;
  StartX := X; StartY := Y;
  HasCurrent := True;
end;

procedure TCurvePath.LineTo(X, Y: Double);
begin
  if not HasCurrent then MoveTo(CurX, CurY);
  AddOp(Self, 1);
  AddCoord(Self, X);
  AddCoord(Self, Y);
  CurX := X; CurY := Y;
end;

procedure TCurvePath.CubicTo(X1, Y1, X2, Y2, X, Y: Double);
begin
  if not HasCurrent then MoveTo(CurX, CurY);
  AddOp(Self, 2);
  AddCoord(Self, X1); AddCoord(Self, Y1);
  AddCoord(Self, X2); AddCoord(Self, Y2);
  AddCoord(Self, X); AddCoord(Self, Y);
  CurX := X; CurY := Y;
end;

procedure TCurvePath.QuadTo(X1, Y1, X, Y: Double);
begin
  CubicTo(CurX + 2 / 3 * (X1 - CurX), CurY + 2 / 3 * (Y1 - CurY),
    X + 2 / 3 * (X1 - X), Y + 2 / 3 * (Y1 - Y), X, Y);
end;

procedure TCurvePath.Close;
begin
  if not HasCurrent then Exit;
  AddOp(Self, 3);
  CurX := StartX;
  CurY := StartY;
  (* a following command without moveto starts at the subpath start *)
end;

function VecAngle(UX, UY, VX, VY: Double): Double;
var
  D: Double;
begin
  D := Sqrt((UX * UX + UY * UY) * (VX * VX + VY * VY));
  if D < 1E-300 then
  begin
    Result := 0;
    Exit;
  end;
  D := (UX * VX + UY * VY) / D;
  if D > 1 then D := 1;
  if D < -1 then D := -1;
  Result := ArcCos(D);
  if UX * VY - UY * VX < 0 then Result := -Result;
end;

procedure TCurvePath.ArcTo(RX, RY, XRot: Double; LargeArc, Sweep: Boolean; X, Y: Double);
var
  X1, Y1, CosP, SinP, DX2, DY2, X1P, Y1P, Lam, Num, Den, Coef, CXP, CYP, CX, CY: Double;
  Theta1, DTheta, T, Seg, A0, A1, Alpha, CA0, SA0, CA1, SA1: Double;
  N, I: Integer;
  P1X, P1Y, P2X, P2Y, EX, EY: Double;
  procedure Pt(UX, UY: Double; out OX, OY: Double);
  begin
    OX := CosP * RX * UX - SinP * RY * UY + CX;
    OY := SinP * RX * UX + CosP * RY * UY + CY;
  end;
begin
  if not HasCurrent then MoveTo(CurX, CurY);
  X1 := CurX;
  Y1 := CurY;
  if (Abs(X1 - X) < 1E-12) and (Abs(Y1 - Y) < 1E-12) then Exit;
  RX := Abs(RX);
  RY := Abs(RY);
  if (RX < 1E-12) or (RY < 1E-12) then
  begin
    LineTo(X, Y);
    Exit;
  end;
  CosP := Cos(DegToRad(XRot));
  SinP := Sin(DegToRad(XRot));
  DX2 := (X1 - X) / 2;
  DY2 := (Y1 - Y) / 2;
  X1P := CosP * DX2 + SinP * DY2;
  Y1P := -SinP * DX2 + CosP * DY2;
  Lam := Sqr(X1P) / Sqr(RX) + Sqr(Y1P) / Sqr(RY);
  if Lam > 1 then
  begin
    RX := RX * Sqrt(Lam);
    RY := RY * Sqrt(Lam);
  end;
  Num := Sqr(RX) * Sqr(RY) - Sqr(RX) * Sqr(Y1P) - Sqr(RY) * Sqr(X1P);
  Den := Sqr(RX) * Sqr(Y1P) + Sqr(RY) * Sqr(X1P);
  if (Num < 0) or (Den < 1E-300) then Coef := 0 else Coef := Sqrt(Num / Den);
  if LargeArc = Sweep then Coef := -Coef;
  CXP := Coef * RX * Y1P / RY;
  CYP := -Coef * RY * X1P / RX;
  CX := CosP * CXP - SinP * CYP + (X1 + X) / 2;
  CY := SinP * CXP + CosP * CYP + (Y1 + Y) / 2;
  Theta1 := VecAngle(1, 0, (X1P - CXP) / RX, (Y1P - CYP) / RY);
  DTheta := VecAngle((X1P - CXP) / RX, (Y1P - CYP) / RY, (-X1P - CXP) / RX, (-Y1P - CYP) / RY);
  if (not Sweep) and (DTheta > 0) then DTheta := DTheta - 2 * Pi
  else if Sweep and (DTheta < 0) then DTheta := DTheta + 2 * Pi;
  N := Max(1, Ceil(Abs(DTheta) / (Pi / 2) - 1E-9));
  Seg := DTheta / N;
  Alpha := 4 / 3 * Tan(Seg / 4);
  for I := 0 to N - 1 do
  begin
    A0 := Theta1 + I * Seg;
    A1 := A0 + Seg;
    CA0 := Cos(A0); SA0 := Sin(A0);
    CA1 := Cos(A1); SA1 := Sin(A1);
    Pt(CA0 - Alpha * SA0, SA0 + Alpha * CA0, P1X, P1Y);
    Pt(CA1 + Alpha * SA1, SA1 - Alpha * CA1, P2X, P2Y);
    if I = N - 1 then
    begin
      EX := X; EY := Y;
    end
    else
      Pt(CA1, SA1, EX, EY);
    CubicTo(P1X, P1Y, P2X, P2Y, EX, EY);
    (* ---- svgplus ---- *)
    if I > 0 then
    begin
      if Length(ArcPiece) < NOps then SetLength(ArcPiece, Length(Ops));
      ArcPiece[NOps - 1] := True;
    end;
    (* ---- end svgplus ---- *)
  end;
  T := 0;
  if T <> 0 then ;
end;

procedure TCurvePath.AddEllipse(CX, CY, RX, RY: Double);
const
  K = 0.5522847498307936;
begin
  MoveTo(CX + RX, CY);
  CubicTo(CX + RX, CY + K * RY, CX + K * RX, CY + RY, CX, CY + RY);
  CubicTo(CX - K * RX, CY + RY, CX - RX, CY + K * RY, CX - RX, CY);
  CubicTo(CX - RX, CY - K * RY, CX - K * RX, CY - RY, CX, CY - RY);
  CubicTo(CX + K * RX, CY - RY, CX + RX, CY - K * RY, CX + RX, CY);
  Close;
end;

procedure TCurvePath.AddRect(X, Y, W, H, RX, RY: Double);
const
  K = 0.5522847498307936;
begin
  if (RX <= 0) or (RY <= 0) then
  begin
    MoveTo(X, Y);
    LineTo(X + W, Y);
    LineTo(X + W, Y + H);
    LineTo(X, Y + H);
    Close;
    Exit;
  end;
  if RX > W / 2 then RX := W / 2;
  if RY > H / 2 then RY := H / 2;
  MoveTo(X + RX, Y);
  LineTo(X + W - RX, Y);
  CubicTo(X + W - RX + K * RX, Y, X + W, Y + RY - K * RY, X + W, Y + RY);
  LineTo(X + W, Y + H - RY);
  CubicTo(X + W, Y + H - RY + K * RY, X + W - RX + K * RX, Y + H, X + W - RX, Y + H);
  LineTo(X + RX, Y + H);
  CubicTo(X + RX - K * RX, Y + H, X, Y + H - RY + K * RY, X, Y + H - RY);
  LineTo(X, Y + RY);
  CubicTo(X, Y + RY - K * RY, X + RX - K * RX, Y, X + RX, Y);
  Close;
end;

function TCurvePath.IsEmpty: Boolean;
begin
  Result := NOps = 0;
end;

function TCurvePath.Flatten(const M: TAffine; Tol: Double): TPolyPath;
var
  I, CI, N, K: Integer;
  X0, Y0, X1, Y1, X2, Y2, X3, Y3, DD, T, MT, PX, PY: Double;
  Started: Boolean;
  SX, SY: Double;
begin
  Result := TPolyPath.Create;
  if Tol < 1E-4 then Tol := 1E-4;
  CI := 0;
  X0 := 0; Y0 := 0;
  SX := 0; SY := 0;
  Started := False;
  for I := 0 to NOps - 1 do
    case Ops[I] of
      0:
        begin
          AffApply(M, Coords[CI], Coords[CI + 1], X0, Y0);
          Inc(CI, 2);
          Result.MoveTo(X0, Y0);
          SX := X0; SY := Y0;
          Started := True;
        end;
      1:
        begin
          AffApply(M, Coords[CI], Coords[CI + 1], X1, Y1);
          Inc(CI, 2);
          if not Started then
          begin
            Result.MoveTo(X0, Y0);
            SX := X0; SY := Y0;
            Started := True;
          end;
          Result.LineTo(X1, Y1, True);
          X0 := X1; Y0 := Y1;
        end;
      2:
        begin
          AffApply(M, Coords[CI], Coords[CI + 1], X1, Y1);
          AffApply(M, Coords[CI + 2], Coords[CI + 3], X2, Y2);
          AffApply(M, Coords[CI + 4], Coords[CI + 5], X3, Y3);
          Inc(CI, 6);
          if not Started then
          begin
            Result.MoveTo(X0, Y0);
            SX := X0; SY := Y0;
            Started := True;
          end;
          (* number of segments from the second differences *)
          DD := Max(Sqrt(Sqr(X0 - 2 * X1 + X2) + Sqr(Y0 - 2 * Y1 + Y2)),
            Sqrt(Sqr(X1 - 2 * X2 + X3) + Sqr(Y1 - 2 * Y2 + Y3)));
          N := Ceil(Sqrt(0.75 * DD / Tol));
          if N < 1 then N := 1;
          if N > 1000 then N := 1000;
          for K := 1 to N do
          begin
            T := K / N;
            MT := 1 - T;
            PX := MT * MT * MT * X0 + 3 * MT * MT * T * X1 + 3 * MT * T * T * X2 + T * T * T * X3;
            PY := MT * MT * MT * Y0 + 3 * MT * MT * T * Y1 + 3 * MT * T * T * Y2 + T * T * T * Y3;
            Result.LineTo(PX, PY, K = N);
          end;
          X0 := X3; Y0 := Y3;
        end;
      3:
        begin
          if Started then Result.Close;
          X0 := SX; Y0 := SY;
          Started := False;
        end;
    end;
end;

(* ====================================================================== *)
(* scan conversion                                                        *)
(* ====================================================================== *)

type
  TEdge = record
    X0, Y0, X1, Y1, DXDY: Double;
    Dir: Integer;
  end;
  TEdgeArray = array of TEdge;
  TCross = record
    X: Double;
    Dir: Integer;
  end;
  TCrossArray = array of TCross;

procedure SortEdges(var E: TEdgeArray; N: Integer);
  procedure QS(L, R: Integer);
  var
    I, J: Integer;
    P: Double;
    T: TEdge;
  begin
    repeat
      I := L;
      J := R;
      P := E[(L + R) shr 1].Y0;
      repeat
        while E[I].Y0 < P do Inc(I);
        while E[J].Y0 > P do Dec(J);
        if I <= J then
        begin
          T := E[I]; E[I] := E[J]; E[J] := T;
          Inc(I);
          Dec(J);
        end;
      until I > J;
      if L < J then QS(L, J);
      L := I;
    until I >= R;
  end;
begin
  if N > 1 then QS(0, N - 1);
end;

procedure RasterizePoly(P: TPolyPath; ClipW, ClipH: Integer; EvenOdd: Boolean;
  out Mask: TAlphaMask);
var
  E: TEdgeArray;
  NE, I, J, K, S, E0, E1, Nxt, NAct, NC, Row, PX0, PX1, BW, Wind, IA, IB: Integer;
  Act: TIntArray;
  Cr: TCrossArray;
  BX0, BY0, BX1, BY1, YS, XA, XB, XS, Wgt: Double;
  Acc: TDoubleArray;
  Full: TDoubleArray;
  TC: TCross;
  Inside, WasInside: Boolean;
  V: Integer;
  Run: Double;
begin
  Mask.X0 := 0; Mask.Y0 := 0; Mask.W := 0; Mask.H := 0;
  Mask.Data := nil;
  if (P = nil) or (P.NPts < 2) or (ClipW <= 0) or (ClipH <= 0) then Exit;
  (* edges *)
  SetLength(E, P.NPts + P.NSub);
  NE := 0;
  for S := 0 to P.NSub - 1 do
  begin
    E0 := P.SubStart[S];
    E1 := P.SubEnd(S);
    if E1 - E0 < 2 then Continue;
    for I := E0 to E1 - 1 do
    begin
      if I + 1 < E1 then Nxt := I + 1 else Nxt := E0;
      if P.Pts[I].Y = P.Pts[Nxt].Y then Continue;
      if IsNan(P.Pts[I].X) or IsNan(P.Pts[I].Y) or IsNan(P.Pts[Nxt].X) or IsNan(P.Pts[Nxt].Y) then Continue;
      if P.Pts[I].Y < P.Pts[Nxt].Y then
      begin
        E[NE].X0 := P.Pts[I].X; E[NE].Y0 := P.Pts[I].Y;
        E[NE].X1 := P.Pts[Nxt].X; E[NE].Y1 := P.Pts[Nxt].Y;
        E[NE].Dir := 1;
      end
      else
      begin
        E[NE].X0 := P.Pts[Nxt].X; E[NE].Y0 := P.Pts[Nxt].Y;
        E[NE].X1 := P.Pts[I].X; E[NE].Y1 := P.Pts[I].Y;
        E[NE].Dir := -1;
      end;
      E[NE].DXDY := (E[NE].X1 - E[NE].X0) / (E[NE].Y1 - E[NE].Y0);
      Inc(NE);
    end;
  end;
  if NE = 0 then Exit;
  BX0 := E[0].X0; BX1 := BX0; BY0 := E[0].Y0; BY1 := E[0].Y1;
  for I := 0 to NE - 1 do
  begin
    BX0 := Min(BX0, Min(E[I].X0, E[I].X1));
    BX1 := Max(BX1, Max(E[I].X0, E[I].X1));
    BY0 := Min(BY0, E[I].Y0);
    BY1 := Max(BY1, E[I].Y1);
  end;
  if (BX1 <= 0) or (BY1 <= 0) or (BX0 >= ClipW) or (BY0 >= ClipH) then Exit;
  Mask.X0 := Max(0, Floor(BX0));
  Mask.Y0 := Max(0, Floor(BY0));
  PX1 := Min(ClipW, Ceil(BX1));
  Mask.W := PX1 - Mask.X0;
  Mask.H := Min(ClipH, Ceil(BY1)) - Mask.Y0;
  if (Mask.W <= 0) or (Mask.H <= 0) then
  begin
    Mask.W := 0;
    Mask.H := 0;
    Exit;
  end;
  SetLength(Mask.Data, Mask.W * Mask.H);
  FillChar(Mask.Data[0], Length(Mask.Data), 0);
  SortEdges(E, NE);
  BW := Mask.W;
  SetLength(Acc, BW + 2);
  SetLength(Full, BW + 2);
  SetLength(Act, NE);
  SetLength(Cr, NE);
  NAct := 0;
  Nxt := 0;
  PX0 := Mask.X0;
  Wgt := 1 / SubSamples;
  for Row := Mask.Y0 to Mask.Y0 + Mask.H - 1 do
  begin
    for I := 0 to BW + 1 do
    begin
      Acc[I] := 0;
      Full[I] := 0;
    end;
    for S := 0 to SubSamples - 1 do
    begin
      YS := Row + (S + 0.5) / SubSamples;
      (* add new edges *)
      while (Nxt < NE) and (E[Nxt].Y0 <= YS) do
      begin
        Act[NAct] := Nxt;
        Inc(NAct);
        Inc(Nxt);
      end;
      (* drop finished edges, collect crossings *)
      NC := 0;
      J := 0;
      for I := 0 to NAct - 1 do
      begin
        K := Act[I];
        if E[K].Y1 <= YS then Continue;
        Act[J] := K;
        Inc(J);
        if E[K].Y0 > YS then Continue;
        Cr[NC].X := E[K].X0 + (YS - E[K].Y0) * E[K].DXDY;
        Cr[NC].Dir := E[K].Dir;
        Inc(NC);
      end;
      NAct := J;
      if NC < 2 then Continue;
      (* insertion sort (crossings are nearly sorted between sub-scanlines) *)
      for I := 1 to NC - 1 do
      begin
        TC := Cr[I];
        J := I - 1;
        while (J >= 0) and (Cr[J].X > TC.X) do
        begin
          Cr[J + 1] := Cr[J];
          Dec(J);
        end;
        Cr[J + 1] := TC;
      end;
      Wind := 0;
      WasInside := False;
      XA := 0;
      for I := 0 to NC - 1 do
      begin
        if EvenOdd then Wind := Wind xor 1 else Inc(Wind, Cr[I].Dir);
        Inside := Wind <> 0;
        if Inside and not WasInside then
          XA := Cr[I].X
        else if WasInside and not Inside then
        begin
          XB := Cr[I].X;
          (* span [XA, XB) relative to the mask *)
          XA := XA - PX0;
          XB := XB - PX0;
          if XA < 0 then XA := 0;
          if XB > BW then XB := BW;
          if XB > XA then
          begin
            IA := Trunc(XA);
            IB := Trunc(XB);
            if IA >= BW then IA := BW - 1;
            if IA = IB then
              Acc[IA] := Acc[IA] + (XB - XA) * Wgt
            else
            begin
              Acc[IA] := Acc[IA] + (IA + 1 - XA) * Wgt;
              if IB < BW then Acc[IB] := Acc[IB] + (XB - IB) * Wgt;
              if IB > IA + 1 then
              begin
                Full[IA + 1] := Full[IA + 1] + Wgt;
                Full[IB] := Full[IB] - Wgt;
              end;
            end;
          end;
        end;
        WasInside := Inside;
      end;
    end;
    (* resolve the row *)
    Run := 0;
    K := (Row - Mask.Y0) * BW;
    for I := 0 to BW - 1 do
    begin
      Run := Run + Full[I];
      XS := Acc[I] + Run;
      V := Round(XS * 255);
      if V > 255 then V := 255;
      if V < 0 then V := 0;
      Mask.Data[K + I] := V;
    end;
  end;
end;

(* ====================================================================== *)
(* dashes and strokes                                                     *)
(* ====================================================================== *)

function DashPolyPath(P: TPolyPath; const Dashes: TDoubleArray; Offset: Double): TPolyPath;
var
  Total, Pos, SegLen, Remain, T, X, Y: Double;
  S, I, J, E0, E1, Idx, N: Integer;
  On, Started: Boolean;
  PtsX, PtsY: TDoubleArray;
  CornerF: TBoolArray;
  procedure EmitPoint(PX, PY: Double; Cn: Boolean);
  begin
    if not On then Exit;
    if not Started then
    begin
      Result.MoveTo(PX, PY);
      Started := True;
    end
    else
      Result.LineTo(PX, PY, Cn);
  end;
begin
  Result := TPolyPath.Create;
  N := Length(Dashes);
  Total := 0;
  for I := 0 to N - 1 do Total := Total + Max(0, Dashes[I]);
  if (N = 0) or (Total <= 1E-9) then
  begin
    Result.Append(P);
    Exit;
  end;
  for S := 0 to P.NSub - 1 do
  begin
    E0 := P.SubStart[S];
    E1 := P.SubEnd(S);
    if E1 - E0 < 1 then Continue;
    (* point list, closing point appended *)
    SetLength(PtsX, E1 - E0 + 1);
    SetLength(PtsY, E1 - E0 + 1);
    SetLength(CornerF, E1 - E0 + 1);
    for I := E0 to E1 - 1 do
    begin
      PtsX[I - E0] := P.Pts[I].X;
      PtsY[I - E0] := P.Pts[I].Y;
      CornerF[I - E0] := P.Corner[I];
    end;
    J := E1 - E0;
    if P.SubClosed[S] then
    begin
      PtsX[J] := P.Pts[E0].X;
      PtsY[J] := P.Pts[E0].Y;
      CornerF[J] := True;
      Inc(J);
    end;
    (* dash state at the start of the subpath *)
    Pos := Offset - Floor(Offset / Total) * Total;
    Idx := 0;
    while Pos >= Max(0, Dashes[Idx]) do
    begin
      Pos := Pos - Max(0, Dashes[Idx]);
      Idx := (Idx + 1) mod N;
    end;
    Remain := Max(0, Dashes[Idx]) - Pos;
    On := (Idx mod 2) = 0;
    Started := False;
    EmitPoint(PtsX[0], PtsY[0], True);
    for I := 1 to J - 1 do
    begin
      SegLen := Sqrt(Sqr(PtsX[I] - PtsX[I - 1]) + Sqr(PtsY[I] - PtsY[I - 1]));
      T := 0;
      while SegLen - T > Remain do
      begin
        T := T + Remain;
        X := PtsX[I - 1] + (PtsX[I] - PtsX[I - 1]) * T / SegLen;
        Y := PtsY[I - 1] + (PtsY[I] - PtsY[I - 1]) * T / SegLen;
        EmitPoint(X, Y, False);
        (* toggle *)
        Idx := (Idx + 1) mod N;
        On := (Idx mod 2) = 0;
        Started := False;
        Remain := Max(0, Dashes[Idx]);
        EmitPoint(X, Y, True);
        if Remain <= 0 then
        begin
          (* zero-length dash: keep it as a dot for round/square caps *)
          Idx := (Idx + 1) mod N;
          if On then EmitPoint(X, Y, False);
          On := (Idx mod 2) = 0;
          Started := False;
          Remain := Max(0, Dashes[Idx]);
          EmitPoint(X, Y, True);
        end;
      end;
      Remain := Remain - (SegLen - T);
      EmitPoint(PtsX[I], PtsY[I], CornerF[I]);
    end;
  end;
end;

function Orient(const P: array of TDPoint): Double;
var
  I, J: Integer;
begin
  Result := 0;
  for I := 0 to High(P) do
  begin
    J := (I + 1) mod Length(P);
    Result := Result + P[I].X * P[J].Y - P[J].X * P[I].Y;
  end;
end;

procedure AddOriented(Dst: TPolyPath; var P: array of TDPoint; N: Integer);
var
  I: Integer;
  T: TDPoint;
  A: Double;
begin
  if N < 3 then Exit;
  A := 0;
  for I := 0 to N - 1 do
    A := A + P[I].X * P[(I + 1) mod N].Y - P[(I + 1) mod N].X * P[I].Y;
  if Abs(A) < 1E-18 then Exit;
  if A < 0 then
    for I := 0 to (N div 2) - 1 do
    begin
      T := P[I];
      P[I] := P[N - 1 - I];
      P[N - 1 - I] := T;
    end;
  Dst.MoveTo(P[0].X, P[0].Y);
  for I := 1 to N - 1 do Dst.LineTo(P[I].X, P[I].Y);
  Dst.Close;
end;

procedure AddCircle(Dst: TPolyPath; CX, CY, R, Tol: Double);
var
  N, I: Integer;
  Pts: TDPointArray;
  A: Double;
begin
  if R <= 0 then Exit;
  if Tol >= R then N := 8
  else N := Ceil(Pi / ArcCos(1 - Tol / R));
  if N < 8 then N := 8;
  if N > 512 then N := 512;
  SetLength(Pts, N);
  for I := 0 to N - 1 do
  begin
    A := 2 * Pi * I / N;
    Pts[I] := DPt(CX + R * Cos(A), CY + R * Sin(A));
  end;
  AddOriented(Dst, Pts, N);
end;

function StrokePolyPath(P: TPolyPath; const S: TStrokeStyle; Tol: Double): TPolyPath;
var
  Src: TPolyPath;
  HW: Double;
  Sub, E0, E1, N, I, I0, I1, I2, K: Integer;
  XS, YS: TDoubleArray;
  Cn: TBoolArray;
  Closed: Boolean;
  Q: array[0..5] of TDPoint;
  DX, DY, L, NX0, NY0, NX1, NY1, Cross, Dot, MX, MY, Cos2, ML: Double;
  function SegNormal(A, B: Integer; out NX, NY: Double): Boolean;
  var
    LL: Double;
  begin
    NX := -(YS[B] - YS[A]);
    NY := XS[B] - XS[A];
    LL := Sqrt(NX * NX + NY * NY);
    SegNormal := LL > 1E-12;
    if LL > 1E-12 then
    begin
      NX := NX / LL * HW;
      NY := NY / LL * HW;
    end;
  end;
  procedure Cap(PI, PO: Integer);
  var
    UX, UY, LL, NXX, NYY: Double;
    CQ: array[0..3] of TDPoint;
  begin
    (* end point PI, coming from PO *)
    case S.Cap of
      lcRound: AddCircle(Result, XS[PI], YS[PI], HW, Tol);
      lcSquare:
        begin
          UX := XS[PI] - XS[PO];
          UY := YS[PI] - YS[PO];
          LL := Sqrt(UX * UX + UY * UY);
          if LL < 1E-12 then Exit;
          UX := UX / LL * HW;
          UY := UY / LL * HW;
          NXX := -UY;
          NYY := UX;
          CQ[0] := DPt(XS[PI] + NXX, YS[PI] + NYY);
          CQ[1] := DPt(XS[PI] + NXX + UX, YS[PI] + NYY + UY);
          CQ[2] := DPt(XS[PI] - NXX + UX, YS[PI] - NYY + UY);
          CQ[3] := DPt(XS[PI] - NXX, YS[PI] - NYY);
          AddOriented(Result, CQ, 4);
        end;
    end;
  end;
  procedure Join(A, B, C: Integer);
  var
    JQ: array[0..3] of TDPoint;
    Side: Double;
    UseMiter: Boolean;
  begin
    if not SegNormal(A, B, NX0, NY0) then Exit;
    if not SegNormal(B, C, NX1, NY1) then Exit;
    Cross := (XS[B] - XS[A]) * (YS[C] - YS[B]) - (YS[B] - YS[A]) * (XS[C] - XS[B]);
    Dot := NX0 * NX1 + NY0 * NY1;
    if (Abs(Cross) < 1E-12) and (Dot > 0) then Exit; (* straight on *)
    (* outer side: opposite the turn *)
    if Cross > 0 then Side := -1 else Side := 1;
    if (S.Join = ljRound) and Cn[B] then
    begin
      AddCircle(Result, XS[B], YS[B], HW, Tol);
      Exit;
    end;
    JQ[0] := DPt(XS[B], YS[B]);
    JQ[1] := DPt(XS[B] + Side * NX0, YS[B] + Side * NY0);
    JQ[2] := DPt(XS[B] + Side * NX1, YS[B] + Side * NY1);
    UseMiter := (S.Join = ljMiter) and Cn[B];
    if UseMiter then
    begin
      (* miter ratio = 1 / sin(theta/2); cos of the angle between normals *)
      Cos2 := Dot / (HW * HW);
      if Cos2 > 1 then Cos2 := 1;
      if Cos2 < -1 then Cos2 := -1;
      ML := Sqrt(2 / Max(1E-12, 1 + Cos2));
      if ML <= S.MiterLimit then
      begin
        MX := (NX0 + NX1);
        MY := (NY0 + NY1);
        L := Sqrt(MX * MX + MY * MY);
        if L > 1E-12 then
        begin
          MX := MX / L * HW * ML * Side;
          MY := MY / L * HW * ML * Side;
          JQ[3] := JQ[2];
          JQ[2] := DPt(XS[B] + MX, YS[B] + MY);
          AddOriented(Result, JQ, 4);
          Exit;
        end;
      end;
    end;
    AddOriented(Result, JQ, 3);
  end;
begin
  Result := TPolyPath.Create;
  HW := S.Width / 2;
  if HW <= 0 then Exit;
  if Length(S.Dashes) > 0 then Src := DashPolyPath(P, S.Dashes, S.DashOffset)
  else Src := P;
  try
    for Sub := 0 to Src.NSub - 1 do
    begin
      E0 := Src.SubStart[Sub];
      E1 := Src.SubEnd(Sub);
      Closed := Src.SubClosed[Sub];
      (* copy without consecutive duplicates *)
      SetLength(XS, E1 - E0 + 1);
      SetLength(YS, E1 - E0 + 1);
      SetLength(Cn, E1 - E0 + 1);
      N := 0;
      for I := E0 to E1 - 1 do
      begin
        if (N > 0) and (Abs(Src.Pts[I].X - XS[N - 1]) < 1E-9) and (Abs(Src.Pts[I].Y - YS[N - 1]) < 1E-9) then
        begin
          Cn[N - 1] := Cn[N - 1] or Src.Corner[I];
          Continue;
        end;
        XS[N] := Src.Pts[I].X;
        YS[N] := Src.Pts[I].Y;
        Cn[N] := Src.Corner[I];
        Inc(N);
      end;
      if Closed and (N > 1) and (Abs(XS[N - 1] - XS[0]) < 1E-9) and (Abs(YS[N - 1] - YS[0]) < 1E-9) then
        Dec(N);
      if N = 0 then Continue;
      if N = 1 then
      begin
        (* zero-length subpath: round and square caps draw a dot *)
        if S.Cap = lcRound then AddCircle(Result, XS[0], YS[0], HW, Tol)
        else if S.Cap = lcSquare then
        begin
          Q[0] := DPt(XS[0] - HW, YS[0] - HW);
          Q[1] := DPt(XS[0] + HW, YS[0] - HW);
          Q[2] := DPt(XS[0] + HW, YS[0] + HW);
          Q[3] := DPt(XS[0] - HW, YS[0] + HW);
          AddOriented(Result, Q, 4);
        end;
        Continue;
      end;
      (* segments *)
      if Closed then K := N else K := N - 1;
      for I := 0 to K - 1 do
      begin
        I0 := I;
        I1 := (I + 1) mod N;
        DX := XS[I1] - XS[I0];
        DY := YS[I1] - YS[I0];
        L := Sqrt(DX * DX + DY * DY);
        if L < 1E-12 then Continue;
        NX0 := -DY / L * HW;
        NY0 := DX / L * HW;
        Q[0] := DPt(XS[I0] + NX0, YS[I0] + NY0);
        Q[1] := DPt(XS[I1] + NX0, YS[I1] + NY0);
        Q[2] := DPt(XS[I1] - NX0, YS[I1] - NY0);
        Q[3] := DPt(XS[I0] - NX0, YS[I0] - NY0);
        AddOriented(Result, Q, 4);
      end;
      (* joins *)
      if Closed then
      begin
        for I := 0 to N - 1 do
        begin
          I0 := (I + N - 1) mod N;
          I2 := (I + 1) mod N;
          if N >= 3 then Join(I0, I, I2)
          else if N = 2 then Join(I0, I, I2);
        end;
      end
      else
      begin
        for I := 1 to N - 2 do Join(I - 1, I, I + 1);
        Cap(0, 1);
        Cap(N - 1, N - 2);
      end;
    end;
  finally
    if Src <> P then Src.Free;
  end;
end;

end.
