unit ImgAv1Recon;

(* AV1 reconstruction: intra prediction (7.11.2), chroma from luma (7.11.5),
   intra block copy prediction (7.11.3 with use_intrabc = 1), palette
   prediction (7.11.4), dequantisation + reconstruct (7.12.3) and the inverse
   transforms (7.13).
   Every spec global read by these processes is an explicit parameter or a
   field of a parameter record. Planes are TAv1Plane (Word samples, plane-local
   coordinates = the spec's CurrFrame[ plane ][ y ][ x ]).
   The caller must allocate planes large enough for every sample the spec
   writes (transform blocks may overhang MiCols * MI_SIZE; allocate the plane
   padded to whole superblocks). *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$Q-}

interface

uses
  SysUtils, ImgAv1Image;

type
  TAv1Coeffs = array of Integer;

  (* Inputs of the intra prediction process 7.11.2 (predict_intra). *)
  TAv1IntraParams = record
    Plane: Integer;              (* 0 = Y, 1 = U, 2 = V *)
    X, Y: Integer;               (* top-left sample of the transform block in the plane *)
    HaveLeft, HaveAbove: Boolean;
    HaveAboveRight, HaveBelowLeft: Boolean;
    Mode: Integer;               (* DC_PRED(0)..PAETH_PRED(12); pass DC_PRED for UV_CFL_PRED *)
    Log2W, Log2H: Integer;       (* Tx_Width_Log2 / Tx_Height_Log2 of the tx size *)
    AngleDelta: Integer;         (* AngleDeltaY for plane 0, AngleDeltaUV otherwise (-3..3) *)
    UseFilterIntra: Boolean;     (* use_filter_intra (only honoured when Plane = 0) *)
    FilterIntraMode: Integer;    (* filter_intra_mode 0..4 *)
    EnableIntraEdgeFilter: Boolean; (* enable_intra_edge_filter *)
    FilterType: Integer;         (* get_filter_type( plane ) of 7.11.2.8: 1 if the above or left
                                    block uses SMOOTH/SMOOTH_V/SMOOTH_H, else 0 *)
    MaxX, MaxY: Integer;         (* ((MiCols * MI_SIZE) >> subX) - 1, ((MiRows * MI_SIZE) >> subY) - 1 *)
    BitDepth: Integer;
  end;

  (* Inputs of predict_chroma_from_luma (7.11.5). *)
  TAv1CflParams = record
    StartX, StartY: Integer;     (* chroma transform block position *)
    TxSz: Integer;               (* TX_4X4.. (spec TxSize numbering) *)
    SubX, SubY: Integer;         (* subsampling_x, subsampling_y *)
    MaxLumaW, MaxLumaH: Integer; (* MaxLumaW / MaxLumaH from transform_block *)
    Alpha: Integer;              (* CflAlphaU or CflAlphaV *)
    BitDepth: Integer;
  end;

  (* Inputs of the inter prediction process used for intra block copy
     (use_intrabc = 1: refIdx = -1, BILINEAR filter, no scaling). *)
  TAv1IntraBCParams = record
    Plane: Integer;
    X, Y, W, H: Integer;         (* region to predict, plane samples *)
    MvRow, MvCol: Integer;       (* Mvs[ candRow ][ candCol ][ 0 ] in 1/8 luma sample units *)
    SubX, SubY: Integer;         (* subsampling for this plane (0, 0 for luma) *)
    MiColsPx, MiRowsPx: Integer; (* MiCols * MI_SIZE, MiRows * MI_SIZE (luma samples) *)
    BitDepth: Integer;
  end;

  (* Inputs of the reconstruct process (7.12.3). *)
  TAv1ReconParams = record
    TxSz: Integer;               (* TX_4X4 .. TX_64X16 (0..18) *)
    TxType: Integer;             (* PlaneTxType: DCT_DCT(0) .. H_FLIPADST(15) *)
    Lossless: Boolean;
    BitDepth: Integer;
    DcQuant, AcQuant: Integer;   (* get_dc_quant( plane ), get_ac_quant( plane ) *)
    QmLevel: Integer;            (* SegQMLevel[ plane ][ segment_id ] when using_qmatrix = 1, else 15 *)
    IsChroma: Boolean;           (* plane > 0 (selects the chroma quantizer matrix) *)
  end;

  (* Scratch buffers, allocated once (Av1ReconInit). One per decoder/encoder
     thread; not shared between threads. *)
  TAv1ReconCtx = record
    Dequant: TAv1Coeffs;         (* 32 * 32 *)
    Residual: TAv1Coeffs;        (* 64 * 64 *)
    Inter: TAv1Coeffs;           (* intrabc intermediate ((128 + 8) * 128) *)
    Pred: TAv1Samples;           (* 128 * 128 prediction scratch *)
  end;

procedure Av1ReconInit(var Ctx: TAv1ReconCtx);

(* 7.11.2: predicts the block into the plane itself. *)
procedure Av1PredictIntra(var Plane: TAv1Plane; const P: TAv1IntraParams);
(* Same prediction (edges read from Src), written to Dst[DstOfs + i * DstStride + j]. *)
procedure Av1PredictIntraTo(const Src: TAv1Plane; const P: TAv1IntraParams;
  var Dst: array of Word; DstOfs, DstStride: Integer);

(* 7.11.5: Chroma must already hold the DC prediction of the block. *)
procedure Av1PredictChromaFromLuma(var Chroma: TAv1Plane; const Luma: TAv1Plane;
  const P: TAv1CflParams);
(* Same, on a DC prediction held in Dst (block top-left at DstOfs). *)
procedure Av1PredictChromaFromLumaTo(const Luma: TAv1Plane; const P: TAv1CflParams;
  var Dst: array of Word; DstOfs, DstStride: Integer);

(* 7.11.3 with use_intrabc = 1: copies from the (pre loop filter) current
   frame plane into the same plane. *)
procedure Av1PredictIntraBC(var Ctx: TAv1ReconCtx; var Plane: TAv1Plane;
  const P: TAv1IntraBCParams);
procedure Av1PredictIntraBCTo(var Ctx: TAv1ReconCtx; const Src: TAv1Plane;
  const P: TAv1IntraBCParams; var Dst: array of Word; DstOfs, DstStride: Integer);

(* 7.11.4: Plane[StartY + i][StartX + j] := Palette[ColorMap[MapOfs + i * MapStride + j]]
   for i < Tx_Height[TxSz], j < Tx_Width[TxSz]. MapOfs addresses map[y*4][x*4]. *)
procedure Av1PredictPalette(var Plane: TAv1Plane; StartX, StartY, TxSz: Integer;
  const Palette: array of Integer; const ColorMap: array of Byte;
  MapOfs, MapStride: Integer);

(* 7.12.3 step 1: Quant (spec layout, Quant[ i * tw + j ], tw = Min(32, w),
   th = Min(32, h)) -> Dequant (same layout, th * tw entries). *)
procedure Av1Dequantize(const Quant: array of Integer; const R: TAv1ReconParams;
  var Dequant: array of Integer);

(* 7.13.3: 2D inverse transform. Dequant as above (stride tw); Residual gets
   h rows of w (stride w), before the flipUD/flipLR of 7.12.3 step 3. *)
procedure Av1InverseTransformBlock(var Ctx: TAv1ReconCtx; TxSz, TxType: Integer;
  Lossless: Boolean; BitDepth: Integer; const Dequant: array of Integer;
  var Residual: array of Integer);

(* 7.12.3: dequant + inverse transform + add with Clip1 into the plane at (X, Y). *)
procedure Av1Reconstruct(var Ctx: TAv1ReconCtx; var Plane: TAv1Plane; X, Y: Integer;
  const Quant: array of Integer; const R: TAv1ReconParams);
(* Same, adding into Dst (block top-left at DstOfs). *)
procedure Av1ReconstructTo(var Ctx: TAv1ReconCtx; var Dst: array of Word;
  DstOfs, DstStride: Integer; const Quant: array of Integer; const R: TAv1ReconParams);

(* Small helpers. *)
function Av1IsDirectionalMode(Mode: Integer): Boolean;
function Av1TxWidthLog2(TxSz: Integer): Integer;
function Av1TxHeightLog2(TxSz: Integer): Integer;

implementation

{$I ImgAv1QMatrix.inc}

const
  (* private copies of spec constants (names prefixed to avoid clashes) *)
  R_DC_PRED = 0;
  R_SMOOTH_PRED = 9;
  R_SMOOTH_V_PRED = 10;
  R_SMOOTH_H_PRED = 11;
  R_IDTX = 9;

  Tx_Width_Log2_Tab: array[0..18] of Integer =
    (2, 3, 4, 5, 6, 2, 3, 3, 4, 4, 5, 5, 6, 2, 4, 3, 5, 4, 6);
  Tx_Height_Log2_Tab: array[0..18] of Integer =
    (2, 3, 4, 5, 6, 3, 2, 4, 3, 5, 4, 6, 5, 4, 2, 5, 3, 6, 4);
  Transform_Row_Shift: array[0..18] of Integer =
    (0, 1, 2, 2, 2, 0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2);
  Qm_Offset: array[0..18] of Integer =
    (0, 16, 80, 336, 336, 1360, 1392, 1424, 1552, 1680, 2192,
     336, 336, 2704, 2768, 2832, 3088, 1680, 2192);

  Mode_To_Angle: array[0..12] of Integer = (0, 90, 180, 45, 135, 113, 157, 203, 67, 0, 0, 0, 0);

  Dr_Intra_Derivative: array[0..89] of Integer = (
    0, 0, 0, 1023, 0, 0, 547, 0, 0, 372, 0, 0, 0, 0,
    273, 0, 0, 215, 0, 0, 178, 0, 0, 151, 0, 0, 132, 0, 0,
    116, 0, 0, 102, 0, 0, 0, 90, 0, 0, 80, 0, 0, 71, 0, 0,
    64, 0, 0, 57, 0, 0, 51, 0, 0, 45, 0, 0, 0, 40, 0, 0,
    35, 0, 0, 31, 0, 0, 27, 0, 0, 23, 0, 0, 19, 0, 0,
    15, 0, 0, 0, 0, 11, 0, 0, 7, 0, 0, 3, 0, 0);

  Intra_Filter_Taps: array[0..4, 0..7, 0..6] of Integer = (
    ((-6, 10, 0, 0, 0, 12, 0), (-5, 2, 10, 0, 0, 9, 0), (-3, 1, 1, 10, 0, 7, 0),
     (-3, 1, 1, 2, 10, 5, 0), (-4, 6, 0, 0, 0, 2, 12), (-3, 2, 6, 0, 0, 2, 9),
     (-3, 2, 2, 6, 0, 2, 7), (-3, 1, 2, 2, 6, 3, 5)),
    ((-10, 16, 0, 0, 0, 10, 0), (-6, 0, 16, 0, 0, 6, 0), (-4, 0, 0, 16, 0, 4, 0),
     (-2, 0, 0, 0, 16, 2, 0), (-10, 16, 0, 0, 0, 0, 10), (-6, 0, 16, 0, 0, 0, 6),
     (-4, 0, 0, 16, 0, 0, 4), (-2, 0, 0, 0, 16, 0, 2)),
    ((-8, 8, 0, 0, 0, 16, 0), (-8, 0, 8, 0, 0, 16, 0), (-8, 0, 0, 8, 0, 16, 0),
     (-8, 0, 0, 0, 8, 16, 0), (-4, 4, 0, 0, 0, 0, 16), (-4, 0, 4, 0, 0, 0, 16),
     (-4, 0, 0, 4, 0, 0, 16), (-4, 0, 0, 0, 4, 0, 16)),
    ((-2, 8, 0, 0, 0, 10, 0), (-1, 3, 8, 0, 0, 6, 0), (-1, 2, 3, 8, 0, 4, 0),
     (0, 1, 2, 3, 8, 2, 0), (-1, 4, 0, 0, 0, 3, 10), (-1, 3, 4, 0, 0, 4, 6),
     (-1, 2, 3, 4, 0, 4, 4), (-1, 2, 2, 3, 4, 3, 3)),
    ((-12, 14, 0, 0, 0, 14, 0), (-10, 0, 14, 0, 0, 12, 0), (-9, 0, 0, 14, 0, 11, 0),
     (-8, 0, 0, 0, 14, 10, 0), (-10, 12, 0, 0, 0, 0, 14), (-9, 1, 12, 0, 0, 0, 12),
     (-8, 0, 0, 12, 0, 1, 11), (-7, 0, 0, 1, 12, 1, 9)));

  Intra_Edge_Kernel: array[0..2, 0..4] of Integer =
    ((0, 4, 8, 4, 0), (0, 5, 6, 5, 0), (2, 4, 4, 4, 2));

  Sm_Weights_All: array[0..127] of Integer = (
    (* offset 0: unused, 4: Tx_4x4, 8: 8x8, 16: 16x16, 32: 32x32, 64: 64x64 *)
    0, 0, 0, 0,
    255, 149, 85, 64,
    255, 197, 146, 105, 73, 50, 37, 32,
    255, 225, 196, 170, 145, 123, 102, 84, 68, 54, 43, 33, 26, 20, 17, 16,
    255, 240, 225, 210, 196, 182, 169, 157, 145, 133, 122, 111, 101, 92, 83, 74,
    66, 59, 52, 45, 39, 34, 29, 25, 21, 17, 14, 12, 10, 9, 8, 8,
    255, 248, 240, 233, 225, 218, 210, 203, 196, 189, 182, 176, 169, 163, 156,
    150, 144, 138, 133, 127, 121, 116, 111, 106, 101, 96, 91, 86, 82, 77, 73, 69,
    65, 61, 57, 54, 50, 47, 44, 41, 38, 35, 32, 29, 27, 25, 22, 20, 18, 16, 15,
    13, 12, 10, 9, 8, 7, 6, 6, 5, 5, 4, 4, 4);


  SINPI_1_9 = 1321;
  SINPI_2_9 = 2482;
  SINPI_3_9 = 3344;
  SINPI_4_9 = 3803;

  (* 1D transform kinds *)
  K_DCT = 0;
  K_ADST = 1;
  K_IDENT = 2;
  K_WHT = 3;
  (* row kind / column kind per TxType (flips are applied in reconstruct) *)
  Row_Kind: array[0..15] of Integer =
    (K_DCT, K_DCT, K_ADST, K_ADST, K_DCT, K_ADST, K_ADST, K_ADST, K_ADST,
     K_IDENT, K_IDENT, K_DCT, K_IDENT, K_ADST, K_IDENT, K_ADST);
  Col_Kind: array[0..15] of Integer =
    (K_DCT, K_ADST, K_DCT, K_ADST, K_ADST, K_DCT, K_ADST, K_ADST, K_ADST,
     K_IDENT, K_DCT, K_IDENT, K_ADST, K_IDENT, K_ADST, K_IDENT);
  (* flipUD / flipLR per TxType *)
  Flip_UD: array[0..15] of Boolean =
    (False, False, False, False, True, False, True, False, True,
     False, False, False, False, False, True, False);
  Flip_LR: array[0..15] of Boolean =
    (False, False, False, False, False, True, True, True, False,
     False, False, False, False, False, False, True);

type
  TIntArr64 = array[0..63] of Integer;
  PIntArr64 = ^TIntArr64;

var
  (* per 1D kind and log2 length: input permutation, output permutation and
     output negation (read-only after unit initialization) *)
  InPerm, OutPerm, OutNeg: array[0..3, 2..6] of TIntArr64;

(* ---------------------------------------------------------------------- *)
(* arithmetic helpers                                                      *)

function Asr(X, N: Integer): Integer; inline;
begin
{$IFDEF FPC}
  Result := SarLongint(X, N);
{$ELSE}
  if X >= 0 then
    Result := X shr N
  else
    Result := not ((not X) shr N);
{$ENDIF}
end;

function Round2(X, N: Integer): Integer; inline;
begin
  if N = 0 then
    Result := X
  else
    Result := Asr(X + (1 shl (N - 1)), N);
end;

function Round2Signed(X, N: Integer): Integer;
begin
  if X >= 0 then
    Result := Round2(X, N)
  else
    Result := -Round2(-X, N);
end;

function Av1IsDirectionalMode(Mode: Integer): Boolean;
begin
  Result := (Mode >= 1) and (Mode <= 8);
end;

function Av1TxWidthLog2(TxSz: Integer): Integer;
begin
  Result := Tx_Width_Log2_Tab[TxSz];
end;

function Av1TxHeightLog2(TxSz: Integer): Integer;
begin
  Result := Tx_Height_Log2_Tab[TxSz];
end;

procedure Av1ReconInit(var Ctx: TAv1ReconCtx);
begin
  SetLength(Ctx.Dequant, 32 * 32);
  SetLength(Ctx.Residual, 64 * 64);
  SetLength(Ctx.Inter, (128 + 8) * 128);
  SetLength(Ctx.Pred, 128 * 128);
end;

(* ---------------------------------------------------------------------- *)
(* permutation tables (7.13.2.2, 7.13.2.4, 7.13.2.5), built at unit init    *)

function Brev(NumBits, X: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to NumBits - 1 do
    if ((X shr I) and 1) <> 0 then
      Result := Result + (1 shl (NumBits - 1 - I));
end;

procedure BuildTables;
var
  K, N, I, N0, A, B, C, D: Integer;
begin
  (* default: no permutation *)
  for K := 0 to 3 do
    for N := 2 to 6 do
      for I := 0 to 63 do
      begin
        InPerm[K, N][I] := I;
        OutPerm[K, N][I] := I;
        OutNeg[K, N][I] := 0;
      end;
  (* 7.13.2.2 inverse DCT array permutation *)
  for N := 2 to 6 do
    for I := 0 to (1 shl N) - 1 do
      InPerm[K_DCT, N][I] := Brev(N, I);
  (* 7.13.2.4 / 7.13.2.5 ADST input / output permutations (ADST8, ADST16) *)
  for N := 3 to 4 do
  begin
    N0 := 1 shl N;
    for I := 0 to N0 - 1 do
    begin
      if (I and 1) <> 0 then
        InPerm[K_ADST, N][I] := I - 1
      else
        InPerm[K_ADST, N][I] := N0 - I - 1;
      A := (I shr 3) and 1;
      B := ((I shr 2) and 1) xor ((I shr 3) and 1);
      C := ((I shr 1) and 1) xor ((I shr 2) and 1);
      D := (I and 1) xor ((I shr 1) and 1);
      OutPerm[K_ADST, N][I] := ((D shl 3) or (C shl 2) or (B shl 1) or A) shr (4 - N);
      OutNeg[K_ADST, N][I] := I and 1;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* 1D transforms on T (fast versions). The input permutation (InPerm) is   *)
(* applied while loading T and the output permutation (OutPerm/OutNeg)      *)
(* while storing, so these work on already permuted data.                  *)

(* The transform arithmetic wraps silently on non-conformant input (exactly
   like the 32-bit C decoders); range checking is switched off for it so a
   corrupt stream cannot raise ERangeError here. All array indices in this
   region are bounded by the transform size. *)
{$IFOPT R+}{$DEFINE AV1RECON_RANGEON}{$ENDIF}
{$R-}

{$I ImgAv1ReconTx.inc}

procedure InverseAdst4(var T: TIntArr64);
var
  S0, S1, S2, S3, S4, S5, S6, A7, B7, X0, X1, X2, X3: Integer;
begin
  S0 := SINPI_1_9 * T[0];
  S1 := SINPI_2_9 * T[0];
  S2 := SINPI_3_9 * T[1];
  S3 := SINPI_4_9 * T[2];
  S4 := SINPI_1_9 * T[2];
  S5 := SINPI_2_9 * T[3];
  S6 := SINPI_4_9 * T[3];
  A7 := T[0] - T[2];
  B7 := A7 + T[3];
  S0 := S0 + S3;
  S1 := S1 - S4;
  S3 := S2;
  S2 := SINPI_3_9 * B7;
  S0 := S0 + S5;
  S1 := S1 - S6;
  X0 := S0 + S3;
  X1 := S1 + S3;
  X2 := S2;
  X3 := S0 + S1;
  X3 := X3 - S3;
  T[0] := Asr(X0 + 2048, 12);
  T[1] := Asr(X1 + 2048, 12);
  T[2] := Asr(X2 + 2048, 12);
  T[3] := Asr(X3 + 2048, 12);
end;

procedure InverseIdentity(var T: TIntArr64; N: Integer);
var
  I, V: Integer;
begin
  case N of
    2:
      (* Round2( T * 5793, 12 ) computed without overflow: 5793 = 4096 + 1697 *)
      for I := 0 to 3 do
      begin
        V := T[I];
        T[I] := V + Asr(V * 1697 + 2048, 12);
      end;
    3:
      for I := 0 to 7 do
        T[I] := T[I] * 2;
    4:
      (* Round2( T * 11586, 12 ): 11586 = 2 * 4096 + 2 * 1697 *)
      for I := 0 to 15 do
      begin
        V := T[I];
        T[I] := 2 * V + Asr(V * 1697 + 1024, 11);
      end;
  else
    for I := 0 to 31 do
      T[I] := T[I] * 4;
  end;
end;

(* 7.13.2.10 *)
procedure InverseWht(var T: TIntArr64; Shift: Integer);
var
  A, B, C, D, E: Integer;
begin
  A := Asr(T[0], Shift);
  C := Asr(T[1], Shift);
  D := Asr(T[2], Shift);
  B := Asr(T[3], Shift);
  A := A + C;
  D := D - B;
  E := Asr(A - D, 1);
  B := E - B;
  C := E - C;
  A := A - B;
  D := D + C;
  T[0] := A;
  T[1] := B;
  T[2] := C;
  T[3] := D;
end;

(* the 1D transform on permuted input; Kind K_WHT uses Shift *)
procedure Inverse1D(var T: TIntArr64; Kind, N, Lo, Hi, Shift: Integer);
begin
  case Kind of
    K_DCT:
      case N of
        2: DctNet4(T, Lo, Hi);
        3: DctNet8(T, Lo, Hi);
        4: DctNet16(T, Lo, Hi);
        5: DctNet32(T, Lo, Hi);
      else
        DctNet64(T, Lo, Hi);
      end;
    K_ADST:
      case N of
        2: InverseAdst4(T);
        3: AdstNet8(T, Lo, Hi);
      else
        AdstNet16(T, Lo, Hi);
      end;
    K_IDENT:
      InverseIdentity(T, N);
  else
    InverseWht(T, Shift);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* 7.13.3 2D inverse transform                                             *)

(* MaxRow / MaxCol bound the non-zero entries of Dequant (rows > MaxRow and
   columns > MaxCol are zero). Returns False (Residual untouched) when the
   block is all zero. *)
function InvTx2D(TxSz, TxType: Integer; Lossless: Boolean; BitDepth: Integer;
  const Dequant: array of Integer; var Residual: array of Integer;
  MaxRow, MaxCol: Integer): Boolean;
var
  T: TIntArr64;
  Log2W, Log2H, W, H, TW, RowShift, ColShift, RowR, ColR: Integer;
  RowLo, RowHi, ColLo, ColHi, I, J, K, V, LastRow, RowKind, ColKind, Base, DqBase: Integer;
  RowAdd, ColAdd, O: Integer;
  Rect, NonZero, RowOutP, ColOutP: Boolean;
  RIn, ROut, RNeg, CIn, COut, CNeg: PIntArr64;
begin
  Result := False;
  if MaxRow < 0 then
    Exit;
  Log2W := Tx_Width_Log2_Tab[TxSz];
  Log2H := Tx_Height_Log2_Tab[TxSz];
  W := 1 shl Log2W;
  H := 1 shl Log2H;
  TW := W; if TW > 32 then TW := 32;
  if Lossless then
  begin
    RowShift := 0;
    ColShift := 0;
    RowKind := K_WHT;
    ColKind := K_WHT;
  end
  else
  begin
    RowShift := Transform_Row_Shift[TxSz];
    ColShift := 4;
    RowKind := Row_Kind[TxType and 15];
    ColKind := Col_Kind[TxType and 15];
  end;
  if RowShift > 0 then RowAdd := 1 shl (RowShift - 1) else RowAdd := 0;
  if ColShift > 0 then ColAdd := 1 shl (ColShift - 1) else ColAdd := 0;
  RowR := BitDepth + 8;
  RowLo := -(1 shl (RowR - 1));
  RowHi := (1 shl (RowR - 1)) - 1;
  ColR := BitDepth + 6;
  if ColR < 16 then ColR := 16;
  ColLo := -(1 shl (ColR - 1));
  ColHi := (1 shl (ColR - 1)) - 1;
  Rect := Abs(Log2W - Log2H) = 1;
  RIn := @InPerm[RowKind, Log2W];
  ROut := @OutPerm[RowKind, Log2W];
  RNeg := @OutNeg[RowKind, Log2W];
  CIn := @InPerm[ColKind, Log2H];
  COut := @OutPerm[ColKind, Log2H];
  CNeg := @OutNeg[ColKind, Log2H];
  RowOutP := (RowKind = K_ADST) and (Log2W > 2);
  ColOutP := (ColKind = K_ADST) and (Log2H > 2);

  (* row transforms (7.13.3); a zero row transforms to zero. Rows after
     LastRow are never written: the column pass treats them as zero. *)
  LastRow := -1;
  for I := 0 to MaxRow do
  begin
    Base := I * W;
    DqBase := I * TW;
    NonZero := False;
    for J := MaxCol downto 1 do
      if Dequant[DqBase + J] <> 0 then
      begin
        NonZero := True;
        Break;
      end;
    if (not NonZero) and (Dequant[DqBase] = 0) then
    begin
      for J := 0 to W - 1 do
        Residual[Base + J] := 0;
      Continue;
    end;
    LastRow := I;
    if (not NonZero) and (RowKind = K_DCT) then
    begin
      (* DCT of a lone DC term: every output equals Round2( T[0] * 2896, 12 ) *)
      V := Dequant[DqBase];
      if Rect then V := Asr(V * 2896 + 2048, 12);
      V := Asr(V * 2896 + 2048, 12);
      V := Asr(V + RowAdd, RowShift);
      if V < ColLo then V := ColLo else if V > ColHi then V := ColHi;
      for J := 0 to W - 1 do
        Residual[Base + J] := V;
      Continue;
    end;
    for J := 0 to W - 1 do
    begin
      K := RIn^[J];
      if K <= MaxCol then
        T[J] := Dequant[DqBase + K]
      else
        T[J] := 0;
    end;
    if Rect then
      for J := 0 to W - 1 do
        T[J] := Asr(T[J] * 2896 + 2048, 12);
    Inverse1D(T, RowKind, Log2W, RowLo, RowHi, 2);
    if RowOutP then
      for J := 0 to W - 1 do
      begin
        V := T[ROut^[J]];
        if RNeg^[J] <> 0 then V := -V;
        V := Asr(V + RowAdd, RowShift);
        if V < ColLo then V := ColLo else if V > ColHi then V := ColHi;
        Residual[Base + J] := V;
      end
    else
      for J := 0 to W - 1 do
      begin
        V := Asr(T[J] + RowAdd, RowShift);
        if V < ColLo then V := ColLo else if V > ColHi then V := ColHi;
        Residual[Base + J] := V;
      end;
  end;
  if LastRow < 0 then
    Exit;
  Result := True;

  (* column transforms *)
  if (LastRow = 0) and (ColKind = K_DCT) then
  begin
    (* only row 0 is non-zero: each column is a lone DC term *)
    for J := 0 to W - 1 do
    begin
      V := Asr(Residual[J] * 2896 + 2048, 12);
      V := Asr(V + ColAdd, ColShift);
      O := J;
      for I := 0 to H - 1 do
      begin
        Residual[O] := V;
        Inc(O, W);
      end;
    end;
    Exit;
  end;
  for J := 0 to W - 1 do
  begin
    for I := 0 to H - 1 do
    begin
      K := CIn^[I];
      if K <= LastRow then
        T[I] := Residual[K * W + J]
      else
        T[I] := 0;
    end;
    Inverse1D(T, ColKind, Log2H, ColLo, ColHi, 0);
    O := J;
    if ColOutP then
      for I := 0 to H - 1 do
      begin
        V := T[COut^[I]];
        if CNeg^[I] <> 0 then V := -V;
        Residual[O] := Asr(V + ColAdd, ColShift);
        Inc(O, W);
      end
    else
      for I := 0 to H - 1 do
      begin
        Residual[O] := Asr(T[I] + ColAdd, ColShift);
        Inc(O, W);
      end;
  end;
end;

procedure Av1InverseTransformBlock(var Ctx: TAv1ReconCtx; TxSz, TxType: Integer;
  Lossless: Boolean; BitDepth: Integer; const Dequant: array of Integer;
  var Residual: array of Integer);
var
  TW, TH, I, J, MaxRow, MaxCol, N: Integer;
begin
  if (TxSz < 0) or (TxSz > 18) then
    Exit;
  TW := 1 shl Tx_Width_Log2_Tab[TxSz]; if TW > 32 then TW := 32;
  TH := 1 shl Tx_Height_Log2_Tab[TxSz]; if TH > 32 then TH := 32;
  MaxRow := -1;
  MaxCol := -1;
  for I := 0 to TH - 1 do
    for J := 0 to TW - 1 do
      if Dequant[I * TW + J] <> 0 then
      begin
        MaxRow := I;
        if J > MaxCol then MaxCol := J;
      end;
  if not InvTx2D(TxSz, TxType, Lossless, BitDepth, Dequant, Residual, MaxRow, MaxCol) then
  begin
    N := (1 shl Tx_Width_Log2_Tab[TxSz]) * (1 shl Tx_Height_Log2_Tab[TxSz]);
    for I := 0 to N - 1 do
      Residual[I] := 0;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* 7.12.3 dequantisation + reconstruct                                    *)

(* dequantises and returns the bounds of the non-zero entries *)
procedure DequantBounds(const Quant: array of Integer; const R: TAv1ReconParams;
  var Dequant: array of Integer; out MaxRow, MaxCol: Integer);
var
  Log2W, Log2H, TW, TH, I, J, K, Q, Q2, DqDenom, QmOfs, Lim, Mag: Integer;
  UseQm: Boolean;
  Dq: Int64;
begin
  MaxRow := -1;
  MaxCol := -1;
  Log2W := Tx_Width_Log2_Tab[R.TxSz];
  Log2H := Tx_Height_Log2_Tab[R.TxSz];
  TW := 1 shl Log2W; if TW > 32 then TW := 32;
  TH := 1 shl Log2H; if TH > 32 then TH := 32;
  case R.TxSz of
    3, 9, 10, 17, 18: DqDenom := 2;   (* TX_32X32, TX_16X32, TX_32X16, TX_16X64, TX_64X16 *)
    4, 11, 12: DqDenom := 4;          (* TX_64X64, TX_32X64, TX_64X32 *)
  else
    DqDenom := 1;
  end;
  UseQm := (R.QmLevel >= 0) and (R.QmLevel < 15) and (R.TxType < R_IDTX);
  QmOfs := Qm_Offset[R.TxSz];
  Lim := 1 shl (7 + R.BitDepth);
  for I := 0 to TH - 1 do
    for J := 0 to TW - 1 do
    begin
      K := I * TW + J;
      if Quant[K] = 0 then
      begin
        Dequant[K] := 0;
        Continue;
      end;
      if K = 0 then Q := R.DcQuant else Q := R.AcQuant;
      if UseQm then
        Q2 := Round2(Q * Quantizer_Matrix[R.QmLevel, Ord(R.IsChroma), QmOfs + K], 5)
      else
        Q2 := Q;
      Dq := Int64(Quant[K]) * Q2;
      if Dq < 0 then
      begin
        Mag := Integer((-Dq) and $FFFFFF) div DqDenom;
        Mag := -Mag;
        if Mag < -Lim then Mag := -Lim;
      end
      else
      begin
        Mag := Integer(Dq and $FFFFFF) div DqDenom;
        if Mag > Lim - 1 then Mag := Lim - 1;
      end;
      Dequant[K] := Mag;
      if Mag <> 0 then
      begin
        MaxRow := I;
        if J > MaxCol then MaxCol := J;
      end;
    end;
end;

procedure Av1Dequantize(const Quant: array of Integer; const R: TAv1ReconParams;
  var Dequant: array of Integer);
var
  MaxRow, MaxCol: Integer;
begin
  if (R.TxSz < 0) or (R.TxSz > 18) then
    Exit;
  DequantBounds(Quant, R, Dequant, MaxRow, MaxCol);
end;

(* True when the W x H block at (X, Y) lies inside the plane's storage
   (guards against corrupt input; never false for a conformant stream on a
   correctly padded plane). *)
function BlockFits(const Plane: TAv1Plane; X, Y, W, H: Integer): Boolean;
begin
  Result := (X >= 0) and (Y >= 0) and (W > 0) and (H > 0) and (Plane.Stride > 0) and
    (X + W <= Plane.Stride) and (Int64(Y + H) * Plane.Stride <= Length(Plane.Data));
end;

{$IFDEF AV1RECON_RANGEON}{$R+}{$ENDIF}

procedure ReconAdd(var Ctx: TAv1ReconCtx; var Dst: array of Word;
  DstOfs, DstStride: Integer; const Quant: array of Integer; const R: TAv1ReconParams);
var
  W, H, I, J, K, O, V, MaxV, RowO, Step, XStart, MaxRow, MaxCol: Integer;
  FlipUD, FlipLR: Boolean;
begin
  if (R.TxSz < 0) or (R.TxSz > 18) then
    Exit;
  DequantBounds(Quant, R, Ctx.Dequant, MaxRow, MaxCol);
  if not InvTx2D(R.TxSz, R.TxType, R.Lossless, R.BitDepth, Ctx.Dequant, Ctx.Residual,
    MaxRow, MaxCol) then
    Exit; (* all-zero residual *)
  W := 1 shl Tx_Width_Log2_Tab[R.TxSz];
  H := 1 shl Tx_Height_Log2_Tab[R.TxSz];
  FlipUD := Flip_UD[R.TxType and 15];
  FlipLR := Flip_LR[R.TxType and 15];
  MaxV := (1 shl R.BitDepth) - 1;
  if FlipLR then
  begin
    XStart := W - 1;
    Step := -1;
  end
  else
  begin
    XStart := 0;
    Step := 1;
  end;
  for I := 0 to H - 1 do
  begin
    if FlipUD then
      RowO := DstOfs + (H - 1 - I) * DstStride + XStart
    else
      RowO := DstOfs + I * DstStride + XStart;
    O := RowO;
    K := I * W;
    if Step = 1 then
      for J := K to K + W - 1 do
      begin
        V := Dst[O] + Ctx.Residual[J];
        if V < 0 then V := 0 else if V > MaxV then V := MaxV;
        Dst[O] := V;
        Inc(O);
      end
    else
      for J := K to K + W - 1 do
      begin
        V := Dst[O] + Ctx.Residual[J];
        if V < 0 then V := 0 else if V > MaxV then V := MaxV;
        Dst[O] := V;
        Dec(O);
      end;
  end;
end;

procedure Av1Reconstruct(var Ctx: TAv1ReconCtx; var Plane: TAv1Plane; X, Y: Integer;
  const Quant: array of Integer; const R: TAv1ReconParams);
begin
  if (R.TxSz < 0) or (R.TxSz > 18) or not BlockFits(Plane, X, Y,
    1 shl Tx_Width_Log2_Tab[R.TxSz], 1 shl Tx_Height_Log2_Tab[R.TxSz]) then
    Exit;
  ReconAdd(Ctx, Plane.Data, Y * Plane.Stride + X, Plane.Stride, Quant, R);
end;

procedure Av1ReconstructTo(var Ctx: TAv1ReconCtx; var Dst: array of Word;
  DstOfs, DstStride: Integer; const Quant: array of Integer; const R: TAv1ReconParams);
begin
  ReconAdd(Ctx, Dst, DstOfs, DstStride, Quant, R);
end;

(* ---------------------------------------------------------------------- *)
(* 7.11.2 intra prediction                                                 *)

const
  EDGE_OFS = 16;
  EDGE_LEN = 16 + 320;

type
  TEdgeArr = array[0..EDGE_LEN - 1] of Integer; (* index EDGE_OFS + i holds spec index i *)

(* 7.11.2.9 *)
function EdgeFilterStrength(W, H, FilterType, Delta: Integer): Integer;
var
  D, BlkWh: Integer;
begin
  D := Abs(Delta);
  BlkWh := W + H;
  Result := 0;
  if FilterType = 0 then
  begin
    if BlkWh <= 8 then
    begin
      if D >= 56 then Result := 1;
    end
    else if BlkWh <= 12 then
    begin
      if D >= 40 then Result := 1;
    end
    else if BlkWh <= 16 then
    begin
      if D >= 40 then Result := 1;
    end
    else if BlkWh <= 24 then
    begin
      if D >= 8 then Result := 1;
      if D >= 16 then Result := 2;
      if D >= 32 then Result := 3;
    end
    else if BlkWh <= 32 then
    begin
      Result := 1;
      if D >= 4 then Result := 2;
      if D >= 32 then Result := 3;
    end
    else
      Result := 3;
  end
  else
  begin
    if BlkWh <= 8 then
    begin
      if D >= 40 then Result := 1;
      if D >= 64 then Result := 2;
    end
    else if BlkWh <= 16 then
    begin
      if D >= 20 then Result := 1;
      if D >= 48 then Result := 2;
    end
    else if BlkWh <= 24 then
    begin
      if D >= 4 then Result := 3;
    end
    else
      Result := 3;
  end;
end;

(* 7.11.2.10 *)
function UseUpsample(W, H, FilterType, Delta: Integer): Boolean;
var
  D: Integer;
begin
  D := Abs(Delta);
  if (D <= 0) or (D >= 40) then
    Result := False
  else if FilterType = 0 then
    Result := W + H <= 16
  else
    Result := W + H <= 8;
end;

(* 7.11.2.12: filters Buf[-1 .. sz-2] (Buf holds spec index i at EDGE_OFS + i) *)
procedure EdgeFilter(var Buf: TEdgeArr; Sz, Strength: Integer);
var
  Edge: array[0..135] of Integer;
  I, J, K, S: Integer;
begin
  if Strength = 0 then
    Exit;
  for I := 0 to Sz - 1 do
    Edge[I] := Buf[EDGE_OFS + I - 1];
  for I := 1 to Sz - 1 do
  begin
    S := 0;
    for J := 0 to 4 do
    begin
      K := I - 2 + J;
      if K < 0 then K := 0 else if K > Sz - 1 then K := Sz - 1;
      S := S + Intra_Edge_Kernel[Strength - 1, J] * Edge[K];
    end;
    Buf[EDGE_OFS + I - 1] := (S + 8) shr 4;
  end;
end;

(* 7.11.2.11 *)
procedure EdgeUpsample(var Buf: TEdgeArr; NumPx, BitDepth: Integer);
var
  Dup: array[0..40] of Integer;
  I, S, MaxV: Integer;
begin
  MaxV := (1 shl BitDepth) - 1;
  Dup[0] := Buf[EDGE_OFS - 1];
  for I := -1 to NumPx - 1 do
    Dup[I + 2] := Buf[EDGE_OFS + I];
  Dup[NumPx + 2] := Buf[EDGE_OFS + NumPx - 1];
  Buf[EDGE_OFS - 2] := Dup[0];
  for I := 0 to NumPx - 1 do
  begin
    S := -Dup[I] + (9 * Dup[I + 1]) + (9 * Dup[I + 2]) - Dup[I + 3];
    S := Round2(S, 4);
    if S < 0 then S := 0 else if S > MaxV then S := MaxV;
    Buf[EDGE_OFS + 2 * I - 1] := S;
    Buf[EDGE_OFS + 2 * I] := Dup[I + 2];
  end;
end;

procedure Av1PredictIntraTo(const Src: TAv1Plane; const P: TAv1IntraParams;
  var Dst: array of Word; DstOfs, DstStride: Integer);
var
  AboveRow, LeftCol: TEdgeArr;
  W, H, I, J, N, Lim, Stride, RowO, O, V, MaxV, Sum, Avg: Integer;
  PAngle, UpA, UpL, Strength, NumPx, Dx, Dy, Idx, Base, Shift, MaxBaseX: Integer;
  PBase, PLeft, PTop, PTopLeft, TopLeft: Integer;
  WX, WY, Lw, Ah, Pr, I2, J4, I1, J1, K: Integer;
  Pp: array[0..6] of Integer;
  X, Y, FiMode, ADelta: Integer;
begin
  if (P.Log2W < 2) or (P.Log2W > 6) or (P.Log2H < 2) or (P.Log2H > 6) then
    Exit;
  W := 1 shl P.Log2W;
  H := 1 shl P.Log2H;
  FiMode := P.FilterIntraMode;
  if (FiMode < 0) or (FiMode > 4) then FiMode := 0;
  ADelta := P.AngleDelta;
  if ADelta < -3 then ADelta := -3 else if ADelta > 3 then ADelta := 3;
  X := P.X;
  Y := P.Y;
  Stride := Src.Stride;
  MaxV := (1 shl P.BitDepth) - 1;
  N := W + H;

  (* AboveRow[ 0 .. w + h - 1 ] *)
  if not P.HaveAbove then
  begin
    if P.HaveLeft then
      V := Src.Data[Y * Stride + X - 1]
    else
      V := (1 shl (P.BitDepth - 1)) - 1;
    for I := 0 to N - 1 do
      AboveRow[EDGE_OFS + I] := V;
  end
  else
  begin
    if P.HaveAboveRight then
      Lim := X + 2 * W - 1
    else
      Lim := X + W - 1;
    if Lim > P.MaxX then Lim := P.MaxX;
    RowO := (Y - 1) * Stride;
    for I := 0 to N - 1 do
    begin
      J := X + I;
      if J > Lim then J := Lim;
      AboveRow[EDGE_OFS + I] := Src.Data[RowO + J];
    end;
  end;
  (* LeftCol[ 0 .. w + h - 1 ] *)
  if not P.HaveLeft then
  begin
    if P.HaveAbove then
      V := Src.Data[(Y - 1) * Stride + X]
    else
      V := (1 shl (P.BitDepth - 1)) + 1;
    for I := 0 to N - 1 do
      LeftCol[EDGE_OFS + I] := V;
  end
  else
  begin
    if P.HaveBelowLeft then
      Lim := Y + 2 * H - 1
    else
      Lim := Y + H - 1;
    if Lim > P.MaxY then Lim := P.MaxY;
    for I := 0 to N - 1 do
    begin
      J := Y + I;
      if J > Lim then J := Lim;
      LeftCol[EDGE_OFS + I] := Src.Data[J * Stride + X - 1];
    end;
  end;
  (* replicate past the end so reads past w + h - 1 (never made by the spec
     processes) stay defined *)
  for I := N to 2 * N + 8 do
  begin
    AboveRow[EDGE_OFS + I] := AboveRow[EDGE_OFS + N - 1];
    LeftCol[EDGE_OFS + I] := LeftCol[EDGE_OFS + N - 1];
  end;
  (* AboveRow[ -1 ] / LeftCol[ -1 ] *)
  if P.HaveAbove and P.HaveLeft then
    V := Src.Data[(Y - 1) * Stride + X - 1]
  else if P.HaveAbove then
    V := Src.Data[(Y - 1) * Stride + X]
  else if P.HaveLeft then
    V := Src.Data[Y * Stride + X - 1]
  else
    V := 1 shl (P.BitDepth - 1);
  for I := 0 to EDGE_OFS - 1 do
  begin
    AboveRow[I] := V;
    LeftCol[I] := V;
  end;

  if (P.Plane = 0) and P.UseFilterIntra and (W <= 32) and (H <= 32) then
  begin
    (* 7.11.2.3 recursive intra prediction *)
    for I2 := 0 to (H shr 1) - 1 do
      for J4 := 0 to (W shr 2) - 1 do
      begin
        for I := 0 to 6 do
        begin
          if I < 5 then
          begin
            if I2 = 0 then
              Pp[I] := AboveRow[EDGE_OFS + (J4 shl 2) + I - 1]
            else if (J4 = 0) and (I = 0) then
              Pp[I] := LeftCol[EDGE_OFS + (I2 shl 1) - 1]
            else
              Pp[I] := Dst[DstOfs + ((I2 shl 1) - 1) * DstStride + (J4 shl 2) + I - 1];
          end
          else
          begin
            if J4 = 0 then
              Pp[I] := LeftCol[EDGE_OFS + (I2 shl 1) + I - 5]
            else
              Pp[I] := Dst[DstOfs + ((I2 shl 1) + I - 5) * DstStride + (J4 shl 2) - 1];
          end;
        end;
        for I1 := 0 to 1 do
          for J1 := 0 to 3 do
          begin
            Pr := 0;
            for K := 0 to 6 do
              Pr := Pr + Intra_Filter_Taps[FiMode, (I1 shl 2) + J1, K] * Pp[K];
            V := Round2Signed(Pr, 4);
            if V < 0 then V := 0 else if V > MaxV then V := MaxV;
            Dst[DstOfs + ((I2 shl 1) + I1) * DstStride + (J4 shl 2) + J1] := V;
          end;
      end;
    Exit;
  end;

  if (P.Mode >= 1) and (P.Mode <= 8) then
  begin
    (* 7.11.2.4 directional *)
    PAngle := Mode_To_Angle[P.Mode] + ADelta * 3;
    UpA := 0;
    UpL := 0;
    if P.EnableIntraEdgeFilter then
    begin
      if (PAngle <> 90) and (PAngle <> 180) then
      begin
        if (PAngle > 90) and (PAngle < 180) and (W + H >= 24) then
        begin
          (* 7.11.2.7 filter corner *)
          V := LeftCol[EDGE_OFS] * 5 + AboveRow[EDGE_OFS - 1] * 6 + AboveRow[EDGE_OFS] * 5;
          V := Round2(V, 4);
          AboveRow[EDGE_OFS - 1] := V;
          LeftCol[EDGE_OFS - 1] := V;
        end;
        if P.HaveAbove then
        begin
          Strength := EdgeFilterStrength(W, H, P.FilterType, PAngle - 90);
          NumPx := P.MaxX - X + 1;
          if W < NumPx then NumPx := W;
          if PAngle < 90 then NumPx := NumPx + H;
          NumPx := NumPx + 1;
          EdgeFilter(AboveRow, NumPx, Strength);
        end;
        if P.HaveLeft then
        begin
          Strength := EdgeFilterStrength(W, H, P.FilterType, PAngle - 180);
          NumPx := P.MaxY - Y + 1;
          if H < NumPx then NumPx := H;
          if PAngle > 180 then NumPx := NumPx + W;
          NumPx := NumPx + 1;
          EdgeFilter(LeftCol, NumPx, Strength);
        end;
      end;
      if UseUpsample(W, H, P.FilterType, PAngle - 90) then
      begin
        UpA := 1;
        NumPx := W;
        if PAngle < 90 then NumPx := NumPx + H;
        EdgeUpsample(AboveRow, NumPx, P.BitDepth);
      end;
      if UseUpsample(W, H, P.FilterType, PAngle - 180) then
      begin
        UpL := 1;
        NumPx := H;
        if PAngle > 180 then NumPx := NumPx + W;
        EdgeUpsample(LeftCol, NumPx, P.BitDepth);
      end;
    end;
    Dx := 0;
    Dy := 0;
    if PAngle < 90 then
      Dx := Dr_Intra_Derivative[PAngle]
    else if (PAngle > 90) and (PAngle < 180) then
      Dx := Dr_Intra_Derivative[180 - PAngle];
    if (PAngle > 90) and (PAngle < 180) then
      Dy := Dr_Intra_Derivative[PAngle - 90]
    else if PAngle > 180 then
      Dy := Dr_Intra_Derivative[270 - PAngle];

    if PAngle < 90 then
    begin
      MaxBaseX := (W + H - 1) shl UpA;
      for I := 0 to H - 1 do
      begin
        Idx := (I + 1) * Dx;
        Shift := ((Idx shl UpA) shr 1) and $1F;
        Base := Idx shr (6 - UpA);
        O := DstOfs + I * DstStride;
        for J := 0 to W - 1 do
        begin
          if Base < MaxBaseX then
            Dst[O + J] := (AboveRow[EDGE_OFS + Base] * (32 - Shift) +
              AboveRow[EDGE_OFS + Base + 1] * Shift + 16) shr 5
          else
            Dst[O + J] := AboveRow[EDGE_OFS + MaxBaseX];
          Inc(Base, 1 shl UpA);
        end;
      end;
    end
    else if (PAngle > 90) and (PAngle < 180) then
    begin
      for I := 0 to H - 1 do
      begin
        O := DstOfs + I * DstStride;
        for J := 0 to W - 1 do
        begin
          Idx := (J shl 6) - (I + 1) * Dx;
          Base := Asr(Idx, 6 - UpA);
          if Base >= -(1 shl UpA) then
          begin
            Shift := (Asr(Idx * (1 shl UpA), 1)) and $1F;
            Dst[O + J] := (AboveRow[EDGE_OFS + Base] * (32 - Shift) +
              AboveRow[EDGE_OFS + Base + 1] * Shift + 16) shr 5;
          end
          else
          begin
            Idx := (I shl 6) - (J + 1) * Dy;
            Base := Asr(Idx, 6 - UpL);
            Shift := (Asr(Idx * (1 shl UpL), 1)) and $1F;
            Dst[O + J] := (LeftCol[EDGE_OFS + Base] * (32 - Shift) +
              LeftCol[EDGE_OFS + Base + 1] * Shift + 16) shr 5;
          end;
        end;
      end;
    end
    else if PAngle > 180 then
    begin
      for J := 0 to W - 1 do
      begin
        Idx := (J + 1) * Dy;
        Base := Idx shr (6 - UpL);
        Shift := ((Idx shl UpL) shr 1) and $1F;
        O := DstOfs + J;
        for I := 0 to H - 1 do
        begin
          Dst[O] := (LeftCol[EDGE_OFS + Base] * (32 - Shift) +
            LeftCol[EDGE_OFS + Base + 1] * Shift + 16) shr 5;
          Inc(Base, 1 shl UpL);
          Inc(O, DstStride);
        end;
      end;
    end
    else if PAngle = 90 then
    begin
      for I := 0 to H - 1 do
      begin
        O := DstOfs + I * DstStride;
        for J := 0 to W - 1 do
          Dst[O + J] := AboveRow[EDGE_OFS + J];
      end;
    end
    else
    begin
      for I := 0 to H - 1 do
      begin
        O := DstOfs + I * DstStride;
        V := LeftCol[EDGE_OFS + I];
        for J := 0 to W - 1 do
          Dst[O + J] := V;
      end;
    end;
    Exit;
  end;

  case P.Mode of
    R_SMOOTH_PRED:
      begin
        Lw := LeftCol[EDGE_OFS + H - 1];
        Ah := AboveRow[EDGE_OFS + W - 1];
        for I := 0 to H - 1 do
        begin
          WY := Sm_Weights_All[H + I];
          O := DstOfs + I * DstStride;
          for J := 0 to W - 1 do
          begin
            WX := Sm_Weights_All[W + J];
            V := WY * AboveRow[EDGE_OFS + J] + (256 - WY) * Lw +
              WX * LeftCol[EDGE_OFS + I] + (256 - WX) * Ah;
            Dst[O + J] := (V + 256) shr 9;
          end;
        end;
      end;
    R_SMOOTH_V_PRED:
      begin
        Lw := LeftCol[EDGE_OFS + H - 1];
        for I := 0 to H - 1 do
        begin
          WY := Sm_Weights_All[H + I];
          O := DstOfs + I * DstStride;
          for J := 0 to W - 1 do
            Dst[O + J] := (WY * AboveRow[EDGE_OFS + J] + (256 - WY) * Lw + 128) shr 8;
        end;
      end;
    R_SMOOTH_H_PRED:
      begin
        Ah := AboveRow[EDGE_OFS + W - 1];
        for I := 0 to H - 1 do
        begin
          O := DstOfs + I * DstStride;
          for J := 0 to W - 1 do
          begin
            WX := Sm_Weights_All[W + J];
            Dst[O + J] := (WX * LeftCol[EDGE_OFS + I] + (256 - WX) * Ah + 128) shr 8;
          end;
        end;
      end;
    R_DC_PRED:
      begin
        if P.HaveLeft and P.HaveAbove then
        begin
          Sum := 0;
          for K := 0 to H - 1 do Sum := Sum + LeftCol[EDGE_OFS + K];
          for K := 0 to W - 1 do Sum := Sum + AboveRow[EDGE_OFS + K];
          Sum := Sum + ((W + H) shr 1);
          Avg := Sum div (W + H);
        end
        else if P.HaveLeft then
        begin
          Sum := 0;
          for K := 0 to H - 1 do Sum := Sum + LeftCol[EDGE_OFS + K];
          Avg := (Sum + (H shr 1)) shr P.Log2H;
          if Avg > MaxV then Avg := MaxV;
        end
        else if P.HaveAbove then
        begin
          Sum := 0;
          for K := 0 to W - 1 do Sum := Sum + AboveRow[EDGE_OFS + K];
          Avg := (Sum + (W shr 1)) shr P.Log2W;
          if Avg > MaxV then Avg := MaxV;
        end
        else
          Avg := 1 shl (P.BitDepth - 1);
        for I := 0 to H - 1 do
        begin
          O := DstOfs + I * DstStride;
          for J := 0 to W - 1 do
            Dst[O + J] := Avg;
        end;
      end;
  else
    begin
      (* PAETH_PRED: basic intra prediction 7.11.2.2 *)
      TopLeft := AboveRow[EDGE_OFS - 1];
      for I := 0 to H - 1 do
      begin
        O := DstOfs + I * DstStride;
        for J := 0 to W - 1 do
        begin
          PBase := AboveRow[EDGE_OFS + J] + LeftCol[EDGE_OFS + I] - TopLeft;
          PLeft := Abs(PBase - LeftCol[EDGE_OFS + I]);
          PTop := Abs(PBase - AboveRow[EDGE_OFS + J]);
          PTopLeft := Abs(PBase - TopLeft);
          if (PLeft <= PTop) and (PLeft <= PTopLeft) then
            Dst[O + J] := LeftCol[EDGE_OFS + I]
          else if PTop <= PTopLeft then
            Dst[O + J] := AboveRow[EDGE_OFS + J]
          else
            Dst[O + J] := TopLeft;
        end;
      end;
    end;
  end;
end;

procedure Av1PredictIntra(var Plane: TAv1Plane; const P: TAv1IntraParams);
var
  X0, Y0, W, H: Integer;
begin
  if (P.Log2W < 2) or (P.Log2W > 6) or (P.Log2H < 2) or (P.Log2H > 6) then
    Exit;
  (* the edges read reach one sample left / above and up to w + h to the
     right / below (clamped to MaxX / MaxY) *)
  X0 := P.X; Y0 := P.Y;
  W := 1 shl P.Log2W; H := 1 shl P.Log2H;
  if P.HaveLeft then Dec(X0);
  if P.HaveAbove then Dec(Y0);
  if not BlockFits(Plane, X0, Y0, P.X + W - X0, P.Y + H - Y0) then
    Exit;
  if P.HaveAbove and ((P.MaxX >= Plane.Stride) or (P.MaxX < P.X)) then
    Exit;
  if P.HaveLeft and ((Int64(P.MaxY + 1) * Plane.Stride > Length(Plane.Data)) or (P.MaxY < P.Y)) then
    Exit;
  Av1PredictIntraTo(Plane, P, Plane.Data, P.Y * Plane.Stride + P.X, Plane.Stride);
end;

(* ---------------------------------------------------------------------- *)
(* 7.11.5 chroma from luma                                                 *)

procedure Av1PredictChromaFromLumaTo(const Luma: TAv1Plane; const P: TAv1CflParams;
  var Dst: array of Word; DstOfs, DstStride: Integer);
var
  L: array[0..32 * 32 - 1] of Integer;
  W, H, I, J, LumaY, LumaX, T, V, LumaAvg, MaxV, O, LS, Sh: Integer;
begin
  if (P.TxSz < 0) or (P.TxSz > 18) then
    Exit;
  W := 1 shl Tx_Width_Log2_Tab[P.TxSz];
  H := 1 shl Tx_Height_Log2_Tab[P.TxSz];
  if (W > 32) or (H > 32) then
    Exit;
  LS := Luma.Stride;
  (* every luma sample read lies in [0, MaxLumaW) x [0, MaxLumaH) *)
  if (P.MaxLumaW < (1 shl P.SubX)) or (P.MaxLumaH < (1 shl P.SubY)) or
     (P.MaxLumaW > LS) or (Int64(P.MaxLumaH) * LS > Length(Luma.Data)) then
    Exit;
  Sh := 3 - P.SubX - P.SubY;
  LumaAvg := 0;
  for I := 0 to H - 1 do
  begin
    LumaY := (P.StartY + I) shl P.SubY;
    if LumaY > P.MaxLumaH - (1 shl P.SubY) then
      LumaY := P.MaxLumaH - (1 shl P.SubY);
    if LumaY < 0 then LumaY := 0;
    for J := 0 to W - 1 do
    begin
      LumaX := (P.StartX + J) shl P.SubX;
      if LumaX > P.MaxLumaW - (1 shl P.SubX) then
        LumaX := P.MaxLumaW - (1 shl P.SubX);
      if LumaX < 0 then LumaX := 0;
      O := LumaY * LS + LumaX;
      T := Luma.Data[O];
      if P.SubX <> 0 then
        T := T + Luma.Data[O + 1];
      if P.SubY <> 0 then
      begin
        T := T + Luma.Data[O + LS];
        if P.SubX <> 0 then
          T := T + Luma.Data[O + LS + 1];
      end;
      V := T shl Sh;
      L[I * W + J] := V;
      LumaAvg := LumaAvg + V;
    end;
  end;
  LumaAvg := Round2(LumaAvg, Tx_Width_Log2_Tab[P.TxSz] + Tx_Height_Log2_Tab[P.TxSz]);
  MaxV := (1 shl P.BitDepth) - 1;
  for I := 0 to H - 1 do
  begin
    O := DstOfs + I * DstStride;
    for J := 0 to W - 1 do
    begin
      V := Dst[O + J] + Round2Signed(P.Alpha * (L[I * W + J] - LumaAvg), 6);
      if V < 0 then V := 0 else if V > MaxV then V := MaxV;
      Dst[O + J] := V;
    end;
  end;
end;

procedure Av1PredictChromaFromLuma(var Chroma: TAv1Plane; const Luma: TAv1Plane;
  const P: TAv1CflParams);
begin
  if (P.TxSz < 0) or (P.TxSz > 18) or not BlockFits(Chroma, P.StartX, P.StartY,
    1 shl Tx_Width_Log2_Tab[P.TxSz], 1 shl Tx_Height_Log2_Tab[P.TxSz]) then
    Exit;
  Av1PredictChromaFromLumaTo(Luma, P, Chroma.Data,
    P.StartY * Chroma.Stride + P.StartX, Chroma.Stride);
end;

(* ---------------------------------------------------------------------- *)
(* 7.11.3 subset for intra block copy                                      *)

procedure Av1PredictIntraBCTo(var Ctx: TAv1ReconCtx; const Src: TAv1Plane;
  const P: TAv1IntraBCParams; var Dst: array of Word; DstOfs, DstStride: Integer);
var
  StartX, StartY, LastX, LastY, InterH, Round0, Round1, R, C, PosY, PosX: Integer;
  FX, FY, F0, F1, G0, G1, S, MaxV, RowO, O, X0: Integer;
begin
  if (P.W <= 0) or (P.H <= 0) or (P.W > 128) or (P.H > 128) then
    Exit;
  (* 7.11.3.3 with xScale = yScale = 1 << REF_SCALE_SHIFT (intrabc never scales):
     startX = ( ( x << SUBPEL_BITS ) + ( ( 2 * mv[1] ) >> subX ) ) << 6 + off,
     xStep = yStep = 1 << SCALE_SUBPEL_BITS *)
  StartX := ((P.X shl 4) + Asr(2 * P.MvCol, P.SubX)) * 64 + 32;
  StartY := ((P.Y shl 4) + Asr(2 * P.MvRow, P.SubY)) * 64 + 32;
  LastX := ((P.MiColsPx + P.SubX) shr P.SubX) - 1;
  LastY := ((P.MiRowsPx + P.SubY) shr P.SubY) - 1;
  (* corrupt-input guard: stay inside the source plane's storage *)
  if LastX > Src.Stride - 1 then LastX := Src.Stride - 1;
  if (Src.Stride > 0) and (LastY > Length(Src.Data) div Src.Stride - 1) then
    LastY := Length(Src.Data) div Src.Stride - 1;
  if (LastX < 0) or (LastY < 0) then
    Exit;
  InterH := P.H + 7; (* ((h - 1) * yStep + (1 << 10) - 1) >> 10) + 8 *)
  if P.BitDepth = 12 then
  begin
    Round0 := 5;
    Round1 := 9;
  end
  else
  begin
    Round0 := 3;
    Round1 := 11;
  end;
  MaxV := (1 shl P.BitDepth) - 1;
  (* BILINEAR (Subpel_Filters[ 3 ]): taps 3 and 4 are 128 - 8f and 8f *)
  FX := Asr(StartX, 6) and 15;
  F0 := 128 - 8 * FX;
  F1 := 8 * FX;
  X0 := Asr(StartX, 10);
  for R := 0 to InterH - 1 do
  begin
    PosY := Asr(StartY, 10) + R - 3;
    if PosY < 0 then PosY := 0 else if PosY > LastY then PosY := LastY;
    RowO := PosY * Src.Stride;
    for C := 0 to P.W - 1 do
    begin
      PosX := X0 + C;
      if PosX < 0 then S := Src.Data[RowO] * F0
      else if PosX > LastX then S := Src.Data[RowO + LastX] * F0
      else S := Src.Data[RowO + PosX] * F0;
      Inc(PosX);
      if PosX < 0 then S := S + Src.Data[RowO] * F1
      else if PosX > LastX then S := S + Src.Data[RowO + LastX] * F1
      else S := S + Src.Data[RowO + PosX] * F1;
      Ctx.Inter[R * 128 + C] := Round2(S, Round0);
    end;
  end;
  FY := Asr(StartY and 1023, 6) and 15;
  G0 := 128 - 8 * FY;
  G1 := 8 * FY;
  for R := 0 to P.H - 1 do
  begin
    (* (p >> 10) + t with p = (y & 1023) + yStep * r, taps t = 3, 4 *)
    O := DstOfs + R * DstStride;
    RowO := (((StartY and 1023) shr 10) + R + 3) * 128;
    for C := 0 to P.W - 1 do
    begin
      S := Ctx.Inter[RowO + C] * G0 + Ctx.Inter[RowO + 128 + C] * G1;
      S := Round2(S, Round1);
      if S < 0 then S := 0 else if S > MaxV then S := MaxV;
      Dst[O + C] := S;
    end;
  end;
end;

procedure Av1PredictIntraBC(var Ctx: TAv1ReconCtx; var Plane: TAv1Plane;
  const P: TAv1IntraBCParams);
begin
  if not BlockFits(Plane, P.X, P.Y, P.W, P.H) then
    Exit;
  Av1PredictIntraBCTo(Ctx, Plane, P, Plane.Data, P.Y * Plane.Stride + P.X, Plane.Stride);
end;

(* ---------------------------------------------------------------------- *)
(* 7.11.4 palette prediction                                               *)

procedure Av1PredictPalette(var Plane: TAv1Plane; StartX, StartY, TxSz: Integer;
  const Palette: array of Integer; const ColorMap: array of Byte;
  MapOfs, MapStride: Integer);
var
  W, H, I, J, O, M, C: Integer;
begin
  if (TxSz < 0) or (TxSz > 18) or (Length(Palette) = 0) then
    Exit;
  W := 1 shl Tx_Width_Log2_Tab[TxSz];
  H := 1 shl Tx_Height_Log2_Tab[TxSz];
  if not BlockFits(Plane, StartX, StartY, W, H) then
    Exit;
  if (MapOfs < 0) or (MapStride < W) or (MapOfs + (H - 1) * MapStride + W > Length(ColorMap)) then
    Exit;
  for I := 0 to H - 1 do
  begin
    O := (StartY + I) * Plane.Stride + StartX;
    M := MapOfs + I * MapStride;
    for J := 0 to W - 1 do
    begin
      C := ColorMap[M + J];
      if C > High(Palette) then C := 0;
      C := Palette[C];
      if (C < 0) or (C > 65535) then C := 0;
      Plane.Data[O + J] := C;
    end;
  end;
end;

initialization
  BuildTables;
end.
