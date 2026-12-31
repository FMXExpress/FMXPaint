unit ImgSmartPlace;

(*
  FMXPaint - a smart object's picture reduced onto its rectangle (smart13
  workstream).

  When a smart object is placed SMALLER than its picture on an upright
  rectangle (the common case: a photo or a drawing scaled down to fit),
  sampling the picture at each output pixel's centre (bilinear) aliases:
  every output pixel reads only the 2 x 2 source pixels nearest its
  centre. Photoshop reduces with its "Bicubic Automatic" choice (Bicubic
  Sharper for reductions): a filter as wide as the output pixel's
  footprint. Here each axis is resampled separately (two passes, on
  premultiplied colour) with a cubic convolution kernel
    k(t) = (a + 2)|t|^3 - (a + 3)|t|^2 + 1         |t| < 1
         = a|t|^3 - 5a|t|^2 + 8a|t| - 4a           1 <= |t| < 2
  stretched by 1 / scale on a reduction (so it averages the footprint),
  output pixel i reading the picture around (i + 1/2) / scale - 1/2.
  An axis that is not reduced is sampled with the tent (bilinear) kernel,
  as before. Source taps past the picture's edge repeat the edge pixel;
  output pixels the rectangle covers only in part get that part as alpha.

  The kernel's a (SmartReduceA, -1.6) was FITTED on Photoshop-made files,
  not taken from a published formula. Against Photoshop's stored pixels
  (SmartRastersAgree: premultiplied, max channel difference; mean / share
  of pixels more than 8 off; the import's threshold is 1.5 / 0.5 %):
    - ag-psd's test 'smart-filters-2' (MIT): a 525 x 613 PNG placed at
      219 x 256 under a Liquify smart filter (ImgLiquify, bilinear):
        bilinear placement (before) 4.41 / 19.9 %, a = -0.5 3.36 / 15.5 %,
        -1.0 2.26 / 8.5 %, -1.5 1.30 / 0.57 %, -1.6 1.13 / 0.4 %,
        -1.75 0.93 / 0.4 %, -2.0 0.88 / 0.5 %;
    - the same picture under Median (ag-psd's 'smart-filters'): bilinear
      2.92 / 13.1 %, -1.5 0.60 / 0.3 %, -1.6 0.58 / 0.4 %, -1.75 0.59 / 0.6 %
      (so -1.55 .. -1.625 is where both agree);
    - 75 other reduced smart objects in Photoshop files (psd-tools' tests,
      the psd-hunt downloads, ag-psd), mean over them: bilinear 3.91 /
      12.7 %, -0.5 2.88 / 10.6 %, -1.0 2.46 / 9.0 %, -1.5 2.38 / 8.2 %,
      -1.75 2.42 / 8.2 %, -2.0 2.55 / 8.5 %.
  Widening the kernel more than the scale only made it worse. Photoshop
  calls the method "Bicubic Sharper"; a strongly negative a is how a
  sharpening cubic behaves, which agrees, but the exact kernel is not
  published.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgWarp;

var
  (* the reduction kernel's a (see above) *)
  SmartReduceA: Double = -1.6;
  (* False: the old bilinear sampling everywhere (for comparisons) *)
  SmartReduceEnabled: Boolean = True;

(* Src drawn onto the upright rectangle Q (TL, TR, BR, BL) when Q is upright
   and smaller than Src along at least one axis; nil otherwise (the caller
   then samples as before). ALeft, ATop: the document position of the
   result (the rectangle's pixel box). *)
function SmartPlaceReduce(Src: TRaster; const Q: TWarpQuad; out ALeft, ATop: Integer): TRaster;

(* the same for a given rectangle (document coordinates), any scale *)
function SmartResampleRect(Src: TRaster; X0, Y0, X1, Y1: Double; out ALeft, ATop: Integer): TRaster;

implementation

type
  TTapList = record
    First: array of Integer;  (* first source index per output index *)
    Count: array of Integer;
    W: array of Single;       (* Count weights per output, packed *)
    Start: array of Integer;  (* where each output's weights start in W *)
    Cover: array of Single;   (* how much of the output pixel the rectangle covers *)
  end;

function Cubic(T, A: Double): Double;
begin
  T := Abs(T);
  if T < 1 then Result := ((A + 2) * T - (A + 3)) * T * T + 1
  else if T < 2 then Result := ((A * T - 5 * A) * T + 8 * A) * T - 4 * A
  else Result := 0;
end;

(* taps for N output pixels starting at document coordinate O (integer),
   the picture's SN pixels spanning [P0, P1] *)
procedure MakeTaps(SN, O, N: Integer; P0, P1: Double; out T: TTapList);
var
  I, J, J0, J1, K, Pos: Integer;
  S, F, C, Sum, Wt, Sup, Lo, Hi: Double;
  Tmp: array of Double;
  Idx: array of Integer;
  Reduce: Boolean;
begin
  S := (P1 - P0) / SN;            (* output pixels per source pixel *)
  Reduce := S < 1 - 1E-9;
  if Reduce then F := S else F := 1;
  if Reduce then Sup := 2 / F else Sup := 1;
  SetLength(T.First, N);
  SetLength(T.Count, N);
  SetLength(T.Start, N);
  SetLength(T.Cover, N);
  SetLength(T.W, 0);
  Pos := 0;
  for I := 0 to N - 1 do
  begin
    C := (O + I + 0.5 - P0) / S - 0.5;
    J0 := Floor(C - Sup);
    J1 := Ceil(C + Sup);
    SetLength(Tmp, J1 - J0 + 1);
    SetLength(Idx, J1 - J0 + 1);
    Sum := 0;
    K := 0;
    for J := J0 to J1 do
    begin
      if Reduce then Wt := Cubic((J - C) * F, SmartReduceA)
      else Wt := Max(0.0, 1 - Abs(J - C));
      if Wt = 0 then Continue;
      Tmp[K] := Wt;
      Idx[K] := Min(SN - 1, Max(0, J));
      Sum := Sum + Wt;
      Inc(K);
    end;
    if (K = 0) or (Abs(Sum) < 1E-12) then
    begin
      Tmp[0] := 1;
      Idx[0] := Min(SN - 1, Max(0, Round(C)));
      K := 1;
      Sum := 1;
    end;
    (* merge repeated (clamped) indices: they are consecutive *)
    T.Start[I] := Pos;
    T.First[I] := Idx[0];
    T.Count[I] := Idx[K - 1] - Idx[0] + 1;
    SetLength(T.W, Pos + T.Count[I]);
    for J := 0 to T.Count[I] - 1 do T.W[Pos + J] := 0;
    for J := 0 to K - 1 do
      T.W[Pos + Idx[J] - Idx[0]] := T.W[Pos + Idx[J] - Idx[0]] + Tmp[J] / Sum;
    Inc(Pos, T.Count[I]);
    Lo := Max(O + I, P0);
    Hi := Min(O + I + 1, P1);
    T.Cover[I] := Max(0.0, Min(1.0, Hi - Lo));
  end;
end;

function SmartResampleRect(Src: TRaster; X0, Y0, X1, Y1: Double; out ALeft, ATop: Integer): TRaster;
var
  TX, TY: TTapList;
  W, H, SW, SH, X, Y, K, J, Base: Integer;
  Buf: array of Single; (* SH rows x W columns x 4, premultiplied *)
  P: PPixel;
  Wt, R, G, B, A, Al: Single;
  Cv: Double;
  D: PPixel;
begin
  Result := nil;
  ALeft := Floor(X0 + 1E-6);
  ATop := Floor(Y0 + 1E-6);
  W := Ceil(X1 - 1E-6) - ALeft;
  H := Ceil(Y1 - 1E-6) - ATop;
  SW := Src.Width;
  SH := Src.Height;
  if (W <= 0) or (H <= 0) or (SW <= 0) or (SH <= 0) then Exit;
  MakeTaps(SW, ALeft, W, X0, X1, TX);
  MakeTaps(SH, ATop, H, Y0, Y1, TY);
  (* horizontal pass: every source row *)
  SetLength(Buf, SH * W * 4);
  for Y := 0 to SH - 1 do
    for X := 0 to W - 1 do
    begin
      R := 0; G := 0; B := 0; A := 0;
      Base := TX.Start[X];
      P := Src.PixelPtr(TX.First[X], Y);
      for K := 0 to TX.Count[X] - 1 do
      begin
        Wt := TX.W[Base + K];
        Al := P^.A;
        R := R + Wt * P^.R * Al;
        G := G + Wt * P^.G * Al;
        B := B + Wt * P^.B * Al;
        A := A + Wt * Al;
        Inc(P);
      end;
      J := (Y * W + X) * 4;
      Buf[J] := R / 255;
      Buf[J + 1] := G / 255;
      Buf[J + 2] := B / 255;
      Buf[J + 3] := A;
    end;
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
  begin
    D := Result.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      R := 0; G := 0; B := 0; A := 0;
      Base := TY.Start[Y];
      for K := 0 to TY.Count[Y] - 1 do
      begin
        Wt := TY.W[Base + K];
        J := ((TY.First[Y] + K) * W + X) * 4;
        R := R + Wt * Buf[J];
        G := G + Wt * Buf[J + 1];
        B := B + Wt * Buf[J + 2];
        A := A + Wt * Buf[J + 3];
      end;
      Cv := TX.Cover[X] * TY.Cover[Y];
      if A > 255 then A := 255;
      if A < 0 then A := 0;
      if R < 0 then R := 0;
      if G < 0 then G := 0;
      if B < 0 then B := 0;
      if R > A then R := A;
      if G > A then G := A;
      if B > A then B := A;
      if A * Cv < 0.5 then
        D^ := MakePixel(0, 0, 0, 0)
      else
      begin
        D^.R := Byte(Min(255, Round(R * 255 / A)));
        D^.G := Byte(Min(255, Round(G * 255 / A)));
        D^.B := Byte(Min(255, Round(B * 255 / A)));
        D^.A := Byte(Min(255, Round(A * Cv)));
      end;
      Inc(D);
    end;
  end;
end;

function SmartPlaceReduce(Src: TRaster; const Q: TWarpQuad; out ALeft, ATop: Integer): TRaster;
const
  Eps = 1E-4;
var
  X0, Y0, X1, Y1: Double;
begin
  Result := nil;
  ALeft := 0;
  ATop := 0;
  if not SmartReduceEnabled or (Src = nil) or (Src.Width <= 0) or (Src.Height <= 0) then Exit;
  X0 := Q[0].X; Y0 := Q[0].Y; X1 := Q[2].X; Y1 := Q[2].Y;
  (* upright, not mirrored *)
  if (Abs(Q[1].Y - Y0) > Eps) or (Abs(Q[3].X - X0) > Eps) or (Abs(Q[1].X - X1) > Eps) or
    (Abs(Q[3].Y - Y1) > Eps) or (X1 <= X0 + Eps) or (Y1 <= Y0 + Eps) then Exit;
  (* only a reduction along at least one axis *)
  if (X1 - X0 >= Src.Width - Eps) and (Y1 - Y0 >= Src.Height - Eps) then Exit;
  Result := SmartResampleRect(Src, X0, Y0, X1, Y1, ALeft, ATop);
end;

end.
