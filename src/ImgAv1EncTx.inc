(* ImgAv1EncTx.inc - part of ImgAv1Enc.pas.
   Forward transforms. The decoder's inverse 1D transforms (7.13.2) compute
   x[n] = Sum_k X[k] * A[k][n] with A = Sqrt(N / 2) * (orthonormal basis):
     DCT:     A[k][n] = c(k) * cos(pi * (2n + 1) * k / (2N)), c(0) = 1/Sqrt(2)
     ADST4:   A[k][n] = 2 * Sqrt(2) / 3 * sin(pi * (2k + 1) * (n + 1) / 9)
     ADST8/16 A[k][n] = sin(pi * (2n + 1) * (2k + 1) / (4N))
     IDTX:    A[k][n] = Sqrt(N / 2) * [k = n]
   and the 2D process (7.13.3) scales by 2^-(rowShift + 4) and by 1/Sqrt(2)
   for 2:1 rectangles. The forward transform here is the exact (real valued)
   inverse of that linear map; the integer inverse of the decoder then
   reproduces the residual up to its rounding. WHT (lossless) is exact. *)

const
  TX1D_DCT = 0;
  TX1D_ADST = 1;
  TX1D_FLIPADST = 2;
  TX1D_IDTX = 3;

  (* vertical (column) and horizontal (row) 1D type of each TxType *)
  TxTypeCol: array[0..15] of Byte = (
    TX1D_DCT, TX1D_ADST, TX1D_DCT, TX1D_ADST, TX1D_FLIPADST, TX1D_DCT,
    TX1D_FLIPADST, TX1D_ADST, TX1D_FLIPADST, TX1D_IDTX, TX1D_DCT, TX1D_IDTX,
    TX1D_ADST, TX1D_IDTX, TX1D_FLIPADST, TX1D_IDTX);
  TxTypeRow: array[0..15] of Byte = (
    TX1D_DCT, TX1D_DCT, TX1D_ADST, TX1D_ADST, TX1D_DCT, TX1D_FLIPADST,
    TX1D_FLIPADST, TX1D_FLIPADST, TX1D_ADST, TX1D_IDTX, TX1D_IDTX, TX1D_DCT,
    TX1D_IDTX, TX1D_ADST, TX1D_IDTX, TX1D_FLIPADST);

type
  TAv1Basis = array of Double;      (* [k * N + n] *)
  TAv1BasisSet = array[0..3, 2..6] of TAv1Basis;

var
  GBasis: TAv1BasisSet;   (* [1D type (DCT, ADST, -, IDTX)][log2 N] = (2/N) * A *)
  GBasisReady: Boolean = False;

procedure InitBasis;
var
  T, L, N, K, I: Integer;
  V, Ck: Double;
begin
  if GBasisReady then
    Exit;
  for T := 0 to 3 do
    for L := 2 to 6 do
    begin
      N := 1 shl L;
      SetLength(GBasis[T, L], 0);
      if T = TX1D_FLIPADST then
        Continue;
      if (T = TX1D_ADST) and (L > 4) then
        Continue;
      if (T = TX1D_IDTX) and (L > 5) then
        Continue;
      SetLength(GBasis[T, L], N * N);
      for K := 0 to N - 1 do
        for I := 0 to N - 1 do
        begin
          case T of
            TX1D_DCT:
              begin
                if K = 0 then Ck := Sqrt(0.5) else Ck := 1;
                V := Ck * Cos(Pi * (2 * I + 1) * K / (2 * N));
              end;
            TX1D_ADST:
              if N = 4 then
                V := 2 * Sqrt(2) / 3 * Sin(Pi * (2 * K + 1) * (I + 1) / 9)
              else
                V := Sin(Pi * (2 * I + 1) * (2 * K + 1) / (4 * N));
          else
            if K = I then V := Sqrt(N / 2) else V := 0;
          end;
          (* on a 2^-24 grid, so that a last-bit difference between the
             Sin / Cos of two run-time libraries cannot reach the encoder *)
          GBasis[T, L][K * N + I] := Round(V * 2 / N * 16777216) / 16777216;
        end;
    end;
  GBasisReady := True;
end;

type
  TFwdVec = array[0..63] of Double;

(* One forward 1D transform of N = 2^L inputs X (already flipped for
   FLIPADST) giving the first NOut outputs at Dst[k * DstStep]. *)
procedure Fwd1D(T, L: Integer; const X: TFwdVec; Dst: PDouble; DstStep: NativeInt; NOut: Integer);
var
  N, H, K, I: Integer;
  E, O: TFwdVec;
  S, Sc: Double;
  P: PDouble;
  B: PDouble;
begin
  N := 1 shl L;
  if T = TX1D_IDTX then
  begin
    Sc := GBasis[TX1D_IDTX, L][0];
    for K := 0 to NOut - 1 do
    begin
      Dst^ := X[K] * Sc;
      Inc(Dst, DstStep);
    end;
    Exit;
  end;
  if T = TX1D_DCT then
  begin
    H := N shr 1;
    for I := 0 to H - 1 do
    begin
      E[I] := X[I] + X[N - 1 - I];
      O[I] := X[I] - X[N - 1 - I];
    end;
    B := @GBasis[TX1D_DCT, L][0];
    for K := 0 to NOut - 1 do
    begin
      P := B;
      Inc(P, K * N);
      S := 0;
      if (K and 1) = 0 then
        for I := 0 to H - 1 do
        begin
          S := S + E[I] * P^;
          Inc(P);
        end
      else
        for I := 0 to H - 1 do
        begin
          S := S + O[I] * P^;
          Inc(P);
        end;
      Dst^ := S;
      Inc(Dst, DstStep);
    end;
    Exit;
  end;
  (* ADST: full matrix *)
  B := @GBasis[TX1D_ADST, L][0];
  for K := 0 to NOut - 1 do
  begin
    P := B;
    Inc(P, K * N);
    S := 0;
    for I := 0 to N - 1 do
    begin
      S := S + X[I] * P^;
      Inc(P);
    end;
    Dst^ := S;
    Inc(Dst, DstStep);
  end;
end;

(* Forward 2D transform of Res (h rows of w, stride ResStride) into Coef in
   the spec Quant layout (th rows of tw = Min(32, w), the decoder coefficient
   scale before dequantisation, i.e. Dequant values). Tmp: >= 64 * 64. *)
procedure FwdTransform2D(TxSz, TxType: Integer; const Res: array of Integer;
  ResOfs, ResStride: Integer; var Coef: array of Double; var Tmp: array of Double);
var
  Log2W, Log2H, W, H, TW, TH, I, J, ColT, RowT, Src: Integer;
  K: Double;
  X: TFwdVec;
  RowShift: Integer;
  FlipR, FlipC: Boolean;
  P: PDouble;
begin
  Log2W := Tx_Width_Log2[TxSz];
  Log2H := Tx_Height_Log2[TxSz];
  W := 1 shl Log2W;
  H := 1 shl Log2H;
  TW := Min(32, W);
  TH := Min(32, H);
  ColT := TxTypeCol[TxType];
  RowT := TxTypeRow[TxType];
  FlipR := RowT = TX1D_FLIPADST;
  FlipC := ColT = TX1D_FLIPADST;
  if FlipR then RowT := TX1D_ADST;
  if FlipC then ColT := TX1D_ADST;
  RowShift := Transform_Row_Shift[TxSz];
  K := (1 shl (RowShift + 4));
  if Abs(Log2W - Log2H) = 1 then
    K := K * Sqrt(2);
  (* rows: Tmp[i * TW + k] *)
  for I := 0 to H - 1 do
  begin
    if FlipC then
      Src := ResOfs + (H - 1 - I) * ResStride
    else
      Src := ResOfs + I * ResStride;
    if FlipR then
      for J := 0 to W - 1 do
        X[J] := Res[Src + W - 1 - J]
    else
      for J := 0 to W - 1 do
        X[J] := Res[Src + J];
    Fwd1D(RowT, Log2W, X, @Tmp[I * TW], 1, TW);
  end;
  (* columns *)
  for J := 0 to TW - 1 do
  begin
    P := @Tmp[J];
    for I := 0 to H - 1 do
    begin
      X[I] := P^ * K;
      Inc(P, TW);
    end;
    Fwd1D(ColT, Log2H, X, @Coef[J], TW, TH);
  end;
end;

(* Lossless: exact inverse of the spec's 2D inverse WHT (rows with shift 2,
   then columns), for Dequant = 4 * Quant (dc_q(0) = ac_q(0) = 4). *)
procedure FwdWht4x4(const Res: array of Integer; ResOfs, ResStride: Integer;
  var Quant: array of Integer);
var
  M: array[0..15] of Integer;
  I, A, B, C, D, E, A1, D1: Integer;
begin
  (* undo the column pass: out (A, B, C, D) of input (a, c, d, b) *)
  for I := 0 to 3 do
  begin
    A := Res[ResOfs + I];
    B := Res[ResOfs + ResStride + I];
    C := Res[ResOfs + 2 * ResStride + I];
    D := Res[ResOfs + 3 * ResStride + I];
    A1 := A + B;
    D1 := D - C;
    E := (A1 - D1) div 2;
    if ((A1 - D1) < 0) and (((A1 - D1) and 1) <> 0) then
      Dec(E);  (* arithmetic shift >> 1 *)
    B := E - B;
    C := E - C;
    A := A1 - C;
    D := D1 + B;
    (* inputs were T[0] = a, T[1] = c, T[2] = d, T[3] = b *)
    M[0 * 4 + I] := A;
    M[1 * 4 + I] := C;
    M[2 * 4 + I] := D;
    M[3 * 4 + I] := B;
  end;
  (* undo the row pass (the row input was Dequant >> 2 = Quant) *)
  for I := 0 to 3 do
  begin
    A := M[I * 4 + 0];
    B := M[I * 4 + 1];
    C := M[I * 4 + 2];
    D := M[I * 4 + 3];
    A1 := A + B;
    D1 := D - C;
    E := (A1 - D1) div 2;
    if ((A1 - D1) < 0) and (((A1 - D1) and 1) <> 0) then
      Dec(E);
    B := E - B;
    C := E - C;
    A := A1 - C;
    D := D1 + B;
    Quant[I * 4 + 0] := A;
    Quant[I * 4 + 1] := C;
    Quant[I * 4 + 2] := D;
    Quant[I * 4 + 3] := B;
  end;
end;
