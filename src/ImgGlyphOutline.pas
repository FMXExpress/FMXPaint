unit ImgGlyphOutline;

(*
  FMXPaint - TrueType glyph outlines drawn by glyph index, for live text
  (rtl14): the glyphs a font's GSUB substitutes (a capital caron, a
  dotless i, a ligature of a letter and its marks) have no character a
  platform text API could draw, so they are drawn here from the font's
  'glyf' outlines.

    - 'glyf' / 'loca' (short and long offsets, 'head'.indexToLocFormat),
      the glyph count from 'maxp';
    - simple glyphs (on- and off-curve points, the implied on-curve points
      between two off-curve ones, contours that start off the curve) and
      composite glyphs (components placed by x / y offsets, with a scale,
      x and y scales or a 2 x 2 matrix; nested up to 8 deep; components
      placed by matching points are placed at their origin);
    - quadratic curves flattened to 1/4 pixel, and an exact area-coverage
      scanline rasterizer (the signed area of every edge accumulated per
      cell, then summed along each row: the non-zero rule for outlines
      whose contours do not overlap with opposite windings), no hinting.

  Fonts with CFF outlines ('CFF ', 'CFF2') are not drawn (Loaded False).

  The formats follow the OpenType specification (Microsoft, "glyf - Glyph
  Data", "loca - Index to Location").

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgOtKern;

type
  TGoEdge = record
    X0, Y0, X1, Y1: Double;
  end;
  TGoEdgeArray = array of TGoEdge;

  (* line edges in pixels (y down) *)
  TGlyphPath = class
  public
    Edges: TGoEdgeArray;
    Count: Integer;
    (* ---- pdf14 ---- *)
    (* keep horizontal edges too, so the contours can be followed (the PDF
       renderer strokes and clips by glyph outlines) *)
    KeepFlat: Boolean;
    (* ---- end pdf14 ---- *)
    procedure Clear;
    procedure AddLine(X0, Y0, X1, Y1: Double);
    procedure AddQuad(X0, Y0, CX, CY, X1, Y1: Double);
    function Bounds(out L, T, R, B: Double): Boolean;
    (* raises Cov[x, y].A to the path's coverage (0..255) *)
    procedure Fill(Cov: TRaster);
  end;

  TGlyfOutlines = class
  private
    FGlyf, FLoca: TBytes;
    FLong: Boolean;
    FNum, FUpem: Integer;
    FOk: Boolean;
    procedure AddGlyphT(G: Integer; A, B, C, D, DX, DY: Double; X, Y, Scale: Double; Path: TGlyphPath; Depth: Integer);
  public
    (* the tables; False when the font has no TrueType outlines *)
    function Load(const Glyf, Loca, Head, Maxp: TBytes): Boolean;
    (* adds glyph G with its origin at (X, Y) (pixels, y down), Scale
       pixels per font unit *)
    procedure AddGlyph(G: Integer; X, Y, Scale: Double; Path: TGlyphPath);
    property Loaded: Boolean read FOk;
    property UnitsPerEm: Integer read FUpem;
    property GlyphCount: Integer read FNum;
  end;

implementation

{ TGlyphPath }

procedure TGlyphPath.Clear;
begin
  Count := 0;
end;

procedure TGlyphPath.AddLine(X0, Y0, X1, Y1: Double);
begin
  if (Y0 = Y1) and not KeepFlat then Exit; (* no area *)
  if Count >= Length(Edges) then SetLength(Edges, Max(64, 2 * Count));
  Edges[Count].X0 := X0;
  Edges[Count].Y0 := Y0;
  Edges[Count].X1 := X1;
  Edges[Count].Y1 := Y1;
  Inc(Count);
end;

procedure TGlyphPath.AddQuad(X0, Y0, CX, CY, X1, Y1: Double);
var
  N, K: Integer;
  Dev, T, PX, PY, QX, QY: Double;
begin
  (* the control point's distance from the chord's middle bounds the
     curve's deviation (half of it); segments of 1/4 pixel deviation *)
  Dev := Hypot(X0 - 2 * CX + X1, Y0 - 2 * CY + Y1) / 4;
  N := Max(1, Min(64, Ceil(Sqrt(Dev / 0.25))));
  PX := X0;
  PY := Y0;
  for K := 1 to N do
  begin
    T := K / N;
    QX := (1 - T) * (1 - T) * X0 + 2 * (1 - T) * T * CX + T * T * X1;
    QY := (1 - T) * (1 - T) * Y0 + 2 * (1 - T) * T * CY + T * T * Y1;
    AddLine(PX, PY, QX, QY);
    PX := QX;
    PY := QY;
  end;
end;

function TGlyphPath.Bounds(out L, T, R, B: Double): Boolean;
var
  I: Integer;
begin
  Result := Count > 0;
  L := 0;
  T := 0;
  R := 0;
  B := 0;
  for I := 0 to Count - 1 do
  begin
    if I = 0 then
    begin
      L := Min(Edges[I].X0, Edges[I].X1);
      R := Max(Edges[I].X0, Edges[I].X1);
      T := Min(Edges[I].Y0, Edges[I].Y1);
      B := Max(Edges[I].Y0, Edges[I].Y1);
    end
    else
    begin
      L := Min(L, Min(Edges[I].X0, Edges[I].X1));
      R := Max(R, Max(Edges[I].X0, Edges[I].X1));
      T := Min(T, Min(Edges[I].Y0, Edges[I].Y1));
      B := Max(B, Max(Edges[I].Y0, Edges[I].Y1));
    end;
  end;
end;

type
  TGoAcc = array of Double;

procedure TGlyphPath.Fill(Cov: TRaster);
var
  L, T, R, B: Double;
  W, H, OX, OY, I, Y, X, C, Row: Integer;
  Acc: TGoAcc;
  X0, Y0, X1, Y1, Dir, YA, YB, XA, XB, XL, XR, Tot, XC, NX, D, M, S, V: Double;
  P: PPixel;
  A: Integer;

  procedure Put(Col: Integer; Val: Double);
  begin
    if Col < 0 then Col := 0;
    if Col > W then Col := W;
    Acc[Row * (W + 2) + Col] := Acc[Row * (W + 2) + Col] + Val;
  end;

begin
  if (Count = 0) or not Bounds(L, T, R, B) then Exit;
  OX := Floor(L) - 1;
  OY := Floor(T) - 1;
  if OX < 0 then OX := 0;
  if OY < 0 then OY := 0;
  W := Min(Cov.Width, Ceil(R) + 1) - OX;
  H := Min(Cov.Height, Ceil(B) + 1) - OY;
  if (W <= 0) or (H <= 0) then Exit;
  SetLength(Acc, (W + 2) * H);
  for I := 0 to High(Acc) do Acc[I] := 0;
  for I := 0 to Count - 1 do
  begin
    X0 := Edges[I].X0 - OX;
    Y0 := Edges[I].Y0 - OY;
    X1 := Edges[I].X1 - OX;
    Y1 := Edges[I].Y1 - OY;
    Dir := 1;
    if Y0 > Y1 then
    begin
      Dir := -1;
      D := X0; X0 := X1; X1 := D;
      D := Y0; Y0 := Y1; Y1 := D;
    end;
    if (Y1 <= 0) or (Y0 >= H) then Continue;
    for Row := Max(0, Floor(Y0)) to Min(H - 1, Ceil(Y1) - 1) do
    begin
      YA := Max(Row, Y0);
      YB := Min(Row + 1, Y1);
      if YB <= YA then Continue;
      XA := X0 + (X1 - X0) * (YA - Y0) / (Y1 - Y0);
      XB := X0 + (X1 - X0) * (YB - Y0) / (Y1 - Y0);
      D := (YB - YA) * Dir;
      XL := Min(XA, XB);
      XR := Max(XA, XB);
      XL := Max(0, Min(W, XL));
      XR := Max(0, Min(W, XR));
      C := Floor(XL);
      if (Floor(XR) = C) or (XR - XL < 1e-9) then
      begin
        M := (XL + XR) / 2 - C;
        Put(C, D * (1 - M));
        Put(C + 1, D * M);
      end
      else
      begin
        Tot := XR - XL;
        XC := XL;
        while XC < XR - 1e-12 do
        begin
          NX := Min(C + 1, XR);
          S := D * (NX - XC) / Tot;
          M := (XC + NX) / 2 - C;
          Put(C, S * (1 - M));
          Put(C + 1, S * M);
          XC := NX;
          Inc(C);
        end;
      end;
    end;
  end;
  for Y := 0 to H - 1 do
  begin
    S := 0;
    for X := 0 to W - 1 do
    begin
      S := S + Acc[Y * (W + 2) + X];
      V := Abs(S);
      if V < 1 / 512 then Continue;
      if V > 1 then V := 1;
      A := Round(V * 255);
      P := Cov.PixelPtr(OX + X, OY + Y);
      if A > P^.A then P^.A := A;
    end;
  end;
end;

{ TGlyfOutlines }

function TGlyfOutlines.Load(const Glyf, Loca, Head, Maxp: TBytes): Boolean;
begin
  FGlyf := Glyf;
  FLoca := Loca;
  FUpem := OtU16(Head, 18);
  if (FUpem < 16) or (FUpem > 16384) then FUpem := 1000;
  FLong := OtS16(Head, 50) = 1;
  FNum := OtU16(Maxp, 4);
  if FLong then FNum := Min(FNum, Length(FLoca) div 4 - 1)
  else FNum := Min(FNum, Length(FLoca) div 2 - 1);
  FOk := (Length(FGlyf) > 0) and (FNum > 0) and (Length(Head) >= 54);
  Result := FOk;
end;

procedure TGlyfOutlines.AddGlyph(G: Integer; X, Y, Scale: Double; Path: TGlyphPath);
begin
  if not FOk then Exit;
  AddGlyphT(G, 1, 0, 0, 1, 0, 0, X, Y, Scale, Path, 0);
end;

type
  TGoPt = record
    X, Y: Double;
    On: Boolean;
  end;
  TGoPtArray = array of TGoPt;

(* glyph G transformed by (A B; C D) (x' = A x + C y + DX, y' = B x + D y
   + DY, font units) *)
procedure TGlyfOutlines.AddGlyphT(G: Integer; A, B, C, D, DX, DY: Double; X, Y, Scale: Double;
  Path: TGlyphPath; Depth: Integer);
var
  Ofs, Ofs2, NC, P, NPts, IL, K, Fl, Rep, J, St, En, N, Flags, CG: Integer;
  EndPts: array of Integer;
  FlagA: array of Byte;
  Pts: TGoPtArray;
  V: Integer;
  CA, CB, CC, CD, CDX, CDY, SX, SY: Double;
  CX, CY, MX, MY: Double;
  J0: Integer;
  HavePrevOff: Boolean;

  procedure PtPx(const Pt: TGoPt; out PX, PY: Double);
  var
    TX, TY: Double;
  begin
    TX := A * Pt.X + C * Pt.Y + DX;
    TY := B * Pt.X + D * Pt.Y + DY;
    PX := X + TX * Scale;
    PY := Y - TY * Scale;
  end;

  function F2Dot14(Q: Integer): Double;
  begin
    Result := OtS16(FGlyf, Q) / 16384;
  end;

var
  PX, PY, SPX, SPY, LX, LY: Double;
  Pt: TGoPt;
begin
  if (G < 0) or (G >= FNum) or (Depth > 8) then Exit;
  if FLong then
  begin
    Ofs := Integer(OtU32(FLoca, 4 * G));
    Ofs2 := Integer(OtU32(FLoca, 4 * G + 4));
  end
  else
  begin
    Ofs := 2 * OtU16(FLoca, 2 * G);
    Ofs2 := 2 * OtU16(FLoca, 2 * G + 2);
  end;
  if (Ofs2 <= Ofs) or (Ofs + 10 > Length(FGlyf)) then Exit; (* empty *)
  NC := OtS16(FGlyf, Ofs);
  P := Ofs + 10;
  if NC >= 0 then
  begin
    SetLength(EndPts, NC);
    for K := 0 to NC - 1 do EndPts[K] := OtU16(FGlyf, P + 2 * K);
    if NC = 0 then Exit;
    NPts := EndPts[NC - 1] + 1;
    if (NPts <= 0) or (NPts > 65535) then Exit;
    P := P + 2 * NC;
    IL := OtU16(FGlyf, P);
    P := P + 2 + IL;
    SetLength(FlagA, NPts);
    K := 0;
    while K < NPts do
    begin
      if P >= Length(FGlyf) then Exit;
      Fl := FGlyf[P];
      Inc(P);
      FlagA[K] := Fl;
      Inc(K);
      if (Fl and 8) <> 0 then
      begin
        Rep := FGlyf[P];
        Inc(P);
        while (Rep > 0) and (K < NPts) do
        begin
          FlagA[K] := Fl;
          Inc(K);
          Dec(Rep);
        end;
      end;
    end;
    SetLength(Pts, NPts);
    V := 0;
    for K := 0 to NPts - 1 do
    begin
      Fl := FlagA[K];
      if (Fl and 2) <> 0 then
      begin
        if (Fl and $10) <> 0 then V := V + FGlyf[P] else V := V - FGlyf[P];
        Inc(P);
      end
      else if (Fl and $10) = 0 then
      begin
        V := V + OtS16(FGlyf, P);
        Inc(P, 2);
      end;
      Pts[K].X := V;
      Pts[K].On := (Fl and 1) <> 0;
    end;
    V := 0;
    for K := 0 to NPts - 1 do
    begin
      Fl := FlagA[K];
      if (Fl and 4) <> 0 then
      begin
        if (Fl and $20) <> 0 then V := V + FGlyf[P] else V := V - FGlyf[P];
        Inc(P);
      end
      else if (Fl and $20) = 0 then
      begin
        V := V + OtS16(FGlyf, P);
        Inc(P, 2);
      end;
      Pts[K].Y := V;
    end;
    (* the contours *)
    St := 0;
    for J := 0 to NC - 1 do
    begin
      En := EndPts[J];
      if (En < St) or (En >= NPts) then Break;
      N := En - St + 1;
      if N >= 2 then
      begin
        (* the start: an on-curve point (the walk ends on it), or the middle
           of the first two off-curve ones *)
        K := 0;
        while (K < N) and not Pts[St + K].On do Inc(K);
        HavePrevOff := False;
        CX := 0;
        CY := 0;
        if K < N then
        begin
          PtPx(Pts[St + K], SPX, SPY);
          J0 := 1;
        end
        else
        begin
          Pt.X := (Pts[St].X + Pts[St + 1].X) / 2;
          Pt.Y := (Pts[St].Y + Pts[St + 1].Y) / 2;
          Pt.On := True;
          PtPx(Pt, SPX, SPY);
          PtPx(Pts[St + 1], CX, CY);
          HavePrevOff := True;
          K := 0;
          J0 := 2;
        end;
        LX := SPX;
        LY := SPY;
        for Rep := J0 to N do
        begin
          Pt := Pts[St + (K + Rep) mod N];
          PtPx(Pt, PX, PY);
          if Pt.On then
          begin
            if HavePrevOff then Path.AddQuad(LX, LY, CX, CY, PX, PY)
            else Path.AddLine(LX, LY, PX, PY);
            LX := PX;
            LY := PY;
            HavePrevOff := False;
          end
          else
          begin
            if HavePrevOff then
            begin
              MX := (CX + PX) / 2;
              MY := (CY + PY) / 2;
              Path.AddQuad(LX, LY, CX, CY, MX, MY);
              LX := MX;
              LY := MY;
            end;
            CX := PX;
            CY := PY;
            HavePrevOff := True;
          end;
        end;
        if HavePrevOff then Path.AddQuad(LX, LY, CX, CY, SPX, SPY)
        else if (LX <> SPX) or (LY <> SPY) then Path.AddLine(LX, LY, SPX, SPY);
      end;
      St := En + 1;
    end;
  end
  else
  begin
    (* a composite *)
    repeat
      if P + 4 > Length(FGlyf) then Exit;
      Flags := OtU16(FGlyf, P);
      CG := OtU16(FGlyf, P + 2);
      Inc(P, 4);
      if (Flags and 1) <> 0 then
      begin
        CDX := OtS16(FGlyf, P);
        CDY := OtS16(FGlyf, P + 2);
        Inc(P, 4);
      end
      else
      begin
        CDX := ShortInt(FGlyf[P]);
        CDY := ShortInt(FGlyf[P + 1]);
        Inc(P, 2);
      end;
      if (Flags and 2) = 0 then
      begin
        (* placed by matching points: not supported, at the origin *)
        CDX := 0;
        CDY := 0;
      end;
      CA := 1;
      CB := 0;
      CC := 0;
      CD := 1;
      if (Flags and 8) <> 0 then
      begin
        CA := F2Dot14(P);
        CD := CA;
        Inc(P, 2);
      end
      else if (Flags and $40) <> 0 then
      begin
        CA := F2Dot14(P);
        CD := F2Dot14(P + 2);
        Inc(P, 4);
      end
      else if (Flags and $80) <> 0 then
      begin
        CA := F2Dot14(P);
        CB := F2Dot14(P + 2);
        CC := F2Dot14(P + 4);
        CD := F2Dot14(P + 6);
        Inc(P, 8);
      end;
      (* the component's transform, then ours *)
      SX := A * CDX + C * CDY + DX;
      SY := B * CDX + D * CDY + DY;
      AddGlyphT(CG, A * CA + C * CB, B * CA + D * CB, A * CC + C * CD, B * CC + D * CD, SX, SY, X, Y, Scale,
        Path, Depth + 1);
    until (Flags and $20) = 0;
  end;
end;

end.
