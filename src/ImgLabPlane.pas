unit ImgLabPlane;

(*
  FMXPaint - the Lab channels an object was read with (lab13).

  A Lab PSD is turned into RGB when it is read: every object's pixels are
  RGB, and a colour outside the sRGB gamut is clipped on the way. Since
  lab12 a Lab document composites with Lab buffers (ImgLabStore), but a
  layer could only bring the clipped colour into them. A TLabPlane keeps
  the file's own L, a, b values next to the RGB pixels, so the compositor
  starts from the colours Photoshop stored:

  - Codes: Width x Height x 3 values, L a b interleaved, as the file
    stores them: 8 bits (L 0..255 = 0..100, a and b 0..255 with 128 = 0)
    or 16 bits (L 0..65535, a and b with 32768 = 0). Same geometry as the
    object's Raster; alpha stays in the raster.
  - Ref8 / Ref16: the RGB pixels the codes were read as (the object's
    Raster and 16-bit companion when the plane was attached).
  - Edits fall back pixel by pixel: where the object's pixel still has the
    RGB colour of Ref, the compositor takes the plane's Lab values (with
    the pixel's current alpha); where it was painted, filtered or
    otherwise changed, it takes the new RGB colour converted to Lab, as
    before. Undo brings the old pixels and so the plane's values back. A
    change of the raster's size (crop, resize, rotate, ...) ends the plane:
    then no pixel is taken from it.
  - LabPlanesPrepare builds, before the compositor's row bands start, the
    source each object is composited from (Lab codes in ImgLabStore's
    encoding, 8 and / or 16 bits); LabPlaneSrc8 / LabPlaneSrc16 only read
    it (threads), and give nil when it was not prepared for the
    document's current state.
  - Kept in files, so that a Lab document saved by FMXPaint keeps its
    out-of-gamut colours:
      PSD: a private layer block '8BIM' 'fxLB' (other programs skip it);
      .fxp: chunk 'LABP' (skipped by older builds).
    Both store the same record:
      u8 version (1), u8 bits (8 / 16), u32 width, u32 height,
      u32 signature low, u32 signature high (of the pixels the record
      belongs to, ImgCmykPlane.CmykPixelSig), u32 packed length, then
      the L plane, the a plane and the b plane, zlib-packed, row by row;
      16-bit values big-endian. Integers big-endian in the PSD block,
      little-endian in .fxp. Pixels changed since the file was read are
      written as their RGB colour in Lab, so the record always fits the
      pixels it is saved with; a record whose signature does not match
      the pixels it is read with (another program changed the layer) is
      dropped.
    .fxp chunk 'LABP': u8 version (1), u32 count, then count times: u32
    object index, u32 length, the record above (little-endian).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit;

type
  TLabWords = array of Word;
  TLabPlaneBytes = array of TBytes;

  TLabPlane = class(TImgObjectExtra)
  public
    Width, Height: Integer;
    Bits: Integer;              (* 8 or 16 *)
    Codes: TLabWords;           (* Width * Height * 3, L a b, file values *)
    Ref8: TRaster;              (* the RGB pixels the codes belong to *)
    Ref16: TRaster16;           (* their 16-bit companion, nil = none *)
    (* prepared (LabPlanesPrepare) *)
    Src8: TRaster;
    Src16: TRaster16;
    Ok8, Ok16: Boolean;
    Stamp8, Stamp16: Cardinal;
    Mem8, Mem16: Pointer;
    Sig8, Sig16: UInt64;
    Used8, Used16: Integer;     (* pixels taken from the plane *)
    (* read from a .fxp file before the object's 16-bit data: checked
       against PendSig (and given its reference pixels) at its first use *)
    Pending: Boolean;
    PendSig: UInt64;
    constructor CreatePlane(AWidth, AHeight, ABits: Integer);
    destructor Destroy; override;
    function CloneExtra: TImgObjectExtra; override;
    function IsActive: Boolean; override;
    (* pixel I's values in ImgLabStore's 8-bit / 16-bit encoding *)
    procedure Store8(I: Integer; out L, A, B: Byte);
    procedure Store16(I: Integer; out L, A, B: Word);
    (* the plane is for O's pixels (same size); settles a pending plane *)
    function Fits(O: TImgObject): Boolean;
  end;

(* the object's plane (nil when none) *)
function ObjLabPlane(O: TImgObject): TLabPlane;
(* attaches P (owned by O from now on; nil removes the plane); its
   reference pixels are O's pixels as they are now *)
procedure SetObjLabPlane(O: TImgObject; P: TLabPlane);
(* the number of objects with a plane that still gives pixels *)
function LabPlaneCount(Doc: TImgDocument): Integer;
(* the pixels of O (now) taken from its plane, -1 when it has none *)
function LabPlaneUsedPixels(O: TImgObject; Hi: Boolean): Integer;

(* ---- compositing ---- *)
(* before the row bands: the sources of the objects with planes, for the
   8-bit (Hi False) or 16-bit compositor *)
procedure LabPlanesPrepare(Doc: TImgDocument; Hi: Boolean);
(* the prepared source of O (Lab codes, ImgLabStore encoding, alpha of
   O's pixels; same size and place as O's raster), nil = none *)
function LabPlaneSrc8(Doc: TImgDocument; O: TImgObject): TRaster;
function LabPlaneSrc16(Doc: TImgDocument; O: TImgObject): TRaster16;

(* ---- PSD ---- *)
(* a plane from a layer's L, a, b channels (P8: 8-bit planes, W * H bytes
   each; P16: big-endian 16-bit planes, or nil / short = 8 bits) *)
function LabPlaneFromPsd(const P8, P16: TLabPlaneBytes; W, H: Integer): TLabPlane;
(* the merged image's plane: Photoshop stores it composited over white
   (L 100, a = b = 0), in Lab; undone with its alpha (A8 W * H bytes, A16
   big-endian or nil) *)
procedure LabPlaneUnmatte(P: TLabPlane; const A8, A16: TBytes);
(* a plane of constant Lab values L 0..100, a, b -128..127 *)
function LabPlaneConst(W, H, ABits: Integer; L, A, B: Double): TLabPlane;
(* the record (see above) of O's plane for its current pixels; BigEndian:
   PSD (True) or .fxp (False); nil when O has no plane *)
function LabPlaneEncode(O: TImgObject; BigEndian: Boolean): TBytes;
(* the record as a plane for O, nil when it does not fit O's pixels;
   Defer: the pixels are checked at the plane's first use (attach it with
   SetObjLabPlanePending) *)
function LabPlaneDecode(O: TImgObject; const D: TBytes; Ofs, Len: Integer; BigEndian: Boolean;
  Defer: Boolean = False): TLabPlane;
(* attaches a deferred plane *)
procedure SetObjLabPlanePending(O: TImgObject; P: TLabPlane);
(* ImgPsd: takes the 'fxLB' block out of the kept blocks Keep (PsdKeep
   format) and gives it as O's plane (nil when none or not fitting) *)
function LabPlaneTakeFromKeep(var Keep: TBytes; O: TImgObject): TLabPlane;
const
  LabPsdKey = 'fxLB';

(* ---- encodings ---- *)
(* file values -> ImgLabStore's encoding *)
procedure LabFile16ToStore16(var L, A, B: Word);
procedure LabStore16ToFile16(var L, A, B: Word);

implementation

uses
  ImgUndo, ImgZlib, ImgFile, ImgLabStore, ImgCmykPlane;

{ ---------- encodings ---------- }

function AbF16ToS16(V: Word): Word;
begin
  Result := Round(V * (65535 / 65536));
end;

function AbS16ToF16(V: Word): Word;
var
  X: Integer;
begin
  X := Round(V * (65536 / 65535));
  if X > 65535 then X := 65535;
  Result := X;
end;

procedure LabFile16ToStore16(var L, A, B: Word);
begin
  A := AbF16ToS16(A);
  B := AbF16ToS16(B);
end;

procedure LabStore16ToFile16(var L, A, B: Word);
begin
  A := AbS16ToF16(A);
  B := AbS16ToF16(B);
end;

{ ---------- TLabPlane ---------- }

constructor TLabPlane.CreatePlane(AWidth, AHeight, ABits: Integer);
begin
  inherited Create;
  Width := Max(0, AWidth);
  Height := Max(0, AHeight);
  if ABits = 16 then Bits := 16 else Bits := 8;
  SetLength(Codes, Int64(Width) * Height * 3);
end;

destructor TLabPlane.Destroy;
begin
  Ref8.Free;
  Ref16.Free;
  Src8.Free;
  Src16.Free;
  inherited;
end;

function TLabPlane.CloneExtra: TImgObjectExtra;
var
  P: TLabPlane;
begin
  P := TLabPlane.CreatePlane(0, 0, Bits);
  P.Width := Width;
  P.Height := Height;
  P.Codes := Copy(Codes, 0, Length(Codes));
  if Ref8 <> nil then P.Ref8 := Ref8.Clone;
  if Ref16 <> nil then P.Ref16 := Ref16.Clone;
  P.Pending := Pending;
  P.PendSig := PendSig;
  Result := P;
end;

function TLabPlane.IsActive: Boolean;
begin
  (* draws nothing by itself *)
  Result := False;
end;

procedure TLabPlane.Store8(I: Integer; out L, A, B: Byte);
var
  V: Integer;
begin
  I := I * 3;
  if Bits = 8 then
  begin
    L := Codes[I];
    A := Codes[I + 1];
    B := Codes[I + 2];
  end
  else
  begin
    L := (Codes[I] * 2 + 257) div 514;
    V := (Codes[I + 1] + 128) shr 8;
    if V > 255 then V := 255;
    A := V;
    V := (Codes[I + 2] + 128) shr 8;
    if V > 255 then V := 255;
    B := V;
  end;
end;

procedure TLabPlane.Store16(I: Integer; out L, A, B: Word);
begin
  I := I * 3;
  if Bits = 16 then
  begin
    L := Codes[I];
    A := AbF16ToS16(Codes[I + 1]);
    B := AbF16ToS16(Codes[I + 2]);
  end
  else
  begin
    L := Codes[I] * 257;
    A := Round(Codes[I + 1] * (65535 / 256));
    B := Round(Codes[I + 2] * (65535 / 256));
  end;
end;

function TLabPlane.Fits(O: TImgObject): Boolean;
var
  H: TRaster16;
begin
  if Pending and (O <> nil) then
  begin
    Pending := False;
    if (O.Raster.Width = Width) and (O.Raster.Height = Height) and (CmykPixelSig(O) = PendSig) then
    begin
      FreeAndNil(Ref8);
      FreeAndNil(Ref16);
      Ref8 := O.Raster.Clone;
      H := ObjHi(O);
      if (H <> nil) and (H.Width = Width) and (H.Height = Height) then Ref16 := H.Clone;
    end
    else
    begin
      (* the pixels are not the ones the values were saved with *)
      Width := 0;
      Height := 0;
      Codes := nil;
    end;
  end;
  Result := (O <> nil) and (Width > 0) and (Height > 0) and (O.Raster.Width = Width) and
    (O.Raster.Height = Height) and (Int64(Length(Codes)) = Int64(Width) * Height * 3) and
    (Ref8 <> nil) and (Ref8.Width = Width) and (Ref8.Height = Height) and
    not O.IsGroup and not O.IsAdjustment;
end;

function ObjLabPlane(O: TImgObject): TLabPlane;
begin
  if (O <> nil) and (O.LabData is TLabPlane) then Result := TLabPlane(O.LabData)
  else Result := nil;
end;

procedure SetObjLabPlane(O: TImgObject; P: TLabPlane);
var
  H: TRaster16;
begin
  if O.LabData <> P then FreeAndNil(O.LabData);
  O.LabData := P;
  if P = nil then Exit;
  FreeAndNil(P.Ref8);
  FreeAndNil(P.Ref16);
  FreeAndNil(P.Src8);
  FreeAndNil(P.Src16);
  P.Ok8 := False;
  P.Ok16 := False;
  P.Ref8 := O.Raster.Clone;
  H := ObjHi(O);
  if (H <> nil) and (H.Width = O.Raster.Width) and (H.Height = O.Raster.Height) then P.Ref16 := H.Clone;
end;

{ ---------- compositing ---------- }

function RasterMem8(R: TRaster): Pointer;
begin
  if (R <> nil) and (R.Width * R.Height > 0) then Result := R.PixelPtr(0, 0) else Result := nil;
end;

function RasterMem16(R: TRaster16): Pointer;
begin
  if (R <> nil) and (R.Width * R.Height > 0) then Result := R.PixelPtr(0, 0) else Result := nil;
end;

function Sig8Of(R: TRaster): UInt64;
begin
  if R.Width * R.Height > 0 then Result := HashMemory(R.PixelPtr(0, 0), R.Width * R.Height * SizeOf(TPixel))
  else Result := 0;
end;

function Sig16Of(O: TImgObject): UInt64;
var
  H: TRaster16;
begin
  H := ObjHi(O);
  if (H <> nil) and (H.Width = O.Raster.Width) and (H.Height = O.Raster.Height) and (H.Width * H.Height > 0) then
    Result := HashMemory(H.PixelPtr(0, 0), H.Width * H.Height * SizeOf(TPixel16)) xor $5A5A
  else
    Result := Sig8Of(O.Raster);
end;

procedure Build8(P: TLabPlane; O: TImgObject);
var
  I, N: Integer;
  S, R, D: PPixel;
  L, A, B: Byte;
begin
  N := P.Width * P.Height;
  if (P.Src8 = nil) or (P.Src8.Width <> P.Width) or (P.Src8.Height <> P.Height) then
  begin
    FreeAndNil(P.Src8);
    P.Src8 := TRaster.Create(P.Width, P.Height);
  end;
  P.Used8 := 0;
  S := O.Raster.PixelPtr(0, 0);
  R := P.Ref8.PixelPtr(0, 0);
  D := P.Src8.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if (S^.R = R^.R) and (S^.G = R^.G) and (S^.B = R^.B) then
    begin
      P.Store8(I, L, A, B);
      D^.R := L;
      D^.G := A;
      D^.B := B;
      D^.A := S^.A;
      Inc(P.Used8);
    end
    else
    begin
      D^ := S^;
      LabPxFromRgb8(D^);
    end;
    Inc(S);
    Inc(R);
    Inc(D);
  end;
end;

procedure Build16(P: TLabPlane; O: TImgObject);
var
  I, N: Integer;
  H: TRaster16;
  S8, R8: PPixel;
  S16, R16, D: PPixel16;
  Cur, Rf: TPixel16;
  L, A, B: Word;
  Same: Boolean;
begin
  N := P.Width * P.Height;
  if (P.Src16 = nil) or (P.Src16.Width <> P.Width) or (P.Src16.Height <> P.Height) then
  begin
    FreeAndNil(P.Src16);
    P.Src16 := TRaster16.Create(P.Width, P.Height);
  end;
  H := ObjHi(O);
  if (H <> nil) and ((H.Width <> P.Width) or (H.Height <> P.Height)) then H := nil;
  P.Used16 := 0;
  S8 := O.Raster.PixelPtr(0, 0);
  R8 := P.Ref8.PixelPtr(0, 0);
  if H <> nil then S16 := H.PixelPtr(0, 0) else S16 := nil;
  if P.Ref16 <> nil then R16 := P.Ref16.PixelPtr(0, 0) else R16 := nil;
  D := P.Src16.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if S16 <> nil then Cur := S16^ else Cur := Px8To16(S8^);
    (* the 16-bit pixel against the 16-bit reference; without a 16-bit
       pixel, the 8-bit one against the 8-bit reference *)
    if S16 = nil then Same := (S8^.R = R8^.R) and (S8^.G = R8^.G) and (S8^.B = R8^.B)
    else
    begin
      if R16 <> nil then Rf := R16^ else Rf := Px8To16(R8^);
      Same := (Cur.R = Rf.R) and (Cur.G = Rf.G) and (Cur.B = Rf.B);
    end;
    if Same then
    begin
      P.Store16(I, L, A, B);
      D^.R := L;
      D^.G := A;
      D^.B := B;
      D^.A := Cur.A;
      Inc(P.Used16);
    end
    else
    begin
      D^ := Cur;
      LabPxFromRgb16(D^);
    end;
    Inc(S8);
    Inc(R8);
    if S16 <> nil then Inc(S16);
    if R16 <> nil then Inc(R16);
    Inc(D);
  end;
end;

procedure PrepareObj(Doc: TImgDocument; O: TImgObject; Hi: Boolean);
var
  P: TLabPlane;
  Sg: UInt64;
begin
  P := ObjLabPlane(O);
  if P = nil then Exit;
  if not P.Fits(O) then
  begin
    P.Ok8 := False;
    P.Ok16 := False;
    FreeAndNil(P.Src8);
    FreeAndNil(P.Src16);
    Exit;
  end;
  if not Hi then
  begin
    Sg := Sig8Of(O.Raster);
    if not (P.Ok8 and (P.Src8 <> nil) and (P.Sig8 = Sg) and (P.Mem8 = RasterMem8(O.Raster))) then
    begin
      P.Ok8 := False;
      Build8(P, O);
      P.Sig8 := Sg;
      P.Mem8 := RasterMem8(O.Raster);
      P.Ok8 := P.Used8 > 0;
      if not P.Ok8 then FreeAndNil(P.Src8);
    end;
    P.Stamp8 := Doc.ChangeStamp;
  end
  else
  begin
    Sg := Sig16Of(O);
    if not (P.Ok16 and (P.Src16 <> nil) and (P.Sig16 = Sg) and (P.Mem16 = RasterMem8(O.Raster))) then
    begin
      P.Ok16 := False;
      Build16(P, O);
      P.Sig16 := Sg;
      P.Mem16 := RasterMem8(O.Raster);
      P.Ok16 := P.Used16 > 0;
      if not P.Ok16 then FreeAndNil(P.Src16);
    end;
    P.Stamp16 := Doc.ChangeStamp;
  end;
end;

procedure LabPlanesPrepare(Doc: TImgDocument; Hi: Boolean);
var
  I: Integer;
begin
  if (Doc = nil) or not Doc.LabBlend then Exit;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].LabData <> nil then PrepareObj(Doc, Doc[I], Hi);
end;

function LabPlaneSrc8(Doc: TImgDocument; O: TImgObject): TRaster;
var
  P: TLabPlane;
begin
  Result := nil;
  P := ObjLabPlane(O);
  if (P = nil) or not P.Ok8 or (P.Src8 = nil) or (P.Stamp8 <> Doc.ChangeStamp) or
    (P.Mem8 <> RasterMem8(O.Raster)) or (P.Src8.Width <> O.Raster.Width) or
    (P.Src8.Height <> O.Raster.Height) then Exit;
  Result := P.Src8;
end;

function LabPlaneSrc16(Doc: TImgDocument; O: TImgObject): TRaster16;
var
  P: TLabPlane;
begin
  Result := nil;
  P := ObjLabPlane(O);
  if (P = nil) or not P.Ok16 or (P.Src16 = nil) or (P.Stamp16 <> Doc.ChangeStamp) or
    (P.Mem16 <> RasterMem8(O.Raster)) or (P.Src16.Width <> O.Raster.Width) or
    (P.Src16.Height <> O.Raster.Height) then Exit;
  Result := P.Src16;
end;

function LabPlaneUsedPixels(O: TImgObject; Hi: Boolean): Integer;
var
  P: TLabPlane;
begin
  Result := -1;
  P := ObjLabPlane(O);
  if P = nil then Exit;
  if not P.Fits(O) then
  begin
    Result := 0;
    Exit;
  end;
  if Hi then
  begin
    Build16(P, O);
    Result := P.Used16;
    P.Ok16 := False;
  end
  else
  begin
    Build8(P, O);
    Result := P.Used8;
    P.Ok8 := False;
  end;
end;

function LabPlaneCount(Doc: TImgDocument): Integer;
var
  I, U: Integer;
begin
  Result := 0;
  for I := 0 to Doc.Count - 1 do
    if ObjLabPlane(Doc[I]) <> nil then
    begin
      U := LabPlaneUsedPixels(Doc[I], ObjHi(Doc[I]) <> nil);
      if U > 0 then Inc(Result);
    end;
end;

{ ---------- PSD ---------- }

function LabPlaneFromPsd(const P8, P16: TLabPlaneBytes; W, H: Integer): TLabPlane;
var
  N, C, I: Integer;
  Has16: Boolean;
begin
  Result := nil;
  N := W * H;
  if (W <= 0) or (H <= 0) or (Length(P8) < 3) then Exit;
  Has16 := Length(P16) >= 3;
  for C := 0 to 2 do
  begin
    if Length(P8[C]) < N then Exit;
    if Has16 and (Length(P16[C]) < N * 2) then Has16 := False;
  end;
  if Has16 then Result := TLabPlane.CreatePlane(W, H, 16)
  else Result := TLabPlane.CreatePlane(W, H, 8);
  for C := 0 to 2 do
    if Has16 then
      for I := 0 to N - 1 do
        Result.Codes[I * 3 + C] := (Word(P16[C][I * 2]) shl 8) or P16[C][I * 2 + 1]
    else
      for I := 0 to N - 1 do
        Result.Codes[I * 3 + C] := P8[C][I];
end;

procedure LabPlaneUnmatte(P: TLabPlane; const A8, A16: TBytes);
var
  I, C, N: Integer;
  A, Wh, V: Double;
  Mx: Integer;
begin
  N := P.Width * P.Height;
  if Length(A8) < N then Exit;
  if P.Bits = 16 then Mx := 65535 else Mx := 255;
  for I := 0 to N - 1 do
  begin
    if (P.Bits = 16) and (Length(A16) >= N * 2) then A := ((Word(A16[I * 2]) shl 8) or A16[I * 2 + 1]) / 65535
    else A := A8[I] / 255;
    if (A <= 0) or (A >= 1) then Continue;
    for C := 0 to 2 do
    begin
      if C = 0 then Wh := Mx
      else if P.Bits = 16 then Wh := 32768
      else Wh := 128;
      V := (P.Codes[I * 3 + C] - (1 - A) * Wh) / A;
      P.Codes[I * 3 + C] := EnsureRange(Round(V), 0, Mx);
    end;
  end;
end;

function LabPlaneConst(W, H, ABits: Integer; L, A, B: Double): TLabPlane;
var
  I: Integer;
  VL, VA, VB: Word;
begin
  Result := TLabPlane.CreatePlane(W, H, ABits);
  if Result.Bits = 16 then
  begin
    VL := EnsureRange(Round(L / 100 * 65535), 0, 65535);
    VA := EnsureRange(Round(A * 256 + 32768), 0, 65535);
    VB := EnsureRange(Round(B * 256 + 32768), 0, 65535);
  end
  else
  begin
    VL := EnsureRange(Round(L * 2.55), 0, 255);
    VA := EnsureRange(Round(A + 128), 0, 255);
    VB := EnsureRange(Round(B + 128), 0, 255);
  end;
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    Result.Codes[I * 3] := VL;
    Result.Codes[I * 3 + 1] := VA;
    Result.Codes[I * 3 + 2] := VB;
  end;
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

(* the file values of O's pixels now: the plane's where unchanged, else the
   pixel's RGB in Lab *)
procedure CurrentCodes(P: TLabPlane; O: TImgObject; var V: TLabWords);
var
  I, N: Integer;
  L, A, B: Word;
  Px: TPixel;
  Q: TPixel16;
  S8, R8: PPixel;
  H: TRaster16;
  Cur, Rf: TPixel16;
  Same: Boolean;
begin
  N := P.Width * P.Height;
  SetLength(V, N * 3);
  H := ObjHi(O);
  if (H <> nil) and ((H.Width <> P.Width) or (H.Height <> P.Height)) then H := nil;
  S8 := O.Raster.PixelPtr(0, 0);
  R8 := P.Ref8.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if P.Bits = 8 then
    begin
      if (S8^.R = R8^.R) and (S8^.G = R8^.G) and (S8^.B = R8^.B) then
      begin
        V[I * 3] := P.Codes[I * 3];
        V[I * 3 + 1] := P.Codes[I * 3 + 1];
        V[I * 3 + 2] := P.Codes[I * 3 + 2];
      end
      else
      begin
        Px := S8^;
        LabPxFromRgb8(Px);
        V[I * 3] := Px.R;
        V[I * 3 + 1] := Px.G;
        V[I * 3 + 2] := Px.B;
      end;
    end
    else
    begin
      if H <> nil then Cur := H.PixelPtr(I mod P.Width, I div P.Width)^ else Cur := Px8To16(S8^);
      if H = nil then Same := (S8^.R = R8^.R) and (S8^.G = R8^.G) and (S8^.B = R8^.B)
      else
      begin
        if P.Ref16 <> nil then Rf := P.Ref16.PixelPtr(I mod P.Width, I div P.Width)^
        else Rf := Px8To16(R8^);
        Same := (Cur.R = Rf.R) and (Cur.G = Rf.G) and (Cur.B = Rf.B);
      end;
      if Same then
      begin
        V[I * 3] := P.Codes[I * 3];
        V[I * 3 + 1] := P.Codes[I * 3 + 1];
        V[I * 3 + 2] := P.Codes[I * 3 + 2];
      end
      else
      begin
        Q := Cur;
        LabPxFromRgb16(Q);
        L := Q.R;
        A := Q.G;
        B := Q.B;
        LabStore16ToFile16(L, A, B);
        V[I * 3] := L;
        V[I * 3 + 1] := A;
        V[I * 3 + 2] := B;
      end;
    end;
    Inc(S8);
    Inc(R8);
  end;
end;

function LabPlaneEncode(O: TImgObject; BigEndian: Boolean): TBytes;
var
  P: TLabPlane;
  Raw, Z: TBytes;
  V: TLabWords;
  N, C, I, Bpv, Q: Integer;
  W: Word;
  Sg: UInt64;
begin
  Result := nil;
  P := ObjLabPlane(O);
  if (P = nil) or not P.Fits(O) then Exit;
  if LabPlaneUsedPixels(O, (P.Bits = 16) and (ObjHi(O) <> nil)) <= 0 then Exit;
  CurrentCodes(P, O, V);
  N := P.Width * P.Height;
  if P.Bits = 16 then Bpv := 2 else Bpv := 1;
  SetLength(Raw, Int64(N) * 3 * Bpv);
  Q := 0;
  for C := 0 to 2 do
    for I := 0 to N - 1 do
    begin
      W := V[I * 3 + C];
      if Bpv = 2 then
      begin
        Raw[Q] := W shr 8;
        Raw[Q + 1] := W and $FF;
        Inc(Q, 2);
      end
      else
      begin
        Raw[Q] := W;
        Inc(Q);
      end;
    end;
  Z := ZCompress(Raw, 6);
  Sg := CmykPixelSig(O);
  SetLength(Result, 2 + 4 * 5 + Length(Z));
  Result[0] := 1;
  Result[1] := P.Bits;
  Q := 2;
  Put32(Result, Q, Cardinal(P.Width), BigEndian);
  Put32(Result, Q, Cardinal(P.Height), BigEndian);
  Put32(Result, Q, Cardinal(Sg and $FFFFFFFF), BigEndian);
  Put32(Result, Q, Cardinal(Sg shr 32), BigEndian);
  Put32(Result, Q, Cardinal(Length(Z)), BigEndian);
  if Length(Z) > 0 then Move(Z[0], Result[Q], Length(Z));
end;

function LabPlaneDecode(O: TImgObject; const D: TBytes; Ofs, Len: Integer; BigEndian: Boolean;
  Defer: Boolean): TLabPlane;
var
  P, Lim, N, C, I, Bpv, Q, Bits: Integer;
  W, H, Lo, Hi, ZLen: Cardinal;
  Raw: TBytes;
begin
  Result := nil;
  P := Ofs;
  Lim := Ofs + Len;
  if (O = nil) or (Ofs < 0) or (Lim > Length(D)) or (P + 2 > Lim) or (D[P] <> 1) then Exit;
  Bits := D[P + 1];
  if (Bits <> 8) and (Bits <> 16) then Exit;
  Inc(P, 2);
  if not Get32(D, P, Lim, BigEndian, W) or not Get32(D, P, Lim, BigEndian, H) or
    not Get32(D, P, Lim, BigEndian, Lo) or not Get32(D, P, Lim, BigEndian, Hi) or
    not Get32(D, P, Lim, BigEndian, ZLen) then Exit;
  if (W = 0) or (H = 0) or (W > 300000) or (H > 300000) or (Int64(ZLen) > Lim - P) then Exit;
  if (Integer(W) <> O.Raster.Width) or (Integer(H) <> O.Raster.Height) then Exit;
  if not Defer and ((UInt64(Lo) or (UInt64(Hi) shl 32)) <> CmykPixelSig(O)) then Exit;
  if Int64(W) * H * 3 * 2 > MaxInflateSize then Exit;
  N := Integer(W) * Integer(H);
  if Bits = 16 then Bpv := 2 else Bpv := 1;
  try
    Raw := ZDecompressBuf(D, P, ZLen, N * 3 * Bpv, False);
  except
    Exit;
  end;
  if Length(Raw) < N * 3 * Bpv then Exit;
  Result := TLabPlane.CreatePlane(W, H, Bits);
  Q := 0;
  for C := 0 to 2 do
    for I := 0 to N - 1 do
      if Bpv = 2 then
      begin
        Result.Codes[I * 3 + C] := (Word(Raw[Q]) shl 8) or Raw[Q + 1];
        Inc(Q, 2);
      end
      else
      begin
        Result.Codes[I * 3 + C] := Raw[Q];
        Inc(Q);
      end;
  if Defer then
  begin
    Result.Pending := True;
    Result.PendSig := UInt64(Lo) or (UInt64(Hi) shl 32);
  end;
end;

procedure SetObjLabPlanePending(O: TImgObject; P: TLabPlane);
begin
  if O.LabData <> P then FreeAndNil(O.LabData);
  O.LabData := P;
end;

function KeyAt(const D: TBytes; P: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to 3 do Result := Result + Char(D[P + I]);
end;

function LabPlaneTakeFromKeep(var Keep: TBytes; O: TImgObject): TLabPlane;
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
    if KeyAt(Keep, P + 4) = LabPsdKey then
    begin
      Found := True;
      if Result = nil then Result := LabPlaneDecode(O, Keep, P + 12, Len, True);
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

procedure SaveLabChunk(Doc: TImgDocument; Data: TStream);
var
  I, N: Integer;
  B: TBytes;
  Recs: array of TBytes;
  V: Byte;
begin
  SetLength(Recs, Doc.Count);
  N := 0;
  for I := 0 to Doc.Count - 1 do
  begin
    Recs[I] := LabPlaneEncode(Doc[I], False);
    if Length(Recs[I]) > 0 then Inc(N);
  end;
  if N = 0 then Exit;
  V := 1;
  Data.WriteBuffer(V, 1);
  PutU32(Data, N);
  for I := 0 to Doc.Count - 1 do
    if Length(Recs[I]) > 0 then
    begin
      B := Recs[I];
      PutU32(Data, I);
      PutU32(Data, Length(B));
      Data.WriteBuffer(B[0], Length(B));
    end;
end;

procedure LoadLabChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, Lim, I: Integer;
  N, Idx, L: Cardinal;
  Pl: TLabPlane;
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
      (* the 16-bit data are read after the chunks: checked at first use *)
      Pl := LabPlaneDecode(Doc[Integer(Idx)], Data, P, L, False, True);
      if Pl <> nil then SetObjLabPlanePending(Doc[Integer(Idx)], Pl);
    end;
    Inc(P, L);
  end;
end;

initialization
  RegisterFxpChunk('LABP', SaveLabChunk, LoadLabChunk);

end.
