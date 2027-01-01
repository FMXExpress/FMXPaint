unit ImgFxBevel;

(*
  FMXPaint - Bevel and Emboss as Photoshop draws it (layer effects, see
  ImgLayerFx), and the way the effects of the "special" blend modes mix.

  Fitted against the merged images Photoshop stored in the psd-tools test
  files and (bevel11) in the Photoshop-made test fixtures of the
  MIT-licensed Patchy project (used as references only, not shipped). The
  psd-tools files: layer_effects.psd (inner bevel and emboss, size 41, on
  text;
  layer_comps.psd: inner bevel, size 100, light at 120 degrees, in Linear
  Dodge and Linear Burn; layer_params.psd: pillow emboss, size 5). Shape =
  the layer's alpha (0..1), S = the size in pixels, d = depth / 100.

  Height (technique Smooth)
  - the alpha blurred by two square boxes, of radius r1 = trunc(Se / 2)
    and r2 = ceil(Se / 2) - 1 (bevel11: boxes 11 and 9 for size 10, 5 and
    5 for size 5; the slope then ends Se pixels into the shape, as
    Photoshop's does), Se = S for the inner and the outer bevel, S / 2 for
    emboss and pillow emboss (they take half the size each side of the
    edge).
  - the surface's slope is the height's central difference times
    k = (r1 + r2 + 1) d (S d for a whole size). Down turns it over.
  - (bevel12) contoured and chisel bevels take the slope over 3 x 3
    pixels (Prewitt: the central differences of the three rows or
    columns, averaged). On a straight edge it is the same; at convex
    corners the pixels beside the mitre mix both faces as Photoshop's do.
    photoshop-bevel-contour.psd (Patchy, MIT) worst pixels: inner-cone-r100
    81 -> 13 levels, inner-chisel-cone 115 -> 6, outer-linear-r25 86 -> 12,
    pillow-cone 99 -> 24 (weights 1/4 (Sobel) and 3/16 (Scharr) fit worse).
    Plain smooth bevels (no contour) keep the central difference: there
    the evidence is mixed (photoshop-gloss-contour.psd s10 / s10a60 get a
    few levels worse, and psd-tools' layer_params.psd one level).

  Contour (the bevel's own, "Contour" with its Range R; bevel11)
  - the profile q runs over the bevel from its far end: inner
    x = 1 - (2 - 2 h) / (2 R) (1 inside, falling towards the edge), outer
    x = 2 h / (2 R) (0 far out, 1 at the edge), emboss and pillow x = h;
    the height is the contour at x, flat past 1, and below 0 it goes on
    along the curve's first slope (a corner, or an inner bevel with a
    small range, keeps rising to the edge). Range 50 % is the profile as
    it is.
  - photoshop-bevel-contour.psd (Patchy, MIT; size 16, nine curves and
    ranges 25 / 55 / 100 %): mean error 0.1 - 0.4 levels per layer (it
    was 3 - 46 with the earlier range model).
  - a corner point of the curve ends one smooth run of the spline and
    starts the next (ImgLayerFx.FxContourEval).

  Chisel Hard / Chisel Soft (bevel11)
  - the same height as a straight ramp of the exact distance D (> 0
    outside): h = clamp(0.5 - (D - 0.5) / (2 (Se + 1))), half a pixel out
    and a pixel longer than the size (half a pixel for emboss and pillow);
    Chisel Soft: see bevel13 below; then the contour, the soften, and
    the smooth bevel's lighting.
  - photoshop-bevel-contour.psd inner-chisel-cone (size 16, cone, range
    55 %): mean 0.33 levels; photoshop-bevel-soften.psd outer-hard-s4
    (size 7, soften 4): mean 0.30.

  Soften: see bevel13 below (FxBevelSoften, the height blurred by a
  gaussian of sigma 0.45 x soften, is kept for callers but no longer
  used by the renderer).

  Lighting (all techniques)
  - the normal N = (-k dH/dx, -k dH/dy, 1) normalised; the light L =
    (cos a cos t, -cos a sin t, sin a) for the angle t and altitude a;
    shade = N . L, flat = sin a; the gloss contour takes the shade itself
    (clamped to 0..1; bevel11: photoshop-gloss-contour.psd, a Ring curve
    at sizes 5 and 10 and altitudes 30 and 60: mean 0.7 - 0.8 levels, it
    was 37 - 40 with the earlier (shade + 1) / 2 mapping):
        shade' = gloss(clamp(shade, 0, 1))
        highlight = clamp((shade' - flat) / (1 - flat), 0, 1)
        shadow    = clamp((flat - shade') / flat, 0, 1)
  - pillow emboss: the part drawn on the backdrop (beside the layer) is lit
    with the surface turned over: it dips into the backdrop where emboss
    would rise from it; the part on the layer is lit as emboss.
  - (bevel12) an anti-aliased gloss contour ('antialiasGloss') is the
    curve's mean over its input +- 0.27, clamped to 0..1 at the ends
    (FxBevelGlossAA). Fitted on the one reference with the flag,
    photoshop-bevel-gloss.psd (outer, size 7, soften 7, a notched curve):
    mean error 2.63 -> 0.23 levels, max 70 -> 14. A box of +- 0.25 - 0.30,
    a triangle of +- 0.4 or a gaussian of sigma 0.16 - 0.2 fit about as
    well; the kernel's shape is not pinned down by one file.
  - with a gloss contour and soften, beside the layer the bevel ends where
    its unsoftened profile ends (photoshop-bevel-gloss.psd and the pillow
    bar of photoshop-gloss-contour.psd; with a linear gloss the softened
    tail stays, photoshop-bevel-soften.psd).

  Texture (bevel11)
  - the pattern's lightness L (inverted on Invert) adds its own slope,
    -4 depth / 100 times its gradient (the light parts sink), counted on
    the layer only (Shape times the slope: the layer's edge and the canvas
    edge make no step); photoshop-bevel-texture-clouds.psd / -ramp.psd
    (Photoshop's Clouds, scale 162 %, depth 95 %): mean 2.7 / 1.1 levels.
  - (bevel12) beside the layer (outer bevel, emboss, pillow emboss) the
    texture's slope counts wherever the bevel reaches (its height before
    the contour above zero), and an unlinked texture ('Algn' off) is drawn
    from the document's origin, its phase not applied:
    photoshop-bevel-subs.psd textureSub (outer, size 7, scale 152 %,
    depth -37 %, inverted, phase (-3, 5), unlinked): mean 5.47 -> 2.24
    levels, max 100 -> 56. How the phase moves a linked texture is not
    shown by any reference (all others have phase 0).

  Special blend modes (Color Burn, Linear Burn, Color Dodge, Linear Dodge,
  Vivid Light, Linear Light, Difference): an effect's coverage times its
  opacity does not fade it; its colour moves towards the mode's neutral
  colour N by that amount and blends in full (as fill opacity does,
  ImgBlendOpts): S' = N + (S - N) w, result = Blend(B, S'). Fitted on the
  bevel of layer_comps.psd (mean error 7.4 levels with the plain fade, 0.3
  with this).

  bevel13 (references: Patchy's Photoshop-made fixtures and its
  calibration notes in docs/layer-effects-render*.md, MIT; the
  Photoshop 27.10 files of the PhotoCraft corpus, github.com/storytold/
  photocraft-corpus photoshop/effects, MIT or Apache-2.0; used as
  references only, nothing shipped or copied)
  - Contour "Anti-aliased" (AntA): after the contour, the height moves a
    third of a pixel towards +x, then towards +y: h += (h[x+1] - h) / 3
    on each axis (the rule Patchy's notes give). inner-bent-r55-aa mean
    0.81 -> 0.11, contourSub 5.07 -> 2.06, PhotoCraft
    bevel-inner-contour-double-ring-aa-r70 3.37 -> 1.48. A weight of 1/3
    fits better than 0.25 - 0.5.
  - Gloss "Anti-aliased" (antialiasGloss): the raw light value mapped by
    the curve at 3 x 3 points a third of a pixel apart towards +x and +y
    (bilinear) and averaged; replaces bevel12's window over the curve's
    input. photoshop-bevel-gloss.psd 0.23 -> 0.07, PhotoCraft
    bevel-inner-gloss-double-ring-aa 29.3 -> 0.54.
  - Soften blurs the finished signed shading (highlight - shadow, after
    the gloss; a pillow's two sides mixed by the layer's alpha first) by
    a tent of N = max(2, round(soften)) pixels, weights (N - |k|) / N^2,
    not the height (Patchy's notes): photoshop-bevel-soften.psd
    emboss-smooth-s5 1.80 -> 0.25, inner-smooth-s3 0.36 -> 0.05;
    PhotoCraft bevel-inner-smooth-down-soften4 0.41 -> 0.18; bar6 5.15 ->
    1.60 (with the chisel change below).
  - Emboss and pillow emboss reach half the size rounded half up each
    side (size 7: 4; FxEmbossReach).
  - The chisels' ramp is a pixel longer than the reach for every style
    (bevel11 had half a pixel for emboss and pillow): PhotoCraft
    emboss / pillow chisel hard 1.91 -> 0.32.
  - Chisel Soft is the hard ramp with the outside counted a pixel
    further (a step at the edge, a pixel shorter beside the layer), not a
    smoothstep: PhotoCraft chisel soft inner / outer / emboss / pillow /
    stroke 4.0 / 4.0 / 4.4 / 4.4 / 19.4 -> 0.84 / 0.71 / 0.94 / 0.88 /
    0.65. Photoshop's curves show distance streaks this does not copy.
  - Stroke Emboss: the layer's own bevel surface (the outer / inner
    bevel's height, the outer bevel's contour window) shaded only across
    the enabled strokes' band, nothing without a stroke (Adobe's help;
    Patchy's notes): PhotoCraft bevel-stroke-smooth 13.6 -> 0.27, inside
    stroke 7.7 -> 0.24, chisel hard 20.1 -> 0.31; psd-zoo stroke_emboss
    (CC0) 5.26 -> 0. A centred stroke under Chisel Soft keeps 2.97 (the
    band's outermost pixels).

  fx16 (references: psd-tools' layer_params.psd / .psb, MIT; the
  PhotoCraft corpus as above; Patchy's notes as above; references only)
  - A smooth pillow emboss's outer half (beside the layer) ends half the
    size, not rounded, from the layer: the chessboard distance from the
    centre of the nearest covered pixel less its coverage
    (FxPillowOuterCut). layer_params (size 5): 1922 pixels over 8 levels
    -> 1385, mean 0.33 -> 0.28. Fitted on that file alone; a Euclidean
    distance or the same cut on emboss / chisel pillows made PhotoCraft
    and Patchy files worse.
  - A stroke emboss over a centred stroke lights the emboss's surface
    (half the size each side) instead of the outer bevel's (ImgLayerFx):
    PhotoCraft bevel-stroke-emboss-center-stroke-chisel-soft mean 2.23 ->
    0.23.
  - A stroke emboss shades the outside stroke's own colour, which then
    meets the backdrop by the stroke's coverage, so a half-covered rim
    pixel keeps the full highlight (ImgLayerFx.StrokeEmbossFold):
    PhotoCraft bevel-stroke-chisel-hard / -soft / -smooth >8-level pixels
    0.53 / 0.61 / 0.42 % -> 0 / 0.06 / 0 %.

  fx17 (references: the PhotoCraft corpus (MIT / Apache-2.0), Patchy
  (MIT) and psd-zoo (CC0) Photoshop-made files; references only)
  - The chisels measure their distance as a 5 x 5 chamfer with Euclidean
    steps (1, sqrt 2, sqrt 5), one raster sweep each way from the edge
    pixels' own offsets (FxChamferChisel), not exactly: on the PhotoCraft
    circles Photoshop's ramps end up to 0.25 px nearer the layer where the
    normal is 10 - 15 degrees off an axis, 0.07 px at 35 - 45, not at all
    on the axes, as that chamfer's error does (fitted per distinct
    distance on the binary Chisel Soft rim, every offset matched the
    chamfer's within about 0.05 px). An outer bevel's rim: Chisel Hard
    0.42 -> 0 % of pixels over 8 levels, Chisel Soft 0.69 -> 0.07 %.
    Tried and worse: the exact distance to the alpha's 0.5 contour, an
    anti-aliased (Gustavson) edge offset, a constant longer ramp, a matte
    at the ramp's end, Sobel or weighted-centre slopes, a 3 x 3 chamfer.
  - Chisel Soft's cut takes a pixel of alpha 128 as the cut itself
    (FxChiselSoftIn).

  fx18 (same references)
  - Chisel Soft's edge pixels are not all half a pixel from the cut: a
    pixel of partial alpha a sits (0.5 - a) x 4.5 from it, clamped to half
    a pixel (FxChiselSoftEdge), while the binary cut (0.5, alpha 128 both
    ways) still seeds the distance beyond. Fitted pixel by pixel through
    the renderer on the PhotoCraft emboss file (alpha 117 - 124 wanted
    about 0, 137 - 141 about -0.1, 99 and below and 153 and above the
    binary half pixel); the PhotoCraft Chisel Soft pixels over 8 levels:
    emboss 0.24 -> 0.10 % (max 35 -> 24), pillow 0.21 -> 0.09 % (28 ->
    24), outer 0.07 -> 0.04 %, inner 0.02 -> 0.01 %, stroke 0.04 -> 0.03 %,
    and the stroke emboss over a centred stroke, a shape not fitted,
    0.31 -> 0.12 % (31 -> 19). A dead zone (0 for 118 - 136, then a ramp
    of 10 levels) fits the emboss a little closer (0.09 %) and the outer
    bevel less; seeding the distance from those pixels' own values, a
    different threshold for either side, exact or vector-propagated
    distances, integer chamfer steps and other slope stencils were worse.
  - 16 bits: the cut is the 8-bit one, as a float test: an alpha is "128"
    when it rounds to 128 of 255 (0.5 up to 128.5 / 255: 32768 .. 33023
    of 65535), so an 8-bit document converted to 16 bits keeps its cut and
    renders within a level (TestFx18). No Photoshop-made 16-bit file with
    a chisel bevel was found to check it.

  fx19 (same references)
  - Chisel Soft's outside distance starts at the partly covered pixels
    outside the cut too, each at (0.465 - a) x 10, clamped to half a pixel
    (FxChiselSoftOuter), not only at the pixels inside it: an alpha-124
    pixel sits 0.21 px inside, so the pixels behind it come about 0.7 px
    nearer than the binary cut put them. Found with a per-pixel inversion
    of the distance through the renderer: the streaks in the ring's hole
    followed the chamfer's paths from two such pixels. PhotoCraft Chisel
    Soft pixels over 8 levels: emboss 0.10 -> 0.04 % (max 24 -> 15),
    pillow 0.09 -> 0.03 % (24 -> 15), outer 0.04 -> 0.01 %, stroke 0.03
    -> 0.01 %, stroke emboss over a centred stroke 0.12 -> 0.04 % (19 ->
    14), inner unchanged. The PhotoCraft files share one shape, with only
    eight alpha values between 110 and 146, so the two constants rest on
    few pixels. Tried and not kept: an S-shaped (dead-zone) or fitted
    piecewise curve for the partial pixels' own values (better on emboss
    and pillow, worse on outer, inner and stroke), a slope that depends on
    the edge's direction (a pixel or two either way), seeding the inside
    distance the same way, seeds from the partial pixels above the cut,
    extra chamfer sweeps (no change) and clamping the distance at the size.
  - The two chamfer sweeps are one routine (FxChamferSweep), shared by
    FxChamferChisel and FxChiselSoftOuter.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math, ImgCore, ImgLayerFx;

(* ---- fx17 ---- the chisels' distance as Photoshop measures it: a 5 x 5
   chamfer with Euclidean steps (1, sqrt 2, sqrt 5) carried by one raster
   sweep each way from every edge pixel's own offset (0.5 - a seen from
   outside, a - 0.5 from inside); Outside / Inside choose the sides it
   replaces in D (> 0 outside, < 0 inside, partial pixels untouched) *)
procedure FxChamferChisel(const A: TFxSingleArray; W, H: Integer; Outside, Inside: Boolean;
  var D: TFxSingleArray);

const
  (* Chisel Soft's cut: alpha 128 of 255 (0.5 up to this) is the cut
     itself, inside as the outside is measured and outside as the inside
     is (ImgLayerFx.BevelCoverage) *)
  FxChiselSoftIn = 128.5 / 255;
(* ---- end fx17 ---- *)

(* ---- fx18 ---- Chisel Soft's edge pixels: a pixel of the layer's
   partial alpha a (0 < a < 1) sits (0.5 - a) x FxChiselSoftK from the cut,
   at most half a pixel either way, whatever the binary distance put there
   (D: W x H = N values) *)
procedure FxChiselSoftEdge(const Shape: TFxSingleArray; N: Integer; var D: TFxSingleArray);

const
  FxChiselSoftK = 4.5;
(* ---- end fx18 ---- *)

(* ---- fx19 ---- Chisel Soft's outside distance: the same chamfer, but a
   partly covered pixel outside the cut (0 < a < 0.5) seeds it at
   (FxChiselSoftSeedT - a) x FxChiselSoftSeedK, at most half a pixel
   either way, instead of only reaching it from the pixels inside; the
   pixels inside the cut (a >= 0.5) seed it at -0.5 as before. Replaces D
   where a < 0.5 (W x H values; the partial pixels' own values are set
   afterwards by FxChiselSoftEdge) *)
procedure FxChiselSoftOuter(const Shape: TFxSingleArray; W, H: Integer; var D: TFxSingleArray);

const
  FxChiselSoftSeedT = 0.465;
  FxChiselSoftSeedK = 10;
(* ---- end fx19 ---- *)

(* two passes of a (2 R + 1) square box over a W x H plane, zero outside *)
procedure FxBoxBlur2(var P: TFxSingleArray; W, H, R: Integer);

(* ---- bevel13 ---- the reach of an emboss or pillow emboss of Size
   pixels each side of the edge: half the size, rounded half up *)
function FxEmbossReach(Size: Double): Double;

(* the box radius of a smooth bevel of Size pixels in Style (ImgLayerFx's
   BevelStyle numbers) *)
function FxBevelRadius(Style: Integer; Size: Double): Integer;
(* the second box's radius (bevel11) *)
function FxBevelRadius2(Style: Integer; Size: Double): Integer;

(* the smooth bevel's height over W x H from the shape, and the slope
   factor k (w x depth / 100, negative for Down) *)
procedure FxBevelSmoothHeight(const Shape: TFxSingleArray; W, H, Style: Integer; Size, Depth: Double;
  Up: Boolean; out Ht: TFxSingleArray; out K: Double);

(* ---- bevel11 ---- Soften: the height blurred (in place, W x H) *)
procedure FxBevelSoften(var Ht: TFxSingleArray; W, H: Integer; Soften: Double);

(* ---- bevel11 ---- a chisel's height over N pixels from the signed
   distance D (ImgLayerFx.FxSignedDistance, > 0 outside): a straight ramp
   where the smooth bevel's tent has its slope; Technique 1 hard, 2 soft *)
procedure FxBevelChiselHeight(const D: TFxSingleArray; N, Style, Technique: Integer; Size, Depth: Double;
  Up: Boolean; out Ht: TFxSingleArray; out K: Double);

(* ---- bevel11 ---- a smooth bevel's own contour ("Contour", its range
   RangePct) over the height Ht (N values) of Style *)
procedure FxBevelShapeContour(var Ht: TFxSingleArray; N, Style: Integer; RangePct: Double;
  const Contour: TFxContour; AntiAlias: Boolean);

(* ---- bevel13 ---- Soften: the signed shading Hi - Sh (W x H) through
   a tent of N = max(2, round(Soften)) pixels each way, weights
   (N - |k|) / N^2, zero past the plane; Hi and Sh are its two signs *)
procedure FxBevelSoftenShading(var Hi, Sh: TFxSingleArray; W, H: Integer; Soften: Double);

(* ---- fx16 ---- the outer half of a smooth pillow emboss ends Reach
   (half the size, not rounded) from the layer: OutHi / OutSh (W x H) are
   cleared on the pixels outside the layer (Shape 0) whose Chebyshev
   distance to the layer, counted from the centre of the nearest covered
   pixel less its coverage (as ChiselDistance seeds it: d + 0.5 - a), is
   Reach or more *)
procedure FxPillowOuterCut(const Shape: TFxSingleArray; W, H: Integer; Reach: Double;
  var OutHi, OutSh: TFxSingleArray);

(* ---- bevel13 ---- the contour's "Anti-aliased": the contoured height
   moved a third of a pixel towards +x, then towards +y (W x H) *)
procedure FxBevelContourAA(var Ht: TFxSingleArray; W, H: Integer);

(* highlight and shadow coverages (0..1) of a height map Ht (0..1, times K
   for the slope), lit from AngleDeg / AltDeg; Tx/TK: a texture's height
   and its factor (Tx may be nil); Fitted: the shadow scaled by 1 / flat
   (Photoshop's smooth bevel), else by 1 / (flat + 1) (the chisels, not
   fitted); Flip: the surface turned over (the outside of a pillow
   emboss) *)
procedure FxBevelLight(const Ht, Tx: TFxSingleArray; W, H: Integer; K, TK, AngleDeg, AltDeg: Double;
  const Gloss: TFxContour; Fitted, Flip: Boolean; out HiCov, ShCov: TFxSingleArray);

(* an effect layer in Mode with weight W (coverage x opacity, 0..1): in a
   special mode its colour moves to the neutral colour by W and W becomes
   1 (True); otherwise nothing changes (False) *)
function FxNeutralMix(Mode: TBlendMode; var R, G, B, W: Double): Boolean;

(* ---- bevel11 ---- the same, the texture's slope weighted by TxMask
   (per pixel; nil: 1) *)
procedure FxBevelLightTex(const Ht, Tx, TxMask: TFxSingleArray; W, H: Integer; K, TK, AngleDeg, AltDeg: Double;
  const Gloss: TFxContour; Fitted, Flip: Boolean; out HiCov, ShCov: TFxSingleArray);

(* ---- bevel12 ---- the same, GlossAA: the gloss contour anti-aliased
   (FxBevelGlossAA); Normals3: the height's slope over 3 x 3 pixels
   (Prewitt) instead of the central difference *)
procedure FxBevelLightTexAA(const Ht, Tx, TxMask: TFxSingleArray; W, H: Integer; K, TK, AngleDeg, AltDeg: Double;
  const Gloss: TFxContour; GlossAA, Normals3, Fitted, Flip: Boolean; out HiCov, ShCov: TFxSingleArray);

(* ---- bevel12 ---- an anti-aliased gloss contour at V (0..1): the
   curve's mean over V +- FxGlossAAWidth (clamped to 0..1) *)
function FxBevelGlossAA(const Gloss: TFxContour; V: Double): Double;

const
  FxGlossAAWidth = 0.27; (* bevel12; bevel13: the renderer now anti-aliases the gloss spatially (FxBevelLightTexAA) *)

implementation

uses
  ImgBlendOpts;

(* one line of P (N values from Base, Stride apart) through a box of
   radius R, zero outside; Tmp holds at least N values *)
procedure BoxLine(var P: TFxSingleArray; Base, Stride, N, R: Integer; var Tmp: TFxSingleArray);
var
  I: Integer;
  S, Inv: Double;
begin
  for I := 0 to N - 1 do Tmp[I] := P[Base + I * Stride];
  Inv := 1 / (2 * R + 1);
  S := 0;
  for I := 0 to Min(R, N - 1) do S := S + Tmp[I];
  for I := 0 to N - 1 do
  begin
    P[Base + I * Stride] := S * Inv;
    if I + R + 1 < N then S := S + Tmp[I + R + 1];
    if I - R >= 0 then S := S - Tmp[I - R];
  end;
end;

(* ---- fx17 ---- *)
(* fx19: the two raster sweeps of the 5 x 5 chamfer, shared by
   FxChamferChisel and FxChiselSoftOuter; C holds the seeds (1e9 elsewhere) *)
procedure FxChamferSweep(var C: TFxSingleArray; W, H: Integer);
const
  NB = 8;
  FX: array[0..NB - 1] of Integer = (-1, -1, 0, 1, -2, -1, 1, 2);
  FY: array[0..NB - 1] of Integer = (0, -1, -1, -1, -1, -2, -2, -1);
var
  Cost: array[0..NB - 1] of Double;
  I, X, Y, K, NX, NY: Integer;
  V, T: Double;
begin
  for K := 0 to NB - 1 do Cost[K] := Sqrt(Sqr(FX[K]) + Sqr(FY[K]));
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      V := C[I];
      for K := 0 to NB - 1 do
      begin
        NX := X + FX[K];
        NY := Y + FY[K];
        if (NX < 0) or (NY < 0) or (NX >= W) then Continue;
        T := C[NY * W + NX] + Cost[K];
        if T < V then V := T;
      end;
      C[I] := V;
    end;
  for Y := H - 1 downto 0 do
    for X := W - 1 downto 0 do
    begin
      I := Y * W + X;
      V := C[I];
      for K := 0 to NB - 1 do
      begin
        NX := X - FX[K];
        NY := Y - FY[K];
        if (NX >= W) or (NY >= H) or (NX < 0) then Continue;
        T := C[NY * W + NX] + Cost[K];
        if T < V then V := T;
      end;
      C[I] := V;
    end;
end;

procedure FxChamferChisel(const A: TFxSingleArray; W, H: Integer; Outside, Inside: Boolean;
  var D: TFxSingleArray);
var
  C: TFxSingleArray;
  Side, I, J, N: Integer;
  In_: Boolean;
begin
  N := W * H;
  if (W <= 0) or (H <= 0) or (Length(A) < N) or (Length(D) < N) then Exit;
  SetLength(C, N);
  for Side := 0 to 1 do
  begin
    In_ := Side = 1;
    if In_ and not Inside then Continue;
    if not In_ and not Outside then Continue;
    for I := 0 to N - 1 do
      if not In_ and (A[I] > 0) then C[I] := 0.5 - A[I]
      else if In_ and (A[I] < 1) then C[I] := A[I] - 0.5
      else C[I] := 1e9;
    FxChamferSweep(C, W, H); (* fx19 *)
    for J := 0 to N - 1 do
      if In_ and (A[J] >= 1) then D[J] := -C[J]
      else if not In_ and (A[J] <= 0) then D[J] := C[J];
  end;
end;
(* ---- end fx17 ---- *)

(* ---- fx18 ---- *)
procedure FxChiselSoftEdge(const Shape: TFxSingleArray; N: Integer; var D: TFxSingleArray);
var
  I: Integer;
  A: Double;
begin
  if (Length(Shape) < N) or (Length(D) < N) then Exit;
  for I := 0 to N - 1 do
  begin
    A := Shape[I];
    if (A > 0) and (A < 1) then D[I] := EnsureRange((0.5 - A) * FxChiselSoftK, -0.5, 0.5);
  end;
end;
(* ---- end fx18 ---- *)

(* ---- fx19 ---- *)
procedure FxChiselSoftOuter(const Shape: TFxSingleArray; W, H: Integer; var D: TFxSingleArray);
var
  C: TFxSingleArray;
  I, N: Integer;
  A: Double;
begin
  N := W * H;
  if (W <= 0) or (H <= 0) or (Length(Shape) < N) or (Length(D) < N) then Exit;
  SetLength(C, N);
  for I := 0 to N - 1 do
  begin
    A := Shape[I];
    if A >= 0.5 then C[I] := -0.5
    else if A > 0 then C[I] := EnsureRange((FxChiselSoftSeedT - A) * FxChiselSoftSeedK, -0.5, 0.5)
    else C[I] := 1e9;
  end;
  FxChamferSweep(C, W, H);
  for I := 0 to N - 1 do
    if Shape[I] < 0.5 then D[I] := C[I];
end;
(* ---- end fx19 ---- *)

procedure FxBoxBlur2(var P: TFxSingleArray; W, H, R: Integer);
var
  Pass, X, Y: Integer;
  Tmp: TFxSingleArray;
begin
  if (R <= 0) or (W <= 0) or (H <= 0) then Exit;
  SetLength(Tmp, Max(W, H));
  for Pass := 1 to 2 do
  begin
    for Y := 0 to H - 1 do BoxLine(P, Y * W, 1, W, R, Tmp);
    for X := 0 to W - 1 do BoxLine(P, X, W, H, R, Tmp);
  end;
end;

function FxEmbossReach(Size: Double): Double;
begin
  Result := Floor(Size / 2 + 0.5 + 1e-9);
end;

function FxBevelRadius(Style: Integer; Size: Double): Integer;
var
  Se: Double;
begin
  (* ---- bevel11 ---- the first box: trunc(Se / 2), Se = the size (half
     the size for emboss and pillow emboss) *)
  if Style in [2, 3] then Se := FxEmbossReach(Size) else Se := Size; (* bevel13 *)
  Result := Trunc(Se / 2 + 1e-6);
  if Result < 0 then Result := 0;
end;

(* ---- bevel11 ---- the second box: ceil(Se / 2) - 1, so that the two
   boxes are Se wide together each side (an even size 10: boxes 11 and 9) *)
function FxBevelRadius2(Style: Integer; Size: Double): Integer;
var
  Se: Double;
begin
  if Style in [2, 3] then Se := FxEmbossReach(Size) else Se := Size; (* bevel13 *)
  Result := Ceil(Se / 2 - 1e-6) - 1;
  if Result < 0 then Result := 0;
  if Result > FxBevelRadius(Style, Size) then Result := FxBevelRadius(Style, Size);
end;

procedure FxBevelSmoothHeight(const Shape: TFxSingleArray; W, H, Style: Integer; Size, Depth: Double;
  Up: Boolean; out Ht: TFxSingleArray; out K: Double);
var
  R, R2, M, PW, PH, X, Y: Integer;
  P, Tmp: TFxSingleArray;
begin
  R := FxBevelRadius(Style, Size);
  R2 := FxBevelRadius2(Style, Size);
  K := (R + R2 + 1) * Depth / 100;
  if not Up then K := -K;
  SetLength(Ht, W * H);
  if R <= 0 then
  begin
    for X := 0 to W * H - 1 do Ht[X] := Shape[X];
    Exit;
  end;
  (* blurred on a plane padded by the blur's reach (R + R2), so that what
     the first pass spreads past W x H reaches the second *)
  M := R + R2 + 1;
  PW := W + 2 * M;
  PH := H + 2 * M;
  SetLength(P, PW * PH);
  for X := 0 to PW * PH - 1 do P[X] := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do P[(Y + M) * PW + X + M] := Shape[Y * W + X];
  SetLength(Tmp, Max(PW, PH));
  for Y := 0 to PH - 1 do BoxLine(P, Y * PW, 1, PW, R, Tmp);
  for X := 0 to PW - 1 do BoxLine(P, X, PW, PH, R, Tmp);
  if R2 > 0 then
  begin
    for Y := 0 to PH - 1 do BoxLine(P, Y * PW, 1, PW, R2, Tmp);
    for X := 0 to PW - 1 do BoxLine(P, X, PW, PH, R2, Tmp);
  end;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do Ht[Y * W + X] := P[(Y + M) * PW + X + M];
end;

procedure FxBevelSoften(var Ht: TFxSingleArray; W, H: Integer; Soften: Double);
var
  K, R, X, Y, I, J: Integer;
  Sigma, S, Sum: Double;
  Ker, Line: array of Double;
begin
  if (Soften <= 0) or (W * H = 0) then Exit;
  Sigma := Soften * 0.45;
  R := Ceil(Soften - 1e-6);
  if R < 1 then R := 1;
  SetLength(Ker, 2 * R + 1);
  Sum := 0;
  for K := -R to R do
  begin
    Ker[K + R] := Exp(-0.5 * Sqr(K / Sigma));
    Sum := Sum + Ker[K + R];
  end;
  for K := 0 to 2 * R do Ker[K] := Ker[K] / Sum;
  SetLength(Line, Max(W, H));
  for Y := 0 to H - 1 do
  begin
    for X := 0 to W - 1 do Line[X] := Ht[Y * W + X];
    for X := 0 to W - 1 do
    begin
      S := 0;
      for K := -R to R do
      begin
        J := EnsureRange(X + K, 0, W - 1);
        S := S + Ker[K + R] * Line[J];
      end;
      Ht[Y * W + X] := S;
    end;
  end;
  for X := 0 to W - 1 do
  begin
    for Y := 0 to H - 1 do Line[Y] := Ht[Y * W + X];
    for Y := 0 to H - 1 do
    begin
      S := 0;
      for K := -R to R do
      begin
        I := EnsureRange(Y + K, 0, H - 1);
        S := S + Ker[K + R] * Line[I];
      end;
      Ht[Y * W + X] := S;
    end;
  end;
end;

procedure FxBevelChiselHeight(const D: TFxSingleArray; N, Style, Technique: Integer; Size, Depth: Double;
  Up: Boolean; out Ht: TFxSingleArray; out K: Double);
var
  I: Integer;
  Se, V, DD: Double;
begin
  if Style in [2, 3] then Se := Size / 2 else Se := Size;
  (* ---- stroke15 ---- emboss and pillow chisels reach as far as the
     smooth ones: half the size rounded half up (psd-tools
     effects/effect-enums.psd, "bevel-pillow-precise", Chisel Hard size 7:
     the outer half's shading below the layer ends where a reach of 4
     ends it, not 3.5; 0.56 % -> 0.01 % over 8 levels. Even sizes, all
     the PhotoCraft and Patchy files, are unchanged) *)
  if Style in [2, 3] then Se := FxEmbossReach(Size);
  (* ---- end stroke15 ---- *)
  if Se < 0.5 then Se := 0.5;
  K := Se * Depth / 100;
  (* the ramp is a pixel longer (half a pixel for emboss and pillow
     emboss) and starts half a pixel out: Photoshop measures from the
     centres of the pixels beyond the edge *)
  Se := Se + 1; (* bevel13: emboss and pillow too (photocraft-corpus chisel emboss / pillow, bar6) *)
  if not Up then K := -K;
  SetLength(Ht, N);
  for I := 0 to N - 1 do
  begin
    DD := D[I];
    (* bevel13: Chisel Soft = the hard ramp with the outside a pixel
       further away (a step at the edge, the ramp a pixel shorter beside
       the layer; photocraft-corpus chisel soft files) *)
    if (Technique = 2) and (DD > 0) then DD := DD + 1;
    V := EnsureRange(0.5 - (DD - 0.5) / (2 * Se), 0, 1);
    Ht[I] := V;
  end;
end;

procedure FxPillowOuterCut(const Shape: TFxSingleArray; W, H: Integer; Reach: Double;
  var OutHi, OutSh: TFxSingleArray);
var
  X, Y, I, Pass: Integer;
  D: TFxSingleArray;

  (* chessboard steps: D at I from D at the neighbour (NX, NY) plus one *)
  procedure Relax(NX, NY: Integer);
  begin
    if (NX < 0) or (NY < 0) or (NX >= W) or (NY >= H) then Exit;
    if D[NY * W + NX] + 1 < D[I] then D[I] := D[NY * W + NX] + 1;
  end;

begin
  if (W <= 0) or (H <= 0) or (Length(Shape) < W * H) or (Length(OutHi) < W * H) or
    (Length(OutSh) < W * H) then Exit;
  SetLength(D, W * H);
  for I := 0 to W * H - 1 do
    if Shape[I] > 0 then D[I] := 0.5 - Shape[I] else D[I] := 1e9;
  (* two raster passes each way, every row swept back as well, as
     ImgLayerFx's ChiselDistance does: the least chessboard distance plus
     the seed's offset *)
  for Pass := 0 to 1 do
  begin
    for Y := 0 to H - 1 do
    begin
      for X := 0 to W - 1 do
      begin
        I := Y * W + X;
        Relax(X - 1, Y); Relax(X - 1, Y - 1); Relax(X, Y - 1); Relax(X + 1, Y - 1);
      end;
      for X := W - 2 downto 0 do
      begin
        I := Y * W + X;
        Relax(X + 1, Y);
      end;
    end;
    for Y := H - 1 downto 0 do
    begin
      for X := W - 1 downto 0 do
      begin
        I := Y * W + X;
        Relax(X + 1, Y); Relax(X + 1, Y + 1); Relax(X, Y + 1); Relax(X - 1, Y + 1);
      end;
      for X := 1 to W - 1 do
      begin
        I := Y * W + X;
        Relax(X - 1, Y);
      end;
    end;
  end;
  for I := 0 to W * H - 1 do
    if (Shape[I] <= 0) and (D[I] >= Reach - 1e-6) then
    begin
      OutHi[I] := 0;
      OutSh[I] := 0;
    end;
end;

procedure FxContourTable(const Contour: TFxContour; AntiAlias: Boolean; out Tab: TFxSingleArray);
var
  I: Integer;
begin
  SetLength(Tab, 256);
  for I := 0 to 255 do Tab[I] := FxContourEval(Contour, I / 255);
  (* AntiAlias: kept, not told apart. bevel12 tried on
     photoshop-bevel-subs.psd contourSub and inner-bent-r55-aa: the
     gloss's mean over a window, supersampling the lookup over the pixel
     (+- 0.5 - 1 px), smoothing the contoured height, a range scale:
     none fits both (best contourSub 5.07 -> 4.4 levels while
     inner-bent-r55-aa gets worse), so none is used *)
end;

function TabEval(const Tab: TFxSingleArray; X: Double): Double;
var
  I: Integer;
  F: Double;
begin
  X := EnsureRange(X, 0, 1) * 255;
  I := Trunc(X);
  if I >= 255 then begin Result := Tab[255]; Exit; end;
  F := X - I;
  Result := Tab[I] + (Tab[I + 1] - Tab[I]) * F;
end;

procedure FxBevelShapeContour(var Ht: TFxSingleArray; N, Style: Integer; RangePct: Double;
  const Contour: TFxContour; AntiAlias: Boolean);
var
  I: Integer;
  Q, Rg, C0, D0: Double;
  Tab: TFxSingleArray;
begin
  FxContourTable(Contour, AntiAlias, Tab);
  Rg := 2 * EnsureRange(RangePct, 1, 100) / 100;
  C0 := Tab[0];
  D0 := (Tab[1] - C0) * 255;
  for I := 0 to N - 1 do
  begin
    case Style of
      0, 4: Q := 2 * Ht[I] / Rg;           (* outer: 0 far out .. 1 at the edge *)
      1: Q := 1 - (2 - 2 * Ht[I]) / Rg; (* inner: 1 inside .. 0 at the edge *)
    else
      Q := Ht[I];
    end;
    if Q >= 0 then Ht[I] := TabEval(Tab, Q)
    else Ht[I] := C0 + Q * D0; (* below the contour: on along its first slope *)
  end;
end;

procedure TentLine(var P: TFxSingleArray; Base, Stride, Count, N: Integer; var Tmp: TFxSingleArray);
var
  I, K, J: Integer;
  S: Double;
begin
  for I := 0 to Count - 1 do Tmp[I] := P[Base + I * Stride];
  for I := 0 to Count - 1 do
  begin
    S := N * Tmp[I];
    for K := 1 to N - 1 do
    begin
      J := I - K;
      if J >= 0 then S := S + (N - K) * Tmp[J];
      J := I + K;
      if J < Count then S := S + (N - K) * Tmp[J];
    end;
    P[Base + I * Stride] := S / (N * N);
  end;
end;

procedure FxBevelSoftenShading(var Hi, Sh: TFxSingleArray; W, H: Integer; Soften: Double);
var
  N, I, X, Y: Integer;
  P, Tmp: TFxSingleArray;
begin
  if (Soften <= 0) or (W <= 0) or (H <= 0) then Exit;
  N := Max(2, Round(Soften));
  SetLength(P, W * H);
  for I := 0 to W * H - 1 do P[I] := Hi[I] - Sh[I];
  SetLength(Tmp, Max(W, H));
  for Y := 0 to H - 1 do TentLine(P, Y * W, 1, W, N, Tmp);
  for X := 0 to W - 1 do TentLine(P, X, W, H, N, Tmp);
  for I := 0 to W * H - 1 do
  begin
    Hi[I] := Max(P[I], 0);
    Sh[I] := Max(-P[I], 0);
  end;
end;

procedure FxBevelContourAA(var Ht: TFxSingleArray; W, H: Integer);
var
  X, Y, I: Integer;
  AAW: Double;
begin
  AAW := 1 / 3;
  if (W <= 0) or (H <= 0) or (Length(Ht) < W * H) then Exit;
  for Y := 0 to H - 1 do
    for X := 0 to W - 2 do
    begin
      I := Y * W + X;
      Ht[I] := Ht[I] + (Ht[I + 1] - Ht[I]) * AAW;
    end;
  for Y := 0 to H - 2 do
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      Ht[I] := Ht[I] + (Ht[I + W] - Ht[I]) * AAW;
    end;
end;

procedure FxBevelLight(const Ht, Tx: TFxSingleArray; W, H: Integer; K, TK, AngleDeg, AltDeg: Double;
  const Gloss: TFxContour; Fitted, Flip: Boolean; out HiCov, ShCov: TFxSingleArray);
begin
  FxBevelLightTex(Ht, Tx, nil, W, H, K, TK, AngleDeg, AltDeg, Gloss, Fitted, Flip, HiCov, ShCov);
end;

procedure FxBevelLightTex(const Ht, Tx, TxMask: TFxSingleArray; W, H: Integer; K, TK, AngleDeg, AltDeg: Double;
  const Gloss: TFxContour; Fitted, Flip: Boolean; out HiCov, ShCov: TFxSingleArray);
begin
  FxBevelLightTexAA(Ht, Tx, TxMask, W, H, K, TK, AngleDeg, AltDeg, Gloss, False, False, Fitted, Flip, HiCov, ShCov);
end;

function FxBevelGlossAA(const Gloss: TFxContour; V: Double): Double;
const
  N = 64;
var
  K: Integer;
  S: Double;
begin
  S := 0;
  for K := 0 to N - 1 do
    S := S + FxContourEval(Gloss, EnsureRange(V + ((K + 0.5) / N - 0.5) * 2 * FxGlossAAWidth, 0, 1));
  Result := S / N;
end;

(* ---- bevel12 ---- the slope of P at (X, Y) over a 3 x 3 neighbourhood
   (Prewitt: the central differences of the three rows / columns,
   averaged): Photoshop's bevel normals (photoshop-bevel-contour.psd's
   corners) *)
procedure Slope3(const P: TFxSingleArray; W, X, Y, XL, XR, YT, YB: Integer; out GX, GY: Double);
begin
  GX := ((P[YT * W + XR] - P[YT * W + XL]) + (P[Y * W + XR] - P[Y * W + XL]) +
    (P[YB * W + XR] - P[YB * W + XL])) / 6;
  GY := ((P[YB * W + XL] - P[YT * W + XL]) + (P[YB * W + X] - P[YT * W + X]) +
    (P[YB * W + XR] - P[YT * W + XR])) / 6;
end;

procedure FxBevelLightTexAA(const Ht, Tx, TxMask: TFxSingleArray; W, H: Integer; K, TK, AngleDeg, AltDeg: Double;
  const Gloss: TFxContour; GlossAA, Normals3, Fitted, Flip: Boolean; out HiCov, ShCov: TFxSingleArray);
var
  M, SX, SY, F: Double;
  X, Y, I, XL, XR, YT, YB: Integer;
  Th, Ph, LX, LY, LZ, GX, GY, Len, Shade: Double;
  Lin: Boolean;
  SR: TFxSingleArray; (* bevel13: the raw light value, for the spatial gloss AA *)
  OX, OY, A0, A1, B0, B1, FX, FY: Double;
  XI, YI, X1, Y1, P, Q: Integer;
begin
  SetLength(HiCov, W * H);
  SetLength(ShCov, W * H);
  Th := AngleDeg * Pi / 180;
  Ph := EnsureRange(AltDeg, 0, 90) * Pi / 180;
  LX := Cos(Ph) * Cos(Th);
  LY := -Cos(Ph) * Sin(Th);
  LZ := Sin(Ph);
  Lin := FxContourIsLinear(Gloss);
  (* ---- bevel13 ---- the anti-aliased gloss: the raw light value kept,
     then mapped at 3 x 3 points a third of a pixel apart towards +x and
     +y (bilinear) and averaged, as the contour's anti-aliasing moves the
     height (FxBevelContourAA) *)
  SR := nil;
  if GlossAA and not Lin then SetLength(SR, W * H);
  for Y := 0 to H - 1 do
  begin
    YT := Max(Y - 1, 0);
    YB := Min(Y + 1, H - 1);
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      XL := Max(X - 1, 0);
      XR := Min(X + 1, W - 1);
      if Normals3 then (* bevel12 *)
      begin
        Slope3(Ht, W, X, Y, XL, XR, YT, YB, SX, SY);
        GX := SX * K;
        GY := SY * K;
      end
      else
      begin
        GX := (Ht[Y * W + XR] - Ht[Y * W + XL]) / 2 * K;
        GY := (Ht[YB * W + X] - Ht[YT * W + X]) / 2 * K;
      end;
      if Tx <> nil then
      begin
        if Length(TxMask) = W * H then M := TK * TxMask[I] else M := TK;
        GX := GX + (Tx[Y * W + XR] - Tx[Y * W + XL]) / 2 * M;
        GY := GY + (Tx[YB * W + X] - Tx[YT * W + X]) / 2 * M;
      end;
      if Flip then
      begin
        GX := -GX;
        GY := -GY;
      end;
      Len := Sqrt(GX * GX + GY * GY + 1);
      Shade := (-GX * LX - GY * LY + LZ) / Len;
      if Length(SR) > 0 then
      begin
        SR[I] := Shade;
        Continue;
      end;
      if not Lin then Shade := FxContourEval(Gloss, EnsureRange(Shade, 0, 1)); (* bevel11 *)
      HiCov[I] := 0;
      ShCov[I] := 0;
      if Shade > LZ then
      begin
        if LZ < 1 then HiCov[I] := EnsureRange((Shade - LZ) / (1 - LZ), 0, 1);
      end
      else if Shade < LZ then
      begin
        if not Fitted then ShCov[I] := EnsureRange((LZ - Shade) / (LZ + 1), 0, 1)
        else if LZ > 0 then ShCov[I] := EnsureRange((LZ - Shade) / LZ, 0, 1)
        else ShCov[I] := 1;
      end;
    end;
  end;
  if Length(SR) > 0 then
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        I := Y * W + X;
        F := 0;
        for P := 0 to 2 do
          for Q := 0 to 2 do
          begin
            OX := X + P / 3;
            OY := Y + Q / 3;
            XI := Floor(OX); YI := Floor(OY); FX := OX - XI; FY := OY - YI;
            X1 := EnsureRange(XI + 1, 0, W - 1); Y1 := EnsureRange(YI + 1, 0, H - 1);
            XI := EnsureRange(XI, 0, W - 1); YI := EnsureRange(YI, 0, H - 1);
            A0 := SR[YI * W + XI]; A1 := SR[YI * W + X1];
            B0 := SR[Y1 * W + XI]; B1 := SR[Y1 * W + X1];
            Shade := (A0 + (A1 - A0) * FX) * (1 - FY) + (B0 + (B1 - B0) * FX) * FY;
            F := F + FxContourEval(Gloss, EnsureRange(Shade, 0, 1));
          end;
        Shade := F / 9;
        HiCov[I] := 0;
        ShCov[I] := 0;
        if Shade > LZ then
        begin
          if LZ < 1 then HiCov[I] := EnsureRange((Shade - LZ) / (1 - LZ), 0, 1);
        end
        else if Shade < LZ then
        begin
          if not Fitted then ShCov[I] := EnsureRange((LZ - Shade) / (LZ + 1), 0, 1)
          else if LZ > 0 then ShCov[I] := EnsureRange((LZ - Shade) / LZ, 0, 1)
          else ShCov[I] := 1;
        end;
      end;
end;

function FxNeutralMix(Mode: TBlendMode; var R, G, B, W: Double): Boolean;
var
  N: Double;
begin
  Result := FillIsSpecial(Mode);
  if not Result then Exit;
  N := FillNeutral(Mode);
  if W > 1 then W := 1;
  FillNeutralize(N, W, R, G, B);
  W := 1;
end;

end.
