unit ImgCff;

(*
  FMXPaint - pdf14: Compact Font Format fonts and Type 2 charstrings
  (Adobe Technical Notes #5176 "The Compact Font Format Specification"
  and #5177 "The Type 2 Charstring Format"), pure Pascal.

  - the INDEX structures, Top DICT, Private DICT (Subrs, defaultWidthX,
    nominalWidthX), the String INDEX with the 391 standard strings,
    Global Subrs;
  - charsets (formats 0, 1, 2, and the predefined ISOAdobe / Expert /
    ExpertSubset ones), encodings (formats 0 and 1, supplements, the
    predefined Standard and Expert encodings);
  - CID-keyed fonts (ROS): FDArray with a Private DICT per font DICT,
    FDSelect formats 0 and 3, CID -> glyph through the charset;
  - the Type 2 charstring interpreter: every path operator (rmoveto ..
    vvcurveto, rcurveline, rlinecurve, flex, hflex, hflex1, flex1), stem
    hints and hint masks (counted so the mask bytes are skipped),
    callsubr / callgsubr with the subroutine bias, the arithmetic and
    storage operators, the width from the first stack value, and the
    seac-like accented endchar (base and accent from the Standard
    encoding);
  - 'CFF ' tables of OpenType fonts are the same data.
  Outlines come out as TCurvePath in font units (y up); FontMatrix maps
  them to text space. CFF2 (variable fonts) is not read.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgSvgRaster, ImgPdfGlyphs;

type
  TCffIndex = record
    Count: Integer;
    OffSize: Integer;
    OffsetsPos: Integer;   (* first offset *)
    DataPos: Integer;      (* byte before the first data byte (offsets are 1-based) *)
    EndPos: Integer;
  end;

  TCffIntArray = array of Integer;
  TCffDblArray = array of Double;

  TCffPrivate = record
    Subrs: TCffIndex;
    HasSubrs: Boolean;
    DefaultWidth, NominalWidth: Double;
  end;
  TCffPrivateArray = array of TCffPrivate;

  TCffFont = class
  private
    FData: TBytes;
    FOk: Boolean;
    FNames, FTopDicts, FStrings, FGSubrs, FCharStrings: TCffIndex;
    FPriv: TCffPrivate;
    FFDPriv: TCffPrivateArray;
    FFDSelect: TBytes;         (* glyph -> font DICT index *)
    FCharset: TCffIntArray;    (* glyph -> SID (or CID) *)
    FEncoding: TCffIntArray;   (* code -> glyph (0 = none) *)
    FHasEncoding: Boolean;
    FIsCID: Boolean;
    FNumGlyphs: Integer;
    FMatrix: array[0..5] of Double;
    FCharstringType: Integer;
    FName: string;
    FCidToGid: TCffIntArray;   (* CID -> glyph, -1 none *)
    function ReadIndex(Pos: Integer; out Ix: TCffIndex): Boolean;
    function IndexItem(const Ix: TCffIndex; I: Integer; out Ofs, Len: Integer): Boolean;
    procedure ParseDict(Ofs, Len: Integer; var Ops: TCffIntArray; var Vals: TCffDblArray;
      var Counts: TCffIntArray);
    function ParsePrivate(Ofs, Len: Integer; out P: TCffPrivate): Boolean;
    procedure ReadCharset(Ofs: Integer);
    procedure ReadEncoding(Ofs: Integer);
    function SidString(SID: Integer): string;
  public
    constructor Create;
    (* the font in Data (a bare CFF font program: FontFile3 Type1C /
       CIDFontType0C / OpenType, or an OpenType 'CFF ' table) *)
    function Load(const Data: TBytes): Boolean;
    (* the outline of glyph GID; False when there is none. Width is the
       advance (font units) *)
    function GlyphPath(GID: Integer; Path: TCurvePath; out Width: Double): Boolean;
    function GlyphOfName(const GlyphName: string): Integer;
    function GlyphName(GID: Integer): string;
    (* the font's own encoding: code -> glyph (0 = none) *)
    function GlyphOfCode(Code: Integer): Integer;
    function GlyphOfCID(CID: Integer): Integer;
    procedure FontMatrix(out M: TAffine);
    property Loaded: Boolean read FOk;
    property IsCID: Boolean read FIsCID;
    property NumGlyphs: Integer read FNumGlyphs;
    property HasEncoding: Boolean read FHasEncoding;
    property Name: string read FName;
  end;

(* a bare CFF font inside an OpenType file (its 'CFF ' table), or the data
   itself when it already starts like CFF *)
function CffFromOpenType(const Data: TBytes): TBytes;

implementation

function U8(const D: TBytes; P: Integer): Integer; inline;
begin
  if (P >= 0) and (P < Length(D)) then Result := D[P] else Result := 0;
end;

function U16(const D: TBytes; P: Integer): Integer; inline;
begin
  Result := (U8(D, P) shl 8) or U8(D, P + 1);
end;

function UOff(const D: TBytes; P, N: Integer): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to N - 1 do Result := (Result shl 8) or U8(D, P + I);
end;

function CffFromOpenType(const Data: TBytes): TBytes;
var
  N, I, P, Ofs, Len: Integer;
  Tag: string;
begin
  Result := Data;
  if Length(Data) < 12 then Exit;
  if not (((Data[0] = Ord('O')) and (Data[1] = Ord('T')) and (Data[2] = Ord('T')) and (Data[3] = Ord('O'))) or
    ((Data[0] = 0) and (Data[1] = 1) and (Data[2] = 0) and (Data[3] = 0))) then Exit;
  N := U16(Data, 4);
  for I := 0 to N - 1 do
  begin
    P := 12 + 16 * I;
    Tag := Chr(U8(Data, P)) + Chr(U8(Data, P + 1)) + Chr(U8(Data, P + 2)) + Chr(U8(Data, P + 3));
    if Tag = 'CFF ' then
    begin
      Ofs := UOff(Data, P + 8, 4);
      Len := UOff(Data, P + 12, 4);
      if (Ofs >= 0) and (Len > 0) and (Ofs + Len <= Length(Data)) then
        Result := Copy(Data, Ofs, Len);
      Exit;
    end;
  end;
end;

{ TCffFont }

constructor TCffFont.Create;
begin
  inherited Create;
  FMatrix[0] := 0.001; FMatrix[1] := 0; FMatrix[2] := 0;
  FMatrix[3] := 0.001; FMatrix[4] := 0; FMatrix[5] := 0;
  FCharstringType := 2;
end;

function TCffFont.ReadIndex(Pos: Integer; out Ix: TCffIndex): Boolean;
begin
  Result := False;
  FillChar(Ix, SizeOf(Ix), 0);
  if (Pos < 0) or (Pos + 2 > Length(FData)) then Exit;
  Ix.Count := U16(FData, Pos);
  if Ix.Count = 0 then
  begin
    Ix.EndPos := Pos + 2;
    Result := True;
    Exit;
  end;
  Ix.OffSize := U8(FData, Pos + 2);
  if (Ix.OffSize < 1) or (Ix.OffSize > 4) then Exit;
  Ix.OffsetsPos := Pos + 3;
  Ix.DataPos := Ix.OffsetsPos + (Ix.Count + 1) * Ix.OffSize - 1;
  Ix.EndPos := Ix.DataPos + UOff(FData, Ix.OffsetsPos + Ix.Count * Ix.OffSize, Ix.OffSize);
  Result := (Ix.DataPos < Length(FData)) and (Ix.EndPos <= Length(FData) + 1);
end;

function TCffFont.IndexItem(const Ix: TCffIndex; I: Integer; out Ofs, Len: Integer): Boolean;
var
  A, B: Integer;
begin
  Result := False;
  Ofs := 0;
  Len := 0;
  if (I < 0) or (I >= Ix.Count) then Exit;
  A := UOff(FData, Ix.OffsetsPos + I * Ix.OffSize, Ix.OffSize);
  B := UOff(FData, Ix.OffsetsPos + (I + 1) * Ix.OffSize, Ix.OffSize);
  if (B < A) or (A < 1) then Exit;
  Ofs := Ix.DataPos + A;
  Len := B - A;
  if Ofs + Len > Length(FData) then Len := Max(0, Length(FData) - Ofs);
  Result := True;
end;

(* DICT data: operators (12 x = 1200 + x) with their operand counts; the
   operands are in Vals in order *)
procedure TCffFont.ParseDict(Ofs, Len: Integer; var Ops: TCffIntArray; var Vals: TCffDblArray;
  var Counts: TCffIntArray);
var
  P, E, B0, NOps, NVals, Pending, Nib, K: Integer;
  V: Double;
  S: string;
  Done: Boolean;
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  P := Ofs;
  E := Ofs + Len;
  NOps := 0;
  NVals := 0;
  Pending := 0;
  SetLength(Ops, 0);
  SetLength(Counts, 0);
  SetLength(Vals, 0);
  while P < E do
  begin
    B0 := U8(FData, P);
    if B0 <= 21 then
    begin
      Inc(P);
      if B0 = 12 then
      begin
        B0 := 1200 + U8(FData, P);
        Inc(P);
      end;
      SetLength(Ops, NOps + 1);
      SetLength(Counts, NOps + 1);
      Ops[NOps] := B0;
      Counts[NOps] := Pending;
      Inc(NOps);
      Pending := 0;
      Continue;
    end;
    if B0 = 28 then
    begin
      V := SmallInt(U16(FData, P + 1));
      Inc(P, 3);
    end
    else if B0 = 29 then
    begin
      V := Integer(UOff(FData, P + 1, 4));
      Inc(P, 5);
    end
    else if B0 = 30 then
    begin
      (* real number in nibbles *)
      Inc(P);
      S := '';
      Done := False;
      while (P < E) and not Done do
      begin
        for K := 0 to 1 do
        begin
          if K = 0 then Nib := U8(FData, P) shr 4 else Nib := U8(FData, P) and 15;
          case Nib of
            0..9: S := S + Chr(Ord('0') + Nib);
            $A: S := S + '.';
            $B: S := S + 'E';
            $C: S := S + 'E-';
            $E: S := S + '-';
            $F: begin Done := True; Break; end;
          end;
        end;
        Inc(P);
      end;
      if not TryStrToFloat(S, V, FS) then V := 0;
    end
    else if (B0 >= 32) and (B0 <= 246) then
    begin
      V := B0 - 139;
      Inc(P);
    end
    else if (B0 >= 247) and (B0 <= 250) then
    begin
      V := (B0 - 247) * 256 + U8(FData, P + 1) + 108;
      Inc(P, 2);
    end
    else if (B0 >= 251) and (B0 <= 254) then
    begin
      V := -(B0 - 251) * 256 - U8(FData, P + 1) - 108;
      Inc(P, 2);
    end
    else
    begin
      Inc(P);
      Continue;
    end;
    SetLength(Vals, NVals + 1);
    Vals[NVals] := V;
    Inc(NVals);
    Inc(Pending);
  end;
end;

(* the value list of operator Op (start index in Vals and count) *)
function DictFind(const Ops, Counts: TCffIntArray; Op: Integer; out Start, Cnt: Integer): Boolean;
var
  I, S: Integer;
begin
  Result := False;
  S := 0;
  Start := 0;
  Cnt := 0;
  for I := 0 to High(Ops) do
  begin
    if Ops[I] = Op then
    begin
      Start := S;
      Cnt := Counts[I];
      Result := True;
      Exit;
    end;
    S := S + Counts[I];
  end;
end;

function TCffFont.ParsePrivate(Ofs, Len: Integer; out P: TCffPrivate): Boolean;
var
  Ops, Counts: TCffIntArray;
  Vals: TCffDblArray;
  S, C: Integer;
begin
  FillChar(P, SizeOf(P), 0);
  P.HasSubrs := False;
  Result := False;
  if (Ofs < 0) or (Len < 0) or (Ofs + Len > Length(FData)) then Exit;
  ParseDict(Ofs, Len, Ops, Vals, Counts);
  if DictFind(Ops, Counts, 20, S, C) and (C >= 1) then P.DefaultWidth := Vals[S];
  if DictFind(Ops, Counts, 21, S, C) and (C >= 1) then P.NominalWidth := Vals[S];
  if DictFind(Ops, Counts, 19, S, C) and (C >= 1) then
    P.HasSubrs := ReadIndex(Ofs + Round(Vals[S]), P.Subrs);
  Result := True;
end;

const
  (* predefined charset ISOAdobe: glyph i has SID i (0..228) *)
  ExpertCharsetSids: array[0..165] of Word = (0, 1, 229, 230, 231, 232, 233, 234,
    235, 236, 237, 238, 13, 14, 15, 99, 239, 240, 241, 242, 243, 244, 245, 246,
    247, 248, 27, 28, 249, 250, 251, 252, 253, 254, 255, 256, 257, 258, 259, 260,
    261, 262, 263, 264, 265, 266, 109, 110, 267, 268, 269, 270, 271, 272, 273,
    274, 275, 276, 277, 278, 279, 280, 281, 282, 283, 284, 285, 286, 287, 288,
    289, 290, 291, 292, 293, 294, 295, 296, 297, 298, 299, 300, 301, 302, 303,
    304, 305, 306, 307, 308, 309, 310, 311, 312, 313, 314, 315, 316, 317, 318,
    158, 155, 163, 319, 320, 321, 322, 323, 324, 325, 326, 150, 164, 169, 327,
    328, 329, 330, 331, 332, 333, 334, 335, 336, 337, 338, 339, 340, 341, 342,
    343, 344, 345, 346, 347, 348, 349, 350, 351, 352, 353, 354, 355, 356, 357,
    358, 359, 360, 361, 362, 363, 364, 365, 366, 367, 368, 369, 370, 371, 372,
    373, 374, 375, 376, 377, 378);

procedure TCffFont.ReadCharset(Ofs: Integer);
var
  Fmt, P, G, First, NLeft, K: Integer;
begin
  SetLength(FCharset, FNumGlyphs);
  for G := 0 to FNumGlyphs - 1 do FCharset[G] := 0;
  if FNumGlyphs = 0 then Exit;
  if (Ofs = 0) or (Ofs = 1) or (Ofs = 2) then
  begin
    for G := 0 to FNumGlyphs - 1 do
      if Ofs = 0 then FCharset[G] := G
      else if G <= High(ExpertCharsetSids) then FCharset[G] := ExpertCharsetSids[G];
    Exit;
  end;
  Fmt := U8(FData, Ofs);
  P := Ofs + 1;
  G := 1;
  case Fmt of
    0:
      while (G < FNumGlyphs) and (P + 1 < Length(FData)) do
      begin
        FCharset[G] := U16(FData, P);
        Inc(P, 2);
        Inc(G);
      end;
    1, 2:
      while (G < FNumGlyphs) and (P + 2 < Length(FData)) do
      begin
        First := U16(FData, P);
        if Fmt = 1 then
        begin
          NLeft := U8(FData, P + 2);
          Inc(P, 3);
        end
        else
        begin
          NLeft := U16(FData, P + 2);
          Inc(P, 4);
        end;
        for K := 0 to NLeft do
        begin
          if G >= FNumGlyphs then Break;
          FCharset[G] := First + K;
          Inc(G);
        end;
      end;
  end;
end;

procedure TCffFont.ReadEncoding(Ofs: Integer);
var
  Fmt, P, N, I, K, First, NLeft, G, Code, Sid: Integer;
  Names: TGlyphNameArray;
begin
  SetLength(FEncoding, 256);
  for I := 0 to 255 do FEncoding[I] := 0;
  FHasEncoding := True;
  if FIsCID then
  begin
    FHasEncoding := False;
    Exit;
  end;
  if (Ofs = 0) or (Ofs = 1) then
  begin
    (* the Standard / Expert encodings: by glyph name *)
    if Ofs = 0 then PdfEncodingNames(peStandard, Names)
    else PdfEncodingNames(peMacExpert, Names);
    for I := 0 to 255 do
      if Names[I] <> '' then FEncoding[I] := Max(0, GlyphOfName(Names[I]));
    Exit;
  end;
  Fmt := U8(FData, Ofs);
  P := Ofs + 1;
  case Fmt and $7F of
    0:
      begin
        N := U8(FData, P);
        Inc(P);
        for I := 1 to N do
        begin
          if I < FNumGlyphs then FEncoding[U8(FData, P)] := I;
          Inc(P);
        end;
      end;
    1:
      begin
        N := U8(FData, P);
        Inc(P);
        G := 1;
        for I := 0 to N - 1 do
        begin
          First := U8(FData, P);
          NLeft := U8(FData, P + 1);
          Inc(P, 2);
          for K := 0 to NLeft do
          begin
            if (First + K <= 255) and (G < FNumGlyphs) then FEncoding[First + K] := G;
            Inc(G);
          end;
        end;
      end;
  end;
  if (Fmt and $80) <> 0 then
  begin
    N := U8(FData, P);
    Inc(P);
    for I := 0 to N - 1 do
    begin
      Code := U8(FData, P);
      Sid := U16(FData, P + 1);
      Inc(P, 3);
      for G := 0 to FNumGlyphs - 1 do
        if FCharset[G] = Sid then
        begin
          FEncoding[Code] := G;
          Break;
        end;
    end;
  end;
end;

function TCffFont.SidString(SID: Integer): string;
var
  Ofs, Len, I: Integer;
begin
  if SID < CffStdStringCount then
    Result := CffStdString(SID)
  else
  begin
    Result := '';
    if IndexItem(FStrings, SID - CffStdStringCount, Ofs, Len) then
    begin
      SetLength(Result, Len);
      for I := 0 to Len - 1 do Result[I + 1] := Chr(FData[Ofs + I]);
    end;
  end;
end;

function TCffFont.Load(const Data: TBytes): Boolean;
var
  HdrSize, Ofs, Len, S, C, I, K, CharsetOfs, EncOfs, Fmt, NR, First, Next, FD, P: Integer;
  Ops, Counts, FOps, FCounts: TCffIntArray;
  Vals, FVals: TCffDblArray;
  FDArr: TCffIndex;
begin
  FOk := False;
  Result := False;
  FData := CffFromOpenType(Data);
  if Length(FData) < 4 then Exit;
  if FData[0] <> 1 then Exit;     (* major version 1 *)
  HdrSize := FData[2];
  if not ReadIndex(HdrSize, FNames) then Exit;
  if not ReadIndex(FNames.EndPos, FTopDicts) then Exit;
  if not ReadIndex(FTopDicts.EndPos, FStrings) then Exit;
  if not ReadIndex(FStrings.EndPos, FGSubrs) then Exit;
  if IndexItem(FNames, 0, Ofs, Len) then
  begin
    SetLength(FName, Len);
    for I := 0 to Len - 1 do FName[I + 1] := Chr(FData[Ofs + I]);
  end;
  if not IndexItem(FTopDicts, 0, Ofs, Len) then Exit;
  ParseDict(Ofs, Len, Ops, Vals, Counts);
  if DictFind(Ops, Counts, 1207, S, C) and (C >= 6) then
    for I := 0 to 5 do FMatrix[I] := Vals[S + I];
  if DictFind(Ops, Counts, 1206, S, C) and (C >= 1) then FCharstringType := Round(Vals[S]);
  if not DictFind(Ops, Counts, 17, S, C) or (C < 1) then Exit;
  if not ReadIndex(Round(Vals[S]), FCharStrings) then Exit;
  FNumGlyphs := FCharStrings.Count;
  if FNumGlyphs = 0 then Exit;
  FIsCID := DictFind(Ops, Counts, 1230, S, C);
  CharsetOfs := 0;
  if DictFind(Ops, Counts, 15, S, C) and (C >= 1) then CharsetOfs := Round(Vals[S]);
  EncOfs := 0;
  if DictFind(Ops, Counts, 16, S, C) and (C >= 1) then EncOfs := Round(Vals[S]);
  if DictFind(Ops, Counts, 18, S, C) and (C >= 2) then
    ParsePrivate(Round(Vals[S + 1]), Round(Vals[S]), FPriv)
  else
    FillChar(FPriv, SizeOf(FPriv), 0);
  ReadCharset(CharsetOfs);
  if FIsCID then
  begin
    (* FDArray and FDSelect *)
    if DictFind(Ops, Counts, 1236, S, C) and (C >= 1) and ReadIndex(Round(Vals[S]), FDArr) then
    begin
      SetLength(FFDPriv, FDArr.Count);
      for I := 0 to FDArr.Count - 1 do
      begin
        FillChar(FFDPriv[I], SizeOf(FFDPriv[I]), 0);
        if IndexItem(FDArr, I, Ofs, Len) then
        begin
          ParseDict(Ofs, Len, FOps, FVals, FCounts);
          if DictFind(FOps, FCounts, 18, S, C) and (C >= 2) then
            ParsePrivate(Round(FVals[S + 1]), Round(FVals[S]), FFDPriv[I]);
        end;
      end;
    end;
    SetLength(FFDSelect, FNumGlyphs);
    for I := 0 to FNumGlyphs - 1 do FFDSelect[I] := 0;
    if DictFind(Ops, Counts, 1237, S, C) and (C >= 1) then
    begin
      P := Round(Vals[S]);
      Fmt := U8(FData, P);
      if Fmt = 0 then
      begin
        for I := 0 to FNumGlyphs - 1 do FFDSelect[I] := U8(FData, P + 1 + I);
      end
      else if Fmt = 3 then
      begin
        NR := U16(FData, P + 1);
        P := P + 3;
        for K := 0 to NR - 1 do
        begin
          First := U16(FData, P);
          FD := U8(FData, P + 2);
          Next := U16(FData, P + 3);
          for I := First to Min(Next, FNumGlyphs) - 1 do
            if I >= 0 then FFDSelect[I] := FD;
          P := P + 3;
        end;
      end;
    end;
    (* CID -> glyph *)
    K := 0;
    for I := 0 to FNumGlyphs - 1 do K := Max(K, FCharset[I]);
    if K > 65535 * 4 then K := 65535 * 4;
    SetLength(FCidToGid, K + 1);
    for I := 0 to K do FCidToGid[I] := -1;
    for I := 0 to FNumGlyphs - 1 do
      if (FCharset[I] >= 0) and (FCharset[I] <= K) and (FCidToGid[FCharset[I]] < 0) then
        FCidToGid[FCharset[I]] := I;
    FCidToGid[0] := 0;
  end;
  ReadEncoding(EncOfs);
  FOk := True;
  Result := True;
end;

procedure TCffFont.FontMatrix(out M: TAffine);
begin
  M := Affine(FMatrix[0], FMatrix[1], FMatrix[2], FMatrix[3], FMatrix[4], FMatrix[5]);
end;

function TCffFont.GlyphName(GID: Integer): string;
begin
  if FIsCID or (GID < 0) or (GID >= FNumGlyphs) then Result := ''
  else Result := SidString(FCharset[GID]);
end;

function TCffFont.GlyphOfName(const GlyphName: string): Integer;
var
  G: Integer;
begin
  Result := -1;
  if FIsCID then Exit;
  for G := 0 to FNumGlyphs - 1 do
    if SidString(FCharset[G]) = GlyphName then
    begin
      Result := G;
      Exit;
    end;
end;

function TCffFont.GlyphOfCode(Code: Integer): Integer;
begin
  if (Code >= 0) and (Code < Length(FEncoding)) then Result := FEncoding[Code] else Result := 0;
end;

function TCffFont.GlyphOfCID(CID: Integer): Integer;
begin
  if not FIsCID then
  begin
    Result := CID;
    if (Result < 0) or (Result >= FNumGlyphs) then Result := 0;
    Exit;
  end;
  if (CID >= 0) and (CID < Length(FCidToGid)) then Result := FCidToGid[CID] else Result := -1;
end;

(* ====================================================================== *)
(* Type 2 charstrings                                                     *)
(* ====================================================================== *)

type
  TT2State = record
    Stack: array[0..95] of Double;
    SP: Integer;
    X, Y: Double;
    NStems: Integer;
    HaveWidth: Boolean;
    Width: Double;
    Open: Boolean;
    Trans: array[0..31] of Double;
    Done: Boolean;
    Steps: Integer;
  end;

function Bias(Count: Integer): Integer;
begin
  if Count < 1240 then Result := 107
  else if Count < 33900 then Result := 1131
  else Result := 32768;
end;

function TCffFont.GlyphPath(GID: Integer; Path: TCurvePath; out Width: Double): Boolean;
var
  St: TT2State;
  Priv: TCffPrivate;
  Ofs, Len: Integer;

  procedure DoMove(DX, DY: Double);
  begin
    if St.Open then Path.Close;
    St.X := St.X + DX;
    St.Y := St.Y + DY;
    Path.MoveTo(St.X, St.Y);
    St.Open := True;
  end;

  procedure DoLine(DX, DY: Double);
  begin
    St.X := St.X + DX;
    St.Y := St.Y + DY;
    Path.LineTo(St.X, St.Y);
  end;

  procedure DoCurve(DX1, DY1, DX2, DY2, DX3, DY3: Double);
  var
    X1, Y1, X2, Y2: Double;
  begin
    X1 := St.X + DX1; Y1 := St.Y + DY1;
    X2 := X1 + DX2; Y2 := Y1 + DY2;
    St.X := X2 + DX3; St.Y := Y2 + DY3;
    Path.CubicTo(X1, Y1, X2, Y2, St.X, St.Y);
  end;

  procedure TakeWidth(Expected: Integer; EvenRule: Boolean);
  var
    I: Integer;
  begin
    (* the first operator may carry the width as an extra first value *)
    if St.HaveWidth then Exit;
    St.HaveWidth := True;
    if (EvenRule and Odd(St.SP)) or (not EvenRule and (St.SP > Expected)) then
    begin
      St.Width := Priv.NominalWidth + St.Stack[0];
      for I := 1 to St.SP - 1 do St.Stack[I - 1] := St.Stack[I];
      Dec(St.SP);
    end
    else
      St.Width := Priv.DefaultWidth;
  end;

  procedure Seac(ADX, ADY: Double; BChar, AChar: Integer);
  var
    Names: TGlyphNameArray;
    BG, AG: Integer;
    W: Double;
    Sub: TCurvePath;
    I, CI: Integer;
  begin
    PdfEncodingNames(peStandard, Names);
    if (BChar < 0) or (BChar > 255) or (AChar < 0) or (AChar > 255) then Exit;
    BG := GlyphOfName(Names[BChar]);
    AG := GlyphOfName(Names[AChar]);
    if BG >= 0 then GlyphPath(BG, Path, W);
    if AG >= 0 then
    begin
      Sub := TCurvePath.Create;
      try
        GlyphPath(AG, Sub, W);
        CI := 0;
        for I := 0 to Sub.NOps - 1 do
          case Sub.Ops[I] of
            0: begin Path.MoveTo(Sub.Coords[CI] + ADX, Sub.Coords[CI + 1] + ADY); Inc(CI, 2); end;
            1: begin Path.LineTo(Sub.Coords[CI] + ADX, Sub.Coords[CI + 1] + ADY); Inc(CI, 2); end;
            2:
              begin
                Path.CubicTo(Sub.Coords[CI] + ADX, Sub.Coords[CI + 1] + ADY, Sub.Coords[CI + 2] + ADX,
                  Sub.Coords[CI + 3] + ADY, Sub.Coords[CI + 4] + ADX, Sub.Coords[CI + 5] + ADY);
                Inc(CI, 6);
              end;
            3: Path.Close;
          end;
      finally
        Sub.Free;
      end;
    end;
  end;

  procedure Run(CsOfs, CsLen, Depth: Integer);
  var
    P, E, B0, Op, I, K, N, SOfs, SLen: Integer;
    V, DX1, DY1, DX2, DY2, DX3, DY3, DX4, DY4, DX5, DY5, DX6, DY6, D, A, B: Double;
    Alt: Boolean;
  begin
    if Depth > 10 then Exit;
    P := CsOfs;
    E := CsOfs + CsLen;
    while (P < E) and not St.Done do
    begin
      Inc(St.Steps);
      if St.Steps > 200000 then
      begin
        St.Done := True;
        Exit;
      end;
      B0 := FData[P];
      if (B0 >= 32) or (B0 = 28) then
      begin
        if B0 = 28 then
        begin
          V := SmallInt(U16(FData, P + 1));
          Inc(P, 3);
        end
        else if B0 <= 246 then
        begin
          V := B0 - 139;
          Inc(P);
        end
        else if B0 <= 250 then
        begin
          V := (B0 - 247) * 256 + U8(FData, P + 1) + 108;
          Inc(P, 2);
        end
        else if B0 <= 254 then
        begin
          V := -(B0 - 251) * 256 - U8(FData, P + 1) - 108;
          Inc(P, 2);
        end
        else
        begin
          V := Integer(UOff(FData, P + 1, 4)) / 65536;
          Inc(P, 5);
        end;
        if St.SP < 96 then
        begin
          St.Stack[St.SP] := V;
          Inc(St.SP);
        end;
        Continue;
      end;
      Inc(P);
      Op := B0;
      if Op = 12 then
      begin
        Op := 1200 + U8(FData, P);
        Inc(P);
      end;
      case Op of
        1, 3, 18, 23: (* hstem vstem hstemhm vstemhm *)
          begin
            TakeWidth(0, True);
            St.NStems := St.NStems + St.SP div 2;
            St.SP := 0;
          end;
        19, 20: (* hintmask cntrmask *)
          begin
            TakeWidth(0, True);
            St.NStems := St.NStems + St.SP div 2;
            St.SP := 0;
            P := P + (St.NStems + 7) div 8;
          end;
        21: (* rmoveto *)
          begin
            TakeWidth(2, False);
            if St.SP >= 2 then DoMove(St.Stack[St.SP - 2], St.Stack[St.SP - 1]);
            St.SP := 0;
          end;
        22: (* hmoveto *)
          begin
            TakeWidth(1, False);
            if St.SP >= 1 then DoMove(St.Stack[St.SP - 1], 0);
            St.SP := 0;
          end;
        4: (* vmoveto *)
          begin
            TakeWidth(1, False);
            if St.SP >= 1 then DoMove(0, St.Stack[St.SP - 1]);
            St.SP := 0;
          end;
        5: (* rlineto *)
          begin
            I := 0;
            while I + 1 < St.SP do
            begin
              DoLine(St.Stack[I], St.Stack[I + 1]);
              Inc(I, 2);
            end;
            St.SP := 0;
          end;
        6, 7: (* hlineto vlineto *)
          begin
            Alt := Op = 6;
            for I := 0 to St.SP - 1 do
            begin
              if Alt then DoLine(St.Stack[I], 0) else DoLine(0, St.Stack[I]);
              Alt := not Alt;
            end;
            St.SP := 0;
          end;
        8: (* rrcurveto *)
          begin
            I := 0;
            while I + 5 < St.SP do
            begin
              DoCurve(St.Stack[I], St.Stack[I + 1], St.Stack[I + 2], St.Stack[I + 3],
                St.Stack[I + 4], St.Stack[I + 5]);
              Inc(I, 6);
            end;
            St.SP := 0;
          end;
        24: (* rcurveline *)
          begin
            I := 0;
            while I + 5 < St.SP - 2 do
            begin
              DoCurve(St.Stack[I], St.Stack[I + 1], St.Stack[I + 2], St.Stack[I + 3],
                St.Stack[I + 4], St.Stack[I + 5]);
              Inc(I, 6);
            end;
            if I + 1 < St.SP then DoLine(St.Stack[I], St.Stack[I + 1]);
            St.SP := 0;
          end;
        25: (* rlinecurve *)
          begin
            I := 0;
            while I + 1 < St.SP - 6 do
            begin
              DoLine(St.Stack[I], St.Stack[I + 1]);
              Inc(I, 2);
            end;
            if I + 5 < St.SP then
              DoCurve(St.Stack[I], St.Stack[I + 1], St.Stack[I + 2], St.Stack[I + 3],
                St.Stack[I + 4], St.Stack[I + 5]);
            St.SP := 0;
          end;
        26: (* vvcurveto *)
          begin
            I := 0;
            DX1 := 0;
            if Odd(St.SP) then
            begin
              DX1 := St.Stack[0];
              I := 1;
            end;
            while I + 3 < St.SP do
            begin
              DoCurve(DX1, St.Stack[I], St.Stack[I + 1], St.Stack[I + 2], 0, St.Stack[I + 3]);
              DX1 := 0;
              Inc(I, 4);
            end;
            St.SP := 0;
          end;
        27: (* hhcurveto *)
          begin
            I := 0;
            DY1 := 0;
            if Odd(St.SP) then
            begin
              DY1 := St.Stack[0];
              I := 1;
            end;
            while I + 3 < St.SP do
            begin
              DoCurve(St.Stack[I], DY1, St.Stack[I + 1], St.Stack[I + 2], St.Stack[I + 3], 0);
              DY1 := 0;
              Inc(I, 4);
            end;
            St.SP := 0;
          end;
        30, 31: (* vhcurveto hvcurveto *)
          begin
            Alt := Op = 31;   (* True: the next curve starts horizontal *)
            I := 0;
            while I + 3 < St.SP do
            begin
              D := 0;
              if St.SP - I = 5 then D := St.Stack[I + 4];
              if Alt then
                DoCurve(St.Stack[I], 0, St.Stack[I + 1], St.Stack[I + 2], D, St.Stack[I + 3])
              else
                DoCurve(0, St.Stack[I], St.Stack[I + 1], St.Stack[I + 2], St.Stack[I + 3], D);
              Alt := not Alt;
              Inc(I, 4);
            end;
            St.SP := 0;
          end;
        1235: (* flex *)
          begin
            if St.SP >= 12 then
            begin
              DoCurve(St.Stack[0], St.Stack[1], St.Stack[2], St.Stack[3], St.Stack[4], St.Stack[5]);
              DoCurve(St.Stack[6], St.Stack[7], St.Stack[8], St.Stack[9], St.Stack[10], St.Stack[11]);
            end;
            St.SP := 0;
          end;
        1234: (* hflex *)
          begin
            if St.SP >= 7 then
            begin
              DoCurve(St.Stack[0], 0, St.Stack[1], St.Stack[2], St.Stack[3], 0);
              DoCurve(St.Stack[4], 0, St.Stack[5], -St.Stack[2], St.Stack[6], 0);
            end;
            St.SP := 0;
          end;
        1236: (* hflex1 *)
          begin
            if St.SP >= 9 then
            begin
              DoCurve(St.Stack[0], St.Stack[1], St.Stack[2], St.Stack[3], St.Stack[4], 0);
              DoCurve(St.Stack[5], 0, St.Stack[6], St.Stack[7], St.Stack[8],
                -(St.Stack[1] + St.Stack[3] + St.Stack[7]));
            end;
            St.SP := 0;
          end;
        1237: (* flex1 *)
          begin
            if St.SP >= 11 then
            begin
              DX1 := St.Stack[0]; DY1 := St.Stack[1]; DX2 := St.Stack[2]; DY2 := St.Stack[3];
              DX3 := St.Stack[4]; DY3 := St.Stack[5]; DX4 := St.Stack[6]; DY4 := St.Stack[7];
              DX5 := St.Stack[8]; DY5 := St.Stack[9];
              A := DX1 + DX2 + DX3 + DX4 + DX5;
              B := DY1 + DY2 + DY3 + DY4 + DY5;
              if Abs(A) > Abs(B) then
              begin
                DX6 := St.Stack[10];
                DY6 := -B;
              end
              else
              begin
                DX6 := -A;
                DY6 := St.Stack[10];
              end;
              DoCurve(DX1, DY1, DX2, DY2, DX3, DY3);
              DoCurve(DX4, DY4, DX5, DY5, DX6, DY6);
            end;
            St.SP := 0;
          end;
        14: (* endchar *)
          begin
            TakeWidth(0, True);
            if St.SP >= 4 then
            begin
              if St.Open then Path.Close;
              St.Open := False;
              Seac(St.Stack[St.SP - 4], St.Stack[St.SP - 3], Round(St.Stack[St.SP - 2]),
                Round(St.Stack[St.SP - 1]));
            end;
            St.SP := 0;
            St.Done := True;
          end;
        10, 29: (* callsubr callgsubr *)
          begin
            if St.SP < 1 then Exit;
            Dec(St.SP);
            K := Round(St.Stack[St.SP]);
            if Op = 10 then
            begin
              if not Priv.HasSubrs then Continue;
              K := K + Bias(Priv.Subrs.Count);
              if IndexItem(Priv.Subrs, K, SOfs, SLen) then Run(SOfs, SLen, Depth + 1);
            end
            else
            begin
              K := K + Bias(FGSubrs.Count);
              if IndexItem(FGSubrs, K, SOfs, SLen) then Run(SOfs, SLen, Depth + 1);
            end;
          end;
        11: (* return *)
          Exit;
        1203: (* and *)
          if St.SP >= 2 then
          begin
            Dec(St.SP);
            St.Stack[St.SP - 1] := Ord((St.Stack[St.SP - 1] <> 0) and (St.Stack[St.SP] <> 0));
          end;
        1204: (* or *)
          if St.SP >= 2 then
          begin
            Dec(St.SP);
            St.Stack[St.SP - 1] := Ord((St.Stack[St.SP - 1] <> 0) or (St.Stack[St.SP] <> 0));
          end;
        1205: (* not *)
          if St.SP >= 1 then St.Stack[St.SP - 1] := Ord(St.Stack[St.SP - 1] = 0);
        1209: (* abs *)
          if St.SP >= 1 then St.Stack[St.SP - 1] := Abs(St.Stack[St.SP - 1]);
        1210: (* add *)
          if St.SP >= 2 then
          begin
            Dec(St.SP);
            St.Stack[St.SP - 1] := St.Stack[St.SP - 1] + St.Stack[St.SP];
          end;
        1211: (* sub *)
          if St.SP >= 2 then
          begin
            Dec(St.SP);
            St.Stack[St.SP - 1] := St.Stack[St.SP - 1] - St.Stack[St.SP];
          end;
        1212: (* div *)
          if St.SP >= 2 then
          begin
            Dec(St.SP);
            if St.Stack[St.SP] <> 0 then St.Stack[St.SP - 1] := St.Stack[St.SP - 1] / St.Stack[St.SP];
          end;
        1214: (* neg *)
          if St.SP >= 1 then St.Stack[St.SP - 1] := -St.Stack[St.SP - 1];
        1215: (* eq *)
          if St.SP >= 2 then
          begin
            Dec(St.SP);
            St.Stack[St.SP - 1] := Ord(St.Stack[St.SP - 1] = St.Stack[St.SP]);
          end;
        1218: (* drop *)
          if St.SP >= 1 then Dec(St.SP);
        1220: (* put *)
          if St.SP >= 2 then
          begin
            K := Round(St.Stack[St.SP - 1]);
            if (K >= 0) and (K < 32) then St.Trans[K] := St.Stack[St.SP - 2];
            Dec(St.SP, 2);
          end;
        1221: (* get *)
          if St.SP >= 1 then
          begin
            K := Round(St.Stack[St.SP - 1]);
            if (K >= 0) and (K < 32) then St.Stack[St.SP - 1] := St.Trans[K] else St.Stack[St.SP - 1] := 0;
          end;
        1222: (* ifelse *)
          if St.SP >= 4 then
          begin
            if St.Stack[St.SP - 2] > St.Stack[St.SP - 1] then St.Stack[St.SP - 4] := St.Stack[St.SP - 3];
            Dec(St.SP, 3);
          end;
        1223: (* random *)
          if St.SP < 96 then
          begin
            St.Stack[St.SP] := 0.5;
            Inc(St.SP);
          end;
        1224: (* mul *)
          if St.SP >= 2 then
          begin
            Dec(St.SP);
            St.Stack[St.SP - 1] := St.Stack[St.SP - 1] * St.Stack[St.SP];
          end;
        1226: (* sqrt *)
          if St.SP >= 1 then St.Stack[St.SP - 1] := Sqrt(Abs(St.Stack[St.SP - 1]));
        1227: (* dup *)
          if (St.SP >= 1) and (St.SP < 96) then
          begin
            St.Stack[St.SP] := St.Stack[St.SP - 1];
            Inc(St.SP);
          end;
        1228: (* exch *)
          if St.SP >= 2 then
          begin
            V := St.Stack[St.SP - 1];
            St.Stack[St.SP - 1] := St.Stack[St.SP - 2];
            St.Stack[St.SP - 2] := V;
          end;
        1229: (* index *)
          if St.SP >= 1 then
          begin
            K := Round(St.Stack[St.SP - 1]);
            if K < 0 then K := 0;
            if K + 1 < St.SP then St.Stack[St.SP - 1] := St.Stack[St.SP - 2 - K]
            else St.Stack[St.SP - 1] := 0;
          end;
        1230: (* roll *)
          if St.SP >= 2 then
          begin
            N := Round(St.Stack[St.SP - 2]);
            K := Round(St.Stack[St.SP - 1]);
            Dec(St.SP, 2);
            if (N > 0) and (N <= St.SP) then
            begin
              K := K mod N;
              if K < 0 then K := K + N;
              for I := 1 to K do
              begin
                V := St.Stack[St.SP - 1];
                Move(St.Stack[St.SP - N], St.Stack[St.SP - N + 1], (N - 1) * SizeOf(Double));
                St.Stack[St.SP - N] := V;
              end;
            end;
          end;
      else
        St.SP := 0;
      end;
    end;
  end;

begin
  Result := False;
  Width := 0;
  if not FOk or (GID < 0) or (GID >= FNumGlyphs) then Exit;
  if FIsCID and (Length(FFDPriv) > 0) then
  begin
    if (GID < Length(FFDSelect)) and (FFDSelect[GID] < Length(FFDPriv)) then
      Priv := FFDPriv[FFDSelect[GID]]
    else
      Priv := FFDPriv[0];
  end
  else
    Priv := FPriv;
  if not IndexItem(FCharStrings, GID, Ofs, Len) then Exit;
  FillChar(St, SizeOf(St), 0);
  Run(Ofs, Len, 0);
  if St.Open then Path.Close;
  if St.HaveWidth then Width := St.Width else Width := Priv.DefaultWidth;
  Result := True;
end;

end.
