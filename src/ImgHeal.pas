unit ImgHeal;

(*
  FMXPaint - healing and content-aware fill.

  Poisson solver
  - SolvePoisson solves, per pixel p with Kind[p] = hkUnknown,
        sum over the 4-neighbours q that are in the image and not hkVoid of
        (u[p] - u[q]) = B[p]
    where the hkKnown pixels are fixed (Dirichlet) and hkVoid pixels and
    the image border are left out (Neumann). Conjugate gradients with a
    multigrid V-cycle as the preconditioner (MGPCG) over the pixel grid,
    so the iteration count hardly grows with the region size.
  - PoissonBlend is the gradient-domain blend used by healing: inside the
    region the result has the gradients of Guide, on the region's border it
    meets Orig. It solves for the correction d = result - guide, which is
    harmonic, per channel (B, G, R, A, premultiplied), channels in parallel.

  Healing brush (HealRaster): the guide is the stroke-start image moved by
  the clone offset, so the texture comes from the source and the colour
  and brightness come from the destination's surroundings.

  Spot healing (SpotHealRaster): no source point. The brushed area is
  synthesised by PatchMatch from a ring around it, then Poisson-blended
  into its border.

  Content-aware fill (InpaintPatchMatch, ContentAwareFill): exemplar-based
  inpainting after Wexler, Shechtman and Irani (2007) with the PatchMatch
  nearest-neighbour search of Barnes et al. (2009), coarse to fine with an
  EM voting step. 7x7 patches, premultiplied BGRA. Source patches never
  overlap the hole or leave the sampling area. With colour adaptation the
  patch match allows a per-channel brightness offset (limited) and the
  result is Poisson-blended into the hole's border.
  The output depends only on the input and the seed: the work is split
  into a fixed number of stripes (whatever the thread count), every random
  number comes from a hash of (seed, level, iteration, pixel), and a stripe
  reads its neighbours across stripe borders from the previous pass.

  Threads: HealThreads = 0 uses one per CPU. FPC programs on Unix must use
  the cthreads unit first; there the default is 1.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

type
  THealFloatArray = array of Single;
  THealDoubleArray = array of Double;
  THealByteArray = array of Byte;
  THealIntArray = array of Integer;
  (* 0..100; return False to cancel *)
  THealProgress = function(Percent: Integer): Boolean of object;

  TFillSampling = (fsWholeImage, fsAroundSelection);

  (* parameters of Edit > Content-Aware Fill (kept apart from the dialog) *)
  TContentFillOptions = record
    Sampling: TFillSampling;
    Margin: Integer;        (* fsAroundSelection: sampling distance in pixels *)
    ColorAdapt: Boolean;
    Seed: Cardinal;
  end;

  THealStats = record
    Levels: Integer;
    Targets: Integer;       (* target patches at full resolution *)
    Iterations: Integer;    (* CG iterations of the last Poisson solve (finest level) *)
    Residual: Double;       (* relative residual of the last Poisson solve *)
  end;

const
  hkVoid = 0;
  hkKnown = 1;
  hkUnknown = 2;
  HealPatchRadius = 3;

var
  HealThreads: Integer = {$IF Defined(FPC) and Defined(UNIX)}1{$ELSE}0{$IFEND};
  HealLastStats: THealStats;

function DefaultContentFillOptions: TContentFillOptions;

(* ---- hipaint (ImgHiHeal): chamfer (3-4) distance of every pixel to the
   nearest Src <> 0 pixel ---- *)
procedure ChamferDistance(W, H: Integer; const Src: THealByteArray; var D: THealIntArray);

(* Returns the relative residual |r| / |c|. U holds the known values and
   the initial guess of the unknowns on entry, the solution on return. *)
function SolvePoisson(W, H: Integer; const Kind: THealByteArray; var U: THealDoubleArray;
  const B: THealDoubleArray; Tol: Double; MaxIter: Integer; Multilevel: Boolean;
  out Iterations: Integer): Double;

(* W x H pixels. Dst := Orig where Region = 0; elsewhere the Poisson blend
   of Guide into Orig (not yet mixed by the Region value). *)
procedure PoissonBlend(W, H: Integer; const Orig, Guide: array of TPixel;
  const Region: array of Byte; var Dst: TPixelDynArray);

(* Healing brush. Orig = stroke-start pixels of Raster, Cov = per-pixel
   stroke coverage (0..255, selection already applied), source = pixel +
   (DX, DY). Rewrites the pixels with Cov > 0; returns the touched raster
   rectangle (empty when nothing changed). *)
function HealRaster(Raster: TRaster; const Orig: array of TPixel; const Cov: array of Byte;
  DX, DY: Integer): TIntRect;

(* Spot healing brush: like HealRaster but with no source; BrushSize sets
   the width of the sampling ring around the stroke. *)
function SpotHealRaster(Raster: TRaster; const Orig: array of TPixel; const Cov: array of Byte;
  BrushSize: Single; Seed: Cardinal): TIntRect;

(* Fills the pixels where Hole <> 0 from patches whose 7x7 footprint lies
   where Source <> 0 and Hole = 0. Pixels outside the hole are unchanged.
   False when cancelled or when there is nothing to sample from (Pixels is
   then unchanged). NNF (optional, pass nil-able var through the Ex form)
   receives the final source patch centre per pixel (-1 where none). *)
function InpaintPatchMatch(W, H: Integer; var Pixels: TPixelDynArray;
  const Hole, Source: array of Byte; ColorAdapt: Boolean; Seed: Cardinal;
  Progress: THealProgress): Boolean;
function InpaintPatchMatchEx(W, H: Integer; var Pixels: TPixelDynArray;
  const Hole, Source: array of Byte; ColorAdapt: Boolean; Seed: Cardinal;
  Progress: THealProgress; var NNF: THealIntArray): Boolean;

(* Content-aware fill of a raster: the hole is Mask (document coordinates,
   raster pixel (x, y) is document pixel (x + OffX, y + OffY)); the fill is
   mixed in by the mask value. False when cancelled, the mask is empty
   over the raster, or there is nothing to sample. *)
function ContentAwareFill(Raster: TRaster; Mask: TMask; OffX, OffY: Integer;
  const Opt: TContentFillOptions; Progress: THealProgress): Boolean;
(* the same on the active object of Doc with the document selection *)
function ContentAwareFillDoc(Doc: TImgDocument; const Opt: TContentFillOptions;
  Progress: THealProgress): Boolean;

implementation

uses
  ImgHiPar; (* ---- jpx19: HiCpuCount ---- *)

(* ---------- threads ---------- *)

type
  THealJobProc = procedure(Ctx: Pointer; Item: Integer);

  THealThread = class(TThread)
  public
    Proc: THealJobProc;
    Ctx: Pointer;
    First, Step, Count: Integer;
  protected
    procedure Execute; override;
  end;

procedure THealThread.Execute;
var
  I: Integer;
begin
  I := First;
  while I < Count do
  begin
    Proc(Ctx, I);
    Inc(I, Step);
  end;
end;

function HealThreadCount: Integer;
begin
  Result := HealThreads;
  if Result <= 0 then Result := HiCpuCount; (* ---- jpx19 ---- *)
  if Result > 64 then Result := 64;
  if Result < 1 then Result := 1;
end;

(* Proc(Ctx, I) for I = 0..Count-1, item I on worker I mod N. The items
   must be independent, so the result does not depend on N. *)
procedure HealParallel(Proc: THealJobProc; Ctx: Pointer; Count: Integer);
var
  N, I, J: Integer;
  Th: array of THealThread;
begin
  if Count <= 0 then Exit;
  N := HealThreadCount;
  if N > Count then N := Count;
  if N <= 1 then
  begin
    for I := 0 to Count - 1 do Proc(Ctx, I);
    Exit;
  end;
  SetLength(Th, N);
  for I := 1 to N - 1 do
  begin
    Th[I] := THealThread.Create(True);
    Th[I].Proc := Proc;
    Th[I].Ctx := Ctx;
    Th[I].First := I;
    Th[I].Step := N;
    Th[I].Count := Count;
    Th[I].FreeOnTerminate := False;
    Th[I].Start;
  end;
  J := 0;
  while J < Count do
  begin
    Proc(Ctx, J);
    Inc(J, N);
  end;
  (* wait on Finished rather than WaitFor: FPC's WaitFor on the main
     thread polls CheckSynchronize in 100 ms steps *)
  for I := 1 to N - 1 do
  begin
    J := 0;
    while not Th[I].Finished do
    begin
      if J < 2000 then Sleep(0) else Sleep(1);
      Inc(J);
    end;
    Th[I].Free;
  end;
end;

(* ---------- helpers ---------- *)

function DefaultContentFillOptions: TContentFillOptions;
begin
  Result.Sampling := fsWholeImage;
  Result.Margin := 100;
  Result.ColorAdapt := True;
  Result.Seed := 1;
end;

function Premul(const P: TPixel): TPixel; inline;
begin
  Result.A := P.A;
  Result.R := (P.R * P.A + 127) div 255;
  Result.G := (P.G * P.A + 127) div 255;
  Result.B := (P.B * P.A + 127) div 255;
end;

function Unpremul(const P: TPixel): TPixel; inline;
begin
  Result.A := P.A;
  if P.A = 0 then
  begin
    Result.R := 0; Result.G := 0; Result.B := 0;
  end
  else if P.A = 255 then
    Result := P
  else
  begin
    Result.R := Min(255, (P.R * 255 + P.A div 2) div P.A);
    Result.G := Min(255, (P.G * 255 + P.A div 2) div P.A);
    Result.B := Min(255, (P.B * 255 + P.A div 2) div P.A);
  end;
end;

(* premultiplied mix of straight A towards straight B by T/255, straight result *)
function MixStraight(const A, B: TPixel; T: Integer): TPixel;
var
  PA, PB: TPixel;
  R: TPixel;
begin
  if T <= 0 then Exit(A);
  if T >= 255 then Exit(B);
  PA := Premul(A); PB := Premul(B);
  R.B := PA.B + ((Integer(PB.B) - PA.B) * T + 127) div 255;
  R.G := PA.G + ((Integer(PB.G) - PA.G) * T + 127) div 255;
  R.R := PA.R + ((Integer(PB.R) - PA.R) * T + 127) div 255;
  R.A := PA.A + ((Integer(PB.A) - PA.A) * T + 127) div 255;
  Result := Unpremul(R);
end;

function HashMix(X: Cardinal): Cardinal; inline;
begin
  X := X xor (X shr 16);
  X := X * $7FEB352D;
  X := X xor (X shr 15);
  X := X * $846CA68B;
  X := X xor (X shr 16);
  Result := X;
end;

function RngSeed(Seed, Level, Iter, Pix: Cardinal): Cardinal;
begin
  Result := HashMix(Seed xor HashMix(Level * $9E3779B9 + Iter * $85EBCA6B + 1) xor HashMix(Pix + $27D4EB2F));
  if Result = 0 then Result := $6D2B79F5;
end;

function RngNext(var S: Cardinal): Cardinal; inline;
begin
  S := S xor (S shl 13);
  S := S xor (S shr 17);
  S := S xor (S shl 5);
  Result := S;
end;

function RngBelow(var S: Cardinal; N: Integer): Integer; inline;
begin
  if N <= 1 then Exit(0);
  Result := Integer(UInt64(RngNext(S)) * UInt64(N) shr 32);
end;

(* square dilation of a 0/1 map by R (separable running counts) *)
procedure DilateBox(W, H, R: Integer; const Src: THealByteArray; var Dst: THealByteArray);
var
  Tmp: THealIntArray;
  X, Y, C, I: Integer;
begin
  SetLength(Dst, W * H);
  if R <= 0 then
  begin
    for I := 0 to W * H - 1 do Dst[I] := Ord(Src[I] <> 0);
    Exit;
  end;
  SetLength(Tmp, W * H);
  for Y := 0 to H - 1 do
  begin
    C := 0;
    for X := 0 to Min(R, W - 1) do Inc(C, Ord(Src[Y * W + X] <> 0));
    for X := 0 to W - 1 do
    begin
      Tmp[Y * W + X] := C;
      if X + R + 1 < W then Inc(C, Ord(Src[Y * W + X + R + 1] <> 0));
      if X - R >= 0 then Dec(C, Ord(Src[Y * W + X - R] <> 0));
    end;
  end;
  for X := 0 to W - 1 do
  begin
    C := 0;
    for Y := 0 to Min(R, H - 1) do Inc(C, Tmp[Y * W + X]);
    for Y := 0 to H - 1 do
    begin
      Dst[Y * W + X] := Ord(C > 0);
      if Y + R + 1 < H then Inc(C, Tmp[(Y + R + 1) * W + X]);
      if Y - R >= 0 then Dec(C, Tmp[(Y - R) * W + X]);
    end;
  end;
end;

(* chamfer (3-4) distance to the nearest Src <> 0 pixel, in pixels * 3 *)
procedure ChamferDistance(W, H: Integer; const Src: THealByteArray; var D: THealIntArray);
const
  Big = MaxInt div 4;
var
  X, Y, I, V: Integer;
begin
  SetLength(D, W * H);
  for I := 0 to W * H - 1 do
    if Src[I] <> 0 then D[I] := 0 else D[I] := Big;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      V := D[I];
      if X > 0 then V := Min(V, D[I - 1] + 3);
      if Y > 0 then
      begin
        V := Min(V, D[I - W] + 3);
        if X > 0 then V := Min(V, D[I - W - 1] + 4);
        if X < W - 1 then V := Min(V, D[I - W + 1] + 4);
      end;
      D[I] := V;
    end;
  for Y := H - 1 downto 0 do
    for X := W - 1 downto 0 do
    begin
      I := Y * W + X;
      V := D[I];
      if X < W - 1 then V := Min(V, D[I + 1] + 3);
      if Y < H - 1 then
      begin
        V := Min(V, D[I + W] + 3);
        if X < W - 1 then V := Min(V, D[I + W + 1] + 4);
        if X > 0 then V := Min(V, D[I + W - 1] + 4);
      end;
      D[I] := V;
    end;
end;

(* ---------- Poisson solver ---------- *)

(* Multigrid hierarchy over the unknown pixels. Coarse pixels are 2x2
   blocks: fixed if any child is fixed (so the coarse problem keeps its
   boundary), unknown if any child is unknown, else void. Prolongation is
   cell-centred bilinear (weights 9/16, 3/16, 3/16, 1/16) and restriction
   its transpose, so one V-cycle with symmetric red-black Gauss-Seidel is
   a symmetric positive definite preconditioner for CG. *)

type
  TMGLevel = class
  public
    W, H, N: Integer;
    Nb: THealIntArray;        (* 4 per unknown, -1 = not an unknown *)
    Dg: THealByteArray;       (* neighbours that are not void *)
    Red, Black: THealIntArray;
    PIdx: THealIntArray;      (* 4 per unknown: coarse unknowns it interpolates from *)
    PWt: THealFloatArray;
    X, B, R: THealDoubleArray;
    Coarse: TMGLevel;
    destructor Destroy; override;
  end;

destructor TMGLevel.Destroy;
begin
  Coarse.Free;
  inherited;
end;

const
  MGDX: array[0..3] of Integer = (-1, 1, 0, 0);
  MGDY: array[0..3] of Integer = (0, 0, -1, 1);

function BuildMG(W, H: Integer; const Kind: THealByteArray; var Map: THealIntArray): TMGLevel;
var
  L: TMGLevel;
  I, J, K, X, Y, Q, NR, NB, CW, CH, CX, CY, NK, NU, DX, DY, CXi, CYi: Integer;
  CKind: THealByteArray;
  CMap: THealIntArray;
  FX, FY, WX, WY: Double;
begin
  L := TMGLevel.Create;
  L.W := W; L.H := H;
  SetLength(Map, W * H);
  L.N := 0;
  for I := 0 to W * H - 1 do
    if Kind[I] = hkUnknown then
    begin
      Map[I] := L.N;
      Inc(L.N);
    end
    else
      Map[I] := -1;
  SetLength(L.Nb, 4 * L.N);
  SetLength(L.Dg, L.N);
  SetLength(L.Red, L.N);
  SetLength(L.Black, L.N);
  SetLength(L.X, L.N);
  SetLength(L.B, L.N);
  SetLength(L.R, L.N);
  NR := 0; NB := 0;
  for I := 0 to W * H - 1 do
  begin
    K := Map[I];
    if K < 0 then Continue;
    X := I mod W; Y := I div W;
    L.Dg[K] := 0;
    for J := 0 to 3 do
    begin
      L.Nb[4 * K + J] := -1;
      if (X + MGDX[J] < 0) or (X + MGDX[J] >= W) or (Y + MGDY[J] < 0) or (Y + MGDY[J] >= H) then Continue;
      Q := I + MGDY[J] * W + MGDX[J];
      if Kind[Q] = hkVoid then Continue;
      Inc(L.Dg[K]);
      if Kind[Q] = hkUnknown then L.Nb[4 * K + J] := Map[Q];
    end;
    if Odd(X + Y) then
    begin
      L.Black[NB] := K; Inc(NB);
    end
    else
    begin
      L.Red[NR] := K; Inc(NR);
    end;
  end;
  SetLength(L.Red, NR);
  SetLength(L.Black, NB);
  Result := L;
  if (L.N <= 48) or (W < 4) or (H < 4) then Exit;
  CW := (W + 1) div 2; CH := (H + 1) div 2;
  SetLength(CKind, CW * CH);
  for CY := 0 to CH - 1 do
    for CX := 0 to CW - 1 do
    begin
      NK := 0; NU := 0;
      for Y := 2 * CY to Min(H - 1, 2 * CY + 1) do
        for X := 2 * CX to Min(W - 1, 2 * CX + 1) do
          case Kind[Y * W + X] of
            hkKnown: Inc(NK);
            hkUnknown: Inc(NU);
          end;
      if NK > 0 then CKind[CY * CW + CX] := hkKnown
      else if NU > 0 then CKind[CY * CW + CX] := hkUnknown
      else CKind[CY * CW + CX] := hkVoid;
    end;
  L.Coarse := BuildMG(CW, CH, CKind, CMap);
  if L.Coarse.N = 0 then
  begin
    FreeAndNil(L.Coarse);
    Exit;
  end;
  SetLength(L.PIdx, 4 * L.N);
  SetLength(L.PWt, 4 * L.N);
  for I := 0 to W * H - 1 do
  begin
    K := Map[I];
    if K < 0 then Continue;
    X := I mod W; Y := I div W;
    FX := (X - 0.5) / 2; FY := (Y - 0.5) / 2;
    CX := Floor(FX); CY := Floor(FY);
    J := 0;
    for DY := 0 to 1 do
      for DX := 0 to 1 do
      begin
        CXi := CX + DX; CYi := CY + DY;
        if DX = 0 then WX := 1 - (FX - CX) else WX := FX - CX;
        if DY = 0 then WY := 1 - (FY - CY) else WY := FY - CY;
        L.PIdx[4 * K + J] := -1;
        L.PWt[4 * K + J] := 0;
        if (CXi >= 0) and (CYi >= 0) and (CXi < CW) and (CYi < CH) and (CMap[CYi * CW + CXi] >= 0) then
        begin
          L.PIdx[4 * K + J] := CMap[CYi * CW + CXi];
          L.PWt[4 * K + J] := WX * WY;
        end;
        Inc(J);
      end;
  end;
end;

procedure MGSweep(L: TMGLevel; const List: THealIntArray);
var
  I, K, J, Q: Integer;
  S: Double;
begin
  for I := 0 to High(List) do
  begin
    K := List[I];
    if L.Dg[K] = 0 then Continue;
    S := L.B[K];
    for J := 0 to 3 do
    begin
      Q := L.Nb[4 * K + J];
      if Q >= 0 then S := S + L.X[Q];
    end;
    L.X[K] := S / L.Dg[K];
  end;
end;

procedure MGVCycle(L: TMGLevel);
var
  K, J, Q, It: Integer;
  S: Double;
  C: TMGLevel;
begin
  for K := 0 to L.N - 1 do L.X[K] := 0;
  C := L.Coarse;
  if C = nil then
  begin
    for It := 1 to 12 do
    begin
      MGSweep(L, L.Red); MGSweep(L, L.Black);
    end;
    for It := 1 to 12 do
    begin
      MGSweep(L, L.Black); MGSweep(L, L.Red);
    end;
    Exit;
  end;
  MGSweep(L, L.Red); MGSweep(L, L.Black);
  MGSweep(L, L.Red); MGSweep(L, L.Black);
  for K := 0 to C.N - 1 do C.B[K] := 0;
  for K := 0 to L.N - 1 do
  begin
    S := L.B[K] - L.Dg[K] * L.X[K];
    for J := 0 to 3 do
    begin
      Q := L.Nb[4 * K + J];
      if Q >= 0 then S := S + L.X[Q];
    end;
    for J := 0 to 3 do
    begin
      Q := L.PIdx[4 * K + J];
      if Q >= 0 then C.B[Q] := C.B[Q] + L.PWt[4 * K + J] * S;
    end;
  end;
  MGVCycle(C);
  for K := 0 to L.N - 1 do
  begin
    S := 0;
    for J := 0 to 3 do
    begin
      Q := L.PIdx[4 * K + J];
      if Q >= 0 then S := S + L.PWt[4 * K + J] * C.X[Q];
    end;
    L.X[K] := L.X[K] + S;
  end;
  MGSweep(L, L.Black); MGSweep(L, L.Red);
  MGSweep(L, L.Black); MGSweep(L, L.Red);
end;

(* preconditioned CG; Multilevel = V-cycle preconditioner, else Jacobi *)
function SolvePoisson(W, H: Integer; const Kind: THealByteArray; var U: THealDoubleArray;
  const B: THealDoubleArray; Tol: Double; MaxIter: Integer; Multilevel: Boolean;
  out Iterations: Integer): Double;
var
  L: TMGLevel;
  Map: THealIntArray;
  Pix: THealIntArray;
  X, R, Z, P, AP, C: THealDoubleArray;
  N, I, K, Q, X0, Y0, J, It: Integer;
  RZ, RZNew, PAP, Alpha, Beta, CNorm, RNorm, S: Double;
  HasB: Boolean;

  procedure Precond;
  var
    KK: Integer;
  begin
    if Multilevel then
    begin
      for KK := 0 to N - 1 do L.B[KK] := R[KK];
      MGVCycle(L);
      for KK := 0 to N - 1 do Z[KK] := L.X[KK];
    end
    else
      for KK := 0 to N - 1 do
        if L.Dg[KK] > 0 then Z[KK] := R[KK] / L.Dg[KK] else Z[KK] := 0;
  end;

begin
  Iterations := 0;
  Result := 0;
  L := BuildMG(W, H, Kind, Map);
  try
    N := L.N;
    if N = 0 then Exit;
    HasB := Length(B) = W * H;
    SetLength(Pix, N);
    SetLength(X, N);
    SetLength(C, N);
    for I := 0 to W * H - 1 do
    begin
      K := Map[I];
      if K < 0 then Continue;
      Pix[K] := I;
      X0 := I mod W; Y0 := I div W;
      S := 0;
      if HasB then S := B[I];
      for J := 0 to 3 do
      begin
        if (X0 + MGDX[J] < 0) or (X0 + MGDX[J] >= W) or (Y0 + MGDY[J] < 0) or (Y0 + MGDY[J] >= H) then
          Continue;
        Q := I + MGDY[J] * W + MGDX[J];
        if Kind[Q] = hkKnown then S := S + U[Q];
      end;
      C[K] := S;
      X[K] := U[I];
    end;
    Map := nil;
    SetLength(R, N);
    SetLength(Z, N);
    SetLength(P, N);
    SetLength(AP, N);
    CNorm := 0;
    RNorm := 0;
    for K := 0 to N - 1 do
    begin
      if L.Dg[K] = 0 then
      begin
        R[K] := 0;
        Continue;
      end;
      S := L.Dg[K] * X[K];
      for J := 0 to 3 do
      begin
        Q := L.Nb[4 * K + J];
        if Q >= 0 then S := S - X[Q];
      end;
      R[K] := C[K] - S;
      CNorm := CNorm + C[K] * C[K];
      RNorm := RNorm + R[K] * R[K];
    end;
    CNorm := Sqrt(CNorm);
    if CNorm < 1E-30 then CNorm := 1;
    Result := Sqrt(RNorm) / CNorm;
    if Result <= Tol then
    begin
      for K := 0 to N - 1 do U[Pix[K]] := X[K];
      Exit;
    end;
    Precond;
    RZ := 0;
    for K := 0 to N - 1 do
    begin
      P[K] := Z[K];
      RZ := RZ + R[K] * Z[K];
    end;
    It := 0;
    while (Result > Tol) and (It < MaxIter) do
    begin
      Inc(It);
      PAP := 0;
      for K := 0 to N - 1 do
      begin
        S := L.Dg[K] * P[K];
        for J := 0 to 3 do
        begin
          Q := L.Nb[4 * K + J];
          if Q >= 0 then S := S - P[Q];
        end;
        AP[K] := S;
        PAP := PAP + P[K] * S;
      end;
      if Abs(PAP) < 1E-300 then Break;
      Alpha := RZ / PAP;
      RNorm := 0;
      for K := 0 to N - 1 do
      begin
        X[K] := X[K] + Alpha * P[K];
        R[K] := R[K] - Alpha * AP[K];
        RNorm := RNorm + R[K] * R[K];
      end;
      Result := Sqrt(RNorm) / CNorm;
      if Result <= Tol then Break;
      Precond;
      RZNew := 0;
      for K := 0 to N - 1 do RZNew := RZNew + R[K] * Z[K];
      if Abs(RZ) < 1E-300 then Break;
      Beta := RZNew / RZ;
      RZ := RZNew;
      for K := 0 to N - 1 do
        P[K] := Z[K] + Beta * P[K];
    end;
    Iterations := It;
    for K := 0 to N - 1 do
      U[Pix[K]] := X[K];
  finally
    L.Free;
  end;
end;

(* ---------- Poisson blend ---------- *)

type
  TBlendCtx = record
    W, H: Integer;
    Kind: THealByteArray;
    PO, PG: TPixelDynArray;    (* premultiplied *)
    Res: array[0..3] of THealDoubleArray;
    Iters: array[0..3] of Integer;
    Resid: array[0..3] of Double;
    Tol: Double;
  end;
  PBlendCtx = ^TBlendCtx;

function ChanOf(const P: TPixel; C: Integer): Integer; inline;
begin
  case C of
    0: Result := P.B;
    1: Result := P.G;
    2: Result := P.R;
  else
    Result := P.A;
  end;
end;

procedure BlendChannelJob(Ctx: Pointer; Item: Integer);
var
  B: PBlendCtx;
  U, Empty: THealDoubleArray;
  I: Integer;
begin
  B := PBlendCtx(Ctx);
  SetLength(U, B.W * B.H);
  for I := 0 to B.W * B.H - 1 do
    if B.Kind[I] = hkKnown then
      U[I] := ChanOf(B.PO[I], Item) - ChanOf(B.PG[I], Item)
    else
      U[I] := 0;
  Empty := nil;
  B.Resid[Item] := SolvePoisson(B.W, B.H, B.Kind, U, Empty, B.Tol, 500, True, B.Iters[Item]);
  B.Res[Item] := U;
end;

procedure PoissonBlendTol(W, H: Integer; const Orig, Guide: array of TPixel;
  const Region: array of Byte; var Dst: TPixelDynArray; Tol: Double; MaxCorr: Integer); forward;

procedure PoissonBlend(W, H: Integer; const Orig, Guide: array of TPixel;
  const Region: array of Byte; var Dst: TPixelDynArray);
begin
  PoissonBlendTol(W, H, Orig, Guide, Region, Dst, 1E-5, 0);
end;

(* MaxCorr > 0: border pixels where guide and original differ by more than
   MaxCorr in some channel (a change of structure, not of lighting) pass
   no correction inwards, so the blend does not smear them *)
procedure PoissonBlendTol(W, H: Integer; const Orig, Guide: array of TPixel;
  const Region: array of Byte; var Dst: TPixelDynArray; Tol: Double; MaxCorr: Integer);
var
  Ctx: TBlendCtx;
  I, C, V: Integer;
  Any: Boolean;
  P: TPixel;
  Vals: array[0..3] of Integer;
begin
  SetLength(Dst, W * H);
  Ctx.W := W; Ctx.H := H;
  Ctx.Tol := Tol;
  SetLength(Ctx.Kind, W * H);
  SetLength(Ctx.PO, W * H);
  SetLength(Ctx.PG, W * H);
  Any := False;
  for I := 0 to W * H - 1 do
  begin
    Ctx.PO[I] := Premul(Orig[I]);
    Ctx.PG[I] := Premul(Guide[I]);
    if (MaxCorr > 0) and (Region[I] = 0) and
      ((Abs(Ctx.PO[I].B - Ctx.PG[I].B) > MaxCorr) or (Abs(Ctx.PO[I].G - Ctx.PG[I].G) > MaxCorr) or
       (Abs(Ctx.PO[I].R - Ctx.PG[I].R) > MaxCorr) or (Abs(Ctx.PO[I].A - Ctx.PG[I].A) > MaxCorr)) then
      Ctx.PG[I] := Ctx.PO[I];
    if Region[I] <> 0 then
    begin
      Ctx.Kind[I] := hkUnknown;
      Any := True;
    end
    else
      Ctx.Kind[I] := hkKnown;
  end;
  if not Any then
  begin
    for I := 0 to W * H - 1 do Dst[I] := Orig[I];
    Exit;
  end;
  HealParallel(BlendChannelJob, @Ctx, 4);
  HealLastStats.Iterations := Ctx.Iters[0];
  HealLastStats.Residual := 0;
  for C := 0 to 3 do
  begin
    if Ctx.Iters[C] > HealLastStats.Iterations then HealLastStats.Iterations := Ctx.Iters[C];
    if Ctx.Resid[C] > HealLastStats.Residual then HealLastStats.Residual := Ctx.Resid[C];
  end;
  for I := 0 to W * H - 1 do
  begin
    if Region[I] = 0 then
    begin
      Dst[I] := Orig[I];
      Continue;
    end;
    for C := 0 to 3 do
    begin
      V := Round(ChanOf(Ctx.PG[I], C) + Ctx.Res[C][I]);
      if V < 0 then V := 0 else if V > 255 then V := 255;
      Vals[C] := V;
    end;
    P.A := Vals[3];
    P.B := Min(Vals[0], Vals[3]);
    P.G := Min(Vals[1], Vals[3]);
    P.R := Min(Vals[2], Vals[3]);
    Dst[I] := Unpremul(P);
  end;
end;

(* ---------- healing brush ---------- *)

function CoverageBounds(W, H: Integer; const Cov: array of Byte): TIntRect;
var
  X, Y, X0, Y0, X1, Y1: Integer;
begin
  X0 := W; Y0 := H; X1 := -1; Y1 := -1;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if Cov[Y * W + X] <> 0 then
      begin
        if X < X0 then X0 := X;
        if X > X1 then X1 := X;
        if Y < Y0 then Y0 := Y;
        if Y > Y1 then Y1 := Y;
      end;
  if X1 < 0 then Result := IntRect(0, 0, 0, 0)
  else Result := IntRect(X0, Y0, X1 + 1, Y1 + 1);
end;

const
  HealMaxCorr = 96;

function HealRaster(Raster: TRaster; const Orig: array of TPixel; const Cov: array of Byte;
  DX, DY: Integer): TIntRect;
var
  W, H, CW, CH, X, Y, SX, SY, I, J: Integer;
  R: TIntRect;
  O, G, D: TPixelDynArray;
  Reg: THealByteArray;
begin
  W := Raster.Width; H := Raster.Height;
  R := CoverageBounds(W, H, Cov);
  Result := R;
  if RectIsEmpty(R) then Exit;
  R := IntersectIntRect(IntRect(R.Left - 1, R.Top - 1, R.Right + 1, R.Bottom + 1), IntRect(0, 0, W, H));
  Result := R;
  CW := RectWidth(R); CH := RectHeight(R);
  SetLength(O, CW * CH);
  SetLength(G, CW * CH);
  SetLength(Reg, CW * CH);
  for Y := 0 to CH - 1 do
    for X := 0 to CW - 1 do
    begin
      I := Y * CW + X;
      J := (Y + R.Top) * W + X + R.Left;
      O[I] := Orig[J];
      SX := X + R.Left + DX; SY := Y + R.Top + DY;
      if (SX >= 0) and (SY >= 0) and (SX < W) and (SY < H) then
      begin
        G[I] := Orig[SY * W + SX];
        Reg[I] := Cov[J];
      end
      else
      begin
        G[I] := Orig[J];
        Reg[I] := 0;
      end;
    end;
  (* border pixels where source and original differ by far more than a
     change of lighting (e.g. the source overlaps the blemish) pass no
     correction, so one bad edge cannot wash out the whole stroke *)
  PoissonBlendTol(CW, CH, O, G, Reg, D, 1E-5, HealMaxCorr);
  for Y := 0 to CH - 1 do
    for X := 0 to CW - 1 do
    begin
      I := Y * CW + X;
      if Reg[I] <> 0 then
        Raster.Data[(Y + R.Top) * W + X + R.Left] := MixStraight(O[I], D[I], Reg[I]);
    end;
end;

(* ---------- PatchMatch inpainting ---------- *)

const
  PR = HealPatchRadius;
  PS = 2 * HealPatchRadius + 1;
  PN = PS * PS;
  MaxBias = 6;
  StripeRows = 16;

type
  TPMLevel = class
  public
    W, H: Integer;
    Img: TPixelDynArray;          (* premultiplied, hole = current estimate *)
    Hole: THealByteArray;          (* 1 = hole *)
    SrcOK: THealByteArray;         (* 1 = may be sampled *)
    Valid: THealByteArray;         (* 1 = valid source patch centre *)
    ValidList: THealIntArray;      (* subsample of the valid centres *)
    ValidCount: Integer;
    HX0, HY0, HX1, HY1: Integer;   (* hole bbox, inclusive *)
    TX0, TY0, TW, TH: Integer;     (* target bbox (hole bbox + PR) *)
    IsT: THealByteArray;           (* TW*TH, 1 = target *)
    NNF, Dist, Bias: THealIntArray;(* TW*TH *)
    Wt: THealFloatArray;           (* TW*TH, vote weights *)
    SumS: array[0..2] of array of Word; (* W*H, source patch sums (colour adaptation) *)
    SumT: array[0..2] of THealIntArray; (* TW*TH, target patch sums *)
    CntT: THealIntArray;           (* TW*TH, in-image pixel count of the target patch *)
    NTargets: Integer;
    procedure BuildValid(Adapt: Boolean);
    procedure BuildTargets;
  end;

  TPMContext = class
  public
    L: TPMLevel;
    Level: Integer;
    Iter: Cardinal;
    Seed: Cardinal;
    Adapt: Boolean;
    Uniform: Boolean;
    Reverse: Boolean;
    SearchRadius: Integer;
    NStripes: Integer;
    PrevNNF, PrevBias: THealIntArray;
    Guide: TPixelDynArray;         (* finest level: voted texture incl. 1 px ring *)
    GuideOn: Boolean;
    VoteChunks: Integer;
  end;

procedure TPMLevel.BuildValid(Adapt: Boolean);
var
  Bad, Dil: THealByteArray;
  I, X, Y, C, Step, K, DX, DY: Integer;
  S: Integer;
  RowS: array of Integer;
begin
  SetLength(Bad, W * H);
  for I := 0 to W * H - 1 do Bad[I] := Ord((SrcOK[I] = 0) or (Hole[I] <> 0));
  DilateBox(W, H, PR, Bad, Dil);
  SetLength(Valid, W * H);
  ValidCount := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      if (X >= PR) and (Y >= PR) and (X < W - PR) and (Y < H - PR) and (Dil[I] = 0) then
      begin
        Valid[I] := 1;
        Inc(ValidCount);
      end
      else
        Valid[I] := 0;
    end;
  Step := Max(1, ValidCount div 65536);
  SetLength(ValidList, (ValidCount + Step - 1) div Step);
  K := 0; C := 0;
  for I := 0 to W * H - 1 do
    if Valid[I] <> 0 then
    begin
      if (C mod Step = 0) and (K < Length(ValidList)) then
      begin
        ValidList[K] := I;
        Inc(K);
      end;
      Inc(C);
    end;
  SetLength(ValidList, K);
  if Adapt then
  begin
    (* box sums of the source pixels over each valid centre's patch *)
    SetLength(RowS, W);
    for C := 0 to 2 do
    begin
      SetLength(SumS[C], W * H);
      for Y := PR to H - 1 - PR do
      begin
        for X := 0 to W - 1 do
        begin
          S := 0;
          for DY := -PR to PR do S := S + ChanOf(Img[(Y + DY) * W + X], C);
          RowS[X] := S;
        end;
        S := 0;
        for DX := 0 to PS - 1 do if DX < W then S := S + RowS[DX];
        for X := PR to W - 1 - PR do
        begin
          if Valid[Y * W + X] <> 0 then SumS[C][Y * W + X] := S;
          if X + PR + 1 < W then S := S + RowS[X + PR + 1] - RowS[X - PR];
        end;
      end;
    end;
  end;
end;

procedure TPMLevel.BuildTargets;
var
  X, Y, I: Integer;
  Dil, Crop: THealByteArray;
begin
  HX0 := W; HY0 := H; HX1 := -1; HY1 := -1;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if Hole[Y * W + X] <> 0 then
      begin
        if X < HX0 then HX0 := X;
        if X > HX1 then HX1 := X;
        if Y < HY0 then HY0 := Y;
        if Y > HY1 then HY1 := Y;
      end;
  TX0 := Max(0, HX0 - PR); TY0 := Max(0, HY0 - PR);
  TW := Min(W - 1, HX1 + PR) - TX0 + 1;
  TH := Min(H - 1, HY1 + PR) - TY0 + 1;
  (* the target box holds every pixel within PR of the hole *)
  SetLength(Crop, TW * TH);
  for Y := 0 to TH - 1 do
    for X := 0 to TW - 1 do
      Crop[Y * TW + X] := Hole[(Y + TY0) * W + X + TX0];
  DilateBox(TW, TH, PR, Crop, Dil);
  Crop := nil;
  IsT := Dil;
  NTargets := 0;
  for I := 0 to TW * TH - 1 do
    if IsT[I] <> 0 then Inc(NTargets);
  SetLength(NNF, TW * TH);
  SetLength(Dist, TW * TH);
  SetLength(Bias, TW * TH);
  SetLength(Wt, TW * TH);
  for I := 0 to TW * TH - 1 do
  begin
    NNF[I] := -1;
    Dist[I] := MaxInt;
    Bias[I] := $808080;
    Wt[I] := 1;
  end;
end;

function PackBias(B0, B1, B2: Integer): Integer; inline;
begin
  Result := (B0 + 128) or ((B1 + 128) shl 8) or ((B2 + 128) shl 16);
end;

(* SSD between the target patch at (TX, TY) and the source patch centred
   on SC, with the colour bias for adaptive matching; stops early once it
   exceeds Best. *)
function PatchDist(C: TPMContext; TX, TY, SC, Best: Integer; out PB: Integer): Integer;
var
  L: TPMLevel;
  W, SX, SY, DX, DY, X, Y, S, B0, B1, B2, D, TI, N: Integer;
  TP, SP: PPixel;
begin
  L := C.L;
  W := L.W;
  SX := SC mod W; SY := SC div W;
  B0 := 0; B1 := 0; B2 := 0;
  if C.Adapt then
  begin
    TI := (TY - L.TY0) * L.TW + TX - L.TX0;
    N := L.CntT[TI];
    if N > 0 then
    begin
      B0 := EnsureRange(Round(L.SumT[0][TI] / N - L.SumS[0][SC] / PN), -MaxBias, MaxBias);
      B1 := EnsureRange(Round(L.SumT[1][TI] / N - L.SumS[1][SC] / PN), -MaxBias, MaxBias);
      B2 := EnsureRange(Round(L.SumT[2][TI] / N - L.SumS[2][SC] / PN), -MaxBias, MaxBias);
    end;
  end;
  PB := PackBias(B0, B1, B2);
  S := 0;
  if (TX >= PR) and (TY >= PR) and (TX < W - PR) and (TY < L.H - PR) then
  begin
    for DY := -PR to PR do
    begin
      TP := @L.Img[(TY + DY) * W + TX - PR];
      SP := @L.Img[(SY + DY) * W + SX - PR];
      for DX := 0 to PS - 1 do
      begin
        D := Integer(TP^.B) - SP^.B - B0; S := S + D * D;
        D := Integer(TP^.G) - SP^.G - B1; S := S + D * D;
        D := Integer(TP^.R) - SP^.R - B2; S := S + D * D;
        D := Integer(TP^.A) - SP^.A; S := S + D * D;
        Inc(TP); Inc(SP);
      end;
      if S >= Best then Exit(S);
    end;
  end
  else
  begin
    for DY := -PR to PR do
    begin
      Y := TY + DY;
      if (Y < 0) or (Y >= L.H) then Continue;
      for DX := -PR to PR do
      begin
        X := TX + DX;
        if (X < 0) or (X >= W) then Continue;
        TP := @L.Img[Y * W + X];
        SP := @L.Img[(SY + DY) * W + SX + DX];
        D := Integer(TP^.B) - SP^.B - B0; S := S + D * D;
        D := Integer(TP^.G) - SP^.G - B1; S := S + D * D;
        D := Integer(TP^.R) - SP^.R - B2; S := S + D * D;
        D := Integer(TP^.A) - SP^.A; S := S + D * D;
      end;
      if S >= Best then Exit(S);
    end;
  end;
  Result := S;
end;

procedure StripeRange(C: TPMContext; Item: Integer; out Y0, Y1: Integer);
begin
  Y0 := (C.L.TH * Item) div C.NStripes;
  Y1 := (C.L.TH * (Item + 1)) div C.NStripes;
end;

(* target patch sums for colour adaptation, and full distances of the
   current NNF on the current image *)
procedure JobDistances(Ctx: Pointer; Item: Integer);
var
  C: TPMContext;
  L: TPMLevel;
  Y0, Y1, X, Y, I, TX, TY, DX, DY, N, S0, S1, S2, PB: Integer;
  P: TPixel;
begin
  C := TPMContext(Ctx);
  L := C.L;
  StripeRange(C, Item, Y0, Y1);
  for Y := Y0 to Y1 - 1 do
    for X := 0 to L.TW - 1 do
    begin
      I := Y * L.TW + X;
      if L.IsT[I] = 0 then Continue;
      TX := X + L.TX0; TY := Y + L.TY0;
      if C.Adapt then
      begin
        N := 0; S0 := 0; S1 := 0; S2 := 0;
        for DY := -PR to PR do
        begin
          if (TY + DY < 0) or (TY + DY >= L.H) then Continue;
          for DX := -PR to PR do
          begin
            if (TX + DX < 0) or (TX + DX >= L.W) then Continue;
            P := L.Img[(TY + DY) * L.W + TX + DX];
            Inc(S0, P.B); Inc(S1, P.G); Inc(S2, P.R);
            Inc(N);
          end;
        end;
        L.SumT[0][I] := S0; L.SumT[1][I] := S1; L.SumT[2][I] := S2;
        L.CntT[I] := N;
      end;
      if L.NNF[I] >= 0 then
        L.Dist[I] := PatchDist(C, TX, TY, L.NNF[I], MaxInt, PB)
      else
        L.Dist[I] := MaxInt;
      if L.NNF[I] >= 0 then L.Bias[I] := PB;
    end;
end;

procedure TryCand(C: TPMContext; I, TX, TY, Cand: Integer);
var
  D, PB: Integer;
  L: TPMLevel;
begin
  L := C.L;
  if (Cand < 0) or (Cand >= L.W * L.H) or (L.Valid[Cand] = 0) or (Cand = L.NNF[I]) then Exit;
  D := PatchDist(C, TX, TY, Cand, L.Dist[I], PB);
  if D < L.Dist[I] then
  begin
    L.Dist[I] := D;
    L.NNF[I] := Cand;
    L.Bias[I] := PB;
  end;
end;

procedure JobPatchMatch(Ctx: Pointer; Item: Integer);
var
  C: TPMContext;
  L: TPMLevel;
  Y0, Y1, X, Y, I, TX, TY, NI, M, MX, MY, R, CX, CY, YS, XS, XE, YE, St: Integer;
  Rng: Cardinal;

  function NeighbourMatch(NX, NY: Integer): Integer;
  var
    J: Integer;
  begin
    Result := -1;
    if (NX < 0) or (NY < 0) or (NX >= L.TW) or (NY >= L.TH) then Exit;
    J := NY * L.TW + NX;
    if L.IsT[J] = 0 then Exit;
    if (NY < Y0) or (NY >= Y1) then Result := C.PrevNNF[J]
    else Result := L.NNF[J];
  end;

begin
  C := TPMContext(Ctx);
  L := C.L;
  StripeRange(C, Item, Y0, Y1);
  if C.Reverse then
  begin
    YS := Y1 - 1; YE := Y0 - 1; St := -1;
  end
  else
  begin
    YS := Y0; YE := Y1; St := 1;
  end;
  Y := YS;
  while Y <> YE do
  begin
    if C.Reverse then begin XS := L.TW - 1; XE := -1; end
    else begin XS := 0; XE := L.TW; end;
    X := XS;
    while X <> XE do
    begin
      I := Y * L.TW + X;
      if L.IsT[I] <> 0 then
      begin
        TX := X + L.TX0; TY := Y + L.TY0;
        (* propagation *)
        NI := NeighbourMatch(X - St, Y);
        if NI >= 0 then
        begin
          MX := NI mod L.W + St;
          if (MX >= 0) and (MX < L.W) then TryCand(C, I, TX, TY, NI + St);
        end;
        NI := NeighbourMatch(X, Y - St);
        if NI >= 0 then
        begin
          MY := NI div L.W + St;
          if (MY >= 0) and (MY < L.H) then TryCand(C, I, TX, TY, NI + St * L.W);
        end;
        (* random search *)
        Rng := RngSeed(C.Seed, C.Level, C.Iter, I);
        if Length(L.ValidList) > 0 then
          TryCand(C, I, TX, TY, L.ValidList[RngBelow(Rng, Length(L.ValidList))]);
        M := L.NNF[I];
        if M >= 0 then
        begin
          MX := M mod L.W; MY := M div L.W;
          R := C.SearchRadius;
          while R >= 1 do
          begin
            CX := EnsureRange(MX + RngBelow(Rng, 2 * R + 1) - R, 0, L.W - 1);
            CY := EnsureRange(MY + RngBelow(Rng, 2 * R + 1) - R, 0, L.H - 1);
            TryCand(C, I, TX, TY, CY * L.W + CX);
            R := R div 2;
          end;
        end;
      end;
      Inc(X, St);
    end;
    Inc(Y, St);
  end;
end;

(* vote: Item = chunk of hole rows; writes the hole pixels of L.Img (and,
   with GuideOn, the guide incl. a 1-pixel ring around the hole) *)
procedure JobVote(Ctx: Pointer; Item: Integer);
var
  C: TPMContext;
  L: TPMLevel;
  RY0, RY1, X, Y, DX, DY, QX, QY, QI, S, SP, BI, I: Integer;
  A0, A1, A2, A3, WS, Wq, V: Double;
  P, Q: TPixel;
  IsHole, IsRing: Boolean;
  Vals: array[0..3] of Integer;
begin
  C := TPMContext(Ctx);
  L := C.L;
  RY0 := L.HY0 - 1 + ((L.HY1 - L.HY0 + 3) * Item) div C.VoteChunks;
  RY1 := L.HY0 - 1 + ((L.HY1 - L.HY0 + 3) * (Item + 1)) div C.VoteChunks;
  for Y := RY0 to RY1 - 1 do
  begin
    if (Y < 0) or (Y >= L.H) then Continue;
    for X := L.HX0 - 1 to L.HX1 + 1 do
    begin
      if (X < 0) or (X >= L.W) then Continue;
      I := Y * L.W + X;
      IsHole := L.Hole[I] <> 0;
      IsRing := False;
      if not IsHole then
      begin
        if not C.GuideOn then Continue;
        IsRing := ((X > 0) and (L.Hole[I - 1] <> 0)) or ((X < L.W - 1) and (L.Hole[I + 1] <> 0)) or
          ((Y > 0) and (L.Hole[I - L.W] <> 0)) or ((Y < L.H - 1) and (L.Hole[I + L.W] <> 0));
        if not IsRing then Continue;
      end;
      A0 := 0; A1 := 0; A2 := 0; A3 := 0; WS := 0;
      for DY := -PR to PR do
      begin
        QY := Y - DY - L.TY0;
        if (QY < 0) or (QY >= L.TH) then Continue;
        for DX := -PR to PR do
        begin
          QX := X - DX - L.TX0;
          if (QX < 0) or (QX >= L.TW) then Continue;
          QI := QY * L.TW + QX;
          S := L.NNF[QI];
          if S < 0 then Continue;
          SP := S + DY * L.W + DX;
          Q := L.Img[SP];
          if C.Uniform then Wq := 1 else Wq := L.Wt[QI];
          BI := L.Bias[QI];
          A0 := A0 + Wq * (Q.B + (BI and $FF) - 128);
          A1 := A1 + Wq * (Q.G + ((BI shr 8) and $FF) - 128);
          A2 := A2 + Wq * (Q.R + ((BI shr 16) and $FF) - 128);
          A3 := A3 + Wq * Q.A;
          WS := WS + Wq;
        end;
      end;
      if WS <= 0 then Continue;
      V := 1 / WS;
      Vals[0] := EnsureRange(Round(A0 * V), 0, 255);
      Vals[1] := EnsureRange(Round(A1 * V), 0, 255);
      Vals[2] := EnsureRange(Round(A2 * V), 0, 255);
      Vals[3] := EnsureRange(Round(A3 * V), 0, 255);
      P.A := Vals[3];
      P.B := Min(Vals[0], Vals[3]);
      P.G := Min(Vals[1], Vals[3]);
      P.R := Min(Vals[2], Vals[3]);
      if C.GuideOn then C.Guide[I] := P;
      if IsHole then L.Img[I] := P;
    end;
  end;
end;

procedure ComputeWeights(L: TPMLevel);
var
  I, N: Integer;
  S, Sig, D: Double;
begin
  S := 0; N := 0;
  for I := 0 to L.TW * L.TH - 1 do
    if (L.IsT[I] <> 0) and (L.NNF[I] >= 0) and (L.Dist[I] < MaxInt) then
    begin
      S := S + L.Dist[I] / (4.0 * PN);
      Inc(N);
    end;
  if N > 0 then Sig := S / N else Sig := 1;
  if Sig < 1 then Sig := 1;
  for I := 0 to L.TW * L.TH - 1 do
    if (L.IsT[I] <> 0) and (L.NNF[I] >= 0) and (L.Dist[I] < MaxInt) then
    begin
      D := L.Dist[I] / (4.0 * PN);
      L.Wt[I] := Exp(-D / (0.5 * Sig)) + 1E-6;
    end
    else
      L.Wt[I] := 0;
end;

(* coarse level: 2x2 average (premultiplied) of the non-hole children *)
function Downsample(F: TPMLevel): TPMLevel;
var
  C: TPMLevel;
  X, Y, DX, DY, I, N, NH, S0, S1, S2, S3, OK, Cnt: Integer;
  P: TPixel;
begin
  C := TPMLevel.Create;
  C.W := (F.W + 1) div 2;
  C.H := (F.H + 1) div 2;
  SetLength(C.Img, C.W * C.H);
  SetLength(C.Hole, C.W * C.H);
  SetLength(C.SrcOK, C.W * C.H);
  for Y := 0 to C.H - 1 do
    for X := 0 to C.W - 1 do
    begin
      N := 0; NH := 0; OK := 1; Cnt := 0;
      S0 := 0; S1 := 0; S2 := 0; S3 := 0;
      for DY := 0 to 1 do
        for DX := 0 to 1 do
        begin
          if (2 * X + DX >= F.W) or (2 * Y + DY >= F.H) then Continue;
          I := (2 * Y + DY) * F.W + 2 * X + DX;
          Inc(Cnt);
          if F.Hole[I] <> 0 then
          begin
            Inc(NH);
            OK := 0;
            Continue;
          end;
          if F.SrcOK[I] = 0 then OK := 0;
          P := F.Img[I];
          Inc(S0, P.B); Inc(S1, P.G); Inc(S2, P.R); Inc(S3, P.A);
          Inc(N);
        end;
      I := Y * C.W + X;
      C.Hole[I] := Ord(NH > 0);
      C.SrcOK[I] := OK;
      if (Cnt < 4) then C.SrcOK[I] := 0;
      if N > 0 then
      begin
        P.B := (S0 + N div 2) div N; P.G := (S1 + N div 2) div N;
        P.R := (S2 + N div 2) div N; P.A := (S3 + N div 2) div N;
      end
      else
      begin
        P.B := 0; P.G := 0; P.R := 0; P.A := 0;
      end;
      C.Img[I] := P;
    end;
  Result := C;
end;

procedure LaplaceFillHole(L: TPMLevel);
var
  Kind: THealByteArray;
  U, Empty: THealDoubleArray;
  I, Ch, It, V: Integer;
  Vals: array of array of Integer;
  P: TPixel;
begin
  SetLength(Kind, L.W * L.H);
  for I := 0 to L.W * L.H - 1 do
    if L.Hole[I] <> 0 then Kind[I] := hkUnknown else Kind[I] := hkKnown;
  SetLength(U, L.W * L.H);
  SetLength(Vals, 4, L.W * L.H);
  Empty := nil;
  for Ch := 0 to 3 do
  begin
    for I := 0 to L.W * L.H - 1 do
      if Kind[I] = hkKnown then U[I] := ChanOf(L.Img[I], Ch) else U[I] := 0;
    SolvePoisson(L.W, L.H, Kind, U, Empty, 1E-4, 500, True, It);
    for I := 0 to L.W * L.H - 1 do
    begin
      V := Round(U[I]);
      if V < 0 then V := 0 else if V > 255 then V := 255;
      Vals[Ch][I] := V;
    end;
  end;
  for I := 0 to L.W * L.H - 1 do
    if L.Hole[I] <> 0 then
    begin
      P.A := Vals[3][I];
      P.B := Min(Vals[0][I], P.A);
      P.G := Min(Vals[1][I], P.A);
      P.R := Min(Vals[2][I], P.A);
      L.Img[I] := P;
    end;
end;

(* Onion-peel initialisation of the coarsest level: the hole is filled
   layer by layer from its border inwards; each pixel takes the centre of
   the source patch that best matches the pixels already known around it.
   A layer is computed from the state before it, so the result does not
   depend on the thread count. *)
type
  TOnionCtx = class
  public
    L: TPMLevel;
    Known: THealByteArray;
    Layer: THealIntArray;
    Cands: THealIntArray;
    Out_: TPixelDynArray;
    Adapt: Boolean;
    Chunks: Integer;
  end;

procedure JobOnion(Ctx: Pointer; Item: Integer);
var
  C: TOnionCtx;
  L: TPMLevel;
  I0, I1, I, P, PX, PY, K, S, Best, BestS, D, DX, DY, X, Y, N, Ch: Integer;
  ST: array[0..2] of Integer;
  B: array[0..2] of Integer;
  BestB: array[0..2] of Integer;
  T, Q: TPixel;
  Offs: array[0..PN - 1] of Integer;
  OffT: array[0..PN - 1] of Integer;
  NO: Integer;
begin
  C := TOnionCtx(Ctx);
  L := C.L;
  I0 := (Length(C.Layer) * Item) div C.Chunks;
  I1 := (Length(C.Layer) * (Item + 1)) div C.Chunks;
  for I := I0 to I1 - 1 do
  begin
    P := C.Layer[I];
    PX := P mod L.W; PY := P div L.W;
    (* the known pixels of the target patch *)
    NO := 0;
    for DY := -PR to PR do
      for DX := -PR to PR do
      begin
        X := PX + DX; Y := PY + DY;
        if (X < 0) or (Y < 0) or (X >= L.W) or (Y >= L.H) then Continue;
        if C.Known[Y * L.W + X] = 0 then Continue;
        Offs[NO] := DY * L.W + DX;
        OffT[NO] := Y * L.W + X;
        Inc(NO);
      end;
    for Ch := 0 to 2 do ST[Ch] := 0;
    if C.Adapt then
      for K := 0 to NO - 1 do
      begin
        T := L.Img[OffT[K]];
        Inc(ST[0], T.B); Inc(ST[1], T.G); Inc(ST[2], T.R);
      end;
    Best := -1; BestS := MaxInt;
    BestB[0] := 0; BestB[1] := 0; BestB[2] := 0;
    for N := 0 to High(C.Cands) do
    begin
      S := C.Cands[N];
      B[0] := 0; B[1] := 0; B[2] := 0;
      if C.Adapt and (NO > 0) then
        (* as in PatchMatch: known target mean minus whole source patch mean *)
        for Ch := 0 to 2 do
          B[Ch] := EnsureRange(Round(ST[Ch] / NO - L.SumS[Ch][S] / PN), -MaxBias, MaxBias);
      D := 0;
      for K := 0 to NO - 1 do
      begin
        T := L.Img[OffT[K]];
        Q := L.Img[S + Offs[K]];
        D := D + Sqr(Integer(T.B) - Q.B - B[0]) + Sqr(Integer(T.G) - Q.G - B[1]) +
          Sqr(Integer(T.R) - Q.R - B[2]) + Sqr(Integer(T.A) - Q.A);
        if D >= BestS then Break;
      end;
      if D < BestS then
      begin
        BestS := D; Best := S;
        BestB[0] := B[0]; BestB[1] := B[1]; BestB[2] := B[2];
      end;
    end;
    if Best < 0 then
    begin
      C.Out_[I] := L.Img[P];
      Continue;
    end;
    Q := L.Img[Best];
    T.A := Q.A;
    T.B := Min(T.A, EnsureRange(Q.B + BestB[0], 0, 255));
    T.G := Min(T.A, EnsureRange(Q.G + BestB[1], 0, 255));
    T.R := Min(T.A, EnsureRange(Q.R + BestB[2], 0, 255));
    C.Out_[I] := T;
  end;
end;

procedure OnionFillHole(L: TPMLevel; Adapt: Boolean);
var
  C: TOnionCtx;
  I, X, Y, N, Step, K, Left: Integer;
begin
  C := TOnionCtx.Create;
  try
    C.L := L;
    C.Adapt := Adapt;
    SetLength(C.Known, L.W * L.H);
    Left := 0;
    for I := 0 to L.W * L.H - 1 do
    begin
      C.Known[I] := Ord(L.Hole[I] = 0);
      if L.Hole[I] <> 0 then Inc(Left);
    end;
    (* candidate centres, evenly spread: at most 4096, fewer for a large
       hole so the work stays bounded (about 4 million patch tests) *)
    N := Length(L.ValidList);
    K := EnsureRange(4000000 div Max(1, Left), 512, 4096);
    Step := Max(1, (N + K - 1) div K);
    SetLength(C.Cands, (N + Step - 1) div Step);
    K := 0;
    I := 0;
    while I < N do
    begin
      C.Cands[K] := L.ValidList[I];
      Inc(K);
      Inc(I, Step);
    end;
    SetLength(C.Cands, K);
    while Left > 0 do
    begin
      (* next layer: unknown pixels with a known 8-neighbour *)
      N := 0;
      SetLength(C.Layer, Left);
      for Y := L.HY0 to L.HY1 do
        for X := L.HX0 to L.HX1 do
        begin
          I := Y * L.W + X;
          if C.Known[I] <> 0 then Continue;
          if ((X > 0) and (C.Known[I - 1] <> 0)) or ((X < L.W - 1) and (C.Known[I + 1] <> 0)) or
            ((Y > 0) and (C.Known[I - L.W] <> 0)) or ((Y < L.H - 1) and (C.Known[I + L.W] <> 0)) or
            ((X > 0) and (Y > 0) and (C.Known[I - L.W - 1] <> 0)) or
            ((X < L.W - 1) and (Y > 0) and (C.Known[I - L.W + 1] <> 0)) or
            ((X > 0) and (Y < L.H - 1) and (C.Known[I + L.W - 1] <> 0)) or
            ((X < L.W - 1) and (Y < L.H - 1) and (C.Known[I + L.W + 1] <> 0)) then
          begin
            C.Layer[N] := I;
            Inc(N);
          end;
        end;
      if N = 0 then Break;   (* a hole with no known pixel at all *)
      SetLength(C.Layer, N);
      SetLength(C.Out_, N);
      C.Chunks := Max(1, Min(64, N div 16));
      HealParallel(JobOnion, C, C.Chunks);
      for I := 0 to N - 1 do
      begin
        L.Img[C.Layer[I]] := C.Out_[I];
        C.Known[C.Layer[I]] := 1;
      end;
      Dec(Left, N);
    end;
  finally
    C.Free;
  end;
end;

procedure RandomInit(L: TPMLevel; Seed: Cardinal; Level: Integer);
var
  I: Integer;
  Rng: Cardinal;
begin
  for I := 0 to L.TW * L.TH - 1 do
    if L.IsT[I] <> 0 then
    begin
      Rng := RngSeed(Seed, Level, $FFFFFFF0, I);
      L.NNF[I] := L.ValidList[RngBelow(Rng, Length(L.ValidList))];
    end
    else
      L.NNF[I] := -1;
end;

procedure UpsampleNNF(Cs, F: TPMLevel; Seed: Cardinal; Level: Integer);
var
  X, Y, I, CX, CY, CI, M, MX, MY, Cand: Integer;
  Rng: Cardinal;
begin
  for Y := 0 to F.TH - 1 do
    for X := 0 to F.TW - 1 do
    begin
      I := Y * F.TW + X;
      F.NNF[I] := -1;
      if F.IsT[I] = 0 then Continue;
      Cand := -1;
      CX := (X + F.TX0) div 2 - Cs.TX0;
      CY := (Y + F.TY0) div 2 - Cs.TY0;
      if (CX >= 0) and (CY >= 0) and (CX < Cs.TW) and (CY < Cs.TH) then
      begin
        CI := CY * Cs.TW + CX;
        M := Cs.NNF[CI];
        if M >= 0 then
        begin
          MX := 2 * (M mod Cs.W) + ((X + F.TX0) and 1);
          MY := 2 * (M div Cs.W) + ((Y + F.TY0) and 1);
          if (MX < F.W) and (MY < F.H) and (F.Valid[MY * F.W + MX] <> 0) then
            Cand := MY * F.W + MX
          else
          begin
            MX := 2 * (M mod Cs.W); MY := 2 * (M div Cs.W);
            if (MX < F.W) and (MY < F.H) and (F.Valid[MY * F.W + MX] <> 0) then
              Cand := MY * F.W + MX;
          end;
        end;
      end;
      if Cand < 0 then
      begin
        Rng := RngSeed(Seed, Level, $FFFFFFF1, I);
        Cand := F.ValidList[RngBelow(Rng, Length(F.ValidList))];
      end;
      F.NNF[I] := Cand;
      F.Bias[I] := $808080;
    end;
end;

function DoInpaint(W, H: Integer; var Pixels: TPixelDynArray;
  const Hole, Source: array of Byte; ColorAdapt: Boolean; Seed: Cardinal;
  Progress: THealProgress; WantNNF: Boolean; var NNF: THealIntArray): Boolean; forward;

function InpaintPatchMatch(W, H: Integer; var Pixels: TPixelDynArray;
  const Hole, Source: array of Byte; ColorAdapt: Boolean; Seed: Cardinal;
  Progress: THealProgress): Boolean;
var
  NNF: THealIntArray;
begin
  NNF := nil;
  Result := DoInpaint(W, H, Pixels, Hole, Source, ColorAdapt, Seed, Progress, False, NNF);
end;

function InpaintPatchMatchEx(W, H: Integer; var Pixels: TPixelDynArray;
  const Hole, Source: array of Byte; ColorAdapt: Boolean; Seed: Cardinal;
  Progress: THealProgress; var NNF: THealIntArray): Boolean;
begin
  Result := DoInpaint(W, H, Pixels, Hole, Source, ColorAdapt, Seed, Progress, True, NNF);
end;

function DoInpaint(W, H: Integer; var Pixels: TPixelDynArray;
  const Hole, Source: array of Byte; ColorAdapt: Boolean; Seed: Cardinal;
  Progress: THealProgress; WantNNF: Boolean; var NNF: THealIntArray): Boolean;
var
  Levels: array of TPMLevel;
  L, F: TPMLevel;
  NL, I, Lv, E, NEM, NPM, K, X, Y, HoleCnt, Pct: Integer;
  Ctx: TPMContext;
  Work, Done: Double;
  Orig, Guide, Res, Straight: TPixelDynArray;
  Reg: THealByteArray;
  Cancelled: Boolean;
  BX0, BY0, BW, BH, CoarseThick: Integer;
  KnownC: THealByteArray;
  DistC: THealIntArray;

  function Report(Units: Double): Boolean;
  begin
    Done := Done + Units;
    Result := True;
    if Assigned(Progress) then
    begin
      Pct := Min(99, Round(100 * Done / Max(1, Work)));
      Result := Progress(Pct);
    end;
  end;

  function EMCount(Lv, NLv: Integer): Integer;
  begin
    if Lv = NLv - 1 then
      (* the coarsest level grows the texture in from the border by about
         a patch radius per iteration, so the hole's thickness counts *)
      Result := Max(8, Min(30, CoarseThick div PR))
    else if Lv = 0 then Result := 2
    else Result := 4;
  end;

begin
  Result := False;
  FillChar(HealLastStats, SizeOf(HealLastStats), 0);
  HoleCnt := 0;
  for I := 0 to W * H - 1 do
    if Hole[I] <> 0 then Inc(HoleCnt);
  if HoleCnt = 0 then Exit;
  L := TPMLevel.Create;
  L.W := W; L.H := H;
  SetLength(L.Img, W * H);
  SetLength(L.Hole, W * H);
  SetLength(L.SrcOK, W * H);
  for I := 0 to W * H - 1 do
  begin
    L.Img[I] := Premul(Pixels[I]);
    L.Hole[I] := Ord(Hole[I] <> 0);
    L.SrcOK[I] := Ord((Source[I] <> 0) and (Hole[I] = 0));
  end;
  SetLength(Levels, 1);
  Levels[0] := L;
  Ctx := TPMContext.Create;
  try
    L.BuildValid(False);
    if L.ValidCount = 0 then Exit;
    L.ValidList := nil;
    L.Valid := nil;
    (* pyramid: coarsen until the hole is a few patches across *)
    while True do
    begin
      L.BuildTargets;
      if Max(L.HX1 - L.HX0, L.HY1 - L.HY0) + 1 <= 3 * PS then Break;
      if Min(L.W, L.H) div 2 < 4 * PS then Break;
      F := Downsample(L);
      F.BuildValid(False);
      (* stop when the sampling area gets too thin for whole patches at the
         coarser scale (normally the count of centres drops to a quarter) *)
      if (F.ValidCount < 64) or (F.ValidCount < L.ValidCount div 8) then
      begin
        F.Free;
        Break;
      end;
      F.Valid := nil;
      F.ValidList := nil;
      SetLength(Levels, Length(Levels) + 1);
      Levels[High(Levels)] := F;
      L := F;
    end;
    NL := Length(Levels);
    HealLastStats.Levels := NL;
    (* thickness of the coarsest hole: twice the largest distance from a
       hole pixel to the known area (a thin stroke needs few iterations) *)
    L := Levels[NL - 1];
    SetLength(KnownC, L.W * L.H);
    for I := 0 to L.W * L.H - 1 do KnownC[I] := Ord(L.Hole[I] = 0);
    ChamferDistance(L.W, L.H, KnownC, DistC);
    CoarseThick := 0;
    for I := 0 to L.W * L.H - 1 do
      if (L.Hole[I] <> 0) and (DistC[I] > CoarseThick) then CoarseThick := DistC[I];
    CoarseThick := Min(1000000, 2 * (CoarseThick div 3) + 1);
    KnownC := nil;
    DistC := nil;
    HealLastStats.Targets := Levels[0].NTargets;
    Work := 0;
    for Lv := 0 to NL - 1 do
      Work := Work + Levels[Lv].NTargets * EMCount(Lv, NL) * 3.0;
    (* progress units: one per target per EM iteration, x3 *)
    Done := 0;
    Ctx.Seed := Seed;
    Ctx.Adapt := ColorAdapt;
    Cancelled := False;
    for Lv := NL - 1 downto 0 do
    begin
      L := Levels[Lv];
      L.BuildValid(ColorAdapt);
      if Length(L.ValidList) = 0 then Exit;
      if ColorAdapt then
      begin
        for K := 0 to 2 do SetLength(L.SumT[K], L.TW * L.TH);
        SetLength(L.CntT, L.TW * L.TH);
      end;
      Ctx.L := L;
      Ctx.Level := Lv;
      Ctx.NStripes := Max(1, Min(64, L.TH div StripeRows));
      Ctx.VoteChunks := Max(1, Min(64, (L.HY1 - L.HY0 + 3) div 8));
      Ctx.GuideOn := False;
      if Lv = NL - 1 then
      begin
        (* smooth fill first (covers a hole with no known border), then
           onion-peel synthesis from the border inwards *)
        LaplaceFillHole(L);
        OnionFillHole(L, ColorAdapt);
        RandomInit(L, Seed, Lv);
      end
      else
      begin
        UpsampleNNF(Levels[Lv + 1], L, Seed, Lv);
        Levels[Lv + 1].Free;
        Levels[Lv + 1] := nil;
        Ctx.Uniform := True;
        HealParallel(JobVote, Ctx, Ctx.VoteChunks);
      end;
      NEM := EMCount(Lv, NL);
      (* the coarsest level searches the whole image; finer levels refine
         the upsampled field locally (plus one global sample per pass) *)
      if Lv = NL - 1 then Ctx.SearchRadius := Max(L.W, L.H)
      else Ctx.SearchRadius := 24;
      for E := 0 to NEM - 1 do
      begin
        HealParallel(JobDistances, Ctx, Ctx.NStripes);
        if Lv = NL - 1 then
        begin
          if E = 0 then NPM := 3 else NPM := 2;
        end
        else if E = 0 then NPM := 2
        else NPM := 1;
        for K := 0 to NPM - 1 do
        begin
          Ctx.Iter := Cardinal(E * 16 + K);
          Ctx.Reverse := Odd(K);
          Ctx.PrevNNF := Copy(L.NNF);
          HealParallel(JobPatchMatch, Ctx, Ctx.NStripes);
        end;
        Ctx.PrevNNF := nil;
        ComputeWeights(L);
        Ctx.Uniform := False;
        if (Lv = 0) and (E = NEM - 1) and ColorAdapt then
        begin
          Ctx.GuideOn := True;
          SetLength(Ctx.Guide, W * H);
          for I := 0 to W * H - 1 do Ctx.Guide[I] := L.Img[I];
        end;
        HealParallel(JobVote, Ctx, Ctx.VoteChunks);
        if not Report(L.NTargets * 3.0) then
        begin
          Cancelled := True;
          Break;
        end;
      end;
      if Cancelled then Exit;
      (* free the per-level helpers that the finer level will rebuild *)
      if Lv > 0 then
      begin
        L.Valid := nil;
        for K := 0 to 2 do L.SumS[K] := nil;
      end;
    end;
    L := Levels[0];
    (* NNF out, in full-image indices *)
    if WantNNF then
    begin
      SetLength(NNF, W * H);
      for I := 0 to W * H - 1 do NNF[I] := -1;
      for Y := 0 to L.TH - 1 do
        for X := 0 to L.TW - 1 do
          NNF[(Y + L.TY0) * W + X + L.TX0] := L.NNF[Y * L.TW + X];
    end;
    for Y := L.HY0 to L.HY1 do
      for X := L.HX0 to L.HX1 do
      begin
        I := Y * W + X;
        if L.Hole[I] <> 0 then L.Img[I] := Unpremul(L.Img[I]);
      end;
    Straight := L.Img;
    if ColorAdapt then
    begin
      (* Poisson blend of the synthesised texture into the hole border,
         over the hole's bounding box plus a 1 pixel ring *)
      BX0 := Max(0, L.HX0 - 1); BY0 := Max(0, L.HY0 - 1);
      BW := Min(W - 1, L.HX1 + 1) - BX0 + 1;
      BH := Min(H - 1, L.HY1 + 1) - BY0 + 1;
      SetLength(Orig, BW * BH);
      SetLength(Guide, BW * BH);
      SetLength(Reg, BW * BH);
      for Y := 0 to BH - 1 do
        for X := 0 to BW - 1 do
        begin
          I := (Y + BY0) * W + X + BX0;
          K := Y * BW + X;
          Orig[K] := Pixels[I];
          if L.Hole[I] <> 0 then Guide[K] := Straight[I]
          else Guide[K] := Unpremul(Ctx.Guide[I]);
          Reg[K] := L.Hole[I];
        end;
      Ctx.Guide := nil;
      (* the correction is smooth and small: a looser tolerance is plenty *)
      PoissonBlendTol(BW, BH, Orig, Guide, Reg, Res, 2E-4, 20);
      for Y := 0 to BH - 1 do
        for X := 0 to BW - 1 do
          if Reg[Y * BW + X] <> 0 then Pixels[(Y + BY0) * W + X + BX0] := Res[Y * BW + X];
    end
    else
      for Y := L.HY0 to L.HY1 do
        for X := L.HX0 to L.HX1 do
        begin
          I := Y * W + X;
          if L.Hole[I] <> 0 then Pixels[I] := Straight[I];
        end;
    if Assigned(Progress) then Progress(100);
    Result := True;
  finally
    for I := 0 to High(Levels) do Levels[I].Free;
    Ctx.Free;
  end;
end;

(* ---------- spot healing ---------- *)

const
  (* above this many pixels spot healing uses tiles with a source offset
     each (fast); below it, PatchMatch synthesis (better on rough texture) *)
  SpotPatchMatchMax = 40000;

(* Large spot-heal strokes: the coverage is cut into tiles, done in order.
   Each tile picks the source offset (on rings around it, then refined
   locally) whose pixels best match the tile's surroundings, then its
   pixels with a usable source (inside the image and already clean) are
   healed with a Poisson blend like the healing brush. Healed pixels become
   the border and the source of the following tiles; pixels left over get
   another pass, and any still left a smooth fill. *)
procedure SpotHealTiles(Raster: TRaster; const Orig: array of TPixel; const Cov: array of Byte;
  BrushSize: Single; const R: TIntRect);
const
  NAng = 16;
  MaxPass = 4;
var
  W, H, TS, TX, TY, X, Y, I, J, K, A, Ring, OX, OY, BestOX, BestOY: Integer;
  CW, CH, Pass, Left, Healed, BX, BY, RX, RY: Integer;
  Work: TPixelDynArray;
  Pending: THealByteArray;
  T, C: TIntRect;
  Score, BestScore: Double;
  O, G, D: TPixelDynArray;
  Reg: THealByteArray;
  Any, Last: Boolean;

  function InTile(X, Y: Integer): Boolean;
  begin
    InTile := (X >= T.Left) and (X < T.Right) and (Y >= T.Top) and (Y < T.Bottom);
  end;

  (* mean squared difference between the clean border pixels of crop C and
     the pixels at offset (OX, OY), plus a cost for the share of the tile's
     pixels whose source is unusable (they wait for a later pass) *)
  function OffsetScore(OX, OY: Integer): Double;
  var
    X, Y, I, J, N, Bad, NP: Integer;
    P, Q: TPixel;
    S: Double;
  begin
    S := 0; N := 0; Bad := 0; NP := 0;
    Y := C.Top;
    while Y < C.Bottom do
    begin
      X := C.Left;
      while X < C.Right do
      begin
        I := Y * W + X;
        if (Pending[I] <> 0) and InTile(X, Y) then Inc(NP);
        if (X + OX < 0) or (Y + OY < 0) or (X + OX >= W) or (Y + OY >= H) then
        begin
          if (Pending[I] <> 0) and InTile(X, Y) then Inc(Bad);
        end
        else
        begin
          J := I + OY * W + OX;
          if Pending[I] <> 0 then
          begin
            if (Pending[J] <> 0) and InTile(X, Y) then Inc(Bad);
          end
          else if (Cov[I] = 0) and (Pending[J] = 0) then
          begin
            P := Work[I]; Q := Work[J];
            S := S + Sqr(Integer(P.B) - Q.B) + Sqr(Integer(P.G) - Q.G) +
              Sqr(Integer(P.R) - Q.R) + Sqr(Integer(P.A) - Q.A);
            Inc(N);
          end;
        end;
        Inc(X, 2);
      end;
      Inc(Y, 2);
    end;
    if N > 0 then S := S / N else S := 2E5;
    (* all unusable costs like a mismatch of about 30 levels per channel *)
    OffsetScore := S + 4000.0 * Bad / Max(1, NP);
  end;

begin
  W := Raster.Width; H := Raster.Height;
  SetLength(Work, W * H);
  for I := 0 to W * H - 1 do Work[I] := Orig[I];
  SetLength(Pending, W * H);
  Left := 0;
  for I := 0 to W * H - 1 do
  begin
    Pending[I] := Ord(Cov[I] <> 0);
    Inc(Left, Pending[I]);
  end;
  TS := Max(24, Round(3 * BrushSize));
  for Pass := 0 to MaxPass - 1 do
  begin
    if Left = 0 then Break;
    (* the last pass fills whatever is left smoothly from its border *)
    Last := Pass = MaxPass - 1;
    Healed := 0;
    TY := R.Top;
    while TY < R.Bottom do
    begin
      TX := R.Left;
      while TX < R.Right do
      begin
        T := IntersectIntRect(IntRect(TX, TY, TX + TS, TY + TS), R);
        (* the tile's pending pixels and their bounds *)
        C := IntRect(T.Right, T.Bottom, T.Left - 1, T.Top - 1);
        Any := False;
        for Y := T.Top to T.Bottom - 1 do
          for X := T.Left to T.Right - 1 do
            if Pending[Y * W + X] <> 0 then
            begin
              Any := True;
              if X < C.Left then C.Left := X;
              if Y < C.Top then C.Top := Y;
              if X >= C.Right then C.Right := X + 1;
              if Y >= C.Bottom then C.Bottom := Y + 1;
            end;
        if Any then
        begin
          (* crop: the pending pixels plus a 4 pixel border for matching *)
          C := IntersectIntRect(IntRect(C.Left - 4, C.Top - 4, C.Right + 4, C.Bottom + 4), IntRect(0, 0, W, H));
          BestOX := 0; BestOY := 0;
          if not Last then
          begin
            BestScore := 1E30;
            (* rings at 1.1 to 2.85 brush sizes: just clear of a stroke that
               thick, and still close by *)
            for K := 1 to 6 do
            begin
              Ring := Round((0.75 + 0.35 * K) * Max(4, BrushSize));
              for A := 0 to NAng - 1 do
              begin
                OX := Round(Ring * Cos(2 * Pi * A / NAng));
                OY := Round(Ring * Sin(2 * Pi * A / NAng));
                Score := OffsetScore(OX, OY);
                if Score < BestScore then
                begin
                  BestScore := Score; BestOX := OX; BestOY := OY;
                end;
              end;
            end;
            (* refine around the best ring offset (lines up fine texture) *)
            BX := BestOX; BY := BestOY;
            for RY := -4 to 4 do
              for RX := -4 to 4 do
              begin
                if (RX = 0) and (RY = 0) then Continue;
                Score := OffsetScore(BX + RX, BY + RY);
                if Score < BestScore then
                begin
                  BestScore := Score; BestOX := BX + RX; BestOY := BY + RY;
                end;
              end;
          end;
          (* Poisson heal of the tile's pending pixels from that offset *)
          CW := RectWidth(C); CH := RectHeight(C);
          SetLength(O, CW * CH);
          SetLength(G, CW * CH);
          SetLength(Reg, CW * CH);
          for Y := 0 to CH - 1 do
            for X := 0 to CW - 1 do
            begin
              K := Y * CW + X;
              I := (Y + C.Top) * W + X + C.Left;
              O[K] := Work[I];
              G[K] := Work[I];   (* no correction from pixels without a source *)
              Reg[K] := 0;
              if Last then
              begin
                if (Pending[I] <> 0) and InTile(X + C.Left, Y + C.Top) then Reg[K] := 255;
                Continue;
              end;
              if (X + C.Left + BestOX < 0) or (Y + C.Top + BestOY < 0) or
                (X + C.Left + BestOX >= W) or (Y + C.Top + BestOY >= H) then Continue;
              J := I + BestOY * W + BestOX;
              if Pending[J] <> 0 then Continue;
              if Pending[I] = 0 then
                G[K] := Work[J]
              else if InTile(X + C.Left, Y + C.Top) then
              begin
                G[K] := Work[J];
                Reg[K] := 255;
              end;
            end;
          if Last then
            (* smooth fill: the guide is flat, so the result is harmonic *)
            for K := 0 to CW * CH - 1 do
              if Reg[K] <> 0 then G[K] := MakePixel(0, 0, 0, 0);
          PoissonBlendTol(CW, CH, O, G, Reg, D, 1E-4, HealMaxCorr);
          for Y := 0 to CH - 1 do
            for X := 0 to CW - 1 do
            begin
              K := Y * CW + X;
              if Reg[K] = 0 then Continue;
              I := (Y + C.Top) * W + X + C.Left;
              Work[I] := D[K];
              Pending[I] := 0;
              Inc(Healed);
              Raster.Data[I] := MixStraight(Orig[I], D[K], Cov[I]);
            end;
        end;
        Inc(TX, TS);
      end;
      Inc(TY, TS);
    end;
    Dec(Left, Healed);
  end;
end;

function SpotHealRaster(Raster: TRaster; const Orig: array of TPixel; const Cov: array of Byte;
  BrushSize: Single; Seed: Cardinal): TIntRect;
var
  W, H, CW, CH, Ring, X, Y, I, J, Tries, N: Integer;
  R, C: TIntRect;
  Px: TPixelDynArray;
  HoleA, Src: THealByteArray;
  Dist: THealIntArray;
  OK: Boolean;
begin
  W := Raster.Width; H := Raster.Height;
  R := CoverageBounds(W, H, Cov);
  Result := R;
  if RectIsEmpty(R) then Exit;
  N := 0;
  for Y := R.Top to R.Bottom - 1 do
    for X := R.Left to R.Right - 1 do
      if Cov[Y * W + X] <> 0 then Inc(N);
  if N > SpotPatchMatchMax then
  begin
    (* no synthesis: HealLastStats.Levels stays 0 *)
    FillChar(HealLastStats, SizeOf(HealLastStats), 0);
    SpotHealTiles(Raster, Orig, Cov, BrushSize, R);
    Exit;
  end;
  Ring := Max(10, Round(BrushSize));
  OK := False;
  for Tries := 0 to 2 do
  begin
    C := IntersectIntRect(IntRect(R.Left - Ring - PR - 1, R.Top - Ring - PR - 1,
      R.Right + Ring + PR + 1, R.Bottom + Ring + PR + 1), IntRect(0, 0, W, H));
    CW := RectWidth(C); CH := RectHeight(C);
    SetLength(Px, CW * CH);
    SetLength(HoleA, CW * CH);
    for Y := 0 to CH - 1 do
      for X := 0 to CW - 1 do
      begin
        I := Y * CW + X;
        J := (Y + C.Top) * W + X + C.Left;
        Px[I] := Orig[J];
        HoleA[I] := Ord(Cov[J] <> 0);
      end;
    ChamferDistance(CW, CH, HoleA, Dist);
    SetLength(Src, CW * CH);
    for I := 0 to CW * CH - 1 do
      Src[I] := Ord((HoleA[I] = 0) and (Dist[I] <= 3 * (Ring + PR)));
    if InpaintPatchMatch(CW, CH, Px, HoleA, Src, True, Seed, nil) then
    begin
      OK := True;
      Break;
    end;
    Ring := Ring * 2;
  end;
  if not OK then
  begin
    Result := IntRect(0, 0, 0, 0);
    Exit;
  end;
  for Y := 0 to CH - 1 do
    for X := 0 to CW - 1 do
    begin
      I := Y * CW + X;
      J := (Y + C.Top) * W + X + C.Left;
      if Cov[J] <> 0 then Raster.Data[J] := MixStraight(Orig[J], Px[I], Cov[J]);
    end;
end;

(* ---------- content-aware fill ---------- *)

function ContentAwareFill(Raster: TRaster; Mask: TMask; OffX, OffY: Integer;
  const Opt: TContentFillOptions; Progress: THealProgress): Boolean;
var
  W, H, X, Y, DX, DY, I, J, CW, CH, Margin: Integer;
  M: THealByteArray;
  HB: TIntRect;
  C: TIntRect;
  Px: TPixelDynArray;
  HoleA, Src: THealByteArray;
  Dist: THealIntArray;
  Row: PByte;
begin
  Result := False;
  if (Raster = nil) or (Mask = nil) then Exit;
  W := Raster.Width; H := Raster.Height;
  SetLength(M, W * H);
  HB := IntRect(W, H, -1, -1);
  for Y := 0 to H - 1 do
  begin
    DY := Y + OffY;
    if (DY < 0) or (DY >= Mask.Height) then Continue;
    Row := Mask.RowPtr(DY);
    for X := 0 to W - 1 do
    begin
      DX := X + OffX;
      if (DX < 0) or (DX >= Mask.Width) then Continue;
      I := PByte(NativeUInt(Row) + NativeUInt(DX))^;
      if I <> 0 then
      begin
        M[Y * W + X] := I;
        if X < HB.Left then HB.Left := X;
        if Y < HB.Top then HB.Top := Y;
        if X >= HB.Right then HB.Right := X + 1;
        if Y >= HB.Bottom then HB.Bottom := Y + 1;
      end;
    end;
  end;
  if HB.Right < 0 then Exit;
  Margin := Max(PS + 1, Opt.Margin);
  if Opt.Sampling = fsAroundSelection then
    C := IntersectIntRect(IntRect(HB.Left - Margin - PR - 1, HB.Top - Margin - PR - 1,
      HB.Right + Margin + PR + 1, HB.Bottom + Margin + PR + 1), IntRect(0, 0, W, H))
  else
    C := IntRect(0, 0, W, H);
  CW := RectWidth(C); CH := RectHeight(C);
  SetLength(Px, CW * CH);
  SetLength(HoleA, CW * CH);
  SetLength(Src, CW * CH);
  for Y := 0 to CH - 1 do
    for X := 0 to CW - 1 do
    begin
      I := Y * CW + X;
      J := (Y + C.Top) * W + X + C.Left;
      Px[I] := Raster.Data[J];
      HoleA[I] := Ord(M[J] <> 0);
    end;
  if Opt.Sampling = fsAroundSelection then
  begin
    ChamferDistance(CW, CH, HoleA, Dist);
    for I := 0 to CW * CH - 1 do
      Src[I] := Ord((HoleA[I] = 0) and (Dist[I] <= 3 * Margin));
    Dist := nil;
  end
  else
    for I := 0 to CW * CH - 1 do Src[I] := Ord(HoleA[I] = 0);
  if not InpaintPatchMatch(CW, CH, Px, HoleA, Src, Opt.ColorAdapt, Opt.Seed, Progress) then Exit;
  for Y := 0 to CH - 1 do
    for X := 0 to CW - 1 do
    begin
      I := Y * CW + X;
      J := (Y + C.Top) * W + X + C.Left;
      if M[J] <> 0 then Raster.Data[J] := MixStraight(Raster.Data[J], Px[I], M[J]);
    end;
  Result := True;
end;

function ContentAwareFillDoc(Doc: TImgDocument; const Opt: TContentFillOptions;
  Progress: THealProgress): Boolean;
var
  Obj: TImgObject;
begin
  Result := False;
  if (Doc = nil) or not Doc.HasSelection then Exit;
  Obj := Doc.Active;
  if (Obj = nil) or Obj.Locked or not Obj.Visible then Exit;
  Result := ContentAwareFill(Obj.Raster, Doc.Mask, Obj.Left, Obj.Top, Opt, Progress);
  if Result then Doc.Changed;
end;

end.
