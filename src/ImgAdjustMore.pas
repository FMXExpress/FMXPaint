unit ImgAdjustMore;

(*
  FMXPaint - more adjustment-layer types (smartadj workstream).

  ImgAdjust holds the adjustment layers; this unit holds the engine of the
  types it got later, their parameters (TAdjustMore, one field of
  ImgAdjust.TAdjustParams) and their file payload:

  - Black & White: grey from the hue of each pixel. Six weights (reds,
    yellows, greens, cyans, blues, magentas, percent, -200..300 in the
    dialog, any value in files) are interpolated around the hue circle;
    grey = min + (max - min) * weight, clamped. Tint: the grey takes the
    tint colour's hue and saturation (the luminosity blend of the tint
    with the grey, Rec. 601 weights 0.3 / 0.59 / 0.11).
  - Selective Color: nine colour ranges (reds, yellows, greens, cyans,
    blues, magentas, whites, neutrals, blacks), each with cyan, magenta,
    yellow and black changes (percent, -100..100), relative (in proportion
    to the ink there) or absolute. A pixel belongs to a range with a
    weight from its max / mid / min channels (reds: max = R, weight max -
    mid; yellows: min = B, mid - min; ...; whites: (min - 0.5) * 2;
    blacks: (0.5 - max) * 2; neutrals: 1 - |max - 0.5| - |min - 0.5|);
    each channel V (R for cyan, G for magenta, B for yellow) moves by
      d = (-1 - a) * k - a      (a: the ink's change, k: black's, -1..1)
      relative: d * (1 - V);    d clamped to -V .. 1 - V per range,
      V' = V + sum(weight * d), clamped.
    (adjexact: this form reproduces Photoshop's selectivecolor_rgb.psd,
    three layers - relative, absolute, then relative with -100..100 -
    on white: 255 -> 255 -> 70,59,49 -> 234,234,234, exactly. The
    corpus has no other Selective Color reference with changes.)
  - Vibrance (adjexact): in HSB, the hue and the largest channel stay
    (as in every Photoshop result the corpus holds); the saturation
    S = (max - min) / max becomes, for a vibrance v (-1..1),
      S' = S + v * 0.75 * S * (1 - S) * P,
      P = 1 - w * (1 - S^1.4)  for v > 0, P = 1 for v < 0;
      w = 1 for hues -30..45 degrees (reds to oranges, where skin is),
      falling to 0 over 30 more degrees each side: dull skin colours
      move little;
    then the Saturation slider s (-1..1): S' := S' * (1 + s), clamped.
    The channels: c' = max - (max - c) * S' / S.
    Photoshop's formula is not published; the constants are fitted to
    the only Photoshop results with a known input in the corpus
    (smart-complex-four-10.psd, vibrance +25: four reddish colours,
    S 0.22 .. 0.58, all exact). Not verified: other hues.
    (comp12) A negative vibrance and the Saturation slider use the model
    the MIT-licensed Patchy editor fitted to Photoshop 2026 (ImgVibrance);
    psd-zoo's vibrance.psd (+50, Saturation +20): 8 -> 4 levels off;
    fill_adjustments.psd's -6 / +2 now goes through it too.
  - Color Lookup: a 3D lookup table. Sources: an ICC device-link profile
    ('mAB ' A2B0: A curves, CLUT, M curves, matrix, B curves; what
    Photoshop stores and renders from), or the text of a .cube or .3dl
    file. Tetrahedral interpolation.

  Every kernel exists for 8-bit (TRaster) and 16-bit (TRaster16) data; both
  run the same double-precision code per pixel.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgVibrance;

type
  TMoreKind = (mkBlackWhite, mkSelectiveColor, mkVibrance, mkColorLookup);

  (* reds, yellows, greens, cyans, blues, magentas *)
  TBWWeights = array[0..5] of Integer;
  (* cyan, magenta, yellow, black *)
  TSelColorRow = array[0..3] of Integer;
  (* reds, yellows, greens, cyans, blues, magentas, whites, neutrals, blacks *)
  TSelColorTable = array[0..8] of TSelColorRow;

  TMoreSingles = array of Single;
  TMoreCurveSet = array[0..2] of TMoreSingles;  (* nil = identity *)
  TMoreMatrix = array[0..11] of Double;          (* 3 x 3, then offsets *)
  TMoreGrid = array[0..2] of Integer;

  TAdjustMore = record
    (* Black & White *)
    BW: TBWWeights;
    BWTint: Boolean;
    BWTintColor: TPixel;
    (* Selective Color *)
    Sel: TSelColorTable;
    SelAbsolute: Boolean;
    (* Vibrance: -100..100 each *)
    Vibrance, VibSaturation: Integer;
    (* Color Lookup: the name shown, an ICC device link (rendered when
       usable) and / or the text of a LUT file of LutFormat ('CUBE',
       '3DL', 'LOOK' or '') *)
    LutName: string;
    LutProfile: TBytes;
    LutFile: TBytes;
    LutFormat: string;
    (* compiled table (MoreCompileLut); not saved; never changed in place *)
    LutReady: Boolean;
    LutOk: Boolean;
    LA, LM, LB: TMoreCurveSet;
    LGrid: TMoreGrid;
    LClut: TMoreSingles;       (* first input (red) varies slowest *)
    LHasMat: Boolean;
    LMat: TMoreMatrix;
  end;

const
  MoreKindNames: array[TMoreKind] of string = ('Black & White', 'Selective Color', 'Vibrance',
    'Color Lookup');
  BWRangeNames: array[0..5] of string = ('Reds', 'Yellows', 'Greens', 'Cyans', 'Blues', 'Magentas');
  SelRangeNames: array[0..8] of string = ('Reds', 'Yellows', 'Greens', 'Cyans', 'Blues',
    'Magentas', 'Whites', 'Neutrals', 'Blacks');
  SelInkNames: array[0..3] of string = ('Cyan', 'Magenta', 'Yellow', 'Black');

function AdjustMoreDefaults: TAdjustMore;
(* Photoshop's default Black & White weights: 40 60 40 60 20 80 *)
procedure MoreBWDefaults(var M: TAdjustMore);

(* True when the settings change nothing *)
function MoreIsIdentity(Kind: TMoreKind; const M: TAdjustMore): Boolean;

(* parses LutProfile / LutFile into the compiled table; False (and
   LutOk = False: the layer changes nothing) when neither is usable *)
function MoreCompileLut(var M: TAdjustMore): Boolean;
(* sets the LUT from the text of a .cube / .3dl file (format from the
   text); False when it cannot be read *)
function MoreLoadLutFile(var M: TAdjustMore; const Data: TBytes; const FileName: string): Boolean;
(* an ICC device-link profile (v4, mAB) holding the compiled table: what
   Photoshop renders a Color Lookup layer from *)
function MoreMakeDeviceLink(const M: TAdjustMore; const Desc: string): TBytes;

procedure MoreApply8(Kind: TMoreKind; const M: TAdjustMore; R: TRaster);
procedure MoreApply16(Kind: TMoreKind; const M: TAdjustMore; R: TRaster16);
(* one colour (0..1 channels), for tests and previews *)
procedure MoreApplyRGB(Kind: TMoreKind; const M: TAdjustMore; var R, G, B: Double);

(* payload (little-endian, versioned); the compiled table is not stored *)
function AdjustMoreToBytes(const M: TAdjustMore): TBytes;
function AdjustMoreFromBytes(const B: TBytes; Ofs, Len: Integer; out M: TAdjustMore): Boolean;
function AdjustMoreEqual(const A, B: TAdjustMore): Boolean;

implementation

(* ====================================================================== *)
(* parameters                                                              *)
(* ====================================================================== *)

procedure MoreBWDefaults(var M: TAdjustMore);
begin
  M.BW[0] := 40;
  M.BW[1] := 60;
  M.BW[2] := 40;
  M.BW[3] := 60;
  M.BW[4] := 20;
  M.BW[5] := 80;
end;

function AdjustMoreDefaults: TAdjustMore;
var
  I: Integer;
begin
  FillChar(Result.BW, SizeOf(Result.BW), 0);
  Result.BWTint := False;
  Result.BWTintColor := MakePixel(225, 211, 179);
  for I := 0 to 8 do FillChar(Result.Sel[I], SizeOf(TSelColorRow), 0);
  Result.SelAbsolute := False;
  Result.Vibrance := 0;
  Result.VibSaturation := 0;
  Result.LutName := '';
  Result.LutProfile := nil;
  Result.LutFile := nil;
  Result.LutFormat := '';
  Result.LutReady := False;
  Result.LutOk := False;
  for I := 0 to 2 do
  begin
    Result.LA[I] := nil;
    Result.LM[I] := nil;
    Result.LB[I] := nil;
    Result.LGrid[I] := 0;
  end;
  Result.LClut := nil;
  Result.LHasMat := False;
  FillChar(Result.LMat, SizeOf(Result.LMat), 0);
  MoreBWDefaults(Result);
end;

function MoreIsIdentity(Kind: TMoreKind; const M: TAdjustMore): Boolean;
var
  I, J: Integer;
begin
  Result := False;
  case Kind of
    mkSelectiveColor:
      begin
        for I := 0 to 8 do
          for J := 0 to 3 do
            if M.Sel[I][J] <> 0 then Exit;
        Result := True;
      end;
    mkVibrance: Result := (M.Vibrance = 0) and (M.VibSaturation = 0);
    mkColorLookup: Result := (Length(M.LutProfile) = 0) and (Length(M.LutFile) = 0);
  end;
end;

(* ====================================================================== *)
(* helpers                                                                 *)
(* ====================================================================== *)

function Cl01(X: Double): Double; inline;
begin
  if X < 0 then Result := 0 else if X > 1 then Result := 1 else Result := X;
end;

function Lum601(R, G, B: Double): Double; inline;
begin
  Result := 0.3 * R + 0.59 * G + 0.11 * B;
end;

(* the non-separable "luminosity" blend: C with luminosity L, clipped
   into the gamut keeping hue *)
procedure SetLum(var R, G, B: Double; L: Double);
var
  D, Lm, N, X: Double;
begin
  D := L - Lum601(R, G, B);
  R := R + D;
  G := G + D;
  B := B + D;
  Lm := Lum601(R, G, B);
  N := Min(R, Min(G, B));
  X := Max(R, Max(G, B));
  if (N < 0) and (Lm - N > 1E-12) then
  begin
    R := Lm + (R - Lm) * Lm / (Lm - N);
    G := Lm + (G - Lm) * Lm / (Lm - N);
    B := Lm + (B - Lm) * Lm / (Lm - N);
  end;
  if (X > 1) and (X - Lm > 1E-12) then
  begin
    R := Lm + (R - Lm) * (1 - Lm) / (X - Lm);
    G := Lm + (G - Lm) * (1 - Lm) / (X - Lm);
    B := Lm + (B - Lm) * (1 - Lm) / (X - Lm);
  end;
end;

(* ====================================================================== *)
(* Black & White                                                           *)
(* ====================================================================== *)

procedure PixBW(const M: TAdjustMore; var R, G, B: Double);
var
  Top, Bot, Span, H, F, W, Grey, TR, TG, TB: Double;
  S, I0, I1: Integer;
begin
  Top := Max(R, Max(G, B));
  Bot := Min(R, Min(G, B));
  Span := Top - Bot;
  if Span > 0 then
  begin
    if Top = R then
    begin
      H := (G - B) / Span;
      if H < 0 then H := H + 6;
    end
    else if Top = G then H := (B - R) / Span + 2
    else H := (R - G) / Span + 4;
    S := Floor(H);
    F := H - S;
    I0 := ((S mod 6) + 6) mod 6;
    I1 := (I0 + 1) mod 6;
    W := (M.BW[I0] * (1 - F) + M.BW[I1] * F) / 100;
  end
  else
    W := 0;
  Grey := Cl01(Bot + Span * W);
  if M.BWTint then
  begin
    TR := M.BWTintColor.R / 255;
    TG := M.BWTintColor.G / 255;
    TB := M.BWTintColor.B / 255;
    SetLum(TR, TG, TB, Grey);
    R := TR;
    G := TG;
    B := TB;
  end
  else
  begin
    R := Grey;
    G := Grey;
    B := Grey;
  end;
end;

(* ====================================================================== *)
(* Selective Color                                                         *)
(* ====================================================================== *)

procedure PixSel(const M: TAdjustMore; var R, G, B: Double);
var
  Mx, Mn, Md, K, W, V, A, Dl, Acc: Double;
  Out3: array[0..2] of Double;
  W9: array[0..8] of Double;
  I, J: Integer;
  Any: Boolean;
begin
  Mx := Max(R, Max(G, B));
  Mn := Min(R, Min(G, B));
  Md := R + G + B - Mx - Mn;
  for I := 0 to 8 do W9[I] := 0;
  (* hue ranges: the channel that is max (reds, greens, blues) or min
     (cyans, magentas, yellows) *)
  if Mx > Mn then
  begin
    if R = Mx then W9[0] := Mx - Md
    else if G = Mx then W9[2] := Mx - Md
    else W9[4] := Mx - Md;
    if B = Mn then W9[1] := Md - Mn
    else if R = Mn then W9[3] := Md - Mn
    else W9[5] := Md - Mn;
  end;
  if Mn > 0.5 then W9[6] := (Mn - 0.5) * 2;
  if Mx < 0.5 then W9[8] := (0.5 - Mx) * 2;
  W9[7] := Max(0, 1 - (Abs(Mx - 0.5) + Abs(Mn - 0.5)));
  (* ---- adjexact ---- Photoshop's changes (fitted to
     selectivecolor_rgb.psd, see the unit header): channel V (R for cyan,
     G for magenta, B for yellow), change a, black k (fractions):
       d = ((-1 - a) * k - a),  relative: d * (1 - V),
       clamped to -V .. 1 - V per range, weighted, summed *)
  Any := False;
  for J := 0 to 2 do
  begin
    case J of
      0: V := R;
      1: V := G;
    else
      V := B;
    end;
    Acc := 0;
    for I := 0 to 8 do
    begin
      W := W9[I];
      if (W <= 0) or ((M.Sel[I][J] = 0) and (M.Sel[I][3] = 0)) then Continue;
      Any := True;
      A := M.Sel[I][J] / 100;
      K := M.Sel[I][3] / 100;
      Dl := (-1 - A) * K - A;
      if not M.SelAbsolute then Dl := Dl * (1 - V);
      if Dl < -V then Dl := -V;
      if Dl > 1 - V then Dl := 1 - V;
      Acc := Acc + W * Dl;
    end;
    Out3[J] := Cl01(V + Acc);
  end;
  if not Any then Exit;
  R := Out3[0];
  G := Out3[1];
  B := Out3[2];
  (* ---- end adjexact ---- *)
end;

(* ====================================================================== *)
(* Vibrance                                                                *)
(* ====================================================================== *)

(* ---- adjexact ---- Vibrance constants, fitted (see the unit header) *)
const
  VibGain = 0.75;
  VibSkinExp = 1.4;

(* hue in degrees (0 = red) of a colour with Mx > Mn *)
function HueDeg(R, G, B, Mx, Mn: Double): Double;
begin
  if Mx = R then Result := 60 * (G - B) / (Mx - Mn)
  else if Mx = G then Result := 60 * ((B - R) / (Mx - Mn) + 2)
  else Result := 60 * ((R - G) / (Mx - Mn) + 4);
  if Result < 0 then Result := Result + 360;
end;

(* ---- adjexact ---- Vibrance in HSB: the hue and the largest channel
   stay, the saturation S = (max - min) / max moves (see the unit header) *)
procedure PixVib(const M: TAdjustMore; var R, G, B: Double; UseSat: Boolean = True);
var
  Mx, Mn, S, S2, V, H, D, W, Prot, F: Double;
begin
  Mx := Max(R, Max(G, B));
  Mn := Min(R, Min(G, B));
  if (Mx <= 0) or (Mx <= Mn) then Exit;
  S := (Mx - Mn) / Mx;
  S2 := S;
  if M.Vibrance <> 0 then
  begin
    V := M.Vibrance / 100;
    Prot := 1;
    if V > 0 then
    begin
      (* skin tones (dull reds to oranges) are protected *)
      H := HueDeg(R, G, B, Mx, Mn);
      if H > 180 then D := H - 360 else D := H;
      if (D >= -30) and (D <= 45) then W := 1
      else if D < -30 then W := Max(0, 1 - (-30 - D) / 30)
      else W := Max(0, 1 - (D - 45) / 30);
      Prot := 1 - W * (1 - Power(S, VibSkinExp));
    end;
    S2 := S2 + V * VibGain * S2 * (1 - S2) * Prot;
  end;
  if UseSat and (M.VibSaturation <> 0) then S2 := S2 * (1 + M.VibSaturation / 100); (* comp12: UseSat *)
  S2 := Cl01(S2);
  if S2 = S then Exit;
  F := S2 / S;
  R := Cl01(Mx - (Mx - R) * F);
  G := Cl01(Mx - (Mx - G) * F);
  B := Cl01(Mx - (Mx - B) * F);
end;
(* ---- end adjexact ---- *)

(* ====================================================================== *)
(* Color Lookup                                                            *)
(* ====================================================================== *)

const
  CurveSteps = 4096;

function EvalCurve(const T: TMoreSingles; X: Double): Double; inline;
var
  F: Double;
  I: Integer;
begin
  if T = nil then
  begin
    Result := X;
    Exit;
  end;
  X := Cl01(X) * CurveSteps;
  I := Trunc(X);
  if I >= CurveSteps then
  begin
    Result := T[CurveSteps];
    Exit;
  end;
  F := X - I;
  Result := T[I] + (T[I + 1] - T[I]) * F;
end;

(* tetrahedral interpolation in a grid of G[0] x G[1] x G[2] points,
   first input slowest *)
procedure EvalClut(const M: TAdjustMore; var R, G, B: Double);
var
  P: array[0..2] of Double;
  I0: array[0..2] of Integer;
  Fr: array[0..2] of Double;
  St: array[0..2] of Integer;
  Ord_: array[0..2] of Integer;
  K, T, C, Base: Integer;
  Off: Integer;
  Out_: array[0..2] of Double;
  Prev: Integer;
  V: Double;
begin
  P[0] := Cl01(R);
  P[1] := Cl01(G);
  P[2] := Cl01(B);
  St[2] := 3;
  St[1] := 3 * M.LGrid[2];
  St[0] := 3 * M.LGrid[2] * M.LGrid[1];
  for K := 0 to 2 do
  begin
    V := P[K] * (M.LGrid[K] - 1);
    I0[K] := Min(Trunc(V), Max(0, M.LGrid[K] - 2));
    Fr[K] := V - I0[K];
    if M.LGrid[K] < 2 then
    begin
      I0[K] := 0;
      Fr[K] := 0;
    end;
  end;
  (* order of the fractions, largest first *)
  Ord_[0] := 0; Ord_[1] := 1; Ord_[2] := 2;
  for K := 0 to 1 do
    for T := 0 to 1 - K do
      if Fr[Ord_[T]] < Fr[Ord_[T + 1]] then
      begin
        C := Ord_[T];
        Ord_[T] := Ord_[T + 1];
        Ord_[T + 1] := C;
      end;
  Base := I0[0] * St[0] + I0[1] * St[1] + I0[2] * St[2];
  for C := 0 to 2 do Out_[C] := (1 - Fr[Ord_[0]]) * M.LClut[Base + C];
  Off := Base;
  for K := 0 to 2 do
  begin
    Prev := Ord_[K];
    if M.LGrid[Prev] >= 2 then Off := Off + St[Prev];
    if K < 2 then V := Fr[Ord_[K]] - Fr[Ord_[K + 1]] else V := Fr[Ord_[K]];
    for C := 0 to 2 do Out_[C] := Out_[C] + V * M.LClut[Off + C];
  end;
  R := Out_[0];
  G := Out_[1];
  B := Out_[2];
end;

procedure PixLut(const M: TAdjustMore; var R, G, B: Double);
var
  X, Y, Z: Double;
begin
  if not M.LutOk then Exit;
  R := EvalCurve(M.LA[0], R);
  G := EvalCurve(M.LA[1], G);
  B := EvalCurve(M.LA[2], B);
  if M.LClut <> nil then EvalClut(M, R, G, B);
  R := EvalCurve(M.LM[0], R);
  G := EvalCurve(M.LM[1], G);
  B := EvalCurve(M.LM[2], B);
  if M.LHasMat then
  begin
    X := Cl01(R); Y := Cl01(G); Z := Cl01(B);
    R := M.LMat[0] * X + M.LMat[1] * Y + M.LMat[2] * Z + M.LMat[9];
    G := M.LMat[3] * X + M.LMat[4] * Y + M.LMat[5] * Z + M.LMat[10];
    B := M.LMat[6] * X + M.LMat[7] * Y + M.LMat[8] * Z + M.LMat[11];
  end;
  R := Cl01(EvalCurve(M.LB[0], R));
  G := Cl01(EvalCurve(M.LB[1], G));
  B := Cl01(EvalCurve(M.LB[2], B));
end;

(* ---- ICC device link ---- *)

function BE32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or
    Cardinal(D[P + 3]);
end;

function BE16(const D: TBytes; P: Integer): Integer;
begin
  Result := (D[P] shl 8) or D[P + 1];
end;

function S15(const D: TBytes; P: Integer): Double;
begin
  Result := Integer(BE32(D, P)) / 65536;
end;

function Sig4(const D: TBytes; P: Integer): string;
begin
  Result := Chr(D[P]) + Chr(D[P + 1]) + Chr(D[P + 2]) + Chr(D[P + 3]);
end;

function ParaEval(Fn: Integer; const G: array of Double; X: Double): Double;
var
  Gm, A, B, C, D, E, F: Double;
begin
  Gm := G[0];
  A := 1; B := 0; C := 0; D := 0; E := 0; F := 0;
  if High(G) >= 1 then A := G[1];
  if High(G) >= 2 then B := G[2];
  if High(G) >= 3 then C := G[3];
  if High(G) >= 4 then D := G[4];
  if High(G) >= 5 then E := G[5];
  if High(G) >= 6 then F := G[6];
  case Fn of
    0: Result := Power(Max(0, X), Gm);
    1: if X >= -B / A then Result := Power(Max(0, A * X + B), Gm) else Result := 0;
    2: if X >= -B / A then Result := Power(Max(0, A * X + B), Gm) + C else Result := C;
    3: if X >= D then Result := Power(Max(0, A * X + B), Gm) else Result := C * X;
    4: if X >= D then Result := Power(Max(0, A * X + B), Gm) + E else Result := C * X + F;
  else
    Result := X;
  end;
end;

(* reads a 'curv' / 'para' element at D[P]; T = nil for the identity;
   Size = its padded length *)
function ReadCurve(const D: TBytes; P, Lim: Integer; out T: TMoreSingles; out Size: Integer): Boolean;
var
  S: string;
  N, I, Fn, NP, J: Integer;
  X, Pos_, Fr: Double;
  Tab: array of Double;
  G: array[0..6] of Double;
begin
  Result := False;
  T := nil;
  Size := 0;
  if P + 12 > Lim then Exit;
  S := Sig4(D, P);
  if S = 'curv' then
  begin
    N := Integer(BE32(D, P + 8));
    if (N < 0) or (P + 12 + N * 2 > Lim) then Exit;
    Size := (12 + 2 * N + 3) and not 3;
    if N = 0 then
    begin
      Result := True;
      Exit;
    end;
    SetLength(T, CurveSteps + 1);
    if N = 1 then
    begin
      X := BE16(D, P + 12) / 256;
      for I := 0 to CurveSteps do T[I] := Power(I / CurveSteps, X);
    end
    else
    begin
      SetLength(Tab, N);
      for I := 0 to N - 1 do Tab[I] := BE16(D, P + 12 + I * 2) / 65535;
      for I := 0 to CurveSteps do
      begin
        Pos_ := I / CurveSteps * (N - 1);
        J := Min(Trunc(Pos_), N - 2);
        Fr := Pos_ - J;
        T[I] := Tab[J] + (Tab[J + 1] - Tab[J]) * Fr;
      end;
    end;
    Result := True;
  end
  else if S = 'para' then
  begin
    Fn := BE16(D, P + 8);
    case Fn of
      0: NP := 1;
      1: NP := 3;
      2: NP := 4;
      3: NP := 5;
      4: NP := 7;
    else
      Exit;
    end;
    if P + 12 + NP * 4 > Lim then Exit;
    Size := 12 + NP * 4;
    for I := 0 to 6 do G[I] := 0;
    for I := 0 to NP - 1 do G[I] := S15(D, P + 12 + I * 4);
    SetLength(T, CurveSteps + 1);
    for I := 0 to CurveSteps do T[I] := Cl01(ParaEval(Fn, Slice(G, NP), I / CurveSteps));
    Result := True;
  end;
end;

function ReadCurves3(const D: TBytes; P, Lim: Integer; out C: TMoreCurveSet): Boolean;
var
  I, Sz: Integer;
begin
  Result := False;
  for I := 0 to 2 do
  begin
    if not ReadCurve(D, P, Lim, C[I], Sz) then Exit;
    Inc(P, Sz);
  end;
  Result := True;
end;

function ParseDeviceLink(const D: TBytes; var M: TAdjustMore): Boolean;
var
  N, I, TagOfs, TagSize, P, Lim, OB, OMat, OM, OC, OA, Prec, Total, K: Integer;
  Found: Boolean;
begin
  Result := False;
  if Length(D) < 132 then Exit;
  if Sig4(D, 12) <> 'link' then Exit;
  if (Sig4(D, 16) <> 'RGB ') or (Sig4(D, 20) <> 'RGB ') then Exit;
  N := Integer(BE32(D, 128));
  if (N < 0) or (132 + N * 12 > Length(D)) then Exit;
  Found := False;
  TagOfs := 0;
  TagSize := 0;
  for I := 0 to N - 1 do
    if Sig4(D, 132 + I * 12) = 'A2B0' then
    begin
      TagOfs := Integer(BE32(D, 136 + I * 12));
      TagSize := Integer(BE32(D, 140 + I * 12));
      Found := True;
    end;
  if not Found or (TagOfs < 0) or (TagSize < 32) or (TagOfs + TagSize > Length(D)) then Exit;
  P := TagOfs;
  Lim := TagOfs + TagSize;
  if (Sig4(D, P) <> 'mAB ') or (D[P + 8] <> 3) or (D[P + 9] <> 3) then Exit;
  OB := Integer(BE32(D, P + 12));
  OMat := Integer(BE32(D, P + 16));
  OM := Integer(BE32(D, P + 20));
  OC := Integer(BE32(D, P + 24));
  OA := Integer(BE32(D, P + 28));
  if OB = 0 then Exit;
  if not ReadCurves3(D, P + OB, Lim, M.LB) then Exit;
  if OM <> 0 then
  begin
    if not ReadCurves3(D, P + OM, Lim, M.LM) then Exit;
  end;
  if OA <> 0 then
  begin
    if not ReadCurves3(D, P + OA, Lim, M.LA) then Exit;
  end;
  M.LHasMat := False;
  if OMat <> 0 then
  begin
    if P + OMat + 48 > Lim then Exit;
    for I := 0 to 11 do M.LMat[I] := S15(D, P + OMat + I * 4);
    M.LHasMat := True;
  end;
  M.LClut := nil;
  if OC <> 0 then
  begin
    K := P + OC;
    if K + 20 > Lim then Exit;
    for I := 0 to 2 do
    begin
      M.LGrid[I] := D[K + I];
      if M.LGrid[I] < 1 then Exit;
    end;
    Prec := D[K + 16];
    if (Prec <> 1) and (Prec <> 2) then Exit;
    Total := M.LGrid[0] * M.LGrid[1] * M.LGrid[2] * 3;
    if K + 20 + Total * Prec > Lim then Exit;
    SetLength(M.LClut, Total);
    for I := 0 to Total - 1 do
      if Prec = 2 then M.LClut[I] := BE16(D, K + 20 + I * 2) / 65535
      else M.LClut[I] := D[K + 20 + I] / 255;
  end;
  Result := True;
end;

(* ---- .cube / .3dl text ---- *)

type
  TMoreDoubles = array of Double;

function SplitNumbers(const Line: string; out V: TMoreDoubles): Integer;
var
  I, S: Integer;
  T: string;
  X: Double;
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  V := nil;
  Result := 0;
  I := 1;
  while I <= Length(Line) do
  begin
    while (I <= Length(Line)) and (Line[I] <= ' ') do Inc(I);
    S := I;
    while (I <= Length(Line)) and (Line[I] > ' ') do Inc(I);
    if I > S then
    begin
      T := Copy(Line, S, I - S);
      if not TryStrToFloat(T, X, FS) then
      begin
        Result := -1;
        Exit;
      end;
      SetLength(V, Result + 1);
      V[Result] := X;
      Inc(Result);
    end;
  end;
end;

function ParseCube(const L: TStringList; var M: TAdjustMore): Boolean;
var
  I, N, K, Cnt, Ri, Gi, Bi, Dst: Integer;
  S, U: string;
  V: TMoreDoubles;
  DMin, DMax: array[0..2] of Double;
begin
  Result := False;
  N := 0;
  for I := 0 to 2 do
  begin
    DMin[I] := 0;
    DMax[I] := 1;
  end;
  K := 0;
  Cnt := 0;
  for I := 0 to L.Count - 1 do
  begin
    S := Trim(L[I]);
    if (S = '') or (S[1] = '#') then Continue;
    U := UpperCase(S);
    if Copy(U, 1, 11) = 'LUT_3D_SIZE' then
    begin
      N := StrToIntDef(Trim(Copy(S, 12, MaxInt)), 0);
      if (N < 2) or (N > 256) then Exit;
      SetLength(M.LClut, N * N * N * 3);
      Cnt := N * N * N;
      Continue;
    end;
    if Copy(U, 1, 10) = 'DOMAIN_MIN' then
    begin
      if SplitNumbers(Copy(S, 11, MaxInt), V) = 3 then
        for K := 0 to 2 do DMin[K] := V[K];
      K := 0;
      Continue;
    end;
    if Copy(U, 1, 10) = 'DOMAIN_MAX' then
    begin
      if SplitNumbers(Copy(S, 11, MaxInt), V) = 3 then
        for K := 0 to 2 do DMax[K] := V[K];
      K := 0;
      Continue;
    end;
    if (U[1] >= 'A') and (U[1] <= 'Z') then Continue; (* TITLE, LUT_1D_SIZE, ... *)
    if N = 0 then Exit;
    if SplitNumbers(S, V) <> 3 then Exit;
    if K >= Cnt then Exit;
    (* red varies fastest in a .cube file *)
    Ri := K mod N;
    Gi := (K div N) mod N;
    Bi := K div (N * N);
    Dst := ((Ri * N + Gi) * N + Bi) * 3;
    M.LClut[Dst] := V[0];
    M.LClut[Dst + 1] := V[1];
    M.LClut[Dst + 2] := V[2];
    Inc(K);
  end;
  if (N = 0) or (K <> Cnt) then Exit;
  for I := 0 to 2 do
  begin
    M.LGrid[I] := N;
    (* a domain other than 0..1: an input curve *)
    if (DMin[I] <> 0) or (DMax[I] <> 1) then
    begin
      if DMax[I] <= DMin[I] then Exit;
      SetLength(M.LA[I], CurveSteps + 1);
      for K := 0 to CurveSteps do
        M.LA[I][K] := Cl01((K / CurveSteps - DMin[I]) / (DMax[I] - DMin[I]));
    end;
  end;
  Result := True;
end;

function Parse3dl(const L: TStringList; var M: TAdjustMore): Boolean;
var
  I, K, N, Cnt, C: Integer;
  S: string;
  V: TMoreDoubles;
  Shaper: TMoreDoubles;
  Vals: TMoreDoubles;
  MaxV, Scale: Double;
begin
  Result := False;
  Shaper := nil;
  Vals := nil;
  Cnt := 0;
  MaxV := 0;
  for I := 0 to L.Count - 1 do
  begin
    S := Trim(L[I]);
    if (S = '') or (S[1] = '#') then Continue;
    if not (((S[1] >= '0') and (S[1] <= '9')) or (S[1] = '-') or (S[1] = '.')) then Continue;
    K := SplitNumbers(S, V);
    if K < 0 then Exit;
    (* an optional first line lists the input shaper points *)
    if (K <> 3) and (K >= 2) and (Shaper = nil) and (Cnt = 0) then
    begin
      Shaper := V;
      Continue;
    end;
    if K <> 3 then Exit;
    SetLength(Vals, (Cnt + 1) * 3);
    for C := 0 to 2 do
    begin
      Vals[Cnt * 3 + C] := V[C];
      MaxV := Max(MaxV, V[C]);
    end;
    Inc(Cnt);
  end;
  N := Round(Power(Cnt, 1 / 3));
  while N * N * N < Cnt do Inc(N);
  while (N > 1) and (N * N * N > Cnt) do Dec(N);
  if (N < 2) or (N * N * N <> Cnt) then Exit;
  (* output depth: 10, 12 or 16 bits (or floats 0..1) *)
  if MaxV <= 1.0 then Scale := 1
  else if MaxV <= 1023 then Scale := 1023
  else if MaxV <= 4095 then Scale := 4095
  else Scale := 65535;
  SetLength(M.LClut, Cnt * 3);
  (* blue varies fastest in a .3dl file: the ICC order already *)
  for I := 0 to Cnt * 3 - 1 do M.LClut[I] := Vals[I] / Scale;
  for I := 0 to 2 do M.LGrid[I] := N;
  Result := True;
end;

function BytesToLines(const B: TBytes): TStringList;
var
  S: AnsiString;
begin
  SetLength(S, Length(B));
  if Length(B) > 0 then Move(B[0], S[1], Length(B));
  Result := TStringList.Create;
  Result.Text := string(S);
end;

function ParseLutText(const B: TBytes; const Format: string; var M: TAdjustMore;
  out Found: string): Boolean;
var
  L: TStringList;
  F: string;
  I: Integer;
begin
  Result := False;
  Found := '';
  if Length(B) = 0 then Exit;
  L := BytesToLines(B);
  try
    F := UpperCase(Format);
    if F = '' then
    begin
      F := '3DL';
      for I := 0 to L.Count - 1 do
        if Pos('LUT_3D_SIZE', UpperCase(L[I])) > 0 then F := 'CUBE';
    end;
    if F = 'CUBE' then Result := ParseCube(L, M)
    else if F = '3DL' then Result := Parse3dl(L, M);
    if Result then Found := F;
  finally
    L.Free;
  end;
end;

procedure ClearLut(var M: TAdjustMore);
var
  I: Integer;
begin
  for I := 0 to 2 do
  begin
    M.LA[I] := nil;
    M.LM[I] := nil;
    M.LB[I] := nil;
    M.LGrid[I] := 0;
  end;
  M.LClut := nil;
  M.LHasMat := False;
end;

function MoreCompileLut(var M: TAdjustMore): Boolean;
var
  F: string;
begin
  M.LutReady := True;
  ClearLut(M);
  M.LutOk := (Length(M.LutProfile) > 0) and ParseDeviceLink(M.LutProfile, M);
  if not M.LutOk then
  begin
    ClearLut(M);
    M.LutOk := ParseLutText(M.LutFile, M.LutFormat, M, F);
    if not M.LutOk then ClearLut(M);
  end;
  Result := M.LutOk;
end;

function MoreLoadLutFile(var M: TAdjustMore; const Data: TBytes; const FileName: string): Boolean;
var
  T: TAdjustMore;
  E, F: string;
begin
  T := M;
  T.LutProfile := nil;
  T.LutFile := Copy(Data);
  E := UpperCase(ExtractFileExt(FileName));
  if E = '.CUBE' then T.LutFormat := 'CUBE'
  else if E = '.3DL' then T.LutFormat := '3DL'
  else T.LutFormat := '';
  ClearLut(T);
  Result := ParseLutText(T.LutFile, T.LutFormat, T, F);
  if not Result then Exit;
  T.LutFormat := F;
  T.LutName := ExtractFileName(FileName);
  T.LutReady := True;
  T.LutOk := True;
  M := T;
end;

(* ---- writing a device link ---- *)

type
  TBOut = record
    B: TBytes;
    N: Integer;
  end;

procedure BW8(var O: TBOut; V: Integer);
begin
  if O.N >= Length(O.B) then SetLength(O.B, Max(1024, Length(O.B) * 2));
  O.B[O.N] := V and $FF;
  Inc(O.N);
end;

procedure BW16(var O: TBOut; V: Integer);
begin
  BW8(O, V shr 8);
  BW8(O, V);
end;

procedure BW32(var O: TBOut; V: Cardinal);
begin
  BW8(O, V shr 24);
  BW8(O, V shr 16);
  BW8(O, V shr 8);
  BW8(O, V);
end;

procedure BWSig(var O: TBOut; const S: string);
var
  I: Integer;
begin
  for I := 1 to 4 do BW8(O, Ord(S[I]));
end;

procedure BWPad(var O: TBOut);
begin
  while O.N mod 4 <> 0 do BW8(O, 0);
end;

procedure Put32At(var O: TBOut; P: Integer; V: Cardinal);
begin
  O.B[P] := (V shr 24) and $FF;
  O.B[P + 1] := (V shr 16) and $FF;
  O.B[P + 2] := (V shr 8) and $FF;
  O.B[P + 3] := V and $FF;
end;

(* 'mluc' with one en-US record *)
procedure WriteMluc(var O: TBOut; const S: string);
var
  I: Integer;
begin
  BWSig(O, 'mluc');
  BW32(O, 0);
  BW32(O, 1);
  BW32(O, 12);
  BW8(O, Ord('e')); BW8(O, Ord('n')); BW8(O, Ord('U')); BW8(O, Ord('S'));
  BW32(O, Length(S) * 2);
  BW32(O, 28);
  for I := 1 to Length(S) do BW16(O, Ord(S[I]));
  BWPad(O);
end;

(* identity curves (count 0) for 3 channels *)
procedure WriteIdentCurves(var O: TBOut);
var
  I: Integer;
begin
  for I := 0 to 2 do
  begin
    BWSig(O, 'curv');
    BW32(O, 0);
    BW32(O, 0);
  end;
end;

function MoreMakeDeviceLink(const M: TAdjustMore; const Desc: string): TBytes;
var
  O: TBOut;
  T: TAdjustMore;
  TagTable, DescOfs, CprtOfs, PseqOfs, MabOfs, MabStart, I, Total, NG: Integer;
  OffB, OffM, OffC, OffA: Integer;
  R, G, B: Double;
  Ri, Gi, Bi: Integer;
begin
  Result := nil;
  T := M;
  if not T.LutReady then MoreCompileLut(T);
  if not T.LutOk then Exit;
  (* the grid written: the table's own when it has no curves / matrix,
     else 33 points sampled through the whole pipeline *)
  if (T.LClut <> nil) and (T.LA[0] = nil) and (T.LA[1] = nil) and (T.LA[2] = nil) and
    (T.LM[0] = nil) and (T.LM[1] = nil) and (T.LM[2] = nil) and not T.LHasMat and
    (T.LB[0] = nil) and (T.LB[1] = nil) and (T.LB[2] = nil) and (T.LGrid[0] = T.LGrid[1]) and
    (T.LGrid[1] = T.LGrid[2]) then NG := T.LGrid[0]
  else NG := 33;
  NG := Min(NG, 255);
  O.B := nil;
  O.N := 0;
  for I := 0 to 127 do BW8(O, 0);
  (* tag table: desc, cprt, pseq, A2B0 *)
  TagTable := O.N;
  BW32(O, 4);
  for I := 0 to 4 * 3 - 1 do BW32(O, 0);
  DescOfs := O.N;
  WriteMluc(O, Desc);
  CprtOfs := O.N;
  WriteMluc(O, 'No copyright');
  PseqOfs := O.N;
  BWSig(O, 'pseq');
  BW32(O, 0);
  BW32(O, 0);
  MabOfs := O.N;
  MabStart := O.N;
  BWSig(O, 'mAB ');
  BW32(O, 0);
  BW8(O, 3); BW8(O, 3); BW16(O, 0);
  for I := 0 to 4 do BW32(O, 0);
  OffB := O.N - MabStart;
  WriteIdentCurves(O);
  OffM := O.N - MabStart;
  WriteIdentCurves(O);
  OffC := O.N - MabStart;
  for I := 0 to 15 do
    if I < 3 then BW8(O, NG) else BW8(O, 0);
  BW8(O, 2); BW8(O, 0); BW8(O, 0); BW8(O, 0);
  for Ri := 0 to NG - 1 do
    for Gi := 0 to NG - 1 do
      for Bi := 0 to NG - 1 do
      begin
        if NG = T.LGrid[0] then
        begin
          I := ((Ri * NG + Gi) * NG + Bi) * 3;
          R := T.LClut[I];
          G := T.LClut[I + 1];
          B := T.LClut[I + 2];
        end
        else
        begin
          R := Ri / (NG - 1);
          G := Gi / (NG - 1);
          B := Bi / (NG - 1);
          PixLut(T, R, G, B);
        end;
        BW16(O, Round(Cl01(R) * 65535));
        BW16(O, Round(Cl01(G) * 65535));
        BW16(O, Round(Cl01(B) * 65535));
      end;
  BWPad(O);
  OffA := O.N - MabStart;
  WriteIdentCurves(O);
  Put32At(O, MabStart + 12, OffB);
  Put32At(O, MabStart + 16, 0);
  Put32At(O, MabStart + 20, OffM);
  Put32At(O, MabStart + 24, OffC);
  Put32At(O, MabStart + 28, OffA);
  Total := O.N;
  (* tags *)
  Put32At(O, TagTable + 4, $64657363); (* desc *)
  Put32At(O, TagTable + 8, DescOfs);
  Put32At(O, TagTable + 12, CprtOfs - DescOfs);
  Put32At(O, TagTable + 16, $63707274); (* cprt *)
  Put32At(O, TagTable + 20, CprtOfs);
  Put32At(O, TagTable + 24, PseqOfs - CprtOfs);
  Put32At(O, TagTable + 28, $70736571); (* pseq *)
  Put32At(O, TagTable + 32, PseqOfs);
  Put32At(O, TagTable + 36, 12);
  Put32At(O, TagTable + 40, $41324230); (* A2B0 *)
  Put32At(O, TagTable + 44, MabOfs);
  Put32At(O, TagTable + 48, Total - MabOfs);
  (* header *)
  Put32At(O, 0, Total);
  Put32At(O, 8, $04200000);
  Put32At(O, 12, $6C696E6B); (* link *)
  Put32At(O, 16, $52474220); (* RGB *)
  Put32At(O, 20, $52474220);
  Put32At(O, 36, $61637370); (* acsp *)
  Put32At(O, 68, $0000F6D6); (* D50 *)
  Put32At(O, 72, $00010000);
  Put32At(O, 76, $0000D32D);
  SetLength(O.B, O.N);
  Result := O.B;
end;

(* ====================================================================== *)
(* kernels                                                                 *)
(* ====================================================================== *)

procedure MoreApplyRGB(Kind: TMoreKind; const M: TAdjustMore; var R, G, B: Double);
begin
  case Kind of
    mkBlackWhite: PixBW(M, R, G, B);
    mkSelectiveColor: PixSel(M, R, G, B);
    mkVibrance:
      (* ---- comp12 ---- a boost through the HSB fit (exact on the corpus'
         Photoshop colours), a reduction and the Saturation slider through
         Patchy's fitted model (ImgVibrance) *)
      if M.Vibrance < 0 then VibranceLegacy(M.Vibrance, M.VibSaturation, R, G, B)
      else
      begin
        PixVib(M, R, G, B, False);
        if M.VibSaturation <> 0 then VibranceLegacy(0, M.VibSaturation, R, G, B);
      end;
      (* ---- end comp12 ---- *)
    mkColorLookup: PixLut(M, R, G, B);
  end;
end;

procedure Prepare(Kind: TMoreKind; const M: TAdjustMore; out T: TAdjustMore);
begin
  T := M;
  if (Kind = mkColorLookup) and not T.LutReady then MoreCompileLut(T);
end;

procedure MoreApply8(Kind: TMoreKind; const M: TAdjustMore; R: TRaster);
var
  T: TAdjustMore;
  I, N: Integer;
  Q: PPixel;
  FR, FG, FB: Double;
begin
  Prepare(Kind, M, T);
  if MoreIsIdentity(Kind, T) or ((Kind = mkColorLookup) and not T.LutOk) then Exit;
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    FR := Q^.R / 255;
    FG := Q^.G / 255;
    FB := Q^.B / 255;
    MoreApplyRGB(Kind, T, FR, FG, FB);
    Q^.R := Round(Cl01(FR) * 255);
    Q^.G := Round(Cl01(FG) * 255);
    Q^.B := Round(Cl01(FB) * 255);
    Inc(Q);
  end;
end;

procedure MoreApply16(Kind: TMoreKind; const M: TAdjustMore; R: TRaster16);
var
  T: TAdjustMore;
  I, N: Integer;
  Q: PPixel16;
  FR, FG, FB: Double;
begin
  Prepare(Kind, M, T);
  if MoreIsIdentity(Kind, T) or ((Kind = mkColorLookup) and not T.LutOk) then Exit;
  N := R.Width * R.Height;
  if N = 0 then Exit;
  Q := R.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    FR := Q^.R / 65535;
    FG := Q^.G / 65535;
    FB := Q^.B / 65535;
    MoreApplyRGB(Kind, T, FR, FG, FB);
    Q^.R := Round(Cl01(FR) * 65535);
    Q^.G := Round(Cl01(FG) * 65535);
    Q^.B := Round(Cl01(FB) * 65535);
    Inc(Q);
  end;
end;

(* ====================================================================== *)
(* payload                                                                 *)
(* ====================================================================== *)

const
  MorePayloadVersion = 1;

procedure LW8(var O: TBOut; V: Integer);
begin
  BW8(O, V);
end;

procedure LW32(var O: TBOut; V: Integer);
begin
  BW8(O, V);
  BW8(O, V shr 8);
  BW8(O, V shr 16);
  BW8(O, V shr 24);
end;

procedure LWPx(var O: TBOut; const P: TPixel);
begin
  BW8(O, P.B); BW8(O, P.G); BW8(O, P.R); BW8(O, P.A);
end;

procedure LWBytes(var O: TBOut; const B: TBytes);
var
  I: Integer;
begin
  LW32(O, Length(B));
  for I := 0 to High(B) do BW8(O, B[I]);
end;

procedure LWStr(var O: TBOut; const S: string);
var
  U: UTF8String;
  B: TBytes;
begin
  U := UTF8String(S);
  SetLength(B, Length(U));
  if Length(U) > 0 then Move(U[1], B[0], Length(U));
  LWBytes(O, B);
end;

function AdjustMoreToBytes(const M: TAdjustMore): TBytes;
var
  O: TBOut;
  I, J: Integer;
begin
  O.B := nil;
  O.N := 0;
  LW32(O, MorePayloadVersion);
  for I := 0 to 5 do LW32(O, M.BW[I]);
  LW8(O, Ord(M.BWTint));
  LWPx(O, M.BWTintColor);
  for I := 0 to 8 do
    for J := 0 to 3 do LW32(O, M.Sel[I][J]);
  LW8(O, Ord(M.SelAbsolute));
  LW32(O, M.Vibrance);
  LW32(O, M.VibSaturation);
  LWStr(O, M.LutName);
  LWBytes(O, M.LutProfile);
  LWBytes(O, M.LutFile);
  LWStr(O, M.LutFormat);
  SetLength(O.B, O.N);
  Result := O.B;
end;

type
  TLIn = record
    B: TBytes;
    P, E: Integer;
    Ok: Boolean;
  end;

function LR8(var R: TLIn): Integer;
begin
  if R.P >= R.E then
  begin
    R.Ok := False;
    Exit(0);
  end;
  Result := R.B[R.P];
  Inc(R.P);
end;

function LR32(var R: TLIn): Integer;
var
  V: Cardinal;
begin
  V := Cardinal(LR8(R));
  V := V or (Cardinal(LR8(R)) shl 8);
  V := V or (Cardinal(LR8(R)) shl 16);
  V := V or (Cardinal(LR8(R)) shl 24);
  Result := Integer(V);
end;

function LRPx(var R: TLIn): TPixel;
begin
  Result.B := LR8(R);
  Result.G := LR8(R);
  Result.R := LR8(R);
  Result.A := LR8(R);
end;

function LRBytes(var R: TLIn): TBytes;
var
  N: Integer;
begin
  Result := nil;
  N := LR32(R);
  if (N < 0) or (N > R.E - R.P) then
  begin
    R.Ok := False;
    Exit;
  end;
  Result := Copy(R.B, R.P, N);
  Inc(R.P, N);
end;

function LRStr(var R: TLIn): string;
var
  B: TBytes;
  U: UTF8String;
begin
  B := LRBytes(R);
  SetLength(U, Length(B));
  if Length(B) > 0 then Move(B[0], U[1], Length(B));
  Result := string(U);
end;

function AdjustMoreFromBytes(const B: TBytes; Ofs, Len: Integer; out M: TAdjustMore): Boolean;
var
  R: TLIn;
  I, J: Integer;
begin
  M := AdjustMoreDefaults;
  Result := False;
  if (Ofs < 0) or (Len < 4) or (Ofs + Len > Length(B)) then Exit;
  R.B := B;
  R.P := Ofs;
  R.E := Ofs + Len;
  R.Ok := True;
  if LR32(R) < 1 then Exit;   (* later versions append fields *)
  for I := 0 to 5 do M.BW[I] := EnsureRange(LR32(R), -1000, 1000);
  M.BWTint := LR8(R) <> 0;
  M.BWTintColor := LRPx(R);
  for I := 0 to 8 do
    for J := 0 to 3 do M.Sel[I][J] := EnsureRange(LR32(R), -100, 100);
  M.SelAbsolute := LR8(R) <> 0;
  M.Vibrance := EnsureRange(LR32(R), -100, 100);
  M.VibSaturation := EnsureRange(LR32(R), -100, 100);
  M.LutName := LRStr(R);
  M.LutProfile := LRBytes(R);
  M.LutFile := LRBytes(R);
  M.LutFormat := LRStr(R);
  Result := R.Ok;
  if Result then MoreCompileLut(M);
end;

function AdjustMoreEqual(const A, B: TAdjustMore): Boolean;
var
  X, Y: TBytes;
begin
  X := AdjustMoreToBytes(A);
  Y := AdjustMoreToBytes(B);
  Result := (Length(X) = Length(Y)) and ((Length(X) = 0) or CompareMem(@X[0], @Y[0], Length(X)));
end;

end.
