unit ImgLabStore;

(*
  FMXPaint - Lab pixel storage for the compositors (lab12).

  A document whose working space is Lab (TImgDocument.LabBlend) is
  composited with Lab colours in its buffers: the L, a and b values a layer
  leaves are what the next layer, adjustment or group sees, and the result
  is turned into RGB once, for display and export. Colours outside the sRGB
  gamut therefore survive between layers (before, every buffer was RGB, so
  each step of the stack clipped them), as in Photoshop, whose Lab file
  keeps Lab pixels.

  Storage: the RGB fields of a TPixel / TPixel16 hold L, a, b in
  ImgWorkSpace's 0..1 encoding (L / 100, a / 256 + 0.5, b / 256 + 0.5)
  times 255 / 65535; alpha is alpha. 8-bit buffers keep 8 bits a channel,
  as Photoshop keeps an 8-bit Lab document.

  The layers themselves stay RGB (painting, filters and files work on
  them); a layer's pixels become Lab where they are blended. lab13: a layer
  read from a Lab file keeps the file's own L, a, b next to its pixels
  (ImgLabPlane); the compositors blend those where the pixels are
  unchanged, so a colour outside sRGB is not clipped on open. The
  compositors (ImgLayers, ImgLayersHi) composite natively in Lab:
    - plain layers in every mode (the modes Photoshop does not offer in Lab
      blend in RGB per pixel, as before), with mask, opacity and fill;
    - isolated and Pass Through groups;
    - clipping groups on a plain layer or an isolated group;
    - the adjustments ImgWorkSpaceAdj applies in Lab (Curves, Levels with
      their L, a, b records, Invert, Posterize, Threshold), also as the
      base of a clipping group.
  Anything else (layer effects, knockouts, Advanced Blending's channels,
  special fills, text gamma, artboards, adjustments that work in RGB, ...)
  is drawn by the RGB code on an RGB copy of the buffer; only the pixels it
  changed are written back, so the rest keep their Lab values ("detour").

  LabStoreOn switches it (tests compare against the RGB storage).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, ImgCore, ImgHiBit;

var
  LabStoreOn: Boolean = True;

(* the document composites with Lab buffers *)
function LabStoreFor(Doc: TImgDocument): Boolean;

(* ---- 8 bits ---- *)
procedure LabPxFromRgb8(var P: TPixel);
procedure LabPxToRgb8(var P: TPixel);
procedure LabRasterFromRgb8(R: TRaster);
procedure LabRasterToRgb8(R: TRaster);
(* Lab := Lab where After (RGB) differs from Before (RGB, the RGB copy of
   Lab the RGB code started from) *)
procedure LabWriteBack8(Lab, Before, After: TRaster);
(* Src onto Buf (Lab; covers CR); Src's pixel (0,0) at document (SL, ST);
   SrcLab: Src holds Lab, else RGB *)
procedure LabBlendLayer8(Buf: TRaster; const CR: TIntRect; Src: TRaster; SL, ST: Integer;
  SrcLab: Boolean; Mode: TBlendMode; Opacity: Byte; M: TLayerMask);
(* Pass Through: Buf := Buf mixed with T (both Lab, cover CR) *)
procedure LabMixPass8(Buf, T: TRaster; const CR: TIntRect; Opacity: Byte; M: TLayerMask);

(* ---- 16 bits ---- *)
procedure LabPxFromRgb16(var P: TPixel16);
procedure LabPxToRgb16(var P: TPixel16);
procedure LabRasterFromRgb16(R: TRaster16);
procedure LabRasterToRgb16(R: TRaster16);
procedure LabWriteBack16(Lab, Before, After: TRaster16);
(* one source pixel S (Lab when SrcLab) onto D (Lab), coverage 0..65535,
   at document (X, Y) *)
procedure LabMixPixel16(var D: TPixel16; const S: TPixel16; SrcLab: Boolean; Mode: TBlendMode;
  Cov, X, Y: Integer);
procedure LabMixPass16(Buf, T: TRaster16; const CR: TIntRect; Opacity: Byte; M: TLayerMask);

(* ---- adjustments ---- *)
(* the kernel of O in Lab, or nil (then O works in RGB); free with
   LabAdjustFree *)
function LabAdjustNew(Doc: TImgDocument; O: TImgObject): Pointer;
procedure LabAdjustFree(K: Pointer);
(* Buf (Lab; pixel (0,0) at document (L, T)) adjusted through O's mask,
   opacity and blend mode *)
procedure LabAdjust8(K: Pointer; O: TImgObject; Buf: TRaster; L, T: Integer);
procedure LabAdjust16(K: Pointer; O: TImgObject; Buf: TRaster16; L, T: Integer);
(* the kernel alone, at full strength (alpha untouched) *)
procedure LabAdjustRaw8(K: Pointer; Buf: TRaster);
procedure LabAdjustRaw16(K: Pointer; Buf: TRaster16);
(* Buf := Buf mixed with its adjusted copy Adj by O's mask, opacity, mode *)
procedure LabAdjustBack8(O: TImgObject; Buf, Adj: TRaster; L, T: Integer);
procedure LabAdjustBack16(O: TImgObject; Buf, Adj: TRaster16; L, T: Integer);

implementation

uses
  ImgWorkSpace, ImgWorkSpaceAdj, ImgBlendOpts, ImgAdjust, ImgBlend,
  ImgLabAdjX; (* lab15 *)

var
  GLabWs: TWsBlender = nil;

function Lab: TWsBlender;
begin
  if GLabWs = nil then GLabWs := WsBlenderOf(wsLab, nil);
  Result := GLabWs;
end;

function LabStoreFor(Doc: TImgDocument): Boolean;
begin
  (* lab14: knockouts too (ImgLayers / ImgLayersHi draw them in Lab) *)
  Result := LabStoreOn and (Doc <> nil) and Doc.LabBlend and not Doc.CmykBlend and
    (Doc.Count > 0);
  if Result then Lab; (* built before the bands *)
end;

function C01(V: Double): Double;
begin
  if V < 0 then Result := 0 else if V > 1 then Result := 1 else Result := V;
end;

function Q8(V: Double): Byte;
begin
  if V <= 0 then Result := 0 else if V >= 1 then Result := 255 else Result := Round(V * 255);
end;

function Q16(V: Double): Word;
begin
  if V <= 0 then Result := 0 else if V >= 1 then Result := 65535 else Result := Round(V * 65535);
end;

(* the modes mixed in Lab (else per pixel in RGB, as ImgWorkSpace) *)
function LabNativeMode(Mode: TBlendMode): Boolean;
begin
  Result := (Mode = bmNormal) or (Mode = bmPassThrough) or
    ((Mode <> bmDissolve) and WsModeAvailable(wsLab, Mode));
end;

function IsNormal(Mode: TBlendMode): Boolean;
begin
  Result := (Mode = bmNormal) or (Mode = bmPassThrough);
end;

(* the blend colour of Mode for D, S (ImgWorkSpace's Lab rules). Codes: 8
   bits, where Photoshop applies the separable formulas to the 0..255 codes
   of each channel like any 8-bit channel (a and b: 128 = 0 is then just
   above the middle, e.g. Overlay's screen half); the hue modes work on the
   a, b plane around 0 *)
procedure BlendLab(const D, S: TWsVec; Mode: TBlendMode; Codes: Boolean; out Bl: TWsVec);
const
  K = 256 / 255;
var
  D2, S2: TWsVec;
begin
  if not Codes or (Mode = bmHue) or (Mode = bmSaturation) or (Mode = bmColor) or
    (Mode = bmLuminosity) then
  begin
    Lab.BlendVec(D, S, Mode, Bl);
    Exit;
  end;
  D2 := D;
  S2 := S;
  D2[1] := D[1] * K;
  D2[2] := D[2] * K;
  S2[1] := S[1] * K;
  S2[2] := S[2] * K;
  Lab.BlendVec(D2, S2, Mode, Bl);
  Bl[1] := Bl[1] / K;
  Bl[2] := Bl[2] / K;
end;

(* the mix of ImgWorkSpace's TWsBlender (BlendX), on Lab values: D (with
   alpha DA) := S (alpha Sw, coverage included) over D by Mode *)
procedure MixVec(var DV: TWsVec; var DA: Double; const SV: TWsVec; Sw: Double; Mode: TBlendMode;
  Codes: Boolean);
var
  Bl, Res: TWsVec;
  I: Integer;
  Dw, Ow: Double;
begin
  Dw := DA;
  if IsNormal(Mode) then
  begin
    if (Sw >= 1) or (Dw <= 0) then
    begin
      DV := SV;
      if Dw <= 0 then DA := Sw else DA := 1;
      Exit;
    end;
  end
  else if Dw <= 0 then
  begin
    DV := SV;
    DA := Sw;
    Exit;
  end;
  if IsNormal(Mode) then Bl := SV
  else
  begin
    BlendLab(DV, SV, Mode, Codes, Bl);
    for I := 0 to 2 do Bl[I] := SV[I] + (Bl[I] - SV[I]) * Dw;
  end;
  if Dw >= 1 then
  begin
    for I := 0 to 2 do Res[I] := DV[I] + (Bl[I] - DV[I]) * Sw;
    Ow := 1;
  end
  else
  begin
    Ow := Sw + Dw * (1 - Sw);
    for I := 0 to 2 do Res[I] := (Bl[I] * Sw + DV[I] * Dw * (1 - Sw)) / Ow;
  end;
  Res[3] := 0;
  DV := Res;
  DA := Ow;
end;

(* ====================================================================== *)
(* 8 bits                                                                  *)
(* ====================================================================== *)

(* 8 bits: Photoshop's own Lab codes (L * 2.55, a + 128, b + 128), so that
   the RGB a Lab file's pixels were read as goes back to the same codes *)
function QAb(V: Double): Byte;
begin
  V := V * 256;
  if V <= 0 then Result := 0 else if V >= 255 then Result := 255 else Result := Round(V);
end;

procedure Vec8(const P: TPixel; out V: TWsVec);
begin
  V[0] := P.R / 255;
  V[1] := P.G / 256;
  V[2] := P.B / 256;
  V[3] := 0;
end;

procedure PutVec8(var P: TPixel; const V: TWsVec);
begin
  P.R := Q8(V[0]);
  P.G := QAb(V[1]);
  P.B := QAb(V[2]);
end;

(* Lab codes -> RGB, cached (direct-mapped; the check covers key and value,
   so a slot another thread is writing reads as a miss) *)
type
  TRgbEntry = record
    Check: Cardinal;
    Rgb: Cardinal;
  end;

const
  CacheBits = 16;

var
  GToRgb: array[0..(1 shl CacheBits) - 1] of TRgbEntry;

function RgbCheck(Key, Rgb: Cardinal): Cardinal;
begin
  Result := ((Key + 1) * 2654435761) xor ((Rgb + 7) * 2246822519) xor $3C6EF372;
  if Result = 0 then Result := 1;
end;

procedure CodesToRgb8(LC, AC, BC: Byte; out R, G, B: Byte);
var
  Key, Slot, Rgb: Cardinal;
  E: TRgbEntry;
  V: TWsVec;
  RR, GG, BB: Double;
begin
  Key := (Cardinal(LC) shl 16) or (Cardinal(AC) shl 8) or BC;
  Slot := Key * Cardinal(2654435761); (* a Cardinal: wraps *)
  Slot := (Slot shr (32 - CacheBits)) and ((1 shl CacheBits) - 1);
  E := GToRgb[Slot];
  if (E.Rgb < $1000000) and (E.Check = RgbCheck(Key, E.Rgb)) then Rgb := E.Rgb
  else
  begin
    V[0] := LC / 255;
    V[1] := AC / 256;
    V[2] := BC / 256;
    V[3] := 0;
    Lab.FromSpaceQ(V, RR, GG, BB);
    Rgb := (Cardinal(Q8(RR)) shl 16) or (Cardinal(Q8(GG)) shl 8) or Q8(BB);
    E.Rgb := Rgb;
    E.Check := RgbCheck(Key, Rgb);
    GToRgb[Slot] := E;
  end;
  R := (Rgb shr 16) and $FF;
  G := (Rgb shr 8) and $FF;
  B := Rgb and $FF;
end;

procedure LabPxFromRgb8(var P: TPixel);
var
  V: TWsVec;
begin
  Lab.ToSpace8(P.R, P.G, P.B, V);
  PutVec8(P, V);
end;

procedure LabPxToRgb8(var P: TPixel);
var
  R, G, B: Byte;
begin
  CodesToRgb8(P.R, P.G, P.B, R, G, B);
  P.R := R;
  P.G := G;
  P.B := B;
end;

procedure LabRasterFromRgb8(R: TRaster);
var
  I: Integer;
  P: PPixel;
begin
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    LabPxFromRgb8(P^);
    Inc(P);
  end;
end;

procedure LabRasterToRgb8(R: TRaster);
var
  I: Integer;
  P: PPixel;
begin
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    LabPxToRgb8(P^);
    Inc(P);
  end;
end;

procedure LabWriteBack8(Lab, Before, After: TRaster);
var
  I: Integer;
  L, B, A: PPixel;
begin
  if Lab.Width * Lab.Height = 0 then Exit;
  L := Lab.PixelPtr(0, 0);
  B := Before.PixelPtr(0, 0);
  A := After.PixelPtr(0, 0);
  for I := 0 to Lab.Width * Lab.Height - 1 do
  begin
    if (A^.R <> B^.R) or (A^.G <> B^.G) or (A^.B <> B^.B) then
    begin
      L^ := A^;
      LabPxFromRgb8(L^);
    end
    else
      L^.A := A^.A;
    Inc(L);
    Inc(B);
    Inc(A);
  end;
end;

(* per pixel in RGB: the modes Lab does not mix *)
procedure RgbMix8(var D: TPixel; S: TPixel; SrcLab: Boolean; Mode: TBlendMode; Cov, X, Y: Integer);
var
  P, Q: TPixel;
begin
  if SrcLab then LabPxToRgb8(S);
  P := D;
  LabPxToRgb8(P);
  Q := P;
  BlendPixelAt(P, S, Mode, Cov, X, Y);
  if (P.R <> Q.R) or (P.G <> Q.G) or (P.B <> Q.B) then
  begin
    D := P;
    LabPxFromRgb8(D);
  end
  else
    D.A := P.A;
end;

procedure MixPixel8(var D: TPixel; const S: TPixel; SrcLab, Native: Boolean; Mode: TBlendMode;
  Cov, X, Y: Integer);
var
  SV, DV: TWsVec;
  Sw, DA: Double;
begin
  if not Native then
  begin
    RgbMix8(D, S, SrcLab, Mode, Cov, X, Y);
    Exit;
  end;
  Sw := S.A * Cov / (255.0 * 255.0);
  if Sw <= 0 then Exit;
  if SrcLab then Vec8(S, SV) else Lab.ToSpace8(S.R, S.G, S.B, SV);
  Vec8(D, DV);
  DA := D.A / 255;
  MixVec(DV, DA, SV, Sw, Mode, True);
  PutVec8(D, DV);
  D.A := Q8(DA);
end;

procedure LabBlendLayer8(Buf: TRaster; const CR: TIntRect; Src: TRaster; SL, ST: Integer;
  SrcLab: Boolean; Mode: TBlendMode; Opacity: Byte; M: TLayerMask);
var
  R: TIntRect;
  X, Y, Cov: Integer;
  S, D: PPixel;
  Native: Boolean;
begin
  if Opacity = 0 then Exit;
  R := IntersectIntRect(CR, IntRect(SL, ST, SL + Src.Width, ST + Src.Height));
  if RectIsEmpty(R) then Exit;
  Native := LabNativeMode(Mode);
  for Y := R.Top to R.Bottom - 1 do
  begin
    S := Src.PixelPtr(R.Left - SL, Y - ST);
    D := Buf.PixelPtr(R.Left - CR.Left, Y - CR.Top);
    for X := R.Left to R.Right - 1 do
    begin
      if S^.A <> 0 then
      begin
        if M = nil then Cov := Opacity
        else Cov := (Opacity * M.ValueAt(X, Y) + 127) div 255;
        if Cov > 0 then
        begin
          if Native and IsNormal(Mode) and (Cov = 255) and (S^.A = 255) then
          begin
            D^ := S^;
            if not SrcLab then LabPxFromRgb8(D^);
          end
          else
            MixPixel8(D^, S^, SrcLab, Native, Mode, Cov, X, Y);
        end;
      end;
      Inc(S);
      Inc(D);
    end;
  end;
end;

(* ImgWorkSpace's MixF on Lab values *)
procedure MixPassVec(var BV: TWsVec; var BA: Double; const TV: TWsVec; TA, K: Double);
var
  Wb, Wt: Double;
  I: Integer;
begin
  Wb := BA * (1 - K);
  Wt := TA * K;
  if Wb + Wt <= 0 then
  begin
    BA := 0;
    Exit;
  end;
  if Wt <= 0 then
  begin
    BA := Wb;
    Exit;
  end;
  if Wb <= 0 then
  begin
    BV := TV;
    BA := Wt;
    Exit;
  end;
  for I := 0 to 2 do BV[I] := (BV[I] * Wb + TV[I] * Wt) / (Wb + Wt);
  BA := Wb + Wt;
end;

procedure LabMixPass8(Buf, T: TRaster; const CR: TIntRect; Opacity: Byte; M: TLayerMask);
var
  X, Y, K: Integer;
  B, P: PPixel;
  BV, TV: TWsVec;
  BA: Double;
begin
  if (Opacity = 255) and (M = nil) then
  begin
    Buf.Assign(T);
    Exit;
  end;
  for Y := 0 to Buf.Height - 1 do
  begin
    B := Buf.PixelPtr(0, Y);
    P := T.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if M = nil then K := Opacity
      else K := (Opacity * M.ValueAt(X + CR.Left, Y + CR.Top) + 127) div 255;
      if K >= 255 then B^ := P^
      else if (K > 0) and ((B^.R <> P^.R) or (B^.G <> P^.G) or (B^.B <> P^.B) or (B^.A <> P^.A)) then
      begin
        Vec8(B^, BV);
        Vec8(P^, TV);
        BA := B^.A / 255;
        MixPassVec(BV, BA, TV, P^.A / 255, K / 255);
        PutVec8(B^, BV);
        B^.A := Q8(BA);
      end;
      Inc(B);
      Inc(P);
    end;
  end;
end;

(* ====================================================================== *)
(* 16 bits                                                                 *)
(* ====================================================================== *)

procedure Vec16(const P: TPixel16; out V: TWsVec);
begin
  V[0] := P.R / 65535;
  V[1] := P.G / 65535;
  V[2] := P.B / 65535;
  V[3] := 0;
end;

procedure PutVec16(var P: TPixel16; const V: TWsVec);
begin
  P.R := Q16(V[0]);
  P.G := Q16(V[1]);
  P.B := Q16(V[2]);
end;

procedure RgbVec16(const P: TPixel16; out V: TWsVec);
begin
  Lab.ToSpace(P.R / 65535, P.G / 65535, P.B / 65535, V);
end;

procedure LabPxFromRgb16(var P: TPixel16);
var
  V: TWsVec;
begin
  RgbVec16(P, V);
  PutVec16(P, V);
end;

procedure LabPxToRgb16(var P: TPixel16);
var
  V: TWsVec;
  R, G, B: Double;
begin
  Vec16(P, V);
  Lab.FromSpace(V, R, G, B);
  P.R := Q16(R);
  P.G := Q16(G);
  P.B := Q16(B);
end;

procedure LabRasterFromRgb16(R: TRaster16);
var
  I: Integer;
  P: PPixel16;
begin
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    LabPxFromRgb16(P^);
    Inc(P);
  end;
end;

procedure LabRasterToRgb16(R: TRaster16);
var
  I: Integer;
  P: PPixel16;
begin
  if R.Width * R.Height = 0 then Exit;
  P := R.PixelPtr(0, 0);
  for I := 0 to R.Width * R.Height - 1 do
  begin
    LabPxToRgb16(P^);
    Inc(P);
  end;
end;

procedure LabWriteBack16(Lab, Before, After: TRaster16);
var
  I: Integer;
  L, B, A: PPixel16;
begin
  if Lab.Width * Lab.Height = 0 then Exit;
  L := Lab.PixelPtr(0, 0);
  B := Before.PixelPtr(0, 0);
  A := After.PixelPtr(0, 0);
  for I := 0 to Lab.Width * Lab.Height - 1 do
  begin
    if (A^.R <> B^.R) or (A^.G <> B^.G) or (A^.B <> B^.B) then
    begin
      L^ := A^;
      LabPxFromRgb16(L^);
    end
    else
      L^.A := A^.A;
    Inc(L);
    Inc(B);
    Inc(A);
  end;
end;

procedure LabMixPixel16(var D: TPixel16; const S: TPixel16; SrcLab: Boolean; Mode: TBlendMode;
  Cov, X, Y: Integer);
var
  SV, DV: TWsVec;
  Sw, DA: Double;
  P, Q, Sr: TPixel16;
begin
  if S.A = 0 then Exit;
  if not LabNativeMode(Mode) then
  begin
    Sr := S;
    if SrcLab then LabPxToRgb16(Sr);
    P := D;
    LabPxToRgb16(P);
    Q := P;
    if Mode = bmDissolve then
    begin
      if not DissolveKeep16(X, Y, (Int64(Sr.A) * Cov + 32767) div 65535) then Exit;
      Sr.A := 65535;
      BlendPixel16(P, Sr, bmNormal, 65535);
    end
    else
      BlendPixel16(P, Sr, Mode, Cov);
    if (P.R <> Q.R) or (P.G <> Q.G) or (P.B <> Q.B) then
    begin
      D := P;
      LabPxFromRgb16(D);
    end
    else
      D.A := P.A;
    Exit;
  end;
  if IsNormal(Mode) and (Cov >= 65535) and (S.A = 65535) then
  begin
    D := S;
    if not SrcLab then LabPxFromRgb16(D);
    Exit;
  end;
  Sw := S.A / 65535 * (Cov / 65535);
  if Sw <= 0 then Exit;
  if SrcLab then Vec16(S, SV) else RgbVec16(S, SV);
  Vec16(D, DV);
  DA := D.A / 65535;
  MixVec(DV, DA, SV, Sw, Mode, False);
  PutVec16(D, DV);
  D.A := Q16(DA);
end;

procedure LabMixPass16(Buf, T: TRaster16; const CR: TIntRect; Opacity: Byte; M: TLayerMask);
var
  X, Y: Integer;
  K: Double;
  B, P: PPixel16;
  BV, TV: TWsVec;
  BA: Double;
begin
  if (Opacity = 255) and (M = nil) then
  begin
    Buf.Assign(T);
    Exit;
  end;
  for Y := 0 to Buf.Height - 1 do
  begin
    B := Buf.PixelPtr(0, Y);
    P := T.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if M = nil then K := Opacity / 255
      else K := Opacity * M.ValueAt(X + CR.Left, Y + CR.Top) / (255.0 * 255.0);
      if K >= 1 then B^ := P^
      else if (K > 0) and ((B^.R <> P^.R) or (B^.G <> P^.G) or (B^.B <> P^.B) or (B^.A <> P^.A)) then
      begin
        Vec16(B^, BV);
        Vec16(P^, TV);
        BA := B^.A / 65535;
        MixPassVec(BV, BA, TV, P^.A / 65535, K);
        PutVec16(B^, BV);
        B^.A := Q16(BA);
      end;
      Inc(B);
      Inc(P);
    end;
  end;
end;

(* ====================================================================== *)
(* adjustments                                                             *)
(* ====================================================================== *)

(* ---- lab15 ---- the kernel: ImgWorkSpaceAdj's (per pixel) or
   ImgLabAdjX's (whole buffers) *)
type
  TLabKn = record
    Ws: Pointer;
    X: TLabAdjX;
  end;
  PLabKn = ^TLabKn;

function LabAdjustNew(Doc: TImgDocument; O: TImgObject): Pointer;
var
  Ws: Pointer;
  X: TLabAdjX;
  K: PLabKn;
begin
  Result := nil;
  if not (O is TAdjustmentObject) or (O.BlendMode = bmDissolve) then Exit;
  Ws := WsAdjustKernelNew(Doc, O);
  X := nil;
  if Ws = nil then X := LabAdjXNew(O);
  if (Ws = nil) and (X = nil) then Exit;
  New(K);
  K^.Ws := Ws;
  K^.X := X;
  Result := K;
end;

procedure LabAdjustFree(K: Pointer);
begin
  if K = nil then Exit;
  WsAdjustKernelFree(PLabKn(K)^.Ws);
  PLabKn(K)^.X.Free;
  Dispose(PLabKn(K));
end;

function KnX(K: Pointer): TLabAdjX;
begin
  Result := PLabKn(K)^.X;
end;

(* the ImgLabAdjX kernel over a whole buffer, in place *)
procedure RunX8(X: TLabAdjX; Buf: TRaster);
var
  V: TLabXVecArr;
  I, N: Integer;
  P: PPixel;
  W: TWsVec;
begin
  N := Buf.Width * Buf.Height;
  if N = 0 then Exit;
  SetLength(V, N);
  P := Buf.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    Vec8(P^, W);
    V[I][0] := W[0];
    V[I][1] := W[1];
    V[I][2] := W[2];
    Inc(P);
  end;
  X.Run(V, N, False);
  P := Buf.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    W[0] := V[I][0];
    W[1] := V[I][1];
    W[2] := V[I][2];
    W[3] := 0;
    PutVec8(P^, W);
    Inc(P);
  end;
end;

procedure RunX16(X: TLabAdjX; Buf: TRaster16);
var
  V: TLabXVecArr;
  I, N: Integer;
  P: PPixel16;
  W: TWsVec;
begin
  N := Buf.Width * Buf.Height;
  if N = 0 then Exit;
  SetLength(V, N);
  P := Buf.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    Vec16(P^, W);
    V[I][0] := W[0];
    V[I][1] := W[1];
    V[I][2] := W[2];
    Inc(P);
  end;
  X.Run(V, N, True);
  P := Buf.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    W[0] := V[I][0];
    W[1] := V[I][1];
    W[2] := V[I][2];
    W[3] := 0;
    PutVec16(P^, W);
    Inc(P);
  end;
end;
(* ---- end lab15 ---- *)

(* the kernel on V, given in ImgWorkSpace's encoding *)
procedure RunVec(K: Pointer; var V: TWsVec);
var
  R, G, B, Z: Double;
begin
  Lab.FromSpace(V, R, G, B);
  Z := 0;
  WsAdjustKernelRun(PLabKn(K)^.Ws, V[0], V[1], V[2], Z, C01(R), C01(G), C01(B)); (* lab15 *)
  V[3] := 0;
end;

(* the kernel on an 8-bit pixel's codes (as Photoshop applies a curve or
   levels to the 0..255 values of the L, a, b channels) *)
procedure RunPx8(K: Pointer; var P: TPixel);
var
  V: TWsVec;
  R, G, B: Byte;
  Z: Double;
begin
  CodesToRgb8(P.R, P.G, P.B, R, G, B);
  V[0] := P.R / 255;
  V[1] := P.G / 255;
  V[2] := P.B / 255;
  Z := 0;
  WsAdjustKernelRun(PLabKn(K)^.Ws, V[0], V[1], V[2], Z, R / 255, G / 255, B / 255); (* lab15 *)
  (* lab14: a and b written as a / 256 + 0.5 (Gradient Map) to codes / 255 *)
  Z := WsAdjustKernelAbOut8(PLabKn(K)^.Ws); (* lab15 *)
  if Z <> 1 then
  begin
    V[1] := V[1] * Z;
    V[2] := V[2] * Z;
  end;
  P.R := Q8(V[0]);
  P.G := Q8(V[1]);
  P.B := Q8(V[2]);
end;

(* D := D mixed with its adjusted colour A by Mode and coverage Cov *)
procedure BackVec(var D: TWsVec; const A: TWsVec; Mode: TBlendMode; Cov: Double; Codes: Boolean);
var
  Bl: TWsVec;
  I: Integer;
begin
  if IsNormal(Mode) then Bl := A
  else BlendLab(D, A, Mode, Codes, Bl);
  for I := 0 to 2 do D[I] := D[I] + (Bl[I] - D[I]) * Cov;
end;

function AdjCov(O: TImgObject; X, Y: Integer): Integer;
begin
  Result := (TAdjustmentObject(O).EffMaskAt(X, Y) * O.Opacity + 127) div 255;
end;

procedure LabAdjust8(K: Pointer; O: TImgObject; Buf: TRaster; L, T: Integer);
var
  Tx: TRaster; (* lab15 *)
  X, Y, C: Integer;
  P: PPixel;
  Q: TPixel;
  V, A: TWsVec;
begin
  (* ---- lab15 ---- *)
  if KnX(K) <> nil then
  begin
    if O.Opacity = 0 then Exit;
    Tx := Buf.Clone;
    try
      RunX8(KnX(K), Tx);
      LabAdjustBack8(O, Buf, Tx, L, T);
    finally
      Tx.Free;
    end;
    Exit;
  end;
  (* ---- end lab15 ---- *)
  if O.Opacity = 0 then Exit;
  for Y := 0 to Buf.Height - 1 do
  begin
    P := Buf.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if P^.A > 0 then
      begin
        C := AdjCov(O, X + L, Y + T);
        if C > 0 then
        begin
          Q := P^;
          RunPx8(K, Q);
          if (C >= 255) and IsNormal(O.BlendMode) then
          begin
            P^.R := Q.R;
            P^.G := Q.G;
            P^.B := Q.B;
          end
          else
          begin
            Vec8(P^, V);
            Vec8(Q, A);
            BackVec(V, A, O.BlendMode, C / 255, True);
            PutVec8(P^, V);
          end;
        end;
      end;
      Inc(P);
    end;
  end;
end;

procedure LabAdjust16(K: Pointer; O: TImgObject; Buf: TRaster16; L, T: Integer);
var
  Tx: TRaster16; (* lab15 *)
  X, Y, C: Integer;
  P: PPixel16;
  V, A: TWsVec;
begin
  (* ---- lab15 ---- *)
  if KnX(K) <> nil then
  begin
    if O.Opacity = 0 then Exit;
    Tx := Buf.Clone;
    try
      RunX16(KnX(K), Tx);
      LabAdjustBack16(O, Buf, Tx, L, T);
    finally
      Tx.Free;
    end;
    Exit;
  end;
  (* ---- end lab15 ---- *)
  if O.Opacity = 0 then Exit;
  for Y := 0 to Buf.Height - 1 do
  begin
    P := Buf.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if P^.A > 0 then
      begin
        C := AdjCov(O, X + L, Y + T);
        if C > 0 then
        begin
          Vec16(P^, V);
          A := V;
          RunVec(K, A);
          BackVec(V, A, O.BlendMode, C / 255, False);
          PutVec16(P^, V);
        end;
      end;
      Inc(P);
    end;
  end;
end;

procedure LabAdjustRaw8(K: Pointer; Buf: TRaster);
var
  I: Integer;
  P: PPixel;
begin
  if KnX(K) <> nil then
  begin
    RunX8(KnX(K), Buf); (* lab15 *)
    Exit;
  end;
  if Buf.Width * Buf.Height = 0 then Exit;
  P := Buf.PixelPtr(0, 0);
  for I := 0 to Buf.Width * Buf.Height - 1 do
  begin
    RunPx8(K, P^);
    Inc(P);
  end;
end;

procedure LabAdjustRaw16(K: Pointer; Buf: TRaster16);
var
  I: Integer;
  P: PPixel16;
  V: TWsVec;
begin
  if KnX(K) <> nil then
  begin
    RunX16(KnX(K), Buf); (* lab15 *)
    Exit;
  end;
  if Buf.Width * Buf.Height = 0 then Exit;
  P := Buf.PixelPtr(0, 0);
  for I := 0 to Buf.Width * Buf.Height - 1 do
  begin
    Vec16(P^, V);
    RunVec(K, V);
    PutVec16(P^, V);
    Inc(P);
  end;
end;

procedure LabAdjustBack8(O: TImgObject; Buf, Adj: TRaster; L, T: Integer);
var
  X, Y, C: Integer;
  P, Q: PPixel;
  V, A: TWsVec;
begin
  if O.Opacity = 0 then Exit;
  for Y := 0 to Buf.Height - 1 do
  begin
    P := Buf.PixelPtr(0, Y);
    Q := Adj.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if P^.A > 0 then
      begin
        C := AdjCov(O, X + L, Y + T);
        if C > 0 then
        begin
          Vec8(P^, V);
          Vec8(Q^, A);
          BackVec(V, A, O.BlendMode, C / 255, True);
          PutVec8(P^, V);
        end;
      end;
      Inc(P);
      Inc(Q);
    end;
  end;
end;

procedure LabAdjustBack16(O: TImgObject; Buf, Adj: TRaster16; L, T: Integer);
var
  X, Y, C: Integer;
  P, Q: PPixel16;
  V, A: TWsVec;
begin
  if O.Opacity = 0 then Exit;
  for Y := 0 to Buf.Height - 1 do
  begin
    P := Buf.PixelPtr(0, Y);
    Q := Adj.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if P^.A > 0 then
      begin
        C := AdjCov(O, X + L, Y + T);
        if C > 0 then
        begin
          Vec16(P^, V);
          Vec16(Q^, A);
          BackVec(V, A, O.BlendMode, C / 255, False);
          PutVec16(P^, V);
        end;
      end;
      Inc(P);
      Inc(Q);
    end;
  end;
end;

end.
