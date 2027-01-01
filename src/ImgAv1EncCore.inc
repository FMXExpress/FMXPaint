(* ImgAv1EncCore.inc - part of ImgAv1Enc.pas: the encoder proper. *)

const
  (* typed, so that Delphi Win32 does not use them as Extended *)
  C_0_115: Double = 0.115;
  C_0_9: Double = 0.9;
  C_0_03: Double = 0.03;
  C_0_12: Double = 0.12;

const
  SB4 = 16;                  (* 64x64 superblock in 4x4 units *)
  COST_ONE_BIT = 256;        (* rate unit: 1/256 bit *)
  MAX_TILES = 64;
  BD_OFS = 1;                (* BlockDecoded index offset (spec index -1 -> 0) *)
  PAL_STRIDE = 72;           (* color index map stride *)

type
  TBlkDec = record
    YMode, UVMode: Byte;
    AngleY, AngleUV: ShortInt;
    CflU, CflV: ShortInt;
    UseFilterIntra: Boolean;
    FilterIntraMode: Byte;
    TxDepth: Byte;
    Skip: Boolean;
    PalSizeY, PalSizeUV: Byte;
    PalRef: Integer;          (* re-pass: index into FramePal *)
  end;

  TPalEntry = record
    Y, U, V: array[0..7] of Word;
  end;

  TScanArr = array of Integer;

  TBlockDecodedArr = array[0..2, 0..SB4 + 2, 0..SB4 + 2] of Boolean;

  (* Everything a node of the partition search must restore. *)
  TNodeState = record
    Pix: array[0..2] of TAv1Samples;                 (* 64x64 (luma) region *)
    AL, AD, LL, LD: array[0..2] of array[0..SB4 - 1] of Byte;  (* level/dc contexts *)
    MiS, YM, UVM, SK, TXS, TXT: array[0..SB4 * SB4 - 1] of Byte;
    BD: TBlockDecodedArr;
    Dec: array[0..SB4 * SB4 - 1] of TBlkDec;
    Pal: array[0..SB4 * SB4 - 1] of TPalEntry;
    PalSz: array[0..1, 0..SB4 * SB4 - 1] of Byte;
    PalCol: array[0..1, 0..SB4 * SB4 * 8 - 1] of Word;
  end;
  PNodeState = ^TNodeState;

  TCdefSyms = record
    Count: Integer;
  end;

  TAv1Enc = class
  public
    (* picture *)
    W, H, BitDepth, SubX, SubY, NumPlanes: Integer;
    Mono: Boolean;
    MiCols, MiRows, MiStride, MiRowsAlloc: Integer;
    PlaneW, PlaneH: array[0..2] of Integer;   (* allocated plane size *)
    Src, Rec: array[0..2] of TAv1Plane;
    ColorPrimaries, TransferCharacteristics, MatrixCoefficients: Integer;
    FullRange: Boolean;
    ChromaSamplePosition: Integer;
    SeqProfile, SeqLevelIdx: Integer;

    (* coding parameters *)
    Speed: Integer;
    BaseQ: Integer;
    Lossless: Boolean;
    TxMode: Integer;
    ReducedTxSet: Boolean;
    EnableFilterIntra, EnableEdgeFilter, EnableCdef: Boolean;
    DcQ, AcQ: array[0..2] of Integer;
    Lambda: Double;
    LfLevel: array[0..3] of Integer;
    LfSharpness: Integer;
    CdefDamping, CdefBits: Integer;
    CdefYPri, CdefYSec, CdefUvPri, CdefUvSec: array[0..7] of Integer;

    (* tiles *)
    TileColsLog2, TileRowsLog2, TileCols, TileRows: Integer;
    MiColStarts, MiRowStarts: array[0..MAX_TILES] of Integer;
    MiRowStart, MiRowEnd, MiColStart, MiColEnd: Integer;

    (* decoder-mirror per 4x4 arrays, index row * MiStride + col *)
    MiSizes, YModes, UVModes, Skips, TxSizes, TxTypeMap: TBytes;
    LfTxSizes: array[0..2] of TBytes;    (* LoopfilterTxSizes, index (row>>subY)*MiStride+(col>>subX) *)
    AboveLevel, AboveDc: array[0..2] of TBytes;
    LeftLevel, LeftDc: array[0..2] of TBytes;
    BlockDecoded: TBlockDecodedArr;
    CdefIdxMap: array of ShortInt;       (* per 64x64: (row>>4) * CdefCols + (col>>4) *)
    CdefCols: Integer;
    CdefChoice: array of ShortInt;       (* encoder's chosen cdef_idx per 64x64 *)
    (* decisions of every superblock (for the second emission pass) *)
    SbDecStore: array of TBlkDec;        (* [sb * 256 + i] *)
    SbPartStore: TBytes;                 (* [sb * 1280 + depth * 256 + r * 16 + c] *)
    RePass: Boolean;
    (* palette (screen content) *)
    AllowSct: Boolean;
    PaletteSizeY, PaletteSizeUV: Integer;
    PalY, PalU, PalV: array[0..7] of Integer;
    ColorMapY, ColorMapUV: array[0..PAL_STRIDE * PAL_STRIDE - 1] of Byte;
    PalSizes: array[0..1] of TBytes;         (* per 4x4 *)
    PalColors: array[0..1] of TAv1Samples;   (* per 4x4, 8 entries *)
    SbPal: array[0..SB4 * SB4 - 1] of TPalEntry;
    FramePal: array of TPalEntry;
    FramePalCount: Integer;

    (* entropy coding *)
    Cdf: TAv1Cdfs;
    Wr: TAv1SymWriter;
    Emit: Boolean;          (* True: write symbols; False: accumulate Rate *)
    Rate: Int64;            (* 1/256 bits *)
    Dist: Int64;            (* SSE *)
    NonZero: Boolean;       (* some tx block of the current pass had eob > 0 *)

    (* block state = spec globals of the block being coded *)
    MiRow, MiCol, MiSize: Integer;
    HasChroma, AvailU, AvailL, AvailUChroma, AvailLChroma: Boolean;
    YMode, UVMode, AngleDeltaY, AngleDeltaUV: Integer;
    UseFilterIntra: Boolean;
    FilterIntraMode: Integer;
    CflAlphaU, CflAlphaV: Integer;
    TxSize: Integer;
    Skip: Boolean;
    MaxLumaW, MaxLumaH: Integer;
    TxTypeSearch: Boolean;  (* phase 1: choose luma tx types; phase 2: read TxTypeMap *)

    (* decisions of the current superblock *)
    SbRow, SbCol: Integer;
    Decs: array[0..SB4 * SB4 - 1] of TBlkDec;
    PartDec: array[0..4, 0..SB4 - 1, 0..SB4 - 1] of Byte;

    (* scratch *)
    RCtx: TAv1ReconCtx;
    ResBuf: TAv1IntArray;      (* 64 * 64 residual *)
    CoefBuf, TmpBuf: array of Double;
    QuantBuf: TAv1IntArray;    (* 32 * 32 *)
    BestQuant: TAv1IntArray;
    LevelBuf: TAv1IntArray;    (* 32 * 32 levels for contexts *)
    PredBuf: TAv1Samples;
    Scans: array[0..TX_SIZES_ALL - 1, 0..2] of TScanArr;
    NodeStates: array[0..5, 0..1] of PNodeState;
    TxTypeToSym1, TxTypeToSym2: array[0..15] of Integer;

    (* options derived from Speed *)
    MinPartLog, MaxPartLog: Integer;   (* allowed leaf block log2 sizes (luma) *)
    NumLumaRd, NumUvRd: Integer;
    UseAngleDelta, UseFilterIntraSearch, UseHorzVert, UseTxDepth: Boolean;
    TxTypeLevel: Integer;              (* 0 DCT only, 1 + mode default, 2 full set *)
    UseCfl: Boolean;
    SplitSkipFactor, HorzVertWindow: Double;
    VarPruneLow, VarPruneHigh: Double;
    LeafDist: Double;                  (* distortion of the last EvalLeaf *)
    NumWorkers: Integer;               (* threads for the frame-level searches *)

    constructor Create;
    destructor Destroy; override;
    procedure Setup(const Img: TAv1Image; const Opts: TAv1EncodeOptions);
    procedure InitWorker(M: TAv1Enc);
    procedure CopyPostParams(M: TAv1Enc);
    procedure ChooseTiles;
    function Encode: TBytes;

    (* headers *)
    function SequenceHeaderObu: TBytes;
    procedure WriteFrameHeader(var B: TAv1BitWriter);

    (* entropy helpers *)
    procedure Put(C: PAv1Cdf; N, S: Integer);
    procedure PutBool(V: Integer);
    procedure PutLiteral(NBits, V: Integer);
    function SymCost(C: PAv1Cdf; S: Integer): Integer;

    (* contexts and spec helpers *)
    function Idx(R, C: Integer): Integer;
    function IsInside(R, C: Integer): Boolean;
    function BD(Plane, Y, X: Integer): Boolean;
    procedure SetBD(Plane, Y, X: Integer; V: Boolean);
    procedure ClearBlockDecodedFlags(R, C: Integer);
    procedure SetupBlock(R, C, BSize: Integer);
    function FilterType(Plane: Integer): Integer;
    function IsSmooth(Row, Col, Plane: Integer): Boolean;
    function PlaneResidualSize(Plane: Integer): Integer;
    function GetTxSize(Plane, TxSz: Integer): Integer;
    function GetTxSet(TxSz: Integer): Integer;
    function ComputeTxType(Plane, TxSz, BlockX, BlockY: Integer): Integer;
    function CflAllowed: Boolean;

    (* syntax *)
    procedure CodePartitionSymbol(R, C, BSize, Partition: Integer);
    function PartitionCost(R, C, BSize, Partition: Integer): Integer;
    procedure CodeModeInfoY;
    procedure CodeModeInfoUV;
    procedure CodeSkip;
    procedure CodeCdef;
    procedure CodeTxSize;
    procedure CodeFilterIntra;
    procedure CodeTxDepth;
    function PaletteAllowed: Boolean;
    function GetPaletteCache(Plane: Integer; var Cache: array of Integer): Integer;
    procedure CodePaletteColors(Plane, N: Integer; const Pal: array of Integer);
    procedure CodePaletteModeInfoY;
    procedure CodePaletteModeInfoUV;
    procedure CodeColorMap(const Map: array of Byte; Stride, N, OnW, OnH: Integer; IsY: Boolean);
    procedure PaletteDims(Plane: Integer; out BW, BH, OnW, OnH: Integer);
    procedure CodePaletteTokensY;
    procedure CodePaletteTokensUV;
    procedure BuildColorMap(Plane: Integer);
    function PaletteCandidates(Plane: Integer; var Pals, PalsV: array of Integer;
      var Sizes: array of Integer; MaxCands: Integer): Integer;
    procedure DetectScreenContent;
    procedure CodeCoeffs(Plane, X4, Y4, TxSz, TxType: Integer; const Q: TAv1IntArray; Eob: Integer);
    function AllZeroCtx(Plane, X4, Y4, W4, H4, TxSz: Integer): Integer;
    function DcSignCtx(Plane, X4, Y4, W4, H4: Integer): Integer;
    procedure SetCoeffContexts(Plane, X4, Y4, W4, H4, CulLevel, DcCat: Integer);

    (* transform blocks *)
    procedure TransformBlock(Plane, BaseX, BaseY, TxSz, X, Y: Integer);
    procedure ResidualPlane(Plane: Integer);
    function QuantizeBlock(Plane, TxSz, TxType: Integer; var Q: TAv1IntArray;
      out QDist: Double): Integer;
    function CoeffRate(Plane, X4, Y4, TxSz, TxType: Integer; const Q: TAv1IntArray; Eob: Integer): Integer;
    function BlockSse(Plane, X, Y, BW, BH: Integer): Int64;

    (* phase 1 search / phase 2 replay *)
    function SearchPartition(R, C, BSize, Depth: Integer): Double;
    function EvalLeaf(R, C, BSize: Integer): Double;
    procedure StoreBlockInfo;
    procedure SaveNode(S: PNodeState; R, C, BSize: Integer);
    procedure RestoreNode(S: PNodeState; R, C, BSize: Integer);
    procedure WritePartition(R, C, BSize, Depth: Integer);
    procedure WriteBlock(R, C, BSize: Integer);
    procedure EncodeTile(TileRow, TileCol: Integer; out Data: TBytes);
    procedure PostFilterSearch;
    procedure ResetBlockContext(BW4, BH4: Integer);
    procedure ClearAboveContext;
    procedure ClearLeftContext;
  end;

  PAv1TileData = ^TBytes;
  TAv1BoolArr = array of Boolean;

  (* parallel tile coding: every worker takes the next free tile *)
  TAv1TileJob = record
    Next: Integer;             (* next tile to take, atomically incremented *)
    Count: Integer;
    Second: Boolean;           (* re-emission pass: only the worker's own tiles *)
    Owner: array of Integer;   (* tile -> worker index of the first pass *)
    Tiles: PAv1TileData;       (* = @Tiles[0] of the caller *)
    ErrCount: Integer;         (* the first failing worker sets Error *)
    Error: string;
  end;
  PAv1TileJob = ^TAv1TileJob;

  (* runs Proc(Data) on a thread; several threads share one Data and take
     work items from it with AtomicNext *)
  TAv1WorkProc = procedure(Data: Pointer);
  TAv1WorkThread = class(TThread)
  public
    Proc: TAv1WorkProc;
    Data: Pointer;
  protected
    procedure Execute; override;
  end;

  TAv1TileThread = class(TThread)
  public
    Enc: TAv1Enc;
    Job: PAv1TileJob;
    Index: Integer;
  protected
    procedure Execute; override;
  end;

var
  GCostTab: array[0..32768] of Integer;
  GCostReady: Boolean = False;

function AtomicNext(var V: Integer): Integer;
begin
  {$IFDEF FPC}
  Result := InterLockedIncrement(V);
  {$ELSE}
  Result := AtomicIncrement(V);
  {$ENDIF}
end;

{$IF not Defined(FPC) and Defined(CPUX86)}
  {$DEFINE AV1_X87}
{$IFEND}

type
  {$WARN SYMBOL_PLATFORM OFF}
  TAv1FpuState = {$IFDEF AV1_X87}TFPUPrecisionMode{$ELSE}Integer{$ENDIF};
  {$WARN SYMBOL_PLATFORM ON}

(* x87 (Delphi Win32): round every operation to Double, as SSE does *)
function EncFloatBegin: TAv1FpuState;
begin
  {$IFDEF AV1_X87}
  {$WARN SYMBOL_PLATFORM OFF}
  Result := SetPrecisionMode(pmDouble);
  {$WARN SYMBOL_PLATFORM ON}
  {$ELSE}
  Result := 0;
  {$ENDIF}
end;

procedure EncFloatEnd(S: TAv1FpuState);
begin
  {$IFDEF AV1_X87}
  {$WARN SYMBOL_PLATFORM OFF}
  SetPrecisionMode(S);
  {$WARN SYMBOL_PLATFORM ON}
  {$ENDIF}
end;

procedure TAv1WorkThread.Execute;
begin
  EncFloatBegin;
  Proc(Data);
end;

(* Proc(Data) on N threads at once (the caller's thread is one of them).
   A thread that cannot be started just leaves its share to the others,
   so Proc must take its work items from a shared counter. *)
procedure RunWorkers(Proc: TAv1WorkProc; Data: Pointer; N: Integer);
var
  Th: array of TAv1WorkThread;
  I: Integer;
begin
  SetLength(Th, Max(N, 1));
  for I := 1 to N - 1 do
  begin
    Th[I] := nil;
    try
      Th[I] := TAv1WorkThread.Create(True);
      Th[I].Proc := Proc;
      Th[I].Data := Data;
      Th[I].FreeOnTerminate := False;
      Th[I].Start;
    except
      FreeAndNil(Th[I]);
    end;
  end;
  Proc(Data);
  for I := 1 to N - 1 do
    if Th[I] <> nil then
    begin
      Th[I].WaitFor;
      Th[I].Free;
    end;
end;

procedure InitCostTab;
var
  I: Integer;
begin
  if GCostReady then
    Exit;
  GCostTab[0] := 16 * COST_ONE_BIT;
  for I := 1 to 32768 do
    GCostTab[I] := Round(-Log2(I / 32768) * COST_ONE_BIT);
  GCostReady := True;
end;

function Av1QualityToQIndex(Quality: Integer): Integer;
begin
  if Quality >= 100 then
    Result := 0
  else
  begin
    if Quality < 0 then Quality := 0;
    (* roughly libavif's mapping: quantizer = (100 - q) * 63 / 100, qindex ~ 4 * quantizer *)
    Result := Round((100 - Quality) * 255 / 100);
    if Result < 1 then Result := 1;
    if Result > 255 then Result := 255;
  end;
end;

{ ---------------------------------------------------------------------- }

constructor TAv1Enc.Create;
var
  I, J: Integer;
begin
  inherited Create;
  InitCostTab;
  InitBasis;
  Av1ReconInit(RCtx);
  SetLength(ResBuf, 64 * 64);
  SetLength(CoefBuf, 64 * 64);
  SetLength(TmpBuf, 64 * 64);
  SetLength(QuantBuf, 32 * 32);
  SetLength(BestQuant, 32 * 32);
  SetLength(LevelBuf, 32 * 32);
  SetLength(PredBuf, 64 * 64);
  for I := 0 to 5 do
    for J := 0 to 1 do
    begin
      New(NodeStates[I, J]);
      SetLength(NodeStates[I, J]^.Pix[0], 64 * 64);
      SetLength(NodeStates[I, J]^.Pix[1], 64 * 64);
      SetLength(NodeStates[I, J]^.Pix[2], 64 * 64);
    end;
end;

destructor TAv1Enc.Destroy;
var
  I, J: Integer;
begin
  for I := 0 to 5 do
    for J := 0 to 1 do
      Dispose(NodeStates[I, J]);
  inherited Destroy;
end;

procedure CopyScan(var Dst: TScanArr; const Src: array of Byte); overload;
var
  I: Integer;
begin
  SetLength(Dst, Length(Src));
  for I := 0 to High(Src) do
    Dst[I] := Src[I];
end;

procedure CopyScan(var Dst: TScanArr; const Src: array of Word); overload;
var
  I: Integer;
begin
  SetLength(Dst, Length(Src));
  for I := 0 to High(Src) do
    Dst[I] := Src[I];
end;

procedure TAv1Enc.Setup(const Img: TAv1Image; const Opts: TAv1EncodeOptions);
var
  P, X, Y, PW, PH, SW, SH, I, T, MaxV: Integer;
  Quality: Integer;
  Q: Double;
begin
  W := Img.Width;
  H := Img.Height;
  BitDepth := Img.BitDepth;
  Mono := Img.Mono;
  if Mono then
  begin
    SubX := 1;
    SubY := 1;
    NumPlanes := 1;
  end
  else
  begin
    SubX := Img.SubX;
    SubY := Img.SubY;
    NumPlanes := 3;
  end;
  ColorPrimaries := Img.ColorPrimaries;
  TransferCharacteristics := Img.TransferCharacteristics;
  MatrixCoefficients := Img.MatrixCoefficients;
  FullRange := Img.FullRange;
  ChromaSamplePosition := Img.ChromaSamplePosition;

  (* profile *)
  if (BitDepth = 12) or ((not Mono) and (SubX = 1) and (SubY = 0)) then
    SeqProfile := 2
  else if (not Mono) and (SubX = 0) and (SubY = 0) then
    SeqProfile := 1
  else
    SeqProfile := 0;
  (* sRGB identity matrix forces 4:4:4 and full range in color_config *)
  if (not Mono) and (ColorPrimaries = CP_BT_709) and (TransferCharacteristics = TC_SRGB) and
    (MatrixCoefficients = MC_IDENTITY) then
  begin
    if (SubX <> 0) or (SubY <> 0) then
      MatrixCoefficients := MC_UNSPECIFIED
    else
      FullRange := True;
  end;

  MiCols := 2 * ((W + 7) shr 3);
  MiRows := 2 * ((H + 7) shr 3);
  MiStride := ((MiCols + SB4 - 1) div SB4) * SB4 + SB4;
  MiRowsAlloc := ((MiRows + SB4 - 1) div SB4) * SB4 + SB4;

  (* planes padded to whole superblocks; source edges replicated *)
  for P := 0 to NumPlanes - 1 do
  begin
    PW := ((MiCols + SB4 - 1) div SB4) * 64;
    PH := ((MiRows + SB4 - 1) div SB4) * 64;
    if P > 0 then
    begin
      PW := PW shr SubX;
      PH := PH shr SubY;
    end;
    PlaneW[P] := PW;
    PlaneH[P] := PH;
    Av1InitPlane(Src[P], PW, PH);
    Av1InitPlane(Rec[P], PW, PH);
    SW := Img.Planes[P].Width;
    SH := Img.Planes[P].Height;
    MaxV := (1 shl BitDepth) - 1;
    for Y := 0 to PH - 1 do
      for X := 0 to PW - 1 do
        Src[P].Data[Y * PW + X] := Min(MaxV, Av1PlaneSample(Img.Planes[P], Min(X, SW - 1), Min(Y, SH - 1)));
  end;

  SetLength(MiSizes, MiStride * MiRowsAlloc);
  SetLength(YModes, MiStride * MiRowsAlloc);
  SetLength(UVModes, MiStride * MiRowsAlloc);
  SetLength(Skips, MiStride * MiRowsAlloc);
  SetLength(TxSizes, MiStride * MiRowsAlloc);
  SetLength(TxTypeMap, MiStride * MiRowsAlloc);
  for P := 0 to 2 do
  begin
    SetLength(LfTxSizes[P], MiStride * MiRowsAlloc);
    SetLength(AboveLevel[P], MiStride);
    SetLength(AboveDc[P], MiStride);
    SetLength(LeftLevel[P], MiRowsAlloc);
    SetLength(LeftDc[P], MiRowsAlloc);
  end;
  CdefCols := (MiCols + 15) shr 4;
  SetLength(CdefIdxMap, CdefCols * ((MiRows + 15) shr 4));
  SetLength(CdefChoice, CdefCols * ((MiRows + 15) shr 4));
  for I := 0 to High(CdefChoice) do
    CdefChoice[I] := 0;
  SetLength(SbDecStore, Length(CdefChoice) * SB4 * SB4);
  SetLength(SbPartStore, Length(CdefChoice) * 5 * SB4 * SB4);

  (* scans *)
  CopyScan(Scans[TX_4X4, 0], Default_Scan_4x4);
  CopyScan(Scans[TX_4X4, 1], Mrow_Scan_4x4);
  CopyScan(Scans[TX_4X4, 2], Mcol_Scan_4x4);
  CopyScan(Scans[TX_8X8, 0], Default_Scan_8x8);
  CopyScan(Scans[TX_8X8, 1], Mrow_Scan_8x8);
  CopyScan(Scans[TX_8X8, 2], Mcol_Scan_8x8);
  CopyScan(Scans[TX_16X16, 0], Default_Scan_16x16);
  CopyScan(Scans[TX_16X16, 1], Mrow_Scan_16x16);
  CopyScan(Scans[TX_16X16, 2], Mcol_Scan_16x16);
  CopyScan(Scans[TX_32X32, 0], Default_Scan_32x32);
  CopyScan(Scans[TX_64X64, 0], Default_Scan_32x32);
  CopyScan(Scans[TX_4X8, 0], Default_Scan_4x8);
  CopyScan(Scans[TX_4X8, 1], Mrow_Scan_4x8);
  CopyScan(Scans[TX_4X8, 2], Mcol_Scan_4x8);
  CopyScan(Scans[TX_8X4, 0], Default_Scan_8x4);
  CopyScan(Scans[TX_8X4, 1], Mrow_Scan_8x4);
  CopyScan(Scans[TX_8X4, 2], Mcol_Scan_8x4);
  CopyScan(Scans[TX_8X16, 0], Default_Scan_8x16);
  CopyScan(Scans[TX_8X16, 1], Mrow_Scan_8x16);
  CopyScan(Scans[TX_8X16, 2], Mcol_Scan_8x16);
  CopyScan(Scans[TX_16X8, 0], Default_Scan_16x8);
  CopyScan(Scans[TX_16X8, 1], Mrow_Scan_16x8);
  CopyScan(Scans[TX_16X8, 2], Mcol_Scan_16x8);
  CopyScan(Scans[TX_16X32, 0], Default_Scan_16x32);
  CopyScan(Scans[TX_32X16, 0], Default_Scan_32x16);
  CopyScan(Scans[TX_32X64, 0], Default_Scan_32x32);
  CopyScan(Scans[TX_64X32, 0], Default_Scan_32x32);
  CopyScan(Scans[TX_4X16, 0], Default_Scan_4x16);
  CopyScan(Scans[TX_4X16, 1], Mrow_Scan_4x16);
  CopyScan(Scans[TX_4X16, 2], Mcol_Scan_4x16);
  CopyScan(Scans[TX_16X4, 0], Default_Scan_16x4);
  CopyScan(Scans[TX_16X4, 1], Mrow_Scan_16x4);
  CopyScan(Scans[TX_16X4, 2], Mcol_Scan_16x4);
  CopyScan(Scans[TX_8X32, 0], Default_Scan_8x32);
  CopyScan(Scans[TX_32X8, 0], Default_Scan_32x8);
  CopyScan(Scans[TX_16X64, 0], Default_Scan_16x32);
  CopyScan(Scans[TX_64X16, 0], Default_Scan_32x16);
  for I := 0 to 15 do
  begin
    TxTypeToSym1[I] := -1;
    TxTypeToSym2[I] := -1;
  end;
  for I := 0 to 6 do
    TxTypeToSym1[Tx_Type_Intra_Inv_Set1[I]] := I;
  for I := 0 to 4 do
    TxTypeToSym2[Tx_Type_Intra_Inv_Set2[I]] := I;

  (* coding parameters *)
  Speed := Opts.Speed;
  if Speed < 0 then Speed := 0;
  if Speed > 10 then Speed := 10;
  Quality := Opts.Quality;
  if Quality > 100 then Quality := 100;
  if Quality < 0 then Quality := 0;
  BaseQ := Av1QualityToQIndex(Quality);
  Lossless := BaseQ = 0;
  T := (BitDepth - 8) shr 1;
  for P := 0 to 2 do
  begin
    DcQ[P] := Dc_Qlookup[T, BaseQ];
    AcQ[P] := Ac_Qlookup[T, BaseQ];
  end;
  if Lossless then
    TxMode := ONLY_4X4
  else
    TxMode := TX_MODE_SELECT;
  ReducedTxSet := False;
  EnableFilterIntra := True;
  EnableEdgeFilter := True;
  EnableCdef := not Lossless;
  (* lambda per bit for SSE: high-rate theory dD/dR = (ln 2 / 6) * step^2,
     step = q / 8 in sample units; empirical factor *)
  Q := AcQ[0] / 8.0;
  Lambda := C_0_115 * Q * Q * C_0_9;
  if Lambda < 0.01 then Lambda := 0.01;
  for I := 0 to 3 do
    LfLevel[I] := 0;
  LfSharpness := 0;
  CdefDamping := 3;
  CdefBits := 0;
  for I := 0 to 7 do
  begin
    CdefYPri[I] := 0;
    CdefYSec[I] := 0;
    CdefUvPri[I] := 0;
    CdefUvSec[I] := 0;
  end;

  DetectScreenContent;
  if AllowSct then
    for P := 0 to 1 do
    begin
      SetLength(PalSizes[P], MiStride * MiRowsAlloc);
      SetLength(PalColors[P], MiStride * MiRowsAlloc * 8);
    end;
  FramePalCount := 0;

  (* speed presets *)
  MinPartLog := 2;
  MaxPartLog := 6;
  UseHorzVert := Speed <= 6;
  UseAngleDelta := Speed <= 4;
  UseFilterIntraSearch := Speed <= 3;
  UseTxDepth := Speed <= 7;
  UseCfl := Speed <= 8;
  if Speed <= 2 then begin NumLumaRd := 6; NumUvRd := 4; TxTypeLevel := 2; end
  else if Speed <= 5 then begin NumLumaRd := 3; NumUvRd := 3; TxTypeLevel := 2; end
  else if Speed <= 7 then begin NumLumaRd := 2; NumUvRd := 2; TxTypeLevel := 1; end
  else if Speed <= 9 then begin NumLumaRd := 1; NumUvRd := 1; TxTypeLevel := 1; end
  else begin NumLumaRd := 1; NumUvRd := 1; TxTypeLevel := 0; end;
  if Speed >= 9 then
    MinPartLog := 3;
  if Lossless then
  begin
    (* rate only: large lossless blocks rarely win, horz/vert little *)
    if Speed >= 4 then MaxPartLog := 5;
    if Speed >= 7 then MaxPartLog := 4;
    if Speed >= 5 then UseHorzVert := False;
  end;
  if Speed <= 2 then SplitSkipFactor := 0.05
  else if Speed <= 5 then SplitSkipFactor := 0.15
  else SplitSkipFactor := 0.3;
  if Speed <= 4 then HorzVertWindow := 0.1 else HorzVertWindow := 0.04;
  VarPruneLow := 0;
  VarPruneHigh := 0;
  if Speed >= 4 then
  begin
    VarPruneLow := C_0_03 * (Speed - 4);
    VarPruneHigh := 400.0 / (Speed - 3);
  end;
end;

{ ---------------------------------------------------------------------- }
{ entropy helpers }

procedure TAv1Enc.Put(C: PAv1Cdf; N, S: Integer);
var
  P: Integer;
begin
  if Emit then
    Av1SymEncode(Wr, C, N, S)
  else
  begin
    if S > 0 then P := C^[S] - C^[S - 1] else P := C^[0];
    Inc(Rate, GCostTab[P]);
  end;
end;

procedure TAv1Enc.PutBool(V: Integer);
begin
  if Emit then
    Av1SymBool(Wr, V)
  else
    Inc(Rate, COST_ONE_BIT);
end;

procedure TAv1Enc.PutLiteral(NBits, V: Integer);
begin
  if Emit then
    Av1SymLiteral(Wr, NBits, V)
  else
    Inc(Rate, NBits * COST_ONE_BIT);
end;

function TAv1Enc.SymCost(C: PAv1Cdf; S: Integer): Integer;
var
  P: Integer;
begin
  if S > 0 then P := C^[S] - C^[S - 1] else P := C^[0];
  Result := GCostTab[P];
end;

{ ---------------------------------------------------------------------- }
{ spec helpers }

function TAv1Enc.Idx(R, C: Integer): Integer;
begin
  Result := R * MiStride + C;
end;

function TAv1Enc.IsInside(R, C: Integer): Boolean;
begin
  Result := (C >= MiColStart) and (C < MiColEnd) and (R >= MiRowStart) and (R < MiRowEnd);
end;

function TAv1Enc.BD(Plane, Y, X: Integer): Boolean;
begin
  Result := BlockDecoded[Plane, Y + BD_OFS, X + BD_OFS];
end;

procedure TAv1Enc.SetBD(Plane, Y, X: Integer; V: Boolean);
begin
  BlockDecoded[Plane, Y + BD_OFS, X + BD_OFS] := V;
end;

procedure TAv1Enc.ClearBlockDecodedFlags(R, C: Integer);
var
  Plane, SX, SY, SbW4, SbH4, X, Y: Integer;
begin
  for Plane := 0 to NumPlanes - 1 do
  begin
    if Plane > 0 then begin SX := SubX; SY := SubY; end else begin SX := 0; SY := 0; end;
    SbW4 := (MiColEnd - C) shr SX;
    SbH4 := (MiRowEnd - R) shr SY;
    for Y := -1 to (SB4 shr SY) do
      for X := -1 to (SB4 shr SX) do
      begin
        if (Y < 0) and (X < SbW4) then
          SetBD(Plane, Y, X, True)
        else if (X < 0) and (Y < SbH4) then
          SetBD(Plane, Y, X, True)
        else
          SetBD(Plane, Y, X, False);
      end;
    SetBD(Plane, SB4 shr SY, -1, False);
  end;
end;

procedure TAv1Enc.SetupBlock(R, C, BSize: Integer);
var
  BW4, BH4: Integer;
begin
  MiRow := R;
  MiCol := C;
  MiSize := BSize;
  BW4 := Num_4x4_Blocks_Wide[BSize];
  BH4 := Num_4x4_Blocks_High[BSize];
  if (BH4 = 1) and (SubY <> 0) and ((MiRow and 1) = 0) then
    HasChroma := False
  else if (BW4 = 1) and (SubX <> 0) and ((MiCol and 1) = 0) then
    HasChroma := False
  else
    HasChroma := NumPlanes > 1;
  AvailU := IsInside(R - 1, C);
  AvailL := IsInside(R, C - 1);
  AvailUChroma := AvailU;
  AvailLChroma := AvailL;
  if HasChroma then
  begin
    if (SubY <> 0) and (BH4 = 1) then
      AvailUChroma := IsInside(R - 2, C);
    if (SubX <> 0) and (BW4 = 1) then
      AvailLChroma := IsInside(R, C - 2);
  end
  else
  begin
    AvailUChroma := False;
    AvailLChroma := False;
  end;
end;

function TAv1Enc.IsSmooth(Row, Col, Plane: Integer): Boolean;
var
  Mode: Integer;
begin
  if Plane = 0 then
    Mode := YModes[Idx(Row, Col)]
  else
    Mode := UVModes[Idx(Row, Col)];
  Result := (Mode = SMOOTH_PRED) or (Mode = SMOOTH_V_PRED) or (Mode = SMOOTH_H_PRED);
end;

function TAv1Enc.FilterType(Plane: Integer): Integer;
var
  AboveSmooth, LeftSmooth, Av: Boolean;
  R, C: Integer;
begin
  AboveSmooth := False;
  LeftSmooth := False;
  if Plane = 0 then Av := AvailU else Av := AvailUChroma;
  if Av then
  begin
    R := MiRow - 1;
    C := MiCol;
    if Plane > 0 then
    begin
      if (SubX <> 0) and ((MiCol and 1) = 0) then Inc(C);
      if (SubY <> 0) and ((MiRow and 1) <> 0) then Dec(R);
    end;
    AboveSmooth := IsSmooth(R, C, Plane);
  end;
  if Plane = 0 then Av := AvailL else Av := AvailLChroma;
  if Av then
  begin
    R := MiRow;
    C := MiCol - 1;
    if Plane > 0 then
    begin
      if (SubX <> 0) and ((MiCol and 1) <> 0) then Dec(C);
      if (SubY <> 0) and ((MiRow and 1) = 0) then Inc(R);
    end;
    LeftSmooth := IsSmooth(R, C, Plane);
  end;
  Result := Ord(AboveSmooth or LeftSmooth);
end;

function TAv1Enc.PlaneResidualSize(Plane: Integer): Integer;
begin
  if Plane = 0 then
    Result := MiSize
  else
    Result := Subsampled_Size[MiSize, SubX, SubY];
end;

function TAv1Enc.GetTxSize(Plane, TxSz: Integer): Integer;
var
  UvTx: Integer;
begin
  if Plane = 0 then
  begin
    Result := TxSz;
    Exit;
  end;
  UvTx := Max_Tx_Size_Rect[PlaneResidualSize(Plane)];
  if (Tx_Width[UvTx] = 64) or (Tx_Height[UvTx] = 64) then
  begin
    if Tx_Width[UvTx] = 16 then
      Result := TX_16X32
    else if Tx_Height[UvTx] = 16 then
      Result := TX_32X16
    else
      Result := TX_32X32;
  end
  else
    Result := UvTx;
end;

function TAv1Enc.GetTxSet(TxSz: Integer): Integer;
var
  Sqr, SqrUp: Integer;
begin
  Sqr := Tx_Size_Sqr[TxSz];
  SqrUp := Tx_Size_Sqr_Up[TxSz];
  if SqrUp > TX_32X32 then
    Result := TX_SET_DCTONLY
  else if SqrUp = TX_32X32 then
    Result := TX_SET_DCTONLY
  else if ReducedTxSet then
    Result := TX_SET_INTRA_2
  else if Sqr = TX_16X16 then
    Result := TX_SET_INTRA_2
  else
    Result := TX_SET_INTRA_1;
end;

function TAv1Enc.ComputeTxType(Plane, TxSz, BlockX, BlockY: Integer): Integer;
var
  TxSet: Integer;
begin
  if Lossless or (Tx_Size_Sqr_Up[TxSz] > TX_32X32) then
  begin
    Result := DCT_DCT;
    Exit;
  end;
  TxSet := GetTxSet(TxSz);
  if Plane = 0 then
  begin
    Result := TxTypeMap[Idx(BlockY, BlockX)];
    Exit;
  end;
  Result := Mode_To_Txfm[UVMode];
  if Tx_Type_In_Set_Intra[TxSet, Result] = 0 then
    Result := DCT_DCT;
end;

function TAv1Enc.CflAllowed: Boolean;
begin
  if Lossless and (PlaneResidualSize(1) = BLOCK_4X4) then
    Result := True
  else if (not Lossless) and (Max(Block_Width[MiSize], Block_Height[MiSize]) <= 32) then
    Result := True
  else
    Result := False;
end;

procedure TAv1Enc.ClearAboveContext;
var
  P: Integer;
begin
  for P := 0 to 2 do
  begin
    FillChar(AboveLevel[P][0], Length(AboveLevel[P]), 0);
    FillChar(AboveDc[P][0], Length(AboveDc[P]), 0);
  end;
end;

procedure TAv1Enc.ClearLeftContext;
var
  P: Integer;
begin
  for P := 0 to 2 do
  begin
    FillChar(LeftLevel[P][0], Length(LeftLevel[P]), 0);
    FillChar(LeftDc[P][0], Length(LeftDc[P]), 0);
  end;
end;

procedure TAv1Enc.ResetBlockContext(BW4, BH4: Integer);
var
  Plane, SX, SY, I: Integer;
begin
  for Plane := 0 to Ord(HasChroma) * 2 do
  begin
    if Plane > 0 then begin SX := SubX; SY := SubY; end else begin SX := 0; SY := 0; end;
    for I := MiCol shr SX to ((MiCol + BW4) shr SX) - 1 do
    begin
      AboveLevel[Plane][I] := 0;
      AboveDc[Plane][I] := 0;
    end;
    for I := MiRow shr SY to ((MiRow + BH4) shr SY) - 1 do
    begin
      LeftLevel[Plane][I] := 0;
      LeftDc[Plane][I] := 0;
    end;
  end;
end;

{ ---------------------------------------------------------------------- }
{ syntax: partition }

function PartitionCdfFor(var C: TAv1Cdfs; Bsl, Ctx: Integer; out N: Integer): PAv1Cdf;
begin
  case Bsl of
    1: begin Result := @C.Partition_W8[Ctx]; N := 4; end;
    2: begin Result := @C.Partition_W16[Ctx]; N := 10; end;
    3: begin Result := @C.Partition_W32[Ctx]; N := 10; end;
    4: begin Result := @C.Partition_W64[Ctx]; N := 10; end;
  else
    begin Result := @C.Partition_W128[Ctx]; N := 8; end;
  end;
end;

function CdfP(const C: TAv1Cdf; I: Integer): Integer;
begin
  if I < 0 then
    Result := 0
  else
    Result := C[I];
end;

(* the derived split_or_horz / split_or_vert cdfs *)
procedure DerivedPartitionCdf(const PC: TAv1Cdf; BSize: Integer; Horz: Boolean; var Out: TAv1Cdf);
var
  PSum: Integer;
begin
  if Horz then
  begin
    PSum := (CdfP(PC, PARTITION_VERT) - CdfP(PC, PARTITION_VERT - 1)) +
      (CdfP(PC, PARTITION_SPLIT) - CdfP(PC, PARTITION_SPLIT - 1)) +
      (CdfP(PC, PARTITION_HORZ_A) - CdfP(PC, PARTITION_HORZ_A - 1)) +
      (CdfP(PC, PARTITION_VERT_A) - CdfP(PC, PARTITION_VERT_A - 1)) +
      (CdfP(PC, PARTITION_VERT_B) - CdfP(PC, PARTITION_VERT_B - 1));
    if BSize <> BLOCK_128X128 then
      PSum := PSum + (CdfP(PC, PARTITION_VERT_4) - CdfP(PC, PARTITION_VERT_4 - 1));
  end
  else
  begin
    PSum := (CdfP(PC, PARTITION_HORZ) - CdfP(PC, PARTITION_HORZ - 1)) +
      (CdfP(PC, PARTITION_SPLIT) - CdfP(PC, PARTITION_SPLIT - 1)) +
      (CdfP(PC, PARTITION_HORZ_A) - CdfP(PC, PARTITION_HORZ_A - 1)) +
      (CdfP(PC, PARTITION_HORZ_B) - CdfP(PC, PARTITION_HORZ_B - 1)) +
      (CdfP(PC, PARTITION_VERT_A) - CdfP(PC, PARTITION_VERT_A - 1));
    if BSize <> BLOCK_128X128 then
      PSum := PSum + (CdfP(PC, PARTITION_HORZ_4) - CdfP(PC, PARTITION_HORZ_4 - 1));
  end;
  Out[0] := (1 shl 15) - PSum;
  Out[1] := 1 shl 15;
  Out[2] := 0;
end;

procedure TAv1Enc.CodePartitionSymbol(R, C, BSize, Partition: Integer);
var
  Bsl, Ctx, N, Half: Integer;
  Above, Left, HasRows, HasCols, AU, AL: Boolean;
  PC: PAv1Cdf;
  Tmp: TAv1Cdf;
begin
  AU := IsInside(R - 1, C);
  AL := IsInside(R, C - 1);
  Half := Num_4x4_Blocks_Wide[BSize] shr 1;
  HasRows := (R + Half) < MiRows;
  HasCols := (C + Half) < MiCols;
  if BSize < BLOCK_8X8 then
    Exit;
  Bsl := Mi_Width_Log2[BSize];
  Above := AU and (Mi_Width_Log2[MiSizes[Idx(R - 1, C)]] < Bsl);
  Left := AL and (Mi_Height_Log2[MiSizes[Idx(R, C - 1)]] < Bsl);
  Ctx := Ord(Left) * 2 + Ord(Above);
  PC := PartitionCdfFor(Cdf, Bsl, Ctx, N);
  if HasRows and HasCols then
    Put(PC, N, Partition)
  else if HasCols then
  begin
    DerivedPartitionCdf(PC^, BSize, True, Tmp);
    Put(@Tmp, 2, Ord(Partition = PARTITION_SPLIT));
  end
  else if HasRows then
  begin
    DerivedPartitionCdf(PC^, BSize, False, Tmp);
    Put(@Tmp, 2, Ord(Partition = PARTITION_SPLIT));
  end;
end;

function TAv1Enc.PartitionCost(R, C, BSize, Partition: Integer): Integer;
var
  SaveEmit: Boolean;
  SaveRate: Int64;
begin
  SaveEmit := Emit;
  SaveRate := Rate;
  Emit := False;
  Rate := 0;
  CodePartitionSymbol(R, C, BSize, Partition);
  Result := Rate;
  Rate := SaveRate;
  Emit := SaveEmit;
end;

{ ---------------------------------------------------------------------- }
{ syntax: mode info }

procedure TAv1Enc.CodeSkip;
var
  Ctx: Integer;
begin
  Ctx := 0;
  if AvailU then Inc(Ctx, Skips[Idx(MiRow - 1, MiCol)]);
  if AvailL then Inc(Ctx, Skips[Idx(MiRow, MiCol - 1)]);
  Put(@Cdf.Skip[Ctx], 2, Ord(Skip));
end;

procedure TAv1Enc.CodeCdef;
var
  R, C, I: Integer;
begin
  if Skip or Lossless or (not EnableCdef) then
    Exit;
  R := MiRow and not 15;
  C := MiCol and not 15;
  I := (R shr 4) * CdefCols + (C shr 4);
  if CdefIdxMap[I] = -1 then
  begin
    CdefIdxMap[I] := CdefChoice[I];
    if CdefBits > 0 then
      PutLiteral(CdefBits, CdefChoice[I]);
  end;
end;

procedure TAv1Enc.CodeModeInfoY;
var
  AboveCtx, LeftCtx: Integer;
begin
  if AvailU then AboveCtx := Intra_Mode_Context[YModes[Idx(MiRow - 1, MiCol)]]
  else AboveCtx := Intra_Mode_Context[DC_PRED];
  if AvailL then LeftCtx := Intra_Mode_Context[YModes[Idx(MiRow, MiCol - 1)]]
  else LeftCtx := Intra_Mode_Context[DC_PRED];
  Put(@Cdf.Intra_Frame_Y_Mode[AboveCtx, LeftCtx], INTRA_MODES, YMode);
  if (MiSize >= BLOCK_8X8) and (YMode >= V_PRED) and (YMode <= D67_PRED) then
    Put(@Cdf.Angle_Delta[YMode - V_PRED], 7, AngleDeltaY + MAX_ANGLE_DELTA);
end;

procedure TAv1Enc.CodeModeInfoUV;
var
  SignU, SignV, Signs: Integer;
begin
  if CflAllowed then
    Put(@Cdf.Uv_Mode_Cfl_Allowed[YMode], UV_INTRA_MODES_CFL_ALLOWED, UVMode)
  else
    Put(@Cdf.Uv_Mode_Cfl_Not_Allowed[YMode], UV_INTRA_MODES_CFL_NOT_ALLOWED, UVMode);
  if UVMode = UV_CFL_PRED then
  begin
    if CflAlphaU = 0 then SignU := CFL_SIGN_ZERO
    else if CflAlphaU < 0 then SignU := CFL_SIGN_NEG
    else SignU := CFL_SIGN_POS;
    if CflAlphaV = 0 then SignV := CFL_SIGN_ZERO
    else if CflAlphaV < 0 then SignV := CFL_SIGN_NEG
    else SignV := CFL_SIGN_POS;
    Signs := SignU * 3 + SignV - 1;
    Put(@Cdf.Cfl_Sign, CFL_JOINT_SIGNS, Signs);
    if SignU <> CFL_SIGN_ZERO then
      Put(@Cdf.Cfl_Alpha[(SignU - 1) * 3 + SignV], CFL_ALPHABET_SIZE, Abs(CflAlphaU) - 1);
    if SignV <> CFL_SIGN_ZERO then
      Put(@Cdf.Cfl_Alpha[(SignV - 1) * 3 + SignU], CFL_ALPHABET_SIZE, Abs(CflAlphaV) - 1);
  end;
  if (MiSize >= BLOCK_8X8) and (UVMode >= V_PRED) and (UVMode <= D67_PRED) then
    Put(@Cdf.Angle_Delta[UVMode - V_PRED], 7, AngleDeltaUV + MAX_ANGLE_DELTA);
end;

(* filter_intra_mode_info + read_block_tx_size (intra) *)
procedure TAv1Enc.CodeTxSize;
begin
  CodeFilterIntra;
  CodeTxDepth;
end;

procedure TAv1Enc.CodeFilterIntra;
begin
  if EnableFilterIntra and (YMode = DC_PRED) and (PaletteSizeY = 0) and
    (Max(Block_Width[MiSize], Block_Height[MiSize]) <= 32) then
  begin
    Put(@Cdf.Filter_Intra[MiSize], 2, Ord(UseFilterIntra));
    if UseFilterIntra then
      Put(@Cdf.Filter_Intra_Mode, 5, FilterIntraMode);
  end;
end;

procedure TAv1Enc.CodeTxDepth;
var
  MaxRect, MaxDepth, Depth, Ctx, AboveW, LeftH, T: Integer;
begin
  if Lossless then
    Exit;
  MaxRect := Max_Tx_Size_Rect[MiSize];
  MaxDepth := Max_Tx_Depth_Table[MiSize];
  if (MiSize > BLOCK_4X4) and (TxMode = TX_MODE_SELECT) then
  begin
    Depth := 0;
    T := MaxRect;
    while T <> TxSize do
    begin
      T := Split_Tx_Size[T];
      Inc(Depth);
      if Depth > 2 then
        raise EImgFormat.Create('AV1 encoder: bad tx depth');
    end;
    if AvailU then AboveW := Tx_Width[TxSizes[Idx(MiRow - 1, MiCol)]] else AboveW := 0;
    if AvailL then LeftH := Tx_Height[TxSizes[Idx(MiRow, MiCol - 1)]] else LeftH := 0;
    Ctx := Ord(AboveW >= Tx_Width[MaxRect]) + Ord(LeftH >= Tx_Height[MaxRect]);
    case MaxDepth of
      4: Put(@Cdf.Tx_64x64[Ctx], 3, Depth);
      3: Put(@Cdf.Tx_32x32[Ctx], 3, Depth);
      2: Put(@Cdf.Tx_16x16[Ctx], 3, Depth);
    else
      Put(@Cdf.Tx_8x8[Ctx], 2, Depth);
    end;
  end;
end;

{ ---------------------------------------------------------------------- }
{ coefficients }

function TAv1Enc.AllZeroCtx(Plane, X4, Y4, W4, H4, TxSz: Integer): Integer;
var
  MaxX4, MaxY4, K, Top, Left, BSz, BW, BH, Above, Lft: Integer;
begin
  MaxX4 := MiCols;
  MaxY4 := MiRows;
  if Plane > 0 then
  begin
    MaxX4 := MaxX4 shr SubX;
    MaxY4 := MaxY4 shr SubY;
  end;
  BSz := PlaneResidualSize(Plane);
  BW := Block_Width[BSz];
  BH := Block_Height[BSz];
  if Plane = 0 then
  begin
    Top := 0;
    Left := 0;
    for K := 0 to W4 - 1 do
      if X4 + K < MaxX4 then
        Top := Max(Top, AboveLevel[0][X4 + K]);
    for K := 0 to H4 - 1 do
      if Y4 + K < MaxY4 then
        Left := Max(Left, LeftLevel[0][Y4 + K]);
    if (BW = Tx_Width[TxSz]) and (BH = Tx_Height[TxSz]) then
      Result := 0
    else if (Top = 0) and (Left = 0) then
      Result := 1
    else if (Top = 0) or (Left = 0) then
      Result := 2 + Ord(Max(Top, Left) > 3)
    else if Max(Top, Left) <= 3 then
      Result := 4
    else if Min(Top, Left) <= 3 then
      Result := 5
    else
      Result := 6;
  end
  else
  begin
    Above := 0;
    Lft := 0;
    for K := 0 to W4 - 1 do
      if X4 + K < MaxX4 then
        Above := Above or AboveLevel[Plane][X4 + K] or AboveDc[Plane][X4 + K];
    for K := 0 to H4 - 1 do
      if Y4 + K < MaxY4 then
        Lft := Lft or LeftLevel[Plane][Y4 + K] or LeftDc[Plane][Y4 + K];
    Result := Ord(Above <> 0) + Ord(Lft <> 0) + 7;
    if BW * BH > Tx_Width[TxSz] * Tx_Height[TxSz] then
      Inc(Result, 3);
  end;
end;

function TAv1Enc.DcSignCtx(Plane, X4, Y4, W4, H4: Integer): Integer;
var
  MaxX4, MaxY4, K, S, DcSign: Integer;
begin
  MaxX4 := MiCols;
  MaxY4 := MiRows;
  if Plane > 0 then
  begin
    MaxX4 := MaxX4 shr SubX;
    MaxY4 := MaxY4 shr SubY;
  end;
  DcSign := 0;
  for K := 0 to W4 - 1 do
    if X4 + K < MaxX4 then
    begin
      S := AboveDc[Plane][X4 + K];
      if S = 1 then Dec(DcSign) else if S = 2 then Inc(DcSign);
    end;
  for K := 0 to H4 - 1 do
    if Y4 + K < MaxY4 then
    begin
      S := LeftDc[Plane][Y4 + K];
      if S = 1 then Dec(DcSign) else if S = 2 then Inc(DcSign);
    end;
  if DcSign < 0 then Result := 1
  else if DcSign > 0 then Result := 2
  else Result := 0;
end;

procedure TAv1Enc.SetCoeffContexts(Plane, X4, Y4, W4, H4, CulLevel, DcCat: Integer);
var
  I: Integer;
begin
  for I := 0 to W4 - 1 do
  begin
    AboveLevel[Plane][X4 + I] := CulLevel;
    AboveDc[Plane][X4 + I] := DcCat;
  end;
  for I := 0 to H4 - 1 do
  begin
    LeftLevel[Plane][Y4 + I] := CulLevel;
    LeftDc[Plane][Y4 + I] := DcCat;
  end;
end;

function TxClassOf(TxType: Integer): Integer;
begin
  case TxType of
    V_DCT, V_ADST, V_FLIPADST: Result := TX_CLASS_VERT;
    H_DCT, H_ADST, H_FLIPADST: Result := TX_CLASS_HORIZ;
  else
    Result := TX_CLASS_2D;
  end;
end;

function ScanClass(TxSz, TxType: Integer): Integer;
begin
  Result := 0;
  if (TxSz = TX_16X64) or (TxSz = TX_64X16) or (Tx_Size_Sqr_Up[TxSz] = TX_64X64) then
    Exit;
  case TxType of
    V_DCT, V_ADST, V_FLIPADST: Result := 1;  (* mrow *)
    H_DCT, H_ADST, H_FLIPADST: Result := 2;  (* mcol *)
  end;
end;

(* coeffs( ): writes (or costs) the coefficients Q (spec Quant layout, signed
   values) of one transform block with end of block Eob, and updates the
   above/left level and dc contexts exactly as the decoder does. *)
procedure TAv1Enc.CodeCoeffs(Plane, X4, Y4, TxSz, TxType: Integer; const Q: TAv1IntArray; Eob: Integer);
var
  W4, H4, TxSzCtx, PType, Ctx, TxSet, Sym, EobMultisize, EobPt, EobShift, EobBase: Integer;
  Scan: TScanArr;
  AdjTxSz, Bwl, Width, Height, TxClass, C, Pos, Level, Row, Col, Mag, I, K, RefRow, RefCol: Integer;
  Br, Rem, CulLevel, DcCat, X, Length_, IntraDir, Txw, Txh, V, N: Integer;
  PC: PAv1Cdf;
begin
  W4 := Tx_Width[TxSz] shr 2;
  H4 := Tx_Height[TxSz] shr 2;
  TxSzCtx := (Tx_Size_Sqr[TxSz] + Tx_Size_Sqr_Up[TxSz] + 1) shr 1;
  PType := Ord(Plane > 0);
  Ctx := AllZeroCtx(Plane, X4, Y4, W4, H4, TxSz);
  Put(@Cdf.Txb_Skip[TxSzCtx, Ctx], 2, Ord(Eob = 0));
  if Eob = 0 then
  begin
    SetCoeffContexts(Plane, X4, Y4, W4, H4, 0, 0);
    Exit;
  end;
  (* transform_type (luma only) *)
  if Plane = 0 then
  begin
    TxSet := GetTxSet(TxSz);
    if (TxSet > 0) and (BaseQ > 0) then
    begin
      if UseFilterIntra then
        IntraDir := Filter_Intra_Mode_To_Intra_Dir[FilterIntraMode]
      else
        IntraDir := YMode;
      if TxSet = TX_SET_INTRA_1 then
      begin
        Sym := TxTypeToSym1[TxType];
        Put(@Cdf.Intra_Tx_Type_Set1[Tx_Size_Sqr[TxSz], IntraDir], 7, Sym);
      end
      else
      begin
        Sym := TxTypeToSym2[TxType];
        Put(@Cdf.Intra_Tx_Type_Set2[Tx_Size_Sqr[TxSz], IntraDir], 5, Sym);
      end;
    end;
  end;
  Scan := Scans[TxSz, ScanClass(TxSz, TxType)];
  TxClass := TxClassOf(TxType);

  (* end of block *)
  if Eob < 2 then
    EobPt := Eob
  else
    EobPt := EncFloorLog2(Eob - 1) + 2;
  EobMultisize := Min(Tx_Width_Log2[TxSz], 5) + Min(Tx_Height_Log2[TxSz], 5) - 4;
  Ctx := Ord(TxClass <> TX_CLASS_2D);
  case EobMultisize of
    0: Put(@Cdf.Eob_Pt_16[PType, Ctx], 5, EobPt - 1);
    1: Put(@Cdf.Eob_Pt_32[PType, Ctx], 6, EobPt - 1);
    2: Put(@Cdf.Eob_Pt_64[PType, Ctx], 7, EobPt - 1);
    3: Put(@Cdf.Eob_Pt_128[PType, Ctx], 8, EobPt - 1);
    4: Put(@Cdf.Eob_Pt_256[PType, Ctx], 9, EobPt - 1);
    5: Put(@Cdf.Eob_Pt_512[PType], 10, EobPt - 1);
  else
    Put(@Cdf.Eob_Pt_1024[PType], 11, EobPt - 1);
  end;
  EobShift := EobPt - 3;
  if EobShift >= 0 then
  begin
    EobBase := (1 shl (EobPt - 2)) + 1;
    Rem := Eob - EobBase;
    Put(@Cdf.Eob_Extra[TxSzCtx, PType, EobPt - 3], 2, (Rem shr EobShift) and 1);
    for I := 1 to Max(0, EobPt - 2) - 1 do
    begin
      EobShift := Max(0, EobPt - 2) - 1 - I;
      PutBool((Rem shr EobShift) and 1);
    end;
  end;

  (* levels, reverse scan order *)
  AdjTxSz := Adjusted_Tx_Size[TxSz];
  Bwl := Tx_Width_Log2[AdjTxSz];
  Width := 1 shl Bwl;
  Height := Tx_Height[AdjTxSz];
  Txw := Tx_Width[AdjTxSz];
  Txh := Height;
  N := Width * Height;
  for I := 0 to N - 1 do
    LevelBuf[I] := 0;
  for C := Eob - 1 downto 0 do
  begin
    Pos := Scan[C];
    Level := Abs(Q[Pos]);
    if Level > NUM_BASE_LEVELS + COEFF_BASE_RANGE + 1 then
      V := NUM_BASE_LEVELS + COEFF_BASE_RANGE + 1
    else
      V := Level;
    Row := Pos shr Bwl;
    Col := Pos - (Row shl Bwl);
    if C = Eob - 1 then
    begin
      (* get_coeff_base_ctx with isEob = 1 *)
      if C = 0 then Ctx := 0
      else if C <= (Height shl Bwl) div 8 then Ctx := 1
      else if C <= (Height shl Bwl) div 4 then Ctx := 2
      else Ctx := 3;
      Put(@Cdf.Coeff_Base_Eob[TxSzCtx, PType, Ctx], 3, Min(V, 3) - 1);
    end
    else
    begin
      Mag := 0;
      for K := 0 to SIG_REF_DIFF_OFFSET_NUM - 1 do
      begin
        RefRow := Row + Sig_Ref_Diff_Offset[TxClass, K, 0];
        RefCol := Col + Sig_Ref_Diff_Offset[TxClass, K, 1];
        if (RefRow < Height) and (RefCol < Width) then
          Mag := Mag + Min(LevelBuf[(RefRow shl Bwl) + RefCol], 3);
      end;
      Ctx := Min((Mag + 1) shr 1, 4);
      if TxClass = TX_CLASS_2D then
      begin
        if (Row = 0) and (Col = 0) then
          Ctx := 0
        else
          Ctx := Ctx + Coeff_Base_Ctx_Offset[TxSz, Min(Row, 4), Min(Col, 4)];
      end
      else
      begin
        if TxClass = TX_CLASS_VERT then K := Row else K := Col;
        Ctx := Ctx + Coeff_Base_Pos_Ctx_Offset[Min(K, 2)];
      end;
      Put(@Cdf.Coeff_Base[TxSzCtx, PType, Ctx], 4, Min(V, 3));
    end;
    if V > NUM_BASE_LEVELS then
    begin
      (* coeff_br context *)
      Mag := 0;
      for K := 0 to 2 do
      begin
        RefRow := Row + Mag_Ref_Offset_With_Tx_Class[TxClass, K, 0];
        RefCol := Col + Mag_Ref_Offset_With_Tx_Class[TxClass, K, 1];
        if (RefRow < Txh) and (RefCol < Width) then
          Mag := Mag + Min(LevelBuf[RefRow * Txw + RefCol], COEFF_BASE_RANGE + NUM_BASE_LEVELS + 1);
      end;
      Mag := Min((Mag + 1) shr 1, 6);
      if Pos = 0 then
        Ctx := Mag
      else if TxClass = 0 then
      begin
        if (Row < 2) and (Col < 2) then Ctx := Mag + 7 else Ctx := Mag + 14;
      end
      else if TxClass = 1 then
      begin
        if Col = 0 then Ctx := Mag + 7 else Ctx := Mag + 14;
      end
      else
      begin
        if Row = 0 then Ctx := Mag + 7 else Ctx := Mag + 14;
      end;
      PC := @Cdf.Coeff_Br[Min(TxSzCtx, TX_32X32), PType, Ctx];
      Rem := V - (NUM_BASE_LEVELS + 1);
      for I := 0 to (COEFF_BASE_RANGE div (BR_CDF_SIZE - 1)) - 1 do
      begin
        Br := Min(Rem, BR_CDF_SIZE - 1);
        Put(PC, BR_CDF_SIZE, Br);
        Rem := Rem - Br;
        if Br < BR_CDF_SIZE - 1 then
          Break;
      end;
    end;
    LevelBuf[Pos] := V;
  end;

  (* signs and Golomb remainders, forward scan order *)
  CulLevel := 0;
  DcCat := 0;
  for C := 0 to Eob - 1 do
  begin
    Pos := Scan[C];
    V := Q[Pos];
    if V <> 0 then
    begin
      if C = 0 then
        Put(@Cdf.Dc_Sign[PType, DcSignCtx(Plane, X4, Y4, W4, H4)], 2, Ord(V < 0))
      else
        PutBool(Ord(V < 0));
    end;
    Level := Abs(V);
    if Level > NUM_BASE_LEVELS + COEFF_BASE_RANGE then
    begin
      X := Level - (NUM_BASE_LEVELS + COEFF_BASE_RANGE);
      Length_ := EncFloorLog2(X) + 1;
      for I := 1 to Length_ - 1 do
        PutBool(0);
      PutBool(1);
      for I := Length_ - 2 downto 0 do
        PutBool((X shr I) and 1);
    end;
    if (Pos = 0) and (V <> 0) then
    begin
      if V < 0 then DcCat := 1 else DcCat := 2;
    end;
    CulLevel := CulLevel + Level;
  end;
  CulLevel := Min(63, CulLevel);
  SetCoeffContexts(Plane, X4, Y4, W4, H4, CulLevel, DcCat);
end;

function TAv1Enc.CoeffRate(Plane, X4, Y4, TxSz, TxType: Integer; const Q: TAv1IntArray; Eob: Integer): Integer;
var
  SaveEmit: Boolean;
  SaveRate: Int64;
  W4, H4, I: Integer;
  SAL, SAD, SLL, SLD: array[0..15] of Byte;
begin
  (* cost without changing the contexts *)
  W4 := Tx_Width[TxSz] shr 2;
  H4 := Tx_Height[TxSz] shr 2;
  for I := 0 to W4 - 1 do
  begin
    SAL[I] := AboveLevel[Plane][X4 + I];
    SAD[I] := AboveDc[Plane][X4 + I];
  end;
  for I := 0 to H4 - 1 do
  begin
    SLL[I] := LeftLevel[Plane][Y4 + I];
    SLD[I] := LeftDc[Plane][Y4 + I];
  end;
  SaveEmit := Emit;
  SaveRate := Rate;
  Emit := False;
  Rate := 0;
  CodeCoeffs(Plane, X4, Y4, TxSz, TxType, Q, Eob);
  Result := Rate;
  Rate := SaveRate;
  Emit := SaveEmit;
  for I := 0 to W4 - 1 do
  begin
    AboveLevel[Plane][X4 + I] := SAL[I];
    AboveDc[Plane][X4 + I] := SAD[I];
  end;
  for I := 0 to H4 - 1 do
  begin
    LeftLevel[Plane][Y4 + I] := SLL[I];
    LeftDc[Plane][Y4 + I] := SLD[I];
  end;
end;

{ ---------------------------------------------------------------------- }
{ transform blocks }

function TAv1Enc.BlockSse(Plane, X, Y, BW, BH: Integer): Int64;
var
  I, J, D, Stride, O: Integer;
  S: Int64;
begin
  Stride := Src[Plane].Stride;
  S := 0;
  for I := 0 to BH - 1 do
  begin
    O := (Y + I) * Stride + X;
    for J := 0 to BW - 1 do
    begin
      D := Integer(Src[Plane].Data[O + J]) - Integer(Rec[Plane].Data[O + J]);
      S := S + D * D;
    end;
  end;
  Result := S;
end;

function DqDenom(TxSz: Integer): Integer;
begin
  case TxSz of
    TX_32X32, TX_16X32, TX_32X16, TX_16X64, TX_64X16: Result := 2;
    TX_64X64, TX_32X64, TX_64X32: Result := 4;
  else
    Result := 1;
  end;
end;

(* Quantises CoefBuf (Dequant domain, spec layout) into Q; returns eob in the
   scan order of TxType; QDist = coefficient-domain squared error / 64
   (~ sample domain SSE). *)
function TAv1Enc.QuantizeBlock(Plane, TxSz, TxType: Integer; var Q: TAv1IntArray;
  out QDist: Double): Integer;
var
  TW, TH, N, I, Lvl, Den, QStep, Rq, C: Integer;
  V, A, Inv, Rnd, Err, E0: Double;
  Scan: TScanArr;
begin
  TW := Min(32, Tx_Width[TxSz]);
  TH := Min(32, Tx_Height[TxSz]);
  N := TW * TH;
  Den := DqDenom(TxSz);
  Err := 0;
  for I := 0 to N - 1 do
  begin
    if I = 0 then QStep := DcQ[Plane] else QStep := AcQ[Plane];
    V := CoefBuf[I];
    A := Abs(V);
    Inv := Den / QStep;
    if I = 0 then Rnd := 0.45 else Rnd := 0.36;
    Lvl := Trunc(A * Inv + Rnd);
    if Lvl > 0 then
    begin
      Rq := (Lvl * QStep) div Den;
      E0 := A - Rq;
      Err := Err + E0 * E0;
      if V < 0 then Lvl := -Lvl;
    end
    else
      Err := Err + A * A;
    Q[I] := Lvl;
  end;
  QDist := Err / 64.0;
  Scan := Scans[TxSz, ScanClass(TxSz, TxType)];
  Result := 0;
  for C := N - 1 downto 0 do
    if Q[Scan[C]] <> 0 then
    begin
      Result := C + 1;
      Break;
    end;
end;

(* transform_block( ): prediction, then (unless skip) forward transform,
   quantisation, coefficient coding and reconstruction. *)
procedure TAv1Enc.TransformBlock(Plane, BaseX, BaseY, TxSz, X, Y: Integer);
var
  StartX, StartY, SX, SY, Row, Col, SbR, SbC, StepX, StepY, MaxX, MaxY: Integer;
  IsCfl: Boolean;
  P: TAv1IntraParams;
  CP: TAv1CflParams;
  RP: TAv1ReconParams;
  TW, TH, I, J, Stride, O, TxType, Eob, Best, BestEob, T, TxSet, Cnt, X4, Y4, Rt: Integer;
  QD, J0, BestJ: Double;
  Cands: array[0..15] of Integer;
  Have: Boolean;
begin
  Have := False;
  BestEob := 0;
  StartX := BaseX + 4 * X;
  StartY := BaseY + 4 * Y;
  if Plane > 0 then begin SX := SubX; SY := SubY; end else begin SX := 0; SY := 0; end;
  Row := (StartY shl SY) shr 2;
  Col := (StartX shl SX) shr 2;
  SbR := Row and (SB4 - 1);
  SbC := Col and (SB4 - 1);
  StepX := Tx_Width[TxSz] shr 2;
  StepY := Tx_Height[TxSz] shr 2;
  MaxX := (MiCols * 4) shr SX;
  MaxY := (MiRows * 4) shr SY;
  if (StartX >= MaxX) or (StartY >= MaxY) then
    Exit;
  IsCfl := (Plane > 0) and (UVMode = UV_CFL_PRED);
  P.Plane := Plane;
  P.X := StartX;
  P.Y := StartY;
  if Plane = 0 then
  begin
    P.HaveLeft := AvailL or (X > 0);
    P.HaveAbove := AvailU or (Y > 0);
    P.Mode := YMode;
    P.AngleDelta := AngleDeltaY;
  end
  else
  begin
    P.HaveLeft := AvailLChroma or (X > 0);
    P.HaveAbove := AvailUChroma or (Y > 0);
    if IsCfl then P.Mode := DC_PRED else P.Mode := UVMode;
    P.AngleDelta := AngleDeltaUV;
  end;
  P.HaveAboveRight := BD(Plane, (SbR shr SY) - 1, (SbC shr SX) + StepX);
  P.HaveBelowLeft := BD(Plane, (SbR shr SY) + StepY, (SbC shr SX) - 1);
  P.Log2W := Tx_Width_Log2[TxSz];
  P.Log2H := Tx_Height_Log2[TxSz];
  P.UseFilterIntra := UseFilterIntra and (Plane = 0);
  P.FilterIntraMode := FilterIntraMode;
  P.EnableIntraEdgeFilter := EnableEdgeFilter;
  P.FilterType := FilterType(Plane);
  P.MaxX := MaxX - 1;
  P.MaxY := MaxY - 1;
  P.BitDepth := BitDepth;
  if (Plane = 0) and (PaletteSizeY > 0) then
    Av1PredictPalette(Rec[0], StartX, StartY, TxSz, PalY, ColorMapY, (Y * 4) * PAL_STRIDE + X * 4, PAL_STRIDE)
  else if (Plane = 1) and (PaletteSizeUV > 0) then
    Av1PredictPalette(Rec[1], StartX, StartY, TxSz, PalU, ColorMapUV, (Y * 4) * PAL_STRIDE + X * 4, PAL_STRIDE)
  else if (Plane = 2) and (PaletteSizeUV > 0) then
    Av1PredictPalette(Rec[2], StartX, StartY, TxSz, PalV, ColorMapUV, (Y * 4) * PAL_STRIDE + X * 4, PAL_STRIDE)
  else
    Av1PredictIntra(Rec[Plane], P);
  if IsCfl and (PaletteSizeUV = 0) then
  begin
    CP.StartX := StartX;
    CP.StartY := StartY;
    CP.TxSz := TxSz;
    CP.SubX := SubX;
    CP.SubY := SubY;
    CP.MaxLumaW := MaxLumaW;
    CP.MaxLumaH := MaxLumaH;
    if Plane = 1 then CP.Alpha := CflAlphaU else CP.Alpha := CflAlphaV;
    CP.BitDepth := BitDepth;
    Av1PredictChromaFromLuma(Rec[Plane], Rec[0], CP);
  end;
  if Plane = 0 then
  begin
    MaxLumaW := StartX + StepX * 4;
    MaxLumaH := StartY + StepY * 4;
  end;
  TW := Tx_Width[TxSz];
  TH := Tx_Height[TxSz];
  X4 := StartX shr 2;
  Y4 := StartY shr 2;
  if not Skip then
  begin
    (* residual *)
    Stride := Src[Plane].Stride;
    for I := 0 to TH - 1 do
    begin
      O := (StartY + I) * Stride + StartX;
      for J := 0 to TW - 1 do
        ResBuf[I * TW + J] := Integer(Src[Plane].Data[O + J]) - Integer(Rec[Plane].Data[O + J]);
    end;
    if Lossless then
    begin
      TxType := DCT_DCT;
      FwdWht4x4(ResBuf, 0, 4, QuantBuf);
      Eob := 0;
      for I := 15 downto 0 do
        if QuantBuf[Scans[TX_4X4, 0][I]] <> 0 then
        begin
          Eob := I + 1;
          Break;
        end;
    end
    else
    begin
      if Plane = 0 then
      begin
        TxSet := GetTxSet(TxSz);
        if TxTypeSearch then
        begin
          (* candidate tx types *)
          Cnt := 0;
          Cands[Cnt] := DCT_DCT;
          Inc(Cnt);
          if TxSet <> TX_SET_DCTONLY then
          begin
            if TxTypeLevel >= 1 then
            begin
              T := Mode_To_Txfm[YMode];
              if UseFilterIntra then T := Mode_To_Txfm[Filter_Intra_Mode_To_Intra_Dir[FilterIntraMode]];
              if (T <> DCT_DCT) and (Tx_Type_In_Set_Intra[TxSet, T] <> 0) then
              begin
                Cands[Cnt] := T;
                Inc(Cnt);
              end;
            end;
            if TxTypeLevel >= 2 then
              for T := 1 to 15 do
                if (Tx_Type_In_Set_Intra[TxSet, T] <> 0) and (T <> Mode_To_Txfm[YMode]) then
                begin
                  Cands[Cnt] := T;
                  Inc(Cnt);
                end;
          end;
          if Cnt = 1 then
            Best := DCT_DCT
          else
          begin
            Best := DCT_DCT;
            BestJ := 1E300;
            for I := 0 to Cnt - 1 do
            begin
              T := Cands[I];
              FwdTransform2D(TxSz, T, ResBuf, 0, TW, CoefBuf, TmpBuf);
              TxTypeMap[Idx(Row, Col)] := T;
              Eob := QuantizeBlock(Plane, TxSz, T, QuantBuf, QD);
              Rt := CoeffRate(Plane, X4, Y4, TxSz, T, QuantBuf, Eob);
              J0 := QD + Lambda * Rt / COST_ONE_BIT;
              if J0 < BestJ then
              begin
                BestJ := J0;
                Best := T;
                BestEob := Eob;
                Move(QuantBuf[0], BestQuant[0], Min(32, TW) * Min(32, TH) * SizeOf(Integer));
                Have := True;
              end;
            end;
          end;
          for I := 0 to StepY - 1 do
            for J := 0 to StepX - 1 do
              TxTypeMap[Idx(Row + I, Col + J)] := Best;
        end;
        if TxSet = TX_SET_DCTONLY then
          TxType := DCT_DCT
        else
          TxType := TxTypeMap[Idx(Row, Col)];
      end
      else
        TxType := ComputeTxType(Plane, TxSz, X4, Y4);
      if Have then
      begin
        Move(BestQuant[0], QuantBuf[0], Min(32, TW) * Min(32, TH) * SizeOf(Integer));
        Eob := BestEob;
      end
      else
      begin
        FwdTransform2D(TxSz, TxType, ResBuf, 0, TW, CoefBuf, TmpBuf);
        Eob := QuantizeBlock(Plane, TxSz, TxType, QuantBuf, QD);
      end;
    end;
    if Eob > 0 then
      NonZero := True;
    CodeCoeffs(Plane, X4, Y4, TxSz, TxType, QuantBuf, Eob);
    if Eob > 0 then
    begin
      RP.TxSz := TxSz;
      RP.TxType := TxType;
      RP.Lossless := Lossless;
      RP.BitDepth := BitDepth;
      RP.DcQuant := DcQ[Plane];
      RP.AcQuant := AcQ[Plane];
      RP.QmLevel := 15;
      RP.IsChroma := Plane > 0;
      Av1Reconstruct(RCtx, Rec[Plane], StartX, StartY, QuantBuf, RP);
    end;
  end;
  Dist := Dist + BlockSse(Plane, StartX, StartY, Min(TW, MaxX - StartX), Min(TH, MaxY - StartY));
  for I := 0 to StepY - 1 do
    for J := 0 to StepX - 1 do
    begin
      LfTxSizes[Plane][((Row shr SY) + I) * MiStride + (Col shr SX) + J] := TxSz;
      SetBD(Plane, (SbR shr SY) + I, (SbC shr SX) + J, True);
    end;
end;

(* residual( ) for one plane (blocks are at most 64x64 here). *)
procedure TAv1Enc.ResidualPlane(Plane: Integer);
var
  TxSz, StepX, StepY, PlaneSz, Num4x4W, Num4x4H, SX, SY, BaseX, BaseY, X, Y: Integer;
begin
  if Lossless then
    TxSz := TX_4X4
  else
    TxSz := GetTxSize(Plane, TxSize);
  StepX := Tx_Width[TxSz] shr 2;
  StepY := Tx_Height[TxSz] shr 2;
  PlaneSz := PlaneResidualSize(Plane);
  Num4x4W := Num_4x4_Blocks_Wide[PlaneSz];
  Num4x4H := Num_4x4_Blocks_High[PlaneSz];
  if Plane > 0 then begin SX := SubX; SY := SubY; end else begin SX := 0; SY := 0; end;
  BaseX := (MiCol shr SX) * MI_SIZE;
  BaseY := (MiRow shr SY) * MI_SIZE;
  Y := 0;
  while Y < Num4x4H do
  begin
    X := 0;
    while X < Num4x4W do
    begin
      TransformBlock(Plane, BaseX, BaseY, TxSz, X, Y);
      Inc(X, StepX);
    end;
    Inc(Y, StepY);
  end;
end;

{ ---------------------------------------------------------------------- }
{ block level }

procedure TAv1Enc.StoreBlockInfo;
var
  BW4, BH4, X, Y, I, K: Integer;
begin
  BW4 := Num_4x4_Blocks_Wide[MiSize];
  BH4 := Num_4x4_Blocks_High[MiSize];
  for Y := 0 to BH4 - 1 do
    for X := 0 to BW4 - 1 do
    begin
      I := Idx(MiRow + Y, MiCol + X);
      YModes[I] := YMode;
      if HasChroma then
        UVModes[I] := UVMode;
      MiSizes[I] := MiSize;
      Skips[I] := Ord(Skip);
      TxSizes[I] := TxSize;
      if AllowSct then
      begin
        PalSizes[0][I] := PaletteSizeY;
        PalSizes[1][I] := PaletteSizeUV;
        for K := 0 to PaletteSizeY - 1 do
          PalColors[0][I * 8 + K] := PalY[K];
        for K := 0 to PaletteSizeUV - 1 do
          PalColors[1][I * 8 + K] := PalU[K];
      end;
    end;
end;

procedure DecToState(const D: TBlkDec; E: TAv1Enc);
begin
  E.YMode := D.YMode;
  E.UVMode := D.UVMode;
  E.AngleDeltaY := D.AngleY;
  E.AngleDeltaUV := D.AngleUV;
  E.CflAlphaU := D.CflU;
  E.CflAlphaV := D.CflV;
  E.UseFilterIntra := D.UseFilterIntra;
  E.FilterIntraMode := D.FilterIntraMode;
  E.Skip := D.Skip;
  E.PaletteSizeY := D.PalSizeY;
  E.PaletteSizeUV := D.PalSizeUV;
end;

procedure LoadPal(E: TAv1Enc; Slot: Integer);
var
  K: Integer;
begin
  for K := 0 to 7 do
  begin
    E.PalY[K] := E.SbPal[Slot].Y[K];
    E.PalU[K] := E.SbPal[Slot].U[K];
    E.PalV[K] := E.SbPal[Slot].V[K];
  end;
end;

function TxSizeForDepth(BSize, Depth: Integer): Integer;
var
  I: Integer;
begin
  Result := Max_Tx_Size_Rect[BSize];
  for I := 1 to Depth do
    Result := Split_Tx_Size[Result];
end;

(* phase 2: decode_block( ) mirror with the stored decision *)
procedure TAv1Enc.WriteBlock(R, C, BSize: Integer);
var
  D: TBlkDec;
  Plane: Integer;
begin
  SetupBlock(R, C, BSize);
  D := Decs[(R and (SB4 - 1)) * SB4 + (C and (SB4 - 1))];
  DecToState(D, Self);
  if Lossless then
    TxSize := TX_4X4
  else
    TxSize := TxSizeForDepth(BSize, D.TxDepth);
  if (PaletteSizeY > 0) or (PaletteSizeUV > 0) then
  begin
    LoadPal(Self, (R and (SB4 - 1)) * SB4 + (C and (SB4 - 1)));
    if PaletteSizeY > 0 then BuildColorMap(0);
    if PaletteSizeUV > 0 then BuildColorMap(1);
  end;
  CodeSkip;
  CodeCdef;
  CodeModeInfoY;
  if HasChroma then
    CodeModeInfoUV;
  CodePaletteModeInfoY;
  CodePaletteModeInfoUV;
  CodeFilterIntra;
  CodePaletteTokensY;
  CodePaletteTokensUV;
  CodeTxDepth;
  if Skip then
    ResetBlockContext(Num_4x4_Blocks_Wide[BSize], Num_4x4_Blocks_High[BSize]);
  StoreBlockInfo;
  TxTypeSearch := False;
  for Plane := 0 to Ord(HasChroma) * 2 do
    ResidualPlane(Plane);
end;

procedure TAv1Enc.WritePartition(R, C, BSize, Depth: Integer);
var
  Partition, Half, Quarter, SubSize: Integer;
  HasRows, HasCols: Boolean;
begin
  if (R >= MiRows) or (C >= MiCols) then
    Exit;
  Half := Num_4x4_Blocks_Wide[BSize] shr 1;
  Quarter := Half shr 1;
  HasRows := (R + Half) < MiRows;
  HasCols := (C + Half) < MiCols;
  if BSize < BLOCK_8X8 then
    Partition := PARTITION_NONE
  else
    Partition := PartDec[Depth, R and (SB4 - 1), C and (SB4 - 1)];
  CodePartitionSymbol(R, C, BSize, Partition);
  SubSize := Partition_Subsize[Partition, BSize];
  case Partition of
    PARTITION_NONE:
      WriteBlock(R, C, SubSize);
    PARTITION_HORZ:
      begin
        WriteBlock(R, C, SubSize);
        if HasRows then
          WriteBlock(R + Half, C, SubSize);
      end;
    PARTITION_VERT:
      begin
        WriteBlock(R, C, SubSize);
        if HasCols then
          WriteBlock(R, C + Half, SubSize);
      end;
    PARTITION_SPLIT:
      begin
        WritePartition(R, C, SubSize, Depth + 1);
        WritePartition(R, C + Half, SubSize, Depth + 1);
        WritePartition(R + Half, C, SubSize, Depth + 1);
        WritePartition(R + Half, C + Half, SubSize, Depth + 1);
      end;
  else
    raise EImgFormat.Create('AV1 encoder: unsupported partition');
  end;
  if Quarter < 0 then ;
end;

{ ---------------------------------------------------------------------- }
{ phase 1: search }

procedure TAv1Enc.SaveNode(S: PNodeState; R, C, BSize: Integer);
var
  P, SX, SY, X0, Y0, BW, BH, Y, I, J, BW4, BH4, X4, Y4: Integer;
begin
  BW4 := Num_4x4_Blocks_Wide[BSize];
  BH4 := Num_4x4_Blocks_High[BSize];
  for P := 0 to NumPlanes - 1 do
  begin
    if P > 0 then begin SX := SubX; SY := SubY; end else begin SX := 0; SY := 0; end;
    X0 := (C * 4) shr SX;
    Y0 := (R * 4) shr SY;
    BW := (BW4 * 4) shr SX;
    BH := (BH4 * 4) shr SY;
    for Y := 0 to BH - 1 do
      Move(Rec[P].Data[(Y0 + Y) * Rec[P].Stride + X0], S^.Pix[P][Y * 64], BW * 2);
    X4 := C shr SX;
    Y4 := R shr SY;
    for I := 0 to Max(1, BW4 shr SX) - 1 do
    begin
      S^.AL[P][I] := AboveLevel[P][X4 + I];
      S^.AD[P][I] := AboveDc[P][X4 + I];
    end;
    for I := 0 to Max(1, BH4 shr SY) - 1 do
    begin
      S^.LL[P][I] := LeftLevel[P][Y4 + I];
      S^.LD[P][I] := LeftDc[P][Y4 + I];
    end;
  end;
  for I := 0 to BH4 - 1 do
    for J := 0 to BW4 - 1 do
    begin
      Y := Idx(R + I, C + J);
      S^.MiS[I * SB4 + J] := MiSizes[Y];
      S^.YM[I * SB4 + J] := YModes[Y];
      S^.UVM[I * SB4 + J] := UVModes[Y];
      S^.SK[I * SB4 + J] := Skips[Y];
      S^.TXS[I * SB4 + J] := TxSizes[Y];
      S^.TXT[I * SB4 + J] := TxTypeMap[Y];
      S^.Dec[I * SB4 + J] := Decs[((R + I) and (SB4 - 1)) * SB4 + ((C + J) and (SB4 - 1))];
      if AllowSct then
      begin
        S^.Pal[I * SB4 + J] := SbPal[((R + I) and (SB4 - 1)) * SB4 + ((C + J) and (SB4 - 1))];
        S^.PalSz[0, I * SB4 + J] := PalSizes[0][Y];
        S^.PalSz[1, I * SB4 + J] := PalSizes[1][Y];
        Move(PalColors[0][Y * 8], S^.PalCol[0, (I * SB4 + J) * 8], 16);
        Move(PalColors[1][Y * 8], S^.PalCol[1, (I * SB4 + J) * 8], 16);
      end;
    end;
  S^.BD := BlockDecoded;
end;

procedure TAv1Enc.RestoreNode(S: PNodeState; R, C, BSize: Integer);
var
  P, SX, SY, X0, Y0, BW, BH, Y, I, J, BW4, BH4, X4, Y4: Integer;
begin
  BW4 := Num_4x4_Blocks_Wide[BSize];
  BH4 := Num_4x4_Blocks_High[BSize];
  for P := 0 to NumPlanes - 1 do
  begin
    if P > 0 then begin SX := SubX; SY := SubY; end else begin SX := 0; SY := 0; end;
    X0 := (C * 4) shr SX;
    Y0 := (R * 4) shr SY;
    BW := (BW4 * 4) shr SX;
    BH := (BH4 * 4) shr SY;
    for Y := 0 to BH - 1 do
      Move(S^.Pix[P][Y * 64], Rec[P].Data[(Y0 + Y) * Rec[P].Stride + X0], BW * 2);
    X4 := C shr SX;
    Y4 := R shr SY;
    for I := 0 to Max(1, BW4 shr SX) - 1 do
    begin
      AboveLevel[P][X4 + I] := S^.AL[P][I];
      AboveDc[P][X4 + I] := S^.AD[P][I];
    end;
    for I := 0 to Max(1, BH4 shr SY) - 1 do
    begin
      LeftLevel[P][Y4 + I] := S^.LL[P][I];
      LeftDc[P][Y4 + I] := S^.LD[P][I];
    end;
  end;
  for I := 0 to BH4 - 1 do
    for J := 0 to BW4 - 1 do
    begin
      Y := Idx(R + I, C + J);
      MiSizes[Y] := S^.MiS[I * SB4 + J];
      YModes[Y] := S^.YM[I * SB4 + J];
      UVModes[Y] := S^.UVM[I * SB4 + J];
      Skips[Y] := S^.SK[I * SB4 + J];
      TxSizes[Y] := S^.TXS[I * SB4 + J];
      TxTypeMap[Y] := S^.TXT[I * SB4 + J];
      Decs[((R + I) and (SB4 - 1)) * SB4 + ((C + J) and (SB4 - 1))] := S^.Dec[I * SB4 + J];
      if AllowSct then
      begin
        SbPal[((R + I) and (SB4 - 1)) * SB4 + ((C + J) and (SB4 - 1))] := S^.Pal[I * SB4 + J];
        PalSizes[0][Y] := S^.PalSz[0, I * SB4 + J];
        PalSizes[1][Y] := S^.PalSz[1, I * SB4 + J];
        Move(S^.PalCol[0, (I * SB4 + J) * 8], PalColors[0][Y * 8], 16);
        Move(S^.PalCol[1, (I * SB4 + J) * 8], PalColors[1][Y * 8], 16);
      end;
    end;
  BlockDecoded := S^.BD;
end;

{$I ImgAv1EncPal.inc}
{$I ImgAv1EncRd.inc}
{$I ImgAv1EncPost.inc}

{ ---------------------------------------------------------------------- }
{ tiles, headers, frame }

procedure TAv1Enc.EncodeTile(TileRow, TileCol: Integer; out Data: TBytes);
var
  R, C, I, K: Integer;
  SbCtx: TCtxSave;
begin
  MiRowStart := MiRowStarts[TileRow];
  MiRowEnd := MiRowStarts[TileRow + 1];
  MiColStart := MiColStarts[TileCol];
  MiColEnd := MiColStarts[TileCol + 1];
  Av1InitCdfs(Cdf, BaseQ);
  Av1SymInit(Wr);
  ClearAboveContext;
  R := MiRowStart;
  while R < MiRowEnd do
  begin
    ClearLeftContext;
    C := MiColStart;
    while C < MiColEnd do
    begin
      SbRow := R;
      SbCol := C;
      (* clear_cdef *)
      I := (R shr 4) * CdefCols + (C shr 4);
      CdefIdxMap[I] := -1;
      if RePass then
      begin
        Move(SbDecStore[I * SB4 * SB4], Decs[0], SizeOf(Decs));
        Move(SbPartStore[I * 5 * SB4 * SB4], PartDec[0, 0, 0], SizeOf(PartDec));
        for K := 0 to SB4 * SB4 - 1 do
          if (Decs[K].PalSizeY > 0) or (Decs[K].PalSizeUV > 0) then
            SbPal[K] := FramePal[Decs[K].PalRef];
      end
      else
      begin
        (* phase 1 *)
        ClearBlockDecodedFlags(R, C);
        MiRow := R;
        MiCol := C;
        SaveCtx(Self, SbCtx);
        Emit := False;
        SearchPartition(R, C, BLOCK_64X64, 0);
        for K := 0 to SB4 * SB4 - 1 do
          if (Decs[K].PalSizeY > 0) or (Decs[K].PalSizeUV > 0) then
          begin
            if FramePalCount >= Length(FramePal) then
              SetLength(FramePal, FramePalCount * 2 + 64);
            FramePal[FramePalCount] := SbPal[K];
            Decs[K].PalRef := FramePalCount;
            Inc(FramePalCount);
          end;
        Move(Decs[0], SbDecStore[I * SB4 * SB4], SizeOf(Decs));
        Move(PartDec[0, 0, 0], SbPartStore[I * 5 * SB4 * SB4], SizeOf(PartDec));
        MiRow := R;
        MiCol := C;
        RestoreCtx(Self, SbCtx, 0, NumPlanes - 1);
      end;
      (* phase 2 *)
      ClearBlockDecodedFlags(R, C);
      Emit := True;
      Dist := 0;
      WritePartition(R, C, BLOCK_64X64, 0);
      Inc(C, SB4);
    end;
    Inc(R, SB4);
  end;
  Data := Av1SymFinish(Wr);
end;

function TileLog2(BlkSize, Target: Integer): Integer;
begin
  Result := 0;
  while (BlkSize shl Result) < Target do
    Inc(Result);
end;

function TAv1Enc.SequenceHeaderObu: TBytes;
var
  B: TAv1BitWriter;
  WBits, HBits: Integer;
  ColorDesc: Boolean;
begin
  BwInit(B);
  BwPut(B, 3, SeqProfile);
  BwPut(B, 1, 1);  (* still_picture *)
  BwPut(B, 1, 1);  (* reduced_still_picture_header *)
  BwPut(B, 5, SeqLevelIdx);
  WBits := EncFloorLog2(W - 1) + 1;
  if WBits < 1 then WBits := 1;
  HBits := EncFloorLog2(H - 1) + 1;
  if HBits < 1 then HBits := 1;
  BwPut(B, 4, WBits - 1);
  BwPut(B, 4, HBits - 1);
  BwPut(B, WBits, W - 1);
  BwPut(B, HBits, H - 1);
  BwPut(B, 1, 0);  (* use_128x128_superblock *)
  BwBool(B, EnableFilterIntra);
  BwBool(B, EnableEdgeFilter);
  BwPut(B, 1, 0);  (* enable_superres *)
  BwBool(B, EnableCdef);
  BwPut(B, 1, 0);  (* enable_restoration *)
  (* color_config *)
  BwBool(B, BitDepth > 8);  (* high_bitdepth *)
  if (SeqProfile = 2) and (BitDepth > 8) then
    BwBool(B, BitDepth = 12);
  if SeqProfile <> 1 then
    BwBool(B, Mono);
  ColorDesc := (ColorPrimaries <> 2) or (TransferCharacteristics <> 2) or (MatrixCoefficients <> 2);
  BwBool(B, ColorDesc);
  if ColorDesc then
  begin
    BwPut(B, 8, ColorPrimaries);
    BwPut(B, 8, TransferCharacteristics);
    BwPut(B, 8, MatrixCoefficients);
  end;
  if Mono then
    BwBool(B, FullRange)
  else
  begin
    if (ColorPrimaries = CP_BT_709) and (TransferCharacteristics = TC_SRGB) and
      (MatrixCoefficients = MC_IDENTITY) then
    begin
      (* color_range = 1, 4:4:4 implied *)
    end
    else
    begin
      BwBool(B, FullRange);
      if (SeqProfile = 2) and (BitDepth = 12) then
      begin
        BwPut(B, 1, SubX);
        if SubX <> 0 then
          BwPut(B, 1, SubY);
      end;
      if (SubX <> 0) and (SubY <> 0) then
        BwPut(B, 2, ChromaSamplePosition);
    end;
    BwPut(B, 1, 0);  (* separate_uv_delta_q *)
  end;
  BwPut(B, 1, 0);  (* film_grain_params_present *)
  BwTrailingBits(B);
  Result := MakeObu(OBU_SEQUENCE_HEADER, BwBytes(B));
end;

procedure TAv1Enc.WriteFrameHeader(var B: TAv1BitWriter);
var
  I: Integer;
  SbCols, SbRows, MaxTileWidthSb, MaxTileAreaSb, MinLog2TileCols, MaxLog2TileCols,
  MaxLog2TileRows, MinLog2Tiles, MinLog2TileRows, L: Integer;
begin
  (* uncompressed_header with reduced_still_picture_header = 1 *)
  BwPut(B, 1, 0);  (* disable_cdf_update *)
  BwBool(B, AllowSct);  (* allow_screen_content_tools *)
  if AllowSct then
    BwPut(B, 1, 0);  (* force_integer_mv (forced to 1 for intra frames anyway) *)
  (* frame_size: no override; superres disabled *)
  BwPut(B, 1, 0);  (* render_and_frame_size_different *)
  if AllowSct then
    BwPut(B, 1, 0);  (* allow_intrabc *)
  (* tile_info *)
  SbCols := (MiCols + 15) shr 4;
  SbRows := (MiRows + 15) shr 4;
  MaxTileWidthSb := MAX_TILE_WIDTH shr 6;
  MaxTileAreaSb := MAX_TILE_AREA shr 12;
  MinLog2TileCols := TileLog2(MaxTileWidthSb, SbCols);
  MaxLog2TileCols := TileLog2(1, Min(SbCols, MAX_TILE_COLS));
  MaxLog2TileRows := TileLog2(1, Min(SbRows, MAX_TILE_ROWS));
  MinLog2Tiles := Max(MinLog2TileCols, TileLog2(MaxTileAreaSb, SbRows * SbCols));
  BwPut(B, 1, 1);  (* uniform_tile_spacing_flag *)
  L := MinLog2TileCols;
  while L < MaxLog2TileCols do
  begin
    if L < TileColsLog2 then
    begin
      BwPut(B, 1, 1);
      Inc(L);
    end
    else
    begin
      BwPut(B, 1, 0);
      Break;
    end;
  end;
  MinLog2TileRows := Max(MinLog2Tiles - TileColsLog2, 0);
  L := MinLog2TileRows;
  while L < MaxLog2TileRows do
  begin
    if L < TileRowsLog2 then
    begin
      BwPut(B, 1, 1);
      Inc(L);
    end
    else
    begin
      BwPut(B, 1, 0);
      Break;
    end;
  end;
  if (TileColsLog2 > 0) or (TileRowsLog2 > 0) then
  begin
    BwPut(B, TileRowsLog2 + TileColsLog2, 0);  (* context_update_tile_id *)
    BwPut(B, 2, 3);                             (* tile_size_bytes_minus_1 *)
  end;
  (* quantization_params *)
  BwPut(B, 8, BaseQ);
  BwPut(B, 1, 0);  (* DeltaQYDc *)
  if NumPlanes > 1 then
  begin
    BwPut(B, 1, 0);  (* DeltaQUDc *)
    BwPut(B, 1, 0);  (* DeltaQUAc *)
  end;
  BwPut(B, 1, 0);  (* using_qmatrix *)
  (* segmentation_params *)
  BwPut(B, 1, 0);
  (* delta_q_params *)
  if BaseQ > 0 then
    BwPut(B, 1, 0);
  (* loop_filter_params *)
  if not Lossless then
  begin
    BwPut(B, 6, LfLevel[0]);
    BwPut(B, 6, LfLevel[1]);
    if NumPlanes > 1 then
      if (LfLevel[0] <> 0) or (LfLevel[1] <> 0) then
      begin
        BwPut(B, 6, LfLevel[2]);
        BwPut(B, 6, LfLevel[3]);
      end;
    BwPut(B, 3, LfSharpness);
    BwPut(B, 1, 0);  (* loop_filter_delta_enabled *)
  end;
  (* cdef_params *)
  if (not Lossless) and EnableCdef then
  begin
    BwPut(B, 2, CdefDamping - 3);
    BwPut(B, 2, CdefBits);
    for I := 0 to (1 shl CdefBits) - 1 do
    begin
      BwPut(B, 4, CdefYPri[I]);
      if CdefYSec[I] = 4 then BwPut(B, 2, 3) else BwPut(B, 2, CdefYSec[I]);
      if NumPlanes > 1 then
      begin
        BwPut(B, 4, CdefUvPri[I]);
        if CdefUvSec[I] = 4 then BwPut(B, 2, 3) else BwPut(B, 2, CdefUvSec[I]);
      end;
    end;
  end;
  (* lr_params: enable_restoration = 0 *)
  (* read_tx_mode *)
  if not Lossless then
    BwPut(B, 1, Ord(TxMode = TX_MODE_SELECT));
  (* reduced_tx_set *)
  BwPut(B, 1, Ord(ReducedTxSet));
  (* global motion: intra; film grain: not present *)
end;

(* A worker shares the picture, the source, the reconstruction and every
   per-4x4 / per-superblock decision map with the master (tiles write
   disjoint parts of them) and has its own entropy coder, contexts, scratch
   buffers and palette store. *)
procedure TAv1Enc.InitWorker(M: TAv1Enc);
var
  P: Integer;
begin
  W := M.W; H := M.H; BitDepth := M.BitDepth; SubX := M.SubX; SubY := M.SubY;
  NumPlanes := M.NumPlanes; Mono := M.Mono;
  MiCols := M.MiCols; MiRows := M.MiRows; MiStride := M.MiStride; MiRowsAlloc := M.MiRowsAlloc;
  for P := 0 to 2 do
  begin
    PlaneW[P] := M.PlaneW[P];
    PlaneH[P] := M.PlaneH[P];
    Src[P] := M.Src[P];
    Rec[P] := M.Rec[P];
    LfTxSizes[P] := M.LfTxSizes[P];
    SetLength(AboveLevel[P], MiStride);
    SetLength(AboveDc[P], MiStride);
    SetLength(LeftLevel[P], MiRowsAlloc);
    SetLength(LeftDc[P], MiRowsAlloc);
    DcQ[P] := M.DcQ[P];
    AcQ[P] := M.AcQ[P];
  end;
  ColorPrimaries := M.ColorPrimaries;
  TransferCharacteristics := M.TransferCharacteristics;
  MatrixCoefficients := M.MatrixCoefficients;
  FullRange := M.FullRange;
  ChromaSamplePosition := M.ChromaSamplePosition;
  SeqProfile := M.SeqProfile;
  SeqLevelIdx := M.SeqLevelIdx;
  Speed := M.Speed; BaseQ := M.BaseQ; Lossless := M.Lossless; TxMode := M.TxMode;
  ReducedTxSet := M.ReducedTxSet;
  EnableFilterIntra := M.EnableFilterIntra;
  EnableEdgeFilter := M.EnableEdgeFilter;
  Lambda := M.Lambda;
  TileColsLog2 := M.TileColsLog2; TileRowsLog2 := M.TileRowsLog2;
  TileCols := M.TileCols; TileRows := M.TileRows;
  MiColStarts := M.MiColStarts;
  MiRowStarts := M.MiRowStarts;
  MiSizes := M.MiSizes; YModes := M.YModes; UVModes := M.UVModes;
  Skips := M.Skips; TxSizes := M.TxSizes; TxTypeMap := M.TxTypeMap;
  CdefCols := M.CdefCols;
  CdefIdxMap := M.CdefIdxMap;
  SbDecStore := M.SbDecStore;
  SbPartStore := M.SbPartStore;
  AllowSct := M.AllowSct;
  PalSizes[0] := M.PalSizes[0];
  PalSizes[1] := M.PalSizes[1];
  PalColors[0] := M.PalColors[0];
  PalColors[1] := M.PalColors[1];
  FramePalCount := 0;
  Scans := M.Scans;
  TxTypeToSym1 := M.TxTypeToSym1;
  TxTypeToSym2 := M.TxTypeToSym2;
  MinPartLog := M.MinPartLog; MaxPartLog := M.MaxPartLog;
  NumLumaRd := M.NumLumaRd; NumUvRd := M.NumUvRd;
  UseAngleDelta := M.UseAngleDelta; UseFilterIntraSearch := M.UseFilterIntraSearch;
  UseHorzVert := M.UseHorzVert; UseTxDepth := M.UseTxDepth;
  TxTypeLevel := M.TxTypeLevel; UseCfl := M.UseCfl;
  SplitSkipFactor := M.SplitSkipFactor; HorzVertWindow := M.HorzVertWindow;
  VarPruneLow := M.VarPruneLow; VarPruneHigh := M.VarPruneHigh;
  CopyPostParams(M);
end;

(* the frame-level filter choices, which the re-emission pass codes *)
procedure TAv1Enc.CopyPostParams(M: TAv1Enc);
var
  I: Integer;
begin
  EnableCdef := M.EnableCdef;
  for I := 0 to 3 do
    LfLevel[I] := M.LfLevel[I];
  LfSharpness := M.LfSharpness;
  CdefDamping := M.CdefDamping;
  CdefBits := M.CdefBits;
  for I := 0 to 7 do
  begin
    CdefYPri[I] := M.CdefYPri[I];
    CdefYSec[I] := M.CdefYSec[I];
    CdefUvPri[I] := M.CdefUvPri[I];
    CdefUvSec[I] := M.CdefUvSec[I];
  end;
  CdefChoice := M.CdefChoice;
  RePass := M.RePass;
end;

(* Uniform tiles. At least the spec minimum; big pictures get about one
   tile per Av1EncodeTileSb superblocks so the tiles can be coded in
   parallel. Depends only on the picture size, never on the CPU count. *)
procedure TAv1Enc.ChooseTiles;
var
  SbCols, SbRows, MinLog2TileCols, MinLog2Tiles, MaxLog2TileCols, MaxLog2TileRows: Integer;
  TileWidthSb, TileHeightSb, I, StartSb, Target: Integer;

  function CountFor(Sb, L: Integer): Integer;
  var
    Sz: Integer;
  begin
    Sz := (Sb + (1 shl L) - 1) shr L;
    CountFor := (Sb + Sz - 1) div Sz;
  end;

begin
  SbCols := (MiCols + 15) shr 4;
  SbRows := (MiRows + 15) shr 4;
  MinLog2TileCols := TileLog2(MAX_TILE_WIDTH shr 6, SbCols);
  MaxLog2TileCols := TileLog2(1, Min(SbCols, MAX_TILE_COLS));
  MaxLog2TileRows := TileLog2(1, Min(SbRows, MAX_TILE_ROWS));
  MinLog2Tiles := Max(MinLog2TileCols, TileLog2(MAX_TILE_AREA shr 12, SbRows * SbCols));
  TileColsLog2 := MinLog2TileCols;
  TileRowsLog2 := Max(MinLog2Tiles - TileColsLog2, 0);
  Target := (SbCols * SbRows) div Max(1, Av1EncodeTileSb);
  (* split the longer tile side until there are enough tiles *)
  while CountFor(SbCols, TileColsLog2) * CountFor(SbRows, TileRowsLog2) < Target do
  begin
    TileWidthSb := (SbCols + (1 shl TileColsLog2) - 1) shr TileColsLog2;
    TileHeightSb := (SbRows + (1 shl TileRowsLog2) - 1) shr TileRowsLog2;
    if (TileWidthSb >= TileHeightSb) and (TileColsLog2 < MaxLog2TileCols) and (TileWidthSb > 1) then
      Inc(TileColsLog2)
    else if (TileRowsLog2 < MaxLog2TileRows) and (TileHeightSb > 1) then
      Inc(TileRowsLog2)
    else if (TileColsLog2 < MaxLog2TileCols) and (TileWidthSb > 1) then
      Inc(TileColsLog2)
    else
      Break;
  end;
  TileWidthSb := (SbCols + (1 shl TileColsLog2) - 1) shr TileColsLog2;
  I := 0;
  StartSb := 0;
  while StartSb < SbCols do
  begin
    MiColStarts[I] := StartSb shl 4;
    Inc(I);
    Inc(StartSb, TileWidthSb);
  end;
  MiColStarts[I] := MiCols;
  TileCols := I;
  TileHeightSb := (SbRows + (1 shl TileRowsLog2) - 1) shr TileRowsLog2;
  I := 0;
  StartSb := 0;
  while StartSb < SbRows do
  begin
    MiRowStarts[I] := StartSb shl 4;
    Inc(I);
    Inc(StartSb, TileHeightSb);
  end;
  MiRowStarts[I] := MiRows;
  TileRows := I;
end;

(* First pass: take free tiles until none is left. Second pass: re-emit the
   tiles this worker coded first (its palette store holds their palettes). *)
procedure TileWorkerLoop(E: TAv1Enc; Job: PAv1TileJob; Index: Integer);
var
  T: Integer;
  P: PAv1TileData;
begin
  try
    if not Job^.Second then
      repeat
        T := AtomicNext(Job^.Next) - 1;
        if T >= Job^.Count then
          Break;
        P := Job^.Tiles;
        Inc(P, T);
        E.EncodeTile(T div E.TileCols, T mod E.TileCols, P^);
        Job^.Owner[T] := Index;
      until False
    else
      for T := 0 to Job^.Count - 1 do
        if Job^.Owner[T] = Index then
        begin
          P := Job^.Tiles;
          Inc(P, T);
          E.EncodeTile(T div E.TileCols, T mod E.TileCols, P^);
        end;
  except
    on X: Exception do
    begin
      Job^.Next := Job^.Count + 1000;   (* the others take no new tile *)
      if AtomicNext(Job^.ErrCount) = 1 then
        Job^.Error := X.Message;
    end;
  end;
end;

procedure TAv1TileThread.Execute;
begin
  EncFloatBegin;
  TileWorkerLoop(Enc, Job, Index);
end;

procedure RunTilePass(var Job: TAv1TileJob; const Workers: array of TAv1Enc; N: Integer;
  Second: Boolean);
var
  Th: array of TAv1TileThread;
  Started: array of Boolean;
  I: Integer;
begin
  Job.Second := Second;
  Job.Next := 0;
  Job.ErrCount := 0;
  Job.Error := '';
  SetLength(Th, N);
  SetLength(Started, N);
  for I := 1 to N - 1 do
  begin
    Th[I] := nil;
    Started[I] := False;
    try
      Th[I] := TAv1TileThread.Create(True);
      Th[I].Enc := Workers[I];
      Th[I].Job := @Job;
      Th[I].Index := I;
      Th[I].FreeOnTerminate := False;
      Th[I].Start;
      Started[I] := True;
    except
      (* no thread: the master does this worker's share below *)
    end;
  end;
  TileWorkerLoop(Workers[0], @Job, 0);
  for I := 1 to N - 1 do
    if Started[I] then
      Th[I].WaitFor;
  for I := 1 to N - 1 do
  begin
    if (not Started[I]) and Second then
      TileWorkerLoop(Workers[I], @Job, I);
    Th[I].Free;
  end;
  if Job.Error <> '' then
    raise EImgFormat.Create(Job.Error);
end;

function TAv1Enc.Encode: TBytes;
var
  B: TAv1BitWriter;
  I, NTiles, T, N: Integer;
  Tiles: array of TBytes;
  Payload, Sz: TBytes;
  Job: TAv1TileJob;
  Workers: array of TAv1Enc;
begin
  ChooseTiles;
  NTiles := TileCols * TileRows;
  SetLength(Tiles, NTiles);
  RePass := False;

  N := Av1EncodeThreads;
  if N <= 0 then
    N := HiCpuCount; (* ---- jpx19: FPC Unix CPU count ---- *)
  if N > NTiles then N := NTiles;
  if N > 64 then N := 64;
  if N < 1 then N := 1;
  NumWorkers := N;
  SetLength(Workers, N);
  Workers[0] := Self;
  for I := 1 to N - 1 do
    Workers[I] := nil;
  try
    for I := 1 to N - 1 do
    begin
      Workers[I] := TAv1Enc.Create;
      Workers[I].InitWorker(Self);
    end;
    Job.Count := NTiles;
    SetLength(Job.Owner, NTiles);
    for T := 0 to NTiles - 1 do
      Job.Owner[T] := 0;
    Job.Tiles := @Tiles[0];
    RunTilePass(Job, Workers, N, False);
    if not Lossless then
    begin
      PostFilterSearch;
      if EnableCdef and (CdefBits > 0) then
      begin
        (* the cdef_idx literals change: emit the tiles again from the stored decisions *)
        RePass := True;
        for I := 1 to N - 1 do
          Workers[I].CopyPostParams(Self);
        RunTilePass(Job, Workers, N, True);
      end;
    end;
  finally
    for I := 1 to N - 1 do
      Workers[I].Free;
  end;

  BwInit(B);
  WriteFrameHeader(B);
  BwByteAlign(B);
  (* tile group *)
  if NTiles > 1 then
  begin
    BwPut(B, 1, 0);  (* tile_start_and_end_present_flag *)
    BwByteAlign(B);
  end;
  Payload := BwBytes(B);
  for T := 0 to NTiles - 1 do
  begin
    if T < NTiles - 1 then
    begin
      SetLength(Sz, 4);
      I := Length(Tiles[T]) - 1;
      Sz[0] := I and 255;
      Sz[1] := (I shr 8) and 255;
      Sz[2] := (I shr 16) and 255;
      Sz[3] := (I shr 24) and 255;
      AppendBytes(Payload, Sz);
    end;
    AppendBytes(Payload, Tiles[T]);
  end;
  Result := SequenceHeaderObu;
  AppendBytes(Result, MakeObu(OBU_FRAME, Payload));
end;

function LevelFor(W, H: Integer): Integer;
const
  MaxPic: array[0..5] of Integer = (147456, 278784, 665856, 1065024, 2359296, 8912896);
  MaxHs: array[0..5] of Integer = (2048, 2816, 4352, 5504, 6144, 8192);
  MaxVs: array[0..5] of Integer = (1152, 1584, 2448, 3096, 3456, 4352);
  Idx: array[0..5] of Integer = (0, 1, 4, 5, 8, 12);
var
  I: Integer;
begin
  for I := 0 to 5 do
    if (W * H <= MaxPic[I]) and (W <= MaxHs[I]) and (H <= MaxVs[I]) then
    begin
      Result := Idx[I];
      Exit;
    end;
  Result := 31;
end;

function Av1EncodeStill(const Img: TAv1Image; const Opts: TAv1EncodeOptions;
  out Info: TAv1StreamInfo): TBytes;
var
  E: TAv1Enc;
  P: Integer;
  Fpu: TAv1FpuState;
begin
  if (Img.Width < 1) or (Img.Height < 1) or (Img.Width > 65536) or (Img.Height > 65536) then
    raise EImgFormat.Create('AV1 encoder: bad picture size');
  if (Img.BitDepth <> 8) and (Img.BitDepth <> 10) and (Img.BitDepth <> 12) then
    raise EImgFormat.Create('AV1 encoder: bit depth must be 8, 10 or 12');
  if (not Img.Mono) and not (((Img.SubX = 1) and (Img.SubY = 1)) or ((Img.SubX = 1) and (Img.SubY = 0)) or
    ((Img.SubX = 0) and (Img.SubY = 0))) then
    raise EImgFormat.Create('AV1 encoder: unsupported chroma subsampling');
  for P := 0 to 2 do
    if (P = 0) or not Img.Mono then
      if (Img.Planes[P].Width < 1) or (Img.Planes[P].Height < 1) or
        (Img.Planes[P].Stride < Img.Planes[P].Width) or
        (Length(Img.Planes[P].Data) < Img.Planes[P].Stride * (Img.Planes[P].Height - 1) + Img.Planes[P].Width) then
        raise EImgFormat.Create('AV1 encoder: plane data missing');
  E := TAv1Enc.Create;
  Fpu := EncFloatBegin;
  try
    E.Setup(Img, Opts);
    E.SeqLevelIdx := LevelFor(Img.Width, Img.Height);
    Result := E.Encode;
    Info.SeqProfile := E.SeqProfile;
    Info.SeqLevelIdx := E.SeqLevelIdx;
    Info.SeqTier := 0;
    Info.BitDepth := E.BitDepth;
    Info.Mono := E.Mono;
    Info.SubX := E.SubX;
    Info.SubY := E.SubY;
    Info.ChromaSamplePosition := E.ChromaSamplePosition;
    Info.SeqHeaderObu := E.SequenceHeaderObu;
  finally
    EncFloatEnd(Fpu);
    E.Free;
  end;
end;
