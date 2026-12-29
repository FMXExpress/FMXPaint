unit ImgMask;

(*
  Lumina Image Studio - selection mask engine.

  Every shape routine renders into a temporary doc-sized shape mask and then
  combines it with the existing mask:
    Replace   = new
    Add       = max(old, new)
    Subtract  = min(old, 255 - new)
    Intersect = min(old, new)

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgFilters;

type
  TMaskOp = (moReplace, moAdd, moSubtract, moIntersect);

procedure MaskRect(Mask: TMask; const R: TIntRect; Op: TMaskOp; Feather: Integer = 0);
procedure MaskEllipse(Mask: TMask; const R: TIntRect; Op: TMaskOp; Feather: Integer = 0); (* antialiased *)
(* freehand/lasso too; even-odd, antialiased with 4x vertical supersampling.
   Points are in document pixel-corner coordinates. *)
procedure MaskPolygon(Mask: TMask; const Pts: TFPointArray; Op: TMaskOp; Feather: Integer = 0);
(* Source is doc-sized composite; tolerance 0..255 on max channel distance incl alpha;
   scanline flood fill without recursion *)
procedure MaskMagicWand(Mask: TMask; Source: TRaster; X, Y: Integer; Tolerance: Integer;
  Contiguous: Boolean; Op: TMaskOp);
procedure MaskColorRange(Mask: TMask; Source: TRaster; const Color: TPixel; Tolerance: Integer;
  Op: TMaskOp); (* soft edges near tolerance *)
procedure MaskFeather(Mask: TMask; Radius: Integer);  (* gaussian-ish blur of the mask *)
procedure MaskGrow(Mask: TMask; Pixels: Integer);
procedure MaskShrink(Mask: TMask; Pixels: Integer);
procedure MaskBorder(Mask: TMask; Width: Integer);   (* ring around the edge *)
procedure MaskSmooth(Mask: TMask; Radius: Integer);  (* blur then threshold at 128 *)
(* brush stroke segment painting into the mask: Hardness 0..1 *)
procedure MaskPaint(Mask: TMask; X1, Y1, X2, Y2: Single; Radius, Hardness: Single; AddMode: Boolean);
(* boundary segments at threshold 128, merged into long horizontal/vertical runs,
   in doc pixel-corner coordinates, for marching ants *)
procedure MaskEdges(Mask: TMask; out Segs: TIntSegArray);
procedure MaskFromAlpha(Mask: TMask; Obj: TImgObject; Op: TMaskOp);
(* "Create object from mask": copies (or cuts when Cut) the selected pixels of
   Doc.Active into a new object, cropped to mask bounds and positioned at those
   bounds, with alpha multiplied by mask. Inserts above active via Doc.AddObject,
   clears the mask. Returns nil if nothing selected. *)
function CreateObjectFromMask(Doc: TImgDocument; Cut: Boolean): TImgObject;
procedure CropDocToMask(Doc: TImgDocument);

(* ---- extra public helpers ---- *)

(* Combines Shape into Mask with Op (sizes should match; the overlap is used) *)
procedure CombineMask(Mask, Shape: TMask; Op: TMaskOp);
(* Number of mask pixels with value >= Threshold *)
function MaskArea(Mask: TMask; Threshold: Byte = 128): Integer;
(* Sum of all mask values / 255, i.e. the soft area *)
function MaskCoverage(Mask: TMask): Double;
procedure MaskInvert(Mask: TMask);

implementation

type
  TByteArr = array[0..MaxInt div 2] of Byte;
  PByteArr = ^TByteArr;
  TSingleArr = array of Single;
  TDoubleArr = array of Double;
  TIntArr = array of Integer;

const
  BigDist = 1E20;

(* ---------------------------------------------------------------------- *)

function MaskBytes(M: TMask): PByteArr;
begin
  if (M.Width = 0) or (M.Height = 0) then Result := nil
  else Result := PByteArr(M.RowPtr(0));
end;

procedure CombineMask(Mask, Shape: TMask; Op: TMaskOp);
var
  X, Y, W, H, O, N: Integer;
  D, S: PByteArr;
begin
  W := Min(Mask.Width, Shape.Width);
  H := Min(Mask.Height, Shape.Height);
  if (W = 0) or (H = 0) then Exit;
  if Op = moReplace then
  begin
    if (Mask.Width <> Shape.Width) or (Mask.Height <> Shape.Height) then Mask.Clear;
  end;
  for Y := 0 to H - 1 do
  begin
    D := PByteArr(Mask.RowPtr(Y));
    S := PByteArr(Shape.RowPtr(Y));
    for X := 0 to W - 1 do
    begin
      O := D^[X]; N := S^[X];
      case Op of
        moReplace: D^[X] := N;
        moAdd: if N > O then D^[X] := N;
        moSubtract: if 255 - N < O then D^[X] := 255 - N;
        moIntersect: if N < O then D^[X] := N;
      end;
    end;
  end;
end;

function MaskArea(Mask: TMask; Threshold: Byte): Integer;
var
  I: Integer;
  D: PByteArr;
begin
  Result := 0;
  D := MaskBytes(Mask);
  if D = nil then Exit;
  for I := 0 to Mask.Width * Mask.Height - 1 do
    if D^[I] >= Threshold then Inc(Result);
end;

function MaskCoverage(Mask: TMask): Double;
var
  I: Integer;
  D: PByteArr;
  S: Int64;
begin
  Result := 0;
  D := MaskBytes(Mask);
  if D = nil then Exit;
  S := 0;
  for I := 0 to Mask.Width * Mask.Height - 1 do Inc(S, D^[I]);
  Result := S / 255;
end;

procedure MaskInvert(Mask: TMask);
begin
  Mask.Invert;
end;

function NewShape(Mask: TMask): TMask;
begin
  Result := TMask.Create(Mask.Width, Mask.Height);
end;

procedure FinishShape(Mask, Shape: TMask; Op: TMaskOp; Feather: Integer);
begin
  try
    if (Feather > 0) and (Shape.Width > 0) and (Shape.Height > 0) then
      BlurBytePlane(Shape.RowPtr(0), Shape.Width, Shape.Height, Feather / 2);
    CombineMask(Mask, Shape, Op);
  finally
    Shape.Free;
  end;
end;

function NormRect(const R: TIntRect): TIntRect;
begin
  Result.Left := Min(R.Left, R.Right);
  Result.Right := Max(R.Left, R.Right);
  Result.Top := Min(R.Top, R.Bottom);
  Result.Bottom := Max(R.Top, R.Bottom);
end;

(* ---------------------------------------------------------------------- *)

procedure MaskRect(Mask: TMask; const R: TIntRect; Op: TMaskOp; Feather: Integer);
var
  Shape: TMask;
  CR: TIntRect;
  Y: Integer;
begin
  Shape := NewShape(Mask);
  CR := IntersectIntRect(NormRect(R), IntRect(0, 0, Mask.Width, Mask.Height));
  if not RectIsEmpty(CR) then
    for Y := CR.Top to CR.Bottom - 1 do
      FillChar(PByteArr(Shape.RowPtr(Y))^[CR.Left], RectWidth(CR), 255);
  FinishShape(Mask, Shape, Op, Feather);
end;

procedure MaskEllipse(Mask: TMask; const R: TIntRect; Op: TMaskOp; Feather: Integer);
var
  Shape: TMask;
  NR: TIntRect;
  X, Y, X0, X1, Y0, Y1: Integer;
  CX, CY, RX, RY, PX, PY, F, GX, GY, G, D, Cov: Single;
  Row: PByteArr;
begin
  Shape := NewShape(Mask);
  NR := NormRect(R);
  CX := (NR.Left + NR.Right) / 2; CY := (NR.Top + NR.Bottom) / 2;
  RX := (NR.Right - NR.Left) / 2; RY := (NR.Bottom - NR.Top) / 2;
  if (RX >= 0.5) and (RY >= 0.5) and (Mask.Width > 0) and (Mask.Height > 0) then
  begin
    X0 := Max(0, NR.Left - 1); X1 := Min(Mask.Width - 1, NR.Right);
    Y0 := Max(0, NR.Top - 1); Y1 := Min(Mask.Height - 1, NR.Bottom);
    for Y := Y0 to Y1 do
    begin
      Row := PByteArr(Shape.RowPtr(Y));
      PY := Y + 0.5 - CY;
      for X := X0 to X1 do
      begin
        PX := X + 0.5 - CX;
        F := Sqr(PX / RX) + Sqr(PY / RY);
        GX := 2 * PX / (RX * RX); GY := 2 * PY / (RY * RY);
        G := Sqrt(GX * GX + GY * GY);
        (* first-order signed distance to the ellipse outline *)
        if G < 1E-9 then
        begin
          if F < 1 then Cov := 1 else Cov := 0;
        end
        else
        begin
          D := (F - 1) / G;
          Cov := 0.5 - D;
          if Cov < 0 then Cov := 0;
          if Cov > 1 then Cov := 1;
        end;
        Row^[X] := Round(Cov * 255);
      end;
    end;
  end;
  FinishShape(Mask, Shape, Op, Feather);
end;

procedure AddSpan(var Acc: TSingleArr; W: Integer; XA, XB, Wt: Single);
var
  IA, IB, I: Integer;
begin
  if XA < 0 then XA := 0;
  if XB > W then XB := W;
  if XB <= XA then Exit;
  IA := Trunc(XA);
  IB := Trunc(XB);
  if IA = IB then
  begin
    Acc[IA] := Acc[IA] + (XB - XA) * Wt;
    Exit;
  end;
  Acc[IA] := Acc[IA] + (IA + 1 - XA) * Wt;
  for I := IA + 1 to IB - 1 do Acc[I] := Acc[I] + Wt;
  if IB < W then Acc[IB] := Acc[IB] + (XB - IB) * Wt;
end;

procedure MaskPolygon(Mask: TMask; const Pts: TFPointArray; Op: TMaskOp; Feather: Integer);
const
  SubN = 4;
var
  Shape: TMask;
  W, H, N, I, J, K, Y, Y0, Y1, NX: Integer;
  MinY, MaxY, SY, AX, AY, BX, BY, T: Single;
  Acc: TSingleArr;
  Xs: TSingleArr;
  Row: PByteArr;
begin
  Shape := NewShape(Mask);
  W := Mask.Width; H := Mask.Height;
  N := Length(Pts);
  if (N >= 3) and (W > 0) and (H > 0) then
  begin
    MinY := Pts[0].Y; MaxY := Pts[0].Y;
    for I := 1 to N - 1 do
    begin
      if Pts[I].Y < MinY then MinY := Pts[I].Y;
      if Pts[I].Y > MaxY then MaxY := Pts[I].Y;
    end;
    Y0 := Max(0, Floor(MinY));
    Y1 := Min(H - 1, Ceil(MaxY));
    SetLength(Acc, W);
    SetLength(Xs, N + 1);
    for Y := Y0 to Y1 do
    begin
      for I := 0 to W - 1 do Acc[I] := 0;
      for K := 0 to SubN - 1 do
      begin
        SY := Y + (K + 0.5) / SubN;
        NX := 0;
        for I := 0 to N - 1 do
        begin
          J := I + 1;
          if J = N then J := 0;
          AX := Pts[I].X; AY := Pts[I].Y;
          BX := Pts[J].X; BY := Pts[J].Y;
          if ((AY <= SY) and (SY < BY)) or ((BY <= SY) and (SY < AY)) then
          begin
            T := (SY - AY) / (BY - AY);
            Xs[NX] := AX + (BX - AX) * T;
            Inc(NX);
          end;
        end;
        (* insertion sort, the count is small *)
        for I := 1 to NX - 1 do
        begin
          T := Xs[I];
          J := I - 1;
          while (J >= 0) and (Xs[J] > T) do
          begin
            Xs[J + 1] := Xs[J];
            Dec(J);
          end;
          Xs[J + 1] := T;
        end;
        I := 0;
        while I + 1 < NX do
        begin
          AddSpan(Acc, W, Xs[I], Xs[I + 1], 1 / SubN);
          Inc(I, 2);
        end;
      end;
      Row := PByteArr(Shape.RowPtr(Y));
      for I := 0 to W - 1 do
        Row^[I] := ClampF255(Acc[I] * 255);
    end;
  end;
  FinishShape(Mask, Shape, Op, Feather);
end;

(* ---------------------------------------------------------------------- *)

function PixDist(const A, B: TPixel): Integer; inline;
begin
  Result := Max(Max(Abs(A.R - B.R), Abs(A.G - B.G)), Max(Abs(A.B - B.B), Abs(A.A - B.A)));
end;

procedure MaskMagicWand(Mask: TMask; Source: TRaster; X, Y: Integer; Tolerance: Integer;
  Contiguous: Boolean; Op: TMaskOp);
var
  Shape: TMask;
  W, H, I, J, XL, XR, SX, SY, Top, NY, Dir: Integer;
  Seed: TPixel;
  Match: array of Boolean;
  Stack: TIntArr;
  Row: PPixelArray;
  SRow: PByteArr;
  InRun: Boolean;

  procedure Push(PX, PY: Integer);
  begin
    if Top + 2 > Length(Stack) then SetLength(Stack, Length(Stack) * 2 + 64);
    Stack[Top] := PX;
    Stack[Top + 1] := PY;
    Inc(Top, 2);
  end;

begin
  Shape := NewShape(Mask);
  W := Min(Mask.Width, Source.Width);
  H := Min(Mask.Height, Source.Height);
  if (X >= 0) and (Y >= 0) and (X < W) and (Y < H) then
  begin
    Seed := Source.Scanline(Y)^[X];
    SetLength(Match, W * H);
    for J := 0 to H - 1 do
    begin
      Row := Source.Scanline(J);
      for I := 0 to W - 1 do
        Match[J * W + I] := PixDist(Row^[I], Seed) <= Tolerance;
    end;
    if not Contiguous then
    begin
      for J := 0 to H - 1 do
      begin
        SRow := PByteArr(Shape.RowPtr(J));
        for I := 0 to W - 1 do
          if Match[J * W + I] then SRow^[I] := 255;
      end;
    end
    else
    begin
      Stack := nil;
      Top := 0;
      Push(X, Y);
      while Top > 0 do
      begin
        Dec(Top, 2);
        SX := Stack[Top]; SY := Stack[Top + 1];
        SRow := PByteArr(Shape.RowPtr(SY));
        if SRow^[SX] <> 0 then Continue;
        XL := SX;
        while (XL > 0) and Match[SY * W + XL - 1] and (SRow^[XL - 1] = 0) do Dec(XL);
        XR := SX;
        while (XR < W - 1) and Match[SY * W + XR + 1] and (SRow^[XR + 1] = 0) do Inc(XR);
        for I := XL to XR do SRow^[I] := 255;
        for Dir := 0 to 1 do
        begin
          if Dir = 0 then NY := SY - 1 else NY := SY + 1;
          if (NY < 0) or (NY >= H) then Continue;
          SRow := PByteArr(Shape.RowPtr(NY));
          InRun := False;
          for I := XL to XR do
          begin
            if Match[NY * W + I] and (SRow^[I] = 0) then
            begin
              if not InRun then
              begin
                Push(I, NY);
                InRun := True;
              end;
            end
            else
              InRun := False;
          end;
        end;
      end;
    end;
  end;
  FinishShape(Mask, Shape, Op, 0);
end;

procedure MaskColorRange(Mask: TMask; Source: TRaster; const Color: TPixel; Tolerance: Integer;
  Op: TMaskOp);
var
  Shape: TMask;
  W, H, X, Y, D, Soft: Integer;
  Row: PPixelArray;
  SRow: PByteArr;
begin
  Shape := NewShape(Mask);
  W := Min(Mask.Width, Source.Width);
  H := Min(Mask.Height, Source.Height);
  Tolerance := Max(0, Tolerance);
  Soft := Max(8, Tolerance div 2);
  for Y := 0 to H - 1 do
  begin
    Row := Source.Scanline(Y);
    SRow := PByteArr(Shape.RowPtr(Y));
    for X := 0 to W - 1 do
    begin
      D := PixDist(Row^[X], Color);
      if D <= Tolerance then SRow^[X] := 255
      else if D < Tolerance + Soft then SRow^[X] := (255 * (Tolerance + Soft - D)) div Soft
      else SRow^[X] := 0;
    end;
  end;
  FinishShape(Mask, Shape, Op, 0);
end;

procedure MaskFeather(Mask: TMask; Radius: Integer);
begin
  if (Radius <= 0) or (Mask.Width = 0) or (Mask.Height = 0) then Exit;
  BlurBytePlane(Mask.RowPtr(0), Mask.Width, Mask.Height, Radius / 2);
end;

(* ---------------------------------------------------------------------- *)
(* Exact Euclidean distance transform (Felzenszwalb & Huttenlocher)        *)

procedure DT1D(const F: TDoubleArr; N: Integer; var D: TDoubleArr; var V: TIntArr; var Z: TDoubleArr);
var
  K, Q: Integer;
  S: Double;
begin
  K := 0;
  V[0] := 0;
  Z[0] := -BigDist;
  Z[1] := BigDist;
  for Q := 1 to N - 1 do
  begin
    S := ((F[Q] + Q * Q) - (F[V[K]] + V[K] * V[K])) / (2 * Q - 2 * V[K]);
    while (K > 0) and (S <= Z[K]) do
    begin
      Dec(K);
      S := ((F[Q] + Q * Q) - (F[V[K]] + V[K] * V[K])) / (2 * Q - 2 * V[K]);
    end;
    Inc(K);
    V[K] := Q;
    Z[K] := S;
    Z[K + 1] := BigDist;
  end;
  K := 0;
  for Q := 0 to N - 1 do
  begin
    while Z[K + 1] < Q do Inc(K);
    D[Q] := Sqr(Q - V[K]) + F[V[K]];
  end;
end;

(* Distance from each pixel centre to the nearest pixel of the set
   (Inside = value >= 128 when WantInside, value < 128 otherwise).
   Pixels in the set get 0. If the set is empty, every value is huge. *)
function DistanceToSet(Mask: TMask; WantInside: Boolean): TSingleArr;
var
  W, H, X, Y, N: Integer;
  F, D, Z: TDoubleArr;
  V: TIntArr;
  Src: PByteArr;
  InSet: Boolean;
begin
  Result := nil;
  W := Mask.Width; H := Mask.Height;
  SetLength(Result, W * H);
  if (W = 0) or (H = 0) then Exit;
  Src := MaskBytes(Mask);
  N := Max(W, H);
  SetLength(F, N); SetLength(D, N); SetLength(Z, N + 1); SetLength(V, N);
  (* columns *)
  for X := 0 to W - 1 do
  begin
    for Y := 0 to H - 1 do
    begin
      InSet := Src^[Y * W + X] >= 128;
      if InSet = WantInside then F[Y] := 0 else F[Y] := BigDist;
    end;
    DT1D(F, H, D, V, Z);
    for Y := 0 to H - 1 do Result[Y * W + X] := D[Y];
  end;
  (* rows *)
  for Y := 0 to H - 1 do
  begin
    for X := 0 to W - 1 do F[X] := Result[Y * W + X];
    DT1D(F, W, D, V, Z);
    for X := 0 to W - 1 do
      if D[X] >= BigDist * 0.5 then Result[Y * W + X] := BigDist
      else Result[Y * W + X] := Sqrt(D[X]);
  end;
end;

procedure MaskGrow(Mask: TMask; Pixels: Integer);
var
  Dist: TSingleArr;
  I, V: Integer;
  D: PByteArr;
begin
  if (Pixels <= 0) or (Mask.Width = 0) or (Mask.Height = 0) then Exit;
  Dist := DistanceToSet(Mask, True);
  D := MaskBytes(Mask);
  for I := 0 to Mask.Width * Mask.Height - 1 do
    if (Dist[I] > 0) and (Dist[I] < Pixels + 1) then
    begin
      V := ClampF255((Pixels + 1 - Dist[I]) * 255);
      if V > D^[I] then D^[I] := V;
    end;
end;

procedure MaskShrink(Mask: TMask; Pixels: Integer);
var
  Dist: TSingleArr;
  I, V: Integer;
  D: PByteArr;
begin
  if (Pixels <= 0) or (Mask.Width = 0) or (Mask.Height = 0) then Exit;
  (* distance of selected pixels to the nearest unselected pixel; the
     document edge does not count as unselected *)
  Dist := DistanceToSet(Mask, False);
  D := MaskBytes(Mask);
  for I := 0 to Mask.Width * Mask.Height - 1 do
  begin
    if Dist[I] >= BigDist * 0.5 then Continue;
    V := ClampF255((Dist[I] - Pixels) * 255);
    if V < D^[I] then D^[I] := V;
  end;
end;

procedure MaskBorder(Mask: TMask; Width: Integer);
var
  G, S: TMask;
  I, V: Integer;
  D, GD, SD: PByteArr;
begin
  if (Width <= 0) or (Mask.Width = 0) or (Mask.Height = 0) then Exit;
  G := Mask.Clone;
  S := Mask.Clone;
  try
    MaskGrow(G, (Width + 1) div 2);
    MaskShrink(S, Width div 2);
    D := MaskBytes(Mask); GD := MaskBytes(G); SD := MaskBytes(S);
    for I := 0 to Mask.Width * Mask.Height - 1 do
    begin
      V := Min(GD^[I], 255 - SD^[I]);
      D^[I] := V;
    end;
  finally
    G.Free;
    S.Free;
  end;
end;

procedure MaskSmooth(Mask: TMask; Radius: Integer);
var
  I: Integer;
  D: PByteArr;
begin
  if (Mask.Width = 0) or (Mask.Height = 0) then Exit;
  if Radius > 0 then
    BlurBytePlane(Mask.RowPtr(0), Mask.Width, Mask.Height, Radius);
  D := MaskBytes(Mask);
  for I := 0 to Mask.Width * Mask.Height - 1 do
    if D^[I] >= 128 then D^[I] := 255 else D^[I] := 0;
end;

procedure MaskPaint(Mask: TMask; X1, Y1, X2, Y2: Single; Radius, Hardness: Single; AddMode: Boolean);
var
  X, Y, XA, XB, YA, YB, V: Integer;
  DX, DY, L2, T, PX, PY, QX, QY, D, Inner, Cov: Single;
  Row: PByteArr;
begin
  if (Mask.Width = 0) or (Mask.Height = 0) or (Radius <= 0) then Exit;
  Hardness := Max(0, Min(1, Hardness));
  Inner := Radius * Hardness;
  XA := Max(0, Floor(Min(X1, X2) - Radius - 1));
  XB := Min(Mask.Width - 1, Ceil(Max(X1, X2) + Radius + 1));
  YA := Max(0, Floor(Min(Y1, Y2) - Radius - 1));
  YB := Min(Mask.Height - 1, Ceil(Max(Y1, Y2) + Radius + 1));
  DX := X2 - X1; DY := Y2 - Y1;
  L2 := DX * DX + DY * DY;
  for Y := YA to YB do
  begin
    Row := PByteArr(Mask.RowPtr(Y));
    PY := Y + 0.5;
    for X := XA to XB do
    begin
      PX := X + 0.5;
      if L2 < 1E-12 then T := 0
      else
      begin
        T := ((PX - X1) * DX + (PY - Y1) * DY) / L2;
        if T < 0 then T := 0;
        if T > 1 then T := 1;
      end;
      QX := X1 + DX * T; QY := Y1 + DY * T;
      D := Sqrt(Sqr(PX - QX) + Sqr(PY - QY));
      if Radius - Inner < 1 then
        Cov := Radius + 0.5 - D            (* hard brush: 1 pixel antialiasing *)
      else if D <= Inner then
        Cov := 1
      else
      begin
        Cov := 1 - (D - Inner) / (Radius - Inner);
        if Cov > 0 then Cov := Cov * Cov * (3 - 2 * Cov);
      end;
      if Cov <= 0 then Continue;
      if Cov > 1 then Cov := 1;
      V := Round(Cov * 255);
      if AddMode then
      begin
        if V > Row^[X] then Row^[X] := V;
      end
      else if 255 - V < Row^[X] then Row^[X] := 255 - V;
    end;
  end;
end;

procedure MaskEdges(Mask: TMask; out Segs: TIntSegArray);
var
  W, H, PW, X, Y, Count, RunStart: Integer;
  B: array of Boolean;
  Src: PByteArr;
  E: Boolean;

  procedure AddSeg(AX1, AY1, AX2, AY2: Integer);
  begin
    if Count >= Length(Segs) then SetLength(Segs, Length(Segs) * 2 + 64);
    Segs[Count].X1 := AX1; Segs[Count].Y1 := AY1;
    Segs[Count].X2 := AX2; Segs[Count].Y2 := AY2;
    Inc(Count);
  end;

begin
  Segs := nil;
  Count := 0;
  W := Mask.Width; H := Mask.Height;
  if (W = 0) or (H = 0) then Exit;
  (* thresholded copy with a one pixel false border *)
  PW := W + 2;
  SetLength(B, PW * (H + 2));
  Src := MaskBytes(Mask);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      B[(Y + 1) * PW + X + 1] := Src^[Y * W + X] >= 128;
  (* horizontal boundaries at y = 0..H *)
  for Y := 0 to H do
  begin
    RunStart := -1;
    for X := 0 to W do
    begin
      if X < W then E := B[Y * PW + X + 1] <> B[(Y + 1) * PW + X + 1] else E := False;
      if E and (RunStart < 0) then RunStart := X
      else if (not E) and (RunStart >= 0) then
      begin
        AddSeg(RunStart, Y, X, Y);
        RunStart := -1;
      end;
    end;
  end;
  (* vertical boundaries at x = 0..W *)
  for X := 0 to W do
  begin
    RunStart := -1;
    for Y := 0 to H do
    begin
      if Y < H then E := B[(Y + 1) * PW + X] <> B[(Y + 1) * PW + X + 1] else E := False;
      if E and (RunStart < 0) then RunStart := Y
      else if (not E) and (RunStart >= 0) then
      begin
        AddSeg(X, RunStart, X, Y);
        RunStart := -1;
      end;
    end;
  end;
  SetLength(Segs, Count);
end;

procedure MaskFromAlpha(Mask: TMask; Obj: TImgObject; Op: TMaskOp);
var
  Shape: TMask;
  X, Y, DX, DY: Integer;
  Row: PPixelArray;
  SRow: PByteArr;
begin
  Shape := NewShape(Mask);
  if (Obj <> nil) and (Obj.Raster <> nil) then
    for Y := 0 to Obj.Raster.Height - 1 do
    begin
      DY := Y + Obj.Top;
      if (DY < 0) or (DY >= Mask.Height) then Continue;
      Row := Obj.Raster.Scanline(Y);
      SRow := PByteArr(Shape.RowPtr(DY));
      for X := 0 to Obj.Raster.Width - 1 do
      begin
        DX := X + Obj.Left;
        if (DX >= 0) and (DX < Mask.Width) then SRow^[DX] := Row^[X].A;
      end;
    end;
  FinishShape(Mask, Shape, Op, 0);
end;

function CreateObjectFromMask(Doc: TImgDocument; Cut: Boolean): TImgObject;
var
  Act, Obj: TImgObject;
  B: TIntRect;
  X, Y, SX, SY, M: Integer;
  SRow, DRow: PPixelArray;
  MRow: PByteArr;
  DoCut: Boolean;
begin
  Result := nil;
  if Doc = nil then Exit;
  Act := Doc.Active;
  if Act = nil then Exit;
  if not Doc.HasSelection then Exit;
  B := IntersectIntRect(Doc.Mask.Bounds, Act.DocRect);
  B := IntersectIntRect(B, IntRect(0, 0, Doc.Mask.Width, Doc.Mask.Height));
  if RectIsEmpty(B) then Exit;
  DoCut := Cut and not Act.Locked;
  Obj := TImgObject.Create('Object ' + IntToStr(Doc.Count), RectWidth(B), RectHeight(B));
  Obj.Left := B.Left;
  Obj.Top := B.Top;
  for Y := B.Top to B.Bottom - 1 do
  begin
    SY := Y - Act.Top;
    SRow := Act.Raster.Scanline(SY);
    DRow := Obj.Raster.Scanline(Y - B.Top);
    MRow := PByteArr(Doc.Mask.RowPtr(Y));
    for X := B.Left to B.Right - 1 do
    begin
      SX := X - Act.Left;
      M := MRow^[X];
      if M = 0 then Continue;
      DRow^[X - B.Left] := SRow^[SX];
      DRow^[X - B.Left].A := (SRow^[SX].A * M + 127) div 255;
      if DoCut then
        SRow^[SX].A := (SRow^[SX].A * (255 - M) + 127) div 255;
    end;
  end;
  Doc.BeginUpdate;
  try
    Doc.AddObject(Obj);
    Doc.Mask.Clear;
  finally
    Doc.EndUpdate;
  end;
  Result := Obj;
end;

procedure CropDocToMask(Doc: TImgDocument);
var
  B: TIntRect;
begin
  if (Doc = nil) or not Doc.HasSelection then Exit;
  B := Doc.Mask.Bounds;
  if RectIsEmpty(B) then Exit;
  Doc.CropTo(B);
end;

end.
