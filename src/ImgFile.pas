unit ImgFile;

(*
  FMXPaint - file formats.

  Native:  .fxp  (chunked, objects + mask, PackBits per channel)
  Raster:  .bmp/.dib, .tga, .pcx, .ppm/.pgm/.pbm/.pnm, .gif
  PNG and JPEG are handled by the UI through FMX codecs.

  All parsing works on an in-memory copy of the stream with explicit
  little-endian byte handling; every read is bounds-checked and corrupt
  input raises EImgFormat. Image dimensions are capped at 30000x30000 and
  compressed data must be plausible for the claimed size before any large
  buffer is allocated.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgGif, ImgHiBit;

type
  (* Same class as ImgGif.EImgFormat (an alias), so one handler catches both. *)
  EImgFormat = ImgGif.EImgFormat;

function LoadImageFile(const FileName: string): TImgDocument;  (* by extension *)
procedure SaveImageFile(Doc: TImgDocument; const FileName: string);
function CanLoadExt(const Ext: string): Boolean;   (* Ext like '.bmp', case-insensitive *)
function CanSaveExt(const Ext: string): Boolean;
function LoadFilterString: string;
function SaveFilterString: string;
procedure SaveRasterToFile(R: TRaster; const FileName: string); (* flat formats only *)
function LoadRasterFromFile(const FileName: string): TRaster;
procedure SaveNativeToStream(Doc: TImgDocument; S: TStream);
function LoadNativeFromStream(S: TStream): TImgDocument;

(* ---- extras ---- *)

(* Stream versions; Ext selects the format ('.bmp' etc.). For loading an
   empty or unknown Ext, the format is detected from the data. *)
function LoadImageFromStream(S: TStream; const Ext: string): TImgDocument;
procedure SaveImageToStream(Doc: TImgDocument; S: TStream; const Ext: string);
function LoadRasterFromStream(S: TStream; const Ext: string): TRaster;
procedure SaveRasterToStream(R: TRaster; S: TStream; const Ext: string; DPI: Integer = 96);
(* Returns '.fxp', '.bmp', '.gif', '.pcx', '.ppm' (any PNM) or '' from the
   first bytes; TGA has no magic and is never detected. Position is kept. *)
function DetectImageFormat(S: TStream): string;

(* --- colour management hooks (installed by ImgIccIO) ---
   ImgLoadedHook runs after a document was read from S (StartPos = where
   reading began) and may set Doc.IccProfile from the file's bytes.
   ImgSaveHook may write the file itself (embedding Doc.IccProfile) and
   return True; it calls SaveImageToStream again with ImgSaveHookBusy set. *)
type
  TImgLoadedHook = procedure(Doc: TImgDocument; S: TStream; StartPos: Int64; const Ext: string);
  TImgSaveHook = function(Doc: TImgDocument; S: TStream; const Ext: string): Boolean;
var
  ImgLoadedHook: TImgLoadedHook = nil;
  ImgSaveHook: TImgSaveHook = nil;
  ImgSaveHookBusy: Boolean = False;
(* --- end colour management hooks --- *)

(* ---- Format registry ----
   Extra format units register themselves from their initialization section,
   so ImgFile never has to change when a format is added. Exts is a ';'
   separated list ('.psd;.psb'); the first one is used in the save filter.
   Load/Save/Detect may be nil (load-only, save-only, no signature).
   Detect receives up to 64 leading bytes of the stream. *)
type
  TFormatLoadDoc = function(S: TStream): TImgDocument;
  TFormatSaveDoc = procedure(Doc: TImgDocument; S: TStream);
  TFormatDetect = function(const Header: TBytes): Boolean;
procedure RegisterImageFormat(const Exts, Description: string; Load: TFormatLoadDoc;
  Save: TFormatSaveDoc; Detect: TFormatDetect);
function RegisteredFormatCount: Integer;
(* '*.fxp;*.bmp;...' - every extension LoadImageFile accepts *)
function AllLoadMask: string;

(* ---- Extra .fxp chunks ----
   Feature units add their own document data to .fxp files without
   changing ImgFile: Save writes the chunk payload for Doc into Data (write
   nothing to omit the chunk); Load receives the payload of a chunk with
   that id (Data[Ofs .. Ofs + Len - 1]) after the header has been read and
   should ignore data it does not understand. Id is exactly 4 characters.
   Registered chunks are written after the objects and the mask. *)
type
  TFxpChunkSave = procedure(Doc: TImgDocument; Data: TStream);
  TFxpChunkLoad = procedure(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
procedure RegisterFxpChunk(const Id: string; Save: TFxpChunkSave; Load: TFxpChunkLoad);
(* ---- shapemask ---- a chunk whose Load runs after the document is
   complete (adjustment layers are their own objects then, not the plain
   placeholders they are while the chunks are read) *)
procedure RegisterFxpLateChunk(const Id: string; Save: TFxpChunkSave; Load: TFxpChunkLoad);
(* ---- end shapemask ---- *)

(* Individual codecs (S is read from its current position to the end) *)
function ReadBMP(S: TStream; out DPI: Integer): TRaster;
procedure WriteBMP(R: TRaster; S: TStream; DPI: Integer = 96);
function ReadTGA(S: TStream): TRaster;
procedure WriteTGA(R: TRaster; S: TStream; RLE: Boolean = True);
function ReadPCX(S: TStream; out DPI: Integer): TRaster;
procedure WritePCX(R: TRaster; S: TStream; DPI: Integer = 96);
function ReadPNM(S: TStream): TRaster;
(* Kind: 4 = PBM binary (threshold), 5 = PGM binary (luminance), 6 = PPM binary *)
procedure WritePNM(R: TRaster; S: TStream; Kind: Integer = 6);

(* PackBits helpers used by .fxp (exposed for tests/other tools) *)
function PackBitsEncode(const Src: TBytes; Count: Integer): TBytes;
procedure PackBitsDecode(const Src: TBytes; SrcPos, SrcLen: Integer;
  var Dest: TBytes; DestCount: Integer);

const
  FxpVersion = 1;
  MaxImageDim = 30000;

implementation

uses
  ImgAdjust; (* adjustment layers: the 'ADJL' chunk *)

const
  Mega16 = 16 * 1000 * 1000;

(* ====================================================================== *)
(* bounded binary reader                                                  *)
(* ====================================================================== *)

type
  TBin = record
    Data: TBytes;
    Pos: Integer;
    Limit: Integer; (* exclusive *)
  end;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create(Msg);
end;

procedure BinLoad(var B: TBin; S: TStream);
var
  N: Int64;
begin
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then Fail('File too large');
  SetLength(B.Data, N);
  if N > 0 then S.ReadBuffer(B.Data[0], N);
  B.Pos := 0;
  B.Limit := N;
end;

procedure Need(var B: TBin; N: Int64);
begin
  if (N < 0) or (B.Pos + N > B.Limit) then Fail('Unexpected end of file (truncated or corrupt data)');
end;

function Remaining(const B: TBin): Integer;
begin
  Result := B.Limit - B.Pos;
end;

function RdU8(var B: TBin): Byte;
begin
  Need(B, 1);
  Result := B.Data[B.Pos];
  Inc(B.Pos);
end;

function RdU16(var B: TBin): Integer;
begin
  Need(B, 2);
  Result := B.Data[B.Pos] or (Integer(B.Data[B.Pos + 1]) shl 8);
  Inc(B.Pos, 2);
end;

function RdU32(var B: TBin): Cardinal;
begin
  Need(B, 4);
  Result := Cardinal(B.Data[B.Pos]) or (Cardinal(B.Data[B.Pos + 1]) shl 8) or
    (Cardinal(B.Data[B.Pos + 2]) shl 16) or (Cardinal(B.Data[B.Pos + 3]) shl 24);
  Inc(B.Pos, 4);
end;

function RdI32(var B: TBin): Integer;
begin
  Result := Integer(RdU32(B));
end;

procedure Skip(var B: TBin; N: Int64);
begin
  Need(B, N);
  Inc(B.Pos, N);
end;

function PeekU32At(const Data: TBytes; Ofs: Integer): Cardinal;
begin
  Result := Cardinal(Data[Ofs]) or (Cardinal(Data[Ofs + 1]) shl 8) or
    (Cardinal(Data[Ofs + 2]) shl 16) or (Cardinal(Data[Ofs + 3]) shl 24);
end;

procedure CheckDims(W, H: Int64; AllowZero: Boolean = False);
begin
  if AllowZero and (W = 0) and (H = 0) then Exit;
  if (W <= 0) or (H <= 0) then Fail('Invalid image size');
  if (W > MaxImageDim) or (H > MaxImageDim) then
    Fail(Format('Image too large (%d x %d, limit %d)', [W, H, MaxImageDim]));
end;

(* A compressed image must not claim far more pixels than its data can hold *)
procedure CheckRatio(W, H: Int64; AvailBytes: Int64; MaxPixelsPerByte: Integer);
begin
  if (W * H > Mega16) and (W * H > (AvailBytes + 64) * MaxPixelsPerByte) then
    Fail('Image size is implausible for the amount of data');
end;

(* ====================================================================== *)
(* writer helpers                                                         *)
(* ====================================================================== *)

procedure WU8(S: TStream; V: Byte);
begin
  S.WriteBuffer(V, 1);
end;

procedure WU16(S: TStream; V: Integer);
var
  A: array[0..1] of Byte;
begin
  A[0] := V and $FF;
  A[1] := (V shr 8) and $FF;
  S.WriteBuffer(A, 2);
end;

procedure WU32(S: TStream; V: Cardinal);
var
  A: array[0..3] of Byte;
begin
  A[0] := V and $FF;
  A[1] := (V shr 8) and $FF;
  A[2] := (V shr 16) and $FF;
  A[3] := (V shr 24) and $FF;
  S.WriteBuffer(A, 4);
end;

procedure WI32(S: TStream; V: Integer);
begin
  WU32(S, Cardinal(V));
end;

procedure WBytes(S: TStream; const B: TBytes; Count: Integer);
begin
  if Count > 0 then S.WriteBuffer(B[0], Count);
end;

procedure WAscii(S: TStream; const T: string);
var
  B: TBytes;
  I: Integer;
begin
  SetLength(B, Length(T));
  for I := 1 to Length(T) do B[I - 1] := Byte(Ord(T[I]));
  WBytes(S, B, Length(B));
end;

function IsOpaque(R: TRaster): Boolean;
var
  I: Integer;
  P: PPixel;
begin
  Result := True;
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    if P^.A <> 255 then Exit(False);
    Inc(P);
  end;
end;

procedure CheckSaveRaster(R: TRaster; MaxDim: Integer);
begin
  if (R = nil) or (R.Width <= 0) or (R.Height <= 0) then Fail('Cannot save an empty image');
  if (R.Width > MaxDim) or (R.Height > MaxDim) then Fail('Image too large for this format');
end;

(* ====================================================================== *)
(* PackBits                                                               *)
(* ====================================================================== *)

function PackBitsEncode(const Src: TBytes; Count: Integer): TBytes;
var
  I, R, L, Start, OutLen: Integer;

  procedure Put(V: Byte);
  begin
    if OutLen >= Length(Result) then SetLength(Result, Length(Result) * 2 + 256);
    Result[OutLen] := V;
    Inc(OutLen);
  end;

begin
  SetLength(Result, Count div 8 + 256);
  OutLen := 0;
  I := 0;
  while I < Count do
  begin
    R := 1;
    while (I + R < Count) and (R < 128) and (Src[I + R] = Src[I]) do Inc(R);
    if R >= 2 then
    begin
      Put(Byte(257 - R));
      Put(Src[I]);
      Inc(I, R);
    end
    else
    begin
      Start := I;
      L := 0;
      while (I < Count) and (L < 128) do
      begin
        if (I + 2 < Count) and (Src[I] = Src[I + 1]) and (Src[I + 1] = Src[I + 2]) then Break;
        Inc(I);
        Inc(L);
      end;
      Put(L - 1);
      for R := Start to Start + L - 1 do Put(Src[R]);
    end;
  end;
  SetLength(Result, OutLen);
end;

procedure PackBitsDecode(const Src: TBytes; SrcPos, SrcLen: Integer;
  var Dest: TBytes; DestCount: Integer);
var
  P, E, D, N, K: Integer;
  V: Byte;
begin
  if Length(Dest) < DestCount then SetLength(Dest, DestCount);
  P := SrcPos;
  E := SrcPos + SrcLen;
  if (SrcPos < 0) or (E > Length(Src)) then Fail('PackBits: bad source range');
  D := 0;
  while D < DestCount do
  begin
    if P >= E then Fail('PackBits: data ends early');
    N := Src[P];
    Inc(P);
    if N < 128 then
    begin
      Inc(N);
      if (P + N > E) or (D + N > DestCount) then Fail('PackBits: corrupt literal run');
      Move(Src[P], Dest[D], N);
      Inc(P, N);
      Inc(D, N);
    end
    else if N > 128 then
    begin
      N := 257 - N;
      if (P >= E) or (D + N > DestCount) then Fail('PackBits: corrupt repeat run');
      V := Src[P];
      Inc(P);
      for K := 0 to N - 1 do Dest[D + K] := V;
      Inc(D, N);
    end;
    (* 128 = no-op *)
  end;
end;

(* ====================================================================== *)
(* FMXPaint native (.fxp)                                                   *)
(* ====================================================================== *)
(*
  File layout (all integers little-endian):
    'FXPT'  u16 version (1)  u16 flags (0)
    chunks: char[4] id, u32 length, <length bytes>
      'HEAD' i32 width, i32 height, i32 dpi, i32 activeIndex, i32 objectCount
      'OBJ ' u32 nameLen, UTF-8 name, i32 left, i32 top, u8 opacity,
             u8 visible, u8 locked, u8 blendMode, i32 rasterW, i32 rasterH,
             u8 compression (0 = raw planes, 1 = PackBits planes),
             then 4 planes in order B, G, R, A: u32 len + data
             (one OBJ chunk per object, bottom to top)
      'MASK' i32 width, i32 height, u8 compression, u32 len, data
      'ADJL' adjustment layer data for one object (follows its OBJ chunk):
             u32 objectIndex, u32 paramLen, <paramLen bytes of
             ImgAdjust.AdjustParamsToBytes>, i32 maskW, i32 maskH,
             u8 compression (1), 4 planes B, G, R, A of the mask raster
             (u32 len + PackBits data). The object's own OBJ chunk then
             holds a 1x1 transparent raster, so a reader that skips ADJL
             still loads every object and shows nothing for this one.
      chunks registered with RegisterFxpChunk (e.g. 'GUID': ImgGuides)
      'ICCP' the document's ICC profile bytes (absent = sRGB)
      'BITD' i32 bits per channel (16; absent = 8)                 (hibit)
      'HI16' 16-bit data of one object, see ImgHiBit.HiEncodeObjectChunk;
             written after the OBJ chunks, one per object        (hibit)
      'END '  (length 0)
    Unknown chunks are skipped; a file with a newer major version is refused.
*)

function StrToUtf8Bytes(const S: string): TBytes;
{$IFDEF FPC}
begin
  (* FPC/Lazarus strings hold UTF-8 by convention: copy the bytes as-is *)
  Result := nil;
  SetLength(Result, Length(S));
  if Length(S) > 0 then Move(S[1], Result[0], Length(S));
end;
{$ELSE}
begin
  Result := TEncoding.UTF8.GetBytes(S);
end;
{$ENDIF}

function Utf8BytesToStr(const B: TBytes; Ofs, Len: Integer): string;
{$IFDEF FPC}
begin
  SetLength(Result, Len);
  if Len > 0 then Move(B[Ofs], Result[1], Len);
end;
{$ELSE}
begin
  Result := TEncoding.UTF8.GetString(B, Ofs, Len);
end;
{$ENDIF}

procedure WriteChunk(S: TStream; const Id: string; M: TMemoryStream);
begin
  WAscii(S, Id);
  WU32(S, Cardinal(M.Size));
  if M.Size > 0 then S.WriteBuffer(M.Memory^, M.Size);
end;

(* ---- extra chunks registered by feature units ---- *)

type
  TFxpChunkHandler = record
    Id: string;
    Save: TFxpChunkSave;
    Load: TFxpChunkLoad;
    Late: Boolean; (* shapemask *)
  end;
  TFxpChunkHandlerArray = array of TFxpChunkHandler;

var
  GFxpChunks: TFxpChunkHandlerArray;

procedure RegisterFxpChunk(const Id: string; Save: TFxpChunkSave; Load: TFxpChunkLoad);
var
  N: Integer;
begin
  if Length(Id) <> 4 then raise EImgFormat.Create('fxp chunk id must have 4 characters');
  N := Length(GFxpChunks);
  SetLength(GFxpChunks, N + 1);
  GFxpChunks[N].Id := Id;
  GFxpChunks[N].Save := Save;
  GFxpChunks[N].Load := Load;
  GFxpChunks[N].Late := False; (* shapemask *)
end;

(* ---- shapemask ---- *)
procedure RegisterFxpLateChunk(const Id: string; Save: TFxpChunkSave; Load: TFxpChunkLoad);
begin
  RegisterFxpChunk(Id, Save, Load);
  GFxpChunks[High(GFxpChunks)].Late := True;
end;

function FxpChunkIsLate(const Id: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(GFxpChunks) do
    if (GFxpChunks[I].Id = Id) and GFxpChunks[I].Late then Result := True;
end;

type
  TFxpLateChunk = record
    Id: string;
    Data: TBytes;
  end;
  TFxpLateChunkArray = array of TFxpLateChunk;
(* ---- end shapemask ---- *)

procedure WriteExtraFxpChunks(Doc: TImgDocument; S: TStream; M: TMemoryStream);
var
  I: Integer;
begin
  for I := 0 to High(GFxpChunks) do
    if Assigned(GFxpChunks[I].Save) then
    begin
      M.Clear;
      GFxpChunks[I].Save(Doc, M);
      if M.Size > 0 then WriteChunk(S, GFxpChunks[I].Id, M);
    end;
end;

procedure ReadExtraFxpChunk(const Id: string; Doc: TImgDocument; const Data: TBytes;
  Ofs, Len: Integer);
var
  I: Integer;
begin
  for I := 0 to High(GFxpChunks) do
    if (GFxpChunks[I].Id = Id) and Assigned(GFxpChunks[I].Load) then
      GFxpChunks[I].Load(Doc, Data, Ofs, Len);
end;

procedure WritePlane(M: TMemoryStream; const Plane: TBytes; Count: Integer);
var
  PackedB: TBytes;
begin
  PackedB := PackBitsEncode(Plane, Count);
  WU32(M, Length(PackedB));
  WBytes(M, PackedB, Length(PackedB));
end;

(* ---- adjustment layers: raster planes of a mask, and the ADJL chunk ---- *)

procedure WriteRasterPlanes(M: TMemoryStream; R: TRaster);
var
  N, K, Ch: Integer;
  Plane: TBytes;
  P: PPixel;
begin
  WI32(M, R.Width);
  WI32(M, R.Height);
  WU8(M, 1);
  N := R.Width * R.Height;
  SetLength(Plane, N);
  for Ch := 0 to 3 do
  begin
    if N > 0 then
    begin
      P := R.PixelPtr(0, 0);
      for K := 0 to N - 1 do
      begin
        case Ch of
          0: Plane[K] := P^.B;
          1: Plane[K] := P^.G;
          2: Plane[K] := P^.R;
        else
          Plane[K] := P^.A;
        end;
        Inc(P);
      end;
    end;
    WritePlane(M, Plane, N);
  end;
end;

procedure WriteAdjustChunk(S: TStream; Index: Integer; Obj: TAdjustmentObject);
var
  M: TMemoryStream;
  PB: TBytes;
begin
  M := TMemoryStream.Create;
  try
    WU32(M, Cardinal(Index));
    PB := AdjustParamsToBytes(Obj.Params);
    WU32(M, Length(PB));
    WBytes(M, PB, Length(PB));
    WriteRasterPlanes(M, Obj.Raster);
    WriteChunk(S, 'ADJL', M);
  finally
    M.Free;
  end;
end;
(* ---- end adjustment layers ---- *)

procedure SaveNativeToStream(Doc: TImgDocument; S: TStream);
var
  M: TMemoryStream;
  I, K, N, Y, X: Integer;
  Obj: TImgObject;
  NameB, Plane: TBytes;
  Ch: Integer;
  P: PPixel;
  Row: PByte;
  AdjKeep: TRaster;
begin
  M := TMemoryStream.Create;
  try
    WAscii(S, 'FXPT');
    WU16(S, FxpVersion);
    WU16(S, 0);

    M.Clear;
    WI32(M, Doc.Width);
    WI32(M, Doc.Height);
    WI32(M, Doc.DPI);
    WI32(M, Doc.ActiveIndex);
    WI32(M, Doc.Count);
    WriteChunk(S, 'HEAD', M);

    for I := 0 to Doc.Count - 1 do
    begin
      Obj := Doc[I];
      (* ---- adjustment layers: the OBJ chunk gets a 1x1 transparent raster ---- *)
      AdjKeep := nil;
      if Obj is TAdjustmentObject then
      begin
        AdjKeep := Obj.Raster;
        Obj.Raster := TRaster.Create(1, 1);
      end;
      try
      (* ---- end adjustment layers ---- *)
      M.Clear;
      NameB := StrToUtf8Bytes(Obj.Name);
      WU32(M, Length(NameB));
      WBytes(M, NameB, Length(NameB));
      WI32(M, Obj.Left);
      WI32(M, Obj.Top);
      WU8(M, Obj.Opacity);
      WU8(M, Ord(Obj.Visible));
      WU8(M, Ord(Obj.Locked));
      WU8(M, Ord(Obj.BlendMode));
      WI32(M, Obj.Raster.Width);
      WI32(M, Obj.Raster.Height);
      WU8(M, 1);
      N := Obj.Raster.Width * Obj.Raster.Height;
      SetLength(Plane, N);
      for Ch := 0 to 3 do
      begin
        if N > 0 then
        begin
          P := Obj.Raster.PixelPtr(0, 0);
          for K := 0 to N - 1 do
          begin
            case Ch of
              0: Plane[K] := P^.B;
              1: Plane[K] := P^.G;
              2: Plane[K] := P^.R;
            else
              Plane[K] := P^.A;
            end;
            Inc(P);
          end;
        end;
        WritePlane(M, Plane, N);
      end;
      WriteChunk(S, 'OBJ ', M);
      (* ---- adjustment layers ---- *)
      finally
        if AdjKeep <> nil then
        begin
          Obj.Raster.Free;
          Obj.Raster := AdjKeep;
        end;
      end;
      if Obj is TAdjustmentObject then WriteAdjustChunk(S, I, TAdjustmentObject(Obj));
      (* ---- end adjustment layers ---- *)
    end;

    (* ---- hibit: document depth and 16-bit object data ---- *)
    if Doc.IsHiBit then
    begin
      Doc.SyncHi;
      M.Clear;
      WI32(M, 16);
      WriteChunk(S, FxpChunkBitDepth, M);
      for I := 0 to Doc.Count - 1 do
        if Doc[I].Hi <> nil then
        begin
          M.Clear;
          HiEncodeObjectChunk(Doc[I], I, M);
          WriteChunk(S, FxpChunkHi16, M);
        end;
    end;
    (* ---- end hibit ---- *)

    if (Doc.Mask.Width = Doc.Width) and (Doc.Mask.Height = Doc.Height) then
    begin
      M.Clear;
      WI32(M, Doc.Mask.Width);
      WI32(M, Doc.Mask.Height);
      WU8(M, 1);
      N := Doc.Mask.Width * Doc.Mask.Height;
      SetLength(Plane, N);
      for Y := 0 to Doc.Mask.Height - 1 do
      begin
        Row := Doc.Mask.RowPtr(Y);
        for X := 0 to Doc.Mask.Width - 1 do
        begin
          Plane[Y * Doc.Mask.Width + X] := Row^;
          Inc(Row);
        end;
      end;
      WritePlane(M, Plane, N);
      WriteChunk(S, 'MASK', M);
    end;

    WriteExtraFxpChunks(Doc, S, M);
    (* --- colour management: document profile --- *)
    if Length(Doc.IccProfile) > 0 then
    begin
      M.Clear;
      M.WriteBuffer(Doc.IccProfile[0], Length(Doc.IccProfile));
      WriteChunk(S, 'ICCP', M);
    end;
    (* --- end colour management --- *)

    M.Clear;
    WriteChunk(S, 'END ', M);
  finally
    M.Free;
  end;
end;

procedure ReadPlane(var B: TBin; Compression: Integer; var Plane: TBytes; N: Integer);
var
  L: Cardinal;
begin
  L := RdU32(B);
  Need(B, L);
  if Compression = 0 then
  begin
    if Integer(L) <> N then Fail('LMI: raw plane has wrong size');
    if Length(Plane) < N then SetLength(Plane, N);
    if N > 0 then Move(B.Data[B.Pos], Plane[0], N);
  end
  else
    PackBitsDecode(B.Data, B.Pos, L, Plane, N);
  Inc(B.Pos, L);
end;

function LoadNativeFromStream(S: TStream): TImgDocument;
var
  B: TBin;
  Id: string;
  ChunkLen: Cardinal;
  ChunkEnd, I, K, N, ObjIndex, ObjCount, Active, W, H, DPI: Integer;
  HaveHead, Done: Boolean;
  Obj: TImgObject;
  NameLen: Cardinal;
  Comp, Ch, BM: Integer;
  RW, RH: Integer;
  Plane: TBytes;
  P: PPixel;
  Row: PByte;
  Version: Integer;
  (* adjustment layers *)
  AdjList: TObjectList;
  AdjIdx: array of Integer;
  AdjObj: TAdjustmentObject;
  AdjPrm: TAdjustParams;
  AdjLen: Cardinal;
  Plain: TImgObject;
  HiDepth: Integer;           (* hibit *)
  HiChunks: array of TBytes;  (* hibit *)
  LateChunks: TFxpLateChunkArray; (* shapemask *)
begin
  BinLoad(B, S);
  HiDepth := 8;
  HiChunks := nil;
  Need(B, 8);
  if (B.Data[0] <> Ord('F')) or (B.Data[1] <> Ord('X')) or (B.Data[2] <> Ord('P')) or
    (B.Data[3] <> Ord('T')) then Fail('Not a FMXPaint image (bad magic)');
  B.Pos := 4;
  Version := RdU16(B);
  RdU16(B);
  if (Version < 1) or (Version > FxpVersion) then
    Fail(Format('Unsupported FMXPaint image version %d', [Version]));
  Result := nil;
  HaveHead := False;
  Done := False;
  ObjIndex := 0;
  ObjCount := 0;
  Active := 0;
  AdjList := TObjectList.Create(True);
  AdjIdx := nil;
  try
    while (not Done) and (B.Pos < B.Limit) do
    begin
      Need(B, 8);
      Id := Chr(B.Data[B.Pos]) + Chr(B.Data[B.Pos + 1]) + Chr(B.Data[B.Pos + 2]) + Chr(B.Data[B.Pos + 3]);
      Inc(B.Pos, 4);
      ChunkLen := RdU32(B);
      if Int64(ChunkLen) > Remaining(B) then Fail('LMI: chunk "' + Id + '" is truncated');
      ChunkEnd := B.Pos + Integer(ChunkLen);
      B.Limit := ChunkEnd; (* reads inside the chunk can't run past it *)
      if Id = 'HEAD' then
      begin
        if HaveHead then Fail('LMI: duplicate header');
        W := RdI32(B);
        H := RdI32(B);
        DPI := RdI32(B);
        Active := RdI32(B);
        ObjCount := RdI32(B);
        CheckDims(W, H);
        if (ObjCount < 1) or (ObjCount > 100000) then Fail('LMI: bad object count');
        Result := TImgDocument.Create(W, H, clTransparentPx);
        if (DPI > 0) and (DPI <= 100000) then Result.DPI := DPI;
        HaveHead := True;
      end
      else if Id = 'OBJ ' then
      begin
        if not HaveHead then Fail('LMI: object before header');
        if ObjIndex >= ObjCount then Fail('LMI: too many objects');
        NameLen := RdU32(B);
        if NameLen > 65536 then Fail('LMI: object name too long');
        Need(B, NameLen);
        if ObjIndex = 0 then Obj := Result[0]
        else Obj := TImgObject.Create('', 0, 0);
        try
          Obj.Name := Utf8BytesToStr(B.Data, B.Pos, NameLen);
          Inc(B.Pos, NameLen);
          Obj.Left := RdI32(B);
          Obj.Top := RdI32(B);
          Obj.Opacity := RdU8(B);
          Obj.Visible := RdU8(B) <> 0;
          Obj.Locked := RdU8(B) <> 0;
          BM := RdU8(B);
          if BM <= Ord(High(TBlendMode)) then Obj.BlendMode := TBlendMode(BM)
          else Obj.BlendMode := bmNormal;
          RW := RdI32(B);
          RH := RdI32(B);
          CheckDims(RW, RH, True);
          Comp := RdU8(B);
          if Comp > 1 then Fail('LMI: unknown pixel compression');
          if Comp = 1 then CheckRatio(RW, RH, Remaining(B), 16)
          else Need(B, Int64(RW) * RH * 4);
          N := RW * RH;
          Obj.Raster.SetSize(RW, RH);
          SetLength(Plane, N);
          for Ch := 0 to 3 do
          begin
            ReadPlane(B, Comp, Plane, N);
            if N > 0 then
            begin
              P := Obj.Raster.PixelPtr(0, 0);
              for K := 0 to N - 1 do
              begin
                case Ch of
                  0: P^.B := Plane[K];
                  1: P^.G := Plane[K];
                  2: P^.R := Plane[K];
                else
                  P^.A := Plane[K];
                end;
                Inc(P);
              end;
            end;
          end;
          if ObjIndex > 0 then
          begin
            Result.ActiveIndex := Result.Count - 1;
            Result.AddObject(Obj);
          end;
        except
          if ObjIndex > 0 then Obj.Free;
          raise;
        end;
        Inc(ObjIndex);
      end
      else if Id = 'MASK' then
      begin
        if not HaveHead then Fail('LMI: mask before header');
        W := RdI32(B);
        H := RdI32(B);
        Comp := RdU8(B);
        if Comp > 1 then Fail('LMI: unknown mask compression');
        if (W = Result.Width) and (H = Result.Height) then
        begin
          N := W * H;
          SetLength(Plane, N);
          ReadPlane(B, Comp, Plane, N);
          for I := 0 to H - 1 do
          begin
            Row := Result.Mask.RowPtr(I);
            for K := 0 to W - 1 do
            begin
              Row^ := Plane[I * W + K];
              Inc(Row);
            end;
          end;
        end;
        (* a mask of another size is ignored *)
      end
      (* ---- adjustment layers ---- *)
      else if Id = 'ADJL' then
      begin
        if not HaveHead then Fail('LMI: adjustment before header');
        K := RdI32(B);
        if (K < 0) or (K >= ObjCount) then Fail('LMI: adjustment for a missing object');
        AdjLen := RdU32(B);
        Need(B, AdjLen);
        if not AdjustParamsFromBytes(B.Data, B.Pos, AdjLen, AdjPrm) then
          Fail('LMI: bad adjustment layer data');
        Inc(B.Pos, AdjLen);
        RW := RdI32(B);
        RH := RdI32(B);
        CheckDims(RW, RH, True);
        Comp := RdU8(B);
        if Comp > 1 then Fail('LMI: unknown mask compression');
        if Comp = 1 then CheckRatio(RW, RH, Remaining(B), 16)
        else Need(B, Int64(RW) * RH * 4);
        AdjObj := TAdjustmentObject.CreateAdjust('', RW, RH, AdjPrm);
        AdjList.Add(AdjObj);
        SetLength(AdjIdx, Length(AdjIdx) + 1);
        AdjIdx[High(AdjIdx)] := K;
        N := RW * RH;
        SetLength(Plane, N);
        for Ch := 0 to 3 do
        begin
          ReadPlane(B, Comp, Plane, N);
          if N > 0 then
          begin
            P := AdjObj.Raster.PixelPtr(0, 0);
            for I := 0 to N - 1 do
            begin
              case Ch of
                0: P^.B := Plane[I];
                1: P^.G := Plane[I];
                2: P^.R := Plane[I];
              else
                P^.A := Plane[I];
              end;
              Inc(P);
            end;
          end;
        end;
      end
      (* ---- end adjustment layers ---- *)
      (* --- colour management: document profile --- *)
      else if Id = 'ICCP' then
      begin
        if HaveHead and (ChunkLen > 0) then
          Result.IccProfile := Copy(B.Data, B.Pos, Integer(ChunkLen));
      end
      (* --- end colour management --- *)
      (* ---- hibit ---- *)
      else if Id = FxpChunkBitDepth then
      begin
        if RdI32(B) = 16 then HiDepth := 16;
      end
      else if Id = FxpChunkHi16 then
      begin
        SetLength(HiChunks, Length(HiChunks) + 1);
        SetLength(HiChunks[High(HiChunks)], ChunkLen);
        if ChunkLen > 0 then Move(B.Data[B.Pos], HiChunks[High(HiChunks)][0], ChunkLen);
      end
      (* ---- end hibit ---- *)
      else if Id = 'END ' then
        Done := True
      (* ---- shapemask ---- *)
      else if HaveHead and FxpChunkIsLate(Id) then
      begin
        SetLength(LateChunks, Length(LateChunks) + 1);
        LateChunks[High(LateChunks)].Id := Id;
        LateChunks[High(LateChunks)].Data := Copy(B.Data, B.Pos, Integer(ChunkLen));
      end
      (* ---- end shapemask ---- *)
      else if HaveHead then
        ReadExtraFxpChunk(Id, Result, B.Data, B.Pos, Integer(ChunkLen));
      (* anything else: unknown chunk, skipped *)
      B.Pos := ChunkEnd;
      B.Limit := Length(B.Data);
    end;
    if not HaveHead then Fail('LMI: missing header');
    if ObjIndex <> ObjCount then Fail('LMI: file is missing objects');
    (* ---- adjustment layers: the plain placeholders become adjustment objects ---- *)
    AdjList.OwnsObjects := False;
    for I := 0 to High(AdjIdx) do
    begin
      AdjObj := TAdjustmentObject(AdjList[I]);
      Plain := Result[AdjIdx[I]];
      AdjObj.Name := Plain.Name;
      AdjObj.Left := Plain.Left;
      AdjObj.Top := Plain.Top;
      AdjObj.Opacity := Plain.Opacity;
      AdjObj.Visible := Plain.Visible;
      AdjObj.Locked := Plain.Locked;
      AdjObj.BlendMode := Plain.BlendMode;
      AdjObj.CopyLayerProps(Plain); (* layers: depth, clipping, mask, PSD data *)
      Result.ReplaceObject(AdjIdx[I], AdjObj);
    end;
    AdjList.Free;
    (* ---- end adjustment layers ---- *)
    (* ---- shapemask ---- *)
    for I := 0 to High(LateChunks) do
      ReadExtraFxpChunk(LateChunks[I].Id, Result, LateChunks[I].Data, 0, Length(LateChunks[I].Data));
    LateChunks := nil;
    (* ---- end shapemask ---- *)
    (* ---- hibit: 16-bit documents (objects without valid data are widened) ---- *)
    if HiDepth = 16 then
    begin
      Result.BitDepth := 16;
      for I := 0 to High(HiChunks) do HiDecodeObjectChunk(Result, HiChunks[I]);
      HiChunks := nil;
      Result.SyncHi;
    end;
    (* ---- end hibit ---- *)
    Result.ActiveIndex := Active;
    Result.Modified := False;
  except
    AdjList.Free; (* adjustment layers *)
    Result.Free;
    raise;
  end;
end;

(* ====================================================================== *)
(* BMP                                                                    *)
(* ====================================================================== *)

procedure MaskInfo(M: Cardinal; out Shift, Bits: Integer);
begin
  Shift := 0;
  Bits := 0;
  if M = 0 then Exit;
  while (M and 1) = 0 do
  begin
    M := M shr 1;
    Inc(Shift);
  end;
  while (M and 1) = 1 do
  begin
    M := M shr 1;
    Inc(Bits);
  end;
end;

function MaskVal(V: Cardinal; Shift, Bits: Integer): Byte;
var
  X, Mx: Cardinal;
begin
  if Bits = 0 then Exit(0);
  if Bits >= 8 then
    Result := (V shr (Shift + Bits - 8)) and $FF
  else
  begin
    Mx := (Cardinal(1) shl Bits) - 1;
    X := (V shr Shift) and Mx;
    Result := (X * 255 + Mx div 2) div Mx;
  end;
end;

function ReadBMP(S: TStream; out DPI: Integer): TRaster;
var
  B: TBin;
  OffBits, HdrSize, Comp, ClrUsed: Cardinal;
  W, H, Bpp, XPPM, I, X, Y, DY, PalOfs, PalEntry, PalCount, PalAvail: Integer;
  DataStart, Stride: Int64;
  TopDown, AnyAlpha, UseAlphaHeuristic: Boolean;
  Masks: array[0..3] of Cardinal;
  MShift, MBits: array[0..3] of Integer;
  Pal: array[0..255] of TPixel;
  Row: PPixelArray;
  RowOfs, Idx: Integer;
  V: Cardinal;
  Px: TPixel;

  procedure PutRle(Xp, Yp, Index: Integer);
  begin
    if (Xp >= 0) and (Xp < W) and (Yp >= 0) and (Yp < H) then
      if TopDown then Result.Scanline(Yp)^[Xp] := Pal[Index]
      else Result.Scanline(H - 1 - Yp)^[Xp] := Pal[Index];
  end;

  procedure DecodeRle(Is4: Boolean);
  var
    Xp, Yp, N, C, K, Cnt: Integer;
  begin
    Xp := 0; Yp := 0;
    B.Pos := Integer(DataStart);
    while (B.Pos + 1 < B.Limit) and (Yp < H) do
    begin
      N := B.Data[B.Pos];
      C := B.Data[B.Pos + 1];
      Inc(B.Pos, 2);
      if N > 0 then
      begin
        for K := 0 to N - 1 do
        begin
          if Is4 then
          begin
            if (K and 1) = 0 then PutRle(Xp, Yp, C shr 4) else PutRle(Xp, Yp, C and 15);
          end
          else
            PutRle(Xp, Yp, C);
          Inc(Xp);
        end;
      end
      else
        case C of
          0: begin Xp := 0; Inc(Yp); end;
          1: Break;
          2:
            begin
              if B.Pos + 1 >= B.Limit then Break;
              Inc(Xp, B.Data[B.Pos]);
              Inc(Yp, B.Data[B.Pos + 1]);
              Inc(B.Pos, 2);
            end;
        else
          begin
            if Is4 then Cnt := (C + 1) div 2 else Cnt := C;
            if B.Pos + Cnt > B.Limit then Fail('BMP: truncated RLE data');
            for K := 0 to C - 1 do
            begin
              if Is4 then
              begin
                if (K and 1) = 0 then PutRle(Xp, Yp, B.Data[B.Pos + K div 2] shr 4)
                else PutRle(Xp, Yp, B.Data[B.Pos + K div 2] and 15);
              end
              else
                PutRle(Xp, Yp, B.Data[B.Pos + K]);
              Inc(Xp);
            end;
            Inc(B.Pos, Cnt);
            if (Cnt and 1) <> 0 then Inc(B.Pos); (* word alignment *)
          end;
        end;
    end;
  end;

begin
  Bpp := 0; PalEntry := 4; Stride := 0;
  DPI := 96;
  BinLoad(B, S);
  Need(B, 18);
  if (B.Data[0] <> Ord('B')) or (B.Data[1] <> Ord('M')) then Fail('Not a BMP file');
  B.Pos := 10;
  OffBits := RdU32(B);
  HdrSize := RdU32(B);
  Comp := 0;
  ClrUsed := 0;
  XPPM := 0;
  for I := 0 to 3 do Masks[I] := 0;
  if HdrSize = 12 then
  begin
    W := RdU16(B);
    H := RdU16(B);
    RdU16(B);
    Bpp := RdU16(B);
    PalEntry := 3;
  end
  else if (HdrSize >= 16) and (HdrSize <= 1024) then
  begin
    Need(B, HdrSize - 4);
    W := RdI32(B);
    H := RdI32(B);
    RdU16(B);
    Bpp := RdU16(B);
    if HdrSize >= 20 then Comp := RdU32(B);
    if HdrSize >= 24 then RdU32(B);
    if HdrSize >= 28 then XPPM := RdI32(B);
    if HdrSize >= 32 then RdI32(B);
    if HdrSize >= 36 then ClrUsed := RdU32(B);
    if HdrSize >= 52 then
    begin
      B.Pos := 14 + 40;
      Masks[0] := RdU32(B); Masks[1] := RdU32(B); Masks[2] := RdU32(B);
      if HdrSize >= 56 then Masks[3] := RdU32(B);
    end;
    PalEntry := 4;
  end
  else
    Fail('BMP: unsupported header size');
  B.Pos := 14 + HdrSize;
  if (HdrSize < 52) and (HdrSize >= 40) and ((Comp = 3) or (Comp = 6)) then
  begin
    Masks[0] := RdU32(B); Masks[1] := RdU32(B); Masks[2] := RdU32(B);
    if Comp = 6 then Masks[3] := RdU32(B);
  end;
  if (HdrSize = 64) and (Comp = 3) and (Bpp = 1) then Fail('BMP: OS/2 Huffman compression is not supported');
  PalOfs := B.Pos;
  TopDown := H < 0;
  if H < -MaxImageDim then Fail('BMP: invalid height');
  H := Abs(H);
  CheckDims(W, H);
  if not (Bpp in [1, 4, 8, 16, 24, 32]) then Fail('BMP: unsupported bit depth');
  case Comp of
    0: ;
    1: if Bpp <> 8 then Fail('BMP: RLE8 needs 8 bits per pixel');
    2: if Bpp <> 4 then Fail('BMP: RLE4 needs 4 bits per pixel');
    3, 6: if not (Bpp in [16, 32]) then Fail('BMP: bitfields need 16 or 32 bits per pixel');
  else
    Fail('BMP: unsupported compression (JPEG/PNG inside BMP)');
  end;
  if TopDown and ((Comp = 1) or (Comp = 2)) then Fail('BMP: RLE images cannot be top-down');

  for I := 0 to 255 do Pal[I] := clBlackPx;
  if Bpp <= 8 then
  begin
    PalCount := 1 shl Bpp;
    if (ClrUsed > 0) and (ClrUsed < Cardinal(PalCount)) then PalCount := ClrUsed;
    PalAvail := PalCount;
    if (OffBits > Cardinal(PalOfs)) and (OffBits <= Cardinal(B.Limit)) then
      PalAvail := Min(PalCount, (Integer(OffBits) - PalOfs) div PalEntry);
    PalAvail := Min(PalAvail, (B.Limit - PalOfs) div PalEntry);
    for I := 0 to PalAvail - 1 do
      Pal[I] := MakePixel(B.Data[PalOfs + I * PalEntry + 2], B.Data[PalOfs + I * PalEntry + 1],
        B.Data[PalOfs + I * PalEntry]);
    DataStart := PalOfs + PalCount * PalEntry;
  end
  else
    DataStart := PalOfs;
  if (OffBits >= 14 + 12) and (OffBits < Cardinal(B.Limit)) then DataStart := OffBits;
  if DataStart >= B.Limit then Fail('BMP: no pixel data');

  if (Comp = 0) and (Bpp = 16) then
  begin
    Masks[0] := $7C00; Masks[1] := $03E0; Masks[2] := $001F; Masks[3] := 0;
  end;
  if (Comp = 0) and (Bpp = 32) then
  begin
    Masks[0] := $FF0000; Masks[1] := $FF00; Masks[2] := $FF; Masks[3] := $FF000000;
  end;
  UseAlphaHeuristic := (Comp = 0) and (Bpp = 32);
  for I := 0 to 3 do MaskInfo(Masks[I], MShift[I], MBits[I]);

  if (Comp = 1) or (Comp = 2) then
    CheckRatio(W, H, B.Limit - DataStart, 1024)
  else
  begin
    Stride := ((Int64(W) * Bpp + 31) div 32) * 4;
    if DataStart + Stride * H > B.Limit then Fail('BMP: truncated pixel data');
  end;

  Result := TRaster.Create(W, H);
  try
    if (Comp = 1) or (Comp = 2) then
      DecodeRle(Comp = 2)
    else
    begin
      AnyAlpha := False;
      for Y := 0 to H - 1 do
      begin
        if TopDown then DY := Y else DY := H - 1 - Y;
        Row := Result.Scanline(DY);
        RowOfs := DataStart + Int64(Y) * Stride;
        case Bpp of
          1, 4, 8:
            for X := 0 to W - 1 do
            begin
              case Bpp of
                1: Idx := (B.Data[RowOfs + X shr 3] shr (7 - (X and 7))) and 1;
                4: if (X and 1) = 0 then Idx := B.Data[RowOfs + X shr 1] shr 4
                   else Idx := B.Data[RowOfs + X shr 1] and 15;
              else
                Idx := B.Data[RowOfs + X];
              end;
              Row^[X] := Pal[Idx];
            end;
          24:
            for X := 0 to W - 1 do
            begin
              Row^[X].B := B.Data[RowOfs + X * 3];
              Row^[X].G := B.Data[RowOfs + X * 3 + 1];
              Row^[X].R := B.Data[RowOfs + X * 3 + 2];
              Row^[X].A := 255;
            end;
          16, 32:
            for X := 0 to W - 1 do
            begin
              if Bpp = 16 then
                V := B.Data[RowOfs + X * 2] or (Cardinal(B.Data[RowOfs + X * 2 + 1]) shl 8)
              else
                V := PeekU32At(B.Data, RowOfs + X * 4);
              Px.R := MaskVal(V, MShift[0], MBits[0]);
              Px.G := MaskVal(V, MShift[1], MBits[1]);
              Px.B := MaskVal(V, MShift[2], MBits[2]);
              if MBits[3] > 0 then
              begin
                Px.A := MaskVal(V, MShift[3], MBits[3]);
                if Px.A <> 0 then AnyAlpha := True;
              end
              else
                Px.A := 255;
              Row^[X] := Px;
            end;
        end;
      end;
      (* 32-bit BI_RGB: the 4th byte is only alpha if someone actually used it *)
      if UseAlphaHeuristic and not AnyAlpha then
        for Y := 0 to H - 1 do
        begin
          Row := Result.Scanline(Y);
          for X := 0 to W - 1 do Row^[X].A := 255;
        end;
    end;
  except
    Result.Free;
    raise;
  end;
  if XPPM > 0 then DPI := Max(1, Round(XPPM * 0.0254));
end;

procedure WriteBMP(R: TRaster; S: TStream; DPI: Integer);
var
  Opaque: Boolean;
  W, H, Bpp, HdrSize, Stride, Y, X, PPM: Integer;
  ImgSize: Int64;
  Row: TBytes;
  Src: PPixelArray;
  I: Integer;
begin
  CheckSaveRaster(R, MaxImageDim);
  W := R.Width; H := R.Height;
  Opaque := IsOpaque(R);
  if Opaque then begin Bpp := 24; HdrSize := 40; end
  else begin Bpp := 32; HdrSize := 108; end;
  Stride := ((W * Bpp + 31) div 32) * 4;
  ImgSize := Int64(Stride) * H;
  if ImgSize + 14 + HdrSize > $7FFFFFFF then Fail('BMP: image too large');
  if DPI <= 0 then DPI := 96;
  PPM := Round(DPI / 0.0254);
  (* BITMAPFILEHEADER *)
  WAscii(S, 'BM');
  WU32(S, Cardinal(14 + HdrSize + ImgSize));
  WU32(S, 0);
  WU32(S, 14 + HdrSize);
  (* BITMAPINFOHEADER / BITMAPV4HEADER *)
  WU32(S, HdrSize);
  WI32(S, W);
  WI32(S, H);
  WU16(S, 1);
  WU16(S, Bpp);
  if Opaque then WU32(S, 0) else WU32(S, 3); (* BI_RGB / BI_BITFIELDS *)
  WU32(S, Cardinal(ImgSize));
  WI32(S, PPM);
  WI32(S, PPM);
  WU32(S, 0);
  WU32(S, 0);
  if not Opaque then
  begin
    WU32(S, $00FF0000);
    WU32(S, $0000FF00);
    WU32(S, $000000FF);
    WU32(S, $FF000000);
    WU32(S, $73524742); (* 'sRGB' *)
    for I := 1 to 9 do WU32(S, 0); (* endpoints *)
    for I := 1 to 3 do WU32(S, 0); (* gamma *)
  end;
  SetLength(Row, Stride);
  for Y := H - 1 downto 0 do
  begin
    Src := R.Scanline(Y);
    FillChar(Row[0], Stride, 0);
    if Opaque then
      for X := 0 to W - 1 do
      begin
        Row[X * 3] := Src^[X].B;
        Row[X * 3 + 1] := Src^[X].G;
        Row[X * 3 + 2] := Src^[X].R;
      end
    else
      Move(Src^[0], Row[0], W * 4); (* BGRA = memory order of TPixel *)
    S.WriteBuffer(Row[0], Stride);
  end;
end;

(* ====================================================================== *)
(* TGA                                                                    *)
(* ====================================================================== *)

function Pixel16(V: Integer; UseAlpha: Boolean): TPixel;
begin
  Result.R := (((V shr 10) and 31) * 255 + 15) div 31;
  Result.G := (((V shr 5) and 31) * 255 + 15) div 31;
  Result.B := ((V and 31) * 255 + 15) div 31;
  if UseAlpha and ((V and $8000) = 0) then Result.A := 0 else Result.A := 255;
end;

function ReadTGA(S: TStream): TRaster;
var
  B: TBin;
  IdLen, CMapType, ImgType, CMFirst, CMLen, CMBits, W, H, Bpp, Desc: Integer;
  PB, CB, I, K, N, Cnt, Hdr, X, Y, DX, DY, AlphaBits, Ofs, PalSize: Integer;
  Pal: array of TPixel;
  Raw: TBytes;
  RLE, TopDown, RightToLeft, AnyAlpha, UseAlpha: Boolean;
  Px: TPixel;

  function EntryToPixel(Ofs: Integer; Bits: Integer): TPixel;
  begin
    case Bits of
      15, 16: Result := Pixel16(B.Data[Ofs] or (Integer(B.Data[Ofs + 1]) shl 8), Bits = 16);
      24: Result := MakePixel(B.Data[Ofs + 2], B.Data[Ofs + 1], B.Data[Ofs]);
    else
      Result := MakePixel(B.Data[Ofs + 2], B.Data[Ofs + 1], B.Data[Ofs], B.Data[Ofs + 3]);
    end;
  end;

begin
  BinLoad(B, S);
  Need(B, 18);
  IdLen := RdU8(B);
  CMapType := RdU8(B);
  ImgType := RdU8(B);
  CMFirst := RdU16(B);
  CMLen := RdU16(B);
  CMBits := RdU8(B);
  RdU16(B); RdU16(B); (* origin *)
  W := RdU16(B);
  H := RdU16(B);
  Bpp := RdU8(B);
  Desc := RdU8(B);
  if CMapType > 1 then Fail('TGA: invalid colour map type');
  if not (ImgType in [1, 2, 3, 9, 10, 11]) then Fail('TGA: unsupported or invalid image type');
  CheckDims(W, H);
  RLE := ImgType >= 9;
  case ImgType of
    1, 9:
      begin
        if CMapType <> 1 then Fail('TGA: colour-mapped image without a colour map');
        if not (Bpp in [8, 16]) then Fail('TGA: bad index depth');
      end;
    2, 10: if not (Bpp in [15, 16, 24, 32]) then Fail('TGA: bad pixel depth');
  else
    if not (Bpp in [8, 16]) then Fail('TGA: bad greyscale depth');
  end;
  Skip(B, IdLen);
  PalSize := 0;
  if CMapType = 1 then
  begin
    if not (CMBits in [15, 16, 24, 32]) then Fail('TGA: bad colour map entry size');
    CB := (CMBits + 7) div 8;
    Need(B, Int64(CMLen) * CB);
    PalSize := CMFirst + CMLen;
    SetLength(Pal, PalSize);
    for I := 0 to PalSize - 1 do Pal[I] := clBlackPx;
    for I := 0 to CMLen - 1 do
      Pal[CMFirst + I] := EntryToPixel(B.Pos + I * CB, CMBits);
    Inc(B.Pos, CMLen * CB);
  end;
  PB := (Bpp + 7) div 8;
  N := W * H;
  if RLE then CheckRatio(W, H, Remaining(B), 128)
  else Need(B, Int64(N) * PB);
  SetLength(Raw, Int64(N) * PB);
  if not RLE then
  begin
    Move(B.Data[B.Pos], Raw[0], N * PB);
    Inc(B.Pos, N * PB);
  end
  else
  begin
    I := 0;
    while I < N do
    begin
      Hdr := RdU8(B);
      Cnt := (Hdr and 127) + 1;
      if Cnt > N - I then Cnt := N - I; (* tolerate overlong last packet *)
      if (Hdr and 128) <> 0 then
      begin
        Need(B, PB);
        for K := 0 to Cnt - 1 do
          Move(B.Data[B.Pos], Raw[(I + K) * PB], PB);
        Inc(B.Pos, PB);
      end
      else
      begin
        Need(B, Int64(Cnt) * PB);
        Move(B.Data[B.Pos], Raw[I * PB], Cnt * PB);
        Inc(B.Pos, Cnt * PB);
      end;
      Inc(I, Cnt);
    end;
  end;
  TopDown := (Desc and $20) <> 0;
  RightToLeft := (Desc and $10) <> 0;
  AlphaBits := Desc and 15;
  AnyAlpha := False;
  if (Bpp = 32) and (ImgType in [2, 10]) then
  begin
    for I := 0 to N - 1 do
      if Raw[I * 4 + 3] <> 0 then
      begin
        AnyAlpha := True;
        Break;
      end;
  end;
  UseAlpha := AnyAlpha or ((AlphaBits > 0) and (Bpp = 32));
  Result := TRaster.Create(W, H);
  try
    for Y := 0 to H - 1 do
    begin
      if TopDown then DY := Y else DY := H - 1 - Y;
      for X := 0 to W - 1 do
      begin
        if RightToLeft then DX := W - 1 - X else DX := X;
        Ofs := (Y * W + X) * PB;
        case ImgType of
          1, 9:
            begin
              if Bpp = 8 then K := Raw[Ofs] else K := Raw[Ofs] or (Integer(Raw[Ofs + 1]) shl 8);
              if K < PalSize then Px := Pal[K] else Px := clBlackPx;
            end;
          3, 11:
            if Bpp = 8 then Px := MakePixel(Raw[Ofs], Raw[Ofs], Raw[Ofs])
            else Px := MakePixel(Raw[Ofs], Raw[Ofs], Raw[Ofs], Raw[Ofs + 1]);
        else
          case Bpp of
            15, 16: Px := Pixel16(Raw[Ofs] or (Integer(Raw[Ofs + 1]) shl 8), (Bpp = 16) and (AlphaBits > 0));
            24: Px := MakePixel(Raw[Ofs + 2], Raw[Ofs + 1], Raw[Ofs]);
          else
            if UseAlpha then Px := MakePixel(Raw[Ofs + 2], Raw[Ofs + 1], Raw[Ofs], Raw[Ofs + 3])
            else Px := MakePixel(Raw[Ofs + 2], Raw[Ofs + 1], Raw[Ofs]);
          end;
        end;
        Result.Scanline(DY)^[DX] := Px;
      end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure WriteTGA(R: TRaster; S: TStream; RLE: Boolean);
var
  Opaque: Boolean;
  W, H, PB, X, Y, I, Run, L, OutLen: Integer;
  Line, Outp: TBytes;
  Src: PPixelArray;

  function Same(A, B2: Integer): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to PB - 1 do
      if Line[A * PB + K] <> Line[B2 * PB + K] then Exit(False);
    Result := True;
  end;

  procedure Put(V: Byte);
  begin
    Outp[OutLen] := V;
    Inc(OutLen);
  end;

  procedure PutPix(Index: Integer);
  var
    K: Integer;
  begin
    for K := 0 to PB - 1 do Put(Line[Index * PB + K]);
  end;

begin
  CheckSaveRaster(R, 65535);
  W := R.Width; H := R.Height;
  Opaque := IsOpaque(R);
  if Opaque then PB := 3 else PB := 4;
  WU8(S, 0);  (* id length *)
  WU8(S, 0);  (* no colour map *)
  if RLE then WU8(S, 10) else WU8(S, 2);
  WU16(S, 0); WU16(S, 0); WU8(S, 0); (* colour map spec *)
  WU16(S, 0); WU16(S, 0);            (* origin *)
  WU16(S, W);
  WU16(S, H);
  WU8(S, PB * 8);
  if Opaque then WU8(S, $20) else WU8(S, $28); (* top-left origin, alpha bits *)
  SetLength(Line, W * PB);
  SetLength(Outp, W * (PB + 1) + 16);
  for Y := 0 to H - 1 do
  begin
    Src := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      Line[X * PB] := Src^[X].B;
      Line[X * PB + 1] := Src^[X].G;
      Line[X * PB + 2] := Src^[X].R;
      if PB = 4 then Line[X * PB + 3] := Src^[X].A;
    end;
    if not RLE then
    begin
      WBytes(S, Line, W * PB);
      Continue;
    end;
    OutLen := 0;
    X := 0;
    while X < W do
    begin
      Run := 1;
      while (X + Run < W) and (Run < 128) and Same(X, X + Run) do Inc(Run);
      if Run >= 2 then
      begin
        Put($80 or (Run - 1));
        PutPix(X);
        Inc(X, Run);
      end
      else
      begin
        L := 1;
        while (X + L < W) and (L < 128) and
          not ((X + L + 1 < W) and Same(X + L, X + L + 1)) do Inc(L);
        Put(L - 1);
        for I := X to X + L - 1 do PutPix(I);
        Inc(X, L);
      end;
    end;
    WBytes(S, Outp, OutLen);
  end;
  (* TGA 2.0 footer: no extension/developer areas *)
  WU32(S, 0);
  WU32(S, 0);
  WAscii(S, 'TRUEVISION-XFILE.');
  WU8(S, 0);
end;

(* ====================================================================== *)
(* PCX                                                                    *)
(* ====================================================================== *)

function ReadPCX(S: TStream; out DPI: Integer): TRaster;
var
  B: TBin;
  Enc, Bpp, XMin, YMin, XMax, YMax, HDpi, NPlanes, BPL, W, H, I, X, Y, Pl: Integer;
  Total: Int64;
  Buf: TBytes;
  D, N, DataEnd, Idx, Bit: Integer;
  V: Byte;
  Pal: array[0..255] of TPixel;
  HasVga: Boolean;
  Row: PPixelArray;
  LineOfs: Integer;
begin
  BinLoad(B, S);
  Need(B, 128);
  if B.Data[0] <> $0A then Fail('Not a PCX file');
  Enc := B.Data[2];
  Bpp := B.Data[3];
  B.Pos := 4;
  XMin := RdU16(B); YMin := RdU16(B); XMax := RdU16(B); YMax := RdU16(B);
  HDpi := RdU16(B);
  NPlanes := B.Data[65];
  BPL := B.Data[66] or (Integer(B.Data[67]) shl 8);
  if Enc > 1 then Fail('PCX: unknown encoding');
  W := XMax - XMin + 1;
  H := YMax - YMin + 1;
  CheckDims(W, H);
  if not (((Bpp = 8) and (NPlanes in [1, 3, 4])) or ((Bpp = 1) and (NPlanes in [1, 2, 3, 4])) or
    ((Bpp in [2, 4]) and (NPlanes = 1))) then
    Fail('PCX: unsupported bit depth / plane combination');
  if BPL < (W * Bpp + 7) div 8 then Fail('PCX: bad bytes-per-line');
  DPI := 96;
  if (HDpi > 0) and (HDpi < 100000) then DPI := HDpi;
  (* 16-colour header palette *)
  for I := 0 to 15 do
    Pal[I] := MakePixel(B.Data[16 + I * 3], B.Data[17 + I * 3], B.Data[18 + I * 3]);
  for I := 16 to 255 do Pal[I] := clBlackPx;
  DataEnd := B.Limit;
  HasVga := False;
  if (Bpp = 8) and (NPlanes = 1) then
  begin
    if (B.Limit >= 128 + 769) and (B.Data[B.Limit - 769] = $0C) then
    begin
      HasVga := True;
      for I := 0 to 255 do
        Pal[I] := MakePixel(B.Data[B.Limit - 768 + I * 3], B.Data[B.Limit - 767 + I * 3],
          B.Data[B.Limit - 766 + I * 3]);
      DataEnd := B.Limit - 769;
    end
    else
      for I := 0 to 255 do Pal[I] := MakePixel(I, I, I);
  end;
  Total := Int64(BPL) * NPlanes * H;
  if Enc = 1 then CheckRatio(BPL * NPlanes, H, DataEnd - 128, 63)
  else if 128 + Total > DataEnd then Fail('PCX: truncated pixel data');
  SetLength(Buf, Total);
  B.Pos := 128;
  if Enc = 0 then
    Move(B.Data[128], Buf[0], Total)
  else
  begin
    D := 0;
    while D < Total do
    begin
      if B.Pos >= DataEnd then
      begin
        (* data overlapped by the palette marker: accept if almost done *)
        if HasVga and (B.Pos < B.Limit) then DataEnd := B.Limit
        else Fail('PCX: truncated pixel data');
      end;
      V := B.Data[B.Pos];
      Inc(B.Pos);
      if V >= $C0 then
      begin
        N := V and $3F;
        if B.Pos >= B.Limit then Fail('PCX: truncated pixel data');
        V := B.Data[B.Pos];
        Inc(B.Pos);
        if N > Total - D then N := Total - D;
        FillChar(Buf[D], N, V);
        Inc(D, N);
      end
      else
      begin
        Buf[D] := V;
        Inc(D);
      end;
    end;
  end;
  if (Bpp = 1) and (NPlanes = 1) then
  begin
    Pal[0] := clBlackPx;
    Pal[1] := clWhitePx;
  end;
  Result := TRaster.Create(W, H);
  try
    for Y := 0 to H - 1 do
    begin
      Row := Result.Scanline(Y);
      LineOfs := Y * BPL * NPlanes;
      if Bpp = 8 then
      begin
        if NPlanes = 1 then
          for X := 0 to W - 1 do Row^[X] := Pal[Buf[LineOfs + X]]
        else
          for X := 0 to W - 1 do
          begin
            Row^[X].R := Buf[LineOfs + X];
            Row^[X].G := Buf[LineOfs + BPL + X];
            Row^[X].B := Buf[LineOfs + 2 * BPL + X];
            if NPlanes = 4 then Row^[X].A := Buf[LineOfs + 3 * BPL + X]
            else Row^[X].A := 255;
          end;
      end
      else if Bpp = 1 then
        for X := 0 to W - 1 do
        begin
          Idx := 0;
          for Pl := 0 to NPlanes - 1 do
          begin
            Bit := (Buf[LineOfs + Pl * BPL + X shr 3] shr (7 - (X and 7))) and 1;
            Idx := Idx or (Bit shl Pl);
          end;
          Row^[X] := Pal[Idx];
        end
      else
        for X := 0 to W - 1 do
        begin
          if Bpp = 2 then Idx := (Buf[LineOfs + X shr 2] shr (6 - 2 * (X and 3))) and 3
          else Idx := (Buf[LineOfs + X shr 1] shr (4 - 4 * (X and 1))) and 15;
          Row^[X] := Pal[Idx];
        end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure WritePCX(R: TRaster; S: TStream; DPI: Integer);
var
  W, H, BPL, X, Y, Pl, I, Run, OutLen: Integer;
  Hdr, Plane, Outp: TBytes;
  Src: PPixelArray;
  V: Byte;
begin
  CheckSaveRaster(R, 65535);
  W := R.Width; H := R.Height;
  BPL := W + (W and 1);
  if DPI <= 0 then DPI := 96;
  SetLength(Hdr, 128);
  FillChar(Hdr[0], 128, 0);
  Hdr[0] := $0A; Hdr[1] := 5; Hdr[2] := 1; Hdr[3] := 8;
  Hdr[8] := (W - 1) and $FF; Hdr[9] := (W - 1) shr 8;
  Hdr[10] := (H - 1) and $FF; Hdr[11] := (H - 1) shr 8;
  Hdr[12] := DPI and $FF; Hdr[13] := (DPI shr 8) and $FF;
  Hdr[14] := DPI and $FF; Hdr[15] := (DPI shr 8) and $FF;
  Hdr[65] := 3;
  Hdr[66] := BPL and $FF; Hdr[67] := BPL shr 8;
  Hdr[68] := 1;
  WBytes(S, Hdr, 128);
  SetLength(Plane, BPL);
  SetLength(Outp, BPL * 2 + 4);
  for Y := 0 to H - 1 do
  begin
    Src := R.Scanline(Y);
    for Pl := 0 to 2 do
    begin
      for X := 0 to W - 1 do
        case Pl of
          0: Plane[X] := Src^[X].R;
          1: Plane[X] := Src^[X].G;
        else
          Plane[X] := Src^[X].B;
        end;
      if BPL > W then Plane[W] := 0;
      OutLen := 0;
      I := 0;
      while I < BPL do
      begin
        V := Plane[I];
        Run := 1;
        while (I + Run < BPL) and (Run < 63) and (Plane[I + Run] = V) do Inc(Run);
        if (Run > 1) or (V >= $C0) then
        begin
          Outp[OutLen] := $C0 or Run;
          Outp[OutLen + 1] := V;
          Inc(OutLen, 2);
        end
        else
        begin
          Outp[OutLen] := V;
          Inc(OutLen);
        end;
        Inc(I, Run);
      end;
      WBytes(S, Outp, OutLen);
    end;
  end;
end;

(* ====================================================================== *)
(* PNM (PBM / PGM / PPM)                                                  *)
(* ====================================================================== *)

function ReadPNM(S: TStream): TRaster;
var
  B: TBin;
  Kind, W, H, MaxVal, X, Y, C, Samples, BPS, I: Integer;
  Row: PPixelArray;
  V: array[0..2] of Integer;
  RowBytes: Integer;

  function IsWS(Ch: Byte): Boolean;
  begin
    Result := Ch in [9, 10, 11, 12, 13, 32];
  end;

  procedure SkipWSComments;
  begin
    while B.Pos < B.Limit do
    begin
      if IsWS(B.Data[B.Pos]) then Inc(B.Pos)
      else if B.Data[B.Pos] = Ord('#') then
      begin
        while (B.Pos < B.Limit) and not (B.Data[B.Pos] in [10, 13]) do Inc(B.Pos);
      end
      else
        Break;
    end;
  end;

  function ReadInt: Integer;
  var
    Acc: Int64;
    Digits: Integer;
  begin
    SkipWSComments;
    Acc := 0;
    Digits := 0;
    while (B.Pos < B.Limit) and (B.Data[B.Pos] in [Ord('0')..Ord('9')]) do
    begin
      Acc := Acc * 10 + (B.Data[B.Pos] - Ord('0'));
      if Acc > 100000000 then Fail('PNM: number too large');
      Inc(B.Pos);
      Inc(Digits);
    end;
    if Digits = 0 then Fail('PNM: expected a number (truncated or corrupt)');
    Result := Acc;
  end;

  function Scale(Val: Integer): Byte;
  begin
    if Val > MaxVal then Val := MaxVal;
    if MaxVal = 255 then Result := Val
    else Result := (Val * 255 + MaxVal div 2) div MaxVal;
  end;

  function ReadBinSample: Integer;
  begin
    if BPS = 1 then
    begin
      Result := B.Data[B.Pos];
      Inc(B.Pos);
    end
    else
    begin
      Result := (Integer(B.Data[B.Pos]) shl 8) or B.Data[B.Pos + 1];
      Inc(B.Pos, 2);
    end;
  end;

begin
  RowBytes := 0;
  BinLoad(B, S);
  Need(B, 3);
  if (B.Data[0] <> Ord('P')) or not (B.Data[1] in [Ord('1')..Ord('6')]) then
    Fail('Not a PBM/PGM/PPM file');
  Kind := B.Data[1] - Ord('0');
  B.Pos := 2;
  W := ReadInt;
  H := ReadInt;
  CheckDims(W, H);
  if Kind in [1, 4] then MaxVal := 1 else MaxVal := ReadInt;
  if (MaxVal < 1) or (MaxVal > 65535) then Fail('PNM: bad maximum value');
  if Kind in [3, 6] then Samples := 3 else Samples := 1;
  if MaxVal > 255 then BPS := 2 else BPS := 1;
  if Kind >= 4 then
  begin
    (* exactly one whitespace byte before the binary data *)
    Need(B, 1);
    if not IsWS(B.Data[B.Pos]) then Fail('PNM: bad header');
    Inc(B.Pos);
    if Kind = 4 then RowBytes := (W + 7) div 8
    else RowBytes := W * Samples * BPS;
    Need(B, Int64(RowBytes) * H);
  end
  else
    Need(B, Int64(W) * H * Samples); (* every ASCII sample needs at least one byte *)
  Result := TRaster.Create(W, H);
  try
    for Y := 0 to H - 1 do
    begin
      Row := Result.Scanline(Y);
      case Kind of
        1:
          for X := 0 to W - 1 do
          begin
            SkipWSComments;
            Need(B, 1);
            C := B.Data[B.Pos];
            Inc(B.Pos);
            if C = Ord('1') then Row^[X] := clBlackPx
            else if C = Ord('0') then Row^[X] := clWhitePx
            else Fail('PNM: bad bit value');
          end;
        2, 3:
          for X := 0 to W - 1 do
          begin
            for I := 0 to Samples - 1 do V[I] := Scale(ReadInt);
            if Samples = 1 then Row^[X] := MakePixel(V[0], V[0], V[0])
            else Row^[X] := MakePixel(V[0], V[1], V[2]);
          end;
        4:
          begin
            for X := 0 to W - 1 do
              if ((B.Data[B.Pos + X shr 3] shr (7 - (X and 7))) and 1) = 1 then Row^[X] := clBlackPx
              else Row^[X] := clWhitePx;
            Inc(B.Pos, RowBytes);
          end;
      else
        for X := 0 to W - 1 do
        begin
          for I := 0 to Samples - 1 do V[I] := Scale(ReadBinSample);
          if Samples = 1 then Row^[X] := MakePixel(V[0], V[0], V[0])
          else Row^[X] := MakePixel(V[0], V[1], V[2]);
        end;
      end;
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure WritePNM(R: TRaster; S: TStream; Kind: Integer);
var
  W, H, X, Y, RowBytes: Integer;
  Line: TBytes;
  Src: PPixelArray;
begin
  CheckSaveRaster(R, MaxInt);
  W := R.Width; H := R.Height;
  if not (Kind in [4, 5, 6]) then Kind := 6;
  WAscii(S, 'P' + IntToStr(Kind) + #10 + IntToStr(W) + ' ' + IntToStr(H) + #10);
  if Kind <> 4 then WAscii(S, '255'#10);
  case Kind of
    4: RowBytes := (W + 7) div 8;
    5: RowBytes := W;
  else
    RowBytes := W * 3;
  end;
  SetLength(Line, RowBytes);
  for Y := 0 to H - 1 do
  begin
    Src := R.Scanline(Y);
    if Kind = 4 then FillChar(Line[0], RowBytes, 0);
    for X := 0 to W - 1 do
      case Kind of
        4: if Luminance(Src^[X]) < 128 then
             Line[X shr 3] := Line[X shr 3] or (128 shr (X and 7));
        5: Line[X] := Luminance(Src^[X]);
      else
        begin
          Line[X * 3] := Src^[X].R;
          Line[X * 3 + 1] := Src^[X].G;
          Line[X * 3 + 2] := Src^[X].B;
        end;
      end;
    WBytes(S, Line, RowBytes);
  end;
end;

(* ====================================================================== *)
(* dispatch                                                               *)
(* ====================================================================== *)

function NormExt(const Ext: string): string;
begin
  Result := LowerCase(Trim(Ext));
  if (Result <> '') and (Result[1] <> '.') then Result := '.' + Result;
end;

function ExtIn(const E: string; const List: array of string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(List) do
    if E = List[I] then Exit(True);
  Result := False;
end;

type
  TRegFormat = record
    Exts: array of string;
    Desc: string;
    Load: TFormatLoadDoc;
    Save: TFormatSaveDoc;
    Detect: TFormatDetect;
  end;

var
  GFormats: array of TRegFormat;

procedure RegisterImageFormat(const Exts, Description: string; Load: TFormatLoadDoc;
  Save: TFormatSaveDoc; Detect: TFormatDetect);
var
  N, P: Integer;
  Rest, One: string;
begin
  N := Length(GFormats);
  SetLength(GFormats, N + 1);
  Rest := Exts;
  while Rest <> '' do
  begin
    P := Pos(';', Rest);
    if P = 0 then P := Length(Rest) + 1;
    One := NormExt(Trim(Copy(Rest, 1, P - 1)));
    Delete(Rest, 1, P);
    if One <> '' then
    begin
      SetLength(GFormats[N].Exts, Length(GFormats[N].Exts) + 1);
      GFormats[N].Exts[High(GFormats[N].Exts)] := One;
    end;
  end;
  GFormats[N].Desc := Description;
  GFormats[N].Load := Load;
  GFormats[N].Save := Save;
  GFormats[N].Detect := Detect;
end;

function RegisteredFormatCount: Integer;
begin
  Result := Length(GFormats);
end;

(* index of the registered format handling E, -1 if none *)
function FindRegFormat(const E: string; ForSave: Boolean): Integer;
var
  I, J: Integer;
begin
  for I := 0 to High(GFormats) do
    for J := 0 to High(GFormats[I].Exts) do
      if GFormats[I].Exts[J] = E then
      begin
        if ForSave and not Assigned(GFormats[I].Save) then Continue;
        if (not ForSave) and not Assigned(GFormats[I].Load) then Continue;
        Exit(I);
      end;
  Result := -1;
end;

function RegExtMask(I: Integer): string;
var
  J: Integer;
begin
  Result := '';
  for J := 0 to High(GFormats[I].Exts) do
  begin
    if Result <> '' then Result := Result + ';';
    Result := Result + '*' + GFormats[I].Exts[J];
  end;
end;

function CanLoadExt(const Ext: string): Boolean;
begin
  if FindRegFormat(NormExt(Ext), False) >= 0 then Exit(True);
  Result := ExtIn(NormExt(Ext), ['.fxp', '.bmp', '.dib', '.tga', '.pcx', '.ppm', '.pgm',
    '.pbm', '.pnm', '.gif']);
end;

function CanSaveExt(const Ext: string): Boolean;
begin
  if FindRegFormat(NormExt(Ext), True) >= 0 then Exit(True);
  Result := ExtIn(NormExt(Ext), ['.fxp', '.bmp', '.dib', '.tga', '.pcx', '.ppm', '.pgm',
    '.pbm', '.pnm', '.gif']);
end;

function LoadFilterString: string;
var
  I: Integer;
begin
  Result := 'FMXPaint Image (*.fxp)|*.fxp|' +
    'Windows Bitmap (*.bmp;*.dib)|*.bmp;*.dib|' +
    'Truevision Targa (*.tga)|*.tga|' +
    'ZSoft Paintbrush (*.pcx)|*.pcx|' +
    'Portable Anymap (*.ppm;*.pgm;*.pbm;*.pnm)|*.ppm;*.pgm;*.pbm;*.pnm|' +
    'CompuServe GIF (*.gif)|*.gif';
  for I := 0 to High(GFormats) do
    if Assigned(GFormats[I].Load) then
      Result := Result + '|' + GFormats[I].Desc + ' (' + RegExtMask(I) + ')|' + RegExtMask(I);
end;

function SaveFilterString: string;
var
  I: Integer;
begin
  Result := 'FMXPaint Image (*.fxp)|*.fxp|' +
    'Windows Bitmap (*.bmp)|*.bmp|' +
    'Truevision Targa (*.tga)|*.tga|' +
    'ZSoft Paintbrush (*.pcx)|*.pcx|' +
    'Portable Pixmap (*.ppm)|*.ppm|' +
    'Portable Graymap (*.pgm)|*.pgm|' +
    'Portable Bitmap (*.pbm)|*.pbm|' +
    'CompuServe GIF (*.gif)|*.gif';
  for I := 0 to High(GFormats) do
    if Assigned(GFormats[I].Save) and (Length(GFormats[I].Exts) > 0) then
      Result := Result + '|' + GFormats[I].Desc + ' (*' + GFormats[I].Exts[0] + ')|*' +
        GFormats[I].Exts[0];
end;

function AllLoadMask: string;
var
  I: Integer;
begin
  Result := '*.fxp;*.bmp;*.dib;*.tga;*.pcx;*.ppm;*.pgm;*.pbm;*.pnm;*.gif';
  for I := 0 to High(GFormats) do
    if Assigned(GFormats[I].Load) then Result := Result + ';' + RegExtMask(I);
end;

function DetectImageFormat(S: TStream): string;
var
  Hdr: array[0..7] of Byte;
  N, I: Integer;
  Pos0: Int64;
  Big: TBytes;
begin
  Result := '';
  Pos0 := S.Position;
  (* registered formats first: they have specific signatures *)
  if Length(GFormats) > 0 then
  begin
    SetLength(Big, 64);
    N := S.Read(Big[0], 64);
    S.Position := Pos0;
    SetLength(Big, N);
    for I := 0 to High(GFormats) do
      if Assigned(GFormats[I].Detect) and Assigned(GFormats[I].Load) and
        (Length(GFormats[I].Exts) > 0) and GFormats[I].Detect(Big) then
        Exit(GFormats[I].Exts[0]);
  end;
  FillChar(Hdr, SizeOf(Hdr), 0);
  N := S.Read(Hdr, SizeOf(Hdr));
  S.Position := Pos0;
  if N < 3 then Exit;
  if (N >= 4) and (Hdr[0] = Ord('F')) and (Hdr[1] = Ord('X')) and (Hdr[2] = Ord('P')) and (Hdr[3] = Ord('T')) then
    Result := '.fxp'
  else if (Hdr[0] = Ord('B')) and (Hdr[1] = Ord('M')) then
    Result := '.bmp'
  else if (Hdr[0] = Ord('G')) and (Hdr[1] = Ord('I')) and (Hdr[2] = Ord('F')) then
    Result := '.gif'
  else if (Hdr[0] = $0A) and (Hdr[1] <= 5) and (Hdr[2] <= 1) then
    Result := '.pcx'
  else if (Hdr[0] = Ord('P')) and (Hdr[1] >= Ord('1')) and (Hdr[1] <= Ord('6')) then
    Result := '.ppm';
end;

(* converts stray RTL/stream errors from corrupt data into EImgFormat *)
procedure Reraise(E: Exception);
begin
  if E is EImgFormat then raise EImgFormat.Create(E.Message);
  raise EImgFormat.Create('Corrupt or unsupported image: ' + E.Message);
end;

function DocFromRaster(R: TRaster; DPI: Integer): TImgDocument;
begin
  try
    Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    Result[0].Raster.Assign(R);
    if DPI > 0 then Result.DPI := DPI;
    Result.Modified := False;
  finally
    R.Free;
  end;
end;

function DocFromGif(S: TStream): TImgDocument;
var
  Anim: TGifAnimation;
  I: Integer;
  Obj: TImgObject;
begin
  Anim := TGifAnimation.Create;
  try
    Anim.LoadFromStream(S);
    Result := TImgDocument.Create(Anim.Width, Anim.Height, clTransparentPx);
    try
      Result[0].Raster.Assign(Anim.Frame(0).Raster);
      if Anim.FrameCount > 1 then
      begin
        Result[0].Name := 'Frame 1';
        for I := 1 to Anim.FrameCount - 1 do
        begin
          Obj := TImgObject.Create('Frame ' + IntToStr(I + 1), 0, 0);
          Obj.Raster.Assign(Anim.Frame(I).Raster);
          Obj.Visible := False;
          Result.ActiveIndex := Result.Count - 1;
          Result.AddObject(Obj);
        end;
      end;
      Result.ActiveIndex := 0;
      Result.Modified := False;
    except
      Result.Free;
      raise;
    end;
  finally
    Anim.Free;
  end;
end;

function LoadImageFromStream(S: TStream; const Ext: string): TImgDocument;
var
  E: string;
  DPI: Integer;
  StartPos: Int64;
begin
  StartPos := S.Position; (* colour management hook *)
  E := NormExt(Ext);
  if not CanLoadExt(E) then E := DetectImageFormat(S);
  if E = '' then raise EImgFormat.Create('Unsupported or unrecognised file format');
  try
    if FindRegFormat(E, False) >= 0 then
    begin
      Result := GFormats[FindRegFormat(E, False)].Load(S);
      if Result = nil then raise EImgFormat.Create('Could not read image');
    end
    else if E = '.fxp' then Result := LoadNativeFromStream(S)
    else if E = '.gif' then Result := DocFromGif(S)
    else if (E = '.bmp') or (E = '.dib') then
    begin
      Result := DocFromRaster(ReadBMP(S, DPI), DPI);
    end
    else if E = '.pcx' then Result := DocFromRaster(ReadPCX(S, DPI), DPI)
    else if E = '.tga' then Result := DocFromRaster(ReadTGA(S), 0)
    else Result := DocFromRaster(ReadPNM(S), 0);
    (* --- colour management hook --- *)
    if Assigned(ImgLoadedHook) and (E <> '.fxp') then
    try
      ImgLoadedHook(Result, S, StartPos, E);
    except
      (* a damaged profile never stops a file from opening *)
    end;
  except
    on X: EImgFormat do raise;
    on X: EReadError do begin Reraise(X); Result := nil; end;
    on X: EOutOfMemory do begin Reraise(X); Result := nil; end;
    on X: ERangeError do begin Reraise(X); Result := nil; end;
    on X: EIntError do begin Reraise(X); Result := nil; end;
  end;
end;

function LoadRasterFromStream(S: TStream; const Ext: string): TRaster;
var
  Doc: TImgDocument;
  E: string;
  DPI: Integer;
begin
  E := NormExt(Ext);
  if not CanLoadExt(E) then E := DetectImageFormat(S);
  if E = '' then raise EImgFormat.Create('Unsupported or unrecognised file format');
  try
    if (E = '.bmp') or (E = '.dib') then Result := ReadBMP(S, DPI)
    else if E = '.pcx' then Result := ReadPCX(S, DPI)
    else if E = '.tga' then Result := ReadTGA(S)
    else if ExtIn(E, ['.ppm', '.pgm', '.pbm', '.pnm']) then Result := ReadPNM(S)
    else
    begin
      (* .fxp: flattened; .gif: first frame *)
      Doc := LoadImageFromStream(S, E);
      try
        Result := TRaster.Create(0, 0);
        try
          if (E = '.gif') or ((Doc.Count = 1) and (Doc[0].Left = 0) and (Doc[0].Top = 0) and
            (Doc[0].Raster.Width = Doc.Width) and (Doc[0].Raster.Height = Doc.Height) and
            (Doc[0].Opacity = 255) and Doc[0].Visible) then
            Result.Assign(Doc[0].Raster) (* exact, keeps colour of transparent pixels *)
          else
            Doc.Composite(Result, False);
        except
          Result.Free;
          raise;
        end;
      finally
        Doc.Free;
      end;
    end;
  except
    on X: EImgFormat do raise;
    on X: EReadError do begin Reraise(X); Result := nil; end;
    on X: EOutOfMemory do begin Reraise(X); Result := nil; end;
    on X: ERangeError do begin Reraise(X); Result := nil; end;
    on X: EIntError do begin Reraise(X); Result := nil; end;
  end;
end;

procedure SaveRasterToStream(R: TRaster; S: TStream; const Ext: string; DPI: Integer);
var
  E: string;
  Anim: TGifAnimation;
  Doc: TImgDocument;
begin
  E := NormExt(Ext);
  if FindRegFormat(E, True) >= 0 then
  begin
    CheckSaveRaster(R, MaxImageDim);
    Doc := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    try
      Doc[0].Raster.Assign(R);
      if DPI > 0 then Doc.DPI := DPI;
      GFormats[FindRegFormat(E, True)].Save(Doc, S);
    finally
      Doc.Free;
    end;
  end
  else if (E = '.bmp') or (E = '.dib') then WriteBMP(R, S, DPI)
  else if E = '.tga' then WriteTGA(R, S, True)
  else if E = '.pcx' then WritePCX(R, S, DPI)
  else if (E = '.ppm') or (E = '.pnm') then WritePNM(R, S, 6)
  else if E = '.pgm' then WritePNM(R, S, 5)
  else if E = '.pbm' then WritePNM(R, S, 4)
  else if E = '.gif' then
  begin
    CheckSaveRaster(R, 65535);
    Anim := TGifAnimation.Create;
    try
      Anim.Width := R.Width;
      Anim.Height := R.Height;
      Anim.AddFrame(R.Clone, 0);
      Anim.Transparent := Anim.HasTransparentPixels;
      Anim.SaveToStream(S);
    finally
      Anim.Free;
    end;
  end
  else if E = '.fxp' then
  begin
    CheckSaveRaster(R, MaxImageDim);
    Doc := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    try
      Doc[0].Raster.Assign(R);
      if DPI > 0 then Doc.DPI := DPI;
      SaveNativeToStream(Doc, S);
    finally
      Doc.Free;
    end;
  end
  else
    raise EImgFormat.Create('Cannot save files of type "' + Ext + '"');
end;

procedure SaveImageToStream(Doc: TImgDocument; S: TStream; const Ext: string);
var
  Flat: TRaster;
begin
  (* --- colour management hook --- *)
  if Assigned(ImgSaveHook) and not ImgSaveHookBusy and (NormExt(Ext) <> '.fxp') then
    if ImgSaveHook(Doc, S, NormExt(Ext)) then Exit;
  if NormExt(Ext) = '.fxp' then
  begin
    SaveNativeToStream(Doc, S);
    Exit;
  end;
  (* registered formats get the whole document (e.g. layered PSD) *)
  if FindRegFormat(NormExt(Ext), True) >= 0 then
  begin
    GFormats[FindRegFormat(NormExt(Ext), True)].Save(Doc, S);
    Exit;
  end;
  if not CanSaveExt(Ext) then
    raise EImgFormat.Create('Cannot save files of type "' + Ext + '"');
  Flat := TRaster.Create(0, 0);
  try
    Doc.Composite(Flat, False);
    SaveRasterToStream(Flat, S, Ext, Doc.DPI);
  finally
    Flat.Free;
  end;
end;

function LoadImageFile(const FileName: string): TImgDocument;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := LoadImageFromStream(FS, ExtractFileExt(FileName));
  finally
    FS.Free;
  end;
  Result.FileName := FileName;
  Result.Modified := False;
end;

procedure SaveImageFile(Doc: TImgDocument; const FileName: string);
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SaveImageToStream(Doc, M, ExtractFileExt(FileName));
    M.SaveToFile(FileName);
  finally
    M.Free;
  end;
end;

procedure SaveRasterToFile(R: TRaster; const FileName: string);
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SaveRasterToStream(R, M, ExtractFileExt(FileName), 96);
    M.SaveToFile(FileName);
  finally
    M.Free;
  end;
end;

function LoadRasterFromFile(const FileName: string): TRaster;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    Result := LoadRasterFromStream(FS, ExtractFileExt(FileName));
  finally
    FS.Free;
  end;
end;

end.
