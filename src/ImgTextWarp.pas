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

  warp11 (round 11): every preset is a 4 x 4 bicubic bezier envelope
  over the warp box (TxPresetMesh), fitted to Photoshop-made warped text:
  the 17 CC0 psd-zoo text_warp files (Photoshop 27.3, Roboto: 14 styles
  at bend 50 %, every one but Arch, plus Arc at -50 % and Arc 30 % with
  50 % horizontal / vertical distortion), by registering the unwarped glyphs through the
  envelope against Photoshop's layer alpha (the list below is that fit;
  text13 replaced it by Photoshop's constructions, see below). W, H are the box's size, Th =
  |bend| x 90 degrees; "an arc" below is the cubic bezier of a circular
  arc through the edge's corners with half angle Th (its inner points on
  the end tangents, 4/3 tan(Th/2) R from the ends):
    Arc          bend > 0: the bottom corners stay, the bottom edge an arc,
                 the top edge the concentric arc one box height further
                 out, the sides radii, the middle rows between top and
                 bottom (bend < 0: the same upside down)
    Arc Lower    the bottom edge an arc (down for bend > 0), rows between
    Arc Upper    the top edge an arc (up for bend > 0), rows between
    Bulge        both: top up, bottom down
    Arch         (no Photoshop reference) both edges bend up, rows between
    Shell Upper  Arc's top edge, the bottom edge straight, the inner points
                 unmoved, each side's first inner point a third of the way
                 down the line from the moved top corner to the bottom
                 corner and the second above the bottom corner, half way
                 down (2/3 - |bend| / 3 of the way); Shell Lower upside
                 down; a negative bend turns either upside down
                 (unverified)
    Flag         the inner columns of every row up / down by D = 2 bend H
    Wave         the edges straight, the middle rows' inner points down /
                 up by 2/3 D
    Fish         the top edge's inner points up / down by D, the bottom
                 edge's down / up, rows between
    Rise         the left two columns down by D
    Fisheye      the four inner points out to the corners' x (2/3 bend W)
                 and by 0.573 bend H, the top / bottom edges' inner points
                 out by 0.055 bend H
    Inflate      the edges' inner points out by bend / 3 of the box, the
                 inner points out by a third of that (Squeeze: the same
                 with the sides in)
    Twist        the four inner points moved round their ring, clockwise,
                 by 0.98 bend of the box
  Only bend 50 % (and Arc's -50 % and 30 %) could be measured; the
  distortions were fitted (a taper; text12: a perspective of the flat
  box for the vertical one, alpha IoU 0.465). Superseded by text13 below.
  Glyph shapes differ from Photoshop's rasterizer, so the fit was done on
  the alpha shape (alpha IoU 0.88 - 0.92 after, against 0.10 - 0.84
  before; an unwarped Roboto text compares at about 0.95).

  Earlier notes: Arc was first measured from Photoshop's pixels (an Arc of
  32 %, text in Arial Black) as an exact circular map; the other styles
  were approximations written for this program.

  text3 (round 9): Photoshop turns each preset into a 4 x 4 bezier
  envelope (what Warp > Custom shows), but the envelopes are not
  published. A search of Adobe's documentation and forums, the
  ImageMagick forum, Photopea's blog and scripting notes, psd-tools,
  ag-psd and Aspose.PSD's documentation found no exact or near-exact
  public definition of the 14 other presets (only that presets store
  warpStyle / warpValue / warpPerspective(Other) / warpRotate and custom
  warps 16 mesh points), and the PSD corpus has no warped text or
  warped smart object to measure. Without Photoshop reference pixels the
  other styles stay the approximations above (superseded by warp11).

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
  14 stay the approximations above. (Superseded by
  warp11 above: psd-zoo, CC0, has Photoshop-made files for 14 presets.)

  text13 (round 13): the constructions are now Photoshop's own, adapted
  from Patchy (MIT; see "Photoshop's own preset constructions" below),
  which reproduces the control points Photoshop 2026 bakes for all 15
  presets at bends -100 .. 100, both orientations and the distortions
  (its COM captures, within 2.4e-6 px). Low-order meshes (4 x 2 Arc,
  Arch, Bulge, Flag, Fish, Rise, Arc Lower / Upper; 4 x 3 Wave; 3 x 3
  quadratic Inflate / Squeeze) are raised to the 4 x 4 patch exactly,
  after the distortions, which scale the native rows and columns. On the
  psd-zoo references (scratch harness, our glyphs against Photoshop's
  layer alpha): horizontal distortion IoU 0.718 -> 0.851, vertical
  0.465 -> 0.727, the 14 bend-50 styles unchanged within 0.001 (the
  warp11 fits had found the same envelopes) but Shell Upper / Lower and
  Fisheye slightly closer; Patchy's own Photoshop-made
  photoshop-warp-text.psd (Squeeze -70 %, vertical, distortions 25 / -10)
  0.340 -> 0.708. Arch has no pixel reference, but its construction is
  among those Patchy pinned to Photoshop's bakes (bends -100, -50, 50,
  100). The strong distortions fold the patch over near the ends: the
  text layer draws warped text forwards through a lattice of the warp
  (ImgTextLayer), so both layers show, as in Photoshop.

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

  (* warp11: a preset's 4 x 4 bezier envelope (row by row from the top) *)
  TTxWarpPt = record
    X, Y: Double;
  end;
  TTxWarpMesh = array[0..15] of TTxWarpPt;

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
(* warp11: the envelope of the style St with bend Bd (-1 .. 1) on the box
   L, T, R, B (horizontal orientation, no distortion) *)
procedure TxPresetMesh(St: TTxWarpStyle; Bd, L, T, R, B: Double; out P: TTxWarpMesh);
(* the envelope of W (its orientation applied) *)
procedure TxWarpMeshOf(const W: TTxWarp; out P: TTxWarpMesh);
(* TxWarpPoint with the envelope of W already made *)
procedure TxWarpPointMesh(const W: TTxWarp; const P: TTxWarpMesh; X, Y: Double; out WX, WY: Double);
procedure TxWarpMeshEval(const P: TTxWarpMesh; L, T, R, B, X, Y: Double; out OX, OY: Double);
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

(* ---- warp11: Photoshop's preset envelopes ---------------------------- *)

(* the Bernstein weights of a cubic at T *)
procedure Bern4(T: Double; out B0, B1, B2, B3: Double);
var
  S: Double;
begin
  S := 1 - T;
  B0 := S * S * S;
  B1 := 3 * S * S * T;
  B2 := 3 * S * T * T;
  B3 := T * T * T;
end;

(* ---- text13: Photoshop's own preset constructions ---------------------

   Adapted from Patchy (src/core/warp_mesh.cpp, generate_style_warp_mesh
   and apply_warp_distortion; MIT licence, Copyright (c) 2026 Seth A.
   Robinson, https://github.com/SethRobinson/Patchy), whose constructions
   reproduce the control points Photoshop 2026 itself bakes for every
   preset (COM captures, max difference 2.4e-6 px). Over the box's
   width W and height H, Th = |bend| x 90 degrees, "an arc row" the cubic
   bezier of a circular arc over a horizontal chord with central angle
   2 Th (handles (4/3) tan(Th/2) R along the end tangents):
     Arc          4 x 2: the top corners swing out about the bottom
                  corners (radius H), both rows arcs (bend < 0: mirrored)
     Arc Lower    4 x 2: the top row straight, the bottom an arc row
                  (outward for bend > 0, into the box below 0); Arc Upper
                  the same mirrored
     Arch         4 x 2: both rows arcs bowing the same way
     Bulge        4 x 2: the top row up, the bottom row down
     Flag         4 x 2: the inner points -D / +D, D = 2 H bend
     Wave         4 x 3: edges straight, the middle row +D / -D
     Fish         4 x 2: the top row -D / +D, the bottom row +D / -D
     Rise         4 x 2: the left two columns down by D
     Fisheye      4 x 4: the four inner points towards their corners by
                  bend / 50
     Inflate      3 x 3 (quadratic): the edge midpoints out by (W or H)
                  bend / 2 (Squeeze: the sides in)
     Twist        4 x 4: the inner ring turned by (W, H) |bend|; the same
                  in both orientations
     Shell Lower  4 x 4: two straight rows; the third's end points turned
                  by Th about the top corners, the bottom row an arc
                  (bend < 0: into the box); Shell Upper mirrored
   The vertical orientation is the construction over (H, W) with the axes
   swapped. The distortions then scale every row about the midpoint of
   its two end points by 1 + (2 v - 1) vertical, and after that every
   column by 1 + (2 u - 1) horizontal. Lower orders are raised to the
   4 x 4 cubic patch exactly. *)

type
  TNatMesh = record
    UO, VO: Integer;
    X, Y: array[0..15] of Double;
  end;

procedure NAddRow(var M: TNatMesh; X0, X1, X2, X3, Y0, Y1, Y2, Y3: Double);
var
  K: Integer;
begin
  K := M.VO * 4;
  M.X[K] := X0; M.X[K + 1] := X1; M.X[K + 2] := X2; M.X[K + 3] := X3;
  M.Y[K] := Y0; M.Y[K + 1] := Y1; M.Y[K + 2] := Y2; M.Y[K + 3] := Y3;
  M.UO := 4;
  Inc(M.VO);
end;

procedure NIdRow(var M: TNatMesh; W, Y: Double);
begin
  NAddRow(M, 0, W / 3, 2 * W / 3, W, Y, Y, Y, Y);
end;

(* the arc row over the chord (AX, Y) .. (BX, Y), half angle Th, bulging
   up (towards -y) or down *)
procedure NArcRow(var M: TNatMesh; AX, BX, Y, Th: Double; Up: Boolean);
var
  S, C, Rd, Hd, DY: Double;
begin
  S := Sin(Th);
  C := Cos(Th);
  Rd := (BX - AX) / (2 * S);
  Hd := 4 / 3 * Tan(Th / 2) * Rd;
  if Up then DY := -Hd * S else DY := Hd * S;
  NAddRow(M, AX, AX + Hd * C, BX - Hd * C, BX, Y, Y + DY, Y + DY, Y);
end;

procedure NIdentity(var M: TNatMesh; W, H: Double; UO, VO: Integer);
var
  I, J: Integer;
begin
  M.UO := UO;
  M.VO := VO;
  for J := 0 to VO - 1 do
    for I := 0 to UO - 1 do
    begin
      M.X[J * UO + I] := W * I / (UO - 1);
      M.Y[J * UO + I] := H * J / (VO - 1);
    end;
end;

(* upside down: y -> H - y, rows reversed *)
procedure NMirror(var M: TNatMesh; H: Double);
var
  Q: TNatMesh;
  I, J: Integer;
begin
  Q := M;
  for J := 0 to M.VO - 1 do
    for I := 0 to M.UO - 1 do
    begin
      M.X[J * M.UO + I] := Q.X[(M.VO - 1 - J) * M.UO + I];
      M.Y[J * M.UO + I] := H - Q.Y[(M.VO - 1 - J) * M.UO + I];
    end;
end;

(* x and y swapped, the layout transposed *)
procedure NSwap(var M: TNatMesh);
var
  Q: TNatMesh;
  I, J: Integer;
begin
  Q := M;
  M.UO := Q.VO;
  M.VO := Q.UO;
  for J := 0 to Q.VO - 1 do
    for I := 0 to Q.UO - 1 do
    begin
      M.X[I * Q.VO + J] := Q.Y[J * Q.UO + I];
      M.Y[I * Q.VO + J] := Q.X[J * Q.UO + I];
    end;
end;

(* the horizontal construction over W x H (origin at the box's top left);
   Bend in percent *)
procedure NStyle(St: TTxWarpStyle; Bend, W, H: Double; out M: TNatMesh);
var
  Th, D, S, C, Rd, T, CornX, CornY, MX, MY: Double;
  I, J, K: Integer;
begin
  Bend := EnsureRange(Bend, -100, 100);
  Th := Abs(Bend) * Pi / 200;
  D := 2 * H * Bend / 100;
  M.UO := 4;
  M.VO := 0;
  if (Abs(Bend) < 1e-9) or (St = twNone) then
  begin
    NIdentity(M, W, H, 4, 2);
    Exit;
  end;
  case St of
    twArcLower, twArcUpper:
      begin
        NIdRow(M, W, 0);
        NArcRow(M, 0, W, H, Th, Bend < 0);
        if St = twArcUpper then NMirror(M, H);
      end;
    twFish:
      begin
        NIdRow(M, W, 0);
        NIdRow(M, W, H);
        M.Y[1] := M.Y[1] - D;
        M.Y[2] := M.Y[2] + D;
        M.Y[5] := M.Y[5] + D;
        M.Y[6] := M.Y[6] - D;
      end;
    twFishEye:
      begin
        NIdentity(M, W, H, 4, 4);
        T := Bend / 50;
        for J := 1 to 2 do
          for I := 1 to 2 do
          begin
            K := J * 4 + I;
            if I = 1 then CornX := 0 else CornX := W;
            if J = 1 then CornY := 0 else CornY := H;
            M.X[K] := M.X[K] + T * (CornX - M.X[K]);
            M.Y[K] := M.Y[K] + T * (CornY - M.Y[K]);
          end;
      end;
    twInflate, twSqueeze:
      begin
        NIdentity(M, W, H, 3, 3);
        MX := W * Bend / 200;
        MY := H * Bend / 200;
        M.Y[1] := M.Y[1] - MY;
        M.Y[7] := M.Y[7] + MY;
        if St = twInflate then
        begin
          M.X[3] := M.X[3] - MX;
          M.X[5] := M.X[5] + MX;
        end
        else
        begin
          M.X[3] := M.X[3] + MX;
          M.X[5] := M.X[5] - MX;
        end;
      end;
    twTwist:
      begin
        NIdentity(M, W, H, 4, 4);
        MX := W * Abs(Bend) / 100;
        MY := H * Abs(Bend) / 100;
        if Bend > 0 then
        begin
          M.X[5] := M.X[5] + MX;
          M.Y[6] := M.Y[6] + MY;
          M.X[10] := M.X[10] - MX;
          M.Y[9] := M.Y[9] - MY;
        end
        else
        begin
          M.Y[5] := M.Y[5] + MY;
          M.X[6] := M.X[6] - MX;
          M.Y[10] := M.Y[10] - MY;
          M.X[9] := M.X[9] + MX;
        end;
      end;
    twShellLower, twShellUpper:
      begin
        S := Sin(Th);
        C := Cos(Th);
        NIdRow(M, W, 0);
        NIdRow(M, W, H / 3);
        if Bend > 0 then
        begin
          Rd := 2 * H / 3;
          NAddRow(M, -Rd * S, W / 3, 2 * W / 3, W + Rd * S, Rd * C, 2 * H / 3, 2 * H / 3, Rd * C);
          NArcRow(M, -H * S, W + H * S, H * C, Th, False);
        end
        else
        begin
          Rd := H / 3;
          NAddRow(M, -Rd * S, W / 3, 2 * W / 3, W + Rd * S, H - Rd * C, 2 * H / 3, 2 * H / 3, H - Rd * C);
          NArcRow(M, 0, W, H, Th, True);
        end;
        if St = twShellUpper then NMirror(M, H);
      end;
    twArc:
      begin
        S := Sin(Th);
        NArcRow(M, -H * S, W + H * S, H * (1 - Cos(Th)), Th, True);
        NArcRow(M, 0, W, H, Th, True);
        if Bend < 0 then NMirror(M, H);
      end;
    twArch, twBulge:
      begin
        NArcRow(M, 0, W, 0, Th, Bend > 0);
        if St = twBulge then NArcRow(M, 0, W, H, Th, not (Bend > 0))
        else NArcRow(M, 0, W, H, Th, Bend > 0);
      end;
    twFlag:
      begin
        NIdRow(M, W, 0);
        NIdRow(M, W, H);
        M.Y[1] := M.Y[1] - D;
        M.Y[2] := M.Y[2] + D;
        M.Y[5] := M.Y[5] - D;
        M.Y[6] := M.Y[6] + D;
      end;
    twWave:
      begin
        NIdRow(M, W, 0);
        NIdRow(M, W, H / 2);
        NIdRow(M, W, H);
        M.Y[5] := M.Y[5] + D;
        M.Y[6] := M.Y[6] - D;
      end;
  else (* twRise *)
    begin
      NIdRow(M, W, 0);
      NIdRow(M, W, H);
      M.Y[0] := M.Y[0] + D;
      M.Y[1] := M.Y[1] + D;
      M.Y[4] := M.Y[4] + D;
      M.Y[5] := M.Y[5] + D;
    end;
  end;
end;

(* the distortions (HD horizontal, VD vertical, -1 .. 1): the rows first,
   each scaled about the midpoint of its end points, then the columns *)
procedure NDistort(var M: TNatMesh; HD, VD: Double);
var
  I, J, A, Z: Integer;
  MX, MY, Sc: Double;
begin
  VD := EnsureRange(VD, -1, 1);
  HD := EnsureRange(HD, -1, 1);
  if (VD <> 0) and (M.VO > 1) then
    for J := 0 to M.VO - 1 do
    begin
      A := J * M.UO;
      Z := A + M.UO - 1;
      MX := (M.X[A] + M.X[Z]) / 2;
      MY := (M.Y[A] + M.Y[Z]) / 2;
      Sc := 1 + (2 * J / (M.VO - 1) - 1) * VD;
      for I := A to Z do
      begin
        M.X[I] := MX + (M.X[I] - MX) * Sc;
        M.Y[I] := MY + (M.Y[I] - MY) * Sc;
      end;
    end;
  if (HD <> 0) and (M.UO > 1) then
    for I := 0 to M.UO - 1 do
    begin
      A := I;
      Z := (M.VO - 1) * M.UO + I;
      MX := (M.X[A] + M.X[Z]) / 2;
      MY := (M.Y[A] + M.Y[Z]) / 2;
      Sc := 1 + (2 * I / (M.UO - 1) - 1) * HD;
      for J := 0 to M.VO - 1 do
      begin
        A := J * M.UO + I;
        M.X[A] := MX + (M.X[A] - MX) * Sc;
        M.Y[A] := MY + (M.Y[A] - MY) * Sc;
      end;
    end;
end;

(* the control points of a 2 / 3 / 4 point bezier raised to 4 *)
procedure Raise4(N: Integer; const A: array of Double; out B0, B1, B2, B3: Double);
begin
  case N of
    2:
      begin
        B0 := A[0]; B1 := (2 * A[0] + A[1]) / 3; B2 := (A[0] + 2 * A[1]) / 3; B3 := A[1];
      end;
    3:
      begin
        B0 := A[0]; B1 := (A[0] + 2 * A[1]) / 3; B2 := (2 * A[1] + A[2]) / 3; B3 := A[2];
      end;
  else
    begin
      B0 := A[0]; B1 := A[1]; B2 := A[2]; B3 := A[3];
    end;
  end;
end;

(* raised to the 4 x 4 patch exactly, moved to (L, T) *)
procedure NTo4(const M: TNatMesh; L, T: Double; out P: TTxWarpMesh);
var
  RX, RY: array[0..15] of Double; (* rows raised: M.VO rows of 4 *)
  CX, CY: array[0..3] of Double;
  I, J: Integer;
begin
  for J := 0 to M.VO - 1 do
  begin
    for I := 0 to M.UO - 1 do
    begin
      CX[I] := M.X[J * M.UO + I];
      CY[I] := M.Y[J * M.UO + I];
    end;
    Raise4(M.UO, CX, RX[J * 4], RX[J * 4 + 1], RX[J * 4 + 2], RX[J * 4 + 3]);
    Raise4(M.UO, CY, RY[J * 4], RY[J * 4 + 1], RY[J * 4 + 2], RY[J * 4 + 3]);
  end;
  for I := 0 to 3 do
  begin
    for J := 0 to M.VO - 1 do
    begin
      CX[J] := RX[J * 4 + I];
      CY[J] := RY[J * 4 + I];
    end;
    Raise4(M.VO, CX, P[I].X, P[4 + I].X, P[8 + I].X, P[12 + I].X);
    Raise4(M.VO, CY, P[I].Y, P[4 + I].Y, P[8 + I].Y, P[12 + I].Y);
  end;
  for I := 0 to 15 do
  begin
    P[I].X := P[I].X + L;
    P[I].Y := P[I].Y + T;
  end;
end;

procedure TxPresetMesh(St: TTxWarpStyle; Bd, L, T, R, B: Double; out P: TTxWarpMesh);
var
  M: TNatMesh;
begin
  if (R - L <= 0) or (B - T <= 0) then NIdentity(M, R - L, B - T, 4, 2)
  else NStyle(St, Bd * 100, R - L, B - T, M);
  NTo4(M, L, T, P);
end;

(* ---- end text13 ---- *)

(* the patch at (U, V), straight on outside the unit square (along the
   edge's slope), so that the margins do not fold over *)
procedure MeshEval(const P: TTxWarpMesh; U, V: Double; out OX, OY: Double);
var
  Bu, Bv, Du, Dv: array[0..3] of Double;
  CU, CV, EU, EV, S: Double;
  I, J: Integer;
begin
  CU := EnsureRange(U, 0.0, 1.0);
  CV := EnsureRange(V, 0.0, 1.0);
  EU := U - CU;
  EV := V - CV;
  Bern4(CU, Bu[0], Bu[1], Bu[2], Bu[3]);
  Bern4(CV, Bv[0], Bv[1], Bv[2], Bv[3]);
  (* derivatives of the weights *)
  S := 1 - CU;
  Du[0] := -3 * S * S; Du[1] := 3 * S * S - 6 * S * CU; Du[2] := 6 * S * CU - 3 * CU * CU; Du[3] := 3 * CU * CU;
  S := 1 - CV;
  Dv[0] := -3 * S * S; Dv[1] := 3 * S * S - 6 * S * CV; Dv[2] := 6 * S * CV - 3 * CV * CV; Dv[3] := 3 * CV * CV;
  OX := 0;
  OY := 0;
  for J := 0 to 3 do
    for I := 0 to 3 do
    begin
      S := Bu[I] * Bv[J] + EU * Du[I] * Bv[J] + EV * Bu[I] * Dv[J];
      OX := OX + S * P[J * 4 + I].X;
      OY := OY + S * P[J * 4 + I].Y;
    end;
end;

procedure TxWarpMeshEval(const P: TTxWarpMesh; L, T, R, B, X, Y: Double; out OX, OY: Double);
begin
  MeshEval(P, (X - L) / (R - L), (Y - T) / (B - T), OX, OY);
end;

procedure TxWarpMeshOf(const W: TTxWarp; out P: TTxWarpMesh);
var
  M: TNatMesh;
  BW, BH: Double;
begin
  (* text13: Photoshop's construction (above): the style's mesh, the
     vertical orientation over the swapped box (Twist: the same in both),
     then the distortions *)
  BW := W.R - W.L;
  BH := W.B - W.T;
  if (BW <= 0) or (BH <= 0) then NIdentity(M, BW, BH, 4, 2)
  else if W.Vertical and (W.Style <> twTwist) then
  begin
    NStyle(W.Style, W.Bend * 100, BH, BW, M);
    NSwap(M);
  end
  else NStyle(W.Style, W.Bend * 100, BW, BH, M);
  NDistort(M, W.HDist, W.VDist);
  NTo4(M, W.L, W.T, P);
end;


(* ---- end warp11 ---- *)

procedure TxWarpPoint(const W: TTxWarp; X, Y: Double; out WX, WY: Double);
var
  P: TTxWarpMesh;
begin
  WX := X;
  WY := Y;
  if not TxWarpActive(W) then Exit;
  TxWarpMeshOf(W, P);
  TxWarpPointMesh(W, P, X, Y, WX, WY);
end;

procedure TxWarpPointMesh(const W: TTxWarp; const P: TTxWarpMesh; X, Y: Double; out WX, WY: Double);
var
  U, V: Double;
begin
  U := (X - W.L) / (W.R - W.L);
  V := (Y - W.T) / (W.B - W.T);
  MeshEval(P, U, V, WX, WY);
end;

function NewtonUnwarp(const W: TTxWarp; const M: TTxWarpMesh; WX, WY: Double; var X, Y: Double): Boolean;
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
    TxWarpPointMesh(W, M, X, Y, FX, FY);
    FX := FX - WX;
    FY := FY - WY;
    if (Abs(FX) < Tol) and (Abs(FY) < Tol) then Exit;
    TxWarpPointMesh(W, M, X + Hs, Y, AX, AY);
    TxWarpPointMesh(W, M, X, Y + Hs, BX, BY);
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
      TxWarpPointMesh(W, M, X - DX, Y - DY, AX, AY);
      if Sqr(AX - WX) + Sqr(AY - WY) < Res then Break;
      DX := DX / 2;
      DY := DY / 2;
    end;
    X := X - DX;
    Y := Y - DY;
  end;
  TxWarpPointMesh(W, M, X, Y, FX, FY);
  Result := (Abs(FX - WX) < 0.05) and (Abs(FY - WY) < 0.05);
end;

function TxUnwarpPoint(const W: TTxWarp; WX, WY: Double; var X, Y: Double): Boolean;
const
  GX = 12;
  GY = 6;
var
  I, J: Integer;
  PX, PY, QX, QY, D, Best, BX, BY, Mx, My: Double;
  M: TTxWarpMesh;
begin
  Result := True;
  if not TxWarpActive(W) then
  begin
    X := WX;
    Y := WY;
    Exit;
  end;
  TxWarpMeshOf(W, M);
  Mx := (W.R - W.L) * 0.25;
  My := (W.B - W.T) * 0.25;
  (* the maps can wrap around far outside the box (Arc's angle): a
     solution there is not the one wanted *)
  if NewtonUnwarp(W, M, WX, WY, X, Y) and (X >= W.L - 2 * Mx) and (X <= W.R + 2 * Mx) and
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
      TxWarpPointMesh(W, M, PX, PY, QX, QY);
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
  Result := NewtonUnwarp(W, M, WX, WY, X, Y);
end;

procedure TxWarpBounds(const W: TTxWarp; L, T, R, B: Double; out WL, WT, WR, WB: Double);
const
  N = 48;
var
  I, E: Integer;
  X, Y, PX, PY, F: Double;
  M: TTxWarpMesh;
begin
  TxWarpMeshOf(W, M);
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
      TxWarpPointMesh(W, M, X, Y, PX, PY);
      WL := Min(WL, PX);
      WT := Min(WT, PY);
      WR := Max(WR, PX);
      WB := Max(WB, PY);
    end;
  (* interior bulges (Fisheye, Twist, Inflate) *)
  for I := 0 to 8 do
    for E := 0 to 8 do
    begin
      TxWarpPointMesh(W, M, L + (R - L) * I / 8, T + (B - T) * E / 8, PX, PY);
      WL := Min(WL, PX);
      WT := Min(WT, PY);
      WR := Max(WR, PX);
      WB := Max(WB, PY);
    end;
end;

end.
