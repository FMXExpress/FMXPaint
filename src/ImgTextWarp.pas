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
  envelope against Photoshop's layer alpha. W, H are the box's size, Th =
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
  Only bend 50 % (and Arc's -50 % and 30 %) could be measured: how each
  placement grows with the bend (angles for the arcs, linear otherwise),
  negative bends other than Arc's, Arch and the vertical orientation are
  the logical continuation, not measured. The distortions taper the
  envelope's points (v scaled by 1 + 0.83 h u, u by 1 + 0.83 v' v): fitted
  to the one horizontal-distortion file, close (text12 rechecked it: alpha
  IoU 0.718; the same taper normalised by the envelope's own bounds, other
  strengths and a perspective like the vertical one below all came out
  worse, 0.12 - 0.71).
  text12 (round 12): the vertical distortion is a perspective of the flat
  box ahead of the envelope (TxVDistMap: the far edge narrower, the text
  foreshortened towards it, about 0.44 of its height at 50 %), fitted to
  the one vertical-distortion file: alpha IoU 0.209 -> 0.465, mean
  difference 3.94 -> 1.50 levels, > 8 levels 2.65 -> 1.40 % of the
  pixels. Still well short of the other styles (0.84 - 0.92): the very
  thin ends of Photoshop's text are not reproduced, and the same model
  does not fit the horizontal file, so it is a fit, not Photoshop's
  construction.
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
  (* warp11: the strength of the horizontal / vertical distortion *)
  TxWarpDistK = 0.83;

var
  (* text12: True = round 11's vertical distortion (a taper of the
     envelope), for comparisons *)
  TxVDistOld: Boolean = False;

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
(* text12: the vertical distortion's perspective of the flat warp box
   (U, V: -1 .. 1), ahead of the envelope *)
procedure TxVDistMap(D: Double; var U, V: Double);
(* a 4 x 4 envelope on the box L, T, R, B at (X, Y) (straight on outside) *)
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

(* the four control points of a circular arc from angle -Th to Th about
   (CX, CY), radius Rd, above the centre (Up: y = CY - Rd cos phi) or below
   it; left to right *)
procedure ArcCtrl(CX, CY, Rd, Th: Double; Up: Boolean; var P: TTxWarpMesh; Row: Integer);
var
  K, Sg, C, S: Double;
begin
  if Up then Sg := -1 else Sg := 1;
  K := 4 / 3 * Tan(Th / 2) * Rd;
  C := Cos(Th);
  S := Sin(Th);
  P[Row * 4].X := CX - Rd * S;
  P[Row * 4].Y := CY + Sg * Rd * C;
  P[Row * 4 + 3].X := CX + Rd * S;
  P[Row * 4 + 3].Y := P[Row * 4].Y;
  (* along the tangents at the ends *)
  P[Row * 4 + 1].X := P[Row * 4].X + K * C;
  P[Row * 4 + 1].Y := P[Row * 4].Y + K * Sg * S;
  P[Row * 4 + 2].X := P[Row * 4 + 3].X - K * C;
  P[Row * 4 + 2].Y := P[Row * 4 + 3].Y + K * Sg * S;
end;

(* the edge Row (0 top, 3 bottom) as an arc through its corners with half
   angle |Bd| x 90 degrees, bulging up (Up) or down *)
procedure EdgeArc(Bd, L, W, Y: Double; Up: Boolean; var P: TTxWarpMesh; Row: Integer);
var
  Th, Rd, CX, CY: Double;
begin
  Th := Min(Abs(Bd), 0.999) * Pi / 2;
  Rd := W / 2 / Sin(Th);
  CX := L + W / 2;
  if Up then CY := Y + Rd * Cos(Th) else CY := Y - Rd * Cos(Th);
  ArcCtrl(CX, CY, Rd, Th, Up, P, Row);
end;

(* rows 1 and 2 between rows 0 and 3 *)
procedure RowsBetween(var P: TTxWarpMesh);
var
  I, J: Integer;
begin
  for J := 1 to 2 do
    for I := 0 to 3 do
    begin
      P[J * 4 + I].X := (1 - J / 3) * P[I].X + (J / 3) * P[12 + I].X;
      P[J * 4 + I].Y := (1 - J / 3) * P[I].Y + (J / 3) * P[12 + I].Y;
    end;
end;

(* upside down about the box's middle (rows reversed, so that the text
   stays upright) *)
procedure MirrorRows(var P: TTxWarpMesh; T, B: Double);
var
  Q: TTxWarpMesh;
  I, J: Integer;
begin
  Q := P;
  for J := 0 to 3 do
    for I := 0 to 3 do
    begin
      P[J * 4 + I].X := Q[(3 - J) * 4 + I].X;
      P[J * 4 + I].Y := T + B - Q[(3 - J) * 4 + I].Y;
    end;
end;

procedure TxPresetMesh(St: TTxWarpStyle; Bd, L, T, R, B: Double; out P: TTxWarpMesh);
var
  W, H, Th, Rd, CX, CY, D, E, Sx, Ty: Double;
  I, J, K: Integer;
  C: TTxWarpPt;
begin
  W := R - L;
  H := B - T;
  for J := 0 to 3 do
    for I := 0 to 3 do
    begin
      P[J * 4 + I].X := L + W * I / 3;
      P[J * 4 + I].Y := T + H * J / 3;
    end;
  if (Abs(Bd) < 1e-9) or (W <= 0) or (H <= 0) then Exit;
  Th := Min(Abs(Bd), 0.999) * Pi / 2;
  Rd := W / 2 / Sin(Th);
  CX := L + W / 2;
  D := 2 * Bd * H;
  case St of
    twArc:
      begin
        (* bend > 0: the bottom corners stay, the bottom edge an arc through
           them, the top edge the concentric arc one box height further out,
           the sides radii; bend < 0 is the same upside down *)
        CY := B + Rd * Cos(Th);
        ArcCtrl(CX, CY, Rd + H, Th, True, P, 0);
        ArcCtrl(CX, CY, Rd, Th, True, P, 3);
        RowsBetween(P);
        if Bd < 0 then MirrorRows(P, T, B);
      end;
    twArcLower:
      begin
        EdgeArc(Bd, L, W, B, Bd < 0, P, 3);
        RowsBetween(P);
      end;
    twArcUpper:
      begin
        EdgeArc(Bd, L, W, T, Bd > 0, P, 0);
        RowsBetween(P);
      end;
    twArch:
      begin
        (* no Photoshop reference: both edges bend as Arc Upper's top edge *)
        EdgeArc(Bd, L, W, T, Bd > 0, P, 0);
        EdgeArc(Bd, L, W, B, Bd > 0, P, 3);
        RowsBetween(P);
      end;
    twBulge:
      begin
        EdgeArc(Bd, L, W, T, Bd > 0, P, 0);
        EdgeArc(Bd, L, W, B, Bd < 0, P, 3);
        RowsBetween(P);
      end;
    twShellLower, twShellUpper:
      begin
        (* Shell Upper: Arc's top edge, the bottom edge straight,
           the inner points where they were; each side as measured: its
           first inner point a third of the way down the line from the top
           corner to the bottom one, its second straight above the bottom
           corner, half way down; Shell Lower is Shell Upper upside down,
           and a negative bend turns either upside down (as Arc's; not
           measured) *)
        CY := B + Rd * Cos(Th);
        ArcCtrl(CX, CY, Rd + H, Th, True, P, 0);
        for K := 0 to 1 do
        begin
          I := 3 * K;
          C := P[I];
          Sx := L + W * I / 3;
          P[4 + I].X := C.X + (Sx - C.X) / 3;
          P[4 + I].Y := C.Y + (B - C.Y) / 3;
          P[8 + I].X := Sx;
          (* half way at bend 50 % (measured), two thirds at 0 *)
          P[8 + I].Y := C.Y + (B - C.Y) * (2 / 3 - Min(Abs(Bd), 1.0) / 3);
        end;
        if (St = twShellLower) = (Bd > 0) then MirrorRows(P, T, B);
      end;
    twFlag:
      for J := 0 to 3 do
      begin
        P[J * 4 + 1].Y := P[J * 4 + 1].Y - D;
        P[J * 4 + 2].Y := P[J * 4 + 2].Y + D;
      end;
    twWave:
      for J := 1 to 2 do
      begin
        P[J * 4 + 1].Y := P[J * 4 + 1].Y + 2 / 3 * D;
        P[J * 4 + 2].Y := P[J * 4 + 2].Y - 2 / 3 * D;
      end;
    twFish:
      begin
        P[1].Y := P[1].Y - D;
        P[2].Y := P[2].Y + D;
        P[13].Y := P[13].Y + D;
        P[14].Y := P[14].Y - D;
        RowsBetween(P);
      end;
    twRise:
      for J := 0 to 3 do
      begin
        P[J * 4].Y := P[J * 4].Y + D;
        P[J * 4 + 1].Y := P[J * 4 + 1].Y + D;
      end;
    twFishEye:
      begin
        (* the four inner points out towards the corners (at bend 50 % right
           above / below them), the top and bottom edges' a little out *)
        Sx := 2 / 3 * Bd * W;
        Ty := 0.573 * Bd * H;
        E := 0.055 * Bd * H;
        P[1].Y := P[1].Y - E; P[2].Y := P[2].Y - E;
        P[13].Y := P[13].Y + E; P[14].Y := P[14].Y + E;
        P[5].X := P[5].X - Sx; P[5].Y := P[5].Y - Ty;
        P[6].X := P[6].X + Sx; P[6].Y := P[6].Y - Ty;
        P[9].X := P[9].X - Sx; P[9].Y := P[9].Y + Ty;
        P[10].X := P[10].X + Sx; P[10].Y := P[10].Y + Ty;
      end;
    twInflate, twSqueeze:
      begin
        (* the edges' inner points out by a third of the bend (Squeeze: the
           sides in), the inner points a third of that *)
        E := Bd / 3;
        if St = twInflate then Sx := E * W else Sx := -E * W;
        Ty := E * H;
        P[1].Y := P[1].Y - Ty; P[2].Y := P[2].Y - Ty;
        P[13].Y := P[13].Y + Ty; P[14].Y := P[14].Y + Ty;
        P[4].X := P[4].X - Sx; P[8].X := P[8].X - Sx;
        P[7].X := P[7].X + Sx; P[11].X := P[11].X + Sx;
        P[5].X := P[5].X - Sx / 3; P[5].Y := P[5].Y - Ty / 3;
        P[6].X := P[6].X + Sx / 3; P[6].Y := P[6].Y - Ty / 3;
        P[9].X := P[9].X - Sx / 3; P[9].Y := P[9].Y + Ty / 3;
        P[10].X := P[10].X + Sx / 3; P[10].Y := P[10].Y + Ty / 3;
      end;
    twTwist:
      begin
        (* the four inner points turned round the middle: each moves along
           the ring of the four, clockwise *)
        E := 0.98 * Bd;
        P[5].X := P[5].X + E * W;
        P[6].Y := P[6].Y + E * H;
        P[10].X := P[10].X - E * W;
        P[9].Y := P[9].Y - E * H;
      end;
  end;
end;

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
  K: Integer;
  Q: TTxWarpMesh;
  CX, CY, U, V: Double;
begin
  if W.Vertical then
  begin
    (* along the other axis: swap x and y *)
    TxPresetMesh(W.Style, W.Bend, W.T, W.L, W.B, W.R, Q);
    for K := 0 to 15 do
    begin
      (* the swapped patch's (u, v) is the text's (v, u) *)
      P[(K mod 4) * 4 + K div 4].X := Q[K].Y;
      P[(K mod 4) * 4 + K div 4].Y := Q[K].X;
    end;
  end
  else TxPresetMesh(W.Style, W.Bend, W.L, W.T, W.R, W.B, P);
  (* the distortions taper the envelope: horizontal, one side taller than
     the other; vertical, one end wider (the strength fitted to a
     Photoshop-made Arc 30 % with horizontal distortion 50 %) *)
  if (Abs(W.HDist) > 1e-9) or (Abs(W.VDist) > 1e-9) then
  begin
    CX := (W.L + W.R) / 2;
    CY := (W.T + W.B) / 2;
    for K := 0 to 15 do
    begin
      U := (P[K].X - CX) / ((W.R - W.L) / 2);
      V := (P[K].Y - CY) / ((W.B - W.T) / 2);
      P[K].Y := CY + V * (1 + TxWarpDistK * W.HDist * U) * (W.B - W.T) / 2;
      (* text12: the vertical distortion is TxVDistMap's, before the
         envelope *)
      if TxVDistOld then P[K].X := CX + U * (1 + TxWarpDistK * W.VDist * V) * (W.R - W.L) / 2;
    end;
  end;
end;

(* ---- text12: vertical distortion ---- *)

(* a point (U, V: -1 .. 1 across the warp box) moved by the vertical
   distortion D: a perspective of the flat box, the far edge (the top for
   D > 0) narrower and the text foreshortened towards it, ahead of the
   bend's envelope. Fitted to the Photoshop-made psd-zoo text_warp
   vdistort.psd (Arc 30 %, vertical distortion 50 %) by registering the
   unwarped glyphs through it against Photoshop's layer alpha:
   U' = A U / (1 + C V), V' = Q V / (1 + C V), C = -(1 - exp(-1.339 |D|)),
   A = 1 - 0.222 |D|, Q = 1 / (1 + |D|)^2 (the fit at 50 %: A 0.889,
   C -0.488, Q 0.442); outside the box the denominator stays at the
   edge's. How it grows with D is a guess from the one file (bounded so
   that 100 % stays finite). *)
procedure TxVDistMap(D: Double; var U, V: Double);
var
  E, Sg, A, C, Q, Den, VV: Double;
begin
  if Abs(D) < 1e-9 then Exit;
  E := Min(Abs(D), 1);
  if D < 0 then Sg := -1 else Sg := 1;
  VV := Sg * V;
  C := -(1 - Exp(-1.339 * E));
  A := 1 - 0.222 * E;
  Q := 1 / Sqr(1 + E);
  Den := 1 + C * Max(-1, Min(1, VV));
  U := A * U / Den;
  V := Sg * Q * VV / Den;
end;
(* ---- end text12 ---- *)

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
  (* ---- text12 ---- *)
  if (Abs(W.VDist) > 1e-9) and not TxVDistOld then
  begin
    U := 2 * U - 1;
    V := 2 * V - 1;
    TxVDistMap(W.VDist, U, V);
    U := (U + 1) / 2;
    V := (V + 1) / 2;
  end;
  (* ---- end text12 ---- *)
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
