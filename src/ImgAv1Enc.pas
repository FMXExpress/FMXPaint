unit ImgAv1Enc;

(* FMXPaint - native AV1 still picture encoder (one KEY_FRAME).

   Written from the AV1 Bitstream & Decoding Process Specification.
   Output: OBU_SEQUENCE_HEADER + OBU_FRAME (obu_has_size_field = 1, no
   temporal delimiter), reduced_still_picture_header = 1, profiles 0/1/2
   (8/10/12 bit, monochrome, 4:2:0, 4:2:2, 4:4:4).

   Structure:
   - ImgAv1EncSym.inc: symbol (range) encoder = exact inverse of the spec's
     symbol decoder (8.2) with identical CDF adaptation; header bit writer.
   - ImgAv1EncTx.inc: forward transforms (real valued exact inverses of the
     decoder's DCT/ADST/flipADST/identity, exact inverse of the lossless WHT).
   - this file: sequence/frame header, tiles, and the block layer. The block
     layer mirrors the decoder's syntax (decode_partition, intra_frame_mode_info,
     read_block_tx_size, residual, transform_block, coeffs) with all contexts
     kept exactly as the decoder keeps them. Prediction and reconstruction use
     ImgAv1Recon (the decoder's own code), so the encoder's reconstruction is the
     decoder's output.
   - Per 64x64 superblock: phase 1 searches partition / modes / tx size / tx
     type with rate estimates from the current CDFs (RD cost D + lambda * R),
     phase 2 replays the chosen decisions and writes the symbols.
   - Quality 100 = lossless (base_q_idx 0, WHT 4x4, no post filters).
     Quality 0..99 maps to base_q_idx; deblocking and CDEF are chosen by the
     encoder (ImgAv1Post runs the decoder's filters for the decision). *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
(* Every build must make the same decisions and so write the same bytes:
   the encoder computes in Double only, Delphi Win64 must not widen, and
   Delphi Win32 runs the x87 in double precision while encoding (see
   EncFloatBegin). Non-dyadic constants used in Double expressions are
   typed Double constants, since Delphi Win32 would use them as Extended. *)
{$IFNDEF FPC}{$IF Defined(CPUX64)}{$EXCESSPRECISION OFF}{$IFEND}{$ENDIF}
{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgGif, ImgAv1Image, ImgAv1Tables, ImgAv1Recon;

type
  TAv1EncodeOptions = record
    Quality: Integer; (* 0..100, 100 = mathematically lossless *)
    Speed: Integer;   (* 0 slowest/best .. 10 fastest *)
  end;

  (* A spec CDF array: N values (the last = 32768) + the adaptation counter. *)
  TAv1Cdf = array[0..16] of Word;
  PAv1Cdf = ^TAv1Cdf;

  TAv1IntArray = array of Integer;

  TAv1SymWriter = record
    Low: Int64;
    Rng: Integer;
    Cnt: Integer;
    Pre: TAv1IntArray;     (* pre-carry output bytes (may exceed 255) *)
    Offs: Integer;
    DisableUpdate: Boolean;
    CountOnly: Boolean;    (* adapt CDFs only, write nothing *)
  end;

  TAv1BitWriter = record
    Buf: TBytes;
    BitPos: Integer;
  end;

var
  (* Worker threads for Av1EncodeStill: 0 = one per CPU, 1 = no threads.
     The tile layout depends only on the picture size, so the output is
     the same for every thread count. FPC programs on Unix must use the
     cthreads unit before setting this above 1, so the default there is 1. *)
  Av1EncodeThreads: Integer = {$IF Defined(FPC) and Defined(UNIX)}1{$ELSE}0{$IFEND};
  (* superblocks per tile the encoder aims for in big pictures (96 = about
     0.4 MP); smaller tiles parallelise better but cost a little size *)
  Av1EncodeTileSb: Integer = 96;

function Av1EncodeStill(const Img: TAv1Image; const Opts: TAv1EncodeOptions;
  out Info: TAv1StreamInfo): TBytes;

(* base_q_idx used for a quality 0..99 (100 = lossless = 0) *)
function Av1QualityToQIndex(Quality: Integer): Integer;

(* Symbol encoder (exposed for the tests). *)
procedure Av1SymInit(var W: TAv1SymWriter);
procedure Av1SymEncode(var W: TAv1SymWriter; Cdf: PAv1Cdf; N, S: Integer);
procedure Av1SymBool(var W: TAv1SymWriter; Bit: Integer);
procedure Av1SymLiteral(var W: TAv1SymWriter; NBits, Value: Integer);
function Av1SymFinish(var W: TAv1SymWriter): TBytes;
procedure Av1CdfUpdate(Cdf: PAv1Cdf; N, S: Integer);

(* Forward transform (exposed for the tests): Res = h rows of w residual
   samples (stride ResStride); Coef receives the Dequant-domain coefficients
   in the spec Quant layout (th rows of tw). *)
procedure Av1FwdTransform(TxSz, TxType: Integer; const Res: array of Integer;
  ResOfs, ResStride: Integer; var Coef: array of Double);
(* Lossless 4x4 WHT, exact inverse of the decoder: Quant values. *)
procedure Av1FwdWht(const Res: array of Integer; ResOfs, ResStride: Integer;
  var Quant: array of Integer);

implementation

uses
  ImgAv1Post, ImgHiPar (* ---- jpx19: HiCpuCount ---- *);

{$I ImgAv1EncSym.inc}
{$I ImgAv1EncTx.inc}
{$I ImgAv1EncCore.inc}

procedure Av1FwdTransform(TxSz, TxType: Integer; const Res: array of Integer;
  ResOfs, ResStride: Integer; var Coef: array of Double);
var
  Tmp: array of Double;
begin
  InitBasis;
  SetLength(Tmp, 64 * 64);
  FwdTransform2D(TxSz, TxType, Res, ResOfs, ResStride, Coef, Tmp);
end;

procedure Av1FwdWht(const Res: array of Integer; ResOfs, ResStride: Integer;
  var Quant: array of Integer);
begin
  FwdWht4x4(Res, ResOfs, ResStride, Quant);
end;

end.
