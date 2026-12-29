(* ======================================================================
   Small helpers
   ====================================================================== *)

function ClampI(V, Lo, Hi: Integer): Integer; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;

function ClampF(V, Lo, Hi: Single): Single; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;

procedure Prog(Done, Total: Integer);
var
  Pct: Integer;
begin
  if (not Assigned(GProgress)) or (Total <= 0) then Exit;
  Pct := (Int64(Done) * 100) div Total;
  if Pct > 99 then Pct := 99;
  if Pct > GLastPct then
  begin
    GLastPct := Pct;
    GProgress(Pct);
  end;
end;

function RandU: Cardinal;
begin
  GSeed := GSeed xor (GSeed shl 13);
  GSeed := GSeed xor (GSeed shr 17);
  GSeed := GSeed xor (GSeed shl 5);
  Result := GSeed;
end;

function RandF: Single;
begin
  Result := (RandU and $FFFFFF) / 16777216.0;
end;

(* X, Y >= 0; Int64 arithmetic masked to 32 bits so it never overflows *)
function HashXY(X, Y: Integer): Cardinal;
var
  H: Int64;
begin
  H := (Int64(X) * 374761393 + Int64(Y) * 668265263) and $FFFFFFFF;
  H := ((H xor (H shr 13)) * 1274126177) and $FFFFFFFF;
  Result := Cardinal(H xor (H shr 16));
end;

function RowTable(R: TFxRaster): TFxRowTable;
var
  Y: Integer;
begin
  Result := nil;
  SetLength(Result, R.Height);
  for Y := 0 to R.Height - 1 do
    Result[Y] := R.Scanline(Y);
end;

function HasTransparency(R: TFxRaster): Boolean;
var
  X, Y: Integer;
  Row: PFxRow;
begin
  Result := False;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
      if Row^[X].A <> FXMAX then Exit(True);
  end;
end;

function LuminancePlane(R: TFxRaster): TFxPlane;
var
  X, Y, W: Integer;
  Row: PFxRow;
begin
  Result := nil;
  W := R.Width;
  SetLength(Result, W * R.Height);
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
      Result[Y * W + X] := FxLum(Row^[X]);
  end;
end;

(* Ch: 0 = B, 1 = G, 2 = R, 3 = A *)
function ChannelPlane(R: TFxRaster; Ch: Integer): TFxPlane;
var
  X, Y, W: Integer;
  Row: PFxRow;
begin
  Result := nil;
  W := R.Width;
  SetLength(Result, W * R.Height);
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
      Result[Y * W + X] := PFxPix4(@Row^[X])^[Ch];
  end;
end;

(* Sobel gradient magnitude of a plane, multiplied by Scale and clamped *)
function SobelMagPlane(const Pl: TFxPlane; W, H: Integer; Scale: Single): TFxPlane;
var
  X, Y, XM, XP, YM, Y0, YP: Integer;
  GX, GY: TFxAcc;
begin
  Result := nil;
  SetLength(Result, W * H);
  for Y := 0 to H - 1 do
  begin
    YM := Max(Y - 1, 0) * W; Y0 := Y * W; YP := Min(Y + 1, H - 1) * W;
    for X := 0 to W - 1 do
    begin
      XM := Max(X - 1, 0); XP := Min(X + 1, W - 1);
      GX := (Pl[YM + XP] + 2 * Pl[Y0 + XP] + Pl[YP + XP]) -
            (Pl[YM + XM] + 2 * Pl[Y0 + XM] + Pl[YP + XM]);
      GY := (Pl[YP + XM] + 2 * Pl[YP + X] + Pl[YP + XP]) -
            (Pl[YM + XM] + 2 * Pl[YM + X] + Pl[YM + XP]);
      Result[Y0 + X] := ClampFx(Sqrt(GX * GX + GY * GY) * Scale);
    end;
  end;
end;

procedure ApplyLut(R: TFxRaster; const LR, LG, LB: TFxLut);
var
  X, Y: Integer;
  Row: PFxRow;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      Row^[X].R := LR[Row^[X].R];
      Row^[X].G := LG[Row^[X].G];
      Row^[X].B := LB[Row^[X].B];
    end;
    Prog(Y, R.Height);
  end;
end;

procedure Premultiply(R: TFxRaster);
var
  X, Y, A: Integer;
  Row: PFxRow;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      A := Row^[X].A;
      if A < FXMAX then
      begin
        Row^[X].R := (TFxAcc(Row^[X].R) * A + FXHALF) div FXMAX;
        Row^[X].G := (TFxAcc(Row^[X].G) * A + FXHALF) div FXMAX;
        Row^[X].B := (TFxAcc(Row^[X].B) * A + FXHALF) div FXMAX;
      end;
    end;
  end;
end;

procedure Unpremultiply(R: TFxRaster);
var
  X, Y, A: Integer;
  Row: PFxRow;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      A := Row^[X].A;
      if A = 0 then
      begin
        Row^[X].R := 0; Row^[X].G := 0; Row^[X].B := 0;
      end
      else if A < FXMAX then
      begin
        Row^[X].R := Min(TFxAcc(FXMAX), (TFxAcc(Row^[X].R) * FXMAX + A div 2) div A);
        Row^[X].G := Min(TFxAcc(FXMAX), (TFxAcc(Row^[X].G) * FXMAX + A div 2) div A);
        Row^[X].B := Min(TFxAcc(FXMAX), (TFxAcc(Row^[X].B) * FXMAX + A div 2) div A);
      end;
    end;
  end;
end;

(* ======================================================================
   Box / gaussian blur on interleaved byte buffers
   ====================================================================== *)

(* One box pass with radius RX horizontally and RY vertically on a buffer of
   W x H elements of C interleaved bytes. Edges are clamped. *)
procedure BoxBlurBytes(Data: PFxChan; W, H, C, RX, RY: Integer);
var
  Buf: PFxChanArr;
  Line: TFxPlane;
  Tmp: TFxPlane;
  Sums: TFxAccArr;
  Sum, Mul: TFxAcc;
  X, Y, K, Ch, RowLen, Base, I, AddRow, SubRow: Integer;
begin
  if (W <= 0) or (H <= 0) or (C <= 0) then Exit;
  Buf := PFxChanArr(Data);
  RowLen := W * C;
  (* horizontal *)
  if RX > 0 then
  begin
    SetLength(Line, RowLen);
    Mul := Round(FXBOXONE / (2 * RX + 1));
    for Y := 0 to H - 1 do
    begin
      Base := Y * RowLen;
      Move(Buf^[Base], Line[0], RowLen * SizeOf(TFxChan));
      for Ch := 0 to C - 1 do
      begin
        Sum := 0;
        for K := -RX to RX do
          Inc(Sum, Line[ClampI(K, 0, W - 1) * C + Ch]);
        for X := 0 to W - 1 do
        begin
          Buf^[Base + X * C + Ch] := Min(TFxAcc(FXMAX), (Sum * Mul + FXBOXHALF) shr FXBOXSHIFT);
          Inc(Sum, Integer(Line[Min(X + RX + 1, W - 1) * C + Ch]) -
            Integer(Line[Max(X - RX, 0) * C + Ch]));
        end;
      end;
    end;
  end;
  (* vertical, streaming over rows with one running sum per column byte *)
  if RY > 0 then
  begin
    SetLength(Tmp, RowLen * H);
    Move(Buf^[0], Tmp[0], RowLen * H * SizeOf(TFxChan));
    SetLength(Sums, RowLen);
    Mul := Round(FXBOXONE / (2 * RY + 1));
    for I := 0 to RowLen - 1 do Sums[I] := 0;
    for K := -RY to RY do
    begin
      Base := ClampI(K, 0, H - 1) * RowLen;
      for I := 0 to RowLen - 1 do Inc(Sums[I], Tmp[Base + I]);
    end;
    for Y := 0 to H - 1 do
    begin
      Base := Y * RowLen;
      for I := 0 to RowLen - 1 do
        Buf^[Base + I] := Min(TFxAcc(FXMAX), (Sums[I] * Mul + FXBOXHALF) shr FXBOXSHIFT);
      AddRow := Min(Y + RY + 1, H - 1) * RowLen;
      SubRow := Max(Y - RY, 0) * RowLen;
      for I := 0 to RowLen - 1 do
        Inc(Sums[I], Integer(Tmp[AddRow + I]) - Integer(Tmp[SubRow + I]));
    end;
  end;
end;

procedure BoxesForGauss(Sigma: Single; out R1, R2, R3: Integer);
var
  WIdeal, MIdeal: Double;
  WL, WU, M: Integer;
  Sizes: array[0..2] of Integer;
  I: Integer;
begin
  WIdeal := Sqrt(12 * Sigma * Sigma / 3 + 1);
  WL := Floor(WIdeal);
  if not Odd(WL) then Dec(WL);
  if WL < 1 then WL := 1;
  WU := WL + 2;
  MIdeal := (12 * Sigma * Sigma - 3 * WL * WL - 12 * WL - 9) / (-4 * WL - 4);
  M := Round(MIdeal);
  for I := 0 to 2 do
    if I < M then Sizes[I] := WL else Sizes[I] := WU;
  R1 := (Sizes[0] - 1) div 2;
  R2 := (Sizes[1] - 1) div 2;
  R3 := (Sizes[2] - 1) div 2;
end;

procedure GaussianBlurBytes(Data: PFxChan; W, H, C: Integer; Sigma: Single);
var
  R1, R2, R3: Integer;
begin
  if Sigma < 0.3 then Exit;
  BoxesForGauss(Sigma, R1, R2, R3);
  BoxBlurBytes(Data, W, H, C, R1, R1);
  Prog(1, 3);
  BoxBlurBytes(Data, W, H, C, R2, R2);
  Prog(2, 3);
  BoxBlurBytes(Data, W, H, C, R3, R3);
end;

procedure BlurBytePlane(Data: PFxChan; W, H: Integer; Sigma: Single);
begin
  if (W <= 0) or (H <= 0) then Exit;
  GaussianBlurBytes(Data, W, H, 1, Sigma);
end;

procedure GaussianBlurRaster(R: TFxRaster; Sigma: Single);
var
  Transp: Boolean;
begin
  if (R.Width = 0) or (R.Height = 0) or (Sigma < 0.3) then Exit;
  Transp := HasTransparency(R);
  if Transp then Premultiply(R);
  GaussianBlurBytes(PFxChan(R.Scanline(0)), R.Width, R.Height, 4, Sigma);
  if Transp then Unpremultiply(R);
end;

procedure BoxBlurRaster(R: TFxRaster; Radius: Integer);
var
  Transp: Boolean;
begin
  if (R.Width = 0) or (R.Height = 0) or (Radius < 1) then Exit;
  Transp := HasTransparency(R);
  if Transp then Premultiply(R);
  BoxBlurBytes(PFxChan(R.Scanline(0)), R.Width, R.Height, 4, Radius, Radius);
  if Transp then Unpremultiply(R);
end;

(* ======================================================================
   Median (Huang sliding histogram)
   ====================================================================== *)

procedure MedianRaster(Src, Dst: TFxRaster; Radius: Integer);
(* one histogram of FXMAX + 1 bins per channel, flat: channel Ch starts at
   Ch shl FXBITS. In 16 bits a second, coarse histogram of the high bytes
   lets the median walk skip 256 empty or full bins at a time. *)
var
  Hist: TFxMedHist;
  {$IFDEF FX16}
  HistC: array[0..1023] of Integer;
  CB: Integer;
  {$ENDIF}
  Med, Lt: array[0..3] of Integer;
  Rows: TFxRowTable;
  W, H, X, Y, K, Ch, V, Half, Col, ColAdd, ColSub, HB: Integer;
  YIdx: TIntArr;
  PB: PFxPix4;
  DRow: PFxRow;
begin
  W := Src.Width; H := Src.Height;
  if (W = 0) or (H = 0) then Exit;
  if Radius < 1 then
  begin
    Dst.Assign(Src);
    Exit;
  end;
  FxMedHistInit(Hist);
  Rows := RowTable(Src);
  SetLength(YIdx, 2 * Radius + 1);
  Half := Sqr(2 * Radius + 1) div 2;
  for Y := 0 to H - 1 do
  begin
    for K := -Radius to Radius do
      YIdx[K + Radius] := ClampI(Y + K, 0, H - 1);
    FillChar(Hist[0], Length(Hist) * SizeOf(Integer), 0);
    {$IFDEF FX16}
    FillChar(HistC, SizeOf(HistC), 0);
    {$ENDIF}
    for Ch := 0 to 3 do
    begin
      Med[Ch] := 0; Lt[Ch] := 0;
    end;
    for Col := -Radius to Radius do
    begin
      V := ClampI(Col, 0, W - 1);
      for K := 0 to 2 * Radius do
      begin
        PB := PFxPix4(@Rows[YIdx[K]]^[V]);
        for Ch := 0 to 3 do
        begin
          Inc(Hist[(Ch shl FXBITS) + PB^[Ch]]);
          {$IFDEF FX16}
          Inc(HistC[(Ch shl 8) + (PB^[Ch] shr 8)]);
          {$ENDIF}
        end;
      end;
    end;
    DRow := Dst.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      for Ch := 0 to 3 do
      begin
        HB := Ch shl FXBITS;
        {$IFDEF FX16}
        CB := Ch shl 8;
        while Lt[Ch] > Half do
        begin
          if ((Med[Ch] and 255) = 0) and (Med[Ch] > 0) and
             (Lt[Ch] - HistC[CB + (Med[Ch] shr 8) - 1] > Half) then
          begin
            Dec(Lt[Ch], HistC[CB + (Med[Ch] shr 8) - 1]);
            Dec(Med[Ch], 256);
          end
          else
          begin
            Dec(Med[Ch]);
            Dec(Lt[Ch], Hist[HB + Med[Ch]]);
          end;
        end;
        while Lt[Ch] + Hist[HB + Med[Ch]] <= Half do
        begin
          if ((Med[Ch] and 255) = 0) and (Lt[Ch] + HistC[CB + (Med[Ch] shr 8)] <= Half) then
          begin
            Inc(Lt[Ch], HistC[CB + (Med[Ch] shr 8)]);
            Inc(Med[Ch], 256);
          end
          else
          begin
            Inc(Lt[Ch], Hist[HB + Med[Ch]]);
            Inc(Med[Ch]);
          end;
        end;
        {$ELSE}
        while Lt[Ch] > Half do
        begin
          Dec(Med[Ch]);
          Dec(Lt[Ch], Hist[HB + Med[Ch]]);
        end;
        while Lt[Ch] + Hist[HB + Med[Ch]] <= Half do
        begin
          Inc(Lt[Ch], Hist[HB + Med[Ch]]);
          Inc(Med[Ch]);
        end;
        {$ENDIF}
        PFxPix4(@DRow^[X])^[Ch] := Med[Ch];
      end;
      if X < W - 1 then
      begin
        ColSub := Max(X - Radius, 0);
        ColAdd := Min(X + Radius + 1, W - 1);
        for K := 0 to 2 * Radius do
        begin
          PB := PFxPix4(@Rows[YIdx[K]]^[ColSub]);
          for Ch := 0 to 3 do
          begin
            V := PB^[Ch];
            Dec(Hist[(Ch shl FXBITS) + V]);
            {$IFDEF FX16}
            Dec(HistC[(Ch shl 8) + (V shr 8)]);
            {$ENDIF}
            if V < Med[Ch] then Dec(Lt[Ch]);
          end;
          PB := PFxPix4(@Rows[YIdx[K]]^[ColAdd]);
          for Ch := 0 to 3 do
          begin
            V := PB^[Ch];
            Inc(Hist[(Ch shl FXBITS) + V]);
            {$IFDEF FX16}
            Inc(HistC[(Ch shl 8) + (V shr 8)]);
            {$ENDIF}
            if V < Med[Ch] then Inc(Lt[Ch]);
          end;
        end;
      end;
    end;
    Prog(Y, H);
  end;
end;

procedure MakePosterLut(N: Integer; var L: TFxLut);
var
  I: Integer;
begin
  if N < 2 then N := 2;
  if N > 256 then N := 256;
  FxLutInit(L);
  for I := 0 to FXMAX do
    L[I] := ClampFxI(Round(Round(I * (N - 1) / FXMAX) * FXMAX / (N - 1)));
end;

(* Posterize: N equal bands of the input, as Photoshop *)
procedure MakeBandLut(N: Integer; var L: TFxLut);
var
  I: Integer;
begin
  if N < 2 then N := 2;
  if N > 256 then N := 256;
  FxLutInit(L);
  for I := 0 to FXMAX do
    L[I] := ClampFxI(Round(Min(N - 1, (Int64(I) * N * 255) div (Int64(FXMAX) * 256)) * FXMAX / (N - 1)));
end;

procedure CombinedHistogram(R: TFxRaster; var Hist: array of Integer; out Total: Integer);
var
  X, Y: Integer;
  Row: PFxRow;
begin
  for X := 0 to FXMAX do Hist[X] := 0;
  Total := 0;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
      if Row^[X].A > 0 then
      begin
        Inc(Hist[Row^[X].R]); Inc(Hist[Row^[X].G]); Inc(Hist[Row^[X].B]);
        Inc(Total, 3);
      end;
  end;
end;

procedure FltEqualize(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Hist: TFxHist;
  L: TFxLut;
  I, Total, Cum, CMin: Integer;
begin
  FxHistInit(Hist);
  FxLutInit(L);
  CombinedHistogram(R, Hist, Total);
  if Total = 0 then Exit;
  CMin := 0;
  for I := 0 to FXMAX do
    if Hist[I] > 0 then
    begin
      CMin := Hist[I];
      Break;
    end;
  if Total - CMin <= 0 then Exit;
  Cum := 0;
  for I := 0 to FXMAX do
  begin
    Inc(Cum, Hist[I]);
    L[I] := ClampFxI(Round((Cum - CMin) / (Total - CMin) * FXMAX));
  end;
  ApplyLut(R, L, L, L);
end;

procedure FltAutoContrast(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Hist: TFxHist;
  L: TFxLut;
  I, Total, Cum, Lo, Hi, Clip: Integer;
begin
  FxHistInit(Hist);
  FxLutInit(L);
  CombinedHistogram(R, Hist, Total);
  if Total = 0 then Exit;
  Clip := Round(Total * P[0] / 100);
  Lo := 0; Cum := 0;
  for I := 0 to FXMAX do
  begin
    Inc(Cum, Hist[I]);
    if Cum > Clip then
    begin
      Lo := I;
      Break;
    end;
  end;
  Hi := FXMAX; Cum := 0;
  for I := FXMAX downto 0 do
  begin
    Inc(Cum, Hist[I]);
    if Cum > Clip then
    begin
      Hi := I;
      Break;
    end;
  end;
  if Hi <= Lo then Exit;
  for I := 0 to FXMAX do
    L[I] := ClampFxI(Round(TFxAcc(I - Lo) * FXMAX / (Hi - Lo)));
  ApplyLut(R, L, L, L);
end;

(* ======================================================================
   BLUR
   ====================================================================== *)

procedure FltGaussian(R: TFxRaster; const P: TFParams; const C: TPixel);
begin
  GaussianBlurRaster(R, P[0]);
end;

procedure FltBoxBlur(R: TFxRaster; const P: TFParams; const C: TPixel);
begin
  BoxBlurRaster(R, Round(P[0]));
end;

(* Writes an alpha-weighted average into Dst *)
procedure StoreAvg(var Dst: TFxPixel; SR, SG, SB, SA, N: TFxAcc); inline;
begin
  if (SA = 0) or (N = 0) then
  begin
    Dst := FxTransparent;
    Exit;
  end;
  Dst.R := ClampFxI((SR + SA div 2) div SA);
  Dst.G := ClampFxI((SG + SA div 2) div SA);
  Dst.B := ClampFxI((SB + SA div 2) div SA);
  Dst.A := ClampFxI((SA + N div 2) div N);
end;

procedure FltMotionBlur(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  Rows: TFxRowTable;
  OX, OY: TIntArr;
  W, H, X, Y, I, N: Integer;
  SR, SG, SB, SA, A: TFxAcc;
  Ang, Dist, T: Single;
  Q: TFxPixel;
  DRow: PFxRow;
begin
  W := R.Width; H := R.Height;
  Ang := P[0] * Pi / 180;
  Dist := P[1];
  N := ClampI(Round(Dist) + 1, 2, 64);
  SetLength(OX, N); SetLength(OY, N);
  for I := 0 to N - 1 do
  begin
    T := (I / (N - 1) - 0.5) * Dist;
    OX[I] := Round(Cos(Ang) * T);
    OY[I] := Round(-Sin(Ang) * T);
  end;
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        SR := 0; SG := 0; SB := 0; SA := 0;
        for I := 0 to N - 1 do
        begin
          Q := Rows[ClampI(Y + OY[I], 0, H - 1)]^[ClampI(X + OX[I], 0, W - 1)];
          A := Q.A;
          Inc(SA, A); Inc(SR, Q.R * A); Inc(SG, Q.G * A); Inc(SB, Q.B * A);
        end;
        StoreAvg(DRow^[X], SR, SG, SB, SA, N);
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltZoomBlur(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  Rows: TFxRowTable;
  W, H, X, Y, I, N, SXi, SYi: Integer;
  SR, SG, SB, SA, A: TFxAcc;
  Amt, CX, CY, DX, DY: Single;
  Scale: TSingleArr;
  Q: TFxPixel;
  DRow: PFxRow;
begin
  W := R.Width; H := R.Height;
  Amt := P[0] / 100;
  CX := P[1] / 100 * W; CY := P[2] / 100 * H;
  N := ClampI(Round(P[0] / 2) + 4, 4, 40);
  SetLength(Scale, N);
  for I := 0 to N - 1 do Scale[I] := 1 - Amt * I / N;
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      DRow := R.Scanline(Y);
      DY := Y + 0.5 - CY;
      for X := 0 to W - 1 do
      begin
        DX := X + 0.5 - CX;
        SR := 0; SG := 0; SB := 0; SA := 0;
        for I := 0 to N - 1 do
        begin
          (* sample points lie between the centre and the pixel, so they are
             inside the image unless the centre is outside; Trunc is safe after clamping *)
          SXi := Trunc(ClampF(CX + DX * Scale[I], 0, W - 1));
          SYi := Trunc(ClampF(CY + DY * Scale[I], 0, H - 1));
          Q := Rows[SYi]^[SXi];
          A := Q.A;
          Inc(SA, A); Inc(SR, Q.R * A); Inc(SG, Q.G * A); Inc(SB, Q.B * A);
        end;
        StoreAvg(DRow^[X], SR, SG, SB, SA, N);
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

(* Surface blur: neighbours whose colour is within Threshold contribute with
   a triangular weight, so edges stay sharp *)
procedure FltSmartBlur(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  Rows: TFxRowTable;
  W, H, X, Y, KX, KY, Rad, Step, Thr, D, Wt: Integer;
  SW, SR, SG, SB, SA: TFxAcc;
  Ct, Q: TFxPixel;
  DRow, SRow: PFxRow;
begin
  W := R.Width; H := R.Height;
  Rad := Max(1, Round(P[0]));
  Thr := Max(1, Round(P[1] * 2.55 * FXS));
  Step := Max(1, Rad div 4);
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        Ct := Rows[Y]^[X];
        SW := 0; SR := 0; SG := 0; SB := 0; SA := 0;
        KY := -Rad;
        while KY <= Rad do
        begin
          SRow := Rows[ClampI(Y + KY, 0, H - 1)];
          KX := -Rad;
          while KX <= Rad do
          begin
            Q := SRow^[ClampI(X + KX, 0, W - 1)];
            D := Max(Abs(Q.R - Ct.R), Max(Abs(Q.G - Ct.G), Abs(Q.B - Ct.B)));
            D := Max(D, Abs(Q.A - Ct.A));
            Wt := Thr - D;
            if Wt > 0 then
            begin
              Inc(SW, Wt);
              Inc(SR, TFxAcc(Q.R) * Wt); Inc(SG, TFxAcc(Q.G) * Wt); Inc(SB, TFxAcc(Q.B) * Wt); Inc(SA, TFxAcc(Q.A) * Wt);
            end;
            Inc(KX, Step);
          end;
          Inc(KY, Step);
        end;
        if SW > 0 then
        begin
          DRow^[X].R := (SR + SW div 2) div SW;
          DRow^[X].G := (SG + SW div 2) div SW;
          DRow^[X].B := (SB + SW div 2) div SW;
          DRow^[X].A := (SA + SW div 2) div SW;
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltMedian(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
begin
  Src := R.Clone;
  try
    MedianRaster(Src, R, Round(P[0]));
  finally
    Src.Free;
  end;
end;

(* ======================================================================
   SHARPEN
   ====================================================================== *)

procedure FltSharpen(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  Rows: TFxRowTable;
  W, H, X, Y, XM, XP, K, Ch, V: Integer;
  RM, R0, RP, DRow: PFxRow;
begin
  W := R.Width; H := R.Height;
  K := Round(P[0] * 256 / 100);
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      RM := Rows[Max(Y - 1, 0)]; R0 := Rows[Y]; RP := Rows[Min(Y + 1, H - 1)];
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        XM := Max(X - 1, 0); XP := Min(X + 1, W - 1);
        for Ch := 0 to 2 do
        begin
          V := PFxPix4(@R0^[X])^[Ch];
          V := V + ((4 * V - PFxPix4(@RM^[X])^[Ch] - PFxPix4(@RP^[X])^[Ch] -
            PFxPix4(@R0^[XM])^[Ch] - PFxPix4(@R0^[XP])^[Ch]) * K) div 256;
          PFxPix4(@DRow^[X])^[Ch] := ClampFxI(V);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltUnsharp(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Bl: TFxRaster;
  W, H, X, Y, Ch, V, D, Thr: Integer;
  Amt: Single;
  DRow, BRow: PFxRow;
begin
  W := R.Width; H := R.Height;
  Amt := P[1] / 100;
  Thr := FxThrGE(Round(P[2]));
  Bl := R.Clone;
  try
    GaussianBlurRaster(Bl, P[0]);
    for Y := 0 to H - 1 do
    begin
      DRow := R.Scanline(Y); BRow := Bl.Scanline(Y);
      for X := 0 to W - 1 do
        for Ch := 0 to 2 do
        begin
          V := PFxPix4(@DRow^[X])^[Ch];
          D := V - PFxPix4(@BRow^[X])^[Ch];
          if Abs(D) >= Thr then
            PFxPix4(@DRow^[X])^[Ch] := ClampFx(V + D * Amt);
        end;
      Prog(Y, H);
    end;
  finally
    Bl.Free;
  end;
end;

(* ======================================================================
   EDGE
   ====================================================================== *)

procedure FltFindEdges(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Pl, Mg: TFxPlane;
  W, H, X, Y, Ch: Integer;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  for Ch := 0 to 2 do
  begin
    Pl := ChannelPlane(R, Ch);
    Mg := SobelMagPlane(Pl, W, H, 0.5);
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
        PFxPix4(@Row^[X])^[Ch] := FXMAX - Mg[Y * W + X];
    end;
    Prog(Ch + 1, 3);
  end;
end;

procedure FltEmboss(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Pl: TFxPlane;
  W, H, X, Y, XM, XP, YM, Y0, YP, GX, GY: Integer;
  CA, SA, Depth: Single;
  Row: PFxRow;
  V: TFxChan;
begin
  W := R.Width; H := R.Height;
  CA := Cos(P[0] * Pi / 180); SA := -Sin(P[0] * Pi / 180);
  Depth := P[1] / 8;
  Pl := LuminancePlane(R);
  for Y := 0 to H - 1 do
  begin
    YM := Max(Y - 1, 0) * W; Y0 := Y * W; YP := Min(Y + 1, H - 1) * W;
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      XM := Max(X - 1, 0); XP := Min(X + 1, W - 1);
      GX := (Pl[YM + XP] + 2 * Pl[Y0 + XP] + Pl[YP + XP]) -
            (Pl[YM + XM] + 2 * Pl[Y0 + XM] + Pl[YP + XM]);
      GY := (Pl[YP + XM] + 2 * Pl[YP + X] + Pl[YP + XP]) -
            (Pl[YM + XM] + 2 * Pl[YM + X] + Pl[YM + XP]);
      (* surfaces rising toward the light are lit *)
      V := ClampFx(128 * FXS - (GX * CA + GY * SA) * Depth);
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, H);
  end;
end;

procedure FltOutline(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Pl: TFxPlane;
  W, H, X, Y, Lvl: Integer;
  Row: PFxRow;
  B0, BR, BD: Boolean;
  V: TFxChan;
begin
  W := R.Width; H := R.Height;
  Lvl := FxThrGE(Round(P[0]));
  Pl := LuminancePlane(R);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      B0 := Pl[Y * W + X] >= Lvl;
      BR := Pl[Y * W + Min(X + 1, W - 1)] >= Lvl;
      BD := Pl[Min(Y + 1, H - 1) * W + X] >= Lvl;
      if (B0 <> BR) or (B0 <> BD) then V := 0 else V := FXMAX;
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, H);
  end;
end;

procedure FltLaplacian(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  Rows: TFxRowTable;
  W, H, X, Y, XM, XP, Ch, V: Integer;
  S: Single;
  RM, R0, RP, DRow: PFxRow;
begin
  W := R.Width; H := R.Height;
  S := P[0];
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      RM := Rows[Max(Y - 1, 0)]; R0 := Rows[Y]; RP := Rows[Min(Y + 1, H - 1)];
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        XM := Max(X - 1, 0); XP := Min(X + 1, W - 1);
        for Ch := 0 to 2 do
        begin
          V := 4 * PFxPix4(@R0^[X])^[Ch] - PFxPix4(@RM^[X])^[Ch] - PFxPix4(@RP^[X])^[Ch] -
            PFxPix4(@R0^[XM])^[Ch] - PFxPix4(@R0^[XP])^[Ch];
          PFxPix4(@DRow^[X])^[Ch] := ClampFx(Abs(V) * S);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

(* ======================================================================
   NOISE
   ====================================================================== *)

procedure FltAddNoise(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  X, Y, Ch: Integer;
  Row: PFxRow;
  Sigma, N: Single;
  Mono: Boolean;
begin
  GSeed := 2463534242;
  Sigma := P[0] * 1.28 * FXS;
  Mono := P[1] >= 0.5;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      if Mono then
      begin
        N := (RandF + RandF + RandF - 1.5) * 2 * Sigma;
        Row^[X].R := ClampFx(Row^[X].R + N);
        Row^[X].G := ClampFx(Row^[X].G + N);
        Row^[X].B := ClampFx(Row^[X].B + N);
      end
      else
        for Ch := 0 to 2 do
        begin
          N := (RandF + RandF + RandF - 1.5) * 2 * Sigma;
          PFxPix4(@Row^[X])^[Ch] := ClampFx(PFxPix4(@Row^[X])^[Ch] + N);
        end;
    end;
    Prog(Y, R.Height);
  end;
end;

(* Replaces pixels by their 3x3 median except on strong edges *)
procedure FltDespeckle(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Med: TFxRaster;
  E: TFxPlane;
  W, H, X, Y, Thr: Integer;
  Row, MRow: PFxRow;
begin
  W := R.Width; H := R.Height;
  Thr := FxThrGE(Round(P[0]));
  E := SobelMagPlane(LuminancePlane(R), W, H, 0.25);
  Med := TFxRaster.Create(W, H);
  try
    MedianRaster(R, Med, 1);
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y); MRow := Med.Scanline(Y);
      for X := 0 to W - 1 do
        if E[Y * W + X] < Thr then Row^[X] := MRow^[X];
    end;
  finally
    Med.Free;
  end;
end;

procedure FltDustScratches(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Med: TFxRaster;
  W, H, X, Y, Thr, D: Integer;
  Row, MRow: PFxRow;
  A, B: TFxPixel;
begin
  W := R.Width; H := R.Height;
  Thr := FxThrGT(Round(P[1]));
  Med := TFxRaster.Create(W, H);
  try
    MedianRaster(R, Med, Round(P[0]));
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y); MRow := Med.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        A := Row^[X]; B := MRow^[X];
        D := Max(Abs(A.R - B.R), Max(Abs(A.G - B.G), Abs(A.B - B.B)));
        if D > Thr then Row^[X] := B;
      end;
    end;
  finally
    Med.Free;
  end;
end;

(* ======================================================================
   ARTISTIC
   ====================================================================== *)

procedure FltOilPaint(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  Rows: TFxRowTable;
  Lv: TBytePlane;
  Cnt, SR, SG, SB: array[0..63] of Integer;
  YIdx: TIntArr;
  W, H, X, Y, K, Rad, Levels, Col, I, Best, L: Integer;
  DRow: PFxRow;
  Q: TFxPixel;

  procedure AddCol(CX, Sign: Integer);
  var
    J, YY, LL: Integer;
    QQ: TFxPixel;
  begin
    for J := 0 to 2 * Rad do
    begin
      YY := YIdx[J];
      QQ := Rows[YY]^[CX];
      LL := Lv[YY * W + CX];
      Inc(Cnt[LL], Sign);
      Inc(SR[LL], Sign * QQ.R); Inc(SG[LL], Sign * QQ.G); Inc(SB[LL], Sign * QQ.B);
    end;
  end;

begin
  W := R.Width; H := R.Height;
  Rad := Max(1, Round(P[0]));
  Levels := ClampI(Round(P[1]), 2, 64);
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    SetLength(Lv, W * H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        Q := Rows[Y]^[X];
        Lv[Y * W + X] := (FxLum(Q) * Levels) div (256 * FXS); (* 16 bits: the same bins as v * 257 *)
      end;
    SetLength(YIdx, 2 * Rad + 1);
    for Y := 0 to H - 1 do
    begin
      for K := -Rad to Rad do YIdx[K + Rad] := ClampI(Y + K, 0, H - 1);
      for I := 0 to 63 do
      begin
        Cnt[I] := 0; SR[I] := 0; SG[I] := 0; SB[I] := 0;
      end;
      for Col := -Rad to Rad do AddCol(ClampI(Col, 0, W - 1), 1);
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        Best := 0;
        for L := 1 to Levels - 1 do
          if Cnt[L] > Cnt[Best] then Best := L;
        if Cnt[Best] > 0 then
        begin
          DRow^[X].R := SR[Best] div Cnt[Best];
          DRow^[X].G := SG[Best] div Cnt[Best];
          DRow^[X].B := SB[Best] div Cnt[Best];
        end;
        if X < W - 1 then
        begin
          AddCol(Max(X - Rad, 0), -1);
          AddCol(Min(X + Rad + 1, W - 1), 1);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltWatercolor(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  E: TFxPlane;
  W, H, X, Y, Ch, V, Q: Integer;
  F, EI: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  EI := P[1] / 100;
  Src := R.Clone;
  try
    MedianRaster(Src, R, Max(1, Round(P[0])));
  finally
    Src.Free;
  end;
  GaussianBlurRaster(R, 0.8);
  E := SobelMagPlane(LuminancePlane(R), W, H, 1 / 400 * 255);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      F := 1 - EI * E[Y * W + X] / FXMAX * 0.7;
      for Ch := 0 to 2 do
      begin
        V := PFxPix4(@Row^[X])^[Ch];
        Q := Round(V / (24 * FXS)) * (24 * FXS);
        V := (V + Q) div 2;
        PFxPix4(@Row^[X])^[Ch] := ClampFx(V * F + (1 - F) * 0.15 * V);
      end;
    end;
    Prog(Y, H);
  end;
end;

procedure FltPencilSketch(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  G, Inv: TFxPlane;
  L: TFxLut;
  W, H, X, Y, I, B: Integer;
  V: TFxAcc;
  Row: PFxRow;
  Ex: Single;
begin
  W := R.Width; H := R.Height;
  G := LuminancePlane(R);
  SetLength(Inv, W * H);
  for I := 0 to W * H - 1 do Inv[I] := FXMAX - G[I];
  BlurBytePlane(@Inv[0], W, H, Max(0.5, P[0]));
  Ex := 1 + P[1] / 50;
  FxLutInit(L);
  for I := 0 to FXMAX do L[I] := ClampFx(FXMAX * Power(I / FXMAX, Ex));
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      B := Inv[I];
      if B >= FXMAX then V := FXMAX else V := Min(TFxAcc(FXMAX), (TFxAcc(G[I]) * FXMAX) div (FXMAX - B));
      V := L[V];
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, H);
  end;
end;

procedure FltCharcoal(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  G, E: TFxPlane;
  W, H, X, Y, I, V: Integer;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  G := LuminancePlane(R);
  BlurBytePlane(@G[0], W, H, 0.5 + P[0] / 2);
  E := SobelMagPlane(G, W, H, P[1] / 4);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      V := FXMAX - E[I];
      V := (V * (100 + G[I] * 155 div FXMAX)) div 255;
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, H);
  end;
end;

procedure FltMosaic(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  W, H, S, BX, BY, X, Y, N: Integer;
  SR, SG, SB, SA, A: TFxAcc;
  Row: PFxRow;
  Avg: TFxPixel;
begin
  W := R.Width; H := R.Height;
  S := Max(2, Round(P[0]));
  BY := 0;
  while BY < H do
  begin
    BX := 0;
    while BX < W do
    begin
      SR := 0; SG := 0; SB := 0; SA := 0; N := 0;
      for Y := BY to Min(BY + S, H) - 1 do
      begin
        Row := R.Scanline(Y);
        for X := BX to Min(BX + S, W) - 1 do
        begin
          A := Row^[X].A;
          Inc(SA, A); Inc(SR, Row^[X].R * A); Inc(SG, Row^[X].G * A); Inc(SB, Row^[X].B * A);
          Inc(N);
        end;
      end;
      StoreAvg(Avg, SR, SG, SB, SA, N);
      for Y := BY to Min(BY + S, H) - 1 do
      begin
        Row := R.Scanline(Y);
        for X := BX to Min(BX + S, W) - 1 do Row^[X] := Avg;
      end;
      Inc(BX, S);
    end;
    Prog(BY, H);
    Inc(BY, S);
  end;
end;

procedure FltCrystallize(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  W, H, S, GW, GH, I, J, X, Y, CI, CJ, Best, Idx: Integer;
  SX, SY: TSingleArr;
  Site: TIntArr;
  SumR, SumG, SumB, SumA: TFxAccArr;
  Cnt: TIntArr;
  D, BestD, PX, PY: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  S := Max(3, Round(P[0]));
  GW := W div S + 1; GH := H div S + 1;
  SetLength(SX, GW * GH); SetLength(SY, GW * GH);
  GSeed := 88172645;
  for J := 0 to GH - 1 do
    for I := 0 to GW - 1 do
    begin
      SX[J * GW + I] := (I + 0.1 + 0.8 * RandF) * S;
      SY[J * GW + I] := (J + 0.1 + 0.8 * RandF) * S;
    end;
  SetLength(Site, W * H);
  SetLength(SumR, GW * GH); SetLength(SumG, GW * GH);
  SetLength(SumB, GW * GH); SetLength(SumA, GW * GH); SetLength(Cnt, GW * GH);
  for I := 0 to GW * GH - 1 do
  begin
    SumR[I] := 0; SumG[I] := 0; SumB[I] := 0; SumA[I] := 0; Cnt[I] := 0;
  end;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    PY := Y + 0.5;
    CJ := Y div S;
    for X := 0 to W - 1 do
    begin
      PX := X + 0.5;
      CI := X div S;
      Best := CJ * GW + CI;
      BestD := 1E30;
      for J := Max(CJ - 1, 0) to Min(CJ + 1, GH - 1) do
        for I := Max(CI - 1, 0) to Min(CI + 1, GW - 1) do
        begin
          Idx := J * GW + I;
          D := Sqr(SX[Idx] - PX) + Sqr(SY[Idx] - PY);
          if D < BestD then
          begin
            BestD := D;
            Best := Idx;
          end;
        end;
      Site[Y * W + X] := Best;
      Inc(SumR[Best], Row^[X].R); Inc(SumG[Best], Row^[X].G);
      Inc(SumB[Best], Row^[X].B); Inc(SumA[Best], Row^[X].A);
      Inc(Cnt[Best]);
    end;
    Prog(Y, 2 * H);
  end;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      Idx := Site[Y * W + X];
      Row^[X].R := SumR[Idx] div Cnt[Idx];
      Row^[X].G := SumG[Idx] div Cnt[Idx];
      Row^[X].B := SumB[Idx] div Cnt[Idx];
      Row^[X].A := SumA[Idx] div Cnt[Idx];
    end;
    Prog(H + Y, 2 * H);
  end;
end;

procedure FltCartoon(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  E: TFxPlane;
  L: TFxLut;
  W, H, X, Y, Thr: Integer;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  Thr := FxThrGT(Round(P[1]));
  GaussianBlurRaster(R, 1.5);
  E := SobelMagPlane(LuminancePlane(R), W, H, 0.25);
  MakePosterLut(Round(P[0]), L);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
      if E[Y * W + X] > Thr then
      begin
        Row^[X].R := 0; Row^[X].G := 0; Row^[X].B := 0;
      end
      else
      begin
        Row^[X].R := L[Row^[X].R];
        Row^[X].G := L[Row^[X].G];
        Row^[X].B := L[Row^[X].B];
      end;
    Prog(Y, H);
  end;
end;

procedure FltGlowingEdges(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Sm: TFxRaster;
  Pl, Mg: TFxPlane;
  W, H, X, Y, Ch: Integer;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  Sm := R.Clone;
  try
    if P[0] > 0 then GaussianBlurRaster(Sm, P[0]);
    for Ch := 0 to 2 do
    begin
      Pl := ChannelPlane(Sm, Ch);
      Mg := SobelMagPlane(Pl, W, H, P[1] / 4);
      for Y := 0 to H - 1 do
      begin
        Row := R.Scanline(Y);
        for X := 0 to W - 1 do
          PFxPix4(@Row^[X])^[Ch] := Mg[Y * W + X];
      end;
      Prog(Ch + 1, 3);
    end;
  finally
    Sm.Free;
  end;
end;

procedure FltHalftone(R: TFxRaster; const P: TFParams; const C: TPixel);
const
  ChAngle: array[0..2] of Single = (0, 75, 15); (* B, G, R screens relative to base *)
var
  Bl: TFxRaster;
  Rows: TFxRowTable;
  W, H, X, Y, Ch, NCh, SXi, SYi: Integer;
  S, U, V, CU, CV, CS, SN, Dist, Rad, Cov, Dark, CX, CY: Single;
  ACos, ASin: array[0..2] of Single;
  Color: Boolean;
  Row: PFxRow;
  Q: TFxPixel;
  Val: TFxChan;
begin
  W := R.Width; H := R.Height;
  S := Max(3, P[0]);
  Color := P[2] >= 0.5;
  if Color then NCh := 3 else NCh := 1;
  for Ch := 0 to 2 do
  begin
    if Color then
    begin
      ACos[Ch] := Cos((P[1] + ChAngle[Ch]) * Pi / 180);
      ASin[Ch] := Sin((P[1] + ChAngle[Ch]) * Pi / 180);
    end
    else
    begin
      ACos[Ch] := Cos(P[1] * Pi / 180);
      ASin[Ch] := Sin(P[1] * Pi / 180);
    end;
  end;
  Bl := R.Clone;
  try
    BoxBlurRaster(Bl, Max(1, Round(S / 2)));
    Rows := RowTable(Bl);
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
        for Ch := 0 to NCh - 1 do
        begin
          CS := ACos[Ch]; SN := ASin[Ch];
          U := (X + 0.5) * CS + (Y + 0.5) * SN;
          V := -(X + 0.5) * SN + (Y + 0.5) * CS;
          CU := (Floor(U / S) + 0.5) * S;
          CV := (Floor(V / S) + 0.5) * S;
          CX := CU * CS - CV * SN;
          CY := CU * SN + CV * CS;
          SXi := ClampI(Floor(CX), 0, W - 1);
          SYi := ClampI(Floor(CY), 0, H - 1);
          Q := Rows[SYi]^[SXi];
          if Color then Dark := (FXMAX - PFxPix4(@Q)^[Ch]) / FXMAX
          else Dark := (FXMAX - FxLum(Q)) / FXMAX;
          Rad := S * 0.7071 * Sqrt(Dark);
          Dist := Sqrt(Sqr(U - CU) + Sqr(V - CV));
          Cov := ClampF(Rad - Dist + 0.5, 0, 1);
          Val := ClampFx(FXMAX * (1 - Cov));
          if Color then PFxPix4(@Row^[X])^[Ch] := Val
          else
          begin
            Row^[X].R := Val; Row^[X].G := Val; Row^[X].B := Val;
          end;
        end;
      Prog(Y, H);
    end;
  finally
    Bl.Free;
  end;
end;

(* ======================================================================
   DISTORT (inverse mapping with bilinear sampling)
   ====================================================================== *)

procedure FltSwirl(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  W, H, X, Y: Integer;
  CX, CY, Rad, DX, DY, D, T, Th, CS, SN: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  CX := W / 2; CY := H / 2;
  Rad := Max(1, Min(W, H) / 2 * P[1] / 100);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        DX := X + 0.5 - CX; DY := Y + 0.5 - CY;
        D := Sqrt(DX * DX + DY * DY);
        if D < Rad then
        begin
          T := 1 - D / Rad;
          Th := P[0] * Pi / 180 * T * T;
          CS := Cos(Th); SN := Sin(Th);
          Row^[X] := Src.SampleBilinear(CX + DX * CS - DY * SN - 0.5, CY + DX * SN + DY * CS - 0.5);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltPinch(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  W, H, X, Y: Integer;
  CX, CY, Rad, DX, DY, D, E, RN, F: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  CX := W / 2; CY := H / 2;
  Rad := Max(1, Min(W, H) / 2);
  E := 1 - 0.5 * P[0] / 100;
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        DX := X + 0.5 - CX; DY := Y + 0.5 - CY;
        D := Sqrt(DX * DX + DY * DY);
        if (D < Rad) and (D > 1E-6) then
        begin
          RN := D / Rad;
          F := Power(RN, E) / RN;
          Row^[X] := Src.SampleBilinear(CX + DX * F - 0.5, CY + DY * F - 0.5);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltRipple(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  W, H, X, Y: Integer;
  A, L: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  A := P[0]; L := Max(2, P[1]);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
        Row^[X] := Src.SampleBilinear(X + A * Sin(2 * Pi * Y / L), Y + A * Sin(2 * Pi * X / L));
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltSpherize(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  W, H, X, Y: Integer;
  CX, CY, Rad, DX, DY, D, RN, RN2, A: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  CX := W / 2; CY := H / 2;
  Rad := Max(1, Min(W, H) / 2);
  A := P[0] / 100;
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        DX := X + 0.5 - CX; DY := Y + 0.5 - CY;
        D := Sqrt(DX * DX + DY * DY);
        if (D < Rad) and (D > 1E-6) then
        begin
          RN := D / Rad;
          if A >= 0 then RN2 := RN + A * (ArcSin(RN) * 2 / Pi - RN)
          else RN2 := RN - A * (Sin(RN * Pi / 2) - RN);
          Row^[X] := Src.SampleBilinear(CX + DX * RN2 / RN - 0.5, CY + DY * RN2 / RN - 0.5);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltPolar(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  W, H, X, Y: Integer;
  CX, CY, RMax, DX, DY, Th, Rr: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  CX := W / 2; CY := H / 2;
  RMax := Max(1, Min(W, H) / 2);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        if P[0] < 0.5 then
        begin
          (* rectangular to polar: rows become rings, columns become angles *)
          DX := X + 0.5 - CX; DY := Y + 0.5 - CY;
          Th := ArcTan2(DX, -DY);
          if Th < 0 then Th := Th + 2 * Pi;
          Rr := Sqrt(DX * DX + DY * DY);
          Row^[X] := Src.SampleBilinear(Th / (2 * Pi) * W - 0.5, Rr / RMax * H - 0.5);
        end
        else
        begin
          Th := (X + 0.5) / W * 2 * Pi;
          Rr := (Y + 0.5) / H * RMax;
          Row^[X] := Src.SampleBilinear(CX + Rr * Sin(Th) - 0.5, CY - Rr * Cos(Th) - 0.5);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltOffset(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  W, H, X, Y, OX, OY: Integer;
  Row, SRow: PFxRow;
begin
  W := R.Width; H := R.Height;
  OX := Round(W * P[0] / 100) mod W; if OX < 0 then Inc(OX, W);
  OY := Round(H * P[1] / 100) mod H; if OY < 0 then Inc(OY, H);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      SRow := Src.Scanline((Y - OY + H) mod H);
      for X := 0 to W - 1 do
        Row^[X] := SRow^[(X - OX + W) mod W];
    end;
  finally
    Src.Free;
  end;
end;

procedure FltTile(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Src: TFxRaster;
  W, H, X, Y, N: Integer;
  SY: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  N := Max(1, Round(P[0]));
  if N = 1 then Exit;
  Src := R.Clone;
  try
    (* pre-blur a little so the downscaled tiles do not alias badly *)
    if N > 2 then BoxBlurRaster(Src, N div 2);
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      SY := Frac((Y + 0.5) * N / H) * H - 0.5;
      for X := 0 to W - 1 do
        Row^[X] := Src.SampleBilinear(Frac((X + 0.5) * N / W) * W - 0.5, SY);
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

(* ======================================================================
   STYLIZE
   ====================================================================== *)

procedure FltSolarize(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  L: TFxLut;
  I, T: Integer;
begin
  T := FxThrGT(Round(P[0]));
  FxLutInit(L);
  for I := 0 to FXMAX do
    if I > T then L[I] := FXMAX - I else L[I] := I;
  ApplyLut(R, L, L, L);
end;

procedure FltBevel(R: TFxRaster; const P: TFParams; const C: TPixel);
const
  LX = -0.57735; LY = -0.57735; LZ = 0.57735;
var
  Hm: TFxPlane;
  W, H, X, Y, Ch, V: Integer;
  K, GX, GY, NL, Shade: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  if HasTransparency(R) then Hm := ChannelPlane(R, 3)
  else Hm := LuminancePlane(R);
  BlurBytePlane(@Hm[0], W, H, Max(0.5, P[0] / 2));
  K := P[1] / 1000 / FXS;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      if Row^[X].A = 0 then Continue;
      GX := (Hm[Y * W + Min(X + 1, W - 1)] - Hm[Y * W + Max(X - 1, 0)]) * 0.5 * K;
      GY := (Hm[Min(Y + 1, H - 1) * W + X] - Hm[Max(Y - 1, 0) * W + X]) * 0.5 * K;
      (* normal = (-GX, -GY, 1) normalised *)
      NL := Sqrt(GX * GX + GY * GY + 1);
      Shade := ((-GX) * LX + (-GY) * LY + LZ) / NL - LZ;
      Shade := ClampF(Shade * 2, -1, 1);
      if Shade = 0 then Continue;
      for Ch := 0 to 2 do
      begin
        V := PFxPix4(@Row^[X])^[Ch];
        if Shade > 0 then V := Round(V + (FXMAX - V) * Shade)
        else V := Round(V + V * Shade);
        PFxPix4(@Row^[X])^[Ch] := ClampFxI(V);
      end;
    end;
    Prog(Y, H);
  end;
end;

(* Puts a coloured layer with per-pixel alpha Under the raster *)
procedure CompositeUnder(R: TFxRaster; const Under: TFxPlane; const C: TPixel; Strength: Single);
var
  W, H, X, Y: Integer;
  SA, PA, OA, T: TFxAcc;
  Row: PFxRow;
  Px, CF: TFxPixel;
begin
  W := R.Width; H := R.Height;
  CF := FxColor(C);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      SA := Round(Under[Y * W + X] * Strength * C.A / 255);
      if SA > FXMAX then SA := FXMAX;
      if SA <= 0 then Continue;
      Px := Row^[X];
      PA := Px.A;
      if PA = FXMAX then Continue;
      T := (SA * (FXMAX - PA) + FXHALF) div FXMAX;
      OA := PA + T;
      if OA = 0 then Continue;
      Row^[X].R := ClampFxI((Px.R * PA + CF.R * T + OA div 2) div OA);
      Row^[X].G := ClampFxI((Px.G * PA + CF.G * T + OA div 2) div OA);
      Row^[X].B := ClampFxI((Px.B * PA + CF.B * T + OA div 2) div OA);
      Row^[X].A := ClampFxI(OA);
    end;
  end;
end;

procedure FltDropShadow(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Sh: TFxPlane;
  W, H, X, Y, OX, OY, SX, SY: Integer;
begin
  W := R.Width; H := R.Height;
  OX := Round(P[0]); OY := Round(P[1]);
  SetLength(Sh, W * H);
  for Y := 0 to H - 1 do
  begin
    SY := Y - OY;
    for X := 0 to W - 1 do
    begin
      SX := X - OX;
      if (SX >= 0) and (SY >= 0) and (SX < W) and (SY < H) then
        Sh[Y * W + X] := R.Scanline(SY)^[SX].A
      else
        Sh[Y * W + X] := 0;
    end;
  end;
  Prog(1, 3);
  if P[2] > 0 then BlurBytePlane(@Sh[0], W, H, P[2] / 2);
  Prog(2, 3);
  CompositeUnder(R, Sh, C, 1);
end;

procedure FltGlow(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  Pl: TFxPlane;
  W, H, X, Y, I, Ch: Integer;
  K, V: TFxAcc;
  Str: Single;
  Row: PFxRow;
  CF: TFxPixel;
begin
  W := R.Width; H := R.Height;
  Str := P[1] / 100;
  CF := FxColor(C);
  if HasTransparency(R) then
  begin
    (* outer glow around the opaque shape *)
    Pl := ChannelPlane(R, 3);
    BlurBytePlane(@Pl[0], W, H, Max(0.5, P[0] / 2));
    CompositeUnder(R, Pl, C, 2 * Str);
  end
  else
  begin
    (* opaque image: highlights bloom in the glow colour *)
    Pl := LuminancePlane(R);
    for I := 0 to W * H - 1 do
      Pl[I] := ClampFxI((Pl[I] - 150 * FXS) * 255 div 105);
    BlurBytePlane(@Pl[0], W, H, Max(0.5, P[0] / 2));
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        K := Round(Min(FXMAX, Pl[Y * W + X] * 2) * Str * C.A / 255);
        if K <= 0 then Continue;
        for Ch := 0 to 2 do
        begin
          V := PFxPix4(@Row^[X])^[Ch];
          (* screen with colour * K *)
          V := FXMAX - ((FXMAX - V) * (FXMAX - (PFxPix4(@CF)^[Ch] * K) div FXMAX)) div FXMAX;
          PFxPix4(@Row^[X])^[Ch] := ClampFxI(V);
        end;
      end;
    end;
  end;
end;

procedure FltVignette(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  W, H, X, Y: Integer;
  Amt, St, HX, HY, ND, T, F: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  Amt := P[0] / 100;
  St := ClampF(P[1] / 100, 0, 0.99);
  HX := Max(0.5, W / 2); HY := Max(0.5, H / 2);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      ND := Sqrt(Sqr((X + 0.5 - HX) / HX) + Sqr((Y + 0.5 - HY) / HY)) / Sqrt(2);
      T := ClampF((ND - St) / (1 - St), 0, 1);
      T := T * T * (3 - 2 * T);
      F := 1 - Amt * T;
      Row^[X].R := ClampFx(Row^[X].R * F);
      Row^[X].G := ClampFx(Row^[X].G * F);
      Row^[X].B := ClampFx(Row^[X].B * F);
    end;
    Prog(Y, H);
  end;
end;

procedure FltLensFlare(R: TFxRaster; const P: TFParams; const C: TPixel);
const
  GhostT: array[0..4] of Single = (0.4, 0.7, 1.2, 1.5, 1.9);
  GhostR: array[0..4] of Single = (0.03, 0.06, 0.02, 0.08, 0.045);
  GhostCR: array[0..4] of Single = (0.4, 1.0, 0.3, 0.5, 1.0);
  GhostCG: array[0..4] of Single = (0.8, 0.6, 1.0, 0.7, 0.4);
  GhostCB: array[0..4] of Single = (1.0, 0.3, 0.5, 1.0, 0.3);
var
  W, H, X, Y, G: Integer;
  B, FX, FY, S, DX, DY, D, D2, Core, Glow, Ring, Ray, AR, AG, AB, GD2, GV: Single;
  ZC, ZS, Z2C, Z2S, Z4C, Z4S, Z8C, Z8S, C12, T, T2, T4, T8: Single;
  CoreR2, RingR, RingW, GlowK, RayK: Single;
  GX, GY, GR2: array[0..4] of Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  B := P[0] / 100;
  FX := P[1] / 100 * W; FY := P[2] / 100 * H;
  S := Max(4, Min(W, H));
  CoreR2 := 2 * Sqr(S * 0.03);
  RingR := S * 0.22; RingW := S * 0.012;
  GlowK := 1 / (S * 0.12); RayK := 1 / (S * 0.25);
  for G := 0 to 4 do
  begin
    (* ghosts sit on the line from the flare through the image centre *)
    GX[G] := FX + (W / 2 - FX) * GhostT[G];
    GY[G] := FY + (H / 2 - FY) * GhostT[G];
    GR2[G] := Sqr(S * GhostR[G]);
  end;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      DX := X + 0.5 - FX; DY := Y + 0.5 - FY;
      D2 := DX * DX + DY * DY;
      D := Sqrt(D2);
      if D2 < CoreR2 * 12 then Core := Exp(-D2 / CoreR2) else Core := 0;
      Glow := 0.55 * Exp(-D * GlowK);
      T := (D - RingR) / RingW;
      if Abs(T) < 4 then Ring := 0.25 * Exp(-T * T) else Ring := 0;
      (* rays: ((1 + cos 12a) / 2)^24, cos 12a from repeated squaring of the unit vector *)
      if D > 1E-6 then
      begin
        ZC := DX / D; ZS := DY / D;
        Z2C := ZC * ZC - ZS * ZS; Z2S := 2 * ZC * ZS;
        Z4C := Z2C * Z2C - Z2S * Z2S; Z4S := 2 * Z2C * Z2S;
        Z8C := Z4C * Z4C - Z4S * Z4S; Z8S := 2 * Z4C * Z4S;
        C12 := Z8C * Z4C - Z8S * Z4S;
      end
      else
        C12 := 1;
      T := 0.5 + 0.5 * C12;
      T2 := T * T; T4 := T2 * T2; T8 := T4 * T4;
      Ray := T8 * T8 * T8 * 0.45 * Exp(-D * RayK);
      AR := Core + Glow + Ray + Ring * 0.6;
      AG := Core + Glow * 0.85 + Ray + Ring * 0.9;
      AB := Core + Glow * 0.6 + Ray * 0.9 + Ring;
      for G := 0 to 4 do
      begin
        GD2 := Sqr(X + 0.5 - GX[G]) + Sqr(Y + 0.5 - GY[G]);
        if GD2 < GR2[G] then
        begin
          GV := 0.25 * Sqrt(1 - Sqrt(GD2 / GR2[G]));
          AR := AR + GV * GhostCR[G]; AG := AG + GV * GhostCG[G]; AB := AB + GV * GhostCB[G];
        end;
      end;
      Row^[X].R := ClampFx(Row^[X].R + AR * FXMAX * B);
      Row^[X].G := ClampFx(Row^[X].G + AG * FXMAX * B);
      Row^[X].B := ClampFx(Row^[X].B + AB * FXMAX * B);
    end;
    Prog(Y, H);
  end;
end;

function CanvasHeight(X, Y, Per: Integer): Single;
var
  I, J: Integer;
  FX, FY: Single;
begin
  X := X + Per * 4096; Y := Y + Per * 4096;
  I := X div Per; J := Y div Per;
  FX := ((X mod Per) + 0.5) / Per;
  FY := ((Y mod Per) + 0.5) / Per;
  if Odd(I + J) then Result := Sin(Pi * FX) else Result := Sin(Pi * FY);
  Result := Result + ((HashXY(X, Y) and 255) / 255 - 0.5) * 0.3;
end;

procedure FltTexture(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  W, H, X, Y, Per: Integer;
  Dp, S: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  Dp := P[0] / 100;
  Per := Max(2, Round(P[1] * 2));
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      S := (CanvasHeight(X, Y, Per) - CanvasHeight(X - 1, Y - 1, Per)) * Dp * 90;
      Row^[X].R := ClampFx(Row^[X].R + S * FXS);
      Row^[X].G := ClampFx(Row^[X].G + S * FXS);
      Row^[X].B := ClampFx(Row^[X].B + S * FXS);
    end;
    Prog(Y, H);
  end;
end;

(* ======================================================================
   WEB
   ====================================================================== *)

procedure FltButtonBevel(R: TFxRaster; const P: TFParams; const C: TPixel);
var
  W, H, X, Y, Ch, V, DL, DT, DR, DB, M: Integer;
  BW, K, T: Single;
  Light: Boolean;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  BW := Max(1, P[0]);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      DL := X; DT := Y; DR := W - 1 - X; DB := H - 1 - Y;
      M := Min(Min(DL, DT), Min(DR, DB));
      if M >= BW then Continue;
      (* top/left faces are lit, bottom/right faces are shaded *)
      Light := Min(DL, DT) <= Min(DR, DB);
      if (DT = M) and (DR < DT) then Light := False;
      if (DL = M) and (DB < DL) then Light := False;
      T := 1 - (M + 0.5) / BW;
      K := P[1] / 100 * (0.55 + 0.45 * T);
      for Ch := 0 to 2 do
      begin
        V := PFxPix4(@Row^[X])^[Ch];
        if Light then V := Round(V + (FXMAX - V) * K) else V := Round(V * (1 - K));
        PFxPix4(@Row^[X])^[Ch] := ClampFxI(V);
      end;
    end;
    Prog(Y, H);
  end;
end;

procedure FltWebSafe(R: TFxRaster; const P: TFParams; const C: TPixel);
const
  Bayer: array[0..3, 0..3] of Integer = ((0, 8, 2, 10), (12, 4, 14, 6), (3, 11, 1, 9), (15, 7, 13, 5));
var
  W, H, X, Y, Ch: Integer;
  Dither: Boolean;
  D: Single;
  Row: PFxRow;
begin
  W := R.Width; H := R.Height;
  Dither := P[0] >= 0.5;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      if Dither then D := ((Bayer[Y and 3, X and 3] + 0.5) / 16 - 0.5) * 51 else D := 0;
      for Ch := 0 to 2 do
        PFxPix4(@Row^[X])^[Ch] := ClampI(Round((PFxPix4(@Row^[X])^[Ch] + D * FXS) / (51 * FXS)), 0, 5) * (51 * FXS);
    end;
    Prog(Y, H);
  end;
end;

