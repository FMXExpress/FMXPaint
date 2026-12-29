unit ImgHiHeal;

(*
  FMXPaint - healing brushes and content-aware fill in 16 bits per channel.

  The 16-bit counterparts of ImgHeal's HealRaster, SpotHealRaster and
  ContentAwareFill, used by ImgHiPaint (brush strokes in 16-bit documents)
  and by the Content-Aware Fill command.

  - Healing brush and the tiled spot-heal path: the gradient-domain
    (Poisson) blend runs on 16-bit values with ImgHeal.SolvePoisson, so the
    smooth correction that carries the destination's colour and lighting
    into the healed area has no 8-bit steps.
  - PatchMatch synthesis (small spot-heal strokes, content-aware fill):
    the patch search and voting run at 8 bits on the proxy (as before);
    the 16-bit result adds back, per pixel, the sub-8-bit part of the
    source pixel the nearest-neighbour field copied it from (16-bit value
    minus its 8-bit rounding, widened). Copied texture therefore keeps the
    source's 16-bit values where the synthesis copied it unchanged, and the
    result rounds to the 8-bit synthesis within half a level.

  The routines work on a crop of the object (X0, Y0 = its raster position;
  CW x CH) with the stroke-start pixels Orig and the stroke coverage Cov
  (0..65535) of that crop, and write the healed pixels into Hi. They return
  the touched rectangle in raster coordinates (empty when nothing changed).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgHeal;

type
  THiWordArray = array of Word;

(* 16-bit HealRaster: source = pixel + (DX, DY) inside the crop *)
function HiHealCrop(Hi: TRaster16; X0, Y0, CW, CH: Integer; const Orig: TPixel16DynArray;
  const Cov: THiWordArray; DX, DY: Integer): TIntRect;
(* 16-bit SpotHealRaster *)
function HiSpotHealCrop(Hi: TRaster16; X0, Y0, CW, CH: Integer; const Orig: TPixel16DynArray;
  const Cov: THiWordArray; BrushSize: Single; Seed: Cardinal): TIntRect;
(* 16-bit ContentAwareFill: Proxy is the 8-bit rounding of Hi (same size);
   both are updated *)
function HiContentAwareFill(Proxy: TRaster; Hi: TRaster16; Mask: TMask; OffX, OffY: Integer;
  const Opt: TContentFillOptions; Progress: THealProgress): Boolean;

(* the Poisson blend of ImgHeal at 16 bits: Region <> 0 = unknown *)
procedure PoissonBlend16(W, H: Integer; const Orig, Guide: TPixel16DynArray;
  const Region: THiWordArray; var Dst: TPixel16DynArray; Tol: Double; MaxCorr: Integer);
(* premultiplied mix of straight A towards straight B by T / 65535 *)
function MixStraight16(const A, B: TPixel16; T: Integer): TPixel16;

implementation

const
  PR = HealPatchRadius;
  HealMaxCorr16 = 96 * 257;       (* ImgHeal.HealMaxCorr *)
  SpotPatchMatchMax = 40000;      (* ImgHeal.SpotPatchMatchMax *)

function Premul16(const P: TPixel16): TPixel16; inline;
begin
  Result.A := P.A;
  Result.R := (Cardinal(P.R) * P.A + 32767) div 65535;
  Result.G := (Cardinal(P.G) * P.A + 32767) div 65535;
  Result.B := (Cardinal(P.B) * P.A + 32767) div 65535;
end;

function Unpremul16(const P: TPixel16): TPixel16; inline;
begin
  Result.A := P.A;
  if P.A = 0 then
  begin
    Result.R := 0; Result.G := 0; Result.B := 0;
  end
  else if P.A = 65535 then
    Result := P
  else
  begin
    Result.R := Min(Cardinal(65535), (Cardinal(P.R) * 65535 + P.A div 2) div P.A);
    Result.G := Min(Cardinal(65535), (Cardinal(P.G) * 65535 + P.A div 2) div P.A);
    Result.B := Min(Cardinal(65535), (Cardinal(P.B) * 65535 + P.A div 2) div P.A);
  end;
end;

function MixC(A, B: Integer; T: Integer): Integer; inline;
var
  D: Int64;
begin
  D := Int64(B - A) * T;
  if D >= 0 then Result := A + (D + 32767) div 65535
  else Result := A - (-D + 32767) div 65535;
end;

function MixStraight16(const A, B: TPixel16; T: Integer): TPixel16;
var
  PA, PB, R: TPixel16;
begin
  if T <= 0 then Exit(A);
  if T >= 65535 then Exit(B);
  PA := Premul16(A); PB := Premul16(B);
  R.B := MixC(PA.B, PB.B, T);
  R.G := MixC(PA.G, PB.G, T);
  R.R := MixC(PA.R, PB.R, T);
  R.A := MixC(PA.A, PB.A, T);
  Result := Unpremul16(R);
end;

function Chan16(const P: TPixel16; C: Integer): Integer; inline;
begin
  case C of
    0: Result := P.B;
    1: Result := P.G;
    2: Result := P.R;
  else
    Result := P.A;
  end;
end;

function Clamp16(V: Int64): Word; inline;
begin
  if V < 0 then Result := 0
  else if V > 65535 then Result := 65535
  else Result := V;
end;

procedure PoissonBlend16(W, H: Integer; const Orig, Guide: TPixel16DynArray;
  const Region: THiWordArray; var Dst: TPixel16DynArray; Tol: Double; MaxCorr: Integer);
var
  Kind: THealByteArray;
  PO, PG: TPixel16DynArray;
  U, Empty: THealDoubleArray;
  Res: array[0..3] of THealDoubleArray;
  I, C, It: Integer;
  Any: Boolean;
  P: TPixel16;
  Vals: array[0..3] of Integer;
begin
  SetLength(Dst, W * H);
  SetLength(Kind, W * H);
  SetLength(PO, W * H);
  SetLength(PG, W * H);
  Any := False;
  for I := 0 to W * H - 1 do
  begin
    PO[I] := Premul16(Orig[I]);
    PG[I] := Premul16(Guide[I]);
    if (MaxCorr > 0) and (Region[I] = 0) and
      ((Abs(PO[I].B - PG[I].B) > MaxCorr) or (Abs(PO[I].G - PG[I].G) > MaxCorr) or
       (Abs(PO[I].R - PG[I].R) > MaxCorr) or (Abs(PO[I].A - PG[I].A) > MaxCorr)) then
      PG[I] := PO[I];
    if Region[I] <> 0 then
    begin
      Kind[I] := hkUnknown;
      Any := True;
    end
    else
      Kind[I] := hkKnown;
  end;
  if not Any then
  begin
    for I := 0 to W * H - 1 do Dst[I] := Orig[I];
    Exit;
  end;
  Empty := nil;
  for C := 0 to 3 do
  begin
    U := nil;
    SetLength(U, W * H);
    for I := 0 to W * H - 1 do
      if Kind[I] = hkKnown then U[I] := Chan16(PO[I], C) - Chan16(PG[I], C)
      else U[I] := 0;
    SolvePoisson(W, H, Kind, U, Empty, Tol, 500, True, It);
    Res[C] := U;
  end;
  for I := 0 to W * H - 1 do
  begin
    if Region[I] = 0 then
    begin
      Dst[I] := Orig[I];
      Continue;
    end;
    for C := 0 to 3 do Vals[C] := Clamp16(Round(Chan16(PG[I], C) + Res[C][I]));
    P.A := Vals[3];
    P.B := Min(Vals[0], Vals[3]);
    P.G := Min(Vals[1], Vals[3]);
    P.R := Min(Vals[2], Vals[3]);
    Dst[I] := Unpremul16(P);
  end;
end;

function CovBounds(W, H: Integer; const Cov: THiWordArray): TIntRect;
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

function Shift(const R: TIntRect; DX, DY: Integer): TIntRect;
begin
  Result := IntRect(R.Left + DX, R.Top + DY, R.Right + DX, R.Bottom + DY);
end;

(* ---------- healing brush ---------- *)

function HiHealCrop(Hi: TRaster16; X0, Y0, CW, CH: Integer; const Orig: TPixel16DynArray;
  const Cov: THiWordArray; DX, DY: Integer): TIntRect;
var
  RW, RH, X, Y, SX, SY, I, J: Integer;
  R: TIntRect;
  O, G, D: TPixel16DynArray;
  Reg: THiWordArray;
begin
  R := CovBounds(CW, CH, Cov);
  Result := R;
  if RectIsEmpty(R) then Exit;
  R := IntersectIntRect(IntRect(R.Left - 1, R.Top - 1, R.Right + 1, R.Bottom + 1), IntRect(0, 0, CW, CH));
  RW := RectWidth(R); RH := RectHeight(R);
  SetLength(O, RW * RH);
  SetLength(G, RW * RH);
  SetLength(Reg, RW * RH);
  for Y := 0 to RH - 1 do
    for X := 0 to RW - 1 do
    begin
      I := Y * RW + X;
      J := (Y + R.Top) * CW + X + R.Left;
      O[I] := Orig[J];
      SX := X + R.Left + DX; SY := Y + R.Top + DY;
      if (SX >= 0) and (SY >= 0) and (SX < CW) and (SY < CH) then
      begin
        G[I] := Orig[SY * CW + SX];
        Reg[I] := Cov[J];
      end
      else
      begin
        G[I] := Orig[J];
        Reg[I] := 0;
      end;
    end;
  PoissonBlend16(RW, RH, O, G, Reg, D, 1E-5, HealMaxCorr16);
  for Y := 0 to RH - 1 do
    for X := 0 to RW - 1 do
    begin
      I := Y * RW + X;
      if Reg[I] <> 0 then
        Hi.PixelPtr(X + R.Left + X0, Y + R.Top + Y0)^ := MixStraight16(O[I], D[I], Reg[I]);
    end;
  Result := Shift(R, X0, Y0);
end;

(* ---------- lifting an 8-bit synthesis ---------- *)

(* P8 (8-bit, straight) + the sub-8-bit part of the 16-bit source S *)
function Lift(const P8: TPixel; const S: TPixel16): TPixel16;
begin
  Result.B := Clamp16(Integer(P8.B) * 257 + Integer(S.B) - To8(S.B) * 257);
  Result.G := Clamp16(Integer(P8.G) * 257 + Integer(S.G) - To8(S.G) * 257);
  Result.R := Clamp16(Integer(P8.R) * 257 + Integer(S.R) - To8(S.R) * 257);
  Result.A := Clamp16(Integer(P8.A) * 257 + Integer(S.A) - To8(S.A) * 257);
end;

(* ---------- spot healing ---------- *)

procedure SpotTiles16(Hi: TRaster16; X0, Y0, W, H: Integer; const Orig: TPixel16DynArray;
  const Cov: THiWordArray; BrushSize: Single; const R: TIntRect);
const
  NAng = 16;
  MaxPass = 4;
var
  TS, TX, TY, X, Y, I, J, K, A, Ring, OX, OY, BestOX, BestOY: Integer;
  CW, CH, Pass, Left, Healed, BX, BY, RX, RY: Integer;
  Work: TPixel16DynArray;
  Pending: THealByteArray;
  T, C: TIntRect;
  Score, BestScore: Double;
  O, G, D: TPixel16DynArray;
  Reg: THiWordArray;
  Any, Last: Boolean;

  function InTile(X, Y: Integer): Boolean;
  begin
    InTile := (X >= T.Left) and (X < T.Right) and (Y >= T.Top) and (Y < T.Bottom);
  end;

  function OffsetScore(OX, OY: Integer): Double;
  const
    K2 = 1 / (257.0 * 257.0);   (* squared differences on the 8-bit scale *)
  var
    X, Y, I, J, N, Bad, NP: Integer;
    P, Q: TPixel16;
    S, DB, DG, DR, DA: Double;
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
            DB := Integer(P.B) - Q.B; DG := Integer(P.G) - Q.G;
            DR := Integer(P.R) - Q.R; DA := Integer(P.A) - Q.A;
            S := S + (Sqr(DB) + Sqr(DG) + Sqr(DR) + Sqr(DA)) * K2;
            Inc(N);
          end;
        end;
        Inc(X, 2);
      end;
      Inc(Y, 2);
    end;
    if N > 0 then S := S / N else S := 2E5;
    OffsetScore := S + 4000.0 * Bad / Max(1, NP);
  end;

begin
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
    Last := Pass = MaxPass - 1;
    Healed := 0;
    TY := R.Top;
    while TY < R.Bottom do
    begin
      TX := R.Left;
      while TX < R.Right do
      begin
        T := IntersectIntRect(IntRect(TX, TY, TX + TS, TY + TS), R);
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
          C := IntersectIntRect(IntRect(C.Left - 4, C.Top - 4, C.Right + 4, C.Bottom + 4), IntRect(0, 0, W, H));
          BestOX := 0; BestOY := 0;
          if not Last then
          begin
            BestScore := 1E30;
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
          CW := RectWidth(C); CH := RectHeight(C);
          O := nil; G := nil; Reg := nil;
          SetLength(O, CW * CH);
          SetLength(G, CW * CH);
          SetLength(Reg, CW * CH);
          for Y := 0 to CH - 1 do
            for X := 0 to CW - 1 do
            begin
              K := Y * CW + X;
              I := (Y + C.Top) * W + X + C.Left;
              O[K] := Work[I];
              G[K] := Work[I];
              Reg[K] := 0;
              if Last then
              begin
                if (Pending[I] <> 0) and InTile(X + C.Left, Y + C.Top) then Reg[K] := 65535;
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
                Reg[K] := 65535;
              end;
            end;
          if Last then
            for K := 0 to CW * CH - 1 do
              if Reg[K] <> 0 then G[K] := MakePixel16(0, 0, 0, 0);
          PoissonBlend16(CW, CH, O, G, Reg, D, 1E-4, HealMaxCorr16);
          for Y := 0 to CH - 1 do
            for X := 0 to CW - 1 do
            begin
              K := Y * CW + X;
              if Reg[K] = 0 then Continue;
              I := (Y + C.Top) * W + X + C.Left;
              Work[I] := D[K];
              Pending[I] := 0;
              Inc(Healed);
              Hi.PixelPtr(X + C.Left + X0, Y + C.Top + Y0)^ := MixStraight16(Orig[I], D[K], Cov[I]);
            end;
        end;
        Inc(TX, TS);
      end;
      Inc(TY, TS);
    end;
    Dec(Left, Healed);
  end;
end;

function HiSpotHealCrop(Hi: TRaster16; X0, Y0, CW, CH: Integer; const Orig: TPixel16DynArray;
  const Cov: THiWordArray; BrushSize: Single; Seed: Cardinal): TIntRect;
var
  W2, H2, Ring, X, Y, I, J, S, Tries, N: Integer;
  R, C: TIntRect;
  Px: TPixelDynArray;
  HoleA, Src: THealByteArray;
  Dist, NNF: THealIntArray;
  OK: Boolean;
begin
  R := CovBounds(CW, CH, Cov);
  Result := R;
  if RectIsEmpty(R) then Exit;
  Result := Shift(R, X0, Y0);
  N := 0;
  for Y := R.Top to R.Bottom - 1 do
    for X := R.Left to R.Right - 1 do
      if Cov[Y * CW + X] <> 0 then Inc(N);
  if N > SpotPatchMatchMax then
  begin
    SpotTiles16(Hi, X0, Y0, CW, CH, Orig, Cov, BrushSize, R);
    Exit;
  end;
  Ring := Max(10, Round(BrushSize));
  OK := False;
  W2 := 0; H2 := 0;
  for Tries := 0 to 2 do
  begin
    C := IntersectIntRect(IntRect(R.Left - Ring - PR - 1, R.Top - Ring - PR - 1,
      R.Right + Ring + PR + 1, R.Bottom + Ring + PR + 1), IntRect(0, 0, CW, CH));
    W2 := RectWidth(C); H2 := RectHeight(C);
    Px := nil; HoleA := nil; Src := nil;
    SetLength(Px, W2 * H2);
    SetLength(HoleA, W2 * H2);
    for Y := 0 to H2 - 1 do
      for X := 0 to W2 - 1 do
      begin
        I := Y * W2 + X;
        J := (Y + C.Top) * CW + X + C.Left;
        Px[I] := Px16To8(Orig[J]);
        HoleA[I] := Ord(Cov[J] <> 0);
      end;
    ChamferDistance(W2, H2, HoleA, Dist);
    SetLength(Src, W2 * H2);
    for I := 0 to W2 * H2 - 1 do
      Src[I] := Ord((HoleA[I] = 0) and (Dist[I] <= 3 * (Ring + PR)));
    NNF := nil;
    if InpaintPatchMatchEx(W2, H2, Px, HoleA, Src, True, Seed, nil, NNF) then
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
  for Y := 0 to H2 - 1 do
    for X := 0 to W2 - 1 do
    begin
      I := Y * W2 + X;
      J := (Y + C.Top) * CW + X + C.Left;
      if Cov[J] = 0 then Continue;
      S := -1;
      if I < Length(NNF) then S := NNF[I];
      if (S >= 0) and (S < W2 * H2) then
        S := ((S div W2) + C.Top) * CW + (S mod W2) + C.Left
      else
        S := J;
      Hi.PixelPtr(X + C.Left + X0, Y + C.Top + Y0)^ := MixStraight16(Orig[J], Lift(Px[I], Orig[S]), Cov[J]);
    end;
end;

(* ---------- content-aware fill ---------- *)

function HiContentAwareFill(Proxy: TRaster; Hi: TRaster16; Mask: TMask; OffX, OffY: Integer;
  const Opt: TContentFillOptions; Progress: THealProgress): Boolean;
var
  W, H, X, Y, DX, DY, I, J, S, CW, CH, Margin: Integer;
  M: THealByteArray;
  HB, C: TIntRect;
  Px: TPixelDynArray;
  HoleA, Src: THealByteArray;
  Dist, NNF: THealIntArray;
  Row: PByte;
  P: PPixel16;
  Q: TPixel16;
begin
  Result := False;
  if (Proxy = nil) or (Hi = nil) or (Mask = nil) then Exit;
  W := Hi.Width; H := Hi.Height;
  if (Proxy.Width <> W) or (Proxy.Height <> H) then Exit;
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
  Margin := Max(2 * PR + 2, Opt.Margin);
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
      Px[I] := Px16To8(Hi.Data[J]);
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
  NNF := nil;
  if not InpaintPatchMatchEx(CW, CH, Px, HoleA, Src, Opt.ColorAdapt, Opt.Seed, Progress, NNF) then Exit;
  for Y := 0 to CH - 1 do
    for X := 0 to CW - 1 do
    begin
      I := Y * CW + X;
      J := (Y + C.Top) * W + X + C.Left;
      if M[J] = 0 then Continue;
      S := -1;
      if I < Length(NNF) then S := NNF[I];
      if (S >= 0) and (S < CW * CH) then
        S := ((S div CW) + C.Top) * W + (S mod CW) + C.Left
      else
        S := J;
      P := Hi.PixelPtr(X + C.Left, Y + C.Top);
      Q := Lift(Px[I], Hi.Data[S]);
      P^ := MixStraight16(P^, Q, M[J] * 257);
      Proxy.Data[J] := Px16To8(P^);
    end;
  Result := True;
end;

end.
