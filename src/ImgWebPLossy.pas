unit ImgWebPLossy;

(*
  FMXPaint - WebP lossy (VP8 key frame) codec.

  Decoder written from RFC 6386 ("VP8 Data Format and Decoding Guide"):
  boolean entropy decoder, frame header, segmentation, token partitions,
  coefficient token trees with the default and updated probabilities,
  dequantisation, inverse WHT and DCT, all 16x16, chroma and 4x4 intra
  prediction modes, normal and simple loop filters.

  YUV 4:2:0 to RGB uses "fancy" upsampling: every chroma sample is
  interpolated from the four nearest chroma samples with weights
  9/16, 3/16, 3/16, 1/16 (bilinear at the true chroma sample positions),
  then converted with ITU-R BT.601 studio-range coefficients.

  Encoder (simple): one segment, one token partition, 16x16 luma
  prediction chosen among DC / V / H / TM and the same choice for chroma,
  quantiser index from a 0..100 quality, default token probabilities,
  normal loop filter with a level derived from the quantiser.

  The probability and quantiser tables are data transcribed from
  RFC 6386.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgGif;

(* Reads the size from a VP8 key frame header. False if not a VP8 frame. *)
function VP8GetInfo(const Data: TBytes; Ofs, Len: Integer; out W, H: Integer): Boolean;
(* Decodes a VP8 chunk payload to an opaque raster (alpha = 255). *)
function VP8Decode(const Data: TBytes; Ofs, Len: Integer): TRaster;
(* Decodes to the cropped Y, U, V planes (U/V are (W+1)/2 x (H+1)/2). *)
procedure VP8DecodeYUV(const Data: TBytes; Ofs, Len: Integer; out W, H: Integer;
  out Y, U, V: TBytes);
(* Encodes the colour of R (alpha ignored) as a VP8 key frame payload.
   Quality 0..100. *)
function VP8Encode(R: TRaster; Quality: Integer): TBytes;

implementation

(* Data tables transcribed from RFC 6386 (VP8 Data Format and Decoding Guide). *)

const
  (* coeff_update_probs[4][8][3][11], flattened *)
  CoeffUpdateProbs: array[0..1055] of Byte = (
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    176, 246, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    223, 241, 252, 255, 255, 255, 255, 255, 255, 255, 255,
    249, 253, 253, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 244, 252, 255, 255, 255, 255, 255, 255, 255, 255,
    234, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    253, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 246, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    239, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    254, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 248, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    251, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    251, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    254, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 254, 253, 255, 254, 255, 255, 255, 255, 255, 255,
    250, 255, 254, 255, 254, 255, 255, 255, 255, 255, 255,
    254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    217, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    225, 252, 241, 253, 255, 255, 254, 255, 255, 255, 255,
    234, 250, 241, 250, 253, 255, 253, 254, 255, 255, 255,
    255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    223, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    238, 253, 254, 254, 255, 255, 255, 255, 255, 255, 255,
    255, 248, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    249, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 253, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    247, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    252, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    253, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 254, 253, 255, 255, 255, 255, 255, 255, 255, 255,
    250, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    186, 251, 250, 255, 255, 255, 255, 255, 255, 255, 255,
    234, 251, 244, 254, 255, 255, 255, 255, 255, 255, 255,
    251, 251, 243, 253, 254, 255, 254, 255, 255, 255, 255,
    255, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    236, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    251, 253, 253, 254, 254, 255, 255, 255, 255, 255, 255,
    255, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    254, 254, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    254, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    248, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    250, 254, 252, 254, 255, 255, 255, 255, 255, 255, 255,
    248, 254, 249, 253, 255, 255, 255, 255, 255, 255, 255,
    255, 253, 253, 255, 255, 255, 255, 255, 255, 255, 255,
    246, 253, 253, 255, 255, 255, 255, 255, 255, 255, 255,
    252, 254, 251, 254, 254, 255, 255, 255, 255, 255, 255,
    255, 254, 252, 255, 255, 255, 255, 255, 255, 255, 255,
    248, 254, 253, 255, 255, 255, 255, 255, 255, 255, 255,
    253, 255, 254, 254, 255, 255, 255, 255, 255, 255, 255,
    255, 251, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    245, 251, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    253, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 251, 253, 255, 255, 255, 255, 255, 255, 255, 255,
    252, 253, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 254, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 252, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    249, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 254, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 253, 255, 255, 255, 255, 255, 255, 255, 255,
    250, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    254, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255);

  (* default_coeff_probs[4][8][3][11], flattened *)
  DefaultCoeffProbs: array[0..1055] of Byte = (
    128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
    128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
    128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
    253, 136, 254, 255, 228, 219, 128, 128, 128, 128, 128,
    189, 129, 242, 255, 227, 213, 255, 219, 128, 128, 128,
    106, 126, 227, 252, 214, 209, 255, 255, 128, 128, 128,
    1, 98, 248, 255, 236, 226, 255, 255, 128, 128, 128,
    181, 133, 238, 254, 221, 234, 255, 154, 128, 128, 128,
    78, 134, 202, 247, 198, 180, 255, 219, 128, 128, 128,
    1, 185, 249, 255, 243, 255, 128, 128, 128, 128, 128,
    184, 150, 247, 255, 236, 224, 128, 128, 128, 128, 128,
    77, 110, 216, 255, 236, 230, 128, 128, 128, 128, 128,
    1, 101, 251, 255, 241, 255, 128, 128, 128, 128, 128,
    170, 139, 241, 252, 236, 209, 255, 255, 128, 128, 128,
    37, 116, 196, 243, 228, 255, 255, 255, 128, 128, 128,
    1, 204, 254, 255, 245, 255, 128, 128, 128, 128, 128,
    207, 160, 250, 255, 238, 128, 128, 128, 128, 128, 128,
    102, 103, 231, 255, 211, 171, 128, 128, 128, 128, 128,
    1, 152, 252, 255, 240, 255, 128, 128, 128, 128, 128,
    177, 135, 243, 255, 234, 225, 128, 128, 128, 128, 128,
    80, 129, 211, 255, 194, 224, 128, 128, 128, 128, 128,
    1, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    246, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    255, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
    198, 35, 237, 223, 193, 187, 162, 160, 145, 155, 62,
    131, 45, 198, 221, 172, 176, 220, 157, 252, 221, 1,
    68, 47, 146, 208, 149, 167, 221, 162, 255, 223, 128,
    1, 149, 241, 255, 221, 224, 255, 255, 128, 128, 128,
    184, 141, 234, 253, 222, 220, 255, 199, 128, 128, 128,
    81, 99, 181, 242, 176, 190, 249, 202, 255, 255, 128,
    1, 129, 232, 253, 214, 197, 242, 196, 255, 255, 128,
    99, 121, 210, 250, 201, 198, 255, 202, 128, 128, 128,
    23, 91, 163, 242, 170, 187, 247, 210, 255, 255, 128,
    1, 200, 246, 255, 234, 255, 128, 128, 128, 128, 128,
    109, 178, 241, 255, 231, 245, 255, 255, 128, 128, 128,
    44, 130, 201, 253, 205, 192, 255, 255, 128, 128, 128,
    1, 132, 239, 251, 219, 209, 255, 165, 128, 128, 128,
    94, 136, 225, 251, 218, 190, 255, 255, 128, 128, 128,
    22, 100, 174, 245, 186, 161, 255, 199, 128, 128, 128,
    1, 182, 249, 255, 232, 235, 128, 128, 128, 128, 128,
    124, 143, 241, 255, 227, 234, 128, 128, 128, 128, 128,
    35, 77, 181, 251, 193, 211, 255, 205, 128, 128, 128,
    1, 157, 247, 255, 236, 231, 255, 255, 128, 128, 128,
    121, 141, 235, 255, 225, 227, 255, 255, 128, 128, 128,
    45, 99, 188, 251, 195, 217, 255, 224, 128, 128, 128,
    1, 1, 251, 255, 213, 255, 128, 128, 128, 128, 128,
    203, 1, 248, 255, 255, 128, 128, 128, 128, 128, 128,
    137, 1, 177, 255, 224, 255, 128, 128, 128, 128, 128,
    253, 9, 248, 251, 207, 208, 255, 192, 128, 128, 128,
    175, 13, 224, 243, 193, 185, 249, 198, 255, 255, 128,
    73, 17, 171, 221, 161, 179, 236, 167, 255, 234, 128,
    1, 95, 247, 253, 212, 183, 255, 255, 128, 128, 128,
    239, 90, 244, 250, 211, 209, 255, 255, 128, 128, 128,
    155, 77, 195, 248, 188, 195, 255, 255, 128, 128, 128,
    1, 24, 239, 251, 218, 219, 255, 205, 128, 128, 128,
    201, 51, 219, 255, 196, 186, 128, 128, 128, 128, 128,
    69, 46, 190, 239, 201, 218, 255, 228, 128, 128, 128,
    1, 191, 251, 255, 255, 128, 128, 128, 128, 128, 128,
    223, 165, 249, 255, 213, 255, 128, 128, 128, 128, 128,
    141, 124, 248, 255, 255, 128, 128, 128, 128, 128, 128,
    1, 16, 248, 255, 255, 128, 128, 128, 128, 128, 128,
    190, 36, 230, 255, 236, 255, 128, 128, 128, 128, 128,
    149, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    1, 226, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    247, 192, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    240, 128, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    1, 134, 252, 255, 255, 128, 128, 128, 128, 128, 128,
    213, 62, 250, 255, 255, 128, 128, 128, 128, 128, 128,
    55, 93, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
    128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
    128, 128, 128, 128, 128, 128, 128, 128, 128, 128, 128,
    202, 24, 213, 235, 186, 191, 220, 160, 240, 175, 255,
    126, 38, 182, 232, 169, 184, 228, 174, 255, 187, 128,
    61, 46, 138, 219, 151, 178, 240, 170, 255, 216, 128,
    1, 112, 230, 250, 199, 191, 247, 159, 255, 255, 128,
    166, 109, 228, 252, 211, 215, 255, 174, 128, 128, 128,
    39, 77, 162, 232, 172, 180, 245, 178, 255, 255, 128,
    1, 52, 220, 246, 198, 199, 249, 220, 255, 255, 128,
    124, 74, 191, 243, 183, 193, 250, 221, 255, 255, 128,
    24, 71, 130, 219, 154, 170, 243, 182, 255, 255, 128,
    1, 182, 225, 249, 219, 240, 255, 224, 128, 128, 128,
    149, 150, 226, 252, 216, 205, 255, 171, 128, 128, 128,
    28, 108, 170, 242, 183, 194, 254, 223, 255, 255, 128,
    1, 81, 230, 252, 204, 203, 255, 192, 128, 128, 128,
    123, 102, 209, 247, 188, 196, 255, 233, 128, 128, 128,
    20, 95, 153, 243, 164, 173, 255, 203, 128, 128, 128,
    1, 222, 248, 255, 216, 213, 128, 128, 128, 128, 128,
    168, 175, 246, 252, 235, 205, 255, 255, 128, 128, 128,
    47, 116, 215, 255, 211, 212, 255, 255, 128, 128, 128,
    1, 121, 236, 253, 212, 214, 255, 255, 128, 128, 128,
    141, 84, 213, 252, 201, 202, 255, 219, 128, 128, 128,
    42, 80, 160, 240, 162, 185, 255, 205, 128, 128, 128,
    1, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    244, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128,
    238, 1, 255, 128, 128, 128, 128, 128, 128, 128, 128);

  (* kf_bmode_prob[10][10][9], flattened *)
  KfBModeProbs: array[0..899] of Byte = (
    231, 120, 48, 89, 115, 113, 120, 152, 112,
    152, 179, 64, 126, 170, 118, 46, 70, 95,
    175, 69, 143, 80, 85, 82, 72, 155, 103,
    56, 58, 10, 171, 218, 189, 17, 13, 152,
    144, 71, 10, 38, 171, 213, 144, 34, 26,
    114, 26, 17, 163, 44, 195, 21, 10, 173,
    121, 24, 80, 195, 26, 62, 44, 64, 85,
    170, 46, 55, 19, 136, 160, 33, 206, 71,
    63, 20, 8, 114, 114, 208, 12, 9, 226,
    81, 40, 11, 96, 182, 84, 29, 16, 36,
    134, 183, 89, 137, 98, 101, 106, 165, 148,
    72, 187, 100, 130, 157, 111, 32, 75, 80,
    66, 102, 167, 99, 74, 62, 40, 234, 128,
    41, 53, 9, 178, 241, 141, 26, 8, 107,
    104, 79, 12, 27, 217, 255, 87, 17, 7,
    74, 43, 26, 146, 73, 166, 49, 23, 157,
    65, 38, 105, 160, 51, 52, 31, 115, 128,
    87, 68, 71, 44, 114, 51, 15, 186, 23,
    47, 41, 14, 110, 182, 183, 21, 17, 194,
    66, 45, 25, 102, 197, 189, 23, 18, 22,
    88, 88, 147, 150, 42, 46, 45, 196, 205,
    43, 97, 183, 117, 85, 38, 35, 179, 61,
    39, 53, 200, 87, 26, 21, 43, 232, 171,
    56, 34, 51, 104, 114, 102, 29, 93, 77,
    107, 54, 32, 26, 51, 1, 81, 43, 31,
    39, 28, 85, 171, 58, 165, 90, 98, 64,
    34, 22, 116, 206, 23, 34, 43, 166, 73,
    68, 25, 106, 22, 64, 171, 36, 225, 114,
    34, 19, 21, 102, 132, 188, 16, 76, 124,
    62, 18, 78, 95, 85, 57, 50, 48, 51,
    193, 101, 35, 159, 215, 111, 89, 46, 111,
    60, 148, 31, 172, 219, 228, 21, 18, 111,
    112, 113, 77, 85, 179, 255, 38, 120, 114,
    40, 42, 1, 196, 245, 209, 10, 25, 109,
    100, 80, 8, 43, 154, 1, 51, 26, 71,
    88, 43, 29, 140, 166, 213, 37, 43, 154,
    61, 63, 30, 155, 67, 45, 68, 1, 209,
    142, 78, 78, 16, 255, 128, 34, 197, 171,
    41, 40, 5, 102, 211, 183, 4, 1, 221,
    51, 50, 17, 168, 209, 192, 23, 25, 82,
    125, 98, 42, 88, 104, 85, 117, 175, 82,
    95, 84, 53, 89, 128, 100, 113, 101, 45,
    75, 79, 123, 47, 51, 128, 81, 171, 1,
    57, 17, 5, 71, 102, 57, 53, 41, 49,
    115, 21, 2, 10, 102, 255, 166, 23, 6,
    38, 33, 13, 121, 57, 73, 26, 1, 85,
    41, 10, 67, 138, 77, 110, 90, 47, 114,
    101, 29, 16, 10, 85, 128, 101, 196, 26,
    57, 18, 10, 102, 102, 213, 34, 20, 43,
    117, 20, 15, 36, 163, 128, 68, 1, 26,
    138, 31, 36, 171, 27, 166, 38, 44, 229,
    67, 87, 58, 169, 82, 115, 26, 59, 179,
    63, 59, 90, 180, 59, 166, 93, 73, 154,
    40, 40, 21, 116, 143, 209, 34, 39, 175,
    57, 46, 22, 24, 128, 1, 54, 17, 37,
    47, 15, 16, 183, 34, 223, 49, 45, 183,
    46, 17, 33, 183, 6, 98, 15, 32, 183,
    65, 32, 73, 115, 28, 128, 23, 128, 205,
    40, 3, 9, 115, 51, 192, 18, 6, 223,
    87, 37, 9, 115, 59, 77, 64, 21, 47,
    104, 55, 44, 218, 9, 54, 53, 130, 226,
    64, 90, 70, 205, 40, 41, 23, 26, 57,
    54, 57, 112, 184, 5, 41, 38, 166, 213,
    30, 34, 26, 133, 152, 116, 10, 32, 134,
    75, 32, 12, 51, 192, 255, 160, 43, 51,
    39, 19, 53, 221, 26, 114, 32, 73, 255,
    31, 9, 65, 234, 2, 15, 1, 118, 73,
    88, 31, 35, 67, 102, 85, 55, 186, 85,
    56, 21, 23, 111, 59, 205, 45, 37, 192,
    55, 38, 70, 124, 73, 102, 1, 34, 98,
    102, 61, 71, 37, 34, 53, 31, 243, 192,
    69, 60, 71, 38, 73, 119, 28, 222, 37,
    68, 45, 128, 34, 1, 47, 11, 245, 171,
    62, 17, 19, 70, 146, 85, 55, 62, 70,
    75, 15, 9, 9, 64, 255, 184, 119, 16,
    37, 43, 37, 154, 100, 163, 85, 160, 1,
    63, 9, 92, 136, 28, 64, 32, 201, 85,
    86, 6, 28, 5, 64, 255, 25, 248, 1,
    56, 8, 17, 132, 137, 255, 55, 116, 128,
    58, 15, 20, 82, 135, 57, 26, 121, 40,
    164, 50, 31, 137, 154, 133, 25, 35, 218,
    51, 103, 44, 131, 131, 123, 31, 6, 158,
    86, 40, 64, 135, 148, 224, 45, 183, 128,
    22, 26, 17, 131, 240, 154, 14, 1, 209,
    83, 12, 13, 54, 192, 255, 68, 47, 28,
    45, 16, 21, 91, 64, 222, 7, 1, 197,
    56, 21, 39, 155, 60, 138, 23, 102, 213,
    85, 26, 85, 85, 128, 128, 32, 146, 171,
    18, 11, 7, 63, 144, 171, 4, 4, 246,
    35, 27, 10, 146, 174, 171, 12, 26, 128,
    190, 80, 35, 99, 180, 80, 126, 54, 45,
    85, 126, 47, 87, 176, 51, 41, 20, 32,
    101, 75, 128, 139, 118, 146, 116, 128, 85,
    56, 41, 15, 176, 236, 85, 37, 9, 62,
    146, 36, 19, 30, 171, 255, 97, 27, 20,
    71, 30, 17, 119, 118, 255, 17, 18, 138,
    101, 38, 60, 138, 55, 70, 43, 26, 142,
    138, 45, 61, 62, 219, 1, 81, 188, 64,
    32, 41, 20, 117, 151, 142, 20, 21, 163,
    112, 19, 12, 61, 195, 128, 48, 4, 24);

  DcQLookup: array[0..127] of Word = (
    4, 5, 6, 7, 8, 9, 10, 10, 11, 12, 13, 14, 15, 16, 17, 17,
    18, 19, 20, 20, 21, 21, 22, 22, 23, 23, 24, 25, 25, 26, 27, 28,
    29, 30, 31, 32, 33, 34, 35, 36, 37, 37, 38, 39, 40, 41, 42, 43,
    44, 45, 46, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58,
    59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74,
    75, 76, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89,
    91, 93, 95, 96, 98, 100, 101, 102, 104, 106, 108, 110, 112, 114, 116, 118,
    122, 124, 126, 128, 130, 132, 134, 136, 138, 140, 143, 145, 148, 151, 154, 157);

  AcQLookup: array[0..127] of Word = (
    4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19,
    20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35,
    36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51,
    52, 53, 54, 55, 56, 57, 58, 60, 62, 64, 66, 68, 70, 72, 74, 76,
    78, 80, 82, 84, 86, 88, 90, 92, 94, 96, 98, 100, 102, 104, 106, 108,
    110, 112, 114, 116, 119, 122, 125, 128, 131, 134, 137, 140, 143, 146, 149, 152,
    155, 158, 161, 164, 167, 170, 173, 177, 181, 185, 189, 193, 197, 201, 205, 209,
    213, 217, 221, 225, 229, 234, 239, 245, 249, 254, 259, 264, 269, 274, 279, 284);


type
  TIntArray = array of Integer;

const
  BPS = 32;           (* stride of the reconstruction work buffer *)
  YOrg = BPS + 8;     (* luma block origin in the work buffer *)
  UOrg = 18 * BPS + 8;
  VOrg = 28 * BPS + 8;
  WorkSize = 38 * BPS;

  DC_PRED = 0; V_PRED = 1; H_PRED = 2; TM_PRED = 3; B_PRED = 4;
  B_DC_PRED = 0; B_TM_PRED = 1; B_VE_PRED = 2; B_HE_PRED = 3; B_LD_PRED = 4;
  B_RD_PRED = 5; B_VR_PRED = 6; B_VL_PRED = 7; B_HD_PRED = 8; B_HU_PRED = 9;

  KfYModeTree: array[0..7] of ShortInt = (-B_PRED, 2, 4, 6, -DC_PRED, -V_PRED, -H_PRED, -TM_PRED);
  KfYModeProbs: array[0..3] of Byte = (145, 156, 163, 128);
  UVModeTree: array[0..5] of ShortInt = (-DC_PRED, 2, -V_PRED, 4, -H_PRED, -TM_PRED);
  KfUVModeProbs: array[0..2] of Byte = (142, 114, 183);
  BModeTree: array[0..17] of ShortInt = (
    -B_DC_PRED, 2,
    -B_TM_PRED, 4,
    -B_VE_PRED, 6,
    8, 12,
    -B_HE_PRED, 10,
    -B_RD_PRED, -B_VR_PRED,
    -B_LD_PRED, 14,
    -B_VL_PRED, 16,
    -B_HD_PRED, -B_HU_PRED);
  SegmentTree: array[0..5] of ShortInt = (2, 4, -0, -1, -2, -3);

  CoeffBands: array[0..16] of Byte = (0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0);
  Zigzag: array[0..15] of Byte = (0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15);
  PCat3: array[0..2] of Byte = (173, 148, 140);
  PCat4: array[0..3] of Byte = (176, 155, 140, 135);
  PCat5: array[0..4] of Byte = (180, 157, 141, 134, 130);
  PCat6: array[0..10] of Byte = (254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129);

  (* map a 16x16 luma mode to the implied subblock mode (for contexts) *)
  ImpliedBMode: array[0..3] of Byte = (B_DC_PRED, B_VE_PRED, B_HE_PRED, B_TM_PRED);

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create('WebP: ' + Msg);
end;

function Asr(V, N: Integer): Integer; inline;
begin
  if V >= 0 then Result := V shr N
  else Result := not ((not V) shr N);
end;

function Clip255(V: Integer): Integer; inline;
begin
  if V < 0 then Result := 0
  else if V > 255 then Result := 255
  else Result := V;
end;

(* ====================================================================== *)
(* boolean decoder                                                        *)
(* ====================================================================== *)

type
  TBoolDec = record
    Buf: TBytes;
    Pos, Limit: Integer;
    Value: Cardinal;
    Range: Cardinal;
    Count: Integer;
    Over: Integer;     (* zero bytes supplied past the end *)
  end;

var
  NormShift: array[0..255] of Byte;

procedure BDFill(var D: TBoolDec);
var
  Shift: Integer;
begin
  Shift := 16 - D.Count;
  while Shift >= 0 do
  begin
    if D.Pos < D.Limit then
    begin
      D.Value := D.Value or (Cardinal(D.Buf[D.Pos]) shl Shift);
      Inc(D.Pos);
    end
    else
      Inc(D.Over);
    Inc(D.Count, 8);
    Dec(Shift, 8);
  end;
end;

procedure BDInit(var D: TBoolDec; const Data: TBytes; Ofs, Len: Integer);
begin
  D.Buf := Data;
  D.Pos := Ofs;
  D.Limit := Ofs + Len;
  D.Value := 0;
  D.Range := 255;
  D.Count := -8;
  D.Over := 0;
  BDFill(D);
end;

function BDGet(var D: TBoolDec; Prob: Integer): Integer;
var
  Split, Big: Cardinal;
  S: Integer;
begin
  Split := 1 + (((D.Range - 1) * Cardinal(Prob)) shr 8);
  if D.Count < 0 then BDFill(D);
  Big := Split shl 24;
  if D.Value >= Big then
  begin
    D.Range := D.Range - Split;
    D.Value := D.Value - Big;
    Result := 1;
  end
  else
  begin
    D.Range := Split;
    Result := 0;
  end;
  S := NormShift[D.Range];
  D.Range := D.Range shl S;
  D.Value := D.Value shl S;
  Dec(D.Count, S);
end;

function BDLit(var D: TBoolDec; N: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to N do
    Result := (Result shl 1) or BDGet(D, 128);
end;

function BDSigned(var D: TBoolDec; N: Integer): Integer;
begin
  Result := BDLit(D, N);
  if BDGet(D, 128) = 1 then Result := -Result;
end;

(* optional flag + signed value *)
function BDOptSigned(var D: TBoolDec; N: Integer): Integer;
begin
  if BDGet(D, 128) = 1 then Result := BDSigned(D, N) else Result := 0;
end;

function TreeRead(var D: TBoolDec; const Tree: array of ShortInt; const Probs: array of Byte;
  ProbOfs: Integer): Integer;
var
  I: Integer;
begin
  I := 0;
  repeat
    I := Tree[I + BDGet(D, Probs[ProbOfs + (I shr 1)])];
  until I <= 0;
  Result := -I;
end;

(* ====================================================================== *)
(* transforms                                                             *)
(* ====================================================================== *)

type
  TCoeffs = array[0..25 * 16 - 1] of SmallInt;  (* 16 Y, 4 U, 4 V, Y2 *)
  TWork = array[0..WorkSize - 1] of Byte;

function Mul1(A: Integer): Integer; inline;
begin
  Result := Asr(A * 20091, 16) + A;
end;

function Mul2(A: Integer): Integer; inline;
begin
  Result := Asr(A * 35468, 16);
end;

procedure IDCTAdd(const C: TCoeffs; Base: Integer; var Wk: TWork; O: Integer);
var
  T: array[0..15] of Integer;
  I, A, B, CC, D, P: Integer;
begin
  for I := 0 to 3 do
  begin
    A := C[Base + I] + C[Base + 8 + I];
    B := C[Base + I] - C[Base + 8 + I];
    CC := Mul2(C[Base + 4 + I]) - Mul1(C[Base + 12 + I]);
    D := Mul1(C[Base + 4 + I]) + Mul2(C[Base + 12 + I]);
    T[I] := A + D;
    T[4 + I] := B + CC;
    T[8 + I] := B - CC;
    T[12 + I] := A - D;
  end;
  for I := 0 to 3 do
  begin
    P := O + I * BPS;
    A := T[I * 4] + T[I * 4 + 2] + 4;
    B := T[I * 4] - T[I * 4 + 2] + 4;
    CC := Mul2(T[I * 4 + 1]) - Mul1(T[I * 4 + 3]);
    D := Mul1(T[I * 4 + 1]) + Mul2(T[I * 4 + 3]);
    Wk[P] := Clip255(Wk[P] + Asr(A + D, 3));
    Wk[P + 1] := Clip255(Wk[P + 1] + Asr(B + CC, 3));
    Wk[P + 2] := Clip255(Wk[P + 2] + Asr(B - CC, 3));
    Wk[P + 3] := Clip255(Wk[P + 3] + Asr(A - D, 3));
  end;
end;

procedure DCAdd(DC: Integer; var Wk: TWork; O: Integer);
var
  X, Y, V: Integer;
begin
  V := Asr(DC + 4, 3);
  for Y := 0 to 3 do
    for X := 0 to 3 do
      Wk[O + Y * BPS + X] := Clip255(Wk[O + Y * BPS + X] + V);
end;

procedure InverseWHT(var C: TCoeffs);
var
  T: array[0..15] of Integer;
  I, A0, A1, A2, A3: Integer;
begin
  for I := 0 to 3 do
  begin
    A0 := C[384 + I] + C[384 + 12 + I];
    A1 := C[384 + 4 + I] + C[384 + 8 + I];
    A2 := C[384 + 4 + I] - C[384 + 8 + I];
    A3 := C[384 + I] - C[384 + 12 + I];
    T[I] := A0 + A1;
    T[8 + I] := A0 - A1;
    T[4 + I] := A3 + A2;
    T[12 + I] := A3 - A2;
  end;
  for I := 0 to 3 do
  begin
    A0 := T[I * 4] + 3 + T[I * 4 + 3];
    A1 := T[I * 4 + 1] + T[I * 4 + 2];
    A2 := T[I * 4 + 1] - T[I * 4 + 2];
    A3 := T[I * 4] + 3 - T[I * 4 + 3];
    C[(I * 4 + 0) * 16] := SmallInt(Asr(A0 + A1, 3));
    C[(I * 4 + 1) * 16] := SmallInt(Asr(A3 + A2, 3));
    C[(I * 4 + 2) * 16] := SmallInt(Asr(A0 - A1, 3));
    C[(I * 4 + 3) * 16] := SmallInt(Asr(A3 - A2, 3));
  end;
end;

(* ====================================================================== *)
(* intra prediction (on the work buffer, stride BPS)                      *)
(* ====================================================================== *)

function Avg2(A, B: Integer): Integer; inline;
begin
  Result := (A + B + 1) shr 1;
end;

function Avg3(A, B, C: Integer): Integer; inline;
begin
  Result := (A + 2 * B + C + 2) shr 2;
end;

procedure FillBlock(var Wk: TWork; O, Size, V: Integer);
var
  Y: Integer;
begin
  for Y := 0 to Size - 1 do
    FillChar(Wk[O + Y * BPS], Size, V);
end;

procedure PredictBlock(var Wk: TWork; O, Size, Mode: Integer; HasTop, HasLeft: Boolean);
var
  X, Y, S, Shift, P, L: Integer;
begin
  case Mode of
    DC_PRED:
      begin
        S := 0;
        Shift := 0;
        while (1 shl Shift) < Size do Inc(Shift);
        if HasTop and HasLeft then
        begin
          for X := 0 to Size - 1 do Inc(S, Wk[O - BPS + X] + Wk[O + X * BPS - 1]);
          S := (S + Size) shr (Shift + 1);
        end
        else if HasTop then
        begin
          for X := 0 to Size - 1 do Inc(S, Wk[O - BPS + X]);
          S := (S + (Size shr 1)) shr Shift;
        end
        else if HasLeft then
        begin
          for X := 0 to Size - 1 do Inc(S, Wk[O + X * BPS - 1]);
          S := (S + (Size shr 1)) shr Shift;
        end
        else
          S := 128;
        FillBlock(Wk, O, Size, S);
      end;
    V_PRED:
      for Y := 0 to Size - 1 do
        Move(Wk[O - BPS], Wk[O + Y * BPS], Size);
    H_PRED:
      for Y := 0 to Size - 1 do
        FillChar(Wk[O + Y * BPS], Size, Wk[O + Y * BPS - 1]);
  else
    (* TM_PRED *)
    P := Wk[O - BPS - 1];
    for Y := 0 to Size - 1 do
    begin
      L := Wk[O + Y * BPS - 1] - P;
      for X := 0 to Size - 1 do
        Wk[O + Y * BPS + X] := Clip255(Wk[O - BPS + X] + L);
    end;
  end;
end;

procedure PredictSub(var Wk: TWork; O, Mode: Integer);
var
  X, Y, S, P: Integer;
  A: array[0..7] of Integer;
  L: array[0..3] of Integer;
  E: array[0..8] of Integer;

  procedure Put(XX, YY, V: Integer);
  begin
    Wk[O + YY * BPS + XX] := V;
  end;

begin
  for X := 0 to 7 do A[X] := Wk[O - BPS + X];
  for Y := 0 to 3 do L[Y] := Wk[O + Y * BPS - 1];
  P := Wk[O - BPS - 1];
  case Mode of
    B_DC_PRED:
      begin
        S := 4;
        for X := 0 to 3 do Inc(S, A[X] + L[X]);
        FillBlock(Wk, O, 4, S shr 3);
      end;
    B_TM_PRED:
      for Y := 0 to 3 do
        for X := 0 to 3 do
          Put(X, Y, Clip255(L[Y] + A[X] - P));
    B_VE_PRED:
      for X := 0 to 3 do
      begin
        if X = 0 then S := Avg3(P, A[0], A[1]) else S := Avg3(A[X - 1], A[X], A[X + 1]);
        for Y := 0 to 3 do Put(X, Y, S);
      end;
    B_HE_PRED:
      begin
        FillChar(Wk[O], 4, Avg3(P, L[0], L[1]));
        FillChar(Wk[O + BPS], 4, Avg3(L[0], L[1], L[2]));
        FillChar(Wk[O + 2 * BPS], 4, Avg3(L[1], L[2], L[3]));
        FillChar(Wk[O + 3 * BPS], 4, Avg3(L[2], L[3], L[3]));
      end;
    B_LD_PRED:
      for Y := 0 to 3 do
        for X := 0 to 3 do
          if X + Y < 6 then Put(X, Y, Avg3(A[X + Y], A[X + Y + 1], A[X + Y + 2]))
          else Put(X, Y, Avg3(A[6], A[7], A[7]));
    B_RD_PRED:
      begin
        E[0] := L[3]; E[1] := L[2]; E[2] := L[1]; E[3] := L[0]; E[4] := P;
        E[5] := A[0]; E[6] := A[1]; E[7] := A[2]; E[8] := A[3];
        for Y := 0 to 3 do
          for X := 0 to 3 do
            Put(X, Y, Avg3(E[3 - Y + X], E[4 - Y + X], E[5 - Y + X]));
      end;
    B_VR_PRED:
      begin
        Put(0, 0, Avg2(P, A[0])); Put(1, 2, Avg2(P, A[0]));
        Put(1, 0, Avg2(A[0], A[1])); Put(2, 2, Avg2(A[0], A[1]));
        Put(2, 0, Avg2(A[1], A[2])); Put(3, 2, Avg2(A[1], A[2]));
        Put(3, 0, Avg2(A[2], A[3]));
        Put(0, 3, Avg3(L[2], L[1], L[0]));
        Put(0, 2, Avg3(L[1], L[0], P));
        Put(0, 1, Avg3(L[0], P, A[0])); Put(1, 3, Avg3(L[0], P, A[0]));
        Put(1, 1, Avg3(P, A[0], A[1])); Put(2, 3, Avg3(P, A[0], A[1]));
        Put(2, 1, Avg3(A[0], A[1], A[2])); Put(3, 3, Avg3(A[0], A[1], A[2]));
        Put(3, 1, Avg3(A[1], A[2], A[3]));
      end;
    B_VL_PRED:
      begin
        Put(0, 0, Avg2(A[0], A[1]));
        Put(1, 0, Avg2(A[1], A[2])); Put(0, 2, Avg2(A[1], A[2]));
        Put(2, 0, Avg2(A[2], A[3])); Put(1, 2, Avg2(A[2], A[3]));
        Put(3, 0, Avg2(A[3], A[4])); Put(2, 2, Avg2(A[3], A[4]));
        Put(0, 1, Avg3(A[0], A[1], A[2]));
        Put(1, 1, Avg3(A[1], A[2], A[3])); Put(0, 3, Avg3(A[1], A[2], A[3]));
        Put(2, 1, Avg3(A[2], A[3], A[4])); Put(1, 3, Avg3(A[2], A[3], A[4]));
        Put(3, 1, Avg3(A[3], A[4], A[5])); Put(2, 3, Avg3(A[3], A[4], A[5]));
        Put(3, 2, Avg3(A[4], A[5], A[6]));
        Put(3, 3, Avg3(A[5], A[6], A[7]));
      end;
    B_HD_PRED:
      begin
        Put(0, 0, Avg2(L[0], P)); Put(2, 1, Avg2(L[0], P));
        Put(0, 1, Avg2(L[1], L[0])); Put(2, 2, Avg2(L[1], L[0]));
        Put(0, 2, Avg2(L[2], L[1])); Put(2, 3, Avg2(L[2], L[1]));
        Put(0, 3, Avg2(L[3], L[2]));
        Put(3, 0, Avg3(A[0], A[1], A[2]));
        Put(2, 0, Avg3(P, A[0], A[1]));
        Put(1, 0, Avg3(L[0], P, A[0])); Put(3, 1, Avg3(L[0], P, A[0]));
        Put(1, 1, Avg3(L[1], L[0], P)); Put(3, 2, Avg3(L[1], L[0], P));
        Put(1, 2, Avg3(L[2], L[1], L[0])); Put(3, 3, Avg3(L[2], L[1], L[0]));
        Put(1, 3, Avg3(L[3], L[2], L[1]));
      end;
  else
    (* B_HU_PRED *)
    Put(0, 0, Avg2(L[0], L[1]));
    Put(2, 0, Avg2(L[1], L[2])); Put(0, 1, Avg2(L[1], L[2]));
    Put(2, 1, Avg2(L[2], L[3])); Put(0, 2, Avg2(L[2], L[3]));
    Put(1, 0, Avg3(L[0], L[1], L[2]));
    Put(3, 0, Avg3(L[1], L[2], L[3])); Put(1, 1, Avg3(L[1], L[2], L[3]));
    Put(3, 1, Avg3(L[2], L[3], L[3])); Put(1, 2, Avg3(L[2], L[3], L[3]));
    Put(3, 2, L[3]); Put(2, 2, L[3]);
    Put(0, 3, L[3]); Put(1, 3, L[3]); Put(2, 3, L[3]); Put(3, 3, L[3]);
  end;
end;

(* ====================================================================== *)
(* loop filter                                                            *)
(* ====================================================================== *)

function SClip1(V: Integer): Integer; inline;
begin
  if V < -128 then Result := -128
  else if V > 127 then Result := 127
  else Result := V;
end;

function SClip2(V: Integer): Integer; inline;
begin
  if V < -16 then Result := -16
  else if V > 15 then Result := 15
  else Result := V;
end;

procedure DoFilter2(var B: TBytes; P, Step: Integer);
var
  P1, P0, Q0, Q1, A, A1, A2: Integer;
begin
  P1 := B[P - 2 * Step]; P0 := B[P - Step]; Q0 := B[P]; Q1 := B[P + Step];
  A := 3 * (Q0 - P0) + SClip1(P1 - Q1);
  A1 := SClip2(Asr(A + 4, 3));
  A2 := SClip2(Asr(A + 3, 3));
  B[P - Step] := Clip255(P0 + A2);
  B[P] := Clip255(Q0 - A1);
end;

procedure DoFilter4(var B: TBytes; P, Step: Integer);
var
  P1, P0, Q0, Q1, A, A1, A2, A3: Integer;
begin
  P1 := B[P - 2 * Step]; P0 := B[P - Step]; Q0 := B[P]; Q1 := B[P + Step];
  A := 3 * (Q0 - P0);
  A1 := SClip2(Asr(A + 4, 3));
  A2 := SClip2(Asr(A + 3, 3));
  A3 := Asr(A1 + 1, 1);
  B[P - 2 * Step] := Clip255(P1 + A3);
  B[P - Step] := Clip255(P0 + A2);
  B[P] := Clip255(Q0 - A1);
  B[P + Step] := Clip255(Q1 - A3);
end;

procedure DoFilter6(var B: TBytes; P, Step: Integer);
var
  P2, P1, P0, Q0, Q1, Q2, A, A1, A2, A3: Integer;
begin
  P2 := B[P - 3 * Step]; P1 := B[P - 2 * Step]; P0 := B[P - Step];
  Q0 := B[P]; Q1 := B[P + Step]; Q2 := B[P + 2 * Step];
  A := SClip1(3 * (Q0 - P0) + SClip1(P1 - Q1));
  A1 := Asr(27 * A + 63, 7);
  A2 := Asr(18 * A + 63, 7);
  A3 := Asr(9 * A + 63, 7);
  B[P - 3 * Step] := Clip255(P2 + A3);
  B[P - 2 * Step] := Clip255(P1 + A2);
  B[P - Step] := Clip255(P0 + A1);
  B[P] := Clip255(Q0 - A1);
  B[P + Step] := Clip255(Q1 - A2);
  B[P + 2 * Step] := Clip255(Q2 - A3);
end;

function NeedsFilter(const B: TBytes; P, Step, T2: Integer): Boolean; inline;
begin
  Result := 4 * Abs(B[P - Step] - B[P]) + Abs(B[P - 2 * Step] - B[P + Step]) <= T2;
end;

function NeedsFilter2(const B: TBytes; P, Step, T2, IT: Integer): Boolean; inline;
var
  P3, P2, P1, P0, Q0, Q1, Q2, Q3: Integer;
begin
  P3 := B[P - 4 * Step]; P2 := B[P - 3 * Step]; P1 := B[P - 2 * Step]; P0 := B[P - Step];
  Q0 := B[P]; Q1 := B[P + Step]; Q2 := B[P + 2 * Step]; Q3 := B[P + 3 * Step];
  if 4 * Abs(P0 - Q0) + Abs(P1 - Q1) > T2 then Exit(False);
  Result := (Abs(P3 - P2) <= IT) and (Abs(P2 - P1) <= IT) and (Abs(P1 - P0) <= IT) and
    (Abs(Q3 - Q2) <= IT) and (Abs(Q2 - Q1) <= IT) and (Abs(Q1 - Q0) <= IT);
end;

function Hev(const B: TBytes; P, Step, T: Integer): Boolean; inline;
begin
  Result := (Abs(B[P - 2 * Step] - B[P - Step]) > T) or (Abs(B[P + Step] - B[P]) > T);
end;

procedure SimpleEdge(var B: TBytes; P, Across, Along, Count, Thresh: Integer);
var
  I, T2: Integer;
begin
  T2 := 2 * Thresh + 1;
  for I := 0 to Count - 1 do
  begin
    if NeedsFilter(B, P, Across, T2) then DoFilter2(B, P, Across);
    Inc(P, Along);
  end;
end;

procedure MBEdge(var B: TBytes; P, Across, Along, Count, Thresh, IT, HevT: Integer);
var
  I, T2: Integer;
begin
  T2 := 2 * Thresh + 1;
  for I := 0 to Count - 1 do
  begin
    if NeedsFilter2(B, P, Across, T2, IT) then
    begin
      if Hev(B, P, Across, HevT) then DoFilter2(B, P, Across)
      else DoFilter6(B, P, Across);
    end;
    Inc(P, Along);
  end;
end;

procedure InnerEdge(var B: TBytes; P, Across, Along, Count, Thresh, IT, HevT: Integer);
var
  I, T2: Integer;
begin
  T2 := 2 * Thresh + 1;
  for I := 0 to Count - 1 do
  begin
    if NeedsFilter2(B, P, Across, T2, IT) then
    begin
      if Hev(B, P, Across, HevT) then DoFilter2(B, P, Across)
      else DoFilter4(B, P, Across);
    end;
    Inc(P, Along);
  end;
end;

(* ====================================================================== *)
(* decoder                                                                *)
(* ====================================================================== *)

type
  TQuant = record
    YDc, YAc, Y2Dc, Y2Ac, UVDc, UVAc: Integer;
  end;

  TFilterStrength = record
    Limit, ILevel, HevT: Integer; (* Limit = 0: no filtering *)
  end;

  TVP8Decoder = class
  public
    Data: TBytes;
    W, H, MBW, MBH: Integer;
    SegEnabled, SegUpdateMap, SegAbsolute: Boolean;
    SegQuant, SegLf: array[0..3] of Integer;
    SegProbs: array[0..2] of Byte;
    FilterSimple: Boolean;
    FilterLevel, Sharpness: Integer;
    LfDeltaEnabled: Boolean;
    RefDelta, ModeDelta: array[0..3] of Integer;
    NumParts: Integer;
    BD: TBoolDec;
    Parts: array[0..7] of TBoolDec;
    Quant: array[0..3] of TQuant;
    FStr: array[0..3, 0..1] of TFilterStrength;
    Probs: array[0..1055] of Byte;
    UseSkip: Boolean;
    SkipProb: Integer;
    YP, UP, VP: TBytes;
    YStride, UVStride: Integer;
    (* per macroblock, for the loop filter *)
    MBFilter: TBytes;  (* bits 0..1 segment, bit 2 is4x4, bit 3 inner *)
    (* contexts *)
    IntraTop: TBytes;  (* 4 per MB column *)
    IntraLeft: array[0..3] of Byte;
    NzTop: TBytes;     (* 9 per MB column: Y0..3, U0..1, V0..1, Y2 *)
    NzLeft: array[0..8] of Byte;
    Coeffs: TCoeffs;
    Work: TWork;
    procedure ParseHeader;
    procedure DecodeFrame;
    function GetCoeffs(var D: TBoolDec; T, Ctx, DQDc, DQAc, First, Base: Integer): Integer;
    function ParseResiduals(var D: TBoolDec; MBX: Integer; const Q: TQuant; Is4x4: Boolean): Boolean;
    procedure Reconstruct(MBX, MBY, YMode, UVMode: Integer; const BModes: array of Byte;
      NonZero: Boolean);
    procedure LoopFilter;
  end;

procedure TVP8Decoder.ParseHeader;
var
  Bits: Cardinal;
  Part0, I, J, Base, Q, PartStart, SizeBytes, Avail, Sz: Integer;
  Len: Integer;
  Lvl, ILvl: Integer;
  DYDc, DY2Dc, DY2Ac, DUVDc, DUVAc: Integer;
begin
  Len := Length(Data);
  if Len < 10 then Fail('lossy frame too short');
  Bits := Cardinal(Data[0]) or (Cardinal(Data[1]) shl 8) or (Cardinal(Data[2]) shl 16);
  if (Bits and 1) <> 0 then Fail('not a key frame');
  if ((Bits shr 1) and 7) > 3 then Fail('unknown VP8 profile');
  Part0 := Bits shr 5;
  if (Data[3] <> $9D) or (Data[4] <> $01) or (Data[5] <> $2A) then Fail('bad VP8 start code');
  W := (Data[6] or (Integer(Data[7]) shl 8)) and $3FFF;
  H := (Data[8] or (Integer(Data[9]) shl 8)) and $3FFF;
  if (W = 0) or (H = 0) then Fail('bad VP8 frame size');
  if Part0 > Len - 10 then Fail('truncated VP8 header');
  MBW := (W + 15) shr 4;
  MBH := (H + 15) shr 4;
  BDInit(BD, Data, 10, Part0);

  BDGet(BD, 128); (* colour space *)
  BDGet(BD, 128); (* clamping type *)
  SegEnabled := BDGet(BD, 128) = 1;
  SegUpdateMap := False;
  SegAbsolute := False;
  for I := 0 to 3 do
  begin
    SegQuant[I] := 0;
    SegLf[I] := 0;
  end;
  for I := 0 to 2 do SegProbs[I] := 255;
  if SegEnabled then
  begin
    SegUpdateMap := BDGet(BD, 128) = 1;
    if BDGet(BD, 128) = 1 then
    begin
      SegAbsolute := BDGet(BD, 128) = 1;
      for I := 0 to 3 do SegQuant[I] := BDOptSigned(BD, 7);
      for I := 0 to 3 do SegLf[I] := BDOptSigned(BD, 6);
    end;
    if SegUpdateMap then
      for I := 0 to 2 do
        if BDGet(BD, 128) = 1 then SegProbs[I] := BDLit(BD, 8);
  end;
  FilterSimple := BDGet(BD, 128) = 1;
  FilterLevel := BDLit(BD, 6);
  Sharpness := BDLit(BD, 3);
  LfDeltaEnabled := BDGet(BD, 128) = 1;
  for I := 0 to 3 do
  begin
    RefDelta[I] := 0;
    ModeDelta[I] := 0;
  end;
  if LfDeltaEnabled then
    if BDGet(BD, 128) = 1 then
    begin
      for I := 0 to 3 do
        if BDGet(BD, 128) = 1 then RefDelta[I] := BDSigned(BD, 6);
      for I := 0 to 3 do
        if BDGet(BD, 128) = 1 then ModeDelta[I] := BDSigned(BD, 6);
    end;
  NumParts := 1 shl BDLit(BD, 2);

  (* token partitions *)
  PartStart := 10 + Part0;
  SizeBytes := 3 * (NumParts - 1);
  if PartStart + SizeBytes > Len then Fail('truncated VP8 partitions');
  Avail := Len - PartStart - SizeBytes;
  J := PartStart + SizeBytes;
  for I := 0 to NumParts - 1 do
  begin
    if I < NumParts - 1 then
    begin
      Sz := Data[PartStart + I * 3] or (Integer(Data[PartStart + I * 3 + 1]) shl 8) or
        (Integer(Data[PartStart + I * 3 + 2]) shl 16);
      if Sz > Avail then Fail('truncated VP8 partition');
    end
    else
      Sz := Avail;
    BDInit(Parts[I], Data, J, Sz);
    Inc(J, Sz);
    Dec(Avail, Sz);
  end;

  (* quantisers *)
  Base := BDLit(BD, 7);
  DYDc := BDOptSigned(BD, 4);
  DY2Dc := BDOptSigned(BD, 4);
  DY2Ac := BDOptSigned(BD, 4);
  DUVDc := BDOptSigned(BD, 4);
  DUVAc := BDOptSigned(BD, 4);
  for I := 3 downto 0 do
  begin
    if SegEnabled then
    begin
      Q := SegQuant[I];
      if not SegAbsolute then Inc(Q, Base);
    end
    else if I > 0 then
      Continue
    else
      Q := Base;
    Quant[I].YAc := AcQLookup[EnsureRange(Q, 0, 127)];
    Quant[I].YDc := DcQLookup[EnsureRange(Q + DYDc, 0, 127)];
    Quant[I].Y2Dc := DcQLookup[EnsureRange(Q + DY2Dc, 0, 127)] * 2;
    Quant[I].Y2Ac := (AcQLookup[EnsureRange(Q + DY2Ac, 0, 127)] * 155) div 100;
    if Quant[I].Y2Ac < 8 then Quant[I].Y2Ac := 8;
    Quant[I].UVDc := DcQLookup[EnsureRange(Q + DUVDc, 0, 117)];
    Quant[I].UVAc := AcQLookup[EnsureRange(Q + DUVAc, 0, 127)];
  end;
  if not SegEnabled then
    for I := 1 to 3 do Quant[I] := Quant[0];

  BDGet(BD, 128); (* refresh entropy probs: irrelevant for a still image *)
  Move(DefaultCoeffProbs[0], Probs[0], 1056);
  for I := 0 to 1055 do
    if BDGet(BD, CoeffUpdateProbs[I]) = 1 then Probs[I] := BDLit(BD, 8);
  UseSkip := BDGet(BD, 128) = 1;
  if UseSkip then SkipProb := BDLit(BD, 8) else SkipProb := 0;

  (* filter strengths per segment and mode class *)
  for I := 0 to 3 do
  begin
    if SegEnabled then
    begin
      Base := SegLf[I];
      if not SegAbsolute then Inc(Base, FilterLevel);
    end
    else
      Base := FilterLevel;
    for J := 0 to 1 do
    begin
      Lvl := Base;
      if LfDeltaEnabled then
      begin
        Inc(Lvl, RefDelta[0]);
        if J = 1 then Inc(Lvl, ModeDelta[0]);
      end;
      Lvl := EnsureRange(Lvl, 0, 63);
      if Lvl > 0 then
      begin
        ILvl := Lvl;
        if Sharpness > 0 then
        begin
          if Sharpness > 4 then ILvl := ILvl shr 2 else ILvl := ILvl shr 1;
          if ILvl > 9 - Sharpness then ILvl := 9 - Sharpness;
        end;
        if ILvl < 1 then ILvl := 1;
        FStr[I, J].ILevel := ILvl;
        FStr[I, J].Limit := 2 * Lvl + ILvl;
        if Lvl >= 40 then FStr[I, J].HevT := 2
        else if Lvl >= 15 then FStr[I, J].HevT := 1
        else FStr[I, J].HevT := 0;
      end
      else
        FStr[I, J].Limit := 0;
    end;
  end;
end;

function TVP8Decoder.GetCoeffs(var D: TBoolDec; T, Ctx, DQDc, DQAc, First, Base: Integer): Integer;
var
  N, P, V, Cat, B1, I, Dq: Integer;
begin
  N := First;
  P := ((T * 8 + CoeffBands[N]) * 3 + Ctx) * 11;
  while N < 16 do
  begin
    if BDGet(D, Probs[P]) = 0 then Exit(N); (* end of block *)
    while BDGet(D, Probs[P + 1]) = 0 do
    begin
      Inc(N);
      if N = 16 then Exit(16);
      P := ((T * 8 + CoeffBands[N]) * 3) * 11;
    end;
    if BDGet(D, Probs[P + 2]) = 0 then
    begin
      V := 1;
      Ctx := 1;
    end
    else
    begin
      if BDGet(D, Probs[P + 3]) = 0 then
      begin
        if BDGet(D, Probs[P + 4]) = 0 then V := 2
        else V := 3 + BDGet(D, Probs[P + 5]);
      end
      else if BDGet(D, Probs[P + 6]) = 0 then
      begin
        if BDGet(D, Probs[P + 7]) = 0 then V := 5 + BDGet(D, 159)
        else
        begin
          V := 7 + 2 * BDGet(D, 165);
          Inc(V, BDGet(D, 145));
        end;
      end
      else
      begin
        B1 := BDGet(D, Probs[P + 8]);
        Cat := 2 * B1 + BDGet(D, Probs[P + 9 + B1]);
        V := 0;
        case Cat of
          0: for I := 0 to 2 do V := V + V + BDGet(D, PCat3[I]);
          1: for I := 0 to 3 do V := V + V + BDGet(D, PCat4[I]);
          2: for I := 0 to 4 do V := V + V + BDGet(D, PCat5[I]);
        else
          for I := 0 to 10 do V := V + V + BDGet(D, PCat6[I]);
        end;
        Inc(V, 3 + (8 shl Cat));
      end;
      Ctx := 2;
    end;
    if BDGet(D, 128) = 1 then V := -V;
    if N > 0 then Dq := DQAc else Dq := DQDc;
    Coeffs[Base + Zigzag[N]] := SmallInt(V * Dq);
    Inc(N);
    if N < 16 then P := ((T * 8 + CoeffBands[N]) * 3 + Ctx) * 11;
  end;
  Result := 16;
end;

function TVP8Decoder.ParseResiduals(var D: TBoolDec; MBX: Integer; const Q: TQuant;
  Is4x4: Boolean): Boolean;
var
  X, Y, C, L, NZ, First, T, Ctx, Blk, TopBase: Integer;
begin
  FillChar(Coeffs, SizeOf(Coeffs), 0);
  Result := False;
  TopBase := MBX * 9;
  if not Is4x4 then
  begin
    Ctx := NzTop[TopBase + 8] + NzLeft[8];
    NZ := GetCoeffs(D, 1, Ctx, Q.Y2Dc, Q.Y2Ac, 0, 384);
    L := Ord(NZ > 0);
    NzTop[TopBase + 8] := L;
    NzLeft[8] := L;
    InverseWHT(Coeffs);
    First := 1;
    T := 0;
  end
  else
  begin
    First := 0;
    T := 3;
  end;
  for Y := 0 to 3 do
  begin
    L := NzLeft[Y];
    for X := 0 to 3 do
    begin
      Blk := (Y * 4 + X) * 16;
      NZ := GetCoeffs(D, T, L + NzTop[TopBase + X], Q.YDc, Q.YAc, First, Blk);
      L := Ord(NZ > First);
      NzTop[TopBase + X] := L;
      if (NZ > 1) or (Coeffs[Blk] <> 0) then Result := True;
    end;
    NzLeft[Y] := L;
  end;
  for C := 0 to 1 do
    for Y := 0 to 1 do
    begin
      L := NzLeft[4 + C * 2 + Y];
      for X := 0 to 1 do
      begin
        Blk := (16 + C * 4 + Y * 2 + X) * 16;
        NZ := GetCoeffs(D, 2, L + NzTop[TopBase + 4 + C * 2 + X], Q.UVDc, Q.UVAc, 0, Blk);
        L := Ord(NZ > 0);
        NzTop[TopBase + 4 + C * 2 + X] := L;
        if (NZ > 1) or (Coeffs[Blk] <> 0) then Result := True;
      end;
      NzLeft[4 + C * 2 + Y] := L;
    end;
end;

function BlockNonZero(const C: TCoeffs; Base: Integer; out DCOnly: Boolean): Boolean;
var
  I: Integer;
begin
  DCOnly := True;
  for I := 1 to 15 do
    if C[Base + I] <> 0 then
    begin
      DCOnly := False;
      Exit(True);
    end;
  Result := C[Base] <> 0;
end;

procedure AddResidual(const C: TCoeffs; Blk: Integer; var Wk: TWork; O: Integer);
var
  DCOnly: Boolean;
begin
  if BlockNonZero(C, Blk * 16, DCOnly) then
  begin
    if DCOnly then DCAdd(C[Blk * 16], Wk, O)
    else IDCTAdd(C, Blk * 16, Wk, O);
  end;
end;

procedure TVP8Decoder.Reconstruct(MBX, MBY, YMode, UVMode: Integer; const BModes: array of Byte;
  NonZero: Boolean);
var
  Y, I, PX, PY, Src, Ch, Org, CW: Integer;
  Plane: TBytes;
  TopRight: array[0..3] of Byte;
begin
  PX := MBX * 16;
  PY := MBY * 16;
  (* ---- luma borders ---- *)
  if MBY > 0 then
    Move(YP[(PY - 1) * YStride + PX], Work[YOrg - BPS], 16)
  else
    FillChar(Work[YOrg - BPS], 16, 127);
  if MBY = 0 then Work[YOrg - BPS - 1] := 127
  else if MBX = 0 then Work[YOrg - BPS - 1] := 129
  else Work[YOrg - BPS - 1] := YP[(PY - 1) * YStride + PX - 1];
  for Y := 0 to 15 do
    if MBX > 0 then Work[YOrg + Y * BPS - 1] := YP[(PY + Y) * YStride + PX - 1]
    else Work[YOrg + Y * BPS - 1] := 129;
  if YMode = B_PRED then
  begin
    if MBY = 0 then FillChar(TopRight, 4, 127)
    else if MBX = MBW - 1 then FillChar(TopRight, 4, YP[(PY - 1) * YStride + PX + 15])
    else Move(YP[(PY - 1) * YStride + PX + 16], TopRight[0], 4);
    for I := 0 to 3 do
      Move(TopRight[0], Work[YOrg + (I * 4 - 1) * BPS + 16], 4);
    for I := 0 to 15 do
    begin
      Org := YOrg + (I shr 2) * 4 * BPS + (I and 3) * 4;
      PredictSub(Work, Org, BModes[I]);
      if NonZero then AddResidual(Coeffs, I, Work, Org);
    end;
  end
  else
  begin
    PredictBlock(Work, YOrg, 16, YMode, MBY > 0, MBX > 0);
    if NonZero then
      for I := 0 to 15 do
        AddResidual(Coeffs, I, Work, YOrg + (I shr 2) * 4 * BPS + (I and 3) * 4);
  end;
  for Y := 0 to 15 do
    Move(Work[YOrg + Y * BPS], YP[(PY + Y) * YStride + PX], 16);

  (* ---- chroma ---- *)
  PX := MBX * 8;
  PY := MBY * 8;
  CW := UVStride;
  for Ch := 0 to 1 do
  begin
    if Ch = 0 then
    begin
      Plane := UP;
      Org := UOrg;
    end
    else
    begin
      Plane := VP;
      Org := VOrg;
    end;
    if MBY > 0 then Move(Plane[(PY - 1) * CW + PX], Work[Org - BPS], 8)
    else FillChar(Work[Org - BPS], 8, 127);
    if MBY = 0 then Work[Org - BPS - 1] := 127
    else if MBX = 0 then Work[Org - BPS - 1] := 129
    else Work[Org - BPS - 1] := Plane[(PY - 1) * CW + PX - 1];
    for Y := 0 to 7 do
      if MBX > 0 then Work[Org + Y * BPS - 1] := Plane[(PY + Y) * CW + PX - 1]
      else Work[Org + Y * BPS - 1] := 129;
    PredictBlock(Work, Org, 8, UVMode, MBY > 0, MBX > 0);
    if NonZero then
      for I := 0 to 3 do
        AddResidual(Coeffs, 16 + Ch * 4 + I, Work, Org + (I shr 1) * 4 * BPS + (I and 1) * 4);
    for Y := 0 to 7 do
    begin
      Src := Org + Y * BPS;
      Move(Work[Src], Plane[(PY + Y) * CW + PX], 8);
    end;
  end;
end;

procedure TVP8Decoder.DecodeFrame;
var
  MBX, MBY, I, Seg, YMode, UVMode, A, L: Integer;
  Skip, NonZero, Is4x4: Boolean;
  BModes: array[0..15] of Byte;
  PIdx: Integer;
begin
  YStride := MBW * 16;
  UVStride := MBW * 8;
  SetLength(YP, YStride * MBH * 16);
  SetLength(UP, UVStride * MBH * 8);
  SetLength(VP, UVStride * MBH * 8);
  SetLength(MBFilter, MBW * MBH);
  SetLength(IntraTop, MBW * 4);
  FillChar(IntraTop[0], MBW * 4, B_DC_PRED);
  SetLength(NzTop, MBW * 9);
  FillChar(NzTop[0], MBW * 9, 0);
  for MBY := 0 to MBH - 1 do
  begin
    FillChar(IntraLeft, SizeOf(IntraLeft), B_DC_PRED);
    FillChar(NzLeft, SizeOf(NzLeft), 0);
    PIdx := MBY and (NumParts - 1);
    for MBX := 0 to MBW - 1 do
    begin
      (* ---- macroblock header (first partition) ---- *)
      if SegUpdateMap then Seg := TreeRead(BD, SegmentTree, SegProbs, 0) else Seg := 0;
      if UseSkip then Skip := BDGet(BD, SkipProb) = 1 else Skip := False;
      YMode := TreeRead(BD, KfYModeTree, KfYModeProbs, 0);
      Is4x4 := YMode = B_PRED;
      if Is4x4 then
      begin
        for I := 0 to 15 do
        begin
          A := IntraTop[MBX * 4 + (I and 3)];
          L := IntraLeft[I shr 2];
          BModes[I] := TreeRead(BD, BModeTree, KfBModeProbs, (A * 10 + L) * 9);
          IntraTop[MBX * 4 + (I and 3)] := BModes[I];
          IntraLeft[I shr 2] := BModes[I];
        end;
      end
      else
      begin
        FillChar(IntraTop[MBX * 4], 4, ImpliedBMode[YMode]);
        FillChar(IntraLeft, 4, ImpliedBMode[YMode]);
      end;
      UVMode := TreeRead(BD, UVModeTree, KfUVModeProbs, 0);

      (* ---- residuals ---- *)
      if not Skip then
        NonZero := ParseResiduals(Parts[PIdx], MBX, Quant[Seg], Is4x4)
      else
      begin
        NonZero := False;
        FillChar(NzTop[MBX * 9], 8, 0);
        FillChar(NzLeft, 8, 0);
        if not Is4x4 then
        begin
          NzTop[MBX * 9 + 8] := 0;
          NzLeft[8] := 0;
        end;
      end;
      Reconstruct(MBX, MBY, YMode, UVMode, BModes, NonZero);
      MBFilter[MBY * MBW + MBX] := Seg or (Ord(Is4x4) shl 2) or (Ord(Is4x4 or NonZero) shl 3);
    end;
    if (Parts[PIdx].Over > 8) or (BD.Over > 8) then Fail('truncated lossy data');
  end;
  if FilterLevel > 0 then LoopFilter;
end;

procedure TVP8Decoder.LoopFilter;
var
  MBX, MBY, F, Limit, IL, HT, P, I, Ch: Integer;
  Inner: Boolean;
  Plane: TBytes;
begin
  for MBY := 0 to MBH - 1 do
    for MBX := 0 to MBW - 1 do
    begin
      F := MBFilter[MBY * MBW + MBX];
      Limit := FStr[F and 3, (F shr 2) and 1].Limit;
      IL := FStr[F and 3, (F shr 2) and 1].ILevel;
      HT := FStr[F and 3, (F shr 2) and 1].HevT;
      if Limit = 0 then Continue;
      Inner := (F and 8) <> 0;
      P := MBY * 16 * YStride + MBX * 16;
      if FilterSimple then
      begin
        if MBX > 0 then SimpleEdge(YP, P, 1, YStride, 16, Limit + 4);
        if Inner then
          for I := 1 to 3 do SimpleEdge(YP, P + I * 4, 1, YStride, 16, Limit);
        if MBY > 0 then SimpleEdge(YP, P, YStride, 1, 16, Limit + 4);
        if Inner then
          for I := 1 to 3 do SimpleEdge(YP, P + I * 4 * YStride, YStride, 1, 16, Limit);
      end
      else
      begin
        if MBX > 0 then MBEdge(YP, P, 1, YStride, 16, Limit + 4, IL, HT);
        if Inner then
          for I := 1 to 3 do InnerEdge(YP, P + I * 4, 1, YStride, 16, Limit, IL, HT);
        if MBY > 0 then MBEdge(YP, P, YStride, 1, 16, Limit + 4, IL, HT);
        if Inner then
          for I := 1 to 3 do InnerEdge(YP, P + I * 4 * YStride, YStride, 1, 16, Limit, IL, HT);
        P := MBY * 8 * UVStride + MBX * 8;
        for Ch := 0 to 1 do
        begin
          if Ch = 0 then Plane := UP else Plane := VP;
          if MBX > 0 then MBEdge(Plane, P, 1, UVStride, 8, Limit + 4, IL, HT);
          if Inner then InnerEdge(Plane, P + 4, 1, UVStride, 8, Limit, IL, HT);
          if MBY > 0 then MBEdge(Plane, P, UVStride, 1, 8, Limit + 4, IL, HT);
          if Inner then InnerEdge(Plane, P + 4 * UVStride, UVStride, 1, 8, Limit, IL, HT);
        end;
      end;
    end;
end;

function VP8GetInfo(const Data: TBytes; Ofs, Len: Integer; out W, H: Integer): Boolean;
begin
  Result := False;
  W := 0;
  H := 0;
  if (Ofs < 0) or (Len < 10) or (Int64(Ofs) + Len > Length(Data)) then Exit;
  if (Data[Ofs] and 1) <> 0 then Exit;
  if (Data[Ofs + 3] <> $9D) or (Data[Ofs + 4] <> $01) or (Data[Ofs + 5] <> $2A) then Exit;
  W := (Data[Ofs + 6] or (Integer(Data[Ofs + 7]) shl 8)) and $3FFF;
  H := (Data[Ofs + 8] or (Integer(Data[Ofs + 9]) shl 8)) and $3FFF;
  Result := (W > 0) and (H > 0);
end;

function RunDecoder(const Data: TBytes; Ofs, Len: Integer): TVP8Decoder;
begin
  if (Ofs < 0) or (Len < 0) or (Int64(Ofs) + Len > Length(Data)) then Fail('bad chunk bounds');
  Result := TVP8Decoder.Create;
  try
    Result.Data := Copy(Data, Ofs, Len);
    Result.ParseHeader;
    Result.DecodeFrame;
  except
    Result.Free;
    raise;
  end;
end;

procedure VP8DecodeYUV(const Data: TBytes; Ofs, Len: Integer; out W, H: Integer;
  out Y, U, V: TBytes);
var
  D: TVP8Decoder;
  CW, CH, I: Integer;
begin
  D := RunDecoder(Data, Ofs, Len);
  try
    W := D.W;
    H := D.H;
    CW := (W + 1) shr 1;
    CH := (H + 1) shr 1;
    SetLength(Y, W * H);
    SetLength(U, CW * CH);
    SetLength(V, CW * CH);
    for I := 0 to H - 1 do Move(D.YP[I * D.YStride], Y[I * W], W);
    for I := 0 to CH - 1 do
    begin
      Move(D.UP[I * D.UVStride], U[I * CW], CW);
      Move(D.VP[I * D.UVStride], V[I * CW], CW);
    end;
  finally
    D.Free;
  end;
end;

(* BT.601 studio range, 16.16 fixed point *)
const
  KY = 76309;    (* 1.164383 *)
  KRV = 104597;  (* 1.596027 *)
  KGU = 25675;   (* 0.391762 *)
  KGV = 53279;   (* 0.812968 *)
  KBU = 132201;  (* 2.017232 *)

function Fix8(V: Integer): Byte; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 255 shl 16 then Result := 255
  else Result := V shr 16;
end;

function VP8Decode(const Data: TBytes; Ofs, Len: Integer): TRaster;
var
  D: TVP8Decoder;
  X, Y, W, H, CW, CH, RA, RB, I, J, YY, UU, VV, C: Integer;
  VU, VV2: TIntArray;
  Row: PPixelArray;
begin
  D := RunDecoder(Data, Ofs, Len);
  try
    W := D.W;
    H := D.H;
    CW := (W + 1) shr 1;
    CH := (H + 1) shr 1;
    Result := TRaster.Create(W, H);
    SetLength(VU, CW);
    SetLength(VV2, CW);
    for Y := 0 to H - 1 do
    begin
      RA := Y shr 1;
      if Y and 1 = 1 then RB := Min(RA + 1, CH - 1) else RB := Max(RA - 1, 0);
      for I := 0 to CW - 1 do
      begin
        VU[I] := 3 * D.UP[RA * D.UVStride + I] + D.UP[RB * D.UVStride + I];
        VV2[I] := 3 * D.VP[RA * D.UVStride + I] + D.VP[RB * D.UVStride + I];
      end;
      Row := Result.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        I := X shr 1;
        if X and 1 = 1 then J := Min(I + 1, CW - 1) else J := Max(I - 1, 0);
        UU := ((3 * VU[I] + VU[J] + 8) shr 4) - 128;
        VV := ((3 * VV2[I] + VV2[J] + 8) shr 4) - 128;
        YY := (D.YP[Y * D.YStride + X] - 16) * KY + 32768;
        C := YY + KRV * VV;
        Row[X].R := Fix8(C);
        C := YY - KGU * UU - KGV * VV;
        Row[X].G := Fix8(C);
        C := YY + KBU * UU;
        Row[X].B := Fix8(C);
        Row[X].A := 255;
      end;
    end;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* encoder                                                                *)
(* ====================================================================== *)

const
  HadamardM: array[0..3, 0..3] of Integer = ((1, 1, 1, 1), (1, 1, -1, -1), (1, -1, -1, 1), (1, -1, 1, -1));

function HSign(R, C: Integer): Integer; inline;
begin
  Result := HadamardM[R, C];
end;

type
  TBoolEnc = record
    Buf: TBytes;
    Len: Integer;
    Range: Cardinal;
    Bottom: Cardinal;
    BitCount: Integer;
  end;

procedure BEInit(var E: TBoolEnc);
begin
  SetLength(E.Buf, 4096);
  E.Len := 0;
  E.Range := 255;
  E.Bottom := 0;
  E.BitCount := 24;
end;

procedure BEAddOne(var E: TBoolEnc);
var
  Q: Integer;
begin
  Q := E.Len - 1;
  while (Q >= 0) and (E.Buf[Q] = 255) do
  begin
    E.Buf[Q] := 0;
    Dec(Q);
  end;
  if Q >= 0 then Inc(E.Buf[Q]);
end;

procedure BEByte(var E: TBoolEnc; V: Byte);
begin
  if E.Len >= Length(E.Buf) then SetLength(E.Buf, Length(E.Buf) * 2);
  E.Buf[E.Len] := V;
  Inc(E.Len);
end;

procedure BEPut(var E: TBoolEnc; Prob, Bit: Integer);
var
  Split: Cardinal;
begin
  Split := 1 + (((E.Range - 1) * Cardinal(Prob)) shr 8);
  if Bit <> 0 then
  begin
    E.Bottom := Cardinal((UInt64(E.Bottom) + Split) and $FFFFFFFF);
    E.Range := E.Range - Split;
  end
  else
    E.Range := Split;
  while E.Range < 128 do
  begin
    E.Range := E.Range shl 1;
    if (E.Bottom and $80000000) <> 0 then BEAddOne(E);
    E.Bottom := Cardinal((UInt64(E.Bottom) shl 1) and $FFFFFFFF);
    Dec(E.BitCount);
    if E.BitCount = 0 then
    begin
      BEByte(E, Byte(E.Bottom shr 24));
      E.Bottom := E.Bottom and $FFFFFF;
      E.BitCount := 8;
    end;
  end;
end;

procedure BELit(var E: TBoolEnc; V, N: Integer);
var
  I: Integer;
begin
  for I := N - 1 downto 0 do
    BEPut(E, 128, (V shr I) and 1);
end;

procedure BEFlush(var E: TBoolEnc);
var
  C, I: Integer;
  V: UInt64;
begin
  C := E.BitCount;
  V := E.Bottom;
  if (V and (UInt64(1) shl (32 - C))) <> 0 then BEAddOne(E);
  V := (V shl (C and 7)) and $FFFFFFFF;
  C := C shr 3;
  for I := 1 to C do V := (V shl 8) and $FFFFFFFF;
  for I := 1 to 4 do
  begin
    BEByte(E, Byte(V shr 24));
    V := (V shl 8) and $FFFFFFFF;
  end;
end;

(* writes Value through a token tree *)
function TreeFind(const Tree: array of ShortInt; Node, Value: Integer; var Path: array of Integer;
  Depth: Integer; out PathLen: Integer): Boolean;
var
  B, T: Integer;
begin
  for B := 0 to 1 do
  begin
    T := Tree[Node + B];
    Path[Depth] := Node * 2 + B; (* node index * 2 + bit *)
    if T <= 0 then
    begin
      if -T = Value then
      begin
        PathLen := Depth + 1;
        Exit(True);
      end;
    end
    else if TreeFind(Tree, T, Value, Path, Depth + 1, PathLen) then
      Exit(True);
  end;
  Result := False;
end;

procedure TreeWrite(var E: TBoolEnc; const Tree: array of ShortInt; const Probs: array of Byte;
  Value: Integer);
var
  Path: array[0..15] of Integer;
  N, I: Integer;
begin
  if not TreeFind(Tree, 0, Value, Path, 0, N) then Exit;
  for I := 0 to N - 1 do
    BEPut(E, Probs[(Path[I] shr 1) shr 1], Path[I] and 1);
end;

type
  TMBEnc = record
    YMode, UVMode: Byte;
    Skip: Boolean;
    Levels: array[0..25 * 16 - 1] of SmallInt; (* quantised, zigzag order per block *)
  end;
  TMBEncArray = array of TMBEnc;

  TTokenStats = array[0..1055, 0..1] of Integer;

  TVP8Encoder = class
  public
    W, H, MBW, MBH: Integer;
    SY, SU, SV: TBytes;   (* source, padded *)
    RY, RU, RV: TBytes;   (* reconstruction *)
    YStride, UVStride: Integer;
    Q: TQuant;
    QIndex, FilterLvl: Integer;
    MBs: TMBEncArray;
    Probs: array[0..1055] of Byte;
    Stats: TTokenStats;
    Counting: Boolean;
    Work: TWork;
    NzTop: TBytes;
    NzLeft: array[0..8] of Byte;
    procedure LoadSource(R: TRaster);
    procedure EncodeMB(MBX, MBY: Integer; var M: TMBEnc);
    procedure PutBit(var E: TBoolEnc; P, Bit: Integer);
    function PutCoeffs(var E: TBoolEnc; const M: TMBEnc; Blk, T, Ctx, First: Integer): Integer;
    procedure PutResiduals(var E: TBoolEnc; MBX: Integer; const M: TMBEnc);
    procedure WriteTokens(var E: TBoolEnc);
    function Build: TBytes;
  end;

procedure TVP8Encoder.LoadSource(R: TRaster);
var
  X, Y, SX, SY2, I, J, CR, CG, CB, N: Integer;
  P: TPixel;
begin
  W := R.Width;
  H := R.Height;
  MBW := (W + 15) shr 4;
  MBH := (H + 15) shr 4;
  YStride := MBW * 16;
  UVStride := MBW * 8;
  SetLength(SY, YStride * MBH * 16);
  SetLength(SU, UVStride * MBH * 8);
  SetLength(SV, UVStride * MBH * 8);
  for Y := 0 to MBH * 16 - 1 do
    for X := 0 to MBW * 16 - 1 do
    begin
      P := R.Pixels[Min(X, W - 1), Min(Y, H - 1)];
      SY[Y * YStride + X] := Clip255((16829 * P.R + 33039 * P.G + 6416 * P.B + 32768 + (16 shl 16)) shr 16);
    end;
  for Y := 0 to MBH * 8 - 1 do
    for X := 0 to MBW * 8 - 1 do
    begin
      CR := 0; CG := 0; CB := 0; N := 0;
      for J := 0 to 1 do
        for I := 0 to 1 do
        begin
          SX := Min(X * 2 + I, W - 1);
          SY2 := Min(Y * 2 + J, H - 1);
          P := R.Pixels[SX, SY2];
          Inc(CR, P.R); Inc(CG, P.G); Inc(CB, P.B); Inc(N);
        end;
      (* sums of 4 pixels: coefficients scaled by 1/4 *)
      SU[Y * UVStride + X] := Clip255((-9714 * CR - 19070 * CG + 28784 * CB + 4 * 32768 + (128 shl 18)) div (1 shl 18));
      SV[Y * UVStride + X] := Clip255((28784 * CR - 24103 * CG - 4681 * CB + 4 * 32768 + (128 shl 18)) div (1 shl 18));
    end;
  SetLength(RY, Length(SY));
  SetLength(RU, Length(SU));
  SetLength(RV, Length(SV));
end;

(* forward 4x4 DCT matching the decoder's inverse: C = (Inv^T S Inv) / 2 *)
procedure FDCT(const S: array of Integer; var C: array of Double);
const
  CP = 1.30656296487637652786; (* 1 + 20091/65536 *)
  SP = 0.54119610014619698440; (* 35468/65536 *)
var
  M: array[0..3, 0..3] of Double;
  T: array[0..3, 0..3] of Double;
  R, K, I: Integer;
  V: Double;
begin
  (* Inv[r][k]: rows = sample index, cols = coefficient index *)
  M[0, 0] := 1; M[0, 1] := CP;  M[0, 2] := 1;  M[0, 3] := SP;
  M[1, 0] := 1; M[1, 1] := SP;  M[1, 2] := -1; M[1, 3] := -CP;
  M[2, 0] := 1; M[2, 1] := -SP; M[2, 2] := -1; M[2, 3] := CP;
  M[3, 0] := 1; M[3, 1] := -CP; M[3, 2] := 1;  M[3, 3] := -SP;
  (* T = Inv^T * S *)
  for K := 0 to 3 do
    for I := 0 to 3 do
    begin
      V := 0;
      for R := 0 to 3 do V := V + M[R, K] * S[R * 4 + I];
      T[K, I] := V;
    end;
  (* C = T * Inv / 2 *)
  for K := 0 to 3 do
    for I := 0 to 3 do
    begin
      V := 0;
      for R := 0 to 3 do V := V + T[K, R] * M[R, I];
      C[K * 4 + I] := V * 0.5;
    end;
end;

function Quantize(V: Double; Q: Integer; Bias: Double): Integer;
begin
  if V >= 0 then Result := Trunc(V / Q + Bias)
  else Result := -Trunc(-V / Q + Bias);
  if Result > 2114 then Result := 2114;
  if Result < -2114 then Result := -2114;
end;

function SSEBlock(const Wk: TWork; O: Integer; const Src: TBytes; SO, SStride, Size: Integer): Int64;
var
  X, Y, D: Integer;
begin
  Result := 0;
  for Y := 0 to Size - 1 do
    for X := 0 to Size - 1 do
    begin
      D := Wk[O + Y * BPS + X] - Src[SO + Y * SStride + X];
      Inc(Result, D * D);
    end;
end;

procedure TVP8Encoder.EncodeMB(MBX, MBY: Integer; var M: TMBEnc);
var
  PX, PY, X, Y, I, J, K, Mode, Best, Ch, Org, CW, B: Integer;
  Cost, BestCost: Int64;
  Plane, Src: TBytes;
  S: array[0..15] of Integer;
  C: array[0..15] of Double;
  DC: array[0..15] of Integer;
  Dq: TCoeffs;
  Any: Boolean;

  procedure Borders(const P: TBytes; O, Stride, BX, BY, Size: Integer);
  var
    YY: Integer;
  begin
    if MBY > 0 then Move(P[(BY - 1) * Stride + BX], Work[O - BPS], Size)
    else FillChar(Work[O - BPS], Size, 127);
    if MBY = 0 then Work[O - BPS - 1] := 127
    else if MBX = 0 then Work[O - BPS - 1] := 129
    else Work[O - BPS - 1] := P[(BY - 1) * Stride + BX - 1];
    for YY := 0 to Size - 1 do
      if MBX > 0 then Work[O + YY * BPS - 1] := P[(BY + YY) * Stride + BX - 1]
      else Work[O + YY * BPS - 1] := 129;
  end;

begin
  FillChar(M.Levels, SizeOf(M.Levels), 0);
  FillChar(Dq, SizeOf(Dq), 0);
  PX := MBX * 16;
  PY := MBY * 16;
  (* ---- luma: choose the 16x16 mode ---- *)
  Borders(RY, YOrg, YStride, PX, PY, 16);
  Best := DC_PRED;
  BestCost := High(Int64);
  for Mode := DC_PRED to TM_PRED do
  begin
    PredictBlock(Work, YOrg, 16, Mode, MBY > 0, MBX > 0);
    Cost := SSEBlock(Work, YOrg, SY, PY * YStride + PX, YStride, 16);
    if Cost < BestCost then
    begin
      BestCost := Cost;
      Best := Mode;
    end;
  end;
  M.YMode := Best;
  PredictBlock(Work, YOrg, 16, Best, MBY > 0, MBX > 0);
  for I := 0 to 15 do
  begin
    Org := YOrg + (I shr 2) * 4 * BPS + (I and 3) * 4;
    for Y := 0 to 3 do
      for X := 0 to 3 do
        S[Y * 4 + X] := SY[(PY + (I shr 2) * 4 + Y) * YStride + PX + (I and 3) * 4 + X] -
          Work[Org + Y * BPS + X];
    FDCT(S, C);
    DC[I] := Round(C[0]);
    for K := 1 to 15 do
    begin
      J := Quantize(C[Zigzag[K]], Q.YAc, 0.38);
      M.Levels[I * 16 + K] := J;
      Dq[I * 16 + Zigzag[K]] := SmallInt(J * Q.YAc);
    end;
  end;
  (* Y2: forward WHT of the DC terms, X = (Hm^T D Hm) / 2 *)
  begin
    for I := 0 to 3 do
      for J := 0 to 3 do
      begin
        Cost := 0;
        for K := 0 to 3 do
          for B := 0 to 3 do
            Cost := Cost + Int64(DC[K * 4 + B]) * HSign(K, I) * HSign(B, J);
        C[I * 4 + J] := Cost * 0.5;
      end;
  end;
  for K := 0 to 15 do
  begin
    if K = 0 then J := Quantize(C[Zigzag[K]], Q.Y2Dc, 0.5)
    else J := Quantize(C[Zigzag[K]], Q.Y2Ac, 0.4);
    M.Levels[384 + K] := J;
    if K = 0 then Dq[384 + Zigzag[K]] := SmallInt(J * Q.Y2Dc)
    else Dq[384 + Zigzag[K]] := SmallInt(J * Q.Y2Ac);
  end;
  InverseWHT(Dq);
  for I := 0 to 15 do
    AddResidual(Dq, I, Work, YOrg + (I shr 2) * 4 * BPS + (I and 3) * 4);
  for Y := 0 to 15 do
    Move(Work[YOrg + Y * BPS], RY[(PY + Y) * YStride + PX], 16);

  (* ---- chroma ---- *)
  PX := MBX * 8;
  PY := MBY * 8;
  CW := UVStride;
  Borders(RU, UOrg, CW, PX, PY, 8);
  Borders(RV, VOrg, CW, PX, PY, 8);
  Best := DC_PRED;
  BestCost := High(Int64);
  for Mode := DC_PRED to TM_PRED do
  begin
    PredictBlock(Work, UOrg, 8, Mode, MBY > 0, MBX > 0);
    PredictBlock(Work, VOrg, 8, Mode, MBY > 0, MBX > 0);
    Cost := SSEBlock(Work, UOrg, SU, PY * CW + PX, CW, 8) + SSEBlock(Work, VOrg, SV, PY * CW + PX, CW, 8);
    if Cost < BestCost then
    begin
      BestCost := Cost;
      Best := Mode;
    end;
  end;
  M.UVMode := Best;
  for Ch := 0 to 1 do
  begin
    if Ch = 0 then
    begin
      Org := UOrg; Src := SU; Plane := RU;
    end
    else
    begin
      Org := VOrg; Src := SV; Plane := RV;
    end;
    PredictBlock(Work, Org, 8, Best, MBY > 0, MBX > 0);
    for I := 0 to 3 do
    begin
      B := 16 + Ch * 4 + I;
      for Y := 0 to 3 do
        for X := 0 to 3 do
          S[Y * 4 + X] := Src[(PY + (I shr 1) * 4 + Y) * CW + PX + (I and 1) * 4 + X] -
            Work[Org + ((I shr 1) * 4 + Y) * BPS + (I and 1) * 4 + X];
      FDCT(S, C);
      for K := 0 to 15 do
      begin
        if K = 0 then J := Quantize(C[0], Q.UVDc, 0.5)
        else J := Quantize(C[Zigzag[K]], Q.UVAc, 0.38);
        M.Levels[B * 16 + K] := J;
        if K = 0 then Dq[B * 16] := SmallInt(J * Q.UVDc)
        else Dq[B * 16 + Zigzag[K]] := SmallInt(J * Q.UVAc);
      end;
      AddResidual(Dq, B, Work, Org + (I shr 1) * 4 * BPS + (I and 1) * 4);
    end;
    for Y := 0 to 7 do
      Move(Work[Org + Y * BPS], Plane[(PY + Y) * CW + PX], 8);
  end;
  Any := False;
  for I := 0 to High(M.Levels) do
    if M.Levels[I] <> 0 then
    begin
      Any := True;
      Break;
    end;
  M.Skip := not Any;
end;

procedure TVP8Encoder.PutBit(var E: TBoolEnc; P, Bit: Integer);
begin
  if Counting then Inc(Stats[P, Bit])
  else BEPut(E, Probs[P], Bit);
end;

function TVP8Encoder.PutCoeffs(var E: TBoolEnc; const M: TMBEnc; Blk, T, Ctx, First: Integer): Integer;
var
  N, Last, P, V, Cat, Extra, I, Base: Integer;
begin
  Base := Blk * 16;
  Last := -1;
  for N := 15 downto First do
    if M.Levels[Base + N] <> 0 then
    begin
      Last := N;
      Break;
    end;
  N := First;
  P := ((T * 8 + CoeffBands[N]) * 3 + Ctx) * 11;
  if Last < 0 then
  begin
    PutBit(E, P, 0);
    Exit(0);
  end;
  while N < 16 do
  begin
    if N > Last then
    begin
      PutBit(E, P, 0);
      Break;
    end;
    PutBit(E, P, 1);
    while M.Levels[Base + N] = 0 do
    begin
      PutBit(E, P + 1, 0);
      Inc(N);
      P := ((T * 8 + CoeffBands[N]) * 3) * 11;
    end;
    PutBit(E, P + 1, 1);
    V := Abs(M.Levels[Base + N]);
    if V = 1 then
    begin
      PutBit(E, P + 2, 0);
      Ctx := 1;
    end
    else
    begin
      PutBit(E, P + 2, 1);
      if V <= 4 then
      begin
        PutBit(E, P + 3, 0);
        if V = 2 then PutBit(E, P + 4, 0)
        else
        begin
          PutBit(E, P + 4, 1);
          PutBit(E, P + 5, V - 3);
        end;
      end
      else if V <= 10 then
      begin
        PutBit(E, P + 3, 1);
        PutBit(E, P + 6, 0);
        if V <= 6 then
        begin
          PutBit(E, P + 7, 0);
          if not Counting then BEPut(E, 159, V - 5);
        end
        else
        begin
          PutBit(E, P + 7, 1);
          if not Counting then
          begin
            BEPut(E, 165, (V - 7) shr 1);
            BEPut(E, 145, (V - 7) and 1);
          end;
        end;
      end
      else
      begin
        PutBit(E, P + 3, 1);
        PutBit(E, P + 6, 1);
        if V < 19 then Cat := 0
        else if V < 35 then Cat := 1
        else if V < 67 then Cat := 2
        else Cat := 3;
        PutBit(E, P + 8, Cat shr 1);
        PutBit(E, P + 9 + (Cat shr 1), Cat and 1);
        Extra := V - (3 + (8 shl Cat));
        if not Counting then
          case Cat of
            0: for I := 2 downto 0 do BEPut(E, PCat3[2 - I], (Extra shr I) and 1);
            1: for I := 3 downto 0 do BEPut(E, PCat4[3 - I], (Extra shr I) and 1);
            2: for I := 4 downto 0 do BEPut(E, PCat5[4 - I], (Extra shr I) and 1);
          else
            for I := 10 downto 0 do BEPut(E, PCat6[10 - I], (Extra shr I) and 1);
          end;
      end;
      Ctx := 2;
    end;
    if not Counting then BEPut(E, 128, Ord(M.Levels[Base + N] < 0));
    Inc(N);
    if N < 16 then P := ((T * 8 + CoeffBands[N]) * 3 + Ctx) * 11;
  end;
  Result := 1;
end;

procedure TVP8Encoder.PutResiduals(var E: TBoolEnc; MBX: Integer; const M: TMBEnc);
var
  X, Y, C, L, TB: Integer;
begin
  TB := MBX * 9;
  L := PutCoeffs(E, M, 24, 1, NzTop[TB + 8] + NzLeft[8], 0);
  NzTop[TB + 8] := L;
  NzLeft[8] := L;
  for Y := 0 to 3 do
  begin
    L := NzLeft[Y];
    for X := 0 to 3 do
    begin
      L := PutCoeffs(E, M, Y * 4 + X, 0, L + NzTop[TB + X], 1);
      NzTop[TB + X] := L;
    end;
    NzLeft[Y] := L;
  end;
  for C := 0 to 1 do
    for Y := 0 to 1 do
    begin
      L := NzLeft[4 + C * 2 + Y];
      for X := 0 to 1 do
      begin
        L := PutCoeffs(E, M, 16 + C * 4 + Y * 2 + X, 2, L + NzTop[TB + 4 + C * 2 + X], 0);
        NzTop[TB + 4 + C * 2 + X] := L;
      end;
      NzLeft[4 + C * 2 + Y] := L;
    end;
end;

procedure TVP8Encoder.WriteTokens(var E: TBoolEnc);
var
  MBX, MBY: Integer;
begin
  SetLength(NzTop, MBW * 9);
  FillChar(NzTop[0], MBW * 9, 0);
  for MBY := 0 to MBH - 1 do
  begin
    FillChar(NzLeft, SizeOf(NzLeft), 0);
    for MBX := 0 to MBW - 1 do
      if MBs[MBY * MBW + MBX].Skip then
      begin
        FillChar(NzTop[MBX * 9], 9, 0);
        FillChar(NzLeft, 9, 0);
      end
      else
        PutResiduals(E, MBX, MBs[MBY * MBW + MBX]);
  end;
end;

function BranchCost(C0, C1, P: Integer): Double;
begin
  Result := 0;
  if C0 > 0 then Result := Result - C0 * Log2(P / 256);
  if C1 > 0 then Result := Result - C1 * Log2((256 - P) / 256);
end;

function TVP8Encoder.Build: TBytes;
var
  E0, E1: TBoolEnc;
  I, NSkip, SkipP, Tag, P0Size, NewP, C0, C1: Integer;
  Upd: array[0..1055] of Boolean;
  Dummy: TBoolEnc;
  Gain: Double;
begin
  Result := nil;
  (* token statistics -> probability updates *)
  Move(DefaultCoeffProbs[0], Probs[0], 1056);
  FillChar(Stats, SizeOf(Stats), 0);
  Counting := True;
  FillChar(Dummy, SizeOf(Dummy), 0);
  WriteTokens(Dummy);
  Counting := False;
  for I := 0 to 1055 do
  begin
    Upd[I] := False;
    C0 := Stats[I, 0];
    C1 := Stats[I, 1];
    if C0 + C1 = 0 then Continue;
    NewP := EnsureRange(Round(256 * C0 / (C0 + C1)), 1, 255);
    Gain := BranchCost(C0, C1, DefaultCoeffProbs[I]) - BranchCost(C0, C1, NewP) -
      8 - (-Log2((256 - CoeffUpdateProbs[I]) / 256) + Log2(CoeffUpdateProbs[I] / 256));
    if Gain > 0 then
    begin
      Upd[I] := True;
      Probs[I] := NewP;
    end;
  end;
  NSkip := 0;
  for I := 0 to High(MBs) do
    if MBs[I].Skip then Inc(NSkip);
  SkipP := EnsureRange(Round(256 * (Length(MBs) - NSkip) / Length(MBs)), 1, 254);

  BEInit(E0);
  BEPut(E0, 128, 0); (* colour space *)
  BEPut(E0, 128, 0); (* clamping type *)
  BEPut(E0, 128, 0); (* no segmentation *)
  BEPut(E0, 128, 0); (* normal loop filter *)
  BELit(E0, FilterLvl, 6);
  BELit(E0, 0, 3);   (* sharpness *)
  BEPut(E0, 128, 0); (* no lf deltas *)
  BELit(E0, 0, 2);   (* one token partition *)
  BELit(E0, QIndex, 7);
  for I := 1 to 5 do BEPut(E0, 128, 0); (* no quantiser deltas *)
  BEPut(E0, 128, 0); (* refresh entropy probs *)
  for I := 0 to 1055 do
  begin
    BEPut(E0, CoeffUpdateProbs[I], Ord(Upd[I]));
    if Upd[I] then BELit(E0, Probs[I], 8);
  end;
  BEPut(E0, 128, 1); (* skip flags are coded *)
  BELit(E0, SkipP, 8);
  for I := 0 to High(MBs) do
  begin
    BEPut(E0, SkipP, Ord(MBs[I].Skip));
    TreeWrite(E0, KfYModeTree, KfYModeProbs, MBs[I].YMode);
    TreeWrite(E0, UVModeTree, KfUVModeProbs, MBs[I].UVMode);
  end;
  BEFlush(E0);
  BEInit(E1);
  WriteTokens(E1);
  BEFlush(E1);

  P0Size := E0.Len;
  if P0Size >= 1 shl 19 then raise EImgFormat.Create('WebP: image too large for the lossy encoder');
  SetLength(Result, 10 + E0.Len + E1.Len);
  Tag := (1 shl 4) or (P0Size shl 5); (* key frame, version 0, shown *)
  Result[0] := Tag and $FF;
  Result[1] := (Tag shr 8) and $FF;
  Result[2] := (Tag shr 16) and $FF;
  Result[3] := $9D;
  Result[4] := $01;
  Result[5] := $2A;
  Result[6] := W and $FF;
  Result[7] := (W shr 8) and $3F;
  Result[8] := H and $FF;
  Result[9] := (H shr 8) and $3F;
  Move(E0.Buf[0], Result[10], E0.Len);
  Move(E1.Buf[0], Result[10 + E0.Len], E1.Len);
end;

function VP8Encode(R: TRaster; Quality: Integer): TBytes;
var
  E: TVP8Encoder;
  MBX, MBY, QI: Integer;
begin
  if (R.Width < 1) or (R.Height < 1) or (R.Width > 16383) or (R.Height > 16383) then
    raise EImgFormat.Create('WebP: image size not supported by the lossy encoder (max 16383)');
  Result := nil;
  Quality := EnsureRange(Quality, 0, 100);
  E := TVP8Encoder.Create;
  try
    E.LoadSource(R);
    (* quality 100 -> index 0 (finest), quality 0 -> 127 *)
    QI := Round(Power((100 - Quality) / 100, 1.25) * 127);
    E.QIndex := EnsureRange(QI, 0, 127);
    E.Q.YAc := AcQLookup[E.QIndex];
    E.Q.YDc := DcQLookup[E.QIndex];
    E.Q.Y2Dc := DcQLookup[E.QIndex] * 2;
    E.Q.Y2Ac := Max(8, (AcQLookup[E.QIndex] * 155) div 100);
    E.Q.UVDc := DcQLookup[Min(E.QIndex, 117)];
    E.Q.UVAc := AcQLookup[E.QIndex];
    E.FilterLvl := EnsureRange(Round(E.QIndex * 0.35), 0, 63);
    SetLength(E.MBs, E.MBW * E.MBH);
    for MBY := 0 to E.MBH - 1 do
      for MBX := 0 to E.MBW - 1 do
        E.EncodeMB(MBX, MBY, E.MBs[MBY * E.MBW + MBX]);
    Result := E.Build;
  finally
    E.Free;
  end;
end;


procedure InitTables;
var
  I, S: Integer;
begin
  for I := 0 to 255 do
  begin
    S := 0;
    if I > 0 then
      while (I shl S) < 128 do Inc(S);
    NormShift[I] := S;
  end;
end;

initialization
  InitTables;
end.
