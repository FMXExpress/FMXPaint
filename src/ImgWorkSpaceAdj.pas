unit ImgWorkSpaceAdj;

(*
  FMXPaint - adjustment layers in a CMYK or Lab working space
  (ImgWorkSpace): applied to the colour space's own channels, as Photoshop
  applies them in a CMYK or Lab file.

  - Curves and Levels: a CMYK file stores a composite curve / levels record
    and one per channel (C, M, Y, K; Lab: L, a, b). Those are kept with the
    object (TImgObject.WsAdjust: the raw PSD block) and applied to each
    channel, then the composite to all of them, on the values as Photoshop
    stores them (CMYK: 255 = no ink). The record goes with the parameters
    the object had when the file was read (a signature): once the layer is
    edited with this program's RGB dialog, the RGB parameters apply in RGB.
  - Channel Mixer (CMYK): four output rows of C, M, Y, K percentages and a
    constant (from the file), on ink amounts; Monochrome: the row makes
    the black plate and C, M, Y carry no ink.
  - Invert, Posterize and Threshold need no per-channel data and work in
    the document's space whatever made them: Invert and Posterize on each
    channel; Threshold compares the RGB luminance with the level and gives
    white or the space's black (CMYK: K only... see ThresholdBlack).
  The result is mixed with the colours below by the layer's mask, opacity
  and blend mode in the working space too. Layers clipped to an adjustment
  and the other kinds (Hue/Saturation, Color Balance, Brightness/Contrast,
  Exposure, ...) keep working in RGB.

  .fxp chunk 'WSPC' (written when the document has a CMYK working space
  or an object has working-space data):
    u8 version (1), u8 space id (ImgWorkSpace.WorkSpaceIds: 0 RGB, 1 Lab,
    2 CMYK), u32 profile length, profile bytes (CMYK; 0 = generic),
    u32 count, then count times: u32 object index, u32 length, bytes
    (TImgObject.WsAdjust). Integers little-endian. Lab is also in 'LMIX'
    (ImgLayers), so older builds still open a Lab document in Lab.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit;

(* PSD import, CMYK (Mode 4) or Lab (Mode 9) files: keeps the block Key /
   Data of the adjustment object Obj when it holds per-channel data this
   unit applies; returns '' when the adjustment works in the file's own
   space, else the reason it does not *)
function WsKeepPsdAdjustment(Obj: TImgObject; Mode: Integer; const Key: string;
  const Data: TBytes): string;
(* True when the adjustment O is applied in Doc's working space *)
function WsAdjustHandles(Doc: TImgDocument; O: TImgObject): Boolean;
(* applies the adjustment O to Buf (document pixel (x + L, y + T)); False
   = not handled (apply it in RGB) *)
function WsApplyAdjustment8(Doc: TImgDocument; O: TImgObject; Buf: TRaster; L, T: Integer): Boolean;
function WsApplyAdjustment16(Doc: TImgDocument; O: TImgObject; Buf: TRaster16; L, T: Integer): Boolean;

(* ---- cmykdata ---- the kernel of an adjustment this unit applies in
   Doc's working space, for one colour given in the space (stored values;
   ImgCmykComp composites a CMYK document from its inks): nil when O is not
   one it handles; free with WsAdjustKernelFree *)
function WsAdjustKernelNew(Doc: TImgDocument; O: TImgObject): Pointer;
procedure WsAdjustKernelRun(K: Pointer; var C, M, Y, Bk: Double; R, G, B: Double);
procedure WsAdjustKernelFree(K: Pointer);
(* ---- end cmykdata ---- *)
(* ---- lab15 ---- the PSD block kept with A (Space: 1 Lab, 2 CMYK), while
   A's parameters are still those it was read with *)
function WsKeptPsdBlock(A: TImgObject; out Space: Integer; out Key: string;
  out Data: TBytes): Boolean;
(* ---- end lab15 ---- *)
(* ---- lab14 ---- the factor that takes the kernel's a and b output to
   8-bit codes / 255 (a Gradient Map writes a / 256 + 0.5, ImgWorkSpace's
   encoding; the other kinds keep the scale they were given) *)
function WsAdjustKernelAbOut8(K: Pointer): Double;
(* ---- end lab14 ---- *)

var
  (* experiment switches (tests): CMYK curves / levels on ink instead of
     the stored values; Threshold's black: 0 = K only, 1 = all four inks *)
  WsCmykToneOnInk: Boolean = False;
  WsThresholdBlack: Integer = 0;
  WsMixerOnInk: Boolean = True;
  WsPosterizeOnInk: Boolean = False;

implementation

uses
  ImgTone, ImgAdjust, ImgPsdLayers, ImgWorkSpace, ImgFile,
  ImgAdjustPs, ImgLabAdj; (* lab14: Brightness/Contrast, Gradient Map in Lab *)

const
  WsaTag = 'WSA1';

type
  TChanLuts = array[0..4] of TToneLut;   (* 0 composite, 1.. channels *)
  TDoubleArr = array of Double;

(* ---------- bytes ---------- *)

function BU16(const D: TBytes; P: Integer): Integer;
begin
  if (P < 0) or (P + 2 > Length(D)) then Result := 0
  else Result := (Integer(D[P]) shl 8) or D[P + 1];
end;

function BI16(const D: TBytes; P: Integer): Integer;
begin
  Result := BU16(D, P);
  if Result >= 32768 then Dec(Result, 65536);
end;

function BU32(const D: TBytes; P: Integer): Cardinal;
begin
  if (P < 0) or (P + 4 > Length(D)) then Result := 0
  else Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

procedure Put32(var D: TBytes; P: Integer; V: Cardinal);
begin
  D[P] := (V shr 24) and $FF;
  D[P + 1] := (V shr 16) and $FF;
  D[P + 2] := (V shr 8) and $FF;
  D[P + 3] := V and $FF;
end;

function KeyAt(const D: TBytes; P: Integer): string;
var
  I: Integer;
begin
  Result := '';
  if P + 4 > Length(D) then Exit;
  for I := 0 to 3 do Result := Result + Char(D[P + I]);
end;

function ClampI(V, Lo, Hi: Integer): Integer;
begin
  if V < Lo then Result := Lo else if V > Hi then Result := Hi else Result := V;
end;

(* a signature of the object's parameters as they would be written *)
function ParamsSig(A: TAdjustmentObject): Cardinal;
var
  Key: string;
  D: TBytes;
  I: Integer;
  H: Cardinal;
  P: TAdjustParams;
begin
  P := A.Params;
  H := 2166136261;
  H := (H xor Cardinal(Ord(P.Kind) + 1)) * 16777619;
  if PsdWriteAdjustment(P, Key, D) then
  begin
    for I := 1 to Length(Key) do H := (H xor Ord(Key[I])) * 16777619;
    for I := 0 to High(D) do H := (H xor D[I]) * 16777619;
  end;
  Result := H;
end;

(* the kept block: True when present and still belonging to the params *)
function KeptBlock(A: TAdjustmentObject; out Space: Integer; out Key: string; out Data: TBytes): Boolean;
var
  W: TBytes;
  N: Integer;
begin
  Result := False;
  W := A.WsAdjust;
  Data := nil;
  Key := '';
  Space := 0;
  if (Length(W) < 4 + 1 + 4 + 4 + 4) or (KeyAt(W, 0) <> WsaTag) then Exit;
  Space := W[4];
  if BU32(W, 5) <> ParamsSig(A) then Exit;
  Key := KeyAt(W, 9);
  N := Integer(BU32(W, 13));
  if (N < 0) or (17 + N > Length(W)) then Exit;
  Data := Copy(W, 17, N);
  Result := True;
end;

(* ---- lab15 ---- *)
function WsKeptPsdBlock(A: TImgObject; out Space: Integer; out Key: string;
  out Data: TBytes): Boolean;
begin
  Result := False;
  Space := 0;
  Key := '';
  Data := nil;
  if A is TAdjustmentObject then Result := KeptBlock(TAdjustmentObject(A), Space, Key, Data);
end;
(* ---- end lab15 ---- *)

(* ---------- PSD per-channel records ---------- *)

procedure ReadPts(const D: TBytes; var P: Integer; E: Integer; out Pts: TCurvePoints; out Ok: Boolean);
var
  N, I: Integer;
begin
  Pts := nil;
  Ok := False;
  if P + 2 > E then Exit;
  N := BU16(D, P);
  Inc(P, 2);
  if (N < 0) or (N > 64) or (P + N * 4 > E) then Exit;
  SetLength(Pts, N);
  for I := 0 to N - 1 do
  begin
    Pts[I].Y := ClampI(BU16(D, P), 0, 255);
    Pts[I].X := ClampI(BU16(D, P + 2), 0, 255);
    Inc(P, 4);
  end;
  Pts := CurveNormalize(Pts);
  Ok := True;
end;

procedure IdentityChanLuts(out L: TChanLuts);
var
  I: Integer;
begin
  for I := 0 to 4 do IdentityLut(L[I]);
end;

(* 'curv': channel 0 = composite, 1.. = the space's channels *)
function CurvesLuts(const D: TBytes; NCh: Integer; out L: TChanLuts): Boolean;
var
  Q, E, Ver, Mask, I, J, N, Cnt: Integer;
  Pts: TCurvePoints;
  Ok: Boolean;
begin
  Result := False;
  IdentityChanLuts(L);
  E := Length(D);
  if E < 7 then Exit;
  if D[0] <> 0 then Exit;
  Ver := BU16(D, 1);
  Mask := Integer(BU32(D, 3));
  Q := 7;
  if Ver = 1 then
  begin
    for I := 0 to 31 do
      if (Mask and (1 shl I)) <> 0 then
      begin
        ReadPts(D, Q, E, Pts, Ok);
        if not Ok then Exit;
        if I <= NCh then BuildCurveLut(Pts, L[I]);
      end;
    if (Q + 10 <= E) and (KeyAt(D, Q) = 'Crv ') and (BU16(D, Q + 4) = 4) then
    begin
      Cnt := Integer(BU32(D, Q + 6));
      Inc(Q, 10);
      IdentityChanLuts(L);
      for J := 0 to Cnt - 1 do
      begin
        if Q + 2 > E then Break;
        N := BU16(D, Q);
        Inc(Q, 2);
        ReadPts(D, Q, E, Pts, Ok);
        if not Ok then Break;
        if (N >= 0) and (N <= NCh) then BuildCurveLut(Pts, L[N]);
      end;
    end;
  end
  else if Ver = 4 then
  begin
    for J := 0 to Mask - 1 do
    begin
      ReadPts(D, Q, E, Pts, Ok);
      if not Ok then Break;
      if J <= NCh then BuildCurveLut(Pts, L[J]);
    end;
  end
  else
    Exit;
  Result := True;
end;

function LevelsLuts(const D: TBytes; NCh: Integer; out L: TChanLuts): Boolean;
var
  Q, I: Integer;
  P: TLevelsParams;
begin
  Result := False;
  IdentityChanLuts(L);
  if (Length(D) < 2 + 10 * (NCh + 1)) or (BU16(D, 0) <> 2) then Exit;
  Q := 2;
  for I := 0 to NCh do
  begin
    P.InBlack := ClampI(BU16(D, Q), 0, 254);
    P.InWhite := ClampI(BU16(D, Q + 2), P.InBlack + 1, 255);
    P.OutBlack := ClampI(BU16(D, Q + 4), 0, 255);
    P.OutWhite := ClampI(BU16(D, Q + 6), 0, 255);
    P.Gamma := EnsureRange(BU16(D, Q + 8) / 100, 0.1, 9.99);
    BuildLevelsLut(P, L[I]);
    Inc(Q, 10);
  end;
  Result := True;
end;

type
  TMixer4 = array[0..3, 0..4] of Double; (* out channel, in C M Y K + constant (fractions) *)

function MixerCmyk(const D: TBytes; out M: TMixer4; out Mono: Boolean): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  if Length(D) < 4 + 40 then Exit;
  Mono := BU16(D, 2) <> 0;
  for I := 0 to 3 do
    for J := 0 to 4 do
      M[I, J] := BI16(D, 4 + I * 10 + J * 2) / 100;
  if Mono then
  begin
    (* Photoshop: a monochrome mix in CMYK is a black plate, no C, M, Y *)
    for J := 0 to 4 do M[3, J] := M[0, J];
    for I := 0 to 2 do
      for J := 0 to 4 do M[I, J] := 0;
  end;
  Result := True;
end;

(* ---------- keep ---------- *)

function WsKeepPsdAdjustment(Obj: TImgObject; Mode: Integer; const Key: string;
  const Data: TBytes): string;
const
  Own = 'adjustment layers work in the file''s own colour mode';
var
  A: TAdjustmentObject;
  W: TBytes;
  Space, NCh: Integer;
  L: TChanLuts;
  M: TMixer4;
  Mono, Keep: Boolean;
  Gm: TLabGmTable; (* lab14 *)
begin
  Result := '';
  if not (Obj is TAdjustmentObject) then Exit; (* not shown: its own reason *)
  A := TAdjustmentObject(Obj);
  if Mode = 4 then
  begin
    Space := 2;
    NCh := 4;
  end
  else if Mode = 9 then
  begin
    Space := 1;
    NCh := 3;
  end
  else
  begin
    Result := Own;
    Exit;
  end;
  Keep := False;
  case A.Kind of
    akCurves: Keep := CurvesLuts(Data, NCh, L);
    akLevels: Keep := LevelsLuts(Data, NCh, L);
    akChannelMixer: Keep := (Space = 2) and MixerCmyk(Data, M, Mono);
    (* ---- lab14 ---- Lab: Brightness/Contrast keeps its block (the Lab
       flag); a Classic Gradient Map is drawn from its settings *)
    akBrightContrast: Keep := (Space = 1) and ((Key = 'brit') or (Key = 'CgEd'));
    akGradientMap:
      if Space = 1 then
      begin
        A.WsAdjust := nil;
        if not LabGmTable(A.Params, Gm) then Result := Own;
        Exit;
      end;
    (* ---- end lab14 ---- *)
    (* ---- lab15 ---- Lab: the Photo Filter's colour as Lab (ImgLabAdjX;
       still named: no Photoshop reference) *)
    akPhotoFilter: Keep := (Space = 1) and (Key = 'phfl');
    (* ---- end lab15 ---- *)
    akInvert, akPosterize, akThreshold:
      begin
        A.WsAdjust := nil;
        (* band edges: a level of difference in the CMYK values rebuilt
           from RGB moves pixels across them *)
        if (Space = 2) and (A.Kind <> akInvert) then
          Result := 'Posterize and Threshold see CMYK values rebuilt from RGB';
        Exit;
      end;
  end;
  if not Keep then
  begin
    Result := Own;
    Exit;
  end;
  SetLength(W, (17 + Length(Data) + 3) and not 3); (* padded for PSD blocks *)
  FillChar(W[0], Length(W), 0);
  W[0] := Ord('W');
  W[1] := Ord('S');
  W[2] := Ord('A');
  W[3] := Ord('1');
  W[4] := Space;
  Put32(W, 5, ParamsSig(A));
  W[9] := Ord(Key[1]);
  W[10] := Ord(Key[2]);
  W[11] := Ord(Key[3]);
  W[12] := Ord(Key[4]);
  Put32(W, 13, Length(Data));
  if Length(Data) > 0 then Move(Data[0], W[17], Length(Data));
  A.WsAdjust := W;
  if A.Kind = akPhotoFilter then Result := Own; (* lab15 *)
end;

(* ---------- the kernel on space values ---------- *)

type
  TKernel = record
    Kind: TAdjustKind;
    NCh: Integer;
    Space: TWorkSpace;
    Luts: TChanLuts;    (* curves / levels *)
    Mix: TMixer4;
    Levels: Integer;    (* posterize *)
    Thr: Integer;       (* threshold *)
    (* ---- lab14 ---- Lab: Brightness/Contrast's curve and its Lab flag
       (L only), the Gradient Map's ramp (ImgLabAdj) *)
    BcLut: TToneLut;
    BcLab: Boolean;
    Gm: TLabGmTable;
    (* ---- end lab14 ---- *)
  end;

function LutF(const L: TToneLut; V: Double): Double;
var
  T, F: Double;
  I: Integer;
begin
  T := Min(1.0, Max(0.0, V)) * 255;
  I := Trunc(T);
  if I >= 255 then
  begin
    Result := L[255] / 255;
    Exit;
  end;
  F := T - I;
  Result := (L[I] * (1 - F) + L[I + 1] * F) / 255;
end;

function PrepareKernel(Doc: TImgDocument; A: TAdjustmentObject; out K: TKernel): Boolean;
var
  Space: Integer;
  Key: string;
  Data: TBytes;
  P: TAdjustParams;
  Mono: Boolean;
begin
  Result := False;
  K.Space := DocWorkSpace(Doc);
  if K.Space = wsRGB then Exit;
  if K.Space = wsLinear then Exit; (* compose32: adjustments as in RGB *)
  if K.Space = wsCmyk then K.NCh := 4 else K.NCh := 3;
  K.Kind := A.Kind;
  P := A.Params;
  case A.Kind of
    akInvert: Result := True;
    akPosterize:
      begin
        K.Levels := EnsureRange(P.PosterizeLevels, 2, 255);
        Result := True;
      end;
    akThreshold:
      begin
        K.Thr := P.Threshold;
        Result := True;
      end;
    akCurves, akLevels, akChannelMixer:
      begin
        if not KeptBlock(A, Space, Key, Data) then Exit;
        if (Space = 2) <> (K.Space = wsCmyk) then Exit;
        case A.Kind of
          akCurves: Result := CurvesLuts(Data, K.NCh, K.Luts);
          akLevels: Result := LevelsLuts(Data, K.NCh, K.Luts);
          akChannelMixer: Result := (K.Space = wsCmyk) and MixerCmyk(Data, K.Mix, Mono);
        end;
      end;
    (* ---- lab14 ---- Lab only (ImgLabAdj) *)
    akBrightContrast:
      if K.Space = wsLab then
      begin
        if not KeptBlock(A, Space, Key, Data) or (Space <> 1) then Exit;
        K.BcLab := LabBcFlag(Key, Data, False);
        PsBCLut(P.Brightness, P.Contrast, P.BcModern, K.BcLut);
        Result := True;
      end;
    akGradientMap:
      if K.Space = wsLab then Result := LabGmTable(P, K.Gm);
    (* ---- end lab14 ---- *)
  end;
end;

function Posterize(V: Double; N: Integer): Double;
var
  B: Integer;
begin
  (* Photoshop at 8 bits: N equal bands of the 256 levels *)
  B := Min(N - 1, (Round(Min(1.0, Max(0.0, V)) * 255) * N) div 256);
  Result := B / (N - 1);
end;

(* V: the pixel in the space (stored values); Rgb: its RGB colour *)
procedure RunKernel(const K: TKernel; var V: TWsVec; R, G, B: Double);
var
  I, J: Integer;
  T: Double;
  Ink, Out_: TWsVec;
begin
  case K.Kind of
    akInvert:
      for I := 0 to K.NCh - 1 do V[I] := 1 - V[I];
    akPosterize:
      for I := 0 to K.NCh - 1 do
        if (K.Space = wsCmyk) and WsPosterizeOnInk then V[I] := 1 - Posterize(1 - V[I], K.Levels)
        else V[I] := Posterize(V[I], K.Levels);
    akThreshold:
      begin
        T := 0.299 * R + 0.587 * G + 0.114 * B;
        (* ---- lab14 ---- Lab: L* against the level (Patchy: the first
           white 16-bit sample is 257 * level - 1) *)
        if K.Space = wsLab then
        begin
          if Round(V[0] * 65535) >= 257 * K.Thr - 1 then T := 1 else T := 0;
        end;
        (* ---- end lab14 ---- *)
        if Round(T * 255) >= K.Thr then
        begin
          if K.Space = wsCmyk then
            for I := 0 to 3 do V[I] := 1
          else
          begin
            V[0] := 1;
            V[1] := 0.5;
            V[2] := 0.5;
          end;
        end
        else if K.Space = wsCmyk then
        begin
          if WsThresholdBlack = 1 then
            for I := 0 to 3 do V[I] := 0
          else
          begin
            V[0] := 1;
            V[1] := 1;
            V[2] := 1;
            V[3] := 0;
          end;
        end
        else
        begin
          V[0] := 0;
          V[1] := 0.5;
          V[2] := 0.5;
        end;
      end;
    akCurves, akLevels:
      for I := 0 to K.NCh - 1 do
      begin
        T := V[I];
        if (K.Space = wsCmyk) and WsCmykToneOnInk then T := 1 - T;
        (* lab14: Lab leaves the composite record out (Patchy: Photoshop
           ignores slot 0) *)
        if K.Space = wsLab then T := LutF(K.Luts[I + 1], T)
        else T := LutF(K.Luts[0], LutF(K.Luts[I + 1], T));
        if (K.Space = wsCmyk) and WsCmykToneOnInk then T := 1 - T;
        V[I] := T;
      end;
    (* ---- lab14 ---- *)
    akBrightContrast:
      for I := 0 to 2 do
        if (I = 0) or not K.BcLab then V[I] := LutF(K.BcLut, V[I]);
    akGradientMap:
      begin
        LabGmAt(K.Gm, V[0], T, Ink[1], Ink[2]);
        V[0] := T / 100;
        V[1] := Ink[1] / 256 + 0.5;
        V[2] := Ink[2] / 256 + 0.5;
      end;
    (* ---- end lab14 ---- *)
    akChannelMixer:
      begin
        for I := 0 to 3 do
          if WsMixerOnInk then Ink[I] := 1 - V[I] else Ink[I] := V[I];
        for I := 0 to 3 do
        begin
          T := K.Mix[I, 4];
          for J := 0 to 3 do T := T + K.Mix[I, J] * Ink[J];
          Out_[I] := Min(1.0, Max(0.0, T));
        end;
        for I := 0 to 3 do
          if WsMixerOnInk then V[I] := 1 - Out_[I] else V[I] := Out_[I];
      end;
  end;
end;

function WsAdjustHandles(Doc: TImgDocument; O: TImgObject): Boolean;
var
  K: TKernel;
begin
  Result := (O is TAdjustmentObject) and (O.Opacity > 0) and PrepareKernel(Doc, TAdjustmentObject(O), K);
end;

(* one pixel: D (0..1 RGB, alpha untouched) := the adjusted colour mixed
   back by Cov (0..1) and the layer's blend mode, in the space *)
procedure AdjustPixel(Ws: TWsBlender; const K: TKernel; Mode: TBlendMode; Cov: Double;
  var R, G, B: Double);
var
  V, A, Bl: TWsVec;
  I: Integer;
begin
  Ws.ToSpace(R, G, B, V);
  A := V;
  RunKernel(K, A, R, G, B);
  if (Mode = bmNormal) or (Mode = bmPassThrough) or (Mode = bmDissolve) then Bl := A
  else Ws.BlendVec(V, A, Mode, Bl);
  for I := 0 to 3 do V[I] := V[I] + (Bl[I] - V[I]) * Cov;
  Ws.FromSpace(V, R, G, B);
end;

function WsApplyAdjustment8(Doc: TImgDocument; O: TImgObject; Buf: TRaster; L, T: Integer): Boolean;
var
  K: TKernel;
  A: TAdjustmentObject;
  Ws: TWsBlender;
  X, Y, C: Integer;
  P: PPixel;
  R, G, B: Double;
begin
  Result := False;
  if not (O is TAdjustmentObject) then Exit;
  A := TAdjustmentObject(O);
  if A.BlendMode = bmDissolve then Exit;
  if not PrepareKernel(Doc, A, K) then Exit;
  Ws := WsBlenderOf(K.Space, Doc.CmykBlendIcc);
  if Ws = nil then Exit;
  Result := True;
  if A.Opacity = 0 then Exit;
  for Y := 0 to Buf.Height - 1 do
  begin
    P := Buf.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if P^.A > 0 then
      begin
        C := (A.EffMaskAt(X + L, Y + T) * A.Opacity + 127) div 255; (* shapemask: EffMaskAt *)
        if C > 0 then
        begin
          R := P^.R / 255;
          G := P^.G / 255;
          B := P^.B / 255;
          AdjustPixel(Ws, K, A.BlendMode, C / 255, R, G, B);
          P^.R := Round(Min(1.0, Max(0.0, R)) * 255);
          P^.G := Round(Min(1.0, Max(0.0, G)) * 255);
          P^.B := Round(Min(1.0, Max(0.0, B)) * 255);
        end;
      end;
      Inc(P);
    end;
  end;
end;

function WsApplyAdjustment16(Doc: TImgDocument; O: TImgObject; Buf: TRaster16; L, T: Integer): Boolean;
var
  K: TKernel;
  A: TAdjustmentObject;
  Ws: TWsBlender;
  X, Y, C: Integer;
  P: PPixel16;
  R, G, B: Double;
begin
  Result := False;
  if not (O is TAdjustmentObject) then Exit;
  A := TAdjustmentObject(O);
  if A.BlendMode = bmDissolve then Exit;
  if not PrepareKernel(Doc, A, K) then Exit;
  Ws := WsBlenderOf(K.Space, Doc.CmykBlendIcc);
  if Ws = nil then Exit;
  Result := True;
  if A.Opacity = 0 then Exit;
  for Y := 0 to Buf.Height - 1 do
  begin
    P := Buf.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if P^.A > 0 then
      begin
        C := (A.EffMaskAt(X + L, Y + T) * A.Opacity + 127) div 255; (* shapemask: EffMaskAt *)
        if C > 0 then
        begin
          R := P^.R / 65535;
          G := P^.G / 65535;
          B := P^.B / 65535;
          AdjustPixel(Ws, K, A.BlendMode, C / 255, R, G, B);
          P^.R := Round(Min(1.0, Max(0.0, R)) * 65535);
          P^.G := Round(Min(1.0, Max(0.0, G)) * 65535);
          P^.B := Round(Min(1.0, Max(0.0, B)) * 65535);
        end;
      end;
      Inc(P);
    end;
  end;
end;

(* ---- cmykdata ---- *)
type
  PKernel = ^TKernel;

function WsAdjustKernelNew(Doc: TImgDocument; O: TImgObject): Pointer;
var
  K: PKernel;
begin
  Result := nil;
  if not (O is TAdjustmentObject) then Exit;
  New(K);
  if PrepareKernel(Doc, TAdjustmentObject(O), K^) then Result := K
  else Dispose(K);
end;

procedure WsAdjustKernelRun(K: Pointer; var C, M, Y, Bk: Double; R, G, B: Double);
var
  V: TWsVec;
begin
  if K = nil then Exit;
  V[0] := C;
  V[1] := M;
  V[2] := Y;
  V[3] := Bk;
  RunKernel(PKernel(K)^, V, R, G, B);
  C := V[0];
  M := V[1];
  Y := V[2];
  Bk := V[3];
end;

(* ---- lab14 ---- *)
function WsAdjustKernelAbOut8(K: Pointer): Double;
begin
  if (K <> nil) and (PKernel(K)^.Kind = akGradientMap) then Result := 256 / 255 else Result := 1;
end;
(* ---- end lab14 ---- *)

procedure WsAdjustKernelFree(K: Pointer);
begin
  if K <> nil then Dispose(PKernel(K));
end;
(* ---- end cmykdata ---- *)

(* ---------- .fxp ---------- *)

procedure PutU8(S: TStream; V: Byte);
begin
  S.WriteBuffer(V, 1);
end;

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

function GetU32LE(const D: TBytes; var P: Integer; Lim: Integer; out V: Cardinal): Boolean;
begin
  Result := P + 4 <= Lim;
  if not Result then
  begin
    V := 0;
    Exit;
  end;
  V := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or (Cardinal(D[P + 3]) shl 24);
  Inc(P, 4);
end;

procedure SaveWsChunk(Doc: TImgDocument; Data: TStream);
var
  I, N: Integer;
  WS: TWorkSpace;
begin
  WS := DocWorkSpace(Doc);
  N := 0;
  for I := 0 to Doc.Count - 1 do
    if Length(Doc[I].WsAdjust) > 0 then Inc(N);
  if (WS <> wsCmyk) and (WS <> wsLinear) and (N = 0) then Exit; (* compose32: wsLinear *)
  PutU8(Data, 1);
  PutU8(Data, WorkSpaceIds[WS]);
  if WS = wsCmyk then
  begin
    PutU32(Data, Length(Doc.CmykBlendIcc));
    if Length(Doc.CmykBlendIcc) > 0 then Data.WriteBuffer(Doc.CmykBlendIcc[0], Length(Doc.CmykBlendIcc));
  end
  else
    PutU32(Data, 0);
  PutU32(Data, N);
  for I := 0 to Doc.Count - 1 do
    if Length(Doc[I].WsAdjust) > 0 then
    begin
      PutU32(Data, I);
      PutU32(Data, Length(Doc[I].WsAdjust));
      Data.WriteBuffer(Doc[I].WsAdjust[0], Length(Doc[I].WsAdjust));
    end;
end;

procedure LoadWsChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, Lim, I: Integer;
  V, N, Idx, L: Cardinal;
  WS: TWorkSpace;
  Icc: TBytes;
begin
  P := Ofs;
  Lim := Ofs + Len;
  if (P + 2 > Lim) or (Data[P] < 1) then Exit;
  if not WorkSpaceFromId(Data[P + 1], WS) then WS := wsRGB;
  Inc(P, 2);
  if not GetU32LE(Data, P, Lim, L) or (Int64(L) > Lim - P) then Exit;
  Icc := Copy(Data, P, L);
  Inc(P, L);
  (* Lab comes from 'LMIX' too; RGB here leaves it alone *)
  if WS = wsCmyk then SetDocWorkSpace(Doc, wsCmyk, Icc)
  else if WS = wsLab then SetDocWorkSpace(Doc, wsLab, nil)
  else if WS = wsLinear then SetDocWorkSpace(Doc, wsLinear, nil); (* compose32 *)
  if not GetU32LE(Data, P, Lim, N) then Exit;
  for I := 1 to Integer(N) do
  begin
    if not GetU32LE(Data, P, Lim, Idx) then Exit;
    if not GetU32LE(Data, P, Lim, V) or (Int64(V) > Lim - P) then Exit;
    if Integer(Idx) < Doc.Count then Doc[Integer(Idx)].WsAdjust := Copy(Data, P, V);
    Inc(P, V);
  end;
end;

initialization
  RegisterFxpChunk('WSPC', SaveWsChunk, LoadWsChunk);

end.
