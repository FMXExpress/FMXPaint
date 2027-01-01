program TestAv1Post;

(*
  FMXPaint - AV1 post filter tests (console), for src/ImgAv1Post.pas.
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestAv1Post.dpr
  Exit code 1 when any check fails.

  Each post filter of ImgAv1Post is compared on random input against a direct
  reference version written in this file straight from the AV1 specification
  pseudocode (7.14 loop filter, 7.15 CDEF, 7.16 upscaling, 7.17 loop
  restoration, 7.18.3 film grain synthesis), at 8/10/12 bits for mono, 4:2:0,
  4:2:2 and 4:4:4, then the whole Av1PostProcess chain against the reference
  chain, a robustness test with corrupt parameters, and timings.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, DateUtils, ImgGif, ImgAv1Image, ImgAv1Post, ImgAv1Dec;

var
  Passed, Failed: Integer;
  Changed: array[0..6] of Int64;   (* samples changed by each stage (sanity: tests exercise filters) *)
  Total: array[0..6] of Int64;
  Seed: Cardinal = 20261229;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    if Failed < 60 then
      WriteLn('FAIL: ', Name);
  end;
end;

function Rnd(N: Integer): Integer;
begin
  Seed := Cardinal((UInt64(Seed) * 1103515245 + 12345) and $FFFFFFFF);
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function RndRange(Lo, Hi: Integer): Integer;
begin
  Result := Lo + Rnd(Hi - Lo + 1);
end;

(* ====================================================================== *)
(* spec helpers                                                           *)

const
  Blk_W: array[0..21] of Integer =
    (4, 4, 8, 8, 8, 16, 16, 16, 32, 32, 32, 64, 64, 64, 128, 128, 4, 16, 8, 32, 16, 64);
  Blk_H: array[0..21] of Integer =
    (4, 8, 4, 8, 16, 8, 16, 32, 16, 32, 64, 32, 64, 128, 64, 128, 16, 4, 32, 8, 64, 16);
  Tx_W: array[0..18] of Integer =
    (4, 8, 16, 32, 64, 4, 8, 8, 16, 16, 32, 32, 64, 4, 16, 8, 32, 16, 64);
  Tx_H: array[0..18] of Integer =
    (4, 8, 16, 32, 64, 8, 4, 16, 8, 32, 16, 64, 32, 16, 4, 32, 8, 64, 16);

function SubSz(B, SX, SY: Integer): Integer;
var
  W, H, I: Integer;
begin
  (* Subsampled_Size by dimensions; -1 = BLOCK_INVALID *)
  W := Blk_W[B] shr SX;
  H := Blk_H[B] shr SY;
  if W < 4 then W := 4;
  if H < 4 then H := 4;
  Result := -1;
  for I := 0 to 21 do
    if (Blk_W[I] = W) and (Blk_H[I] = H) then
      Result := I;
  (* the spec marks the 4:2:2 forms of tall blocks invalid *)
  if (SX = 1) and (SY = 0) and (Blk_H[B] > Blk_W[B]) then Result := -1;
  if (SX = 0) and (SY = 1) and (Blk_W[B] > Blk_H[B]) then Result := -1;
end;

function TxFor(W, H: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to 18 do
    if (Tx_W[I] = W) and (Tx_H[I] = H) then
      Result := I;
end;

function Clip3(Lo, Hi, X: Integer): Integer;
begin
  if X < Lo then Result := Lo else if X > Hi then Result := Hi else Result := X;
end;

function Sar(X, N: Integer): Integer;
begin
  Result := Floor(X / (1 shl N));
end;

function Round2(X, N: Integer): Integer;
begin
  if N = 0 then Result := X else Result := Sar(X + (1 shl (N - 1)), N);
end;

function Round2L(X: Int64; N: Integer): Int64;
begin
  if N = 0 then Result := X
  else Result := Floor((X + (Int64(1) shl (N - 1))) / (Int64(1) shl N));
end;

function FloorLog2(X: Integer): Integer;
begin
  Result := -1;
  while X > 0 do
  begin
    X := X shr 1;
    Inc(Result);
  end;
end;

function Px(const Img: TAv1Image; Plane, Y, X: Integer): Integer;
begin
  Result := Img.Planes[Plane].Data[Y * Img.Planes[Plane].Stride + X];
end;

procedure SetPx(var Img: TAv1Image; Plane, Y, X, V: Integer);
begin
  Img.Planes[Plane].Data[Y * Img.Planes[Plane].Stride + X] := V;
end;

procedure DeepCopy(const Src: TAv1Image; var Dst: TAv1Image);
var
  I: Integer;
begin
  Dst := Src;
  for I := 0 to 2 do
    Dst.Planes[I].Data := Copy(Src.Planes[I].Data, 0, Length(Src.Planes[I].Data));
end;

function NumPlanes(const P: TAv1PostParams): Integer;
begin
  if P.Mono then Result := 1 else Result := 3;
end;

procedure CountChanged(Stage: Integer; const A, B: TAv1Image; NP: Integer; const W, H: array of Integer);
var
  Pl, X, Y: Integer;
begin
  for Pl := 0 to NP - 1 do
    for Y := 0 to H[Pl] - 1 do
      for X := 0 to W[Pl] - 1 do
      begin
        Inc(Total[Stage]);
        if Px(A, Pl, Y, X) <> Px(B, Pl, Y, X) then Inc(Changed[Stage]);
      end;
end;

(* compares the W x H top-left area of every plane *)
function SameArea(const A, B: TAv1Image; NP: Integer; const W, H: array of Integer;
  out Msg: string): Boolean;
var
  Pl, X, Y: Integer;
begin
  Result := True;
  Msg := '';
  for Pl := 0 to NP - 1 do
    for Y := 0 to H[Pl] - 1 do
      for X := 0 to W[Pl] - 1 do
        if Px(A, Pl, Y, X) <> Px(B, Pl, Y, X) then
        begin
          Msg := Format('plane %d (%d,%d): %d vs %d', [Pl, X, Y, Px(A, Pl, Y, X), Px(B, Pl, Y, X)]);
          Result := False;
          Exit;
        end;
end;

(* ====================================================================== *)
(* reference 7.14 loop filter (literal)                                   *)

var
  RP: TAv1PostParams;    (* params used by the reference functions *)
  RF: TAv1Image;         (* CurrFrame for the reference loop filter / CDEF *)

function RefSegFeatureActive(Seg, Feature: Integer): Boolean;
begin
  Result := RP.SegmentationEnabled and RP.FeatureEnabled[Seg][Feature];
end;

function RefFilterLevel(Segment, Ref, ModeType, DeltaLF, Plane, Pass: Integer): Integer;
var
  I, BaseFilterLevel, LvlSeg, Feature, NShift: Integer;
begin
  if Plane = 0 then I := Pass else I := Plane + 1;
  BaseFilterLevel := Clip3(0, 63, DeltaLF + RP.LoopFilterLevel[I]);
  LvlSeg := BaseFilterLevel;
  Feature := 1 + I;
  if RefSegFeatureActive(Segment, Feature) then
  begin
    LvlSeg := RP.FeatureData[Segment][Feature] + LvlSeg;
    LvlSeg := Clip3(0, 63, LvlSeg);
  end;
  if RP.LoopFilterDeltaEnabled then
  begin
    NShift := LvlSeg shr 5;
    if Ref = 0 then
      LvlSeg := LvlSeg + (RP.LoopFilterRefDeltas[0] shl NShift)
    else
      LvlSeg := LvlSeg + (RP.LoopFilterRefDeltas[Ref] shl NShift) +
        (RP.LoopFilterModeDeltas[ModeType] shl NShift);
    LvlSeg := Clip3(0, 63, LvlSeg);
  end;
  Result := LvlSeg;
end;

procedure RefStrength(Row, Col, Plane, Pass: Integer; out Lvl, Limit, Blimit, Thresh: Integer);
var
  Segment, Ref, Mode, ModeType, DeltaLF, Shift, Idx: Integer;
begin
  Idx := Row * RP.MiCols + Col;
  Segment := RP.SegmentIds[Idx];
  Ref := RP.RefFrames0[Idx];
  Mode := RP.YModes[Idx];
  if (Mode >= 14) and (Mode <> 16) and (Mode <> 24) then ModeType := 1 else ModeType := 0;
  if not RP.DeltaLfMulti then
    DeltaLF := RP.DeltaLFs[Idx * 4]
  else if Plane = 0 then
    DeltaLF := RP.DeltaLFs[Idx * 4 + Pass]
  else
    DeltaLF := RP.DeltaLFs[Idx * 4 + Plane + 1];
  Lvl := RefFilterLevel(Segment, Ref, ModeType, DeltaLF, Plane, Pass);
  if RP.LoopFilterSharpness > 4 then Shift := 2
  else if RP.LoopFilterSharpness > 0 then Shift := 1
  else Shift := 0;
  if RP.LoopFilterSharpness > 0 then
    Limit := Clip3(1, 9 - RP.LoopFilterSharpness, Lvl shr Shift)
  else
    Limit := Max(1, Lvl shr Shift);
  Blimit := 2 * (Lvl + 2) + Limit;
  Thresh := Lvl shr 4;
end;

function F4Clamp(V: Integer): Integer;
begin
  Result := Clip3(-(1 shl (RP.BitDepth - 1)), (1 shl (RP.BitDepth - 1)) - 1, V);
end;

procedure RefSampleFilter(X, Y, Plane, Limit, Blimit, Thresh, Dx, Dy, FilterSize: Integer);
var
  Q: array[0..6] of Integer;
  Pp: array[0..6] of Integer;
  K, HevMask, FilterLen, LimitBd, BlimitBd, ThreshBd, ThresholdBd, Mask: Integer;
  FilterMask, FlatMask, FlatMask2: Boolean;
  Ps1, Ps0, Qs0, Qs1, Filt, Filter1, Filter2, Bd8: Integer;
  N, N2, Log2Size, I, J, T, Pq, Tap: Integer;
  F: array[-6..5] of Integer;
begin
  for K := 0 to 6 do
  begin
    if (FilterSize >= 16) or (K < 4) then
    begin
      Q[K] := Px(RF, Plane, Y + Dy * K, X + Dx * K);
      Pp[K] := Px(RF, Plane, Y - Dy * (K + 1), X - Dx * (K + 1));
    end
    else
    begin
      Q[K] := 0;
      Pp[K] := 0;
    end;
  end;
  if FilterSize < 8 then
  begin
    Q[2] := 0; Q[3] := 0; Pp[2] := 0; Pp[3] := 0;
  end;
  Bd8 := RP.BitDepth - 8;
  HevMask := 0;
  ThreshBd := Thresh shl Bd8;
  if Abs(Pp[1] - Pp[0]) > ThreshBd then HevMask := 1;
  if Abs(Q[1] - Q[0]) > ThreshBd then HevMask := 1;
  if FilterSize = 4 then FilterLen := 4
  else if Plane <> 0 then FilterLen := 6
  else if FilterSize = 8 then FilterLen := 8
  else FilterLen := 16;
  if FilterLen >= 6 then
  begin
    Q[2] := Px(RF, Plane, Y + Dy * 2, X + Dx * 2);
    Pp[2] := Px(RF, Plane, Y - Dy * 3, X - Dx * 3);
  end;
  if FilterLen >= 8 then
  begin
    Q[3] := Px(RF, Plane, Y + Dy * 3, X + Dx * 3);
    Pp[3] := Px(RF, Plane, Y - Dy * 4, X - Dx * 4);
  end;
  LimitBd := Limit shl Bd8;
  BlimitBd := Blimit shl Bd8;
  Mask := 0;
  if Abs(Pp[1] - Pp[0]) > LimitBd then Mask := 1;
  if Abs(Q[1] - Q[0]) > LimitBd then Mask := 1;
  if Abs(Pp[0] - Q[0]) * 2 + Abs(Pp[1] - Q[1]) div 2 > BlimitBd then Mask := 1;
  if FilterLen >= 6 then
  begin
    if Abs(Pp[2] - Pp[1]) > LimitBd then Mask := 1;
    if Abs(Q[2] - Q[1]) > LimitBd then Mask := 1;
  end;
  if FilterLen >= 8 then
  begin
    if Abs(Pp[3] - Pp[2]) > LimitBd then Mask := 1;
    if Abs(Q[3] - Q[2]) > LimitBd then Mask := 1;
  end;
  FilterMask := Mask = 0;
  ThresholdBd := 1 shl Bd8;
  FlatMask := False;
  if FilterSize >= 8 then
  begin
    Mask := 0;
    if Abs(Pp[1] - Pp[0]) > ThresholdBd then Mask := 1;
    if Abs(Q[1] - Q[0]) > ThresholdBd then Mask := 1;
    if Abs(Pp[2] - Pp[0]) > ThresholdBd then Mask := 1;
    if Abs(Q[2] - Q[0]) > ThresholdBd then Mask := 1;
    if FilterLen >= 8 then
    begin
      if Abs(Pp[3] - Pp[0]) > ThresholdBd then Mask := 1;
      if Abs(Q[3] - Q[0]) > ThresholdBd then Mask := 1;
    end;
    FlatMask := Mask = 0;
  end;
  FlatMask2 := False;
  if FilterSize >= 16 then
  begin
    Mask := 0;
    for K := 4 to 6 do
    begin
      if Abs(Pp[K] - Pp[0]) > ThresholdBd then Mask := 1;
      if Abs(Q[K] - Q[0]) > ThresholdBd then Mask := 1;
    end;
    FlatMask2 := Mask = 0;
  end;
  if not FilterMask then Exit;
  if (FilterSize = 4) or not FlatMask then
  begin
    Ps1 := Pp[1] - (128 shl Bd8);
    Ps0 := Pp[0] - (128 shl Bd8);
    Qs0 := Q[0] - (128 shl Bd8);
    Qs1 := Q[1] - (128 shl Bd8);
    if HevMask <> 0 then Filt := F4Clamp(Ps1 - Qs1) else Filt := 0;
    Filt := F4Clamp(Filt + 3 * (Qs0 - Ps0));
    Filter1 := Sar(F4Clamp(Filt + 4), 3);
    Filter2 := Sar(F4Clamp(Filt + 3), 3);
    SetPx(RF, Plane, Y, X, F4Clamp(Qs0 - Filter1) + (128 shl Bd8));
    SetPx(RF, Plane, Y - Dy, X - Dx, F4Clamp(Ps0 + Filter2) + (128 shl Bd8));
    if HevMask = 0 then
    begin
      Filt := Round2(Filter1, 1);
      SetPx(RF, Plane, Y + Dy, X + Dx, F4Clamp(Qs1 - Filt) + (128 shl Bd8));
      SetPx(RF, Plane, Y - Dy * 2, X - Dx * 2, F4Clamp(Ps1 + Filt) + (128 shl Bd8));
    end;
    Exit;
  end;
  if (FilterSize = 8) or not FlatMask2 then Log2Size := 3 else Log2Size := 4;
  if Log2Size = 4 then N := 6
  else if Plane = 0 then N := 3
  else N := 2;
  if (Log2Size = 3) and (Plane = 0) then N2 := 0 else N2 := 1;
  for I := -N to N - 1 do
  begin
    T := 0;
    for J := -N to N do
    begin
      Pq := Clip3(-(N + 1), N, I + J);
      if Abs(J) <= N2 then Tap := 2 else Tap := 1;
      T := T + Px(RF, Plane, Y + Pq * Dy, X + Pq * Dx) * Tap;
    end;
    F[I] := Round2(T, Log2Size);
  end;
  for I := -N to N - 1 do
    SetPx(RF, Plane, Y + I * Dy, X + I * Dx, F[I]);
end;

procedure RefEdge(Plane, Pass, Row, Col: Integer);
var
  SubX, SubY, Dx, Dy, X, Y, XP, YP, PrevRow, PrevCol, MiSize, TxSz, PlaneSize, PrevTxSz: Integer;
  Skip, IsIntra, IsBlockEdge, IsTxEdge, ApplyFilter: Boolean;
  BaseSize, FilterSize, Lvl, Limit, Blimit, Thresh, I: Integer;
begin
  if Plane = 0 then
  begin
    SubX := 0; SubY := 0;
  end
  else
  begin
    SubX := RP.SubX; SubY := RP.SubY;
  end;
  if Pass = 0 then
  begin
    Dx := 1; Dy := 0;
  end
  else
  begin
    Dx := 0; Dy := 1;
  end;
  X := Col * 4;
  Y := Row * 4;
  Row := Row or SubY;
  Col := Col or SubX;
  if X >= RP.FrameWidth then Exit;
  if Y >= RP.FrameHeight then Exit;
  if (Pass = 0) and (X = 0) then Exit;
  if (Pass = 1) and (Y = 0) then Exit;
  XP := X shr SubX;
  YP := Y shr SubY;
  PrevRow := Row - (Dy shl SubY);
  PrevCol := Col - (Dx shl SubX);
  MiSize := RP.MiSizes[Row * RP.MiCols + Col];
  TxSz := RP.LfTxSizes[Plane][(Row shr SubY) * RP.MiCols + (Col shr SubX)];
  PlaneSize := SubSz(MiSize, SubX, SubY);
  Skip := RP.Skips[Row * RP.MiCols + Col] <> 0;
  IsIntra := RP.RefFrames0[Row * RP.MiCols + Col] <= 0;
  PrevTxSz := RP.LfTxSizes[Plane][(PrevRow shr SubY) * RP.MiCols + (PrevCol shr SubX)];
  if (Pass = 0) and (XP mod Blk_W[PlaneSize] = 0) then IsBlockEdge := True
  else if (Pass = 1) and (YP mod Blk_H[PlaneSize] = 0) then IsBlockEdge := True
  else IsBlockEdge := False;
  if (Pass = 0) and (XP mod Tx_W[TxSz] = 0) then IsTxEdge := True
  else if (Pass = 1) and (YP mod Tx_H[TxSz] = 0) then IsTxEdge := True
  else IsTxEdge := False;
  if not IsTxEdge then ApplyFilter := False
  else if IsBlockEdge or not Skip or IsIntra then ApplyFilter := True
  else ApplyFilter := False;
  if Pass = 0 then BaseSize := Min(Tx_W[PrevTxSz], Tx_W[TxSz])
  else BaseSize := Min(Tx_H[PrevTxSz], Tx_H[TxSz]);
  if Plane = 0 then FilterSize := Min(16, BaseSize) else FilterSize := Min(8, BaseSize);
  RefStrength(Row, Col, Plane, Pass, Lvl, Limit, Blimit, Thresh);
  if Lvl = 0 then
    RefStrength(PrevRow, PrevCol, Plane, Pass, Lvl, Limit, Blimit, Thresh);
  for I := 0 to 3 do
    if ApplyFilter and (Lvl > 0) then
      RefSampleFilter(XP + Dy * I, YP + Dx * I, Plane, Limit, Blimit, Thresh, Dx, Dy, FilterSize);
end;

procedure RefLoopFilter;
var
  Plane, Pass, RowStep, ColStep, Row, Col: Integer;
begin
  for Plane := 0 to NumPlanes(RP) - 1 do
    if (Plane = 0) or (RP.LoopFilterLevel[1 + Plane] <> 0) then
      for Pass := 0 to 1 do
      begin
        if Plane = 0 then RowStep := 1 else RowStep := 1 shl RP.SubY;
        if Plane = 0 then ColStep := 1 else ColStep := 1 shl RP.SubX;
        Row := 0;
        while Row < RP.MiRows do
        begin
          Col := 0;
          while Col < RP.MiCols do
          begin
            RefEdge(Plane, Pass, Row, Col);
            Inc(Col, ColStep);
          end;
          Inc(Row, RowStep);
        end;
      end;
end;

(* ====================================================================== *)
(* reference 7.15 CDEF (literal)                                          *)

const
  RCdef_Uv_Dir: array[0..1, 0..1, 0..7] of Integer = (
    ((0, 1, 2, 3, 4, 5, 6, 7), (1, 2, 2, 2, 3, 4, 6, 0)),
    ((7, 0, 2, 4, 5, 6, 6, 6), (0, 1, 2, 3, 4, 5, 6, 7)));
  RDiv_Table: array[0..8] of Integer = (0, 840, 420, 280, 210, 168, 140, 120, 105);
  RCdef_Pri_Taps: array[0..1, 0..1] of Integer = ((4, 2), (3, 3));
  RCdef_Sec_Taps: array[0..1, 0..1] of Integer = ((2, 1), (2, 1));
  RCdef_Directions: array[0..7, 0..1, 0..1] of Integer = (
    ((-1, 1), (-2, 2)), ((0, 1), (-1, 2)), ((0, 1), (0, 2)), ((0, 1), (1, 2)),
    ((1, 1), (2, 2)), ((1, 0), (2, 1)), ((1, 0), (2, 0)), ((1, 0), (2, -1)));

var
  RCdef: TAv1Image;
  CdefAvailable: Boolean;

procedure RefCdefDirection(R, C: Integer; out YDir, Variance: Integer);
var
  Cost: array[0..7] of Integer;
  Partial: array[0..7, 0..14] of Integer;
  I, J, X, BestCost, X0, Y0: Integer;
begin
  for I := 0 to 7 do
  begin
    Cost[I] := 0;
    for J := 0 to 14 do Partial[I][J] := 0;
  end;
  BestCost := 0;
  YDir := 0;
  X0 := C shl 2;
  Y0 := R shl 2;
  for I := 0 to 7 do
    for J := 0 to 7 do
    begin
      X := (Px(RF, 0, Y0 + I, X0 + J) shr (RP.BitDepth - 8)) - 128;
      Inc(Partial[0][I + J], X);
      Inc(Partial[1][I + J div 2], X);
      Inc(Partial[2][I], X);
      Inc(Partial[3][3 + I - J div 2], X);
      Inc(Partial[4][7 + I - J], X);
      Inc(Partial[5][3 - I div 2 + J], X);
      Inc(Partial[6][J], X);
      Inc(Partial[7][I div 2 + J], X);
    end;
  for I := 0 to 7 do
  begin
    Cost[2] := Cost[2] + Partial[2][I] * Partial[2][I];
    Cost[6] := Cost[6] + Partial[6][I] * Partial[6][I];
  end;
  Cost[2] := Cost[2] * RDiv_Table[8];
  Cost[6] := Cost[6] * RDiv_Table[8];
  for I := 0 to 6 do
  begin
    Cost[0] := Cost[0] + (Partial[0][I] * Partial[0][I] + Partial[0][14 - I] * Partial[0][14 - I]) *
      RDiv_Table[I + 1];
    Cost[4] := Cost[4] + (Partial[4][I] * Partial[4][I] + Partial[4][14 - I] * Partial[4][14 - I]) *
      RDiv_Table[I + 1];
  end;
  Cost[0] := Cost[0] + Partial[0][7] * Partial[0][7] * RDiv_Table[8];
  Cost[4] := Cost[4] + Partial[4][7] * Partial[4][7] * RDiv_Table[8];
  I := 1;
  while I < 8 do
  begin
    for J := 0 to 4 do
      Cost[I] := Cost[I] + Partial[I][3 + J] * Partial[I][3 + J];
    Cost[I] := Cost[I] * RDiv_Table[8];
    for J := 0 to 2 do
      Cost[I] := Cost[I] + (Partial[I][J] * Partial[I][J] + Partial[I][10 - J] * Partial[I][10 - J]) *
        RDiv_Table[2 * J + 2];
    Inc(I, 2);
  end;
  for I := 0 to 7 do
    if Cost[I] > BestCost then
    begin
      BestCost := Cost[I];
      YDir := I;
    end;
  Variance := (BestCost - Cost[(YDir + 4) and 7]) shr 10;
end;

function Constrain(Diff, Threshold, Damping: Integer): Integer;
var
  DampingAdj, Sign: Integer;
begin
  if Threshold = 0 then
  begin
    Result := 0;
    Exit;
  end;
  DampingAdj := Max(0, Damping - FloorLog2(Threshold));
  if Diff < 0 then Sign := -1 else Sign := 1;
  Result := Sign * Clip3(0, Abs(Diff), Threshold - (Abs(Diff) shr DampingAdj));
end;

function CdefGetAt(Plane, X0, Y0, I, J, Dir, K, Sign, SubX, SubY: Integer): Integer;
var
  Y, X, CandR, CandC: Integer;
begin
  Y := Y0 + I + Sign * RCdef_Directions[Dir][K][0];
  X := X0 + J + Sign * RCdef_Directions[Dir][K][1];
  CandR := Sar(Y shl SubY, 2);
  CandC := Sar(X shl SubX, 2);
  if (CandC >= 0) and (CandC < RP.MiCols) and (CandR >= 0) and (CandR < RP.MiRows) then
  begin
    CdefAvailable := True;
    Result := Px(RF, Plane, Y, X);
  end
  else
  begin
    CdefAvailable := False;
    Result := 0;
  end;
end;

procedure RefCdefFilter(Plane, R, C, PriStr, SecStr, Damping, Dir: Integer);
var
  CoeffShift, SubX, SubY, X0, Y0, W, H, I, J, Sum, X, Mx, Mn, K, Sign, Pv, DirOff, S: Integer;
begin
  CoeffShift := RP.BitDepth - 8;
  if Plane > 0 then
  begin
    SubX := RP.SubX; SubY := RP.SubY;
  end
  else
  begin
    SubX := 0; SubY := 0;
  end;
  X0 := (C * 4) shr SubX;
  Y0 := (R * 4) shr SubY;
  W := 8 shr SubX;
  H := 8 shr SubY;
  for I := 0 to H - 1 do
    for J := 0 to W - 1 do
    begin
      Sum := 0;
      X := Px(RF, Plane, Y0 + I, X0 + J);
      Mx := X;
      Mn := X;
      for K := 0 to 1 do
      begin
        Sign := -1;
        while Sign <= 1 do
        begin
          Pv := CdefGetAt(Plane, X0, Y0, I, J, Dir, K, Sign, SubX, SubY);
          if CdefAvailable then
          begin
            Sum := Sum + RCdef_Pri_Taps[(PriStr shr CoeffShift) and 1][K] *
              Constrain(Pv - X, PriStr, Damping);
            Mx := Max(Pv, Mx);
            Mn := Min(Pv, Mn);
          end;
          DirOff := -2;
          while DirOff <= 2 do
          begin
            S := CdefGetAt(Plane, X0, Y0, I, J, (Dir + DirOff) and 7, K, Sign, SubX, SubY);
            if CdefAvailable then
            begin
              Sum := Sum + RCdef_Sec_Taps[(PriStr shr CoeffShift) and 1][K] *
                Constrain(S - X, SecStr, Damping);
              Mx := Max(S, Mx);
              Mn := Min(S, Mn);
            end;
            Inc(DirOff, 4);
          end;
          Inc(Sign, 2);
        end;
      end;
      if Sum < 0 then
        SetPx(RCdef, Plane, Y0 + I, X0 + J, Clip3(Mn, Mx, X + Sar(8 + Sum - 1, 4)))
      else
        SetPx(RCdef, Plane, Y0 + I, X0 + J, Clip3(Mn, Mx, X + Sar(8 + Sum, 4)));
    end;
end;

procedure RefCdefBlock(R, C, Idx: Integer);
var
  StartY, EndY, StartX, EndX, X, Y, CoeffShift, YDir, Variance, PriStr, SecStr, Dir, VarStr,
  Damping, Mc: Integer;
  Skip: Boolean;
begin
  StartY := R * 4;
  EndY := StartY + 8;
  StartX := C * 4;
  EndX := StartX + 8;
  for Y := StartY to EndY - 1 do
    for X := StartX to EndX - 1 do
      SetPx(RCdef, 0, Y, X, Px(RF, 0, Y, X));
  if NumPlanes(RP) > 1 then
  begin
    StartY := StartY shr RP.SubY;
    EndY := EndY shr RP.SubY;
    StartX := StartX shr RP.SubX;
    EndX := EndX shr RP.SubX;
    for Y := StartY to EndY - 1 do
      for X := StartX to EndX - 1 do
      begin
        SetPx(RCdef, 1, Y, X, Px(RF, 1, Y, X));
        SetPx(RCdef, 2, Y, X, Px(RF, 2, Y, X));
      end;
  end;
  if Idx = -1 then Exit;
  CoeffShift := RP.BitDepth - 8;
  Mc := RP.MiCols;
  Skip := (RP.Skips[R * Mc + C] <> 0) and (RP.Skips[(R + 1) * Mc + C] <> 0) and
    (RP.Skips[R * Mc + C + 1] <> 0) and (RP.Skips[(R + 1) * Mc + C + 1] <> 0);
  if not Skip then
  begin
    RefCdefDirection(R, C, YDir, Variance);
    PriStr := RP.CdefYPriStrength[Idx] shl CoeffShift;
    SecStr := RP.CdefYSecStrength[Idx] shl CoeffShift;
    if PriStr = 0 then Dir := 0 else Dir := YDir;
    if (Variance shr 6) <> 0 then VarStr := Min(FloorLog2(Variance shr 6), 12) else VarStr := 0;
    if Variance <> 0 then PriStr := (PriStr * (4 + VarStr) + 8) shr 4 else PriStr := 0;
    Damping := RP.CdefDamping + CoeffShift;
    RefCdefFilter(0, R, C, PriStr, SecStr, Damping, Dir);
    if NumPlanes(RP) = 1 then Exit;
    PriStr := RP.CdefUvPriStrength[Idx] shl CoeffShift;
    SecStr := RP.CdefUvSecStrength[Idx] shl CoeffShift;
    if PriStr = 0 then Dir := 0 else Dir := RCdef_Uv_Dir[RP.SubX][RP.SubY][YDir];
    Damping := RP.CdefDamping + CoeffShift - 1;
    RefCdefFilter(1, R, C, PriStr, SecStr, Damping, Dir);
    RefCdefFilter(2, R, C, PriStr, SecStr, Damping, Dir);
  end;
end;

procedure RefCdef;
var
  R, C: Integer;
begin
  DeepCopy(RF, RCdef);
  R := 0;
  while R < RP.MiRows do
  begin
    C := 0;
    while C < RP.MiCols do
    begin
      RefCdefBlock(R, C, RP.CdefIdx[(R shr 4) * RP.CdefCols + (C shr 4)]);
      Inc(C, 2);
    end;
    Inc(R, 2);
  end;
end;

(* ====================================================================== *)
(* reference 7.16 upscaling (literal)                                     *)

const
  RUpscale_Filter: array[0..63, 0..7] of Integer = (
    (0, 0, 0, 128, 0, 0, 0, 0), (0, 0, -1, 128, 2, -1, 0, 0),
    (0, 1, -3, 127, 4, -2, 1, 0), (0, 1, -4, 127, 6, -3, 1, 0),
    (0, 2, -6, 126, 8, -3, 1, 0), (0, 2, -7, 125, 11, -4, 1, 0),
    (-1, 2, -8, 125, 13, -5, 2, 0), (-1, 3, -9, 124, 15, -6, 2, 0),
    (-1, 3, -10, 123, 18, -6, 2, -1), (-1, 3, -11, 122, 20, -7, 3, -1),
    (-1, 4, -12, 121, 22, -8, 3, -1), (-1, 4, -13, 120, 25, -9, 3, -1),
    (-1, 4, -14, 118, 28, -9, 3, -1), (-1, 4, -15, 117, 30, -10, 4, -1),
    (-1, 5, -16, 116, 32, -11, 4, -1), (-1, 5, -16, 114, 35, -12, 4, -1),
    (-1, 5, -17, 112, 38, -12, 4, -1), (-1, 5, -18, 111, 40, -13, 5, -1),
    (-1, 5, -18, 109, 43, -14, 5, -1), (-1, 6, -19, 107, 45, -14, 5, -1),
    (-1, 6, -19, 105, 48, -15, 5, -1), (-1, 6, -19, 103, 51, -16, 5, -1),
    (-1, 6, -20, 101, 53, -16, 6, -1), (-1, 6, -20, 99, 56, -17, 6, -1),
    (-1, 6, -20, 97, 58, -17, 6, -1), (-1, 6, -20, 95, 61, -18, 6, -1),
    (-2, 7, -20, 93, 64, -18, 6, -2), (-2, 7, -20, 91, 66, -19, 6, -1),
    (-2, 7, -20, 88, 69, -19, 6, -1), (-2, 7, -20, 86, 71, -19, 6, -1),
    (-2, 7, -20, 84, 74, -20, 7, -2), (-2, 7, -20, 81, 76, -20, 7, -1),
    (-2, 7, -20, 79, 79, -20, 7, -2), (-1, 7, -20, 76, 81, -20, 7, -2),
    (-2, 7, -20, 74, 84, -20, 7, -2), (-1, 6, -19, 71, 86, -20, 7, -2),
    (-1, 6, -19, 69, 88, -20, 7, -2), (-1, 6, -19, 66, 91, -20, 7, -2),
    (-2, 6, -18, 64, 93, -20, 7, -2), (-1, 6, -18, 61, 95, -20, 6, -1),
    (-1, 6, -17, 58, 97, -20, 6, -1), (-1, 6, -17, 56, 99, -20, 6, -1),
    (-1, 6, -16, 53, 101, -20, 6, -1), (-1, 5, -16, 51, 103, -19, 6, -1),
    (-1, 5, -15, 48, 105, -19, 6, -1), (-1, 5, -14, 45, 107, -19, 6, -1),
    (-1, 5, -14, 43, 109, -18, 5, -1), (-1, 5, -13, 40, 111, -18, 5, -1),
    (-1, 4, -12, 38, 112, -17, 5, -1), (-1, 4, -12, 35, 114, -16, 5, -1),
    (-1, 4, -11, 32, 116, -16, 5, -1), (-1, 4, -10, 30, 117, -15, 4, -1),
    (-1, 3, -9, 28, 118, -14, 4, -1), (-1, 3, -9, 25, 120, -13, 4, -1),
    (-1, 3, -8, 22, 121, -12, 4, -1), (-1, 3, -7, 20, 122, -11, 3, -1),
    (-1, 2, -6, 18, 123, -10, 3, -1), (0, 2, -6, 15, 124, -9, 3, -1),
    (0, 2, -5, 13, 125, -8, 2, -1), (0, 1, -4, 11, 125, -7, 2, 0),
    (0, 1, -3, 8, 126, -6, 2, 0), (0, 1, -3, 6, 127, -4, 1, 0),
    (0, 1, -2, 4, 127, -3, 1, 0), (0, 0, -1, 2, 128, -1, 0, 0));

procedure RefUpscale(const Frame: TAv1Image; var Outp: TAv1Image);
var
  Plane, SubX, SubY, DownW, UpW, PlaneH, StepX, Err, InitialSubpelX, MiW, MinX, MaxX: Integer;
  X, Y, K, SrcX, SrcXPx, SrcXSubpel, Sum, SampleX: Integer;
begin
  Outp := Frame;
  for Plane := 0 to 2 do
    Av1InitPlane(Outp.Planes[Plane], 0, 0);
  for Plane := 0 to NumPlanes(RP) - 1 do
  begin
    if Plane > 0 then
    begin
      SubX := RP.SubX; SubY := RP.SubY;
    end
    else
    begin
      SubX := 0; SubY := 0;
    end;
    DownW := Round2(RP.FrameWidth, SubX);
    UpW := Round2(RP.UpscaledWidth, SubX);
    PlaneH := Round2(RP.FrameHeight, SubY);
    Av1InitPlane(Outp.Planes[Plane], UpW, PlaneH);
    StepX := ((DownW shl 14) + (UpW div 2)) div UpW;
    Err := (UpW * StepX) - (DownW shl 14);
    InitialSubpelX := (-((UpW - DownW) shl (14 - 1)) + UpW div 2) div UpW +
      (1 shl (8 - 1)) - Err div 2;
    InitialSubpelX := InitialSubpelX and ((1 shl 14) - 1);
    MiW := RP.MiCols shr SubX;
    MinX := 0;
    MaxX := MiW * 4 - 1;
    for Y := 0 to PlaneH - 1 do
      for X := 0 to UpW - 1 do
      begin
        SrcX := -(1 shl 14) + InitialSubpelX + X * StepX;
        SrcXPx := Sar(SrcX, 14);
        SrcXSubpel := (SrcX and ((1 shl 14) - 1)) shr 8;
        Sum := 0;
        for K := 0 to 7 do
        begin
          SampleX := Clip3(MinX, MaxX, SrcXPx + (K - 3));
          Sum := Sum + Px(Frame, Plane, Y, SampleX) * RUpscale_Filter[SrcXSubpel][K];
        end;
        SetPx(Outp, Plane, Y, X, Clip3(0, (1 shl RP.BitDepth) - 1, Round2(Sum, 7)));
      end;
  end;
end;

(* ====================================================================== *)
(* reference 7.17 loop restoration (literal)                              *)

const
  RSgr_Params: array[0..15, 0..3] of Integer = (
    (2, 12, 1, 4), (2, 15, 1, 6), (2, 18, 1, 8), (2, 21, 1, 9),
    (2, 24, 1, 10), (2, 29, 1, 11), (2, 36, 1, 12), (2, 45, 1, 13),
    (2, 56, 1, 14), (2, 68, 1, 15), (0, 0, 1, 5), (0, 0, 1, 8),
    (0, 0, 1, 11), (0, 0, 1, 14), (2, 30, 0, 0), (2, 75, 0, 0));

var
  UpCurrR, UpCdefR, LrR: TAv1Image;
  StripeStartY, StripeEndY, PlaneEndX, PlaneEndY: Integer;

function GetSourceSample(Plane, X, Y: Integer): Integer;
begin
  X := Min(PlaneEndX, X);
  X := Max(0, X);
  Y := Min(PlaneEndY, Y);
  Y := Max(0, Y);
  if Y < StripeStartY then
  begin
    Y := Max(StripeStartY - 2, Y);
    Result := Px(UpCurrR, Plane, Y, X);
  end
  else if Y > StripeEndY then
  begin
    Y := Min(StripeEndY + 2, Y);
    Result := Px(UpCurrR, Plane, Y, X);
  end
  else
    Result := Px(UpCdefR, Plane, Y, X);
end;

type
  TGrid = array[-1..17, -1..17] of Integer;
  TFlt = array[0..3, 0..3] of Integer;

procedure RefBoxFilter(Plane, X, Y, W, H, SetI, Pass: Integer; var F: TFlt);
var
  R, Eps, N, N2E, S, I, J, Dy, Dx, A, B, Cv, D, Pv, Z, A2, OneOverN, Shift, Weight: Integer;
  B2: Int64;
  AA, BB: TGrid;
  V: Integer;
begin
  R := RSgr_Params[SetI][Pass * 2 + 0];
  if R = 0 then Exit;
  Eps := RSgr_Params[SetI][Pass * 2 + 1];
  N := (2 * R + 1) * (2 * R + 1);
  N2E := N * N * Eps;
  S := ((1 shl 20) + N2E div 2) div N2E;
  for I := -1 to H do
    for J := -1 to W do
    begin
      A := 0;
      B := 0;
      for Dy := -R to R do
        for Dx := -R to R do
        begin
          Cv := GetSourceSample(Plane, X + J + Dx, Y + I + Dy);
          A := A + Cv * Cv;
          B := B + Cv;
        end;
      A := Round2(A, 2 * (RP.BitDepth - 8));
      D := Round2(B, RP.BitDepth - 8);
      Pv := Max(0, A * N - D * D);
      Z := Round2L(Int64(Pv) * S, 20);
      if Z >= 255 then A2 := 256
      else if Z = 0 then A2 := 1
      else A2 := ((Z shl 8) + (Z div 2)) div (Z + 1);
      OneOverN := ((1 shl 12) + (N div 2)) div N;
      B2 := Int64((1 shl 8) - A2) * B * OneOverN;
      AA[I][J] := A2;
      BB[I][J] := Round2L(B2, 12);
    end;
  for I := 0 to H - 1 do
  begin
    Shift := 5;
    if (Pass = 0) and ((I and 1) <> 0) then Shift := 4;
    for J := 0 to W - 1 do
    begin
      A := 0;
      B := 0;
      for Dy := -1 to 1 do
        for Dx := -1 to 1 do
        begin
          if Pass = 0 then
          begin
            if ((I + Dy) and 1) <> 0 then
            begin
              if Dx = 0 then Weight := 6 else Weight := 5;
            end
            else
              Weight := 0;
          end
          else
          begin
            if (Dx = 0) or (Dy = 0) then Weight := 4 else Weight := 3;
          end;
          A := A + Weight * AA[I + Dy][J + Dx];
          B := B + Weight * BB[I + Dy][J + Dx];
        end;
      V := A * Px(UpCdefR, Plane, Y + I, X + J) + B;
      F[I][J] := Round2(V, 8 + Shift - 4);
    end;
  end;
end;

procedure RefSelfGuided(Plane, Unit_, X, Y, W, H: Integer);
var
  SetI, W0, W1, W2, R0, R1, I, J, U, V, S: Integer;
  Flt0, Flt1: TFlt;
begin
  SetI := RP.LrSgrSet[Plane][Unit_];
  RefBoxFilter(Plane, X, Y, W, H, SetI, 0, Flt0);
  RefBoxFilter(Plane, X, Y, W, H, SetI, 1, Flt1);
  W0 := RP.LrSgrXqd[Plane][Unit_ * 2];
  W1 := RP.LrSgrXqd[Plane][Unit_ * 2 + 1];
  W2 := (1 shl 7) - W0 - W1;
  R0 := RSgr_Params[SetI][0];
  R1 := RSgr_Params[SetI][2];
  for I := 0 to H - 1 do
    for J := 0 to W - 1 do
    begin
      U := Px(UpCdefR, Plane, Y + I, X + J) shl 4;
      V := W1 * U;
      if R0 <> 0 then V := V + W0 * Flt0[I][J] else V := V + W0 * U;
      if R1 <> 0 then V := V + W2 * Flt1[I][J] else V := V + W2 * U;
      S := Round2(V, 4 + 7);
      SetPx(LrR, Plane, Y + I, X + J, Clip3(0, (1 shl RP.BitDepth) - 1, S));
    end;
end;

procedure RefWiener(Plane, Unit_, X, Y, W, H: Integer);
var
  Round0, Round1, I, C, R, T, S, V, Offset, Limit: Integer;
  VF, HF: array[0..6] of Integer;
  Inter: array[0..9, 0..3] of Integer;
begin
  Round0 := 3;
  Round1 := 11;
  if RP.BitDepth = 12 then
  begin
    Round0 := Round0 + 2;
    Round1 := Round1 - 2;
  end;
  VF[3] := 128;
  HF[3] := 128;
  for I := 0 to 2 do
  begin
    C := RP.LrWiener[Plane][(Unit_ * 2 + 0) * 3 + I];
    VF[I] := C; VF[6 - I] := C; VF[3] := VF[3] - 2 * C;
    C := RP.LrWiener[Plane][(Unit_ * 2 + 1) * 3 + I];
    HF[I] := C; HF[6 - I] := C; HF[3] := HF[3] - 2 * C;
  end;
  Offset := 1 shl (RP.BitDepth + 7 - Round0 - 1);
  Limit := (1 shl (RP.BitDepth + 1 + 7 - Round0)) - 1;
  for R := 0 to H + 5 do
    for C := 0 to W - 1 do
    begin
      S := 0;
      for T := 0 to 6 do
        S := S + HF[T] * GetSourceSample(Plane, X + C + T - 3, Y + R - 3);
      V := Round2(S, Round0);
      Inter[R][C] := Clip3(-Offset, Limit - Offset, V);
    end;
  for R := 0 to H - 1 do
    for C := 0 to W - 1 do
    begin
      S := 0;
      for T := 0 to 6 do
        S := S + VF[T] * Inter[R + T][C];
      V := Round2(S, Round1);
      SetPx(LrR, Plane, Y + R, X + C, Clip3(0, (1 shl RP.BitDepth) - 1, V));
    end;
end;

procedure RefLoopRestoreBlock(Plane, Row, Col: Integer);
var
  LumaY, StripeNum, SubX, SubY, UnitSize, UnitRows, UnitCols, UnitRow, UnitCol, X, Y, W, H,
  RType, Unit_: Integer;
begin
  LumaY := Row * 4;
  StripeNum := (LumaY + 8) div 64;
  if Plane = 0 then
  begin
    SubX := 0; SubY := 0;
  end
  else
  begin
    SubX := RP.SubX; SubY := RP.SubY;
  end;
  StripeStartY := Sar(-8 + StripeNum * 64, SubY);
  StripeEndY := StripeStartY + (64 shr SubY) - 1;
  UnitSize := RP.LoopRestorationSize[Plane];
  UnitRows := Av1CountUnitsInFrame(UnitSize, Round2(RP.FrameHeight, SubY));
  UnitCols := Av1CountUnitsInFrame(UnitSize, Round2(RP.UpscaledWidth, SubX));
  UnitRow := Min(UnitRows - 1, ((Row * 4 + 8) shr SubY) div UnitSize);
  UnitCol := Min(UnitCols - 1, ((Col * 4) shr SubX) div UnitSize);
  PlaneEndX := Round2(RP.UpscaledWidth, SubX) - 1;
  PlaneEndY := Round2(RP.FrameHeight, SubY) - 1;
  X := (Col * 4) shr SubX;
  Y := (Row * 4) shr SubY;
  W := Min(4 shr SubX, PlaneEndX - X + 1);
  H := Min(4 shr SubY, PlaneEndY - Y + 1);
  Unit_ := UnitRow * UnitCols + UnitCol;
  RType := RP.LrType[Plane][Unit_];
  if RType = AV1_RESTORE_WIENER then
    RefWiener(Plane, Unit_, X, Y, W, H)
  else if RType = AV1_RESTORE_SGRPROJ then
    RefSelfGuided(Plane, Unit_, X, Y, W, H);
end;

procedure RefLoopRestore;
var
  X, Y, Plane: Integer;
  Uses_: Boolean;
begin
  DeepCopy(UpCdefR, LrR);
  Uses_ := False;
  for Plane := 0 to NumPlanes(RP) - 1 do
    if RP.FrameRestorationType[Plane] <> AV1_RESTORE_NONE then Uses_ := True;
  if not Uses_ then Exit;
  Y := 0;
  while Y < RP.FrameHeight do
  begin
    X := 0;
    while X < RP.UpscaledWidth do
    begin
      for Plane := 0 to NumPlanes(RP) - 1 do
        if RP.FrameRestorationType[Plane] <> AV1_RESTORE_NONE then
          RefLoopRestoreBlock(Plane, Y shr 2, X shr 2);
      Inc(X, 4);
    end;
    Inc(Y, 4);
  end;
end;

(* ====================================================================== *)
(* reference 7.18.3 film grain (literal, full noise stripes and image)    *)

const
  Gaussian_Sequence: array[0..2047] of SmallInt = (
    56, 568, -180, 172, 124, -84, 172, -64, -900, 24, 820, 224, 1248, 996, 272, -8,
    -916, -388, -732, -104, -188, 800, 112, -652, -320, -376, 140, -252, 492, -168, 44, -788,
    588, -584, 500, -228, 12, 680, 272, -476, 972, -100, 652, 368, 432, -196, -720, -192,
    1000, -332, 652, -136, -552, -604, -4, 192, -220, -136, 1000, -52, 372, -96, -624, 124,
    -24, 396, 540, -12, -104, 640, 464, 244, -208, -84, 368, -528, -740, 248, -968, -848,
    608, 376, -60, -292, -40, -156, 252, -292, 248, 224, -280, 400, -244, 244, -60, 76,
    -80, 212, 532, 340, 128, -36, 824, -352, -60, -264, -96, -612, 416, -704, 220, -204,
    640, -160, 1220, -408, 900, 336, 20, -336, -96, -792, 304, 48, -28, -1232, -1172, -448,
    104, -292, -520, 244, 60, -948, 0, -708, 268, 108, 356, -548, 488, -344, -136, 488,
    -196, -224, 656, -236, -1128, 60, 4, 140, 276, -676, -376, 168, -108, 464, 8, 564,
    64, 240, 308, -300, -400, -456, -136, 56, 120, -408, -116, 436, 504, -232, 328, 844,
    -164, -84, 784, -168, 232, -224, 348, -376, 128, 568, 96, -1244, -288, 276, 848, 832,
    -360, 656, 464, -384, -332, -356, 728, -388, 160, -192, 468, 296, 224, 140, -776, -100,
    280, 4, 196, 44, -36, -648, 932, 16, 1428, 28, 528, 808, 772, 20, 268, 88,
    -332, -284, 124, -384, -448, 208, -228, -1044, -328, 660, 380, -148, -300, 588, 240, 540,
    28, 136, -88, -436, 256, 296, -1000, 1400, 0, -48, 1056, -136, 264, -528, -1108, 632,
    -484, -592, -344, 796, 124, -668, -768, 388, 1296, -232, -188, -200, -288, -4, 308, 100,
    -168, 256, -500, 204, -508, 648, -136, 372, -272, -120, -1004, -552, -548, -384, 548, -296,
    428, -108, -8, -912, -324, -224, -88, -112, -220, -100, 996, -796, 548, 360, -216, 180,
    428, -200, -212, 148, 96, 148, 284, 216, -412, -320, 120, -300, -384, -604, -572, -332,
    -8, -180, -176, 696, 116, -88, 628, 76, 44, -516, 240, -208, -40, 100, -592, 344,
    -308, -452, -228, 20, 916, -1752, -136, -340, -804, 140, 40, 512, 340, 248, 184, -492,
    896, -156, 932, -628, 328, -688, -448, -616, -752, -100, 560, -1020, 180, -800, -64, 76,
    576, 1068, 396, 660, 552, -108, -28, 320, -628, 312, -92, -92, -472, 268, 16, 560,
    516, -672, -52, 492, -100, 260, 384, 284, 292, 304, -148, 88, -152, 1012, 1064, -228,
    164, -376, -684, 592, -392, 156, 196, -524, -64, -884, 160, -176, 636, 648, 404, -396,
    -436, 864, 424, -728, 988, -604, 904, -592, 296, -224, 536, -176, -920, 436, -48, 1176,
    -884, 416, -776, -824, -884, 524, -548, -564, -68, -164, -96, 692, 364, -692, -1012, -68,
    260, -480, 876, -1116, 452, -332, -352, 892, -1088, 1220, -676, 12, -292, 244, 496, 372,
    -32, 280, 200, 112, -440, -96, 24, -644, -184, 56, -432, 224, -980, 272, -260, 144,
    -436, 420, 356, 364, -528, 76, 172, -744, -368, 404, -752, -416, 684, -688, 72, 540,
    416, 92, 444, 480, -72, -1416, 164, -1172, -68, 24, 424, 264, 1040, 128, -912, -524,
    -356, 64, 876, -12, 4, -88, 532, 272, -524, 320, 276, -508, 940, 24, -400, -120,
    756, 60, 236, -412, 100, 376, -484, 400, -100, -740, -108, -260, 328, -268, 224, -200,
    -416, 184, -604, -564, -20, 296, 60, 892, -888, 60, 164, 68, -760, 216, -296, 904,
    -336, -28, 404, -356, -568, -208, -1480, -512, 296, 328, -360, -164, -1560, -776, 1156, -428,
    164, -504, -112, 120, -216, -148, -264, 308, 32, 64, -72, 72, 116, 176, -64, -272,
    460, -536, -784, -280, 348, 108, -752, -132, 524, -540, -776, 116, -296, -1196, -288, -560,
    1040, -472, 116, -848, -1116, 116, 636, 696, 284, -176, 1016, 204, -864, -648, -248, 356,
    972, -584, -204, 264, 880, 528, -24, -184, 116, 448, -144, 828, 524, 212, -212, 52,
    12, 200, 268, -488, -404, -880, 824, -672, -40, 908, -248, 500, 716, -576, 492, -576,
    16, 720, -108, 384, 124, 344, 280, 576, -500, 252, 104, -308, 196, -188, -8, 1268,
    296, 1032, -1196, 436, 316, 372, -432, -200, -660, 704, -224, 596, -132, 268, 32, -452,
    884, 104, -1008, 424, -1348, -280, 4, -1168, 368, 476, 696, 300, -8, 24, 180, -592,
    -196, 388, 304, 500, 724, -160, 244, -84, 272, -256, -420, 320, 208, -144, -156, 156,
    364, 452, 28, 540, 316, 220, -644, -248, 464, 72, 360, 32, -388, 496, -680, -48,
    208, -116, -408, 60, -604, -392, 548, -840, 784, -460, 656, -544, -388, -264, 908, -800,
    -628, -612, -568, 572, -220, 164, 288, -16, -308, 308, -112, -636, -760, 280, -668, 432,
    364, 240, -196, 604, 340, 384, 196, 592, -44, -500, 432, -580, -132, 636, -76, 392,
    4, -412, 540, 508, 328, -356, -36, 16, -220, -64, -248, -60, 24, -192, 368, 1040,
    92, -24, -1044, -32, 40, 104, 148, 192, -136, -520, 56, -816, -224, 732, 392, 356,
    212, -80, -424, -1008, -324, 588, -1496, 576, 460, -816, -848, 56, -580, -92, -1372, -112,
    -496, 200, 364, 52, -140, 48, -48, -60, 84, 72, 40, 132, -356, -268, -104, -284,
    -404, 732, -520, 164, -304, -540, 120, 328, -76, -460, 756, 388, 588, 236, -436, -72,
    -176, -404, -316, -148, 716, -604, 404, -72, -88, -888, -68, 944, 88, -220, -344, 960,
    472, 460, -232, 704, 120, 832, -228, 692, -508, 132, -476, 844, -748, -364, -44, 1116,
    -1104, -1056, 76, 428, 552, -692, 60, 356, 96, -384, -188, -612, -576, 736, 508, 892,
    352, -1132, 504, -24, -352, 324, 332, -600, -312, 292, 508, -144, -8, 484, 48, 284,
    -260, -240, 256, -100, -292, -204, -44, 472, -204, 908, -188, -1000, -256, 92, 1164, -392,
    564, 356, 652, -28, -884, 256, 484, -192, 760, -176, 376, -524, -452, -436, 860, -736,
    212, 124, 504, -476, 468, 76, -472, 552, -692, -944, -620, 740, -240, 400, 132, 20,
    192, -196, 264, -668, -1012, -60, 296, -316, -828, 76, -156, 284, -768, -448, -832, 148,
    248, 652, 616, 1236, 288, -328, -400, -124, 588, 220, 520, -696, 1032, 768, -740, -92,
    -272, 296, 448, -464, 412, -200, 392, 440, -200, 264, -152, -260, 320, 1032, 216, 320,
    -8, -64, 156, -1016, 1084, 1172, 536, 484, -432, 132, 372, -52, -256, 84, 116, -352,
    48, 116, 304, -384, 412, 924, -300, 528, 628, 180, 648, 44, -980, -220, 1320, 48,
    332, 748, 524, -268, -720, 540, -276, 564, -344, -208, -196, 436, 896, 88, -392, 132,
    80, -964, -288, 568, 56, -48, -456, 888, 8, 552, -156, -292, 948, 288, 128, -716,
    -292, 1192, -152, 876, 352, -600, -260, -812, -468, -28, -120, -32, -44, 1284, 496, 192,
    464, 312, -76, -516, -380, -456, -1012, -48, 308, -156, 36, 492, -156, -808, 188, 1652,
    68, -120, -116, 316, 160, -140, 352, 808, -416, 592, 316, -480, 56, 528, -204, -568,
    372, -232, 752, -344, 744, -4, 324, -416, -600, 768, 268, -248, -88, -132, -420, -432,
    80, -288, 404, -316, -1216, -588, 520, -108, 92, -320, 368, -480, -216, -92, 1688, -300,
    180, 1020, -176, 820, -68, -228, -260, 436, -904, 20, 40, -508, 440, -736, 312, 332,
    204, 760, -372, 728, 96, -20, -632, -520, -560, 336, 1076, -64, -532, 776, 584, 192,
    396, -728, -520, 276, -188, 80, -52, -612, -252, -48, 648, 212, -688, 228, -52, -260,
    428, -412, -272, -404, 180, 816, -796, 48, 152, 484, -88, -216, 988, 696, 188, -528,
    648, -116, -180, 316, 476, 12, -564, 96, 476, -252, -364, -376, -392, 556, -256, -576,
    260, -352, 120, -16, -136, -260, -492, 72, 556, 660, 580, 616, 772, 436, 424, -32,
    -324, -1268, 416, -324, -80, 920, 160, 228, 724, 32, -516, 64, 384, 68, -128, 136,
    240, 248, -204, -68, 252, -932, -120, -480, -628, -84, 192, 852, -404, -288, -132, 204,
    100, 168, -68, -196, -868, 460, 1080, 380, -80, 244, 0, 484, -888, 64, 184, 352,
    600, 460, 164, 604, -196, 320, -64, 588, -184, 228, 12, 372, 48, -848, -344, 224,
    208, -200, 484, 128, -20, 272, -468, -840, 384, 256, -720, -520, -464, -580, 112, -120,
    644, -356, -208, -608, -528, 704, 560, -424, 392, 828, 40, 84, 200, -152, 0, -144,
    584, 280, -120, 80, -556, -972, -196, -472, 724, 80, 168, -32, 88, 160, -688, 0,
    160, 356, 372, -776, 740, -128, 676, -248, -480, 4, -364, 96, 544, 232, -1032, 956,
    236, 356, 20, -40, 300, 24, -676, -596, 132, 1120, -104, 532, -1096, 568, 648, 444,
    508, 380, 188, -376, -604, 1488, 424, 24, 756, -220, -192, 716, 120, 920, 688, 168,
    44, -460, 568, 284, 1144, 1160, 600, 424, 888, 656, -356, -320, 220, 316, -176, -724,
    -188, -816, -628, -348, -228, -380, 1012, -452, -660, 736, 928, 404, -696, -72, -268, -892,
    128, 184, -344, -780, 360, 336, 400, 344, 428, 548, -112, 136, -228, -216, -820, -516,
    340, 92, -136, 116, -300, 376, -244, 100, -316, -520, -284, -12, 824, 164, -548, -180,
    -128, 116, -924, -828, 268, -368, -580, 620, 192, 160, 0, -1676, 1068, 424, -56, -360,
    468, -156, 720, 288, -528, 556, -364, 548, -148, 504, 316, 152, -648, -620, -684, -24,
    -376, -384, -108, -920, -1032, 768, 180, -264, -508, -1268, -260, -60, 300, -240, 988, 724,
    -376, -576, -212, -736, 556, 192, 1092, -620, -880, 376, -56, -4, -216, -32, 836, 268,
    396, 1332, 864, -600, 100, 56, -412, -92, 356, 180, 884, -468, -436, 292, -388, -804,
    -704, -840, 368, -348, 140, -724, 1536, 940, 372, 112, -372, 436, -480, 1136, 296, -32,
    -228, 132, -48, -220, 868, -1016, -60, -1044, -464, 328, 916, 244, 12, -736, -296, 360,
    468, -376, -108, -92, 788, 368, -56, 544, 400, -672, -420, 728, 16, 320, 44, -284,
    -380, -796, 488, 132, 204, -596, -372, 88, -152, -908, -636, -572, -624, -116, -692, -200,
    -56, 276, -88, 484, -324, 948, 864, 1000, -456, -184, -276, 292, -296, 156, 676, 320,
    160, 908, -84, -1236, -288, -116, 260, -372, -644, 732, -756, -96, 84, 344, -520, 348,
    -688, 240, -84, 216, -1044, -136, -676, -396, -1500, 960, -40, 176, 168, 1516, 420, -504,
    -344, -364, -360, 1216, -940, -380, -212, 252, -660, -708, 484, -444, -152, 928, -120, 1112,
    476, -260, 560, -148, -344, 108, -196, 228, -288, 504, 560, -328, -88, 288, -1008, 460,
    -228, 468, -836, -196, 76, 388, 232, 412, -1168, -716, -644, 756, -172, -356, -504, 116,
    432, 528, 48, 476, -168, -608, 448, 160, -532, -272, 28, -676, -12, 828, 980, 456,
    520, 104, -104, 256, -344, -4, -28, -368, -52, -524, -572, -556, -200, 768, 1124, -208,
    -512, 176, 232, 248, -148, -888, 604, -600, -304, 804, -156, -212, 488, -192, -804, -256,
    368, -360, -916, -328, 228, -240, -448, -472, 856, -556, -364, 572, -12, -156, -368, -340,
    432, 252, -752, -152, 288, 268, -580, -848, -592, 108, -76, 244, 312, -716, 592, -80,
    436, 360, 4, -248, 160, 516, 584, 732, 44, -468, -280, -292, -156, -588, 28, 308,
    912, 24, 124, 156, 180, -252, 944, -924, -772, -520, -428, -624, 300, -212, -1144, 32,
    -724, 800, -1128, -212, -1288, -848, 180, -416, 440, 192, -576, -792, -76, -1080, 80, -532,
    -352, -132, 380, -820, 148, 1112, 128, 164, 456, 700, -924, 144, -668, -384, 648, -832,
    508, 552, -52, -100, -656, 208, -568, 748, -88, 680, 232, 300, 192, -408, -1012, -152,
    -252, -268, 272, -876, -664, -648, -332, -136, 16, 12, 1152, -28, 332, -536, 320, -672,
    -460, -316, 532, -260, 228, -40, 1052, -816, 180, 88, -496, -556, -672, -368, 428, 92,
    356, 404, -408, 252, 196, -176, -556, 792, 268, 32, 372, 40, 96, -332, 328, 120,
    372, -900, -40, 472, -264, -592, 952, 128, 656, 112, 664, -232, 420, 4, -344, -464,
    556, 244, -416, -32, 252, 0, -412, 188, -696, 508, -476, 324, -1096, 656, -312, 560,
    264, -136, 304, 160, -64, -580, 248, 336, -720, 560, -348, -288, -276, -196, -500, 852,
    -544, -236, -1128, -992, -776, 116, 56, 52, 860, 884, 212, -12, 168, 1020, 512, -552,
    924, -148, 716, 188, 164, -340, -520, -184, 880, -152, -680, -208, -1156, -300, -528, -472,
    364, 100, -744, -1056, -32, 540, 280, 144, -676, -32, -232, -280, -224, 96, 568, -76,
    172, 148, 148, 104, 32, -296, -32, 788, -80, 32, -16, 280, 288, 944, 428, -484
  );

var
  RandomRegister: Integer;

function GetRandomNumber(Bits: Integer): Integer;
var
  R, Bit: Integer;
begin
  R := RandomRegister;
  Bit := ((R shr 0) xor (R shr 1) xor (R shr 3) xor (R shr 12)) and 1;
  R := (R shr 1) or (Bit shl 15);
  Result := (R shr (16 - Bits)) and ((1 shl Bits) - 1);
  RandomRegister := R;
end;

type
  TNoise = array of array of array of Integer;   (* [plane][y][x] *)

procedure RefFilmGrain(var Img: TAv1Image);
var
  FG: TAv1FilmGrainParams;
  LumaGrain: array[0..72, 0..81] of Integer;
  CbGrain, CrGrain: array[0..72, 0..81] of Integer;
  ScalingLut: array[0..2, 0..255] of Integer;
  BitDepth, GrainCenter, GrainMin, GrainMax, Shift, X, Y, G, S, Pos, DeltaRow, DeltaCol, C: Integer;
  ChromaW, ChromaH, S0, S1, C0, C1, Luma, LumaX, LumaY, I, J, Plane, NumPoints: Integer;
  DeltaY, DeltaX, Delta, V, W, H, SubX, SubY, LumaNum, Rand, OffsetX, OffsetY: Integer;
  PlaneSubX, PlaneSubY, PlaneOffsetX, PlaneOffsetY, Old, MinValue, MaxLuma, MaxChroma: Integer;
  ScalingShift, LumaNextX, AverageLuma, Orig, Merged, Combined, Noise: Integer;
  NoiseStripe: array of TNoise;
  NoiseImage: TNoise;
  Np: Integer;

  function GetX(Pl, Idx: Integer): Integer;
  begin
    if (Pl = 0) or FG.ChromaScalingFromLuma then GetX := FG.PointYValue[Idx]
    else if Pl = 1 then GetX := FG.PointCbValue[Idx]
    else GetX := FG.PointCrValue[Idx];
  end;

  function GetY(Pl, Idx: Integer): Integer;
  begin
    if (Pl = 0) or FG.ChromaScalingFromLuma then GetY := FG.PointYScaling[Idx]
    else if Pl = 1 then GetY := FG.PointCbScaling[Idx]
    else GetY := FG.PointCrScaling[Idx];
  end;

  function ScaleLut(Pl, Index: Integer): Integer;
  var
    Sh, Xx, Rem, St, En: Integer;
  begin
    Sh := BitDepth - 8;
    Xx := Index shr Sh;
    Rem := Index - (Xx shl Sh);
    if (BitDepth = 8) or (Xx = 255) then
      ScaleLut := ScalingLut[Pl][Xx]
    else
    begin
      St := ScalingLut[Pl][Xx];
      En := ScalingLut[Pl][Xx + 1];
      ScaleLut := St + Round2((En - St) * Rem, Sh);
    end;
  end;

begin
  FG := RP.FilmGrain;
  if not FG.ApplyGrain then Exit;
  BitDepth := RP.BitDepth;
  W := Img.Width;
  H := Img.Height;
  SubX := RP.SubX;
  SubY := RP.SubY;
  Np := NumPlanes(RP);
  RandomRegister := FG.GrainSeed;
  GrainCenter := 128 shl (BitDepth - 8);
  GrainMin := -GrainCenter;
  GrainMax := (256 shl (BitDepth - 8)) - 1 - GrainCenter;
  Shift := 12 - BitDepth + FG.GrainScaleShift;
  for Y := 0 to 72 do
    for X := 0 to 81 do
    begin
      if FG.NumYPoints > 0 then G := Gaussian_Sequence[GetRandomNumber(11)] else G := 0;
      LumaGrain[Y][X] := Round2(G, Shift);
    end;
  Shift := FG.ArCoeffShiftMinus6 + 6;
  for Y := 3 to 72 do
    for X := 3 to 82 - 3 - 1 do
    begin
      S := 0;
      Pos := 0;
      for DeltaRow := -FG.ArCoeffLag to 0 do
      begin
        for DeltaCol := -FG.ArCoeffLag to FG.ArCoeffLag do
        begin
          if (DeltaRow = 0) and (DeltaCol = 0) then Break;
          C := FG.ArCoeffsYPlus128[Pos] - 128;
          S := S + LumaGrain[Y + DeltaRow][X + DeltaCol] * C;
          Inc(Pos);
        end;
      end;
      LumaGrain[Y][X] := Clip3(GrainMin, GrainMax, LumaGrain[Y][X] + Round2(S, Shift));
    end;
  if not RP.Mono then
  begin
    if SubX <> 0 then ChromaW := 44 else ChromaW := 82;
    if SubY <> 0 then ChromaH := 38 else ChromaH := 73;
    Shift := 12 - BitDepth + FG.GrainScaleShift;
    RandomRegister := FG.GrainSeed xor $B524;
    for Y := 0 to ChromaH - 1 do
      for X := 0 to ChromaW - 1 do
      begin
        if (FG.NumCbPoints > 0) or FG.ChromaScalingFromLuma then
          G := Gaussian_Sequence[GetRandomNumber(11)]
        else
          G := 0;
        CbGrain[Y][X] := Round2(G, Shift);
      end;
    RandomRegister := FG.GrainSeed xor $49D8;
    for Y := 0 to ChromaH - 1 do
      for X := 0 to ChromaW - 1 do
      begin
        if (FG.NumCrPoints > 0) or FG.ChromaScalingFromLuma then
          G := Gaussian_Sequence[GetRandomNumber(11)]
        else
          G := 0;
        CrGrain[Y][X] := Round2(G, Shift);
      end;
    Shift := FG.ArCoeffShiftMinus6 + 6;
    for Y := 3 to ChromaH - 1 do
      for X := 3 to ChromaW - 3 - 1 do
      begin
        S0 := 0;
        S1 := 0;
        Pos := 0;
        for DeltaRow := -FG.ArCoeffLag to 0 do
        begin
          for DeltaCol := -FG.ArCoeffLag to FG.ArCoeffLag do
          begin
            C0 := FG.ArCoeffsCbPlus128[Pos] - 128;
            C1 := FG.ArCoeffsCrPlus128[Pos] - 128;
            if (DeltaRow = 0) and (DeltaCol = 0) then
            begin
              if FG.NumYPoints > 0 then
              begin
                Luma := 0;
                LumaX := ((X - 3) shl SubX) + 3;
                LumaY := ((Y - 3) shl SubY) + 3;
                for I := 0 to SubY do
                  for J := 0 to SubX do
                    Luma := Luma + LumaGrain[LumaY + I][LumaX + J];
                Luma := Round2(Luma, SubX + SubY);
                S0 := S0 + Luma * C0;
                S1 := S1 + Luma * C1;
              end;
              Break;
            end;
            S0 := S0 + CbGrain[Y + DeltaRow][X + DeltaCol] * C0;
            S1 := S1 + CrGrain[Y + DeltaRow][X + DeltaCol] * C1;
            Inc(Pos);
          end;
        end;
        CbGrain[Y][X] := Clip3(GrainMin, GrainMax, CbGrain[Y][X] + Round2(S0, Shift));
        CrGrain[Y][X] := Clip3(GrainMin, GrainMax, CrGrain[Y][X] + Round2(S1, Shift));
      end;
  end;
  for Plane := 0 to Np - 1 do
  begin
    if (Plane = 0) or FG.ChromaScalingFromLuma then NumPoints := FG.NumYPoints
    else if Plane = 1 then NumPoints := FG.NumCbPoints
    else NumPoints := FG.NumCrPoints;
    if NumPoints = 0 then
    begin
      for X := 0 to 255 do ScalingLut[Plane][X] := 0;
    end
    else
    begin
      for X := 0 to GetX(Plane, 0) - 1 do ScalingLut[Plane][X] := GetY(Plane, 0);
      for I := 0 to NumPoints - 2 do
      begin
        DeltaY := GetY(Plane, I + 1) - GetY(Plane, I);
        DeltaX := GetX(Plane, I + 1) - GetX(Plane, I);
        Delta := DeltaY * ((65536 + (DeltaX shr 1)) div DeltaX);
        for X := 0 to DeltaX - 1 do
        begin
          V := GetY(Plane, I) + Sar(X * Delta + 32768, 16);
          ScalingLut[Plane][GetX(Plane, I) + X] := V;
        end;
      end;
      for X := GetX(Plane, NumPoints - 1) to 255 do
        ScalingLut[Plane][X] := GetY(Plane, NumPoints - 1);
    end;
  end;
  (* noise stripes *)
  SetLength(NoiseStripe, (H + 1) div 2 div 16 + 2);
  LumaNum := 0;
  Y := 0;
  while Y < (H + 1) div 2 do
  begin
    SetLength(NoiseStripe[LumaNum], 3, 34, W + 80);
    RandomRegister := FG.GrainSeed;
    RandomRegister := RandomRegister xor (((LumaNum * 37 + 178) and 255) shl 8);
    RandomRegister := RandomRegister xor ((LumaNum * 173 + 105) and 255);
    X := 0;
    while X < (W + 1) div 2 do
    begin
      Rand := GetRandomNumber(8);
      OffsetX := Rand shr 4;
      OffsetY := Rand and 15;
      for Plane := 0 to Np - 1 do
      begin
        if Plane > 0 then PlaneSubX := SubX else PlaneSubX := 0;
        if Plane > 0 then PlaneSubY := SubY else PlaneSubY := 0;
        if PlaneSubX <> 0 then PlaneOffsetX := 6 + OffsetX else PlaneOffsetX := 9 + OffsetX * 2;
        if PlaneSubY <> 0 then PlaneOffsetY := 6 + OffsetY else PlaneOffsetY := 9 + OffsetY * 2;
        for I := 0 to (34 shr PlaneSubY) - 1 do
          for J := 0 to (34 shr PlaneSubX) - 1 do
          begin
            if Plane = 0 then G := LumaGrain[PlaneOffsetY + I][PlaneOffsetX + J]
            else if Plane = 1 then G := CbGrain[PlaneOffsetY + I][PlaneOffsetX + J]
            else G := CrGrain[PlaneOffsetY + I][PlaneOffsetX + J];
            if PlaneSubX = 0 then
            begin
              if (J < 2) and FG.OverlapFlag and (X > 0) then
              begin
                Old := NoiseStripe[LumaNum][Plane][I][X * 2 + J];
                if J = 0 then G := Old * 27 + G * 17 else G := Old * 17 + G * 27;
                G := Clip3(GrainMin, GrainMax, Round2(G, 5));
              end;
              NoiseStripe[LumaNum][Plane][I][X * 2 + J] := G;
            end
            else
            begin
              if (J = 0) and FG.OverlapFlag and (X > 0) then
              begin
                Old := NoiseStripe[LumaNum][Plane][I][X + J];
                G := Old * 23 + G * 22;
                G := Clip3(GrainMin, GrainMax, Round2(G, 5));
              end;
              NoiseStripe[LumaNum][Plane][I][X + J] := G;
            end;
          end;
      end;
      Inc(X, 16);
    end;
    Inc(LumaNum);
    Inc(Y, 16);
  end;
  SetLength(NoiseImage, 3, H + 1, W + 1);
  for Plane := 0 to Np - 1 do
  begin
    if Plane > 0 then PlaneSubX := SubX else PlaneSubX := 0;
    if Plane > 0 then PlaneSubY := SubY else PlaneSubY := 0;
    for Y := 0 to ((H + PlaneSubY) shr PlaneSubY) - 1 do
    begin
      LumaNum := Y shr (5 - PlaneSubY);
      I := Y - (LumaNum shl (5 - PlaneSubY));
      for X := 0 to ((W + PlaneSubX) shr PlaneSubX) - 1 do
      begin
        G := NoiseStripe[LumaNum][Plane][I][X];
        if PlaneSubY = 0 then
        begin
          if (I < 2) and (LumaNum > 0) and FG.OverlapFlag then
          begin
            Old := NoiseStripe[LumaNum - 1][Plane][I + 32][X];
            if I = 0 then G := Old * 27 + G * 17 else G := Old * 17 + G * 27;
            G := Clip3(GrainMin, GrainMax, Round2(G, 5));
          end;
        end
        else
        begin
          if (I < 1) and (LumaNum > 0) and FG.OverlapFlag then
          begin
            Old := NoiseStripe[LumaNum - 1][Plane][I + 16][X];
            G := Old * 23 + G * 22;
            G := Clip3(GrainMin, GrainMax, Round2(G, 5));
          end;
        end;
        NoiseImage[Plane][Y][X] := G;
      end;
    end;
  end;
  if FG.ClipToRestrictedRange then
  begin
    MinValue := 16 shl (BitDepth - 8);
    MaxLuma := 235 shl (BitDepth - 8);
    if RP.MatrixCoefficients = 0 then MaxChroma := MaxLuma
    else MaxChroma := 240 shl (BitDepth - 8);
  end
  else
  begin
    MinValue := 0;
    MaxLuma := (256 shl (BitDepth - 8)) - 1;
    MaxChroma := MaxLuma;
  end;
  ScalingShift := FG.GrainScalingMinus8 + 8;
  if Np > 1 then
    for Y := 0 to ((H + SubY) shr SubY) - 1 do
      for X := 0 to ((W + SubX) shr SubX) - 1 do
      begin
        LumaX := X shl SubX;
        LumaY := Y shl SubY;
        LumaNextX := Min(LumaX + 1, W - 1);
        if SubX <> 0 then
          AverageLuma := Round2(Px(Img, 0, LumaY, LumaX) + Px(Img, 0, LumaY, LumaNextX), 1)
        else
          AverageLuma := Px(Img, 0, LumaY, LumaX);
        if (FG.NumCbPoints > 0) or FG.ChromaScalingFromLuma then
        begin
          Orig := Px(Img, 1, Y, X);
          if FG.ChromaScalingFromLuma then
            Merged := AverageLuma
          else
          begin
            Combined := AverageLuma * (FG.CbLumaMult - 128) + Orig * (FG.CbMult - 128);
            Merged := Clip3(0, (1 shl BitDepth) - 1, Sar(Combined, 6) +
              ((FG.CbOffset - 256) shl (BitDepth - 8)));
          end;
          Noise := NoiseImage[1][Y][X];
          Noise := Round2(ScaleLut(1, Merged) * Noise, ScalingShift);
          SetPx(Img, 1, Y, X, Clip3(MinValue, MaxChroma, Orig + Noise));
        end;
        if (FG.NumCrPoints > 0) or FG.ChromaScalingFromLuma then
        begin
          Orig := Px(Img, 2, Y, X);
          if FG.ChromaScalingFromLuma then
            Merged := AverageLuma
          else
          begin
            Combined := AverageLuma * (FG.CrLumaMult - 128) + Orig * (FG.CrMult - 128);
            Merged := Clip3(0, (1 shl BitDepth) - 1, Sar(Combined, 6) +
              ((FG.CrOffset - 256) shl (BitDepth - 8)));
          end;
          Noise := NoiseImage[2][Y][X];
          Noise := Round2(ScaleLut(2, Merged) * Noise, ScalingShift);
          SetPx(Img, 2, Y, X, Clip3(MinValue, MaxChroma, Orig + Noise));
        end;
      end;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      Orig := Px(Img, 0, Y, X);
      Noise := NoiseImage[0][Y][X];
      Noise := Round2(ScaleLut(0, Orig) * Noise, ScalingShift);
      if FG.NumYPoints > 0 then
        SetPx(Img, 0, Y, X, Clip3(MinValue, MaxLuma, Orig + Noise));
    end;
end;

(* ====================================================================== *)
(* random test input                                                      *)

const
  SizesSquareish: array[0..21] of Integer =
    (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21);

procedure FillBlock(var P: TAv1PostParams; R0, C0, B: Integer);
var
  R, C, TW, TH, Tx, Pl, SubX, SubY, PW, PH, CTx: Integer;
begin
  (* luma tx: random power-of-two sizes not larger than the block, aspect <= 4 *)
  TW := Min(64, Blk_W[B]);
  TH := Min(64, Blk_H[B]);
  if Rnd(3) = 0 then
  begin
    while (TW > 4) and (Rnd(2) = 0) do TW := TW div 2;
    while (TH > 4) and (Rnd(2) = 0) do TH := TH div 2;
    while TW > 4 * TH do TW := TW div 2;
    while TH > 4 * TW do TH := TH div 2;
  end;
  Tx := TxFor(TW, TH);
  for R := R0 to Min(P.MiRows, R0 + Blk_H[B] div 4) - 1 do
    for C := C0 to Min(P.MiCols, C0 + Blk_W[B] div 4) - 1 do
    begin
      P.MiSizes[R * P.MiCols + C] := B;
      P.LfTxSizes[0][R * P.MiCols + C] := Tx;
    end;
  for Pl := 1 to 2 do
  begin
    if P.Mono then Break;
    SubX := P.SubX;
    SubY := P.SubY;
    PW := Max(4, Blk_W[B] shr SubX);
    PH := Max(4, Blk_H[B] shr SubY);
    PW := Min(32, PW);
    PH := Min(32, PH);
    while PW > 4 * PH do PW := PW div 2;
    while PH > 4 * PW do PH := PH div 2;
    CTx := TxFor(PW, PH);
    for R := R0 shr SubY to Min((P.MiRows - 1) shr SubY, (R0 + Blk_H[B] div 4 - 1) shr SubY) do
      for C := C0 shr SubX to Min((P.MiCols - 1) shr SubX, (C0 + Blk_W[B] div 4 - 1) shr SubX) do
        P.LfTxSizes[Pl][R * P.MiCols + C] := CTx;
  end;
end;

procedure Partition(var P: TAv1PostParams; R0, C0, Sz: Integer);
var
  Choice, B, H: Integer;

  function Pick(W, Hh: Integer): Integer;
  var
    I: Integer;
  begin
    Pick := -1;
    for I := 0 to 21 do
      if (Blk_W[I] = W) and (Blk_H[I] = Hh) then Pick := I;
  end;

  function Valid(Bs: Integer): Boolean;
  begin
    Valid := (Bs >= 0) and (P.Mono or (SubSz(Bs, P.SubX, P.SubY) >= 0));
  end;

begin
  if (R0 >= P.MiRows) or (C0 >= P.MiCols) then Exit;
  Choice := Rnd(6);
  if (Sz = 4) or (Choice = 0) then
  begin
    B := Pick(Sz, Sz);
    FillBlock(P, R0, C0, B);
    Exit;
  end;
  H := Sz div 4 div 2;  (* half size in mi units *)
  if (Choice = 1) and Valid(Pick(Sz, Sz div 2)) then
  begin
    FillBlock(P, R0, C0, Pick(Sz, Sz div 2));
    FillBlock(P, R0 + H, C0, Pick(Sz, Sz div 2));
  end
  else if (Choice = 2) and Valid(Pick(Sz div 2, Sz)) then
  begin
    FillBlock(P, R0, C0, Pick(Sz div 2, Sz));
    FillBlock(P, R0, C0 + H, Pick(Sz div 2, Sz));
  end
  else if (Choice = 3) and (Sz >= 16) and Valid(Pick(Sz, Sz div 4)) then
  begin
    for B := 0 to 3 do
      FillBlock(P, R0 + B * (H div 2), C0, Pick(Sz, Sz div 4));
  end
  else
  begin
    Partition(P, R0, C0, Sz div 2);
    Partition(P, R0, C0 + H, Sz div 2);
    Partition(P, R0 + H, C0, Sz div 2);
    Partition(P, R0 + H, C0 + H, Sz div 2);
  end;
end;

procedure RandomFrameContent(const P: TAv1PostParams; var F: TAv1Image; Style: Integer);
var
  Pl, X, Y, V, MaxV, Base, W, H, Noise: Integer;
begin
  MaxV := (1 shl P.BitDepth) - 1;
  for Pl := 0 to NumPlanes(P) - 1 do
  begin
    W := F.Planes[Pl].Width;
    H := F.Planes[Pl].Height;
    Base := Rnd(MaxV + 1);
    Noise := 1 + Rnd(1 shl (P.BitDepth - 6));
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        case Style of
          0: V := Rnd(MaxV + 1);
          1: V := Base + ((X div 8 + Y div 8) mod 3) * Noise * 3 + Rnd(Noise) + (X + Y) div 4;
          2: V := Base + ((X * 7 + Y * 3) mod 40) * (MaxV div 255) + Rnd(Noise);
        else
          V := Base + Rnd(Noise) + Round(Sin(X * 0.3 + Y * 0.1) * Noise * 4);
        end;
        F.Planes[Pl].Data[Y * F.Planes[Pl].Stride + X] := Clip3(0, MaxV, V);
      end;
  end;
end;

procedure InitFrameBuf(const P: TAv1PostParams; var F: TAv1Image; Extra: Integer);
var
  Pl, W, H, SubX, SubY: Integer;
begin
  Av1InitImage(F, P.MiCols * 4, P.MiRows * 4, P.BitDepth, P.Mono, P.SubX, P.SubY);
  for Pl := 0 to NumPlanes(P) - 1 do
  begin
    if Pl = 0 then
    begin
      SubX := 0; SubY := 0;
    end
    else
    begin
      SubX := P.SubX; SubY := P.SubY;
    end;
    W := (P.MiCols * 4) shr SubX;
    H := (P.MiRows * 4) shr SubY;
    F.Planes[Pl].Width := W;
    F.Planes[Pl].Height := H;
    F.Planes[Pl].Stride := W + Extra;
    SetLength(F.Planes[Pl].Data, 0);
    SetLength(F.Planes[Pl].Data, (W + Extra) * H);
  end;
end;

const
  WMin: array[0..2] of Integer = (-5, -23, -17);
  WMax: array[0..2] of Integer = (10, 8, 46);
  XqdMin: array[0..1] of Integer = (-96, -32);
  XqdMax: array[0..1] of Integer = (31, 95);

procedure RandomParams(var P: TAv1PostParams; BitDepth, Fmt, MaxDim: Integer; WithSuperres: Boolean);
var
  I, J, Pl, U, R0, Lr, Shift: Integer;
begin
  FillChar(P, SizeOf(P), 0);
  P.BitDepth := BitDepth;
  case Fmt of
    0: begin P.Mono := True; P.SubX := 1; P.SubY := 1; end;
    1: begin P.SubX := 1; P.SubY := 1; end;
    2: begin P.SubX := 1; P.SubY := 0; end;
  else
    begin P.SubX := 0; P.SubY := 0; end;
  end;
  P.MatrixCoefficients := Rnd(3);
  P.UpscaledWidth := RndRange(1, MaxDim);
  P.FrameHeight := RndRange(1, MaxDim);
  P.UseSuperres := WithSuperres;
  if WithSuperres then
  begin
    if P.UpscaledWidth < 32 then P.UpscaledWidth := RndRange(32, MaxDim + 32);
    P.SuperresDenom := RndRange(9, 16);
    P.FrameWidth := (P.UpscaledWidth * 8 + (P.SuperresDenom div 2)) div P.SuperresDenom;
    if P.FrameWidth < 16 then P.FrameWidth := 16;
  end
  else
  begin
    P.SuperresDenom := 8;
    P.FrameWidth := P.UpscaledWidth;
  end;
  P.MiCols := 2 * ((P.FrameWidth + 7) shr 3);
  P.MiRows := 2 * ((P.FrameHeight + 7) shr 3);
  (* loop restoration setup *)
  Lr := Rnd(3);
  Shift := 0;
  if P.SubX and P.SubY <> 0 then Shift := Rnd(2);
  for Pl := 0 to 2 do
  begin
    if Rnd(4) = 0 then P.FrameRestorationType[Pl] := AV1_RESTORE_NONE
    else P.FrameRestorationType[Pl] := RndRange(1, 3);
    if Pl = 0 then P.LoopRestorationSize[Pl] := 64 shl Lr
    else P.LoopRestorationSize[Pl] := (64 shl Lr) shr Shift;
  end;
  Av1PostAlloc(P);
  (* blocks *)
  R0 := 0;
  while R0 < P.MiRows do
  begin
    J := 0;
    while J < P.MiCols do
    begin
      Partition(P, R0, J, 64);
      Inc(J, 16);
    end;
    Inc(R0, 16);
  end;
  for I := 0 to P.MiRows * P.MiCols - 1 do
  begin
    P.Skips[I] := Ord(Rnd(3) = 0);
    P.SegmentIds[I] := Rnd(8);
    if Rnd(8) = 0 then P.YModes[I] := Rnd(14);
  end;
  (* loop filter *)
  for I := 0 to 3 do
    if Rnd(5) = 0 then P.LoopFilterLevel[I] := 0 else P.LoopFilterLevel[I] := Rnd(64);
  P.LoopFilterSharpness := Rnd(8);
  P.LoopFilterDeltaEnabled := Rnd(2) = 0;
  for I := 0 to 7 do P.LoopFilterRefDeltas[I] := RndRange(-63, 63);
  for I := 0 to 1 do P.LoopFilterModeDeltas[I] := RndRange(-63, 63);
  P.DeltaLfPresent := Rnd(2) = 0;
  P.DeltaLfMulti := Rnd(2) = 0;
  if P.DeltaLfPresent then
    for I := 0 to High(P.DeltaLFs) do
      P.DeltaLFs[I] := RndRange(-63, 63);
  P.SegmentationEnabled := Rnd(2) = 0;
  for I := 0 to 7 do
    for J := 0 to 7 do
    begin
      P.FeatureEnabled[I][J] := Rnd(2) = 0;
      P.FeatureData[I][J] := RndRange(-63, 63);
    end;
  (* CDEF *)
  P.CdefDamping := RndRange(3, 6);
  P.CdefBits := 3;
  for I := 0 to 7 do
  begin
    P.CdefYPriStrength[I] := Rnd(16);
    P.CdefYSecStrength[I] := Rnd(4);
    if P.CdefYSecStrength[I] = 3 then Inc(P.CdefYSecStrength[I]);
    P.CdefUvPriStrength[I] := Rnd(16);
    P.CdefUvSecStrength[I] := Rnd(4);
    if P.CdefUvSecStrength[I] = 3 then Inc(P.CdefUvSecStrength[I]);
  end;
  for I := 0 to High(P.CdefIdx) do
    P.CdefIdx[I] := RndRange(-1, 7);
  (* LR units *)
  for Pl := 0 to NumPlanes(P) - 1 do
    for U := 0 to P.LrUnitRows[Pl] * P.LrUnitCols[Pl] - 1 do
    begin
      case P.FrameRestorationType[Pl] of
        AV1_RESTORE_WIENER: if Rnd(4) = 0 then P.LrType[Pl][U] := 0 else P.LrType[Pl][U] := 1;
        AV1_RESTORE_SGRPROJ: if Rnd(4) = 0 then P.LrType[Pl][U] := 0 else P.LrType[Pl][U] := 2;
        AV1_RESTORE_SWITCHABLE: P.LrType[Pl][U] := Rnd(3);
      end;
      for J := 0 to 1 do
        for I := 0 to 2 do
          if (Pl > 0) and (I = 0) then
            P.LrWiener[Pl][(U * 2 + J) * 3 + I] := 0
          else
            P.LrWiener[Pl][(U * 2 + J) * 3 + I] := RndRange(WMin[I], WMax[I]);
      P.LrSgrSet[Pl][U] := Rnd(16);
      if RSgr_Params[P.LrSgrSet[Pl][U]][0] <> 0 then
        P.LrSgrXqd[Pl][U * 2] := RndRange(XqdMin[0], XqdMax[0])
      else
        P.LrSgrXqd[Pl][U * 2] := 0;
      if RSgr_Params[P.LrSgrSet[Pl][U]][2] <> 0 then
        P.LrSgrXqd[Pl][U * 2 + 1] := RndRange(XqdMin[1], XqdMax[1])
      else
        P.LrSgrXqd[Pl][U * 2 + 1] := Clip3(XqdMin[1], XqdMax[1], 128 - P.LrSgrXqd[Pl][U * 2]);
    end;
end;

procedure RandomGrain(var P: TAv1PostParams);
var
  FG: TAv1FilmGrainParams;
  I, NumPos, V: Integer;

  procedure Points(var N: Integer; var Vals, Scal: array of Integer; MaxN: Integer);
  var
    K, X: Integer;
  begin
    N := Rnd(MaxN + 1);
    X := Rnd(30);
    for K := 0 to N - 1 do
    begin
      Vals[K] := X;
      Scal[K] := Rnd(256);
      X := X + 1 + Rnd(Max(1, (255 - X) div Max(1, N - K)));
      if X > 255 then X := 255;
    end;
    (* values must strictly increase *)
    for K := 1 to N - 1 do
      if Vals[K] <= Vals[K - 1] then
      begin
        N := K;
        Break;
      end;
  end;

begin
  FillChar(FG, SizeOf(FG), 0);
  FG.ApplyGrain := True;
  FG.GrainSeed := Rnd(65536);
  Points(FG.NumYPoints, FG.PointYValue, FG.PointYScaling, 14);
  if P.Mono then
    FG.ChromaScalingFromLuma := False
  else
    FG.ChromaScalingFromLuma := Rnd(3) = 0;
  if P.Mono or FG.ChromaScalingFromLuma or ((P.SubX = 1) and (P.SubY = 1) and (FG.NumYPoints = 0)) then
  begin
    FG.NumCbPoints := 0;
    FG.NumCrPoints := 0;
  end
  else
  begin
    Points(FG.NumCbPoints, FG.PointCbValue, FG.PointCbScaling, 10);
    Points(FG.NumCrPoints, FG.PointCrValue, FG.PointCrScaling, 10);
  end;
  FG.GrainScalingMinus8 := Rnd(4);
  FG.ArCoeffLag := Rnd(4);
  NumPos := 2 * FG.ArCoeffLag * (FG.ArCoeffLag + 1);
  for I := 0 to 23 do
  begin
    V := 128 + RndRange(-40, 40);
    if Rnd(4) = 0 then V := Rnd(256);
    FG.ArCoeffsYPlus128[I] := V;
  end;
  for I := 0 to 24 do
  begin
    FG.ArCoeffsCbPlus128[I] := 128 + RndRange(-40, 40);
    FG.ArCoeffsCrPlus128[I] := 128 + RndRange(-40, 40);
    if Rnd(5) = 0 then FG.ArCoeffsCbPlus128[I] := Rnd(256);
  end;
  if NumPos = 0 then ;
  FG.ArCoeffShiftMinus6 := Rnd(4);
  FG.GrainScaleShift := Rnd(4);
  FG.CbMult := Rnd(256);
  FG.CbLumaMult := Rnd(256);
  FG.CbOffset := Rnd(512);
  FG.CrMult := Rnd(256);
  FG.CrLumaMult := Rnd(256);
  FG.CrOffset := Rnd(512);
  FG.OverlapFlag := Rnd(2) = 0;
  FG.ClipToRestrictedRange := Rnd(2) = 0;
  P.FilmGrain := FG;
end;

(* ====================================================================== *)
(* tests                                                                  *)

const
  FmtName: array[0..3] of string = ('mono', '420', '422', '444');

function Tag(const P: TAv1PostParams; Fmt, It: Integer): string;
begin
  Result := Format('bd%d %s %dx%d (up %d) it%d', [P.BitDepth, FmtName[Fmt], P.FrameWidth,
    P.FrameHeight, P.UpscaledWidth, It]);
end;

procedure PlaneDims(const P: TAv1PostParams; W, H: Integer; var PW, PH: array of Integer);
var
  Pl: Integer;
begin
  for Pl := 0 to 2 do
    if Pl = 0 then
    begin
      PW[Pl] := W; PH[Pl] := H;
    end
    else
    begin
      PW[Pl] := (W + P.SubX) shr P.SubX; PH[Pl] := (H + P.SubY) shr P.SubY;
    end;
end;

procedure TestLoopFilter(BitDepth, Fmt, It: Integer);
var
  P: TAv1PostParams;
  F, G: TAv1Image;
  PW, PH: array[0..2] of Integer;
  Msg: string;
begin
  RandomParams(P, BitDepth, Fmt, 150, False);
  InitFrameBuf(P, F, Rnd(3) * 5);
  RandomFrameContent(P, F, 1 + Rnd(3));
  DeepCopy(F, G);
  RP := P;
  RF := F;
  DeepCopy(F, RF);
  RefLoopFilter;
  Av1LoopFilterFrame(P, G);
  PlaneDims(P, P.MiCols * 4, P.MiRows * 4, PW, PH);
  CountChanged(0, F, G, NumPlanes(P), PW, PH);
  Check(SameArea(RF, G, NumPlanes(P), PW, PH, Msg), 'loop filter ' + Tag(P, Fmt, It) + ' ' + Msg);
end;

procedure TestCdef(BitDepth, Fmt, It: Integer);
var
  P: TAv1PostParams;
  F, G: TAv1Image;
  PW, PH: array[0..2] of Integer;
  Msg: string;
begin
  RandomParams(P, BitDepth, Fmt, 150, False);
  InitFrameBuf(P, F, Rnd(3) * 3);
  RandomFrameContent(P, F, Rnd(4));
  RP := P;
  DeepCopy(F, RF);
  RefCdef;
  Av1CdefFrame(P, F, G);
  PlaneDims(P, P.MiCols * 4, P.MiRows * 4, PW, PH);
  CountChanged(1, F, G, NumPlanes(P), PW, PH);
  Check(SameArea(RCdef, G, NumPlanes(P), PW, PH, Msg), 'cdef ' + Tag(P, Fmt, It) + ' ' + Msg);
end;

procedure TestSuperres(BitDepth, Fmt, It: Integer);
var
  P: TAv1PostParams;
  F, G, R: TAv1Image;
  PW, PH: array[0..2] of Integer;
  Msg: string;
begin
  RandomParams(P, BitDepth, Fmt, 200, True);
  InitFrameBuf(P, F, Rnd(2) * 7);
  RandomFrameContent(P, F, Rnd(4));
  RP := P;
  RefUpscale(F, R);
  Av1SuperresUpscale(P, F, G);
  PlaneDims(P, P.UpscaledWidth, P.FrameHeight, PW, PH);
  Check(SameArea(R, G, NumPlanes(P), PW, PH, Msg), 'superres ' + Tag(P, Fmt, It) + ' ' + Msg);
end;

procedure PerturbFrame(const P: TAv1PostParams; var F: TAv1Image);
var
  Pl, I, MaxV: Integer;
begin
  MaxV := (1 shl P.BitDepth) - 1;
  for Pl := 0 to NumPlanes(P) - 1 do
    for I := 0 to High(F.Planes[Pl].Data) do
      F.Planes[Pl].Data[I] := Clip3(0, MaxV, F.Planes[Pl].Data[I] + RndRange(-3, 3) *
        (1 shl (P.BitDepth - 8)));
end;

procedure TestLr(BitDepth, Fmt, It: Integer; Superres: Boolean);
var
  P: TAv1PostParams;
  Curr, Cdef, G: TAv1Image;
  PW, PH: array[0..2] of Integer;
  Msg: string;
begin
  RandomParams(P, BitDepth, Fmt, 300, Superres);
  (* the LR stage reads upscaled frames of UpscaledWidth: build them directly *)
  P.FrameWidth := P.UpscaledWidth;
  P.MiCols := 2 * ((P.UpscaledWidth + 7) shr 3);
  InitFrameBuf(P, Curr, Rnd(2) * 9);
  RandomFrameContent(P, Curr, Rnd(4));
  DeepCopy(Curr, Cdef);
  PerturbFrame(P, Cdef);
  RP := P;
  UpCurrR := Curr;
  UpCdefR := Cdef;
  RefLoopRestore;
  Av1LoopRestoreFrame(P, Curr, Cdef, G);
  PlaneDims(P, P.UpscaledWidth, P.FrameHeight, PW, PH);
  Check((G.Width = P.UpscaledWidth) and (G.Height = P.FrameHeight), 'lr output size');
  CountChanged(3, Cdef, G, NumPlanes(P), PW, PH);
  Check(SameArea(LrR, G, NumPlanes(P), PW, PH, Msg), 'loop restoration ' + Tag(P, Fmt, It) + ' ' + Msg);
end;

procedure TestChain(BitDepth, Fmt, It: Integer; Superres: Boolean);
var
  P: TAv1PostParams;
  F, G, UC, UD: TAv1Image;
  PW, PH: array[0..2] of Integer;
  Msg: string;
begin
  RandomParams(P, BitDepth, Fmt, 220, Superres);
  InitFrameBuf(P, F, Rnd(3) * 4);
  RandomFrameContent(P, F, 1 + Rnd(3));
  DeepCopy(F, G);
  if Rnd(3) = 0 then
  begin
    P.LoopFilterLevel[0] := 0;
    P.LoopFilterLevel[1] := 0;
  end;
  RP := P;
  DeepCopy(F, RF);
  if (P.LoopFilterLevel[0] <> 0) or (P.LoopFilterLevel[1] <> 0) then
    RefLoopFilter;
  RefCdef;
  if P.UseSuperres then
  begin
    RefUpscale(RCdef, UD);
    RefUpscale(RF, UC);
  end
  else
  begin
    UD := RCdef;
    UC := RF;
  end;
  UpCurrR := UC;
  UpCdefR := UD;
  RefLoopRestore;
  Av1PostProcess(P, G);
  PlaneDims(P, P.UpscaledWidth, P.FrameHeight, PW, PH);
  Check((G.Width = P.UpscaledWidth) and (G.Height = P.FrameHeight) and
    (G.Planes[0].Width = P.UpscaledWidth), 'chain output size');
  Check(SameArea(LrR, G, NumPlanes(P), PW, PH, Msg), 'chain ' + Tag(P, Fmt, It) + ' ' + Msg);
end;

procedure TestGrain(BitDepth, Fmt, It: Integer);
var
  P: TAv1PostParams;
  F, G, O: TAv1Image;
  PW, PH: array[0..2] of Integer;
  Msg: string;
  W, H: Integer;
begin
  FillChar(P, SizeOf(P), 0);
  P.BitDepth := BitDepth;
  case Fmt of
    0: begin P.Mono := True; P.SubX := 1; P.SubY := 1; end;
    1: begin P.SubX := 1; P.SubY := 1; end;
    2: begin P.SubX := 1; P.SubY := 0; end;
  else
    begin P.SubX := 0; P.SubY := 0; end;
  end;
  P.MatrixCoefficients := Rnd(2);
  RandomGrain(P);
  W := RndRange(1, 180);
  H := RndRange(1, 180);
  Av1InitImage(F, W, H, BitDepth, P.Mono, P.SubX, P.SubY);
  P.UpscaledWidth := W;
  P.FrameWidth := W;
  P.FrameHeight := H;
  P.MiCols := 2 * ((W + 7) shr 3);
  P.MiRows := 2 * ((H + 7) shr 3);
  RandomFrameContent(P, F, Rnd(4));
  DeepCopy(F, G);
  DeepCopy(F, O);
  RP := P;
  RefFilmGrain(F);
  Av1ApplyFilmGrain(P, G);
  if It < 0 then ;
  PlaneDims(P, W, H, PW, PH);
  CountChanged(6, O, G, NumPlanes(P), PW, PH);
  Check(SameArea(F, G, NumPlanes(P), PW, PH, Msg), 'film grain ' +
    Format('bd%d %s %dx%d lag %d it%d ', [BitDepth, FmtName[Fmt], W, H, P.FilmGrain.ArCoeffLag, It]) + Msg);
end;

procedure TestRobustness;
var
  P: TAv1PostParams;
  F: TAv1Image;
  I, K, Ok, Bad: Integer;
begin
  Ok := 0;
  Bad := 0;
  for I := 0 to 199 do
  begin
    RandomParams(P, 8 + 2 * Rnd(3), Rnd(4), 100, Rnd(3) = 0);
    InitFrameBuf(P, F, 0);
    RandomFrameContent(P, F, 0);
    (* damage *)
    case Rnd(8) of
      0: for K := 0 to 20 do P.MiSizes[Rnd(Length(P.MiSizes))] := Rnd(256);
      1: for K := 0 to 20 do P.LfTxSizes[0][Rnd(Length(P.LfTxSizes[0]))] := Rnd(256);
      2: for K := 0 to 20 do P.CdefIdx[Rnd(Length(P.CdefIdx))] := RndRange(-128, 127);
      3: SetLength(P.Skips, Length(P.Skips) div 2);
      4: F.Planes[0].Height := F.Planes[0].Height div 2;
      5: for K := 0 to 200 do P.LfTxSizes[Rnd(3)][Rnd(Length(P.LfTxSizes[0]))] := Rnd(19);
      6: begin P.LoopRestorationSize[0] := 0; P.FrameRestorationType[0] := 1; end;
    else
      for K := 0 to 50 do P.SegmentIds[Rnd(Length(P.SegmentIds))] := Rnd(256);
    end;
    try
      Av1PostProcess(P, F);
      Inc(Ok);
    except
      on E: EImgFormat do Inc(Bad);
      on E: Exception do
        Check(False, 'robustness: unexpected ' + E.ClassName + ': ' + E.Message);
    end;
  end;
  Check(Ok + Bad = 200, 'robustness count');
  WriteLn(Format('  robustness: %d processed, %d rejected with EImgFormat', [Ok, Bad]));
  (* film grain with damaged parameters / pictures *)
  Ok := 0;
  Bad := 0;
  for I := 0 to 299 do
  begin
    FillChar(P, SizeOf(P), 0);
    P.BitDepth := 8 + 2 * Rnd(3);
    P.SubX := Rnd(2);
    P.SubY := Rnd(2) and P.SubX;
    P.Mono := Rnd(4) = 0;
    RandomGrain(P);
    Av1InitImage(F, RndRange(1, 90), RndRange(1, 90), P.BitDepth, P.Mono, P.SubX, P.SubY);
    case Rnd(7) of
      0: P.FilmGrain.NumYPoints := RndRange(-3, 20);
      1: P.FilmGrain.PointYValue[Rnd(16)] := RndRange(-300, 600);
      2: P.FilmGrain.ArCoeffLag := RndRange(-2, 6);
      3: P.FilmGrain.GrainScaleShift := RndRange(-2, 6);
      4: if not P.Mono then F.Planes[1].Height := 0;
      5: P.FilmGrain.PointCbValue[0] := 255;
    else
      P.FilmGrain.CbOffset := RndRange(-1000, 1000);
    end;
    try
      Av1ApplyFilmGrain(P, F);
      Inc(Ok);
    except
      on E: EImgFormat do Inc(Bad);
      on E: Exception do
        Check(False, 'grain robustness: unexpected ' + E.ClassName + ': ' + E.Message);
    end;
  end;
  Check(Ok + Bad = 300, 'grain robustness count');
  WriteLn(Format('  grain robustness: %d processed, %d rejected with EImgFormat', [Ok, Bad]));
end;

procedure Timing;
var
  P: TAv1PostParams;
  F, G: TAv1Image;
  T0: TDateTime;
  I, Ms: Integer;
begin
  (* 4000 x 3000 (12 MP), 4:2:0, 8-bit, every filter on *)
  Seed := 777;
  FillChar(P, SizeOf(P), 0);
  P.BitDepth := 8;
  P.SubX := 1;
  P.SubY := 1;
  P.FrameWidth := 4000;
  P.UpscaledWidth := 4000;
  P.FrameHeight := 3000;
  P.MiCols := 2 * ((P.FrameWidth + 7) shr 3);
  P.MiRows := 2 * ((P.FrameHeight + 7) shr 3);
  P.FrameRestorationType[0] := AV1_RESTORE_SWITCHABLE;
  P.FrameRestorationType[1] := AV1_RESTORE_SWITCHABLE;
  P.FrameRestorationType[2] := AV1_RESTORE_SWITCHABLE;
  P.LoopRestorationSize[0] := 128;
  P.LoopRestorationSize[1] := 64;
  P.LoopRestorationSize[2] := 64;
  Av1PostAlloc(P);
  for I := 0 to High(P.MiSizes) do
  begin
    P.MiSizes[I] := 6;
    P.LfTxSizes[0][I] := 2;
    P.LfTxSizes[1][I] := 1;
    P.LfTxSizes[2][I] := 1;
  end;
  P.LoopFilterLevel[0] := 20;
  P.LoopFilterLevel[1] := 15;
  P.LoopFilterLevel[2] := 10;
  P.LoopFilterLevel[3] := 10;
  P.CdefDamping := 5;
  P.CdefYPriStrength[0] := 6;
  P.CdefYSecStrength[0] := 2;
  P.CdefUvPriStrength[0] := 3;
  P.CdefUvSecStrength[0] := 1;
  for I := 0 to High(P.CdefIdx) do P.CdefIdx[I] := 0;
  for I := 0 to 2 do
    for Ms := 0 to Length(P.LrType[I]) - 1 do
    begin
      P.LrType[I][Ms] := 1 + (Ms and 1);
      P.LrWiener[I][Ms * 6 + 1] := 3;
      P.LrWiener[I][Ms * 6 + 2] := -7;
      P.LrWiener[I][Ms * 6 + 4] := 3;
      P.LrWiener[I][Ms * 6 + 5] := -7;
      P.LrSgrSet[I][Ms] := 3;
      P.LrSgrXqd[I][Ms * 2] := -30;
      P.LrSgrXqd[I][Ms * 2 + 1] := 40;
    end;
  InitFrameBuf(P, F, 0);
  RandomFrameContent(P, F, 3);
  T0 := Now;
  Av1LoopFilterFrame(P, F);
  WriteLn(Format('  timing 4000x3000 420 8-bit: loop filter %d ms', [MilliSecondsBetween(Now, T0)]));
  T0 := Now;
  Av1CdefFrame(P, F, G);
  WriteLn(Format('  timing: cdef %d ms', [MilliSecondsBetween(Now, T0)]));
  T0 := Now;
  Av1LoopRestoreFrame(P, F, G, F);
  WriteLn(Format('  timing: loop restoration (half wiener, half sgr) %d ms', [MilliSecondsBetween(Now, T0)]));
  RandomGrain(P);
  T0 := Now;
  Av1ApplyFilmGrain(P, F);
  WriteLn(Format('  timing: film grain %d ms', [MilliSecondsBetween(Now, T0)]));
end;

(* ====================================================================== *)
(* end to end: aomenc streams decoded by ImgAv1Dec + ImgAv1Post vs dav1d  *)

function FindTool(const Name: string): string;
var
  Path, Dir: string;
  I: Integer;
begin
  Result := '';
  Path := GetEnvironmentVariable('PATH');
  while Path <> '' do
  begin
    I := Pos(PathSep, Path);
    if I = 0 then I := Length(Path) + 1;
    Dir := Copy(Path, 1, I - 1);
    Delete(Path, 1, I);
    if (Dir <> '') and FileExists(IncludeTrailingPathDelimiter(Dir) + Name) then
    begin
      Result := IncludeTrailingPathDelimiter(Dir) + Name;
      Exit;
    end;
  end;
end;

function RunTool(const Exe: string; const Args: array of string): Boolean;
var
  A: array of string;
  I: Integer;
begin
  SetLength(A, Length(Args));
  for I := 0 to High(Args) do A[I] := Args[I];
  try
    Result := ExecuteProcess(Exe, A) = 0;
  except
    Result := False;
  end;
end;

function LoadBytes(const FN: string): TBytes;
var
  F: TFileStream;
begin
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

(* synthetic photo-like picture with edges, gradients and noise, as y4m *)
procedure WriteY4m(const FN: string; W, H, Bd, Fmt: Integer);
var
  F: TFileStream;
  S: AnsiString;
  Pl, X, Y, V, PW, PH, SubX, SubY, NP, MaxV: Integer;
  B: TBytes;
  K: Integer;
begin
  case Fmt of
    0: S := 'mono';
    1: S := '420';
    2: S := '422';
  else
    S := '444';
  end;
  if Bd > 8 then S := S + 'p' + AnsiString(IntToStr(Bd))
  else if Fmt = 1 then S := '420jpeg';
  if (Fmt = 0) and (Bd > 8) then S := '420p' + AnsiString(IntToStr(Bd));  (* + --monochrome *)
  S := AnsiString(Format('YUV4MPEG2 W%d H%d F25:1 Ip A1:1 C%s'#10'FRAME'#10, [W, H, string(S)]));
  F := TFileStream.Create(FN, fmCreate);
  try
    F.WriteBuffer(S[1], Length(S));
    MaxV := (1 shl Bd) - 1;
    if (Fmt = 0) and (Bd = 8) then NP := 1 else NP := 3;
    for Pl := 0 to NP - 1 do
    begin
      SubX := 0; SubY := 0;
      if Pl > 0 then
      begin
        if Fmt in [0, 1, 2] then SubX := 1;
        if Fmt in [0, 1] then SubY := 1;
      end;
      PW := (W + SubX) shr SubX;
      PH := (H + SubY) shr SubY;
      if Bd > 8 then SetLength(B, PW * PH * 2) else SetLength(B, PW * PH);
      K := 0;
      for Y := 0 to PH - 1 do
        for X := 0 to PW - 1 do
        begin
          V := Round((128 + 90 * Sin((X shl SubX) / (13.0 + Pl * 4)) * Cos((Y shl SubY) / 17.0) +
            Rnd(25) - 12) * (MaxV / 255));
          if ((X shl SubX) div 40 + (Y shl SubY) div 30) mod 4 = 0 then V := V div 3;
          V := Clip3(0, MaxV, V);
          if Bd > 8 then
          begin
            B[K] := V and 255;
            B[K + 1] := V shr 8;
            Inc(K, 2);
          end
          else
          begin
            B[K] := V;
            Inc(K);
          end;
        end;
      F.WriteBuffer(B[0], Length(B));
    end;
  finally
    F.Free;
  end;
end;

procedure TestDav1dCrossCheck;
const
  N = 14;
  (* bit depth, format (0 mono 1 420 2 422 3 444), width, height, extra aomenc args *)
  Bds: array[0..N - 1] of Integer = (8, 10, 12, 8, 8, 10, 12, 8, 10, 8, 12, 10, 8, 8);
  Fmts: array[0..N - 1] of Integer = (1, 1, 1, 3, 2, 0, 3, 1, 2, 1, 0, 3, 1, 1);
  Ws: array[0..N - 1] of Integer = (200, 161, 128, 97, 144, 120, 77, 256, 130, 190, 99, 150, 333, 64);
  Hs: array[0..N - 1] of Integer = (120, 99, 130, 70, 64, 90, 45, 140, 66, 128, 77, 64, 77, 64);
  Extra: array[0..N - 1] of string = (
    '--enable-cdef=0 --enable-restoration=0',
    '--enable-cdef=1 --enable-restoration=0',
    '--enable-restoration=1',
    '--enable-restoration=1 --sharpness=4',
    '--enable-restoration=1 --cq-level=50',
    '--enable-restoration=1 --cq-level=20',
    '--superres-mode=1 --superres-kf-denominator=13 --superres-denominator=13 --enable-restoration=1',
    '--superres-mode=1 --superres-kf-denominator=16 --superres-denominator=16 --enable-restoration=1 --tile-columns=1',
    '--superres-mode=1 --superres-kf-denominator=10 --superres-denominator=10 --enable-restoration=1 --film-grain-test=5',
    '--film-grain-test=1',
    '--film-grain-test=9 --enable-restoration=1',
    '--film-grain-test=16 --cq-level=45',
    '--allintra --deltaq-mode=3 --delta-lf-mode=1 --enable-restoration=1',
    '--superres-mode=1 --superres-kf-denominator=9 --superres-denominator=9 --film-grain-test=13');
var
  AomEnc, Dav1d, Dir, Y4m, Obu, Yuv, Arg, ExtraS: string;
  Args: array of string;
  I, K, Pl, X, Y, Bps, Ofs, R, Diff, NP, Prof, Exact: Integer;
  Data, Ref: TBytes;
  Img: TAv1Image;
begin
  AomEnc := FindTool('aomenc');
  Dav1d := FindTool('dav1d');
  if (AomEnc = '') or (Dav1d = '') then
  begin
    WriteLn('  dav1d cross-check skipped (aomenc / dav1d not found)');
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(GetTempDir) + 'testav1post_' + IntToStr(GetProcessID);
  ForceDirectories(Dir);
  Exact := 0;
  for I := 0 to N - 1 do
  begin
    Y4m := Dir + PathDelim + 'in.y4m';
    Obu := Dir + PathDelim + Format('s%d.obu', [I]);
    Yuv := Dir + PathDelim + Format('s%d.yuv', [I]);
    WriteY4m(Y4m, Ws[I], Hs[I], Bds[I], Fmts[I]);
    case Fmts[I] of
      2: Prof := 2;
      3: if Bds[I] = 12 then Prof := 2 else Prof := 1;
    else
      if Bds[I] = 12 then Prof := 2 else Prof := 0;
    end;
    SetLength(Args, 0);
    ExtraS := Extra[I] + Format(' --limit=1 --obu --end-usage=q --cpu-used=6 --bit-depth=%d --input-bit-depth=%d --profile=%d',
      [Bds[I], Bds[I], Prof]);
    if Pos('cq-level', ExtraS) = 0 then ExtraS := ExtraS + ' --cq-level=35';
    if Fmts[I] = 0 then ExtraS := ExtraS + ' --monochrome';
    ExtraS := ExtraS + ' ';
    while ExtraS <> '' do
    begin
      K := Pos(' ', ExtraS);
      Arg := Copy(ExtraS, 1, K - 1);
      Delete(ExtraS, 1, K);
      if Arg <> '' then
      begin
        SetLength(Args, Length(Args) + 1);
        Args[High(Args)] := Arg;
      end;
    end;
    SetLength(Args, Length(Args) + 3);
    Args[High(Args) - 2] := '-o';
    Args[High(Args) - 1] := Obu;
    Args[High(Args)] := Y4m;
    if not RunTool(AomEnc, Args) or not FileExists(Obu) then
    begin
      WriteLn('  cross-check ', I, ': aomenc failed, skipped');
      Continue;
    end;
    if not RunTool(Dav1d, ['-q', '-i', Obu, '--demuxer', 'section5', '-o', Yuv]) then
    begin
      WriteLn('  cross-check ', I, ': dav1d failed, skipped');
      Continue;
    end;
    Data := LoadBytes(Obu);
    Ref := LoadBytes(Yuv);
    try
      Av1DecodeStill(Data, 0, Length(Data), Img);
    except
      on E: Exception do
      begin
        Check(False, Format('cross-check %d: %s %s', [I, E.ClassName, E.Message]));
        Continue;
      end;
    end;
    if Img.BitDepth > 8 then Bps := 2 else Bps := 1;
    if Img.Mono then NP := 1 else NP := 3;
    Ofs := 0;
    Diff := 0;
    for Pl := 0 to NP - 1 do
      for Y := 0 to Img.Planes[Pl].Height - 1 do
        for X := 0 to Img.Planes[Pl].Width - 1 do
        begin
          if Ofs + Bps > Length(Ref) then
          begin
            Inc(Diff);
            Continue;
          end;
          if Bps = 1 then R := Ref[Ofs] else R := Ref[Ofs] or (Ref[Ofs + 1] shl 8);
          Inc(Ofs, Bps);
          if Img.Planes[Pl].Data[Y * Img.Planes[Pl].Stride + X] <> R then Inc(Diff);
        end;
    Check((Diff = 0) and (Ofs = Length(Ref)), Format('cross-check %d (bd%d %s %dx%d %s): %d samples differ from dav1d',
      [I, Bds[I], FmtName[Fmts[I]], Ws[I], Hs[I], Extra[I], Diff]));
    if (Diff = 0) and (Ofs = Length(Ref)) then Inc(Exact);
    DeleteFile(Obu);
    DeleteFile(Yuv);
  end;
  DeleteFile(Dir + PathDelim + 'in.y4m');
  RemoveDir(Dir);
  WriteLn(Format('  dav1d cross-check: %d of %d aomenc streams bit-exact', [Exact, N]));
end;

var
  Bd, Fmt, It, Iters: Integer;
begin
  Passed := 0;
  Failed := 0;
  Iters := 6;
  if ParamCount > 0 then Iters := StrToIntDef(ParamStr(1), Iters);
  for Bd := 0 to 2 do
    for Fmt := 0 to 3 do
      for It := 0 to Iters - 1 do
      begin
        TestLoopFilter(8 + 2 * Bd, Fmt, It);
        TestCdef(8 + 2 * Bd, Fmt, It);
        TestSuperres(8 + 2 * Bd, Fmt, It);
        TestLr(8 + 2 * Bd, Fmt, It, False);
        TestLr(8 + 2 * Bd, Fmt, It, It and 1 = 1);
        TestChain(8 + 2 * Bd, Fmt, It, It mod 3 = 1);
        TestGrain(8 + 2 * Bd, Fmt, It);
      end;
  WriteLn(Format('random comparisons done: %d passed, %d failed', [Passed, Failed]));
  WriteLn(Format('  samples changed: loop filter %.1f%%, cdef %.1f%%, lr %.1f%%, grain %.1f%%', [
    100.0 * Changed[0] / Max(1, Total[0]), 100.0 * Changed[1] / Max(1, Total[1]),
    100.0 * Changed[3] / Max(1, Total[3]), 100.0 * Changed[6] / Max(1, Total[6])]));
  TestRobustness;
  TestDav1dCrossCheck;
  if (ParamCount < 2) or (ParamStr(2) <> 'notime') then
    Timing;
  WriteLn(Format('TestAv1Post: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
