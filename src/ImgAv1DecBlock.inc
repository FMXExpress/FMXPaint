(* ImgAv1DecBlock.inc - tile and block level syntax of ImgAv1Dec (spec 5.11, 6.10, 7.10.2, 8.3).
   Included by ImgAv1Dec.pas. *)

(* ---------------------------------------------------------------------- *)
(* Tile                                                                    *)
(* ---------------------------------------------------------------------- *)

procedure TAv1Decoder.DecodeTile;
var
  sbSize, sbSize4, R, C, I, P, Pass, CIdx: Integer;
begin
  (* clear_above_context *)
  for P := 0 to 2 do
  begin
    FillChar(AboveLevelContext[P][0], CtxStrideA, 0);
    FillChar(AboveDcContext[P][0], CtxStrideA, 0);
  end;
  for I := 0 to FRAME_LF_COUNT - 1 do
    DeltaLF[I] := 0;
  for P := 0 to NumPlanes - 1 do
    for Pass := 0 to 1 do
    begin
      RefSgrXqd[P][Pass] := Sgrproj_Xqd_Mid[Pass];
      for I := 0 to WIENER_COEFFS - 1 do
        RefLrWiener[P][Pass][I] := Wiener_Taps_Mid[I];
    end;
  if Seq.use_128x128_superblock <> 0 then
    sbSize := BLOCK_128X128
  else
    sbSize := BLOCK_64X64;
  sbSize4 := Num_4x4_Blocks_Wide[sbSize];
  R := MiRowStart;
  while R < MiRowEnd do
  begin
    (* clear_left_context *)
    for P := 0 to 2 do
    begin
      FillChar(LeftLevelContext[P][0], CtxStrideL, 0);
      FillChar(LeftDcContext[P][0], CtxStrideL, 0);
    end;
    C := MiColStart;
    while C < MiColEnd do
    begin
      ReadDeltas := Fh.delta_q_present <> 0;
      (* clear_cdef *)
      CIdx := (R shr 4) * Post.CdefCols + (C shr 4);
      Post.CdefIdx[CIdx] := -1;
      if Seq.use_128x128_superblock <> 0 then
      begin
        if C + 16 < MiCols then
          Post.CdefIdx[CIdx + 1] := -1;
        if R + 16 < MiRows then
        begin
          Post.CdefIdx[CIdx + Post.CdefCols] := -1;
          if C + 16 < MiCols then
            Post.CdefIdx[CIdx + Post.CdefCols + 1] := -1;
        end;
      end;
      ClearBlockDecodedFlags(R, C, sbSize4);
      ReadLr(R, C, sbSize);
      DecodePartition(R, C, sbSize);
      Inc(C, sbSize4);
    end;
    Inc(R, sbSize4);
  end;
end;

procedure TAv1Decoder.ClearBlockDecodedFlags(R, C, SbSize4: Integer);
var
  Plane, sx, sy, sbWidth4, sbHeight4, X, Y: Integer;
begin
  for Plane := 0 to NumPlanes - 1 do
  begin
    if Plane > 0 then
    begin
      sx := SubX;
      sy := SubY;
    end
    else
    begin
      sx := 0;
      sy := 0;
    end;
    sbWidth4 := (MiColEnd - C) shr sx;
    sbHeight4 := (MiRowEnd - R) shr sy;
    for Y := -1 to SbSize4 shr sy do
      for X := -1 to SbSize4 shr sx do
      begin
        if (Y < 0) and (X < sbWidth4) then
          BlockDecoded[Plane][Y + 1][X + 1] := True
        else if (X < 0) and (Y < sbHeight4) then
          BlockDecoded[Plane][Y + 1][X + 1] := True
        else
          BlockDecoded[Plane][Y + 1][X + 1] := False;
      end;
    BlockDecoded[Plane][(SbSize4 shr sy) + 1][0] := False;
  end;
end;

function TAv1Decoder.IsInside(CandR, CandC: Integer): Boolean;
begin
  Result := (CandC >= MiColStart) and (CandC < MiColEnd) and
    (CandR >= MiRowStart) and (CandR < MiRowEnd);
end;

(* ---------------------------------------------------------------------- *)
(* Partition / block                                                       *)
(* ---------------------------------------------------------------------- *)

procedure TAv1Decoder.DecodePartition(R, C, BSize: Integer);
var
  num4x4, halfBlock4x4, quarterBlock4x4, bsl, Ctx, N, partition, subSize, splitSize: Integer;
  hasRows, hasCols, Above, Left: Boolean;
  PCdf: PWordArr;
  Tmp: array[0..2] of Word;
  psum: Integer;
begin
  if (R >= MiRows) or (C >= MiCols) then
    Exit;
  AvailU := IsInside(R - 1, C);
  AvailL := IsInside(R, C - 1);
  num4x4 := Num_4x4_Blocks_Wide[BSize];
  halfBlock4x4 := num4x4 shr 1;
  quarterBlock4x4 := halfBlock4x4 shr 1;
  hasRows := (R + halfBlock4x4) < MiRows;
  hasCols := (C + halfBlock4x4) < MiCols;
  if BSize < BLOCK_8X8 then
    partition := PARTITION_NONE
  else
  begin
    bsl := Mi_Width_Log2[BSize];
    Above := AvailU and (Mi_Width_Log2[Post.MiSizes[(R - 1) * MiCols + C]] < bsl);
    Left := AvailL and (Mi_Height_Log2[Post.MiSizes[R * MiCols + C - 1]] < bsl);
    Ctx := Ord(Left) * 2 + Ord(Above);
    case bsl of
      1: begin PCdf := @Cdf.Partition_W8[Ctx]; N := 4; end;
      2: begin PCdf := @Cdf.Partition_W16[Ctx]; N := 10; end;
      3: begin PCdf := @Cdf.Partition_W32[Ctx]; N := 10; end;
      4: begin PCdf := @Cdf.Partition_W64[Ctx]; N := 10; end;
    else
      begin PCdf := @Cdf.Partition_W128[Ctx]; N := 8; end;
    end;
    if hasRows and hasCols then
      partition := ReadSymbol(PCdf, N)
    else if hasCols then
    begin
      (* split_or_horz *)
      psum := PCdf^[PARTITION_VERT] - PCdf^[PARTITION_VERT - 1] +
        PCdf^[PARTITION_SPLIT] - PCdf^[PARTITION_SPLIT - 1] +
        PCdf^[PARTITION_HORZ_A] - PCdf^[PARTITION_HORZ_A - 1] +
        PCdf^[PARTITION_VERT_A] - PCdf^[PARTITION_VERT_A - 1] +
        PCdf^[PARTITION_VERT_B] - PCdf^[PARTITION_VERT_B - 1];
      if BSize <> BLOCK_128X128 then
        psum := psum + PCdf^[PARTITION_VERT_4] - PCdf^[PARTITION_VERT_4 - 1];
      Tmp[0] := Word((1 shl 15) - psum);
      Tmp[1] := 1 shl 15;
      Tmp[2] := 0;
      if ReadSymbol(@Tmp, 2) <> 0 then
        partition := PARTITION_SPLIT
      else
        partition := PARTITION_HORZ;
    end
    else if hasRows then
    begin
      (* split_or_vert *)
      psum := PCdf^[PARTITION_HORZ] - PCdf^[PARTITION_HORZ - 1] +
        PCdf^[PARTITION_SPLIT] - PCdf^[PARTITION_SPLIT - 1] +
        PCdf^[PARTITION_HORZ_A] - PCdf^[PARTITION_HORZ_A - 1] +
        PCdf^[PARTITION_HORZ_B] - PCdf^[PARTITION_HORZ_B - 1] +
        PCdf^[PARTITION_VERT_A] - PCdf^[PARTITION_VERT_A - 1];
      if BSize <> BLOCK_128X128 then
        psum := psum + PCdf^[PARTITION_HORZ_4] - PCdf^[PARTITION_HORZ_4 - 1];
      Tmp[0] := Word((1 shl 15) - psum);
      Tmp[1] := 1 shl 15;
      Tmp[2] := 0;
      if ReadSymbol(@Tmp, 2) <> 0 then
        partition := PARTITION_SPLIT
      else
        partition := PARTITION_VERT;
    end
    else
      partition := PARTITION_SPLIT;
  end;
  subSize := Partition_Subsize[partition][BSize];
  splitSize := Partition_Subsize[PARTITION_SPLIT][BSize];
  if subSize >= BLOCK_SIZES then
    Fail('invalid partition');
  case partition of
    PARTITION_NONE:
      DecodeBlock(R, C, subSize);
    PARTITION_HORZ:
      begin
        DecodeBlock(R, C, subSize);
        if hasRows then
          DecodeBlock(R + halfBlock4x4, C, subSize);
      end;
    PARTITION_VERT:
      begin
        DecodeBlock(R, C, subSize);
        if hasCols then
          DecodeBlock(R, C + halfBlock4x4, subSize);
      end;
    PARTITION_SPLIT:
      begin
        DecodePartition(R, C, subSize);
        DecodePartition(R, C + halfBlock4x4, subSize);
        DecodePartition(R + halfBlock4x4, C, subSize);
        DecodePartition(R + halfBlock4x4, C + halfBlock4x4, subSize);
      end;
    PARTITION_HORZ_A:
      begin
        DecodeBlock(R, C, splitSize);
        DecodeBlock(R, C + halfBlock4x4, splitSize);
        DecodeBlock(R + halfBlock4x4, C, subSize);
      end;
    PARTITION_HORZ_B:
      begin
        DecodeBlock(R, C, subSize);
        DecodeBlock(R + halfBlock4x4, C, splitSize);
        DecodeBlock(R + halfBlock4x4, C + halfBlock4x4, splitSize);
      end;
    PARTITION_VERT_A:
      begin
        DecodeBlock(R, C, splitSize);
        DecodeBlock(R + halfBlock4x4, C, splitSize);
        DecodeBlock(R, C + halfBlock4x4, subSize);
      end;
    PARTITION_VERT_B:
      begin
        DecodeBlock(R, C, subSize);
        DecodeBlock(R, C + halfBlock4x4, splitSize);
        DecodeBlock(R + halfBlock4x4, C + halfBlock4x4, splitSize);
      end;
    PARTITION_HORZ_4:
      begin
        DecodeBlock(R + quarterBlock4x4 * 0, C, subSize);
        DecodeBlock(R + quarterBlock4x4 * 1, C, subSize);
        DecodeBlock(R + quarterBlock4x4 * 2, C, subSize);
        if R + quarterBlock4x4 * 3 < MiRows then
          DecodeBlock(R + quarterBlock4x4 * 3, C, subSize);
      end;
  else
    begin
      DecodeBlock(R, C + quarterBlock4x4 * 0, subSize);
      DecodeBlock(R, C + quarterBlock4x4 * 1, subSize);
      DecodeBlock(R, C + quarterBlock4x4 * 2, subSize);
      if C + quarterBlock4x4 * 3 < MiCols then
        DecodeBlock(R, C + quarterBlock4x4 * 3, subSize);
    end;
  end;
end;

procedure TAv1Decoder.DecodeBlock(R, C, SubSize: Integer);
var
  bw4, bh4, X, Y, XEnd, YEnd, Idx, I: Integer;
begin
  MiRow := R;
  MiCol := C;
  MiSize := SubSize;
  bw4 := Num_4x4_Blocks_Wide[SubSize];
  bh4 := Num_4x4_Blocks_High[SubSize];
  if (bh4 = 1) and (SubY <> 0) and ((MiRow and 1) = 0) then
    HasChroma := False
  else if (bw4 = 1) and (SubX <> 0) and ((MiCol and 1) = 0) then
    HasChroma := False
  else
    HasChroma := NumPlanes > 1;
  AvailU := IsInside(R - 1, C);
  AvailL := IsInside(R, C - 1);
  AvailUChroma := AvailU;
  AvailLChroma := AvailL;
  if HasChroma then
  begin
    if (SubY <> 0) and (bh4 = 1) then
      AvailUChroma := IsInside(R - 2, C);
    if (SubX <> 0) and (bw4 = 1) then
      AvailLChroma := IsInside(R, C - 2);
    if GetPlaneResidualSize(MiSize, 1) >= BLOCK_SIZES then
      Fail('invalid block size for the chroma subsampling');
  end
  else
  begin
    AvailUChroma := False;
    AvailLChroma := False;
  end;
  IntraFrameModeInfo;
  Inc(Stats.Blocks);
  if (PaletteSizeY > 0) or (PaletteSizeUV > 0) then Inc(Stats.PaletteBlocks);
  if use_intrabc <> 0 then Inc(Stats.IntrabcBlocks);
  if use_filter_intra <> 0 then Inc(Stats.FilterIntraBlocks);
  if HasChroma and (UVMode = UV_CFL_PRED) and (use_intrabc = 0) then Inc(Stats.CflBlocks);
  if segment_id <> 0 then Inc(Stats.SegmentedBlocks);
  PaletteTokens;
  ReadBlockTxSize;
  if skip <> 0 then
    ResetBlockContext(bw4, bh4);
  XEnd := IMin(bw4, MiCols - C);
  YEnd := IMin(bh4, MiRows - R);
  for Y := 0 to YEnd - 1 do
  begin
    Idx := (R + Y) * MiCols + C;
    for X := 0 to XEnd - 1 do
    begin
      Post.YModes[Idx + X] := YMode;
      if HasChroma then
        UVModes[Idx + X] := UVMode;
      Written[Idx + X] := 1;
      if is_inter <> 0 then
      begin
        MvRows[Idx + X] := MvBlk[0];
        MvCols[Idx + X] := MvBlk[1];
      end;
    end;
  end;
  FilterTypeY := GetFilterType(0);
  if HasChroma then
    FilterTypeUV := GetFilterType(1);
  ComputePrediction;
  Residual;
  for Y := 0 to YEnd - 1 do
  begin
    Idx := (R + Y) * MiCols + C;
    for X := 0 to XEnd - 1 do
    begin
      IsInters[Idx + X] := is_inter;
      Post.Skips[Idx + X] := skip;
      Post.MiSizes[Idx + X] := MiSize;
      Post.SegmentIds[Idx + X] := segment_id;
      if Fh.allow_screen_content_tools <> 0 then
      begin
        PaletteSizes[0][Idx + X] := PaletteSizeY;
        PaletteSizes[1][Idx + X] := PaletteSizeUV;
        for I := 0 to PaletteSizeY - 1 do
          PaletteColors[0][(Idx + X) * 8 + I] := palette_colors_y[I];
        for I := 0 to PaletteSizeUV - 1 do
          PaletteColors[1][(Idx + X) * 8 + I] := palette_colors_u[I];
      end;
      for I := 0 to FRAME_LF_COUNT - 1 do
        Post.DeltaLFs[(Idx + X) * 4 + I] := DeltaLF[I];
    end;
  end;
end;

procedure TAv1Decoder.IntraFrameModeInfo;
var
  AboveMode, LeftMode, Ctx: Integer;
  CflAllowed: Boolean;
begin
  skip := 0;
  if Fh.SegIdPreSkip <> 0 then
    IntraSegmentId;
  ReadSkip;
  if Fh.SegIdPreSkip = 0 then
    IntraSegmentId;
  ReadCdef;
  ReadDeltaQIndex;
  ReadDeltaLf;
  ReadDeltas := False;
  if Fh.allow_intrabc <> 0 then
    use_intrabc := ReadSymbol(@Cdf.Intrabc, 2)
  else
    use_intrabc := 0;
  use_filter_intra := 0;
  AngleDeltaY := 0;
  AngleDeltaUV := 0;
  if use_intrabc <> 0 then
  begin
    is_inter := 1;
    YMode := DC_PRED;
    UVMode := DC_PRED;
    PaletteSizeY := 0;
    PaletteSizeUV := 0;
    FindMvStack;
    AssignMv;
  end
  else
  begin
    is_inter := 0;
    if AvailU then
      AboveMode := Intra_Mode_Context[Post.YModes[(MiRow - 1) * MiCols + MiCol]]
    else
      AboveMode := Intra_Mode_Context[DC_PRED];
    if AvailL then
      LeftMode := Intra_Mode_Context[Post.YModes[MiRow * MiCols + MiCol - 1]]
    else
      LeftMode := Intra_Mode_Context[DC_PRED];
    YMode := ReadSymbol(@Cdf.Intra_Frame_Y_Mode[AboveMode][LeftMode], INTRA_MODES);
    (* intra_angle_info_y *)
    if (MiSize >= BLOCK_8X8) and Av1IsDirectionalMode(YMode) then
      AngleDeltaY := ReadSymbol(@Cdf.Angle_Delta[YMode - V_PRED], 2 * MAX_ANGLE_DELTA + 1) -
        MAX_ANGLE_DELTA;
    if HasChroma then
    begin
      if (Lossless <> 0) and (GetPlaneResidualSize(MiSize, 1) = BLOCK_4X4) then
        CflAllowed := True
      else if (Lossless = 0) and (IMax(Block_Width[MiSize], Block_Height[MiSize]) <= 32) then
        CflAllowed := True
      else
        CflAllowed := False;
      if CflAllowed then
        UVMode := ReadSymbol(@Cdf.Uv_Mode_Cfl_Allowed[YMode], UV_INTRA_MODES_CFL_ALLOWED)
      else
        UVMode := ReadSymbol(@Cdf.Uv_Mode_Cfl_Not_Allowed[YMode], UV_INTRA_MODES_CFL_NOT_ALLOWED);
      if UVMode = UV_CFL_PRED then
        ReadCflAlphas;
      (* intra_angle_info_uv *)
      if (MiSize >= BLOCK_8X8) and Av1IsDirectionalMode(UVMode) then
        AngleDeltaUV := ReadSymbol(@Cdf.Angle_Delta[UVMode - V_PRED], 2 * MAX_ANGLE_DELTA + 1) -
          MAX_ANGLE_DELTA;
    end;
    PaletteSizeY := 0;
    PaletteSizeUV := 0;
    if (MiSize >= BLOCK_8X8) and (Block_Width[MiSize] <= 64) and (Block_Height[MiSize] <= 64) and
      (Fh.allow_screen_content_tools <> 0) then
      PaletteModeInfo;
    FilterIntraModeInfo;
  end;
  Ctx := 0;
  if Ctx <> 0 then ;
end;

procedure TAv1Decoder.IntraSegmentId;
begin
  if Fh.segmentation_enabled <> 0 then
    ReadSegmentId
  else
    segment_id := 0;
  Lossless := Fh.LosslessArray[segment_id];
end;

procedure TAv1Decoder.ReadSegmentId;
var
  prevUL, prevU, prevL, pred, Ctx, Diff, Mx, V: Integer;
begin
  if AvailU and AvailL then
    prevUL := Post.SegmentIds[(MiRow - 1) * MiCols + MiCol - 1]
  else
    prevUL := -1;
  if AvailU then
    prevU := Post.SegmentIds[(MiRow - 1) * MiCols + MiCol]
  else
    prevU := -1;
  if AvailL then
    prevL := Post.SegmentIds[MiRow * MiCols + MiCol - 1]
  else
    prevL := -1;
  if prevU = -1 then
  begin
    if prevL = -1 then pred := 0 else pred := prevL;
  end
  else if prevL = -1 then
    pred := prevU
  else if prevUL = prevU then
    pred := prevU
  else
    pred := prevL;
  if skip <> 0 then
  begin
    segment_id := pred;
    Exit;
  end;
  if prevUL < 0 then
    Ctx := 0
  else if (prevUL = prevU) and (prevUL = prevL) then
    Ctx := 2
  else if (prevUL = prevU) or (prevUL = prevL) or (prevU = prevL) then
    Ctx := 1
  else
    Ctx := 0;
  Diff := ReadSymbol(@Cdf.Segment_Id[Ctx], MAX_SEGMENTS);
  Mx := Fh.LastActiveSegId + 1;
  (* neg_deinterleave( diff, pred, max ) *)
  if pred = 0 then
    V := Diff
  else if pred >= (Mx - 1) then
    V := Mx - Diff - 1
  else if 2 * pred < Mx then
  begin
    if Diff <= 2 * pred then
    begin
      if (Diff and 1) <> 0 then
        V := pred + ((Diff + 1) shr 1)
      else
        V := pred - (Diff shr 1);
    end
    else
      V := Diff;
  end
  else
  begin
    if Diff <= 2 * (Mx - pred - 1) then
    begin
      if (Diff and 1) <> 0 then
        V := pred + ((Diff + 1) shr 1)
      else
        V := pred - (Diff shr 1);
    end
    else
      V := Mx - (Diff + 1);
  end;
  if (V < 0) or (V >= MAX_SEGMENTS) then
    Fail('segment_id out of range');
  segment_id := V;
end;

function TAv1Decoder.SegFeatureActive(Feature: Integer): Boolean;
begin
  Result := (Fh.segmentation_enabled <> 0) and (Fh.FeatureEnabled[segment_id][Feature] <> 0);
end;

procedure TAv1Decoder.ReadSkip;
var
  Ctx: Integer;
begin
  if (Fh.SegIdPreSkip <> 0) and SegFeatureActive(SEG_LVL_SKIP) then
    skip := 1
  else
  begin
    Ctx := 0;
    if AvailU then
      Inc(Ctx, Post.Skips[(MiRow - 1) * MiCols + MiCol]);
    if AvailL then
      Inc(Ctx, Post.Skips[MiRow * MiCols + MiCol - 1]);
    skip := ReadSymbol(@Cdf.Skip[Ctx], 2);
  end;
end;

procedure TAv1Decoder.ReadCdef;
var
  R, C, W4, H4, I, J, V: Integer;
begin
  if (skip <> 0) or (Fh.CodedLossless <> 0) or (Seq.enable_cdef = 0) or (Fh.allow_intrabc <> 0) then
    Exit;
  R := MiRow and not 15;
  C := MiCol and not 15;
  if Post.CdefIdx[(R shr 4) * Post.CdefCols + (C shr 4)] = -1 then
  begin
    V := ReadLiteral(Fh.cdef_bits);
    Inc(Stats.CdefBlocks64);
    W4 := Num_4x4_Blocks_Wide[MiSize];
    H4 := Num_4x4_Blocks_High[MiSize];
    I := R;
    while (I < R + H4) and (I < MiRows) do
    begin
      J := C;
      while (J < C + W4) and (J < MiCols) do
      begin
        Post.CdefIdx[(I shr 4) * Post.CdefCols + (J shr 4)] := V;
        Inc(J, 16);
      end;
      Inc(I, 16);
    end;
  end;
end;

procedure TAv1Decoder.ReadDeltaQIndex;
var
  sbSize, delta_q_abs, delta_q_rem_bits, reducedDeltaQIndex: Integer;
begin
  if Seq.use_128x128_superblock <> 0 then sbSize := BLOCK_128X128 else sbSize := BLOCK_64X64;
  if (MiSize = sbSize) and (skip <> 0) then
    Exit;
  if ReadDeltas then
  begin
    delta_q_abs := ReadSymbol(@Cdf.Delta_Q, DELTA_Q_SMALL + 1);
    if delta_q_abs = DELTA_Q_SMALL then
    begin
      delta_q_rem_bits := ReadLiteral(3) + 1;
      delta_q_abs := ReadLiteral(delta_q_rem_bits) + (1 shl delta_q_rem_bits) + 1;
    end;
    if delta_q_abs <> 0 then
    begin
      if ReadLiteral(1) <> 0 then
        reducedDeltaQIndex := -delta_q_abs
      else
        reducedDeltaQIndex := delta_q_abs;
      CurrentQIndex := Clip3(1, 255, CurrentQIndex + reducedDeltaQIndex * (1 shl Fh.delta_q_res));
    end;
  end;
end;

procedure TAv1Decoder.ReadDeltaLf;
var
  sbSize, frameLfCount, I, delta_lf_abs, N, deltaLfAbs, reducedDeltaLfLevel: Integer;
begin
  if Seq.use_128x128_superblock <> 0 then sbSize := BLOCK_128X128 else sbSize := BLOCK_64X64;
  if (MiSize = sbSize) and (skip <> 0) then
    Exit;
  if ReadDeltas and (Fh.delta_lf_present <> 0) then
  begin
    frameLfCount := 1;
    if Fh.delta_lf_multi <> 0 then
    begin
      if NumPlanes > 1 then
        frameLfCount := FRAME_LF_COUNT
      else
        frameLfCount := FRAME_LF_COUNT - 2;
    end;
    for I := 0 to frameLfCount - 1 do
    begin
      if Fh.delta_lf_multi = 0 then
        delta_lf_abs := ReadSymbol(@Cdf.Delta_Lf, DELTA_LF_SMALL + 1)
      else
        delta_lf_abs := ReadSymbol(@Cdf.Delta_Lf_Multi[I], DELTA_LF_SMALL + 1);
      if delta_lf_abs = DELTA_LF_SMALL then
      begin
        N := ReadLiteral(3) + 1;
        deltaLfAbs := ReadLiteral(N) + (1 shl N) + 1;
      end
      else
        deltaLfAbs := delta_lf_abs;
      if deltaLfAbs <> 0 then
      begin
        if ReadLiteral(1) <> 0 then
          reducedDeltaLfLevel := -deltaLfAbs
        else
          reducedDeltaLfLevel := deltaLfAbs;
        DeltaLF[I] := Clip3(-MAX_LOOP_FILTER, MAX_LOOP_FILTER,
          DeltaLF[I] + reducedDeltaLfLevel * (1 shl Fh.delta_lf_res));
      end;
    end;
  end;
end;

procedure TAv1Decoder.ReadCflAlphas;
var
  cfl_alpha_signs, signU, signV, Ctx: Integer;
begin
  cfl_alpha_signs := ReadSymbol(@Cdf.Cfl_Sign, CFL_JOINT_SIGNS);
  signU := (cfl_alpha_signs + 1) div 3;
  signV := (cfl_alpha_signs + 1) mod 3;
  if signU <> CFL_SIGN_ZERO then
  begin
    Ctx := (signU - 1) * 3 + signV;
    CflAlphaU := 1 + ReadSymbol(@Cdf.Cfl_Alpha[Ctx], CFL_ALPHABET_SIZE);
    if signU = CFL_SIGN_NEG then
      CflAlphaU := -CflAlphaU;
  end
  else
    CflAlphaU := 0;
  if signV <> CFL_SIGN_ZERO then
  begin
    Ctx := (signV - 1) * 3 + signU;
    CflAlphaV := 1 + ReadSymbol(@Cdf.Cfl_Alpha[Ctx], CFL_ALPHABET_SIZE);
    if signV = CFL_SIGN_NEG then
      CflAlphaV := -CflAlphaV;
  end
  else
    CflAlphaV := 0;
end;

procedure TAv1Decoder.FilterIntraModeInfo;
begin
  use_filter_intra := 0;
  if (Seq.enable_filter_intra <> 0) and (YMode = DC_PRED) and (PaletteSizeY = 0) and
    (IMax(Block_Width[MiSize], Block_Height[MiSize]) <= 32) then
  begin
    use_filter_intra := ReadSymbol(@Cdf.Filter_Intra[MiSize], 2);
    if use_filter_intra <> 0 then
      filter_intra_mode := ReadSymbol(@Cdf.Filter_Intra_Mode, 5);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Palette                                                                 *)
(* ---------------------------------------------------------------------- *)

procedure SortInts(var A: array of Integer; N: Integer);
var
  I, J, T: Integer;
begin
  for I := 1 to N - 1 do
  begin
    T := A[I];
    J := I - 1;
    while (J >= 0) and (A[J] > T) do
    begin
      A[J + 1] := A[J];
      Dec(J);
    end;
    A[J + 1] := T;
  end;
end;

function TAv1Decoder.GetPaletteCache(Plane: Integer; var Cache: array of Integer): Integer;
var
  aboveN, leftN, aboveIdx, leftIdx, N, aboveC, leftC, Val, AIdx, LIdx: Integer;
begin
  aboveN := 0;
  AIdx := 0;
  LIdx := 0;
  if ((MiRow * MI_SIZE) mod 64) <> 0 then
  begin
    AIdx := (MiRow - 1) * MiCols + MiCol;
    aboveN := PaletteSizes[Plane][AIdx];
  end;
  leftN := 0;
  if AvailL then
  begin
    LIdx := MiRow * MiCols + MiCol - 1;
    leftN := PaletteSizes[Plane][LIdx];
  end;
  aboveIdx := 0;
  leftIdx := 0;
  N := 0;
  while (aboveIdx < aboveN) and (leftIdx < leftN) do
  begin
    aboveC := PaletteColors[Plane][AIdx * 8 + aboveIdx];
    leftC := PaletteColors[Plane][LIdx * 8 + leftIdx];
    if leftC < aboveC then
    begin
      if (N = 0) or (leftC <> Cache[N - 1]) then
      begin
        Cache[N] := leftC;
        Inc(N);
      end;
      Inc(leftIdx);
    end
    else
    begin
      if (N = 0) or (aboveC <> Cache[N - 1]) then
      begin
        Cache[N] := aboveC;
        Inc(N);
      end;
      Inc(aboveIdx);
      if leftC = aboveC then
        Inc(leftIdx);
    end;
  end;
  while aboveIdx < aboveN do
  begin
    Val := PaletteColors[Plane][AIdx * 8 + aboveIdx];
    Inc(aboveIdx);
    if (N = 0) or (Val <> Cache[N - 1]) then
    begin
      Cache[N] := Val;
      Inc(N);
    end;
  end;
  while leftIdx < leftN do
  begin
    Val := PaletteColors[Plane][LIdx * 8 + leftIdx];
    Inc(leftIdx);
    if (N = 0) or (Val <> Cache[N - 1]) then
    begin
      Cache[N] := Val;
      Inc(N);
    end;
  end;
  Result := N;
end;

procedure TAv1Decoder.PaletteModeInfo;
var
  bsizeCtx, Ctx, cacheN, Idx, I, paletteBits, minBits, Delta, Rng, MaxVal, Val, PMax: Integer;
  Cache: array[0..15] of Integer;
begin
  bsizeCtx := Mi_Width_Log2[MiSize] + Mi_Height_Log2[MiSize] - 2;
  PMax := (1 shl BitDepth) - 1;
  paletteBits := 0;
  if YMode = DC_PRED then
  begin
    Ctx := 0;
    if AvailU and (PaletteSizes[0][(MiRow - 1) * MiCols + MiCol] > 0) then
      Inc(Ctx);
    if AvailL and (PaletteSizes[0][MiRow * MiCols + MiCol - 1] > 0) then
      Inc(Ctx);
    if ReadSymbol(@Cdf.Palette_Y_Mode[bsizeCtx][Ctx], 2) <> 0 then
    begin
      PaletteSizeY := ReadSymbol(@Cdf.Palette_Y_Size[bsizeCtx], PALETTE_SIZES) + 2;
      cacheN := GetPaletteCache(0, Cache);
      Idx := 0;
      I := 0;
      while (I < cacheN) and (Idx < PaletteSizeY) do
      begin
        if ReadLiteral(1) <> 0 then
        begin
          palette_colors_y[Idx] := Cache[I];
          Inc(Idx);
        end;
        Inc(I);
      end;
      if Idx < PaletteSizeY then
      begin
        palette_colors_y[Idx] := ReadLiteral(BitDepth);
        Inc(Idx);
      end;
      if Idx < PaletteSizeY then
      begin
        minBits := BitDepth - 3;
        paletteBits := minBits + ReadLiteral(2);
      end;
      while Idx < PaletteSizeY do
      begin
        Delta := ReadLiteral(paletteBits);
        Inc(Delta);
        palette_colors_y[Idx] := Clip3(0, PMax, palette_colors_y[Idx - 1] + Delta);
        Rng := (1 shl BitDepth) - palette_colors_y[Idx] - 1;
        paletteBits := IMin(paletteBits, CeilLog2(Rng));
        Inc(Idx);
      end;
      SortInts(palette_colors_y, PaletteSizeY);
    end;
  end;
  if HasChroma and (UVMode = DC_PRED) then
  begin
    if PaletteSizeY > 0 then Ctx := 1 else Ctx := 0;
    if ReadSymbol(@Cdf.Palette_Uv_Mode[Ctx], 2) <> 0 then
    begin
      PaletteSizeUV := ReadSymbol(@Cdf.Palette_Uv_Size[bsizeCtx], PALETTE_SIZES) + 2;
      cacheN := GetPaletteCache(1, Cache);
      Idx := 0;
      I := 0;
      while (I < cacheN) and (Idx < PaletteSizeUV) do
      begin
        if ReadLiteral(1) <> 0 then
        begin
          palette_colors_u[Idx] := Cache[I];
          Inc(Idx);
        end;
        Inc(I);
      end;
      if Idx < PaletteSizeUV then
      begin
        palette_colors_u[Idx] := ReadLiteral(BitDepth);
        Inc(Idx);
      end;
      if Idx < PaletteSizeUV then
      begin
        minBits := BitDepth - 3;
        paletteBits := minBits + ReadLiteral(2);
      end;
      while Idx < PaletteSizeUV do
      begin
        Delta := ReadLiteral(paletteBits);
        palette_colors_u[Idx] := Clip3(0, PMax, palette_colors_u[Idx - 1] + Delta);
        Rng := (1 shl BitDepth) - palette_colors_u[Idx];
        paletteBits := IMin(paletteBits, CeilLog2(Rng));
        Inc(Idx);
      end;
      SortInts(palette_colors_u, PaletteSizeUV);
      if ReadLiteral(1) <> 0 then (* delta_encode_palette_colors_v *)
      begin
        minBits := BitDepth - 4;
        MaxVal := 1 shl BitDepth;
        paletteBits := minBits + ReadLiteral(2);
        palette_colors_v[0] := ReadLiteral(BitDepth);
        for Idx := 1 to PaletteSizeUV - 1 do
        begin
          Delta := ReadLiteral(paletteBits);
          if Delta <> 0 then
            if ReadLiteral(1) <> 0 then
              Delta := -Delta;
          Val := palette_colors_v[Idx - 1] + Delta;
          if Val < 0 then Inc(Val, MaxVal);
          if Val >= MaxVal then Dec(Val, MaxVal);
          palette_colors_v[Idx] := Clip3(0, PMax, Val);
        end;
      end
      else
        for Idx := 0 to PaletteSizeUV - 1 do
          palette_colors_v[Idx] := ReadLiteral(BitDepth);
    end;
  end;
end;

procedure TAv1Decoder.GetPaletteColorContext(const ColorMap: array of Byte; Stride, R, C, N: Integer);
var
  scores: array[0..7] of Integer;
  I, J, K, maxScore, maxIdx, maxColorOrder, Neighbor: Integer;
begin
  for I := 0 to PALETTE_COLORS - 1 do
  begin
    scores[I] := 0;
    ColorOrder[I] := I;
  end;
  if C > 0 then
  begin
    Neighbor := ColorMap[R * Stride + C - 1];
    Inc(scores[Neighbor], 2);
  end;
  if (R > 0) and (C > 0) then
  begin
    Neighbor := ColorMap[(R - 1) * Stride + C - 1];
    Inc(scores[Neighbor], 1);
  end;
  if R > 0 then
  begin
    Neighbor := ColorMap[(R - 1) * Stride + C];
    Inc(scores[Neighbor], 2);
  end;
  for I := 0 to PALETTE_NUM_NEIGHBORS - 1 do
  begin
    maxScore := scores[I];
    maxIdx := I;
    for J := I + 1 to N - 1 do
      if scores[J] > maxScore then
      begin
        maxScore := scores[J];
        maxIdx := J;
      end;
    if maxIdx <> I then
    begin
      maxScore := scores[maxIdx];
      maxColorOrder := ColorOrder[maxIdx];
      for K := maxIdx downto I + 1 do
      begin
        scores[K] := scores[K - 1];
        ColorOrder[K] := ColorOrder[K - 1];
      end;
      scores[I] := maxScore;
      ColorOrder[I] := maxColorOrder;
    end;
  end;
  ColorContextHash := 0;
  for I := 0 to PALETTE_NUM_NEIGHBORS - 1 do
    Inc(ColorContextHash, scores[I] * Palette_Color_Hash_Multipliers[I]);
end;

function PaletteColorCdf(var C: TAv1Cdfs; Uv: Boolean; N, Ctx: Integer): Pointer;
begin
  if not Uv then
    case N of
      2: Result := @C.Palette_Size_2_Y_Color[Ctx];
      3: Result := @C.Palette_Size_3_Y_Color[Ctx];
      4: Result := @C.Palette_Size_4_Y_Color[Ctx];
      5: Result := @C.Palette_Size_5_Y_Color[Ctx];
      6: Result := @C.Palette_Size_6_Y_Color[Ctx];
      7: Result := @C.Palette_Size_7_Y_Color[Ctx];
    else
      Result := @C.Palette_Size_8_Y_Color[Ctx];
    end
  else
    case N of
      2: Result := @C.Palette_Size_2_Uv_Color[Ctx];
      3: Result := @C.Palette_Size_3_Uv_Color[Ctx];
      4: Result := @C.Palette_Size_4_Uv_Color[Ctx];
      5: Result := @C.Palette_Size_5_Uv_Color[Ctx];
      6: Result := @C.Palette_Size_6_Uv_Color[Ctx];
      7: Result := @C.Palette_Size_7_Uv_Color[Ctx];
    else
      Result := @C.Palette_Size_8_Uv_Color[Ctx];
    end;
end;

procedure TAv1Decoder.PaletteTokens;
const
  MS = 64;  (* color map stride *)
var
  blockHeight, blockWidth, onscreenHeight, onscreenWidth, I, J, Ctx, Sym: Integer;
begin
  blockHeight := Block_Height[MiSize];
  blockWidth := Block_Width[MiSize];
  onscreenHeight := IMin(blockHeight, (MiRows - MiRow) * MI_SIZE);
  onscreenWidth := IMin(blockWidth, (MiCols - MiCol) * MI_SIZE);
  if PaletteSizeY <> 0 then
  begin
    ColorMapY[0] := ReadNS(PaletteSizeY);
    for I := 1 to onscreenHeight + onscreenWidth - 2 do
    begin
      J := IMin(I, onscreenWidth - 1);
      while J >= IMax(0, I - onscreenHeight + 1) do
      begin
        GetPaletteColorContext(ColorMapY, MS, I - J, J, PaletteSizeY);
        Ctx := Palette_Color_Context[ColorContextHash];
        if Ctx < 0 then
          Fail('bad palette context');
        Sym := ReadSymbol(PaletteColorCdf(Cdf, False, PaletteSizeY, Ctx), PaletteSizeY);
        ColorMapY[(I - J) * MS + J] := ColorOrder[Sym];
        Dec(J);
      end;
    end;
    for I := 0 to onscreenHeight - 1 do
      for J := onscreenWidth to blockWidth - 1 do
        ColorMapY[I * MS + J] := ColorMapY[I * MS + onscreenWidth - 1];
    for I := onscreenHeight to blockHeight - 1 do
      for J := 0 to blockWidth - 1 do
        ColorMapY[I * MS + J] := ColorMapY[(onscreenHeight - 1) * MS + J];
  end;
  if PaletteSizeUV <> 0 then
  begin
    ColorMapUV[0] := ReadNS(PaletteSizeUV);
    blockHeight := blockHeight shr SubY;
    blockWidth := blockWidth shr SubX;
    onscreenHeight := onscreenHeight shr SubY;
    onscreenWidth := onscreenWidth shr SubX;
    if blockWidth < 4 then
    begin
      Inc(blockWidth, 2);
      Inc(onscreenWidth, 2);
    end;
    if blockHeight < 4 then
    begin
      Inc(blockHeight, 2);
      Inc(onscreenHeight, 2);
    end;
    for I := 1 to onscreenHeight + onscreenWidth - 2 do
    begin
      J := IMin(I, onscreenWidth - 1);
      while J >= IMax(0, I - onscreenHeight + 1) do
      begin
        GetPaletteColorContext(ColorMapUV, MS, I - J, J, PaletteSizeUV);
        Ctx := Palette_Color_Context[ColorContextHash];
        if Ctx < 0 then
          Fail('bad palette context');
        Sym := ReadSymbol(PaletteColorCdf(Cdf, True, PaletteSizeUV, Ctx), PaletteSizeUV);
        ColorMapUV[(I - J) * MS + J] := ColorOrder[Sym];
        Dec(J);
      end;
    end;
    for I := 0 to onscreenHeight - 1 do
      for J := onscreenWidth to blockWidth - 1 do
        ColorMapUV[I * MS + J] := ColorMapUV[I * MS + onscreenWidth - 1];
    for I := onscreenHeight to blockHeight - 1 do
      for J := 0 to blockWidth - 1 do
        ColorMapUV[I * MS + J] := ColorMapUV[(onscreenHeight - 1) * MS + J];
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Transform size                                                          *)
(* ---------------------------------------------------------------------- *)

procedure TAv1Decoder.ReadBlockTxSize;
var
  bw4, bh4, maxTxSz, txW4, txH4, Row, Col, XEnd, YEnd, X, Y: Integer;
begin
  bw4 := Num_4x4_Blocks_Wide[MiSize];
  bh4 := Num_4x4_Blocks_High[MiSize];
  if (Fh.TxMode = TX_MODE_SELECT) and (MiSize > BLOCK_4X4) and (is_inter <> 0) and
    (skip = 0) and (Lossless = 0) then
  begin
    Inc(Stats.VarTxBlocks);
    maxTxSz := Max_Tx_Size_Rect[MiSize];
    txW4 := Tx_Width[maxTxSz] div MI_SIZE;
    txH4 := Tx_Height[maxTxSz] div MI_SIZE;
    Row := MiRow;
    while Row < MiRow + bh4 do
    begin
      Col := MiCol;
      while Col < MiCol + bw4 do
      begin
        ReadVarTxSize(Row, Col, maxTxSz, 0);
        Inc(Col, txW4);
      end;
      Inc(Row, txH4);
    end;
  end
  else
  begin
    ReadTxSize((skip = 0) or (is_inter = 0));
    XEnd := IMin(bw4, MiCols - MiCol);
    YEnd := IMin(bh4, MiRows - MiRow);
    for Y := 0 to YEnd - 1 do
      for X := 0 to XEnd - 1 do
        InterTxSizes[(MiRow + Y) * MiCols + MiCol + X] := TxSize;
  end;
end;

function TAv1Decoder.GetAboveTxWidth(Row, Col: Integer): Integer;
var
  Idx: Integer;
begin
  Idx := (Row - 1) * MiCols + Col;
  if Row = MiRow then
  begin
    if not AvailU then
    begin
      Result := 64;
      Exit;
    end
    else if (Post.Skips[Idx] <> 0) and (IsInters[Idx] <> 0) then
    begin
      Result := Block_Width[Post.MiSizes[Idx]];
      Exit;
    end;
  end;
  Result := Tx_Width[InterTxSizes[Idx]];
end;

function TAv1Decoder.GetLeftTxHeight(Row, Col: Integer): Integer;
var
  Idx: Integer;
begin
  Idx := Row * MiCols + Col - 1;
  if Col = MiCol then
  begin
    if not AvailL then
    begin
      Result := 64;
      Exit;
    end
    else if (Post.Skips[Idx] <> 0) and (IsInters[Idx] <> 0) then
    begin
      Result := Block_Height[Post.MiSizes[Idx]];
      Exit;
    end;
  end;
  Result := Tx_Height[InterTxSizes[Idx]];
end;

procedure TAv1Decoder.ReadTxSize(AllowSelect: Boolean);
var
  maxRectTxSize, maxTxDepth, maxTxWidth, maxTxHeight, aboveW, leftH, Ctx, tx_depth, I, Idx: Integer;
begin
  if Lossless <> 0 then
  begin
    TxSize := TX_4X4;
    Exit;
  end;
  maxRectTxSize := Max_Tx_Size_Rect[MiSize];
  maxTxDepth := Max_Tx_Depth_Table[MiSize];
  TxSize := maxRectTxSize;
  if (MiSize > BLOCK_4X4) and AllowSelect and (Fh.TxMode = TX_MODE_SELECT) then
  begin
    maxTxWidth := Tx_Width[maxRectTxSize];
    maxTxHeight := Tx_Height[maxRectTxSize];
    if AvailU then
    begin
      Idx := (MiRow - 1) * MiCols + MiCol;
      if IsInters[Idx] <> 0 then
        aboveW := Block_Width[Post.MiSizes[Idx]]
      else
        aboveW := GetAboveTxWidth(MiRow, MiCol);
    end
    else
      aboveW := 0;
    if AvailL then
    begin
      Idx := MiRow * MiCols + MiCol - 1;
      if IsInters[Idx] <> 0 then
        leftH := Block_Height[Post.MiSizes[Idx]]
      else
        leftH := GetLeftTxHeight(MiRow, MiCol);
    end
    else
      leftH := 0;
    Ctx := Ord(aboveW >= maxTxWidth) + Ord(leftH >= maxTxHeight);
    case maxTxDepth of
      4: tx_depth := ReadSymbol(@Cdf.Tx_64x64[Ctx], MAX_TX_DEPTH + 1);
      3: tx_depth := ReadSymbol(@Cdf.Tx_32x32[Ctx], MAX_TX_DEPTH + 1);
      2: tx_depth := ReadSymbol(@Cdf.Tx_16x16[Ctx], MAX_TX_DEPTH + 1);
    else
      tx_depth := ReadSymbol(@Cdf.Tx_8x8[Ctx], MAX_TX_DEPTH);
    end;
    for I := 0 to tx_depth - 1 do
      TxSize := Split_Tx_Size[TxSize];
  end;
end;

function FindTxSize(W, H: Integer): Integer;
var
  T: Integer;
begin
  T := 0;
  while T < TX_SIZES_ALL do
  begin
    if (Tx_Width[T] = W) and (Tx_Height[T] = H) then
      Break;
    Inc(T);
  end;
  if T >= TX_SIZES_ALL then
    Fail('no transform size');
  Result := T;
end;

procedure TAv1Decoder.ReadVarTxSize(Row, Col, TxSz, Depth: Integer);
var
  txfm_split, Above, Left, Size, maxTxSz, Ctx, W4, H4, subTxSz, stepW, stepH, I, J: Integer;
begin
  if (Row >= MiRows) or (Col >= MiCols) then
    Exit;
  if (TxSz = TX_4X4) or (Depth = MAX_VARTX_DEPTH) then
    txfm_split := 0
  else
  begin
    Above := Ord(GetAboveTxWidth(Row, Col) < Tx_Width[TxSz]);
    Left := Ord(GetLeftTxHeight(Row, Col) < Tx_Height[TxSz]);
    Size := IMin(64, IMax(Block_Width[MiSize], Block_Height[MiSize]));
    maxTxSz := FindTxSize(Size, Size);
    Ctx := Ord(Tx_Size_Sqr_Up[TxSz] <> maxTxSz) * 3 + (TX_SIZES - 1 - maxTxSz) * 6 + Above + Left;
    txfm_split := ReadSymbol(@Cdf.Txfm_Split[Ctx], 2);
  end;
  W4 := Tx_Width[TxSz] div MI_SIZE;
  H4 := Tx_Height[TxSz] div MI_SIZE;
  if txfm_split <> 0 then
  begin
    subTxSz := Split_Tx_Size[TxSz];
    stepW := Tx_Width[subTxSz] div MI_SIZE;
    stepH := Tx_Height[subTxSz] div MI_SIZE;
    I := 0;
    while I < H4 do
    begin
      J := 0;
      while J < W4 do
      begin
        ReadVarTxSize(Row + I, Col + J, subTxSz, Depth + 1);
        Inc(J, stepW);
      end;
      Inc(I, stepH);
    end;
  end
  else
  begin
    for I := 0 to IMin(H4, MiRows - Row) - 1 do
      for J := 0 to IMin(W4, MiCols - Col) - 1 do
        InterTxSizes[(Row + I) * MiCols + Col + J] := TxSz;
    TxSize := TxSz;
  end;
end;

procedure TAv1Decoder.ResetBlockContext(Bw4, Bh4: Integer);
var
  Plane, sx, sy, I, NP: Integer;
begin
  if HasChroma then NP := 3 else NP := 1;
  for Plane := 0 to NP - 1 do
  begin
    if Plane > 0 then
    begin
      sx := SubX;
      sy := SubY;
    end
    else
    begin
      sx := 0;
      sy := 0;
    end;
    for I := MiCol shr sx to ((MiCol + Bw4) shr sx) - 1 do
    begin
      AboveLevelContext[Plane][I] := 0;
      AboveDcContext[Plane][I] := 0;
    end;
    for I := MiRow shr sy to ((MiRow + Bh4) shr sy) - 1 do
    begin
      LeftLevelContext[Plane][I] := 0;
      LeftDcContext[Plane][I] := 0;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Loop restoration syntax                                                 *)
(* ---------------------------------------------------------------------- *)

procedure TAv1Decoder.ReadLr(R, C, BSize: Integer);
var
  W, H, Plane, sx, sy, unitSize, unitRows, unitCols, unitRowStart, unitRowEnd,
  numerator, denominator, unitColStart, unitColEnd, unitRow, unitCol: Integer;
begin
  if Fh.allow_intrabc <> 0 then
    Exit;
  W := Num_4x4_Blocks_Wide[BSize];
  H := Num_4x4_Blocks_High[BSize];
  for Plane := 0 to NumPlanes - 1 do
    if Fh.FrameRestorationType[Plane] <> RESTORE_NONE then
    begin
      if Plane = 0 then
      begin
        sx := 0;
        sy := 0;
      end
      else
      begin
        sx := SubX;
        sy := SubY;
      end;
      unitSize := Fh.LoopRestorationSize[Plane];
      unitRows := Av1CountUnitsInFrame(unitSize, (Fh.FrameHeight + ((1 shl sy) shr 1)) shr sy);
      unitCols := Av1CountUnitsInFrame(unitSize, (Fh.UpscaledWidth + ((1 shl sx) shr 1)) shr sx);
      if (unitRows <> Post.LrUnitRows[Plane]) or (unitCols <> Post.LrUnitCols[Plane]) then
        Fail('internal: loop restoration unit count mismatch');
      unitRowStart := (R * (MI_SIZE shr sy) + unitSize - 1) div unitSize;
      unitRowEnd := IMin(unitRows, ((R + H) * (MI_SIZE shr sy) + unitSize - 1) div unitSize);
      if Fh.use_superres <> 0 then
      begin
        numerator := (MI_SIZE shr sx) * Fh.SuperresDenom;
        denominator := unitSize * SUPERRES_NUM;
      end
      else
      begin
        numerator := MI_SIZE shr sx;
        denominator := unitSize;
      end;
      unitColStart := (C * numerator + denominator - 1) div denominator;
      unitColEnd := IMin(unitCols, ((C + W) * numerator + denominator - 1) div denominator);
      for unitRow := unitRowStart to unitRowEnd - 1 do
        for unitCol := unitColStart to unitColEnd - 1 do
          ReadLrUnit(Plane, unitRow, unitCol);
    end;
end;

function InverseRecenter(R, V: Integer): Integer;
begin
  if V > 2 * R then
    Result := V
  else if (V and 1) <> 0 then
    Result := R - ((V + 1) shr 1)
  else
    Result := R + (V shr 1);
end;

function TAv1Decoder.DecodeSubexpBool(NumSyms, K: Integer): Integer;
var
  I, Mk, B2, A: Integer;
begin
  I := 0;
  Mk := 0;
  while True do
  begin
    if I <> 0 then B2 := K + I - 1 else B2 := K;
    A := 1 shl B2;
    if NumSyms <= Mk + 3 * A then
    begin
      Result := ReadNS(NumSyms - Mk) + Mk;
      Exit;
    end
    else
    begin
      if ReadLiteral(1) <> 0 then
      begin
        Inc(I);
        Inc(Mk, A);
      end
      else
      begin
        Result := ReadLiteral(B2) + Mk;
        Exit;
      end;
    end;
  end;
end;

function TAv1Decoder.DecodeSignedSubexpWithRefBool(Low, High, K, R: Integer): Integer;
var
  Mx, V, X: Integer;
begin
  Mx := High - Low;
  R := R - Low;
  V := DecodeSubexpBool(Mx, K);
  if (R shl 1) <= Mx then
    X := InverseRecenter(R, V)
  else
    X := Mx - 1 - InverseRecenter(Mx - 1 - R, V);
  Result := X + Low;
end;

procedure TAv1Decoder.ReadLrUnit(Plane, UnitRow, UnitCol: Integer);
var
  restoration_type, Unit_, Pass, firstCoeff, J, V, lr_sgr_set, I, radius, Mn, Mx: Integer;
begin
  if Fh.FrameRestorationType[Plane] = RESTORE_WIENER then
  begin
    if ReadSymbol(@Cdf.Use_Wiener, 2) <> 0 then
      restoration_type := RESTORE_WIENER
    else
      restoration_type := RESTORE_NONE;
  end
  else if Fh.FrameRestorationType[Plane] = RESTORE_SGRPROJ then
  begin
    if ReadSymbol(@Cdf.Use_Sgrproj, 2) <> 0 then
      restoration_type := RESTORE_SGRPROJ
    else
      restoration_type := RESTORE_NONE;
  end
  else
    restoration_type := ReadSymbol(@Cdf.Restoration_Type, RESTORE_SWITCHABLE);
  Unit_ := UnitRow * Post.LrUnitCols[Plane] + UnitCol;
  Post.LrType[Plane][Unit_] := restoration_type;
  if restoration_type <> RESTORE_NONE then Inc(Stats.LrUnits);
  if restoration_type = RESTORE_WIENER then
  begin
    for Pass := 0 to 1 do
    begin
      if Plane <> 0 then
      begin
        firstCoeff := 1;
        Post.LrWiener[Plane][(Unit_ * 2 + Pass) * 3 + 0] := 0;
      end
      else
        firstCoeff := 0;
      for J := firstCoeff to 2 do
      begin
        V := DecodeSignedSubexpWithRefBool(Wiener_Taps_Min[J], Wiener_Taps_Max[J] + 1,
          Wiener_Taps_K[J], RefLrWiener[Plane][Pass][J]);
        Post.LrWiener[Plane][(Unit_ * 2 + Pass) * 3 + J] := V;
        RefLrWiener[Plane][Pass][J] := V;
      end;
    end;
  end
  else if restoration_type = RESTORE_SGRPROJ then
  begin
    lr_sgr_set := ReadLiteral(SGRPROJ_PARAMS_BITS);
    Post.LrSgrSet[Plane][Unit_] := lr_sgr_set;
    for I := 0 to 1 do
    begin
      radius := Sgr_Params[lr_sgr_set][I * 2];
      Mn := Sgrproj_Xqd_Min[I];
      Mx := Sgrproj_Xqd_Max[I];
      if radius <> 0 then
        V := DecodeSignedSubexpWithRefBool(Mn, Mx + 1, SGRPROJ_PRJ_SUBEXP_K, RefSgrXqd[Plane][I])
      else
      begin
        V := 0;
        if I = 1 then
          V := Clip3(Mn, Mx, (1 shl SGRPROJ_PRJ_BITS) - RefSgrXqd[Plane][0]);
      end;
      Post.LrSgrXqd[Plane][Unit_ * 2 + I] := V;
      RefSgrXqd[Plane][I] := V;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Intra block copy: MV stack (7.10.2, intra frame subset) and MV reading  *)
(* ---------------------------------------------------------------------- *)

procedure LowerMvPrecision(var V: Integer);
var
  A, AInt: Integer;
begin
  (* force_integer_mv = 1 in intra frames *)
  A := Abs(V);
  AInt := (A + 3) shr 3;
  if V > 0 then
    V := AInt shl 3
  else
    V := -(AInt shl 3);
end;

procedure TAv1Decoder.AddRefMvCandidate(MvRow, MvCol, Weight: Integer);
var
  Idx, CandR, CandC, I: Integer;
begin
  Idx := MvRow * MiCols + MvCol;
  if IsInters[Idx] = 0 then
    Exit;
  (* RefFrames[ mvRow ][ mvCol ][ 0 ] = INTRA_FRAME = RefFrame[ 0 ]; list 1 is NONE *)
  CandR := MvRows[Idx];
  CandC := MvCols[Idx];
  LowerMvPrecision(CandR);
  LowerMvPrecision(CandC);
  FoundMatch := True;
  for I := 0 to NumMvFound - 1 do
    if (RefStackMv[I][0] = CandR) and (RefStackMv[I][1] = CandC) then
    begin
      Inc(WeightStack[I], Weight);
      Exit;
    end;
  if NumMvFound < MAX_REF_MV_STACK_SIZE then
  begin
    RefStackMv[NumMvFound][0] := CandR;
    RefStackMv[NumMvFound][1] := CandC;
    WeightStack[NumMvFound] := Weight;
    Inc(NumMvFound);
  end;
end;

procedure TAv1Decoder.ScanRow(DeltaRow: Integer);
var
  bw4, end4, DeltaCol, I, MvRow, MvCol, Len: Integer;
  useStep16: Boolean;
begin
  bw4 := Num_4x4_Blocks_Wide[MiSize];
  end4 := IMin(IMin(bw4, MiCols - MiCol), 16);
  DeltaCol := 0;
  useStep16 := bw4 >= 16;
  if Abs(DeltaRow) > 1 then
  begin
    Inc(DeltaRow, MiRow and 1);
    DeltaCol := 1 - (MiCol and 1);
  end;
  I := 0;
  while I < end4 do
  begin
    MvRow := MiRow + DeltaRow;
    MvCol := MiCol + DeltaCol + I;
    if not IsInside(MvRow, MvCol) then
      Break;
    Len := IMin(bw4, Num_4x4_Blocks_Wide[Post.MiSizes[MvRow * MiCols + MvCol]]);
    if Abs(DeltaRow) > 1 then
      Len := IMax(2, Len);
    if useStep16 then
      Len := IMax(4, Len);
    AddRefMvCandidate(MvRow, MvCol, Len * 2);
    Inc(I, Len);
  end;
end;

procedure TAv1Decoder.ScanCol(DeltaCol: Integer);
var
  bh4, end4, DeltaRow, I, MvRow, MvCol, Len: Integer;
  useStep16: Boolean;
begin
  bh4 := Num_4x4_Blocks_High[MiSize];
  end4 := IMin(IMin(bh4, MiRows - MiRow), 16);
  DeltaRow := 0;
  useStep16 := bh4 >= 16;
  if Abs(DeltaCol) > 1 then
  begin
    DeltaRow := 1 - (MiRow and 1);
    Inc(DeltaCol, MiCol and 1);
  end;
  I := 0;
  while I < end4 do
  begin
    MvRow := MiRow + DeltaRow + I;
    MvCol := MiCol + DeltaCol;
    if not IsInside(MvRow, MvCol) then
      Break;
    Len := IMin(bh4, Num_4x4_Blocks_High[Post.MiSizes[MvRow * MiCols + MvCol]]);
    if Abs(DeltaCol) > 1 then
      Len := IMax(2, Len);
    if useStep16 then
      Len := IMax(4, Len);
    AddRefMvCandidate(MvRow, MvCol, Len * 2);
    Inc(I, Len);
  end;
end;

procedure TAv1Decoder.ScanPoint(DeltaRow, DeltaCol: Integer);
var
  MvRow, MvCol: Integer;
begin
  MvRow := MiRow + DeltaRow;
  MvCol := MiCol + DeltaCol;
  if IsInside(MvRow, MvCol) and (MvCol < MiCols) and (MvRow < MiRows) and
    (Written[MvRow * MiCols + MvCol] <> 0) then
    AddRefMvCandidate(MvRow, MvCol, 4);
end;

procedure TAv1Decoder.FindMvStack;
var
  bw4, bh4, numNearest, Idx, NewEnd, EndI, StartI, T, bw, bh: Integer;
  foundAboveMatch, foundLeftMatch: Boolean;
  Pass: Integer;
  mbToTopEdge, mbToBottomEdge, mbToLeftEdge, mbToRightEdge: Integer;
begin
  bw4 := Num_4x4_Blocks_Wide[MiSize];
  bh4 := Num_4x4_Blocks_High[MiSize];
  NumMvFound := 0;
  NewMvCount := 0;
  FoundMatch := False;
  ScanRow(-1);
  foundAboveMatch := FoundMatch;
  FoundMatch := False;
  ScanCol(-1);
  foundLeftMatch := FoundMatch;
  FoundMatch := False;
  if IMax(bw4, bh4) <= 16 then
    ScanPoint(-1, bw4);
  if FoundMatch then
    foundAboveMatch := True;
  numNearest := NumMvFound;
  for Idx := 0 to numNearest - 1 do
    Inc(WeightStack[Idx], REF_CAT_LEVEL);
  FoundMatch := False;
  ScanPoint(-1, -1);
  if FoundMatch then foundAboveMatch := True;
  FoundMatch := False;
  ScanRow(-3);
  if FoundMatch then foundAboveMatch := True;
  FoundMatch := False;
  ScanCol(-3);
  if FoundMatch then foundLeftMatch := True;
  FoundMatch := False;
  if bh4 > 1 then
    ScanRow(-5);
  if FoundMatch then foundAboveMatch := True;
  FoundMatch := False;
  if bw4 > 1 then
    ScanCol(-5);
  if FoundMatch then foundLeftMatch := True;
  if foundAboveMatch or foundLeftMatch then ;
  (* sorting process: [0, numNearest) and [numNearest, NumMvFound) *)
  for Pass := 0 to 1 do
  begin
    if Pass = 0 then
    begin
      StartI := 0;
      EndI := numNearest;
    end
    else
    begin
      StartI := numNearest;
      EndI := NumMvFound;
    end;
    while EndI > StartI do
    begin
      NewEnd := StartI;
      for Idx := StartI + 1 to EndI - 1 do
        if WeightStack[Idx - 1] < WeightStack[Idx] then
        begin
          T := WeightStack[Idx - 1];
          WeightStack[Idx - 1] := WeightStack[Idx];
          WeightStack[Idx] := T;
          T := RefStackMv[Idx - 1][0];
          RefStackMv[Idx - 1][0] := RefStackMv[Idx][0];
          RefStackMv[Idx][0] := T;
          T := RefStackMv[Idx - 1][1];
          RefStackMv[Idx - 1][1] := RefStackMv[Idx][1];
          RefStackMv[Idx][1] := T;
          NewEnd := Idx;
        end;
      EndI := NewEnd;
    end;
  end;
  (* extra search: no candidate can have RefFrames > INTRA_FRAME in an intra frame;
     extend with the global mv (0, 0) *)
  for Idx := NumMvFound to 1 do
  begin
    RefStackMv[Idx][0] := 0;
    RefStackMv[Idx][1] := 0;
  end;
  (* context and clamping process *)
  bw := Block_Width[MiSize];
  bh := Block_Height[MiSize];
  mbToTopEdge := -((MiRow * MI_SIZE) * 8);
  mbToBottomEdge := ((MiRows - bh4 - MiRow) * MI_SIZE) * 8;
  mbToLeftEdge := -((MiCol * MI_SIZE) * 8);
  mbToRightEdge := ((MiCols - bw4 - MiCol) * MI_SIZE) * 8;
  for Idx := 0 to NumMvFound - 1 do
  begin
    RefStackMv[Idx][0] := Clip3(mbToTopEdge - (MV_BORDER + bh * 8),
      mbToBottomEdge + (MV_BORDER + bh * 8), RefStackMv[Idx][0]);
    RefStackMv[Idx][1] := Clip3(mbToLeftEdge - (MV_BORDER + bw * 8),
      mbToRightEdge + (MV_BORDER + bw * 8), RefStackMv[Idx][1]);
  end;
end;

function TAv1Decoder.ReadMvComponent(Comp: Integer): Integer;
const
  MvCtx = MV_INTRABC_CONTEXT;
var
  mv_sign, mv_class, mv_class0_bit, mv_class0_fr, mv_class0_hp, Mag, D, I, mv_fr, mv_hp: Integer;
begin
  mv_sign := ReadSymbol(@Cdf.Mv_Sign[MvCtx][Comp], 2);
  mv_class := ReadSymbol(@Cdf.Mv_Class[MvCtx][Comp], MV_CLASSES);
  if mv_class = MV_CLASS_0 then
  begin
    mv_class0_bit := ReadSymbol(@Cdf.Mv_Class0_Bit[MvCtx][Comp], 2);
    if Fh.force_integer_mv <> 0 then
      mv_class0_fr := 3
    else
      mv_class0_fr := ReadSymbol(@Cdf.Mv_Class0_Fr[MvCtx][Comp][mv_class0_bit], 4);
    if Fh.allow_high_precision_mv <> 0 then
      mv_class0_hp := ReadSymbol(@Cdf.Mv_Class0_Hp[MvCtx][Comp], 2)
    else
      mv_class0_hp := 1;
    Mag := ((mv_class0_bit shl 3) or (mv_class0_fr shl 1) or mv_class0_hp) + 1;
  end
  else
  begin
    D := 0;
    for I := 0 to mv_class - 1 do
      D := D or (ReadSymbol(@Cdf.Mv_Bit[MvCtx][Comp][I], 2) shl I);
    Mag := CLASS0_SIZE shl (mv_class + 2);
    if Fh.force_integer_mv <> 0 then
      mv_fr := 3
    else
      mv_fr := ReadSymbol(@Cdf.Mv_Fr[MvCtx][Comp], 4);
    if Fh.allow_high_precision_mv <> 0 then
      mv_hp := ReadSymbol(@Cdf.Mv_Hp[MvCtx][Comp], 2)
    else
      mv_hp := 1;
    Inc(Mag, ((D shl 3) or (mv_fr shl 1) or mv_hp) + 1);
  end;
  if mv_sign <> 0 then
    Result := -Mag
  else
    Result := Mag;
end;

procedure TAv1Decoder.AssignMv;
var
  PredMv: array[0..1] of Integer;
  sbSize4, mv_joint: Integer;
  DiffMv: array[0..1] of Integer;
begin
  PredMv[0] := RefStackMv[0][0];
  PredMv[1] := RefStackMv[0][1];
  if (PredMv[0] = 0) and (PredMv[1] = 0) then
  begin
    PredMv[0] := RefStackMv[1][0];
    PredMv[1] := RefStackMv[1][1];
  end;
  if (PredMv[0] = 0) and (PredMv[1] = 0) then
  begin
    if Seq.use_128x128_superblock <> 0 then
      sbSize4 := Num_4x4_Blocks_High[BLOCK_128X128]
    else
      sbSize4 := Num_4x4_Blocks_High[BLOCK_64X64];
    if MiRow - sbSize4 < MiRowStart then
    begin
      PredMv[0] := 0;
      PredMv[1] := -(sbSize4 * MI_SIZE + INTRABC_DELAY_PIXELS) * 8;
    end
    else
    begin
      PredMv[0] := -(sbSize4 * MI_SIZE * 8);
      PredMv[1] := 0;
    end;
  end;
  (* read_mv( 0 ) with MvCtx = MV_INTRABC_CONTEXT *)
  DiffMv[0] := 0;
  DiffMv[1] := 0;
  mv_joint := ReadSymbol(@Cdf.Mv_Joint[MV_INTRABC_CONTEXT], MV_JOINTS);
  if (mv_joint = MV_JOINT_HZVNZ) or (mv_joint = MV_JOINT_HNZVNZ) then
    DiffMv[0] := ReadMvComponent(0);
  if (mv_joint = MV_JOINT_HNZVZ) or (mv_joint = MV_JOINT_HNZVNZ) then
    DiffMv[1] := ReadMvComponent(1);
  MvBlk[0] := PredMv[0] + DiffMv[0];
  MvBlk[1] := PredMv[1] + DiffMv[1];
end;

(* ---------------------------------------------------------------------- *)
(* Prediction and residual                                                 *)
(* ---------------------------------------------------------------------- *)

function TAv1Decoder.GetPlaneResidualSize(SubSize, Plane: Integer): Integer;
begin
  if Plane > 0 then
    Result := Subsampled_Size[SubSize][SubX][SubY]
  else
    Result := Subsampled_Size[SubSize][0][0];
end;

function TAv1Decoder.GetTxSize(Plane, TxSz: Integer): Integer;
var
  uvTx: Integer;
begin
  if Plane = 0 then
  begin
    Result := TxSz;
    Exit;
  end;
  uvTx := Max_Tx_Size_Rect[GetPlaneResidualSize(MiSize, Plane)];
  if (Tx_Width[uvTx] = 64) or (Tx_Height[uvTx] = 64) then
  begin
    if Tx_Width[uvTx] = 16 then
      Result := TX_16X32
    else if Tx_Height[uvTx] = 16 then
      Result := TX_32X16
    else
      Result := TX_32X32;
    Exit;
  end;
  Result := uvTx;
end;

function TAv1Decoder.GetFilterType(Plane: Integer): Integer;

  function IsSmooth(Row, Col, Pl: Integer): Boolean;
  var
    Mode: Integer;
  begin
    if Pl = 0 then
      Mode := Post.YModes[Row * MiCols + Col]
    else
      Mode := UVModes[Row * MiCols + Col];
    IsSmooth := (Mode = SMOOTH_PRED) or (Mode = SMOOTH_V_PRED) or (Mode = SMOOTH_H_PRED);
  end;

var
  aboveSmooth, leftSmooth, Av: Boolean;
  R, C: Integer;
begin
  aboveSmooth := False;
  leftSmooth := False;
  if Plane = 0 then Av := AvailU else Av := AvailUChroma;
  if Av then
  begin
    R := MiRow - 1;
    C := MiCol;
    if Plane > 0 then
    begin
      if (SubX <> 0) and ((MiCol and 1) = 0) then
        Inc(C);
      if (SubY <> 0) and ((MiRow and 1) <> 0) then
        Dec(R);
    end;
    aboveSmooth := IsSmooth(R, C, Plane);
  end;
  if Plane = 0 then Av := AvailL else Av := AvailLChroma;
  if Av then
  begin
    R := MiRow;
    C := MiCol - 1;
    if Plane > 0 then
    begin
      if (SubX <> 0) and ((MiCol and 1) <> 0) then
        Dec(C);
      if (SubY <> 0) and ((MiRow and 1) = 0) then
        Inc(R);
    end;
    leftSmooth := IsSmooth(R, C, Plane);
  end;
  Result := Ord(aboveSmooth or leftSmooth);
end;

procedure TAv1Decoder.ComputePrediction;
var
  Plane, NP, planeSz, sx, sy: Integer;
  P: TAv1IntraBCParams;
begin
  if (is_inter = 0) or FOpts.ParseOnly then
    Exit;
  if HasChroma then NP := 3 else NP := 1;
  for Plane := 0 to NP - 1 do
  begin
    planeSz := GetPlaneResidualSize(MiSize, Plane);
    if Plane > 0 then
    begin
      sx := SubX;
      sy := SubY;
    end
    else
    begin
      sx := 0;
      sy := 0;
    end;
    (* every candidate uses RefFrames[ ][ ][ 0 ] = INTRA_FRAME, so someUseIntra = 1:
       one prediction of the whole plane block with this block's mv *)
    P.Plane := Plane;
    P.X := (MiCol shr sx) * MI_SIZE;
    P.Y := (MiRow shr sy) * MI_SIZE;
    P.W := Num_4x4_Blocks_Wide[planeSz] * 4;
    P.H := Num_4x4_Blocks_High[planeSz] * 4;
    P.MvRow := MvBlk[0];
    P.MvCol := MvBlk[1];
    P.SubX := sx;
    P.SubY := sy;
    P.MiColsPx := MiCols * MI_SIZE;
    P.MiRowsPx := MiRows * MI_SIZE;
    P.BitDepth := BitDepth;
    Av1PredictIntraBC(Recon, Cur.Planes[Plane], P);
  end;
end;

procedure TAv1Decoder.Residual;
var
  widthChunks, heightChunks, miSizeChunk, chunkY, chunkX, miRowChunk, miColChunk: Integer;
  Plane, NP, txSz, stepX, stepY, planeSz, num4x4W, num4x4H, sx, sy, baseX, baseY,
  baseXBlock, baseYBlock, X, Y: Integer;
begin
  widthChunks := IMax(1, Block_Width[MiSize] shr 6);
  heightChunks := IMax(1, Block_Height[MiSize] shr 6);
  if (widthChunks > 1) or (heightChunks > 1) then
    miSizeChunk := BLOCK_64X64
  else
    miSizeChunk := MiSize;
  if HasChroma then NP := 3 else NP := 1;
  for chunkY := 0 to heightChunks - 1 do
    for chunkX := 0 to widthChunks - 1 do
    begin
      miRowChunk := MiRow + (chunkY shl 4);
      miColChunk := MiCol + (chunkX shl 4);
      for Plane := 0 to NP - 1 do
      begin
        if Lossless <> 0 then
          txSz := TX_4X4
        else
          txSz := GetTxSize(Plane, TxSize);
        stepX := Tx_Width[txSz] shr 2;
        stepY := Tx_Height[txSz] shr 2;
        planeSz := GetPlaneResidualSize(miSizeChunk, Plane);
        num4x4W := Num_4x4_Blocks_Wide[planeSz];
        num4x4H := Num_4x4_Blocks_High[planeSz];
        if Plane > 0 then
        begin
          sx := SubX;
          sy := SubY;
        end
        else
        begin
          sx := 0;
          sy := 0;
        end;
        baseX := (miColChunk shr sx) * MI_SIZE;
        baseY := (miRowChunk shr sy) * MI_SIZE;
        if (is_inter <> 0) and (Lossless = 0) and (Plane = 0) then
          TransformTree(baseX, baseY, num4x4W * 4, num4x4H * 4)
        else
        begin
          baseXBlock := (MiCol shr sx) * MI_SIZE;
          baseYBlock := (MiRow shr sy) * MI_SIZE;
          Y := 0;
          while Y < num4x4H do
          begin
            X := 0;
            while X < num4x4W do
            begin
              TransformBlock(Plane, baseXBlock, baseYBlock, txSz,
                X + ((chunkX shl 4) shr sx), Y + ((chunkY shl 4) shr sy));
              Inc(X, stepX);
            end;
            Inc(Y, stepY);
          end;
        end;
      end;
    end;
end;

procedure TAv1Decoder.TransformTree(StartX, StartY, W, H: Integer);
var
  maxX, maxY, Row, Col, lumaTxSz, lumaW, lumaH: Integer;
begin
  maxX := MiCols * MI_SIZE;
  maxY := MiRows * MI_SIZE;
  if (StartX >= maxX) or (StartY >= maxY) then
    Exit;
  Row := StartY shr MI_SIZE_LOG2;
  Col := StartX shr MI_SIZE_LOG2;
  lumaTxSz := InterTxSizes[Row * MiCols + Col];
  lumaW := Tx_Width[lumaTxSz];
  lumaH := Tx_Height[lumaTxSz];
  if (W <= lumaW) and (H <= lumaH) then
    TransformBlock(0, StartX, StartY, FindTxSize(W, H), 0, 0)
  else
  begin
    if W > H then
    begin
      TransformTree(StartX, StartY, W div 2, H);
      TransformTree(StartX + W div 2, StartY, W div 2, H);
    end
    else if W < H then
    begin
      TransformTree(StartX, StartY, W, H div 2);
      TransformTree(StartX, StartY + H div 2, W, H div 2);
    end
    else
    begin
      TransformTree(StartX, StartY, W div 2, H div 2);
      TransformTree(StartX + W div 2, StartY, W div 2, H div 2);
      TransformTree(StartX, StartY + H div 2, W div 2, H div 2);
      TransformTree(StartX + W div 2, StartY + H div 2, W div 2, H div 2);
    end;
  end;
end;

procedure TAv1Decoder.TransformBlock(Plane, BaseX, BaseY, TxSz, X, Y: Integer);
var
  startX, startY, sx, sy, Row, Col, sbMask, subBlockMiRow, subBlockMiCol, stepX, stepY,
  maxX, maxY, Mode, Eob, I, J, BR, BC, LfRows, LfCols, Idx: Integer;
  isCfl: Boolean;
  IP: TAv1IntraParams;
  CP: TAv1CflParams;
begin
  startX := BaseX + 4 * X;
  startY := BaseY + 4 * Y;
  if Plane > 0 then
  begin
    sx := SubX;
    sy := SubY;
  end
  else
  begin
    sx := 0;
    sy := 0;
  end;
  Row := (startY shl sy) shr MI_SIZE_LOG2;
  Col := (startX shl sx) shr MI_SIZE_LOG2;
  if Seq.use_128x128_superblock <> 0 then sbMask := 31 else sbMask := 15;
  subBlockMiRow := Row and sbMask;
  subBlockMiCol := Col and sbMask;
  stepX := Tx_Width[TxSz] shr MI_SIZE_LOG2;
  stepY := Tx_Height[TxSz] shr MI_SIZE_LOG2;
  maxX := (MiCols * MI_SIZE) shr sx;
  maxY := (MiRows * MI_SIZE) shr sy;
  if (startX >= maxX) or (startY >= maxY) then
    Exit;
  BR := (subBlockMiRow shr sy) + 1;
  BC := (subBlockMiCol shr sx) + 1;
  if is_inter = 0 then
  begin
    if not FOpts.ParseOnly then
    begin
      if ((Plane = 0) and (PaletteSizeY <> 0)) or ((Plane <> 0) and (PaletteSizeUV <> 0)) then
      begin
        if Plane = 0 then
          Av1PredictPalette(Cur.Planes[0], startX, startY, TxSz, palette_colors_y, ColorMapY,
            Y * 4 * 64 + X * 4, 64)
        else if Plane = 1 then
          Av1PredictPalette(Cur.Planes[1], startX, startY, TxSz, palette_colors_u, ColorMapUV,
            Y * 4 * 64 + X * 4, 64)
        else
          Av1PredictPalette(Cur.Planes[2], startX, startY, TxSz, palette_colors_v, ColorMapUV,
            Y * 4 * 64 + X * 4, 64);
      end
      else
      begin
        isCfl := (Plane > 0) and (UVMode = UV_CFL_PRED);
        if Plane = 0 then
          Mode := YMode
        else if isCfl then
          Mode := DC_PRED
        else
          Mode := UVMode;
        IP.Plane := Plane;
        IP.X := startX;
        IP.Y := startY;
        if Plane = 0 then
        begin
          IP.HaveLeft := AvailL or (X > 0);
          IP.HaveAbove := AvailU or (Y > 0);
          IP.AngleDelta := AngleDeltaY;
          IP.FilterType := FilterTypeY;
        end
        else
        begin
          IP.HaveLeft := AvailLChroma or (X > 0);
          IP.HaveAbove := AvailUChroma or (Y > 0);
          IP.AngleDelta := AngleDeltaUV;
          IP.FilterType := FilterTypeUV;
        end;
        IP.HaveAboveRight := BlockDecoded[Plane][BR - 1][BC + stepX];
        IP.HaveBelowLeft := BlockDecoded[Plane][BR + stepY][BC - 1];
        IP.Mode := Mode;
        IP.Log2W := Tx_Width_Log2[TxSz];
        IP.Log2H := Tx_Height_Log2[TxSz];
        IP.UseFilterIntra := (Plane = 0) and (use_filter_intra <> 0);
        IP.FilterIntraMode := filter_intra_mode;
        IP.EnableIntraEdgeFilter := Seq.enable_intra_edge_filter <> 0;
        IP.MaxX := maxX - 1;
        IP.MaxY := maxY - 1;
        IP.BitDepth := BitDepth;
        Av1PredictIntra(Cur.Planes[Plane], IP);
        if isCfl then
        begin
          CP.StartX := startX;
          CP.StartY := startY;
          CP.TxSz := TxSz;
          CP.SubX := SubX;
          CP.SubY := SubY;
          CP.MaxLumaW := MaxLumaW;
          CP.MaxLumaH := MaxLumaH;
          if Plane = 1 then
            CP.Alpha := CflAlphaU
          else
            CP.Alpha := CflAlphaV;
          CP.BitDepth := BitDepth;
          Av1PredictChromaFromLuma(Cur.Planes[Plane], Cur.Planes[0], CP);
        end;
      end;
    end;
    if Plane = 0 then
    begin
      MaxLumaW := startX + stepX * 4;
      MaxLumaH := startY + stepY * 4;
    end;
  end;
  if skip = 0 then
  begin
    Eob := Coeffs(Plane, startX, startY, TxSz);
    if Eob > 0 then
    begin
      if not FOpts.ParseOnly then
        ReconstructBlock(Plane, startX, startY, TxSz);
      (* zero the coefficients that were set (Quant is all zero between blocks);
         only scan positions below eob can be non-zero *)
      for I := 0 to Eob - 1 do
        Quant[LastScan^[I]] := 0;
    end;
  end;
  LfRows := (MiRows + sy) shr sy;
  LfCols := (MiCols + sx) shr sx;
  for I := 0 to stepY - 1 do
    for J := 0 to stepX - 1 do
    begin
      if ((Row shr sy) + I < LfRows) and ((Col shr sx) + J < LfCols) then
      begin
        Idx := ((Row shr sy) + I) * MiCols + (Col shr sx) + J;
        Post.LfTxSizes[Plane][Idx] := TxSz;
      end;
      BlockDecoded[Plane][BR + I][BC + J] := True;
    end;
end;

procedure TAv1Decoder.ReconstructBlock(Plane, X, Y, TxSz: Integer);
var
  R: TAv1ReconParams;
  QIdx, BdIdx: Integer;
begin
  QIdx := GetQIndex(False, segment_id);
  BdIdx := (BitDepth - 8) shr 1;
  R.TxSz := TxSz;
  R.TxType := PlaneTxType;
  R.Lossless := Lossless <> 0;
  R.BitDepth := BitDepth;
  case Plane of
    0:
      begin
        R.DcQuant := Dc_Qlookup[BdIdx][Clip3(0, 255, QIdx + Fh.DeltaQYDc)];
        R.AcQuant := Ac_Qlookup[BdIdx][Clip3(0, 255, QIdx)];
      end;
    1:
      begin
        R.DcQuant := Dc_Qlookup[BdIdx][Clip3(0, 255, QIdx + Fh.DeltaQUDc)];
        R.AcQuant := Ac_Qlookup[BdIdx][Clip3(0, 255, QIdx + Fh.DeltaQUAc)];
      end;
  else
    begin
      R.DcQuant := Dc_Qlookup[BdIdx][Clip3(0, 255, QIdx + Fh.DeltaQVDc)];
      R.AcQuant := Ac_Qlookup[BdIdx][Clip3(0, 255, QIdx + Fh.DeltaQVAc)];
    end;
  end;
  if Fh.using_qmatrix <> 0 then
    R.QmLevel := Fh.SegQMLevel[Plane][segment_id]
  else
    R.QmLevel := 15;
  R.IsChroma := Plane > 0;
  Av1Reconstruct(Recon, Cur.Planes[Plane], X, Y, Quant, R);
end;

(* ---------------------------------------------------------------------- *)
(* Transform type and coefficients                                         *)
(* ---------------------------------------------------------------------- *)

function TAv1Decoder.GetTxSet(TxSz: Integer): Integer;
var
  txSzSqr, txSzSqrUp: Integer;
begin
  txSzSqr := Tx_Size_Sqr[TxSz];
  txSzSqrUp := Tx_Size_Sqr_Up[TxSz];
  if txSzSqrUp > TX_32X32 then
  begin
    Result := TX_SET_DCTONLY;
    Exit;
  end;
  if is_inter <> 0 then
  begin
    if (Fh.reduced_tx_set <> 0) or (txSzSqrUp = TX_32X32) then Result := TX_SET_INTER_3
    else if txSzSqr = TX_16X16 then Result := TX_SET_INTER_2
    else Result := TX_SET_INTER_1;
  end
  else
  begin
    if txSzSqrUp = TX_32X32 then Result := TX_SET_DCTONLY
    else if Fh.reduced_tx_set <> 0 then Result := TX_SET_INTRA_2
    else if txSzSqr = TX_16X16 then Result := TX_SET_INTRA_2
    else Result := TX_SET_INTRA_1;
  end;
end;

procedure TAv1Decoder.TransformType(X4, Y4, TxSz: Integer);
var
  TxSet, TxType, IntraDir, QI, I, J, Sym: Integer;
begin
  TxSet := GetTxSet(TxSz);
  if Fh.segmentation_enabled <> 0 then
    QI := GetQIndex(True, segment_id)
  else
    QI := Fh.base_q_idx;
  if (TxSet > 0) and (QI > 0) then
  begin
    if is_inter <> 0 then
    begin
      if TxSet = TX_SET_INTER_1 then
      begin
        Sym := ReadSymbol(@Cdf.Inter_Tx_Type_Set1[Tx_Size_Sqr[TxSz]], 16);
        TxType := Tx_Type_Inter_Inv_Set1[Sym];
      end
      else if TxSet = TX_SET_INTER_2 then
      begin
        Sym := ReadSymbol(@Cdf.Inter_Tx_Type_Set2, 12);
        TxType := Tx_Type_Inter_Inv_Set2[Sym];
      end
      else
      begin
        Sym := ReadSymbol(@Cdf.Inter_Tx_Type_Set3[Tx_Size_Sqr[TxSz]], 2);
        TxType := Tx_Type_Inter_Inv_Set3[Sym];
      end;
    end
    else
    begin
      if use_filter_intra <> 0 then
        IntraDir := Filter_Intra_Mode_To_Intra_Dir[filter_intra_mode]
      else
        IntraDir := YMode;
      if TxSet = TX_SET_INTRA_1 then
      begin
        Sym := ReadSymbol(@Cdf.Intra_Tx_Type_Set1[Tx_Size_Sqr[TxSz]][IntraDir], 7);
        TxType := Tx_Type_Intra_Inv_Set1[Sym];
      end
      else
      begin
        Sym := ReadSymbol(@Cdf.Intra_Tx_Type_Set2[Tx_Size_Sqr[TxSz]][IntraDir], 5);
        TxType := Tx_Type_Intra_Inv_Set2[Sym];
      end;
    end;
  end
  else
    TxType := DCT_DCT;
  for I := 0 to IMin(Tx_Width[TxSz] shr 2, MiCols - X4) - 1 do
    for J := 0 to IMin(Tx_Height[TxSz] shr 2, MiRows - Y4) - 1 do
      TxTypes[(Y4 + J) * MiCols + X4 + I] := TxType;
end;

function TAv1Decoder.ComputeTxType(Plane, TxSz, BlockX, BlockY: Integer): Integer;
var
  txSzSqrUp, txSet, X4, Y4, TxType: Integer;
  InSet: Boolean;
begin
  txSzSqrUp := Tx_Size_Sqr_Up[TxSz];
  if (Lossless <> 0) or (txSzSqrUp > TX_32X32) then
  begin
    Result := DCT_DCT;
    Exit;
  end;
  txSet := GetTxSet(TxSz);
  if Plane = 0 then
  begin
    Result := TxTypes[BlockY * MiCols + BlockX];
    Exit;
  end;
  if is_inter <> 0 then
  begin
    X4 := IMax(MiCol, BlockX shl SubX);
    Y4 := IMax(MiRow, BlockY shl SubY);
    TxType := TxTypes[Y4 * MiCols + X4];
    InSet := Tx_Type_In_Set_Inter[txSet][TxType] <> 0;
  end
  else
  begin
    TxType := Mode_To_Txfm[UVMode];
    InSet := Tx_Type_In_Set_Intra[txSet][TxType] <> 0;
  end;
  if not InSet then
    Result := DCT_DCT
  else
    Result := TxType;
end;

function GetScanTable(TxSz, PlaneTxType: Integer): PWordArr;
var
  preferRow, preferCol: Boolean;
begin
  if TxSz = TX_16X64 then
  begin
    Result := @Default_Scan_16x32;
    Exit;
  end;
  if TxSz = TX_64X16 then
  begin
    Result := @Default_Scan_32x16;
    Exit;
  end;
  if Tx_Size_Sqr_Up[TxSz] = TX_64X64 then
  begin
    Result := @Default_Scan_32x32;
    Exit;
  end;
  preferRow := (PlaneTxType = V_DCT) or (PlaneTxType = V_ADST) or (PlaneTxType = V_FLIPADST);
  preferCol := (PlaneTxType = H_DCT) or (PlaneTxType = H_ADST) or (PlaneTxType = H_FLIPADST);
  if (PlaneTxType <> IDTX) and preferRow then
  begin
    case TxSz of
      TX_4X4: Result := @Mrow_Scan_4x4;
      TX_4X8: Result := @Mrow_Scan_4x8;
      TX_8X4: Result := @Mrow_Scan_8x4;
      TX_8X8: Result := @Mrow_Scan_8x8;
      TX_8X16: Result := @Mrow_Scan_8x16;
      TX_16X8: Result := @Mrow_Scan_16x8;
      TX_16X16: Result := @Mrow_Scan_16x16;
      TX_4X16: Result := @Mrow_Scan_4x16;
    else
      Result := @Mrow_Scan_16x4;
    end;
    Exit;
  end;
  if (PlaneTxType <> IDTX) and preferCol then
  begin
    case TxSz of
      TX_4X4: Result := @Mcol_Scan_4x4;
      TX_4X8: Result := @Mcol_Scan_4x8;
      TX_8X4: Result := @Mcol_Scan_8x4;
      TX_8X8: Result := @Mcol_Scan_8x8;
      TX_8X16: Result := @Mcol_Scan_8x16;
      TX_16X8: Result := @Mcol_Scan_16x8;
      TX_16X16: Result := @Mcol_Scan_16x16;
      TX_4X16: Result := @Mcol_Scan_4x16;
    else
      Result := @Mcol_Scan_16x4;
    end;
    Exit;
  end;
  case TxSz of
    TX_4X4: Result := @Default_Scan_4x4;
    TX_4X8: Result := @Default_Scan_4x8;
    TX_8X4: Result := @Default_Scan_8x4;
    TX_8X8: Result := @Default_Scan_8x8;
    TX_8X16: Result := @Default_Scan_8x16;
    TX_16X8: Result := @Default_Scan_16x8;
    TX_16X16: Result := @Default_Scan_16x16;
    TX_16X32: Result := @Default_Scan_16x32;
    TX_32X16: Result := @Default_Scan_32x16;
    TX_4X16: Result := @Default_Scan_4x16;
    TX_16X4: Result := @Default_Scan_16x4;
    TX_8X32: Result := @Default_Scan_8x32;
    TX_32X8: Result := @Default_Scan_32x8;
  else
    Result := @Default_Scan_32x32;
  end;
end;

function TAv1Decoder.Coeffs(Plane, StartX, StartY, TxSz: Integer): Integer;
var
  x4, y4, w4, h4, txSzCtx, ptype, Eob, culLevel, dcCategory, maxX4, maxY4, W, H, bsize, bw, bh,
  Top, Left, K, Ctx, I, J, eobMultisize, eobPt, eobShift, C, Pos, Level, Idx, coeff_br,
  Sign, Length_, Mag, adjTxSz, bwl, width, height, txClass, Row, Col, RefRow, RefCol,
  dcSign, BrCtxSz, Q: Integer;
  Above, LeftV: Integer;
  all_zero: Integer;
  Scan: PWordArr;
  X: Int64;
  PCdfEob: Pointer;
  NEob: Integer;
begin
  x4 := StartX shr 2;
  y4 := StartY shr 2;
  w4 := Tx_Width[TxSz] shr 2;
  h4 := Tx_Height[TxSz] shr 2;
  txSzCtx := (Tx_Size_Sqr[TxSz] + Tx_Size_Sqr_Up[TxSz] + 1) shr 1;
  ptype := Ord(Plane > 0);
  Eob := 0;
  culLevel := 0;
  dcCategory := 0;
  (* all_zero context *)
  maxX4 := MiCols;
  maxY4 := MiRows;
  if Plane > 0 then
  begin
    maxX4 := maxX4 shr SubX;
    maxY4 := maxY4 shr SubY;
  end;
  W := Tx_Width[TxSz];
  H := Tx_Height[TxSz];
  bsize := GetPlaneResidualSize(MiSize, Plane);
  bw := Block_Width[bsize];
  bh := Block_Height[bsize];
  if Plane = 0 then
  begin
    Top := 0;
    Left := 0;
    for K := 0 to w4 - 1 do
      if x4 + K < maxX4 then
        Top := IMax(Top, AboveLevelContext[Plane][x4 + K]);
    for K := 0 to h4 - 1 do
      if y4 + K < maxY4 then
        Left := IMax(Left, LeftLevelContext[Plane][y4 + K]);
    Top := IMin(Top, 255);
    Left := IMin(Left, 255);
    if (bw = W) and (bh = H) then
      Ctx := 0
    else if (Top = 0) and (Left = 0) then
      Ctx := 1
    else if (Top = 0) or (Left = 0) then
      Ctx := 2 + Ord(IMax(Top, Left) > 3)
    else if IMax(Top, Left) <= 3 then
      Ctx := 4
    else if IMin(Top, Left) <= 3 then
      Ctx := 5
    else
      Ctx := 6;
  end
  else
  begin
    Above := 0;
    LeftV := 0;
    for I := 0 to w4 - 1 do
      if x4 + I < maxX4 then
        Above := Above or AboveLevelContext[Plane][x4 + I] or AboveDcContext[Plane][x4 + I];
    for I := 0 to h4 - 1 do
      if y4 + I < maxY4 then
        LeftV := LeftV or LeftLevelContext[Plane][y4 + I] or LeftDcContext[Plane][y4 + I];
    Ctx := Ord(Above <> 0) + Ord(LeftV <> 0);
    Inc(Ctx, 7);
    if bw * bh > W * H then
      Inc(Ctx, 3);
  end;
  all_zero := ReadSymbol(@Cdf.Txb_Skip[txSzCtx][Ctx], 2);
  if all_zero <> 0 then
  begin
    if Plane = 0 then
      for I := 0 to IMin(w4, MiCols - x4) - 1 do
        for J := 0 to IMin(h4, MiRows - y4) - 1 do
          TxTypes[(y4 + J) * MiCols + x4 + I] := DCT_DCT;
  end
  else
  begin
    if Plane = 0 then
      TransformType(x4, y4, TxSz);
    PlaneTxType := ComputeTxType(Plane, TxSz, x4, y4);
    Scan := GetScanTable(TxSz, PlaneTxType);
    LastScan := Scan;
    if (PlaneTxType = V_DCT) or (PlaneTxType = V_ADST) or (PlaneTxType = V_FLIPADST) then
      txClass := TX_CLASS_VERT
    else if (PlaneTxType = H_DCT) or (PlaneTxType = H_ADST) or (PlaneTxType = H_FLIPADST) then
      txClass := TX_CLASS_HORIZ
    else
      txClass := TX_CLASS_2D;
    eobMultisize := IMin(Tx_Width_Log2[TxSz], 5) + IMin(Tx_Height_Log2[TxSz], 5) - 4;
    Ctx := Ord(txClass <> TX_CLASS_2D);
    case eobMultisize of
      0: begin PCdfEob := @Cdf.Eob_Pt_16[ptype][Ctx]; NEob := 5; end;
      1: begin PCdfEob := @Cdf.Eob_Pt_32[ptype][Ctx]; NEob := 6; end;
      2: begin PCdfEob := @Cdf.Eob_Pt_64[ptype][Ctx]; NEob := 7; end;
      3: begin PCdfEob := @Cdf.Eob_Pt_128[ptype][Ctx]; NEob := 8; end;
      4: begin PCdfEob := @Cdf.Eob_Pt_256[ptype][Ctx]; NEob := 9; end;
      5: begin PCdfEob := @Cdf.Eob_Pt_512[ptype]; NEob := 10; end;
    else
      begin PCdfEob := @Cdf.Eob_Pt_1024[ptype]; NEob := 11; end;
    end;
    eobPt := ReadSymbol(PCdfEob, NEob) + 1;
    if eobPt < 2 then
      Eob := eobPt
    else
      Eob := (1 shl (eobPt - 2)) + 1;
    eobShift := IMax(-1, eobPt - 3);
    if eobShift >= 0 then
    begin
      if ReadSymbol(@Cdf.Eob_Extra[txSzCtx][ptype][eobPt - 3], 2) <> 0 then
        Inc(Eob, 1 shl eobShift);
      for I := 1 to IMax(0, eobPt - 2) - 1 do
      begin
        eobShift := IMax(0, eobPt - 2) - 1 - I;
        if ReadLiteral(1) <> 0 then
          Inc(Eob, 1 shl eobShift);
      end;
    end;
    adjTxSz := Adjusted_Tx_Size[TxSz];
    bwl := Tx_Width_Log2[adjTxSz];
    width := 1 shl bwl;
    height := Tx_Height[adjTxSz];
    BrCtxSz := IMin(txSzCtx, TX_32X32);
    for C := Eob - 1 downto 0 do
    begin
      Pos := Scan^[C];
      Row := Pos shr bwl;
      Col := Pos - (Row shl bwl);
      if C = Eob - 1 then
      begin
        (* get_coeff_base_ctx with isEob = 1 *)
        if C = 0 then
          Ctx := SIG_COEF_CONTEXTS - 4
        else if C <= (height shl bwl) div 8 then
          Ctx := SIG_COEF_CONTEXTS - 3
        else if C <= (height shl bwl) div 4 then
          Ctx := SIG_COEF_CONTEXTS - 2
        else
          Ctx := SIG_COEF_CONTEXTS - 1;
        Ctx := Ctx - SIG_COEF_CONTEXTS + SIG_COEF_CONTEXTS_EOB;
        Level := ReadSymbol(@Cdf.Coeff_Base_Eob[txSzCtx][ptype][Ctx], 3) + 1;
      end
      else
      begin
        Mag := 0;
        for Idx := 0 to SIG_REF_DIFF_OFFSET_NUM - 1 do
        begin
          RefRow := Row + Sig_Ref_Diff_Offset[txClass][Idx][0];
          RefCol := Col + Sig_Ref_Diff_Offset[txClass][Idx][1];
          if (RefRow >= 0) and (RefCol >= 0) and (RefRow < height) and (RefCol < width) then
            Inc(Mag, IMin(Abs(Quant[(RefRow shl bwl) + RefCol]), 3));
        end;
        Ctx := IMin((Mag + 1) shr 1, 4);
        if txClass = TX_CLASS_2D then
        begin
          if (Row = 0) and (Col = 0) then
            Ctx := 0
          else
            Ctx := Ctx + Coeff_Base_Ctx_Offset[TxSz][IMin(Row, 4)][IMin(Col, 4)];
        end
        else
        begin
          if txClass = TX_CLASS_VERT then Idx := Row else Idx := Col;
          Ctx := Ctx + Coeff_Base_Pos_Ctx_Offset[IMin(Idx, 2)];
        end;
        Level := ReadSymbol(@Cdf.Coeff_Base[txSzCtx][ptype][Ctx], 4);
      end;
      if Level > NUM_BASE_LEVELS then
      begin
        (* coeff_br context *)
        Mag := 0;
        for Idx := 0 to 2 do
        begin
          RefRow := Row + Mag_Ref_Offset_With_Tx_Class[txClass][Idx][0];
          RefCol := Col + Mag_Ref_Offset_With_Tx_Class[txClass][Idx][1];
          if (RefRow >= 0) and (RefCol >= 0) and (RefRow < height) and (RefCol < width) then
            Inc(Mag, IMin(Quant[RefRow * width + RefCol], COEFF_BASE_RANGE + NUM_BASE_LEVELS + 1));
        end;
        Mag := IMin((Mag + 1) shr 1, 6);
        if Pos = 0 then
          Ctx := Mag
        else if txClass = TX_CLASS_2D then
        begin
          if (Row < 2) and (Col < 2) then Ctx := Mag + 7 else Ctx := Mag + 14;
        end
        else if txClass = TX_CLASS_HORIZ then
        begin
          if Col = 0 then Ctx := Mag + 7 else Ctx := Mag + 14;
        end
        else
        begin
          if Row = 0 then Ctx := Mag + 7 else Ctx := Mag + 14;
        end;
        for Idx := 0 to (COEFF_BASE_RANGE div (BR_CDF_SIZE - 1)) - 1 do
        begin
          coeff_br := ReadSymbol(@Cdf.Coeff_Br[BrCtxSz][ptype][Ctx], BR_CDF_SIZE);
          Inc(Level, coeff_br);
          if coeff_br < BR_CDF_SIZE - 1 then
            Break;
        end;
      end;
      Quant[Pos] := Level;
    end;
    for C := 0 to Eob - 1 do
    begin
      Pos := Scan^[C];
      if Quant[Pos] <> 0 then
      begin
        if C = 0 then
        begin
          dcSign := 0;
          for K := 0 to w4 - 1 do
            if x4 + K < maxX4 then
            begin
              Sign := AboveDcContext[Plane][x4 + K];
              if Sign = 1 then Dec(dcSign)
              else if Sign = 2 then Inc(dcSign);
            end;
          for K := 0 to h4 - 1 do
            if y4 + K < maxY4 then
            begin
              Sign := LeftDcContext[Plane][y4 + K];
              if Sign = 1 then Dec(dcSign)
              else if Sign = 2 then Inc(dcSign);
            end;
          if dcSign < 0 then Ctx := 1
          else if dcSign > 0 then Ctx := 2
          else Ctx := 0;
          Sign := ReadSymbol(@Cdf.Dc_Sign[ptype][Ctx], 2);
        end
        else
          Sign := ReadLiteral(1);
      end
      else
        Sign := 0;
      Q := Quant[Pos];
      if Q > NUM_BASE_LEVELS + COEFF_BASE_RANGE then
      begin
        Length_ := 0;
        repeat
          Inc(Length_);
          if Length_ > 32 then
            Fail('golomb code too long');
        until ReadLiteral(1) <> 0;
        X := 1;
        for I := Length_ - 2 downto 0 do
          X := (X shl 1) or ReadLiteral(1);
        Q := Integer((X + COEFF_BASE_RANGE + NUM_BASE_LEVELS) and $FFFFF);
      end;
      if (Pos = 0) and (Q > 0) then
      begin
        if Sign <> 0 then dcCategory := 1 else dcCategory := 2;
      end;
      Q := Q and $FFFFF;
      Inc(culLevel, Q);
      if Sign <> 0 then
        Q := -Q;
      Quant[Pos] := Q;
    end;
    culLevel := IMin(63, culLevel);
  end;
  for I := 0 to w4 - 1 do
  begin
    AboveLevelContext[Plane][x4 + I] := culLevel;
    AboveDcContext[Plane][x4 + I] := dcCategory;
  end;
  for I := 0 to h4 - 1 do
  begin
    LeftLevelContext[Plane][y4 + I] := culLevel;
    LeftDcContext[Plane][y4 + I] := dcCategory;
  end;
  Result := Eob;
end;
