program TestWarp11;

(*
  warp11: synthetic checks of the preset envelopes of ImgTextWarp (the
  4 x 4 bezier meshes fitted to Photoshop-made warped text) and of their
  use by warped smart objects (ImgSmartWarp). No external files: every
  expected value is worked out here from the construction.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Math, ImgCore, ImgTextWarp, ImgSmartWarp;

var
  NPass, NFail: Integer;

procedure Check(Ok: Boolean; const Name: string);
begin
  if Ok then Inc(NPass)
  else
  begin
    Inc(NFail);
    WriteLn('FAIL: ', Name);
  end;
end;

function Near(A, B: Double; Tol: Double = 1e-6): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

function MkW(St: TTxWarpStyle; Bend: Double): TTxWarp;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Style := St;
  Result.Bend := Bend;
  Result.L := 10;
  Result.T := -30;
  Result.R := 190;
  Result.B := 10;
end;

procedure Pt(const W: TTxWarp; U, V: Double; out X, Y: Double);
begin
  TxWarpPoint(W, W.L + (W.R - W.L) * U, W.T + (W.B - W.T) * V, X, Y);
end;

procedure TestArcs;
var
  W: TTxWarp;
  X, Y, X2, Y2, Th, Rd, Sag, Wd, H: Double;
begin
  Wd := 180;
  H := 40;
  Th := 0.5 * Pi / 2;
  Rd := Wd / 2 / Sin(Th);
  Sag := Rd * (1 - Cos(Th)); (* = W/2 tan(Th/2) *)
  (* Arc: bottom corners stay, the bottom edge's middle on the circle *)
  W := MkW(twArc, 0.5);
  Pt(W, 0, 1, X, Y);
  Check(Near(X, 10) and Near(Y, 10), 'arc: bottom-left corner stays');
  Pt(W, 1, 1, X, Y);
  Check(Near(X, 190) and Near(Y, 10), 'arc: bottom-right corner stays');
  Pt(W, 0.5, 1, X, Y);
  Check(Near(X, 100) and Near(Y, 10 - Sag, 1e-6), 'arc: bottom edge bends up by R (1 - cos)');
  (* the top-left corner one box height out along the radius *)
  Pt(W, 0, 0, X, Y);
  Check(Near(X, 10 - H * Sin(Th), 1e-6) and Near(Y, 10 - H * Cos(Th), 1e-6), 'arc: top corner on the radius, H out');
  Pt(W, 0.5, 0, X, Y);
  Check(Near(Y, 10 + Rd * Cos(Th) - (Rd + H), 1e-6), 'arc: top edge on the concentric circle');
  (* a quarter of the bottom edge lies on the circle within the cubic's error *)
  Pt(W, 0.25, 1, X, Y);
  Check(Abs(Sqrt(Sqr(X - 100) + Sqr(Y - (10 + Rd * Cos(Th)))) - Rd) < 0.002 * Rd, 'arc: the edge follows the circle');
  (* negative: upside down, top corners stay *)
  W := MkW(twArc, -0.5);
  Pt(W, 0, 0, X, Y);
  Pt(W, 0.5, 0, X2, Y2);
  Check(Near(X, 10) and Near(Y, -30) and Near(Y2, -30 + Sag, 1e-6), 'arc -50: top corners stay, top edge sags');
  (* Arc Lower / Upper / Bulge *)
  W := MkW(twArcLower, 0.5);
  Pt(W, 0.5, 0, X, Y);
  Pt(W, 0.5, 1, X2, Y2);
  Check(Near(Y, -30) and Near(X2, 100) and Near(Y2, 10 + Sag, 1e-6), 'arc lower: top straight, bottom down by the sagitta');
  W := MkW(twArcUpper, 0.5);
  Pt(W, 0.5, 0, X, Y);
  Pt(W, 0.5, 1, X2, Y2);
  Check(Near(Y, -30 - Sag, 1e-6) and Near(Y2, 10), 'arc upper: top up by the sagitta, bottom straight');
  W := MkW(twBulge, 0.5);
  Pt(W, 0.5, 0, X, Y);
  Pt(W, 0.5, 1, X2, Y2);
  Check(Near(Y, -30 - Sag, 1e-6) and Near(Y2, 10 + Sag, 1e-6), 'bulge: top up, bottom down');
  W := MkW(twBulge, -0.5);
  Pt(W, 0.5, 0, X, Y);
  Check(Near(Y, -30 + Sag, 1e-6), 'bulge -50: top down');
  W := MkW(twArch, 0.5);
  Pt(W, 0.5, 0, X, Y);
  Pt(W, 0.5, 1, X2, Y2);
  Check(Near(Y, -30 - Sag, 1e-6) and Near(Y2, 10 - Sag, 1e-6), 'arch: both edges up');
  (* shells: the straight edge stays, the arc edge's corners move out *)
  W := MkW(twShellUpper, 0.5);
  Pt(W, 0.5, 1, X, Y);
  Pt(W, 0, 0, X2, Y2);
  Check(Near(Y, 10) and Near(X, 100) and Near(X2, 10 - H * Sin(Th), 1e-6) and Near(Y2, 10 - H * Cos(Th), 1e-6),
    'shell upper: bottom straight, top corner as Arc''s');
  W := MkW(twShellLower, 0.5);
  Pt(W, 0.5, 0, X, Y);
  Pt(W, 0, 1, X2, Y2);
  Check(Near(Y, -30) and Near(X2, 10 - H * Sin(Th), 1e-6) and Near(Y2, -30 + H * Cos(Th), 1e-6),
    'shell lower: top straight, bottom corner out');
  (* text13: Photoshop's Shell Upper -50 % keeps the top corners and arcs
     the top edge into the box (Patchy's construction) *)
  W := MkW(twShellUpper, -0.5);
  Pt(W, 0, 0, X, Y);
  Pt(W, 0.5, 0, X2, Y2);
  Check(Near(X, 10) and Near(Y, -30) and (Y2 > -30 + 1), 'shell upper -50: top edge into the box');
end;

procedure TestLinear;
var
  W: TTxWarp;
  X, Y, D: Double;
begin
  D := 2 * 0.5 * 40;
  (* Flag: the rows' offset is 3 D u (1 - u) (2u - 1) *)
  W := MkW(twFlag, 0.5);
  Pt(W, 0.25, 0, X, Y);
  Check(Near(Y, -30 + 3 * D * 0.25 * 0.75 * (-0.5), 1e-6) and Near(X, 55), 'flag: the edge rises on the left');
  Pt(W, 0.25, 1, X, Y);
  Check(Near(Y, 10 + 3 * D * 0.25 * 0.75 * (-0.5), 1e-6), 'flag: every row alike');
  Pt(W, 0.5, 0.5, X, Y);
  Check(Near(Y, -10) and Near(X, 100), 'flag: the middle stays');
  (* Wave: edges straight, the middle moved by 3/4 x 2/3 D x (B1 - B2) *)
  W := MkW(twWave, 0.5);
  Pt(W, 0.25, 0, X, Y);
  Check(Near(Y, -30), 'wave: the top edge stays straight');
  Pt(W, 0.25, 0.5, X, Y);
  Check(Near(Y, -10 + 0.75 * 2 / 3 * D * (0.421875 - 0.140625), 1e-6), 'wave: the middle row waves');
  (* Rise: the left edge down by D, the right edge where it was *)
  W := MkW(twRise, 0.5);
  Pt(W, 0, 0.5, X, Y);
  Check(Near(Y, -10 + D), 'rise: left edge down by 2 bend H');
  Pt(W, 1, 0.5, X, Y);
  Check(Near(Y, -10), 'rise: right edge stays');
  (* Fish: the top's left half up, the bottom's left half down *)
  W := MkW(twFish, 0.5);
  Pt(W, 0.25, 0, X, Y);
  Check(Near(Y, -30 + 3 * D * 0.25 * 0.75 * (-0.5), 1e-6), 'fish: head top up');
  Pt(W, 0.25, 1, X, Y);
  Check(Near(Y, 10 - 3 * D * 0.25 * 0.75 * (-0.5), 1e-6), 'fish: head bottom down');
  (* Inflate: the top edge's middle up by 3/4 of bend / 3 of the height *)
  W := MkW(twInflate, 0.5);
  Pt(W, 0.5, 0, X, Y);
  Check(Near(Y, -30 - 0.75 * 40 / 6, 1e-6), 'inflate: top edge out');
  Pt(W, 0, 0.5, X, Y);
  Check(Near(X, 10 - 0.75 * 180 / 6, 1e-6), 'inflate: sides out');
  Pt(W, 0.5, 0.5, X, Y);
  Check(Near(X, 100) and Near(Y, -10), 'inflate: centre stays');
  W := MkW(twSqueeze, 0.5);
  Pt(W, 0, 0.5, X, Y);
  Check(Near(X, 10 + 0.75 * 180 / 6, 1e-6), 'squeeze: sides in');
  Pt(W, 0.5, 0, X, Y);
  Check(Near(Y, -30 - 0.75 * 40 / 6, 1e-6), 'squeeze: top edge out');
  (* Fisheye: corners and the middle stay, the middle row widens *)
  W := MkW(twFishEye, 0.5);
  Pt(W, 0.5, 0.5, X, Y);
  Check(Near(X, 100) and Near(Y, -10), 'fisheye: centre stays');
  Pt(W, 0.25, 0.5, X, Y);
  Check(X < 55, 'fisheye: magnified about the centre');
  Pt(W, 0, 0, X, Y);
  Check(Near(X, 10) and Near(Y, -30), 'fisheye: corners stay');
  (* Twist: edges and centre stay, the inside turns *)
  W := MkW(twTwist, 0.5);
  Pt(W, 0.5, 0.5, X, Y);
  Check(Near(X, 100) and Near(Y, -10), 'twist: centre stays');
  Pt(W, 0.5, 0, X, Y);
  Check(Near(X, 100) and Near(Y, -30), 'twist: edges stay');
  Pt(W, 0.5, 0.25, X, Y);
  Check(X > 105, 'twist: above the centre moves right (clockwise)');
end;

procedure TestGeneral;
var
  W: TTxWarp;
  St: TTxWarpStyle;
  X, Y, X2, Y2, UX, UY, Err, Bd: Double;
  I, J, K: Integer;
  Ok, Ok2: Boolean;
  P, Q: TTxWarpMesh;
begin
  (* tiny bends are nearly the identity, for every style *)
  Ok := True;
  for St := Succ(twNone) to High(TTxWarpStyle) do
  begin
    W := MkW(St, 1e-5);
    for I := 0 to 4 do
    begin
      Pt(W, I / 4, I / 5, X, Y);
      if not Near(X, 10 + 180 * I / 4, 0.05) or not Near(Y, -30 + 40 * I / 5, 0.05) then Ok := False;
    end;
  end;
  Check(Ok, 'every style: bend 0.001 % is (nearly) the identity');
  (* the inverse finds every point back, bends -50 .. 50, both orientations
     (at stronger bends some envelopes fold over on a box this flat: Arc
     Lower's edge, for one, rises above the top edge) *)
  Ok := True;
  Err := 0;
  for St := Succ(twNone) to High(TTxWarpStyle) do
    for K := 0 to 7 do
    begin
      Bd := -0.5 + (K div 2) / 3; (* -0.5, -1/6, 1/6, 0.5 *)
      (* text13: Photoshop's shells at -50 % fold over on a box this flat
         (the edge's arc rises above the row before it) *)
      if (St in [twShellLower, twShellUpper]) and (Bd < -0.4) then Continue;
      W := MkW(St, Bd);
      W.Vertical := Odd(K);
      if W.Vertical then
      begin
        W.L := -30; W.T := 10; W.R := 10; W.B := 190;
      end;
      for I := 0 to 6 do
        for J := 0 to 3 do
        begin
          X := W.L + (W.R - W.L) * (0.05 + 0.9 * I / 6);
          Y := W.T + (W.B - W.T) * (0.1 + 0.8 * J / 3);
          if W.Vertical then
          begin
            X := W.L + (W.R - W.L) * (0.1 + 0.8 * J / 3);
            Y := W.T + (W.B - W.T) * (0.05 + 0.9 * I / 6);
          end;
          TxWarpPoint(W, X, Y, X2, Y2);
          UX := X2;
          UY := Y2;
          if not TxUnwarpPoint(W, X2, Y2, UX, UY) then Ok := False
          else Err := Max(Err, Max(Abs(UX - X), Abs(UY - Y)));
        end;
    end;
  Check(Ok and (Err < 0.1), Format('every style: the inverse (max error %.4f)', [Err]));
  (* full bends stay finite *)
  Ok := True;
  for St := Succ(twNone) to High(TTxWarpStyle) do
    for K := -1 to 1 do
    begin
      W := MkW(St, K);
      Pt(W, 0.3, 0.7, X, Y);
      if IsNan(X) or IsNan(Y) or (Abs(X) > 1e4) or (Abs(Y) > 1e4) then Ok := False;
    end;
  Check(Ok, 'every style: bends -100 / 100 stay finite');
  (* vertical orientation: the same envelope with x and y swapped *)
  W := MkW(twFlag, 0.5);
  W.Vertical := True;
  W.L := -30; W.T := 10; W.R := 10; W.B := 190;
  TxWarpPoint(W, -20, 60, X, Y);
  W := MkW(twFlag, 0.5);
  TxWarpPoint(W, 60, -20, X2, Y2);
  Check(Near(X, Y2) and Near(Y, X2), 'vertical orientation swaps the axes');
  (* outside the box the envelope goes straight on (no folding) *)
  W := MkW(twBulge, 0.8);
  Ok2 := True;
  Pt(W, 1, 0.5, X, Y);
  for I := 1 to 10 do
  begin
    Pt(W, 1 + I * 0.05, 0.5, X2, Y2);
    if X2 <= X then Ok2 := False;
    X := X2;
  end;
  Check(Ok2, 'outside the box: straight on, monotonic');
  (* TxWarpPointMesh with the mesh of TxWarpMeshOf = TxWarpPoint *)
  W := MkW(twTwist, -0.7);
  W.HDist := 0.3;
  TxWarpMeshOf(W, P);
  TxWarpPointMesh(W, P, 77, -3, X, Y);
  TxWarpPoint(W, 77, -3, X2, Y2);
  Check(Near(X, X2) and Near(Y, Y2), 'the prepared envelope gives the same point');
  (* horizontal distortion > 0: the right side taller than the left *)
  W := MkW(twArcLower, 0.0);
  W.HDist := 0.5;
  Pt(W, 0, 0, X, Y);
  Pt(W, 0, 1, X2, Y2);
  UX := Y2 - Y;
  Pt(W, 1, 0, X, Y);
  Pt(W, 1, 1, X2, Y2);
  (* text13: Photoshop's columns scaled by 1 + (2 u - 1) h *)
  Check((Y2 - Y > UX) and Near(Y2 - Y, 40 * 1.5, 1e-6) and Near(UX, 40 * 0.5, 1e-6), 'horizontal distortion: right side taller');
  W := MkW(twArcLower, 0.0);
  W.VDist := 0.5;
  Pt(W, 0, 1, X, Y);
  Pt(W, 1, 1, X2, Y2);
  (* text13: Photoshop's rows scaled by 1 + (2 v - 1) v' *)
  Check(Near(X2 - X, 180 * 1.5, 1e-6), 'vertical distortion: the bottom wider');
  (* the mesh of a preset: the corners of the straight styles stay *)
  TxPresetMesh(twSqueeze, 0.5, 0, 0, 90, 30, Q);
  Check(Near(Q[0].X, 0) and Near(Q[3].X, 90) and Near(Q[12].Y, 30) and Near(Q[15].Y, 30), 'squeeze mesh: corners stay');
end;

procedure TestSmart;
var
  S: TSmartWarp;
  W: TTxWarp;
  P: TFPoint;
  X, Y: Double;
begin
  (* a smart object's preset without a mesh uses the same envelope *)
  S := SmartWarpNone;
  S.Style := 'warpBulge';
  S.Value := 40;
  S.BoundsL := 0; S.BoundsT := 0; S.BoundsR := 120; S.BoundsB := 50;
  S.Mesh := SmartWarpFlatMesh(0, 0, 120, 50);
  P := SmartWarpEval(S, 0.3, 0.2);
  FillChar(W, SizeOf(W), 0);
  W.Style := twBulge;
  W.Bend := 0.4;
  W.L := 0; W.T := 0; W.R := 120; W.B := 50;
  TxWarpPoint(W, 36, 10, X, Y);
  Check(Near(P.X, X, 1e-4) and Near(P.Y, Y, 1e-4), 'smart object preset = the text envelope');
  S.Style := 'warpRise';
  P := SmartWarpEval(S, 0, 1);
  Check(Near(P.Y, 50 + 2 * 0.4 * 50, 1e-4), 'smart object rise: left edge down by 2 bend H');
end;

begin
  NPass := 0;
  NFail := 0;
  TestArcs;
  TestLinear;
  TestGeneral;
  TestSmart;
  WriteLn('TestWarp11: ', NPass, ' passed, ', NFail, ' failed');
  if NFail > 0 then Halt(1);
end.
