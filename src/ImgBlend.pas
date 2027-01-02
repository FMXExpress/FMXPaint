unit ImgBlend;

(*
  FMXPaint - blend mode mathematics, in one place.

  Every blend mode of ImgCore.TBlendMode is defined here on normalised
  values (0..1, Double), following the separable and non-separable blend
  functions of the PDF blend-mode specification (ISO 32000-1, 11.3.5) and
  the W3C Compositing and Blending Level 1 recommendation, with the few
  points where Photoshop's own results are known to differ from the letter
  of those specs (the same choices psd-tools pins against Photoshop):
    - Color Dodge / Color Burn keep the backdrop special cases
      (Cb = 0 dodges to 0, Cb = 1 burns to 1);
    - Vivid Light lets the source extremes win (Cs = 0 -> 0, Cs = 1 -> 1);
    - Hard Mix: 1 where Cb + Cs > 1, and where Cb + Cs = 1 exactly only if
      Cb > 0.5;
    - Divide: Cb / Cs clipped to 1 (0 / 0 = 0, x / 0 = 1);
    - Darker / Lighter Color pick the whole source or backdrop colour by
      the luminosity Lum = 0.3 R + 0.59 G + 0.11 B;
    - Hue, Saturation, Color, Luminosity use W3C SetLum / SetSat / ClipColor.
  Dissolve is not a colour function: a pixel of the source is drawn fully
  (as Normal, alpha 1) where a deterministic per-pixel hash of its document
  position is below its alpha, and not at all elsewhere (DissolveKeep).
  Pass Through is for groups only and behaves as Normal for a single layer.

  The compositors call:
    BlendRGBF   on doubles: any bit depth (the 16-bit compositor uses it);
    BlendRGB8   on bytes: lookup tables for the separable modes added after
                Color Burn, the float path for the non-separable ones.
  The modes up to Color Burn keep their original integer formulas in
  ImgCore.BlendPixel (bit-exact with older builds); BlendSepF gives the
  same functions in floating point for reference and for 16 bits.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math, ImgCore;

type
  TBlendRGB = record
    R, G, B: Double;
  end;

const
  (* Photoshop's menu order, with group separators marked by bmNormal
     entries in BlendMenuSep *)
  BlendMenuCount = 28;
  BlendMenuOrder: array[0..BlendMenuCount - 1] of TBlendMode = (
    bmPassThrough,
    bmNormal, bmDissolve,
    bmDarken, bmMultiply, bmColorBurn, bmLinearBurn, bmDarkerColor,
    bmLighten, bmScreen, bmColorDodge, bmAdd, bmLighterColor,
    bmOverlay, bmSoftLight, bmHardLight, bmVividLight, bmLinearLight, bmPinLight, bmHardMix,
    bmDifference, bmExclusion, bmSubtract, bmDivide,
    bmHue, bmSaturation, bmColor, bmLuminosity);

(* True for the modes that work channel by channel *)
function BlendIsSeparable(M: TBlendMode): Boolean;
(* the separable blend function B(Cb, Cs) on 0..1 values; non-separable
   modes return Cs *)
function BlendSepF(M: TBlendMode; Cb, Cs: Double): Double;
(* the blend function of any mode on a whole colour (0..1) *)
procedure BlendRGBF(M: TBlendMode; const Cb, Cs: TBlendRGB; out Res: TBlendRGB);
(* the same on 0..255 channels, rounded; the modes after Color Burn *)
procedure BlendRGB8(M: TBlendMode; DR, DG, DB, SR, SG, SB: Integer; out R, G, B: Integer);
(* the same on 0..65535 channels (any mode) *)
procedure BlendRGB16(M: TBlendMode; DR, DG, DB, SR, SG, SB: Integer; out R, G, B: Integer);
(* modes whose 8-bit result comes from this unit (not ImgCore's integer formulas) *)
function BlendIsExtended(M: TBlendMode): Boolean; inline;

(* Dissolve: 0..254, a fixed hash of the document position *)
function DissolveHash(X, Y: Integer): Integer; inline;
(* draw the source pixel at (X, Y) with alpha A (0..255)? *)
function DissolveKeep(X, Y, A: Integer): Boolean; inline;
function DissolveKeep16(X, Y, A16: Integer): Boolean; inline;

(* W3C helpers, exposed for tests *)
function BlendLum(const C: TBlendRGB): Double;
function BlendSetLum(const C: TBlendRGB; L: Double): TBlendRGB;
function BlendSetSat(const C: TBlendRGB; S: Double): TBlendRGB;

implementation

function BlendIsExtended(M: TBlendMode): Boolean;
begin
  Result := (Ord(M) > Ord(bmColorBurn)) and (M <> bmDissolve) and (M <> bmPassThrough);
end;

function BlendIsSeparable(M: TBlendMode): Boolean;
begin
  case M of
    bmHue, bmSaturation, bmColor, bmLuminosity, bmDarkerColor, bmLighterColor: Result := False;
  else
    Result := True;
  end;
end;

function Clamp01(V: Double): Double; inline;
begin
  if V < 0 then Result := 0
  else if V > 1 then Result := 1
  else Result := V;
end;

function BlendSepF(M: TBlendMode; Cb, Cs: Double): Double;
const
  Eps = 1e-12;
var
  D, T: Double;
begin
  case M of
    bmMultiply: Result := Cb * Cs;
    bmScreen: Result := Cb + Cs - Cb * Cs;
    bmOverlay: (* HardLight(Cs, Cb) *)
      if Cb <= 0.5 then Result := Cs * 2 * Cb
      else
      begin
        T := 2 * Cb - 1;
        Result := Cs + T - Cs * T;
      end;
    bmDarken: Result := Min(Cb, Cs);
    bmLighten: Result := Max(Cb, Cs);
    bmDifference: Result := Abs(Cb - Cs);
    bmAdd: Result := Min(1.0, Cb + Cs);
    bmSubtract: Result := Max(0.0, Cb - Cs);
    bmColorDodge:
      if Cb <= 0 then Result := 0
      else if Cs >= 1 then Result := 1
      else Result := Min(1.0, Cb / (1 - Cs));
    bmColorBurn:
      if Cb >= 1 then Result := 1
      else if Cs <= 0 then Result := 0
      else Result := 1 - Min(1.0, (1 - Cb) / Cs);
    bmSoftLight:
      begin
        if Cs <= 0.5 then
          Result := Cb - (1 - 2 * Cs) * Cb * (1 - Cb)
        else
        begin
          if Cb <= 0.25 then D := ((16 * Cb - 12) * Cb + 4) * Cb
          else D := Sqrt(Cb);
          Result := Cb + (2 * Cs - 1) * (D - Cb);
        end;
      end;
    bmHardLight:
      if Cs <= 0.5 then Result := Cb * 2 * Cs
      else
      begin
        T := 2 * Cs - 1;
        Result := Cb + T - Cb * T;
      end;
    bmVividLight:
      if Cs <= 0 then Result := 0
      else if Cs >= 1 then Result := 1
      else if Cs <= 0.5 then Result := 1 - Min(1.0, (1 - Cb) / (2 * Cs))
      else Result := Min(1.0, Cb / (2 * (1 - Cs)));
    bmLinearLight: Result := Clamp01(Cb + 2 * Cs - 1);
    bmPinLight:
      if Cs <= 0.5 then Result := Min(Cb, 2 * Cs)
      else Result := Max(Cb, 2 * Cs - 1);
    bmHardMix:
      begin
        T := Cb + Cs;
        if (T > 1 + Eps) or ((Abs(T - 1) <= Eps) and (Cb > 0.5)) then Result := 1
        else Result := 0;
      end;
    bmExclusion: Result := Cb + Cs - 2 * Cb * Cs;
    bmDivide:
      if Cs <= 0 then
      begin
        if Cb <= 0 then Result := 0 else Result := 1;
      end
      else Result := Min(1.0, Cb / Cs);
    bmLinearBurn: Result := Max(0.0, Cb + Cs - 1);
  else
    Result := Cs;
  end;
end;

(* ---------- non-separable helpers (W3C) ---------- *)

function BlendLum(const C: TBlendRGB): Double;
begin
  Result := 0.3 * C.R + 0.59 * C.G + 0.11 * C.B;
end;

function ClipColor(const C: TBlendRGB): TBlendRGB;
var
  L, N, X: Double;
begin
  Result := C;
  L := BlendLum(C);
  N := Min(C.R, Min(C.G, C.B));
  X := Max(C.R, Max(C.G, C.B));
  if N < 0 then
  begin
    if L - N > 1e-12 then
    begin
      Result.R := L + (Result.R - L) * L / (L - N);
      Result.G := L + (Result.G - L) * L / (L - N);
      Result.B := L + (Result.B - L) * L / (L - N);
    end;
  end;
  if X > 1 then
  begin
    if X - L > 1e-12 then
    begin
      Result.R := L + (Result.R - L) * (1 - L) / (X - L);
      Result.G := L + (Result.G - L) * (1 - L) / (X - L);
      Result.B := L + (Result.B - L) * (1 - L) / (X - L);
    end;
  end;
  Result.R := Clamp01(Result.R);
  Result.G := Clamp01(Result.G);
  Result.B := Clamp01(Result.B);
end;

function BlendSetLum(const C: TBlendRGB; L: Double): TBlendRGB;
var
  D: Double;
begin
  D := L - BlendLum(C);
  Result.R := C.R + D;
  Result.G := C.G + D;
  Result.B := C.B + D;
  Result := ClipColor(Result);
end;

function Sat(const C: TBlendRGB): Double;
begin
  Result := Max(C.R, Max(C.G, C.B)) - Min(C.R, Min(C.G, C.B));
end;

function BlendSetSat(const C: TBlendRGB; S: Double): TBlendRGB;
var
  V: array[0..2] of Double;
  Mx, Mn, Md, I: Integer;
begin
  V[0] := C.R; V[1] := C.G; V[2] := C.B;
  (* order: Mx = index of max, Mn = index of min, Md the other (ties: the
     first of equal values is the max / the last the min, as W3C) *)
  Mx := 0;
  for I := 1 to 2 do if V[I] > V[Mx] then Mx := I;
  Mn := 2;
  for I := 1 downto 0 do if V[I] < V[Mn] then Mn := I;
  if Mn = Mx then
  begin
    Result.R := 0; Result.G := 0; Result.B := 0;
    Exit;
  end;
  Md := 3 - Mx - Mn;
  if V[Mx] > V[Mn] then
  begin
    V[Md] := (V[Md] - V[Mn]) * S / (V[Mx] - V[Mn]);
    V[Mx] := S;
  end
  else
  begin
    V[Md] := 0;
    V[Mx] := 0;
  end;
  V[Mn] := 0;
  Result.R := V[0]; Result.G := V[1]; Result.B := V[2];
end;

procedure BlendRGBF(M: TBlendMode; const Cb, Cs: TBlendRGB; out Res: TBlendRGB);
begin
  case M of
    bmHue: Res := BlendSetLum(BlendSetSat(Cs, Sat(Cb)), BlendLum(Cb));
    bmSaturation: Res := BlendSetLum(BlendSetSat(Cb, Sat(Cs)), BlendLum(Cb));
    bmColor: Res := BlendSetLum(Cs, BlendLum(Cb));
    bmLuminosity: Res := BlendSetLum(Cb, BlendLum(Cs));
    bmDarkerColor:
      if BlendLum(Cs) < BlendLum(Cb) then Res := Cs else Res := Cb;
    bmLighterColor:
      if BlendLum(Cs) > BlendLum(Cb) then Res := Cs else Res := Cb;
  else
    Res.R := BlendSepF(M, Cb.R, Cs.R);
    Res.G := BlendSepF(M, Cb.G, Cs.G);
    Res.B := BlendSepF(M, Cb.B, Cs.B);
  end;
end;

(* ---------- 8-bit lookup tables for the separable extended modes ---------- *)

type
  TBlendLut = array[0..65535] of Byte;
  PBlendLut = ^TBlendLut;

var
  GLuts: array[TBlendMode] of PBlendLut;
  (* start20: each table is built on first use, not at start-up; GLutDone
     marks the modes looked at (those without a table stay nil) *)
  GLutDone: array[TBlendMode] of Boolean;
  GLutLock: TMultiReadExclusiveWriteSynchronizer = nil;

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

(* start20: builds the table of one mode (once, under a lock) and returns
   it, nil when the mode has none. The table is filled, then published
   with a release barrier (see LazyFullBarrier); GLutDone[M] is set after
   the pointer, behind another barrier. *)
function BuildLut(M: TBlendMode): PBlendLut;
var
  D, S: Integer;
  L: PBlendLut;
begin
  GLutLock.BeginWrite;
  try
    if not GLutDone[M] then
    begin
      if BlendIsExtended(M) and BlendIsSeparable(M) then
      begin
        New(L);
        for D := 0 to 255 do
          for S := 0 to 255 do
            L^[D shl 8 or S] := Trunc(BlendSepF(M, D / 255, S / 255) * 255 + 0.5);
        (* Hard Mix: the exact integer rule (no float ties) *)
        if M = bmHardMix then
          for D := 0 to 255 do
            for S := 0 to 255 do
              if (D + S > 255) or ((D + S = 255) and (D >= 128)) then L^[D shl 8 or S] := 255
              else L^[D shl 8 or S] := 0;
        LazyFullBarrier; (* release: the table before its pointer *)
        GLuts[M] := L;
      end;
      LazyFullBarrier; (* the pointer before the flag *)
      GLutDone[M] := True;
    end;
    Result := GLuts[M];
  finally
    GLutLock.EndWrite;
  end;
end;

(* start20: the table of M when GLuts[M] was read as nil: after the flag
   is seen (acquire), the pointer is read again; else it is built *)
function LutSlow(M: TBlendMode): PBlendLut;
begin
  if GLutDone[M] then
  begin
    LazyAcquire; (* the flag before the pointer and the table *)
    Result := GLuts[M];
  end
  else
    Result := BuildLut(M);
end;

procedure FreeLuts;
var
  M: TBlendMode;
begin
  for M := Low(TBlendMode) to High(TBlendMode) do
    if GLuts[M] <> nil then
    begin
      Dispose(GLuts[M]);
      GLuts[M] := nil;
    end;
end;

procedure BlendRGB8(M: TBlendMode; DR, DG, DB, SR, SG, SB: Integer; out R, G, B: Integer);
var
  L: PBlendLut;
  Cb, Cs, Res: TBlendRGB;
begin
  L := GLuts[M]; (* start20: published table, see LazyFullBarrier *)
  if L = nil then L := LutSlow(M) else LazyAcquire;
  if L <> nil then
  begin
    R := L^[DR shl 8 or SR];
    G := L^[DG shl 8 or SG];
    B := L^[DB shl 8 or SB];
    Exit;
  end;
  Cb.R := DR / 255; Cb.G := DG / 255; Cb.B := DB / 255;
  Cs.R := SR / 255; Cs.G := SG / 255; Cs.B := SB / 255;
  BlendRGBF(M, Cb, Cs, Res);
  R := Trunc(Clamp01(Res.R) * 255 + 0.5);
  G := Trunc(Clamp01(Res.G) * 255 + 0.5);
  B := Trunc(Clamp01(Res.B) * 255 + 0.5);
end;

procedure BlendRGB16(M: TBlendMode; DR, DG, DB, SR, SG, SB: Integer; out R, G, B: Integer);
var
  Cb, Cs, Res: TBlendRGB;
  T: Integer;
begin
  if M = bmHardMix then
  begin
    (* exact integer rule, as at 8 bits *)
    T := DR + SR;
    if (T > 65535) or ((T = 65535) and (DR >= 32768)) then R := 65535 else R := 0;
    T := DG + SG;
    if (T > 65535) or ((T = 65535) and (DG >= 32768)) then G := 65535 else G := 0;
    T := DB + SB;
    if (T > 65535) or ((T = 65535) and (DB >= 32768)) then B := 65535 else B := 0;
    Exit;
  end;
  Cb.R := DR / 65535; Cb.G := DG / 65535; Cb.B := DB / 65535;
  Cs.R := SR / 65535; Cs.G := SG / 65535; Cs.B := SB / 65535;
  BlendRGBF(M, Cb, Cs, Res);
  R := Trunc(Clamp01(Res.R) * 65535 + 0.5);
  G := Trunc(Clamp01(Res.G) * 65535 + 0.5);
  B := Trunc(Clamp01(Res.B) * 65535 + 0.5);
end;

(* ---------- dissolve ---------- *)

function DissolveHash(X, Y: Integer): Integer;
var
  H: Cardinal;
begin
  H := Cardinal(X) * 73856093 xor Cardinal(Y) * 19349663;
  H := (H xor (H shr 13)) * 1274126177;
  H := H xor (H shr 16);
  Result := Integer(H mod 255);
end;

function DissolveKeep(X, Y, A: Integer): Boolean;
begin
  Result := DissolveHash(X, Y) < A;
end;

function DissolveKeep16(X, Y, A16: Integer): Boolean;
begin
  Result := DissolveHash(X, Y) * 257 < A16;
end;

initialization
  GLutLock := TMultiReadExclusiveWriteSynchronizer.Create; (* start20: tables on first use *)

finalization
  FreeLuts;
  FreeAndNil(GLutLock);

end.
