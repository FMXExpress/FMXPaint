unit ImgPsd;

(*
  FMXPaint - Adobe Photoshop (.psd) reader/writer, layers <-> objects.

  Read:  RGB, greyscale and indexed images, 8 or 16 bits per channel
         (a 16-bit file opens as a 16-bit document, see ImgHiBit). Layers become objects: name (Pascal name,
         or the Unicode 'luni' block when present), bounds -> Left/Top,
         opacity, visibility, blend mode, transparency channel (-1).
         Raw, PackBits (RLE) and ZIP (with or without prediction) channel
         data. A plain user layer mask (channel -2) is multiplied into the
         object's alpha. Group folders are flattened: their divider records
         are dropped, their child layers are kept and inherit the folder's
         visibility and opacity. 16-bit files keep their layers in the
         'Lr16' block, which is read too. Without layers the merged
         composite image becomes the single object.
  Write: RGB 8-bit (16-bit for a 16-bit document unless PsdSave8 is set),
         one layer per object (name + 'luni', bounds, opacity,
         visibility, blend mode, RLE channels incl. transparency), the
         resolution resource and the merged composite (RLE, RGBA).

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

function LoadPsdFromStream(S: TStream): TImgDocument;
procedure SavePsdToStream(Doc: TImgDocument; S: TStream);
function IsPsdSignature(const Header: TBytes): Boolean;

(* 4-char PSD blend keys ('norm', 'mul ', ...) *)
function PsdKeyToBlend(const Key: string): TBlendMode;
function BlendToPsdKey(M: TBlendMode): string;

implementation

uses
  ImgAdjust; (* adjustment layers *)

type
  TIntArray = array of Integer;
  TBytesArray = array of TBytes;

  TRd = record
    D: TBytes;
    P: Integer;
    Lim: Integer;
  end;

  TPsdLayer = record
    Top, Left, Bottom, Right: Integer;
    NCh: Integer;
    ChId: TIntArray;
    ChLen: TIntArray;
    Planes: TBytesArray;
    Planes16: TBytesArray;   (* hibit: big-endian 16-bit samples of 16-bit files *)
    Blend: string;
    Opacity, Flags: Byte;
    HasMask: Boolean;
    MTop, MLeft, MBottom, MRight: Integer;
    MDefault, MFlags: Byte;
    Name: string;
    Section: Integer;
  end;
  TPsdLayerArray = array of TPsdLayer;

const
  MaxPsdDim = 30000;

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

(* a length field: must fit in what is left *)
function Len32(var R: TRd): Integer;
var
  V: Cardinal;
begin
  V := U32(R);
  if Int64(V) > R.Lim - R.P then Fail('PSD: section length exceeds file size');
  Result := Integer(V);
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
  if (Start < 0) or (Result.Lim > R.Lim) then Fail('PSD: bad section bounds');
end;

(* ---------------- blend keys ---------------- *)

function PsdKeyToBlend(const Key: string): TBlendMode;
begin
  if Key = 'mul ' then Result := bmMultiply
  else if Key = 'scrn' then Result := bmScreen
  else if Key = 'over' then Result := bmOverlay
  else if Key = 'dark' then Result := bmDarken
  else if Key = 'lite' then Result := bmLighten
  else if Key = 'diff' then Result := bmDifference
  else if Key = 'lddg' then Result := bmAdd
  else if Key = 'fsub' then Result := bmSubtract
  else if Key = 'div ' then Result := bmColorDodge
  else if Key = 'idiv' then Result := bmColorBurn
  else Result := bmNormal;
end;

function BlendToPsdKey(M: TBlendMode): string;
begin
  case M of
    bmMultiply: Result := 'mul ';
    bmScreen: Result := 'scrn';
    bmOverlay: Result := 'over';
    bmDarken: Result := 'dark';
    bmLighten: Result := 'lite';
    bmDifference: Result := 'diff';
    bmAdd: Result := 'lddg';
    bmSubtract: Result := 'fsub';
    bmColorDodge: Result := 'div ';
    bmColorBurn: Result := 'idiv';
  else
    Result := 'norm';
  end;
end;

function IsPsdSignature(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 6) and (Header[0] = Ord('8')) and (Header[1] = Ord('B')) and
    (Header[2] = Ord('P')) and (Header[3] = Ord('S')) and (Header[4] = 0) and (Header[5] = 1);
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

(* Decodes channel data whose compression word is at R.P and which ends at
   R.P + Len (Len < 0: until R.Lim, rows counted by the caller). *)
function DecodeChannel(var R: TRd; Len, W, H, Bps: Integer; out Raw16: TBytes): TBytes;
var
  Comp, Y, RowB, Sum, N, I, X: Integer;
  Counts: TIntArray;
  Buf: TBytes;
  Total, Stop: Int64;
  V: Integer;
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
  RowB := W * Bps;
  Total := Int64(RowB) * H;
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
        if Int64(H) * 2 + Int64(H) * 2 * ((RowB + 127) div 128) > Len - 2 then
          Fail('PSD: RLE channel data too short');
        SetLength(Counts, H);
        Sum := 0;
        for Y := 0 to H - 1 do
        begin
          Counts[Y] := U16(R);
          Inc(Sum, Counts[Y]);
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
        if Comp = 3 then
        begin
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
                V := ((Integer(Buf[I]) shl 8) or Buf[I + 1]) +
                  ((Integer(Buf[I - 2]) shl 8) or Buf[I - 1]);
                Buf[I] := (V shr 8) and $FF;
                Buf[I + 1] := V and $FF;
              end;
          end
          else
            Fail('PSD: unsupported prediction depth');
        end;
      end;
  else
    Fail('PSD: unknown channel compression ' + IntToStr(Comp));
  end;
  N := W * H;
  Result := ToPlane8(Buf, N, Bps);
  if Bps = 2 then Raw16 := Buf;
  R.P := Integer(Stop);
end;

(* ---------------- layer info ---------------- *)

function ReadLayerRecord(var R: TRd): TPsdLayer;
var
  I, ExtraLen, ExtraEnd, MLen, BLen, NLen, BlkLen, BlkEnd, N, K: Integer;
  Sig, Key: string;
  W: Integer;
  US: UnicodeString;
begin
  Result.Top := I32(R);
  Result.Left := I32(R);
  Result.Bottom := I32(R);
  Result.Right := I32(R);
  if (Int64(Result.Bottom) - Result.Top < 0) or (Int64(Result.Right) - Result.Left < 0) or
    (Int64(Result.Bottom) - Result.Top > MaxPsdDim) or (Int64(Result.Right) - Result.Left > MaxPsdDim) then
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
    Result.ChLen[I] := Len32(R);
  end;
  Sig := Key4(R);
  if Sig <> '8BIM' then Fail('PSD: bad layer record signature');
  Result.Blend := Key4(R);
  Result.Opacity := U8(R);
  U8(R); (* clipping *)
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
  Result.Section := 0;
  Result.Name := '';
  (* layer mask data *)
  MLen := Len32(R);
  if MLen > ExtraEnd - R.P then Fail('PSD: bad layer mask data');
  if MLen = 20 then
  begin
    Result.MTop := I32(R);
    Result.MLeft := I32(R);
    Result.MBottom := I32(R);
    Result.MRight := I32(R);
    Result.MDefault := U8(R);
    Result.MFlags := U8(R);
    Skip(R, MLen - 18);
    Result.HasMask := (Result.MFlags and 2) = 0;
  end
  else
    Skip(R, MLen);
  (* blending ranges *)
  BLen := Len32(R);
  if BLen > ExtraEnd - R.P then Fail('PSD: bad blending ranges');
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
  while R.P + 12 <= ExtraEnd do
  begin
    Sig := Key4(R);
    if (Sig <> '8BIM') and (Sig <> '8B64') then Break;
    Key := Key4(R);
    BlkLen := Len32(R);
    BlkEnd := R.P + BlkLen;
    if BlkEnd > ExtraEnd then Fail('PSD: bad additional layer info');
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
    end
    else if ((Key = 'lsct') or (Key = 'lsdk')) and (BlkLen >= 4) then
      Result.Section := Integer(U32(R));
    R.P := BlkEnd;
  end;
  R.P := ExtraEnd;
end;

procedure ReadLayerInfo(var R: TRd; Bps: Integer; IsRGB: Boolean; var Layers: TPsdLayerArray;
  out MergedAlpha: Boolean);
var
  Count, I, J, W, H: Integer;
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
      if Layers[I].ChId[J] = -2 then
      begin
        W := Layers[I].MRight - Layers[I].MLeft;
        H := Layers[I].MBottom - Layers[I].MTop;
        if not Layers[I].HasMask then
        begin
          W := 0;
          H := 0;
        end;
        if (W < 0) or (H < 0) or (W > MaxPsdDim) or (H > MaxPsdDim) then
        begin
          W := 0;
          H := 0;
          Layers[I].HasMask := False;
        end;
        if (W = 0) or (H = 0) then
        begin
          Skip(R, Layers[I].ChLen[J]);
          Layers[I].HasMask := False;
          Continue;
        end;
      end
      else if Layers[I].ChId[J] < -1 then
      begin
        Skip(R, Layers[I].ChLen[J]);
        Continue;
      end
      else
      begin
        W := Layers[I].Right - Layers[I].Left;
        H := Layers[I].Bottom - Layers[I].Top;
      end;
      Layers[I].Planes[J] := DecodeChannel(R, Layers[I].ChLen[J], W, H, Bps, Layers[I].Planes16[J]);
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

function LayerToObject(const L: TPsdLayer; IsRGB: Boolean; Index: Integer): TImgObject;
var
  W, H, X, Y, I, PR, PG, PB, PA, PM, MW, MX, MY: Integer;
  P: PPixel;
  M: Integer;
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
    if L.HasMask then PM := FindPlane(L, -2) else PM := -1;
    MW := L.MRight - L.MLeft;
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
        if PM >= 0 then
        begin
          MX := L.Left + X - L.MLeft;
          MY := L.Top + Y - L.MTop;
          if (MX >= 0) and (MY >= 0) and (MX < MW) and (MY < L.MBottom - L.MTop) then
            M := L.Planes[PM][MY * MW + MX]
          else
            M := L.MDefault;
          P^.A := (P^.A * M + 127) div 255;
        end;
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
          if PG >= 0 then Q^.G := BE16(L.Planes16[PG], I) else Q^.G := 0;
          if PB >= 0 then Q^.B := BE16(L.Planes16[PB], I) else Q^.B := 0;
          if PA >= 0 then Q^.A := BE16(L.Planes16[PA], I) else Q^.A := 65535;
          if PM >= 0 then
          begin
            MX := L.Left + X - L.MLeft;
            MY := L.Top + Y - L.MTop;
            if (MX >= 0) and (MY >= 0) and (MX < MW) and (MY < L.MBottom - L.MTop) and
              (Length(L.Planes16[PM]) > 0) then
              M := BE16(L.Planes16[PM], MY * MW + MX)
            else
              M := L.MDefault * 257;
            Q^.A := (Int64(Q^.A) * M + 32767) div 65535;
          end;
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

function Unmatte16(C, A: Integer): Word;
var
  V: Int64;
begin
  V := ((Int64(C) - (65535 - A)) * 65535 + A div 2) div A;
  if V < 0 then V := 0;
  if V > 65535 then V := 65535;
  Result := V;
end;

(* ---------------- loader ---------------- *)

function LoadPsdBytes(const Data: TBytes): TImgDocument;
var
  R, Sub, LRd: TRd;
  Channels, W, H, Depth, Mode, Bps, Len, LMEnd, LILen, I, J, K, Comp, BlkLen, NBase: Integer;
  Pal: array[0..767] of Byte;
  HasPal, MergedAlpha: Boolean;
  Layers: TPsdLayerArray;
  ResEnd, RId, RNameLen, RSize, RNext: Integer;
  HRes: Cardinal;
  HUnit: Integer;
  DPI: Integer;
  Sig, Key: string;
  MinBytes, Total: Int64;
  MergedPos: Integer;
  Planes: TBytesArray;
  Counts: TIntArray;
  Buf: TBytes;
  Obj: TImgObject;
  P: PPixel;
  Doc: TImgDocument;
  StackVis: array of Boolean;
  StackOp: array of Integer;
  SP, V, Op, Added: Integer;
  Vis: Boolean;
  Objs: array of TImgObject;
  Planes16: TBytesArray;  (* hibit *)
  Hi: TRaster16;
  Q: PPixel16;
  A16: Integer;
begin
  Planes16 := nil;
  R.D := Data;
  R.P := 0;
  R.Lim := Length(Data);
  if Key4(R) <> '8BPS' then Fail('Not a Photoshop file');
  V := U16(R);
  if V = 2 then Fail('PSD: large document format (PSB) is not supported');
  if V <> 1 then Fail('PSD: unknown version');
  Skip(R, 6);
  Channels := U16(R);
  H := Integer(U32(R));
  W := Integer(U32(R));
  Depth := U16(R);
  Mode := U16(R);
  if (Channels < 1) or (Channels > 56) then Fail('PSD: bad channel count');
  if (W < 1) or (H < 1) or (W > MaxPsdDim) or (H > MaxPsdDim) then Fail('PSD: unsupported image size');
  case Depth of
    8: Bps := 1;
    16: Bps := 2;
  else
    Fail('PSD: unsupported bit depth ' + IntToStr(Depth));
    Bps := 1;
  end;
  if not (Mode in [1, 2, 3]) then Fail('PSD: unsupported colour mode ' + IntToStr(Mode));
  if (Mode = 3) and (Channels < 3) then Fail('PSD: RGB image with too few channels');
  if (Mode = 2) and (Depth <> 8) then Fail('PSD: bad indexed image');
  (* colour mode data *)
  Len := Len32(R);
  HasPal := (Mode = 2) and (Len >= 768);
  if HasPal then Move(R.D[R.P], Pal[0], 768);
  if (Mode = 2) and not HasPal then Fail('PSD: palette missing');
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
    end;
    if RNext > ResEnd then Break;
    Sub.P := RNext;
  end;
  R.P := ResEnd;
  (* layer and mask information *)
  Len := Len32(R);
  LMEnd := R.P + Len;
  MergedPos := LMEnd;
  MergedAlpha := False;
  SetLength(Layers, 0);
  (* the merged image is required; check it is plausible before allocating *)
  begin
    Sub := SubReader(R, MergedPos, R.Lim - MergedPos);
    Comp := U16(Sub);
    Total := Int64(W) * H * Bps * Channels;
    case Comp of
      0: MinBytes := Total;
      1: MinBytes := Int64(Channels) * H * 2 * (1 + (W * Bps + 127) div 128);
      2, 3: MinBytes := (Total - 4096) div 1040;
    else
      Fail('PSD: unknown compression of the merged image');
      MinBytes := 0;
    end;
    if Sub.Lim - Sub.P < MinBytes then Fail('PSD: merged image data too short');
  end;
  if Len > 0 then
  begin
    Sub := SubReader(R, R.P, Len);
    LILen := Len32(Sub);
    if LILen > 0 then
    begin
      LRd := SubReader(Sub, Sub.P, LILen);
      ReadLayerInfo(LRd, Bps, Mode = 3, Layers, MergedAlpha);
    end;
    Sub.P := Sub.P + LILen;
    if Sub.P + 4 <= LMEnd then
    begin
      K := Len32(Sub); (* global layer mask info *)
      Skip(Sub, K);
    end;
    (* tagged blocks: 16-bit files keep their layers in Lr16 *)
    while Sub.P + 12 <= LMEnd do
    begin
      Sig := Key4(Sub);
      if (Sig <> '8BIM') and (Sig <> '8B64') then
      begin
        (* some writers pad: try to resync on the next 4-byte boundary *)
        Break;
      end;
      Key := Key4(Sub);
      BlkLen := Len32(Sub);
      if ((Key = 'Lr16') or (Key = 'Layr')) and (Length(Layers) = 0) and (BlkLen > 0) then
      begin
        LRd := SubReader(Sub, Sub.P, BlkLen);
        ReadLayerInfo(LRd, Bps, Mode = 3, Layers, MergedAlpha);
      end;
      Sub.P := Sub.P + BlkLen;
      while (Sub.P < LMEnd) and ((Sub.P - (R.P)) mod 2 <> 0) do Inc(Sub.P);
      if Sub.P > LMEnd then Break;
    end;
  end;
  R.P := MergedPos;

  Doc := TImgDocument.Create(W, H, clTransparentPx);
  try
    if DPI > 0 then Doc.DPI := DPI;
    if Mode = 3 then NBase := 3 else NBase := 1;
    Added := 0;
    if (Length(Layers) > 0) and (Mode <> 2) then
    begin
      (* flatten groups: walk top-down, folders push, dividers pop *)
      SetLength(Objs, Length(Layers));
      SetLength(StackVis, Length(Layers) + 1);
      SetLength(StackOp, Length(Layers) + 1);
      SP := 0;
      Vis := True;
      Op := 255;
      for I := High(Layers) downto 0 do
      begin
        Objs[I] := nil;
        case Layers[I].Section of
          1, 2:
            begin
              StackVis[SP] := Vis;
              StackOp[SP] := Op;
              Inc(SP);
              Vis := Vis and ((Layers[I].Flags and 2) = 0);
              Op := (Op * Layers[I].Opacity + 127) div 255;
            end;
          3:
            if SP > 0 then
            begin
              Dec(SP);
              Vis := StackVis[SP];
              Op := StackOp[SP];
            end;
        else
          begin
            Objs[I] := LayerToObject(Layers[I], Mode = 3, I);
            Objs[I].Visible := Objs[I].Visible and Vis;
            Objs[I].Opacity := (Objs[I].Opacity * Op + 127) div 255;
            (* planes are no longer needed *)
            for J := 0 to Layers[I].NCh - 1 do SetLength(Layers[I].Planes[J], 0);
          end;
        end;
      end;
      for I := 0 to High(Objs) do
        if Objs[I] <> nil then
        begin
          Doc.ActiveIndex := Doc.Count - 1;
          Doc.AddObject(Objs[I]);
          Objs[I] := nil;
          Inc(Added);
        end;
    end;
    if Added > 0 then
      Doc.DeleteObject(0)
    else
    begin
      (* merged composite *)
      Comp := U16(R);
      SetLength(Planes, Channels);
      SetLength(Planes16, Channels);
      Total := Int64(W) * H * Bps;
      case Comp of
        0:
          for I := 0 to Channels - 1 do
          begin
            Need(R, Total);
            SetLength(Buf, Total);
            Move(R.D[R.P], Buf[0], Total);
            Inc(R.P, Integer(Total));
            Planes[I] := ToPlane8(Buf, W * H, Bps);
            if Bps = 2 then Planes16[I] := Copy(Buf);
          end;
        1:
          begin
            SetLength(Counts, Channels * H);
            for I := 0 to Channels * H - 1 do Counts[I] := U16(R);
            for I := 0 to Channels - 1 do
            begin
              SetLength(Buf, Total);
              for J := 0 to H - 1 do
              begin
                Need(R, Counts[I * H + J]);
                UnpackRow(R.D, R.P, Counts[I * H + J], Buf, J * W * Bps, W * Bps);
                Inc(R.P, Counts[I * H + J]);
              end;
              Planes[I] := ToPlane8(Buf, W * H, Bps);
              if Bps = 2 then Planes16[I] := Copy(Buf);
            end;
          end;
      else
        begin
          if Total * Channels > MaxInt - 16 then Fail('PSD: merged image too large');
          Buf := ZDecompressBuf(R.D, R.P, R.Lim - R.P, Integer(Total * Channels), False);
          for I := 0 to Channels - 1 do
          begin
            SetLength(Planes[I], W * H);
            for J := 0 to W * H - 1 do Planes[I][J] := Buf[Integer((Int64(I) * W * H + J) * Bps)];
            if Bps = 2 then Planes16[I] := Copy(Buf, Integer(Int64(I) * W * H * 2), W * H * 2);
          end;
        end;
      end;
      Obj := Doc[0];
      for J := 0 to H - 1 do
      begin
        P := Obj.Raster.PixelPtr(0, J);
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
          else if Mode = 3 then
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
          (* without layers the first extra channel is taken as transparency
             (as PIL and psd-tools do); Photoshop marks it with a negative
             layer count *)
          if (Mode <> 2) and (Channels > NBase) then
          begin
            P^.A := Planes[NBase][K];
            (* Photoshop stores the merged image composited over white *)
            if (P^.A > 0) and (P^.A < 255) then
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
      if (Bps = 2) and (Mode <> 2) and (Length(Planes16[0]) >= W * H * 2) then
      begin
        Hi := TRaster16.Create(W, H);
        Obj.Hi := Hi;
        for J := 0 to H - 1 do
        begin
          Q := Hi.PixelPtr(0, J);
          for I := 0 to W - 1 do
          begin
            K := J * W + I;
            Q^.R := BE16(Planes16[0], K);
            if Mode = 3 then
            begin
              Q^.G := BE16(Planes16[1], K);
              Q^.B := BE16(Planes16[2], K);
            end
            else
            begin
              Q^.G := Q^.R;
              Q^.B := Q^.R;
            end;
            if Channels > NBase then
            begin
              A16 := BE16(Planes16[NBase], K);
              Q^.A := A16;
              if (A16 > 0) and (A16 < 65535) then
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
        HiUpdateProxy(Obj);
      end;
    end;
    (* hibit: a 16-bit file opens as a 16-bit document *)
    if Bps = 2 then
    begin
      Doc.BitDepth := 16;
      Doc.SyncHi;
    end;
    Doc.ActiveIndex := Doc.Count - 1;
    Doc.Modified := False;
    Result := Doc;
  except
    for I := 0 to High(Objs) do Objs[I].Free;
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

(* RLE rows of a plane: counts (u16 each) into Cnt, data into Dat *)
procedure EncodePlaneRows(const Plane: TBytes; W, H: Integer; Cnt, Dat: TStream);
var
  Y: Integer;
  Row, Enc: TBytes;
begin
  SetLength(Row, W);
  for Y := 0 to H - 1 do
  begin
    Move(Plane[Y * W], Row[0], W);
    Enc := PackBitsEncode(Row, W);
    W16(Cnt, Length(Enc));
    WBuf(Dat, Enc);
  end;
end;

function EncodeLayerChannel(R: TRaster; C: Integer): TBytes;
var
  M, Cnt, Dat: TMemoryStream;
begin
  M := TMemoryStream.Create;
  Cnt := TMemoryStream.Create;
  Dat := TMemoryStream.Create;
  try
    if (R.Width = 0) or (R.Height = 0) then
      W16(M, 0)
    else
    begin
      W16(M, 1);
      EncodePlaneRows(ExtractPlane(R, C), R.Width, R.Height, Cnt, Dat);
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

(* ---- adjustment layers: written flattened into the layers below them ---- *)
procedure SavePsdBaked(Doc: TImgDocument; S: TStream);
var
  Tmp: TImgDocument;
begin
  Tmp := Doc.Clone;
  try
    BakeAdjustments(Tmp);
    SavePsdToStream(Tmp, S);
  finally
    Tmp.Free;
  end;
end;
(* ---- end adjustment layers ---- *)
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

function EncodeLayerChannel16(R: TRaster16; C: Integer): TBytes;
var
  M, Cnt, Dat: TMemoryStream;
begin
  M := TMemoryStream.Create;
  Cnt := TMemoryStream.Create;
  Dat := TMemoryStream.Create;
  try
    if (R.Width = 0) or (R.Height = 0) then
      W16(M, 0)
    else
    begin
      W16(M, 1);
      EncodePlaneRows(ExtractPlane16(R, C), R.Width * 2, R.Height, Cnt, Dat);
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

function Matte16(C, A: Integer): Word;
begin
  Result := (Int64(C) * A + Int64(65535) * (65535 - A) + 32767) div 65535;
end;

procedure SavePsdToStream(Doc: TImgDocument; S: TStream);
const
  ChIds: array[0..3] of Integer = (-1, 0, 1, 2);
  ChSrc: array[0..3] of Integer = (3, 0, 1, 2);
var
  LI, Extra, Cnt, Dat: TMemoryStream;
  Chan: array of TBytesArray;
  I, C, NLen, K, N, Pad: Integer;
  O: TImgObject;
  Name: string;
  UName: UnicodeString;
  Flat: TRaster;
  Planes: array[0..3] of TBytes;
  DPIFixed: Cardinal;
  Px: TPixel;
  Use16: Boolean;
  Flat16: TRaster16;
  Q: TPixel16;
begin
  if DocHasAdjustmentObjects(Doc) then
  begin
    SavePsdBaked(Doc, S); (* adjustment layers *)
    Exit;
  end;
  Use16 := HiDocIs16(Doc) and not PsdSave8;
  if Use16 then Doc.SyncHi;
  if (Doc.Width > MaxPsdDim) or (Doc.Height > MaxPsdDim) then Fail('PSD: image too large (max 30000)');
  if Doc.Count > 32767 then Fail('PSD: too many objects');
  (* header *)
  WKey(S, '8BPS');
  W16(S, 1);
  W16(S, 0); W16(S, 0); W16(S, 0);
  W16(S, 4);
  W32(S, Doc.Height);
  W32(S, Doc.Width);
  if Use16 then W16(S, 16) else W16(S, 8);
  W16(S, 3);
  W32(S, 0); (* colour mode data *)
  (* image resources: resolution info *)
  W32(S, 28);
  WKey(S, '8BIM');
  W16(S, $03ED);
  W16(S, 0); (* empty name, padded *)
  W32(S, 16);
  DPIFixed := Cardinal(Max(1, Doc.DPI)) shl 16;
  W32(S, DPIFixed); W16(S, 1); W16(S, 1);
  W32(S, DPIFixed); W16(S, 1); W16(S, 1);

  LI := TMemoryStream.Create;
  Extra := TMemoryStream.Create;
  try
    W16(LI, -Doc.Count); (* negative: first alpha of the merged image is transparency *)
    SetLength(Chan, Doc.Count);
    for I := 0 to Doc.Count - 1 do
    begin
      O := Doc[I];
      if (O.Raster.Width > MaxPsdDim) or (O.Raster.Height > MaxPsdDim) then
        Fail('PSD: object too large (max 30000)');
      SetLength(Chan[I], 4);
      for C := 0 to 3 do
        if Use16 and (ObjHi(O) <> nil) then
          Chan[I][C] := EncodeLayerChannel16(ObjHi(O), ChSrc[C])
        else
          Chan[I][C] := EncodeLayerChannel(O.Raster, ChSrc[C]);
      W32(LI, Cardinal(O.Top));
      W32(LI, Cardinal(O.Left));
      W32(LI, Cardinal(O.Top + O.Raster.Height));
      W32(LI, Cardinal(O.Left + O.Raster.Width));
      W16(LI, 4);
      for C := 0 to 3 do
      begin
        W16(LI, ChIds[C]);
        W32(LI, Length(Chan[I][C]));
      end;
      WKey(LI, '8BIM');
      WKey(LI, BlendToPsdKey(O.BlendMode));
      W8(LI, O.Opacity);
      W8(LI, 0);
      if O.Visible then W8(LI, 8) else W8(LI, 8 or 2);
      W8(LI, 0);
      (* extra data *)
      Extra.Clear;
      W32(Extra, 0); (* no mask *)
      W32(Extra, 0); (* no blending ranges *)
      Name := O.Name;
      NLen := Min(Length(Name), 255);
      W8(Extra, NLen);
      for K := 1 to NLen do
        if Ord(Name[K]) < 128 then W8(Extra, Ord(Name[K])) else W8(Extra, Ord('?'));
      Pad := ((NLen + 1 + 3) and not 3) - (NLen + 1);
      for K := 1 to Pad do W8(Extra, 0);
      (* unicode name *)
      UName := StrToUni(O.Name);
      N := Length(UName);
      WKey(Extra, '8BIM');
      WKey(Extra, 'luni');
      K := 4 + N * 2;
      Pad := (4 - K mod 4) mod 4;
      W32(Extra, K + Pad);
      W32(Extra, N);
      for K := 1 to N do W16(Extra, Ord(UName[K]));
      for K := 1 to Pad do W8(Extra, 0);
      W32(LI, Extra.Size);
      LI.CopyFrom(Extra, 0);
    end;
    for I := 0 to Doc.Count - 1 do
      for C := 0 to 3 do WBuf(LI, Chan[I][C]);
    if LI.Size mod 2 <> 0 then W8(LI, 0);
    (* layer and mask information section *)
    W32(S, LI.Size + 4 + 4);
    W32(S, LI.Size);
    S.CopyFrom(LI, 0);
    W32(S, 0); (* global layer mask info *)
  finally
    LI.Free;
    Extra.Free;
  end;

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
      for C := 0 to 3 do EncodePlaneRows(ExtractPlane16(Flat16, C), Flat16.Width * 2, Flat16.Height, Cnt, Dat);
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
    for C := 0 to 3 do EncodePlaneRows(Planes[C], Flat.Width, Flat.Height, Cnt, Dat);
    S.CopyFrom(Cnt, 0);
    S.CopyFrom(Dat, 0);
  finally
    Flat.Free;
    Cnt.Free;
    Dat.Free;
  end;
end;

initialization
  RegisterImageFormat('.psd', 'Adobe Photoshop', LoadPsdFromStream, SavePsdToStream, IsPsdSignature);
end.
