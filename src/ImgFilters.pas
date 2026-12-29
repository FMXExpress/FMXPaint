unit ImgFilters;

(*
  FMXPaint - filter and effects engine.

  Every effect is a plain procedure working on a TRaster in place. The
  registry (FilterCount / FilterInfo / FindFilter) describes the effects
  and their parameters so the UI can build dialogs generically.

  ApplyFilter runs the effect on the whole raster and then, when a mask is
  given, blends the result with the original by mask value.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  TFilterParamInfo = record
    Name: string; MinValue, MaxValue, DefValue: Single;
    (* True when the value is a length in pixels (radius, distance, offset, cell size...),
       so a preview on a downscaled copy should scale it; False for angles, percentages,
       amounts, thresholds and counts *)
    Spatial: Boolean;
  end;

  TFilterInfo = record
    Name: string;      (* e.g. 'Gaussian Blur' *)
    Category: string;  (* 'Adjust', 'Blur', 'Sharpen', 'Edge', 'Artistic', 'Distort', 'Noise', 'Stylize', 'Web' *)
    ParamCount: Integer; (* 0..3 *)
    Params: array[0..2] of TFilterParamInfo;
    UsesColor: Boolean;  (* filter also uses the Color argument *)
  end;

  TFilterProgress = procedure(Percent: Integer) of object;

  TBytePlane = array of Byte;
  TFilterParamArray = array of Single;

function FilterCount: Integer;
function FilterInfo(Index: Integer): TFilterInfo;
function FindFilter(const Name: string): Integer; (* -1 if none *)

(* Applies filter Index to Raster in place. Mask may be nil; when non-nil and not empty,
   raster pixel (x,y) corresponds to mask pixel (x+MaskOffX, y+MaskOffY) and the result is
   blended with the original by mask value (0 keeps original, 255 full effect).
   P holds ParamCount values (missing ones take defaults). Progress may be nil; called with 0..100. *)
procedure ApplyFilter(Index: Integer; Raster: TRaster; Mask: TMask; MaskOffX, MaskOffY: Integer;
  const P: array of Single; const Color: TPixel; Progress: TFilterProgress = nil);

(* ---- extra public helpers ---- *)

(* Distinct category names in registry order *)
procedure GetFilterCategories(List: TStrings);
(* Default parameter values of a filter, ready to pass to ApplyFilter *)
function FilterDefaults(Index: Integer): TFilterParamArray;
(* returns a copy of P with each Spatial param multiplied by Scale (keeps at least the param's MinValue, and >0 when MinValue>0) *)
function ScaleSpatialParams(Index: Integer; const P: array of Single; Scale: Single): TFilterParamArray;
(* Gaussian blur (three box passes), alpha-correct; Sigma in pixels *)
procedure GaussianBlurRaster(R: TRaster; Sigma: Single);
(* Single box blur pass, alpha-correct *)
procedure BoxBlurRaster(R: TRaster; Radius: Integer);
(* Gaussian-ish blur of a W x H plane of bytes (e.g. a TMask via RowPtr(0)) *)
procedure BlurBytePlane(Data: PByte; W, H: Integer; Sigma: Single);
(* Median of a (2*Radius+1)^2 window per channel, Src and Dst same size, distinct objects *)
procedure MedianRaster(Src, Dst: TRaster; Radius: Integer);
(* Luminance of every pixel, row-major *)
function LuminancePlane(R: TRaster): TBytePlane;

implementation

type
  TFParams = array[0..2] of Single;
  TFilterProc = procedure(R: TRaster; const P: TFParams; const C: TPixel);
  TByteArr = array[0..MaxInt div 2] of Byte;
  PByteArr = ^TByteArr;
  TPix4 = array[0..3] of Byte;
  PPix4 = ^TPix4;
  TIntArr = array of Integer;
  TSingleArr = array of Single;
  TLut = array[0..255] of Byte;
  TRowTable = array of PPixelArray;

var
  GInfos: array of TFilterInfo;
  GProcs: array of TFilterProc;
  GEmptyInfo: TFilterInfo;
  GProgress: TFilterProgress;
  GLastPct: Integer;
  GSeed: Cardinal;

(* ======================================================================
   Small helpers
   ====================================================================== *)

function ClampI(V, Lo, Hi: Integer): Integer; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;

function ClampF(V, Lo, Hi: Single): Single; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;

procedure Prog(Done, Total: Integer);
var
  Pct: Integer;
begin
  if (not Assigned(GProgress)) or (Total <= 0) then Exit;
  Pct := (Int64(Done) * 100) div Total;
  if Pct > 99 then Pct := 99;
  if Pct > GLastPct then
  begin
    GLastPct := Pct;
    GProgress(Pct);
  end;
end;

function RandU: Cardinal;
begin
  GSeed := GSeed xor (GSeed shl 13);
  GSeed := GSeed xor (GSeed shr 17);
  GSeed := GSeed xor (GSeed shl 5);
  Result := GSeed;
end;

function RandF: Single;
begin
  Result := (RandU and $FFFFFF) / 16777216.0;
end;

(* X, Y >= 0; Int64 arithmetic masked to 32 bits so it never overflows *)
function HashXY(X, Y: Integer): Cardinal;
var
  H: Int64;
begin
  H := (Int64(X) * 374761393 + Int64(Y) * 668265263) and $FFFFFFFF;
  H := ((H xor (H shr 13)) * 1274126177) and $FFFFFFFF;
  Result := Cardinal(H xor (H shr 16));
end;

function RowTable(R: TRaster): TRowTable;
var
  Y: Integer;
begin
  Result := nil;
  SetLength(Result, R.Height);
  for Y := 0 to R.Height - 1 do
    Result[Y] := R.Scanline(Y);
end;

function HasTransparency(R: TRaster): Boolean;
var
  X, Y: Integer;
  Row: PPixelArray;
begin
  Result := False;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
      if Row^[X].A <> 255 then Exit(True);
  end;
end;

function LuminancePlane(R: TRaster): TBytePlane;
var
  X, Y, W: Integer;
  Row: PPixelArray;
begin
  Result := nil;
  W := R.Width;
  SetLength(Result, W * R.Height);
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
      Result[Y * W + X] := Luminance(Row^[X]);
  end;
end;

(* Ch: 0 = B, 1 = G, 2 = R, 3 = A *)
function ChannelPlane(R: TRaster; Ch: Integer): TBytePlane;
var
  X, Y, W: Integer;
  Row: PPixelArray;
begin
  Result := nil;
  W := R.Width;
  SetLength(Result, W * R.Height);
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
      Result[Y * W + X] := PPix4(@Row^[X])^[Ch];
  end;
end;

(* Sobel gradient magnitude of a plane, multiplied by Scale and clamped *)
function SobelMagPlane(const Pl: TBytePlane; W, H: Integer; Scale: Single): TBytePlane;
var
  X, Y, XM, XP, YM, Y0, YP, GX, GY: Integer;
begin
  Result := nil;
  SetLength(Result, W * H);
  for Y := 0 to H - 1 do
  begin
    YM := Max(Y - 1, 0) * W; Y0 := Y * W; YP := Min(Y + 1, H - 1) * W;
    for X := 0 to W - 1 do
    begin
      XM := Max(X - 1, 0); XP := Min(X + 1, W - 1);
      GX := (Pl[YM + XP] + 2 * Pl[Y0 + XP] + Pl[YP + XP]) -
            (Pl[YM + XM] + 2 * Pl[Y0 + XM] + Pl[YP + XM]);
      GY := (Pl[YP + XM] + 2 * Pl[YP + X] + Pl[YP + XP]) -
            (Pl[YM + XM] + 2 * Pl[YM + X] + Pl[YM + XP]);
      Result[Y0 + X] := ClampF255(Sqrt(GX * GX + GY * GY) * Scale);
    end;
  end;
end;

procedure ApplyLut(R: TRaster; const LR, LG, LB: TLut);
var
  X, Y: Integer;
  Row: PPixelArray;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      Row^[X].R := LR[Row^[X].R];
      Row^[X].G := LG[Row^[X].G];
      Row^[X].B := LB[Row^[X].B];
    end;
    Prog(Y, R.Height);
  end;
end;

procedure Premultiply(R: TRaster);
var
  X, Y, A: Integer;
  Row: PPixelArray;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      A := Row^[X].A;
      if A < 255 then
      begin
        Row^[X].R := (Row^[X].R * A + 127) div 255;
        Row^[X].G := (Row^[X].G * A + 127) div 255;
        Row^[X].B := (Row^[X].B * A + 127) div 255;
      end;
    end;
  end;
end;

procedure Unpremultiply(R: TRaster);
var
  X, Y, A: Integer;
  Row: PPixelArray;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      A := Row^[X].A;
      if A = 0 then
      begin
        Row^[X].R := 0; Row^[X].G := 0; Row^[X].B := 0;
      end
      else if A < 255 then
      begin
        Row^[X].R := Min(255, (Row^[X].R * 255 + A div 2) div A);
        Row^[X].G := Min(255, (Row^[X].G * 255 + A div 2) div A);
        Row^[X].B := Min(255, (Row^[X].B * 255 + A div 2) div A);
      end;
    end;
  end;
end;

(* ======================================================================
   Box / gaussian blur on interleaved byte buffers
   ====================================================================== *)

(* One box pass with radius RX horizontally and RY vertically on a buffer of
   W x H elements of C interleaved bytes. Edges are clamped. *)
procedure BoxBlurBytes(Data: PByte; W, H, C, RX, RY: Integer);
var
  Buf: PByteArr;
  Line: TBytePlane;
  Tmp: TBytePlane;
  Sums: TIntArr;
  X, Y, K, Ch, Sum, Mul, RowLen, Base, I, AddRow, SubRow: Integer;
begin
  if (W <= 0) or (H <= 0) or (C <= 0) then Exit;
  Buf := PByteArr(Data);
  RowLen := W * C;
  (* horizontal *)
  if RX > 0 then
  begin
    SetLength(Line, RowLen);
    Mul := Round(65536 / (2 * RX + 1));
    for Y := 0 to H - 1 do
    begin
      Base := Y * RowLen;
      Move(Buf^[Base], Line[0], RowLen);
      for Ch := 0 to C - 1 do
      begin
        Sum := 0;
        for K := -RX to RX do
          Inc(Sum, Line[ClampI(K, 0, W - 1) * C + Ch]);
        for X := 0 to W - 1 do
        begin
          Buf^[Base + X * C + Ch] := Min(255, (Sum * Mul + 32768) shr 16);
          Inc(Sum, Integer(Line[Min(X + RX + 1, W - 1) * C + Ch]) -
            Integer(Line[Max(X - RX, 0) * C + Ch]));
        end;
      end;
    end;
  end;
  (* vertical, streaming over rows with one running sum per column byte *)
  if RY > 0 then
  begin
    SetLength(Tmp, RowLen * H);
    Move(Buf^[0], Tmp[0], RowLen * H);
    SetLength(Sums, RowLen);
    Mul := Round(65536 / (2 * RY + 1));
    for I := 0 to RowLen - 1 do Sums[I] := 0;
    for K := -RY to RY do
    begin
      Base := ClampI(K, 0, H - 1) * RowLen;
      for I := 0 to RowLen - 1 do Inc(Sums[I], Tmp[Base + I]);
    end;
    for Y := 0 to H - 1 do
    begin
      Base := Y * RowLen;
      for I := 0 to RowLen - 1 do
        Buf^[Base + I] := Min(255, (Sums[I] * Mul + 32768) shr 16);
      AddRow := Min(Y + RY + 1, H - 1) * RowLen;
      SubRow := Max(Y - RY, 0) * RowLen;
      for I := 0 to RowLen - 1 do
        Inc(Sums[I], Integer(Tmp[AddRow + I]) - Integer(Tmp[SubRow + I]));
    end;
  end;
end;

procedure BoxesForGauss(Sigma: Single; out R1, R2, R3: Integer);
var
  WIdeal, MIdeal: Double;
  WL, WU, M: Integer;
  Sizes: array[0..2] of Integer;
  I: Integer;
begin
  WIdeal := Sqrt(12 * Sigma * Sigma / 3 + 1);
  WL := Floor(WIdeal);
  if not Odd(WL) then Dec(WL);
  if WL < 1 then WL := 1;
  WU := WL + 2;
  MIdeal := (12 * Sigma * Sigma - 3 * WL * WL - 12 * WL - 9) / (-4 * WL - 4);
  M := Round(MIdeal);
  for I := 0 to 2 do
    if I < M then Sizes[I] := WL else Sizes[I] := WU;
  R1 := (Sizes[0] - 1) div 2;
  R2 := (Sizes[1] - 1) div 2;
  R3 := (Sizes[2] - 1) div 2;
end;

procedure GaussianBlurBytes(Data: PByte; W, H, C: Integer; Sigma: Single);
var
  R1, R2, R3: Integer;
begin
  if Sigma < 0.3 then Exit;
  BoxesForGauss(Sigma, R1, R2, R3);
  BoxBlurBytes(Data, W, H, C, R1, R1);
  Prog(1, 3);
  BoxBlurBytes(Data, W, H, C, R2, R2);
  Prog(2, 3);
  BoxBlurBytes(Data, W, H, C, R3, R3);
end;

procedure BlurBytePlane(Data: PByte; W, H: Integer; Sigma: Single);
begin
  if (W <= 0) or (H <= 0) then Exit;
  GaussianBlurBytes(Data, W, H, 1, Sigma);
end;

procedure GaussianBlurRaster(R: TRaster; Sigma: Single);
var
  Transp: Boolean;
begin
  if (R.Width = 0) or (R.Height = 0) or (Sigma < 0.3) then Exit;
  Transp := HasTransparency(R);
  if Transp then Premultiply(R);
  GaussianBlurBytes(PByte(R.Scanline(0)), R.Width, R.Height, 4, Sigma);
  if Transp then Unpremultiply(R);
end;

procedure BoxBlurRaster(R: TRaster; Radius: Integer);
var
  Transp: Boolean;
begin
  if (R.Width = 0) or (R.Height = 0) or (Radius < 1) then Exit;
  Transp := HasTransparency(R);
  if Transp then Premultiply(R);
  BoxBlurBytes(PByte(R.Scanline(0)), R.Width, R.Height, 4, Radius, Radius);
  if Transp then Unpremultiply(R);
end;

(* ======================================================================
   Median (Huang sliding histogram)
   ====================================================================== *)

procedure MedianRaster(Src, Dst: TRaster; Radius: Integer);
var
  Hist: array[0..3, 0..255] of Integer;
  Med, Lt: array[0..3] of Integer;
  Rows: TRowTable;
  W, H, X, Y, K, Ch, V, Half, Col, ColAdd, ColSub: Integer;
  YIdx: TIntArr;
  PB: PPix4;
  DRow: PPixelArray;
begin
  W := Src.Width; H := Src.Height;
  if (W = 0) or (H = 0) then Exit;
  if Radius < 1 then
  begin
    Dst.Assign(Src);
    Exit;
  end;
  Rows := RowTable(Src);
  SetLength(YIdx, 2 * Radius + 1);
  Half := Sqr(2 * Radius + 1) div 2;
  for Y := 0 to H - 1 do
  begin
    for K := -Radius to Radius do
      YIdx[K + Radius] := ClampI(Y + K, 0, H - 1);
    FillChar(Hist, SizeOf(Hist), 0);
    for Ch := 0 to 3 do
    begin
      Med[Ch] := 0; Lt[Ch] := 0;
    end;
    for Col := -Radius to Radius do
    begin
      V := ClampI(Col, 0, W - 1);
      for K := 0 to 2 * Radius do
      begin
        PB := PPix4(@Rows[YIdx[K]]^[V]);
        for Ch := 0 to 3 do Inc(Hist[Ch, PB^[Ch]]);
      end;
    end;
    DRow := Dst.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      for Ch := 0 to 3 do
      begin
        while Lt[Ch] > Half do
        begin
          Dec(Med[Ch]);
          Dec(Lt[Ch], Hist[Ch, Med[Ch]]);
        end;
        while Lt[Ch] + Hist[Ch, Med[Ch]] <= Half do
        begin
          Inc(Lt[Ch], Hist[Ch, Med[Ch]]);
          Inc(Med[Ch]);
        end;
        PPix4(@DRow^[X])^[Ch] := Med[Ch];
      end;
      if X < W - 1 then
      begin
        ColSub := Max(X - Radius, 0);
        ColAdd := Min(X + Radius + 1, W - 1);
        for K := 0 to 2 * Radius do
        begin
          PB := PPix4(@Rows[YIdx[K]]^[ColSub]);
          for Ch := 0 to 3 do
          begin
            V := PB^[Ch];
            Dec(Hist[Ch, V]);
            if V < Med[Ch] then Dec(Lt[Ch]);
          end;
          PB := PPix4(@Rows[YIdx[K]]^[ColAdd]);
          for Ch := 0 to 3 do
          begin
            V := PB^[Ch];
            Inc(Hist[Ch, V]);
            if V < Med[Ch] then Inc(Lt[Ch]);
          end;
        end;
      end;
    end;
    Prog(Y, H);
  end;
end;

(* ======================================================================
   ADJUST
   ====================================================================== *)

procedure FltBrightContrast(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  I: Integer;
  B, CF, F: Single;
begin
  B := P[0] * 2.55;
  CF := P[1] * 2.55;
  if CF > 254 then CF := 254;
  F := (259 * (CF + 255)) / (255 * (259 - CF));
  for I := 0 to 255 do L[I] := ClampF255(F * (I - 128) + 128 + B);
  ApplyLut(R, L, L, L);
end;

procedure FltHSL(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  H, S, L: Single;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      RGBToHSL(Row^[X].R, Row^[X].G, Row^[X].B, H, S, L);
      H := H + P[0];
      if P[1] >= 0 then S := S + (1 - S) * P[1] / 100
      else S := S * (1 + P[1] / 100);
      if P[2] >= 0 then L := L + (1 - L) * P[2] / 100
      else L := L * (1 + P[2] / 100);
      HSLToRGB(H, ClampF(S, 0, 1), ClampF(L, 0, 1), Row^[X].R, Row^[X].G, Row^[X].B);
    end;
    Prog(Y, R.Height);
  end;
end;

procedure FltGamma(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  I: Integer;
  G: Single;
begin
  G := Max(0.01, P[0]);
  for I := 0 to 255 do L[I] := ClampF255(255 * Power(I / 255, 1 / G));
  ApplyLut(R, L, L, L);
end;

procedure FltLevels(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  I: Integer;
  B, Wh, G, T: Single;
begin
  B := P[0]; Wh := P[1]; G := Max(0.01, P[2]);
  if Wh < B + 1 then Wh := B + 1;
  for I := 0 to 255 do
  begin
    T := ClampF((I - B) / (Wh - B), 0, 1);
    L[I] := ClampF255(255 * Power(T, 1 / G));
  end;
  ApplyLut(R, L, L, L);
end;

procedure FltColorBalance(R: TRaster; const P: TFParams; const C: TPixel);
var
  LR, LG, LB: TLut;
  I: Integer;
  W: Single;
begin
  for I := 0 to 255 do
  begin
    (* shift strongest in the midtones, but still active near the ends *)
    W := 1.28 * (1 - 0.5 * Abs(I - 127.5) / 127.5);
    LR[I] := ClampF255(I + P[0] * W);
    LG[I] := ClampF255(I + P[1] * W);
    LB[I] := ClampF255(I + P[2] * W);
  end;
  ApplyLut(R, LR, LG, LB);
end;

procedure FltInvert(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  I: Integer;
begin
  for I := 0 to 255 do L[I] := 255 - I;
  ApplyLut(R, L, L, L);
end;

procedure FltGrayscale(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  V: Byte;
begin
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      V := Luminance(Row^[X]);
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, R.Height);
  end;
end;

procedure FltSepia(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  A, NR, NG, NB: Single;
  Px: TPixel;
begin
  A := P[0] / 100;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      Px := Row^[X];
      NR := 0.393 * Px.R + 0.769 * Px.G + 0.189 * Px.B;
      NG := 0.349 * Px.R + 0.686 * Px.G + 0.168 * Px.B;
      NB := 0.272 * Px.R + 0.534 * Px.G + 0.131 * Px.B;
      Row^[X].R := ClampF255(Px.R + (NR - Px.R) * A);
      Row^[X].G := ClampF255(Px.G + (NG - Px.G) * A);
      Row^[X].B := ClampF255(Px.B + (NB - Px.B) * A);
    end;
    Prog(Y, R.Height);
  end;
end;

procedure FltThreshold(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y, T: Integer;
  Row: PPixelArray;
  V: Byte;
begin
  T := Round(P[0]);
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      if Luminance(Row^[X]) >= T then V := 255 else V := 0;
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, R.Height);
  end;
end;

procedure MakePosterLut(N: Integer; var L: TLut);
var
  I: Integer;
begin
  if N < 2 then N := 2;
  if N > 256 then N := 256;
  for I := 0 to 255 do
    (* N equal bands of the input, as Photoshop *)
    L[I] := Clamp255(Round(Min(N - 1, (I * N) div 256) * 255 / (N - 1)));
end;

procedure FltPosterize(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
begin
  MakePosterLut(Round(P[0]), L);
  ApplyLut(R, L, L, L);
end;

procedure CombinedHistogram(R: TRaster; var Hist: array of Integer; out Total: Integer);
var
  X, Y: Integer;
  Row: PPixelArray;
begin
  for X := 0 to 255 do Hist[X] := 0;
  Total := 0;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
      if Row^[X].A > 0 then
      begin
        Inc(Hist[Row^[X].R]); Inc(Hist[Row^[X].G]); Inc(Hist[Row^[X].B]);
        Inc(Total, 3);
      end;
  end;
end;

procedure FltEqualize(R: TRaster; const P: TFParams; const C: TPixel);
var
  Hist: array[0..255] of Integer;
  L: TLut;
  I, Total, Cum, CMin: Integer;
begin
  CombinedHistogram(R, Hist, Total);
  if Total = 0 then Exit;
  CMin := 0;
  for I := 0 to 255 do
    if Hist[I] > 0 then
    begin
      CMin := Hist[I];
      Break;
    end;
  if Total - CMin <= 0 then Exit;
  Cum := 0;
  for I := 0 to 255 do
  begin
    Inc(Cum, Hist[I]);
    L[I] := Clamp255(Round((Cum - CMin) / (Total - CMin) * 255));
  end;
  ApplyLut(R, L, L, L);
end;

procedure FltAutoContrast(R: TRaster; const P: TFParams; const C: TPixel);
var
  Hist: array[0..255] of Integer;
  L: TLut;
  I, Total, Cum, Lo, Hi, Clip: Integer;
begin
  CombinedHistogram(R, Hist, Total);
  if Total = 0 then Exit;
  Clip := Round(Total * P[0] / 100);
  Lo := 0; Cum := 0;
  for I := 0 to 255 do
  begin
    Inc(Cum, Hist[I]);
    if Cum > Clip then
    begin
      Lo := I;
      Break;
    end;
  end;
  Hi := 255; Cum := 0;
  for I := 255 downto 0 do
  begin
    Inc(Cum, Hist[I]);
    if Cum > Clip then
    begin
      Hi := I;
      Break;
    end;
  end;
  if Hi <= Lo then Exit;
  for I := 0 to 255 do
    L[I] := Clamp255(Round((I - Lo) * 255 / (Hi - Lo)));
  ApplyLut(R, L, L, L);
end;

procedure FltColorize(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  HC, SC, LC, H, S, L, A: Single;
  NR, NG, NB: Byte;
  Px: TPixel;
begin
  RGBToHSL(C.R, C.G, C.B, HC, SC, LC);
  A := P[0] / 100;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      Px := Row^[X];
      RGBToHSL(Px.R, Px.G, Px.B, H, S, L);
      HSLToRGB(HC, SC, L, NR, NG, NB);
      Row^[X].R := ClampF255(Px.R + (NR - Px.R) * A);
      Row^[X].G := ClampF255(Px.G + (NG - Px.G) * A);
      Row^[X].B := ClampF255(Px.B + (NB - Px.B) * A);
    end;
    Prog(Y, R.Height);
  end;
end;

procedure FltDesaturate(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y, V, A: Integer;
  Row: PPixelArray;
begin
  A := Round(P[0] * 2.55);
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      V := Luminance(Row^[X]);
      Row^[X].R := Row^[X].R + ((V - Row^[X].R) * A) div 255;
      Row^[X].G := Row^[X].G + ((V - Row^[X].G) * A) div 255;
      Row^[X].B := Row^[X].B + ((V - Row^[X].B) * A) div 255;
    end;
    Prog(Y, R.Height);
  end;
end;

(* Each output channel is pulled toward (positive) or pushed away from
   (negative) its neighbour channel: R<-G, G<-B, B<-R *)
procedure FltChannelMixer(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y: Integer;
  Row: PPixelArray;
  Px: TPixel;
  KRG, KGB, KBR: Single;
begin
  KRG := P[0] / 100; KGB := P[1] / 100; KBR := P[2] / 100;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      Px := Row^[X];
      Row^[X].R := ClampF255(Px.R + KRG * (Px.G - Px.R));
      Row^[X].G := ClampF255(Px.G + KGB * (Px.B - Px.G));
      Row^[X].B := ClampF255(Px.B + KBR * (Px.R - Px.B));
    end;
    Prog(Y, R.Height);
  end;
end;

(* ======================================================================
   BLUR
   ====================================================================== *)

procedure FltGaussian(R: TRaster; const P: TFParams; const C: TPixel);
begin
  GaussianBlurRaster(R, P[0]);
end;

procedure FltBoxBlur(R: TRaster; const P: TFParams; const C: TPixel);
begin
  BoxBlurRaster(R, Round(P[0]));
end;

(* Writes an alpha-weighted average into Dst *)
procedure StoreAvg(var Dst: TPixel; SR, SG, SB, SA, N: Integer); inline;
begin
  if (SA = 0) or (N = 0) then
  begin
    Dst := clTransparentPx;
    Exit;
  end;
  Dst.R := Clamp255((SR + SA div 2) div SA);
  Dst.G := Clamp255((SG + SA div 2) div SA);
  Dst.B := Clamp255((SB + SA div 2) div SA);
  Dst.A := Clamp255((SA + N div 2) div N);
end;

procedure FltMotionBlur(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  Rows: TRowTable;
  OX, OY: TIntArr;
  W, H, X, Y, I, N, SR, SG, SB, SA, A: Integer;
  Ang, Dist, T: Single;
  Q: TPixel;
  DRow: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Ang := P[0] * Pi / 180;
  Dist := P[1];
  N := ClampI(Round(Dist) + 1, 2, 64);
  SetLength(OX, N); SetLength(OY, N);
  for I := 0 to N - 1 do
  begin
    T := (I / (N - 1) - 0.5) * Dist;
    OX[I] := Round(Cos(Ang) * T);
    OY[I] := Round(-Sin(Ang) * T);
  end;
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        SR := 0; SG := 0; SB := 0; SA := 0;
        for I := 0 to N - 1 do
        begin
          Q := Rows[ClampI(Y + OY[I], 0, H - 1)]^[ClampI(X + OX[I], 0, W - 1)];
          A := Q.A;
          Inc(SA, A); Inc(SR, Q.R * A); Inc(SG, Q.G * A); Inc(SB, Q.B * A);
        end;
        StoreAvg(DRow^[X], SR, SG, SB, SA, N);
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltZoomBlur(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  Rows: TRowTable;
  W, H, X, Y, I, N, SR, SG, SB, SA, A, SXi, SYi: Integer;
  Amt, CX, CY, DX, DY: Single;
  Scale: TSingleArr;
  Q: TPixel;
  DRow: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Amt := P[0] / 100;
  CX := P[1] / 100 * W; CY := P[2] / 100 * H;
  N := ClampI(Round(P[0] / 2) + 4, 4, 40);
  SetLength(Scale, N);
  for I := 0 to N - 1 do Scale[I] := 1 - Amt * I / N;
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      DRow := R.Scanline(Y);
      DY := Y + 0.5 - CY;
      for X := 0 to W - 1 do
      begin
        DX := X + 0.5 - CX;
        SR := 0; SG := 0; SB := 0; SA := 0;
        for I := 0 to N - 1 do
        begin
          (* sample points lie between the centre and the pixel, so they are
             inside the image unless the centre is outside; Trunc is safe after clamping *)
          SXi := Trunc(ClampF(CX + DX * Scale[I], 0, W - 1));
          SYi := Trunc(ClampF(CY + DY * Scale[I], 0, H - 1));
          Q := Rows[SYi]^[SXi];
          A := Q.A;
          Inc(SA, A); Inc(SR, Q.R * A); Inc(SG, Q.G * A); Inc(SB, Q.B * A);
        end;
        StoreAvg(DRow^[X], SR, SG, SB, SA, N);
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

(* Surface blur: neighbours whose colour is within Threshold contribute with
   a triangular weight, so edges stay sharp *)
procedure FltSmartBlur(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  Rows: TRowTable;
  W, H, X, Y, KX, KY, Rad, Step, Thr, D, Wt, SW, SR, SG, SB, SA: Integer;
  Ct, Q: TPixel;
  DRow, SRow: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Rad := Max(1, Round(P[0]));
  Thr := Max(1, Round(P[1] * 2.55));
  Step := Max(1, Rad div 4);
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        Ct := Rows[Y]^[X];
        SW := 0; SR := 0; SG := 0; SB := 0; SA := 0;
        KY := -Rad;
        while KY <= Rad do
        begin
          SRow := Rows[ClampI(Y + KY, 0, H - 1)];
          KX := -Rad;
          while KX <= Rad do
          begin
            Q := SRow^[ClampI(X + KX, 0, W - 1)];
            D := Max(Abs(Q.R - Ct.R), Max(Abs(Q.G - Ct.G), Abs(Q.B - Ct.B)));
            D := Max(D, Abs(Q.A - Ct.A));
            Wt := Thr - D;
            if Wt > 0 then
            begin
              Inc(SW, Wt);
              Inc(SR, Q.R * Wt); Inc(SG, Q.G * Wt); Inc(SB, Q.B * Wt); Inc(SA, Q.A * Wt);
            end;
            Inc(KX, Step);
          end;
          Inc(KY, Step);
        end;
        if SW > 0 then
        begin
          DRow^[X].R := (SR + SW div 2) div SW;
          DRow^[X].G := (SG + SW div 2) div SW;
          DRow^[X].B := (SB + SW div 2) div SW;
          DRow^[X].A := (SA + SW div 2) div SW;
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltMedian(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
begin
  Src := R.Clone;
  try
    MedianRaster(Src, R, Round(P[0]));
  finally
    Src.Free;
  end;
end;

(* ======================================================================
   SHARPEN
   ====================================================================== *)

procedure FltSharpen(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  Rows: TRowTable;
  W, H, X, Y, XM, XP, K, Ch, V: Integer;
  RM, R0, RP, DRow: PPixelArray;
begin
  W := R.Width; H := R.Height;
  K := Round(P[0] * 256 / 100);
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      RM := Rows[Max(Y - 1, 0)]; R0 := Rows[Y]; RP := Rows[Min(Y + 1, H - 1)];
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        XM := Max(X - 1, 0); XP := Min(X + 1, W - 1);
        for Ch := 0 to 2 do
        begin
          V := PPix4(@R0^[X])^[Ch];
          V := V + ((4 * V - PPix4(@RM^[X])^[Ch] - PPix4(@RP^[X])^[Ch] -
            PPix4(@R0^[XM])^[Ch] - PPix4(@R0^[XP])^[Ch]) * K) div 256;
          PPix4(@DRow^[X])^[Ch] := Clamp255(V);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltUnsharp(R: TRaster; const P: TFParams; const C: TPixel);
var
  Bl: TRaster;
  W, H, X, Y, Ch, V, D, Thr: Integer;
  Amt: Single;
  DRow, BRow: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Amt := P[1] / 100;
  Thr := Round(P[2]);
  Bl := R.Clone;
  try
    GaussianBlurRaster(Bl, P[0]);
    for Y := 0 to H - 1 do
    begin
      DRow := R.Scanline(Y); BRow := Bl.Scanline(Y);
      for X := 0 to W - 1 do
        for Ch := 0 to 2 do
        begin
          V := PPix4(@DRow^[X])^[Ch];
          D := V - PPix4(@BRow^[X])^[Ch];
          if Abs(D) >= Thr then
            PPix4(@DRow^[X])^[Ch] := ClampF255(V + D * Amt);
        end;
      Prog(Y, H);
    end;
  finally
    Bl.Free;
  end;
end;

(* ======================================================================
   EDGE
   ====================================================================== *)

procedure FltFindEdges(R: TRaster; const P: TFParams; const C: TPixel);
var
  Pl, Mg: TBytePlane;
  W, H, X, Y, Ch: Integer;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  for Ch := 0 to 2 do
  begin
    Pl := ChannelPlane(R, Ch);
    Mg := SobelMagPlane(Pl, W, H, 0.5);
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
        PPix4(@Row^[X])^[Ch] := 255 - Mg[Y * W + X];
    end;
    Prog(Ch + 1, 3);
  end;
end;

procedure FltEmboss(R: TRaster; const P: TFParams; const C: TPixel);
var
  Pl: TBytePlane;
  W, H, X, Y, XM, XP, YM, Y0, YP, GX, GY: Integer;
  CA, SA, Depth: Single;
  Row: PPixelArray;
  V: Byte;
begin
  W := R.Width; H := R.Height;
  CA := Cos(P[0] * Pi / 180); SA := -Sin(P[0] * Pi / 180);
  Depth := P[1] / 8;
  Pl := LuminancePlane(R);
  for Y := 0 to H - 1 do
  begin
    YM := Max(Y - 1, 0) * W; Y0 := Y * W; YP := Min(Y + 1, H - 1) * W;
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      XM := Max(X - 1, 0); XP := Min(X + 1, W - 1);
      GX := (Pl[YM + XP] + 2 * Pl[Y0 + XP] + Pl[YP + XP]) -
            (Pl[YM + XM] + 2 * Pl[Y0 + XM] + Pl[YP + XM]);
      GY := (Pl[YP + XM] + 2 * Pl[YP + X] + Pl[YP + XP]) -
            (Pl[YM + XM] + 2 * Pl[YM + X] + Pl[YM + XP]);
      (* surfaces rising toward the light are lit *)
      V := ClampF255(128 - (GX * CA + GY * SA) * Depth);
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, H);
  end;
end;

procedure FltOutline(R: TRaster; const P: TFParams; const C: TPixel);
var
  Pl: TBytePlane;
  W, H, X, Y, Lvl: Integer;
  Row: PPixelArray;
  B0, BR, BD: Boolean;
  V: Byte;
begin
  W := R.Width; H := R.Height;
  Lvl := Round(P[0]);
  Pl := LuminancePlane(R);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      B0 := Pl[Y * W + X] >= Lvl;
      BR := Pl[Y * W + Min(X + 1, W - 1)] >= Lvl;
      BD := Pl[Min(Y + 1, H - 1) * W + X] >= Lvl;
      if (B0 <> BR) or (B0 <> BD) then V := 0 else V := 255;
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, H);
  end;
end;

procedure FltLaplacian(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  Rows: TRowTable;
  W, H, X, Y, XM, XP, Ch, V: Integer;
  S: Single;
  RM, R0, RP, DRow: PPixelArray;
begin
  W := R.Width; H := R.Height;
  S := P[0];
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    for Y := 0 to H - 1 do
    begin
      RM := Rows[Max(Y - 1, 0)]; R0 := Rows[Y]; RP := Rows[Min(Y + 1, H - 1)];
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        XM := Max(X - 1, 0); XP := Min(X + 1, W - 1);
        for Ch := 0 to 2 do
        begin
          V := 4 * PPix4(@R0^[X])^[Ch] - PPix4(@RM^[X])^[Ch] - PPix4(@RP^[X])^[Ch] -
            PPix4(@R0^[XM])^[Ch] - PPix4(@R0^[XP])^[Ch];
          PPix4(@DRow^[X])^[Ch] := ClampF255(Abs(V) * S);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

(* ======================================================================
   NOISE
   ====================================================================== *)

procedure FltAddNoise(R: TRaster; const P: TFParams; const C: TPixel);
var
  X, Y, Ch: Integer;
  Row: PPixelArray;
  Sigma, N: Single;
  Mono: Boolean;
begin
  GSeed := 2463534242;
  Sigma := P[0] * 1.28;
  Mono := P[1] >= 0.5;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      if Mono then
      begin
        N := (RandF + RandF + RandF - 1.5) * 2 * Sigma;
        Row^[X].R := ClampF255(Row^[X].R + N);
        Row^[X].G := ClampF255(Row^[X].G + N);
        Row^[X].B := ClampF255(Row^[X].B + N);
      end
      else
        for Ch := 0 to 2 do
        begin
          N := (RandF + RandF + RandF - 1.5) * 2 * Sigma;
          PPix4(@Row^[X])^[Ch] := ClampF255(PPix4(@Row^[X])^[Ch] + N);
        end;
    end;
    Prog(Y, R.Height);
  end;
end;

(* Replaces pixels by their 3x3 median except on strong edges *)
procedure FltDespeckle(R: TRaster; const P: TFParams; const C: TPixel);
var
  Med: TRaster;
  E: TBytePlane;
  W, H, X, Y, Thr: Integer;
  Row, MRow: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Thr := Round(P[0]);
  E := SobelMagPlane(LuminancePlane(R), W, H, 0.25);
  Med := TRaster.Create(W, H);
  try
    MedianRaster(R, Med, 1);
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y); MRow := Med.Scanline(Y);
      for X := 0 to W - 1 do
        if E[Y * W + X] < Thr then Row^[X] := MRow^[X];
    end;
  finally
    Med.Free;
  end;
end;

procedure FltDustScratches(R: TRaster; const P: TFParams; const C: TPixel);
var
  Med: TRaster;
  W, H, X, Y, Thr, D: Integer;
  Row, MRow: PPixelArray;
  A, B: TPixel;
begin
  W := R.Width; H := R.Height;
  Thr := Round(P[1]);
  Med := TRaster.Create(W, H);
  try
    MedianRaster(R, Med, Round(P[0]));
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y); MRow := Med.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        A := Row^[X]; B := MRow^[X];
        D := Max(Abs(A.R - B.R), Max(Abs(A.G - B.G), Abs(A.B - B.B)));
        if D > Thr then Row^[X] := B;
      end;
    end;
  finally
    Med.Free;
  end;
end;

(* ======================================================================
   ARTISTIC
   ====================================================================== *)

procedure FltOilPaint(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  Rows: TRowTable;
  Lv: TBytePlane;
  Cnt, SR, SG, SB: array[0..63] of Integer;
  YIdx: TIntArr;
  W, H, X, Y, K, Rad, Levels, Col, I, Best, L: Integer;
  DRow: PPixelArray;
  Q: TPixel;

  procedure AddCol(CX, Sign: Integer);
  var
    J, YY, LL: Integer;
    QQ: TPixel;
  begin
    for J := 0 to 2 * Rad do
    begin
      YY := YIdx[J];
      QQ := Rows[YY]^[CX];
      LL := Lv[YY * W + CX];
      Inc(Cnt[LL], Sign);
      Inc(SR[LL], Sign * QQ.R); Inc(SG[LL], Sign * QQ.G); Inc(SB[LL], Sign * QQ.B);
    end;
  end;

begin
  W := R.Width; H := R.Height;
  Rad := Max(1, Round(P[0]));
  Levels := ClampI(Round(P[1]), 2, 64);
  Src := R.Clone;
  try
    Rows := RowTable(Src);
    SetLength(Lv, W * H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        Q := Rows[Y]^[X];
        Lv[Y * W + X] := (Luminance(Q) * Levels) shr 8;
      end;
    SetLength(YIdx, 2 * Rad + 1);
    for Y := 0 to H - 1 do
    begin
      for K := -Rad to Rad do YIdx[K + Rad] := ClampI(Y + K, 0, H - 1);
      for I := 0 to 63 do
      begin
        Cnt[I] := 0; SR[I] := 0; SG[I] := 0; SB[I] := 0;
      end;
      for Col := -Rad to Rad do AddCol(ClampI(Col, 0, W - 1), 1);
      DRow := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        Best := 0;
        for L := 1 to Levels - 1 do
          if Cnt[L] > Cnt[Best] then Best := L;
        if Cnt[Best] > 0 then
        begin
          DRow^[X].R := SR[Best] div Cnt[Best];
          DRow^[X].G := SG[Best] div Cnt[Best];
          DRow^[X].B := SB[Best] div Cnt[Best];
        end;
        if X < W - 1 then
        begin
          AddCol(Max(X - Rad, 0), -1);
          AddCol(Min(X + Rad + 1, W - 1), 1);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltWatercolor(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  E: TBytePlane;
  W, H, X, Y, Ch, V, Q: Integer;
  F, EI: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  EI := P[1] / 100;
  Src := R.Clone;
  try
    MedianRaster(Src, R, Max(1, Round(P[0])));
  finally
    Src.Free;
  end;
  GaussianBlurRaster(R, 0.8);
  E := SobelMagPlane(LuminancePlane(R), W, H, 1 / 400 * 255);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      F := 1 - EI * E[Y * W + X] / 255 * 0.7;
      for Ch := 0 to 2 do
      begin
        V := PPix4(@Row^[X])^[Ch];
        Q := Round(V / 24) * 24;
        V := (V + Q) div 2;
        PPix4(@Row^[X])^[Ch] := ClampF255(V * F + (1 - F) * 0.15 * V);
      end;
    end;
    Prog(Y, H);
  end;
end;

procedure FltPencilSketch(R: TRaster; const P: TFParams; const C: TPixel);
var
  G, Inv: TBytePlane;
  L: TLut;
  W, H, X, Y, I, B, V: Integer;
  Row: PPixelArray;
  Ex: Single;
begin
  W := R.Width; H := R.Height;
  G := LuminancePlane(R);
  SetLength(Inv, W * H);
  for I := 0 to W * H - 1 do Inv[I] := 255 - G[I];
  BlurBytePlane(@Inv[0], W, H, Max(0.5, P[0]));
  Ex := 1 + P[1] / 50;
  for I := 0 to 255 do L[I] := ClampF255(255 * Power(I / 255, Ex));
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      B := Inv[I];
      if B >= 255 then V := 255 else V := Min(255, (G[I] * 255) div (255 - B));
      V := L[V];
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, H);
  end;
end;

procedure FltCharcoal(R: TRaster; const P: TFParams; const C: TPixel);
var
  G, E: TBytePlane;
  W, H, X, Y, I, V: Integer;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  G := LuminancePlane(R);
  BlurBytePlane(@G[0], W, H, 0.5 + P[0] / 2);
  E := SobelMagPlane(G, W, H, P[1] / 4);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      I := Y * W + X;
      V := 255 - E[I];
      V := (V * (100 + G[I] * 155 div 255)) div 255;
      Row^[X].R := V; Row^[X].G := V; Row^[X].B := V;
    end;
    Prog(Y, H);
  end;
end;

procedure FltMosaic(R: TRaster; const P: TFParams; const C: TPixel);
var
  W, H, S, BX, BY, X, Y, SR, SG, SB, SA, N, A: Integer;
  Row: PPixelArray;
  Avg: TPixel;
begin
  W := R.Width; H := R.Height;
  S := Max(2, Round(P[0]));
  BY := 0;
  while BY < H do
  begin
    BX := 0;
    while BX < W do
    begin
      SR := 0; SG := 0; SB := 0; SA := 0; N := 0;
      for Y := BY to Min(BY + S, H) - 1 do
      begin
        Row := R.Scanline(Y);
        for X := BX to Min(BX + S, W) - 1 do
        begin
          A := Row^[X].A;
          Inc(SA, A); Inc(SR, Row^[X].R * A); Inc(SG, Row^[X].G * A); Inc(SB, Row^[X].B * A);
          Inc(N);
        end;
      end;
      StoreAvg(Avg, SR, SG, SB, SA, N);
      for Y := BY to Min(BY + S, H) - 1 do
      begin
        Row := R.Scanline(Y);
        for X := BX to Min(BX + S, W) - 1 do Row^[X] := Avg;
      end;
      Inc(BX, S);
    end;
    Prog(BY, H);
    Inc(BY, S);
  end;
end;

procedure FltCrystallize(R: TRaster; const P: TFParams; const C: TPixel);
var
  W, H, S, GW, GH, I, J, X, Y, CI, CJ, Best, Idx: Integer;
  SX, SY: TSingleArr;
  Site: TIntArr;
  SumR, SumG, SumB, SumA, Cnt: TIntArr;
  D, BestD, PX, PY: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  S := Max(3, Round(P[0]));
  GW := W div S + 1; GH := H div S + 1;
  SetLength(SX, GW * GH); SetLength(SY, GW * GH);
  GSeed := 88172645;
  for J := 0 to GH - 1 do
    for I := 0 to GW - 1 do
    begin
      SX[J * GW + I] := (I + 0.1 + 0.8 * RandF) * S;
      SY[J * GW + I] := (J + 0.1 + 0.8 * RandF) * S;
    end;
  SetLength(Site, W * H);
  SetLength(SumR, GW * GH); SetLength(SumG, GW * GH);
  SetLength(SumB, GW * GH); SetLength(SumA, GW * GH); SetLength(Cnt, GW * GH);
  for I := 0 to GW * GH - 1 do
  begin
    SumR[I] := 0; SumG[I] := 0; SumB[I] := 0; SumA[I] := 0; Cnt[I] := 0;
  end;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    PY := Y + 0.5;
    CJ := Y div S;
    for X := 0 to W - 1 do
    begin
      PX := X + 0.5;
      CI := X div S;
      Best := CJ * GW + CI;
      BestD := 1E30;
      for J := Max(CJ - 1, 0) to Min(CJ + 1, GH - 1) do
        for I := Max(CI - 1, 0) to Min(CI + 1, GW - 1) do
        begin
          Idx := J * GW + I;
          D := Sqr(SX[Idx] - PX) + Sqr(SY[Idx] - PY);
          if D < BestD then
          begin
            BestD := D;
            Best := Idx;
          end;
        end;
      Site[Y * W + X] := Best;
      Inc(SumR[Best], Row^[X].R); Inc(SumG[Best], Row^[X].G);
      Inc(SumB[Best], Row^[X].B); Inc(SumA[Best], Row^[X].A);
      Inc(Cnt[Best]);
    end;
    Prog(Y, 2 * H);
  end;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      Idx := Site[Y * W + X];
      Row^[X].R := SumR[Idx] div Cnt[Idx];
      Row^[X].G := SumG[Idx] div Cnt[Idx];
      Row^[X].B := SumB[Idx] div Cnt[Idx];
      Row^[X].A := SumA[Idx] div Cnt[Idx];
    end;
    Prog(H + Y, 2 * H);
  end;
end;

procedure FltCartoon(R: TRaster; const P: TFParams; const C: TPixel);
var
  E: TBytePlane;
  L: TLut;
  W, H, X, Y, Thr: Integer;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Thr := Round(P[1]);
  GaussianBlurRaster(R, 1.5);
  E := SobelMagPlane(LuminancePlane(R), W, H, 0.25);
  MakePosterLut(Round(P[0]), L);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
      if E[Y * W + X] > Thr then
      begin
        Row^[X].R := 0; Row^[X].G := 0; Row^[X].B := 0;
      end
      else
      begin
        Row^[X].R := L[Row^[X].R];
        Row^[X].G := L[Row^[X].G];
        Row^[X].B := L[Row^[X].B];
      end;
    Prog(Y, H);
  end;
end;

procedure FltGlowingEdges(R: TRaster; const P: TFParams; const C: TPixel);
var
  Sm: TRaster;
  Pl, Mg: TBytePlane;
  W, H, X, Y, Ch: Integer;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Sm := R.Clone;
  try
    if P[0] > 0 then GaussianBlurRaster(Sm, P[0]);
    for Ch := 0 to 2 do
    begin
      Pl := ChannelPlane(Sm, Ch);
      Mg := SobelMagPlane(Pl, W, H, P[1] / 4);
      for Y := 0 to H - 1 do
      begin
        Row := R.Scanline(Y);
        for X := 0 to W - 1 do
          PPix4(@Row^[X])^[Ch] := Mg[Y * W + X];
      end;
      Prog(Ch + 1, 3);
    end;
  finally
    Sm.Free;
  end;
end;

procedure FltHalftone(R: TRaster; const P: TFParams; const C: TPixel);
const
  ChAngle: array[0..2] of Single = (0, 75, 15); (* B, G, R screens relative to base *)
var
  Bl: TRaster;
  Rows: TRowTable;
  W, H, X, Y, Ch, NCh, SXi, SYi: Integer;
  S, U, V, CU, CV, CS, SN, Dist, Rad, Cov, Dark, CX, CY: Single;
  ACos, ASin: array[0..2] of Single;
  Color: Boolean;
  Row: PPixelArray;
  Q: TPixel;
  Val: Byte;
begin
  W := R.Width; H := R.Height;
  S := Max(3, P[0]);
  Color := P[2] >= 0.5;
  if Color then NCh := 3 else NCh := 1;
  for Ch := 0 to 2 do
  begin
    if Color then
    begin
      ACos[Ch] := Cos((P[1] + ChAngle[Ch]) * Pi / 180);
      ASin[Ch] := Sin((P[1] + ChAngle[Ch]) * Pi / 180);
    end
    else
    begin
      ACos[Ch] := Cos(P[1] * Pi / 180);
      ASin[Ch] := Sin(P[1] * Pi / 180);
    end;
  end;
  Bl := R.Clone;
  try
    BoxBlurRaster(Bl, Max(1, Round(S / 2)));
    Rows := RowTable(Bl);
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
        for Ch := 0 to NCh - 1 do
        begin
          CS := ACos[Ch]; SN := ASin[Ch];
          U := (X + 0.5) * CS + (Y + 0.5) * SN;
          V := -(X + 0.5) * SN + (Y + 0.5) * CS;
          CU := (Floor(U / S) + 0.5) * S;
          CV := (Floor(V / S) + 0.5) * S;
          CX := CU * CS - CV * SN;
          CY := CU * SN + CV * CS;
          SXi := ClampI(Floor(CX), 0, W - 1);
          SYi := ClampI(Floor(CY), 0, H - 1);
          Q := Rows[SYi]^[SXi];
          if Color then Dark := (255 - PPix4(@Q)^[Ch]) / 255
          else Dark := (255 - Luminance(Q)) / 255;
          Rad := S * 0.7071 * Sqrt(Dark);
          Dist := Sqrt(Sqr(U - CU) + Sqr(V - CV));
          Cov := ClampF(Rad - Dist + 0.5, 0, 1);
          Val := ClampF255(255 * (1 - Cov));
          if Color then PPix4(@Row^[X])^[Ch] := Val
          else
          begin
            Row^[X].R := Val; Row^[X].G := Val; Row^[X].B := Val;
          end;
        end;
      Prog(Y, H);
    end;
  finally
    Bl.Free;
  end;
end;

(* ======================================================================
   DISTORT (inverse mapping with bilinear sampling)
   ====================================================================== *)

procedure FltSwirl(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  W, H, X, Y: Integer;
  CX, CY, Rad, DX, DY, D, T, Th, CS, SN: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  CX := W / 2; CY := H / 2;
  Rad := Max(1, Min(W, H) / 2 * P[1] / 100);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        DX := X + 0.5 - CX; DY := Y + 0.5 - CY;
        D := Sqrt(DX * DX + DY * DY);
        if D < Rad then
        begin
          T := 1 - D / Rad;
          Th := P[0] * Pi / 180 * T * T;
          CS := Cos(Th); SN := Sin(Th);
          Row^[X] := Src.SampleBilinear(CX + DX * CS - DY * SN - 0.5, CY + DX * SN + DY * CS - 0.5);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltPinch(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  W, H, X, Y: Integer;
  CX, CY, Rad, DX, DY, D, E, RN, F: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  CX := W / 2; CY := H / 2;
  Rad := Max(1, Min(W, H) / 2);
  E := 1 - 0.5 * P[0] / 100;
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        DX := X + 0.5 - CX; DY := Y + 0.5 - CY;
        D := Sqrt(DX * DX + DY * DY);
        if (D < Rad) and (D > 1E-6) then
        begin
          RN := D / Rad;
          F := Power(RN, E) / RN;
          Row^[X] := Src.SampleBilinear(CX + DX * F - 0.5, CY + DY * F - 0.5);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltRipple(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  W, H, X, Y: Integer;
  A, L: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  A := P[0]; L := Max(2, P[1]);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
        Row^[X] := Src.SampleBilinear(X + A * Sin(2 * Pi * Y / L), Y + A * Sin(2 * Pi * X / L));
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltSpherize(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  W, H, X, Y: Integer;
  CX, CY, Rad, DX, DY, D, RN, RN2, A: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  CX := W / 2; CY := H / 2;
  Rad := Max(1, Min(W, H) / 2);
  A := P[0] / 100;
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        DX := X + 0.5 - CX; DY := Y + 0.5 - CY;
        D := Sqrt(DX * DX + DY * DY);
        if (D < Rad) and (D > 1E-6) then
        begin
          RN := D / Rad;
          if A >= 0 then RN2 := RN + A * (ArcSin(RN) * 2 / Pi - RN)
          else RN2 := RN - A * (Sin(RN * Pi / 2) - RN);
          Row^[X] := Src.SampleBilinear(CX + DX * RN2 / RN - 0.5, CY + DY * RN2 / RN - 0.5);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltPolar(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  W, H, X, Y: Integer;
  CX, CY, RMax, DX, DY, Th, Rr: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  CX := W / 2; CY := H / 2;
  RMax := Max(1, Min(W, H) / 2);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        if P[0] < 0.5 then
        begin
          (* rectangular to polar: rows become rings, columns become angles *)
          DX := X + 0.5 - CX; DY := Y + 0.5 - CY;
          Th := ArcTan2(DX, -DY);
          if Th < 0 then Th := Th + 2 * Pi;
          Rr := Sqrt(DX * DX + DY * DY);
          Row^[X] := Src.SampleBilinear(Th / (2 * Pi) * W - 0.5, Rr / RMax * H - 0.5);
        end
        else
        begin
          Th := (X + 0.5) / W * 2 * Pi;
          Rr := (Y + 0.5) / H * RMax;
          Row^[X] := Src.SampleBilinear(CX + Rr * Sin(Th) - 0.5, CY - Rr * Cos(Th) - 0.5);
        end;
      end;
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

procedure FltOffset(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  W, H, X, Y, OX, OY: Integer;
  Row, SRow: PPixelArray;
begin
  W := R.Width; H := R.Height;
  OX := Round(W * P[0] / 100) mod W; if OX < 0 then Inc(OX, W);
  OY := Round(H * P[1] / 100) mod H; if OY < 0 then Inc(OY, H);
  Src := R.Clone;
  try
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      SRow := Src.Scanline((Y - OY + H) mod H);
      for X := 0 to W - 1 do
        Row^[X] := SRow^[(X - OX + W) mod W];
    end;
  finally
    Src.Free;
  end;
end;

procedure FltTile(R: TRaster; const P: TFParams; const C: TPixel);
var
  Src: TRaster;
  W, H, X, Y, N: Integer;
  SY: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  N := Max(1, Round(P[0]));
  if N = 1 then Exit;
  Src := R.Clone;
  try
    (* pre-blur a little so the downscaled tiles do not alias badly *)
    if N > 2 then BoxBlurRaster(Src, N div 2);
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      SY := Frac((Y + 0.5) * N / H) * H - 0.5;
      for X := 0 to W - 1 do
        Row^[X] := Src.SampleBilinear(Frac((X + 0.5) * N / W) * W - 0.5, SY);
      Prog(Y, H);
    end;
  finally
    Src.Free;
  end;
end;

(* ======================================================================
   STYLIZE
   ====================================================================== *)

procedure FltSolarize(R: TRaster; const P: TFParams; const C: TPixel);
var
  L: TLut;
  I, T: Integer;
begin
  T := Round(P[0]);
  for I := 0 to 255 do
    if I > T then L[I] := 255 - I else L[I] := I;
  ApplyLut(R, L, L, L);
end;

procedure FltBevel(R: TRaster; const P: TFParams; const C: TPixel);
const
  LX = -0.57735; LY = -0.57735; LZ = 0.57735;
var
  Hm: TBytePlane;
  W, H, X, Y, Ch, V: Integer;
  K, GX, GY, NL, Shade: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  if HasTransparency(R) then Hm := ChannelPlane(R, 3)
  else Hm := LuminancePlane(R);
  BlurBytePlane(@Hm[0], W, H, Max(0.5, P[0] / 2));
  K := P[1] / 1000;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      if Row^[X].A = 0 then Continue;
      GX := (Hm[Y * W + Min(X + 1, W - 1)] - Hm[Y * W + Max(X - 1, 0)]) * 0.5 * K;
      GY := (Hm[Min(Y + 1, H - 1) * W + X] - Hm[Max(Y - 1, 0) * W + X]) * 0.5 * K;
      (* normal = (-GX, -GY, 1) normalised *)
      NL := Sqrt(GX * GX + GY * GY + 1);
      Shade := ((-GX) * LX + (-GY) * LY + LZ) / NL - LZ;
      Shade := ClampF(Shade * 2, -1, 1);
      if Shade = 0 then Continue;
      for Ch := 0 to 2 do
      begin
        V := PPix4(@Row^[X])^[Ch];
        if Shade > 0 then V := Round(V + (255 - V) * Shade)
        else V := Round(V + V * Shade);
        PPix4(@Row^[X])^[Ch] := Clamp255(V);
      end;
    end;
    Prog(Y, H);
  end;
end;

(* Puts a coloured layer with per-pixel alpha Under the raster *)
procedure CompositeUnder(R: TRaster; const Under: TBytePlane; const C: TPixel; Strength: Single);
var
  W, H, X, Y, SA, PA, OA, T: Integer;
  Row: PPixelArray;
  Px: TPixel;
begin
  W := R.Width; H := R.Height;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      SA := Round(Under[Y * W + X] * Strength * C.A / 255);
      if SA > 255 then SA := 255;
      if SA <= 0 then Continue;
      Px := Row^[X];
      PA := Px.A;
      if PA = 255 then Continue;
      T := (SA * (255 - PA) + 127) div 255;
      OA := PA + T;
      if OA = 0 then Continue;
      Row^[X].R := Clamp255((Px.R * PA + C.R * T + OA div 2) div OA);
      Row^[X].G := Clamp255((Px.G * PA + C.G * T + OA div 2) div OA);
      Row^[X].B := Clamp255((Px.B * PA + C.B * T + OA div 2) div OA);
      Row^[X].A := Clamp255(OA);
    end;
  end;
end;

procedure FltDropShadow(R: TRaster; const P: TFParams; const C: TPixel);
var
  Sh: TBytePlane;
  W, H, X, Y, OX, OY, SX, SY: Integer;
begin
  W := R.Width; H := R.Height;
  OX := Round(P[0]); OY := Round(P[1]);
  SetLength(Sh, W * H);
  for Y := 0 to H - 1 do
  begin
    SY := Y - OY;
    for X := 0 to W - 1 do
    begin
      SX := X - OX;
      if (SX >= 0) and (SY >= 0) and (SX < W) and (SY < H) then
        Sh[Y * W + X] := R.Scanline(SY)^[SX].A
      else
        Sh[Y * W + X] := 0;
    end;
  end;
  Prog(1, 3);
  if P[2] > 0 then BlurBytePlane(@Sh[0], W, H, P[2] / 2);
  Prog(2, 3);
  CompositeUnder(R, Sh, C, 1);
end;

procedure FltGlow(R: TRaster; const P: TFParams; const C: TPixel);
var
  Pl: TBytePlane;
  W, H, X, Y, I, K, Ch, V: Integer;
  Str: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Str := P[1] / 100;
  if HasTransparency(R) then
  begin
    (* outer glow around the opaque shape *)
    Pl := ChannelPlane(R, 3);
    BlurBytePlane(@Pl[0], W, H, Max(0.5, P[0] / 2));
    CompositeUnder(R, Pl, C, 2 * Str);
  end
  else
  begin
    (* opaque image: highlights bloom in the glow colour *)
    Pl := LuminancePlane(R);
    for I := 0 to W * H - 1 do
      Pl[I] := Clamp255((Pl[I] - 150) * 255 div 105);
    BlurBytePlane(@Pl[0], W, H, Max(0.5, P[0] / 2));
    for Y := 0 to H - 1 do
    begin
      Row := R.Scanline(Y);
      for X := 0 to W - 1 do
      begin
        K := Round(Min(255, Pl[Y * W + X] * 2) * Str * C.A / 255);
        if K <= 0 then Continue;
        for Ch := 0 to 2 do
        begin
          V := PPix4(@Row^[X])^[Ch];
          (* screen with colour * K *)
          V := 255 - ((255 - V) * (255 - (PPix4(@C)^[Ch] * K) div 255)) div 255;
          PPix4(@Row^[X])^[Ch] := Clamp255(V);
        end;
      end;
    end;
  end;
end;

procedure FltVignette(R: TRaster; const P: TFParams; const C: TPixel);
var
  W, H, X, Y: Integer;
  Amt, St, HX, HY, ND, T, F: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Amt := P[0] / 100;
  St := ClampF(P[1] / 100, 0, 0.99);
  HX := Max(0.5, W / 2); HY := Max(0.5, H / 2);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      ND := Sqrt(Sqr((X + 0.5 - HX) / HX) + Sqr((Y + 0.5 - HY) / HY)) / Sqrt(2);
      T := ClampF((ND - St) / (1 - St), 0, 1);
      T := T * T * (3 - 2 * T);
      F := 1 - Amt * T;
      Row^[X].R := ClampF255(Row^[X].R * F);
      Row^[X].G := ClampF255(Row^[X].G * F);
      Row^[X].B := ClampF255(Row^[X].B * F);
    end;
    Prog(Y, H);
  end;
end;

procedure FltLensFlare(R: TRaster; const P: TFParams; const C: TPixel);
const
  GhostT: array[0..4] of Single = (0.4, 0.7, 1.2, 1.5, 1.9);
  GhostR: array[0..4] of Single = (0.03, 0.06, 0.02, 0.08, 0.045);
  GhostCR: array[0..4] of Single = (0.4, 1.0, 0.3, 0.5, 1.0);
  GhostCG: array[0..4] of Single = (0.8, 0.6, 1.0, 0.7, 0.4);
  GhostCB: array[0..4] of Single = (1.0, 0.3, 0.5, 1.0, 0.3);
var
  W, H, X, Y, G: Integer;
  B, FX, FY, S, DX, DY, D, D2, Core, Glow, Ring, Ray, AR, AG, AB, GD2, GV: Single;
  ZC, ZS, Z2C, Z2S, Z4C, Z4S, Z8C, Z8S, C12, T, T2, T4, T8: Single;
  CoreR2, RingR, RingW, GlowK, RayK: Single;
  GX, GY, GR2: array[0..4] of Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  B := P[0] / 100;
  FX := P[1] / 100 * W; FY := P[2] / 100 * H;
  S := Max(4, Min(W, H));
  CoreR2 := 2 * Sqr(S * 0.03);
  RingR := S * 0.22; RingW := S * 0.012;
  GlowK := 1 / (S * 0.12); RayK := 1 / (S * 0.25);
  for G := 0 to 4 do
  begin
    (* ghosts sit on the line from the flare through the image centre *)
    GX[G] := FX + (W / 2 - FX) * GhostT[G];
    GY[G] := FY + (H / 2 - FY) * GhostT[G];
    GR2[G] := Sqr(S * GhostR[G]);
  end;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      DX := X + 0.5 - FX; DY := Y + 0.5 - FY;
      D2 := DX * DX + DY * DY;
      D := Sqrt(D2);
      if D2 < CoreR2 * 12 then Core := Exp(-D2 / CoreR2) else Core := 0;
      Glow := 0.55 * Exp(-D * GlowK);
      T := (D - RingR) / RingW;
      if Abs(T) < 4 then Ring := 0.25 * Exp(-T * T) else Ring := 0;
      (* rays: ((1 + cos 12a) / 2)^24, cos 12a from repeated squaring of the unit vector *)
      if D > 1E-6 then
      begin
        ZC := DX / D; ZS := DY / D;
        Z2C := ZC * ZC - ZS * ZS; Z2S := 2 * ZC * ZS;
        Z4C := Z2C * Z2C - Z2S * Z2S; Z4S := 2 * Z2C * Z2S;
        Z8C := Z4C * Z4C - Z4S * Z4S; Z8S := 2 * Z4C * Z4S;
        C12 := Z8C * Z4C - Z8S * Z4S;
      end
      else
        C12 := 1;
      T := 0.5 + 0.5 * C12;
      T2 := T * T; T4 := T2 * T2; T8 := T4 * T4;
      Ray := T8 * T8 * T8 * 0.45 * Exp(-D * RayK);
      AR := Core + Glow + Ray + Ring * 0.6;
      AG := Core + Glow * 0.85 + Ray + Ring * 0.9;
      AB := Core + Glow * 0.6 + Ray * 0.9 + Ring;
      for G := 0 to 4 do
      begin
        GD2 := Sqr(X + 0.5 - GX[G]) + Sqr(Y + 0.5 - GY[G]);
        if GD2 < GR2[G] then
        begin
          GV := 0.25 * Sqrt(1 - Sqrt(GD2 / GR2[G]));
          AR := AR + GV * GhostCR[G]; AG := AG + GV * GhostCG[G]; AB := AB + GV * GhostCB[G];
        end;
      end;
      Row^[X].R := ClampF255(Row^[X].R + AR * 255 * B);
      Row^[X].G := ClampF255(Row^[X].G + AG * 255 * B);
      Row^[X].B := ClampF255(Row^[X].B + AB * 255 * B);
    end;
    Prog(Y, H);
  end;
end;

function CanvasHeight(X, Y, Per: Integer): Single;
var
  I, J: Integer;
  FX, FY: Single;
begin
  X := X + Per * 4096; Y := Y + Per * 4096;
  I := X div Per; J := Y div Per;
  FX := ((X mod Per) + 0.5) / Per;
  FY := ((Y mod Per) + 0.5) / Per;
  if Odd(I + J) then Result := Sin(Pi * FX) else Result := Sin(Pi * FY);
  Result := Result + ((HashXY(X, Y) and 255) / 255 - 0.5) * 0.3;
end;

procedure FltTexture(R: TRaster; const P: TFParams; const C: TPixel);
var
  W, H, X, Y, Per: Integer;
  Dp, S: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Dp := P[0] / 100;
  Per := Max(2, Round(P[1] * 2));
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      S := (CanvasHeight(X, Y, Per) - CanvasHeight(X - 1, Y - 1, Per)) * Dp * 90;
      Row^[X].R := ClampF255(Row^[X].R + S);
      Row^[X].G := ClampF255(Row^[X].G + S);
      Row^[X].B := ClampF255(Row^[X].B + S);
    end;
    Prog(Y, H);
  end;
end;

(* ======================================================================
   WEB
   ====================================================================== *)

procedure FltButtonBevel(R: TRaster; const P: TFParams; const C: TPixel);
var
  W, H, X, Y, Ch, V, DL, DT, DR, DB, M: Integer;
  BW, K, T: Single;
  Light: Boolean;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  BW := Max(1, P[0]);
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      DL := X; DT := Y; DR := W - 1 - X; DB := H - 1 - Y;
      M := Min(Min(DL, DT), Min(DR, DB));
      if M >= BW then Continue;
      (* top/left faces are lit, bottom/right faces are shaded *)
      Light := Min(DL, DT) <= Min(DR, DB);
      if (DT = M) and (DR < DT) then Light := False;
      if (DL = M) and (DB < DL) then Light := False;
      T := 1 - (M + 0.5) / BW;
      K := P[1] / 100 * (0.55 + 0.45 * T);
      for Ch := 0 to 2 do
      begin
        V := PPix4(@Row^[X])^[Ch];
        if Light then V := Round(V + (255 - V) * K) else V := Round(V * (1 - K));
        PPix4(@Row^[X])^[Ch] := Clamp255(V);
      end;
    end;
    Prog(Y, H);
  end;
end;

procedure FltWebSafe(R: TRaster; const P: TFParams; const C: TPixel);
const
  Bayer: array[0..3, 0..3] of Integer = ((0, 8, 2, 10), (12, 4, 14, 6), (3, 11, 1, 9), (15, 7, 13, 5));
var
  W, H, X, Y, Ch: Integer;
  Dither: Boolean;
  D: Single;
  Row: PPixelArray;
begin
  W := R.Width; H := R.Height;
  Dither := P[0] >= 0.5;
  for Y := 0 to H - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to W - 1 do
    begin
      if Dither then D := ((Bayer[Y and 3, X and 3] + 0.5) / 16 - 0.5) * 51 else D := 0;
      for Ch := 0 to 2 do
        PPix4(@Row^[X])^[Ch] := ClampI(Round((PPix4(@Row^[X])^[Ch] + D) / 51), 0, 5) * 51;
    end;
    Prog(Y, H);
  end;
end;

(* ======================================================================
   Registry
   ====================================================================== *)

procedure AddFilter(const AName, ACat: string; AProc: TFilterProc; AUsesColor: Boolean = False);
var
  N: Integer;
begin
  N := Length(GInfos);
  SetLength(GInfos, N + 1);
  SetLength(GProcs, N + 1);
  GInfos[N] := GEmptyInfo;
  GInfos[N].Name := AName;
  GInfos[N].Category := ACat;
  GInfos[N].ParamCount := 0;
  GInfos[N].UsesColor := AUsesColor;
  GProcs[N] := AProc;
end;

procedure AddParam(const AName: string; AMin, AMax, ADef: Single);
var
  N, K: Integer;
begin
  N := High(GInfos);
  K := GInfos[N].ParamCount;
  if K > 2 then Exit;
  GInfos[N].Params[K].Name := AName;
  GInfos[N].Params[K].MinValue := AMin;
  GInfos[N].Params[K].MaxValue := AMax;
  GInfos[N].Params[K].DefValue := ADef;
  GInfos[N].ParamCount := K + 1;
end;

(* Same as AddParam, for a parameter that is a length in pixels *)
procedure AddSParam(const AName: string; AMin, AMax, ADef: Single);
var
  N, K: Integer;
begin
  N := High(GInfos);
  K := GInfos[N].ParamCount;
  if K > 2 then Exit;
  AddParam(AName, AMin, AMax, ADef);
  GInfos[N].Params[K].Spatial := True;
end;

procedure RegisterFilters;
begin
  (* Adjust *)
  AddFilter('Brightness/Contrast', 'Adjust', FltBrightContrast);
  AddParam('Brightness', -100, 100, 10); AddParam('Contrast', -100, 100, 10);
  AddFilter('Hue/Saturation/Lightness', 'Adjust', FltHSL);
  AddParam('Hue', -180, 180, 30); AddParam('Saturation', -100, 100, 0); AddParam('Lightness', -100, 100, 0);
  AddFilter('Gamma', 'Adjust', FltGamma);
  AddParam('Gamma', 0.1, 5, 1.5);
  AddFilter('Levels', 'Adjust', FltLevels);
  AddParam('Black Point', 0, 254, 10); AddParam('White Point', 1, 255, 245); AddParam('Gamma', 0.1, 5, 1);
  AddFilter('Color Balance', 'Adjust', FltColorBalance);
  AddParam('Red', -100, 100, 10); AddParam('Green', -100, 100, 0); AddParam('Blue', -100, 100, -10);
  AddFilter('Invert', 'Adjust', FltInvert);
  AddFilter('Grayscale', 'Adjust', FltGrayscale);
  AddFilter('Sepia', 'Adjust', FltSepia);
  AddParam('Amount', 0, 100, 100);
  AddFilter('Threshold', 'Adjust', FltThreshold);
  AddParam('Level', 0, 255, 128);
  AddFilter('Posterize', 'Adjust', FltPosterize);
  AddParam('Levels', 2, 64, 4);
  AddFilter('Equalize', 'Adjust', FltEqualize);
  AddFilter('Auto Contrast', 'Adjust', FltAutoContrast);
  AddParam('Clip %', 0, 10, 0.5);
  AddFilter('Colorize', 'Adjust', FltColorize, True);
  AddParam('Amount', 0, 100, 100);
  AddFilter('Desaturate', 'Adjust', FltDesaturate);
  AddParam('Amount', 0, 100, 50);
  AddFilter('Channel Mixer', 'Adjust', FltChannelMixer);
  AddParam('Red <- Green', -100, 100, 30); AddParam('Green <- Blue', -100, 100, 0); AddParam('Blue <- Red', -100, 100, 0);

  (* Blur *)
  AddFilter('Gaussian Blur', 'Blur', FltGaussian);
  AddSParam('Radius', 0.5, 100, 3);
  AddFilter('Box Blur', 'Blur', FltBoxBlur);
  AddSParam('Radius', 1, 100, 3);
  AddFilter('Motion Blur', 'Blur', FltMotionBlur);
  AddParam('Angle', 0, 360, 0); AddSParam('Distance', 1, 200, 10);
  AddFilter('Zoom Blur', 'Blur', FltZoomBlur);
  AddParam('Amount', 1, 100, 20); AddParam('Center X %', 0, 100, 50); AddParam('Center Y %', 0, 100, 50);
  AddFilter('Smart Blur', 'Blur', FltSmartBlur);
  AddSParam('Radius', 1, 20, 3); AddParam('Threshold', 1, 100, 25);
  AddFilter('Median', 'Blur', FltMedian);
  AddSParam('Radius', 1, 10, 1);

  (* Sharpen *)
  AddFilter('Sharpen', 'Sharpen', FltSharpen);
  AddParam('Amount', 0, 100, 50);
  AddFilter('Unsharp Mask', 'Sharpen', FltUnsharp);
  AddSParam('Radius', 0.5, 50, 2); AddParam('Amount', 0, 500, 100); AddParam('Threshold', 0, 255, 0);

  (* Edge *)
  AddFilter('Find Edges', 'Edge', FltFindEdges);
  AddFilter('Emboss', 'Edge', FltEmboss);
  AddParam('Angle', 0, 360, 135); AddParam('Depth', 1, 10, 3);
  AddFilter('Trace Contour', 'Edge', FltOutline);
  AddParam('Level', 0, 255, 128);
  AddFilter('Laplacian', 'Edge', FltLaplacian);
  AddParam('Strength', 1, 10, 2);

  (* Noise *)
  AddFilter('Add Noise', 'Noise', FltAddNoise);
  AddParam('Amount', 0, 100, 20); AddParam('Monochrome', 0, 1, 0);
  AddFilter('Despeckle', 'Noise', FltDespeckle);
  AddParam('Edge Threshold', 0, 255, 40);
  AddFilter('Dust & Scratches', 'Noise', FltDustScratches);
  AddSParam('Radius', 1, 10, 2); AddParam('Threshold', 0, 255, 30);

  (* Artistic *)
  AddFilter('Oil Paint', 'Artistic', FltOilPaint);
  AddSParam('Radius', 1, 10, 3); AddParam('Levels', 4, 64, 20);
  AddFilter('Watercolor', 'Artistic', FltWatercolor);
  AddSParam('Brush Size', 1, 5, 2); AddParam('Edge Intensity', 0, 100, 40);
  AddFilter('Pencil Sketch', 'Artistic', FltPencilSketch);
  AddSParam('Radius', 1, 30, 5); AddParam('Darkness', 0, 100, 50);
  AddFilter('Charcoal', 'Artistic', FltCharcoal);
  AddSParam('Thickness', 0, 10, 2); AddParam('Contrast', 1, 10, 3);
  AddFilter('Mosaic', 'Artistic', FltMosaic);
  AddSParam('Cell Size', 2, 100, 8);
  AddFilter('Crystallize', 'Artistic', FltCrystallize);
  AddSParam('Cell Size', 3, 100, 12);
  AddFilter('Posterized Cartoon', 'Artistic', FltCartoon);
  AddParam('Levels', 2, 16, 6); AddParam('Edge Threshold', 0, 255, 60);
  AddFilter('Glowing Edges', 'Artistic', FltGlowingEdges);
  AddSParam('Edge Width', 0, 10, 1); AddParam('Brightness', 1, 10, 2);
  AddFilter('Halftone', 'Artistic', FltHalftone);
  AddSParam('Cell Size', 3, 40, 8); AddParam('Angle', 0, 90, 45); AddParam('Color', 0, 1, 0);

  (* Distort *)
  AddFilter('Swirl', 'Distort', FltSwirl);
  AddParam('Angle', -720, 720, 90); AddParam('Radius %', 1, 100, 100);
  AddFilter('Pinch/Bulge', 'Distort', FltPinch);
  AddParam('Amount', -100, 100, 50);
  AddFilter('Ripple', 'Distort', FltRipple);
  AddSParam('Amplitude', 0, 100, 6); AddSParam('Wavelength', 2, 200, 30);
  AddFilter('Spherize', 'Distort', FltSpherize);
  AddParam('Amount', -100, 100, 60);
  AddFilter('Polar Coordinates', 'Distort', FltPolar);
  AddParam('Polar To Rect', 0, 1, 0);
  AddFilter('Offset', 'Distort', FltOffset);
  AddParam('Offset X %', -100, 100, 50); AddParam('Offset Y %', -100, 100, 50);
  AddFilter('Tile', 'Distort', FltTile);
  AddParam('Tiles', 1, 10, 2);

  (* Stylize *)
  AddFilter('Solarize', 'Stylize', FltSolarize);
  AddParam('Threshold', 0, 255, 128);
  AddFilter('Bevel', 'Stylize', FltBevel);
  AddSParam('Width', 1, 50, 8); AddParam('Depth', 1, 100, 50);
  AddFilter('Drop Shadow', 'Stylize', FltDropShadow, True);
  AddSParam('Offset X', -100, 100, 8); AddSParam('Offset Y', -100, 100, 8); AddSParam('Blur', 0, 50, 6);
  AddFilter('Glow', 'Stylize', FltGlow, True);
  AddSParam('Radius', 1, 50, 10); AddParam('Strength', 0, 100, 80);
  AddFilter('Vignette', 'Stylize', FltVignette);
  AddParam('Amount', 0, 100, 50); AddParam('Size', 0, 100, 60);
  AddFilter('Lens Flare', 'Stylize', FltLensFlare);
  AddParam('Brightness', 0, 200, 100); AddParam('Center X %', 0, 100, 30); AddParam('Center Y %', 0, 100, 30);
  AddFilter('Canvas Texture', 'Stylize', FltTexture);
  AddParam('Depth', 0, 100, 40); AddSParam('Scale', 1, 10, 2);

  (* Web *)
  AddFilter('Button Bevel', 'Web', FltButtonBevel);
  AddSParam('Width', 1, 100, 10); AddParam('Depth', 0, 100, 60);
  AddFilter('Web-safe Palette', 'Web', FltWebSafe);
  AddParam('Dither', 0, 1, 0);
end;

(* ======================================================================
   Public API
   ====================================================================== *)

function FilterCount: Integer;
begin
  Result := Length(GInfos);
end;

function FilterInfo(Index: Integer): TFilterInfo;
begin
  if (Index >= 0) and (Index < Length(GInfos)) then Result := GInfos[Index]
  else Result := GEmptyInfo;
end;

function FindFilter(const Name: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(GInfos) do
    if SameText(GInfos[I].Name, Name) then Exit(I);
  Result := -1;
end;

procedure GetFilterCategories(List: TStrings);
var
  I: Integer;
begin
  List.Clear;
  for I := 0 to High(GInfos) do
    if List.IndexOf(GInfos[I].Category) < 0 then List.Add(GInfos[I].Category);
end;

function FilterDefaults(Index: Integer): TFilterParamArray;
var
  I: Integer;
  Info: TFilterInfo;
begin
  Result := nil;
  Info := FilterInfo(Index);
  SetLength(Result, Info.ParamCount);
  for I := 0 to Info.ParamCount - 1 do
    Result[I] := Info.Params[I].DefValue;
end;

function ScaleSpatialParams(Index: Integer; const P: array of Single; Scale: Single): TFilterParamArray;
var
  I: Integer;
  Info: TFilterInfo;
  V: Single;
begin
  Result := nil;
  SetLength(Result, Length(P));
  for I := 0 to High(P) do
    Result[I] := P[I];
  if (Index < 0) or (Index >= Length(GInfos)) then Exit;
  Info := GInfos[Index];
  for I := 0 to Min(High(P), Info.ParamCount - 1) do
    if Info.Params[I].Spatial then
    begin
      V := P[I] * Scale;
      if V > Info.Params[I].MaxValue then V := Info.Params[I].MaxValue;
      if V < Info.Params[I].MinValue then V := Info.Params[I].MinValue;
      Result[I] := V;
    end;
end;

procedure ApplyFilter(Index: Integer; Raster: TRaster; Mask: TMask; MaskOffX, MaskOffY: Integer;
  const P: array of Single; const Color: TPixel; Progress: TFilterProgress);
var
  Info: TFilterInfo;
  Prm: TFParams;
  I, X, Y, MX, MY: Integer;
  Orig: TRaster;
  UseMask: Boolean;
  Row, ORow: PPixelArray;
  MRow: PByte;
  M: Byte;
begin
  if (Index < 0) or (Index >= Length(GInfos)) or (Raster = nil) then Exit;
  GProgress := Progress;
  GLastPct := -1;
  if Assigned(GProgress) then
  begin
    GLastPct := 0;
    GProgress(0);
  end;
  try
    if (Raster.Width > 0) and (Raster.Height > 0) then
    begin
      Info := GInfos[Index];
      for I := 0 to 2 do
      begin
        if I < Info.ParamCount then
        begin
          if I <= High(P) then Prm[I] := P[I] else Prm[I] := Info.Params[I].DefValue;
          Prm[I] := ClampF(Prm[I], Info.Params[I].MinValue, Info.Params[I].MaxValue);
        end
        else
          Prm[I] := 0;
      end;
      UseMask := (Mask <> nil) and (Mask.Width > 0) and (Mask.Height > 0) and (not Mask.IsEmpty);
      Orig := nil;
      if UseMask then Orig := Raster.Clone;
      try
        GProcs[Index](Raster, Prm, Color);
        if UseMask then
          for Y := 0 to Raster.Height - 1 do
          begin
            Row := Raster.Scanline(Y);
            ORow := Orig.Scanline(Y);
            MY := Y + MaskOffY;
            if (MY < 0) or (MY >= Mask.Height) then
            begin
              Move(ORow^[0], Row^[0], Raster.Width * SizeOf(TPixel));
              Continue;
            end;
            MRow := Mask.RowPtr(MY);
            for X := 0 to Raster.Width - 1 do
            begin
              MX := X + MaskOffX;
              if (MX < 0) or (MX >= Mask.Width) then M := 0
              else M := PByteArr(MRow)^[MX];
              if M = 0 then Row^[X] := ORow^[X]
              else if M < 255 then Row^[X] := LerpPixel(ORow^[X], Row^[X], M);
            end;
          end;
      finally
        Orig.Free;
      end;
    end;
  finally
    if Assigned(GProgress) then GProgress(100);
    GProgress := nil;
  end;
end;

initialization
  RegisterFilters;

end.
