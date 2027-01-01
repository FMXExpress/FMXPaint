unit ImgPdfJpx;

(*
  FMXPaint - pdf17: JPEG 2000 decoding (ITU-T T.800 / ISO 15444-1) for
  PDF's JPXDecode filter, in pure Pascal.

  - JP2 files (the box structure: jp2h, colr, pclr / cmap palettes,
    jp2c) and raw codestreams;
  - the codestream: SIZ, COD, COC, QCD, QCC, SOT / SOD tile-parts, TLM /
    PLM / PLT / COM / CRG skipped; any number of tiles and components,
    component subsampling (XRsiz / YRsiz, the samples repeated to the
    image grid);
  - tier 2: the five progression orders (LRCP, RLCP, RPCL, PCRL, CPRL),
    precincts, tag trees, SOP / EPH markers, quality layers;
  - tier 1: the MQ decoder, the three coding passes of Annex D with the
    context labels of Table D.1, reset of the probabilities, the
    segmentation symbol, vertically causal contexts, termination on each
    pass and selective arithmetic coding bypass (raw passes);
  - dequantisation (reversible, scalar derived and expounded), the 5-3
    and 9-7 inverse wavelet transforms (Annex F), the reversible and
    irreversible component transforms (Annex G);
  Output: 8-bit samples (higher precisions shifted down, lower ones
  scaled up), component after component for each pixel, as a PDF image's
  samples; the caller applies the PDF colour space.
  Not done: POC progression changes, packed packet headers (PPM / PPT),
  regions of interest (RGN) and Part 2 extensions; such files raise
  EJpx.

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
  SysUtils, Classes, Math, Contnrs;

type
  EJpx = class(Exception);

  TJpxImage = class
  public
    Width, Height: Integer;
    NComp: Integer;             (* components in Data (after a palette) *)
    Data: TBytes;               (* Width x Height x NComp bytes *)
    ColorSpace: Integer;        (* the colr box's enumerated space: 16 sRGB,
                                   17 grey, 18 sYCC, 12 CMYK, 0 unknown *)
    HasPalette: Boolean;
    (* pdf18: from a JP2 cdef box: the opacity channel in Data (-1 none),
       whether the colour is premultiplied by it *)
    AlphaChannel: Integer;
    AlphaPremultiplied: Boolean;
  end;

(* decodes a JP2 file or a raw codestream; raises EJpx *)
function JpxDecode(const Data: TBytes): TJpxImage;
(* the same; ApplyPalette = False keeps a JP2 palette's indices, ScaleLow
   = False keeps samples of fewer than 8 bits as they are (indices of an
   Indexed colour space) *)
function JpxDecodeEx(const Data: TBytes; ApplyPalette, ScaleLow: Boolean): TJpxImage;

implementation

type
  TIntArray = array of Integer;
  TSingleArray = array of Single;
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
  (* ---- the MQ decoder (Annex C) ---- *)
  TJpxMQ = class
  private
    FData: TBytes;
    FBp, FEnd: Integer;
    FCHigh, FCLow, FCt, FA: Integer;
    function ByteAt(I: Integer): Integer;
    procedure ByteIn;
  public
    constructor Create(const Data: TBytes; S, E: Integer);
    function ReadBit(var Cx: array of Byte; Pos: Integer): Integer;
  end;

  (* ---- raw (bypass) bits ---- *)
  TJpxRaw = record
    Data: TBytes;
    Pos, Last: Integer;
    C: Integer;
    Ct: Integer;
  end;

  TJpxCodingStyle = record
    Valid: Boolean;
    CustomPrecincts, Sop, Eph: Boolean;
    Progression, Layers, MCT: Integer;
    Levels, Xcb, Ycb: Integer;
    Bypass, ResetCx, TermAll, VCausal, PredTerm, SegSym: Boolean;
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
    procedure ReadPoc(P, Len: Integer; var Pocs: TJpxPocArray; var NPoc: Integer);
    procedure JoinSegs(var Segs: TJpxSegArray; N: Integer; var Buf: TBytes; var Len: Integer);
    procedure ParseCodestream(S, E: Integer);
    procedure ReadCod(P, Len: Integer; var C: TJpxCodingStyle; IsCoc: Boolean);
    procedure ReadQuant(P, Len: Integer; var Q: TJpxQuant);
    procedure BuildTile(T: TJpxTile);
    procedure BuildPackets(T: TJpxTile);
    procedure ParsePackets(T: TJpxTile);
    function DecodeComponent(T: TJpxTile; C: Integer; out W, H: Integer): TSingleArray;
    procedure DecodeBlock(const Src: TBytes; Cb: TJpxCb; Kind: Integer; const Cod: TJpxCodingStyle; Mb: Integer;
      var Mag: TIntArray; var Sign, Bits: TByteArr; BW, BH: Integer);
  public
    Img: TJpxImage;
    ApplyPalette, ScaleLow: Boolean;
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
  if Cod.TermAll then Result := True
  else if Cod.Bypass then
    (* the first ten passes are one MQ segment; then each pair of raw
       passes (significance, refinement) and each cleanup pass *)
    Result := (P = 9) or ((P > 9) and ((P mod 3 = 0) or (P mod 3 = 2)))
  else
    Result := False;
end;

{ TJpxMQ }

constructor TJpxMQ.Create(const Data: TBytes; S, E: Integer);
begin
  inherited Create;
  FData := Data;
  if E > Length(Data) then E := Length(Data);
  FBp := S;
  FEnd := E;
  FCHigh := ByteAt(S);
  if FCHigh < 0 then FCHigh := $FF;   (* pdf18: past the end, as 0xFF (C.3.5) *)
  FCLow := 0;
  ByteIn;
  FCHigh := ((FCHigh shl 7) and $FFFF) or ((FCLow shr 9) and $7F);
  FCLow := (FCLow shl 7) and $FFFF;
  Dec(FCt, 7);
  FA := $8000;
end;

function TJpxMQ.ByteAt(I: Integer): Integer;
begin
  if (I >= 0) and (I < FEnd) then Result := FData[I] else Result := -1;
end;

procedure TJpxMQ.ByteIn;
var
  B1: Integer;
begin
  if ByteAt(FBp) = $FF then
  begin
    B1 := ByteAt(FBp + 1);
    if (B1 > $8F) or (B1 < 0) then
    begin
      Inc(FCLow, $FF00);
      FCt := 8;
    end
    else
    begin
      Inc(FBp);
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

function TJpxMQ.ReadBit(var Cx: array of Byte; Pos: Integer): Integer;
var
  Idx, Mps, Qe, A, D: Integer;
begin
  Idx := Cx[Pos] shr 1;
  Mps := Cx[Pos] and 1;
  if Idx > 46 then Idx := 46;
  Qe := JpxQe[Idx].Qe;
  A := FA - Qe;
  if FCHigh < Qe then
  begin
    if A < Qe then
    begin
      A := Qe;
      D := Mps;
      Idx := JpxQe[Idx].NMps;
    end
    else
    begin
      A := Qe;
      D := 1 xor Mps;
      if JpxQe[Idx].Sw = 1 then Mps := D;
      Idx := JpxQe[Idx].NLps;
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
      if JpxQe[Idx].Sw = 1 then Mps := D;
      Idx := JpxQe[Idx].NLps;
    end
    else
    begin
      D := Mps;
      Idx := JpxQe[Idx].NMps;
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
  Cx[Pos] := (Idx shl 1) or Mps;
  Result := D;
end;

(* raw bits of a bypass pass (D.6): bit stuffing after $FF *)
procedure RawInit(var R: TJpxRaw; const Data: TBytes; S, E: Integer);
begin
  R.Data := Data;
  R.Pos := S;
  R.Last := E;
  R.C := 0;
  R.Ct := 0;
end;

function RawBit(var R: TJpxRaw): Integer;
var
  Prev: Integer;
begin
  if R.Ct = 0 then
  begin
    Prev := R.C;
    if R.Pos < R.Last then R.C := R.Data[R.Pos] else R.C := $FF;
    Inc(R.Pos);
    if Prev = $FF then R.Ct := 7 else R.Ct := 8;
    if Prev = $FF then R.C := R.C and $7F;
  end;
  Dec(R.Ct);
  Result := (R.C shr R.Ct) and 1;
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
    else
      begin
        if (Code and $FF00) <> $FF00 then JpxFail('invalid marker');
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

(* ---- tier 1: Annex D ---- *)

type
  TJpxBitModel = record
    W, H: Integer;
    Labels: PByteArray;
    Neigh, Flags: TByteArr;
    Cx: array[0..18] of Byte;
    VCausal: Boolean;
  end;

procedure BmResetCx(var M: TJpxBitModel);
var
  I: Integer;
begin
  for I := 0 to 18 do M.Cx[I] := 0;
  M.Cx[0] := 4 shl 1;
  M.Cx[UniformCx] := 46 shl 1;
  M.Cx[RunLengthCx] := 3 shl 1;
end;

(* the significance of (Row, Col) seen by its neighbours: diagonals $10,
   vertical $04, horizontal $01; $80 = itself. In the vertically causal
   mode a stripe's last row does not see the next stripe *)
procedure SetNeighbours(var M: TJpxBitModel; Row, Col, Idx: Integer);
var
  L, R: Boolean;
  I: Integer;
begin
  L := Col > 0;
  R := Col + 1 < M.W;
  if (Row > 0) and not (M.VCausal and ((Row and 3) = 0)) then
  begin
    I := Idx - M.W;
    if L then Inc(M.Neigh[I - 1], $10);
    if R then Inc(M.Neigh[I + 1], $10);
    Inc(M.Neigh[I], $04);
  end;
  if Row + 1 < M.H then
  begin
    I := Idx + M.W;
    if L then Inc(M.Neigh[I - 1], $10);
    if R then Inc(M.Neigh[I + 1], $10);
    Inc(M.Neigh[I], $04);
  end;
  if L then Inc(M.Neigh[Idx - 1], $01);
  if R then Inc(M.Neigh[Idx + 1], $01);
  M.Neigh[Idx] := M.Neigh[Idx] or $80;
end;

(* the sign context of D.3.2 (Tables D.2 / D.3) *)
function SignContext(var M: TJpxBitModel; const Mag: TIntArray; const Sign: TByteArr; Row, Col, Idx: Integer;
  out Xor_: Integer): Integer;
var
  HC, VC, C: Integer;
  S0, S1: Boolean;
begin
  S0 := (Col > 0) and (Mag[Idx - 1] <> 0);
  S1 := (Col + 1 < M.W) and (Mag[Idx + 1] <> 0);
  if S1 then
  begin
    if S0 then C := 1 - Sign[Idx + 1] - Sign[Idx - 1]
    else C := 1 - Sign[Idx + 1] - Sign[Idx + 1];
  end
  else if S0 then C := 1 - Sign[Idx - 1] - Sign[Idx - 1]
  else C := 0;
  HC := 3 * C;
  S0 := (Row > 0) and (Mag[Idx - M.W] <> 0);
  S1 := (Row + 1 < M.H) and (Mag[Idx + M.W] <> 0) and not (M.VCausal and ((Row and 3) = 3));
  if S1 then
  begin
    if S0 then VC := 1 - Sign[Idx + M.W] - Sign[Idx - M.W]
    else VC := 1 - Sign[Idx + M.W] - Sign[Idx + M.W];
  end
  else if S0 then VC := 1 - Sign[Idx - M.W] - Sign[Idx - M.W]
  else VC := 0;
  C := VC + HC;
  if C >= 0 then
  begin
    Result := 9 + C;
    Xor_ := 0;
  end
  else
  begin
    Result := 9 - C;
    Xor_ := 1;
  end;
end;

procedure TJpxDecoder.DecodeBlock(const Src: TBytes; Cb: TJpxCb; Kind: Integer; const Cod: TJpxCodingStyle; Mb: Integer;
  var Mag: TIntArray; var Sign, Bits: TByteArr; BW, BH: Integer);
var
  M: TJpxBitModel;
  Total, I, J, K, Pass, PassType, NPass, Seg, SegStart, SegEnd, Idx, I0, I1, Row, Col,
    Ctx, D, INext: Integer;
  Enc: TBytes;
  Dec: TJpxMQ;
  Raw: TJpxRaw;
  UseRaw, AllEmpty: Boolean;
  SegLen: TIntArray;
  NSeg: Integer;
  function Bit(Cx: Integer): Integer;
  begin
    if UseRaw then Bit := RawBit(Raw) else Bit := Dec.ReadBit(M.Cx, Cx);
  end;
  function DecSign(R, C, Ix: Integer): Integer;
  var
    X: Integer;
  begin
    if UseRaw then
    begin
      DecSign := RawBit(Raw);
      Exit;
    end;
    K := SignContext(M, Mag, Sign, R, C, Ix, X);
    DecSign := Dec.ReadBit(M.Cx, K) xor X;
  end;
  procedure OpenSegment(P: Integer);
  begin
    FreeAndNil(Dec);
    if Seg < NSeg then
    begin
      SegStart := SegLen[Seg];
      SegEnd := SegLen[Seg + 1];
    end
    else
    begin
      SegStart := Length(Enc);
      SegEnd := Length(Enc);
    end;
    UseRaw := Cod.Bypass and (P >= 10) and (P mod 3 <> 0);
    if UseRaw then RawInit(Raw, Enc, SegStart, SegEnd)
    else Dec := TJpxMQ.Create(Enc, SegStart, SegEnd);
  end;
begin
  M.W := BW;
  M.H := BH;
  M.VCausal := Cod.VCausal;
  case Kind of
    BandHH: M.Labels := @HHLabels[0];
    BandHL: M.Labels := @HLLabels[0];
  else
    M.Labels := @LLAndLHLabels[0];
  end;
  SetLength(M.Neigh, BW * BH);
  SetLength(M.Flags, BW * BH);
  BmResetCx(M);
  if Cb.ZeroBP <> 0 then
    for I := 0 to BW * BH - 1 do Bits[I] := Cb.ZeroBP;
  (* the data, and the codeword segments: chunks are concatenated; a
     segment closes after a chunk whose last pass ends one *)
  Total := 0;
  NPass := 0;
  for I := 0 to Cb.NChunks - 1 do
  begin
    Inc(Total, Cb.CEnd[I] - Cb.CStart[I]);
    Inc(NPass, Cb.CPasses[I]);
  end;
  SetLength(Enc, Total);
  SetLength(SegLen, Cb.NChunks + 2);
  NSeg := 0;
  SegLen[0] := 0;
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
      Inc(NSeg);
      SegLen[NSeg] := K;
    end;
  end;
  (* at most 3 (Mb - zero bit-planes) - 2 passes carry data (corrupt
     counts would overflow the magnitudes) *)
  if NPass > 3 * (Mb - Cb.ZeroBP) - 2 then NPass := 3 * (Mb - Cb.ZeroBP) - 2;
  if NPass <= 0 then Exit;
  Dec := nil;
  Seg := 0;
  try
    OpenSegment(0);
    PassType := 2;   (* the first pass is a cleanup pass *)
    for Pass := 0 to NPass - 1 do
    begin
      case PassType of
        0: (* significance propagation *)
          begin
            I0 := 0;
            while I0 < BH do
            begin
              for J := 0 to BW - 1 do
              begin
                Idx := I0 * BW + J;
                for I1 := 0 to 3 do
                begin
                  Row := I0 + I1;
                  if Row >= BH then Break;
                  M.Flags[Idx] := M.Flags[Idx] and not 1;
                  if (Mag[Idx] = 0) and (M.Neigh[Idx] <> 0) then
                  begin
                    if Bit(M.Labels^[M.Neigh[Idx]]) <> 0 then
                    begin
                      Sign[Idx] := DecSign(Row, J, Idx);
                      Mag[Idx] := 1;
                      SetNeighbours(M, Row, J, Idx);
                      M.Flags[Idx] := M.Flags[Idx] or 2;
                    end;
                    Inc(Bits[Idx]);
                    M.Flags[Idx] := M.Flags[Idx] or 1;
                  end;
                  Inc(Idx, BW);
                end;
              end;
              Inc(I0, 4);
            end;
          end;
        1: (* magnitude refinement *)
          begin
            I0 := 0;
            while I0 < BH do
            begin
              INext := Min(BH, I0 + 4);
              for J := 0 to BW - 1 do
              begin
                Idx := I0 * BW + J;
                for Row := I0 to INext - 1 do
                begin
                  if (Mag[Idx] <> 0) and ((M.Flags[Idx] and 1) = 0) then
                  begin
                    Ctx := 16;
                    if (M.Flags[Idx] and 2) <> 0 then
                    begin
                      M.Flags[Idx] := M.Flags[Idx] xor 2;
                      if (M.Neigh[Idx] and 127) = 0 then Ctx := 15 else Ctx := 14;
                    end;
                    D := Bit(Ctx);
                    Mag[Idx] := (Mag[Idx] shl 1) or D;
                    Inc(Bits[Idx]);
                    M.Flags[Idx] := M.Flags[Idx] or 1;
                  end;
                  Inc(Idx, BW);
                end;
              end;
              Inc(I0, 4);
            end;
          end;
      else (* cleanup *)
        begin
          I0 := 0;
          while I0 < BH do
          begin
            INext := Min(I0 + 4, BH);
            for J := 0 to BW - 1 do
            begin
              Idx := I0 * BW + J;
              AllEmpty := (I0 + 3 < BH) and (M.Flags[Idx] = 0) and (M.Flags[Idx + BW] = 0) and
                (M.Flags[Idx + 2 * BW] = 0) and (M.Flags[Idx + 3 * BW] = 0) and (M.Neigh[Idx] = 0) and
                (M.Neigh[Idx + BW] = 0) and (M.Neigh[Idx + 2 * BW] = 0) and (M.Neigh[Idx + 3 * BW] = 0);
              I1 := 0;
              if AllEmpty then
              begin
                if Dec.ReadBit(M.Cx, RunLengthCx) = 0 then
                begin
                  Inc(Bits[Idx]);
                  Inc(Bits[Idx + BW]);
                  Inc(Bits[Idx + 2 * BW]);
                  Inc(Bits[Idx + 3 * BW]);
                  Continue;
                end;
                I1 := (Dec.ReadBit(M.Cx, UniformCx) shl 1) or Dec.ReadBit(M.Cx, UniformCx);
                Row := I0 + I1;
                Col := Idx + I1 * BW;
                Sign[Col] := DecSign(Row, J, Col);
                Mag[Col] := 1;
                SetNeighbours(M, Row, J, Col);
                M.Flags[Col] := M.Flags[Col] or 2;
                K := Idx;
                for I := I0 to Row do
                begin
                  Inc(Bits[K]);
                  Inc(K, BW);
                end;
                Inc(I1);
              end;
              Idx := (I0 + I1) * BW + J;
              for Row := I0 + I1 to INext - 1 do
              begin
                if (Mag[Idx] = 0) and ((M.Flags[Idx] and 1) = 0) then
                begin
                  if Dec.ReadBit(M.Cx, M.Labels^[M.Neigh[Idx]]) = 1 then
                  begin
                    Sign[Idx] := DecSign(Row, J, Idx);
                    Mag[Idx] := 1;
                    SetNeighbours(M, Row, J, Idx);
                    M.Flags[Idx] := M.Flags[Idx] or 2;
                  end;
                  Inc(Bits[Idx]);
                end;
                Inc(Idx, BW);
              end;
            end;
            Inc(I0, 4);
          end;
          if Cod.SegSym then
          begin
            D := (Dec.ReadBit(M.Cx, UniformCx) shl 3) or (Dec.ReadBit(M.Cx, UniformCx) shl 2) or
              (Dec.ReadBit(M.Cx, UniformCx) shl 1) or Dec.ReadBit(M.Cx, UniformCx);
            if D <> $A then JpxFail('invalid segmentation symbol');
          end;
          (* the flags of the next bit-plane start clean *)
          for I := 0 to BW * BH - 1 do M.Flags[I] := M.Flags[I] and not 1;
        end;
      end;
      if Cod.ResetCx then BmResetCx(M);
      if SegmentEnds(Cod, Pass) and (Pass < NPass - 1) then
      begin
        Inc(Seg);
        OpenSegment(Pass + 1);
      end;
      PassType := (PassType + 1) mod 3;
    end;
  finally
    Dec.Free;
  end;
end;

(* ---- Annex F: the inverse wavelet transforms ---- *)

const
  Pad = 4;

(* whole-sample symmetric extension (F.3.7) of X[Off .. Off + Len - 1]
   by Pad samples on each side *)
procedure Extend(var X: TSingleArray; Off, Len: Integer);
var
  I, J, Per: Integer;
begin
  Per := 2 * (Len - 1);
  for I := -Pad to Len + Pad - 1 do
  begin
    if (I >= 0) and (I < Len) then Continue;
    if Per = 0 then J := 0
    else
    begin
      J := I mod Per;
      if J < 0 then Inc(J, Per);
      if J >= Len then J := Per - J;
    end;
    X[Off + I] := X[Off + J];
  end;
end;

(* the first index >= Off + A whose sample is low-pass (Low) or high-pass;
   local index i is low-pass when i + P is even *)
function FirstOf(Off, A, P: Integer; Low: Boolean): Integer;
var
  I: Integer;
begin
  I := A;
  if Low then
  begin
    if ((I + P) and 1) <> 0 then Inc(I);
  end
  else if ((I + P) and 1) = 0 then Inc(I);
  Result := Off + I;
end;

(* F.3.8: the 1-D lifting of one line, P = the parity of its first
   sample's coordinate *)
procedure Filter97(var X: TSingleArray; Off, Len, P: Integer);
const
  Alpha = -1.586134342059924;
  Beta = -0.052980118572961;
  Gamma = 0.882911075530934;
  Delta = 0.443506852043971;
  K = 1.230174104914001;
  K_ = 1 / 1.230174104914001;
var
  J: Integer;
begin
  J := FirstOf(Off, -4, P, False);
  while J <= Off + Len + 3 do
  begin
    X[J] := X[J] * K_;
    Inc(J, 2);
  end;
  J := FirstOf(Off, -4, P, True);
  while J <= Off + Len + 3 do
  begin
    X[J] := X[J] * K;
    Inc(J, 2);
  end;
  J := FirstOf(Off, -3, P, True);
  while J <= Off + Len + 2 do
  begin
    X[J] := X[J] - Delta * (X[J - 1] + X[J + 1]);
    Inc(J, 2);
  end;
  J := FirstOf(Off, -2, P, False);
  while J <= Off + Len + 1 do
  begin
    X[J] := X[J] - Gamma * (X[J - 1] + X[J + 1]);
    Inc(J, 2);
  end;
  J := FirstOf(Off, -1, P, True);
  while J <= Off + Len do
  begin
    X[J] := X[J] - Beta * (X[J - 1] + X[J + 1]);
    Inc(J, 2);
  end;
  J := FirstOf(Off, 0, P, False);
  while J <= Off + Len - 1 do
  begin
    X[J] := X[J] - Alpha * (X[J - 1] + X[J + 1]);
    Inc(J, 2);
  end;
end;

procedure Filter53(var X: TSingleArray; Off, Len, P: Integer);
var
  J: Integer;
begin
  J := FirstOf(Off, -1, P, True);
  while J <= Off + Len do
  begin
    X[J] := X[J] - FloorSh(X[J - 1] + X[J + 1] + 2, 2);
    Inc(J, 2);
  end;
  J := FirstOf(Off, 0, P, False);
  while J <= Off + Len - 1 do
  begin
    X[J] := X[J] + FloorSh(X[J - 1] + X[J + 1], 1);
    Inc(J, 2);
  end;
end;

(* one level (F.3.2): LL (LW x LH) interleaved into Items (W x H, the
   other bands already in place; U0, V0 = the resolution's origin), then
   the horizontal and vertical filtering *)
procedure IterateDwt(const LL: TSingleArray; LW, LHt: Integer; var Items: TSingleArray; W, H: Integer;
  U0, V0: Integer; Rev: Boolean);
var
  I, J, K, L, U, V, PX, PY: Integer;
  Buf: TSingleArray;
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
  SetLength(Buf, Max(W, H) + 2 * Pad);
  if W = 1 then
  begin
    if PX <> 0 then
      for V := 0 to H - 1 do Items[V] := Items[V] * 0.5;
  end
  else if W > 1 then
    for V := 0 to H - 1 do
    begin
      Move(Items[V * W], Buf[Pad], W * SizeOf(Single));
      Extend(Buf, Pad, W);
      if Rev then Filter53(Buf, Pad, W, PX) else Filter97(Buf, Pad, W, PX);
      Move(Buf[Pad], Items[V * W], W * SizeOf(Single));
    end;
  if H = 1 then
  begin
    if PY <> 0 then
      for U := 0 to W - 1 do Items[U] := Items[U] * 0.5;
  end
  else if H > 1 then
    for U := 0 to W - 1 do
    begin
      K := U;
      for L := 0 to H - 1 do
      begin
        Buf[Pad + L] := Items[K];
        Inc(K, W);
      end;
      Extend(Buf, Pad, H);
      if Rev then Filter53(Buf, Pad, H, PY) else Filter97(Buf, Pad, H, PY);
      K := U;
      for L := 0 to H - 1 do
      begin
        Items[K] := Buf[Pad + L];
        Inc(K, W);
      end;
    end;
end;

(* E.1, F: the samples of one tile-component (before the DC shift) *)
function TJpxDecoder.DecodeComponent(T: TJpxTile; C: Integer; out W, H: Integer): TSingleArray;
const
  GainLog2: array[0..3] of Integer = (0, 1, 1, 2);
var
  TC: TJpxTileComp;
  Rs: TJpxRes;
  B: TJpxBand;
  Cb: TJpxCb;
  R, BI, CI, Bidx, Mu, Eps, Mb, LW, LH, Prec, BW, BH, Off, Row, K, Pos, J, Right, Bottom, Nb, Roi: Integer;
  Q, RoiT: Int64;
  Delta, Corr, N: Double;
  Coef, LL: TSingleArray;
  LLW, LLH: Integer;
  Mag: TIntArray;
  Sign, Bits: TByteArr;
  Rev: Boolean;
  Pow2: array[0..31] of Double;
begin
  Pow2[0] := 1;
  for K := 1 to 31 do Pow2[K] := Pow2[K - 1] * 2;
  TC := TJpxTileComp(T.Comps[C]);
  Prec := FComps[C].Precision;
  Rev := TC.Cod.Reversible;
  Bidx := 0;
  LL := nil;
  LLW := 0;
  LLH := 0;
  for R := 0 to TC.Res.Count - 1 do
  begin
    Rs := TJpxRes(TC.Res[R]);
    LW := Rs.X1 - Rs.X0;
    LH := Rs.Y1 - Rs.Y0;
    SetLength(Coef, 0);
    SetLength(Coef, Max(0, LW * LH));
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
      if Rev then Delta := 1
      else Delta := Power(2, Prec + GainLog2[B.Kind] - Eps) * (1 + Mu / 2048);
      Mb := TC.Qcd.Guard + Eps - 1;
      if (Mb < 1) or (Mb > 30) then JpxFail('unsupported number of bit-planes');
      (* pdf18: H.1, the max-shift ROI: the region's coefficients are
         coded Roi planes higher *)
      Roi := TC.RoiShift;
      if Mb + Roi > 31 then JpxFail('unsupported region of interest shift');
      RoiT := Int64(1) shl Roi;
      if Rev then Corr := 0 else Corr := 0.5;
      (* F.3.3: the position of the band's samples in the resolution *)
      if (B.Kind = BandHL) or (B.Kind = BandHH) then Right := 1 - (Rs.X0 and 1) else Right := Rs.X0 and 1;
      if (B.Kind = BandLH) or (B.Kind = BandHH) then Bottom := (1 - (Rs.Y0 and 1)) * LW
      else Bottom := (Rs.Y0 and 1) * LW;
      for CI := 0 to B.Cbs.Count - 1 do
      begin
        Cb := TJpxCb(B.Cbs[CI]);
        BW := Cb.X1 - Cb.X0;
        BH := Cb.Y1 - Cb.Y0;
        if (BW <= 0) or (BH <= 0) or (Cb.NChunks = 0) then Continue;
        SetLength(Mag, 0);
        SetLength(Mag, BW * BH);
        SetLength(Sign, 0);
        SetLength(Sign, BW * BH);
        SetLength(Bits, 0);
        SetLength(Bits, BW * BH);
        DecodeBlock(T.Data, Cb, B.Kind, TC.Cod, Mb + Roi, Mag, Sign, Bits, BW, BH);
        Off := (Cb.X0 - B.X0) + (Cb.Y0 - B.Y0) * (B.X1 - B.X0);
        Pos := 0;
        for J := 0 to BH - 1 do
        begin
          Row := Off div (B.X1 - B.X0);
          for K := 0 to BW - 1 do
          begin
            if Mag[Pos] <> 0 then
            begin
              Nb := Bits[Pos];
              if Roi > 0 then
              begin
                (* the decoded magnitude over Mb + Roi planes, with half
                   of the first missing plane, in half units (as
                   OpenJPEG reconstructs it); at or above 2^Roi it is the
                   region's, shifted back down *)
                if Nb < Mb + Roi then
                  Q := (Int64(Mag[Pos]) shl (Mb + Roi - Nb + 1)) + (Int64(1) shl (Mb + Roi - Nb))
                else
                  Q := (Int64(Mag[Pos]) shr (Nb - Mb - Roi)) * 2 + 1;
                if Q >= RoiT then Q := Q shr Roi;
                if Rev then N := Q shr 1 else N := Q * 0.5 * Delta;
                Nb := Mb;
              end
              else
                N := (Mag[Pos] + Corr) * Delta;
              if N > 1E12 then N := 1E12;
              if Sign[Pos] <> 0 then N := -N;
              if Nb < Mb then N := N * Pow2[Mb - Nb];
              if B.Kind = BandLL then
              begin
                if Off < Length(Coef) then Coef[Off] := N;
              end
              else
              begin
                (* F.3.3: interleaved into the resolution's array *)
                Nb := 2 * Row * LW + 2 * (Off - Row * (B.X1 - B.X0)) + Right + Bottom;
                if (Nb >= 0) and (Nb < Length(Coef)) then Coef[Nb] := N;
              end;
            end;
            Inc(Off);
            Inc(Pos);
          end;
          Inc(Off, (B.X1 - B.X0) - BW);
        end;
      end;
    end;
    if R = 0 then
    begin
      LL := Coef;
      Coef := nil;
      LLW := LW;
      LLH := LH;
    end
    else
    begin
      IterateDwt(LL, LLW, LLH, Coef, LW, LH, Rs.X0, Rs.Y0, Rev);
      LL := Coef;
      Coef := nil;
      LLW := LW;
      LLH := LH;
    end;
  end;
  W := LLW;
  H := LLH;
  Result := LL;
end;

procedure TJpxDecoder.Decode(const Data: TBytes);
type
  TWordArr = array of Word;
var
  I, J, C, X, Y, IW, IH, NC, Shift, MaxV, V, K, NChan, O, Sx: Integer;
  T: TJpxTile;
  TC: TJpxTileComp;
  Planes: array of TSingleArray;
  PW, PH: TIntArray;
  Y0, Y1, Y2, G, F: Double;
  Out_: TBytes;
  CodeS, CodeE: Integer;
  (* pdf18: the components' planes over the whole image *)
  CX0, CY0, CW, CH: TIntArray;
  Plane8: array of TBytes;
  PlaneIx: array of TWordArr;
  IsIdx: array of Boolean;
  ColIx: array of TIntArray;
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
  procedure ParseBoxes(S, E: Integer);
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
        $6A703268: ParseBoxes(Q + HS, Min(E, Q + BL));      (* jp2h *)
        $636F6C72:                                          (* colr *)
          if (BL >= HS + 7) and (Data[Q + HS] = 1) then Img.ColorSpace := Integer(U32(Data, Q + HS + 3) and $FFFF);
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
          if CodeS < 0 then
          begin
            CodeS := Q + HS;
            CodeE := Min(E, Q + BL);
          end;
      end;
      Inc(Q, BL);
    end;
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
  if Length(Data) < 4 then JpxFail('no data');
  if U16(Data, 0) = $FF4F then
  begin
    CodeS := 0;
    CodeE := Length(Data);
  end
  else
    ParseBoxes(0, Length(Data));
  if CodeS < 0 then JpxFail('no codestream');
  ParseCodestream(CodeS, CodeE);
  if not FHaveSiz then JpxFail('no SIZ marker');
  IW := FXsiz - FXOsiz;
  IH := FYsiz - FYOsiz;
  NC := FNComp;
  if Int64(IW) * IH * NC > 400 * 1000 * 1000 then JpxFail('image too large');
  if not (ApplyPalette and (PalN > 0) and (NCmap > 0)) then NCmap := 0;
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
    if IsIdx[C] then
    begin
      SetLength(PlaneIx[C], Int64(CW[C]) * CH[C]);
      FillChar(PlaneIx[C][0], Length(PlaneIx[C]) * SizeOf(Word), 0);
    end
    else
      SetLength(Plane8[C], Int64(CW[C]) * CH[C]);
  end;
  for I := 0 to FTiles.Count - 1 do
  begin
    T := TJpxTile(FTiles[I]);
    if not T.Built then Continue;
    SetLength(Planes, NC);
    SetLength(PW, NC);
    SetLength(PH, NC);
    for C := 0 to NC - 1 do Planes[C] := DecodeComponent(T, C, PW[C], PH[C]);
    (* G.2: the inverse component transform *)
    if (T.Cod.MCT = 1) and (NC >= 3) and (PW[0] = PW[1]) and (PW[0] = PW[2]) and (PH[0] = PH[1]) and
      (PH[0] = PH[2]) then
    begin
      if TJpxTileComp(T.Comps[0]).Cod.Reversible then
        for J := 0 to PW[0] * PH[0] - 1 do
        begin
          Y0 := Planes[0][J]; Y1 := Planes[1][J]; Y2 := Planes[2][J];
          G := Y0 - FloorSh(Y2 + Y1, 2);
          Planes[0][J] := G + Y2;
          Planes[1][J] := G;
          Planes[2][J] := G + Y1;
        end
      else
        for J := 0 to PW[0] * PH[0] - 1 do
        begin
          Y0 := Planes[0][J]; Y1 := Planes[1][J]; Y2 := Planes[2][J];
          Planes[0][J] := Y0 + 1.402 * Y2;
          Planes[1][J] := Y0 - 0.34413 * Y1 - 0.71414 * Y2;
          Planes[2][J] := Y0 + 1.772 * Y1;
        end;
    end;
    (* the DC level shift (G.1.2), into the component's plane *)
    for C := 0 to NC - 1 do
    begin
      TC := TJpxTileComp(T.Comps[C]);
      Shift := FComps[C].Precision - 8;
      MaxV := (1 shl FComps[C].Precision) - 1;
      for Y := 0 to PH[C] - 1 do
      begin
        J := TC.Y0 + Y - CY0[C];
        if (J < 0) or (J >= CH[C]) then Continue;
        for X := 0 to PW[C] - 1 do
        begin
          K := TC.X0 + X - CX0[C];
          if (K < 0) or (K >= CW[C]) then Continue;
          F := Planes[C][Y * PW[C] + X];
          if not (F > -1E6) then F := -1E6;     (* NaN too *)
          if F > 1E6 then F := 1E6;
          V := Trunc(F + 1000000.5) - 1000000;   (* floor(F + 1/2), F >= -1E6 *)
          (* signed samples are made unsigned the same way (ISO 32000-2
             7.4.9) *)
          Inc(V, 1 shl (FComps[C].Precision - 1));
          if V < 0 then V := 0;
          if V > MaxV then V := MaxV;
          if IsIdx[C] then
          begin
            PlaneIx[C][J * CW[C] + K] := Min(V, 65535);
            Continue;
          end;
          if not ScaleLow then
            (* pdf18: indices of an Indexed colour space as they are *)
            V := Min(V, 255)
          else if Shift > 0 then V := V shr Shift
          else if Shift < 0 then V := (V * 255 + MaxV div 2) div MaxV;
          Plane8[C][J * CW[C] + K] := V;
        end;
      end;
    end;
    Planes := nil;
  end;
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
  SetLength(SrcRow, NC);
  for C := 0 to NC - 1 do
  begin
    SetLength(ColIx[C], IW);
    for X := 0 to IW - 1 do
      ColIx[C][X] := Max(0, Min(CW[C] - 1, (CeilDiv(FXOsiz + X + 1, FComps[C].XR) - 1) - CX0[C]));
  end;
  SetLength(Out_, Int64(IW) * IH * NChan);
  for Y := 0 to IH - 1 do
  begin
    for C := 0 to NC - 1 do
      SrcRow[C] := Max(0, Min(CH[C] - 1, (CeilDiv(FYOsiz + Y + 1, FComps[C].YR) - 1) - CY0[C])) * CW[C];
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
      else
        for X := 0 to IW - 1 do
        begin
          Out_[K] := Plane8[C][SrcRow[C] + ColIx[C][X]];
          Inc(K, NChan);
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
var
  D: TJpxDecoder;
begin
  D := TJpxDecoder.Create;
  D.ApplyPalette := ApplyPalette;
  D.ScaleLow := ScaleLow;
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

end.
