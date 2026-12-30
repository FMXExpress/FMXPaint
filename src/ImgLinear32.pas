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

  Values above 1 (HDR) are not kept: the 16-bit pixels hold 0..1 (clipped
  on open), and a 32-bit document is saved as a 16-bit PSD whose FXPD
  block marks it linear, so FMXPaint opens it in this working space
  again. Layer effects' soft edges still mix in sRGB values.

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
  end;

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
function Lin32Unmatte16(var C: TBytes; const A: TBytes; N: Integer): Boolean;
(* the blender (created once; do not free) *)
function Lin32Blender: TLinBlender;

implementation

uses
  ImgBlend;

const
  EncN = 65536;

var
  GDec: array[0..65535] of Double;
  GEnc: array[0..EncN] of Double;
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

procedure BuildTables;
var
  I: Integer;
begin
  for I := 0 to 65535 do GDec[I] := Lin32DecodeExact(I / 65535);
  for I := 0 to EncN do GEnc[I] := Lin32EncodeExact(I / EncN);
end;

function Lin32Dec16(V: Word): Double;
begin
  Result := GDec[V];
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
    if Abs(I - V * 65535) < 1e-6 then Result := GDec[I]
    else Result := Lin32DecodeExact(V);
  end;
end;

function Lin32Encode(V: Double): Double;
var
  F: Double;
  I: Integer;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if V <= 0.0031308 then Result := V * 12.92
  else
  begin
    F := V * EncN;
    I := Trunc(F);
    if I >= EncN then Result := 1
    else Result := GEnc[I] + (GEnc[I + 1] - GEnc[I]) * (F - I);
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
  BlendRGBF(Mode, Cb, Cs, Cr);
  Res[0] := Cr.R;
  Res[1] := Cr.G;
  Res[2] := Cr.B;
  Res[3] := 0;
end;

function Lin32Unmatte16(var C: TBytes; const A: TBytes; N: Integer): Boolean;
var
  I, Av, Cv: Integer;
  V: Double;
begin
  Result := (Length(C) >= N * 2) and (Length(A) >= N * 2);
  if not Result then Exit;
  for I := 0 to N - 1 do
  begin
    Av := (Integer(A[I * 2]) shl 8) or A[I * 2 + 1];
    if (Av = 0) or (Av = 65535) then Continue;
    Cv := (Integer(C[I * 2]) shl 8) or C[I * 2 + 1];
    V := (Cv - (65535 - Av)) / Av * 65535;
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

initialization
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;
  BuildTables;

finalization
  FreeAndNil(GBlender);
  FreeAndNil(GLock);

end.
