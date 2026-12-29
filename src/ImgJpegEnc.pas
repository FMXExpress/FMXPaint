unit ImgJpegEnc;

(*
  FMXPaint - small baseline JPEG (JFIF) encoder in pure Pascal.

  Written from ITU-T T.81 (the JPEG standard): 8-bit baseline sequential
  DCT, the example Huffman tables and quantisation tables of Annex K scaled
  by the usual IJG quality formula, YCbCr per JFIF (or one grey component).
  Chroma is either full resolution (4:4:4) or 2x2 subsampled (4:2:0).

  It exists so that the engine can write DCT-compressed data on its own
  (PDF export with JPEG compression, batch processing under FPC) without the
  FMX codecs. Alpha is ignored: callers flatten first when they need to.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore;

(* Quality 1..100. Subsample: 4:2:0 chroma (ignored for Gray).
   Gray: one luminance component (DeviceGray in PDF terms). *)
function EncodeJpeg(R: TRaster; Quality: Integer; Subsample: Boolean = True;
  Gray: Boolean = False; DPI: Integer = 0): TBytes;
(* True when every pixel has R = G = B *)
function RasterIsGray(R: TRaster): Boolean;

implementation

const
  (* zig-zag order: index in the coefficient sequence -> natural index *)
  ZigZag: array[0..63] of Byte = (
     0,  1,  8, 16,  9,  2,  3, 10, 17, 24, 32, 25, 18, 11,  4,  5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13,  6,  7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63);

  (* Annex K.1, natural order *)
  StdLumQ: array[0..63] of Byte = (
    16, 11, 10, 16, 24, 40, 51, 61,
    12, 12, 14, 19, 26, 58, 60, 55,
    14, 13, 16, 24, 40, 57, 69, 56,
    14, 17, 22, 29, 51, 87, 80, 62,
    18, 22, 37, 56, 68, 109, 103, 77,
    24, 35, 55, 64, 81, 104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103, 99);
  StdChrQ: array[0..63] of Byte = (
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99);

  (* Annex K.3 Huffman tables: counts per code length 1..16, then values *)
  DcLumBits: array[0..15] of Byte = (0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0);
  DcLumVal: array[0..11] of Byte = (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11);
  DcChrBits: array[0..15] of Byte = (0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0);
  DcChrVal: array[0..11] of Byte = (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11);
  AcLumBits: array[0..15] of Byte = (0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, $7D);
  AcLumVal: array[0..161] of Byte = (
    $01, $02, $03, $00, $04, $11, $05, $12, $21, $31, $41, $06, $13, $51, $61, $07,
    $22, $71, $14, $32, $81, $91, $A1, $08, $23, $42, $B1, $C1, $15, $52, $D1, $F0,
    $24, $33, $62, $72, $82, $09, $0A, $16, $17, $18, $19, $1A, $25, $26, $27, $28,
    $29, $2A, $34, $35, $36, $37, $38, $39, $3A, $43, $44, $45, $46, $47, $48, $49,
    $4A, $53, $54, $55, $56, $57, $58, $59, $5A, $63, $64, $65, $66, $67, $68, $69,
    $6A, $73, $74, $75, $76, $77, $78, $79, $7A, $83, $84, $85, $86, $87, $88, $89,
    $8A, $92, $93, $94, $95, $96, $97, $98, $99, $9A, $A2, $A3, $A4, $A5, $A6, $A7,
    $A8, $A9, $AA, $B2, $B3, $B4, $B5, $B6, $B7, $B8, $B9, $BA, $C2, $C3, $C4, $C5,
    $C6, $C7, $C8, $C9, $CA, $D2, $D3, $D4, $D5, $D6, $D7, $D8, $D9, $DA, $E1, $E2,
    $E3, $E4, $E5, $E6, $E7, $E8, $E9, $EA, $F1, $F2, $F3, $F4, $F5, $F6, $F7, $F8,
    $F9, $FA);
  AcChrBits: array[0..15] of Byte = (0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, $77);
  AcChrVal: array[0..161] of Byte = (
    $00, $01, $02, $03, $11, $04, $05, $21, $31, $06, $12, $41, $51, $07, $61, $71,
    $13, $22, $32, $81, $08, $14, $42, $91, $A1, $B1, $C1, $09, $23, $33, $52, $F0,
    $15, $62, $72, $D1, $0A, $16, $24, $34, $E1, $25, $F1, $17, $18, $19, $1A, $26,
    $27, $28, $29, $2A, $35, $36, $37, $38, $39, $3A, $43, $44, $45, $46, $47, $48,
    $49, $4A, $53, $54, $55, $56, $57, $58, $59, $5A, $63, $64, $65, $66, $67, $68,
    $69, $6A, $73, $74, $75, $76, $77, $78, $79, $7A, $82, $83, $84, $85, $86, $87,
    $88, $89, $8A, $92, $93, $94, $95, $96, $97, $98, $99, $9A, $A2, $A3, $A4, $A5,
    $A6, $A7, $A8, $A9, $AA, $B2, $B3, $B4, $B5, $B6, $B7, $B8, $B9, $BA, $C2, $C3,
    $C4, $C5, $C6, $C7, $C8, $C9, $CA, $D2, $D3, $D4, $D5, $D6, $D7, $D8, $D9, $DA,
    $E2, $E3, $E4, $E5, $E6, $E7, $E8, $E9, $EA, $F2, $F3, $F4, $F5, $F6, $F7, $F8,
    $F9, $FA);

type
  THuffCode = record
    Code: array[0..255] of Word;
    Len: array[0..255] of Byte;
  end;
  TQuant = array[0..63] of Integer;   (* natural order *)
  TBlock = array[0..63] of Single;
  TCoefs = array[0..63] of Integer;

  TJpegWriter = record
    Buf: TBytes;
    Len: Integer;
    BitBuf: Cardinal;
    BitCnt: Integer;
  end;

var
  CosTab: array[0..7, 0..7] of Single; (* CosTab[x, u] = C(u)/2 * cos((2x+1)u pi/16) *)
  TabReady: Boolean = False;

procedure InitTables;
var
  X, U: Integer;
  C: Double;
begin
  if TabReady then Exit;
  for X := 0 to 7 do
    for U := 0 to 7 do
    begin
      if U = 0 then C := Sqrt(0.5) else C := 1;
      CosTab[X, U] := C / 2 * Cos((2 * X + 1) * U * Pi / 16);
    end;
  TabReady := True;
end;

procedure BuildHuff(const Bits: array of Byte; const Vals: array of Byte; out H: THuffCode);
var
  L, I, K: Integer;
  Code: Cardinal;
begin
  FillChar(H, SizeOf(H), 0);
  Code := 0;
  K := 0;
  for L := 1 to 16 do
  begin
    for I := 0 to Bits[L - 1] - 1 do
    begin
      H.Code[Vals[K]] := Code;
      H.Len[Vals[K]] := L;
      Inc(Code);
      Inc(K);
    end;
    Code := Code shl 1;
  end;
end;

procedure ScaleQuant(const Std: array of Byte; Quality: Integer; out Q: TQuant);
var
  I, S, V: Integer;
begin
  Quality := EnsureRange(Quality, 1, 100);
  if Quality < 50 then S := 5000 div Quality else S := 200 - Quality * 2;
  for I := 0 to 63 do
  begin
    V := (Std[I] * S + 50) div 100;
    Q[I] := EnsureRange(V, 1, 255);
  end;
end;

procedure PutByte(var W: TJpegWriter; B: Byte);
begin
  if W.Len >= Length(W.Buf) then SetLength(W.Buf, Length(W.Buf) * 2 + 4096);
  W.Buf[W.Len] := B;
  Inc(W.Len);
end;

procedure PutWord(var W: TJpegWriter; V: Integer);
begin
  PutByte(W, (V shr 8) and $FF);
  PutByte(W, V and $FF);
end;

procedure PutBits(var W: TJpegWriter; Code: Cardinal; Len: Integer);
var
  B: Byte;
begin
  if Len = 0 then Exit;
  W.BitBuf := (W.BitBuf shl Len) or (Code and ((Cardinal(1) shl Len) - 1));
  Inc(W.BitCnt, Len);
  while W.BitCnt >= 8 do
  begin
    B := (W.BitBuf shr (W.BitCnt - 8)) and $FF;
    PutByte(W, B);
    if B = $FF then PutByte(W, 0);
    Dec(W.BitCnt, 8);
  end;
  W.BitBuf := W.BitBuf and ((Cardinal(1) shl W.BitCnt) - 1);
end;

procedure FlushBits(var W: TJpegWriter);
begin
  if W.BitCnt > 0 then PutBits(W, $7F, 8 - W.BitCnt);
end;

procedure WriteDQT(var W: TJpegWriter; Id: Integer; const Q: TQuant);
var
  I: Integer;
begin
  PutWord(W, $FFDB);
  PutWord(W, 67);
  PutByte(W, Id);
  for I := 0 to 63 do PutByte(W, Q[ZigZag[I]]);
end;

procedure WriteDHT(var W: TJpegWriter; Cls, Id: Integer; const Bits: array of Byte;
  const Vals: array of Byte);
var
  I, N: Integer;
begin
  N := 0;
  for I := 0 to 15 do Inc(N, Bits[I]);
  PutWord(W, $FFC4);
  PutWord(W, 2 + 1 + 16 + N);
  PutByte(W, (Cls shl 4) or Id);
  for I := 0 to 15 do PutByte(W, Bits[I]);
  for I := 0 to N - 1 do PutByte(W, Vals[I]);
end;

(* forward DCT of a level-shifted block, then quantisation *)
procedure FDCTQuant(const Blk: TBlock; const Q: TQuant; out C: TCoefs);
var
  Tmp: TBlock;
  X, Y, U, V: Integer;
  S: Single;
begin
  (* rows *)
  for Y := 0 to 7 do
    for U := 0 to 7 do
    begin
      S := 0;
      for X := 0 to 7 do S := S + Blk[Y * 8 + X] * CosTab[X, U];
      Tmp[Y * 8 + U] := S;
    end;
  (* columns *)
  for U := 0 to 7 do
    for V := 0 to 7 do
    begin
      S := 0;
      for Y := 0 to 7 do S := S + Tmp[Y * 8 + U] * CosTab[Y, V];
      C[V * 8 + U] := Round(S / Q[V * 8 + U]);
    end;
end;

function BitSize(V: Integer): Integer;
begin
  if V < 0 then V := -V;
  Result := 0;
  while V > 0 do
  begin
    Inc(Result);
    V := V shr 1;
  end;
end;

procedure EncodeBlock(var W: TJpegWriter; const C: TCoefs; var PrevDC: Integer;
  const DC, AC: THuffCode);
var
  Diff, S, I, Run, V: Integer;
begin
  Diff := C[0] - PrevDC;
  PrevDC := C[0];
  S := BitSize(Diff);
  PutBits(W, DC.Code[S], DC.Len[S]);
  if S > 0 then
  begin
    if Diff < 0 then Diff := Diff + (1 shl S) - 1;
    PutBits(W, Cardinal(Diff), S);
  end;
  Run := 0;
  for I := 1 to 63 do
  begin
    V := C[ZigZag[I]];
    if V = 0 then
    begin
      Inc(Run);
      Continue;
    end;
    while Run > 15 do
    begin
      PutBits(W, AC.Code[$F0], AC.Len[$F0]);
      Dec(Run, 16);
    end;
    S := BitSize(V);
    if S > 10 then S := 10; (* cannot happen for 8-bit data; keeps tables valid *)
    PutBits(W, AC.Code[(Run shl 4) or S], AC.Len[(Run shl 4) or S]);
    if V < 0 then V := V + (1 shl S) - 1;
    PutBits(W, Cardinal(V), S);
    Run := 0;
  end;
  if Run > 0 then PutBits(W, AC.Code[0], AC.Len[0]);
end;

function RasterIsGray(R: TRaster): Boolean;
var
  X, Y: Integer;
  P: PPixel;
begin
  Result := False;
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if (P^.R <> P^.G) or (P^.G <> P^.B) then Exit;
      Inc(P);
    end;
  end;
  Result := True;
end;

function EncodeJpeg(R: TRaster; Quality: Integer; Subsample: Boolean; Gray: Boolean;
  DPI: Integer): TBytes;
var
  W: TJpegWriter;
  QL, QC: TQuant;
  HDcL, HAcL, HDcC, HAcC: THuffCode;
  NComp, MW, MH, MX, MY, BX, BY, X, Y, SX, SY, PX, PY, I, J, K: Integer;
  PrevY, PrevCb, PrevCr: Integer;
  YP, CbP, CrP: array of Single; (* full-res planes, padded to MCU size *)
  PW, PH: Integer;
  Blk: TBlock;
  C: TCoefs;
  P: TPixel;
  RF, GF, BF: Single;
begin
  InitTables;
  if (R.Width < 1) or (R.Height < 1) or (R.Width > 65535) or (R.Height > 65535) then
    raise Exception.Create('JPEG: invalid image size');
  if Gray then
  begin
    NComp := 1;
    Subsample := False;
  end
  else
    NComp := 3;
  if Subsample then
  begin
    MW := 16; MH := 16;
  end
  else
  begin
    MW := 8; MH := 8;
  end;
  PW := ((R.Width + MW - 1) div MW) * MW;
  PH := ((R.Height + MH - 1) div MH) * MH;
  SetLength(YP, PW * PH);
  if NComp = 3 then
  begin
    SetLength(CbP, PW * PH);
    SetLength(CrP, PW * PH);
  end;
  (* colour conversion, edge pixels replicated into the padding *)
  for Y := 0 to PH - 1 do
  begin
    SY := Min(Y, R.Height - 1);
    for X := 0 to PW - 1 do
    begin
      SX := Min(X, R.Width - 1);
      P := R.PixelPtr(SX, SY)^;
      RF := P.R; GF := P.G; BF := P.B;
      YP[Y * PW + X] := 0.299 * RF + 0.587 * GF + 0.114 * BF - 128;
      if NComp = 3 then
      begin
        CbP[Y * PW + X] := -0.168736 * RF - 0.331264 * GF + 0.5 * BF;
        CrP[Y * PW + X] := 0.5 * RF - 0.418688 * GF - 0.081312 * BF;
      end;
    end;
  end;

  ScaleQuant(StdLumQ, Quality, QL);
  ScaleQuant(StdChrQ, Quality, QC);
  BuildHuff(DcLumBits, DcLumVal, HDcL);
  BuildHuff(AcLumBits, AcLumVal, HAcL);
  BuildHuff(DcChrBits, DcChrVal, HDcC);
  BuildHuff(AcChrBits, AcChrVal, HAcC);

  W.Len := 0;
  W.BitBuf := 0;
  W.BitCnt := 0;
  SetLength(W.Buf, 4096 + R.Width * R.Height div 2);
  PutWord(W, $FFD8);
  (* JFIF APP0 *)
  PutWord(W, $FFE0);
  PutWord(W, 16);
  PutByte(W, Ord('J')); PutByte(W, Ord('F')); PutByte(W, Ord('I')); PutByte(W, Ord('F')); PutByte(W, 0);
  PutByte(W, 1); PutByte(W, 1);
  if (DPI > 0) and (DPI < 65536) then
  begin
    PutByte(W, 1);
    PutWord(W, DPI);
    PutWord(W, DPI);
  end
  else
  begin
    PutByte(W, 0);
    PutWord(W, 1);
    PutWord(W, 1);
  end;
  PutByte(W, 0); PutByte(W, 0);
  WriteDQT(W, 0, QL);
  if NComp = 3 then WriteDQT(W, 1, QC);
  (* SOF0 *)
  PutWord(W, $FFC0);
  PutWord(W, 8 + 3 * NComp);
  PutByte(W, 8);
  PutWord(W, R.Height);
  PutWord(W, R.Width);
  PutByte(W, NComp);
  if Subsample then
  begin
    PutByte(W, 1); PutByte(W, $22); PutByte(W, 0);
  end
  else
  begin
    PutByte(W, 1); PutByte(W, $11); PutByte(W, 0);
  end;
  if NComp = 3 then
  begin
    PutByte(W, 2); PutByte(W, $11); PutByte(W, 1);
    PutByte(W, 3); PutByte(W, $11); PutByte(W, 1);
  end;
  WriteDHT(W, 0, 0, DcLumBits, DcLumVal);
  WriteDHT(W, 1, 0, AcLumBits, AcLumVal);
  if NComp = 3 then
  begin
    WriteDHT(W, 0, 1, DcChrBits, DcChrVal);
    WriteDHT(W, 1, 1, AcChrBits, AcChrVal);
  end;
  (* SOS *)
  PutWord(W, $FFDA);
  PutWord(W, 6 + 2 * NComp);
  PutByte(W, NComp);
  PutByte(W, 1); PutByte(W, $00);
  if NComp = 3 then
  begin
    PutByte(W, 2); PutByte(W, $11);
    PutByte(W, 3); PutByte(W, $11);
  end;
  PutByte(W, 0); PutByte(W, 63); PutByte(W, 0);

  PrevY := 0; PrevCb := 0; PrevCr := 0;
  MY := 0;
  while MY < PH do
  begin
    MX := 0;
    while MX < PW do
    begin
      (* luminance blocks of the MCU *)
      BY := 0;
      while BY < MH do
      begin
        BX := 0;
        while BX < MW do
        begin
          for J := 0 to 7 do
            for I := 0 to 7 do
              Blk[J * 8 + I] := YP[(MY + BY + J) * PW + MX + BX + I];
          FDCTQuant(Blk, QL, C);
          EncodeBlock(W, C, PrevY, HDcL, HAcL);
          Inc(BX, 8);
        end;
        Inc(BY, 8);
      end;
      if NComp = 3 then
        for K := 0 to 1 do
        begin
          for J := 0 to 7 do
            for I := 0 to 7 do
            begin
              if Subsample then
              begin
                PX := MX + I * 2;
                PY := MY + J * 2;
                if K = 0 then
                  Blk[J * 8 + I] := (CbP[PY * PW + PX] + CbP[PY * PW + PX + 1] +
                    CbP[(PY + 1) * PW + PX] + CbP[(PY + 1) * PW + PX + 1]) * 0.25
                else
                  Blk[J * 8 + I] := (CrP[PY * PW + PX] + CrP[PY * PW + PX + 1] +
                    CrP[(PY + 1) * PW + PX] + CrP[(PY + 1) * PW + PX + 1]) * 0.25;
              end
              else if K = 0 then
                Blk[J * 8 + I] := CbP[(MY + J) * PW + MX + I]
              else
                Blk[J * 8 + I] := CrP[(MY + J) * PW + MX + I];
            end;
          FDCTQuant(Blk, QC, C);
          if K = 0 then EncodeBlock(W, C, PrevCb, HDcC, HAcC)
          else EncodeBlock(W, C, PrevCr, HDcC, HAcC);
        end;
      Inc(MX, MW);
    end;
    Inc(MY, MH);
  end;
  FlushBits(W);
  PutWord(W, $FFD9);
  SetLength(W.Buf, W.Len);
  Result := W.Buf;
end;

end.
