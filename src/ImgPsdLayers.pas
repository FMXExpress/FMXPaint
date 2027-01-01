unit ImgPsdLayers;

(*
  FMXPaint - Photoshop file helpers used by ImgPsd:

  - colour modes: CMYK (ImgCmyk: through the file's ICC profile when it
    has one, else FMXPaint's generic CMYK profile), Lab (D50, Bradford-adapted to sRGB,
    exact maths), 32-bit float (linear light, sRGB-encoded), Bitmap,
    Duotone and Multichannel (shown as grey);
  - adjustment layers: the blocks levl, curv, brit / CgEd, hue2, blnc,
    nvrt, thrs, post, grdm, mixr, phfl, expA and blwh <-> ImgAdjust
    parameters (read; written back for every kind but the Filter type);
  - the raw blocks kept per object (TImgObject.PsdKeep) and per document
    (TImgDocument.PsdGlobalKeep) for the round trip: text, smart objects,
    effects, vector data and anything else this program does not edit are
    written back unchanged as long as the object's pixels and position are
    unchanged (a signature taken when the file was read), and dropped once
    they change (Photoshop would otherwise redraw them over the edit);
  - why a file cannot look the same as editable objects (layer effects,
    fill opacity, smart filters, adjustments this program does not have,
    vector masks, "Blend If" ranges...), for the open option "Use
    Photoshop's flattened preview for appearance";
  - the .fxp chunk 'PSDX' that keeps PsdKind / PsdKeep / PsdGlobalKeep in
    FMXPaint files: u32 index ($FFFFFFFF = document), u8 kind, u32 length,
    bytes; repeated.

  PsdKeep layout: 'FPK1', u32 signature, then blocks: 4-byte signature
  ('8BIM' / '8B64'), 4-byte key, u32 length, data.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTone, ImgAdjust;

const
  PsdKindPixels = 0;
  PsdKindText = 1;
  PsdKindSmart = 2;
  PsdKindFill = 3;       (* shape / solid colour / gradient / pattern fill *)
  PsdKindOther = 4;      (* an adjustment this program does not have (kept, not shown) *)
  PsdKindPreview = 250;  (* "Photoshop preview": not written back *)
  PsdKindContainer = 251;(* the group holding the editable layers: unwrapped on save *)

type
  TPsdPlanes = array of TBytes;

  (* CMYK -> RGB: C, M, Y, K planes as stored (255 = no ink), N pixels;
     fills R, G, B. Return False to use the plain formula. *)
  TPsdCmykToRgb = function(const C, M, Y, K: TBytes; N: Integer; const Icc: TBytes;
    var R, G, B: TBytes): Boolean;

  (* the open option: Reasons lists what editable objects cannot show
     (one per line). Return True to show Photoshop's flattened preview. *)
  TPsdAppearanceChoice = function(const FileName, Reasons: string): Boolean;

var
  (* default: ImgIcc when the file embeds a CMYK profile *)
  PsdCmykToRgbHook: TPsdCmykToRgb = nil;
  (* nil = editable layers *)
  PsdAppearanceHook: TPsdAppearanceChoice = nil;
  (* tests: always add the preview when the file has layers *)
  PsdForcePreview: Boolean = False;
  (* the reasons found in the last file read ('' = none) and whether the
     preview was used *)
  PsdLastReasons: string = '';
  PsdLastUsedPreview: Boolean = False;
  (* False: the file's merged image is blank ("maximize compatibility" off) *)
  PsdLastMergedValid: Boolean = True;
  (* the writing program named in the file's version information ('' = none) *)
  PsdLastWriter: string = '';
  (* a note about the colour mode of the last file read ('' = RGB / grey) *)
  PsdLastModeNote: string = '';

(* ---- colour ---- *)
(* Converts the colour planes P8[0..] (8-bit) / P16[0..] (big-endian 16-bit,
   or nil) of N pixels in colour mode Mode to RGB (3 planes) or grey
   (1 plane); returns the number of planes. Depth 32: P16 holds linear
   light, sRGB-encoded here. *)
function PsdConvertColour(Mode, Depth: Integer; var P8, P16: TPsdPlanes; NColor, N: Integer;
  const Icc: TBytes): Integer;
procedure PsdLabToRgb(L, A, B: Double; out R, G, Bl: Double);
(* the inverse of PsdLabToRgb (R, G, B 0..1, sRGB) *)
procedure PsdRgbToLab(R, G, Bl: Double; out L, A, B: Double);
(* Lab documents (Doc.LabBlend): "normal" mixing of Src over Dst with
   coverage Cov (0..255, times Src's alpha), done on the Lab values as
   Photoshop does in a Lab file; straight alpha *)
procedure PsdLabMixPixel(var Dst: TPixel; const Src: TPixel; Cov: Integer);
(* the same at 16 bits (values and Cov 0..65535) *)
procedure PsdLabMix16(var DR, DG, DB, DA: Word; SR, SG, SB, SA: Word; Cov: Integer);
procedure PsdLinearPlaneToSrgb(var P16: TBytes; N: Integer);

(* ---- adjustment layers ---- *)
function PsdIsAdjustmentKey(const Key: string): Boolean;
(* Exact = False: the file uses options this program does not have *)
function PsdReadAdjustment(const Key: string; const D: TBytes; Ofs, Len: Integer;
  out P: TAdjustParams; out Exact: Boolean): Boolean;
function PsdWriteAdjustment(const P: TAdjustParams; out Key: string; out D: TBytes): Boolean;
(* ---- curvesbc ---- a second block to write after PsdWriteAdjustment's:
   'CgEd' (the descriptor Photoshop reads first) for a modern
   Brightness/Contrast; False = none *)
function PsdWriteAdjustmentExtra(const P: TAdjustParams; out Key: string; out D: TBytes): Boolean;
(* greyscale files store their curve and levels for the grey channel under
   channel id 1 (read as red): moved to the composite (master) *)
procedure PsdGrayChannelToMaster(var P: TAdjustParams);
(* ---- end curvesbc ---- *)
(* False when this program's version of the adjustment gives visibly
   different results from Photoshop's for these settings (curvesbc:
   Brightness/Contrast in its modern form) *)
function PsdAdjustmentMatchesPhotoshop(const P: TAdjustParams): Boolean;

(* ---- kept blocks ---- *)
function PsdObjSignature(O: TImgObject): Cardinal;
procedure PsdKeepAdd(var K: TBytes; const Sig, Key: string; const D: TBytes; Ofs, Len: Integer);
function PsdKeepCount(const K: TBytes): Integer;
(* the I-th block: Ofs / Len of its data in K *)
function PsdKeepBlock(const K: TBytes; Index: Integer; out Sig, Key: string; out Ofs, Len: Integer): Boolean;
function PsdKeepHas(const K: TBytes; const Key: string): Boolean;
(* the object's kept blocks are still valid (pixels and position unchanged) *)
function PsdKeepValid(O: TImgObject): Boolean;
procedure PsdKeepSeal(O: TImgObject);
(* drops the kept blocks of objects that changed *)
procedure PsdDropStaleKeeps(Doc: TImgDocument);
(* keys whose length is 8 bytes in a PSB file *)
function PsdIsBigKey(const Key: string): Boolean;

(* ---- descriptor scanning (best effort, for flags inside descriptors) ---- *)
function PsdDescFind(const D: TBytes; Ofs, Len: Integer; const Key, TypeKey: string; From: Integer = -1): Integer;
function PsdDescBool(const D: TBytes; Ofs, Len: Integer; const Key: string; Default: Boolean): Boolean;
function PsdDescAnyBoolTrue(const D: TBytes; Ofs, Len: Integer; const Key: string): Boolean;
function PsdDescLong(const D: TBytes; Ofs, Len: Integer; const Key: string; Default: Integer): Integer;
function PsdDescDouble(const D: TBytes; Ofs, Len: Integer; const Key: string; Default: Double): Double;

(* ---- reasons ---- *)
procedure PsdAddReason(var Reasons: string; const Reason: string);

implementation

uses
  ImgFile, ImgIcc, ImgCmyk,
  ImgPsdAdjMore, (* smartadj *)
  ImgAdjustPs, (* curvesbc *)
  ImgHueSat, (* huesat *)
  ImgGradMap; (* adjmore *)

(* ====================================================================== *)
(* byte helpers                                                            *)
(* ====================================================================== *)

function BU16(const D: TBytes; P: Integer): Integer;
begin
  if (P < 0) or (P + 2 > Length(D)) then Result := 0
  else Result := (Integer(D[P]) shl 8) or D[P + 1];
end;

function BI16(const D: TBytes; P: Integer): Integer;
begin
  Result := BU16(D, P);
  if Result >= 32768 then Dec(Result, 65536);
end;

function BU32(const D: TBytes; P: Integer): Cardinal;
begin
  if (P < 0) or (P + 4 > Length(D)) then Result := 0
  else Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

function BF32(const D: TBytes; P: Integer): Single;
var
  C: Cardinal;
  S: Single;
begin
  C := BU32(D, P);
  Move(C, S, 4);
  Result := S;
end;

function BF64(const D: TBytes; P: Integer): Double;
var
  Q: UInt64;
  F: Double;
begin
  if (P < 0) or (P + 8 > Length(D)) then
  begin
    Result := 0;
    Exit;
  end;
  Q := (UInt64(BU32(D, P)) shl 32) or BU32(D, P + 4);
  Move(Q, F, 8);
  Result := F;
end;

type
  TOut = record
    B: TBytes;
    N: Integer;
  end;

procedure O8(var O: TOut; V: Integer);
begin
  if O.N >= Length(O.B) then SetLength(O.B, O.N * 2 + 64);
  O.B[O.N] := V and $FF;
  Inc(O.N);
end;

procedure O16(var O: TOut; V: Integer);
begin
  O8(O, V shr 8);
  O8(O, V);
end;

procedure O32(var O: TOut; V: Cardinal);
begin
  O8(O, Integer(V shr 24));
  O8(O, Integer(V shr 16));
  O8(O, Integer(V shr 8));
  O8(O, Integer(V));
end;

procedure OF32(var O: TOut; V: Single);
var
  C: Cardinal;
begin
  Move(V, C, 4);
  O32(O, C);
end;

procedure OKey(var O: TOut; const K: string);
var
  I: Integer;
begin
  for I := 1 to 4 do
    if I <= Length(K) then O8(O, Ord(K[I])) else O8(O, 32);
end;

function OBytes(var O: TOut): TBytes;
begin
  Result := Copy(O.B, 0, O.N);
end;

function KeyAt(const D: TBytes; P: Integer): string;
var
  I: Integer;
begin
  Result := '';
  if (P < 0) or (P + 4 > Length(D)) then Exit;
  for I := 0 to 3 do Result := Result + Chr(D[P + I]);
end;

(* ====================================================================== *)
(* colour                                                                  *)
(* ====================================================================== *)

type
  TSrgbLutTab = array of Word; (* start20: named, so a local table can be assigned *)

var
  LabMat: array[0..2, 0..2] of Double;
  LabInv: array[0..2, 0..2] of Double;  (* linear sRGB -> XYZ (D50) *)
  SrgbDecLut: array[0..255] of Double;  (* 8-bit sRGB -> linear *)
  SrgbLut: TSrgbLutTab; (* linear 0..65535 -> sRGB 0..65535 *)
  (* start20: SrgbLut is built on first use (EnsureSrgbLut) *)
  SrgbLutDone: Boolean = False;
  SrgbLutLock: TMultiReadExclusiveWriteSynchronizer = nil;

function SrgbEncode(V: Double): Double;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if V <= 0.0031308 then Result := V * 12.92
  else Result := 1.055 * Power(V, 1 / 2.4) - 0.055;
end;

function SrgbDecode(V: Double): Double;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if V <= 0.04045 then Result := V / 12.92
  else Result := Power((V + 0.055) / 1.055, 2.4);
end;

procedure InvertLabMat;
var
  Det: Double;
  M: array[0..2, 0..2] of Double;
  I, J: Integer;
begin
  for I := 0 to 2 do
    for J := 0 to 2 do M[I, J] := LabMat[I, J];
  Det := M[0, 0] * (M[1, 1] * M[2, 2] - M[1, 2] * M[2, 1]) -
    M[0, 1] * (M[1, 0] * M[2, 2] - M[1, 2] * M[2, 0]) +
    M[0, 2] * (M[1, 0] * M[2, 1] - M[1, 1] * M[2, 0]);
  LabInv[0, 0] := (M[1, 1] * M[2, 2] - M[1, 2] * M[2, 1]) / Det;
  LabInv[0, 1] := (M[0, 2] * M[2, 1] - M[0, 1] * M[2, 2]) / Det;
  LabInv[0, 2] := (M[0, 1] * M[1, 2] - M[0, 2] * M[1, 1]) / Det;
  LabInv[1, 0] := (M[1, 2] * M[2, 0] - M[1, 0] * M[2, 2]) / Det;
  LabInv[1, 1] := (M[0, 0] * M[2, 2] - M[0, 2] * M[2, 0]) / Det;
  LabInv[1, 2] := (M[0, 2] * M[1, 0] - M[0, 0] * M[1, 2]) / Det;
  LabInv[2, 0] := (M[1, 0] * M[2, 1] - M[1, 1] * M[2, 0]) / Det;
  LabInv[2, 1] := (M[0, 1] * M[2, 0] - M[0, 0] * M[2, 1]) / Det;
  LabInv[2, 2] := (M[0, 0] * M[1, 1] - M[0, 1] * M[1, 0]) / Det;
end;

procedure InitColour;
const
  (* Bradford D50 -> D65 *)
  Br: array[0..2, 0..2] of Double = (
    (0.9555766, -0.0230393, 0.0631636),
    (-0.0282895, 1.0099416, 0.0210077),
    (0.0122982, -0.0204830, 1.3299098));
  (* XYZ (D65) -> linear sRGB *)
  Sr: array[0..2, 0..2] of Double = (
    (3.2404542, -1.5371385, -0.4985314),
    (-0.9692660, 1.8760108, 0.0415560),
    (0.0556434, -0.2040259, 1.0572252));
var
  I, J, K: Integer;
  S: Double;
begin
  for I := 0 to 2 do
    for J := 0 to 2 do
    begin
      S := 0;
      for K := 0 to 2 do S := S + Sr[I, K] * Br[K, J];
      LabMat[I, J] := S;
    end;
  InvertLabMat;
  for I := 0 to 255 do SrgbDecLut[I] := SrgbDecode(I / 255);
end;

function LabFInv(T: Double): Double;
const
  D = 6 / 29;
begin
  if T > D then Result := T * T * T
  else Result := 3 * D * D * (T - 4 / 29);
end;

procedure PsdLabToRgb(L, A, B: Double; out R, G, Bl: Double);
var
  FY, X, Y, Z: Double;
begin
  FY := (L + 16) / 116;
  X := 0.9642 * LabFInv(FY + A / 500);
  Y := LabFInv(FY);
  Z := 0.8249 * LabFInv(FY - B / 200);
  R := SrgbEncode(LabMat[0, 0] * X + LabMat[0, 1] * Y + LabMat[0, 2] * Z);
  G := SrgbEncode(LabMat[1, 0] * X + LabMat[1, 1] * Y + LabMat[1, 2] * Z);
  Bl := SrgbEncode(LabMat[2, 0] * X + LabMat[2, 1] * Y + LabMat[2, 2] * Z);
end;

function LabF(T: Double): Double;
const
  D = 6 / 29;
begin
  if T > D * D * D then Result := Power(T, 1 / 3)
  else Result := T / (3 * D * D) + 4 / 29;
end;

procedure LinToLab(RL, GL, BL: Double; out L, A, B: Double);
var
  X, Y, Z, FX, FY, FZ: Double;
begin
  X := LabInv[0, 0] * RL + LabInv[0, 1] * GL + LabInv[0, 2] * BL;
  Y := LabInv[1, 0] * RL + LabInv[1, 1] * GL + LabInv[1, 2] * BL;
  Z := LabInv[2, 0] * RL + LabInv[2, 1] * GL + LabInv[2, 2] * BL;
  FX := LabF(X / 0.9642);
  FY := LabF(Y);
  FZ := LabF(Z / 0.8249);
  L := 116 * FY - 16;
  A := 500 * (FX - FY);
  B := 200 * (FY - FZ);
end;

procedure PsdRgbToLab(R, G, Bl: Double; out L, A, B: Double);
begin
  LinToLab(SrgbDecode(R), SrgbDecode(G), SrgbDecode(Bl), L, A, B);
end;

(* mixes linear-light colours S over D in Lab; W = weights; out sRGB 0..1 *)
procedure MixLab(SRl, SGl, SBl, DRl, DGl, DBl, WS, WD: Double; out R, G, Bl: Double);
var
  L1, A1, B1, L2, A2, B2, WO: Double;
begin
  WO := WS + WD;
  LinToLab(SRl, SGl, SBl, L1, A1, B1);
  LinToLab(DRl, DGl, DBl, L2, A2, B2);
  PsdLabToRgb((L1 * WS + L2 * WD) / WO, (A1 * WS + A2 * WD) / WO, (B1 * WS + B2 * WD) / WO, R, G, Bl);
end;

(* ---- hifx16 ---- the Lab of an 8-bit colour, kept (direct-mapped, a
   check word against a slot another thread is writing): as LinToLab of
   its linear values, without the three cube roots each time *)
type
  TLab8Entry = record
    Check: Cardinal;
    V: array[0..2] of Double;
  end;
  TLab8Bits = array[0..5] of Cardinal;
  PLab8Bits = ^TLab8Bits;

var
  GLab8: array of TLab8Entry;

function Lab8Check(Key: Cardinal; const V: array of Double): Cardinal;
var
  Q: PLab8Bits;
begin
  Q := PLab8Bits(@V[0]);
  Result := ((Key + 1) * 2654435761) xor ((Q^[0] xor (Q^[1] * 2654435761)) * 2246822519) xor
    ((Q^[2] xor (Q^[3] * 2654435761)) * 3266489917) xor
    ((Q^[4] xor (Q^[5] * 2654435761)) * 668265263);
  if Result = 0 then Result := 1;
end;

procedure Lab8(R, G, B: Byte; out L, A, Bb: Double);
var
  Key, Ck, H: Cardinal;
  E: ^TLab8Entry;
  V: array[0..2] of Double;
begin
  Key := (Cardinal(R) shl 16) or (Cardinal(G) shl 8) or B;
  H := Key * Cardinal(2654435761);
  E := @GLab8[H shr 16];
  Ck := E^.Check;
  V[0] := E^.V[0];
  V[1] := E^.V[1];
  V[2] := E^.V[2];
  if Ck <> Lab8Check(Key, V) then
  begin
    LinToLab(SrgbDecLut[R], SrgbDecLut[G], SrgbDecLut[B], V[0], V[1], V[2]);
    E^.Check := 0;
    E^.V[0] := V[0];
    E^.V[1] := V[1];
    E^.V[2] := V[2];
    E^.Check := Lab8Check(Key, V);
  end;
  L := V[0];
  A := V[1];
  Bb := V[2];
end;

(* the same for a 16-bit colour (its own table; the entry keeps B, the
   check R and G) *)
type
  TLab16Entry = record
    Check: Cardinal;
    B: Cardinal;
    V: array[0..2] of Double;
  end;

var
  GLab16: array of TLab16Entry;

procedure Lab16(R, G, B: Word; out L, A, Bb: Double);
var
  Key, Ck, EB, H: Cardinal;
  E: ^TLab16Entry;
  V: array[0..2] of Double;
begin
  Key := (Cardinal(R) shl 16) or G;
  H := (Key xor (Cardinal(B) * Cardinal(2246822519))) * Cardinal(2654435761);
  E := @GLab16[H shr 16];
  Ck := E^.Check;
  EB := E^.B;
  V[0] := E^.V[0];
  V[1] := E^.V[1];
  V[2] := E^.V[2];
  if (EB <> B) or (Ck <> Lab8Check(Key, V)) then
  begin
    LinToLab(SrgbDecode(R / 65535), SrgbDecode(G / 65535), SrgbDecode(B / 65535), V[0], V[1], V[2]);
    E^.Check := 0;
    E^.B := B;
    E^.V[0] := V[0];
    E^.V[1] := V[1];
    E^.V[2] := V[2];
    E^.Check := Lab8Check(Key, V);
  end;
  L := V[0];
  A := V[1];
  Bb := V[2];
end;
(* ---- end hifx16 ---- *)

procedure PsdLabMixPixel(var Dst: TPixel; const Src: TPixel; Cov: Integer);
var
  WS, WD: Double;
  R, G, Bl: Double;
  WO, L1, A1, B1, L2, A2, B2: Double; (* hifx16 *)
begin
  WS := Src.A * Cov / (255.0 * 255.0);
  if WS <= 0 then Exit;
  if WS >= 1 then
  begin
    (* nothing of the backdrop shows: no mixing *)
    Dst := Src;
    Dst.A := 255;
    Exit;
  end;
  if Dst.A = 0 then
  begin
    Dst := Src;
    Dst.A := Clamp255(Round(WS * 255));
    Exit;
  end;
  WD := Dst.A / 255 * (1 - WS);
  (* hifx16: MixLab, the two colours' Lab kept *)
  WO := WS + WD;
  Lab8(Src.R, Src.G, Src.B, L1, A1, B1);
  Lab8(Dst.R, Dst.G, Dst.B, L2, A2, B2);
  PsdLabToRgb((L1 * WS + L2 * WD) / WO, (A1 * WS + A2 * WD) / WO, (B1 * WS + B2 * WD) / WO, R, G, Bl);
  Dst.R := ClampF255(R * 255);
  Dst.G := ClampF255(G * 255);
  Dst.B := ClampF255(Bl * 255);
  Dst.A := Clamp255(Round((WS + WD) * 255));
end;

procedure PsdLabMix16(var DR, DG, DB, DA: Word; SR, SG, SB, SA: Word; Cov: Integer);
var
  WS, WD: Double;
  R, G, Bl: Double;
  WO, L1, A1, B1, L2, A2, B2: Double; (* hifx16 *)

  function W16(V: Double): Word;
  begin
    if V <= 0 then W16 := 0 else if V >= 1 then W16 := 65535 else W16 := Round(V * 65535);
  end;

begin
  WS := SA / 65535 * (Cov / 65535);
  if WS <= 0 then Exit;
  if (WS >= 1) or (DA = 0) then
  begin
    DR := SR;
    DG := SG;
    DB := SB;
    DA := W16(WS);
    Exit;
  end;
  WD := DA / 65535 * (1 - WS);
  (* hifx16: MixLab, the two colours' Lab kept *)
  WO := WS + WD;
  Lab16(SR, SG, SB, L1, A1, B1);
  Lab16(DR, DG, DB, L2, A2, B2);
  PsdLabToRgb((L1 * WS + L2 * WD) / WO, (A1 * WS + A2 * WD) / WO, (B1 * WS + B2 * WD) / WO, R, G, Bl);
  DR := W16(R);
  DG := W16(G);
  DB := W16(Bl);
  DA := W16(WS + WD);
end;

(* ---- start20: the 16-bit linear -> sRGB table, built once on first use ---- *)
(* the flag is published behind a full barrier and read with one (this
   runs once per plane, so the reader pays it every time, on every CPU).
   FPC: ReadWriteBarrier; Delphi: an interlocked operation (a full fence
   on every Delphi target). *)
procedure SrgbLutBarrier;
{$IFNDEF FPC}
var
  Fence: Integer;
{$ENDIF}
begin
{$IFDEF FPC}
  ReadWriteBarrier;
{$ELSE}
  Fence := 0;
  AtomicCmpExchange(Fence, 0, 0);
{$ENDIF}
end;

procedure EnsureSrgbLut;
var
  I: Integer;
  L: TSrgbLutTab;
begin
  if SrgbLutDone then
  begin
    SrgbLutBarrier; (* acquire: the flag before the table *)
    Exit;
  end;
  SrgbLutLock.BeginWrite;
  try
    if not SrgbLutDone then
    begin
      SetLength(L, 65536);
      for I := 0 to 65535 do L[I] := Round(SrgbEncode(I / 65535) * 65535);
      SrgbLut := L;
      SrgbLutBarrier; (* release: the table before the flag *)
      SrgbLutDone := True;
    end;
  finally
    SrgbLutLock.EndWrite;
  end;
end;
(* ---- end start20 ---- *)

procedure PsdLinearPlaneToSrgb(var P16: TBytes; N: Integer);
var
  I, V: Integer;
begin
  EnsureSrgbLut; (* start20 *)
  for I := 0 to N - 1 do
  begin
    V := SrgbLut[(Integer(P16[I * 2]) shl 8) or P16[I * 2 + 1]];
    P16[I * 2] := V shr 8;
    P16[I * 2 + 1] := V and $FF;
  end;
end;

function Plane8From16(const P16: TBytes; N: Integer): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, N);
  for I := 0 to N - 1 do
    Result[I] := ((((Integer(P16[I * 2]) shl 8) or P16[I * 2 + 1]) * 255) + 32767) div 65535;
end;

function Plane16From8(const P8: TBytes; N: Integer): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, N * 2);
  for I := 0 to N - 1 do
  begin
    Result[I * 2] := P8[I];
    Result[I * 2 + 1] := P8[I];
  end;
end;

function S16(const P: TBytes; I: Integer): Integer;
begin
  Result := (Integer(P[I * 2]) shl 8) or P[I * 2 + 1];
end;

procedure Put16(var P: TBytes; I, V: Integer);
begin
  P[I * 2] := V shr 8;
  P[I * 2 + 1] := V and $FF;
end;

function PsdConvertColour(Mode, Depth: Integer; var P8, P16: TPsdPlanes; NColor, N: Integer;
  const Icc: TBytes): Integer;
var
  I, C: Integer;
  R8, G8, B8: TBytes;
  R16, G16, B16: TBytes;
  Has16, Done: Boolean;
  L, A, B, FR, FG, FB: Double;
begin
  Has16 := (Length(P16) >= NColor) and (NColor > 0);
  if Has16 then
    for C := 0 to NColor - 1 do
      if Length(P16[C]) < N * 2 then Has16 := False;
  if Depth = 32 then
  begin
    (* linear light: encode the colour planes (not alpha, not masks) *)
    if Has16 and (Mode in [1, 3]) then
      for C := 0 to Min(NColor, 3) - 1 do
      begin
        PsdLinearPlaneToSrgb(P16[C], N);
        P8[C] := Plane8From16(P16[C], N);
      end;
  end;
  case Mode of
    3:
      Result := 3;
    4:
      begin
        Result := 3;
        if NColor < 4 then
        begin
          Result := 1;
          Exit;
        end;
        SetLength(R8, N);
        SetLength(G8, N);
        SetLength(B8, N);
        Done := False;
        if Assigned(PsdCmykToRgbHook) then
          Done := PsdCmykToRgbHook(P8[0], P8[1], P8[2], P8[3], N, Icc, R8, G8, B8);
        if Done then
        begin
          P8[0] := R8;
          P8[1] := G8;
          P8[2] := B8;
          P8[3] := nil;
          if Has16 then
          begin
            P16[0] := Plane16From8(R8, N);
            P16[1] := Plane16From8(G8, N);
            P16[2] := Plane16From8(B8, N);
            P16[3] := nil;
          end;
          Exit;
        end;
        (* stored inverted: 255 = no ink *)
        if Has16 then
        begin
          SetLength(R16, N * 2);
          SetLength(G16, N * 2);
          SetLength(B16, N * 2);
          for I := 0 to N - 1 do
          begin
            Put16(R16, I, (S16(P16[0], I) * S16(P16[3], I) + 32767) div 65535);
            Put16(G16, I, (S16(P16[1], I) * S16(P16[3], I) + 32767) div 65535);
            Put16(B16, I, (S16(P16[2], I) * S16(P16[3], I) + 32767) div 65535);
          end;
          P16[0] := R16;
          P16[1] := G16;
          P16[2] := B16;
          P16[3] := nil;
          P8[0] := Plane8From16(R16, N);
          P8[1] := Plane8From16(G16, N);
          P8[2] := Plane8From16(B16, N);
        end
        else
        begin
          for I := 0 to N - 1 do
          begin
            R8[I] := (P8[0][I] * P8[3][I] + 127) div 255;
            G8[I] := (P8[1][I] * P8[3][I] + 127) div 255;
            B8[I] := (P8[2][I] * P8[3][I] + 127) div 255;
          end;
          P8[0] := R8;
          P8[1] := G8;
          P8[2] := B8;
        end;
        P8[3] := nil;
      end;
    9:
      begin
        Result := 3;
        if NColor < 3 then
        begin
          Result := 1;
          Exit;
        end;
        SetLength(R8, N);
        SetLength(G8, N);
        SetLength(B8, N);
        if Has16 then
        begin
          SetLength(R16, N * 2);
          SetLength(G16, N * 2);
          SetLength(B16, N * 2);
        end;
        for I := 0 to N - 1 do
        begin
          if Has16 then
          begin
            L := S16(P16[0], I) * 100 / 65535;
            A := (S16(P16[1], I) - 32768) / 256;
            B := (S16(P16[2], I) - 32768) / 256;
          end
          else
          begin
            L := P8[0][I] * 100 / 255;
            A := P8[1][I] - 128;
            B := P8[2][I] - 128;
          end;
          PsdLabToRgb(L, A, B, FR, FG, FB);
          R8[I] := Round(FR * 255);
          G8[I] := Round(FG * 255);
          B8[I] := Round(FB * 255);
          if Has16 then
          begin
            Put16(R16, I, Round(FR * 65535));
            Put16(G16, I, Round(FG * 65535));
            Put16(B16, I, Round(FB * 65535));
          end;
        end;
        P8[0] := R8;
        P8[1] := G8;
        P8[2] := B8;
        if Has16 then
        begin
          P16[0] := R16;
          P16[1] := G16;
          P16[2] := B16;
        end;
      end;
  else
    Result := 1; (* grey, bitmap, duotone, multichannel: the first channel *)
  end;
end;

(* the shared CMYK path (ImgCmyk, as for JPEG and TIFF): the embedded profile,
   or FMXPaint's generic CMYK profile when there is none. PSD stores CMYK
   inverted (255 = no ink). *)
function DefaultCmykHook(const C, M, Y, K: TBytes; N: Integer; const Icc: TBytes;
  var R, G, B: TBytes): Boolean;
var
  Buf: TBytes;
  Px: array of TPixel;
  I: Integer;
begin
  Result := False;
  if N <= 0 then Exit;
  SetLength(Buf, N * 4);
  for I := 0 to N - 1 do
  begin
    Buf[I * 4] := C[I];
    Buf[I * 4 + 1] := M[I];
    Buf[I * 4 + 2] := Y[I];
    Buf[I * 4 + 3] := K[I];
  end;
  SetLength(Px, N);
  if not CmykToBGRA(@Buf[0], @Px[0], N, Icc, True) then Exit;
  for I := 0 to N - 1 do
  begin
    R[I] := Px[I].R;
    G[I] := Px[I].G;
    B[I] := Px[I].B;
  end;
  Result := True;
end;

(* ====================================================================== *)
(* descriptors (scan only)                                                 *)
(* ====================================================================== *)

(* the position after "<len><Key><TypeKey>" in a descriptor, or -1 *)
function PsdDescFind(const D: TBytes; Ofs, Len: Integer; const Key, TypeKey: string; From: Integer): Integer;
var
  P, E, I, KL: Integer;
  Ok: Boolean;
begin
  Result := -1;
  KL := Length(Key);
  E := Min(Length(D), Ofs + Len) - KL - 4;
  if From < 0 then P := Ofs else P := From;
  while P <= E do
  begin
    Ok := True;
    for I := 1 to KL do
      if D[P + I - 1] <> Ord(Key[I]) then
      begin
        Ok := False;
        Break;
      end;
    if Ok then
      for I := 1 to 4 do
        if D[P + KL + I - 1] <> Ord(TypeKey[I]) then
        begin
          Ok := False;
          Break;
        end;
    (* the key is preceded by its length (or 0 for a 4-char key) *)
    if Ok and (P >= 4) and ((BU32(D, P - 4) = Cardinal(KL)) or ((KL = 4) and (BU32(D, P - 4) = 0))) then
    begin
      Result := P + KL + 4;
      Exit;
    end;
    Inc(P);
  end;
end;

function PsdDescBool(const D: TBytes; Ofs, Len: Integer; const Key: string; Default: Boolean): Boolean;
var
  P: Integer;
begin
  P := PsdDescFind(D, Ofs, Len, Key, 'bool');
  if (P < 0) or (P >= Length(D)) then Result := Default else Result := D[P] <> 0;
end;

function PsdDescAnyBoolTrue(const D: TBytes; Ofs, Len: Integer; const Key: string): Boolean;
var
  P: Integer;
begin
  Result := False;
  P := PsdDescFind(D, Ofs, Len, Key, 'bool');
  while (P >= 0) and (P < Length(D)) do
  begin
    if D[P] <> 0 then
    begin
      Result := True;
      Exit;
    end;
    P := PsdDescFind(D, Ofs, Len, Key, 'bool', P);
  end;
end;

function PsdDescLong(const D: TBytes; Ofs, Len: Integer; const Key: string; Default: Integer): Integer;
var
  P: Integer;
begin
  P := PsdDescFind(D, Ofs, Len, Key, 'long');
  if P < 0 then Result := Default else Result := Integer(BU32(D, P));
end;

function PsdDescDouble(const D: TBytes; Ofs, Len: Integer; const Key: string; Default: Double): Double;
var
  P: Integer;
begin
  P := PsdDescFind(D, Ofs, Len, Key, 'doub');
  if P < 0 then
  begin
    P := PsdDescFind(D, Ofs, Len, Key, 'UntF');
    if P >= 0 then Inc(P, 4);
  end;
  if P < 0 then Result := Default else Result := BF64(D, P);
end;

procedure PsdAddReason(var Reasons: string; const Reason: string);
begin
  if Pos(#10 + Reason + #10, #10 + Reasons + #10) > 0 then Exit;
  if Reasons <> '' then Reasons := Reasons + #10;
  Reasons := Reasons + Reason;
end;

(* ====================================================================== *)
(* adjustment layers                                                       *)
(* ====================================================================== *)

function PsdIsAdjustmentKey(const Key: string): Boolean;
begin
  Result := (Key = 'levl') or (Key = 'curv') or (Key = 'brit') or (Key = 'CgEd') or (Key = 'hue2') or
    (Key = 'hue ') or (Key = 'blnc') or (Key = 'nvrt') or (Key = 'thrs') or (Key = 'post') or
    (Key = 'grdm') or (Key = 'mixr') or (Key = 'phfl') or (Key = 'expA') or (Key = 'blwh') or
    (Key = 'selc') or (Key = 'vibA') or (Key = 'clrL');
end;

function ClampI(V, Lo, Hi: Integer): Integer;
begin
  if V < Lo then Result := Lo else if V > Hi then Result := Hi else Result := V;
end;

procedure ReadCurvePoints(const D: TBytes; var P: Integer; E: Integer; out Pts: TCurvePoints; out Ok: Boolean);
var
  N, I: Integer;
begin
  Pts := nil;
  Ok := False;
  if P + 2 > E then Exit;
  N := BU16(D, P);
  Inc(P, 2);
  if (N < 0) or (N > 64) or (P + N * 4 > E) then Exit;
  SetLength(Pts, N);
  for I := 0 to N - 1 do
  begin
    Pts[I].Y := ClampI(BU16(D, P), 0, 255);     (* output first *)
    Pts[I].X := ClampI(BU16(D, P + 2), 0, 255);
    Inc(P, 4);
  end;
  Pts := CurveNormalize(Pts);
  Ok := True;
end;

function ChanOf(Id: Integer; out C: TToneChannel): Boolean;
begin
  Result := True;
  case Id of
    0: C := tcMaster;
    1: C := tcRed;
    2: C := tcGreen;
    3: C := tcBlue;
  else
    begin
      C := tcMaster;
      Result := False;
    end;
  end;
end;

function PsdReadAdjustment(const Key: string; const D: TBytes; Ofs, Len: Integer;
  out P: TAdjustParams; out Exact: Boolean): Boolean;
var
  E, Q, I, J, N, Ver, Mask, Cnt: Integer;
  C: TToneChannel;
  Pts: TCurvePoints;
  Ok: Boolean;
  LabL, LabA, LabB, FR, FG, FB: Double;
  Handled, MoreOk: Boolean; (* smartadj *)
begin
  Result := False;
  Exact := True;
  P := AdjustDefaults(akInvert);
  E := Min(Length(D), Ofs + Len);
  Q := Ofs;
  (* ---- smartadj: blwh, selc, vibA, clrL (ImgPsdAdjMore) ---- *)
  MoreOk := PsdReadAdjustmentMore(Key, D, Ofs, Len, P, Exact, Handled);
  if Handled then
  begin
    Result := MoreOk;
    Exit;
  end;
  (* ---- end smartadj ---- *)
  if Key = 'nvrt' then
  begin
    P := AdjustDefaults(akInvert);
    Result := True;
  end
  else if Key = 'thrs' then
  begin
    P := AdjustDefaults(akThreshold);
    if Len >= 2 then P.Threshold := ClampI(BU16(D, Q), 1, 255);
    Result := True;
  end
  else if Key = 'post' then
  begin
    P := AdjustDefaults(akPosterize);
    if Len >= 2 then P.PosterizeLevels := ClampI(BU16(D, Q), 2, 64);
    Result := True;
  end
  else if Key = 'levl' then
  begin
    if (Len < 2 + 10 * 4) or (BU16(D, Q) <> 2) then Exit;
    P := AdjustDefaults(akLevels);
    Inc(Q, 2);
    for I := 0 to 28 do
    begin
      if Q + 10 > E then Break;
      if (I <= 3) and ChanOf(I, C) then
      begin
        P.Levels[C].InBlack := ClampI(BU16(D, Q), 0, 254);
        P.Levels[C].InWhite := ClampI(BU16(D, Q + 2), P.Levels[C].InBlack + 1, 255);
        P.Levels[C].OutBlack := ClampI(BU16(D, Q + 4), 0, 255);
        P.Levels[C].OutWhite := ClampI(BU16(D, Q + 6), 0, 255);
        P.Levels[C].Gamma := EnsureRange(BU16(D, Q + 8) / 100, 0.1, 9.99);
      end
      else if (BU16(D, Q) <> 0) or (BU16(D, Q + 2) <> 255) or (BU16(D, Q + 4) <> 0) or
        (BU16(D, Q + 6) <> 255) or (BU16(D, Q + 8) <> 100) then
        if (BU16(D, Q + 2) <> 0) then Exact := False; (* other channels (alpha / spot) *)
      Inc(Q, 10);
    end;
    Result := True;
  end
  else if Key = 'curv' then
  begin
    if Len < 7 then Exit;
    Ver := BU16(D, Q + 1);
    Mask := Integer(BU32(D, Q + 3));
    (* ---- curvesbc ---- the mapping form (a curve drawn with the pencil):
       256 output values per channel, kept as 256 points (ImgAdjustPs) *)
    if D[Q] <> 0 then
    begin
      Inc(Q, 7);
      P := AdjustDefaults(akCurves);
      CurveSetReset(P.Curves);
      for I := 0 to 31 do
        if (Mask and (1 shl I)) <> 0 then
        begin
          if Q + 256 > E then Exit;
          Pts := PsCurveMapToPoints(Copy(D, Q, 256));
          Inc(Q, 256);
          if ChanOf(I, C) then P.Curves.Points[C] := Pts
          else if not CurveIsIdentity(Pts) then Exact := False;
        end;
      Result := True;
      Exit;
    end;
    (* ---- end curvesbc ---- *)
    Inc(Q, 7);
    P := AdjustDefaults(akCurves);
    CurveSetReset(P.Curves);
    if Ver = 1 then
    begin
      for I := 0 to 31 do
        if (Mask and (1 shl I)) <> 0 then
        begin
          ReadCurvePoints(D, Q, E, Pts, Ok);
          if not Ok then Exit;
          if ChanOf(I, C) then P.Curves.Points[C] := Pts
          else if not CurveIsIdentity(Pts) then Exact := False;
        end;
      (* the newer form follows: 'Crv ' version 4, with channel ids *)
      if (Q + 10 <= E) and (KeyAt(D, Q) = 'Crv ') and (BU16(D, Q + 4) = 4) then
      begin
        Cnt := Integer(BU32(D, Q + 6));
        Inc(Q, 10);
        CurveSetReset(P.Curves);
        for J := 0 to Cnt - 1 do
        begin
          if Q + 2 > E then Break;
          N := BU16(D, Q);
          Inc(Q, 2);
          ReadCurvePoints(D, Q, E, Pts, Ok);
          if not Ok then Break;
          if ChanOf(N, C) then P.Curves.Points[C] := Pts
          else if not CurveIsIdentity(Pts) then Exact := False;
        end;
      end;
    end
    else if Ver = 4 then
    begin
      for J := 0 to Mask - 1 do
      begin
        ReadCurvePoints(D, Q, E, Pts, Ok);
        if not Ok then Break;
        if ChanOf(J, C) then P.Curves.Points[C] := Pts;
      end;
    end
    else
      Exit;
    Result := True;
  end
  else if (Key = 'brit') or (Key = 'CgEd') then
  begin
    P := AdjustDefaults(akBrightContrast);
    (* ---- curvesbc ---- 'brit' alone: the legacy form; 'CgEd' (read
       after it): modern unless its useLegacy is set *)
    if Key = 'brit' then
    begin
      if Len < 6 then Exit;
      P.Brightness := ClampI(BI16(D, Q), -100, 100);
      P.Contrast := ClampI(BI16(D, Q + 2), -100, 100);
      if (BI16(D, Q) < -100) or (BI16(D, Q) > 100) or (BI16(D, Q + 2) < -100) or (BI16(D, Q + 2) > 100) then
        Exact := False;
    end
    else
    begin
      P.BcModern := not PsdDescBool(D, Ofs, Len, 'useLegacy', False);
      if P.BcModern then
      begin
        P.Brightness := ClampI(PsdDescLong(D, Ofs, Len, 'Brgh', 0), PsBrightMinModern, PsBrightMaxModern);
        P.Contrast := ClampI(PsdDescLong(D, Ofs, Len, 'Cntr', 0), PsContrastMinModern, PsContrastMaxModern);
      end
      else
      begin
        P.Brightness := ClampI(PsdDescLong(D, Ofs, Len, 'Brgh', 0), -100, 100);
        P.Contrast := ClampI(PsdDescLong(D, Ofs, Len, 'Cntr', 0), -100, 100);
      end;
      if PsdDescLong(D, Ofs, Len, 'means', PsBCMean) <> PsBCMean then Exact := False;
    end;
    (* ---- end curvesbc ---- *)
    Result := True;
  end
  else if (Key = 'hue2') or (Key = 'hue ') then
  begin
    (* ---- huesat: every setting (colorize, the six ranges, Photoshop's
       trailing bytes) through ImgHueSat ---- *)
    P := AdjustDefaults(akHueSat);
    if not HsPsdRead(D, Q, Len, P.Hue, P.Saturation, P.Lightness, P.HueSatX) then Exit;
    (* ---- end huesat ---- *)
    Result := True;
  end
  else if Key = 'blnc' then
  begin
    if Len < 19 then Exit;
    P := AdjustDefaults(akColorBalance);
    for I := 0 to 2 do
      for J := 0 to 2 do
        P.Balance[I, J] := ClampI(BI16(D, Q + (I * 3 + J) * 2), -100, 100);
    P.BalancePreserveLum := D[Q + 18] <> 0;
    Result := True;
  end
  else if Key = 'expA' then
  begin
    if Len < 14 then Exit;
    P := AdjustDefaults(akExposure);
    P.Exposure := EnsureRange(BF32(D, Q + 2), -20, 20);
    P.ExpOffset := EnsureRange(BF32(D, Q + 6), -0.5, 0.5);
    P.ExpGamma := EnsureRange(BF32(D, Q + 10), 0.01, 9.99);
    Result := True;
  end
  else if Key = 'mixr' then
  begin
    if Len < 4 + 30 then Exit;
    P := AdjustDefaults(akChannelMixer);
    P.Monochrome := BU16(D, Q + 2) <> 0;
    for I := 0 to 2 do
    begin
      P.Mixer[I][0] := BI16(D, Q + 4 + I * 10);
      P.Mixer[I][1] := BI16(D, Q + 6 + I * 10);
      P.Mixer[I][2] := BI16(D, Q + 8 + I * 10);
      P.Mixer[I][3] := BI16(D, Q + 12 + I * 10);
    end;
    Result := True;
  end
  else if Key = 'phfl' then
  begin
    if Len < 2 then Exit;
    P := AdjustDefaults(akPhotoFilter);
    Ver := BU16(D, Q);
    if (Ver = 3) and (Len >= 2 + 12 + 5) then
    begin
      (* Lab as 32-bit fixed point (16.16) *)
      LabL := Integer(BU32(D, Q + 2)) / 65536;
      LabA := Integer(BU32(D, Q + 6)) / 65536;
      LabB := Integer(BU32(D, Q + 10)) / 65536;
      PsdLabToRgb(LabL, LabA, LabB, FR, FG, FB);
      P.PhotoColor := MakePixel(Round(FR * 255), Round(FG * 255), Round(FB * 255), 255);
      P.PhotoDensity := ClampI(Integer(BU32(D, Q + 14)), 0, 100);
      P.PhotoPreserveLum := D[Q + 18] <> 0;
    end
    else if (Ver = 2) and (Len >= 2 + 10 + 5) then
    begin
      (* ---- adjexact ---- the colour in Photoshop's colour record: space
         0 RGB (u16 each), 7 Lab (L u16 0..10000, a / b i16 hundredths) *)
      case BU16(D, Q + 2) of
        0: P.PhotoColor := MakePixel(BU16(D, Q + 4) shr 8, BU16(D, Q + 6) shr 8, BU16(D, Q + 8) shr 8, 255);
        7:
          begin
            PsdLabToRgb(BU16(D, Q + 4) / 100, BI16(D, Q + 6) / 100, BI16(D, Q + 8) / 100, FR, FG, FB);
            P.PhotoColor := MakePixel(EnsureRange(Round(FR * 255), 0, 255),
              EnsureRange(Round(FG * 255), 0, 255), EnsureRange(Round(FB * 255), 0, 255), 255);
          end;
      else
        begin
          Exact := False; (* another colour space *)
          P.PhotoColor := MakePixel(BU16(D, Q + 4) shr 8, BU16(D, Q + 6) shr 8, BU16(D, Q + 8) shr 8, 255);
        end;
      end;
      (* ---- end adjexact ---- *)
      P.PhotoDensity := ClampI(Integer(BU32(D, Q + 12)), 0, 100);
      P.PhotoPreserveLum := D[Q + 16] <> 0;
    end
    else
      Exit;
    Result := True;
  end
  else if Key = 'grdm' then
  begin
    (* ---- adjmore: every setting of the gradient (ImgGradMap) ---- *)
    P := AdjustDefaults(akGradientMap);
    if not GmPsdRead(D, Q, Len, P.GradX, Ok, Exact) then Exit;
    P.GradReverse := Ok;
    P.GradStart := GmFirstColor(P.GradX);
    P.GradEnd := GmLastColor(P.GradX);
    (* ---- end adjmore ---- *)
    Result := True;
  end
  else if Key = 'blwh' then
  begin
    (* Black & White: weights per colour range; approximated by the
       channel mixer's grey preset *)
    P := AdjustBlackWhiteDefaults;
    Exact := False;
    Result := True;
  end;
end;

function PsdAdjustmentMatchesPhotoshop(const P: TAdjustParams): Boolean;
var
  Known: Boolean; (* smartadj *)
begin
  (* ---- smartadj ---- *)
  Result := PsdAdjustmentMoreMatches(P, Known);
  if Known then Exit;
  (* ---- end smartadj ---- *)
  (* ---- curvesbc ---- Curves: Photoshop's natural spline (ImgAdjustPs);
     Brightness/Contrast: the legacy form is exact, and so is the modern
     one since adj11 *)
  Result := True;
  case P.Kind of
    akBrightContrast:
      Result := True; (* ---- adj11 ---- the modern form is exact too (ImgAdjustPs) *)
    akGradientMap: Result := GmMatchesPhotoshop(P.GradX); (* adjmore *)
  end;
  (* ---- end curvesbc ---- *)
end;

(* ---- curvesbc ---- *)
function PsdWriteAdjustmentExtra(const P: TAdjustParams; out Key: string; out D: TBytes): Boolean;
begin
  Key := '';
  D := nil;
  Result := (P.Kind = akBrightContrast) and P.BcModern;
  if not Result then Exit;
  Key := 'CgEd';
  D := PsBCDescriptorBlock(P.Brightness, P.Contrast, False);
end;

procedure PsdGrayChannelToMaster(var P: TAdjustParams);
begin
  case P.Kind of
    akCurves:
      if CurveIsIdentity(P.Curves.Points[tcMaster]) and not CurveIsIdentity(P.Curves.Points[tcRed]) then
      begin
        P.Curves.Points[tcMaster] := Copy(P.Curves.Points[tcRed]);
        CurveReset(P.Curves.Points[tcRed]);
      end;
    akLevels:
      if LevelsIsIdentity(P.Levels[tcMaster]) and not LevelsIsIdentity(P.Levels[tcRed]) then
      begin
        P.Levels[tcMaster] := P.Levels[tcRed];
        LevelsReset(P.Levels[tcRed]);
      end;
  end;
end;

(* ---- curvesbc ---- a curve with more points than Photoshop's point form
   holds (a mapping read from a file, 256 points) is written as a mapping:
   u8 1, u16 version 1, u32 channel mask, 256 output values per channel *)
function CurvesWriteMap(const P: TAdjustParams; var O: TOut): Boolean;
var
  C: TToneChannel;
  L: TToneLut;
  I: Integer;
begin
  Result := False;
  for C := tcMaster to tcBlue do
    if Length(P.Curves.Points[C]) > 16 then Result := True;
  if not Result then Exit;
  O8(O, 1);
  O16(O, 1);
  O32(O, $F);
  for C := tcMaster to tcBlue do
  begin
    BuildCurveLut(P.Curves.Points[C], L);
    for I := 0 to 255 do O8(O, L[I]);
  end;
  while O.N mod 4 <> 0 do O8(O, 0);
end;
(* ---- end curvesbc ---- *)

function PsdWriteAdjustment(const P: TAdjustParams; out Key: string; out D: TBytes): Boolean;
var
  O: TOut;
  I, J: Integer;
  C: TToneChannel;
  Pts: TCurvePoints;
  Mask: Integer;
  XB: TBytes; (* huesat *)
begin
  Result := True;
  (* ---- smartadj ---- *)
  if PsdWriteAdjustmentMore(P, Key, D) then Exit;
  (* ---- end smartadj ---- *)
  O.N := 0;
  O.B := nil;
  Key := '';
  case P.Kind of
    akInvert:
      Key := 'nvrt';
    akThreshold:
      begin
        Key := 'thrs';
        O16(O, P.Threshold);
        O16(O, 0);
      end;
    akPosterize:
      begin
        Key := 'post';
        O16(O, P.PosterizeLevels);
        O16(O, 0);
      end;
    akLevels:
      begin
        Key := 'levl';
        O16(O, 2);
        for I := 0 to 28 do
          if I <= 3 then
          begin
            C := TToneChannel(I);
            O16(O, P.Levels[C].InBlack);
            O16(O, P.Levels[C].InWhite);
            O16(O, P.Levels[C].OutBlack);
            O16(O, P.Levels[C].OutWhite);
            O16(O, Round(P.Levels[C].Gamma * 100));
          end
          else
          begin
            O16(O, 0);
            O16(O, 255);
            O16(O, 0);
            O16(O, 255);
            O16(O, 100);
          end;
        while O.N mod 4 <> 0 do O8(O, 0);
      end;
    akCurves:
      if CurvesWriteMap(P, O) then (* curvesbc: a mapping *)
        Key := 'curv'
      else
      begin
        Key := 'curv';
        Mask := 0;
        for C := tcMaster to tcBlue do
          if Length(P.Curves.Points[C]) >= 2 then Mask := Mask or (1 shl Ord(C));
        O8(O, 0);
        O16(O, 1);
        O32(O, Cardinal(Mask));
        for C := tcMaster to tcBlue do
          if (Mask and (1 shl Ord(C))) <> 0 then
          begin
            Pts := P.Curves.Points[C];
            O16(O, Length(Pts));
            for J := 0 to High(Pts) do
            begin
              O16(O, Pts[J].Y);
              O16(O, Pts[J].X);
            end;
          end;
        (* the newer form, which Photoshop reads first *)
        OKey(O, 'Crv ');
        O16(O, 4);
        I := 0;
        for C := tcMaster to tcBlue do
          if (Mask and (1 shl Ord(C))) <> 0 then Inc(I);
        O32(O, Cardinal(I));
        for C := tcMaster to tcBlue do
          if (Mask and (1 shl Ord(C))) <> 0 then
          begin
            Pts := P.Curves.Points[C];
            O16(O, Ord(C));
            O16(O, Length(Pts));
            for J := 0 to High(Pts) do
            begin
              O16(O, Pts[J].Y);
              O16(O, Pts[J].X);
            end;
          end;
        while O.N mod 4 <> 0 do O8(O, 0);
      end;
    akBrightContrast:
      begin
        Key := 'brit';
        O16(O, P.Brightness and $FFFF);
        O16(O, P.Contrast and $FFFF);
        O16(O, 127);
        O8(O, 0);
        O8(O, 0);
      end;
    (* ---- huesat: every setting (ImgHueSat); a block read from a file is
       written back byte for byte ---- *)
    akHueSat:
      begin
        Key := HsPsdKey(P.HueSatX);
        XB := HsPsdWrite(P.Hue, P.Saturation, P.Lightness, P.HueSatX);
        for I := 0 to High(XB) do O8(O, XB[I]);
      end;
    (* ---- end huesat ---- *)
    akColorBalance:
      begin
        Key := 'blnc';
        for I := 0 to 2 do
          for J := 0 to 2 do O16(O, P.Balance[I, J] and $FFFF);
        if P.BalancePreserveLum then O8(O, 1) else O8(O, 0);
        O8(O, 0);
      end;
    akExposure:
      begin
        Key := 'expA';
        O16(O, 1);
        OF32(O, P.Exposure);
        OF32(O, P.ExpOffset);
        OF32(O, P.ExpGamma);
        O8(O, 0);
        O8(O, 0);
      end;
    akChannelMixer:
      begin
        Key := 'mixr';
        O16(O, 1);
        if P.Monochrome then O16(O, 1) else O16(O, 0);
        for I := 0 to 3 do
          if I <= 2 then
          begin
            O16(O, P.Mixer[I][0] and $FFFF);
            O16(O, P.Mixer[I][1] and $FFFF);
            O16(O, P.Mixer[I][2] and $FFFF);
            O16(O, 0);
            O16(O, P.Mixer[I][3] and $FFFF);
          end
          else
          begin
            O16(O, 0); O16(O, 0); O16(O, 0); O16(O, 100); O16(O, 0);
          end;
      end;
    akPhotoFilter:
      begin
        Key := 'phfl';
        O16(O, 2);
        O16(O, 0);
        O16(O, P.PhotoColor.R * 257);
        O16(O, P.PhotoColor.G * 257);
        O16(O, P.PhotoColor.B * 257);
        O16(O, 0);
        O32(O, Cardinal(P.PhotoDensity));
        if P.PhotoPreserveLum then O8(O, 1) else O8(O, 0);
        while O.N mod 4 <> 0 do O8(O, 0);
      end;
    (* ---- adjmore: every setting of the gradient (ImgGradMap); a block read
       from a file is written back byte for byte ---- *)
    akGradientMap:
      begin
        Key := 'grdm';
        XB := GmPsdWrite(GmEffective(P.GradX, P.GradStart, P.GradEnd), P.GradReverse);
        for I := 0 to High(XB) do O8(O, XB[I]);
      end;
    (* ---- end adjmore ---- *)
  else
    Result := False; (* the Filter type has no Photoshop counterpart *)
  end;
  D := OBytes(O);
end;

(* ====================================================================== *)
(* kept blocks                                                             *)
(* ====================================================================== *)

function PsdObjSignature(O: TImgObject): Cardinal;
var
  H: Cardinal;
  I, N: Integer;
  P: PByte;
begin
  H := 2166136261;
  N := O.Raster.Width * O.Raster.Height * 4;
  if N > 0 then
  begin
    P := PByte(O.Raster.PixelPtr(0, 0));
    for I := 0 to N - 1 do
    begin
      H := (H xor P^) * 16777619;
      Inc(P);
    end;
  end;
  H := (H xor Cardinal(O.Left)) * 16777619;
  H := (H xor Cardinal(O.Top)) * 16777619;
  H := (H xor Cardinal(O.Raster.Width)) * 16777619;
  H := (H xor Cardinal(O.Raster.Height)) * 16777619;
  Result := H;
end;

procedure PsdKeepAdd(var K: TBytes; const Sig, Key: string; const D: TBytes; Ofs, Len: Integer);
var
  P, I: Integer;
begin
  if Length(K) < 8 then
  begin
    SetLength(K, 8);
    K[0] := Ord('F'); K[1] := Ord('P'); K[2] := Ord('K'); K[3] := Ord('1');
    for I := 4 to 7 do K[I] := 0;
  end;
  if Len < 0 then Len := 0;
  P := Length(K);
  SetLength(K, P + 12 + Len);
  for I := 0 to 3 do
  begin
    K[P + I] := Ord(Sig[I + 1]);
    K[P + 4 + I] := Ord(Key[I + 1]);
  end;
  K[P + 8] := (Len shr 24) and $FF;
  K[P + 9] := (Len shr 16) and $FF;
  K[P + 10] := (Len shr 8) and $FF;
  K[P + 11] := Len and $FF;
  if Len > 0 then Move(D[Ofs], K[P + 12], Len);
end;

function PsdKeepBlock(const K: TBytes; Index: Integer; out Sig, Key: string; out Ofs, Len: Integer): Boolean;
var
  P, I: Integer;
begin
  Result := False;
  Sig := '';
  Key := '';
  Ofs := 0;
  Len := 0;
  if Length(K) < 8 then Exit;
  P := 8;
  I := 0;
  while P + 12 <= Length(K) do
  begin
    Len := Integer(BU32(K, P + 8));
    if (Len < 0) or (P + 12 + Len > Length(K)) then Exit;
    if I = Index then
    begin
      Sig := KeyAt(K, P);
      Key := KeyAt(K, P + 4);
      Ofs := P + 12;
      Result := True;
      Exit;
    end;
    P := P + 12 + Len;
    Inc(I);
  end;
end;

function PsdKeepCount(const K: TBytes): Integer;
var
  Sig, Key: string;
  O, L: Integer;
begin
  Result := 0;
  while PsdKeepBlock(K, Result, Sig, Key, O, L) do Inc(Result);
end;

function PsdKeepHas(const K: TBytes; const Key: string): Boolean;
var
  I, O, L: Integer;
  Sig, Ky: string;
begin
  Result := False;
  I := 0;
  while PsdKeepBlock(K, I, Sig, Ky, O, L) do
  begin
    if Ky = Key then
    begin
      Result := True;
      Exit;
    end;
    Inc(I);
  end;
end;

procedure PsdKeepSeal(O: TImgObject);
var
  S: Cardinal;
begin
  if Length(O.PsdKeep) < 8 then Exit;
  S := PsdObjSignature(O);
  O.PsdKeep[4] := (S shr 24) and $FF;
  O.PsdKeep[5] := (S shr 16) and $FF;
  O.PsdKeep[6] := (S shr 8) and $FF;
  O.PsdKeep[7] := S and $FF;
end;

function PsdKeepValid(O: TImgObject): Boolean;
begin
  Result := (Length(O.PsdKeep) >= 8) and (O.PsdKeep[0] = Ord('F')) and (O.PsdKeep[3] = Ord('1')) and
    (BU32(O.PsdKeep, 4) = PsdObjSignature(O));
end;

procedure PsdDropStaleKeeps(Doc: TImgDocument);
var
  I: Integer;
  O: TImgObject;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    if (Length(O.PsdKeep) > 0) and not PsdKeepValid(O) then
    begin
      O.PsdKeep := nil;
      if O.PsdKind in [PsdKindText, PsdKindSmart, PsdKindFill] then O.PsdKind := PsdKindPixels;
    end;
  end;
end;

function PsdIsBigKey(const Key: string): Boolean;
begin
  Result := (Key = 'LMsk') or (Key = 'Lr16') or (Key = 'Lr32') or (Key = 'Layr') or (Key = 'Mt16') or
    (Key = 'Mt32') or (Key = 'Mtrn') or (Key = 'Alph') or (Key = 'FMsk') or (Key = 'lnk2') or
    (Key = 'lnk3') or (Key = 'lnkE') or (Key = 'FEid') or (Key = 'FXid') or (Key = 'PxSD') or
    (Key = 'FELS') or (Key = 'pths') or (Key = 'extd') or (Key = 'extn') or (Key = 'cinf') or
    (Key = 'artd');
end;

(* ====================================================================== *)
(* .fxp chunk 'PSDX'                                                       *)
(* ====================================================================== *)

procedure PutU32(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B, 4);
end;

function GetLE32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or
    (Cardinal(D[P + 3]) shl 24);
end;

procedure SavePsdxChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  O: TImgObject;
  K: Byte;
begin
  if Length(Doc.PsdGlobalKeep) > 0 then
  begin
    PutU32(Data, $FFFFFFFF);
    K := 0;
    Data.WriteBuffer(K, 1);
    PutU32(Data, Length(Doc.PsdGlobalKeep));
    Data.WriteBuffer(Doc.PsdGlobalKeep[0], Length(Doc.PsdGlobalKeep));
  end;
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    if (O.PsdKind = 0) and (Length(O.PsdKeep) = 0) then Continue;
    PutU32(Data, Cardinal(I));
    K := O.PsdKind;
    Data.WriteBuffer(K, 1);
    PutU32(Data, Length(O.PsdKeep));
    if Length(O.PsdKeep) > 0 then Data.WriteBuffer(O.PsdKeep[0], Length(O.PsdKeep));
  end;
end;

procedure LoadPsdxChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, L: Integer;
  Idx: Cardinal;
  K: Byte;
begin
  P := Ofs;
  E := Ofs + Len;
  while P + 9 <= E do
  begin
    Idx := GetLE32(Data, P);
    K := Data[P + 4];
    L := Integer(GetLE32(Data, P + 5));
    Inc(P, 9);
    if (L < 0) or (L > E - P) then Break;
    if Idx = $FFFFFFFF then
      Doc.PsdGlobalKeep := Copy(Data, P, L)
    else if Integer(Idx) < Doc.Count then
    begin
      Doc[Integer(Idx)].PsdKind := K;
      Doc[Integer(Idx)].PsdKeep := Copy(Data, P, L);
    end;
    Inc(P, L);
  end;
end;

initialization
  SrgbLutLock := TMultiReadExclusiveWriteSynchronizer.Create; (* start20 *)
  InitColour;
  SetLength(GLab8, 65536); (* hifx16 *)
  FillChar(GLab8[0], Length(GLab8) * SizeOf(TLab8Entry), 0); (* zero checks: none valid *)
  SetLength(GLab16, 65536); (* hifx16 *)
  FillChar(GLab16[0], Length(GLab16) * SizeOf(TLab16Entry), 0);
  PsdCmykToRgbHook := DefaultCmykHook;
  RegisterFxpChunk('PSDX', SavePsdxChunk, LoadPsdxChunk);

end.
