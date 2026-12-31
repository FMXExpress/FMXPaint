unit ImgCmykComp;

(*
  FMXPaint - a CMYK document composited in CMYK from start to end.

  The general compositor (ImgLayers / ImgLayersHi) keeps RGB buffers. In a
  CMYK working space (ImgWorkSpace) it converts the layer and the backdrop
  to CMYK for every blend and converts the result back to RGB, so the inks
  of each colour are rebuilt from RGB ("minimum black") each time and the
  separation drifts from the file's. When the objects of a CMYK document
  still hold the CMYK channels they were read with (ImgCmykPlane), this
  unit composites the document the way Photoshop does: in a buffer of
  inks (C, M, Y, K as Photoshop stores them, 1 = no ink, and alpha),
  blending each object's own inks, and converts to RGB once at the end,
  through the same ICC transform that converted the file's layers and its
  merged image when it was read. An object without inks (painted, new,
  edited) has them rebuilt from RGB as before; where it is drawn as a
  plain copy (opaque Normal, or nothing below) its exact RGB is carried
  through to the result, so it looks as in the general compositor (a
  file's flattened preview stays exact).

  The rules are those of ImgWorkSpace (worked out from Photoshop's merged
  images): every separable mode applies its formula to each stored
  channel; Hue / Saturation / Color / Luminosity and Darker / Lighter
  Color as TCmykBlender.BlendVec; opacity, masks and semi-transparent
  pixels mix the four channels linearly (straight alpha); fill opacity in
  the special modes moves the colour to the mode's neutral value in the
  inks (ImgBlendOpts). 8-bit documents keep 8 bits a channel between
  steps (Photoshop's 8-bit CMYK), 16-bit documents 16.

  Adjustment layers act on the inks (verified on the psd-tools test files
  with the layers' own inks, merged image within 1 level unless noted):
    - Invert: 1 - v on each channel;
    - Posterize: each channel, N equal bands of the stored values (8 bits:
      of 0..255, as in RGB; 16 bits: of Photoshop's 0..32768;
      posterize_cmyk and posterize_16bits_cmyk exact);
    - Threshold: white when round(255 * L) >= level, L = (0.3 C + 0.59 M +
      0.11 Y) * K on the stored values; white = no ink, black = K only
      (threshold_cmyk: 0.02 % of the pixels, on the level's edge);
    - Brightness/Contrast: the RGB formula (ImgAdjustPs) on each of the
      four stored channels (legacy: brightnesscontrast_legacy_cmyk exact;
      modern: Photoshop's curve is approximated as in RGB);
    - Curves, Levels, Channel Mixer with the file's per-channel data:
      ImgWorkSpaceAdj's kernels;
    - Selective Color: the ranges from the colour the inks make (stored
      C, M, Y times K, taken as R, G, B; ImgAdjustMore's weights), the
      changes on the four real inks (relative: in proportion to the ink;
      selectivecolor_cmyk matches, but its page is plain white, so the
      ranges are not really tested by it);
    - other pointwise kinds (8 bits): through RGB (the colour converted to
      RGB, adjusted there, and back where it changed).
  Opacity, mask and blend mode of the adjustment mix it back in the inks.

  What it composites (anything else: the general compositor, as before):
  pixel objects (plain, text, smart objects, fills with pixels), groups
  (isolated or Pass Through, with opacity, fill opacity, masks), layer
  and vector masks, clipping groups ("Blend clipped layers as group"),
  every blend mode incl. Dissolve, fill opacity, and the adjustments
  above; (cmyk12) layer effects of pixel, text and fill layers, drawn on
  the inks by ImgLayerFx run on two stand-ins (ImgCmykFx: C M Y as R G B,
  then K), prepared before the row bands. (cmyk13) Effects of groups (on
  the group's isolated composite; Pass Through drawn as Normal) and of
  clipping bases (on the clipping group's composite), as the general
  compositor; effects in Hue, Saturation, Color, Luminosity (ImgCmykFx);
  knockout (ImgBlendOpts' model on the inks: the object blended onto the
  knockout backdrop K - the Background layer for deep, the group's start
  for shallow, transparent in an isolated group - and mixed back by its
  shape; with effects, the object's own pixels knock out under its
  effects: TwelveMonkeys fruit-cmyk-MeSa, max 238 -> 39; cmyk14: the
  outer effects that share its soft edge give way to its shape, whatever
  its fill: mean 0.53 -> 0.11, 2.22 % -> 0.09 % over 8); clipped layers
  blended separately ("Blend clipped layers as group" off); a frame's
  stroke (ImgFrame) in its colour's inks. (cmyk14) Effects in Dissolve,
  Darker / Lighter Color (ImgCmykFxMix); a group with effects that
  knocks out (its composite's shape, as a layer: no Photoshop
  reference); a clipping base with effects that knocks out, or with
  clipped layers that knock out to an object's inks (the Background, as
  the bands give it; not inside a Pass Through group, nor to the
  transparency of an isolated one); a clipping base with effects and
  "Blend interior effects as group" ('clips over', as ImgLayers).
  (cmyk15) Layers clipped to a base whose clipped layers blend as a group
  knock out to the base (shallow and deep, at the top level, in a Pass
  Through group, in an isolated group), the base's transparency not
  widened: Photoshop's rule as Patchy (MIT; docs/blend-modes-groups.md,
  "Knockout transparency", Photoshop COM captures) pins it; with the
  option off they knock out to the real backdrop (TwelveMonkeys
  fruit-cmyk-MeSa). A 'clips over' base that knocks out; a Pass Through
  group as a clipping base (its colour over the backdrop, as ImgLayers);
  layers clipped to an adjustment, an adjustment in Dissolve, and at 16
  bits the adjustments that go through RGB (the 16-bit compositor's
  kernel, ImgLayersHi; mixed in RGB as there); text mixed with a gamma
  (TImgDocument.TextGamma, on the stored values); a shape's own vector
  stroke over the layers clipped to it, in its colour's inks. No
  Photoshop-made file was found for any of these but the TwelveMonkeys
  one (the reference set's adjustment-records_cmyk, levels clipped to an
  adjustment: max 167 -> 25, mean 56.55 -> 7.89). Still not
  (CmykFallbackReason names them): effects the inks do not draw (a
  shape's own stroke under overlays), filter adjustments that are not
  per pixel, a Pass Through group with effects as a clipping base, and a
  clipped shallow knockout to a Pass Through band whose base has effects
  and blends its clipped layers separately.
  It is used only when at least one object has valid inks.

  The work is split into row bands (ImgHiPar), as the 16-bit compositor:
  everything here is per pixel.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit;

(* composites Doc inside CR (document coordinates) from its inks into
   Dest8 (document size; nil = none) or Dest16 (resized to CR); False when
   the document is not one this unit composites (nothing written) *)
function CmykCompositeTry(Doc: TImgDocument; Dest8: TRaster; Dest16: TRaster16; const CR: TIntRect): Boolean;
(* the document would be composited here *)
function CmykCompositeSupported(Doc: TImgDocument): Boolean;
(* every visible adjustment of Doc is applied on the inks here (not
   through RGB) *)
function CmykAdjustmentsOnInks(Doc: TImgDocument): Boolean;

(* ImgPsd: Reasons (one per line) without the ones the inks answer *)
function CmykInkReasons(Doc: TImgDocument; const Reasons: string): string;

(* ---- cmyk15 ---- why Doc is not composited here ('' when it is) *)
function CmykFallbackReason(Doc: TImgDocument): string;
(* ---- end cmyk15 ---- *)

var
  (* False (tests, timing): never composite from the inks *)
  CmykCompositeEnabled: Boolean = True;
  (* ---- cmyk15 ---- the 16-bit compositor's adjustment kernel (A: a
     TAdjustmentObject, R adjusted in place at full strength; set by
     ImgLayersHi): pointwise adjustments that go through RGB at 16 bits *)
  CmykAdjKernel16: procedure(A: TImgObject; R: TRaster16) = nil;
  (* ---- end cmyk15 ---- *)

implementation

uses
  ImgBlend, ImgTone, ImgAdjust, ImgAdjustPs, ImgWorkSpace, ImgWorkSpaceAdj, ImgCmyk, ImgCmykPlane,
  ImgLayerFx, ImgBlendOpts, ImgVecMask, ImgPsdVector, ImgHiPar, ImgAdjustMore,
  ImgMaskFx, (* maskfeather *)
  ImgChanBlend, ImgArtboard, (* compose2: channels left out of the blend; artboards *)
  ImgFxPrep, (* hifx16: WarmAdjustments *)
  ImgCmykFx, (* cmyk12: layer effects on the inks *)
  ImgCmykFxMix, (* cmyk14: Darker / Lighter Color *)
  ImgFrameHook, ImgCmykGrad; (* cmyk13: frame strokes in their inks *)

type
  TCPx = record
    V: array[0..3] of Single;   (* C M Y K, stored values 0..1 (1 = no ink) *)
    A: Single;
    (* Ex = 1: the pixel is a copy of an RGB colour (an object without
       inks, or an adjustment done in RGB): R, G, B (0..65535) are its
       exact colour and V its inks rebuilt from it; the RGB compositor
       would have that colour there too *)
    R, G, B, Ex: Word;
  end;
  PCPx = ^TCPx;
  TCPxArr = array of TCPx;

  (* a buffer of inks: pixel (0,0) is document (L, T) *)
  TCBuf = class
  public
    W, H, L, T: Integer;
    Px: TCPxArr;
    constructor CreateRect(const R: TIntRect);
    constructor CreateCopy(Src: TCBuf);
    function Clone: TCBuf;
    function At(X, Y: Integer): PCPx; inline; (* document coordinates *)
    function Rect: TIntRect;
  end;

  TIntArr = array of Integer;
  TPlaneArr = array of TCmykPlane;
  TMaskArr = array of TLayerMask;
  TPtrArr = array of Pointer;

  (* how an adjustment is applied *)
  TAdjWay = (awNone, awInvert, awPosterize, awThreshold, awBC, awKernel, awSelColor, awRgb);
  TAdjPrep = record
    Way: TAdjWay;
    Levels, Thr: Integer;
    Bright, Contr: Integer;
    Modern: Boolean;
    Lut: TToneLut;
    Kernel: Pointer;
    Sel: TSelColorTable;
    SelAbs: Boolean;
  end;
  TAdjPrepArr = array of TAdjPrep;

  TJob = record
    Doc: TImgDocument;
    CR: TIntRect;          (* the band *)
    Q8: Boolean;           (* 8 bits a channel between steps *)
    Ws: TWsBlender;
    Planes: TPlaneArr;
    Masks: TMaskArr;
    Adj: TAdjPrepArr;
    (* ---- cmyk12 ---- objects with layer effects: the prepared passes of
       the two stand-ins (TLayerFxPass, ImgCmykFx) and the stand-in
       objects they were prepared from *)
    FxA, FxB, FxObjA, FxObjB: TPtrArr;
    (* ---- end cmyk12 ---- *)
    (* ---- cmyk13 ---- knockout backdrops (ImgBlendOpts' rules): shallow =
       KoSh (a buffer of the band, the backdrop where the group began) or
       else object KoShObj's inks; deep = object KoDeepObj's inks; -1 =
       transparent *)
    KoSh: TCBuf;
    KoShObj, KoDeepObj: Integer;
    (* ---- end cmyk13 ---- *)
    (* ---- cmyk15 ---- deep = this buffer (the band's), before KoDeepObj:
       the clipping base, for the layers clipped to it (ClipFloorJob) *)
    KoDp: TCBuf;
    (* ---- end cmyk15 ---- *)
  end;
  PJob = ^TJob;

{ ---------- buffers ---------- }

constructor TCBuf.CreateRect(const R: TIntRect);
var
  I: Integer;
begin
  inherited Create;
  L := R.Left;
  T := R.Top;
  W := Max(0, R.Right - R.Left);
  H := Max(0, R.Bottom - R.Top);
  SetLength(Px, W * H);
  if Length(Px) = 0 then Exit;
  Px[0].V[0] := 1;
  Px[0].V[1] := 1;
  Px[0].V[2] := 1;
  Px[0].V[3] := 1;
  Px[0].A := 0;
  Px[0].R := 0;
  Px[0].G := 0;
  Px[0].B := 0;
  Px[0].Ex := 0;
  (* the rest by doubling copies *)
  I := 1;
  while I < Length(Px) do
  begin
    Move(Px[0], Px[I], Min(I, Length(Px) - I) * SizeOf(TCPx));
    Inc(I, I);
  end;
end;

constructor TCBuf.CreateCopy(Src: TCBuf);
begin
  inherited Create;
  L := Src.L;
  T := Src.T;
  W := Src.W;
  H := Src.H;
  SetLength(Px, Length(Src.Px));
  if Length(Px) > 0 then Move(Src.Px[0], Px[0], Length(Px) * SizeOf(TCPx));
end;

function TCBuf.Clone: TCBuf;
begin
  Result := TCBuf.CreateCopy(Self);
end;

function TCBuf.At(X, Y: Integer): PCPx;
begin
  Result := @Px[(Y - T) * W + (X - L)];
end;

function TCBuf.Rect: TIntRect;
begin
  Result := IntRect(L, T, L + W, T + H);
end;

{ ---------- helpers ---------- }

var
  NoFill: TWsFill;

function Clamp01(V: Double): Double; inline;
begin
  if V <= 0 then Result := 0 else if V >= 1 then Result := 1 else Result := V;
end;

function Qz(const J: TJob; V: Double): Single; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if J.Q8 then Result := Round(V * 255) / 255
  else Result := Round(V * 65535) / 65535;
end;

procedure QzPx(const J: TJob; var P: TCPx); inline;
var
  I: Integer;
begin
  for I := 0 to 3 do P.V[I] := Qz(J, P.V[I]);
  P.A := Qz(J, P.A);
end;

procedure ToVec(const P: TCPx; out V: TWsVec); inline;
begin
  V[0] := P.V[0];
  V[1] := P.V[1];
  V[2] := P.V[2];
  V[3] := P.V[3];
end;

function MaskOn(O: TImgObject): TLayerMask;
begin
  Result := O.LayerMask;
  if (Result <> nil) and not Result.Enabled then Result := nil;
  if (Result <> nil) and O.IsAdjustment then Result := nil;
  if Result <> nil then Result.SyncToOwner(O);
  if O.VecShape <> nil then Result := VecMaskOn(O, Result);
  Result := MaskFxOn(O, Result); (* maskfeather: density and feather *)
end;

function UnitTopFrom(Doc: TImgDocument; I, Last, Depth: Integer): Integer;
begin
  Result := I;
  while (Result < Last) and (Doc[Result].Depth > Depth) do Inc(Result);
end;

{ ---------- an object's inks ---------- }

(* the object's own colour inside the band, as inks *)
function ObjInks(const J: TJob; K: Integer): TCBuf;
var
  O: TImgObject;
  R: TIntRect;
  X, Y: Integer;
  P: TCmykPlane;
  Hi: TRaster16;
  S: PPixel;
  S16: PPixel16;
  D: PCPx;
  V: TWsVec;
  C, M, Ye, Kk: Double;
begin
  O := J.Doc[K];
  R := IntersectIntRect(J.CR, O.DocRect);
  Result := TCBuf.CreateRect(R);
  if RectIsEmpty(R) then Exit;
  P := J.Planes[K];
  Hi := nil;
  if not J.Q8 then
  begin
    Hi := ObjHi(O);
    if (Hi <> nil) and ((Hi.Width <> O.Raster.Width) or (Hi.Height <> O.Raster.Height)) then Hi := nil;
  end;
  for Y := R.Top to R.Bottom - 1 do
  begin
    S := O.Raster.PixelPtr(R.Left - O.Left, Y - O.Top);
    if Hi <> nil then S16 := Hi.PixelPtr(R.Left - O.Left, Y - O.Top) else S16 := nil;
    D := Result.At(R.Left, Y);
    for X := R.Left to R.Right - 1 do
    begin
      if S16 <> nil then D^.A := S16^.A / 65535 else D^.A := S^.A / 255;
      if D^.A > 0 then
      begin
        D^.Ex := 0;
        if P <> nil then
        begin
          P.Sample(X - O.Left, Y - O.Top, C, M, Ye, Kk);
          D^.V[0] := C;
          D^.V[1] := M;
          D^.V[2] := Ye;
          D^.V[3] := Kk;
        end
        else
        begin
          if S16 <> nil then J.Ws.ToSpace(S16^.R / 65535, S16^.G / 65535, S16^.B / 65535, V)
          else J.Ws.ToSpace8(S^.R, S^.G, S^.B, V);
          D^.V[0] := V[0];
          D^.V[1] := V[1];
          D^.V[2] := V[2];
          D^.V[3] := V[3];
          D^.Ex := 1;
          if S16 <> nil then
          begin
            D^.R := S16^.R;
            D^.G := S16^.G;
            D^.B := S16^.B;
          end
          else
          begin
            D^.R := S^.R * 257;
            D^.G := S^.G * 257;
            D^.B := S^.B * 257;
          end;
        end;
        if J.Q8 and (P <> nil) and (P.Bits = 16) then QzPx(J, D^);
      end;
      Inc(S);
      if S16 <> nil then Inc(S16);
      Inc(D);
    end;
  end;
end;

{ ---------- mixing ---------- }

(* Src (one colour, alpha SA) over D by Mode with coverage Cov (0..1);
   Fill: a CMYK special fill (ImgBlendOpts.WsFillFor) *)
procedure BlendPx(const J: TJob; var D: TCPx; const S: TCPx; Mode: TBlendMode; Cov: Double;
  X, Y: Integer; const Fill: TWsFill);
var
  Sw, Dw, Ow, F, SA: Double;
  DV, SV, Bl, Res: TWsVec;
  I: Integer;
begin
  SA := S.A;
  if Mode = bmDissolve then
  begin
    if J.Q8 then
    begin
      if not DissolveKeep(X, Y, (Round(SA * 255) * Round(Cov * 255) + 127) div 255) then Exit;
    end
    else if not DissolveKeep16(X, Y, Round(SA * Cov * 65535)) then Exit;
    D := S;
    D.A := 1;
    Exit;
  end;
  ToVec(S, SV);
  if Fill.Use then
  begin
    F := Fill.F;
    if not Fill.TransShapes then
    begin
      F := F * SA;
      SA := 1;
    end;
    for I := 0 to 3 do SV[I] := Fill.N + (SV[I] - Fill.N) * F;
  end;
  Sw := SA * Cov;
  if Sw <= 0 then Exit;
  Dw := D.A;
  if not Fill.Use and ((Mode = bmNormal) or (Mode = bmPassThrough)) then
  begin
    if (Sw >= 1) or (Dw <= 0) then
    begin
      (* nothing of the backdrop shows: a copy *)
      D := S;
      if Dw <= 0 then D.A := Sw else D.A := 1;
      QzPx(J, D);
      Exit;
    end;
  end
  else if Dw <= 0 then
  begin
    D := S;
    for I := 0 to 3 do D.V[I] := SV[I];
    if Fill.Use then D.Ex := 0;
    D.A := Sw;
    QzPx(J, D);
    Exit;
  end;
  ToVec(D, DV);
  if (Mode = bmNormal) or (Mode = bmPassThrough) then Bl := SV
  else
  begin
    J.Ws.BlendVec(DV, SV, Mode, Bl);
    for I := 0 to 3 do Bl[I] := SV[I] + (Bl[I] - SV[I]) * Dw;
  end;
  if Dw >= 1 then
  begin
    for I := 0 to 3 do Res[I] := DV[I] + (Bl[I] - DV[I]) * Sw;
    Ow := 1;
  end
  else
  begin
    Ow := Sw + Dw * (1 - Sw);
    for I := 0 to 3 do Res[I] := (Bl[I] * Sw + DV[I] * Dw * (1 - Sw)) / Ow;
  end;
  for I := 0 to 3 do D.V[I] := Res[I];
  D.A := Ow;
  D.Ex := 0;
  QzPx(J, D);
end;

(* the coverage of a pixel: opacity times mask, as the RGB compositors
   round it *)
function CovAt(const J: TJob; Opacity: Byte; M: TLayerMask; X, Y: Integer): Double; inline;
var
  MV: Integer;
begin
  if M = nil then
  begin
    Result := Opacity / 255;
    Exit;
  end;
  MV := M.ValueAt(X, Y);
  if J.Q8 then Result := ((Opacity * MV + 127) div 255) / 255
  else Result := ((Opacity * MV * 65535 + 32512) div 65025) / 65535;
end;

procedure BlendBuf(const J: TJob; Dst, Src: TCBuf; Mode: TBlendMode; Opacity: Byte;
  M: TLayerMask; const Fill: TWsFill);
var
  R: TIntRect;
  X, Y: Integer;
  S, D: PCPx;
  Cov: Double;
begin
  if Opacity = 0 then Exit;
  R := IntersectIntRect(Dst.Rect, Src.Rect);
  if RectIsEmpty(R) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    S := Src.At(R.Left, Y);
    D := Dst.At(R.Left, Y);
    for X := R.Left to R.Right - 1 do
    begin
      if S^.A > 0 then
      begin
        Cov := CovAt(J, Opacity, M, X, Y);
        if Cov > 0 then BlendPx(J, D^, S^, Mode, Cov, X, Y, Fill);
      end;
      Inc(S);
      Inc(D);
    end;
  end;
end;

(* O's own colour or composite Src with its fill opacity *)
(* ---- cmyk15 ---- text gamma (TImgDocument.TextGamma): a text object's
   coverage mixed in gamma space on the stored values (1 = no ink, as RGB's
   1 = white), as ImgLayers.GammaMixPixel mixes R, G, B. No Photoshop-made
   CMYK file with text and a merged image to fit or check it on (the one
   found, Patchy's photoshop-cmyk-style-colors, stores no merged image) *)
function TextGammaOf(const J: TJob; O: TImgObject): Double;
begin
  Result := 0;
  if O.TextGammaBlend and (J.Doc.TextGamma > 0) and (Abs(J.Doc.TextGamma - 1) > 0.001) then
    Result := J.Doc.TextGamma;
end;

procedure GammaBuf(const J: TJob; Dst, Src: TCBuf; Opacity: Byte; M: TLayerMask; G: Double);
var
  R: TIntRect;
  X, Y, I: Integer;
  S, D: PCPx;
  WS, WD, WO: Double;
begin
  if Opacity = 0 then Exit;
  R := IntersectIntRect(Dst.Rect, Src.Rect);
  if RectIsEmpty(R) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    S := Src.At(R.Left, Y);
    D := Dst.At(R.Left, Y);
    for X := R.Left to R.Right - 1 do
    begin
      if S^.A > 0 then
      begin
        WS := S^.A * CovAt(J, Opacity, M, X, Y);
        if (WS >= 1) or ((WS > 0) and (D^.A <= 0)) then BlendPx(J, D^, S^, bmNormal, CovAt(J, Opacity, M, X, Y), X, Y, NoFill)
        else if WS > 0 then
        begin
          WD := D^.A * (1 - WS);
          WO := WS + WD;
          for I := 0 to 3 do
            D^.V[I] := Power((Power(Clamp01(S^.V[I]), G) * WS + Power(Clamp01(D^.V[I]), G) * WD) / WO, 1 / G);
          D^.A := WO;
          D^.Ex := 0;
          QzPx(J, D^);
        end;
      end;
      Inc(S);
      Inc(D);
    end;
  end;
end;
(* ---- end cmyk15 ---- *)

procedure DrawFilled(const J: TJob; K: Integer; Buf, Src: TCBuf; Mode: TBlendMode; Opacity: Byte;
  M: TLayerMask);
var
  O: TImgObject;
  Fill: TWsFill;
begin
  O := J.Doc[K];
  Fill := WsFillFor(J.Doc, O, Mode);
  if not Fill.Use then Opacity := FillTimes(O, Opacity);
  (* ---- cmyk15 ---- *)
  if not Fill.Use and ((Mode = bmNormal) or (Mode = bmPassThrough)) and (TextGammaOf(J, O) > 0) then
  begin
    GammaBuf(J, Buf, Src, Opacity, M, TextGammaOf(J, O));
    Exit;
  end;
  (* ---- end cmyk15 ---- *)
  BlendBuf(J, Buf, Src, Mode, Opacity, M, Fill);
end;

(* Pass Through: Buf := Buf mixed with T by K (premultiplied) *)
procedure MixPassThrough(const J: TJob; Buf, T: TCBuf; Opacity: Byte; M: TLayerMask);
var
  X, Y, I: Integer;
  B, P: PCPx;
  K, Wb, Wt: Double;
begin
  if (Opacity = 255) and (M = nil) then
  begin
    if Length(T.Px) > 0 then Move(T.Px[0], Buf.Px[0], Length(T.Px) * SizeOf(TCPx));
    Exit;
  end;
  for Y := Buf.T to Buf.T + Buf.H - 1 do
  begin
    B := Buf.At(Buf.L, Y);
    P := T.At(Buf.L, Y);
    for X := Buf.L to Buf.L + Buf.W - 1 do
    begin
      K := CovAt(J, Opacity, M, X, Y);
      if K >= 1 then B^ := P^
      else if K > 0 then
      begin
        Wb := B^.A * (1 - K);
        Wt := P^.A * K;
        if Wb + Wt <= 0 then B^.A := 0
        else if Wt <= 0 then B^.A := Wb
        else if Wb <= 0 then
        begin
          B^ := P^;
          B^.A := Wt;
        end
        else
        begin
          for I := 0 to 3 do B^.V[I] := (B^.V[I] * Wb + P^.V[I] * Wt) / (Wb + Wt);
          B^.A := Wb + Wt;
          B^.Ex := 0;
        end;
        QzPx(J, B^);
      end;
      Inc(B);
      Inc(P);
    end;
  end;
end;

(* ---- cmyk13 ---- knockout (ImgBlendOpts' model, as ImgLayers draws it)
   and "Blend clipped layers as group" off, on the inks *)

(* the first child of group K *)
function ChildStart(Doc: TImgDocument; K: Integer): Integer;
begin
  Result := K;
  while (Result > 0) and (Doc[Result - 1].Depth > Doc[K].Depth) do Dec(Result);
end;

(* the job for the children Doc[S..K - 1] of a group: where their
   knockouts reach (Own: a copy of Buf to free afterwards, or nil) *)
function ChildJob(const J: TJob; S, K: Integer; Isolated: Boolean; Buf: TCBuf; out Own: TCBuf): TJob;
begin
  Result := J;
  Own := nil;
  if not RangeHasKnockout(J.Doc, S, K - 1) then Exit;
  if Isolated then
  begin
    Result.KoSh := nil;
    Result.KoShObj := -1;
    Result.KoDeepObj := -1;
    Result.KoDp := nil; (* cmyk15 *)
  end
  else
  begin
    Own := Buf.Clone;
    Result.KoSh := Own;
    Result.KoShObj := -1;
  end;
end;

(* the knockout backdrop over the band *)
function KnockInks(const J: TJob; Shallow: Boolean): TCBuf;
var
  Idx: Integer;
  B: TCBuf;
begin
  if Shallow and (J.KoSh <> nil) then
  begin
    Result := J.KoSh.Clone;
    Exit;
  end;
  (* ---- cmyk15 ---- *)
  if not Shallow and (J.KoDp <> nil) then
  begin
    Result := J.KoDp.Clone;
    Exit;
  end;
  (* ---- end cmyk15 ---- *)
  Result := TCBuf.CreateRect(J.CR);
  if Shallow then Idx := J.KoShObj else Idx := J.KoDeepObj;
  if Idx < 0 then Exit;
  B := ObjInks(J, Idx);
  try
    BlendBuf(J, Result, B, bmNormal, 255, nil, NoFill);
  finally
    B.Free;
  end;
end;

(* Buf := Buf mixed with X by Shape's alpha times opacity and mask
   (premultiplied), as ImgBlendOpts.MixShape8 *)
procedure MixShapeInks(const J: TJob; Buf, X, Shape: TCBuf; Opacity: Byte; M: TLayerMask);
var
  R: TIntRect;
  XX, Y, I: Integer;
  B, T, S: PCPx;
  K, Wb, Wt, W: Double;
begin
  R := IntersectIntRect(IntersectIntRect(Buf.Rect, X.Rect), Shape.Rect);
  if RectIsEmpty(R) or (Opacity = 0) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    B := Buf.At(R.Left, Y);
    T := X.At(R.Left, Y);
    S := Shape.At(R.Left, Y);
    for XX := R.Left to R.Right - 1 do
    begin
      if S^.A > 0 then
      begin
        K := S^.A * CovAt(J, Opacity, M, XX, Y);
        if K >= 1 then B^ := T^
        else if K > 0 then
        begin
          Wb := B^.A * (1 - K);
          Wt := T^.A * K;
          W := Wb + Wt;
          if (W > 0) and (Wt > 0) then
          begin
            if Wb > 0 then
            begin
              for I := 0 to 3 do B^.V[I] := (B^.V[I] * Wb + T^.V[I] * Wt) / W;
              B^.Ex := 0;
            end
            else
              B^ := T^;
          end;
          B^.A := W;
          QzPx(J, B^);
        end;
      end;
      Inc(B);
      Inc(T);
      Inc(S);
    end;
  end;
end;

(* K knocks out: its colour Src blended (as opaque, with its fill) onto the
   knockout backdrop, which replaces Buf by Src's alpha, opacity and mask *)
procedure DrawKnockoutInks(const J: TJob; K: Integer; Buf, Src: TCBuf; Mode: TBlendMode);
var
  O: TImgObject;
  X, F: TCBuf;
  Fill: TWsFill;
  Op: Byte;
  I: Integer;
begin
  O := J.Doc[K];
  if Mode = bmPassThrough then Mode := bmNormal;
  X := KnockInks(J, ObjKnockout(O) = KnockShallow);
  F := Src.Clone;
  try
    for I := 0 to High(F.Px) do F.Px[I].A := 1;
    Fill := WsFillFor(J.Doc, O, Mode);
    Op := 255;
    if not Fill.Use then Op := FillTimes(O, Op);
    BlendBuf(J, X, F, Mode, Op, nil, Fill);
    MixShapeInks(J, Buf, X, Src, O.Opacity, J.Masks[K]);
  finally
    X.Free;
    F.Free;
  end;
end;

(* K's own colour or composite Src: its fill and knockout *)
procedure DrawOwnInks(const J: TJob; K: Integer; Buf, Src: TCBuf; Mode: TBlendMode);
begin
  if ObjKnockout(J.Doc[K]) <> KnockNone then DrawKnockoutInks(J, K, Buf, Src, Mode)
  else DrawFilled(J, K, Buf, Src, Mode, J.Doc[K].Opacity, J.Masks[K]);
end;
(* ---- end cmyk13 ---- *)

{ ---------- adjustments ---------- }

function PosterizeV(V: Double; N: Integer; Q8: Boolean): Double;
var
  B: Integer;
begin
  (* Photoshop: N equal bands of the 256 levels at 8 bits, of its 32769
     levels (0..32768) at 16 (posterize_16bits_cmyk exact) *)
  if Q8 then B := Min(N - 1, (Round(Clamp01(V) * 255) * N) div 256)
  else B := Min(N - 1, (Round(Clamp01(V) * 32768) * N) div 32768);
  Result := B / (N - 1);
end;

function BCV(const A: TAdjPrep; V: Double; Q8: Boolean): Double;
begin
  if Q8 then Result := A.Lut[Round(Clamp01(V) * 255)] / 255
  else Result := PsBCF(A.Bright, A.Contr, A.Modern, Clamp01(V) * 255) / 255;
end;

(* Selective Color on the inks: the ranges as in RGB (ImgAdjustMore), from
   the colour the inks make in the simple model (stored C, M, Y times K),
   the changes on the four real inks *)
procedure SelColorV(const A: TAdjPrep; var V: TWsVec);
var
  R, G, B, Mx, Mn, Md, W, T: Double;
  W9: array[0..8] of Double;
  Ink, D: array[0..3] of Double;
  I, Jx: Integer;
begin
  R := V[0] * V[3];
  G := V[1] * V[3];
  B := V[2] * V[3];
  Mx := Max(R, Max(G, B));
  Mn := Min(R, Min(G, B));
  Md := R + G + B - Mx - Mn;
  for I := 0 to 8 do W9[I] := 0;
  if Mx > Mn then
  begin
    if R = Mx then W9[0] := Mx - Md
    else if G = Mx then W9[2] := Mx - Md
    else W9[4] := Mx - Md;
    if B = Mn then W9[1] := Md - Mn
    else if R = Mn then W9[3] := Md - Mn
    else W9[5] := Md - Mn;
  end;
  if Mn > 0.5 then W9[6] := (Mn - 0.5) * 2;
  if Mx < 0.5 then W9[8] := (0.5 - Mx) * 2;
  W9[7] := Max(0, 1 - (Abs(Mx - 0.5) + Abs(Mn - 0.5)));
  for Jx := 0 to 3 do
  begin
    Ink[Jx] := 1 - V[Jx];
    D[Jx] := 0;
  end;
  for I := 0 to 8 do
  begin
    W := W9[I];
    if W <= 0 then Continue;
    for Jx := 0 to 3 do
      if A.Sel[I][Jx] <> 0 then
      begin
        if A.SelAbs then T := W * A.Sel[I][Jx] / 100
        else T := W * Ink[Jx] * A.Sel[I][Jx] / 100;
        D[Jx] := D[Jx] + T;
      end;
  end;
  for Jx := 0 to 3 do V[Jx] := 1 - Clamp01(Ink[Jx] + D[Jx]);
end;

procedure ApplyKernel(const J: TJob; const A: TAdjPrep; var V: TWsVec);
var
  I: Integer;
  L, C, M, Y, K, R, G, B: Double;
begin
  case A.Way of
    awInvert:
      for I := 0 to 3 do V[I] := 1 - V[I];
    awPosterize:
      for I := 0 to 3 do V[I] := PosterizeV(V[I], A.Levels, J.Q8);
    awThreshold:
      begin
        L := (0.3 * V[0] + 0.59 * V[1] + 0.11 * V[2]) * V[3];
        V[0] := 1;
        V[1] := 1;
        V[2] := 1;
        if Round(L * 255) >= A.Thr then V[3] := 1 else V[3] := 0;
      end;
    awBC:
      for I := 0 to 3 do V[I] := BCV(A, V[I], J.Q8);
    awSelColor:
      SelColorV(A, V);
    awKernel:
      begin
        C := V[0];
        M := V[1];
        Y := V[2];
        K := V[3];
        (* Curves, Levels, Channel Mixer: the inks alone *)
        R := 0;
        G := 0;
        B := 0;
        WsAdjustKernelRun(A.Kernel, C, M, Y, K, R, G, B);
        V[0] := C;
        V[1] := M;
        V[2] := Y;
        V[3] := K;
      end;
  end;
end;

(* the RGB colour of a pixel of inks (8 bits) *)
procedure PxRgb8(const J: TJob; const Q: TCPx; out R8, G8, B8: Byte);
var
  V: TWsVec;
begin
  if Q.Ex <> 0 then
  begin
    R8 := (Q.R + 128) div 257;
    G8 := (Q.G + 128) div 257;
    B8 := (Q.B + 128) div 257;
  end
  else
  begin
    ToVec(Q, V);
    J.Ws.FromSpace8(V, R8, G8, B8);
  end;
end;

procedure ApplyAdjustmentRgb(const J: TJob; O: TImgObject; Buf: TCBuf);
var
  Ras, Old: TRaster;
  I: Integer;
  P, Q0: PPixel;
  Q: PCPx;
  V: TWsVec;
  R8, G8, B8: Byte;
begin
  Ras := TRaster.Create(Buf.W, Buf.H);
  Old := nil;
  try
    if Length(Buf.Px) = 0 then Exit;
    for I := 0 to High(Buf.Px) do
    begin
      Q := @Buf.Px[I];
      P := @Ras.Data[I];
      if Q^.A > 0 then
      begin
        PxRgb8(J, Q^, R8, G8, B8);
        P^ := MakePixel(R8, G8, B8, Max(1, Round(Q^.A * 255)));
      end
      else
        P^ := clTransparentPx;
    end;
    Old := Ras.Clone;
    O.ApplyAdjustment(Ras, Buf.L, Buf.T, Ras.BoundsRect);
    for I := 0 to High(Buf.Px) do
    begin
      Q := @Buf.Px[I];
      if Q^.A <= 0 then Continue;
      P := @Ras.Data[I];
      Q0 := @Old.Data[I];
      if (P^.R <> Q0^.R) or (P^.G <> Q0^.G) or (P^.B <> Q0^.B) then
      begin
        J.Ws.ToSpace8(P^.R, P^.G, P^.B, V);
        Q^.V[0] := V[0];
        Q^.V[1] := V[1];
        Q^.V[2] := V[2];
        Q^.V[3] := V[3];
        QzPx(J, Q^);
        (* the RGB compositor's colour there *)
        Q^.Ex := 1;
        Q^.R := P^.R * 257;
        Q^.G := P^.G * 257;
        Q^.B := P^.B * 257;
      end;
    end;
  finally
    Ras.Free;
    Old.Free;
  end;
end;

(* ---- cmyk15 ---- (moved up: ApplyAdjust paints clipped layers) *)
procedure DrawUnit(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf); forward; (* compose2 *)
function ClipFloorJob(const J: TJob; const ClipS, ClipK: TIntArr; NClips: Integer; Seed: TCBuf;
  out Floor: TCBuf): TJob; forward;

(* ---- cmyk15 ---- an adjustment's colours at full strength (no mask,
   opacity or mode), for layers clipped to it, Dissolve and the
   adjustments that go through RGB at 16 bits *)
type
  PRasterRef = ^TRaster;

procedure CaptureAdjusted(T: TRaster; Ctx: Pointer);
begin
  PRasterRef(Ctx)^ := T.Clone;
end;

function AdjustedInks(const J: TJob; K: Integer; Buf: TCBuf): TCBuf;
var
  O: TImgObject;
  I: Integer;
  Q: PCPx;
  V: TWsVec;
  Ras, Old, Cap: TRaster;
  R16, Old16: TRaster16;
  P, P0: PPixel;
  H, H0: PPixel16;
  R8, G8, B8: Byte;
  RR, GG, BB: Double;
begin
  O := J.Doc[K];
  Result := Buf.Clone;
  if Length(Result.Px) = 0 then Exit;
  if J.Adj[K].Way <> awRgb then
  begin
    for I := 0 to High(Result.Px) do
    begin
      Q := @Result.Px[I];
      if Q^.A <= 0 then Continue;
      ToVec(Q^, V);
      ApplyKernel(J, J.Adj[K], V);
      Q^.V[0] := V[0];
      Q^.V[1] := V[1];
      Q^.V[2] := V[2];
      Q^.V[3] := V[3];
      Q^.Ex := 0;
      QzPx(J, Q^);
    end;
    Exit;
  end;
  if J.Q8 then
  begin
    (* the 8-bit adjustment's own kernel, through RGB (the colours that
       change take their inks from the new RGB colour) *)
    Ras := TRaster.Create(Buf.W, Buf.H);
    Old := nil;
    Cap := nil;
    try
      for I := 0 to High(Buf.Px) do
      begin
        Q := @Buf.Px[I];
        if Q^.A > 0 then
        begin
          PxRgb8(J, Q^, R8, G8, B8);
          Ras.Data[I] := MakePixel(R8, G8, B8, Max(1, Round(Q^.A * 255)));
        end
        else
          Ras.Data[I] := clTransparentPx;
      end;
      Old := Ras.Clone;
      TAdjustmentObject(O).ApplyAdjustmentClipped(Ras, Buf.L, Buf.T, CaptureAdjusted, @Cap);
      if Cap = nil then Exit;
      for I := 0 to High(Result.Px) do
      begin
        Q := @Result.Px[I];
        if Q^.A <= 0 then Continue;
        P := @Cap.Data[I];
        P0 := @Old.Data[I];
        if (P^.R = P0^.R) and (P^.G = P0^.G) and (P^.B = P0^.B) then Continue;
        J.Ws.ToSpace8(P^.R, P^.G, P^.B, V);
        Q^.V[0] := V[0];
        Q^.V[1] := V[1];
        Q^.V[2] := V[2];
        Q^.V[3] := V[3];
        QzPx(J, Q^);
        Q^.Ex := 1;
        Q^.R := P^.R * 257;
        Q^.G := P^.G * 257;
        Q^.B := P^.B * 257;
      end;
    finally
      Ras.Free;
      Old.Free;
      Cap.Free;
    end;
    Exit;
  end;
  (* 16 bits: the 16-bit compositor's kernel *)
  if not Assigned(CmykAdjKernel16) then Exit;
  R16 := TRaster16.Create(Buf.W, Buf.H);
  Old16 := nil;
  try
    for I := 0 to High(Buf.Px) do
    begin
      Q := @Buf.Px[I];
      H := @R16.Data[I];
      if Q^.A > 0 then
      begin
        if Q^.Ex <> 0 then
        begin
          H^.R := Q^.R;
          H^.G := Q^.G;
          H^.B := Q^.B;
        end
        else
        begin
          ToVec(Q^, V);
          J.Ws.FromSpace(V, RR, GG, BB);
          H^.R := Round(Clamp01(RR) * 65535);
          H^.G := Round(Clamp01(GG) * 65535);
          H^.B := Round(Clamp01(BB) * 65535);
        end;
        H^.A := Max(1, Round(Q^.A * 65535));
      end
      else
      begin
        H^.R := 0; H^.G := 0; H^.B := 0; H^.A := 0;
      end;
    end;
    Old16 := R16.Clone;
    CmykAdjKernel16(O, R16);
    for I := 0 to High(Result.Px) do
    begin
      Q := @Result.Px[I];
      if Q^.A <= 0 then Continue;
      H := @R16.Data[I];
      H0 := @Old16.Data[I];
      if (H^.R = H0^.R) and (H^.G = H0^.G) and (H^.B = H0^.B) then Continue;
      J.Ws.ToSpace(H^.R / 65535, H^.G / 65535, H^.B / 65535, V);
      Q^.V[0] := V[0];
      Q^.V[1] := V[1];
      Q^.V[2] := V[2];
      Q^.V[3] := V[3];
      QzPx(J, Q^);
      Q^.Ex := 1;
      Q^.R := H^.R;
      Q^.G := H^.G;
      Q^.B := H^.B;
    end;
  finally
    R16.Free;
    Old16.Free;
  end;
end;

(* Buf mixed with the adjusted colours T (same rectangle) by the
   adjustment's mode, opacity and mask; Dissolve: whole pixels where the
   position's threshold is below the coverage (ImgAdjust.BlendBack) *)
(* a pixel's RGB colour at 16 bits a channel: its exact copy, or its
   inks' *)
procedure PxRgb16(const J: TJob; const Q: TCPx; out C: TPixel16);
var
  V: TWsVec;
  R8, G8, B8: Byte;
  RR, GG, BB: Double;
begin
  C.A := 65535;
  if Q.Ex <> 0 then
  begin
    C.R := Q.R;
    C.G := Q.G;
    C.B := Q.B;
  end
  else if J.Q8 then
  begin
    PxRgb8(J, Q, R8, G8, B8);
    C.R := R8 * 257;
    C.G := G8 * 257;
    C.B := B8 * 257;
  end
  else
  begin
    ToVec(Q, V);
    J.Ws.FromSpace(V, RR, GG, BB);
    C.R := Round(Clamp01(RR) * 65535);
    C.G := Round(Clamp01(GG) * 65535);
    C.B := Round(Clamp01(BB) * 65535);
  end;
end;

(* an adjustment that works through RGB mixes in RGB too, by its mode
   (ImgLayersHi.BlendBack, ImgAdjust); the inks come from the result *)
procedure MixRgbPx(const J: TJob; var P: TCPx; const Q: TCPx; Mode: TBlendMode; Normal: Boolean; Cov: Double);
var
  D, S: TPixel16;
  V: TWsVec;
  R, G, B: Integer;
begin
  PxRgb16(J, P, D);
  PxRgb16(J, Q, S);
  if not Normal then
  begin
    BlendPixel16(D, S, Mode, 65535);
    D.A := 65535;
    S.R := D.R;
    S.G := D.G;
    S.B := D.B;
    PxRgb16(J, P, D);
  end;
  R := Round(D.R + (S.R - D.R) * Cov);
  G := Round(D.G + (S.G - D.G) * Cov);
  B := Round(D.B + (S.B - D.B) * Cov);
  if J.Q8 then
  begin
    R := ((R + 128) div 257) * 257;
    G := ((G + 128) div 257) * 257;
    B := ((B + 128) div 257) * 257;
    J.Ws.ToSpace8(R div 257, G div 257, B div 257, V);
  end
  else
    J.Ws.ToSpace(R / 65535, G / 65535, B / 65535, V);
  P.V[0] := V[0];
  P.V[1] := V[1];
  P.V[2] := V[2];
  P.V[3] := V[3];
  P.A := P.A + (Q.A - P.A) * Cov;
  QzPx(J, P);
  P.Ex := 1;
  P.R := R;
  P.G := G;
  P.B := B;
end;

procedure MixAdjusted(const J: TJob; K: Integer; Buf, T: TCBuf);
var
  A: TAdjustmentObject;
  X, Y, I: Integer;
  P, Q: PCPx;
  V, Ad, Bl: TWsVec;
  Cov: Double;
  Mode: TBlendMode;
  Normal, Keep, Rgb: Boolean;
begin
  Rgb := J.Adj[K].Way = awRgb;
  A := TAdjustmentObject(J.Doc[K]);
  Mode := A.BlendMode;
  Normal := (Mode = bmNormal) or (Mode = bmPassThrough) or (Mode = bmDissolve);
  for Y := Buf.T to Buf.T + Buf.H - 1 do
  begin
    P := Buf.At(Buf.L, Y);
    Q := T.At(Buf.L, Y);
    for X := Buf.L to Buf.L + Buf.W - 1 do
    begin
      if P^.A > 0 then
      begin
        if J.Q8 then Cov := ((A.EffMaskAt(X, Y) * A.Opacity + 127) div 255) / 255
        else Cov := A.EffMaskAt(X, Y) / 255 * (A.Opacity / 255);
        if Cov > 0 then
        begin
          if Mode = bmDissolve then
          begin
            if J.Q8 then Keep := DissolveKeep(X, Y, Round(Cov * 255))
            else Keep := DissolveKeep16(X, Y, Round(Cov * 65535));
            if Keep then P^ := Q^;
          end
          else if Normal and (Cov >= 1) then P^ := Q^
          else if Rgb then MixRgbPx(J, P^, Q^, Mode, Normal, Cov)
          else
          begin
            ToVec(P^, V);
            ToVec(Q^, Ad);
            if Normal then Bl := Ad
            else J.Ws.BlendVec(V, Ad, Mode, Bl);
            for I := 0 to 3 do P^.V[I] := V[I] + (Bl[I] - V[I]) * Cov;
            P^.A := P^.A + (Q^.A - P^.A) * Cov;
            P^.Ex := 0;
            QzPx(J, P^);
          end;
        end;
      end;
      Inc(P);
      Inc(Q);
    end;
  end;
end;

(* the adjustment with layers clipped to it: they paint onto its adjusted
   colours taken as opaque (their knockouts reveal those), the backdrop's
   alpha comes back, and the whole mixes in by the adjustment's mode,
   opacity and mask (as ImgAdjust.ApplyAdjustmentClipped, ImgLayersHi) *)
procedure ApplyAdjustFull(const J: TJob; K: Integer; Buf: TCBuf; const ClipS, ClipK: TIntArr;
  NClips: Integer);
var
  T, Floor: TCBuf;
  TA: array of Single;
  I: Integer;
  JC: TJob;
  NoClips: TIntArr;
begin
  T := AdjustedInks(J, K, Buf);
  Floor := nil;
  NoClips := nil;
  try
    if NClips > 0 then
    begin
      SetLength(TA, Length(T.Px));
      for I := 0 to High(T.Px) do
      begin
        TA[I] := Buf.Px[I].A;
        T.Px[I].A := 1;
      end;
      JC := ClipFloorJob(J, ClipS, ClipK, NClips, T, Floor);
      for I := 0 to NClips - 1 do DrawUnit(JC, ClipS[I], ClipK[I], NoClips, NoClips, 0, T);
      for I := 0 to High(T.Px) do T.Px[I].A := Qz(J, TA[I] * T.Px[I].A);
    end;
    MixAdjusted(J, K, Buf, T);
  finally
    T.Free;
    Floor.Free;
  end;
end;
(* ---- end cmyk15 ---- *)

procedure ApplyAdjust(const J: TJob; K: Integer; Buf: TCBuf; const ClipS, ClipK: TIntArr;
  NClips: Integer); (* cmyk15: the clipped layers *)
var
  O: TImgObject;
  A: TAdjustmentObject;
  X, Y, I: Integer;
  P: PCPx;
  V, Ad, Bl: TWsVec;
  Cov: Double;
  Mode: TBlendMode;
begin
  O := J.Doc[K];
  if not (O is TAdjustmentObject) or (O.Opacity = 0) then Exit;
  A := TAdjustmentObject(O);
  (* ---- cmyk15 ---- *)
  if (J.Adj[K].Way <> awNone) and ((NClips > 0) or (A.BlendMode = bmDissolve) or
    ((J.Adj[K].Way = awRgb) and not J.Q8)) then
  begin
    ApplyAdjustFull(J, K, Buf, ClipS, ClipK, NClips);
    Exit;
  end;
  (* ---- end cmyk15 ---- *)
  if J.Adj[K].Way = awRgb then
  begin
    ApplyAdjustmentRgb(J, O, Buf);
    Exit;
  end;
  if J.Adj[K].Way = awNone then Exit;
  Mode := A.BlendMode;
  for Y := Buf.T to Buf.T + Buf.H - 1 do
  begin
    P := Buf.At(Buf.L, Y);
    for X := Buf.L to Buf.L + Buf.W - 1 do
    begin
      if P^.A > 0 then
      begin
        if J.Q8 then Cov := ((A.EffMaskAt(X, Y) * A.Opacity + 127) div 255) / 255 (* shapemask: EffMaskAt *)
        else Cov := A.EffMaskAt(X, Y) / 255 * (A.Opacity / 255);
        if Cov > 0 then
        begin
          ToVec(P^, V);
          Ad := V;
          ApplyKernel(J, J.Adj[K], Ad);
          if (Mode = bmNormal) or (Mode = bmPassThrough) then Bl := Ad
          else J.Ws.BlendVec(V, Ad, Mode, Bl);
          for I := 0 to 3 do P^.V[I] := V[I] + (Bl[I] - V[I]) * Cov;
          P^.Ex := 0;
          QzPx(J, P^);
        end;
      end;
      Inc(P);
    end;
  end;
end;

{ ---------- structure ---------- }

procedure RenderLevel(const J: TJob; First, Last, Depth: Integer; Buf: TCBuf); forward;

(* ---- compose2 ---- an artboard's background, painted into the group's
   buffer inside its rectangle before its layers (as ImgArtboard's
   ArtboardPaintBg8 / 16 in RGB): white is no ink, other colours their
   inks rebuilt from RGB, carried as that exact RGB colour *)
procedure ArtboardPaintInks(const J: TJob; O: TImgObject; Buf: TCBuf);
var
  P: TPixel;
  R: TIntRect;
  X, Y, I: Integer;
  V: TWsVec;
  Q: TCPx;
begin
  if (ObjArtboard(O) = nil) or not ObjArtboard(O).Background(P) then Exit;
  R := IntersectIntRect(ArtRect(O), Buf.Rect);
  if RectIsEmpty(R) then Exit;
  if (P.R = 255) and (P.G = 255) and (P.B = 255) then
    for I := 0 to 3 do V[I] := 1
  else
    J.Ws.ToSpace8(P.R, P.G, P.B, V);
  for I := 0 to 3 do Q.V[I] := V[I];
  Q.A := 1;
  QzPx(J, Q);
  Q.Ex := 1;
  Q.R := P.R * 257;
  Q.G := P.G * 257;
  Q.B := P.B * 257;
  for Y := R.Top to R.Bottom - 1 do
    for X := R.Left to R.Right - 1 do
      Buf.At(X, Y)^ := Q;
end;
(* ---- end compose2 ---- *)

(* ---- cmyk12 ---- layer effects on the inks (ImgCmykFx): ImgLayerFx run
   on two stand-ins, R G B = the stored C M Y (pass 0) or K (pass 1) *)

function ProxyByte(const P: TCPx; Ch, I: Integer): Byte; inline;
begin
  if Ch = 0 then Result := Round(Clamp01(P.V[I]) * 255) else Result := Round(Clamp01(P.V[3]) * 255);
end;

function ProxyWord(const P: TCPx; Ch, I: Integer): Word; inline;
begin
  if Ch = 0 then Result := Round(Clamp01(P.V[I]) * 65535) else Result := Round(Clamp01(P.V[3]) * 65535);
end;

function InkProxy8(Buf: TCBuf; Ch: Integer): TRaster;
var
  I: Integer;
  P: PCPx;
  D: PPixel;
begin
  Result := TRaster.Create(Buf.W, Buf.H);
  if Buf.W * Buf.H = 0 then Exit;
  D := Result.PixelPtr(0, 0);
  for I := 0 to Buf.W * Buf.H - 1 do
  begin
    P := @Buf.Px[I];
    if P^.A <= 0 then D^ := clTransparentPx
    else D^ := MakePixel(ProxyByte(P^, Ch, 0), ProxyByte(P^, Ch, 1), ProxyByte(P^, Ch, 2),
      Round(Clamp01(P^.A) * 255));
    Inc(D);
  end;
end;

function InkProxy16(Buf: TCBuf; Ch: Integer): TRaster16;
var
  I: Integer;
  P: PCPx;
  D: PPixel16;
begin
  Result := TRaster16.Create(Buf.W, Buf.H);
  if Buf.W * Buf.H = 0 then Exit;
  D := Result.PixelPtr(0, 0);
  for I := 0 to Buf.W * Buf.H - 1 do
  begin
    P := @Buf.Px[I];
    if P^.A <= 0 then
    begin
      D^.R := 0; D^.G := 0; D^.B := 0; D^.A := 0;
    end
    else
    begin
      D^.R := ProxyWord(P^, Ch, 0);
      D^.G := ProxyWord(P^, Ch, 1);
      D^.B := ProxyWord(P^, Ch, 2);
      D^.A := Round(Clamp01(P^.A) * 65535);
    end;
    Inc(D);
  end;
end;

function SamePx8(const A, B: TPixel): Boolean; inline;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B) and (A.A = B.A);
end;

function SamePx16(const A, B: TPixel16): Boolean; inline;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B) and (A.A = B.A);
end;

(* the pixels the passes changed, back into Buf's inks *)
procedure InkMerge8(const J: TJob; Buf: TCBuf; A0, B0, A, B: TRaster);
var
  I: Integer;
  P: PCPx;
  PA, PA0, PB, PB0: PPixel;
begin
  if Buf.W * Buf.H = 0 then Exit;
  PA := A.PixelPtr(0, 0);
  PA0 := A0.PixelPtr(0, 0);
  PB := B.PixelPtr(0, 0);
  PB0 := B0.PixelPtr(0, 0);
  for I := 0 to Buf.W * Buf.H - 1 do
  begin
    if not SamePx8(PA^, PA0^) or not SamePx8(PB^, PB0^) then
    begin
      P := @Buf.Px[I];
      P^.V[0] := PA^.R / 255;
      P^.V[1] := PA^.G / 255;
      P^.V[2] := PA^.B / 255;
      P^.V[3] := PB^.R / 255;
      P^.A := PA^.A / 255;
      P^.Ex := 0;
      QzPx(J, P^);
    end;
    Inc(PA); Inc(PA0); Inc(PB); Inc(PB0);
  end;
end;

procedure InkMerge16(const J: TJob; Buf: TCBuf; A0, B0, A, B: TRaster16);
var
  I: Integer;
  P: PCPx;
  PA, PA0, PB, PB0: PPixel16;
begin
  if Buf.W * Buf.H = 0 then Exit;
  PA := A.PixelPtr(0, 0);
  PA0 := A0.PixelPtr(0, 0);
  PB := B.PixelPtr(0, 0);
  PB0 := B0.PixelPtr(0, 0);
  for I := 0 to Buf.W * Buf.H - 1 do
  begin
    if not SamePx16(PA^, PA0^) or not SamePx16(PB^, PB0^) then
    begin
      P := @Buf.Px[I];
      P^.V[0] := PA^.R / 65535;
      P^.V[1] := PA^.G / 65535;
      P^.V[2] := PA^.B / 65535;
      P^.V[3] := PB^.R / 65535;
      P^.A := PA^.A / 65535;
      P^.Ex := 0;
      QzPx(J, P^);
    end;
    Inc(PA); Inc(PA0); Inc(PB); Inc(PB0);
  end;
end;

(* the styled pixels of the two passes as inks, inside the band *)
function StyledInks(const J: TJob; SA, SB: TObject; L, T: Integer): TCBuf;
var
  R: TIntRect;
  X, Y, W, H: Integer;
  D: PCPx;
  A8, B8: PPixel;
  A16, B16: PPixel16;
begin
  if SA is TRaster16 then
  begin
    W := TRaster16(SA).Width;
    H := TRaster16(SA).Height;
  end
  else
  begin
    W := TRaster(SA).Width;
    H := TRaster(SA).Height;
  end;
  R := IntersectIntRect(J.CR, IntRect(L, T, L + W, T + H));
  Result := TCBuf.CreateRect(R);
  if RectIsEmpty(R) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    D := Result.At(R.Left, Y);
    if SA is TRaster16 then
    begin
      A16 := TRaster16(SA).PixelPtr(R.Left - L, Y - T);
      B16 := TRaster16(SB).PixelPtr(R.Left - L, Y - T);
      for X := R.Left to R.Right - 1 do
      begin
        D^.A := A16^.A / 65535;
        D^.V[0] := A16^.R / 65535;
        D^.V[1] := A16^.G / 65535;
        D^.V[2] := A16^.B / 65535;
        D^.V[3] := B16^.R / 65535;
        D^.Ex := 0;
        Inc(D); Inc(A16); Inc(B16);
      end;
    end
    else
    begin
      A8 := TRaster(SA).PixelPtr(R.Left - L, Y - T);
      B8 := TRaster(SB).PixelPtr(R.Left - L, Y - T);
      for X := R.Left to R.Right - 1 do
      begin
        D^.A := A8^.A / 255;
        D^.V[0] := A8^.R / 255;
        D^.V[1] := A8^.G / 255;
        D^.V[2] := A8^.B / 255;
        D^.V[3] := B8^.R / 255;
        D^.Ex := 0;
        Inc(D); Inc(A8); Inc(B8);
      end;
    end;
  end;
end;

(* ---- cmyk13 ---- an object with effects that knocks out: once its
   exterior effects are on Buf, the knockout backdrop replaces Buf by the
   object's own alpha, opacity and mask; its styled pixels (fill and
   interior effects) then blend over that as usual. TwelveMonkeys fruit-
   cmyk-MeSa: a shape at fill 0 with "Blend interior effects as group",
   a deep knockout and an outside stroke shows the Background inside the
   letters, its stroke around them, and its Pattern Overlay nowhere (max
   39, mean 0.53, 2.2 % of the pixels > 8: the stroke's inner edge, where
   Photoshop's outside stroke covers more of the shape's edge pixels; the
   shape taken with the styled pixels' alpha changes nothing). Styled:
   the styled pixels (unused) *)
procedure FxKnockout(const J: TJob; K: Integer; Buf, Styled: TCBuf);
var
  O: TImgObject;
  X, Sh, Own: TCBuf; (* cmyk14: Own *)
  S: Integer; (* cmyk14 *)
begin
  O := J.Doc[K];
  if ObjKnockout(O) = KnockNone then Exit;
  X := KnockInks(J, ObjKnockout(O) = KnockShallow);
  (* ---- cmyk14 ---- a group: its isolated composite over the band (as
     a knockout group without effects, DrawKnockoutInks) knocks out *)
  if O.IsGroup then
  begin
    S := ChildStart(J.Doc, K);
    Sh := TCBuf.CreateRect(J.CR);
    Own := nil;
    try
      ArtboardPaintInks(J, O, Sh);
      RenderLevel(ChildJob(J, S, K, True, Sh, Own), S, K - 1, O.Depth + 1, Sh);
    finally
      Own.Free;
    end;
  end
  else
  (* ---- end cmyk14 ---- *)
  Sh := ObjInks(J, K);
  try
    MixShapeInks(J, Buf, X, Sh, O.Opacity, J.Masks[K]);
  finally
    X.Free;
    Sh.Free;
  end;
end;
(* ---- end cmyk13 ---- *)

(* an object with effects: what goes below it onto the backdrop, its
   styled pixels with its mode, opacity and mask, then (a mode other than
   Normal) its interior effects over that on their own *)
procedure DrawWithFx(const J: TJob; K: Integer; Buf: TCBuf);
var
  O: TImgObject;
  A0, B0, A, B: TRaster;
  A016, B016, A16, B16: TRaster16;
  PA, PB: TLayerFxPass;
  T: TCBuf;
  Hi: Boolean;
  Mode: TBlendMode; (* cmyk13 *)
  Mix: Boolean; (* cmyk14 *)
  Band: TFxSingleArray; (* cmyk14 *)
  BandW, BandL, BandT, I: Integer; (* cmyk14 *)
  Sh: TCBuf; (* cmyk14 *)
begin
  O := J.Doc[K];
  (* ---- cmyk13 ---- a group's or a clipping group's: Pass Through as
     Normal (ImgLayers) *)
  Mode := O.BlendMode;
  if Mode = bmPassThrough then Mode := bmNormal;
  (* ---- end cmyk13 ---- *)
  Hi := not J.Q8;
  A0 := nil; B0 := nil; A := nil; B := nil;
  A016 := nil; B016 := nil; A16 := nil; B16 := nil;
  PA := nil; PB := nil;
  (* ---- cmyk14 ---- a layer that knocks out: the outer effects that
     share its edge give way to its shape, which takes the backdrop back
     whatever its fill (TwelveMonkeys fruit-cmyk-MeSa: the stroke's inner
     edge) *)
  Band := nil;
  BandW := 0; BandL := 0; BandT := 0;
  if (ObjKnockout(O) <> KnockNone) and not O.IsGroup then
  begin
    Sh := ObjInks(J, K);
    try
      BandW := Sh.W;
      BandL := Sh.L;
      BandT := Sh.T;
      SetLength(Band, Sh.W * Sh.H);
      for I := 0 to High(Band) do Band[I] := Sh.Px[I].A;
    finally
      Sh.Free;
    end;
  end;
  (* ---- end cmyk14 ---- *)
  try
    if Hi then
    begin
      A016 := InkProxy16(Buf, 0);
      B016 := InkProxy16(Buf, 1);
      A16 := TRaster16(A016.CloneHi);
      B16 := TRaster16(B016.CloneHi);
      (* ---- cmyk14 ---- *)
      Mix := CmykMixNeeded(TLayerFxPass(J.FxA[K])) or (Length(Band) > 0);
      if Mix then
        CmykMixApply16(TLayerFxPass(J.FxA[K]), TLayerFxPass(J.FxB[K]), A16, B16, Buf.Rect, J.Ws, PA, PB,
          Band, BandW, BandL, BandT)
      else
      begin
        PA := LayerFxApply16(TLayerFxPass(J.FxA[K]), A16, Buf.Rect);
        PB := LayerFxApply16(TLayerFxPass(J.FxB[K]), B16, Buf.Rect);
      end;
      (* ---- end cmyk14 ---- *)
      InkMerge16(J, Buf, A016, B016, A16, B16);
      if (PA.Styled16 = nil) or (PB.Styled16 = nil) then FxKnockout(J, K, Buf, nil); (* cmyk13 *)
      if (PA.Styled16 <> nil) and (PB.Styled16 <> nil) then
      begin
        T := StyledInks(J, PA.Styled16, PB.Styled16, PA.OutL, PA.OutT);
        try
          FxKnockout(J, K, Buf, T); (* cmyk13 *)
          BlendBuf(J, Buf, T, Mode, O.Opacity, J.Masks[K], NoFill); (* cmyk13: Mode *)
        finally
          T.Free;
        end;
      end;
      if PA.Separate then
      begin
        FreeAndNil(A016); FreeAndNil(B016); FreeAndNil(A16); FreeAndNil(B16);
        A016 := InkProxy16(Buf, 0);
        B016 := InkProxy16(Buf, 1);
        A16 := TRaster16(A016.CloneHi);
        B16 := TRaster16(B016.CloneHi);
        if Mix then CmykMixEnd16(PA, PB, A16, B16, Buf.Rect, J.Ws) (* cmyk14 *)
        else
        begin
          LayerFxEnd16(PA, A16, Buf.Rect);
          LayerFxEnd16(PB, B16, Buf.Rect);
        end;
        InkMerge16(J, Buf, A016, B016, A16, B16);
      end;
    end
    else
    begin
      A0 := InkProxy8(Buf, 0);
      B0 := InkProxy8(Buf, 1);
      A := TRaster.Create(1, 1);
      A.Assign(A0);
      B := TRaster.Create(1, 1);
      B.Assign(B0);
      (* ---- cmyk14 ---- *)
      Mix := CmykMixNeeded(TLayerFxPass(J.FxA[K])) or (Length(Band) > 0);
      if Mix then
        CmykMixApply8(TLayerFxPass(J.FxA[K]), TLayerFxPass(J.FxB[K]), A, B, Buf.Rect, J.Ws, PA, PB,
          Band, BandW, BandL, BandT)
      else
      begin
        PA := LayerFxApply8(TLayerFxPass(J.FxA[K]), A, Buf.Rect);
        PB := LayerFxApply8(TLayerFxPass(J.FxB[K]), B, Buf.Rect);
      end;
      (* ---- end cmyk14 ---- *)
      InkMerge8(J, Buf, A0, B0, A, B);
      if (PA.Styled = nil) or (PB.Styled = nil) then FxKnockout(J, K, Buf, nil); (* cmyk13 *)
      if (PA.Styled <> nil) and (PB.Styled <> nil) then
      begin
        T := StyledInks(J, PA.Styled, PB.Styled, PA.OutL, PA.OutT);
        try
          FxKnockout(J, K, Buf, T); (* cmyk13 *)
          BlendBuf(J, Buf, T, Mode, O.Opacity, J.Masks[K], NoFill); (* cmyk13: Mode *)
        finally
          T.Free;
        end;
      end;
      if PA.Separate then
      begin
        FreeAndNil(A0); FreeAndNil(B0); FreeAndNil(A); FreeAndNil(B);
        A0 := InkProxy8(Buf, 0);
        B0 := InkProxy8(Buf, 1);
        A := TRaster.Create(1, 1);
        A.Assign(A0);
        B := TRaster.Create(1, 1);
        B.Assign(B0);
        if Mix then CmykMixEnd8(PA, PB, A, B, Buf.Rect, J.Ws) (* cmyk14 *)
        else
        begin
          LayerFxEnd8(PA, A, Buf.Rect);
          LayerFxEnd8(PB, B, Buf.Rect);
        end;
        InkMerge8(J, Buf, A0, B0, A, B);
      end;
    end;
  finally
    PA.Free; PB.Free;
    A0.Free; B0.Free; A.Free; B.Free;
    A016.Free; B016.Free; A16.Free; B16.Free;
  end;
end;

(* ---- cmyk13 ---- *)
function ClipComposite(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf): TCBuf; forward; (* cmyk15: Buf *)

(* the unit of K (its first object S) and the units clipped to it *)
procedure UnitOf(Doc: TImgDocument; K: Integer; out S: Integer; out ClipS, ClipK: TIntArr; out N: Integer);
var
  Last, Jx, K2, D: Integer;
begin
  S := K;
  if Doc[K].IsGroup then S := ChildStart(Doc, K);
  D := Doc[K].Depth;
  Last := K;
  while (Last + 1 < Doc.Count) and (Doc[Last + 1].Depth >= D) do Inc(Last);
  N := 0;
  ClipS := nil;
  ClipK := nil;
  Jx := K + 1;
  while Jx <= Last do
  begin
    K2 := UnitTopFrom(Doc, Jx, Last, D);
    if not Doc[K2].Clipped then Break;
    SetLength(ClipS, N + 1);
    SetLength(ClipK, N + 1);
    ClipS[N] := Jx;
    ClipK[N] := K2;
    Inc(N);
    Jx := K2 + 1;
  end;
  if Doc[K].Clipped then N := 0; (* a clipped layer has no clips of its own *)
end;
(* ---- end cmyk13 ---- *)

(* ---- cmyk14 ---- the area a clipping group with effects (base O,
   objects First..Last) is composited on, as LayerFxGroupArea *)
function ClipArea(Doc: TImgDocument; O: TImgObject; First, Last: Integer; const CR: TIntRect): TIntRect;
var
  I, Reach: Integer;
  P: TImgObject;
  Lim: TIntRect;
begin
  Result := CR;
  if ObjFx(O) = nil then Exit;
  Reach := LayerFxReach(ObjFx(O));
  if Reach <= 0 then Exit;
  Lim := IntRect(CR.Left - Reach, CR.Top - Reach, CR.Right + Reach, CR.Bottom + Reach);
  for I := First to Last do
  begin
    P := Doc[I];
    if P.IsGroup or P.IsAdjustment or not P.Visible then Continue;
    Result := UnionIntRect(Result, IntersectIntRect(P.DocRect, Lim));
  end;
end;
(* ---- end cmyk14 ---- *)

(* ---- cmyk14 ---- the knockout backdrops of object K as the bands see
   them (ChildJob through its groups, outermost first): Deep / Sh the
   objects whose inks they are (-1: transparent); ShBand: shallow knocks
   out to a copy of the band (a Pass Through group), which a composite
   prepared before the bands cannot have *)
procedure KnockCtxOf(Doc: TImgDocument; K, TopDeep: Integer; out Deep, Sh: Integer; out ShBand: Boolean);
var
  Anc: TIntArr;
  N, P, I: Integer;
  A: TImgObject;
begin
  Deep := TopDeep;
  Sh := TopDeep;
  ShBand := False;
  Anc := nil;
  N := 0;
  I := K;
  while True do
  begin
    P := I + 1;
    while (P < Doc.Count) and (Doc[P].Depth >= Doc[I].Depth) do Inc(P);
    if (P >= Doc.Count) or not Doc[P].IsGroup or (Doc[P].Depth >= Doc[I].Depth) then Break;
    SetLength(Anc, N + 1);
    Anc[N] := P;
    Inc(N);
    I := P;
  end;
  for I := N - 1 downto 0 do
  begin
    A := Doc[Anc[I]];
    if (A.BlendMode = bmPassThrough) and (ObjKnockout(A) = KnockNone) and
      not (LayerFxActive(A) and CmykFxSupported(A)) then
    begin
      ShBand := True;
      Sh := -1;
    end
    else
    begin
      Deep := -1;
      Sh := -1;
      ShBand := False;
    end;
  end;
end;
(* ---- end cmyk14 ---- *)

(* before the bands: the two stand-in passes of every object with effects;
   (cmyk13) a group's from its composite, a clipping base's from the
   clipping group's, each after the objects it is made of *)
function UnitLayer(const J: TJob; S, K: Integer): TCBuf; forward; (* cmyk14 *)

procedure FxPrepareAll(var J: TJob);
var
  N, K: Integer;
  Done: array of Boolean;

  procedure PrepareOne(K: Integer);
  var
    O, OA, OB: TImgObject;
    FA, FB: TLayerFx;
    C, Own: TCBuf;
    Lim, Area: TIntRect;
    CA, CB: TRaster;
    CA16, CB16: TRaster16;
    S, NC, I: Integer;
    ClipS, ClipK: TIntArr;
    JJ: TJob;
    Mode: TBlendMode;
    KD, KS: Integer; (* cmyk14 *)
    KB, Over: Boolean; (* cmyk14 *)
  begin
    if Done[K] then Exit;
    Done[K] := True;
    O := J.Doc[K];
    UnitOf(J.Doc, K, S, ClipS, ClipK, NC);
    (* what it is made of first *)
    for I := S to K - 1 do PrepareOne(I);
    if (NC > 0) and LayerFxActive(O) then
      for I := ClipS[0] to ClipK[NC - 1] do PrepareOne(I);
    if O.IsAdjustment or not O.Visible or not LayerFxActive(O) or not CmykFxSupported(O) then Exit;
    FA := CmykFxProxy(ObjFx(O), J.Ws, 0);
    FB := CmykFxProxy(ObjFx(O), J.Ws, 1);
    if (FA = nil) or (FB = nil) then
    begin
      FA.Free;
      FB.Free;
      Exit;
    end;
    OA := O.Clone;
    OB := O.Clone;
    EnsureObjFx(OA).Assign(FA);
    EnsureObjFx(OB).Assign(FB);
    FA.Free;
    FB.Free;
    J.FxObjA[K] := OA;
    J.FxObjB[K] := OB;
    Lim := IntRect(-(1 shl 29), -(1 shl 29), 1 shl 29, 1 shl 29);
    JJ := J;
    Own := nil;
    Mode := O.BlendMode;
    if Mode = bmPassThrough then Mode := bmNormal;
    (* ---- cmyk14 ---- 'clips over': on the base's own pixels (a group's
       composite), with what goes over the clipped layers left out *)
    Over := (NC > 0) and LayerFxClipsOver(O);
    if Over and O.IsGroup then
    begin
      JJ.CR := LayerFxGroupArea(J.Doc, S, K - 1, IntRect(0, 0, J.Doc.Width, J.Doc.Height));
      C := UnitLayer(JJ, S, K);
    end
    else if Over then
    begin
      JJ.CR := O.DocRect;
      C := ObjInks(JJ, K);
    end
    else
    (* ---- end cmyk14 ---- *)
    if O.IsGroup or (NC > 0) then
    begin
      (* the composite over the document, and as far past it as the
         effects reach back in from *)
      (* cmyk14: by the base's own reach (LayerFxGroupArea takes the
         effects of the object after Last) *)
      if NC > 0 then Area := ClipArea(J.Doc, O, S, ClipK[NC - 1], IntRect(0, 0, J.Doc.Width, J.Doc.Height))
      else Area := LayerFxGroupArea(J.Doc, S, K - 1, IntRect(0, 0, J.Doc.Width, J.Doc.Height));
      JJ.CR := Area;
      (* ---- cmyk14 ---- the clipped layers' knockouts: their backdrops
         as the bands would have them (Prepare leaves out the others) *)
      if NC > 0 then
      begin
        KnockCtxOf(J.Doc, K, J.KoDeepObj, KD, KS, KB);
        JJ.KoDeepObj := KD;
        JJ.KoShObj := KS;
        JJ.KoSh := nil;
      end;
      (* ---- end cmyk14 ---- *)
      if NC > 0 then C := ClipComposite(JJ, S, K, ClipS, ClipK, NC, nil) (* cmyk15: nil *)
      else
      begin
        C := TCBuf.CreateRect(Area);
        ArtboardPaintInks(JJ, O, C);
        RenderLevel(ChildJob(JJ, S, K, True, C, Own), S, K - 1, O.Depth + 1, C);
        Own.Free;
      end;
    end
    else
    begin
      JJ.CR := O.DocRect;
      C := ObjInks(JJ, K);
    end;
    CA := nil; CB := nil; CA16 := nil; CB16 := nil;
    try
      if not J.Q8 then
      begin
        CA16 := InkProxy16(C, 0);
        CB16 := InkProxy16(C, 1);
        J.FxA[K] := LayerFxPrepare16(J.Doc, OA, CA16, C.L, C.T, J.Masks[K], Mode, O.Opacity, Lim, Over); (* cmyk14: Over *)
        J.FxB[K] := LayerFxPrepare16(J.Doc, OB, CB16, C.L, C.T, J.Masks[K], Mode, O.Opacity, Lim, Over);
        (* ---- cmyk14 ---- *)
        if CmykMixNeeded(TLayerFxPass(J.FxA[K])) then
          CmykMixStyled16(TLayerFxPass(J.FxA[K]), TLayerFxPass(J.FxB[K]), OA, CA16, CB16, C.L, C.T, Mode, J.Ws);
        (* ---- end cmyk14 ---- *)
      end
      else
      begin
        CA := InkProxy8(C, 0);
        CB := InkProxy8(C, 1);
        J.FxA[K] := LayerFxPrepare8(J.Doc, OA, CA, C.L, C.T, J.Masks[K], Mode, O.Opacity, Lim, Over); (* cmyk14: Over *)
        J.FxB[K] := LayerFxPrepare8(J.Doc, OB, CB, C.L, C.T, J.Masks[K], Mode, O.Opacity, Lim, Over);
        (* ---- cmyk14 ---- *)
        if CmykMixNeeded(TLayerFxPass(J.FxA[K])) then
          CmykMixStyled8(TLayerFxPass(J.FxA[K]), TLayerFxPass(J.FxB[K]), OA, CA, CB, C.L, C.T, Mode, J.Ws);
        (* ---- end cmyk14 ---- *)
      end;
    finally
      C.Free;
      CA.Free; CB.Free; CA16.Free; CB16.Free;
    end;
  end;

begin
  N := J.Doc.Count;
  SetLength(J.FxA, N);
  SetLength(J.FxB, N);
  SetLength(J.FxObjA, N);
  SetLength(J.FxObjB, N);
  SetLength(Done, N);
  for K := 0 to N - 1 do
  begin
    J.FxA[K] := nil;
    J.FxB[K] := nil;
    J.FxObjA[K] := nil;
    J.FxObjB[K] := nil;
    Done[K] := False;
  end;
  for K := 0 to N - 1 do PrepareOne(K);
end;

procedure FxFreeAll(var J: TJob);
var
  K: Integer;
begin
  for K := 0 to High(J.FxA) do
  begin
    TLayerFxPass(J.FxA[K]).Free;
    TLayerFxPass(J.FxB[K]).Free;
    TImgObject(J.FxObjA[K]).Free;
    TImgObject(J.FxObjB[K]).Free;
  end;
  J.FxA := nil;
  J.FxB := nil;
  J.FxObjA := nil;
  J.FxObjB := nil;
end;
(* ---- end cmyk12 ---- *)

(* the base's own colour and alpha, isolated *)
function UnitLayer(const J: TJob; S, K: Integer): TCBuf;
var
  O: TImgObject;
  B, Own: TCBuf;
begin
  O := J.Doc[K];
  if O.IsGroup then
  begin
    Result := TCBuf.CreateRect(J.CR);
    RenderLevel(ChildJob(J, S, K, True, Result, Own), S, K - 1, O.Depth + 1, Result); (* cmyk13 *)
    Own.Free;
  end
  else
  begin
    Result := TCBuf.CreateRect(J.CR);
    B := ObjInks(J, K);
    try
      BlendBuf(J, Result, B, bmNormal, 255, nil, NoFill);
    finally
      B.Free;
    end;
  end;
end;


(* ---- cmyk15 ---- "Blend clipped layers as group" off (the base's
   'clbl'; ImgBlendOpts.ObjClipsSeparate without its other conditions) *)
function ClipsBlendOff(O: TImgObject): Boolean;
begin
  Result := (ObjFx(O) <> nil) and ObjFx(O).ClipsOver and not O.IsAdjustment;
end;

(* the job for the clipped units ClipS..ClipK of a clipping group whose
   clipped layers blend as a group: their knockouts, shallow and deep,
   reveal the clipping base (Floor: its colour taken as opaque, a copy to
   free afterwards), never what is below the group, and do not widen the
   base's transparency. Photoshop's rule as Patchy (MIT) pins it with
   COM captures (docs/blend-modes-groups.md, "Knockout transparency";
   test compositor_knockout_clipped_member_reveals_base); no Photoshop-
   made file with a clipped knockout was found (searched: the CMYK
   reference set, the psd-tools corpus, the psdhunt catalogue) *)
function ClipFloorJob(const J: TJob; const ClipS, ClipK: TIntArr; NClips: Integer; Seed: TCBuf;
  out Floor: TCBuf): TJob;
begin
  Result := J;
  Floor := nil;
  if (NClips = 0) or not RangeHasKnockout(J.Doc, ClipS[0], ClipK[NClips - 1]) then Exit;
  Floor := Seed.Clone;
  Result.KoSh := Floor;
  Result.KoDp := Floor;
  Result.KoShObj := -1;
  Result.KoDeepObj := -1;
end;

type
  TCmyk15Alpha = array of Double;

(* a shape's own stroke over the layers clipped to it (ImgVecFill's
   VecClipStroke hook, which mixes the stroke's RGB colour into the
   clipping group's pixels by the stroke's share of the base's alpha):
   the share and the colour read back from the hook run on a black and a
   white 16-bit stand-in, the colour's inks rebuilt from RGB, mixed into
   Seed's inks by that share. BaseA: the base's alpha, laid out as Seed.
   No Photoshop-made CMYK file with a stroked shape as a clipping base *)
procedure VecStrokeInks(const J: TJob; K: Integer; Seed: TCBuf; const BaseA: TCmyk15Alpha);
var
  Bl, Wh, Bs: TRaster16;
  I, C: Integer;
  PB, PW, PA: PPixel16;
  Q: PCPx;
  Sh: Double;
  Col: array[0..2] of Byte;
  V: TWsVec;
  VS: TVecShape;
begin
  if not Assigned(VecClipStroke16Hook) or (Length(Seed.Px) = 0) then Exit;
  VS := ObjVecShape(J.Doc[K]);
  if (VS = nil) or VS.IsMask or (VS.StrokeCache = nil) then Exit;
  Bl := TRaster16.Create(Seed.W, Seed.H);
  Wh := TRaster16.Create(Seed.W, Seed.H);
  Bs := TRaster16.Create(Seed.W, Seed.H);
  try
    for I := 0 to High(Seed.Px) do
    begin
      PB := @Bl.Data[I];
      PB^.R := 0; PB^.G := 0; PB^.B := 0; PB^.A := 65535;
      PW := @Wh.Data[I];
      PW^.R := 65535; PW^.G := 65535; PW^.B := 65535; PW^.A := 65535;
      PA := @Bs.Data[I];
      PA^.R := 0; PA^.G := 0; PA^.B := 0; PA^.A := Round(Clamp01(BaseA[I]) * 65535);
    end;
    VecClipStroke16Hook(J.Doc[K], Bl, Bs, Seed.L, Seed.T);
    VecClipStroke16Hook(J.Doc[K], Wh, Bs, Seed.L, Seed.T);
    for I := 0 to High(Seed.Px) do
    begin
      PB := @Bl.Data[I];
      PW := @Wh.Data[I];
      if (PB^.R = 0) and (PB^.G = 0) and (PB^.B = 0) and (PW^.R = 65535) and (PW^.G = 65535) and
        (PW^.B = 65535) then Continue;
      (* black: round(s K), white: round(65535 + (s - 65535) K) *)
      Sh := 1 - ((PW^.R - PB^.R) + (PW^.G - PB^.G) + (PW^.B - PB^.B)) / (3 * 65535);
      if Sh <= 1e-6 then Continue;
      if Sh > 1 then Sh := 1;
      Col[0] := EnsureRange(Round(PB^.R / (257 * Sh)), 0, 255);
      Col[1] := EnsureRange(Round(PB^.G / (257 * Sh)), 0, 255);
      Col[2] := EnsureRange(Round(PB^.B / (257 * Sh)), 0, 255);
      J.Ws.ToSpace8(Col[0], Col[1], Col[2], V);
      Q := @Seed.Px[I];
      for C := 0 to 3 do Q^.V[C] := Q^.V[C] + (V[C] - Q^.V[C]) * Sh;
      Q^.Ex := 0;
      QzPx(J, Q^);
    end;
  finally
    Bl.Free;
    Wh.Free;
    Bs.Free;
  end;
end;

(* a Pass Through group as the base: its colour is what its layers make of
   the backdrop Buf, taken back out of the backdrop by the group's own
   coverage (ImgLayers' rule, premultiplied: result = iso * a + backdrop *
   (1 - a)); Seed: the isolated composite, recoloured here *)
procedure PassBaseColour(const J: TJob; S, K: Integer; Buf, Seed: TCBuf);
var
  PT, Own: TCBuf;
  I, C: Integer;
  P, Q, B: PCPx;
  A, V: Double;
begin
  PT := Buf.Clone;
  Own := nil;
  try
    RenderLevel(ChildJob(J, S, K, False, PT, Own), S, K - 1, J.Doc[K].Depth + 1, PT);
    for I := 0 to High(Seed.Px) do
    begin
      P := @Seed.Px[I];
      A := P^.A;
      if A <= 0 then Continue;
      Q := PT.At(Seed.L + I mod Seed.W, Seed.T + I div Seed.W);
      B := Buf.At(Seed.L + I mod Seed.W, Seed.T + I div Seed.W);
      for C := 0 to 3 do
      begin
        V := (Q^.V[C] * Q^.A - B^.V[C] * B^.A * (1 - A)) / A;
        P^.V[C] := Clamp01(V);
      end;
      P^.Ex := 0;
      QzPx(J, P^);
    end;
  finally
    PT.Free;
    Own.Free;
  end;
end;
(* ---- end cmyk15 ---- *)

(* ---- cmyk13 ---- a clipping group's composite: the clips painted onto
   the base's colour taken as opaque, then the base's alpha back *)
(* cmyk15: the clipped layers' knockouts reveal the base (ClipFloorJob)
   unless the clipped layers do not blend as a group; a knockout to
   transparency there leaves its hole in the base's alpha; Buf (nil:
   none): the backdrop, for a Pass Through group as the base *)
function ClipComposite(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf): TCBuf;
var
  T, Floor: TCBuf;
  I: Integer;
  NoClips: TIntArr;
  JC: TJob;
  O: TImgObject;
  BA: TCmyk15Alpha;
begin
  NoClips := nil;
  O := J.Doc[K];
  T := UnitLayer(J, S, K);
  Result := T.Clone;
  Floor := nil;
  try
    (* ---- cmyk15 ---- *)
    if (Buf <> nil) and O.IsGroup and (O.BlendMode = bmPassThrough) and not PassFillIsolated(J.Doc, K) then
      PassBaseColour(J, S, K, Buf, Result);
    (* ---- end cmyk15 ---- *)
    for I := 0 to High(Result.Px) do Result.Px[I].A := 1;
    (* ---- cmyk15 ---- *)
    if ClipsBlendOff(O) then JC := J
    else JC := ClipFloorJob(J, ClipS, ClipK, NClips, Result, Floor);
    for I := 0 to NClips - 1 do DrawUnit(JC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Result);
    SetLength(BA, Length(T.Px));
    for I := 0 to High(T.Px) do BA[I] := T.Px[I].A;
    VecStrokeInks(J, K, Result, BA); (* the base's own stroke over them *)
    for I := 0 to High(Result.Px) do Result.Px[I].A := Qz(J, T.Px[I].A * Result.Px[I].A);
    (* ---- end cmyk15 ---- *)
  finally
    T.Free;
    Floor.Free;
  end;
end;

(* "Blend clipped layers as group" off: the base blends onto a copy of
   the backdrop as if opaque, the clipped layers onto that, and the result
   replaces the backdrop by the base's alpha (ImgBlendOpts) *)
procedure DrawClipsSeparate(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf);
var
  O: TImgObject;
  T, Seed, PT: TCBuf;
  I: Integer;
  Mode: TBlendMode;
  NoClips: TIntArr;
  BA: TCmyk15Alpha; (* cmyk15 *)
begin
  NoClips := nil;
  O := J.Doc[K];
  T := UnitLayer(J, S, K);
  Seed := Buf.Clone;
  PT := T.Clone;
  try
    (* "Transparency shapes layer" off: the base keeps its transparency
       here and does not shape the result *)
    if GetBlendOptions(O).TransShapes then
    begin
      for I := 0 to High(PT.Px) do PT.Px[I].A := 1;
    end
    else
      for I := 0 to High(T.Px) do T.Px[I].A := 1;
    Mode := O.BlendMode;
    if Mode = bmPassThrough then Mode := bmNormal;
    DrawFilled(J, K, Seed, PT, Mode, 255, nil);
    for I := 0 to NClips - 1 do DrawUnit(J, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed);
    (* ---- cmyk15 ---- the base's own stroke over them *)
    SetLength(BA, Length(T.Px));
    for I := 0 to High(T.Px) do BA[I] := T.Px[I].A;
    VecStrokeInks(J, K, Seed, BA);
    (* ---- end cmyk15 ---- *)
    MixShapeInks(J, Buf, Seed, T, O.Opacity, J.Masks[K]);
  finally
    T.Free;
    Seed.Free;
    PT.Free;
  end;
end;
(* ---- end cmyk13 ---- *)

(* ---- cmyk13 ---- a frame's stroke over its group (ImgFrame), in its
   blend mode at the group's opacity: a colour stroke in the colour's own
   inks ('vstk' CMYK colour), else the stroke's RGB pixels separated *)
procedure DrawFrameStroke(const J: TJob; K: Integer; Buf: TCBuf);
var
  O, S: TImgObject;
  Mode: TBlendMode;
  R: TIntRect;
  T: TCBuf;
  Ink: TCmykInk;
  HasInk: Boolean;
  X, Y, I: Integer;
  Hi: TRaster16;
  P: PPixel;
  P16: PPixel16;
  D: PCPx;
  V: TWsVec;
begin
  O := J.Doc[K];
  if (O.Opacity = 0) or not O.IsGroup or (O.Frame = nil) or not Assigned(CmykFrameStrokeHook) then Exit;
  S := CmykFrameStrokeHook(J.Doc, O, Mode, HasInk, Ink);
  if S = nil then Exit;
  R := IntersectIntRect(Buf.Rect, IntRect(S.Left, S.Top, S.Left + S.Raster.Width, S.Top + S.Raster.Height));
  if RectIsEmpty(R) then Exit;
  Hi := nil;
  if (S.Hi is TRaster16) and (TRaster16(S.Hi).Width = S.Raster.Width) and
    (TRaster16(S.Hi).Height = S.Raster.Height) then Hi := TRaster16(S.Hi);
  T := TCBuf.CreateRect(R);
  try
    for Y := R.Top to R.Bottom - 1 do
    begin
      P := S.Raster.PixelPtr(R.Left - S.Left, Y - S.Top);
      if Hi <> nil then P16 := Hi.PixelPtr(R.Left - S.Left, Y - S.Top) else P16 := nil;
      D := T.At(R.Left, Y);
      for X := R.Left to R.Right - 1 do
      begin
        if P16 <> nil then D^.A := P16^.A / 65535 else D^.A := P^.A / 255;
        if D^.A > 0 then
        begin
          if HasInk then
          begin
            for I := 0 to 3 do D^.V[I] := 1 - Ink[I];
            D^.Ex := 0;
          end
          else
          begin
            if P16 <> nil then J.Ws.ToSpace(P16^.R / 65535, P16^.G / 65535, P16^.B / 65535, V)
            else J.Ws.ToSpace8(P^.R, P^.G, P^.B, V);
            for I := 0 to 3 do D^.V[I] := V[I];
            D^.Ex := 1;
            if P16 <> nil then
            begin
              D^.R := P16^.R;
              D^.G := P16^.G;
              D^.B := P16^.B;
            end
            else
            begin
              D^.R := P^.R * 257;
              D^.G := P^.G * 257;
              D^.B := P^.B * 257;
            end;
          end;
          if J.Q8 then QzPx(J, D^);
        end;
        Inc(P);
        if P16 <> nil then Inc(P16);
        Inc(D);
      end;
    end;
    BlendBuf(J, Buf, T, Mode, O.Opacity, nil, NoFill);
  finally
    T.Free;
  end;
end;
(* ---- end cmyk13 ---- *)

(* ---- cmyk14 ---- a clipping base with effects, "Blend clipped layers
   as group" off and "Blend interior effects as group" on ('clips over',
   ImgLayers): its outer effects onto the backdrop; its styled pixels
   (interior effects but those that go over the clipped layers) taken as
   opaque, the clipped layers drawn on them, the Inner Shadow over them
   (LayerFxOverClips), the base's alpha back; blended with its mode *)
type
  TCmyk14Alpha = array of Double;

procedure DrawClipsOverFx(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf);
var
  O: TImgObject;
  A0, B0, A, B: TRaster;
  A016, B016, A16, B16: TRaster16;
  PA, PB: TLayerFxPass;
  T, Seed: TCBuf;
  Mode: TBlendMode;
  Mix: Boolean;
  NoClips: TIntArr;
  TA: TCmyk15Alpha; (* cmyk15: was TCmyk14Alpha *)
  I, C: Integer;
  F, Al, AS_: Double;
  P, Q: PCPx;
  Band: TFxSingleArray; (* cmyk15 *)
  BandW, BandL, BandT: Integer; (* cmyk15 *)
  Sh: TCBuf; (* cmyk15 *)
begin
  O := J.Doc[K];
  Mode := O.BlendMode;
  if Mode = bmPassThrough then Mode := bmNormal;
  NoClips := nil;
  A0 := nil; B0 := nil; A := nil; B := nil;
  A016 := nil; B016 := nil; A16 := nil; B16 := nil;
  PA := nil; PB := nil;
  Seed := nil;
  Mix := CmykMixNeeded(TLayerFxPass(J.FxA[K]));
  (* ---- cmyk15 ---- a base that knocks out: as DrawWithFx, the outer
     effects that share its edge give way to its shape *)
  Band := nil;
  BandW := 0; BandL := 0; BandT := 0;
  if (ObjKnockout(O) <> KnockNone) and not O.IsGroup then
  begin
    Sh := ObjInks(J, K);
    try
      BandW := Sh.W;
      BandL := Sh.L;
      BandT := Sh.T;
      SetLength(Band, Sh.W * Sh.H);
      for I := 0 to High(Band) do Band[I] := Sh.Px[I].A;
    finally
      Sh.Free;
    end;
    Mix := True;
  end;
  (* ---- end cmyk15 ---- *)
  try
    (* the outer effects *)
    if not J.Q8 then
    begin
      A016 := InkProxy16(Buf, 0);
      B016 := InkProxy16(Buf, 1);
      A16 := TRaster16(A016.CloneHi);
      B16 := TRaster16(B016.CloneHi);
      if Mix then
        CmykMixApply16(TLayerFxPass(J.FxA[K]), TLayerFxPass(J.FxB[K]), A16, B16, Buf.Rect, J.Ws, PA, PB,
          Band, BandW, BandL, BandT) (* cmyk15: Band *)
      else
      begin
        PA := LayerFxApply16(TLayerFxPass(J.FxA[K]), A16, Buf.Rect);
        PB := LayerFxApply16(TLayerFxPass(J.FxB[K]), B16, Buf.Rect);
      end;
      InkMerge16(J, Buf, A016, B016, A16, B16);
      FreeAndNil(A016); FreeAndNil(B016); FreeAndNil(A16); FreeAndNil(B16);
    end
    else
    begin
      A0 := InkProxy8(Buf, 0);
      B0 := InkProxy8(Buf, 1);
      A := TRaster.Create(1, 1);
      A.Assign(A0);
      B := TRaster.Create(1, 1);
      B.Assign(B0);
      if Mix then
        CmykMixApply8(TLayerFxPass(J.FxA[K]), TLayerFxPass(J.FxB[K]), A, B, Buf.Rect, J.Ws, PA, PB,
          Band, BandW, BandL, BandT) (* cmyk15: Band *)
      else
      begin
        PA := LayerFxApply8(TLayerFxPass(J.FxA[K]), A, Buf.Rect);
        PB := LayerFxApply8(TLayerFxPass(J.FxB[K]), B, Buf.Rect);
      end;
      InkMerge8(J, Buf, A0, B0, A, B);
      FreeAndNil(A0); FreeAndNil(B0); FreeAndNil(A); FreeAndNil(B);
    end;
    (* ---- cmyk15 ---- the base knocks out: the knockout backdrop replaces
       the band by its shape, opacity and mask, under its styled pixels
       and the clipped layers (as DrawWithFx / FxKnockout; no Photoshop
       reference) *)
    FxKnockout(J, K, Buf, nil);
    (* ---- end cmyk15 ---- *)
    (* the base's styled pixels over the band *)
    Seed := TCBuf.CreateRect(J.CR);
    if (PA.Styled <> nil) and (PB.Styled <> nil) then T := StyledInks(J, PA.Styled, PB.Styled, PA.OutL, PA.OutT)
    else if (PA.Styled16 <> nil) and (PB.Styled16 <> nil) then
      T := StyledInks(J, PA.Styled16, PB.Styled16, PA.OutL, PA.OutT)
    else T := nil;
    if T <> nil then
    try
      BlendBuf(J, Seed, T, bmNormal, 255, nil, NoFill);
    finally
      T.Free;
    end;
    (* the clipped layers masked by the base's shape, not its Fill
       (ImgClipFill.ClipFillPremix8, on the stored values) *)
    F := PA.FoldFill;
    if (Mode = bmNormal) and not O.IsGroup and (F > 0) and (F < 1) then
      for I := 0 to High(Seed.Px) do
      begin
        P := @Seed.Px[I];
        Q := Buf.At(Seed.L + I mod Seed.W, Seed.T + I div Seed.W);
        if (P^.A > 0) and (Q^.A >= 1) then
        begin
          Al := P^.A;
          AS_ := Min(1, Al / F);
          for C := 0 to 3 do P^.V[C] := (Al * P^.V[C] + (AS_ - Al) * Q^.V[C]) / AS_;
          P^.A := AS_;
          P^.Ex := 0;
          QzPx(J, P^);
        end;
      end;
    SetLength(TA, Length(Seed.Px));
    for I := 0 to High(Seed.Px) do
    begin
      TA[I] := Seed.Px[I].A;
      Seed.Px[I].A := 1;
    end;
    for I := 0 to NClips - 1 do DrawUnit(J, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed);
    (* the Inner Shadow over the clipped layers *)
    if PA.SkipOver then
    begin
      if not J.Q8 then
      begin
        A016 := InkProxy16(Seed, 0);
        B016 := InkProxy16(Seed, 1);
        A16 := TRaster16(A016.CloneHi);
        B16 := TRaster16(B016.CloneHi);
        if Mix then CmykMixOverClips16(PA, PB, A16, B16, Seed.Rect, J.Ws)
        else
        begin
          LayerFxOverClips16(PA, A16, Seed.Rect);
          LayerFxOverClips16(PB, B16, Seed.Rect);
        end;
        InkMerge16(J, Seed, A016, B016, A16, B16);
        FreeAndNil(A016); FreeAndNil(B016); FreeAndNil(A16); FreeAndNil(B16);
      end
      else
      begin
        A0 := InkProxy8(Seed, 0);
        B0 := InkProxy8(Seed, 1);
        A := TRaster.Create(1, 1);
        A.Assign(A0);
        B := TRaster.Create(1, 1);
        B.Assign(B0);
        if Mix then CmykMixOverClips8(PA, PB, A, B, Seed.Rect, J.Ws)
        else
        begin
          LayerFxOverClips8(PA, A, Seed.Rect);
          LayerFxOverClips8(PB, B, Seed.Rect);
        end;
        InkMerge8(J, Seed, A0, B0, A, B);
        FreeAndNil(A0); FreeAndNil(B0); FreeAndNil(A); FreeAndNil(B);
      end;
    end;
    VecStrokeInks(J, K, Seed, TA); (* cmyk15: the base's own stroke over them *)
    (* cmyk15: a clipped knockout to transparency (the clipped layers do
       not blend as a group here: they knock out to the real backdrop, as
       DrawClipsSeparate) leaves its hole in the base's alpha *)
    for I := 0 to High(Seed.Px) do Seed.Px[I].A := Qz(J, TA[I] * Seed.Px[I].A);
    BlendBuf(J, Buf, Seed, Mode, O.Opacity, J.Masks[K], NoFill);
    (* the interior effects over the backdrop on their own *)
    if PA.Separate then
    begin
      if not J.Q8 then
      begin
        A016 := InkProxy16(Buf, 0);
        B016 := InkProxy16(Buf, 1);
        A16 := TRaster16(A016.CloneHi);
        B16 := TRaster16(B016.CloneHi);
        if Mix then CmykMixEnd16(PA, PB, A16, B16, Buf.Rect, J.Ws)
        else
        begin
          LayerFxEnd16(PA, A16, Buf.Rect);
          LayerFxEnd16(PB, B16, Buf.Rect);
        end;
        InkMerge16(J, Buf, A016, B016, A16, B16);
      end
      else
      begin
        A0 := InkProxy8(Buf, 0);
        B0 := InkProxy8(Buf, 1);
        A := TRaster.Create(1, 1);
        A.Assign(A0);
        B := TRaster.Create(1, 1);
        B.Assign(B0);
        if Mix then CmykMixEnd8(PA, PB, A, B, Buf.Rect, J.Ws)
        else
        begin
          LayerFxEnd8(PA, A, Buf.Rect);
          LayerFxEnd8(PB, B, Buf.Rect);
        end;
        InkMerge8(J, Buf, A0, B0, A, B);
      end;
    end;
  finally
    PA.Free; PB.Free;
    Seed.Free;
    A0.Free; B0.Free; A.Free; B.Free;
    A016.Free; B016.Free; A16.Free; B16.Free;
  end;
end;
(* ---- end cmyk14 ---- *)

procedure DrawUnitBody(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf);
var
  O: TImgObject;
  T, Seed, Own: TCBuf;
  Mode: TBlendMode;
begin
  O := J.Doc[K];
  if not O.Visible then Exit;
  if O.IsAdjustment and not O.IsGroup then
  begin
    ApplyAdjust(J, K, Buf, ClipS, ClipK, NClips); (* cmyk15: ClipS..NClips *)
    Exit;
  end;
  (* ---- cmyk14 ---- 'clips over' *)
  if (NClips > 0) and LayerFxClipsOver(O) and (Length(J.FxA) > K) and (J.FxA[K] <> nil) then
  begin
    DrawClipsOverFx(J, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  (* ---- end cmyk14 ---- *)
  (* ---- cmyk13 ---- effects prepared on the group's or the clipping
     group's composite *)
  if (O.IsGroup or (NClips > 0)) and (Length(J.FxA) > K) and (J.FxA[K] <> nil) then
  begin
    DrawWithFx(J, K, Buf);
    if NClips = 0 then DrawFrameStroke(J, K, Buf);
    Exit;
  end;
  (* ---- end cmyk13 ---- *)
  if NClips = 0 then
  begin
    if O.IsGroup then
    begin
      if (O.BlendMode = bmPassThrough) and (FillTimes(O, O.Opacity) = 255) and (J.Masks[K] = nil) and
        (ObjArtboard(O) = nil) and (ObjKnockout(O) = KnockNone) then (* compose2: an artboard paints its background *)
      begin
        (* the group's layers straight onto the backdrop: what mixing a
           copy back at full strength gives *)
        RenderLevel(ChildJob(J, S, K, False, Buf, Own), S, K - 1, O.Depth + 1, Buf); (* cmyk13 *)
        Own.Free;
      end
      else if (O.BlendMode = bmPassThrough) and (ObjKnockout(O) = KnockNone) and
        not PassFillIsolated(J.Doc, K) then (* cmyk15: as ImgLayers (compose32) *)
      begin
        T := Buf.Clone;
        Own := nil;
        try
          ArtboardPaintInks(J, O, T); (* compose2 *)
          RenderLevel(ChildJob(J, S, K, False, T, Own), S, K - 1, O.Depth + 1, T); (* cmyk13 *)
          MixPassThrough(J, Buf, T, FillTimes(O, O.Opacity), J.Masks[K]);
        finally
          T.Free;
          Own.Free;
        end;
      end
      else
      begin
        T := TCBuf.CreateRect(J.CR);
        Own := nil;
        try
          ArtboardPaintInks(J, O, T); (* compose2 *)
          RenderLevel(ChildJob(J, S, K, True, T, Own), S, K - 1, O.Depth + 1, T); (* cmyk13 *)
          DrawOwnInks(J, K, Buf, T, O.BlendMode); (* cmyk13: with its knockout *)
        finally
          T.Free;
          Own.Free;
        end;
      end;
      DrawFrameStroke(J, K, Buf); (* cmyk13 *)
    end
    else if (Length(J.FxA) > K) and (J.FxA[K] <> nil) then
      DrawWithFx(J, K, Buf) (* cmyk12 *)
    else
    begin
      T := ObjInks(J, K);
      try
        DrawOwnInks(J, K, Buf, T, O.BlendMode); (* cmyk13: with its knockout *)
      finally
        T.Free;
      end;
    end;
    Exit;
  end;
  (* ---- cmyk13 ---- *)
  if ObjClipsSeparate(O) then
  begin
    DrawClipsSeparate(J, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  (* ---- end cmyk13 ---- *)
  (* a clipping group: the clips painted onto the base's colour taken as
     opaque, then the base's alpha back *)
  Seed := ClipComposite(J, S, K, ClipS, ClipK, NClips, Buf); (* cmyk13; cmyk15: Buf *)
  try
    Mode := O.BlendMode;
    if Mode = bmPassThrough then Mode := bmNormal;
    DrawOwnInks(J, K, Buf, Seed, Mode); (* cmyk13: with its knockout *)
  finally
    Seed.Free;
  end;
end;

(* ---- compose2 ---- the inks the unit's top object leaves out of the
   blend (ImgChanBlend): drawn as usual, then taken back from the
   backdrop *)
procedure DrawUnit(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf);
var
  Off: Cardinal;
  Snap: TCBuf;
  I: Integer;
  P, Q: PCPx;
begin
  Off := ObjChanOff(J.Doc[K]);
  if (Off = 0) or not J.Doc[K].Visible then
  begin
    DrawUnitBody(J, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  Snap := Buf.Clone;
  try
    DrawUnitBody(J, S, K, ClipS, ClipK, NClips, Buf);
    for I := 0 to High(Buf.Px) do
    begin
      P := @Buf.Px[I];
      Q := @Snap.Px[I];
      if (P^.A <= 0) or (Q^.A <= 0) then Continue;
      if (P^.A = Q^.A) and (P^.V[0] = Q^.V[0]) and (P^.V[1] = Q^.V[1]) and (P^.V[2] = Q^.V[2]) and
        (P^.V[3] = Q^.V[3]) then Continue;
      ChanRestoreVec(P^.V, P^.A, Q^.V, Q^.A, Off);
      if J.Q8 then QzPx(J, P^);
      P^.Ex := 0; (* the inks changed: no exact RGB copy any more *)
    end;
  finally
    Snap.Free;
  end;
end;
(* ---- end compose2 ---- *)

procedure RenderLevel(const J: TJob; First, Last, Depth: Integer; Buf: TCBuf);
var
  I, K, Jx, K2, N: Integer;
  ClipS, ClipK: TIntArr;
begin
  I := First;
  while I <= Last do
  begin
    K := UnitTopFrom(J.Doc, I, Last, Depth);
    N := 0;
    ClipS := nil;
    ClipK := nil;
    Jx := K + 1;
    while Jx <= Last do
    begin
      K2 := UnitTopFrom(J.Doc, Jx, Last, Depth);
      if not J.Doc[K2].Clipped then Break;
      SetLength(ClipS, N + 1);
      SetLength(ClipK, N + 1);
      ClipS[N] := Jx;
      ClipK[N] := K2;
      Inc(N);
      Jx := K2 + 1;
    end;
    DrawUnit(J, I, K, ClipS, ClipK, N, Buf);
    I := Jx;
  end;
end;

{ ---------- support ---------- }

(* how the adjustment O is applied here; awNone: it is not (the document
   then goes to the general compositor) *)
function AdjWayOf(Doc: TImgDocument; O: TImgObject; Hi: Boolean; out Prep: TAdjPrep): Boolean;
var
  A: TAdjustmentObject;
  P: TAdjustParams;
begin
  Prep.Way := awNone;
  Prep.Kernel := nil;
  Result := False;
  if not (O is TAdjustmentObject) then Exit;
  A := TAdjustmentObject(O);
  (* cmyk15: Dissolve too (MixAdjusted) *)
  P := A.Params;
  case A.Kind of
    akInvert: Prep.Way := awInvert;
    akPosterize:
      begin
        Prep.Way := awPosterize;
        Prep.Levels := EnsureRange(P.PosterizeLevels, 2, 255);
      end;
    akThreshold:
      begin
        Prep.Way := awThreshold;
        Prep.Thr := P.Threshold;
      end;
    akBrightContrast:
      begin
        Prep.Way := awBC;
        Prep.Bright := P.Brightness;
        Prep.Contr := P.Contrast;
        Prep.Modern := P.BcModern;
        PsBCLut(P.Brightness, P.Contrast, P.BcModern, Prep.Lut);
      end;
    akSelectiveColor:
      begin
        Prep.Way := awSelColor;
        Prep.Sel := P.More.Sel;
        Prep.SelAbs := P.More.SelAbsolute;
      end;
  else
    Prep.Kernel := WsAdjustKernelNew(Doc, O);
    if Prep.Kernel <> nil then Prep.Way := awKernel
    else if A.Pointwise and (not Hi or Assigned(CmykAdjKernel16)) then Prep.Way := awRgb; (* cmyk15: 16 bits *)
  end;
  Result := Prep.Way <> awNone;
end;

procedure FreePreps(var A: TAdjPrepArr);
var
  I: Integer;
begin
  for I := 0 to High(A) do
  begin
    WsAdjustKernelFree(A[I].Kernel);
    A[I].Kernel := nil;
  end;
  A := nil;
end;

type
  TBoolArr = array of Boolean;

(* the object shows: it and every group around it are visible *)
function ShownObjects(Doc: TImgDocument): TBoolArr;
var
  I, Lim: Integer;
  O: TImgObject;
begin
  Result := nil;
  SetLength(Result, Doc.Count);
  Lim := -1;
  for I := Doc.Count - 1 downto 0 do
  begin
    O := Doc[I];
    if (Lim >= 0) and (O.Depth <= Lim) then Lim := -1;
    Result[I] := O.Visible and (Lim < 0);
    if O.IsGroup and not O.Visible and (Lim < 0) then Lim := O.Depth;
  end;
end;

(* fills J's per-object tables; False when the document is not composited
   here *)
function Prepare(Doc: TImgDocument; var J: TJob; out Why: string): Boolean; (* cmyk15: Why *)
var
  I, N, NInk, Bi: Integer;
  KD, KS: Integer; (* cmyk14 *)
  KB: Boolean; (* cmyk14 *)
  O, B: TImgObject;
  Hi: Boolean;
  Shown: TBoolArr;
begin
  Result := False;
  J.Doc := Doc;
  J.Planes := nil;
  J.Masks := nil;
  J.Adj := nil;
  J.FxA := nil; (* cmyk12 *)
  J.FxB := nil;
  J.FxObjA := nil;
  J.FxObjB := nil;
  (* ---- cmyk13 ---- *)
  J.KoSh := nil;
  J.KoDp := nil; (* cmyk15 *)
  J.KoDeepObj := -1;
  if (Doc <> nil) and (Doc.Count > 0) and (KnockBackground(Doc) = Doc[0]) then J.KoDeepObj := 0;
  J.KoShObj := J.KoDeepObj; (* the top level: shallow = deep *)
  (* ---- end cmyk13 ---- *)
  (* ---- cmyk15 ---- Why: the first thing that sends the document to the
     general compositor *)
  Why := 'not a CMYK document blended in CMYK';
  (* ---- end cmyk15 ---- *)
  if not CmykCompositeEnabled or (Doc = nil) or not Doc.CmykBlend or Doc.LabBlend or Doc.MaskView then Exit;
  if DocWorkSpace(Doc) <> wsCmyk then Exit;
  N := Doc.Count;
  if N = 0 then Exit;
  Hi := Doc.IsHiBit;
  J.Q8 := not Hi;
  J.Ws := WsBlenderOf(wsCmyk, Doc.CmykBlendIcc);
  if J.Ws = nil then Exit;
  SetLength(J.Planes, N);
  SetLength(J.Masks, N);
  SetLength(J.Adj, N);
  for I := 0 to N - 1 do
  begin
    J.Planes[I] := nil;
    J.Masks[I] := nil;
    J.Adj[I].Way := awNone;
    J.Adj[I].Kernel := nil;
  end;
  NInk := 0;
  Shown := ShownObjects(Doc);
  try
    for I := 0 to N - 1 do
    begin
      O := Doc[I];
      if not Shown[I] then Continue;
      (* ---- cmyk13 ---- knockout and "Blend clipped layers as group" off
         are drawn here; not a group with effects that knocks out *)
      (* cmyk14: a group with effects that knocks out too (FxKnockout) *)
      (* ---- end cmyk13 ---- *)
      Why := 'effects the inks do not draw: ' + O.Name; (* cmyk15 *)
      if LayerFxActive(O) and not CmykFxSupported(O) then Exit; (* cmyk12 *)
      (* cmyk15: text mixed with a gamma (GammaBuf) *)
      if O.IsAdjustment and not O.IsGroup then
      begin
        Why := 'an adjustment not applied on the inks: ' + O.Name; (* cmyk15 *)
        if not AdjWayOf(Doc, O, Hi, J.Adj[I]) then Exit;
        (* cmyk15: layers clipped to an adjustment are drawn (ApplyAdjust) *)
      end
      else if not O.IsGroup then
      begin
        J.Planes[I] := ObjCmykPlaneFor(Doc, O);
        if J.Planes[I] <> nil then Inc(NInk);
      end;
      (* clipping bases this unit does not draw *)
      if O.Clipped then
      begin
        B := nil;
        Bi := I - 1;
        while Bi >= 0 do
        begin
          if (Doc[Bi].Depth = O.Depth) and not Doc[Bi].Clipped then
          begin
            B := Doc[Bi];
            Break;
          end;
          if Doc[Bi].Depth < O.Depth then Break;
          Dec(Bi);
        end;
        if B <> nil then
        begin
          (* ---- cmyk13 ---- a clipping base with effects: on the clipping
             group's composite, prepared before the bands *)
          (* ---- cmyk14 ---- a base that knocks out (FxKnockout), clipped
             layers that knock out to a backdrop known before the bands
             (KnockCtxOf), groups with knockouts clipped to it *)
          (* ---- cmyk15 ---- a 'clips over' base that knocks out
             (DrawClipsOverFx). Clipped layers that knock out: with "Blend
             clipped layers as group" on they reveal the base
             (ClipFloorJob), known before the bands; with it off (and the
             base's effects on the clipping group's composite) they knock
             out to the real backdrop, which a composite prepared before
             the bands knows unless it is a copy of the band (shallow in a
             Pass Through group) *)
          Why := 'a clipped knockout to a Pass Through group''s backdrop under a base with effects ' +
            'whose clipped layers do not blend as a group: ' + O.Name;
          if LayerFxActive(B) and ClipsBlendOff(B) and not LayerFxClipsOver(B) and
            (ObjKnockout(O) = KnockShallow) then
          begin
            KnockCtxOf(Doc, I, J.KoDeepObj, KD, KS, KB);
            if KB then Exit;
          end;
          (* ---- end cmyk15 ---- *)
          (* ---- end cmyk14 ---- *)
          (* ---- end cmyk13 ---- *)
          (* cmyk15: a Pass Through base without effects (ClipComposite) *)
          Why := 'a Pass Through group with effects as a clipping base: ' + B.Name; (* cmyk15 *)
          if B.IsGroup and (B.BlendMode = bmPassThrough) and LayerFxActive(B) then Exit;
          (* cmyk15: a clipping base with its own vector stroke (VecStrokeInks) *)
          (* cmyk15: an adjustment as the base (ApplyAdjust) *)
        end;
      end;
    end;
    Why := 'no object holds inks'; (* cmyk15 *)
    if NInk = 0 then Exit;
    for I := 0 to N - 1 do
      if Shown[I] and not (Doc[I].IsAdjustment and not Doc[I].IsGroup) then
        J.Masks[I] := MaskOn(Doc[I]);
    Result := True;
    Why := ''; (* cmyk15 *)
  finally
    if not Result then FreePreps(J.Adj);
  end;
end;

function CmykCompositeSupported(Doc: TImgDocument): Boolean;
var
  J: TJob;
  Why: string; (* cmyk15 *)
begin
  if (Doc = nil) or not Doc.CmykBlend then
  begin
    Result := False;
    Exit;
  end;
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc);
  Result := Prepare(Doc, J, Why);
  FreePreps(J.Adj);
end;

(* ---- cmyk15 ---- *)
function CmykFallbackReason(Doc: TImgDocument): string;
var
  J: TJob;
begin
  Result := 'not a CMYK document blended in CMYK';
  if (Doc = nil) or not Doc.CmykBlend then Exit;
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc);
  VecMasksPrepare(Doc);
  Prepare(Doc, J, Result);
  FreePreps(J.Adj);
end;
(* ---- end cmyk15 ---- *)

function CmykAdjustmentsOnInks(Doc: TImgDocument): Boolean;
var
  J: TJob;
  I: Integer;
  Why: string; (* cmyk15 *)
begin
  Result := False;
  if (Doc = nil) or not Doc.CmykBlend then Exit;
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc);
  if not Prepare(Doc, J, Why) then Exit;
  try
    for I := 0 to High(J.Adj) do
      if J.Adj[I].Way = awRgb then Exit;
    Result := True;
  finally
    FreePreps(J.Adj);
  end;
end;

function CmykInkReasons(Doc: TImgDocument; const Reasons: string): string;
var
  L: TStringList;
  I: Integer;
  OnInks: Boolean;
begin
  OnInks := CmykAdjustmentsOnInks(Doc);
  L := TStringList.Create;
  try
    L.Text := StringReplace(Reasons, #10, sLineBreak, [rfReplaceAll]);
    for I := L.Count - 1 downto 0 do
      if (L[I] = 'fill opacity in CMYK (inks rebuilt from RGB)') or
        (L[I] = 'Posterize and Threshold see CMYK values rebuilt from RGB') or
        (OnInks and (L[I] = 'adjustment layers work in the file''s own colour mode')) then
        L.Delete(I);
    Result := '';
    for I := 0 to L.Count - 1 do
    begin
      if I > 0 then Result := Result + #10;
      Result := Result + L[I];
    end;
  finally
    L.Free;
  end;
end;

{ ---------- bands ---------- }

type
  TBandJob = record
    J: TJob;
    Whole: TIntRect;
    Bands: Integer;
    Dest8: TRaster;
    Dest16: TRaster16;
    Icc: TBytes;
  end;
  PBandJob = ^TBandJob;

procedure RenderBand(Ctx: Pointer; Band: Integer);
var
  BJ: PBandJob;
  J: TJob;
  H, Y0, Y1, X, Y, I, N: Integer;
  Buf: TCBuf;
  Ink: TBytes;
  Rgb: array of TPixel;
  P: PCPx;
  D: PPixel;
  D16: PPixel16;
  Ok: Boolean;
  V: TWsVec;
  R8, G8, B8: Byte;
begin
  BJ := PBandJob(Ctx);
  J := BJ^.J;
  H := RectHeight(BJ^.Whole);
  Y0 := BJ^.Whole.Top + (Int64(H) * Band) div BJ^.Bands;
  Y1 := BJ^.Whole.Top + (Int64(H) * (Band + 1)) div BJ^.Bands;
  if Y1 <= Y0 then Exit;
  J.CR := BJ^.Whole;
  J.CR.Top := Y0;
  J.CR.Bottom := Y1;
  Buf := TCBuf.CreateRect(J.CR);
  try
    RenderLevel(J, 0, J.Doc.Count - 1, 0, Buf);
    N := Buf.W * Buf.H;
    if N = 0 then Exit;
    (* to RGB once, through the transform the file was read with *)
    SetLength(Ink, N * 4);
    SetLength(Rgb, N);
    for I := 0 to N - 1 do
    begin
      P := @Buf.Px[I];
      Ink[I * 4] := Round(Clamp01(P^.V[0]) * 255);
      Ink[I * 4 + 1] := Round(Clamp01(P^.V[1]) * 255);
      Ink[I * 4 + 2] := Round(Clamp01(P^.V[2]) * 255);
      Ink[I * 4 + 3] := Round(Clamp01(P^.V[3]) * 255);
    end;
    Ok := CmykToBGRA(@Ink[0], @Rgb[0], N, BJ^.Icc, True);
    if not Ok then
      for I := 0 to N - 1 do
      begin
        ToVec(Buf.Px[I], V);
        J.Ws.FromSpace8(V, R8, G8, B8);
        Rgb[I] := MakePixel(R8, G8, B8, 255);
      end;
    for Y := 0 to Buf.H - 1 do
    begin
      if BJ^.Dest8 <> nil then D := BJ^.Dest8.PixelPtr(Buf.L, Buf.T + Y) else D := nil;
      if BJ^.Dest16 <> nil then D16 := BJ^.Dest16.PixelPtr(Buf.L - BJ^.Whole.Left, Buf.T + Y - BJ^.Whole.Top)
      else D16 := nil;
      for X := 0 to Buf.W - 1 do
      begin
        I := Y * Buf.W + X;
        P := @Buf.Px[I];
        if D <> nil then
        begin
          if P^.A <= 0 then D^ := clTransparentPx
          else
          begin
            if P^.Ex <> 0 then D^ := MakePixel((P^.R + 128) div 257, (P^.G + 128) div 257, (P^.B + 128) div 257)
            else D^ := Rgb[I];
            D^.A := Round(Clamp01(P^.A) * 255);
          end;
          Inc(D);
        end;
        if D16 <> nil then
        begin
          if P^.A <= 0 then
          begin
            D16^.R := 0;
            D16^.G := 0;
            D16^.B := 0;
            D16^.A := 0;
          end
          else
          begin
            if P^.Ex <> 0 then
            begin
              D16^.R := P^.R;
              D16^.G := P^.G;
              D16^.B := P^.B;
            end
            else
            begin
              D16^.R := Rgb[I].R * 257;
              D16^.G := Rgb[I].G * 257;
              D16^.B := Rgb[I].B * 257;
            end;
            D16^.A := Round(Clamp01(P^.A) * 65535);
          end;
          Inc(D16);
        end;
      end;
    end;
  finally
    Buf.Free;
  end;
end;

function CmykCompositeTry(Doc: TImgDocument; Dest8: TRaster; Dest16: TRaster16; const CR: TIntRect): Boolean;
var
  BJ: TBandJob;
  R: TIntRect;
  I: Integer;
  Why: string; (* cmyk15 *)
begin
  Result := False;
  if (Doc = nil) or not Doc.CmykBlend or not CmykCompositeEnabled then Exit;
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc);
  if not Prepare(Doc, BJ.J, Why) then Exit;
  try
    Result := True;
    R := IntersectIntRect(CR, IntRect(0, 0, Doc.Width, Doc.Height));
    if Dest16 <> nil then Dest16.SetSize(RectWidth(R), RectHeight(R));
    if RectIsEmpty(R) then Exit;
    if (Dest8 <> nil) and ((Dest8.Width <> Doc.Width) or (Dest8.Height <> Doc.Height)) then
      Dest8.SetSize(Doc.Width, Doc.Height);
    BJ.Whole := R;
    BJ.Dest8 := Dest8;
    BJ.Dest16 := Dest16;
    BJ.Icc := Doc.CmykBlendIcc;
    BJ.Bands := HiBandCount(RectHeight(R), Int64(RectWidth(R)) * RectHeight(R));
    (* adjustments that go through RGB use the objects' own (lazily built)
       tables (hifx16: built here first, then any bands) *)
    for I := 0 to High(BJ.J.Adj) do
      if (BJ.J.Adj[I].Way = awRgb) and (BJ.Bands > 1) then
      begin
        WarmAdjustments(Doc); (* hifx16 *)
        Break;
      end;
    if BJ.Bands < 1 then BJ.Bands := 1;
    FxPrepareAll(BJ.J); (* cmyk12: before the bands *)
    if Assigned(FramePrepareHook) then FramePrepareHook(Doc); (* cmyk13: frame strokes, before the bands *)
    HiRunBands(RenderBand, @BJ, BJ.Bands);
  finally
    FxFreeAll(BJ.J); (* cmyk12 *)
    FreePreps(BJ.J.Adj);
  end;
end;

initialization
  NoFill.Use := False;
  NoFill.N := 0;
  NoFill.F := 1;
  NoFill.TransShapes := True;

end.
