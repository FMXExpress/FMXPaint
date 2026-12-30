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
  then K), prepared before the row bands. Not: groups and clipping bases
  with effects, effects in non-separable modes (ImgCmykFx), knockout,
  clipped layers blended separately,
  text gamma, adjustments with clipped layers, Pass Through groups as a
  clipping base, clipping bases with their own vector stroke, filter
  adjustments (and, at 16 bits, the adjustments that go through RGB).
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

var
  (* False (tests, timing): never composite from the inks *)
  CmykCompositeEnabled: Boolean = True;

implementation

uses
  ImgBlend, ImgTone, ImgAdjust, ImgAdjustPs, ImgWorkSpace, ImgWorkSpaceAdj, ImgCmyk, ImgCmykPlane,
  ImgLayerFx, ImgBlendOpts, ImgVecMask, ImgPsdVector, ImgHiPar, ImgAdjustMore,
  ImgMaskFx, (* maskfeather *)
  ImgChanBlend, ImgArtboard, (* compose2: channels left out of the blend; artboards *)
  ImgFxPrep, (* hifx16: WarmAdjustments *)
  ImgCmykFx; (* cmyk12: layer effects on the inks *)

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
procedure DrawFilled(const J: TJob; K: Integer; Buf, Src: TCBuf; Mode: TBlendMode; Opacity: Byte;
  M: TLayerMask);
var
  O: TImgObject;
  Fill: TWsFill;
begin
  O := J.Doc[K];
  Fill := WsFillFor(J.Doc, O, Mode);
  if not Fill.Use then Opacity := FillTimes(O, Opacity);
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

procedure ApplyAdjust(const J: TJob; K: Integer; Buf: TCBuf);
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
begin
  O := J.Doc[K];
  Hi := not J.Q8;
  A0 := nil; B0 := nil; A := nil; B := nil;
  A016 := nil; B016 := nil; A16 := nil; B16 := nil;
  PA := nil; PB := nil;
  try
    if Hi then
    begin
      A016 := InkProxy16(Buf, 0);
      B016 := InkProxy16(Buf, 1);
      A16 := TRaster16(A016.CloneHi);
      B16 := TRaster16(B016.CloneHi);
      PA := LayerFxApply16(TLayerFxPass(J.FxA[K]), A16, Buf.Rect);
      PB := LayerFxApply16(TLayerFxPass(J.FxB[K]), B16, Buf.Rect);
      InkMerge16(J, Buf, A016, B016, A16, B16);
      if (PA.Styled16 <> nil) and (PB.Styled16 <> nil) then
      begin
        T := StyledInks(J, PA.Styled16, PB.Styled16, PA.OutL, PA.OutT);
        try
          BlendBuf(J, Buf, T, O.BlendMode, O.Opacity, J.Masks[K], NoFill);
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
        LayerFxEnd16(PA, A16, Buf.Rect);
        LayerFxEnd16(PB, B16, Buf.Rect);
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
      PA := LayerFxApply8(TLayerFxPass(J.FxA[K]), A, Buf.Rect);
      PB := LayerFxApply8(TLayerFxPass(J.FxB[K]), B, Buf.Rect);
      InkMerge8(J, Buf, A0, B0, A, B);
      if (PA.Styled <> nil) and (PB.Styled <> nil) then
      begin
        T := StyledInks(J, PA.Styled, PB.Styled, PA.OutL, PA.OutT);
        try
          BlendBuf(J, Buf, T, O.BlendMode, O.Opacity, J.Masks[K], NoFill);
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
        LayerFxEnd8(PA, A, Buf.Rect);
        LayerFxEnd8(PB, B, Buf.Rect);
        InkMerge8(J, Buf, A0, B0, A, B);
      end;
    end;
  finally
    PA.Free; PB.Free;
    A0.Free; B0.Free; A.Free; B.Free;
    A016.Free; B016.Free; A16.Free; B16.Free;
  end;
end;

(* before the bands: the two stand-in passes of every object with effects *)
procedure FxPrepareAll(var J: TJob);
var
  N, K: Integer;
  O, OA, OB: TImgObject;
  FA, FB: TLayerFx;
  C: TCBuf;
  SaveCR, Lim: TIntRect;
  CA, CB: TRaster;
  CA16, CB16: TRaster16;
begin
  N := J.Doc.Count;
  SetLength(J.FxA, N);
  SetLength(J.FxB, N);
  SetLength(J.FxObjA, N);
  SetLength(J.FxObjB, N);
  for K := 0 to N - 1 do
  begin
    J.FxA[K] := nil;
    J.FxB[K] := nil;
    J.FxObjA[K] := nil;
    J.FxObjB[K] := nil;
  end;
  Lim := IntRect(-(1 shl 29), -(1 shl 29), 1 shl 29, 1 shl 29);
  for K := 0 to N - 1 do
  begin
    O := J.Doc[K];
    if O.IsGroup or O.IsAdjustment or not LayerFxActive(O) or not CmykFxSupported(O) then Continue;
    FA := CmykFxProxy(ObjFx(O), J.Ws, 0);
    FB := CmykFxProxy(ObjFx(O), J.Ws, 1);
    if (FA = nil) or (FB = nil) then
    begin
      FA.Free;
      FB.Free;
      Continue;
    end;
    OA := O.Clone;
    OB := O.Clone;
    EnsureObjFx(OA).Assign(FA);
    EnsureObjFx(OB).Assign(FB);
    FA.Free;
    FB.Free;
    J.FxObjA[K] := OA;
    J.FxObjB[K] := OB;
    SaveCR := J.CR;
    J.CR := O.DocRect;
    C := ObjInks(J, K);
    J.CR := SaveCR;
    CA := nil; CB := nil; CA16 := nil; CB16 := nil;
    try
      if not J.Q8 then
      begin
        CA16 := InkProxy16(C, 0);
        CB16 := InkProxy16(C, 1);
        J.FxA[K] := LayerFxPrepare16(J.Doc, OA, CA16, C.L, C.T, J.Masks[K], O.BlendMode, O.Opacity, Lim);
        J.FxB[K] := LayerFxPrepare16(J.Doc, OB, CB16, C.L, C.T, J.Masks[K], O.BlendMode, O.Opacity, Lim);
      end
      else
      begin
        CA := InkProxy8(C, 0);
        CB := InkProxy8(C, 1);
        J.FxA[K] := LayerFxPrepare8(J.Doc, OA, CA, C.L, C.T, J.Masks[K], O.BlendMode, O.Opacity, Lim);
        J.FxB[K] := LayerFxPrepare8(J.Doc, OB, CB, C.L, C.T, J.Masks[K], O.BlendMode, O.Opacity, Lim);
      end;
    finally
      C.Free;
      CA.Free; CB.Free; CA16.Free; CB16.Free;
    end;
  end;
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
  B: TCBuf;
begin
  O := J.Doc[K];
  if O.IsGroup then
  begin
    Result := TCBuf.CreateRect(J.CR);
    RenderLevel(J, S, K - 1, O.Depth + 1, Result);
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

procedure DrawUnit(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf); forward; (* compose2 *)

procedure DrawUnitBody(const J: TJob; S, K: Integer; const ClipS, ClipK: TIntArr; NClips: Integer;
  Buf: TCBuf);
var
  O: TImgObject;
  T, Seed: TCBuf;
  I: Integer;
  Mode: TBlendMode;
  NoClips: TIntArr;
begin
  O := J.Doc[K];
  if not O.Visible then Exit;
  NoClips := nil;
  if O.IsAdjustment and not O.IsGroup then
  begin
    ApplyAdjust(J, K, Buf);
    Exit;
  end;
  if NClips = 0 then
  begin
    if O.IsGroup then
    begin
      if (O.BlendMode = bmPassThrough) and (FillTimes(O, O.Opacity) = 255) and (J.Masks[K] = nil) and
        (ObjArtboard(O) = nil) then (* compose2: an artboard paints its background *)
        (* the group's layers straight onto the backdrop: what mixing a
           copy back at full strength gives *)
        RenderLevel(J, S, K - 1, O.Depth + 1, Buf)
      else if O.BlendMode = bmPassThrough then
      begin
        T := Buf.Clone;
        try
          ArtboardPaintInks(J, O, T); (* compose2 *)
          RenderLevel(J, S, K - 1, O.Depth + 1, T);
          MixPassThrough(J, Buf, T, FillTimes(O, O.Opacity), J.Masks[K]);
        finally
          T.Free;
        end;
      end
      else
      begin
        T := TCBuf.CreateRect(J.CR);
        try
          ArtboardPaintInks(J, O, T); (* compose2 *)
          RenderLevel(J, S, K - 1, O.Depth + 1, T);
          DrawFilled(J, K, Buf, T, O.BlendMode, O.Opacity, J.Masks[K]);
        finally
          T.Free;
        end;
      end;
    end
    else if (Length(J.FxA) > K) and (J.FxA[K] <> nil) then
      DrawWithFx(J, K, Buf) (* cmyk12 *)
    else
    begin
      T := ObjInks(J, K);
      try
        DrawFilled(J, K, Buf, T, O.BlendMode, O.Opacity, J.Masks[K]);
      finally
        T.Free;
      end;
    end;
    Exit;
  end;
  (* a clipping group: the clips painted onto the base's colour taken as
     opaque, then the base's alpha back *)
  T := UnitLayer(J, S, K);
  Seed := T.Clone;
  try
    for I := 0 to High(Seed.Px) do Seed.Px[I].A := 1;
    for I := 0 to NClips - 1 do DrawUnit(J, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed);
    for I := 0 to High(Seed.Px) do Seed.Px[I].A := T.Px[I].A;
    Mode := O.BlendMode;
    if Mode = bmPassThrough then Mode := bmNormal;
    DrawFilled(J, K, Buf, Seed, Mode, O.Opacity, J.Masks[K]);
  finally
    T.Free;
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
  if A.BlendMode = bmDissolve then Exit;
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
    else if not Hi and A.Pointwise then Prep.Way := awRgb;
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
function Prepare(Doc: TImgDocument; var J: TJob): Boolean;
var
  I, N, NInk, Bi: Integer;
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
      if (ObjKnockout(O) <> KnockNone) or ObjClipsSeparate(O) then Exit;
      if LayerFxActive(O) and not CmykFxSupported(O) then Exit; (* cmyk12 *)
      if O.TextGammaBlend and (Doc.TextGamma > 0) and (Abs(Doc.TextGamma - 1) > 0.001) then Exit;
      if O.IsAdjustment and not O.IsGroup then
      begin
        if not AdjWayOf(Doc, O, Hi, J.Adj[I]) then Exit;
        (* layers clipped to an adjustment: the unit right above it *)
        Bi := I + 1;
        while (Bi < N) and (Doc[Bi].Depth > O.Depth) do Inc(Bi);
        if (Bi < N) and (Doc[Bi].Depth = O.Depth) and Doc[Bi].Clipped then Exit;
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
          if LayerFxActive(B) then Exit; (* cmyk12: a clipping base with effects *)
          if B.IsGroup and (B.BlendMode = bmPassThrough) then Exit;
          if (B.VecShape <> nil) and (ObjVecShape(B) <> nil) then Exit;
          if B.IsAdjustment then Exit;
        end;
      end;
    end;
    if NInk = 0 then Exit;
    for I := 0 to N - 1 do
      if Shown[I] and not (Doc[I].IsAdjustment and not Doc[I].IsGroup) then
        J.Masks[I] := MaskOn(Doc[I]);
    Result := True;
  finally
    if not Result then FreePreps(J.Adj);
  end;
end;

function CmykCompositeSupported(Doc: TImgDocument): Boolean;
var
  J: TJob;
begin
  if (Doc = nil) or not Doc.CmykBlend then
  begin
    Result := False;
    Exit;
  end;
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc);
  Result := Prepare(Doc, J);
  FreePreps(J.Adj);
end;

function CmykAdjustmentsOnInks(Doc: TImgDocument): Boolean;
var
  J: TJob;
  I: Integer;
begin
  Result := False;
  if (Doc = nil) or not Doc.CmykBlend then Exit;
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc);
  if not Prepare(Doc, J) then Exit;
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
begin
  Result := False;
  if (Doc = nil) or not Doc.CmykBlend or not CmykCompositeEnabled then Exit;
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc);
  if not Prepare(Doc, BJ.J) then Exit;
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
