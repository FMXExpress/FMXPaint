unit ImgLinear32;

(*
  FMXPaint - compositing in linear light (32-bit documents).

  Photoshop composites a 32 bits per channel document in linear light: its
  float samples are linear, and blend modes, opacity, fill, masks and the
  antialiased edges of shapes and effects all mix those linear values. A
  32-bit PSD opens here as a 16-bit document whose pixels are the linear
  samples sRGB-encoded (ImgPsdLayers), with TImgDocument.LinearBlend set:
  the working space wsLinear of ImgWorkSpace, whose blender is in this unit.

  - ToSpace decodes sRGB to linear (a 65536-entry table: the compositors
    only ever pass 16-bit or 8-bit values), FromSpace encodes back (a
    table over linear values with interpolation: under 1/50 of a 16-bit
    level from the exact curve);
  - BlendVec applies ImgBlend's formulas to the linear colours (Photoshop
    offers Normal, Dissolve, Darken, Multiply, Lighten, Linear Dodge,
    Difference, Hue, Saturation, Color, Luminosity, Darker / Lighter
    Color, Subtract and Divide in 32-bit documents; other modes, which a
    file can still carry, use their formula on the linear values too);
  - the generic TWsBlender mixing (straight alpha, Photoshop's formula)
    does the rest: opacity, coverage of masks and edges, Pass Through
    groups.

  Helpers for other units: Lin32Decode / Lin32Encode (one value, also
  16-bit), and Lin32Unmatte16 (takes the white matte out of a 32-bit
  file's merged image in linear light, as Photoshop put it in).

  ---- compose2 ---- values above 1 (HDR): a file whose float samples go
  above 1 opens with TImgDocument.LinearScale S (the power of 2 at or above
  its largest colour value): the 16-bit samples hold linear / S. Mixing
  (opacity, masks, edges, Normal) does not depend on S; the blend modes'
  formulas get the true values (the blender of Lin32BlenderFor multiplies
  by S, blends, divides). Shown, and exported to 8 / 16-bit formats, with
  the values above 1 clipped (Lin32ShowTable: no tone mapping, as
  Photoshop's default 32-bit preview at exposure 0). A 32-bit document
  is saved as a 32-bit PSD / PSB again (ImgPsd), its floats Decode(v) * S.
  Layer effects' soft edges mix in linear light too (ImgLayerFx).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgWorkSpace;

type
  TLinBlender = class(TWsBlender)
  public
    constructor Create;
    procedure ToSpace(R, G, B: Double; out V: TWsVec); override;
    procedure FromSpace(const V: TWsVec; out R, G, B: Double); override;
    function Channels: Integer; override;
    procedure BlendVec(const D, S: TWsVec; Mode: TBlendMode; out Res: TWsVec); override;
  public
    Scale: Double; (* compose2: the document's LinearScale (1 = none) *)
  end;

(* ---- compose2 ---- *)
(* Doc's scale: 1, or its LinearScale above 1 *)
function Lin32DocScale(Doc: TImgDocument): Double;
(* the blender for a scale (cached; do not free) *)
function Lin32BlenderScaled(Scale: Double): TLinBlender;
function Lin32BlenderFor(Doc: TImgDocument): TLinBlender;
type
  TLin32Show = array[0..65535] of Byte;
  PLin32Show = ^TLin32Show;
(* 16-bit sample -> 8-bit shown value of a document with this scale:
   sRGB-encoded min(1, Decode(v) * Scale) (cached; do not free) *)
function Lin32ShowTable(Scale: Double): PLin32Show;
(* the same for 16-bit output *)
function Lin32Show16(V: Word; Scale: Double): Word;
(* the power of 2 at or above V (1 for V <= 1), at most 65536 *)
function Lin32ScaleFor(V: Double): Double;
(* ---- end compose2 ---- *)

(* sRGB-encoded 0..1 -> linear 0..1 and back (exact formulas) *)
function Lin32DecodeExact(V: Double): Double;
function Lin32EncodeExact(V: Double): Double;
(* the same through the tables (fast; V of a 16-bit value for Decode) *)
function Lin32Decode(V: Double): Double;
function Lin32Encode(V: Double): Double;
(* 16-bit sample (sRGB-encoded) -> linear 0..1 *)
function Lin32Dec16(V: Word): Double;
(* linear 0..1 -> 16-bit sample (sRGB-encoded), rounded, clipped *)
function Lin32Enc16(V: Double): Word;
(* a plane of a 32-bit merged image (big-endian 16-bit linear samples,
   matted over white by Photoshop) un-matted in place by the alpha plane A
   (same format): C := (C - (1 - A)) / A where 0 < A < 1. False (and
   nothing done) when the planes are short. *)
function Lin32Unmatte16(var C: TBytes; const A: TBytes; N: Integer): Boolean; overload;
(* compose2: the samples hold linear / Scale *)
function Lin32Unmatte16(var C: TBytes; const A: TBytes; N: Integer; Scale: Double): Boolean; overload;
(* the blender (created once; do not free) *)
function Lin32Blender: TLinBlender;

implementation

uses
  ImgBlend,
  ImgFile; (* compose2: the 'HDRS' .fxp chunk *)

const
  EncN = 65536;

type
  TLin32DecTab = array[0..65535] of Double;
  PLin32DecTab = ^TLin32DecTab;
  TLin32EncTab = array[0..EncN] of Double;
  PLin32EncTab = ^TLin32EncTab;

var
  (* start20: built on first use (DecTab / EncTab), not at start-up *)
  GDecP: PLin32DecTab = nil;
  GEncP: PLin32EncTab = nil;
  GTabLock: TMultiReadExclusiveWriteSynchronizer = nil;
  GBlender: TLinBlender = nil;
  GLock: TMultiReadExclusiveWriteSynchronizer = nil;

function Lin32DecodeExact(V: Double): Double;
begin
  if V <= 0.04045 then Result := V / 12.92
  else Result := Power((V + 0.055) / 1.055, 2.4);
end;

function Lin32EncodeExact(V: Double): Double;
begin
  if V <= 0.0031308 then Result := V * 12.92
  else Result := 1.055 * Power(V, 1 / 2.4) - 0.055;
end;

(* ---- start20: publication of lazily built tables ----
   The writer fills a table, then LazyFullBarrier, then stores the
   pointer (release); a reader that loads a non-nil pointer calls
   LazyAcquire before it reads through it (acquire). On x86 / x86-64 the
   hardware keeps loads in order, so LazyAcquire is empty there (the load
   of the table depends on the load of the pointer, so the compiler cannot
   hoist it either); on ARM / AArch64 and other targets it is a full
   barrier. FPC: ReadWriteBarrier; Delphi: an interlocked operation, which
   is a full fence on every Delphi target. *)
procedure LazyFullBarrier;
{$IFNDEF FPC}
var
  Fence: Integer;
{$ENDIF}
begin
{$IFDEF FPC}
  ReadWriteBarrier;
{$ELSE}
  Fence := 0;
  AtomicCmpExchange(Fence, 0, 0);
{$ENDIF}
end;

procedure LazyAcquire; inline;
begin
{$IF not (defined(CPUX86) or defined(CPUX64) or defined(CPUI386) or defined(CPUX86_64))}
  LazyFullBarrier;
{$IFEND}
end;
(* ---- end start20 ---- *)

(* start20: both tables, once, under a lock; each is filled before its
   pointer is published *)
procedure BuildTables;
var
  I: Integer;
  D: PLin32DecTab;
  E: PLin32EncTab;
begin
  GTabLock.BeginWrite;
  try
    if GEncP = nil then
    begin
      New(E);
      for I := 0 to EncN do E^[I] := Lin32EncodeExact(I / EncN);
      LazyFullBarrier; (* release: the table before its pointer *)
      GEncP := E;
    end;
    if GDecP = nil then
    begin
      New(D);
      for I := 0 to 65535 do D^[I] := Lin32DecodeExact(I / 65535);
      LazyFullBarrier; (* release *)
      GDecP := D;
    end;
  finally
    GTabLock.EndWrite;
  end;
end;

function DecTab: PLin32DecTab;
begin
  Result := GDecP;
  if Result = nil then
  begin
    BuildTables; (* under the lock: its release is the acquire here *)
    Result := GDecP;
  end
  else
    LazyAcquire;
end;

function EncTab: PLin32EncTab;
begin
  Result := GEncP;
  if Result = nil then
  begin
    BuildTables;
    Result := GEncP;
  end
  else
    LazyAcquire;
end;

function Lin32Dec16(V: Word): Double;
begin
  Result := DecTab^[V];
end;

function Lin32Decode(V: Double): Double;
var
  I: Integer;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else
  begin
    I := Round(V * 65535);
    (* only 8-bit and 16-bit values reach here; anything else is exact *)
    if Abs(I - V * 65535) < 1e-6 then Result := DecTab^[I]
    else Result := Lin32DecodeExact(V);
  end;
end;

function Lin32Encode(V: Double): Double;
var
  F: Double;
  I: Integer;
  E: PLin32EncTab;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if V <= 0.0031308 then Result := V * 12.92
  else
  begin
    F := V * EncN;
    I := Trunc(F);
    if I >= EncN then Result := 1
    else
    begin
      E := EncTab; (* start20 *)
      Result := E^[I] + (E^[I + 1] - E^[I]) * (F - I);
    end;
  end;
end;

function Lin32Enc16(V: Double): Word;
var
  E: Double;
begin
  E := Lin32Encode(V) * 65535;
  if E <= 0 then Result := 0
  else if E >= 65535 then Result := 65535
  else Result := Round(E);
end;

{ TLinBlender }

constructor TLinBlender.Create;
begin
  inherited Create;
  Space := wsLinear;
  Scale := 1; (* compose2 *)
end;

procedure TLinBlender.ToSpace(R, G, B: Double; out V: TWsVec);
begin
  V[0] := Lin32Decode(R);
  V[1] := Lin32Decode(G);
  V[2] := Lin32Decode(B);
  V[3] := 0;
end;

procedure TLinBlender.FromSpace(const V: TWsVec; out R, G, B: Double);
begin
  R := Lin32Encode(V[0]);
  G := Lin32Encode(V[1]);
  B := Lin32Encode(V[2]);
end;

function TLinBlender.Channels: Integer;
begin
  Result := 3;
end;

procedure TLinBlender.BlendVec(const D, S: TWsVec; Mode: TBlendMode; out Res: TWsVec);
var
  Cb, Cs, Cr: TBlendRGB;
begin
  Cb.R := D[0];
  Cb.G := D[1];
  Cb.B := D[2];
  Cs.R := S[0];
  Cs.G := S[1];
  Cs.B := S[2];
  (* ---- compose2 ---- the true values (HDR) *)
  if Scale > 1 then
  begin
    Cb.R := Cb.R * Scale;
    Cb.G := Cb.G * Scale;
    Cb.B := Cb.B * Scale;
    Cs.R := Cs.R * Scale;
    Cs.G := Cs.G * Scale;
    Cs.B := Cs.B * Scale;
  end;
  BlendRGBF(Mode, Cb, Cs, Cr);
  if Scale > 1 then
  begin
    Cr.R := Cr.R / Scale;
    Cr.G := Cr.G / Scale;
    Cr.B := Cr.B / Scale;
  end;
  (* ---- end compose2 ---- *)
  Res[0] := Cr.R;
  Res[1] := Cr.G;
  Res[2] := Cr.B;
  Res[3] := 0;
end;

function Lin32Unmatte16(var C: TBytes; const A: TBytes; N: Integer): Boolean;
begin
  Result := Lin32Unmatte16(C, A, N, 1);
end;

function Lin32Unmatte16(var C: TBytes; const A: TBytes; N: Integer; Scale: Double): Boolean;
var
  I, Av, Cv: Integer;
  V: Double;
begin
  if Scale < 1 then Scale := 1; (* compose2 *)
  Result := (Length(C) >= N * 2) and (Length(A) >= N * 2);
  if not Result then Exit;
  for I := 0 to N - 1 do
  begin
    Av := (Integer(A[I * 2]) shl 8) or A[I * 2 + 1];
    if (Av = 0) or (Av = 65535) then Continue;
    Cv := (Integer(C[I * 2]) shl 8) or C[I * 2 + 1];
    V := (Cv - (65535 - Av) / Scale) / Av * 65535; (* compose2: / Scale *)
    if V <= 0 then Cv := 0 else if V >= 65535 then Cv := 65535 else Cv := Round(V);
    C[I * 2] := Cv shr 8;
    C[I * 2 + 1] := Cv and $FF;
  end;
end;

function Lin32Blender: TLinBlender;
begin
  if GBlender = nil then
  begin
    GLock.BeginWrite;
    try
      if GBlender = nil then GBlender := TLinBlender.Create;
    finally
      GLock.EndWrite;
    end;
  end;
  Result := GBlender;
end;

(* ---- compose2 ---- *)
var
  GScaled: array[0..16] of TLinBlender;
  GShow: array[0..16] of PLin32Show;

function ScaleIndex(Scale: Double): Integer;
begin
  Result := 0;
  while (Result < 16) and (Power(2, Result) < Scale - 1e-9) do Inc(Result);
end;

function Lin32ScaleFor(V: Double): Double;
begin
  if not (V > 1) then Result := 1
  else Result := Power(2, ScaleIndex(V));
end;

function Lin32DocScale(Doc: TImgDocument): Double;
begin
  if (Doc = nil) or not (Doc.LinearScale > 1) then Result := 1
  else Result := Doc.LinearScale;
end;

function Lin32BlenderScaled(Scale: Double): TLinBlender;
var
  I: Integer;
begin
  I := ScaleIndex(Scale);
  if I = 0 then
  begin
    Result := Lin32Blender;
    Exit;
  end;
  if GScaled[I] = nil then
  begin
    GLock.BeginWrite;
    try
      if GScaled[I] = nil then
      begin
        Result := TLinBlender.Create;
        Result.Scale := Power(2, I);
        GScaled[I] := Result;
      end;
    finally
      GLock.EndWrite;
    end;
  end;
  Result := GScaled[I];
end;

function Lin32BlenderFor(Doc: TImgDocument): TLinBlender;
begin
  Result := Lin32BlenderScaled(Lin32DocScale(Doc));
end;

function Lin32Show16(V: Word; Scale: Double): Word;
begin
  if not (Scale > 1) then Result := V
  else Result := Lin32Enc16(DecTab^[V] * Scale);
end;

function Lin32ShowTable(Scale: Double): PLin32Show;
var
  I, K: Integer;
  T: PLin32Show;
begin
  K := ScaleIndex(Scale);
  if GShow[K] = nil then
  begin
    GLock.BeginWrite;
    try
      if GShow[K] = nil then
      begin
        New(T);
        for I := 0 to 65535 do
          T^[I] := (2 * Integer(Lin32Show16(I, Power(2, K))) + 257) div 514;
        GShow[K] := T;
      end;
    finally
      GLock.EndWrite;
    end;
  end;
  Result := GShow[K];
end;

(* .fxp chunk 'HDRS': version byte 1, then the scale's power of 2 (byte) *)
procedure SaveHdrChunk(Doc: TImgDocument; Data: TStream);
var
  B: array[0..1] of Byte;
begin
  if Lin32DocScale(Doc) <= 1 then Exit;
  B[0] := 1;
  B[1] := ScaleIndex(Lin32DocScale(Doc));
  Data.WriteBuffer(B, 2);
end;

procedure LoadHdrChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
begin
  if (Len < 2) or (Data[Ofs] < 1) or (Data[Ofs + 1] > 16) then Exit;
  Doc.LinearScale := Power(2, Data[Ofs + 1]);
end;

procedure FreeScaled;
var
  I: Integer;
begin
  for I := 0 to 16 do
  begin
    FreeAndNil(GScaled[I]);
    if GShow[I] <> nil then Dispose(GShow[I]);
    GShow[I] := nil;
  end;
end;
(* ---- end compose2 ---- *)

initialization
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;
  GTabLock := TMultiReadExclusiveWriteSynchronizer.Create; (* start20: tables on first use *)
  RegisterFxpChunk('HDRS', SaveHdrChunk, LoadHdrChunk); (* compose2 *)

finalization
  FreeScaled; (* compose2 *)
  FreeAndNil(GBlender);
  FreeAndNil(GLock);
  if GDecP <> nil then Dispose(GDecP); (* start20 *)
  if GEncP <> nil then Dispose(GEncP);
  FreeAndNil(GTabLock);

end.
