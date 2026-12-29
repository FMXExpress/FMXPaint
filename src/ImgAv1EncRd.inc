(* ImgAv1EncRd.inc - part of ImgAv1Enc.pas: phase 1 (rate-distortion search). *)

type
  TCtxSave = record
    AL, AD, LL, LD: array[0..2, 0..SB4 - 1] of Byte;
    BDs: TBlockDecodedArr;
  end;

  TCand = record
    Mode, Angle, Fi, FiMode: Integer;
    Score: Double;
  end;

procedure SaveCtx(E: TAv1Enc; var S: TCtxSave);
var
  P, SX, SY, X4, Y4: Integer;
begin
  for P := 0 to E.NumPlanes - 1 do
  begin
    if P > 0 then begin SX := E.SubX; SY := E.SubY; end else begin SX := 0; SY := 0; end;
    X4 := E.MiCol shr SX;
    Y4 := E.MiRow shr SY;
    Move(E.AboveLevel[P][X4], S.AL[P][0], SB4);
    Move(E.AboveDc[P][X4], S.AD[P][0], SB4);
    Move(E.LeftLevel[P][Y4], S.LL[P][0], SB4);
    Move(E.LeftDc[P][Y4], S.LD[P][0], SB4);
  end;
  S.BDs := E.BlockDecoded;
end;

procedure RestoreCtx(E: TAv1Enc; const S: TCtxSave; P0, P1: Integer);
var
  P, SX, SY, X4, Y4: Integer;
begin
  for P := P0 to P1 do
  begin
    if P > 0 then begin SX := E.SubX; SY := E.SubY; end else begin SX := 0; SY := 0; end;
    X4 := E.MiCol shr SX;
    Y4 := E.MiRow shr SY;
    Move(S.AL[P][0], E.AboveLevel[P][X4], SB4);
    Move(S.AD[P][0], E.AboveDc[P][X4], SB4);
    Move(S.LL[P][0], E.LeftLevel[P][Y4], SB4);
    Move(S.LD[P][0], E.LeftDc[P][Y4], SB4);
    Move(S.BDs[P], E.BlockDecoded[P], SizeOf(S.BDs[P]));
  end;
end;

(* 4x4 Hadamard SATD of Src - Pred over a W x H region (W, H multiples of 4,
   clipped to the visible MiCols/MiRows area by the caller). *)
function Satd(const S: TAv1Samples; SOfs, SStride: Integer; const P: TAv1Samples;
  POfs, PStride, W, H: Integer): Integer;
var
  X, Y, I, A0, A1, A2, A3, Sum: Integer;
  D: array[0..15] of Integer;
  T: array[0..15] of Integer;
begin
  Sum := 0;
  Y := 0;
  while Y < H do
  begin
    X := 0;
    while X < W do
    begin
      for I := 0 to 15 do
        D[I] := Integer(S[SOfs + (Y + (I shr 2)) * SStride + X + (I and 3)]) -
          Integer(P[POfs + (Y + (I shr 2)) * PStride + X + (I and 3)]);
      for I := 0 to 3 do
      begin
        A0 := D[I * 4] + D[I * 4 + 1];
        A1 := D[I * 4] - D[I * 4 + 1];
        A2 := D[I * 4 + 2] + D[I * 4 + 3];
        A3 := D[I * 4 + 2] - D[I * 4 + 3];
        T[I * 4] := A0 + A2;
        T[I * 4 + 1] := A1 + A3;
        T[I * 4 + 2] := A0 - A2;
        T[I * 4 + 3] := A1 - A3;
      end;
      for I := 0 to 3 do
      begin
        A0 := T[I] + T[4 + I];
        A1 := T[I] - T[4 + I];
        A2 := T[8 + I] + T[12 + I];
        A3 := T[8 + I] - T[12 + I];
        Sum := Sum + Abs(A0 + A2) + Abs(A1 + A3) + Abs(A0 - A2) + Abs(A1 - A3);
      end;
      Inc(X, 4);
    end;
    Inc(Y, 4);
  end;
  Result := Sum div 2;
end;

(* block-level intra prediction of one plane into PredBuf (stride 64) as the
   first transform block of size TxSz would see it *)
procedure BlockPredict(E: TAv1Enc; Plane, TxSz, Mode, Angle: Integer; Fi: Boolean; FiMode: Integer);
var
  P: TAv1IntraParams;
  SX, SY, StepX, StepY, SbR, SbC: Integer;
begin
  if Plane > 0 then begin SX := E.SubX; SY := E.SubY; end else begin SX := 0; SY := 0; end;
  StepX := Tx_Width[TxSz] shr 2;
  StepY := Tx_Height[TxSz] shr 2;
  P.Plane := Plane;
  P.X := (E.MiCol shr SX) * 4;
  P.Y := (E.MiRow shr SY) * 4;
  SbR := ((P.Y shl SY) shr 2) and (SB4 - 1);
  SbC := ((P.X shl SX) shr 2) and (SB4 - 1);
  if Plane = 0 then
  begin
    P.HaveLeft := E.AvailL;
    P.HaveAbove := E.AvailU;
  end
  else
  begin
    P.HaveLeft := E.AvailLChroma;
    P.HaveAbove := E.AvailUChroma;
  end;
  P.HaveAboveRight := E.BD(Plane, (SbR shr SY) - 1, (SbC shr SX) + StepX);
  P.HaveBelowLeft := E.BD(Plane, (SbR shr SY) + StepY, (SbC shr SX) - 1);
  P.Mode := Mode;
  P.Log2W := Tx_Width_Log2[TxSz];
  P.Log2H := Tx_Height_Log2[TxSz];
  P.AngleDelta := Angle;
  P.UseFilterIntra := Fi and (Plane = 0);
  P.FilterIntraMode := FiMode;
  P.EnableIntraEdgeFilter := E.EnableEdgeFilter;
  P.FilterType := E.FilterType(Plane);
  P.MaxX := ((E.MiCols * 4) shr SX) - 1;
  P.MaxY := ((E.MiRows * 4) shr SY) - 1;
  P.BitDepth := E.BitDepth;
  Av1PredictIntraTo(E.Rec[Plane], P, E.PredBuf, 0, 64);
end;

function BlockSatd(E: TAv1Enc; Plane, TxSz: Integer): Integer;
var
  SX, SY, X0, Y0, W, H: Integer;
begin
  if Plane > 0 then begin SX := E.SubX; SY := E.SubY; end else begin SX := 0; SY := 0; end;
  X0 := (E.MiCol shr SX) * 4;
  Y0 := (E.MiRow shr SY) * 4;
  W := Min(Tx_Width[TxSz], ((E.MiCols * 4) shr SX) - X0);
  H := Min(Tx_Height[TxSz], ((E.MiRows * 4) shr SY) - Y0);
  W := (W + 3) and not 3;
  H := (H + 3) and not 3;
  if (W <= 0) or (H <= 0) then
  begin
    Result := 0;
    Exit;
  end;
  Result := Satd(E.Src[Plane].Data, Y0 * E.Src[Plane].Stride + X0, E.Src[Plane].Stride,
    E.PredBuf, 0, 64, W, H);
end;

procedure InsertCand(var List: array of TCand; var N: Integer; Max_: Integer; const C: TCand);
var
  I, J: Integer;
begin
  I := N;
  while (I > 0) and (List[I - 1].Score > C.Score) do
    Dec(I);
  if I >= Max_ then
    Exit;
  if N < Max_ then
    Inc(N);
  for J := N - 1 downto I + 1 do
    List[J] := List[J - 1];
  List[I] := C;
end;

function IsDirectional(Mode: Integer): Boolean;
begin
  Result := (Mode >= V_PRED) and (Mode <= D67_PRED);
end;

(* Luma pass with the current mode state: rate (mode info y + tx size +
   coefficients) and distortion. *)
function EvalLumaPass(E: TAv1Enc; const S: TCtxSave): Double;
begin
  RestoreCtx(E, S, 0, 0);
  E.Dist := 0;
  E.Rate := 0;
  E.NonZero := False;
  E.Skip := False;
  E.TxTypeSearch := True;
  E.CodeModeInfoY;
  E.CodePaletteModeInfoY;
  E.CodeFilterIntra;
  E.CodePaletteTokensY;
  E.CodeTxDepth;
  E.ResidualPlane(0);
  Result := E.Dist + E.Lambda * E.Rate / COST_ONE_BIT;
end;

function EvalChromaPass(E: TAv1Enc; const S: TCtxSave): Double;
begin
  RestoreCtx(E, S, 1, 2);
  E.Dist := 0;
  E.Rate := 0;
  E.NonZero := False;
  E.Skip := False;
  E.CodeModeInfoUV;
  E.CodePaletteModeInfoUV;
  E.CodePaletteTokensUV;
  E.ResidualPlane(1);
  E.ResidualPlane(2);
  Result := E.Dist + E.Lambda * E.Rate / COST_ONE_BIT;
end;

(* least squares CfL alpha for one chroma plane, chroma tx block = whole block *)
function CflAlphaEstimate(E: TAv1Enc; Plane, TxSz: Integer): Integer;
var
  W, H, I, J, LumaX, LumaY, DY, DX, T, X0, Y0, SX, SY, N: Integer;
  L: array of Integer;
  Avg, SumLC, SumLL, A, Dc: Double;
  V: Integer;
begin
  SX := E.SubX;
  SY := E.SubY;
  W := Tx_Width[TxSz];
  H := Tx_Height[TxSz];
  X0 := (E.MiCol shr SX) * 4;
  Y0 := (E.MiRow shr SY) * 4;
  SetLength(L, W * H);
  N := 0;
  Avg := 0;
  for I := 0 to H - 1 do
  begin
    LumaY := Min((Y0 + I) shl SY, E.MaxLumaH - (1 shl SY));
    for J := 0 to W - 1 do
    begin
      LumaX := Min((X0 + J) shl SX, E.MaxLumaW - (1 shl SX));
      T := 0;
      for DY := 0 to SY do
        for DX := 0 to SX do
          T := T + E.Rec[0].Data[(LumaY + DY) * E.Rec[0].Stride + LumaX + DX];
      V := T shl (3 - SX - SY);
      L[I * W + J] := V;
      Avg := Avg + V;
      Inc(N);
    end;
  end;
  Avg := Avg / N;
  (* DC prediction already in PredBuf *)
  SumLC := 0;
  SumLL := 0;
  for I := 0 to H - 1 do
    for J := 0 to W - 1 do
    begin
      A := (L[I * W + J] - Avg) / 8;
      Dc := E.PredBuf[I * 64 + J];
      SumLC := SumLC + A * (E.Src[Plane].Data[(Y0 + I) * E.Src[Plane].Stride + X0 + J] - Dc);
      SumLL := SumLL + A * A;
    end;
  if SumLL < 1 then
    Result := 0
  else
    Result := Round(8 * SumLC / SumLL);
  if Result > 16 then Result := 16;
  if Result < -16 then Result := -16;
end;

function TAv1Enc.EvalLeaf(R, C, BSize: Integer): Double;
const
  MAXC = 80;
var
  S: TCtxSave;
  List: array[0..MAXC - 1] of TCand;
  NList, I, M, A, K, D, MaxDepth, BestDepth, TxSz0, UvTx, BW4, BH4: Integer;
  Cand, BestC: TCand;
  J, BestJ, SqrtL, JY, JUV: Double;
  ModeRate: Int64;
  DistY, DistUV, RateY, RateUV: Int64;
  BestUv, BestUvAngle, BestAU, BestAV, AU, AV: Integer;
  NZ: Boolean;
  Dirs: array[0..1] of Integer;
  SkipCtx: Integer;
  D0: TBlkDec;
  Pals, PalsV, PSizes: array[0..63] of Integer;
  NPal, BestPal, BestPalUV, Slot: Integer;
  BestPalY, BestPalU, BestPalV: array[0..7] of Integer;
  JPal, JPrev: Double;
  Cur: Boolean;
  LastPal: Integer;
  Worse: Integer;
begin
  Cur := False;
  PaletteSizeY := 0;
  PaletteSizeUV := 0;
  LastPal := 0;
  BestPal := 0;
  BestPalUV := 0;
  Slot := (R and (SB4 - 1)) * SB4 + (C and (SB4 - 1));
  SetupBlock(R, C, BSize);
  BW4 := Num_4x4_Blocks_Wide[BSize];
  BH4 := Num_4x4_Blocks_High[BSize];
  SaveCtx(Self, S);
  SqrtL := Sqrt(Lambda);
  UseFilterIntra := False;
  FilterIntraMode := 0;
  AngleDeltaY := 0;
  AngleDeltaUV := 0;
  CflAlphaU := 0;
  CflAlphaV := 0;
  UVMode := DC_PRED;
  if Lossless then
    TxSz0 := TX_4X4
  else
    TxSz0 := Max_Tx_Size_Rect[BSize];
  TxSize := TxSz0;

  (* ---- luma candidates by SATD ---- *)
  NList := 0;
  for M := DC_PRED to PAETH_PRED do
  begin
    if (Speed >= 10) and not (M in [DC_PRED, V_PRED, H_PRED, SMOOTH_PRED, PAETH_PRED]) then
      Continue;
    if (Speed >= 9) and (M in [D113_PRED, D157_PRED, D203_PRED, D67_PRED]) then
      Continue;
    BlockPredict(Self, 0, TxSz0, M, 0, False, 0);
    YMode := M;
    AngleDeltaY := 0;
    Rate := 0;
    Emit := False;
    CodeModeInfoY;
    Cand.Mode := M;
    Cand.Angle := 0;
    Cand.Fi := 0;
    Cand.FiMode := 0;
    Cand.Score := BlockSatd(Self, 0, TxSz0) + SqrtL * Rate / COST_ONE_BIT;
    InsertCand(List, NList, MAXC, Cand);
  end;
  if UseAngleDelta and (BSize >= BLOCK_8X8) then
  begin
    (* angle deltas for the two best directional modes *)
    K := 0;
    for I := 0 to NList - 1 do
      if (K < 2) and IsDirectional(List[I].Mode) then
      begin
        Dirs[K] := List[I].Mode;
        Inc(K);
      end;
    for I := 0 to K - 1 do
      for A := -MAX_ANGLE_DELTA to MAX_ANGLE_DELTA do
        if A <> 0 then
        begin
          BlockPredict(Self, 0, TxSz0, Dirs[I], A, False, 0);
          YMode := Dirs[I];
          AngleDeltaY := A;
          Rate := 0;
          CodeModeInfoY;
          Cand.Mode := Dirs[I];
          Cand.Angle := A;
          Cand.Fi := 0;
          Cand.FiMode := 0;
          Cand.Score := BlockSatd(Self, 0, TxSz0) + SqrtL * Rate / COST_ONE_BIT;
          InsertCand(List, NList, MAXC, Cand);
        end;
  end;
  if UseFilterIntraSearch and EnableFilterIntra and
    (Max(Block_Width[BSize], Block_Height[BSize]) <= 32) then
    for M := 0 to 4 do
    begin
      BlockPredict(Self, 0, TxSz0, DC_PRED, 0, True, M);
      YMode := DC_PRED;
      AngleDeltaY := 0;
      Rate := 0;
      CodeModeInfoY;
      Cand.Mode := DC_PRED;
      Cand.Angle := 0;
      Cand.Fi := 1;
      Cand.FiMode := M;
      Cand.Score := BlockSatd(Self, 0, TxSz0) + SqrtL * (Rate / COST_ONE_BIT + 2);
      InsertCand(List, NList, MAXC, Cand);
    end;

  (* ---- luma RD ---- *)
  if Lossless or (BSize = BLOCK_4X4) or (TxMode <> TX_MODE_SELECT) or not UseTxDepth then
    MaxDepth := 0
  else
  begin
    MaxDepth := Min(Max_Tx_Depth_Table[BSize], MAX_TX_DEPTH);
    if Speed > 2 then
      MaxDepth := Min(MaxDepth, 1);
  end;
  BestJ := 1E300;
  BestC := List[0];
  BestDepth := 0;
  for I := 0 to Min(NList, NumLumaRd) - 1 do
    for D := 0 to MaxDepth do
    begin
      YMode := List[I].Mode;
      AngleDeltaY := List[I].Angle;
      UseFilterIntra := List[I].Fi <> 0;
      FilterIntraMode := List[I].FiMode;
      if Lossless then TxSize := TX_4X4 else TxSize := TxSizeForDepth(BSize, D);
      J := EvalLumaPass(Self, S);
      Cur := J < BestJ;
      if Cur then
      begin
        BestJ := J;
        BestC := List[I];
        BestDepth := D;
      end;
    end;
  (* ---- luma palette ---- *)
  if PaletteAllowed then
  begin
    NPal := PaletteCandidates(0, Pals, PalsV, PSizes, 8);
    Worse := 0;
    JPrev := 1E300;
    for I := 0 to NPal - 1 do
    begin
      YMode := DC_PRED;
      AngleDeltaY := 0;
      UseFilterIntra := False;
      PaletteSizeY := PSizes[I];
      for K := 0 to PaletteSizeY - 1 do
        PalY[K] := Pals[I * 8 + K];
      BuildColorMap(0);
      if Lossless then TxSize := TX_4X4 else TxSize := TxSizeForDepth(BSize, BestDepth);
      JPal := EvalLumaPass(Self, S);
      Cur := JPal < BestJ;
      if Cur then
      begin
        BestJ := JPal;
        BestPal := PaletteSizeY;
        for K := 0 to 7 do
          BestPalY[K] := PalY[K];
      end;
      if JPal > JPrev then
      begin
        Inc(Worse);
        if Worse >= 2 then
          Break;
      end;
      JPrev := JPal;
    end;
    LastPal := PaletteSizeY;
    PaletteSizeY := 0;
  end;
  if BestPal > 0 then
  begin
    if LastPal <> BestPal then
      Cur := False;
    PaletteSizeY := BestPal;
    for K := 0 to 7 do
      PalY[K] := BestPalY[K];
    if not Cur then
      BuildColorMap(0);
    YMode := DC_PRED;
    AngleDeltaY := 0;
    UseFilterIntra := False;
  end
  else
  begin
    YMode := BestC.Mode;
    AngleDeltaY := BestC.Angle;
    UseFilterIntra := BestC.Fi <> 0;
    FilterIntraMode := BestC.FiMode;
  end;
  if Lossless then TxSize := TX_4X4 else TxSize := TxSizeForDepth(BSize, BestDepth);
  if Cur then
    JY := BestJ
  else
    JY := EvalLumaPass(Self, S);
  DistY := Dist;
  RateY := Rate;
  NZ := NonZero;

  (* ---- chroma ---- *)
  DistUV := 0;
  RateUV := 0;
  JUV := 0;
  BestUv := DC_PRED;
  BestUvAngle := 0;
  BestAU := 0;
  BestAV := 0;
  if HasChroma then
  begin
    UvTx := GetTxSize(1, TxSize);
    if Lossless then UvTx := TX_4X4;
    NList := 0;
    for M := DC_PRED to PAETH_PRED do
    begin
      if (Speed >= 7) and not (M in [DC_PRED, V_PRED, H_PRED, SMOOTH_PRED, PAETH_PRED]) and
        (M <> YMode) then
        Continue;
      BlockPredict(Self, 1, UvTx, M, 0, False, 0);
      K := BlockSatd(Self, 1, UvTx);
      BlockPredict(Self, 2, UvTx, M, 0, False, 0);
      K := K + BlockSatd(Self, 2, UvTx);
      UVMode := M;
      AngleDeltaUV := 0;
      Rate := 0;
      CodeModeInfoUV;
      Cand.Mode := M;
      Cand.Angle := 0;
      Cand.Fi := 0;
      Cand.FiMode := 0;
      Cand.Score := K + SqrtL * Rate / COST_ONE_BIT;
      InsertCand(List, NList, MAXC, Cand);
    end;
    BestJ := 1E300;
    for I := 0 to Min(NList, NumUvRd) - 1 do
    begin
      UVMode := List[I].Mode;
      AngleDeltaUV := 0;
      J := EvalChromaPass(Self, S);
      Cur := J < BestJ;
      if Cur then
      begin
        BestJ := J;
        BestUv := UVMode;
      end;
    end;
    if UseCfl and CflAllowed then
    begin
      (* CfL with least squares alphas (the chroma block is one tx block) *)
      BlockPredict(Self, 1, UvTx, DC_PRED, 0, False, 0);
      AU := CflAlphaEstimate(Self, 1, UvTx);
      BlockPredict(Self, 2, UvTx, DC_PRED, 0, False, 0);
      AV := CflAlphaEstimate(Self, 2, UvTx);
      if (AU <> 0) or (AV <> 0) then
      begin
        UVMode := UV_CFL_PRED;
        CflAlphaU := AU;
        CflAlphaV := AV;
        J := EvalChromaPass(Self, S);
        Cur := J < BestJ;
        if Cur then
        begin
          BestJ := J;
          BestUv := UV_CFL_PRED;
          BestAU := AU;
          BestAV := AV;
        end;
      end;
    end;
    if PaletteAllowed then
    begin
      NPal := PaletteCandidates(1, Pals, PalsV, PSizes, 8);
      Worse := 0;
      JPrev := 1E300;
      for I := 0 to NPal - 1 do
      begin
        UVMode := DC_PRED;
        AngleDeltaUV := 0;
        PaletteSizeUV := PSizes[I];
        for K := 0 to PaletteSizeUV - 1 do
        begin
          PalU[K] := Pals[I * 8 + K];
          PalV[K] := PalsV[I * 8 + K];
        end;
        BuildColorMap(1);
        JPal := EvalChromaPass(Self, S);
        Cur := JPal < BestJ;
        if Cur then
        begin
          BestJ := JPal;
          BestPalUV := PaletteSizeUV;
          for K := 0 to 7 do
          begin
            BestPalU[K] := PalU[K];
            BestPalV[K] := PalV[K];
          end;
        end;
        if JPal > JPrev then
        begin
          Inc(Worse);
          if Worse >= 2 then
            Break;
        end;
        JPrev := JPal;
      end;
      LastPal := PaletteSizeUV;
      PaletteSizeUV := 0;
    end;
    UVMode := BestUv;
    AngleDeltaUV := BestUvAngle;
    CflAlphaU := BestAU;
    CflAlphaV := BestAV;
    if BestPalUV > 0 then
    begin
      if LastPal <> BestPalUV then
        Cur := False;
      UVMode := DC_PRED;
      AngleDeltaUV := 0;
      CflAlphaU := 0;
      CflAlphaV := 0;
      PaletteSizeUV := BestPalUV;
      for K := 0 to 7 do
      begin
        PalU[K] := BestPalU[K];
        PalV[K] := BestPalV[K];
      end;
      if not Cur then
        BuildColorMap(1);
    end;
    if Cur then
      JUV := BestJ
    else
      JUV := EvalChromaPass(Self, S);
    DistUV := Dist;
    RateUV := Rate;
    NZ := NZ or NonZero;
  end;

  (* ---- skip ---- *)
  Skip := not NZ;
  SkipCtx := 0;
  if AvailU then Inc(SkipCtx, Skips[Idx(MiRow - 1, MiCol)]);
  if AvailL then Inc(SkipCtx, Skips[Idx(MiRow, MiCol - 1)]);
  ModeRate := SymCost(@Cdf.Skip[SkipCtx], Ord(Skip));
  if Skip then
  begin
    (* the all_zero flags are not coded: recompute the mode-only rate *)
    Rate := 0;
    Emit := False;
    CodeModeInfoY;
    CodePaletteModeInfoY;
    CodeFilterIntra;
    CodePaletteTokensY;
    CodeTxDepth;
    if HasChroma then
    begin
      CodeModeInfoUV;
      CodePaletteModeInfoUV;
      CodePaletteTokensUV;
    end;
    RateY := Rate;
    RateUV := 0;
    ResetBlockContext(BW4, BH4);
  end;
  Result := DistY + DistUV + Lambda * (ModeRate + RateY + RateUV) / COST_ONE_BIT;
  LeafDist := DistY + DistUV;

  (* ---- store ---- *)
  StoreBlockInfo;
  D0.YMode := YMode;
  D0.UVMode := UVMode;
  D0.AngleY := AngleDeltaY;
  D0.AngleUV := AngleDeltaUV;
  D0.CflU := CflAlphaU;
  D0.CflV := CflAlphaV;
  D0.UseFilterIntra := UseFilterIntra;
  D0.FilterIntraMode := FilterIntraMode;
  D0.TxDepth := BestDepth;
  D0.Skip := Skip;
  D0.PalSizeY := PaletteSizeY;
  D0.PalSizeUV := PaletteSizeUV;
  D0.PalRef := 0;
  if (PaletteSizeY > 0) or (PaletteSizeUV > 0) then
    for K := 0 to 7 do
    begin
      SbPal[Slot].Y[K] := PalY[K];
      SbPal[Slot].U[K] := PalU[K];
      SbPal[Slot].V[K] := PalV[K];
    end;
  Decs[(R and (SB4 - 1)) * SB4 + (C and (SB4 - 1))] := D0;
end;

(* luma source variance of a block (visible part) *)
function BlockVariance(E: TAv1Enc; R, C, BSize: Integer): Double;
var
  X0, Y0, W_, H_, X, Y, V, Stride: Integer;
  S, SS: Int64;
begin
  X0 := C * 4;
  Y0 := R * 4;
  W_ := Min(Block_Width[BSize], E.W - X0);
  H_ := Min(Block_Height[BSize], E.H - Y0);
  if (W_ <= 0) or (H_ <= 0) then
  begin
    Result := 0;
    Exit;
  end;
  Stride := E.Src[0].Stride;
  S := 0;
  SS := 0;
  for Y := Y0 to Y0 + H_ - 1 do
    for X := X0 to X0 + W_ - 1 do
    begin
      V := E.Src[0].Data[Y * Stride + X];
      S := S + V;
      SS := SS + V * V;
    end;
  Result := (SS - S * S / (W_ * H_)) / (W_ * H_);
end;

function TAv1Enc.SearchPartition(R, C, BSize, Depth: Integer): Double;
var
  Half, Log2B, Alt, BestAlt, LastAlt, SubSize, NAlts, I, K, Area: Integer;
  HasRows, HasCols, Forced, NoneSkip, SkipNone, NoSplit: Boolean;
  Vr: Double;
  Alts: array[0..3] of Integer;
  J, BestJ, JNone, JSplit, Step: Double;
begin
  Result := 0;
  if (R >= MiRows) or (C >= MiCols) then
    Exit;
  Half := Num_4x4_Blocks_Wide[BSize] shr 1;
  HasRows := (R + Half) < MiRows;
  HasCols := (C + Half) < MiCols;
  Log2B := Mi_Width_Log2[BSize] + 2;
  NAlts := 0;
  Forced := not (HasRows and HasCols);
  if not Forced then
  begin
    if (Log2B <= MaxPartLog) or (BSize = BLOCK_8X8) then
    begin
      Alts[NAlts] := PARTITION_NONE;
      Inc(NAlts);
    end;
    if (Log2B - 1 >= MinPartLog) or (NAlts = 0) then
    begin
      Alts[NAlts] := PARTITION_SPLIT;
      Inc(NAlts);
    end;
    if UseHorzVert and (Log2B <= MaxPartLog) then
    begin
      Alts[NAlts] := PARTITION_HORZ;
      Inc(NAlts);
      Alts[NAlts] := PARTITION_VERT;
      Inc(NAlts);
    end;
  end
  else if HasCols then
  begin
    Alts[0] := PARTITION_HORZ;
    Alts[1] := PARTITION_SPLIT;
    NAlts := 2;
  end
  else if HasRows then
  begin
    Alts[0] := PARTITION_VERT;
    Alts[1] := PARTITION_SPLIT;
    NAlts := 2;
  end
  else
  begin
    Alts[0] := PARTITION_SPLIT;
    NAlts := 1;
  end;
  (* drop partitions whose chroma block size is invalid (4:2:2 4xN) *)
  if NumPlanes > 1 then
  begin
    K := 0;
    for I := 0 to NAlts - 1 do
      if (Alts[I] = PARTITION_SPLIT) or
        (Subsampled_Size[Partition_Subsize[Alts[I], BSize], SubX, SubY] <> BLOCK_INVALID) then
      begin
        Alts[K] := Alts[I];
        Inc(K);
      end;
    NAlts := K;
  end;
  if NAlts > 1 then
    SaveNode(NodeStates[Depth, 0], R, C, BSize);
  BestJ := 1E300;
  BestAlt := Alts[0];
  LastAlt := -1;
  JNone := -1;
  JSplit := -1;
  NoneSkip := False;
  Area := Block_Width[BSize] * Block_Height[BSize];
  Step := AcQ[0] / 8.0;
  SkipNone := False;
  NoSplit := False;
  if (not Forced) and (not Lossless) and (VarPruneHigh > 0) then
  begin
    Vr := BlockVariance(Self, R, C, BSize);
    if (BSize >= BLOCK_32X32) and (Vr > VarPruneHigh * Step * Step) then
      SkipNone := True;
    if Vr < VarPruneLow * Step * Step then
      NoSplit := True;
  end;
  for I := 0 to NAlts - 1 do
  begin
    Alt := Alts[I];
    if not Forced then
    begin
      (* pruning *)
      if SkipNone and (NAlts > 1) and (Alt <> PARTITION_SPLIT) then
        Continue;
      if NoSplit and (Alt = PARTITION_SPLIT) and (JNone >= 0) then
        Continue;
      if (Alt = PARTITION_SPLIT) and NoneSkip and (Speed >= 1) and
        (LeafDist < Area * Step * Step * SplitSkipFactor) then
        Continue;
      if ((Alt = PARTITION_HORZ) or (Alt = PARTITION_VERT)) and (Speed >= 3) then
      begin
        if (JNone < 0) or (JSplit < 0) then
          Continue;
        if Abs(JNone - JSplit) > HorzVertWindow * Min(JNone, JSplit) then
          Continue;
      end;
    end;
    if LastAlt >= 0 then
      RestoreNode(NodeStates[Depth, 0], R, C, BSize);
    J := Lambda * PartitionCost(R, C, BSize, Alt) / COST_ONE_BIT;
    SubSize := Partition_Subsize[Alt, BSize];
    case Alt of
      PARTITION_NONE:
        begin
          J := J + EvalLeaf(R, C, SubSize);
          NoneSkip := Skip;
          JNone := J;
        end;
      PARTITION_HORZ:
        begin
          J := J + EvalLeaf(R, C, SubSize);
          if HasRows and (J < BestJ) then
            J := J + EvalLeaf(R + Half, C, SubSize);
        end;
      PARTITION_VERT:
        begin
          J := J + EvalLeaf(R, C, SubSize);
          if HasCols and (J < BestJ) then
            J := J + EvalLeaf(R, C + Half, SubSize);
        end;
      PARTITION_SPLIT:
        begin
          if BSize = BLOCK_8X8 then
          begin
            J := J + EvalLeaf(R, C, SubSize);
            if J < BestJ then J := J + EvalLeaf(R, C + 1, SubSize);
            if J < BestJ then J := J + EvalLeaf(R + 1, C, SubSize);
            if J < BestJ then J := J + EvalLeaf(R + 1, C + 1, SubSize);
          end
          else
          begin
            J := J + SearchPartition(R, C, SubSize, Depth + 1);
            if J < BestJ then J := J + SearchPartition(R, C + Half, SubSize, Depth + 1);
            if J < BestJ then J := J + SearchPartition(R + Half, C, SubSize, Depth + 1);
            if J < BestJ then J := J + SearchPartition(R + Half, C + Half, SubSize, Depth + 1);
          end;
          JSplit := J;
        end;
    end;
    LastAlt := Alt;
    if J < BestJ then
    begin
      BestJ := J;
      BestAlt := Alt;
      if NAlts > 1 then
        SaveNode(NodeStates[Depth, 1], R, C, BSize);
    end;
  end;
  if BestAlt <> LastAlt then
    RestoreNode(NodeStates[Depth, 1], R, C, BSize);
  PartDec[Depth, R and (SB4 - 1), C and (SB4 - 1)] := BestAlt;
  Result := BestJ;
end;
