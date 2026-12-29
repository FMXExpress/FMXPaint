unit ImgIccIO;

(*
  FMXPaint - ICC profiles in image files.

  Reading (IccExtract): works on the file's bytes, whichever decoder read
  the pixels.
    PNG   iCCP; else sRGB chunk (= sRGB); else cHRM / gAMA (a profile is
          built; gAMA 1/2.2 alone counts as sRGB).
    JPEG  APP2 'ICC_PROFILE' segments (joined by sequence number).
    TIFF  tag 34675 in the first IFD.
    WebP  ICCP chunk (extended format).
    PSD   image resource 1039.
    AVIF / HEIF  colr 'prof'/'rICC' of the primary item; else colr nclx
          (profile built from the CICP primaries and transfer).
    GIF   'ICCRGBG1' application extension.

  Writing (IccEmbed): post-processes an encoded file.
    PNG   iCCP after IHDR (old iCCP/sRGB/gAMA/cHRM removed).
    JPEG  APP2 segments after SOI and any leading APP0/APP1.
    TIFF  a copy of IFD0 with tag 34675 is appended and the header points
          to it (the rest of the file is untouched).
    WebP  ICCP chunk; a simple VP8/VP8L file becomes VP8X.
    PSD   image resource 1039 replaced/added.
    AVIF  through ImgAvif.AvifSaveIccProfile (colr 'prof' property).

  ImgFile hooks: after any load the document gets the file's profile
  (Doc.IccProfile; an sRGB-equivalent profile is dropped). On save the
  document profile is embedded when the format can carry one; sRGB is not
  embedded unless IccEmbedSRGB is set. A TIFF CMYK page is re-converted
  from its raw CMYK samples with its CMYK profile, or ImgCmyk's built-in
  generic CMYK profile when it has none (perceptual, BPC), into sRGB.
  CMYK JPEGs are handled by ImgJpegCmyk (the app calls it before the OS
  decoder).

  Thread safety: the hooks use no shared state except ImgAvif's
  AvifSaveIccProfile around an AVIF save.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgZlib, ImgHeif, ImgIcc;

var
  (* embed a profile even when the document is sRGB (built-in sRGB bytes) *)
  IccEmbedSRGB: Boolean = False;
  (* what the last load found, for the UI: '' none, else e.g. 'PNG iCCP' *)
  IccLastSource: string;

(* Ext like '.png' ('' = detect from the bytes). False if there is none or
   only an sRGB marker (then Source says so). *)
function IccExtract(const Data: TBytes; const Ext: string; out Icc: TBytes; out Source: string): Boolean;
function IccExtractPng(const Data: TBytes; out Icc: TBytes; out Source: string): Boolean;
function IccExtractJpeg(const Data: TBytes; out Icc: TBytes): Boolean;
function IccExtractTiff(const Data: TBytes; out Icc: TBytes): Boolean;
function IccExtractWebP(const Data: TBytes; out Icc: TBytes): Boolean;
function IccExtractPsd(const Data: TBytes; out Icc: TBytes): Boolean;
function IccExtractHeif(const Data: TBytes; out Icc: TBytes; out Source: string): Boolean;
function IccExtractGif(const Data: TBytes; out Icc: TBytes): Boolean;

(* returns the file with Icc embedded; False (Data unchanged) if the format
   cannot carry one or the bytes are not that format *)
function IccEmbed(const Data: TBytes; const Ext: string; const Icc: TBytes; out Res: TBytes): Boolean;
function IccEmbedPng(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
function IccEmbedJpeg(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
function IccEmbedTiff(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
function IccEmbedWebP(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
function IccEmbedPsd(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
function IccFormatCanEmbed(const Ext: string): Boolean;   (* incl. .avif and .jpg *)

(* the profile a document should be saved with: '' when nothing is to be
   embedded (sRGB and IccEmbedSRGB off) *)
function IccProfileToEmbed(Doc: TImgDocument): TBytes;

(* sets Doc.IccProfile from a file's bytes (sRGB-equivalent profiles are
   dropped); converts captured TIFF CMYK. Used by the ImgFile hook and by
   the app for files FMX decodes (JPEG). *)
procedure IccAttachFromFile(Doc: TImgDocument; const Data: TBytes; const Ext: string);

(* file versions, for files the app encodes or decodes itself (FMX JPEG,
   options-driven WebP): IccAttachFromFileName reads the file's profile into
   Doc; IccEmbedInFile rewrites a saved file with Doc's profile (nothing
   happens when there is nothing to embed or the file already carries it). *)
procedure IccAttachFromFileName(Doc: TImgDocument; const FileName: string);
procedure IccEmbedInFile(Doc: TImgDocument; const FileName: string);

(* the hooks installed in ImgFile (exposed for tests) *)
procedure IccLoadedHook(Doc: TImgDocument; S: TStream; StartPos: Int64; const Ext: string);
function IccSaveHook(Doc: TImgDocument; S: TStream; const Ext: string): Boolean;

implementation

uses
  ImgTiff, ImgAvif, ImgCmyk;

(* ---------------------------------------------------------------------- *)

function BE32(const D: TBytes; P: Integer): Cardinal; inline;
begin
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

function BE16(const D: TBytes; P: Integer): Cardinal; inline;
begin
  Result := (Cardinal(D[P]) shl 8) or D[P + 1];
end;

function LE32(const D: TBytes; P: Integer): Cardinal; inline;
begin
  Result := D[P] or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or (Cardinal(D[P + 3]) shl 24);
end;

function LE16(const D: TBytes; P: Integer): Cardinal; inline;
begin
  Result := D[P] or (Cardinal(D[P + 1]) shl 8);
end;

function IsTag(const D: TBytes; P: Integer; const T: AnsiString): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (P < 0) or (P + Length(T) > Length(D)) then Exit;
  for I := 1 to Length(T) do
    if D[P + I - 1] <> Ord(T[I]) then Exit;
  Result := True;
end;

procedure Append(var B: TBytes; const Src: TBytes; Ofs, Count: Integer);
var
  N: Integer;
begin
  if Count <= 0 then Exit;
  N := Length(B);
  SetLength(B, N + Count);
  Move(Src[Ofs], B[N], Count);
end;

procedure AppendStr(var B: TBytes; const S: AnsiString);
var
  N, I: Integer;
begin
  N := Length(B);
  SetLength(B, N + Length(S));
  for I := 1 to Length(S) do B[N + I - 1] := Ord(S[I]);
end;

procedure AppendBE32(var B: TBytes; V: Cardinal);
var
  N: Integer;
begin
  N := Length(B);
  SetLength(B, N + 4);
  B[N] := V shr 24; B[N + 1] := (V shr 16) and $FF; B[N + 2] := (V shr 8) and $FF; B[N + 3] := V and $FF;
end;

procedure AppendLE32(var B: TBytes; V: Cardinal);
var
  N: Integer;
begin
  N := Length(B);
  SetLength(B, N + 4);
  B[N] := V and $FF; B[N + 1] := (V shr 8) and $FF; B[N + 2] := (V shr 16) and $FF; B[N + 3] := V shr 24;
end;

procedure AppendByte(var B: TBytes; V: Byte);
begin
  SetLength(B, Length(B) + 1);
  B[High(B)] := V;
end;

function ValidIcc(const B: TBytes): Boolean;
begin
  Result := IccIsValid(B) and (TIccProfile.FromBytes(B) <> nil);
end;

function CheckIcc(var Icc: TBytes): Boolean;
var
  P: TIccProfile;
begin
  P := TIccProfile.FromBytes(Icc);
  Result := P <> nil;
  P.Free;
  if not Result then Icc := nil;
end;

(* ---------------------------------------------------------------------- *)
(* PNG                                                                    *)
(* ---------------------------------------------------------------------- *)

var
  CrcTab: array[0..255] of Cardinal;
  CrcInit: Boolean = False;

function PngCrc(const D: TBytes; Ofs, Count: Integer): Cardinal;
var
  I, K: Integer;
  C: Cardinal;
begin
  if not CrcInit then
  begin
    for I := 0 to 255 do
    begin
      C := I;
      for K := 0 to 7 do
        if (C and 1) <> 0 then C := $EDB88320 xor (C shr 1) else C := C shr 1;
      CrcTab[I] := C;
    end;
    CrcInit := True;
  end;
  C := $FFFFFFFF;
  for I := Ofs to Ofs + Count - 1 do C := CrcTab[(C xor D[I]) and $FF] xor (C shr 8);
  Result := C xor $FFFFFFFF;
end;

function IsPng(const D: TBytes): Boolean;
begin
  Result := (Length(D) >= 8) and (D[0] = $89) and (D[1] = Ord('P')) and (D[2] = Ord('N')) and (D[3] = Ord('G'));
end;

function IccExtractPng(const Data: TBytes; out Icc: TBytes; out Source: string): Boolean;
var
  P, Len, I, NameEnd: Integer;
  HasSRGB, HasChrm, HasGama: Boolean;
  Chrm: array[0..7] of Double;
  Gama: Double;
  Z: TBytes;
begin
  Icc := nil;
  Source := '';
  Result := False;
  if not IsPng(Data) then Exit;
  HasSRGB := False; HasChrm := False; HasGama := False;
  Gama := 0;
  P := 8;
  while P + 12 <= Length(Data) do
  begin
    Len := Integer(BE32(Data, P));
    if (Len < 0) or (P + 12 + Len > Length(Data)) then Break;
    if IsTag(Data, P + 4, 'IDAT') or IsTag(Data, P + 4, 'IEND') then Break;
    if IsTag(Data, P + 4, 'iCCP') and (Len > 3) then
    begin
      NameEnd := -1;
      for I := 0 to Min(Len - 1, 80) do
        if Data[P + 8 + I] = 0 then
        begin
          NameEnd := I;
          Break;
        end;
      if (NameEnd > 0) and (NameEnd + 2 < Len) and (Data[P + 8 + NameEnd + 1] = 0) then
      begin
        try
          Z := Copy(Data, P + 8 + NameEnd + 2, Len - NameEnd - 2);
          Icc := ZDecompress(Z);
        except
          Icc := nil;
        end;
        if CheckIcc(Icc) then
        begin
          Source := 'PNG iCCP';
          Exit(True);
        end;
      end;
    end
    else if IsTag(Data, P + 4, 'sRGB') then
      HasSRGB := True
    else if IsTag(Data, P + 4, 'gAMA') and (Len = 4) then
    begin
      Gama := BE32(Data, P + 8) / 100000;
      HasGama := Gama > 0;
    end
    else if IsTag(Data, P + 4, 'cHRM') and (Len = 32) then
    begin
      for I := 0 to 7 do Chrm[I] := BE32(Data, P + 8 + 4 * I) / 100000;
      HasChrm := (Chrm[1] > 0) and (Chrm[3] > 0) and (Chrm[5] > 0) and (Chrm[7] > 0);
    end;
    P := P + 12 + Len;
  end;
  if HasSRGB then
  begin
    Source := 'PNG sRGB chunk';
    Exit;
  end;
  if (HasChrm or HasGama) and IccProfileFromChrmGama(HasChrm, Chrm, HasGama, Gama, Icc) then
  begin
    Source := 'PNG cHRM/gAMA';
    Result := True;
  end;
end;

procedure PngChunk(var B: TBytes; const T: AnsiString; const Payload: TBytes);
var
  S: Integer;
begin
  AppendBE32(B, Length(Payload));
  S := Length(B);
  AppendStr(B, T);
  Append(B, Payload, 0, Length(Payload));
  AppendBE32(B, PngCrc(B, S, Length(B) - S));
end;

function IccEmbedPng(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
var
  P, Len: Integer;
  Pay, Z: TBytes;
  Done: Boolean;
begin
  Res := nil;
  Result := False;
  if not IsPng(Data) or (Length(Icc) = 0) then Exit;
  Append(Res, Data, 0, 8);
  P := 8;
  Done := False;
  while P + 12 <= Length(Data) do
  begin
    Len := Integer(BE32(Data, P));
    if (Len < 0) or (P + 12 + Len > Length(Data)) then Exit;
    if IsTag(Data, P + 4, 'iCCP') or IsTag(Data, P + 4, 'sRGB') or IsTag(Data, P + 4, 'gAMA') or
      IsTag(Data, P + 4, 'cHRM') then
    begin
      P := P + 12 + Len;
      Continue;
    end;
    Append(Res, Data, P, 12 + Len);
    if not Done and IsTag(Data, P + 4, 'IHDR') then
    begin
      Pay := nil;
      AppendStr(Pay, 'ICC profile');
      AppendByte(Pay, 0);
      AppendByte(Pay, 0);
      Z := ZCompress(Icc, 9);
      Append(Pay, Z, 0, Length(Z));
      PngChunk(Res, 'iCCP', Pay);
      Done := True;
    end;
    P := P + 12 + Len;
  end;
  Result := Done;
  if not Result then Res := nil;
end;

(* ---------------------------------------------------------------------- *)
(* JPEG                                                                   *)
(* ---------------------------------------------------------------------- *)

function IsJpeg(const D: TBytes): Boolean;
begin
  Result := (Length(D) >= 4) and (D[0] = $FF) and (D[1] = $D8);
end;

function IccExtractJpeg(const Data: TBytes; out Icc: TBytes): Boolean;
var
  P, Len, Seq, Cnt, I, N: Integer;
  Parts: array[1..255] of TBytes;
  Total: Integer;
begin
  Icc := nil;
  Result := False;
  if not IsJpeg(Data) then Exit;
  Cnt := 0;
  for I := 1 to 255 do Parts[I] := nil;
  P := 2;
  while P + 4 <= Length(Data) do
  begin
    if Data[P] <> $FF then Break;
    if Data[P + 1] = $FF then begin Inc(P); Continue; end;
    if (Data[P + 1] = $DA) or (Data[P + 1] = $D9) then Break;
    if (Data[P + 1] >= $D0) and (Data[P + 1] <= $D7) then begin Inc(P, 2); Continue; end;
    Len := BE16(Data, P + 2);
    if (Len < 2) or (P + 2 + Len > Length(Data)) then Break;
    if (Data[P + 1] = $E2) and (Len >= 16) and IsTag(Data, P + 4, 'ICC_PROFILE') and (Data[P + 15] = 0) then
    begin
      Seq := Data[P + 16];
      N := Data[P + 17];
      if (Seq >= 1) and (N >= 1) then
      begin
        if N > Cnt then Cnt := N;
        Parts[Seq] := Copy(Data, P + 18, Len - 16);
      end;
    end;
    P := P + 2 + Len;
  end;
  if Cnt = 0 then Exit;
  Total := 0;
  for I := 1 to Cnt do
  begin
    if Parts[I] = nil then Exit; (* a missing part: unusable *)
    Inc(Total, Length(Parts[I]));
  end;
  SetLength(Icc, 0);
  for I := 1 to Cnt do Append(Icc, Parts[I], 0, Length(Parts[I]));
  Result := CheckIcc(Icc) and (Length(Icc) = Total);
end;

function IccEmbedJpeg(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
const
  MaxPart = 65519;
var
  P, Len, N, I, Ofs, PartLen: Integer;
begin
  Res := nil;
  Result := False;
  if not IsJpeg(Data) or (Length(Icc) = 0) then Exit;
  N := (Length(Icc) + MaxPart - 1) div MaxPart;
  if N > 255 then Exit;
  Append(Res, Data, 0, 2);
  P := 2;
  (* keep JFIF / Exif first *)
  while (P + 4 <= Length(Data)) and (Data[P] = $FF) and ((Data[P + 1] = $E0) or (Data[P + 1] = $E1)) do
  begin
    Len := BE16(Data, P + 2);
    if P + 2 + Len > Length(Data) then Exit;
    Append(Res, Data, P, 2 + Len);
    P := P + 2 + Len;
  end;
  Ofs := 0;
  for I := 1 to N do
  begin
    PartLen := Min(MaxPart, Length(Icc) - Ofs);
    AppendByte(Res, $FF);
    AppendByte(Res, $E2);
    AppendByte(Res, (PartLen + 16) shr 8);
    AppendByte(Res, (PartLen + 16) and $FF);
    AppendStr(Res, 'ICC_PROFILE');
    AppendByte(Res, 0);
    AppendByte(Res, I);
    AppendByte(Res, N);
    Append(Res, Icc, Ofs, PartLen);
    Inc(Ofs, PartLen);
  end;
  (* the rest, without any old ICC segments *)
  while P + 4 <= Length(Data) do
  begin
    if (Data[P] <> $FF) or (Data[P + 1] = $DA) then Break;
    Len := BE16(Data, P + 2);
    if P + 2 + Len > Length(Data) then Break;
    if not ((Data[P + 1] = $E2) and IsTag(Data, P + 4, 'ICC_PROFILE')) then Append(Res, Data, P, 2 + Len);
    P := P + 2 + Len;
  end;
  Append(Res, Data, P, Length(Data) - P);
  Result := True;
end;

(* ---------------------------------------------------------------------- *)
(* TIFF                                                                   *)
(* ---------------------------------------------------------------------- *)

type
  TTiffRd = record
    BE: Boolean;
  end;

function TU16(const T: TTiffRd; const D: TBytes; P: Integer): Cardinal;
begin
  if T.BE then Result := BE16(D, P) else Result := LE16(D, P);
end;

function TU32(const T: TTiffRd; const D: TBytes; P: Integer): Cardinal;
begin
  if T.BE then Result := BE32(D, P) else Result := LE32(D, P);
end;

function TiffOpen(const D: TBytes; out T: TTiffRd; out Ifd: Cardinal): Boolean;
begin
  Result := False;
  Ifd := 0;
  if Length(D) < 8 then Exit;
  if (D[0] = Ord('I')) and (D[1] = Ord('I')) then T.BE := False
  else if (D[0] = Ord('M')) and (D[1] = Ord('M')) then T.BE := True
  else Exit;
  if TU16(T, D, 2) <> 42 then Exit;
  Ifd := TU32(T, D, 4);
  Result := (Ifd >= 8) and (Int64(Ifd) + 2 <= Length(D));
end;

function IccExtractTiff(const Data: TBytes; out Icc: TBytes): Boolean;
var
  T: TTiffRd;
  Ifd, N, I, E, Cnt, Ofs: Cardinal;
begin
  Icc := nil;
  Result := False;
  if not TiffOpen(Data, T, Ifd) then Exit;
  N := TU16(T, Data, Ifd);
  if Int64(Ifd) + 2 + 12 * Int64(N) > Length(Data) then Exit;
  for I := 0 to N - 1 do
  begin
    E := Ifd + 2 + 12 * I;
    if TU16(T, Data, E) = 34675 then
    begin
      Cnt := TU32(T, Data, E + 4);
      if Cnt <= 4 then Exit;
      Ofs := TU32(T, Data, E + 8);
      if Int64(Ofs) + Cnt > Length(Data) then Exit;
      Icc := Copy(Data, Ofs, Cnt);
      Exit(CheckIcc(Icc));
    end;
  end;
end;

(* photometric interpretation of IFD0, -1 if unknown *)
function TiffPhotometric(const Data: TBytes): Integer;
var
  T: TTiffRd;
  Ifd, N, I, E: Cardinal;
begin
  Result := -1;
  if not TiffOpen(Data, T, Ifd) then Exit;
  N := TU16(T, Data, Ifd);
  if Int64(Ifd) + 2 + 12 * Int64(N) > Length(Data) then Exit;
  for I := 0 to N - 1 do
  begin
    E := Ifd + 2 + 12 * I;
    if TU16(T, Data, E) = 262 then
    begin
      if TU16(T, Data, E + 2) = 3 then Result := TU16(T, Data, E + 8)
      else Result := TU32(T, Data, E + 8);
      Exit;
    end;
  end;
end;

function IccEmbedTiff(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
var
  T: TTiffRd;
  Ifd, N, I, E, NewN, IccOfs, NewIfd, NextIfd: Cardinal;
  Ent: TBytes;
  Placed: Boolean;

  procedure PutU16(V: Cardinal);
  begin
    if T.BE then begin AppendByte(Res, V shr 8); AppendByte(Res, V and $FF); end
    else begin AppendByte(Res, V and $FF); AppendByte(Res, V shr 8); end;
  end;

  procedure PutU32(V: Cardinal);
  begin
    if T.BE then AppendBE32(Res, V) else AppendLE32(Res, V);
  end;

  procedure PutIccEntry;
  begin
    PutU16(34675);
    PutU16(7);
    PutU32(Length(Icc));
    PutU32(IccOfs);
  end;

begin
  Res := nil;
  Result := False;
  if (Length(Icc) = 0) or not TiffOpen(Data, T, Ifd) then Exit;
  N := TU16(T, Data, Ifd);
  if Int64(Ifd) + 2 + 12 * Int64(N) + 4 > Length(Data) then Exit;
  NextIfd := TU32(T, Data, Ifd + 2 + 12 * N);
  Res := Copy(Data, 0, Length(Data));
  while Length(Res) mod 2 <> 0 do AppendByte(Res, 0);
  IccOfs := Length(Res);
  Append(Res, Icc, 0, Length(Icc));
  while Length(Res) mod 2 <> 0 do AppendByte(Res, 0);
  NewIfd := Length(Res);
  NewN := 0;
  for I := 0 to N - 1 do
    if TU16(T, Data, Ifd + 2 + 12 * I) <> 34675 then Inc(NewN);
  PutU16(NewN + 1);
  Placed := False;
  for I := 0 to N - 1 do
  begin
    E := Ifd + 2 + 12 * I;
    if TU16(T, Data, E) = 34675 then Continue;
    if not Placed and (TU16(T, Data, E) > 34675) then
    begin
      PutIccEntry;
      Placed := True;
    end;
    Ent := Copy(Data, E, 12);
    Append(Res, Ent, 0, 12);
  end;
  if not Placed then PutIccEntry;
  PutU32(NextIfd);
  (* point the header at the new directory *)
  if T.BE then
  begin
    Res[4] := NewIfd shr 24; Res[5] := (NewIfd shr 16) and $FF; Res[6] := (NewIfd shr 8) and $FF; Res[7] := NewIfd and $FF;
  end
  else
  begin
    Res[4] := NewIfd and $FF; Res[5] := (NewIfd shr 8) and $FF; Res[6] := (NewIfd shr 16) and $FF; Res[7] := NewIfd shr 24;
  end;
  Result := True;
end;

(* ---------------------------------------------------------------------- *)
(* WebP                                                                   *)
(* ---------------------------------------------------------------------- *)

function IsWebPData(const D: TBytes): Boolean;
begin
  Result := (Length(D) >= 20) and IsTag(D, 0, 'RIFF') and IsTag(D, 8, 'WEBP');
end;

function IccExtractWebP(const Data: TBytes; out Icc: TBytes): Boolean;
var
  P, Len: Integer;
begin
  Icc := nil;
  Result := False;
  if not IsWebPData(Data) then Exit;
  P := 12;
  while P + 8 <= Length(Data) do
  begin
    Len := Integer(LE32(Data, P + 4));
    if (Len < 0) or (P + 8 + Len > Length(Data)) then Exit;
    if IsTag(Data, P, 'ICCP') then
    begin
      Icc := Copy(Data, P + 8, Len);
      Exit(CheckIcc(Icc));
    end;
    P := P + 8 + Len + (Len and 1);
  end;
end;

function IccEmbedWebP(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
var
  P, Len, W, H: Integer;
  Flags: Byte;
  Hdr: TBytes;
  Bits: Cardinal;

  procedure PutChunk(const Id: AnsiString; const Src: TBytes; Ofs, Count: Integer);
  begin
    AppendStr(Res, Id);
    AppendLE32(Res, Count);
    Append(Res, Src, Ofs, Count);
    if Count and 1 <> 0 then AppendByte(Res, 0);
  end;

begin
  Res := nil;
  Result := False;
  if not IsWebPData(Data) or (Length(Icc) = 0) then Exit;
  Append(Res, Data, 0, 12);
  P := 12;
  if IsTag(Data, P, 'VP8X') then
  begin
    Len := Integer(LE32(Data, P + 4));
    if (Len < 10) or (P + 8 + Len > Length(Data)) then begin Res := nil; Exit; end;
    Hdr := Copy(Data, P + 8, Len);
    Hdr[0] := Hdr[0] or $20;
    PutChunk('VP8X', Hdr, 0, Len);
    PutChunk('ICCP', Icc, 0, Length(Icc));
    P := P + 8 + Len + (Len and 1);
    while P + 8 <= Length(Data) do
    begin
      Len := Integer(LE32(Data, P + 4));
      if (Len < 0) or (P + 8 + Len > Length(Data)) then Break;
      if not IsTag(Data, P, 'ICCP') then PutChunk(AnsiChar(Data[P]) + AnsiChar(Data[P + 1]) +
        AnsiChar(Data[P + 2]) + AnsiChar(Data[P + 3]), Data, P + 8, Len);
      P := P + 8 + Len + (Len and 1);
    end;
  end
  else
  begin
    (* simple file: one VP8 or VP8L chunk *)
    Len := Integer(LE32(Data, P + 4));
    if (Len < 10) or (P + 8 + Len > Length(Data)) then begin Res := nil; Exit; end;
    Flags := $20;
    if IsTag(Data, P, 'VP8L') then
    begin
      if Data[P + 8] <> $2F then begin Res := nil; Exit; end;
      Bits := LE32(Data, P + 9);
      W := Integer(Bits and $3FFF) + 1;
      H := Integer((Bits shr 14) and $3FFF) + 1;
      if (Bits shr 28) and 1 <> 0 then Flags := Flags or $10;
    end
    else if IsTag(Data, P, 'VP8 ') then
    begin
      if (Data[P + 11] <> $9D) or (Data[P + 12] <> $01) or (Data[P + 13] <> $2A) then begin Res := nil; Exit; end;
      W := Integer(LE16(Data, P + 14) and $3FFF);
      H := Integer(LE16(Data, P + 16) and $3FFF);
    end
    else
    begin
      Res := nil;
      Exit;
    end;
    SetLength(Hdr, 10);
    FillChar(Hdr[0], 10, 0);
    Hdr[0] := Flags;
    Hdr[4] := (W - 1) and $FF; Hdr[5] := ((W - 1) shr 8) and $FF; Hdr[6] := ((W - 1) shr 16) and $FF;
    Hdr[7] := (H - 1) and $FF; Hdr[8] := ((H - 1) shr 8) and $FF; Hdr[9] := ((H - 1) shr 16) and $FF;
    PutChunk('VP8X', Hdr, 0, 10);
    PutChunk('ICCP', Icc, 0, Length(Icc));
    Append(Res, Data, P, Length(Data) - P);
    if Length(Res) mod 2 <> 0 then AppendByte(Res, 0);
  end;
  Len := Length(Res) - 8;
  Res[4] := Len and $FF; Res[5] := (Len shr 8) and $FF; Res[6] := (Len shr 16) and $FF; Res[7] := (Len shr 24) and $FF;
  Result := True;
end;

(* ---------------------------------------------------------------------- *)
(* PSD                                                                    *)
(* ---------------------------------------------------------------------- *)

function IsPsdData(const D: TBytes): Boolean;
begin
  Result := (Length(D) >= 34) and IsTag(D, 0, '8BPS');
end;

(* walks the image resources: calls back with (id, data ofs, data len, block ofs, block len) *)
function PsdResources(const D: TBytes; out SecOfs, SecLen: Integer): Boolean;
var
  CM: Int64;
begin
  Result := False;
  SecOfs := 0;
  SecLen := 0;
  if not IsPsdData(D) then Exit;
  CM := BE32(D, 26);
  if 30 + CM + 4 > Length(D) then Exit;
  SecLen := Integer(BE32(D, 30 + CM));
  SecOfs := 30 + CM + 4;
  Result := (SecLen >= 0) and (SecOfs + SecLen <= Length(D));
end;

function PsdNextBlock(const D: TBytes; P, Lim: Integer; out Id, DataOfs, DataLen, BlockEnd: Integer): Boolean;
var
  NameLen: Integer;
begin
  Result := False;
  if (P + 12 > Lim) or not (IsTag(D, P, '8BIM') or IsTag(D, P, 'MeSa') or IsTag(D, P, 'PHUT') or
    IsTag(D, P, 'AgHg') or IsTag(D, P, 'DCSR')) then Exit;
  Id := BE16(D, P + 4);
  NameLen := D[P + 6];
  NameLen := NameLen + 1;
  if NameLen and 1 <> 0 then Inc(NameLen);
  if P + 6 + NameLen + 4 > Lim then Exit;
  DataLen := Integer(BE32(D, P + 6 + NameLen));
  DataOfs := P + 6 + NameLen + 4;
  if (DataLen < 0) or (DataOfs + DataLen > Lim) then Exit;
  BlockEnd := DataOfs + DataLen + (DataLen and 1);
  if BlockEnd > Lim then BlockEnd := Lim;
  Result := True;
end;

function IccExtractPsd(const Data: TBytes; out Icc: TBytes): Boolean;
var
  SecOfs, SecLen, P, Id, DO_, DL, BE: Integer;
begin
  Icc := nil;
  Result := False;
  if not PsdResources(Data, SecOfs, SecLen) then Exit;
  P := SecOfs;
  while PsdNextBlock(Data, P, SecOfs + SecLen, Id, DO_, DL, BE) do
  begin
    if Id = 1039 then
    begin
      Icc := Copy(Data, DO_, DL);
      Exit(CheckIcc(Icc));
    end;
    P := BE;
  end;
end;

function IccEmbedPsd(const Data: TBytes; const Icc: TBytes; out Res: TBytes): Boolean;
var
  SecOfs, SecLen, P, Id, DO_, DL, BE, NewLen: Integer;
  Sec: TBytes;
begin
  Res := nil;
  Result := False;
  if (Length(Icc) = 0) or not PsdResources(Data, SecOfs, SecLen) then Exit;
  Sec := nil;
  P := SecOfs;
  while PsdNextBlock(Data, P, SecOfs + SecLen, Id, DO_, DL, BE) do
  begin
    if Id <> 1039 then Append(Sec, Data, P, BE - P);
    P := BE;
  end;
  AppendStr(Sec, '8BIM');
  AppendByte(Sec, 1039 shr 8);
  AppendByte(Sec, 1039 and $FF);
  AppendByte(Sec, 0);
  AppendByte(Sec, 0);
  AppendBE32(Sec, Length(Icc));
  Append(Sec, Icc, 0, Length(Icc));
  if Length(Icc) and 1 <> 0 then AppendByte(Sec, 0);
  NewLen := Length(Sec);
  Append(Res, Data, 0, SecOfs - 4);
  AppendBE32(Res, NewLen);
  Append(Res, Sec, 0, NewLen);
  Append(Res, Data, SecOfs + SecLen, Length(Data) - SecOfs - SecLen);
  Result := True;
end;

(* ---------------------------------------------------------------------- *)
(* HEIF / AVIF                                                            *)
(* ---------------------------------------------------------------------- *)

function IsHeifData(const D: TBytes): Boolean;
begin
  Result := (Length(D) >= 12) and IsTag(D, 4, 'ftyp');
end;

function IccExtractHeif(const Data: TBytes; out Icc: TBytes; out Source: string): Boolean;
var
  F: THeifFile;
  PI, I, K: Integer;
  HasNclx: Boolean;
  Prim, Trc: Integer;
begin
  Icc := nil;
  Source := '';
  Result := False;
  if not IsHeifData(Data) then Exit;
  HasNclx := False;
  Prim := 2;
  Trc := 2;
  F := THeifFile.Create;
  try
    try
      F.LoadFromBytes(Data);
    except
      Exit;
    end;
    PI := F.PrimaryIndex;
    if PI >= 0 then
      for I := 0 to High(F.Items[PI].Props) do
      begin
        K := F.Items[PI].Props[I].PropIndex;
        if (K < 0) or (K > High(F.Properties)) then Continue;
        if (F.Properties[K].Kind = hpkColrIcc) and (Length(Icc) = 0) then
        begin
          Icc := Copy(F.Properties[K].Icc, 0, Length(F.Properties[K].Icc));
          if CheckIcc(Icc) then Source := 'colr ICC';
        end
        else if (F.Properties[K].Kind = hpkColrNclx) and not HasNclx then
        begin
          HasNclx := True;
          Prim := F.Properties[K].ColourPrimaries;
          Trc := F.Properties[K].TransferCharacteristics;
        end;
      end;
    (* image sequences: the colr of the first sample entry *)
    if (Length(Icc) = 0) and not HasNclx and (Length(F.Tracks) > 0) then
      for I := 0 to High(F.Tracks[0].SampleProps) do
        if (F.Tracks[0].SampleProps[I].Kind = hpkColrIcc) and (Length(Icc) = 0) then
        begin
          Icc := Copy(F.Tracks[0].SampleProps[I].Icc, 0, Length(F.Tracks[0].SampleProps[I].Icc));
          if CheckIcc(Icc) then Source := 'colr ICC';
        end
        else if F.Tracks[0].SampleProps[I].Kind = hpkColrNclx then
        begin
          HasNclx := True;
          Prim := F.Tracks[0].SampleProps[I].ColourPrimaries;
          Trc := F.Tracks[0].SampleProps[I].TransferCharacteristics;
        end;
  finally
    F.Free;
  end;
  if Length(Icc) > 0 then Exit(True);
  if HasNclx and IccProfileFromCicp(Prim, Trc, Icc) then
  begin
    Source := Format('colr nclx %d/%d', [Prim, Trc]);
    Result := True;
  end
  else if HasNclx then
    Source := Format('colr nclx %d/%d (sRGB)', [Prim, Trc]);
end;

(* ---------------------------------------------------------------------- *)
(* GIF                                                                    *)
(* ---------------------------------------------------------------------- *)

function IccExtractGif(const Data: TBytes; out Icc: TBytes): Boolean;
var
  P, N: Integer;
  IsIcc: Boolean;

  function SkipSub(var Q: Integer; Collect: Boolean): Boolean;
  var
    L: Integer;
  begin
    SkipSub := False;
    while Q < Length(Data) do
    begin
      L := Data[Q];
      Inc(Q);
      if L = 0 then
      begin
        SkipSub := True;
        Exit;
      end;
      if Q + L > Length(Data) then Exit;
      if Collect then Append(Icc, Data, Q, L);
      Inc(Q, L);
    end;
  end;

begin
  Icc := nil;
  Result := False;
  if (Length(Data) < 13) or not (IsTag(Data, 0, 'GIF87a') or IsTag(Data, 0, 'GIF89a')) then Exit;
  P := 13;
  if Data[10] and $80 <> 0 then P := P + 3 * (2 shl (Data[10] and 7));
  while P < Length(Data) do
  begin
    case Data[P] of
      $21:
        begin
          if P + 2 >= Length(Data) then Exit;
          IsIcc := (Data[P + 1] = $FF) and (Data[P + 2] = 11) and IsTag(Data, P + 3, 'ICCRGBG1012');
          if IsIcc then
          begin
            P := P + 3 + 11;
            if not SkipSub(P, True) then Exit;
            Exit(CheckIcc(Icc));
          end;
          P := P + 2;
          if not SkipSub(P, False) then Exit;
        end;
      $2C:
        begin
          if P + 10 > Length(Data) then Exit;
          N := 0;
          if Data[P + 9] and $80 <> 0 then N := 3 * (2 shl (Data[P + 9] and 7));
          P := P + 10 + N + 1;
          if not SkipSub(P, False) then Exit;
        end;
    else
      Exit;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* dispatch                                                               *)
(* ---------------------------------------------------------------------- *)

function DetectExt(const D: TBytes): string;
begin
  Result := '';
  if IsPng(D) then Result := '.png'
  else if IsJpeg(D) then Result := '.jpg'
  else if (Length(D) >= 4) and ((IsTag(D, 0, 'II') and (D[2] = 42)) or (IsTag(D, 0, 'MM') and (D[3] = 42))) then
    Result := '.tif'
  else if IsWebPData(D) then Result := '.webp'
  else if IsPsdData(D) then Result := '.psd'
  else if IsTag(D, 0, 'GIF8') then Result := '.gif'
  else if IsHeifData(D) then Result := '.heic';
end;

function NormExt(const Ext: string): string;
begin
  Result := LowerCase(Ext);
  if Result = '.jpeg' then Result := '.jpg'
  else if (Result = '.jpe') or (Result = '.jfif') then Result := '.jpg'
  else if Result = '.tiff' then Result := '.tif'
  else if (Result = '.heif') or (Result = '.hif') or (Result = '.avif') or (Result = '.avifs') then Result := '.heic'
  else if Result = '.psb' then Result := '.psd';
end;

function IccExtract(const Data: TBytes; const Ext: string; out Icc: TBytes; out Source: string): Boolean;
var
  E, D: string;
begin
  Icc := nil;
  Source := '';
  Result := False;
  D := DetectExt(Data);
  E := NormExt(Ext);
  if (D <> '') and (D <> E) then E := D;
  if E = '.png' then Result := IccExtractPng(Data, Icc, Source)
  else if E = '.jpg' then begin Result := IccExtractJpeg(Data, Icc); Source := 'JPEG APP2'; end
  else if E = '.tif' then begin Result := IccExtractTiff(Data, Icc); Source := 'TIFF tag 34675'; end
  else if E = '.webp' then begin Result := IccExtractWebP(Data, Icc); Source := 'WebP ICCP'; end
  else if E = '.psd' then begin Result := IccExtractPsd(Data, Icc); Source := 'PSD resource 1039'; end
  else if E = '.gif' then begin Result := IccExtractGif(Data, Icc); Source := 'GIF ICCRGBG1'; end
  else if E = '.heic' then Result := IccExtractHeif(Data, Icc, Source);
  if not Result and (Pos('sRGB', Source) = 0) and (Pos('nclx', Source) = 0) then Source := '';
end;

function IccFormatCanEmbed(const Ext: string): Boolean;
var
  E: string;
begin
  E := NormExt(Ext);
  Result := (E = '.png') or (E = '.jpg') or (E = '.tif') or (E = '.webp') or (E = '.psd') or
    (LowerCase(Ext) = '.avif');
end;

function IccEmbed(const Data: TBytes; const Ext: string; const Icc: TBytes; out Res: TBytes): Boolean;
var
  E: string;
begin
  Res := nil;
  E := NormExt(Ext);
  if E = '.png' then Result := IccEmbedPng(Data, Icc, Res)
  else if E = '.jpg' then Result := IccEmbedJpeg(Data, Icc, Res)
  else if E = '.tif' then Result := IccEmbedTiff(Data, Icc, Res)
  else if E = '.webp' then Result := IccEmbedWebP(Data, Icc, Res)
  else if E = '.psd' then Result := IccEmbedPsd(Data, Icc, Res)
  else Result := False;
end;

function IccProfileToEmbed(Doc: TImgDocument): TBytes;
begin
  Result := nil;
  if Doc = nil then Exit;
  if (Length(Doc.IccProfile) = 0) or IccIsSRGB(Doc.IccProfile) then
  begin
    if IccEmbedSRGB then Result := IccBuiltinProfile(ibSRGB);
  end
  else
    Result := Copy(Doc.IccProfile, 0, Length(Doc.IccProfile));
end;

(* ---------------------------------------------------------------------- *)
(* hooks                                                                  *)
(* ---------------------------------------------------------------------- *)

procedure ConvertTiffCmyk(Doc: TImgDocument; const Data: TBytes; const Icc: TBytes);
var
  Cmyk: TBytes;
  R: TRaster;
  X: TIccTransform;
  P, S: TIccProfile;
  I: Integer;
  A: Byte;
begin
  Cmyk := TiffLastCmyk;
  TiffLastCmyk := nil;
  if (Doc = nil) or (Doc.Count = 0) or (TiffPhotometric(Data) <> 5) then Exit;
  R := Doc[0].Raster;
  if Length(Cmyk) <> R.Width * R.Height * 4 then Exit;
  P := TIccProfile.FromBytes(Icc);
  S := TIccProfile.FromBuiltin(ibSRGB);
  try
    if (P = nil) or (S = nil) or (P.ColorSpace <> IccSigCMYK) then Exit;
    X := TIccTransform.Create(P, S, iiPerceptual, True);
    try
      for I := 0 to R.Width * R.Height - 1 do
      begin
        A := R.Data[I].A;
        X.TransformCMYK8(@Cmyk[I * 4], @R.Data[I], 1);
        R.Data[I].A := A;
      end;
    finally
      X.Free;
    end;
  finally
    P.Free;
    S.Free;
  end;
end;

procedure ConvertCmykRows(Doc: TImgDocument; const Icc: TBytes; const Cmyk: TBytes);
var
  R: TRaster;
begin
  (* ImgCmyk: Icc empty or unusable = the built-in generic CMYK profile *)
  R := Doc[0].Raster;
  CmykToBGRA(@Cmyk[0], @R.Data[0], R.Width * R.Height, Icc, False, True);
end;

procedure IccAttachFromFile(Doc: TImgDocument; const Data: TBytes; const Ext: string);
var
  Icc, Cmyk: TBytes;
  Src: string;
  Cs: Cardinal;
  R: TRaster;
begin
  IccLastSource := '';
  if Doc = nil then Exit;
  if not IccExtract(Data, Ext, Icc, Src) then
  begin
    IccLastSource := Src;
    (* untagged CMYK TIFF: the built-in generic CMYK profile (ImgCmyk) *)
    Cmyk := TiffLastCmyk;
    TiffLastCmyk := nil;
    if (Doc.Count > 0) and (Length(Cmyk) = Doc[0].Raster.Width * Doc[0].Raster.Height * 4) and
      (TiffPhotometric(Data) = 5) then
    begin
      ConvertCmykRows(Doc, nil, Cmyk);
      IccLastSource := 'CMYK converted to sRGB through ' + CmykDefaultProfileName;
    end;
    Exit;
  end;
  IccLastSource := Src;
  Cs := IccColorSpaceOf(Icc);
  if Cs = IccSigCMYK then
  begin
    (* pixels are already RGB; only a TIFF keeps the raw CMYK for us *)
    Cmyk := TiffLastCmyk;
    TiffLastCmyk := nil;
    R := Doc[0].Raster;
    if (TiffPhotometric(Data) = 5) and (Doc.Count > 0) and (Length(Cmyk) = R.Width * R.Height * 4) then
    begin
      ConvertCmykRows(Doc, Icc, Cmyk);
      IccLastSource := Src + ' (CMYK converted to sRGB)';
    end;
    Exit;
  end;
  TiffLastCmyk := nil;
  if (Cs <> IccSigRGB) and (Cs <> IccSigGray) then Exit;
  if IccIsSRGB(Icc) then
  begin
    Doc.IccProfile := nil;
    IccLastSource := Src + ' (sRGB)';
    Exit;
  end;
  Doc.IccProfile := Icc;
end;

function ReadAll(const FileName: string): TBytes;
var
  FS: TFileStream;
begin
  Result := nil;
  FS := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    if (FS.Size > 0) and (FS.Size < MaxInt) then
    begin
      SetLength(Result, FS.Size);
      FS.ReadBuffer(Result[0], FS.Size);
    end;
  finally
    FS.Free;
  end;
end;

procedure IccAttachFromFileName(Doc: TImgDocument; const FileName: string);
begin
  try
    IccAttachFromFile(Doc, ReadAll(FileName), ExtractFileExt(FileName));
  except
    (* a damaged profile never stops a file from opening *)
  end;
end;

procedure IccEmbedInFile(Doc: TImgDocument; const FileName: string);
var
  Icc, Data, Got, Res: TBytes;
  Src: string;
  FS: TFileStream;
begin
  Icc := IccProfileToEmbed(Doc);
  if Length(Icc) = 0 then Exit;
  Data := ReadAll(FileName);
  if IccExtract(Data, ExtractFileExt(FileName), Got, Src) and IccSameProfile(Got, Icc) and
    (Length(Got) = Length(Icc)) then Exit;
  if not IccEmbed(Data, ExtractFileExt(FileName), Icc, Res) then Exit;
  FS := TFileStream.Create(FileName, fmCreate);
  try
    FS.WriteBuffer(Res[0], Length(Res));
  finally
    FS.Free;
  end;
end;

function StreamTail(S: TStream; StartPos: Int64): TBytes;
var
  N: Int64;
begin
  Result := nil;
  N := S.Size - StartPos;
  if (N <= 0) or (N > MaxInt) then Exit;
  S.Position := StartPos;
  SetLength(Result, N);
  S.ReadBuffer(Result[0], N);
end;

procedure IccLoadedHook(Doc: TImgDocument; S: TStream; StartPos: Int64; const Ext: string);
var
  E: string;
begin
  E := LowerCase(Ext);
  {$IFDEF MACOS}
  (* ImageIO already colour-matches HEIC and camera files into device RGB *)
  if (E = '.heic') or (E = '.heif') or (E = '.hif') then Exit;
  {$ENDIF}
  if (E = '.fxp') or (Doc = nil) then Exit;
  IccAttachFromFile(Doc, StreamTail(S, StartPos), E);
end;

function IccSaveHook(Doc: TImgDocument; S: TStream; const Ext: string): Boolean;
var
  Icc, Data, Res: TBytes;
  M: TMemoryStream;
  E: string;
begin
  Result := False;
  E := LowerCase(Ext);
  if not IccFormatCanEmbed(E) or (E = '.jpg') or (E = '.jpeg') then Exit; (* JPEG: FMX encodes it (app) *)
  Icc := IccProfileToEmbed(Doc);
  if Length(Icc) = 0 then Exit;
  M := TMemoryStream.Create;
  ImgSaveHookBusy := True;
  try
    if E = '.avif' then
    begin
      AvifSaveIccProfile := Icc;
      try
        SaveImageToStream(Doc, S, Ext);
      finally
        AvifSaveIccProfile := nil;
      end;
      Exit(True);
    end;
    SaveImageToStream(Doc, M, Ext);
    SetLength(Data, M.Size);
    if M.Size > 0 then Move(M.Memory^, Data[0], M.Size);
    if not IccEmbed(Data, E, Icc, Res) then Res := Data;
    if Length(Res) > 0 then S.WriteBuffer(Res[0], Length(Res));
    Result := True;
  finally
    ImgSaveHookBusy := False;
    M.Free;
  end;
end;

initialization
  ImgLoadedHook := IccLoadedHook;
  ImgSaveHook := IccSaveHook;
end.
