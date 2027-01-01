unit ImgPdfJpx;

(*
  FMXPaint - pdf17: JPEG 2000 decoding (ITU-T T.800 / ISO 15444-1) for
  PDF's JPXDecode filter, in pure Pascal.

  - JP2 files (the box structure: jp2h, colr, pclr / cmap palettes of
    any entry depth, cdef channel definitions, jp2c) and raw
    codestreams;
  - the codestream: SIZ, COD, COC, QCD, QCC, RGN, POC, PPM, PPT, SOT /
    SOD tile-parts, TLM / PLM / PLT / COM / CRG skipped; any number of
    tiles and components (up to 16384), component subsampling (XRsiz /
    YRsiz, the samples repeated to the image grid);
  - tier 2: the five progression orders (LRCP, RLCP, RPCL, PCRL, CPRL)
    and progression changes (POC), precincts, tag trees, SOP / EPH
    markers, quality layers, packed packet headers (PPM / PPT);
  - tier 1: the MQ decoder, the three coding passes of Annex D with the
    context labels of Table D.1, reset of the probabilities, the
    segmentation symbol, vertically causal contexts, termination on each
    pass and selective arithmetic coding bypass (raw passes); the code-
    blocks decode in parallel through ImgHiPar when a runner is
    installed;
  - regions of interest by maximum shift (Annex H);
  - dequantisation (reversible, scalar derived and expounded), the 5-3
    and 9-7 inverse wavelet transforms (Annex F), the reversible and
    irreversible component transforms (Annex G);
  Output: 8-bit samples (higher precisions shifted down, lower ones
  scaled up), component after component for each pixel, as a PDF image's
  samples (colour channels first, then the opacity a cdef box names, in
  AlphaChannel); the caller applies the PDF colour space.
  Not done: Part 2 extensions (such files raise EJpx; jpx20: but see
  below).
  jpx19: JPX files (ISO 15444-2 Annex M): the 'jpx ' brand; the colour
  specification of the highest precedence (the first in a JP2 file),
  enumerated or an ICC profile (its header's grey / RGB / CMYK space),
  from jp2h or else the first compositing layer (jplh / cgrp); the first
  codestream header box (jpch) for codestream 0's palette and channels;
  rreq, res, xml, uuid, asoc and unknown boxes skipped; only the first
  codestream is decoded. EJpx for what Part 2 adds to the codestream:
  the DCO, VMS, DFS, ADS, MCT, MCC, NLT, MCO, CBD and ATK markers, code-
  block anchor points (Scod bits 3, 4), array-based component transforms
  (SGcod MCT > 1), wavelet kernels other than 5-3 / 9-7, and fragmented
  codestreams (ftbl); and for Part 15 (HTJ2K: Rsiz bit 14, CAP / CPF,
  code-block style bits 6, 7). The colour data is not converted (the
  YCC / Lab / ROMM spaces' samples are passed on as they are), as in
  pdf.js.
  jpx19: a faster tier 1 (the MQ registers in locals, branchless
  exchange and renormalisation, the stripes unrolled), wavelet transform
  (the levels in one sweep down the rows) and output: the same output,
  checked on 163 files with 1 and 4 threads.
  pdf18: the tier-2 features above, and a faster tier 1 / wavelet
  transform (the same output). Where T.800 leaves the rounding open
  (ROI reconstruction, a single high-pass sample) the results follow
  OpenJPEG's, with which the decoder was compared (ISO 15444-4
  conformance codestreams: every file within 1 of OpenJPEG 2.5).

  jpx20: Part 15 (HTJ2K, ISO 15444-15) code-blocks (code-block style bit
  6; Rsiz bit 14, CAP / CPF skipped): the cleanup, SigProp and MagRef
  passes of the HT block decoder, ported from OpenJPEG's ht_dec.c (see
  below); the mixed mode (style bit 7), more than 3 passes in a block
  (placeholder passes) and regions of interest in HT blocks raise EJpx,
  as in OpenJPEG. Part 2 array-based component transforms (MCT, MCC,
  MCO, CBD markers in the main header; SGcod MCT = 2), as OpenJPEG reads
  them: one decorrelation stage (an irreversible matrix of 16-, 32-bit
  integers or 32-, 64-bit floats, over all the components in order) and
  its offsets; EJpx for dependency (prediction) transforms, reversible
  collections, several stages or collections, wavelet-based transforms
  and the markers in tile headers. With JpxDecodeEx2's ConvertYcc (a PDF
  image without /ColorSpace, as pdf.js decides): sYCC (enumerated 18,
  4:4:4 / 4:2:2 / 4:2:0, or guessed from the subsampling) and e-sYCC (24)
  to RGB, as OpenJPEG's opj_color_sycc_to_rgb / opj_color_esycc_to_rgb;
  CIELab (14) with its EP ranges, offsets and illuminant in LabMin /
  LabMax / LabIllum for ImgPdf's Lab space. Still EJpx: the DCO, VMS,
  DFS, ADS, NLT and ATK markers, code-block anchor points, fragmented
  codestreams (ftbl); only the first codestream of a JPX file is decoded
  (as pdf.js, pdfium and Poppler, all through OpenJPEG, show).

  The HT block decoder (JpxHtDecodeBlock and its readers, the VLC tables)
  and the sYCC / e-sYCC conversions are adapted from OpenJPEG 2.5
  (src/lib/openjp2/ht_dec.c and t1_ht_luts.h, src/bin/common/color.c),
  BSD 2-Clause licence: ht_dec.c Copyright (c) 2021 Aous Naman,
  Copyright (c) 2021 Kakadu Software Pty Ltd, Australia, Copyright (c)
  2021 The University of New South Wales, Australia (from OpenJPH, BSD
  2-Clause; t1_ht_luts.h, its tables, carries no notice of its own);
  color.c Copyright (c) 2002-2014 Universite catholique de
  Louvain (UCL), Belgium, Copyright (c) 2002-2014 Professor Benoit Macq,
  Copyright (c) 2001-2003 David Janssens, Copyright (c) 2002-2003
  Yannick Verschueren, Copyright (c) 2003-2007 Francois-Olivier Devaux,
  Copyright (c) 2003-2014 Antonin Descampe, Copyright (c) 2005 Herve
  Drolon, FreeImage Team (src/bin/common/color.c). The BSD
  2-Clause licence: Redistribution and use in source and binary forms,
  with or without modification, are permitted provided that the
  following conditions are met: 1. Redistributions of source code must
  retain the above copyright notice, this list of conditions and the
  following disclaimer. 2. Redistributions in binary form must reproduce
  the above copyright notice, this list of conditions and the following
  disclaimer in the documentation and/or other materials provided with
  the distribution. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS
  AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES,
  INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
  IN NO EVENT SHALL THE COPYRIGHT OWNER OR CONTRIBUTORS BE LIABLE FOR ANY
  DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
  DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS
  OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
  HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
  STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING
  IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
  POSSIBILITY OF SUCH DAMAGE.

  Adapted from pdf.js src/core/jpx.js and arithmetic_decoder.js (v3.11.174),
  Copyright 2012 Mozilla Foundation, Apache License 2.0
  (http://www.apache.org/licenses/LICENSE-2.0); extended (COC, palettes,
  subsampling, precisions other than 8, precinct numbering of tiles that
  do not start on a precinct boundary, bypass / termination / causal
  modes) after the T.800 text.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgHiPar;   (* pdf18: ImgHiPar *)

type
  EJpx = class(Exception);

  TJpxImage = class
  public
    Width, Height: Integer;
    NComp: Integer;             (* components in Data (after a palette) *)
    Data: TBytes;               (* Width x Height x NComp bytes *)
    ColorSpace: Integer;        (* the colr box's enumerated space: 16 sRGB,
                                   17 grey, 18 sYCC, 12 CMYK, 0 unknown;
                                   jpx19: the other values of ISO 15444-2
                                   Table M.25 as they are, an ICC profile's
                                   (methods 2, 3) as 17 / 16 / 12 *)
    HasPalette: Boolean;
    (* pdf18: from a JP2 cdef box: the opacity channel in Data (-1 none),
       whether the colour is premultiplied by it *)
    AlphaChannel: Integer;
    AlphaPremultiplied: Boolean;
    (* jpx20: a CIELab colr box (ColorSpace 14, ISO 15444-2 M.11.7.4):
       the L*, a*, b* of sample 0 and of the largest sample (the default
       ranges and offsets, or the box's), the illuminant ($00443530
       'D50', $00443635 'D65', ...) *)
    LabMin, LabMax: array[0..2] of Double;
    LabIllum: Cardinal;
  end;

(* decodes a JP2 file or a raw codestream; raises EJpx *)
function JpxDecode(const Data: TBytes): TJpxImage;
(* the same; ApplyPalette = False keeps a JP2 palette's indices, ScaleLow
   = False keeps samples of fewer than 8 bits as they are (indices of an
   Indexed colour space) *)
function JpxDecodeEx(const Data: TBytes; ApplyPalette, ScaleLow: Boolean): TJpxImage;
(* jpx20: the same; ConvertYcc: sYCC (ColorSpace 18, or 3 components with
   subsampled chroma and no other space said) and e-sYCC (24) samples
   converted to RGB as OpenJPEG's color_sycc_to_rgb / color_esycc_to_rgb
   do (the image then says 16); not for 4 components when Keep4 *)
function JpxDecodeEx2(const Data: TBytes; ApplyPalette, ScaleLow, ConvertYcc, Keep4: Boolean): TJpxImage;

implementation

type
  TIntArray = array of Integer;
  TSingleArray = array of Single;
  TSingleArrays = array of TSingleArray;
  TByteArr = array of Byte;

  TJpxQe = record
    Qe: Word;
    NMps, NLps, Sw: Byte;
  end;

const
  JpxQe: array[0..46] of TJpxQe = (
    (Qe:$5601;NMps:1;NLps:1;Sw:1), (Qe:$3401;NMps:2;NLps:6;Sw:0), (Qe:$1801;NMps:3;NLps:9;Sw:0),
    (Qe:$0AC1;NMps:4;NLps:12;Sw:0), (Qe:$0521;NMps:5;NLps:29;Sw:0), (Qe:$0221;NMps:38;NLps:33;Sw:0),
    (Qe:$5601;NMps:7;NLps:6;Sw:1), (Qe:$5401;NMps:8;NLps:14;Sw:0), (Qe:$4801;NMps:9;NLps:14;Sw:0),
    (Qe:$3801;NMps:10;NLps:14;Sw:0), (Qe:$3001;NMps:11;NLps:17;Sw:0), (Qe:$2401;NMps:12;NLps:18;Sw:0),
    (Qe:$1C01;NMps:13;NLps:20;Sw:0), (Qe:$1601;NMps:29;NLps:21;Sw:0), (Qe:$5601;NMps:15;NLps:14;Sw:1),
    (Qe:$5401;NMps:16;NLps:14;Sw:0), (Qe:$5101;NMps:17;NLps:15;Sw:0), (Qe:$4801;NMps:18;NLps:16;Sw:0),
    (Qe:$3801;NMps:19;NLps:17;Sw:0), (Qe:$3401;NMps:20;NLps:18;Sw:0), (Qe:$3001;NMps:21;NLps:19;Sw:0),
    (Qe:$2801;NMps:22;NLps:19;Sw:0), (Qe:$2401;NMps:23;NLps:20;Sw:0), (Qe:$2201;NMps:24;NLps:21;Sw:0),
    (Qe:$1C01;NMps:25;NLps:22;Sw:0), (Qe:$1801;NMps:26;NLps:23;Sw:0), (Qe:$1601;NMps:27;NLps:24;Sw:0),
    (Qe:$1401;NMps:28;NLps:25;Sw:0), (Qe:$1201;NMps:29;NLps:26;Sw:0), (Qe:$1101;NMps:30;NLps:27;Sw:0),
    (Qe:$0AC1;NMps:31;NLps:28;Sw:0), (Qe:$09C1;NMps:32;NLps:29;Sw:0), (Qe:$08A1;NMps:33;NLps:30;Sw:0),
    (Qe:$0521;NMps:34;NLps:31;Sw:0), (Qe:$0441;NMps:35;NLps:32;Sw:0), (Qe:$02A1;NMps:36;NLps:33;Sw:0),
    (Qe:$0221;NMps:37;NLps:34;Sw:0), (Qe:$0141;NMps:38;NLps:35;Sw:0), (Qe:$0111;NMps:39;NLps:36;Sw:0),
    (Qe:$0085;NMps:40;NLps:37;Sw:0), (Qe:$0049;NMps:41;NLps:38;Sw:0), (Qe:$0025;NMps:42;NLps:39;Sw:0),
    (Qe:$0015;NMps:43;NLps:40;Sw:0), (Qe:$0009;NMps:44;NLps:41;Sw:0), (Qe:$0005;NMps:45;NLps:42;Sw:0),
    (Qe:$0001;NMps:45;NLps:43;Sw:0), (Qe:$5601;NMps:46;NLps:46;Sw:0));

  (* Table D.1: context labels by the neighbourhood byte 0dddvvhh *)
  LLAndLHLabels: array[0..74] of Byte = (
    0, 5, 8, 0, 3, 7, 8, 0, 4, 7, 8, 0, 0, 0, 0, 0, 1, 6, 8, 0, 3, 7, 8, 0, 4,
    7, 8, 0, 0, 0, 0, 0, 2, 6, 8, 0, 3, 7, 8, 0, 4, 7, 8, 0, 0, 0, 0, 0, 2, 6,
    8, 0, 3, 7, 8, 0, 4, 7, 8, 0, 0, 0, 0, 0, 2, 6, 8, 0, 3, 7, 8, 0, 4, 7, 8);
  HLLabels: array[0..74] of Byte = (
    0, 3, 4, 0, 5, 7, 7, 0, 8, 8, 8, 0, 0, 0, 0, 0, 1, 3, 4, 0, 6, 7, 7, 0, 8,
    8, 8, 0, 0, 0, 0, 0, 2, 3, 4, 0, 6, 7, 7, 0, 8, 8, 8, 0, 0, 0, 0, 0, 2, 3,
    4, 0, 6, 7, 7, 0, 8, 8, 8, 0, 0, 0, 0, 0, 2, 3, 4, 0, 6, 7, 7, 0, 8, 8, 8);
  HHLabels: array[0..74] of Byte = (
    0, 1, 2, 0, 1, 2, 2, 0, 2, 2, 2, 0, 0, 0, 0, 0, 3, 4, 5, 0, 4, 5, 5, 0, 5,
    5, 5, 0, 0, 0, 0, 0, 6, 7, 7, 0, 7, 7, 7, 0, 7, 7, 7, 0, 0, 0, 0, 0, 8, 8,
    8, 0, 8, 8, 8, 0, 8, 8, 8, 0, 0, 0, 0, 0, 8, 8, 8, 0, 8, 8, 8, 0, 8, 8, 8);

  UniformCx = 17;
  RunLengthCx = 18;

  BandLL = 0;
  BandHL = 1;
  BandLH = 2;
  BandHH = 3;

type
  TJpxCodingStyle = record
    Valid: Boolean;
    CustomPrecincts, Sop, Eph: Boolean;
    Progression, Layers, MCT: Integer;
    Levels, Xcb, Ycb: Integer;
    Bypass, ResetCx, TermAll, VCausal, PredTerm, SegSym: Boolean;
    HT: Boolean;                (* jpx20: Part 15 (HTJ2K) code-blocks *)
    Reversible: Boolean;
    PPx, PPy: array[0..32] of Byte;
  end;

  TJpxQuant = record
    Valid: Boolean;
    NoQuant, Expounded: Boolean;
    Guard: Integer;
    N: Integer;
    Eps, Mu: array[0..97] of Integer;
  end;

  TJpxComp = record
    Precision: Integer;
    Signed: Boolean;
    XR, YR: Integer;
  end;

  (* jpx20: an MCT marker's array (ISO 15444-2 A.3.7): its index, type
     (0 dependency, 1 decorrelation, 2 offset), element type (0 int16,
     1 int32, 2 float32, 3 float64) and data (S, L in the codestream) *)
  TJpxMctRec = record
    Idx, Typ, Elt, S, L: Integer;
  end;
  TJpxMctRecArray = array of TJpxMctRec;
  (* jpx20: an MCC marker's one collection (A.3.8): its index, its
     decorrelation and offset arrays (MCT indices, 0 = none) *)
  TJpxMcc = record
    Idx, Deco, Offs: Integer;
  end;
  TJpxMccArray = array of TJpxMcc;
  PJpxMcc = ^TJpxMcc;

  (* pdf18: a progression order change (POC, A.6.6) *)
  TJpxPoc = record
    RS, CS, LYE, RE, CE, Prog: Integer;
  end;
  TJpxPocArray = array of TJpxPoc;
  (* pdf18: a PPM / PPT marker segment's data, by its index Z *)
  TJpxSeg = record
    Z, S, L: Integer;
  end;
  TJpxSegArray = array of TJpxSeg;

  (* ---- tag trees (B.10.2) ---- *)
  TJpxTagTree = class
  public
    W, H: TIntArray;            (* per level *)
    Items: array of TIntArray;  (* -1 = unset *)
    Idx: TIntArray;
    Cur: Integer;
    Value: Integer;
    NLevels: Integer;
    constructor Create(AW, AH: Integer; Default: Integer);
  end;

  TJpxPrec = class
  public
    CbxMin, CbyMin, CbxMax, CbyMax: Integer;
    Incl, Zbp: TJpxTagTree;
    destructor Destroy; override;
  end;

  TJpxCb = class
  public
    Cbx, Cby: Integer;
    X0, Y0, X1, Y1: Integer;    (* in the subband, clipped *)
    PrecNo: Integer;
    Prec: TJpxPrec;
    Lblock: Integer;
    Included: Boolean;
    ZeroBP: Integer;
    NChunks: Integer;
    NPass: Integer;             (* coding passes so far *)
    CStart, CEnd, CPasses: TIntArray;
    procedure AddChunk(S, E, P: Integer);
  end;

  TJpxRes = class;

  TJpxBand = class
  public
    Kind: Integer;
    X0, Y0, X1, Y1: Integer;
    Res: TJpxRes;
    Cbs: TObjectList;
    Precs: array of TJpxPrec;   (* owned *)
    constructor Create;
    destructor Destroy; override;
  end;

  TJpxRes = class
  public
    X0, Y0, X1, Y1: Integer;
    Level: Integer;
    PW, PH: Integer;            (* precinct size exponents *)
    NumWide, NumHigh, NumPrec: Integer;
    PWsub, PHsub: Integer;
    Bands: TObjectList;
    PrecCbs: array of TList;    (* the code-blocks of each precinct, in band order *)
    LayNext: TIntArray;         (* pdf18: the next layer of each precinct's packets *)
    constructor Create;
    destructor Destroy; override;
  end;

  TJpxTileComp = class
  public
    X0, Y0, X1, Y1: Integer;
    Cod: TJpxCodingStyle;
    Qcd: TJpxQuant;
    Res: TObjectList;
    RoiShift: Integer;          (* pdf18: RGN max-shift *)
    constructor Create;
    destructor Destroy; override;
  end;

  TJpxPacket = record
    C, R, P, L: Integer;
  end;

  TJpxTile = class
  public
    X0, Y0, X1, Y1: Integer;
    Comps: TObjectList;
    Cod: TJpxCodingStyle;
    CocT: array of TJpxCodingStyle;
    QcdT: TJpxQuant;
    QccT: array of TJpxQuant;
    Built: Boolean;
    Packets: array of TJpxPacket;
    NPackets, NextPacket: Integer;
    (* pdf18: the tile-parts' data, concatenated; packed packet headers
       (PPM / PPT); progression changes; ROI shifts *)
    Inited, Seen: Boolean;
    Data: TBytes;
    DataLen: Integer;
    PHdr: TBytes;
    PHdrLen: Integer;
    PackedHdr: Boolean;
    PptSegs: TJpxSegArray;
    NPpt: Integer;
    Pocs: TJpxPocArray;
    NPoc: Integer;
    Roi: TIntArray;
    constructor Create;
    destructor Destroy; override;
  end;

  TJpxDecoder = class
  private
    FData: TBytes;
    FXsiz, FYsiz, FXOsiz, FYOsiz, FXTsiz, FYTsiz, FXTOsiz, FYTOsiz: Integer;
    FNComp: Integer;
    FComps: array of TJpxComp;
    FCod: TJpxCodingStyle;
    FCoc: array of TJpxCodingStyle;
    FQcd: TJpxQuant;
    FQcc: array of TJpxQuant;
    FTiles: TObjectList;
    FHaveSiz: Boolean;
    (* pdf18 *)
    FPpm: TBytes;
    FPpmLen, FPpmPos: Integer;
    FHasPpm, FPpmBuilt: Boolean;
    FPpmSegs: TJpxSegArray;
    FNPpmSeg: Integer;
    FPocs: TJpxPocArray;
    FNPoc: Integer;
    FRoi: TIntArray;
    (* jpx20: ISO 15444-2 array-based component transforms (MCT, MCC,
       MCO in the main header) and output bit depths (CBD) *)
    FMctRec: TJpxMctRecArray;
    FNMct: Integer;
    FMcc: TJpxMccArray;
    FNMcc: Integer;
    FMcoStages, FMcoMcc: Integer;
    FMctMat: TSingleArray;      (* NC x NC, row by row; nil = none *)
    FMctOff: TIntArray;         (* the offsets that replace the DC shift *)
    FMctOn: Boolean;
    procedure ReadMct(P, Len: Integer);
    procedure ReadMcc(P, Len: Integer);
    procedure ResolveMct;
    procedure ReadPoc(P, Len: Integer; var Pocs: TJpxPocArray; var NPoc: Integer);
    procedure JoinSegs(var Segs: TJpxSegArray; N: Integer; var Buf: TBytes; var Len: Integer);
    procedure ParseCodestream(S, E: Integer);
    procedure ReadCod(P, Len: Integer; var C: TJpxCodingStyle; IsCoc: Boolean);
    procedure ReadQuant(P, Len: Integer; var Q: TJpxQuant);
    procedure BuildTile(T: TJpxTile);
    procedure BuildPackets(T: TJpxTile);
    procedure ParsePackets(T: TJpxTile);
    procedure DecodeTile(T: TJpxTile; var Planes: TSingleArrays; var PW, PH: TIntArray);
  public
    Img: TJpxImage;
    ApplyPalette, ScaleLow: Boolean;
    ConvertYcc, Keep4: Boolean;         (* jpx20 *)
    constructor Create;
    destructor Destroy; override;
    procedure Decode(const Data: TBytes);
  end;

procedure JpxFail(const S: string);
begin
  raise EJpx.Create('JPEG 2000: ' + S);
end;

function CeilDiv(A, B: Integer): Integer;
begin
  if B <= 0 then
  begin
    Result := A;
    Exit;
  end;
  if A >= 0 then Result := (A + B - 1) div B
  else Result := -((-A) div B);
end;

function FloorDiv(A, B: Integer): Integer;
begin
  if A >= 0 then Result := A div B
  else Result := -((-A + B - 1) div B);
end;

function U16(const D: TBytes; P: Integer): Integer;
begin
  if P + 1 < Length(D) then Result := (D[P] shl 8) or D[P + 1] else Result := 0;
end;

function U32(const D: TBytes; P: Integer): Int64;
begin
  if P + 3 < Length(D) then
    Result := (Int64(D[P]) shl 24) or (D[P + 1] shl 16) or (D[P + 2] shl 8) or D[P + 3]
  else
    Result := 0;
end;

(* floor(V / 2^Sh) of a whole number held in a float *)
function FloorSh(V: Single; Sh: Integer): Integer;
var
  I: Integer;
begin
  I := Round(V);
  Result := (I - (I and ((1 shl Sh) - 1))) div (1 shl Sh);
end;

(* pdf18: appends N bytes of Src from S to a growing buffer *)
procedure AppendBytes(var Buf: TBytes; var Len: Integer; const Src: TBytes; S, N: Integer);
var
  NewCap: Integer;
begin
  if (N <= 0) or (S < 0) or (S >= Length(Src)) then Exit;
  if S + N > Length(Src) then N := Length(Src) - S;
  if Len + N > Length(Buf) then
  begin
    NewCap := Max(Len + N, 2 * Length(Buf) + 256);
    SetLength(Buf, NewCap);
  end;
  Move(Src[S], Buf[Len], N);
  Inc(Len, N);
end;

function Log2Ceil(X: Integer): Integer;
begin
  Result := 0;
  while (1 shl Result) < X do Inc(Result);
end;

(* D.4 / D.6: does coding pass P (0 = the first cleanup pass) end a
   codeword segment? *)
function SegmentEnds(const Cod: TJpxCodingStyle; P: Integer): Boolean;
begin
  (* jpx20: an HT code-block: the cleanup pass, then the SigProp and
     MagRef passes in one segment (as OpenJPEG reads them) *)
  if Cod.HT then Result := P = 0
  else if Cod.TermAll then Result := True
  else if Cod.Bypass then
    (* the first ten passes are one MQ segment; then each pair of raw
       passes (significance, refinement) and each cleanup pass *)
    Result := (P = 9) or ((P > 9) and ((P mod 3 = 0) or (P mod 3 = 2)))
  else
    Result := False;
end;

{ TJpxTagTree }

constructor TJpxTagTree.Create(AW, AH: Integer; Default: Integer);
var
  L, I: Integer;
begin
  inherited Create;
  NLevels := Log2Ceil(Max(AW, AH)) + 1;
  SetLength(W, NLevels);
  SetLength(H, NLevels);
  SetLength(Items, NLevels);
  SetLength(Idx, NLevels);
  for L := 0 to NLevels - 1 do
  begin
    W[L] := AW;
    H[L] := AH;
    SetLength(Items[L], AW * AH);
    for I := 0 to AW * AH - 1 do Items[L][I] := Default;
    AW := (AW + 1) div 2;
    AH := (AH + 1) div 2;
  end;
end;

(* the zero bit-plane tree (pdf.js TagTree) *)
procedure TagReset(T: TJpxTagTree; I, J: Integer);
var
  L, V, Ix: Integer;
begin
  L := 0;
  V := 0;
  while L < T.NLevels do
  begin
    Ix := I + J * T.W[L];
    if T.Items[L][Ix] >= 0 then
    begin
      V := T.Items[L][Ix];
      Break;
    end;
    T.Idx[L] := Ix;
    I := I shr 1;
    J := J shr 1;
    Inc(L);
  end;
  Dec(L);
  if L >= 0 then T.Items[L][T.Idx[L]] := V;
  T.Cur := L;
  T.Value := -1;
end;

procedure TagIncrement(T: TJpxTagTree);
begin
  if T.Cur >= 0 then Inc(T.Items[T.Cur][T.Idx[T.Cur]]);
end;

function TagNextLevel(T: TJpxTagTree): Boolean;
var
  V, L: Integer;
begin
  L := T.Cur;
  if L < 0 then
  begin
    Result := False;
    Exit;
  end;
  V := T.Items[L][T.Idx[L]];
  Dec(L);
  if L < 0 then
  begin
    T.Value := V;
    Result := False;
    Exit;
  end;
  T.Cur := L;
  T.Items[L][T.Idx[L]] := V;
  Result := True;
end;

(* the inclusion tree (pdf.js InclusionTree; 255 = known) *)
function InclReset(T: TJpxTagTree; I, J, Stop: Integer): Boolean;
var
  L, Ix, V, K: Integer;
begin
  L := 0;
  while L < T.NLevels do
  begin
    Ix := I + J * T.W[L];
    T.Idx[L] := Ix;
    V := T.Items[L][Ix];
    if V = 255 then Break;
    if V > Stop then
    begin
      T.Cur := L;
      (* propagate *)
      for K := L - 1 downto 0 do T.Items[K][T.Idx[K]] := V;
      Result := False;
      Exit;
    end;
    I := I shr 1;
    J := J shr 1;
    Inc(L);
  end;
  T.Cur := L - 1;
  Result := True;
end;

procedure InclIncrement(T: TJpxTagTree; Stop: Integer);
var
  K, V: Integer;
begin
  if T.Cur < 0 then Exit;
  T.Items[T.Cur][T.Idx[T.Cur]] := Stop + 1;
  V := Stop + 1;
  for K := T.Cur - 1 downto 0 do T.Items[K][T.Idx[K]] := V;
end;

function InclNextLevel(T: TJpxTagTree): Boolean;
var
  L, V: Integer;
begin
  L := T.Cur;
  if L < 0 then
  begin
    Result := False;
    Exit;
  end;
  V := T.Items[L][T.Idx[L]];
  T.Items[L][T.Idx[L]] := 255;
  Dec(L);
  if L < 0 then
  begin
    Result := False;
    Exit;
  end;
  T.Cur := L;
  T.Items[L][T.Idx[L]] := V;
  Result := True;
end;

{ objects }

destructor TJpxPrec.Destroy;
begin
  Incl.Free;
  Zbp.Free;
  inherited;
end;

procedure TJpxCb.AddChunk(S, E, P: Integer);
begin
  if NChunks >= Length(CStart) then
  begin
    SetLength(CStart, NChunks * 2 + 4);
    SetLength(CEnd, NChunks * 2 + 4);
    SetLength(CPasses, NChunks * 2 + 4);
  end;
  CStart[NChunks] := S;
  CEnd[NChunks] := E;
  CPasses[NChunks] := P;
  Inc(NChunks);
end;

constructor TJpxBand.Create;
begin
  inherited;
  Cbs := TObjectList.Create(True);
end;

destructor TJpxBand.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(Precs) do Precs[I].Free;
  Cbs.Free;
  inherited;
end;

constructor TJpxRes.Create;
begin
  inherited;
  Bands := TObjectList.Create(True);
end;

destructor TJpxRes.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(PrecCbs) do PrecCbs[I].Free;
  Bands.Free;
  inherited;
end;

constructor TJpxTileComp.Create;
begin
  inherited;
  Res := TObjectList.Create(True);
end;

destructor TJpxTileComp.Destroy;
begin
  Res.Free;
  inherited;
end;

constructor TJpxTile.Create;
begin
  inherited;
  Comps := TObjectList.Create(True);
end;

destructor TJpxTile.Destroy;
begin
  Comps.Free;
  inherited;
end;

{ TJpxDecoder }

constructor TJpxDecoder.Create;
begin
  inherited;
  FTiles := TObjectList.Create(True);
  FMcoStages := -1;
end;

destructor TJpxDecoder.Destroy;
begin
  FTiles.Free;
  inherited;
end;

procedure TJpxDecoder.ReadCod(P, Len: Integer; var C: TJpxCodingStyle; IsCoc: Boolean);
var
  J, E, S, Style, I: Integer;
begin
  E := P + Len;
  J := P + 2;
  if IsCoc then
  begin
    if FNComp < 257 then Inc(J) else Inc(J, 2);
    S := FData[J]; Inc(J);
    C.CustomPrecincts := (S and 1) <> 0;
  end
  else
  begin
    S := FData[J]; Inc(J);
    C.CustomPrecincts := (S and 1) <> 0;
    C.Sop := (S and 2) <> 0;
    C.Eph := (S and 4) <> 0;
    C.Progression := FData[J]; Inc(J);
    C.Layers := U16(FData, J); Inc(J, 2);
    C.MCT := FData[J]; Inc(J);
    (* jpx19: ISO 15444-2 extensions: code-block anchor points / partition
       (Scod bits 3, 4), array-based component transforms (SGcod) *)
    if (S and $18) <> 0 then JpxFail('unsupported Part 2 coding style (code-block anchors)');
    (* jpx20: 2, the array-based transforms of the MCO marker *)
    if C.MCT > 2 then JpxFail('unsupported Part 2 multiple component transform');
  end;
  C.Levels := FData[J]; Inc(J);
  if C.Levels > 32 then JpxFail('too many decomposition levels');
  C.Xcb := (FData[J] and $F) + 2; Inc(J);
  C.Ycb := (FData[J] and $F) + 2; Inc(J);
  if C.Xcb + C.Ycb > 12 then JpxFail('code-blocks too large');
  Style := FData[J]; Inc(J);
  C.Bypass := (Style and 1) <> 0;
  C.ResetCx := (Style and 2) <> 0;
  C.TermAll := (Style and 4) <> 0;
  C.VCausal := (Style and 8) <> 0;
  C.PredTerm := (Style and 16) <> 0;
  C.SegSym := (Style and 32) <> 0;
  (* jpx20: Part 15 (HTJ2K) block coding (bit 6); jpx19: the mixed mode
     (bit 7, HT and Part 1 code-blocks), a Part 2 arbitrary wavelet
     kernel (ATK) *)
  C.HT := (Style and $40) <> 0;
  if (Style and $80) <> 0 then JpxFail('unsupported HTJ2K mixed mode (HT and Part 1 code-blocks)');
  if FData[J] > 1 then JpxFail('unsupported Part 2 wavelet kernel');
  C.Reversible := FData[J] = 1; Inc(J);
  for I := 0 to 32 do
  begin
    C.PPx[I] := 15;
    C.PPy[I] := 15;
  end;
  if C.CustomPrecincts then
  begin
    I := 0;
    while (J < E) and (I <= 32) do
    begin
      C.PPx[I] := FData[J] and $F;
      C.PPy[I] := FData[J] shr 4;
      Inc(J);
      Inc(I);
    end;
  end;
  C.Valid := True;
end;

procedure TJpxDecoder.ReadQuant(P, Len: Integer; var Q: TJpxQuant);
var
  J, E, S, Sz: Integer;
begin
  E := P + Len;
  J := P;
  S := FData[J]; Inc(J);
  case S and $1F of
    0: begin Sz := 8; Q.Expounded := True; end;
    1: begin Sz := 16; Q.Expounded := False; end;
    2: begin Sz := 16; Q.Expounded := True; end;
  else
    JpxFail('invalid quantisation style');
    Sz := 8;
  end;
  Q.NoQuant := Sz = 8;
  Q.Guard := S shr 5;
  Q.N := 0;
  while (J < E) and (Q.N <= 97) do
  begin
    if Sz = 8 then
    begin
      Q.Eps[Q.N] := FData[J] shr 3;
      Q.Mu[Q.N] := 0;
      Inc(J);
    end
    else
    begin
      if J + 1 >= Length(FData) then Break;
      Q.Eps[Q.N] := FData[J] shr 3;
      Q.Mu[Q.N] := ((FData[J] and 7) shl 8) or FData[J + 1];
      Inc(J, 2);
    end;
    Inc(Q.N);
  end;
  Q.Valid := True;
end;

procedure AddSeg(var Segs: TJpxSegArray; var N: Integer; Z, S, L: Integer);
begin
  if N >= Length(Segs) then SetLength(Segs, N * 2 + 8);
  Segs[N].Z := Z;
  Segs[N].S := S;
  Segs[N].L := L;
  Inc(N);
end;

(* the segments' data in the order of their indices (stable) *)
procedure TJpxDecoder.JoinSegs(var Segs: TJpxSegArray; N: Integer; var Buf: TBytes; var Len: Integer);
var
  I, J: Integer;
  T: TJpxSeg;
begin
  for I := 1 to N - 1 do
  begin
    T := Segs[I];
    J := I - 1;
    while (J >= 0) and (Segs[J].Z > T.Z) do
    begin
      Segs[J + 1] := Segs[J];
      Dec(J);
    end;
    Segs[J + 1] := T;
  end;
  for I := 0 to N - 1 do AppendBytes(Buf, Len, FData, Segs[I].S, Segs[I].L);
end;

procedure TJpxDecoder.ParseCodestream(S, E: Integer);
var
  P, Code, Len, I, J, NX, NY, TX, TY, CI, TileIdx, PartIdx, DataEnd: Integer;
  Psot: Int64;
  T, Cur: TJpxTile;
  MainHeader: Boolean;
  (* a marker segment's length, checked to lie in the codestream *)
  function MarkerLen(Need: Integer): Integer;
  var
    N: Integer;
  begin
    N := U16(FData, P);
    if (N < Need) or (P + N > E) then JpxFail('truncated marker segment');
    MarkerLen := N;
  end;
  function Siz(Q: Integer): Integer;
  var
    V: Int64;
  begin
    V := U32(FData, Q);
    if V > $3FFFFFFF then JpxFail('invalid image size');
    Siz := Integer(V);
  end;
begin
  P := S;
  MainHeader := True;
  Cur := nil;
  DataEnd := E;
  while P + 1 < E do
  begin
    Code := U16(FData, P);
    Inc(P, 2);
    Len := 0;
    case Code of
      $FF4F: MainHeader := True;
      $FFD9: Break;
      $FF51:
        begin
          Len := MarkerLen(41);
          FXsiz := Siz(P + 4);
          FYsiz := Siz(P + 8);
          FXOsiz := Siz(P + 12);
          FYOsiz := Siz(P + 16);
          FXTsiz := Siz(P + 20);
          FYTsiz := Siz(P + 24);
          FXTOsiz := Siz(P + 28);
          FYTOsiz := Siz(P + 32);
          FNComp := U16(FData, P + 36);
          (* jpx20: Rsiz bit 14, a Part 15 (HTJ2K) codestream, as any
             other (its CAP / CPF markers are skipped); Part 2 (bit 15)
             fails only at what is unsupported below *)
          if (FNComp < 1) or (FNComp > 16384) then JpxFail('unsupported component count');
          if Len < 38 + 3 * FNComp then JpxFail('truncated SIZ marker');
          if FHaveSiz then JpxFail('a second SIZ marker');
          if (FXTOsiz > FXOsiz) or (FYTOsiz > FYOsiz) or (FXTOsiz + FXTsiz <= FXOsiz) or
            (FYTOsiz + FYTsiz <= FYOsiz) then JpxFail('invalid tile offset');
          if (FXsiz <= FXOsiz) or (FYsiz <= FYOsiz) or (FXTsiz <= 0) or (FYTsiz <= 0) then
            JpxFail('invalid image size');
          if Int64(FXsiz - FXOsiz) * (FYsiz - FYOsiz) > 256 * 1000 * 1000 then JpxFail('image too large');
          SetLength(FComps, FNComp);
          J := P + 38;
          for I := 0 to FNComp - 1 do
          begin
            FComps[I].Precision := (FData[J] and $7F) + 1;
            if FComps[I].Precision > 30 then JpxFail('unsupported sample precision');
            FComps[I].Signed := (FData[J] and $80) <> 0;
            FComps[I].XR := Max(1, FData[J + 1]);
            FComps[I].YR := Max(1, FData[J + 2]);
            Inc(J, 3);
          end;
          SetLength(FCoc, FNComp);
          SetLength(FQcc, FNComp);
          SetLength(FRoi, FNComp);
          for I := 0 to FNComp - 1 do FRoi[I] := 0;
          NX := CeilDiv(FXsiz - FXTOsiz, FXTsiz);
          NY := CeilDiv(FYsiz - FYTOsiz, FYTsiz);
          if Int64(NX) * NY > 65535 then JpxFail('too many tiles');
          for TY := 0 to NY - 1 do
            for TX := 0 to NX - 1 do
            begin
              T := TJpxTile.Create;
              T.X0 := Max(FXTOsiz + TX * FXTsiz, FXOsiz);
              T.Y0 := Max(FYTOsiz + TY * FYTsiz, FYOsiz);
              T.X1 := Min(FXTOsiz + (TX + 1) * FXTsiz, FXsiz);
              T.Y1 := Min(FYTOsiz + (TY + 1) * FYTsiz, FYsiz);
              FTiles.Add(T);
            end;
          FHaveSiz := True;
        end;
      $FF52:
        begin
          Len := MarkerLen(12);
          if MainHeader then ReadCod(P, Len, FCod, False)
          else if Cur <> nil then
          begin
            ReadCod(P, Len, Cur.Cod, False);
            for I := 0 to High(Cur.CocT) do Cur.CocT[I].Valid := False;
          end;
        end;
      $FF53:
        begin
          Len := MarkerLen(9);
          if FNComp < 257 then CI := FData[P + 2] else CI := U16(FData, P + 2);
          if (CI >= 0) and (CI < FNComp) then
          begin
            if MainHeader then
            begin
              FCoc[CI] := FCod;
              ReadCod(P, Len, FCoc[CI], True);
            end
            else if Cur <> nil then
            begin
              Cur.CocT[CI] := Cur.Cod;
              ReadCod(P, Len, Cur.CocT[CI], True);
            end;
          end;
        end;
      $FF5C:
        begin
          Len := MarkerLen(3);
          if MainHeader then ReadQuant(P + 2, Len - 2, FQcd)
          else if Cur <> nil then
          begin
            ReadQuant(P + 2, Len - 2, Cur.QcdT);
            for I := 0 to High(Cur.QccT) do Cur.QccT[I].Valid := False;
          end;
        end;
      $FF5D:
        begin
          Len := MarkerLen(4);
          if FNComp < 257 then
          begin
            CI := FData[P + 2];
            J := P + 3;
          end
          else
          begin
            CI := U16(FData, P + 2);
            J := P + 4;
          end;
          if (CI >= 0) and (CI < FNComp) then
          begin
            if MainHeader then ReadQuant(J, Len - (J - P), FQcc[CI])
            else if Cur <> nil then ReadQuant(J, Len - (J - P), Cur.QccT[CI]);
          end;
        end;
      $FF90:
        begin
          if not FHaveSiz then JpxFail('no SIZ marker');
          Len := MarkerLen(10);
          TileIdx := U16(FData, P + 2);
          Psot := U32(FData, P + 4);
          PartIdx := FData[P + 8];
          if Psot = 0 then DataEnd := E else DataEnd := Integer(Min(Int64(E), Int64(P - 2) + Psot));
          if DataEnd < P + Len then DataEnd := P + Len;
          if (TileIdx < 0) or (TileIdx >= FTiles.Count) then JpxFail('invalid tile index');
          MainHeader := False;
          Cur := TJpxTile(FTiles[TileIdx]);
          if PartIdx < 0 then PartIdx := 0;
          if not Cur.Inited then
          begin
            Cur.Inited := True;
            Cur.Cod := FCod;
            SetLength(Cur.CocT, FNComp);
            SetLength(Cur.QccT, FNComp);
            SetLength(Cur.Roi, FNComp);
            for I := 0 to FNComp - 1 do
            begin
              Cur.CocT[I] := FCoc[I];
              Cur.QccT[I] := FQcc[I];
              Cur.Roi[I] := FRoi[I];
            end;
            Cur.QcdT := FQcd;
          end;
          (* pdf18: the packed headers of this tile-part (PPM, A.7.4):
             Nppm, then Nppm bytes *)
          if FHasPpm and not FPpmBuilt then
          begin
            FPpmBuilt := True;
            JoinSegs(FPpmSegs, FNPpmSeg, FPpm, FPpmLen);
          end;
          if FHasPpm then
          begin
            Cur.PackedHdr := True;
            if FPpmPos + 4 <= FPpmLen then
            begin
              Psot := U32(FPpm, FPpmPos);
              Inc(FPpmPos, 4);
              if Psot > FPpmLen - FPpmPos then Psot := FPpmLen - FPpmPos;
              AppendBytes(Cur.PHdr, Cur.PHdrLen, FPpm, FPpmPos, Integer(Psot));
              Inc(FPpmPos, Integer(Psot));
            end;
          end;
        end;
      $FF93:
        begin
          if Cur = nil then JpxFail('SOD without SOT');
          (* pdf18: the tile-parts are decoded together at the end *)
          Cur.Seen := True;
          if DataEnd > P then
          begin
            if Int64(Cur.DataLen) + (DataEnd - P) > MaxInt div 2 then JpxFail('tile too large');
            AppendBytes(Cur.Data, Cur.DataLen, FData, P, DataEnd - P);
          end;
          Len := Max(0, DataEnd - P);
        end;
      (* ---- pdf18: RGN, POC, PPM, PPT ---- *)
      $FF5E:
        begin
          Len := MarkerLen(5);
          if FNComp < 257 then
          begin
            CI := FData[P + 2];
            J := P + 3;
          end
          else
          begin
            CI := U16(FData, P + 2);
            J := P + 4;
          end;
          if J + 1 >= P + Len then JpxFail('truncated RGN marker');
          if FData[J] <> 0 then JpxFail('unsupported region of interest style');
          if (CI >= 0) and (CI < FNComp) then
          begin
            if MainHeader then FRoi[CI] := FData[J + 1]
            else if Cur <> nil then Cur.Roi[CI] := FData[J + 1];
          end;
        end;
      $FF5F:
        begin
          Len := MarkerLen(9);
          if MainHeader then ReadPoc(P + 2, Len - 2, FPocs, FNPoc)
          else if Cur <> nil then ReadPoc(P + 2, Len - 2, Cur.Pocs, Cur.NPoc);
        end;
      $FF60:
        begin
          Len := MarkerLen(3);
          FHasPpm := True;
          AddSeg(FPpmSegs, FNPpmSeg, FData[P + 2], P + 3, Len - 3);
        end;
      $FF61:
        begin
          Len := MarkerLen(3);
          if Cur <> nil then
          begin
            Cur.PackedHdr := True;
            AddSeg(Cur.PptSegs, Cur.NPpt, FData[P + 2], P + 3, Len - 3);
          end;
        end;
      (* ---- end pdf18 ---- *)
      (* ---- jpx20: Part 2 array-based component transforms, output bit
         depths ---- *)
      $FF74, $FF75, $FF77, $FF78:
        begin
          Len := MarkerLen(3);
          if not MainHeader then JpxFail(Format('unsupported Part 2 marker %.4X in a tile-part header', [Code]));
          case Code of
            $FF74: ReadMct(P + 2, Len - 2);
            $FF75: ReadMcc(P + 2, Len - 2);
            $FF77:
              begin
                if FMcoStages >= 0 then JpxFail('a second MCO marker');
                FMcoStages := FData[P + 2];
                if FMcoStages > 1 then JpxFail('unsupported Part 2 component transform in more than one stage');
                if Len - 3 < FMcoStages then JpxFail('truncated MCO marker');
                if FMcoStages = 1 then FMcoMcc := FData[P + 3];
              end;
            $FF78:
              begin
                (* Ncbd (bit 15: one depth for all components), then the
                   depths as in SIZ *)
                if (not FHaveSiz) or (Len < 5) then JpxFail('invalid CBD marker');
                I := U16(FData, P + 2);
                if (I and $8000) <> 0 then
                begin
                  for J := 0 to FNComp - 1 do
                  begin
                    FComps[J].Precision := (FData[P + 4] and $7F) + 1;
                    FComps[J].Signed := (FData[P + 4] and $80) <> 0;
                  end;
                end
                else
                begin
                  if (I <> FNComp) or (Len < 4 + FNComp) then JpxFail('invalid CBD marker');
                  for J := 0 to FNComp - 1 do
                  begin
                    FComps[J].Precision := (FData[P + 4 + J] and $7F) + 1;
                    FComps[J].Signed := (FData[P + 4 + J] and $80) <> 0;
                  end;
                end;
                for J := 0 to FNComp - 1 do
                  if FComps[J].Precision > 30 then JpxFail('unsupported sample precision');
              end;
          end;
        end;
      (* ---- end jpx20 ---- *)
    else
      begin
        if (Code and $FF00) <> $FF00 then JpxFail('invalid marker');
        (* jpx19: ISO 15444-2 Table A.2 (DCO, VMS, DFS, ADS, MCT, MCC,
           NLT, MCO, CBD, ATK) and the Part 15 CAP / CPF markers *)
        if (Code >= $FF70) and (Code <= $FF79) then
          JpxFail(Format('unsupported Part 2 marker %.4X', [Code]));
        if (Code >= $FF30) and (Code <= $FF3F) then Len := 0
        else Len := MarkerLen(2);
      end;
    end;
    Inc(P, Len);
  end;
  (* pdf18: each tile's packets, from all its tile-parts *)
  for I := 0 to FTiles.Count - 1 do
  begin
    T := TJpxTile(FTiles[I]);
    if not T.Seen then Continue;
    if T.NPpt > 0 then JoinSegs(T.PptSegs, T.NPpt, T.PHdr, T.PHdrLen);
    BuildTile(T);
    BuildPackets(T);
    T.Built := True;
    ParsePackets(T);
  end;
end;

(* ---- jpx20: ISO 15444-2 A.3.7 - A.3.9, written after the ISO text,
   the markers taken as OpenJPEG (j2k.c, opj_j2k_read_mct / mcc / mco
   and opj_j2k_add_mct, BSD-2) takes them:
   arrays in one marker each, one collection an MCC marker, array-based
   decorrelation with the components in order, one stage.  Unlike
   OpenJPEG, integer elements are read signed. ---- *)
procedure TJpxDecoder.ReadMct(P, Len: Integer);
var
  I, V: Integer;
begin
  (* Zmct, Imct, Ymct *)
  if Len < 6 then JpxFail('truncated MCT marker');
  if (U16(FData, P) <> 0) or (U16(FData, P + 4) <> 0) then
    JpxFail('unsupported Part 2 MCT array in more than one marker');
  V := U16(FData, P + 2);
  if (V and $F000) <> 0 then JpxFail('invalid MCT marker');
  if (V and $FF) = 0 then JpxFail('invalid MCT array index');
  for I := 0 to FNMct - 1 do
    if FMctRec[I].Idx = V and $FF then JpxFail('a second MCT array of one index');
  if FNMct >= Length(FMctRec) then SetLength(FMctRec, FNMct * 2 + 4);
  FMctRec[FNMct].Idx := V and $FF;
  FMctRec[FNMct].Typ := (V shr 8) and 3;
  FMctRec[FNMct].Elt := (V shr 10) and 3;
  FMctRec[FNMct].S := P + 6;
  FMctRec[FNMct].L := Len - 6;
  if FMctRec[FNMct].Typ = 3 then JpxFail('invalid MCT array type');
  Inc(FNMct);
end;

procedure TJpxDecoder.ReadMcc(P, Len: Integer);
var
  J, E, N, W, I, Q, K: Integer;
begin
  (* Zmcc, Imcc, Ymcc, Qmcc *)
  E := P + Len;
  if Len < 7 then JpxFail('truncated MCC marker');
  if (U16(FData, P) <> 0) or (U16(FData, P + 3) <> 0) then
    JpxFail('unsupported Part 2 MCC marker in more than one segment');
  if FNMcc >= Length(FMcc) then SetLength(FMcc, FNMcc * 2 + 4);
  FMcc[FNMcc].Idx := FData[P + 2];
  FMcc[FNMcc].Deco := 0;
  FMcc[FNMcc].Offs := 0;
  Q := U16(FData, P + 5);
  if Q > 1 then JpxFail('unsupported Part 2 MCC marker of more than one collection');
  J := P + 7;
  if Q = 1 then
  begin
    if J + 3 > E then JpxFail('truncated MCC marker');
    (* Xmcc: 0 dependency, 1 decorrelation, 3 wavelet-based *)
    if FData[J] <> 1 then JpxFail(Format('unsupported Part 2 component transform (type %d)', [FData[J]]));
    Inc(J);
    (* Nmcc and the input components, Mmcc and the output components:
       all the components, in order *)
    for I := 0 to 1 do
    begin
      if J + 2 > E then JpxFail('truncated MCC marker');
      N := U16(FData, J);
      Inc(J, 2);
      if (N and $8000) <> 0 then W := 2 else W := 1;
      N := N and $7FFF;
      if N <> FNComp then JpxFail('unsupported Part 2 component transform of some of the components');
      if J + N * W > E then JpxFail('truncated MCC marker');
      for Q := 0 to N - 1 do
      begin
        if W = 1 then K := FData[J + Q] else K := U16(FData, J + 2 * Q);
        if K <> Q then JpxFail('unsupported Part 2 component transform with reordered components');
      end;
      Inc(J, N * W);
    end;
    (* Tmcc: reversible flag (bit 16), offset and decorrelation indices *)
    if J + 3 > E then JpxFail('truncated MCC marker');
    if (FData[J] and 1) <> 0 then JpxFail('unsupported Part 2 reversible component transform');
    FMcc[FNMcc].Offs := FData[J + 1];
    FMcc[FNMcc].Deco := FData[J + 2];
  end;
  Inc(FNMcc);
end;

(* the one stage of the MCO marker: the matrix and the offsets *)
procedure TJpxDecoder.ResolveMct;
var
  I, N, Sz: Integer;
  M: PJpxMcc;
  R: TJpxMctRec;
  B: Int64;
  Sg: Single;
  Db: Double;
  function Elem(const R: TJpxMctRec; I: Integer): Double;
  var
    Q: Integer;
  begin
    Q := R.S + I * Sz;
    case R.Elt of
      0: Elem := SmallInt(U16(FData, Q));
      1: Elem := LongInt(U32(FData, Q));
      2:
        begin
          B := U32(FData, Q);
          Move(B, Sg, 4);
          if not ((Sg > -1E30) and (Sg < 1E30)) then JpxFail('invalid MCT array element');
          Elem := Sg;
        end;
    else
      begin
        B := (Int64(U32(FData, Q)) shl 32) or U32(FData, Q + 4);
        Move(B, Db, 8);
        if not ((Db > -1E30) and (Db < 1E30)) then JpxFail('invalid MCT array element');
        Elem := Db;
      end;
    end;
  end;
  function Find(Idx, Typ, Cnt: Integer): Integer;
  var
    I: Integer;
  begin
    for I := 0 to FNMct - 1 do
      if FMctRec[I].Idx = Idx then
      begin
        if FMctRec[I].Typ = 0 then JpxFail('unsupported Part 2 dependency transform');
        if FMctRec[I].Typ <> Typ then JpxFail('invalid MCT array type');
        case FMctRec[I].Elt of 0: Sz := 2; 1, 2: Sz := 4; else Sz := 8; end;
        if FMctRec[I].L <> Cnt * Sz then JpxFail('invalid MCT array size');
        Find := I;
        Exit;
      end;
    JpxFail('missing MCT array');
    Find := -1;
  end;
begin
  FMctOn := False;
  FMctMat := nil;
  FMctOff := nil;
  if FMcoStages < 0 then Exit;
  N := FNComp;
  FMctOn := True;
  SetLength(FMctOff, N);
  for I := 0 to N - 1 do FMctOff[I] := 0;
  if FMcoStages = 0 then Exit;
  M := nil;
  for I := 0 to FNMcc - 1 do
    if FMcc[I].Idx = FMcoMcc then M := @FMcc[I];
  if M = nil then JpxFail('missing MCC marker');
  if M^.Deco <> 0 then
  begin
    if Int64(N) * N > 4096 then JpxFail('unsupported Part 2 component transform of so many components');
    R := FMctRec[Find(M^.Deco, 1, N * N)];
    SetLength(FMctMat, N * N);
    for I := 0 to N * N - 1 do FMctMat[I] := Elem(R, I);
  end;
  if M^.Offs <> 0 then
  begin
    R := FMctRec[Find(M^.Offs, 2, N)];
    for I := 0 to N - 1 do
    begin
      Db := Elem(R, I);
      if (Db < -1E9) or (Db > 1E9) then JpxFail('invalid MCT offset');
      (* OpenJPEG: the float32 / float64 offsets truncated *)
      FMctOff[I] := Trunc(Db);
    end;
  end;
end;
(* ---- end jpx20 ---- *)

(* pdf18: POC entries (A.6.6); CEpoc 0 = 256 (8-bit indices) *)
procedure TJpxDecoder.ReadPoc(P, Len: Integer; var Pocs: TJpxPocArray; var NPoc: Integer);
var
  Sz, J, E: Integer;
begin
  if FNComp < 257 then Sz := 7 else Sz := 9;
  J := P;
  E := P + Len;
  while J + Sz <= E do
  begin
    if NPoc >= Length(Pocs) then SetLength(Pocs, NPoc * 2 + 4);
    Pocs[NPoc].RS := FData[J];
    if Sz = 7 then
    begin
      Pocs[NPoc].CS := FData[J + 1];
      Pocs[NPoc].LYE := U16(FData, J + 2);
      Pocs[NPoc].RE := FData[J + 4];
      Pocs[NPoc].CE := FData[J + 5];
      if Pocs[NPoc].CE = 0 then Pocs[NPoc].CE := 256;
      Pocs[NPoc].Prog := FData[J + 6];
    end
    else
    begin
      Pocs[NPoc].CS := U16(FData, J + 1);
      Pocs[NPoc].LYE := U16(FData, J + 3);
      Pocs[NPoc].RE := FData[J + 5];
      Pocs[NPoc].CE := U16(FData, J + 6);
      if Pocs[NPoc].CE = 0 then Pocs[NPoc].CE := 16384;
      Pocs[NPoc].Prog := FData[J + 8];
    end;
    if Pocs[NPoc].Prog > 4 then JpxFail('invalid progression order');
    Inc(NPoc);
    Inc(J, Sz);
  end;
end;

(* B.5 - B.7: resolutions, subbands, precincts and code-blocks *)
procedure TJpxDecoder.BuildTile(T: TJpxTile);
var
  C, R, Scale, BScale, K, XcbP, YcbP, PI_, PJ, PNo: Integer;
  TC: TJpxTileComp;
  Rs: TJpxRes;
  B: TJpxBand;
  Cb: TJpxCb;
  Pr: TJpxPrec;
  Cod: TJpxCodingStyle;
  function BandCoord(V, S: Integer; Hi: Boolean): Integer;
  begin
    (* ceil(V / S - 1/2) for the high-pass bands *)
    if Hi then BandCoord := CeilDiv(2 * V - S, 2 * S) else BandCoord := CeilDiv(V, S);
  end;
  procedure AddBand(Kind: Integer);
  var
    HX, HY: Boolean;
    CbW, CbH, X0c, Y0c, X1c, Y1c, I, J: Integer;
  begin
    B := TJpxBand.Create;
    B.Kind := Kind;
    B.Res := Rs;
    HX := (Kind = BandHL) or (Kind = BandHH);
    HY := (Kind = BandLH) or (Kind = BandHH);
    if Kind = BandLL then
    begin
      B.X0 := CeilDiv(TC.X0, Scale); B.Y0 := CeilDiv(TC.Y0, Scale);
      B.X1 := CeilDiv(TC.X1, Scale); B.Y1 := CeilDiv(TC.Y1, Scale);
    end
    else
    begin
      B.X0 := BandCoord(TC.X0, BScale, HX); B.Y0 := BandCoord(TC.Y0, BScale, HY);
      B.X1 := BandCoord(TC.X1, BScale, HX); B.Y1 := BandCoord(TC.Y1, BScale, HY);
    end;
    Rs.Bands.Add(B);
    SetLength(B.Precs, Rs.NumPrec);
    if (B.X1 <= B.X0) or (B.Y1 <= B.Y0) then Exit;
    CbW := 1 shl XcbP;
    CbH := 1 shl YcbP;
    X0c := B.X0 shr XcbP;
    Y0c := B.Y0 shr YcbP;
    X1c := (B.X1 + CbW - 1) shr XcbP;
    Y1c := (B.Y1 + CbH - 1) shr YcbP;
    for J := Y0c to Y1c - 1 do
      for I := X0c to X1c - 1 do
      begin
        Cb := TJpxCb.Create;
        Cb.Cbx := I;
        Cb.Cby := J;
        Cb.X0 := Max(B.X0, CbW * I);
        Cb.Y0 := Max(B.Y0, CbH * J);
        Cb.X1 := Min(B.X1, CbW * (I + 1));
        Cb.Y1 := Min(B.Y1, CbH * (J + 1));
        Cb.Lblock := 3;
        if (Cb.X1 <= Cb.X0) or (Cb.Y1 <= Cb.Y0) then
        begin
          Cb.Free;
          Continue;
        end;
        (* the precinct grid is anchored at 0 in the band's coordinates;
           pdf18: numbered from the resolution's first precinct (a band
           can start in the next one) *)
        PI_ := (Cb.X0 shr Rs.PWsub) - (Rs.X0 shr Rs.PW);
        PJ := (Cb.Y0 shr Rs.PHsub) - (Rs.Y0 shr Rs.PH);
        PNo := PI_ + PJ * Rs.NumWide;
        if (PNo < 0) or (PNo >= Rs.NumPrec) then
        begin
          Cb.Free;
          Continue;
        end;
        Cb.PrecNo := PNo;
        B.Cbs.Add(Cb);
        Pr := B.Precs[PNo];
        if Pr = nil then
        begin
          Pr := TJpxPrec.Create;
          Pr.CbxMin := I; Pr.CbyMin := J; Pr.CbxMax := I; Pr.CbyMax := J;
          B.Precs[PNo] := Pr;
        end
        else
        begin
          Pr.CbxMin := Min(Pr.CbxMin, I); Pr.CbxMax := Max(Pr.CbxMax, I);
          Pr.CbyMin := Min(Pr.CbyMin, J); Pr.CbyMax := Max(Pr.CbyMax, J);
        end;
        Cb.Prec := Pr;
        Rs.PrecCbs[PNo].Add(Cb);
      end;
  end;
begin
  for C := 0 to FNComp - 1 do
  begin
    TC := TJpxTileComp.Create;
    T.Comps.Add(TC);
    TC.X0 := CeilDiv(T.X0, FComps[C].XR);
    TC.Y0 := CeilDiv(T.Y0, FComps[C].YR);
    TC.X1 := CeilDiv(T.X1, FComps[C].XR);
    TC.Y1 := CeilDiv(T.Y1, FComps[C].YR);
    if T.CocT[C].Valid then TC.Cod := T.CocT[C] else TC.Cod := T.Cod;
    if T.QccT[C].Valid then TC.Qcd := T.QccT[C] else TC.Qcd := T.QcdT;
    if C < Length(T.Roi) then TC.RoiShift := T.Roi[C];
    Cod := TC.Cod;
    if not Cod.Valid then JpxFail('no COD marker');
    if not TC.Qcd.Valid then JpxFail('no QCD marker');
    for R := 0 to Cod.Levels do
    begin
      Rs := TJpxRes.Create;
      TC.Res.Add(Rs);
      Rs.Level := R;
      Scale := 1 shl (Cod.Levels - R);
      Rs.X0 := CeilDiv(TC.X0, Scale);
      Rs.Y0 := CeilDiv(TC.Y0, Scale);
      Rs.X1 := CeilDiv(TC.X1, Scale);
      Rs.Y1 := CeilDiv(TC.Y1, Scale);
      Rs.PW := Cod.PPx[Min(R, 32)];
      Rs.PH := Cod.PPy[Min(R, 32)];
      if R > 0 then
      begin
        XcbP := Min(Cod.Xcb, Rs.PW - 1);
        YcbP := Min(Cod.Ycb, Rs.PH - 1);
        Rs.PWsub := Rs.PW - 1;
        Rs.PHsub := Rs.PH - 1;
      end
      else
      begin
        XcbP := Min(Cod.Xcb, Rs.PW);
        YcbP := Min(Cod.Ycb, Rs.PH);
        Rs.PWsub := Rs.PW;
        Rs.PHsub := Rs.PH;
      end;
      if (XcbP < 0) or (YcbP < 0) or (Rs.PWsub < 0) or (Rs.PHsub < 0) then JpxFail('invalid precinct size');
      if Rs.X1 > Rs.X0 then
        Rs.NumWide := CeilDiv(Rs.X1, 1 shl Rs.PW) - FloorDiv(Rs.X0, 1 shl Rs.PW)
      else
        Rs.NumWide := 0;
      if Rs.Y1 > Rs.Y0 then
        Rs.NumHigh := CeilDiv(Rs.Y1, 1 shl Rs.PH) - FloorDiv(Rs.Y0, 1 shl Rs.PH)
      else
        Rs.NumHigh := 0;
      Rs.NumPrec := Rs.NumWide * Rs.NumHigh;
      if Rs.NumPrec > 1 shl 20 then JpxFail('too many precincts');
      SetLength(Rs.PrecCbs, Rs.NumPrec);
      for K := 0 to Rs.NumPrec - 1 do Rs.PrecCbs[K] := TList.Create;
      if R = 0 then
        AddBand(BandLL)
      else
      begin
        BScale := 1 shl (Cod.Levels - R + 1);
        AddBand(BandHL);
        AddBand(BandLH);
        AddBand(BandHH);
      end;
    end;
  end;
end;

(* B.12: the packet order of the tile (pdf18: after B.12.1 - the
   position orders step through the reference grid and take a precinct
   where a component's resolution starts one; with POC, A.6.6, each
   progression adds the packets not included before) *)
procedure TJpxDecoder.BuildPackets(T: TJpxTile);
var
  Layers, MaxLev, I, C, R: Integer;
  Pocs: TJpxPocArray;
  NPoc: Integer;
  TCs: array of TJpxTileComp;
  function Levels(AC: Integer): Integer;
  begin
    Levels := TCs[AC].Cod.Levels;
  end;
  function ResOf(AC, AR: Integer): TJpxRes;
  begin
    ResOf := TJpxRes(TCs[AC].Res[AR]);
  end;
  procedure Add(AC, AR, AP, AL: Integer);
  var
    Rs: TJpxRes;
  begin
    Rs := ResOf(AC, AR);
    (* each packet once, its layers in order *)
    if Rs.LayNext[AP] <> AL then Exit;
    Rs.LayNext[AP] := AL + 1;
    if T.NPackets >= Length(T.Packets) then SetLength(T.Packets, T.NPackets * 2 + 64);
    T.Packets[T.NPackets].C := AC;
    T.Packets[T.NPackets].R := AR;
    T.Packets[T.NPackets].P := AP;
    T.Packets[T.NPackets].L := AL;
    Inc(T.NPackets);
  end;
  (* 2^E as a 64-bit value, capped *)
  function P2(E: Integer): Int64;
  begin
    if E > 50 then E := 50;
    if E < 0 then E := 0;
    P2 := Int64(1) shl E;
  end;
  function CeilDiv64(A, B: Int64): Int64;
  begin
    CeilDiv64 := (A + B - 1) div B;
  end;
  function FloorDivP2(A: Int64; E: Integer): Int64;
  begin
    FloorDivP2 := A div P2(E);
  end;
  (* the precinct of (AC, AR) that starts at the reference grid point
     (X, Y), or -1 *)
  function PrecAt(X, Y: Int64; AC, AR: Integer): Integer;
  var
    Lev: Integer;
    Rs: TJpxRes;
    PI_, PJ: Int64;
  begin
    PrecAt := -1;
    Rs := ResOf(AC, AR);
    if (Rs.NumPrec = 0) or (Rs.X1 <= Rs.X0) or (Rs.Y1 <= Rs.Y0) then Exit;
    Lev := Levels(AC) - AR;
    if not ((Y mod (FComps[AC].YR * P2(Rs.PH + Lev)) = 0) or
      ((Y = T.Y0) and ((Int64(Rs.Y0) * P2(Lev)) mod P2(Rs.PH + Lev) <> 0))) then Exit;
    if not ((X mod (FComps[AC].XR * P2(Rs.PW + Lev)) = 0) or
      ((X = T.X0) and ((Int64(Rs.X0) * P2(Lev)) mod P2(Rs.PW + Lev) <> 0))) then Exit;
    PI_ := FloorDivP2(CeilDiv64(X, FComps[AC].XR * P2(Lev)), Rs.PW) - FloorDivP2(Rs.X0, Rs.PW);
    PJ := FloorDivP2(CeilDiv64(Y, FComps[AC].YR * P2(Lev)), Rs.PH) - FloorDivP2(Rs.Y0, Rs.PH);
    if (PI_ < 0) or (PJ < 0) or (PI_ >= Rs.NumWide) or (PJ >= Rs.NumHigh) then Exit;
    PrecAt := Integer(PI_ + PJ * Rs.NumWide);
  end;
  (* the smallest precinct step in the reference grid of components
     C0..C1 - 1 *)
  procedure Steps(C0, C1: Integer; out DX, DY: Int64);
  var
    CC, RR, Lev: Integer;
    Rs: TJpxRes;
    V: Int64;
  begin
    DX := P2(40);
    DY := P2(40);
    for CC := C0 to C1 - 1 do
      for RR := 0 to Levels(CC) do
      begin
        Rs := ResOf(CC, RR);
        Lev := Levels(CC) - RR;
        V := FComps[CC].XR * P2(Rs.PW + Lev);
        if V < DX then DX := V;
        V := FComps[CC].YR * P2(Rs.PH + Lev);
        if V < DY then DY := V;
      end;
    if DX < 1 then DX := 1;
    if DY < 1 then DY := 1;
  end;
  procedure Progression(Prog, R0, R1, C0, C1, LYE: Integer);
  var
    L, RR, CC, K: Integer;
    X, Y, DX, DY: Int64;
    Rs: TJpxRes;
  begin
    if R1 > MaxLev + 1 then R1 := MaxLev + 1;
    if C1 > FNComp then C1 := FNComp;
    if LYE > Layers then LYE := Layers;
    if (R0 >= R1) or (C0 >= C1) or (LYE <= 0) then Exit;
    case Prog of
      0: (* LRCP *)
        for L := 0 to LYE - 1 do
          for RR := R0 to R1 - 1 do
            for CC := C0 to C1 - 1 do
              if RR <= Levels(CC) then
              begin
                Rs := ResOf(CC, RR);
                for K := 0 to Rs.NumPrec - 1 do Add(CC, RR, K, L);
              end;
      1: (* RLCP *)
        for RR := R0 to R1 - 1 do
          for L := 0 to LYE - 1 do
            for CC := C0 to C1 - 1 do
              if RR <= Levels(CC) then
              begin
                Rs := ResOf(CC, RR);
                for K := 0 to Rs.NumPrec - 1 do Add(CC, RR, K, L);
              end;
      2: (* RPCL *)
        begin
          Steps(C0, C1, DX, DY);
          for RR := R0 to R1 - 1 do
          begin
            Y := T.Y0;
            while Y < T.Y1 do
            begin
              X := T.X0;
              while X < T.X1 do
              begin
                for CC := C0 to C1 - 1 do
                  if RR <= Levels(CC) then
                  begin
                    K := PrecAt(X, Y, CC, RR);
                    if K >= 0 then
                      for L := 0 to LYE - 1 do Add(CC, RR, K, L);
                  end;
                X := X + DX - (X mod DX);
              end;
              Y := Y + DY - (Y mod DY);
            end;
          end;
        end;
      3: (* PCRL *)
        begin
          Steps(C0, C1, DX, DY);
          Y := T.Y0;
          while Y < T.Y1 do
          begin
            X := T.X0;
            while X < T.X1 do
            begin
              for CC := C0 to C1 - 1 do
                for RR := R0 to Min(R1 - 1, Levels(CC)) do
                begin
                  K := PrecAt(X, Y, CC, RR);
                  if K >= 0 then
                    for L := 0 to LYE - 1 do Add(CC, RR, K, L);
                end;
              X := X + DX - (X mod DX);
            end;
            Y := Y + DY - (Y mod DY);
          end;
        end;
      4: (* CPRL *)
        for CC := C0 to C1 - 1 do
        begin
          Steps(CC, CC + 1, DX, DY);
          Y := T.Y0;
          while Y < T.Y1 do
          begin
            X := T.X0;
            while X < T.X1 do
            begin
              for RR := R0 to Min(R1 - 1, Levels(CC)) do
              begin
                K := PrecAt(X, Y, CC, RR);
                if K >= 0 then
                  for L := 0 to LYE - 1 do Add(CC, RR, K, L);
              end;
              X := X + DX - (X mod DX);
            end;
            Y := Y + DY - (Y mod DY);
          end;
        end;
    else
      JpxFail('unsupported progression order');
    end;
  end;
begin
  Layers := Max(1, T.Cod.Layers);
  SetLength(TCs, FNComp);
  for C := 0 to FNComp - 1 do TCs[C] := TJpxTileComp(T.Comps[C]);
  MaxLev := 0;
  for C := 0 to FNComp - 1 do MaxLev := Max(MaxLev, Levels(C));
  for C := 0 to FNComp - 1 do
    for R := 0 to Levels(C) do
    begin
      SetLength(ResOf(C, R).LayNext, ResOf(C, R).NumPrec);
      for I := 0 to ResOf(C, R).NumPrec - 1 do ResOf(C, R).LayNext[I] := 0;
    end;
  T.NPackets := 0;
  (* a tile's POC replaces the main header's *)
  if T.NPoc > 0 then
  begin
    Pocs := T.Pocs;
    NPoc := T.NPoc;
  end
  else
  begin
    Pocs := FPocs;
    NPoc := FNPoc;
  end;
  if NPoc = 0 then
    Progression(T.Cod.Progression, 0, MaxLev + 1, 0, FNComp, Layers)
  else
    for I := 0 to NPoc - 1 do
      Progression(Pocs[I].Prog, Pocs[I].RS, Pocs[I].RE, Pocs[I].CS, Pocs[I].CE, Pocs[I].LYE);
  T.NextPacket := 0;
end;

(* B.10: packet headers and bodies of a tile (pdf18: all its tile-parts;
   the headers inline or packed in PPM / PPT, A.7.4 / A.7.5) *)
procedure TJpxDecoder.ParsePackets(T: TJpxTile);
var
  Pos, BufSize, E, BPos, BEnd: Integer;
  HD: TBytes;
  Buf: Int64;
  SkipNext: Boolean;
  Pk: TJpxPacket;
  Rs: TJpxRes;
  Cbs: TList;
  I, K, Col, Row, Passes, Bits, Len, NQ: Integer;
  Cb: TJpxCb;
  Pr: TJpxPrec;
  Incl, First: Boolean;
  QCb: array of TJpxCb;
  QLen, QPasses: TIntArray;
  Sop, Eph: Boolean;
  Cod: TJpxCodingStyle;
  SegN, Pp: Integer;
  procedure Queue(ACb: TJpxCb; ALen, APasses: Integer);
  begin
    if NQ >= Length(QCb) then
    begin
      SetLength(QCb, NQ * 2 + 8);
      SetLength(QLen, NQ * 2 + 8);
      SetLength(QPasses, NQ * 2 + 8);
    end;
    QCb[NQ] := ACb;
    QLen[NQ] := ALen;
    QPasses[NQ] := APasses;
    Inc(NQ);
  end;
  function LenBits(N: Integer): Integer;
  var
    KK, LB: Integer;
  begin
    LB := Cb.Lblock;
    KK := N;
    while KK > 1 do
    begin
      Inc(LB);
      KK := KK shr 1;
    end;
    LenBits := LB;
  end;
  function ReadBits(Count: Integer): Integer;
  var
    B: Integer;
  begin
    while BufSize < Count do
    begin
      if Pos < E then B := HD[Pos] else B := 0;
      Inc(Pos);
      if SkipNext then
      begin
        Buf := ((Buf shl 7) or B) and $FFFFFFFFFF;
        Inc(BufSize, 7);
        SkipNext := False;
      end
      else
      begin
        Buf := ((Buf shl 8) or B) and $FFFFFFFFFF;
        Inc(BufSize, 8);
      end;
      if B = $FF then SkipNext := True;
    end;
    Dec(BufSize, Count);
    ReadBits := Integer((Buf shr BufSize) and ((Int64(1) shl Count) - 1));
  end;
  procedure AlignToByte;
  begin
    BufSize := 0;
    if SkipNext then
    begin
      Inc(Pos);
      SkipNext := False;
    end;
  end;
  function SkipMarker(V: Integer): Boolean;
  begin
    SkipMarker := False;
    if (Pos >= 1) and (Pos < E) and (HD[Pos - 1] = $FF) and (HD[Pos] = V) then
    begin
      Inc(Pos);
      SkipMarker := True;
    end
    else if (Pos + 1 < E) and (HD[Pos] = $FF) and (HD[Pos + 1] = V) then
    begin
      Inc(Pos, 2);
      SkipMarker := True;
    end;
  end;
  (* an SOP marker segment in the body stream of packed headers *)
  procedure SkipBodySop;
  begin
    if (BPos + 5 < BEnd) and (T.Data[BPos] = $FF) and (T.Data[BPos + 1] = $91) then Inc(BPos, 6);
  end;
  function CodingPasses: Integer;
  var
    V: Integer;
  begin
    if ReadBits(1) = 0 then begin CodingPasses := 1; Exit; end;
    if ReadBits(1) = 0 then begin CodingPasses := 2; Exit; end;
    V := ReadBits(2);
    if V < 3 then begin CodingPasses := V + 3; Exit; end;
    V := ReadBits(5);
    if V < 31 then begin CodingPasses := V + 6; Exit; end;
    CodingPasses := ReadBits(7) + 37;
  end;
begin
  BEnd := T.DataLen;
  if T.PackedHdr then
  begin
    HD := T.PHdr;
    E := T.PHdrLen;
  end
  else
  begin
    HD := T.Data;
    E := T.DataLen;
  end;
  Pos := 0;
  BPos := 0;
  Buf := 0;
  BufSize := 0;
  SkipNext := False;
  Sop := T.Cod.Sop;
  Eph := T.Cod.Eph;
  while (Pos < E) and (T.NextPacket < T.NPackets) do
  begin
    AlignToByte;
    if T.PackedHdr then
    begin
      if Sop then SkipBodySop;
    end
    else if Sop and SkipMarker($91) then Inc(Pos, 4);
    Pk := T.Packets[T.NextPacket];
    Inc(T.NextPacket);
    Rs := TJpxRes(TJpxTileComp(T.Comps[Pk.C]).Res[Pk.R]);
    Cod := TJpxTileComp(T.Comps[Pk.C]).Cod;
    if ReadBits(1) = 0 then
    begin
      (* an empty packet *)
      AlignToByte;
      if Eph then SkipMarker($92);
      Continue;
    end;
    (* the body follows the header in the same stream *)
    Cbs := Rs.PrecCbs[Pk.P];
    NQ := 0;
    for I := 0 to Cbs.Count - 1 do
    begin
      Cb := TJpxCb(Cbs[I]);
      Pr := Cb.Prec;
      Col := Cb.Cbx - Pr.CbxMin;
      Row := Cb.Cby - Pr.CbyMin;
      Incl := False;
      First := False;
      if Cb.Included then
        Incl := ReadBits(1) <> 0
      else
      begin
        if Pr.Incl = nil then
        begin
          Pr.Incl := TJpxTagTree.Create(Pr.CbxMax - Pr.CbxMin + 1, Pr.CbyMax - Pr.CbyMin + 1, Pk.L);
          Pr.Zbp := TJpxTagTree.Create(Pr.CbxMax - Pr.CbxMin + 1, Pr.CbyMax - Pr.CbyMin + 1, -1);
          for K := 0 to Pk.L - 1 do
            if ReadBits(1) <> 0 then JpxFail('invalid tag tree');
        end;
        if InclReset(Pr.Incl, Col, Row, Pk.L) then
          while True do
          begin
            if ReadBits(1) <> 0 then
            begin
              if not InclNextLevel(Pr.Incl) then
              begin
                Cb.Included := True;
                Incl := True;
                First := True;
                Break;
              end;
            end
            else
            begin
              InclIncrement(Pr.Incl, Pk.L);
              Break;
            end;
          end;
      end;
      if not Incl then Continue;
      if First then
      begin
        TagReset(Pr.Zbp, Col, Row);
        K := 0;
        while True do
        begin
          if ReadBits(1) <> 0 then
          begin
            if not TagNextLevel(Pr.Zbp) then Break;
          end
          else
          begin
            TagIncrement(Pr.Zbp);
            Inc(K);
            if K > 64 then JpxFail('invalid zero bit-plane tree');
          end;
        end;
        Cb.ZeroBP := Pr.Zbp.Value;
      end;
      Passes := CodingPasses;
      while ReadBits(1) <> 0 do
      begin
        Inc(Cb.Lblock);
        if Cb.Lblock > 30 then JpxFail('invalid code-block length');
      end;
      (* B.10.7: one length, or one per codeword segment ending in the
         packet (termination, bypass) *)
      SegN := 0;
      for K := 0 to Passes - 1 do
      begin
        Pp := Cb.NPass + K;
        Inc(SegN);
        if SegmentEnds(Cod, Pp) or (K = Passes - 1) then
        begin
          Bits := LenBits(SegN);
          if Bits > 30 then JpxFail('invalid code-block length');
          Len := ReadBits(Bits);
          Queue(Cb, Len, SegN);
          SegN := 0;
        end;
      end;
      Inc(Cb.NPass, Passes);
    end;
    AlignToByte;
    if Eph then SkipMarker($92);
    if not T.PackedHdr then BPos := Pos;
    for I := 0 to NQ - 1 do
    begin
      Len := QLen[I];
      if BPos + Len > BEnd then Len := Max(0, BEnd - BPos);
      QCb[I].AddChunk(BPos, BPos + Len, QPasses[I]);
      if QLen[I] > BEnd - BPos then BPos := BEnd else Inc(BPos, QLen[I]);
    end;
    if not T.PackedHdr then Pos := BPos;
  end;
end;

(* ---- tier 1: Annex D (pdf18: rewritten for speed; the same results) ----
   The block's samples lie in padded arrays (one border sample on each
   side), so neighbour updates need no edge tests; one flag word a sample:
   bits 0..7    the significance of the neighbours for the zero coding
                context (diagonals $10 each, vertical $04, horizontal
                $01), $80 the sample's own;
   bits 8..15   the signs of the significant horizontal / vertical
                neighbours for the sign context: left + $01, - $02,
                right + $04, - $08, up + $10, - $20, down + $40, - $80;
   bit 16       coded in this bit-plane;
   bit 17       not refined yet;
   bit 18       negative.
   The MQ code register is one 32-bit value: C = CHigh * 2^16 + CLow of
   C.3 (the pdf17 decoder's two halves). *)

(* ---- jpx19: the MQ decoder with its registers A, C and CT in local
   variables of each coding pass and the decision written out in place,
   with the exchanges as table lookups and masks (C.3.2); the
   renormalisation shifts up to CT bits at once, the byte input (C.3.3,
   C.3.4, MqRefill) reads segments followed by two $FF bytes, which read
   as the end of the data does (C.3.5). The passes go down whole stripes
   of four written out: the rows of a last, shorter stripe that lie
   outside the code-block carry FOut (and $80), so no pass codes them.
   jpx20: the flags and magnitudes are stored stripe by stripe, column
   by column (the four samples of a stripe column next to each other,
   a guard column at each side and a guard stripe above and below), so
   that the neighbours are at fixed offsets but across stripes.
   The cleanup pass clears the coded bits of the plane as it goes. The
   same decisions as the pdf17 / pdf18 decoder, bit for bit. ---- *)

const
  FVisit = $10000;
  FFirst = $20000;
  FNeg = $40000;
  FOut = $80000;

type
  (* jpx20: a raw segment's bits, one a byte (RawInit), and the next *)
  TJpxRawS = record
    P: PByte;
    Buf: ^TBytes;
  end;

  TJpxIntBuf = array[0..MaxInt div 8] of Integer;
  PJpxIntBuf = ^TJpxIntBuf;
  (* jpx20: the work arrays (indices are never below the guard cells) *)
  PJpxIntWin = PJpxIntBuf;

  (* the work arrays of one thread *)
  TJpxT1 = class
  public
    F, Mg: TIntArray;
    RawBits: TBytes;   (* jpx20 *)
    Cap: Integer;
    procedure Need(N: Integer);
  end;

  (* the state of a code-block's decoding *)
  TJpxT1S = record
    F, Mg: PJpxIntWin;
    SS, BW, NS: Integer;          (* jpx20: the stripe stride, the width, the stripes *)
    Labels: PByteArray;
    VC: Boolean;
    Bp: PByte;
    A, C: Cardinal;
    Ct: Integer;
    Cx: array[0..18] of Byte;
  end;

var
  (* the sign context (bits 0..4) and the xor bit ($80) by the sign byte *)
  JpxSignLut: array[0..255] of Byte;
  (* by a context byte (state shl 1 or MPS): Qe, and the byte after an
     MPS / LPS decision (JpxNextX: the MPS bytes, then the LPS bytes) *)
  JpxQeOf: array[0..255] of Cardinal;
  JpxNextX: array[0..511] of Byte;
  (* the left shifts that set bit 7 of a byte (1..255) *)
  JpxRenorm: array[0..255] of Byte;
  (* jpx20: the bits of a byte, most significant first, one a byte *)
  JpxBitBytes: array[0..255] of Int64;

const
  (* the refinement context by (first refinement) * 2 + (any significant
     neighbour) *)
  JpxMrCx: array[0..3] of Byte = (16, 16, 15, 14);

procedure JpxInitTables;
var
  I, L, R, U, Dn, H, V, C, St, Mps: Integer;
begin
  for I := 0 to 255 do
  begin
    L := 0; R := 0; U := 0; Dn := 0;
    if (I and $01) <> 0 then L := 1 else if (I and $02) <> 0 then L := -1;
    if (I and $04) <> 0 then R := 1 else if (I and $08) <> 0 then R := -1;
    if (I and $10) <> 0 then U := 1 else if (I and $20) <> 0 then U := -1;
    if (I and $40) <> 0 then Dn := 1 else if (I and $80) <> 0 then Dn := -1;
    H := Max(-1, Min(1, L + R));
    V := Max(-1, Min(1, U + Dn));
    C := V + 3 * H;
    if C >= 0 then JpxSignLut[I] := 9 + C else JpxSignLut[I] := (9 - C) or $80;
  end;
  for I := 0 to 255 do
  begin
    St := I shr 1;
    Mps := I and 1;
    if St > 46 then St := 46;
    JpxQeOf[I] := JpxQe[St].Qe;
    JpxNextX[I] := (JpxQe[St].NMps shl 1) or Mps;
    if JpxQe[St].Sw = 1 then JpxNextX[256 + I] := (JpxQe[St].NLps shl 1) or (1 - Mps)
    else JpxNextX[256 + I] := (JpxQe[St].NLps shl 1) or Mps;
  end;
  for I := 0 to 255 do
  begin
    JpxBitBytes[I] := 0;
    for R := 0 to 7 do
      if ((I shr (7 - R)) and 1) <> 0 then
        {$IFDEF ENDIAN_BIG}
        JpxBitBytes[I] := JpxBitBytes[I] or (Int64(1) shl (8 * (7 - R)));
        {$ELSE}
        JpxBitBytes[I] := JpxBitBytes[I] or (Int64(1) shl (8 * R));
        {$ENDIF}
  end;
  JpxRenorm[0] := 8;
  for I := 1 to 255 do
  begin
    R := 0;
    while ((I shl R) and $80) = 0 do Inc(R);
    JpxRenorm[I] := R;
  end;
end;

procedure TJpxT1.Need(N: Integer);
begin
  if N > Cap then
  begin
    Cap := N;
    SetLength(F, N);
    SetLength(Mg, N);
  end;
  FillChar(F[0], N * SizeOf(Integer), 0);
  FillChar(Mg[0], N * SizeOf(Integer), 0);
end;

(* C.3.4: the next byte into C *)
procedure MqByteInS(var S: TJpxT1S); {$IFDEF FPC}inline;{$ENDIF}
begin
  if S.Bp^ = $FF then
  begin
    if PByte(PAnsiChar(S.Bp) + 1)^ > $8F then
    begin
      Inc(S.C, $FF00);
      S.Ct := 8;
    end
    else
    begin
      Inc(S.Bp);
      Inc(S.C, Cardinal(S.Bp^) shl 9);
      S.Ct := 7;
    end;
  end
  else
  begin
    Inc(S.Bp);
    Inc(S.C, Cardinal(S.Bp^) shl 8);
    S.Ct := 8;
  end;
end;

(* C.3.3: the rest of a renormalisation of N > CT shifts *)
procedure MqRefill(var S: TJpxT1S; N: Integer);
var
  Sh: Integer;
begin
  repeat
    S.A := S.A shl S.Ct;
    S.C := S.C shl S.Ct;
    Dec(N, S.Ct);
    MqByteInS(S);
    if N < S.Ct then Sh := N else Sh := S.Ct;
    S.A := S.A shl Sh;
    S.C := S.C shl Sh;
    Dec(S.Ct, Sh);
    Dec(N, Sh);
  until N = 0;
end;

(* C.3.5: the decoder at a segment (P: its first byte, the segment
   followed by $FF $FF) *)
procedure MqInitS(var S: TJpxT1S; P: PByte);
begin
  S.Bp := P;
  S.C := Cardinal(P^) shl 16;
  MqByteInS(S);
  S.C := S.C shl 7;
  Dec(S.Ct, 7);
  S.A := $8000;
end;

(* the exchange and renormalisation of a decision (S.A already less Qe) *)
function MqSlowS(var S: TJpxT1S; Cxp: PByte; Qe: Cardinal): Integer;
var
  X, N, Lw, Lps: Integer;
  A, C, M: Cardinal;
begin
  X := Cxp^;
  A := S.A;
  C := S.C;
  Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; Result := (X and 1) xor Lps;
  Cxp^ := JpxNextX[Lps * 256 + X];
  M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
  if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
  if N <= S.Ct then
  begin
    S.A := A shl N; S.C := C shl N; Dec(S.Ct, N);
  end
  else
  begin
    S.A := A; S.C := C; MqRefill(S, N);
  end;
end;

(* one decision with context Ci (the rare ones: segmentation symbols) *)
function MqDecodeS(var S: TJpxT1S; Ci: Integer): Integer;
var
  D, X, Ct: Integer;
  A, C, Qe: Cardinal;
  Cxp: PByte;
begin
  A := S.A;
  C := S.C;
  Ct := S.Ct;
  Cxp := @S.Cx[Ci]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
  if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
  begin
    C := C - (Qe shl 16); D := X and 1;
  end
  else
  begin
    S.A := A; S.C := C; S.Ct := Ct; D := MqSlowS(S, Cxp, Qe); A := S.A; C := S.C; Ct := S.Ct;
  end;
  S.A := A;
  S.C := C;
  S.Ct := Ct;
  Result := D;
end;

(* the raw bits of a bypass segment (D.6): after a byte $FF only the
   seven low bits of the next are data (bit stuffing); past the end the
   bits read as 1 (as bytes $FF would). jpx20: unstuffed here into one
   byte a bit, followed by more 1 bits than the passes of NSamp samples
   can read. *)
procedure RawInit(var R: TJpxRawS; const Data: TBytes; S, E, NSamp: Integer);
var
  K, B, Prev, Need: Integer;
  Q: PByte;
begin
  Need := (E - S) * 8 + 3 * NSamp + 24;
  if Length(R.Buf^) < Need then SetLength(R.Buf^, Need);
  Q := @R.Buf^[0];
  R.P := Q;
  Prev := 0;
  for K := S to E - 1 do
  begin
    B := Data[K];
    if Prev = $FF then
    begin
      (* the seven bits 6..0, as the first seven of B shl 1 *)
      B := B and $7F;
      PInt64(Q)^ := JpxBitBytes[B shl 1];
      Inc(Q, 7);
    end
    else
    begin
      PInt64(Q)^ := JpxBitBytes[B];
      Inc(Q, 8);
    end;
    Prev := B;
  end;
  FillChar(Q^, 3 * NSamp + 16, 1);
end;

(* D.3.1: significance propagation *)
procedure T1SigPass(var S: TJpxT1S);
var
  A, C, Qe: Cardinal;
  Ct, X, D, V, I, U, Lw, Lps, N: Integer;
  M: Cardinal;
  Bp: PByte;
  F: PJpxIntWin;
  Cxp, Cx: PByte;
  Labels: PByteArray;
  L, SS: Integer;
  Mg: PJpxIntWin;
  BW, NS, I0, J: Integer;
  UpFirst: Boolean;
begin
  F := S.F;
  Mg := S.Mg;
  SS := S.SS;
  BW := S.BW;
  NS := S.NS;
  Labels := S.Labels;
  UpFirst := not S.VC;
  Cx := @S.Cx[0];
  A := S.A;
  C := S.C;
  Ct := S.Ct;
  Bp := S.Bp;
  I0 := 0;
  while I0 < NS do
  begin
    I := (I0 + 1) * SS;
    J := I + 4 * BW;
    repeat
      Inc(I, 4);
      (* nothing to code in a column of no significant samples with no
         significant neighbours *)
      if ((F^[I] or F^[I + 1] or F^[I + 2] or F^[I + 3]) and $FF) = 0 then Continue;
      V := F^[I];
      if Cardinal((V and $FF) - 1) < $7F then
      begin
        Cxp := @Cx[Labels^[V and $FF]]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D <> 0 then
        begin
          L := JpxSignLut[(V shr 8) and $FF];
          Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
          if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
          begin
            C := C - (Qe shl 16); D := X and 1;
          end
          else
          begin
            Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
            Cxp^ := JpxNextX[Lps * 256 + X];
            M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
            if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
            if N <= Ct then
            begin
              A := A shl N; C := C shl N; Dec(Ct, N);
            end
            else
              repeat
                A := A shl Ct; C := C shl Ct; Dec(N, Ct);
                if Bp^ = $FF then
                begin
                  if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                  begin
                    Inc(C, $FF00); Ct := 8;
                  end
                  else
                  begin
                    Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                  end;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
                end;
                if N < Ct then Lw := N else Lw := Ct;
                A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
              until N = 0;
          end;
          D := (D xor (L shr 7)) and 1;
          if UpFirst then
          begin
            U := I - SS + 3;
            Inc(F^[U - 4], $10);
            Inc(F^[U + 4], $10);
            Inc(F^[U], $4004 + (D shl 14));
          end;
          Inc(F^[I - 3], $10);
          Inc(F^[I + 5], $10);
          Inc(F^[I + 1], $1004 + (D shl 12));
          Inc(F^[I - 4], $0401 + (D shl 10));
          Inc(F^[I + 4], $0101 + (D shl 8));
          F^[I] := F^[I] or ($80 or FFirst) or FVisit or (D * FNeg);
          Mg^[I] := 1;
        end
        else
          F^[I] := V or FVisit;
      end;
      V := F^[I + 1];
      if Cardinal((V and $FF) - 1) < $7F then
      begin
        Cxp := @Cx[Labels^[V and $FF]]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D <> 0 then
        begin
          L := JpxSignLut[(V shr 8) and $FF];
          Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
          if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
          begin
            C := C - (Qe shl 16); D := X and 1;
          end
          else
          begin
            Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
            Cxp^ := JpxNextX[Lps * 256 + X];
            M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
            if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
            if N <= Ct then
            begin
              A := A shl N; C := C shl N; Dec(Ct, N);
            end
            else
              repeat
                A := A shl Ct; C := C shl Ct; Dec(N, Ct);
                if Bp^ = $FF then
                begin
                  if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                  begin
                    Inc(C, $FF00); Ct := 8;
                  end
                  else
                  begin
                    Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                  end;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
                end;
                if N < Ct then Lw := N else Lw := Ct;
                A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
              until N = 0;
          end;
          D := (D xor (L shr 7)) and 1;
          Inc(F^[I - 4], $10);
          Inc(F^[I + 4], $10);
          Inc(F^[I], $4004 + (D shl 14));
          Inc(F^[I - 2], $10);
          Inc(F^[I + 6], $10);
          Inc(F^[I + 2], $1004 + (D shl 12));
          Inc(F^[I - 3], $0401 + (D shl 10));
          Inc(F^[I + 5], $0101 + (D shl 8));
          F^[I + 1] := F^[I + 1] or ($80 or FFirst) or FVisit or (D * FNeg);
          Mg^[I + 1] := 1;
        end
        else
          F^[I + 1] := V or FVisit;
      end;
      V := F^[I + 2];
      if Cardinal((V and $FF) - 1) < $7F then
      begin
        Cxp := @Cx[Labels^[V and $FF]]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D <> 0 then
        begin
          L := JpxSignLut[(V shr 8) and $FF];
          Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
          if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
          begin
            C := C - (Qe shl 16); D := X and 1;
          end
          else
          begin
            Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
            Cxp^ := JpxNextX[Lps * 256 + X];
            M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
            if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
            if N <= Ct then
            begin
              A := A shl N; C := C shl N; Dec(Ct, N);
            end
            else
              repeat
                A := A shl Ct; C := C shl Ct; Dec(N, Ct);
                if Bp^ = $FF then
                begin
                  if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                  begin
                    Inc(C, $FF00); Ct := 8;
                  end
                  else
                  begin
                    Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                  end;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
                end;
                if N < Ct then Lw := N else Lw := Ct;
                A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
              until N = 0;
          end;
          D := (D xor (L shr 7)) and 1;
          Inc(F^[I - 3], $10);
          Inc(F^[I + 5], $10);
          Inc(F^[I + 1], $4004 + (D shl 14));
          Inc(F^[I - 1], $10);
          Inc(F^[I + 7], $10);
          Inc(F^[I + 3], $1004 + (D shl 12));
          Inc(F^[I - 2], $0401 + (D shl 10));
          Inc(F^[I + 6], $0101 + (D shl 8));
          F^[I + 2] := F^[I + 2] or ($80 or FFirst) or FVisit or (D * FNeg);
          Mg^[I + 2] := 1;
        end
        else
          F^[I + 2] := V or FVisit;
      end;
      V := F^[I + 3];
      if Cardinal((V and $FF) - 1) < $7F then
      begin
        Cxp := @Cx[Labels^[V and $FF]]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D <> 0 then
        begin
          L := JpxSignLut[(V shr 8) and $FF];
          Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
          if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
          begin
            C := C - (Qe shl 16); D := X and 1;
          end
          else
          begin
            Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
            Cxp^ := JpxNextX[Lps * 256 + X];
            M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
            if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
            if N <= Ct then
            begin
              A := A shl N; C := C shl N; Dec(Ct, N);
            end
            else
              repeat
                A := A shl Ct; C := C shl Ct; Dec(N, Ct);
                if Bp^ = $FF then
                begin
                  if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                  begin
                    Inc(C, $FF00); Ct := 8;
                  end
                  else
                  begin
                    Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                  end;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
                end;
                if N < Ct then Lw := N else Lw := Ct;
                A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
              until N = 0;
          end;
          D := (D xor (L shr 7)) and 1;
          Inc(F^[I - 2], $10);
          Inc(F^[I + 6], $10);
          Inc(F^[I + 2], $4004 + (D shl 14));
          U := I + SS;
          Inc(F^[U - 4], $10);
          Inc(F^[U + 4], $10);
          Inc(F^[U], $1004 + (D shl 12));
          Inc(F^[I - 1], $0401 + (D shl 10));
          Inc(F^[I + 7], $0101 + (D shl 8));
          F^[I + 3] := F^[I + 3] or ($80 or FFirst) or FVisit or (D * FNeg);
          Mg^[I + 3] := 1;
        end
        else
          F^[I + 3] := V or FVisit;
      end;
    until I >= J;
    Inc(I0);
  end;
  S.A := A;
  S.C := C;
  S.Ct := Ct;
  S.Bp := Bp;
end;

(* D.3.3: magnitude refinement *)
procedure T1RefPass(var S: TJpxT1S);
var
  A, C, Qe: Cardinal;
  Ct, X, D, V, I, Lw, Lps, N: Integer;
  M: Cardinal;
  Bp: PByte;
  F: PJpxIntWin;
  Cxp, Cx: PByte;
  L, SS: Integer;
  Mg: PJpxIntWin;
  BW, NS, I0, J: Integer;
begin
  F := S.F;
  Mg := S.Mg;
  SS := S.SS;
  BW := S.BW;
  NS := S.NS;
  Cx := @S.Cx[0];
  A := S.A;
  C := S.C;
  Ct := S.Ct;
  Bp := S.Bp;
  I0 := 0;
  while I0 < NS do
  begin
    I := (I0 + 1) * SS;
    J := I + 4 * BW;
    repeat
      Inc(I, 4);
      if ((F^[I] or F^[I + 1] or F^[I + 2] or F^[I + 3]) and $80) = 0 then Continue;
      V := F^[I];
      if (V and ($80 or FVisit or FOut)) = $80 then
      begin
        L := JpxMrCx[((V shr 16) and 2) or Ord((V and $7F) <> 0)];
        Cxp := @Cx[L]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        F^[I] := (V and not FFirst) or FVisit;
        Mg^[I] := (Mg^[I] shl 1) or D;
      end;
      V := F^[I + 1];
      if (V and ($80 or FVisit or FOut)) = $80 then
      begin
        L := JpxMrCx[((V shr 16) and 2) or Ord((V and $7F) <> 0)];
        Cxp := @Cx[L]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        F^[I + 1] := (V and not FFirst) or FVisit;
        Mg^[I + 1] := (Mg^[I + 1] shl 1) or D;
      end;
      V := F^[I + 2];
      if (V and ($80 or FVisit or FOut)) = $80 then
      begin
        L := JpxMrCx[((V shr 16) and 2) or Ord((V and $7F) <> 0)];
        Cxp := @Cx[L]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        F^[I + 2] := (V and not FFirst) or FVisit;
        Mg^[I + 2] := (Mg^[I + 2] shl 1) or D;
      end;
      V := F^[I + 3];
      if (V and ($80 or FVisit or FOut)) = $80 then
      begin
        L := JpxMrCx[((V shr 16) and 2) or Ord((V and $7F) <> 0)];
        Cxp := @Cx[L]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        F^[I + 3] := (V and not FFirst) or FVisit;
        Mg^[I + 3] := (Mg^[I + 3] shl 1) or D;
      end;
    until I >= J;
    Inc(I0);
  end;
  S.A := A;
  S.C := C;
  S.Ct := Ct;
  S.Bp := Bp;
end;

(* D.3.4: cleanup; the coded bits (FVisit) are cleared for the next
   plane. After a run-length hit the column goes on at the sample after
   the one found (the labels). *)
procedure T1CleanPass(var S: TJpxT1S);
label
  Cl1, Cl2, Cl3;
var
  A, C, Qe: Cardinal;
  Ct, X, D, V, I, U, Lw, Lps, N: Integer;
  M: Cardinal;
  Bp: PByte;
  F: PJpxIntWin;
  Cxp, Cx: PByte;
  Labels: PByteArray;
  L, I1, SS: Integer;
  Mg: PJpxIntWin;
  BW, NS, I0, J: Integer;
  UpFirst: Boolean;
begin
  F := S.F;
  Mg := S.Mg;
  SS := S.SS;
  BW := S.BW;
  NS := S.NS;
  Labels := S.Labels;
  UpFirst := not S.VC;
  Cx := @S.Cx[0];
  A := S.A;
  C := S.C;
  Ct := S.Ct;
  Bp := S.Bp;
  I0 := 0;
  while I0 < NS do
  begin
    I := (I0 + 1) * SS;
    J := I + 4 * BW;
    repeat
      Inc(I, 4);
      if (F^[I] or F^[I + 1] or F^[I + 2] or F^[I + 3]) = 0 then
      begin
        Cxp := @Cx[RunLengthCx]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D = 0 then Continue;
        Cxp := @Cx[UniformCx]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); I1 := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; I1 := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        Cxp := @Cx[UniformCx]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        I1 := (I1 shl 1) or D;
        L := JpxSignLut[(F^[I + I1] shr 8) and $FF];
        Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        D := (D xor (L shr 7)) and 1;
        case I1 of
          0:
            begin
              if UpFirst then
              begin
                U := I - SS + 3;
                Inc(F^[U - 4], $10);
                Inc(F^[U + 4], $10);
                Inc(F^[U], $4004 + (D shl 14));
              end;
              Inc(F^[I - 3], $10);
              Inc(F^[I + 5], $10);
              Inc(F^[I + 1], $1004 + (D shl 12));
              Inc(F^[I - 4], $0401 + (D shl 10));
              Inc(F^[I + 4], $0101 + (D shl 8));
              F^[I] := F^[I] or ($80 or FFirst) or 0 or (D * FNeg);
              Mg^[I] := 1;
              goto Cl1;
            end;
          1:
            begin
              Inc(F^[I - 4], $10);
              Inc(F^[I + 4], $10);
              Inc(F^[I], $4004 + (D shl 14));
              Inc(F^[I - 2], $10);
              Inc(F^[I + 6], $10);
              Inc(F^[I + 2], $1004 + (D shl 12));
              Inc(F^[I - 3], $0401 + (D shl 10));
              Inc(F^[I + 5], $0101 + (D shl 8));
              F^[I + 1] := F^[I + 1] or ($80 or FFirst) or 0 or (D * FNeg);
              Mg^[I + 1] := 1;
              goto Cl2;
            end;
          2:
            begin
              Inc(F^[I - 3], $10);
              Inc(F^[I + 5], $10);
              Inc(F^[I + 1], $4004 + (D shl 14));
              Inc(F^[I - 1], $10);
              Inc(F^[I + 7], $10);
              Inc(F^[I + 3], $1004 + (D shl 12));
              Inc(F^[I - 2], $0401 + (D shl 10));
              Inc(F^[I + 6], $0101 + (D shl 8));
              F^[I + 2] := F^[I + 2] or ($80 or FFirst) or 0 or (D * FNeg);
              Mg^[I + 2] := 1;
              goto Cl3;
            end;
        else
          begin
            Inc(F^[I - 2], $10);
            Inc(F^[I + 6], $10);
            Inc(F^[I + 2], $4004 + (D shl 14));
            U := I + SS;
            Inc(F^[U - 4], $10);
            Inc(F^[U + 4], $10);
            Inc(F^[U], $1004 + (D shl 12));
            Inc(F^[I - 1], $0401 + (D shl 10));
            Inc(F^[I + 7], $0101 + (D shl 8));
            F^[I + 3] := F^[I + 3] or ($80 or FFirst) or 0 or (D * FNeg);
            Mg^[I + 3] := 1;
          end;
        end;
        Continue;
      end;
      V := F^[I];
      if (V and ($80 or FVisit)) = 0 then
      begin
        Cxp := @Cx[Labels^[V and $FF]]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D <> 0 then
        begin
          L := JpxSignLut[(V shr 8) and $FF];
          Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
          if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
          begin
            C := C - (Qe shl 16); D := X and 1;
          end
          else
          begin
            Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
            Cxp^ := JpxNextX[Lps * 256 + X];
            M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
            if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
            if N <= Ct then
            begin
              A := A shl N; C := C shl N; Dec(Ct, N);
            end
            else
              repeat
                A := A shl Ct; C := C shl Ct; Dec(N, Ct);
                if Bp^ = $FF then
                begin
                  if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                  begin
                    Inc(C, $FF00); Ct := 8;
                  end
                  else
                  begin
                    Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                  end;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
                end;
                if N < Ct then Lw := N else Lw := Ct;
                A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
              until N = 0;
          end;
          D := (D xor (L shr 7)) and 1;
          if UpFirst then
          begin
            U := I - SS + 3;
            Inc(F^[U - 4], $10);
            Inc(F^[U + 4], $10);
            Inc(F^[U], $4004 + (D shl 14));
          end;
          Inc(F^[I - 3], $10);
          Inc(F^[I + 5], $10);
          Inc(F^[I + 1], $1004 + (D shl 12));
          Inc(F^[I - 4], $0401 + (D shl 10));
          Inc(F^[I + 4], $0101 + (D shl 8));
          F^[I] := F^[I] or ($80 or FFirst) or 0 or (D * FNeg);
          Mg^[I] := 1;
        end;
      end
      else
        F^[I] := V and not FVisit;
    Cl1:
      V := F^[I + 1];
      if (V and ($80 or FVisit)) = 0 then
      begin
        Cxp := @Cx[Labels^[V and $FF]]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D <> 0 then
        begin
          L := JpxSignLut[(V shr 8) and $FF];
          Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
          if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
          begin
            C := C - (Qe shl 16); D := X and 1;
          end
          else
          begin
            Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
            Cxp^ := JpxNextX[Lps * 256 + X];
            M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
            if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
            if N <= Ct then
            begin
              A := A shl N; C := C shl N; Dec(Ct, N);
            end
            else
              repeat
                A := A shl Ct; C := C shl Ct; Dec(N, Ct);
                if Bp^ = $FF then
                begin
                  if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                  begin
                    Inc(C, $FF00); Ct := 8;
                  end
                  else
                  begin
                    Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                  end;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
                end;
                if N < Ct then Lw := N else Lw := Ct;
                A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
              until N = 0;
          end;
          D := (D xor (L shr 7)) and 1;
          Inc(F^[I - 4], $10);
          Inc(F^[I + 4], $10);
          Inc(F^[I], $4004 + (D shl 14));
          Inc(F^[I - 2], $10);
          Inc(F^[I + 6], $10);
          Inc(F^[I + 2], $1004 + (D shl 12));
          Inc(F^[I - 3], $0401 + (D shl 10));
          Inc(F^[I + 5], $0101 + (D shl 8));
          F^[I + 1] := F^[I + 1] or ($80 or FFirst) or 0 or (D * FNeg);
          Mg^[I + 1] := 1;
        end;
      end
      else
        F^[I + 1] := V and not FVisit;
    Cl2:
      V := F^[I + 2];
      if (V and ($80 or FVisit)) = 0 then
      begin
        Cxp := @Cx[Labels^[V and $FF]]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D <> 0 then
        begin
          L := JpxSignLut[(V shr 8) and $FF];
          Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
          if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
          begin
            C := C - (Qe shl 16); D := X and 1;
          end
          else
          begin
            Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
            Cxp^ := JpxNextX[Lps * 256 + X];
            M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
            if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
            if N <= Ct then
            begin
              A := A shl N; C := C shl N; Dec(Ct, N);
            end
            else
              repeat
                A := A shl Ct; C := C shl Ct; Dec(N, Ct);
                if Bp^ = $FF then
                begin
                  if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                  begin
                    Inc(C, $FF00); Ct := 8;
                  end
                  else
                  begin
                    Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                  end;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
                end;
                if N < Ct then Lw := N else Lw := Ct;
                A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
              until N = 0;
          end;
          D := (D xor (L shr 7)) and 1;
          Inc(F^[I - 3], $10);
          Inc(F^[I + 5], $10);
          Inc(F^[I + 1], $4004 + (D shl 14));
          Inc(F^[I - 1], $10);
          Inc(F^[I + 7], $10);
          Inc(F^[I + 3], $1004 + (D shl 12));
          Inc(F^[I - 2], $0401 + (D shl 10));
          Inc(F^[I + 6], $0101 + (D shl 8));
          F^[I + 2] := F^[I + 2] or ($80 or FFirst) or 0 or (D * FNeg);
          Mg^[I + 2] := 1;
        end;
      end
      else
        F^[I + 2] := V and not FVisit;
    Cl3:
      V := F^[I + 3];
      if (V and ($80 or FVisit)) = 0 then
      begin
        Cxp := @Cx[Labels^[V and $FF]]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
        if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
        begin
          C := C - (Qe shl 16); D := X and 1;
        end
        else
        begin
          Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
          Cxp^ := JpxNextX[Lps * 256 + X];
          M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
          if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
          if N <= Ct then
          begin
            A := A shl N; C := C shl N; Dec(Ct, N);
          end
          else
            repeat
              A := A shl Ct; C := C shl Ct; Dec(N, Ct);
              if Bp^ = $FF then
              begin
                if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                begin
                  Inc(C, $FF00); Ct := 8;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                end;
              end
              else
              begin
                Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
              end;
              if N < Ct then Lw := N else Lw := Ct;
              A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
            until N = 0;
        end;
        if D <> 0 then
        begin
          L := JpxSignLut[(V shr 8) and $FF];
          Cxp := @Cx[L and $1F]; X := Cxp^; Qe := JpxQeOf[X]; A := A - Qe;
          if Integer(((C shr 16) - Qe) or (A - $8000)) >= 0 then
          begin
            C := C - (Qe shl 16); D := X and 1;
          end
          else
          begin
            Lw := Ord((C shr 16) < Qe); Lps := Ord(A < Qe) xor Lw; D := (X and 1) xor Lps;
            Cxp^ := JpxNextX[Lps * 256 + X];
            M := Cardinal(Lw) - 1; C := C - ((Qe shl 16) and M); A := (A and M) or (Qe and not M);
            if A >= $100 then N := JpxRenorm[A shr 8] else N := 8 + JpxRenorm[A];
            if N <= Ct then
            begin
              A := A shl N; C := C shl N; Dec(Ct, N);
            end
            else
              repeat
                A := A shl Ct; C := C shl Ct; Dec(N, Ct);
                if Bp^ = $FF then
                begin
                  if PByte(PAnsiChar(Bp) + 1)^ > $8F then
                  begin
                    Inc(C, $FF00); Ct := 8;
                  end
                  else
                  begin
                    Inc(Bp); Inc(C, Cardinal(Bp^) shl 9); Ct := 7;
                  end;
                end
                else
                begin
                  Inc(Bp); Inc(C, Cardinal(Bp^) shl 8); Ct := 8;
                end;
                if N < Ct then Lw := N else Lw := Ct;
                A := A shl Lw; C := C shl Lw; Dec(Ct, Lw); Dec(N, Lw);
              until N = 0;
          end;
          D := (D xor (L shr 7)) and 1;
          Inc(F^[I - 2], $10);
          Inc(F^[I + 6], $10);
          Inc(F^[I + 2], $4004 + (D shl 14));
          U := I + SS;
          Inc(F^[U - 4], $10);
          Inc(F^[U + 4], $10);
          Inc(F^[U], $1004 + (D shl 12));
          Inc(F^[I - 1], $0401 + (D shl 10));
          Inc(F^[I + 7], $0101 + (D shl 8));
          F^[I + 3] := F^[I + 3] or ($80 or FFirst) or 0 or (D * FNeg);
          Mg^[I + 3] := 1;
        end;
      end
      else
        F^[I + 3] := V and not FVisit;
    until I >= J;
    Inc(I0);
  end;
  S.A := A;
  S.C := C;
  S.Ct := Ct;
  S.Bp := Bp;
end;

(* D.6: the raw (bypass) significance and refinement passes *)
procedure T1SigRaw(var S: TJpxT1S; var R: TJpxRawS);
var
  F, Mg: PJpxIntWin;
  SS, BW, NS, I0, J, I, U, V, D: Integer;
  RB: PByte;
  UpFirst: Boolean;
begin
  F := S.F;
  Mg := S.Mg;
  SS := S.SS;
  BW := S.BW;
  NS := S.NS;
  UpFirst := not S.VC;
  RB := R.P;
  I0 := 0;
  while I0 < NS do
  begin
    I := (I0 + 1) * SS;
    J := I + 4 * BW;
    repeat
      Inc(I, 4);
      if ((F^[I] or F^[I + 1] or F^[I + 2] or F^[I + 3]) and $FF) = 0 then Continue;
      V := F^[I];
      if Cardinal((V and $FF) - 1) < $7F then
      begin
        D := RB^;
        Inc(RB);
        if D <> 0 then
        begin
          D := RB^;
          Inc(RB);
          if UpFirst then
          begin
            U := I - SS + 3;
            Inc(F^[U - 4], $10);
            Inc(F^[U + 4], $10);
            Inc(F^[U], $4004 + (D shl 14));
          end;
          Inc(F^[I - 3], $10);
          Inc(F^[I + 5], $10);
          Inc(F^[I + 1], $1004 + (D shl 12));
          Inc(F^[I - 4], $0401 + (D shl 10));
          Inc(F^[I + 4], $0101 + (D shl 8));
          F^[I] := F^[I] or ($80 or FFirst) or FVisit or (D * FNeg);
          Mg^[I] := 1;
        end
        else
          F^[I] := V or FVisit;
      end;
      V := F^[I + 1];
      if Cardinal((V and $FF) - 1) < $7F then
      begin
        D := RB^;
        Inc(RB);
        if D <> 0 then
        begin
          D := RB^;
          Inc(RB);
          Inc(F^[I - 4], $10);
          Inc(F^[I + 4], $10);
          Inc(F^[I], $4004 + (D shl 14));
          Inc(F^[I - 2], $10);
          Inc(F^[I + 6], $10);
          Inc(F^[I + 2], $1004 + (D shl 12));
          Inc(F^[I - 3], $0401 + (D shl 10));
          Inc(F^[I + 5], $0101 + (D shl 8));
          F^[I + 1] := F^[I + 1] or ($80 or FFirst) or FVisit or (D * FNeg);
          Mg^[I + 1] := 1;
        end
        else
          F^[I + 1] := V or FVisit;
      end;
      V := F^[I + 2];
      if Cardinal((V and $FF) - 1) < $7F then
      begin
        D := RB^;
        Inc(RB);
        if D <> 0 then
        begin
          D := RB^;
          Inc(RB);
          Inc(F^[I - 3], $10);
          Inc(F^[I + 5], $10);
          Inc(F^[I + 1], $4004 + (D shl 14));
          Inc(F^[I - 1], $10);
          Inc(F^[I + 7], $10);
          Inc(F^[I + 3], $1004 + (D shl 12));
          Inc(F^[I - 2], $0401 + (D shl 10));
          Inc(F^[I + 6], $0101 + (D shl 8));
          F^[I + 2] := F^[I + 2] or ($80 or FFirst) or FVisit or (D * FNeg);
          Mg^[I + 2] := 1;
        end
        else
          F^[I + 2] := V or FVisit;
      end;
      V := F^[I + 3];
      if Cardinal((V and $FF) - 1) < $7F then
      begin
        D := RB^;
        Inc(RB);
        if D <> 0 then
        begin
          D := RB^;
          Inc(RB);
          Inc(F^[I - 2], $10);
          Inc(F^[I + 6], $10);
          Inc(F^[I + 2], $4004 + (D shl 14));
          U := I + SS;
          Inc(F^[U - 4], $10);
          Inc(F^[U + 4], $10);
          Inc(F^[U], $1004 + (D shl 12));
          Inc(F^[I - 1], $0401 + (D shl 10));
          Inc(F^[I + 7], $0101 + (D shl 8));
          F^[I + 3] := F^[I + 3] or ($80 or FFirst) or FVisit or (D * FNeg);
          Mg^[I + 3] := 1;
        end
        else
          F^[I + 3] := V or FVisit;
      end;
    until I >= J;
    Inc(I0);
  end;
  R.P := RB;
end;

procedure T1RefRaw(var S: TJpxT1S; var R: TJpxRawS);
var
  F, Mg: PJpxIntWin;
  SS, BW, NS, I0, J, I, V, D: Integer;
  RB: PByte;
begin
  F := S.F;
  Mg := S.Mg;
  SS := S.SS;
  BW := S.BW;
  NS := S.NS;
  RB := R.P;
  I0 := 0;
  while I0 < NS do
  begin
    I := (I0 + 1) * SS;
    J := I + 4 * BW;
    repeat
      Inc(I, 4);
      if ((F^[I] or F^[I + 1] or F^[I + 2] or F^[I + 3]) and $80) = 0 then Continue;
      V := F^[I];
      if (V and ($80 or FVisit or FOut)) = $80 then
      begin
        D := RB^;
        Inc(RB);
        F^[I] := (V and not FFirst) or FVisit;
        Mg^[I] := (Mg^[I] shl 1) or D;
      end;
      V := F^[I + 1];
      if (V and ($80 or FVisit or FOut)) = $80 then
      begin
        D := RB^;
        Inc(RB);
        F^[I + 1] := (V and not FFirst) or FVisit;
        Mg^[I + 1] := (Mg^[I + 1] shl 1) or D;
      end;
      V := F^[I + 2];
      if (V and ($80 or FVisit or FOut)) = $80 then
      begin
        D := RB^;
        Inc(RB);
        F^[I + 2] := (V and not FFirst) or FVisit;
        Mg^[I + 2] := (Mg^[I + 2] shl 1) or D;
      end;
      V := F^[I + 3];
      if (V and ($80 or FVisit or FOut)) = $80 then
      begin
        D := RB^;
        Inc(RB);
        F^[I + 3] := (V and not FFirst) or FVisit;
        Mg^[I + 3] := (Mg^[I + 3] shl 1) or D;
      end;
    until I >= J;
    Inc(I0);
  end;
  R.P := RB;
end;

(* the decoder at segment Seg (SegS / SegE: the segments in Enc, each
   followed by $FF $FF; Seg >= NSeg: the two $FF bytes at Enc's end) *)
procedure JpxOpenSeg(const Cod: TJpxCodingStyle; const Enc: TBytes; const SegS, SegE: TIntArray;
  Seg, NSeg, P: Integer; var S: TJpxT1S; var Raw: TJpxRawS; var UseRaw: Boolean);
var
  S0, S1: Integer;
begin
  if Seg < NSeg then
  begin
    S0 := SegS[Seg];
    S1 := SegE[Seg];
  end
  else
  begin
    S0 := Length(Enc) - 2;
    S1 := S0;
  end;
  UseRaw := Cod.Bypass and (P >= 10) and (P mod 3 <> 0);
  if UseRaw then RawInit(Raw, Enc, S0, S1, S.BW * 4 * S.NS)
  else MqInitS(S, @Enc[S0]);
end;

(* jpx20: the index of row Y, column X of a code-block in the work arrays
   (SS = 4 (width + 2)) *)
function JpxT1Ix(Y, X, SS: Integer): Integer;
begin
  Result := ((Y shr 2) + 1) * SS + 4 * (X + 1) + (Y and 3);
end;

procedure JpxResetCx(var S: TJpxT1S);
var
  Q: Integer;
begin
  for Q := 0 to 18 do S.Cx[Q] := 0;
  S.Cx[0] := 4 shl 1;
  S.Cx[UniformCx] := 46 shl 1;
  S.Cx[RunLengthCx] := 3 shl 1;
end;

(* decodes a code-block into W's padded arrays (jpx20: stripe by stripe,
   see JpxT1Ix: Mg, and F's bit 18 the sign), and the bit-planes known of
   each significant sample: NbB, one fewer where NbSig and the sample's
   FVisit is clear (jpx20: no longer an array) *)
procedure JpxDecodeBlock(const Src: TBytes; Cb: TJpxCb; Kind: Integer; const Cod: TJpxCodingStyle; Mb: Integer;
  W: TJpxT1; out NbB: Integer; out NbSig: Boolean; BW, BH: Integer);
var
  S: TJpxT1S;
  F, Mg: PJpxIntWin;
  Raw: TJpxRawS;
  SS, NS, Total, I, J, K, Pass, PassType, NPass, Seg, D, Plane, PLast,
    LastType: Integer;
  Enc: TBytes;
  UseRaw, VC: Boolean;
  SegS, SegE: TIntArray;
  NSeg: Integer;
begin
  case Kind of
    BandHH: S.Labels := @HHLabels[0];
    BandHL: S.Labels := @HLLabels[0];
  else
    S.Labels := @LLAndLHLabels[0];
  end;
  VC := Cod.VCausal;
  SS := 4 * (BW + 2);
  NS := (BH + 3) shr 2;
  W.Need(SS * (NS + 2));
  F := PJpxIntWin(@W.F[0]);
  Mg := PJpxIntWin(@W.Mg[0]);
  (* the rows of the last stripe outside the block: never coded *)
  for I := BH to 4 * NS - 1 do
    for J := 0 to BW - 1 do F^[JpxT1Ix(I, J, SS)] := $80 or FOut;
  S.F := F;
  S.Mg := Mg;
  S.SS := SS;
  S.BW := BW;
  S.NS := NS;
  S.VC := VC;
  JpxResetCx(S);
  Raw.Buf := @W.RawBits;
  Raw.P := nil;
  (* the data, and the codeword segments: chunks are concatenated; a
     segment closes after a chunk whose last pass ends one, and is
     followed by $FF $FF *)
  Total := 0;
  NPass := 0;
  for I := 0 to Cb.NChunks - 1 do
  begin
    Inc(Total, Cb.CEnd[I] - Cb.CStart[I]);
    Inc(NPass, Cb.CPasses[I]);
  end;
  SetLength(Enc, Total + 2 * Cb.NChunks + 2);
  SetLength(SegS, Cb.NChunks + 1);
  SetLength(SegE, Cb.NChunks + 1);
  NSeg := 0;
  SegS[0] := 0;
  K := 0;
  Pass := 0;
  for I := 0 to Cb.NChunks - 1 do
  begin
    J := Cb.CEnd[I] - Cb.CStart[I];
    if J > 0 then Move(Src[Cb.CStart[I]], Enc[K], J);
    Inc(K, J);
    Inc(Pass, Cb.CPasses[I]);
    if SegmentEnds(Cod, Pass - 1) or (I = Cb.NChunks - 1) then
    begin
      SegE[NSeg] := K;
      Enc[K] := $FF;
      Enc[K + 1] := $FF;
      Inc(K, 2);
      Inc(NSeg);
      SegS[NSeg] := K;
    end;
  end;
  Enc[Length(Enc) - 2] := $FF;
  Enc[Length(Enc) - 1] := $FF;
  (* at most 3 (Mb - zero bit-planes) - 2 passes carry data (corrupt
     counts would overflow the magnitudes) *)
  if NPass > 3 * (Mb - Cb.ZeroBP) - 2 then NPass := 3 * (Mb - Cb.ZeroBP) - 2;
  NbB := 0;
  NbSig := False;
  if NPass <= 0 then Exit;
  Seg := 0;
  UseRaw := False;
  JpxOpenSeg(Cod, Enc, SegS, SegE, Seg, NSeg, 0, S, Raw, UseRaw);
  PassType := 2;   (* the first pass is a cleanup pass *)
  Plane := Mb - 1 - Cb.ZeroBP;
  PLast := Plane;
  LastType := 2;
  for Pass := 0 to NPass - 1 do
  begin
    PLast := Plane;
    LastType := PassType;
    (* (the coded bits are clear at the start of each bit-plane) *)
    if (PassType = 0) and UseRaw then
      T1SigRaw(S, Raw)
    else if PassType = 0 then
      T1SigPass(S)
    else if (PassType = 1) and UseRaw then
      T1RefRaw(S, Raw)
    else if PassType = 1 then
      T1RefPass(S)
    else
    begin
      T1CleanPass(S);
      if Cod.SegSym then
      begin
        D := MqDecodeS(S, UniformCx) shl 3;
        D := D or (MqDecodeS(S, UniformCx) shl 2);
        D := D or (MqDecodeS(S, UniformCx) shl 1);
        D := D or MqDecodeS(S, UniformCx);
        if D <> $A then JpxFail('invalid segmentation symbol');
      end;
      Dec(Plane);
    end;
    if Cod.ResetCx then JpxResetCx(S);
    if SegmentEnds(Cod, Pass) and (Pass < NPass - 1) then
    begin
      Inc(Seg);
      JpxOpenSeg(Cod, Enc, SegS, SegE, Seg, NSeg, Pass + 1, S, Raw, UseRaw);
    end;
    PassType := (PassType + 1) mod 3;
  end;
  (* the bit-planes known: those down to the last pass's; after a
     significance pass, one fewer for the samples it did not code *)
  NbB := Mb - PLast;
  NbSig := LastType = 0;
end;

(* ---- Annex F: the inverse wavelet transforms (pdf18: in place, the
   symmetric extension (F.3.7) by mirrored neighbours, the vertical pass
   on whole rows; the same arithmetic as before) ---- *)

const
  K97 = 1.230174104914001;
  Alpha97 = -1.586134342059924;
  Beta97 = -0.052980118572961;
  Gamma97 = 0.882911075530934;
  Delta97 = 0.443506852043971;

(* F.3.8: the 9-7 lifting *)
type
  TJpxSglBuf = array[0..MaxInt div 8] of Single;
  PJpxSglBuf = ^TJpxSglBuf;

procedure Lift97Step(Q: PJpxSglBuf; Len, First: Integer; C: Double);
var
  I: Integer;
  T0, T1, T2, T3: Double;
begin
  I := First;
  if I = 0 then
  begin
    Q^[0] := Q^[0] - C * (Q^[1] + Q^[1]);
    I := 2;
  end;
  (* jpx19: four at a time, as Step97Row *)
  while I + 6 < Len - 1 do
  begin
    T0 := Q^[I];
    T1 := Q^[I + 2];
    T2 := Q^[I + 4];
    T3 := Q^[I + 6];
    Q^[I] := T0 - C * (Q^[I - 1] + Q^[I + 1]);
    Q^[I + 2] := T1 - C * (Q^[I + 1] + Q^[I + 3]);
    Q^[I + 4] := T2 - C * (Q^[I + 3] + Q^[I + 5]);
    Q^[I + 6] := T3 - C * (Q^[I + 5] + Q^[I + 7]);
    Inc(I, 8);
  end;
  while I < Len - 1 do
  begin
    Q^[I] := Q^[I] - C * (Q^[I - 1] + Q^[I + 1]);
    Inc(I, 2);
  end;
  if I = Len - 1 then Q^[I] := Q^[I] - C * (Q^[I - 1] + Q^[I - 1]);
end;

(* one row of Len samples (Len >= 2); P = the parity of the first
   sample's coordinate (low-pass where i + P is even) *)
procedure Lift97(X: PSingle; Len, P: Integer);
var
  J, L: Integer;
  Q: PJpxSglBuf;
begin
  Q := PJpxSglBuf(X);
  L := P and 1;           (* the first low-pass index *)
  J := 1 - L;
  while J < Len do
  begin
    Q^[J] := Q^[J] * (1 / K97);
    Inc(J, 2);
  end;
  J := L;
  while J < Len do
  begin
    Q^[J] := Q^[J] * K97;
    Inc(J, 2);
  end;
  Lift97Step(Q, Len, L, Delta97);
  Lift97Step(Q, Len, 1 - L, Gamma97);
  Lift97Step(Q, Len, L, Beta97);
  Lift97Step(Q, Len, 1 - L, Alpha97);
end;

(* floor(V / 4), floor(V / 2) of integers *)
function FloorQ(V: Integer): Integer; {$IFDEF FPC}inline;{$ENDIF}
begin
  {$IFDEF FPC}
  Result := SarLongint(V, 2);   (* jpx19: the same for every V *)
  {$ELSE}
  Result := (V - (V and 3)) div 4;
  {$ENDIF}
end;

function FloorH(V: Integer): Integer; {$IFDEF FPC}inline;{$ENDIF}
begin
  {$IFDEF FPC}
  Result := SarLongint(V, 1);
  {$ELSE}
  Result := (V - (V and 1)) div 2;
  {$ENDIF}
end;

(* F.3.8: the 5-3 lifting in integers *)
(* one row of Len samples (Len >= 2) *)
procedure Lift53(X: PInteger; Len, P: Integer);
var
  I, L: Integer;
  Q: PJpxIntBuf;
begin
  Q := PJpxIntBuf(X);
  L := P and 1;
  I := L;
  if I = 0 then
  begin
    Q^[0] := Q^[0] - FloorQ(Q^[1] + Q^[1] + 2);
    I := 2;
  end;
  while I < Len - 1 do
  begin
    Q^[I] := Q^[I] - FloorQ(Q^[I - 1] + Q^[I + 1] + 2);
    Inc(I, 2);
  end;
  if I = Len - 1 then Q^[I] := Q^[I] - FloorQ(Q^[I - 1] + Q^[I - 1] + 2);
  I := 1 - L;
  if I = 0 then
  begin
    Q^[0] := Q^[0] + FloorH(Q^[1] + Q^[1]);
    I := 2;
  end;
  while I < Len - 1 do
  begin
    Q^[I] := Q^[I] + FloorH(Q^[I - 1] + Q^[I + 1]);
    Inc(I, 2);
  end;
  if I = Len - 1 then Q^[I] := Q^[I] + FloorH(Q^[I - 1] + Q^[I - 1]);
end;

(* ---- jpx19: one whole level in one sweep down the rows. Row T is
   filtered horizontally, scaled, and then each vertical lifting step k
   runs on row T - k as soon as the rows it reads (T - k +- 1, mirrored)
   hold step k - 1: the same operations on the same values as the passes
   over the whole plane (Lift97Rows / Lift53Rows), in a cache-friendly
   order (a few rows live at a time). H >= 2. ---- *)

(* jpx19: four at a time, each sample read into its own Double first
   (the same value the expression converts): the conversions then don't
   wait on the previous sample's result in the register they reuse *)
procedure Step97Row(Q, A, B: PSingle; W: Integer; C: Double);
var
  X: Integer;
  Qb, Ab, Bb: PJpxSglBuf;
  T0, T1, T2, T3: Double;
begin
  Qb := PJpxSglBuf(Q);
  Ab := PJpxSglBuf(A);
  Bb := PJpxSglBuf(B);
  X := 0;
  while X + 3 < W do
  begin
    T0 := Qb^[X];
    T1 := Qb^[X + 1];
    T2 := Qb^[X + 2];
    T3 := Qb^[X + 3];
    Qb^[X] := T0 - C * (Ab^[X] + Bb^[X]);
    Qb^[X + 1] := T1 - C * (Ab^[X + 1] + Bb^[X + 1]);
    Qb^[X + 2] := T2 - C * (Ab^[X + 2] + Bb^[X + 2]);
    Qb^[X + 3] := T3 - C * (Ab^[X + 3] + Bb^[X + 3]);
    Inc(X, 4);
  end;
  while X < W do
  begin
    Qb^[X] := Qb^[X] - C * (Ab^[X] + Bb^[X]);
    Inc(X);
  end;
end;

procedure Scale97Row(Q: PSingle; W: Integer; C: Double);
var
  X: Integer;
  Qb: PJpxSglBuf;
  T0, T1, T2, T3: Double;
begin
  Qb := PJpxSglBuf(Q);
  X := 0;
  while X + 3 < W do
  begin
    T0 := Qb^[X];
    T1 := Qb^[X + 1];
    T2 := Qb^[X + 2];
    T3 := Qb^[X + 3];
    Qb^[X] := T0 * C;
    Qb^[X + 1] := T1 * C;
    Qb^[X + 2] := T2 * C;
    Qb^[X + 3] := T3 * C;
    Inc(X, 4);
  end;
  while X < W do
  begin
    Qb^[X] := Qb^[X] * C;
    Inc(X);
  end;
end;

procedure Dwt97Level(R0: PSingle; W, H, PX, PY: Integer);
var
  L, T, K, R, RA, RB: Integer;
  Q: PSingle;
  Cs: array[1..4] of Double;
  CInv, CK: Double;
  RowB: Int64;
begin
  L := PY and 1;
  CInv := 1 / K97;
  CK := K97;
  Cs[1] := Delta97;
  Cs[2] := Gamma97;
  Cs[3] := Beta97;
  Cs[4] := Alpha97;
  RowB := Int64(W) * SizeOf(Single);
  for T := 0 to H + 3 do
  begin
    if T < H then
    begin
      Q := PSingle(PAnsiChar(R0) + T * RowB);
      if W = 1 then
      begin
        if PX <> 0 then Q^ := Q^ * 0.5;
      end
      else
        Lift97(Q, W, PX);
      if (T and 1) = L then Scale97Row(Q, W, CK) else Scale97Row(Q, W, CInv);
    end;
    for K := 1 to 4 do
    begin
      R := T - K;
      if (R < 0) or (R >= H) then Continue;
      (* steps 1, 3 on the low-pass rows (parity L), 2, 4 on the others *)
      if ((R and 1) = L) <> ((K and 1) = 1) then Continue;
      RA := R - 1;
      if RA < 0 then RA := -RA;
      RB := R + 1;
      if RB >= H then RB := 2 * (H - 1) - RB;
      Step97Row(PSingle(PAnsiChar(R0) + R * RowB), PSingle(PAnsiChar(R0) + RA * RowB),
        PSingle(PAnsiChar(R0) + RB * RowB), W, Cs[K]);
    end;
  end;
end;

procedure Step53LowRow(Q, A, B: PInteger; W: Integer);
var
  X: Integer;
begin
  for X := 0 to W - 1 do
  begin
    Q^ := Q^ - FloorQ(A^ + B^ + 2);
    Inc(Q); Inc(A); Inc(B);
  end;
end;

procedure Step53HighRow(Q, A, B: PInteger; W: Integer);
var
  X: Integer;
begin
  for X := 0 to W - 1 do
  begin
    Q^ := Q^ + FloorH(A^ + B^);
    Inc(Q); Inc(A); Inc(B);
  end;
end;

procedure Dwt53Level(R0: PInteger; W, H, PX, PY: Integer);
var
  L, T, K, R, RA, RB: Integer;
  Q: PInteger;
  RowB: Int64;
begin
  L := PY and 1;
  RowB := Int64(W) * SizeOf(Integer);
  for T := 0 to H + 1 do
  begin
    if T < H then
    begin
      Q := PInteger(PAnsiChar(R0) + T * RowB);
      if W = 1 then
      begin
        if PX <> 0 then Q^ := Q^ div 2;
      end
      else
        Lift53(Q, W, PX);
    end;
    for K := 1 to 2 do
    begin
      R := T - K;
      if (R < 0) or (R >= H) then Continue;
      if ((R and 1) = L) <> (K = 1) then Continue;
      RA := R - 1;
      if RA < 0 then RA := -RA;
      RB := R + 1;
      if RB >= H then RB := 2 * (H - 1) - RB;
      if K = 1 then
        Step53LowRow(PInteger(PAnsiChar(R0) + R * RowB), PInteger(PAnsiChar(R0) + RA * RowB),
          PInteger(PAnsiChar(R0) + RB * RowB), W)
      else
        Step53HighRow(PInteger(PAnsiChar(R0) + R * RowB), PInteger(PAnsiChar(R0) + RA * RowB),
          PInteger(PAnsiChar(R0) + RB * RowB), W);
    end;
  end;
end;

(* one level (F.3.2): LL (LW x LH) interleaved into Items (W x H, the
   other bands already in place; U0, V0 = the resolution's origin), then
   the horizontal and vertical filtering *)
procedure IterateDwtF(const LL: TSingleArray; LW, LHt: Integer; var Items: TSingleArray; W, H: Integer;
  U0, V0: Integer);
var
  I, J, K, L, U, PX, PY: Integer;
begin
  PX := U0 and 1;
  PY := V0 and 1;
  K := 0;
  for I := 0 to LHt - 1 do
  begin
    L := (2 * I + PY) * W + PX;
    for J := 0 to LW - 1 do
    begin
      if (L < Length(Items)) and (K < Length(LL)) then Items[L] := LL[K];
      Inc(K);
      Inc(L, 2);
    end;
  end;
  if (W <= 0) or (H <= 0) then Exit;
  if H = 1 then
  begin
    if W = 1 then
    begin
      if PX <> 0 then Items[0] := Items[0] * 0.5;
    end
    else
      Lift97(@Items[0], W, PX);
    if PY <> 0 then
      for U := 0 to W - 1 do Items[U] := Items[U] * 0.5;
  end
  else
    Dwt97Level(@Items[0], W, H, PX, PY);
end;

procedure IterateDwtI(const LL: TIntArray; LW, LHt: Integer; var Items: TIntArray; W, H: Integer;
  U0, V0: Integer);
var
  I, J, K, L, U, PX, PY: Integer;
begin
  PX := U0 and 1;
  PY := V0 and 1;
  K := 0;
  for I := 0 to LHt - 1 do
  begin
    L := (2 * I + PY) * W + PX;
    for J := 0 to LW - 1 do
    begin
      if (L < Length(Items)) and (K < Length(LL)) then Items[L] := LL[K];
      Inc(K);
      Inc(L, 2);
    end;
  end;
  if (W <= 0) or (H <= 0) then Exit;
  (* a single high-pass sample is halved (F.3.7), as OpenJPEG does it *)
  if H = 1 then
  begin
    if W = 1 then
    begin
      if PX <> 0 then Items[0] := Items[0] div 2;
    end
    else
      Lift53(@Items[0], W, PX);
    if PY <> 0 then
      for U := 0 to W - 1 do Items[U] := Items[U] div 2;
  end
  else
    Dwt53Level(@Items[0], W, H, PX, PY);
end;

(* ---- pdf18: a tile's code-blocks decoded in parallel (ImgHiPar row
   bands, when the application installed a runner), each into its
   resolution's coefficients ---- *)

const
  GainLog2: array[0..3] of Integer = (0, 1, 1, 2);

type
  TJpxBandJob = record
    Band: TJpxBand;
    C, R: Integer;
    Cod: TJpxCodingStyle;
    Mb, Roi: Integer;            (* Mb without the ROI shift *)
    Delta, Corr: Double;
    Rev: Boolean;
    Right, Bottom, LW: Integer;
  end;

  TJpxBandJobs = array of TJpxBandJob;
  TJpxCbArr = array of TJpxCb;
  TJpxIntArrays = array of TIntArray;
  TJpxSingleArrays2 = array of TSingleArrays;
  TJpxIntArrays2 = array of TJpxIntArrays;

  TJpxTileJob = record
    Src: TBytes;
    Bands: TJpxBandJobs;
    JobBand: TIntArray;
    JobCb: TJpxCbArr;
    NJobs, NGroups: Integer;
    CoefF: TJpxSingleArrays2;   (* [component][resolution] *)
    CoefI: TJpxIntArrays2;
  end;
  PJpxTileJob = ^TJpxTileJob;

(* ---- jpx20: the ISO 15444-15 (HTJ2K) block decoder, ported from
   OpenJPEG's src/lib/openjp2/ht_dec.c and t1_ht_luts.h (BSD-2,
   Copyright (c) 2021 Aous Naman, (c) 2021 Kakadu Software Pty Ltd,
   Australia, (c) 2021 The University of New South Wales, Australia; from
   OpenJPH, BSD-2): the cleanup pass (MEL, VLC, MagSgn), SigProp and
   MagRef passes, sample for sample.  The block's bytes at B^[0] ..
   B^[Len - 1] (with readable bytes around them); the result in D, W x H,
   as OpenJPEG's: bit 31 the sign, then the magnitude over P + 1 planes
   with the reconstruction bit ---- *)
const
  JpxHtVlc0: array[0..1023] of Word = (
    $0023, $00A5, $0043, $0066, $0083, $A8EE, $0014, $D8DF, $0023, $10BE, $0043, $F5FF,
    $0083, $207E, $0055, $515F, $0023, $0035, $0043, $444E, $0083, $C4CE, $0014, $CCCF,
    $0023, $E2FE, $0043, $99FF, $0083, $0096, $00C5, $313F, $0023, $00A5, $0043, $445E,
    $0083, $C8CE, $0014, $11DF, $0023, $F4FE, $0043, $FCFF, $0083, $009E, $0055, $0077,
    $0023, $0035, $0043, $F1FF, $0083, $88AE, $0014, $00B7, $0023, $F8FE, $0043, $E4EF,
    $0083, $888E, $00C5, $111F, $0023, $00A5, $0043, $0066, $0083, $A8EE, $0014, $54DF,
    $0023, $10BE, $0043, $22EF, $0083, $207E, $0055, $227F, $0023, $0035, $0043, $444E,
    $0083, $C4CE, $0014, $11BF, $0023, $E2FE, $0043, $00F7, $0083, $0096, $00C5, $223F,
    $0023, $00A5, $0043, $445E, $0083, $C8CE, $0014, $00D7, $0023, $F4FE, $0043, $BAFF,
    $0083, $009E, $0055, $006F, $0023, $0035, $0043, $E6FF, $0083, $88AE, $0014, $A2AF,
    $0023, $F8FE, $0043, $00E7, $0083, $888E, $00C5, $222F, $0002, $00C5, $0084, $207E,
    $0002, $C4CE, $0024, $00F7, $0002, $A2FE, $0044, $0056, $0002, $009E, $0014, $00D7,
    $0002, $10BE, $0084, $0066, $0002, $88AE, $0024, $11DF, $0002, $A8EE, $0044, $0036,
    $0002, $888E, $0014, $111F, $0002, $00C5, $0084, $006E, $0002, $88CE, $0024, $88FF,
    $0002, $B8FE, $0044, $444E, $0002, $0096, $0014, $00B7, $0002, $E4FE, $0084, $445E,
    $0002, $00A6, $0024, $00E7, $0002, $54DE, $0044, $222E, $0002, $003E, $0014, $0077,
    $0002, $00C5, $0084, $207E, $0002, $C4CE, $0024, $F1FF, $0002, $A2FE, $0044, $0056,
    $0002, $009E, $0014, $11BF, $0002, $10BE, $0084, $0066, $0002, $88AE, $0024, $22EF,
    $0002, $A8EE, $0044, $0036, $0002, $888E, $0014, $227F, $0002, $00C5, $0084, $006E,
    $0002, $88CE, $0024, $E4EF, $0002, $B8FE, $0044, $444E, $0002, $0096, $0014, $A2AF,
    $0002, $E4FE, $0084, $445E, $0002, $00A6, $0024, $D8DF, $0002, $54DE, $0044, $222E,
    $0002, $003E, $0014, $515F, $0002, $0055, $0084, $0066, $0002, $88DE, $0024, $32FF,
    $0002, $11FE, $0044, $444E, $0002, $00AE, $0014, $00B7, $0002, $317E, $0084, $515E,
    $0002, $00C6, $0024, $00D7, $0002, $20EE, $0044, $111E, $0002, $009E, $0014, $0077,
    $0002, $0055, $0084, $545E, $0002, $44CE, $0024, $00E7, $0002, $F1FE, $0044, $0036,
    $0002, $00A6, $0014, $555F, $0002, $74FE, $0084, $113E, $0002, $20BE, $0024, $747F,
    $0002, $C4DE, $0044, $F8FF, $0002, $0096, $0014, $222F, $0002, $0055, $0084, $0066,
    $0002, $88DE, $0024, $00F7, $0002, $11FE, $0044, $444E, $0002, $00AE, $0014, $888F,
    $0002, $317E, $0084, $515E, $0002, $00C6, $0024, $C8CF, $0002, $20EE, $0044, $111E,
    $0002, $009E, $0014, $006F, $0002, $0055, $0084, $545E, $0002, $44CE, $0024, $D1DF,
    $0002, $F1FE, $0044, $0036, $0002, $00A6, $0014, $227F, $0002, $74FE, $0084, $113E,
    $0002, $20BE, $0024, $22BF, $0002, $C4DE, $0044, $22EF, $0002, $0096, $0014, $323F,
    $0003, $D4DE, $F4FD, $FCFF, $0014, $113E, $0055, $888F, $0003, $32BE, $0085, $00E7,
    $0025, $515E, $AAFE, $727F, $0003, $44CE, $F8FD, $44EF, $0014, $647E, $0045, $A2AF,
    $0003, $00A6, $555D, $99DF, $F1FD, $0036, $F5FE, $626F, $0003, $D1DE, $F4FD, $E6FF,
    $0014, $717E, $0055, $B1BF, $0003, $88AE, $0085, $D5DF, $0025, $444E, $F2FE, $667F,
    $0003, $00C6, $F8FD, $E2EF, $0014, $545E, $0045, $119F, $0003, $0096, $555D, $C8CF,
    $F1FD, $111E, $C8EE, $0067, $0003, $D4DE, $F4FD, $F3FF, $0014, $113E, $0055, $11BF,
    $0003, $32BE, $0085, $D8DF, $0025, $515E, $AAFE, $222F, $0003, $44CE, $F8FD, $00F7,
    $0014, $647E, $0045, $989F, $0003, $00A6, $555D, $00D7, $F1FD, $0036, $F5FE, $446F,
    $0003, $D1DE, $F4FD, $B9FF, $0014, $717E, $0055, $00B7, $0003, $88AE, $0085, $DCDF,
    $0025, $444E, $F2FE, $0077, $0003, $00C6, $F8FD, $E4EF, $0014, $545E, $0045, $737F,
    $0003, $0096, $555D, $B8BF, $F1FD, $111E, $C8EE, $323F, $0002, $00A5, $0084, $407E,
    $0002, $10DE, $0024, $11DF, $0002, $72FE, $0044, $0056, $0002, $A8AE, $0014, $B2BF,
    $0002, $0096, $0084, $0066, $0002, $00C6, $0024, $00E7, $0002, $C8EE, $0044, $222E,
    $0002, $888E, $0014, $0077, $0002, $00A5, $0084, $006E, $0002, $88CE, $0024, $00F7,
    $0002, $91FE, $0044, $0036, $0002, $A2AE, $0014, $AAAF, $0002, $B8FE, $0084, $005E,
    $0002, $00BE, $0024, $C4CF, $0002, $44EE, $0044, $F4FF, $0002, $223E, $0014, $111F,
    $0002, $00A5, $0084, $407E, $0002, $10DE, $0024, $99FF, $0002, $72FE, $0044, $0056,
    $0002, $A8AE, $0014, $00B7, $0002, $0096, $0084, $0066, $0002, $00C6, $0024, $00D7,
    $0002, $C8EE, $0044, $222E, $0002, $888E, $0014, $444F, $0002, $00A5, $0084, $006E,
    $0002, $88CE, $0024, $E2EF, $0002, $91FE, $0044, $0036, $0002, $A2AE, $0014, $447F,
    $0002, $B8FE, $0084, $005E, $0002, $00BE, $0024, $009F, $0002, $44EE, $0044, $76FF,
    $0002, $223E, $0014, $313F, $0003, $00C6, $0085, $D9FF, $F2FD, $647E, $F1FE, $99BF,
    $0003, $A2AE, $0025, $66EF, $F4FD, $0056, $E2EE, $737F, $0003, $98BE, $0045, $00F7,
    $F8FD, $0066, $76FE, $889F, $0003, $888E, $0015, $D5DF, $00A5, $222E, $98DE, $444F,
    $0003, $B2BE, $0085, $FCFF, $F2FD, $226E, $0096, $00B7, $0003, $AAAE, $0025, $D1DF,
    $F4FD, $0036, $D4DE, $646F, $0003, $A8AE, $0045, $EAEF, $F8FD, $445E, $E8EE, $717F,
    $0003, $323E, $0015, $C4CF, $00A5, $FAFF, $88CE, $313F, $0003, $00C6, $0085, $77FF,
    $F2FD, $647E, $F1FE, $B3BF, $0003, $A2AE, $0025, $00E7, $F4FD, $0056, $E2EE, $0077,
    $0003, $98BE, $0045, $E4EF, $F8FD, $0066, $76FE, $667F, $0003, $888E, $0015, $00D7,
    $00A5, $222E, $98DE, $333F, $0003, $B2BE, $0085, $75FF, $F2FD, $226E, $0096, $919F,
    $0003, $AAAE, $0025, $99DF, $F4FD, $0036, $D4DE, $515F, $0003, $A8AE, $0045, $ECEF,
    $F8FD, $445E, $E8EE, $727F, $0003, $323E, $0015, $B1BF, $00A5, $F3FF, $88CE, $111F,
    $0003, $54DE, $F2FD, $111E, $0014, $647E, $F8FE, $CCCF, $0003, $91BE, $0045, $22EF,
    $0025, $222E, $F3FE, $888F, $0003, $00C6, $0085, $00F7, $0014, $115E, $FCFE, $A8AF,
    $0003, $00A6, $0035, $C8DF, $F1FD, $313E, $66FE, $646F, $0003, $C8CE, $F2FD, $F5FF,
    $0014, $0066, $F4FE, $BABF, $0003, $22AE, $0045, $00E7, $0025, $323E, $EAFE, $737F,
    $0003, $B2BE, $0085, $55DF, $0014, $0056, $717E, $119F, $0003, $0096, $0035, $C4CF,
    $F1FD, $333E, $E8EE, $444F, $0003, $54DE, $F2FD, $111E, $0014, $647E, $F8FE, $99BF,
    $0003, $91BE, $0045, $E2EF, $0025, $222E, $F3FE, $667F, $0003, $00C6, $0085, $E4EF,
    $0014, $115E, $FCFE, $989F, $0003, $00A6, $0035, $00D7, $F1FD, $313E, $66FE, $226F,
    $0003, $C8CE, $F2FD, $B9FF, $0014, $0066, $F4FE, $00B7, $0003, $22AE, $0045, $D1DF,
    $0025, $323E, $EAFE, $0077, $0003, $B2BE, $0085, $ECEF, $0014, $0056, $717E, $727F,
    $0003, $0096, $0035, $B8BF, $F1FD, $333E, $E8EE, $545F, $F1FC, $D1DE, $FAFD, $00D7,
    $F8FC, $0016, $FFFD, $747F, $F4FC, $717E, $F3FD, $B3BF, $F2FC, $EAEF, $E8EE, $444F,
    $F1FC, $22AE, $0005, $B8BF, $F8FC, $00F7, $FCFE, $0077, $F4FC, $115E, $F5FD, $757F,
    $F2FC, $D8DF, $E2EE, $333F, $F1FC, $B2BE, $FAFD, $88CF, $F8FC, $FBFF, $FFFD, $737F,
    $F4FC, $006E, $F3FD, $00B7, $F2FC, $66EF, $F9FE, $313F, $F1FC, $009E, $0005, $BABF,
    $F8FC, $FDFF, $F6FE, $0067, $F4FC, $0026, $F5FD, $888F, $F2FC, $DCDF, $D4DE, $222F,
    $F1FC, $D1DE, $FAFD, $C4CF, $F8FC, $0016, $FFFD, $727F, $F4FC, $717E, $F3FD, $99BF,
    $F2FC, $ECEF, $E8EE, $0047, $F1FC, $22AE, $0005, $00A7, $F8FC, $F7FF, $FCFE, $0057,
    $F4FC, $115E, $F5FD, $0097, $F2FC, $D5DF, $E2EE, $0037, $F1FC, $B2BE, $FAFD, $00C7,
    $F8FC, $FEFF, $FFFD, $667F, $F4FC, $006E, $F3FD, $A8AF, $F2FC, $00E7, $F9FE, $323F,
    $F1FC, $009E, $0005, $B1BF, $F8FC, $E4EF, $F6FE, $545F, $F4FC, $0026, $F5FD, $0087,
    $F2FC, $99DF, $D4DE, $111F);
  JpxHtVlc1: array[0..1023] of Word = (
    $0013, $0065, $0043, $00DE, $0083, $888D, $0023, $444E, $0013, $00A5, $0043, $88AE,
    $0083, $0035, $0023, $00D7, $0013, $00C5, $0043, $009E, $0083, $0055, $0023, $222E,
    $0013, $0095, $0043, $007E, $0083, $10FE, $0023, $0077, $0013, $0065, $0043, $88CE,
    $0083, $888D, $0023, $111E, $0013, $00A5, $0043, $005E, $0083, $0035, $0023, $00E7,
    $0013, $00C5, $0043, $00BE, $0083, $0055, $0023, $11FF, $0013, $0095, $0043, $003E,
    $0083, $40EE, $0023, $A2AF, $0013, $0065, $0043, $00DE, $0083, $888D, $0023, $444E,
    $0013, $00A5, $0043, $88AE, $0083, $0035, $0023, $44EF, $0013, $00C5, $0043, $009E,
    $0083, $0055, $0023, $222E, $0013, $0095, $0043, $007E, $0083, $10FE, $0023, $00B7,
    $0013, $0065, $0043, $88CE, $0083, $888D, $0023, $111E, $0013, $00A5, $0043, $005E,
    $0083, $0035, $0023, $C4CF, $0013, $00C5, $0043, $00BE, $0083, $0055, $0023, $00F7,
    $0013, $0095, $0043, $003E, $0083, $40EE, $0023, $006F, $0001, $0084, $0001, $0056,
    $0001, $0014, $0001, $00D7, $0001, $0024, $0001, $0096, $0001, $0045, $0001, $0077,
    $0001, $0084, $0001, $00C6, $0001, $0014, $0001, $888F, $0001, $0024, $0001, $00F7,
    $0001, $0035, $0001, $222F, $0001, $0084, $0001, $40FE, $0001, $0014, $0001, $00B7,
    $0001, $0024, $0001, $00BF, $0001, $0045, $0001, $0067, $0001, $0084, $0001, $00A6,
    $0001, $0014, $0001, $444F, $0001, $0024, $0001, $00E7, $0001, $0035, $0001, $113F,
    $0001, $0084, $0001, $0056, $0001, $0014, $0001, $00CF, $0001, $0024, $0001, $0096,
    $0001, $0045, $0001, $006F, $0001, $0084, $0001, $00C6, $0001, $0014, $0001, $009F,
    $0001, $0024, $0001, $00EF, $0001, $0035, $0001, $323F, $0001, $0084, $0001, $40FE,
    $0001, $0014, $0001, $00AF, $0001, $0024, $0001, $44FF, $0001, $0045, $0001, $005F,
    $0001, $0084, $0001, $00A6, $0001, $0014, $0001, $007F, $0001, $0024, $0001, $00DF,
    $0001, $0035, $0001, $111F, $0001, $0024, $0001, $0056, $0001, $0085, $0001, $00BF,
    $0001, $0014, $0001, $00F7, $0001, $00C6, $0001, $0077, $0001, $0024, $0001, $F8FF,
    $0001, $0045, $0001, $007F, $0001, $0014, $0001, $00DF, $0001, $00A6, $0001, $313F,
    $0001, $0024, $0001, $222E, $0001, $0085, $0001, $00B7, $0001, $0014, $0001, $44EF,
    $0001, $A2AE, $0001, $0067, $0001, $0024, $0001, $51FF, $0001, $0045, $0001, $0097,
    $0001, $0014, $0001, $00CF, $0001, $0036, $0001, $223F, $0001, $0024, $0001, $0056,
    $0001, $0085, $0001, $B2BF, $0001, $0014, $0001, $40EF, $0001, $00C6, $0001, $006F,
    $0001, $0024, $0001, $72FF, $0001, $0045, $0001, $009F, $0001, $0014, $0001, $00D7,
    $0001, $00A6, $0001, $444F, $0001, $0024, $0001, $222E, $0001, $0085, $0001, $A8AF,
    $0001, $0014, $0001, $00E7, $0001, $A2AE, $0001, $005F, $0001, $0024, $0001, $44FF,
    $0001, $0045, $0001, $888F, $0001, $0014, $0001, $AAAF, $0001, $0036, $0001, $111F,
    $0002, $F8FE, $0024, $0056, $0002, $00B6, $0085, $66FF, $0002, $00CE, $0014, $111E,
    $0002, $0096, $0035, $A8AF, $0002, $00F6, $0024, $313E, $0002, $00A6, $0045, $B3BF,
    $0002, $B2BE, $0014, $F5FF, $0002, $0066, $517E, $545F, $0002, $F2FE, $0024, $222E,
    $0002, $22AE, $0085, $44EF, $0002, $00C6, $0014, $F4FF, $0002, $0076, $0035, $447F,
    $0002, $40DE, $0024, $323E, $0002, $009E, $0045, $00D7, $0002, $88BE, $0014, $FAFF,
    $0002, $115E, $F1FE, $444F, $0002, $F8FE, $0024, $0056, $0002, $00B6, $0085, $C8EF,
    $0002, $00CE, $0014, $111E, $0002, $0096, $0035, $888F, $0002, $00F6, $0024, $313E,
    $0002, $00A6, $0045, $44DF, $0002, $B2BE, $0014, $A8FF, $0002, $0066, $517E, $006F,
    $0002, $F2FE, $0024, $222E, $0002, $22AE, $0085, $00E7, $0002, $00C6, $0014, $E2EF,
    $0002, $0076, $0035, $727F, $0002, $40DE, $0024, $323E, $0002, $009E, $0045, $B1BF,
    $0002, $88BE, $0014, $73FF, $0002, $115E, $F1FE, $333F, $0001, $0084, $0001, $20EE,
    $0001, $00C5, $0001, $C4CF, $0001, $0044, $0001, $32FF, $0001, $0015, $0001, $888F,
    $0001, $0084, $0001, $0066, $0001, $0025, $0001, $00AF, $0001, $0044, $0001, $22EF,
    $0001, $00A6, $0001, $005F, $0001, $0084, $0001, $444E, $0001, $00C5, $0001, $CCCF,
    $0001, $0044, $0001, $00F7, $0001, $0015, $0001, $006F, $0001, $0084, $0001, $0056,
    $0001, $0025, $0001, $009F, $0001, $0044, $0001, $00DF, $0001, $30FE, $0001, $222F,
    $0001, $0084, $0001, $20EE, $0001, $00C5, $0001, $C8CF, $0001, $0044, $0001, $11FF,
    $0001, $0015, $0001, $0077, $0001, $0084, $0001, $0066, $0001, $0025, $0001, $007F,
    $0001, $0044, $0001, $00E7, $0001, $00A6, $0001, $0037, $0001, $0084, $0001, $444E,
    $0001, $00C5, $0001, $00B7, $0001, $0044, $0001, $00BF, $0001, $0015, $0001, $003F,
    $0001, $0084, $0001, $0056, $0001, $0025, $0001, $0097, $0001, $0044, $0001, $00D7,
    $0001, $30FE, $0001, $111F, $0002, $A8EE, $0044, $888E, $0002, $00D6, $00C5, $F3FF,
    $0002, $FCFE, $0025, $003E, $0002, $00B6, $0055, $D8DF, $0002, $F8FE, $0044, $0066,
    $0002, $207E, $0085, $99FF, $0002, $00E6, $00F5, $0036, $0002, $00A6, $0015, $009F,
    $0002, $F2FE, $0044, $0076, $0002, $44CE, $00C5, $76FF, $0002, $F1FE, $0025, $444E,
    $0002, $00AE, $0055, $C8CF, $0002, $F4FE, $0044, $445E, $0002, $10BE, $0085, $E4EF,
    $0002, $54DE, $00F5, $111E, $0002, $0096, $0015, $222F, $0002, $A8EE, $0044, $888E,
    $0002, $00D6, $00C5, $FAFF, $0002, $FCFE, $0025, $003E, $0002, $00B6, $0055, $11BF,
    $0002, $F8FE, $0044, $0066, $0002, $207E, $0085, $22EF, $0002, $00E6, $00F5, $0036,
    $0002, $00A6, $0015, $227F, $0002, $F2FE, $0044, $0076, $0002, $44CE, $00C5, $D5FF,
    $0002, $F1FE, $0025, $444E, $0002, $00AE, $0055, $006F, $0002, $F4FE, $0044, $445E,
    $0002, $10BE, $0085, $11DF, $0002, $54DE, $00F5, $111E, $0002, $0096, $0015, $515F,
    $0003, $00F6, $0014, $111E, $0044, $888E, $00A5, $D4DF, $0003, $A2AE, $0055, $76FF,
    $0024, $223E, $00B6, $AAAF, $0003, $00E6, $0014, $F5FF, $0044, $0066, $0085, $CCCF,
    $0003, $009E, $00C5, $44EF, $0024, $0036, $F8FE, $317F, $0003, $E8EE, $0014, $F1FF,
    $0044, $0076, $00A5, $C4CF, $0003, $227E, $0055, $D1DF, $0024, $444E, $F4FE, $515F,
    $0003, $00D6, $0014, $E2EF, $0044, $445E, $0085, $22BF, $0003, $0096, $00C5, $C8DF,
    $0024, $222E, $F2FE, $226F, $0003, $00F6, $0014, $111E, $0044, $888E, $00A5, $B1BF,
    $0003, $A2AE, $0055, $33FF, $0024, $223E, $00B6, $A8AF, $0003, $00E6, $0014, $B9FF,
    $0044, $0066, $0085, $A8BF, $0003, $009E, $00C5, $E4EF, $0024, $0036, $F8FE, $646F,
    $0003, $E8EE, $0014, $FCFF, $0044, $0076, $00A5, $C8CF, $0003, $227E, $0055, $EAEF,
    $0024, $444E, $F4FE, $747F, $0003, $00D6, $0014, $FAFF, $0044, $445E, $0085, $B2BF,
    $0003, $0096, $00C5, $44DF, $0024, $222E, $F2FE, $313F, $00F3, $FAFE, $F1FD, $0036,
    $0004, $32BE, $0075, $11DF, $00F3, $54DE, $F2FD, $E4EF, $00D5, $717E, $FCFE, $737F,
    $00F3, $F3FE, $F8FD, $111E, $0004, $0096, $0055, $B1BF, $00F3, $00CE, $00B5, $D8DF,
    $F4FD, $0066, $B9FE, $545F, $00F3, $76FE, $F1FD, $0026, $0004, $00A6, $0075, $009F,
    $00F3, $00AE, $F2FD, $F7FF, $00D5, $0046, $F5FE, $747F, $00F3, $00E6, $F8FD, $0016,
    $0004, $0086, $0055, $888F, $00F3, $00C6, $00B5, $E2EF, $F4FD, $115E, $A8EE, $113F,
    $00F3, $FAFE, $F1FD, $0036, $0004, $32BE, $0075, $D1DF, $00F3, $54DE, $F2FD, $FBFF,
    $00D5, $717E, $FCFE, $447F, $00F3, $F3FE, $F8FD, $111E, $0004, $0096, $0055, $727F,
    $00F3, $00CE, $00B5, $22EF, $F4FD, $0066, $B9FE, $444F, $00F3, $76FE, $F1FD, $0026,
    $0004, $00A6, $0075, $11BF, $00F3, $00AE, $F2FD, $FFFF, $00D5, $0046, $F5FE, $323F,
    $00F3, $00E6, $F8FD, $0016, $0004, $0086, $0055, $006F, $00F3, $00C6, $00B5, $B8BF,
    $F4FD, $115E, $A8EE, $222F);

  JpxHtMelExp: array[0..12] of Integer = (0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 4, 5);
  JpxHtUvlc: array[0..7] of Byte = (
    3 or (5 shl 2) or (5 shl 5), 1 or (0 shl 2) or (1 shl 5), 2 or (0 shl 2) or (2 shl 5),
    1 or (0 shl 2) or (1 shl 5), 3 or (1 shl 2) or (3 shl 5), 1 or (0 shl 2) or (1 shl 5),
    2 or (0 shl 2) or (2 shl 5), 1 or (0 shl 2) or (1 shl 5));

type
  TJpxHtMel = record
    Pos, Size, Bits, K, NumRuns: Integer;
    Tmp, Runs: UInt64;
    Unstuff: Boolean;
  end;
  (* a backward (VLC, MagRef) or forward (MagSgn, SigProp) bit reader *)
  TJpxHtRd = record
    Pos, Size: Integer;
    Bits: Cardinal;
    Tmp: UInt64;
    Unstuff: Boolean;
    X: Cardinal;
  end;
  TJpxCardArr = array of Cardinal;

function JpxHtLe32(B: PByteArray; P: Integer): Cardinal;
begin
  Result := Cardinal(B^[P]) or (Cardinal(B^[P + 1]) shl 8) or (Cardinal(B^[P + 2]) shl 16) or
    (Cardinal(B^[P + 3]) shl 24);
end;

function JpxHtPop(V: Cardinal): Cardinal;
begin
  Result := 0;
  while V <> 0 do
  begin
    Inc(Result, V and 1);
    V := V shr 1;
  end;
end;

(* 32 - the leading zeros: the bit length *)
function JpxHtBitLen(V: Cardinal): Cardinal;
begin
  Result := 0;
  while V <> 0 do
  begin
    Inc(Result);
    V := V shr 1;
  end;
end;

procedure JpxHtMelRead(B: PByteArray; var M: TJpxHtMel);
var
  Val, T, V, Msk: Cardinal;
  Bits, I: Integer;
  U: Boolean;
begin
  if M.Bits > 32 then Exit;
  Val := $FFFFFFFF;
  if M.Size > 4 then
  begin
    Val := JpxHtLe32(B, M.Pos);
    Inc(M.Pos, 4);
    Dec(M.Size, 4);
  end
  else if M.Size > 0 then
  begin
    I := 0;
    while M.Size > 1 do
    begin
      V := B^[M.Pos];
      Inc(M.Pos);
      Msk := not (Cardinal($FF) shl I);
      Val := (Val and Msk) or (V shl I);
      Dec(M.Size);
      Inc(I, 8);
    end;
    V := B^[M.Pos] or $F;
    Inc(M.Pos);
    Msk := not (Cardinal($FF) shl I);
    Val := (Val and Msk) or (V shl I);
    Dec(M.Size);
  end;
  Bits := 32 - Ord(M.Unstuff);
  T := Val and $FF;
  U := (Val and $FF) = $FF;
  Dec(Bits, Ord(U));
  T := T shl (8 - Ord(U));
  T := T or ((Val shr 8) and $FF);
  U := ((Val shr 8) and $FF) = $FF;
  Dec(Bits, Ord(U));
  T := T shl (8 - Ord(U));
  T := T or ((Val shr 16) and $FF);
  U := ((Val shr 16) and $FF) = $FF;
  Dec(Bits, Ord(U));
  T := T shl (8 - Ord(U));
  T := T or ((Val shr 24) and $FF);
  M.Unstuff := ((Val shr 24) and $FF) = $FF;
  M.Tmp := M.Tmp or (UInt64(T) shl (64 - Bits - M.Bits));
  Inc(M.Bits, Bits);
end;

procedure JpxHtMelDecode(B: PByteArray; var M: TJpxHtMel);
var
  Ev, Run, E2: Integer;
begin
  if M.Bits < 6 then JpxHtMelRead(B, M);
  while (M.Bits >= 6) and (M.NumRuns < 8) do
  begin
    Ev := JpxHtMelExp[M.K];
    if (M.Tmp and (UInt64(1) shl 63)) <> 0 then
    begin
      Run := (1 shl Ev) - 1;
      if M.K + 1 < 12 then Inc(M.K) else M.K := 12;
      M.Tmp := M.Tmp shl 1;
      Dec(M.Bits);
      Run := Run shl 1;
    end
    else
    begin
      Run := Integer((M.Tmp shr (63 - Ev)) and UInt64((1 shl Ev) - 1));
      if M.K - 1 > 0 then Dec(M.K) else M.K := 0;
      M.Tmp := M.Tmp shl (Ev + 1);
      Dec(M.Bits, Ev + 1);
      Run := (Run shl 1) + 1;
    end;
    E2 := M.NumRuns * 7;
    M.Runs := M.Runs and not (UInt64($3F) shl E2);
    M.Runs := M.Runs or (UInt64(Run) shl E2);
    Inc(M.NumRuns);
  end;
end;

function JpxHtMelInit(B: PByteArray; var M: TJpxHtMel; Lcup, Scup: Integer): Boolean;
var
  Num, I, DBits: Integer;
  D: UInt64;
begin
  Result := False;
  M.Pos := Lcup - Scup;
  M.Bits := 0;
  M.Tmp := 0;
  M.Unstuff := False;
  M.Size := Scup - 1;
  M.K := 0;
  M.NumRuns := 0;
  M.Runs := 0;
  Num := 4 - (M.Pos and 3);
  for I := 0 to Num - 1 do
  begin
    if M.Unstuff and (B^[M.Pos] > $8F) then Exit;
    if M.Size > 0 then D := B^[M.Pos] else D := $FF;
    if M.Size = 1 then D := D or $F;
    if M.Size > 0 then Inc(M.Pos);
    Dec(M.Size);
    DBits := 8 - Ord(M.Unstuff);
    M.Tmp := (M.Tmp shl DBits) or D;
    Inc(M.Bits, DBits);
    M.Unstuff := (D and $FF) = $FF;
  end;
  M.Tmp := M.Tmp shl (64 - M.Bits);
  Result := True;
end;

function JpxHtMelRun(B: PByteArray; var M: TJpxHtMel): Integer;
begin
  if M.NumRuns = 0 then JpxHtMelDecode(B, M);
  Result := Integer(M.Runs and $7F);
  M.Runs := M.Runs shr 7;
  Dec(M.NumRuns);
end;

(* rev_read and rev_read_mrp (the same) *)
procedure JpxHtRevRead(B: PByteArray; var R: TJpxHtRd);
var
  Val, T, Bits, V: Cardinal;
  I: Integer;
  U: Boolean;
begin
  if R.Bits > 32 then Exit;
  Val := 0;
  if R.Size > 3 then
  begin
    Val := JpxHtLe32(B, R.Pos - 3);
    Dec(R.Pos, 4);
    Dec(R.Size, 4);
  end
  else if R.Size > 0 then
  begin
    I := 24;
    while R.Size > 0 do
    begin
      V := B^[R.Pos];
      Dec(R.Pos);
      Val := Val or (V shl I);
      Dec(R.Size);
      Dec(I, 8);
    end;
  end;
  T := Val shr 24;
  Bits := 8 - Cardinal(Ord(R.Unstuff and (((Val shr 24) and $7F) = $7F)));
  U := (Val shr 24) > $8F;
  T := T or (((Val shr 16) and $FF) shl Bits);
  Inc(Bits, 8 - Cardinal(Ord(U and (((Val shr 16) and $7F) = $7F))));
  U := ((Val shr 16) and $FF) > $8F;
  T := T or (((Val shr 8) and $FF) shl Bits);
  Inc(Bits, 8 - Cardinal(Ord(U and (((Val shr 8) and $7F) = $7F))));
  U := ((Val shr 8) and $FF) > $8F;
  T := T or ((Val and $FF) shl Bits);
  Inc(Bits, 8 - Cardinal(Ord(U and ((Val and $7F) = $7F))));
  U := (Val and $FF) > $8F;
  R.Tmp := R.Tmp or (UInt64(T) shl R.Bits);
  Inc(R.Bits, Bits);
  R.Unstuff := U;
end;

procedure JpxHtRevInit(B: PByteArray; var R: TJpxHtRd; Lcup, Scup: Integer);
var
  D: UInt64;
  Num, TNum, I: Integer;
  DBits: Cardinal;
begin
  R.Pos := Lcup - 2;
  R.Size := Scup - 2;
  D := B^[R.Pos];
  Dec(R.Pos);
  R.Tmp := D shr 4;
  R.Bits := 4 - Cardinal(Ord((R.Tmp and 7) = 7));
  R.Unstuff := (D or $F) > $8F;
  Num := 1 + (R.Pos and 3);
  if Num < R.Size then TNum := Num else TNum := R.Size;
  for I := 0 to TNum - 1 do
  begin
    D := B^[R.Pos];
    Dec(R.Pos);
    DBits := 8 - Cardinal(Ord(R.Unstuff and ((D and $7F) = $7F)));
    R.Tmp := R.Tmp or (D shl R.Bits);
    Inc(R.Bits, DBits);
    R.Unstuff := D > $8F;
  end;
  if TNum > 0 then Dec(R.Size, TNum);
  JpxHtRevRead(B, R);
end;

procedure JpxHtMrpInit(B: PByteArray; var R: TJpxHtRd; Lcup, Len2: Integer);
var
  D: UInt64;
  Num, I: Integer;
  DBits: Cardinal;
begin
  R.Pos := Lcup + Len2 - 1;
  R.Size := Len2;
  R.Unstuff := True;
  R.Bits := 0;
  R.Tmp := 0;
  Num := 1 + (R.Pos and 3);
  for I := 0 to Num - 1 do
  begin
    if R.Size > 0 then
    begin
      D := B^[R.Pos];
      Dec(R.Pos);
    end
    else
      D := 0;
    Dec(R.Size);
    DBits := 8 - Cardinal(Ord(R.Unstuff and ((D and $7F) = $7F)));
    R.Tmp := R.Tmp or (D shl R.Bits);
    Inc(R.Bits, DBits);
    R.Unstuff := D > $8F;
  end;
  JpxHtRevRead(B, R);
end;

function JpxHtRevFetch(B: PByteArray; var R: TJpxHtRd): Cardinal;
begin
  if R.Bits < 32 then
  begin
    JpxHtRevRead(B, R);
    if R.Bits < 32 then JpxHtRevRead(B, R);
  end;
  Result := Cardinal(R.Tmp and $FFFFFFFF);
end;

function JpxHtRevAdvance(var R: TJpxHtRd; N: Cardinal): Cardinal;
begin
  if N > R.Bits then JpxFail('malformed HT code-block');
  R.Tmp := R.Tmp shr N;
  Dec(R.Bits, N);
  Result := Cardinal(R.Tmp and $FFFFFFFF);
end;

procedure JpxHtFwdRead(B: PByteArray; var F: TJpxHtRd);
var
  Val, Bits, T, V, Msk: Cardinal;
  I: Integer;
  U: Boolean;
begin
  Val := 0;
  if F.Size > 3 then
  begin
    Val := JpxHtLe32(B, F.Pos);
    Inc(F.Pos, 4);
    Dec(F.Size, 4);
  end
  else if F.Size > 0 then
  begin
    I := 0;
    if F.X <> 0 then Val := $FFFFFFFF else Val := 0;
    while F.Size > 0 do
    begin
      V := B^[F.Pos];
      Inc(F.Pos);
      Msk := not (Cardinal($FF) shl I);
      Val := (Val and Msk) or (V shl I);
      Dec(F.Size);
      Inc(I, 8);
    end;
  end
  else if F.X <> 0 then Val := $FFFFFFFF;
  Bits := 8 - Cardinal(Ord(F.Unstuff));
  T := Val and $FF;
  U := (Val and $FF) = $FF;
  T := T or (((Val shr 8) and $FF) shl Bits);
  Inc(Bits, 8 - Cardinal(Ord(U)));
  U := ((Val shr 8) and $FF) = $FF;
  T := T or (((Val shr 16) and $FF) shl Bits);
  Inc(Bits, 8 - Cardinal(Ord(U)));
  U := ((Val shr 16) and $FF) = $FF;
  T := T or (((Val shr 24) and $FF) shl Bits);
  Inc(Bits, 8 - Cardinal(Ord(U)));
  F.Unstuff := ((Val shr 24) and $FF) = $FF;
  F.Tmp := F.Tmp or (UInt64(T) shl F.Bits);
  Inc(F.Bits, Bits);
end;

procedure JpxHtFwdInit(B: PByteArray; var F: TJpxHtRd; Start, Size: Integer; X: Cardinal);
var
  Num, I: Integer;
  D: UInt64;
begin
  F.Pos := Start;
  F.Tmp := 0;
  F.Bits := 0;
  F.Unstuff := False;
  F.Size := Size;
  F.X := X;
  Num := 4 - (F.Pos and 3);
  for I := 0 to Num - 1 do
  begin
    if F.Size > 0 then
    begin
      D := B^[F.Pos];
      Inc(F.Pos);
    end
    else
      D := F.X;
    Dec(F.Size);
    F.Tmp := F.Tmp or (D shl F.Bits);
    Inc(F.Bits, 8 - Cardinal(Ord(F.Unstuff)));
    F.Unstuff := (D and $FF) = $FF;
  end;
  JpxHtFwdRead(B, F);
end;

procedure JpxHtFwdAdvance(var F: TJpxHtRd; N: Cardinal);
begin
  if N > F.Bits then JpxFail('malformed HT code-block');
  F.Tmp := F.Tmp shr N;
  Dec(F.Bits, N);
end;

function JpxHtFwdFetch(B: PByteArray; var F: TJpxHtRd): Cardinal;
begin
  if F.Bits < 32 then
  begin
    JpxHtFwdRead(B, F);
    if F.Bits < 32 then JpxHtFwdRead(B, F);
  end;
  Result := Cardinal(F.Tmp and $FFFFFFFF);
end;

(* the u values of a quad pair (Mode 0 - 4 in the first line pair) *)
function JpxHtUvlcDec(Vlc, Mode: Cardinal; First: Boolean; var U0, U1: Cardinal): Cardinal;
var
  D, D1, D2, SL: Cardinal;
begin
  Result := 0;
  if Mode = 0 then
  begin
    U0 := 1;
    U1 := 1;
  end
  else if Mode <= 2 then
  begin
    D := JpxHtUvlc[Vlc and 7];
    Vlc := Vlc shr (D and 3);
    Inc(Result, D and 3);
    SL := (D shr 2) and 7;
    Inc(Result, SL);
    D := (D shr 5) + (Vlc and ((Cardinal(1) shl SL) - 1));
    if Mode = 1 then
    begin
      U0 := D + 1;
      U1 := 1;
    end
    else
    begin
      U0 := 1;
      U1 := D + 1;
    end;
  end
  else if (Mode = 3) and First then
  begin
    D1 := JpxHtUvlc[Vlc and 7];
    Vlc := Vlc shr (D1 and 3);
    Inc(Result, D1 and 3);
    if (D1 and 3) > 2 then
    begin
      U1 := (Vlc and 1) + 1 + 1;
      Inc(Result);
      Vlc := Vlc shr 1;
      SL := (D1 shr 2) and 7;
      Inc(Result, SL);
      D1 := (D1 shr 5) + (Vlc and ((Cardinal(1) shl SL) - 1));
      U0 := D1 + 1;
    end
    else
    begin
      D2 := JpxHtUvlc[Vlc and 7];
      Vlc := Vlc shr (D2 and 3);
      Inc(Result, D2 and 3);
      SL := (D1 shr 2) and 7;
      Inc(Result, SL);
      D1 := (D1 shr 5) + (Vlc and ((Cardinal(1) shl SL) - 1));
      U0 := D1 + 1;
      Vlc := Vlc shr SL;
      SL := (D2 shr 2) and 7;
      Inc(Result, SL);
      D2 := (D2 shr 5) + (Vlc and ((Cardinal(1) shl SL) - 1));
      U1 := D2 + 1;
    end;
  end
  else if (Mode = 3) or ((Mode = 4) and First) then
  begin
    D1 := JpxHtUvlc[Vlc and 7];
    Vlc := Vlc shr (D1 and 3);
    Inc(Result, D1 and 3);
    D2 := JpxHtUvlc[Vlc and 7];
    Vlc := Vlc shr (D2 and 3);
    Inc(Result, D2 and 3);
    SL := (D1 shr 2) and 7;
    Inc(Result, SL);
    D1 := (D1 shr 5) + (Vlc and ((Cardinal(1) shl SL) - 1));
    Vlc := Vlc shr SL;
    SL := (D2 shr 2) and 7;
    Inc(Result, SL);
    D2 := (D2 shr 5) + (Vlc and ((Cardinal(1) shl SL) - 1));
    if Mode = 4 then
    begin
      U0 := D1 + 3;
      U1 := D2 + 3;
    end
    else
    begin
      U0 := D1 + 1;
      U1 := D2 + 1;
    end;
  end;
end;

(* Mb the band's Kmax, ZeroBP as OpenJPEG's zero_bplanes (the tag tree's
   value + 1), P = Mb + 1 - ZeroBP; L1 / L2 the
   cleanup / refinement segments' lengths; D zeroed on entry *)
procedure JpxHtDecodeBlock(B: PByteArray; Len, L1, L2, NumPasses, Width, Height, Mb, ZeroBP: Integer;
  Causal: Boolean; var D: TJpxCardArr; var Fl: TJpxCardArr; var LS: TBytes);
const
  Sg1 = 0;
  Sg2 = 132;
  Mr1 = 264;
  Mr2 = 396;
var
  P, ZBP1, Lcup, Scup, Run, X, Y, I, Stride, SpI, Lsp, Sip, St: Integer;
  Mel: TJpxHtMel;
  Vlc, MagSgn, SigProp, MagRef: TJpxHtRd;
  VlcVal, CQ, Q0, Q1, U0, U1, Mode, Used, Locs, SipShift, E, Ls0: Cardinal;
  Half, Val, Pattern: Cardinal;
  CurSig, CurMbr, NxtSig, NxtMbr: Integer;

  (* one sample of the cleanup pass: bit Bp of the quad's significance *)
  function Sample(Q, U: Cardinal; Bp: Integer; Ix: Integer): Cardinal;
  var
    Ms, Mn, Vn: Cardinal;
  begin
    if MagSgn.Bits < 32 then
    begin
      JpxHtFwdRead(B, MagSgn);
      if MagSgn.Bits < 32 then JpxHtFwdRead(B, MagSgn);
    end;
    Ms := Cardinal(MagSgn.Tmp and $FFFFFFFF);
    Mn := U - ((Q shr (12 + Bp)) and 1);
    if Mn > MagSgn.Bits then JpxFail('malformed HT code-block (MagSgn)');
    MagSgn.Tmp := MagSgn.Tmp shr Mn;
    Dec(MagSgn.Bits, Mn);
    Vn := Ms and ((Cardinal(1) shl Mn) - 1);
    Vn := Vn or (((Q shr (8 + Bp)) and 1) shl Mn);
    Vn := Vn or 1;
    (* Ix is in the block (the quad's bits were checked against Locs) *)
    D[Ix] := (Ms shl 31) or Cardinal((UInt64(Vn) + 2) shl (P - 1));
    Sample := Vn;
  end;
  procedure Fail(const S: string);
  begin
    JpxFail('malformed HT code-block (' + S + ')');
  end;
  (* the quad pair's samples (the cleanup pass, rows Y, Y + 1) *)
  procedure QuadSamples(Row2: Boolean);
  var
    Vn, Tt: Cardinal;
  begin
    if (Q0 and $10) <> 0 then Sample(Q0, U0, 0, SpI)
    else if (Locs and 1) <> 0 then D[SpI] := 0;
    if (Q0 and $20) <> 0 then
    begin
      Vn := Sample(Q0, U0, 1, SpI + Stride);
      Tt := LS[Lsp] and $7F;
      Vn := JpxHtBitLen(Vn);
      if Tt > Vn then LS[Lsp] := $80 or Tt else LS[Lsp] := $80 or Vn;
    end
    else if (Locs and 2) <> 0 then D[SpI + Stride] := 0;
    Inc(Lsp);
    Inc(SpI);
    if (Q0 and $40) <> 0 then Sample(Q0, U0, 2, SpI)
    else if (Locs and 4) <> 0 then D[SpI] := 0;
    if not Row2 then LS[Lsp] := 0;
    if (Q0 and $80) <> 0 then
    begin
      Vn := Sample(Q0, U0, 3, SpI + Stride);
      LS[Lsp] := $80 or JpxHtBitLen(Vn);
    end
    else if (Locs and 8) <> 0 then D[SpI + Stride] := 0;
    Inc(SpI);
    if (Q1 and $10) <> 0 then Sample(Q1, U1, 0, SpI)
    else if (Locs and $10) <> 0 then D[SpI] := 0;
    if (Q1 and $20) <> 0 then
    begin
      Vn := Sample(Q1, U1, 1, SpI + Stride);
      Tt := LS[Lsp] and $7F;
      Vn := JpxHtBitLen(Vn);
      if Tt > Vn then LS[Lsp] := $80 or Tt else LS[Lsp] := $80 or Vn;
    end
    else if (Locs and $20) <> 0 then D[SpI + Stride] := 0;
    Inc(Lsp);
    Inc(SpI);
    if (Q1 and $40) <> 0 then Sample(Q1, U1, 2, SpI)
    else if (Locs and $40) <> 0 then D[SpI] := 0;
    if not Row2 then LS[Lsp] := 0;
    if (Q1 and $80) <> 0 then
    begin
      Vn := Sample(Q1, U1, 3, SpI + Stride);
      LS[Lsp] := $80 or JpxHtBitLen(Vn);
    end
    else if (Locs and $80) <> 0 then D[SpI + Stride] := 0;
    Inc(SpI);
  end;
  (* MagRef for the four rows from DpRow *)
  procedure MagRefRows(SigAt, RowAt: Integer);
  var
    II, JJ, Dp: Integer;
    Cw, Sg, Cm, Sm: Cardinal;
    procedure Ref(K: Integer);
    begin
      if (K < 0) or (K >= Length(D)) then Fail('MagRef');
      D[K] := D[K] xor ((1 - (Cw and 1)) shl (P - 1));
      D[K] := D[K] or Half;
      Cw := Cw shr 1;
    end;
  begin
    II := 0;
    while II < Width do
    begin
      Cw := JpxHtRevFetch(B, MagRef);
      Sg := Fl[SigAt];
      Inc(SigAt);
      Cm := $F;
      Dp := RowAt + II;
      if Sg <> 0 then
        for JJ := 0 to 7 do
        begin
          if (Sg and Cm) <> 0 then
          begin
            Sm := $11111111 and Cm;
            if (Sg and Sm) <> 0 then Ref(Dp);
            Sm := Sm + Sm;
            if (Sg and Sm) <> 0 then Ref(Dp + Stride);
            Sm := Sm + Sm;
            if (Sg and Sm) <> 0 then Ref(Dp + 2 * Stride);
            Sm := Sm + Sm;
            if (Sg and Sm) <> 0 then Ref(Dp + 3 * Stride);
          end;
          Cm := Cm shl 4;
          Inc(Dp);
        end;
      JpxHtRevAdvance(MagRef, JpxHtPop(Sg));
      Inc(II, 8);
    end;
  end;
  (* the places that may become significant (mbr) for a stripe *)
  procedure MbrOfStripe(SigAt, MbrAt: Integer);
  var
    II: Integer;
    Pv, Tt, Zz: Cardinal;
  begin
    Pv := 0;
    II := 0;
    while II < Width do
    begin
      Fl[MbrAt] := Fl[SigAt];
      Fl[MbrAt] := Fl[MbrAt] or (Pv shr 28);
      Fl[MbrAt] := Fl[MbrAt] or (Fl[SigAt] shl 4);
      Fl[MbrAt] := Fl[MbrAt] or (Fl[SigAt] shr 4);
      Fl[MbrAt] := Fl[MbrAt] or (Fl[SigAt + 1] shl 28);
      Pv := Fl[SigAt];
      Tt := Fl[MbrAt];
      Zz := Tt;
      Zz := Zz or ((Tt and $77777777) shl 1);
      Zz := Zz or ((Tt and $EEEEEEEE) shr 1);
      Fl[MbrAt] := Zz and not Fl[SigAt];
      Inc(II, 8);
      Inc(MbrAt);
      Inc(SigAt);
    end;
  end;
  (* the next stripe's significance into this one's mbr *)
  procedure MbrFromNext(CS, CM, NS: Integer);
  var
    II: Integer;
    Pv, Tt: Cardinal;
  begin
    Pv := 0;
    II := 0;
    while II < Width do
    begin
      Tt := Fl[NS];
      Tt := Tt or (Pv shr 28);
      Tt := Tt or (Fl[NS] shl 4);
      Tt := Tt or (Fl[NS] shr 4);
      Tt := Tt or (Fl[NS + 1] shl 28);
      Pv := Fl[NS];
      if not Causal then Fl[CM] := Fl[CM] or ((Tt and $11111111) shl 3);
      Fl[CM] := Fl[CM] and not Fl[CS];
      Inc(II, 8);
      Inc(CM);
      Inc(CS);
      Inc(NS);
    end;
  end;
  (* SigProp for the stripe at row RowAt (Pat: its rows) *)
  procedure SigPropStripe(CS, CM, NS, NM, RowAt: Integer; Pat: Cardinal);
  var
    II, NN, JJ, EJ, Dp: Integer;
    Mb_, NSg, CMk, Inv, Cw, Cn, Sm, Tt, U, Tx_: Cardinal;
    procedure Bit(Sh: Cardinal; K: Integer);
    begin
      if (K < 0) or (K >= Length(D)) then Fail('SigProp');
      if (Cw and 1) <> 0 then
      begin
        NSg := NSg or Sm;
        Tt := Cardinal((UInt64(Sh) shl (JJ * 4)) and $FFFFFFFF);
        Mb_ := Mb_ or (Tt and Inv);
      end;
      Cw := Cw shr 1;
      Inc(Cn);
    end;
    procedure SignOf(K: Integer);
    begin
      if (K < 0) or (K >= Length(D)) then Fail('SigProp');
      D[K] := D[K] or ((Cw and 1) shl 31) or Val;
      Cw := Cw shr 1;
      Inc(Cn);
    end;
  begin
    Val := Cardinal(3) shl (P - 2);
    II := 0;
    while II < Width do
    begin
      Mb_ := Fl[CM] and Pat;
      NSg := 0;
      if Mb_ <> 0 then
      begin
        NN := 0;
        while NN < 8 do
        begin
          Cw := JpxHtFwdFetch(B, SigProp);
          Cn := 0;
          Dp := RowAt + II + NN;
          CMk := Cardinal($F) shl (4 * NN);
          Inv := (not Fl[CS]) and Pat;
          if NN + 4 + II < Width then EJ := NN + 4 else EJ := Width - II;
          JJ := NN;
          while JJ < EJ do
          begin
            if (CMk and Mb_) <> 0 then
            begin
              Sm := $11111111 and CMk;
              if (Mb_ and Sm) <> 0 then Bit($32, Dp);
              Sm := Sm + Sm;
              if (Mb_ and Sm) <> 0 then Bit($74, Dp + Stride);
              Sm := Sm + Sm;
              if (Mb_ and Sm) <> 0 then Bit($E8, Dp + 2 * Stride);
              Sm := Sm + Sm;
              if (Mb_ and Sm) <> 0 then Bit($C0, Dp + 3 * Stride);
            end;
            Inc(JJ);
            Inc(Dp);
            CMk := CMk shl 4;
          end;
          if (NSg and (Cardinal($FFFF) shl (4 * NN))) <> 0 then
          begin
            Dp := RowAt + II + NN;
            CMk := Cardinal($F) shl (4 * NN);
            JJ := NN;
            while JJ < EJ do
            begin
              if (CMk and NSg) <> 0 then
              begin
                Sm := $11111111 and CMk;
                if (NSg and Sm) <> 0 then SignOf(Dp);
                Sm := Sm + Sm;
                if (NSg and Sm) <> 0 then SignOf(Dp + Stride);
                Sm := Sm + Sm;
                if (NSg and Sm) <> 0 then SignOf(Dp + 2 * Stride);
                Sm := Sm + Sm;
                if (NSg and Sm) <> 0 then SignOf(Dp + 3 * Stride);
              end;
              Inc(JJ);
              Inc(Dp);
              CMk := CMk shl 4;
            end;
          end;
          JpxHtFwdAdvance(SigProp, Cn);
          if NN = 4 then
          begin
            Tt := NSg shr 28;
            Tt := Tt or ((Tt and $E) shr 1) or ((Tt and 7) shl 1);
            Fl[CM + 1] := Fl[CM + 1] or (Tt and not Fl[CS + 1]);
          end;
          Inc(NN, 4);
        end;
      end;
      NSg := NSg or Fl[CS];
      U := (NSg and $88888888) shr 3;
      Tx_ := U or (U shl 4) or (U shr 4);
      if II > 0 then Fl[NM - 1] := Fl[NM - 1] or ((U shl 28) and not Fl[NS - 1]);
      Fl[NM] := Fl[NM] or (Tx_ and not Fl[NS]);
      Fl[NM + 1] := Fl[NM + 1] or ((U shr 28) and not Fl[NS + 1]);
      Inc(II, 8);
      Inc(CS);
      Inc(CM);
      Inc(NS);
      Inc(NM);
    end;
  end;
  function Pick(Y4: Boolean; A, Bb: Integer): Integer;
  begin
    if Y4 then Pick := A else Pick := Bb;
  end;
begin
  if Mb = 0 then Exit;
  if (NumPasses > 1) and (L2 = 0) then NumPasses := 1;
  if NumPasses > 3 then JpxFail('unsupported HT code-block of more than 3 coding passes');
  if Mb > 30 then JpxFail('unsupported HT code-block of more than 30 bit-planes');
  if ZeroBP > Mb then Fail('zero bit-planes')
  else if (ZeroBP = Mb) and (NumPasses > 1) then NumPasses := 1;
  P := Mb + 1 - ZeroBP;
  ZBP1 := ZeroBP + 1;
  if (L1 < 2) or (L1 > Len) or (L1 + L2 > Len) then Fail('lengths');
  Lcup := L1;
  Scup := (Integer(B^[Lcup - 1]) shl 4) + (B^[Lcup - 2] and $F);
  if (Scup < 2) or (Scup > Lcup) or (Scup > 4079) then Fail('Scup');
  if not JpxHtMelInit(B, Mel, Lcup, Scup) then Fail('MEL');
  JpxHtRevInit(B, Vlc, Lcup, Scup);
  JpxHtFwdInit(B, MagSgn, 0, Lcup - Scup, $FF);
  if NumPasses > 1 then JpxHtFwdInit(B, SigProp, L1, L2, 0);
  if NumPasses > 2 then JpxHtMrpInit(B, MagRef, L1, L2);
  Stride := Width;
  for I := 0 to High(Fl) do Fl[I] := 0;
  for I := 0 to High(LS) do LS[I] := 0;
  Sip := Sg1;
  SipShift := 0;
  (* the first line pair *)
  Lsp := 0;
  LS[0] := 0;
  Run := JpxHtMelRun(B, Mel);
  CQ := 0;
  SpI := 0;
  X := 0;
  while X < Width do
  begin
    VlcVal := JpxHtRevFetch(B, Vlc);
    Q0 := JpxHtVlc0[(CQ shl 7) or (VlcVal and $7F)];
    if CQ = 0 then
    begin
      Dec(Run, 2);
      if Run <> -1 then Q0 := 0;
      if Run < 0 then Run := JpxHtMelRun(B, Mel);
    end;
    CQ := ((Q0 and $10) shr 4) or ((Q0 and $E0) shr 5);
    VlcVal := JpxHtRevAdvance(Vlc, Q0 and 7);
    Fl[Sip] := Fl[Sip] or ((((Q0 and $30) shr 4) or ((Q0 and $C0) shr 2)) shl SipShift);
    Q1 := 0;
    if X + 2 < Width then
    begin
      Q1 := JpxHtVlc0[(CQ shl 7) or (VlcVal and $7F)];
      if CQ = 0 then
      begin
        Dec(Run, 2);
        if Run <> -1 then Q1 := 0;
        if Run < 0 then Run := JpxHtMelRun(B, Mel);
      end;
      CQ := ((Q1 and $10) shr 4) or ((Q1 and $E0) shr 5);
      VlcVal := JpxHtRevAdvance(Vlc, Q1 and 7);
    end;
    Fl[Sip] := Fl[Sip] or ((((Q1 and $30) or ((Q1 and $C0) shl 2))) shl (4 + SipShift));
    if (X and 7) <> 0 then Inc(Sip);
    SipShift := SipShift xor $10;
    Mode := ((Q0 and 8) shr 3) or ((Q1 and 8) shr 2);
    if Mode = 3 then
    begin
      Dec(Run, 2);
      if Run = -1 then Inc(Mode);
      if Run < 0 then Run := JpxHtMelRun(B, Mel);
    end;
    U0 := 1;
    U1 := 1;
    Used := JpxHtUvlcDec(VlcVal, Mode, True, U0, U1);
    if (U0 > Cardinal(ZBP1)) or (U1 > Cardinal(ZBP1)) then Fail('U_q');
    VlcVal := JpxHtRevAdvance(Vlc, Used);
    Locs := $FF;
    if X + 4 > Width then Locs := Locs shr ((X + 4 - Width) shl 1);
    if Height <= 1 then Locs := Locs and $55;
    if ((((Q0 and $F0) shr 4) or (Q1 and $F0)) and not Locs) <> 0 then Fail('outside');
    QuadSamples(False);
    Inc(X, 4);
  end;
  (* the other line pairs *)
  Y := 2;
  while Y < Height do
  begin
    SipShift := SipShift xor 2;
    SipShift := SipShift and $FFFFFFEF;
    if (Y and 4) <> 0 then Sip := Sg2 else Sip := Sg1;
    Lsp := 0;
    Ls0 := LS[0];
    LS[0] := 0;
    SpI := Y * Stride;
    CQ := 0;
    X := 0;
    while X < Width do
    begin
      CQ := CQ or (Ls0 shr 7);
      CQ := CQ or ((LS[Lsp + 1] shr 5) and 4);
      VlcVal := JpxHtRevFetch(B, Vlc);
      Q0 := JpxHtVlc1[(CQ shl 7) or (VlcVal and $7F)];
      if CQ = 0 then
      begin
        Dec(Run, 2);
        if Run <> -1 then Q0 := 0;
        if Run < 0 then Run := JpxHtMelRun(B, Mel);
      end;
      CQ := ((Q0 and $40) shr 5) or ((Q0 and $80) shr 6);
      VlcVal := JpxHtRevAdvance(Vlc, Q0 and 7);
      Fl[Sip] := Fl[Sip] or ((((Q0 and $30) shr 4) or ((Q0 and $C0) shr 2)) shl SipShift);
      Q1 := 0;
      if X + 2 < Width then
      begin
        CQ := CQ or (LS[Lsp + 1] shr 7);
        CQ := CQ or ((LS[Lsp + 2] shr 5) and 4);
        Q1 := JpxHtVlc1[(CQ shl 7) or (VlcVal and $7F)];
        if CQ = 0 then
        begin
          Dec(Run, 2);
          if Run <> -1 then Q1 := 0;
          if Run < 0 then Run := JpxHtMelRun(B, Mel);
        end;
        CQ := ((Q1 and $40) shr 5) or ((Q1 and $80) shr 6);
        VlcVal := JpxHtRevAdvance(Vlc, Q1 and 7);
      end;
      Fl[Sip] := Fl[Sip] or ((((Q1 and $30) or ((Q1 and $C0) shl 2))) shl (4 + SipShift));
      if (X and 7) <> 0 then Inc(Sip);
      SipShift := SipShift xor $10;
      Mode := ((Q0 and 8) shr 3) or ((Q1 and 8) shr 2);
      U0 := 1;
      U1 := 1;
      Used := JpxHtUvlcDec(VlcVal, Mode, False, U0, U1);
      VlcVal := JpxHtRevAdvance(Vlc, Used);
      if ((Q0 and $F0) and ((Q0 and $F0) - 1)) <> 0 then
      begin
        E := Ls0 and $7F;
        if (LS[Lsp + 1] and $7F) > E then E := LS[Lsp + 1] and $7F;
        if E > 2 then Inc(U0, E - 2);
      end;
      if ((Q1 and $F0) and ((Q1 and $F0) - 1)) <> 0 then
      begin
        E := LS[Lsp + 1] and $7F;
        if (LS[Lsp + 2] and $7F) > E then E := LS[Lsp + 2] and $7F;
        if E > 2 then Inc(U1, E - 2);
      end;
      if (U0 > Cardinal(ZBP1)) or (U1 > Cardinal(ZBP1)) then Fail('U_q');
      Ls0 := LS[Lsp + 2];
      LS[Lsp + 1] := 0;
      LS[Lsp + 2] := 0;
      Locs := $FF;
      if X + 4 > Width then Locs := Locs shr ((X + 4 - Width) shl 1);
      if Y + 2 > Height then Locs := Locs and $55;
      if ((((Q0 and $F0) shr 4) or (Q1 and $F0)) and not Locs) <> 0 then Fail('outside');
      QuadSamples(True);
      Inc(X, 4);
    end;
    Inc(Y, 2);
    if (NumPasses > 1) and ((Y and 3) = 0) then
    begin
      if NumPasses > 2 then
      begin
        Half := Cardinal(1) shl (P - 2);
        MagRefRows(Pick((Y and 4) <> 0, Sg1, Sg2), (Y - 4) * Stride);
      end;
      if Y >= 4 then
        MbrOfStripe(Pick((Y and 4) <> 0, Sg1, Sg2), Pick((Y and 4) <> 0, Mr1, Mr2));
      if Y >= 8 then
      begin
        CurSig := Pick((Y and 4) <> 0, Sg2, Sg1);
        CurMbr := Pick((Y and 4) <> 0, Mr2, Mr1);
        NxtSig := Pick((Y and 4) <> 0, Sg1, Sg2);
        NxtMbr := Pick((Y and 4) <> 0, Mr1, Mr2);
        MbrFromNext(CurSig, CurMbr, NxtSig);
        SigPropStripe(CurSig, CurMbr, NxtSig, NxtMbr, (Y - 8) * Stride, $FFFFFFFF);
        for I := CurSig to CurSig + ((Width + 7) shr 3) do Fl[I] := 0;
      end;
    end;
  end;
  if NumPasses > 1 then
  begin
    if (NumPasses > 2) and (((Height and 3) = 1) or ((Height and 3) = 2)) then
    begin
      Half := Cardinal(1) shl (P - 2);
      MagRefRows(Pick((Height and 4) <> 0, Sg2, Sg1), (Height and $FFFFFC) * Stride);
    end;
    if ((Height and 3) = 1) or ((Height and 3) = 2) then
      MbrOfStripe(Pick((Height and 4) <> 0, Sg2, Sg1), Pick((Height and 4) <> 0, Mr2, Mr1));
    St := Height;
    if Height > 6 then Dec(St, ((Height + 1) and 3) + 3) else Dec(St, Height);
    Y := St;
    while Y < Height do
    begin
      Pattern := $FFFFFFFF;
      if Height - Y = 3 then Pattern := $77777777
      else if Height - Y = 2 then Pattern := $33333333
      else if Height - Y = 1 then Pattern := $11111111;
      CurSig := Pick((Y and 4) <> 0, Sg2, Sg1);
      CurMbr := Pick((Y and 4) <> 0, Mr2, Mr1);
      NxtSig := Pick((Y and 4) <> 0, Sg1, Sg2);
      NxtMbr := Pick((Y and 4) <> 0, Mr1, Mr2);
      if Height - Y > 4 then MbrFromNext(CurSig, CurMbr, NxtSig);
      SigPropStripe(CurSig, CurMbr, NxtSig, NxtMbr, Y * Stride, Pattern);
      Inc(Y, 4);
    end;
  end;
end;
(* ---- end jpx20 ---- *)

procedure JpxBlockGroup(Ctx: Pointer; Group: Integer);
var
  Jb: PJpxTileJob;
  W: TJpxT1;
  NbB: Integer;
  NbSig: Boolean;
  CFp: PJpxSglBuf;
  JI, BW, BH, St, Off, Row, J, K, Pos, N_, Idx: Integer;
  Cb: TJpxCb;
  B: TJpxBand;
  Bj: ^TJpxBandJob;
  Q, RoiT, V: Int64;
  N: Double;
  Mbt, Roi, Mb, BandW: Integer;
  Pow2: array[0..31] of Double;
  Col0, Dst, Step, Lim, M, Sg: Integer;
  Mgp, Fp: PJpxIntBuf;
  Delta, Corr: Double;
  CF: TSingleArray;
  CI: TIntArray;
  Neg: Boolean;
  (* jpx20: an HT code-block's bytes (padded), its samples, state *)
  HBuf: TBytes;
  HD, HFl: TJpxCardArr;
  HLS: TBytes;
  HL, HL1: Integer;
  HV: Cardinal;
  procedure HtBlock;
  var
    KK, LL, RR, Ix, Stp, Lim_, IV: Integer;
    Sp: PCardinal;
    Dp: PInteger;
    Fp_: PSingle;
    Hs: Double;
  begin
    if Roi <> 0 then JpxFail('unsupported region of interest in an HT code-block');
    HL := 0;
    for KK := 0 to Cb.NChunks - 1 do Inc(HL, Cb.CEnd[KK] - Cb.CStart[KK]);
    if Length(HBuf) < HL + 48 then SetLength(HBuf, HL + 96);
    (* the 16 bytes before and the 32 after read as 0 *)
    FillChar(HBuf[0], 16, 0);
    FillChar(HBuf[16 + HL], 32, 0);
    LL := 16;
    for KK := 0 to Cb.NChunks - 1 do
    begin
      if Cb.CEnd[KK] > Cb.CStart[KK] then Move(Jb^.Src[Cb.CStart[KK]], HBuf[LL], Cb.CEnd[KK] - Cb.CStart[KK]);
      Inc(LL, Cb.CEnd[KK] - Cb.CStart[KK]);
    end;
    if Cb.NChunks > 0 then HL1 := Cb.CEnd[0] - Cb.CStart[0] else HL1 := 0;
    if (Cb.NPass = 0) or (HL = 0) then Exit;
    if Length(HD) < BW * BH then SetLength(HD, BW * BH);
    FillChar(HD[0], BW * BH * SizeOf(Cardinal), 0);
    if HFl = nil then
    begin
      SetLength(HFl, 4 * 132);
      SetLength(HLS, 600);
    end;
    JpxHtDecodeBlock(PByteArray(@HBuf[16]), HL, HL1, HL - HL1, Cb.NPass, BW, BH, Mb, Cb.ZeroBP + 1,
      Bj^.Cod.VCausal, HD, HFl, HLS);
    (* as OpenJPEG: two's complement, halved (reversible) or times half the
       step (irreversible) *)
    if Bj^.Rev then Lim_ := Length(CI) else Lim_ := Length(CF);
    if B.Kind = BandLL then Stp := 1 else Stp := 2;
    Hs := 0.5 * Bj^.Delta;
    for LL := 0 to BH - 1 do
    begin
      Off := (Cb.X0 - B.X0) + (Cb.Y0 - B.Y0 + LL) * BandW;
      RR := Off div BandW;
      if B.Kind = BandLL then Ix := Off
      else Ix := 2 * RR * Bj^.LW + 2 * (Off - RR * BandW) + Bj^.Right + Bj^.Bottom;
      if (Ix < 0) or (Ix + Stp * (BW - 1) >= Lim_) then Continue;
      Sp := @HD[LL * BW];
      if Bj^.Rev then
      begin
        Dp := @CI[Ix];
        for KK := 0 to BW - 1 do
        begin
          HV := Sp^;
          IV := Integer(HV and $7FFFFFFF) shr 1;
          if (HV and $80000000) <> 0 then IV := -IV;
          Dp^ := IV;
          Inc(Sp);
          Inc(Dp, Stp);
        end;
      end
      else
      begin
        Fp_ := @CF[Ix];
        for KK := 0 to BW - 1 do
        begin
          HV := Sp^;
          IV := Integer(HV and $7FFFFFFF);
          if (HV and $80000000) <> 0 then IV := -IV;
          Fp_^ := IV * Hs;
          Inc(Sp);
          Inc(Fp_, Stp);
        end;
      end;
    end;
  end;
begin
  Jb := PJpxTileJob(Ctx);
  Pow2[0] := 1;
  for K := 1 to 31 do Pow2[K] := Pow2[K - 1] * 2;
  W := TJpxT1.Create;
  try
    JI := Group;
    while JI < Jb^.NJobs do
    begin
      Cb := Jb^.JobCb[JI];
      Bj := @Jb^.Bands[Jb^.JobBand[JI]];
      Inc(JI, Jb^.NGroups);
      B := Bj^.Band;
      BW := Cb.X1 - Cb.X0;
      BH := Cb.Y1 - Cb.Y0;
      Mb := Bj^.Mb;
      Roi := Bj^.Roi;
      Mbt := Mb + Roi;
      RoiT := Int64(1) shl Roi;
      BandW := B.X1 - B.X0;
      if Bj^.Rev then
      begin
        CI := Jb^.CoefI[Bj^.C][Bj^.R];
        CF := nil;
      end
      else
      begin
        CF := Jb^.CoefF[Bj^.C][Bj^.R];
        CI := nil;
      end;
      (* jpx20 *)
      if Bj^.Cod.HT then
      begin
        HtBlock;
        Continue;
      end;
      JpxDecodeBlock(Jb^.Src, Cb, B.Kind, Bj^.Cod, Mbt, W, NbB, NbSig, BW, BH);
      St := 4 * (BW + 2);
      (* jpx19: the common case without a region of interest, for a
         code-block inside its band and its resolution's array, in tight
         loops (the same arithmetic) *)
      if (Roi = 0) and (Cb.X0 >= B.X0) and (Cb.Y0 >= B.Y0) and (Cb.X1 <= B.X1) then
      begin
        Row := Cb.Y0 - B.Y0;
        Col0 := Cb.X0 - B.X0;
        if B.Kind = BandLL then
        begin
          Dst := (Row + BH - 1) * BandW + Col0 + BW - 1;
          Step := 1;
        end
        else
        begin
          Dst := 2 * (Row + BH - 1) * Bj^.LW + 2 * (Col0 + BW - 1) + Bj^.Right + Bj^.Bottom;
          Step := 2;
        end;
        if Bj^.Rev then Lim := Length(CI) else Lim := Length(CF);
        if (Dst >= 0) and (Dst < Lim) then
        begin
          Mgp := PJpxIntBuf(@W.Mg[0]);
          Fp := PJpxIntBuf(@W.F[0]);
          Delta := Bj^.Delta;
          Corr := Bj^.Corr;
          for J := 0 to BH - 1 do
          begin
            if Step = 1 then Dst := (Row + J) * BandW + Col0
            else Dst := 2 * (Row + J) * Bj^.LW + 2 * Col0 + Bj^.Right + Bj^.Bottom;
            Idx := JpxT1Ix(J, 0, St);
            Pos := J * BW;
            (* every sample is written: those not significant (Mg 0)
               as the 0 the array holds; the sign by a mask / a factor *)
            if Bj^.Rev then
              for K := 0 to BW - 1 do
              begin
                V := Mgp^[Idx];
                N_ := NbB;
                if NbSig and ((Fp^[Idx] and FVisit) = 0) then Dec(N_);
                if (N_ < Mb) and (V <> 0) then V := V shl (Mb - N_);
                if V > $3FFFFFFF then V := $3FFFFFFF;
                Sg := -((Fp^[Idx] shr 18) and 1);
                CI[Dst] := (Integer(V) xor Sg) - Sg;
                Inc(Idx, 4);
                Inc(Pos);
                Inc(Dst, Step);
              end
            else
            begin
              (* jpx20: 0 for a sample not significant (as N * 0), else
                 N or -N (as N * 1, N * -1) *)
              CFp := PJpxSglBuf(@CF[0]);
              for K := 0 to BW - 1 do
              begin
                M := Mgp^[Idx];
                if M = 0 then
                  CFp^[Dst] := 0
                else
                begin
                  N := (M + Corr) * Delta;
                  if N > 1E12 then N := 1E12;
                  N_ := NbB;
                  if NbSig and ((Fp^[Idx] and FVisit) = 0) then Dec(N_);
                  if N_ < Mb then N := N * Pow2[Mb - N_];
                  if (Fp^[Idx] and FNeg) <> 0 then N := -N;
                  CFp^[Dst] := N;
                end;
                Inc(Idx, 4);
                Inc(Dst, Step);
              end;
            end;
          end;
          Continue;
        end;
      end;
      Off := (Cb.X0 - B.X0) + (Cb.Y0 - B.Y0) * BandW;
      Pos := 0;
      for J := 0 to BH - 1 do
      begin
        Row := Off div BandW;
        Idx := JpxT1Ix(J, 0, St);
        for K := 0 to BW - 1 do
        begin
          if W.Mg[Idx] <> 0 then
          begin
            N_ := NbB;
            if NbSig and ((W.F[Idx] and FVisit) = 0) then Dec(N_);
            Neg := (W.F[Idx] and FNeg) <> 0;
            if Roi > 0 then
            begin
              (* H.1, the max-shift ROI: the decoded magnitude over Mb +
                 Roi planes, with half of the first missing plane, in half
                 units (as OpenJPEG reconstructs it); at or above 2^Roi it
                 is the region's, shifted back down *)
              if N_ < Mbt then
                Q := (Int64(W.Mg[Idx]) shl (Mbt - N_ + 1)) + (Int64(1) shl (Mbt - N_))
              else
                Q := (Int64(W.Mg[Idx]) shr (N_ - Mbt)) * 2 + 1;
              if Q >= RoiT then Q := Q shr Roi;
              if Bj^.Rev then
              begin
                V := Q shr 1;
                N := 0;
              end
              else
              begin
                N := Q * 0.5 * Bj^.Delta;
                V := 0;
              end;
              N_ := Mb;
            end
            else if Bj^.Rev then
            begin
              V := W.Mg[Idx];
              if N_ < Mb then V := V shl (Mb - N_);
              N := 0;
            end
            else
            begin
              N := (W.Mg[Idx] + Bj^.Corr) * Bj^.Delta;
              if N > 1E12 then N := 1E12;
              if N_ < Mb then N := N * Pow2[Mb - N_];
              V := 0;
            end;
            if V > $3FFFFFFF then V := $3FFFFFFF;
            if Neg then
            begin
              N := -N;
              V := -V;
            end;
            if B.Kind = BandLL then
              N_ := Off
            else
              (* F.3.3: interleaved into the resolution's array *)
              N_ := 2 * Row * Bj^.LW + 2 * (Off - Row * BandW) + Bj^.Right + Bj^.Bottom;
            if Bj^.Rev then
            begin
              if (N_ >= 0) and (N_ < Length(CI)) then CI[N_] := Integer(V);
            end
            else if (N_ >= 0) and (N_ < Length(CF)) then CF[N_] := N;
          end;
          Inc(Off);
          Inc(Pos);
          Inc(Idx, 4);
        end;
        Inc(Off, BandW - BW);
      end;
    end;
  finally
    W.Free;
  end;
end;

(* the inverse transform of one component of a job *)
type
  TJpxDwtJob = record
    Tile: PJpxTileJob;
    Dec: TObject;
    T: TObject;
    Planes: TSingleArrays;
    PW, PH: TIntArray;
  end;
  PJpxDwtJob = ^TJpxDwtJob;

procedure JpxDwtComp(Ctx: Pointer; C: Integer);
var
  Dj: PJpxDwtJob;
  TC: TJpxTileComp;
  Rs: TJpxRes;
  R, LW, LH, LLW, LLH, I: Integer;
  LF: TSingleArray;
  LI: TIntArray;
  Rev: Boolean;
begin
  Dj := PJpxDwtJob(Ctx);
  TC := TJpxTileComp(TJpxTile(Dj^.T).Comps[C]);
  Rev := TC.Cod.Reversible;
  LLW := 0;
  LLH := 0;
  LF := nil;
  LI := nil;
  for R := 0 to TC.Res.Count - 1 do
  begin
    Rs := TJpxRes(TC.Res[R]);
    LW := Max(0, Rs.X1 - Rs.X0);
    LH := Max(0, Rs.Y1 - Rs.Y0);
    if Rev then
    begin
      if R > 0 then IterateDwtI(LI, LLW, LLH, Dj^.Tile^.CoefI[C][R], LW, LH, Rs.X0, Rs.Y0);
      LI := Dj^.Tile^.CoefI[C][R];
      Dj^.Tile^.CoefI[C][R] := nil;
    end
    else
    begin
      if R > 0 then IterateDwtF(LF, LLW, LLH, Dj^.Tile^.CoefF[C][R], LW, LH, Rs.X0, Rs.Y0);
      LF := Dj^.Tile^.CoefF[C][R];
      Dj^.Tile^.CoefF[C][R] := nil;
    end;
    LLW := LW;
    LLH := LH;
  end;
  if Rev then
  begin
    SetLength(LF, Length(LI));
    for I := 0 to High(LI) do LF[I] := LI[I];
  end;
  Dj^.Planes[C] := LF;
  Dj^.PW[C] := LLW;
  Dj^.PH[C] := LLH;
end;

(* E.1, F: the samples of each tile-component (before the DC shift) *)
procedure TJpxDecoder.DecodeTile(T: TJpxTile; var Planes: TSingleArrays; var PW, PH: TIntArray);
var
  Job: TJpxTileJob;
  Dj: TJpxDwtJob;
  TC: TJpxTileComp;
  Rs: TJpxRes;
  B: TJpxBand;
  Cb: TJpxCb;
  C, R, BI, CI, Bidx, Mu, Eps, Mb, LW, LH, Prec, NB: Integer;
begin
  Job.Src := T.Data;
  SetLength(Job.CoefF, FNComp);
  SetLength(Job.CoefI, FNComp);
  NB := 0;
  Job.NJobs := 0;
  for C := 0 to FNComp - 1 do
  begin
    TC := TJpxTileComp(T.Comps[C]);
    Prec := FComps[C].Precision;
    Bidx := 0;
    SetLength(Job.CoefF[C], TC.Res.Count);
    SetLength(Job.CoefI[C], TC.Res.Count);
    for R := 0 to TC.Res.Count - 1 do
    begin
      Rs := TJpxRes(TC.Res[R]);
      LW := Max(0, Rs.X1 - Rs.X0);
      LH := Max(0, Rs.Y1 - Rs.Y0);
      if TC.Cod.Reversible then SetLength(Job.CoefI[C][R], LW * LH)
      else SetLength(Job.CoefF[C][R], LW * LH);
      for BI := 0 to Rs.Bands.Count - 1 do
      begin
        B := TJpxBand(Rs.Bands[BI]);
        if not TC.Qcd.Expounded then
        begin
          Mu := TC.Qcd.Mu[0];
          Eps := TC.Qcd.Eps[0];
          if R > 0 then Eps := Eps + 1 - R;
        end
        else
        begin
          Mu := TC.Qcd.Mu[Min(Bidx, 97)];
          Eps := TC.Qcd.Eps[Min(Bidx, 97)];
          Inc(Bidx);
        end;
        Mb := TC.Qcd.Guard + Eps - 1;
        if (Mb < 1) or (Mb > 30) then JpxFail('unsupported number of bit-planes');
        if Mb + TC.RoiShift > 31 then JpxFail('unsupported region of interest shift');
        if NB >= Length(Job.Bands) then SetLength(Job.Bands, NB * 2 + 16);
        Job.Bands[NB].Band := B;
        Job.Bands[NB].Cod := TC.Cod;
        Job.Bands[NB].Rev := TC.Cod.Reversible;
        if TC.Cod.Reversible then
        begin
          Job.Bands[NB].Delta := 1;
          Job.Bands[NB].Corr := 0;
        end
        else
        begin
          Job.Bands[NB].Delta := Power(2, Prec + GainLog2[B.Kind] - Eps) * (1 + Mu / 2048);
          Job.Bands[NB].Corr := 0.5;
        end;
        (* F.3.3: the position of the band's samples in the resolution *)
        if (B.Kind = BandHL) or (B.Kind = BandHH) then Job.Bands[NB].Right := 1 - (Rs.X0 and 1)
        else Job.Bands[NB].Right := Rs.X0 and 1;
        if (B.Kind = BandLH) or (B.Kind = BandHH) then Job.Bands[NB].Bottom := (1 - (Rs.Y0 and 1)) * LW
        else Job.Bands[NB].Bottom := (Rs.Y0 and 1) * LW;
        Job.Bands[NB].C := C;
        Job.Bands[NB].R := R;
        Job.Bands[NB].Mb := Mb;
        Job.Bands[NB].Roi := TC.RoiShift;
        Job.Bands[NB].LW := LW;
        for CI := 0 to B.Cbs.Count - 1 do
        begin
          Cb := TJpxCb(B.Cbs[CI]);
          if (Cb.X1 <= Cb.X0) or (Cb.Y1 <= Cb.Y0) or (Cb.NChunks = 0) then Continue;
          if Job.NJobs >= Length(Job.JobCb) then
          begin
            SetLength(Job.JobCb, Job.NJobs * 2 + 64);
            SetLength(Job.JobBand, Job.NJobs * 2 + 64);
          end;
          Job.JobCb[Job.NJobs] := Cb;
          Job.JobBand[Job.NJobs] := NB;
          Inc(Job.NJobs);
        end;
        Inc(NB);
      end;
    end;
  end;
  (* the code-blocks: in groups, one after the other without a runner *)
  if Assigned(HiParallel) and (Job.NJobs >= 8) then Job.NGroups := Min(Job.NJobs, 256)
  else Job.NGroups := 1;
  HiRunBands(JpxBlockGroup, @Job, Job.NGroups);
  (* the inverse transforms, one component a band *)
  Dj.Tile := @Job;
  Dj.Dec := Self;
  Dj.T := T;
  SetLength(Dj.Planes, FNComp);
  SetLength(Dj.PW, FNComp);
  SetLength(Dj.PH, FNComp);
  if Assigned(HiParallel) and (FNComp > 1) then HiRunBands(JpxDwtComp, @Dj, FNComp)
  else
    for C := 0 to FNComp - 1 do JpxDwtComp(@Dj, C);
  Planes := Dj.Planes;
  PW := Dj.PW;
  PH := Dj.PH;
end;

type
  TJpxWordArr = array of Word;
  TJpxWordArrs = array of TJpxWordArr;
  TJpxBytesArr = array of TBytes;
  TJpxBoolArr = array of Boolean;

  (* pdf18: a tile's component transform and level shift, in bands *)
  TJpxOutJob = record
    Planes: TSingleArrays;
    PW, PH: TIntArray;
    T: TJpxTile;
    Prec: TIntArray;
    CX0, CY0, CW, CH: TIntArray;
    Plane8: TJpxBytesArr;
    PlaneIx: TJpxWordArrs;
    IsIdx: TJpxBoolArr;
    ScaleLow, Rev: Boolean;
    NBand: Integer;
    (* jpx20: what the DC level shift adds to each component; the Part 2
       decorrelation matrix (NC x NC) *)
    Add: TIntArray;
    Mat: TSingleArray;
    NC: Integer;
  end;
  PJpxOutJob = ^TJpxOutJob;

(* jpx20: ISO 15444-2 J.3, an array-based decorrelation transform of band
   Band of the samples, in single precision as OpenJPEG's
   opj_mct_decode_custom (mct.c, BSD-2), each output rounded to the
   nearest integer (ties to even, as lrintf) *)
procedure JpxMctCustomBand(Ctx: Pointer; Band: Integer);
var
  Jb: PJpxOutJob;
  J, J0, J1, N, NC, C, K: Integer;
  X, R: TSingleArray;
  Acc, Pr: Single;
  D: Double;
begin
  Jb := PJpxOutJob(Ctx);
  NC := Jb^.NC;
  N := Jb^.PW[0] * Jb^.PH[0];
  J0 := Int64(N) * Band div Jb^.NBand;
  J1 := Int64(N) * (Band + 1) div Jb^.NBand;
  if J1 <= J0 then Exit;
  SetLength(X, NC);
  SetLength(R, NC);
  for J := J0 to J1 - 1 do
  begin
    for C := 0 to NC - 1 do X[C] := Jb^.Planes[C][J];
    for C := 0 to NC - 1 do
    begin
      Acc := 0;
      for K := 0 to NC - 1 do
      begin
        Pr := Jb^.Mat[C * NC + K] * X[K];
        Acc := Acc + Pr;
      end;
      R[C] := Acc;
    end;
    for C := 0 to NC - 1 do
    begin
      D := R[C];
      if not (D > -1E6) then D := -1E6;     (* NaN too *)
      if D > 1E6 then D := 1E6;
      Jb^.Planes[C][J] := Round(D);
    end;
  end;
end;

(* G.2: the inverse component transform of band Band of the samples *)
procedure JpxMctBand(Ctx: Pointer; Band: Integer);
var
  Jb: PJpxOutJob;
  J, J0, J1, N: Integer;
  Y0, Y1, Y2, G: Double;
  P0, P1, P2: PJpxSglBuf;
begin
  Jb := PJpxOutJob(Ctx);
  N := Jb^.PW[0] * Jb^.PH[0];
  J0 := Int64(N) * Band div Jb^.NBand;
  J1 := Int64(N) * (Band + 1) div Jb^.NBand;
  if J1 <= J0 then Exit;
  P0 := PJpxSglBuf(@Jb^.Planes[0][0]);
  P1 := PJpxSglBuf(@Jb^.Planes[1][0]);
  P2 := PJpxSglBuf(@Jb^.Planes[2][0]);
  if Jb^.Rev then
    for J := J0 to J1 - 1 do
    begin
      Y0 := P0^[J]; Y1 := P1^[J]; Y2 := P2^[J];
      G := Y0 - FloorSh(Y2 + Y1, 2);
      P0^[J] := G + Y2;
      P1^[J] := G;
      P2^[J] := G + Y1;
    end
  else
    for J := J0 to J1 - 1 do
    begin
      Y0 := P0^[J]; Y1 := P1^[J]; Y2 := P2^[J];
      P0^[J] := Y0 + 1.402 * Y2;
      P1^[J] := Y0 - 0.34413 * Y1 - 0.71414 * Y2;
      P2^[J] := Y0 + 1.772 * Y1;
    end;
end;

(* the DC level shift (G.1.2) of component C, into its plane *)
procedure JpxShiftComp(Ctx: Pointer; C: Integer);
var
  Jb: PJpxOutJob;
  TC: TJpxTileComp;
  Prec, Shift, MaxV, Half, X, Y, J, K, V, XA, XB, PWc, V1: Integer;
  F, F1: Double;
  Src: PJpxSglBuf;
  D8: PByteArray;
  DW: ^Word;
begin
  Jb := PJpxOutJob(Ctx);
  TC := TJpxTileComp(Jb^.T.Comps[C]);
  Prec := Jb^.Prec[C];
  Shift := Prec - 8;
  MaxV := (1 shl Prec) - 1;
  Half := Jb^.Add[C];       (* jpx20: 1 shl (Prec - 1), or a Part 2 offset *)
  PWc := Jb^.PW[C];
  if PWc <= 0 then Exit;
  (* the columns inside the component's plane *)
  XA := Max(0, Jb^.CX0[C] - TC.X0);
  XB := Min(PWc, Jb^.CW[C] + Jb^.CX0[C] - TC.X0);
  if XB <= XA then Exit;
  for Y := 0 to Jb^.PH[C] - 1 do
  begin
    J := TC.Y0 + Y - Jb^.CY0[C];
    if (J < 0) or (J >= Jb^.CH[C]) then Continue;
    Src := PJpxSglBuf(@Jb^.Planes[C][Y * PWc]);
    K := J * Jb^.CW[C] + TC.X0 - Jb^.CX0[C];
    if Jb^.IsIdx[C] then
    begin
      for X := XA to XB - 1 do
      begin
        F := Src^[X];
        if not (F > -1E6) then F := -1E6;     (* NaN too *)
        if F > 1E6 then F := 1E6;
        V := Trunc(F + 1000000.5) - 1000000 + Half;
        if V < 0 then V := 0;
        if V > MaxV then V := MaxV;
        if V > 65535 then V := 65535;
        DW := @Jb^.PlaneIx[C][K + X];
        DW^ := V;
      end;
      Continue;
    end;
    D8 := PByteArray(@Jb^.Plane8[C][0]);
    (* jpx19: the common 8-bit case two at a time (as below) *)
    if Jb^.ScaleLow and (Shift = 0) then
    begin
      X := XA;
      while X + 1 < XB do
      begin
        F := Src^[X];
        F1 := Src^[X + 1];
        if not (F > -1E6) then F := -1E6;
        if F > 1E6 then F := 1E6;
        if not (F1 > -1E6) then F1 := -1E6;
        if F1 > 1E6 then F1 := 1E6;
        V := Trunc(F + 1000000.5) - 1000000 + Half;
        V1 := Trunc(F1 + 1000000.5) - 1000000 + Half;
        if V < 0 then V := 0;
        if V > MaxV then V := MaxV;
        if V1 < 0 then V1 := 0;
        if V1 > MaxV then V1 := MaxV;
        D8^[K + X] := V;
        D8^[K + X + 1] := V1;
        Inc(X, 2);
      end;
      if X < XB then
      begin
        F := Src^[X];
        if not (F > -1E6) then F := -1E6;
        if F > 1E6 then F := 1E6;
        V := Trunc(F + 1000000.5) - 1000000 + Half;
        if V < 0 then V := 0;
        if V > MaxV then V := MaxV;
        D8^[K + X] := V;
      end;
      Continue;
    end;
    for X := XA to XB - 1 do
    begin
      F := Src^[X];
      if not (F > -1E6) then F := -1E6;     (* NaN too *)
      if F > 1E6 then F := 1E6;
      V := Trunc(F + 1000000.5) - 1000000;   (* floor(F + 1/2), F >= -1E6 *)
      (* signed samples are made unsigned the same way (ISO 32000-2
         7.4.9) *)
      Inc(V, Half);
      if V < 0 then V := 0;
      if V > MaxV then V := MaxV;
      if not Jb^.ScaleLow then
        (* pdf18: indices of an Indexed colour space as they are *)
        V := Min(V, 255)
      else if Shift > 0 then V := V shr Shift
      else if Shift < 0 then V := (V * 255 + MaxV div 2) div MaxV;
      D8^[K + X] := V;
    end;
  end;
end;

(* ---- jpx20: sYCC and e-sYCC to RGB, ported from OpenJPEG's
   src/bin/common/color.c (sycc_to_rgb, sycc444 / 422 / 420_to_rgb,
   color_esycc_to_rgb; BSD-2, Copyright (c) 2002-2014 Universite
   catholique de Louvain, (c) 2002-2014 Professor Benoit Macq, (c)
   2001-2003 David Janssens, (c) 2002-2003 Yannick Verschueren, (c)
   2003-2007 Francois-Olivier Devaux, (c) 2003-2014 Antonin Descampe, (c)
   2005 Herve Drolon, FreeImage Team),
   sample for sample: Y the luma samples (W x H), Cb / Cr the chroma
   (W12 wide), samples less Sub0 / Sub1 / Sub2 (the components' own
   values), Mode 444, 422 or 420; X0 / Y0 the image offset (odd: the
   first column / row without chroma) ---- *)
const
  JpxK1402: Double = 1.402;
  JpxK0344: Double = 0.344;
  JpxK0714: Double = 0.714;
  JpxK1772: Double = 1.772;

procedure JpxSyccToRgb(Mode, Prec, X0, Y0, W, H, W12: Integer; const Y, Cb, Cr: TJpxWordArr;
  Sub0, Sub1, Sub2: Integer; var R, G, B: TJpxWordArr);
var
  Offset, Upb, YI, CI, OI, NY, NO, I, J, OffX, OffY, LoopW, LoopH, NC: Integer;
  procedure Put(O, Yv, Cbv, Crv: Integer);
  var
    V: Integer;
  begin
    if (O < 0) or (O >= Length(R)) then Exit;
    Cbv := Cbv - Offset;
    Crv := Crv - Offset;
    V := Yv + Trunc(JpxK1402 * Crv);
    if V < 0 then V := 0 else if V > Upb then V := Upb;
    R[O] := V;
    V := Yv - Trunc(JpxK0344 * Cbv + JpxK0714 * Crv);
    if V < 0 then V := 0 else if V > Upb then V := Upb;
    G[O] := V;
    V := Yv + Trunc(JpxK1772 * Cbv);
    if V < 0 then V := 0 else if V > Upb then V := Upb;
    B[O] := V;
  end;
  function YAt(K: Integer): Integer;
  begin
    if (K >= 0) and (K < Length(Y)) then YAt := Y[K] - Sub0 else YAt := 0;
  end;
  function CbAt(K: Integer): Integer;
  begin
    if (K >= 0) and (K < NC) then CbAt := Cb[K] - Sub1 else CbAt := 0;
  end;
  function CrAt(K: Integer): Integer;
  begin
    if (K >= 0) and (K < NC) then CrAt := Cr[K] - Sub2 else CrAt := 0;
  end;
begin
  Offset := 1 shl (Prec - 1);
  Upb := (1 shl Prec) - 1;
  NC := Min(Length(Cb), Length(Cr));
  SetLength(R, Int64(W) * H);
  SetLength(G, Int64(W) * H);
  SetLength(B, Int64(W) * H);
  YI := 0;
  CI := 0;
  OI := 0;
  OffX := X0 and 1;
  LoopW := W - OffX;
  if Mode = 444 then
  begin
    for I := 0 to W * H - 1 do Put(I, YAt(I), CbAt(I), CrAt(I));
    Exit;
  end;
  if Mode = 422 then
  begin
    for I := 0 to H - 1 do
    begin
      if OffX > 0 then
      begin
        Put(OI, YAt(YI), 0, 0);
        Inc(YI); Inc(OI);
      end;
      J := 0;
      while J < (LoopW and not 1) do
      begin
        Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
        Inc(YI); Inc(OI);
        Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
        Inc(YI); Inc(OI);
        Inc(CI);
        Inc(J, 2);
      end;
      if J < LoopW then
      begin
        if J div 2 = W12 then Put(OI, YAt(YI), 0, 0)
        else Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
        Inc(YI); Inc(OI);
        if J div 2 < W12 then Inc(CI);
      end;
    end;
    Exit;
  end;
  (* 4:2:0 *)
  OffY := Y0 and 1;
  LoopH := H - OffY;
  if OffY > 0 then
    for J := 0 to W - 1 do
    begin
      Put(OI, YAt(YI), 0, 0);
      Inc(YI); Inc(OI);
    end;
  I := 0;
  while I < (LoopH and not 1) do
  begin
    NY := YI + W;
    NO := OI + W;
    if OffX > 0 then
    begin
      Put(OI, YAt(YI), 0, 0);
      Inc(YI); Inc(OI);
      Put(NO, YAt(NY), CbAt(CI), CrAt(CI));
      Inc(NY); Inc(NO);
    end;
    J := 0;
    while J < (LoopW and not 1) do
    begin
      Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
      Inc(YI); Inc(OI);
      Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
      Inc(YI); Inc(OI);
      Put(NO, YAt(NY), CbAt(CI), CrAt(CI));
      Inc(NY); Inc(NO);
      Put(NO, YAt(NY), CbAt(CI), CrAt(CI));
      Inc(NY); Inc(NO);
      Inc(CI);
      Inc(J, 2);
    end;
    if J < LoopW then
    begin
      if J div 2 = W12 then Put(OI, YAt(YI), 0, 0)
      else Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
      Inc(YI); Inc(OI);
      if J div 2 = W12 then Put(NO, YAt(NY), 0, 0)
      else Put(NO, YAt(NY), CbAt(CI), CrAt(CI));
      Inc(NY); Inc(NO);
      if J div 2 < W12 then Inc(CI);
    end;
    Inc(YI, W);
    Inc(OI, W);
    Inc(I, 2);
  end;
  if I < LoopH then
  begin
    if OffX > 0 then
    begin
      Put(OI, YAt(YI), 0, 0);
      Inc(YI); Inc(OI);
    end;
    J := 0;
    while J < (LoopW and not 1) do
    begin
      Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
      Inc(YI); Inc(OI);
      Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
      Inc(YI); Inc(OI);
      Inc(CI);
      Inc(J, 2);
    end;
    if J < LoopW then
    begin
      if J div 2 = W12 then Put(OI, YAt(YI), 0, 0)
      else Put(OI, YAt(YI), CbAt(CI), CrAt(CI));
    end;
  end;
end;

const
  JpxE1: Single = 0.0000368;
  JpxE2: Single = 1.40199;
  JpxE3: Single = 1.0003;
  JpxE4: Single = 0.344125;
  JpxE5: Single = 0.7141128;
  JpxE6: Single = 0.999823;
  JpxE7: Single = 1.77204;
  JpxE8: Single = 0.000008;
  JpxHalfS: Single = 0.5;

(* e-sYCC, in single precision as color_esycc_to_rgb; Sg1 / Sg2: signed
   chroma (not made signed) *)
procedure JpxEsyccToRgb(Prec: Integer; const Y, Cb, Cr: TJpxWordArr; Sub0, Sub1, Sub2: Integer;
  Sg1, Sg2: Boolean; var R, G, B: TJpxWordArr);
var
  I, N, Flip, MaxV, Yv, Cbv, Crv, V: Integer;
  A, T, Fy, Fb, Fr: Single;
begin
  Flip := 1 shl (Prec - 1);
  MaxV := (1 shl Prec) - 1;
  N := Min(Length(Y), Min(Length(Cb), Length(Cr)));
  SetLength(R, Length(Y));
  SetLength(G, Length(Y));
  SetLength(B, Length(Y));
  for I := 0 to N - 1 do
  begin
    Yv := Y[I] - Sub0;
    Cbv := Cb[I] - Sub1;
    Crv := Cr[I] - Sub2;
    if not Sg1 then Dec(Cbv, Flip);
    if not Sg2 then Dec(Crv, Flip);
    Fy := Yv;
    Fb := Cbv;
    Fr := Crv;
    T := JpxE1 * Fb;
    A := Fy - T;
    T := JpxE2 * Fr;
    A := A + T;
    A := A + JpxHalfS;
    V := Trunc(A);
    if V > MaxV then V := MaxV else if V < 0 then V := 0;
    R[I] := V;
    A := JpxE3 * Fy;
    T := JpxE4 * Fb;
    A := A - T;
    T := JpxE5 * Fr;
    A := A - T;
    A := A + JpxHalfS;
    V := Trunc(A);
    if V > MaxV then V := MaxV else if V < 0 then V := 0;
    G[I] := V;
    A := JpxE6 * Fy;
    T := JpxE7 * Fb;
    A := A + T;
    T := JpxE8 * Fr;
    A := A - T;
    A := A + JpxHalfS;
    V := Trunc(A);
    if V > MaxV then V := MaxV else if V < 0 then V := 0;
    B[I] := V;
  end;
end;
(* ---- end jpx20 ---- *)

procedure TJpxDecoder.Decode(const Data: TBytes);
var
  I, C, X, Y, IW, IH, NC, K, NChan, O, Sx: Integer;
  T: TJpxTile;
  Planes: TSingleArrays;
  PW, PH: TIntArray;
  Out_: TBytes;
  CodeS, CodeE: Integer;
  (* pdf18: the components' planes over the whole image *)
  CX0, CY0, CW, CH: TIntArray;
  Plane8: TJpxBytesArr;
  PlaneIx: TJpxWordArrs;
  IsIdx: TJpxBoolArr;
  Oj: TJpxOutJob;
  ColIx: array of TIntArray;
  ColId: TJpxBoolArr;
  Sp: PByteArray;
  Dp: PByte;
  Cp: PJpxIntBuf;
  PrevRow: TIntArray;
  Same: Boolean;
  SrcRow: TIntArray;
  ChComp, ChPal, Order: TIntArray;
  Used: array of Boolean;
  (* palette *)
  PalN, PalNE: Integer;
  PalBits: TIntArray;
  Pal: array of TIntArray;      (* 8-bit entries *)
  CmapComp, CmapType, CmapCol: TIntArray;
  NCmap: Integer;
  (* pdf18: channel definitions *)
  NCdef: Integer;
  CdefCn, CdefTyp, CdefAsoc: TIntArray;
  (* jpx19: the colour specification chosen (JPX: the highest
     precedence; JP2: the first), the file's brand, the first
     compositing layer / codestream header box seen *)
  ColrPrec, ColrLevel: Integer;
  IsJpxBrand, SeenJplh, SeenJpch, HasFtbl: Boolean;
  (* jpx20: the CIELab box's parameters (LabQ < 0: none); sYCC *)
  LabQ, LabN, Ycc, Cs: Integer;
  YP: array[0..2] of Integer;     (* the components of Y, Cb, Cr *)
  (* a palette entry of Bits bits (the top bit a sign), as 8 bits *)
  function PalEntry(Bp, Bits: Integer; Sg: Boolean): Integer;
  var
    NB, KK: Integer;
    R, Mx: Int64;
  begin
    NB := (Bits + 7) div 8;
    R := 0;
    for KK := 0 to NB - 1 do
      if Bp + KK < Length(Data) then R := (R shl 8) or Data[Bp + KK] else R := R shl 8;
    if Bits < 63 then R := R and ((Int64(1) shl Bits) - 1);
    if Sg then
    begin
      (* two's complement, then offset by half the range *)
      if (R and (Int64(1) shl (Bits - 1))) <> 0 then R := R - (Int64(1) shl Bits);
      R := R + (Int64(1) shl (Bits - 1));
    end;
    Mx := (Int64(1) shl Bits) - 1;
    if R < 0 then R := 0;
    if R > Mx then R := Mx;
    if Bits > 8 then R := R shr (Bits - 8)
    else if Bits < 8 then R := (R * 255 + Mx div 2) div Mx;
    PalEntry := Integer(R);
  end;
  (* jpx19: a colr box (I.5.3.3, and ISO 15444-2 M.11.7.2): the
     enumerated space, or an ICC profile's (the colour space signature of
     its header) as 17 grey, 16 sRGB, 12 CMYK; Level 0 for the jp2h box,
     1 for a compositing layer's (used only without the former) *)
  procedure ReadColr(Q, N, Level: Integer);
  var
    Meth, Prec, Cs, Nc: Integer;
  begin
    if N < 3 then Exit;
    Meth := Data[Q];
    Prec := ShortInt(Data[Q + 1]);
    Cs := 0;
    if (Meth = 1) and (N >= 7) then
      Cs := Integer(U32(Data, Q + 3) and $FFFF)
    else if ((Meth = 2) or (Meth = 3)) and (N >= 3 + 20) then
    begin
      (* the profile's data colour space, bytes 16..19 of its header *)
      Nc := Integer(U32(Data, Q + 3 + 16));
      if Nc = $47524159 then Cs := 17                (* 'GRAY' *)
      else if Nc = $52474220 then Cs := 16           (* 'RGB ' *)
      else if Nc = $434D594B then Cs := 12;          (* 'CMYK' *)
    end;
    if Cs = 0 then Exit;        (* vendor colour (method 4), other ICC *)
    if (ColrLevel < 0) or (Level < ColrLevel) or
      ((Level = ColrLevel) and IsJpxBrand and (Prec > ColrPrec)) then
    begin
      Img.ColorSpace := Cs;
      ColrPrec := Prec;
      ColrLevel := Level;
      (* jpx20: the CIELab parameters, if any *)
      LabQ := -1;
      if Cs = 14 then
      begin
        LabQ := Q + 7;
        LabN := N - 7;
      end;
    end;
  end;
  procedure ParseBoxes(S, E, Level: Integer);
  var
    Q, BL, BT, HS, KK, JJ, Bp: Integer;
  begin
    Q := S;
    while Q + 8 <= E do
    begin
      HS := 8;
      BL := Integer(Min(Int64(MaxInt), U32(Data, Q)));
      BT := Integer(U32(Data, Q + 4));
      if U32(Data, Q) = 1 then
      begin
        BL := Integer(Min(Int64(MaxInt), U32(Data, Q + 12)));
        HS := 16;
      end
      else if U32(Data, Q) = 0 then
        BL := E - Q;
      if BL < HS then JpxFail('invalid box');
      if BL > E - Q then BL := E - Q;
      case BT of
        $6A703268: ParseBoxes(Q + HS, Min(E, Q + BL), 0);   (* jp2h *)
        (* ---- jpx19: JPX (ISO 15444-2 Annex M) files: the brand, the
           first compositing layer's colour group and the first
           codestream header (its palette / channels for codestream 0);
           other boxes (rreq, res, xml, uuid, asoc, ...) are skipped ---- *)
        $66747970:                                          (* ftyp *)
          if (BL >= HS + 4) and (U32(Data, Q + HS) = $6A707820) then IsJpxBrand := True
          else if BL >= HS + 8 then
            for KK := 0 to (BL - HS - 8) div 4 - 1 do
              if U32(Data, Q + HS + 8 + 4 * KK) = $6A707820 then IsJpxBrand := True;
        $6A706C68:                                          (* jplh *)
          if not SeenJplh then
          begin
            SeenJplh := True;
            ParseBoxes(Q + HS, Min(E, Q + BL), 1);
          end;
        $63677270:                                          (* cgrp *)
          if Level = 1 then ParseBoxes(Q + HS, Min(E, Q + BL), 1);
        $6A706368:                                          (* jpch *)
          if not SeenJpch then
          begin
            SeenJpch := True;
            ParseBoxes(Q + HS, Min(E, Q + BL), 2);
          end;
        $6674626C: HasFtbl := True;                         (* ftbl *)
        $636F6C72:                                          (* colr *)
          if Level <> 2 then ReadColr(Q + HS, BL - HS, Level);
        (* ---- end jpx19 ---- *)
        $70636C72:                                          (* pclr *)
          begin
            if BL < HS + 3 then JpxFail('invalid palette');
            PalNE := U16(Data, Q + HS);
            PalN := Data[Q + HS + 2];
            if (PalNE < 1) or (PalNE > 1024) or (BL < HS + 3 + PalN) then JpxFail('invalid palette');
            SetLength(PalBits, PalN);
            for KK := 0 to PalN - 1 do PalBits[KK] := (Data[Q + HS + 3 + KK] and $7F) + 1;
            SetLength(Pal, PalN);
            for KK := 0 to PalN - 1 do SetLength(Pal[KK], PalNE);
            Bp := Q + HS + 3 + PalN;
            (* pdf18: entries of any depth up to 38 bits, signed ones *)
            for JJ := 0 to PalNE - 1 do
              for KK := 0 to PalN - 1 do
              begin
                Pal[KK][JJ] := PalEntry(Bp, PalBits[KK], (Data[Q + HS + 3 + KK] and $80) <> 0);
                Inc(Bp, (PalBits[KK] + 7) div 8);
              end;
          end;
        $636D6170:                                          (* cmap *)
          begin
            NCmap := (BL - HS) div 4;
            SetLength(CmapComp, NCmap);
            SetLength(CmapType, NCmap);
            SetLength(CmapCol, NCmap);
            for KK := 0 to NCmap - 1 do
            begin
              CmapComp[KK] := U16(Data, Q + HS + 4 * KK);
              CmapType[KK] := Data[Q + HS + 4 * KK + 2];
              CmapCol[KK] := Data[Q + HS + 4 * KK + 3];
            end;
          end;
        $63646566:                                          (* pdf18: cdef *)
          if BL >= HS + 2 then
          begin
            NCdef := Min(U16(Data, Q + HS), (BL - HS - 2) div 6);
            SetLength(CdefCn, NCdef);
            SetLength(CdefTyp, NCdef);
            SetLength(CdefAsoc, NCdef);
            for KK := 0 to NCdef - 1 do
            begin
              CdefCn[KK] := U16(Data, Q + HS + 2 + 6 * KK);
              CdefTyp[KK] := U16(Data, Q + HS + 4 + 6 * KK);
              CdefAsoc[KK] := U16(Data, Q + HS + 6 + 6 * KK);
            end;
          end;
        $6A703263:                                          (* jp2c *)
          if (CodeS < 0) and (Level = 0) then
          begin
            CodeS := Q + HS;
            CodeE := Min(E, Q + BL);
          end;
      end;
      Inc(Q, BL);
    end;
  end;
  (* jpx20: the L*, a*, b* ranges as OpenJPEG's color_cielab_to_rgb
     (color.c, BSD-2) has them: RL, OL, RA, OA, RB, OB, IL of the box,
     else ranges 100, 170, 200 with offsets 0, 2^(p-1), 2^(p-2) + 2^(p-3) *)
  procedure SetLab;
  var
    KK: Integer;
    Rg, Of_: array[0..2] of Double;
    Mx: Double;
  begin
    Img.LabIllum := $00443530;
    Rg[0] := 100;
    Rg[1] := 170;
    Rg[2] := 200;
    Of_[0] := 0;
    Of_[1] := 0;
    Of_[2] := 0;
    if FNComp >= 3 then
    begin
      Of_[1] := Power(2, FComps[1].Precision - 1);
      Of_[2] := Power(2, FComps[2].Precision - 2) + Power(2, FComps[2].Precision - 3);
    end;
    if (LabQ >= 0) and (LabN >= 28) then
    begin
      for KK := 0 to 2 do
      begin
        Rg[KK] := U32(Data, LabQ + 8 * KK);
        Of_[KK] := U32(Data, LabQ + 8 * KK + 4);
      end;
      Img.LabIllum := Cardinal(U32(Data, LabQ + 24));
    end;
    for KK := 0 to 2 do
    begin
      Mx := Power(2, FComps[Min(KK, FNComp - 1)].Precision) - 1;
      Img.LabMin[KK] := -(Rg[KK] * Of_[KK]) / Mx;
      Img.LabMax[KK] := Img.LabMin[KK] + Rg[KK];
    end;
  end;
  (* jpx20: components 0 - 2 (full precision) to RGB, as 8-bit samples on
     component 0's grid *)
  procedure YccToRgb;
  var
    RR, GG, BB, Pl: TJpxWordArr;
    KK, JJ, Pr, Sh, MxV, VV, C0, CC: Integer;
    Sub: array[0..2] of Integer;
  begin
    C0 := YP[0];
    Pr := FComps[C0].Precision;
    for KK := 0 to 2 do
      Sub[KK] := Ord(FComps[YP[KK]].Signed) * (1 shl (FComps[YP[KK]].Precision - 1));
    if Ycc = 24 then
      JpxEsyccToRgb(Pr, PlaneIx[YP[0]], PlaneIx[YP[1]], PlaneIx[YP[2]], Sub[0], Sub[1], Sub[2],
        FComps[YP[1]].Signed, FComps[YP[2]].Signed, RR, GG, BB)
    else
      JpxSyccToRgb(Ycc, Pr, FXOsiz, FYOsiz, CW[C0], CH[C0], CW[YP[1]], PlaneIx[YP[0]], PlaneIx[YP[1]],
        PlaneIx[YP[2]], Sub[0], Sub[1], Sub[2], RR, GG, BB);
    Sh := Pr - 8;
    MxV := (1 shl Pr) - 1;
    for KK := 0 to 2 do
    begin
      case KK of
        0: Pl := RR;
        1: Pl := GG;
      else
        Pl := BB;
      end;
      CC := YP[KK];
      SetLength(Plane8[CC], Length(Pl));
      for JJ := 0 to High(Pl) do
      begin
        VV := Pl[JJ];
        if not ScaleLow then VV := Min(VV, 255)
        else if Sh > 0 then VV := VV shr Sh
        else if Sh < 0 then VV := (VV * 255 + MxV div 2) div MxV;
        Plane8[CC][JJ] := VV;
      end;
      PlaneIx[CC] := nil;
      IsIdx[CC] := False;
    end;
    for KK := 0 to 2 do
    begin
      CC := YP[KK];
      if CC = C0 then Continue;
      FComps[CC].XR := FComps[C0].XR;
      FComps[CC].YR := FComps[C0].YR;
      CX0[CC] := CX0[C0];
      CY0[CC] := CY0[C0];
      CW[CC] := CW[C0];
      CH[CC] := CH[C0];
    end;
    Img.ColorSpace := 16;
  end;
  (* pdf18: I.5.3.6: colour channels by association, then opacity, then
     the rest; False when the box does not describe the channels *)
  function CdefOrder: Boolean;
  var
    KK, JJ, Best, N: Integer;
  begin
    CdefOrder := False;
    if (NCdef = 0) or (NCdef > NChan) then Exit;
    for KK := 0 to NCdef - 1 do
      if CdefCn[KK] >= NChan then Exit;
    SetLength(Order, NChan);
    SetLength(Used, NChan);
    for KK := 0 to NChan - 1 do Used[KK] := False;
    N := 0;
    (* colour channels, by Asoc *)
    repeat
      Best := -1;
      for KK := 0 to NCdef - 1 do
        if (CdefTyp[KK] = 0) and not Used[CdefCn[KK]] and (CdefAsoc[KK] >= 1) and (CdefAsoc[KK] < 65535) then
          if (Best < 0) or (CdefAsoc[KK] < CdefAsoc[Best]) then Best := KK;
      if Best >= 0 then
      begin
        Used[CdefCn[Best]] := True;
        Order[N] := CdefCn[Best];
        Inc(N);
      end;
    until Best < 0;
    for KK := 0 to NCdef - 1 do
      if (CdefTyp[KK] = 0) and not Used[CdefCn[KK]] then
      begin
        Used[CdefCn[KK]] := True;
        Order[N] := CdefCn[KK];
        Inc(N);
      end;
    for KK := 0 to NCdef - 1 do
      if ((CdefTyp[KK] = 1) or (CdefTyp[KK] = 2)) and not Used[CdefCn[KK]] then
      begin
        Used[CdefCn[KK]] := True;
        if Img.AlphaChannel < 0 then
        begin
          Img.AlphaChannel := N;
          Img.AlphaPremultiplied := CdefTyp[KK] = 2;
        end;
        Order[N] := CdefCn[KK];
        Inc(N);
      end;
    for JJ := 0 to NChan - 1 do
      if not Used[JJ] then
      begin
        Order[N] := JJ;
        Inc(N);
      end;
    CdefOrder := True;
  end;
begin
  FData := Data;
  PalN := 0;
  NCmap := 0;
  NCdef := 0;
  CodeS := -1;
  CodeE := -1;
  Img.AlphaChannel := -1;
  Img.AlphaPremultiplied := False;
  ColrPrec := 0;
  LabQ := -1;
  LabN := 0;
  ColrLevel := -1;
  IsJpxBrand := False;
  SeenJplh := False;
  SeenJpch := False;
  HasFtbl := False;
  if Length(Data) < 4 then JpxFail('no data');
  if U16(Data, 0) = $FF4F then
  begin
    CodeS := 0;
    CodeE := Length(Data);
  end
  else
    ParseBoxes(0, Length(Data), 0);
  (* jpx19: a codestream in fragments (ISO 15444-2 M.11.3, ftbl) *)
  if (CodeS < 0) and HasFtbl then JpxFail('unsupported fragmented codestream (ftbl)');
  if CodeS < 0 then JpxFail('no codestream');
  ParseCodestream(CodeS, CodeE);
  if not FHaveSiz then JpxFail('no SIZ marker');
  if Img.ColorSpace = 14 then SetLab;
  IW := FXsiz - FXOsiz;
  IH := FYsiz - FYOsiz;
  NC := FNComp;
  if Int64(IW) * IH * NC > 400 * 1000 * 1000 then JpxFail('image too large');
  if not (ApplyPalette and (PalN > 0) and (NCmap > 0)) then NCmap := 0;
  (* jpx20: sYCC / e-sYCC to convert (as pdf.js / OpenJPEG): 3
     components with the chroma subsampled taken for sYCC when the file
     says another space; 4:4:4, 4:2:2 and 4:2:0 sYCC; e-sYCC of
     components all of one size *)
  Ycc := 0;
  (* the colour channels 1 - 3 a cdef box names (as OpenJPEG reorders the
     components before it converts them) *)
  for C := 0 to 2 do YP[C] := C;
  for I := 0 to NCdef - 1 do
    if (CdefTyp[I] = 0) and (CdefAsoc[I] >= 1) and (CdefAsoc[I] <= 3) and (CdefCn[I] < NC) then
      YP[CdefAsoc[I] - 1] := CdefCn[I];
  if (YP[0] = YP[1]) or (YP[0] = YP[2]) or (YP[1] = YP[2]) then
    for C := 0 to 2 do YP[C] := C;
  if ConvertYcc and (NCmap = 0) and (NC >= 3) and not (Keep4 and (NC = 4)) and not FMctOn then
  begin
    X := YP[0];
    Y := YP[1];
    K := YP[2];
    Cs := Img.ColorSpace;
    if (Cs <> 18) and (NC = 3) and (FComps[X].XR = FComps[X].YR) and (FComps[Y].XR <> 1) then Cs := 18;
    if FComps[X].Precision > 16 then Cs := 0;
    if Cs = 18 then
    begin
      if (FComps[X].XR = 1) and (FComps[X].YR = 1) and (FComps[Y].XR = 2) and (FComps[K].XR = 2) then
      begin
        if (FComps[Y].YR = 2) and (FComps[K].YR = 2) then Ycc := 420
        else if (FComps[Y].YR = 1) and (FComps[K].YR = 1) then Ycc := 422;
      end
      else if (FComps[X].XR = 1) and (FComps[X].YR = 1) and (FComps[Y].XR = 1) and (FComps[Y].YR = 1) and
        (FComps[K].XR = 1) and (FComps[K].YR = 1) then Ycc := 444;
    end
    else if (Cs = 24) and (FComps[Y].XR = FComps[X].XR) and (FComps[K].XR = FComps[X].XR) and
      (FComps[Y].YR = FComps[X].YR) and (FComps[K].YR = FComps[X].YR) then Ycc := 24;
  end;
  (* the components' own sample grids (B.2) *)
  SetLength(CX0, NC);
  SetLength(CY0, NC);
  SetLength(CW, NC);
  SetLength(CH, NC);
  SetLength(Plane8, NC);
  SetLength(PlaneIx, NC);
  SetLength(IsIdx, NC);
  for C := 0 to NC - 1 do
  begin
    CX0[C] := CeilDiv(FXOsiz, FComps[C].XR);
    CY0[C] := CeilDiv(FYOsiz, FComps[C].YR);
    CW[C] := Max(1, CeilDiv(FXsiz, FComps[C].XR) - CX0[C]);
    CH[C] := Max(1, CeilDiv(FYsiz, FComps[C].YR) - CY0[C]);
    IsIdx[C] := False;
    for I := 0 to NCmap - 1 do
      if (CmapComp[I] = C) and (CmapType[I] = 1) then IsIdx[C] := True;
    if (Ycc <> 0) and ((C = YP[0]) or (C = YP[1]) or (C = YP[2])) then
      IsIdx[C] := True;   (* jpx20: full precision *)
    if IsIdx[C] then
    begin
      SetLength(PlaneIx[C], Int64(CW[C]) * CH[C]);
      FillChar(PlaneIx[C][0], Length(PlaneIx[C]) * SizeOf(Word), 0);
    end
    else
      SetLength(Plane8[C], Int64(CW[C]) * CH[C]);
  end;
  SetLength(Oj.Prec, NC);
  for C := 0 to NC - 1 do Oj.Prec[C] := FComps[C].Precision;
  Oj.CX0 := CX0;
  Oj.CY0 := CY0;
  Oj.CW := CW;
  Oj.CH := CH;
  Oj.Plane8 := Plane8;
  Oj.PlaneIx := PlaneIx;
  Oj.IsIdx := IsIdx;
  Oj.ScaleLow := ScaleLow;
  Oj.NBand := 1;
  SetLength(Oj.Add, NC);
  ResolveMct;
  for I := 0 to FTiles.Count - 1 do
  begin
    T := TJpxTile(FTiles[I]);
    if not T.Built then Continue;
    DecodeTile(T, Planes, PW, PH);
    Oj.Planes := Planes;
    Oj.PW := PW;
    Oj.PH := PH;
    Oj.T := T;
    (* jpx20: the Part 2 transform of the MCO marker and its offsets in
       place of the DC level shift *)
    for C := 0 to NC - 1 do Oj.Add[C] := 1 shl (FComps[C].Precision - 1);
    if (T.Cod.MCT = 2) and FMctOn then
    begin
      for C := 0 to NC - 1 do
      begin
        Oj.Add[C] := FMctOff[C];
        if FComps[C].Signed then Inc(Oj.Add[C], 1 shl (FComps[C].Precision - 1));
      end;
      if FMctMat <> nil then
      begin
        for C := 1 to NC - 1 do
          if (PW[C] <> PW[0]) or (PH[C] <> PH[0]) then
            JpxFail('unsupported Part 2 component transform of components of different sizes');
        Oj.Mat := FMctMat;
        Oj.NC := NC;
        if Assigned(HiParallel) and (Int64(PW[0]) * PH[0] >= 65536) then Oj.NBand := 16 else Oj.NBand := 1;
        HiRunBands(JpxMctCustomBand, @Oj, Oj.NBand);
      end;
    end;
    (* G.2: the inverse component transform *)
    if (T.Cod.MCT = 1) and (NC >= 3) and (PW[0] = PW[1]) and (PW[0] = PW[2]) and (PH[0] = PH[1]) and
      (PH[0] = PH[2]) then
    begin
      Oj.Rev := TJpxTileComp(T.Comps[0]).Cod.Reversible;
      if Assigned(HiParallel) and (Int64(PW[0]) * PH[0] >= 65536) then Oj.NBand := 16 else Oj.NBand := 1;
      HiRunBands(JpxMctBand, @Oj, Oj.NBand);
    end;
    if Assigned(HiParallel) and (NC > 1) then HiRunBands(JpxShiftComp, @Oj, NC)
    else
      for C := 0 to NC - 1 do JpxShiftComp(@Oj, C);
    Oj.Planes := nil;
    Planes := nil;
  end;
  if Ycc <> 0 then YccToRgb;
  (* the channels: the components, or the palette's (pclr / cmap) *)
  if NCmap > 0 then
  begin
    Img.HasPalette := True;
    NChan := NCmap;
    SetLength(ChComp, NChan);
    SetLength(ChPal, NChan);
    for I := 0 to NChan - 1 do
    begin
      ChComp[I] := Max(0, Min(NC - 1, CmapComp[I]));
      if (CmapType[I] = 1) and (CmapCol[I] < PalN) and IsIdx[ChComp[I]] then ChPal[I] := CmapCol[I]
      else ChPal[I] := -1;
      (* a direct channel of an index component: its indices *)
      if (ChPal[I] < 0) and IsIdx[ChComp[I]] then ChPal[I] := -2;
    end;
  end
  else
  begin
    NChan := NC;
    SetLength(ChComp, NChan);
    SetLength(ChPal, NChan);
    for I := 0 to NChan - 1 do
    begin
      ChComp[I] := I;
      ChPal[I] := -1;
    end;
  end;
  if not CdefOrder then
  begin
    SetLength(Order, NChan);
    for I := 0 to NChan - 1 do Order[I] := I;
  end;
  (* the reference grid: each point takes the sample of its component
     that covers it *)
  SetLength(ColIx, NC);
  SetLength(ColId, NC);
  SetLength(SrcRow, NC);
  for C := 0 to NC - 1 do
  begin
    SetLength(ColIx[C], IW);
    ColId[C] := (IW > 0) and (CW[C] >= IW);
    for X := 0 to IW - 1 do
    begin
      ColIx[C][X] := Max(0, Min(CW[C] - 1, (CeilDiv(FXOsiz + X + 1, FComps[C].XR) - 1) - CX0[C]));
      if ColIx[C][X] <> X then ColId[C] := False;
    end;
  end;
  SetLength(Out_, Int64(IW) * IH * NChan);
  SetLength(PrevRow, NC);
  for Y := 0 to IH - 1 do
  begin
    Same := Y > 0;
    for C := 0 to NC - 1 do
    begin
      SrcRow[C] := Max(0, Min(CH[C] - 1, (CeilDiv(FYOsiz + Y + 1, FComps[C].YR) - 1) - CY0[C])) * CW[C];
      if SrcRow[C] <> PrevRow[C] then Same := False;
      PrevRow[C] := SrcRow[C];
    end;
    (* jpx19: a row of the reference grid on the same component rows as
       the one above (subsampled components): a copy of it *)
    if Same then
    begin
      Move(Out_[(Int64(Y) - 1) * IW * NChan], Out_[Int64(Y) * IW * NChan], Int64(IW) * NChan);
      Continue;
    end;
    for O := 0 to NChan - 1 do
    begin
      I := Order[O];
      C := ChComp[I];
      K := (Int64(Y) * IW) * NChan + O;
      if ChPal[I] >= 0 then
        for X := 0 to IW - 1 do
        begin
          Sx := PlaneIx[C][SrcRow[C] + ColIx[C][X]];
          if Sx >= PalNE then Sx := PalNE - 1;
          Out_[K] := Pal[ChPal[I]][Sx];
          Inc(K, NChan);
        end
      else if ChPal[I] = -2 then
        for X := 0 to IW - 1 do
        begin
          Out_[K] := Min(255, PlaneIx[C][SrcRow[C] + ColIx[C][X]]);
          Inc(K, NChan);
        end
      else if ColId[C] then
      begin
        (* jpx19: a component on the full grid, row by row *)
        Sp := @Plane8[C][SrcRow[C]];
        Dp := @Out_[K];
        for X := 0 to IW - 1 do
        begin
          Dp^ := Sp^[X];
          Inc(Dp, NChan);
        end;
      end
      else
      begin
        Sp := @Plane8[C][SrcRow[C]];
        Cp := @ColIx[C][0];
        Dp := @Out_[K];
        for X := 0 to IW - 1 do
        begin
          Dp^ := Sp^[Cp^[X]];
          Inc(Dp, NChan);
        end;
      end;
    end;
  end;
  Img.NComp := NChan;
  Img.Data := Out_;
  Img.Width := IW;
  Img.Height := IH;
end;

function JpxDecode(const Data: TBytes): TJpxImage;
begin
  Result := JpxDecodeEx(Data, True, True);
end;

function JpxDecodeEx(const Data: TBytes; ApplyPalette, ScaleLow: Boolean): TJpxImage;
begin
  Result := JpxDecodeEx2(Data, ApplyPalette, ScaleLow, False, False);
end;

function JpxDecodeEx2(const Data: TBytes; ApplyPalette, ScaleLow, ConvertYcc, Keep4: Boolean): TJpxImage;
var
  D: TJpxDecoder;
begin
  D := TJpxDecoder.Create;
  D.ApplyPalette := ApplyPalette;
  D.ScaleLow := ScaleLow;
  D.ConvertYcc := ConvertYcc;
  D.Keep4 := Keep4;
  try
    D.Img := TJpxImage.Create;
    try
      D.Decode(Data);
    except
      on E: EJpx do
      begin
        D.Img.Free;
        raise;
      end;
      on E: Exception do
      begin
        D.Img.Free;
        raise EJpx.Create('JPEG 2000: ' + E.Message);
      end;
    end;
    Result := D.Img;
  finally
    D.Free;
  end;
end;

initialization
  JpxInitTables;   (* pdf18 *)
end.
