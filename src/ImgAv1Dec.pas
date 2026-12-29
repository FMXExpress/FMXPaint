unit ImgAv1Dec;

(* Native AV1 still-picture decoder front end.
   Follows the AV1 Bitstream & Decoding Process Specification literally:
   OBU parsing (5.3), sequence header (5.5), frame header (5.9) for KEY_FRAME and
   INTRA_ONLY_FRAME (full and reduced still picture headers), tile info and tile
   groups (5.11), the symbol decoder (8.2), CDF selection (8.3) and all intra block
   syntax incl. palette, intra block copy, filter intra, CfL, segmentation, delta q /
   delta lf, transform size / type and coefficients. Prediction and reconstruction
   are done by ImgAv1Recon, the post filters and film grain by ImgAv1Post.
   Names of variables and processes are the spec names where practical.

   Inter frames are not supported (EImgFormat). Every error on corrupt or
   unsupported data is reported as EImgFormat. *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$Q-}

interface

uses
  SysUtils, ImgAv1Image;

type
  (* Optional decoder switches (tests / diagnostics). *)
  TAv1DecodeOptions = record
    NoPostFilter: Boolean;   (* skip deblock / CDEF / superres / loop restoration *)
    NoFilmGrain: Boolean;    (* skip film grain synthesis *)
    ParseOnly: Boolean;      (* parse all symbols, no prediction / reconstruction *)
    StrictPadding: Boolean;  (* raise EImgFormat when a tile's symbol padding is not conformant *)
  end;

  TAv1DecodeStats = record
    Tiles: Integer;
    PaddingErrors: Integer;  (* tiles whose exit_symbol padding check failed *)
    FrameWidth, FrameHeight, UpscaledWidth: Integer;
    FrameType: Integer;
    ShowExisting: Boolean;
    TileCols, TileRows: Integer;
    BaseQIdx: Integer;
    AllowIntrabc, AllowScreenContent, UsingQmatrix, UseSuperres, ApplyGrain: Boolean;
    SegmentationEnabled, DeltaQPresent, DeltaLfPresent: Boolean;
    LoopFilter, Cdef, LoopRestoration: Boolean;
    (* block counters (coverage) *)
    Blocks, PaletteBlocks, IntrabcBlocks, FilterIntraBlocks, CflBlocks, VarTxBlocks,
    LrUnits, CdefBlocks64, SegmentedBlocks: Integer;
  end;

(* Decodes the first shown frame of operating point 0 of the OBU sequence
   Data[Ofs .. Ofs + Len - 1] (sequence header + frame OBUs, as stored in an AVIF
   item), with film grain applied, cropped to UpscaledWidth x FrameHeight. *)
procedure Av1DecodeStill(const Data: TBytes; Ofs, Len: Integer; out Img: TAv1Image);

(* Same with options and statistics. *)
procedure Av1DecodeStillEx(const Data: TBytes; Ofs, Len: Integer;
  const Opts: TAv1DecodeOptions; out Img: TAv1Image; out Stats: TAv1DecodeStats);

(* Finds and parses the first OBU_SEQUENCE_HEADER. False if none / invalid. *)
function Av1ParseSequenceHeader(const Data: TBytes; Ofs, Len: Integer;
  out Info: TAv1StreamInfo): Boolean;

implementation

uses
  ImgGif, ImgAv1Tables, ImgAv1Recon, ImgAv1Post;

type
  TIntArray = array of Integer;
  TWordArr = array[0..1023] of Word;
  PWordArr = ^TWordArr;
  TSIntArr = array[0..1023] of SmallInt;

const
  MAX_DIM = 16384;
  MAX_AREA = 8192 * 8192;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create('AV1: ' + Msg);
end;

function FloorLog2(X: Cardinal): Integer;
begin
  Result := -1;
  while X > 0 do
  begin
    X := X shr 1;
    Inc(Result);
  end;
end;

function CeilLog2(X: Integer): Integer;
var
  P: Integer;
begin
  if X < 2 then
  begin
    Result := 0;
    Exit;
  end;
  Result := 1;
  P := 2;
  while P < X do
  begin
    Inc(Result);
    P := P shl 1;
  end;
end;

function Clip3(Lo, Hi, X: Integer): Integer;
begin
  if X < Lo then Result := Lo
  else if X > Hi then Result := Hi
  else Result := X;
end;

function IMin(A, B: Integer): Integer;
begin
  if A < B then Result := A else Result := B;
end;

function IMax(A, B: Integer): Integer;
begin
  if A > B then Result := A else Result := B;
end;

(* ---------------------------------------------------------------------- *)
(* Bit reader for headers (f(n), su, ns, le, leb128, uvlc)                 *)
(* ---------------------------------------------------------------------- *)

type
  TBitReader = record
    Data: TBytes;
    Pos: Int64;      (* bit position *)
    EndPos: Int64;   (* bit position limit *)
  end;

procedure BrInit(var B: TBitReader; const Data: TBytes; ByteOfs, ByteLen: Integer);
begin
  B.Data := Data;
  B.Pos := Int64(ByteOfs) * 8;
  B.EndPos := Int64(ByteOfs + ByteLen) * 8;
end;

function BrBit(var B: TBitReader): Integer;
begin
  if B.Pos >= B.EndPos then
    Fail('header truncated');
  Result := (B.Data[Integer(B.Pos shr 3)] shr (7 - Integer(B.Pos and 7))) and 1;
  Inc(B.Pos);
end;

function BrF(var B: TBitReader; N: Integer): Cardinal;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to N do
    Result := (Result shl 1) or Cardinal(BrBit(B));
end;

function BrFi(var B: TBitReader; N: Integer): Integer;
begin
  if N > 31 then
    Fail('field too wide');
  Result := Integer(BrF(B, N));
end;

function BrSu(var B: TBitReader; N: Integer): Integer;
var
  V, SignMask: Integer;
begin
  V := BrFi(B, N);
  SignMask := 1 shl (N - 1);
  if (V and SignMask) <> 0 then
    V := V - 2 * SignMask;
  Result := V;
end;

function BrNs(var B: TBitReader; N: Integer): Integer;
var
  W, M, V: Integer;
begin
  if N <= 1 then
  begin
    Result := 0;
    Exit;
  end;
  W := FloorLog2(N) + 1;
  M := (1 shl W) - N;
  V := BrFi(B, W - 1);
  if V < M then
  begin
    Result := V;
    Exit;
  end;
  Result := (V shl 1) - M + BrBit(B);
end;

function BrUvlc(var B: TBitReader): Cardinal;
var
  LeadingZeros: Integer;
begin
  LeadingZeros := 0;
  while BrBit(B) = 0 do
  begin
    Inc(LeadingZeros);
    if LeadingZeros >= 32 then
    begin
      Result := $FFFFFFFF;
      Exit;
    end;
  end;
  Result := BrF(B, LeadingZeros) + (Cardinal(1) shl LeadingZeros) - 1;
end;

procedure BrByteAlign(var B: TBitReader);
begin
  while (B.Pos and 7) <> 0 do
    BrBit(B);
end;

(* leb128 directly on bytes; returns False when malformed *)
function ReadLeb128(const Data: TBytes; var P: Integer; EndP: Integer; out V: Int64): Boolean;
var
  I: Integer;
  B: Byte;
begin
  V := 0;
  Result := False;
  for I := 0 to 7 do
  begin
    if P >= EndP then
      Exit;
    B := Data[P];
    Inc(P);
    V := V or (Int64(B and $7F) shl (I * 7));
    if (B and $80) = 0 then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Sequence header                                                         *)
(* ---------------------------------------------------------------------- *)

type
  TSeqHeader = record
    seq_profile, still_picture, reduced_still_picture_header: Integer;
    timing_info_present_flag, decoder_model_info_present_flag, equal_picture_interval: Integer;
    buffer_delay_length_minus_1, buffer_removal_time_length_minus_1,
    frame_presentation_time_length_minus_1: Integer;
    initial_display_delay_present_flag: Integer;
    operating_points_cnt_minus_1: Integer;
    operating_point_idc: array[0..31] of Integer;
    seq_level_idx, seq_tier: array[0..31] of Integer;
    decoder_model_present_for_this_op: array[0..31] of Integer;
    OperatingPointIdc: Integer;
    frame_width_bits_minus_1, frame_height_bits_minus_1: Integer;
    max_frame_width_minus_1, max_frame_height_minus_1: Integer;
    frame_id_numbers_present_flag, delta_frame_id_length_minus_2,
    additional_frame_id_length_minus_1: Integer;
    use_128x128_superblock, enable_filter_intra, enable_intra_edge_filter: Integer;
    enable_interintra_compound, enable_masked_compound, enable_warped_motion,
    enable_dual_filter, enable_order_hint, enable_jnt_comp, enable_ref_frame_mvs: Integer;
    seq_force_screen_content_tools, seq_force_integer_mv, OrderHintBits: Integer;
    enable_superres, enable_cdef, enable_restoration: Integer;
    BitDepth, mono_chrome, NumPlanes: Integer;
    color_primaries, transfer_characteristics, matrix_coefficients: Integer;
    color_range, subsampling_x, subsampling_y, chroma_sample_position: Integer;
    separate_uv_delta_q: Integer;
    film_grain_params_present: Integer;
  end;

procedure ParseColorConfig(var B: TBitReader; var S: TSeqHeader);
var
  high_bitdepth, twelve_bit, color_description_present_flag: Integer;
begin
  high_bitdepth := BrBit(B);
  if (S.seq_profile = 2) and (high_bitdepth <> 0) then
  begin
    twelve_bit := BrBit(B);
    if twelve_bit <> 0 then S.BitDepth := 12 else S.BitDepth := 10;
  end
  else if S.seq_profile <= 2 then
  begin
    if high_bitdepth <> 0 then S.BitDepth := 10 else S.BitDepth := 8;
  end
  else
    Fail('unsupported seq_profile');
  if S.seq_profile = 1 then
    S.mono_chrome := 0
  else
    S.mono_chrome := BrBit(B);
  if S.mono_chrome <> 0 then S.NumPlanes := 1 else S.NumPlanes := 3;
  color_description_present_flag := BrBit(B);
  if color_description_present_flag <> 0 then
  begin
    S.color_primaries := BrFi(B, 8);
    S.transfer_characteristics := BrFi(B, 8);
    S.matrix_coefficients := BrFi(B, 8);
  end
  else
  begin
    S.color_primaries := CP_UNSPECIFIED;
    S.transfer_characteristics := TC_UNSPECIFIED;
    S.matrix_coefficients := MC_UNSPECIFIED;
  end;
  S.chroma_sample_position := CSP_UNKNOWN;
  if S.mono_chrome <> 0 then
  begin
    S.color_range := BrBit(B);
    S.subsampling_x := 1;
    S.subsampling_y := 1;
    S.chroma_sample_position := CSP_UNKNOWN;
    S.separate_uv_delta_q := 0;
    Exit;
  end
  else if (S.color_primaries = CP_BT_709) and (S.transfer_characteristics = TC_SRGB) and
    (S.matrix_coefficients = MC_IDENTITY) then
  begin
    S.color_range := 1;
    S.subsampling_x := 0;
    S.subsampling_y := 0;
  end
  else
  begin
    S.color_range := BrBit(B);
    if S.seq_profile = 0 then
    begin
      S.subsampling_x := 1;
      S.subsampling_y := 1;
    end
    else if S.seq_profile = 1 then
    begin
      S.subsampling_x := 0;
      S.subsampling_y := 0;
    end
    else
    begin
      if S.BitDepth = 12 then
      begin
        S.subsampling_x := BrBit(B);
        if S.subsampling_x <> 0 then
          S.subsampling_y := BrBit(B)
        else
          S.subsampling_y := 0;
      end
      else
      begin
        S.subsampling_x := 1;
        S.subsampling_y := 0;
      end;
    end;
    if (S.subsampling_x <> 0) and (S.subsampling_y <> 0) then
      S.chroma_sample_position := BrFi(B, 2);
  end;
  S.separate_uv_delta_q := BrBit(B);
end;

procedure ParseSequenceHeader(var B: TBitReader; var S: TSeqHeader);
var
  I, N, seq_choose_screen_content_tools, seq_choose_integer_mv: Integer;
  initial_display_delay_present_for_this_op: Integer;
begin
  FillChar(S, SizeOf(S), 0);
  S.seq_profile := BrFi(B, 3);
  if S.seq_profile > 2 then
    Fail('unsupported seq_profile');
  S.still_picture := BrBit(B);
  S.reduced_still_picture_header := BrBit(B);
  if S.reduced_still_picture_header <> 0 then
  begin
    S.operating_points_cnt_minus_1 := 0;
    S.operating_point_idc[0] := 0;
    S.seq_level_idx[0] := BrFi(B, 5);
    S.seq_tier[0] := 0;
  end
  else
  begin
    S.timing_info_present_flag := BrBit(B);
    if S.timing_info_present_flag <> 0 then
    begin
      BrF(B, 32); (* num_units_in_display_tick *)
      BrF(B, 32); (* time_scale *)
      S.equal_picture_interval := BrBit(B);
      if S.equal_picture_interval <> 0 then
        BrUvlc(B);
      S.decoder_model_info_present_flag := BrBit(B);
      if S.decoder_model_info_present_flag <> 0 then
      begin
        S.buffer_delay_length_minus_1 := BrFi(B, 5);
        BrF(B, 32); (* num_units_in_decoding_tick *)
        S.buffer_removal_time_length_minus_1 := BrFi(B, 5);
        S.frame_presentation_time_length_minus_1 := BrFi(B, 5);
      end;
    end;
    S.initial_display_delay_present_flag := BrBit(B);
    S.operating_points_cnt_minus_1 := BrFi(B, 5);
    for I := 0 to S.operating_points_cnt_minus_1 do
    begin
      S.operating_point_idc[I] := BrFi(B, 12);
      S.seq_level_idx[I] := BrFi(B, 5);
      if S.seq_level_idx[I] > 7 then
        S.seq_tier[I] := BrBit(B)
      else
        S.seq_tier[I] := 0;
      if S.decoder_model_info_present_flag <> 0 then
      begin
        S.decoder_model_present_for_this_op[I] := BrBit(B);
        if S.decoder_model_present_for_this_op[I] <> 0 then
        begin
          N := S.buffer_delay_length_minus_1 + 1;
          BrF(B, N); (* decoder_buffer_delay *)
          BrF(B, N); (* encoder_buffer_delay *)
          BrBit(B);  (* low_delay_mode_flag *)
        end;
      end;
      if S.initial_display_delay_present_flag <> 0 then
      begin
        initial_display_delay_present_for_this_op := BrBit(B);
        if initial_display_delay_present_for_this_op <> 0 then
          BrF(B, 4);
      end;
    end;
  end;
  (* choose_operating_point: 0 *)
  S.OperatingPointIdc := S.operating_point_idc[0];
  S.frame_width_bits_minus_1 := BrFi(B, 4);
  S.frame_height_bits_minus_1 := BrFi(B, 4);
  S.max_frame_width_minus_1 := BrFi(B, S.frame_width_bits_minus_1 + 1);
  S.max_frame_height_minus_1 := BrFi(B, S.frame_height_bits_minus_1 + 1);
  if S.reduced_still_picture_header <> 0 then
    S.frame_id_numbers_present_flag := 0
  else
    S.frame_id_numbers_present_flag := BrBit(B);
  if S.frame_id_numbers_present_flag <> 0 then
  begin
    S.delta_frame_id_length_minus_2 := BrFi(B, 4);
    S.additional_frame_id_length_minus_1 := BrFi(B, 3);
  end;
  S.use_128x128_superblock := BrBit(B);
  S.enable_filter_intra := BrBit(B);
  S.enable_intra_edge_filter := BrBit(B);
  if S.reduced_still_picture_header <> 0 then
  begin
    S.seq_force_screen_content_tools := SELECT_SCREEN_CONTENT_TOOLS;
    S.seq_force_integer_mv := SELECT_INTEGER_MV;
    S.OrderHintBits := 0;
  end
  else
  begin
    S.enable_interintra_compound := BrBit(B);
    S.enable_masked_compound := BrBit(B);
    S.enable_warped_motion := BrBit(B);
    S.enable_dual_filter := BrBit(B);
    S.enable_order_hint := BrBit(B);
    if S.enable_order_hint <> 0 then
    begin
      S.enable_jnt_comp := BrBit(B);
      S.enable_ref_frame_mvs := BrBit(B);
    end;
    seq_choose_screen_content_tools := BrBit(B);
    if seq_choose_screen_content_tools <> 0 then
      S.seq_force_screen_content_tools := SELECT_SCREEN_CONTENT_TOOLS
    else
      S.seq_force_screen_content_tools := BrBit(B);
    if S.seq_force_screen_content_tools > 0 then
    begin
      seq_choose_integer_mv := BrBit(B);
      if seq_choose_integer_mv <> 0 then
        S.seq_force_integer_mv := SELECT_INTEGER_MV
      else
        S.seq_force_integer_mv := BrBit(B);
    end
    else
      S.seq_force_integer_mv := SELECT_INTEGER_MV;
    if S.enable_order_hint <> 0 then
      S.OrderHintBits := BrFi(B, 3) + 1
    else
      S.OrderHintBits := 0;
  end;
  S.enable_superres := BrBit(B);
  S.enable_cdef := BrBit(B);
  S.enable_restoration := BrBit(B);
  ParseColorConfig(B, S);
  S.film_grain_params_present := BrBit(B);
end;

(* ---------------------------------------------------------------------- *)
(* Frame header                                                            *)
(* ---------------------------------------------------------------------- *)

type
  TFrameHeader = record
    show_existing_frame, frame_to_show_map_idx: Integer;
    frame_type, FrameIsIntra, show_frame, showable_frame, error_resilient_mode: Integer;
    disable_cdf_update, allow_screen_content_tools, force_integer_mv: Integer;
    frame_size_override_flag, order_hint, primary_ref_frame: Integer;
    refresh_frame_flags: Integer;
    FrameWidth, FrameHeight, UpscaledWidth, RenderWidth, RenderHeight: Integer;
    use_superres, SuperresDenom: Integer;
    MiCols, MiRows: Integer;
    allow_intrabc, allow_high_precision_mv: Integer;
    disable_frame_end_update_cdf: Integer;
    (* tile info *)
    TileColsLog2, TileRowsLog2, TileCols, TileRows: Integer;
    MiColStarts, MiRowStarts: array[0..64] of Integer;
    context_update_tile_id, TileSizeBytes: Integer;
    (* quantization *)
    base_q_idx: Integer;
    DeltaQYDc, DeltaQUDc, DeltaQUAc, DeltaQVDc, DeltaQVAc: Integer;
    using_qmatrix, qm_y, qm_u, qm_v: Integer;
    (* segmentation *)
    segmentation_enabled, segmentation_update_map, segmentation_temporal_update,
    segmentation_update_data: Integer;
    FeatureEnabled: array[0..7, 0..7] of Integer;
    FeatureData: array[0..7, 0..7] of Integer;
    SegIdPreSkip, LastActiveSegId: Integer;
    (* delta q / lf *)
    delta_q_present, delta_q_res, delta_lf_present, delta_lf_res, delta_lf_multi: Integer;
    CodedLossless, AllLossless: Integer;
    LosslessArray: array[0..7] of Integer;
    SegQMLevel: array[0..2, 0..7] of Integer;
    (* loop filter *)
    loop_filter_level: array[0..3] of Integer;
    loop_filter_sharpness, loop_filter_delta_enabled: Integer;
    loop_filter_ref_deltas: array[0..7] of Integer;
    loop_filter_mode_deltas: array[0..1] of Integer;
    (* cdef *)
    CdefDamping, cdef_bits: Integer;
    cdef_y_pri_strength, cdef_y_sec_strength: array[0..7] of Integer;
    cdef_uv_pri_strength, cdef_uv_sec_strength: array[0..7] of Integer;
    (* loop restoration *)
    FrameRestorationType: array[0..2] of Integer;
    LoopRestorationSize: array[0..2] of Integer;
    UsesLr: Integer;
    TxMode: Integer;
    reduced_tx_set: Integer;
    FilmGrain: TAv1FilmGrainParams;
  end;

function TileLog2(BlkSize, Target: Integer): Integer;
var
  K: Integer;
begin
  K := 0;
  while (BlkSize shl K) < Target do
    Inc(K);
  Result := K;
end;

(* ---------------------------------------------------------------------- *)
(* The decoder                                                             *)
(* ---------------------------------------------------------------------- *)

type
  TRefSlot = record
    Valid: Boolean;
    Img: TAv1Image;
    Grain: TAv1FilmGrainParams;
    FrameType: Integer;
  end;

  TAv1Decoder = class
  public
    FData: TBytes;
    FOpts: TAv1DecodeOptions;
    Stats: TAv1DecodeStats;
    Seq: TSeqHeader;
    SeqValid: Boolean;
    Fh: TFrameHeader;
    SeenFrameHeader: Boolean;
    FrameDone: Boolean;
    TileNum: Integer;
    TemporalId, SpatialId: Integer;
    Output: TAv1Image;
    HaveOutput: Boolean;
    Refs: array[0..7] of TRefSlot;
    RefValid: array[0..7] of Integer;
    RefOrderHint: array[0..7] of Integer;
    RefFrameType: array[0..7] of Integer;

    (* frame state *)
    Post: TAv1PostParams;
    Cur: TAv1Image;           (* CurrFrame, padded *)
    NumPlanes, SubX, SubY, BitDepth: Integer;
    MiRows, MiCols: Integer;
    UVModes, IsInters, InterTxSizes, TxTypes, Written: TBytes;
    PaletteSizes: array[0..1] of TBytes;
    PaletteColors: array[0..1] of TAv1Samples;
    MvRows, MvCols: TIntArray;
    AboveLevelContext, AboveDcContext: array[0..2] of TBytes;
    LeftLevelContext, LeftDcContext: array[0..2] of TBytes;
    CtxStrideA, CtxStrideL: Integer;
    Recon: TAv1ReconCtx;

    (* CDFs *)
    Cdf: TAv1Cdfs;

    (* tile / symbol decoder state *)
    MiRowStart, MiRowEnd, MiColStart, MiColEnd: Integer;
    CurrentQIndex: Integer;
    SymValue, SymRange, SymMaxBits: Integer;
    SymPos, SymEnd: Int64;   (* bit positions in FData *)
    SymStart: Int64;
    DisableCdfUpdate: Boolean;
    DeltaLF: array[0..3] of Integer;
    RefSgrXqd: array[0..2, 0..1] of Integer;
    RefLrWiener: array[0..2, 0..1, 0..2] of Integer;
    ReadDeltas: Boolean;
    BlockDecoded: array[0..2, 0..34, 0..34] of Boolean;  (* index +1 *)

    (* block state *)
    MiRow, MiCol, MiSize: Integer;
    HasChroma: Boolean;
    AvailU, AvailL, AvailUChroma, AvailLChroma: Boolean;
    skip, segment_id, Lossless: Integer;
    use_intrabc, is_inter: Integer;
    YMode, UVMode, AngleDeltaY, AngleDeltaUV: Integer;
    CflAlphaU, CflAlphaV: Integer;
    use_filter_intra, filter_intra_mode: Integer;
    PaletteSizeY, PaletteSizeUV: Integer;
    palette_colors_y, palette_colors_u, palette_colors_v: array[0..7] of Integer;
    ColorMapY, ColorMapUV: array[0..64 * 64 - 1] of Byte;
    ColorOrder: array[0..7] of Integer;
    ColorContextHash: Integer;
    TxSize: Integer;
    MvBlk: array[0..1] of Integer;   (* Mv[ 0 ] *)
    MaxLumaW, MaxLumaH: Integer;
    FilterTypeY, FilterTypeUV: Integer;
    PlaneTxType: Integer;
    Quant: TAv1Coeffs;
    LastScan: PWordArr;   (* scan of the last coefficients read *)
    (* ref mv stack (intrabc) *)
    NumMvFound, NewMvCount: Integer;
    RefStackMv: array[0..8, 0..1] of Integer;
    WeightStack: array[0..8] of Integer;
    FoundMatch: Boolean;

    constructor Create;
    procedure Decode(const Data: TBytes; Ofs, Len: Integer);
    procedure ParseObus(Ofs, Len: Integer);
    procedure FrameHeaderObu(var B: TBitReader);
    procedure UncompressedHeader(var B: TBitReader);
    procedure FrameSize(var B: TBitReader);
    procedure SuperresParams(var B: TBitReader);
    procedure TileInfo(var B: TBitReader);
    procedure QuantizationParams(var B: TBitReader);
    procedure SegmentationParams(var B: TBitReader);
    procedure LoopFilterParams(var B: TBitReader);
    procedure CdefParams(var B: TBitReader);
    procedure LrParams(var B: TBitReader);
    procedure FilmGrainParams(var B: TBitReader);
    function GetQIndex(IgnoreDeltaQ: Boolean; SegmentId: Integer): Integer;
    procedure SetupFrame;
    procedure TileGroupObu(PayOfs, Sz: Integer);
    procedure DecodeFrameWrapup;
    procedure OutputFrame(const Img: TAv1Image; const Grain: TAv1FilmGrainParams);

    (* symbol decoder *)
    procedure InitSymbol(ByteOfs, Sz: Integer);
    procedure ExitSymbol;
    function TileBits(N: Integer): Integer;
    function ReadSymbol(CdfP: Pointer; N: Integer): Integer;
    function ReadBool: Integer;
    function ReadLiteral(N: Integer): Integer;
    function ReadNS(N: Integer): Integer;

    (* tile / block syntax *)
    procedure DecodeTile;
    procedure ClearBlockDecodedFlags(R, C, SbSize4: Integer);
    function IsInside(CandR, CandC: Integer): Boolean;
    procedure DecodePartition(R, C, BSize: Integer);
    procedure DecodeBlock(R, C, SubSize: Integer);
    procedure IntraFrameModeInfo;
    procedure IntraSegmentId;
    procedure ReadSegmentId;
    procedure ReadSkip;
    procedure ReadCdef;
    procedure ReadDeltaQIndex;
    procedure ReadDeltaLf;
    function SegFeatureActive(Feature: Integer): Boolean;
    procedure ReadCflAlphas;
    procedure PaletteModeInfo;
    function GetPaletteCache(Plane: Integer; var Cache: array of Integer): Integer;
    procedure FilterIntraModeInfo;
    procedure PaletteTokens;
    procedure GetPaletteColorContext(const ColorMap: array of Byte; Stride, R, C, N: Integer);
    procedure ReadBlockTxSize;
    procedure ReadTxSize(AllowSelect: Boolean);
    procedure ReadVarTxSize(Row, Col, TxSz, Depth: Integer);
    function GetAboveTxWidth(Row, Col: Integer): Integer;
    function GetLeftTxHeight(Row, Col: Integer): Integer;
    procedure ResetBlockContext(Bw4, Bh4: Integer);
    procedure ReadLr(R, C, BSize: Integer);
    procedure ReadLrUnit(Plane, UnitRow, UnitCol: Integer);
    function DecodeSignedSubexpWithRefBool(Low, High, K, R: Integer): Integer;
    function DecodeSubexpBool(NumSyms, K: Integer): Integer;
    (* intrabc *)
    procedure FindMvStack;
    procedure ScanRow(DeltaRow: Integer);
    procedure ScanCol(DeltaCol: Integer);
    procedure ScanPoint(DeltaRow, DeltaCol: Integer);
    procedure AddRefMvCandidate(MvRow, MvCol, Weight: Integer);
    procedure AssignMv;
    function ReadMvComponent(Comp: Integer): Integer;
    (* prediction / residual *)
    function GetPlaneResidualSize(SubSize, Plane: Integer): Integer;
    function GetTxSize(Plane, TxSz: Integer): Integer;
    function GetFilterType(Plane: Integer): Integer;
    procedure ComputePrediction;
    procedure Residual;
    procedure TransformTree(StartX, StartY, W, H: Integer);
    procedure TransformBlock(Plane, BaseX, BaseY, TxSz, X, Y: Integer);
    function Coeffs(Plane, StartX, StartY, TxSz: Integer): Integer;
    procedure TransformType(X4, Y4, TxSz: Integer);
    function GetTxSet(TxSz: Integer): Integer;
    function ComputeTxType(Plane, TxSz, BlockX, BlockY: Integer): Integer;
    procedure ReconstructBlock(Plane, X, Y, TxSz: Integer);
  end;

constructor TAv1Decoder.Create;
begin
  inherited Create;
  SetLength(Quant, 1024);
  Av1ReconInit(Recon);
end;

(* ---------------------------------------------------------------------- *)
(* OBU layer                                                               *)
(* ---------------------------------------------------------------------- *)

procedure TAv1Decoder.Decode(const Data: TBytes; Ofs, Len: Integer);
begin
  FData := Data;
  if (Ofs < 0) or (Len < 0) or (Int64(Ofs) + Len > Length(Data)) then
    Fail('bad buffer range');
  ParseObus(Ofs, Len);
  if not HaveOutput then
    Fail('no shown frame');
end;

procedure TAv1Decoder.ParseObus(Ofs, Len: Integer);
var
  P, EndP, HdrStart, PayStart, PayEnd: Integer;
  Hb: Byte;
  obu_type, obu_extension_flag, obu_has_size_field: Integer;
  ObuSize: Int64;
  B: TBitReader;
  InTemporalLayer, InSpatialLayer: Boolean;
begin
  P := Ofs;
  EndP := Ofs + Len;
  while (P < EndP) and not HaveOutput do
  begin
    HdrStart := P;
    Hb := FData[P];
    Inc(P);
    if (Hb and $80) <> 0 then
      Fail('obu_forbidden_bit set');
    obu_type := (Hb shr 3) and 15;
    obu_extension_flag := (Hb shr 2) and 1;
    obu_has_size_field := (Hb shr 1) and 1;
    TemporalId := 0;
    SpatialId := 0;
    if obu_extension_flag <> 0 then
    begin
      if P >= EndP then
        Fail('truncated OBU header');
      TemporalId := FData[P] shr 5;
      SpatialId := (FData[P] shr 3) and 3;
      Inc(P);
    end;
    if obu_has_size_field <> 0 then
    begin
      if not ReadLeb128(FData, P, EndP, ObuSize) then
        Fail('bad obu_size');
    end
    else
      ObuSize := EndP - P;
    if (ObuSize < 0) or (ObuSize > EndP - P) then
      Fail('obu_size beyond data');
    PayStart := P;
    PayEnd := P + Integer(ObuSize);
    P := PayEnd;
    if (obu_type <> OBU_SEQUENCE_HEADER) and (obu_type <> OBU_TEMPORAL_DELIMITER) and
      SeqValid and (Seq.OperatingPointIdc <> 0) and (obu_extension_flag = 1) then
    begin
      InTemporalLayer := ((Seq.OperatingPointIdc shr TemporalId) and 1) <> 0;
      InSpatialLayer := ((Seq.OperatingPointIdc shr (SpatialId + 8)) and 1) <> 0;
      if not InTemporalLayer or not InSpatialLayer then
        Continue;  (* drop_obu *)
    end;
    case obu_type of
      OBU_SEQUENCE_HEADER:
        begin
          BrInit(B, FData, PayStart, PayEnd - PayStart);
          ParseSequenceHeader(B, Seq);
          SeqValid := True;
        end;
      OBU_TEMPORAL_DELIMITER:
        SeenFrameHeader := False;
      OBU_FRAME_HEADER, OBU_REDUNDANT_FRAME_HEADER, OBU_FRAME:
        begin
          if not SeqValid then
            Fail('frame before sequence header');
          BrInit(B, FData, PayStart, PayEnd - PayStart);
          if SeenFrameHeader then
          begin
            (* frame_header_copy: identical copy, ignore *)
            if obu_type = OBU_FRAME then
              Fail('OBU_FRAME after frame header');
          end
          else
          begin
            FrameHeaderObu(B);
            if (obu_type = OBU_FRAME) and SeenFrameHeader then
            begin
              BrByteAlign(B);
              TileGroupObu(Integer(B.Pos shr 3), PayEnd - Integer(B.Pos shr 3));
            end;
          end;
        end;
      OBU_TILE_GROUP:
        begin
          if not SeenFrameHeader then
            Fail('tile group without frame header');
          TileGroupObu(PayStart, PayEnd - PayStart);
        end;
    else
      ; (* metadata, padding, tile list, reserved: ignored *)
    end;
    if HdrStart = P then
      Break;
  end;
end;

procedure TAv1Decoder.FrameHeaderObu(var B: TBitReader);
begin
  SeenFrameHeader := True;
  UncompressedHeader(B);
  if Fh.show_existing_frame <> 0 then
  begin
    (* decode_frame_wrapup for show_existing_frame: output the saved frame *)
    SeenFrameHeader := False;
    if not Refs[Fh.frame_to_show_map_idx].Valid then
      Fail('show_existing_frame of an empty slot');
    Stats.ShowExisting := True;
    OutputFrame(Refs[Fh.frame_to_show_map_idx].Img, Refs[Fh.frame_to_show_map_idx].Grain);
  end
  else
  begin
    TileNum := 0;
    SetupFrame;
  end;
end;

procedure TAv1Decoder.FrameSize(var B: TBitReader);
begin
  if Fh.frame_size_override_flag <> 0 then
  begin
    Fh.FrameWidth := BrFi(B, Seq.frame_width_bits_minus_1 + 1) + 1;
    Fh.FrameHeight := BrFi(B, Seq.frame_height_bits_minus_1 + 1) + 1;
  end
  else
  begin
    Fh.FrameWidth := Seq.max_frame_width_minus_1 + 1;
    Fh.FrameHeight := Seq.max_frame_height_minus_1 + 1;
  end;
  SuperresParams(B);
  (* compute_image_size *)
  Fh.MiCols := 2 * ((Fh.FrameWidth + 7) shr 3);
  Fh.MiRows := 2 * ((Fh.FrameHeight + 7) shr 3);
end;

procedure TAv1Decoder.SuperresParams(var B: TBitReader);
begin
  if Seq.enable_superres <> 0 then
    Fh.use_superres := BrBit(B)
  else
    Fh.use_superres := 0;
  if Fh.use_superres <> 0 then
    Fh.SuperresDenom := BrFi(B, SUPERRES_DENOM_BITS) + SUPERRES_DENOM_MIN
  else
    Fh.SuperresDenom := SUPERRES_NUM;
  Fh.UpscaledWidth := Fh.FrameWidth;
  Fh.FrameWidth := (Fh.UpscaledWidth * SUPERRES_NUM + (Fh.SuperresDenom div 2)) div Fh.SuperresDenom;
end;

procedure TAv1Decoder.UncompressedHeader(var B: TBitReader);
const
  allFrames = (1 shl NUM_REF_FRAMES) - 1;
var
  idLen, I, OpNum, OpPtIdc, N, SegmentId, QIndex: Integer;
  render_and_frame_size_different: Integer;
begin
  FillChar(Fh, SizeOf(Fh), 0);
  idLen := 0;
  if Seq.frame_id_numbers_present_flag <> 0 then
    idLen := Seq.additional_frame_id_length_minus_1 + Seq.delta_frame_id_length_minus_2 + 3;
  if Seq.reduced_still_picture_header <> 0 then
  begin
    Fh.show_existing_frame := 0;
    Fh.frame_type := KEY_FRAME;
    Fh.FrameIsIntra := 1;
    Fh.show_frame := 1;
    Fh.showable_frame := 0;
  end
  else
  begin
    Fh.show_existing_frame := BrBit(B);
    if Fh.show_existing_frame = 1 then
    begin
      Fh.frame_to_show_map_idx := BrFi(B, 3);
      if (Seq.decoder_model_info_present_flag <> 0) and (Seq.equal_picture_interval = 0) then
        BrF(B, Seq.frame_presentation_time_length_minus_1 + 1);
      Fh.refresh_frame_flags := 0;
      if Seq.frame_id_numbers_present_flag <> 0 then
        BrF(B, idLen);
      Fh.frame_type := RefFrameType[Fh.frame_to_show_map_idx];
      Exit;
    end;
    Fh.frame_type := BrFi(B, 2);
    if (Fh.frame_type = INTRA_ONLY_FRAME) or (Fh.frame_type = KEY_FRAME) then
      Fh.FrameIsIntra := 1
    else
      Fh.FrameIsIntra := 0;
    Fh.show_frame := BrBit(B);
    if (Fh.show_frame <> 0) and (Seq.decoder_model_info_present_flag <> 0) and
      (Seq.equal_picture_interval = 0) then
      BrF(B, Seq.frame_presentation_time_length_minus_1 + 1);
    if Fh.show_frame <> 0 then
      Fh.showable_frame := Ord(Fh.frame_type <> KEY_FRAME)
    else
      Fh.showable_frame := BrBit(B);
    if (Fh.frame_type = SWITCH_FRAME) or ((Fh.frame_type = KEY_FRAME) and (Fh.show_frame <> 0)) then
      Fh.error_resilient_mode := 1
    else
      Fh.error_resilient_mode := BrBit(B);
  end;
  if Fh.FrameIsIntra = 0 then
    Fail('inter frames are not supported');
  if (Fh.frame_type = KEY_FRAME) and (Fh.show_frame <> 0) then
    for I := 0 to NUM_REF_FRAMES - 1 do
    begin
      RefValid[I] := 0;
      RefOrderHint[I] := 0;
    end;
  Fh.disable_cdf_update := BrBit(B);
  if Seq.seq_force_screen_content_tools = SELECT_SCREEN_CONTENT_TOOLS then
    Fh.allow_screen_content_tools := BrBit(B)
  else
    Fh.allow_screen_content_tools := Seq.seq_force_screen_content_tools;
  if Fh.allow_screen_content_tools <> 0 then
  begin
    if Seq.seq_force_integer_mv = SELECT_INTEGER_MV then
      Fh.force_integer_mv := BrBit(B)
    else
      Fh.force_integer_mv := Seq.seq_force_integer_mv;
  end
  else
    Fh.force_integer_mv := 0;
  if Fh.FrameIsIntra <> 0 then
    Fh.force_integer_mv := 1;
  if Seq.frame_id_numbers_present_flag <> 0 then
    BrF(B, idLen); (* current_frame_id *)
  if Fh.frame_type = SWITCH_FRAME then
    Fh.frame_size_override_flag := 1
  else if Seq.reduced_still_picture_header <> 0 then
    Fh.frame_size_override_flag := 0
  else
    Fh.frame_size_override_flag := BrBit(B);
  Fh.order_hint := BrFi(B, Seq.OrderHintBits);
  Fh.primary_ref_frame := PRIMARY_REF_NONE;  (* FrameIsIntra *)
  if Seq.decoder_model_info_present_flag <> 0 then
  begin
    if BrBit(B) <> 0 then (* buffer_removal_time_present_flag *)
      for OpNum := 0 to Seq.operating_points_cnt_minus_1 do
        if Seq.decoder_model_present_for_this_op[OpNum] <> 0 then
        begin
          OpPtIdc := Seq.operating_point_idc[OpNum];
          if (OpPtIdc = 0) or ((((OpPtIdc shr TemporalId) and 1) <> 0) and
            (((OpPtIdc shr (SpatialId + 8)) and 1) <> 0)) then
          begin
            N := Seq.buffer_removal_time_length_minus_1 + 1;
            BrF(B, N);
          end;
        end;
  end;
  Fh.allow_high_precision_mv := 0;
  Fh.allow_intrabc := 0;
  if (Fh.frame_type = SWITCH_FRAME) or ((Fh.frame_type = KEY_FRAME) and (Fh.show_frame <> 0)) then
    Fh.refresh_frame_flags := allFrames
  else
    Fh.refresh_frame_flags := BrFi(B, 8);
  if (Fh.FrameIsIntra = 0) or (Fh.refresh_frame_flags <> allFrames) then
    if (Fh.error_resilient_mode <> 0) and (Seq.enable_order_hint <> 0) then
      for I := 0 to NUM_REF_FRAMES - 1 do
      begin
        N := BrFi(B, Seq.OrderHintBits); (* ref_order_hint[ i ] *)
        if N <> RefOrderHint[I] then
          RefValid[I] := 0;
      end;
  (* FrameIsIntra *)
  FrameSize(B);
  (* render_size *)
  render_and_frame_size_different := BrBit(B);
  if render_and_frame_size_different = 1 then
  begin
    Fh.RenderWidth := BrFi(B, 16) + 1;
    Fh.RenderHeight := BrFi(B, 16) + 1;
  end
  else
  begin
    Fh.RenderWidth := Fh.UpscaledWidth;
    Fh.RenderHeight := Fh.FrameHeight;
  end;
  if (Fh.UpscaledWidth > MAX_DIM) or (Fh.FrameHeight > MAX_DIM) or
    (Int64(Fh.UpscaledWidth) * Fh.FrameHeight > MAX_AREA) then
    Fail('frame too large');
  if (Fh.allow_screen_content_tools <> 0) and (Fh.UpscaledWidth = Fh.FrameWidth) then
    Fh.allow_intrabc := BrBit(B);
  if (Seq.reduced_still_picture_header <> 0) or (Fh.disable_cdf_update <> 0) then
    Fh.disable_frame_end_update_cdf := 1
  else
    Fh.disable_frame_end_update_cdf := BrBit(B);
  (* primary_ref_frame == PRIMARY_REF_NONE: init_non_coeff_cdfs, setup_past_independence *)
  Fh.loop_filter_delta_enabled := 1;
  Fh.loop_filter_ref_deltas[INTRA_FRAME] := 1;
  Fh.loop_filter_ref_deltas[LAST_FRAME] := 0;
  Fh.loop_filter_ref_deltas[LAST2_FRAME] := 0;
  Fh.loop_filter_ref_deltas[LAST3_FRAME] := 0;
  Fh.loop_filter_ref_deltas[BWDREF_FRAME] := 0;
  Fh.loop_filter_ref_deltas[GOLDEN_FRAME] := -1;
  Fh.loop_filter_ref_deltas[ALTREF_FRAME] := -1;
  Fh.loop_filter_ref_deltas[ALTREF2_FRAME] := -1;
  Fh.loop_filter_mode_deltas[0] := 0;
  Fh.loop_filter_mode_deltas[1] := 0;
  TileInfo(B);
  QuantizationParams(B);
  SegmentationParams(B);
  (* delta_q_params *)
  Fh.delta_q_res := 0;
  Fh.delta_q_present := 0;
  if Fh.base_q_idx > 0 then
    Fh.delta_q_present := BrBit(B);
  if Fh.delta_q_present <> 0 then
    Fh.delta_q_res := BrFi(B, 2);
  (* delta_lf_params *)
  Fh.delta_lf_present := 0;
  Fh.delta_lf_res := 0;
  Fh.delta_lf_multi := 0;
  if Fh.delta_q_present <> 0 then
  begin
    if Fh.allow_intrabc = 0 then
      Fh.delta_lf_present := BrBit(B);
    if Fh.delta_lf_present <> 0 then
    begin
      Fh.delta_lf_res := BrFi(B, 2);
      Fh.delta_lf_multi := BrBit(B);
    end;
  end;
  Fh.CodedLossless := 1;
  for SegmentId := 0 to MAX_SEGMENTS - 1 do
  begin
    QIndex := GetQIndex(True, SegmentId);
    Fh.LosslessArray[SegmentId] := Ord((QIndex = 0) and (Fh.DeltaQYDc = 0) and
      (Fh.DeltaQUAc = 0) and (Fh.DeltaQUDc = 0) and (Fh.DeltaQVAc = 0) and (Fh.DeltaQVDc = 0));
    if Fh.LosslessArray[SegmentId] = 0 then
      Fh.CodedLossless := 0;
    if Fh.using_qmatrix <> 0 then
    begin
      if Fh.LosslessArray[SegmentId] <> 0 then
      begin
        Fh.SegQMLevel[0][SegmentId] := 15;
        Fh.SegQMLevel[1][SegmentId] := 15;
        Fh.SegQMLevel[2][SegmentId] := 15;
      end
      else
      begin
        Fh.SegQMLevel[0][SegmentId] := Fh.qm_y;
        Fh.SegQMLevel[1][SegmentId] := Fh.qm_u;
        Fh.SegQMLevel[2][SegmentId] := Fh.qm_v;
      end;
    end
    else
    begin
      Fh.SegQMLevel[0][SegmentId] := 15;
      Fh.SegQMLevel[1][SegmentId] := 15;
      Fh.SegQMLevel[2][SegmentId] := 15;
    end;
  end;
  Fh.AllLossless := Ord((Fh.CodedLossless <> 0) and (Fh.FrameWidth = Fh.UpscaledWidth));
  LoopFilterParams(B);
  CdefParams(B);
  LrParams(B);
  (* read_tx_mode *)
  if Fh.CodedLossless = 1 then
    Fh.TxMode := ONLY_4X4
  else if BrBit(B) <> 0 then
    Fh.TxMode := TX_MODE_SELECT
  else
    Fh.TxMode := TX_MODE_LARGEST;
  (* frame_reference_mode, skip_mode_params: nothing for intra frames;
     allow_warped_motion = 0 *)
  Fh.reduced_tx_set := BrBit(B);
  (* global_motion_params: nothing for intra frames *)
  FilmGrainParams(B);
end;

procedure TAv1Decoder.TileInfo(var B: TBitReader);
var
  sbCols, sbRows, sbShift, sbSize, maxTileWidthSb, maxTileAreaSb: Integer;
  minLog2TileCols, maxLog2TileCols, maxLog2TileRows, minLog2Tiles, minLog2TileRows: Integer;
  tileWidthSb, tileHeightSb, I, startSb, widestTileSb, maxWidth, sizeSb, maxTileHeightSb,
  maxHeight: Integer;
begin
  if Seq.use_128x128_superblock <> 0 then
  begin
    sbCols := (Fh.MiCols + 31) shr 5;
    sbRows := (Fh.MiRows + 31) shr 5;
    sbShift := 5;
  end
  else
  begin
    sbCols := (Fh.MiCols + 15) shr 4;
    sbRows := (Fh.MiRows + 15) shr 4;
    sbShift := 4;
  end;
  sbSize := sbShift + 2;
  maxTileWidthSb := MAX_TILE_WIDTH shr sbSize;
  maxTileAreaSb := MAX_TILE_AREA shr (2 * sbSize);
  minLog2TileCols := TileLog2(maxTileWidthSb, sbCols);
  maxLog2TileCols := TileLog2(1, IMin(sbCols, MAX_TILE_COLS));
  maxLog2TileRows := TileLog2(1, IMin(sbRows, MAX_TILE_ROWS));
  minLog2Tiles := IMax(minLog2TileCols, TileLog2(maxTileAreaSb, sbRows * sbCols));
  if BrBit(B) <> 0 then (* uniform_tile_spacing_flag *)
  begin
    Fh.TileColsLog2 := minLog2TileCols;
    while Fh.TileColsLog2 < maxLog2TileCols do
    begin
      if BrBit(B) = 1 then
        Inc(Fh.TileColsLog2)
      else
        Break;
    end;
    tileWidthSb := (sbCols + (1 shl Fh.TileColsLog2) - 1) shr Fh.TileColsLog2;
    I := 0;
    startSb := 0;
    while startSb < sbCols do
    begin
      if I > MAX_TILE_COLS then
        Fail('too many tile columns');
      Fh.MiColStarts[I] := startSb shl sbShift;
      Inc(I);
      Inc(startSb, tileWidthSb);
    end;
    Fh.MiColStarts[I] := Fh.MiCols;
    Fh.TileCols := I;
    minLog2TileRows := IMax(minLog2Tiles - Fh.TileColsLog2, 0);
    Fh.TileRowsLog2 := minLog2TileRows;
    while Fh.TileRowsLog2 < maxLog2TileRows do
    begin
      if BrBit(B) = 1 then
        Inc(Fh.TileRowsLog2)
      else
        Break;
    end;
    tileHeightSb := (sbRows + (1 shl Fh.TileRowsLog2) - 1) shr Fh.TileRowsLog2;
    I := 0;
    startSb := 0;
    while startSb < sbRows do
    begin
      if I > MAX_TILE_ROWS then
        Fail('too many tile rows');
      Fh.MiRowStarts[I] := startSb shl sbShift;
      Inc(I);
      Inc(startSb, tileHeightSb);
    end;
    Fh.MiRowStarts[I] := Fh.MiRows;
    Fh.TileRows := I;
  end
  else
  begin
    widestTileSb := 0;
    startSb := 0;
    I := 0;
    while startSb < sbCols do
    begin
      if I >= MAX_TILE_COLS then
        Fail('too many tile columns');
      Fh.MiColStarts[I] := startSb shl sbShift;
      maxWidth := IMin(sbCols - startSb, maxTileWidthSb);
      sizeSb := BrNs(B, maxWidth) + 1;
      widestTileSb := IMax(sizeSb, widestTileSb);
      Inc(startSb, sizeSb);
      Inc(I);
    end;
    Fh.MiColStarts[I] := Fh.MiCols;
    Fh.TileCols := I;
    Fh.TileColsLog2 := TileLog2(1, Fh.TileCols);
    if minLog2Tiles > 0 then
      maxTileAreaSb := (sbRows * sbCols) shr (minLog2Tiles + 1)
    else
      maxTileAreaSb := sbRows * sbCols;
    maxTileHeightSb := IMax(maxTileAreaSb div widestTileSb, 1);
    startSb := 0;
    I := 0;
    while startSb < sbRows do
    begin
      if I >= MAX_TILE_ROWS then
        Fail('too many tile rows');
      Fh.MiRowStarts[I] := startSb shl sbShift;
      maxHeight := IMin(sbRows - startSb, maxTileHeightSb);
      sizeSb := BrNs(B, maxHeight) + 1;
      Inc(startSb, sizeSb);
      Inc(I);
    end;
    Fh.MiRowStarts[I] := Fh.MiRows;
    Fh.TileRows := I;
    Fh.TileRowsLog2 := TileLog2(1, Fh.TileRows);
  end;
  if (Fh.TileCols > MAX_TILE_COLS) or (Fh.TileRows > MAX_TILE_ROWS) then
    Fail('too many tiles');
  if (Fh.TileColsLog2 > 0) or (Fh.TileRowsLog2 > 0) then
  begin
    Fh.context_update_tile_id := BrFi(B, Fh.TileRowsLog2 + Fh.TileColsLog2);
    Fh.TileSizeBytes := BrFi(B, 2) + 1;
  end
  else
    Fh.context_update_tile_id := 0;
end;

procedure TAv1Decoder.QuantizationParams(var B: TBitReader);

  function ReadDeltaQ: Integer;
  begin
    if BrBit(B) <> 0 then
      ReadDeltaQ := BrSu(B, 7)
    else
      ReadDeltaQ := 0;
  end;

var
  diff_uv_delta: Integer;
begin
  Fh.base_q_idx := BrFi(B, 8);
  Fh.DeltaQYDc := ReadDeltaQ;
  if Seq.NumPlanes > 1 then
  begin
    if Seq.separate_uv_delta_q <> 0 then
      diff_uv_delta := BrBit(B)
    else
      diff_uv_delta := 0;
    Fh.DeltaQUDc := ReadDeltaQ;
    Fh.DeltaQUAc := ReadDeltaQ;
    if diff_uv_delta <> 0 then
    begin
      Fh.DeltaQVDc := ReadDeltaQ;
      Fh.DeltaQVAc := ReadDeltaQ;
    end
    else
    begin
      Fh.DeltaQVDc := Fh.DeltaQUDc;
      Fh.DeltaQVAc := Fh.DeltaQUAc;
    end;
  end
  else
  begin
    Fh.DeltaQUDc := 0;
    Fh.DeltaQUAc := 0;
    Fh.DeltaQVDc := 0;
    Fh.DeltaQVAc := 0;
  end;
  Fh.using_qmatrix := BrBit(B);
  if Fh.using_qmatrix <> 0 then
  begin
    Fh.qm_y := BrFi(B, 4);
    Fh.qm_u := BrFi(B, 4);
    if Seq.separate_uv_delta_q = 0 then
      Fh.qm_v := Fh.qm_u
    else
      Fh.qm_v := BrFi(B, 4);
  end;
end;

procedure TAv1Decoder.SegmentationParams(var B: TBitReader);
var
  I, J, feature_enabled, clippedValue, bitsToRead, limit, feature_value: Integer;
begin
  Fh.segmentation_enabled := BrBit(B);
  if Fh.segmentation_enabled = 1 then
  begin
    (* primary_ref_frame == PRIMARY_REF_NONE *)
    Fh.segmentation_update_map := 1;
    Fh.segmentation_temporal_update := 0;
    Fh.segmentation_update_data := 1;
    for I := 0 to MAX_SEGMENTS - 1 do
      for J := 0 to SEG_LVL_MAX - 1 do
      begin
        feature_enabled := BrBit(B);
        Fh.FeatureEnabled[I][J] := feature_enabled;
        clippedValue := 0;
        if feature_enabled = 1 then
        begin
          bitsToRead := Segmentation_Feature_Bits[J];
          limit := Segmentation_Feature_Max[J];
          if Segmentation_Feature_Signed[J] = 1 then
          begin
            feature_value := BrSu(B, 1 + bitsToRead);
            clippedValue := Clip3(-limit, limit, feature_value);
          end
          else
          begin
            feature_value := BrFi(B, bitsToRead);
            clippedValue := Clip3(0, limit, feature_value);
          end;
        end;
        Fh.FeatureData[I][J] := clippedValue;
      end;
  end
  else
    for I := 0 to MAX_SEGMENTS - 1 do
      for J := 0 to SEG_LVL_MAX - 1 do
      begin
        Fh.FeatureEnabled[I][J] := 0;
        Fh.FeatureData[I][J] := 0;
      end;
  Fh.SegIdPreSkip := 0;
  Fh.LastActiveSegId := 0;
  for I := 0 to MAX_SEGMENTS - 1 do
    for J := 0 to SEG_LVL_MAX - 1 do
      if Fh.FeatureEnabled[I][J] <> 0 then
      begin
        Fh.LastActiveSegId := I;
        if J >= SEG_LVL_REF_FRAME then
          Fh.SegIdPreSkip := 1;
      end;
end;

procedure TAv1Decoder.LoopFilterParams(var B: TBitReader);
var
  I: Integer;
begin
  if (Fh.CodedLossless <> 0) or (Fh.allow_intrabc <> 0) then
  begin
    Fh.loop_filter_level[0] := 0;
    Fh.loop_filter_level[1] := 0;
    Fh.loop_filter_ref_deltas[INTRA_FRAME] := 1;
    Fh.loop_filter_ref_deltas[LAST_FRAME] := 0;
    Fh.loop_filter_ref_deltas[LAST2_FRAME] := 0;
    Fh.loop_filter_ref_deltas[LAST3_FRAME] := 0;
    Fh.loop_filter_ref_deltas[BWDREF_FRAME] := 0;
    Fh.loop_filter_ref_deltas[GOLDEN_FRAME] := -1;
    Fh.loop_filter_ref_deltas[ALTREF_FRAME] := -1;
    Fh.loop_filter_ref_deltas[ALTREF2_FRAME] := -1;
    Fh.loop_filter_mode_deltas[0] := 0;
    Fh.loop_filter_mode_deltas[1] := 0;
    Exit;
  end;
  Fh.loop_filter_level[0] := BrFi(B, 6);
  Fh.loop_filter_level[1] := BrFi(B, 6);
  if Seq.NumPlanes > 1 then
    if (Fh.loop_filter_level[0] <> 0) or (Fh.loop_filter_level[1] <> 0) then
    begin
      Fh.loop_filter_level[2] := BrFi(B, 6);
      Fh.loop_filter_level[3] := BrFi(B, 6);
    end;
  Fh.loop_filter_sharpness := BrFi(B, 3);
  Fh.loop_filter_delta_enabled := BrBit(B);
  if Fh.loop_filter_delta_enabled = 1 then
    if BrBit(B) = 1 then (* loop_filter_delta_update *)
    begin
      for I := 0 to TOTAL_REFS_PER_FRAME - 1 do
        if BrBit(B) = 1 then
          Fh.loop_filter_ref_deltas[I] := BrSu(B, 7);
      for I := 0 to 1 do
        if BrBit(B) = 1 then
          Fh.loop_filter_mode_deltas[I] := BrSu(B, 7);
    end;
end;

procedure TAv1Decoder.CdefParams(var B: TBitReader);
var
  I: Integer;
begin
  if (Fh.CodedLossless <> 0) or (Fh.allow_intrabc <> 0) or (Seq.enable_cdef = 0) then
  begin
    Fh.cdef_bits := 0;
    Fh.cdef_y_pri_strength[0] := 0;
    Fh.cdef_y_sec_strength[0] := 0;
    Fh.cdef_uv_pri_strength[0] := 0;
    Fh.cdef_uv_sec_strength[0] := 0;
    Fh.CdefDamping := 3;
    Exit;
  end;
  Fh.CdefDamping := BrFi(B, 2) + 3;
  Fh.cdef_bits := BrFi(B, 2);
  for I := 0 to (1 shl Fh.cdef_bits) - 1 do
  begin
    Fh.cdef_y_pri_strength[I] := BrFi(B, 4);
    Fh.cdef_y_sec_strength[I] := BrFi(B, 2);
    if Fh.cdef_y_sec_strength[I] = 3 then
      Inc(Fh.cdef_y_sec_strength[I]);
    if Seq.NumPlanes > 1 then
    begin
      Fh.cdef_uv_pri_strength[I] := BrFi(B, 4);
      Fh.cdef_uv_sec_strength[I] := BrFi(B, 2);
      if Fh.cdef_uv_sec_strength[I] = 3 then
        Inc(Fh.cdef_uv_sec_strength[I]);
    end;
  end;
end;

procedure TAv1Decoder.LrParams(var B: TBitReader);
var
  I, lr_type, usesChromaLr, lr_unit_shift, lr_uv_shift: Integer;
begin
  if (Fh.AllLossless <> 0) or (Fh.allow_intrabc <> 0) or (Seq.enable_restoration = 0) then
  begin
    Fh.FrameRestorationType[0] := RESTORE_NONE;
    Fh.FrameRestorationType[1] := RESTORE_NONE;
    Fh.FrameRestorationType[2] := RESTORE_NONE;
    Fh.UsesLr := 0;
    Exit;
  end;
  Fh.UsesLr := 0;
  usesChromaLr := 0;
  for I := 0 to Seq.NumPlanes - 1 do
  begin
    lr_type := BrFi(B, 2);
    Fh.FrameRestorationType[I] := Remap_Lr_Type[lr_type];
    if Fh.FrameRestorationType[I] <> RESTORE_NONE then
    begin
      Fh.UsesLr := 1;
      if I > 0 then
        usesChromaLr := 1;
    end;
  end;
  if Fh.UsesLr <> 0 then
  begin
    if Seq.use_128x128_superblock <> 0 then
    begin
      lr_unit_shift := BrBit(B);
      Inc(lr_unit_shift);
    end
    else
    begin
      lr_unit_shift := BrBit(B);
      if lr_unit_shift <> 0 then
        Inc(lr_unit_shift, BrBit(B));
    end;
    Fh.LoopRestorationSize[0] := RESTORATION_TILESIZE_MAX shr (2 - lr_unit_shift);
    if (Seq.subsampling_x <> 0) and (Seq.subsampling_y <> 0) and (usesChromaLr <> 0) then
      lr_uv_shift := BrBit(B)
    else
      lr_uv_shift := 0;
    Fh.LoopRestorationSize[1] := Fh.LoopRestorationSize[0] shr lr_uv_shift;
    Fh.LoopRestorationSize[2] := Fh.LoopRestorationSize[0] shr lr_uv_shift;
  end;
end;

procedure TAv1Decoder.FilmGrainParams(var B: TBitReader);
var
  G: TAv1FilmGrainParams;
  I, numPosLuma, numPosChroma: Integer;
begin
  FillChar(G, SizeOf(G), 0);
  Fh.FilmGrain := G;
  if (Seq.film_grain_params_present = 0) or ((Fh.show_frame = 0) and (Fh.showable_frame = 0)) then
    Exit;  (* reset_grain_params *)
  G.ApplyGrain := BrBit(B) <> 0;
  if not G.ApplyGrain then
    Exit;
  G.GrainSeed := BrFi(B, 16);
  (* frame_type != INTER_FRAME: update_grain = 1 *)
  G.NumYPoints := BrFi(B, 4);
  if G.NumYPoints > 14 then
    Fail('num_y_points > 14');
  for I := 0 to G.NumYPoints - 1 do
  begin
    G.PointYValue[I] := BrFi(B, 8);
    G.PointYScaling[I] := BrFi(B, 8);
  end;
  if Seq.mono_chrome <> 0 then
    G.ChromaScalingFromLuma := False
  else
    G.ChromaScalingFromLuma := BrBit(B) <> 0;
  if (Seq.mono_chrome <> 0) or G.ChromaScalingFromLuma or
    ((Seq.subsampling_x = 1) and (Seq.subsampling_y = 1) and (G.NumYPoints = 0)) then
  begin
    G.NumCbPoints := 0;
    G.NumCrPoints := 0;
  end
  else
  begin
    G.NumCbPoints := BrFi(B, 4);
    if G.NumCbPoints > 10 then
      Fail('num_cb_points > 10');
    for I := 0 to G.NumCbPoints - 1 do
    begin
      G.PointCbValue[I] := BrFi(B, 8);
      G.PointCbScaling[I] := BrFi(B, 8);
    end;
    G.NumCrPoints := BrFi(B, 4);
    if G.NumCrPoints > 10 then
      Fail('num_cr_points > 10');
    for I := 0 to G.NumCrPoints - 1 do
    begin
      G.PointCrValue[I] := BrFi(B, 8);
      G.PointCrScaling[I] := BrFi(B, 8);
    end;
  end;
  G.GrainScalingMinus8 := BrFi(B, 2);
  G.ArCoeffLag := BrFi(B, 2);
  numPosLuma := 2 * G.ArCoeffLag * (G.ArCoeffLag + 1);
  if G.NumYPoints <> 0 then
  begin
    numPosChroma := numPosLuma + 1;
    for I := 0 to numPosLuma - 1 do
      G.ArCoeffsYPlus128[I] := BrFi(B, 8);
  end
  else
    numPosChroma := numPosLuma;
  if G.ChromaScalingFromLuma or (G.NumCbPoints <> 0) then
    for I := 0 to numPosChroma - 1 do
      G.ArCoeffsCbPlus128[I] := BrFi(B, 8);
  if G.ChromaScalingFromLuma or (G.NumCrPoints <> 0) then
    for I := 0 to numPosChroma - 1 do
      G.ArCoeffsCrPlus128[I] := BrFi(B, 8);
  G.ArCoeffShiftMinus6 := BrFi(B, 2);
  G.GrainScaleShift := BrFi(B, 2);
  if G.NumCbPoints <> 0 then
  begin
    G.CbMult := BrFi(B, 8);
    G.CbLumaMult := BrFi(B, 8);
    G.CbOffset := BrFi(B, 9);
  end;
  if G.NumCrPoints <> 0 then
  begin
    G.CrMult := BrFi(B, 8);
    G.CrLumaMult := BrFi(B, 8);
    G.CrOffset := BrFi(B, 9);
  end;
  G.OverlapFlag := BrBit(B) <> 0;
  G.ClipToRestrictedRange := BrBit(B) <> 0;
  Fh.FilmGrain := G;
end;

function TAv1Decoder.GetQIndex(IgnoreDeltaQ: Boolean; SegmentId: Integer): Integer;
var
  Data, QIndex: Integer;
begin
  if (Fh.segmentation_enabled <> 0) and (Fh.FeatureEnabled[SegmentId][SEG_LVL_ALT_Q] <> 0) then
  begin
    Data := Fh.FeatureData[SegmentId][SEG_LVL_ALT_Q];
    QIndex := Fh.base_q_idx + Data;
    if not IgnoreDeltaQ and (Fh.delta_q_present = 1) then
      QIndex := CurrentQIndex + Data;
    Result := Clip3(0, 255, QIndex);
  end
  else if not IgnoreDeltaQ and (Fh.delta_q_present = 1) then
    Result := CurrentQIndex
  else
    Result := Fh.base_q_idx;
end;

(* Allocates the frame state after the frame header. *)
procedure TAv1Decoder.SetupFrame;
var
  I, N, AllocW, AllocH, P: Integer;
begin
  NumPlanes := Seq.NumPlanes;
  SubX := Seq.subsampling_x;
  SubY := Seq.subsampling_y;
  BitDepth := Seq.BitDepth;
  MiRows := Fh.MiRows;
  MiCols := Fh.MiCols;
  Stats.FrameWidth := Fh.FrameWidth;
  Stats.FrameHeight := Fh.FrameHeight;
  Stats.UpscaledWidth := Fh.UpscaledWidth;
  Stats.FrameType := Fh.frame_type;
  Stats.TileCols := Fh.TileCols;
  Stats.TileRows := Fh.TileRows;
  Stats.BaseQIdx := Fh.base_q_idx;
  Stats.AllowIntrabc := Fh.allow_intrabc <> 0;
  Stats.AllowScreenContent := Fh.allow_screen_content_tools <> 0;
  Stats.UsingQmatrix := Fh.using_qmatrix <> 0;
  Stats.UseSuperres := Fh.use_superres <> 0;
  Stats.ApplyGrain := Fh.FilmGrain.ApplyGrain;
  Stats.SegmentationEnabled := Fh.segmentation_enabled <> 0;
  Stats.DeltaQPresent := Fh.delta_q_present <> 0;
  Stats.DeltaLfPresent := Fh.delta_lf_present <> 0;
  Stats.LoopFilter := (Fh.loop_filter_level[0] <> 0) or (Fh.loop_filter_level[1] <> 0);
  Stats.Cdef := (Seq.enable_cdef <> 0) and (Fh.CodedLossless = 0) and (Fh.allow_intrabc = 0) and
    ((Fh.cdef_bits > 0) or (Fh.cdef_y_pri_strength[0] <> 0) or (Fh.cdef_y_sec_strength[0] <> 0) or
    (Fh.cdef_uv_pri_strength[0] <> 0) or (Fh.cdef_uv_sec_strength[0] <> 0));
  Stats.LoopRestoration := Fh.UsesLr <> 0;

  (* post filter parameters *)
  Finalize(Post);
  FillChar(Post, SizeOf(Post), 0);
  Post.BitDepth := BitDepth;
  Post.Mono := Seq.mono_chrome <> 0;
  Post.SubX := SubX;
  Post.SubY := SubY;
  Post.MatrixCoefficients := Seq.matrix_coefficients;
  Post.FrameWidth := Fh.FrameWidth;
  Post.FrameHeight := Fh.FrameHeight;
  Post.UpscaledWidth := Fh.UpscaledWidth;
  Post.MiRows := MiRows;
  Post.MiCols := MiCols;
  Post.UseSuperres := Fh.use_superres <> 0;
  Post.SuperresDenom := Fh.SuperresDenom;
  for I := 0 to 2 do
  begin
    Post.FrameRestorationType[I] := Fh.FrameRestorationType[I];
    Post.LoopRestorationSize[I] := Fh.LoopRestorationSize[I];
  end;
  Av1PostAlloc(Post);
  for I := 0 to 3 do
    Post.LoopFilterLevel[I] := Fh.loop_filter_level[I];
  Post.LoopFilterSharpness := Fh.loop_filter_sharpness;
  Post.LoopFilterDeltaEnabled := Fh.loop_filter_delta_enabled <> 0;
  for I := 0 to 7 do
    Post.LoopFilterRefDeltas[I] := Fh.loop_filter_ref_deltas[I];
  Post.LoopFilterModeDeltas[0] := Fh.loop_filter_mode_deltas[0];
  Post.LoopFilterModeDeltas[1] := Fh.loop_filter_mode_deltas[1];
  Post.DeltaLfPresent := Fh.delta_lf_present <> 0;
  Post.DeltaLfMulti := Fh.delta_lf_multi <> 0;
  Post.SegmentationEnabled := Fh.segmentation_enabled <> 0;
  for I := 0 to 7 do
    for N := 0 to 7 do
    begin
      Post.FeatureEnabled[I][N] := Fh.FeatureEnabled[I][N] <> 0;
      Post.FeatureData[I][N] := Fh.FeatureData[I][N];
    end;
  Post.CdefDamping := Fh.CdefDamping;
  Post.CdefBits := Fh.cdef_bits;
  for I := 0 to 7 do
  begin
    Post.CdefYPriStrength[I] := Fh.cdef_y_pri_strength[I];
    Post.CdefYSecStrength[I] := Fh.cdef_y_sec_strength[I];
    Post.CdefUvPriStrength[I] := Fh.cdef_uv_pri_strength[I];
    Post.CdefUvSecStrength[I] := Fh.cdef_uv_sec_strength[I];
  end;
  Post.FilmGrain := Fh.FilmGrain;

  (* per-4x4 arrays owned here *)
  N := MiRows * MiCols;
  SetLength(UVModes, 0);
  SetLength(UVModes, N);
  SetLength(IsInters, 0);
  SetLength(IsInters, N);
  SetLength(InterTxSizes, 0);
  SetLength(InterTxSizes, N);
  SetLength(TxTypes, 0);
  SetLength(TxTypes, N);
  SetLength(Written, 0);
  SetLength(Written, N);
  for P := 0 to 1 do
  begin
    SetLength(PaletteSizes[P], 0);
    SetLength(PaletteColors[P], 0);
    if Fh.allow_screen_content_tools <> 0 then
    begin
      SetLength(PaletteSizes[P], N);
      SetLength(PaletteColors[P], N * 8);
    end;
  end;
  SetLength(MvRows, 0);
  SetLength(MvCols, 0);
  if Fh.allow_intrabc <> 0 then
  begin
    SetLength(MvRows, N);
    SetLength(MvCols, N);
  end;
  CtxStrideA := MiCols + 64;
  CtxStrideL := MiRows + 64;
  for P := 0 to 2 do
  begin
    SetLength(AboveLevelContext[P], CtxStrideA);
    SetLength(AboveDcContext[P], CtxStrideA);
    SetLength(LeftLevelContext[P], CtxStrideL);
    SetLength(LeftDcContext[P], CtxStrideL);
  end;

  (* CurrFrame, padded to whole 128x128 superblocks plus a margin *)
  AllocW := ((MiCols * MI_SIZE + 127) and not 127) + 64;
  AllocH := ((MiRows * MI_SIZE + 127) and not 127) + 64;
  if not FOpts.ParseOnly then
  begin
    Av1InitImage(Cur, AllocW, AllocH, BitDepth, Seq.mono_chrome <> 0, SubX, SubY);
    if Seq.mono_chrome = 0 then
      for P := 1 to 2 do
        Av1InitPlane(Cur.Planes[P], AllocW shr SubX, AllocH shr SubY);
  end;
  Cur.Width := AllocW;
  Cur.Height := AllocH;
  Cur.BitDepth := BitDepth;
  Cur.Mono := Seq.mono_chrome <> 0;
  Cur.SubX := SubX;
  Cur.SubY := SubY;
end;

procedure TAv1Decoder.TileGroupObu(PayOfs, Sz: Integer);
var
  B: TBitReader;
  NumTiles, tg_start, tg_end, tileBits, tileRow, tileCol, tileSize, P, I: Integer;
  tile_start_and_end_present_flag: Integer;
  HdrBytes: Integer;
  V: Int64;
begin
  BrInit(B, FData, PayOfs, Sz);
  NumTiles := Fh.TileCols * Fh.TileRows;
  tile_start_and_end_present_flag := 0;
  if NumTiles > 1 then
    tile_start_and_end_present_flag := BrBit(B);
  if (NumTiles = 1) or (tile_start_and_end_present_flag = 0) then
  begin
    tg_start := 0;
    tg_end := NumTiles - 1;
  end
  else
  begin
    tileBits := Fh.TileColsLog2 + Fh.TileRowsLog2;
    tg_start := BrFi(B, tileBits);
    tg_end := BrFi(B, tileBits);
  end;
  BrByteAlign(B);
  HdrBytes := Integer(B.Pos shr 3) - PayOfs;
  P := PayOfs + HdrBytes;
  Dec(Sz, HdrBytes);
  if (tg_start <> TileNum) or (tg_end < tg_start) or (tg_end >= NumTiles) then
    Fail('bad tile group range');
  TileNum := tg_start;
  while TileNum <= tg_end do
  begin
    tileRow := TileNum div Fh.TileCols;
    tileCol := TileNum mod Fh.TileCols;
    if TileNum = tg_end then
      tileSize := Sz
    else
    begin
      if Sz < Fh.TileSizeBytes then
        Fail('truncated tile size');
      V := 0;
      for I := 0 to Fh.TileSizeBytes - 1 do
        V := V or (Int64(FData[P + I]) shl (8 * I));
      Inc(P, Fh.TileSizeBytes);
      Dec(Sz, Fh.TileSizeBytes);
      if V + 1 > Sz then
        Fail('tile size beyond data');
      tileSize := Integer(V) + 1;
    end;
    if tileSize <= 0 then
      Fail('empty tile');
    MiRowStart := Fh.MiRowStarts[tileRow];
    MiRowEnd := Fh.MiRowStarts[tileRow + 1];
    MiColStart := Fh.MiColStarts[tileCol];
    MiColEnd := Fh.MiColStarts[tileCol + 1];
    CurrentQIndex := Fh.base_q_idx;
    InitSymbol(P, tileSize);
    DecodeTile;
    ExitSymbol;
    Inc(Stats.Tiles);
    Inc(P, tileSize);
    Dec(Sz, tileSize);
    Inc(TileNum);
  end;
  if tg_end = NumTiles - 1 then
  begin
    (* frame_end_update_cdf is irrelevant for a single decoded frame *)
    DecodeFrameWrapup;
    SeenFrameHeader := False;
  end;
end;

procedure TAv1Decoder.OutputFrame(const Img: TAv1Image; const Grain: TAv1FilmGrainParams);
var
  GP: TAv1PostParams;
begin
  Output := Img;
  Output.Planes[0].Data := Copy(Img.Planes[0].Data);
  Output.Planes[1].Data := Copy(Img.Planes[1].Data);
  Output.Planes[2].Data := Copy(Img.Planes[2].Data);
  Output.ColorPrimaries := Seq.color_primaries;
  Output.TransferCharacteristics := Seq.transfer_characteristics;
  Output.MatrixCoefficients := Seq.matrix_coefficients;
  Output.FullRange := Seq.color_range <> 0;
  Output.ChromaSamplePosition := Seq.chroma_sample_position;
  if Grain.ApplyGrain and not FOpts.NoFilmGrain and not FOpts.ParseOnly then
  begin
    FillChar(GP, SizeOf(GP), 0);
    GP.BitDepth := Img.BitDepth;
    GP.Mono := Img.Mono;
    GP.SubX := Img.SubX;
    GP.SubY := Img.SubY;
    GP.MatrixCoefficients := Seq.matrix_coefficients;
    GP.FilmGrain := Grain;
    Av1ApplyFilmGrain(GP, Output);
  end;
  HaveOutput := True;
end;

procedure TAv1Decoder.DecodeFrameWrapup;
var
  I, P, W, H, Y: Integer;
  Img: TAv1Image;
begin
  if FOpts.ParseOnly then
  begin
    Av1InitImage(Img, Fh.UpscaledWidth, Fh.FrameHeight, BitDepth, Seq.mono_chrome <> 0, SubX, SubY);
  end
  else if FOpts.NoPostFilter then
  begin
    (* CurrFrame cropped to FrameWidth x FrameHeight *)
    Av1InitImage(Img, Fh.FrameWidth, Fh.FrameHeight, BitDepth, Seq.mono_chrome <> 0, SubX, SubY);
    for P := 0 to NumPlanes - 1 do
    begin
      W := Img.Planes[P].Width;
      H := Img.Planes[P].Height;
      for Y := 0 to H - 1 do
        if W > 0 then
          Move(Cur.Planes[P].Data[Y * Cur.Planes[P].Stride], Img.Planes[P].Data[Y * W], W * 2);
    end;
  end
  else
  begin
    Av1PostProcess(Post, Cur);
    Img := Cur;
  end;
  RefFrameType[0] := Fh.frame_type;
  for I := 0 to NUM_REF_FRAMES - 1 do
    if ((Fh.refresh_frame_flags shr I) and 1) <> 0 then
    begin
      Refs[I].Valid := True;
      Refs[I].Img := Img;
      Refs[I].Grain := Fh.FilmGrain;
      Refs[I].FrameType := Fh.frame_type;
      RefFrameType[I] := Fh.frame_type;
      RefValid[I] := 1;
      RefOrderHint[I] := Fh.order_hint;
    end;
  if Fh.show_frame <> 0 then
    OutputFrame(Img, Fh.FilmGrain);
end;

(* ---------------------------------------------------------------------- *)
(* Symbol decoder (8.2)                                                    *)
(* ---------------------------------------------------------------------- *)

function TAv1Decoder.TileBits(N: Integer): Integer;
var
  Idx, L: Integer;
  W: Cardinal;
begin
  if N = 0 then
  begin
    Result := 0;
    Exit;
  end;
  Idx := Integer(SymPos shr 3);
  L := Length(FData);
  W := Cardinal(FData[Idx]) shl 16;
  if Idx + 1 < L then
    W := W or (Cardinal(FData[Idx + 1]) shl 8);
  if Idx + 2 < L then
    W := W or Cardinal(FData[Idx + 2]);
  Result := Integer((W shr (24 - Integer(SymPos and 7) - N)) and ((Cardinal(1) shl N) - 1));
  Inc(SymPos, N);
end;

procedure TAv1Decoder.InitSymbol(ByteOfs, Sz: Integer);
var
  numBits, buf, paddedBuf: Integer;
begin
  SymStart := Int64(ByteOfs) * 8;
  SymPos := SymStart;
  SymEnd := Int64(ByteOfs + Sz) * 8;
  numBits := IMin(Sz * 8, 15);
  buf := TileBits(numBits);
  paddedBuf := buf shl (15 - numBits);
  SymValue := ((1 shl 15) - 1) xor paddedBuf;
  SymRange := 1 shl 15;
  SymMaxBits := 8 * Sz - 15;
  DisableCdfUpdate := Fh.disable_cdf_update <> 0;
  (* load the frame CDFs into the tile CDFs: all intra frames use the defaults *)
  Av1InitCdfs(Cdf, Fh.base_q_idx);
end;

procedure TAv1Decoder.ExitSymbol;
var
  trailingBitPosition, paddingEndPosition, X: Int64;
  Ok: Boolean;
begin
  if SymMaxBits < -14 then
  begin
    Inc(Stats.PaddingErrors);
    if FOpts.StrictPadding then
      Fail('symbol decoder overrun');
    Exit;
  end;
  trailingBitPosition := SymPos - IMin(15, SymMaxBits + 15);
  SymPos := SymPos + IMax(0, SymMaxBits);
  paddingEndPosition := SymPos;
  Ok := (trailingBitPosition >= SymStart) and (trailingBitPosition < SymEnd) and
    (((FData[Integer(trailingBitPosition shr 3)] shr (7 - Integer(trailingBitPosition and 7))) and 1) = 1);
  if Ok then
  begin
    X := trailingBitPosition + 1;
    while X < paddingEndPosition do
    begin
      if ((FData[Integer(X shr 3)] shr (7 - Integer(X and 7))) and 1) <> 0 then
      begin
        Ok := False;
        Break;
      end;
      Inc(X);
    end;
  end;
  if not Ok then
  begin
    Inc(Stats.PaddingErrors);
    if FOpts.StrictPadding then
      Fail('bad symbol padding');
  end;
end;

function TAv1Decoder.ReadSymbol(CdfP: Pointer; N: Integer): Integer;
var
  Cdf: PWordArr;
  cur, prev, f, symbol, bits, numBits, newData, rate, tmp, I, R8: Integer;
begin
  Cdf := PWordArr(CdfP);
  cur := SymRange;
  R8 := SymRange shr 8;
  symbol := -1;
  repeat
    Inc(symbol);
    prev := cur;
    f := (1 shl 15) - Cdf^[symbol];
    cur := ((R8 * (f shr EC_PROB_SHIFT)) shr (7 - EC_PROB_SHIFT)) + EC_MIN_PROB * (N - symbol - 1);
  until SymValue >= cur;
  SymRange := prev - cur;
  SymValue := SymValue - cur;
  (* renormalization *)
  bits := 15 - FloorLog2(Cardinal(SymRange));
  if bits > 0 then
  begin
    SymRange := SymRange shl bits;
    numBits := bits;
    if numBits > SymMaxBits then
      numBits := IMax(0, SymMaxBits);
    newData := TileBits(numBits);
    SymValue := (newData shl (bits - numBits)) xor (((SymValue + 1) shl bits) - 1);
    SymMaxBits := SymMaxBits - bits;
  end;
  if not DisableCdfUpdate then
  begin
    rate := 3 + Ord(Cdf^[N] > 15) + Ord(Cdf^[N] > 31);
    if N >= 4 then
      Inc(rate, 2)
    else if N >= 2 then
      Inc(rate, 1);
    tmp := 0;
    for I := 0 to N - 2 do
    begin
      if I = symbol then
        tmp := 1 shl 15;
      if tmp < Cdf^[I] then
        Cdf^[I] := Cdf^[I] - ((Cdf^[I] - tmp) shr rate)
      else
        Cdf^[I] := Cdf^[I] + ((tmp - Cdf^[I]) shr rate);
    end;
    if Cdf^[N] < 32 then
      Cdf^[N] := Cdf^[N] + 1;
  end;
  Result := symbol;
end;

function TAv1Decoder.ReadBool: Integer;
var
  cur, bits, numBits, newData: Integer;
begin
  (* read_symbol with cdf { 1 << 14, 1 << 15, 0 }, no adaptation *)
  cur := (((SymRange shr 8) * ((1 shl 14) shr EC_PROB_SHIFT)) shr (7 - EC_PROB_SHIFT)) + EC_MIN_PROB;
  if SymValue >= cur then
  begin
    Result := 0;
    SymRange := SymRange - cur;
    SymValue := SymValue - cur;
  end
  else
  begin
    Result := 1;
    SymRange := cur;
  end;
  bits := 15 - FloorLog2(Cardinal(SymRange));
  if bits > 0 then
  begin
    SymRange := SymRange shl bits;
    numBits := bits;
    if numBits > SymMaxBits then
      numBits := IMax(0, SymMaxBits);
    newData := TileBits(numBits);
    SymValue := (newData shl (bits - numBits)) xor (((SymValue + 1) shl bits) - 1);
    SymMaxBits := SymMaxBits - bits;
  end;
end;

function TAv1Decoder.ReadLiteral(N: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to N - 1 do
    Result := 2 * Result + ReadBool;
end;

function TAv1Decoder.ReadNS(N: Integer): Integer;
var
  W, M, V: Integer;
begin
  if N <= 1 then
  begin
    Result := 0;
    Exit;
  end;
  W := FloorLog2(N) + 1;
  M := (1 shl W) - N;
  V := ReadLiteral(W - 1);
  if V < M then
  begin
    Result := V;
    Exit;
  end;
  Result := (V shl 1) - M + ReadLiteral(1);
end;

{$I ImgAv1DecBlock.inc}

(* ---------------------------------------------------------------------- *)
(* Public API                                                              *)
(* ---------------------------------------------------------------------- *)

procedure Av1DecodeStillEx(const Data: TBytes; Ofs, Len: Integer;
  const Opts: TAv1DecodeOptions; out Img: TAv1Image; out Stats: TAv1DecodeStats);
var
  D: TAv1Decoder;
begin
  FillChar(Stats, SizeOf(Stats), 0);
  D := TAv1Decoder.Create;
  try
    try
      D.FOpts := Opts;
      D.Decode(Data, Ofs, Len);
      Img := D.Output;
      Stats := D.Stats;
    except
      on E: EImgFormat do
        raise;
      on E: EOutOfMemory do
        raise EImgFormat.Create('AV1: out of memory');
      on E: Exception do
        raise EImgFormat.Create('AV1: corrupt data (internal ' + E.ClassName + ': ' + E.Message + ')');
    end;
  finally
    D.Free;
  end;
end;

procedure Av1DecodeStill(const Data: TBytes; Ofs, Len: Integer; out Img: TAv1Image);
var
  Opts: TAv1DecodeOptions;
  Stats: TAv1DecodeStats;
begin
  FillChar(Opts, SizeOf(Opts), 0);
  Av1DecodeStillEx(Data, Ofs, Len, Opts, Img, Stats);
end;

function Av1ParseSequenceHeader(const Data: TBytes; Ofs, Len: Integer;
  out Info: TAv1StreamInfo): Boolean;
var
  P, EndP, HdrStart, PayStart, ObuType, ExtFlag, HasSize, I: Integer;
  ObuSize: Int64;
  B: TBitReader;
  S: TSeqHeader;
begin
  Result := False;
  Info.SeqProfile := 0;
  Info.SeqLevelIdx := 31;
  Info.SeqTier := 0;
  Info.BitDepth := 8;
  Info.Mono := False;
  Info.SubX := 1;
  Info.SubY := 1;
  Info.ChromaSamplePosition := 0;
  SetLength(Info.SeqHeaderObu, 0);
  if (Ofs < 0) or (Len < 0) or (Int64(Ofs) + Len > Length(Data)) then
    Exit;
  try
    P := Ofs;
    EndP := Ofs + Len;
    while P < EndP do
    begin
      HdrStart := P;
      ObuType := (Data[P] shr 3) and 15;
      ExtFlag := (Data[P] shr 2) and 1;
      HasSize := (Data[P] shr 1) and 1;
      Inc(P);
      if ExtFlag <> 0 then
        Inc(P);
      if P > EndP then
        Exit;
      if HasSize <> 0 then
      begin
        if not ReadLeb128(Data, P, EndP, ObuSize) then
          Exit;
      end
      else
        ObuSize := EndP - P;
      if (ObuSize < 0) or (ObuSize > EndP - P) then
        Exit;
      PayStart := P;
      P := P + Integer(ObuSize);
      if ObuType = OBU_SEQUENCE_HEADER then
      begin
        BrInit(B, Data, PayStart, Integer(ObuSize));
        ParseSequenceHeader(B, S);
        Info.SeqProfile := S.seq_profile;
        Info.SeqLevelIdx := S.seq_level_idx[0];
        Info.SeqTier := S.seq_tier[0];
        Info.BitDepth := S.BitDepth;
        Info.Mono := S.mono_chrome <> 0;
        Info.SubX := S.subsampling_x;
        Info.SubY := S.subsampling_y;
        Info.ChromaSamplePosition := S.chroma_sample_position;
        SetLength(Info.SeqHeaderObu, P - HdrStart);
        for I := 0 to P - HdrStart - 1 do
          Info.SeqHeaderObu[I] := Data[HdrStart + I];
        Result := True;
        Exit;
      end;
    end;
  except
    Result := False;
  end;
end;

end.
