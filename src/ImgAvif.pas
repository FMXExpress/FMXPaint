unit ImgAvif;

(*
  FMXPaint - AVIF file format (.avif), plus HEIC/HEIF recognition.

  AVIF = AV1 coded still images stored as items of a HEIF (ISOBMFF)
  container. The container is handled by ImgHeif, the AV1 bitstream by
  ImgAv1Dec (decoder) and ImgAv1Enc (encoder). Everything is native
  Object Pascal: no libavif, no dav1d, no DLLs.

  Loading (LoadAvif)
  - Brands avif / avis / mif1 / miaf (any ISOBMFF file whose primary item
    is an AV1 image or a grid of AV1 images is accepted).
  - Primary item: 'av01', or 'grid' of 'av01' tiles (ImageGrid, tiles in
    row-major order through 'dimg'; the composition is done on the YUV
    planes, like libavif, so chroma upsampling crosses tile borders).
  - Alpha: the auxiliary item that references the primary item with
    'auxl' and carries auxC 'urn:mpeg:mpegB:cicp:systems:auxiliary:alpha'
    (or the HEVC URN 'urn:mpeg:hevc:2015:auxid:1'); it may be a grid too.
    Limited-range alpha (allowed by AVIF 1.0.0) is expanded to full range
    with libavif's integer formula. 'prem' (color item -> alpha item)
    means premultiplied colour: it is un-premultiplied in floating point
    during the YUV->RGB step, as libavif does.
  - ispe: a coded image larger than its ispe is cropped to it, a smaller
    one is rejected. pixi is not required.
  - Transformative properties of the primary item are applied in the
    order MIAF prescribes: clap (clean aperture crop), then irot
    (angle * 90 degrees anti-clockwise), then imir (axis 0: top and bottom
    exchanged, axis 1: left and right exchanged). A clap that does not
    describe an integer crop inside the image is ignored.
  - Image sequences ('avis') without a primary still item: the first
    sample of the first AV1 colour track (and of its 'auxl' alpha track)
    is decoded (moov/trak/stbl: stsd, stsz, stco/co64, stsc).
  - Colour: a 'colr' nclx property overrides the AV1 sequence header
    (ISOBMFF 12.1.5.1); ICC profiles are read but not applied.
  - HEIC / HEIF files whose image items are HEVC ('hvc1' / 'hev1') raise
    EImgFormat('HEIC images use HEVC compression, which FMXPaint cannot
    decode yet.'). Item decoding goes through RegisterHeifItemDecoder
    (one decoder per item type), so an HEVC (or other) decoder can be
    plugged in later without touching the container code.

  YUV -> RGB (AvifYuvToRaster)
  - Follows libavif's built-in (non-libyuv) conversion
    (avifImageYUVAnyToRGBAnySlow, libavif 1.0.x) in 32-bit float:
    Y' = (Y - biasY) / rangeY, Cb/Cr = (C - biasUV) / rangeUV with
    limited range bias 16 << (d-8), range 219 << (d-8) (Y) and
    224 << (d-8) (UV), full range bias 0 / 2^(d-1), range 2^d - 1;
    R = Y + 2(1-Kr)Cr, B = Y + 2(1-Kb)Cb,
    G = Y - 2(Kr(1-Kr)Cr + Kb(1-Kb)Cb)/Kg; clamp to [0,1];
    8-bit = trunc(0.5 + v * 255). One rounding step for 8/10/12-bit input.
  - Matrix coefficients: 0 identity (GBR), 1 BT.709, 4 FCC, 5/6 BT.601,
    7 SMPTE 240, 8 YCgCo, 9 BT.2020 NCL, 12 chroma-derived NCL (from the
    colour primaries). 2 (unspecified) and anything libavif cannot
    represent are treated as BT.601, as libavif does (MIAF default); 10
    (BT.2020 CL) is approximated with the BT.2020 NCL matrix.
  - Chroma upsampling (4:2:0 / 4:2:2): libavif's "bilinear" filter, the
    one libavif uses when built without libyuv and with
    AVIF_CHROMA_UPSAMPLING_BEST_QUALITY: every luma pixel takes the
    nearest chroma sample (weight 9/16), the horizontally and vertically
    adjacent ones on its side (3/16 each) and the diagonal one (1/16),
    with edge replication; 4:2:2 uses 3/4, 1/4 horizontally. This assumes
    chroma centred between luma samples (chroma_sample_position is not
    used, again like libavif). avifdec with libyuv may differ by a level
    or two because libyuv uses fixed-point arithmetic. Set AvifUpsampling
    := auNearest for nearest-neighbour.
  - Monochrome (4:0:0): R = G = B = Y'.
  - Transfer characteristics are not applied (no tone mapping): PQ
    (TC 16) and HLG (TC 18) HDR images are shown with their coded values,
    i.e. too dark / flat; the CICP values are kept in LastAvifInfo.

  Saving (SaveAvif)
  - The document is flattened (or a single plain object is taken as is),
    converted to 8-bit YUV and AV1-encoded by Av1EncodeStill.
    Quality < 100: BT.601 (MC 6) full range, 4:2:0 (or 4:4:4 when
    Chroma444), primaries BT.709 / sRGB transfer (CICP 1/13/6).
    Quality = 100: 4:4:4 with the identity matrix (CICP 1/13/0, full
    range) and lossless AV1: mathematically lossless.
  - When any pixel is not opaque, alpha is a separate monochrome AV1 item
    (always lossless, the libavif default) linked with 'auxl' + auxC.
  - Container: ftyp avif (avif, mif1, miaf), meta (hdlr pict, pitm, iloc,
    iinf, iref, iprp with ispe, pixi, av1C (essential), colr nclx, auxC),
    mdat.

  16 bits per channel (hibit)
  - LoadAvifDoc16 (the registered loader) opens 10/12-bit images as 16-bit
    documents: AvifYuvToRaster16 uses the same Single maths as
    AvifYuvToRaster with a 16-bit result. 8-bit images, and LoadAvif /
    LoadAvifRaster, are unchanged.
  - SaveAvif writes a 16-bit document at AvifSaveBitDepth (10 or 12) bits
    through AvifRaster16ToYuv (integer fixed point, 8.24), unless
    AvifSaveBitDepth = 8. Lossless (quality 100) stores 4:4:4 identity
    samples round(v * (2^d - 1) / 65535), so 10/12-bit data that came from
    an AVIF comes back exactly.

  Registered with ImgFile as '.avif' (load + save). '.heic/.heif' are NOT
  registered here (the app decodes HEVC with the OS codec and forwards
  AV1-coded HEIF files to the '.avif' loader). An HEVC-coded file opened
  through this loader raises EImgFormat(HeicUnsupportedMsg).

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
(* Single arithmetic must round to single precision after every operation,
   as FPC and libavif do, so that every build decodes the same pixels.
   Delphi Win64 otherwise keeps Single intermediates in double; Delphi
   Win32 (x87) is switched to single precision while converting, see
   BeginSingleFloat. *)
{$IFNDEF FPC}{$IF Defined(CPUX64)}{$EXCESSPRECISION OFF}{$IFEND}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgFile, ImgAv1Image, ImgHeif, ImgAv1Dec,
  ImgAv1Enc, ImgHiBit;

const
  HeicUnsupportedMsg = 'HEIC images use HEVC compression, which FMXPaint cannot decode yet.';

type
  TAvifCicp = record
    Primaries, Transfer, Matrix: Integer;
    FullRange: Boolean;
  end;

  TAvifUpsampling = (auBilinear, auNearest);

  (* Decodes one coded image item. Data = the item payload; Config = the
     payload of its codec configuration property (av1C, hvcC, ...), empty
     if there is none. Must raise EImgFormat on bad data. *)
  THeifItemDecodeProc = procedure(const Data, Config: TBytes; out Img: TAv1Image);

  (* What the last LoadAvif call found (informational) *)
  TAvifLoadInfo = record
    Width, Height: Integer;       (* after clap/irot/imir *)
    CodedWidth, CodedHeight: Integer;
    BitDepth: Integer;
    Mono: Boolean;
    SubX, SubY: Integer;
    Cicp: TAvifCicp;
    HasIcc: Boolean;
    Icc: TBytes;
    HasAlpha, AlphaPremultiplied: Boolean;
    IsGrid, FromTrack: Boolean;
    Rotation, Mirror: Integer;    (* irot angle, imir axis; -1 = none *)
    HasClap: Boolean;
  end;

  (* A coded AV1 image ready to be stored *)
  TAvifCodedImage = record
    Width, Height: Integer;
    Obus: TBytes;                 (* sequence header + frame OBUs *)
    Info: TAv1StreamInfo;         (* for av1C *)
    Cicp: TAvifCicp;              (* written as colr nclx (colour item only) *)
  end;

var
  AvifUpsampling: TAvifUpsampling = auBilinear;
  (* used by the registered save callback *)
  AvifSaveQuality: Integer = 85;
  AvifSaveSpeed: Integer = 6;
  AvifSave444: Boolean = False;
  LastAvifInfo: TAvifLoadInfo;
  (* colour management: when set, saved files carry it as a colr 'prof'
     property next to the nclx one (ImgIccIO sets it around a save) *)
  AvifSaveIccProfile: TBytes;
  (* hibit: bits per sample SaveAvif uses for a 16-bit document: 10 or 12,
     or 8 to save it like an 8-bit one *)
  AvifSaveBitDepth: Integer = 10;

function IsAvifHeader(const Header: TBytes): Boolean;
function IsHeifHeader(const Header: TBytes): Boolean;
function LoadAvif(S: TStream): TImgDocument;
function LoadAvifFromBytes(const Data: TBytes): TImgDocument;
function LoadAvifRaster(S: TStream): TRaster;
(* Quality 0..100 (100 = lossless), Speed 0 (slowest) .. 10 (fastest) *)
procedure SaveAvif(Doc: TImgDocument; S: TStream; Quality, Speed: Integer; Chroma444: Boolean);
procedure SaveAvifRaster(R: TRaster; S: TStream; Quality, Speed: Integer; Chroma444: Boolean);
(* registry callback *)
procedure SaveAvifDefault(Doc: TImgDocument; S: TStream);

(* ---- hibit: 16 bits per channel ---- *)
(* a 10/12-bit image opens as a 16-bit document, an 8-bit one as LoadAvif *)
function LoadAvifDoc16(S: TStream): TImgDocument;
function LoadAvifDoc16FromBytes(const Data: TBytes): TImgDocument;
(* 16-bit result of the same conversion as AvifYuvToRaster *)
procedure AvifYuvToRaster16(const Img: TAv1Image; const Cicp: TAvifCicp; HasAlpha: Boolean;
  const Alpha: TAv1Image; AlphaPremultiplied: Boolean; R: TRaster16);
(* BitDepth 8, 10 or 12 *)
procedure AvifRaster16ToYuv(R: TRaster16; Matrix: Integer; FullRange: Boolean; SubX, SubY,
  BitDepth: Integer; out Img: TAv1Image);
procedure AvifRaster16AlphaToImage(R: TRaster16; BitDepth: Integer; out Img: TAv1Image);
procedure SaveAvifRaster16(R: TRaster16; S: TStream; Quality, Speed: Integer; Chroma444: Boolean;
  BitDepth: Integer);
(* same as LoadAvif (any HEIF whose images are AV1); not registered *)
function LoadHeif(S: TStream): TImgDocument;

(* codec plug-in point *)
procedure RegisterHeifItemDecoder(ItemType: Cardinal; Proc: THeifItemDecodeProc);
function FindHeifItemDecoder(ItemType: Cardinal): THeifItemDecodeProc;
procedure DecodeAv1Item(const Data, Config: TBytes; out Img: TAv1Image);

(* building blocks (also used by the tests) *)
procedure AvifYuvToRaster(const Img: TAv1Image; const Cicp: TAvifCicp; HasAlpha: Boolean;
  const Alpha: TAv1Image; AlphaPremultiplied: Boolean; R: TRaster);
(* Matrix: CICP matrix coefficients (0 = identity); SubX/SubY 0/1 *)
procedure AvifRasterToYuv(R: TRaster; Matrix: Integer; FullRange: Boolean; SubX, SubY: Integer;
  out Img: TAv1Image);
procedure AvifRasterAlphaToImage(R: TRaster; out Img: TAv1Image);
procedure AvifLimitedToFullAlpha(var Img: TAv1Image);
procedure AvifCropImage(var Img: TAv1Image; W, H: Integer);
function AvifBuildAv1C(const Info: TAv1StreamInfo): TBytes;
function AvifParseAv1C(const Payload: TBytes; out Info: TAv1StreamInfo): Boolean;
(* the sequence header OBU inside an OBU stream (empty if none) *)
function AvifFindSequenceHeaderObu(const Obus: TBytes): TBytes;
(* writes the AVIF container around already coded images *)
function AvifAssemble(const Color: TAvifCodedImage; HasAlpha: Boolean;
  const Alpha: TAvifCodedImage; AlphaPremultiplied: Boolean): TBytes;
(* Kr/Kb for a matrix (and primaries for MC 12); False for identity / YCgCo *)
function AvifMatrixKrKb(Matrix, Primaries: Integer; out Kr, Kb: Single): Boolean;

implementation

type
  TSingleArray = array of Single;
  TIntArray = array of Integer;

  TDecoderReg = record
    ItemType: Cardinal;
    Proc: THeifItemDecodeProc;
  end;

var
  GDecoders: array of TDecoderReg;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create('AVIF: ' + Msg);
end;

(* ====================================================================== *)
(* decoder registry                                                       *)
(* ====================================================================== *)

procedure RegisterHeifItemDecoder(ItemType: Cardinal; Proc: THeifItemDecodeProc);
var
  I: Integer;
begin
  for I := 0 to High(GDecoders) do
    if GDecoders[I].ItemType = ItemType then
    begin
      GDecoders[I].Proc := Proc;
      Exit;
    end;
  I := Length(GDecoders);
  SetLength(GDecoders, I + 1);
  GDecoders[I].ItemType := ItemType;
  GDecoders[I].Proc := Proc;
end;

function FindHeifItemDecoder(ItemType: Cardinal): THeifItemDecodeProc;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to High(GDecoders) do
    if GDecoders[I].ItemType = ItemType then
      Result := GDecoders[I].Proc;
end;

(* ====================================================================== *)
(* OBU helpers                                                            *)
(* ====================================================================== *)

(* walks the OBUs of D; returns the offset/length of the first OBU of type
   ObuType (whole OBU incl. header), False if none or malformed *)
function FindObu(const D: TBytes; ObuType: Integer; out Ofs, Len: Integer): Boolean;
var
  P, Q, Hdr, Shift: Integer;
  B: Byte;
  Size: Int64;
  Ext, HasSize: Boolean;
begin
  Result := False;
  Ofs := 0;
  Len := 0;
  P := 0;
  while P < Length(D) do
  begin
    Hdr := D[P];
    if (Hdr and $80) <> 0 then Exit;
    Ext := (Hdr and 4) <> 0;
    HasSize := (Hdr and 2) <> 0;
    Q := P + 1;
    if Ext then Inc(Q);
    if Q > Length(D) then Exit;
    if HasSize then
    begin
      Size := 0;
      Shift := 0;
      repeat
        if (Q >= Length(D)) or (Shift > 49) then Exit;
        B := D[Q];
        Inc(Q);
        Size := Size or (Int64(B and $7F) shl Shift);
        Inc(Shift, 7);
      until (B and $80) = 0;
    end
    else
      Size := Length(D) - Q;
    if Size > Length(D) - Q then Exit;
    if ((Hdr shr 3) and 15) = ObuType then
    begin
      Ofs := P;
      Len := Q + Integer(Size) - P;
      Exit(True);
    end;
    P := Q + Integer(Size);
  end;
end;

function AvifFindSequenceHeaderObu(const Obus: TBytes): TBytes;
var
  O, L: Integer;
begin
  Result := nil;
  if FindObu(Obus, 1, O, L) then
  begin
    SetLength(Result, L);
    Move(Obus[O], Result[0], L);
  end;
end;

procedure DecodeAv1Item(const Data, Config: TBytes; out Img: TAv1Image);
var
  O, L: Integer;
  D: TBytes;
begin
  D := Data;
  (* configOBUs carry the sequence header when the item itself has none *)
  if (Length(Config) > 4) and not FindObu(Data, 1, O, L) then
  begin
    SetLength(D, Length(Config) - 4 + Length(Data));
    Move(Config[4], D[0], Length(Config) - 4);
    if Length(Data) > 0 then Move(Data[0], D[Length(Config) - 4], Length(Data));
  end;
  if Length(D) = 0 then Fail('empty AV1 item');
  Av1DecodeStill(D, 0, Length(D), Img);
end;

(* ====================================================================== *)
(* av1C                                                                   *)
(* ====================================================================== *)

function AvifBuildAv1C(const Info: TAv1StreamInfo): TBytes;
var
  B: Integer;
begin
  SetLength(Result, 4 + Length(Info.SeqHeaderObu));
  Result[0] := $81; (* marker 1, version 1 *)
  Result[1] := ((Info.SeqProfile and 7) shl 5) or (Info.SeqLevelIdx and 31);
  B := (Info.SeqTier and 1) shl 7;
  if Info.BitDepth > 8 then B := B or $40;
  if Info.BitDepth = 12 then B := B or $20;
  if Info.Mono then B := B or $10;
  B := B or ((Info.SubX and 1) shl 3) or ((Info.SubY and 1) shl 2) or (Info.ChromaSamplePosition and 3);
  Result[2] := B;
  Result[3] := 0; (* no initial_presentation_delay *)
  if Length(Info.SeqHeaderObu) > 0 then
    Move(Info.SeqHeaderObu[0], Result[4], Length(Info.SeqHeaderObu));
end;

function AvifParseAv1C(const Payload: TBytes; out Info: TAv1StreamInfo): Boolean;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.SeqHeaderObu := nil;
  Result := (Length(Payload) >= 4) and ((Payload[0] and $80) <> 0);
  if not Result then Exit;
  Info.SeqProfile := Payload[1] shr 5;
  Info.SeqLevelIdx := Payload[1] and 31;
  Info.SeqTier := Payload[2] shr 7;
  if (Payload[2] and $40) <> 0 then
  begin
    if (Payload[2] and $20) <> 0 then Info.BitDepth := 12 else Info.BitDepth := 10;
  end
  else
    Info.BitDepth := 8;
  Info.Mono := (Payload[2] and $10) <> 0;
  Info.SubX := (Payload[2] shr 3) and 1;
  Info.SubY := (Payload[2] shr 2) and 1;
  Info.ChromaSamplePosition := Payload[2] and 3;
  SetLength(Info.SeqHeaderObu, Length(Payload) - 4);
  if Length(Payload) > 4 then Move(Payload[4], Info.SeqHeaderObu[0], Length(Payload) - 4);
end;

(* ====================================================================== *)
(* colour                                                                 *)
(* ====================================================================== *)

(* CICP colour primaries: rx, ry, gx, gy, bx, by, wx, wy *)
procedure PrimariesXY(CP: Integer; out V: array of Single);
const
  P709: array[0..7] of Single = (0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290);
  P470M: array[0..7] of Single = (0.67, 0.33, 0.21, 0.71, 0.14, 0.08, 0.310, 0.316);
  P470BG: array[0..7] of Single = (0.64, 0.33, 0.29, 0.60, 0.15, 0.06, 0.3127, 0.3290);
  P601: array[0..7] of Single = (0.630, 0.340, 0.310, 0.595, 0.155, 0.070, 0.3127, 0.3290);
  PFilm: array[0..7] of Single = (0.681, 0.319, 0.243, 0.692, 0.145, 0.049, 0.310, 0.316);
  P2020: array[0..7] of Single = (0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290);
  PXYZ: array[0..7] of Single = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.3333, 0.3333);
  P431: array[0..7] of Single = (0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.314, 0.351);
  P432: array[0..7] of Single = (0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.3127, 0.3290);
  PEbu: array[0..7] of Single = (0.630, 0.340, 0.295, 0.605, 0.155, 0.077, 0.3127, 0.3290);
var
  I: Integer;
begin
  for I := 0 to 7 do
    case CP of
      4: V[I] := P470M[I];
      5: V[I] := P470BG[I];
      6, 7: V[I] := P601[I];
      8: V[I] := PFilm[I];
      9: V[I] := P2020[I];
      10: V[I] := PXYZ[I];
      11: V[I] := P431[I];
      12: V[I] := P432[I];
      22: V[I] := PEbu[I];
    else
      V[I] := P709[I];
    end;
end;

{$IF not Defined(FPC) and Defined(CPUX86)}
  {$DEFINE AVIF_X87}
{$IFEND}

type
  {$WARN SYMBOL_PLATFORM OFF}
  TAvifFpuState = {$IFDEF AVIF_X87}TFPUPrecisionMode{$ELSE}Integer{$ENDIF};
  {$WARN SYMBOL_PLATFORM ON}

function BeginSingleFloat: TAvifFpuState;
begin
  {$IFDEF AVIF_X87}
  {$WARN SYMBOL_PLATFORM OFF}
  Result := SetPrecisionMode(pmSingle);
  {$WARN SYMBOL_PLATFORM ON}
  {$ELSE}
  Result := 0;
  {$ENDIF}
end;

procedure EndSingleFloat(S: TAvifFpuState);
begin
  {$IFDEF AVIF_X87}
  {$WARN SYMBOL_PLATFORM OFF}
  SetPrecisionMode(S);
  {$WARN SYMBOL_PLATFORM ON}
  {$ENDIF}
end;

function AvifMatrixKrKbImpl(Matrix, Primaries: Integer; out Kr, Kb: Single): Boolean; forward;

function AvifMatrixKrKb(Matrix, Primaries: Integer; out Kr, Kb: Single): Boolean;
var
  S: TAvifFpuState;
begin
  S := BeginSingleFloat;
  try
    Result := AvifMatrixKrKbImpl(Matrix, Primaries, Kr, Kb);
  finally
    EndSingleFloat(S);
  end;
end;

function AvifMatrixKrKbImpl(Matrix, Primaries: Integer; out Kr, Kb: Single): Boolean;
var
  P: array[0..7] of Single;
  rX, rY, gX, gY, bX, bY, wX, wY, rZ, gZ, bZ, wZ, Den: Single;
begin
  Result := True;
  Kr := 0.299;
  Kb := 0.114;
  case Matrix of
    0, 8: Result := False;
    1: begin Kr := 0.2126; Kb := 0.0722; end;
    4: begin Kr := 0.30; Kb := 0.11; end;
    7: begin Kr := 0.212; Kb := 0.087; end;
    9, 10: begin Kr := 0.2627; Kb := 0.0593; end;
    12:
      begin
        PrimariesXY(Primaries, P);
        rX := P[0]; rY := P[1]; gX := P[2]; gY := P[3];
        bX := P[4]; bY := P[5]; wX := P[6]; wY := P[7];
        rZ := 1 - (rX + rY);
        gZ := 1 - (gX + gY);
        bZ := 1 - (bX + bY);
        wZ := 1 - (wX + wY);
        Den := wY * (rX * (gY * bZ - bY * gZ) + gX * (bY * rZ - rY * bZ) + bX * (rY * gZ - gY * rZ));
        if Den <> 0 then
        begin
          Kr := (rY * (wX * (gY * bZ - bY * gZ) + wY * (bX * gZ - gX * bZ) + wZ * (gX * bY - bX * gY))) / Den;
          Kb := (bY * (wX * (rY * gZ - gY * rZ) + wY * (gX * rZ - rX * gZ) + wZ * (rX * gY - gX * rY))) / Den;
        end;
      end;
  (* 2 unspecified, 5, 6 BT.601 and everything else: BT.601 (libavif) *)
  end;
end;

procedure AvifLimitedToFullAlpha(var Img: TAv1Image);
var
  I, V, Lo, Hi, Full: Integer;
begin
  Lo := 16 shl (Img.BitDepth - 8);
  Hi := 235 shl (Img.BitDepth - 8);
  Full := (1 shl Img.BitDepth) - 1;
  with Img.Planes[0] do
    for I := 0 to High(Data) do
    begin
      V := Data[I];
      V := ((V - Lo) * Full + (Hi - Lo) div 2) div (Hi - Lo);
      if V < 0 then V := 0;
      if V > Full then V := Full;
      Data[I] := V;
    end;
end;

function RoundF(V: Single): Integer;
begin
  if V >= 0 then Result := Trunc(V + 0.5) else Result := -Trunc(-V + 0.5);
end;

procedure AvifYuvToRasterImpl(const Img: TAv1Image; const Cicp: TAvifCicp; HasAlpha: Boolean;
  const Alpha: TAv1Image; AlphaPremultiplied: Boolean; R: TRaster); forward;

procedure AvifYuvToRaster(const Img: TAv1Image; const Cicp: TAvifCicp; HasAlpha: Boolean;
  const Alpha: TAv1Image; AlphaPremultiplied: Boolean; R: TRaster);
var
  S: TAvifFpuState;
begin
  S := BeginSingleFloat;
  try
    AvifYuvToRasterImpl(Img, Cicp, HasAlpha, Alpha, AlphaPremultiplied, R);
  finally
    EndSingleFloat(S);
  end;
end;

procedure AvifYuvToRasterImpl(const Img: TAv1Image; const Cicp: TAvifCicp; HasAlpha: Boolean;
  const Alpha: TAv1Image; AlphaPremultiplied: Boolean; R: TRaster);
const
  W9: Single = 0.5625;
  W3: Single = 0.1875;
  W1: Single = 0.0625;
  W34: Single = 0.75;
  W14: Single = 0.25;
  Half: Single = 0.5;
  F255: Single = 255.0;
  FOne: Single = 1.0;
  FTwo: Single = 2.0;
var
  W, H, MaxCh, AMax, I, J, Mode, Cp, YRow, URow, VRow, AdjRow, ARow, V: Integer;
  TabY, TabUV: TSingleArray;
  ColIdx, ColAdj: TIntArray;
  BiasY, RangeY, BiasUV, RangeUV, Kr, Kb, Kg, CoefR, CoefB, KRR, KBB, AMaxF: Single;
  Yf, Cb, Cr, Rf, Gf, Bf, Af, T: Single;
  HasColor, Bilinear, Sub, FloatUnmul: Boolean;
  UP, VP, YP, AP: TAv1Samples;
  UStride, VStride, CW, CH, U0, U1, U2, U3, V0, V1, V2, V3, Ci, Ca: Integer;
  Px: PPixel;
begin
  W := Img.Width;
  H := Img.Height;
  if (W <= 0) or (H <= 0) then Fail('empty image');
  if (Img.BitDepth < 8) or (Img.BitDepth > 16) then Fail('unsupported bit depth');
  if (Img.Planes[0].Width < W) or (Img.Planes[0].Height < H) or
    (Int64(Img.Planes[0].Stride) * (H - 1) + W > Length(Img.Planes[0].Data)) then
    Fail('bad luma plane');
  HasColor := not Img.Mono;
  Sub := HasColor and ((Img.SubX <> 0) or (Img.SubY <> 0));
  if HasColor then
  begin
    CW := (W + Img.SubX) shr Img.SubX;
    CH := (H + Img.SubY) shr Img.SubY;
    for I := 1 to 2 do
      if (Img.Planes[I].Width < CW) or (Img.Planes[I].Height < CH) or
        (Int64(Img.Planes[I].Stride) * (CH - 1) + CW > Length(Img.Planes[I].Data)) then
        Fail('bad chroma plane');
  end;
  if HasAlpha then
    if (Alpha.Planes[0].Width < W) or (Alpha.Planes[0].Height < H) or
      (Int64(Alpha.Planes[0].Stride) * (H - 1) + W > Length(Alpha.Planes[0].Data)) or
      (Alpha.BitDepth < 8) or (Alpha.BitDepth > 16) then
      Fail('bad alpha plane');

  R.SetSize(W, H);
  MaxCh := (1 shl Img.BitDepth) - 1;
  if Cicp.FullRange then
  begin
    BiasY := 0;
    RangeY := MaxCh;
    RangeUV := MaxCh;
  end
  else
  begin
    BiasY := 16 shl (Img.BitDepth - 8);
    RangeY := 219 shl (Img.BitDepth - 8);
    RangeUV := 224 shl (Img.BitDepth - 8);
  end;
  BiasUV := 1 shl (Img.BitDepth - 1);
  (* 0 = coefficients, 1 = identity (GBR), 2 = YCgCo *)
  Mode := 0;
  if Cicp.Matrix = 0 then Mode := 1
  else if Cicp.Matrix = 8 then Mode := 2;
  if not AvifMatrixKrKb(Cicp.Matrix, Cicp.Primaries, Kr, Kb) then
  begin
    Kr := 0;
    Kb := 0;
  end;
  Kg := FOne - Kr - Kb;
  CoefR := FTwo * (FOne - Kr);
  CoefB := FTwo * (FOne - Kb);
  KRR := Kr * (FOne - Kr);
  KBB := Kb * (FOne - Kb);

  SetLength(TabY, MaxCh + 1);
  SetLength(TabUV, MaxCh + 1);
  for Cp := 0 to MaxCh do
  begin
    T := Cp;
    TabY[Cp] := (T - BiasY) / RangeY;
    if Mode = 1 then
      TabUV[Cp] := TabY[Cp]
    else
      TabUV[Cp] := (T - BiasUV) / RangeUV;
  end;

  Bilinear := AvifUpsampling = auBilinear;
  (* libavif un-premultiplies in float inside its slow (bilinear) path,
     and otherwise as an 8-bit post step after the conversion: c =
     round(c * 255 / a). (libavif hands that post step to libyuv's
     fixed-point ARGBUnattenuate when libyuv is present, which differs by
     up to 2 levels; we keep the exactly rounded formula.) *)
  FloatUnmul := HasAlpha and AlphaPremultiplied and Sub and Bilinear;
  SetLength(ColIdx, W);
  SetLength(ColAdj, W);
  for I := 0 to W - 1 do
  begin
    if HasColor then ColIdx[I] := I shr Img.SubX else ColIdx[I] := 0;
    if (not HasColor) or (Img.SubX = 0) or (I = 0) or ((I = W - 1) and Odd(I)) then
      ColAdj[I] := 0
    else if Odd(I) then
      ColAdj[I] := 1
    else
      ColAdj[I] := -1;
  end;

  YP := Img.Planes[0].Data;
  if HasColor then
  begin
    UP := Img.Planes[1].Data;
    VP := Img.Planes[2].Data;
    UStride := Img.Planes[1].Stride;
    VStride := Img.Planes[2].Stride;
  end
  else
  begin
    UP := nil;
    VP := nil;
    UStride := 0;
    VStride := 0;
  end;
  if HasAlpha then
  begin
    AP := Alpha.Planes[0].Data;
    AMax := (1 shl Alpha.BitDepth) - 1;
  end
  else
  begin
    AP := nil;
    AMax := 255;
  end;
  AMaxF := AMax;

  Cb := 0;
  Cr := 0;
  for J := 0 to H - 1 do
  begin
    YRow := J * Img.Planes[0].Stride;
    URow := 0;
    VRow := 0;
    AdjRow := 0;
    if HasColor then
    begin
      URow := (J shr Img.SubY) * UStride;
      VRow := (J shr Img.SubY) * VStride;
      if (Img.SubY = 0) or (J = 0) or ((J = H - 1) and Odd(J)) then
        AdjRow := 0
      else if Odd(J) then
        AdjRow := 1
      else
        AdjRow := -1;
    end;
    if HasAlpha then ARow := J * Alpha.Planes[0].Stride else ARow := 0;
    Px := R.PixelPtr(0, J);
    for I := 0 to W - 1 do
    begin
      V := YP[YRow + I];
      if V > MaxCh then V := MaxCh;
      Yf := TabY[V];
      if HasColor then
      begin
        Ci := ColIdx[I];
        if not Sub then
        begin
          U0 := UP[URow + Ci];
          V0 := VP[VRow + Ci];
          if U0 > MaxCh then U0 := MaxCh;
          if V0 > MaxCh then V0 := MaxCh;
          Cb := TabUV[U0];
          Cr := TabUV[V0];
        end
        else
        begin
          Ca := Ci + ColAdj[I];
          U0 := UP[URow + Ci];
          V0 := VP[VRow + Ci];
          if U0 > MaxCh then U0 := MaxCh;
          if V0 > MaxCh then V0 := MaxCh;
          if not Bilinear then
          begin
            Cb := TabUV[U0];
            Cr := TabUV[V0];
          end
          else if Img.SubY = 0 then
          begin
            (* 4:2:2: same row twice -> 3/4, 1/4 *)
            U1 := UP[URow + Ca];
            V1 := VP[VRow + Ca];
            if U1 > MaxCh then U1 := MaxCh;
            if V1 > MaxCh then V1 := MaxCh;
            Cb := (TabUV[U0] * W9) + (TabUV[U1] * W3) + (TabUV[U0] * W3) + (TabUV[U1] * W1);
            Cr := (TabUV[V0] * W9) + (TabUV[V1] * W3) + (TabUV[V0] * W3) + (TabUV[V1] * W1);
          end
          else
          begin
            U1 := UP[URow + Ca];
            V1 := VP[VRow + Ca];
            U2 := UP[URow + AdjRow * UStride + Ci];
            V2 := VP[VRow + AdjRow * VStride + Ci];
            U3 := UP[URow + AdjRow * UStride + Ca];
            V3 := VP[VRow + AdjRow * VStride + Ca];
            if U1 > MaxCh then U1 := MaxCh;
            if V1 > MaxCh then V1 := MaxCh;
            if U2 > MaxCh then U2 := MaxCh;
            if V2 > MaxCh then V2 := MaxCh;
            if U3 > MaxCh then U3 := MaxCh;
            if V3 > MaxCh then V3 := MaxCh;
            Cb := (TabUV[U0] * W9) + (TabUV[U1] * W3) + (TabUV[U2] * W3) + (TabUV[U3] * W1);
            Cr := (TabUV[V0] * W9) + (TabUV[V1] * W3) + (TabUV[V2] * W3) + (TabUV[V3] * W1);
          end;
        end;
        case Mode of
          1:
            begin
              Gf := Yf;
              Bf := Cb;
              Rf := Cr;
            end;
          2:
            begin
              T := Yf - Cb;
              Gf := Yf + Cb;
              Bf := T - Cr;
              Rf := T + Cr;
            end;
        else
          begin
            Rf := Yf + CoefR * Cr;
            Bf := Yf + CoefB * Cb;
            T := (KRR * Cr) + (KBB * Cb);
            Gf := Yf - ((FTwo * T) / Kg);
          end;
        end;
      end
      else
      begin
        Rf := Yf;
        Gf := Yf;
        Bf := Yf;
      end;
      if Rf < 0 then Rf := 0 else if Rf > FOne then Rf := FOne;
      if Gf < 0 then Gf := 0 else if Gf > FOne then Gf := FOne;
      if Bf < 0 then Bf := 0 else if Bf > FOne then Bf := FOne;
      if HasAlpha then
      begin
        V := AP[ARow + I];
        if V > AMax then V := AMax;
        if FloatUnmul then
        begin
          Af := V / AMaxF;
          if Af = 0 then
          begin
            Rf := 0;
            Gf := 0;
            Bf := 0;
          end
          else if Af < FOne then
          begin
            Rf := Rf / Af;
            Gf := Gf / Af;
            Bf := Bf / Af;
            if Rf > FOne then Rf := FOne;
            if Gf > FOne then Gf := FOne;
            if Bf > FOne then Bf := FOne;
          end;
        end;
        if AMax = 255 then
          Px^.A := V
        else
        begin
          T := V / AMaxF;
          T := Half + (T * F255);
          Px^.A := Trunc(T);
        end;
      end
      else
        Px^.A := 255;
      T := Half + (Rf * F255);
      Px^.R := Trunc(T);
      T := Half + (Gf * F255);
      Px^.G := Trunc(T);
      T := Half + (Bf * F255);
      Px^.B := Trunc(T);
      Inc(Px);
    end;
  end;
  if HasAlpha and AlphaPremultiplied and not FloatUnmul then
    for J := 0 to H - 1 do
    begin
      Px := R.PixelPtr(0, J);
      for I := 0 to W - 1 do
      begin
        if Px^.A = 0 then
        begin
          Px^.R := 0;
          Px^.G := 0;
          Px^.B := 0;
        end
        else if Px^.A <> 255 then
        begin
          Af := Px^.A;
          Px^.R := Min(255, RoundF((Px^.R * F255) / Af));
          Px^.G := Min(255, RoundF((Px^.G * F255) / Af));
          Px^.B := Min(255, RoundF((Px^.B * F255) / Af));
        end;
        Inc(Px);
      end;
    end;
end;

(* ---- hibit: the same conversion with 16-bit output ----
   Identical maths (Single, libavif's formulas and upsampling); the result
   is trunc(0.5 + v * 65535) instead of trunc(0.5 + v * 255); premultiplied
   colour is un-premultiplied like libavif at 16 bits (in the float
   conversion for subsampled bilinear input, else afterwards on the
   16-bit samples). *)
procedure AvifYuvToRaster16Impl(const Img: TAv1Image; const Cicp: TAvifCicp; HasAlpha: Boolean;
  const Alpha: TAv1Image; AlphaPremultiplied: Boolean; R: TRaster16);
const
  W9: Single = 0.5625;
  W3: Single = 0.1875;
  W1: Single = 0.0625;
  W34: Single = 0.75;
  W14: Single = 0.25;
  Half: Single = 0.5;
  F65535: Single = 65535.0;
  FOne: Single = 1.0;
  FTwo: Single = 2.0;
var
  W, H, MaxCh, AMax, I, J, Mode, Cp, YRow, URow, VRow, AdjRow, ARow, V: Integer;
  TabY, TabUV: TSingleArray;
  ColIdx, ColAdj: TIntArray;
  BiasY, RangeY, BiasUV, RangeUV, Kr, Kb, Kg, CoefR, CoefB, KRR, KBB, AMaxF: Single;
  Yf, Cb, Cr, Rf, Gf, Bf, Af, T: Single;
  HasColor, Bilinear, Sub, FloatUnmul: Boolean;
  UP, VP, YP, AP: TAv1Samples;
  UStride, VStride, CW, CH, U0, U1, U2, U3, V0, V1, V2, V3, Ci, Ca: Integer;
  Px: PPixel16;
begin
  W := Img.Width;
  H := Img.Height;
  if (W <= 0) or (H <= 0) then Fail('empty image');
  if (Img.BitDepth < 8) or (Img.BitDepth > 16) then Fail('unsupported bit depth');
  if (Img.Planes[0].Width < W) or (Img.Planes[0].Height < H) or
    (Int64(Img.Planes[0].Stride) * (H - 1) + W > Length(Img.Planes[0].Data)) then
    Fail('bad luma plane');
  HasColor := not Img.Mono;
  Sub := HasColor and ((Img.SubX <> 0) or (Img.SubY <> 0));
  if HasColor then
  begin
    CW := (W + Img.SubX) shr Img.SubX;
    CH := (H + Img.SubY) shr Img.SubY;
    for I := 1 to 2 do
      if (Img.Planes[I].Width < CW) or (Img.Planes[I].Height < CH) or
        (Int64(Img.Planes[I].Stride) * (CH - 1) + CW > Length(Img.Planes[I].Data)) then
        Fail('bad chroma plane');
  end;
  if HasAlpha then
    if (Alpha.Planes[0].Width < W) or (Alpha.Planes[0].Height < H) or
      (Int64(Alpha.Planes[0].Stride) * (H - 1) + W > Length(Alpha.Planes[0].Data)) or
      (Alpha.BitDepth < 8) or (Alpha.BitDepth > 16) then
      Fail('bad alpha plane');

  R.SetSize(W, H);
  MaxCh := (1 shl Img.BitDepth) - 1;
  if Cicp.FullRange then
  begin
    BiasY := 0;
    RangeY := MaxCh;
    RangeUV := MaxCh;
  end
  else
  begin
    BiasY := 16 shl (Img.BitDepth - 8);
    RangeY := 219 shl (Img.BitDepth - 8);
    RangeUV := 224 shl (Img.BitDepth - 8);
  end;
  BiasUV := 1 shl (Img.BitDepth - 1);
  (* 0 = coefficients, 1 = identity (GBR), 2 = YCgCo *)
  Mode := 0;
  if Cicp.Matrix = 0 then Mode := 1
  else if Cicp.Matrix = 8 then Mode := 2;
  if not AvifMatrixKrKb(Cicp.Matrix, Cicp.Primaries, Kr, Kb) then
  begin
    Kr := 0;
    Kb := 0;
  end;
  Kg := FOne - Kr - Kb;
  CoefR := FTwo * (FOne - Kr);
  CoefB := FTwo * (FOne - Kb);
  KRR := Kr * (FOne - Kr);
  KBB := Kb * (FOne - Kb);

  SetLength(TabY, MaxCh + 1);
  SetLength(TabUV, MaxCh + 1);
  for Cp := 0 to MaxCh do
  begin
    T := Cp;
    TabY[Cp] := (T - BiasY) / RangeY;
    if Mode = 1 then
      TabUV[Cp] := TabY[Cp]
    else
      TabUV[Cp] := (T - BiasUV) / RangeUV;
  end;

  Bilinear := AvifUpsampling = auBilinear;
  (* libavif un-premultiplies in float inside its slow (bilinear) path,
     and otherwise as an 8-bit post step after the conversion: c =
     round(c * 255 / a). (libavif hands that post step to libyuv's
     fixed-point ARGBUnattenuate when libyuv is present, which differs by
     up to 2 levels; we keep the exactly rounded formula.) *)
  FloatUnmul := HasAlpha and AlphaPremultiplied and Sub and Bilinear;
  SetLength(ColIdx, W);
  SetLength(ColAdj, W);
  for I := 0 to W - 1 do
  begin
    if HasColor then ColIdx[I] := I shr Img.SubX else ColIdx[I] := 0;
    if (not HasColor) or (Img.SubX = 0) or (I = 0) or ((I = W - 1) and Odd(I)) then
      ColAdj[I] := 0
    else if Odd(I) then
      ColAdj[I] := 1
    else
      ColAdj[I] := -1;
  end;

  YP := Img.Planes[0].Data;
  if HasColor then
  begin
    UP := Img.Planes[1].Data;
    VP := Img.Planes[2].Data;
    UStride := Img.Planes[1].Stride;
    VStride := Img.Planes[2].Stride;
  end
  else
  begin
    UP := nil;
    VP := nil;
    UStride := 0;
    VStride := 0;
  end;
  if HasAlpha then
  begin
    AP := Alpha.Planes[0].Data;
    AMax := (1 shl Alpha.BitDepth) - 1;
  end
  else
  begin
    AP := nil;
    AMax := 255;
  end;
  AMaxF := AMax;

  Cb := 0;
  Cr := 0;
  for J := 0 to H - 1 do
  begin
    YRow := J * Img.Planes[0].Stride;
    URow := 0;
    VRow := 0;
    AdjRow := 0;
    if HasColor then
    begin
      URow := (J shr Img.SubY) * UStride;
      VRow := (J shr Img.SubY) * VStride;
      if (Img.SubY = 0) or (J = 0) or ((J = H - 1) and Odd(J)) then
        AdjRow := 0
      else if Odd(J) then
        AdjRow := 1
      else
        AdjRow := -1;
    end;
    if HasAlpha then ARow := J * Alpha.Planes[0].Stride else ARow := 0;
    Px := R.PixelPtr(0, J);
    for I := 0 to W - 1 do
    begin
      V := YP[YRow + I];
      if V > MaxCh then V := MaxCh;
      Yf := TabY[V];
      if HasColor then
      begin
        Ci := ColIdx[I];
        if not Sub then
        begin
          U0 := UP[URow + Ci];
          V0 := VP[VRow + Ci];
          if U0 > MaxCh then U0 := MaxCh;
          if V0 > MaxCh then V0 := MaxCh;
          Cb := TabUV[U0];
          Cr := TabUV[V0];
        end
        else
        begin
          Ca := Ci + ColAdj[I];
          U0 := UP[URow + Ci];
          V0 := VP[VRow + Ci];
          if U0 > MaxCh then U0 := MaxCh;
          if V0 > MaxCh then V0 := MaxCh;
          if not Bilinear then
          begin
            Cb := TabUV[U0];
            Cr := TabUV[V0];
          end
          else if Img.SubY = 0 then
          begin
            (* 4:2:2: same row twice -> 3/4, 1/4 *)
            U1 := UP[URow + Ca];
            V1 := VP[VRow + Ca];
            if U1 > MaxCh then U1 := MaxCh;
            if V1 > MaxCh then V1 := MaxCh;
            Cb := (TabUV[U0] * W9) + (TabUV[U1] * W3) + (TabUV[U0] * W3) + (TabUV[U1] * W1);
            Cr := (TabUV[V0] * W9) + (TabUV[V1] * W3) + (TabUV[V0] * W3) + (TabUV[V1] * W1);
          end
          else
          begin
            U1 := UP[URow + Ca];
            V1 := VP[VRow + Ca];
            U2 := UP[URow + AdjRow * UStride + Ci];
            V2 := VP[VRow + AdjRow * VStride + Ci];
            U3 := UP[URow + AdjRow * UStride + Ca];
            V3 := VP[VRow + AdjRow * VStride + Ca];
            if U1 > MaxCh then U1 := MaxCh;
            if V1 > MaxCh then V1 := MaxCh;
            if U2 > MaxCh then U2 := MaxCh;
            if V2 > MaxCh then V2 := MaxCh;
            if U3 > MaxCh then U3 := MaxCh;
            if V3 > MaxCh then V3 := MaxCh;
            Cb := (TabUV[U0] * W9) + (TabUV[U1] * W3) + (TabUV[U2] * W3) + (TabUV[U3] * W1);
            Cr := (TabUV[V0] * W9) + (TabUV[V1] * W3) + (TabUV[V2] * W3) + (TabUV[V3] * W1);
          end;
        end;
        case Mode of
          1:
            begin
              Gf := Yf;
              Bf := Cb;
              Rf := Cr;
            end;
          2:
            begin
              T := Yf - Cb;
              Gf := Yf + Cb;
              Bf := T - Cr;
              Rf := T + Cr;
            end;
        else
          begin
            Rf := Yf + CoefR * Cr;
            Bf := Yf + CoefB * Cb;
            T := (KRR * Cr) + (KBB * Cb);
            Gf := Yf - ((FTwo * T) / Kg);
          end;
        end;
      end
      else
      begin
        Rf := Yf;
        Gf := Yf;
        Bf := Yf;
      end;
      if Rf < 0 then Rf := 0 else if Rf > FOne then Rf := FOne;
      if Gf < 0 then Gf := 0 else if Gf > FOne then Gf := FOne;
      if Bf < 0 then Bf := 0 else if Bf > FOne then Bf := FOne;
      if HasAlpha then
      begin
        V := AP[ARow + I];
        if V > AMax then V := AMax;
        if FloatUnmul then
        begin
          Af := V / AMaxF;
          if Af = 0 then
          begin
            Rf := 0;
            Gf := 0;
            Bf := 0;
          end
          else if Af < FOne then
          begin
            Rf := Rf / Af;
            Gf := Gf / Af;
            Bf := Bf / Af;
            if Rf > FOne then Rf := FOne;
            if Gf > FOne then Gf := FOne;
            if Bf > FOne then Bf := FOne;
          end;
        end;
        T := V / AMaxF;
        T := Half + (T * F65535);
        Px^.A := Trunc(T);
      end
      else
        Px^.A := 65535;
      T := Half + (Rf * F65535);
      Px^.R := Trunc(T);
      T := Half + (Gf * F65535);
      Px^.G := Trunc(T);
      T := Half + (Bf * F65535);
      Px^.B := Trunc(T);
      Inc(Px);
    end;
  end;
  if HasAlpha and AlphaPremultiplied and not FloatUnmul then
    for J := 0 to H - 1 do
    begin
      Px := R.PixelPtr(0, J);
      for I := 0 to W - 1 do
      begin
        if Px^.A = 0 then
        begin
          Px^.R := 0;
          Px^.G := 0;
          Px^.B := 0;
        end
        else if Px^.A <> 65535 then
        begin
          Af := Px^.A;
          T := Px^.R;
          T := T * F65535;
          Px^.R := Min(65535, RoundF(T / Af));
          T := Px^.G;
          T := T * F65535;
          Px^.G := Min(65535, RoundF(T / Af));
          T := Px^.B;
          T := T * F65535;
          Px^.B := Min(65535, RoundF(T / Af));
        end;
        Inc(Px);
      end;
    end;
end;

procedure AvifYuvToRaster16(const Img: TAv1Image; const Cicp: TAvifCicp; HasAlpha: Boolean;
  const Alpha: TAv1Image; AlphaPremultiplied: Boolean; R: TRaster16);
var
  S: TAvifFpuState;
begin
  S := BeginSingleFloat;
  try
    AvifYuvToRaster16Impl(Img, Cicp, HasAlpha, Alpha, AlphaPremultiplied, R);
  finally
    EndSingleFloat(S);
  end;
end;

(* hibit: 16-bit RGB -> YUV of BitDepth bits in 8.24 fixed point (the same
   scheme as AvifRasterToYuv, with more fraction bits for 16-bit input) *)
procedure AvifRaster16ToYuv(R: TRaster16; Matrix: Integer; FullRange: Boolean; SubX, SubY,
  BitDepth: Integer; out Img: TAv1Image);
const
  ONE = 16777216;
var
  W, H, I, J, BI, BJ, BW, BH, N, MaxCh, Mode, BiasY, BiasC: Integer;
  Kr, Kb: Single;
  KrD, KbD, KgD, RY, RC: Double;
  CY, CU, CV: array[0..2] of Int64;
  SU, SV: Int64;
  P: TPixel16;
  YP, UP, VP: TAv1Samples;

  function Fx(V: Double): Int64;
  begin
    if V >= 0 then Fx := Trunc(V * ONE + 0.5) else Fx := -Trunc(-V * ONE + 0.5);
  end;

  function Clip(X: Int64): Integer;
  begin
    if X < 0 then X := 0;
    if X > MaxCh then X := MaxCh;
    Clip := X;
  end;

  function RoundDiv(V: Int64; D: Int64): Int64;
  var
    T: Int64;
  begin
    T := 2 * V + D;
    if T >= 0 then RoundDiv := T div (2 * D)
    else RoundDiv := -((-T + 2 * D - 1) div (2 * D));
  end;

  procedure SetC(var C: array of Int64; Wr, Wg, Wb, Range: Double);
  begin
    C[0] := Fx(Wr * Range / 65535);
    C[1] := Fx(Wg * Range / 65535);
    C[2] := Fx(Wb * Range / 65535);
  end;

  function Scale(V: Integer): Integer;
  begin
    Scale := (Int64(V) * MaxCh + 32767) div 65535;
  end;

begin
  if (BitDepth <> 8) and (BitDepth <> 10) and (BitDepth <> 12) then Fail('unsupported bit depth');
  W := R.Width;
  H := R.Height;
  if Matrix = 0 then
  begin
    SubX := 0;
    SubY := 0;
  end;
  Av1InitImage(Img, W, H, BitDepth, False, SubX, SubY);
  Img.ColorPrimaries := 1;
  Img.TransferCharacteristics := 13;
  Img.MatrixCoefficients := Matrix;
  Img.FullRange := FullRange;
  Img.ChromaSamplePosition := 0;
  MaxCh := (1 shl BitDepth) - 1;
  if FullRange then
  begin
    BiasY := 0;
    RY := MaxCh;
    RC := MaxCh;
  end
  else
  begin
    BiasY := 16 shl (BitDepth - 8);
    RY := 219 shl (BitDepth - 8);
    RC := 224 shl (BitDepth - 8);
  end;
  BiasC := 1 shl (BitDepth - 1);
  Mode := 0;
  if Matrix = 0 then Mode := 1 else if Matrix = 8 then Mode := 2;
  if not AvifMatrixKrKb(Matrix, 1, Kr, Kb) then
  begin
    Kr := 0;
    Kb := 0;
  end;
  YP := Img.Planes[0].Data;
  UP := Img.Planes[1].Data;
  VP := Img.Planes[2].Data;
  if (Mode = 1) and FullRange then
  begin
    for J := 0 to H - 1 do
      for I := 0 to W - 1 do
      begin
        P := R.Data[J * W + I];
        YP[J * W + I] := Scale(P.G);
        UP[J * W + I] := Scale(P.B);
        VP[J * W + I] := Scale(P.R);
      end;
    Exit;
  end;
  case Mode of
    1:
      begin
        SetC(CY, 0, 1, 0, RY);
        SetC(CU, 0, 0, 1, RY);
        SetC(CV, 1, 0, 0, RY);
        BiasC := BiasY;
      end;
    2:
      begin
        SetC(CY, 0.25, 0.5, 0.25, RY);
        SetC(CU, -0.25, 0.5, -0.25, RC);
        SetC(CV, 0.5, 0, -0.5, RC);
      end;
  else
    begin
      KrD := Kr;
      KbD := Kb;
      KgD := 1 - KrD - KbD;
      SetC(CY, KrD, KgD, KbD, RY);
      if KbD < 1 then
        SetC(CU, -KrD / (2 * (1 - KbD)), -KgD / (2 * (1 - KbD)), 0.5, RC)
      else
        SetC(CU, 0, 0, 0, RC);
      if KrD < 1 then
        SetC(CV, 0.5, -KgD / (2 * (1 - KrD)), -KbD / (2 * (1 - KrD)), RC)
      else
        SetC(CV, 0, 0, 0, RC);
    end;
  end;
  J := 0;
  while J < H do
  begin
    BH := 1 + SubY;
    if J + BH > H then BH := H - J;
    I := 0;
    while I < W do
    begin
      BW := 1 + SubX;
      if I + BW > W then BW := W - I;
      SU := 0;
      SV := 0;
      N := 0;
      for BJ := 0 to BH - 1 do
        for BI := 0 to BW - 1 do
        begin
          P := R.Data[(J + BJ) * W + I + BI];
          YP[(J + BJ) * W + I + BI] :=
            Clip(RoundDiv(CY[0] * P.R + CY[1] * P.G + CY[2] * P.B, ONE) + BiasY);
          SU := SU + CU[0] * P.R + CU[1] * P.G + CU[2] * P.B;
          SV := SV + CV[0] * P.R + CV[1] * P.G + CV[2] * P.B;
          Inc(N);
        end;
      UP[(J shr SubY) * Img.Planes[1].Stride + (I shr SubX)] := Clip(RoundDiv(SU, Int64(N) * ONE) + BiasC);
      VP[(J shr SubY) * Img.Planes[2].Stride + (I shr SubX)] := Clip(RoundDiv(SV, Int64(N) * ONE) + BiasC);
      Inc(I, BW);
    end;
    Inc(J, BH);
  end;
end;

procedure AvifRaster16AlphaToImage(R: TRaster16; BitDepth: Integer; out Img: TAv1Image);
var
  I, MaxCh: Integer;
begin
  Av1InitImage(Img, R.Width, R.Height, BitDepth, True, 1, 1);
  Img.FullRange := True;
  Img.ColorPrimaries := 2;
  Img.TransferCharacteristics := 2;
  Img.MatrixCoefficients := 2;
  MaxCh := (1 shl BitDepth) - 1;
  for I := 0 to R.Width * R.Height - 1 do
    Img.Planes[0].Data[I] := (Int64(R.Data[I].A) * MaxCh + 32767) div 65535;
end;

(* RGB -> YUV in 16.16 fixed point, so every compiler (FPC, Delphi Win32
   x87, Delphi Win64 SSE) produces the same samples and therefore the same
   AVIF bytes. The coefficients are the usual float ones scaled once; each
   sample is rounded half up after the bias is added. Chroma of a subsampled
   block is the rounded mean of the per-pixel chroma values. *)
procedure AvifRasterToYuv(R: TRaster; Matrix: Integer; FullRange: Boolean; SubX, SubY: Integer;
  out Img: TAv1Image);
const
  ONE = 65536;
var
  W, H, I, J, BI, BJ, BW, BH, N, MaxCh, Mode, BiasY, BiasC: Integer;
  Kr, Kb: Single;
  KrD, KbD, KgD, RY, RC: Double;
  CY, CU, CV: array[0..2] of Integer;  (* weights of R, G, B *)
  SU, SV: Int64;
  P: TPixel;
  YP, UP, VP: TAv1Samples;

  function Fx(V: Double): Integer;
  begin
    if V >= 0 then Fx := Trunc(V * ONE + 0.5) else Fx := -Trunc(-V * ONE + 0.5);
  end;

  function Clip(X: Integer): Integer;
  begin
    if X < 0 then X := 0;
    if X > MaxCh then X := MaxCh;
    Clip := X;
  end;

  (* floor(V / D + 1/2) for D > 0 *)
  function RoundDiv(V: Int64; D: Int64): Integer;
  var
    T: Int64;
  begin
    T := 2 * V + D;
    if T >= 0 then RoundDiv := Integer(T div (2 * D))
    else RoundDiv := Integer(-((-T + 2 * D - 1) div (2 * D)));
  end;

  procedure SetC(var C: array of Integer; Wr, Wg, Wb, Range: Double);
  begin
    C[0] := Fx(Wr * Range / 255);
    C[1] := Fx(Wg * Range / 255);
    C[2] := Fx(Wb * Range / 255);
  end;

begin
  W := R.Width;
  H := R.Height;
  if Matrix = 0 then
  begin
    SubX := 0;
    SubY := 0;
  end;
  Av1InitImage(Img, W, H, 8, False, SubX, SubY);
  Img.ColorPrimaries := 1;
  Img.TransferCharacteristics := 13;
  Img.MatrixCoefficients := Matrix;
  Img.FullRange := FullRange;
  Img.ChromaSamplePosition := 0;
  MaxCh := 255;
  if FullRange then
  begin
    BiasY := 0;
    RY := 255;
    RC := 255;
  end
  else
  begin
    BiasY := 16;
    RY := 219;
    RC := 224;
  end;
  BiasC := 128;
  Mode := 0;
  if Matrix = 0 then Mode := 1 else if Matrix = 8 then Mode := 2;
  if not AvifMatrixKrKb(Matrix, 1, Kr, Kb) then
  begin
    Kr := 0;
    Kb := 0;
  end;
  YP := Img.Planes[0].Data;
  UP := Img.Planes[1].Data;
  VP := Img.Planes[2].Data;
  (* exact integer path for lossless identity *)
  if (Mode = 1) and FullRange then
  begin
    for J := 0 to H - 1 do
      for I := 0 to W - 1 do
      begin
        P := R.Data[J * W + I];
        YP[J * W + I] := P.G;
        UP[J * W + I] := P.B;
        VP[J * W + I] := P.R;
      end;
    Exit;
  end;
  case Mode of
    1:
      begin
        (* identity, limited range: every plane uses the luma range *)
        SetC(CY, 0, 1, 0, RY);
        SetC(CU, 0, 0, 1, RY);
        SetC(CV, 1, 0, 0, RY);
        BiasC := BiasY;
      end;
    2:
      begin
        SetC(CY, 0.25, 0.5, 0.25, RY);
        SetC(CU, -0.25, 0.5, -0.25, RC);
        SetC(CV, 0.5, 0, -0.5, RC);
      end;
  else
    begin
      KrD := Kr;
      KbD := Kb;
      KgD := 1 - KrD - KbD;
      SetC(CY, KrD, KgD, KbD, RY);
      if KbD < 1 then
        SetC(CU, -KrD / (2 * (1 - KbD)), -KgD / (2 * (1 - KbD)), 0.5, RC)
      else
        SetC(CU, 0, 0, 0, RC);
      if KrD < 1 then
        SetC(CV, 0.5, -KgD / (2 * (1 - KrD)), -KbD / (2 * (1 - KrD)), RC)
      else
        SetC(CV, 0, 0, 0, RC);
    end;
  end;
  J := 0;
  while J < H do
  begin
    BH := 1 + SubY;
    if J + BH > H then BH := H - J;
    I := 0;
    while I < W do
    begin
      BW := 1 + SubX;
      if I + BW > W then BW := W - I;
      SU := 0;
      SV := 0;
      N := 0;
      for BJ := 0 to BH - 1 do
        for BI := 0 to BW - 1 do
        begin
          P := R.Data[(J + BJ) * W + I + BI];
          YP[(J + BJ) * W + I + BI] :=
            Clip(RoundDiv(Int64(CY[0]) * P.R + Int64(CY[1]) * P.G + Int64(CY[2]) * P.B, ONE) + BiasY);
          SU := SU + Int64(CU[0]) * P.R + Int64(CU[1]) * P.G + Int64(CU[2]) * P.B;
          SV := SV + Int64(CV[0]) * P.R + Int64(CV[1]) * P.G + Int64(CV[2]) * P.B;
          Inc(N);
        end;
      UP[(J shr SubY) * Img.Planes[1].Stride + (I shr SubX)] := Clip(RoundDiv(SU, Int64(N) * ONE) + BiasC);
      VP[(J shr SubY) * Img.Planes[2].Stride + (I shr SubX)] := Clip(RoundDiv(SV, Int64(N) * ONE) + BiasC);
      Inc(I, BW);
    end;
    Inc(J, BH);
  end;
end;

procedure AvifRasterAlphaToImage(R: TRaster; out Img: TAv1Image);
var
  I: Integer;
begin
  Av1InitImage(Img, R.Width, R.Height, 8, True, 1, 1);
  Img.FullRange := True;
  Img.ColorPrimaries := 2;
  Img.TransferCharacteristics := 2;
  Img.MatrixCoefficients := 2;
  for I := 0 to R.Width * R.Height - 1 do
    Img.Planes[0].Data[I] := R.Data[I].A;
end;

(* ====================================================================== *)
(* item decoding                                                          *)
(* ====================================================================== *)

procedure CropPlane(var P: TAv1Plane; W, H: Integer);
var
  N: TAv1Plane;
  Y: Integer;
begin
  if (P.Width = W) and (P.Height = H) then Exit;
  Av1InitPlane(N, W, H);
  for Y := 0 to H - 1 do
    if W > 0 then Move(P.Data[Y * P.Stride], N.Data[Y * W], W * SizeOf(Word));
  P := N;
end;

procedure AvifCropImage(var Img: TAv1Image; W, H: Integer);
begin
  if (W > Img.Width) or (H > Img.Height) or (W <= 0) or (H <= 0) then Fail('bad crop');
  CropPlane(Img.Planes[0], W, H);
  if not Img.Mono then
  begin
    CropPlane(Img.Planes[1], (W + Img.SubX) shr Img.SubX, (H + Img.SubY) shr Img.SubY);
    CropPlane(Img.Planes[2], (W + Img.SubX) shr Img.SubX, (H + Img.SubY) shr Img.SubY);
  end;
  Img.Width := W;
  Img.Height := H;
end;

procedure CheckImage(const Img: TAv1Image);
var
  I, CW, CH: Integer;
begin
  if (Img.Width <= 0) or (Img.Height <= 0) then Fail('decoder returned an empty image');
  if not (Img.BitDepth in [8, 10, 12]) then Fail('decoder returned a bad bit depth');
  if (Img.SubX < 0) or (Img.SubX > 1) or (Img.SubY < 0) or (Img.SubY > 1) then
    Fail('decoder returned bad subsampling');
  for I := 0 to 2 do
  begin
    if (I > 0) and Img.Mono then Break;
    if I = 0 then
    begin
      CW := Img.Width;
      CH := Img.Height;
    end
    else
    begin
      CW := (Img.Width + Img.SubX) shr Img.SubX;
      CH := (Img.Height + Img.SubY) shr Img.SubY;
    end;
    if (Img.Planes[I].Width < CW) or (Img.Planes[I].Height < CH) or
      (Img.Planes[I].Stride < Img.Planes[I].Width) or
      (Int64(Img.Planes[I].Stride) * Img.Planes[I].Height > Length(Img.Planes[I].Data)) then
      Fail('decoder returned a bad plane');
  end;
end;

procedure DecodeImageItem(HF: THeifFile; Idx: Integer; AllowGrid: Boolean; out Img: TAv1Image;
  out IsGrid: Boolean); forward;

function IsHevcType(T: Cardinal): Boolean;
begin
  Result := (T = FCC_hvc1) or (T = FCC_hev1);
end;

procedure DecodeCodedItem(HF: THeifFile; Idx: Integer; out Img: TAv1Image);
var
  T: Cardinal;
  Proc: THeifItemDecodeProc;
  Cfg: TBytes;
  PI: Integer;
begin
  T := HF.Items[Idx].ItemType;
  Proc := FindHeifItemDecoder(T);
  if not Assigned(Proc) then
  begin
    if IsHevcType(T) then raise EImgFormat.Create(HeicUnsupportedMsg);
    Fail('unsupported image item type ''' + FourCCToStr(T) + '''');
  end;
  Cfg := nil;
  PI := HF.ItemProperty(Idx, FCC_av1C);
  if PI < 0 then PI := HF.ItemProperty(Idx, FCC_hvcC);
  if PI >= 0 then Cfg := HF.Properties[PI].Payload;
  Proc(HF.ItemData(Idx), Cfg, Img);
  CheckImage(Img);
end;

procedure ApplyIspe(HF: THeifFile; Idx: Integer; var Img: TAv1Image);
var
  PI: Integer;
  W, H: Cardinal;
begin
  PI := HF.ItemProperty(Idx, FCC_ispe);
  if PI < 0 then Exit;
  W := HF.Properties[PI].Width;
  H := HF.Properties[PI].Height;
  if (W = 0) or (H = 0) then Fail('ispe is empty');
  if (Int64(W) > Img.Width) or (Int64(H) > Img.Height) then
    Fail('coded image is smaller than its ispe');
  if (Integer(W) <> Img.Width) or (Integer(H) <> Img.Height) then
    AvifCropImage(Img, W, H);
end;

procedure CopyPlaneInto(const Src: TAv1Plane; var Dst: TAv1Plane; DX, DY: Integer);
var
  Y, W, H: Integer;
begin
  W := Src.Width;
  H := Src.Height;
  if DX + W > Dst.Width then W := Dst.Width - DX;
  if DY + H > Dst.Height then H := Dst.Height - DY;
  if (W <= 0) or (H <= 0) then Exit;
  for Y := 0 to H - 1 do
    Move(Src.Data[Y * Src.Stride], Dst.Data[(DY + Y) * Dst.Stride + DX], W * SizeOf(Word));
end;

procedure DecodeGrid(HF: THeifFile; Idx: Integer; out Img: TAv1Image);
var
  Rows, Cols, I, TI, TW, TH, Pl: Integer;
  OutW, OutH: Cardinal;
  Tiles: TCardinalArray;
  Tile: TAv1Image;
  G: Boolean;
begin
  if not HeifParseGrid(HF.ItemData(Idx), Rows, Cols, OutW, OutH) then Fail('bad grid item');
  if (OutW > 65536) or (OutH > 65536) or (Int64(OutW) * OutH > 268435456) then
    Fail('grid too large');
  Tiles := HF.RefsFrom(HF.Items[Idx].Id, FCC_dimg);
  if Length(Tiles) <> Rows * Cols then Fail('grid tile count mismatch');
  TW := 0;
  TH := 0;
  for I := 0 to High(Tiles) do
  begin
    TI := HF.FindItem(Tiles[I]);
    if TI < 0 then Fail('missing grid tile');
    DecodeImageItem(HF, TI, False, Tile, G);
    if I = 0 then
    begin
      TW := Tile.Width;
      TH := Tile.Height;
      if (Int64(TW) * Cols < OutW) or (Int64(TH) * Rows < OutH) or
        (Int64(TW) * (Cols - 1) >= OutW) or (Int64(TH) * (Rows - 1) >= OutH) then
        Fail('grid tiles do not cover the output size');
      if not Tile.Mono and (((Tile.SubX = 1) and Odd(TW) and (Cols > 1)) or
        ((Tile.SubY = 1) and Odd(TH) and (Rows > 1))) then
        Fail('grid tile size does not fit chroma subsampling');
      Av1InitImage(Img, OutW, OutH, Tile.BitDepth, Tile.Mono, Tile.SubX, Tile.SubY);
      Img.ColorPrimaries := Tile.ColorPrimaries;
      Img.TransferCharacteristics := Tile.TransferCharacteristics;
      Img.MatrixCoefficients := Tile.MatrixCoefficients;
      Img.FullRange := Tile.FullRange;
      Img.ChromaSamplePosition := Tile.ChromaSamplePosition;
    end
    else if (Tile.Width <> TW) or (Tile.Height <> TH) or (Tile.BitDepth <> Img.BitDepth) or
      (Tile.Mono <> Img.Mono) or (Tile.SubX <> Img.SubX) or (Tile.SubY <> Img.SubY) then
      Fail('grid tiles differ in size or format');
    CopyPlaneInto(Tile.Planes[0], Img.Planes[0], (I mod Cols) * TW, (I div Cols) * TH);
    if not Img.Mono then
      for Pl := 1 to 2 do
        CopyPlaneInto(Tile.Planes[Pl], Img.Planes[Pl], ((I mod Cols) * TW) shr Img.SubX,
          ((I div Cols) * TH) shr Img.SubY);
  end;
end;

procedure DecodeImageItem(HF: THeifFile; Idx: Integer; AllowGrid: Boolean; out Img: TAv1Image;
  out IsGrid: Boolean);
begin
  IsGrid := HF.Items[Idx].ItemType = FCC_grid;
  if IsGrid then
  begin
    if not AllowGrid then Fail('nested grid items are not supported');
    DecodeGrid(HF, Idx, Img);
  end
  else
    DecodeCodedItem(HF, Idx, Img);
  ApplyIspe(HF, Idx, Img);
end;

(* is any coded item of the grid (or the item itself) HEVC? *)
function ItemIsHevc(HF: THeifFile; Idx: Integer): Boolean;
var
  T: TCardinalArray;
  I, K: Integer;
begin
  Result := IsHevcType(HF.Items[Idx].ItemType);
  if HF.Items[Idx].ItemType = FCC_grid then
  begin
    T := HF.RefsFrom(HF.Items[Idx].Id, FCC_dimg);
    for I := 0 to High(T) do
    begin
      K := HF.FindItem(T[I]);
      if (K >= 0) and IsHevcType(HF.Items[K].ItemType) then Result := True;
    end;
  end;
end;

function IsAlphaAux(const AuxType: string): Boolean;
begin
  Result := (AuxType = AuxTypeAlphaAvif) or (AuxType = AuxTypeAlphaHevc);
end;

(* nearest-neighbour resize of a monochrome plane (alpha of another size) *)
procedure ScalePlane0(var Img: TAv1Image; W, H: Integer);
var
  N: TAv1Plane;
  X, Y, SX, SY: Integer;
begin
  Av1InitPlane(N, W, H);
  for Y := 0 to H - 1 do
  begin
    SY := Int64(Y) * Img.Height div H;
    for X := 0 to W - 1 do
    begin
      SX := Int64(X) * Img.Width div W;
      N.Data[Y * W + X] := Img.Planes[0].Data[SY * Img.Planes[0].Stride + SX];
    end;
  end;
  Img.Planes[0] := N;
  Img.Width := W;
  Img.Height := H;
end;

procedure ApplyTransforms(R: TRaster; const Props: THeifPropertyArray; var Info: TAvifLoadInfo;
  Hi: TRaster16 = nil);
var
  I, CX, CY, CW, CH: Integer;
  HasClap: Boolean;
  Clap, Irot, Imir: Integer;

  function ClapCrop(const P: THeifProperty; W, H: Integer; out X, Y, CW2, CH2: Integer): Boolean;
  var
    N, D: Int64;
  begin
    ClapCrop := False;
    X := 0;
    Y := 0;
    CW2 := 0;
    CH2 := 0;
    if (P.ClapWD <= 0) or (P.ClapHD <= 0) or (P.ClapHOffD <= 0) or (P.ClapVOffD <= 0) then Exit;
    if (P.ClapWN <= 0) or (P.ClapHN <= 0) then Exit;
    if (P.ClapWN mod P.ClapWD <> 0) or (P.ClapHN mod P.ClapHD <> 0) then Exit;
    CW2 := P.ClapWN div P.ClapWD;
    CH2 := P.ClapHN div P.ClapHD;
    (* left = horizOff + (W - cleanW) / 2 *)
    N := Int64(P.ClapHOffN) * 2 + Int64(W - CW2) * P.ClapHOffD;
    D := Int64(P.ClapHOffD) * 2;
    if (N < 0) or (N mod D <> 0) then Exit;
    X := N div D;
    N := Int64(P.ClapVOffN) * 2 + Int64(H - CH2) * P.ClapVOffD;
    D := Int64(P.ClapVOffD) * 2;
    if (N < 0) or (N mod D <> 0) then Exit;
    Y := N div D;
    if (Int64(X) + CW2 > W) or (Int64(Y) + CH2 > H) then Exit;
    ClapCrop := True;
  end;

begin
  Clap := -1;
  Irot := -1;
  Imir := -1;
  for I := 0 to High(Props) do
    case Props[I].Kind of
      hpkClap: if Clap < 0 then Clap := I;
      hpkIrot: if Irot < 0 then Irot := I;
      hpkImir: if Imir < 0 then Imir := I;
    end;
  if Clap >= 0 then
  begin
    HasClap := ClapCrop(Props[Clap], R.Width, R.Height, CX, CY, CW, CH);
    if HasClap and ((CX <> 0) or (CY <> 0) or (CW <> R.Width) or (CH <> R.Height)) then
    begin
      R.Crop(IntRect(CX, CY, CX + CW, CY + CH));
      if Hi <> nil then Hi.Crop(IntRect(CX, CY, CX + CW, CY + CH));
    end;
    Info.HasClap := HasClap;
  end;
  if Irot >= 0 then
  begin
    Info.Rotation := Props[Irot].Angle;
    case Props[Irot].Angle of
      1: R.Rotate90CCW;
      2: R.Rotate180;
      3: R.Rotate90CW;
    end;
    if Hi <> nil then
      case Props[Irot].Angle of
        1: Hi.Rotate90CCW;
        2: Hi.Rotate180;
        3: Hi.Rotate90CW;
      end;
  end;
  if Imir >= 0 then
  begin
    Info.Mirror := Props[Imir].Axis;
    if Props[Imir].Axis = 0 then R.FlipVertical else R.FlipHorizontal;
    if Hi <> nil then
      if Props[Imir].Axis = 0 then Hi.FlipVertical else Hi.FlipHorizontal;
  end;
end;

function ItemProps(HF: THeifFile; Idx: Integer): THeifPropertyArray;
var
  I: Integer;
begin
  SetLength(Result, Length(HF.Items[Idx].Props));
  for I := 0 to High(HF.Items[Idx].Props) do
    Result[I] := HF.Properties[HF.Items[Idx].Props[I].PropIndex];
end;

function FindPropKind(const Props: THeifPropertyArray; K: THeifPropKind): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Props) do
    if Props[I].Kind = K then Exit(I);
  Result := -1;
end;

procedure DecodeTrackSample(HF: THeifFile; TI: Integer; out Img: TAv1Image);
var
  Proc: THeifItemDecodeProc;
  T: Cardinal;
  Cfg: TBytes;
  I: Integer;
begin
  T := HF.Tracks[TI].SampleEntryType;
  Proc := FindHeifItemDecoder(T);
  if not Assigned(Proc) then
  begin
    if IsHevcType(T) then raise EImgFormat.Create(HeicUnsupportedMsg);
    Fail('unsupported track sample type ''' + FourCCToStr(T) + '''');
  end;
  Cfg := nil;
  for I := 0 to High(HF.Tracks[TI].SampleProps) do
    if HF.Tracks[TI].SampleProps[I].Kind in [hpkAv1C, hpkHvcC] then
    begin
      Cfg := HF.Tracks[TI].SampleProps[I].Payload;
      Break;
    end;
  Proc(HF.TrackSampleData(TI), Cfg, Img);
  CheckImage(Img);
end;

function LoadFromHeifEx(HF: THeifFile; Want16: Boolean; out Hi: TRaster16): TRaster; forward;

function LoadFromHeif(HF: THeifFile): TRaster;
var
  Hi: TRaster16;
begin
  Result := LoadFromHeifEx(HF, False, Hi);
end;

(* Hi: the 16-bit decode when Want16 and the image has more than 8 bits *)
function LoadFromHeifEx(HF: THeifFile; Want16: Boolean; out Hi: TRaster16): TRaster;
var
  P, AI, I, K, PI: Integer;
  Img, AImg: TAv1Image;
  Cicp: TAvifCicp;
  HasAlpha, Prem, G, Found: Boolean;
  Aux, PremRefs: TCardinalArray;
  Props: THeifPropertyArray;
  Info: TAvifLoadInfo;
  CT, AT: Integer;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.Rotation := -1;
  Info.Mirror := -1;
  Info.Icc := nil;
  HasAlpha := False;
  Prem := False;
  Props := nil;
  FillChar(AImg, SizeOf(AImg), 0);
  P := HF.PrimaryIndex;
  if P >= 0 then
  begin
    if ItemIsHevc(HF, P) and not Assigned(FindHeifItemDecoder(HF.Items[P].ItemType)) then
      raise EImgFormat.Create(HeicUnsupportedMsg);
    DecodeImageItem(HF, P, True, Img, G);
    Info.IsGrid := G;
    Props := ItemProps(HF, P);
    (* alpha auxiliary item *)
    Aux := HF.RefsTo(HF.Items[P].Id, FCC_auxl);
    AI := -1;
    for I := 0 to High(Aux) do
    begin
      K := HF.FindItem(Aux[I]);
      if K < 0 then Continue;
      PI := HF.ItemProperty(K, FCC_auxC);
      if (PI >= 0) and IsAlphaAux(HF.Properties[PI].AuxType) then
      begin
        AI := K;
        Break;
      end;
    end;
    if AI >= 0 then
    begin
      DecodeImageItem(HF, AI, True, AImg, G);
      HasAlpha := True;
      PremRefs := HF.RefsFrom(HF.Items[P].Id, FCC_prem);
      for I := 0 to High(PremRefs) do
        if PremRefs[I] = HF.Items[AI].Id then Prem := True;
    end;
  end
  else if HF.HasMoov and (Length(HF.Tracks) > 0) then
  begin
    (* image sequence: first sample of the first colour track *)
    CT := -1;
    for I := 0 to High(HF.Tracks) do
      if (HF.Tracks[I].RefType <> FCC_auxl) and (HF.Tracks[I].FirstSampleSize > 0) and
        ((HF.Tracks[I].HandlerType = FCC_pict) or (HF.Tracks[I].HandlerType = FCC_vide)) then
      begin
        CT := I;
        Break;
      end;
    if CT < 0 then Fail('no image track');
    Info.FromTrack := True;
    DecodeTrackSample(HF, CT, Img);
    Props := HF.Tracks[CT].SampleProps;
    AT := -1;
    for I := 0 to High(HF.Tracks) do
      if (I <> CT) and (HF.Tracks[I].RefType = FCC_auxl) and (HF.Tracks[I].FirstSampleSize > 0) then
      begin
        Found := False;
        for K := 0 to High(HF.Tracks[I].RefTrackIds) do
          if HF.Tracks[I].RefTrackIds[K] = HF.Tracks[CT].TrackId then Found := True;
        if Found then
        begin
          AT := I;
          Break;
        end;
      end;
    if AT >= 0 then
    begin
      DecodeTrackSample(HF, AT, AImg);
      HasAlpha := True;
    end;
  end
  else
  begin
    Fail('no primary image item');
  end;

  (* colour description: colr nclx overrides the sequence header *)
  Cicp.Primaries := Img.ColorPrimaries;
  Cicp.Transfer := Img.TransferCharacteristics;
  Cicp.Matrix := Img.MatrixCoefficients;
  Cicp.FullRange := Img.FullRange;
  for I := 0 to High(Props) do
    if Props[I].Kind = hpkColrNclx then
    begin
      Cicp.Primaries := Props[I].ColourPrimaries;
      Cicp.Transfer := Props[I].TransferCharacteristics;
      Cicp.Matrix := Props[I].MatrixCoefficients;
      Cicp.FullRange := Props[I].FullRange;
      Break;
    end;
  I := FindPropKind(Props, hpkColrIcc);
  if I >= 0 then
  begin
    Info.HasIcc := True;
    Info.Icc := Props[I].Icc;
  end;
  if HasAlpha then
  begin
    if not AImg.FullRange then AvifLimitedToFullAlpha(AImg);
    if (AImg.Width <> Img.Width) or (AImg.Height <> Img.Height) then
    begin
      if (AImg.Planes[0].Stride <> AImg.Width) then AvifCropImage(AImg, AImg.Width, AImg.Height);
      ScalePlane0(AImg, Img.Width, Img.Height);
    end;
  end;
  Info.CodedWidth := Img.Width;
  Info.CodedHeight := Img.Height;
  Info.BitDepth := Img.BitDepth;
  Info.Mono := Img.Mono;
  Info.SubX := Img.SubX;
  Info.SubY := Img.SubY;
  Info.Cicp := Cicp;
  Info.HasAlpha := HasAlpha;
  Info.AlphaPremultiplied := Prem;
  Hi := nil;
  Result := TRaster.Create(0, 0);
  try
    if Want16 and ((Img.BitDepth > 8) or (HasAlpha and (AImg.BitDepth > 8))) then
    begin
      Hi := TRaster16.Create(0, 0);
      AvifYuvToRaster16(Img, Cicp, HasAlpha, AImg, Prem, Hi);
      Hi.ToRaster(Result); (* the proxy of a 16-bit document *)
    end
    else
      AvifYuvToRaster(Img, Cicp, HasAlpha, AImg, Prem, Result);
    ApplyTransforms(Result, Props, Info, Hi);
  except
    Result.Free;
    FreeAndNil(Hi);
    raise;
  end;
  Info.Width := Result.Width;
  Info.Height := Result.Height;
  LastAvifInfo := Info;
end;

function LoadRasterFromBytes(const Data: TBytes): TRaster;
var
  HF: THeifFile;
begin
  Result := nil;
  HF := THeifFile.Create;
  try
    try
      HF.LoadFromBytes(Data);
      Result := LoadFromHeif(HF);
    except
      on E: EImgFormat do raise;
      on E: EOutOfMemory do raise EImgFormat.Create('AVIF: image too large for memory');
      on E: Exception do raise EImgFormat.Create('AVIF: corrupt data (' + E.Message + ')');
    end;
  finally
    HF.Free;
  end;
end;

procedure ReadAllBytes(S: TStream; out Data: TBytes);
var
  N: Int64;
begin
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then Fail('file too large');
  SetLength(Data, N);
  if N > 0 then S.ReadBuffer(Data[0], N);
end;

(* hibit *)
function LoadAvifDoc16FromBytes(const Data: TBytes): TImgDocument;
var
  HF: THeifFile;
  R: TRaster;
  Hi: TRaster16;
begin
  Hi := nil;
  HF := THeifFile.Create;
  try
    try
      HF.LoadFromBytes(Data);
      R := LoadFromHeifEx(HF, True, Hi);
    except
      on E: EImgFormat do raise;
      on E: EOutOfMemory do raise EImgFormat.Create('AVIF: image too large for memory');
      on E: Exception do raise EImgFormat.Create('AVIF: corrupt data (' + E.Message + ')');
    end;
  finally
    HF.Free;
  end;
  try
    if Hi <> nil then
    begin
      Result := HiNewDocument(Hi);
      Hi := nil;
    end
    else
    begin
      Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
      Result[0].Raster.Assign(R);
      Result.Modified := False;
    end;
  finally
    R.Free;
    Hi.Free;
  end;
end;

function LoadAvifDoc16(S: TStream): TImgDocument;
var
  D: TBytes;
begin
  ReadAllBytes(S, D);
  Result := LoadAvifDoc16FromBytes(D);
end;

function LoadAvifRaster(S: TStream): TRaster;
var
  D: TBytes;
begin
  ReadAllBytes(S, D);
  Result := LoadRasterFromBytes(D);
end;

function LoadAvifFromBytes(const Data: TBytes): TImgDocument;
var
  R: TRaster;
begin
  R := LoadRasterFromBytes(Data);
  try
    Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    Result[0].Raster.Assign(R);
    Result.Modified := False;
  finally
    R.Free;
  end;
end;

function LoadAvif(S: TStream): TImgDocument;
var
  D: TBytes;
begin
  ReadAllBytes(S, D);
  Result := LoadAvifFromBytes(D);
end;

function LoadHeif(S: TStream): TImgDocument;
begin
  Result := LoadAvif(S);
end;

function HeaderHasBrand(const Header: TBytes; const Brands: array of Cardinal): Boolean;
var
  Major: Cardinal;
  B: TCardinalArray;
  I, J: Integer;
begin
  Result := False;
  if not HeifReadFtyp(Header, Major, B) then Exit;
  for J := 0 to High(Brands) do
  begin
    if Major = Brands[J] then Exit(True);
    for I := 0 to High(B) do
      if B[I] = Brands[J] then Exit(True);
  end;
end;

function IsAvifHeader(const Header: TBytes): Boolean;
begin
  Result := HeaderHasBrand(Header, [FCC_avif, FCC_avis]);
end;

function IsHeifHeader(const Header: TBytes): Boolean;
begin
  Result := HeaderHasBrand(Header, [FCC_heic, FCC_heix, FCC_heim, FCC_heis, FCC_hevc, FCC_hevx,
    FCC_mif1, FCC_msf1]);
end;

(* ====================================================================== *)
(* saving                                                                 *)
(* ====================================================================== *)

function AvifAssemble(const Color: TAvifCodedImage; HasAlpha: Boolean;
  const Alpha: TAvifCodedImage; AlphaPremultiplied: Boolean): TBytes;
var
  W: THeifWriter;
  CId, AId: Cardinal;
  Cfg: TAv1StreamInfo;
begin
  W := THeifWriter.Create;
  try
    W.SetBrands(FCC_avif, [FCC_avif, FCC_mif1, FCC_miaf]);
    CId := W.AddItem(FCC_av01, 'Color', Color.Obus);
    W.SetPrimary(CId);
    W.Associate(CId, W.AddProperty(FCC_ispe, HeifIspePayload(Color.Width, Color.Height)), False);
    Cfg := Color.Info;
    if Length(Cfg.SeqHeaderObu) = 0 then Cfg.SeqHeaderObu := AvifFindSequenceHeaderObu(Color.Obus);
    if Cfg.Mono then
      W.Associate(CId, W.AddProperty(FCC_pixi, HeifPixiPayload([Cfg.BitDepth])), False)
    else
      W.Associate(CId, W.AddProperty(FCC_pixi, HeifPixiPayload([Cfg.BitDepth, Cfg.BitDepth,
        Cfg.BitDepth])), False);
    W.Associate(CId, W.AddProperty(FCC_av1C, AvifBuildAv1C(Cfg)), True);
    W.Associate(CId, W.AddProperty(FCC_colr, HeifColrNclxPayload(Color.Cicp.Primaries,
      Color.Cicp.Transfer, Color.Cicp.Matrix, Color.Cicp.FullRange)), False);
    if Length(AvifSaveIccProfile) > 0 then (* colour management *)
      W.Associate(CId, W.AddProperty(FCC_colr, HeifColrIccPayload(AvifSaveIccProfile)), False);
    if HasAlpha then
    begin
      AId := W.AddItem(FCC_av01, 'Alpha', Alpha.Obus);
      W.Associate(AId, W.AddProperty(FCC_ispe, HeifIspePayload(Alpha.Width, Alpha.Height)), False);
      Cfg := Alpha.Info;
      if Length(Cfg.SeqHeaderObu) = 0 then Cfg.SeqHeaderObu := AvifFindSequenceHeaderObu(Alpha.Obus);
      W.Associate(AId, W.AddProperty(FCC_pixi, HeifPixiPayload([Cfg.BitDepth])), False);
      W.Associate(AId, W.AddProperty(FCC_av1C, AvifBuildAv1C(Cfg)), True);
      W.Associate(AId, W.AddProperty(FCC_auxC, HeifAuxCPayload(AuxTypeAlphaAvif)), False);
      W.AddReference(FCC_auxl, AId, [CId]);
      if AlphaPremultiplied then W.AddReference(FCC_prem, CId, [AId]);
    end;
    Result := W.SaveToBytes;
  finally
    W.Free;
  end;
end;

function HasTransparency(R: TRaster): Boolean;
var
  I: Integer;
begin
  for I := 0 to R.Width * R.Height - 1 do
    if R.Data[I].A <> 255 then Exit(True);
  Result := False;
end;

(* av1C must describe the stream: prefer the decoder's parse of the
   sequence header, then the encoder's report, then the input image *)
procedure FixStreamInfo(var Info: TAv1StreamInfo; const Img: TAv1Image; const Obus: TBytes);
var
  P: TAv1StreamInfo;
  Sh: TBytes;
begin
  if Length(Info.SeqHeaderObu) = 0 then Info.SeqHeaderObu := AvifFindSequenceHeaderObu(Obus);
  Sh := Info.SeqHeaderObu;
  if (Length(Sh) > 0) and Av1ParseSequenceHeader(Sh, 0, Length(Sh), P) and (P.BitDepth > 0) then
  begin
    P.SeqHeaderObu := Sh;
    Info := P;
  end
  else if Info.BitDepth = 0 then
  begin
    Info.BitDepth := Img.BitDepth;
    Info.Mono := Img.Mono;
    Info.SubX := Img.SubX;
    Info.SubY := Img.SubY;
  end;
end;

procedure SaveAvifRaster(R: TRaster; S: TStream; Quality, Speed: Integer; Chroma444: Boolean);
var
  Img, AImg: TAv1Image;
  Opts: TAv1EncodeOptions;
  Color, Alpha: TAvifCodedImage;
  HasAlpha: Boolean;
  Bytes: TBytes;
begin
  if (R.Width <= 0) or (R.Height <= 0) then Fail('cannot save an empty image');
  if (R.Width > 65536) or (R.Height > 65536) then Fail('image too large for AV1 (65536 pixels per side)');
  Quality := EnsureRange(Quality, 0, 100);
  Speed := EnsureRange(Speed, 0, 10);
  if Quality >= 100 then
    AvifRasterToYuv(R, 0, True, 0, 0, Img)
  else if Chroma444 then
    AvifRasterToYuv(R, 6, True, 0, 0, Img)
  else
    AvifRasterToYuv(R, 6, True, 1, 1, Img);
  FillChar(Opts, SizeOf(Opts), 0);
  Opts.Quality := Quality;
  Opts.Speed := Speed;
  FillChar(Color, SizeOf(Color), 0);
  Color.Width := R.Width;
  Color.Height := R.Height;
  Color.Obus := Av1EncodeStill(Img, Opts, Color.Info);
  FixStreamInfo(Color.Info, Img, Color.Obus);
  Color.Cicp.Primaries := Img.ColorPrimaries;
  Color.Cicp.Transfer := Img.TransferCharacteristics;
  Color.Cicp.Matrix := Img.MatrixCoefficients;
  Color.Cicp.FullRange := Img.FullRange;
  HasAlpha := HasTransparency(R);
  FillChar(Alpha, SizeOf(Alpha), 0);
  if HasAlpha then
  begin
    AvifRasterAlphaToImage(R, AImg);
    Opts.Quality := 100; (* lossless alpha, as libavif does by default *)
    Alpha.Width := R.Width;
    Alpha.Height := R.Height;
    Alpha.Obus := Av1EncodeStill(AImg, Opts, Alpha.Info);
    FixStreamInfo(Alpha.Info, AImg, Alpha.Obus);
  end;
  Bytes := AvifAssemble(Color, HasAlpha, Alpha, False);
  S.WriteBuffer(Bytes[0], Length(Bytes));
end;

(* hibit *)
function HasTransparency16(R: TRaster16): Boolean;
var
  I: Integer;
begin
  for I := 0 to R.Width * R.Height - 1 do
    if R.Data[I].A <> 65535 then Exit(True);
  Result := False;
end;

procedure SaveAvifRaster16(R: TRaster16; S: TStream; Quality, Speed: Integer; Chroma444: Boolean;
  BitDepth: Integer);
var
  Img, AImg: TAv1Image;
  Opts: TAv1EncodeOptions;
  Color, Alpha: TAvifCodedImage;
  HasAlpha: Boolean;
  Bytes: TBytes;
begin
  if (R.Width <= 0) or (R.Height <= 0) then Fail('cannot save an empty image');
  if (R.Width > 65536) or (R.Height > 65536) then Fail('image too large for AV1 (65536 pixels per side)');
  if (BitDepth <> 8) and (BitDepth <> 10) and (BitDepth <> 12) then Fail('unsupported bit depth');
  Quality := EnsureRange(Quality, 0, 100);
  Speed := EnsureRange(Speed, 0, 10);
  if Quality >= 100 then
    AvifRaster16ToYuv(R, 0, True, 0, 0, BitDepth, Img)
  else if Chroma444 then
    AvifRaster16ToYuv(R, 6, True, 0, 0, BitDepth, Img)
  else
    AvifRaster16ToYuv(R, 6, True, 1, 1, BitDepth, Img);
  FillChar(Opts, SizeOf(Opts), 0);
  Opts.Quality := Quality;
  Opts.Speed := Speed;
  FillChar(Color, SizeOf(Color), 0);
  Color.Width := R.Width;
  Color.Height := R.Height;
  Color.Obus := Av1EncodeStill(Img, Opts, Color.Info);
  FixStreamInfo(Color.Info, Img, Color.Obus);
  Color.Cicp.Primaries := Img.ColorPrimaries;
  Color.Cicp.Transfer := Img.TransferCharacteristics;
  Color.Cicp.Matrix := Img.MatrixCoefficients;
  Color.Cicp.FullRange := Img.FullRange;
  HasAlpha := HasTransparency16(R);
  FillChar(Alpha, SizeOf(Alpha), 0);
  if HasAlpha then
  begin
    AvifRaster16AlphaToImage(R, BitDepth, AImg);
    Opts.Quality := 100;
    Alpha.Width := R.Width;
    Alpha.Height := R.Height;
    Alpha.Obus := Av1EncodeStill(AImg, Opts, Alpha.Info);
    FixStreamInfo(Alpha.Info, AImg, Alpha.Obus);
  end;
  Bytes := AvifAssemble(Color, HasAlpha, Alpha, False);
  S.WriteBuffer(Bytes[0], Length(Bytes));
end;

procedure SaveAvif(Doc: TImgDocument; S: TStream; Quality, Speed: Integer; Chroma444: Boolean);
var
  R: TRaster;
  Hi: TRaster16;
begin
  (* hibit: a 16-bit document is written at AvifSaveBitDepth bits *)
  if HiDocIs16(Doc) and ((AvifSaveBitDepth = 10) or (AvifSaveBitDepth = 12)) then
  begin
    Hi := HiFlattenDocument(Doc);
    try
      SaveAvifRaster16(Hi, S, Quality, Speed, Chroma444, AvifSaveBitDepth);
    finally
      Hi.Free;
    end;
    Exit;
  end;
  R := TRaster.Create(0, 0);
  try
    if (Doc.Count = 1) and (Doc[0].Left = 0) and (Doc[0].Top = 0) and
      (Doc[0].Raster.Width = Doc.Width) and (Doc[0].Raster.Height = Doc.Height) and
      (Doc[0].Opacity = 255) and Doc[0].Visible and (Doc[0].BlendMode = bmNormal) then
      R.Assign(Doc[0].Raster) (* exact, keeps colour of transparent pixels *)
    else
      Doc.Composite(R, False);
    SaveAvifRaster(R, S, Quality, Speed, Chroma444);
  finally
    R.Free;
  end;
end;

procedure SaveAvifDefault(Doc: TImgDocument; S: TStream);
begin
  SaveAvif(Doc, S, AvifSaveQuality, AvifSaveSpeed, AvifSave444);
end;

initialization
  RegisterHeifItemDecoder(FCC_av01, DecodeAv1Item);
  RegisterImageFormat('.avif', 'AVIF', LoadAvifDoc16, SaveAvifDefault, IsAvifHeader);
end.
