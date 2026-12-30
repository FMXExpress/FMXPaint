unit ImgTextWarp;

(*
  FMXPaint - warped text: the warp styles of Photoshop's Warp Text
  (the TySh warp descriptor: warpStyle, warpValue = bend, warpPerspective
  = horizontal distortion, warpPerspectiveOther = vertical distortion,
  warpRotate = horizontal / vertical orientation).

  A warp maps the text's own space (before the object's transform) inside
  the warp box: the layout bounds of the text (point text: the line boxes,
  paragraph text: the text box), the box Photoshop stores after the warp
  descriptor.

  Photoshop does not publish its warp formulas. Arc was measured from
  Photoshop's pixels (an Arc of 32 %, text in Arial Black): the bottom
  corners of the box stay where they are, the bottom edge becomes an arc
  through them whose half angle is bend x 90 degrees, and the box's
  vertical lines become radii (negative bends mirror it about the top
  edge). The other styles are close approximations of their shapes
  written for this program:
    Arc Lower / Upper  the bottom / top edge bends, the other stays
    Arch               both edges bend, the lines stay vertical
    Bulge              the middle swells (top up, bottom down)
    Shell Lower/Upper  as Arc Lower / Upper, the far edge narrowed
    Flag               one sine wave over the width, all lines alike
    Wave               a sine wave, stronger at the top than the bottom
    Fish               swollen head and narrowed tail
    Rise               the text rises from left to right (an S)
    Fisheye            the centre magnified, the edges fixed
    Inflate            swells in both directions
    Squeeze            the middle squeezed vertically, widened
    Twist              a swirl, strongest at the centre
  The horizontal and vertical distortions are a perspective-like taper.
  Vertical orientation applies the style along the other axis.

  text3 (round 9): Photoshop turns each preset into a 4 x 4 bezier
  envelope (what Warp > Custom shows), but the envelopes are not
  published. A search of Adobe's documentation and forums, the
  ImageMagick forum, Photopea's blog and scripting notes, psd-tools,
  ag-psd and Aspose.PSD's documentation found no exact or near-exact
  public definition of the 14 other presets (only that presets store
  warpStyle / warpValue / warpPerspective(Other) / warpRotate and custom
  warps 16 mesh points), and the PSD corpus has no warped text or
  warped smart object to measure. Without Photoshop reference pixels the
  other styles stay the approximations above.

  text4 (round 10): the Photoshop-made PSDs of other open-source PSD
  projects were searched for warped text or smart objects with a preset
  style (any warpStyle but warpNone / warpArc / warpCustom, in the TySh
  or SoLd / SoLE warp descriptors, raw bytes of every .psd / .psb):
  ag-psd (MIT; its test files have one warpArc text, warpCustom smart
  objects and one warpCylinder), psd.js (MIT), psd.rb (MIT), psd_sdk
  (BSD), psd-tools (MIT) and Adobe's generator-assets / generator-core
  test data (MIT): about 900 files, no preset other than Arc. (Aspose.PSD's
  example data, whose licence is not stated, has none either.) So no
  preset envelope could be fitted: Arc stays the measured one, the other
  14 stay the approximations above.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math;

type
  TTxWarpStyle = (twNone, twArc, twArcLower, twArcUpper, twArch, twBulge, twShellLower,
    twShellUpper, twFlag, twWave, twFish, twRise, twFishEye, twInflate, twSqueeze, twTwist);

  TTxWarp = record
    Style: TTxWarpStyle;
    Bend, HDist, VDist: Double; (* -1 .. 1 (Photoshop stores percent) *)
    Vertical: Boolean;
    L, T, R, B: Double;         (* the warp box *)
  end;

const
  TxWarpPsdNames: array[TTxWarpStyle] of string = ('warpNone', 'warpArc', 'warpArcLower',
    'warpArcUpper', 'warpArch', 'warpBulge', 'warpShellLower', 'warpShellUpper', 'warpFlag',
    'warpWave', 'warpFish', 'warpRise', 'warpFisheye', 'warpInflate', 'warpSqueeze', 'warpTwist');
  TxWarpNames: array[TTxWarpStyle] of string = ('none', 'arc', 'arc-lower', 'arc-upper', 'arch',
    'bulge', 'shell-lower', 'shell-upper', 'flag', 'wave', 'fish', 'rise', 'fisheye', 'inflate',
    'squeeze', 'twist');
  TxWarpCaptions: array[TTxWarpStyle] of string = ('None', 'Arc', 'Arc Lower', 'Arc Upper',
    'Arch', 'Bulge', 'Shell Lower', 'Shell Upper', 'Flag', 'Wave', 'Fish', 'Rise', 'Fisheye',
    'Inflate', 'Squeeze', 'Twist');
  TxWarpChoices = 'none|arc|arc-lower|arc-upper|arch|bulge|shell-lower|shell-upper|flag|wave|' +
    'fish|rise|fisheye|inflate|squeeze|twist';

(* 'warpArc' / 'arc' / 'Arc' -> the style (twNone when unknown) *)
function TxWarpStyleFromName(const S: string): TTxWarpStyle;
(* True when the warp changes anything *)
function TxWarpActive(const W: TTxWarp): Boolean;
(* the warped position of (X, Y) *)
procedure TxWarpPoint(const W: TTxWarp; X, Y: Double; out WX, WY: Double);
(* the position that warps to (WX, WY), starting the search at (X, Y)
   (pass the previous answer for nearby points); False when none was
   found *)
function TxUnwarpPoint(const W: TTxWarp; WX, WY: Double; var X, Y: Double): Boolean;
(* the box around the warped rectangle (L, T, R, B) (sampled edges) *)
procedure TxWarpBounds(const W: TTxWarp; L, T, R, B: Double; out WL, WT, WR, WB: Double);

implementation

function TxWarpStyleFromName(const S: string): TTxWarpStyle;
var
  St: TTxWarpStyle;
begin
  for St := Low(TTxWarpStyle) to High(TTxWarpStyle) do
    if SameText(S, TxWarpPsdNames[St]) or SameText(S, TxWarpNames[St]) or
      SameText(S, TxWarpCaptions[St]) then
    begin
      Result := St;
      Exit;
    end;
  Result := twNone;
end;

function TxWarpActive(const W: TTxWarp): Boolean;
begin
  Result := (W.Style <> twNone) and (W.R - W.L > 1e-6) and (W.B - W.T > 1e-6) and
    ((Abs(W.Bend) > 1e-6) or (Abs(W.HDist) > 1e-6) or (Abs(W.VDist) > 1e-6));
end;

(* the style on a box with the width along x (horizontal orientation):
   L, T, R, B the box, the point in and out *)
procedure StyleMap(St: TTxWarpStyle; Bd, L, T, R, B: Double; X, Y: Double; out OX, OY: Double);
var
  W, H, CX, CY, U, V, U2, V2, Th, Rb, Ccy, Rr, Phi, Rad, Ang, Px, Py, F, Rm, A, Hh, Fu, Fv: Double;
begin
  W := R - L;
  H := B - T;
  A := Bd * 0.4 * W;
  Hh := H / 2;
  CX := (L + R) / 2;
  CY := (T + B) / 2;
  U := (X - CX) / (W / 2);
  V := (Y - CY) / (H / 2);
  U2 := U;
  V2 := V;
  (* the falloffs stay 0 outside the box, so the maps do not fold over
     in the margins *)
  Fu := Max(0, 1 - U * U);
  Fv := Max(0, 1 - V * V);
  OX := X;
  OY := Y;
  if Abs(Bd) < 1e-9 then Exit;
  case St of
    twArc:
      begin
        Th := Abs(Bd) * Pi / 2;
        Rb := (W / 2) / Sin(Th);
        Phi := U * Th;
        if Bd > 0 then
        begin
          Ccy := B + Rb * Cos(Th);
          Rr := Rb + (B - Y);
          OX := CX + Rr * Sin(Phi);
          OY := Ccy - Rr * Cos(Phi);
        end
        else
        begin
          Ccy := T - Rb * Cos(Th);
          Rr := Rb + (Y - T);
          OX := CX + Rr * Sin(Phi);
          OY := Ccy + Rr * Cos(Phi);
        end;
        Exit;
      end;
    (* the bending styles move points by up to A (pixels): about the
       height of an Arc of the same bend *)
    twArcLower: V2 := V + A * Fu * (1 + V) / 2 / Hh;
    twArcUpper: V2 := V - A * Fu * (1 - V) / 2 / Hh;
    twArch: V2 := V - A * Fu / Hh;
    twBulge: V2 := V + 0.5 * A * Fu * V / Hh;
    twShellLower:
      begin
        V2 := V + A * Fu * (1 + V) / 2 / Hh;
        U2 := U * (1 - 0.3 * Bd * (1 - V) / 2);
      end;
    twShellUpper:
      begin
        V2 := V - A * Fu * (1 - V) / 2 / Hh;
        U2 := U * (1 - 0.3 * Bd * (1 + V) / 2);
      end;
    twFlag: V2 := V + 0.5 * A * Sin(Pi * U) / Hh;
    twWave: V2 := V + 0.5 * A * Sin(Pi * U) * (1 - 0.5 * V) / Hh;
    twFish: V2 := V + (0.5 * A * Fu * (1 - 0.6 * U) * V - 0.25 * A * Sin(Pi * U)) / Hh;
    twRise: V2 := V - 0.5 * A * Sin(Pi * U / 2) / Hh;
    twFishEye:
      begin
        Rad := Sqrt(U * U + V * V);
        if Rad < 1 then
        begin
          F := 1 + 0.5 * Bd * (1 - Rad * Rad);
          U2 := U * F;
          V2 := V * F;
        end;
      end;
    twInflate:
      begin
        U2 := U * (1 + 0.3 * Bd * Fv);
        V2 := V + 0.5 * A * Fu * V / Hh;
      end;
    twSqueeze:
      begin
        V2 := V * (1 - 0.5 * Bd * Fu);
        U2 := U * (1 + 0.3 * Bd * Fv);
      end;
    twTwist:
      begin
        Px := X - CX;
        Py := Y - CY;
        Rm := Sqrt(W * W + H * H) / 2;
        Rad := Sqrt(Px * Px + Py * Py) / Rm;
        if Rad < 1 then
        begin
          Ang := Bd * Pi / 2 * Sqr(1 - Rad);
          OX := CX + Px * Cos(Ang) - Py * Sin(Ang);
          OY := CY + Px * Sin(Ang) + Py * Cos(Ang);
        end;
        Exit;
      end;
  end;
  OX := CX + U2 * W / 2;
  OY := CY + V2 * H / 2;
end;

procedure TxWarpPoint(const W: TTxWarp; X, Y: Double; out WX, WY: Double);
var
  L, T, R, B, PX, PY, CX, CY, U, V: Double;
begin
  WX := X;
  WY := Y;
  if not TxWarpActive(W) then Exit;
  L := W.L;
  T := W.T;
  R := W.R;
  B := W.B;
  if W.Vertical then
  begin
    (* along the other axis: swap x and y *)
    StyleMap(W.Style, W.Bend, T, L, B, R, Y, X, PY, PX);
  end
  else
    StyleMap(W.Style, W.Bend, L, T, R, B, X, Y, PX, PY);
  (* distortions *)
  if (Abs(W.HDist) > 1e-9) or (Abs(W.VDist) > 1e-9) then
  begin
    CX := (L + R) / 2;
    CY := (T + B) / 2;
    U := (PX - CX) / ((R - L) / 2);
    V := (PY - CY) / ((B - T) / 2);
    (* horizontal distortion: one side taller than the other; vertical:
       one end wider *)
    PY := CY + V * (1 + 0.5 * W.HDist * U) * (B - T) / 2;
    PX := CX + U * (1 + 0.5 * W.VDist * V) * (R - L) / 2;
  end;
  WX := PX;
  WY := PY;
end;

function NewtonUnwarp(const W: TTxWarp; WX, WY: Double; var X, Y: Double): Boolean;
var
  I, K: Integer;
  Res, FX, FY, AX, AY, BX, BY, J11, J12, J21, J22, Det, DX, DY, Hs, Tol, Step: Double;
begin
  Result := True;
  Hs := 1e-3 * Max(1, Max(W.R - W.L, W.B - W.T));
  Tol := 1e-4 * Max(1, Max(W.R - W.L, W.B - W.T));
  if Tol > 0.01 then Tol := 0.01;
  Step := Min(W.R - W.L, W.B - W.T);
  for I := 0 to 39 do
  begin
    TxWarpPoint(W, X, Y, FX, FY);
    FX := FX - WX;
    FY := FY - WY;
    if (Abs(FX) < Tol) and (Abs(FY) < Tol) then Exit;
    TxWarpPoint(W, X + Hs, Y, AX, AY);
    TxWarpPoint(W, X, Y + Hs, BX, BY);
    J11 := (AX - FX - WX) / Hs;
    J21 := (AY - FY - WY) / Hs;
    J12 := (BX - FX - WX) / Hs;
    J22 := (BY - FY - WY) / Hs;
    Det := J11 * J22 - J12 * J21;
    if Abs(Det) < 1e-12 then Break;
    DX := (J22 * FX - J12 * FY) / Det;
    DY := (-J21 * FX + J11 * FY) / Det;
    (* damped: never jump further than half the box's short side, and
       halve the step while it does not get closer (kinks) *)
    if Abs(DX) > Step / 2 then DX := Sign(DX) * Step / 2;
    if Abs(DY) > Step / 2 then DY := Sign(DY) * Step / 2;
    Res := Sqr(FX) + Sqr(FY);
    for K := 0 to 7 do
    begin
      TxWarpPoint(W, X - DX, Y - DY, AX, AY);
      if Sqr(AX - WX) + Sqr(AY - WY) < Res then Break;
      DX := DX / 2;
      DY := DY / 2;
    end;
    X := X - DX;
    Y := Y - DY;
  end;
  TxWarpPoint(W, X, Y, FX, FY);
  Result := (Abs(FX - WX) < 0.05) and (Abs(FY - WY) < 0.05);
end;

function TxUnwarpPoint(const W: TTxWarp; WX, WY: Double; var X, Y: Double): Boolean;
const
  GX = 12;
  GY = 6;
var
  I, J: Integer;
  PX, PY, QX, QY, D, Best, BX, BY, Mx, My: Double;
begin
  Result := True;
  if not TxWarpActive(W) then
  begin
    X := WX;
    Y := WY;
    Exit;
  end;
  Mx := (W.R - W.L) * 0.25;
  My := (W.B - W.T) * 0.25;
  (* the maps can wrap around far outside the box (Arc's angle): a
     solution there is not the one wanted *)
  if NewtonUnwarp(W, WX, WY, X, Y) and (X >= W.L - 2 * Mx) and (X <= W.R + 2 * Mx) and
    (Y >= W.T - 2 * My) and (Y <= W.B + 2 * My) then Exit;
  (* start again from the grid point of the (slightly enlarged) box that
     lands nearest *)
  Best := 1E300;
  BX := WX;
  BY := WY;
  for I := 0 to GX do
    for J := 0 to GY do
    begin
      PX := W.L - Mx + (W.R - W.L + 2 * Mx) * I / GX;
      PY := W.T - My + (W.B - W.T + 2 * My) * J / GY;
      TxWarpPoint(W, PX, PY, QX, QY);
      D := Sqr(QX - WX) + Sqr(QY - WY);
      if D < Best then
      begin
        Best := D;
        BX := PX;
        BY := PY;
      end;
    end;
  X := BX;
  Y := BY;
  Result := NewtonUnwarp(W, WX, WY, X, Y);
end;

procedure TxWarpBounds(const W: TTxWarp; L, T, R, B: Double; out WL, WT, WR, WB: Double);
const
  N = 48;
var
  I, E: Integer;
  X, Y, PX, PY, F: Double;
begin
  WL := 1E30;
  WT := 1E30;
  WR := -1E30;
  WB := -1E30;
  for E := 0 to 3 do
    for I := 0 to N do
    begin
      F := I / N;
      case E of
        0: begin X := L + (R - L) * F; Y := T; end;
        1: begin X := L + (R - L) * F; Y := B; end;
        2: begin X := L; Y := T + (B - T) * F; end;
      else
        begin X := R; Y := T + (B - T) * F; end;
      end;
      TxWarpPoint(W, X, Y, PX, PY);
      WL := Min(WL, PX);
      WT := Min(WT, PY);
      WR := Max(WR, PX);
      WB := Max(WB, PY);
    end;
  (* interior bulges (Fisheye, Twist, Inflate) *)
  for I := 0 to 8 do
    for E := 0 to 8 do
    begin
      TxWarpPoint(W, L + (R - L) * I / 8, T + (B - T) * E / 8, PX, PY);
      WL := Min(WL, PX);
      WT := Min(WT, PY);
      WR := Max(WR, PX);
      WB := Max(WB, PY);
    end;
end;

end.
