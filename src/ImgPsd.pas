unit ImgPsd;

(*
  FMXPaint - Adobe Photoshop (.psd) and large document (.psb) reader/writer,
  layers <-> objects.

  Read:  version 1 (.psd) and version 2 (.psb, up to 300000 pixels a side:
         8-byte lengths). Colour modes RGB, greyscale, indexed, CMYK and
         Lab (converted to RGB: CMYK through the file's ICC profile when it
         has one, see ImgPsdLayers), Bitmap, Duotone and Multichannel (as
         grey, with a note). 1, 8, 16 and 32 bits per channel (16 and 32
         open as a 16-bit document, see ImgHiBit; 32-bit float is linear
         light, sRGB-encoded and clipped).
         Layers become objects: name (Pascal name, or the Unicode 'luni'
         block), bounds, opacity, visibility, blend mode (all of
         Photoshop's), clipping, transparency channel (-1), the user layer
         mask (-2, or the real mask -3; enabled / linked / default colour)
         as an editable layer mask. Groups ('lsct' folders) become groups
         (nested, collapsed state, Pass Through or their own blend mode,
         opacity, mask). Adjustment layers map to ImgAdjust adjustment
         objects (ImgPsdLayers). Text, smart objects and fills keep the
         pixels Photoshop last drew for them (and a badge); their data
         and every other block are kept for the round trip until the
         pixels change. When the file uses things editable objects cannot
         show (layer effects, fill opacity, smart filters...), the open
         option PsdAppearanceHook can choose Photoshop's flattened preview
         instead: it goes on top (locked), the editable layers below it in
         a hidden group. Raw, PackBits (RLE) and ZIP (with or without
         prediction) channel data. Without layers the merged composite
         image becomes the single object.
  Write: RGB 8-bit (16-bit for a 16-bit document unless PsdSave8 is set);
         .psb, or any image over 30000 pixels a side, as version 2. One
         layer per object with name + 'luni', bounds, opacity, visibility,
         blend mode, clipping, layer mask, groups as folders, adjustment
         objects as Photoshop adjustment layers (a Filter-type adjustment
         is merged into the layers below), the kept blocks, the resolution
         resource and the merged composite (RLE, RGBA).

  All parsing is bounds-checked; corrupt input raises EImgFormat.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgZlib, ImgHiBit;

var
  (* hibit: True = SavePsdToStream writes 8 bits per channel even for a
     16-bit document *)
  PsdSave8: Boolean = False;
  (* ---- compose2 ---- a linear-light (32-bit) document is saved as a
     32-bit PSD / PSB (float samples, raw); True = as a 16-bit PSD marked
     linear (FXPD), as before *)
  PsdSaveLinear16: Boolean = False;
  (* Photoshop's colour setting "Blend Text Colors Using Gamma", which a
     PSD does not store: the gamma text layers' anti-aliased edges are
     mixed with (TImgDocument.TextGamma). 0 = from the file: the value that
     makes the layers match the file's own flattened image, else
     PsdDefaultTextGamma; 1 = plain mixing. Preferences / open options. *)
  PsdTextGamma: Single = 0;

const
  (* Photoshop's default, and the value most files of the test corpus
     were saved with *)
  PsdDefaultTextGamma = 1.45;
  (* the image resource FMXPaint keeps its mixing options in *)
  PsdDocOptionsResource = 4800;
  PsdCmykSpaceResource = 4801; (* labmix: 'FXPC' + the CMYK working space's ICC profile *)

(* the text gamma that makes Doc's composite closest to Merged (a picture
   the size of the document, straight alpha) at the anti-aliased edges of
   its text objects; False when there are too few such pixels *)
function PsdFitTextGamma(Doc: TImgDocument; Merged: TRaster; out Gamma: Single): Boolean;

function LoadPsdFromStream(S: TStream): TImgDocument;
procedure SavePsdToStream(Doc: TImgDocument; S: TStream);
(* always version 2 (.psb) *)
procedure SavePsbToStream(Doc: TImgDocument; S: TStream);
function IsPsdSignature(const Header: TBytes): Boolean;
function IsPsbSignature(const Header: TBytes): Boolean;

(* Photoshop blend keys ('norm', 'mul ', ...) <-> blend modes; unknown keys
   -> Normal *)
function PsdKeyToBlend(const Key: string): TBlendMode;
function BlendToPsdKey(M: TBlendMode): string;
function PsdKnownBlendKey(const Key: string): Boolean;

(* ---- livetext ----
   ImgPsdText installs these: after a file was read (type layers become
   live text objects) and before one is written (their TySh blocks are
   brought up to date) *)
type
  TPsdDocHook = procedure(Doc: TImgDocument);
var
  PsdTextAfterReadHook: TPsdDocHook = nil;
  PsdTextBeforeWriteHook: TPsdDocHook = nil;
(* ---- end livetext ---- *)
(* ---- shapeedit ---- ImgShapeEdit installs this: before a file is
   written, shape layers that were only moved get their kept blocks (path
   at the new place) brought up to date *)
var
  PsdShapeBeforeWriteHook: TPsdDocHook = nil;
(* ---- end shapeedit ---- *)

implementation

uses
  ImgAdjust, ImgLayers, ImgPsdLayers,
  ImgAdjustPs, (* curvesbc *)
  ImgWorkSpace, ImgWorkSpaceAdj, (* labmix *)
  ImgSmartObj, (* smartadj *)
  ImgLayerFx, ImgLayerFxPsd, (* fxpsd: layer effects *)
  ImgPsdVector, (* vecstroke: vector paths of shape layers *)
  ImgVecMask, ImgVecFill, (* vecshape: vector masks, fill layers drawn from their path *)
  ImgMaskFx, (* maskfeather: mask density and feather *)
  ImgBlendOpts, (* blendopt: Advanced Blending *)
  ImgCmykPlane, ImgCmykComp, (* cmykdata: the file's own CMYK channels *)
  ImgLabPlane, (* lab13: the file's own Lab channels *)
  ImgAdjVecMask, (* lab15 *)
  ImgCmykFill, (* cmyk12 *)
  ImgLinear32, (* compose32 *)
  ImgShapeMask, ImgArtboard, (* shapemask: shape paths' density / feather, adjustment masks, artboards *)
  ImgGreyMode, (* greyadj: greyscale documents *)
  ImgFrame, ImgPsdGuides, (* frame12: frames, guides *)
  ImgPrec14; (* prec14: rounding of the 8-bit mixes *)

type
  TIntArray = array of Integer;
  TBytesArray = array of TBytes;

  TRd = record
    D: TBytes;
    P: Integer;
    Lim: Integer;
    Big: Boolean;  (* PSB: 8-byte lengths, 4-byte RLE row counts *)
  end;

  TPsdLayer = record
    Top, Left, Bottom, Right: Integer;
    NCh: Integer;
    ChId: TIntArray;
    ChLen: TIntArray;
    Planes: TBytesArray;
    Planes16: TBytesArray;   (* big-endian 16-bit samples of 16 / 32-bit files *)
    Blend: string;
    Opacity, Clipping, Flags: Byte;
    (* user mask (-2) and real user mask (-3) *)
    HasMask: Boolean;
    MTop, MLeft, MBottom, MRight: Integer;
    MDefault, MFlags: Byte;
    HasReal: Boolean;
    RTop, RLeft, RBottom, RRight: Integer;
    RDefault, RFlags: Byte;
    Name: string;
    Section: Integer;
    SectBlend: string;
    Keep: TBytes;
    Kind: Byte;
    IsFill: Boolean;  (* solid colour / gradient / pattern / shape: pixels drawn by Photoshop *)
    AdjKey: string;
    AdjData: TBytes;
    WsAdj: TBytes;    (* labmix: 'fxWS', the adjustment's working-space data *)
    Reasons: string;
    (* ---- fxpsd ---- the effect blocks (PsdKeep format) and the fill
       opacity they go with (255: none, or folded / kept) *)
    FxBlocks: TBytes;
    FxFill: Integer;
    (* ---- end fxpsd ---- *)
    (* ---- vecshape ---- the mask parameters (flags byte, then density
       0..255 / feather pixels of the user and the vector mask; 255 / 0 when
       absent), the layer has a vector mask that masks it (not a fill or
       shape, not an adjustment), a fill or shape layer stored without
       pixels *)
    MParams: Byte;
    UDens, VDens: Integer;
    UFeat, VFeat: Double;
    VecMasked: Boolean;
    NoPixFill: Boolean;
    (* ---- end vecshape ---- *)
    Artb: TBytes; (* shapemask: the artboard blocks (PsdKeep format) *)
    Frgb: TBytes; (* frame12: the frame block (PsdKeep format) *)
  end;
  TPsdLayerArray = array of TPsdLayer;

const
  MaxPsdDim = 30000;
  MaxPsbDim = 300000;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create(Msg);
end;

(* FPC strings hold UTF-8; Delphi strings are UTF-16 already *)
function UniToStr(const U: UnicodeString): string;
begin
{$IFDEF FPC}
  Result := string(UTF8Encode(U));
{$ELSE}
  Result := U;
{$ENDIF}
end;

function StrToUni(const S: string): UnicodeString;
begin
{$IFDEF FPC}
  Result := UTF8Decode(S);
{$ELSE}
  Result := S;
{$ENDIF}
end;

(* ---------------- big-endian reader ---------------- *)

procedure Need(var R: TRd; N: Int64);
begin
  if (N < 0) or (Int64(R.P) + N > R.Lim) then Fail('PSD: unexpected end of data (truncated or corrupt)');
end;

function U8(var R: TRd): Integer;
begin
  Need(R, 1);
  Result := R.D[R.P];
  Inc(R.P);
end;

function U16(var R: TRd): Integer;
begin
  Need(R, 2);
  Result := (Integer(R.D[R.P]) shl 8) or R.D[R.P + 1];
  Inc(R.P, 2);
end;

function I16(var R: TRd): Integer;
begin
  Result := U16(R);
  if Result >= 32768 then Dec(Result, 65536);
end;

function U32(var R: TRd): Cardinal;
begin
  Need(R, 4);
  Result := (Cardinal(R.D[R.P]) shl 24) or (Cardinal(R.D[R.P + 1]) shl 16) or
    (Cardinal(R.D[R.P + 2]) shl 8) or Cardinal(R.D[R.P + 3]);
  Inc(R.P, 4);
end;

function I32(var R: TRd): Integer;
begin
  Result := Integer(U32(R));
end;

(* ---- vecshape ---- a big-endian double *)
function PsdF64(var R: TRd): Double;
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  Need(R, 8);
  for I := 0 to 7 do B[7 - I] := R.D[R.P + I];
  Move(B, Result, 8);
  Inc(R.P, 8);
  if IsNan(Result) or IsInfinite(Result) then Result := 0;
end;
(* ---- end vecshape ---- *)

(* a length field: must fit in what is left *)
function Len32(var R: TRd): Integer;
var
  V: Cardinal;
begin
  V := U32(R);
  if Int64(V) > R.Lim - R.P then Fail('PSD: section length exceeds file size');
  Result := Integer(V);
end;

(* a length field of 4 bytes, 8 in a PSB file *)
function LenV(var R: TRd): Integer;
var
  Hi: Cardinal;
begin
  if R.Big then
  begin
    Hi := U32(R);
    if Hi <> 0 then Fail('PSD: section too large');
  end;
  Result := Len32(R);
end;

function MaxDim(const R: TRd): Integer;
begin
  if R.Big then Result := MaxPsbDim else Result := MaxPsdDim;
end;

procedure Skip(var R: TRd; N: Int64);
begin
  Need(R, N);
  Inc(R.P, Integer(N));
end;

function Key4(var R: TRd): string;
begin
  Need(R, 4);
  Result := Chr(R.D[R.P]) + Chr(R.D[R.P + 1]) + Chr(R.D[R.P + 2]) + Chr(R.D[R.P + 3]);
  Inc(R.P, 4);
end;

function SubReader(const R: TRd; Start, Len: Integer): TRd;
begin
  Result.D := R.D;
  Result.P := Start;
  Result.Lim := Start + Len;
  Result.Big := R.Big;
  if (Start < 0) or (Result.Lim > R.Lim) then Fail('PSD: bad section bounds');
end;

(* ---------------- blend keys ---------------- *)

const
  PsdBlendKeys: array[TBlendMode] of string = ('norm', 'mul ', 'scrn', 'over', 'dark',
    'lite', 'diff', 'lddg', 'fsub', 'div ', 'idiv',
    'sLit', 'hLit', 'vLit', 'lLit', 'pLit', 'hMix', 'smud', 'fdiv', 'lbrn', 'dkCl', 'lgCl',
    'hue ', 'sat ', 'colr', 'lum ', 'diss', 'pass');

function PsdKeyToBlend(const Key: string): TBlendMode;
var
  M: TBlendMode;
begin
  for M := Low(TBlendMode) to High(TBlendMode) do
    if PsdBlendKeys[M] = Key then
    begin
      Result := M;
      Exit;
    end;
  Result := bmNormal;
end;

function PsdKnownBlendKey(const Key: string): Boolean;
var
  M: TBlendMode;
begin
  Result := True;
  for M := Low(TBlendMode) to High(TBlendMode) do
    if PsdBlendKeys[M] = Key then Exit;
  Result := False;
end;

function BlendToPsdKey(M: TBlendMode): string;
begin
  Result := PsdBlendKeys[M];
end;

function IsPsdSignature(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 6) and (Header[0] = Ord('8')) and (Header[1] = Ord('B')) and
    (Header[2] = Ord('P')) and (Header[3] = Ord('S')) and (Header[4] = 0) and (Header[5] = 1);
end;

function IsPsbSignature(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 6) and (Header[0] = Ord('8')) and (Header[1] = Ord('B')) and
    (Header[2] = Ord('P')) and (Header[3] = Ord('S')) and (Header[4] = 0) and (Header[5] = 2);
end;

(* ---------------- white matte of the merged image ---------------- *)

function Matte(C, A: Integer): Byte;
begin
  Result := (C * A + 255 * (255 - A) + 127) div 255;
end;

function Unmatte(C, A: Integer): Byte;
begin
  Result := Clamp255(((C - (255 - A)) * 255 + A div 2) div A);
end;

(* ---------------- channel decoding ---------------- *)

(* PackBits into Dst[DOfs..DOfs+Count-1]; extra output is clipped *)
procedure UnpackRow(const Src: TBytes; SPos, SLen: Integer; var Dst: TBytes; DOfs, Count: Integer);
var
  P, E, D, N, K: Integer;
  V: Byte;
begin
  P := SPos;
  E := SPos + SLen;
  D := 0;
  while (D < Count) and (P < E) do
  begin
    N := Src[P];
    Inc(P);
    if N < 128 then
    begin
      Inc(N);
      if P + N > E then Fail('PSD: corrupt RLE data');
      for K := 0 to N - 1 do
        if D + K < Count then Dst[DOfs + D + K] := Src[P + K];
      Inc(P, N);
      Inc(D, N);
    end
    else if N > 128 then
    begin
      N := 257 - N;
      if P >= E then Fail('PSD: corrupt RLE data');
      V := Src[P];
      Inc(P);
      for K := 0 to N - 1 do
        if D + K < Count then Dst[DOfs + D + K] := V;
      Inc(D, N);
    end;
  end;
  if D < Count then Fail('PSD: RLE row too short');
end;

(* Reduces Samples (W*H samples of Bps bytes each, big-endian) to 8 bits *)
function ToPlane8(const Buf: TBytes; Count, Bps: Integer): TBytes;
var
  I: Integer;
begin
  if Bps = 1 then
  begin
    Result := Buf;
    SetLength(Result, Count);
    Exit;
  end;
  SetLength(Result, Count);
  for I := 0 to Count - 1 do Result[I] := Buf[I * Bps];
end;

(* ---- compose2 ---- HDR: while a 32-bit file is read, the colour planes'
   samples are divided by GF32Scale (the document's LinearScale), and the
   largest colour sample is noted in GF32Max (LoadPsdBytes reads the file
   again with a scale when it is above 1). GF32Colour: the plane being
   read is a colour plane (not transparency nor a mask). *)
threadvar
  GF32Scale: Double;
  GF32Max: Double;
  GF32Colour: Boolean;
  GF32NColour: Integer; (* the merged image's colour planes *)
  GF32MaxMerged: Double; (* the merged image's (only used without layers) *)
  GF32InMerged: Boolean;
  GF32Layers: Boolean;  (* a layer's colour plane was read *)

(* 32-bit float samples (big-endian) -> 16-bit big-endian, linear, clipped *)
function FloatTo16(const Buf: TBytes; Count: Integer): TBytes;
var
  I, V: Integer;
  C: Cardinal;
  F: Single;
  Div_: Double; (* compose2 *)
begin
  if GF32Colour and (GF32Scale > 1) then Div_ := GF32Scale else Div_ := 1; (* compose2 *)
  Result := nil;
  SetLength(Result, Count * 2);
  for I := 0 to Count - 1 do
  begin
    C := (Cardinal(Buf[I * 4]) shl 24) or (Cardinal(Buf[I * 4 + 1]) shl 16) or
      (Cardinal(Buf[I * 4 + 2]) shl 8) or Buf[I * 4 + 3];
    Move(C, F, 4);
    if GF32Colour and (F < 1e30) then (* compose2 *)
      if GF32InMerged then
      begin
        if F > GF32MaxMerged then GF32MaxMerged := F;
      end
      else if F > GF32Max then GF32Max := F;
    if Div_ > 1 then F := F / Div_; (* compose2 *)
    if not (F > 0) then V := 0           (* also NaN *)
    else if F >= 1 then V := 65535
    else V := Round(F * 65535);
    Result[I * 2] := V shr 8;
    Result[I * 2 + 1] := V and $FF;
  end;
end;

(* ZIP with prediction: the running sum of each row *)
procedure UndoPrediction(var Buf: TBytes; W, H, Bps: Integer);
var
  X, Y, I, V, RowB: Integer;
  Tmp: TBytes;
begin
  RowB := W * Bps;
  if Bps = 1 then
  begin
    for Y := 0 to H - 1 do
      for X := 1 to W - 1 do
        Buf[Y * RowB + X] := Byte(Buf[Y * RowB + X] + Buf[Y * RowB + X - 1]);
  end
  else if Bps = 2 then
  begin
    for Y := 0 to H - 1 do
      for X := 1 to W - 1 do
      begin
        I := Y * RowB + X * 2;
        V := ((Integer(Buf[I]) shl 8) or Buf[I + 1]) + ((Integer(Buf[I - 2]) shl 8) or Buf[I - 1]);
        Buf[I] := (V shr 8) and $FF;
        Buf[I + 1] := V and $FF;
      end;
  end
  else if Bps = 4 then
  begin
    (* each row: the four byte planes one after the other, summed as one
       run of 4W bytes, then interleaved back *)
    SetLength(Tmp, RowB);
    for Y := 0 to H - 1 do
    begin
      for X := 1 to RowB - 1 do
        Buf[Y * RowB + X] := Byte(Buf[Y * RowB + X] + Buf[Y * RowB + X - 1]);
      Move(Buf[Y * RowB], Tmp[0], RowB);
      for X := 0 to W - 1 do
        for I := 0 to 3 do
          Buf[Y * RowB + X * 4 + I] := Tmp[I * W + X];
    end;
  end
  else
    Fail('PSD: unsupported prediction depth');
end;

(* 1-bit rows (1 = black) -> 0 / 255 samples *)
function BitsToPlane(const Buf: TBytes; W, H: Integer): TBytes;
var
  X, Y, RowB: Integer;
begin
  RowB := (W + 7) div 8;
  Result := nil;
  SetLength(Result, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if (Buf[Y * RowB + X shr 3] and ($80 shr (X and 7))) <> 0 then
        Result[Y * W + X] := 0
      else
        Result[Y * W + X] := 255;
end;

function RowBytes(W, Bps: Integer): Integer;
begin
  if Bps = 0 then Result := (W + 7) div 8 else Result := W * Bps;
end;

(* the samples of one channel as 8-bit plane + (16 / 32-bit) 16-bit plane *)
procedure FinishPlane(const Buf: TBytes; W, H, Bps: Integer; out P8, Raw16: TBytes);
begin
  Raw16 := nil;
  case Bps of
    0: P8 := BitsToPlane(Buf, W, H);
    4:
      begin
        Raw16 := FloatTo16(Buf, W * H);
        P8 := ToPlane8(Raw16, W * H, 2);
      end;
  else
    begin
      P8 := ToPlane8(Buf, W * H, Bps);
      if Bps = 2 then Raw16 := Buf;
    end;
  end;
end;

(* Decodes channel data whose compression word is at R.P and which ends at
   R.P + Len. Bps: 0 = 1 bit, 1, 2 or 4 (float) bytes per sample. *)
function DecodeChannel(var R: TRd; Len, W, H, Bps: Integer; out Raw16: TBytes): TBytes;
var
  Comp, Y, RowB, Sum, CntB: Integer;
  Counts: TIntArray;
  Buf: TBytes;
  Total, Stop: Int64;
begin
  Result := nil;
  Raw16 := nil;
  Stop := Int64(R.P) + Len;
  if Stop > R.Lim then Fail('PSD: channel data exceeds file size');
  if Len < 2 then
  begin
    if (W > 0) and (H > 0) then Fail('PSD: channel data missing');
    Skip(R, Len);
    Exit;
  end;
  Comp := U16(R);
  if (W <= 0) or (H <= 0) then
  begin
    R.P := Integer(Stop);
    Exit;
  end;
  RowB := RowBytes(W, Bps);
  Total := Int64(RowB) * H;
  if Total > MaxInt - 16 then Fail('PSD: channel too large');
  if R.Big then CntB := 4 else CntB := 2;
  case Comp of
    0:
      begin
        if Total > Len - 2 then Fail('PSD: raw channel data too short');
        SetLength(Buf, Total);
        Move(R.D[R.P], Buf[0], Total);
      end;
    1:
      begin
        (* minimum PackBits size: 2 bytes per 128 output bytes, per row *)
        if Int64(H) * CntB + Int64(H) * 2 * ((RowB + 127) div 128) > Len - 2 then
          Fail('PSD: RLE channel data too short');
        SetLength(Counts, H);
        Sum := 0;
        for Y := 0 to H - 1 do
        begin
          if R.Big then Counts[Y] := Integer(U32(R) and $7FFFFFFF) else Counts[Y] := U16(R);
          if Counts[Y] > Len then Fail('PSD: bad RLE byte count');
          Inc(Sum, Counts[Y]);
          if Sum > Len then Fail('PSD: RLE byte counts exceed channel size');
        end;
        if Int64(R.P) + Sum > Stop then Fail('PSD: RLE byte counts exceed channel size');
        SetLength(Buf, Total);
        for Y := 0 to H - 1 do
        begin
          UnpackRow(R.D, R.P, Counts[Y], Buf, Y * RowB, RowB);
          Inc(R.P, Counts[Y]);
        end;
      end;
    2, 3:
      begin
        if Total > Int64(Len - 2) * 1040 + 4096 then Fail('PSD: ZIP channel data too short');
        Buf := ZDecompressBuf(R.D, R.P, Len - 2, Integer(Total), False);
        if Length(Buf) < Total then Fail('PSD: ZIP channel data too short');
        if Comp = 3 then UndoPrediction(Buf, W, H, Max(Bps, 1));
      end;
  else
    Fail('PSD: unknown channel compression ' + IntToStr(Comp));
  end;
  FinishPlane(Buf, W, H, Bps, Result, Raw16);
  R.P := Integer(Stop);
end;

(* ---------------- layer info ---------------- *)

function BlendRangesDefault(const D: TBytes; P, Len: Integer): Boolean;
var
  I: Integer;
begin
  Result := True;
  I := 0;
  while I + 4 <= Len do
  begin
    if (D[P + I] <> 0) or (D[P + I + 1] <> 0) or (D[P + I + 2] <> 255) or (D[P + I + 3] <> 255) then
    begin
      Result := False;
      Exit;
    end;
    Inc(I, 4);
  end;
end;

function HasChannel(const L: TPsdLayer; Id: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to L.NCh - 1 do
    if L.ChId[I] = Id then Result := True;
end;

function ReadLayerRecord(var R: TRd): TPsdLayer;
var
  I, ExtraLen, ExtraEnd, MLen, MEnd, BLen, NLen, BlkLen, BlkEnd, N, K, FillOp, Big8: Integer;
  Sig, Key: string;
  W: Integer;
  US: UnicodeString;
  HasEffects, IsFill, HasVector, Special, Keep: Boolean;
  FxOfs, FxLen, FOpOfs, FOpLen: Integer;
  FOpSig: string;
begin
  FOpOfs := 0;
  FOpLen := -1;
  FOpSig := '8BIM';
  Result.FxBlocks := nil; (* fxpsd *)
  Result.FxFill := 255;   (* fxpsd *)
  Result.Top := I32(R);
  Result.Left := I32(R);
  Result.Bottom := I32(R);
  Result.Right := I32(R);
  (* an empty layer may be stored with bottom above top: treat it as empty *)
  if Int64(Result.Bottom) < Result.Top then Result.Bottom := Result.Top;
  if Int64(Result.Right) < Result.Left then Result.Right := Result.Left;
  if (Int64(Result.Bottom) - Result.Top > MaxDim(R)) or (Int64(Result.Right) - Result.Left > MaxDim(R)) then
    Fail('PSD: bad layer bounds');
  Result.NCh := U16(R);
  if Result.NCh > 56 then Fail('PSD: too many channels in layer');
  SetLength(Result.ChId, Result.NCh);
  SetLength(Result.ChLen, Result.NCh);
  SetLength(Result.Planes, Result.NCh);
  SetLength(Result.Planes16, Result.NCh);
  for I := 0 to Result.NCh - 1 do
  begin
    Result.ChId[I] := I16(R);
    Result.ChLen[I] := LenV(R);
  end;
  Sig := Key4(R);
  if Sig <> '8BIM' then Fail('PSD: bad layer record signature');
  Result.Blend := Key4(R);
  Result.Opacity := U8(R);
  Result.Clipping := U8(R);
  Result.Flags := U8(R);
  U8(R); (* filler *)
  ExtraLen := Len32(R);
  ExtraEnd := R.P + ExtraLen;
  Result.HasMask := False;
  Result.MTop := 0;
  Result.MLeft := 0;
  Result.MBottom := 0;
  Result.MRight := 0;
  Result.MDefault := 0;
  Result.MFlags := 0;
  Result.HasReal := False;
  Result.RTop := 0;
  Result.RLeft := 0;
  Result.RBottom := 0;
  Result.RRight := 0;
  Result.RDefault := 0;
  Result.RFlags := 0;
  Result.Section := 0;
  Result.SectBlend := '';
  Result.Name := '';
  Result.Keep := nil;
  Result.Kind := PsdKindPixels;
  Result.IsFill := False;
  Result.AdjKey := '';
  Result.AdjData := nil;
  Result.Reasons := '';
  (* ---- vecshape ---- *)
  Result.MParams := 0;
  Result.UDens := 255;
  Result.VDens := 255;
  Result.UFeat := 0;
  Result.VFeat := 0;
  Result.VecMasked := False;
  Result.NoPixFill := False;
  Result.Artb := nil; (* shapemask *)
  Result.Frgb := nil; (* frame12 *)
  (* ---- end vecshape ---- *)
  (* layer mask data: rect, default colour, flags; with a real user mask
     (channel -3) its flags, default and rect follow; then the mask
     parameters when flag bit 4 is set *)
  MLen := Len32(R);
  if MLen > ExtraEnd - R.P then Fail('PSD: bad layer mask data');
  MEnd := R.P + MLen;
  if MLen >= 18 then
  begin
    Result.MTop := I32(R);
    Result.MLeft := I32(R);
    Result.MBottom := I32(R);
    Result.MRight := I32(R);
    Result.MDefault := U8(R);
    Result.MFlags := U8(R);
    Result.HasMask := HasChannel(Result, -2);
    if (MLen >= 36) and HasChannel(Result, -3) then
    begin
      Result.RFlags := U8(R);
      Result.RDefault := U8(R);
      Result.RTop := I32(R);
      Result.RLeft := I32(R);
      Result.RBottom := I32(R);
      Result.RRight := I32(R);
      Result.HasReal := True;
    end;
    (* ---- vecshape ---- the mask parameters, named below unless the
       vector mask draws them (ImgVecMask) *)
    if ((Result.MFlags and 16) <> 0) and (R.P < MEnd) then
    begin
      Result.MParams := U8(R);
      if ((Result.MParams and 1) <> 0) and (R.P + 1 <= MEnd) then Result.UDens := U8(R);
      if ((Result.MParams and 2) <> 0) and (R.P + 8 <= MEnd) then Result.UFeat := PsdF64(R);
      if ((Result.MParams and 4) <> 0) and (R.P + 1 <= MEnd) then Result.VDens := U8(R);
      if ((Result.MParams and 8) <> 0) and (R.P + 8 <= MEnd) then Result.VFeat := PsdF64(R);
    end;
    (* ---- end vecshape ---- *)
  end;
  R.P := MEnd;
  (* blending ranges *)
  BLen := Len32(R);
  if BLen > ExtraEnd - R.P then Fail('PSD: bad blending ranges');
  if not BlendRangesDefault(R.D, R.P, BLen) then PsdAddReason(Result.Reasons, '"Blend If" ranges');
  Skip(R, BLen);
  (* Pascal name, padded to 4 *)
  if R.P < ExtraEnd then
  begin
    NLen := U8(R);
    if NLen > ExtraEnd - R.P then Fail('PSD: bad layer name');
    US := '';
    for I := 0 to NLen - 1 do US := US + WideChar(R.D[R.P + I]); (* Latin-1 *)
    Result.Name := UniToStr(US);
    Skip(R, ((NLen + 1 + 3) and not 3) - 1);
  end;
  (* additional layer information *)
  HasEffects := False;
  IsFill := False;
  HasVector := False;
  FillOp := 255;
  FxOfs := 0;
  FxLen := 0;
  while R.P + 12 <= ExtraEnd do
  begin
    Sig := Key4(R);
    if (Sig <> '8BIM') and (Sig <> '8B64') then Break;
    Key := Key4(R);
    if R.Big and PsdIsBigKey(Key) then Big8 := 1 else Big8 := 0;
    if Big8 = 1 then
    begin
      if U32(R) <> 0 then Fail('PSD: block too large');
    end;
    BlkLen := Len32(R);
    BlkEnd := R.P + BlkLen;
    if BlkEnd > ExtraEnd then Fail('PSD: bad additional layer info');
    Keep := True;
    if (Key = 'luni') and (BlkLen >= 4) then
    begin
      N := Integer(U32(R));
      if (N < 0) or (Int64(N) * 2 > BlkEnd - R.P) then Fail('PSD: bad unicode name');
      US := '';
      for K := 0 to N - 1 do
      begin
        W := U16(R);
        if W <> 0 then US := US + WideChar(W);
      end;
      Result.Name := UniToStr(US);
      Keep := False;
    end
    else if (Key = 'lsct') or (Key = 'lsdk') then
    begin
      if BlkLen >= 4 then Result.Section := Integer(U32(R));
      if (BlkLen >= 12) and (Key4(R) = '8BIM') then Result.SectBlend := Key4(R);
      Keep := False;
    end
    else if PsdIsAdjustmentKey(Key) then
    begin
      Result.AdjKey := Key;
      Result.AdjData := Copy(R.D, R.P, BlkLen);
    end
    (* ---- labmix ---- written by FMXPaint (ImgWorkSpaceAdj) *)
    else if Key = 'fxWS' then
    begin
      Result.WsAdj := Copy(R.D, R.P, BlkLen);
      Keep := False;
    end
    (* ---- end labmix ---- *)
    else if Key = 'TySh' then Result.Kind := PsdKindText
    else if (Key = 'SoLd') or (Key = 'PlLd') or (Key = 'SoLE') then
    begin
      Result.Kind := PsdKindSmart;
      (* smartadj: the smart filter reasons come from PsdSmartImport
         (ImgSmartObj), which names the filter or draws them *)
    end
    else if (Key = 'SoCo') or (Key = 'GdFl') or (Key = 'PtFl') or (Key = 'vscg') then
    begin
      IsFill := True;
      if Result.Kind = PsdKindPixels then Result.Kind := PsdKindFill;
    end
    else if (Key = 'vmsk') or (Key = 'vsms') then HasVector := True
    else if (Key = 'lfx2') or (Key = 'lmfx') then
    begin
      if PsdDescBool(R.D, R.P, BlkLen, 'masterFXSwitch', True) and
        PsdDescAnyBoolTrue(R.D, R.P, BlkLen, 'enab') then HasEffects := True;
    end
    (* ---- fxpsd ---- 'lfxs': an older spelling of 'lfx2' *)
    else if (Key = 'lfxs') and PsdDescBool(R.D, R.P, BlkLen, 'masterFXSwitch', True) and
      PsdDescAnyBoolTrue(R.D, R.P, BlkLen, 'enab') then HasEffects := True
    (* ---- end fxpsd ---- *)
    else if Key = 'lrFX' then
    begin
      FxOfs := R.P;
      FxLen := BlkLen;
    end
    else if (Key = 'iOpa') and (BlkLen >= 1) then
    begin
      FillOp := R.D[R.P];
      FOpSig := Sig;
      FOpOfs := R.P;
      FOpLen := BlkLen;
      Keep := False; (* added back below unless folded into the opacity *)
    end
    (* ---- blendopt ---- 'knko', 'clbl', 'infx', 'tsly' stay with the
       layer's blocks; ImgBlendOpts reads them (PsdBlendOptsAttach) *)
    (* ---- shapemask ---- artboards (ImgArtboard) *)
    else if PsdIsArtboardKey(Key) then
    begin
      PsdKeepAdd(Result.Artb, Sig, Key, R.D, R.P, BlkLen);
      Keep := False;
    end
    (* ---- end shapemask ---- *)
    (* ---- frame12 ---- a frame (ImgFrame) *)
    else if Key = 'frgb' then
    begin
      PsdKeepAdd(Result.Frgb, Sig, Key, R.D, R.P, BlkLen);
      Keep := False;
    end
    (* ---- end frame12 ---- *)
    else if (Key = 'Lr16') or (Key = 'Lr32') or (Key = 'Layr') then Keep := False;
    (* ---- fxpsd ---- effect blocks go to the object's effects *)
    if PsdFxIsFxKey(Key) then
    begin
      PsdKeepAdd(Result.FxBlocks, Sig, Key, R.D, R.P, BlkLen);
      Keep := False;
    end;
    (* ---- end fxpsd ---- *)
    if Keep then PsdKeepAdd(Result.Keep, Sig, Key, R.D, R.P, BlkLen);
    R.P := BlkEnd;
  end;
  R.P := ExtraEnd;
  (* old-style effects only *)
  if (FxLen > 0) and not HasEffects and (Result.Kind <> PsdKindFill) then
    if not PsdKeepHas(Result.Keep, 'lfx2') then HasEffects := FxLen > 8;
  (* fxpsd: effects are drawn (ImgLayerFx); what is drawn differently is
     named when they are attached *)
  if FillOp < 255 then
  begin
    (* ---- blendopt ---- fill opacity is the object's own (ImgBlendOpts:
       the compositor draws it, the special modes their way); an
       adjustment layer's is plain opacity *)
    Special := Result.Blend = 'hMix';
    if Result.AdjKey <> '' then
    begin
      Result.Opacity := (Result.Opacity * FillOp + 127) div 255;
      FOpLen := -1;
    end
    else
    begin
      if Special then PsdAddReason(Result.Reasons, 'fill opacity (Hard Mix)');
      Result.FxFill := FillOp;
      FOpLen := -1;
    end;
    (* ---- end blendopt ---- *)
    if FOpLen >= 0 then PsdKeepAdd(Result.Keep, FOpSig, 'iOpa', R.D, FOpOfs, FOpLen);
  end;
  Result.IsFill := IsFill;
  (* ---- vecshape ---- vector masks are drawn (ImgVecMask), with their
     density and feather and the user mask's beside them; adjustments keep
     Photoshop's rendering of theirs. Fill and shape layers stored without
     pixels are drawn from their path and fill (ImgVecFill); the reason is
     named when that cannot be done. *)
  Result.VecMasked := HasVector and not IsFill and (Result.AdjKey = '') and (Result.Section <> 3);
  if HasVector and not IsFill and not Result.VecMasked and not Result.HasReal and not Result.HasMask then
    PsdAddReason(Result.Reasons, 'vector masks');
  (* ---- maskfeather ---- the user mask's density and feather are the
     raster mask's own (ImgMaskFx; named below when the layer gets no
     mask); a vector mask's need the path drawn *)
  (* ---- shapemask ---- a shape's own path draws them (ImgVecFill;
     named when it cannot: PsdShapeMaskSetup) *)
  if ((Result.MParams and 12) <> 0) and not Result.VecMasked and
    not (IsFill and HasVector and (Result.AdjKey = '') and (Result.Section = 0)) and
    not (HasVector and (Result.AdjKey <> '')) (* lab15: ImgAdjVecMask draws it *) then
    PsdAddReason(Result.Reasons, 'vector mask density or feather of shape layers and adjustments');
  (* shapemask: an adjustment's mask has them (PsdAdjMaskSetup) *)
  (* ---- end maskfeather ---- *)
  if IsFill and (Result.AdjKey = '') and
    ((Result.Right - Result.Left <= 0) or (Result.Bottom - Result.Top <= 0)) then
    Result.NoPixFill := True;
  if IsFill and (Result.AdjKey = '') and PsdVecFillRedrawAll then Result.NoPixFill := True; (* pat11 *)
  (* ---- end vecshape ---- *)
  if Result.Blend = 'diss' then PsdAddReason(Result.Reasons, 'Dissolve (its pattern differs)');
  if (Result.Section = 0) and (Result.AdjKey = '') and not PsdKnownBlendKey(Result.Blend) then
    PsdAddReason(Result.Reasons, 'blend mode ' + Result.Blend);
end;

procedure ReadLayerInfo(var R: TRd; Bps: Integer; var Layers: TPsdLayerArray; out MergedAlpha: Boolean);
var
  Count, I, J, W, H: Integer;
  Id: Integer;
begin
  Count := I16(R);
  MergedAlpha := Count < 0;
  Count := Abs(Count);
  SetLength(Layers, Count);
  for I := 0 to Count - 1 do
    Layers[I] := ReadLayerRecord(R);
  for I := 0 to Count - 1 do
    for J := 0 to Layers[I].NCh - 1 do
    begin
      Id := Layers[I].ChId[J];
      if Id = -2 then
      begin
        W := Layers[I].MRight - Layers[I].MLeft;
        H := Layers[I].MBottom - Layers[I].MTop;
      end
      else if Id = -3 then
      begin
        W := Layers[I].RRight - Layers[I].RLeft;
        H := Layers[I].RBottom - Layers[I].RTop;
        if not Layers[I].HasReal then
        begin
          W := 0;
          H := 0;
        end;
      end
      else if Id < -1 then
      begin
        Skip(R, Layers[I].ChLen[J]);
        Continue;
      end
      else
      begin
        W := Layers[I].Right - Layers[I].Left;
        H := Layers[I].Bottom - Layers[I].Top;
      end;
      if (Id <= -2) and ((W <= 0) or (H <= 0) or (W > MaxDim(R)) or (H > MaxDim(R))) then
      begin
        Skip(R, Layers[I].ChLen[J]);
        if Id = -2 then Layers[I].HasMask := False else Layers[I].HasReal := False;
        Continue;
      end;
      GF32Colour := (Id >= 0) and (Id < 3); (* compose2 *)
      if GF32Colour then GF32Layers := True; (* compose2 *)
      Layers[I].Planes[J] := DecodeChannel(R, Layers[I].ChLen[J], W, H, Bps, Layers[I].Planes16[J]);
      GF32Colour := False; (* compose2 *)
    end;
end;

function FindPlane(const L: TPsdLayer; Id: Integer): Integer;
var
  I: Integer;
begin
  for I := 0 to L.NCh - 1 do
    if (L.ChId[I] = Id) and (Length(L.Planes[I]) > 0) then Exit(I);
  Result := -1;
end;

function BE16(const B: TBytes; I: Integer): Integer; inline;
begin
  Result := (Integer(B[I * 2]) shl 8) or B[I * 2 + 1];
end;

(* ---- cmykdata ---- a CMYK layer's own C, M, Y, K channels (before they
   are converted to RGB), nil when it has not all four *)
function PsdCmykCapture(const L: TPsdLayer; Depth: Integer): TCmykPlane;
var
  P8, P16: TCmykPlanes;
  C, Idx: Integer;
begin
  Result := nil;
  SetLength(P8, 4);
  SetLength(P16, 4);
  for C := 0 to 3 do
  begin
    Idx := FindPlane(L, C);
    if Idx < 0 then Exit;
    P8[C] := L.Planes[Idx];
    if Depth = 16 then P16[C] := L.Planes16[Idx] else P16[C] := nil;
  end;
  if Depth <> 16 then P16 := nil;
  Result := CmykPlaneFromPsd(P8, P16, L.Right - L.Left, L.Bottom - L.Top);
end;
(* ---- end cmykdata ---- *)

(* ---- lab13 ---- a Lab layer's own L, a, b channels (before they are
   converted to RGB), nil when it has not all three *)
function PsdLabCapture(const L: TPsdLayer; Depth: Integer): TLabPlane;
var
  P8, P16: TLabPlaneBytes;
  C, Idx: Integer;
begin
  Result := nil;
  SetLength(P8, 3);
  SetLength(P16, 3);
  for C := 0 to 2 do
  begin
    Idx := FindPlane(L, C);
    if Idx < 0 then Exit;
    P8[C] := L.Planes[Idx];
    if Depth = 16 then P16[C] := L.Planes16[Idx] else P16[C] := nil;
  end;
  if Depth <> 16 then P16 := nil;
  Result := LabPlaneFromPsd(P8, P16, L.Right - L.Left, L.Bottom - L.Top);
end;
(* ---- end lab13 ---- *)

(* the colour channels of a layer -> RGB (ids 0, 1, 2) or grey (id 0) *)
function ConvertLayerColour(var L: TPsdLayer; Mode, Depth, NColor: Integer; const Icc: TBytes): Integer;
var
  P8, P16: TPsdPlanes;
  Idx: TIntArray;
  C, N: Integer;
begin
  N := (L.Right - L.Left) * (L.Bottom - L.Top);
  if Mode = 3 then NColor := 3;
  SetLength(P8, NColor);
  SetLength(P16, NColor);
  SetLength(Idx, NColor);
  Result := 3;
  if Mode in [3, 4, 9] then Result := 3 else Result := 1;
  if N <= 0 then Exit;
  for C := 0 to NColor - 1 do
  begin
    Idx[C] := FindPlane(L, C);
    if Idx[C] < 0 then Exit; (* a missing colour channel: taken as zeros *)
    P8[C] := L.Planes[Idx[C]];
    P16[C] := L.Planes16[Idx[C]];
  end;
  Result := PsdConvertColour(Mode, Depth, P8, P16, NColor, N, Icc);
  for C := 0 to Min(Result, NColor) - 1 do
  begin
    L.Planes[Idx[C]] := P8[C];
    L.Planes16[Idx[C]] := P16[C];
  end;
  for C := Result to NColor - 1 do
  begin
    L.Planes[Idx[C]] := nil;
    L.Planes16[Idx[C]] := nil;
  end;
end;

(* the editable mask of a layer: the user mask (-2), else the real mask (-3) *)
(* ---- maskfeather ---- the layer's user mask can hide something (a
   mask that reveals all needs no density or feather) *)
function PsdUserMaskHides(const L: TPsdLayer): Boolean;
begin
  (* with a mask rendered from the vector mask, the real user mask's
     fields (no channel: nothing stored) *)
  if L.HasReal or ((L.MFlags and 8) <> 0) then
    Result := (L.RDefault = 0) or ((L.RRight > L.RLeft) and (L.RBottom > L.RTop))
  else
    Result := (L.MDefault = 0) or ((L.MRight > L.MLeft) and (L.MBottom > L.MTop));
end;
(* ---- end maskfeather ---- *)

function LayerMaskOf(const L: TPsdLayer): TLayerMask;
var
  PM, W, H: Integer;
  Def, Fl: Byte;
  R: TIntRect;
begin
  Result := nil;
  PM := -1;
  if L.HasMask then PM := FindPlane(L, -2);
  (* a mask Photoshop rendered from the vector mask of a fill or shape
     layer: its pixels already have that shape *)
  if (PM >= 0) and ((L.MFlags and 8) <> 0) and (L.HasReal or L.IsFill) then PM := -1;
  (* ---- vecshape ---- the vector mask is drawn itself: its rendering is
     not the user mask *)
  if (PM >= 0) and ((L.MFlags and 8) <> 0) and L.VecMasked then PM := -1;
  (* ---- end vecshape ---- *)
  if PM >= 0 then
  begin
    R := IntRect(L.MLeft, L.MTop, L.MRight, L.MBottom);
    Def := L.MDefault;
    Fl := L.MFlags;
  end
  else
  begin
    if L.HasReal then PM := FindPlane(L, -3);
    if PM < 0 then Exit;
    R := IntRect(L.RLeft, L.RTop, L.RRight, L.RBottom);
    Def := L.RDefault;
    (* ---- fxpsd ---- the real mask's own flags say whether it is on *)
    Fl := L.RFlags;
    (* ---- end fxpsd ---- *)
  end;
  W := R.Right - R.Left;
  H := R.Bottom - R.Top;
  if Length(L.Planes[PM]) < W * H then Exit;
  if Def <> 0 then Def := 255;
  Result := MakeLayerMask(L.Planes[PM], R, Def);
  Result.Enabled := (Fl and 2) = 0;
  Result.Linked := (Fl and 1) = 0;
  Result.OwnerLeft := L.Left;
  Result.OwnerTop := L.Top;
end;

(* ---- lab15 ---- an adjustment's vector mask drawn from its path *)
function PsdAdjVecWanted(const L: TPsdLayer): Boolean;
var
  M: TLayerMask;
begin
  Result := PsdKeepHas(L.Keep, 'vmsk') or PsdKeepHas(L.Keep, 'vsms');
  if not Result then Exit;
  (* the density or feather; both masks (the real one beside the
     rendering, or a user mask that is not a rendering: Photoshop's 16-bit
     files); or no rendering of the path *)
  if ((L.MParams and 12) <> 0) or L.HasReal or ((L.MFlags and 8) = 0) then Exit;
  M := LayerMaskOf(L);
  Result := M = nil;
  M.Free;
end;

function PsdAdjVecDraw(A: TAdjustmentObject; var L: TPsdLayer; DocW, DocH: Integer): Boolean;
var
  U: TLayerMask;
begin
  U := nil;
  (* the user mask: the real one beside Photoshop's rendering of the path *)
  if L.HasReal or ((L.MFlags and 8) = 0) then U := LayerMaskOf(L);
  try
    if U <> nil then
    begin
      if (L.MParams and 1) <> 0 then U.Density := EnsureRange(L.UDens, 0, 255);
      if ((L.MParams and 2) <> 0) and not IsNan(L.UFeat) and (L.UFeat > 0) then
        U.Feather := Min(L.UFeat, 1000);
    end;
    if (L.MParams and 4) <> 0 then
      Result := PsdAdjVecMaskBuild(A, L.Keep, U, L.VDens, L.VFeat, DocW, DocH)
    else
      Result := PsdAdjVecMaskBuild(A, L.Keep, U, 255, L.VFeat * Ord((L.MParams and 8) <> 0), DocW, DocH);
  finally
    U.Free;
  end;
end;
(* ---- end lab15 ---- *)

function LayerToObject(const L: TPsdLayer; IsRGB: Boolean; Index: Integer): TImgObject;
var
  W, H, X, Y, I, PR, PG, PB, PA: Integer;
  P: PPixel;
  Hi: TRaster16;
  Q: PPixel16;
  Has16: Boolean;
begin
  W := L.Right - L.Left;
  H := L.Bottom - L.Top;
  if L.Name <> '' then
    Result := TImgObject.Create(L.Name, Max(W, 1), Max(H, 1))
  else
    Result := TImgObject.Create('Layer ' + IntToStr(Index + 1), Max(W, 1), Max(H, 1));
  try
    Result.Left := L.Left;
    Result.Top := L.Top;
    Result.Opacity := L.Opacity;
    Result.Visible := (L.Flags and 2) = 0;
    Result.BlendMode := PsdKeyToBlend(L.Blend);
    if Result.BlendMode = bmPassThrough then Result.BlendMode := bmNormal;
    if (W = 0) or (H = 0) then Exit; (* empty layer: 1x1 transparent *)
    PR := FindPlane(L, 0);
    if IsRGB then
    begin
      PG := FindPlane(L, 1);
      PB := FindPlane(L, 2);
    end
    else
    begin
      PG := PR;
      PB := PR;
    end;
    PA := FindPlane(L, -1);
    for Y := 0 to H - 1 do
    begin
      P := Result.Raster.PixelPtr(0, Y);
      for X := 0 to W - 1 do
      begin
        I := Y * W + X;
        if PR >= 0 then P^.R := L.Planes[PR][I] else P^.R := 0;
        if PG >= 0 then P^.G := L.Planes[PG][I] else P^.G := 0;
        if PB >= 0 then P^.B := L.Planes[PB][I] else P^.B := 0;
        if PA >= 0 then P^.A := L.Planes[PA][I] else P^.A := 255;
        Inc(P);
      end;
    end;
    (* ---- hibit: the same layer at 16 bits ---- *)
    Has16 := (PR >= 0) and (Length(L.Planes16[PR]) >= W * H * 2);
    if Has16 then
    begin
      Hi := TRaster16.Create(W, H);
      Result.Hi := Hi;
      for Y := 0 to H - 1 do
      begin
        Q := Hi.PixelPtr(0, Y);
        for X := 0 to W - 1 do
        begin
          I := Y * W + X;
          Q^.R := BE16(L.Planes16[PR], I);
          if (PG >= 0) and (Length(L.Planes16[PG]) >= W * H * 2) then Q^.G := BE16(L.Planes16[PG], I) else Q^.G := Q^.R;
          if (PB >= 0) and (Length(L.Planes16[PB]) >= W * H * 2) then Q^.B := BE16(L.Planes16[PB], I) else Q^.B := Q^.R;
          if (PA >= 0) and (Length(L.Planes16[PA]) >= W * H * 2) then Q^.A := BE16(L.Planes16[PA], I)
          else if PA >= 0 then Q^.A := L.Planes[PA][I] * 257
          else Q^.A := 65535;
          Inc(Q);
        end;
      end;
      HiUpdateProxy(Result);
    end;
  except
    Result.Free;
    raise;
  end;
end;

(* an adjustment layer, or a placeholder for one this program does not have *)
function AdjustLayerToObject(const L: TPsdLayer; DocW, DocH: Integer; out Reason: string): TImgObject;
var
  P: TAdjustParams;
  Exact: Boolean;
  A: TAdjustmentObject;
  M: TLayerMask;
  X, Y: Integer;
  V: Byte;
  MR: TIntRect;
begin
  Reason := '';
  if PsdReadAdjustment(L.AdjKey, L.AdjData, 0, Length(L.AdjData), P, Exact) then
  begin
    if not Exact then Reason := 'adjustment options (' + AdjustKindNames[P.Kind] + ')';
    A := TAdjustmentObject.CreateAdjust(L.Name, 0, 0, P);
    Result := A;
    M := LayerMaskOf(L);
    (* ---- adj11 ---- a disabled mask (Shift-click in Photoshop) hides
       nothing: the adjustment covers the whole image *)
    if (M <> nil) and not M.Enabled then FreeAndNil(M);
    (* ---- end adj11 ---- *)
    if M <> nil then
    begin
      (* the adjustment's own raster is its mask (white outside it): a mask
         whose outside is black covers the whole image *)
      MR := M.DocRect;
      if M.DefaultColor <> 255 then MR := UnionIntRect(MR, IntRect(0, 0, DocW, DocH));
      A.Raster.SetSize(Max(1, RectWidth(MR)), Max(1, RectHeight(MR)));
      for Y := 0 to A.Raster.Height - 1 do
        for X := 0 to A.Raster.Width - 1 do
        begin
          V := M.ValueAt(X + MR.Left, Y + MR.Top);
          A.Raster[X, Y] := MakePixel(V, V, V, 255);
        end;
      A.Left := MR.Left;
      A.Top := MR.Top;
      M.Free;
    end
    else
    begin
      A.Raster.SetSize(DocW, DocH);
      A.Raster.Clear(clWhitePx);
    end;
  end
  else
  begin
    Reason := 'adjustment layers this program does not have';
    Result := TImgObject.Create(L.Name, 0, 0);
    Result.PsdKind := PsdKindOther;
  end;
  Result.Opacity := L.Opacity;
  Result.Visible := (L.Flags and 2) = 0;
  Result.BlendMode := PsdKeyToBlend(L.Blend);
  if Result.BlendMode = bmPassThrough then Result.BlendMode := bmNormal;
end;

function Unmatte16(C, A: Integer): Word;
var
  V: Int64;
begin
  V := ((Int64(C) - (65535 - A)) * 65535 + A div 2) div A;
  if V < 0 then V := 0;
  if V > 65535 then V := 65535;
  Result := V;
end;

(* ---------------- merged image ---------------- *)

function HasSoftEdges(R: TRaster): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 0 to R.Width * R.Height - 1 do
    if (R.Data[I].A > 0) and (R.Data[I].A < 255) then Exit;
  Result := False;
end;

procedure ReadMerged(var R: TRd; Channels, W, H, Bps: Integer; out Planes, Planes16: TBytesArray);
var
  Comp, I, J, RowB, CntB: Integer;
  Counts: TIntArray;
  Buf, All: TBytes;
  Total: Int64;
begin
  Planes := nil;
  Planes16 := nil;
  SetLength(Planes, Channels);
  SetLength(Planes16, Channels);
  RowB := RowBytes(W, Bps);
  Total := Int64(RowB) * H;
  if Total * Channels > MaxInt - 16 then Fail('PSD: merged image too large');
  if R.Big then CntB := 4 else CntB := 2;
  Comp := U16(R);
  case Comp of
    0:
      for I := 0 to Channels - 1 do
      begin
        Need(R, Total);
        SetLength(Buf, Total);
        Move(R.D[R.P], Buf[0], Total);
        Inc(R.P, Integer(Total));
        GF32Colour := I < GF32NColour; (* compose2 *)
        FinishPlane(Buf, W, H, Bps, Planes[I], Planes16[I]);
        Buf := nil;
      end;
    1:
      begin
        Need(R, Int64(Channels) * H * CntB);
        SetLength(Counts, Channels * H);
        for I := 0 to Channels * H - 1 do
          if R.Big then Counts[I] := Integer(U32(R) and $7FFFFFFF) else Counts[I] := U16(R);
        for I := 0 to Channels - 1 do
        begin
          SetLength(Buf, Total);
          for J := 0 to H - 1 do
          begin
            Need(R, Counts[I * H + J]);
            UnpackRow(R.D, R.P, Counts[I * H + J], Buf, J * RowB, RowB);
            Inc(R.P, Counts[I * H + J]);
          end;
          GF32Colour := I < GF32NColour; (* compose2 *)
        FinishPlane(Buf, W, H, Bps, Planes[I], Planes16[I]);
          Buf := nil;
        end;
      end;
    2, 3:
      begin
        All := ZDecompressBuf(R.D, R.P, R.Lim - R.P, Integer(Total * Channels), False);
        if Length(All) < Total * Channels then Fail('PSD: merged image data too short');
        if Comp = 3 then UndoPrediction(All, W, H * Channels, Max(Bps, 1));
        for I := 0 to Channels - 1 do
        begin
          Buf := Copy(All, Integer(Int64(I) * Total), Integer(Total));
          GF32Colour := I < GF32NColour; (* compose2 *)
        FinishPlane(Buf, W, H, Bps, Planes[I], Planes16[I]);
        end;
      end;
  else
    Fail('PSD: unknown compression of the merged image');
  end;
end;

(* the merged image (planes already converted to RGB / grey) as an object *)
function MergedToObject(const Planes, Planes16: TBytesArray; W, H, NOut, NAlpha: Integer;
  Mode: Integer; const Pal: array of Byte; Unmatted: Boolean = False): TImgObject;
var
  I, J, K, V, A16: Integer;
  P: PPixel;
  Hi: TRaster16;
  Q: PPixel16;
  Has16: Boolean;
begin
  Result := TImgObject.Create('Background', W, H);
  for J := 0 to H - 1 do
  begin
    P := Result.Raster.PixelPtr(0, J);
    for I := 0 to W - 1 do
    begin
      K := J * W + I;
      if Mode = 2 then
      begin
        V := Planes[0][K];
        P^.R := Pal[V];
        P^.G := Pal[256 + V];
        P^.B := Pal[512 + V];
      end
      else if NOut = 3 then
      begin
        P^.R := Planes[0][K];
        P^.G := Planes[1][K];
        P^.B := Planes[2][K];
      end
      else
      begin
        P^.R := Planes[0][K];
        P^.G := P^.R;
        P^.B := P^.R;
      end;
      if NAlpha >= 0 then
      begin
        P^.A := Planes[NAlpha][K];
        (* Photoshop stores the merged image composited over white *)
        if (P^.A > 0) and (P^.A < 255) and not Unmatted then (* compose32: Unmatted *)
        begin
          P^.R := Unmatte(P^.R, P^.A);
          P^.G := Unmatte(P^.G, P^.A);
          P^.B := Unmatte(P^.B, P^.A);
        end;
      end
      else
        P^.A := 255;
      Inc(P);
    end;
  end;
  (* ---- hibit: the merged image at 16 bits ---- *)
  Has16 := (Mode <> 2) and (Length(Planes16) > 0) and (Length(Planes16[0]) >= W * H * 2);
  if Has16 and (NOut = 3) then
    Has16 := (Length(Planes16[1]) >= W * H * 2) and (Length(Planes16[2]) >= W * H * 2);
  if Has16 then
  begin
    Hi := TRaster16.Create(W, H);
    Result.Hi := Hi;
    for J := 0 to H - 1 do
    begin
      Q := Hi.PixelPtr(0, J);
      for I := 0 to W - 1 do
      begin
        K := J * W + I;
        Q^.R := BE16(Planes16[0], K);
        if NOut = 3 then
        begin
          Q^.G := BE16(Planes16[1], K);
          Q^.B := BE16(Planes16[2], K);
        end
        else
        begin
          Q^.G := Q^.R;
          Q^.B := Q^.R;
        end;
        if NAlpha >= 0 then
        begin
          if Length(Planes16[NAlpha]) >= W * H * 2 then A16 := BE16(Planes16[NAlpha], K)
          else A16 := Planes[NAlpha][K] * 257;
          Q^.A := A16;
          if (A16 > 0) and (A16 < 65535) and not Unmatted then (* compose32: Unmatted *)
          begin
            Q^.R := Unmatte16(Q^.R, A16);
            Q^.G := Unmatte16(Q^.G, A16);
            Q^.B := Unmatte16(Q^.B, A16);
          end;
        end
        else
          Q^.A := 65535;
        Inc(Q);
      end;
    end;
    HiUpdateProxy(Result);
  end;
end;

(* ---------------- loader ---------------- *)

function ModeNote(Mode: Integer; HasIcc: Boolean): string;
begin
  case Mode of
    0: Result := 'Bitmap image opened as greyscale';
    4:
      if HasIcc then Result := 'CMYK image converted to RGB with its embedded profile'
      else Result := 'CMYK image converted to RGB (no embedded profile: plain conversion)';
    7: Result := 'Multichannel image: the first channel is shown as greyscale';
    8: Result := 'Duotone image: the ink data is not used, shown as greyscale';
    9: Result := 'Lab image converted to RGB (D50, sRGB)';
  else
    Result := '';
  end;
end;

function NColorOf(Mode, Channels: Integer): Integer;
begin
  case Mode of
    3, 9: Result := 3;
    4: Result := 4;
  else
    Result := 1;
  end;
  if Result > Channels then Result := Channels;
end;

type
  TBoolArr = array of Boolean;

function PsdFitTextGamma(Doc: TImgDocument; Merged: TRaster; out Gamma: Single): Boolean;
const
  Grid: array[0..5] of Single = (1.0, 1.2, 1.45, 1.7, 1.95, 2.2);
  MaxArea = 4 * 1024 * 1024;
var
  Mark: TBoolArr;
  I, X, Y, N, Best: Integer;
  O: TImgObject;
  BB: TIntRect;
  Err, BestErr: Double;
  G, G0, Saved: Single;

  procedure Measure(Gm: Single; out E: Double);
  var
    T: TRaster;
    XX, YY, Cnt: Integer;
    P, Q: TPixel;
  begin
    Doc.TextGamma := Gm;
    T := RenderRange(Doc, 0, Doc.Count - 1, 0, BB);
    try
      E := 0;
      Cnt := 0;
      for YY := BB.Top to BB.Bottom - 1 do
        for XX := BB.Left to BB.Right - 1 do
          if Mark[YY * Doc.Width + XX] then
          begin
            P := T.PixelPtr(XX - BB.Left, YY - BB.Top)^;
            Q := Merged.PixelPtr(XX, YY)^;
            if (P.A <> 255) or (Q.A <> 255) then Continue;
            E := E + Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Abs(P.B - Q.B)));
            Inc(Cnt);
          end;
      if Cnt > 0 then E := E / Cnt else E := 1E9;
    finally
      T.Free;
    end;
  end;

begin
  Result := False;
  Gamma := PsdDefaultTextGamma;
  if (Merged = nil) or (Merged.Width <> Doc.Width) or (Merged.Height <> Doc.Height) then Exit;
  Mark := nil;
  SetLength(Mark, Doc.Width * Doc.Height);
  BB := IntRect(0, 0, 0, 0);
  N := 0;
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    if not O.TextGammaBlend or not O.Visible then Continue;
    for Y := Max(0, -O.Top) to Min(O.Raster.Height, Doc.Height - O.Top) - 1 do
      for X := Max(0, -O.Left) to Min(O.Raster.Width, Doc.Width - O.Left) - 1 do
        if (O.Raster.PixelPtr(X, Y)^.A > 0) and (O.Raster.PixelPtr(X, Y)^.A < 255) then
        begin
          if N = 0 then BB := IntRect(X + O.Left, Y + O.Top, X + O.Left + 1, Y + O.Top + 1)
          else BB := UnionIntRect(BB, IntRect(X + O.Left, Y + O.Top, X + O.Left + 1, Y + O.Top + 1));
          if (Int64(RectWidth(BB)) * RectHeight(BB) <= MaxArea) or
            ((Y + O.Top >= BB.Top) and (Y + O.Top < BB.Bottom) and (X + O.Left >= BB.Left) and
            (X + O.Left < BB.Right)) then
          begin
            Mark[(Y + O.Top) * Doc.Width + X + O.Left] := True;
            Inc(N);
          end;
        end;
  end;
  if N < 16 then Exit;
  (* a very large area: the rows from the top that fit *)
  if Int64(RectWidth(BB)) * RectHeight(BB) > MaxArea then
    BB.Bottom := BB.Top + Max(1, MaxArea div RectWidth(BB));
  Saved := Doc.TextGamma;
  try
    Best := 2;
    BestErr := 1E30;
    for I := 0 to High(Grid) do
    begin
      Measure(Grid[I], Err);
      (* a tie keeps the earlier (plainer) value *)
      if Err < BestErr - 0.001 then
      begin
        BestErr := Err;
        Best := I;
      end;
    end;
    if BestErr >= 1E9 then Exit;
    G0 := Grid[Best];
    Gamma := G0;
    (* refined in steps of 0.05 around the best *)
    for I := -2 to 2 do
    begin
      G := G0 + I * 0.05;
      if (I = 0) or (G < 1) or (G > 2.2) then Continue;
      Measure(G, Err);
      if Err < BestErr - 0.001 then
      begin
        BestErr := Err;
        Gamma := G;
      end;
    end;
    Gamma := Round(Gamma * 100) / 100;
    Result := True;
  finally
    Doc.TextGamma := Saved;
  end;
end;

function LoadPsdBytesAt(const Data: TBytes): TImgDocument; forward;

(* ---- compose2 ---- a 32-bit file with values above 1 is read twice: the
   second time with its scale (GF32Scale) *)
function LoadPsdBytes(const Data: TBytes): TImgDocument;
var
  Sc: Double;
begin
  GF32Scale := 1;
  GF32Max := 0;
  GF32Colour := False;
  GF32NColour := 0;
  GF32MaxMerged := 0;
  GF32InMerged := False;
  GF32Layers := False;
  Result := LoadPsdBytesAt(Data);
  (* the layers' values; the merged image's when there are none (with
     layers it is their composite, which is computed) *)
  if not GF32Layers then GF32Max := GF32MaxMerged;
  if GF32Max > 1 then
  begin
    Sc := Lin32ScaleFor(GF32Max);
    FreeAndNil(Result);
    GF32Scale := Sc;
    try
      Result := LoadPsdBytesAt(Data);
    finally
      GF32Scale := 1;
    end;
    Result.LinearScale := Sc;
  end;
end;
(* ---- end compose2 ---- *)

function LoadPsdBytesAt(const Data: TBytes): TImgDocument;
var
  SoftText, Fitted, FileLab: Boolean;
  FileCmyk: Boolean;     (* labmix *)
  Res1005, Res1024, Res1057: Boolean; (* prec14: resolution / layer state / version info resources seen *)
  FileLinear: Boolean;   (* compose32 *)
  MergedMarked: Boolean; (* compose32: an 'Mtrn' / 'Mt16' / 'Mt32' block *)
  FileCmykIcc: TBytes;   (* labmix *)
  Flags: Integer;        (* labmix *)
  FileGamma: Single;
  Merged: TImgObject;
  FitG: Single;
  R, Sub, LRd: TRd;
  Channels, W, H, Depth, Mode, Bps, Len, LMEnd, LILen, I, J, K, Comp, BlkLen, NColor, NOut, NAlpha: Integer;
  Pal: array[0..767] of Byte;
  HasPal, MergedAlpha, Big8, HasMerged, MergedShort, HasAlphaNames: Boolean;
  FirstAlphaName: string;
  Layers: TPsdLayerArray;
  ResEnd, RId, RNameLen, RSize, RNext: Integer;
  HRes: Cardinal;
  HUnit: Integer;
  DPI: Integer;
  GuideRes: TBytes; (* frame12 *)
  Sig, Key, Reasons, Why: string;
  MinBytes, Total: Int64;
  MergedPos: Integer;
  Planes, Planes16: TBytesArray;
  P8, P16: TPsdPlanes;
  Obj, Preview: TImgObject;
  Pt: TImgObject; (* blendopt: the bottom layer *)
  Doc: TImgDocument;
  V, Added, D: Integer;
  Objs: array of TImgObject;
  Depths: TIntArray;
  Pal8: TBytes; (* fxpsd *)
  AdjP: TAdjustParams; (* curvesbc *)
  CmykCap, CmykKept: TCmykPlane; (* cmykdata *)
  LabCap: TLabPlane; (* lab13 *)
  InkRedrawn: Boolean; (* maskfeather + cmykdata *)
  ShapeFxRedraw: Boolean; (* shapemask *)
  Icc, GlobalKeep: TBytes;
  G: TImgGroup;

  (* the merged composite as an object (reads it: once) *)
  procedure BuildMerged(out M: TImgObject);
  var
    II: Integer;
    MergedLab: TLabPlane; (* lab13 *)
    LabP8, LabP16: TLabPlaneBytes; (* lab13 *)
    LinUnmatted: Boolean; (* compose32 *)
  begin
    if Mode in [1, 3] then GF32NColour := NColor else GF32NColour := 0; (* compose2 *)
    GF32InMerged := True; (* compose2 *)
    ReadMerged(R, Channels, W, H, Bps, Planes, Planes16);
    GF32InMerged := False; (* compose2 *)
    GF32Colour := False; (* compose2 *)
    (* without layers the first extra channel is taken as transparency
       (as PIL and psd-tools do); Photoshop marks it with a negative
       layer count. CMYK / Lab: only when marked. *)
    NAlpha := -1;
    if (Added > 0) and (Channels > NColor) then
    begin
      (* Photoshop names its saved channels (resources 1006 / 1045); the
         transparency channel is called "Transparency", and a file that
         names none has nothing but transparency there *)
      if MergedAlpha or (FirstAlphaName = 'Transparency') or not HasAlphaNames or
        MergedMarked then NAlpha := NColor; (* compose32: MergedMarked *)
    end
    else if (Mode in [1, 3]) and (Channels > NColor) then NAlpha := NColor
    else if (Mode in [4, 9]) and (Channels > NColor) and MergedAlpha then NAlpha := NColor;
    (* ---- compose32 ---- a 32-bit file's merged image is matted over
       white in linear light: undone there, before the sRGB encoding *)
    LinUnmatted := False;
    if (Depth = 32) and (Mode in [1, 3]) then
    begin
      if (NAlpha >= 0) and (Length(Planes16[NAlpha]) >= W * H * 2) then
      begin
        LinUnmatted := True;
        for II := 0 to NColor - 1 do
          if not Lin32Unmatte16(Planes16[II], Planes16[NAlpha], W * H, GF32Scale) then LinUnmatted := False; (* compose2: GF32Scale *)
      end;
    end;
    (* ---- end compose32 ---- *)
    (* ---- lab13 ---- a Lab file's merged image in Lab (ImgLabPlane) *)
    MergedLab := nil;
    if (Mode = 9) and (NColor >= 3) and (Depth in [8, 16]) then
    begin
      SetLength(LabP8, 3);
      SetLength(LabP16, 3);
      for II := 0 to 2 do
      begin
        LabP8[II] := Planes[II];
        if Depth = 16 then LabP16[II] := Planes16[II] else LabP16[II] := nil;
      end;
      if Depth <> 16 then LabP16 := nil;
      MergedLab := LabPlaneFromPsd(LabP8, LabP16, W, H);
      if (MergedLab <> nil) and (NAlpha >= 0) then
        if Depth = 16 then LabPlaneUnmatte(MergedLab, Planes[NAlpha], Planes16[NAlpha])
        else LabPlaneUnmatte(MergedLab, Planes[NAlpha], nil);
    end;
    (* ---- end lab13 ---- *)
    (* ---- cmyk13 ---- CMYK: matted over white in the stored inks *)
    if (Mode = 4) and (NAlpha >= 0) and not LinUnmatted then
    begin
      for II := 0 to NColor - 1 do
      begin
        CmykUnmattePlane16(Planes16[II], Planes16[NAlpha], Planes[NAlpha], W * H);
        CmykUnmattePlane8(Planes[II], Planes[NAlpha], W * H);
      end;
      LinUnmatted := True;
    end;
    (* ---- end cmyk13 ---- *)
    NOut := 1;
    if Mode <> 2 then
    begin
      SetLength(P8, NColor);
      SetLength(P16, NColor);
      for II := 0 to NColor - 1 do
      begin
        P8[II] := Planes[II];
        P16[II] := Planes16[II];
      end;
      NOut := PsdConvertColour(Mode, Depth, P8, P16, NColor, W * H, Icc);
      for II := 0 to NOut - 1 do
      begin
        Planes[II] := P8[II];
        Planes16[II] := P16[II];
      end;
    end;
    M := MergedToObject(Planes, Planes16, W, H, NOut, NAlpha, Mode, Pal, LinUnmatted);
    if (MergedLab <> nil) and (NOut = 3) then SetObjLabPlane(M, MergedLab) else MergedLab.Free; (* lab13 *)
  end;

begin
  PsdFxBeginLoad; (* fxpsd *)
  R.D := Data;
  R.P := 0;
  R.Lim := Length(Data);
  R.Big := False;
  Icc := nil;
  GlobalKeep := nil;
  Objs := nil;
  HasMerged := True;
  MergedShort := False;
  PsdLastWriter := '';
  HasAlphaNames := False;
  FirstAlphaName := '';
  PsdLastReasons := '';
  SoftText := False;
  Merged := nil;
  FileLab := False;
  FileCmyk := False; (* labmix *)
  Res1005 := False; (* prec14 *)
  Res1024 := False; (* prec14 *)
  Res1057 := False; (* prec14 *)
  FileLinear := False; (* compose32 *)
  MergedMarked := False; (* compose32 *)
  FileCmykIcc := nil; (* labmix *)
  FileGamma := 0;
  PsdLastUsedPreview := False;
  PsdLastModeNote := '';
  if Key4(R) <> '8BPS' then Fail('Not a Photoshop file');
  V := U16(R);
  if (V <> 1) and (V <> 2) then Fail('PSD: unknown version');
  R.Big := V = 2;
  Skip(R, 6);
  Channels := U16(R);
  H := Integer(U32(R));
  W := Integer(U32(R));
  Depth := U16(R);
  Mode := U16(R);
  if (Channels < 1) or (Channels > 56) then Fail('PSD: bad channel count');
  if (W < 1) or (H < 1) or (W > MaxDim(R)) or (H > MaxDim(R)) then Fail('PSD: unsupported image size');
  case Depth of
    1: Bps := 0;
    8: Bps := 1;
    16: Bps := 2;
    32: Bps := 4;
  else
    Fail('PSD: unsupported bit depth ' + IntToStr(Depth));
    Bps := 1;
  end;
  if not (Mode in [0, 1, 2, 3, 4, 7, 8, 9]) then Fail('PSD: unsupported colour mode ' + IntToStr(Mode));
  if (Mode = 3) and (Channels < 3) then Fail('PSD: RGB image with too few channels');
  if (Mode = 9) and (Channels < 3) then Fail('PSD: Lab image with too few channels');
  if (Mode = 4) and (Channels < 4) then Fail('PSD: CMYK image with too few channels');
  if (Mode = 2) and (Depth <> 8) then Fail('PSD: bad indexed image');
  if (Mode = 0) <> (Depth = 1) then Fail('PSD: bad bitmap image');
  NColor := NColorOf(Mode, Channels);
  (* colour mode data *)
  Len := Len32(R);
  HasPal := (Mode = 2) and (Len >= 768);
  if HasPal then Move(R.D[R.P], Pal[0], 768);
  if (Mode = 2) and not HasPal then Fail('PSD: palette missing');
  if not HasPal then FillChar(Pal, SizeOf(Pal), 0);
  Skip(R, Len);
  (* image resources *)
  DPI := 0;
  Len := Len32(R);
  ResEnd := R.P + Len;
  Sub := SubReader(R, R.P, Len);
  while Sub.P + 12 <= ResEnd do
  begin
    Sig := Key4(Sub);
    if Sig <> '8BIM' then Break;
    RId := U16(Sub);
    if RId = 1005 then Res1005 := True else if RId = 1024 then Res1024 := True (* prec14 *)
    else if RId = 1057 then Res1057 := True; (* prec14 *)
    RNameLen := U8(Sub);
    Skip(Sub, (RNameLen + 1 + 1) and not 1 - 1);
    RSize := Len32(Sub);
    RNext := Sub.P + ((RSize + 1) and not 1);
    if (RId = $03ED) and (RSize >= 16) then
    begin
      HRes := U32(Sub);
      HUnit := U16(Sub);
      if HUnit = 2 then
        DPI := Round(HRes / 65536 * 2.54)
      else
        DPI := Round(HRes / 65536);
      if (DPI < 1) or (DPI > 100000) then DPI := 0;
    end
    else if ((RId = 1006) or (RId = 1045)) and (RSize >= 1) then
    begin
      HasAlphaNames := True;
      if (RId = 1006) and (FirstAlphaName = '') then
        for I := 1 to Min(Sub.D[Sub.P], RSize - 1) do
          FirstAlphaName := FirstAlphaName + Char(Sub.D[Sub.P + I]);
    end
    else if (RId = PsdDocOptionsResource) and (RSize >= 8) and (Key4(Sub) = 'FXPD') then
    begin
      (* written by FMXPaint: the document's mixing options *)
      if U8(Sub) >= 1 then
      begin
        Flags := U8(Sub);
        FileLab := (Flags and 1) <> 0;
        FileCmyk := (Flags and 2) <> 0; (* labmix: CMYK working space *)
        FileLinear := (Flags and 4) <> 0; (* compose32: linear light *)
        FileGamma := U16(Sub) / 100;
      end;
    end
    else if (RId = 1037) or (RId = 1049) then
      PsdFxResource(RId, Sub.D, Sub.P, RSize) (* fxpsd: global light *)
    else if (RId = PsdGuideResource) and (RSize >= 16) and (Sub.P + RSize <= Length(Sub.D)) then
      GuideRes := Copy(Sub.D, Sub.P, RSize) (* frame12: guides, artboards' guides *)
    (* ---- labmix ---- the CMYK working space's profile *)
    else if (RId = PsdCmykSpaceResource) and (RSize > 4 + 128) and (Key4(Sub) = 'FXPC') then
      FileCmykIcc := Copy(Sub.D, Sub.P, RSize - 4)
    (* ---- end labmix ---- *)
    else if (RId = 1039) and (RSize > 128) then
      Icc := Copy(Sub.D, Sub.P, RSize)
    else if (RId = 1057) and (RSize >= 5) then
    begin
      HasMerged := Sub.D[Sub.P + 4] <> 0; (* "maximize compatibility" was off: no real merged image *)
      (* the program that wrote the file (UTF-16BE, length-prefixed) *)
      if RSize >= 9 then
      begin
        J := (Sub.D[Sub.P + 5] shl 24) or (Sub.D[Sub.P + 6] shl 16) or (Sub.D[Sub.P + 7] shl 8) or Sub.D[Sub.P + 8];
        if (J > 0) and (J < 256) and (9 + 2 * J <= RSize) then
          for I := 0 to J - 1 do
            PsdLastWriter := PsdLastWriter +
              Char((Sub.D[Sub.P + 9 + 2 * I] shl 8) or Sub.D[Sub.P + 10 + 2 * I]);
      end;
    end;
    if RNext > ResEnd then Break;
    Sub.P := RNext;
  end;
  R.P := ResEnd;
  (* layer and mask information *)
  Len := LenV(R);
  LMEnd := R.P + Len;
  MergedPos := LMEnd;
  MergedAlpha := False;
  SetLength(Layers, 0);
  (* the merged image is required; check it is plausible before allocating *)
  begin
    Sub := SubReader(R, MergedPos, R.Lim - MergedPos);
    Comp := U16(Sub);
    Total := Int64(RowBytes(W, Bps)) * H * Channels;
    case Comp of
      0: MinBytes := Total;
      1:
        if R.Big then MinBytes := Int64(Channels) * H * (4 + 2 * ((RowBytes(W, Bps) + 127) div 128))
        else MinBytes := Int64(Channels) * H * 2 * (1 + (RowBytes(W, Bps) + 127) div 128);
      2, 3: MinBytes := (Total - 4096) div 1040;
    else
      Fail('PSD: unknown compression of the merged image');
      MinBytes := 0;
    end;
    (* a short merged image only matters when there are no layers *)
    if Sub.Lim - Sub.P < MinBytes then MergedShort := True;
  end;
  if Len > 0 then
  begin
    Sub := SubReader(R, R.P, Len);
    LILen := LenV(Sub);
    if LILen > 0 then
    begin
      LRd := SubReader(Sub, Sub.P, LILen);
      ReadLayerInfo(LRd, Bps, Layers, MergedAlpha);
    end;
    Sub.P := Sub.P + LILen;
    if Sub.P + 4 <= LMEnd then
    begin
      K := Len32(Sub); (* global layer mask info *)
      Skip(Sub, K);
    end;
    (* tagged blocks: 16 / 32-bit files keep their layers in Lr16 / Lr32;
       the others are kept for the round trip *)
    while Sub.P + 12 <= LMEnd do
    begin
      Sig := Key4(Sub);
      if (Sig <> '8BIM') and (Sig <> '8B64') then
      begin
        (* padding: resync on the next block *)
        Dec(Sub.P, 3);
        Continue;
      end;
      Key := Key4(Sub);
      Big8 := Sub.Big and PsdIsBigKey(Key);
      if Big8 and (U32(Sub) <> 0) then Fail('PSD: block too large');
      BlkLen := Len32(Sub);
      if ((Key = 'Lr16') or (Key = 'Lr32') or (Key = 'Layr')) and (Length(Layers) = 0) and (BlkLen > 0) then
      begin
        LRd := SubReader(Sub, Sub.P, BlkLen);
        ReadLayerInfo(LRd, Bps, Layers, MergedAlpha);
      end
      (* ---- compose32 ---- Photoshop marks a merged image with
         transparency by these blocks (whatever the channel's name, which
         is translated: e.g. a Japanese Photoshop's) *)
      else if (Key = 'Mtrn') or (Key = 'Mt16') or (Key = 'Mt32') then
        MergedMarked := True
      (* ---- end compose32 ---- *)
      else if (Key <> 'Lr16') and (Key <> 'Lr32') and (Key <> 'Layr') and (Key <> 'Mt16') and
        (Key <> 'Mt32') and (Key <> 'Mtrn') and (Key <> 'Alph') then
        PsdKeepAdd(GlobalKeep, Sig, Key, Sub.D, Sub.P, BlkLen);
      Sub.P := Sub.P + BlkLen;
      if Sub.P > LMEnd then Break;
    end;
  end;
  R.P := MergedPos;

  Doc := TImgDocument.Create(W, H, clTransparentPx);
  try
    if DPI > 0 then Doc.DPI := DPI;
    PsdFxApplyGlobal(Doc); (* fxpsd *)
    PsdLastModeNote := ModeNote(Mode, Length(Icc) > 0);
    Added := 0;
    Reasons := '';
    if (Length(Layers) > 0) and (Mode <> 2) and (Mode <> 0) then
    begin
      (* depth of each record: walk top-down, folders open, dividers close *)
      SetLength(Depths, Length(Layers));
      SetLength(Objs, Length(Layers));
      D := 0;
      for I := High(Layers) downto 0 do
      begin
        Objs[I] := nil;
        case Layers[I].Section of
          1, 2:
            begin
              Depths[I] := D;
              Inc(D);
            end;
          3:
            begin
              if D > 0 then Dec(D);
              Depths[I] := -1;
            end;
        else
          Depths[I] := D;
        end;
      end;
      for I := 0 to High(Layers) do
      begin
        if Depths[I] < 0 then Continue;
        CmykCap := nil; (* cmykdata *)
        if Layers[I].Section in [1, 2] then
        begin
          G := TImgGroup.CreateGroup(Layers[I].Name);
          G.Opacity := Layers[I].Opacity;
          G.Visible := (Layers[I].Flags and 2) = 0;
          if Layers[I].SectBlend <> '' then G.BlendMode := PsdKeyToBlend(Layers[I].SectBlend)
          else G.BlendMode := PsdKeyToBlend(Layers[I].Blend);
          G.Collapsed := Layers[I].Section = 2;
          Obj := G;
          (* ---- shapemask ---- an artboard *)
          if Length(Layers[I].Artb) > 0 then PsdArtboardSetup(G, Layers[I].Artb, Mode, Reasons);
          (* ---- end shapemask ---- *)
        end
        else if Layers[I].AdjKey <> '' then
        begin
          Obj := AdjustLayerToObject(Layers[I], W, H, Why);
          if Why <> '' then PsdAddReason(Reasons, Why);
          (* ---- shapemask ---- the mask's density and feather *)
          if ((Layers[I].MParams and 3) <> 0) and (Obj is TAdjustmentObject) then
            PsdAdjMaskSetup(TAdjustmentObject(Obj), Layers[I].MParams, Layers[I].UDens, Layers[I].UFeat, W, H);
          (* ---- end shapemask ---- *)
          (* ---- lab15 ---- a vector mask's density and feather, or a vector
             mask beside a user mask: the path drawn (ImgAdjVecMask) *)
          if (Obj is TAdjustmentObject) and PsdAdjVecWanted(Layers[I]) and
            not PsdAdjVecDraw(TAdjustmentObject(Obj), Layers[I], W, H) then
            PsdAddReason(Reasons, 'vector mask density or feather of shape layers and adjustments');
          (* ---- end lab15 ---- *)
          (* ---- adjmore: Exposure in a 32-bit file works in linear light ---- *)
          if (Bps = 4) and (Obj is TAdjustmentObject) and (TAdjustmentObject(Obj).Kind = akExposure) then
          begin
            AdjP := TAdjustmentObject(Obj).Params;
            AdjP.ExpLinear := True;
            TAdjustmentObject(Obj).Params := AdjP;
          end;
          (* ---- end adjmore ---- *)
          (* ---- curvesbc ---- greyscale: the grey channel's curve / levels *)
          if (Mode = 1) and (Obj is TAdjustmentObject) then
          begin
            AdjP := TAdjustmentObject(Obj).Params;
            PsdGrayChannelToMaster(AdjP);
            TAdjustmentObject(Obj).Params := AdjP;
          end;
          (* ---- prec14 ---- a steep curve no longer needs a reason: the
             layers below it round their mixes as Photoshop does (ImgPrec14) *)
          (* ---- end curvesbc ---- *)
          (* ---- labmix ---- CMYK / Lab files: the file's own per-channel
             data, applied in its colour space (ImgWorkSpaceAdj) *)
          if (Mode = 4) or (Mode = 9) then
            Why := WsKeepPsdAdjustment(Obj, Mode, Layers[I].AdjKey, Layers[I].AdjData)
          (* ---- greyadj ---- greyscale: the grey channel's own settings
             (above), Exposure through the grey profile (ImgGreyMode); the
             value maps give Photoshop's grey values *)
          else if (Mode = 1) and (Obj is TAdjustmentObject) and GreyKindMatches(TAdjustmentObject(Obj).Kind) then
            Why := ''
          (* ---- end greyadj ---- *)
          else
            Why := 'adjustment layers work in the file''s own colour mode';
          (* ---- end labmix ---- *)
          if (Mode <> 3) and (Why <> '') then
            PsdAddReason(Reasons, Why);
          if Length(Layers[I].WsAdj) > 0 then Obj.WsAdjust := Layers[I].WsAdj; (* labmix *)
          if (Obj is TAdjustmentObject) and not PsdAdjustmentMatchesPhotoshop(TAdjustmentObject(Obj).Params) then
            PsdAddReason(Reasons, AdjustKindNames[TAdjustmentObject(Obj).Kind] + ' is computed differently');
        end
        else
        begin
          if Mode = 4 then CmykCap := PsdCmykCapture(Layers[I], Depth); (* cmykdata *)
          if Mode = 9 then LabCap := PsdLabCapture(Layers[I], Depth) else LabCap := nil; (* lab13 *)
          NOut := ConvertLayerColour(Layers[I], Mode, Depth, NColor, Icc);
          Obj := LayerToObject(Layers[I], NOut = 3, I);
          (* ---- lab13 ---- the Lab values, for the pixels they were read as *)
          if (LabCap <> nil) and (NOut = 3) and not Layers[I].NoPixFill then SetObjLabPlane(Obj, LabCap)
          else LabCap.Free;
          LabCap := nil;
          (* ---- end lab13 ---- *)
          if Obj.PsdKind = 0 then Obj.PsdKind := Layers[I].Kind;
        end;
        (* ---- labmix ---- CMYK and Lab files composite in their own space
           (Doc.CmykBlend / LabBlend, ImgWorkSpace), grey values blend as
           RGB does; the other modes (duotone, multichannel...) do not *)
        if not (Mode in [1, 3, 4, 9]) and (Obj.BlendMode <> bmNormal) and (Obj.BlendMode <> bmPassThrough) then
          PsdAddReason(Reasons, 'blend modes work in the file''s own colour mode');
        (* ---- end labmix ---- *)
        (* text layers: Photoshop's colour setting "Blend Text Colors Using
           Gamma" (Doc.TextGamma, set below) *)
        if Obj.PsdKind = PsdKindText then
        begin
          Obj.TextGammaBlend := True;
          if HasSoftEdges(Obj.Raster) then SoftText := True;
        end;
        Objs[I] := Obj;
        Obj.Depth := Depths[I];
        Obj.Clipped := Layers[I].Clipping <> 0;
        if not Obj.IsAdjustment and (Obj.PsdKind <> PsdKindOther) then
          Obj.LayerMask := LayerMaskOf(Layers[I]);
        (* ---- maskfeather ---- the user mask's density and feather *)
        if ((Layers[I].MParams and 3) <> 0) and not Obj.IsAdjustment then
        begin
          if Obj.LayerMask <> nil then
          begin
            Obj.LayerMask.Density := EnsureRange(Layers[I].UDens, 0, 255);
            if IsNan(Layers[I].UFeat) or (Layers[I].UFeat < 0) then Obj.LayerMask.Feather := 0
            else Obj.LayerMask.Feather := Min(Layers[I].UFeat, MaxMaskFeather);
          end
          else if PsdUserMaskHides(Layers[I]) then
            PsdAddReason(Reasons, 'mask density or feather');
        end;
        (* ---- end maskfeather ---- *)
        if Layers[I].Reasons <> '' then
        begin
          Why := Layers[I].Reasons + #10;
          while Pos(#10, Why) > 0 do
          begin
            PsdAddReason(Reasons, Copy(Why, 1, Pos(#10, Why) - 1));
            Delete(Why, 1, Pos(#10, Why));
          end;
        end;
        (* ---- vecstroke ---- the shape's vector path (ImgPsdVector) *)
        if not Obj.IsGroup and not Obj.IsAdjustment then PsdVecAttach(Obj, Layers[I].Keep, W, H);
        (* ---- end vecstroke ---- *)
        (* ---- shapemask ---- a shape's own path: its density and feather *)
        ShapeFxRedraw := Layers[I].IsFill and (Layers[I].AdjKey = '') and not Layers[I].VecMasked and
          ((Layers[I].MParams and 12) <> 0) and not Obj.IsGroup and not Obj.IsAdjustment and
          PsdShapeMaskSetup(Obj, Layers[I].MParams, Layers[I].VDens, Layers[I].VFeat, Reasons);
        (* ---- end shapemask ---- *)
        (* ---- vecshape ---- the path masks an ordinary layer or a group
           (ImgVecMask), with the mask parameters *)
        if Layers[I].VecMasked and not Obj.IsAdjustment then
        begin
          if Obj.IsGroup then PsdVecAttach(Obj, Layers[I].Keep, W, H);
          VecMaskSetup(Obj, Layers[I].VDens, Layers[I].VFeat, Layers[I].UDens, Layers[I].UFeat);
        end;
        (* ---- end vecshape ---- *)
        (* ---- vecshape ---- a fill or shape layer stored without pixels:
           drawn from its path and fill (ImgVecFill) *)
        if Layers[I].NoPixFill and not PsdVecFillDraw(Doc, Obj, Layers[I].Keep, GlobalKeep,
          Layers[I].FxBlocks, W, H, Bps >= 2, Bps = 4, Mode, Reasons) then
          PsdAddReason(Reasons, 'fill or shape layers stored without pixels');
        (* ---- end vecshape ---- *)
        (* ---- shapemask ---- Photoshop stored the shape's pixels without its
           path's density and feather: drawn again from its path *)
        if ShapeFxRedraw and not Layers[I].NoPixFill then
        begin
          if PsdVecFillDraw(Doc, Obj, Layers[I].Keep, GlobalKeep, Layers[I].FxBlocks, W, H,
            Bps >= 2, Bps = 4, Mode, Reasons) then
            FreeAndNil(CmykCap)
          else
            PsdAddReason(Reasons, 'vector mask density or feather of shape layers and adjustments');
          if Obj.LayerMask <> nil then
          begin
            Obj.LayerMask.OwnerLeft := Obj.Left;
            Obj.LayerMask.OwnerTop := Obj.Top;
          end;
        end;
        (* ---- end shapemask ---- *)
        InkRedrawn := False; (* maskfeather + cmykdata *)
        (* ---- maskfeather ---- a fill layer without a path fills the
           canvas, but Photoshop stores its pixels only where its mask
           shows before the feather: drawn again over the canvas *)
        if Layers[I].IsFill and (Layers[I].AdjKey = '') and not Layers[I].NoPixFill and
          (Obj.LayerMask <> nil) and (Obj.LayerMask.Feather > 0) and (ObjVecShapeRaw(Obj) = nil) and
          ((Obj.Left > 0) or (Obj.Top > 0) or (Obj.Left + Obj.Raster.Width < W) or
           (Obj.Top + Obj.Raster.Height < H)) then
        begin
          if not PsdVecFillDraw(Doc, Obj, Layers[I].Keep, GlobalKeep, Layers[I].FxBlocks, W, H,
            Bps >= 2, Bps = 4, Mode, Reasons) then
            PsdAddReason(Reasons, 'mask density or feather');
          (* the pixels were drawn again: the file's inks no longer fit them *)
          FreeAndNil(CmykCap);
          InkRedrawn := True;
          (* the mask stays where it is *)
          Obj.LayerMask.OwnerLeft := Obj.Left;
          Obj.LayerMask.OwnerTop := Obj.Top;
        end;
        (* ---- end maskfeather ---- *)
        (* ---- cmykdata ---- the layer's inks: its CMYK channels, or the
           private block FMXPaint writes in a CMYK document (ImgCmykPlane) *)
        CmykKept := CmykPlaneTakeFromKeep(Layers[I].Keep);
        if (CmykCap = nil) and not InkRedrawn then CmykCap := CmykKept else CmykKept.Free;
        if Layers[I].NoPixFill or Obj.IsGroup or Obj.IsAdjustment then FreeAndNil(CmykCap);
        if CmykCap <> nil then SetObjCmykPlaneKeepSig(Obj, CmykCap);
        CmykCap := nil;
        (* ---- end cmykdata ---- *)
        (* ---- lab13 ---- the Lab values FMXPaint keeps in a Lab document's
           private block (ImgLabPlane), for the pixels they were saved with *)
        LabCap := LabPlaneTakeFromKeep(Layers[I].Keep, Obj);
        if (LabCap <> nil) and (ObjLabPlane(Obj) = nil) and not Obj.IsGroup and not Obj.IsAdjustment then
          SetObjLabPlane(Obj, LabCap)
        else LabCap.Free;
        LabCap := nil;
        (* ---- end lab13 ---- *)
        (* ---- fxpsd ---- layer effects *)
        if (Length(Layers[I].FxBlocks) > 0) or (Layers[I].FxFill < 255) then
          if not PsdFxAttach(Doc, Obj, Layers[I].FxBlocks, Layers[I].FxFill, GlobalKeep,
            Layers[I].Keep, not Layers[I].IsFill, Reasons) then
          begin
            (* unreadable: kept as they are, drawn as before *)
            PsdAddReason(Reasons, 'layer effects');
            K := 0;
            while PsdKeepBlock(Layers[I].FxBlocks, K, Sig, Key, J, BlkLen) do
            begin
              Inc(K);
              PsdKeepAdd(Layers[I].Keep, Sig, Key, Layers[I].FxBlocks, J, BlkLen);
            end;
            if Layers[I].FxFill < 255 then
            begin
              PsdAddReason(Reasons, 'fill opacity');
              SetLength(Pal8, 4);
              Pal8[0] := Layers[I].FxFill; Pal8[1] := 0; Pal8[2] := 0; Pal8[3] := 0;
              PsdKeepAdd(Layers[I].Keep, '8BIM', 'iOpa', Pal8, 0, 4);
            end;
          end;
        (* ---- end fxpsd ---- *)
        (* ---- blendopt ---- knockout, clipped layers, transparency shapes *)
        if I > 0 then Pt := Objs[0] else Pt := nil;
        PsdBlendOptsAttach(Obj, Layers[I].Keep, (Mode = 4) or FileCmyk, Bps = 4, Pt, W, H, Reasons, Mode); (* compose2: Mode *)
        (* ---- end blendopt ---- *)
        Obj.PsdKeep := Layers[I].Keep;
        PsdKeepSeal(Obj);
        (* ---- frame12 ---- a frame: its block and stroke (ImgFrame) *)
        if (Length(Layers[I].Frgb) > 0) and Obj.IsGroup then
          PsdFrameSetup(Doc, Obj, Layers[I].Frgb, GlobalKeep, Mode, Reasons)
        else if Length(Layers[I].Frgb) > 0 then
          PsdKeepAdd(Obj.PsdKeep, '8BIM', 'frgb', Layers[I].Frgb, 8 + 12, Length(Layers[I].Frgb) - 20);
        (* ---- end frame12 ---- *)
        (* planes are no longer needed *)
        for J := 0 to Layers[I].NCh - 1 do
        begin
          Layers[I].Planes[J] := nil;
          Layers[I].Planes16[J] := nil;
        end;
      end;
      for I := 0 to High(Objs) do
        if Objs[I] <> nil then
        begin
          Doc.InsertObjectAt(Doc.Count, Objs[I]);
          Objs[I] := nil;
          Inc(Added);
        end;
    end;
    if Added > 0 then
    begin
      Doc.ExtractObjectAt(0).Free;
      Doc.NormalizeDepths;
      Doc.PsdGlobalKeep := GlobalKeep;
      (* ---- smartadj: smart objects keep their source and filters ---- *)
      PsdSmartImport(Doc, Reasons);
      (* ---- end smartadj ---- *)
    end;
    if Length(GuideRes) > 0 then PsdGuidesApply(Doc, GuideRes); (* frame12 *)
    PsdLastReasons := Reasons;
    if MergedShort then
    begin
      (* on a large canvas a short merged image means a damaged or
         forged header: do not allocate the canvas *)
      if (Added = 0) or (Int64(W) * H > 4096 * 4096) then Fail('PSD: merged image data too short');
      HasMerged := False;
    end;
    PsdLastMergedValid := HasMerged;
    if Added > 0 then
    begin
      (* a Lab file: Normal pixels mix in Lab, as in Photoshop *)
      Doc.LabBlend := (Mode = 9) or FileLab;
      Doc.BlendTrunc8 := PsdTruncWriter(Res1005, Res1024, Res1057); (* prec14 *)
      (* ---- labmix ---- a CMYK file: blending and mixing in CMYK *)
      if (Mode = 4) and not Doc.LabBlend then SetDocWorkSpace(Doc, wsCmyk, Icc)
      else if FileCmyk and not Doc.LabBlend then SetDocWorkSpace(Doc, wsCmyk, FileCmykIcc);
      (* ---- end labmix ---- *)
      (* ---- compose32 ---- a 32-bit RGB / grey file composites in linear light *)
      if ((Bps = 4) and (Mode in [1, 3]) or FileLinear) and not Doc.LabBlend and not Doc.CmykBlend then
        SetDocWorkSpace(Doc, wsLinear, nil);
      (* ---- end compose32 ---- *)
      (* text gamma: the setting's value is not in the file; the one that
         matches the file's flattened image (the Photoshop that saved it),
         else the default *)
      Fitted := False;
      if PsdTextGamma > 0 then
      begin
        Doc.TextGamma := PsdTextGamma;
        Fitted := True;
      end
      else if FileGamma > 0 then
      begin
        Doc.TextGamma := FileGamma;
        Fitted := True;
      end
      else
      begin
        Doc.TextGamma := PsdDefaultTextGamma;
        if SoftText and HasMerged then
        begin
          BuildMerged(Merged);
          if PsdFitTextGamma(Doc, Merged.Raster, FitG) then
          begin
            Doc.TextGamma := FitG;
            Fitted := True;
          end;
        end;
      end;
      if SoftText and not Fitted then
        PsdAddReason(Reasons, 'text edges may be blended with a text gamma (a Photoshop colour setting)');
      CmykFillRecolour(Doc); (* cmyk12: fill layers drawn in inks (ImgCmykFill) *)
      (* ---- cmykdata ---- composited from the file's inks *)
      CmykPlanesSealNew(Doc, False);
      if CmykCompositeSupported(Doc) then Reasons := CmykInkReasons(Doc, Reasons);
      (* ---- end cmykdata ---- *)
      PsdLastReasons := Reasons;
    end;
    if (Added = 0) or (HasMerged and (PsdForcePreview or
      ((Reasons <> '') and Assigned(PsdAppearanceHook) and PsdAppearanceHook('', Reasons)))) then
    begin
      (* merged composite *)
      if Merged = nil then BuildMerged(Merged);
      Obj := Merged;
      Merged := nil;
      if Added = 0 then
        Doc.ReplaceObject(0, Obj)
      else
      begin
        (* Photoshop's own picture on top, the editable layers below it *)
        Preview := Obj;
        Preview.Name := 'Photoshop preview';
        Preview.Locked := True;
        Preview.PsdKind := PsdKindPreview;
        for I := 0 to Doc.Count - 1 do Doc[I].Depth := Doc[I].Depth + 1;
        G := TImgGroup.CreateGroup('Layers (editable)');
        G.Visible := False;
        G.Collapsed := True;
        G.PsdKind := PsdKindContainer;
        Doc.InsertObjectAt(Doc.Count, G);
        Doc.InsertObjectAt(Doc.Count, Preview);
        PsdLastUsedPreview := True;
      end;
    end;
    (* hibit: a 16 / 32-bit file opens as a 16-bit document *)
    if Bps >= 2 then
    begin
      Doc.BitDepth := 16;
      Doc.SyncHi;
    end;
    (* ---- compose2 ---- a 32-bit RGB / grey file is a linear document even
       without layers (so that it is saved as 32-bit again) *)
    if (Bps = 4) and (Mode in [1, 3]) and not Doc.LabBlend and not Doc.CmykBlend then
      SetDocWorkSpace(Doc, wsLinear, nil);
    (* ---- end compose2 ---- *)
    CmykPlanesSealNew(Doc, True); (* cmykdata *)
    (* ---- greyadj: a greyscale document (a 32-bit file's linear profile
       does not describe the encoded values it is read as) ---- *)
    if (Mode = 1) and (Bps = 4) then PsdGreyLoaded(Doc, nil)
    else if Mode = 1 then PsdGreyLoaded(Doc, Icc);
    (* ---- livetext ---- *)
    if Assigned(PsdTextAfterReadHook) then PsdTextAfterReadHook(Doc);
    (* ---- end livetext ---- *)
    Doc.ActiveIndex := Doc.Count - 1;
    Doc.Modified := False;
    FreeAndNil(Merged);
    Result := Doc;
  except
    for I := 0 to High(Objs) do Objs[I].Free;
    Merged.Free;
    Doc.Free;
    raise;
  end;
end;

function LoadPsdFromStream(S: TStream): TImgDocument;
var
  N: Int64;
  Data: TBytes;
begin
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then Fail('File too large');
  SetLength(Data, N);
  if N > 0 then S.ReadBuffer(Data[0], N);
  try
    Result := LoadPsdBytes(Data);
  except
    on E: EImgFormat do raise;
    on E: EOutOfMemory do raise EImgFormat.Create('PSD: image too large');
    on E: Exception do raise EImgFormat.Create('Corrupt PSD: ' + E.Message);
  end;
end;

(* ---------------- writer ---------------- *)

procedure W8(S: TStream; V: Integer);
var
  B: Byte;
begin
  B := V and $FF;
  S.WriteBuffer(B, 1);
end;

procedure W16(S: TStream; V: Integer);
begin
  W8(S, V shr 8);
  W8(S, V);
end;

procedure W32(S: TStream; V: Cardinal);
begin
  W8(S, Integer(V shr 24));
  W8(S, Integer(V shr 16));
  W8(S, Integer(V shr 8));
  W8(S, Integer(V));
end;

(* a length: 4 bytes, 8 in a PSB file *)
procedure WLen(S: TStream; V: Int64; Big: Boolean);
begin
  if Big then W32(S, Cardinal(V shr 32));
  W32(S, Cardinal(V and $FFFFFFFF));
end;

procedure WKey(S: TStream; const K: string);
var
  I: Integer;
begin
  for I := 1 to 4 do W8(S, Ord(K[I]));
end;

procedure WBuf(S: TStream; const B: TBytes);
begin
  if Length(B) > 0 then S.WriteBuffer(B[0], Length(B));
end;

(* channel C of R: 0 R, 1 G, 2 B, 3 A *)
function ExtractPlane(R: TRaster; C: Integer): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, R.Width * R.Height);
  for I := 0 to R.Width * R.Height - 1 do
    case C of
      0: Result[I] := R.Data[I].R;
      1: Result[I] := R.Data[I].G;
      2: Result[I] := R.Data[I].B;
    else
      Result[I] := R.Data[I].A;
    end;
end;

(* RLE rows of a plane (RowB bytes a row): counts (u16 each, u32 in a PSB)
   into Cnt, data into Dat *)
procedure EncodePlaneRows(const Plane: TBytes; RowB, H: Integer; Cnt, Dat: TStream; Big: Boolean);
var
  Y: Integer;
  Row, Enc: TBytes;
begin
  SetLength(Row, RowB);
  for Y := 0 to H - 1 do
  begin
    Move(Plane[Y * RowB], Row[0], RowB);
    Enc := PackBitsEncode(Row, RowB);
    if Big then W32(Cnt, Length(Enc)) else W16(Cnt, Length(Enc));
    WBuf(Dat, Enc);
  end;
end;

(* compression word + RLE of a plane (RowB x H bytes) *)
function EncodePlane(const Plane: TBytes; RowB, H: Integer; Big: Boolean): TBytes;
var
  M, Cnt, Dat: TMemoryStream;
begin
  M := TMemoryStream.Create;
  Cnt := TMemoryStream.Create;
  Dat := TMemoryStream.Create;
  try
    if (RowB = 0) or (H = 0) then
      W16(M, 0)
    else
    begin
      W16(M, 1);
      EncodePlaneRows(Plane, RowB, H, Cnt, Dat, Big);
      M.CopyFrom(Cnt, 0);
      M.CopyFrom(Dat, 0);
    end;
    Result := nil;
    SetLength(Result, M.Size);
    if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
  finally
    M.Free;
    Cnt.Free;
    Dat.Free;
  end;
end;

(* ---- hibit: 16-bit channels (big-endian samples, RLE rows of 2W bytes) ---- *)
function ExtractPlane16(R: TRaster16; C: Integer): TBytes;
var
  I: Integer;
  V: Word;
begin
  Result := nil;
  SetLength(Result, R.Width * R.Height * 2);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    case C of
      0: V := R.Data[I].R;
      1: V := R.Data[I].G;
      2: V := R.Data[I].B;
    else
      V := R.Data[I].A;
    end;
    Result[I * 2] := V shr 8;
    Result[I * 2 + 1] := V and $FF;
  end;
end;

(* ---- compose2 ---- 32-bit float channels (big-endian Single), raw *)
procedure PutF32(var B: TBytes; I: Integer; F: Single);
var
  C: Cardinal;
begin
  Move(F, C, 4);
  B[I * 4] := C shr 24;
  B[I * 4 + 1] := (C shr 16) and $FF;
  B[I * 4 + 2] := (C shr 8) and $FF;
  B[I * 4 + 3] := C and $FF;
end;

(* channel C (0 R, 1 G, 2 B, 3 A) of R as floats: colour linear * Scale *)
function ExtractPlane32(R: TRaster16; C: Integer; Scale: Double): TBytes;
var
  I: Integer;
  V: Word;
begin
  Result := nil;
  SetLength(Result, R.Width * R.Height * 4);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    case C of
      0: V := R.Data[I].R;
      1: V := R.Data[I].G;
      2: V := R.Data[I].B;
    else
      V := R.Data[I].A;
    end;
    if C = 3 then PutF32(Result, I, V / 65535)
    else PutF32(Result, I, Lin32Dec16(V) * Scale);
  end;
end;

(* an 8-bit plane (a mask) as floats 0..1 *)
function Plane8To32(const P: TBytes): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(P) * 4);
  for I := 0 to High(P) do PutF32(Result, I, P[I] / 255);
end;

(* compression word 0 (raw) + the data *)
function EncodeRaw(const Plane: TBytes): TBytes;
begin
  Result := nil;
  SetLength(Result, 2 + Length(Plane));
  Result[0] := 0;
  Result[1] := 0;
  if Length(Plane) > 0 then Move(Plane[0], Result[2], Length(Plane));
end;
(* ---- end compose2 ---- *)

function Matte16(C, A: Integer): Word;
begin
  Result := (Int64(C) * A + Int64(65535) * (65535 - A) + 32767) div 65535;
end;

(* ---- Filter-type adjustment layers: written merged into the layers below ---- *)
function NeedsBaking(Doc: TImgDocument): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Doc.Count - 1 do
    if (Doc[I] is TAdjustmentObject) and (TAdjustmentObject(Doc[I]).Kind = akFilter) then
    begin
      Result := True;
      Exit;
    end;
end;

procedure WritePsd(Doc: TImgDocument; S: TStream; Big: Boolean); forward;

procedure SavePsdBaked(Doc: TImgDocument; S: TStream; Big: Boolean);
var
  Tmp: TImgDocument;
begin
  Tmp := Doc.Clone;
  try
    BakeAdjustments(Tmp);
    WritePsd(Tmp, S, Big);
  finally
    Tmp.Free;
  end;
end;

type
  (* one layer record: an object, or the start ('</Layer group>') of a group *)
  TRecItem = record
    Obj: TImgObject;
    Divider: Boolean;
  end;
  TRecItemArray = array of TRecItem;

(* the layer records bottom-up: each group's divider before its first
   child; the preview and the editable-layers container are left out *)
function BuildRecords(Doc: TImgDocument): TRecItemArray;
var
  I, J, N, G, K: Integer;
  Starts: TIntArray;
  Order: TIntArray;
  O: TImgObject;

  procedure Add(Obj: TImgObject; Divider: Boolean);
  begin
    if N >= Length(Result) then SetLength(Result, N * 2 + 8);
    Result[N].Obj := Obj;
    Result[N].Divider := Divider;
    Inc(N);
  end;

begin
  Result := nil;
  N := 0;
  SetLength(Starts, Doc.Count);
  for I := 0 to Doc.Count - 1 do
    if Doc[I].IsGroup then Starts[I] := UnitStart(Doc, I) else Starts[I] := -1;
  SetLength(Order, Doc.Count);
  for I := 0 to Doc.Count - 1 do
  begin
    (* dividers of the groups starting here, outermost first *)
    K := 0;
    for G := I to Doc.Count - 1 do
      if (Starts[G] = I) and (Doc[G].PsdKind <> PsdKindContainer) then
      begin
        Order[K] := G;
        Inc(K);
      end;
    (* simple selection by depth (few groups start at one index) *)
    while K > 0 do
    begin
      G := 0;
      for J := 1 to K - 1 do
        if Doc[Order[J]].Depth < Doc[Order[G]].Depth then G := J;
      Add(Doc[Order[G]], True);
      Order[G] := Order[K - 1];
      Dec(K);
    end;
    O := Doc[I];
    if O.PsdKind in [PsdKindPreview, PsdKindContainer] then Continue;
    Add(O, False);
  end;
  SetLength(Result, N);
end;

procedure WriteKept(Extra: TStream; const K: TBytes; Big, SkipAdjust: Boolean);
var
  I, Ofs, Len: Integer;
  Sig, Key: string;
begin
  I := 0;
  while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if (Key = 'luni') or (Key = 'lsct') or (Key = 'lsdk') then Continue;
    if SkipAdjust and PsdIsAdjustmentKey(Key) then Continue;
    WKey(Extra, Sig);
    WKey(Extra, Key);
    WLen(Extra, Len, Big and PsdIsBigKey(Key));
    if Len > 0 then Extra.WriteBuffer(K[Ofs], Len);
  end;
end;

procedure WriteBlock(Extra: TStream; const Key: string; const D: TBytes; Big: Boolean);
begin
  WKey(Extra, '8BIM');
  WKey(Extra, Key);
  WLen(Extra, Length(D), Big and PsdIsBigKey(Key));
  WBuf(Extra, D);
end;

(* the adjustment block of a kept adjustment layer still matches it *)
function KeptAdjustmentValid(A: TAdjustmentObject): Boolean;
var
  I, Ofs, Len: Integer;
  Sig, Key: string;
  P: TAdjustParams;
  Exact: Boolean;
begin
  Result := False;
  if not PsdKeepValid(A) then Exit;
  I := 0;
  while PsdKeepBlock(A.PsdKeep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if PsdIsAdjustmentKey(Key) then
    begin
      if PsdReadAdjustment(Key, A.PsdKeep, Ofs, Len, P, Exact) then
      begin
        P.ExpLinear := A.Params.ExpLinear; (* adjmore: not in the block (the file's depth) *)
        P.ExpGrey := A.Params.ExpGrey; (* greyadj: nor the document's mode *)
        P.ExpTrc := A.Params.ExpTrc;
        Result := AdjustParamsEqual(P, A.Params);
      end
      else
        Result := True; (* one we cannot read: unchanged by definition *)
      Exit;
    end;
  end;
end;

procedure WritePsd(Doc: TImgDocument; S: TStream; Big: Boolean);
var
  LI, Extra, Cnt, Dat, Body: TMemoryStream;
  DocOpts: Boolean;
  Chan: array of TBytesArray;
  ChIds: array of TIntArray;
  Recs: TRecItemArray;
  I, C, NLen, K, N, Pad, NC, MW, MH, X: Integer;
  O: TImgObject;
  M: TLayerMask;
  A: TAdjustmentObject;
  Name: string;
  UName: UnicodeString;
  Flat: TRaster;
  Planes: array[0..3] of TBytes;
  DPIFixed: Cardinal;
  Px: TPixel;
  Use16, IsGroup, Empty, KeepOk, OwnAdj: Boolean;
  Use32: Boolean; (* compose2 *)
  Sc, Av: Double;  (* compose2 *)
  Hi: TRaster16;   (* compose2 *)
  FxRes, FxB: TBytes; (* fxpsd *)
  GuideRes: TBytes; (* frame12 *)
  MaskRepl: Boolean; (* smartfx2 *)
  MaskKey: string;
  MaskData: TBytes;
  VParams: TBytes; (* vecshape *)
  Flat16: TRaster16;
  Q: TPixel16;
  MaskPlane, AdjData: TBytes;
  LabRec: TBytes; (* lab13 *)
  MaskRect: TIntRect;
  MaskDef, MaskFlags, Flags: Byte;
  AdjKey: string;
  Lim: Integer;
  CmykRes: Boolean; (* labmix *)
  ResLen: Integer;  (* labmix *)
begin
  if NeedsBaking(Doc) then
  begin
    SavePsdBaked(Doc, S, Big); (* Filter-type adjustment layers *)
    Exit;
  end;
  (* ---- livetext ---- *)
  if Assigned(PsdTextBeforeWriteHook) then PsdTextBeforeWriteHook(Doc);
  (* ---- end livetext ---- *)
  if Assigned(PsdShapeBeforeWriteHook) then PsdShapeBeforeWriteHook(Doc); (* shapeedit *)
  Use16 := HiDocIs16(Doc) and not PsdSave8;
  if Use16 then Doc.SyncHi;
  Use32 := Use16 and Doc.LinearBlend and not PsdSaveLinear16; (* compose2 *)
  Sc := Lin32DocScale(Doc); (* compose2 *)
  Doc.SyncLayerMasks;
  if (Doc.Width > MaxPsdDim) or (Doc.Height > MaxPsdDim) then Big := True;
  if Big then Lim := MaxPsbDim else Lim := MaxPsdDim;
  if (Doc.Width > MaxPsbDim) or (Doc.Height > MaxPsbDim) then Fail('PSD: image too large (max 300000)');
  Recs := BuildRecords(Doc);
  if Length(Recs) > 32767 then Fail('PSD: too many objects');
  (* header *)
  WKey(S, '8BPS');
  if Big then W16(S, 2) else W16(S, 1);
  W16(S, 0); W16(S, 0); W16(S, 0);
  W16(S, 4);
  W32(S, Doc.Height);
  W32(S, Doc.Width);
  if Use32 then W16(S, 32) else (* compose2 *)
  if Use16 then W16(S, 16) else W16(S, 8);
  W16(S, 3);
  W32(S, 0); (* colour mode data *)
  (* image resources: resolution info; FMXPaint's mixing options *)
  DocOpts := Doc.LabBlend or Doc.CmykBlend or (Abs(Doc.TextGamma - 1) > 0.001); (* labmix: CmykBlend *)
  DocOpts := DocOpts or Doc.LinearBlend; (* compose32 *)
  FxRes := PsdFxResources(Doc); (* fxpsd: global light *)
  GuideRes := PsdGuidesResource(Doc); (* frame12: guides (sets the artboards' guide indices) *)
  (* ---- labmix ---- *)
  CmykRes := Doc.CmykBlend and (Length(Doc.CmykBlendIcc) > 0);
  if DocOpts then ResLen := 28 + 20 else ResLen := 28;
  if CmykRes then ResLen := ResLen + 12 + 4 + Length(Doc.CmykBlendIcc) + (Length(Doc.CmykBlendIcc) and 1);
  ResLen := ResLen + Length(FxRes); (* fxpsd *)
  ResLen := ResLen + Length(GuideRes); (* frame12 *)
  if Doc.BlendTrunc8 then ResLen := ResLen + 14; (* comp15: resource 1024 *)
  W32(S, ResLen);
  (* ---- end labmix ---- *)
  WKey(S, '8BIM');
  W16(S, $03ED);
  W16(S, 0); (* empty name, padded *)
  W32(S, 16);
  DPIFixed := Cardinal(Max(1, Doc.DPI)) shl 16;
  W32(S, DPIFixed); W16(S, 1); W16(S, 1);
  W32(S, DPIFixed); W16(S, 1); W16(S, 1);
  if DocOpts then
  begin
    (* a plug-in resource (ids 4000-4999, which Photoshop keeps and does
       not interpret): 'FXPD', version 1, flags (1 = Lab mixing), text
       gamma * 100 *)
    WKey(S, '8BIM');
    W16(S, PsdDocOptionsResource);
    W16(S, 0);
    W32(S, 8);
    WKey(S, 'FXPD');
    W8(S, 1);
    W8(S, Ord(Doc.LabBlend) or (Ord(Doc.CmykBlend) shl 1) or (Ord(Doc.LinearBlend) shl 2)); (* labmix: 2 = CMYK working space; compose32: 4 = linear *)
    W16(S, EnsureRange(Round(Doc.TextGamma * 100), 1, 1000));
  end;
  WBuf(S, FxRes); (* fxpsd *)
  WBuf(S, GuideRes); (* frame12 *)
  (* ---- comp15 ---- a document whose mixes truncate (BlendTrunc8) keeps
     the signature it was recognised by (ImgPrec14.PsdTruncWriter):
     resolution and layer state (1024: the target layer, 0) and no
     version info. Photoshop adds 1057 when it saves the file again, and
     its merged image then rounds. *)
  if Doc.BlendTrunc8 then
  begin
    WKey(S, '8BIM');
    W16(S, 1024);
    W16(S, 0);
    W32(S, 2);
    W16(S, 0);
  end;
  (* ---- end comp15 ---- *)
  (* ---- labmix ---- the CMYK working space's profile *)
  if CmykRes then
  begin
    WKey(S, '8BIM');
    W16(S, PsdCmykSpaceResource);
    W16(S, 0);
    W32(S, 4 + Length(Doc.CmykBlendIcc));
    WKey(S, 'FXPC');
    S.WriteBuffer(Doc.CmykBlendIcc[0], Length(Doc.CmykBlendIcc));
    if Odd(Length(Doc.CmykBlendIcc)) then W8(S, 0);
  end;
  (* ---- end labmix ---- *)

  LI := TMemoryStream.Create;
  Extra := TMemoryStream.Create;
  Body := TMemoryStream.Create;
  try
    W16(LI, -Length(Recs)); (* negative: first alpha of the merged image is transparency *)
    SetLength(Chan, Length(Recs));
    SetLength(ChIds, Length(Recs));
    for I := 0 to High(Recs) do
    begin
      O := Recs[I].Obj;
      IsGroup := O.IsGroup;
      A := nil;
      if O is TAdjustmentObject then A := TAdjustmentObject(O);
      (* records without pixels: dividers, groups, adjustments, placeholders *)
      Empty := Recs[I].Divider or IsGroup or (A <> nil) or (O.PsdKind = PsdKindOther);
      if not Empty and ((O.Raster.Width > Lim) or (O.Raster.Height > Lim)) then
        Fail('PSD: object too large');
      (* the layer mask: an object's own, or an adjustment's raster *)
      M := nil;
      MaskPlane := nil;
      MaskRect := IntRect(0, 0, 0, 0);
      MaskDef := 255;
      MaskFlags := 0;
      if not Recs[I].Divider then
      begin
        if A <> nil then
        begin
          MaskRect := A.DocRect;
          SetLength(MaskPlane, A.Raster.Width * A.Raster.Height);
          for K := 0 to A.Raster.Height - 1 do
            for X := 0 to A.Raster.Width - 1 do
              MaskPlane[K * A.Raster.Width + X] := A.MaskAt(X + A.Left, K + A.Top);
        end
        else if O.LayerMask <> nil then
        begin
          M := O.LayerMask;
          MaskRect := IntersectIntRect(M.DocRect, IntRect(-Lim, -Lim, Lim, Lim));
          MaskPlane := LayerMaskValues(M, MaskRect);
          MaskDef := M.DefaultColor;
          if not M.Enabled then MaskFlags := MaskFlags or 2;
          if not M.Linked then MaskFlags := MaskFlags or 1;
        end;
      end;
      MW := Max(0, RectWidth(MaskRect));
      MH := Max(0, RectHeight(MaskRect));
      if (MW = 0) or (MH = 0) then MaskPlane := nil;
      if (MaskPlane <> nil) and Use32 then MaskPlane := Plane8To32(MaskPlane) (* compose2 *)
      else if (MaskPlane <> nil) and Use16 then
      begin
        (* masks are 16-bit too in a 16-bit file *)
        SetLength(AdjData, Length(MaskPlane) * 2);
        for K := 0 to High(MaskPlane) do
        begin
          AdjData[K * 2] := MaskPlane[K];
          AdjData[K * 2 + 1] := MaskPlane[K];
        end;
        MaskPlane := AdjData;
        AdjData := nil;
      end;
      NC := 4;
      if MaskPlane <> nil then NC := 5;
      SetLength(Chan[I], NC);
      SetLength(ChIds[I], NC);
      ChIds[I][0] := -1;
      ChIds[I][1] := 0;
      ChIds[I][2] := 1;
      ChIds[I][3] := 2;
      for C := 0 to 3 do
        if Empty then
          Chan[I][C] := EncodePlane(nil, 0, 0, Big)
        else if Use32 then (* compose2: floats, raw *)
        begin
          Hi := ObjHi(O);
          if Hi <> nil then Chan[I][C] := EncodeRaw(ExtractPlane32(Hi, (C + 3) mod 4, Sc))
          else
          begin
            Hi := TRaster16.Create(O.Raster.Width, O.Raster.Height);
            try
              RasterToRaster16(O.Raster, Hi);
              Chan[I][C] := EncodeRaw(ExtractPlane32(Hi, (C + 3) mod 4, Sc));
            finally
              Hi.Free;
            end;
          end;
        end
        else if Use16 and (ObjHi(O) <> nil) then
          Chan[I][C] := EncodePlane(ExtractPlane16(ObjHi(O), (C + 3) mod 4), O.Raster.Width * 2,
            O.Raster.Height, Big)
        else
          Chan[I][C] := EncodePlane(ExtractPlane(O.Raster, (C + 3) mod 4), O.Raster.Width,
            O.Raster.Height, Big);
      if MaskPlane <> nil then
      begin
        ChIds[I][4] := -2;
        if Use32 then Chan[I][4] := EncodeRaw(MaskPlane) (* compose2 *)
        else if Use16 then Chan[I][4] := EncodePlane(MaskPlane, MW * 2, MH, Big)
        else Chan[I][4] := EncodePlane(MaskPlane, MW, MH, Big);
      end;
      if Empty then
      begin
        W32(LI, 0); W32(LI, 0); W32(LI, 0); W32(LI, 0);
      end
      else
      begin
        W32(LI, Cardinal(O.Top));
        W32(LI, Cardinal(O.Left));
        W32(LI, Cardinal(O.Top + O.Raster.Height));
        W32(LI, Cardinal(O.Left + O.Raster.Width));
      end;
      W16(LI, NC);
      for C := 0 to NC - 1 do
      begin
        W16(LI, ChIds[I][C]);
        WLen(LI, Length(Chan[I][C]), Big);
      end;
      WKey(LI, '8BIM');
      if Recs[I].Divider then WKey(LI, 'norm') else WKey(LI, BlendToPsdKey(O.BlendMode));
      if Recs[I].Divider then W8(LI, 255) else W8(LI, O.Opacity);
      if (not Recs[I].Divider) and O.Clipped then W8(LI, 1) else W8(LI, 0);
      Flags := 8;
      if Empty then Flags := Flags or 16;
      (* ---- shapeedit ---- a shape layer: its pixels are drawn from its path *)
      if not Recs[I].Divider and (O.PsdKind = PsdKindFill) and PsdKeepValid(O) and
        (PsdKeepHas(O.PsdKeep, 'vmsk') or PsdKeepHas(O.PsdKeep, 'vsms')) then Flags := Flags or 16;
      (* ---- end shapeedit ---- *)
      if (not Recs[I].Divider) and not O.Visible then Flags := Flags or 2;
      W8(LI, Flags);
      W8(LI, 0);
      (* extra data *)
      Extra.Clear;
      (* ---- vecshape ---- the vector mask's density and feather (and the
         user mask's beside it): mask data with the parameters *)
      VParams := nil;
      if not Recs[I].Divider then VParams := MaskParamBytes(O); (* maskfeather: raster masks too *)
      if Length(VParams) > 0 then
      begin
        K := 18 + Length(VParams);
        Pad := (4 - K mod 4) mod 4;
        W32(Extra, K + Pad);
        W32(Extra, Cardinal(MaskRect.Top));
        W32(Extra, Cardinal(MaskRect.Left));
        W32(Extra, Cardinal(MaskRect.Bottom));
        W32(Extra, Cardinal(MaskRect.Right));
        W8(Extra, MaskDef);
        W8(Extra, MaskFlags or 16);
        WBuf(Extra, VParams);
        for K := 1 to Pad do W8(Extra, 0);
      end
      else
      (* ---- end vecshape ---- *)
      if MaskPlane <> nil then
      begin
        W32(Extra, 20);
        W32(Extra, Cardinal(MaskRect.Top));
        W32(Extra, Cardinal(MaskRect.Left));
        W32(Extra, Cardinal(MaskRect.Bottom));
        W32(Extra, Cardinal(MaskRect.Right));
        W8(Extra, MaskDef);
        W8(Extra, MaskFlags);
        W16(Extra, 0);
      end
      else
        W32(Extra, 0); (* no mask *)
      W32(Extra, 0); (* no blending ranges *)
      if Recs[I].Divider then Name := '</Layer group>' else Name := O.Name;
      UName := StrToUni(Name);
      NLen := Min(Length(UName), 255);
      W8(Extra, NLen);
      for K := 1 to NLen do
        if Ord(UName[K]) < 128 then W8(Extra, Ord(UName[K])) else W8(Extra, Ord('?'));
      Pad := ((NLen + 1 + 3) and not 3) - (NLen + 1);
      for K := 1 to Pad do W8(Extra, 0);
      (* unicode name *)
      N := Length(UName);
      WKey(Extra, '8BIM');
      WKey(Extra, 'luni');
      K := 4 + N * 2;
      Pad := (4 - K mod 4) mod 4;
      W32(Extra, K + Pad);
      W32(Extra, N);
      for K := 1 to N do W16(Extra, Ord(UName[K]));
      for K := 1 to Pad do W8(Extra, 0);
      (* groups *)
      if Recs[I].Divider then
      begin
        WKey(Extra, '8BIM');
        WKey(Extra, 'lsct');
        W32(Extra, 4);
        W32(Extra, 3);
      end
      else if IsGroup then
      begin
        WKey(Extra, '8BIM');
        WKey(Extra, 'lsct');
        W32(Extra, 12);
        if (O is TImgGroup) and TImgGroup(O).Collapsed then W32(Extra, 2) else W32(Extra, 1);
        WKey(Extra, '8BIM');
        WKey(Extra, BlendToPsdKey(O.BlendMode));
        (* ---- shapemask ---- an artboard's blocks *)
        FxB := PsdArtboardBlocks(O);
        K := 0;
        while PsdKeepBlock(FxB, K, Name, AdjKey, X, N) do
        begin
          Inc(K);
          WriteBlock(Extra, AdjKey, Copy(FxB, X, N), Big);
        end;
        (* ---- end shapemask ---- *)
        (* ---- frame12 ---- a frame's blocks *)
        FxB := PsdFrameBlocks(Doc, O);
        K := 0;
        while PsdKeepBlock(FxB, K, Name, AdjKey, X, N) do
        begin
          Inc(K);
          WriteBlock(Extra, AdjKey, Copy(FxB, X, N), Big);
        end;
        (* ---- end frame12 ---- *)
      end;
      (* adjustment layers; then the kept blocks while the object is unchanged *)
      KeepOk := (not Recs[I].Divider) and PsdKeepValid(O);
      OwnAdj := False;
      if A <> nil then
      begin
        OwnAdj := not KeptAdjustmentValid(A);
        if OwnAdj and PsdWriteAdjustment(A.Params, AdjKey, AdjData) then
          WriteBlock(Extra, AdjKey, AdjData, Big);
        (* ---- curvesbc ---- modern Brightness/Contrast: its descriptor too *)
        if OwnAdj and PsdWriteAdjustmentExtra(A.Params, AdjKey, AdjData) then
          WriteBlock(Extra, AdjKey, AdjData, Big);
        (* ---- end curvesbc ---- *)
        (* ---- labmix ---- the working-space data (private block) *)
        if Length(A.WsAdjust) > 0 then WriteBlock(Extra, 'fxWS', A.WsAdjust, Big);
        (* ---- end labmix ---- *)
      end;
      if KeepOk then WriteKept(Extra, PsdBlendPatchKeep(O, O.PsdKeep), Big, OwnAdj); (* blendopt *)
      (* ---- vecstroke ---- a moved or re-kept shape keeps its path as a
         vector mask (not when its own stroke reaches past the path) *)
      if not KeepOk and not Recs[I].Divider and (ObjVecMask(O) = nil) and (ObjVecShape(O) <> nil) and
        not (VecHasStroke(ObjVecShape(O)) and (ObjVecShape(O).Stroke.Align <> 0)) then
        WriteBlock(Extra, 'vmsk', PsdVecBlock(ObjVecShape(O), Doc.Width, Doc.Height, O.Left, O.Top), Big);
      (* ---- end vecstroke ---- *)
      (* ---- vecshape ---- a changed object keeps its vector mask *)
      if not KeepOk and not Recs[I].Divider and (ObjVecMask(O) <> nil) then
      begin
        VecMaskOrigin(O, ObjVecMask(O), X, N);
        WriteBlock(Extra, ObjVecMask(O).Key, PsdVecBlock(ObjVecMask(O), Doc.Width, Doc.Height, X, N), Big);
      end;
      (* ---- end vecshape ---- *)
      (* ---- fxpsd ---- layer effects, fill opacity *)
      if not Recs[I].Divider then
      begin
        FxB := PsdFxBlocks(Doc, O);
        K := 0;
        while PsdKeepBlock(FxB, K, Name, AdjKey, X, N) do
        begin
          Inc(K);
          WriteBlock(Extra, AdjKey, Copy(FxB, X, N), Big);
        end;
        (* ---- blendopt ---- the blending options the kept blocks do not hold *)
        if KeepOk then FxB := PsdBlendBlocks(O, O.PsdKeep) else FxB := PsdBlendBlocks(O, nil);
        K := 0;
        while PsdKeepBlock(FxB, K, Name, AdjKey, X, N) do
        begin
          Inc(K);
          WriteBlock(Extra, AdjKey, Copy(FxB, X, N), Big);
        end;
        (* ---- end blendopt ---- *)
      end;
      (* ---- end fxpsd ---- *)
      (* ---- smartadj: an edited or new smart object (ImgSmartObj) ---- *)
      if (O is TSmartObject) and not KeepOk then
      begin
        AdjData := SmartPsdLayerBlock(TSmartObject(O));
        if Length(AdjData) > 0 then WriteBlock(Extra, 'SoLd', AdjData, Big);
      end;
      (* ---- end smartadj ---- *)
      (* ---- cmykdata ---- the layer's own inks while its pixels are
         unchanged (private block, ImgCmykPlane) *)
      if not Recs[I].Divider and (ObjCmykPlane(O) <> nil) then
        WriteBlock(Extra, CmykPsdKey, CmykPlaneEncode(ObjCmykPlane(O), True), Big);
      (* ---- end cmykdata ---- *)
      (* ---- lab13 ---- a Lab document's own Lab values (private block,
         ImgLabPlane) *)
      if not Recs[I].Divider and Doc.LabBlend and (ObjLabPlane(O) <> nil) then
      begin
        LabRec := LabPlaneEncode(O, True);
        if Length(LabRec) > 0 then WriteBlock(Extra, LabPsdKey, LabRec, Big);
      end;
      (* ---- end lab13 ---- *)
      W32(LI, Extra.Size);
      LI.CopyFrom(Extra, 0);
    end;
    for I := 0 to High(Recs) do
      for C := 0 to High(Chan[I]) do WBuf(LI, Chan[I][C]);
    if LI.Size mod 2 <> 0 then W8(LI, 0);
    (* layer and mask information section *)
    WLen(Body, LI.Size, Big);
    Body.CopyFrom(LI, 0);
    W32(Body, 0); (* global layer mask info *)
    (* document-level blocks kept from the file read (smart object data...) *)
    MaskRepl := SmartPsdFilterMaskBlock(Doc, MaskKey, MaskData); (* smartfx2: filter masks *)
    K := 0;
    while PsdKeepBlock(Doc.PsdGlobalKeep, K, Name, AdjKey, X, N) do
    begin
      Inc(K);
      if MaskRepl and ((AdjKey = 'FXid') or (AdjKey = 'FEid')) then Continue; (* smartfx2 *)
      WKey(Body, Name);
      WKey(Body, AdjKey);
      WLen(Body, N, Big and PsdIsBigKey(AdjKey));
      if N > 0 then Body.WriteBuffer(Doc.PsdGlobalKeep[X], N);
      (* ---- livetext: readers round the block's length up to 4, so pad by
         the length, not by the position (which shifts when a layer's
         size changes, e.g. an edited text layer) ---- *)
      for C := 1 to (4 - N mod 4) mod 4 do W8(Body, 0);
      (* ---- end livetext ---- *)
    end;
    (* ---- smartadj: embedded files of edited or new smart objects ---- *)
    if SmartPsdGlobalBlock(Doc, AdjKey, AdjData) then
    begin
      WKey(Body, '8BIM');
      WKey(Body, AdjKey);
      WLen(Body, Length(AdjData), Big and PsdIsBigKey(AdjKey));
      WBuf(Body, AdjData);
      (* smartfx2: padded by the length (as livetext), not by the position:
         a block after it was misread *)
      for C := 1 to (4 - Length(AdjData) mod 4) mod 4 do W8(Body, 0);
    end;
    (* ---- end smartadj ---- *)
    (* ---- smartfx2: the smart filter masks ('FEid', ImgSmartObj) ---- *)
    if MaskRepl and (Length(MaskData) > 0) then
    begin
      WKey(Body, '8BIM');
      WKey(Body, MaskKey);
      WLen(Body, Length(MaskData), Big and PsdIsBigKey(MaskKey));
      WBuf(Body, MaskData);
      for C := 1 to (4 - Length(MaskData) mod 4) mod 4 do W8(Body, 0);
    end;
    (* ---- end smartfx2 ---- *)
    (* ---- fxpsd ---- patterns the effects use that the file did not hold *)
    FxB := PsdFxGlobalBlocks(Doc);
    K := 0;
    while PsdKeepBlock(FxB, K, Name, AdjKey, X, N) do
    begin
      Inc(K);
      WKey(Body, Name);
      WKey(Body, AdjKey);
      WLen(Body, N, Big and PsdIsBigKey(AdjKey));
      if N > 0 then Body.WriteBuffer(FxB[X], N);
      for C := 1 to (4 - N mod 4) mod 4 do W8(Body, 0); (* padded by the length, as livetext *)
    end;
    (* ---- end fxpsd ---- *)
    WLen(S, Body.Size, Big);
    S.CopyFrom(Body, 0);
  finally
    LI.Free;
    Extra.Free;
    Body.Free;
  end;

  (* ---- compose2 ---- 32-bit: floats, raw, matted over white in linear
     light (Photoshop's merged image) *)
  if Use32 then
  begin
    Flat16 := TRaster16.Create(0, 0);
    try
      HiComposite(Doc, Flat16);
      W16(S, 0);
      for C := 0 to 3 do
      begin
        Planes[C] := ExtractPlane32(Flat16, C, Sc);
        if C < 3 then
          for K := 0 to Flat16.Width * Flat16.Height - 1 do
            if Flat16.Data[K].A < 65535 then
            begin
              Av := Flat16.Data[K].A / 65535;
              case C of
                0: PutF32(Planes[C], K, Lin32Dec16(Flat16.Data[K].R) * Sc * Av + (1 - Av));
                1: PutF32(Planes[C], K, Lin32Dec16(Flat16.Data[K].G) * Sc * Av + (1 - Av));
              else
                PutF32(Planes[C], K, Lin32Dec16(Flat16.Data[K].B) * Sc * Av + (1 - Av));
              end;
            end;
        WBuf(S, Planes[C]);
        Planes[C] := nil;
      end;
    finally
      Flat16.Free;
    end;
    Exit;
  end;
  (* ---- end compose2 ---- *)
  (* merged composite, RLE *)
  if Use16 then
  begin
    Flat16 := TRaster16.Create(0, 0);
    Cnt := TMemoryStream.Create;
    Dat := TMemoryStream.Create;
    try
      HiComposite(Doc, Flat16);
      for K := 0 to Flat16.Width * Flat16.Height - 1 do
        if (Flat16.Data[K].A > 0) and (Flat16.Data[K].A < 65535) then
        begin
          Q := Flat16.Data[K];
          Q.R := Matte16(Q.R, Q.A);
          Q.G := Matte16(Q.G, Q.A);
          Q.B := Matte16(Q.B, Q.A);
          Flat16.Data[K] := Q;
        end;
      W16(S, 1);
      for C := 0 to 3 do
        EncodePlaneRows(ExtractPlane16(Flat16, C), Flat16.Width * 2, Flat16.Height, Cnt, Dat, Big);
      S.CopyFrom(Cnt, 0);
      S.CopyFrom(Dat, 0);
    finally
      Flat16.Free;
      Cnt.Free;
      Dat.Free;
    end;
    Exit;
  end;
  Flat := TRaster.Create(0, 0);
  Cnt := TMemoryStream.Create;
  Dat := TMemoryStream.Create;
  try
    Doc.Composite(Flat, False);
    (* the merged image is stored composited over white (as Photoshop does) *)
    for K := 0 to Flat.Width * Flat.Height - 1 do
      if (Flat.Data[K].A > 0) and (Flat.Data[K].A < 255) then
      begin
        Px := Flat.Data[K];
        Px.R := Matte(Px.R, Px.A);
        Px.G := Matte(Px.G, Px.A);
        Px.B := Matte(Px.B, Px.A);
        Flat.Data[K] := Px;
      end;
    for C := 0 to 3 do Planes[C] := ExtractPlane(Flat, C);
    W16(S, 1);
    for C := 0 to 3 do EncodePlaneRows(Planes[C], Flat.Width, Flat.Height, Cnt, Dat, Big);
    S.CopyFrom(Cnt, 0);
    S.CopyFrom(Dat, 0);
  finally
    Flat.Free;
    Cnt.Free;
    Dat.Free;
  end;
end;

(* ---- greyadj: a greyscale document is saved as a greyscale file ---- *)
procedure WritePsdMode(Doc: TImgDocument; S: TStream; Big: Boolean);
var
  M: TMemoryStream;
  B: TBytes;
begin
  if not Doc.GreyMode then
  begin
    WritePsd(Doc, S, Big);
    Exit;
  end;
  M := TMemoryStream.Create;
  try
    WritePsd(Doc, M, Big);
    SetLength(B, M.Size);
    if M.Size > 0 then Move(M.Memory^, B[0], M.Size);
  finally
    M.Free;
  end;
  B := PsdRgbToGrey(B, Doc.GreyIcc);
  if Length(B) > 0 then S.WriteBuffer(B[0], Length(B));
end;
(* ---- end greyadj ---- *)

procedure SavePsdToStream(Doc: TImgDocument; S: TStream);
begin
  WritePsdMode(Doc, S, False); (* greyadj *)
end;

procedure SavePsbToStream(Doc: TImgDocument; S: TStream);
begin
  WritePsdMode(Doc, S, True); (* greyadj *)
end;

function LoadPsbFromStream(S: TStream): TImgDocument;
begin
  Result := LoadPsdFromStream(S);
end;

initialization
  RegisterImageFormat('.psd', 'Adobe Photoshop', LoadPsdFromStream, SavePsdToStream, IsPsdSignature);
  RegisterImageFormat('.psb', 'Photoshop Large Document', LoadPsbFromStream, SavePsbToStream, IsPsbSignature);
end.
