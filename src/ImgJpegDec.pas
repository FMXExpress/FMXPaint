unit ImgJpegDec;

(*
  FMXPaint - a JPEG decoder in Pascal.

  Written for the files the operating system's decoder gets wrong (CMYK and
  YCCK JPEGs, which it converts to RGB naively and without their profile),
  but it decodes any ordinary JPEG:
    - baseline, extended sequential and progressive (SOF0, SOF1, SOF2),
      Huffman coding (arithmetic coding is not supported: SOF9..SOF11 raise)
    - 1, 3 or 4 components, any sampling factors 1..4, restart markers
    - 8-bit samples; 12-bit samples are decoded and scaled to 8 bits
  It follows the arithmetic of the IJG / libjpeg-turbo defaults so results
  can be compared with them: the 'islow' integer IDCT (Loeffler, Ligtenberg
  and Moschytz, 13-bit constants), 'fancy' (triangle) upsampling for 2:1
  ratios (h2v1, h1v2, h2v2), box replication for other integer ratios, and
  libjpeg's YCbCr / YCCK tables. Colour space is chosen as libjpeg does:
  JFIF / Adobe transform / component ids.

  Output (JpegDecode): interleaved 8-bit samples, Gray (1), RGB (3) or CMYK
  (4). CMYK is given as stored (YCCK is converted to CMYK first, as libjpeg
  does), so files with an Adobe APP14 marker are inverted (0 = full ink);
  Info.Inverted says so.

  Damaged data: missing entropy data decodes as zeros (like libjpeg's
  'premature end' warning), bad Huffman codes give zero coefficients, and
  restart markers resynchronise. Damaged headers raise EJpegDec. Image size
  is limited by JpegMaxPixels.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

type
  EJpegDec = class(Exception);

  TJpegColor = (jcUnknown, jcGray, jcYCbCr, jcRGB, jcCMYK, jcYCCK);

  TJpegInfo = record
    Width, Height: Integer;
    Components: Integer;     (* in the file: 1, 3 or 4 *)
    Precision: Integer;      (* 8 or 12 *)
    Progressive: Boolean;
    Arithmetic: Boolean;
    HasJfif: Boolean;
    HasAdobe: Boolean;
    AdobeTransform: Integer; (* -1 without an Adobe marker *)
    Color: TJpegColor;       (* colour space of the coded data *)
    Inverted: Boolean;       (* CMYK output is Adobe-inverted *)
    HSamp, VSamp: array[0..3] of Integer;
    RestartInterval: Integer;
  end;

var
  JpegMaxPixels: Int64 = 400 * 1000 * 1000;

(* reads the markers up to the frame header; False if Data is not a JPEG
   with a usable frame header *)
function JpegReadInfo(const Data: TBytes; out Info: TJpegInfo): Boolean;
function JpegIsFourComponent(const Data: TBytes): Boolean;

(* decodes to interleaved Gray / RGB / CMYK samples (see above) *)
procedure JpegDecode(const Data: TBytes; out Info: TJpegInfo; out Samples: TBytes); overload;
(* the same with the coded colour space given by the container instead of
   the markers (TIFF Photometric, PDF): jcUnknown = from the markers *)
procedure JpegDecode(const Data: TBytes; ForceColor: TJpegColor; out Info: TJpegInfo;
  out Samples: TBytes); overload;

(* JPEG-in-TIFF (compression 7) and similar: the tables (an abbreviated
   'SOI DQT/DHT EOI' stream) put in front of the image stream's markers *)
function JpegMergeTables(const Tables, Data: TBytes): TBytes;

(* decodes to a raster; CMYK uses the naive formula (R = (255-C)(255-K)/255) *)
function JpegDecodeRaster(const Data: TBytes): TRaster;

implementation

const
  ZigZag: array[0..63 + 16] of Byte = (
    0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
    (* extra entries for corrupt data (k past 63), as libjpeg does *)
    63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63, 63);

  HuffLookBits = 9;

type
  TCoefBlock = array[0..63] of SmallInt;
  PCoefBlock = ^TCoefBlock;
  TQuantTable = array[0..63] of Integer;      (* natural order *)
  TSmallInts = array of SmallInt;
  TInts = array of Integer;

  THuffTable = record
    Defined: Boolean;
    Look: array[0..(1 shl HuffLookBits) - 1] of Word;   (* (len shl 8) or symbol; 0 = longer code *)
    MaxCode: array[0..17] of Integer;                    (* largest code of length k, -1 if none *)
    ValOffset: array[0..17] of Integer;
    Vals: array[0..255] of Byte;
  end;
  PHuffTable = ^THuffTable;

  TJpegComp = record
    Id, H, V, Tq: Integer;
    BW, BH: Integer;       (* blocks per row / column, padded to whole MCUs *)
    CW, CH: Integer;       (* real sample width / height (libjpeg downsampled_width/height) *)
    Plane: TBytes;         (* BW*8 x BH*8 samples *)
    Coefs: TSmallInts;     (* progressive only: BW*BH*64 *)
    Quant: TQuantTable;    (* latched at the component's first scan *)
    Latched: Boolean;
    DCPred: Integer;
    Td, Ta: Integer;       (* tables of the current scan *)
  end;

  TJpegDecoder = class
  private
    D: TBytes;
    Len: Integer;
    Pos: Integer;
    Info: TJpegInfo;
    Comps: array[0..3] of TJpegComp;
    NComp: Integer;
    HMax, VMax: Integer;
    McusX, McusY: Integer;
    Quant: array[0..3] of TQuantTable;
    QDefined: array[0..3] of Boolean;
    DCTab, ACTab: array[0..3] of THuffTable;
    FrameDone: Boolean;
    AnyScan: Boolean;
    (* entropy reader *)
    Acc: Cardinal;
    Bits: Integer;
    MarkerHit: Boolean;
    EobRun: Integer;
    (* scan *)
    ScanComp: array[0..3] of Integer;
    ScanN: Integer;
    Ss, Se, Ah, Al: Integer;
    procedure Fail(const Msg: string);
    function Byte1: Integer;
    function Word2: Integer;
    function NextMarker: Integer;
    procedure SkipSegment;
    procedure ReadSOF(Marker: Integer);
    procedure ReadDHT;
    procedure ReadDQT;
    procedure ReadDRI;
    procedure ReadApp(Marker: Integer);
    procedure ReadSOS;
    procedure DecodeScan;
    procedure ResetEntropy;
    procedure FillBits;
    function GetBits(N: Integer): Integer;
    function GetBit: Integer;
    function DecodeHuff(const T: THuffTable): Integer;
    procedure ProcessRestart;
    procedure DecodeBlockBaseline(var C: TJpegComp; Blk: PCoefBlock);
    procedure DecodeDCFirst(var C: TJpegComp; Blk: PCoefBlock);
    procedure DecodeDCRefine(Blk: PCoefBlock);
    procedure DecodeACFirst(Blk: PCoefBlock);
    procedure DecodeACRefine(Blk: PCoefBlock);
    procedure DecodeMcuBlock(CI: Integer; BX, BY: Integer);
    procedure IdctBlock(var C: TJpegComp; Blk: PCoefBlock; BX, BY: Integer);
    procedure FinishProgressive;
    procedure LatchQuant(CI: Integer);
    procedure ChooseColor;
    procedure Output(out Samples: TBytes);
  public
    constructor Create(const AData: TBytes);
    function ParseHeader: Boolean;   (* up to and including the frame header *)
    procedure Decode(out AInfo: TJpegInfo; out Samples: TBytes);
  public
    ForceColor: TJpegColor;
  end;

(* ---------------------------------------------------------------------- *)

function Sar(X: Integer; N: Integer): Integer; inline;
begin
  if X >= 0 then Result := X shr N
  else Result := not ((not X) shr N);
end;

function Clamp255(X: Integer): Integer; inline;
begin
  if X < 0 then Result := 0
  else if X > 255 then Result := 255
  else Result := X;
end;

constructor TJpegDecoder.Create(const AData: TBytes);
begin
  inherited Create;
  D := AData;
  Len := Length(AData);
  Pos := 0;
  FillChar(Info, SizeOf(Info), 0);
  Info.AdobeTransform := -1;
end;

procedure TJpegDecoder.Fail(const Msg: string);
begin
  raise EJpegDec.Create('JPEG: ' + Msg);
end;

function TJpegDecoder.Byte1: Integer;
begin
  if Pos >= Len then Fail('unexpected end of file');
  Result := D[Pos];
  Inc(Pos);
end;

function TJpegDecoder.Word2: Integer;
begin
  Result := Byte1 shl 8;
  Result := Result or Byte1;
end;

(* next marker code, skipping garbage and fill bytes; -1 at end of data *)
function TJpegDecoder.NextMarker: Integer;
begin
  Result := -1;
  while Pos < Len do
  begin
    if D[Pos] <> $FF then
    begin
      Inc(Pos);
      Continue;
    end;
    while (Pos < Len) and (D[Pos] = $FF) do Inc(Pos);
    if Pos >= Len then Exit;
    if D[Pos] = 0 then
    begin
      Inc(Pos);
      Continue;
    end;
    Result := D[Pos];
    Inc(Pos);
    Exit;
  end;
end;

procedure TJpegDecoder.SkipSegment;
var
  L: Integer;
begin
  L := Word2;
  if L < 2 then Fail('bad segment length');
  Pos := Pos + L - 2;
  if Pos > Len then Pos := Len;
end;

procedure TJpegDecoder.ReadSOF(Marker: Integer);
var
  L, I, J, N: Integer;
begin
  if FrameDone then Fail('more than one frame');
  L := Word2;
  Info.Precision := Byte1;
  Info.Height := Word2;
  Info.Width := Word2;
  N := Byte1;
  if L <> 8 + 3 * N then Fail('bad frame header length');
  if (Info.Precision <> 8) and (Info.Precision <> 12) then Fail('unsupported sample precision');
  if (Info.Width = 0) or (Info.Height = 0) then Fail('empty image (DNL is not supported)');
  if (N <> 1) and (N <> 3) and (N <> 4) then Fail('unsupported number of components');
  if Int64(Info.Width) * Info.Height > JpegMaxPixels then Fail('image too large');
  Info.Components := N;
  Info.Progressive := Marker = $C2;
  NComp := N;
  HMax := 1;
  VMax := 1;
  for I := 0 to N - 1 do
  begin
    Comps[I].Id := Byte1;
    J := Byte1;
    Comps[I].H := J shr 4;
    Comps[I].V := J and 15;
    Comps[I].Tq := Byte1;
    if (Comps[I].H < 1) or (Comps[I].H > 4) or (Comps[I].V < 1) or (Comps[I].V > 4) then
      Fail('bad sampling factors');
    if Comps[I].Tq > 3 then Fail('bad quantization table number');
    HMax := Max(HMax, Comps[I].H);
    VMax := Max(VMax, Comps[I].V);
    Info.HSamp[I] := Comps[I].H;
    Info.VSamp[I] := Comps[I].V;
  end;
  McusX := (Info.Width + 8 * HMax - 1) div (8 * HMax);
  McusY := (Info.Height + 8 * VMax - 1) div (8 * VMax);
  for I := 0 to N - 1 do
    with Comps[I] do
    begin
      CW := (Info.Width * H + HMax - 1) div HMax;
      CH := (Info.Height * V + VMax - 1) div VMax;
      BW := McusX * H;
      BH := McusY * V;
      Latched := False;
      SetLength(Plane, 0);
      SetLength(Coefs, 0);
    end;
  FrameDone := True;
end;

procedure TJpegDecoder.ReadDHT;
var
  L, Tc, Th, I, J, K, Code, Total, Len1, Fill: Integer;
  Counts: array[1..16] of Integer;
  T: PHuffTable;
  HuffSize: array[0..256] of Byte;
  HuffCode: array[0..256] of Integer;
  P: Integer;
begin
  L := Word2 - 2;
  while L > 0 do
  begin
    J := Byte1;
    Tc := J shr 4;
    Th := J and 15;
    if (Tc > 1) or (Th > 3) then Fail('bad Huffman table');
    Total := 0;
    for I := 1 to 16 do
    begin
      Counts[I] := Byte1;
      Inc(Total, Counts[I]);
    end;
    if Total > 256 then Fail('bad Huffman table');
    if Tc = 0 then T := @DCTab[Th] else T := @ACTab[Th];
    FillChar(T^, SizeOf(THuffTable), 0);
    for I := 0 to Total - 1 do T^.Vals[I] := Byte1;
    Dec(L, 17 + Total);
    (* code generation (JPEG spec C.2) *)
    P := 0;
    for I := 1 to 16 do
      for J := 1 to Counts[I] do
      begin
        HuffSize[P] := I;
        Inc(P);
      end;
    HuffSize[P] := 0;
    Code := 0;
    K := HuffSize[0];
    P := 0;
    while HuffSize[P] <> 0 do
    begin
      while HuffSize[P] = K do
      begin
        HuffCode[P] := Code;
        Inc(Code);
        Inc(P);
      end;
      (* a code that does not fit in K bits: the table is bad *)
      if Code > (1 shl K) then Fail('bad Huffman table');
      Code := Code shl 1;
      Inc(K);
    end;
    P := 0;
    for I := 1 to 16 do
    begin
      if Counts[I] > 0 then
      begin
        T^.ValOffset[I] := P - HuffCode[P];
        Inc(P, Counts[I]);
        T^.MaxCode[I] := HuffCode[P - 1];
      end
      else
        T^.MaxCode[I] := -1;
    end;
    T^.MaxCode[17] := $7FFFFFFF;
    (* lookahead table *)
    P := 0;
    for Len1 := 1 to HuffLookBits do
      for I := 1 to Counts[Len1] do
      begin
        Code := HuffCode[P] shl (HuffLookBits - Len1);
        for Fill := 0 to (1 shl (HuffLookBits - Len1)) - 1 do
          T^.Look[Code + Fill] := Word((Len1 shl 8) or T^.Vals[P]);
        Inc(P);
      end;
    T^.Defined := True;
  end;
end;

procedure TJpegDecoder.ReadDQT;
var
  L, J, Pq, Tq, I, V: Integer;
begin
  L := Word2 - 2;
  while L > 0 do
  begin
    J := Byte1;
    Pq := J shr 4;
    Tq := J and 15;
    if (Tq > 3) or (Pq > 1) then Fail('bad quantization table');
    for I := 0 to 63 do
    begin
      if Pq = 0 then V := Byte1 else V := Word2;
      Quant[Tq][ZigZag[I]] := V;
    end;
    QDefined[Tq] := True;
    Dec(L, 65 + 64 * Pq);
  end;
end;

procedure TJpegDecoder.ReadDRI;
var
  L: Integer;
begin
  L := Word2;
  if L <> 4 then Fail('bad DRI segment');
  Info.RestartInterval := Word2;
end;

procedure TJpegDecoder.ReadApp(Marker: Integer);
var
  L, Start: Integer;
begin
  L := Word2;
  if L < 2 then Fail('bad segment length');
  Start := Pos;
  if (Marker = $E0) and (L >= 7) and (Start + 5 <= Len) and (D[Start] = Ord('J')) and
    (D[Start + 1] = Ord('F')) and (D[Start + 2] = Ord('I')) and (D[Start + 3] = Ord('F')) and (D[Start + 4] = 0) then
    Info.HasJfif := True
  else if (Marker = $EE) and (L >= 14) and (Start + 12 <= Len) and (D[Start] = Ord('A')) and
    (D[Start + 1] = Ord('d')) and (D[Start + 2] = Ord('o')) and (D[Start + 3] = Ord('b')) and (D[Start + 4] = Ord('e')) then
  begin
    Info.HasAdobe := True;
    Info.AdobeTransform := D[Start + 11];
  end;
  Pos := Start + L - 2;
  if Pos > Len then Pos := Len;
end;

procedure TJpegDecoder.ChooseColor;
var
  T: Integer;
begin
  if (ForceColor <> jcUnknown) and (
    ((NComp = 1) and (ForceColor = jcGray)) or
    ((NComp = 3) and (ForceColor in [jcRGB, jcYCbCr])) or
    ((NComp = 4) and (ForceColor in [jcCMYK, jcYCCK]))) then
  begin
    Info.Color := ForceColor;
    Info.Inverted := (NComp = 4) and Info.HasAdobe;
    Exit;
  end;
  (* as libjpeg's default_decompress_parms *)
  case NComp of
    1: Info.Color := jcGray;
    3:
      if Info.HasJfif then Info.Color := jcYCbCr
      else if Info.HasAdobe then
      begin
        if Info.AdobeTransform = 0 then Info.Color := jcRGB else Info.Color := jcYCbCr;
      end
      else if (Comps[0].Id = 1) and (Comps[1].Id = 2) and (Comps[2].Id = 3) then Info.Color := jcYCbCr
      else if (Comps[0].Id = 82) and (Comps[1].Id = 71) and (Comps[2].Id = 66) then Info.Color := jcRGB
      else Info.Color := jcYCbCr;
    4:
      if Info.HasAdobe then
      begin
        T := Info.AdobeTransform;
        if T = 0 then Info.Color := jcCMYK else Info.Color := jcYCCK;
      end
      else
        Info.Color := jcCMYK;
  else
    Info.Color := jcUnknown;
  end;
  Info.Inverted := (NComp = 4) and Info.HasAdobe;
end;

function TJpegDecoder.ParseHeader: Boolean;
var
  M: Integer;
begin
  Result := False;
  if (Len < 4) or (D[0] <> $FF) or (D[1] <> $D8) then Exit;
  Pos := 2;
  while True do
  begin
    M := NextMarker;
    case M of
      -1, $D9: Exit;
      $C0, $C1, $C2:
        begin
          ReadSOF(M);
          Result := True;
          Exit;
        end;
      $C3, $C5..$C7, $C9..$CB, $CD..$CF:
        begin
          Info.Arithmetic := M >= $C9;
          if M >= $C9 then Fail('arithmetic coding is not supported')
          else Fail('lossless / hierarchical JPEG is not supported');
        end;
      $C4: ReadDHT;
      $DB: ReadDQT;
      $DD: ReadDRI;
      $E0..$EF: ReadApp(M);
      $D0..$D7, $01: ; (* no length *)
    else
      SkipSegment;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* entropy decoding                                                       *)
(* ---------------------------------------------------------------------- *)

procedure TJpegDecoder.ResetEntropy;
var
  I: Integer;
begin
  Acc := 0;
  Bits := 0;
  EobRun := 0;
  for I := 0 to NComp - 1 do Comps[I].DCPred := 0;
end;

procedure TJpegDecoder.FillBits;
var
  C, P: Integer;
begin
  while Bits <= 24 do
  begin
    C := 0;
    if not MarkerHit and (Pos < Len) then
    begin
      C := D[Pos];
      if C = $FF then
      begin
        P := Pos + 1;
        while (P < Len) and (D[P] = $FF) do Inc(P);
        if (P < Len) and (D[P] = 0) then
          Pos := P + 1                 (* stuffed byte *)
        else
        begin
          MarkerHit := True;           (* leave Pos at the marker's last FF *)
          Pos := P - 1;
          C := 0;
        end;
      end
      else
        Inc(Pos);
    end;
    Acc := (Acc shl 8) or Cardinal(C);
    Inc(Bits, 8);
  end;
end;

function TJpegDecoder.GetBits(N: Integer): Integer;
begin
  if N = 0 then Exit(0);
  if Bits < N then FillBits;
  Dec(Bits, N);
  Result := Integer((Acc shr Bits) and ((Cardinal(1) shl N) - 1));
end;

function TJpegDecoder.GetBit: Integer;
begin
  if Bits < 1 then FillBits;
  Dec(Bits);
  Result := Integer((Acc shr Bits) and 1);
end;

function TJpegDecoder.DecodeHuff(const T: THuffTable): Integer;
var
  Look, L, Code: Integer;
begin
  if Bits < 16 then FillBits;
  Look := Integer((Acc shr (Bits - HuffLookBits)) and ((1 shl HuffLookBits) - 1));
  L := T.Look[Look] shr 8;
  if L > 0 then
  begin
    Dec(Bits, L);
    Exit(T.Look[Look] and $FF);
  end;
  L := HuffLookBits + 1;
  Code := Integer((Acc shr (Bits - L)) and ((1 shl L) - 1));
  while (L <= 16) and (Code > T.MaxCode[L]) do
  begin
    Inc(L);
    Code := Integer((Acc shr (Bits - L)) and ((1 shl L) - 1));
  end;
  if L > 16 then
  begin
    (* corrupt data: libjpeg returns 0 and goes on *)
    Dec(Bits, 16);
    Exit(0);
  end;
  Dec(Bits, L);
  Code := Code + T.ValOffset[L];
  if (Code < 0) or (Code > 255) then Exit(0);
  Result := T.Vals[Code];
end;

function Extend(V, S: Integer): Integer; inline;
begin
  if V < (1 shl (S - 1)) then Result := V - (1 shl S) + 1
  else Result := V;
end;

procedure TJpegDecoder.ProcessRestart;
var
  P, M: Integer;
begin
  Bits := 0;
  Acc := 0;
  if not MarkerHit then
  begin
    (* find the next marker *)
    P := Pos;
    while P < Len do
    begin
      if (D[P] = $FF) and (P + 1 < Len) and (D[P + 1] <> 0) and (D[P + 1] <> $FF) then Break;
      Inc(P);
    end;
    Pos := P;
    MarkerHit := P < Len;
  end;
  if MarkerHit and (Pos + 1 < Len) then
  begin
    M := D[Pos + 1];
    if (M >= $D0) and (M <= $D7) then
    begin
      Pos := Pos + 2;
      MarkerHit := False;
    end;
  end;
  ResetEntropy;
end;

procedure TJpegDecoder.DecodeBlockBaseline(var C: TJpegComp; Blk: PCoefBlock);
var
  S, R, K, RS: Integer;
  DC, AC: PHuffTable;
begin
  DC := @DCTab[C.Td];
  AC := @ACTab[C.Ta];
  S := DecodeHuff(DC^) and 31;
  if S > 16 then S := 16;
  if S > 0 then
    C.DCPred := C.DCPred + Extend(GetBits(S), S);
  Blk^[0] := SmallInt(C.DCPred);
  K := 1;
  while K < 64 do
  begin
    RS := DecodeHuff(AC^);
    R := RS shr 4;
    S := RS and 15;
    if S <> 0 then
    begin
      Inc(K, R);
      Blk^[ZigZag[K]] := SmallInt(Extend(GetBits(S), S));
      Inc(K);
    end
    else
    begin
      if R <> 15 then Break;
      Inc(K, 16);
    end;
  end;
end;

procedure TJpegDecoder.DecodeDCFirst(var C: TJpegComp; Blk: PCoefBlock);
var
  S: Integer;
begin
  S := DecodeHuff(DCTab[C.Td]) and 31;
  if S > 16 then S := 16;
  if S > 0 then
    C.DCPred := C.DCPred + Extend(GetBits(S), S);
  Blk^[0] := SmallInt(C.DCPred shl Al);
end;

procedure TJpegDecoder.DecodeDCRefine(Blk: PCoefBlock);
begin
  if GetBit <> 0 then Blk^[0] := SmallInt(Blk^[0] or (1 shl Al));
end;

procedure TJpegDecoder.DecodeACFirst(Blk: PCoefBlock);
var
  K, RS, R, S: Integer;
  T: PHuffTable;
begin
  if EobRun > 0 then
  begin
    Dec(EobRun);
    Exit;
  end;
  T := @ACTab[Comps[ScanComp[0]].Ta];
  K := Ss;
  while K <= Se do
  begin
    RS := DecodeHuff(T^);
    R := RS shr 4;
    S := RS and 15;
    if S <> 0 then
    begin
      Inc(K, R);
      Blk^[ZigZag[K]] := SmallInt(Extend(GetBits(S), S) * (1 shl Al));
    end
    else
    begin
      if R = 15 then
        Inc(K, 15)
      else
      begin
        EobRun := 1 shl R;
        if R > 0 then EobRun := EobRun + GetBits(R);
        Dec(EobRun);
        Break;
      end;
    end;
    Inc(K);
  end;
end;

procedure TJpegDecoder.DecodeACRefine(Blk: PCoefBlock);
var
  P1, M1, K, RS, R, S, Z: Integer;
  T: PHuffTable;
  Coef: SmallInt;
begin
  P1 := 1 shl Al;
  M1 := -1 * (1 shl Al);
  T := @ACTab[Comps[ScanComp[0]].Ta];
  K := Ss;
  if EobRun = 0 then
  begin
    while K <= Se do
    begin
      RS := DecodeHuff(T^);
      R := RS shr 4;
      S := RS and 15;
      if S <> 0 then
      begin
        (* S must be 1 *)
        if GetBit <> 0 then S := P1 else S := M1;
      end
      else if R <> 15 then
      begin
        EobRun := 1 shl R;
        if R > 0 then EobRun := EobRun + GetBits(R);
        Break;
      end;
      (* advance over already-nonzero coefficients, refining them, and
         over R zero ones *)
      repeat
        Z := ZigZag[K];
        Coef := Blk^[Z];
        if Coef <> 0 then
        begin
          if GetBit <> 0 then
            if (Coef and P1) = 0 then
            begin
              if Coef >= 0 then Blk^[Z] := SmallInt(Coef + P1)
              else Blk^[Z] := SmallInt(Coef + M1);
            end;
        end
        else
        begin
          Dec(R);
          if R < 0 then Break;
        end;
        Inc(K);
      until K > Se;
      if S <> 0 then
        Blk^[ZigZag[K]] := SmallInt(S);
      Inc(K);
    end;
  end;
  if EobRun > 0 then
  begin
    while K <= Se do
    begin
      Z := ZigZag[K];
      Coef := Blk^[Z];
      if Coef <> 0 then
        if GetBit <> 0 then
          if (Coef and P1) = 0 then
          begin
            if Coef >= 0 then Blk^[Z] := SmallInt(Coef + P1)
            else Blk^[Z] := SmallInt(Coef + M1);
          end;
      Inc(K);
    end;
    Dec(EobRun);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* IDCT: libjpeg 'islow' arithmetic                                       *)
(* ---------------------------------------------------------------------- *)

const
  CONST_BITS = 13;
  FIX_0_298631336 = 2446;
  FIX_0_390180644 = 3196;
  FIX_0_541196100 = 4433;
  FIX_0_765366865 = 6270;
  FIX_0_899976223 = 7373;
  FIX_1_175875602 = 9633;
  FIX_1_501321110 = 12299;
  FIX_1_847759065 = 15137;
  FIX_1_961570560 = 16069;
  FIX_2_053119869 = 16819;
  FIX_2_562915447 = 20995;
  FIX_3_072711026 = 25172;

function PutSample(X, Center, MaxV: Integer; Twelve: Boolean): Byte; inline;
begin
  X := X + Center;
  if X < 0 then X := 0 else if X > MaxV then X := MaxV;
  if Twelve then Result := Byte((X * 255 + 2047) div 4095)
  else Result := Byte(X);
end;

procedure IdctIslow(Blk: PCoefBlock; const Q: TQuantTable; Out0: PByte; Stride: Integer; Twelve: Boolean);
var
  WS: array[0..63] of Integer;
  I, Pass1, Shift1, Shift2, Center, MaxV, V: Integer;
  Tmp0, Tmp1, Tmp2, Tmp3, Tmp10, Tmp11, Tmp12, Tmp13, Z1, Z2, Z3, Z4, Z5, DCVal: Integer;
  O: PByte;
begin
  if Twelve then
  begin
    Pass1 := 1;
    Center := 2048;
    MaxV := 4095;
  end
  else
  begin
    Pass1 := 2;
    Center := 128;
    MaxV := 255;
  end;
  Shift1 := CONST_BITS - Pass1;
  Shift2 := CONST_BITS + Pass1 + 3;
  (* pass 1: columns *)
  for I := 0 to 7 do
  begin
    if (Blk^[8 + I] = 0) and (Blk^[16 + I] = 0) and (Blk^[24 + I] = 0) and (Blk^[32 + I] = 0) and
      (Blk^[40 + I] = 0) and (Blk^[48 + I] = 0) and (Blk^[56 + I] = 0) then
    begin
      DCVal := (Blk^[I] * Q[I]) * (1 shl Pass1);
      WS[I] := DCVal; WS[8 + I] := DCVal; WS[16 + I] := DCVal; WS[24 + I] := DCVal;
      WS[32 + I] := DCVal; WS[40 + I] := DCVal; WS[48 + I] := DCVal; WS[56 + I] := DCVal;
      Continue;
    end;
    Z2 := Blk^[16 + I] * Q[16 + I];
    Z3 := Blk^[48 + I] * Q[48 + I];
    Z1 := (Z2 + Z3) * FIX_0_541196100;
    Tmp2 := Z1 + Z3 * (-FIX_1_847759065);
    Tmp3 := Z1 + Z2 * FIX_0_765366865;
    Z2 := Blk^[I] * Q[I];
    Z3 := Blk^[32 + I] * Q[32 + I];
    Tmp0 := (Z2 + Z3) * (1 shl CONST_BITS);
    Tmp1 := (Z2 - Z3) * (1 shl CONST_BITS);
    Tmp10 := Tmp0 + Tmp3;
    Tmp13 := Tmp0 - Tmp3;
    Tmp11 := Tmp1 + Tmp2;
    Tmp12 := Tmp1 - Tmp2;
    Tmp0 := Blk^[56 + I] * Q[56 + I];
    Tmp1 := Blk^[40 + I] * Q[40 + I];
    Tmp2 := Blk^[24 + I] * Q[24 + I];
    Tmp3 := Blk^[8 + I] * Q[8 + I];
    Z1 := Tmp0 + Tmp3;
    Z2 := Tmp1 + Tmp2;
    Z3 := Tmp0 + Tmp2;
    Z4 := Tmp1 + Tmp3;
    Z5 := (Z3 + Z4) * FIX_1_175875602;
    Tmp0 := Tmp0 * FIX_0_298631336;
    Tmp1 := Tmp1 * FIX_2_053119869;
    Tmp2 := Tmp2 * FIX_3_072711026;
    Tmp3 := Tmp3 * FIX_1_501321110;
    Z1 := Z1 * (-FIX_0_899976223);
    Z2 := Z2 * (-FIX_2_562915447);
    Z3 := Z3 * (-FIX_1_961570560);
    Z4 := Z4 * (-FIX_0_390180644);
    Z3 := Z3 + Z5;
    Z4 := Z4 + Z5;
    Tmp0 := Tmp0 + Z1 + Z3;
    Tmp1 := Tmp1 + Z2 + Z4;
    Tmp2 := Tmp2 + Z2 + Z3;
    Tmp3 := Tmp3 + Z1 + Z4;
    V := 1 shl (Shift1 - 1);
    WS[I] := Sar(Tmp10 + Tmp3 + V, Shift1);
    WS[56 + I] := Sar(Tmp10 - Tmp3 + V, Shift1);
    WS[8 + I] := Sar(Tmp11 + Tmp2 + V, Shift1);
    WS[48 + I] := Sar(Tmp11 - Tmp2 + V, Shift1);
    WS[16 + I] := Sar(Tmp12 + Tmp1 + V, Shift1);
    WS[40 + I] := Sar(Tmp12 - Tmp1 + V, Shift1);
    WS[24 + I] := Sar(Tmp13 + Tmp0 + V, Shift1);
    WS[32 + I] := Sar(Tmp13 - Tmp0 + V, Shift1);
  end;
  (* pass 2: rows *)
  O := Out0;
  for I := 0 to 7 do
  begin
    Z2 := WS[I * 8 + 2];
    Z3 := WS[I * 8 + 6];
    Z1 := (Z2 + Z3) * FIX_0_541196100;
    Tmp2 := Z1 + Z3 * (-FIX_1_847759065);
    Tmp3 := Z1 + Z2 * FIX_0_765366865;
    Tmp0 := (WS[I * 8] + WS[I * 8 + 4]) * (1 shl CONST_BITS);
    Tmp1 := (WS[I * 8] - WS[I * 8 + 4]) * (1 shl CONST_BITS);
    Tmp10 := Tmp0 + Tmp3;
    Tmp13 := Tmp0 - Tmp3;
    Tmp11 := Tmp1 + Tmp2;
    Tmp12 := Tmp1 - Tmp2;
    Tmp0 := WS[I * 8 + 7];
    Tmp1 := WS[I * 8 + 5];
    Tmp2 := WS[I * 8 + 3];
    Tmp3 := WS[I * 8 + 1];
    Z1 := Tmp0 + Tmp3;
    Z2 := Tmp1 + Tmp2;
    Z3 := Tmp0 + Tmp2;
    Z4 := Tmp1 + Tmp3;
    Z5 := (Z3 + Z4) * FIX_1_175875602;
    Tmp0 := Tmp0 * FIX_0_298631336;
    Tmp1 := Tmp1 * FIX_2_053119869;
    Tmp2 := Tmp2 * FIX_3_072711026;
    Tmp3 := Tmp3 * FIX_1_501321110;
    Z1 := Z1 * (-FIX_0_899976223);
    Z2 := Z2 * (-FIX_2_562915447);
    Z3 := Z3 * (-FIX_1_961570560);
    Z4 := Z4 * (-FIX_0_390180644);
    Z3 := Z3 + Z5;
    Z4 := Z4 + Z5;
    Tmp0 := Tmp0 + Z1 + Z3;
    Tmp1 := Tmp1 + Z2 + Z4;
    Tmp2 := Tmp2 + Z2 + Z3;
    Tmp3 := Tmp3 + Z1 + Z4;
    V := 1 shl (Shift2 - 1);
    O[0] := PutSample(Sar(Tmp10 + Tmp3 + V, Shift2), Center, MaxV, Twelve);
    O[7] := PutSample(Sar(Tmp10 - Tmp3 + V, Shift2), Center, MaxV, Twelve);
    O[1] := PutSample(Sar(Tmp11 + Tmp2 + V, Shift2), Center, MaxV, Twelve);
    O[6] := PutSample(Sar(Tmp11 - Tmp2 + V, Shift2), Center, MaxV, Twelve);
    O[2] := PutSample(Sar(Tmp12 + Tmp1 + V, Shift2), Center, MaxV, Twelve);
    O[5] := PutSample(Sar(Tmp12 - Tmp1 + V, Shift2), Center, MaxV, Twelve);
    O[3] := PutSample(Sar(Tmp13 + Tmp0 + V, Shift2), Center, MaxV, Twelve);
    O[4] := PutSample(Sar(Tmp13 - Tmp0 + V, Shift2), Center, MaxV, Twelve);
    Inc(O, Stride);
  end;
end;

procedure TJpegDecoder.LatchQuant(CI: Integer);
begin
  with Comps[CI] do
    if not Latched then
    begin
      if not QDefined[Tq] then Fail('missing quantization table');
      Quant := Self.Quant[Tq];
      Latched := True;
    end;
end;

procedure TJpegDecoder.IdctBlock(var C: TJpegComp; Blk: PCoefBlock; BX, BY: Integer);
var
  Stride: Integer;
begin
  if Length(C.Plane) = 0 then
  begin
    SetLength(C.Plane, Int64(C.BW) * 8 * C.BH * 8);
    FillChar(C.Plane[0], Length(C.Plane), 128);
  end;
  Stride := C.BW * 8;
  IdctIslow(Blk, C.Quant, @C.Plane[(BY * 8) * Stride + BX * 8], Stride, Info.Precision = 12);
end;

(* ---------------------------------------------------------------------- *)
(* scans                                                                  *)
(* ---------------------------------------------------------------------- *)

procedure TJpegDecoder.ReadSOS;
var
  L, N, I, J, Id, T: Integer;
  Found: Boolean;
begin
  if not FrameDone then Fail('scan before the frame header');
  L := Word2;
  N := Byte1;
  if (N < 1) or (N > 4) or (L <> 6 + 2 * N) then Fail('bad scan header');
  ScanN := N;
  for I := 0 to N - 1 do
  begin
    Id := Byte1;
    T := Byte1;
    Found := False;
    for J := 0 to NComp - 1 do
      if Comps[J].Id = Id then
      begin
        ScanComp[I] := J;
        Comps[J].Td := T shr 4;
        Comps[J].Ta := T and 15;
        if (Comps[J].Td > 3) or (Comps[J].Ta > 3) then Fail('bad scan header');
        Found := True;
        Break;
      end;
    if not Found then Fail('scan names an unknown component');
  end;
  Ss := Byte1;
  Se := Byte1;
  J := Byte1;
  Ah := J shr 4;
  Al := J and 15;
  if Info.Progressive then
  begin
    if (Ss > 63) or (Se > 63) or (Ss > Se) or (Ah > 13) or (Al > 13) then Fail('bad progressive scan');
    if (Ss = 0) and (Se <> 0) then Fail('bad progressive scan');
    if (Ss > 0) and (N <> 1) then Fail('bad progressive scan');
  end
  else
  begin
    Ss := 0;
    Se := 63;
    Ah := 0;
    Al := 0;
  end;
  (* the tables this scan needs *)
  for I := 0 to N - 1 do
    with Comps[ScanComp[I]] do
    begin
      if (Ss = 0) and (Ah = 0) and not DCTab[Td].Defined then Fail('missing Huffman table');
      if (Se > 0) and not ACTab[Ta].Defined then Fail('missing Huffman table');
      Self.LatchQuant(ScanComp[I]);
    end;
end;

procedure TJpegDecoder.DecodeMcuBlock(CI: Integer; BX, BY: Integer);
var
  Blk: TCoefBlock;
  P: PCoefBlock;
begin
  with Comps[CI] do
  begin
    if Info.Progressive then
    begin
      P := @Coefs[(Int64(BY) * BW + BX) * 64];
      if Ss = 0 then
      begin
        if Ah = 0 then DecodeDCFirst(Comps[CI], P) else DecodeDCRefine(P);
      end
      else if Ah = 0 then
        DecodeACFirst(P)
      else
        DecodeACRefine(P);
    end
    else
    begin
      FillChar(Blk, SizeOf(Blk), 0);
      DecodeBlockBaseline(Comps[CI], @Blk);
      IdctBlock(Comps[CI], @Blk, BX, BY);
    end;
  end;
end;

procedure TJpegDecoder.DecodeScan;
var
  I, CI, MX, MY, X, Y, NX, NY, McuCount, Total, Restart: Integer;
begin
  for I := 0 to ScanN - 1 do
    with Comps[ScanComp[I]] do
      if Info.Progressive and (Length(Coefs) = 0) then
      begin
        SetLength(Coefs, Int64(BW) * BH * 64);
        if Length(Coefs) > 0 then FillChar(Coefs[0], Length(Coefs) * SizeOf(SmallInt), 0);
      end;
  MarkerHit := False;
  ResetEntropy;
  Restart := Info.RestartInterval;
  McuCount := 0;
  if ScanN = 1 then
  begin
    CI := ScanComp[0];
    NX := (Comps[CI].CW + 7) div 8;
    NY := (Comps[CI].CH + 7) div 8;
    Total := NX * NY;
    for Y := 0 to NY - 1 do
      for X := 0 to NX - 1 do
      begin
        if (Restart > 0) and (McuCount > 0) and (McuCount mod Restart = 0) then ProcessRestart;
        DecodeMcuBlock(CI, X, Y);
        Inc(McuCount);
      end;
  end
  else
  begin
    Total := McusX * McusY;
    for MY := 0 to McusY - 1 do
      for MX := 0 to McusX - 1 do
      begin
        if (Restart > 0) and (McuCount > 0) and (McuCount mod Restart = 0) then ProcessRestart;
        for I := 0 to ScanN - 1 do
        begin
          CI := ScanComp[I];
          for Y := 0 to Comps[CI].V - 1 do
            for X := 0 to Comps[CI].H - 1 do
              DecodeMcuBlock(CI, MX * Comps[CI].H + X, MY * Comps[CI].V + Y);
        end;
        Inc(McuCount);
      end;
  end;
  AnyScan := Total > 0;
  (* the next marker follows: leave Pos at or before it *)
  Bits := 0;
end;

procedure TJpegDecoder.FinishProgressive;
var
  CI, BX, BY: Integer;
begin
  for CI := 0 to NComp - 1 do
    with Comps[CI] do
    begin
      if Length(Coefs) = 0 then Continue;
      for BY := 0 to BH - 1 do
        for BX := 0 to BW - 1 do
          IdctBlock(Comps[CI], @Coefs[(Int64(BY) * BW + BX) * 64], BX, BY);
      SetLength(Coefs, 0);
    end;
end;

(* ---------------------------------------------------------------------- *)
(* upsampling and colour conversion                                       *)
(* ---------------------------------------------------------------------- *)

type
  TUpKind = (ukFull, ukH2V1Fancy, ukH1V2Fancy, ukH2V2Fancy, ukInt);

procedure UpsampleRow(const C: TJpegComp; Kind: TUpKind; HF, VF, Y, W: Integer; Dst: PByte);
var
  Stride, IY, Ny, X, N, This, Next, Last, Inv, Bias: Integer;
  R0, R1: PByte;
begin
  Stride := C.BW * 8;
  case Kind of
    ukFull:
      Move(C.Plane[Y * Stride], Dst^, W);
    ukH2V1Fancy:
      begin
        R0 := @C.Plane[Y * Stride];
        N := C.CW;
        (* as libjpeg h2v1_fancy_upsample over downsampled_width samples *)
        Inv := R0[0];
        Dst[0] := Inv;
        if 1 < W then Dst[1] := (Inv * 3 + R0[1] + 2) shr 2;
        for X := 1 to N - 2 do
        begin
          Inv := R0[X] * 3;
          if 2 * X < W then Dst[2 * X] := (Inv + R0[X - 1] + 1) shr 2;
          if 2 * X + 1 < W then Dst[2 * X + 1] := (Inv + R0[X + 1] + 2) shr 2;
        end;
        Inv := R0[N - 1];
        if 2 * (N - 1) < W then Dst[2 * (N - 1)] := (Inv * 3 + R0[N - 2] + 1) shr 2;
        if 2 * N - 1 < W then Dst[2 * N - 1] := Inv;
      end;
    ukH1V2Fancy:
      begin
        IY := Y shr 1;
        if Y and 1 = 0 then
        begin
          Ny := IY - 1;
          Bias := 1;
        end
        else
        begin
          Ny := IY + 1;
          Bias := 2;
        end;
        if Ny < 0 then Ny := 0;
        if Ny > C.CH - 1 then Ny := C.CH - 1;
        R0 := @C.Plane[IY * Stride];
        R1 := @C.Plane[Ny * Stride];
        for X := 0 to W - 1 do
          Dst[X] := (R0[X] * 3 + R1[X] + Bias) shr 2;
      end;
    ukH2V2Fancy:
      begin
        IY := Y shr 1;
        if Y and 1 = 0 then Ny := IY - 1 else Ny := IY + 1;
        if Ny < 0 then Ny := 0;
        if Ny > C.CH - 1 then Ny := C.CH - 1;
        R0 := @C.Plane[IY * Stride];
        R1 := @C.Plane[Ny * Stride];
        N := C.CW;
        This := R0[0] * 3 + R1[0];
        Next := R0[1] * 3 + R1[1];
        Dst[0] := (This * 4 + 8) shr 4;
        if 1 < W then Dst[1] := (This * 3 + Next + 7) shr 4;
        Last := This;
        This := Next;
        for X := 1 to N - 2 do
        begin
          Next := R0[X + 1] * 3 + R1[X + 1];
          if 2 * X < W then Dst[2 * X] := (This * 3 + Last + 8) shr 4;
          if 2 * X + 1 < W then Dst[2 * X + 1] := (This * 3 + Next + 7) shr 4;
          Last := This;
          This := Next;
        end;
        if 2 * (N - 1) < W then Dst[2 * (N - 1)] := (This * 3 + Last + 8) shr 4;
        if 2 * N - 1 < W then Dst[2 * N - 1] := (This * 4 + 7) shr 4;
      end;
    ukInt:
      begin
        IY := Y div VF;
        if IY > C.BH * 8 - 1 then IY := C.BH * 8 - 1;
        R0 := @C.Plane[IY * Stride];
        for X := 0 to W - 1 do
        begin
          N := X div HF;
          if N > Stride - 1 then N := Stride - 1;
          Dst[X] := R0[N];
        end;
      end;
  end;
end;

var
  YccReady: Boolean = False;
  CrR, CbB, CrG, CbG: array[0..255] of Integer;

procedure InitYcc;
var
  I, X: Integer;
begin
  if YccReady then Exit;
  for I := 0 to 255 do
  begin
    X := I - 128;
    CrR[I] := Sar(91881 * X + 32768, 16);     (* FIX(1.40200) *)
    CbB[I] := Sar(116130 * X + 32768, 16);    (* FIX(1.77200) *)
    CrG[I] := -46802 * X;                     (* -FIX(0.71414) *)
    CbG[I] := -22554 * X + 32768;             (* -FIX(0.34414), + ONE_HALF *)
  end;
  YccReady := True;
end;

procedure TJpegDecoder.Output(out Samples: TBytes);
var
  Kind: array[0..3] of TUpKind;
  HF, VF: array[0..3] of Integer;
  Rows: array[0..3] of TBytes;
  CI, W, H, Y, X, NOut, Yv, Cb, Cr: Integer;
  O: PByte;
begin
  W := Info.Width;
  H := Info.Height;
  for CI := 0 to NComp - 1 do
    with Comps[CI] do
    begin
      if Length(Plane) = 0 then
      begin
        (* a component that no scan delivered *)
        SetLength(Plane, Int64(BW) * 8 * BH * 8);
        FillChar(Plane[0], Length(Plane), 128);
      end;
      HF[CI] := 1;
      VF[CI] := 1;
      if (H = HMax) and (V = VMax) then Kind[CI] := ukFull
      else if (H * 2 = HMax) and (V = VMax) and (CW > 2) then Kind[CI] := ukH2V1Fancy
      else if (H = HMax) and (V * 2 = VMax) then Kind[CI] := ukH1V2Fancy
      else if (H * 2 = HMax) and (V * 2 = VMax) and (CW > 2) then Kind[CI] := ukH2V2Fancy
      else
      begin
        Kind[CI] := ukInt;
        (* fractional ratios (libjpeg refuses them) use the nearest integer one *)
        HF[CI] := Max(1, HMax div H);
        VF[CI] := Max(1, VMax div V);
      end;
      SetLength(Rows[CI], W + 16);
    end;
  if NComp = 3 then NOut := 3 else NOut := NComp;
  SetLength(Samples, Int64(W) * H * NOut);
  for Y := 0 to H - 1 do
  begin
    for CI := 0 to NComp - 1 do
      UpsampleRow(Comps[CI], Kind[CI], HF[CI], VF[CI], Y, W, @Rows[CI][0]);
    O := @Samples[Int64(Y) * W * NOut];
    case Info.Color of
      jcGray:
        Move(Rows[0][0], O^, W);
      jcRGB:
        for X := 0 to W - 1 do
        begin
          O[0] := Rows[0][X]; O[1] := Rows[1][X]; O[2] := Rows[2][X];
          Inc(O, 3);
        end;
      jcYCbCr:
        for X := 0 to W - 1 do
        begin
          Yv := Rows[0][X]; Cb := Rows[1][X]; Cr := Rows[2][X];
          O[0] := Clamp255(Yv + CrR[Cr]);
          O[1] := Clamp255(Yv + Sar(CbG[Cb] + CrG[Cr], 16));
          O[2] := Clamp255(Yv + CbB[Cb]);
          Inc(O, 3);
        end;
      jcCMYK:
        for X := 0 to W - 1 do
        begin
          O[0] := Rows[0][X]; O[1] := Rows[1][X]; O[2] := Rows[2][X]; O[3] := Rows[3][X];
          Inc(O, 4);
        end;
      jcYCCK:
        for X := 0 to W - 1 do
        begin
          Yv := Rows[0][X]; Cb := Rows[1][X]; Cr := Rows[2][X];
          O[0] := 255 - Clamp255(Yv + CrR[Cr]);
          O[1] := 255 - Clamp255(Yv + Sar(CbG[Cb] + CrG[Cr], 16));
          O[2] := 255 - Clamp255(Yv + CbB[Cb]);
          O[3] := Rows[3][X];
          Inc(O, 4);
        end;
    end;
  end;
end;

procedure TJpegDecoder.Decode(out AInfo: TJpegInfo; out Samples: TBytes);
var
  M: Integer;
begin
  Samples := nil;
  if not ParseHeader then Fail('not a JPEG file or no frame header');
  ChooseColor;
  while True do
  begin
    M := NextMarker;
    case M of
      -1, $D9: Break;
      $DA:
        begin
          ReadSOS;
          DecodeScan;
        end;
      $C4: ReadDHT;
      $DB: ReadDQT;
      $DD: ReadDRI;
      $C0..$C3, $C5..$C7, $C9..$CB, $CD..$CF: Fail('more than one frame');
      $E0..$EF: ReadApp(M);
      $D0..$D7, $01: ;
    else
      SkipSegment;
    end;
  end;
  if not AnyScan then Fail('no image data');
  ChooseColor;   (* an Adobe marker may follow the frame header *)
  if Info.Progressive then FinishProgressive;
  Output(Samples);
  AInfo := Info;
end;

(* ---------------------------------------------------------------------- *)

function JpegReadInfo(const Data: TBytes; out Info: TJpegInfo): Boolean;
var
  Dec: TJpegDecoder;
  M: Integer;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.AdobeTransform := -1;
  Result := False;
  Dec := TJpegDecoder.Create(Data);
  try
    try
      if Dec.ParseHeader then
        (* an Adobe marker may come after SOF: look until the first scan *)
        while True do
        begin
          M := Dec.NextMarker;
          if (M = -1) or (M = $DA) or (M = $D9) then Break;
          if (M >= $E0) and (M <= $EF) then Dec.ReadApp(M)
          else if M = $DD then Dec.ReadDRI
          else if not ((M >= $D0) and (M <= $D7)) and (M <> 1) then Dec.SkipSegment;
        end;
    except
      on E: EJpegDec do ; (* what was read so far counts *)
    end;
    if Dec.FrameDone then
    begin
      Dec.ChooseColor;
      Info := Dec.Info;
      Result := True;
    end;
  finally
    Dec.Free;
  end;
end;

function JpegIsFourComponent(const Data: TBytes): Boolean;
var
  Info: TJpegInfo;
begin
  Result := JpegReadInfo(Data, Info) and (Info.Components = 4);
end;

procedure JpegDecode(const Data: TBytes; out Info: TJpegInfo; out Samples: TBytes);
begin
  JpegDecode(Data, jcUnknown, Info, Samples);
end;

procedure JpegDecode(const Data: TBytes; ForceColor: TJpegColor; out Info: TJpegInfo;
  out Samples: TBytes);
var
  Dec: TJpegDecoder;
begin
  Dec := TJpegDecoder.Create(Data);
  try
    Dec.ForceColor := ForceColor;
    Dec.Decode(Info, Samples);
  finally
    Dec.Free;
  end;
end;

function JpegMergeTables(const Tables, Data: TBytes): TBytes;
var
  TL, DOfs: Integer;
begin
  Result := nil;
  if Length(Tables) < 4 then
  begin
    Result := Copy(Data, 0, Length(Data));
    Exit;
  end;
  (* tables without their EOI, then the image stream without its SOI *)
  TL := Length(Tables);
  if (Tables[TL - 2] = $FF) and (Tables[TL - 1] = $D9) then Dec(TL, 2);
  DOfs := 0;
  if (Length(Data) >= 2) and (Data[0] = $FF) and (Data[1] = $D8) then DOfs := 2;
  SetLength(Result, TL + Length(Data) - DOfs);
  Move(Tables[0], Result[0], TL);
  if Length(Data) > DOfs then Move(Data[DOfs], Result[TL], Length(Data) - DOfs);
end;

function JpegDecodeRaster(const Data: TBytes): TRaster;
var
  Info: TJpegInfo;
  S: TBytes;
  I, N, C, M, Y, K: Integer;
  P: PPixel;
begin
  JpegDecode(Data, Info, S);
  Result := TRaster.Create(Info.Width, Info.Height);
  N := Info.Width * Info.Height;
  P := @Result.Data[0];
  for I := 0 to N - 1 do
  begin
    case Info.Color of
      jcGray:
        begin
          P^.R := S[I]; P^.G := S[I]; P^.B := S[I];
        end;
      jcRGB, jcYCbCr:
        begin
          P^.R := S[I * 3]; P^.G := S[I * 3 + 1]; P^.B := S[I * 3 + 2];
        end;
    else
      begin
        C := S[I * 4]; M := S[I * 4 + 1]; Y := S[I * 4 + 2]; K := S[I * 4 + 3];
        if Info.Inverted then
        begin
          (* stored inverted: the value is 255 - ink *)
          P^.R := (C * K + 127) div 255; P^.G := (M * K + 127) div 255; P^.B := (Y * K + 127) div 255;
        end
        else
        begin
          P^.R := ((255 - C) * (255 - K) + 127) div 255;
          P^.G := ((255 - M) * (255 - K) + 127) div 255;
          P^.B := ((255 - Y) * (255 - K) + 127) div 255;
        end;
      end;
    end;
    P^.A := 255;
    Inc(P);
  end;
end;

initialization
  InitYcc;   (* before any thread decodes *)
end.
