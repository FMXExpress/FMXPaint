program TestPat11;

(*
  FMXPaint - patterns at any turn and shape density over a stroke (pat11
  workstream), synthetic checks:
  - the scaled tile (FxPatternScaledTile): copied at 100 %, the measured
    kernel up (a flat tile stays flat), the area average down, whole
    levels;
  - turned patterns (FxPatternTurned): upright ones are left to the old
    sampling, and so are fractions up (130 %); a flat tile stays flat; a quarter turn gives exact copies
    of the tile turned; at 30 degrees the copies sit at whole pixels (the
    tile repeats exactly by a whole-pixel step) and their seams are crisp
    (the sampling is clamped to the tile, not wrapped); alpha is turned
    with the colour; a window drawn in pieces equals one drawn whole;
  - the phase table (FxPatternTurnPhase);
  - the Stripes gradient ('GIMs'): each stop held up to the next, opacity
    too (FxStripesTable, through FxGradientTable);
  - a shape's own density over its stroke, without feather: the stroke's
    paint past the shape at 1 - d, half the fill and half the stroke on
    the fill (ImgVecFill).

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayerFx, ImgFxStroke, ImgPsdVector,
  ImgVecFill, ImgShapeEdit;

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

function NoiseTile(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[X, Y] := MakePixel((X * 41 + Y * 13 + X * Y * 7) mod 256, (X * 5 + Y * 61) mod 256,
        (X * 29 + Y * 3) mod 256, 255);
end;

(* ---- the scaled tile ---- *)

procedure TestScaledTile;
var
  Pat: TRaster;
  S: TFxSingleArray;
  SW, SH, X, Y, I: Integer;
  Ok: Boolean;
begin
  WriteLn('-- the scaled tile');
  Pat := NoiseTile(6, 4);
  try
    FxPatternScaledTile(Pat, 1, SW, SH, S);
    Check((SW = 6) and (SH = 4), '100 %: the tile''s own size');
    Ok := True;
    for Y := 0 to 3 do
      for X := 0 to 5 do
        if (S[(Y * 6 + X) * 4] <> Pat[X, Y].R) or (S[(Y * 6 + X) * 4 + 1] <> Pat[X, Y].G) or
          (S[(Y * 6 + X) * 4 + 3] <> 255) then Ok := False;
    Check(Ok, '100 %: an exact copy');
    FxPatternScaledTile(Pat, 2.5, SW, SH, S);
    Check((SW = 15) and (SH = 10), '250 %: 15 x 10');
    Ok := True;
    for I := 0 to High(S) do
      if (S[I] <> Round(S[I])) or (S[I] < 0) or (S[I] > 255) then Ok := False;
    Check(Ok, '250 %: whole levels 0..255');
    for Y := 0 to 3 do
      for X := 0 to 5 do Pat[X, Y] := MakePixel(90, 140, 210, 255);
    FxPatternScaledTile(Pat, 1.7, SW, SH, S);
    Ok := True;
    for I := 0 to SW * SH - 1 do
      if (S[I * 4] <> 90) or (S[I * 4 + 1] <> 140) or (S[I * 4 + 2] <> 210) or (S[I * 4 + 3] <> 255) then
        Ok := False;
    Check(Ok, 'up: a flat tile stays flat (the kernel''s weights sum to 1)');
    (* down by half: each pixel the mean of 2 x 2 *)
    for Y := 0 to 3 do
      for X := 0 to 5 do
        if (X + Y) mod 2 = 0 then Pat[X, Y] := MakePixel(0, 0, 0, 255)
        else Pat[X, Y] := MakePixel(255, 255, 255, 255);
    FxPatternScaledTile(Pat, 0.5, SW, SH, S);
    Check((SW = 3) and (SH = 2), '50 %: 3 x 2');
    Ok := True;
    for I := 0 to SW * SH - 1 do
      if S[I * 4] <> 128 then Ok := False;
    Check(Ok, '50 %: the area average of a checker, 127.5 rounded');
    (* 40 %: an output pixel covers 2.5 source pixels *)
    for Y := 0 to 3 do
      for X := 0 to 5 do Pat[X, Y] := MakePixel(X * 50, 0, 0, 255);
    FxPatternScaledTile(Pat, 0.4, SW, SH, S);
    Check(SW = 2, '40 %: 6 -> 2.4 -> 2');
    Near(S[0], Round((0 + 50 + 100 * 0.5) / 2.5), 0, '40 %: the first pixel covers 0, 1 and half of 2');
  finally
    Pat.Free;
  end;
end;

(* ---- turned patterns ---- *)

procedure TestTurned;
const
  W = 70;
  H = 60;
var
  Pat: TRaster;
  Col, Alpha, Col2, Alpha2: TFxSingleArray;
  WR: TIntRect;
  X, Y, I, Hits, Tries, DX, DY, Best, N: Integer;
  Ok, Same: Boolean;
  D, MaxStep: Double;
begin
  WriteLn('-- turned patterns');
  Pat := NoiseTile(10, 8);
  try
    WR := IntRect(0, 0, W, H);
    Check(not FxPatternTurned(Pat, 1, 0, 0, 0, WR, Col, Alpha), 'upright: left to the old sampling');
    Check(not FxPatternTurned(Pat, 2, 360, 0, 0, WR, Col, Alpha), 'a whole turn: left to the old sampling');
    Check(FxPatternTurned(Pat, 1, 30, 0, 0, WR, Col, Alpha), '30 degrees: drawn');
    Check((Length(Col) = W * H * 3) and (Length(Alpha) = W * H), 'the planes cover the window');
    (* a quarter turn: whole pixels, no phase: exact copies of the tile *)
    FxPatternTurned(Pat, 1, 90, 0, 0, WR, Col, Alpha);
    Ok := True;
    for Y := 0 to H - 1 do
      for X := 0 to W - 9 do
        if Abs(Col[(Y * W + X) * 3] - Col[(Y * W + X + 8) * 3]) > 1e-6 then Ok := False;
    Check(Ok, 'a quarter turn repeats every 8 pixels across (the tile''s height)');
    Ok := True;
    for Y := 0 to H - 11 do
      for X := 0 to W - 1 do
        if Abs(Col[(Y * W + X) * 3 + 1] - Col[((Y + 10) * W + X) * 3 + 1]) > 1e-6 then Ok := False;
    Check(Ok, 'and every 10 down (its width)');
    Ok := True;
    for I := 0 to W * H - 1 do
      if Abs(Col[I * 3] * 255 - Round(Col[I * 3] * 255)) > 1e-3 then Ok := False;
    Check(Ok, 'a quarter turn: the tile''s own levels');
    (* a flat tile stays flat at any turn *)
    for Y := 0 to 7 do
      for X := 0 to 9 do Pat[X, Y] := MakePixel(100, 150, 200, 255);
    Check(not FxPatternTurned(Pat, 1.3, 37, 3, 5, WR, Col, Alpha), '130 %: left to the old sampling');
    FxPatternTurned(Pat, 0.65, 37, 3, 5, WR, Col, Alpha);
    Ok := True;
    for I := 0 to W * H - 1 do
      if (Abs(Col[I * 3] - 100 / 255) > 1e-4) or (Abs(Col[I * 3 + 2] - 200 / 255) > 1e-4) or
        (Abs(Alpha[I] - 1) > 1e-4) then Ok := False;
    Check(Ok, 'a flat tile stays flat at 37 degrees, 65 %');
    (* copies at whole pixels: at 30 degrees a lattice step of the 10 x 8
       tile is (8.66, -5) or (4, 6.93): the pattern repeats exactly by a
       whole-pixel step near one of them for most pixels *)
    Pat.Free;
    Pat := NoiseTile(10, 8);
    FxPatternTurned(Pat, 1, 30, 0, 0, WR, Col, Alpha);
    Hits := 0;
    Tries := 0;
    for Y := 20 to 40 do
      for X := 20 to 40 do
      begin
        Inc(Tries);
        Best := 0;
        for DX := 8 to 9 do
          for DY := -5 to -5 do
          begin
            N := ((Y + DY) * W + X + DX) * 3;
            if (Abs(Col[(Y * W + X) * 3] - Col[N]) < 1e-6) and (Abs(Col[(Y * W + X) * 3 + 1] - Col[N + 1]) < 1e-6) then
              Best := 1;
          end;
        Inc(Hits, Best);
      end;
    Check(Hits * 10 >= Tries * 6, Format('30 degrees: copies at whole pixels (%d of %d repeat exactly)', [Hits, Tries]));
    (* crisp seams: a tile dark on the left, light on the right; where a
       copy's light edge meets the next one's dark edge the step is a
       whole jump (wrapped sampling would blend across it) *)
    for Y := 0 to 7 do
      for X := 0 to 9 do
        if X < 5 then Pat[X, Y] := MakePixel(0, 0, 0, 255) else Pat[X, Y] := MakePixel(255, 255, 255, 255);
    FxPatternTurned(Pat, 2, 30, 0, 0, WR, Col, Alpha);
    MaxStep := 0;
    for Y := 0 to H - 1 do
      for X := 0 to W - 2 do
      begin
        D := Col[(Y * W + X) * 3] - Col[(Y * W + X + 1) * 3];
        if D > MaxStep then MaxStep := D;
      end;
    Check(MaxStep > 0.97, Format('the seams are crisp: a step of %.3f from light to dark', [MaxStep]));
    (* alpha turns with the colour *)
    for Y := 0 to 7 do
      for X := 0 to 9 do
        if Y < 4 then Pat[X, Y] := MakePixel(255, 0, 0, 0) else Pat[X, Y] := MakePixel(255, 0, 0, 255);
    FxPatternTurned(Pat, 1, 90, 0, 0, WR, Col, Alpha);
    Ok := False;
    Same := False;
    for I := 0 to W * H - 1 do
    begin
      if Alpha[I] < 1e-6 then Ok := True;
      if Alpha[I] > 1 - 1e-6 then Same := True;
    end;
    Check(Ok and Same, 'alpha: the clear half and the opaque half both turned');
    (* drawn in pieces = drawn whole (bands, threads) *)
    Pat.Free;
    Pat := NoiseTile(10, 8);
    FxPatternTurned(Pat, 0.7, -52, 2.5, 1, WR, Col, Alpha);
    FxPatternTurned(Pat, 0.7, -52, 2.5, 1, IntRect(13, 21, 51, 47), Col2, Alpha2);
    Ok := True;
    for Y := 21 to 46 do
      for X := 13 to 50 do
      begin
        I := (Y - 21) * 38 + X - 13;
        if (Col2[I * 3] <> Col[(Y * W + X) * 3]) or (Alpha2[I] <> Alpha[Y * W + X]) then Ok := False;
      end;
    Check(Ok, 'a window drawn in pieces equals one drawn whole');
    FxPatternTurned(Pat, 0.7, -52, 2.5, 1, WR, Col2, Alpha2);
    Ok := True;
    for I := 0 to High(Col) do
      if Col[I] <> Col2[I] then Ok := False;
    Check(Ok, 'deterministic');
  finally
    Pat.Free;
  end;
end;

procedure TestPhase;
var
  EX, EY: Double;
begin
  WriteLn('-- the phase by angle');
  FxPatternTurnPhase(90, EX, EY);
  Check((Abs(EX) < 1e-9) and (Abs(EY) < 1e-9), 'none at a quarter turn');
  FxPatternTurnPhase(-60, EX, EY);
  Near(EX, 0.0715, 1e-9, '60 on the screen (pattern_angle_30 and the others): x');
  Near(EY, -0.1125, 1e-9, '60: y');
  FxPatternTurnPhase(30, EX, EY);
  Near(EX, 0.0715, 1e-9, '-30 is 60 modulo 90');
  FxPatternTurnPhase(-45, EX, EY);
  Near(EX, 0.15, 1e-9, '45: x');
  Near(EY, -0.35, 1e-9, '45: y');
end;

(* ---- Stripes ---- *)

procedure TestStripes;
var
  G: TFxGradient;
  T: TFxSingleArray;
  Ok: Boolean;
  I: Integer;
begin
  WriteLn('-- the Stripes gradient');
  SetLength(G.Stops, 3);
  G.Stops[0].Loc := 0;
  G.Stops[0].Mid := 50;
  G.Stops[0].Color := MakePixel(255, 0, 0, 255);
  G.Stops[1].Loc := 1024;
  G.Stops[1].Mid := 30;
  G.Stops[1].Color := MakePixel(0, 255, 0, 255);
  G.Stops[2].Loc := 4096;
  G.Stops[2].Mid := 50;
  G.Stops[2].Color := MakePixel(0, 0, 255, 255);
  SetLength(G.Alphas, 2);
  G.Alphas[0].Loc := 0;
  G.Alphas[0].Mid := 50;
  G.Alphas[0].Opacity := 100;
  G.Alphas[1].Loc := 2048;
  G.Alphas[1].Mid := 50;
  G.Alphas[1].Opacity := 40;
  G.Noise := False;
  G.Smooth := 100;
  FxGradientTable(G, 'GIMs', 4096, T);
  Ok := True;
  for I := 0 to 4096 do
  begin
    if (I < 1024) and ((T[I * 4] <> 1) or (T[I * 4 + 1] <> 0)) then Ok := False;
    if (I >= 1024) and (I < 4096) and ((T[I * 4] <> 0) or (T[I * 4 + 1] <> 1)) then Ok := False;
  end;
  Check(Ok, 'each colour held up to the next stop');
  Check((T[4096 * 4 + 2] = 1) and (T[4096 * 4 + 1] = 0), 'the last stop at its own location');
  Near(T[2047 * 4 + 3], 1, 1e-6, 'opacity held: 100 % before 50 %');
  Near(T[2048 * 4 + 3], 0.4, 1e-6, 'opacity held: 40 % from 50 %');
  FxGradientTable(G, 'Gcls', 4096, T);
  Check((T[512 * 4] < 1) and (T[512 * 4 + 1] > 0), 'Classic still mixes');
end;

(* ---- a shape's own density over its stroke ---- *)

procedure TestDensityStroke;
var
  D: TImgDocument;
  O: TImgObject;
  St: TShapeStyle;
  V: TVecShape;
  P: TPixel;

  function OPx(X, Y: Integer): TPixel;
  begin
    if (X - O.Left >= 0) and (Y - O.Top >= 0) and (X - O.Left < O.Raster.Width) and (Y - O.Top < O.Raster.Height) then
      OPx := O.Raster[X - O.Left, Y - O.Top]
    else
      OPx := MakePixel(0, 0, 0, 0);
  end;

begin
  WriteLn('-- a shape''s own density over its stroke');
  D := TImgDocument.Create(80, 60, MakePixel(255, 255, 255));
  try
    St := DefaultShapeStyle(MakePixel(40, 170, 80));
    try
      St.StrokeOn := True;
      St.Width := 8;
      St.Align := 1;
      St.Stroke.Color := MakePixel(220, 40, 40);
      O := NewShapeLayer(D, VecRectPath(20, 15, 60, 45), St, 'S');
    finally
      St.Free;
    end;
    V := ObjVecShape(O);
    Check(V <> nil, 'the shape has its path');
    if V = nil then Exit;
    V.VDensity := 128;
    St := ShapeStyleOf(D, O);
    try
      ApplyShapeStyle(D, O, St);
    finally
      St.Free;
    end;
    P := OPx(5, 5);
    Check(Abs(P.A - 127) <= 1, 'past the shape: the stroke at 1 - d, got ' + IntToStr(P.A));
    Check((P.R = 220) and (P.G = 40), 'past the shape: the stroke''s colour');
    P := OPx(20, 30);
    Check((P.A = 255) and (P.R = 220), 'on the stroke: the stroke, opaque');
    P := OPx(40, 30);
    Check(P.A = 255, 'on the fill: opaque');
    Check((Abs(P.R - 130) <= 2) and (Abs(P.G - 105) <= 2), Format('on the fill: half the fill, half the stroke, got %d %d %d',
      [P.R, P.G, P.B]));
  finally
    D.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestScaledTile;
    TestTurned;
    TestPhase;
    TestStripes;
    TestDensityStroke;
  except
    on Ex: Exception do
    begin
      WriteLn('EXCEPTION ', Ex.ClassName, ': ', Ex.Message);
      Inc(NFail);
    end;
  end;
  WriteLn(Format('TestPat11: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
