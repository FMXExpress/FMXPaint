unit ImgBlendOpts;

(*
  FMXPaint - Advanced Blending (Photoshop's "Blending Options"): fill
  opacity, knockout, "Blend clipped layers as group", "Blend interior
  effects as group" and "Transparency shapes layer", and how the
  compositors (ImgLayers at 8 bits, ImgLayersHi at 16) draw them.

  Model
  - The options live in the object's layer effects (ImgLayerFx.TLayerFx,
    TImgObject.LayerFx): FillOpacity (0..255), Knockout (0 none, 1
    shallow, 2 deep), ClipsOver (= "Blend clipped layers as group" off),
    BlendInterior, TransShapes. An object whose options are all at their
    defaults and that has no effects has no TLayerFx (SetBlendOptions
    frees it). So they go to .fxp files with the effects (chunk 'LYFX',
    JSON keys "fill", "knockout", "clips-over", "blend-interior",
    "transparency-shapes"), undo with them, and the effects dialog and the
    objects panel edit them.
  - PSD: 'iOpa' (fill), 'knko', 'clbl', 'infx', 'tsly' (ImgPsd reads and
    writes them; a block read from a file is written back in its place, so
    an unchanged file keeps its bytes).

  Fill opacity (fitted against the merged images Photoshop stored in the
  psd-tools test files, fill-scaled-blend/*, at 8 and 16 bits, RGB and
  grey; B backdrop, S the layer's colour, a its alpha, o opacity x mask,
  f fill, all 0..1, Blend the mode's formula):
  - most modes: fill is a second opacity: result = B + (Blend(B, S) - B) *
    a * o * f.
  - the "special eight" modes do not fade: their colour moves towards the
    mode's neutral colour N (the colour that leaves B unchanged), and the
    layer keeps its full alpha:
        S' = N + (S - N) * f
        result = B + (Blend(B, S') - B) * a * o        ("Transparency
                                                         shapes layer" on)
        S' = N + (S - N) * f * a
        result = B + (Blend(B, S') - B) * o            (off: the alpha
                                                         fades like fill)
    N = 1 (white) for Color Burn and Linear Burn, 0 (black) for Color
    Dodge, Linear Dodge (Add) and Difference, 0.5 for Vivid Light and
    Linear Light. Max error over the corpus: 1 level at 8 bits, 0 at 16.
    Hard Mix has no neutral colour; it fades as the other modes (Linear
    Light, Difference and Hard Mix have no test file).
  - a clipping group ("Blend clipped layers as group" on): the clipped
    layers paint onto the base's own colour, unfaded and opaque; then the
    base's fill applies to that composite as to the base alone, with the
    base's alpha (fitted: *-baseclip-*-g).
  - "Blend clipped layers as group" off (fitted: *-baseclip-*-u, *-clip-
    *-ungrouped): X = the backdrop with the base blended over it as if
    opaque (its colour with the fill rule, its alpha taken as 1), then each
    clipped layer composited onto X as usual; result = the backdrop mixed
    with X by the base's alpha * opacity * mask.
  - effects: an object in a special mode with effects has its colours
    moved to S' before the effects are computed and its fill taken as
    100 %.

  Knockout (fitted: transparency/knockout-*, fill-scaled-blend/*knockout*,
  transparency/knockout-isolated-groups): where the layer is, the backdrop
  is replaced by a knockout backdrop K, the layer is blended onto K (its
  colour with the fill rule, as if opaque: coverage f, or 1 and S' in the
  special modes), and the result X replaces the backdrop by a * o:
      result = B + (X - B) * a * o.
  - shallow: K is what was below the layer's group when the group began:
    transparent in an isolated group, the backdrop of a Pass Through group
    (at the top level, as deep);
  - deep: K is the Background layer (the bottom object, a plain layer
    named "Background", as Photoshop's), or transparent without one; an
    isolated group on the way stops it (K transparent there).
  A group with knockout knocks out with its composite.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgWorkSpace;

const
  KnockNone = 0;
  KnockShallow = 1;
  KnockDeep = 2;
  KnockoutIds: array[0..2] of string = ('none', 'shallow', 'deep');

type
  TBlendOptions = record
    Fill: Byte;            (* fill opacity 0..255 *)
    Knockout: Byte;        (* KnockNone / KnockShallow / KnockDeep *)
    BlendClips: Boolean;   (* "Blend clipped layers as group" (default on) *)
    BlendInterior: Boolean;(* "Blend interior effects as group" (default off) *)
    TransShapes: Boolean;  (* "Transparency shapes layer" (default on) *)
    ChanOff: Cardinal;     (* compose2: channels left out of the blend (bit I =
                              channel I; ImgChanBlend), default 0 *)
  end;

(* ---- the options of an object ---- *)
function DefaultBlendOptions: TBlendOptions;
function GetBlendOptions(O: TImgObject): TBlendOptions;
(* sets them; creates the object's TLayerFx when needed and frees an empty
   one (no effects, options at their defaults, nothing kept from a PSD) *)
procedure SetBlendOptions(O: TImgObject; const B: TBlendOptions);
function BlendOptionsEqual(const A, B: TBlendOptions): Boolean;
function ObjFillOpacity(O: TImgObject): Byte;
function ObjKnockout(O: TImgObject): Byte;
(* "Blend clipped layers as group" off, drawn by the compositor (a base
   with effects keeps the effects' own way, ImgLayerFx.LayerFxClipsOver) *)
function ObjClipsSeparate(O: TImgObject): Boolean;
function KnockoutFromId(const S: string): Integer;   (* -1 when unknown *)

(* ---- fill opacity ---- *)
(* the special modes whose fill opacity moves the colour to a neutral one *)
function FillIsSpecial(M: TBlendMode): Boolean;
function FillNeutral(M: TBlendMode): Double;
(* ImgLayerFx: True when Fx's fill is drawn by the special rule in Mode
   (N: the neutral colour) *)
function FillSpecialFor(Fx: TLayerFx; Mode: TBlendMode; out N: Double): Boolean;
procedure FillNeutralize(N, F: Double; var R, G, B: Double);
(* the pixels the compositor blends for O's own colour Src in Mode: nil
   when Src is blended as it is (Opacity then carries the fill: times
   f), else a new raster (same size and place) with the colours moved to
   S' (the caller frees it) *)
function FillSource8(O: TImgObject; Src: TRaster; Mode: TBlendMode; var Opacity: Byte): TRaster;
function FillSource16(O: TImgObject; Src: TRaster16; Mode: TBlendMode; var Opacity: Byte): TRaster16;
(* ---- compose32 ---- "Transparency shapes layer" off with effects in a
   special mode (fitted: the inner-effect-blend-mode files with flag0): the layer
   counts as opaque over its whole extent, for the fill rule and for its
   effects. ImgLayerFx draws the effects of Content as returned here: the
   colour moved towards the neutral colour N by the alpha, S'' = N + (S -
   N) * a, alpha 1 (the effects' fill rule then gives S' = N + (S - N) * f
   * a). nil when that does not apply (Content is not O's own pixels, or
   is opaque already). The caller frees the result. *)
function FillShapesContent8(O: TImgObject; Content: TRaster; CL, CT: Integer; Mode: TBlendMode): TRaster;
function FillShapesContent16(O: TImgObject; Content: TRaster16; CL, CT: Integer; Mode: TBlendMode): TRaster16;
(* ---- end compose32 ---- *)
(* Opacity times the fill (Pass Through groups, plain modes) *)
function FillTimes(O: TImgObject; Opacity: Byte): Byte;
(* ---- compose32 ---- a Pass Through group (Doc[K]) whose fill opacity
   is under 100 % and that holds an adjustment layer composites as an
   isolated (Normal) group at opacity x fill: the adjustment acts on the
   group's own layers only (fitted: passthrough_fill_adjustment.psd). One
   without adjustments keeps mixing its pass-through composite by opacity
   x fill (passthrough_fill_blendmode.psd is closer that way; a soft-edged
   Lighter Color layer there is not matched by either) *)
function PassFillIsolated(Doc: TImgDocument; K: Integer): Boolean;
(* ---- end compose32 ---- *)

(* ---- compositor helpers ---- *)
procedure OpaqueRaster8(R: TRaster);
procedure OpaqueRaster16(R: TRaster16);
(* Buf := Buf mixed with X (premultiplied) by Shape's alpha * Opacity *
   mask; Buf and X cover CR; Shape's pixel (0,0) is document (SL, ST) and
   is transparent outside it *)
procedure MixShape8(Buf, X: TRaster; const CR: TIntRect; Shape: TRaster; SL, ST: Integer;
  Opacity: Byte; M: TLayerMask);
procedure MixShape16(Buf, X: TRaster16; const CR: TIntRect; Shape: TRaster16; SL, ST: Integer;
  Opacity: Byte; M: TLayerMask);
(* the document's Background layer (deep knockouts stop there), or nil *)
function KnockBackground(Doc: TImgDocument): TImgObject;
(* an object of Doc[First..Last] knocks out *)
function RangeHasKnockout(Doc: TImgDocument; First, Last: Integer): Boolean;
(* Dest (covers CR) := the knockout backdrop: Buf (pixel (0,0) at document
   (BL, BT); nil = none) or else Obj's pixels, transparent elsewhere *)
procedure KnockBackdrop8(Dest: TRaster; const CR: TIntRect; Buf: TRaster; BL, BT: Integer;
  Obj: TImgObject);
procedure KnockBackdrop16(Dest: TRaster16; const CR: TIntRect; Buf: TRaster16; BL, BT: Integer;
  Obj: TImgObject);

(* ---- CMYK documents: the special fill moves the colour to the neutral
   one in the document's inks (Photoshop's stored values, 1 = no ink: N is
   the same constant for each channel), not in RGB ---- *)
type
  TWsFill = record
    Use: Boolean;      (* the fill blends in the inks *)
    N, F: Double;
    TransShapes: Boolean;
  end;

(* the working-space fill of O in Mode (Use False: none; the RGB rule of
   FillSource8/16 applies) *)
function WsFillFor(Doc: TImgDocument; O: TImgObject; Mode: TBlendMode): TWsFill;
(* as TWsBlender.Blend8 / Blend16, with Src's colour moved by Fill *)
procedure WsFillBlend8(W: TWsBlender; const Fill: TWsFill; var Dst: TPixel; const Src: TPixel;
  Mode: TBlendMode; Cov: Integer);
procedure WsFillBlend16(W: TWsBlender; const Fill: TWsFill; var DR, DG, DB, DA: Word;
  SR, SG, SB, SA: Word; Mode: TBlendMode; Cov: Integer);

(* ---- PSD ('knko', 'clbl', 'infx', 'tsly'; 'iOpa' goes with the effects,
   ImgLayerFxPsd) ---- *)
(* reads the options from a layer's kept blocks (PsdKeep format) into O;
   names what is not drawn in Reasons. A special-mode fill this unit has
   no model for (with effects, over transparency or without
   "Transparency shapes layer") stays in Keep as its 'iOpa' block
   and is not drawn, as before. Bottom: the file's bottom layer (nil:
   O is) *)
procedure PsdBlendOptsAttach(O: TImgObject; var Keep: TBytes; Cmyk, Bits32: Boolean;
  Bottom: TImgObject; DocW, DocH: Integer; var Reasons: string; FileMode: Integer = 3);
(* Keep with the values of those blocks set to O's options (Keep itself
   when they already hold them) *)
function PsdBlendPatchKeep(O: TImgObject; const Keep: TBytes): TBytes;
(* blocks (PsdKeep format) for the options that differ from Photoshop's
   defaults and that Written (the kept blocks written, or nil) lacks *)
function PsdBlendBlocks(O: TImgObject; const Written: TBytes): TBytes;

implementation

uses
  ImgPsdLayers;

{ ---- options ---- }

function DefaultBlendOptions: TBlendOptions;
begin
  Result.Fill := 255;
  Result.Knockout := KnockNone;
  Result.BlendClips := True;
  Result.BlendInterior := False;
  Result.TransShapes := True;
  Result.ChanOff := 0; (* compose2 *)
end;

function GetBlendOptions(O: TImgObject): TBlendOptions;
var
  Fx: TLayerFx;
begin
  Result := DefaultBlendOptions;
  Fx := ObjFx(O);
  if Fx = nil then Exit;
  Result.Fill := Fx.FillOpacity;
  Result.Knockout := Fx.Knockout;
  Result.BlendClips := not Fx.ClipsOver;
  Result.BlendInterior := Fx.BlendInterior;
  Result.TransShapes := Fx.TransShapes;
  Result.ChanOff := Fx.ChanOff; (* compose2 *)
end;

function BlendOptionsEqual(const A, B: TBlendOptions): Boolean;
begin
  Result := (A.Fill = B.Fill) and (A.Knockout = B.Knockout) and (A.BlendClips = B.BlendClips) and
    (A.BlendInterior = B.BlendInterior) and (A.TransShapes = B.TransShapes) and
    (A.ChanOff = B.ChanOff); (* compose2 *)
end;

procedure SetBlendOptions(O: TImgObject; const B: TBlendOptions);
var
  Fx: TLayerFx;
begin
  Fx := ObjFx(O);
  if (Fx = nil) and BlendOptionsEqual(B, DefaultBlendOptions) then Exit;
  if Fx = nil then Fx := EnsureObjFx(O);
  Fx.FillOpacity := B.Fill;
  Fx.Knockout := Min(B.Knockout, KnockDeep);
  Fx.ClipsOver := not B.BlendClips;
  Fx.BlendInterior := B.BlendInterior;
  Fx.TransShapes := B.TransShapes;
  Fx.ChanOff := B.ChanOff and $F; (* compose2 *)
  Fx.DropCache;
  if (Fx.Count = 0) and (Length(Fx.PsdRaw) = 0) and not Fx.HasRef and
    BlendOptionsEqual(B, DefaultBlendOptions) then ClearObjFx(O);
end;

function ObjFillOpacity(O: TImgObject): Byte;
var
  Fx: TLayerFx;
begin
  Fx := ObjFx(O);
  if (Fx = nil) or O.IsAdjustment then Result := 255 else Result := Fx.FillOpacity;
end;

function ObjKnockout(O: TImgObject): Byte;
var
  Fx: TLayerFx;
begin
  Fx := ObjFx(O);
  if (Fx = nil) or O.IsAdjustment then Result := KnockNone else Result := Fx.Knockout;
end;

function ObjClipsSeparate(O: TImgObject): Boolean;
var
  Fx: TLayerFx;
begin
  Fx := ObjFx(O);
  Result := (Fx <> nil) and Fx.ClipsOver and not O.IsAdjustment and not LayerFxActive(O) and
    not (O.IsGroup and (O.BlendMode = bmPassThrough));
end;

function KnockoutFromId(const S: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(KnockoutIds) do
    if SameText(S, KnockoutIds[I]) then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

{ ---- fill opacity ---- }

function FillIsSpecial(M: TBlendMode): Boolean;
begin
  Result := M in [bmColorBurn, bmLinearBurn, bmColorDodge, bmAdd, bmVividLight, bmLinearLight,
    bmDifference];
end;

function FillNeutral(M: TBlendMode): Double;
begin
  case M of
    bmColorBurn, bmLinearBurn: Result := 1;
    bmVividLight, bmLinearLight: Result := 0.5;
  else
    Result := 0;
  end;
end;

function FillSpecialFor(Fx: TLayerFx; Mode: TBlendMode; out N: Double): Boolean;
begin
  N := FillNeutral(Mode);
  (* compose32: also without "Transparency shapes layer" (the content
     comes through FillShapesContent8 / 16 then) *)
  Result := (Fx <> nil) and (Fx.FillOpacity < 255) and FillIsSpecial(Mode);
end;



procedure FillNeutralize(N, F: Double; var R, G, B: Double);
begin
  R := N + (R - N) * F;
  G := N + (G - N) * F;
  B := N + (B - N) * F;
end;

function Byte255(V: Double): Byte; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 255 then Result := 255
  else Result := Trunc(V + 0.5);
end;

function Word65535(V: Double): Word; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 65535 then Result := 65535
  else Result := Trunc(V + 0.5);
end;

(* ---- compose32 ---- *)
function ShapesApplies(O: TImgObject; W, H, CL, CT: Integer; Mode: TBlendMode): Boolean;
var
  Fx: TLayerFx;
begin
  Fx := ObjFx(O);
  Result := (Fx <> nil) and (Fx.FillOpacity < 255) and not Fx.TransShapes and FillIsSpecial(Mode) and
    not O.IsAdjustment and not O.IsGroup and (CL = O.Left) and (CT = O.Top) and
    (W = O.Raster.Width) and (H = O.Raster.Height) and (W * H > 0);
end;

function FillShapesContent8(O: TImgObject; Content: TRaster; CL, CT: Integer; Mode: TBlendMode): TRaster;
var
  I: Integer;
  N, A: Double;
  P: PPixel;
  Any: Boolean;
begin
  Result := nil;
  if (Content = nil) or not ShapesApplies(O, Content.Width, Content.Height, CL, CT, Mode) then Exit;
  Any := False;
  for I := 0 to Length(Content.Data) - 1 do
    if Content.Data[I].A < 255 then
    begin
      Any := True;
      Break;
    end;
  if not Any then Exit;
  N := FillNeutral(Mode) * 255;
  Result := Content.Clone;
  P := Result.PixelPtr(0, 0);
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    A := P^.A / 255;
    P^.R := Byte255(N + (P^.R - N) * A);
    P^.G := Byte255(N + (P^.G - N) * A);
    P^.B := Byte255(N + (P^.B - N) * A);
    P^.A := 255;
    Inc(P);
  end;
end;

function FillShapesContent16(O: TImgObject; Content: TRaster16; CL, CT: Integer; Mode: TBlendMode): TRaster16;
var
  I: Integer;
  N, A: Double;
  P: PPixel16;
  Any: Boolean;
begin
  Result := nil;
  if (Content = nil) or not ShapesApplies(O, Content.Width, Content.Height, CL, CT, Mode) then Exit;
  Any := False;
  for I := 0 to Length(Content.Data) - 1 do
    if Content.Data[I].A < 65535 then
    begin
      Any := True;
      Break;
    end;
  if not Any then Exit;
  N := FillNeutral(Mode) * 65535;
  Result := Content.Clone;
  P := Result.PixelPtr(0, 0);
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    A := P^.A / 65535;
    P^.R := Word65535(N + (P^.R - N) * A);
    P^.G := Word65535(N + (P^.G - N) * A);
    P^.B := Word65535(N + (P^.B - N) * A);
    P^.A := 65535;
    Inc(P);
  end;
end;
(* ---- end compose32 ---- *)

function FillTimes(O: TImgObject; Opacity: Byte): Byte;
var
  F: Integer;
begin
  F := ObjFillOpacity(O);
  if F >= 255 then Result := Opacity else Result := (Opacity * F + 127) div 255;
end;

(* ---- compose32 ---- *)
function PassFillIsolated(Doc: TImgDocument; K: Integer): Boolean;
var
  O: TImgObject;
  I: Integer;
begin
  Result := False;
  O := Doc[K];
  if not (O.IsGroup and (O.BlendMode = bmPassThrough) and (ObjFillOpacity(O) < 255)) then Exit;
  I := K - 1;
  while (I >= 0) and (Doc[I].Depth > O.Depth) do
  begin
    if Doc[I].Visible and Doc[I].IsAdjustment and not Doc[I].IsGroup then
    begin
      Result := True;
      Exit;
    end;
    Dec(I);
  end;
end;
(* ---- end compose32 ---- *)

function FillSource8(O: TImgObject; Src: TRaster; Mode: TBlendMode; var Opacity: Byte): TRaster;
var
  Fx: TLayerFx;
  F, N, FA: Double;
  I: Integer;
  P: PPixel;
begin
  Result := nil;
  Fx := ObjFx(O);
  if (Fx = nil) or (Fx.FillOpacity >= 255) or O.IsAdjustment then Exit;
  if not FillIsSpecial(Mode) then
  begin
    Opacity := FillTimes(O, Opacity);
    Exit;
  end;
  F := Fx.FillOpacity / 255;
  N := FillNeutral(Mode) * 255;
  Result := Src.Clone;
  if Result.Width * Result.Height = 0 then Exit;
  P := Result.PixelPtr(0, 0);
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    if P^.A > 0 then
    begin
      if Fx.TransShapes then FA := F
      else
      begin
        (* the transparency fades like the fill; the layer is opaque *)
        FA := F * P^.A / 255;
        P^.A := 255;
      end;
      P^.R := Byte255(N + (P^.R - N) * FA);
      P^.G := Byte255(N + (P^.G - N) * FA);
      P^.B := Byte255(N + (P^.B - N) * FA);
    end;
    Inc(P);
  end;
end;

function FillSource16(O: TImgObject; Src: TRaster16; Mode: TBlendMode; var Opacity: Byte): TRaster16;
var
  Fx: TLayerFx;
  F, N, FA: Double;
  I: Integer;
  P: PPixel16;
begin
  Result := nil;
  Fx := ObjFx(O);
  if (Fx = nil) or (Fx.FillOpacity >= 255) or O.IsAdjustment then Exit;
  if not FillIsSpecial(Mode) then
  begin
    Opacity := FillTimes(O, Opacity);
    Exit;
  end;
  F := Fx.FillOpacity / 255;
  N := FillNeutral(Mode) * 65535;
  Result := Src.Clone;
  if Result.Width * Result.Height = 0 then Exit;
  P := Result.PixelPtr(0, 0);
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    if P^.A > 0 then
    begin
      if Fx.TransShapes then FA := F
      else
      begin
        FA := F * P^.A / 65535;
        P^.A := 65535;
      end;
      P^.R := Word65535(N + (P^.R - N) * FA);
      P^.G := Word65535(N + (P^.G - N) * FA);
      P^.B := Word65535(N + (P^.B - N) * FA);
    end;
    Inc(P);
  end;
end;

{ ---- compositor helpers ---- }

procedure OpaqueRaster8(R: TRaster);
var
  I: Integer;
  P: PPixel;
begin
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    P^.A := 255;
    Inc(P);
  end;
end;

procedure OpaqueRaster16(R: TRaster16);
var
  I: Integer;
  P: PPixel16;
begin
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    P^.A := 65535;
    Inc(P);
  end;
end;

procedure MixShape8(Buf, X: TRaster; const CR: TIntRect; Shape: TRaster; SL, ST: Integer;
  Opacity: Byte; M: TLayerMask);
var
  R: TIntRect;
  XX, Y: Integer;
  B, T, S: PPixel;
  K, Wb, Wt, W: Double;
begin
  R := IntersectIntRect(CR, IntRect(SL, ST, SL + Shape.Width, ST + Shape.Height));
  if RectIsEmpty(R) or (Opacity = 0) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    B := Buf.PixelPtr(R.Left - CR.Left, Y - CR.Top);
    T := X.PixelPtr(R.Left - CR.Left, Y - CR.Top);
    S := Shape.PixelPtr(R.Left - SL, Y - ST);
    for XX := R.Left to R.Right - 1 do
    begin
      if S^.A > 0 then
      begin
        K := S^.A / 255 * Opacity / 255;
        if M <> nil then K := K * M.ValueAt(XX, Y) / 255;
        if K >= 1 then B^ := T^
        else if K > 0 then
        begin
          Wb := B^.A * (1 - K);
          Wt := T^.A * K;
          W := Wb + Wt;
          if W > 0 then
          begin
            B^.R := Byte255((B^.R * Wb + T^.R * Wt) / W);
            B^.G := Byte255((B^.G * Wb + T^.G * Wt) / W);
            B^.B := Byte255((B^.B * Wb + T^.B * Wt) / W);
          end;
          B^.A := Byte255(W);
        end;
      end;
      Inc(B);
      Inc(T);
      Inc(S);
    end;
  end;
end;

procedure MixShape16(Buf, X: TRaster16; const CR: TIntRect; Shape: TRaster16; SL, ST: Integer;
  Opacity: Byte; M: TLayerMask);
var
  R: TIntRect;
  XX, Y: Integer;
  B, T, S: PPixel16;
  K, Wb, Wt, W: Double;
begin
  R := IntersectIntRect(CR, IntRect(SL, ST, SL + Shape.Width, ST + Shape.Height));
  if RectIsEmpty(R) or (Opacity = 0) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    B := Buf.PixelPtr(R.Left - CR.Left, Y - CR.Top);
    T := X.PixelPtr(R.Left - CR.Left, Y - CR.Top);
    S := Shape.PixelPtr(R.Left - SL, Y - ST);
    for XX := R.Left to R.Right - 1 do
    begin
      if S^.A > 0 then
      begin
        K := S^.A / 65535 * Opacity / 255;
        if M <> nil then K := K * M.ValueAt(XX, Y) / 255;
        if K >= 1 then B^ := T^
        else if K > 0 then
        begin
          Wb := B^.A * (1 - K);
          Wt := T^.A * K;
          W := Wb + Wt;
          if W > 0 then
          begin
            B^.R := Word65535((B^.R * Wb + T^.R * Wt) / W);
            B^.G := Word65535((B^.G * Wb + T^.G * Wt) / W);
            B^.B := Word65535((B^.B * Wb + T^.B * Wt) / W);
          end;
          B^.A := Word65535(W);
        end;
      end;
      Inc(B);
      Inc(T);
      Inc(S);
    end;
  end;
end;

function KnockBackground(Doc: TImgDocument): TImgObject;
var
  O: TImgObject;
begin
  Result := nil;
  if Doc.Count < 2 then Exit;
  O := Doc[0];
  if (O.Depth = 0) and not O.IsGroup and not O.IsAdjustment and not O.Clipped and O.Visible and
    SameText(O.Name, 'Background') then Result := O;
end;

function RangeHasKnockout(Doc: TImgDocument; First, Last: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := Max(First, 0) to Min(Last, Doc.Count - 1) do
    if Doc[I].Visible and (ObjKnockout(Doc[I]) <> KnockNone) then
    begin
      Result := True;
      Exit;
    end;
end;

procedure KnockBackdrop8(Dest: TRaster; const CR: TIntRect; Buf: TRaster; BL, BT: Integer;
  Obj: TImgObject);
var
  R: TIntRect;
begin
  Dest.Clear(clTransparentPx);
  if Buf <> nil then
  begin
    R := IntersectIntRect(CR, IntRect(BL, BT, BL + Buf.Width, BT + Buf.Height));
    if not RectIsEmpty(R) then
      Dest.CopyRect(Buf, IntRect(R.Left - BL, R.Top - BT, R.Right - BL, R.Bottom - BT),
        R.Left - CR.Left, R.Top - CR.Top);
  end
  else if Obj <> nil then
    Dest.CopyRect(Obj.Raster, Obj.Raster.BoundsRect, Obj.Left - CR.Left, Obj.Top - CR.Top);
end;

procedure KnockBackdrop16(Dest: TRaster16; const CR: TIntRect; Buf: TRaster16; BL, BT: Integer;
  Obj: TImgObject);
var
  R: TIntRect;
  H: TRaster16;
  T: TRaster16;
  I: Integer;
begin
  if Length(Dest.Data) > 0 then FillChar(Dest.Data[0], Length(Dest.Data) * SizeOf(TPixel16), 0);
  if Buf <> nil then
  begin
    R := IntersectIntRect(CR, IntRect(BL, BT, BL + Buf.Width, BT + Buf.Height));
    if not RectIsEmpty(R) then
      Dest.CopyRect(Buf, IntRect(R.Left - BL, R.Top - BT, R.Right - BL, R.Bottom - BT),
        R.Left - CR.Left, R.Top - CR.Top);
  end
  else if Obj <> nil then
  begin
    H := ObjHi(Obj);
    if (H <> nil) and (H.Width = Obj.Raster.Width) and (H.Height = Obj.Raster.Height) then
      Dest.CopyRect(H, H.BoundsRect, Obj.Left - CR.Left, Obj.Top - CR.Top)
    else
    begin
      T := TRaster16.Create(Obj.Raster.Width, Obj.Raster.Height);
      try
        for I := 0 to Length(T.Data) - 1 do T.Data[I] := Px8To16(Obj.Raster.Data[I]);
        Dest.CopyRect(T, T.BoundsRect, Obj.Left - CR.Left, Obj.Top - CR.Top);
      finally
        T.Free;
      end;
    end;
  end;
end;

{ ---- CMYK ---- }

function WsFillFor(Doc: TImgDocument; O: TImgObject; Mode: TBlendMode): TWsFill;
var
  W: TWsBlender;
begin
  Result.Use := False;
  Result.N := FillNeutral(Mode);
  Result.F := ObjFillOpacity(O) / 255;
  Result.TransShapes := GetBlendOptions(O).TransShapes;
  (* compose32: and in linear light (a 32-bit document) *)
  if (Result.F >= 1) or not FillIsSpecial(Mode) or
    not (DocWorkSpace(Doc) in [wsCmyk, wsLinear]) then Exit;
  W := WsBlenderFor(Doc, Mode);
  Result.Use := (W <> nil) and (W.Space in [wsCmyk, wsLinear]);
end;

function To8(V: Double): Byte; inline;
begin
  Result := Byte255(V * 255);
end;

procedure FillBlendX(W: TWsBlender; const Fill: TWsFill; var DR, DG, DB, DA: Double;
  SR, SG, SB, SA: Double; Mode: TBlendMode; Cov: Double; Q8: Boolean);
var
  Sw, Dw, Ow, F: Double;
  D, S, Bl, Res: TWsVec;
  I, N: Integer;
  R8, G8, B8: Byte;
begin
  F := Fill.F;
  if not Fill.TransShapes then
  begin
    (* the transparency fades like the fill *)
    F := F * SA;
    SA := 1;
  end;
  Sw := SA * Cov;
  if Sw <= 0 then Exit;
  Dw := DA;
  N := W.Channels;
  if Q8 then W.ToSpace8(To8(SR), To8(SG), To8(SB), S) else W.ToSpace(SR, SG, SB, S);
  for I := 0 to N - 1 do S[I] := Fill.N + (S[I] - Fill.N) * F;
  if Dw <= 0 then
  begin
    for I := 0 to 3 do Res[I] := S[I];
    Ow := Sw;
  end
  else
  begin
    if Q8 then W.ToSpace8(To8(DR), To8(DG), To8(DB), D) else W.ToSpace(DR, DG, DB, D);
    W.BlendVec(D, S, Mode, Bl);
    for I := 0 to N - 1 do Bl[I] := S[I] + (Bl[I] - S[I]) * Dw;
    if Dw >= 1 then
    begin
      for I := 0 to N - 1 do Res[I] := D[I] + (Bl[I] - D[I]) * Sw;
      Ow := 1;
    end
    else
    begin
      Ow := Sw + Dw * (1 - Sw);
      for I := 0 to N - 1 do Res[I] := (Bl[I] * Sw + D[I] * Dw * (1 - Sw)) / Ow;
    end;
  end;
  for I := N to 3 do Res[I] := 0;
  if Q8 then
  begin
    W.FromSpace8(Res, R8, G8, B8);
    DR := R8 / 255;
    DG := G8 / 255;
    DB := B8 / 255;
  end
  else
    W.FromSpace(Res, DR, DG, DB);
  DA := Ow;
end;

procedure WsFillBlend8(W: TWsBlender; const Fill: TWsFill; var Dst: TPixel; const Src: TPixel;
  Mode: TBlendMode; Cov: Integer);
var
  DR, DG, DB, DA: Double;
begin
  if (Src.A = 0) or (Cov <= 0) then Exit;
  DR := Dst.R / 255;
  DG := Dst.G / 255;
  DB := Dst.B / 255;
  DA := Dst.A / 255;
  FillBlendX(W, Fill, DR, DG, DB, DA, Src.R / 255, Src.G / 255, Src.B / 255, Src.A / 255, Mode,
    Cov / 255, True);
  Dst.R := To8(DR);
  Dst.G := To8(DG);
  Dst.B := To8(DB);
  Dst.A := To8(DA);
end;

procedure WsFillBlend16(W: TWsBlender; const Fill: TWsFill; var DR, DG, DB, DA: Word;
  SR, SG, SB, SA: Word; Mode: TBlendMode; Cov: Integer);
var
  R, G, B, A: Double;
begin
  if (SA = 0) or (Cov <= 0) then Exit;
  R := DR / 65535;
  G := DG / 65535;
  B := DB / 65535;
  A := DA / 65535;
  FillBlendX(W, Fill, R, G, B, A, SR / 65535, SG / 65535, SB / 65535, SA / 65535, Mode,
    Cov / 65535, False);
  DR := Word65535(R * 65535);
  DG := Word65535(G * 65535);
  DB := Word65535(B * 65535);
  DA := Word65535(A * 65535);
end;

{ ---- PSD ---- }

const
  PsdOptKeys: array[0..3] of string = ('knko', 'clbl', 'infx', 'tsly');

function OptValue(const B: TBlendOptions; K: Integer): Byte;
begin
  case K of
    0: Result := B.Knockout;
    1: Result := Ord(B.BlendClips);
    2: Result := Ord(B.BlendInterior);
  else
    Result := Ord(B.TransShapes);
  end;
end;

(* ---- compose2 ---- 'brst' (channel blending restrictions): the
   channels left out, u32 each (big-endian), in the file's channel order *)
function PsdBrstRead(const Keep: TBytes; FileMode: Integer): Cardinal;
var
  I, Ofs, Len, K: Integer;
  Sig, Key: string;
  C: Cardinal;
begin
  Result := 0;
  I := 0;
  while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if Key <> 'brst' then Continue;
    for K := 0 to Len div 4 - 1 do
    begin
      C := (Cardinal(Keep[Ofs + K * 4]) shl 24) or (Cardinal(Keep[Ofs + K * 4 + 1]) shl 16) or
        (Cardinal(Keep[Ofs + K * 4 + 2]) shl 8) or Keep[Ofs + K * 4 + 3];
      (* a greyscale file's one channel: all three of the RGB pixels *)
      if (FileMode = 1) and (C = 0) then Result := Result or 7
      else if C < 4 then Result := Result or (Cardinal(1) shl C);
    end;
  end;
end;

function PsdBrstData(Off: Cardinal): TBytes;
var
  C, N: Integer;
begin
  Result := nil;
  N := 0;
  for C := 0 to 3 do
    if (Off and (Cardinal(1) shl C)) <> 0 then
    begin
      SetLength(Result, (N + 1) * 4);
      Result[N * 4] := 0;
      Result[N * 4 + 1] := 0;
      Result[N * 4 + 2] := 0;
      Result[N * 4 + 3] := C;
      Inc(N);
    end;
end;

(* Keep with its 'brst' block holding Off (dropped when Off = 0); Keep
   itself when it already does or has none (PsdBlendBlocks adds one) *)
function PsdBrstPatch(const Keep: TBytes; Off: Cardinal): TBytes;
var
  I, Ofs, Len: Integer;
  Sig, Key: string;
  V: TBytes;
  Had: Boolean;
begin
  Result := Keep;
  Had := PsdKeepHas(Keep, 'brst');
  if not Had then Exit;
  if Had and (PsdBrstRead(Keep, 3) = Off) then Exit;
  Result := nil;
  V := PsdBrstData(Off);
  I := 0;
  while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if Key <> 'brst' then PsdKeepAdd(Result, Sig, Key, Keep, Ofs, Len)
    else if Length(V) > 0 then
    begin
      PsdKeepAdd(Result, Sig, Key, V, 0, Length(V));
      V := nil;
    end;
  end;
end;
(* ---- end compose2 ---- *)

procedure PsdBlendOptsAttach(O: TImgObject; var Keep: TBytes; Cmyk, Bits32: Boolean;
  Bottom: TImgObject; DocW, DocH: Integer; var Reasons: string; FileMode: Integer);
var
  B: TBlendOptions;
  I, Ofs, Len: Integer;
  Sig, Key: string;
  Fx: TLayerFx;
  Same: Boolean;
begin
  (* ---- compose2 ---- the channel checkboxes ('brst'; adjustments too) *)
  B := GetBlendOptions(O);
  B.ChanOff := PsdBrstRead(Keep, FileMode);
  if B.ChanOff <> GetBlendOptions(O).ChanOff then SetBlendOptions(O, B);
  (* ---- end compose2 ---- *)
  if O.IsAdjustment then Exit;
  B := GetBlendOptions(O);
  I := 0;
  while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if Len < 1 then Continue;
    if Key = 'knko' then B.Knockout := Min(Keep[Ofs], KnockDeep)
    else if Key = 'clbl' then B.BlendClips := Keep[Ofs] <> 0
    else if Key = 'infx' then B.BlendInterior := Keep[Ofs] <> 0
    else if Key = 'tsly' then B.TransShapes := Keep[Ofs] <> 0;
  end;
  Fx := ObjFx(O);
  Same := (Fx <> nil) and (Fx.PsdSig <> '') and (Fx.PsdSig = Fx.Signature);
  (* a special fill without a model: kept, not drawn *)
  (* compose32: "Transparency shapes layer" off has its model now
     (FillShapesContent8 / 16) *)
  (* compose2: a special fill over a backdrop that is not opaque is drawn
     too (ImgChanBlend.FillSplitNeeded): its fill is no longer kept aside *)
  SetBlendOptions(O, B);
  Fx := ObjFx(O);
  if Same and (Fx <> nil) then Fx.PsdSig := Fx.Signature;
  (* what the compositor does not draw: these with effects *)
  if LayerFxActive(O) then
  begin
    if B.Knockout <> KnockNone then PsdAddReason(Reasons, 'knockout');
    if not B.BlendClips and not B.BlendInterior and (O.BlendMode <> bmNormal) then
      PsdAddReason(Reasons, 'clipped layers not blended as a group');
  end;
  (* ---- compose32 ---- a 32-bit file: Photoshop blends in linear light,
     and so does FMXPaint now (ImgLinear32; the special fill moves the
     linear colour, WsFillFor) *)
  (* ---- end compose32 ---- *)
  (* a CMYK file: the fill moves the inks, which FMXPaint rebuilds from
     the RGB pixels (their black generation differs) *)
  if Cmyk and (B.Fill < 255) and FillIsSpecial(O.BlendMode) then
    PsdAddReason(Reasons, 'fill opacity in CMYK (inks rebuilt from RGB)');
  (* a Pass Through group's fill: drawn as its opacity, which the test
     files with soft-edged Lighter Color layers and with adjustment layers
     inside do not quite match *)
  (* ---- compose32 ---- with an adjustment inside: drawn as Photoshop
     does (PassFillIsolated); without: its opacity times the fill *)
  if O.IsGroup and (O.BlendMode = bmPassThrough) and (B.Fill < 255) then
    PsdAddReason(Reasons, 'fill opacity of Pass Through groups');
  (* a Pass Through group as a clipping base, its clipped layers not blended
     as a group *)
  if not B.BlendClips and O.IsGroup and (O.BlendMode = bmPassThrough) then
    PsdAddReason(Reasons, 'clipped layers not blended as a group');
end;

function PsdBlendPatchKeep(O: TImgObject; const Keep: TBytes): TBytes;
var
  B: TBlendOptions;
  I, J, Ofs, Len: Integer;
  Sig, Key: string;
  V: Byte;
  Src: TBytes;
begin
  Result := PsdBrstPatch(Keep, GetBlendOptions(O).ChanOff); (* compose2 *)
  if O.IsAdjustment then Exit;
  B := GetBlendOptions(O);
  (* a kept 'iOpa' (a fill that was not drawn) gives way to the object's
     own fill, which the effects writer writes *)
  if (B.Fill < 255) and PsdKeepHas(Result, 'iOpa') then
  begin
    Src := Result;
    Result := nil;
    I := 0;
    while PsdKeepBlock(Src, I, Sig, Key, Ofs, Len) do
    begin
      Inc(I);
      if Key <> 'iOpa' then PsdKeepAdd(Result, Sig, Key, Src, Ofs, Len);
    end;
  end;
  I := 0;
  Src := Result;
  while PsdKeepBlock(Src, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if Len < 1 then Continue;
    for J := 0 to High(PsdOptKeys) do
      if Key = PsdOptKeys[J] then
      begin
        V := OptValue(B, J);
        if Result[Ofs] <> V then
        begin
          if Pointer(Result) = Pointer(Keep) then Result := Copy(Keep, 0, Length(Keep));
          Result[Ofs] := V;
        end;
      end;
  end;
end;

function PsdBlendBlocks(O: TImgObject; const Written: TBytes): TBytes;
var
  B, D: TBlendOptions;
  J: Integer;
  V: TBytes;
begin
  Result := nil;
  (* ---- compose2 ---- the channel checkboxes *)
  if (GetBlendOptions(O).ChanOff <> 0) and not ((Length(Written) > 0) and PsdKeepHas(Written, 'brst')) then
  begin
    V := PsdBrstData(GetBlendOptions(O).ChanOff);
    PsdKeepAdd(Result, '8BIM', 'brst', V, 0, Length(V));
  end;
  (* ---- end compose2 ---- *)
  if O.IsAdjustment then Exit;
  B := GetBlendOptions(O);
  D := DefaultBlendOptions;
  SetLength(V, 4);
  for J := 0 to High(PsdOptKeys) do
  begin
    if OptValue(B, J) = OptValue(D, J) then Continue;
    if (Length(Written) > 0) and PsdKeepHas(Written, PsdOptKeys[J]) then Continue;
    V[0] := OptValue(B, J);
    V[1] := 0;
    V[2] := 0;
    V[3] := 0;
    PsdKeepAdd(Result, '8BIM', PsdOptKeys[J], V, 0, 4);
  end;
end;

end.
