program TestPat12;

(*
  FMXPaint - Smooth gradients' opacity and the edge of a half-turned,
  scaled-up pattern tile (pat12 workstream), synthetic checks:
  - FxSmoothAlphaTable: 100 % to 0 % follows the Smooth spline of the
    square root of the opacity (a quarter at the middle; the values
    measured on a Photoshop file at a quarter, a half and three quarters
    are kept here as three numbers, the file is not); a constant opacity
    stays constant; the ends are the end stops; it rises where the stops
    rise; FxGradientTable uses it for 'Smoo' and leaves Classic alone;
  - FxPatternHalfTurn: the tile's edge pixels sample 0.075 px inside the
    tile (an edge column of a 0, 80, 160, 240 ramp is about 4.6, not 0),
    a flat tile stays flat, the inside is unchanged;
  - FxPatternTurnChecked: only half turns scaled up count as checked;
  - the PSD reason for rotated, scaled patterns: gone for a half turn at
    200 %, kept at 30 degrees and 150 % (save and load through ImgPsd).

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayerFx, ImgFxStroke, ImgPsd, ImgPsdLayers;

var
  NPass, NFail: Integer;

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

function Grad2(Op0, Op1: Double): TFxGradient;
begin
  Result := FxGradientDefault(MakePixel(0, 120, 255), MakePixel(0, 120, 255));
  SetLength(Result.Alphas, 2);
  Result.Alphas[0].Loc := 0;
  Result.Alphas[0].Mid := 50;
  Result.Alphas[0].Opacity := Op0;
  Result.Alphas[1].Loc := 4096;
  Result.Alphas[1].Mid := 50;
  Result.Alphas[1].Opacity := Op1;
end;

procedure TestSmoothAlpha;
const
  N = 1000;
  (* Photoshop's opacity at a quarter, a half and three quarters of a
     Smooth 100 % -> 0 % gradient (psd-zoo gradient_interp_smooth_
     transparency, read off its stored layer: 1 - opacity) *)
  MU: array[0..2] of Double = (0.2525, 0.5025, 0.7475);
  MA: array[0..2] of Double = (0.0549, 0.2549, 0.5922);
var
  G: TFxGradient;
  T, T2: TFxSingleArray;
  I: Integer;
  Up: Boolean;
begin
  (* 0 % -> 100 % (the measured profile read the other way round) *)
  G := Grad2(0, 100);
  FxGradientTable(G, 'Smoo', N, T);
  Near(T[3], 0, 1e-6, 'smooth alpha: start');
  Near(T[N * 4 + 3], 1, 1e-6, 'smooth alpha: end');
  Near(T[(N div 2) * 4 + 3], 0.25, 0.01, 'smooth alpha: a quarter at the middle');
  for I := 0 to 2 do
    Near(T[Round(MU[I] * N) * 4 + 3], MA[I], 2 / 255, Format('smooth alpha: measured at %.4f', [MU[I]]));
  Up := True;
  for I := 1 to N do
    if T[I * 4 + 3] < T[(I - 1) * 4 + 3] - 1e-6 then Up := False;
  Check(Up, 'smooth alpha: rises where the stops rise');
  (* the colour is untouched *)
  Near(T[(N div 2) * 4 + 1], 120 / 255, 1e-3, 'smooth alpha: colour kept');
  (* a constant opacity stays constant *)
  G := Grad2(50, 50);
  FxGradientTable(G, 'Smoo', N, T);
  Up := True;
  for I := 0 to N do
    if Abs(T[I * 4 + 3] - 0.5) > 1e-4 then Up := False;
  Check(Up, 'smooth alpha: 50 % stays 50 %');
  (* three stops: the ends and the middle stop are passed through *)
  G := Grad2(100, 100);
  SetLength(G.Alphas, 3);
  G.Alphas[2] := G.Alphas[1];
  G.Alphas[1].Loc := 1024;
  G.Alphas[1].Mid := 50;
  G.Alphas[1].Opacity := 10;
  FxGradientTable(G, 'Smoo', N, T);
  Near(T[3], 1, 1e-6, 'smooth alpha 3: start');
  Near(T[250 * 4 + 3], 0.1, 0.002, 'smooth alpha 3: middle stop');
  Near(T[N * 4 + 3], 1, 1e-6, 'smooth alpha 3: end');
  (* the table itself, called alone, matches FxGradientTable *)
  G := Grad2(0, 100);
  FxGradientTable(G, 'Smoo', N, T);
  FxGradientTable(G, 'Gcls', N, T2);
  FxSmoothAlphaTable(G, N, T2);
  Up := True;
  for I := 0 to N do
    if Abs(T[I * 4 + 3] - T2[I * 4 + 3]) > 1e-6 then Up := False;
  Check(Up, 'smooth alpha: FxGradientTable uses FxSmoothAlphaTable');
  (* Classic keeps its own (eased linear) opacity: 0.5 at the middle *)
  FxGradientTable(G, 'Gcls', N, T);
  Near(T[(N div 2) * 4 + 3], 0.5, 0.01, 'classic alpha: unchanged');
end;

procedure TestHalfTurnEdge;
const
  Ramp: array[0..3] of Integer = (0, 80, 160, 240);
var
  P: TRaster;
  Col, Alpha: TFxSingleArray;
  WR: TIntRect;
  X, Y, W: Integer;
  Lo, Hi, V: Double;
  Flat, Same: Boolean;
begin
  P := TRaster.Create(4, 4);
  try
    for Y := 0 to 3 do
      for X := 0 to 3 do
        P[X, Y] := MakePixel(Ramp[X], Ramp[X], Ramp[X], 255);
    WR := IntRect(0, 0, 16, 16);
    W := 16;
    Check(FxPatternHalfTurn(P, 2, 180, 0, 0, WR, Col, Alpha), 'half turn: applies at 200 %');
    (* the darkest and the lightest columns are the tile's edge pixels *)
    Lo := 1;
    Hi := 0;
    for X := 0 to W - 1 do
    begin
      V := Col[(4 * W + X) * 3];
      Lo := Min(Lo, V);
      Hi := Max(Hi, V);
    end;
    Near(Lo * 255, 4.6, 0.6, 'half turn: the 0 edge samples inside the tile');
    Near(Hi * 255, 240 - 4.6, 0.6, 'half turn: the 240 edge samples inside the tile');
    (* columns, not rows: every row alike *)
    Same := True;
    for Y := 0 to 15 do
      for X := 0 to W - 1 do
        if Abs(Col[(Y * W + X) * 3] - Col[(4 * W + X) * 3]) > 1e-6 then Same := False;
    Check(Same, 'half turn: a column ramp stays a column ramp');
    (* a flat tile stays flat, alpha included *)
    for Y := 0 to 3 do
      for X := 0 to 3 do
        P[X, Y] := MakePixel(90, 140, 200, 180);
    FxPatternHalfTurn(P, 2, 180, 3, 5, WR, Col, Alpha);
    Flat := True;
    for X := 0 to W * 16 - 1 do
      if (Abs(Col[X * 3] - 90 / 255) > 1e-4) or (Abs(Col[X * 3 + 2] - 200 / 255) > 1e-4) or
        (Abs(Alpha[X] - 180 / 255) > 1e-4) then Flat := False;
    Check(Flat, 'half turn: a flat tile stays flat');
    Check(not FxPatternHalfTurn(P, 0.5, 180, 0, 0, WR, Col, Alpha), 'half turn: not when scaled down');
    Check(not FxPatternHalfTurn(P, 2, 90, 0, 0, WR, Col, Alpha), 'half turn: not at a quarter turn');
  finally
    P.Free;
  end;
end;

procedure TestChecked;
begin
  Check(FxPatternTurnChecked(180, 2), 'checked: 180 at 200 %');
  Check(FxPatternTurnChecked(-180, 3.63), 'checked: -180 at 363 %');
  Check(not FxPatternTurnChecked(180, 0.5), 'checked: not 180 at 50 %');
  Check(not FxPatternTurnChecked(30, 1.5), 'checked: not 30 at 150 %');
  Check(not FxPatternTurnChecked(45, 0.5), 'checked: not 45 at 50 %');
end;

function ReasonsAfterRoundTrip(Angle, Scale: Double): string;
var
  D, B: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  S: TMemoryStream;
  X, Y: Integer;
begin
  Result := '';
  D := TImgDocument.Create(64, 64, MakePixel(255, 255, 255));
  S := TMemoryStream.Create;
  try
    O := TImgObject.Create('patterned', 40, 40);
    O.Left := 10;
    O.Top := 10;
    O.Raster.Clear(MakePixel(200, 100, 50, 255));
    D.AddObject(O);
    E := EnsureObjFx(O).AddNew(fxPatternOverlay);
    E.Pattern := TRaster.Create(8, 8);
    for Y := 0 to 7 do
      for X := 0 to 7 do
        E.Pattern[X, Y] := MakePixel(X * 30, Y * 30, 100, 255);
    E.PatternId := 'pat12-test';
    E.PatternName := 'pat12 test';
    E.PatAngle := Angle;
    E.Scale := Scale;
    SavePsdToStream(D, S);
    S.Position := 0;
    B := LoadPsdFromStream(S);
    try
      Result := PsdLastReasons;
      Check((B.Count >= 2) and (ObjFx(B[B.Count - 1]) <> nil), Format('round trip %.0f / %.0f: effect kept', [Angle, Scale]));
    finally
      B.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

procedure TestReasons;
const
  Why = 'rotated, scaled patterns';
begin
  Check(Pos(Why, ReasonsAfterRoundTrip(180, 200)) = 0, 'reason: a half turn at 200 % is checked');
  Check(Pos(Why, ReasonsAfterRoundTrip(30, 150)) > 0, 'reason: 30 degrees at 150 % still named');
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestSmoothAlpha;
    TestHalfTurnEdge;
    TestChecked;
    TestReasons;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPat12: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
