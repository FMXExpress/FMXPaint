unit ImgAv1Post;

(* AV1 post-decode filters, in the order of the AV1 specification's
   decode_frame_wrapup process:
     7.14 loop (deblocking) filter
     7.15 CDEF
     7.16 superres upscaling
     7.17 loop restoration (Wiener + self-guided)
   and, separately, 7.18.3 film grain synthesis applied to the output picture.

   The decoder (ImgAv1Dec) fills a TAv1PostParams record with the spec globals
   the filters read and calls Av1PostProcess, then Av1ApplyFilmGrain.
   Names follow the specification. *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  SysUtils, ImgAv1Image;

const
  (* FrameRestorationType / LrType values (spec numbering, after Remap_Lr_Type) *)
  AV1_RESTORE_NONE = 0;
  AV1_RESTORE_WIENER = 1;
  AV1_RESTORE_SGRPROJ = 2;
  AV1_RESTORE_SWITCHABLE = 3;

type
  TAv1ShortInts = array of ShortInt;

  (* film_grain_params() syntax elements, exactly as read from the bitstream
     (after load_grain_params when update_grain = 0). *)
  TAv1FilmGrainParams = record
    ApplyGrain: Boolean;              (* apply_grain (and film_grain_params_present) *)
    GrainSeed: Integer;               (* grain_seed, 16 bits *)
    NumYPoints: Integer;              (* num_y_points 0..14 *)
    PointYValue: array[0..15] of Integer;
    PointYScaling: array[0..15] of Integer;
    ChromaScalingFromLuma: Boolean;
    NumCbPoints: Integer;
    PointCbValue: array[0..15] of Integer;
    PointCbScaling: array[0..15] of Integer;
    NumCrPoints: Integer;
    PointCrValue: array[0..15] of Integer;
    PointCrScaling: array[0..15] of Integer;
    GrainScalingMinus8: Integer;
    ArCoeffLag: Integer;              (* 0..3 *)
    ArCoeffsYPlus128: array[0..23] of Integer;
    ArCoeffsCbPlus128: array[0..24] of Integer;
    ArCoeffsCrPlus128: array[0..24] of Integer;
    ArCoeffShiftMinus6: Integer;
    GrainScaleShift: Integer;
    CbMult, CbLumaMult, CbOffset: Integer;
    CrMult, CrLumaMult, CrOffset: Integer;
    OverlapFlag: Boolean;
    ClipToRestrictedRange: Boolean;
  end;

  (* Everything the post filters read. Per-4x4 ("mode info") arrays are flat,
     MiRows rows of MiCols entries, index row * MiCols + col.
     Call Av1PostAlloc after setting the dimension / header fields to size and
     clear all arrays (CdefIdx is filled with -1, LrType with RESTORE_NONE). *)
  TAv1PostParams = record
    (* --- picture format --- *)
    BitDepth: Integer;                (* 8, 10, 12 *)
    Mono: Boolean;                    (* mono_chrome: NumPlanes = 1 *)
    SubX, SubY: Integer;              (* subsampling_x / subsampling_y *)
    MatrixCoefficients: Integer;      (* matrix_coefficients (film grain MC_IDENTITY test) *)
    FrameWidth, FrameHeight: Integer; (* FrameWidth (downscaled when superres), FrameHeight *)
    UpscaledWidth: Integer;           (* UpscaledWidth (= FrameWidth when no superres) *)
    MiRows, MiCols: Integer;

    (* --- per 4x4 block, MiRows * MiCols --- *)
    MiSizes: TBytes;                  (* MiSizes[row][col], BLOCK_* *)
    Skips: TBytes;                    (* Skips[row][col] (the skip syntax element) *)
    SegmentIds: TBytes;               (* SegmentIds[row][col] *)
    YModes: TBytes;                   (* YModes[row][col]; may stay all 0 for intra frames *)
    RefFrames0: TAv1ShortInts;        (* RefFrames[row][col][0]; 0 = INTRA_FRAME; may stay all 0 *)
    DeltaLFs: TAv1ShortInts;          (* DeltaLFs[row][col][i], index (row*MiCols+col)*4 + i, i = 0..3 *)
    (* LoopfilterTxSizes[plane][row >> subY][col >> subX], stored with stride MiCols:
       index (row >> subY) * MiCols + (col >> subX). TX_* values. *)
    LfTxSizes: array[0..2] of TBytes;

    (* --- loop filter header --- *)
    LoopFilterLevel: array[0..3] of Integer;   (* loop_filter_level[0..3] *)
    LoopFilterSharpness: Integer;
    LoopFilterDeltaEnabled: Boolean;
    LoopFilterRefDeltas: array[0..7] of Integer;
    LoopFilterModeDeltas: array[0..1] of Integer;
    DeltaLfPresent: Boolean;
    DeltaLfMulti: Boolean;
    SegmentationEnabled: Boolean;
    FeatureEnabled: array[0..7, 0..7] of Boolean;  (* [segment][feature] *)
    FeatureData: array[0..7, 0..7] of Integer;

    (* --- CDEF --- *)
    (* cdef_idx per 64x64 luma block: index (row >> 4) * CdefCols + (col >> 4),
       CdefCols = (MiCols + 15) >> 4, -1 = no filtering *)
    CdefIdx: TAv1ShortInts;
    CdefCols, CdefRows: Integer;      (* set by Av1PostAlloc *)
    CdefDamping: Integer;             (* CdefDamping = cdef_damping_minus_3 + 3 *)
    CdefBits: Integer;
    (* final strengths (sec strength already mapped 3 -> 4) *)
    CdefYPriStrength, CdefYSecStrength: array[0..7] of Integer;
    CdefUvPriStrength, CdefUvSecStrength: array[0..7] of Integer;

    (* --- superres --- *)
    UseSuperres: Boolean;
    SuperresDenom: Integer;

    (* --- loop restoration --- *)
    FrameRestorationType: array[0..2] of Integer;  (* AV1_RESTORE_* *)
    LoopRestorationSize: array[0..2] of Integer;   (* samples, per plane *)
    LrUnitRows, LrUnitCols: array[0..2] of Integer; (* set by Av1PostAlloc (count_units_in_frame) *)
    (* per plane, per unit (unitRow * LrUnitCols + unitCol) *)
    LrType: array[0..2] of TBytes;
    LrWiener: array[0..2] of TAv1ShortInts;  (* index (unit * 2 + pass) * 3 + i  (LrWiener[p][r][c][pass][i]) *)
    LrSgrSet: array[0..2] of TBytes;
    LrSgrXqd: array[0..2] of TAv1ShortInts;  (* index unit * 2 + i *)

    (* --- film grain --- *)
    FilmGrain: TAv1FilmGrainParams;
  end;

(* count_units_in_frame *)
function Av1CountUnitsInFrame(UnitSize, FrameSize: Integer): Integer;

(* Sizes and clears every array of P from BitDepth/Mono/SubX/SubY/FrameWidth/
   FrameHeight/UpscaledWidth/MiRows/MiCols and LoopRestorationSize[]
   (LoopRestorationSize may be 0 for planes without restoration). *)
procedure Av1PostAlloc(var P: TAv1PostParams);

(* Runs the spec order: loop filter (if loop_filter_level[0] or [1] <> 0),
   CDEF, superres upscaling (if UseSuperres), loop restoration.
   On entry Frame holds CurrFrame: plane p must cover at least
   (MiCols*4) >> subX by (MiRows*4) >> subY samples (Width/Height/Stride
   describe the buffer; larger is fine).
   On exit Frame holds LrFrame cropped to the output size:
   Width = UpscaledWidth, Height = FrameHeight, chroma planes
   (W + SubX) >> SubX by (H + SubY) >> SubY, Stride = Width.
   Frame.BitDepth/Mono/SubX/SubY are set from P; colour fields are kept. *)
procedure Av1PostProcess(var P: TAv1PostParams; var Frame: TAv1Image);

(* 7.18.3 film grain synthesis on an output picture (as produced by
   Av1PostProcess). Does nothing unless P.FilmGrain.ApplyGrain.
   Uses P.BitDepth, P.Mono, P.SubX/SubY, P.MatrixCoefficients. *)
procedure Av1ApplyFilmGrain(const P: TAv1PostParams; var Img: TAv1Image);

(* Individual stages (used by the tests; Av1PostProcess calls these). *)
procedure Av1LoopFilterFrame(const P: TAv1PostParams; var Frame: TAv1Image);
procedure Av1CdefFrame(const P: TAv1PostParams; const Curr: TAv1Image; var Cdef: TAv1Image);
procedure Av1SuperresUpscale(const P: TAv1PostParams; const Src: TAv1Image; var Dst: TAv1Image);
procedure Av1LoopRestoreFrame(const P: TAv1PostParams; const UpCurr, UpCdef: TAv1Image;
  var Lr: TAv1Image);

implementation

uses
  ImgGif;

type
  TIntArr = array of Integer;

const
  MI_SIZE = 4;
  BLOCK_INVALID = 22;
  MAX_LOOP_FILTER = 63;
  SEG_LVL_ALT_LF_Y_V = 1;
  NEARESTMV = 14;
  GLOBALMV = 16;
  GLOBAL_GLOBALMV = 24;
  INTRA_FRAME = 0;
  FILTER_BITS = 7;
  SUPERRES_SCALE_BITS = 14;
  SUPERRES_SCALE_MASK = (1 shl 14) - 1;
  SUPERRES_EXTRA_BITS = 8;
  SUPERRES_FILTER_TAPS = 8;
  SUPERRES_FILTER_OFFSET = 3;
  SUPERRES_NUM = 8;
  SGRPROJ_PRJ_BITS = 7;
  SGRPROJ_RST_BITS = 4;
  SGRPROJ_MTABLE_BITS = 20;
  SGRPROJ_RECIP_BITS = 12;
  SGRPROJ_SGR_BITS = 8;
  MC_IDENTITY = 0;
  CDEF_VERY_LARGE = 30000;

  Block_Width: array[0..22] of Integer =
    (4, 4, 8, 8, 8, 16, 16, 16, 32, 32, 32, 64, 64, 64, 128, 128, 4, 16, 8, 32, 16, 64, 0);
  Block_Height: array[0..22] of Integer =
    (4, 8, 4, 8, 16, 8, 16, 32, 16, 32, 64, 32, 64, 128, 64, 128, 16, 4, 32, 8, 64, 16, 0);
  Tx_Width: array[0..18] of Integer =
    (4, 8, 16, 32, 64, 4, 8, 8, 16, 16, 32, 32, 64, 4, 16, 8, 32, 16, 64);
  Tx_Height: array[0..18] of Integer =
    (4, 8, 16, 32, 64, 8, 4, 16, 8, 32, 16, 64, 32, 16, 4, 32, 8, 64, 16);

  Subsampled_Size: array[0..21, 0..1, 0..1] of Byte = (
    ((0, 0), (0, 0)),
    ((1, 0), (22, 0)),
    ((2, 22), (0, 0)),
    ((3, 2), (1, 0)),
    ((4, 3), (22, 1)),
    ((5, 22), (3, 2)),
    ((6, 5), (4, 3)),
    ((7, 6), (22, 4)),
    ((8, 22), (6, 5)),
    ((9, 8), (7, 6)),
    ((10, 9), (22, 7)),
    ((11, 22), (9, 8)),
    ((12, 11), (10, 9)),
    ((13, 12), (22, 10)),
    ((14, 22), (12, 11)),
    ((15, 14), (13, 12)),
    ((16, 1), (22, 1)),
    ((17, 22), (2, 2)),
    ((18, 4), (22, 16)),
    ((19, 22), (5, 17)),
    ((20, 7), (22, 18)),
    ((21, 22), (8, 19))
  );

  Cdef_Uv_Dir: array[0..1, 0..1, 0..7] of Integer = (
    ((0, 1, 2, 3, 4, 5, 6, 7), (1, 2, 2, 2, 3, 4, 6, 0)),
    ((7, 0, 2, 4, 5, 6, 6, 6), (0, 1, 2, 3, 4, 5, 6, 7)));
  Div_Table: array[0..8] of Integer = (0, 840, 420, 280, 210, 168, 140, 120, 105);
  Cdef_Pri_Taps: array[0..1, 0..1] of Integer = ((4, 2), (3, 3));
  Cdef_Sec_Taps: array[0..1, 0..1] of Integer = ((2, 1), (2, 1));
  Cdef_Directions: array[0..7, 0..1, 0..1] of Integer = (
    ((-1, 1), (-2, 2)),
    ((0, 1), (-1, 2)),
    ((0, 1), (0, 2)),
    ((0, 1), (1, 2)),
    ((1, 1), (2, 2)),
    ((1, 0), (2, 1)),
    ((1, 0), (2, 0)),
    ((1, 0), (2, -1)));

  Upscale_Filter: array[0..63, 0..7] of Integer = (
    (0, 0, 0, 128, 0, 0, 0, 0),
    (0, 0, -1, 128, 2, -1, 0, 0),
    (0, 1, -3, 127, 4, -2, 1, 0),
    (0, 1, -4, 127, 6, -3, 1, 0),
    (0, 2, -6, 126, 8, -3, 1, 0),
    (0, 2, -7, 125, 11, -4, 1, 0),
    (-1, 2, -8, 125, 13, -5, 2, 0),
    (-1, 3, -9, 124, 15, -6, 2, 0),
    (-1, 3, -10, 123, 18, -6, 2, -1),
    (-1, 3, -11, 122, 20, -7, 3, -1),
    (-1, 4, -12, 121, 22, -8, 3, -1),
    (-1, 4, -13, 120, 25, -9, 3, -1),
    (-1, 4, -14, 118, 28, -9, 3, -1),
    (-1, 4, -15, 117, 30, -10, 4, -1),
    (-1, 5, -16, 116, 32, -11, 4, -1),
    (-1, 5, -16, 114, 35, -12, 4, -1),
    (-1, 5, -17, 112, 38, -12, 4, -1),
    (-1, 5, -18, 111, 40, -13, 5, -1),
    (-1, 5, -18, 109, 43, -14, 5, -1),
    (-1, 6, -19, 107, 45, -14, 5, -1),
    (-1, 6, -19, 105, 48, -15, 5, -1),
    (-1, 6, -19, 103, 51, -16, 5, -1),
    (-1, 6, -20, 101, 53, -16, 6, -1),
    (-1, 6, -20, 99, 56, -17, 6, -1),
    (-1, 6, -20, 97, 58, -17, 6, -1),
    (-1, 6, -20, 95, 61, -18, 6, -1),
    (-2, 7, -20, 93, 64, -18, 6, -2),
    (-2, 7, -20, 91, 66, -19, 6, -1),
    (-2, 7, -20, 88, 69, -19, 6, -1),
    (-2, 7, -20, 86, 71, -19, 6, -1),
    (-2, 7, -20, 84, 74, -20, 7, -2),
    (-2, 7, -20, 81, 76, -20, 7, -1),
    (-2, 7, -20, 79, 79, -20, 7, -2),
    (-1, 7, -20, 76, 81, -20, 7, -2),
    (-2, 7, -20, 74, 84, -20, 7, -2),
    (-1, 6, -19, 71, 86, -20, 7, -2),
    (-1, 6, -19, 69, 88, -20, 7, -2),
    (-1, 6, -19, 66, 91, -20, 7, -2),
    (-2, 6, -18, 64, 93, -20, 7, -2),
    (-1, 6, -18, 61, 95, -20, 6, -1),
    (-1, 6, -17, 58, 97, -20, 6, -1),
    (-1, 6, -17, 56, 99, -20, 6, -1),
    (-1, 6, -16, 53, 101, -20, 6, -1),
    (-1, 5, -16, 51, 103, -19, 6, -1),
    (-1, 5, -15, 48, 105, -19, 6, -1),
    (-1, 5, -14, 45, 107, -19, 6, -1),
    (-1, 5, -14, 43, 109, -18, 5, -1),
    (-1, 5, -13, 40, 111, -18, 5, -1),
    (-1, 4, -12, 38, 112, -17, 5, -1),
    (-1, 4, -12, 35, 114, -16, 5, -1),
    (-1, 4, -11, 32, 116, -16, 5, -1),
    (-1, 4, -10, 30, 117, -15, 4, -1),
    (-1, 3, -9, 28, 118, -14, 4, -1),
    (-1, 3, -9, 25, 120, -13, 4, -1),
    (-1, 3, -8, 22, 121, -12, 4, -1),
    (-1, 3, -7, 20, 122, -11, 3, -1),
    (-1, 2, -6, 18, 123, -10, 3, -1),
    (0, 2, -6, 15, 124, -9, 3, -1),
    (0, 2, -5, 13, 125, -8, 2, -1),
    (0, 1, -4, 11, 125, -7, 2, 0),
    (0, 1, -3, 8, 126, -6, 2, 0),
    (0, 1, -3, 6, 127, -4, 1, 0),
    (0, 1, -2, 4, 127, -3, 1, 0),
    (0, 0, -1, 2, 128, -1, 0, 0)
  );

  Sgr_Params: array[0..15, 0..3] of Integer = (
    (2, 12, 1, 4), (2, 15, 1, 6), (2, 18, 1, 8), (2, 21, 1, 9),
    (2, 24, 1, 10), (2, 29, 1, 11), (2, 36, 1, 12), (2, 45, 1, 13),
    (2, 56, 1, 14), (2, 68, 1, 15), (0, 0, 1, 5), (0, 0, 1, 8),
    (0, 0, 1, 11), (0, 0, 1, 14), (2, 30, 0, 0), (2, 75, 0, 0));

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

(* ---------------------------------------------------------------------- *)
(* helpers                                                                *)

(* arithmetic shift right (C >> on signed values) *)
function Sar(X, N: Integer): Integer;
begin
  if X >= 0 then
    Result := X shr N
  else
    Result := not ((not X) shr N);
end;

function Round2(X, N: Integer): Integer;
begin
  if N = 0 then
    Result := X
  else
    Result := Sar(X + (1 shl (N - 1)), N);
end;

function Round2I64(X: Int64; N: Integer): Int64;
begin
  if N = 0 then
    Result := X
  else
  begin
    X := X + (Int64(1) shl (N - 1));
    if X >= 0 then
      Result := X shr N
    else
      Result := not ((not X) shr N);
  end;
end;

function Clip3(Lo, Hi, X: Integer): Integer;
begin
  if X < Lo then Result := Lo
  else if X > Hi then Result := Hi
  else Result := X;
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

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create('AV1: ' + Msg);
end;

procedure CopyImageDeep(const Src: TAv1Image; var Dst: TAv1Image);
var
  I: Integer;
begin
  Dst := Src;
  for I := 0 to 2 do
    Dst.Planes[I].Data := Copy(Src.Planes[I].Data, 0, Length(Src.Planes[I].Data));
end;

function NumPlanesOf(const P: TAv1PostParams): Integer;
begin
  if P.Mono then Result := 1 else Result := 3;
end;

(* ---------------------------------------------------------------------- *)

function Av1CountUnitsInFrame(UnitSize, FrameSize: Integer): Integer;
begin
  if UnitSize <= 0 then
  begin
    Result := 1;
    Exit;
  end;
  Result := (FrameSize + (UnitSize shr 1)) div UnitSize;
  if Result < 1 then Result := 1;
end;

procedure Av1PostAlloc(var P: TAv1PostParams);
var
  N, Plane, SubX, SubY, Units, I: Integer;
begin
  if (P.MiRows <= 0) or (P.MiCols <= 0) or (P.MiRows > 65536) or (P.MiCols > 65536) then
    Fail('bad MiRows/MiCols');
  N := P.MiRows * P.MiCols;
  SetLength(P.MiSizes, 0); SetLength(P.MiSizes, N);
  SetLength(P.Skips, 0); SetLength(P.Skips, N);
  SetLength(P.SegmentIds, 0); SetLength(P.SegmentIds, N);
  SetLength(P.YModes, 0); SetLength(P.YModes, N);
  SetLength(P.RefFrames0, 0); SetLength(P.RefFrames0, N);
  SetLength(P.DeltaLFs, 0); SetLength(P.DeltaLFs, N * 4);
  for Plane := 0 to 2 do
  begin
    SetLength(P.LfTxSizes[Plane], 0);
    SetLength(P.LfTxSizes[Plane], N);
  end;
  P.CdefCols := (P.MiCols + 15) shr 4;
  P.CdefRows := (P.MiRows + 15) shr 4;
  SetLength(P.CdefIdx, 0);
  SetLength(P.CdefIdx, P.CdefCols * P.CdefRows);
  for I := 0 to High(P.CdefIdx) do
    P.CdefIdx[I] := -1;
  for Plane := 0 to 2 do
  begin
    if Plane = 0 then
    begin
      SubX := 0; SubY := 0;
    end
    else
    begin
      SubX := P.SubX; SubY := P.SubY;
    end;
    P.LrUnitRows[Plane] := 0;
    P.LrUnitCols[Plane] := 0;
    Units := 0;
    if ((Plane = 0) or not P.Mono) and (P.LoopRestorationSize[Plane] > 0) then
    begin
      P.LrUnitRows[Plane] := Av1CountUnitsInFrame(P.LoopRestorationSize[Plane],
        Round2(P.FrameHeight, SubY));
      P.LrUnitCols[Plane] := Av1CountUnitsInFrame(P.LoopRestorationSize[Plane],
        Round2(P.UpscaledWidth, SubX));
      Units := P.LrUnitRows[Plane] * P.LrUnitCols[Plane];
    end;
    SetLength(P.LrType[Plane], 0); SetLength(P.LrType[Plane], Units);
    SetLength(P.LrWiener[Plane], 0); SetLength(P.LrWiener[Plane], Units * 6);
    SetLength(P.LrSgrSet[Plane], 0); SetLength(P.LrSgrSet[Plane], Units);
    SetLength(P.LrSgrXqd[Plane], 0); SetLength(P.LrSgrXqd[Plane], Units * 2);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* 7.14 loop filter                                                       *)

type
  TLfCtx = record
    BitDepth, BdShift: Integer;
    SubXs, SubYs: array[0..2] of Integer;
    Limit, BLimit, Thresh: array[0..MAX_LOOP_FILTER] of Integer;
    FlatBd: Integer;
    HalfRange: Integer;   (* 1 shl (BitDepth - 1) *)
  end;

(* 7.14.5 adaptive filter strength selection + the lvl part of 7.14.4 *)
function LfLevel(const P: TAv1PostParams; Row, Col, Plane, Pass: Integer): Integer;
var
  Idx, Segment, Ref, Mode, ModeType, DeltaLF, I, BaseLevel, LvlSeg, Feature, NShift: Integer;
begin
  Idx := Row * P.MiCols + Col;
  Segment := P.SegmentIds[Idx] and 7;
  if P.RefFrames0 <> nil then Ref := P.RefFrames0[Idx] else Ref := INTRA_FRAME;
  if P.YModes <> nil then Mode := P.YModes[Idx] else Mode := 0;
  if (Mode >= NEARESTMV) and (Mode <> GLOBALMV) and (Mode <> GLOBAL_GLOBALMV) then
    ModeType := 1
  else
    ModeType := 0;
  if Plane = 0 then I := Pass else I := Plane + 1;
  if P.DeltaLFs = nil then
    DeltaLF := 0
  else if not P.DeltaLfMulti then
    DeltaLF := P.DeltaLFs[Idx * 4]
  else
    DeltaLF := P.DeltaLFs[Idx * 4 + I];
  BaseLevel := Clip3(0, MAX_LOOP_FILTER, DeltaLF + P.LoopFilterLevel[I]);
  LvlSeg := BaseLevel;
  Feature := SEG_LVL_ALT_LF_Y_V + I;
  if P.SegmentationEnabled and P.FeatureEnabled[Segment][Feature] then
    LvlSeg := Clip3(0, MAX_LOOP_FILTER, P.FeatureData[Segment][Feature] + LvlSeg);
  if P.LoopFilterDeltaEnabled then
  begin
    NShift := LvlSeg shr 5;
    if Ref <= INTRA_FRAME then
      LvlSeg := LvlSeg + (P.LoopFilterRefDeltas[INTRA_FRAME] shl NShift)
    else
      LvlSeg := LvlSeg + (P.LoopFilterRefDeltas[Ref and 7] shl NShift) +
        (P.LoopFilterModeDeltas[ModeType] shl NShift);
    LvlSeg := Clip3(0, MAX_LOOP_FILTER, LvlSeg);
  end;
  Result := LvlSeg;
end;

(* 7.14.6 sample filtering at D[Pos], St = offset of one sample across the edge *)
procedure LfSample(var D: TAv1Samples; Pos, St: NativeInt; Plane, FilterSize,
  LimitBd, BlimitBd, ThreshBd: Integer; const C: TLfCtx);
var
  P0, P1, P2, P3, P4, P5, P6, Q0, Q1, Q2, Q3, Q4, Q5, Q6: Integer;
  Hev, Mask, FlatM, Flat2: Boolean;
  FilterLen, T, Off, PS1, PS0, QS0, QS1, Filt, Filter1, Filter2, Lo, Hi: Integer;
  FlatBd: Integer;
begin
  Q0 := D[Pos];
  Q1 := D[Pos + St];
  P0 := D[Pos - St];
  P1 := D[Pos - 2 * St];
  Hev := (Abs(P1 - P0) > ThreshBd) or (Abs(Q1 - Q0) > ThreshBd);
  if FilterSize = 4 then FilterLen := 4
  else if Plane <> 0 then FilterLen := 6
  else if FilterSize = 8 then FilterLen := 8
  else FilterLen := 16;
  Mask := (Abs(P1 - P0) > LimitBd) or (Abs(Q1 - Q0) > LimitBd) or
    (Abs(P0 - Q0) * 2 + Abs(P1 - Q1) div 2 > BlimitBd);
  if Mask then Exit;
  P2 := 0; Q2 := 0; P3 := 0; Q3 := 0;
  if FilterLen >= 6 then
  begin
    P2 := D[Pos - 3 * St];
    Q2 := D[Pos + 2 * St];
    if (Abs(P2 - P1) > LimitBd) or (Abs(Q2 - Q1) > LimitBd) then Exit;
  end;
  if FilterLen >= 8 then
  begin
    P3 := D[Pos - 4 * St];
    Q3 := D[Pos + 3 * St];
    if (Abs(P3 - P2) > LimitBd) or (Abs(Q3 - Q2) > LimitBd) then Exit;
  end;
  FlatBd := C.FlatBd;
  FlatM := False;
  if FilterSize >= 8 then
  begin
    FlatM := not ((Abs(P1 - P0) > FlatBd) or (Abs(Q1 - Q0) > FlatBd) or
      (Abs(P2 - P0) > FlatBd) or (Abs(Q2 - Q0) > FlatBd));
    if FlatM and (FilterLen >= 8) then
      FlatM := not ((Abs(P3 - P0) > FlatBd) or (Abs(Q3 - Q0) > FlatBd));
  end;
  if (FilterSize = 4) or not FlatM then
  begin
    (* 7.14.6.3 narrow filter *)
    Off := 128 shl C.BdShift;
    Lo := -C.HalfRange;
    Hi := C.HalfRange - 1;
    PS1 := P1 - Off;
    PS0 := P0 - Off;
    QS0 := Q0 - Off;
    QS1 := Q1 - Off;
    if Hev then Filt := Clip3(Lo, Hi, PS1 - QS1) else Filt := 0;
    Filt := Clip3(Lo, Hi, Filt + 3 * (QS0 - PS0));
    Filter1 := Sar(Clip3(Lo, Hi, Filt + 4), 3);
    Filter2 := Sar(Clip3(Lo, Hi, Filt + 3), 3);
    D[Pos] := Clip3(Lo, Hi, QS0 - Filter1) + Off;
    D[Pos - St] := Clip3(Lo, Hi, PS0 + Filter2) + Off;
    if not Hev then
    begin
      Filt := Round2(Filter1, 1);
      D[Pos + St] := Clip3(Lo, Hi, QS1 - Filt) + Off;
      D[Pos - 2 * St] := Clip3(Lo, Hi, PS1 + Filt) + Off;
    end;
    Exit;
  end;
  Flat2 := False;
  if FilterSize >= 16 then
  begin
    P4 := D[Pos - 5 * St]; P5 := D[Pos - 6 * St]; P6 := D[Pos - 7 * St];
    Q4 := D[Pos + 4 * St]; Q5 := D[Pos + 5 * St]; Q6 := D[Pos + 6 * St];
    Flat2 := not ((Abs(P6 - P0) > FlatBd) or (Abs(Q6 - Q0) > FlatBd) or
      (Abs(P5 - P0) > FlatBd) or (Abs(Q5 - Q0) > FlatBd) or
      (Abs(P4 - P0) > FlatBd) or (Abs(Q4 - Q0) > FlatBd));
    if Flat2 then
    begin
      (* 7.14.6.4 wide filter, log2Size = 4, n = 6, n2 = 1 (running sum) *)
      (* F[i] = Round2( sum_{j=-6..6} S[clip(-7,6,i+j)] * (|j|<=1 ? 2 : 1), 4 ) *)
      T := P6 * 7 + P5 * 2 + P4 * 2 + P3 + P2 + P1 + P0 + Q0;  (* i = -6 *)
      D[Pos - 6 * St] := (T + 8) shr 4;
      T := T - P6 - P6 + P3 + Q1;   (* i = -5 *)
      D[Pos - 5 * St] := (T + 8) shr 4;
      T := T - P6 - P5 + P2 + Q2;   (* i = -4 *)
      D[Pos - 4 * St] := (T + 8) shr 4;
      T := T - P6 - P4 + P1 + Q3;   (* i = -3 *)
      D[Pos - 3 * St] := (T + 8) shr 4;
      T := T - P6 - P3 + P0 + Q4;   (* i = -2 *)
      D[Pos - 2 * St] := (T + 8) shr 4;
      T := T - P6 - P2 + Q0 + Q5;   (* i = -1 *)
      D[Pos - St] := (T + 8) shr 4;
      T := T - P6 - P1 + Q1 + Q6;   (* i = 0 *)
      D[Pos] := (T + 8) shr 4;
      T := T - P5 - P0 + Q2 + Q6;   (* i = 1 *)
      D[Pos + St] := (T + 8) shr 4;
      T := T - P4 - Q0 + Q3 + Q6;   (* i = 2 *)
      D[Pos + 2 * St] := (T + 8) shr 4;
      T := T - P3 - Q1 + Q4 + Q6;   (* i = 3 *)
      D[Pos + 3 * St] := (T + 8) shr 4;
      T := T - P2 - Q2 + Q5 + Q6;   (* i = 4 *)
      D[Pos + 4 * St] := (T + 8) shr 4;
      T := T - P1 - Q3 + Q6 + Q6;   (* i = 5 *)
      D[Pos + 5 * St] := (T + 8) shr 4;
      Exit;
    end;
  end;
  (* wide filter with log2Size = 3 *)
  if Plane = 0 then
  begin
    (* n = 3, n2 = 0: taps all 1 over j=-3..3, p clipped to -4..3 *)
    T := P3 * 3 + P2 * 2 + P1 + P0 + Q0;   (* i = -3 *)
    D[Pos - 3 * St] := (T + 4) shr 3;
    T := T - P3 - P2 + P1 + Q1;
    D[Pos - 2 * St] := (T + 4) shr 3;
    T := T - P3 - P1 + P0 + Q2;
    D[Pos - St] := (T + 4) shr 3;
    T := T - P3 - P0 + Q0 + Q3;
    D[Pos] := (T + 4) shr 3;
    T := T - P2 - Q0 + Q1 + Q3;
    D[Pos + St] := (T + 4) shr 3;
    T := T - P1 - Q1 + Q2 + Q3;
    D[Pos + 2 * St] := (T + 4) shr 3;
  end
  else
  begin
    (* n = 2, n2 = 1, p clipped to -3..2 *)
    T := P2 * 3 + P1 * 2 + P0 * 2 + Q0;           (* i = -2 *)
    D[Pos - 2 * St] := (T + 4) shr 3;
    T := P2 + P1 * 2 + P0 * 2 + Q0 * 2 + Q1;       (* i = -1 *)
    D[Pos - St] := (T + 4) shr 3;
    T := P1 + P0 * 2 + Q0 * 2 + Q1 * 2 + Q2;       (* i = 0 *)
    D[Pos] := (T + 4) shr 3;
    T := P0 + Q0 * 2 + Q1 * 2 + Q2 * 3;            (* i = 1 *)
    D[Pos + St] := (T + 4) shr 3;
  end;
end;

procedure Av1LoopFilterFrame(const P: TAv1PostParams; var Frame: TAv1Image);
var
  C: TLfCtx;
  Plane, Pass, Row, Col, RowStep, ColStep, NumPlanes, Lvl, Shift, Lim: Integer;
  SubX, SubY, Dx, Dy, X, Y, R, Cc, XP, YP, PrevRow, PrevCol, MiSz, TxSz, PrevTxSz: Integer;
  PlaneSize, BaseSize, FilterSize, I, Stride: Integer;
  IsBlockEdge, IsTxEdge, ApplyFilter, Skip, IsIntra: Boolean;
  Pos, St, AlongSt: NativeInt;
  LfTx: TBytes;
  BdShift, LimitBd, BlimitBd, ThreshBd, Back, Fwd: Integer;
begin
  C.BitDepth := P.BitDepth;
  C.BdShift := P.BitDepth - 8;
  BdShift := C.BdShift;
  C.FlatBd := 1 shl BdShift;
  C.HalfRange := 1 shl (P.BitDepth - 1);
  if P.LoopFilterSharpness > 4 then Shift := 2
  else if P.LoopFilterSharpness > 0 then Shift := 1
  else Shift := 0;
  for Lvl := 0 to MAX_LOOP_FILTER do
  begin
    if P.LoopFilterSharpness > 0 then
      Lim := Clip3(1, 9 - P.LoopFilterSharpness, Lvl shr Shift)
    else
    begin
      Lim := Lvl shr Shift;
      if Lim < 1 then Lim := 1;
    end;
    C.Limit[Lvl] := Lim;
    C.BLimit[Lvl] := 2 * (Lvl + 2) + Lim;
    C.Thresh[Lvl] := Lvl shr 4;
  end;
  NumPlanes := NumPlanesOf(P);
  for Plane := 0 to NumPlanes - 1 do
  begin
    if not ((Plane = 0) or (P.LoopFilterLevel[1 + Plane] <> 0)) then Continue;
    if Plane = 0 then
    begin
      SubX := 0; SubY := 0;
    end
    else
    begin
      SubX := P.SubX; SubY := P.SubY;
    end;
    LfTx := P.LfTxSizes[Plane];
    Stride := Frame.Planes[Plane].Stride;
    for Pass := 0 to 1 do
    begin
      RowStep := 1 shl SubY;
      ColStep := 1 shl SubX;
      if Pass = 0 then
      begin
        Dx := 1; Dy := 0; St := 1; AlongSt := Stride;
      end
      else
      begin
        Dx := 0; Dy := 1; St := Stride; AlongSt := 1;
      end;
      Row := 0;
      while Row < P.MiRows do
      begin
        Col := 0;
        while Col < P.MiCols do
        begin
          (* 7.14.2 edge loop filter process *)
          X := Col * MI_SIZE;
          Y := Row * MI_SIZE;
          R := Row or SubY;
          Cc := Col or SubX;
          if (X >= P.FrameWidth) or (Y >= P.FrameHeight) or
             ((Pass = 0) and (X = 0)) or ((Pass = 1) and (Y = 0)) then
          begin
            Inc(Col, ColStep);
            Continue;
          end;
          XP := X shr SubX;
          YP := Y shr SubY;
          PrevRow := R - (Dy shl SubY);
          PrevCol := Cc - (Dx shl SubX);
          MiSz := P.MiSizes[R * P.MiCols + Cc];
          TxSz := LfTx[(R shr SubY) * P.MiCols + (Cc shr SubX)];
          PlaneSize := Subsampled_Size[MiSz][SubX][SubY];
          Skip := P.Skips[R * P.MiCols + Cc] <> 0;
          if P.RefFrames0 <> nil then
            IsIntra := P.RefFrames0[R * P.MiCols + Cc] <= INTRA_FRAME
          else
            IsIntra := True;
          PrevTxSz := LfTx[(PrevRow shr SubY) * P.MiCols + (PrevCol shr SubX)];
          if PlaneSize = BLOCK_INVALID then
            IsBlockEdge := True
          else if Pass = 0 then
          begin
            IsBlockEdge := (XP mod Block_Width[PlaneSize]) = 0;
            IsTxEdge := (XP mod Tx_Width[TxSz]) = 0;
          end
          else
          begin
            IsBlockEdge := (YP mod Block_Height[PlaneSize]) = 0;
            IsTxEdge := (YP mod Tx_Height[TxSz]) = 0;
          end;
          ApplyFilter := IsTxEdge and (IsBlockEdge or not Skip or IsIntra);
          if ApplyFilter then
          begin
            (* 7.14.3 filter size *)
            if Pass = 0 then
            begin
              BaseSize := Tx_Width[PrevTxSz];
              if Tx_Width[TxSz] < BaseSize then BaseSize := Tx_Width[TxSz];
            end
            else
            begin
              BaseSize := Tx_Height[PrevTxSz];
              if Tx_Height[TxSz] < BaseSize then BaseSize := Tx_Height[TxSz];
            end;
            if Plane = 0 then
            begin
              if BaseSize > 16 then FilterSize := 16 else FilterSize := BaseSize;
            end
            else
            begin
              if BaseSize > 8 then FilterSize := 8 else FilterSize := BaseSize;
            end;
            (* robustness only (never triggers for conformant streams): keep every
               tap inside the plane buffer *)
            if Pass = 0 then
            begin
              Back := XP;
              Fwd := Frame.Planes[Plane].Width - XP;
            end
            else
            begin
              Back := YP;
              Fwd := Frame.Planes[Plane].Height - YP;
            end;
            if (FilterSize = 16) and ((Back < 7) or (Fwd < 7)) then FilterSize := 8;
            if (FilterSize = 8) and ((Back < 4) or (Fwd < 4)) then FilterSize := 4;
            if (Back < 2) or (Fwd < 2) then FilterSize := 0;
            if (FilterSize <> 0) and (Pass = 0) and (YP + MI_SIZE > Frame.Planes[Plane].Height) then
              FilterSize := 0;
            if (FilterSize <> 0) and (Pass = 1) and (XP + MI_SIZE > Frame.Planes[Plane].Width) then
              FilterSize := 0;
            (* 7.14.4 *)
            if FilterSize = 0 then
              Lvl := 0
            else
              Lvl := LfLevel(P, R, Cc, Plane, Pass);
            if (Lvl = 0) and (FilterSize <> 0) then
              Lvl := LfLevel(P, PrevRow, PrevCol, Plane, Pass);
            if Lvl > 0 then
            begin
              LimitBd := C.Limit[Lvl] shl BdShift;
              BlimitBd := C.BLimit[Lvl] shl BdShift;
              ThreshBd := C.Thresh[Lvl] shl BdShift;
              Pos := NativeInt(YP) * Stride + XP;
              for I := 0 to MI_SIZE - 1 do
              begin
                LfSample(Frame.Planes[Plane].Data, Pos, St, Plane, FilterSize,
                  LimitBd, BlimitBd, ThreshBd, C);
                Inc(Pos, AlongSt);
              end;
            end;
          end;
          Inc(Col, ColStep);
        end;
        Inc(Row, RowStep);
      end;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* 7.15 CDEF                                                              *)

(* 7.15.2 direction process on the luma 8x8 block at (X0, Y0) *)
procedure CdefDirection(const D: TAv1Samples; Stride: Integer; X0, Y0, BdShift: Integer;
  out YDir, Variance: Integer);
var
  Cost: array[0..7] of Integer;
  Partial: array[0..7, 0..14] of Integer;
  I, J, X, BestCost: Integer;
  Base: NativeInt;
begin
  FillChar(Cost, SizeOf(Cost), 0);
  FillChar(Partial, SizeOf(Partial), 0);
  for I := 0 to 7 do
  begin
    Base := NativeInt(Y0 + I) * Stride + X0;
    for J := 0 to 7 do
    begin
      X := (D[Base + J] shr BdShift) - 128;
      Inc(Partial[0][I + J], X);
      Inc(Partial[1][I + J div 2], X);
      Inc(Partial[2][I], X);
      Inc(Partial[3][3 + I - J div 2], X);
      Inc(Partial[4][7 + I - J], X);
      Inc(Partial[5][3 - I div 2 + J], X);
      Inc(Partial[6][J], X);
      Inc(Partial[7][I div 2 + J], X);
    end;
  end;
  for I := 0 to 7 do
  begin
    Inc(Cost[2], Partial[2][I] * Partial[2][I]);
    Inc(Cost[6], Partial[6][I] * Partial[6][I]);
  end;
  Cost[2] := Cost[2] * Div_Table[8];
  Cost[6] := Cost[6] * Div_Table[8];
  for I := 0 to 6 do
  begin
    Inc(Cost[0], (Partial[0][I] * Partial[0][I] + Partial[0][14 - I] * Partial[0][14 - I]) *
      Div_Table[I + 1]);
    Inc(Cost[4], (Partial[4][I] * Partial[4][I] + Partial[4][14 - I] * Partial[4][14 - I]) *
      Div_Table[I + 1]);
  end;
  Inc(Cost[0], Partial[0][7] * Partial[0][7] * Div_Table[8]);
  Inc(Cost[4], Partial[4][7] * Partial[4][7] * Div_Table[8]);
  I := 1;
  while I < 8 do
  begin
    for J := 0 to 4 do
      Inc(Cost[I], Partial[I][3 + J] * Partial[I][3 + J]);
    Cost[I] := Cost[I] * Div_Table[8];
    for J := 0 to 2 do
      Inc(Cost[I], (Partial[I][J] * Partial[I][J] + Partial[I][10 - J] * Partial[I][10 - J]) *
        Div_Table[2 * J + 2]);
    Inc(I, 2);
  end;
  BestCost := 0;
  YDir := 0;
  for I := 0 to 7 do
    if Cost[I] > BestCost then
    begin
      BestCost := Cost[I];
      YDir := I;
    end;
  Variance := (BestCost - Cost[(YDir + 4) and 7]) shr 10;
end;

type
  TCdefPad = record
    W, H, PW: Integer;     (* plane mi-area size, padded row stride *)
    Buf: TIntArr;          (* (H + 4) rows of PW = W + 4, border 2, CDEF_VERY_LARGE outside *)
  end;

procedure CdefBuildPad(const Pl: TAv1Plane; W, H: Integer; var Pad: TCdefPad);
var
  X, Y: Integer;
  Src, Dst: NativeInt;
begin
  Pad.W := W;
  Pad.H := H;
  Pad.PW := W + 4;
  SetLength(Pad.Buf, 0);
  SetLength(Pad.Buf, Pad.PW * (H + 4));
  for X := 0 to High(Pad.Buf) do
    Pad.Buf[X] := CDEF_VERY_LARGE;
  for Y := 0 to H - 1 do
  begin
    Src := NativeInt(Y) * Pl.Stride;
    Dst := NativeInt(Y + 2) * Pad.PW + 2;
    for X := 0 to W - 1 do
      Pad.Buf[Dst + X] := Pl.Data[Src + X];
  end;
end;

function CdefConstrain(Diff, Threshold, DampAdj: Integer): Integer;
var
  A: Integer;
begin
  if Diff < 0 then A := -Diff else A := Diff;
  Result := Threshold - (A shr DampAdj);
  if Result < 0 then Result := 0;
  if Result > A then Result := A;
  if Diff < 0 then Result := -Result;
end;

type
  (* weight * constrain(diff, threshold, dampingAdj) tables, index diff + MaxV,
     made on first use per (threshold, dampingAdj, weight) *)
  TCdefLuts = record
    MaxV: Integer;
    Tabs: array of TIntArr;
  end;

function CdefLut(var L: TCdefLuts; Thr, Adj, Weight: Integer): TIntArr;
var
  Key, D, A, V: Integer;
begin
  Key := ((Thr * 16) + Adj) * 5 + Weight;
  if Key >= Length(L.Tabs) then
    SetLength(L.Tabs, Key + 1);
  if L.Tabs[Key] = nil then
  begin
    SetLength(L.Tabs[Key], 2 * L.MaxV + 1);
    for D := -L.MaxV to L.MaxV do
    begin
      if D < 0 then A := -D else A := D;
      V := Thr - (A shr Adj);
      if V < 0 then V := 0;
      if V > A then V := A;
      if D < 0 then V := -V;
      L.Tabs[Key][D + L.MaxV] := Weight * V;
    end;
  end;
  Result := L.Tabs[Key];
end;

(* 7.15.3 filter process for one 8x8 (luma) block.
   12 taps: for k = 0..1 and sign -1/+1: primary (dir), secondary (dir + 2) and (dir - 2).
   constrain(diff, 0, adj) = 0, so a zero-strength tap group contributes nothing to the sum.
   Min/max (tracked as differences to x) only matter when both groups are active.
   Interior blocks skip the availability test. *)
procedure CdefFilterBlock(const Pad: TCdefPad; var Dst: TAv1Plane; X0, Y0, W, H: Integer;
  PriStr, SecStr, Damping, Dir, CoeffShift: Integer; Interior: Boolean; var L: TCdefLuts);
var
  I, J, Sum, X, D, V, Dx, Dn, PriAdj, SecAdj, PriIdx, PW, MaxV: Integer;
  OP0, OP1, OS0, OS1, OT0, OT1: Integer;
  Base, DstRow, Q: NativeInt;
  Buf, LP0, LP1, LS0, LS1: TIntArr;
begin
  PriIdx := (PriStr shr CoeffShift) and 1;
  PriAdj := 0;
  if PriStr <> 0 then
  begin
    PriAdj := Damping - FloorLog2(PriStr);
    if PriAdj < 0 then PriAdj := 0;
  end;
  SecAdj := 0;
  if SecStr <> 0 then
  begin
    SecAdj := Damping - FloorLog2(SecStr);
    if SecAdj < 0 then SecAdj := 0;
  end;
  MaxV := L.MaxV;
  if PriStr <> 0 then
  begin
    LP0 := CdefLut(L, PriStr, PriAdj, Cdef_Pri_Taps[PriIdx][0]);
    LP1 := CdefLut(L, PriStr, PriAdj, Cdef_Pri_Taps[PriIdx][1]);
  end;
  if SecStr <> 0 then
  begin
    LS0 := CdefLut(L, SecStr, SecAdj, Cdef_Sec_Taps[PriIdx][0]);
    LS1 := CdefLut(L, SecStr, SecAdj, Cdef_Sec_Taps[PriIdx][1]);
  end;
  PW := Pad.PW;
  OP0 := Cdef_Directions[Dir][0][0] * PW + Cdef_Directions[Dir][0][1];
  OP1 := Cdef_Directions[Dir][1][0] * PW + Cdef_Directions[Dir][1][1];
  OS0 := Cdef_Directions[(Dir + 2) and 7][0][0] * PW + Cdef_Directions[(Dir + 2) and 7][0][1];
  OS1 := Cdef_Directions[(Dir + 2) and 7][1][0] * PW + Cdef_Directions[(Dir + 2) and 7][1][1];
  OT0 := Cdef_Directions[(Dir - 2) and 7][0][0] * PW + Cdef_Directions[(Dir - 2) and 7][0][1];
  OT1 := Cdef_Directions[(Dir - 2) and 7][1][0] * PW + Cdef_Directions[(Dir - 2) and 7][1][1];
  Buf := Pad.Buf;
  for I := 0 to H - 1 do
  begin
    Base := NativeInt(Y0 + I + 2) * PW + X0 + 2;
    DstRow := NativeInt(Y0 + I) * Dst.Stride + X0;
    if (PriStr <> 0) and (SecStr <> 0) then
    begin
    if Interior then
    begin
      for J := 0 to W - 1 do
      begin
        Q := Base + J;
        X := Buf[Q];
        Sum := 0;
        Dx := 0;
        Dn := 0;
          D := Buf[Q + OP0] - X;
          Inc(Sum, LP0[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + -OP0] - X;
          Inc(Sum, LP0[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + OS0] - X;
          Inc(Sum, LS0[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + -OS0] - X;
          Inc(Sum, LS0[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + OT0] - X;
          Inc(Sum, LS0[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + -OT0] - X;
          Inc(Sum, LS0[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + OP1] - X;
          Inc(Sum, LP1[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + -OP1] - X;
          Inc(Sum, LP1[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + OS1] - X;
          Inc(Sum, LS1[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + -OS1] - X;
          Inc(Sum, LS1[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + OT1] - X;
          Inc(Sum, LS1[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
          D := Buf[Q + -OT1] - X;
          Inc(Sum, LS1[D + MaxV]);
          if D < Dn then Dn := D else if D > Dx then Dx := D;
        if Sum < 0 then
          Sum := -((8 - Sum) shr 4)    (* (8 + sum - 1) >> 4, arithmetic, for sum < 0 *)
        else
          Sum := (8 + Sum) shr 4;
        (* Clip3(min, max, x + sum) with min/max over x and the available taps *)
        if Sum < Dn then Sum := Dn else if Sum > Dx then Sum := Dx;
        Dst.Data[DstRow + J] := X + Sum;
      end;
    end
    else
    begin
      for J := 0 to W - 1 do
      begin
        Q := Base + J;
        X := Buf[Q];
        Sum := 0;
        Dx := 0;
        Dn := 0;
          V := Buf[Q + OP0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LP0[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + -OP0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LP0[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + OS0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS0[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + -OS0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS0[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + OT0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS0[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + -OT0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS0[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + OP1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LP1[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + -OP1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LP1[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + OS1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS1[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + -OS1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS1[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + OT1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS1[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
          V := Buf[Q + -OT1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS1[D + MaxV]);
            if D < Dn then Dn := D else if D > Dx then Dx := D;
          end;
        if Sum < 0 then
          Sum := -((8 - Sum) shr 4)    (* (8 + sum - 1) >> 4, arithmetic, for sum < 0 *)
        else
          Sum := (8 + Sum) shr 4;
        (* Clip3(min, max, x + sum) with min/max over x and the available taps *)
        if Sum < Dn then Sum := Dn else if Sum > Dx then Sum := Dx;
        Dst.Data[DstRow + J] := X + Sum;
      end;
    end;
    end
    else if PriStr <> 0 then
    begin
    if Interior then
    begin
      for J := 0 to W - 1 do
      begin
        Q := Base + J;
        X := Buf[Q];
        Sum := 0;
          D := Buf[Q + OP0] - X;
          Inc(Sum, LP0[D + MaxV]);
          D := Buf[Q + -OP0] - X;
          Inc(Sum, LP0[D + MaxV]);
          D := Buf[Q + OP1] - X;
          Inc(Sum, LP1[D + MaxV]);
          D := Buf[Q + -OP1] - X;
          Inc(Sum, LP1[D + MaxV]);
        if Sum < 0 then
          Sum := -((8 - Sum) shr 4)    (* (8 + sum - 1) >> 4, arithmetic, for sum < 0 *)
        else
          Sum := (8 + Sum) shr 4;
        (* only one tap group is active: its weights sum to 12 < 16, so x + sum
           stays inside [min, max] of the taps and the spec's clip is a no-op *)
        Dst.Data[DstRow + J] := X + Sum;
      end;
    end
    else
    begin
      for J := 0 to W - 1 do
      begin
        Q := Base + J;
        X := Buf[Q];
        Sum := 0;
          V := Buf[Q + OP0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LP0[D + MaxV]);
          end;
          V := Buf[Q + -OP0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LP0[D + MaxV]);
          end;
          V := Buf[Q + OP1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LP1[D + MaxV]);
          end;
          V := Buf[Q + -OP1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LP1[D + MaxV]);
          end;
        if Sum < 0 then
          Sum := -((8 - Sum) shr 4)    (* (8 + sum - 1) >> 4, arithmetic, for sum < 0 *)
        else
          Sum := (8 + Sum) shr 4;
        (* only one tap group is active: its weights sum to 12 < 16, so x + sum
           stays inside [min, max] of the taps and the spec's clip is a no-op *)
        Dst.Data[DstRow + J] := X + Sum;
      end;
    end;
    end
    else
    begin
    if Interior then
    begin
      for J := 0 to W - 1 do
      begin
        Q := Base + J;
        X := Buf[Q];
        Sum := 0;
          D := Buf[Q + OS0] - X;
          Inc(Sum, LS0[D + MaxV]);
          D := Buf[Q + -OS0] - X;
          Inc(Sum, LS0[D + MaxV]);
          D := Buf[Q + OT0] - X;
          Inc(Sum, LS0[D + MaxV]);
          D := Buf[Q + -OT0] - X;
          Inc(Sum, LS0[D + MaxV]);
          D := Buf[Q + OS1] - X;
          Inc(Sum, LS1[D + MaxV]);
          D := Buf[Q + -OS1] - X;
          Inc(Sum, LS1[D + MaxV]);
          D := Buf[Q + OT1] - X;
          Inc(Sum, LS1[D + MaxV]);
          D := Buf[Q + -OT1] - X;
          Inc(Sum, LS1[D + MaxV]);
        if Sum < 0 then
          Sum := -((8 - Sum) shr 4)    (* (8 + sum - 1) >> 4, arithmetic, for sum < 0 *)
        else
          Sum := (8 + Sum) shr 4;
        (* only one tap group is active: its weights sum to 12 < 16, so x + sum
           stays inside [min, max] of the taps and the spec's clip is a no-op *)
        Dst.Data[DstRow + J] := X + Sum;
      end;
    end
    else
    begin
      for J := 0 to W - 1 do
      begin
        Q := Base + J;
        X := Buf[Q];
        Sum := 0;
          V := Buf[Q + OS0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS0[D + MaxV]);
          end;
          V := Buf[Q + -OS0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS0[D + MaxV]);
          end;
          V := Buf[Q + OT0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS0[D + MaxV]);
          end;
          V := Buf[Q + -OT0];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS0[D + MaxV]);
          end;
          V := Buf[Q + OS1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS1[D + MaxV]);
          end;
          V := Buf[Q + -OS1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS1[D + MaxV]);
          end;
          V := Buf[Q + OT1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS1[D + MaxV]);
          end;
          V := Buf[Q + -OT1];
          if V <> CDEF_VERY_LARGE then
          begin
            D := V - X;
            Inc(Sum, LS1[D + MaxV]);
          end;
        if Sum < 0 then
          Sum := -((8 - Sum) shr 4)    (* (8 + sum - 1) >> 4, arithmetic, for sum < 0 *)
        else
          Sum := (8 + Sum) shr 4;
        (* only one tap group is active: its weights sum to 12 < 16, so x + sum
           stays inside [min, max] of the taps and the spec's clip is a no-op *)
        Dst.Data[DstRow + J] := X + Sum;
      end;
    end;
    end;
  end;
end;

procedure Av1CdefFrame(const P: TAv1PostParams; const Curr: TAv1Image; var Cdef: TAv1Image);
var
  Pads: array[0..2] of TCdefPad;
  NumPlanes, Plane, R, C, Idx, YDir, Variance, PriStr, SecStr, Dir, VarStr, Damping: Integer;
  CoeffShift, SubX, SubY, Mc: Integer;
  Skip, Any, Interior: Boolean;
  Luts: TCdefLuts;
begin
  Any := False;
  for Idx := 0 to High(P.CdefIdx) do
    if P.CdefIdx[Idx] >= 0 then
    begin
      Any := True;
      Break;
    end;
  if not Any then
  begin
    Cdef := Curr;  (* nothing filtered: CdefFrame = CurrFrame (shared, read only) *)
    Exit;
  end;
  CopyImageDeep(Curr, Cdef);
  NumPlanes := NumPlanesOf(P);
  for Plane := 0 to NumPlanes - 1 do
  begin
    if Plane = 0 then
    begin
      SubX := 0; SubY := 0;
    end
    else
    begin
      SubX := P.SubX; SubY := P.SubY;
    end;
    CdefBuildPad(Curr.Planes[Plane], (P.MiCols * MI_SIZE) shr SubX,
      (P.MiRows * MI_SIZE) shr SubY, Pads[Plane]);
  end;
  CoeffShift := P.BitDepth - 8;
  Mc := P.MiCols;
  Luts.MaxV := (1 shl P.BitDepth) - 1;
  R := 0;
  while R < P.MiRows do
  begin
    C := 0;
    while C < P.MiCols do
    begin
      Idx := P.CdefIdx[(R shr 4) * P.CdefCols + (C shr 4)];
      if Idx >= 0 then
      begin
        Skip := (P.Skips[R * Mc + C] <> 0) and (P.Skips[(R + 1) * Mc + C] <> 0) and
          (P.Skips[R * Mc + C + 1] <> 0) and (P.Skips[(R + 1) * Mc + C + 1] <> 0);
        if not Skip then
        begin
          (* every tap (up to 2 samples away) inside the mi area? *)
          Interior := (R > 0) and (C > 0) and (R + 2 < P.MiRows) and (C + 2 < P.MiCols);
          CdefDirection(Curr.Planes[0].Data, Curr.Planes[0].Stride, C * MI_SIZE, R * MI_SIZE,
            CoeffShift, YDir, Variance);
          PriStr := P.CdefYPriStrength[Idx] shl CoeffShift;
          SecStr := P.CdefYSecStrength[Idx] shl CoeffShift;
          if PriStr = 0 then Dir := 0 else Dir := YDir;
          if (Variance shr 6) <> 0 then
          begin
            VarStr := FloorLog2(Variance shr 6);
            if VarStr > 12 then VarStr := 12;
          end
          else
            VarStr := 0;
          if Variance <> 0 then
            PriStr := (PriStr * (4 + VarStr) + 8) shr 4
          else
            PriStr := 0;
          Damping := P.CdefDamping + CoeffShift;
          if (PriStr <> 0) or (SecStr <> 0) then
            CdefFilterBlock(Pads[0], Cdef.Planes[0], C * MI_SIZE, R * MI_SIZE, 8, 8,
              PriStr, SecStr, Damping, Dir, CoeffShift, Interior, Luts);
          if NumPlanes > 1 then
          begin
            PriStr := P.CdefUvPriStrength[Idx] shl CoeffShift;
            SecStr := P.CdefUvSecStrength[Idx] shl CoeffShift;
            if PriStr = 0 then Dir := 0 else Dir := Cdef_Uv_Dir[P.SubX][P.SubY][YDir];
            Damping := P.CdefDamping + CoeffShift - 1;
            if (PriStr <> 0) or (SecStr <> 0) then
              for Plane := 1 to 2 do
                CdefFilterBlock(Pads[Plane], Cdef.Planes[Plane], (C * MI_SIZE) shr P.SubX,
                  (R * MI_SIZE) shr P.SubY, 8 shr P.SubX, 8 shr P.SubY,
                  PriStr, SecStr, Damping, Dir, CoeffShift, Interior, Luts);
          end;
        end;
      end;
      Inc(C, 2);
    end;
    Inc(R, 2);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* 7.16 upscaling                                                         *)

(* Upscales the rows of every plane; when BordersOnly, only the rows loop restoration
   can read from UpscaledCurrFrame (2 rows above and below each 64-row stripe) are
   computed and the others are left 0 (see the note after decode_frame_wrapup). *)
procedure SuperresUpscaleRows(const P: TAv1PostParams; const Src: TAv1Image; var Dst: TAv1Image;
  BordersOnly: Boolean);
var
  NumPlanes, Plane, SubX, SubY, DownW, UpW, PlaneH, StepX, Err, InitialSubpelX: Integer;
  MiW, MaxX, X, Y, K, SrcX, SrcXPx, Sum, MaxV, StripeStart, StripeEnd, StripeNum, F: Integer;
  PxPos, Phase, RowBuf: TIntArr;
  Need: array of Boolean;
  SrcRow, DstRow: NativeInt;
  Pad0, Len, First, Last: Integer;
begin
  Dst := Src;
  Dst.Width := P.UpscaledWidth;
  Dst.Height := P.FrameHeight;
  NumPlanes := NumPlanesOf(P);
  MaxV := (1 shl P.BitDepth) - 1;
  for Plane := 0 to 2 do
  begin
    if Plane >= NumPlanes then
    begin
      Av1InitPlane(Dst.Planes[Plane], 0, 0);
      Continue;
    end;
    if Plane > 0 then
    begin
      SubX := P.SubX; SubY := P.SubY;
    end
    else
    begin
      SubX := 0; SubY := 0;
    end;
    DownW := Round2(P.FrameWidth, SubX);
    UpW := Round2(P.UpscaledWidth, SubX);
    PlaneH := Round2(P.FrameHeight, SubY);
    Av1InitPlane(Dst.Planes[Plane], UpW, PlaneH);
    if (UpW <= 0) or (PlaneH <= 0) then Continue;
    StepX := ((DownW shl SUPERRES_SCALE_BITS) + (UpW div 2)) div UpW;
    Err := (UpW * StepX) - (DownW shl SUPERRES_SCALE_BITS);
    InitialSubpelX :=
      (-((UpW - DownW) shl (SUPERRES_SCALE_BITS - 1)) + UpW div 2) div UpW +
      (1 shl (SUPERRES_EXTRA_BITS - 1)) - Err div 2;
    InitialSubpelX := InitialSubpelX and SUPERRES_SCALE_MASK;
    MiW := P.MiCols shr SubX;
    MaxX := MiW * MI_SIZE - 1;
    SetLength(PxPos, UpW);
    SetLength(Phase, UpW);
    for X := 0 to UpW - 1 do
    begin
      SrcX := -(1 shl SUPERRES_SCALE_BITS) + InitialSubpelX + X * StepX;
      SrcXPx := Sar(SrcX, SUPERRES_SCALE_BITS);
      PxPos[X] := SrcXPx - SUPERRES_FILTER_OFFSET;
      Phase[X] := (SrcX and SUPERRES_SCALE_MASK) shr SUPERRES_EXTRA_BITS;
    end;
    (* rows to compute *)
    SetLength(Need, 0);
    SetLength(Need, PlaneH);
    if BordersOnly then
    begin
      StripeNum := 0;
      while True do
      begin
        StripeStart := Sar(-8 + StripeNum * 64, SubY);
        StripeEnd := StripeStart + (64 shr SubY) - 1;
        if StripeStart > PlaneH - 1 then Break;
        for Y := StripeStart - 2 to StripeStart - 1 do
          if (Y >= 0) and (Y < PlaneH) then Need[Y] := True;
        for Y := StripeEnd + 1 to StripeEnd + 2 do
          if (Y >= 0) and (Y < PlaneH) then Need[Y] := True;
        Inc(StripeNum);
      end;
    end
    else
      for Y := 0 to PlaneH - 1 do
        Need[Y] := True;
    (* source row buffer: index sampleX + Pad0, clamped to [0, MaxX] by replication *)
    Pad0 := 8;
    if -PxPos[0] + 8 > Pad0 then Pad0 := -PxPos[0] + 8;
    Len := MaxX + 1;
    if PxPos[UpW - 1] + 8 > Len then Len := PxPos[UpW - 1] + 8;
    SetLength(RowBuf, 0);
    SetLength(RowBuf, Pad0 + Len);
    First := Pad0;
    Last := Pad0 + MaxX;
    for Y := 0 to PlaneH - 1 do
    begin
      if not Need[Y] then Continue;
      SrcRow := NativeInt(Y) * Src.Planes[Plane].Stride;
      for X := 0 to MaxX do
        RowBuf[Pad0 + X] := Src.Planes[Plane].Data[SrcRow + X];
      for X := 0 to First - 1 do
        RowBuf[X] := RowBuf[First];
      for X := Last + 1 to High(RowBuf) do
        RowBuf[X] := RowBuf[Last];
      DstRow := NativeInt(Y) * Dst.Planes[Plane].Stride;
      for X := 0 to UpW - 1 do
      begin
        F := Phase[X];
        K := PxPos[X] + Pad0;
        Sum := RowBuf[K] * Upscale_Filter[F][0] + RowBuf[K + 1] * Upscale_Filter[F][1] +
          RowBuf[K + 2] * Upscale_Filter[F][2] + RowBuf[K + 3] * Upscale_Filter[F][3] +
          RowBuf[K + 4] * Upscale_Filter[F][4] + RowBuf[K + 5] * Upscale_Filter[F][5] +
          RowBuf[K + 6] * Upscale_Filter[F][6] + RowBuf[K + 7] * Upscale_Filter[F][7] +
          (1 shl (FILTER_BITS - 1));
        (* Clip1(Round2(sum, FILTER_BITS)); a negative sum clips to 0 *)
        if Sum < 0 then
          Sum := 0
        else
        begin
          Sum := Sum shr FILTER_BITS;
          if Sum > MaxV then Sum := MaxV;
        end;
        Dst.Planes[Plane].Data[DstRow + X] := Sum;
      end;
    end;
  end;
end;

procedure Av1SuperresUpscale(const P: TAv1PostParams; const Src: TAv1Image; var Dst: TAv1Image);
begin
  SuperresUpscaleRows(P, Src, Dst, False);
end;

(* ---------------------------------------------------------------------- *)
(* 7.17 loop restoration                                                  *)

type
  TLrCtx = record
    BitDepth: Integer;
    MaxV: Integer;
    Win: TIntArr;         (* source window, (h + 6) rows of (w + 6) *)
    WinW: Integer;
    Inter: TIntArr;       (* Wiener intermediate *)
    SumA, SumB: TIntArr;  (* vertical box sums *)
    AA, BB: TIntArr;      (* A and B, (h + 2) x (w + 2) *)
    Flt0, Flt1: TIntArr;  (* h x w *)
    A2Lut: array[0..255] of Integer;
  end;

procedure EnsureLen(var A: TIntArr; N: Integer);
begin
  if Length(A) < N then
  begin
    SetLength(A, 0);
    SetLength(A, N);
  end;
end;

(* builds the window of get_source_sample values for x in X0-3..X0+W+2, y in Y0-3..Y0+H+2 *)
procedure LrBuildWindow(var C: TLrCtx; const UpCurr, UpCdef: TAv1Plane;
  X0, Y0, W, H, PlaneEndX, PlaneEndY, StripeStartY, StripeEndY: Integer);
var
  R, Cc, YY, XX, WW: Integer;
  SrcRow, DstRow: NativeInt;
  FromCurr: Boolean;
begin
  WW := W + 6;
  C.WinW := WW;
  EnsureLen(C.Win, WW * (H + 6));
  for R := 0 to H + 5 do
  begin
    YY := Y0 + R - 3;
    if YY > PlaneEndY then YY := PlaneEndY;
    if YY < 0 then YY := 0;
    FromCurr := False;
    if YY < StripeStartY then
    begin
      if YY < StripeStartY - 2 then YY := StripeStartY - 2;
      FromCurr := True;
    end
    else if YY > StripeEndY then
    begin
      if YY > StripeEndY + 2 then YY := StripeEndY + 2;
      FromCurr := True;
    end;
    DstRow := NativeInt(R) * WW;
    if FromCurr then
    begin
      SrcRow := NativeInt(YY) * UpCurr.Stride;
      for Cc := 0 to WW - 1 do
      begin
        XX := X0 + Cc - 3;
        if XX > PlaneEndX then XX := PlaneEndX;
        if XX < 0 then XX := 0;
        C.Win[DstRow + Cc] := UpCurr.Data[SrcRow + XX];
      end;
    end
    else
    begin
      SrcRow := NativeInt(YY) * UpCdef.Stride;
      for Cc := 0 to WW - 1 do
      begin
        XX := X0 + Cc - 3;
        if XX > PlaneEndX then XX := PlaneEndX;
        if XX < 0 then XX := 0;
        C.Win[DstRow + Cc] := UpCdef.Data[SrcRow + XX];
      end;
    end;
  end;
end;

(* 7.17.4 Wiener filter on the window *)
procedure LrWiener(var C: TLrCtx; var Lr: TAv1Plane; X0, Y0, W, H: Integer;
  const Coeffs: TAv1ShortInts; CoefOfs: Integer);
var
  VF, HF: array[0..6] of Integer;
  I, R, Cc, S, Offset, Limit, Round0, Round1, V, WW, Lo, Hi, Half0, Half1: Integer;
  Src, Dst: NativeInt;
begin
  (* Wiener coefficient process; vfilter from [0], hfilter from [1] *)
  VF[3] := 128;
  HF[3] := 128;
  for I := 0 to 2 do
  begin
    VF[I] := Coeffs[CoefOfs + I];
    VF[6 - I] := VF[I];
    Dec(VF[3], 2 * VF[I]);
    HF[I] := Coeffs[CoefOfs + 3 + I];
    HF[6 - I] := HF[I];
    Dec(HF[3], 2 * HF[I]);
  end;
  (* rounding variables, isCompound = 0 *)
  Round0 := 3;
  Round1 := 11;
  if C.BitDepth = 12 then
  begin
    Round0 := 5;
    Round1 := 9;
  end;
  Offset := 1 shl (C.BitDepth + FILTER_BITS - Round0 - 1);
  Limit := (1 shl (C.BitDepth + 1 + FILTER_BITS - Round0)) - 1;
  Lo := -Offset;
  Hi := Limit - Offset;
  Half0 := 1 shl (Round0 - 1);
  Half1 := 1 shl (Round1 - 1);
  WW := C.WinW;
  EnsureLen(C.Inter, W * (H + 6));
  for R := 0 to H + 5 do
  begin
    Src := NativeInt(R) * WW;
    Dst := NativeInt(R) * W;
    for Cc := 0 to W - 1 do
    begin
      S := HF[0] * C.Win[Src + Cc] + HF[1] * C.Win[Src + Cc + 1] + HF[2] * C.Win[Src + Cc + 2] +
        HF[3] * C.Win[Src + Cc + 3] + HF[4] * C.Win[Src + Cc + 4] + HF[5] * C.Win[Src + Cc + 5] +
        HF[6] * C.Win[Src + Cc + 6];
      V := S + Half0;
      if V >= 0 then V := V shr Round0 else V := not ((not V) shr Round0);
      if V < Lo then V := Lo else if V > Hi then V := Hi;
      C.Inter[Dst + Cc] := V;
    end;
  end;
  for R := 0 to H - 1 do
  begin
    Src := NativeInt(R) * W;
    Dst := NativeInt(Y0 + R) * Lr.Stride + X0;
    for Cc := 0 to W - 1 do
    begin
      S := VF[0] * C.Inter[Src + Cc] + VF[1] * C.Inter[Src + W + Cc] +
        VF[2] * C.Inter[Src + 2 * W + Cc] + VF[3] * C.Inter[Src + 3 * W + Cc] +
        VF[4] * C.Inter[Src + 4 * W + Cc] + VF[5] * C.Inter[Src + 5 * W + Cc] +
        VF[6] * C.Inter[Src + 6 * W + Cc];
      (* Clip1(Round2(s, InterRound1)); negative values clip to 0 *)
      V := S + Half1;
      if V < 0 then V := 0
      else
      begin
        V := V shr Round1;
        if V > C.MaxV then V := C.MaxV;
      end;
      Lr.Data[Dst + Cc] := V;
    end;
  end;
end;

(* 7.17.3 box filter process: F (W x H) from the window. Y0 gives row parity. *)
procedure LrBoxFilter(var C: TLrCtx; var F: TIntArr; Y0, W, H, SetIdx, Pass: Integer);
var
  R, Eps, N, N2E, S, I, J, Dy, A, B, D, Pp, Z, A2, OneOverN, Shift, V, WW, AW: Integer;
  Base, Idx: NativeInt;
  ShA, ShB, SA, SB: Integer;
  B2: Int64;
  Ca, Cb: Integer;
begin
  R := Sgr_Params[SetIdx][Pass * 2];
  if R = 0 then Exit;
  Eps := Sgr_Params[SetIdx][Pass * 2 + 1];
  N := (2 * R + 1) * (2 * R + 1);
  N2E := N * N * Eps;
  S := ((1 shl SGRPROJ_MTABLE_BITS) + N2E div 2) div N2E;
  OneOverN := ((1 shl SGRPROJ_RECIP_BITS) + (N div 2)) div N;
  WW := C.WinW;
  AW := W + 2;
  ShA := 2 * (C.BitDepth - 8);
  ShB := C.BitDepth - 8;
  (* vertical sums for grid rows i = -1..H (index i + 1), all window columns *)
  EnsureLen(C.SumA, (H + 2) * WW);
  EnsureLen(C.SumB, (H + 2) * WW);
  EnsureLen(C.AA, (H + 2) * AW);
  EnsureLen(C.BB, (H + 2) * AW);
  for I := -1 to H do
  begin
    if (Pass = 0) and (((Y0 + I) and 1) = 0) then Continue;  (* only odd rows used *)
    Idx := NativeInt(I + 1) * WW;
    for J := 0 to WW - 1 do
    begin
      A := 0;
      B := 0;
      for Dy := -R to R do
      begin
        V := C.Win[NativeInt(I + 3 + Dy) * WW + J];
        Inc(A, V * V);
        Inc(B, V);
      end;
      C.SumA[Idx + J] := A;
      C.SumB[Idx + J] := B;
    end;
    (* horizontal running box sums over window columns j + 3 - r .. j + 3 + r *)
    SA := 0;
    SB := 0;
    Base := Idx + 2 - R;   (* first column of the box for j = -1 *)
    for Dy := 0 to 2 * R - 1 do
    begin
      Inc(SA, C.SumA[Base + Dy]);
      Inc(SB, C.SumB[Base + Dy]);
    end;
    for J := -1 to W do
    begin
      Inc(SA, C.SumA[Base + 2 * R]);
      Inc(SB, C.SumB[Base + 2 * R]);
      A := SA;
      B := SB;
      Dec(SA, C.SumA[Base]);
      Dec(SB, C.SumB[Base]);
      Inc(Base);
      (* sums are >= 0, so Round2 is a plain shift *)
      if ShA > 0 then
      begin
        A := (A + (1 shl (ShA - 1))) shr ShA;
        D := (B + (1 shl (ShB - 1))) shr ShB;
      end
      else
        D := B;
      Pp := A * N - D * D;
      if Pp < 0 then Pp := 0;
      Z := Integer((Int64(Pp) * S + (1 shl (SGRPROJ_MTABLE_BITS - 1))) shr SGRPROJ_MTABLE_BITS);
      if Z >= 255 then
        A2 := 256
      else
        A2 := C.A2Lut[Z];
      B2 := Int64((1 shl SGRPROJ_SGR_BITS) - A2) * B * OneOverN;
      C.AA[NativeInt(I + 1) * AW + J + 1] := A2;
      C.BB[NativeInt(I + 1) * AW + J + 1] := Integer((B2 + (1 shl (SGRPROJ_RECIP_BITS - 1))) shr SGRPROJ_RECIP_BITS);
    end;
  end;
  EnsureLen(F, W * H);
  for I := 0 to H - 1 do
  begin
    Shift := 5;
    if (Pass = 0) and (((Y0 + I) and 1) <> 0) then Shift := 4;
    for J := 0 to W - 1 do
    begin
      Idx := NativeInt(I + 1) * AW + J + 1;
      if Pass = 0 then
      begin
        if ((Y0 + I) and 1) <> 0 then
        begin
          (* rows i-1 and i+1 are even: weight 0; only row i (odd) *)
          Ca := 6 * C.AA[Idx] + 5 * (C.AA[Idx - 1] + C.AA[Idx + 1]);
          Cb := 6 * C.BB[Idx] + 5 * (C.BB[Idx - 1] + C.BB[Idx + 1]);
        end
        else
        begin
          Ca := 6 * (C.AA[Idx - AW] + C.AA[Idx + AW]) +
            5 * (C.AA[Idx - AW - 1] + C.AA[Idx - AW + 1] + C.AA[Idx + AW - 1] + C.AA[Idx + AW + 1]);
          Cb := 6 * (C.BB[Idx - AW] + C.BB[Idx + AW]) +
            5 * (C.BB[Idx - AW - 1] + C.BB[Idx - AW + 1] + C.BB[Idx + AW - 1] + C.BB[Idx + AW + 1]);
        end;
      end
      else
      begin
        Ca := 4 * (C.AA[Idx] + C.AA[Idx - 1] + C.AA[Idx + 1] + C.AA[Idx - AW] + C.AA[Idx + AW]) +
          3 * (C.AA[Idx - AW - 1] + C.AA[Idx - AW + 1] + C.AA[Idx + AW - 1] + C.AA[Idx + AW + 1]);
        Cb := 4 * (C.BB[Idx] + C.BB[Idx - 1] + C.BB[Idx + 1] + C.BB[Idx - AW] + C.BB[Idx + AW]) +
          3 * (C.BB[Idx - AW - 1] + C.BB[Idx - AW + 1] + C.BB[Idx + AW - 1] + C.BB[Idx + AW + 1]);
      end;
      V := Ca * C.Win[NativeInt(I + 3) * WW + J + 3] + Cb;   (* >= 0 *)
      F[NativeInt(I) * W + J] := (V + (1 shl (SGRPROJ_SGR_BITS + Shift - SGRPROJ_RST_BITS - 1))) shr
        (SGRPROJ_SGR_BITS + Shift - SGRPROJ_RST_BITS);
    end;
  end;
end;

(* 7.17.2 self guided filter *)
procedure LrSelfGuided(var C: TLrCtx; var Lr: TAv1Plane; X0, Y0, W, H, SetIdx, W0, W1: Integer);
var
  W2, R0, R1, I, J, U, V: Integer;
  Dst: NativeInt;
begin
  LrBoxFilter(C, C.Flt0, Y0, W, H, SetIdx, 0);
  LrBoxFilter(C, C.Flt1, Y0, W, H, SetIdx, 1);
  W2 := (1 shl SGRPROJ_PRJ_BITS) - W0 - W1;
  R0 := Sgr_Params[SetIdx][0];
  R1 := Sgr_Params[SetIdx][2];
  for I := 0 to H - 1 do
  begin
    Dst := NativeInt(Y0 + I) * Lr.Stride + X0;
    for J := 0 to W - 1 do
    begin
      U := C.Win[NativeInt(I + 3) * C.WinW + J + 3] shl SGRPROJ_RST_BITS;
      V := W1 * U;
      if R0 <> 0 then
        Inc(V, W0 * C.Flt0[NativeInt(I) * W + J])
      else
        Inc(V, W0 * U);
      if R1 <> 0 then
        Inc(V, W2 * C.Flt1[NativeInt(I) * W + J])
      else
        Inc(V, W2 * U);
      (* Clip1(Round2(v, SGRPROJ_RST_BITS + SGRPROJ_PRJ_BITS)); negative clips to 0 *)
      V := V + (1 shl (SGRPROJ_RST_BITS + SGRPROJ_PRJ_BITS - 1));
      if V < 0 then V := 0
      else
      begin
        V := V shr (SGRPROJ_RST_BITS + SGRPROJ_PRJ_BITS);
        if V > C.MaxV then V := C.MaxV;
      end;
      Lr.Data[Dst + J] := V;
    end;
  end;
end;

procedure CropCopy(const P: TAv1PostParams; const Src: TAv1Image; var Dst: TAv1Image);
var
  Plane, Y, X, W, H: Integer;
  S, D: NativeInt;
begin
  Dst := Src;
  Av1InitImage(Dst, P.UpscaledWidth, P.FrameHeight, P.BitDepth, P.Mono, P.SubX, P.SubY);
  Dst.ColorPrimaries := Src.ColorPrimaries;
  Dst.TransferCharacteristics := Src.TransferCharacteristics;
  Dst.MatrixCoefficients := Src.MatrixCoefficients;
  Dst.FullRange := Src.FullRange;
  Dst.ChromaSamplePosition := Src.ChromaSamplePosition;
  for Plane := 0 to NumPlanesOf(P) - 1 do
  begin
    W := Dst.Planes[Plane].Width;
    H := Dst.Planes[Plane].Height;
    for Y := 0 to H - 1 do
    begin
      S := NativeInt(Y) * Src.Planes[Plane].Stride;
      D := NativeInt(Y) * Dst.Planes[Plane].Stride;
      for X := 0 to W - 1 do
        Dst.Planes[Plane].Data[D + X] := Src.Planes[Plane].Data[S + X];
    end;
  end;
end;

procedure Av1LoopRestoreFrame(const P: TAv1PostParams; const UpCurr, UpCdef: TAv1Image;
  var Lr: TAv1Image);
var
  C: TLrCtx;
  Plane, SubX, SubY, UnitSize, UnitRows, UnitCols, PlaneEndX, PlaneEndY: Integer;
  StripeNum, StripeStartY, StripeEndY, Y0, Y1, X0, X1, UnitRow, UnitCol, Unit_, RType: Integer;
  Z: Integer;
  UsesLr: Boolean;
begin
  CropCopy(P, UpCdef, Lr);
  UsesLr := False;
  for Plane := 0 to NumPlanesOf(P) - 1 do
    if P.FrameRestorationType[Plane] <> AV1_RESTORE_NONE then UsesLr := True;
  if not UsesLr then Exit;
  C.BitDepth := P.BitDepth;
  C.MaxV := (1 shl P.BitDepth) - 1;
  for Z := 0 to 255 do
    if Z = 0 then
      C.A2Lut[Z] := 1
    else
      C.A2Lut[Z] := ((Z shl SGRPROJ_SGR_BITS) + (Z div 2)) div (Z + 1);
  for Plane := 0 to NumPlanesOf(P) - 1 do
  begin
    if P.FrameRestorationType[Plane] = AV1_RESTORE_NONE then Continue;
    if Plane = 0 then
    begin
      SubX := 0; SubY := 0;
    end
    else
    begin
      SubX := P.SubX; SubY := P.SubY;
    end;
    UnitSize := P.LoopRestorationSize[Plane];
    if UnitSize <= 0 then Fail('bad LoopRestorationSize');
    UnitRows := Av1CountUnitsInFrame(UnitSize, Round2(P.FrameHeight, SubY));
    UnitCols := Av1CountUnitsInFrame(UnitSize, Round2(P.UpscaledWidth, SubX));
    if Length(P.LrType[Plane]) < UnitRows * UnitCols then Fail('LR unit arrays too small');
    PlaneEndX := Round2(P.UpscaledWidth, SubX) - 1;
    PlaneEndY := Round2(P.FrameHeight, SubY) - 1;
    StripeNum := 0;
    while True do
    begin
      StripeStartY := Sar(-8 + StripeNum * 64, SubY);
      StripeEndY := StripeStartY + (64 shr SubY) - 1;
      if StripeStartY > PlaneEndY then Break;
      Y0 := StripeStartY;
      if Y0 < 0 then Y0 := 0;
      Y1 := StripeEndY;
      if Y1 > PlaneEndY then Y1 := PlaneEndY;
      UnitRow := (Y0 + (8 shr SubY)) div UnitSize;
      if UnitRow > UnitRows - 1 then UnitRow := UnitRows - 1;
      for UnitCol := 0 to UnitCols - 1 do
      begin
        X0 := UnitCol * UnitSize;
        if X0 > PlaneEndX then Break;
        if UnitCol = UnitCols - 1 then
          X1 := PlaneEndX
        else
        begin
          X1 := X0 + UnitSize - 1;
          if X1 > PlaneEndX then X1 := PlaneEndX;
        end;
        Unit_ := UnitRow * UnitCols + UnitCol;
        RType := P.LrType[Plane][Unit_];
        if RType = AV1_RESTORE_WIENER then
        begin
          LrBuildWindow(C, UpCurr.Planes[Plane], UpCdef.Planes[Plane], X0, Y0, X1 - X0 + 1,
            Y1 - Y0 + 1, PlaneEndX, PlaneEndY, StripeStartY, StripeEndY);
          LrWiener(C, Lr.Planes[Plane], X0, Y0, X1 - X0 + 1, Y1 - Y0 + 1,
            P.LrWiener[Plane], Unit_ * 6);
        end
        else if RType = AV1_RESTORE_SGRPROJ then
        begin
          LrBuildWindow(C, UpCurr.Planes[Plane], UpCdef.Planes[Plane], X0, Y0, X1 - X0 + 1,
            Y1 - Y0 + 1, PlaneEndX, PlaneEndY, StripeStartY, StripeEndY);
          LrSelfGuided(C, Lr.Planes[Plane], X0, Y0, X1 - X0 + 1, Y1 - Y0 + 1,
            P.LrSgrSet[Plane][Unit_] and 15, P.LrSgrXqd[Plane][Unit_ * 2],
            P.LrSgrXqd[Plane][Unit_ * 2 + 1]);
        end;
      end;
      Inc(StripeNum);
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)

procedure CheckArr(Len, Need: Integer; const Name: string);
begin
  if Len < Need then Fail('post filter input ' + Name + ' too small');
end;

procedure Av1PostProcess(var P: TAv1PostParams; var Frame: TAv1Image);
var
  N, Plane, SubX, SubY, NumPlanes: Integer;
  Cdef, UpCdef, UpCurr, Lr: TAv1Image;
  UsesLr: Boolean;
begin
  if not (P.BitDepth in [8, 10, 12]) then Fail('bad bit depth');
  if (P.SubX < 0) or (P.SubX > 1) or (P.SubY < 0) or (P.SubY > 1) or (P.SubY > P.SubX) then
    Fail('bad subsampling');
  if (P.FrameWidth <= 0) or (P.FrameHeight <= 0) or (P.UpscaledWidth < P.FrameWidth) then
    Fail('bad frame size');
  if (P.MiCols * MI_SIZE < P.FrameWidth) or (P.MiRows * MI_SIZE < P.FrameHeight) or
     (P.MiCols and 1 <> 0) or (P.MiRows and 1 <> 0) then
    Fail('bad MiRows/MiCols');
  N := P.MiRows * P.MiCols;
  CheckArr(Length(P.MiSizes), N, 'MiSizes');
  CheckArr(Length(P.Skips), N, 'Skips');
  CheckArr(Length(P.SegmentIds), N, 'SegmentIds');
  if P.YModes <> nil then CheckArr(Length(P.YModes), N, 'YModes');
  if P.RefFrames0 <> nil then CheckArr(Length(P.RefFrames0), N, 'RefFrames0');
  if P.DeltaLFs <> nil then CheckArr(Length(P.DeltaLFs), N * 4, 'DeltaLFs');
  P.CdefCols := (P.MiCols + 15) shr 4;
  P.CdefRows := (P.MiRows + 15) shr 4;
  CheckArr(Length(P.CdefIdx), P.CdefCols * P.CdefRows, 'CdefIdx');
  NumPlanes := NumPlanesOf(P);
  for Plane := 0 to NumPlanes - 1 do
  begin
    if Plane = 0 then
    begin
      SubX := 0; SubY := 0;
    end
    else
    begin
      SubX := P.SubX; SubY := P.SubY;
    end;
    CheckArr(Length(P.LfTxSizes[Plane]), N, 'LfTxSizes');
    if (Frame.Planes[Plane].Width < (P.MiCols * MI_SIZE) shr SubX) or
       (Frame.Planes[Plane].Height < (P.MiRows * MI_SIZE) shr SubY) or
       (Frame.Planes[Plane].Stride < Frame.Planes[Plane].Width) or
       (Length(Frame.Planes[Plane].Data) < Frame.Planes[Plane].Stride * Frame.Planes[Plane].Height) then
      Fail('post filter frame buffer too small');
  end;
  for N := 0 to High(P.MiSizes) do
    if P.MiSizes[N] >= BLOCK_INVALID then Fail('bad MiSize');
  for Plane := 0 to NumPlanes - 1 do
    for N := 0 to High(P.LfTxSizes[Plane]) do
      if P.LfTxSizes[Plane][N] > 18 then Fail('bad tx size');
  for N := 0 to High(P.CdefIdx) do
    if P.CdefIdx[N] > 7 then Fail('bad cdef_idx');
  for N := 0 to 7 do
    if (P.CdefYPriStrength[N] < 0) or (P.CdefYPriStrength[N] > 15) or
       (P.CdefUvPriStrength[N] < 0) or (P.CdefUvPriStrength[N] > 15) or
       (P.CdefYSecStrength[N] < 0) or (P.CdefYSecStrength[N] > 4) or
       (P.CdefUvSecStrength[N] < 0) or (P.CdefUvSecStrength[N] > 4) then
      Fail('bad cdef strength');
  if (P.CdefDamping < 3) or (P.CdefDamping > 6) then
  begin
    (* only matters when some block is filtered *)
    for N := 0 to High(P.CdefIdx) do
      if P.CdefIdx[N] >= 0 then Fail('bad cdef damping');
  end;
  for N := 0 to 3 do
    if (P.LoopFilterLevel[N] < 0) or (P.LoopFilterLevel[N] > MAX_LOOP_FILTER) then
      Fail('bad loop_filter_level');
  if (P.LoopFilterSharpness < 0) or (P.LoopFilterSharpness > 7) then Fail('bad sharpness');
  if P.UseSuperres and ((P.SuperresDenom < 9) or (P.SuperresDenom > 16)) then
    Fail('bad superres denominator');
  if P.UseSuperres and (P.UpscaledWidth = P.FrameWidth) then
    P.UseSuperres := False;
  UsesLr := False;
  for Plane := 0 to NumPlanes - 1 do
    if P.FrameRestorationType[Plane] <> AV1_RESTORE_NONE then
    begin
      UsesLr := True;
      if P.LoopRestorationSize[Plane] <= 0 then Fail('bad LoopRestorationSize');
      if (Length(P.LrType[Plane]) < P.LrUnitRows[Plane] * P.LrUnitCols[Plane]) then
        Fail('LR arrays too small');
    end;

  (* 1. loop filter *)
  if (P.LoopFilterLevel[0] <> 0) or (P.LoopFilterLevel[1] <> 0) then
    Av1LoopFilterFrame(P, Frame);
  (* 2. CDEF *)
  Av1CdefFrame(P, Frame, Cdef);
  (* 3./4. upscaling *)
  if P.UseSuperres then
  begin
    Av1SuperresUpscale(P, Cdef, UpCdef);
    if UsesLr then
      SuperresUpscaleRows(P, Frame, UpCurr, True)
    else
      UpCurr := UpCdef;
  end
  else
  begin
    UpCdef := Cdef;
    UpCurr := Frame;
  end;
  (* 5. loop restoration (produces the cropped LrFrame) *)
  Av1LoopRestoreFrame(P, UpCurr, UpCdef, Lr);
  Frame := Lr;
end;

(* ---------------------------------------------------------------------- *)
(* 7.18.3 film grain synthesis                                            *)

type
  TGrainCtx = record
    RandomRegister: Integer;
  end;

function GetRandomNumber(var G: TGrainCtx; Bits: Integer): Integer;
var
  R, Bit: Integer;
begin
  R := G.RandomRegister;
  Bit := ((R shr 0) xor (R shr 1) xor (R shr 3) xor (R shr 12)) and 1;
  R := (R shr 1) or (Bit shl 15);
  Result := (R shr (16 - Bits)) and ((1 shl Bits) - 1);
  G.RandomRegister := R;
end;

procedure Av1ApplyFilmGrain(const P: TAv1PostParams; var Img: TAv1Image);
type
  TLumaGrain = array[0..72, 0..81] of Integer;
var
  FG: TAv1FilmGrainParams;
  G: TGrainCtx;
  LumaGrain, CbGrain, CrGrain: TLumaGrain;
  ScalingLut: array[0..2, 0..255] of Integer;
  GrainCenter, GrainMin, GrainMax, Shift, X, Y, S, Pos, DeltaRow, DeltaCol, Cc, BitDepth: Integer;
  SubX, SubY, ChromaW, ChromaH, S0, S1, C0, C1, Luma, LumaX, LumaY, I, J: Integer;
  NumPlanes, Plane, NumPoints, DeltaY, DeltaX, Delta, V, W, H: Integer;
  (* noise stripes: current and previous *)
  StripeW: array[0..2] of Integer;
  Cur, Prev: array[0..2] of TIntArr;
  Tmp: TIntArr;
  LumaNum, Rnd, OffsetX, OffsetY, PlaneSubX, PlaneSubY, PlaneOffsetX, PlaneOffsetY: Integer;
  Gv, Old, Rows, Cols, NumStripes, YStart, YEnd, PlaneW: Integer;
  MinValue, MaxLuma, MaxChroma, ScalingShift, MaxV: Integer;
  AverageLuma, Orig, Merged, Combined, Noise, LumaNextX: Integer;
  NoiseRow: array[0..2] of TIntArr;
  PY, PU, PV: NativeInt;
  Lag: Integer;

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

  (* noise value of row Yp (plane coordinates) at column X, with vertical overlap *)
begin
  FG := P.FilmGrain;
  if not FG.ApplyGrain then Exit;
  BitDepth := P.BitDepth;
  if not (BitDepth in [8, 10, 12]) then Fail('bad bit depth');
  W := Img.Width;
  H := Img.Height;
  if (W <= 0) or (H <= 0) then Exit;
  SubX := P.SubX;
  SubY := P.SubY;
  if P.Mono then NumPlanes := 1 else NumPlanes := 3;
  if (FG.NumYPoints < 0) or (FG.NumYPoints > 14) or (FG.NumCbPoints < 0) or (FG.NumCbPoints > 10) or
     (FG.NumCrPoints < 0) or (FG.NumCrPoints > 10) or
     (FG.ArCoeffLag < 0) or (FG.ArCoeffLag > 3) or
     (FG.GrainScalingMinus8 < 0) or (FG.GrainScalingMinus8 > 3) or
     (FG.ArCoeffShiftMinus6 < 0) or (FG.ArCoeffShiftMinus6 > 3) or
     (FG.GrainScaleShift < 0) or (FG.GrainScaleShift > 3) or
     (SubX < 0) or (SubX > 1) or (SubY < 0) or (SubY > SubX) then
    Fail('bad film grain params');
  for I := 0 to 15 do
    if (FG.PointYValue[I] < 0) or (FG.PointYValue[I] > 255) or
       (FG.PointCbValue[I] < 0) or (FG.PointCbValue[I] > 255) or
       (FG.PointCrValue[I] < 0) or (FG.PointCrValue[I] > 255) or
       (FG.PointYScaling[I] < 0) or (FG.PointYScaling[I] > 255) or
       (FG.PointCbScaling[I] < 0) or (FG.PointCbScaling[I] > 255) or
       (FG.PointCrScaling[I] < 0) or (FG.PointCrScaling[I] > 255) then
      Fail('bad film grain points');
  for I := 0 to 24 do
    if ((I < 24) and ((FG.ArCoeffsYPlus128[I] < 0) or (FG.ArCoeffsYPlus128[I] > 255))) or
       (FG.ArCoeffsCbPlus128[I] < 0) or (FG.ArCoeffsCbPlus128[I] > 255) or
       (FG.ArCoeffsCrPlus128[I] < 0) or (FG.ArCoeffsCrPlus128[I] > 255) then
      Fail('bad film grain ar coefficients');
  if (Img.Planes[0].Width < W) or (Img.Planes[0].Height < H) or
     (Img.Planes[0].Stride < Img.Planes[0].Width) or
     (Length(Img.Planes[0].Data) < Img.Planes[0].Stride * Img.Planes[0].Height) then
    Fail('film grain: bad picture');
  if not P.Mono then
    for I := 1 to 2 do
      if (Img.Planes[I].Width < (W + SubX) shr SubX) or (Img.Planes[I].Height < (H + SubY) shr SubY) or
         (Img.Planes[I].Stride < Img.Planes[I].Width) or
         (Length(Img.Planes[I].Data) < Img.Planes[I].Stride * Img.Planes[I].Height) then
        Fail('film grain: bad picture');
  Lag := FG.ArCoeffLag;
  MaxV := (1 shl BitDepth) - 1;

  G.RandomRegister := FG.GrainSeed and $FFFF;
  GrainCenter := 128 shl (BitDepth - 8);
  GrainMin := -GrainCenter;
  GrainMax := (256 shl (BitDepth - 8)) - 1 - GrainCenter;

  (* 7.18.3.3 generate grain *)
  Shift := 12 - BitDepth + FG.GrainScaleShift;
  for Y := 0 to 72 do
    for X := 0 to 81 do
    begin
      if FG.NumYPoints > 0 then
        Gv := Gaussian_Sequence[GetRandomNumber(G, 11)]
      else
        Gv := 0;
      LumaGrain[Y][X] := Round2(Gv, Shift);
    end;
  Shift := FG.ArCoeffShiftMinus6 + 6;
  for Y := 3 to 72 do
    for X := 3 to 82 - 3 - 1 do
    begin
      S := 0;
      Pos := 0;
      for DeltaRow := -Lag to 0 do
      begin
        for DeltaCol := -Lag to Lag do
        begin
          if (DeltaRow = 0) and (DeltaCol = 0) then Break;
          Cc := FG.ArCoeffsYPlus128[Pos] - 128;
          Inc(S, LumaGrain[Y + DeltaRow][X + DeltaCol] * Cc);
          Inc(Pos);
        end;
      end;
      LumaGrain[Y][X] := Clip3(GrainMin, GrainMax, LumaGrain[Y][X] + Round2(S, Shift));
    end;
  if not P.Mono then
  begin
    if SubX <> 0 then ChromaW := 44 else ChromaW := 82;
    if SubY <> 0 then ChromaH := 38 else ChromaH := 73;
    Shift := 12 - BitDepth + FG.GrainScaleShift;
    G.RandomRegister := (FG.GrainSeed xor $B524) and $FFFF;
    for Y := 0 to ChromaH - 1 do
      for X := 0 to ChromaW - 1 do
      begin
        if (FG.NumCbPoints > 0) or FG.ChromaScalingFromLuma then
          Gv := Gaussian_Sequence[GetRandomNumber(G, 11)]
        else
          Gv := 0;
        CbGrain[Y][X] := Round2(Gv, Shift);
      end;
    G.RandomRegister := (FG.GrainSeed xor $49D8) and $FFFF;
    for Y := 0 to ChromaH - 1 do
      for X := 0 to ChromaW - 1 do
      begin
        if (FG.NumCrPoints > 0) or FG.ChromaScalingFromLuma then
          Gv := Gaussian_Sequence[GetRandomNumber(G, 11)]
        else
          Gv := 0;
        CrGrain[Y][X] := Round2(Gv, Shift);
      end;
    Shift := FG.ArCoeffShiftMinus6 + 6;
    for Y := 3 to ChromaH - 1 do
      for X := 3 to ChromaW - 3 - 1 do
      begin
        S0 := 0;
        S1 := 0;
        Pos := 0;
        for DeltaRow := -Lag to 0 do
        begin
          for DeltaCol := -Lag to Lag do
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
                    Inc(Luma, LumaGrain[LumaY + I][LumaX + J]);
                Luma := Round2(Luma, SubX + SubY);
                Inc(S0, Luma * C0);
                Inc(S1, Luma * C1);
              end;
              Break;
            end;
            Inc(S0, CbGrain[Y + DeltaRow][X + DeltaCol] * C0);
            Inc(S1, CrGrain[Y + DeltaRow][X + DeltaCol] * C1);
            Inc(Pos);
          end;
        end;
        CbGrain[Y][X] := Clip3(GrainMin, GrainMax, CbGrain[Y][X] + Round2(S0, Shift));
        CrGrain[Y][X] := Clip3(GrainMin, GrainMax, CrGrain[Y][X] + Round2(S1, Shift));
      end;
  end;

  (* 7.18.3.4 scaling lookup initialization *)
  for Plane := 0 to NumPlanes - 1 do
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
      for X := 0 to GetX(Plane, 0) - 1 do
        ScalingLut[Plane][X] := GetY(Plane, 0);
      for I := 0 to NumPoints - 2 do
      begin
        DeltaY := GetY(Plane, I + 1) - GetY(Plane, I);
        DeltaX := GetX(Plane, I + 1) - GetX(Plane, I);
        if DeltaX <= 0 then Fail('bad film grain points');
        Delta := DeltaY * ((65536 + (DeltaX shr 1)) div DeltaX);
        for X := 0 to DeltaX - 1 do
        begin
          V := GetY(Plane, I) + Sar(X * Delta + 32768, 16);
          if GetX(Plane, I) + X <= 255 then
            ScalingLut[Plane][GetX(Plane, I) + X] := V;
        end;
      end;
      for X := GetX(Plane, NumPoints - 1) to 255 do
        ScalingLut[Plane][X] := GetY(Plane, NumPoints - 1);
    end;
  end;

  (* 7.18.3.5 add noise, one 32-luma-row stripe at a time *)
  if FG.ClipToRestrictedRange then
  begin
    MinValue := 16 shl (BitDepth - 8);
    MaxLuma := 235 shl (BitDepth - 8);
    if P.MatrixCoefficients = MC_IDENTITY then
      MaxChroma := MaxLuma
    else
      MaxChroma := 240 shl (BitDepth - 8);
  end
  else
  begin
    MinValue := 0;
    MaxLuma := (256 shl (BitDepth - 8)) - 1;
    MaxChroma := MaxLuma;
  end;
  ScalingShift := FG.GrainScalingMinus8 + 8;
  for Plane := 0 to NumPlanes - 1 do
  begin
    StripeW[Plane] := W + 64;
    SetLength(Cur[Plane], 0);
    SetLength(Cur[Plane], 34 * StripeW[Plane]);
    SetLength(Prev[Plane], 0);
    SetLength(Prev[Plane], 34 * StripeW[Plane]);
    SetLength(NoiseRow[Plane], 0);
    SetLength(NoiseRow[Plane], StripeW[Plane]);
  end;
  NumStripes := 0;
  Y := 0;
  while Y < (H + 1) div 2 do
  begin
    Inc(NumStripes);
    Inc(Y, 16);
  end;
  for LumaNum := 0 to NumStripes - 1 do
  begin
    (* build noiseStripe[lumaNum] into Cur *)
    G.RandomRegister := FG.GrainSeed and $FFFF;
    G.RandomRegister := G.RandomRegister xor (((LumaNum * 37 + 178) and 255) shl 8);
    G.RandomRegister := G.RandomRegister xor ((LumaNum * 173 + 105) and 255);
    X := 0;
    while X < (W + 1) div 2 do
    begin
      Rnd := GetRandomNumber(G, 8);
      OffsetX := Rnd shr 4;
      OffsetY := Rnd and 15;
      for Plane := 0 to NumPlanes - 1 do
      begin
        if Plane > 0 then
        begin
          PlaneSubX := SubX; PlaneSubY := SubY;
        end
        else
        begin
          PlaneSubX := 0; PlaneSubY := 0;
        end;
        if PlaneSubX <> 0 then PlaneOffsetX := 6 + OffsetX else PlaneOffsetX := 9 + OffsetX * 2;
        if PlaneSubY <> 0 then PlaneOffsetY := 6 + OffsetY else PlaneOffsetY := 9 + OffsetY * 2;
        Rows := 34 shr PlaneSubY;
        Cols := 34 shr PlaneSubX;
        for I := 0 to Rows - 1 do
          for J := 0 to Cols - 1 do
          begin
            if Plane = 0 then
              Gv := LumaGrain[PlaneOffsetY + I][PlaneOffsetX + J]
            else if Plane = 1 then
              Gv := CbGrain[PlaneOffsetY + I][PlaneOffsetX + J]
            else
              Gv := CrGrain[PlaneOffsetY + I][PlaneOffsetX + J];
            if PlaneSubX = 0 then
            begin
              if (J < 2) and FG.OverlapFlag and (X > 0) then
              begin
                Old := Cur[Plane][I * StripeW[Plane] + X * 2 + J];
                if J = 0 then
                  Gv := Old * 27 + Gv * 17
                else
                  Gv := Old * 17 + Gv * 27;
                Gv := Clip3(GrainMin, GrainMax, Round2(Gv, 5));
              end;
              Cur[Plane][I * StripeW[Plane] + X * 2 + J] := Gv;
            end
            else
            begin
              if (J = 0) and FG.OverlapFlag and (X > 0) then
              begin
                Old := Cur[Plane][I * StripeW[Plane] + X + J];
                Gv := Old * 23 + Gv * 22;
                Gv := Clip3(GrainMin, GrainMax, Round2(Gv, 5));
              end;
              Cur[Plane][I * StripeW[Plane] + X + J] := Gv;
            end;
          end;
      end;
      Inc(X, 16);
    end;

    (* chroma rows of this stripe, then luma rows (chroma reads unmodified luma) *)
    if NumPlanes > 1 then
    begin
      YStart := LumaNum shl (5 - SubY);
      YEnd := YStart + (1 shl (5 - SubY)) - 1;
      if YEnd > ((H + SubY) shr SubY) - 1 then YEnd := ((H + SubY) shr SubY) - 1;
      PlaneW := (W + SubX) shr SubX;
      for Y := YStart to YEnd do
      begin
        I := Y - YStart;
        (* noise rows for planes 1 and 2 with vertical overlap *)
        for Plane := 1 to 2 do
          for X := 0 to PlaneW - 1 do
          begin
            Gv := Cur[Plane][I * StripeW[Plane] + X];
            if SubY = 0 then
            begin
              if (I < 2) and (LumaNum > 0) and FG.OverlapFlag then
              begin
                Old := Prev[Plane][(I + 32) * StripeW[Plane] + X];
                if I = 0 then
                  Gv := Old * 27 + Gv * 17
                else
                  Gv := Old * 17 + Gv * 27;
                Gv := Clip3(GrainMin, GrainMax, Round2(Gv, 5));
              end;
            end
            else
            begin
              if (I < 1) and (LumaNum > 0) and FG.OverlapFlag then
              begin
                Old := Prev[Plane][(I + 16) * StripeW[Plane] + X];
                Gv := Old * 23 + Gv * 22;
                Gv := Clip3(GrainMin, GrainMax, Round2(Gv, 5));
              end;
            end;
            NoiseRow[Plane][X] := Gv;
          end;
        LumaY := Y shl SubY;
        PY := NativeInt(LumaY) * Img.Planes[0].Stride;
        PU := NativeInt(Y) * Img.Planes[1].Stride;
        PV := NativeInt(Y) * Img.Planes[2].Stride;
        for X := 0 to PlaneW - 1 do
        begin
          LumaX := X shl SubX;
          LumaNextX := LumaX + 1;
          if LumaNextX > W - 1 then LumaNextX := W - 1;
          if SubX <> 0 then
            AverageLuma := (Img.Planes[0].Data[PY + LumaX] + Img.Planes[0].Data[PY + LumaNextX] + 1) shr 1
          else
            AverageLuma := Img.Planes[0].Data[PY + LumaX];
          if (FG.NumCbPoints > 0) or FG.ChromaScalingFromLuma then
          begin
            Orig := Img.Planes[1].Data[PU + X];
            if FG.ChromaScalingFromLuma then
              Merged := AverageLuma
            else
            begin
              Combined := AverageLuma * (FG.CbLumaMult - 128) + Orig * (FG.CbMult - 128);
              Merged := Clip3(0, MaxV, Sar(Combined, 6) + ((FG.CbOffset - 256) shl (BitDepth - 8)));
            end;
            Noise := NoiseRow[1][X];
            Noise := Round2(ScaleLut(1, Merged) * Noise, ScalingShift);
            Img.Planes[1].Data[PU + X] := Clip3(MinValue, MaxChroma, Orig + Noise);
          end;
          if (FG.NumCrPoints > 0) or FG.ChromaScalingFromLuma then
          begin
            Orig := Img.Planes[2].Data[PV + X];
            if FG.ChromaScalingFromLuma then
              Merged := AverageLuma
            else
            begin
              Combined := AverageLuma * (FG.CrLumaMult - 128) + Orig * (FG.CrMult - 128);
              Merged := Clip3(0, MaxV, Sar(Combined, 6) + ((FG.CrOffset - 256) shl (BitDepth - 8)));
            end;
            Noise := NoiseRow[2][X];
            Noise := Round2(ScaleLut(2, Merged) * Noise, ScalingShift);
            Img.Planes[2].Data[PV + X] := Clip3(MinValue, MaxChroma, Orig + Noise);
          end;
        end;
      end;
    end;
    if FG.NumYPoints > 0 then
    begin
      YStart := LumaNum shl 5;
      YEnd := YStart + 31;
      if YEnd > H - 1 then YEnd := H - 1;
      for Y := YStart to YEnd do
      begin
        I := Y - YStart;
        PY := NativeInt(Y) * Img.Planes[0].Stride;
        for X := 0 to W - 1 do
        begin
          Gv := Cur[0][I * StripeW[0] + X];
          if (I < 2) and (LumaNum > 0) and FG.OverlapFlag then
          begin
            Old := Prev[0][(I + 32) * StripeW[0] + X];
            if I = 0 then
              Gv := Old * 27 + Gv * 17
            else
              Gv := Old * 17 + Gv * 27;
            Gv := Clip3(GrainMin, GrainMax, Round2(Gv, 5));
          end;
          Orig := Img.Planes[0].Data[PY + X];
          Noise := Round2(ScaleLut(0, Orig) * Gv, ScalingShift);
          Img.Planes[0].Data[PY + X] := Clip3(MinValue, MaxLuma, Orig + Noise);
        end;
      end;
    end;
    for Plane := 0 to NumPlanes - 1 do
    begin
      Tmp := Prev[Plane];
      Prev[Plane] := Cur[Plane];
      Cur[Plane] := Tmp;
    end;
  end;
end;

end.
