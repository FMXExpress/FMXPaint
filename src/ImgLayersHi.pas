unit ImgLayersHi;

(*
  FMXPaint - the general compositor (groups, layer masks, clipping,
  adjustment layers) at 16 bits per channel.

  The same rules as ImgLayers' 8-bit compositor, on TRaster16 buffers:
  - Pass Through and isolated groups, group opacity and masks;
  - layer masks (also on groups; disabled masks are ignored, unlinked ones
    stay where they are);
  - clipping groups, including a Pass Through group as the base (its
    composite over the backdrop) and layers clipped to an adjustment
    (painted onto the adjusted colours);
  - adjustment layers applied to 16-bit data: Levels and Curves through
    the ImgHiBit tables, the effects through ImgHiBit / ImgHiFx, the other
    kinds by their formulas at 16 bits; Posterize as Photoshop does it at
    16 bits (bands of 65536 / levels);
  - every blend mode of ImgCore / ImgBlend (BlendPixel16), Dissolve;
  - text gamma (TImgObject.TextGammaBlend) and Lab mixing (Doc.LabBlend)
    as the 8-bit compositor.
  Object pixels come from Obj.Hi; a pixel whose rounding no longer equals
  the 8-bit proxy (an 8-bit tool or a dialog preview changed it) is taken
  from the proxy, as Doc.SyncHi would, without changing the document.
  Layer masks are 8-bit (TLayerMask).

  ImgLayers uses this for 16-bit documents (LayersComposite rounds the
  result to 8 bits); ImgHiBit.HiComposite and TImgDocument.Flatten use it
  through ImgCore.HiLayerCompositeProc.

  Speed (hiperf): the loops run row by row (source rows checked against
  the proxy in one pass, mask rows, coverage tables, opaque Normal pixels
  copied); isolated groups and clipping groups are composited only inside
  the bounds of their layers; the lookup tables of Levels, Curves,
  Exposure, Posterize and Color Balance layers are built once and kept
  between calls; and when every adjustment is pointwise the rectangle is
  split into row bands run through ImgHiPar.HiRunBands (threads when the
  application installed a runner). None of this changes a result: the
  bands and bounds only skip pixels that are transparent or not asked for.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit;

(* the composite of the whole document inside CR (document coordinates)
   into Dest, which is resized to CR *)
procedure HiLayersRender(Doc: TImgDocument; Dest: TRaster16; const CR: TIntRect);
(* the same, rounded to 8 bits into Dest (document size) inside CR *)
procedure HiLayersCompositeTo8(Doc: TImgDocument; Dest: TRaster; const CR: TIntRect);
(* the whole document into Dest (a TRaster16, resized) *)
procedure HiLayersCompositeHi(Doc: TImgDocument; Dest: TRasterHi);
(* the units Doc[First..Last] at Depth, isolated on transparency, inside R *)
function HiRenderRange(Doc: TImgDocument; First, Last, Depth: Integer; const R: TIntRect): TRaster16;
(* ---- lab13 ---- the same as Lab codes (ImgLabStore's 16-bit encoding),
   nil when the document does not composite in Lab *)
function HiRenderRangeLab(Doc: TImgDocument; First, Last, Depth: Integer; const R: TIntRect): TRaster16;
(* ---- end lab13 ---- *)

(* ---- hiperf ---- *)
var
  (* False (tests): every unit is drawn over the whole rectangle *)
  HiLayersBounds: Boolean = True;
(* forgets the adjustment tables kept between renders *)
procedure HiLayersFlushCaches;
(* ---- end hiperf ---- *)

implementation

uses
  ImgBlend, ImgTone, ImgFilters, ImgAdjust, ImgLayers, ImgPsdLayers, ImgHiPar,
  ImgWorkSpace, ImgWorkSpaceAdj, (* labmix *)
  ImgAdjustMore, (* smartadj *)
  ImgAdjustPs, (* curvesbc *)
  ImgHueSat, (* huesat *)
  ImgGradMap, ImgShadowHigh, ImgExposure, (* adjmore *)
  ImgPhotoFilter, ImgColorBalancePs, ImgClipFill, (* comp12 *)
  ImgComp13, (* comp13 *)
  ImgLayerFx, (* fxpsd: layer effects *)
  ImgLinear32, (* compose2: HDR view *)
  ImgVecMask, (* vecshape: vector masks *)
  ImgMaskFx, (* maskfeather: mask density and feather *)
  ImgBlendOpts, (* blendopt: fill opacity, knockout, clipped layers *)
  ImgChanBlend, (* compose2: channels left out of the blend *)
  ImgCmykComp, (* cmykdata: CMYK documents from their inks *)
  ImgFxPrep, (* hifx16: effects prepared before the bands *)
  ImgArtboard, (* shapemask: artboards *)
  ImgFrameHook, (* frame12 *)
  ImgLabStore, (* lab12: Lab pixel storage *)
  ImgLabAdjX, (* lab15 *)
  ImgLabPlane, (* lab13: the layers' own Lab values *)
  ImgLabFx; (* lab14: layer effects in Lab *)

type
  TIntArr = array of Integer;
  TPx16Arr = array of TPixel16;
  TByteArr = array of Byte;
  TIntRow = array of Integer;

  TCtx = record
    Doc: TImgDocument;
    CR: TIntRect;
    (* ---- hiperf ---- *)
    Bounded: Boolean;           (* groups / clipping may work inside their bounds *)
    (* ---- end hiperf ---- *)
    (* ---- blendopt ---- knockout backdrops, as in ImgLayers *)
    KoSh: TRaster16;
    KoShL, KoShT: Integer;
    KoShObj, KoDeepObj: TImgObject;
    WsFill: TWsFill; (* a CMYK document's fill opacity, while one object blends *)
    (* ---- end blendopt ---- *)
    (* ---- hifx16 ---- the effects prepared before the bands (ImgFxPrep: a
       PFxJobs, or nil) and, while one is being prepared, its object's index
       (else -1) *)
    FxPre: Pointer;
    FxCap: Integer;
    (* ---- end hifx16 ---- *)
    (* ---- compose2 ---- the object drawn as if in Normal mode (its
       backdrop-less half of a special fill, ImgChanBlend), or -1 *)
    NormalK: Integer;
    (* ---- end compose2 ---- *)
    LabBuf: Boolean; (* lab12: the buffers hold Lab (ImgLabStore) *)
    LabFx: TLabFxSet; (* lab14: effects prepared in Lab (ImgLabFx), or nil *)
    (* ---- comp16 ---- the deep knockout backdrop as a buffer (or nil), as
       in ImgLayers: the clipping base for its clipped layers *)
    KoDp: TRaster16;
    KoDpL, KoDpT: Integer;
    (* ---- end comp16 ---- *)
  end;
  PCtx = ^TCtx;

  (* object pixels: Hi checked against the 8-bit proxy P8 *)
  TSrc = record
    Hi: TRaster16;
    P8: TRaster;
    L, T, W, H: Integer;
  end;

var
  GT8: array[0..65535] of Byte;   (* hiperf: To8 *)

procedure RenderLevel(const C: TCtx; First, Last, Depth: Integer; Buf: TRaster16); forward;
procedure DrawUnit(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster16); forward;

(* ---------- sources ---------- *)

function ObjSrc(O: TImgObject): TSrc;
begin
  Result.P8 := O.Raster;
  Result.Hi := ObjHi(O);
  if (Result.Hi <> nil) and ((Result.Hi.Width <> O.Raster.Width) or
    (Result.Hi.Height <> O.Raster.Height)) then Result.Hi := nil;
  Result.L := O.Left;
  Result.T := O.Top;
  Result.W := O.Raster.Width;
  Result.H := O.Raster.Height;
end;

function BufSrc(B: TRaster16; L, T: Integer): TSrc;
begin
  Result.P8 := nil;
  Result.Hi := B;
  Result.L := L;
  Result.T := T;
  Result.W := B.Width;
  Result.H := B.Height;
end;

(* source row: N pixels from source (SX, SY) into Row *)
procedure SrcRow(const S: TSrc; SX, SY, N: Integer; var Row: TPx16Arr);
var
  I: Integer;
  H: PPixel16;
  P: PPixel;
begin
  if Length(Row) < N then SetLength(Row, N);
  if S.P8 = nil then
  begin
    if N > 0 then Move(S.Hi.PixelPtr(SX, SY)^, Row[0], N * SizeOf(TPixel16));
    Exit;
  end;
  P := S.P8.PixelPtr(SX, SY);
  if S.Hi = nil then
  begin
    for I := 0 to N - 1 do
    begin
      Row[I].B := P^.B * 257;
      Row[I].G := P^.G * 257;
      Row[I].R := P^.R * 257;
      Row[I].A := P^.A * 257;
      Inc(P);
    end;
    Exit;
  end;
  H := S.Hi.PixelPtr(SX, SY);
  for I := 0 to N - 1 do
  begin
    if (GT8[H^.R] = P^.R) and (GT8[H^.G] = P^.G) and (GT8[H^.B] = P^.B) and (GT8[H^.A] = P^.A) then
      Row[I] := H^
    else
    begin
      Row[I].B := P^.B * 257;
      Row[I].G := P^.G * 257;
      Row[I].R := P^.R * 257;
      Row[I].A := P^.A * 257;
    end;
    Inc(H);
    Inc(P);
  end;
end;

(* mask values of N pixels from document (X0, Y) of a mask raster at
   L, T (Def outside it), as TLayerMask.ValueAt / TAdjustmentObject.MaskAt *)
procedure MaskRow(MR: TRaster; L, T: Integer; Def: Byte; X0, Y, N: Integer; var Row: TByteArr);
var
  I, MX, MY, A, B: Integer;
  P: PPixel;
begin
  if Length(Row) < N then SetLength(Row, N);
  MY := Y - T;
  if (MY < 0) or (MY >= MR.Height) then
  begin
    if N > 0 then FillChar(Row[0], N, Def);
    Exit;
  end;
  MX := X0 - L;
  A := 0;
  if MX < 0 then A := Min(N, -MX);
  B := Max(A, Min(N, MR.Width - MX));
  if A > 0 then FillChar(Row[0], A, Def);
  if B < N then FillChar(Row[B], N - B, Def);
  if B > A then
  begin
    P := MR.PixelPtr(MX + A, MY);
    for I := A to B - 1 do
    begin
      Row[I] := (((P^.R * 77 + P^.G * 150 + P^.B * 29) shr 8) * P^.A + 127) div 255;
      Inc(P);
    end;
  end;
end;

(* Cov16(Opacity, 0..255) *)
procedure CovTable(Opacity: Integer; var T: TIntRow);
var
  M: Integer;
begin
  SetLength(T, 256);
  for M := 0 to 255 do T[M] := (Opacity * M * 65535 + 32512) div 65025;
end;

(* ---------- pixel mixing ---------- *)

function Cov16(Opacity, M: Integer): Integer; inline;
begin
  Result := (Opacity * M * 65535 + 32512) div 65025;
end;

procedure GammaMix16(var Dst: TPixel16; const Src: TPixel16; Cov: Integer; G: Single);
var
  WS, WD, WO: Double;

  function Ch(D, S: Word): Word;
  begin
    Ch := ClampD65535(65535 * Power((Power(S / 65535, G) * WS + Power(D / 65535, G) * WD) / WO, 1 / G));
  end;

begin
  WS := Src.A / 65535 * (Cov / 65535);
  if WS <= 0 then Exit;
  if (WS >= 1) or (Dst.A = 0) then
  begin
    BlendPixel16(Dst, Src, bmNormal, Cov);
    Exit;
  end;
  WD := Dst.A / 65535 * (1 - WS);
  WO := WS + WD;
  Dst.R := Ch(Dst.R, Src.R);
  Dst.G := Ch(Dst.G, Src.G);
  Dst.B := Ch(Dst.B, Src.B);
  Dst.A := ClampD65535(WO * 65535);
end;

(* ---- comp15 ---- Photoshop's "16-bit" values are 15-bit, 0..32768
   (v16 = round(v15 * 65535 / 32768)): every merged value of the 16-bit
   psd-tools files lies on that grid *)

type
  T15Lut = array[0..65535] of Word;

var
  G15: T15Lut; (* built at initialization: read-only while rendering *)

procedure Build15;
var
  V: Integer;
begin
  for V := 0 to 65535 do G15[V] := (V * 65536 + 65535) div 131070;
end;

function To15(V: Integer): Integer; inline;
begin
  To15 := G15[V];
end;

function From15(V: Integer): Word; inline;
begin
  From15 := (V * 65535 + 16384) shr 15;
end;

function Snap15(V: Integer): Word;
begin
  Snap15 := From15(G15[V]);
end;

(* V / 32768 rounded half away from zero *)
function RShift15(V: Int64): Integer; inline;
begin
  if V >= 0 then RShift15 := (V + 16384) shr 15
  else RShift15 := -((-V + 16384) shr 15);
end;

(* the mix in 15-bit integers: alpha SA + round(DA * (1 - SA)),
   premultiplied colour rounded once per step (as the 8-bit rule in
   ImgComp15), the blend function computed at 16 bits and taken to 15 *)
procedure Mix15(var D: TPixel16; const S: TPixel16; Mode: TBlendMode; Cov: Integer);
var
  SA, DA, OA, I, T: Integer;
  K: TPixel16;
  SC, DC: array[0..2] of Integer;
  P: Integer;
begin
  SA := (To15(S.A) * To15(Cov) + 16384) shr 15;
  if SA = 0 then Exit;
  DA := To15(D.A);
  if DA = 0 then
  begin
    D.R := From15(To15(S.R)); D.G := From15(To15(S.G)); D.B := From15(To15(S.B)); D.A := From15(SA);
    Exit;
  end;
  if (Mode = bmNormal) or (Mode = bmPassThrough) then
  begin
    SC[0] := To15(S.R); SC[1] := To15(S.G); SC[2] := To15(S.B);
  end
  else
  begin
    (* the kernel at 16 bits, as an opaque pair *)
    K := D; K.A := 65535;
    BlendPixel16(K, MakePixel16(S.R, S.G, S.B, 65535), Mode, 65535);
    SC[0] := To15(K.R); SC[1] := To15(K.G); SC[2] := To15(K.B);
    if DA < 32768 then
    begin
      (* the kernel only where there is a backdrop: rounded half away *)
      T := To15(S.R); SC[0] := T + RShift15(Int64(SC[0] - T) * DA);
      T := To15(S.G); SC[1] := T + RShift15(Int64(SC[1] - T) * DA);
      T := To15(S.B); SC[2] := T + RShift15(Int64(SC[2] - T) * DA);
    end;
  end;
  DC[0] := To15(D.R); DC[1] := To15(D.G); DC[2] := To15(D.B);
  if DA = 32768 then
  begin
    D.R := From15((SC[0] * SA + DC[0] * (32768 - SA) + 16384) shr 15);
    D.G := From15((SC[1] * SA + DC[1] * (32768 - SA) + 16384) shr 15);
    D.B := From15((SC[2] * SA + DC[2] * (32768 - SA) + 16384) shr 15);
    D.A := 65535;
    Exit;
  end;
  OA := SA + (DA * (32768 - SA) + 16384) shr 15;
  for I := 0 to 2 do
  begin
    P := (DC[I] * DA + 16384) shr 15;
    P := (SC[I] * SA + P * (32768 - SA) + 16384) shr 15;
    P := (Cardinal(P) shl 16 + Cardinal(OA)) div Cardinal(2 * OA);
    if P > 32768 then P := 32768;
    DC[I] := P;
  end;
  D.R := From15(DC[0]); D.G := From15(DC[1]); D.B := From15(DC[2]); D.A := From15(OA);
end;
(* ---- end comp15 ---- *)

procedure MixAt(const C: TCtx; var D: TPixel16; const S: TPixel16; Mode: TBlendMode;
  Cov, X, Y, Special: Integer; Gamma: Single; Ws: TWsBlender = nil);
var
  P: TPixel16;
begin
  case Special of
    1: GammaMix16(D, S, Cov, Gamma);
    2: PsdLabMix16(D.R, D.G, D.B, D.A, S.R, S.G, S.B, S.A, Cov);
    3: if C.WsFill.Use then (* blendopt *)
         WsFillBlend16(Ws, C.WsFill, D.R, D.G, D.B, D.A, S.R, S.G, S.B, S.A, Mode, Cov)
       else Ws.Blend16(D.R, D.G, D.B, D.A, S.R, S.G, S.B, S.A, Mode, Cov); (* labmix *)
  else
    if Mode = bmDissolve then
    begin
      if not DissolveKeep16(X, Y, (Int64(S.A) * Cov + 32767) div 65535) then Exit;
      P := S;
      P.A := 65535;
      BlendPixel16(D, P, bmNormal, 65535);
    end
    else
    begin
      (* ---- comp15 ---- Photoshop's 16-bit mixes are 15-bit (0..32768) *)
      if C.Doc.LinearBlend then BlendPixel16(D, S, Mode, Cov)
      else Mix15(D, S, Mode, Cov);
      (* ---- end comp15 ---- *)
    end;
  end;
end;

function MaskOn(O: TImgObject): TLayerMask;
begin
  Result := O.LayerMask;
  if (Result <> nil) and not Result.Enabled then Result := nil;
  if (Result <> nil) and O.IsAdjustment then Result := nil;
  if Result <> nil then Result.SyncToOwner(O);
  (* ---- vecshape ---- the vector mask multiplies in *)
  if O.VecShape <> nil then Result := VecMaskOn(O, Result);
  (* ---- end vecshape ---- *)
  Result := MaskFxOn(O, Result); (* maskfeather: density and feather *)
end;

function ObjGamma(const C: TCtx; O: TImgObject): Single;
begin
  Result := 0;
  if O.TextGammaBlend and (C.Doc.TextGamma > 0) then Result := C.Doc.TextGamma;
end;

(* blends the source onto Buf (Buf covers C.CR) *)
procedure BlendLayer(const C: TCtx; Buf: TRaster16; const Src: TSrc; Mode: TBlendMode;
  Opacity: Byte; M: TLayerMask; Gamma: Single = 0);
var
  R: TIntRect;
  X, Y, N, Cov, Special, Op: Integer;
  S: PPixel16;
  D: PPixel16;
  Row: TPx16Arr;
  MV: TByteArr;
  CT: TIntRow;
  Plain: Boolean;
  Ws: TWsBlender; (* labmix *)
begin
  if Opacity = 0 then Exit;
  Special := 0;
  if (Mode = bmNormal) or (Mode = bmPassThrough) then
  begin
    if (Gamma > 0) and (Abs(Gamma - 1) > 0.001) then Special := 1
    else if C.Doc.LabBlend then Special := 2;
  end;
  (* ---- labmix ---- the document's working space (ImgWorkSpace) *)
  Ws := nil;
  if Special = 0 then
  begin
    Ws := WsBlenderFor(C.Doc, Mode);
    if Ws <> nil then Special := 3;
  end;
  (* ---- end labmix ---- *)
  R := IntersectIntRect(C.CR, IntRect(Src.L, Src.T, Src.L + Src.W, Src.T + Src.H));
  if RectIsEmpty(R) then Exit;
  N := RectWidth(R);
  Op := Opacity * 257;
  if M <> nil then CovTable(Opacity, CT);
  (* an opaque source pixel at full coverage replaces the backdrop *)
  Plain := (Special = 0) and ((Mode = bmNormal) or (Mode = bmPassThrough));
  Row := nil;
  MV := nil;
  for Y := R.Top to R.Bottom - 1 do
  begin
    D := Buf.PixelPtr(R.Left - C.CR.Left, Y - C.CR.Top);
    if Src.P8 = nil then S := Src.Hi.PixelPtr(R.Left - Src.L, Y - Src.T)
    else
    begin
      SrcRow(Src, R.Left - Src.L, Y - Src.T, N, Row);
      S := @Row[0];
    end;
    if M <> nil then MaskRow(M.Raster, M.Left, M.Top, M.DefaultColor, R.Left, Y, N, MV);
    for X := 0 to N - 1 do
    begin
      if S^.A <> 0 then
      begin
        if M = nil then Cov := Op
        else Cov := CT[MV[X]];
        if Cov > 0 then
        begin
          if Plain and (Cov = 65535) and (S^.A = 65535) then D^ := S^
          else MixAt(C, D^, S^, Mode, Cov, R.Left + X, Y, Special, Gamma, Ws);
        end;
      end;
      Inc(D);
      Inc(S);
    end;
  end;
end;

(* Buf := Buf mixed with T by the group's opacity and mask (premultiplied) *)
procedure MixPassThrough(const C: TCtx; Buf, T: TRaster16; Opacity: Byte; M: TLayerMask);
var
  X, Y, K: Integer;
  B, P: PPixel16;
  Mf, Wb, Wt: Double;
  MV: TByteArr;
  CT: TIntRow;
  Ws: TWsBlender; (* labmix *)
begin
  if (Opacity = 255) and (M = nil) then
  begin
    Buf.Assign(T);
    Exit;
  end;
  MV := nil;
  if M <> nil then CovTable(Opacity, CT);
  (* ---- labmix ---- mixed in the document's working space *)
  Ws := WsMixerFor(C.Doc);
  if Ws <> nil then
  begin
    for Y := 0 to Buf.Height - 1 do
    begin
      B := Buf.PixelPtr(0, Y);
      P := T.PixelPtr(0, Y);
      for X := 0 to Buf.Width - 1 do
      begin
        if M = nil then K := Opacity * 257
        else K := Cov16(Opacity, M.ValueAt(X + C.CR.Left, Y + C.CR.Top));
        Ws.Mix16(B^.R, B^.G, B^.B, B^.A, P^.R, P^.G, P^.B, P^.A, K / 65535);
        Inc(B);
        Inc(P);
      end;
    end;
    Exit;
  end;
  (* ---- end labmix ---- *)
  for Y := 0 to Buf.Height - 1 do
  begin
    B := Buf.PixelPtr(0, Y);
    P := T.PixelPtr(0, Y);
    if M <> nil then MaskRow(M.Raster, M.Left, M.Top, M.DefaultColor, C.CR.Left, Y + C.CR.Top, Buf.Width, MV);
    for X := 0 to Buf.Width - 1 do
    begin
      if M = nil then K := Opacity * 257
      else K := CT[MV[X]];
      if K = 65535 then B^ := P^
      else if K > 0 then
      begin
        Mf := K / 65535;
        Wb := B^.A * (1 - Mf);
        Wt := P^.A * Mf;
        if Wb + Wt > 0 then
        begin
          B^.R := ClampD65535((B^.R * Wb + P^.R * Wt) / (Wb + Wt));
          B^.G := ClampD65535((B^.G * Wb + P^.G * Wt) / (Wb + Wt));
          B^.B := ClampD65535((B^.B * Wb + P^.B * Wt) / (Wb + Wt));
        end;
        B^.A := ClampD65535(Wb + Wt);
      end;
      Inc(B);
      Inc(P);
    end;
  end;
end;

function NewBuf(const C: TCtx): TRaster16;
begin
  Result := TRaster16.Create(RectWidth(C.CR), RectHeight(C.CR));
end;

(* the base's own colour and alpha, isolated, in a buffer *)
function UnitLayer(const C: TCtx; S, K: Integer): TRaster16;
var
  O: TImgObject;
  Src: TSrc;
  R: TIntRect;
  Y: Integer;
  Row: TPx16Arr;
begin
  O := C.Doc[K];
  Result := NewBuf(C);
  if O.IsGroup then
    RenderLevel(C, S, K - 1, O.Depth + 1, Result)
  else
  begin
    Src := ObjSrc(O);
    R := IntersectIntRect(C.CR, IntRect(Src.L, Src.T, Src.L + Src.W, Src.T + Src.H));
    if RectIsEmpty(R) then Exit;
    Row := nil;
    for Y := R.Top to R.Bottom - 1 do
    begin
      SrcRow(Src, R.Left - Src.L, Y - Src.T, RectWidth(R), Row);
      Move(Row[0], Result.PixelPtr(R.Left - C.CR.Left, Y - C.CR.Top)^, RectWidth(R) * SizeOf(TPixel16));
    end;
  end;
end;

(* ---------- adjustment layers at 16 bits ---------- *)

procedure PosterizeLut(Levels: Integer; var L: THiLut);
var
  I, N: Integer;
begin
  (* Photoshop at 16 bits: Levels equal bands of 65536 values *)
  N := EnsureRange(Levels, 2, 255);
  SetLength(L, 65536);
  for I := 0 to 65535 do L[I] := Round(Min(N - 1, (Int64(I) * N) div 65536) * 65535 / (N - 1));
end;

procedure KernelThreshold(R: TRaster16; T: Integer);
var
  I, N: Integer;
  Q: PPixel16;
  V: Word;
begin
  (* Photoshop at 16 bits picks the same pixels as at 8 bits: the
     luminance of the colour rounded to 8 bits against the level *)
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if Luminance(Px16To8(Q^)) >= T then V := 65535 else V := 0;
    Q^.R := V;
    Q^.G := V;
    Q^.B := V;
    Inc(Q);
  end;
end;

(* adjmore: ImgExposure's formula (32-bit documents in linear light) *)
procedure ExposureLut(const P: TAdjustParams; var L: THiLut);
var
  I: Integer;
begin
  SetLength(L, 65536);
  for I := 0 to 65535 do
    if P.ExpGrey and not P.ExpLinear then (* greyadj: a greyscale document *)
      L[I] := ClampD65535(65535 * ExposureMapGrey(I / 65535, P.Exposure, P.ExpOffset, P.ExpGamma, P.ExpTrc))
    else
      L[I] := ClampD65535(65535 * ExposureMap(I / 65535, P.Exposure, P.ExpOffset, P.ExpGamma, P.ExpLinear));
end;

procedure BalanceLuts(const P: TAdjustParams; var LR, LG, LB: THiLut);
(* ---- comp12 ---- Photoshop's Color Balance (ImgColorBalancePs), without
   the 8-bit point rounding *)
var
  L: array[0..2] of THiLut;
  I, C: Integer;
  Rec: TCbRecord;
  B: TCbBalance;
begin
  for I := 0 to 2 do
    for C := 0 to 2 do B[I, C] := P.Balance[I][C];
  for C := 0 to 2 do
  begin
    SetLength(L[C], 65536);
    CbChannelRecord(B, P.BalancePreserveLum, C, Rec);
    for I := 0 to 65535 do
      L[C][I] := ClampD65535(CbTransfer(I / 257, Rec, False) * 257);
  end;
  LR := L[0];
  LG := L[1];
  LB := L[2];
end;
(* ---- end comp12 ---- *)

procedure KernelBalance(R: TRaster16; const P: TAdjustParams; const L: THiLuts);
var
  I, N: Integer;
  Q: PPixel16;
  T: TPixel16;
begin
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    T := Q^;
    T.R := L.R[Q^.R];
    T.G := L.G[Q^.G];
    T.B := L.B[Q^.B];
    (* comp12: Preserve Luminosity is in the tables (ImgColorBalancePs) *)
    Q^ := T;
    Inc(Q);
  end;
end;

function Lerp16(A, B: Word; T: Int64): Word; inline;
begin
  Result := A + ((Int64(B) - A) * T + 32767) div 65535;
end;

procedure KernelMixer(R: TRaster16; const P: TAdjustParams);
var
  I, N, C: Integer;
  Q: PPixel16;
  V: array[0..2] of Word;
  SR, SG, SB: Integer;
begin
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    SR := Q^.R; SG := Q^.G; SB := Q^.B;
    V[0] := 0;
    for C := 0 to 2 do
    begin
      if P.Monochrome and (C > 0) then V[C] := V[0]
      else
        V[C] := ClampD65535((P.Mixer[C][0] * SR + P.Mixer[C][1] * SG + P.Mixer[C][2] * SB +
          P.Mixer[C][3] * 65535.0) / 100);
    end;
    Q^.R := V[0];
    Q^.G := V[1];
    Q^.B := V[2];
    Inc(Q);
  end;
end;

procedure KernelPhotoFilter(R: TRaster16; const P: TAdjustParams);
(* ---- comp12 ---- Photoshop's Photo Filter (ImgPhotoFilter), unrounded *)
var
  I, N: Integer;
  Q: PPixel16;
  F: TPhotoFilterPs;
  VR, VG, VB: Double;
begin
  N := R.Width * R.Height;
  if N = 0 then Exit;
  PhotoFilterPrepare(F, P.PhotoColor.R, P.PhotoColor.G, P.PhotoColor.B, P.PhotoDensity, P.PhotoPreserveLum);
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    VR := Q^.R / 257;
    VG := Q^.G / 257;
    VB := Q^.B / 257;
    PhotoFilterPixel(F, False, VR, VG, VB);
    Q^.R := EnsureRange(Round(VR * 257), 0, 65535);
    Q^.G := EnsureRange(Round(VG * 257), 0, 65535);
    Q^.B := EnsureRange(Round(VB * 257), 0, 65535);
    Inc(Q);
  end;
end;
(* ---- end comp12 ---- *)

(* an ImgFilters effect at 16 bits (8 bits, widened, when it has no 16-bit
   version) *)
procedure KernelFilter(R: TRaster16; const Name: string; const FP: array of Single; const Color: TPixel);
var
  Idx: Integer;
  T: TRaster;
begin
  Idx := FindFilter(Name);
  if Idx < 0 then Exit;
  if HiApplyFilterRaster(Idx, R, nil, 0, 0, FP, Color) then Exit;
  T := TRaster.Create(0, 0);
  try
    Raster16ToRaster(R, T);
    ApplyFilter(Idx, T, nil, 0, 0, FP, Color, nil);
    RasterToRaster16(T, R);
  finally
    T.Free;
  end;
end;

function HasLutKind(K: TAdjustKind): Boolean;
begin
  Result := K in [akLevels, akCurves, akExposure, akColorBalance, akPosterize,
    akBrightContrast, (* curvesbc *)
    akHueSat, (* huesat: the master lightness table *)
    akGradientMap]; (* adjmore: luminance -> colour tables *)
end;

(* the tables of a Levels, Curves, Exposure, Color Balance or Posterize
   layer (Exposure and Posterize: the same table in R, G, B) *)
procedure BuildAdjustLuts(const P: TAdjustParams; out L: THiLuts);
var
  I: Integer;
begin
  case P.Kind of
    akLevels, akCurves:
      begin
        if P.Kind = akLevels then HiLevelsSetToLuts(P.Levels, L)
        else HiCurveSetToLuts(P.Curves, L);
      end;
    akExposure:
      begin
        ExposureLut(P, L.R);
        L.G := L.R;
        L.B := L.R;
      end;
    akPosterize:
      begin
        PosterizeLut(P.PosterizeLevels, L.R);
        L.G := L.R;
        L.B := L.R;
      end;
    akColorBalance: BalanceLuts(P, L.R, L.G, L.B);
    (* ---- curvesbc ---- Photoshop's Brightness/Contrast at every 16-bit
       value (legacy or modern form, ImgAdjustPs) *)
    akBrightContrast:
      begin
        SetLength(L.R, 65536);
        for I := 0 to 65535 do
          L.R[I] := ClampD65535(PsBCF(P.Brightness, P.Contrast, P.BcModern, I / 257) * 257);
        L.G := L.R;
        L.B := L.R;
      end;
    (* ---- end curvesbc ---- *)
    (* ---- huesat: Hue/Saturation's master lightness, the first step of
       ImgHueSat (colorize: not used) ---- *)
    akHueSat:
      begin
        SetLength(L.R, 65536);
        HueSatLightLut16(P.Lightness, L.R);
        L.G := L.R;
        L.B := L.R;
      end;
    (* ---- end huesat ---- *)
    (* ---- adjmore: the gradient map: luminance -> R, G, B (ImgGradMap) ---- *)
    akGradientMap:
      begin
        SetLength(L.R, 65536);
        SetLength(L.G, 65536);
        SetLength(L.B, 65536);
        GmBuildTables16(GmEffective(P.GradX, P.GradStart, P.GradEnd), P.GradReverse, L.R, L.G, L.B);
      end;
    (* ---- end adjmore ---- *)
  end;
  SetLength(L.A, 65536);
  for I := 0 to 65535 do L.A[I] := I;
end;

(* a key for the tables of P: equal keys, equal tables *)
function LutKey(const P: TAdjustParams): string;
var
  C: TToneChannel;
  I: Integer;
  B: AnsiString;
  GB: TBytes; (* adjmore *)

  procedure Add(const V; N: Integer);
  var
    K: Integer;
  begin
    K := Length(B);
    SetLength(B, K + N);
    Move(V, B[K + 1], N);
  end;

begin
  B := '';
  I := Ord(P.Kind);
  Add(I, SizeOf(I));
  case P.Kind of
    akLevels:
      for C := Low(TToneChannel) to High(TToneChannel) do
      begin
        Add(P.Levels[C].InBlack, SizeOf(Integer));
        Add(P.Levels[C].InWhite, SizeOf(Integer));
        Add(P.Levels[C].Gamma, SizeOf(Single));
        Add(P.Levels[C].OutBlack, SizeOf(Integer));
        Add(P.Levels[C].OutWhite, SizeOf(Integer));
      end;
    akCurves:
      for C := Low(TToneChannel) to High(TToneChannel) do
      begin
        I := Length(P.Curves.Points[C]);
        Add(I, SizeOf(I));
        for I := 0 to High(P.Curves.Points[C]) do
        begin
          Add(P.Curves.Points[C][I].X, SizeOf(Integer));
          Add(P.Curves.Points[C][I].Y, SizeOf(Integer));
        end;
      end;
    akExposure:
      begin
        Add(P.Exposure, SizeOf(Single));
        Add(P.ExpOffset, SizeOf(Single));
        Add(P.ExpGamma, SizeOf(Single));
        I := Ord(P.ExpLinear); (* adjmore *)
        Add(I, SizeOf(I));
        I := Ord(P.ExpGrey) + 2 * Length(P.ExpTrc); (* greyadj *)
        Add(I, SizeOf(I));
        if Length(P.ExpTrc) > 0 then Add(P.ExpTrc[0], Length(P.ExpTrc) * SizeOf(Word));
      end;
    akPosterize: Add(P.PosterizeLevels, SizeOf(Integer));
    akColorBalance: Add(P.Balance, SizeOf(P.Balance));
    (* ---- curvesbc ---- *)
    akBrightContrast:
      begin
        Add(P.Brightness, SizeOf(Integer));
        Add(P.Contrast, SizeOf(Integer));
        I := Ord(P.BcModern);
        Add(I, SizeOf(I));
      end;
    (* ---- end curvesbc ---- *)
    (* ---- huesat: the table depends on the master lightness only ---- *)
    akHueSat: Add(P.Lightness, SizeOf(Integer));
    (* ---- end huesat ---- *)
    (* ---- adjmore: the whole gradient (stops, method, noise...), its
       first / last colours and the reverse flag ---- *)
    akGradientMap:
      begin
        GB := GmToBytes(GmEffective(P.GradX, P.GradStart, P.GradEnd));
        I := Length(GB);
        Add(I, SizeOf(I));
        if I > 0 then Add(GB[0], I);
        I := Ord(P.GradReverse);
        Add(I, SizeOf(I));
      end;
    (* ---- end adjmore ---- *)
  end;
  Result := string(B);
end;

const
  LutCacheSize = 16;

var
  (* tables kept between renders (most recently built first) *)
  GLutKeys: array[0..LutCacheSize - 1] of string;
  GLuts: array[0..LutCacheSize - 1] of THiLuts;
  GLutLock: TMultiReadExclusiveWriteSynchronizer;

procedure CachedLuts(const P: TAdjustParams; out L: THiLuts);
var
  Key: string;
  I, J: Integer;
begin
  Key := LutKey(P);
  GLutLock.BeginRead;
  try
    for I := 0 to LutCacheSize - 1 do
      if (GLutKeys[I] <> '') and (GLutKeys[I] = Key) then
      begin
        L := GLuts[I];
        Exit;
      end;
  finally
    GLutLock.EndRead;
  end;
  BuildAdjustLuts(P, L);
  GLutLock.BeginWrite;
  try
    for J := LutCacheSize - 1 downto 1 do
    begin
      GLutKeys[J] := GLutKeys[J - 1];
      GLuts[J] := GLuts[J - 1];
    end;
    GLutKeys[0] := Key;
    GLuts[0] := L;
  finally
    GLutLock.EndWrite;
  end;
end;

procedure HiLayersFlushCaches;
var
  I: Integer;
begin
  GLutLock.BeginWrite;
  try
    for I := 0 to LutCacheSize - 1 do
    begin
      GLutKeys[I] := '';
      GLuts[I].R := nil;
      GLuts[I].G := nil;
      GLuts[I].B := nil;
      GLuts[I].A := nil;
    end;
  finally
    GLutLock.EndWrite;
  end;
end;

(* the tables of every visible table-driven adjustment, built before the
   bands start so that they find them *)
procedure PrepareLuts(Doc: TImgDocument);
var
  I: Integer;
  O: TImgObject;
  L: THiLuts;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    if O.Visible and (O is TAdjustmentObject) and (O.Opacity > 0) and
      HasLutKind(TAdjustmentObject(O).Kind) then
      CachedLuts(TAdjustmentObject(O).Params, L);
  end;
end;

procedure KernelLuts(R: TRaster16; const P: TAdjustParams);
var
  L: THiLuts;
begin
  CachedLuts(P, L);
  if P.Kind = akColorBalance then KernelBalance(R, P, L)
  else HiApplyLuts(R, nil, 0, 0, L);
end;

(* ---- huesat ---- Photoshop's Hue/Saturation (ImgHueSat); the master
   lightness table comes from CachedLuts *)
procedure KernelHueSat(R: TRaster16; const P: TAdjustParams);
var
  L: THiLuts;
begin
  L.R := nil;
  if not P.HueSatX.Colorize then CachedLuts(P, L);
  HueSatApply16(R.PixelPtr(0, 0), R.Width * R.Height, P.Hue, P.Saturation, P.Lightness, P.HueSatX, L.R);
end;
(* ---- end huesat ---- *)

(* ---- adjmore ---- the gradient map's tables come from CachedLuts *)
procedure KernelGradientMapLut(R: TRaster16; const P: TAdjustParams);
var
  L: THiLuts;
begin
  CachedLuts(P, L);
  if R.Width * R.Height > 0 then GmApply16(R.PixelPtr(0, 0), R.Width * R.Height, L.R, L.G, L.B);
end;
(* ---- end adjmore ---- *)

procedure AdjustKernel(A: TAdjustmentObject; R: TRaster16);
var
  P: TAdjustParams;
  MK: TMoreKind; (* smartadj *)
begin
  P := A.Params;
  (* ---- smartadj: Black & White, Selective Color, Vibrance, Color Lookup ---- *)
  if AdjustMoreKindOf(P.Kind, MK) then
  begin
    MoreApply16(MK, P.More, R);
    Exit;
  end;
  (* ---- end smartadj ---- *)
  case P.Kind of
    (* hiperf: the tables come from CachedLuts *)
    akLevels, akCurves: KernelLuts(R, P);
    akExposure: KernelLuts(R, P);
    akColorBalance: KernelLuts(R, P);
    akGradientMap: KernelGradientMapLut(R, P); (* adjmore: tables from CachedLuts *)
    akChannelMixer: KernelMixer(R, P);
    akPhotoFilter: KernelPhotoFilter(R, P);
    akPosterize: KernelLuts(R, P);
    akBrightContrast: KernelLuts(R, P); (* curvesbc: the tables come from CachedLuts *)
    akHueSat: KernelHueSat(R, P); (* huesat *)
    akInvert: KernelFilter(R, 'Invert', [0], P.FilterColor);
    akThreshold: KernelThreshold(R, Round(P.Threshold));
    akFilter:
      (* ---- adjmore: Shadows/Highlights at 16 bits with all its settings ---- *)
      if SameText(P.FilterName, ShFilterName) then
        ShApply16(R.PixelPtr(0, 0), R.Width, R.Height, ShWithFilterParams(P.ShX, P.FilterParams[0],
          P.FilterParams[1], P.FilterParams[2]))
      else
      (* ---- end adjmore ---- *)
      KernelFilter(R, P.FilterName, [P.FilterParams[0], P.FilterParams[1], P.FilterParams[2]],
        P.FilterColor);
  end;
end;

(* Buf (covers C.CR) := Buf mixed with the adjusted Adj (same size) by the
   adjustment's blend mode, mask and opacity *)
procedure BlendBack(const C: TCtx; A: TAdjustmentObject; Buf, Adj: TRaster16);
var
  X, Y, Cv, Op: Integer;
  D, S: PPixel16;
  Res, Bo, Bs: TPixel16;
  Normal: Boolean;
  Mode: TBlendMode;
  MV: TByteArr;
  CT: TIntRow;
begin
  Op := A.Opacity;
  if Op = 0 then Exit;
  Mode := A.BlendMode;
  Normal := (Mode = bmNormal) or (Mode = bmDissolve) or (Mode = bmPassThrough);
  CovTable(Op, CT);
  MV := nil;
  for Y := 0 to Buf.Height - 1 do
  begin
    D := Buf.PixelPtr(0, Y);
    S := Adj.PixelPtr(0, Y);
    (* hiperf: the mask row at once (TAdjustmentObject.MaskAt) *)
    MaskRow(A.MaskRaster, A.Left, A.Top, 255, C.CR.Left, Y + C.CR.Top, Buf.Width, MV); (* shapemask: MaskRaster *)
    for X := 0 to Buf.Width - 1 do
    begin
      Cv := CT[MV[X]];
      if Cv > 0 then
      begin
        Res := S^;
        if not Normal then
        begin
          Bo := D^;
          Bo.A := 65535;
          Bs := S^;
          Bs.A := 65535;
          BlendPixel16(Bo, Bs, Mode, 65535);
          Res.R := Bo.R;
          Res.G := Bo.G;
          Res.B := Bo.B;
        end;
        if Mode = bmDissolve then
        begin
          if DissolveKeep16(X + C.CR.Left, Y + C.CR.Top, Cv) then D^ := Res;
        end
        else if Cv = 65535 then D^ := Res
        else
        begin
          D^.R := Lerp16(D^.R, Res.R, Cv);
          D^.G := Lerp16(D^.G, Res.G, Cv);
          D^.B := Lerp16(D^.B, Res.B, Cv);
          D^.A := Lerp16(D^.A, Res.A, Cv);
        end;
      end;
      Inc(D);
      Inc(S);
    end;
  end;
end;

(* an adjustment applied to Buf; the layers clipped to it (NClips > 0)
   paint onto the adjusted colours taken as opaque *)
procedure ApplyAdjustment(const C: TCtx; A: TAdjustmentObject; Buf: TRaster16;
  const ClipS, ClipK: TIntArr; NClips: Integer);
var
  T: TRaster16;
  I, N: Integer;
  P, Q: PPixel16;
  NoClips: TIntArr;
begin
  if A.Opacity = 0 then Exit;
  (* ---- labmix ---- in the document's working space *)
  if (NClips = 0) and WsApplyAdjustment16(C.Doc, A, Buf, C.CR.Left, C.CR.Top) then Exit;
  (* ---- end labmix ---- *)
  T := Buf.Clone;
  try
    AdjustKernel(A, T);
    N := T.Width * T.Height;
    if (NClips > 0) and (N > 0) then
    begin
      P := T.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.A := 65535;
        Inc(P);
      end;
      NoClips := nil;
      for I := 0 to NClips - 1 do DrawUnit(C, ClipS[I], ClipK[I], NoClips, NoClips, 0, T);
      P := T.PixelPtr(0, 0);
      Q := Buf.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.A := Q^.A;
        Inc(P);
        Inc(Q);
      end;
    end;
    BlendBack(C, A, Buf, T);
  finally
    T.Free;
  end;
end;

(* ---------- units ---------- *)

(* ---- blendopt ---- Advanced Blending (ImgBlendOpts), as in ImgLayers *)
procedure InitKnock(var C: TCtx);
begin
  C.KoSh := nil;
  C.KoShL := 0;
  C.KoShT := 0;
  C.KoDeepObj := KnockBackground(C.Doc);
  C.KoShObj := C.KoDeepObj;
  C.WsFill.Use := False;
  C.FxPre := nil; (* hifx16 *)
  C.FxCap := -1; (* hifx16 *)
  C.NormalK := -1; (* compose2 *)
  C.LabBuf := False; (* lab12 *)
  C.LabFx := nil; (* lab14 *)
  C.KoDp := nil; (* comp16 *)
end;

function ChildCtx(const C: TCtx; S, K: Integer; Isolated: Boolean; Buf: TRaster16;
  out Own: TRaster16): TCtx;
begin
  Result := C;
  Own := nil;
  if not RangeHasKnockout(C.Doc, S, K - 1) then Exit;
  if Isolated then
  begin
    Result.KoSh := nil;
    Result.KoShObj := nil;
    Result.KoDeepObj := nil;
    Result.KoDp := nil; (* comp16 *)
  end
  else
  begin
    Own := Buf.Clone;
    Result.KoSh := Own;
    Result.KoShL := C.CR.Left;
    Result.KoShT := C.CR.Top;
    Result.KoShObj := nil;
  end;
end;

(* ---- comp16 ---- "Blend clipped layers as group" off *)
function ClipsBlendSeparately(O: TImgObject): Boolean;
begin
  Result := (ObjFx(O) <> nil) and ObjFx(O).ClipsOver and not O.IsAdjustment;
end;

(* the context for the layers ClipS..ClipK clipped to O (Seed: the base's
   colour taken as opaque, covering C.CR): with "Blend clipped layers as
   group" on their knockouts, shallow and deep, reveal the clipping base
   (Floor: a copy of Seed to free afterwards); see ImgLayers.ClipFloorCtx *)
function ClipFloorCtx(const C: TCtx; O: TImgObject; const ClipS, ClipK: TIntArr; NClips: Integer;
  Seed: TRaster16; out Floor: TRaster16): TCtx;
begin
  Result := C;
  Floor := nil;
  if (NClips = 0) or (Seed = nil) or ClipsBlendSeparately(O) or
    not RangeHasKnockout(C.Doc, ClipS[0], ClipK[NClips - 1]) then Exit;
  Floor := Seed.Clone;
  Result.KoSh := Floor;
  Result.KoShL := C.CR.Left;
  Result.KoShT := C.CR.Top;
  Result.KoShObj := nil;
  Result.KoDp := Floor;
  Result.KoDpL := C.CR.Left;
  Result.KoDpT := C.CR.Top;
  Result.KoDeepObj := nil;
end;
(* ---- end comp16 ---- *)

(* the source's pixels as one 16-bit raster (Owned: a new one) *)
function SrcRaster(const S: TSrc; out Owned: Boolean): TRaster16;
var
  Y: Integer;
  Row: TPx16Arr;
begin
  Owned := S.P8 <> nil;
  if not Owned then
  begin
    Result := S.Hi;
    Exit;
  end;
  Result := TRaster16.Create(S.W, S.H);
  Row := nil;
  for Y := 0 to S.H - 1 do
  begin
    SrcRow(S, 0, Y, S.W, Row);
    if S.W > 0 then Move(Row[0], Result.PixelPtr(0, Y)^, S.W * SizeOf(TPixel16));
  end;
end;

procedure DrawFilled(const C: TCtx; O: TImgObject; Buf: TRaster16; const Src: TSrc;
  Mode: TBlendMode; Opacity: Byte; M: TLayerMask; Gamma: Single);
var
  R, F: TRaster16;
  Owned: Boolean;
  Op: Byte;
  FC: TCtx;
begin
  FC := C;
  FC.WsFill := WsFillFor(C.Doc, O, Mode);
  if FC.WsFill.Use then
  begin
    BlendLayer(FC, Buf, Src, Mode, Opacity, M, Gamma);
    Exit;
  end;
  Op := Opacity;
  if (ObjFillOpacity(O) < 255) and FillIsSpecial(Mode) then
  begin
    R := SrcRaster(Src, Owned);
    F := nil;
    try
      F := FillSource16(O, R, Mode, Op);
      BlendLayer(C, Buf, BufSrc(F, Src.L, Src.T), Mode, Op, M, Gamma);
    finally
      if Owned then R.Free;
      F.Free;
    end;
    Exit;
  end;
  BlendLayer(C, Buf, Src, Mode, FillTimes(O, Op), M, Gamma);
end;

procedure DrawKnockout(const C: TCtx; O: TImgObject; Buf: TRaster16; const Src: TSrc;
  Mode: TBlendMode; Gamma: Single);
var
  X, R, F: TRaster16;
  Owned: Boolean;
  Op: Byte;
begin
  if Mode = bmPassThrough then Mode := bmNormal;
  X := NewBuf(C);
  R := SrcRaster(Src, Owned);
  F := nil;
  try
    if ObjKnockout(O) = KnockShallow then KnockBackdrop16(X, C.CR, C.KoSh, C.KoShL, C.KoShT, C.KoShObj)
    else KnockBackdrop16(X, C.CR, C.KoDp, C.KoDpL, C.KoDpT, C.KoDeepObj); (* comp16: KoDp *)
    Op := 255;
    F := FillSource16(O, R, Mode, Op);
    if F = nil then F := R.Clone;
    OpaqueRaster16(F);
    BlendLayer(C, X, BufSrc(F, Src.L, Src.T), Mode, Op, nil, Gamma);
    MixShape16(Buf, X, C.CR, R, Src.L, Src.T, O.Opacity, MaskOn(O));
  finally
    X.Free;
    if Owned then R.Free;
    F.Free;
  end;
end;

procedure DrawOwn(const C: TCtx; O: TImgObject; Buf: TRaster16; const Src: TSrc;
  Mode: TBlendMode; Gamma: Single);
begin
  if ObjKnockout(O) <> KnockNone then DrawKnockout(C, O, Buf, Src, Mode, Gamma)
  else DrawFilled(C, O, Buf, Src, Mode, O.Opacity, MaskOn(O), Gamma);
end;
(* ---- end blendopt ---- *)

(* ---- hifx16 ---- effects prepared before the bands (ImgFxPrep) *)

var
  GFxLock: TMultiReadExclusiveWriteSynchronizer;

(* the prepared effects of Doc[K] in a band, or nil *)
function FxEntry(const C: TCtx; K: Integer): TLayerFxPass;
begin
  Result := nil;
  if (C.FxPre <> nil) and (C.FxCap < 0) then Result := PFxJobs(C.FxPre)^.Items[K];
end;

(* True while the effects of O are being prepared *)
function FxCapturing(const C: TCtx; O: TImgObject): Boolean;
begin
  Result := (C.FxPre <> nil) and (C.FxCap >= 0) and (C.Doc[C.FxCap] = O);
end;

procedure FxStore(const C: TCtx; P: TLayerFxPass);
var
  Pr: PFxJobs;
begin
  Pr := PFxJobs(C.FxPre);
  Pr^.Items[C.FxCap].Free;
  Pr^.Items[C.FxCap] := P;
end;

(* an object with prepared effects: what goes below it, then its styled
   pixels, as BlendStyled *)
(* ---- comp13 ---- as ImgLayers.OuterAdd8 *)
function OuterAdd16(const C: TCtx; O: TImgObject; Buf, Snap: TRaster16; FX: TLayerFxPass;
  Mode: TBlendMode; Gamma: Single): Boolean;
var
  L, Old: TRaster16;
  X, Y: Integer;
  B, S, Q, D: PPixel16;
  K: Double;
begin
  Result := False;
  if (FX.Styled16 = nil) or FX.Separate or not LayerFxHasOuter(FX) then Exit;
  Result := True;
  L := Snap.Clone;
  Old := Buf.Clone;
  try
    BlendLayer(C, L, BufSrc(FX.Styled16, FX.OutL, FX.OutT), Mode, O.Opacity, MaskOn(O), Gamma);
    BlendLayer(C, Old, BufSrc(FX.Styled16, FX.OutL, FX.OutT), Mode, O.Opacity, MaskOn(O), Gamma);
    for Y := 0 to Buf.Height - 1 do
    begin
      B := Buf.PixelPtr(0, Y);
      S := Snap.PixelPtr(0, Y);
      Q := L.PixelPtr(0, Y);
      D := Old.PixelPtr(0, Y);
      for X := 0 to Buf.Width - 1 do
      begin
        if (S^.A = 65535) and (B^.A = 65535) and (Q^.A = 65535) then
        begin
          K := LayerFxPaintShare(FX, X + C.CR.Left, Y + C.CR.Top);
          B^.R := OuterAddChannel(S^.R, B^.R, Q^.R, K, 65535);
          B^.G := OuterAddChannel(S^.G, B^.G, Q^.G, K, 65535);
          B^.B := OuterAddChannel(S^.B, B^.B, Q^.B, K, 65535);
        end
        else
          B^ := D^;
        Inc(B);
        Inc(S);
        Inc(Q);
        Inc(D);
      end;
    end;
  finally
    L.Free;
    Old.Free;
  end;
end;
(* ---- end comp13 ---- *)

procedure BlendFromPass(const C: TCtx; O: TImgObject; Buf: TRaster16; Prep: TLayerFxPass;
  Mode: TBlendMode; Gamma: Single);
var
  FX: TLayerFxPass;
  Snap: TRaster16; (* comp13 *)
begin
  Snap := nil; (* comp13 *)
  if OuterAdditive(O, Mode) then Snap := Buf.Clone; (* comp13 *)
  FX := LayerFxApply16(Prep, Buf, C.CR);
  try
    if (Snap <> nil) and OuterAdd16(C, O, Buf, Snap, FX, Mode, Gamma) then (* comp13 *)
    else
    begin
    if FX.Styled16 <> nil then
      BlendLayer(C, Buf, BufSrc(FX.Styled16, FX.OutL, FX.OutT), Mode, O.Opacity, MaskOn(O), Gamma);
    LayerFxEnd16(FX, Buf, C.CR);
    end; (* comp13 *)
  finally
    FX.Free;
    Snap.Free; (* comp13 *)
  end;
end;
(* ---- end hifx16 ---- *)

(* ---- fxpsd ---- an object with layer effects (see ImgLayers) *)
procedure BlendStyled(const C: TCtx; O: TImgObject; Buf, Src: TRaster16; SrcL, SrcT: Integer;
  Mode: TBlendMode; Gamma: Single);
var
  FX: TLayerFxPass;
  Locked: Boolean; (* hifx16 *)
  Snap: TRaster16; (* comp13 *)
begin
  (* ---- hifx16 ---- preparing O: its effects from this content, no more *)
  if FxCapturing(C, O) then
  begin
    FxStore(C, LayerFxPrepare16(C.Doc, O, Src, SrcL, SrcT, MaskOn(O), Mode, O.Opacity,
      PFxJobs(C.FxPre)^.Limit));
    Exit;
  end;
  (* in a band without prepared effects (not expected): the render cache
     on the object is shared *)
  Locked := (C.FxPre <> nil) and (C.FxCap < 0);
  if Locked then
  begin
    GFxLock.BeginWrite;
    Inc(HiFxMisses);
  end;
  try
  (* ---- end hifx16 ---- *)
  Snap := nil; (* comp13 *)
  if OuterAdditive(O, Mode) then Snap := Buf.Clone; (* comp13 *)
  FX := LayerFxBegin16(C.Doc, O, Src, SrcL, SrcT, MaskOn(O), Mode, O.Opacity, Buf, C.CR);
  try
    if (Snap <> nil) and OuterAdd16(C, O, Buf, Snap, FX, Mode, Gamma) then (* comp13 *)
    else
    begin
    if FX.Styled16 <> nil then
      BlendLayer(C, Buf, BufSrc(FX.Styled16, FX.OutL, FX.OutT), Mode, O.Opacity, MaskOn(O), Gamma);
    LayerFxEnd16(FX, Buf, C.CR);
    end; (* comp13 *)
  finally
    FX.Free;
    Snap.Free; (* comp13 *)
  end;
  (* ---- hifx16 ---- *)
  finally
    if Locked then GFxLock.EndWrite;
  end;
  (* ---- end hifx16 ---- *)
end;

(* ---- compose2 ---- the blend mode Doc[K] is drawn with *)
function UnitMode(const C: TCtx; K: Integer): TBlendMode;
begin
  if C.NormalK = K then Result := bmNormal else Result := C.Doc[K].BlendMode;
end;
function ObjMode(const C: TCtx; O: TImgObject): TBlendMode;
begin
  if (C.NormalK >= 0) and (C.Doc[C.NormalK] = O) then Result := bmNormal else Result := O.BlendMode;
end;
(* ---- end compose2 ---- *)

procedure BlendStyledObj(const C: TCtx; O: TImgObject; Buf: TRaster16);
var
  Src: TSrc;
  T: TRaster16;
  I: Integer;
begin
  Src := ObjSrc(O);
  if Src.Hi <> nil then
    BlendStyled(C, O, Buf, Src.Hi, Src.L, Src.T, ObjMode(C, O), ObjGamma(C, O)) (* compose2 *)
  else
  begin
    T := TRaster16.Create(Src.W, Src.H);
    try
      for I := 0 to Src.W * Src.H - 1 do T.Data[I] := Px8To16(O.Raster.Data[I]);
      BlendStyled(C, O, Buf, T, Src.L, Src.T, ObjMode(C, O), ObjGamma(C, O)); (* compose2 *)
    finally
      T.Free;
    end;
  end;
end;
(* ---- end fxpsd ---- *)

(* ---- comp13 ---- as ImgLayers.DrawPassOuter8 *)
function PassOuterOnly(const C: TCtx; K: Integer): Boolean;
var
  O: TImgObject;
begin
  O := C.Doc[K];
  Result := (UnitMode(C, K) = bmPassThrough) and PassOuterGroup(C.Doc, K) and
    not FxCapturing(C, O);
end;

procedure DrawPassOuter16(const C: TCtx; S, K: Integer; Buf: TRaster16);
var
  O: TImgObject;
  GC: TCtx;
  T: TRaster16;
  Own: TRaster16;
  FX: TLayerFxPass;
  Locked: Boolean;
begin
  O := C.Doc[K];
  if FxEntry(C, K) <> nil then
    FX := LayerFxApply16(FxEntry(C, K), Buf, C.CR)
  else
  begin
    Locked := (C.FxPre <> nil) and (C.FxCap < 0);
    if Locked then
    begin
      GFxLock.BeginWrite;
      Inc(HiFxMisses);
    end;
    try
      GC := C;
      GC.CR := LayerFxGroupArea(C.Doc, S, K - 1, C.CR);
      T := NewBuf(GC);
      GC := ChildCtx(GC, S, K, True, T, Own);
      try
        RenderLevel(GC, S, K - 1, O.Depth + 1, T);
        FX := LayerFxBegin16(C.Doc, O, T, GC.CR.Left, GC.CR.Top, MaskOn(O), bmNormal, O.Opacity, Buf, C.CR);
      finally
        T.Free;
        Own.Free;
      end;
    finally
      if Locked then GFxLock.EndWrite;
    end;
  end;
  FX.Free;
  T := Buf.Clone;
  GC := ChildCtx(C, S, K, False, Buf, Own);
  try
    RenderLevel(GC, S, K - 1, O.Depth + 1, T);
    MixPassThrough(C, Buf, T, FillTimes(O, O.Opacity), MaskOn(O));
  finally
    T.Free;
    Own.Free;
  end;
end;
(* ---- end comp13 ---- *)

procedure DrawUnitBody(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster16);
var
  O: TImgObject;
  T, Seed, PT: TRaster16;
  I, N: Integer;
  Ai: Int64;
  Mode: TBlendMode;
  NoClips: TIntArr;
  P, Q, B: PPixel16;
  FX: TLayerFxPass; (* fxpsd *)
  GC: TCtx; (* fxpsd *)
  Own: TRaster16; (* blendopt *)
  SC: TCtx; (* comp16 *)
  Floor: TRaster16; (* comp16 *)
begin
  Floor := nil; (* comp16 *)
  O := C.Doc[K];
  if not O.Visible then Exit;
  NoClips := nil;
  if O.IsAdjustment and not O.IsGroup then
  begin
    if O is TAdjustmentObject then ApplyAdjustment(C, TAdjustmentObject(O), Buf, ClipS, ClipK, NClips);
    Exit;
  end;
  if NClips = 0 then
  begin
    if O.IsGroup then
    begin
      (* ---- comp13 ---- a Pass Through group with only outer effects is
         not isolated by them (ImgLayers.DrawPassOuter8) *)
      if PassOuterOnly(C, K) then
        DrawPassOuter16(C, S, K, Buf)
      else
      (* ---- end comp13 ---- *)
      (* ---- hifx16 ---- prepared before the bands *)
      if FxEntry(C, K) <> nil then
      begin
        Mode := UnitMode(C, K);
        if Mode = bmPassThrough then Mode := bmNormal;
        BlendFromPass(C, O, Buf, FxEntry(C, K), Mode, 0);
      end
      else
      (* ---- end hifx16 ---- *)
      (* ---- fxpsd ---- *)
      if LayerFxActive(O) then
      begin
        GC := C;
        GC.CR := LayerFxGroupArea(C.Doc, S, K - 1, C.CR);
        (* hifx16: being prepared: only where the layers leave pixels *)
        if FxCapturing(C, O) then GC.CR := FxContentArea(C.Doc, S, K - 1, GC.CR);
        T := NewBuf(GC);
        GC := ChildCtx(GC, S, K, True, T, Own); (* blendopt *)
        try
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          Mode := UnitMode(C, K);
          if Mode = bmPassThrough then Mode := bmNormal;
          BlendStyled(C, O, Buf, T, GC.CR.Left, GC.CR.Top, Mode, 0);
        finally
          T.Free;
          Own.Free; (* blendopt *)
        end;
      end
      else
      (* ---- end fxpsd ---- *)
      (* ---- blendopt ---- a group that knocks out: its composite *)
      if ObjKnockout(O) <> KnockNone then
      begin
        T := NewBuf(C);
        GC := ChildCtx(C, S, K, True, T, Own);
        try
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          DrawKnockout(C, O, Buf, BufSrc(T, C.CR.Left, C.CR.Top), UnitMode(C, K), 0);
        finally
          T.Free;
          Own.Free;
        end;
      end
      else
      (* ---- end blendopt ---- *)
      if (UnitMode(C, K) = bmPassThrough) and not PassFillIsolated(C.Doc, K) then (* compose32 *)
      begin
        T := Buf.Clone;
        GC := ChildCtx(C, S, K, False, Buf, Own); (* blendopt *)
        try
          if O.Artboard <> nil then ArtboardPaintBg16(O, T, C.CR.Left, C.CR.Top); (* shapemask *)
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          MixPassThrough(C, Buf, T, FillTimes(O, O.Opacity), MaskOn(O)); (* blendopt: fill *)
        finally
          T.Free;
          Own.Free; (* blendopt *)
        end;
      end
      else
      begin
        T := NewBuf(C);
        GC := ChildCtx(C, S, K, True, T, Own); (* blendopt *)
        try
          if O.Artboard <> nil then ArtboardPaintBg16(O, T, C.CR.Left, C.CR.Top); (* shapemask *)
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          (* blendopt: with its fill opacity *)
          DrawFilled(C, O, Buf, BufSrc(T, C.CR.Left, C.CR.Top), UnitMode(C, K), O.Opacity, MaskOn(O), 0);
        finally
          T.Free;
          Own.Free; (* blendopt *)
        end;
      end;
      FrameStroke16(O, Buf, C.CR.Left, C.CR.Top); (* frame12: a frame's stroke over the group *)
    end
    else
    (* ---- hifx16 ---- *)
    if FxEntry(C, K) <> nil then BlendFromPass(C, O, Buf, FxEntry(C, K), UnitMode(C, K), ObjGamma(C, O))
    else
    (* ---- end hifx16 ---- *)
    (* ---- fxpsd ---- *)
    if LayerFxActive(O) then BlendStyledObj(C, O, Buf)
    else
    (* ---- end fxpsd ---- *)
      DrawOwn(C, O, Buf, ObjSrc(O), UnitMode(C, K), ObjGamma(C, O)); (* blendopt: fill, knockout *)
    Exit;
  end;
  (* ---- blendopt ---- "Blend clipped layers as group" off (see ImgLayers) *)
  if ObjClipsSeparate(O) then
  begin
    T := UnitLayer(C, S, K);
    Seed := Buf.Clone;
    PT := T.Clone;
    try
      (* "Transparency shapes layer" off: the base keeps its transparency
         here and does not shape the result *)
      if GetBlendOptions(O).TransShapes then OpaqueRaster16(PT) else OpaqueRaster16(T);
      DrawFilled(C, O, Seed, BufSrc(PT, C.CR.Left, C.CR.Top), UnitMode(C, K), 255, nil, ObjGamma(C, O));
      for I := 0 to NClips - 1 do DrawUnit(C, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed);
      if Assigned(VecClipStroke16Hook) then VecClipStroke16Hook(O, Seed, T, C.CR.Left, C.CR.Top);
      MixShape16(Buf, Seed, C.CR, T, C.CR.Left, C.CR.Top, O.Opacity, MaskOn(O));
    finally
      T.Free;
      Seed.Free;
      PT.Free;
    end;
    Exit;
  end;
  (* ---- end blendopt ---- *)
  (* ---- hifx16 ---- a base whose effects go on the clipping group's
     composite, prepared before the bands *)
  if (FxEntry(C, K) <> nil) and not LayerFxClipsOver(O) then
  begin
    Mode := UnitMode(C, K);
    if Mode = bmPassThrough then Mode := bmNormal;
    BlendFromPass(C, O, Buf, FxEntry(C, K), Mode, ObjGamma(C, O));
    Exit;
  end;
  (* ---- end hifx16 ---- *)
  (* a clipping group: clips painted onto the base's colour taken as opaque *)
  (* ---- hifx16 ---- prepared: the base's styled pixels replace it below *)
  if FxEntry(C, K) <> nil then T := NewBuf(C) else
  (* ---- end hifx16 ---- *)
  T := UnitLayer(C, S, K);
  Seed := nil;
  FX := nil; (* fxpsd *)
  try
    (* ---- fxpsd ---- see ImgLayers *)
    if LayerFxClipsOver(O) then
    begin
      Mode := UnitMode(C, K);
      if Mode = bmPassThrough then Mode := bmNormal;
      (* ---- hifx16 ---- *)
      if FxEntry(C, K) <> nil then FX := LayerFxApply16(FxEntry(C, K), Buf, C.CR)
      else if FxCapturing(C, O) then
      begin
        FxStore(C, LayerFxPrepare16(C.Doc, O, T, C.CR.Left, C.CR.Top, MaskOn(O), Mode, O.Opacity,
          PFxJobs(C.FxPre)^.Limit, True)); (* comp12: True, LayerFxOverClips16 *)
        Exit;
      end
      else
      begin
        if (C.FxPre <> nil) and (C.FxCap < 0) then
        begin
          GFxLock.BeginWrite;
          Inc(HiFxMisses);
          GFxLock.EndWrite;
        end;
      (* ---- end hifx16 ---- *)
      FX := LayerFxBegin16(C.Doc, O, T, C.CR.Left, C.CR.Top, MaskOn(O), Mode, O.Opacity, Buf, C.CR, True); (* comp12 *)
      end; (* hifx16 *)
      if Length(T.Data) > 0 then FillChar(T.Data[0], Length(T.Data) * SizeOf(TPixel16), 0);
      if FX.Styled16 <> nil then
        T.CopyRect(FX.Styled16, FX.Styled16.BoundsRect, FX.OutL - C.CR.Left, FX.OutT - C.CR.Top);
      (* comp12: the clipped layers masked by the base's shape, not its Fill *)
      if (Mode = bmNormal) and not O.IsGroup and (FX.FoldFill > 0) then ClipFillPremix16(T, Buf, FX.FoldFill);
    end;
    (* ---- end fxpsd ---- *)
    Seed := T.Clone;
    N := Seed.Width * Seed.Height;
    (* a Pass Through group as the base: its composite over the backdrop,
       taken back out of the backdrop by the group's own coverage *)
    if O.IsGroup and (UnitMode(C, K) = bmPassThrough) and not PassFillIsolated(C.Doc, K) and (N > 0) then (* compose32 *)
    begin
      PT := Buf.Clone;
      try
        RenderLevel(C, S, K - 1, O.Depth + 1, PT);
        P := Seed.PixelPtr(0, 0);
        Q := PT.PixelPtr(0, 0);
        B := Buf.PixelPtr(0, 0);
        for I := 0 to N - 1 do
        begin
          if P^.A > 0 then
          begin
            Ai := P^.A;
            P^.R := EnsureRange((Int64(Q^.R) * Q^.A - Int64(B^.R) * B^.A * (65535 - Ai) div 65535) div Ai, 0, 65535);
            P^.G := EnsureRange((Int64(Q^.G) * Q^.A - Int64(B^.G) * B^.A * (65535 - Ai) div 65535) div Ai, 0, 65535);
            P^.B := EnsureRange((Int64(Q^.B) * Q^.A - Int64(B^.B) * B^.A * (65535 - Ai) div 65535) div Ai, 0, 65535);
          end;
          Inc(P);
          Inc(Q);
          Inc(B);
        end;
      finally
        PT.Free;
      end;
    end;
    if N > 0 then
    begin
      P := Seed.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.A := 65535;
        Inc(P);
      end;
    end;
    SC := ClipFloorCtx(C, O, ClipS, ClipK, NClips, Seed, Floor); (* comp16 *)
    for I := 0 to NClips - 1 do DrawUnit(SC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed); (* comp16: SC *)
    if FX <> nil then LayerFxOverClips16(FX, Seed, C.CR); (* comp12: the Inner Shadow over the clipped layers *)
    (* ---- vecshape ---- the base's own stroke over its clipped layers *)
    if Assigned(VecClipStroke16Hook) then VecClipStroke16Hook(O, Seed, T, C.CR.Left, C.CR.Top);
    (* ---- end vecshape ---- *)
    if N > 0 then
    begin
      P := Seed.PixelPtr(0, 0);
      Q := T.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.A := Q^.A;
        Inc(P);
        Inc(Q);
      end;
    end;
    Mode := UnitMode(C, K);
    if Mode = bmPassThrough then Mode := bmNormal;
    (* ---- fxpsd ---- see ImgLayers *)
    if FX <> nil then
    begin
      BlendLayer(C, Buf, BufSrc(Seed, C.CR.Left, C.CR.Top), Mode, O.Opacity, MaskOn(O), ObjGamma(C, O));
      LayerFxEnd16(FX, Buf, C.CR);
    end
    else if LayerFxActive(O) then BlendStyled(C, O, Buf, Seed, C.CR.Left, C.CR.Top, Mode, ObjGamma(C, O))
    else
    (* ---- end fxpsd ---- *)
    DrawOwn(C, O, Buf, BufSrc(Seed, C.CR.Left, C.CR.Top), Mode, ObjGamma(C, O)); (* blendopt *)
  finally
    T.Free;
    Seed.Free;
    FX.Free; (* fxpsd *)
    Floor.Free; (* comp16 *)
  end;
end;

(* ---- compose2 ---- a special-mode fill with layer effects over a
   backdrop that is not opaque (ImgChanBlend.FillSplitNeeded): drawn over
   the backdrop made opaque and over transparency (as Normal: the layer
   alone, its fill fading it), the two mixed by the backdrop's alpha *)
procedure DrawUnitSplit(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster16);
var
  Op, Tr: TRaster16;
  C2: TCtx;
begin
  if (Buf = nil) or not FillSplitNeeded(C.Doc[K]) or FxCapturing(C, C.Doc[K]) or
    not FillSplitBackdrop16(Buf) then
  begin
    DrawUnitBody(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  Op := Buf.Clone;
  Tr := nil;
  try
    FillSplitOpaque16(Op);
    DrawUnitBody(C, S, K, ClipS, ClipK, NClips, Op);
    Tr := TRaster16.Create(Buf.Width, Buf.Height);
    C2 := C;
    C2.NormalK := K;
    DrawUnitBody(C2, S, K, ClipS, ClipK, NClips, Tr);
    FillSplitMix16(C.Doc, Buf, Op, Tr);
  finally
    Op.Free;
    Tr.Free;
  end;
end;
(* ---- end compose2 ---- *)

(* ---- lab12 ---- a Lab document composited with Lab buffers
   (ImgLabStore), as in ImgLayers: Buf holds Lab *)
function LabPlainObj(const C: TCtx; K: Integer; O: TImgObject): Boolean;
begin
  Result := (FxEntry(C, K) = nil) and not FxCapturing(C, O) and not LayerFxActive(O) and
    (ObjKnockout(O) = KnockNone) and (ObjChanOff(O) = 0) and not FillSplitNeeded(O) and
    (ObjGamma(C, O) = 0) and (O.Artboard = nil) and
    ((ObjFillOpacity(O) >= 255) or not FillIsSpecial(UnitMode(C, K)));
end;

procedure LabDetour16(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster16);
var
  R, B0: TRaster16;
  C2: TCtx;
  Ko: TRaster16; (* lab14 *)
  KoD: TRaster16; (* comp16 *)
begin
  R := Buf.Clone;
  B0 := nil;
  Ko := nil; (* lab14 *)
  KoD := nil; (* comp16 *)
  try
    LabRasterToRgb16(R);
    B0 := R.Clone;
    C2 := C;
    C2.LabBuf := False;
    (* ---- lab14 ---- a shallow knockout's backdrop in RGB too *)
    if C.KoSh <> nil then
    begin
      Ko := C.KoSh.Clone;
      LabRasterToRgb16(Ko);
      C2.KoSh := Ko;
    end;
    (* ---- end lab14 ---- *)
    (* ---- comp16 ---- the clipping base's floor too *)
    if C.KoDp = C.KoSh then C2.KoDp := C2.KoSh
    else if C.KoDp <> nil then
    begin
      KoD := C.KoDp.Clone;
      LabRasterToRgb16(KoD);
      C2.KoDp := KoD;
    end;
    (* ---- end comp16 ---- *)
    DrawUnit(C2, S, K, ClipS, ClipK, NClips, R);
    LabWriteBack16(Buf, B0, R);
  finally
    R.Free;
    B0.Free;
    Ko.Free; (* lab14 *)
    KoD.Free; (* comp16 *)
  end;
end;

procedure SetAlpha16(T: TRaster16; From: TRaster16);
var
  I: Integer;
  P, Q: PPixel16;
begin
  if T.Width * T.Height = 0 then Exit;
  P := T.PixelPtr(0, 0);
  if From <> nil then Q := From.PixelPtr(0, 0) else Q := nil;
  for I := 0 to T.Width * T.Height - 1 do
  begin
    if Q = nil then P^.A := 65535
    else
    begin
      P^.A := Q^.A;
      Inc(Q);
    end;
    Inc(P);
  end;
end;

(* Src (Lab when SrcLab, else RGB) onto Buf *)
procedure LabBlend16(const C: TCtx; Buf: TRaster16; const Src: TSrc; SrcLab: Boolean;
  Mode: TBlendMode; Opacity: Byte; M: TLayerMask);
var
  R: TIntRect;
  X, Y, N, Cov: Integer;
  S, D: PPixel16;
  Row: TPx16Arr;
begin
  if Opacity = 0 then Exit;
  R := IntersectIntRect(C.CR, IntRect(Src.L, Src.T, Src.L + Src.W, Src.T + Src.H));
  if RectIsEmpty(R) then Exit;
  N := RectWidth(R);
  Row := nil;
  for Y := R.Top to R.Bottom - 1 do
  begin
    D := Buf.PixelPtr(R.Left - C.CR.Left, Y - C.CR.Top);
    if Src.P8 = nil then S := Src.Hi.PixelPtr(R.Left - Src.L, Y - Src.T)
    else
    begin
      SrcRow(Src, R.Left - Src.L, Y - Src.T, N, Row);
      S := @Row[0];
    end;
    for X := 0 to N - 1 do
    begin
      if S^.A <> 0 then
      begin
        if M = nil then Cov := Opacity * 257
        else Cov := Cov16(Opacity, M.ValueAt(R.Left + X, Y));
        if Cov > 0 then LabMixPixel16(D^, S^, SrcLab, Mode, Cov, R.Left + X, Y);
      end;
      Inc(D);
      Inc(S);
    end;
  end;
end;

(* ---- lab14 ---- layer effects and knockouts in Lab (ImgLabFx), as in
   ImgLayers *)
function UnitTopFrom(Doc: TImgDocument; I, Last, Depth: Integer): Integer; forward;

(* O's pixels as Lab (same size and place as its raster) *)
function LabObjCodes16(const C: TCtx; O: TImgObject): TRaster16;
var
  R: TRaster16;
  Owned: Boolean;
begin
  if LabPlaneSrc16(C.Doc, O) <> nil then Result := LabPlaneSrc16(C.Doc, O).Clone
  else
  begin
    R := SrcRaster(ObjSrc(O), Owned);
    if Owned then Result := R else Result := R.Clone;
    LabRasterFromRgb16(Result);
  end;
end;

function LabFxEligible(const C: TCtx; S, K, NClips: Integer): Boolean;
var
  O: TImgObject;
  Mode: TBlendMode;
begin
  O := C.Doc[K];
  Mode := UnitMode(C, K);
  Result := O.Visible and not O.IsAdjustment and LayerFxActive(O) and LabFxSupported(O) and
    ((ObjKnockout(O) = KnockNone) or (NClips = 0)) (* lab15 *) and (ObjChanOff(O) = 0) and not FillSplitNeeded(O) and
    (ObjGamma(C, O) = 0) and (O.Artboard = nil) and
    ((ObjFillOpacity(O) >= 255) or not FillIsSpecial(Mode)) and not OuterAdditive(O, Mode);
  if not Result then Exit;
  if O.IsGroup and (Mode = bmPassThrough) and PassOuterGroup(C.Doc, K) then Result := False;
  if (NClips > 0) and (ObjClipsSeparate(O) or LayerFxClipsOver(O) or (O.VecShape <> nil) or
    (O.IsGroup and (Mode = bmPassThrough))) then Result := False;
end;

procedure LabGroupIso16(const C: TCtx; S, K: Integer; T: TRaster16);
var
  GC: TCtx;
  Own: TRaster16;
begin
  GC := ChildCtx(C, S, K, True, T, Own);
  try
    RenderLevel(GC, S, K - 1, C.Doc[K].Depth + 1, T);
  finally
    Own.Free;
  end;
end;

(* the area the content of the unit of Doc[K] (first object S) is drawn
   over: the document and, within the effects' reach, its layers (a group)
   or itself *)
function LabFxArea(const C: TCtx; S, K: Integer): TIntRect;
var
  O: TImgObject;
  Whole: TIntRect;
  I: Integer;
begin
  O := C.Doc[K];
  Whole := IntRect(0, 0, C.Doc.Width, C.Doc.Height);
  if O.IsGroup then Result := LayerFxGroupArea(C.Doc, S, K - 1, Whole)
  else
  begin
    I := LayerFxReach(ObjFx(O));
    Result := UnionIntRect(Whole, IntersectIntRect(O.DocRect,
      IntRect(-I, -I, C.Doc.Width + I, C.Doc.Height + I)));
  end;
end;

function LabFxContent16(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; out L, T: Integer): TRaster16;
var
  O: TImgObject;
  GC: TCtx;
  B, Seed: TRaster16;
  I: Integer;
  NoClips: TIntArr;
  SC: TCtx; (* comp16 *)
  Floor: TRaster16; (* comp16 *)
begin
  O := C.Doc[K];
  NoClips := nil;
  if (NClips = 0) and not O.IsGroup then
  begin
    Result := LabObjCodes16(C, O);
    L := O.Left;
    T := O.Top;
    Exit;
  end;
  GC := C;
  GC.LabBuf := True;
  GC.FxPre := nil;
  GC.FxCap := -1;
  GC.Bounded := False;
  GC.CR := LabFxArea(C, S, K);
  B := NewBuf(GC);
  if O.IsGroup then LabGroupIso16(GC, S, K, B)
  else
  begin
    Seed := LabObjCodes16(C, O);
    try
      B.CopyRect(Seed, Seed.BoundsRect, O.Left - GC.CR.Left, O.Top - GC.CR.Top);
    finally
      Seed.Free;
    end;
  end;
  if NClips > 0 then
  begin
    Seed := B.Clone;
    try
      SetAlpha16(Seed, nil);
      SC := ClipFloorCtx(GC, O, ClipS, ClipK, NClips, Seed, Floor); (* comp16 *)
      try
        for I := 0 to NClips - 1 do DrawUnit(SC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed); (* comp16: SC *)
      finally
        Floor.Free; (* comp16 *)
      end;
      SetAlpha16(Seed, B);
    except
      Seed.Free;
      B.Free;
      raise;
    end;
    B.Free;
    B := Seed;
  end;
  Result := B;
  L := GC.CR.Left;
  T := GC.CR.Top;
end;

(* Lim: the area the passes must cover (the band's, or the content area
   of the unit with effects these are inside) *)
procedure LabFxWalk16(const C: TCtx; Fs: TLabFxSet; First, Last, Depth: Integer; const Lim: TIntRect);
var
  I, K, J, K2, N, CL, CT: Integer;
  ClipS, ClipK: TIntArr;
  O: TImgObject;
  Content: TRaster16;
  Mode: TBlendMode;
  Ok: Boolean;
  In_: TIntRect;
begin
  I := First;
  while I <= Last do
  begin
    K := UnitTopFrom(C.Doc, I, Last, Depth);
    N := 0;
    ClipS := nil;
    ClipK := nil;
    J := K + 1;
    while J <= Last do
    begin
      K2 := UnitTopFrom(C.Doc, J, Last, Depth);
      if not C.Doc[K2].Clipped then Break;
      SetLength(ClipS, N + 1);
      SetLength(ClipK, N + 1);
      ClipS[N] := J;
      ClipK[N] := K2;
      Inc(N);
      J := K2 + 1;
    end;
    O := C.Doc[K];
    Ok := LabFxEligible(C, I, K, N);
    if Ok then In_ := UnionIntRect(Lim, LabFxArea(C, I, K)) else In_ := Lim;
    if O.IsGroup and (I < K) then LabFxWalk16(C, Fs, I, K - 1, O.Depth + 1, In_);
    for K2 := 0 to N - 1 do LabFxWalk16(C, Fs, ClipS[K2], ClipK[K2], C.Doc[ClipK[K2]].Depth, In_);
    if Ok then
    begin
      Fs.Items[K].O0 := LabFxProxyObject(O, 0);
      if LabFxTwoPass(ObjFx(O)) then Fs.Items[K].O1 := LabFxProxyObject(O, 1);
      if Fs.Items[K].O0 <> nil then
      begin
        Mode := UnitMode(C, K);
        if Mode = bmPassThrough then Mode := bmNormal;
        Content := LabFxContent16(C, I, K, ClipS, ClipK, N, CL, CT);
        try
          Fs.Items[K].P0 := LayerFxPrepare16(C.Doc, Fs.Items[K].O0, Content, CL, CT, MaskOn(O), Mode,
            O.Opacity, Lim);
          if Fs.Items[K].O1 <> nil then
            Fs.Items[K].P1 := LayerFxPrepare16(C.Doc, Fs.Items[K].O1, Content, CL, CT, MaskOn(O), Mode,
              O.Opacity, Lim);
        finally
          Content.Free;
        end;
      end;
    end;
    I := J;
  end;
end;

function LabFxPrepare16(const C: TCtx; First, Last, Depth: Integer): TLabFxSet;
var
  I: Integer;
  Any: Boolean;
  CC: TCtx;
begin
  Result := nil;
  if not LabStoreFor(C.Doc) then Exit;
  Any := False;
  for I := First to Last do
    if C.Doc[I].Visible and LayerFxActive(C.Doc[I]) and LabFxSupported(C.Doc[I]) then Any := True;
  if not Any then Exit;
  Result := TLabFxSet.Create(C.Doc.Count);
  CC := C;
  CC.LabBuf := True;
  CC.LabFx := Result;
  LabFxWalk16(CC, Result, First, Last, Depth, C.CR);
end;

procedure LabKnockBackdrop16(const C: TCtx; X: TRaster16; Ko: TRaster16; KL, KT: Integer; Obj: TImgObject); forward; (* lab15 *)
(* ---- lab15 ---- a layer or group with effects that knocks out (as
   ImgCmykComp.FxKnockout, fitted there on a Photoshop-made CMYK file; NO
   PHOTOSHOP REFERENCE in Lab): once what goes below it is painted, its
   shape takes the knockout backdrop back by its opacity and mask, its
   styled pixels then go over that *)
procedure LabFxKnock16(const C: TCtx; S, K: Integer; Buf: TRaster16);
var
  O: TImgObject;
  X, T: TRaster16;
  SL, ST: Integer;
begin
  O := C.Doc[K];
  if ObjKnockout(O) = KnockNone then Exit;
  if O.IsGroup then
  begin
    T := NewBuf(C);
    LabGroupIso16(C, S, K, T);
    SL := C.CR.Left;
    ST := C.CR.Top;
  end
  else
  begin
    T := LabObjCodes16(C, O);
    SL := O.Left;
    ST := O.Top;
  end;
  X := NewBuf(C);
  try
    if ObjKnockout(O) = KnockShallow then LabKnockBackdrop16(C, X, C.KoSh, C.KoShL, C.KoShT, C.KoShObj)
    else LabKnockBackdrop16(C, X, C.KoDp, C.KoDpL, C.KoDpT, C.KoDeepObj); (* comp16: KoDp *)
    MixShape16(Buf, X, C.CR, T, SL, ST, O.Opacity, MaskOn(O));
  finally
    X.Free;
    T.Free;
  end;
end;
(* ---- end lab15 ---- *)

function LabFxDrawn16(const C: TCtx; S, K: Integer; Buf: TRaster16): Boolean; (* lab15: S *)
var
  O: TImgObject;
  E: TLabFxEntry;
  Mode: TBlendMode;
  A, B, St: TRaster16;
  FA, FB: TLayerFxPass;
begin
  Result := (C.LabFx <> nil) and C.LabFx.Has(K);
  if not Result then Exit;
  O := C.Doc[K];
  E := C.LabFx.Items[K];
  Mode := UnitMode(C, K);
  if Mode = bmPassThrough then Mode := bmNormal;
  if E.P1 = nil then
  begin
    FA := LayerFxApply16(E.P0, Buf, C.CR);
    try
      LabFxKnock16(C, S, K, Buf); (* lab15 *)
      if FA.Styled16 <> nil then
        LabBlend16(C, Buf, BufSrc(FA.Styled16, FA.OutL, FA.OutT), True, Mode, O.Opacity, MaskOn(O));
      LayerFxEnd16(FA, Buf, C.CR);
    finally
      FA.Free;
    end;
    Exit;
  end;
  A := Buf.Clone;
  B := Buf.Clone;
  FA := nil;
  FB := nil;
  try
    FA := LayerFxApply16(E.P0, A, C.CR);
    FB := LayerFxApply16(E.P1, B, C.CR);
    LabFxMerge16(Buf, A, B);
    LabFxKnock16(C, S, K, Buf); (* lab15 *)
    if (FA.Styled16 <> nil) and (FB.Styled16 <> nil) then
    begin
      St := LabFxStyled16(FA.Styled16, FB.Styled16);
      try
        LabBlend16(C, Buf, BufSrc(St, FA.OutL, FA.OutT), True, Mode, O.Opacity, MaskOn(O));
      finally
        St.Free;
      end;
    end;
    if FA.Separate or FB.Separate then
    begin
      A.Free;
      B.Free;
      A := Buf.Clone;
      B := Buf.Clone;
      LayerFxEnd16(FA, A, C.CR);
      LayerFxEnd16(FB, B, C.CR);
      LabFxMerge16(Buf, A, B);
    end;
  finally
    FA.Free;
    FB.Free;
    A.Free;
    B.Free;
  end;
end;

procedure LabKnockBackdrop16(const C: TCtx; X: TRaster16; Ko: TRaster16; KL, KT: Integer; Obj: TImgObject);
var
  T: TRaster16;
  Z: TPixel16;
begin
  if Ko <> nil then
  begin
    KnockBackdrop16(X, C.CR, Ko, KL, KT, nil);
    Exit;
  end;
  FillChar(Z, SizeOf(Z), 0);
  X.Clear(Z);
  if Obj = nil then Exit;
  T := LabObjCodes16(C, Obj);
  try
    X.CopyRect(T, T.BoundsRect, Obj.Left - C.CR.Left, Obj.Top - C.CR.Top);
  finally
    T.Free;
  end;
end;

procedure LabKnockout16(const C: TCtx; O: TImgObject; Buf, Src: TRaster16; SL, ST: Integer; Mode: TBlendMode);
var
  X, F: TRaster16;
begin
  if Mode = bmPassThrough then Mode := bmNormal;
  X := NewBuf(C);
  F := nil;
  try
    if ObjKnockout(O) = KnockShallow then LabKnockBackdrop16(C, X, C.KoSh, C.KoShL, C.KoShT, C.KoShObj)
    else LabKnockBackdrop16(C, X, C.KoDp, C.KoDpL, C.KoDpT, C.KoDeepObj); (* comp16: KoDp *)
    F := Src.Clone;
    OpaqueRaster16(F);
    LabBlend16(C, X, BufSrc(F, SL, ST), True, Mode, FillTimes(O, 255), nil);
    MixShape16(Buf, X, C.CR, Src, SL, ST, O.Opacity, MaskOn(O));
  finally
    X.Free;
    F.Free;
  end;
end;

function LabKnockDrawn16(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr; (* lab15: clips *)
  NClips: Integer; Buf: TRaster16): Boolean;
var
  O: TImgObject;
  Mode: TBlendMode;
  T: TRaster16;
  Seed, Own: TRaster16; (* lab15 *)
  I: Integer; (* lab15 *)
  NoClips: TIntArr; (* lab15 *)
  SC: TCtx; (* comp16 *)
  Floor: TRaster16; (* comp16 *)
begin
  Floor := nil; (* comp16 *)
  NoClips := nil; (* lab15 *)
  O := C.Doc[K];
  Mode := UnitMode(C, K);
  (* lab15: with clipped layers blended as a group too *)
  Result := ((NClips = 0) or not (ObjClipsSeparate(O) or (O.VecShape <> nil) or
    (O.IsGroup and (Mode = bmPassThrough)))) and (ObjKnockout(O) <> KnockNone) and not O.IsAdjustment and
    (FxEntry(C, K) = nil) and not FxCapturing(C, O) and not LayerFxActive(O) and
    (ObjChanOff(O) = 0) and not FillSplitNeeded(O) and (ObjGamma(C, O) = 0) and (O.Artboard = nil) and
    ((ObjFillOpacity(O) >= 255) or not FillIsSpecial(Mode));
  if not Result then Exit;
  (* ---- lab15 ---- clipped layers: the clipping group's composite
     (the base's alpha) knocks out, as DrawUnitBody's Seed in RGB *)
  if NClips > 0 then
  begin
    T := NewBuf(C);
    Seed := nil;
    try
      if O.IsGroup then LabGroupIso16(C, S, K, T)
      else
      begin
        Own := LabObjCodes16(C, O);
        try
          T.CopyRect(Own, Own.BoundsRect, O.Left - C.CR.Left, O.Top - C.CR.Top);
        finally
          Own.Free;
        end;
      end;
      Seed := T.Clone;
      SetAlpha16(Seed, nil);
      SC := ClipFloorCtx(C, O, ClipS, ClipK, NClips, Seed, Floor); (* comp16 *)
      for I := 0 to NClips - 1 do DrawUnit(SC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed); (* comp16: SC *)
      SetAlpha16(Seed, T);
      LabKnockout16(C, O, Buf, Seed, C.CR.Left, C.CR.Top, Mode);
    finally
      T.Free;
      Seed.Free;
      Floor.Free; (* comp16 *)
    end;
    Exit;
  end;
  (* ---- end lab15 ---- *)
  if O.IsGroup then
  begin
    T := NewBuf(C);
    try
      LabGroupIso16(C, S, K, T);
      LabKnockout16(C, O, Buf, T, C.CR.Left, C.CR.Top, Mode);
    finally
      T.Free;
    end;
  end
  else
  begin
    T := LabObjCodes16(C, O);
    try
      LabKnockout16(C, O, Buf, T, O.Left, O.Top, Mode);
    finally
      T.Free;
    end;
  end;
end;
(* ---- end lab14 ---- *)

procedure LabDrawUnit16(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster16);
var
  O: TImgObject;
  GC: TCtx; (* lab14 *)
  Own: TRaster16; (* lab14 *)
  T, Seed: TRaster16;
  Kn: Pointer;
  Mode: TBlendMode;
  I: Integer;
  NoClips: TIntArr;
  SC: TCtx; (* comp16 *)
  Floor: TRaster16; (* comp16 *)
begin
  Floor := nil; (* comp16 *)
  O := C.Doc[K];
  if not O.Visible then Exit;
  NoClips := nil;
  if O.IsAdjustment and not O.IsGroup then
  begin
    Kn := LabAdjustNew(C.Doc, O);
    if Kn = nil then
    begin
      LabDetour16(C, S, K, ClipS, ClipK, NClips, Buf);
      Exit;
    end;
    try
      if NClips = 0 then LabAdjust16(Kn, O, Buf, C.CR.Left, C.CR.Top)
      else if O.Opacity > 0 then
      begin
        T := Buf.Clone;
        try
          LabAdjustRaw16(Kn, T);
          SetAlpha16(T, nil);
          for I := 0 to NClips - 1 do DrawUnit(C, ClipS[I], ClipK[I], NoClips, NoClips, 0, T);
          SetAlpha16(T, Buf);
          LabAdjustBack16(O, Buf, T, C.CR.Left, C.CR.Top);
        finally
          T.Free;
        end;
      end;
    finally
      LabAdjustFree(Kn);
    end;
    Exit;
  end;
  Mode := UnitMode(C, K);
  (* ---- lab14 ---- effects and knockouts in Lab *)
  if LabFxDrawn16(C, S, K, Buf) then Exit; (* lab15: S *)
  if LabKnockDrawn16(C, S, K, ClipS, ClipK, NClips, Buf) then Exit; (* lab15: clips *)
  (* ---- end lab14 ---- *)
  if not LabPlainObj(C, K, O) or ((NClips > 0) and (ObjClipsSeparate(O) or
    (O.IsGroup and (Mode = bmPassThrough)) or (O.VecShape <> nil))) then
  begin
    LabDetour16(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  if NClips = 0 then
  begin
    (* ---- lab13 ---- the layer's own Lab values (ImgLabPlane) *)
    if not O.IsGroup and (LabPlaneSrc16(C.Doc, O) <> nil) then
      LabBlend16(C, Buf, BufSrc(LabPlaneSrc16(C.Doc, O), O.Left, O.Top), True, Mode, FillTimes(O, O.Opacity), MaskOn(O))
    else
    (* ---- end lab13 ---- *)
    if not O.IsGroup then
      LabBlend16(C, Buf, ObjSrc(O), False, Mode, FillTimes(O, O.Opacity), MaskOn(O))
    else if (Mode = bmPassThrough) and not PassFillIsolated(C.Doc, K) then
    begin
      T := Buf.Clone;
      GC := ChildCtx(C, S, K, False, Buf, Own); (* lab14: knockouts inside *)
      try
        RenderLevel(GC, S, K - 1, O.Depth + 1, T);
        LabMixPass16(Buf, T, C.CR, FillTimes(O, O.Opacity), MaskOn(O));
      finally
        T.Free;
        Own.Free; (* lab14 *)
      end;
    end
    else
    begin
      T := NewBuf(C);
      try
        LabGroupIso16(C, S, K, T); (* lab14: knockouts inside *)
        LabBlend16(C, Buf, BufSrc(T, C.CR.Left, C.CR.Top), True, Mode, FillTimes(O, O.Opacity), MaskOn(O));
      finally
        T.Free;
      end;
    end;
    Exit;
  end;
  if Mode = bmPassThrough then Mode := bmNormal;
  (* ---- lab13 ---- *)
  if not O.IsGroup and (LabPlaneSrc16(C.Doc, O) <> nil) then
  begin
    T := NewBuf(C);
    T.CopyRect(LabPlaneSrc16(C.Doc, O), LabPlaneSrc16(C.Doc, O).BoundsRect, O.Left - C.CR.Left, O.Top - C.CR.Top);
  end
  else
  (* ---- end lab13 ---- *)
  (* ---- lab14 ---- a group: knockouts inside reach no further *)
  if O.IsGroup then
  begin
    T := NewBuf(C);
    LabGroupIso16(C, S, K, T);
  end
  else
  (* ---- end lab14 ---- *)
  T := UnitLayer(C, S, K);
  Seed := nil;
  try
    if not O.IsGroup and (LabPlaneSrc16(C.Doc, O) = nil) then LabRasterFromRgb16(T); (* lab13: plane *)
    Seed := T.Clone;
    SetAlpha16(Seed, nil);
    SC := ClipFloorCtx(C, O, ClipS, ClipK, NClips, Seed, Floor); (* comp16 *)
    for I := 0 to NClips - 1 do DrawUnit(SC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed); (* comp16: SC *)
    SetAlpha16(Seed, T);
    LabBlend16(C, Buf, BufSrc(Seed, C.CR.Left, C.CR.Top), True, Mode, FillTimes(O, O.Opacity), MaskOn(O));
  finally
    T.Free;
    Seed.Free;
    Floor.Free; (* comp16 *)
  end;
end;
(* ---- end lab12 ---- *)

(* ---- compose2 ---- the channels the unit's top object leaves out of the
   blend (Advanced Blending's channel checkboxes, ImgChanBlend): drawn as
   usual, then taken back from the backdrop *)
procedure DrawUnit(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster16);
var
  Off: Cardinal;
  Snap: TRaster16;
begin
  (* ---- lab12 ---- *)
  if C.LabBuf and (Buf <> nil) then
  begin
    LabDrawUnit16(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  (* ---- end lab12 ---- *)
  Off := ObjChanOff(C.Doc[K]);
  if (Off = 0) or (Buf = nil) or not C.Doc[K].Visible or FxCapturing(C, C.Doc[K]) then
  begin
    DrawUnitSplit(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  Snap := Buf.Clone;
  try
    DrawUnitSplit(C, S, K, ClipS, ClipK, NClips, Buf);
    ChanRestore16(C.Doc, Buf, Snap, Off);
  finally
    Snap.Free;
  end;
end;
(* ---- end compose2 ---- *)

(* ---- hiperf: units drawn inside the bounds of their pixels ---- *)

(* the union of the visible layers (not groups, not adjustments) of
   Doc[First..Last] *)
function LayerBounds(Doc: TImgDocument; First, Last: Integer): TIntRect;
var
  I: Integer;
  O: TImgObject;
begin
  Result := IntRect(0, 0, 0, 0);
  for I := First to Last do
  begin
    O := Doc[I];
    if O.Visible and not O.IsGroup and not O.IsAdjustment and (O.Raster.Width > 0) and
      (O.Raster.Height > 0) then
    begin
      if RectIsEmpty(Result) then Result := O.DocRect
      else Result := UnionIntRect(Result, O.DocRect);
    end;
  end;
end;

function HasAdjustIn(Doc: TImgDocument; First, Last: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := First to Last do
    if Doc[I].Visible and Doc[I].IsAdjustment and not Doc[I].IsGroup then
    begin
      Result := True;
      Exit;
    end;
end;

(* ---- fxpsd ---- True when an object of Doc[First..Last] has effects
   (they reach past the pixels of their layer) *)
function FxIn(Doc: TImgDocument; First, Last: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := First to Last do
    if Doc[I].Visible and LayerFxActive(Doc[I]) then
    begin
      Result := True;
      Exit;
    end;
end;
(* ---- end fxpsd ---- *)


(* True when everything the unit changes in Buf lies inside UB: a
   clipping group (inside its base), an isolated group, a Pass Through
   group without adjustments (inside its layers) *)
function UnitBounds(const C: TCtx; S, K, NClips: Integer; out UB: TIntRect): Boolean;
var
  O: TImgObject;
  G: Integer; (* hifx16 *)
begin
  Result := False;
  UB := C.CR;
  if not C.Bounded or not HiLayersBounds then Exit;
  O := C.Doc[K];
  if O.IsAdjustment and not O.IsGroup then Exit;
  (* ---- hifx16 ---- effects reach past the layers: as far as they can
     (prepared before the bands; else over everything, as before) *)
  G := 0;
  if FxIn(C.Doc, S, K) then
  begin
    if C.FxPre = nil then Exit; (* fxpsd *)
    G := FxGrowIn(C.Doc, S, K);
    if G < 0 then Exit;
  end;
  (* ---- end hifx16 ---- *)
  if not O.IsGroup then
  begin
    if NClips = 0 then Exit; (* BlendLayer keeps to the layer already *)
    UB := O.DocRect;
  end
  else
  begin
    if (NClips = 0) and (O.BlendMode = bmPassThrough) and not PassFillIsolated(C.Doc, K) and (* compose32 *)
      HasAdjustIn(C.Doc, S, K - 1) then Exit;
    UB := LayerBounds(C.Doc, S, K - 1);
    (* ---- shapemask ---- an artboard paints its background over its
       rectangle (and keeps its layers inside it) *)
    if O.Artboard <> nil then UB := ArtRect(O);
    (* ---- end shapemask ---- *)
    UB := FrameBounds(O, UB); (* frame12: a frame's stroke *)
  end;
  if (G > 0) and not RectIsEmpty(UB) then (* hifx16 *)
    UB := IntRect(UB.Left - G, UB.Top - G, UB.Right + G, UB.Bottom + G);
  UB := IntersectIntRect(UB, C.CR);
  Result := True;
end;

procedure DrawUnitIn(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster16);
var
  UB: TIntRect;
  C2: TCtx;
  Sub: TRaster16;
  Y, W: Integer;
begin
  if not C.Doc[K].Visible then Exit;
  if not UnitBounds(C, S, K, NClips, UB) then
  begin
    DrawUnit(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  if RectIsEmpty(UB) then Exit;
  if (UB.Left = C.CR.Left) and (UB.Top = C.CR.Top) and (UB.Right = C.CR.Right) and
    (UB.Bottom = C.CR.Bottom) then
  begin
    DrawUnit(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  C2 := C;
  C2.CR := UB;
  W := RectWidth(UB);
  Sub := TRaster16.Create(W, RectHeight(UB));
  try
    for Y := 0 to Sub.Height - 1 do
      Move(Buf.PixelPtr(UB.Left - C.CR.Left, UB.Top - C.CR.Top + Y)^, Sub.PixelPtr(0, Y)^,
        W * SizeOf(TPixel16));
    DrawUnit(C2, S, K, ClipS, ClipK, NClips, Sub);
    for Y := 0 to Sub.Height - 1 do
      Move(Sub.PixelPtr(0, Y)^, Buf.PixelPtr(UB.Left - C.CR.Left, UB.Top - C.CR.Top + Y)^,
        W * SizeOf(TPixel16));
  finally
    Sub.Free;
  end;
end;

(* ---- end hiperf ---- *)

function UnitTopFrom(Doc: TImgDocument; I, Last, Depth: Integer): Integer;
begin
  Result := I;
  while (Result < Last) and (Doc[Result].Depth > Depth) do Inc(Result);
end;

procedure RenderLevel(const C: TCtx; First, Last, Depth: Integer; Buf: TRaster16);
var
  I, K, J, K2, N: Integer;
  ClipS, ClipK: TIntArr;
begin
  I := First;
  while I <= Last do
  begin
    K := UnitTopFrom(C.Doc, I, Last, Depth);
    N := 0;
    ClipS := nil;
    ClipK := nil;
    J := K + 1;
    while J <= Last do
    begin
      K2 := UnitTopFrom(C.Doc, J, Last, Depth);
      if not C.Doc[K2].Clipped then Break;
      SetLength(ClipS, N + 1);
      SetLength(ClipK, N + 1);
      ClipS[N] := J;
      ClipK[N] := K2;
      Inc(N);
      J := K2 + 1;
    end;
    DrawUnitIn(C, I, K, ClipS, ClipK, N, Buf); (* hiperf *)
    I := J;
  end;
end;


function NeedsWholeImage(Doc: TImgDocument): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and (Doc[I] is TAdjustmentObject) and
      not TAdjustmentObject(Doc[I]).Pointwise then
    begin
      Result := True;
      Exit;
    end;
  (* ---- compose2 ---- a special fill drawn in two halves (DrawUnitSplit):
     its effects are drawn live, not prepared *)
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and FillSplitNeeded(Doc[I]) and LayerFxActive(Doc[I]) then
    begin
      Result := True;
      Exit;
    end;
  (* ---- end compose2 ---- *)
  (* ---- fxpsd ---- see ImgLayers *)
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and LayerFxActive(Doc[I]) and
      (Doc[I].IsGroup or ((I + 1 < Doc.Count) and Doc[I + 1].Clipped) or
      (HiFxPrepare and FxHasClips(Doc, I))) and (* hifx16: a clipped group too *)
      not FxPreparable(Doc, I) then (* hifx16 *)
    begin
      Result := True;
      Exit;
    end;
  (* ---- end fxpsd ---- *)
end;

(* ---- hifx16 ---- one object's effects prepared (ImgFxPrep.FxJobsRun):
   its unit drawn as DrawUnit draws it over the whole document (a clipping
   group where it leaves pixels), up to where its effects begin *)
procedure FxCaptureJob(Ctx: Pointer; Job: Integer);
var
  P: PFxJobs;
  Cc: TCtx;
  ClipS, ClipK: TIntArr;
  I: Integer;
begin
  P := PFxJobs(Ctx);
  Cc := PCtx(P^.Owner)^;
  Cc.CR := FxJobArea(Cc.Doc, P^, Job);
  Cc.FxCap := P^.K[Job];
  SetLength(ClipS, P^.N[Job]);
  SetLength(ClipK, P^.N[Job]);
  for I := 0 to P^.N[Job] - 1 do
  begin
    ClipS[I] := P^.ClipS[Job][I];
    ClipK[I] := P^.ClipK[Job][I];
  end;
  DrawUnit(Cc, P^.S[Job], P^.K[Job], ClipS, ClipK, P^.N[Job], nil);
end;
(* ---- end hifx16 ---- *)

(* ---------- entry points ---------- *)

(* ---- hiperf: row bands ---- *)
type
  TBandJob = record
    C: TCtx;                  (* the whole rectangle *)
    Bands: Integer;
    Dest16: TRaster16;        (* covers C.CR, or nil *)
    Dest8: TRaster;           (* document size, or nil *)
    Show: PLin32Show;         (* compose2: an HDR document's 8-bit view, or nil *)
  end;
  PBandJob = ^TBandJob;

procedure RenderBand(Ctx: Pointer; Band: Integer);
var
  J: PBandJob;
  C: TCtx;
  H, Y0, Y1, X, Y: Integer;
  Buf: TRaster16;
  S: PPixel16;
  D: PPixel;
begin
  J := PBandJob(Ctx);
  C := J^.C;
  H := RectHeight(J^.C.CR);
  Y0 := J^.C.CR.Top + (Int64(H) * Band) div J^.Bands;
  Y1 := J^.C.CR.Top + (Int64(H) * (Band + 1)) div J^.Bands;
  if Y1 <= Y0 then Exit;
  C.CR.Top := Y0;
  C.CR.Bottom := Y1;
  if (J^.Dest16 <> nil) and (J^.Bands = 1) then Buf := J^.Dest16
  else Buf := TRaster16.Create(RectWidth(C.CR), Y1 - Y0);
  try
    C.LabBuf := LabStoreFor(C.Doc); (* lab12 *)
    RenderLevel(C, 0, C.Doc.Count - 1, 0, Buf);
    if C.LabBuf then LabRasterToRgb16(Buf); (* lab12 *)
    (* ---- comp15 ---- Photoshop's 16-bit document is 15-bit: the
       composite (adjustments included) lands on that grid; not for CMYK or
       Lab blending, or linear (32-bit) documents *)
    if not C.Doc.LinearBlend and not C.Doc.CmykBlend and not C.LabBuf then
      for Y := 0 to Buf.Height - 1 do
      begin
        S := Buf.PixelPtr(0, Y);
        for X := 0 to Buf.Width - 1 do
        begin
          S^.R := Snap15(S^.R); S^.G := Snap15(S^.G); S^.B := Snap15(S^.B); S^.A := Snap15(S^.A);
          Inc(S);
        end;
      end;
    (* ---- end comp15 ---- *)
    if (J^.Dest8 <> nil) and (J^.Show <> nil) then (* compose2: HDR, clipped *)
      for Y := 0 to Buf.Height - 1 do
      begin
        S := Buf.PixelPtr(0, Y);
        D := J^.Dest8.PixelPtr(C.CR.Left, Y0 + Y);
        for X := 0 to Buf.Width - 1 do
        begin
          D^.B := J^.Show^[S^.B];
          D^.G := J^.Show^[S^.G];
          D^.R := J^.Show^[S^.R];
          D^.A := GT8[S^.A];
          Inc(S);
          Inc(D);
        end;
      end
    else if J^.Dest8 <> nil then
      for Y := 0 to Buf.Height - 1 do
      begin
        S := Buf.PixelPtr(0, Y);
        D := J^.Dest8.PixelPtr(C.CR.Left, Y0 + Y);
        for X := 0 to Buf.Width - 1 do
        begin
          D^.B := GT8[S^.B];
          D^.G := GT8[S^.G];
          D^.R := GT8[S^.R];
          D^.A := GT8[S^.A];
          Inc(S);
          Inc(D);
        end;
      end
    else if Buf <> J^.Dest16 then
      Move(Buf.PixelPtr(0, 0)^, J^.Dest16.PixelPtr(0, Y0 - J^.C.CR.Top)^,
        Int64(Buf.Width) * Buf.Height * SizeOf(TPixel16));
  finally
    if Buf <> J^.Dest16 then Buf.Free;
  end;
end;

(* the composite inside CR into Dest16 (covers CR) or Dest8 (document size) *)
procedure RenderBands(Doc: TImgDocument; const CR: TIntRect; Dest16: TRaster16; Dest8: TRaster);
var
  J: TBandJob;
  FP: TFxJobs; (* hifx16 *)
begin
  J.C.Doc := Doc;
  J.C.CR := CR;
  InitKnock(J.C); (* blendopt *)
  J.C.Bounded := not NeedsWholeImage(Doc);
  J.Dest16 := Dest16;
  J.Dest8 := Dest8;
  J.Show := nil; (* compose2 *)
  if (Dest8 <> nil) and (Lin32DocScale(Doc) > 1) then J.Show := Lin32ShowTable(Lin32DocScale(Doc));
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc); (* vecshape *)
  PrepareLuts(Doc);
  LabPlanesPrepare(Doc, True); (* lab13 *)
  (* a filter adjustment (blur, ...) needs its whole input: one band *)
  if J.C.Bounded then J.Bands := HiBandCount(RectHeight(CR), Int64(RectWidth(CR)) * RectHeight(CR))
  else J.Bands := 1;
  (* ---- hifx16 ---- the effects prepared before the bands, which only
     read them (fxpsd: else one band, as the effects keep a render cache on
     the object) *)
  FP.Items := nil;
  FP.Count := 0;
  try
    if FxIn(Doc, 0, Doc.Count - 1) then
    begin
      if J.C.Bounded and HiFxPrepare then
      begin
        FxJobsCollect(Doc, FP, CR);
        J.C.FxPre := @FP;
        FxJobsRun(FP, FxCaptureJob, @J.C);
        if FP.Missing then J.Bands := 1;
      end
      else J.Bands := 1;
    end;
    J.C.LabFx := LabFxPrepare16(J.C, 0, Doc.Count - 1, 0); (* lab14: before the bands *)
    HiRunBands(RenderBand, @J, J.Bands);
  finally
    FxJobsFree(FP);
    J.C.LabFx.Free; (* lab14 *)
  end;
  (* ---- end hifx16 ---- *)
end;

(* ---- end hiperf ---- *)

procedure HiLayersRender(Doc: TImgDocument; Dest: TRaster16; const CR: TIntRect);
var
  W: TIntRect; (* hifx16 *)
  T: TRaster16; (* hifx16 *)
  Z: TPixel16; (* hifx16 *)
begin
  Dest.SetSize(RectWidth(CR), RectHeight(CR));
  if RectIsEmpty(CR) then Exit;
  if CmykCompositeTry(Doc, nil, Dest, CR) then Exit; (* cmykdata *)
  (* ---- hifx16 ---- what needs the whole image: rendered whole, the
     rectangle copied out (as HiLayersCompositeTo8) *)
  W := IntRect(0, 0, Doc.Width, Doc.Height);
  if ((CR.Left <> 0) or (CR.Top <> 0) or (CR.Right <> W.Right) or (CR.Bottom <> W.Bottom)) and
    NeedsWholeImage(Doc) then
  begin
    T := TRaster16.Create(Doc.Width, Doc.Height);
    try
      RenderBands(Doc, W, T, nil);
      FillChar(Z, SizeOf(Z), 0);
      Dest.Clear(Z);
      Dest.CopyRect(T, IntRect(CR.Left, CR.Top, CR.Right, CR.Bottom), 0, 0);
    finally
      T.Free;
    end;
    Exit;
  end;
  (* ---- end hifx16 ---- *)
  RenderBands(Doc, CR, Dest, nil);
end;

procedure HiLayersCompositeTo8(Doc: TImgDocument; Dest: TRaster; const CR: TIntRect);
var
  R: TIntRect;
begin
  R := IntersectIntRect(CR, IntRect(0, 0, Doc.Width, Doc.Height));
  if NeedsWholeImage(Doc) then R := IntRect(0, 0, Doc.Width, Doc.Height);
  if RectIsEmpty(R) then Exit;
  if (Dest.Width <> Doc.Width) or (Dest.Height <> Doc.Height) then Dest.SetSize(Doc.Width, Doc.Height);
  RenderBands(Doc, R, nil, Dest);
end;

procedure HiLayersCompositeHi(Doc: TImgDocument; Dest: TRasterHi);
begin
  HiLayersRender(Doc, Dest as TRaster16, IntRect(0, 0, Doc.Width, Doc.Height));
end;

function HiRenderRange(Doc: TImgDocument; First, Last, Depth: Integer; const R: TIntRect): TRaster16;
var
  C: TCtx;
begin
  C.Doc := Doc;
  C.CR := R;
  InitKnock(C); (* blendopt *)
  C.Bounded := not NeedsWholeImage(Doc); (* hiperf *)
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc); (* vecshape *)
  Result := NewBuf(C);
  C.LabBuf := LabStoreFor(Doc); (* lab12 *)
  if C.LabBuf then LabPlanesPrepare(Doc, True); (* lab13 *)
  if C.LabBuf then C.LabFx := LabFxPrepare16(C, First, Last, Depth); (* lab14 *)
  try
  if not RectIsEmpty(R) then RenderLevel(C, First, Last, Depth, Result);
  finally
    C.LabFx.Free; (* lab14 *)
  end;
  if C.LabBuf then LabRasterToRgb16(Result); (* lab12 *)
end;

(* ---- lab13 ---- *)
function HiRenderRangeLab(Doc: TImgDocument; First, Last, Depth: Integer; const R: TIntRect): TRaster16;
var
  C: TCtx;
begin
  Result := nil;
  if not LabStoreFor(Doc) then Exit;
  C.Doc := Doc;
  C.CR := R;
  InitKnock(C);
  C.Bounded := not NeedsWholeImage(Doc);
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc);
  VecMasksPrepare(Doc);
  PrepareLuts(Doc);
  C.LabBuf := True;
  LabPlanesPrepare(Doc, True);
  Result := NewBuf(C);
  C.LabFx := LabFxPrepare16(C, First, Last, Depth); (* lab14 *)
  try
  if not RectIsEmpty(R) then RenderLevel(C, First, Last, Depth, Result);
  finally
    C.LabFx.Free; (* lab14 *)
  end;
end;
(* ---- end lab13 ---- *)

procedure InitHiperf;
var
  I: Integer;
begin
  for I := 0 to 65535 do GT8[I] := (2 * I + 257) div 514;
  GLutLock := TMultiReadExclusiveWriteSynchronizer.Create;
  GFxLock := TMultiReadExclusiveWriteSynchronizer.Create; (* hifx16 *)
end;

(* ---- cmyk15 ---- the adjustment kernel for ImgCmykComp (adjustments
   through RGB at 16 bits) *)
procedure CmykKernel16(A: TImgObject; R: TRaster16);
begin
  if A is TAdjustmentObject then AdjustKernel(TAdjustmentObject(A), R);
end;
(* ---- end cmyk15 ---- *)

initialization
  InitHiperf; (* hiperf *)
  Build15; (* comp15 *)
  HiLayerCompositeProc := HiLayersCompositeHi;
  LabRgbKernel16 := AdjustKernel; (* lab15: ImgLabAdjX's 16-bit RGB kernel *)
  CmykAdjKernel16 := CmykKernel16; (* cmyk15 *)

finalization
  FreeAndNil(GLutLock); (* hiperf *)
  FreeAndNil(GFxLock); (* hifx16 *)

end.
