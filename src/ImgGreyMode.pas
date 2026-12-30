unit ImgGreyMode;

(*
  FMXPaint - greyscale documents (greyadj workstream).

  A document remembers its colour mode: TImgDocument.GreyMode (ImgCore).
  Image > Mode > Grayscale sets it (the pixels become grey, R = G = B),
  Image > Mode > RGB Color clears it; a greyscale PSD / PSB file sets it
  when read, with its grey ICC profile in TImgDocument.GreyIcc. Saved in
  .fxp files (chunk 'GREY'), undone with the commands that change it.

  While the document is greyscale:
  - PSD / PSB files are written as greyscale (colour mode 1): one grey
    channel per layer (plus transparency and masks), a grey + alpha merged
    image, 8 or 16 bits as the document. PsdRgbToGrey turns the RGB file
    ImgPsd writes into that: channels 1 and 2 dropped, channel 0 kept as
    grey when R = G = B (else (77 R + 150 G + 29 B) / 256, ImgCore's
    Luminance, and the channel is encoded again), the header's mode and
    channel count changed, the grey profile stored (resource 1039), and
    the Levels / Curves blocks moved from the composite record to the
    grey channel's record, where Photoshop keeps them in a grey file
    (record 1 of 'levl', bit 1 of 'curv'; as psd-tools' levels_grayscale
    and curves_grayscale show). Everything else is kept byte for byte.
    32-bit grey documents are written as 32-bit greyscale files (float samples).
  - Exposure layers use Photoshop's grey form (ImgExposure.ExposureMapGrey
    with the profile's curve; TAdjustParams.ExpGrey / ExpTrc): set when a
    grey file is read, when the mode changes and when a layer is added.

  .fxp chunk 'GREY': u8 version (1), u8 flags (bit 0: greyscale), u32
  length of the grey profile, its bytes. Written only for a greyscale
  document; absent = RGB.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgAdjust, ImgExposure;

const
  GreyChunkId = 'GREY';

(* sets the document's mode (the pixels are not changed) and brings its
   Exposure layers in line *)
procedure GreyDocSetMode(Doc: TImgDocument; Grey: Boolean);
(* the mode-dependent settings of one adjustment's parameters *)
procedure GreyAdjustParams(Doc: TImgDocument; var P: TAdjustParams);
(* every adjustment layer of the document *)
procedure GreyUpdateAdjustments(Doc: TImgDocument);
(* a greyscale PSD was read into Doc (Icc: its embedded profile or empty) *)
procedure PsdGreyLoaded(Doc: TImgDocument; const Icc: TBytes);
(* an RGB PSD / PSB file (as ImgPsd writes it: 8 or 16 bits, RLE or raw
   channels) as a greyscale one; Icc (may be empty) is stored as the
   file's profile. Raises on a malformed file. *)
function PsdRgbToGrey(const Src: TBytes; const Icc: TBytes): TBytes;
(* adjustment kinds that give Photoshop's values in a greyscale file
   (checked against the psd-tools corpus: levels / curves / exposure /
   invert / posterize / threshold / brightnesscontrast(_legacy)_grayscale;
   modern Brightness/Contrast keeps its own reason) *)
function GreyKindMatches(K: TAdjustKind): Boolean;

implementation

uses
  ImgFile, ImgUndo, ImgPsdLayers;

function GreyKindMatches(K: TAdjustKind): Boolean;
begin
  Result := K in [akLevels, akCurves, akExposure, akInvert, akThreshold, akPosterize, akBrightContrast];
end;

(* ---------------------------------------------------------------------- *)
(* mode                                                                   *)
(* ---------------------------------------------------------------------- *)

procedure GreyAdjustParams(Doc: TImgDocument; var P: TAdjustParams);
var
  T: TExpTrc;
begin
  if P.Kind <> akExposure then Exit;
  if (Doc = nil) or not Doc.GreyMode then
  begin
    P.ExpGrey := False;
    P.ExpTrc := nil;
    Exit;
  end;
  P.ExpGrey := True;
  if (Length(Doc.GreyIcc) > 0) and ExpTrcFromIcc(Doc.GreyIcc, T) then P.ExpTrc := T
  else P.ExpTrc := nil;
end;

procedure GreyUpdateAdjustments(Doc: TImgDocument);
var
  I: Integer;
  A: TAdjustmentObject;
  P: TAdjustParams;
begin
  if Doc = nil then Exit;
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TAdjustmentObject then
    begin
      A := TAdjustmentObject(Doc[I]);
      if A.Params.Kind <> akExposure then Continue;
      P := A.Params;
      GreyAdjustParams(Doc, P);
      if not AdjustParamsEqual(P, A.Params) then A.Params := P;
    end;
end;

procedure GreyDocSetMode(Doc: TImgDocument; Grey: Boolean);
begin
  if Doc = nil then Exit;
  Doc.GreyMode := Grey;
  GreyUpdateAdjustments(Doc);
end;

procedure PsdGreyLoaded(Doc: TImgDocument; const Icc: TBytes);
begin
  if Doc = nil then Exit;
  Doc.GreyIcc := Copy(Icc, 0, Length(Icc));
  GreyDocSetMode(Doc, True);
end;

procedure NewLayerHook(Doc: TImgDocument; A: TAdjustmentObject);
var
  P: TAdjustParams;
begin
  if (Doc = nil) or (A = nil) or not Doc.GreyMode then Exit;
  P := A.Params;
  GreyAdjustParams(Doc, P);
  A.Params := P;
end;

(* ---------------------------------------------------------------------- *)
(* .fxp chunk and undo                                                     *)
(* ---------------------------------------------------------------------- *)

procedure SaveGreyChunk(Doc: TImgDocument; Data: TStream);
var
  B: Byte;
  N: Cardinal;
begin
  if not Doc.GreyMode then Exit;
  B := 1;
  Data.WriteBuffer(B, 1);
  B := 1;
  Data.WriteBuffer(B, 1);
  N := Length(Doc.GreyIcc);
  Data.WriteBuffer(N, 4); (* little-endian, as the other .fxp fields *)
  if N > 0 then Data.WriteBuffer(Doc.GreyIcc[0], N);
end;

procedure LoadGreyChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  N: Cardinal;
begin
  if (Len < 6) or (Data[Ofs] <> 1) then Exit;
  Move(Data[Ofs + 2], N, 4);
  if Int64(N) > Len - 6 then N := 0;
  Doc.GreyIcc := Copy(Data, Ofs + 6, N);
  GreyDocSetMode(Doc, (Data[Ofs + 1] and 1) <> 0);
end;

type
  TGreyUndoState = class
    Grey: Boolean;
    Icc: TBytes;
  end;

function GreyUndoCapture(Doc: TImgDocument): TObject;
var
  S: TGreyUndoState;
begin
  S := TGreyUndoState.Create;
  S.Grey := Doc.GreyMode;
  S.Icc := Doc.GreyIcc;
  Result := S;
end;

procedure GreyUndoRestore(Doc: TImgDocument; Data: TObject);
begin
  if Data is TGreyUndoState then
  begin
    Doc.GreyMode := TGreyUndoState(Data).Grey;
    Doc.GreyIcc := TGreyUndoState(Data).Icc;
  end
  else
  begin
    Doc.GreyMode := False;
    Doc.GreyIcc := nil;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* PSD: RGB -> greyscale                                                   *)
(* ---------------------------------------------------------------------- *)

type
  TGreyReader = record
    D: TBytes;
    P: Int64;
  end;

  TGreyChan = record
    Id: Integer;
    Len: Int64;
    Ofs: Int64;   (* in the source *)
    NewData: TBytes; (* replaced data (grey), or nil: copy *)
  end;
  TGreyChanArray = array of TGreyChan;

  TGreyRec = record
    Top, Left, Bottom, Right: Integer;
    HdrOfs: Int64;    (* the record's bytes after the channel list *)
    HdrLen: Int64;
    NewExtra: TBytes; (* the extra data with grey adjustment blocks, or nil *)
    Chans: TGreyChanArray;
  end;
  TGreyRecArray = array of TGreyRec;

procedure GFail(const Msg: string);
begin
  raise Exception.Create('PSD (greyscale): ' + Msg);
end;

procedure Need(var R: TGreyReader; N: Int64);
begin
  if (N < 0) or (R.P + N > Length(R.D)) then GFail('truncated');
end;

function RU8(var R: TGreyReader): Integer;
begin
  Need(R, 1);
  Result := R.D[R.P];
  Inc(R.P);
end;

function RU16(var R: TGreyReader): Integer;
begin
  Need(R, 2);
  Result := (R.D[R.P] shl 8) or R.D[R.P + 1];
  Inc(R.P, 2);
end;

function RU32(var R: TGreyReader): Int64;
begin
  Need(R, 4);
  Result := (Int64(R.D[R.P]) shl 24) or (R.D[R.P + 1] shl 16) or (R.D[R.P + 2] shl 8) or R.D[R.P + 3];
  Inc(R.P, 4);
end;

function RLen(var R: TGreyReader; Big: Boolean): Int64;
begin
  if Big then
  begin
    Result := RU32(R);
    Result := (Result shl 32) or RU32(R);
  end
  else
    Result := RU32(R);
end;

function RI32(var R: TGreyReader): Integer;
begin
  Result := Integer(Cardinal(RU32(R)));
end;

procedure W8(S: TStream; V: Integer);
var
  B: Byte;
begin
  B := V and 255;
  S.WriteBuffer(B, 1);
end;

procedure W16(S: TStream; V: Integer);
begin
  W8(S, V shr 8);
  W8(S, V);
end;

procedure W32(S: TStream; V: Int64);
begin
  W8(S, V shr 24);
  W8(S, V shr 16);
  W8(S, V shr 8);
  W8(S, V);
end;

procedure WLen(S: TStream; V: Int64; Big: Boolean);
begin
  if Big then W32(S, V shr 32);
  W32(S, V);
end;

procedure WCopy(S: TStream; const D: TBytes; Ofs, Len: Int64);
begin
  if Len > 0 then S.WriteBuffer(D[Ofs], Len);
end;

procedure WBytes(S: TStream; const D: TBytes);
begin
  if Length(D) > 0 then S.WriteBuffer(D[0], Length(D));
end;

(* PackBits rows -> Dst (Count bytes); False when malformed *)
function UnpackRow(const D: TBytes; Ofs, Len: Int64; var Dst: TBytes; DOfs, Count: Integer): Boolean;
var
  P, E: Int64;
  N, K, Done: Integer;
begin
  Result := False;
  P := Ofs;
  E := Ofs + Len;
  Done := 0;
  while (Done < Count) and (P < E) do
  begin
    N := D[P];
    Inc(P);
    if N < 128 then
    begin
      N := N + 1;
      if (P + N > E) or (Done + N > Count) then Exit;
      Move(D[P], Dst[DOfs + Done], N);
      Inc(P, N);
      Inc(Done, N);
    end
    else if N > 128 then
    begin
      N := 257 - N;
      if (P >= E) or (Done + N > Count) then Exit;
      for K := 0 to N - 1 do Dst[DOfs + Done + K] := D[P];
      Inc(P);
      Inc(Done, N);
    end;
  end;
  Result := Done = Count;
end;

(* a layer channel (compression word included) -> RowB x H bytes *)
function DecodeChannel(const D: TBytes; Ofs, Len: Int64; RowB, H: Integer; Big: Boolean;
  out Plane: TBytes): Boolean;
var
  Comp, Y: Integer;
  P, CntP, RowLen: Int64;
begin
  Result := False;
  Plane := nil;
  if Len < 2 then Exit;
  Comp := (D[Ofs] shl 8) or D[Ofs + 1];
  SetLength(Plane, Int64(RowB) * H);
  if Comp = 0 then
  begin
    if Len - 2 < Int64(RowB) * H then Exit;
    if Length(Plane) > 0 then Move(D[Ofs + 2], Plane[0], Length(Plane));
    Exit(True);
  end;
  if Comp <> 1 then Exit;
  CntP := Ofs + 2;
  if Big then P := CntP + Int64(H) * 4 else P := CntP + Int64(H) * 2;
  if P > Ofs + Len then Exit;
  for Y := 0 to H - 1 do
  begin
    if Big then
      RowLen := (Int64(D[CntP + Y * 4]) shl 24) or (D[CntP + Y * 4 + 1] shl 16) or
        (D[CntP + Y * 4 + 2] shl 8) or D[CntP + Y * 4 + 3]
    else
      RowLen := (D[CntP + Y * 2] shl 8) or D[CntP + Y * 2 + 1];
    if P + RowLen > Ofs + Len then Exit;
    if not UnpackRow(D, P, RowLen, Plane, Y * RowB, RowB) then Exit;
    Inc(P, RowLen);
  end;
  Result := True;
end;

(* RowB x H bytes -> compression word + RLE rows *)
function EncodeChannel(const Plane: TBytes; RowB, H: Integer; Big: Boolean): TBytes;
var
  M: TMemoryStream;
  Rows: array of TBytes;
  Row: TBytes;
  Y: Integer;
begin
  Result := nil;
  M := TMemoryStream.Create;
  try
    W16(M, 1);
    SetLength(Rows, H);
    SetLength(Row, RowB);
    for Y := 0 to H - 1 do
    begin
      if RowB > 0 then Move(Plane[Y * RowB], Row[0], RowB);
      Rows[Y] := PackBitsEncode(Row, RowB);
      if Big then W32(M, Length(Rows[Y])) else W16(M, Length(Rows[Y]));
    end;
    for Y := 0 to H - 1 do WBytes(M, Rows[Y]);
    SetLength(Result, M.Size);
    if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
  finally
    M.Free;
  end;
end;

(* round10: big-endian 32-bit floats, for 32-bit files *)
function GetBeFloat(const A: TBytes; I: Integer): Single;
var
  C: Cardinal;
begin
  C := (Cardinal(A[I]) shl 24) or (Cardinal(A[I + 1]) shl 16) or (Cardinal(A[I + 2]) shl 8) or A[I + 3];
  Move(C, Result, 4);
end;

procedure PutBeFloat(var A: TBytes; I: Integer; V: Single);
var
  C: Cardinal;
begin
  Move(V, C, 4);
  A[I] := C shr 24;
  A[I + 1] := (C shr 16) and 255;
  A[I + 2] := (C shr 8) and 255;
  A[I + 3] := C and 255;
end;

(* grey from three planes of Count samples of Bps bytes (big-endian);
   False when they are all equal (R can be kept as it is) *)
function GreyPlane(const R, G, B: TBytes; Bps: Integer; out Grey: TBytes): Boolean;
var
  I, N: Integer;
  VR, VG, VB, V: Cardinal;
begin
  Grey := nil;
  Result := False;
  N := Length(R);
  if (Length(G) <> N) or (Length(B) <> N) then Exit;
  for I := 0 to N - 1 do
    if (R[I] <> G[I]) or (R[I] <> B[I]) then
    begin
      Result := True;
      Break;
    end;
  if not Result then Exit;
  SetLength(Grey, N);
  if Bps = 4 then
  begin
    (* round10: 32-bit floats (big-endian), mixed with the same weights *)
    I := 0;
    while I + 3 < N do
    begin
      PutBeFloat(Grey, I, GetBeFloat(R, I) * (77 / 256) + GetBeFloat(G, I) * (150 / 256) +
        GetBeFloat(B, I) * (29 / 256));
      Inc(I, 4);
    end;
  end
  else if Bps = 2 then
  begin
    I := 0;
    while I + 1 < N do
    begin
      VR := (R[I] shl 8) or R[I + 1];
      VG := (G[I] shl 8) or G[I + 1];
      VB := (B[I] shl 8) or B[I + 1];
      V := (VR * 77 + VG * 150 + VB * 29) shr 8;
      Grey[I] := V shr 8;
      Grey[I + 1] := V and 255;
      Inc(I, 2);
    end;
  end
  else
    for I := 0 to N - 1 do
      Grey[I] := (R[I] * 77 + G[I] * 150 + B[I] * 29) shr 8;
end;

(* Levels / Curves of a grey file: Photoshop keeps the grey channel's
   settings in the grey channel's record (record 1 of 'levl'; bit 1 of
   'curv' and channel 1 of its 'Crv ' part), not in the composite's. The
   block written for the RGB document becomes that; nil = unchanged. *)
function GreyAdjustmentBlock(const D: TBytes; const Key: string; Ofs, Len: Int64): TBytes;
type
  TPtArr = array of Integer;
var
  M: TMemoryStream;
  I, J, N, Pick, Mask: Integer;
  P, Rec0, Rec1: Int64;
  Cnt: array[0..3] of Integer;
  Pts: array[0..3] of TPtArr;
  Ident: array[0..3] of Boolean;
const
  IdLev: array[0..4] of Integer = (0, 255, 0, 255, 100);

  function U16At(Q: Int64): Integer;
  begin
    Result := (D[Q] shl 8) or D[Q + 1];
  end;

  function LevIdent(Rec: Int64): Boolean;
  var
    K: Integer;
  begin
    Result := True;
    for K := 0 to 4 do
      if U16At(Rec + K * 2) <> IdLev[K] then Result := False;
  end;

  procedure WCurve(C: Integer);
  var
    K: Integer;
  begin
    W16(M, Cnt[C]);
    for K := 0 to Cnt[C] * 2 - 1 do W16(M, Pts[C][K]);
  end;

begin
  Result := nil;
  M := TMemoryStream.Create;
  try
    if Key = 'levl' then
    begin
      (* u16 version, records of five u16 (composite, then the channels) *)
      if Len < 2 + 4 * 10 then Exit;
      Rec0 := Ofs + 2;
      Rec1 := Ofs + 12;
      if LevIdent(Rec0) then Exit; (* the grey record holds it already *)
      if not LevIdent(Rec1) and not LevIdent(Ofs + 22) then Exit; (* not one of ours *)
      Result := Copy(D, Ofs, Len);
      for J := 0 to 9 do
      begin
        Result[12 + J] := D[Rec0 + J];
        Result[2 + J] := D[Ofs + 32 + J]; (* an identity record *)
      end;
      if not LevIdent(Ofs + 32) then
        for J := 0 to 4 do
        begin
          Result[2 + J * 2] := IdLev[J] shr 8;
          Result[3 + J * 2] := IdLev[J] and 255;
        end;
      Exit;
    end;
    if Key <> 'curv' then Exit;
    (* u8 0 (1 = the mapping form, left alone), u16 version, u32 channel
       bits, a curve (u16 count, count x (y, x)) per bit *)
    if (Len < 7) or (D[Ofs] <> 0) then Exit;
    Mask := (D[Ofs + 3] shl 24) or (D[Ofs + 4] shl 16) or (D[Ofs + 5] shl 8) or D[Ofs + 6];
    if (Mask and 1) = 0 then Exit; (* no composite curve: already a grey file's *)
    if (Mask and not 15) <> 0 then Exit;
    P := Ofs + 7;
    for I := 0 to 3 do
    begin
      Cnt[I] := 0;
      Pts[I] := nil;
      Ident[I] := True;
      if (Mask and (1 shl I)) = 0 then Continue;
      if P + 2 > Ofs + Len then Exit;
      N := U16At(P);
      Inc(P, 2);
      if P + N * 4 > Ofs + Len then Exit;
      Cnt[I] := N;
      SetLength(Pts[I], N * 2);
      for J := 0 to N * 2 - 1 do Pts[I][J] := U16At(P + J * 2);
      Inc(P, N * 4);
      (* (y, x) pairs: identity = none, or 0,0 and 255,255 *)
      Ident[I] := (N = 0) or ((N = 2) and (Pts[I][0] = 0) and (Pts[I][1] = 0) and
        (Pts[I][2] = 255) and (Pts[I][3] = 255));
    end;
    if not Ident[0] then Pick := 0
    else if ((Mask and 2) <> 0) and not Ident[1] then Pick := 1
    else Pick := 0;
    W8(M, 0);
    W16(M, 1);
    W32(M, 2);
    WCurve(Pick);
    W8(M, Ord('C'));
    W8(M, Ord('r'));
    W8(M, Ord('v'));
    W8(M, Ord(' '));
    W16(M, 4);
    W32(M, 1);
    W16(M, 1);
    WCurve(Pick);
    while M.Size mod 4 <> 0 do W8(M, 0);
    SetLength(Result, M.Size);
    Move(M.Memory^, Result[0], M.Size);
  finally
    M.Free;
  end;
end;

(* the extra data of a layer record (mask data, blending ranges, name,
   blocks) with the adjustment blocks of a grey file; nil = unchanged *)
function GreyExtra(const D: TBytes; Ofs, Len: Int64; Big: Boolean): TBytes;
var
  R: TGreyReader;
  M: TMemoryStream;
  E, N, BlkLen, BlkStart, Copied: Int64;
  Sig, Key: string;
  K: Integer;
  NB: TBytes;
  Changed: Boolean;

  function Key4: string;
  var
    I: Integer;
  begin
    Need(R, 4);
    Result := '';
    for I := 0 to 3 do Result := Result + Char(R.D[R.P + I]);
    Inc(R.P, 4);
  end;

begin
  Result := nil;
  R.D := D;
  R.P := Ofs;
  E := Ofs + Len;
  N := RU32(R);   (* mask data *)
  Inc(R.P, N);
  if R.P > E then Exit;
  N := RU32(R);   (* blending ranges *)
  Inc(R.P, N);
  if R.P >= E then Exit;
  K := RU8(R);    (* Pascal name, padded to 4 *)
  Inc(R.P, ((K + 1 + 3) and not 3) - 1);
  Changed := False;
  Copied := Ofs;
  M := TMemoryStream.Create;
  try
    while R.P + 12 <= E do
    begin
      BlkStart := R.P;
      Sig := Key4;
      if (Sig <> '8BIM') and (Sig <> '8B64') then Break;
      Key := Key4;
      if Big and PsdIsBigKey(Key) then BlkLen := RLen(R, True) else BlkLen := RU32(R);
      if R.P + BlkLen > E then Break;
      if (Key = 'levl') or (Key = 'curv') then
      begin
        NB := GreyAdjustmentBlock(D, Key, R.P, BlkLen);
        if NB <> nil then
        begin
          WCopy(M, D, Copied, BlkStart + 8 - Copied);
          W32(M, Length(NB));
          WBytes(M, NB);
          Copied := R.P + BlkLen;
          Changed := True;
        end;
      end;
      Inc(R.P, BlkLen);
    end;
    if not Changed then Exit;
    WCopy(M, D, Copied, E - Copied);
    SetLength(Result, M.Size);
    Move(M.Memory^, Result[0], M.Size);
  finally
    M.Free;
  end;
end;

function PsdRgbToGrey(const Src: TBytes; const Icc: TBytes): TBytes;
var
  R: TGreyReader;
  O, LI: TMemoryStream;
  D: TBytes;
  Big: Boolean;
  Ver, Channels, W, H, Depth, Mode, Bps, I, J, K, NRec, NewN, C, Comp: Integer;
  Len, LMStart, LMEnd, LIStart, LIEnd, ResStart, ResLen, P, DataAt, RowLen: Int64;
  Recs: TGreyRecArray;
  CR, CG, CB: Integer;
  PR, PG, PB, PGrey: TBytes;
  RowB, LW, LH: Integer;
  HasIcc: Boolean;
  Counts: array of array of Int64;
  ChanStart: array of Int64;
begin
  Result := nil;
  D := Copy(Src, 0, Length(Src));
  R.D := D;
  R.P := 0;
  Need(R, 26);
  if (D[0] <> Ord('8')) or (D[1] <> Ord('B')) or (D[2] <> Ord('P')) or (D[3] <> Ord('S')) then GFail('not a PSD file');
  R.P := 4;
  Ver := RU16(R);
  Big := Ver = 2;
  R.P := 12;
  Channels := RU16(R);
  H := RU32(R);
  W := RU32(R);
  Depth := RU16(R);
  Mode := RU16(R);
  if Mode = 1 then Exit(D); (* greyscale already *)
  if (Mode <> 3) or (Channels < 3) then GFail('not an RGB file');
  if not (Depth in [8, 16, 32]) then GFail('unsupported depth'); (* round10: 32 *)
  Bps := Depth div 8;
  O := TMemoryStream.Create;
  LI := TMemoryStream.Create;
  try
    (* header *)
    WCopy(O, D, 0, 12);
    W16(O, Channels - 2);
    W32(O, H);
    W32(O, W);
    W16(O, Depth);
    W16(O, 1);
    (* colour mode data *)
    Len := RU32(R);
    Need(R, Len);
    W32(O, Len);
    WCopy(O, D, R.P, Len);
    Inc(R.P, Len);
    (* image resources (+ the grey profile) *)
    ResLen := RU32(R);
    Need(R, ResLen);
    ResStart := R.P;
    HasIcc := False;
    P := ResStart;
    while P + 12 <= ResStart + ResLen do
    begin
      if ((D[P + 4] shl 8) or D[P + 5]) = 1039 then HasIcc := True;
      K := D[P + 6];
      Inc(P, 6 + ((K + 2) and not 1));
      if P + 4 > ResStart + ResLen then Break;
      Len := (Int64(D[P]) shl 24) or (D[P + 1] shl 16) or (D[P + 2] shl 8) or D[P + 3];
      Inc(P, 4 + Len + (Len and 1));
    end;
    if (Length(Icc) > 0) and not HasIcc then
    begin
      W32(O, ResLen + 12 + Length(Icc) + (Length(Icc) and 1));
      WCopy(O, D, ResStart, ResLen);
      O.WriteBuffer(AnsiString('8BIM')[1], 4);
      W16(O, 1039);
      W16(O, 0);
      W32(O, Length(Icc));
      WBytes(O, Icc);
      if Odd(Length(Icc)) then W8(O, 0);
    end
    else
    begin
      W32(O, ResLen);
      WCopy(O, D, ResStart, ResLen);
    end;
    R.P := ResStart + ResLen;
    (* layer and mask information *)
    Len := RLen(R, Big);
    Need(R, Len);
    LMStart := R.P;
    LMEnd := LMStart + Len;
    if Len = 0 then
      WLen(O, 0, Big)
    else
    begin
      Len := RLen(R, Big);
      LIStart := R.P;
      LIEnd := LIStart + Len;
      if LIEnd > LMEnd then GFail('bad layer info');
      if Len > 0 then
      begin
        NRec := Abs(SmallInt(RU16(R)));
        W16(LI, (D[LIStart] shl 8) or D[LIStart + 1]);
        SetLength(Recs, NRec);
        for I := 0 to NRec - 1 do
        begin
          Recs[I].Top := RI32(R);
          Recs[I].Left := RI32(R);
          Recs[I].Bottom := RI32(R);
          Recs[I].Right := RI32(R);
          C := RU16(R);
          SetLength(Recs[I].Chans, C);
          for J := 0 to C - 1 do
          begin
            Recs[I].Chans[J].Id := SmallInt(RU16(R));
            Recs[I].Chans[J].Len := RLen(R, Big);
          end;
          Recs[I].HdrOfs := R.P;
          Need(R, 12);
          Inc(R.P, 12); (* blend signature and key, opacity, clipping, flags, filler *)
          Len := RU32(R);
          Need(R, Len);
          Recs[I].NewExtra := GreyExtra(D, R.P, Len, Big);
          Inc(R.P, Len);
          Recs[I].HdrLen := R.P - Recs[I].HdrOfs;
        end;
        (* channel data *)
        for I := 0 to NRec - 1 do
          for J := 0 to High(Recs[I].Chans) do
          begin
            Recs[I].Chans[J].Ofs := R.P;
            Need(R, Recs[I].Chans[J].Len);
            Inc(R.P, Recs[I].Chans[J].Len);
          end;
        (* the grey channel of each record *)
        for I := 0 to NRec - 1 do
        begin
          CR := -1;
          CG := -1;
          CB := -1;
          for J := 0 to High(Recs[I].Chans) do
            case Recs[I].Chans[J].Id of
              0: CR := J;
              1: CG := J;
              2: CB := J;
            end;
          if (CR < 0) or (CG < 0) or (CB < 0) then Continue;
          LW := Recs[I].Right - Recs[I].Left;
          LH := Recs[I].Bottom - Recs[I].Top;
          if (LW <= 0) or (LH <= 0) then Continue;
          RowB := LW * Bps;
          if DecodeChannel(D, Recs[I].Chans[CR].Ofs, Recs[I].Chans[CR].Len, RowB, LH, Big, PR) and
            DecodeChannel(D, Recs[I].Chans[CG].Ofs, Recs[I].Chans[CG].Len, RowB, LH, Big, PG) and
            DecodeChannel(D, Recs[I].Chans[CB].Ofs, Recs[I].Chans[CB].Len, RowB, LH, Big, PB) then
            if GreyPlane(PR, PG, PB, Bps, PGrey) then
            begin
              if Bps = 4 then
              begin
                (* round10: 32-bit channels stay uncompressed, as written *)
                SetLength(Recs[I].Chans[CR].NewData, 2 + Length(PGrey));
                Recs[I].Chans[CR].NewData[0] := 0;
                Recs[I].Chans[CR].NewData[1] := 0;
                if Length(PGrey) > 0 then Move(PGrey[0], Recs[I].Chans[CR].NewData[2], Length(PGrey));
              end
              else
                Recs[I].Chans[CR].NewData := EncodeChannel(PGrey, RowB, LH, Big);
            end;
        end;
        (* the records again, without channels 1 and 2 *)
        for I := 0 to NRec - 1 do
        begin
          W32(LI, Recs[I].Top);
          W32(LI, Recs[I].Left);
          W32(LI, Recs[I].Bottom);
          W32(LI, Recs[I].Right);
          NewN := 0;
          for J := 0 to High(Recs[I].Chans) do
            if (Recs[I].Chans[J].Id <> 1) and (Recs[I].Chans[J].Id <> 2) then Inc(NewN);
          W16(LI, NewN);
          for J := 0 to High(Recs[I].Chans) do
            if (Recs[I].Chans[J].Id <> 1) and (Recs[I].Chans[J].Id <> 2) then
            begin
              W16(LI, Recs[I].Chans[J].Id and $FFFF);
              if Recs[I].Chans[J].NewData <> nil then WLen(LI, Length(Recs[I].Chans[J].NewData), Big)
              else WLen(LI, Recs[I].Chans[J].Len, Big);
            end;
          if Recs[I].NewExtra <> nil then
          begin
            WCopy(LI, D, Recs[I].HdrOfs, 12);
            W32(LI, Length(Recs[I].NewExtra));
            WBytes(LI, Recs[I].NewExtra);
          end
          else
            WCopy(LI, D, Recs[I].HdrOfs, Recs[I].HdrLen);
        end;
        for I := 0 to NRec - 1 do
          for J := 0 to High(Recs[I].Chans) do
            if (Recs[I].Chans[J].Id <> 1) and (Recs[I].Chans[J].Id <> 2) then
            begin
              if Recs[I].Chans[J].NewData <> nil then WBytes(LI, Recs[I].Chans[J].NewData)
              else WCopy(LI, D, Recs[I].Chans[J].Ofs, Recs[I].Chans[J].Len);
            end;
        if Odd(LI.Size) then W8(LI, 0);
      end;
      (* section: the new layer info, then the rest as it was *)
      WLen(O, (Ord(Big) * 4 + 4) + LI.Size + (LMEnd - LIEnd), Big);
      WLen(O, LI.Size, Big);
      O.CopyFrom(LI, 0);
      WCopy(O, D, LIEnd, LMEnd - LIEnd);
    end;
    R.P := LMEnd;
    (* merged image: grey (from R, G, B) and the alpha channel *)
    if R.P + 2 <= Length(D) then
    begin
      Comp := RU16(R);
      RowB := W * Bps;
      SetLength(Counts, Channels);
      SetLength(ChanStart, Channels);
      SetLength(PR, 0);
      if Comp = 1 then
      begin
        for C := 0 to Channels - 1 do
        begin
          SetLength(Counts[C], H);
          for J := 0 to H - 1 do
            if Big then Counts[C][J] := RU32(R) else Counts[C][J] := RU16(R);
        end;
        DataAt := R.P;
        P := DataAt;
        for C := 0 to Channels - 1 do
        begin
          ChanStart[C] := P;
          for J := 0 to H - 1 do Inc(P, Counts[C][J]);
        end;
        if P > Length(D) then GFail('merged image too short');
        (* decode R, G, B *)
        SetLength(PR, Int64(RowB) * H);
        SetLength(PG, Int64(RowB) * H);
        SetLength(PB, Int64(RowB) * H);
        for C := 0 to 2 do
        begin
          P := ChanStart[C];
          for J := 0 to H - 1 do
          begin
            RowLen := Counts[C][J];
            case C of
              0: if not UnpackRow(D, P, RowLen, PR, J * RowB, RowB) then GFail('bad merged image');
              1: if not UnpackRow(D, P, RowLen, PG, J * RowB, RowB) then GFail('bad merged image');
            else
              if not UnpackRow(D, P, RowLen, PB, J * RowB, RowB) then GFail('bad merged image');
            end;
            Inc(P, RowLen);
          end;
        end;
        if GreyPlane(PR, PG, PB, Bps, PGrey) then
        begin
          (* grey re-encoded; the other kept channels as they were *)
          W16(O, 1);
          PGrey := EncodeChannel(PGrey, RowB, H, Big); (* compression word + counts + rows *)
          K := 2;
          if Big then P := Int64(H) * 4 else P := Int64(H) * 2;
          WCopy(O, PGrey, K, P);
          for C := 3 to Channels - 1 do
            for J := 0 to H - 1 do
              if Big then W32(O, Counts[C][J]) else W16(O, Counts[C][J]);
          WCopy(O, PGrey, K + P, Length(PGrey) - K - P);
        end
        else
        begin
          W16(O, 1);
          for C := 0 to Channels - 1 do
            if (C <> 1) and (C <> 2) then
              for J := 0 to H - 1 do
                if Big then W32(O, Counts[C][J]) else W16(O, Counts[C][J]);
          P := ChanStart[0];
          WCopy(O, D, P, ChanStart[1] - P);
        end;
        for C := 3 to Channels - 1 do
        begin
          if C + 1 < Channels then P := ChanStart[C + 1]
          else
          begin
            P := ChanStart[C];
            for J := 0 to H - 1 do Inc(P, Counts[C][J]);
          end;
          WCopy(O, D, ChanStart[C], P - ChanStart[C]);
        end;
      end
      else if Comp = 0 then
      begin
        Len := Int64(RowB) * H;
        Need(R, Len * Channels);
        PR := Copy(D, R.P, Len);
        PG := Copy(D, R.P + Len, Len);
        PB := Copy(D, R.P + 2 * Len, Len);
        W16(O, 0);
        if GreyPlane(PR, PG, PB, Bps, PGrey) then WBytes(O, PGrey) else WBytes(O, PR);
        WCopy(O, D, R.P + 3 * Len, Len * (Channels - 3));
      end
      else
        GFail('unsupported merged image compression');
    end;
    SetLength(Result, O.Size);
    if O.Size > 0 then Move(O.Memory^, Result[0], O.Size);
  finally
    O.Free;
    LI.Free;
  end;
end;

initialization
  AdjustNewLayerHook := NewLayerHook;
  DocGreyModeHook := GreyDocSetMode;
  RegisterFxpChunk(GreyChunkId, SaveGreyChunk, LoadGreyChunk);
  RegisterUndoExtension(GreyUndoCapture, GreyUndoRestore);
end.
