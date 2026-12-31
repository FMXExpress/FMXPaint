unit ImgCmykPlane;

(*
  FMXPaint - the CMYK channels an object was read with.

  A CMYK PSD is converted to RGB when it is read (the pixels of every
  object are RGB). Compositing such a document in its own CMYK working
  space (ImgWorkSpace) then has to rebuild the inks from RGB, and the
  rebuilt separation (above all the black channel) is not the one the
  file stored, so blends, fill opacity and adjustments drift from
  Photoshop's. A TCmykPlane keeps the file's own C, M, Y, K values next to
  the RGB pixels:

  - Data: Width x Height x 4 values, C M Y K interleaved, as Photoshop
    stores them (inverted: the maximum = no ink); Bits 8 (0..255) or 16
    (0..65535). Same geometry as the object's Raster (pixel (0,0) is the
    raster's pixel (0,0)), alpha stays in the raster.
  - Valid while the object's pixels are the ones it was read with: a
    signature of the raster (and of its 16-bit companion) is taken when
    the plane is attached (SetObjCmykPlane) and checked before it is used
    (ObjCmykPlane). Moving the object keeps it; painting, filters,
    transforms, resizing or anything else that changes a pixel drops it
    (the plane is then dead for good, also after an undo) and the
    compositor rebuilds the object's inks from RGB, as before. Duplicating
    the object duplicates the plane.
  - Kept in files:
      PSD: a private layer block '8BIM' 'fxCK' (other programs skip it;
           FMXPaint reads it back, so unchanged layers round-trip exactly
           in a CMYK document saved as PSD);
      .fxp: chunk 'CMYP' (skipped by older builds).
    Both store the same record:
      u8 version (1), u8 bits (8 / 16), u32 width, u32 height,
      u32 signature low, u32 signature high (of the pixels the plane
      belongs to), u32 packed length, then the planes zlib-packed: the C
      plane, then M, Y, K, row by row; 16-bit values big-endian.
      Integers big-endian in the PSD block, little-endian in .fxp.
    .fxp chunk 'CMYP': u8 version (1), u32 count, then count times: u32
    object index, u32 length, the record above (little-endian).

  ImgCmykComp composites a CMYK document from these planes.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit;

type
  TCmykWords = array of Word;
  TCmykPlanes = array of TBytes;

  TCmykPlane = class(TImgObjectExtra)
  public
    Width, Height: Integer;
    Bits: Integer;              (* 8 or 16 *)
    Data: TCmykWords;           (* Width * Height * 4, C M Y K, stored values *)
    (* the pixels the plane belongs to *)
    SigW, SigH: Integer;
    Sig: UInt64;
    (* the pixels changed once: never valid again *)
    Dead: Boolean;
    (* read from a file's channels, not sealed for good yet
       (CmykPlanesSealNew) *)
    Fresh: Boolean;
    (* the last check (ObjCmykPlaneFor): the document's change stamp and
       the raster's pixel memory then *)
    VerOk: Boolean;
    VerStamp: Cardinal;
    VerPtr: Pointer;
    constructor CreatePlane(AWidth, AHeight, ABits: Integer);
    function CloneExtra: TImgObjectExtra; override;
    function IsActive: Boolean; override;
    (* the largest stored value (255 or 65535) *)
    function MaxValue: Integer;
    (* pixel (X, Y): C, M, Y, K 0..1 (stored values, 1 = no ink) *)
    procedure Sample(X, Y: Integer; out C, M, Ye, K: Double);
  end;

(* a signature of the object's pixels (Raster and its 16-bit companion) *)
function CmykPixelSig(O: TImgObject): UInt64;
(* the object's plane while its pixels are unchanged, else nil (a changed
   object's plane is marked dead) *)
function ObjCmykPlane(O: TImgObject): TCmykPlane;
(* the same, checked only once per change of Doc (ChangeStamp) *)
function ObjCmykPlaneFor(Doc: TImgDocument; O: TImgObject): TCmykPlane;
(* the plane whatever its state (nil when none) *)
function ObjCmykPlaneRaw(O: TImgObject): TCmykPlane;
(* attaches P (owned by O from now on; nil removes the plane) and seals it
   with O's current pixels *)
procedure SetObjCmykPlane(O: TImgObject; P: TCmykPlane);
(* attaches P keeping the signature it carries (read from a file) *)
procedure SetObjCmykPlaneKeepSig(O: TImgObject; P: TCmykPlane);
(* the file reader: seals the planes CmykPlaneFromPsd made with the
   objects' pixels as they are now; Final: for good *)
procedure CmykPlanesSealNew(Doc: TImgDocument; Final: Boolean);
(* drops the planes of objects whose pixels changed *)
procedure CmykDropStalePlanes(Doc: TImgDocument);
(* the number of objects with a valid plane *)
function CmykPlaneCount(Doc: TImgDocument): Integer;

(* ---- PSD ---- *)
(* a plane from a layer's C, M, Y, K channels (P8: 8-bit planes, W * H
   bytes each; P16: big-endian 16-bit planes or nil / short = 8 bits) *)
function CmykPlaneFromPsd(const P8, P16: TCmykPlanes; W, H: Integer): TCmykPlane;
(* the record (see above); BigEndian: PSD (True) or .fxp (False) *)
function CmykPlaneEncode(P: TCmykPlane; BigEndian: Boolean): TBytes;
function CmykPlaneDecode(const D: TBytes; Ofs, Len: Integer; BigEndian: Boolean): TCmykPlane;
(* ImgPsd: the 'fxCK' block of the kept blocks Keep (PsdKeep format) as a
   plane (nil when none); the block is removed from Keep *)
function CmykPlaneTakeFromKeep(var Keep: TBytes): TCmykPlane;
const
  CmykPsdKey = 'fxCK';

(* ---- cmyk13 ---- the merged image of a CMYK file with transparency:
   Photoshop stores it matted over white in the stored values (paper, no
   ink), before any conversion (oov cmyk8bit_transparent); undone here on
   the stored values. C: a plane of N samples (8 bits, or 16 bits
   big-endian), A: the transparency plane in the same form; a 16-bit C
   with an 8-bit A (Length(A) < 2 N) uses A * 257 *)
procedure CmykUnmattePlane8(var C: TBytes; const A: TBytes; N: Integer);
procedure CmykUnmattePlane16(var C: TBytes; const A, A8: TBytes; N: Integer);
(* ---- end cmyk13 ---- *)

implementation

uses
  ImgUndo, ImgZlib, ImgFile;

{ ---------- TCmykPlane ---------- }

constructor TCmykPlane.CreatePlane(AWidth, AHeight, ABits: Integer);
begin
  inherited Create;
  Width := Max(0, AWidth);
  Height := Max(0, AHeight);
  if ABits = 16 then Bits := 16 else Bits := 8;
  SetLength(Data, Int64(Width) * Height * 4);
end;

function TCmykPlane.CloneExtra: TImgObjectExtra;
var
  P: TCmykPlane;
begin
  P := TCmykPlane.CreatePlane(0, 0, Bits);
  P.Width := Width;
  P.Height := Height;
  P.Data := Copy(Data, 0, Length(Data));
  P.SigW := SigW;
  P.SigH := SigH;
  P.Sig := Sig;
  P.Dead := Dead;
  P.Fresh := Fresh;
  Result := P;
end;

function TCmykPlane.IsActive: Boolean;
begin
  (* draws nothing by itself *)
  Result := False;
end;

function TCmykPlane.MaxValue: Integer;
begin
  if Bits = 16 then Result := 65535 else Result := 255;
end;

procedure TCmykPlane.Sample(X, Y: Integer; out C, M, Ye, K: Double);
var
  I: Integer;
  S: Double;
begin
  I := (Y * Width + X) * 4;
  S := 1 / MaxValue;
  C := Data[I] * S;
  M := Data[I + 1] * S;
  Ye := Data[I + 2] * S;
  K := Data[I + 3] * S;
end;

{ ---------- validity ---------- }

function CmykPixelSig(O: TImgObject): UInt64;
var
  N: Integer;
  H: TRaster16;
begin
  N := O.Raster.Width * O.Raster.Height * SizeOf(TPixel);
  if N > 0 then Result := HashMemory(O.Raster.PixelPtr(0, 0), N) else Result := 0;
  Result := Result xor (UInt64(Cardinal(O.Raster.Width)) shl 32) xor UInt64(Cardinal(O.Raster.Height));
  H := ObjHi(O);
  if (H <> nil) and (H.Width > 0) and (H.Height > 0) then
    Result := (Result * UInt64($100000001B3)) xor
      HashMemory(H.PixelPtr(0, 0), H.Width * H.Height * SizeOf(TPixel16));
end;

function ObjCmykPlaneRaw(O: TImgObject): TCmykPlane;
begin
  if (O <> nil) and (O.CmykData is TCmykPlane) then Result := TCmykPlane(O.CmykData)
  else Result := nil;
end;

function GeometryOk(O: TImgObject; P: TCmykPlane): Boolean;
begin
  Result := (P.Width = O.Raster.Width) and (P.Height = O.Raster.Height) and
    (P.SigW = P.Width) and (P.SigH = P.Height) and (P.Width > 0) and (P.Height > 0) and
    (Int64(Length(P.Data)) = Int64(P.Width) * P.Height * 4);
end;

function ObjCmykPlane(O: TImgObject): TCmykPlane;
begin
  Result := ObjCmykPlaneRaw(O);
  if Result = nil then Exit;
  if Result.Dead or O.IsGroup or O.IsAdjustment then
  begin
    Result := nil;
    Exit;
  end;
  if not GeometryOk(O, Result) or (Result.Sig <> CmykPixelSig(O)) then
  begin
    Result.Dead := True;
    Result.VerOk := False;
    Result := nil;
  end;
end;

function RasterMem(O: TImgObject): Pointer;
begin
  if Length(O.Raster.Data) > 0 then Result := @O.Raster.Data[0] else Result := nil;
end;

function ObjCmykPlaneFor(Doc: TImgDocument; O: TImgObject): TCmykPlane;
var
  P: TCmykPlane;
begin
  P := ObjCmykPlaneRaw(O);
  Result := nil;
  if (P = nil) or P.Dead then Exit;
  if (Doc <> nil) and P.VerOk and (P.VerStamp = Doc.ChangeStamp) and (P.VerPtr = RasterMem(O)) and
    GeometryOk(O, P) then
  begin
    Result := P;
    Exit;
  end;
  Result := ObjCmykPlane(O);
  if (Result <> nil) and (Doc <> nil) then
  begin
    Result.VerOk := True;
    Result.VerStamp := Doc.ChangeStamp;
    Result.VerPtr := RasterMem(O);
  end;
end;

procedure SetObjCmykPlaneKeepSig(O: TImgObject; P: TCmykPlane);
begin
  if O.CmykData = P then Exit;
  FreeAndNil(O.CmykData);
  O.CmykData := P;
  if P <> nil then P.VerOk := False;
end;

procedure SetObjCmykPlane(O: TImgObject; P: TCmykPlane);
begin
  SetObjCmykPlaneKeepSig(O, P);
  if P = nil then Exit;
  P.SigW := O.Raster.Width;
  P.SigH := O.Raster.Height;
  P.Sig := CmykPixelSig(O);
  P.Dead := False;
end;

procedure CmykPlanesSealNew(Doc: TImgDocument; Final: Boolean);
var
  I: Integer;
  P: TCmykPlane;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    P := ObjCmykPlaneRaw(Doc[I]);
    if (P = nil) or not P.Fresh then Continue;
    P.SigW := Doc[I].Raster.Width;
    P.SigH := Doc[I].Raster.Height;
    P.Sig := CmykPixelSig(Doc[I]);
    P.Dead := False;
    P.VerOk := False;
    if Final then P.Fresh := False;
  end;
end;

procedure CmykDropStalePlanes(Doc: TImgDocument);
var
  I: Integer;
begin
  for I := 0 to Doc.Count - 1 do
    if (Doc[I].CmykData <> nil) and (ObjCmykPlane(Doc[I]) = nil) then FreeAndNil(Doc[I].CmykData);
end;

function CmykPlaneCount(Doc: TImgDocument): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Doc.Count - 1 do
    if ObjCmykPlaneFor(Doc, Doc[I]) <> nil then Inc(Result);
end;

{ ---------- PSD ---------- }

function CmykPlaneFromPsd(const P8, P16: TCmykPlanes; W, H: Integer): TCmykPlane;
var
  N, C, I: Integer;
  Has16: Boolean;
begin
  Result := nil;
  N := W * H;
  if (W <= 0) or (H <= 0) or (Length(P8) < 4) then Exit;
  Has16 := Length(P16) >= 4;
  for C := 0 to 3 do
  begin
    if Length(P8[C]) < N then Exit;
    if Has16 and (Length(P16[C]) < N * 2) then Has16 := False;
  end;
  if Has16 then Result := TCmykPlane.CreatePlane(W, H, 16)
  else Result := TCmykPlane.CreatePlane(W, H, 8);
  for C := 0 to 3 do
    if Has16 then
      for I := 0 to N - 1 do
        Result.Data[I * 4 + C] := (Word(P16[C][I * 2]) shl 8) or P16[C][I * 2 + 1]
    else
      for I := 0 to N - 1 do
        Result.Data[I * 4 + C] := P8[C][I];
  Result.SigW := -1;
  Result.Fresh := True;
end;

procedure Put32(var D: TBytes; var P: Integer; V: Cardinal; BE: Boolean);
begin
  if BE then
  begin
    D[P] := (V shr 24) and $FF;
    D[P + 1] := (V shr 16) and $FF;
    D[P + 2] := (V shr 8) and $FF;
    D[P + 3] := V and $FF;
  end
  else
  begin
    D[P] := V and $FF;
    D[P + 1] := (V shr 8) and $FF;
    D[P + 2] := (V shr 16) and $FF;
    D[P + 3] := (V shr 24) and $FF;
  end;
  Inc(P, 4);
end;

function Get32(const D: TBytes; var P: Integer; Lim: Integer; BE: Boolean; out V: Cardinal): Boolean;
begin
  Result := P + 4 <= Lim;
  if not Result then
  begin
    V := 0;
    Exit;
  end;
  if BE then
    V := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3]
  else
    V := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or (Cardinal(D[P + 3]) shl 24);
  Inc(P, 4);
end;

function CmykPlaneEncode(P: TCmykPlane; BigEndian: Boolean): TBytes;
var
  Raw, Z: TBytes;
  N, C, I, Bpv, Q: Integer;
  V: Word;
begin
  Result := nil;
  if P = nil then Exit;
  N := P.Width * P.Height;
  if P.Bits = 16 then Bpv := 2 else Bpv := 1;
  SetLength(Raw, Int64(N) * 4 * Bpv);
  Q := 0;
  for C := 0 to 3 do
    for I := 0 to N - 1 do
    begin
      V := P.Data[I * 4 + C];
      if Bpv = 2 then
      begin
        Raw[Q] := V shr 8;
        Raw[Q + 1] := V and $FF;
        Inc(Q, 2);
      end
      else
      begin
        Raw[Q] := V;
        Inc(Q);
      end;
    end;
  Z := ZCompress(Raw, 6);
  SetLength(Result, 2 + 4 * 5 + Length(Z));
  Result[0] := 1;
  Result[1] := P.Bits;
  Q := 2;
  Put32(Result, Q, Cardinal(P.Width), BigEndian);
  Put32(Result, Q, Cardinal(P.Height), BigEndian);
  Put32(Result, Q, Cardinal(P.Sig and $FFFFFFFF), BigEndian);
  Put32(Result, Q, Cardinal(P.Sig shr 32), BigEndian);
  Put32(Result, Q, Cardinal(Length(Z)), BigEndian);
  if Length(Z) > 0 then Move(Z[0], Result[Q], Length(Z));
end;

function CmykPlaneDecode(const D: TBytes; Ofs, Len: Integer; BigEndian: Boolean): TCmykPlane;
var
  P, Lim, N, C, I, Bpv, Q, Bits: Integer;
  W, H, Lo, Hi, ZLen: Cardinal;
  Raw: TBytes;
begin
  Result := nil;
  P := Ofs;
  Lim := Ofs + Len;
  if (Ofs < 0) or (Lim > Length(D)) or (P + 2 > Lim) or (D[P] <> 1) then Exit;
  Bits := D[P + 1];
  if (Bits <> 8) and (Bits <> 16) then Exit;
  Inc(P, 2);
  if not Get32(D, P, Lim, BigEndian, W) or not Get32(D, P, Lim, BigEndian, H) or
    not Get32(D, P, Lim, BigEndian, Lo) or not Get32(D, P, Lim, BigEndian, Hi) or
    not Get32(D, P, Lim, BigEndian, ZLen) then Exit;
  if (W = 0) or (H = 0) or (W > 300000) or (H > 300000) or (Int64(ZLen) > Lim - P) then Exit;
  if Int64(W) * H * 4 * 2 > MaxInflateSize then Exit;
  N := Integer(W) * Integer(H);
  if Bits = 16 then Bpv := 2 else Bpv := 1;
  try
    Raw := ZDecompressBuf(D, P, ZLen, N * 4 * Bpv, False);
  except
    Exit;
  end;
  if Length(Raw) < N * 4 * Bpv then Exit;
  Result := TCmykPlane.CreatePlane(W, H, Bits);
  Q := 0;
  for C := 0 to 3 do
    for I := 0 to N - 1 do
      if Bpv = 2 then
      begin
        Result.Data[I * 4 + C] := (Word(Raw[Q]) shl 8) or Raw[Q + 1];
        Inc(Q, 2);
      end
      else
      begin
        Result.Data[I * 4 + C] := Raw[Q];
        Inc(Q);
      end;
  Result.SigW := W;
  Result.SigH := H;
  Result.Sig := UInt64(Lo) or (UInt64(Hi) shl 32);
end;

function KeyAt(const D: TBytes; P: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to 3 do Result := Result + Char(D[P + I]);
end;

function CmykPlaneTakeFromKeep(var Keep: TBytes): TCmykPlane;
var
  P, Len: Integer;
  Out_: TBytes;
  Found: Boolean;
begin
  (* PsdKeep: 'FPK1' + signature, then blocks: sig 4, key 4, u32 BE length, data *)
  Result := nil;
  if Length(Keep) < 8 then Exit;
  Found := False;
  Out_ := Copy(Keep, 0, 8);
  P := 8;
  while P + 12 <= Length(Keep) do
  begin
    Len := Integer((Cardinal(Keep[P + 8]) shl 24) or (Cardinal(Keep[P + 9]) shl 16) or
      (Cardinal(Keep[P + 10]) shl 8) or Keep[P + 11]);
    if (Len < 0) or (P + 12 + Len > Length(Keep)) then Exit;
    if KeyAt(Keep, P + 4) = CmykPsdKey then
    begin
      Found := True;
      if Result = nil then Result := CmykPlaneDecode(Keep, P + 12, Len, True);
    end
    else
    begin
      SetLength(Out_, Length(Out_) + 12 + Len);
      Move(Keep[P], Out_[Length(Out_) - 12 - Len], 12 + Len);
    end;
    P := P + 12 + Len;
  end;
  if Found then
  begin
    if Length(Out_) <= 8 then Keep := nil else Keep := Out_;
  end;
end;

{ ---------- .fxp ---------- }

procedure PutU32(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B, 4);
end;

procedure SaveCmykChunk(Doc: TImgDocument; Data: TStream);
var
  I, N: Integer;
  B: TBytes;
  V: Byte;
begin
  N := 0;
  for I := 0 to Doc.Count - 1 do
    if ObjCmykPlane(Doc[I]) <> nil then Inc(N);
  if N = 0 then Exit;
  V := 1;
  Data.WriteBuffer(V, 1);
  PutU32(Data, N);
  for I := 0 to Doc.Count - 1 do
    if ObjCmykPlane(Doc[I]) <> nil then
    begin
      B := CmykPlaneEncode(ObjCmykPlane(Doc[I]), False);
      PutU32(Data, I);
      PutU32(Data, Length(B));
      if Length(B) > 0 then Data.WriteBuffer(B[0], Length(B));
    end;
end;

procedure LoadCmykChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, Lim, I: Integer;
  N, Idx, L: Cardinal;
  Pl: TCmykPlane;
begin
  P := Ofs;
  Lim := Ofs + Len;
  if (P + 1 > Lim) or (Data[P] <> 1) then Exit;
  Inc(P);
  if not Get32(Data, P, Lim, False, N) then Exit;
  for I := 1 to Integer(Min(N, 1000000)) do
  begin
    if not Get32(Data, P, Lim, False, Idx) or not Get32(Data, P, Lim, False, L) then Exit;
    if Int64(L) > Lim - P then Exit;
    if Idx < Cardinal(Doc.Count) then
    begin
      Pl := CmykPlaneDecode(Data, P, L, False);
      if Pl <> nil then SetObjCmykPlaneKeepSig(Doc[Integer(Idx)], Pl);
    end;
    Inc(P, L);
  end;
end;

{ ---------- cmyk13: the merged image's white matte ---------- }

procedure CmykUnmattePlane8(var C: TBytes; const A: TBytes; N: Integer);
var
  I, Al, V: Integer;
begin
  if (Length(C) < N) or (Length(A) < N) then Exit;
  for I := 0 to N - 1 do
  begin
    Al := A[I];
    if (Al = 0) or (Al = 255) then Continue;
    V := ((C[I] - (255 - Al)) * 255 + Al div 2) div Al;
    if V < 0 then V := 0;
    if V > 255 then V := 255;
    C[I] := V;
  end;
end;

procedure CmykUnmattePlane16(var C: TBytes; const A, A8: TBytes; N: Integer);
var
  I: Integer;
  Al, V: Int64;
begin
  if Length(C) < 2 * N then Exit;
  for I := 0 to N - 1 do
  begin
    if Length(A) >= 2 * N then Al := (A[2 * I] shl 8) or A[2 * I + 1]
    else if Length(A8) >= N then Al := A8[I] * 257
    else Exit;
    if (Al = 0) or (Al = 65535) then Continue;
    V := (((Int64(C[2 * I]) shl 8) or C[2 * I + 1]) - (65535 - Al)) * 65535;
    V := (V + Al div 2) div Al;
    if V < 0 then V := 0;
    if V > 65535 then V := 65535;
    C[2 * I] := (V shr 8) and $FF;
    C[2 * I + 1] := V and $FF;
  end;
end;

initialization
  RegisterFxpChunk('CMYP', SaveCmykChunk, LoadCmykChunk);

end.
