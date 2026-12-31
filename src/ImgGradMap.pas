unit ImgGradMap;

(*
  FMXPaint - the Gradient Map adjustment as Photoshop stores it (adjmore
  workstream): colour stops with midpoints, opacity stops, smoothness, the
  interpolation method (Classic / Perceptual / Linear, and Smooth in newer
  versions), dither, reverse and noise gradients (seed, roughness, colour
  model, channel ranges, restrict colours, add transparency).

  ImgAdjust.TAdjustParams.GradX holds a TGradMapX; GradStart / GradEnd stay
  in TAdjustParams for older files, macros and JSON and set the colours of
  the first and last stops (GmEffective).

  INTERPOLATION. Solid gradients are drawn by the gradient engine of the
  layer effects (ImgLayerFx.FxGradientTable, derived there from
  Photoshop's gradient overlays in the psd-tools corpus): with a stop pair
  (x0, c0), (x1, c1), the midpoint m of the second stop and the
  smoothness s (0..1):
      u  = (z - x0) / (x1 - x0)
      u' = u ^ (ln 0.5 / ln m)                     (m <> 0.5)
      u" = (1 - s/2) u' + (s/2) u'^2 (3 - 2 u')    (the smoothness bend)
      c  = c0 + u" (c1 - c0)
  mixed in sRGB (Classic), linear light (Linear) or OKLab (Perceptual);
  Smooth is a Hermite spline through the stops in OKLab (approximate).
  ImgGradMapFx connects that engine (GmTableHook); without it (a program
  that does not link ImgLayerFx) this unit mixes every method as Classic.

  MAPPING. Each pixel's luminance l = (77 R + 150 G + 29 B) / 256 (8 or 16
  bits; ImgCore.Luminance / ImgHiBit.Luminance16) picks the gradient at
  z = l / max (reversed: 1 - z); the opacity stops are kept for the round
  trip but do not change the result (Photoshop's gradient map ignores the
  gradient's transparency). Dither (8 bits only) adds an ordered pattern
  of -0.5 .. +0.5 levels, by document position, before rounding.

  NOISE GRADIENTS are FMXPaint's own (Photoshop's generator is not
  published): a xorshift generator seeded with the stored seed draws, per
  channel of the colour model (RGB, HSB or Lab), 2 + 24 r knots (r =
  roughness 0..1) at random positions with random values inside the
  channel's range [min, max]; between knots the value follows
  (1 - r) smoothstep + r linear. Restrict colours limits the saturation to
  0.85 (HSB) and the chroma (Lab). The colours therefore differ from
  Photoshop's for the same seed; the parameters round-trip exactly.

  PSD 'grdm' block: u16 version (1, or 3 with a 4-byte method), u8
  reverse, u8 dither, [method], Unicode name (u32 count, UTF-16), u16
  colour stops (u32 location 0..4096, u32 midpoint 0..100, u16 colour
  space, 4 x u16 colour, u16 pad), u16 opacity stops (u32 location, u32
  midpoint, u16 opacity 0..255), u16 expansion (2), u16 interpolation
  (smoothness 0..4096), u16 length (32), u16 mode (0 solid, 1 noise), u32
  seed, u16 show transparency, u16 restrict colours, u32 roughness 0..4096,
  u16 colour model, 4 x u16 minimum, 4 x u16 maximum (0..32768 = 0..100 %),
  then two bytes (and padding) that are kept as they are. Every field is
  kept, so a block read and written again is byte for byte the same.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore,
  ImgComp13; (* comp13 *)

const
  GmMethodClassic = 'Gcls';
  GmMethodPerceptual = 'Perc';
  GmMethodLinear = 'Lnr ';
  GmMethodSmooth = 'Smoo';
  (* the noise gradient's colour model as Photoshop's binary block stores it
     (3 = RGB is Photoshop's default; 4 and 5 are FMXPaint's guess for HSB
     and Lab, kept as read) *)
  GmModelRGB = 3;
  GmModelHSB = 4;
  GmModelLab = 5;
  GmLocMax = 4096;
  GmRangeMax = 32768;
  (* entries of the tables (z = I / GmTableN) *)
  GmTableN = 4096;

type
  (* a 16-bit pixel as ImgHiBit.TPixel16 lays it out (this unit stays free
     of ImgHiBit) *)
  TGmPixel16 = packed record
    B, G, R, A: Word;
  end;
  PGmPixel16 = ^TGmPixel16;

  TGmStop = record
    Loc: Integer;        (* 0..4096 *)
    Mid: Integer;        (* 5..95 (Photoshop's range; 50 = halfway) *)
    Color: TPixel;       (* the colour (A = 255) *)
    (* Photoshop's colour as read: its colour space (0 RGB) and four 16-bit
       words; written back while Color is still their colour *)
    PsdSpace: Integer;
    PsdWords: array[0..3] of Word;
    PsdPad: Word;
  end;
  TGmStopArray = array of TGmStop;

  TGmAlpha = record
    Loc, Mid: Integer;
    Opacity: Integer;    (* 0..255 *)
  end;
  TGmAlphaArray = array of TGmAlpha;

  TGmWordArray = array of Word;
  TGmRange = array[0..3] of Integer;   (* 0..32768 = 0..100 % *)
  TGmTable = array of Double;          (* R, G, B (0..1) per entry *)
  TGmMap8 = array[0..255, 0..2] of Single;

  TGradMapX = record
    (* the gradient's name as stored (UTF-16 units, with its terminator) *)
    NameW: TGmWordArray;
    Version: Integer;    (* 1, or 3 (newer: with Method) *)
    Method: string;      (* GmMethod* (4 characters) *)
    Smooth: Integer;     (* smoothness 0..4096 = 0..100 % *)
    Stops: TGmStopArray;
    Alphas: TGmAlphaArray;
    Dither: Boolean;
    (* noise gradient *)
    Noise: Boolean;
    Seed: Cardinal;
    Roughness: Integer;  (* 0..4096 *)
    Model: Integer;      (* GmModel* *)
    MinC, MaxC: TGmRange;
    AddTransparency: Boolean;
    RestrictColors: Boolean;
    (* Photoshop's other words, kept for the round trip *)
    PsdExpansion, PsdLength, PsdMode: Integer;
    PsdTail: TBytes;     (* the bytes after the maximum colour *)
  end;

  (* the solid gradient's table: N + 1 entries of R, G, B (0..1) for
     Method (ImgGradMapFx installs ImgLayerFx's engine here) *)
  TGmTableHook = procedure(const X: TGradMapX; N: Integer; out T: TGmTable);

var
  GmTableHook: TGmTableHook = nil;

(* black to white (or A to B), two stops, Classic, smoothness 100 % *)
function GmDefaults: TGradMapX;
function GmTwoStops(const A, B: TPixel): TGradMapX;
function GmStop(Loc, Mid: Integer; const C: TPixel): TGmStop;
function GmCopy(const X: TGradMapX): TGradMapX;
function GmEqual(const A, B: TGradMapX): Boolean;
(* sorted by location (stable), clamped, at least two colour stops and two
   opacity stops *)
procedure GmNormalize(var X: TGradMapX);
(* X with its first and last colour stops set to Start / Stop (the older
   GradStart / GradEnd settings), normalized *)
function GmEffective(const X: TGradMapX; const Start, Stop: TPixel): TGradMapX;
(* first / last stop colours (by location) *)
function GmFirstColor(const X: TGradMapX): TPixel;
function GmLastColor(const X: TGradMapX): TPixel;
function GmName(const X: TGradMapX): string;
procedure GmSetName(var X: TGradMapX; const S: string);
function GmMethodValid(const M: string): Boolean;
function GmMethodCaption(const M: string): string;
(* a stop at Z (0..1) with the colour the gradient has there *)
function GmStopAt(const X: TGradMapX; Z: Double): TGmStop;

(* the gradient: N + 1 entries of R, G, B (0..1); Reverse flips it *)
procedure GmBuildTable(const X: TGradMapX; Reverse: Boolean; N: Integer; out T: TGmTable);
(* the classic engine (used when GmTableHook is nil, and by the hook for
   tests) *)
procedure GmClassicTable(const X: TGradMapX; N: Integer; out T: TGmTable);
(* the noise gradient's table (FMXPaint's generator, see above) *)
procedure GmNoiseTable(const X: TGradMapX; N: Integer; out T: TGmTable);
(* colour at Z (0..1), 8 bits *)
function GmColorAt(const X: TGradMapX; Reverse: Boolean; Z: Double): TPixel;

(* luminance 0..255 -> colour 0..255 (unrounded) *)
procedure GmBuildMap8(const X: TGradMapX; Reverse: Boolean; out M: TGmMap8);
(* the adjustment on a raster (alpha kept); OrgX, OrgY: the document
   position of R's top-left pixel (the dither pattern) *)
procedure GmApply8(R: TRaster; const X: TGradMapX; Reverse: Boolean; OrgX, OrgY: Integer);
(* the same with the table of GmBuildMap8 *)
procedure GmApplyMap8(R: TRaster; const M: TGmMap8; Dither: Boolean; OrgX, OrgY: Integer);
(* 16 bits: luminance 0..65535 -> channel words (65536 entries each) *)
procedure GmBuildTables16(const X: TGradMapX; Reverse: Boolean; var TR, TG, TB: array of Word);
procedure GmApply16(Data: Pointer; Count: Integer; const TR, TG, TB: array of Word);

(* Photoshop's 'grdm' block *)
function GmPsdRead(const D: TBytes; Ofs, Len: Integer; out X: TGradMapX;
  out Reverse: Boolean; out Exact: Boolean): Boolean;
function GmPsdWrite(const X: TGradMapX; Reverse: Boolean): TBytes;
(* True when FMXPaint draws X as Photoshop does (False: noise gradients and
   the Smooth method, which are approximated) *)
function GmMatchesPhotoshop(const X: TGradMapX): Boolean;

(* .fxp: the settings (little-endian, versioned) *)
function GmToBytes(const X: TGradMapX): TBytes;
function GmFromBytes(const B: TBytes; Ofs, Len: Integer; out X: TGradMapX): Boolean;

implementation

uses
  ImgNoiseGrad; (* pat13 *)

const
  GmBytesVersion = 1;

(* ====================================================================== *)
(* parameters                                                              *)
(* ====================================================================== *)

function GmStop(Loc, Mid: Integer; const C: TPixel): TGmStop;
begin
  Result.Loc := EnsureRange(Loc, 0, GmLocMax);
  Result.Mid := EnsureRange(Mid, 0, 100);
  Result.Color := C;
  Result.Color.A := 255;
  Result.PsdSpace := 0;
  Result.PsdWords[0] := C.R * 257;
  Result.PsdWords[1] := C.G * 257;
  Result.PsdWords[2] := C.B * 257;
  Result.PsdWords[3] := 0;
  Result.PsdPad := 0;
end;

function DefaultName: TGmWordArray;
const
  S = 'Foreground to Background';
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S) + 1);
  for I := 1 to Length(S) do Result[I - 1] := Ord(S[I]);
  Result[Length(S)] := 0;
end;

function GmTwoStops(const A, B: TPixel): TGradMapX;
var
  I: Integer;
begin
  Result.NameW := DefaultName;
  Result.Version := 1;
  Result.Method := GmMethodClassic;
  Result.Smooth := 4096;
  SetLength(Result.Stops, 2);
  Result.Stops[0] := GmStop(0, 50, A);
  Result.Stops[1] := GmStop(GmLocMax, 50, B);
  SetLength(Result.Alphas, 2);
  for I := 0 to 1 do
  begin
    Result.Alphas[I].Loc := I * GmLocMax;
    Result.Alphas[I].Mid := 50;
    Result.Alphas[I].Opacity := 255;
  end;
  Result.Dither := False;
  Result.Noise := False;
  Result.Seed := 691687736;
  Result.Roughness := 2048;
  Result.Model := GmModelRGB;
  for I := 0 to 3 do
  begin
    Result.MinC[I] := 0;
    Result.MaxC[I] := GmRangeMax;
  end;
  Result.AddTransparency := False;
  Result.RestrictColors := True;
  Result.PsdExpansion := 2;
  Result.PsdLength := 32;
  Result.PsdMode := 0;
  Result.PsdTail := nil;
end;

function GmDefaults: TGradMapX;
begin
  Result := GmTwoStops(clBlackPx, clWhitePx);
end;

function GmCopy(const X: TGradMapX): TGradMapX;
begin
  Result := X;
  Result.NameW := Copy(X.NameW, 0, Length(X.NameW));
  Result.Stops := Copy(X.Stops, 0, Length(X.Stops));
  Result.Alphas := Copy(X.Alphas, 0, Length(X.Alphas));
  Result.PsdTail := Copy(X.PsdTail, 0, Length(X.PsdTail));
end;

function GmEqual(const A, B: TGradMapX): Boolean;
var
  X, Y: TBytes;
begin
  X := GmToBytes(A);
  Y := GmToBytes(B);
  Result := (Length(X) = Length(Y)) and ((Length(X) = 0) or CompareMem(@X[0], @Y[0], Length(X)));
end;

function SpaceToRgb(Sp: Integer; const W: array of Word; out Exact: Boolean): TPixel; forward;

(* Photoshop's colour words follow the colour once it was changed *)
procedure SyncWords(var S: TGmStop);
var
  Ex: Boolean;
  C: TPixel;
begin
  C := SpaceToRgb(S.PsdSpace, S.PsdWords, Ex);
  if (C.R <> S.Color.R) or (C.G <> S.Color.G) or (C.B <> S.Color.B) then
  begin
    S.PsdSpace := 0;
    S.PsdWords[0] := S.Color.R * 257;
    S.PsdWords[1] := S.Color.G * 257;
    S.PsdWords[2] := S.Color.B * 257;
    S.PsdWords[3] := 0;
  end;
end;

procedure GmNormalize(var X: TGradMapX);
var
  I, K: Integer;
  T: TGmStop;
  A: TGmAlpha;
begin
  X := GmCopy(X);
  if Length(X.Stops) = 0 then
  begin
    SetLength(X.Stops, 2);
    X.Stops[0] := GmStop(0, 50, clBlackPx);
    X.Stops[1] := GmStop(GmLocMax, 50, clWhitePx);
  end
  else if Length(X.Stops) = 1 then
  begin
    SetLength(X.Stops, 2);
    X.Stops[1] := X.Stops[0];
    X.Stops[0].Loc := 0;
    X.Stops[1].Loc := GmLocMax;
  end;
  for I := 0 to High(X.Stops) do
  begin
    X.Stops[I].Loc := EnsureRange(X.Stops[I].Loc, 0, GmLocMax);
    X.Stops[I].Mid := EnsureRange(X.Stops[I].Mid, 0, 100);
    X.Stops[I].Color.A := 255;
    SyncWords(X.Stops[I]);
  end;
  for I := 1 to High(X.Stops) do
  begin
    T := X.Stops[I];
    K := I - 1;
    while (K >= 0) and (X.Stops[K].Loc > T.Loc) do
    begin
      X.Stops[K + 1] := X.Stops[K];
      Dec(K);
    end;
    X.Stops[K + 1] := T;
  end;
  if Length(X.Alphas) < 2 then
  begin
    SetLength(X.Alphas, 2);
    for I := 0 to 1 do
    begin
      X.Alphas[I].Loc := I * GmLocMax;
      X.Alphas[I].Mid := 50;
      X.Alphas[I].Opacity := 255;
    end;
  end;
  for I := 0 to High(X.Alphas) do
  begin
    X.Alphas[I].Loc := EnsureRange(X.Alphas[I].Loc, 0, GmLocMax);
    X.Alphas[I].Mid := EnsureRange(X.Alphas[I].Mid, 0, 100);
    X.Alphas[I].Opacity := EnsureRange(X.Alphas[I].Opacity, 0, 255);
  end;
  for I := 1 to High(X.Alphas) do
  begin
    A := X.Alphas[I];
    K := I - 1;
    while (K >= 0) and (X.Alphas[K].Loc > A.Loc) do
    begin
      X.Alphas[K + 1] := X.Alphas[K];
      Dec(K);
    end;
    X.Alphas[K + 1] := A;
  end;
  X.Smooth := EnsureRange(X.Smooth, 0, 4096);
  X.Roughness := EnsureRange(X.Roughness, 0, 4096);
  for I := 0 to 3 do
  begin
    X.MinC[I] := EnsureRange(X.MinC[I], 0, GmRangeMax);
    X.MaxC[I] := EnsureRange(X.MaxC[I], 0, GmRangeMax);
  end;
  if not GmMethodValid(X.Method) then X.Method := GmMethodClassic;
  if (X.Method <> GmMethodClassic) and (X.Version < 3) then X.Version := 3;
end;

function FirstIdx(const X: TGradMapX): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to High(X.Stops) do
    if X.Stops[I].Loc < X.Stops[Result].Loc then Result := I;
end;

function LastIdx(const X: TGradMapX): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to High(X.Stops) do
    if X.Stops[I].Loc >= X.Stops[Result].Loc then Result := I;
end;

function GmFirstColor(const X: TGradMapX): TPixel;
begin
  if Length(X.Stops) = 0 then Result := clBlackPx
  else Result := X.Stops[FirstIdx(X)].Color;
end;

function GmLastColor(const X: TGradMapX): TPixel;
begin
  if Length(X.Stops) = 0 then Result := clWhitePx
  else Result := X.Stops[LastIdx(X)].Color;
end;

function GmEffective(const X: TGradMapX; const Start, Stop: TPixel): TGradMapX;
begin
  Result := GmCopy(X);
  GmNormalize(Result);
  Result.Stops[0].Color := Start;
  Result.Stops[0].Color.A := 255;
  Result.Stops[High(Result.Stops)].Color := Stop;
  Result.Stops[High(Result.Stops)].Color.A := 255;
  SyncWords(Result.Stops[0]);
  SyncWords(Result.Stops[High(Result.Stops)]);
end;

function GmName(const X: TGradMapX): string;
var
  U: UnicodeString;
  I, N: Integer;
begin
  N := Length(X.NameW);
  while (N > 0) and (X.NameW[N - 1] = 0) do Dec(N);
  SetLength(U, N);
  for I := 0 to N - 1 do U[I + 1] := WideChar(X.NameW[I]);
  {$IFDEF FPC}
  Result := string(UTF8Encode(U));
  {$ELSE}
  Result := string(U);
  {$ENDIF}
end;

procedure GmSetName(var X: TGradMapX; const S: string);
var
  U: UnicodeString;
  I: Integer;
begin
  if S = GmName(X) then Exit;
  {$IFDEF FPC}
  U := UTF8Decode(S);
  {$ELSE}
  U := S;
  {$ENDIF}
  X.NameW := nil;
  SetLength(X.NameW, Length(U) + 1);
  for I := 1 to Length(U) do X.NameW[I - 1] := Ord(U[I]);
  X.NameW[Length(U)] := 0;
end;

function GmMethodValid(const M: string): Boolean;
begin
  Result := (M = GmMethodClassic) or (M = GmMethodPerceptual) or (M = GmMethodLinear) or
    (M = GmMethodSmooth);
end;

function GmMethodCaption(const M: string): string;
begin
  if M = GmMethodPerceptual then Result := 'Perceptual'
  else if M = GmMethodLinear then Result := 'Linear'
  else if M = GmMethodSmooth then Result := 'Smooth'
  else Result := 'Classic';
end;

(* ====================================================================== *)
(* tables                                                                  *)
(* ====================================================================== *)

(* segment parameter: the midpoint, then the smoothness bend (the formula
   of ImgLayerFx) *)
function Bend(U: Double; Mid: Integer; BendK: Double): Double;
var
  M: Double;
begin
  U := EnsureRange(U, 0, 1);
  if (Mid <> 50) and (Mid > 0) and (Mid < 100) then
  begin
    M := Mid / 100;
    U := Power(U, Ln(0.5) / Ln(M));
  end;
  Result := (1 - BendK) * U + BendK * U * U * (3 - 2 * U);
end;

procedure GmClassicTable(const X: TGradMapX; N: Integer; out T: TGmTable);
var
  G: TGradMapX;
  I, K, NS: Integer;
  Z, U, X0, X1, BendK: Double;
  C0, C1, CP, CN: TPixel; (* comp13: CP, CN *)
begin
  if N < 1 then N := 1;
  G := GmCopy(X);
  GmNormalize(G);
  SetLength(T, (N + 1) * 3);
  NS := Length(G.Stops);
  BendK := EnsureRange(G.Smooth / 4096, 0, 1) / 2;
  K := 0;
  for I := 0 to N do
  begin
    Z := I / N * GmLocMax;
    if Z <= G.Stops[0].Loc then
    begin
      C0 := G.Stops[0].Color;
      C1 := C0;
      U := 0;
    end
    else if Z >= G.Stops[NS - 1].Loc then
    begin
      C0 := G.Stops[NS - 1].Color;
      C1 := C0;
      U := 0;
    end
    else
    begin
      while (K < NS - 2) and (Z >= G.Stops[K + 1].Loc) do Inc(K);
      X0 := G.Stops[K].Loc;
      X1 := G.Stops[K + 1].Loc;
      if X1 - X0 > 1e-12 then U := (Z - X0) / (X1 - X0) else U := 1;
      (* ---- comp13 ---- more than two stops: Catmull-Rom per channel
         (ImgComp13) *)
      if (BendK > 0) and (NS > 2) then
      begin
        U := Bend(U, G.Stops[K + 1].Mid, 0);
        C0 := G.Stops[K].Color;
        C1 := G.Stops[K + 1].Color;
        if K > 0 then CP := G.Stops[K - 1].Color else CP := C0;
        if K + 2 < NS then CN := G.Stops[K + 2].Color else CN := C1;
        T[I * 3] := EnsureRange(ClassicCrChannel(CP.R, C0.R, C1.R, CN.R, U, 2 * BendK) / 255, 0, 1);
        T[I * 3 + 1] := EnsureRange(ClassicCrChannel(CP.G, C0.G, C1.G, CN.G, U, 2 * BendK) / 255, 0, 1);
        T[I * 3 + 2] := EnsureRange(ClassicCrChannel(CP.B, C0.B, C1.B, CN.B, U, 2 * BendK) / 255, 0, 1);
        Continue;
      end;
      (* ---- end comp13 ---- *)
      U := Bend(U, G.Stops[K + 1].Mid, BendK);
      C0 := G.Stops[K].Color;
      C1 := G.Stops[K + 1].Color;
    end;
    T[I * 3] := (C0.R + U * (C1.R - C0.R)) / 255;
    T[I * 3 + 1] := (C0.G + U * (C1.G - C0.G)) / 255;
    T[I * 3 + 2] := (C0.B + U * (C1.B - C0.B)) / 255;
  end;
end;

(* ---- noise gradients ---- *)

type
  TRng = record
    S: Cardinal;
  end;

function RngNext(var R: TRng): Double;
var
  V: Cardinal;
begin
  V := R.S;
  V := V xor (V shl 13);
  V := V xor (V shr 17);
  V := V xor (V shl 5);
  R.S := V;
  Result := (V shr 8) / 16777216.0;
end;

procedure HsbToRgb(H, S, V: Double; out R, G, B: Double);
var
  F, P, Q, T: Double;
  I: Integer;
begin
  H := H - Floor(H);
  H := H * 6;
  I := Trunc(H);
  F := H - I;
  P := V * (1 - S);
  Q := V * (1 - S * F);
  T := V * (1 - S * (1 - F));
  case I mod 6 of
    0: begin R := V; G := T; B := P; end;
    1: begin R := Q; G := V; B := P; end;
    2: begin R := P; G := V; B := T; end;
    3: begin R := P; G := Q; B := V; end;
    4: begin R := T; G := P; B := V; end;
  else
    begin R := V; G := P; B := Q; end;
  end;
end;

function LinToSrgbD(C: Double): Double;
begin
  if C <= 0 then Result := 0
  else if C <= 0.0031308 then Result := 12.92 * C
  else if C >= 1 then Result := 1
  else Result := 1.055 * Power(C, 1 / 2.4) - 0.055;
end;

function SrgbToLinD(C: Double): Double;
begin
  if C <= 0.04045 then Result := C / 12.92
  else Result := Power((C + 0.055) / 1.055, 2.4);
end;

(* CIE L*a*b* (D65) -> sRGB 0..1 *)
procedure LabToRgb(L, A, Bb: Double; out R, G, B: Double);
const
  Xn = 0.95047; Yn = 1.0; Zn = 1.08883;
var
  FX, FY, FZ, X, Y, Z: Double;

  function FInv(T: Double): Double;
  begin
    if T > 6 / 29 then Result := T * T * T
    else Result := 3 * Sqr(6 / 29) * (T - 4 / 29);
  end;

begin
  FY := (L + 16) / 116;
  FX := FY + A / 500;
  FZ := FY - Bb / 200;
  X := Xn * FInv(FX);
  Y := Yn * FInv(FY);
  Z := Zn * FInv(FZ);
  R := LinToSrgbD(3.2404542 * X - 1.5371385 * Y - 0.4985314 * Z);
  G := LinToSrgbD(-0.9692660 * X + 1.8760108 * Y + 0.0415560 * Z);
  B := LinToSrgbD(0.0556434 * X - 0.2040259 * Y + 1.0572252 * Z);
end;

(* ---- pat13 ---- *)
const
  GmPsNoise = True;

procedure GmPsNoiseTable(const X: TGradMapX; N: Integer; var T: TGmTable);
var
  NT: TNoiseTable;
  Lo, Hi: TNoiseRange;
  I, C, K, Model: Integer;
  P, F: Double;
begin
  for C := 0 to 3 do
  begin
    Lo[C] := X.MinC[C] / GmRangeMax;
    Hi[C] := X.MaxC[C] / GmRangeMax;
  end;
  if X.Model = GmModelHSB then Model := NoiseModelHSB
  else if X.Model = GmModelLab then Model := NoiseModelLab
  else Model := NoiseModelRGB;
  NoiseGradientTable(X.Seed, X.Roughness / 4096, Model, X.RestrictColors, False, Lo, Hi, NT);
  for I := 0 to N do
  begin
    P := I / N * (NoiseEntries - 1);
    K := Min(Floor(P), NoiseEntries - 2);
    F := P - K;
    for C := 0 to 2 do
      T[I * 3 + C] := NT[K * 4 + C] + F * (NT[(K + 1) * 4 + C] - NT[K * 4 + C]);
  end;
end;
(* ---- end pat13 ---- *)

procedure GmNoiseTable(const X: TGradMapX; N: Integer; out T: TGmTable);
var
  Rng: TRng;
  C, I, K, NK, J: Integer;
  Rough, Lo, Hi, Z, U, F, V: Double;
  KPos, KVal: array of Double;
  Ch: array[0..2] of array of Double;
  R, G, B, S, Mx, Mn, LL, AA, BB, Chroma, Lim: Double;
begin
  if N < 1 then N := 1;
  SetLength(T, (N + 1) * 3);
  (* ---- pat13 ---- Photoshop's own generator (ImgNoiseGrad); the
     knot model below is kept for nothing else *)
  if GmPsNoise then
  begin
    GmPsNoiseTable(X, N, T);
    Exit;
  end;
  (* ---- end pat13 ---- *)
  Rng.S := X.Seed;
  if Rng.S = 0 then Rng.S := $9E3779B9;
  for I := 0 to 3 do RngNext(Rng);
  Rough := EnsureRange(X.Roughness / 4096, 0, 1);
  for C := 0 to 2 do
  begin
    NK := 2 + Round(Rough * 24);
    SetLength(KPos, NK);
    SetLength(KVal, NK);
    KPos[0] := 0;
    KPos[NK - 1] := 1;
    for K := 1 to NK - 2 do KPos[K] := RngNext(Rng);
    (* sort the inner knots *)
    for K := 2 to NK - 2 do
    begin
      V := KPos[K];
      J := K - 1;
      while (J >= 1) and (KPos[J] > V) do
      begin
        KPos[J + 1] := KPos[J];
        Dec(J);
      end;
      KPos[J + 1] := V;
    end;
    Lo := Min(X.MinC[C], X.MaxC[C]) / GmRangeMax;
    Hi := Max(X.MinC[C], X.MaxC[C]) / GmRangeMax;
    for K := 0 to NK - 1 do KVal[K] := Lo + (Hi - Lo) * RngNext(Rng);
    SetLength(Ch[C], N + 1);
    K := 0;
    for I := 0 to N do
    begin
      Z := I / N;
      while (K < NK - 2) and (Z > KPos[K + 1]) do Inc(K);
      if KPos[K + 1] - KPos[K] > 1e-12 then U := (Z - KPos[K]) / (KPos[K + 1] - KPos[K])
      else U := 1;
      U := EnsureRange(U, 0, 1);
      F := (1 - Rough) * (U * U * (3 - 2 * U)) + Rough * U;
      Ch[C][I] := KVal[K] + F * (KVal[K + 1] - KVal[K]);
    end;
  end;
  for I := 0 to N do
  begin
    if X.Model = GmModelHSB then
    begin
      S := Ch[1][I];
      if X.RestrictColors then S := Min(S, 0.85);
      HsbToRgb(Ch[0][I], S, Ch[2][I], R, G, B);
    end
    else if X.Model = GmModelLab then
    begin
      LL := Ch[0][I] * 100;
      AA := Ch[1][I] * 255 - 128;
      BB := Ch[2][I] * 255 - 128;
      if X.RestrictColors then
      begin
        Chroma := Sqrt(AA * AA + BB * BB);
        Lim := 60;
        if Chroma > Lim then
        begin
          AA := AA * Lim / Chroma;
          BB := BB * Lim / Chroma;
        end;
      end;
      LabToRgb(LL, AA, BB, R, G, B);
    end
    else
    begin
      R := Ch[0][I];
      G := Ch[1][I];
      B := Ch[2][I];
      if X.RestrictColors then
      begin
        (* saturation at most 0.85 (HSV), value kept *)
        Mx := Max(R, Max(G, B));
        Mn := Min(R, Min(G, B));
        if (Mx > 0) and ((Mx - Mn) / Mx > 0.85) then
        begin
          F := 0.85 * Mx / (Mx - Mn);
          R := Mx - (Mx - R) * F;
          G := Mx - (Mx - G) * F;
          B := Mx - (Mx - B) * F;
        end;
      end;
    end;
    T[I * 3] := EnsureRange(R, 0, 1);
    T[I * 3 + 1] := EnsureRange(G, 0, 1);
    T[I * 3 + 2] := EnsureRange(B, 0, 1);
  end;
end;

procedure GmBuildTable(const X: TGradMapX; Reverse: Boolean; N: Integer; out T: TGmTable);
var
  I, C: Integer;
  V: Double;
begin
  if N < 1 then N := 1;
  if X.Noise then GmNoiseTable(X, N, T)
  else if Assigned(GmTableHook) then
  begin
    GmTableHook(X, N, T);
    if Length(T) <> (N + 1) * 3 then GmClassicTable(X, N, T);
  end
  else
    GmClassicTable(X, N, T);
  if Reverse then
    for I := 0 to N div 2 do
      for C := 0 to 2 do
      begin
        V := T[I * 3 + C];
        T[I * 3 + C] := T[(N - I) * 3 + C];
        T[(N - I) * 3 + C] := V;
      end;
end;

function GmColorAt(const X: TGradMapX; Reverse: Boolean; Z: Double): TPixel;
var
  T: TGmTable;
  K: Integer;
begin
  GmBuildTable(X, Reverse, GmTableN, T);
  K := Round(EnsureRange(Z, 0, 1) * GmTableN);
  Result := MakePixel(Round(T[K * 3] * 255), Round(T[K * 3 + 1] * 255), Round(T[K * 3 + 2] * 255));
end;

function GmStopAt(const X: TGradMapX; Z: Double): TGmStop;
begin
  Result := GmStop(Round(EnsureRange(Z, 0, 1) * GmLocMax), 50, GmColorAt(X, False, Z));
end;

(* the table at luminance L of Max (linear between entries) *)
procedure Sample(const T: TGmTable; N: Integer; Pos: Double; out R, G, B: Double);
var
  K: Integer;
  F: Double;
begin
  Pos := EnsureRange(Pos, 0, 1) * N;
  K := Trunc(Pos);
  if K >= N then
  begin
    R := T[N * 3];
    G := T[N * 3 + 1];
    B := T[N * 3 + 2];
    Exit;
  end;
  F := Pos - K;
  R := T[K * 3] + F * (T[K * 3 + 3] - T[K * 3]);
  G := T[K * 3 + 1] + F * (T[K * 3 + 4] - T[K * 3 + 1]);
  B := T[K * 3 + 2] + F * (T[K * 3 + 5] - T[K * 3 + 2]);
end;

procedure GmBuildMap8(const X: TGradMapX; Reverse: Boolean; out M: TGmMap8);
var
  T: TGmTable;
  I: Integer;
  R, G, B: Double;
begin
  GmBuildTable(X, Reverse, GmTableN, T);
  for I := 0 to 255 do
  begin
    Sample(T, GmTableN, I / 255, R, G, B);
    M[I, 0] := R * 255;
    M[I, 1] := G * 255;
    M[I, 2] := B * 255;
  end;
end;

(* an ordered pattern of -0.5 .. +0.5 (8 x 8 Bayer), shifted per channel *)
function DitherAt(X, Y, C: Integer): Single;
const
  Bayer: array[0..7, 0..7] of Byte = (
    (0, 32, 8, 40, 2, 34, 10, 42), (48, 16, 56, 24, 50, 18, 58, 26),
    (12, 44, 4, 36, 14, 46, 6, 38), (60, 28, 52, 20, 62, 30, 54, 22),
    (3, 35, 11, 43, 1, 33, 9, 41), (51, 19, 59, 27, 49, 17, 57, 25),
    (15, 47, 7, 39, 13, 45, 5, 37), (63, 31, 55, 23, 61, 29, 53, 21));
begin
  Result := (Bayer[(Y + C * 3) and 7, (X + C * 5) and 7] + 0.5) / 64 - 0.5;
end;

function RoundByte(V: Single): Byte; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 255 then Result := 255
  else Result := Trunc(V + 0.5);
end;

procedure GmApplyMap8(R: TRaster; const M: TGmMap8; Dither: Boolean; OrgX, OrgY: Integer);
var
  Map: array[0..255] of TPixel;
  I, XX, YY, L: Integer;
  Q: PPixel;
begin
  if R.Width * R.Height = 0 then Exit;
  if not Dither then
  begin
    for I := 0 to 255 do
    begin
      Map[I].R := RoundByte(M[I, 0]);
      Map[I].G := RoundByte(M[I, 1]);
      Map[I].B := RoundByte(M[I, 2]);
    end;
    Q := R.PixelPtr(0, 0);
    for I := 0 to R.Width * R.Height - 1 do
    begin
      L := Luminance(Q^);
      Q^.R := Map[L].R;
      Q^.G := Map[L].G;
      Q^.B := Map[L].B;
      Inc(Q);
    end;
    Exit;
  end;
  for YY := 0 to R.Height - 1 do
  begin
    Q := R.PixelPtr(0, YY);
    for XX := 0 to R.Width - 1 do
    begin
      L := Luminance(Q^);
      Q^.R := RoundByte(M[L, 0] + DitherAt(XX + OrgX, YY + OrgY, 0));
      Q^.G := RoundByte(M[L, 1] + DitherAt(XX + OrgX, YY + OrgY, 1));
      Q^.B := RoundByte(M[L, 2] + DitherAt(XX + OrgX, YY + OrgY, 2));
      Inc(Q);
    end;
  end;
end;

procedure GmApply8(R: TRaster; const X: TGradMapX; Reverse: Boolean; OrgX, OrgY: Integer);
var
  M: TGmMap8;
begin
  if R.Width * R.Height = 0 then Exit;
  GmBuildMap8(X, Reverse, M);
  GmApplyMap8(R, M, X.Dither, OrgX, OrgY);
end;

procedure GmBuildTables16(const X: TGradMapX; Reverse: Boolean; var TR, TG, TB: array of Word);
var
  T: TGmTable;
  I: Integer;
  R, G, B: Double;

  function W(V: Double): Word;
  begin
    V := V * 65535;
    if V <= 0 then Result := 0
    else if V >= 65535 then Result := 65535
    else Result := Trunc(V + 0.5);
  end;

begin
  GmBuildTable(X, Reverse, GmTableN, T);
  for I := 0 to Min(High(TR), 65535) do
  begin
    Sample(T, GmTableN, I / 65535, R, G, B);
    TR[I] := W(R);
    TG[I] := W(G);
    TB[I] := W(B);
  end;
end;

procedure GmApply16(Data: Pointer; Count: Integer; const TR, TG, TB: array of Word);
var
  I: Integer;
  Q: PGmPixel16;
  L: Cardinal;
begin
  if (Count <= 0) or (Length(TR) < 65536) or (Length(TG) < 65536) or (Length(TB) < 65536) then Exit;
  Q := PGmPixel16(Data);
  for I := 0 to Count - 1 do
  begin
    L := (Cardinal(Q^.R) * 77 + Cardinal(Q^.G) * 150 + Cardinal(Q^.B) * 29) shr 8;
    Q^.R := TR[L];
    Q^.G := TG[L];
    Q^.B := TB[L];
    Inc(Q);
  end;
end;

(* ====================================================================== *)
(* Photoshop                                                               *)
(* ====================================================================== *)

function BU16(const D: TBytes; P: Integer): Integer; inline;
begin
  Result := (D[P] shl 8) or D[P + 1];
end;

function BU32(const D: TBytes; P: Integer): Cardinal; inline;
begin
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

function W16To8(W: Integer): Byte;
begin
  Result := (W * 255 + 32767) div 65535;
end;

(* a stop colour in Photoshop's colour space Sp as RGB (RGB exact; HSB,
   CMYK, Lab and grey approximated) *)
function SpaceToRgb(Sp: Integer; const W: array of Word; out Exact: Boolean): TPixel;
var
  R, G, B, C, M, Y, K: Double;
begin
  Exact := Sp = 0;
  case Sp of
    1:
      begin
        HsbToRgb(W[0] / 65536, W[1] / 65535, W[2] / 65535, R, G, B);
        Result := MakePixel(Round(R * 255), Round(G * 255), Round(B * 255));
      end;
    2:
      begin
        C := 1 - W[0] / 65535; M := 1 - W[1] / 65535; Y := 1 - W[2] / 65535; K := 1 - W[3] / 65535;
        Result := MakePixel(Round(255 * (1 - C) * (1 - K)), Round(255 * (1 - M) * (1 - K)),
          Round(255 * (1 - Y) * (1 - K)));
      end;
    7:
      begin
        LabToRgb(W[0] / 100, SmallInt(W[1]) / 100, SmallInt(W[2]) / 100, R, G, B);
        Result := MakePixel(Round(R * 255), Round(G * 255), Round(B * 255));
      end;
    8:
      begin
        K := 255 - W[0] * 255 / 10000;
        Result := MakePixel(ClampF255(K), ClampF255(K), ClampF255(K));
      end;
  else
    Result := MakePixel(W16To8(W[0]), W16To8(W[1]), W16To8(W[2]));
  end;
end;

function GmPsdRead(const D: TBytes; Ofs, Len: Integer; out X: TGradMapX;
  out Reverse: Boolean; out Exact: Boolean): Boolean;
var
  Q, E, N, I, J: Integer;
  Ex, Zero: Boolean;
begin
  Result := False;
  Exact := True;
  Reverse := False;
  X := GmDefaults;
  E := Min(Length(D), Ofs + Len);
  Q := Ofs;
  if Q + 4 > E then Exit;
  X.Version := BU16(D, Q);
  if (X.Version <> 1) and (X.Version <> 3) then Exit;
  Reverse := D[Q + 2] <> 0;
  X.Dither := D[Q + 3] <> 0;
  Inc(Q, 4);
  X.Method := GmMethodClassic;
  if X.Version = 3 then
  begin
    if Q + 4 > E then Exit;
    X.Method := Chr(D[Q]) + Chr(D[Q + 1]) + Chr(D[Q + 2]) + Chr(D[Q + 3]);
    if not GmMethodValid(X.Method) then Exact := False;
    Inc(Q, 4);
  end;
  if Q + 4 > E then Exit;
  N := Integer(BU32(D, Q));
  Inc(Q, 4);
  if (N < 0) or (N > 65536) or (Q + N * 2 > E) then Exit;
  X.NameW := nil;
  SetLength(X.NameW, N);
  for I := 0 to N - 1 do X.NameW[I] := BU16(D, Q + I * 2);
  Inc(Q, N * 2);
  if Q + 2 > E then Exit;
  N := BU16(D, Q);
  Inc(Q, 2);
  if Q + N * 20 > E then Exit;
  X.Stops := nil;
  SetLength(X.Stops, N);
  for I := 0 to N - 1 do
  begin
    X.Stops[I].Loc := Integer(BU32(D, Q));
    X.Stops[I].Mid := Integer(BU32(D, Q + 4));
    X.Stops[I].PsdSpace := BU16(D, Q + 8);
    for J := 0 to 3 do X.Stops[I].PsdWords[J] := BU16(D, Q + 10 + J * 2);
    X.Stops[I].PsdPad := BU16(D, Q + 18);
    X.Stops[I].Color := SpaceToRgb(X.Stops[I].PsdSpace, X.Stops[I].PsdWords, Ex);
    if not Ex then Exact := False;
    Inc(Q, 20);
  end;
  if Q + 2 > E then Exit;
  N := BU16(D, Q);
  Inc(Q, 2);
  if Q + N * 10 > E then Exit;
  X.Alphas := nil;
  SetLength(X.Alphas, N);
  for I := 0 to N - 1 do
  begin
    X.Alphas[I].Loc := Integer(BU32(D, Q));
    X.Alphas[I].Mid := Integer(BU32(D, Q + 4));
    X.Alphas[I].Opacity := BU16(D, Q + 8);
    Inc(Q, 10);
  end;
  if Q + 8 + 4 + 4 + 4 + 2 + 16 > E then Exit;
  X.PsdExpansion := BU16(D, Q);
  X.Smooth := BU16(D, Q + 2);
  X.PsdLength := BU16(D, Q + 4);
  X.PsdMode := BU16(D, Q + 6);
  X.Noise := X.PsdMode <> 0;
  X.Seed := BU32(D, Q + 8);
  X.AddTransparency := BU16(D, Q + 12) <> 0;
  X.RestrictColors := BU16(D, Q + 14) <> 0;
  X.Roughness := Integer(BU32(D, Q + 16));
  X.Model := BU16(D, Q + 20);
  for J := 0 to 3 do X.MinC[J] := BU16(D, Q + 22 + J * 2);
  for J := 0 to 3 do X.MaxC[J] := BU16(D, Q + 30 + J * 2);
  Inc(Q, 38);
  X.PsdTail := Copy(D, Q, E - Q);
  (* the tail GmPsdWrite writes by itself (two zero bytes, padded to 4)
     is not kept, so the settings equal those of a new gradient *)
  N := 2 + (4 - (Q - Ofs + 2) mod 4) mod 4;
  if Length(X.PsdTail) = N then
  begin
    Zero := True;
    for J := 0 to N - 1 do
      if X.PsdTail[J] <> 0 then Zero := False;
    if Zero then X.PsdTail := nil;
  end;
  if (Length(X.Stops) = 0) and not X.Noise then Exact := False;
  if (X.Model <> GmModelRGB) and (X.Model <> GmModelHSB) and (X.Model <> GmModelLab) and X.Noise then
    Exact := False;
  Result := True;
end;

procedure O8(var B: TBytes; var N: Integer; V: Integer);
begin
  if N >= Length(B) then SetLength(B, Max(64, Length(B) * 2));
  B[N] := V and $FF;
  Inc(N);
end;

procedure O16(var B: TBytes; var N: Integer; V: Integer);
begin
  O8(B, N, V shr 8);
  O8(B, N, V);
end;

procedure O32(var B: TBytes; var N: Integer; V: Cardinal);
begin
  O8(B, N, Integer(V shr 24));
  O8(B, N, Integer(V shr 16));
  O8(B, N, Integer(V shr 8));
  O8(B, N, Integer(V));
end;

(* the colour words to write for a stop: as read while they still give its
   colour, else RGB from the colour *)
procedure StopWords(const S: TGmStop; out Sp: Integer; out W: array of Word);
var
  Ex: Boolean;
  C: TPixel;
  I: Integer;
begin
  C := SpaceToRgb(S.PsdSpace, S.PsdWords, Ex);
  if (C.R = S.Color.R) and (C.G = S.Color.G) and (C.B = S.Color.B) then
  begin
    Sp := S.PsdSpace;
    for I := 0 to 3 do W[I] := S.PsdWords[I];
  end
  else
  begin
    Sp := 0;
    W[0] := S.Color.R * 257;
    W[1] := S.Color.G * 257;
    W[2] := S.Color.B * 257;
    W[3] := 0;
  end;
end;

function GmPsdWrite(const X: TGradMapX; Reverse: Boolean): TBytes;
var
  B: TBytes;
  N, I, J, Sp: Integer;
  W: array[0..3] of Word;
  M: string;
begin
  B := nil;
  N := 0;
  M := X.Method;
  if not GmMethodValid(M) then M := GmMethodClassic;
  if (X.Version = 3) or (M <> GmMethodClassic) then O16(B, N, 3) else O16(B, N, 1);
  O8(B, N, Ord(Reverse));
  O8(B, N, Ord(X.Dither));
  if (X.Version = 3) or (M <> GmMethodClassic) then
    for I := 1 to 4 do O8(B, N, Ord(M[I]));
  O32(B, N, Cardinal(Length(X.NameW)));
  for I := 0 to High(X.NameW) do O16(B, N, X.NameW[I]);
  O16(B, N, Length(X.Stops));
  for I := 0 to High(X.Stops) do
  begin
    O32(B, N, Cardinal(X.Stops[I].Loc));
    O32(B, N, Cardinal(X.Stops[I].Mid));
    StopWords(X.Stops[I], Sp, W);
    O16(B, N, Sp);
    for J := 0 to 3 do O16(B, N, W[J]);
    O16(B, N, X.Stops[I].PsdPad);
  end;
  O16(B, N, Length(X.Alphas));
  for I := 0 to High(X.Alphas) do
  begin
    O32(B, N, Cardinal(X.Alphas[I].Loc));
    O32(B, N, Cardinal(X.Alphas[I].Mid));
    O16(B, N, X.Alphas[I].Opacity);
  end;
  O16(B, N, X.PsdExpansion);
  O16(B, N, X.Smooth);
  O16(B, N, X.PsdLength);
  if X.Noise then
  begin
    if X.PsdMode <> 0 then O16(B, N, X.PsdMode) else O16(B, N, 1);
  end
  else
    O16(B, N, 0);
  O32(B, N, X.Seed);
  O16(B, N, Ord(X.AddTransparency));
  O16(B, N, Ord(X.RestrictColors));
  O32(B, N, Cardinal(X.Roughness));
  O16(B, N, X.Model);
  for J := 0 to 3 do O16(B, N, X.MinC[J]);
  for J := 0 to 3 do O16(B, N, X.MaxC[J]);
  if Length(X.PsdTail) > 0 then
    for I := 0 to High(X.PsdTail) do O8(B, N, X.PsdTail[I])
  else
  begin
    O16(B, N, 0);
    while N mod 4 <> 0 do O8(B, N, 0);
  end;
  SetLength(B, N);
  Result := B;
end;

function GmMatchesPhotoshop(const X: TGradMapX): Boolean;
begin
  Result := (not X.Noise) and (X.Method <> GmMethodSmooth);
end;

(* ====================================================================== *)
(* .fxp                                                                    *)
(* ====================================================================== *)

procedure L8(var B: TBytes; var N: Integer; V: Integer);
begin
  if N >= Length(B) then SetLength(B, Max(64, Length(B) * 2));
  B[N] := V and $FF;
  Inc(N);
end;

procedure L16(var B: TBytes; var N: Integer; V: Integer);
begin
  L8(B, N, V);
  L8(B, N, V shr 8);
end;

procedure L32(var B: TBytes; var N: Integer; V: Cardinal);
begin
  L8(B, N, Integer(V));
  L8(B, N, Integer(V shr 8));
  L8(B, N, Integer(V shr 16));
  L8(B, N, Integer(V shr 24));
end;

function GmToBytes(const X: TGradMapX): TBytes;
var
  B: TBytes;
  N, I, J: Integer;
  M: string;
begin
  B := nil;
  N := 0;
  L16(B, N, GmBytesVersion);
  L16(B, N, X.Version);
  M := X.Method;
  if Length(M) <> 4 then M := GmMethodClassic;
  for I := 1 to 4 do L8(B, N, Ord(M[I]));
  L32(B, N, Cardinal(X.Smooth));
  L8(B, N, Ord(X.Dither));
  L32(B, N, Cardinal(Length(X.NameW)));
  for I := 0 to High(X.NameW) do L16(B, N, X.NameW[I]);
  L32(B, N, Cardinal(Length(X.Stops)));
  for I := 0 to High(X.Stops) do
  begin
    L32(B, N, Cardinal(X.Stops[I].Loc));
    L32(B, N, Cardinal(X.Stops[I].Mid));
    L8(B, N, X.Stops[I].Color.R);
    L8(B, N, X.Stops[I].Color.G);
    L8(B, N, X.Stops[I].Color.B);
    L16(B, N, X.Stops[I].PsdSpace);
    for J := 0 to 3 do L16(B, N, X.Stops[I].PsdWords[J]);
    L16(B, N, X.Stops[I].PsdPad);
  end;
  L32(B, N, Cardinal(Length(X.Alphas)));
  for I := 0 to High(X.Alphas) do
  begin
    L32(B, N, Cardinal(X.Alphas[I].Loc));
    L32(B, N, Cardinal(X.Alphas[I].Mid));
    L16(B, N, X.Alphas[I].Opacity);
  end;
  L8(B, N, Ord(X.Noise));
  L32(B, N, X.Seed);
  L32(B, N, Cardinal(X.Roughness));
  L16(B, N, X.Model);
  for J := 0 to 3 do L16(B, N, X.MinC[J]);
  for J := 0 to 3 do L16(B, N, X.MaxC[J]);
  L8(B, N, Ord(X.AddTransparency));
  L8(B, N, Ord(X.RestrictColors));
  L16(B, N, X.PsdExpansion);
  L16(B, N, X.PsdLength);
  L16(B, N, X.PsdMode);
  L32(B, N, Cardinal(Length(X.PsdTail)));
  for I := 0 to High(X.PsdTail) do L8(B, N, X.PsdTail[I]);
  SetLength(B, N);
  Result := B;
end;

type
  TRd = record
    B: TBytes;
    P, Lim: Integer;
    Ok: Boolean;
  end;

function R8(var R: TRd): Integer;
begin
  if R.P >= R.Lim then
  begin
    R.Ok := False;
    Exit(0);
  end;
  Result := R.B[R.P];
  Inc(R.P);
end;

function R16(var R: TRd): Integer;
begin
  Result := R8(R);
  Result := Result or (R8(R) shl 8);
end;

function R32(var R: TRd): Cardinal;
begin
  Result := Cardinal(R8(R));
  Result := Result or (Cardinal(R8(R)) shl 8);
  Result := Result or (Cardinal(R8(R)) shl 16);
  Result := Result or (Cardinal(R8(R)) shl 24);
end;

function GmFromBytes(const B: TBytes; Ofs, Len: Integer; out X: TGradMapX): Boolean;
var
  R: TRd;
  I, J, N: Integer;
begin
  X := GmDefaults;
  Result := False;
  if (Ofs < 0) or (Len < 2) or (Ofs + Len > Length(B)) then Exit;
  R.B := B;
  R.P := Ofs;
  R.Lim := Ofs + Len;
  R.Ok := True;
  if R16(R) <> GmBytesVersion then Exit;
  X.Version := R16(R);
  X.Method := '';
  for I := 1 to 4 do X.Method := X.Method + Chr(R8(R));
  X.Smooth := EnsureRange(Integer(R32(R)), 0, 4096);
  X.Dither := R8(R) <> 0;
  N := Integer(R32(R));
  if (N < 0) or (N > 4096) or (N * 2 > R.Lim - R.P) then Exit;
  X.NameW := nil;
  SetLength(X.NameW, N);
  for I := 0 to N - 1 do X.NameW[I] := R16(R);
  N := Integer(R32(R));
  if (N < 0) or (N > 1024) or (N * 23 > R.Lim - R.P) then Exit;
  X.Stops := nil;
  SetLength(X.Stops, N);
  for I := 0 to N - 1 do
  begin
    X.Stops[I].Loc := EnsureRange(Integer(R32(R)), 0, GmLocMax);
    X.Stops[I].Mid := EnsureRange(Integer(R32(R)), 0, 100);
    X.Stops[I].Color.R := R8(R);
    X.Stops[I].Color.G := R8(R);
    X.Stops[I].Color.B := R8(R);
    X.Stops[I].Color.A := 255;
    X.Stops[I].PsdSpace := R16(R);
    for J := 0 to 3 do X.Stops[I].PsdWords[J] := R16(R);
    X.Stops[I].PsdPad := R16(R);
  end;
  N := Integer(R32(R));
  if (N < 0) or (N > 1024) or (N * 10 > R.Lim - R.P) then Exit;
  X.Alphas := nil;
  SetLength(X.Alphas, N);
  for I := 0 to N - 1 do
  begin
    X.Alphas[I].Loc := EnsureRange(Integer(R32(R)), 0, GmLocMax);
    X.Alphas[I].Mid := EnsureRange(Integer(R32(R)), 0, 100);
    X.Alphas[I].Opacity := EnsureRange(R16(R), 0, 255);
  end;
  X.Noise := R8(R) <> 0;
  X.Seed := R32(R);
  X.Roughness := EnsureRange(Integer(R32(R)), 0, 4096);
  X.Model := R16(R);
  for J := 0 to 3 do X.MinC[J] := EnsureRange(R16(R), 0, GmRangeMax);
  for J := 0 to 3 do X.MaxC[J] := EnsureRange(R16(R), 0, GmRangeMax);
  X.AddTransparency := R8(R) <> 0;
  X.RestrictColors := R8(R) <> 0;
  X.PsdExpansion := R16(R);
  X.PsdLength := R16(R);
  X.PsdMode := R16(R);
  N := Integer(R32(R));
  if (N < 0) or (N > R.Lim - R.P) then Exit;
  X.PsdTail := Copy(B, R.P, N);
  Inc(R.P, N);
  if not GmMethodValid(X.Method) then X.Method := GmMethodClassic;
  Result := R.Ok;
end;

end.
