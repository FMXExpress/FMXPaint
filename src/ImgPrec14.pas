unit ImgPrec14;

(*
  FMXPaint - how Photoshop rounds its 8-bit mixes (round 14, prec14).

  The question
  ------------
  adjustments/adjustment_nested_composition_4.psd (psd-tools' MIT corpus,
  saved by Photoshop 21.2) differed by up to 27 levels: a steep
  posterising Curves layer magnified one-level differences in the layers
  below it. The working hypothesis was that Photoshop hands an adjustment
  layer a backdrop kept at more than 8 bits (16-bit or float) and floors
  only its final output.

  What the data says
  ------------------
  It does not. Replaying that file outside the compositor (its layer
  pixels, masks and our Curves / Exposure tables, every intermediate
  quantised one way or another, compared with Photoshop's merged image):
    - 8 bits, every mix truncated (what we did):         max 33, mean 0.57
    - float or 16-bit backdrop, LUT index rounded:       max 22, mean 0.14
    - float backdrop, LUTs interpolated:                 max 19, mean 0.31
    - 8 bits, coverage x mask rounded, every Normal and
      Darken mix rounded to the nearest level:          max  0, mean 0
  So the adjustment layers receive an ordinary 8-bit backdrop; what the
  layers below it did differently is that each mix over an opaque
  backdrop rounds, (S a + D (255 - a) + 127) div 255, where we truncated
  D + (S - D) a div 255 toward zero. The steep curve only made that half
  level visible.
  The same holds without any adjustment layer: 2layers.psb (Photoshop
  CC 2017) is a half-transparent layer over an opaque background; all
  2817 edge values fit rounding exactly and 1278 of them miss with
  truncation. Its twin 2layers.psd holds the same layers, but its merged
  image fits floor exactly: that file has only the resolution and layer
  state resources (1005, 1024) and no version info (1057), which every
  file in the corpus that names Photoshop as its creator has; a
  GIMP-written file looks the same (transparentbg-gimp.psd). PsdTruncWriter marks such files, and their
  documents keep the truncating mixes (TImgDocument.BlendTrunc8).

  What changed
  ------------
  The compositors' 8-bit mixes over an opaque backdrop round
  (ImgCore.BlendPixelEx levels):
    - a layer's own pixels (ImgLayers.BlendLayer, TRaster.Draw, the plain
      and adjustment-only paths of TImgDocument.Composite, ImgAdjust's
      DrawObjRect, the colour picker's CompositePixelAt):
      BlendPixelLayer(At), Normal / Pass Through / Dissolve, Darken,
      Lighten, and Multiply, Screen, Overlay with the product rounded too,
      (D S + 127) div 255;
    - layer effects (ImgLayerFx): BlendPixelPs(At), Normal, Darken and
      Lighten only (rounding their Multiply moved layer_params.psd's
      already-unmatched contour pixels by one level);
    - an adjustment layer's mask and opacity mix (ImgAdjust.BlendBack) in
      the same modes: invert_rgb, threshold_grayscale, the
      brightness / contrast files and nested_composition_3 now match
      exactly.
  BlendPixel itself (painting tools, filters, selections) keeps the old
  truncating mix; BlendPixelTrunc(At) names it.
  The other modes (dodge, burn, add, subtract, difference, the light
  modes, the HSL modes ...) keep truncation: rounding them helped some
  files and moved others away (the fill-scaled-blend set by one level).
  Measured over the whole psd-tools corpus against round 13, with the
  fidelity test's own matte unchanged (TestPsdFidelity mattes with
  BlendPixelTrunc as before): 101 files closer to Photoshop's merged
  image on max or mean, none further on verdict, max or mean;
  nested_composition_4 goes from explained (max 27, mean 0.36) to an
  exact match. layer_mask_data.psd's share above 8 levels goes from
  0.02 % to 0.03 % (mask-edge pixels already 8 off) while its mean drops
  from 0.92 to 0.26.
  Where Photoshop mixes over a pixel that is not opaque it works on
  premultiplied 8-bit values (clipping-alpha/adjustment_clip_normal.psd:
  an Invert and a 50 % black clip over a 50 % transparent base come out
  as round(round(premultiplied) * 255 / alpha)); our straight-alpha mixes
  do not model that, so they are unchanged, and the clipped layers that
  paint onto a base taken as opaque (ImgLayers' clipping seed and
  ApplyAdjustmentClipped) keep the truncating mix wherever the base's
  real alpha is below 255 (TCtx.TruncBuf / TruncA).
  The 16-bit compositor (ImgLayersHi) is not changed.
  Sources: the merged images of psd-tools' corpus (MIT). The MIT Patchy
  editor's docs agree in kind (docs/blend-modes.md: its calibrated 8-bit
  kernels round half up, and "Photoshop quantizes opacity to a byte
  before weighting"); on its 65 Photoshop-rendered fixtures (.psd + .bmp)
  this change lowers the mean difference on 25 and raises it on 4, by at
  most 0.31 (photoshop-shape-gradient, whose gradient is already about 2.5
  levels too dark: truncation toward the white backdrop hid part of that).
  Adobe's community forums only say that 8-bit adjustment layers work in
  sequence on the 8-bit result of the layers below; no Adobe document on
  the rounding was found.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

(* a PSD file whose merged image was not made by a Photoshop that rounds
   its mixes: it has the resolution and layer state resources (1005, 1024)
   but no version info (1057). FMXPaint's own files have no 1024. *)
function PsdTruncWriter(HasRes1005, HasRes1024, HasRes1057: Boolean): Boolean;

implementation

function PsdTruncWriter(HasRes1005, HasRes1024, HasRes1057: Boolean): Boolean;
begin
  Result := HasRes1005 and HasRes1024 and not HasRes1057;
end;

end.
