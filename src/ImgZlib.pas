unit ImgZlib;

(*
  FMXPaint - tiny zlib / deflate wrapper used by the PNG, PSD and ICO codecs.

  ZCompress/ZDecompress use the zlib container (RFC 1950: 2-byte header,
  deflate data, Adler-32). DeflateRaw/InflateRaw use bare deflate data
  (RFC 1951) without header or checksum.

  Free Pascal: paszlib's zstream unit. Delphi: System.ZLib.
  Corrupt or truncated input raises EImgFormat.

  ExpectedSize >= 0: exactly that many bytes must come out (more output is
  ignored, less raises EImgFormat). ExpectedSize < 0: everything is
  returned, up to MaxInflateSize bytes.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, ImgGif;

const
  MaxInflateSize = 1024 * 1024 * 1024;

(* Level 0..9 (0 = store, 9 = best); out-of-range values mean the default *)
function ZCompress(const Data: TBytes; Level: Integer = 6): TBytes;
function ZDecompress(const Data: TBytes; ExpectedSize: Integer = -1): TBytes;
function DeflateRaw(const Data: TBytes; Level: Integer = 6): TBytes;
function InflateRaw(const Data: TBytes; ExpectedSize: Integer = -1): TBytes;
(* Variants working on a part of a buffer, avoiding a copy *)
function ZCompressBuf(const Data: TBytes; Ofs, Count: Integer; Level: Integer; Raw: Boolean): TBytes;
function ZDecompressBuf(const Data: TBytes; Ofs, Count: Integer; ExpectedSize: Integer;
  Raw: Boolean): TBytes;

implementation

uses
{$IFDEF FPC}
  zstream;
{$ELSE}
  System.ZLib;
{$ENDIF}

type
  (* read-only stream over a part of a byte array (no copy) *)
  TBufStream = class(TStream)
  private
    FData: PByte;
    FSize, FPos: Int64;
  protected
    function GetSize: Int64; override;
  public
    constructor Create(P: PByte; ASize: Integer);
    function Read(var Buffer; Count: Longint): Longint; override;
    function Write(const Buffer; Count: Longint): Longint; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
  end;

constructor TBufStream.Create(P: PByte; ASize: Integer);
begin
  inherited Create;
  FData := P;
  FSize := ASize;
  FPos := 0;
end;

function TBufStream.GetSize: Int64;
begin
  Result := FSize;
end;

function TBufStream.Read(var Buffer; Count: Longint): Longint;
var
  N: Int64;
  P: PByte;
begin
  N := FSize - FPos;
  if N > Count then N := Count;
  if N <= 0 then Exit(0);
  P := FData;
  Inc(P, FPos);
  Move(P^, Buffer, N);
  Inc(FPos, N);
  Result := N;
end;

function TBufStream.Write(const Buffer; Count: Longint): Longint;
begin
  Result := 0;
end;

function TBufStream.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  case Origin of
    soBeginning: FPos := Offset;
    soCurrent: FPos := FPos + Offset;
    soEnd: FPos := FSize + Offset;
  end;
  if FPos < 0 then FPos := 0;
  if FPos > FSize then FPos := FSize;
  Result := FPos;
end;

function ZCompressBuf(const Data: TBytes; Ofs, Count: Integer; Level: Integer; Raw: Boolean): TBytes;
var
  Dest: TMemoryStream;
  Z: TStream;
{$IFDEF FPC}
  CL: TCompressionLevel;
{$ELSE}
  CL: TZCompressionLevel;
  WB: Integer;
{$ENDIF}
begin
  if (Ofs < 0) or (Count < 0) or (Int64(Ofs) + Count > Length(Data)) then
    raise EImgFormat.Create('ZCompress: range out of bounds');
{$IFDEF FPC}
  case Level of
    0: CL := clnone;
    1..3: CL := clfastest;
    7..9: CL := clmax;
  else
    CL := cldefault;
  end;
{$ELSE}
  case Level of
    0: CL := zcNone;
    1..3: CL := zcFastest;
    7..9: CL := zcMax;
  else
    CL := zcDefault;
  end;
  if Raw then WB := -15 else WB := 15;
{$ENDIF}
  Dest := TMemoryStream.Create;
  try
{$IFDEF FPC}
    Z := TCompressionStream.Create(CL, Dest, Raw);
{$ELSE}
    Z := TZCompressionStream.Create(Dest, CL, WB);
{$ENDIF}
    try
      if Count > 0 then Z.WriteBuffer(Data[Ofs], Count);
    finally
      Z.Free; (* flushes *)
    end;
    Result := nil;
    SetLength(Result, Dest.Size);
    if Dest.Size > 0 then Move(Dest.Memory^, Result[0], Dest.Size);
  finally
    Dest.Free;
  end;
end;

function ZDecompressBuf(const Data: TBytes; Ofs, Count: Integer; ExpectedSize: Integer;
  Raw: Boolean): TBytes;
const
  Chunk = 256 * 1024;
var
  Src: TBufStream;
  Z: TStream;
  N, Got, Cap: Integer;
begin
  if (Ofs < 0) or (Count < 0) or (Int64(Ofs) + Count > Length(Data)) then
    raise EImgFormat.Create('Compressed data out of bounds');
  if Count = 0 then
    raise EImgFormat.Create('Compressed data missing');
  Result := nil;
  Src := TBufStream.Create(@Data[Ofs], Count);
  try
    try
{$IFDEF FPC}
      Z := TDecompressionStream.Create(Src, Raw);
{$ELSE}
      if Raw then
        Z := TZDecompressionStream.Create(Src, -15)
      else
        Z := TZDecompressionStream.Create(Src, 15);
{$ENDIF}
      try
        if ExpectedSize >= 0 then
        begin
          SetLength(Result, ExpectedSize);
          Got := 0;
          while Got < ExpectedSize do
          begin
            N := ExpectedSize - Got;
            if N > Chunk then N := Chunk;
            N := Z.Read(Result[Got], N);
            if N <= 0 then Break;
            Inc(Got, N);
          end;
          if Got < ExpectedSize then
            raise EImgFormat.Create('Compressed data is truncated or corrupt');
        end
        else
        begin
          Cap := 0;
          Got := 0;
          repeat
            if Got + Chunk > Cap then
            begin
              if Cap >= MaxInflateSize then
                raise EImgFormat.Create('Decompressed data too large');
              Cap := Cap * 2 + Chunk;
              if Cap > MaxInflateSize then Cap := MaxInflateSize;
              SetLength(Result, Cap);
            end;
            N := Cap - Got;
            if N > Chunk then N := Chunk;
            N := Z.Read(Result[Got], N);
            if N > 0 then Inc(Got, N);
          until N <= 0;
          SetLength(Result, Got);
        end;
      finally
        Z.Free;
      end;
    except
      on E: EImgFormat do raise;
      on E: EOutOfMemory do raise EImgFormat.Create('Decompressed data too large');
      on E: Exception do raise EImgFormat.Create('Corrupt compressed data: ' + E.Message);
    end;
  finally
    Src.Free;
  end;
end;

function ZCompress(const Data: TBytes; Level: Integer): TBytes;
begin
  Result := ZCompressBuf(Data, 0, Length(Data), Level, False);
end;

function ZDecompress(const Data: TBytes; ExpectedSize: Integer): TBytes;
begin
  Result := ZDecompressBuf(Data, 0, Length(Data), ExpectedSize, False);
end;

function DeflateRaw(const Data: TBytes; Level: Integer): TBytes;
begin
  Result := ZCompressBuf(Data, 0, Length(Data), Level, True);
end;

function InflateRaw(const Data: TBytes; ExpectedSize: Integer): TBytes;
begin
  Result := ZDecompressBuf(Data, 0, Length(Data), ExpectedSize, True);
end;

end.
