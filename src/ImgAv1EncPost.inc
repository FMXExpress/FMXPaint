(* ImgAv1EncPost.inc - part of ImgAv1Enc.pas: loop filter level and CDEF
   strength selection on the reconstructed frame (ImgAv1Post does the
   filtering exactly as a decoder will). *)

type
  TDoubleArr = array of Double;

const
  Cdef_Pri_Cand: array[0..7] of Integer = (0, 1, 2, 3, 5, 7, 10, 13);

procedure CopyPlaneDeep(const Src: TAv1Plane; var Dst: TAv1Plane);
begin
  Dst.Width := Src.Width;
  Dst.Height := Src.Height;
  Dst.Stride := Src.Stride;
  Dst.Data := Copy(Src.Data, 0, Length(Src.Data));
end;

(* SSE of plane P of A against the source, over the visible part of the
   64x64 luma superblock Sb *)
function SbPlaneSse(E: TAv1Enc; const A: TAv1Image; P, SbR, SbC: Integer): Double;
var
  SX, SY, X0, Y0, X1, Y1, X, Y, D, PW, PH, SS, AS_: Integer;
  S: Int64;
begin
  if P > 0 then begin SX := E.SubX; SY := E.SubY; end else begin SX := 0; SY := 0; end;
  if P = 0 then
  begin
    PW := E.W;
    PH := E.H;
  end
  else
  begin
    PW := (E.W + SX) shr SX;
    PH := (E.H + SY) shr SY;
  end;
  X0 := (SbC * 64) shr SX;
  Y0 := (SbR * 64) shr SY;
  X1 := Min(X0 + (64 shr SX), PW);
  Y1 := Min(Y0 + (64 shr SY), PH);
  SS := E.Src[P].Stride;
  AS_ := A.Planes[P].Stride;
  S := 0;
  for Y := Y0 to Y1 - 1 do
    for X := X0 to X1 - 1 do
    begin
      D := Integer(A.Planes[P].Data[Y * AS_ + X]) - Integer(E.Src[P].Data[Y * SS + X]);
      S := S + D * D;
    end;
  Result := S;
end;

(* CDEF candidates are independent: workers take them one at a time *)
type
  TCdefJob = record
    Enc: TAv1Enc;
    P: TAv1PostParams;
    Img: TAv1Image;
    NCand, SbRows: Integer;
    CandPri, CandSec: array[0..63] of Integer;
    Active: TAv1BoolArr;
    SseY, SseUV: TDoubleArr;
    Next, ErrCount: Integer;
    Error: string;
  end;
  PCdefJob = ^TCdefJob;

procedure CdefCandWork(Data: Pointer);
var
  Job: PCdefJob;
  K, R, C, Sb: Integer;
  P2: TAv1PostParams;
  Cd: TAv1Image;
  E: TAv1Enc;
begin
  Job := PCdefJob(Data);
  E := Job^.Enc;
  try
    repeat
      K := AtomicNext(Job^.Next) - 1;
      if K >= Job^.NCand then
        Break;
      P2 := Job^.P;
      P2.CdefYPriStrength[0] := Job^.CandPri[K];
      P2.CdefYSecStrength[0] := Job^.CandSec[K];
      P2.CdefUvPriStrength[0] := Job^.CandPri[K];
      P2.CdefUvSecStrength[0] := Job^.CandSec[K];
      if (Job^.CandPri[K] = 0) and (Job^.CandSec[K] = 0) then
        Cd := Job^.Img
      else
        Av1CdefFrame(P2, Job^.Img, Cd);
      for R := 0 to Job^.SbRows - 1 do
        for C := 0 to E.CdefCols - 1 do
        begin
          Sb := R * E.CdefCols + C;
          if not Job^.Active[Sb] then
            Continue;
          Job^.SseY[Sb * Job^.NCand + K] := SbPlaneSse(E, Cd, 0, R, C);
          if E.NumPlanes > 1 then
            Job^.SseUV[Sb * Job^.NCand + K] := SbPlaneSse(E, Cd, 1, R, C) + SbPlaneSse(E, Cd, 2, R, C);
        end;
    until False;
  except
    on X: Exception do
    begin
      Job^.Next := Job^.NCand + 1000;
      if AtomicNext(Job^.ErrCount) = 1 then
        Job^.Error := X.Message;
    end;
  end;
end;

procedure TAv1Enc.PostFilterSearch;
const
  MAXK = 64;
var
  P: TAv1PostParams;
  Base, Img: TAv1Image;
  R, C, Pl, I, K, NSb, Lvl, BestLvl, Est, Step, Bits, NPre, Iter, Y, U: Integer;
  SbRows, Sb, NCand: Integer;
  Sse, BestSse: array[0..2] of Double;
  LvlBest: array[0..2] of Integer;
  CandPri, CandSec: array[0..MAXK - 1] of Integer;
  SseY, SseUV: TDoubleArr;
  Active: TAv1BoolArr;
  PreY, PreUV, BestPreY, BestPreUV: array[0..7] of Integer;
  Cost, BestCost, Total, V, VMin, BitCost: Double;
  Tried: array[0..63] of Boolean;
  LvlSse: array[0..63, 0..2] of Double;
  Changed: Boolean;
  BestBits: Integer;
  Job: TCdefJob;

  procedure EvalLevel(L: Integer);
  var
    Q, SR, SC: Integer;
  begin
    if Tried[L] then
      Exit;
    Tried[L] := True;
    for Q := 0 to NumPlanes - 1 do
      CopyPlaneDeep(Base.Planes[Q], Img.Planes[Q]);
    P.LoopFilterLevel[0] := L;
    P.LoopFilterLevel[1] := L;
    P.LoopFilterLevel[2] := L;
    P.LoopFilterLevel[3] := L;
    if L > 0 then
      Av1LoopFilterFrame(P, Img);
    for Q := 0 to NumPlanes - 1 do
    begin
      LvlSse[L, Q] := 0;
      for SR := 0 to SbRows - 1 do
        for SC := 0 to CdefCols - 1 do
          LvlSse[L, Q] := LvlSse[L, Q] + SbPlaneSse(Self, Img, Q, SR, SC);
    end;
  end;

  procedure AddCand(Pri, Sec: Integer);
  begin
    if NCand < MAXK then
    begin
      CandPri[NCand] := Pri;
      CandSec[NCand] := Sec;
      Inc(NCand);
    end;
  end;

  function SbCost(S, NP: Integer; const PY, PUV: array of Integer; out Choice: Integer): Double;
  var
    J: Integer;
    T: Double;
  begin
    Result := 1E300;
    Choice := 0;
    for J := 0 to NP - 1 do
    begin
      T := SseY[S * NCand + PY[J]];
      if NumPlanes > 1 then
        T := T + SseUV[S * NCand + PUV[J]];
      if T < Result then
      begin
        Result := T;
        Choice := J;
      end;
    end;
  end;

  function SetCost(NP: Integer; const PY, PUV: array of Integer): Double;
  var
    S, Ch: Integer;
  begin
    Result := 0;
    for S := 0 to NSb - 1 do
      if Active[S] then
        Result := Result + SbCost(S, NP, PY, PUV, Ch);
  end;

begin
  SbRows := (MiRows + 15) shr 4;
  NSb := SbRows * CdefCols;
  (* parameters *)
  FillChar(P, SizeOf(P), 0);
  P.BitDepth := BitDepth;
  P.Mono := Mono;
  P.SubX := SubX;
  P.SubY := SubY;
  P.MatrixCoefficients := MatrixCoefficients;
  P.FrameWidth := W;
  P.FrameHeight := H;
  P.UpscaledWidth := W;
  P.MiRows := MiRows;
  P.MiCols := MiCols;
  Av1PostAlloc(P);
  for R := 0 to MiRows - 1 do
    for C := 0 to MiCols - 1 do
    begin
      P.MiSizes[R * MiCols + C] := MiSizes[Idx(R, C)];
      P.Skips[R * MiCols + C] := Skips[Idx(R, C)];
      P.YModes[R * MiCols + C] := YModes[Idx(R, C)];
    end;
  for Pl := 0 to NumPlanes - 1 do
    for R := 0 to MiRows - 1 do
      for C := 0 to MiCols - 1 do
        P.LfTxSizes[Pl][R * MiCols + C] := LfTxSizes[Pl][R * MiStride + C];
  P.LoopFilterSharpness := 0;
  P.LoopFilterDeltaEnabled := False;

  (* the reconstruction (pre loop filter) *)
  FillChar(Base, SizeOf(Base), 0);
  Base.Width := W;
  Base.Height := H;
  Base.BitDepth := BitDepth;
  Base.Mono := Mono;
  Base.SubX := SubX;
  Base.SubY := SubY;
  for Pl := 0 to NumPlanes - 1 do
    Base.Planes[Pl] := Rec[Pl];
  Img := Base;
  for Pl := 0 to 2 do
    Img.Planes[Pl].Data := nil;

  (* ---- deblocking: per plane level, all planes filtered in each run ---- *)
  FillChar(Tried, SizeOf(Tried), 0);
  Est := Round(BaseQ * C_0_12 + 1);
  if Est > 63 then Est := 63;
  EvalLevel(0);
  EvalLevel(Est);
  for Pl := 0 to NumPlanes - 1 do
  begin
    if LvlSse[Est, Pl] < LvlSse[0, Pl] then LvlBest[Pl] := Est else LvlBest[Pl] := 0;
  end;
  if Speed <= 8 then
  begin
    Step := Max(1, Est div 2);
    while Step >= 1 do
    begin
      for Pl := 0 to NumPlanes - 1 do
      begin
        if LvlBest[Pl] - Step >= 0 then EvalLevel(LvlBest[Pl] - Step);
        if LvlBest[Pl] + Step <= 63 then EvalLevel(LvlBest[Pl] + Step);
      end;
      for Pl := 0 to NumPlanes - 1 do
        for Lvl := 0 to 63 do
          if Tried[Lvl] and (LvlSse[Lvl, Pl] < LvlSse[LvlBest[Pl], Pl]) then
            LvlBest[Pl] := Lvl;
      if (Speed >= 6) and (Step <= 2) then
        Break;
      Step := Step div 2;
    end;
  end;
  LfLevel[0] := LvlBest[0];
  LfLevel[1] := LvlBest[0];
  if NumPlanes > 1 then
  begin
    LfLevel[2] := LvlBest[1];
    LfLevel[3] := LvlBest[2];
  end
  else
  begin
    LfLevel[2] := 0;
    LfLevel[3] := 0;
  end;
  if LfLevel[0] = 0 then
  begin
    LfLevel[2] := 0;
    LfLevel[3] := 0;
  end;
  (* the deblocked frame *)
  for Pl := 0 to NumPlanes - 1 do
    CopyPlaneDeep(Base.Planes[Pl], Img.Planes[Pl]);
  P.LoopFilterLevel[0] := LfLevel[0];
  P.LoopFilterLevel[1] := LfLevel[1];
  P.LoopFilterLevel[2] := LfLevel[2];
  P.LoopFilterLevel[3] := LfLevel[3];
  if (LfLevel[0] <> 0) or (LfLevel[1] <> 0) then
    Av1LoopFilterFrame(P, Img);

  if not EnableCdef then
    Exit;

  (* ---- CDEF ---- *)
  NCand := 0;
  if Speed <= 2 then
  begin
    for I := 0 to 15 do
      for K := 0 to 3 do
        if K = 3 then AddCand(I, 4) else AddCand(I, K);
  end
  else if Speed <= 4 then
  begin
    for I := 0 to 7 do
    begin
      AddCand(Cdef_Pri_Cand[I], 0);
      AddCand(Cdef_Pri_Cand[I], 2);
    end;
  end
  else if Speed <= 6 then
  begin
    for I := 0 to 7 do
      AddCand(Cdef_Pri_Cand[I], 0);
    AddCand(3, 2);
    AddCand(7, 2);
  end
  else
  begin
    AddCand(0, 0);
    AddCand(2, 0);
    AddCand(4, 0);
    AddCand(8, 0);
    AddCand(4, 2);
    AddCand(8, 2);
    AddCand(12, 2);
  end;
  SetLength(SseY, NSb * NCand);
  SetLength(SseUV, NSb * NCand);
  SetLength(Active, NSb);
  for Sb := 0 to NSb - 1 do
    Active[Sb] := CdefIdxMap[Sb] >= 0;
  CdefDamping := 3 + (BaseQ shr 6);
  P.CdefDamping := CdefDamping;
  P.CdefBits := 0;
  for Sb := 0 to NSb - 1 do
    if Active[Sb] then P.CdefIdx[Sb] := 0 else P.CdefIdx[Sb] := -1;
  Job.Enc := Self;
  Job.P := P;
  Job.Img := Img;
  Job.NCand := NCand;
  Job.SbRows := SbRows;
  for K := 0 to NCand - 1 do
  begin
    Job.CandPri[K] := CandPri[K];
    Job.CandSec[K] := CandSec[K];
  end;
  Job.Active := Active;
  Job.SseY := SseY;
  Job.SseUV := SseUV;
  Job.Next := 0;
  Job.ErrCount := 0;
  Job.Error := '';
  RunWorkers(CdefCandWork, @Job, Min(Max(NumWorkers, 1), NCand));
  if Job.Error <> '' then
    raise EImgFormat.Create(Job.Error);
  (* greedy preset selection for 1, 2, 4, 8 presets, then refinement *)
  BestCost := 1E300;
  BestBits := 0;
  NPre := 0;
  for Bits := 0 to 3 do
  begin
    while NPre < (1 shl Bits) do
    begin
      (* add the (y, uv) pair that lowers the cost most *)
      VMin := 1E300;
      PreY[NPre] := 0;
      PreUV[NPre] := 0;
      Y := 0;
      U := 0;
      for I := 0 to NCand - 1 do
        for K := 0 to NCand - 1 do
        begin
          if (NumPlanes = 1) and (K > 0) then
            Break;
          PreY[NPre] := I;
          PreUV[NPre] := K;
          V := SetCost(NPre + 1, PreY, PreUV);
          if V < VMin then
          begin
            VMin := V;
            Y := I;
            U := K;
          end;
        end;
      PreY[NPre] := Y;
      PreUV[NPre] := U;
      Inc(NPre);
    end;
    (* refinement: re-optimise each preset with the others fixed *)
    for Iter := 0 to 1 do
    begin
      Changed := False;
      for K := 0 to NPre - 1 do
      begin
        VMin := SetCost(NPre, PreY, PreUV);
        Y := PreY[K];
        U := PreUV[K];
        for I := 0 to NCand - 1 do
        begin
          PreY[K] := I;
          V := SetCost(NPre, PreY, PreUV);
          if V < VMin then begin VMin := V; Y := I; Changed := True; end;
        end;
        PreY[K] := Y;
        if NumPlanes > 1 then
        begin
          for I := 0 to NCand - 1 do
          begin
            PreUV[K] := I;
            V := SetCost(NPre, PreY, PreUV);
            if V < VMin then begin VMin := V; U := I; Changed := True; end;
          end;
          PreUV[K] := U;
        end;
      end;
      if not Changed then
        Break;
    end;
    Total := 0;
    for Sb := 0 to NSb - 1 do
      if Active[Sb] then
        Total := Total + 1;
    BitCost := Lambda * Bits * Total;
    Cost := SetCost(NPre, PreY, PreUV) + BitCost;
    if Cost < BestCost then
    begin
      BestCost := Cost;
      BestBits := Bits;
      for I := 0 to 7 do
      begin
        BestPreY[I] := PreY[I];
        BestPreUV[I] := PreUV[I];
      end;
    end;
    if Speed >= 7 then
      Break;
  end;
  CdefBits := BestBits;
  for I := 0 to 7 do
  begin
    CdefYPri[I] := 0; CdefYSec[I] := 0; CdefUvPri[I] := 0; CdefUvSec[I] := 0;
  end;
  for I := 0 to (1 shl CdefBits) - 1 do
  begin
    CdefYPri[I] := CandPri[BestPreY[I]];
    CdefYSec[I] := CandSec[BestPreY[I]];
    CdefUvPri[I] := CandPri[BestPreUV[I]];
    CdefUvSec[I] := CandSec[BestPreUV[I]];
  end;
  for Sb := 0 to NSb - 1 do
    if Active[Sb] then
    begin
      SbCost(Sb, 1 shl CdefBits, BestPreY, BestPreUV, I);
      CdefChoice[Sb] := I;
    end
    else
      CdefChoice[Sb] := 0;
end;
