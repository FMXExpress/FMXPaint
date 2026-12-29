unit ImgIcc;

(*
  FMXPaint - ICC colour management engine (pure Object Pascal).

  Profiles
  - ICC v2 and v4 headers and tag tables.
  - Matrix/TRC RGB profiles: rXYZ/gXYZ/bXYZ colorants, rTRC/gTRC/bTRC as
    'curv' (identity, gamma, table) or 'para' (function types 0..4).
  - Gray profiles: kTRC, with an XYZ or Lab PCS.
  - LUT profiles: 'mft1' (lut8), 'mft2' (lut16), 'mAB ' (lutAtoB) and
    'mBA ' (lutBtoA) with their curve sets, matrix and a CLUT of any grid
    size and any channel count. The PCS is XYZ or Lab as the header says;
    lut16 Lab uses the legacy v2 encoding (L* 100 = 0xFF00), lut8 and the
    v4 types the v4 encoding.
  - Device spaces: RGB, Gray and CMYK as input; RGB and Gray as output of
    the fast paths (any channel count through EvalFloat).

  Intents
  - Perceptual (A2B0/B2A0), relative colorimetric (A2B1/B2A1) and
    saturation (A2B2/B2A2), each falling back to tag 0 and then to the
    matrix/TRC model, as the ICC specification and LittleCMS do.
  - Absolute colorimetric: relative tables plus a per-component media
    white scale (v2 display profiles count as D50, as in LittleCMS).
  - Black point compensation (optional) uses the LittleCMS formula. Black
    points: device black through A2B forced neutral; for a LUT output
    profile the darkest colour it reproduces (Lab 0 round trip).
    v4 perceptual black-point scaling is not applied automatically.

  Transforms
  - Built once between any two profiles; the whole chain is also
    available in floating point (EvalFloat) for reference.
  - Fast paths: matrix/TRC to matrix/TRC = input curve tables, one 3x3
    matrix and inverse-curve output tables (exact to the 8-bit level);
    everything else with RGB input = a 33-point 3D LUT with tetrahedral
    interpolation in integer arithmetic; Gray input = a 1D table; CMYK
    input = a 17-point 4D LUT (linear in C, tetrahedral in M/Y/K, as
    LittleCMS does).
  - Buffers: 8-bit BGRA (TPixel, alpha copied), 16-bit RGB / RGBA / BGRA
    Word buffers, 8-bit CMYK to BGRA. All take plain pointers + a count;
    Src and Dst may be the same buffer.
  - Large buffers are split across threads (IccThreads, default 4).

  Profile writing (IccMakeRGBProfile) produces small ICC v2.1 matrix/TRC
  display profiles: header, desc, cprt, wtpt (actual white, v2 style),
  Bradford-adapted D50 colorants and one shared TRC ('curv': gamma or a
  1024-entry table; 4096 for PQ/HLG). Built-ins: sRGB, Display P3,
  "Compatible with Adobe RGB (1998)", ROMM/ProPhoto RGB, Rec. 2020 and
  linear sRGB, plus profiles from CICP (nclx) primaries + transfer.

  CICP transfers: 1/6/14/15 BT.709 curve, 13 sRGB, 4 gamma 2.2, 5 gamma 2.8,
  8 linear, 2 (unspecified) sRGB. 16 (PQ): absolute luminance is scaled so
  203 cd/m2 (BT.2408 reference white) maps to 1.0 and brighter values are
  clipped. 18 (HLG): inverse OETF, OOTF gamma 1.2 for a 1000 cd/m2 display,
  the same 203 cd/m2 reference white and clipping. Both are simple clip
  tone mappings, not HDR rendering.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

const
  IccSigRGB   = $52474220; (* 'RGB ' *)
  IccSigGray  = $47524159; (* 'GRAY' *)
  IccSigCMYK  = $434D594B; (* 'CMYK' *)
  IccSigLab   = $4C616220; (* 'Lab ' *)
  IccSigXYZ   = $58595A20; (* 'XYZ ' *)
  IccSigMntr  = $6D6E7472; (* 'mntr' *)
  IccD50X = 0.9642;
  IccD50Y = 1.0;
  IccD50Z = 0.8249;

type
  EIcc = class(Exception);

  TIccIntent = (iiPerceptual, iiRelative, iiSaturation, iiAbsolute);
  TIccVec3 = array[0..2] of Double;
  TIccMat3 = array[0..2] of TIccVec3;     (* [row][column] *)
  TIccDoubles = array of Double;
  TIccSingles = array of Single;
  TIccWords = array of Word;
  TIccChanVec = array[0..15] of Double;
  TIccPcs = (ipXYZ, ipLab);

  TIccCurveKind = (ckIdentity, ckGamma, ckTable, ckParam);
  TIccCurve = record
    Kind: TIccCurveKind;
    Gamma: Double;
    Table: TIccDoubles;          (* values 0..1 *)
    ParType: Integer;            (* 0..4 *)
    P: array[0..6] of Double;    (* g a b c d e f *)
  end;
  TIccCurveArray = array of TIccCurve;

  TIccStageKind = (skCurves, skInvCurves, skMatrix, skClut, skLabToXYZ, skXYZToLab, skClamp);
  TIccGrid = array[0..15] of Integer;
  TIccStage = record
    Kind: TIccStageKind;
    InCh, OutCh: Integer;
    Curves: TIccCurveArray;
    M: TIccMat3;                 (* OutCh x InCh, at most 3 x 3 *)
    Off: TIccVec3;
    Grid: TIccGrid;
    Clut: TIccDoubles;           (* normalised 0..1, first input varies slowest *)
    Soft: Boolean;               (* skClamp: a final device clamp, skipped when unbounded *)
    Trilinear: Boolean;          (* skClut: trilinear instead of tetrahedral (Lab output tables) *)
  end;
  TIccStageArray = array of TIccStage;
  TIccPipeline = record
    InCh, OutCh: Integer;
    Stages: TIccStageArray;
  end;

  TIccBuiltin = (ibSRGB, ibDisplayP3, ibAdobeRGB, ibProPhoto, ibRec2020, ibLinearSRGB);

  TIccProfile = class
  private
    FData: TBytes;
    FTagSig, FTagOfs, FTagSize: array of Cardinal;
    function FindTag(Sig: Cardinal; out Ofs, Size: Cardinal): Boolean;
    function ReadCurveAt(Ofs, Lim: Cardinal; out C: TIccCurve; out Used: Cardinal): Boolean;
    function ReadCurveTag(Sig: Cardinal; out C: TIccCurve): Boolean;
    function ReadXYZTag(Sig: Cardinal; out V: TIccVec3): Boolean;
    function ReadTextTag(Sig: Cardinal): string;
    function ReadLut(Ofs, Size: Cardinal; var P: TIccPipeline; out IsV2Lab: Boolean): Boolean;
    function LutTagFor(ToPcs: Boolean; Intent: TIccIntent; out Ofs, Size: Cardinal): Boolean;
  public
    Version: Cardinal;           (* raw header field, e.g. $02100000 *)
    DeviceClass, ColorSpace, PCSSig: Cardinal;
    Description: string;
    MediaWhite: TIccVec3;        (* as LittleCMS reads it (v2 display = D50) *)
    HasWhitePoint: Boolean;
    WhitePoint: TIccVec3;        (* the wtpt tag *)
    HasMatrixShaper, HasGrayTRC: Boolean;
    Matrix: TIccMat3;            (* columns = rXYZ gXYZ bXYZ *)
    TRC: array[0..2] of TIccCurve;
    GrayTRC: TIccCurve;
    function LoadFromBytes(const B: TBytes): Boolean;
    class function FromBytes(const B: TBytes): TIccProfile;   (* nil if unusable *)
    class function FromBuiltin(B: TIccBuiltin): TIccProfile;
    function Channels: Integer;    (* device channels; 0 if unknown *)
    function PCS: TIccPcs;
    function HasLut(ToPcs: Boolean; Intent: TIccIntent): Boolean;
    function DeviceToPcs(Intent: TIccIntent; out P: TIccPipeline): Boolean;
    function PcsToDevice(Intent: TIccIntent; out P: TIccPipeline): Boolean;
    function IsSRGB: Boolean;      (* RGB profile within two 8-bit levels of sRGB everywhere *)
    property Data: TBytes read FData;
  end;

  TIccTransformKind = (tkIdentity, tkMatShaper, tkLut1, tkLut3, tkLut4, tkFloat);

  TIccTransform = class
  private
    FPipe: TIccPipeline;
    FKind: TIccTransformKind;
    FInCh, FOutCh: Integer;
    (* matrix / shaper *)
    FInCurves: array[0..2] of TIccCurve;
    FOutCurves: array[0..2] of TIccCurve;
    FMat: array[0..8] of Single;
    FOffs: array[0..2] of Single;
    FIn8: array[0..2, 0..255] of Single;
    FOut8C, FOut8F: array[0..2] of TBytes;       (* coarse [0,1], fine [0,1/64] *)
    FIn16: array[0..2] of TIccSingles;
    FOut16C, FOut16F: array[0..2] of TIccWords;
    FHave16, FHave8: Boolean;
    (* LUTs: device values 0..65535 *)
    FGridN: Integer;
    FLut: TIccSingles;
    FGridPipe: TIccPipeline;     (* FPipe without the destination's output curves *)
    FPostCurves: Boolean;        (* LUT holds linear values; output tables follow *)
    FGray8: array[0..255, 0..2] of Byte;
    FGray16: TIccWords;                          (* 4097 x 3 *)
    procedure BuildMatShaper(const SrcP, DstP: TIccProfile; const A: TIccMat3; const AOff: TIccVec3);
    procedure Ensure8;
    procedure Ensure16;
    procedure BuildLut(N: Integer);
    procedure EvalGrid(const Inp: TIccChanVec; out Outp: TIccChanVec);
    procedure SetupPostCurves(Dst: TIccProfile; Intent: TIccIntent);
    procedure CheckIdentity;
    procedure DoBGRA8(Src, Dst: PByte; Count: Integer);
    procedure DoRGB16(Src, Dst: PWord; Count, Channels: Integer; BGR: Boolean);
    procedure DoCMYK8(Src, Dst: PByte; Count: Integer; Inverted: Boolean);
  public
    constructor Create(Src, Dst: TIccProfile; Intent: TIccIntent = iiRelative; BPC: Boolean = False);
    procedure EvalFloat(const Inp: TIccChanVec; out Outp: TIccChanVec);
    (* 8-bit BGRA (TPixel layout); alpha is copied. Gray input reads G. *)
    procedure TransformBGRA8(Src, Dst: Pointer; Count: Integer);
    (* 16-bit interleaved: Channels 3 (RGB) or 4 (RGBA); BGR = blue first *)
    procedure TransformRGB16(Src, Dst: PWord; Count, Channels: Integer; BGR: Boolean = False);
    (* 8-bit C,M,Y,K (0 = no ink unless Inverted, as in Adobe CMYK JPEGs) to BGRA, A = 255 *)
    procedure TransformCMYK8(Src: PByte; Dst: Pointer; Count: Integer; Inverted: Boolean = False);
    procedure TransformRaster(R: TRaster);
    property Kind: TIccTransformKind read FKind;
    property InputChannels: Integer read FInCh;
    property OutputChannels: Integer read FOutCh;
  end;

var
  IccThreads: Integer = 4;     (* worker threads for large buffers; 1 = none *)
  IccGrid3: Integer = 49;      (* 3D LUT points per axis (RGB input) *)
  IccGrid4: Integer = 21;      (* 4D LUT points per axis (CMYK input) *)

(* curves *)
function IccCurveIdentity: TIccCurve;
function IccCurveGamma(G: Double): TIccCurve;
function IccCurveParam(ParType: Integer; const Params: array of Double): TIccCurve;
function IccCurveSRGB: TIccCurve;
function IccCurveRec709: TIccCurve;
function IccEvalCurve(const C: TIccCurve; X: Double): Double;
function IccEvalInvCurve(const C: TIccCurve; Y: Double): Double;

(* colour maths *)
procedure IccXYZToLab(const XYZ: TIccVec3; out Lab: TIccVec3);
procedure IccLabToXYZ(const Lab: TIccVec3; out XYZ: TIccVec3);
function IccInvert3(const M: TIccMat3; out R: TIccMat3): Boolean;
function IccMul3(const A, B: TIccMat3): TIccMat3;
(* RGB-to-XYZ(D50) colorant matrix from chromaticities, Bradford-adapted *)
function IccPrimariesToD50(Rx, Ry, Gx, Gy, Bx, By, Wx, Wy: Double): TIccMat3;

(* pipeline evaluation (also used by tests). Unbounded: final device clamps
   are skipped and inverse curves extrapolate, so a LUT sampled from it stays
   smooth across the gamut boundary (it is clamped after interpolation). *)
procedure IccEvalPipeline(const P: TIccPipeline; var V: TIccChanVec; Unbounded: Boolean = False);

(* profile writing and built-ins *)
function IccMakeRGBProfile(const Desc: string; Rx, Ry, Gx, Gy, Bx, By, Wx, Wy: Double;
  const Curve: TIccCurve; TableSize: Integer = 1024): TBytes;
function IccBuiltinName(B: TIccBuiltin): string;
function IccBuiltinProfile(B: TIccBuiltin): TBytes;
(* nclx: False when the code points mean sRGB (or are unknown); else a profile *)
function IccProfileFromCicp(Primaries, Transfer: Integer; out Icc: TBytes): Boolean;
(* PNG cHRM (white, red, green, blue x/y) and gAMA (file gamma, e.g. 0.45455) *)
function IccProfileFromChrmGama(HasChrm: Boolean; const Chrm: array of Double;
  HasGama: Boolean; FileGamma: Double; out Icc: TBytes): Boolean;

(* byte-level helpers *)
function IccIsValid(const B: TBytes): Boolean;
function IccColorSpaceOf(const B: TBytes): Cardinal;
function IccDescription(const B: TBytes): string;   (* '' if none *)
function IccIsSRGB(const B: TBytes): Boolean;       (* empty = sRGB too *)
function IccSameProfile(const A, B: TBytes): Boolean; (* byte-equal, or both sRGB *)
(* converts a raster between two profiles (empty = sRGB); False if nothing changed *)
function IccConvertRaster(R: TRaster; const SrcIcc, DstIcc: TBytes;
  Intent: TIccIntent = iiRelative; BPC: Boolean = False): Boolean;
(* cached transform; the cache owns it (do not free); nil on failure *)
function IccCachedTransform(const SrcIcc, DstIcc: TBytes; Intent: TIccIntent; BPC: Boolean): TIccTransform;
procedure IccClearCache;

implementation

const
  D50: TIccVec3 = (0.9642, 1.0, 0.8249);

type
  TByteArr = array[0..MaxInt div 2] of Byte;
  PByteArr = ^TByteArr;
  TWordArr = array[0..MaxInt div 4] of Word;
  PWordArr = ^TWordArr;

procedure IccFail(const Msg: string);
begin
  raise EIcc.Create('ICC: ' + Msg);
end;

(* ====================================================================== *)
(* curves                                                                 *)
(* ====================================================================== *)

function IccCurveIdentity: TIccCurve;
begin
  Result.Kind := ckIdentity;
  Result.Gamma := 1;
  Result.Table := nil;
  Result.ParType := 0;
  FillChar(Result.P, SizeOf(Result.P), 0);
end;

function IccCurveGamma(G: Double): TIccCurve;
begin
  Result := IccCurveIdentity;
  if Abs(G - 1) < 1e-9 then Exit;
  Result.Kind := ckGamma;
  Result.Gamma := G;
end;

function IccCurveParam(ParType: Integer; const Params: array of Double): TIccCurve;
var
  I: Integer;
begin
  Result := IccCurveIdentity;
  Result.Kind := ckParam;
  Result.ParType := ParType;
  for I := 0 to Min(High(Params), 6) do Result.P[I] := Params[I];
end;

function IccCurveSRGB: TIccCurve;
begin
  Result := IccCurveParam(3, [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045]);
end;

function IccCurveRec709: TIccCurve;
begin
  Result := IccCurveParam(3, [1 / 0.45, 1 / 1.099, 0.099 / 1.099, 1 / 4.5, 0.081]);
end;

function SafePow(B, E: Double): Double; inline;
begin
  if B <= 0 then Result := 0 else Result := Exp(E * Ln(B));
end;

function Clamp01(X: Double): Double; inline;
begin
  if X < 0 then Result := 0
  else if X > 1 then Result := 1
  else Result := X;
end;

function EvalParam(const C: TIccCurve; X: Double): Double;
var
  G, A, B, Cc, D, E, F: Double;
begin
  G := C.P[0]; A := C.P[1]; B := C.P[2]; Cc := C.P[3]; D := C.P[4]; E := C.P[5]; F := C.P[6];
  case C.ParType of
    0: Result := SafePow(X, G);
    1:
      if A * X + B >= 0 then Result := SafePow(A * X + B, G) else Result := 0;
    2:
      if A * X + B >= 0 then Result := SafePow(A * X + B, G) + Cc else Result := Cc;
    3:
      if X >= D then Result := SafePow(A * X + B, G) else Result := Cc * X;
    4:
      if X >= D then Result := SafePow(A * X + B, G) + E else Result := Cc * X + F;
  else
    Result := X;
  end;
end;

function InvParam(const C: TIccCurve; Y: Double): Double;
var
  G, A, B, Cc, D, E, F, Yd: Double;
begin
  G := C.P[0]; A := C.P[1]; B := C.P[2]; Cc := C.P[3]; D := C.P[4]; E := C.P[5]; F := C.P[6];
  if (G = 0) then Exit(Y);
  case C.ParType of
    0: Result := SafePow(Y, 1 / G);
    1:
      if (Y <= 0) or (A = 0) then
      begin
        if A <> 0 then Result := -B / A else Result := 0;
      end
      else Result := (SafePow(Y, 1 / G) - B) / A;
    2:
      if (Y <= Cc) or (A = 0) then
      begin
        if A <> 0 then Result := -B / A else Result := 0;
      end
      else Result := (SafePow(Y - Cc, 1 / G) - B) / A;
    3:
      begin
        Yd := SafePow(A * D + B, G);
        if (Y >= Yd) and (A <> 0) then Result := (SafePow(Y, 1 / G) - B) / A
        else if Cc <> 0 then Result := Y / Cc
        else Result := 0;
      end;
    4:
      begin
        Yd := SafePow(A * D + B, G) + E;
        if (Y >= Yd) and (A <> 0) then Result := (SafePow(Y - E, 1 / G) - B) / A
        else if Cc <> 0 then Result := (Y - F) / Cc
        else Result := 0;
      end;
  else
    Result := Y;
  end;
  Result := Clamp01(Result);
end;

function IccEvalCurve(const C: TIccCurve; X: Double): Double;
var
  N, I: Integer;
  T: Double;
begin
  case C.Kind of
    ckIdentity: Result := X;
    ckGamma: Result := SafePow(Clamp01(X), C.Gamma);
    ckTable:
      begin
        N := Length(C.Table);
        X := Clamp01(X);
        T := X * (N - 1);
        I := Trunc(T);
        if I >= N - 1 then Result := C.Table[N - 1]
        else Result := C.Table[I] + (C.Table[I + 1] - C.Table[I]) * (T - I);
      end;
  else
    Result := EvalParam(C, Clamp01(X));
  end;
end;

function IccEvalInvCurve(const C: TIccCurve; Y: Double): Double;
var
  N, Lo, Hi, Md: Integer;
  Inc_: Boolean;
  A, B: Double;
begin
  case C.Kind of
    ckIdentity: Result := Y;
    ckGamma: Result := SafePow(Clamp01(Y), 1 / C.Gamma);
    ckTable:
      begin
        N := Length(C.Table);
        Inc_ := C.Table[N - 1] >= C.Table[0];
        if Inc_ then
        begin
          if Y <= C.Table[0] then Exit(0);
          if Y >= C.Table[N - 1] then Exit(1);
        end
        else
        begin
          if Y >= C.Table[0] then Exit(0);
          if Y <= C.Table[N - 1] then Exit(1);
        end;
        Lo := 0;
        Hi := N - 1;
        while Hi - Lo > 1 do
        begin
          Md := (Lo + Hi) shr 1;
          if (C.Table[Md] <= Y) = Inc_ then Lo := Md else Hi := Md;
        end;
        A := C.Table[Lo];
        B := C.Table[Hi];
        if B <> A then Result := (Lo + (Y - A) / (B - A)) / (N - 1)
        else Result := Lo / (N - 1);
        Result := Clamp01(Result);
      end;
  else
    Result := InvParam(C, Clamp01(Y));
  end;
end;

function CurvesEqual(const A, B: TIccCurve): Boolean;
var
  I: Integer;
begin
  Result := False;
  if A.Kind <> B.Kind then Exit;
  case A.Kind of
    ckIdentity: Result := True;
    ckGamma: Result := A.Gamma = B.Gamma;
    ckTable:
      begin
        if Length(A.Table) <> Length(B.Table) then Exit;
        for I := 0 to High(A.Table) do
          if A.Table[I] <> B.Table[I] then Exit;
        Result := True;
      end;
  else
    begin
      if A.ParType <> B.ParType then Exit;
      for I := 0 to 6 do
        if A.P[I] <> B.P[I] then Exit;
      Result := True;
    end;
  end;
end;

(* ====================================================================== *)
(* colour maths                                                           *)
(* ====================================================================== *)

function LabF(T: Double): Double; inline;
const
  Limit = (24.0 / 116.0) * (24.0 / 116.0) * (24.0 / 116.0);
begin
  if T <= Limit then Result := (841.0 / 108.0) * T + (16.0 / 116.0)
  else Result := SafePow(T, 1.0 / 3.0);
end;

function LabFInv(T: Double): Double; inline;
const
  Limit = 24.0 / 116.0;
begin
  if T <= Limit then Result := (108.0 / 841.0) * (T - (16.0 / 116.0))
  else Result := T * T * T;
end;

procedure IccXYZToLab(const XYZ: TIccVec3; out Lab: TIccVec3);
var
  Fx, Fy, Fz: Double;
begin
  Fx := LabF(XYZ[0] / D50[0]);
  Fy := LabF(XYZ[1] / D50[1]);
  Fz := LabF(XYZ[2] / D50[2]);
  Lab[0] := 116.0 * Fy - 16.0;
  Lab[1] := 500.0 * (Fx - Fy);
  Lab[2] := 200.0 * (Fy - Fz);
end;

procedure IccLabToXYZ(const Lab: TIccVec3; out XYZ: TIccVec3);
var
  Fx, Fy, Fz: Double;
begin
  Fy := (Lab[0] + 16.0) / 116.0;
  Fx := Fy + 0.002 * Lab[1];
  Fz := Fy - 0.005 * Lab[2];
  XYZ[0] := LabFInv(Fx) * D50[0];
  XYZ[1] := LabFInv(Fy) * D50[1];
  XYZ[2] := LabFInv(Fz) * D50[2];
end;

function IccInvert3(const M: TIccMat3; out R: TIccMat3): Boolean;
var
  Det: Double;
begin
  Det := M[0][0] * (M[1][1] * M[2][2] - M[1][2] * M[2][1]) -
         M[0][1] * (M[1][0] * M[2][2] - M[1][2] * M[2][0]) +
         M[0][2] * (M[1][0] * M[2][1] - M[1][1] * M[2][0]);
  if Abs(Det) < 1e-12 then
  begin
    FillChar(R, SizeOf(R), 0);
    Exit(False);
  end;
  R[0][0] := (M[1][1] * M[2][2] - M[1][2] * M[2][1]) / Det;
  R[0][1] := (M[0][2] * M[2][1] - M[0][1] * M[2][2]) / Det;
  R[0][2] := (M[0][1] * M[1][2] - M[0][2] * M[1][1]) / Det;
  R[1][0] := (M[1][2] * M[2][0] - M[1][0] * M[2][2]) / Det;
  R[1][1] := (M[0][0] * M[2][2] - M[0][2] * M[2][0]) / Det;
  R[1][2] := (M[0][2] * M[1][0] - M[0][0] * M[1][2]) / Det;
  R[2][0] := (M[1][0] * M[2][1] - M[1][1] * M[2][0]) / Det;
  R[2][1] := (M[0][1] * M[2][0] - M[0][0] * M[2][1]) / Det;
  R[2][2] := (M[0][0] * M[1][1] - M[0][1] * M[1][0]) / Det;
  Result := True;
end;

function IccMul3(const A, B: TIccMat3): TIccMat3;
var
  I, J: Integer;
begin
  for I := 0 to 2 do
    for J := 0 to 2 do
      Result[I][J] := A[I][0] * B[0][J] + A[I][1] * B[1][J] + A[I][2] * B[2][J];
end;

function MulVec(const M: TIccMat3; const V: TIccVec3): TIccVec3;
var
  I: Integer;
begin
  for I := 0 to 2 do
    Result[I] := M[I][0] * V[0] + M[I][1] * V[1] + M[I][2] * V[2];
end;

function Identity3: TIccMat3;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result[0][0] := 1; Result[1][1] := 1; Result[2][2] := 1;
end;

function Vec3(A, B, C: Double): TIccVec3;
begin
  Result[0] := A; Result[1] := B; Result[2] := C;
end;

function XyToXYZ(X, Y: Double): TIccVec3;
begin
  Result[0] := X / Y;
  Result[1] := 1;
  Result[2] := (1 - X - Y) / Y;
end;

const
  Bradford: TIccMat3 = ((0.8951, 0.2664, -0.1614), (-0.7502, 1.7135, 0.0367), (0.0389, -0.0685, 1.0296));

function AdaptationMatrix(const SrcW, DstW: TIccVec3): TIccMat3;
var
  Inv, D: TIccMat3;
  S, T: TIccVec3;
begin
  IccInvert3(Bradford, Inv);
  S := MulVec(Bradford, SrcW);
  T := MulVec(Bradford, DstW);
  FillChar(D, SizeOf(D), 0);
  D[0][0] := T[0] / S[0];
  D[1][1] := T[1] / S[1];
  D[2][2] := T[2] / S[2];
  Result := IccMul3(Inv, IccMul3(D, Bradford));
end;

function IccPrimariesToD50(Rx, Ry, Gx, Gy, Bx, By, Wx, Wy: Double): TIccMat3;
var
  P, PInv: TIccMat3;
  R, G, B, W, S: TIccVec3;
  I: Integer;
begin
  R := XyToXYZ(Rx, Ry); G := XyToXYZ(Gx, Gy); B := XyToXYZ(Bx, By);
  W := XyToXYZ(Wx, Wy);
  for I := 0 to 2 do
  begin
    P[I][0] := R[I]; P[I][1] := G[I]; P[I][2] := B[I];
  end;
  if not IccInvert3(P, PInv) then IccFail('degenerate primaries');
  S := MulVec(PInv, W);
  for I := 0 to 2 do
  begin
    P[I][0] := P[I][0] * S[0];
    P[I][1] := P[I][1] * S[1];
    P[I][2] := P[I][2] * S[2];
  end;
  Result := IccMul3(AdaptationMatrix(W, D50), P);
end;

(* ====================================================================== *)
(* pipelines                                                              *)
(* ====================================================================== *)

procedure AddStage(var P: TIccPipeline; const S: TIccStage);
begin
  SetLength(P.Stages, Length(P.Stages) + 1);
  P.Stages[High(P.Stages)] := S;
  if Length(P.Stages) = 1 then P.InCh := S.InCh;
  P.OutCh := S.OutCh;
end;

function NewStage(Kind: TIccStageKind; InCh, OutCh: Integer): TIccStage;
begin
  Result.Kind := Kind;
  Result.InCh := InCh;
  Result.OutCh := OutCh;
  Result.Curves := nil;
  FillChar(Result.M, SizeOf(Result.M), 0);
  FillChar(Result.Off, SizeOf(Result.Off), 0);
  FillChar(Result.Grid, SizeOf(Result.Grid), 0);
  Result.Clut := nil;
  Result.Soft := False;
  Result.Trilinear := False;
end;

procedure AddMatrix(var P: TIccPipeline; InCh, OutCh: Integer; const M: TIccMat3; const Off: TIccVec3);
var
  S: TIccStage;
begin
  S := NewStage(skMatrix, InCh, OutCh);
  S.M := M;
  S.Off := Off;
  AddStage(P, S);
end;

procedure AddScale(var P: TIccPipeline; S0, S1, S2, O0, O1, O2: Double);
var
  M: TIccMat3;
begin
  FillChar(M, SizeOf(M), 0);
  M[0][0] := S0; M[1][1] := S1; M[2][2] := S2;
  AddMatrix(P, 3, 3, M, Vec3(O0, O1, O2));
end;

procedure AddSimple(var P: TIccPipeline; Kind: TIccStageKind; N: Integer);
begin
  AddStage(P, NewStage(Kind, N, N));
end;

procedure AddSoftClamp(var P: TIccPipeline; N: Integer);
var
  S: TIccStage;
begin
  S := NewStage(skClamp, N, N);
  S.Soft := True;
  AddStage(P, S);
end;

procedure AddCurves(var P: TIccPipeline; const C: TIccCurveArray; Inverse: Boolean);
var
  S: TIccStage;
begin
  if Inverse then S := NewStage(skInvCurves, Length(C), Length(C))
  else S := NewStage(skCurves, Length(C), Length(C));
  S.Curves := C;
  AddStage(P, S);
end;

procedure AppendPipeline(var P: TIccPipeline; const Q: TIccPipeline);
var
  I: Integer;
begin
  for I := 0 to High(Q.Stages) do AddStage(P, Q.Stages[I]);
end;

(* CLUT interpolation: linear over leading inputs, tetrahedral over the last
   three (LittleCMS Eval4..15Inputs), bilinear for 2 and linear for 1 *)
procedure ClutEval(const S: TIccStage; Dim, Base: Integer; const Inp: TIccChanVec;
  var Outp: TIccChanVec);
var
  Strides: array[0..15] of Integer;
  I, K, NOut: Integer;
  Px, Rx, Ry, Rz: Double;
  X0, X1, Y0, Y1, Z0, Z1: Integer;
  C0, C1, C2, C3: Double;
  T: Double;
  V0, V1: TIccChanVec;

  function Coord(Ch: Integer; out Lo, Hi: Integer; out F: Double): Boolean;
  var
    V, P: Double;
    G: Integer;
  begin
    G := S.Grid[Ch];
    V := Clamp01(Inp[Ch]);
    P := V * (G - 1);
    Lo := Trunc(P);
    if Lo >= G - 1 then
    begin
      Lo := G - 1;
      Hi := Lo;
      F := 0;
    end
    else
    begin
      Hi := Lo + 1;
      F := P - Lo;
    end;
    Coord := True;
  end;

  function D(Ofs, Ch: Integer): Double;
  begin
    D := S.Clut[Ofs + Ch];
  end;

begin
  NOut := S.OutCh;
  Strides[S.InCh - 1] := NOut;
  for I := S.InCh - 2 downto 0 do Strides[I] := Strides[I + 1] * S.Grid[I + 1];
  if S.Trilinear and (S.InCh = 3) then
  begin
    Coord(0, X0, X1, Rx);
    Coord(1, Y0, Y1, Ry);
    Coord(2, Z0, Z1, Rz);
    X0 := X0 * Strides[0]; X1 := X1 * Strides[0];
    Y0 := Y0 * Strides[1]; Y1 := Y1 * Strides[1];
    Z0 := Z0 * Strides[2]; Z1 := Z1 * Strides[2];
    for K := 0 to NOut - 1 do
    begin
      C0 := D(X0 + Y0 + Z0, K) + (D(X0 + Y0 + Z1, K) - D(X0 + Y0 + Z0, K)) * Rz;
      C1 := D(X0 + Y1 + Z0, K) + (D(X0 + Y1 + Z1, K) - D(X0 + Y1 + Z0, K)) * Rz;
      C2 := D(X1 + Y0 + Z0, K) + (D(X1 + Y0 + Z1, K) - D(X1 + Y0 + Z0, K)) * Rz;
      C3 := D(X1 + Y1 + Z0, K) + (D(X1 + Y1 + Z1, K) - D(X1 + Y1 + Z0, K)) * Rz;
      C0 := C0 + (C1 - C0) * Ry;
      C2 := C2 + (C3 - C2) * Ry;
      Outp[K] := C0 + (C2 - C0) * Rx;
    end;
    Exit;
  end;
  if S.InCh - Dim >= 3 then
  begin
    (* tetrahedral over the last three inputs *)
    I := Dim;
    Coord(I, X0, X1, Rx);
    Coord(I + 1, Y0, Y1, Ry);
    Coord(I + 2, Z0, Z1, Rz);
    X0 := X0 * Strides[I]; X1 := X1 * Strides[I];
    Y0 := Y0 * Strides[I + 1]; Y1 := Y1 * Strides[I + 1];
    Z0 := Z0 * Strides[I + 2]; Z1 := Z1 * Strides[I + 2];
    if S.InCh - Dim > 3 then
    begin
      (* more inputs before: recurse linearly on input Dim *)
      Coord(Dim, X0, X1, Px);
      ClutEval(S, Dim + 1, Base + X0 * Strides[Dim], Inp, V0);
      if X1 <> X0 then
      begin
        ClutEval(S, Dim + 1, Base + X1 * Strides[Dim], Inp, V1);
        for K := 0 to NOut - 1 do Outp[K] := V0[K] + (V1[K] - V0[K]) * Px;
      end
      else
        for K := 0 to NOut - 1 do Outp[K] := V0[K];
      Exit;
    end;
    for K := 0 to NOut - 1 do
    begin
      C0 := D(Base + X0 + Y0 + Z0, K);
      if (Rx >= Ry) and (Ry >= Rz) then
      begin
        C1 := D(Base + X1 + Y0 + Z0, K) - C0;
        C2 := D(Base + X1 + Y1 + Z0, K) - D(Base + X1 + Y0 + Z0, K);
        C3 := D(Base + X1 + Y1 + Z1, K) - D(Base + X1 + Y1 + Z0, K);
      end
      else if (Rx >= Rz) and (Rz >= Ry) then
      begin
        C1 := D(Base + X1 + Y0 + Z0, K) - C0;
        C2 := D(Base + X1 + Y1 + Z1, K) - D(Base + X1 + Y0 + Z1, K);
        C3 := D(Base + X1 + Y0 + Z1, K) - D(Base + X1 + Y0 + Z0, K);
      end
      else if (Rz >= Rx) and (Rx >= Ry) then
      begin
        C1 := D(Base + X1 + Y0 + Z1, K) - D(Base + X0 + Y0 + Z1, K);
        C2 := D(Base + X1 + Y1 + Z1, K) - D(Base + X1 + Y0 + Z1, K);
        C3 := D(Base + X0 + Y0 + Z1, K) - C0;
      end
      else if (Ry >= Rx) and (Rx >= Rz) then
      begin
        C1 := D(Base + X1 + Y1 + Z0, K) - D(Base + X0 + Y1 + Z0, K);
        C2 := D(Base + X0 + Y1 + Z0, K) - C0;
        C3 := D(Base + X1 + Y1 + Z1, K) - D(Base + X1 + Y1 + Z0, K);
      end
      else if (Ry >= Rz) and (Rz >= Rx) then
      begin
        C1 := D(Base + X1 + Y1 + Z1, K) - D(Base + X0 + Y1 + Z1, K);
        C2 := D(Base + X0 + Y1 + Z0, K) - C0;
        C3 := D(Base + X0 + Y1 + Z1, K) - D(Base + X0 + Y1 + Z0, K);
      end
      else if (Rz >= Ry) and (Ry >= Rx) then
      begin
        C1 := D(Base + X1 + Y1 + Z1, K) - D(Base + X0 + Y1 + Z1, K);
        C2 := D(Base + X0 + Y1 + Z1, K) - D(Base + X0 + Y0 + Z1, K);
        C3 := D(Base + X0 + Y0 + Z1, K) - C0;
      end
      else
      begin
        C1 := 0; C2 := 0; C3 := 0;
      end;
      Outp[K] := C0 + C1 * Rx + C2 * Ry + C3 * Rz;
    end;
  end
  else if S.InCh - Dim = 2 then
  begin
    Coord(Dim, X0, X1, Rx);
    Coord(Dim + 1, Y0, Y1, Ry);
    X0 := X0 * Strides[Dim]; X1 := X1 * Strides[Dim];
    Y0 := Y0 * Strides[Dim + 1]; Y1 := Y1 * Strides[Dim + 1];
    for K := 0 to NOut - 1 do
    begin
      T := D(Base + X0 + Y0, K) + (D(Base + X0 + Y1, K) - D(Base + X0 + Y0, K)) * Ry;
      C0 := D(Base + X1 + Y0, K) + (D(Base + X1 + Y1, K) - D(Base + X1 + Y0, K)) * Ry;
      Outp[K] := T + (C0 - T) * Rx;
    end;
  end
  else
  begin
    Coord(Dim, X0, X1, Rx);
    X0 := X0 * Strides[Dim]; X1 := X1 * Strides[Dim];
    for K := 0 to NOut - 1 do
      Outp[K] := D(Base + X0, K) + (D(Base + X1, K) - D(Base + X0, K)) * Rx;
  end;
end;

function InvCurveExt(const C: TIccCurve; Y: Double): Double;
var
  N: Integer;
  D: Double;
begin
  if (Y >= 0) and (Y <= 1) then Exit(IccEvalInvCurve(C, Y));
  case C.Kind of
    ckIdentity: Result := Y;
    ckGamma:
      if Y < 0 then Result := -SafePow(-Y, 1 / C.Gamma) else Result := SafePow(Y, 1 / C.Gamma);
    ckTable:
      begin
        N := Length(C.Table);
        if Y < 0 then
        begin
          D := C.Table[1] - C.Table[0];
          if Abs(D) > 1e-9 then Result := (Y - C.Table[0]) / D / (N - 1) else Result := 0;
        end
        else
        begin
          D := C.Table[N - 1] - C.Table[N - 2];
          if Abs(D) > 1e-9 then Result := 1 + (Y - C.Table[N - 1]) / D / (N - 1) else Result := 1;
        end;
      end;
  else
    if Y < 0 then Result := -InvParam(C, Min(-Y, 1)) * Max(1, -Y)
    else if (C.ParType = 0) and (C.P[0] > 0) then Result := SafePow(Y, 1 / C.P[0])
    else if (C.ParType >= 3) and (C.P[1] <> 0) and (C.P[0] > 0) then
      Result := (SafePow(Y - C.P[5] * Ord(C.ParType = 4), 1 / C.P[0]) - C.P[2]) / C.P[1]
    else Result := 1;
  end;
end;

procedure EvalStage(const S: TIccStage; var V: TIccChanVec; Unbounded: Boolean);
var
  I, J: Integer;
  T: TIccChanVec;
  A, B: TIccVec3;
begin
  case S.Kind of
    skCurves:
      for I := 0 to S.InCh - 1 do V[I] := IccEvalCurve(S.Curves[I], V[I]);
    skInvCurves:
      if Unbounded then
        for I := 0 to S.InCh - 1 do V[I] := InvCurveExt(S.Curves[I], V[I])
      else
        for I := 0 to S.InCh - 1 do V[I] := IccEvalInvCurve(S.Curves[I], V[I]);
    skMatrix:
      begin
        T := V;
        for I := 0 to S.OutCh - 1 do
        begin
          V[I] := S.Off[I];
          for J := 0 to S.InCh - 1 do V[I] := V[I] + S.M[I][J] * T[J];
        end;
      end;
    skClut:
      begin
        T := V;
        ClutEval(S, 0, 0, T, V);
      end;
    skLabToXYZ:
      begin
        A[0] := V[0]; A[1] := V[1]; A[2] := V[2];
        IccLabToXYZ(A, B);
        V[0] := B[0]; V[1] := B[1]; V[2] := B[2];
      end;
    skXYZToLab:
      begin
        A[0] := V[0]; A[1] := V[1]; A[2] := V[2];
        IccXYZToLab(A, B);
        V[0] := B[0]; V[1] := B[1]; V[2] := B[2];
      end;
    skClamp:
      if not (Unbounded and S.Soft) then
        for I := 0 to S.InCh - 1 do V[I] := Clamp01(V[I]);
  end;
end;

procedure IccEvalPipeline(const P: TIccPipeline; var V: TIccChanVec; Unbounded: Boolean);
var
  I: Integer;
begin
  for I := 0 to High(P.Stages) do EvalStage(P.Stages[I], V, Unbounded);
end;

(* ====================================================================== *)
(* profile parsing                                                        *)
(* ====================================================================== *)

function BE32(const B: TBytes; P: Cardinal): Cardinal; inline;
begin
  Result := (Cardinal(B[P]) shl 24) or (Cardinal(B[P + 1]) shl 16) or (Cardinal(B[P + 2]) shl 8) or B[P + 3];
end;

function BE16(const B: TBytes; P: Cardinal): Cardinal; inline;
begin
  Result := (Cardinal(B[P]) shl 8) or B[P + 1];
end;

function S15(const B: TBytes; P: Cardinal): Double; inline;
begin
  Result := Integer(BE32(B, P)) / 65536.0;
end;

function IccIsValid(const B: TBytes): Boolean;
begin
  Result := (Length(B) >= 132) and (B[36] = Ord('a')) and (B[37] = Ord('c')) and
    (B[38] = Ord('s')) and (B[39] = Ord('p'));
end;

function TIccProfile.FindTag(Sig: Cardinal; out Ofs, Size: Cardinal): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FTagSig) do
    if FTagSig[I] = Sig then
    begin
      Ofs := FTagOfs[I];
      Size := FTagSize[I];
      Exit(True);
    end;
  Ofs := 0;
  Size := 0;
  Result := False;
end;

function TIccProfile.ReadCurveAt(Ofs, Lim: Cardinal; out C: TIccCurve; out Used: Cardinal): Boolean;
const
  ParCount: array[0..4] of Integer = (1, 3, 4, 5, 7);
var
  T, N, I: Cardinal;
  FT: Integer;
begin
  Result := False;
  C := IccCurveIdentity;
  Used := 0;
  if (Ofs + 12 > Lim) or (Lim > Cardinal(Length(FData))) then Exit;
  T := BE32(FData, Ofs);
  if T = $63757276 then (* curv *)
  begin
    N := BE32(FData, Ofs + 8);
    if (N > 65536) or (Ofs + 12 + 2 * N > Lim) then Exit;
    Used := 12 + 2 * N;
    if N = 0 then C := IccCurveIdentity
    else if N = 1 then
    begin
      C := IccCurveGamma(BE16(FData, Ofs + 12) / 256.0);
    end
    else
    begin
      C.Kind := ckTable;
      SetLength(C.Table, N);
      for I := 0 to N - 1 do C.Table[I] := BE16(FData, Ofs + 12 + 2 * I) / 65535.0;
    end;
    Result := True;
  end
  else if T = $70617261 then (* para *)
  begin
    FT := BE16(FData, Ofs + 8);
    if FT > 4 then Exit;
    if Ofs + 12 + Cardinal(4 * ParCount[FT]) > Lim then Exit;
    C.Kind := ckParam;
    C.ParType := FT;
    for I := 0 to ParCount[FT] - 1 do C.P[I] := S15(FData, Ofs + 12 + 4 * I);
    Used := 12 + Cardinal(4 * ParCount[FT]);
    if (FT = 0) and (Abs(C.P[0] - 1) < 1e-9) then C := IccCurveIdentity;
    Result := True;
  end;
end;

function TIccProfile.ReadCurveTag(Sig: Cardinal; out C: TIccCurve): Boolean;
var
  Ofs, Size, Used: Cardinal;
begin
  Result := FindTag(Sig, Ofs, Size) and ReadCurveAt(Ofs, Ofs + Size, C, Used);
end;

function TIccProfile.ReadXYZTag(Sig: Cardinal; out V: TIccVec3): Boolean;
var
  Ofs, Size: Cardinal;
begin
  Result := FindTag(Sig, Ofs, Size) and (Size >= 20) and (BE32(FData, Ofs) = IccSigXYZ);
  if Result then
  begin
    V[0] := S15(FData, Ofs + 8);
    V[1] := S15(FData, Ofs + 12);
    V[2] := S15(FData, Ofs + 16);
  end
  else
    V := Vec3(0, 0, 0);
end;

function TIccProfile.ReadTextTag(Sig: Cardinal): string;
var
  Ofs, Size, T, N, I, RecCount, RecSize, Len, SOfs, Best: Cardinal;
  W: WideString;
begin
  Result := '';
  if not FindTag(Sig, Ofs, Size) or (Size < 12) then Exit;
  T := BE32(FData, Ofs);
  if T = $64657363 then (* desc *)
  begin
    N := BE32(FData, Ofs + 8);
    if 12 + N > Size then N := Size - 12;
    for I := 0 to N - 1 do
    begin
      if FData[Ofs + 12 + I] = 0 then Break;
      Result := Result + Char(FData[Ofs + 12 + I]);
    end;
  end
  else if T = $6D6C7563 then (* mluc *)
  begin
    RecCount := BE32(FData, Ofs + 8);
    RecSize := BE32(FData, Ofs + 12);
    if (RecCount = 0) or (RecSize < 12) or (16 + RecSize > Size) then Exit;
    Best := 0;
    for I := 0 to RecCount - 1 do
    begin
      if 16 + (I + 1) * RecSize > Size then Break;
      if (BE16(FData, Ofs + 16 + I * RecSize) = $656E) then begin Best := I; Break; end; (* 'en' *)
    end;
    Len := BE32(FData, Ofs + 16 + Best * RecSize + 4);
    SOfs := BE32(FData, Ofs + 16 + Best * RecSize + 8);
    if SOfs + Len > Size then Exit;
    SetLength(W, Len div 2);
    for I := 0 to Len div 2 - 1 do
      W[I + 1] := WideChar(BE16(FData, Ofs + SOfs + 2 * I));
    Result := string(W);
  end
  else if T = $74657874 then (* text *)
  begin
    for I := 8 to Size - 1 do
    begin
      if FData[Ofs + I] = 0 then Break;
      Result := Result + Char(FData[Ofs + I]);
    end;
  end;
  Result := Trim(Result);
end;

function TIccProfile.LoadFromBytes(const B: TBytes): Boolean;
var
  N, I, Ofs, Size: Cardinal;
  Ok: Boolean;
  R, G, Bl: TIccVec3;
begin
  Result := False;
  FData := Copy(B, 0, Length(B));
  if not IccIsValid(FData) then Exit;
  Size := BE32(FData, 0);
  if (Size < 132) or (Size > Cardinal(Length(FData))) then Size := Length(FData);
  SetLength(FData, Size);
  Version := BE32(FData, 8);
  DeviceClass := BE32(FData, 12);
  ColorSpace := BE32(FData, 16);
  PCSSig := BE32(FData, 20);
  if (PCSSig <> IccSigXYZ) and (PCSSig <> IccSigLab) then Exit;
  N := BE32(FData, 128);
  if (N > 1000) or (132 + 12 * N > Size) then Exit;
  SetLength(FTagSig, N);
  SetLength(FTagOfs, N);
  SetLength(FTagSize, N);
  for I := 0 to N - 1 do
  begin
    FTagSig[I] := BE32(FData, 132 + 12 * I);
    Ofs := BE32(FData, 136 + 12 * I);
    FTagOfs[I] := Ofs;
    FTagSize[I] := BE32(FData, 140 + 12 * I);
    if (Ofs > Size) or (FTagSize[I] > Size - Ofs) then
    begin
      FTagSig[I] := 0; (* unusable tag *)
      FTagSize[I] := 0;
    end;
  end;
  Description := ReadTextTag($64657363); (* desc *)
  HasWhitePoint := ReadXYZTag($77747074, WhitePoint); (* wtpt *)
  if not HasWhitePoint then WhitePoint := D50;
  MediaWhite := WhitePoint;
  if (Version < $04000000) and (DeviceClass = IccSigMntr) then MediaWhite := D50;
  if (MediaWhite[1] <= 0) then MediaWhite := D50;
  (* matrix / TRC *)
  HasMatrixShaper := False;
  if ColorSpace = IccSigRGB then
  begin
    Ok := ReadXYZTag($7258595A, R) and ReadXYZTag($6758595A, G) and ReadXYZTag($6258595A, Bl) and
      ReadCurveTag($72545243, TRC[0]) and ReadCurveTag($67545243, TRC[1]) and ReadCurveTag($62545243, TRC[2]);
    if Ok then
    begin
      for I := 0 to 2 do
      begin
        Matrix[I][0] := R[I]; Matrix[I][1] := G[I]; Matrix[I][2] := Bl[I];
      end;
      HasMatrixShaper := True;
    end;
  end;
  HasGrayTRC := (ColorSpace = IccSigGray) and ReadCurveTag($6B545243, GrayTRC);
  Result := (Channels > 0) and (HasMatrixShaper or HasGrayTRC or HasLut(True, iiPerceptual) or
    HasLut(False, iiPerceptual));
end;

class function TIccProfile.FromBytes(const B: TBytes): TIccProfile;
begin
  Result := TIccProfile.Create;
  try
    if not Result.LoadFromBytes(B) then FreeAndNil(Result);
  except
    FreeAndNil(Result);
  end;
end;

class function TIccProfile.FromBuiltin(B: TIccBuiltin): TIccProfile;
begin
  Result := FromBytes(IccBuiltinProfile(B));
end;

function TIccProfile.Channels: Integer;
begin
  case ColorSpace of
    IccSigRGB, IccSigLab, IccSigXYZ: Result := 3;
    IccSigGray: Result := 1;
    IccSigCMYK: Result := 4;
  else
    Result := 0;
  end;
end;

function TIccProfile.PCS: TIccPcs;
begin
  if PCSSig = IccSigLab then Result := ipLab else Result := ipXYZ;
end;

function TIccProfile.LutTagFor(ToPcs: Boolean; Intent: TIccIntent; out Ofs, Size: Cardinal): Boolean;
var
  Base, Sig: Cardinal;
  N: Integer;
begin
  if ToPcs then Base := $41324230 else Base := $42324130; (* A2B0 / B2A0 *)
  case Intent of
    iiPerceptual: N := 0;
    iiSaturation: N := 2;
  else
    N := 1;
  end;
  Sig := Base + Cardinal(N);
  Result := FindTag(Sig, Ofs, Size);
  if not Result then Result := FindTag(Base, Ofs, Size);
  if Result then
  begin
    Sig := BE32(FData, Ofs);
    Result := (Size >= 32) and ((Sig = $6D667431) or (Sig = $6D667432) or (Sig = $6D414220) or
      (Sig = $6D424120));
  end;
end;

function TIccProfile.HasLut(ToPcs: Boolean; Intent: TIccIntent): Boolean;
var
  O, S: Cardinal;
begin
  Result := LutTagFor(ToPcs, Intent, O, S);
end;

(* reads a lut8 / lut16 / lutAtoB / lutBtoA tag into P (normalised values) *)
function TIccProfile.ReadLut(Ofs, Size: Cardinal; var P: TIccPipeline; out IsV2Lab: Boolean): Boolean;
var
  T, Lim, InCh, OutCh, GridP, NIn, NOut, I, J, K, Total, Q: Cardinal;
  St: TIccStage;
  Mx: TIccMat3;
  IsIdent: Boolean;
  Curves: TIccCurveArray;
  OB, OMat, OM, OClut, OA: Cardinal;

  function ReadCurveSet(At, Count: Cardinal; out Cs: TIccCurveArray): Boolean;
  var
    N, U: Cardinal;
    Pos: Cardinal;
  begin
    SetLength(Cs, Count);
    Pos := At;
    ReadCurveSet := True;
    for N := 0 to Count - 1 do
    begin
      if not ReadCurveAt(Pos, Lim, Cs[N], U) then
      begin
        ReadCurveSet := False;
        Exit;
      end;
      Pos := Pos + ((U + 3) and not Cardinal(3));
    end;
  end;

  function AllIdentity(const Cs: TIccCurveArray): Boolean;
  var
    N: Integer;
  begin
    AllIdentity := True;
    for N := 0 to High(Cs) do
      if Cs[N].Kind <> ckIdentity then AllIdentity := False;
  end;

  function ReadClutAt(At, InC, OutC: Cardinal; out S: TIccStage): Boolean;
  var
    N, Prec, Cnt: Cardinal;
  begin
    ReadClutAt := False;
    S := NewStage(skClut, InC, OutC);
    if At + 20 > Lim then Exit;
    Cnt := 1;
    for N := 0 to InC - 1 do
    begin
      S.Grid[N] := FData[At + N];
      if S.Grid[N] < 2 then Exit;
      Cnt := Cnt * Cardinal(S.Grid[N]);
      if Cnt > 16 * 1024 * 1024 then Exit;
    end;
    Prec := FData[At + 16];
    if (Prec <> 1) and (Prec <> 2) then Exit;
    Cnt := Cnt * OutC;
    if At + 20 + Cnt * Prec > Lim then Exit;
    SetLength(S.Clut, Cnt);
    if Prec = 1 then
      for N := 0 to Cnt - 1 do S.Clut[N] := FData[At + 20 + N] / 255.0
    else
      for N := 0 to Cnt - 1 do S.Clut[N] := BE16(FData, At + 20 + 2 * N) / 65535.0;
    ReadClutAt := True;
  end;

  procedure ReadMatrix12(At: Cardinal);
  var
    R, C: Integer;
    Mm: TIccMat3;
    Oo: TIccVec3;
  begin
    for R := 0 to 2 do
      for C := 0 to 2 do Mm[R][C] := S15(FData, At + Cardinal(4 * (R * 3 + C)));
    for R := 0 to 2 do Oo[R] := S15(FData, At + 36 + Cardinal(4 * R));
    AddMatrix(P, 3, 3, Mm, Oo);
  end;

begin
  Result := False;
  IsV2Lab := False;
  Lim := Ofs + Size;
  T := BE32(FData, Ofs);
  P.InCh := 0;
  P.OutCh := 0;
  P.Stages := nil;
  if (T = $6D667431) or (T = $6D667432) then (* mft1 / mft2 *)
  begin
    InCh := FData[Ofs + 8];
    OutCh := FData[Ofs + 9];
    GridP := FData[Ofs + 10];
    if (InCh < 1) or (InCh > 15) or (OutCh < 1) or (OutCh > 15) or (GridP < 2) then Exit;
    if T = $6D667432 then
    begin
      if Ofs + 52 > Lim then Exit;
      NIn := BE16(FData, Ofs + 48);
      NOut := BE16(FData, Ofs + 50);
      Q := Ofs + 52;
      IsV2Lab := True;
    end
    else
    begin
      NIn := 256;
      NOut := 256;
      Q := Ofs + 48;
    end;
    if (NIn < 2) or (NOut < 2) then Exit;
    Total := 1;
    for I := 1 to InCh do
    begin
      Total := Total * GridP;
      if Total > 16 * 1024 * 1024 then Exit;
    end;
    if T = $6D667432 then K := 2 else K := 1;
    if Q + K * (InCh * NIn + Total * OutCh + OutCh * NOut) > Lim then Exit;
    (* matrix (only meaningful with 3 inputs) *)
    if InCh = 3 then
    begin
      for I := 0 to 2 do
        for J := 0 to 2 do Mx[I][J] := S15(FData, Ofs + 12 + 4 * (I * 3 + J));
      IsIdent := True;
      for I := 0 to 2 do
        for J := 0 to 2 do
          if Abs(Mx[I][J] - Ord(I = J)) > 1e-9 then IsIdent := False;
      if not IsIdent then AddMatrix(P, 3, 3, Mx, Vec3(0, 0, 0));
    end;
    SetLength(Curves, InCh);
    for I := 0 to InCh - 1 do
    begin
      Curves[I].Kind := ckTable;
      Curves[I].Gamma := 1;
      SetLength(Curves[I].Table, NIn);
      for J := 0 to NIn - 1 do
        if K = 2 then Curves[I].Table[J] := BE16(FData, Q + 2 * (I * NIn + J)) / 65535.0
        else Curves[I].Table[J] := FData[Q + I * NIn + J] / 255.0;
    end;
    AddCurves(P, Curves, False);
    Q := Q + K * InCh * NIn;
    St := NewStage(skClut, InCh, OutCh);
    for I := 0 to InCh - 1 do St.Grid[I] := GridP;
    SetLength(St.Clut, Total * OutCh);
    for I := 0 to Total * OutCh - 1 do
      if K = 2 then St.Clut[I] := BE16(FData, Q + 2 * I) / 65535.0
      else St.Clut[I] := FData[Q + I] / 255.0;
    AddStage(P, St);
    Q := Q + K * Total * OutCh;
    SetLength(Curves, OutCh);
    for I := 0 to OutCh - 1 do
    begin
      Curves[I] := IccCurveIdentity;
      Curves[I].Kind := ckTable;
      SetLength(Curves[I].Table, NOut);
      for J := 0 to NOut - 1 do
        if K = 2 then Curves[I].Table[J] := BE16(FData, Q + 2 * (I * NOut + J)) / 65535.0
        else Curves[I].Table[J] := FData[Q + I * NOut + J] / 255.0;
    end;
    AddCurves(P, Curves, False);
    P.InCh := InCh;
    P.OutCh := OutCh;
    Result := True;
  end
  else if (T = $6D414220) or (T = $6D424120) then (* mAB / mBA *)
  begin
    InCh := FData[Ofs + 8];
    OutCh := FData[Ofs + 9];
    if (InCh < 1) or (InCh > 15) or (OutCh < 1) or (OutCh > 15) then Exit;
    OB := BE32(FData, Ofs + 12);
    OMat := BE32(FData, Ofs + 16);
    OM := BE32(FData, Ofs + 20);
    OClut := BE32(FData, Ofs + 24);
    OA := BE32(FData, Ofs + 28);
    if T = $6D414220 then
    begin
      (* A -> CLUT -> M -> Matrix -> B *)
      if OA <> 0 then
      begin
        if not ReadCurveSet(Ofs + OA, InCh, Curves) then Exit;
        if not AllIdentity(Curves) then AddCurves(P, Curves, False);
      end;
      if OClut <> 0 then
      begin
        if not ReadClutAt(Ofs + OClut, InCh, OutCh, St) then Exit;
        AddStage(P, St);
      end
      else if InCh <> OutCh then Exit;
      if (OM <> 0) and (OutCh = 3) then
      begin
        if not ReadCurveSet(Ofs + OM, OutCh, Curves) then Exit;
        if not AllIdentity(Curves) then AddCurves(P, Curves, False);
      end;
      if (OMat <> 0) and (OutCh = 3) then
      begin
        if Ofs + OMat + 48 > Lim then Exit;
        ReadMatrix12(Ofs + OMat);
      end;
      if OB = 0 then Exit;
      if not ReadCurveSet(Ofs + OB, OutCh, Curves) then Exit;
      if not AllIdentity(Curves) then AddCurves(P, Curves, False);
    end
    else
    begin
      (* B -> Matrix -> M -> CLUT -> A *)
      if OB = 0 then Exit;
      if not ReadCurveSet(Ofs + OB, InCh, Curves) then Exit;
      if not AllIdentity(Curves) then AddCurves(P, Curves, False);
      if (OMat <> 0) and (InCh = 3) then
      begin
        if Ofs + OMat + 48 > Lim then Exit;
        ReadMatrix12(Ofs + OMat);
      end;
      if (OM <> 0) and (InCh = 3) then
      begin
        if not ReadCurveSet(Ofs + OM, InCh, Curves) then Exit;
        if not AllIdentity(Curves) then AddCurves(P, Curves, False);
      end;
      if OClut <> 0 then
      begin
        if not ReadClutAt(Ofs + OClut, InCh, OutCh, St) then Exit;
        AddStage(P, St);
      end
      else if InCh <> OutCh then Exit;
      if OA <> 0 then
      begin
        if not ReadCurveSet(Ofs + OA, OutCh, Curves) then Exit;
        if not AllIdentity(Curves) then AddCurves(P, Curves, False);
      end;
    end;
    P.InCh := InCh;
    P.OutCh := OutCh;
    Result := True;
  end;
end;

(* encoded PCS (0..1) -> real PCS values *)
procedure AddPcsDecode(var P: TIccPipeline; Pcs: TIccPcs; V2Lab: Boolean);
const
  XyzScale = 65535.0 / 32768.0;
begin
  if Pcs = ipXYZ then
    AddScale(P, XyzScale, XyzScale, XyzScale, 0, 0, 0)
  else if V2Lab then
    AddScale(P, 100.0 * 65535.0 / 65280.0, 65535.0 / 256.0, 65535.0 / 256.0, 0, -128, -128)
  else
    AddScale(P, 100.0, 255.0, 255.0, 0, -128, -128);
end;

procedure AddPcsEncode(var P: TIccPipeline; Pcs: TIccPcs; V2Lab: Boolean);
const
  XyzScale = 32768.0 / 65535.0;
begin
  if Pcs = ipXYZ then
    AddScale(P, XyzScale, XyzScale, XyzScale, 0, 0, 0)
  else if V2Lab then
    AddScale(P, 65280.0 / 65535.0 / 100.0, 256.0 / 65535.0, 256.0 / 65535.0, 0,
      128 * 256.0 / 65535.0, 128 * 256.0 / 65535.0)
  else
    AddScale(P, 1 / 100.0, 1 / 255.0, 1 / 255.0, 0, 128 / 255.0, 128 / 255.0);
  AddSimple(P, skClamp, 3);
end;

function TIccProfile.DeviceToPcs(Intent: TIccIntent; out P: TIccPipeline): Boolean;
var
  Ofs, Size: Cardinal;
  V2: Boolean;
  C: TIccCurveArray;
  M: TIccMat3;
begin
  P.InCh := 0;
  P.OutCh := 0;
  P.Stages := nil;
  Result := False;
  if LutTagFor(True, Intent, Ofs, Size) then
  begin
    if not ReadLut(Ofs, Size, P, V2) then Exit;
    if (P.InCh <> Channels) or (P.OutCh <> 3) then Exit;
    if BE32(FData, Ofs) = $6D667431 then V2 := False;
    AddPcsDecode(P, PCS, V2);
    Result := True;
  end
  else if HasMatrixShaper then
  begin
    SetLength(C, 3);
    C[0] := TRC[0]; C[1] := TRC[1]; C[2] := TRC[2];
    AddCurves(P, C, False);
    AddMatrix(P, 3, 3, Matrix, Vec3(0, 0, 0));
    if PCS = ipLab then AddSimple(P, skXYZToLab, 3);
    Result := True;
  end
  else if HasGrayTRC then
  begin
    SetLength(C, 1);
    C[0] := GrayTRC;
    AddCurves(P, C, False);
    FillChar(M, SizeOf(M), 0);
    if PCS = ipLab then
      M[0][0] := 100
    else
    begin
      M[0][0] := D50[0]; M[1][0] := D50[1]; M[2][0] := D50[2];
    end;
    AddMatrix(P, 1, 3, M, Vec3(0, 0, 0));
    Result := True;
  end;
  if Result then P.InCh := Channels;
end;

function TIccProfile.PcsToDevice(Intent: TIccIntent; out P: TIccPipeline): Boolean;
var
  Ofs, Size: Cardinal;
  V2: Boolean;
  C: TIccCurveArray;
  M, Inv: TIccMat3;
  Lut: TIccPipeline;
  I: Integer;
begin
  P.InCh := 0;
  P.OutCh := 0;
  P.Stages := nil;
  Result := False;
  if LutTagFor(False, Intent, Ofs, Size) then
  begin
    if not ReadLut(Ofs, Size, Lut, V2) then Exit;
    if (Lut.InCh <> 3) or (Lut.OutCh <> Channels) then Exit;
    (* like LittleCMS: Lab output tables are interpolated trilinearly *)
    if PCS = ipLab then
      for I := 0 to High(Lut.Stages) do
        if Lut.Stages[I].Kind = skClut then Lut.Stages[I].Trilinear := True;
    if BE32(FData, Ofs) = $6D667431 then V2 := False;
    AddPcsEncode(P, PCS, V2);
    AppendPipeline(P, Lut);
    AddSoftClamp(P, Channels);
    Result := True;
  end
  else if HasMatrixShaper then
  begin
    if PCS = ipLab then AddSimple(P, skLabToXYZ, 3);
    if not IccInvert3(Matrix, Inv) then Exit;
    AddMatrix(P, 3, 3, Inv, Vec3(0, 0, 0));
    AddSoftClamp(P, 3);
    SetLength(C, 3);
    C[0] := TRC[0]; C[1] := TRC[1]; C[2] := TRC[2];
    AddCurves(P, C, True);
    Result := True;
  end
  else if HasGrayTRC then
  begin
    FillChar(M, SizeOf(M), 0);
    if PCS = ipLab then M[0][0] := 1 / 100 else M[0][1] := 1 / D50[1];
    AddMatrix(P, 3, 1, M, Vec3(0, 0, 0));
    AddSoftClamp(P, 1);
    SetLength(C, 1);
    C[0] := GrayTRC;
    AddCurves(P, C, True);
    Result := True;
  end;
  if Result then
  begin
    P.InCh := 3;
    P.OutCh := Channels;
  end;
end;

function TIccProfile.IsSRGB: Boolean;
var
  S: TIccProfile;
  T: TIccTransform;
  I, J, K, C: Integer;
  V, O: TIccChanVec;
begin
  Result := False;
  if ColorSpace <> IccSigRGB then Exit;
  S := TIccProfile.FromBuiltin(ibSRGB);
  T := nil;
  try
    try
      T := TIccTransform.Create(Self, S, iiRelative, False);
    except
      Exit;
    end;
    FillChar(V, SizeOf(V), 0);
    for I := 0 to 8 do
      for J := 0 to 8 do
        for K := 0 to 8 do
        begin
          V[0] := I / 8; V[1] := J / 8; V[2] := K / 8;
          T.EvalFloat(V, O);
          for C := 0 to 2 do
            if Abs(O[C] - V[C]) > 2.0 / 255 then Exit;
        end;
    Result := True;
  finally
    T.Free;
    S.Free;
  end;
end;

(* ====================================================================== *)
(* transforms                                                             *)
(* ====================================================================== *)

function UsesMatrixShaper(P: TIccProfile; ToPcs: Boolean; Intent: TIccIntent): Boolean;
begin
  Result := (P.ColorSpace = IccSigRGB) and P.HasMatrixShaper and (P.PCS = ipXYZ) and
    not P.HasLut(ToPcs, Intent);
end;

(* darkest neutral the profile produces, as XYZ (relative colorimetric) *)
function DetectBlack(P: TIccProfile; Intent: TIccIntent; AsOutput: Boolean): TIccVec3;
var
  Pipe, Back: TIccPipeline;
  V: TIccChanVec;
  I: Integer;
  Lab, XYZ: TIccVec3;
begin
  Result := Vec3(0, 0, 0);
  FillChar(V, SizeOf(V), 0);
  if (P.Version >= $04000000) and (Intent in [iiPerceptual, iiSaturation]) and not P.HasMatrixShaper then
  begin
    (* v4 perceptual/saturation tables share a fixed black (as in LittleCMS) *)
    Result := Vec3(0.00336, 0.0034731, 0.00287);
    Exit;
  end;
  if (P.ColorSpace = IccSigCMYK) and (P.DeviceClass = $70727472) and (Intent = iiRelative) and
    P.HasLut(False, iiPerceptual) then
  begin
    (* printer CMYK, relative: Lab 0 through the perceptual B2A, back through
       the relative A2B (LittleCMS BlackPointUsingPerceptualBlack) *)
    if not P.PcsToDevice(iiPerceptual, Back) or not P.DeviceToPcs(Intent, Pipe) then Exit;
    IccEvalPipeline(Back, V);
  end
  else if AsOutput and P.HasLut(False, Intent) then
  begin
    (* darkest reproducible: Lab 0 -> device -> PCS *)
    if not P.PcsToDevice(Intent, Back) or not P.DeviceToPcs(Intent, Pipe) then Exit;
    if P.PCS = ipXYZ then
    begin
      V[0] := 0; V[1] := 0; V[2] := 0;
    end;
    IccEvalPipeline(Back, V);
  end
  else
  begin
    if not P.DeviceToPcs(Intent, Pipe) then Exit;
    if P.ColorSpace = IccSigCMYK then
      for I := 0 to 3 do V[I] := 1
    else
      for I := 0 to 2 do V[I] := 0;
  end;
  IccEvalPipeline(Pipe, V);
  if P.PCS = ipLab then
  begin
    Lab := Vec3(V[0], 0, 0);
  end
  else
  begin
    XYZ := Vec3(V[0], V[1], V[2]);
    IccXYZToLab(XYZ, Lab);
    Lab[1] := 0; Lab[2] := 0;
  end;
  if Lab[0] > 50 then Lab[0] := 50;
  if Lab[0] < 0 then Lab[0] := 0;
  IccLabToXYZ(Lab, Result);
end;

constructor TIccTransform.Create(Src, Dst: TIccProfile; Intent: TIccIntent; BPC: Boolean);
var
  SrcP, DstP: TIccPipeline;
  TagIntent: TIccIntent;
  A: TIccMat3;
  AOff: TIccVec3;
  HasA: Boolean;
  BIn, BOut: TIccVec3;
  I: Integer;
  Tx: Double;
begin
  inherited Create;
  if (Src = nil) or (Dst = nil) then IccFail('missing profile');
  TagIntent := Intent;
  if Intent = iiAbsolute then TagIntent := iiRelative;
  (* like LittleCMS: v4 perceptual/saturation output always uses BPC *)
  if (Intent in [iiPerceptual, iiSaturation]) and (Dst.Version >= $04000000) then BPC := True;
  if not Src.DeviceToPcs(TagIntent, SrcP) then IccFail('the source profile cannot be used as input');
  if not Dst.PcsToDevice(TagIntent, DstP) then IccFail('the destination profile cannot be used as output');
  FInCh := Src.Channels;
  FOutCh := Dst.Channels;
  (* PCS connection in XYZ: optional absolute scale and BPC *)
  A := Identity3;
  AOff := Vec3(0, 0, 0);
  HasA := False;
  if Intent = iiAbsolute then
  begin
    for I := 0 to 2 do
      if Dst.MediaWhite[I] > 0 then A[I][I] := Src.MediaWhite[I] / Dst.MediaWhite[I];
    HasA := True;
  end
  else if BPC then
  begin
    BIn := DetectBlack(Src, TagIntent, False);
    BOut := DetectBlack(Dst, TagIntent, True);
    if (Abs(BIn[0] - BOut[0]) > 1e-6) or (Abs(BIn[1] - BOut[1]) > 1e-6) or (Abs(BIn[2] - BOut[2]) > 1e-6) then
    begin
      for I := 0 to 2 do
      begin
        Tx := BIn[I] - D50[I];
        if Abs(Tx) < 1e-9 then Continue;
        A[I][I] := (BOut[I] - D50[I]) / Tx;
        AOff[I] := -D50[I] * (BOut[I] - BIn[I]) / Tx;
      end;
      HasA := True;
    end;
  end;
  FPipe := SrcP;
  if HasA or (Src.PCS <> Dst.PCS) then
  begin
    if Src.PCS = ipLab then AddSimple(FPipe, skLabToXYZ, 3);
    if HasA then AddMatrix(FPipe, 3, 3, A, AOff);
    if Dst.PCS = ipLab then AddSimple(FPipe, skXYZToLab, 3);
  end;
  AppendPipeline(FPipe, DstP);
  FPipe.InCh := FInCh;
  FPipe.OutCh := FOutCh;
  (* pick the fast path *)
  if UsesMatrixShaper(Src, True, TagIntent) and UsesMatrixShaper(Dst, False, TagIntent) then
  begin
    FKind := tkMatShaper;
    BuildMatShaper(Src, Dst, A, AOff);
    CheckIdentity;
  end
  else if (FInCh = 3) and ((FOutCh = 3) or (FOutCh = 1)) then
  begin
    FKind := tkLut3;
    SetupPostCurves(Dst, TagIntent);
    BuildLut(EnsureRange(IccGrid3, 2, 129));
    CheckIdentity;
  end
  else if (FInCh = 1) and ((FOutCh = 3) or (FOutCh = 1)) then
  begin
    FKind := tkLut1;
    BuildLut(0);
  end
  else if (FInCh = 4) and ((FOutCh = 3) or (FOutCh = 1)) then
  begin
    FKind := tkLut4;
    SetupPostCurves(Dst, TagIntent);
    BuildLut(EnsureRange(IccGrid4, 2, 33));
  end
  else
    FKind := tkFloat;
end;

(* A destination with output curves (matrix/TRC RGB or a gray TRC): the LUT
   then stores linear values and the curves are applied after interpolation,
   which keeps the steep start of the curves out of the interpolation. *)
procedure TIccTransform.SetupPostCurves(Dst: TIccProfile; Intent: TIccIntent);
var
  N, I: Integer;
begin
  FGridPipe := FPipe;
  FPostCurves := False;
  N := Length(FPipe.Stages);
  if (N < 3) or Dst.HasLut(False, Intent) then Exit;
  if (FPipe.Stages[N - 1].Kind <> skInvCurves) or (FPipe.Stages[N - 2].Kind <> skClamp) then Exit;
  if Dst.ColorSpace = IccSigRGB then
    for I := 0 to 2 do FOutCurves[I] := Dst.TRC[I]
  else if Dst.ColorSpace = IccSigGray then
    for I := 0 to 2 do FOutCurves[I] := Dst.GrayTRC
  else
    Exit;
  SetLength(FGridPipe.Stages, N - 2);
  FPostCurves := True;
end;

procedure TIccTransform.EvalFloat(const Inp: TIccChanVec; out Outp: TIccChanVec);
begin
  Outp := Inp;
  IccEvalPipeline(FPipe, Outp);
  if FOutCh = 1 then
  begin
    Outp[1] := Outp[0];
    Outp[2] := Outp[0];
  end;
end;

procedure BuildOutTables8(const C: TIccCurve; out Coarse, Fine: TBytes);
var
  I: Integer;
begin
  SetLength(Coarse, 65536);
  SetLength(Fine, 65536);
  for I := 0 to 65535 do
  begin
    Coarse[I] := Round(Clamp01(IccEvalInvCurve(C, I / 65535.0)) * 255);
    Fine[I] := Round(Clamp01(IccEvalInvCurve(C, I / (65535.0 * 64))) * 255);
  end;
end;

procedure BuildOutTables16(const C: TIccCurve; out Coarse, Fine: TIccWords);
var
  I: Integer;
begin
  SetLength(Coarse, 65537);
  SetLength(Fine, 65537);
  for I := 0 to 65535 do
  begin
    Coarse[I] := Round(Clamp01(IccEvalInvCurve(C, I / 65535.0)) * 65535);
    Fine[I] := Round(Clamp01(IccEvalInvCurve(C, I / (65535.0 * 64))) * 65535);
  end;
  Coarse[65536] := Coarse[65535];
  Fine[65536] := Fine[65535];
end;

procedure TIccTransform.BuildMatShaper(const SrcP, DstP: TIccProfile; const A: TIccMat3; const AOff: TIccVec3);
var
  Inv, M: TIccMat3;
  O: TIccVec3;
  I, J, V: Integer;
begin
  IccInvert3(DstP.Matrix, Inv);
  M := IccMul3(Inv, IccMul3(A, SrcP.Matrix));
  O := MulVec(Inv, AOff);
  for I := 0 to 2 do
  begin
    for J := 0 to 2 do FMat[I * 3 + J] := M[I][J];
    FOffs[I] := O[I];
    FInCurves[I] := SrcP.TRC[I];
    FOutCurves[I] := DstP.TRC[I];
    for V := 0 to 255 do FIn8[I, V] := IccEvalCurve(SrcP.TRC[I], V / 255.0);
  end;
end;

procedure TIccTransform.Ensure8;
var
  I: Integer;
begin
  if FHave8 or not ((FKind = tkMatShaper) or FPostCurves) then Exit;
  for I := 0 to 2 do
  begin
    if (I > 0) and CurvesEqual(FOutCurves[I], FOutCurves[0]) then
    begin
      FOut8C[I] := FOut8C[0];
      FOut8F[I] := FOut8F[0];
    end
    else if (I > 1) and CurvesEqual(FOutCurves[I], FOutCurves[1]) then
    begin
      FOut8C[I] := FOut8C[1];
      FOut8F[I] := FOut8F[1];
    end
    else
      BuildOutTables8(FOutCurves[I], FOut8C[I], FOut8F[I]);
  end;
  FHave8 := True;
end;

procedure TIccTransform.Ensure16;
var
  I, V: Integer;
begin
  if FHave16 or not ((FKind = tkMatShaper) or FPostCurves) then Exit;
  for I := 0 to 2 do
  begin
    if FKind <> tkMatShaper then
      (* post curves only *)
    else if (I > 0) and CurvesEqual(FInCurves[I], FInCurves[0]) then FIn16[I] := FIn16[0]
    else
    begin
      SetLength(FIn16[I], 65536);
      for V := 0 to 65535 do FIn16[I][V] := IccEvalCurve(FInCurves[I], V / 65535.0);
    end;
    if (I > 0) and CurvesEqual(FOutCurves[I], FOutCurves[0]) then
    begin
      FOut16C[I] := FOut16C[0];
      FOut16F[I] := FOut16F[0];
    end
    else
      BuildOutTables16(FOutCurves[I], FOut16C[I], FOut16F[I]);
  end;
  FHave16 := True;
end;

(* grid samples: unbounded pipeline, values kept within [-1, 2] *)
procedure TIccTransform.EvalGrid(const Inp: TIccChanVec; out Outp: TIccChanVec);
var
  C: Integer;
begin
  Outp := Inp;
  if FPostCurves then IccEvalPipeline(FGridPipe, Outp, True)
  else IccEvalPipeline(FPipe, Outp, True);
  if FOutCh = 1 then
  begin
    Outp[1] := Outp[0];
    Outp[2] := Outp[0];
  end;
  for C := 0 to 2 do Outp[C] := EnsureRange(Outp[C], -1.0, 2.0);
end;

procedure TIccTransform.BuildLut(N: Integer);
var
  I, J, K, L, C, P: Integer;
  V, O: TIccChanVec;
begin
  FillChar(V, SizeOf(V), 0);
  FGridN := N;
  case FKind of
    tkLut1:
      begin
        for I := 0 to 255 do
        begin
          V[0] := I / 255.0;
          EvalFloat(V, O);
          for C := 0 to 2 do FGray8[I, C] := Round(Clamp01(O[C]) * 255);
        end;
        SetLength(FGray16, 4097 * 3);
        for I := 0 to 4096 do
        begin
          V[0] := I / 4096.0;
          EvalFloat(V, O);
          for C := 0 to 2 do FGray16[I * 3 + C] := Round(Clamp01(O[C]) * 65535);
        end;
      end;
    tkLut3:
      begin
        SetLength(FLut, N * N * N * 3);
        P := 0;
        for I := 0 to N - 1 do
          for J := 0 to N - 1 do
            for K := 0 to N - 1 do
            begin
              V[0] := I / (N - 1); V[1] := J / (N - 1); V[2] := K / (N - 1);
              EvalGrid(V, O);
              for C := 0 to 2 do FLut[P + C] := O[C];
              Inc(P, 3);
            end;
      end;
    tkLut4:
      begin
        SetLength(FLut, N * N * N * N * 3);
        P := 0;
        for L := 0 to N - 1 do
          for I := 0 to N - 1 do
            for J := 0 to N - 1 do
              for K := 0 to N - 1 do
              begin
                V[0] := L / (N - 1); V[1] := I / (N - 1); V[2] := J / (N - 1); V[3] := K / (N - 1);
                EvalGrid(V, O);
                for C := 0 to 2 do FLut[P + C] := O[C];
                Inc(P, 3);
              end;
      end;
  end;
end;

procedure TIccTransform.CheckIdentity;
var
  I, J, K, C: Integer;
  V, O: TIccChanVec;
begin
  if (FInCh <> 3) or (FOutCh <> 3) then Exit;
  FillChar(V, SizeOf(V), 0);
  for I := 0 to 16 do
    for J := 0 to 16 do
      for K := 0 to 16 do
      begin
        V[0] := I / 16; V[1] := J / 16; V[2] := K / 16;
        EvalFloat(V, O);
        for C := 0 to 2 do
          if Abs(O[C] - V[C]) > 0.02 / 255 then Exit;
      end;
  FKind := tkIdentity;
end;

(* ---------- per-pixel kernels ---------- *)

function OutLookup8(const Coarse, Fine: TBytes; L: Single): Byte; inline;
begin
  if L <= 0 then Result := Fine[0]
  else if L >= 1 then Result := Coarse[65535]
  else if L < 1.0 / 64 then Result := Fine[Trunc(L * (65535.0 * 64) + 0.5)]
  else Result := Coarse[Trunc(L * 65535.0 + 0.5)];
end;

function OutLookup16(const Coarse, Fine: TIccWords; L: Single): Word; inline;
var
  T: Single;
  I: Integer;
begin
  if L <= 0 then Result := Fine[0]
  else if L >= 1 then Result := Coarse[65535]
  else if L < 1.0 / 64 then
  begin
    T := L * (65535.0 * 64);
    I := Trunc(T);
    Result := Trunc(Fine[I] + (Fine[I + 1] - Fine[I]) * (T - I) + 0.5);
  end
  else
  begin
    T := L * 65535.0;
    I := Trunc(T);
    Result := Trunc(Coarse[I] + (Coarse[I + 1] - Coarse[I]) * (T - I) + 0.5);
  end;
end;

(* tetrahedral interpolation of a 3-output float grid; Fx/Fy/Fz 0..1 *)
procedure Tetra3(const Lut: TIccSingles; Base, SX, SY, SZ: Integer; Fx, Fy, Fz: Single;
  out O0, O1, O2: Single);
var
  C0, C1, C2, C3: Single;
  K: Integer;
  R: array[0..2] of Single;
begin
  for K := 0 to 2 do
  begin
    C0 := Lut[Base + K];
    if (Fx >= Fy) and (Fy >= Fz) then
    begin
      C1 := Lut[Base + SX + K] - C0;
      C2 := Lut[Base + SX + SY + K] - Lut[Base + SX + K];
      C3 := Lut[Base + SX + SY + SZ + K] - Lut[Base + SX + SY + K];
    end
    else if (Fx >= Fz) and (Fz >= Fy) then
    begin
      C1 := Lut[Base + SX + K] - C0;
      C2 := Lut[Base + SX + SY + SZ + K] - Lut[Base + SX + SZ + K];
      C3 := Lut[Base + SX + SZ + K] - Lut[Base + SX + K];
    end
    else if (Fz >= Fx) and (Fx >= Fy) then
    begin
      C1 := Lut[Base + SX + SZ + K] - Lut[Base + SZ + K];
      C2 := Lut[Base + SX + SY + SZ + K] - Lut[Base + SX + SZ + K];
      C3 := Lut[Base + SZ + K] - C0;
    end
    else if (Fy >= Fx) and (Fx >= Fz) then
    begin
      C1 := Lut[Base + SX + SY + K] - Lut[Base + SY + K];
      C2 := Lut[Base + SY + K] - C0;
      C3 := Lut[Base + SX + SY + SZ + K] - Lut[Base + SX + SY + K];
    end
    else if (Fy >= Fz) and (Fz >= Fx) then
    begin
      C1 := Lut[Base + SX + SY + SZ + K] - Lut[Base + SY + SZ + K];
      C2 := Lut[Base + SY + K] - C0;
      C3 := Lut[Base + SY + SZ + K] - Lut[Base + SY + K];
    end
    else
    begin
      C1 := Lut[Base + SX + SY + SZ + K] - Lut[Base + SY + SZ + K];
      C2 := Lut[Base + SY + SZ + K] - Lut[Base + SZ + K];
      C3 := Lut[Base + SZ + K] - C0;
    end;
    R[K] := C0 + C1 * Fx + C2 * Fy + C3 * Fz;
  end;
  O0 := R[0]; O1 := R[1]; O2 := R[2];
end;

(* grid coordinate of a 16-bit value: cell index (clamped to N-2) and fraction *)
procedure GridCoord(V, N: Integer; out Idx: Integer; out Frac: Single); inline;
var
  T: Integer;
begin
  T := V * (N - 1);
  Idx := T div 65535;
  Frac := (T - Idx * 65535) * (1.0 / 65535);
  if Idx >= N - 1 then
  begin
    Idx := N - 2;
    Frac := 1;
  end;
end;

function F2B(V: Single): Byte; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 255
  else Result := Trunc(V * 255 + 0.5);
end;

function F2W(V: Single): Word; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 65535
  else Result := Trunc(V * 65535 + 0.5);
end;

procedure TIccTransform.DoBGRA8(Src, Dst: PByte; Count: Integer);
var
  I, N, SX, SY, SZ: Integer;
  S, D: PByteArr;
  R, G, B, LR, LG, LB: Single;
  IR, IG, IB: Integer;
  O0, O1, O2: Single;
  Idx: array[0..255] of Integer;
  Frc: array[0..255] of Single;
begin
  S := PByteArr(Src);
  D := PByteArr(Dst);
  case FKind of
    tkIdentity:
      if Src <> Dst then Move(Src^, Dst^, Count * 4);
    tkMatShaper:
      for I := 0 to Count - 1 do
      begin
        B := FIn8[2, S[I * 4]];
        G := FIn8[1, S[I * 4 + 1]];
        R := FIn8[0, S[I * 4 + 2]];
        LR := FMat[0] * R + FMat[1] * G + FMat[2] * B + FOffs[0];
        LG := FMat[3] * R + FMat[4] * G + FMat[5] * B + FOffs[1];
        LB := FMat[6] * R + FMat[7] * G + FMat[8] * B + FOffs[2];
        D[I * 4 + 3] := S[I * 4 + 3];
        D[I * 4 + 2] := OutLookup8(FOut8C[0], FOut8F[0], LR);
        D[I * 4 + 1] := OutLookup8(FOut8C[1], FOut8F[1], LG);
        D[I * 4] := OutLookup8(FOut8C[2], FOut8F[2], LB);
      end;
    tkLut1:
      for I := 0 to Count - 1 do
      begin
        IG := S[I * 4 + 1];
        D[I * 4 + 3] := S[I * 4 + 3];
        D[I * 4 + 2] := FGray8[IG, 0];
        D[I * 4 + 1] := FGray8[IG, 1];
        D[I * 4] := FGray8[IG, 2];
      end;
    tkLut3:
      begin
        N := FGridN;
        for I := 0 to 255 do GridCoord(I * 257, N, Idx[I], Frc[I]);
        SZ := 3;
        SY := N * 3;
        SX := N * N * 3;
        for I := 0 to Count - 1 do
        begin
          IR := S[I * 4 + 2]; IG := S[I * 4 + 1]; IB := S[I * 4];
          Tetra3(FLut, Idx[IR] * SX + Idx[IG] * SY + Idx[IB] * SZ, SX, SY, SZ, Frc[IR], Frc[IG], Frc[IB],
            O0, O1, O2);
          D[I * 4 + 3] := S[I * 4 + 3];
          if FPostCurves then
          begin
            D[I * 4 + 2] := OutLookup8(FOut8C[0], FOut8F[0], O0);
            D[I * 4 + 1] := OutLookup8(FOut8C[1], FOut8F[1], O1);
            D[I * 4] := OutLookup8(FOut8C[2], FOut8F[2], O2);
          end
          else
          begin
            D[I * 4 + 2] := F2B(O0);
            D[I * 4 + 1] := F2B(O1);
            D[I * 4] := F2B(O2);
          end;
        end;
      end;
    tkFloat, tkLut4:
      IccFail('this transform does not take RGB input');
  end;
end;

procedure TIccTransform.DoRGB16(Src, Dst: PWord; Count, Channels: Integer; BGR: Boolean);
var
  I, N, SX, SY, SZ, CR, CB, P: Integer;
  S, D: PWordArr;
  R, G, B, LR, LG, LB: Single;
  IG, XR, XG, XB, T, F: Integer;
  FR, FG, FB, O0, O1, O2: Single;
begin
  S := PWordArr(Src);
  D := PWordArr(Dst);
  if BGR then begin CR := 2; CB := 0; end else begin CR := 0; CB := 2; end;
  case FKind of
    tkIdentity:
      if Src <> Dst then Move(Src^, Dst^, Count * Channels * 2);
    tkMatShaper:
      begin
        Ensure16;
        for I := 0 to Count - 1 do
        begin
          P := I * Channels;
          R := FIn16[0][S[P + CR]];
          G := FIn16[1][S[P + 1]];
          B := FIn16[2][S[P + CB]];
          LR := FMat[0] * R + FMat[1] * G + FMat[2] * B + FOffs[0];
          LG := FMat[3] * R + FMat[4] * G + FMat[5] * B + FOffs[1];
          LB := FMat[6] * R + FMat[7] * G + FMat[8] * B + FOffs[2];
          if Channels = 4 then D[P + 3] := S[P + 3];
          D[P + CR] := OutLookup16(FOut16C[0], FOut16F[0], LR);
          D[P + 1] := OutLookup16(FOut16C[1], FOut16F[1], LG);
          D[P + CB] := OutLookup16(FOut16C[2], FOut16F[2], LB);
        end;
      end;
    tkLut1:
      for I := 0 to Count - 1 do
      begin
        P := I * Channels;
        T := S[P + 1] * 4096;
        IG := T div 65535;
        F := T mod 65535;
        if IG >= 4096 then begin IG := 4095; F := 65535; end;
        if Channels = 4 then D[P + 3] := S[P + 3];
        D[P + CR] := FGray16[IG * 3] + (Int64(FGray16[IG * 3 + 3] - FGray16[IG * 3]) * F + 32767) div 65535;
        D[P + 1] := FGray16[IG * 3 + 1] + (Int64(FGray16[IG * 3 + 4] - FGray16[IG * 3 + 1]) * F + 32767) div 65535;
        D[P + CB] := FGray16[IG * 3 + 2] + (Int64(FGray16[IG * 3 + 5] - FGray16[IG * 3 + 2]) * F + 32767) div 65535;
      end;
    tkLut3:
      begin
        N := FGridN;
        SZ := 3;
        SY := N * 3;
        SX := N * N * 3;
        for I := 0 to Count - 1 do
        begin
          P := I * Channels;
          GridCoord(S[P + CR], N, XR, FR);
          GridCoord(S[P + 1], N, XG, FG);
          GridCoord(S[P + CB], N, XB, FB);
          Tetra3(FLut, XR * SX + XG * SY + XB * SZ, SX, SY, SZ, FR, FG, FB, O0, O1, O2);
          if Channels = 4 then D[P + 3] := S[P + 3];
          if FPostCurves then
          begin
            D[P + CR] := OutLookup16(FOut16C[0], FOut16F[0], O0);
            D[P + 1] := OutLookup16(FOut16C[1], FOut16F[1], O1);
            D[P + CB] := OutLookup16(FOut16C[2], FOut16F[2], O2);
          end
          else
          begin
            D[P + CR] := F2W(O0);
            D[P + 1] := F2W(O1);
            D[P + CB] := F2W(O2);
          end;
        end;
      end;
    tkFloat, tkLut4:
      IccFail('this transform does not take RGB input');
  end;
end;

procedure TIccTransform.DoCMYK8(Src, Dst: PByte; Count: Integer; Inverted: Boolean);
var
  I, N, S1, S2, S3, S0, K, Base: Integer;
  S, D: PByteArr;
  C, M, Y, Kk: Integer;
  XC, XM, XY, XK: Integer;
  FC, FM, FY, FK: Single;
  A0, A1, A2, B0, B1, B2: Single;
  Idx: array[0..255] of Integer;
  Frc: array[0..255] of Single;
begin
  if FKind <> tkLut4 then IccFail('this transform does not take CMYK input');
  S := PByteArr(Src);
  D := PByteArr(Dst);
  N := FGridN;
  for I := 0 to 255 do GridCoord(I * 257, N, Idx[I], Frc[I]);
  S3 := 3;
  S2 := N * 3;
  S1 := N * N * 3;
  S0 := N * N * N * 3;
  for I := 0 to Count - 1 do
  begin
    C := S[I * 4]; M := S[I * 4 + 1]; Y := S[I * 4 + 2]; Kk := S[I * 4 + 3];
    if Inverted then
    begin
      C := 255 - C; M := 255 - M; Y := 255 - Y; Kk := 255 - Kk;
    end;
    XC := Idx[C]; FC := Frc[C];
    XM := Idx[M]; FM := Frc[M];
    XY := Idx[Y]; FY := Frc[Y];
    XK := Idx[Kk]; FK := Frc[Kk];
    Base := XC * S0 + XM * S1 + XY * S2 + XK * S3;
    Tetra3(FLut, Base, S1, S2, S3, FM, FY, FK, A0, A1, A2);
    if FC > 0 then
    begin
      Tetra3(FLut, Base + S0, S1, S2, S3, FM, FY, FK, B0, B1, B2);
      A0 := A0 + (B0 - A0) * FC;
      A1 := A1 + (B1 - A1) * FC;
      A2 := A2 + (B2 - A2) * FC;
    end;
    K := I * 4;
    D[K + 3] := 255;
    if FPostCurves then
    begin
      D[K + 2] := OutLookup8(FOut8C[0], FOut8F[0], A0);
      D[K + 1] := OutLookup8(FOut8C[1], FOut8F[1], A1);
      D[K] := OutLookup8(FOut8C[2], FOut8F[2], A2);
    end
    else
    begin
      D[K + 2] := F2B(A0);
      D[K + 1] := F2B(A1);
      D[K] := F2B(A2);
    end;
  end;
end;

(* ---------- threading ---------- *)

type
  TIccJobKind = (jkBGRA8, jkRGB16, jkCMYK8);
  TIccWorker = class(TThread)
  public
    Xf: TIccTransform;
    JobKind: TIccJobKind;
    Src, Dst: PByte;
    Count, Channels: Integer;
    BGR, Inverted: Boolean;
    Err: string;
  protected
    procedure Execute; override;
  end;

procedure TIccWorker.Execute;
begin
  try
    case JobKind of
      jkBGRA8: Xf.DoBGRA8(Src, Dst, Count);
      jkRGB16: Xf.DoRGB16(PWord(Src), PWord(Dst), Count, Channels, BGR);
      jkCMYK8: Xf.DoCMYK8(Src, Dst, Count, Inverted);
    end;
  except
    on E: Exception do Err := E.Message;
  end;
end;

procedure RunJob(Xf: TIccTransform; Kind: TIccJobKind; Src, Dst: PByte; Count, Channels: Integer;
  BGR, Inverted: Boolean; SrcPix, DstPix: Integer);
var
  NT, I, Chunk, Start, N: Integer;
  W: array of TIccWorker;
  Err: string;
begin
  NT := IccThreads;
  if NT > 16 then NT := 16;
  if (NT <= 1) or (Count < 262144) then
  begin
    case Kind of
      jkBGRA8: Xf.DoBGRA8(Src, Dst, Count);
      jkRGB16: Xf.DoRGB16(PWord(Src), PWord(Dst), Count, Channels, BGR);
      jkCMYK8: Xf.DoCMYK8(Src, Dst, Count, Inverted);
    end;
    Exit;
  end;
  if Kind = jkRGB16 then Xf.Ensure16; (* shared tables, built once *)
  SetLength(W, NT);
  for I := 0 to NT - 1 do W[I] := nil;
  Chunk := (Count + NT - 1) div NT;
  Err := '';
  try
    for I := 0 to NT - 1 do
    begin
      Start := I * Chunk;
      N := Min(Chunk, Count - Start);
      if N <= 0 then Continue;
      W[I] := TIccWorker.Create(True);
      W[I].FreeOnTerminate := False;
      W[I].Xf := Xf;
      W[I].JobKind := Kind;
      W[I].Src := Src + Int64(Start) * SrcPix;
      W[I].Dst := Dst + Int64(Start) * DstPix;
      W[I].Count := N;
      W[I].Channels := Channels;
      W[I].BGR := BGR;
      W[I].Inverted := Inverted;
      W[I].Start;
    end;
  finally
    for I := 0 to NT - 1 do
      if W[I] <> nil then
      begin
        W[I].WaitFor;
        if (Err = '') and (W[I].Err <> '') then Err := W[I].Err;
        W[I].Free;
      end;
  end;
  if Err <> '' then raise EIcc.Create(Err);
end;

procedure TIccTransform.TransformBGRA8(Src, Dst: Pointer; Count: Integer);
begin
  if Count <= 0 then Exit;
  if FKind in [tkLut4, tkFloat] then IccFail('this transform does not take RGB input');
  Ensure8;
  RunJob(Self, jkBGRA8, PByte(Src), PByte(Dst), Count, 4, False, False, 4, 4);
end;

procedure TIccTransform.TransformRGB16(Src, Dst: PWord; Count, Channels: Integer; BGR: Boolean);
begin
  if Count <= 0 then Exit;
  if (Channels <> 3) and (Channels <> 4) then IccFail('16-bit buffers need 3 or 4 channels');
  if FKind in [tkLut4, tkFloat] then IccFail('this transform does not take RGB input');
  Ensure16;
  RunJob(Self, jkRGB16, PByte(Src), PByte(Dst), Count, Channels, BGR, False, Channels * 2, Channels * 2);
end;

procedure TIccTransform.TransformCMYK8(Src: PByte; Dst: Pointer; Count: Integer; Inverted: Boolean);
begin
  if Count <= 0 then Exit;
  Ensure8;
  RunJob(Self, jkCMYK8, Src, PByte(Dst), Count, 4, False, Inverted, 4, 4);
end;

procedure TIccTransform.TransformRaster(R: TRaster);
begin
  if (R = nil) or (R.Width * R.Height = 0) or (FKind = tkIdentity) then Exit;
  TransformBGRA8(@R.Data[0], @R.Data[0], R.Width * R.Height);
end;

(* ====================================================================== *)
(* writing                                                                *)
(* ====================================================================== *)

type
  TOutBuf = record
    B: TBytes;
    Len: Integer;
  end;

procedure OPut8(var O: TOutBuf; V: Byte);
begin
  if O.Len >= Length(O.B) then SetLength(O.B, Length(O.B) * 2 + 256);
  O.B[O.Len] := V;
  Inc(O.Len);
end;

procedure OPut16(var O: TOutBuf; V: Cardinal);
begin
  OPut8(O, (V shr 8) and $FF);
  OPut8(O, V and $FF);
end;

procedure OPut32(var O: TOutBuf; V: Cardinal);
begin
  OPut16(O, V shr 16);
  OPut16(O, V and $FFFF);
end;

procedure OPutS15(var O: TOutBuf; V: Double);
begin
  OPut32(O, Cardinal(Integer(Round(V * 65536))));
end;

procedure OPutSig(var O: TOutBuf; const S: AnsiString);
var
  I: Integer;
begin
  for I := 1 to 4 do OPut8(O, Ord(S[I]));
end;

procedure OAlign(var O: TOutBuf);
begin
  while O.Len mod 4 <> 0 do OPut8(O, 0);
end;

procedure SetBE32(var B: TBytes; P: Integer; V: Cardinal);
begin
  B[P] := V shr 24; B[P + 1] := (V shr 16) and $FF; B[P + 2] := (V shr 8) and $FF; B[P + 3] := V and $FF;
end;

function IccMakeRGBProfile(const Desc: string; Rx, Ry, Gx, Gy, Bx, By, Wx, Wy: Double;
  const Curve: TIccCurve; TableSize: Integer): TBytes;
const
  NTags = 9;
var
  O: TOutBuf;
  M: TIccMat3;
  W: TIccVec3;
  TagOfs: array[0..NTags - 1] of Integer;
  TagLen: array[0..NTags - 1] of Integer;
  Sigs: array[0..NTags - 1] of AnsiString;
  I, J, Start, N: Integer;
  A: AnsiString;
  Cpr: AnsiString;

  procedure BeginTag(Idx: Integer);
  begin
    OAlign(O);
    TagOfs[Idx] := O.Len;
  end;

  procedure EndTag(Idx: Integer);
  begin
    TagLen[Idx] := O.Len - TagOfs[Idx];
  end;

  procedure XYZTag(Idx: Integer; X, Y, Z: Double);
  begin
    BeginTag(Idx);
    OPutSig(O, 'XYZ ');
    OPut32(O, 0);
    OPutS15(O, X); OPutS15(O, Y); OPutS15(O, Z);
    EndTag(Idx);
  end;

begin
  M := IccPrimariesToD50(Rx, Ry, Gx, Gy, Bx, By, Wx, Wy);
  W := XyToXYZ(Wx, Wy);
  Sigs[0] := 'desc'; Sigs[1] := 'cprt'; Sigs[2] := 'wtpt'; Sigs[3] := 'rXYZ'; Sigs[4] := 'gXYZ';
  Sigs[5] := 'bXYZ'; Sigs[6] := 'rTRC'; Sigs[7] := 'gTRC'; Sigs[8] := 'bTRC';
  O.B := nil;
  O.Len := 0;
  SetLength(O.B, 4096);
  for I := 0 to 127 do OPut8(O, 0);
  OPut32(O, NTags);
  for I := 0 to NTags * 12 - 1 do OPut8(O, 0);
  (* desc *)
  A := AnsiString(Desc);
  BeginTag(0);
  OPutSig(O, 'desc');
  OPut32(O, 0);
  OPut32(O, Length(A) + 1);
  for I := 1 to Length(A) do OPut8(O, Ord(A[I]));
  OPut8(O, 0);
  OPut32(O, 0); OPut32(O, 0);  (* unicode language, count *)
  OPut16(O, 0); OPut8(O, 0);   (* scriptcode code, count *)
  for I := 1 to 67 do OPut8(O, 0);
  EndTag(0);
  (* cprt *)
  Cpr := 'No copyright, use freely';
  BeginTag(1);
  OPutSig(O, 'text');
  OPut32(O, 0);
  for I := 1 to Length(Cpr) do OPut8(O, Ord(Cpr[I]));
  OPut8(O, 0);
  EndTag(1);
  XYZTag(2, W[0], W[1], W[2]);
  XYZTag(3, M[0][0], M[1][0], M[2][0]);
  XYZTag(4, M[0][1], M[1][1], M[2][1]);
  XYZTag(5, M[0][2], M[1][2], M[2][2]);
  (* one TRC shared by r/g/b *)
  BeginTag(6);
  OPutSig(O, 'curv');
  OPut32(O, 0);
  case Curve.Kind of
    ckIdentity: OPut32(O, 0);
    ckGamma:
      begin
        OPut32(O, 1);
        OPut16(O, Round(Curve.Gamma * 256));
      end;
    ckTable:
      begin
        OPut32(O, Length(Curve.Table));
        for I := 0 to High(Curve.Table) do OPut16(O, Round(Clamp01(Curve.Table[I]) * 65535));
      end;
  else
    begin
      N := Max(TableSize, 2);
      OPut32(O, N);
      for I := 0 to N - 1 do OPut16(O, Round(Clamp01(IccEvalCurve(Curve, I / (N - 1))) * 65535));
    end;
  end;
  EndTag(6);
  TagOfs[7] := TagOfs[6]; TagLen[7] := TagLen[6];
  TagOfs[8] := TagOfs[6]; TagLen[8] := TagLen[6];
  OAlign(O);
  SetLength(O.B, O.Len);
  Result := O.B;
  (* tag table *)
  for I := 0 to NTags - 1 do
  begin
    Start := 132 + I * 12;
    for J := 1 to 4 do Result[Start + J - 1] := Ord(Sigs[I][J]);
    SetBE32(Result, Start + 4, TagOfs[I]);
    SetBE32(Result, Start + 8, TagLen[I]);
  end;
  (* header *)
  SetBE32(Result, 0, Length(Result));
  SetBE32(Result, 8, $02100000);
  SetBE32(Result, 12, IccSigMntr);
  SetBE32(Result, 16, IccSigRGB);
  SetBE32(Result, 20, IccSigXYZ);
  Result[24] := 2026 shr 8; Result[25] := 2026 and $FF; Result[27] := 1; Result[29] := 1;
  Result[36] := Ord('a'); Result[37] := Ord('c'); Result[38] := Ord('s'); Result[39] := Ord('p');
  SetBE32(Result, 68, $0000F6D6);
  SetBE32(Result, 72, $00010000);
  SetBE32(Result, 76, $0000D32D);
end;

const
  BuiltinNames: array[TIccBuiltin] of string = ('sRGB', 'Display P3',
    'Compatible with Adobe RGB (1998)', 'ROMM RGB (ProPhoto-compatible)', 'Rec. 2020', 'Linear sRGB');

var
  BuiltinCache: array[TIccBuiltin] of TBytes;

function IccBuiltinName(B: TIccBuiltin): string;
begin
  Result := BuiltinNames[B];
end;

function IccBuiltinProfile(B: TIccBuiltin): TBytes;
var
  R: TBytes;
begin
  if Length(BuiltinCache[B]) = 0 then
  begin
    case B of
      ibSRGB: R := IccMakeRGBProfile(BuiltinNames[B], 0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290, IccCurveSRGB);
      ibDisplayP3: R := IccMakeRGBProfile(BuiltinNames[B], 0.680, 0.320, 0.265, 0.690, 0.150, 0.060, 0.3127, 0.3290, IccCurveSRGB);
      ibAdobeRGB: R := IccMakeRGBProfile(BuiltinNames[B], 0.64, 0.33, 0.21, 0.71, 0.15, 0.06, 0.3127, 0.3290, IccCurveGamma(563 / 256));
      ibProPhoto: R := IccMakeRGBProfile(BuiltinNames[B], 0.7347, 0.2653, 0.1596, 0.8404, 0.0366, 0.0001, 0.3457, 0.3585, IccCurveGamma(461 / 256));
      ibRec2020: R := IccMakeRGBProfile(BuiltinNames[B], 0.708, 0.292, 0.170, 0.797, 0.131, 0.046, 0.3127, 0.3290, IccCurveRec709);
    else
      R := IccMakeRGBProfile(BuiltinNames[B], 0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290, IccCurveIdentity);
    end;
    BuiltinCache[B] := R;
  end;
  Result := Copy(BuiltinCache[B], 0, Length(BuiltinCache[B]));
end;

function PqToRelative(E: Double): Double;
const
  M1 = 2610.0 / 16384;
  M2 = 2523.0 / 4096 * 128;
  C1 = 3424.0 / 4096;
  C2 = 2413.0 / 4096 * 32;
  C3 = 2392.0 / 4096 * 32;
var
  P, Y: Double;
begin
  P := SafePow(E, 1 / M2);
  Y := SafePow(Max(P - C1, 0) / (C2 - C3 * P), 1 / M1); (* 0..1 of 10000 cd/m2 *)
  Result := Clamp01(Y * 10000 / 203);
end;

function HlgToRelative(E: Double): Double;
const
  A = 0.17883277;
  B = 0.28466892;
  C = 0.55991073;
var
  L: Double;
begin
  if E <= 0.5 then L := E * E / 3 else L := (Exp((E - C) / A) + B) / 12;
  Result := Clamp01(SafePow(L, 1.2) * 1000 / 203);
end;

function IccProfileFromCicp(Primaries, Transfer: Integer; out Icc: TBytes): Boolean;
var
  Rx, Ry, Gx, Gy, Bx, By, Wx, Wy: Double;
  Curve: TIccCurve;
  PName, TName: string;
  I, TableN: Integer;
begin
  Icc := nil;
  Result := False;
  Wx := 0.3127; Wy := 0.3290;
  case Primaries of
    1, 2: begin Rx := 0.64; Ry := 0.33; Gx := 0.30; Gy := 0.60; Bx := 0.15; By := 0.06; PName := 'BT.709'; end;
    4: begin Rx := 0.67; Ry := 0.33; Gx := 0.21; Gy := 0.71; Bx := 0.14; By := 0.08; Wx := 0.310; Wy := 0.316; PName := 'BT.470M'; end;
    5: begin Rx := 0.64; Ry := 0.33; Gx := 0.29; Gy := 0.60; Bx := 0.15; By := 0.06; PName := 'BT.601-625'; end;
    6, 7: begin Rx := 0.630; Ry := 0.340; Gx := 0.310; Gy := 0.595; Bx := 0.155; By := 0.070; PName := 'BT.601-525'; end;
    8: begin Rx := 0.681; Ry := 0.319; Gx := 0.243; Gy := 0.692; Bx := 0.145; By := 0.049; Wx := 0.310; Wy := 0.316; PName := 'Film'; end;
    9: begin Rx := 0.708; Ry := 0.292; Gx := 0.170; Gy := 0.797; Bx := 0.131; By := 0.046; PName := 'BT.2020'; end;
    11: begin Rx := 0.680; Ry := 0.320; Gx := 0.265; Gy := 0.690; Bx := 0.150; By := 0.060; Wx := 0.314; Wy := 0.351; PName := 'DCI-P3'; end;
    12: begin Rx := 0.680; Ry := 0.320; Gx := 0.265; Gy := 0.690; Bx := 0.150; By := 0.060; PName := 'Display P3'; end;
    22: begin Rx := 0.630; Ry := 0.340; Gx := 0.295; Gy := 0.605; Bx := 0.155; By := 0.077; PName := 'EBU 3213'; end;
  else
    Exit;
  end;
  TableN := 1024;
  case Transfer of
    1, 6, 7, 14, 15: begin Curve := IccCurveRec709; TName := 'BT.709'; end;
    4: begin Curve := IccCurveGamma(2.2); TName := 'gamma 2.2'; end;
    5: begin Curve := IccCurveGamma(2.8); TName := 'gamma 2.8'; end;
    8: begin Curve := IccCurveIdentity; TName := 'linear'; end;
    16, 18:
      begin
        Curve := IccCurveIdentity;
        Curve.Kind := ckTable;
        TableN := 4096;
        SetLength(Curve.Table, TableN);
        for I := 0 to TableN - 1 do
          if Transfer = 16 then Curve.Table[I] := PqToRelative(I / (TableN - 1))
          else Curve.Table[I] := HlgToRelative(I / (TableN - 1));
        if Transfer = 16 then TName := 'PQ, clipped' else TName := 'HLG, clipped';
      end;
  else
    begin Curve := IccCurveSRGB; TName := 'sRGB'; end;
  end;
  if (Primaries in [1, 2]) and (Curve.Kind = ckParam) and (TName = 'sRGB') then Exit; (* plain sRGB *)
  Icc := IccMakeRGBProfile(PName + ' / ' + TName, Rx, Ry, Gx, Gy, Bx, By, Wx, Wy, Curve, TableN);
  Result := True;
end;

function IccProfileFromChrmGama(HasChrm: Boolean; const Chrm: array of Double;
  HasGama: Boolean; FileGamma: Double; out Icc: TBytes): Boolean;
var
  Curve: TIccCurve;
begin
  Icc := nil;
  Result := False;
  if HasGama and (FileGamma > 0.01) and (FileGamma < 10) then
  begin
    if (not HasChrm) and (Abs(FileGamma - 0.45455) < 0.0006) then Exit; (* usual sRGB tag *)
    Curve := IccCurveGamma(1 / FileGamma);
  end
  else
  begin
    if not HasChrm then Exit;
    Curve := IccCurveSRGB;
  end;
  try
    if HasChrm and (Length(Chrm) >= 8) then
      Icc := IccMakeRGBProfile('PNG cHRM/gAMA', Chrm[2], Chrm[3], Chrm[4], Chrm[5], Chrm[6], Chrm[7],
        Chrm[0], Chrm[1], Curve)
    else
      Icc := IccMakeRGBProfile('PNG gAMA', 0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290, Curve);
    Result := not IccIsSRGB(Icc);
    if not Result then Icc := nil;
  except
    Icc := nil;
    Result := False;
  end;
end;

(* ====================================================================== *)
(* helpers and cache                                                      *)
(* ====================================================================== *)

function IccColorSpaceOf(const B: TBytes): Cardinal;
begin
  if IccIsValid(B) then Result := BE32(B, 16) else Result := 0;
end;

function IccDescription(const B: TBytes): string;
var
  P: TIccProfile;
begin
  Result := '';
  P := TIccProfile.FromBytes(B);
  if P <> nil then
  try
    Result := P.Description;
  finally
    P.Free;
  end;
end;

var
  SRGBCacheKey: TBytes;
  SRGBCacheVal: Boolean;
  CacheLock: TMultiReadExclusiveWriteSynchronizer;

function IccIsSRGB(const B: TBytes): Boolean;
var
  P: TIccProfile;
  Hit: Boolean;
begin
  if Length(B) = 0 then Exit(True);
  CacheLock.BeginWrite;
  try
    Hit := (Length(SRGBCacheKey) = Length(B)) and CompareMem(@SRGBCacheKey[0], @B[0], Length(B));
    Result := SRGBCacheVal;
  finally
    CacheLock.EndWrite;
  end;
  if Hit then Exit;
  P := TIccProfile.FromBytes(B);
  try
    Result := (P <> nil) and P.IsSRGB;
  finally
    P.Free;
  end;
  CacheLock.BeginWrite;
  try
    SRGBCacheKey := Copy(B, 0, Length(B));
    SRGBCacheVal := Result;
  finally
    CacheLock.EndWrite;
  end;
end;

function IccSameProfile(const A, B: TBytes): Boolean;
begin
  if (Length(A) = Length(B)) and ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A))) then
    Exit(True);
  Result := IccIsSRGB(A) and IccIsSRGB(B);
end;

type
  TCacheEntry = record
    Src, Dst: TBytes;
    Intent: TIccIntent;
    BPC: Boolean;
    Xf: TIccTransform;
  end;

var
  Cache: array[0..7] of TCacheEntry;
  CacheNext: Integer;

function BytesEq(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

function IccCachedTransform(const SrcIcc, DstIcc: TBytes; Intent: TIccIntent; BPC: Boolean): TIccTransform;
var
  I: Integer;
  S, D: TIccProfile;
  SB, DB: TBytes;
begin
  Result := nil;
  CacheLock.BeginWrite;
  try
    for I := 0 to High(Cache) do
      if (Cache[I].Xf <> nil) and (Cache[I].Intent = Intent) and (Cache[I].BPC = BPC) and
        BytesEq(Cache[I].Src, SrcIcc) and BytesEq(Cache[I].Dst, DstIcc) then
        Exit(Cache[I].Xf);
  finally
    CacheLock.EndWrite;
  end;
  SB := SrcIcc;
  DB := DstIcc;
  if Length(SB) = 0 then SB := IccBuiltinProfile(ibSRGB);
  if Length(DB) = 0 then DB := IccBuiltinProfile(ibSRGB);
  S := TIccProfile.FromBytes(SB);
  D := TIccProfile.FromBytes(DB);
  try
    if (S = nil) or (D = nil) then Exit;
    try
      Result := TIccTransform.Create(S, D, Intent, BPC);
    except
      Result := nil;
      Exit;
    end;
  finally
    S.Free;
    D.Free;
  end;
  CacheLock.BeginWrite;
  try
    I := CacheNext;
    CacheNext := (CacheNext + 1) mod Length(Cache);
    (* entries are kept alive until overwritten 8 transforms later *)
    FreeAndNil(Cache[I].Xf);
    Cache[I].Src := Copy(SrcIcc, 0, Length(SrcIcc));
    Cache[I].Dst := Copy(DstIcc, 0, Length(DstIcc));
    Cache[I].Intent := Intent;
    Cache[I].BPC := BPC;
    Cache[I].Xf := Result;
  finally
    CacheLock.EndWrite;
  end;
end;

procedure IccClearCache;
var
  I: Integer;
begin
  CacheLock.BeginWrite;
  try
    for I := 0 to High(Cache) do
    begin
      FreeAndNil(Cache[I].Xf);
      Cache[I].Src := nil;
      Cache[I].Dst := nil;
    end;
  finally
    CacheLock.EndWrite;
  end;
end;

function IccConvertRaster(R: TRaster; const SrcIcc, DstIcc: TBytes; Intent: TIccIntent; BPC: Boolean): Boolean;
var
  X: TIccTransform;
begin
  Result := False;
  if (R = nil) or (R.Width * R.Height = 0) then Exit;
  if BytesEq(SrcIcc, DstIcc) then Exit;
  X := IccCachedTransform(SrcIcc, DstIcc, Intent, BPC);
  if X = nil then IccFail('cannot build a transform between these profiles');
  if X.Kind = tkIdentity then Exit;
  if X.InputChannels = 4 then IccFail('a CMYK profile cannot be applied to RGB pixels');
  X.TransformRaster(R);
  Result := True;
end;

initialization
  CacheLock := TMultiReadExclusiveWriteSynchronizer.Create;

finalization
  IccClearCache;
  CacheLock.Free;

end.
