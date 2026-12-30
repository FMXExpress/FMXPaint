unit ImgClipFill;

(* comp12: the layers clipped to a base whose "Blend Clipped Layers as
   Group" is off and "Blend Interior Effects as Group" on.

   The base's Fill fades its pixels and, with interior effects blended as
   a group, the overlays, Satin and Inner Glow folded into them. The
   clipped layers are not faded by it: they are masked by the base's
   shape (its transparency, mask and opacity). Photoshop's flattening of
   psd-tools' advanced-blending.psd (a 28/255-Fill rectangle with a Color
   Overlay, a black rectangle clipped to it) shows the black at full
   strength over the faded overlay; Patchy's docs/ps-compat.md (MIT) gives
   the same rule.

   The compositor paints the clipped layers on a seed of the base's
   colour taken as opaque and blends the result with the base's alpha.
   ClipFillPremix8 / 16 turn the seed into one that gives the same
   result: alpha = the base's shape (its Styled alpha over the Fill,
   clamped), colour = what the faded base makes of the backdrop at that
   alpha (straight alpha, over an opaque backdrop only; elsewhere the
   pixel is left as it was). For a Normal base only. *)

interface

uses
  SysUtils, Math, ImgCore, ImgHiBit;

(* T: the base's Styled pixels, CR-sized; Buf: the backdrop, the same size *)
procedure ClipFillPremix8(T, Buf: TRaster; Fill: Double);
procedure ClipFillPremix16(T, Buf: TRaster16; Fill: Double);

implementation

procedure ClipFillPremix8(T, Buf: TRaster; Fill: Double);
var
  I, N: Integer;
  P, B: PPixel;
  A, AS_: Double;
begin
  if (T = nil) or (Buf = nil) or (Fill <= 0) or (Fill >= 1) then Exit;
  N := T.Width * T.Height;
  if (N = 0) or (Buf.Width <> T.Width) or (Buf.Height <> T.Height) then Exit;
  P := T.PixelPtr(0, 0);
  B := Buf.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if (P^.A > 0) and (B^.A = 255) then
    begin
      A := P^.A / 255;
      AS_ := Min(1, A / Fill);
      (* AS_ * S + (1 - AS_) * Bk = A * C + (1 - A) * Bk *)
      P^.R := EnsureRange(Round((A * P^.R + (AS_ - A) * B^.R) / AS_), 0, 255);
      P^.G := EnsureRange(Round((A * P^.G + (AS_ - A) * B^.G) / AS_), 0, 255);
      P^.B := EnsureRange(Round((A * P^.B + (AS_ - A) * B^.B) / AS_), 0, 255);
      P^.A := EnsureRange(Round(AS_ * 255), 0, 255);
    end;
    Inc(P);
    Inc(B);
  end;
end;

procedure ClipFillPremix16(T, Buf: TRaster16; Fill: Double);
var
  I, N: Integer;
  P, B: PPixel16;
  A, AS_: Double;
begin
  if (T = nil) or (Buf = nil) or (Fill <= 0) or (Fill >= 1) then Exit;
  N := T.Width * T.Height;
  if (N = 0) or (Buf.Width <> T.Width) or (Buf.Height <> T.Height) then Exit;
  P := T.PixelPtr(0, 0);
  B := Buf.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if (P^.A > 0) and (B^.A = 65535) then
    begin
      A := P^.A / 65535;
      AS_ := Min(1, A / Fill);
      P^.R := ClampD65535((A * P^.R + (AS_ - A) * B^.R) / AS_);
      P^.G := ClampD65535((A * P^.G + (AS_ - A) * B^.G) / AS_);
      P^.B := ClampD65535((A * P^.B + (AS_ - A) * B^.B) / AS_);
      P^.A := ClampD65535(AS_ * 65535);
    end;
    Inc(P);
    Inc(B);
  end;
end;

end.
