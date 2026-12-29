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

implementation

uses
  ImgBlend, ImgTone, ImgFilters, ImgAdjust, ImgLayers, ImgPsdLayers,
  ImgLayerFx; (* fxpsd: layer effects *)

type
  TIntArr = array of Integer;

  TCtx = record
    Doc: TImgDocument;
    CR: TIntRect;
  end;
  PCtx = ^TCtx;

  (* object pixels: Hi checked against the 8-bit proxy P8 *)
  TSrc = record
    Hi: TRaster16;
    P8: TRaster;
    L, T, W, H: Integer;
  end;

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

(* pixel X, Y of the source (source coordinates) *)
function SrcPx(const S: TSrc; X, Y: Integer): TPixel16;
var
  P: TPixel;
begin
  if S.P8 = nil then
  begin
    Result := S.Hi.PixelPtr(X, Y)^;
    Exit;
  end;
  P := S.P8.PixelPtr(X, Y)^;
  if S.Hi <> nil then
  begin
    Result := S.Hi.PixelPtr(X, Y)^;
    if (To8(Result.R) = P.R) and (To8(Result.G) = P.G) and (To8(Result.B) = P.B) and
      (To8(Result.A) = P.A) then Exit;
  end;
  Result := Px8To16(P);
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

procedure MixAt(const C: TCtx; var D: TPixel16; const S: TPixel16; Mode: TBlendMode;
  Cov, X, Y, Special: Integer; Gamma: Single);
var
  P: TPixel16;
begin
  case Special of
    1: GammaMix16(D, S, Cov, Gamma);
    2: PsdLabMix16(D.R, D.G, D.B, D.A, S.R, S.G, S.B, S.A, Cov);
  else
    if Mode = bmDissolve then
    begin
      if not DissolveKeep16(X, Y, (Int64(S.A) * Cov + 32767) div 65535) then Exit;
      P := S;
      P.A := 65535;
      BlendPixel16(D, P, bmNormal, 65535);
    end
    else
      BlendPixel16(D, S, Mode, Cov);
  end;
end;

function MaskOn(O: TImgObject): TLayerMask;
begin
  Result := O.LayerMask;
  if (Result <> nil) and not Result.Enabled then Result := nil;
  if (Result <> nil) and O.IsAdjustment then Result := nil;
  if Result <> nil then Result.SyncToOwner(O);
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
  X, Y, Cov, Special: Integer;
  S: TPixel16;
  D: PPixel16;
begin
  if Opacity = 0 then Exit;
  Special := 0;
  if (Mode = bmNormal) or (Mode = bmPassThrough) then
  begin
    if (Gamma > 0) and (Abs(Gamma - 1) > 0.001) then Special := 1
    else if C.Doc.LabBlend then Special := 2;
  end;
  R := IntersectIntRect(C.CR, IntRect(Src.L, Src.T, Src.L + Src.W, Src.T + Src.H));
  if RectIsEmpty(R) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    D := Buf.PixelPtr(R.Left - C.CR.Left, Y - C.CR.Top);
    for X := R.Left to R.Right - 1 do
    begin
      S := SrcPx(Src, X - Src.L, Y - Src.T);
      if S.A <> 0 then
      begin
        if M = nil then Cov := Opacity * 257
        else Cov := Cov16(Opacity, M.ValueAt(X, Y));
        if Cov > 0 then MixAt(C, D^, S, Mode, Cov, X, Y, Special, Gamma);
      end;
      Inc(D);
    end;
  end;
end;

(* Buf := Buf mixed with T by the group's opacity and mask (premultiplied) *)
procedure MixPassThrough(const C: TCtx; Buf, T: TRaster16; Opacity: Byte; M: TLayerMask);
var
  X, Y, K: Integer;
  B, P: PPixel16;
  Mf, Wb, Wt: Double;
begin
  if (Opacity = 255) and (M = nil) then
  begin
    Buf.Assign(T);
    Exit;
  end;
  for Y := 0 to Buf.Height - 1 do
  begin
    B := Buf.PixelPtr(0, Y);
    P := T.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if M = nil then K := Opacity * 257
      else K := Cov16(Opacity, M.ValueAt(X + C.CR.Left, Y + C.CR.Top));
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
  X, Y: Integer;
begin
  O := C.Doc[K];
  Result := NewBuf(C);
  if O.IsGroup then
    RenderLevel(C, S, K - 1, O.Depth + 1, Result)
  else
  begin
    Src := ObjSrc(O);
    R := IntersectIntRect(C.CR, IntRect(Src.L, Src.T, Src.L + Src.W, Src.T + Src.H));
    for Y := R.Top to R.Bottom - 1 do
      for X := R.Left to R.Right - 1 do
        Result.PixelPtr(X - C.CR.Left, Y - C.CR.Top)^ := SrcPx(Src, X - Src.L, Y - Src.T);
  end;
end;

(* ---------- adjustment layers at 16 bits ---------- *)

procedure LutAll(R: TRaster16; const L: THiLut);
var
  T: THiLuts;
  I: Integer;
begin
  T.R := L;
  T.G := L;
  T.B := L;
  SetLength(T.A, 65536);
  for I := 0 to 65535 do T.A[I] := I;
  HiApplyLuts(R, nil, 0, 0, T);
end;

procedure KernelPosterize(R: TRaster16; Levels: Integer);
var
  L: THiLut;
  I, N: Integer;
begin
  (* Photoshop at 16 bits: Levels equal bands of 65536 values *)
  N := EnsureRange(Levels, 2, 255);
  SetLength(L, 65536);
  for I := 0 to 65535 do L[I] := Round(Min(N - 1, (Int64(I) * N) div 65536) * 65535 / (N - 1));
  LutAll(R, L);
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

procedure KernelExposure(R: TRaster16; const P: TAdjustParams);
var
  L: THiLut;
  I: Integer;
  V, M, G: Double;
begin
  M := Power(2, EnsureRange(P.Exposure, -20, 20));
  G := EnsureRange(P.ExpGamma, 0.1, 9.99);
  SetLength(L, 65536);
  for I := 0 to 65535 do
  begin
    V := Power(I / 65535, 2.2) * M + P.ExpOffset;
    if V <= 0 then L[I] := 0
    else L[I] := ClampD65535(65535 * Power(Power(V, 1 / 2.2), 1 / G));
  end;
  LutAll(R, L);
end;

procedure KernelBalance(R: TRaster16; const P: TAdjustParams);
var
  L: array[0..2] of THiLut;
  I, C, Rg, N: Integer;
  X, S: Double;
  W: array[0..2] of Double;
  Q: PPixel16;
  T: TPixel16;
  L0, L1: Integer;
begin
  for C := 0 to 2 do SetLength(L[C], 65536);
  for I := 0 to 65535 do
  begin
    X := I / 65535;
    W[0] := Sqr(1 - X);
    W[2] := Sqr(X);
    W[1] := 1 - W[0] - W[2];
    for C := 0 to 2 do
    begin
      S := 0;
      for Rg := 0 to 2 do S := S + P.Balance[Rg][C] * W[Rg];
      L[C][I] := ClampD65535(I + 1.28 * S * 257);
    end;
  end;
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    T := Q^;
    T.R := L[0][Q^.R];
    T.G := L[1][Q^.G];
    T.B := L[2][Q^.B];
    if P.BalancePreserveLum then
    begin
      L0 := Luminance16(Q^);
      L1 := Luminance16(T);
      T.R := EnsureRange(T.R + L0 - L1, 0, 65535);
      T.G := EnsureRange(T.G + L0 - L1, 0, 65535);
      T.B := EnsureRange(T.B + L0 - L1, 0, 65535);
    end;
    Q^ := T;
    Inc(Q);
  end;
end;

function Lerp16(A, B: Word; T: Int64): Word; inline;
begin
  Result := A + ((Int64(B) - A) * T + 32767) div 65535;
end;

procedure KernelGradientMap(R: TRaster16; const P: TAdjustParams);
var
  I, N: Integer;
  L: Int64;
  Q: PPixel16;
  S, E: TPixel16;
begin
  S := Px8To16(P.GradStart);
  E := Px8To16(P.GradEnd);
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    L := Luminance16(Q^);
    if P.GradReverse then L := 65535 - L;
    Q^.R := Lerp16(S.R, E.R, L);
    Q^.G := Lerp16(S.G, E.G, L);
    Q^.B := Lerp16(S.B, E.B, L);
    Inc(Q);
  end;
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
var
  I, N, L0, L1: Integer;
  D: Int64;
  Q: PPixel16;
  T, F: TPixel16;
begin
  D := Round(EnsureRange(P.PhotoDensity, 0, 100) * 2.55) * 257;
  F := Px8To16(P.PhotoColor);
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    T := Q^;
    T.R := (Int64(Q^.R) * F.R + 32767) div 65535;
    T.G := (Int64(Q^.G) * F.G + 32767) div 65535;
    T.B := (Int64(Q^.B) * F.B + 32767) div 65535;
    T.R := Lerp16(Q^.R, T.R, D);
    T.G := Lerp16(Q^.G, T.G, D);
    T.B := Lerp16(Q^.B, T.B, D);
    if P.PhotoPreserveLum then
    begin
      L0 := Luminance16(Q^);
      L1 := Luminance16(T);
      T.R := EnsureRange(T.R + L0 - L1, 0, 65535);
      T.G := EnsureRange(T.G + L0 - L1, 0, 65535);
      T.B := EnsureRange(T.B + L0 - L1, 0, 65535);
    end;
    T.A := Q^.A;
    Q^ := T;
    Inc(Q);
  end;
end;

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

procedure AdjustKernel(A: TAdjustmentObject; R: TRaster16);
var
  P: TAdjustParams;
  L: THiLuts;
  I: Integer;
begin
  P := A.Params;
  case P.Kind of
    akLevels, akCurves:
      begin
        if P.Kind = akLevels then HiLevelsSetToLuts(P.Levels, L)
        else HiCurveSetToLuts(P.Curves, L);
        SetLength(L.A, 65536);
        for I := 0 to 65535 do L.A[I] := I;
        HiApplyLuts(R, nil, 0, 0, L);
      end;
    akExposure: KernelExposure(R, P);
    akColorBalance: KernelBalance(R, P);
    akGradientMap: KernelGradientMap(R, P);
    akChannelMixer: KernelMixer(R, P);
    akPhotoFilter: KernelPhotoFilter(R, P);
    akPosterize: KernelPosterize(R, P.PosterizeLevels);
    akBrightContrast: KernelFilter(R, 'Brightness/Contrast', [P.Brightness, P.Contrast], P.FilterColor);
    akHueSat: KernelFilter(R, 'Hue/Saturation/Lightness', [P.Hue, P.Saturation, P.Lightness], P.FilterColor);
    akInvert: KernelFilter(R, 'Invert', [0], P.FilterColor);
    akThreshold: KernelThreshold(R, Round(P.Threshold));
    akFilter: KernelFilter(R, P.FilterName, [P.FilterParams[0], P.FilterParams[1], P.FilterParams[2]],
      P.FilterColor);
  end;
end;

function AdjMaskAt(A: TAdjustmentObject; DocX, DocY: Integer): Integer; inline;
begin
  Result := A.MaskAt(DocX, DocY);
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
begin
  Op := A.Opacity;
  if Op = 0 then Exit;
  Mode := A.BlendMode;
  Normal := (Mode = bmNormal) or (Mode = bmDissolve) or (Mode = bmPassThrough);
  for Y := 0 to Buf.Height - 1 do
  begin
    D := Buf.PixelPtr(0, Y);
    S := Adj.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      Cv := Cov16(Op, AdjMaskAt(A, X + C.CR.Left, Y + C.CR.Top));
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

(* ---- fxpsd ---- an object with layer effects (see ImgLayers) *)
procedure BlendStyled(const C: TCtx; O: TImgObject; Buf, Src: TRaster16; SrcL, SrcT: Integer;
  Mode: TBlendMode; Gamma: Single);
var
  FX: TLayerFxPass;
begin
  FX := LayerFxBegin16(C.Doc, O, Src, SrcL, SrcT, MaskOn(O), Mode, O.Opacity, Buf, C.CR);
  try
    if FX.Styled16 <> nil then
      BlendLayer(C, Buf, BufSrc(FX.Styled16, FX.OutL, FX.OutT), Mode, O.Opacity, MaskOn(O), Gamma);
    LayerFxEnd16(FX, Buf, C.CR);
  finally
    FX.Free;
  end;
end;

procedure BlendStyledObj(const C: TCtx; O: TImgObject; Buf: TRaster16);
var
  Src: TSrc;
  T: TRaster16;
  I: Integer;
begin
  Src := ObjSrc(O);
  if Src.Hi <> nil then
    BlendStyled(C, O, Buf, Src.Hi, Src.L, Src.T, O.BlendMode, ObjGamma(C, O))
  else
  begin
    T := TRaster16.Create(Src.W, Src.H);
    try
      for I := 0 to Src.W * Src.H - 1 do T.Data[I] := Px8To16(O.Raster.Data[I]);
      BlendStyled(C, O, Buf, T, Src.L, Src.T, O.BlendMode, ObjGamma(C, O));
    finally
      T.Free;
    end;
  end;
end;
(* ---- end fxpsd ---- *)

procedure DrawUnit(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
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
begin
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
      (* ---- fxpsd ---- *)
      if LayerFxActive(O) then
      begin
        GC := C;
        GC.CR := LayerFxGroupArea(C.Doc, S, K - 1, C.CR);
        T := NewBuf(GC);
        try
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          Mode := O.BlendMode;
          if Mode = bmPassThrough then Mode := bmNormal;
          BlendStyled(C, O, Buf, T, GC.CR.Left, GC.CR.Top, Mode, 0);
        finally
          T.Free;
        end;
      end
      else
      (* ---- end fxpsd ---- *)
      if O.BlendMode = bmPassThrough then
      begin
        T := Buf.Clone;
        try
          RenderLevel(C, S, K - 1, O.Depth + 1, T);
          MixPassThrough(C, Buf, T, O.Opacity, MaskOn(O));
        finally
          T.Free;
        end;
      end
      else
      begin
        T := NewBuf(C);
        try
          RenderLevel(C, S, K - 1, O.Depth + 1, T);
          BlendLayer(C, Buf, BufSrc(T, C.CR.Left, C.CR.Top), O.BlendMode, O.Opacity, MaskOn(O));
        finally
          T.Free;
        end;
      end;
    end
    else
    (* ---- fxpsd ---- *)
    if LayerFxActive(O) then BlendStyledObj(C, O, Buf)
    else
    (* ---- end fxpsd ---- *)
      BlendLayer(C, Buf, ObjSrc(O), O.BlendMode, O.Opacity, MaskOn(O), ObjGamma(C, O));
    Exit;
  end;
  (* a clipping group: clips painted onto the base's colour taken as opaque *)
  T := UnitLayer(C, S, K);
  Seed := nil;
  FX := nil; (* fxpsd *)
  try
    (* ---- fxpsd ---- see ImgLayers *)
    if LayerFxClipsOver(O) then
    begin
      Mode := O.BlendMode;
      if Mode = bmPassThrough then Mode := bmNormal;
      FX := LayerFxBegin16(C.Doc, O, T, C.CR.Left, C.CR.Top, MaskOn(O), Mode, O.Opacity, Buf, C.CR);
      if Length(T.Data) > 0 then FillChar(T.Data[0], Length(T.Data) * SizeOf(TPixel16), 0);
      if FX.Styled16 <> nil then
        T.CopyRect(FX.Styled16, FX.Styled16.BoundsRect, FX.OutL - C.CR.Left, FX.OutT - C.CR.Top);
    end;
    (* ---- end fxpsd ---- *)
    Seed := T.Clone;
    N := Seed.Width * Seed.Height;
    (* a Pass Through group as the base: its composite over the backdrop,
       taken back out of the backdrop by the group's own coverage *)
    if O.IsGroup and (O.BlendMode = bmPassThrough) and (N > 0) then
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
    for I := 0 to NClips - 1 do DrawUnit(C, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed);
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
    Mode := O.BlendMode;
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
    BlendLayer(C, Buf, BufSrc(Seed, C.CR.Left, C.CR.Top), Mode, O.Opacity, MaskOn(O), ObjGamma(C, O));
  finally
    T.Free;
    Seed.Free;
    FX.Free; (* fxpsd *)
  end;
end;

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
    DrawUnit(C, I, K, ClipS, ClipK, N, Buf);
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
  (* ---- fxpsd ---- see ImgLayers *)
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and LayerFxActive(Doc[I]) and
      (Doc[I].IsGroup or ((I + 1 < Doc.Count) and Doc[I + 1].Clipped)) then
    begin
      Result := True;
      Exit;
    end;
  (* ---- end fxpsd ---- *)
end;

(* ---------- entry points ---------- *)

procedure HiLayersRender(Doc: TImgDocument; Dest: TRaster16; const CR: TIntRect);
var
  C: TCtx;
begin
  C.Doc := Doc;
  C.CR := CR;
  Dest.SetSize(RectWidth(CR), RectHeight(CR));
  if RectIsEmpty(CR) then Exit;
  Doc.SyncLayerMasks;
  RenderLevel(C, 0, Doc.Count - 1, 0, Dest);
end;

procedure HiLayersCompositeTo8(Doc: TImgDocument; Dest: TRaster; const CR: TIntRect);
var
  R: TIntRect;
  T: TRaster16;
  X, Y: Integer;
  S: PPixel16;
  D: PPixel;
begin
  R := IntersectIntRect(CR, IntRect(0, 0, Doc.Width, Doc.Height));
  if NeedsWholeImage(Doc) then R := IntRect(0, 0, Doc.Width, Doc.Height);
  if RectIsEmpty(R) then Exit;
  if (Dest.Width <> Doc.Width) or (Dest.Height <> Doc.Height) then Dest.SetSize(Doc.Width, Doc.Height);
  T := TRaster16.Create(0, 0);
  try
    HiLayersRender(Doc, T, R);
    for Y := 0 to T.Height - 1 do
    begin
      S := T.PixelPtr(0, Y);
      D := Dest.PixelPtr(R.Left, R.Top + Y);
      for X := 0 to T.Width - 1 do
      begin
        D^ := Px16To8(S^);
        Inc(S);
        Inc(D);
      end;
    end;
  finally
    T.Free;
  end;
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
  Result := NewBuf(C);
  if not RectIsEmpty(R) then RenderLevel(C, First, Last, Depth, Result);
end;

initialization
  HiLayerCompositeProc := HiLayersCompositeHi;

end.
