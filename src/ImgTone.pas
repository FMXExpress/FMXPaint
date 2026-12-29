unit ImgTone;

(*
  FMXPaint - colour and tone engine.

  - Histograms (luminance, R, G, B, alpha; 256 bins) of one object or of the
    composite, optionally restricted to the selection mask.
  - Curves: per-channel control points (RGB master, R, G, B, alpha) turned
    into 256-entry lookup tables with a monotone (Fritsch-Carlson) cubic
    spline, so the curve never overshoots between points.
  - Levels: input black / white / gamma and output black / white per channel.
  - Auto levels, auto contrast and auto colour from a histogram with a
    clip percentage.
  - Image modes applied to every object: grayscale, black and white
    (threshold, ordered or Floyd-Steinberg), indexed colour with a palette
    shared by all objects, sepia / duotone.

  Lookup tables are applied mask-aware: the result is blended with the
  original by the selection value, exactly like ImgFilters.ApplyFilter.
  Per-channel tables are applied first, then the master table.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgGif;

type
  (* channel of a curve or levels set *)
  TToneChannel = (tcMaster, tcRed, tcGreen, tcBlue, tcAlpha);
  (* channel of a histogram *)
  THistChannel = (hcLuminance, hcRed, hcGreen, hcBlue, hcAlpha);

  THistogram = array[0..255] of Int64;

  TToneHistograms = record
    Lum, R, G, B, A: THistogram;
    (* number of pixels counted in Lum/R/G/B (fully transparent pixels are
       left out of those; Alpha counts every pixel considered) *)
    Count: Int64;
    AlphaCount: Int64;
  end;

  TToneLut = array[0..255] of Byte;

  TToneLuts = record
    R, G, B, A: TToneLut;
  end;

  TCurvePoint = record
    X, Y: Integer; (* 0..255 *)
  end;
  TCurvePoints = array of TCurvePoint;

  TCurveSet = record
    Points: array[TToneChannel] of TCurvePoints;
  end;

  TLevelsParams = record
    InBlack, InWhite: Integer;    (* 0..255, InBlack < InWhite *)
    Gamma: Single;                (* 0.10..9.99, 1 = linear, >1 brightens midtones *)
    OutBlack, OutWhite: Integer;  (* 0..255; OutBlack > OutWhite inverts *)
  end;

  TLevelsSet = array[TToneChannel] of TLevelsParams;

  TAutoTone = (atLevels, atContrast, atColor);

  TBWMethod = (bwThreshold, bwOrdered, bwFloydSteinberg);

const
  ToneChannelNames: array[TToneChannel] of string =
    ('RGB', 'Red', 'Green', 'Blue', 'Alpha');
  HistChannelNames: array[THistChannel] of string =
    ('Luminance', 'Red', 'Green', 'Blue', 'Alpha');
  MinGamma = 0.10;
  MaxGamma = 9.99;
  DefaultAutoClip = 0.5; (* percent *)
  SepiaInk: TPixel = (B: 60; G: 104; R: 150; A: 255);
  SepiaPaper: TPixel = (B: 228; G: 246; R: 255; A: 255);

(* ---------- histograms ---------- *)

procedure HistogramClear(out H: TToneHistograms);
(* Adds the pixels of R. When Mask is non-nil and not empty, only pixels with a
   non-zero mask value count; raster (x,y) is mask (x+OffX, y+OffY), outside the
   mask counts as unselected. *)
procedure HistogramAdd(var H: TToneHistograms; R: TRaster; Mask: TMask; OffX, OffY: Integer);
(* histogram of Doc[Index] (selection-restricted when UseSelection and Doc has one) *)
procedure ObjectHistogram(Doc: TImgDocument; Index: Integer; UseSelection: Boolean;
  out H: TToneHistograms);
(* histogram of the composite of all visible objects *)
procedure CompositeHistogram(Doc: TImgDocument; UseSelection: Boolean; out H: TToneHistograms);
function HistChannel(const H: TToneHistograms; C: THistChannel): THistogram;
function HistogramMax(const Bins: THistogram): Int64;
(* Median = smallest bin where the cumulative count reaches half *)
procedure HistogramStats(const Bins: THistogram; out Count: Int64;
  out Mean, Median, StdDev: Double);
(* Low/high bins after skipping ClipPercent % of the count at each end.
   Empty histogram gives 0 / 255. *)
procedure FindClipPoints(const Bins: THistogram; ClipPercent: Single; out Lo, Hi: Integer);

(* ---------- lookup tables ---------- *)

procedure IdentityLut(out L: TToneLut);
procedure IdentityLuts(out L: TToneLuts);
function LutIsIdentity(const L: TToneLut): Boolean;
function LutsAreIdentity(const L: TToneLuts): Boolean;
(* Result[i] = Outer[Inner[i]] *)
procedure ComposeLut(const Inner, Outer: TToneLut; out Res: TToneLut);
(* Applies the tables in place. Mask non-nil and not empty: blend by mask value,
   raster (x,y) = mask (x+OffX, y+OffY), outside the mask = unselected. *)
procedure ApplyToneLuts(R: TRaster; Mask: TMask; OffX, OffY: Integer; const L: TToneLuts);

(* ---------- curves ---------- *)

procedure CurveReset(var Pts: TCurvePoints);  (* (0,0) - (255,255) *)
procedure CurveSetReset(out S: TCurveSet);
function CurveIsIdentity(const Pts: TCurvePoints): Boolean;
(* inserts in X order (clamped to 0..255); a point with the same X is replaced.
   Returns the index of the point. *)
function CurveAddPoint(var Pts: TCurvePoints; X, Y: Integer): Integer;
procedure CurveDeletePoint(var Pts: TCurvePoints; Index: Integer);
(* Sorted copy with unique X, clamped *)
function CurveNormalize(const Pts: TCurvePoints): TCurvePoints;
(* Monotone cubic through the points; flat outside the first/last point.
   0 points = identity, 1 point = constant. *)
procedure BuildCurveLut(const Pts: TCurvePoints; out Lut: TToneLut);
(* Same spline at a fractional X, result 0..255 unclamped-to-byte *)
function EvalCurve(const Pts: TCurvePoints; X: Single): Single;
procedure CurveSetToLuts(const S: TCurveSet; out L: TToneLuts);
function CurveSetIsIdentity(const S: TCurveSet): Boolean;
(* Text preset (.crv):
     FMXPaint Curves 1
     RGB: 0,0 128,150 255,255
     Red: 0,0 255,255
     ...
   Lines starting with # are comments. Missing channels are identity. *)
procedure CurveSetSaveToStrings(const S: TCurveSet; List: TStrings);
function CurveSetLoadFromStrings(out S: TCurveSet; List: TStrings): Boolean;
procedure CurveSetSaveToFile(const S: TCurveSet; const FileName: string);
function CurveSetLoadFromFile(out S: TCurveSet; const FileName: string): Boolean;

(* ---------- levels ---------- *)

procedure LevelsReset(out P: TLevelsParams);
procedure LevelsSetReset(out S: TLevelsSet);
function LevelsIsIdentity(const P: TLevelsParams): Boolean;
procedure BuildLevelsLut(const P: TLevelsParams; out Lut: TToneLut);
procedure LevelsSetToLuts(const S: TLevelsSet; out L: TToneLuts);
(* input value the gamma (midtone) handle sits at *)
function LevelsGammaPos(const P: TLevelsParams): Single;
(* gamma that puts the midtone handle at input value Pos *)
function LevelsGammaFromPos(const P: TLevelsParams; Pos: Single): Single;

(* ---------- auto tone ---------- *)

(* atLevels: per-channel black/white stretch (R, G, B separately).
   atContrast: one black/white point from R+G+B together, set on the master
   channel, so hues are kept.
   atColor: per-channel stretch plus per-channel gamma that pulls the
   channel means together (removes colour casts). *)
procedure AutoToneLevels(const H: TToneHistograms; Kind: TAutoTone; ClipPercent: Single;
  out S: TLevelsSet);
(* Histogram of Doc.Active (selection-aware), AutoToneLevels, apply to the
   active object. Returns False if nothing changed. No undo push. *)
function AutoToneObject(Doc: TImgDocument; Kind: TAutoTone; ClipPercent: Single): Boolean;

(* ---------- image modes ---------- *)

procedure RasterToGrayscale(R: TRaster);
(* PatOffX/PatOffY shift the ordered-dither pattern (pass the object's Left/Top
   so the pattern lines up across objects). *)
procedure RasterToBlackWhite(R: TRaster; Threshold: Byte; Method: TBWMethod;
  PatOffX: Integer = 0; PatOffY: Integer = 0);
(* luminance 0 -> black, 128 -> Ink, 255 -> Paper (smooth in between) *)
procedure RasterToDuotone(R: TRaster; const Ink, Paper: TPixel);
procedure DuotoneLuts(const Ink, Paper: TPixel; out L: TToneLuts);

(* whole document: every object, mask ignored, alpha kept *)
procedure DocToGrayscale(Doc: TImgDocument);
procedure DocToBlackWhite(Doc: TImgDocument; Threshold: Byte; Method: TBWMethod);
procedure DocToDuotone(Doc: TImgDocument; const Ink, Paper: TPixel);
procedure DocToSepia(Doc: TImgDocument);
(* One palette of at most Colors (2..256) entries shared by every object (built
   by ImgGif.QuantizeRaster over all objects); every pixel is mapped to it.
   Alpha is kept. When any object has pixels with alpha < 128 the palette holds
   at most 255 colours. Returns the palette size. *)
function DocToIndexed(Doc: TImgDocument; Colors: Integer; Dither: TGifDither): Integer;
(* the same on a single raster (for previews) *)
function RasterToIndexed(R: TRaster; Colors: Integer; Dither: TGifDither): Integer;
(* number of distinct RGB colours of opaque-ish (A > 0) pixels *)
function CountColors(R: TRaster): Integer;

implementation

(* ====================================================================== *)
(* histograms                                                              *)
(* ====================================================================== *)

procedure HistogramClear(out H: TToneHistograms);
begin
  FillChar(H, SizeOf(H), 0);
end;

procedure HistogramAdd(var H: TToneHistograms; R: TRaster; Mask: TMask; OffX, OffY: Integer);
var
  X, Y, MY: Integer;
  P: PPixel;
  UseMask: Boolean;
  MRow: PByte;
  M: Byte;
begin
  if (R = nil) or (R.Width = 0) or (R.Height = 0) then Exit;
  UseMask := (Mask <> nil) and not Mask.IsEmpty;
  for Y := 0 to R.Height - 1 do
  begin
    MRow := nil;
    if UseMask then
    begin
      MY := Y + OffY;
      if (MY < 0) or (MY >= Mask.Height) then Continue;
      MRow := Mask.RowPtr(MY);
    end;
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if UseMask then
      begin
        if (X + OffX < 0) or (X + OffX >= Mask.Width) then M := 0
        else M := (MRow + X + OffX)^;
        if M = 0 then
        begin
          Inc(P);
          Continue;
        end;
      end;
      Inc(H.A[P^.A]);
      Inc(H.AlphaCount);
      if P^.A > 0 then
      begin
        Inc(H.R[P^.R]);
        Inc(H.G[P^.G]);
        Inc(H.B[P^.B]);
        Inc(H.Lum[Luminance(P^)]);
        Inc(H.Count);
      end;
      Inc(P);
    end;
  end;
end;

procedure ObjectHistogram(Doc: TImgDocument; Index: Integer; UseSelection: Boolean;
  out H: TToneHistograms);
var
  O: TImgObject;
  M: TMask;
begin
  HistogramClear(H);
  if (Doc = nil) or (Index < 0) or (Index >= Doc.Count) then Exit;
  O := Doc[Index];
  if UseSelection and Doc.HasSelection then M := Doc.Mask else M := nil;
  HistogramAdd(H, O.Raster, M, O.Left, O.Top);
end;

procedure CompositeHistogram(Doc: TImgDocument; UseSelection: Boolean; out H: TToneHistograms);
var
  C: TRaster;
  M: TMask;
begin
  HistogramClear(H);
  if Doc = nil then Exit;
  C := TRaster.Create(0, 0);
  try
    Doc.Composite(C, False);
    if UseSelection and Doc.HasSelection then M := Doc.Mask else M := nil;
    HistogramAdd(H, C, M, 0, 0);
  finally
    C.Free;
  end;
end;

function HistChannel(const H: TToneHistograms; C: THistChannel): THistogram;
begin
  case C of
    hcRed: Result := H.R;
    hcGreen: Result := H.G;
    hcBlue: Result := H.B;
    hcAlpha: Result := H.A;
  else
    Result := H.Lum;
  end;
end;

function HistogramMax(const Bins: THistogram): Int64;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to 255 do
    if Bins[I] > Result then Result := Bins[I];
end;

procedure HistogramStats(const Bins: THistogram; out Count: Int64;
  out Mean, Median, StdDev: Double);
var
  I: Integer;
  S, S2, V: Double;
  Cum, Half: Int64;
begin
  Count := 0;
  S := 0;
  S2 := 0;
  for I := 0 to 255 do
  begin
    Inc(Count, Bins[I]);
    S := S + Bins[I] * (1.0 * I);
    S2 := S2 + Bins[I] * (1.0 * I) * I;
  end;
  if Count = 0 then
  begin
    Mean := 0; Median := 0; StdDev := 0;
    Exit;
  end;
  Mean := S / Count;
  V := S2 / Count - Mean * Mean;
  if V < 0 then V := 0;
  StdDev := Sqrt(V);
  Half := (Count + 1) div 2;
  Cum := 0;
  Median := 255;
  for I := 0 to 255 do
  begin
    Inc(Cum, Bins[I]);
    if Cum >= Half then
    begin
      Median := I;
      Break;
    end;
  end;
end;

procedure FindClipPoints(const Bins: THistogram; ClipPercent: Single; out Lo, Hi: Integer);
var
  I: Integer;
  Total, Limit, Cum: Int64;
begin
  Lo := 0;
  Hi := 255;
  Total := 0;
  for I := 0 to 255 do Inc(Total, Bins[I]);
  if Total = 0 then Exit;
  if ClipPercent < 0 then ClipPercent := 0;
  if ClipPercent > 49 then ClipPercent := 49;
  Limit := Trunc(Total * ClipPercent / 100);
  Cum := 0;
  for I := 0 to 255 do
  begin
    Inc(Cum, Bins[I]);
    if Cum > Limit then
    begin
      Lo := I;
      Break;
    end;
  end;
  Cum := 0;
  for I := 255 downto 0 do
  begin
    Inc(Cum, Bins[I]);
    if Cum > Limit then
    begin
      Hi := I;
      Break;
    end;
  end;
  if Hi < Lo then
  begin
    I := Lo; Lo := Hi; Hi := I;
  end;
end;

(* ====================================================================== *)
(* lookup tables                                                           *)
(* ====================================================================== *)

procedure IdentityLut(out L: TToneLut);
var
  I: Integer;
begin
  for I := 0 to 255 do L[I] := I;
end;

procedure IdentityLuts(out L: TToneLuts);
begin
  IdentityLut(L.R);
  IdentityLut(L.G);
  IdentityLut(L.B);
  IdentityLut(L.A);
end;

function LutIsIdentity(const L: TToneLut): Boolean;
var
  I: Integer;
begin
  for I := 0 to 255 do
    if L[I] <> I then Exit(False);
  Result := True;
end;

function LutsAreIdentity(const L: TToneLuts): Boolean;
begin
  Result := LutIsIdentity(L.R) and LutIsIdentity(L.G) and LutIsIdentity(L.B) and
    LutIsIdentity(L.A);
end;

procedure ComposeLut(const Inner, Outer: TToneLut; out Res: TToneLut);
var
  I: Integer;
  T: TToneLut;
begin
  for I := 0 to 255 do T[I] := Outer[Inner[I]];
  Res := T;
end;

procedure ApplyToneLuts(R: TRaster; Mask: TMask; OffX, OffY: Integer; const L: TToneLuts);
var
  X, Y, MY, M: Integer;
  P: PPixel;
  UseMask: Boolean;
  MRow: PByte;
  Q: TPixel;
begin
  if (R = nil) or (R.Width = 0) or (R.Height = 0) then Exit;
  UseMask := (Mask <> nil) and not Mask.IsEmpty;
  for Y := 0 to R.Height - 1 do
  begin
    MRow := nil;
    if UseMask then
    begin
      MY := Y + OffY;
      if (MY < 0) or (MY >= Mask.Height) then Continue;
      MRow := Mask.RowPtr(MY);
    end;
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if not UseMask then
      begin
        P^.R := L.R[P^.R];
        P^.G := L.G[P^.G];
        P^.B := L.B[P^.B];
        P^.A := L.A[P^.A];
      end
      else
      begin
        if (X + OffX < 0) or (X + OffX >= Mask.Width) then M := 0
        else M := (MRow + X + OffX)^;
        if M = 255 then
        begin
          P^.R := L.R[P^.R];
          P^.G := L.G[P^.G];
          P^.B := L.B[P^.B];
          P^.A := L.A[P^.A];
        end
        else if M > 0 then
        begin
          Q := P^;
          P^.R := Q.R + ((Integer(L.R[Q.R]) - Q.R) * M + 127) div 255;
          P^.G := Q.G + ((Integer(L.G[Q.G]) - Q.G) * M + 127) div 255;
          P^.B := Q.B + ((Integer(L.B[Q.B]) - Q.B) * M + 127) div 255;
          P^.A := Q.A + ((Integer(L.A[Q.A]) - Q.A) * M + 127) div 255;
        end;
      end;
      Inc(P);
    end;
  end;
end;

(* ====================================================================== *)
(* curves                                                                  *)
(* ====================================================================== *)

function ClampI(V, Lo, Hi: Integer): Integer; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;

procedure CurveReset(var Pts: TCurvePoints);
begin
  SetLength(Pts, 2);
  Pts[0].X := 0; Pts[0].Y := 0;
  Pts[1].X := 255; Pts[1].Y := 255;
end;

procedure CurveSetReset(out S: TCurveSet);
var
  C: TToneChannel;
begin
  for C := Low(TToneChannel) to High(TToneChannel) do
  begin
    S.Points[C] := nil;
    CurveReset(S.Points[C]);
  end;
end;

function CurveNormalize(const Pts: TCurvePoints): TCurvePoints;
var
  I, J, N: Integer;
  P: TCurvePoint;
  Found: Boolean;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(Pts) do
  begin
    P.X := ClampI(Pts[I].X, 0, 255);
    P.Y := ClampI(Pts[I].Y, 0, 255);
    Found := False;
    for J := 0 to N - 1 do
      if Result[J].X = P.X then
      begin
        Result[J] := P; (* later point wins *)
        Found := True;
        Break;
      end;
    if Found then Continue;
    SetLength(Result, N + 1);
    J := N;
    while (J > 0) and (Result[J - 1].X > P.X) do
    begin
      Result[J] := Result[J - 1];
      Dec(J);
    end;
    Result[J] := P;
    Inc(N);
  end;
end;

function CurveIsIdentity(const Pts: TCurvePoints): Boolean;
var
  L: TToneLut;
begin
  BuildCurveLut(Pts, L);
  Result := LutIsIdentity(L);
end;

function CurveAddPoint(var Pts: TCurvePoints; X, Y: Integer): Integer;
var
  I, N: Integer;
begin
  X := ClampI(X, 0, 255);
  Y := ClampI(Y, 0, 255);
  for I := 0 to High(Pts) do
    if Pts[I].X = X then
    begin
      Pts[I].Y := Y;
      Exit(I);
    end;
  N := Length(Pts);
  SetLength(Pts, N + 1);
  I := N;
  while (I > 0) and (Pts[I - 1].X > X) do
  begin
    Pts[I] := Pts[I - 1];
    Dec(I);
  end;
  Pts[I].X := X;
  Pts[I].Y := Y;
  Result := I;
end;

procedure CurveDeletePoint(var Pts: TCurvePoints; Index: Integer);
var
  I: Integer;
begin
  if (Index < 0) or (Index > High(Pts)) then Exit;
  for I := Index to High(Pts) - 1 do Pts[I] := Pts[I + 1];
  SetLength(Pts, Length(Pts) - 1);
end;

type
  TDblArr = array of Double;

(* Fritsch-Carlson tangents for sorted, unique-X points *)
procedure MonotoneTangents(const P: TCurvePoints; out M: TDblArr);
var
  N, K: Integer;
  D: TDblArr;
  A, B, S, T: Double;
begin
  N := Length(P);
  SetLength(M, N);
  if N < 2 then
  begin
    if N = 1 then M[0] := 0;
    Exit;
  end;
  SetLength(D, N - 1);
  for K := 0 to N - 2 do
    D[K] := (P[K + 1].Y - P[K].Y) / (P[K + 1].X - P[K].X);
  M[0] := D[0];
  M[N - 1] := D[N - 2];
  for K := 1 to N - 2 do
    if D[K - 1] * D[K] <= 0 then M[K] := 0
    else M[K] := (D[K - 1] + D[K]) / 2;
  for K := 0 to N - 2 do
  begin
    if D[K] = 0 then
    begin
      M[K] := 0;
      M[K + 1] := 0;
      Continue;
    end;
    A := M[K] / D[K];
    B := M[K + 1] / D[K];
    (* a tangent of the wrong sign would overshoot *)
    if A < 0 then begin M[K] := 0; A := 0; end;
    if B < 0 then begin M[K + 1] := 0; B := 0; end;
    S := A * A + B * B;
    if S > 9 then
    begin
      T := 3 / Sqrt(S);
      M[K] := T * A * D[K];
      M[K + 1] := T * B * D[K];
    end;
  end;
end;

function EvalSorted(const P: TCurvePoints; const M: TDblArr; X: Double): Double;
var
  N, K: Integer;
  H, T, T2, T3: Double;
begin
  N := Length(P);
  if N = 0 then Exit(X);
  if (N = 1) or (X <= P[0].X) then Exit(P[0].Y);
  if X >= P[N - 1].X then Exit(P[N - 1].Y);
  K := 0;
  while (K < N - 2) and (X > P[K + 1].X) do Inc(K);
  H := P[K + 1].X - P[K].X;
  T := (X - P[K].X) / H;
  T2 := T * T;
  T3 := T2 * T;
  Result := (2 * T3 - 3 * T2 + 1) * P[K].Y + (T3 - 2 * T2 + T) * H * M[K] +
    (-2 * T3 + 3 * T2) * P[K + 1].Y + (T3 - T2) * H * M[K + 1];
end;

function EvalCurve(const Pts: TCurvePoints; X: Single): Single;
var
  P: TCurvePoints;
  M: TDblArr;
begin
  P := CurveNormalize(Pts);
  MonotoneTangents(P, M);
  Result := EvalSorted(P, M, X);
end;

procedure BuildCurveLut(const Pts: TCurvePoints; out Lut: TToneLut);
var
  P: TCurvePoints;
  M: TDblArr;
  I: Integer;
begin
  P := CurveNormalize(Pts);
  if Length(P) = 0 then
  begin
    IdentityLut(Lut);
    Exit;
  end;
  MonotoneTangents(P, M);
  for I := 0 to 255 do
    Lut[I] := ClampI(Round(EvalSorted(P, M, I)), 0, 255);
end;

procedure CurveSetToLuts(const S: TCurveSet; out L: TToneLuts);
var
  Master: TToneLut;
begin
  BuildCurveLut(S.Points[tcMaster], Master);
  BuildCurveLut(S.Points[tcRed], L.R);
  BuildCurveLut(S.Points[tcGreen], L.G);
  BuildCurveLut(S.Points[tcBlue], L.B);
  BuildCurveLut(S.Points[tcAlpha], L.A);
  ComposeLut(L.R, Master, L.R);
  ComposeLut(L.G, Master, L.G);
  ComposeLut(L.B, Master, L.B);
end;

function CurveSetIsIdentity(const S: TCurveSet): Boolean;
var
  L: TToneLuts;
begin
  CurveSetToLuts(S, L);
  Result := LutsAreIdentity(L);
end;

const
  CrvHeader = 'FMXPaint Curves 1';

procedure CurveSetSaveToStrings(const S: TCurveSet; List: TStrings);
var
  C: TToneChannel;
  I: Integer;
  Line: string;
  P: TCurvePoints;
begin
  List.Clear;
  List.Add(CrvHeader);
  for C := Low(TToneChannel) to High(TToneChannel) do
  begin
    P := CurveNormalize(S.Points[C]);
    Line := ToneChannelNames[C] + ':';
    for I := 0 to High(P) do
      Line := Line + ' ' + IntToStr(P[I].X) + ',' + IntToStr(P[I].Y);
    List.Add(Line);
  end;
end;

function CurveSetLoadFromStrings(out S: TCurveSet; List: TStrings): Boolean;
var
  I, K, Cm, X, Y: Integer;
  Line, Name, Rest, Tok: string;
  C, Found: TToneChannel;
  Ok, HaveAny: Boolean;
  Pts: TCurvePoints;
begin
  CurveSetReset(S);
  HaveAny := False;
  for I := 0 to List.Count - 1 do
  begin
    Line := Trim(List[I]);
    if (Line = '') or (Line[1] = '#') then Continue;
    if SameText(Line, CrvHeader) then
    begin
      HaveAny := True;
      Continue;
    end;
    K := Pos(':', Line);
    if K = 0 then Continue;
    Name := Trim(Copy(Line, 1, K - 1));
    Rest := Trim(Copy(Line, K + 1, MaxInt));
    Ok := False;
    Found := tcMaster;
    for C := Low(TToneChannel) to High(TToneChannel) do
      if SameText(Name, ToneChannelNames[C]) or
        (SameText(Name, 'Master') and (C = tcMaster)) then
      begin
        Found := C;
        Ok := True;
        Break;
      end;
    if not Ok then Continue;
    Pts := nil;
    Rest := StringReplace(Rest, #9, ' ', [rfReplaceAll]) + ' ';
    while Rest <> '' do
    begin
      K := Pos(' ', Rest);
      Tok := Trim(Copy(Rest, 1, K - 1));
      Delete(Rest, 1, K);
      Rest := TrimLeft(Rest);
      if Tok = '' then Continue;
      Cm := Pos(',', Tok);
      if Cm = 0 then Exit(False);
      if not TryStrToInt(Copy(Tok, 1, Cm - 1), X) then Exit(False);
      if not TryStrToInt(Copy(Tok, Cm + 1, MaxInt), Y) then Exit(False);
      CurveAddPoint(Pts, X, Y);
    end;
    if Length(Pts) = 0 then CurveReset(Pts);
    S.Points[Found] := Pts;
    HaveAny := True;
  end;
  Result := HaveAny;
end;

procedure CurveSetSaveToFile(const S: TCurveSet; const FileName: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    CurveSetSaveToStrings(S, L);
    L.SaveToFile(FileName);
  finally
    L.Free;
  end;
end;

function CurveSetLoadFromFile(out S: TCurveSet; const FileName: string): Boolean;
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.LoadFromFile(FileName);
    Result := CurveSetLoadFromStrings(S, L);
  finally
    L.Free;
  end;
end;

(* ====================================================================== *)
(* levels                                                                  *)
(* ====================================================================== *)

procedure LevelsReset(out P: TLevelsParams);
begin
  P.InBlack := 0;
  P.InWhite := 255;
  P.Gamma := 1;
  P.OutBlack := 0;
  P.OutWhite := 255;
end;

procedure LevelsSetReset(out S: TLevelsSet);
var
  C: TToneChannel;
begin
  for C := Low(TToneChannel) to High(TToneChannel) do LevelsReset(S[C]);
end;

function LevelsIsIdentity(const P: TLevelsParams): Boolean;
var
  L: TToneLut;
begin
  BuildLevelsLut(P, L);
  Result := LutIsIdentity(L);
end;

procedure BuildLevelsLut(const P: TLevelsParams; out Lut: TToneLut);
var
  I, B, W: Integer;
  T, G: Double;
begin
  B := ClampI(P.InBlack, 0, 254);
  W := ClampI(P.InWhite, B + 1, 255);
  G := P.Gamma;
  if G < MinGamma then G := MinGamma;
  if G > MaxGamma then G := MaxGamma;
  for I := 0 to 255 do
  begin
    T := (I - B) / (W - B);
    if T < 0 then T := 0;
    if T > 1 then T := 1;
    if (T > 0) and (T < 1) and (G <> 1) then T := Power(T, 1 / G);
    Lut[I] := ClampI(Round(P.OutBlack + T * (P.OutWhite - P.OutBlack)), 0, 255);
  end;
end;

procedure LevelsSetToLuts(const S: TLevelsSet; out L: TToneLuts);
var
  Master: TToneLut;
begin
  BuildLevelsLut(S[tcMaster], Master);
  BuildLevelsLut(S[tcRed], L.R);
  BuildLevelsLut(S[tcGreen], L.G);
  BuildLevelsLut(S[tcBlue], L.B);
  BuildLevelsLut(S[tcAlpha], L.A);
  ComposeLut(L.R, Master, L.R);
  ComposeLut(L.G, Master, L.G);
  ComposeLut(L.B, Master, L.B);
end;

function LevelsGammaPos(const P: TLevelsParams): Single;
var
  G: Single;
begin
  G := P.Gamma;
  if G < MinGamma then G := MinGamma;
  if G > MaxGamma then G := MaxGamma;
  Result := P.InBlack + (P.InWhite - P.InBlack) * Power(0.5, G);
end;

function LevelsGammaFromPos(const P: TLevelsParams; Pos: Single): Single;
var
  T: Double;
begin
  if P.InWhite <= P.InBlack then Exit(1);
  T := (Pos - P.InBlack) / (P.InWhite - P.InBlack);
  if T < 0.001 then T := 0.001;
  if T > 0.999 then T := 0.999;
  Result := Ln(T) / Ln(0.5);
  if Result < MinGamma then Result := MinGamma;
  if Result > MaxGamma then Result := MaxGamma;
end;

(* ====================================================================== *)
(* auto tone                                                               *)
(* ====================================================================== *)

procedure StretchParams(const Bins: THistogram; ClipPercent: Single; out P: TLevelsParams);
var
  Lo, Hi: Integer;
begin
  LevelsReset(P);
  FindClipPoints(Bins, ClipPercent, Lo, Hi);
  if Hi - Lo < 2 then Exit; (* flat channel: leave it alone *)
  P.InBlack := Lo;
  P.InWhite := Hi;
end;

(* mean of Bins after mapping through Lut, normalised to 0..1 *)
function MappedMean(const Bins: THistogram; const Lut: TToneLut): Double;
var
  I: Integer;
  S: Double;
  N: Int64;
begin
  S := 0;
  N := 0;
  for I := 0 to 255 do
  begin
    S := S + Bins[I] * (1.0 * Lut[I]);
    Inc(N, Bins[I]);
  end;
  if N = 0 then Result := 0.5 else Result := S / N / 255;
end;

procedure AutoToneLevels(const H: TToneHistograms; Kind: TAutoTone; ClipPercent: Single;
  out S: TLevelsSet);
var
  Sum: THistogram;
  I: Integer;
  L: TToneLut;
  MR, MG, MB, Target: Double;

  function GammaFor(Mean: Double): Single;
  begin
    if (Mean <= 0.02) or (Mean >= 0.98) or (Target <= 0.02) or (Target >= 0.98) then
      Exit(1);
    (* out = t^(1/g): choose g so that Mean maps to Target *)
    Result := Ln(Mean) / Ln(Target);
    if Result < 0.33 then Result := 0.33;
    if Result > 3 then Result := 3;
    if Abs(Result - 1) < 0.01 then Result := 1;
  end;

begin
  LevelsSetReset(S);
  if H.Count = 0 then Exit;
  case Kind of
    atContrast:
      begin
        for I := 0 to 255 do Sum[I] := H.R[I] + H.G[I] + H.B[I];
        StretchParams(Sum, ClipPercent, S[tcMaster]);
      end;
    atLevels, atColor:
      begin
        StretchParams(H.R, ClipPercent, S[tcRed]);
        StretchParams(H.G, ClipPercent, S[tcGreen]);
        StretchParams(H.B, ClipPercent, S[tcBlue]);
        if Kind = atColor then
        begin
          BuildLevelsLut(S[tcRed], L);
          MR := MappedMean(H.R, L);
          BuildLevelsLut(S[tcGreen], L);
          MG := MappedMean(H.G, L);
          BuildLevelsLut(S[tcBlue], L);
          MB := MappedMean(H.B, L);
          Target := (MR + MG + MB) / 3;
          S[tcRed].Gamma := GammaFor(MR);
          S[tcGreen].Gamma := GammaFor(MG);
          S[tcBlue].Gamma := GammaFor(MB);
        end;
      end;
  end;
end;

function AutoToneObject(Doc: TImgDocument; Kind: TAutoTone; ClipPercent: Single): Boolean;
var
  H: TToneHistograms;
  S: TLevelsSet;
  L: TToneLuts;
  O: TImgObject;
begin
  Result := False;
  if (Doc = nil) or (Doc.Active = nil) then Exit;
  ObjectHistogram(Doc, Doc.ActiveIndex, True, H);
  AutoToneLevels(H, Kind, ClipPercent, S);
  LevelsSetToLuts(S, L);
  if LutsAreIdentity(L) then Exit;
  O := Doc.Active;
  ApplyToneLuts(O.Raster, Doc.Mask, O.Left, O.Top, L);
  Result := True;
end;

(* ====================================================================== *)
(* image modes                                                             *)
(* ====================================================================== *)

procedure RasterToGrayscale(R: TRaster);
var
  I: Integer;
  V: Byte;
  D: TPixelDynArray;
begin
  D := R.Data;
  for I := 0 to High(D) do
  begin
    V := Luminance(D[I]);
    D[I].R := V;
    D[I].G := V;
    D[I].B := V;
  end;
end;

const
  Bayer8: array[0..7, 0..7] of Byte = (
    ( 0, 32,  8, 40,  2, 34, 10, 42),
    (48, 16, 56, 24, 50, 18, 58, 26),
    (12, 44,  4, 36, 14, 46,  6, 38),
    (60, 28, 52, 20, 62, 30, 54, 22),
    ( 3, 35, 11, 43,  1, 33,  9, 41),
    (51, 19, 59, 27, 49, 17, 57, 25),
    (15, 47,  7, 39, 13, 45,  5, 37),
    (63, 31, 55, 23, 61, 29, 53, 21));

type
  TIntArr = array of Integer;

procedure RasterToBlackWhite(R: TRaster; Threshold: Byte; Method: TBWMethod;
  PatOffX, PatOffY: Integer);
var
  X, Y, W, H, V, E, T: Integer;
  P: PPixel;
  Cur, Nxt, Tmp: TIntArr;
  Outv: Byte;
begin
  W := R.Width;
  H := R.Height;
  if (W = 0) or (H = 0) then Exit;
  case Method of
    bwThreshold:
      for Y := 0 to H - 1 do
      begin
        P := R.PixelPtr(0, Y);
        for X := 0 to W - 1 do
        begin
          if Luminance(P^) >= Threshold then Outv := 255 else Outv := 0;
          P^.R := Outv; P^.G := Outv; P^.B := Outv;
          Inc(P);
        end;
      end;
    bwOrdered:
      for Y := 0 to H - 1 do
      begin
        P := R.PixelPtr(0, Y);
        for X := 0 to W - 1 do
        begin
          (* shift so Threshold 128 is neutral *)
          V := Luminance(P^) + 128 - Threshold;
          T := Bayer8[(Y + PatOffY) and 7, (X + PatOffX) and 7] * 4 + 2;
          if V > T then Outv := 255 else Outv := 0;
          P^.R := Outv; P^.G := Outv; P^.B := Outv;
          Inc(P);
        end;
      end;
    bwFloydSteinberg:
      begin
        (* errors scaled by 16 *)
        SetLength(Cur, W + 2);
        SetLength(Nxt, W + 2);
        for Y := 0 to H - 1 do
        begin
          for X := 0 to W + 1 do Nxt[X] := 0;
          P := R.PixelPtr(0, Y);
          for X := 0 to W - 1 do
          begin
            V := Luminance(P^) * 16 + Cur[X + 1];
            if V >= Threshold * 16 then
            begin
              Outv := 255;
              E := V - 255 * 16;
            end
            else
            begin
              Outv := 0;
              E := V;
            end;
            (* keep runaway error bounded *)
            if E > 255 * 16 then E := 255 * 16;
            if E < -255 * 16 then E := -255 * 16;
            Inc(Cur[X + 2], (E * 7) div 16);
            Inc(Nxt[X], (E * 3) div 16);
            Inc(Nxt[X + 1], (E * 5) div 16);
            Inc(Nxt[X + 2], E div 16);
            P^.R := Outv; P^.G := Outv; P^.B := Outv;
            Inc(P);
          end;
          Tmp := Cur; Cur := Nxt; Nxt := Tmp;
        end;
      end;
  end;
end;

procedure DuotoneLuts(const Ink, Paper: TPixel; out L: TToneLuts);
var
  I: Integer;
  T: Double;

  function Ramp(Dark, Mid, Light: Integer): Byte;
  begin
    if I <= 128 then Result := ClampI(Round(Dark + (Mid - Dark) * (I / 128)), 0, 255)
    else
    begin
      T := (I - 128) / 127;
      Result := ClampI(Round(Mid + (Light - Mid) * T), 0, 255);
    end;
  end;

begin
  for I := 0 to 255 do
  begin
    L.R[I] := Ramp(0, Ink.R, Paper.R);
    L.G[I] := Ramp(0, Ink.G, Paper.G);
    L.B[I] := Ramp(0, Ink.B, Paper.B);
    L.A[I] := I;
  end;
end;

procedure RasterToDuotone(R: TRaster; const Ink, Paper: TPixel);
var
  L: TToneLuts;
  I: Integer;
  V: Byte;
  D: TPixelDynArray;
begin
  DuotoneLuts(Ink, Paper, L);
  D := R.Data;
  for I := 0 to High(D) do
  begin
    V := Luminance(D[I]);
    D[I].R := L.R[V];
    D[I].G := L.G[V];
    D[I].B := L.B[V];
  end;
end;

procedure DocToGrayscale(Doc: TImgDocument);
var
  I: Integer;
begin
  for I := 0 to Doc.Count - 1 do RasterToGrayscale(Doc[I].Raster);
end;

procedure DocToBlackWhite(Doc: TImgDocument; Threshold: Byte; Method: TBWMethod);
var
  I: Integer;
begin
  for I := 0 to Doc.Count - 1 do
    RasterToBlackWhite(Doc[I].Raster, Threshold, Method, Doc[I].Left, Doc[I].Top);
end;

procedure DocToDuotone(Doc: TImgDocument; const Ink, Paper: TPixel);
var
  I: Integer;
begin
  for I := 0 to Doc.Count - 1 do RasterToDuotone(Doc[I].Raster, Ink, Paper);
end;

procedure DocToSepia(Doc: TImgDocument);
begin
  DocToDuotone(Doc, SepiaInk, SepiaPaper);
end;

type
  TRasterArr = array of TRaster;

function NearestPal(const Pal: TPixelDynArray; First: Integer; const P: TPixel): Integer;
var
  I, D, Best, DR, DG, DB: Integer;
begin
  Result := First;
  Best := MaxInt;
  for I := First to High(Pal) do
  begin
    DR := Integer(Pal[I].R) - P.R;
    DG := Integer(Pal[I].G) - P.G;
    DB := Integer(Pal[I].B) - P.B;
    D := DR * DR * 3 + DG * DG * 4 + DB * DB * 2;
    if D < Best then
    begin
      Best := D;
      Result := I;
    end;
  end;
end;

(* quantizes the rasters together (stacked vertically) to one palette *)
function IndexRasters(const Rs: TRasterArr; Colors: Integer; Dither: TGifDither): Integer;
var
  I, W, H, Y, X, K, Row, Idx: Integer;
  Big: TRaster;
  Pal: TPixelDynArray;
  Ind: TBytes;
  P: PPixel;
  Q: TPixel;
  Reserve: Boolean;
  First: Integer;
begin
  Result := 0;
  if Colors < 2 then Colors := 2;
  if Colors > 256 then Colors := 256;
  W := 0;
  H := 0;
  for I := 0 to High(Rs) do
  begin
    if Rs[I].Width > W then W := Rs[I].Width;
    Inc(H, Rs[I].Height);
  end;
  if (W = 0) or (H = 0) then Exit;
  Big := TRaster.Create(W, H);
  try
    Row := 0;
    for I := 0 to High(Rs) do
    begin
      Big.CopyRect(Rs[I], Rs[I].BoundsRect, 0, Row);
      Inc(Row, Rs[I].Height);
    end;
    (* When some pixel (or the padding) has alpha < 128, palette entry 0 is
       reserved for those and they are mapped to the nearest real entry below;
       otherwise the whole palette is used. *)
    Reserve := False;
    for I := 0 to High(Big.Data) do
      if Big.Data[I].A < 128 then
      begin
        Reserve := True;
        Break;
      end;
    if Reserve then
    begin
      if Colors > 255 then Colors := 255;
      QuantizeRaster(Big, Colors + 1, Dither, Pal, Ind, True);
      First := 1;
    end
    else
    begin
      QuantizeRaster(Big, Colors, Dither, Pal, Ind, False);
      First := 0;
    end;
    Result := Length(Pal) - First;
    if Result < 1 then
    begin
      Result := 0;
      Exit;
    end;
    Row := 0;
    for I := 0 to High(Rs) do
    begin
      for Y := 0 to Rs[I].Height - 1 do
      begin
        P := Rs[I].PixelPtr(0, Y);
        K := (Row + Y) * W;
        for X := 0 to Rs[I].Width - 1 do
        begin
          if P^.A > 0 then
          begin
            Idx := Ind[K + X];
            if Idx < First then Idx := NearestPal(Pal, First, P^);
            Q := Pal[Idx];
            P^.R := Q.R;
            P^.G := Q.G;
            P^.B := Q.B;
          end;
          Inc(P);
        end;
      end;
      Inc(Row, Rs[I].Height);
    end;
  finally
    Big.Free;
  end;
end;

function DocToIndexed(Doc: TImgDocument; Colors: Integer; Dither: TGifDither): Integer;
var
  Rs: TRasterArr;
  I: Integer;
begin
  SetLength(Rs, Doc.Count);
  for I := 0 to Doc.Count - 1 do Rs[I] := Doc[I].Raster;
  Result := IndexRasters(Rs, Colors, Dither);
end;

function RasterToIndexed(R: TRaster; Colors: Integer; Dither: TGifDither): Integer;
var
  Rs: TRasterArr;
begin
  SetLength(Rs, 1);
  Rs[0] := R;
  Result := IndexRasters(Rs, Colors, Dither);
end;

function CountColors(R: TRaster): Integer;
var
  Seen: TBytes;
  I, K: Integer;
  D: TPixelDynArray;
begin
  SetLength(Seen, (1 shl 24) div 8);
  Result := 0;
  D := R.Data;
  for I := 0 to High(D) do
    if D[I].A > 0 then
    begin
      K := (D[I].R shl 16) or (D[I].G shl 8) or D[I].B;
      if Seen[K shr 3] and (1 shl (K and 7)) = 0 then
      begin
        Seen[K shr 3] := Seen[K shr 3] or (1 shl (K and 7));
        Inc(Result);
      end;
    end;
end;

end.
