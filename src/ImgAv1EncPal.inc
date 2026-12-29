(* ImgAv1EncPal.inc - part of ImgAv1Enc.pas: palette mode (screen content). *)

function CeilLog2E(X: Integer): Integer;
var
  I, P: Integer;
begin
  (* spec CeilLog2: 0 for x < 2 *)
  if X < 2 then
  begin
    Result := 0;
    Exit;
  end;
  I := 1;
  P := 2;
  while P < X do
  begin
    Inc(I);
    P := P shl 1;
  end;
  Result := I;
end;

function BitsFor(V: Integer): Integer;
begin
  Result := 0;
  while (V shr Result) > 0 do
    Inc(Result);
end;

function TAv1Enc.PaletteAllowed: Boolean;
begin
  Result := AllowSct and (MiSize >= BLOCK_8X8) and (Block_Width[MiSize] <= 64) and
    (Block_Height[MiSize] <= 64);
end;

function TAv1Enc.GetPaletteCache(Plane: Integer; var Cache: array of Integer): Integer;
var
  AboveN, LeftN, AboveIdx, LeftIdx, N, AboveC, LeftC, V, IA, IL: Integer;
begin
  AboveN := 0;
  if ((MiRow * MI_SIZE) mod 64) <> 0 then
    AboveN := PalSizes[Plane][Idx(MiRow - 1, MiCol)];
  LeftN := 0;
  if AvailL then
    LeftN := PalSizes[Plane][Idx(MiRow, MiCol - 1)];
  IA := Idx(MiRow - 1, MiCol) * 8;
  IL := Idx(MiRow, MiCol - 1) * 8;
  AboveIdx := 0;
  LeftIdx := 0;
  N := 0;
  while (AboveIdx < AboveN) and (LeftIdx < LeftN) do
  begin
    AboveC := PalColors[Plane][IA + AboveIdx];
    LeftC := PalColors[Plane][IL + LeftIdx];
    if LeftC < AboveC then
    begin
      if (N = 0) or (LeftC <> Cache[N - 1]) then
      begin
        Cache[N] := LeftC;
        Inc(N);
      end;
      Inc(LeftIdx);
    end
    else
    begin
      if (N = 0) or (AboveC <> Cache[N - 1]) then
      begin
        Cache[N] := AboveC;
        Inc(N);
      end;
      Inc(AboveIdx);
      if LeftC = AboveC then
        Inc(LeftIdx);
    end;
  end;
  while AboveIdx < AboveN do
  begin
    V := PalColors[Plane][IA + AboveIdx];
    Inc(AboveIdx);
    if (N = 0) or (V <> Cache[N - 1]) then
    begin
      Cache[N] := V;
      Inc(N);
    end;
  end;
  while LeftIdx < LeftN do
  begin
    V := PalColors[Plane][IL + LeftIdx];
    Inc(LeftIdx);
    if (N = 0) or (V <> Cache[N - 1]) then
    begin
      Cache[N] := V;
      Inc(N);
    end;
  end;
  Result := N;
end;

(* codes the colors of one sorted palette with the cache scheme (Y: strictly
   increasing, delta - 1 coded; U: non decreasing, delta coded) *)
procedure TAv1Enc.CodePaletteColors(Plane, N: Integer; const Pal: array of Integer);
var
  Cache: array[0..15] of Integer;
  Rem: array[0..7] of Integer;
  Used: array[0..7] of Boolean;
  CacheN, I, J, Idx_, NRem, MinBits, Extra, PBits, MaxD, D, Range_, Prev: Integer;
  Found: Boolean;
begin
  CacheN := GetPaletteCache(Plane, Cache);
  for I := 0 to N - 1 do
    Used[I] := False;
  Idx_ := 0;
  I := 0;
  while (I < CacheN) and (Idx_ < N) do
  begin
    Found := False;
    for J := 0 to N - 1 do
      if (not Used[J]) and (Pal[J] = Cache[I]) then
      begin
        Used[J] := True;
        Found := True;
        Break;
      end;
    PutLiteral(1, Ord(Found));
    if Found then
      Inc(Idx_);
    Inc(I);
  end;
  NRem := 0;
  for J := 0 to N - 1 do
    if not Used[J] then
    begin
      Rem[NRem] := Pal[J];
      Inc(NRem);
    end;
  if NRem = 0 then
    Exit;
  PutLiteral(BitDepth, Rem[0]);
  if NRem = 1 then
    Exit;
  MaxD := 0;
  for J := 1 to NRem - 1 do
  begin
    if Plane = 0 then D := Rem[J] - Rem[J - 1] - 1 else D := Rem[J] - Rem[J - 1];
    if D > MaxD then MaxD := D;
  end;
  MinBits := BitDepth - 3;
  Extra := BitsFor(MaxD) - MinBits;
  if Extra < 0 then Extra := 0;
  if Extra > 3 then Extra := 3;
  PutLiteral(2, Extra);
  PBits := MinBits + Extra;
  Prev := Rem[0];
  for J := 1 to NRem - 1 do
  begin
    if Plane = 0 then D := Rem[J] - Prev - 1 else D := Rem[J] - Prev;
    PutLiteral(PBits, D);
    Prev := Rem[J];
    if Plane = 0 then
      Range_ := (1 shl BitDepth) - Prev - 1
    else
      Range_ := (1 shl BitDepth) - Prev;
    PBits := Min(PBits, CeilLog2E(Range_));
  end;
end;

procedure TAv1Enc.CodePaletteModeInfoY;
var
  BsCtx, Ctx: Integer;
begin
  if (not PaletteAllowed) or (YMode <> DC_PRED) then
    Exit;
  BsCtx := Mi_Width_Log2[MiSize] + Mi_Height_Log2[MiSize] - 2;
  Ctx := 0;
  if AvailU and (PalSizes[0][Idx(MiRow - 1, MiCol)] > 0) then Inc(Ctx);
  if AvailL and (PalSizes[0][Idx(MiRow, MiCol - 1)] > 0) then Inc(Ctx);
  Put(@Cdf.Palette_Y_Mode[BsCtx, Ctx], 2, Ord(PaletteSizeY > 0));
  if PaletteSizeY > 0 then
  begin
    Put(@Cdf.Palette_Y_Size[BsCtx], 7, PaletteSizeY - 2);
    CodePaletteColors(0, PaletteSizeY, PalY);
  end;
end;

procedure TAv1Enc.CodePaletteModeInfoUV;
var
  BsCtx, I, MaxVal, D, MaxD, MinBits, Extra, PBits, RawBits, DeltaBits: Integer;
  Ds: array[0..7] of Integer;
begin
  if (not PaletteAllowed) or (not HasChroma) or (UVMode <> DC_PRED) then
    Exit;
  BsCtx := Mi_Width_Log2[MiSize] + Mi_Height_Log2[MiSize] - 2;
  Put(@Cdf.Palette_Uv_Mode[Ord(PaletteSizeY > 0)], 2, Ord(PaletteSizeUV > 0));
  if PaletteSizeUV = 0 then
    Exit;
  Put(@Cdf.Palette_Uv_Size[BsCtx], 7, PaletteSizeUV - 2);
  CodePaletteColors(1, PaletteSizeUV, PalU);
  (* V: delta or raw *)
  MaxVal := 1 shl BitDepth;
  MaxD := 0;
  for I := 1 to PaletteSizeUV - 1 do
  begin
    D := PalV[I] - PalV[I - 1];
    if D > MaxVal div 2 then D := D - MaxVal;
    if D < -(MaxVal div 2) then D := D + MaxVal;
    Ds[I] := D;
    if Abs(D) > MaxD then MaxD := Abs(D);
  end;
  MinBits := BitDepth - 4;
  Extra := BitsFor(MaxD) - MinBits;
  if Extra < 0 then Extra := 0;
  RawBits := PaletteSizeUV * BitDepth;
  DeltaBits := MaxInt;
  PBits := 0;
  if Extra <= 3 then
  begin
    PBits := MinBits + Extra;
    DeltaBits := 2 + BitDepth;
    for I := 1 to PaletteSizeUV - 1 do
      DeltaBits := DeltaBits + PBits + Ord(Ds[I] <> 0);
  end;
  if DeltaBits < RawBits then
  begin
    PutLiteral(1, 1);
    PutLiteral(2, Extra);
    PutLiteral(BitDepth, PalV[0]);
    for I := 1 to PaletteSizeUV - 1 do
    begin
      PutLiteral(PBits, Abs(Ds[I]));
      if Ds[I] <> 0 then
        PutLiteral(1, Ord(Ds[I] < 0));
    end;
  end
  else
  begin
    PutLiteral(1, 0);
    for I := 0 to PaletteSizeUV - 1 do
      PutLiteral(BitDepth, PalV[I]);
  end;
end;

procedure PutNS(E: TAv1Enc; N, V: Integer);
var
  W, M, T: Integer;
begin
  W := EncFloorLog2(N) + 1;
  M := (1 shl W) - N;
  if V < M then
    E.PutLiteral(W - 1, V)
  else
  begin
    T := V + M;
    E.PutLiteral(W - 1, T shr 1);
    E.PutLiteral(1, T and 1);
  end;
end;

(* get_palette_color_context + palette_color_idx for one position *)
procedure TAv1Enc.CodeColorMap(const Map: array of Byte; Stride, N, OnW, OnH: Integer; IsY: Boolean);
var
  I, J, R, C, K, M, MaxScore, MaxIdx, MaxOrder, Hash, Sym, Ctx: Integer;
  Scores, Order: array[0..PALETTE_COLORS - 1] of Integer;
  PC: PAv1Cdf;
begin
  PutNS(Self, N, Map[0]);
  for I := 1 to OnH + OnW - 2 do
    for J := Min(I, OnW - 1) downto Max(0, I - OnH + 1) do
    begin
      R := I - J;
      C := J;
      for K := 0 to PALETTE_COLORS - 1 do
      begin
        Scores[K] := 0;
        Order[K] := K;
      end;
      if C > 0 then Inc(Scores[Map[R * Stride + C - 1]], 2);
      if (R > 0) and (C > 0) then Inc(Scores[Map[(R - 1) * Stride + C - 1]], 1);
      if R > 0 then Inc(Scores[Map[(R - 1) * Stride + C]], 2);
      for K := 0 to PALETTE_NUM_NEIGHBORS - 1 do
      begin
        MaxScore := Scores[K];
        MaxIdx := K;
        for M := K + 1 to N - 1 do
          if Scores[M] > MaxScore then
          begin
            MaxScore := Scores[M];
            MaxIdx := M;
          end;
        if MaxIdx <> K then
        begin
          MaxScore := Scores[MaxIdx];
          MaxOrder := Order[MaxIdx];
          for M := MaxIdx downto K + 1 do
          begin
            Scores[M] := Scores[M - 1];
            Order[M] := Order[M - 1];
          end;
          Scores[K] := MaxScore;
          Order[K] := MaxOrder;
        end;
      end;
      Hash := 0;
      for K := 0 to PALETTE_NUM_NEIGHBORS - 1 do
        Hash := Hash + Scores[K] * Palette_Color_Hash_Multipliers[K];
      Ctx := Palette_Color_Context[Hash];
      Sym := 0;
      for K := 0 to N - 1 do
        if Order[K] = Map[R * Stride + C] then
        begin
          Sym := K;
          Break;
        end;
      if IsY then
        case N of
          2: PC := @Cdf.Palette_Size_2_Y_Color[Ctx];
          3: PC := @Cdf.Palette_Size_3_Y_Color[Ctx];
          4: PC := @Cdf.Palette_Size_4_Y_Color[Ctx];
          5: PC := @Cdf.Palette_Size_5_Y_Color[Ctx];
          6: PC := @Cdf.Palette_Size_6_Y_Color[Ctx];
          7: PC := @Cdf.Palette_Size_7_Y_Color[Ctx];
        else
          PC := @Cdf.Palette_Size_8_Y_Color[Ctx];
        end
      else
        case N of
          2: PC := @Cdf.Palette_Size_2_Uv_Color[Ctx];
          3: PC := @Cdf.Palette_Size_3_Uv_Color[Ctx];
          4: PC := @Cdf.Palette_Size_4_Uv_Color[Ctx];
          5: PC := @Cdf.Palette_Size_5_Uv_Color[Ctx];
          6: PC := @Cdf.Palette_Size_6_Uv_Color[Ctx];
          7: PC := @Cdf.Palette_Size_7_Uv_Color[Ctx];
        else
          PC := @Cdf.Palette_Size_8_Uv_Color[Ctx];
        end;
      Put(PC, N, Sym);
    end;
end;

procedure TAv1Enc.PaletteDims(Plane: Integer; out BW, BH, OnW, OnH: Integer);
begin
  BH := Block_Height[MiSize];
  BW := Block_Width[MiSize];
  OnH := Min(BH, (MiRows - MiRow) * MI_SIZE);
  OnW := Min(BW, (MiCols - MiCol) * MI_SIZE);
  if Plane > 0 then
  begin
    BH := BH shr SubY;
    BW := BW shr SubX;
    OnH := OnH shr SubY;
    OnW := OnW shr SubX;
    if BW < 4 then
    begin
      Inc(BW, 2);
      Inc(OnW, 2);
    end;
    if BH < 4 then
    begin
      Inc(BH, 2);
      Inc(OnH, 2);
    end;
  end;
end;

procedure TAv1Enc.CodePaletteTokensY;
var
  BW, BH, OnW, OnH: Integer;
begin
  if PaletteSizeY = 0 then
    Exit;
  PaletteDims(0, BW, BH, OnW, OnH);
  CodeColorMap(ColorMapY, PAL_STRIDE, PaletteSizeY, OnW, OnH, True);
end;

procedure TAv1Enc.CodePaletteTokensUV;
var
  BW, BH, OnW, OnH: Integer;
begin
  if PaletteSizeUV = 0 then
    Exit;
  PaletteDims(1, BW, BH, OnW, OnH);
  CodeColorMap(ColorMapUV, PAL_STRIDE, PaletteSizeUV, OnW, OnH, False);
end;

(* the color index maps: nearest palette entry of each source sample, with
   the decoder's replication outside the visible area *)
procedure TAv1Enc.BuildColorMap(Plane: Integer);
var
  BW, BH, OnW, OnH, X0, Y0, I, J, K, Best, D, BestD, S, SV, SS: Integer;
  Map: PByte;
begin
  PaletteDims(Plane, BW, BH, OnW, OnH);
  if Plane = 0 then
  begin
    X0 := MiCol * 4;
    Y0 := MiRow * 4;
    Map := @ColorMapY[0];
  end
  else
  begin
    X0 := (MiCol shr SubX) * 4;
    Y0 := (MiRow shr SubY) * 4;
    Map := @ColorMapUV[0];
  end;
  SS := Src[Plane].Stride;
  for I := 0 to OnH - 1 do
    for J := 0 to OnW - 1 do
    begin
      Best := 0;
      BestD := MaxInt;
      if Plane = 0 then
      begin
        S := Src[0].Data[Min(Y0 + I, PlaneH[0] - 1) * SS + Min(X0 + J, PlaneW[0] - 1)];
        for K := 0 to PaletteSizeY - 1 do
        begin
          D := Abs(S - PalY[K]);
          if D < BestD then begin BestD := D; Best := K; end;
        end;
      end
      else
      begin
        S := Src[1].Data[Min(Y0 + I, PlaneH[1] - 1) * SS + Min(X0 + J, PlaneW[1] - 1)];
        SV := Src[2].Data[Min(Y0 + I, PlaneH[2] - 1) * SS + Min(X0 + J, PlaneW[2] - 1)];
        for K := 0 to PaletteSizeUV - 1 do
        begin
          D := Sqr(S - PalU[K]) + Sqr(SV - PalV[K]);
          if D < BestD then begin BestD := D; Best := K; end;
        end;
      end;
      Map[I * PAL_STRIDE + J] := Best;
    end;
  for I := 0 to OnH - 1 do
    for J := OnW to BW - 1 do
      Map[I * PAL_STRIDE + J] := Map[I * PAL_STRIDE + OnW - 1];
  for I := OnH to BH - 1 do
    for J := 0 to BW - 1 do
      Map[I * PAL_STRIDE + J] := Map[(OnH - 1) * PAL_STRIDE + J];
end;

(* candidate palettes of a block: Count palettes (sizes descending) in
   Pals[k * 8 ..], sizes in Sizes[k]; Plane 0 = luma, 1 = (U, V) pairs
   (V values in PalsV). Returns the number of candidates. *)
function TAv1Enc.PaletteCandidates(Plane: Integer; var Pals, PalsV: array of Integer;
  var Sizes: array of Integer; MaxCands: Integer): Integer;
const
  MAXDISTINCT = 64;
var
  BW, BH, OnW, OnH, X0, Y0, I, J, K, N, Total, V, U, Key, It, Best, D, BestD, NC, Q: Integer;
  Keys, Cnt: array[0..MAXDISTINCT - 1] of Integer;
  Cy, Cv: array[0..7] of Double;
  Sy, Sv, Sw: array[0..7] of Double;
  Found: Boolean;
  Tmp: array[0..7] of Integer;
  TmpV: array[0..7] of Integer;
begin
  Result := 0;
  PaletteDims(Plane, BW, BH, OnW, OnH);
  if Plane > 0 then
  begin
    (* chroma dims without the +2 extension *)
    OnW := Min(OnW, (MiCols * 4 - MiCol * 4) shr SubX);
    OnH := Min(OnH, (MiRows * 4 - MiRow * 4) shr SubY);
    if OnW < 1 then OnW := 1;
    if OnH < 1 then OnH := 1;
    X0 := (MiCol shr SubX) * 4;
    Y0 := (MiRow shr SubY) * 4;
  end
  else
  begin
    X0 := MiCol * 4;
    Y0 := MiRow * 4;
  end;
  (* distinct values (or pairs) with counts *)
  N := 0;
  Total := 0;
  for I := 0 to OnH - 1 do
    for J := 0 to OnW - 1 do
    begin
      U := Src[Plane].Data[(Y0 + I) * Src[Plane].Stride + X0 + J];
      if Plane > 0 then
      begin
        V := Src[2].Data[(Y0 + I) * Src[2].Stride + X0 + J];
        Key := (U shl 16) or V;
      end
      else
        Key := U;
      Found := False;
      for K := 0 to N - 1 do
        if Keys[K] = Key then
        begin
          Inc(Cnt[K]);
          Found := True;
          Break;
        end;
      if not Found then
      begin
        if N >= MAXDISTINCT then
          Exit;
        Keys[N] := Key;
        Cnt[N] := 1;
        Inc(N);
      end;
      Inc(Total);
    end;
  if N < 2 then
    Exit;
  (* sort by count descending *)
  for I := 1 to N - 1 do
  begin
    Key := Keys[I];
    V := Cnt[I];
    J := I - 1;
    while (J >= 0) and (Cnt[J] < V) do
    begin
      Keys[J + 1] := Keys[J];
      Cnt[J + 1] := Cnt[J];
      Dec(J);
    end;
    Keys[J + 1] := Key;
    Cnt[J + 1] := V;
  end;
  NC := Min(N, PALETTE_MAX_SIZE);
  while (NC >= 2) and (Result < MaxCands) do
  begin
    (* k-means initialised with the NC most frequent values *)
    for K := 0 to NC - 1 do
    begin
      if Plane > 0 then
      begin
        Cy[K] := Keys[K] shr 16;
        Cv[K] := Keys[K] and $FFFF;
      end
      else
      begin
        Cy[K] := Keys[K];
        Cv[K] := 0;
      end;
    end;
    if N > NC then
      for It := 0 to 7 do
      begin
        for K := 0 to NC - 1 do
        begin
          Sy[K] := 0; Sv[K] := 0; Sw[K] := 0;
        end;
        for I := 0 to N - 1 do
        begin
          if Plane > 0 then begin U := Keys[I] shr 16; V := Keys[I] and $FFFF; end
          else begin U := Keys[I]; V := 0; end;
          Best := 0;
          BestD := MaxInt;
          for K := 0 to NC - 1 do
          begin
            D := Round(Sqr(U - Cy[K]) + Sqr(V - Cv[K]));
            if D < BestD then begin BestD := D; Best := K; end;
          end;
          Sy[Best] := Sy[Best] + U * Cnt[I];
          Sv[Best] := Sv[Best] + V * Cnt[I];
          Sw[Best] := Sw[Best] + Cnt[I];
        end;
        for K := 0 to NC - 1 do
          if Sw[K] > 0 then
          begin
            Cy[K] := Sy[K] / Sw[K];
            Cv[K] := Sv[K] / Sw[K];
          end;
      end;
    (* round, sort by Y (or U), make Y unique *)
    Q := 0;
    for K := 0 to NC - 1 do
    begin
      U := Round(Cy[K]);
      V := Round(Cv[K]);
      if U < 0 then U := 0;
      if U > (1 shl BitDepth) - 1 then U := (1 shl BitDepth) - 1;
      if V < 0 then V := 0;
      if V > (1 shl BitDepth) - 1 then V := (1 shl BitDepth) - 1;
      Found := False;
      for J := 0 to Q - 1 do
        if (Tmp[J] = U) and ((Plane = 0) or (TmpV[J] = V)) then
          Found := True;
      if Found then
        Continue;
      (* insertion by U *)
      J := Q - 1;
      while (J >= 0) and (Tmp[J] > U) do
      begin
        Tmp[J + 1] := Tmp[J];
        TmpV[J + 1] := TmpV[J];
        Dec(J);
      end;
      Tmp[J + 1] := U;
      TmpV[J + 1] := V;
      Inc(Q);
    end;
    if Q >= 2 then
    begin
      for K := 0 to Q - 1 do
      begin
        Pals[Result * 8 + K] := Tmp[K];
        PalsV[Result * 8 + K] := TmpV[K];
      end;
      Sizes[Result] := Q;
      Inc(Result);
    end;
    if NC > 4 then
      Dec(NC, 2)
    else
      Dec(NC);
    if Total = 0 then ;
  end;
end;

(* allow_screen_content_tools when enough 16x16 luma blocks have 2..8 distinct values *)
procedure TAv1Enc.DetectScreenContent;
var
  BX, BY, X, Y, K, N, V, Total, Pal, VMin, VMax: Integer;
  Vals: array[0..8] of Integer;
  Found: Boolean;
begin
  AllowSct := False;
  Total := 0;
  Pal := 0;
  BY := 0;
  while BY + 16 <= H do
  begin
    BX := 0;
    while BX + 16 <= W do
    begin
      N := 0;
      for Y := BY to BY + 15 do
      begin
        for X := BX to BX + 15 do
        begin
          V := Src[0].Data[Y * Src[0].Stride + X];
          Found := False;
          for K := 0 to N - 1 do
            if Vals[K] = V then
            begin
              Found := True;
              Break;
            end;
          if not Found then
          begin
            Vals[N] := V;
            Inc(N);
            if N > 8 then
              Break;
          end;
        end;
        if N > 8 then
          Break;
      end;
      Inc(Total);
      if (N >= 2) and (N <= 8) then
      begin
        VMin := Vals[0];
        VMax := Vals[0];
        for K := 1 to N - 1 do
        begin
          if Vals[K] < VMin then VMin := Vals[K];
          if Vals[K] > VMax then VMax := Vals[K];
        end;
        if VMax - VMin >= (32 shl (BitDepth - 8)) then
          Inc(Pal);
      end;
      Inc(BX, 16);
    end;
    Inc(BY, 16);
  end;
  AllowSct := (Total > 0) and (Pal * 10 >= Total);
end;
