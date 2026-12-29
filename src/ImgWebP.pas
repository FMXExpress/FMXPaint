unit ImgWebP;

(*
  FMXPaint - WebP file format (.webp).

  Written from the public WebP container specification (RIFF), RFC 9649.
  Pure Object Pascal; no libwebp, no zlib (WebP does not use deflate).

  Reading
  - Simple files: 'VP8 ' (lossy) or 'VP8L' (lossless) chunk.
  - Extended files: 'VP8X' with optional 'ALPH' (raw or lossless
    compressed alpha, with the horizontal / vertical / gradient filters)
    for lossy images; 'ICCP', 'EXIF', 'XMP ' and unknown chunks are
    skipped.
  - Animations ('ANIM' + 'ANMF'): frames are composited on the canvas
    (frame offsets, alpha blending or overwrite, dispose to background)
    and each displayed canvas becomes one object 'Frame N [120ms]';
    only the first is visible (as ImgFile does for GIF).

  Writing
  - Still image: lossless VP8L by default; SaveWebP(..., Lossless=False)
    writes VP8 lossy (+ a lossless 'ALPH' chunk when there is
    transparency).
  - When the document has more than one object whose name ends in
    '[NNms]', every object is written as a frame of an animation (frames
    are the objects; objects without a suffix get 100 ms).

  Registered with ImgFile as '.webp' from the initialization section.
  Corrupt input raises EImgFormat.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgFile, ImgWebPLossless, ImgWebPLossy;

type
  TWebPFrame = record
    Raster: TRaster;     (* full canvas after compositing *)
    DurationMs: Integer;
  end;
  TWebPFrameArray = array of TWebPFrame;

function IsWebP(const Header: TBytes): Boolean;
function LoadWebP(S: TStream): TImgDocument;
(* lossless; the signature ImgFile.RegisterImageFormat expects *)
procedure SaveWebPLossless(Doc: TImgDocument; S: TStream);
(* Quality 0..100 is used for lossy only *)
procedure SaveWebP(Doc: TImgDocument; S: TStream; Lossless: Boolean; Quality: Integer);

(* Lower level helpers *)
function ReadWebPFrames(S: TStream; out CanvasW, CanvasH: Integer): TWebPFrameArray;
function ReadWebPRaster(S: TStream): TRaster;  (* first frame *)
procedure WriteWebPRaster(R: TRaster; S: TStream; Lossless: Boolean; Quality: Integer);
(* 'Frame 3 [120ms]' -> 120; False if the name has no such suffix *)
function FrameDurationFromName(const Name: string; out Ms: Integer): Boolean;

implementation

const
  MaxCanvasPixels = 400 * 1000 * 1000;

procedure Fail(const Msg: string);
begin
  raise EImgFormat.Create('WebP: ' + Msg);
end;

function U16At(const D: TBytes; P: Integer): Integer; inline;
begin
  Result := D[P] or (Integer(D[P + 1]) shl 8);
end;

function U24At(const D: TBytes; P: Integer): Integer; inline;
begin
  Result := D[P] or (Integer(D[P + 1]) shl 8) or (Integer(D[P + 2]) shl 16);
end;

function U32At(const D: TBytes; P: Integer): Cardinal; inline;
begin
  Result := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or
    (Cardinal(D[P + 3]) shl 24);
end;

function FourCC(const D: TBytes; P: Integer): string;
begin
  Result := Char(D[P]) + Char(D[P + 1]) + Char(D[P + 2]) + Char(D[P + 3]);
end;

function IsWebP(const Header: TBytes): Boolean;
begin
  Result := (Length(Header) >= 12) and (FourCC(Header, 0) = 'RIFF') and
    (FourCC(Header, 8) = 'WEBP');
end;

function FrameDurationFromName(const Name: string; out Ms: Integer): Boolean;
var
  S: string;
  P, I: Integer;
begin
  Result := False;
  Ms := 0;
  S := TrimRight(Name);
  if (Length(S) < 5) or (S[Length(S)] <> ']') then Exit;
  P := Length(S);
  while (P > 0) and (S[P] <> '[') do Dec(P);
  if P = 0 then Exit;
  S := LowerCase(Copy(S, P + 1, Length(S) - P - 1));
  if (Length(S) < 3) or (Copy(S, Length(S) - 1, 2) <> 'ms') then Exit;
  S := Trim(Copy(S, 1, Length(S) - 2));
  if S = '' then Exit;
  for I := 1 to Length(S) do
    if (S[I] < '0') or (S[I] > '9') then Exit;
  if Length(S) > 8 then Exit;
  Ms := StrToInt(S);
  Result := True;
end;

(* ====================================================================== *)
(* reading                                                                *)
(* ====================================================================== *)

type
  TChunk = record
    Id: string;
    Ofs, Size: Integer; (* payload *)
  end;
  TChunkArray = array of TChunk;

(* Lists the chunks in Data[Ofs, Ofs+Len) *)
function ListChunks(const Data: TBytes; Ofs, Len: Integer): TChunkArray;
var
  P, Lim, N: Integer;
  Sz: Cardinal;
begin
  Result := nil;
  N := 0;
  P := Ofs;
  Lim := Ofs + Len;
  while P + 8 <= Lim do
  begin
    Sz := U32At(Data, P + 4);
    if Sz > Cardinal(Lim - P - 8) then Fail('truncated chunk ' + FourCC(Data, P));
    SetLength(Result, N + 1);
    Result[N].Id := FourCC(Data, P);
    Result[N].Ofs := P + 8;
    Result[N].Size := Sz;
    Inc(N);
    P := P + 8 + Integer(Sz) + Integer(Sz and 1);
  end;
end;

procedure DecodeAlpha(const Data: TBytes; Ofs, Len: Integer; R: TRaster);
var
  Hdr, Comp, Filt, W, H, X, Y, I, Pred, A, B, C: Integer;
  Alpha: TBytes;
  Argb: TWebPArgbArray;
  Row: PPixelArray;
begin
  if Len < 1 then Fail('empty alpha chunk');
  W := R.Width;
  H := R.Height;
  Hdr := Data[Ofs];
  Comp := Hdr and 3;
  Filt := (Hdr shr 2) and 3;
  SetLength(Alpha, W * H);
  case Comp of
    0:
      begin
        if Len - 1 < W * H then Fail('truncated alpha data');
        Move(Data[Ofs + 1], Alpha[0], W * H);
      end;
    1:
      begin
        VP8LDecodeStream(Data, Ofs + 1, Len - 1, W, H, Argb);
        for I := 0 to W * H - 1 do
          Alpha[I] := (Argb[I] shr 8) and $FF;
        Argb := nil;
      end;
  else
    Fail('unknown alpha compression');
  end;
  if Filt <> 0 then
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        I := Y * W + X;
        if (X = 0) and (Y = 0) then Pred := 0
        else if Y = 0 then Pred := Alpha[I - 1]
        else if X = 0 then Pred := Alpha[I - W]
        else
          case Filt of
            1: Pred := Alpha[I - 1];
            2: Pred := Alpha[I - W];
          else
            A := Alpha[I - 1];
            B := Alpha[I - W];
            C := Alpha[I - W - 1];
            Pred := A + B - C;
            if Pred < 0 then Pred := 0 else if Pred > 255 then Pred := 255;
          end;
        Alpha[I] := (Alpha[I] + Pred) and $FF;
      end;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
      Row[X].A := Alpha[Y * W + X];
  end;
end;

function ArgbToRaster(const Argb: TWebPArgbArray; W, H: Integer): TRaster;
var
  I: Integer;
  C: Cardinal;
  P: PPixel;
begin
  Result := TRaster.Create(W, H);
  for I := 0 to W * H - 1 do
  begin
    C := Argb[I];
    P := Result.PixelPtr(I mod W, I div W);
    P^.B := C and $FF;
    P^.G := (C shr 8) and $FF;
    P^.R := (C shr 16) and $FF;
    P^.A := C shr 24;
  end;
end;

(* Decodes one image from a list of chunks (ALPH + VP8, or VP8L). *)
function DecodeImageChunks(const Data: TBytes; const Ch: TChunkArray; First: Integer): TRaster;
var
  I, AlphIdx, W, H: Integer;
  Argb: TWebPArgbArray;
begin
  Result := nil;
  AlphIdx := -1;
  for I := First to High(Ch) do
  begin
    if Ch[I].Id = 'ALPH' then
    begin
      if AlphIdx < 0 then AlphIdx := I;
    end
    else if Ch[I].Id = 'VP8L' then
    begin
      VP8LDecode(Data, Ch[I].Ofs, Ch[I].Size, W, H, Argb);
      Exit(ArgbToRaster(Argb, W, H));
    end
    else if Ch[I].Id = 'VP8 ' then
    begin
      Result := VP8Decode(Data, Ch[I].Ofs, Ch[I].Size);
      try
        if AlphIdx >= 0 then DecodeAlpha(Data, Ch[AlphIdx].Ofs, Ch[AlphIdx].Size, Result);
      except
        Result.Free;
        raise;
      end;
      Exit;
    end
    else if (Ch[I].Id = 'ANMF') or (Ch[I].Id = 'ANIM') then
      Break;
  end;
  Fail('no image data');
end;

(* src over dst, straight alpha, per the container specification *)
procedure BlendOver(var D: TPixel; const S: TPixel);
var
  SA, DA, BA: Integer;
begin
  SA := S.A;
  if SA = 255 then
  begin
    D := S;
    Exit;
  end;
  if SA = 0 then Exit;
  DA := (D.A * (255 - SA) + 127) div 255;
  BA := SA + DA;
  if BA = 0 then
  begin
    D := clTransparentPx;
    Exit;
  end;
  D.R := (S.R * SA + D.R * DA + BA div 2) div BA;
  D.G := (S.G * SA + D.G * DA + BA div 2) div BA;
  D.B := (S.B * SA + D.B * DA + BA div 2) div BA;
  D.A := BA;
end;

function ReadFramesFromBytes(const Data: TBytes; out CanvasW, CanvasH: Integer): TWebPFrameArray;
var
  Top, Sub: TChunkArray;
  RiffLen, I, J, N, Flags, FX, FY, FW, FH, Dur, FFlags, X, Y: Integer;
  Canvas, Img: TRaster;
  PrevDispose: Boolean;
  PrevX, PrevY, PrevW, PrevH: Integer;
  HasAnim: Boolean;
begin
  Result := nil;
  if (Length(Data) < 12) or (FourCC(Data, 0) <> 'RIFF') or (FourCC(Data, 8) <> 'WEBP') then
    Fail('not a WebP file');
  RiffLen := Integer(Min(Int64(U32At(Data, 4)) + 8, Int64(Length(Data))));
  if RiffLen < 12 then Fail('bad RIFF size');
  Top := ListChunks(Data, 12, RiffLen - 12);
  if Length(Top) = 0 then Fail('no chunks');
  CanvasW := 0;
  CanvasH := 0;
  HasAnim := False;
  if Top[0].Id = 'VP8X' then
  begin
    if Top[0].Size < 10 then Fail('bad VP8X chunk');
    Flags := Data[Top[0].Ofs];
    CanvasW := U24At(Data, Top[0].Ofs + 4) + 1;
    CanvasH := U24At(Data, Top[0].Ofs + 7) + 1;
    if Int64(CanvasW) * CanvasH > MaxCanvasPixels then Fail('canvas too large');
    HasAnim := (Flags and $02) <> 0;
  end
  else if (Top[0].Id <> 'VP8 ') and (Top[0].Id <> 'VP8L') then
    Fail('unknown first chunk');

  if not HasAnim then
  begin
    Img := DecodeImageChunks(Data, Top, 0);
    if (CanvasW > 0) and ((Img.Width <> CanvasW) or (Img.Height <> CanvasH)) then
    begin
      Img.Free;
      Fail('image size does not match the canvas');
    end;
    SetLength(Result, 1);
    Result[0].Raster := Img;
    Result[0].DurationMs := 0;
    CanvasW := Img.Width;
    CanvasH := Img.Height;
    Exit;
  end;

  (* animation *)
  Canvas := TRaster.Create(CanvasW, CanvasH, clTransparentPx);
  N := 0;
  try
    try
      PrevDispose := False;
      PrevX := 0; PrevY := 0; PrevW := 0; PrevH := 0;
      for I := 1 to High(Top) do
      begin
        if Top[I].Id <> 'ANMF' then Continue;
        if Top[I].Size < 16 then Fail('bad ANMF chunk');
        J := Top[I].Ofs;
        FX := U24At(Data, J) * 2;
        FY := U24At(Data, J + 3) * 2;
        FW := U24At(Data, J + 6) + 1;
        FH := U24At(Data, J + 9) + 1;
        Dur := U24At(Data, J + 12);
        FFlags := Data[J + 15];
        if (Int64(FX) + FW > CanvasW) or (Int64(FY) + FH > CanvasH) then
          Fail('frame outside the canvas');
        Sub := ListChunks(Data, J + 16, Top[I].Size - 16);
        Img := DecodeImageChunks(Data, Sub, 0);
        try
          if (Img.Width <> FW) or (Img.Height <> FH) then Fail('frame size mismatch');
          if PrevDispose then
            for Y := PrevY to PrevY + PrevH - 1 do
              for X := PrevX to PrevX + PrevW - 1 do
                Canvas.PixelPtr(X, Y)^ := clTransparentPx;
          for Y := 0 to FH - 1 do
            for X := 0 to FW - 1 do
              if (FFlags and $02) <> 0 then
                Canvas.PixelPtr(FX + X, FY + Y)^ := Img.PixelPtr(X, Y)^
              else
                BlendOver(Canvas.PixelPtr(FX + X, FY + Y)^, Img.PixelPtr(X, Y)^);
        finally
          Img.Free;
        end;
        SetLength(Result, N + 1);
        Result[N].Raster := Canvas.Clone;
        Result[N].DurationMs := Dur;
        Inc(N);
        PrevDispose := (FFlags and $01) <> 0;
        PrevX := FX; PrevY := FY; PrevW := FW; PrevH := FH;
      end;
      if N = 0 then Fail('animation without frames');
    except
      for I := 0 to N - 1 do Result[I].Raster.Free;
      Result := nil;
      raise;
    end;
  finally
    Canvas.Free;
  end;
end;

procedure ReadAll(S: TStream; out Data: TBytes);
var
  N: Int64;
begin
  N := S.Size - S.Position;
  if N < 0 then N := 0;
  if N > MaxInt - 16 then Fail('file too large');
  SetLength(Data, N);
  if N > 0 then S.ReadBuffer(Data[0], N);
end;

function ReadWebPFrames(S: TStream; out CanvasW, CanvasH: Integer): TWebPFrameArray;
var
  Data: TBytes;
begin
  ReadAll(S, Data);
  try
    Result := ReadFramesFromBytes(Data, CanvasW, CanvasH);
  except
    on E: EImgFormat do raise;
    on E: ERangeError do raise EImgFormat.Create('WebP: corrupt data (' + E.Message + ')');
    on E: EIntError do raise EImgFormat.Create('WebP: corrupt data (' + E.Message + ')');
    on E: EOutOfMemory do raise EImgFormat.Create('WebP: image too large for memory');
  end;
end;

function ReadWebPRaster(S: TStream): TRaster;
var
  F: TWebPFrameArray;
  W, H, I: Integer;
begin
  F := ReadWebPFrames(S, W, H);
  Result := F[0].Raster;
  for I := 1 to High(F) do F[I].Raster.Free;
end;

function LoadWebP(S: TStream): TImgDocument;
var
  F: TWebPFrameArray;
  W, H, I: Integer;
  Obj: TImgObject;
begin
  F := ReadWebPFrames(S, W, H);
  Result := nil;
  try
    Result := TImgDocument.Create(W, H, clTransparentPx);
    Result[0].Raster.Assign(F[0].Raster);
    if Length(F) > 1 then
    begin
      Result[0].Name := 'Frame 1 [' + IntToStr(F[0].DurationMs) + 'ms]';
      for I := 1 to High(F) do
      begin
        Obj := TImgObject.Create('Frame ' + IntToStr(I + 1) + ' [' + IntToStr(F[I].DurationMs) + 'ms]', 0, 0);
        Obj.Raster.Assign(F[I].Raster);
        Obj.Visible := False;
        Result.ActiveIndex := Result.Count - 1;
        Result.AddObject(Obj);
      end;
    end;
    Result.ActiveIndex := 0;
    Result.Modified := False;
  except
    Result.Free;
    for I := 0 to High(F) do F[I].Raster.Free;
    raise;
  end;
  for I := 0 to High(F) do F[I].Raster.Free;
end;

(* ====================================================================== *)
(* writing                                                                *)
(* ====================================================================== *)

procedure PutU8(M: TStream; V: Integer);
var
  B: Byte;
begin
  B := V and $FF;
  M.WriteBuffer(B, 1);
end;

procedure PutU16(M: TStream; V: Integer);
begin
  PutU8(M, V);
  PutU8(M, V shr 8);
end;

procedure PutU24(M: TStream; V: Integer);
begin
  PutU8(M, V);
  PutU8(M, V shr 8);
  PutU8(M, V shr 16);
end;

procedure PutU32(M: TStream; V: Cardinal);
begin
  PutU8(M, V and $FF);
  PutU8(M, (V shr 8) and $FF);
  PutU8(M, (V shr 16) and $FF);
  PutU8(M, (V shr 24) and $FF);
end;

procedure PutId(M: TStream; const Id: string);
var
  I: Integer;
begin
  for I := 1 to 4 do PutU8(M, Ord(Id[I]));
end;

procedure PutChunk(M: TStream; const Id: string; const Payload: TBytes);
begin
  PutId(M, Id);
  PutU32(M, Length(Payload));
  if Length(Payload) > 0 then M.WriteBuffer(Payload[0], Length(Payload));
  if Odd(Length(Payload)) then PutU8(M, 0);
end;

function RasterToArgb(R: TRaster): TWebPArgbArray;
var
  I: Integer;
  P: TPixel;
begin
  Result := nil;
  SetLength(Result, R.Width * R.Height);
  for I := 0 to High(Result) do
  begin
    P := R.Data[I];
    Result[I] := (Cardinal(P.A) shl 24) or (Cardinal(P.R) shl 16) or (Cardinal(P.G) shl 8) or P.B;
  end;
end;

function HasTransparency(R: TRaster): Boolean;
var
  I: Integer;
begin
  for I := 0 to R.Width * R.Height - 1 do
    if R.Data[I].A <> 255 then Exit(True);
  Result := False;
end;

(* 'ALPH' payload: lossless compressed, no filtering *)
function EncodeAlpha(R: TRaster): TBytes;
var
  A: TWebPArgbArray;
  I: Integer;
  Body: TBytes;
begin
  Result := nil;
  SetLength(A, R.Width * R.Height);
  for I := 0 to High(A) do
    A[I] := $FF000000 or (Cardinal(R.Data[I].A) shl 8);
  Body := VP8LEncodeStream(A, R.Width, R.Height);
  SetLength(Result, Length(Body) + 1);
  Result[0] := 1; (* compression 1, filter 0, no preprocessing *)
  Move(Body[0], Result[1], Length(Body));
end;

(* Chunks for one image: VP8L, or [ALPH] + VP8. HasAlpha reports transparency. *)
procedure ImageChunks(R: TRaster; Lossless: Boolean; Quality: Integer; M: TStream;
  out HasAlpha: Boolean);
begin
  HasAlpha := HasTransparency(R);
  if Lossless then
    PutChunk(M, 'VP8L', VP8LEncode(RasterToArgb(R), R.Width, R.Height))
  else
  begin
    if HasAlpha then PutChunk(M, 'ALPH', EncodeAlpha(R));
    PutChunk(M, 'VP8 ', VP8Encode(R, Quality));
  end;
end;

procedure WriteRiff(S: TStream; Body: TMemoryStream);
begin
  PutId(S, 'RIFF');
  PutU32(S, Body.Size + 4);
  PutId(S, 'WEBP');
  Body.Position := 0;
  S.CopyFrom(Body, Body.Size);
end;

procedure WriteWebPRaster(R: TRaster; S: TStream; Lossless: Boolean; Quality: Integer);
var
  Body, Img: TMemoryStream;
  HasAlpha: Boolean;
begin
  if (R.Width < 1) or (R.Height < 1) or (R.Width > 16383) or (R.Height > 16383) then
    Fail('image size not supported (1..16383 pixels per side)');
  Body := TMemoryStream.Create;
  Img := TMemoryStream.Create;
  try
    ImageChunks(R, Lossless, Quality, Img, HasAlpha);
    if (not Lossless) and HasAlpha then
    begin
      PutId(Body, 'VP8X');
      PutU32(Body, 10);
      PutU8(Body, $10); (* alpha *)
      PutU24(Body, 0);
      PutU24(Body, R.Width - 1);
      PutU24(Body, R.Height - 1);
    end;
    Img.Position := 0;
    Body.CopyFrom(Img, Img.Size);
    WriteRiff(S, Body);
  finally
    Img.Free;
    Body.Free;
  end;
end;

(* the object as a full canvas frame (exact pixels, no blending) *)
function ObjectCanvas(Doc: TImgDocument; Obj: TImgObject): TRaster;
begin
  Result := TRaster.Create(Doc.Width, Doc.Height, clTransparentPx);
  Result.CopyRect(Obj.Raster, Obj.Raster.BoundsRect, Obj.Left, Obj.Top);
end;

procedure SaveAnimation(Doc: TImgDocument; S: TStream; Lossless: Boolean; Quality: Integer);
var
  Body, Frames, Img: TMemoryStream;
  I, Ms: Integer;
  R: TRaster;
  HasAlpha, AnyAlpha: Boolean;
begin
  if (Doc.Width > 16383) or (Doc.Height > 16383) then
    Fail('image size not supported (1..16383 pixels per side)');
  Body := TMemoryStream.Create;
  Frames := TMemoryStream.Create;
  Img := TMemoryStream.Create;
  try
    AnyAlpha := False;
    for I := 0 to Doc.Count - 1 do
    begin
      if not FrameDurationFromName(Doc[I].Name, Ms) then Ms := 100;
      R := ObjectCanvas(Doc, Doc[I]);
      try
        Img.Clear;
        ImageChunks(R, Lossless, Quality, Img, HasAlpha);
      finally
        R.Free;
      end;
      AnyAlpha := AnyAlpha or HasAlpha;
      PutId(Frames, 'ANMF');
      PutU32(Frames, 16 + Img.Size);
      PutU24(Frames, 0);
      PutU24(Frames, 0);
      PutU24(Frames, Doc.Width - 1);
      PutU24(Frames, Doc.Height - 1);
      PutU24(Frames, Min(Ms, $FFFFFF));
      PutU8(Frames, $02); (* do not blend, do not dispose *)
      Img.Position := 0;
      Frames.CopyFrom(Img, Img.Size);
    end;
    PutId(Body, 'VP8X');
    PutU32(Body, 10);
    if AnyAlpha then PutU8(Body, $12) else PutU8(Body, $02);
    PutU24(Body, 0);
    PutU24(Body, Doc.Width - 1);
    PutU24(Body, Doc.Height - 1);
    PutId(Body, 'ANIM');
    PutU32(Body, 6);
    PutU32(Body, 0); (* background: transparent *)
    PutU16(Body, 0); (* loop forever *)
    Frames.Position := 0;
    Body.CopyFrom(Frames, Frames.Size);
    WriteRiff(S, Body);
  finally
    Img.Free;
    Frames.Free;
    Body.Free;
  end;
end;

function IsAnimationDoc(Doc: TImgDocument): Boolean;
var
  I, N, Ms: Integer;
begin
  N := 0;
  for I := 0 to Doc.Count - 1 do
    if FrameDurationFromName(Doc[I].Name, Ms) then Inc(N);
  Result := N > 1;
end;

procedure SaveWebP(Doc: TImgDocument; S: TStream; Lossless: Boolean; Quality: Integer);
var
  R: TRaster;
begin
  if IsAnimationDoc(Doc) then
  begin
    SaveAnimation(Doc, S, Lossless, Quality);
    Exit;
  end;
  R := TRaster.Create(0, 0);
  try
    if (Doc.Count = 1) and (Doc[0].Left = 0) and (Doc[0].Top = 0) and
      (Doc[0].Raster.Width = Doc.Width) and (Doc[0].Raster.Height = Doc.Height) and
      (Doc[0].Opacity = 255) and Doc[0].Visible and (Doc[0].BlendMode = bmNormal) then
      R.Assign(Doc[0].Raster) (* exact, keeps colour of transparent pixels *)
    else
      Doc.Composite(R, False);
    WriteWebPRaster(R, S, Lossless, Quality);
  finally
    R.Free;
  end;
end;

procedure SaveWebPLossless(Doc: TImgDocument; S: TStream);
begin
  SaveWebP(Doc, S, True, 100);
end;

initialization
  RegisterImageFormat('.webp', 'WebP', LoadWebP, SaveWebPLossless, IsWebP);
end.
