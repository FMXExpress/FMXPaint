unit ImgFxBevel;

(*
  FMXPaint - Bevel and Emboss as Photoshop draws it (layer effects, see
  ImgLayerFx), and the way the effects of the "special" blend modes mix.

  Fitted against the merged images Photoshop stored in the psd-tools test
  files (layer_effects.psd: inner bevel and emboss, size 41, on text;
  layer_comps.psd: inner bevel, size 100, light at 120 degrees, in Linear
  Dodge and Linear Burn; layer_params.psd: pillow emboss, size 5). Shape =
  the layer's alpha (0..1), S = the size in pixels, d = depth / 100.

  Height (technique Smooth)
  - the alpha blurred twice by a square box of width w = 2 r + 1 (a tent
    reaching w pixels each way of the edge, so the slope lies half inside
    and half outside the layer's edge), r = trunc(S / 2) for the inner and
    the outer bevel, r = trunc(S / 4) for emboss and pillow emboss (they
    take half the size each side of the edge).
  - the surface's slope is the height's central difference times k = w d
    (the steepest slope of the tent, times the depth: 45 degrees at 100 %).
    Down turns it over.
  - Chisel Hard / Chisel Soft keep the distance-based profile of ImgLayerFx
    (the corpus has no file that shows them alone).

  Lighting (all techniques)
  - the normal N = (-k dH/dx, -k dH/dy, 1) normalised; the light L =
    (cos a cos t, -cos a sin t, sin a) for the angle t and altitude a;
    shade = N . L (through the gloss contour), flat = sin a:
        highlight = clamp((shade - flat) / (1 - flat), 0, 1)
        shadow    = clamp((flat - shade) / flat, 0, 1)
    (the shadow's scale is 1 / flat: a surface facing away from the light
    at 90 degrees is fully dark). The chisels keep the earlier scale
    1 / (flat + 1) (not fitted).
  - pillow emboss: the part drawn on the backdrop (beside the layer) is lit
    with the surface turned over: it dips into the backdrop where emboss
    would rise from it; the part on the layer is lit as emboss.
  - mean error over those layers' interiors: about 1 level.

  Special blend modes (Color Burn, Linear Burn, Color Dodge, Linear Dodge,
  Vivid Light, Linear Light, Difference): an effect's coverage times its
  opacity does not fade it; its colour moves towards the mode's neutral
  colour N by that amount and blends in full (as fill opacity does,
  ImgBlendOpts): S' = N + (S - N) w, result = Blend(B, S'). Fitted on the
  bevel of layer_comps.psd (mean error 7.4 levels with the plain fade, 0.3
  with this).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math, ImgCore, ImgLayerFx;

(* two passes of a (2 R + 1) square box over a W x H plane, zero outside *)
procedure FxBoxBlur2(var P: TFxSingleArray; W, H, R: Integer);

(* the box radius of a smooth bevel of Size pixels in Style (ImgLayerFx's
   BevelStyle numbers) *)
function FxBevelRadius(Style: Integer; Size: Double): Integer;

(* the smooth bevel's height over W x H from the shape, and the slope
   factor k (w x depth / 100, negative for Down) *)
procedure FxBevelSmoothHeight(const Shape: TFxSingleArray; W, H, Style: Integer; Size, Depth: Double;
  Up: Boolean; out Ht: TFxSingleArray; out K: Double);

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

function FxBevelRadius(Style: Integer; Size: Double): Integer;
begin
  if Style in [2, 3] then Result := Trunc(Size / 4 + 1e-6)
  else Result := Trunc(Size / 2 + 1e-6);
  if Result < 0 then Result := 0;
end;

procedure FxBevelSmoothHeight(const Shape: TFxSingleArray; W, H, Style: Integer; Size, Depth: Double;
  Up: Boolean; out Ht: TFxSingleArray; out K: Double);
var
  R, M, PW, PH, X, Y: Integer;
  P: TFxSingleArray;
begin
  R := FxBevelRadius(Style, Size);
  K := (2 * R + 1) * Depth / 100;
  if not Up then K := -K;
  SetLength(Ht, W * H);
  if R <= 0 then
  begin
    for X := 0 to W * H - 1 do Ht[X] := Shape[X];
    Exit;
  end;
  (* blurred on a plane padded by the blur's reach (2 R), so that what the
     first pass spreads past W x H reaches the second *)
  M := 2 * R;
  PW := W + 2 * M;
  PH := H + 2 * M;
  SetLength(P, PW * PH);
  for X := 0 to PW * PH - 1 do P[X] := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do P[(Y + M) * PW + X + M] := Shape[Y * W + X];
  FxBoxBlur2(P, PW, PH, R);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do Ht[Y * W + X] := P[(Y + M) * PW + X + M];
end;

procedure FxBevelLight(const Ht, Tx: TFxSingleArray; W, H: Integer; K, TK, AngleDeg, AltDeg: Double;
  const Gloss: TFxContour; Fitted, Flip: Boolean; out HiCov, ShCov: TFxSingleArray);
var
  X, Y, I, XL, XR, YT, YB: Integer;
  Th, Ph, LX, LY, LZ, GX, GY, Len, Shade: Double;
  Lin: Boolean;
begin
  SetLength(HiCov, W * H);
  SetLength(ShCov, W * H);
  Th := AngleDeg * Pi / 180;
  Ph := EnsureRange(AltDeg, 0, 90) * Pi / 180;
  LX := Cos(Ph) * Cos(Th);
  LY := -Cos(Ph) * Sin(Th);
  LZ := Sin(Ph);
  Lin := FxContourIsLinear(Gloss);
  for Y := 0 to H - 1 do
  begin
    YT := Max(Y - 1, 0);
    YB := Min(Y + 1, H - 1);
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      XL := Max(X - 1, 0);
      XR := Min(X + 1, W - 1);
      GX := (Ht[Y * W + XR] - Ht[Y * W + XL]) / 2 * K;
      GY := (Ht[YB * W + X] - Ht[YT * W + X]) / 2 * K;
      if Tx <> nil then
      begin
        GX := GX + (Tx[Y * W + XR] - Tx[Y * W + XL]) / 2 * TK;
        GY := GY + (Tx[YB * W + X] - Tx[YT * W + X]) / 2 * TK;
      end;
      if Flip then
      begin
        GX := -GX;
        GY := -GY;
      end;
      Len := Sqrt(GX * GX + GY * GY + 1);
      Shade := (-GX * LX - GY * LY + LZ) / Len;
      if not Lin then Shade := FxContourEval(Gloss, (Shade + 1) / 2) * 2 - 1;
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
