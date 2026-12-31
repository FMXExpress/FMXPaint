unit ImgPdfCcitt;

(*
  FMXPaint - pdf15: CCITT fax decoding (ITU-T T.4 Group 3 one- and
  two-dimensional, T.6 Group 4) for PDF's CCITTFaxDecode filter and for
  JBIG2's MMR-coded regions (ImgPdfJbig2).

  Adapted from pdf.js src/core/ccitt.js (v4.0.379), Copyright 2012 Mozilla
  Foundation, Apache License 2.0, itself a port of XPDF's decoder made
  available under the Apache 2.0 licence by Glyph & Cog, LLC
  (Copyright 1996-2003). The code tables are those of T.4 tables 1-4.

  All CCITTFaxDecode parameters: K (< 0 pure 2-D, 0 pure 1-D, > 0 mixed),
  EndOfLine, EncodedByteAlign, Columns, Rows, EndOfBlock, BlackIs1;
  DamagedRowsBeforeError is accepted (damaged rows are always tolerated:
  a bad code ends the row with white, as pdf.js and xpdf do).

  Output: rows of (Columns + 7) div 8 bytes, the most significant bit
  first, 1 = white unless BlackIs1 (so it reads as a DeviceGray 1-bit
  image without a /Decode array).

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils;

type
  TCcittParams = record
    K: Integer;
    EndOfLine: Boolean;
    EncodedByteAlign: Boolean;
    Columns: Integer;
    Rows: Integer;
    EndOfBlock: Boolean;
    BlackIs1: Boolean;
  end;

  TCcLineArray = array of Integer;

  (* the decoder reads Data[Pos .. EndPos - 1] *)
  TCcittDecoder = class
  private
    FData: TBytes;
    FPos, FEnd: Integer;
    FEof, FErr, FRowsDone, FNextLine2D: Boolean;
    FEncoding, FColumns, FRows, FRow: Integer;
    FEoLine, FByteAlign, FEoBlock, FBlack: Boolean;
    FCodingLine, FRefLine: TCcLineArray;
    FCodingPos, FInputBits, FOutputBits: Integer;
    FInputBuf: Cardinal;
    function NextByte: Integer;
    procedure AddPixels(A1, BlackPixels: Integer);
    procedure AddPixelsNeg(A1, BlackPixels: Integer);
    function GetTwoDimCode: Integer;
    function GetWhiteCode: Integer;
    function GetBlackCode: Integer;
    function LookBits(N: Integer): Integer;
    procedure EatBits(N: Integer);
  public
    constructor Create(const Data: TBytes; StartPos, EndPos: Integer; const P: TCcittParams);
    (* the next output byte, or -1 at the end *)
    function ReadNextChar: Integer;
    (* the position after the last byte the decoder used (bytes it has
       read ahead and not consumed are given back) *)
    function ConsumedPos: Integer;
    (* after the last row of a T.6 block: reads the second EOL of an EOFB *)
    procedure SkipEOFB;
    property Pos: Integer read FPos;
  end;

function DefaultCcittParams: TCcittParams;
(* decodes a whole stream; stops after Rows rows when Rows > 0 *)
function PdfCcittDecode(const Data: TBytes; const P: TCcittParams): TBytes;

implementation

const
  CcEOL = -2;
  CcEOF = -1;
  TwoDimPass = 0;
  TwoDimHoriz = 1;
  TwoDimVert0 = 2;
  TwoDimVertR1 = 3;
  TwoDimVertL1 = 4;
  TwoDimVertR2 = 5;
  TwoDimVertL2 = 6;
  TwoDimVertR3 = 7;
  TwoDimVertL3 = 8;

type
  TCcCode = record
    L, C: SmallInt;
  end;

const
  CcTwoDimTable: array[0..127] of TCcCode = (
    (L:-1;C:-1), (L:-1;C:-1), (L:7;C:8), (L:7;C:7), (L:6;C:6), (L:6;C:6),
    (L:6;C:5), (L:6;C:5), (L:4;C:0), (L:4;C:0), (L:4;C:0), (L:4;C:0),
    (L:4;C:0), (L:4;C:0), (L:4;C:0), (L:4;C:0), (L:3;C:1), (L:3;C:1),
    (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1),
    (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1),
    (L:3;C:1), (L:3;C:1), (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4),
    (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4),
    (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4),
    (L:3;C:3), (L:3;C:3), (L:3;C:3), (L:3;C:3), (L:3;C:3), (L:3;C:3),
    (L:3;C:3), (L:3;C:3), (L:3;C:3), (L:3;C:3), (L:3;C:3), (L:3;C:3),
    (L:3;C:3), (L:3;C:3), (L:3;C:3), (L:3;C:3), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2), (L:1;C:2),
    (L:1;C:2), (L:1;C:2));
  CcWhiteTable1: array[0..31] of TCcCode = (
    (L:-1;C:-1), (L:12;C:-2), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1),
    (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1),
    (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:11;C:1792), (L:11;C:1792),
    (L:12;C:1984), (L:12;C:2048), (L:12;C:2112), (L:12;C:2176), (L:12;C:2240), (L:12;C:2304),
    (L:11;C:1856), (L:11;C:1856), (L:11;C:1920), (L:11;C:1920), (L:12;C:2368), (L:12;C:2432),
    (L:12;C:2496), (L:12;C:2560));
  CcWhiteTable2: array[0..511] of TCcCode = (
    (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:8;C:29), (L:8;C:29),
    (L:8;C:30), (L:8;C:30), (L:8;C:45), (L:8;C:45), (L:8;C:46), (L:8;C:46),
    (L:7;C:22), (L:7;C:22), (L:7;C:22), (L:7;C:22), (L:7;C:23), (L:7;C:23),
    (L:7;C:23), (L:7;C:23), (L:8;C:47), (L:8;C:47), (L:8;C:48), (L:8;C:48),
    (L:6;C:13), (L:6;C:13), (L:6;C:13), (L:6;C:13), (L:6;C:13), (L:6;C:13),
    (L:6;C:13), (L:6;C:13), (L:7;C:20), (L:7;C:20), (L:7;C:20), (L:7;C:20),
    (L:8;C:33), (L:8;C:33), (L:8;C:34), (L:8;C:34), (L:8;C:35), (L:8;C:35),
    (L:8;C:36), (L:8;C:36), (L:8;C:37), (L:8;C:37), (L:8;C:38), (L:8;C:38),
    (L:7;C:19), (L:7;C:19), (L:7;C:19), (L:7;C:19), (L:8;C:31), (L:8;C:31),
    (L:8;C:32), (L:8;C:32), (L:6;C:1), (L:6;C:1), (L:6;C:1), (L:6;C:1),
    (L:6;C:1), (L:6;C:1), (L:6;C:1), (L:6;C:1), (L:6;C:12), (L:6;C:12),
    (L:6;C:12), (L:6;C:12), (L:6;C:12), (L:6;C:12), (L:6;C:12), (L:6;C:12),
    (L:8;C:53), (L:8;C:53), (L:8;C:54), (L:8;C:54), (L:7;C:26), (L:7;C:26),
    (L:7;C:26), (L:7;C:26), (L:8;C:39), (L:8;C:39), (L:8;C:40), (L:8;C:40),
    (L:8;C:41), (L:8;C:41), (L:8;C:42), (L:8;C:42), (L:8;C:43), (L:8;C:43),
    (L:8;C:44), (L:8;C:44), (L:7;C:21), (L:7;C:21), (L:7;C:21), (L:7;C:21),
    (L:7;C:28), (L:7;C:28), (L:7;C:28), (L:7;C:28), (L:8;C:61), (L:8;C:61),
    (L:8;C:62), (L:8;C:62), (L:8;C:63), (L:8;C:63), (L:8;C:0), (L:8;C:0),
    (L:8;C:320), (L:8;C:320), (L:8;C:384), (L:8;C:384), (L:5;C:10), (L:5;C:10),
    (L:5;C:10), (L:5;C:10), (L:5;C:10), (L:5;C:10), (L:5;C:10), (L:5;C:10),
    (L:5;C:10), (L:5;C:10), (L:5;C:10), (L:5;C:10), (L:5;C:10), (L:5;C:10),
    (L:5;C:10), (L:5;C:10), (L:5;C:11), (L:5;C:11), (L:5;C:11), (L:5;C:11),
    (L:5;C:11), (L:5;C:11), (L:5;C:11), (L:5;C:11), (L:5;C:11), (L:5;C:11),
    (L:5;C:11), (L:5;C:11), (L:5;C:11), (L:5;C:11), (L:5;C:11), (L:5;C:11),
    (L:7;C:27), (L:7;C:27), (L:7;C:27), (L:7;C:27), (L:8;C:59), (L:8;C:59),
    (L:8;C:60), (L:8;C:60), (L:9;C:1472), (L:9;C:1536), (L:9;C:1600), (L:9;C:1728),
    (L:7;C:18), (L:7;C:18), (L:7;C:18), (L:7;C:18), (L:7;C:24), (L:7;C:24),
    (L:7;C:24), (L:7;C:24), (L:8;C:49), (L:8;C:49), (L:8;C:50), (L:8;C:50),
    (L:8;C:51), (L:8;C:51), (L:8;C:52), (L:8;C:52), (L:7;C:25), (L:7;C:25),
    (L:7;C:25), (L:7;C:25), (L:8;C:55), (L:8;C:55), (L:8;C:56), (L:8;C:56),
    (L:8;C:57), (L:8;C:57), (L:8;C:58), (L:8;C:58), (L:6;C:192), (L:6;C:192),
    (L:6;C:192), (L:6;C:192), (L:6;C:192), (L:6;C:192), (L:6;C:192), (L:6;C:192),
    (L:6;C:1664), (L:6;C:1664), (L:6;C:1664), (L:6;C:1664), (L:6;C:1664), (L:6;C:1664),
    (L:6;C:1664), (L:6;C:1664), (L:8;C:448), (L:8;C:448), (L:8;C:512), (L:8;C:512),
    (L:9;C:704), (L:9;C:768), (L:8;C:640), (L:8;C:640), (L:8;C:576), (L:8;C:576),
    (L:9;C:832), (L:9;C:896), (L:9;C:960), (L:9;C:1024), (L:9;C:1088), (L:9;C:1152),
    (L:9;C:1216), (L:9;C:1280), (L:9;C:1344), (L:9;C:1408), (L:7;C:256), (L:7;C:256),
    (L:7;C:256), (L:7;C:256), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2),
    (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2),
    (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2),
    (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2),
    (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2),
    (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:2), (L:4;C:3), (L:4;C:3),
    (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3),
    (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3),
    (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3),
    (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3),
    (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3), (L:4;C:3),
    (L:5;C:128), (L:5;C:128), (L:5;C:128), (L:5;C:128), (L:5;C:128), (L:5;C:128),
    (L:5;C:128), (L:5;C:128), (L:5;C:128), (L:5;C:128), (L:5;C:128), (L:5;C:128),
    (L:5;C:128), (L:5;C:128), (L:5;C:128), (L:5;C:128), (L:5;C:8), (L:5;C:8),
    (L:5;C:8), (L:5;C:8), (L:5;C:8), (L:5;C:8), (L:5;C:8), (L:5;C:8),
    (L:5;C:8), (L:5;C:8), (L:5;C:8), (L:5;C:8), (L:5;C:8), (L:5;C:8),
    (L:5;C:8), (L:5;C:8), (L:5;C:9), (L:5;C:9), (L:5;C:9), (L:5;C:9),
    (L:5;C:9), (L:5;C:9), (L:5;C:9), (L:5;C:9), (L:5;C:9), (L:5;C:9),
    (L:5;C:9), (L:5;C:9), (L:5;C:9), (L:5;C:9), (L:5;C:9), (L:5;C:9),
    (L:6;C:16), (L:6;C:16), (L:6;C:16), (L:6;C:16), (L:6;C:16), (L:6;C:16),
    (L:6;C:16), (L:6;C:16), (L:6;C:17), (L:6;C:17), (L:6;C:17), (L:6;C:17),
    (L:6;C:17), (L:6;C:17), (L:6;C:17), (L:6;C:17), (L:4;C:4), (L:4;C:4),
    (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4),
    (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4),
    (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4),
    (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4),
    (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4), (L:4;C:4),
    (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5),
    (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5),
    (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5),
    (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5),
    (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5),
    (L:4;C:5), (L:4;C:5), (L:6;C:14), (L:6;C:14), (L:6;C:14), (L:6;C:14),
    (L:6;C:14), (L:6;C:14), (L:6;C:14), (L:6;C:14), (L:6;C:15), (L:6;C:15),
    (L:6;C:15), (L:6;C:15), (L:6;C:15), (L:6;C:15), (L:6;C:15), (L:6;C:15),
    (L:5;C:64), (L:5;C:64), (L:5;C:64), (L:5;C:64), (L:5;C:64), (L:5;C:64),
    (L:5;C:64), (L:5;C:64), (L:5;C:64), (L:5;C:64), (L:5;C:64), (L:5;C:64),
    (L:5;C:64), (L:5;C:64), (L:5;C:64), (L:5;C:64), (L:4;C:6), (L:4;C:6),
    (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6),
    (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6),
    (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6),
    (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6),
    (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6),
    (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7),
    (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7),
    (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7),
    (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7),
    (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7), (L:4;C:7),
    (L:4;C:7), (L:4;C:7));
  CcBlackTable1: array[0..127] of TCcCode = (
    (L:-1;C:-1), (L:-1;C:-1), (L:12;C:-2), (L:12;C:-2), (L:-1;C:-1), (L:-1;C:-1),
    (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1),
    (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1),
    (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1),
    (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1),
    (L:-1;C:-1), (L:-1;C:-1), (L:11;C:1792), (L:11;C:1792), (L:11;C:1792), (L:11;C:1792),
    (L:12;C:1984), (L:12;C:1984), (L:12;C:2048), (L:12;C:2048), (L:12;C:2112), (L:12;C:2112),
    (L:12;C:2176), (L:12;C:2176), (L:12;C:2240), (L:12;C:2240), (L:12;C:2304), (L:12;C:2304),
    (L:11;C:1856), (L:11;C:1856), (L:11;C:1856), (L:11;C:1856), (L:11;C:1920), (L:11;C:1920),
    (L:11;C:1920), (L:11;C:1920), (L:12;C:2368), (L:12;C:2368), (L:12;C:2432), (L:12;C:2432),
    (L:12;C:2496), (L:12;C:2496), (L:12;C:2560), (L:12;C:2560), (L:10;C:18), (L:10;C:18),
    (L:10;C:18), (L:10;C:18), (L:10;C:18), (L:10;C:18), (L:10;C:18), (L:10;C:18),
    (L:12;C:52), (L:12;C:52), (L:13;C:640), (L:13;C:704), (L:13;C:768), (L:13;C:832),
    (L:12;C:55), (L:12;C:55), (L:12;C:56), (L:12;C:56), (L:13;C:1280), (L:13;C:1344),
    (L:13;C:1408), (L:13;C:1472), (L:12;C:59), (L:12;C:59), (L:12;C:60), (L:12;C:60),
    (L:13;C:1536), (L:13;C:1600), (L:11;C:24), (L:11;C:24), (L:11;C:24), (L:11;C:24),
    (L:11;C:25), (L:11;C:25), (L:11;C:25), (L:11;C:25), (L:13;C:1664), (L:13;C:1728),
    (L:12;C:320), (L:12;C:320), (L:12;C:384), (L:12;C:384), (L:12;C:448), (L:12;C:448),
    (L:13;C:512), (L:13;C:576), (L:12;C:53), (L:12;C:53), (L:12;C:54), (L:12;C:54),
    (L:13;C:896), (L:13;C:960), (L:13;C:1024), (L:13;C:1088), (L:13;C:1152), (L:13;C:1216),
    (L:10;C:64), (L:10;C:64), (L:10;C:64), (L:10;C:64), (L:10;C:64), (L:10;C:64),
    (L:10;C:64), (L:10;C:64));
  CcBlackTable2: array[0..191] of TCcCode = (
    (L:8;C:13), (L:8;C:13), (L:8;C:13), (L:8;C:13), (L:8;C:13), (L:8;C:13),
    (L:8;C:13), (L:8;C:13), (L:8;C:13), (L:8;C:13), (L:8;C:13), (L:8;C:13),
    (L:8;C:13), (L:8;C:13), (L:8;C:13), (L:8;C:13), (L:11;C:23), (L:11;C:23),
    (L:12;C:50), (L:12;C:51), (L:12;C:44), (L:12;C:45), (L:12;C:46), (L:12;C:47),
    (L:12;C:57), (L:12;C:58), (L:12;C:61), (L:12;C:256), (L:10;C:16), (L:10;C:16),
    (L:10;C:16), (L:10;C:16), (L:10;C:17), (L:10;C:17), (L:10;C:17), (L:10;C:17),
    (L:12;C:48), (L:12;C:49), (L:12;C:62), (L:12;C:63), (L:12;C:30), (L:12;C:31),
    (L:12;C:32), (L:12;C:33), (L:12;C:40), (L:12;C:41), (L:11;C:22), (L:11;C:22),
    (L:8;C:14), (L:8;C:14), (L:8;C:14), (L:8;C:14), (L:8;C:14), (L:8;C:14),
    (L:8;C:14), (L:8;C:14), (L:8;C:14), (L:8;C:14), (L:8;C:14), (L:8;C:14),
    (L:8;C:14), (L:8;C:14), (L:8;C:14), (L:8;C:14), (L:7;C:10), (L:7;C:10),
    (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10),
    (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10),
    (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10),
    (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10),
    (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10), (L:7;C:10),
    (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11),
    (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11),
    (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11),
    (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11),
    (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11), (L:7;C:11),
    (L:7;C:11), (L:7;C:11), (L:9;C:15), (L:9;C:15), (L:9;C:15), (L:9;C:15),
    (L:9;C:15), (L:9;C:15), (L:9;C:15), (L:9;C:15), (L:12;C:128), (L:12;C:192),
    (L:12;C:26), (L:12;C:27), (L:12;C:28), (L:12;C:29), (L:11;C:19), (L:11;C:19),
    (L:11;C:20), (L:11;C:20), (L:12;C:34), (L:12;C:35), (L:12;C:36), (L:12;C:37),
    (L:12;C:38), (L:12;C:39), (L:11;C:21), (L:11;C:21), (L:12;C:42), (L:12;C:43),
    (L:10;C:0), (L:10;C:0), (L:10;C:0), (L:10;C:0), (L:7;C:12), (L:7;C:12),
    (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12),
    (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12),
    (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12),
    (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12),
    (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12), (L:7;C:12));
  CcBlackTable3: array[0..63] of TCcCode = (
    (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:-1;C:-1), (L:6;C:9), (L:6;C:8),
    (L:5;C:7), (L:5;C:7), (L:4;C:6), (L:4;C:6), (L:4;C:6), (L:4;C:6),
    (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:4;C:5), (L:3;C:1), (L:3;C:1),
    (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1), (L:3;C:1),
    (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4), (L:3;C:4),
    (L:3;C:4), (L:3;C:4), (L:2;C:3), (L:2;C:3), (L:2;C:3), (L:2;C:3),
    (L:2;C:3), (L:2;C:3), (L:2;C:3), (L:2;C:3), (L:2;C:3), (L:2;C:3),
    (L:2;C:3), (L:2;C:3), (L:2;C:3), (L:2;C:3), (L:2;C:3), (L:2;C:3),
    (L:2;C:2), (L:2;C:2), (L:2;C:2), (L:2;C:2), (L:2;C:2), (L:2;C:2),
    (L:2;C:2), (L:2;C:2), (L:2;C:2), (L:2;C:2), (L:2;C:2), (L:2;C:2),
    (L:2;C:2), (L:2;C:2), (L:2;C:2), (L:2;C:2));

function DefaultCcittParams: TCcittParams;
begin
  Result.K := 0;
  Result.EndOfLine := False;
  Result.EncodedByteAlign := False;
  Result.Columns := 1728;
  Result.Rows := 0;
  Result.EndOfBlock := True;
  Result.BlackIs1 := False;
end;

constructor TCcittDecoder.Create(const Data: TBytes; StartPos, EndPos: Integer; const P: TCcittParams);
var
  Code1: Integer;
begin
  inherited Create;
  FData := Data;
  FPos := StartPos;
  if EndPos > Length(Data) then EndPos := Length(Data);
  FEnd := EndPos;
  FEncoding := P.K;
  FEoLine := P.EndOfLine;
  FByteAlign := P.EncodedByteAlign;
  FColumns := P.Columns;
  if FColumns < 1 then FColumns := 1;
  if FColumns > 1 shl 20 then FColumns := 1 shl 20;
  FRows := P.Rows;
  FEoBlock := P.EndOfBlock;
  FBlack := P.BlackIs1;
  SetLength(FCodingLine, FColumns + 1);
  SetLength(FRefLine, FColumns + 2);
  FCodingLine[0] := FColumns;
  FCodingPos := 0;
  FRow := 0;
  FNextLine2D := FEncoding < 0;
  FInputBits := 0;
  FInputBuf := 0;
  FOutputBits := 0;
  FRowsDone := False;
  repeat
    Code1 := LookBits(12);
    if Code1 = 0 then EatBits(1);
  until Code1 <> 0;
  if Code1 = 1 then EatBits(12);
  if FEncoding > 0 then
  begin
    FNextLine2D := LookBits(1) = 0;
    EatBits(1);
  end;
end;

function TCcittDecoder.NextByte: Integer;
begin
  if FPos >= FEnd then Result := -1
  else
  begin
    Result := FData[FPos];
    Inc(FPos);
  end;
end;

function TCcittDecoder.ReadNextChar: Integer;
var
  RefPos, BlackPixels, Bits, I, Code1, Code2, Code3, C: Integer;
  GotEOL: Boolean;

  procedure SkipRef;
  begin
    while (FRefLine[RefPos] <= FCodingLine[FCodingPos]) and (FRefLine[RefPos] < FColumns) do
      Inc(RefPos, 2);
  end;

  procedure VertR(D: Integer);
  begin
    AddPixels(FRefLine[RefPos] + D, BlackPixels);
    BlackPixels := BlackPixels xor 1;
    if FCodingLine[FCodingPos] < FColumns then
    begin
      Inc(RefPos);
      SkipRef;
    end;
  end;

  procedure VertL(D: Integer);
  begin
    AddPixelsNeg(FRefLine[RefPos] - D, BlackPixels);
    BlackPixels := BlackPixels xor 1;
    if FCodingLine[FCodingPos] < FColumns then
    begin
      if RefPos > 0 then Dec(RefPos) else Inc(RefPos);
      SkipRef;
    end;
  end;

begin
  (* an end of data found while decoding a row still lets that row out *)
  if FOutputBits = 0 then
  begin
    if FRowsDone then FEof := True;
    if FEof then
    begin
      Result := -1;
      Exit;
    end;
    FErr := False;
    if FNextLine2D then
    begin
      I := 0;
      while FCodingLine[I] < FColumns do
      begin
        FRefLine[I] := FCodingLine[I];
        Inc(I);
      end;
      FRefLine[I] := FColumns;
      Inc(I);
      FRefLine[I] := FColumns;
      FCodingLine[0] := 0;
      FCodingPos := 0;
      RefPos := 0;
      BlackPixels := 0;
      while FCodingLine[FCodingPos] < FColumns do
      begin
        Code1 := GetTwoDimCode;
        case Code1 of
          TwoDimPass:
            begin
              AddPixels(FRefLine[RefPos + 1], BlackPixels);
              if FRefLine[RefPos + 1] < FColumns then Inc(RefPos, 2);
            end;
          TwoDimHoriz:
            begin
              Code1 := 0;
              Code2 := 0;
              if BlackPixels <> 0 then
              begin
                repeat Code3 := GetBlackCode; Inc(Code1, Code3); until Code3 < 64;
                repeat Code3 := GetWhiteCode; Inc(Code2, Code3); until Code3 < 64;
              end
              else
              begin
                repeat Code3 := GetWhiteCode; Inc(Code1, Code3); until Code3 < 64;
                repeat Code3 := GetBlackCode; Inc(Code2, Code3); until Code3 < 64;
              end;
              AddPixels(FCodingLine[FCodingPos] + Code1, BlackPixels);
              if FCodingLine[FCodingPos] < FColumns then
                AddPixels(FCodingLine[FCodingPos] + Code2, BlackPixels xor 1);
              SkipRef;
            end;
          TwoDimVertR3: VertR(3);
          TwoDimVertR2: VertR(2);
          TwoDimVertR1: VertR(1);
          TwoDimVert0: VertR(0);
          TwoDimVertL3: VertL(3);
          TwoDimVertL2: VertL(2);
          TwoDimVertL1: VertL(1);
          CcEOF:
            begin
              AddPixels(FColumns, 0);
              FEof := True;
            end;
        else
          AddPixels(FColumns, 0);
          FErr := True;
        end;
      end;
    end
    else
    begin
      FCodingLine[0] := 0;
      FCodingPos := 0;
      BlackPixels := 0;
      while FCodingLine[FCodingPos] < FColumns do
      begin
        Code1 := 0;
        if BlackPixels <> 0 then
          repeat Code3 := GetBlackCode; Inc(Code1, Code3); until Code3 < 64
        else
          repeat Code3 := GetWhiteCode; Inc(Code1, Code3); until Code3 < 64;
        AddPixels(FCodingLine[FCodingPos] + Code1, BlackPixels);
        BlackPixels := BlackPixels xor 1;
      end;
    end;

    (* the end-of-line marker: with EncodedByteAlign and no EndOfLine,
       fill bits followed by line data can look like an EOL, so none is
       looked for; the row is byte-aligned only when it did not end with
       an EOL (encoders put the fill bits either before the EOL or after
       it, and both read right this way) *)
    GotEOL := False;
    if (not FEoBlock) and (FRow = FRows - 1) then
      FRowsDone := True
    else if FEoLine or not FByteAlign then
    begin
      Code1 := LookBits(12);
      if FEoLine then
      begin
        while (Code1 <> CcEOF) and (Code1 <> 1) do
        begin
          EatBits(1);
          Code1 := LookBits(12);
        end;
      end
      else
        while Code1 = 0 do
        begin
          EatBits(1);
          Code1 := LookBits(12);
        end;
      if Code1 = 1 then
      begin
        EatBits(12);
        GotEOL := True;
      end
      else if Code1 = CcEOF then
        FEof := True;
    end;
    if FByteAlign and not GotEOL then FInputBits := FInputBits and not 7;

    if (not FEof) and (FEncoding > 0) and not FRowsDone then
    begin
      FNextLine2D := LookBits(1) = 0;
      EatBits(1);
    end;

    if FEoBlock and GotEOL and FByteAlign then
    begin
      Code1 := LookBits(12);
      if Code1 = 1 then
      begin
        EatBits(12);
        if FEncoding > 0 then
        begin
          LookBits(1);
          EatBits(1);
        end;
        if FEncoding >= 0 then
          for I := 0 to 3 do
          begin
            LookBits(12);
            EatBits(12);
            if FEncoding > 0 then
            begin
              LookBits(1);
              EatBits(1);
            end;
          end;
        FEof := True;
      end;
    end
    else if FErr and FEoLine then
    begin
      while True do
      begin
        Code1 := LookBits(13);
        if Code1 = CcEOF then
        begin
          FEof := True;
          Result := -1;
          Exit;
        end;
        if Code1 shr 1 = 1 then Break;
        EatBits(1);
      end;
      EatBits(12);
      if FEncoding > 0 then
      begin
        EatBits(1);
        FNextLine2D := (Code1 and 1) = 0;
      end;
    end;

    if FCodingLine[0] > 0 then
    begin
      FCodingPos := 0;
      FOutputBits := FCodingLine[0];
    end
    else
    begin
      FCodingPos := 1;
      FOutputBits := FCodingLine[1];
    end;
    Inc(FRow);
  end;

  if FOutputBits >= 8 then
  begin
    if (FCodingPos and 1) <> 0 then C := 0 else C := $FF;
    Dec(FOutputBits, 8);
    if (FOutputBits = 0) and (FCodingLine[FCodingPos] < FColumns) then
    begin
      Inc(FCodingPos);
      FOutputBits := FCodingLine[FCodingPos] - FCodingLine[FCodingPos - 1];
    end;
  end
  else
  begin
    Bits := 8;
    C := 0;
    repeat
      if FOutputBits > Bits then
      begin
        C := C shl Bits;
        if (FCodingPos and 1) = 0 then C := C or ($FF shr (8 - Bits));
        Dec(FOutputBits, Bits);
        Bits := 0;
      end
      else
      begin
        C := C shl FOutputBits;
        if (FCodingPos and 1) = 0 then C := C or ($FF shr (8 - FOutputBits));
        Dec(Bits, FOutputBits);
        FOutputBits := 0;
        if FCodingLine[FCodingPos] < FColumns then
        begin
          Inc(FCodingPos);
          FOutputBits := FCodingLine[FCodingPos] - FCodingLine[FCodingPos - 1];
        end
        else if Bits > 0 then
        begin
          C := C shl Bits;
          Bits := 0;
        end;
      end;
    until Bits = 0;
  end;
  if FBlack then C := C xor $FF;
  Result := C and $FF;
end;

procedure TCcittDecoder.AddPixels(A1, BlackPixels: Integer);
var
  P: Integer;
begin
  P := FCodingPos;
  if A1 > FCodingLine[P] then
  begin
    if A1 > FColumns then
    begin
      FErr := True;
      A1 := FColumns;
    end;
    if ((P and 1) xor BlackPixels) <> 0 then Inc(P);
    FCodingLine[P] := A1;
  end;
  FCodingPos := P;
end;

procedure TCcittDecoder.AddPixelsNeg(A1, BlackPixels: Integer);
var
  P: Integer;
begin
  P := FCodingPos;
  if A1 > FCodingLine[P] then
  begin
    if A1 > FColumns then
    begin
      FErr := True;
      A1 := FColumns;
    end;
    if ((P and 1) xor BlackPixels) <> 0 then Inc(P);
    FCodingLine[P] := A1;
  end
  else if A1 < FCodingLine[P] then
  begin
    if A1 < 0 then
    begin
      FErr := True;
      A1 := 0;
    end;
    while (P > 0) and (A1 < FCodingLine[P - 1]) do Dec(P);
    FCodingLine[P] := A1;
  end;
  FCodingPos := P;
end;

type
  TCcTablePtr = ^TCcCode;

(* table lookups for codes that do not use the fast path: found, the value *)
function FindTableCode(D: TCcittDecoder; Start, Stop: Integer; Table: TCcTablePtr;
  TableLen, Limit: Integer; out Value: Integer; out Eaten: Boolean): Boolean;
var
  I, Code: Integer;
  P: TCcTablePtr;
begin
  Result := False;
  Value := 0;
  Eaten := False;
  for I := Start to Stop do
  begin
    Code := D.LookBits(I);
    if Code = CcEOF then
    begin
      Result := True;
      Value := 1;
      Exit;
    end;
    if I < Stop then Code := Code shl (Stop - I);
    if (Limit = 0) or (Code >= Limit) then
    begin
      if (Code - Limit >= 0) and (Code - Limit < TableLen) then
      begin
        P := Table;
        Inc(P, Code - Limit);
        if P^.L = I then
        begin
          D.EatBits(I);
          Value := P^.C;
          Eaten := True;
          Result := True;
          Exit;
        end;
      end;
    end;
  end;
end;

function TCcittDecoder.GetTwoDimCode: Integer;
var
  Code, V: Integer;
  E: Boolean;
begin
  if FEoBlock then
  begin
    Code := LookBits(7);
    if (Code >= 0) and (Code <= High(CcTwoDimTable)) and (CcTwoDimTable[Code].L > 0) then
    begin
      EatBits(CcTwoDimTable[Code].L);
      Result := CcTwoDimTable[Code].C;
      Exit;
    end;
  end
  else if FindTableCode(Self, 1, 7, @CcTwoDimTable[0], Length(CcTwoDimTable), 0, V, E) and E then
  begin
    Result := V;
    Exit;
  end;
  Result := CcEOF;
end;

function TCcittDecoder.GetWhiteCode: Integer;
var
  Code, V: Integer;
  P: TCcCode;
  E: Boolean;
begin
  if FEoBlock then
  begin
    Code := LookBits(12);
    if Code = CcEOF then
    begin
      Result := 1;
      Exit;
    end;
    if Code shr 5 = 0 then P := CcWhiteTable1[Code] else P := CcWhiteTable2[Code shr 3];
    if P.L > 0 then
    begin
      EatBits(P.L);
      Result := P.C;
      Exit;
    end;
  end
  else
  begin
    if FindTableCode(Self, 1, 9, @CcWhiteTable2[0], Length(CcWhiteTable2), 0, V, E) then
    begin
      Result := V;
      Exit;
    end;
    if FindTableCode(Self, 11, 12, @CcWhiteTable1[0], Length(CcWhiteTable1), 0, V, E) then
    begin
      Result := V;
      Exit;
    end;
  end;
  EatBits(1);
  Result := 1;
end;

function TCcittDecoder.GetBlackCode: Integer;
var
  Code, V: Integer;
  P: TCcCode;
  E: Boolean;
begin
  if FEoBlock then
  begin
    Code := LookBits(13);
    if Code = CcEOF then
    begin
      Result := 1;
      Exit;
    end;
    if Code shr 7 = 0 then P := CcBlackTable1[Code]
    else if (Code shr 9 = 0) and (Code shr 7 <> 0) then P := CcBlackTable2[(Code shr 1) - 64]
    else P := CcBlackTable3[Code shr 7];
    if P.L > 0 then
    begin
      EatBits(P.L);
      Result := P.C;
      Exit;
    end;
  end
  else
  begin
    if FindTableCode(Self, 2, 6, @CcBlackTable3[0], Length(CcBlackTable3), 0, V, E) then
    begin
      Result := V;
      Exit;
    end;
    if FindTableCode(Self, 7, 12, @CcBlackTable2[0], Length(CcBlackTable2), 64, V, E) then
    begin
      Result := V;
      Exit;
    end;
    if FindTableCode(Self, 10, 13, @CcBlackTable1[0], Length(CcBlackTable1), 0, V, E) then
    begin
      Result := V;
      Exit;
    end;
  end;
  EatBits(1);
  Result := 1;
end;

function TCcittDecoder.LookBits(N: Integer): Integer;
var
  C: Integer;
begin
  while FInputBits < N do
  begin
    C := NextByte;
    if C = -1 then
    begin
      if FInputBits = 0 then
      begin
        Result := CcEOF;
        Exit;
      end;
      Result := Integer((FInputBuf shl (N - FInputBits)) and ($FFFF shr (16 - N)));
      Exit;
    end;
    FInputBuf := (FInputBuf shl 8) or Cardinal(C);
    Inc(FInputBits, 8);
  end;
  Result := Integer((FInputBuf shr (FInputBits - N)) and ($FFFF shr (16 - N)));
end;

function TCcittDecoder.ConsumedPos: Integer;
begin
  Result := FPos - FInputBits div 8;
end;

procedure TCcittDecoder.SkipEOFB;
begin
  if LookBits(12) = 1 then EatBits(12);
end;

procedure TCcittDecoder.EatBits(N: Integer);
begin
  Dec(FInputBits, N);
  if FInputBits < 0 then FInputBits := 0;
end;

function PdfCcittDecode(const Data: TBytes; const P: TCcittParams): TBytes;
var
  D: TCcittDecoder;
  N, Cap, Limit, C: Integer;
begin
  Result := nil;
  D := TCcittDecoder.Create(Data, 0, Length(Data), P);
  try
    Cap := 4096;
    SetLength(Result, Cap);
    N := 0;
    if P.Rows > 0 then Limit := P.Rows * ((D.FColumns + 7) div 8) else Limit := MaxInt;
    while N < Limit do
    begin
      C := D.ReadNextChar;
      if C < 0 then Break;
      if N >= Cap then
      begin
        Cap := Cap * 2;
        SetLength(Result, Cap);
      end;
      Result[N] := C;
      Inc(N);
    end;
    SetLength(Result, N);
  finally
    D.Free;
  end;
end;

end.
