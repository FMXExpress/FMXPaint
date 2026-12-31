unit ImgPdfJbig2;

(*
  FMXPaint - pdf15: JBIG2 decoding (ITU-T T.88) for PDF's JBIG2Decode
  filter: embedded streams with their /JBIG2Globals, and stand-alone
  .jb2 files (sequential and random-access organisation).

  - arithmetic decoding (Annex E, the MQ decoder), integer and IAID
    decoding (Annex A), Huffman tables (Annex B: the fifteen standard
    tables and custom Tables segments);
  - generic regions (6.2): templates 0-3 with adaptive pixels, typical
    prediction (TPGDON), MMR (through ImgPdfCcitt's T.6 decoder);
  - generic refinement regions (6.3), templates 0 and 1, with typical
    prediction (TPGRON), as region segments referring to an intermediate
    region or to the page, and inside text regions and symbol dictionaries;
  - symbol dictionaries (6.5): arithmetic and Huffman coded, height-class
    collective bitmaps (MMR or uncompressed), refinement / aggregate coding
    (arithmetic), exported symbol flags;
  - text regions (6.4): strips, all four reference corners, transposed,
    the five combination operators, refinement (arithmetic), the Huffman
    symbol ID table;
  - pattern dictionaries and halftone regions (6.6, 6.7) with the
    gray-scale bit planes (Annex C), grid skipping, MMR or arithmetic;
  - page information, end of stripe (pages of unknown height), immediate
    and intermediate regions, page and region combination operators.

  - pdf16: refinement inside Huffman-coded text regions and symbol
    dictionaries (SBHUFF with SBREFINE, SDHUFF with SDREFAGG: 6.4.11 and
    6.5.8.2 with their Huffman tables, each refinement bitmap arithmetic
    coded on its own, BMSIZE bytes from a byte boundary).

  Not done: coloured regions (T.88 amendment 3), which PDF's JBIG2Decode
  (a 1-bit filter) never carries.

  Adapted from pdf.js src/core/jbig2.js and arithmetic_decoder.js
  (v4.0.379), Copyright 2012 Mozilla Foundation, Apache License 2.0;
  extended and corrected against the T.88 text (refinement regions,
  TPGRON, halftone skipping, transposed reference corners, operators).

  Output: the page bitmap packed MSB first, rows of (W + 7) div 8 bytes,
  1 = black (as JBIG2 codes it; ImgPdf inverts it for a DeviceGray image).

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgPdfCcitt;

type
  EJbig2 = class(Exception);

(* Decodes the embedded JBIG2 stream Data (with the segments of Globals
   first, which may be empty). The page is W x H unless its page
   information gives another size (W, H return the size used). *)
function Jbig2DecodeEmbedded(const Data, Globals: TBytes; var W, H: Integer): TBytes;
(* a JBIG2 file (with the file header) *)
function Jbig2DecodeFile(const Data: TBytes; out W, H: Integer): TBytes;

implementation

type
  TJbQe = record
    Qe: Word;
    NMps, NLps, Sw: Byte;
  end;

  TJbHuffLine = record
    Lo: Integer;
    PL, RL: Integer;
    PC: Integer;
    Low, OOB: Boolean;
  end;
  TJbHuffLineArray = array of TJbHuffLine;

const
  JbQe: array[0..46] of TJbQe = (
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
  JbStdLines: array[0..183] of TJbHuffLine = (
    (Lo:0;PL:1;RL:4;PC:0;Low:False;OOB:False),
    (Lo:16;PL:2;RL:8;PC:2;Low:False;OOB:False),
    (Lo:272;PL:3;RL:16;PC:6;Low:False;OOB:False),
    (Lo:65808;PL:3;RL:32;PC:7;Low:False;OOB:False),
    (Lo:0;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:1;PL:2;RL:0;PC:2;Low:False;OOB:False),
    (Lo:2;PL:3;RL:0;PC:6;Low:False;OOB:False),
    (Lo:3;PL:4;RL:3;PC:14;Low:False;OOB:False),
    (Lo:11;PL:5;RL:6;PC:30;Low:False;OOB:False),
    (Lo:75;PL:6;RL:32;PC:62;Low:False;OOB:False),
    (Lo:0;PL:6;RL:0;PC:63;Low:False;OOB:True),
    (Lo:-256;PL:8;RL:8;PC:254;Low:False;OOB:False),
    (Lo:0;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:1;PL:2;RL:0;PC:2;Low:False;OOB:False),
    (Lo:2;PL:3;RL:0;PC:6;Low:False;OOB:False),
    (Lo:3;PL:4;RL:3;PC:14;Low:False;OOB:False),
    (Lo:11;PL:5;RL:6;PC:30;Low:False;OOB:False),
    (Lo:-257;PL:8;RL:32;PC:255;Low:True;OOB:False),
    (Lo:75;PL:7;RL:32;PC:126;Low:False;OOB:False),
    (Lo:0;PL:6;RL:0;PC:62;Low:False;OOB:True),
    (Lo:1;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:2;PL:2;RL:0;PC:2;Low:False;OOB:False),
    (Lo:3;PL:3;RL:0;PC:6;Low:False;OOB:False),
    (Lo:4;PL:4;RL:3;PC:14;Low:False;OOB:False),
    (Lo:12;PL:5;RL:6;PC:30;Low:False;OOB:False),
    (Lo:76;PL:5;RL:32;PC:31;Low:False;OOB:False),
    (Lo:-255;PL:7;RL:8;PC:126;Low:False;OOB:False),
    (Lo:1;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:2;PL:2;RL:0;PC:2;Low:False;OOB:False),
    (Lo:3;PL:3;RL:0;PC:6;Low:False;OOB:False),
    (Lo:4;PL:4;RL:3;PC:14;Low:False;OOB:False),
    (Lo:12;PL:5;RL:6;PC:30;Low:False;OOB:False),
    (Lo:-256;PL:7;RL:32;PC:127;Low:True;OOB:False),
    (Lo:76;PL:6;RL:32;PC:62;Low:False;OOB:False),
    (Lo:-2048;PL:5;RL:10;PC:28;Low:False;OOB:False),
    (Lo:-1024;PL:4;RL:9;PC:8;Low:False;OOB:False),
    (Lo:-512;PL:4;RL:8;PC:9;Low:False;OOB:False),
    (Lo:-256;PL:4;RL:7;PC:10;Low:False;OOB:False),
    (Lo:-128;PL:5;RL:6;PC:29;Low:False;OOB:False),
    (Lo:-64;PL:5;RL:5;PC:30;Low:False;OOB:False),
    (Lo:-32;PL:4;RL:5;PC:11;Low:False;OOB:False),
    (Lo:0;PL:2;RL:7;PC:0;Low:False;OOB:False),
    (Lo:128;PL:3;RL:7;PC:2;Low:False;OOB:False),
    (Lo:256;PL:3;RL:8;PC:3;Low:False;OOB:False),
    (Lo:512;PL:4;RL:9;PC:12;Low:False;OOB:False),
    (Lo:1024;PL:4;RL:10;PC:13;Low:False;OOB:False),
    (Lo:-2049;PL:6;RL:32;PC:62;Low:True;OOB:False),
    (Lo:2048;PL:6;RL:32;PC:63;Low:False;OOB:False),
    (Lo:-1024;PL:4;RL:9;PC:8;Low:False;OOB:False),
    (Lo:-512;PL:3;RL:8;PC:0;Low:False;OOB:False),
    (Lo:-256;PL:4;RL:7;PC:9;Low:False;OOB:False),
    (Lo:-128;PL:5;RL:6;PC:26;Low:False;OOB:False),
    (Lo:-64;PL:5;RL:5;PC:27;Low:False;OOB:False),
    (Lo:-32;PL:4;RL:5;PC:10;Low:False;OOB:False),
    (Lo:0;PL:4;RL:5;PC:11;Low:False;OOB:False),
    (Lo:32;PL:5;RL:5;PC:28;Low:False;OOB:False),
    (Lo:64;PL:5;RL:6;PC:29;Low:False;OOB:False),
    (Lo:128;PL:4;RL:7;PC:12;Low:False;OOB:False),
    (Lo:256;PL:3;RL:8;PC:1;Low:False;OOB:False),
    (Lo:512;PL:3;RL:9;PC:2;Low:False;OOB:False),
    (Lo:1024;PL:3;RL:10;PC:3;Low:False;OOB:False),
    (Lo:-1025;PL:5;RL:32;PC:30;Low:True;OOB:False),
    (Lo:2048;PL:5;RL:32;PC:31;Low:False;OOB:False),
    (Lo:-15;PL:8;RL:3;PC:252;Low:False;OOB:False),
    (Lo:-7;PL:9;RL:1;PC:508;Low:False;OOB:False),
    (Lo:-5;PL:8;RL:1;PC:253;Low:False;OOB:False),
    (Lo:-3;PL:9;RL:0;PC:509;Low:False;OOB:False),
    (Lo:-2;PL:7;RL:0;PC:124;Low:False;OOB:False),
    (Lo:-1;PL:4;RL:0;PC:10;Low:False;OOB:False),
    (Lo:0;PL:2;RL:1;PC:0;Low:False;OOB:False),
    (Lo:2;PL:5;RL:0;PC:26;Low:False;OOB:False),
    (Lo:3;PL:6;RL:0;PC:58;Low:False;OOB:False),
    (Lo:4;PL:3;RL:4;PC:4;Low:False;OOB:False),
    (Lo:20;PL:6;RL:1;PC:59;Low:False;OOB:False),
    (Lo:22;PL:4;RL:4;PC:11;Low:False;OOB:False),
    (Lo:38;PL:4;RL:5;PC:12;Low:False;OOB:False),
    (Lo:70;PL:5;RL:6;PC:27;Low:False;OOB:False),
    (Lo:134;PL:5;RL:7;PC:28;Low:False;OOB:False),
    (Lo:262;PL:6;RL:7;PC:60;Low:False;OOB:False),
    (Lo:390;PL:7;RL:8;PC:125;Low:False;OOB:False),
    (Lo:646;PL:6;RL:10;PC:61;Low:False;OOB:False),
    (Lo:-16;PL:9;RL:32;PC:510;Low:True;OOB:False),
    (Lo:1670;PL:9;RL:32;PC:511;Low:False;OOB:False),
    (Lo:0;PL:2;RL:0;PC:1;Low:False;OOB:True),
    (Lo:-31;PL:8;RL:4;PC:252;Low:False;OOB:False),
    (Lo:-15;PL:9;RL:2;PC:508;Low:False;OOB:False),
    (Lo:-11;PL:8;RL:2;PC:253;Low:False;OOB:False),
    (Lo:-7;PL:9;RL:1;PC:509;Low:False;OOB:False),
    (Lo:-5;PL:7;RL:1;PC:124;Low:False;OOB:False),
    (Lo:-3;PL:4;RL:1;PC:10;Low:False;OOB:False),
    (Lo:-1;PL:3;RL:1;PC:2;Low:False;OOB:False),
    (Lo:1;PL:3;RL:1;PC:3;Low:False;OOB:False),
    (Lo:3;PL:5;RL:1;PC:26;Low:False;OOB:False),
    (Lo:5;PL:6;RL:1;PC:58;Low:False;OOB:False),
    (Lo:7;PL:3;RL:5;PC:4;Low:False;OOB:False),
    (Lo:39;PL:6;RL:2;PC:59;Low:False;OOB:False),
    (Lo:43;PL:4;RL:5;PC:11;Low:False;OOB:False),
    (Lo:75;PL:4;RL:6;PC:12;Low:False;OOB:False),
    (Lo:139;PL:5;RL:7;PC:27;Low:False;OOB:False),
    (Lo:267;PL:5;RL:8;PC:28;Low:False;OOB:False),
    (Lo:523;PL:6;RL:8;PC:60;Low:False;OOB:False),
    (Lo:779;PL:7;RL:9;PC:125;Low:False;OOB:False),
    (Lo:1291;PL:6;RL:11;PC:61;Low:False;OOB:False),
    (Lo:-32;PL:9;RL:32;PC:510;Low:True;OOB:False),
    (Lo:3339;PL:9;RL:32;PC:511;Low:False;OOB:False),
    (Lo:0;PL:2;RL:0;PC:0;Low:False;OOB:True),
    (Lo:-21;PL:7;RL:4;PC:122;Low:False;OOB:False),
    (Lo:-5;PL:8;RL:0;PC:252;Low:False;OOB:False),
    (Lo:-4;PL:7;RL:0;PC:123;Low:False;OOB:False),
    (Lo:-3;PL:5;RL:0;PC:24;Low:False;OOB:False),
    (Lo:-2;PL:2;RL:2;PC:0;Low:False;OOB:False),
    (Lo:2;PL:5;RL:0;PC:25;Low:False;OOB:False),
    (Lo:3;PL:6;RL:0;PC:54;Low:False;OOB:False),
    (Lo:4;PL:7;RL:0;PC:124;Low:False;OOB:False),
    (Lo:5;PL:8;RL:0;PC:253;Low:False;OOB:False),
    (Lo:6;PL:2;RL:6;PC:1;Low:False;OOB:False),
    (Lo:70;PL:5;RL:5;PC:26;Low:False;OOB:False),
    (Lo:102;PL:6;RL:5;PC:55;Low:False;OOB:False),
    (Lo:134;PL:6;RL:6;PC:56;Low:False;OOB:False),
    (Lo:198;PL:6;RL:7;PC:57;Low:False;OOB:False),
    (Lo:326;PL:6;RL:8;PC:58;Low:False;OOB:False),
    (Lo:582;PL:6;RL:9;PC:59;Low:False;OOB:False),
    (Lo:1094;PL:6;RL:10;PC:60;Low:False;OOB:False),
    (Lo:2118;PL:7;RL:11;PC:125;Low:False;OOB:False),
    (Lo:-22;PL:8;RL:32;PC:254;Low:True;OOB:False),
    (Lo:4166;PL:8;RL:32;PC:255;Low:False;OOB:False),
    (Lo:0;PL:2;RL:0;PC:2;Low:False;OOB:True),
    (Lo:1;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:2;PL:2;RL:1;PC:2;Low:False;OOB:False),
    (Lo:4;PL:4;RL:0;PC:12;Low:False;OOB:False),
    (Lo:5;PL:4;RL:1;PC:13;Low:False;OOB:False),
    (Lo:7;PL:5;RL:1;PC:28;Low:False;OOB:False),
    (Lo:9;PL:5;RL:2;PC:29;Low:False;OOB:False),
    (Lo:13;PL:6;RL:2;PC:60;Low:False;OOB:False),
    (Lo:17;PL:7;RL:2;PC:122;Low:False;OOB:False),
    (Lo:21;PL:7;RL:3;PC:123;Low:False;OOB:False),
    (Lo:29;PL:7;RL:4;PC:124;Low:False;OOB:False),
    (Lo:45;PL:7;RL:5;PC:125;Low:False;OOB:False),
    (Lo:77;PL:7;RL:6;PC:126;Low:False;OOB:False),
    (Lo:141;PL:7;RL:32;PC:127;Low:False;OOB:False),
    (Lo:1;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:2;PL:2;RL:0;PC:2;Low:False;OOB:False),
    (Lo:3;PL:3;RL:1;PC:6;Low:False;OOB:False),
    (Lo:5;PL:5;RL:0;PC:28;Low:False;OOB:False),
    (Lo:6;PL:5;RL:1;PC:29;Low:False;OOB:False),
    (Lo:8;PL:6;RL:1;PC:60;Low:False;OOB:False),
    (Lo:10;PL:7;RL:0;PC:122;Low:False;OOB:False),
    (Lo:11;PL:7;RL:1;PC:123;Low:False;OOB:False),
    (Lo:13;PL:7;RL:2;PC:124;Low:False;OOB:False),
    (Lo:17;PL:7;RL:3;PC:125;Low:False;OOB:False),
    (Lo:25;PL:7;RL:4;PC:126;Low:False;OOB:False),
    (Lo:41;PL:8;RL:5;PC:254;Low:False;OOB:False),
    (Lo:73;PL:8;RL:32;PC:255;Low:False;OOB:False),
    (Lo:1;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:2;PL:3;RL:0;PC:4;Low:False;OOB:False),
    (Lo:3;PL:4;RL:0;PC:12;Low:False;OOB:False),
    (Lo:4;PL:5;RL:0;PC:28;Low:False;OOB:False),
    (Lo:5;PL:4;RL:1;PC:13;Low:False;OOB:False),
    (Lo:7;PL:3;RL:3;PC:5;Low:False;OOB:False),
    (Lo:15;PL:6;RL:1;PC:58;Low:False;OOB:False),
    (Lo:17;PL:6;RL:2;PC:59;Low:False;OOB:False),
    (Lo:21;PL:6;RL:3;PC:60;Low:False;OOB:False),
    (Lo:29;PL:6;RL:4;PC:61;Low:False;OOB:False),
    (Lo:45;PL:6;RL:5;PC:62;Low:False;OOB:False),
    (Lo:77;PL:7;RL:6;PC:126;Low:False;OOB:False),
    (Lo:141;PL:7;RL:32;PC:127;Low:False;OOB:False),
    (Lo:-2;PL:3;RL:0;PC:4;Low:False;OOB:False),
    (Lo:-1;PL:3;RL:0;PC:5;Low:False;OOB:False),
    (Lo:0;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:1;PL:3;RL:0;PC:6;Low:False;OOB:False),
    (Lo:2;PL:3;RL:0;PC:7;Low:False;OOB:False),
    (Lo:-24;PL:7;RL:4;PC:124;Low:False;OOB:False),
    (Lo:-8;PL:6;RL:2;PC:60;Low:False;OOB:False),
    (Lo:-4;PL:5;RL:1;PC:28;Low:False;OOB:False),
    (Lo:-2;PL:4;RL:0;PC:12;Low:False;OOB:False),
    (Lo:-1;PL:3;RL:0;PC:4;Low:False;OOB:False),
    (Lo:0;PL:1;RL:0;PC:0;Low:False;OOB:False),
    (Lo:1;PL:3;RL:0;PC:5;Low:False;OOB:False),
    (Lo:2;PL:4;RL:0;PC:13;Low:False;OOB:False),
    (Lo:3;PL:5;RL:1;PC:29;Low:False;OOB:False),
    (Lo:5;PL:6;RL:2;PC:61;Low:False;OOB:False),
    (Lo:9;PL:7;RL:4;PC:125;Low:False;OOB:False),
    (Lo:-25;PL:7;RL:32;PC:126;Low:True;OOB:False),
    (Lo:25;PL:7;RL:32;PC:127;Low:False;OOB:False));
  JbStdStart: array[1..15] of Integer = (0, 4, 11, 20, 26, 34, 48, 63, 84, 106, 127, 140, 153, 166, 171);
  JbStdCount: array[1..15] of Integer = (4, 7, 9, 6, 8, 14, 15, 21, 22, 21, 13, 13, 13, 5, 13);

type
  TJbBitmap = class
  public
    W, H: Integer;
    D: TBytes;
    constructor Create(AW, AH: Integer);
    function Get(X, Y: Integer): Integer;
    procedure Fill(V: Byte);
    function Sub(X0, AW: Integer): TJbBitmap;
  end;

  TJbPt = record
    X, Y: Integer;
  end;
  TJbPtArray = array of TJbPt;

  PJbCx = ^TJbCxArr;
  TJbCxArr = array[0..$FFFFFF] of Byte;

  TJbArith = class
  private
    FData: TBytes;
    FBp, FEnd: Integer;
    FCHigh, FCLow, FCt, FA: Integer;
    function ByteAt(I: Integer): Integer;
    procedure ByteIn;
  public
    constructor Create(const Data: TBytes; S, E: Integer);
    function ReadBit(Cx: PJbCx; Pos: Integer): Integer;
  end;

  TJbProc = (jpIADH, jpIADW, jpIAAI, jpIAEX, jpIADT, jpIAFS, jpIADS, jpIAIT,
    jpIARI, jpIARDW, jpIARDH, jpIARDX, jpIARDY, jpIAID, jpGB, jpGR);

  (* a decoding context: one segment's data, its arithmetic decoder and its
     context tables (made when first needed) *)
  TJbCtx = class
  private
    FDec: TJbArith;
    FCx: array[TJbProc] of TBytes;
  public
    Data: TBytes;
    S, E: Integer;
    constructor Create(const AData: TBytes; AS_, AE: Integer);
    destructor Destroy; override;
    function Dec: TJbArith;
    function Cx(P: TJbProc; MinSize: Integer = 65536): PJbCx;
    (* pdf16: a new arithmetic decoder over Data[AS_..AE-1], keeping the
       context tables (the refinement bitmaps of Huffman-coded regions) *)
    procedure Restart(AS_, AE: Integer);
  end;

  TJbReader = class
  public
    Data: TBytes;
    Pos, E, Shift, Cur: Integer;
    constructor Create(const AData: TBytes; AS_, AE: Integer);
    function ReadBit: Integer;
    function ReadBits(N: Integer): Int64;
    procedure ByteAlign;
  end;

  TJbHuff = class
  public
    Lines: TJbHuffLineArray;
    MaxLen: Integer;
    constructor Create(const L: TJbHuffLineArray; CodesDone: Boolean);
    (* False for the out-of-band value *)
    function Decode(R: TJbReader; out V: Integer): Boolean;
    function DecodeReq(R: TJbReader): Integer;
  end;

  TJbRegionInfo = record
    W, H, X, Y: Integer;
    Op: Integer;
  end;

  TJbSegKind = (jsSymbols, jsPatterns, jsTable, jsRegion);

  (* what a segment leaves for later segments *)
  TJbStored = class
  public
    Num: Cardinal;
    Kind: TJbSegKind;
    Bitmaps: TList;        (* jsSymbols, jsPatterns (not owned) *)
    Table: TJbHuff;        (* jsTable (owned) *)
    Region: TJbBitmap;     (* jsRegion (not owned) *)
    Info: TJbRegionInfo;
    constructor Create(ANum: Cardinal; AKind: TJbSegKind);
    destructor Destroy; override;
  end;

  TJbSegHeader = record
    Num: Cardinal;
    SegType: Integer;
    Refs: array of Cardinal;
    Page: Cardinal;
    Len: Cardinal;
    DataStart, DataEnd: Integer;
  end;

  TJbDecoder = class
  private
    FAll: TObjectList;       (* every bitmap (owned) *)
    FStored: TObjectList;    (* TJbStored (owned) *)
    FPage: TJbBitmap;
    FPageDefault: Byte;
    FPageOp: Integer;
    FOpOverride: Boolean;
    FHeightUnknown: Boolean;
    FStdTables: array[1..15] of TJbHuff;
    FHintW, FHintH: Integer;
    FPageNum: Cardinal;      (* the page decoded (the first one) *)
    function NewBitmap(W, H: Integer): TJbBitmap;
    function Find(Num: Cardinal; Kind: TJbSegKind): TJbStored;
    function StdTable(N: Integer): TJbHuff;
    function CustomTable(const Refs: array of Cardinal; var Index: Integer): TJbHuff;
    procedure CollectSymbols(const Refs: array of Cardinal; L: TList);
    procedure EnsurePage(Bottom: Integer);
    procedure DrawRegion(const Info: TJbRegionInfo; B: TJbBitmap);
    function DecodeGeneric(MMR: Boolean; W, H, Template: Integer; TPGDON: Boolean;
      Skip: TJbBitmap; const AT: TJbPtArray; Ctx: TJbCtx): TJbBitmap;
    function DecodeMMR(const Data: TBytes; S, E, W, H: Integer; EndOfBlock: Boolean;
      out Consumed: Integer): TJbBitmap;
    function DecodeRefinement(W, H, Template: Integer; Ref: TJbBitmap; DX, DY: Integer;
      TPGRON: Boolean; const AT: TJbPtArray; Ctx: TJbCtx): TJbBitmap;
    function DecodeTextRegion(Huffman, Refine: Boolean; W, H, DefPixel, NumInst, StripSize: Integer;
      Syms: TList; SymCodeLen: Integer; Transposed: Boolean; DSOffset, RefCorner, Op: Integer;
      SymIdTable, TFS, TDS, TDT: TJbHuff; RTemplate: Integer; const RAT: TJbPtArray;
      Ctx: TJbCtx; LogStrip: Integer; HIn: TJbReader; const RTabs: array of TJbHuff): TJbBitmap;
    (* pdf16: a refinement bitmap of a Huffman-coded region: BMSIZE bytes of
       arithmetic coded data from the next byte boundary of HIn *)
    function DecodeHuffRefinement(W, H, Template: Integer; Ref: TJbBitmap; DX, DY,
      BmSize: Integer; const AT: TJbPtArray; Ctx: TJbCtx; HIn: TJbReader): TJbBitmap;
    procedure SegSymbolDict(const Sh: TJbSegHeader; const D: TBytes);
    procedure SegTextRegion(const Sh: TJbSegHeader; const D: TBytes);
    procedure SegPatternDict(const Sh: TJbSegHeader; const D: TBytes);
    procedure SegHalftone(const Sh: TJbSegHeader; const D: TBytes);
    procedure SegGeneric(const Sh: TJbSegHeader; const D: TBytes);
    procedure SegRefinement(const Sh: TJbSegHeader; const D: TBytes);
    procedure SegPageInfo(const Sh: TJbSegHeader; const D: TBytes);
    procedure SegTables(const Sh: TJbSegHeader; const D: TBytes);
    procedure SegEndOfStripe(const Sh: TJbSegHeader; const D: TBytes);
    procedure ProcessSegment(const Sh: TJbSegHeader; const D: TBytes);
    procedure StoreRegion(Num: Cardinal; const Info: TJbRegionInfo; B: TJbBitmap);
  public
    constructor Create;
    destructor Destroy; override;
    (* reads the segments of D[S..E-1]; RandomAccess: all headers first *)
    procedure ReadSegments(const D: TBytes; S, E: Integer; RandomAccess: Boolean);
    function PackedPage(out W, H: Integer): TBytes;
  end;

procedure JbFail(const S: string);
begin
  raise EJbig2.Create('JBIG2: ' + S);
end;

function CeilLog2(N: Integer): Integer;
begin
  Result := 0;
  while (Int64(1) shl Result) < N do Inc(Result);
end;

function FloorHalf(V: Integer): Integer;
begin
  if V >= 0 then Result := V div 2 else Result := -((-V + 1) div 2);
end;

function RdU32(const D: TBytes; P, E: Integer): Cardinal;
begin
  if (P < 0) or (P + 4 > E) then JbFail('data truncated');
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

function RdU16(const D: TBytes; P, E: Integer): Integer;
begin
  if (P < 0) or (P + 2 > E) then JbFail('data truncated');
  Result := (D[P] shl 8) or D[P + 1];
end;

function RdU8(const D: TBytes; P, E: Integer): Integer;
begin
  if (P < 0) or (P >= E) then JbFail('data truncated');
  Result := D[P];
end;

function RdS8(const D: TBytes; P, E: Integer): Integer;
begin
  Result := RdU8(D, P, E);
  if Result >= 128 then Dec(Result, 256);
end;

function RdS32(const D: TBytes; P, E: Integer): Integer;
begin
  Result := Integer(RdU32(D, P, E));
end;

const
  MaxJbPixels = 1 shl 28;

(* ---------------------------------------------------------------- bitmaps *)

constructor TJbBitmap.Create(AW, AH: Integer);
begin
  inherited Create;
  if (AW < 0) or (AH < 0) or ((AW > 0) and (AH > MaxJbPixels div AW)) then
    JbFail('bitmap too large');
  W := AW;
  H := AH;
  SetLength(D, W * H);
  if W * H > 0 then FillChar(D[0], W * H, 0);
end;

function TJbBitmap.Get(X, Y: Integer): Integer;
begin
  if (X < 0) or (Y < 0) or (X >= W) or (Y >= H) then Result := 0
  else Result := D[Y * W + X];
end;

procedure TJbBitmap.Fill(V: Byte);
begin
  if W * H > 0 then FillChar(D[0], W * H, V);
end;

function TJbBitmap.Sub(X0, AW: Integer): TJbBitmap;
var
  Y, N: Integer;
begin
  Result := TJbBitmap.Create(AW, H);
  N := AW;
  if X0 + N > W then N := W - X0;
  if (N > 0) and (X0 >= 0) then
    for Y := 0 to H - 1 do
      Move(D[Y * W + X0], Result.D[Y * AW], N);
end;

(* combination operators: 0 OR, 1 AND, 2 XOR, 3 XNOR, 4 REPLACE *)
procedure Compose(Dst, Src: TJbBitmap; X, Y, Op: Integer);
var
  I, J, SX0, SX1, DY: Integer;
  PD, PS: PByte;
begin
  SX0 := 0;
  if X < 0 then SX0 := -X;
  SX1 := Src.W;
  if X + SX1 > Dst.W then SX1 := Dst.W - X;
  if SX1 <= SX0 then Exit;
  for I := 0 to Src.H - 1 do
  begin
    DY := Y + I;
    if (DY < 0) or (DY >= Dst.H) then Continue;
    PD := @Dst.D[DY * Dst.W + X + SX0];
    PS := @Src.D[I * Src.W + SX0];
    for J := SX0 to SX1 - 1 do
    begin
      case Op of
        0: PD^ := PD^ or PS^;
        1: PD^ := PD^ and PS^;
        2: PD^ := PD^ xor PS^;
        3: PD^ := (PD^ xor PS^) xor 1;
      else
        PD^ := PS^;
      end;
      Inc(PD);
      Inc(PS);
    end;
  end;
end;

(* ---------------------------------------------------------------- MQ decoder (Annex E) *)

constructor TJbArith.Create(const Data: TBytes; S, E: Integer);
begin
  inherited Create;
  FData := Data;
  if E > Length(Data) then E := Length(Data);
  FBp := S;
  FEnd := E;
  FCHigh := ByteAt(S);
  if FCHigh < 0 then FCHigh := 0;
  FCLow := 0;
  ByteIn;
  FCHigh := ((FCHigh shl 7) and $FFFF) or ((FCLow shr 9) and $7F);
  FCLow := (FCLow shl 7) and $FFFF;
  Dec(FCt, 7);
  FA := $8000;
end;

function TJbArith.ByteAt(I: Integer): Integer;
begin
  if (I >= 0) and (I < FEnd) then Result := FData[I] else Result := -1;
end;

procedure TJbArith.ByteIn;
var
  B, B1: Integer;
begin
  B := ByteAt(FBp);
  if B = $FF then
  begin
    B1 := ByteAt(FBp + 1);
    if B1 > $8F then
    begin
      Inc(FCLow, $FF00);
      FCt := 8;
    end
    else
    begin
      Inc(FBp);
      if B1 < 0 then B1 := 0;
      Inc(FCLow, B1 shl 9);
      FCt := 7;
    end;
  end
  else
  begin
    Inc(FBp);
    if FBp < FEnd then Inc(FCLow, FData[FBp] shl 8) else Inc(FCLow, $FF00);
    FCt := 8;
  end;
  if FCLow > $FFFF then
  begin
    Inc(FCHigh, FCLow shr 16);
    FCLow := FCLow and $FFFF;
  end;
end;

function TJbArith.ReadBit(Cx: PJbCx; Pos: Integer): Integer;
var
  Idx, Mps, Qe, A, D: Integer;
begin
  Idx := Cx^[Pos] shr 1;
  Mps := Cx^[Pos] and 1;
  if Idx > 46 then Idx := 46;
  Qe := JbQe[Idx].Qe;
  A := FA - Qe;
  if FCHigh < Qe then
  begin
    if A < Qe then
    begin
      A := Qe;
      D := Mps;
      Idx := JbQe[Idx].NMps;
    end
    else
    begin
      A := Qe;
      D := 1 xor Mps;
      if JbQe[Idx].Sw = 1 then Mps := D;
      Idx := JbQe[Idx].NLps;
    end;
  end
  else
  begin
    Dec(FCHigh, Qe);
    if (A and $8000) <> 0 then
    begin
      FA := A;
      Result := Mps;
      Exit;
    end;
    if A < Qe then
    begin
      D := 1 xor Mps;
      if JbQe[Idx].Sw = 1 then Mps := D;
      Idx := JbQe[Idx].NLps;
    end
    else
    begin
      D := Mps;
      Idx := JbQe[Idx].NMps;
    end;
  end;
  repeat
    if FCt = 0 then ByteIn;
    A := A shl 1;
    FCHigh := ((FCHigh shl 1) and $FFFF) or ((FCLow shr 15) and 1);
    FCLow := (FCLow shl 1) and $FFFF;
    Dec(FCt);
  until (A and $8000) <> 0;
  FA := A;
  Cx^[Pos] := (Idx shl 1) or Mps;
  Result := D;
end;

(* ---------------------------------------------------------------- contexts *)

constructor TJbCtx.Create(const AData: TBytes; AS_, AE: Integer);
begin
  inherited Create;
  Data := AData;
  S := AS_;
  E := AE;
end;

destructor TJbCtx.Destroy;
begin
  FDec.Free;
  inherited;
end;

function TJbCtx.Dec: TJbArith;
begin
  if FDec = nil then FDec := TJbArith.Create(Data, S, E);
  Result := FDec;
end;

procedure TJbCtx.Restart(AS_, AE: Integer);
begin
  FreeAndNil(FDec);
  S := AS_;
  E := AE;
end;

function TJbCtx.Cx(P: TJbProc; MinSize: Integer): PJbCx;
var
  Old: Integer;
begin
  if Length(FCx[P]) < MinSize then
  begin
    Old := Length(FCx[P]);
    SetLength(FCx[P], MinSize);
    FillChar(FCx[P][Old], MinSize - Old, 0);
  end;
  Result := PJbCx(@FCx[P][0]);
end;

(* A.2: False for OOB *)
function DecodeInt(Ctx: TJbCtx; P: TJbProc; out V: Integer): Boolean;
var
  Cx: PJbCx;
  Dc: TJbArith;
  Prev: Integer;
  Sign: Integer;
  Val: Int64;

  function Bits(N: Integer): Int64;
  var
    I, B: Integer;
  begin
    Result := 0;
    for I := 0 to N - 1 do
    begin
      B := Dc.ReadBit(Cx, Prev);
      if Prev < 256 then Prev := (Prev shl 1) or B
      else Prev := (((Prev shl 1) or B) and 511) or 256;
      Result := (Result shl 1) or B;
    end;
  end;

begin
  Cx := Ctx.Cx(P);
  Dc := Ctx.Dec;
  Prev := 1;
  Sign := Bits(1);
  if Bits(1) = 0 then Val := Bits(2)
  else if Bits(1) = 0 then Val := Bits(4) + 4
  else if Bits(1) = 0 then Val := Bits(6) + 20
  else if Bits(1) = 0 then Val := Bits(8) + 84
  else if Bits(1) = 0 then Val := Bits(12) + 340
  else Val := Bits(32) + 4436;
  V := 0;
  if (Sign = 1) and (Val = 0) then
  begin
    Result := False;
    Exit;
  end;
  if Sign = 1 then Val := -Val;
  if (Val > MaxInt) or (Val < -MaxInt) then
  begin
    Result := False;
    Exit;
  end;
  V := Integer(Val);
  Result := True;
end;

function DecodeIntReq(Ctx: TJbCtx; P: TJbProc): Integer;
begin
  if not DecodeInt(Ctx, P, Result) then JbFail('unexpected out-of-band value');
end;

(* A.3 *)
function DecodeIAID(Ctx: TJbCtx; CodeLen: Integer): Integer;
var
  Cx: PJbCx;
  Dc: TJbArith;
  I, Prev: Integer;
begin
  if CodeLen > 24 then JbFail('symbol code length too large');
  Cx := Ctx.Cx(jpIAID, Integer(1) shl (CodeLen + 1));
  Dc := Ctx.Dec;
  Prev := 1;
  for I := 0 to CodeLen - 1 do
    Prev := (Prev shl 1) or Dc.ReadBit(Cx, Prev);
  Result := Prev - (Integer(1) shl CodeLen);
end;

(* ---------------------------------------------------------------- bit reader *)

constructor TJbReader.Create(const AData: TBytes; AS_, AE: Integer);
begin
  inherited Create;
  Data := AData;
  Pos := AS_;
  if AE > Length(AData) then AE := Length(AData);
  E := AE;
  Shift := -1;
end;

function TJbReader.ReadBit: Integer;
begin
  if Shift < 0 then
  begin
    if Pos >= E then JbFail('end of data while reading bits');
    Cur := Data[Pos];
    Inc(Pos);
    Shift := 7;
  end;
  Result := (Cur shr Shift) and 1;
  Dec(Shift);
end;

function TJbReader.ReadBits(N: Integer): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to N do Result := (Result shl 1) or ReadBit;
end;

procedure TJbReader.ByteAlign;
begin
  Shift := -1;
end;

(* ---------------------------------------------------------------- Huffman tables (Annex B) *)

constructor TJbHuff.Create(const L: TJbHuffLineArray; CodesDone: Boolean);
var
  I, CurLen, FirstCode, CurCode: Integer;
  Hist: array of Integer;
begin
  inherited Create;
  Lines := Copy(L, 0, Length(L));
  MaxLen := 0;
  for I := 0 to High(Lines) do
    if Lines[I].PL > MaxLen then MaxLen := Lines[I].PL;
  if MaxLen > 32 then JbFail('Huffman code too long');
  if not CodesDone then
  begin
    (* B.3 *)
    SetLength(Hist, MaxLen + 1);
    for I := 0 to MaxLen do Hist[I] := 0;
    for I := 0 to High(Lines) do Inc(Hist[Lines[I].PL]);
    Hist[0] := 0;
    FirstCode := 0;
    for CurLen := 1 to MaxLen do
    begin
      FirstCode := (FirstCode + Hist[CurLen - 1]) shl 1;
      CurCode := FirstCode;
      for I := 0 to High(Lines) do
        if Lines[I].PL = CurLen then
        begin
          Lines[I].PC := CurCode;
          Inc(CurCode);
        end;
    end;
  end;
end;

function TJbHuff.Decode(R: TJbReader; out V: Integer): Boolean;
var
  Code, Len, I: Integer;
  Ofs: Int64;
begin
  Code := 0;
  V := 0;
  for Len := 1 to MaxLen do
  begin
    Code := (Code shl 1) or R.ReadBit;
    for I := 0 to High(Lines) do
      if (Lines[I].PL = Len) and (Lines[I].PC = Code) then
      begin
        if Lines[I].OOB then
        begin
          Result := False;
          Exit;
        end;
        Ofs := R.ReadBits(Lines[I].RL);
        if Lines[I].Low then Ofs := Int64(Lines[I].Lo) - Ofs else Ofs := Int64(Lines[I].Lo) + Ofs;
        if (Ofs > MaxInt) or (Ofs < -MaxInt) then JbFail('Huffman value out of range');
        V := Integer(Ofs);
        Result := True;
        Exit;
      end;
  end;
  JbFail('invalid Huffman code');
  Result := False;
end;

function TJbHuff.DecodeReq(R: TJbReader): Integer;
begin
  if not Decode(R, Result) then JbFail('unexpected out-of-band value');
end;

(* ---------------------------------------------------------------- stored segment results *)

constructor TJbStored.Create(ANum: Cardinal; AKind: TJbSegKind);
begin
  inherited Create;
  Num := ANum;
  Kind := AKind;
  Bitmaps := TList.Create;
end;

destructor TJbStored.Destroy;
begin
  Bitmaps.Free;
  Table.Free;
  inherited;
end;

(* ---------------------------------------------------------------- decoder *)

constructor TJbDecoder.Create;
begin
  inherited Create;
  FAll := TObjectList.Create(True);
  FStored := TObjectList.Create(True);
end;

destructor TJbDecoder.Destroy;
var
  I: Integer;
begin
  for I := 1 to 15 do FStdTables[I].Free;
  FStored.Free;
  FAll.Free;
  FPage.Free;
  inherited;
end;

function TJbDecoder.NewBitmap(W, H: Integer): TJbBitmap;
begin
  Result := TJbBitmap.Create(W, H);
  FAll.Add(Result);
end;

function TJbDecoder.Find(Num: Cardinal; Kind: TJbSegKind): TJbStored;
var
  I: Integer;
begin
  for I := FStored.Count - 1 downto 0 do
  begin
    Result := TJbStored(FStored[I]);
    if (Result.Num = Num) and (Result.Kind = Kind) then Exit;
  end;
  Result := nil;
end;

function TJbDecoder.StdTable(N: Integer): TJbHuff;
var
  L: TJbHuffLineArray;
  I: Integer;
begin
  if (N < 1) or (N > 15) then JbFail('no such standard table');
  if FStdTables[N] = nil then
  begin
    SetLength(L, JbStdCount[N]);
    for I := 0 to JbStdCount[N] - 1 do L[I] := JbStdLines[JbStdStart[N] + I];
    FStdTables[N] := TJbHuff.Create(L, True);
  end;
  Result := FStdTables[N];
end;

function TJbDecoder.CustomTable(const Refs: array of Cardinal; var Index: Integer): TJbHuff;
var
  I, Cur: Integer;
  S: TJbStored;
begin
  Cur := 0;
  for I := 0 to High(Refs) do
  begin
    S := Find(Refs[I], jsTable);
    if S <> nil then
    begin
      if Cur = Index then
      begin
        Inc(Index);
        Result := S.Table;
        Exit;
      end;
      Inc(Cur);
    end;
  end;
  JbFail('custom Huffman table not found');
  Result := nil;
end;

procedure TJbDecoder.CollectSymbols(const Refs: array of Cardinal; L: TList);
var
  I, J: Integer;
  S: TJbStored;
begin
  for I := 0 to High(Refs) do
  begin
    S := Find(Refs[I], jsSymbols);
    if S <> nil then
      for J := 0 to S.Bitmaps.Count - 1 do L.Add(S.Bitmaps[J]);
  end;
end;

(* 6.2: the template pixels, the most significant bit of the context first;
   negative X marks adaptive pixel -X - 1 *)
type
  TJbTplEntry = record
    X, Y: Integer;
  end;

const
  Tpl0: array[0..15] of TJbTplEntry = (
    (X: -4; Y: 0), (X: -1; Y: -2), (X: 0; Y: -2), (X: 1; Y: -2), (X: -3; Y: 0), (X: -2; Y: 0),
    (X: -2; Y: -1), (X: -1; Y: -1), (X: 0; Y: -1), (X: 1; Y: -1), (X: 2; Y: -1), (X: -1; Y: 0),
    (X: -4; Y: 0), (X: -3; Y: 0), (X: -2; Y: 0), (X: -1; Y: 0));
  (* entries 0, 4, 5, 11 of template 0 are the adaptive pixels A4, A3, A2, A1 *)
  Tpl1: array[0..12] of TJbTplEntry = (
    (X: -1; Y: -2), (X: 0; Y: -2), (X: 1; Y: -2), (X: 2; Y: -2), (X: -2; Y: -1), (X: -1; Y: -1),
    (X: 0; Y: -1), (X: 1; Y: -1), (X: 2; Y: -1), (X: 0; Y: 0), (X: -3; Y: 0), (X: -2; Y: 0),
    (X: -1; Y: 0));
  Tpl2: array[0..9] of TJbTplEntry = (
    (X: -1; Y: -2), (X: 0; Y: -2), (X: 1; Y: -2), (X: -2; Y: -1), (X: -1; Y: -1), (X: 0; Y: -1),
    (X: 1; Y: -1), (X: 0; Y: 0), (X: -2; Y: 0), (X: -1; Y: 0));
  Tpl3: array[0..9] of TJbTplEntry = (
    (X: -3; Y: -1), (X: -2; Y: -1), (X: -1; Y: -1), (X: 0; Y: -1), (X: 1; Y: -1), (X: 0; Y: 0),
    (X: -4; Y: 0), (X: -3; Y: 0), (X: -2; Y: 0), (X: -1; Y: 0));
  (* 6.2.5.7: the context of the typical prediction pseudo-pixel *)
  SltpCx: array[0..3] of Integer = ($9B25, $0795, $00E5, $0195);

function TJbDecoder.DecodeGeneric(MMR: Boolean; W, H, Template: Integer; TPGDON: Boolean;
  Skip: TJbBitmap; const AT: TJbPtArray; Ctx: TJbCtx): TJbBitmap;
var
  TX, TY, TOfs: array[0..15] of Integer;
  N, K, I, J, MinX, MaxX, MinY, Cxv, Ltp, Consumed: Integer;
  Cx: PJbCx;
  Dc: TJbArith;
  B: TJbBitmap;
  Row: PByte;

  procedure SetEntry(Idx, X, Y: Integer);
  begin
    TX[Idx] := X;
    TY[Idx] := Y;
  end;

  procedure SetAT(Idx, A: Integer);
  begin
    if A <= High(AT) then SetEntry(Idx, AT[A].X, AT[A].Y)
    else SetEntry(Idx, 0, -1);
  end;

begin
  if MMR then
  begin
    Result := DecodeMMR(Ctx.Data, Ctx.S, Ctx.E, W, H, False, Consumed);
    Exit;
  end;
  case Template of
    0:
      begin
        N := 16;
        for K := 0 to 15 do SetEntry(K, Tpl0[K].X, Tpl0[K].Y);
        SetAT(0, 3); SetAT(4, 2); SetAT(5, 1); SetAT(11, 0);
      end;
    1:
      begin
        N := 13;
        for K := 0 to 12 do SetEntry(K, Tpl1[K].X, Tpl1[K].Y);
        SetAT(9, 0);
      end;
    2:
      begin
        N := 10;
        for K := 0 to 9 do SetEntry(K, Tpl2[K].X, Tpl2[K].Y);
        SetAT(7, 0);
      end;
  else
    N := 10;
    for K := 0 to 9 do SetEntry(K, Tpl3[K].X, Tpl3[K].Y);
    SetAT(5, 0);
  end;
  MinX := 0; MaxX := 0; MinY := 0;
  for K := 0 to N - 1 do
  begin
    if TX[K] < MinX then MinX := TX[K];
    if TX[K] > MaxX then MaxX := TX[K];
    if TY[K] < MinY then MinY := TY[K];
    TOfs[K] := TY[K] * W + TX[K];
  end;
  B := NewBitmap(W, H);
  Result := B;
  if W * H = 0 then Exit;
  Cx := Ctx.Cx(jpGB);
  Dc := Ctx.Dec;
  Ltp := 0;
  for I := 0 to H - 1 do
  begin
    if TPGDON then
    begin
      Ltp := Ltp xor Dc.ReadBit(Cx, SltpCx[Template and 3]);
      if Ltp <> 0 then
      begin
        if I > 0 then Move(B.D[(I - 1) * W], B.D[I * W], W);
        Continue;
      end;
    end;
    Row := @B.D[I * W];
    for J := 0 to W - 1 do
    begin
      if (Skip <> nil) and (Skip.D[I * W + J] <> 0) then
      begin
        Row^ := 0;
        Inc(Row);
        Continue;
      end;
      Cxv := 0;
      if (J + MinX >= 0) and (J + MaxX < W) and (I + MinY >= 0) then
      begin
        for K := 0 to N - 1 do
          Cxv := (Cxv shl 1) or B.D[I * W + J + TOfs[K]];
      end
      else
        for K := 0 to N - 1 do
          Cxv := (Cxv shl 1) or B.Get(J + TX[K], I + TY[K]);
      Row^ := Dc.ReadBit(Cx, Cxv);
      Inc(Row);
    end;
  end;
end;

function TJbDecoder.DecodeMMR(const Data: TBytes; S, E, W, H: Integer; EndOfBlock: Boolean;
  out Consumed: Integer): TJbBitmap;
var
  P: TCcittParams;
  Dc: TCcittDecoder;
  X, Y, C, Sh: Integer;
  Eof: Boolean;
begin
  Result := NewBitmap(W, H);
  Consumed := S;
  if W * H = 0 then Exit;
  P := DefaultCcittParams;
  P.K := -1;
  P.Columns := W;
  P.Rows := H;
  P.BlackIs1 := True;
  P.EndOfBlock := EndOfBlock;
  Dc := TCcittDecoder.Create(Data, S, E, P);
  try
    Eof := False;
    C := 0;
    for Y := 0 to H - 1 do
    begin
      Sh := -1;
      for X := 0 to W - 1 do
      begin
        if Sh < 0 then
        begin
          if Eof then C := 0
          else
          begin
            C := Dc.ReadNextChar;
            if C < 0 then
            begin
              C := 0;
              Eof := True;
            end;
          end;
          Sh := 7;
        end;
        Result.D[Y * W + X] := (C shr Sh) and 1;
        Dec(Sh);
      end;
    end;
    if EndOfBlock then Dc.SkipEOFB;
    Consumed := Dc.ConsumedPos;
  finally
    Dc.Free;
  end;
end;

(* 6.3: refinement templates, coding pixels then reference pixels, most
   significant first (pdf.js order: any fixed order gives the same decoding,
   the typical prediction context is the one with only the reference
   centre pixel set) *)
function TJbDecoder.DecodeRefinement(W, H, Template: Integer; Ref: TJbBitmap; DX, DY: Integer;
  TPGRON: Boolean; const AT: TJbPtArray; Ctx: TJbCtx): TJbBitmap;
var
  CoX, CoY: array[0..4] of Integer;
  RX, RY: array[0..8] of Integer;
  NC, NR, I, J, K, Cxv, Ltp, V, X0, Y0, A, B2: Integer;
  Cx: PJbCx;
  Dc: TJbArith;
  Bm: TJbBitmap;
  Same: Boolean;

  procedure C(Idx, X, Y: Integer);
  begin
    CoX[Idx] := X;
    CoY[Idx] := Y;
  end;

  procedure R(Idx, X, Y: Integer);
  begin
    RX[Idx] := X;
    RY[Idx] := Y;
  end;

begin
  if Template = 0 then
  begin
    NC := 4;
    C(0, 0, -1); C(1, 1, -1); C(2, -1, 0);
    if Length(AT) > 0 then C(3, AT[0].X, AT[0].Y) else C(3, -1, -1);
    NR := 9;
    R(0, 0, -1); R(1, 1, -1); R(2, -1, 0); R(3, 0, 0); R(4, 1, 0);
    R(5, -1, 1); R(6, 0, 1); R(7, 1, 1);
    if Length(AT) > 1 then R(8, AT[1].X, AT[1].Y) else R(8, -1, -1);
  end
  else
  begin
    NC := 4;
    C(0, -1, -1); C(1, 0, -1); C(2, 1, -1); C(3, -1, 0);
    NR := 6;
    R(0, 0, -1); R(1, -1, 0); R(2, 0, 0); R(3, 1, 0); R(4, 0, 1); R(5, 1, 1);
  end;
  Bm := NewBitmap(W, H);
  Result := Bm;
  if W * H = 0 then Exit;
  Cx := Ctx.Cx(jpGR);
  Dc := Ctx.Dec;
  Ltp := 0;
  for I := 0 to H - 1 do
  begin
    if TPGRON then
    begin
      if Template = 0 then K := $0020 else K := $0008;
      Ltp := Ltp xor Dc.ReadBit(Cx, K);
    end;
    for J := 0 to W - 1 do
    begin
      if Ltp <> 0 then
      begin
        (* 6.3.5.6: TPGRPIX when the 3 x 3 reference neighbourhood is uniform *)
        X0 := J - DX;
        Y0 := I - DY;
        V := Ref.Get(X0, Y0);
        Same := True;
        for A := -1 to 1 do
          for B2 := -1 to 1 do
            if Ref.Get(X0 + B2, Y0 + A) <> V then Same := False;
        if Same then
        begin
          Bm.D[I * W + J] := V;
          Continue;
        end;
      end;
      Cxv := 0;
      for K := 0 to NC - 1 do
        Cxv := (Cxv shl 1) or Bm.Get(J + CoX[K], I + CoY[K]);
      for K := 0 to NR - 1 do
        Cxv := (Cxv shl 1) or Ref.Get(J + RX[K] - DX, I + RY[K] - DY);
      Bm.D[I * W + J] := Dc.ReadBit(Cx, Cxv);
    end;
  end;
end;

(* 6.4 *)
function TJbDecoder.DecodeTextRegion(Huffman, Refine: Boolean; W, H, DefPixel, NumInst, StripSize: Integer;
  Syms: TList; SymCodeLen: Integer; Transposed: Boolean; DSOffset, RefCorner, Op: Integer;
  SymIdTable, TFS, TDS, TDT: TJbHuff; RTemplate: Integer; const RAT: TJbPtArray;
  Ctx: TJbCtx; LogStrip: Integer; HIn: TJbReader; const RTabs: array of TJbHuff): TJbBitmap;
var
  StripT, FirstS, CurS, CurT, T, Id, I, DT, DFS, DS, RI, RDW, RDH, RDX, RDY, SW, SH, X, Y,
    BmSize: Integer;
  Sym: TJbBitmap;
begin
  (* pdf16: RTabs = SBHUFFRDW, RDH, RDX, RDY, RSIZE when Huffman and Refine *)
  if Huffman and Refine and (Length(RTabs) < 5) then JbFail('missing refinement tables');
  Result := NewBitmap(W, H);
  if DefPixel <> 0 then Result.Fill(1);
  if Huffman then StripT := -TDT.DecodeReq(HIn)
  else StripT := -DecodeIntReq(Ctx, jpIADT);
  StripT := StripT * StripSize;
  FirstS := 0;
  I := 0;
  while I < NumInst do
  begin
    if Huffman then DT := TDT.DecodeReq(HIn) else DT := DecodeIntReq(Ctx, jpIADT);
    Inc(StripT, DT * StripSize);
    if Huffman then DFS := TFS.DecodeReq(HIn) else DFS := DecodeIntReq(Ctx, jpIAFS);
    Inc(FirstS, DFS);
    CurS := FirstS;
    while True do
    begin
      CurT := 0;
      if StripSize > 1 then
      begin
        if Huffman then CurT := Integer(HIn.ReadBits(LogStrip))
        else CurT := DecodeIntReq(Ctx, jpIAIT);
      end;
      T := StripT + CurT;
      if Huffman then Id := SymIdTable.DecodeReq(HIn) else Id := DecodeIAID(Ctx, SymCodeLen);
      if (Id < 0) or (Id >= Syms.Count) then JbFail('symbol ID out of range');
      Sym := TJbBitmap(Syms[Id]);
      RI := 0;
      if Refine then
      begin
        if Huffman then RI := HIn.ReadBit else RI := DecodeIntReq(Ctx, jpIARI);
      end;
      if (RI <> 0) and Huffman then
      begin
        (* pdf16: 6.4.11 with SBHUFF = 1 *)
        RDW := RTabs[0].DecodeReq(HIn);
        RDH := RTabs[1].DecodeReq(HIn);
        RDX := RTabs[2].DecodeReq(HIn);
        RDY := RTabs[3].DecodeReq(HIn);
        BmSize := RTabs[4].DecodeReq(HIn);
        if (Sym.W + RDW < 0) or (Sym.H + RDH < 0) then JbFail('invalid refinement size');
        Sym := DecodeHuffRefinement(Sym.W + RDW, Sym.H + RDH, RTemplate, Sym,
          FloorHalf(RDW) + RDX, FloorHalf(RDH) + RDY, BmSize, RAT, Ctx, HIn);
      end
      else if RI <> 0 then
      begin
        RDW := DecodeIntReq(Ctx, jpIARDW);
        RDH := DecodeIntReq(Ctx, jpIARDH);
        RDX := DecodeIntReq(Ctx, jpIARDX);
        RDY := DecodeIntReq(Ctx, jpIARDY);
        Sym := DecodeRefinement(Sym.W + RDW, Sym.H + RDH, RTemplate, Sym,
          FloorHalf(RDW) + RDX, FloorHalf(RDH) + RDY, False, RAT, Ctx);
      end;
      SW := Sym.W;
      SH := Sym.H;
      (* 6.4.5 3 c vi - x: CURS is the symbol's left (or top) edge *)
      if not Transposed then
      begin
        X := CurS;
        if (RefCorner and 1) <> 0 then Y := T else Y := T - SH + 1;
      end
      else
      begin
        Y := CurS;
        if (RefCorner and 2) <> 0 then X := T - SW + 1 else X := T;
      end;
      Compose(Result, Sym, X, Y, Op);
      if Transposed then Inc(CurS, SH - 1) else Inc(CurS, SW - 1);
      Inc(I);
      if Huffman then
      begin
        if not TDS.Decode(HIn, DS) then Break;
      end
      else if not DecodeInt(Ctx, jpIADS, DS) then Break;
      Inc(CurS, DS + DSOffset);
    end;
  end;
end;

(* pdf16: 6.4.11.3 / 6.5.8.2.2 with Huffman coding: the refinement data
   start at the next byte boundary and are BMSIZE bytes long (the refinement
   contexts carry on from the earlier bitmaps of the region / dictionary,
   as in pdfium and jbig2dec); 0 = the rest of the data *)
function TJbDecoder.DecodeHuffRefinement(W, H, Template: Integer; Ref: TJbBitmap; DX, DY,
  BmSize: Integer; const AT: TJbPtArray; Ctx: TJbCtx; HIn: TJbReader): TJbBitmap;
var
  St, En: Integer;
begin
  HIn.ByteAlign;
  St := HIn.Pos;
  if (BmSize < 0) or (BmSize > HIn.E - St) then JbFail('invalid refinement data size');
  if BmSize = 0 then En := HIn.E else En := St + BmSize;
  Ctx.Restart(St, En);
  Result := DecodeRefinement(W, H, Template, Ref, DX, DY, False, AT, Ctx);
  HIn.Pos := St + BmSize;
end;

procedure ReadAT(const D: TBytes; var P: Integer; E, N: Integer; out AT: TJbPtArray);
var
  I: Integer;
begin
  SetLength(AT, N);
  for I := 0 to N - 1 do
  begin
    AT[I].X := RdS8(D, P, E);
    AT[I].Y := RdS8(D, P + 1, E);
    Inc(P, 2);
  end;
end;

function ReadRegionInfo(const D: TBytes; P, E: Integer): TJbRegionInfo;
begin
  Result.W := Integer(RdU32(D, P, E));
  Result.H := Integer(RdU32(D, P + 4, E));
  Result.X := RdS32(D, P + 8, E);
  Result.Y := RdS32(D, P + 12, E);
  Result.Op := RdU8(D, P + 16, E) and 7;
  if (Result.W < 0) or (Result.H < 0) then JbFail('invalid region size');
end;

(* 7.4.2, 6.5 *)
procedure TJbDecoder.SegSymbolDict(const Sh: TJbSegHeader; const D: TBytes);
var
  P, E, Flags, Template, RTemplate, NumEx, NumNew, CodeLen, CurH, CurW, TotW, DH, DW, First, I, J,
    NInst, Id, RDX, RDY, BmSize, XMin, Run, NIn, Consumed, Cur, Ix: Integer;
  Huffman, Refine, Flag: Boolean;
  AT, RAT: TJbPtArray;
  Ctx: TJbCtx;
  HIn: TJbReader;
  TDH, TDW, TBM, TAgg, TB1, TIds: TJbHuff;
  IdLines: TJbHuffLineArray;
  Inp, NewSyms, All: TList;
  Widths: array of Integer;
  WN: Integer;
  Bm, Coll: TJbBitmap;
  St: TJbStored;
  Flags2: array of Boolean;
begin
  P := Sh.DataStart;
  E := Sh.DataEnd;
  Flags := RdU16(D, P, E);
  Inc(P, 2);
  Huffman := (Flags and 1) <> 0;
  Refine := (Flags and 2) <> 0;
  Template := (Flags shr 10) and 3;
  RTemplate := (Flags shr 12) and 1;
  if not Huffman then
  begin
    if Template = 0 then ReadAT(D, P, E, 4, AT) else ReadAT(D, P, E, 1, AT);
  end;
  if Refine and (RTemplate = 0) then ReadAT(D, P, E, 2, RAT);
  NumEx := Integer(RdU32(D, P, E));
  NumNew := Integer(RdU32(D, P + 4, E));
  Inc(P, 8);
  if (NumNew < 0) or (NumNew > 1 shl 20) or (NumEx < 0) then JbFail('invalid symbol count');
  Widths := nil;
  Inp := TList.Create;
  NewSyms := TList.Create;
  All := TList.Create;
  Ctx := TJbCtx.Create(D, P, E);
  HIn := TJbReader.Create(D, P, E);
  try
    CollectSymbols(Sh.Refs, Inp);
    NIn := Inp.Count;
    CodeLen := CeilLog2(NIn + NumNew);
    TDH := nil; TDW := nil; TBM := nil; TAgg := nil; TB1 := nil;
    if Huffman then
    begin
      Ix := 0;
      case (Flags shr 2) and 3 of
        0: TDH := StdTable(4);
        1: TDH := StdTable(5);
        3: TDH := CustomTable(Sh.Refs, Ix);
      else
        JbFail('invalid SDHUFFDH');
      end;
      case (Flags shr 4) and 3 of
        0: TDW := StdTable(2);
        1: TDW := StdTable(3);
        3: TDW := CustomTable(Sh.Refs, Ix);
      else
        JbFail('invalid SDHUFFDW');
      end;
      if (Flags and $40) <> 0 then TBM := CustomTable(Sh.Refs, Ix) else TBM := StdTable(1);
      if (Flags and $80) <> 0 then TAgg := CustomTable(Sh.Refs, Ix) else TAgg := StdTable(1);
      TB1 := StdTable(1);
      if CodeLen < 1 then CodeLen := 1;
    end;
    CurH := 0;
    WN := 0;
    while NewSyms.Count < NumNew do
    begin
      if Huffman then DH := TDH.DecodeReq(HIn) else DH := DecodeIntReq(Ctx, jpIADH);
      Inc(CurH, DH);
      if (CurH < 0) or (CurH > 1 shl 16) then JbFail('invalid symbol height');
      CurW := 0;
      TotW := 0;
      First := WN;
      while True do
      begin
        if Huffman then
        begin
          if not TDW.Decode(HIn, DW) then Break;
        end
        else if not DecodeInt(Ctx, jpIADW, DW) then Break;
        if NewSyms.Count + (WN - First) >= NumNew then JbFail('too many symbols');
        Inc(CurW, DW);
        if (CurW < 0) or (CurW > 1 shl 16) then JbFail('invalid symbol width');
        Inc(TotW, CurW);
        if Refine and Huffman then
        begin
          (* pdf16: 6.5.8.2 with SDHUFF = 1: the tables of table 17, symbol
             IDs as SBSYMCODELEN-bit numbers *)
          NInst := TAgg.DecodeReq(HIn);
          All.Clear;
          for I := 0 to Inp.Count - 1 do All.Add(Inp[I]);
          for I := 0 to NewSyms.Count - 1 do All.Add(NewSyms[I]);
          if NInst > 1 then
          begin
            SetLength(IdLines, All.Count);
            for I := 0 to All.Count - 1 do
            begin
              IdLines[I].Lo := I; IdLines[I].PL := CodeLen; IdLines[I].RL := 0;
              IdLines[I].PC := I; IdLines[I].Low := False; IdLines[I].OOB := False;
            end;
            TIds := TJbHuff.Create(IdLines, True);
            try
              Bm := DecodeTextRegion(True, True, CurW, CurH, 0, NInst, 1, All, CodeLen, False, 0, 1, 0,
                TIds, StdTable(6), StdTable(8), StdTable(11), RTemplate, RAT, Ctx, 0, HIn,
                [StdTable(15), StdTable(15), StdTable(15), StdTable(15), StdTable(1)]);
            finally
              TIds.Free;
            end;
          end
          else
          begin
            Id := Integer(HIn.ReadBits(CodeLen));
            RDX := StdTable(15).DecodeReq(HIn);
            RDY := StdTable(15).DecodeReq(HIn);
            BmSize := StdTable(1).DecodeReq(HIn);
            if (Id < 0) or (Id >= All.Count) then JbFail('symbol ID out of range');
            Bm := DecodeHuffRefinement(CurW, CurH, RTemplate, TJbBitmap(All[Id]), RDX, RDY, BmSize,
              RAT, Ctx, HIn);
          end;
          NewSyms.Add(Bm);
        end
        else if Refine then
        begin
          (* 6.5.8.2 *)
          NInst := DecodeIntReq(Ctx, jpIAAI);
          All.Clear;
          for I := 0 to Inp.Count - 1 do All.Add(Inp[I]);
          for I := 0 to NewSyms.Count - 1 do All.Add(NewSyms[I]);
          if NInst > 1 then
            Bm := DecodeTextRegion(False, True, CurW, CurH, 0, NInst, 1, All, CodeLen, False, 0, 1, 0,
              nil, nil, nil, nil, RTemplate, RAT, Ctx, 0, nil, [])
          else
          begin
            Id := DecodeIAID(Ctx, CodeLen);
            RDX := DecodeIntReq(Ctx, jpIARDX);
            RDY := DecodeIntReq(Ctx, jpIARDY);
            if (Id < 0) or (Id >= All.Count) then JbFail('symbol ID out of range');
            Bm := DecodeRefinement(CurW, CurH, RTemplate, TJbBitmap(All[Id]), RDX, RDY, False, RAT, Ctx);
          end;
          NewSyms.Add(Bm);
        end
        else if Huffman then
        begin
          if WN >= Length(Widths) then SetLength(Widths, WN * 2 + 16);
          Widths[WN] := CurW;
          Inc(WN);
        end
        else
          NewSyms.Add(DecodeGeneric(False, CurW, CurH, Template, False, nil, AT, Ctx));
      end;
      if Huffman and not Refine then
      begin
        (* 6.5.9: the height class collective bitmap *)
        BmSize := TBM.DecodeReq(HIn);
        HIn.ByteAlign;
        if BmSize = 0 then
        begin
          Coll := NewBitmap(TotW, CurH);
          for J := 0 to CurH - 1 do
          begin
            for I := 0 to TotW - 1 do Coll.D[J * TotW + I] := HIn.ReadBit;
            HIn.ByteAlign;
          end;
        end
        else
        begin
          Coll := DecodeMMR(D, HIn.Pos, Min(HIn.Pos + BmSize, E), TotW, CurH, False, Consumed);
          HIn.Pos := HIn.Pos + BmSize;
        end;
        XMin := 0;
        for I := First to WN - 1 do
        begin
          Cur := Widths[I];
          Bm := Coll.Sub(XMin, Cur);
          FAll.Add(Bm);
          NewSyms.Add(Bm);
          Inc(XMin, Cur);
        end;
      end;
    end;
    (* 6.5.10 *)
    SetLength(Flags2, NIn + NumNew);
    J := 0;
    Flag := False;
    while J < NIn + NumNew do
    begin
      if Huffman then Run := TB1.DecodeReq(HIn) else Run := DecodeIntReq(Ctx, jpIAEX);
      if (Run < 0) or (Run > NIn + NumNew - J) then JbFail('invalid export run');
      for I := 1 to Run do
      begin
        Flags2[J] := Flag;
        Inc(J);
      end;
      Flag := not Flag;
    end;
    St := TJbStored.Create(Sh.Num, jsSymbols);
    FStored.Add(St);
    for I := 0 to NIn - 1 do
      if Flags2[I] then St.Bitmaps.Add(Inp[I]);
    for I := 0 to NumNew - 1 do
      if Flags2[NIn + I] then St.Bitmaps.Add(NewSyms[I]);
  finally
    HIn.Free;
    Ctx.Free;
    All.Free;
    NewSyms.Free;
    Inp.Free;
  end;
end;

(* 7.4.3.1.7 *)
function ReadSymbolIdTable(R: TJbReader; NumSyms: Integer): TJbHuff;
var
  L, Codes: TJbHuffLineArray;
  I, J, Len, Rep, RLen: Integer;
  RunTab: TJbHuff;
begin
  SetLength(L, 35);
  for I := 0 to 34 do
  begin
    L[I].Lo := I; L[I].PL := Integer(R.ReadBits(4)); L[I].RL := 0; L[I].PC := 0;
    L[I].Low := False; L[I].OOB := False;
  end;
  RunTab := TJbHuff.Create(L, False);
  try
    SetLength(Codes, NumSyms);
    I := 0;
    while I < NumSyms do
    begin
      Len := RunTab.DecodeReq(R);
      if Len >= 32 then
      begin
        case Len of
          32:
            begin
              if I = 0 then JbFail('no previous symbol ID code length');
              Rep := Integer(R.ReadBits(2)) + 3;
              RLen := Codes[I - 1].PL;
            end;
          33:
            begin
              Rep := Integer(R.ReadBits(3)) + 3;
              RLen := 0;
            end;
          34:
            begin
              Rep := Integer(R.ReadBits(7)) + 11;
              RLen := 0;
            end;
        else
          JbFail('invalid symbol ID code length');
          Rep := 0; RLen := 0;
        end;
        for J := 1 to Rep do
        begin
          if I >= NumSyms then Break;
          Codes[I].Lo := I; Codes[I].PL := RLen; Codes[I].RL := 0; Codes[I].PC := 0;
          Codes[I].Low := False; Codes[I].OOB := False;
          Inc(I);
        end;
      end
      else
      begin
        Codes[I].Lo := I; Codes[I].PL := Len; Codes[I].RL := 0; Codes[I].PC := 0;
        Codes[I].Low := False; Codes[I].OOB := False;
        Inc(I);
      end;
    end;
    R.ByteAlign;
    Result := TJbHuff.Create(Codes, False);
  finally
    RunTab.Free;
  end;
end;

(* 7.4.3 *)
procedure TJbDecoder.SegTextRegion(const Sh: TJbSegHeader; const D: TBytes);
var
  P, E, Flags, HFlags, LogStrip, RefCorner, Op, DefPix, DSOfs, RTemplate, NumInst, Ix, V: Integer;
  Huffman, Refine, Transposed: Boolean;
  Info: TJbRegionInfo;
  RAT: TJbPtArray;
  Syms: TList;
  Ctx: TJbCtx;
  HIn: TJbReader;
  SymId, TFS, TDS, TDT: TJbHuff;
  RTabs: array[0..4] of TJbHuff;
  Bm: TJbBitmap;
  K, Sel: Integer;
begin
  P := Sh.DataStart;
  E := Sh.DataEnd;
  Info := ReadRegionInfo(D, P, E);
  Inc(P, 17);
  Flags := RdU16(D, P, E);
  Inc(P, 2);
  Huffman := (Flags and 1) <> 0;
  Refine := (Flags and 2) <> 0;
  LogStrip := (Flags shr 2) and 3;
  RefCorner := (Flags shr 4) and 3;
  Transposed := (Flags and $40) <> 0;
  Op := (Flags shr 7) and 3;
  DefPix := (Flags shr 9) and 1;
  V := (Flags shr 10) and 31;
  if V >= 16 then DSOfs := V - 32 else DSOfs := V;
  RTemplate := (Flags shr 15) and 1;
  HFlags := 0;
  if Huffman then
  begin
    HFlags := RdU16(D, P, E);
    Inc(P, 2);
  end;
  if Refine and (RTemplate = 0) then ReadAT(D, P, E, 2, RAT);
  NumInst := Integer(RdU32(D, P, E));
  Inc(P, 4);
  Syms := TList.Create;
  Ctx := TJbCtx.Create(D, P, E);
  HIn := TJbReader.Create(D, P, E);
  SymId := nil;
  for K := 0 to 4 do RTabs[K] := nil;
  try
    CollectSymbols(Sh.Refs, Syms);
    TFS := nil; TDS := nil; TDT := nil;
    if Huffman then
    begin
      SymId := ReadSymbolIdTable(HIn, Syms.Count);
      Ix := 0;
      case HFlags and 3 of
        0: TFS := StdTable(6);
        1: TFS := StdTable(7);
        3: TFS := CustomTable(Sh.Refs, Ix);
      else
        JbFail('invalid SBHUFFFS');
      end;
      case (HFlags shr 2) and 3 of
        0: TDS := StdTable(8);
        1: TDS := StdTable(9);
        2: TDS := StdTable(10);
      else
        TDS := CustomTable(Sh.Refs, Ix);
      end;
      case (HFlags shr 4) and 3 of
        0: TDT := StdTable(11);
        1: TDT := StdTable(12);
        2: TDT := StdTable(13);
      else
        TDT := CustomTable(Sh.Refs, Ix);
      end;
      (* pdf16: SBHUFFRDW, RDH, RDX, RDY (B.14, B.15 or custom) and
         SBHUFFRSIZE (B.1 or custom), used when SBREFINE is 1 *)
      for K := 0 to 3 do
      begin
        RTabs[K] := nil;
        Sel := (HFlags shr (6 + 2 * K)) and 3;
        if Refine then
          case Sel of
            0: RTabs[K] := StdTable(14);
            1: RTabs[K] := StdTable(15);
            3: RTabs[K] := CustomTable(Sh.Refs, Ix);
          else
            JbFail('invalid refinement table selection');
          end;
      end;
      RTabs[4] := nil;
      if Refine then
      begin
        if (HFlags and $4000) <> 0 then RTabs[4] := CustomTable(Sh.Refs, Ix)
        else RTabs[4] := StdTable(1);
      end;
    end;
    Bm := DecodeTextRegion(Huffman, Refine, Info.W, Info.H, DefPix, NumInst, 1 shl LogStrip, Syms,
      CeilLog2(Syms.Count), Transposed, DSOfs, RefCorner, Op, SymId, TFS, TDS, TDT, RTemplate, RAT,
      Ctx, LogStrip, HIn, RTabs);
    if Sh.SegType = 4 then StoreRegion(Sh.Num, Info, Bm) else DrawRegion(Info, Bm);
  finally
    SymId.Free;
    HIn.Free;
    Ctx.Free;
    Syms.Free;
  end;
end;

(* 7.4.4, 6.7 *)
procedure TJbDecoder.SegPatternDict(const Sh: TJbSegHeader; const D: TBytes);
var
  P, E, Flags, PW, PH, Template, I: Integer;
  MaxIdx: Cardinal;
  MMR: Boolean;
  AT: TJbPtArray;
  Ctx: TJbCtx;
  Coll, Bm: TJbBitmap;
  St: TJbStored;
begin
  P := Sh.DataStart;
  E := Sh.DataEnd;
  Flags := RdU8(D, P, E);
  PW := RdU8(D, P + 1, E);
  PH := RdU8(D, P + 2, E);
  MaxIdx := RdU32(D, P + 3, E);
  Inc(P, 7);
  if MaxIdx > 65535 then JbFail('too many patterns');
  MMR := (Flags and 1) <> 0;
  Template := (Flags shr 1) and 3;
  SetLength(AT, 4);
  AT[0].X := -PW; AT[0].Y := 0;
  AT[1].X := -3; AT[1].Y := -1;
  AT[2].X := 2; AT[2].Y := -2;
  AT[3].X := -2; AT[3].Y := -2;
  Ctx := TJbCtx.Create(D, P, E);
  try
    Coll := DecodeGeneric(MMR, Integer(MaxIdx + 1) * PW, PH, Template, False, nil, AT, Ctx);
    St := TJbStored.Create(Sh.Num, jsPatterns);
    FStored.Add(St);
    for I := 0 to Integer(MaxIdx) do
    begin
      Bm := Coll.Sub(I * PW, PW);
      FAll.Add(Bm);
      St.Bitmaps.Add(Bm);
    end;
  finally
    Ctx.Free;
  end;
end;

function Floor256(V: Integer): Integer;
begin
  if V >= 0 then Result := V div 256 else Result := -((-V + 255) div 256);
end;

(* 7.4.5, 6.6 *)
procedure TJbDecoder.SegHalftone(const Sh: TJbSegHeader; const D: TBytes);
var
  P, E, Flags, Template, Op, DefPix, GW, GH, GX, GY, RX, RY, I, J, K, Bits, Gray, PIdx, X, Y,
    Pos, Consumed, NPat, PW, PH: Integer;
  MMR, EnableSkip: Boolean;
  Info: TJbRegionInfo;
  Pats: TJbStored;
  AT: TJbPtArray;
  Ctx: TJbCtx;
  Skip, Region: TJbBitmap;
  Planes: array of TJbBitmap;
  Values: array of Integer;
begin
  P := Sh.DataStart;
  E := Sh.DataEnd;
  Info := ReadRegionInfo(D, P, E);
  Inc(P, 17);
  Flags := RdU8(D, P, E);
  Inc(P);
  MMR := (Flags and 1) <> 0;
  Template := (Flags shr 1) and 3;
  EnableSkip := (Flags and 8) <> 0;
  Op := (Flags shr 4) and 7;
  DefPix := (Flags shr 7) and 1;
  GW := Integer(RdU32(D, P, E));
  GH := Integer(RdU32(D, P + 4, E));
  GX := RdS32(D, P + 8, E);
  GY := RdS32(D, P + 12, E);
  RX := RdU16(D, P + 16, E);
  RY := RdU16(D, P + 18, E);
  Inc(P, 20);
  if (GW < 0) or (GH < 0) or ((GW > 0) and (GH > MaxJbPixels div GW)) then JbFail('invalid halftone grid');
  Pats := nil;
  for I := 0 to High(Sh.Refs) do
    if Pats = nil then Pats := Find(Sh.Refs[I], jsPatterns);
  if (Pats = nil) or (Pats.Bitmaps.Count = 0) then JbFail('halftone region without patterns');
  NPat := Pats.Bitmaps.Count;
  PW := TJbBitmap(Pats.Bitmaps[0]).W;
  PH := TJbBitmap(Pats.Bitmaps[0]).H;
  Region := NewBitmap(Info.W, Info.H);
  if DefPix <> 0 then Region.Fill(1);
  Skip := nil;
  if EnableSkip then
  begin
    (* 6.6.5.1 *)
    Skip := NewBitmap(GW, GH);
    for I := 0 to GH - 1 do
      for J := 0 to GW - 1 do
      begin
        X := Floor256(GX + I * RY + J * RX);
        Y := Floor256(GY + I * RX - J * RY);
        if (X + PW <= 0) or (X >= Info.W) or (Y + PH <= 0) or (Y >= Info.H) then
          Skip.D[I * GW + J] := 1;
      end;
  end;
  Bits := CeilLog2(NPat);
  SetLength(AT, 4);
  if Template <= 1 then AT[0].X := 3 else AT[0].X := 2;
  AT[0].Y := -1;
  AT[1].X := -3; AT[1].Y := -1;
  AT[2].X := 2; AT[2].Y := -2;
  AT[3].X := -2; AT[3].Y := -2;
  SetLength(Planes, Bits);
  Ctx := TJbCtx.Create(D, P, E);
  try
    (* Annex C: the gray-scale bit planes, most significant first *)
    Pos := P;
    for K := Bits - 1 downto 0 do
    begin
      if MMR then
      begin
        Planes[K] := DecodeMMR(D, Pos, E, GW, GH, True, Consumed);
        Pos := Consumed;
      end
      else
        Planes[K] := DecodeGeneric(False, GW, GH, Template, False, Skip, AT, Ctx);
    end;
    SetLength(Values, GW * GH);
    for I := 0 to GW * GH - 1 do
    begin
      Gray := 0;
      PIdx := 0;
      for K := Bits - 1 downto 0 do
      begin
        Gray := Gray xor Planes[K].D[I];
        PIdx := PIdx or (Gray shl K);
      end;
      Values[I] := PIdx;
    end;
    (* 6.6.5.2 *)
    for I := 0 to GH - 1 do
      for J := 0 to GW - 1 do
      begin
        if (Skip <> nil) and (Skip.D[I * GW + J] <> 0) then Continue;
        PIdx := Values[I * GW + J];
        if PIdx >= NPat then PIdx := NPat - 1;
        X := Floor256(GX + I * RY + J * RX);
        Y := Floor256(GY + I * RX - J * RY);
        Compose(Region, TJbBitmap(Pats.Bitmaps[PIdx]), X, Y, Op);
      end;
  finally
    Ctx.Free;
  end;
  if Sh.SegType = 20 then StoreRegion(Sh.Num, Info, Region) else DrawRegion(Info, Region);
end;

(* 7.4.6 *)
procedure TJbDecoder.SegGeneric(const Sh: TJbSegHeader; const D: TBytes);
var
  P, E, Flags, Template: Integer;
  MMR, TP: Boolean;
  Info: TJbRegionInfo;
  AT: TJbPtArray;
  Ctx: TJbCtx;
  Bm: TJbBitmap;
begin
  P := Sh.DataStart;
  E := Sh.DataEnd;
  Info := ReadRegionInfo(D, P, E);
  Inc(P, 17);
  Flags := RdU8(D, P, E);
  Inc(P);
  MMR := (Flags and 1) <> 0;
  Template := (Flags shr 1) and 3;
  TP := (Flags and 8) <> 0;
  if not MMR then
  begin
    if Template = 0 then ReadAT(D, P, E, 4, AT) else ReadAT(D, P, E, 1, AT);
  end;
  Ctx := TJbCtx.Create(D, P, E);
  try
    Bm := DecodeGeneric(MMR, Info.W, Info.H, Template, TP, nil, AT, Ctx);
  finally
    Ctx.Free;
  end;
  if Sh.SegType = 36 then StoreRegion(Sh.Num, Info, Bm) else DrawRegion(Info, Bm);
end;

(* 7.4.7 *)
procedure TJbDecoder.SegRefinement(const Sh: TJbSegHeader; const D: TBytes);
var
  P, E, Flags, Template, I: Integer;
  TP: Boolean;
  Info: TJbRegionInfo;
  AT: TJbPtArray;
  Ctx: TJbCtx;
  Ref, Bm: TJbBitmap;
  St: TJbStored;
begin
  P := Sh.DataStart;
  E := Sh.DataEnd;
  Info := ReadRegionInfo(D, P, E);
  Inc(P, 17);
  Flags := RdU8(D, P, E);
  Inc(P);
  Template := Flags and 1;
  TP := (Flags and 2) <> 0;
  if Template = 0 then ReadAT(D, P, E, 2, AT);
  St := nil;
  for I := 0 to High(Sh.Refs) do
    if St = nil then St := Find(Sh.Refs[I], jsRegion);
  if St <> nil then Ref := St.Region
  else
  begin
    (* 7.4.7.4: refine the page itself *)
    EnsurePage(Info.Y + Info.H);
    Ref := NewBitmap(Info.W, Info.H);
    if FPage <> nil then Compose(Ref, FPage, -Info.X, -Info.Y, 4);
  end;
  Ctx := TJbCtx.Create(D, P, E);
  try
    Bm := DecodeRefinement(Info.W, Info.H, Template, Ref, 0, 0, TP, AT, Ctx);
  finally
    Ctx.Free;
  end;
  if Sh.SegType = 40 then StoreRegion(Sh.Num, Info, Bm)
  else
  begin
    if St = nil then Info.Op := 4;
    DrawRegion(Info, Bm);
  end;
end;

(* 7.4.8 *)
procedure TJbDecoder.SegPageInfo(const Sh: TJbSegHeader; const D: TBytes);
var
  P, E, W, H, Flags: Integer;
  HC: Cardinal;
begin
  P := Sh.DataStart;
  E := Sh.DataEnd;
  if FPage <> nil then Exit; (* one page per stream *)
  W := Integer(RdU32(D, P, E));
  HC := RdU32(D, P + 4, E);
  Flags := RdU8(D, P + 16, E);
  FHeightUnknown := HC = $FFFFFFFF;
  if FHeightUnknown then
  begin
    H := FHintH;
    if H < 0 then H := 0;
  end
  else H := Integer(HC);
  if (W <= 0) or (W > 1 shl 20) then JbFail('invalid page width');
  FPageDefault := (Flags shr 2) and 1;
  FPageOp := (Flags shr 3) and 3;
  FOpOverride := (Flags and $40) <> 0;
  FPage := TJbBitmap.Create(W, H);
  if FPageDefault <> 0 then FPage.Fill(1);
end;

procedure TJbDecoder.EnsurePage(Bottom: Integer);
var
  NB: TJbBitmap;
begin
  if FPage = nil then
  begin
    (* no page information segment: a page the size the PDF gives *)
    if FHintW <= 0 then JbFail('no page information');
    FPage := TJbBitmap.Create(FHintW, Max(FHintH, 0));
  end;
  if (Bottom > FPage.H) and FHeightUnknown then
  begin
    NB := TJbBitmap.Create(FPage.W, Bottom);
    if FPageDefault <> 0 then NB.Fill(1);
    if FPage.W * FPage.H > 0 then Move(FPage.D[0], NB.D[0], FPage.W * FPage.H);
    FPage.Free;
    FPage := NB;
  end;
end;

procedure TJbDecoder.DrawRegion(const Info: TJbRegionInfo; B: TJbBitmap);
var
  Op: Integer;
begin
  EnsurePage(Info.Y + Info.H);
  if FOpOverride then Op := Info.Op else Op := FPageOp;
  if Info.Op = 4 then Op := 4;
  Compose(FPage, B, Info.X, Info.Y, Op);
end;

procedure TJbDecoder.StoreRegion(Num: Cardinal; const Info: TJbRegionInfo; B: TJbBitmap);
var
  St: TJbStored;
begin
  St := TJbStored.Create(Num, jsRegion);
  St.Region := B;
  St.Info := Info;
  FStored.Add(St);
end;

(* 7.4.13, B.2 *)
procedure TJbDecoder.SegTables(const Sh: TJbSegHeader; const D: TBytes);
var
  P, E, Flags, Low, High_, PSB, RSB, Cur, PL, RL, N: Integer;
  R: TJbReader;
  L: TJbHuffLineArray;
  St: TJbStored;

  procedure Add(ALo, APL, ARL: Integer; ALow, AOOB: Boolean);
  begin
    if N >= Length(L) then SetLength(L, N * 2 + 8);
    L[N].Lo := ALo; L[N].PL := APL; L[N].RL := ARL; L[N].PC := 0;
    L[N].Low := ALow; L[N].OOB := AOOB;
    Inc(N);
  end;

begin
  P := Sh.DataStart;
  E := Sh.DataEnd;
  Flags := RdU8(D, P, E);
  Low := RdS32(D, P + 1, E);
  High_ := RdS32(D, P + 5, E);
  PSB := ((Flags shr 1) and 7) + 1;
  RSB := ((Flags shr 4) and 7) + 1;
  N := 0;
  R := TJbReader.Create(D, P + 9, E);
  try
    Cur := Low;
    repeat
      PL := Integer(R.ReadBits(PSB));
      RL := Integer(R.ReadBits(RSB));
      if RL > 31 then JbFail('invalid table range');
      Add(Cur, PL, RL, False, False);
      Inc(Cur, Integer(1) shl RL);
      if N > 4096 then JbFail('table too long');
    until Cur >= High_;
    PL := Integer(R.ReadBits(PSB));
    Add(Low - 1, PL, 32, True, False);
    PL := Integer(R.ReadBits(PSB));
    Add(High_, PL, 32, False, False);
    if (Flags and 1) <> 0 then
    begin
      PL := Integer(R.ReadBits(PSB));
      Add(0, PL, 0, False, True);
    end;
    SetLength(L, N);
  finally
    R.Free;
  end;
  St := TJbStored.Create(Sh.Num, jsTable);
  St.Table := TJbHuff.Create(L, False);
  FStored.Add(St);
end;

(* 7.4.10 *)
procedure TJbDecoder.SegEndOfStripe(const Sh: TJbSegHeader; const D: TBytes);
var
  Y: Integer;
begin
  Y := RdS32(D, Sh.DataStart, Sh.DataEnd);
  if FHeightUnknown and (Y >= 0) and (Y < 1 shl 20) then EnsurePage(Y + 1);
end;

procedure TJbDecoder.ProcessSegment(const Sh: TJbSegHeader; const D: TBytes);
begin
  (* only the first page of a multi-page file; page 0 segments are global *)
  if Sh.Page <> 0 then
  begin
    if FPageNum = 0 then FPageNum := Sh.Page
    else if Sh.Page <> FPageNum then Exit;
  end;
  case Sh.SegType of
    0: SegSymbolDict(Sh, D);
    4, 6, 7: SegTextRegion(Sh, D);
    16: SegPatternDict(Sh, D);
    20, 22, 23: SegHalftone(Sh, D);
    36, 38, 39: SegGeneric(Sh, D);
    40, 42, 43: SegRefinement(Sh, D);
    48: SegPageInfo(Sh, D);
    50: SegEndOfStripe(Sh, D);
    53: SegTables(Sh, D);
  end;
  (* 49 end of page, 51 end of file, 52 profiles, 62 extensions: nothing to do *)
end;

(* 7.2 *)
function ReadSegHeader(const D: TBytes; P, E: Integer; out Sh: TJbSegHeader): Integer;
var
  Flags, RF, Count, NBytes, I, NumSize: Integer;
  Info: TJbRegionInfo;
  Q, J: Integer;
  Pat: array[0..5] of Integer;
  Found: Boolean;
begin
  Sh.Num := RdU32(D, P, E);
  Flags := RdU8(D, P + 4, E);
  Sh.SegType := Flags and $3F;
  RF := RdU8(D, P + 5, E);
  Count := (RF shr 5) and 7;
  Inc(P, 6);
  if Count = 7 then
  begin
    Count := Integer(RdU32(D, P - 1, E) and $1FFFFFFF);
    Inc(P, 3);
    NBytes := (Count + 8) div 8;
    Inc(P, NBytes);
  end
  else if Count > 4 then JbFail('invalid referred-to segment count');
  if Count > 1 shl 16 then JbFail('too many referred-to segments');
  if Sh.Num <= 256 then NumSize := 1
  else if Sh.Num <= 65536 then NumSize := 2
  else NumSize := 4;
  SetLength(Sh.Refs, Count);
  for I := 0 to Count - 1 do
  begin
    case NumSize of
      1: Sh.Refs[I] := RdU8(D, P, E);
      2: Sh.Refs[I] := RdU16(D, P, E);
    else
      Sh.Refs[I] := RdU32(D, P, E);
    end;
    Inc(P, NumSize);
  end;
  if (Flags and $40) <> 0 then
  begin
    Sh.Page := RdU32(D, P, E);
    Inc(P, 4);
  end
  else
  begin
    Sh.Page := RdU8(D, P, E);
    Inc(P);
  end;
  Sh.Len := RdU32(D, P, E);
  Inc(P, 4);
  if Sh.Len = $FFFFFFFF then
  begin
    (* 7.2.7: an immediate generic region of unknown length ends with
       FF AC (or 00 00 for MMR) and the row count *)
    if Sh.SegType <> 38 then JbFail('unknown segment length');
    Info := ReadRegionInfo(D, P, E);
    if (RdU8(D, P + 17, E) and 1) <> 0 then
    begin
      Pat[0] := 0; Pat[1] := 0;
    end
    else
    begin
      Pat[0] := $FF; Pat[1] := $AC;
    end;
    Pat[2] := (Info.H shr 24) and $FF;
    Pat[3] := (Info.H shr 16) and $FF;
    Pat[4] := (Info.H shr 8) and $FF;
    Pat[5] := Info.H and $FF;
    Found := False;
    Q := P;
    while Q + 6 <= E do
    begin
      J := 0;
      while (J < 6) and (D[Q + J] = Pat[J]) do Inc(J);
      if J = 6 then
      begin
        Sh.Len := Cardinal(Q + 6 - P);
        Found := True;
        Break;
      end;
      Inc(Q);
    end;
    if not Found then JbFail('segment end not found');
  end;
  Result := P;
end;

procedure TJbDecoder.ReadSegments(const D: TBytes; S, E: Integer; RandomAccess: Boolean);
var
  P, I, N: Integer;
  Hs: array of TJbSegHeader;
begin
  if E > Length(D) then E := Length(D);
  P := S;
  N := 0;
  SetLength(Hs, 0);
  while P + 11 <= E do
  begin
    if N >= Length(Hs) then SetLength(Hs, N * 2 + 16);
    P := ReadSegHeader(D, P, E, Hs[N]);
    if not RandomAccess then
    begin
      Hs[N].DataStart := P;
      if Int64(P) + Hs[N].Len > E then Hs[N].DataEnd := E
      else Hs[N].DataEnd := P + Integer(Hs[N].Len);
      P := Hs[N].DataEnd;
      ProcessSegment(Hs[N], D);
    end;
    Inc(N);
    if Hs[N - 1].SegType = 51 then Break;
  end;
  if RandomAccess then
    for I := 0 to N - 1 do
    begin
      Hs[I].DataStart := P;
      if Int64(P) + Hs[I].Len > E then Hs[I].DataEnd := E
      else Hs[I].DataEnd := P + Integer(Hs[I].Len);
      P := Hs[I].DataEnd;
      ProcessSegment(Hs[I], D);
    end;
end;

function TJbDecoder.PackedPage(out W, H: Integer): TBytes;
var
  X, Y, RB: Integer;
  Src: PByte;
begin
  Result := nil;
  EnsurePage(0);
  W := FPage.W;
  H := FPage.H;
  RB := (W + 7) div 8;
  SetLength(Result, RB * H);
  if RB * H > 0 then FillChar(Result[0], RB * H, 0);
  for Y := 0 to H - 1 do
  begin
    Src := @FPage.D[Y * W];
    for X := 0 to W - 1 do
    begin
      if Src^ <> 0 then
        Result[Y * RB + X shr 3] := Result[Y * RB + X shr 3] or ($80 shr (X and 7));
      Inc(Src);
    end;
  end;
end;

function Jbig2DecodeEmbedded(const Data, Globals: TBytes; var W, H: Integer): TBytes;
var
  Dc: TJbDecoder;
begin
  Dc := TJbDecoder.Create;
  try
    Dc.FHintW := W;
    Dc.FHintH := H;
    if Length(Globals) > 0 then Dc.ReadSegments(Globals, 0, Length(Globals), False);
    Dc.ReadSegments(Data, 0, Length(Data), False);
    Result := Dc.PackedPage(W, H);
  finally
    Dc.Free;
  end;
end;

function Jbig2DecodeFile(const Data: TBytes; out W, H: Integer): TBytes;
const
  Sig: array[0..7] of Byte = ($97, $4A, $42, $32, $0D, $0A, $1A, $0A);
var
  Dc: TJbDecoder;
  I, P, Flags: Integer;
begin
  if Length(Data) < 9 then JbFail('not a JBIG2 file');
  for I := 0 to 7 do
    if Data[I] <> Sig[I] then JbFail('not a JBIG2 file');
  Flags := Data[8];
  P := 9;
  if (Flags and 2) = 0 then Inc(P, 4);
  W := 0;
  H := 0;
  Dc := TJbDecoder.Create;
  try
    Dc.ReadSegments(Data, P, Length(Data), (Flags and 1) = 0);
    Result := Dc.PackedPage(W, H);
  finally
    Dc.Free;
  end;
end;

end.
