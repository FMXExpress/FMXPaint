unit ImgComp13;

(*
  FMXPaint - compositing details measured in round 13 (comp13 workstream).

  Classic gradients with more than two stops
  ------------------------------------------
  Photoshop's Classic interpolation with a Smoothness above 0 bends each
  colour channel on its own along a Catmull-Rom curve through the two
  stops of the segment and their neighbours (the end stops repeated past
  the ends), blended with the straight ramp by the Smoothness:
      out = lin + (cr - lin) * smoothness,   lin = p1 + (p2 - p1) t
      cr  = 1/2 (2 p1 + (p2 - p0) t + (2 p0 - 5 p1 + 4 p2 - p3) t^2
                 + (3 p1 - p0 - 3 p2 + p3) t^3)
  with t the segment position after the midpoint. A stop between two
  others gets the slope of its neighbours instead of a flat ease. Only
  gradients with more than two stops take this path (the hooks in
  ImgLayerFx.StopsAt and ImgGradMap); two-stop ramps keep their existing
  ease. This is how the MIT-licensed Patchy editor draws Classic
  gradients (src/core/blend_math.cpp, gradient_color; docs/gradients.md:
  "Classic applies the stored smoothness as cubic interpolation after
  destination-stop midpoint remapping"), ported here with credit:
  Copyright (c) 2026 Seth A. Robinson, MIT licence. Patchy's gradient
  maps use the same function (src/core/adjustment_layer.cpp,
  gradient_map_table); no corpus file has a Classic gradient map with
  more than two stops, so that path is unmeasured here.
  Checked against Photoshop's own merged images (psd-tools' MIT corpus):
  colormodes/4x4_16bit_grayscale.psd and 4x4_32bit_grayscale.psd go from
  max 10 / 18 to 0; fill_adjustments.psd (a four-stop gradient overlay
  under eleven adjustments) from max 19, mean 2.67 to max 9, mean 1.88.

  Pass Through groups with layer effects
  -------------------------------------
  Photoshop does not isolate a Pass Through group because it has layer
  effects: its layers keep blending with what lies below the group, and
  the effects come from the group's merged silhouette (Patchy's MIT
  docs/ps-compat.md, "Layer effects on GROUPS: Effects do NOT force
  isolation"; checked on Patchy's photoshop-group-fx-passthrough.psd and
  its Photoshop render .bmp). PassGroupOuterOnly tells the compositors
  (ImgLayers, ImgLayersHi) that a group's active effects are all outer
  ones (drop shadow, outer glow), which they then draw under the group's
  layers, knocked out by the silhouette as for a layer. Groups with
  interior effects keep the isolated drawing. Patchy's render: max 55,
  mean 3.06 before, 0 / 0 after.

  Outer effects of a layer in a mode other than Normal
  ----------------------------------------------------
  Photoshop's drop shadow and outer glow are not a layer under the
  object: the effect and the object each change the backdrop they both
  met and the changes add up, the effect taken back by the object's
  shape times its fill and opacity (Patchy's docs/ps-compat.md:
  "exterior effects are additive against the pre-effect backdrop").
  For Normal that is the same as drawing the object over the knocked-out
  effect; for other modes it is not (a Multiply layer over its own glow
  darkened the glow). OuterAdditive / OuterAddChannel do the sum, where
  the backdrop is opaque. Patchy's photoshop-interior-exterior-blending
  render: max 78, mean 0.69 before, max 1, mean 0.10 after.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  ImgCore;

(* one channel of a Classic segment: P0 the stop before the segment,
   P1 / P2 its stops, P3 the one after (any scale), T the position
   (0..1, midpoint applied), Smooth the smoothness 0..1 *)
function ClassicCrChannel(P0, P1, P2, P3, T, Smooth: Double): Double;

(* O's effects are on and every enabled one is a drop shadow or an outer
   glow *)
function PassGroupOuterOnly(O: TImgObject): Boolean;
(* Doc[K] is a visible Pass Through group drawn that way: PassGroupOuterOnly,
   fill 100 % (else isolated, PassFillIsolated), no knockout *)
function PassOuterGroup(Doc: TImgDocument; K: Integer): Boolean;

(* an object drawn in Mode whose outer effects (drop shadow, outer glow)
   add to the backdrop beside its own blend, not under it: Mode is not
   Normal, Pass Through or Dissolve and O has such an effect on *)
function OuterAdditive(O: TImgObject; Mode: TBlendMode): Boolean;

(* one channel of that sum: Bd the backdrop, Fx the backdrop with the
   outer effects painted (knocked out for an opaque Normal object),
   Ly the backdrop with the object blended, K the share of the outer
   effects the object takes back (ImgLayerFx.LayerFxPaintShare); Top
   255 or 65535 *)
function OuterAddChannel(Bd, Fx, Ly: Integer; K: Double; Top: Integer): Integer;

implementation

uses
  ImgLayerFx, ImgBlendOpts;

function PassOuterGroup(Doc: TImgDocument; K: Integer): Boolean;
var
  O: TImgObject;
begin
  O := Doc[K];
  Result := O.IsGroup and (O.BlendMode = bmPassThrough) and LayerFxActive(O) and
    PassGroupOuterOnly(O) and not PassFillIsolated(Doc, K) and (ObjKnockout(O) = KnockNone);
end;

function PassGroupOuterOnly(O: TImgObject): Boolean;
var
  Fx: TLayerFx;
  J, N: Integer;
begin
  Result := False;
  Fx := ObjFx(O);
  if (Fx = nil) or not Fx.Master then Exit;
  N := 0;
  for J := 0 to Fx.Count - 1 do
    if Fx[J].Enabled then
    begin
      if not (Fx[J].Kind in [fxDropShadow, fxOuterGlow]) then Exit;
      Inc(N);
    end;
  Result := N > 0;
end;

function OuterAdditive(O: TImgObject; Mode: TBlendMode): Boolean;
var
  Fx: TLayerFx;
  J: Integer;
begin
  Result := False;
  if (Mode = bmNormal) or (Mode = bmPassThrough) or (Mode = bmDissolve) then Exit;
  Fx := ObjFx(O);
  if (Fx = nil) or not Fx.Master then Exit;
  for J := 0 to Fx.Count - 1 do
    if Fx[J].Enabled and (Fx[J].Kind in [fxDropShadow, fxOuterGlow]) and (Fx[J].Opacity > 0) then
    begin
      Result := True;
      Exit;
    end;
end;

function OuterAddChannel(Bd, Fx, Ly: Integer; K: Double; Top: Integer): Integer;
var
  V: Double;
begin
  V := Bd + (Fx - Bd) * (1 - K) + (Ly - Bd);
  if V <= 0 then Result := 0
  else if V >= Top then Result := Top
  else Result := Round(V);
end;

function ClassicCrChannel(P0, P1, P2, P3, T, Smooth: Double): Double;
var
  Lin, Cub, T2, T3: Double;
begin
  T2 := T * T;
  T3 := T2 * T;
  Lin := P1 + (P2 - P1) * T;
  Cub := 0.5 * ((2.0 * P1) + (P2 - P0) * T + (2.0 * P0 - 5.0 * P1 + 4.0 * P2 - P3) * T2 +
    (3.0 * P1 - P0 - 3.0 * P2 + P3) * T3);
  Result := Lin + (Cub - Lin) * Smooth;
end;

end.
