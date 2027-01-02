unit ImgComp15;

(*
  FMXPaint - Photoshop's 8-bit mixing rules (round 15, comp15).

  Measured outside the compositor first (replays of the layers against the
  merged images of the psd-tools test corpus, MIT; transparent documents
  compared in Photoshop's own form, premultiplied colour + (255 - A)),
  then in it (an exact harness over the 592 8-bit files).

  - Pixels that are not opaque: Photoshop mixes premultiplied 8-bit
    values. Alpha OA = SA + round(DA (255 - SA) / 255) (no file off),
    colour P = round((Cs SA + round(Cd DA / 255) (255 - SA)) / 255),
    stored straight as round(P 255 / OA), from which round(C OA / 255)
    gives P back exactly. Blend modes over such a backdrop use
    Cs' = Cs + round((B(Cd, Cs) - Cs) DA / 255). blend-modes/normal.psd:
    1553 -> 47 colour misses at the edges (3-way shape edges remain).
  - Clips over a base that is not opaque (the base taken as opaque, its
    alpha BA applied later): Normal mixes premultiplied by BA,
    Q = round((round(Cb BA / 255) (255 - SA) + round(Cs BA / 255) SA) /
    255), kept as the straight colour nearest the straight mix among
    those with round(C BA / 255) = Q (round(Q 255 / BA) instead loses the
    clips' colour for clips above them: clipping-mask2); the other modes
    mix their kernel's colour straight and rounded (clipping-alpha/
    adjustment_clip_normal and 25 fill-scaled-blend clip files become
    exact). Fitted on single files or file families (ImgLayers): a
    special-Fill base takes Normal clips straight, or as round(Q 255 / BA)
    with "Transparency shapes layer" off and a black neutral colour (11
    fill-scaled-blend baseclip files better); a masked Normal clip
    truncates (clipping-order/smart-partial-both).
  - Luminosity over a backdrop that is not opaque truncates its Cs' term
    (blend-modes/luminosity 1496 -> 376 misses; for every other mode the
    rounded term is as good or better).
  - The 8-bit composite stores, for 0 < A < 255, the straight colour
    round(P 255 / A) that Photoshop's premultiplied value P stands for -
    the colour a reader recovers from Photoshop's merged image
    (ImgLayers.Render8Band; changes no premultiplied value).
  - A layer's own pixels (Rnd 2): Photoshop's calibrated 8-bit kernels from
    Patchy (MIT, Seth A. Robinson; docs/blend-modes.md and
    src/core/blend_math.cpp): Color Dodge / Burn half-up with the
    backdrop's corners first, Divide (d 255 + s / 2) / s, Exclusion
    s + d - 2 round(s d / 255), Vivid Light's half-up / half-down halves,
    Linear Light d + 2 s - 256, Hard Mix from the floor vivid, Multiply /
    Screen / Overlay / Hard Light with rounded products (prec14 found the
    corpus prefers those to Patchy's floor). Two of Patchy's formulas lose
    on the corpus and are not used: Pin Light 2 (s - 128) (blend-modes/
    pin-light 84 -> 1473 misses; the textbook max(d, 2 s - 255) is kept)
    and integer luma for Darker / Lighter Color (the float luma is kept).
    Per-mode sweeps: going back to the old kernel never helped a file
    except one Vivid Light file of 11; truncating the mix of any mode never
    helped (Hard Light: 1 file better, 5 worse) - so every mode rounds.
  - Special Fill (Vivid Light, Linear Light, Hard Mix): Photoshop fades the
    kernel's own terms by the fill byte (Patchy's compose_special_fill_rgb);
    with it the Vivid files of fill-scaled-blend become exact or nearly
    (knockout ones too). Patchy's Color Burn / Dodge 256-scale fill
    kernels made 27 files worse and are not used. Linear Light and Hard
    Mix at a fill below 255 have no file in the corpus: those two follow
    Patchy unchecked.
  - Layer effects (Rnd 1) keep prec14's kernels and opaque mixes; only the
    premultiplied rule over pixels that are not opaque is new for them.
  - Documents from floor-style writers (TImgDocument.BlendTrunc8) keep the
    truncating mixes; the flag is kept in .fxp (chunk BTR8) and on PSD
    re-save (resource 1024 written, see ImgPsd).
  Over the corpus (exact harness, every file, against round 15's tree):
  colour misses on opaque pixels 1240647 -> 1205226, on the others 89076
  -> 27721, alpha misses 47941 -> 5124; 149 files better, 1 worse
  (clipping-order/smart-complex-four-10: its Hard Light clip now matches
  Photoshop exactly in smart-complex-no-adjustment and -invert, and the
  Vibrance layer above it - not this unit - is what is left off).

  The 16-bit rules (15-bit mixing) are in ImgLayersHi (comp15 blocks).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, ImgCore;

(* Dst := Src mixed onto Dst with the rounding rules of level Rnd
   (1 layer effects, 2 a layer's own pixels) *)
procedure Comp15Blend(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  Rnd: Integer);
(* a clipped layer mixed onto its base's colour Dst (taken as opaque),
   whose real alpha BA (1..254) premultiplies the mix. Normal: the
   premultiplied result stored as the straight colour nearest the straight
   mix (Canon False) or as round(P 255 / BA) (Canon True) *)
procedure Comp15BlendClip(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  BA: Integer; S0: PPixel; FB: Integer; Canon: Boolean = False);
(* a special-Fill mode (Vivid / Linear Light, Hard Mix, Color Burn /
   Dodge): the kernel from the layer's own colour S0 faded by the fill
   byte FB (Photoshop fades the kernels' own terms), Src the neutralised
   source (its alpha and, for the other modes, its colour) *)
function Comp15FillKernel(Mode: TBlendMode): Boolean;
procedure Comp15BlendFill(var Dst: TPixel; const Src, S0: TPixel; Mode: TBlendMode; Coverage: Byte;
  FB: Integer);
(* the straight colour of each pixel of R whose alpha is 1..254 made the
   one Photoshop's premultiplied 8-bit value stands for: round(P 255 / A)
   with P = round(C A / 255) - the colour a reader recovers from the
   stored merged image (ImgPsd.Unmatte); P itself is unchanged *)
procedure CanonStraight8(R: TRaster; const Area: TIntRect);
function CanonC(C, A: Integer): Integer;
(* the calibrated 8-bit blend function of a separable mode (D backdrop,
   S source) *)
function PsKernel8(Mode: TBlendMode; D, S: Integer): Integer;
(* the same on a colour (non-separable modes too) *)
procedure PsBlendRGB8(Mode: TBlendMode; DR, DG, DB, SR, SG, SB: Integer; out R, G, B: Integer);

(* the .fxp chunk 'BTR8' (TImgDocument.BlendTrunc8): u8 version (1),
   u8 flags (1 = the 8-bit mixes truncate); written only when set *)
const
  FxpChunkBlendTrunc = 'BTR8';
procedure SaveBlendTruncChunk(Doc: TImgDocument; Data: TStream);
procedure LoadBlendTruncChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);

implementation

uses
  Math, ImgBlend;

type
  TKLut = array[0..65535] of Byte;
  PKLut = ^TKLut;

var
  GPs: array[TBlendMode] of PKLut;
  (* start20: each table is built on first use (BuildPsMode) *)
  GPsDone: array[TBlendMode] of Boolean;
  GPsLock: TMultiReadExclusiveWriteSynchronizer = nil;

(* ---- start20: publication of lazily built tables ----
   The writer fills a table, then LazyFullBarrier, then stores the
   pointer (release); a reader that loads a non-nil pointer calls
   LazyAcquire before it reads through it (acquire). On x86 / x86-64 the
   hardware keeps loads in order, so LazyAcquire is empty there (the load
   of the table depends on the load of the pointer, so the compiler cannot
   hoist it either); on ARM / AArch64 and other targets it is a full
   barrier. FPC: ReadWriteBarrier; Delphi: an interlocked operation, which
   is a full fence on every Delphi target. *)
procedure LazyFullBarrier;
{$IFNDEF FPC}
var
  Fence: Integer;
{$ENDIF}
begin
{$IFDEF FPC}
  ReadWriteBarrier;
{$ELSE}
  Fence := 0;
  AtomicCmpExchange(Fence, 0, 0);
{$ENDIF}
end;

procedure LazyAcquire; inline;
begin
{$IF not (defined(CPUX86) or defined(CPUX64) or defined(CPUI386) or defined(CPUX86_64))}
  LazyFullBarrier;
{$IFEND}
end;
(* ---- end start20 ---- *)

function BuildPsMode(M: TBlendMode): PKLut; forward;

(* start20: the table of M when GPs[M] was read as nil: after the flag is
   seen (acquire), the pointer is read again; else it is built *)
function PsSlow(M: TBlendMode): PKLut;
begin
  if GPsDone[M] then
  begin
    LazyAcquire; (* the flag before the pointer and the table *)
    Result := GPs[M];
  end
  else
    Result := BuildPsMode(M);
end;

function HalfUp(A, B: Integer): Integer; inline;
begin
  Result := (2 * A + B) div (2 * B);
end;

function HalfDown(A, B: Integer): Integer; inline;
begin
  Result := (2 * A + B - 1) div (2 * B);
end;

function ClampI(V: Integer): Integer; inline;
begin
  if V < 0 then Result := 0 else if V > 255 then Result := 255 else Result := V;
end;

function SoftLightK(D, S: Integer): Integer;
var
  Cs, Cb, Bl, T: Single;
begin
  Cs := S / 255;
  Cb := D / 255;
  if Cs <= 0.5 then
    Bl := Cb - (1 - 2 * Cs) * Cb * (1 - Cb)
  else
  begin
    if Cb <= 0.25 then T := ((16 * Cb - 12) * Cb + 4) * Cb
    else T := Sqrt(Cb);
    Bl := Cb + (2 * Cs - 1) * (T - Cb);
  end;
  Result := ClampI(Round(Bl * 255));
end;

function VividK(D, S: Integer): Integer;
var
  Dbl, Num, Dv: Integer;
begin
  if S = 0 then Exit(0);
  if S = 255 then Exit(255);
  if S < 128 then
  begin
    Dbl := HalfUp(S * 255, 128);
    Num := D + Dbl - 255;
    if Num <= 0 then Exit(0);
    Result := Min(255, HalfDown(Num * 255, Dbl));
    Exit;
  end;
  Dv := 255 - HalfUp((S - 128) * 255, 127);
  if Dv <= 0 then Exit(255);
  Result := Min(255, HalfUp(D * 255, Dv));
end;

function HardMixK(D, S: Integer): Integer;
var
  V, Dbl: Integer;
begin
  if S < 128 then
  begin
    Dbl := 2 * S;
    if Dbl = 0 then
    begin
      if D < 255 then V := 0 else V := 255;
    end
    else V := Max(0, 255 - Min(255, ((255 - D) * 255) div Dbl));
  end
  else
  begin
    Dbl := 2 * (S - 128);
    V := Min(255, (D * 255) div (255 - Dbl));
  end;
  if V > 127 then Result := 255 else Result := 0;
end;

function PsKernelCalc(Mode: TBlendMode; D, S: Integer): Integer;
begin
  case Mode of
    bmMultiply: Result := (D * S + 127) div 255;
    bmScreen: Result := 255 - ((255 - D) * (255 - S) + 127) div 255;
    bmOverlay:
      if D < 128 then Result := (2 * D * S + 127) div 255
      else Result := 255 - (2 * (255 - D) * (255 - S) + 127) div 255;
    bmDarken: Result := Min(D, S);
    bmLighten: Result := Max(D, S);
    bmColorDodge:
      if D = 0 then Result := 0
      else if S = 255 then Result := 255
      else Result := Min(255, HalfUp(D * 255, 255 - S));
    bmColorBurn:
      if D = 255 then Result := 255
      else if S = 0 then Result := 0
      else Result := 255 - Min(255, HalfUp((255 - D) * 255, S));
    bmHardLight:
      if S < 128 then Result := (2 * S * D + 127) div 255
      else Result := 255 - (2 * (255 - S) * (255 - D) + 127) div 255;
    bmSoftLight: Result := SoftLightK(D, S);
    bmDifference: Result := Abs(D - S);
    bmLinearBurn: Result := ClampI(S + D - 255);
    bmPinLight:
      if S < 128 then Result := Min(D, 2 * S)
      else Result := Max(D, 2 * S - 255);
    bmExclusion: Result := S + D - 2 * ((S * D + 127) div 255);
    bmAdd: Result := Min(255, S + D);
    bmSubtract: Result := Max(0, D - S);
    bmDivide:
      if D = 0 then Result := 0
      else if S = 0 then Result := 255
      else Result := Min(255, (D * 255 + S div 2) div S);
    bmVividLight: Result := VividK(D, S);
    bmLinearLight: Result := ClampI(D + 2 * S - 256);
    bmHardMix: Result := HardMixK(D, S);
  else
    Result := S;
  end;
end;

function PsKernel8(Mode: TBlendMode; D, S: Integer): Integer;
var
  L: PKLut;
begin
  L := GPs[Mode]; (* start20: published table, see LazyFullBarrier *)
  if L = nil then L := PsSlow(Mode) else LazyAcquire;
  if L <> nil then Result := L^[D shl 8 or S]
  else Result := S;
end;

procedure PsBlendRGB8(Mode: TBlendMode; DR, DG, DB, SR, SG, SB: Integer; out R, G, B: Integer);
var
  L: PKLut;
begin
  L := GPs[Mode]; (* start20: published table, see LazyFullBarrier *)
  if L = nil then L := PsSlow(Mode) else LazyAcquire;
  if L <> nil then
  begin
    R := L^[DR shl 8 or SR];
    G := L^[DG shl 8 or SG];
    B := L^[DB shl 8 or SB];
    Exit;
  end;
  BlendRGB8(Mode, DR, DG, DB, SR, SG, SB, R, G, B);
end;

(* start20: builds the table of one mode once, under a lock, and
   publishes it after it is filled; nil for modes without one *)
function BuildPsMode(M: TBlendMode): PKLut;
var
  D, S: Integer;
  L: PKLut;
begin
  GPsLock.BeginWrite;
  try
    if not GPsDone[M] then
    begin
      if (M <> bmNormal) and (M <> bmDissolve) and (M <> bmPassThrough) and BlendIsSeparable(M) then
      begin
        New(L);
        for D := 0 to 255 do
          for S := 0 to 255 do
            L^[D shl 8 or S] := PsKernelCalc(M, D, S);
        LazyFullBarrier; (* release: the table before its pointer *)
        GPs[M] := L;
      end;
      LazyFullBarrier; (* the pointer before the flag *)
      GPsDone[M] := True;
    end;
    Result := GPs[M];
  finally
    GPsLock.EndWrite;
  end;
end;

procedure FreePs;
var
  M: TBlendMode;
begin
  for M := Low(TBlendMode) to High(TBlendMode) do
    if GPs[M] <> nil then
    begin
      Dispose(GPs[M]);
      GPs[M] := nil;
    end;
end;

function RDiv255(V, A: Integer): Integer; inline;
begin
  if V >= 0 then Result := (V * A + 127) div 255
  else Result := -((-V * A + 127) div 255);
end;

function TruncK(Mode: TBlendMode; D, S: Integer): Integer;
begin
  case Mode of
    bmMultiply: Result := (D * S) div 255;
    bmScreen: Result := 255 - ((255 - D) * (255 - S)) div 255;
    bmOverlay:
      if D < 128 then Result := (2 * D * S) div 255
      else Result := 255 - (2 * (255 - D) * (255 - S)) div 255;
    bmHardLight:
      if S < 128 then Result := (2 * D * S) div 255
      else Result := 255 - (2 * (255 - D) * (255 - S)) div 255;
    bmDarken: Result := Min(D, S);
    bmLighten: Result := Max(D, S);
    bmDifference: Result := Abs(D - S);
    bmAdd: Result := Min(255, D + S);
    bmSubtract: Result := Max(0, D - S);
    bmColorDodge:
      if D <= 0 then Result := 0
      else if S >= 255 then Result := 255 else Result := Min(255, (D * 255) div (255 - S));
    bmColorBurn:
      if D >= 255 then Result := 255
      else if S <= 0 then Result := 0 else Result := Max(0, 255 - ((255 - D) * 255) div S);
  else
    Result := S;
  end;
end;

(* the blend function's colour for one pixel at level Rnd *)
procedure Kernel(const Dst, Src: TPixel; Mode: TBlendMode; Rnd: Integer; out SR, SG, SB: Integer);
begin
  if Rnd >= 2 then
    PsBlendRGB8(Mode, Dst.R, Dst.G, Dst.B, Src.R, Src.G, Src.B, SR, SG, SB)
  else if BlendIsExtended(Mode) then
    BlendRGB8(Mode, Dst.R, Dst.G, Dst.B, Src.R, Src.G, Src.B, SR, SG, SB)
  else
  begin
    SR := TruncK(Mode, Dst.R, Src.R);
    SG := TruncK(Mode, Dst.G, Src.G);
    SB := TruncK(Mode, Dst.B, Src.B);
  end;
end;

function MixRounds(Mode: TBlendMode; Rnd: Integer): Boolean;
begin
  Result := (Rnd >= 2) or (Mode in [bmNormal, bmDissolve, bmPassThrough, bmDarken, bmLighten]);
end;

(* of the straight colours whose premultiplied value at alpha A is P, the
   one nearest Want *)
function NearRep(P, A, Want: Integer): Integer;
var
  Lo, Hi: Integer;
begin
  Lo := (255 * P - 127 + A - 1) div A;
  if 255 * P - 127 <= 0 then Lo := 0;
  Hi := (255 * P + 127) div A;
  if Hi > 255 then Hi := 255;
  if Want < Lo then Result := Lo
  else if Want > Hi then Result := Hi
  else Result := Want;
end;

function PremulMix(DC, SC, DA, SA, OA: Integer): Byte; inline;
var
  P: Integer;
begin
  P := (DC * DA + 127) div 255;
  P := (SC * SA + P * (255 - SA) + 127) div 255;
  P := (P * 510 + OA) div (2 * OA);
  if P > 255 then P := 255;
  Result := P;
end;

procedure Comp15Blend(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  Rnd: Integer);
var
  SA, DA, OA: Integer;
  SR, SG, SB: Integer;
begin
  SA := (Src.A * Coverage + 127) div 255;
  if SA = 0 then Exit;
  DA := Dst.A;
  if DA = 0 then
  begin
    Dst := Src;
    Dst.A := SA;
    Exit;
  end;
  if (Mode = bmNormal) or (Mode = bmDissolve) or (Mode = bmPassThrough) then
  begin
    SR := Src.R; SG := Src.G; SB := Src.B;
  end
  else
  begin
    Kernel(Dst, Src, Mode, Rnd, SR, SG, SB);
    if (DA < 255) and (Mode = bmLuminosity) then
    begin
      (* fitted: Luminosity's colour here truncates toward the source
         (blend-modes/luminosity: 1496 -> 376 misses; rounding as the
         other modes is better for every other mode) *)
      SR := Src.R + ((SR - Src.R) * DA) div 255;
      SG := Src.G + ((SG - Src.G) * DA) div 255;
      SB := Src.B + ((SB - Src.B) * DA) div 255;
    end
    else if DA < 255 then
    begin
      SR := Src.R + RDiv255(SR - Src.R, DA);
      SG := Src.G + RDiv255(SG - Src.G, DA);
      SB := Src.B + RDiv255(SB - Src.B, DA);
    end;
  end;
  if DA = 255 then
  begin
    if MixRounds(Mode, Rnd) then
    begin
      Dst.R := (SR * SA + Dst.R * (255 - SA) + 127) div 255;
      Dst.G := (SG * SA + Dst.G * (255 - SA) + 127) div 255;
      Dst.B := (SB * SA + Dst.B * (255 - SA) + 127) div 255;
    end
    else
    begin
      Dst.R := Dst.R + ((SR - Dst.R) * SA) div 255;
      Dst.G := Dst.G + ((SG - Dst.G) * SA) div 255;
      Dst.B := Dst.B + ((SB - Dst.B) * SA) div 255;
    end;
    Exit;
  end;
  OA := SA + (DA * (255 - SA) + 127) div 255;
  Dst.R := PremulMix(Dst.R, SR, DA, SA, OA);
  Dst.G := PremulMix(Dst.G, SG, DA, SA, OA);
  Dst.B := PremulMix(Dst.B, SB, DA, SA, OA);
  Dst.A := OA;
end;

procedure SaveBlendTruncChunk(Doc: TImgDocument; Data: TStream);
var
  B: array[0..1] of Byte;
begin
  if not Doc.BlendTrunc8 then Exit;
  B[0] := 1;
  B[1] := 1;
  Data.WriteBuffer(B, 2);
end;

procedure LoadBlendTruncChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
begin
  (* a later version keeps the meaning of bit 0 *)
  if (Len >= 2) and (Ofs >= 0) and (Ofs + 1 < Length(Data)) and (Data[Ofs] >= 1) then
    Doc.BlendTrunc8 := (Data[Ofs + 1] and 1) <> 0;
end;


function Comp15FillKernel(Mode: TBlendMode): Boolean;
begin
  Result := Mode in [bmVividLight, bmLinearLight, bmHardMix];
end;

function SignedHalfUp(A, B: Integer): Integer;
var
  N: Integer;
begin
  N := 2 * A + B;
  if N >= 0 then Result := N div (2 * B)
  else Result := -((-N + 2 * B - 1) div (2 * B));
end;

function FillK(Mode: TBlendMode; S, D, FB: Integer): Integer;
var
  Dbl, Dv, Num, Fb2, Anc: Integer;
  Adj: Double;
begin
  case Mode of
    bmLinearLight:
      Result := ClampI(D + SignedHalfUp((2 * S - 255) * FB, 255) - 1);
    bmVividLight:
      if S >= 128 then
      begin
        Dbl := HalfUp((S - 128) * 255, 127);
        Dv := 255 - HalfUp(Dbl * FB, 255);
        if Dv <= 0 then Result := 255
        else Result := Min(255, HalfUp(D * 255, Dv));
      end
      else
      begin
        Dbl := HalfUp(S * 255, 128);
        Dbl := 255 - HalfUp((255 - Dbl) * FB, 255);
        Num := D + Dbl - 255;
        if (Num <= 0) or (Dbl <= 0) then Result := 0
        else Result := Min(255, HalfDown(Num * 255, Dbl));
      end;
    bmHardMix:
      begin
        Fb2 := FB - Ord(FB >= 128);
        if Fb2 <= 0 then Exit(D);
        Anc := HalfUp((255 - S) * Fb2, 255);
        Result := ClampI(SignedHalfUp((D - Anc) * 255, 255 - Fb2));
      end;
    bmColorBurn:
      begin
        Adj := 255 + (S - 255) * FB / 255;
        if Adj <= 0 then Num := 256 else Num := Trunc((255 - D) * 256 / Adj);
        Result := ClampI(255 - Num);
      end;
    bmColorDodge:
      begin
        Adj := S * FB / 255;
        if 256 - Adj <= 0 then Result := 255
        else Result := ClampI(Round(D * 256 / (256 - Adj)));
      end;
  else
    Result := S;
  end;
end;

procedure Comp15BlendFill(var Dst: TPixel; const Src, S0: TPixel; Mode: TBlendMode; Coverage: Byte;
  FB: Integer);
var
  P: TPixel;
  SR, SG, SB, SA, DA: Integer;
begin
  if FB <= 0 then Exit;
  SA := (Src.A * Coverage + 127) div 255;
  if SA = 0 then Exit;
  DA := Dst.A;
  if DA = 0 then
  begin
    Dst := Src;
    Dst.A := SA;
    Exit;
  end;
  SR := FillK(Mode, S0.R, Dst.R, FB);
  SG := FillK(Mode, S0.G, Dst.G, FB);
  SB := FillK(Mode, S0.B, Dst.B, FB);
  if DA < 255 then
  begin
    SR := Src.R + RDiv255(SR - Src.R, DA);
    SG := Src.G + RDiv255(SG - Src.G, DA);
    SB := Src.B + RDiv255(SB - Src.B, DA);
    P.R := SR; P.G := SG; P.B := SB; P.A := Src.A;
    Comp15Blend(Dst, P, bmNormal, Coverage, 2);
    Exit;
  end;
  Dst.R := (SR * SA + Dst.R * (255 - SA) + 127) div 255;
  Dst.G := (SG * SA + Dst.G * (255 - SA) + 127) div 255;
  Dst.B := (SB * SA + Dst.B * (255 - SA) + 127) div 255;
end;

procedure Comp15BlendClip(var Dst: TPixel; const Src: TPixel; Mode: TBlendMode; Coverage: Byte;
  BA: Integer; S0: PPixel; FB: Integer; Canon: Boolean);
var
  SA, SR, SG, SB: Integer;

  function Ch(DC, SC: Integer): Byte;
  var
    P, Q: Integer;
  begin
    P := (DC * BA + 127) div 255;
    Q := (P * (255 - SA) + ((SC * BA + 127) div 255) * SA + 127) div 255;
    if not Canon then
    begin
      Ch := NearRep(Q, BA, (DC * (255 - SA) + SC * SA + 127) div 255);
      Exit;
    end;
    Q := (Q * 510 + BA) div (2 * BA);
    if Q > 255 then Q := 255;
    Ch := Q;
  end;

begin
  SA := (Src.A * Coverage + 127) div 255;
  if SA = 0 then Exit;
  if (Mode = bmNormal) or (Mode = bmDissolve) or (Mode = bmPassThrough) then
  begin
    SR := Src.R; SG := Src.G; SB := Src.B;
  end
  else if S0 <> nil then
  begin
    if FB <= 0 then Exit;
    SR := FillK(Mode, S0^.R, Dst.R, FB);
    SG := FillK(Mode, S0^.G, Dst.G, FB);
    SB := FillK(Mode, S0^.B, Dst.B, FB);
  end
  else Kernel(Dst, Src, Mode, 2, SR, SG, SB);
  if not ((Mode = bmNormal) or (Mode = bmDissolve) or (Mode = bmPassThrough)) then
  begin
    (* the other modes mix their blend function's colour straight (the
       special-Fill clips of fill-scaled-blend become exact) *)
    Dst.R := (SR * SA + Dst.R * (255 - SA) + 127) div 255;
    Dst.G := (SG * SA + Dst.G * (255 - SA) + 127) div 255;
    Dst.B := (SB * SA + Dst.B * (255 - SA) + 127) div 255;
    Exit;
  end;
  Dst.R := Ch(Dst.R, SR);
  Dst.G := Ch(Dst.G, SG);
  Dst.B := Ch(Dst.B, SB);
end;

function CanonC(C, A: Integer): Integer;
begin
  Result := ((C * A + 127) div 255 * 255 + A div 2) div A;
  if Result > 255 then Result := 255;
end;

procedure CanonStraight8(R: TRaster; const Area: TIntRect);
var
  X, Y: Integer;
  P: PPixel;
begin
  for Y := Area.Top to Area.Bottom - 1 do
  begin
    P := R.PixelPtr(Area.Left, Y);
    for X := Area.Left to Area.Right - 1 do
    begin
      if (P^.A > 0) and (P^.A < 255) then
      begin
        P^.R := CanonC(P^.R, P^.A);
        P^.G := CanonC(P^.G, P^.A);
        P^.B := CanonC(P^.B, P^.A);
      end;
      Inc(P);
    end;
  end;
end;

initialization
  GPsLock := TMultiReadExclusiveWriteSynchronizer.Create; (* start20: tables on first use *)

finalization
  FreePs;
  FreeAndNil(GPsLock);

end.
