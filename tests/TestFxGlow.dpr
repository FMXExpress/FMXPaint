program TestFxGlow;

(*
  FMXPaint - glows, inner shadows, satin and contours of layer effects
  (ImgFxGlow, fxglow workstream), on small synthetic planes:
  - the Softer inner glow is gain x what ImgFxEdge's triangle blur takes
    from the shape (checked against a direct 1-D convolution), its choke
    moves the profile by whole pixels, Center turns it over, Precise falls
    off linearly with the chamfer distance;
  - the inner shadow moves by whole pixels and brings in the blurred shape
    from past the plane (a padded plane), its contour;
  - satin: the blurred shape moved both ways, symmetric, inverted, through
    the contour;
  - gradient glows: the position t = 1 - strength, the gradient's colour and
    opacity there, the fade of the outer end, jitter bounded and repeatable;
  - the whole render: a gradient outer glow and inner glows in the
    compositor, the same at 8 and 16 bits.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Math, ImgCore, ImgHiBit, ImgLayers, ImgLayersHi, ImgLayerFx, ImgFxEdge, ImgFxGlow;

var
  NPass, NFail: Integer;
  Linear: TFxContour;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(NPass)
  else
  begin
    Inc(NFail);
    WriteLn('FAIL ', Msg);
  end;
end;

procedure Near(A, B, Tol: Double; const Msg: string);
begin
  Check(Abs(A - B) <= Tol, Format('%s: %.5f, expected %.5f', [Msg, A, B]));
end;

(* a W x H plane with a hard rectangle [L, R) x [T, B) *)
procedure Rect(W, H, L, T, R, B: Integer; out A: TFxSingleArray);
var
  X, Y: Integer;
begin
  SetLength(A, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if (X >= L) and (X < R) and (Y >= T) and (Y < B) then A[Y * W + X] := 1
      else A[Y * W + X] := 0;
end;

(* the triangle of ImgFxEdge for an integer size N: [1..N..1] / N^2 *)
function TriWeight(N, K: Integer): Double;
begin
  if Abs(K) >= N then Result := 0
  else Result := (N - Abs(K)) / (N * N);
end;

procedure TestInnerGlow;
const
  W = 40;
  H = 40;
var
  A, C, C2: TFxSingleArray;
  X, K, Y: Integer;
  Out_, Exp: Double;
begin
  (* a band 30 wide in x, the whole height: away from the top and bottom,
     each row is the 1-D profile across the left edge at x = 5 *)
  Rect(W, H, 5, -10, 35, 50, A);
  FxGlowInner(A, W, H, 4, 0, 1, Linear, False, False, False, C);
  Y := 20;
  for X := 5 to 12 do
  begin
    Out_ := 0;
    for K := -4 to 4 do
      if (X + K < 5) or (X + K >= 35) then Out_ := Out_ + TriWeight(4, K);
    Near(C[Y * W + X], Out_, 1e-4, Format('inner glow profile x=%d', [X]));
  end;
  Near(C[Y * W + 20], 0, 1e-6, 'inner glow: nothing deep inside');
  (* range 50 %: twice, clamped *)
  FxGlowInner(A, W, H, 4, 0, 2, Linear, False, False, False, C2);
  for X := 5 to 12 do
    Near(C2[Y * W + X], Min(1, 2 * C[Y * W + X]), 1e-4, Format('inner glow gain x=%d', [X]));
  (* choke 50 % of 4: the profile moves in by 2 whole pixels and the blur
     is what is left (2) *)
  FxGlowInner(A, W, H, 4, 50, 1, Linear, False, False, False, C2);
  for X := 5 to 12 do
  begin
    Out_ := 0;
    for K := -2 to 2 do
      if (X + K < 7) or (X + K >= 33) then Out_ := Out_ + TriWeight(2, K);
    Near(C2[Y * W + X], Out_, 1e-4, Format('inner glow choke x=%d', [X]));
  end;
  (* Center: the rest *)
  FxGlowInner(A, W, H, 4, 0, 1, Linear, False, False, True, C2);
  for X := 5 to 12 do Near(C2[Y * W + X], 1 - C[Y * W + X], 1e-5, Format('inner glow centre x=%d', [X]));
  (* Precise: (1 - (d / (size + 1))) / 2, d the chamfer distance from the
     first pixel outside *)
  FxGlowInner(A, W, H, 9, 0, 1, Linear, False, True, False, C2);
  for X := 5 to 14 do
  begin
    Exp := Max(0, 1 - (X - 4) / 10) / 2;
    Near(C2[Y * W + X], Exp, 1e-4, Format('precise inner glow x=%d', [X]));
  end;
  (* a contour: applied to the strength *)
  FxGlowInner(A, W, H, 4, 0, 1, FxTextToContour('0,0 128,200 255,255'), False, False, False, C2);
  for X := 5 to 9 do
    Near(C2[Y * W + X], FxContourEval(FxTextToContour('0,0 128,200 255,255'), C[Y * W + X]), 1e-5,
      Format('inner glow contour x=%d', [X]));
end;

procedure TestInnerShadow;
const
  W = 30;
  H = 30;
var
  A, C, C2, Big, CB: TFxSingleArray;
  X, Y: Integer;
begin
  Rect(W, H, 5, 5, 25, 25, A);
  (* fractional offsets are rounded half away from 0 *)
  FxGlowInnerShadow(A, W, H, 3, 0, 2.4, -1.6, Linear, False, C);
  FxGlowInnerShadow(A, W, H, 3, 0, 2, -2, Linear, False, C2);
  for X := 0 to W * H - 1 do
    if Abs(C[X] - C2[X]) > 1e-6 then
    begin
      Check(False, 'inner shadow whole-pixel offset');
      Break;
    end;
  (* the shadow lies on the side the light comes from: offset (2, -2) moves
     the shape right and up, the left and bottom edges get it *)
  Check(C[15 * W + 5] > 0.85, 'inner shadow on the left edge');
  Check(C[15 * W + 24] < 0.05, 'no inner shadow on the right edge');
  Check(C[24 * W + 15] > 0.85, 'inner shadow on the bottom edge');
  (* a shape filling the plane: what comes in from past the plane is the
     blurred shape (a padded plane), the same as on a larger plane *)
  Rect(W, H, 0, 0, W, H, A);
  FxGlowInnerShadow(A, W, H, 4, 0, 0, 6, Linear, False, C);
  SetLength(Big, (W + 40) * (H + 40));
  for X := 0 to High(Big) do Big[X] := 0;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do Big[(Y + 20) * (W + 40) + X + 20] := 1;
  FxGlowInnerShadow(Big, W + 40, H + 40, 4, 0, 0, 6, Linear, False, CB);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if Abs(C[Y * W + X] - CB[(Y + 20) * (W + 40) + X + 20]) > 1e-5 then
      begin
        Check(False, Format('inner shadow padded plane at %d,%d', [X, Y]));
        Exit;
      end;
  Check(True, 'inner shadow padded plane');
end;

procedure TestSatin;
const
  W = 40;
  H = 30;
var
  A, C, CI, CC, B1, B2: TFxSingleArray;
  I: Integer;
  Ct: TFxContour;
begin
  Rect(W, H, 8, 6, 32, 24, A);
  FxGlowSatin(A, W, H, 5, 3.4, 0, Linear, False, False, C);
  FxGlowSatin(A, W, H, 5, 3.4, 0, Linear, False, True, CI);
  for I := 0 to W * H - 1 do
    if Abs(CI[I] - (1 - C[I])) > 1e-6 then
    begin
      Check(False, 'satin invert');
      Break;
    end;
  (* symmetric left to right (the shape is) *)
  Near(C[15 * W + 10], C[15 * W + 29], 1e-5, 'satin symmetric');
  (* the difference of the blurred shape moved 3 px both ways *)
  B1 := Copy(A, 0, Length(A));
  FxEdgeBlur(B1, W, H, 5);
  B2 := Copy(B1, 0, Length(B1));
  FxEdgeShift(B1, W, H, 3, 0);
  FxEdgeShift(B2, W, H, -3, 0);
  for I := 0 to W * H - 1 do
    if Abs(C[I] - Abs(B1[I] - B2[I])) > 1e-5 then
    begin
      Check(False, Format('satin difference at %d', [I]));
      Break;
    end;
  Check(True, 'satin difference');
  Ct := FxTextToContour('0,0 32,7 64,38 96,101 128,166 159,209 191,235 223,248 255,255');
  (* bevel13: the curve maps each moved matte, then the difference *)
  FxGlowSatin(A, W, H, 5, 3.4, 0, Ct, False, False, CC);
  for I := 0 to W * H - 1 do
    if Abs(CC[I] - Abs(FxContourEval(Ct, B1[I]) - FxContourEval(Ct, B2[I]))) > 1e-5 then
    begin
      Check(False, 'satin contour');
      Break;
    end;
  Check(True, 'satin contour');
end;

procedure TestGradientMap;
const
  W = 8;
  H = 1;
var
  G: TFxGradient;
  Cov, Raw, Col, Cov2, Col2: TFxSingleArray;
  I: Integer;
begin
  G := FxGradientDefault(MakePixel(255, 0, 0), MakePixel(0, 0, 255));
  SetLength(G.Alphas, 2);
  G.Alphas[0].Loc := 0; G.Alphas[0].Mid := 50; G.Alphas[0].Opacity := 100;
  G.Alphas[1].Loc := 4096; G.Alphas[1].Mid := 50; G.Alphas[1].Opacity := 20;
  G.Smooth := 0;
  SetLength(Cov, W);
  SetLength(Raw, W);
  for I := 0 to W - 1 do
  begin
    Cov[I] := I / (W - 1);
    Raw[I] := 1;
  end;
  FxGlowGradientMap(G, Cov, Raw, W, H, 0, 0, Col, 1e12); (* pat13: no ramp *)
  (* full strength: the left end; none: the right end *)
  Near(Col[(W - 1) * 3], 1, 1e-3, 'gradient glow: strongest is the first stop (red)');
  Near(Col[(W - 1) * 3 + 2], 0, 1e-3, 'gradient glow: strongest has no blue');
  Near(Col[0], 0, 1e-3, 'gradient glow: weakest is the last stop');
  Near(Cov[W - 1], 1, 1e-3, 'gradient glow: opacity at the first stop');
  Near(Cov[0], 0, 1e-3, 'gradient glow: none at no strength (pat13 ramp)');
  Near(Cov[1], 0.2 + 0.8 / 7, 2e-3, 'gradient glow: opacity near the last stop');
  Near(Cov[3], 0.2 + 0.8 * 3 / 7, 2e-3, 'gradient glow: opacity between');
  (* the fade of the outer end, from the plain coverage *)
  for I := 0 to W - 1 do Cov[I] := 1e-9;
  Raw[0] := 0; Raw[1] := 0.4 / 255; Raw[2] := 1.65 / 255; Raw[3] := 2.9 / 255; Raw[4] := 10 / 255;
  FxGlowGradientMap(G, Cov, Raw, W, H, 0, 0, Col, 1e12);
  Near(Cov[0], 0, 1e-6, 'gradient glow fade: none');
  Near(Cov[1], 0, 1e-6, 'gradient glow fade: starts');
  Near(Cov[2], 0.2 * 0.5, 1e-4, 'gradient glow fade: half');
  Near(Cov[3], 0.2, 1e-4, 'gradient glow fade: full');
  Near(Cov[4], 0.2, 1e-4, 'gradient glow fade: past it');
  (* jitter: bounded by its amount, the same twice *)
  SetLength(Cov, 64);
  SetLength(Raw, 64);
  for I := 0 to 63 do
  begin
    Cov[I] := 0.5;
    Raw[I] := 1;
  end;
  Cov2 := Copy(Cov, 0, 64);
  FxGlowGradientMap(G, Cov, Raw, 64, 1, 30, 7, Col, 1e12);
  FxGlowGradientMap(G, Cov2, Raw, 64, 1, 30, 7, Col2, 1e12);
  for I := 0 to 63 do
  begin
    Check((Cov[I] >= 0.2 + 0.8 * 0.35 - 2e-3) and (Cov[I] <= 0.2 + 0.8 * 0.65 + 2e-3),
      Format('jitter within 15 %% of the position (%d)', [I]));
    Check(Abs(Cov[I] - Cov2[I]) < 1e-9, 'jitter repeatable');
  end;
end;

procedure TestRender;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  R8: TRaster;
  R16: TRaster16;
  X, Y, I, Bad: Integer;
  P: TPixel;
  Q: TPixel16;
begin
  D := TImgDocument.Create(120, 100, MakePixel(255, 255, 255));
  try
    O := D.AddObject('Layer');
    for Y := 30 to 69 do
      for X := 40 to 79 do O.Raster[X, Y] := MakePixel(250, 190, 30);
    E := EnsureObjFx(O).AddNew(fxOuterGlow);
    E.Size := 20;
    E.Range := 50;
    E.Opacity := 100;
    E.Mode := bmNormal;
    E.UseGradient := True;
    E.Gradient := FxGradientDefault(MakePixel(255, 0, 0), MakePixel(0, 0, 255));
    E := EnsureObjFx(O).AddNew(fxInnerGlow);
    E.Size := 6;
    E.Spread := 20;
    E.Mode := bmScreen;
    R8 := TRaster.Create(D.Width, D.Height);
    R16 := TRaster16.Create(D.Width, D.Height);
    try
      LayersComposite(D, R8, IntRect(0, 0, D.Width, D.Height), False);
      (* next to the layer: the gradient's first stop (red), at full strength *)
      P := R8[38, 50];
      Check((P.R > 220) and (P.B < 40), Format('gradient glow next to the layer: %d,%d,%d', [P.R, P.G, P.B]));
      (* far out: nothing (the fade of the outer end) *)
      P := R8[5, 50];
      Check((P.R = 255) and (P.G = 255) and (P.B = 255), 'nothing past the glow');
      (* the inner glow lightens the edge, not the middle *)
      Check(R8[41, 50].B > R8[60, 50].B + 20, 'inner glow at the edge');
      HiLayersRender(D, R16, IntRect(0, 0, D.Width, D.Height));
      Bad := 0;
      for Y := 0 to D.Height - 1 do
        for X := 0 to D.Width - 1 do
        begin
          P := R8[X, Y];
          Q := R16[X, Y];
          I := Max(Abs(P.R - Round(Q.R / 257)), Max(Abs(P.G - Round(Q.G / 257)), Abs(P.B - Round(Q.B / 257))));
          if (Q.A > 0) and (I > 2) then Inc(Bad);
        end;
      Check(Bad = 0, Format('8 and 16 bits agree (%d pixels differ)', [Bad]));
    finally
      R8.Free;
      R16.Free;
    end;
  finally
    D.Free;
  end;
end;

begin
  Linear.Name := '';
  Linear.Pts := nil;
  TestInnerGlow;
  TestInnerShadow;
  TestSatin;
  TestGradientMap;
  TestRender;
  WriteLn(Format('TestFxGlow: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
