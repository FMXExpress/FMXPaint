program TestFxEdge;

(*
  FMXPaint - the edges of the outer layer effects (ImgFxEdge, fxedge
  workstream): the chamfer distance strokes are measured with, the corners
  of an outside stroke, spread, the triangle blur of shadows and glows,
  whole-pixel shadow offsets, Precise glows, soft shadows and glows in the
  special blend modes (and the same result at 8 and 16 bits), and the
  compositor drawing those modes the same at both depths.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgFxEdge;

var
  NPass, NFail: Integer;
  Linear: TFxContour;   (* no points: linear *)
  Seed: Cardinal = 977;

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

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

(* a W x H plane with a hard square [L, R) x [T, B) *)
procedure Square(W, H, L, T, R, B: Integer; out A: TFxSingleArray);
var
  X, Y: Integer;
begin
  SetLength(A, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if (X >= L) and (X < R) and (Y >= T) and (Y < B) then A[Y * W + X] := 1
      else A[Y * W + X] := 0;
end;

procedure TestChamfer;
const
  W = 11;
  H = 11;
var
  S: TFxSingleArray;
  I: Integer;
begin
  SetLength(S, W * H);
  for I := 0 to W * H - 1 do S[I] := FxEdgeFar;
  S[5 * W + 5] := 0;
  FxChamfer(S, W, H);
  Near(S[5 * W + 6], 1, 1e-5, 'chamfer across');
  Near(S[4 * W + 5], 1, 1e-5, 'chamfer up');
  Near(S[6 * W + 6], 362 / 256, 1e-5, 'chamfer diagonal');
  Near(S[4 * W + 7], 572 / 256, 1e-5, 'chamfer knight');
  Near(S[3 * W + 7], 2 * 362 / 256, 1e-5, 'chamfer two diagonals');
  Near(S[5 * W + 9], 4, 1e-5, 'chamfer four across');
  Near(S[2 * W + 6], 572 / 256 + 1, 1e-5, 'chamfer knight and one up');
  (* no seed: everything stays far *)
  for I := 0 to W * H - 1 do S[I] := FxEdgeFar;
  FxChamfer(S, W, H);
  Check(S[0] >= FxEdgeFar, 'chamfer without seeds');
end;

procedure TestStrokeCorner;
const
  W = 30;
  H = 30;
var
  A, D: TFxSingleArray;
  X, Y, K: Integer;
  Lo, Hi: Double;

  function Band(DX, DY: Integer): Integer;
  var
    Dd: Double;
  begin
    (* an outside stroke 3 px wide: band [0, 3] *)
    Dd := D[(9 - DY) * W + 20 + DX];
    Band := Round(EnsureRange(3 - Dd + 0.5, 0, 1) * EnsureRange(Dd + 0.5, 0, 1) * 255);
  end;

begin
  (* the square covers x 10..19, y 10..19: its top right corner pixel is
     (19, 10) *)
  Square(W, H, 10, 10, 20, 20, A);
  FxStrokeDistance(A, W, H, D);
  Near(D[15 * W + 20], 0.5, 1e-5, 'edge pixel outside');
  Near(D[15 * W + 19], -0.5, 1e-5, 'edge pixel inside');
  Near(D[15 * W + 15], -4.5, 1e-5, 'deep inside');
  Near(D[9 * W + 20], -0.5 + 362 / 256, 1e-5, 'corner diagonal');
  (* a pixel one across and k up from the corner: k + 572/256 - 2 + 0.5 *)
  for K := 2 to 5 do
    Near(D[(10 - K) * W + 20], K - 1 + 572 / 256 - 1.5, 1e-5, Format('corner one across, %d up', [K]));
  (* Photoshop's outside stroke of 3 px at a square corner *)
  Check(Band(0, 0) = 255, 'stroke corner (1, 1)');
  Check(Band(1, 1) = 255, 'stroke corner (2, 2)');
  Check(Band(2, 0) = 195, Format('stroke corner (3, 1): %d', [Band(2, 0)]));
  Check(Band(0, 2) = 195, Format('stroke corner (1, 3): %d', [Band(0, 2)]));
  Check(Band(2, 1) = 90, Format('stroke corner (3, 2): %d', [Band(2, 1)]));
  Check(Band(1, 2) = 90, Format('stroke corner (2, 3): %d', [Band(1, 2)]));
  Check(Band(2, 2) = 0, Format('stroke corner (3, 3): %d', [Band(2, 2)]));
  (* a partial pixel is its own edge *)
  A[15 * W + 20] := 0.25;
  FxStrokeDistance(A, W, H, D);
  Near(D[15 * W + 20], 0.25, 1e-5, 'partial pixel');
  Near(D[15 * W + 21], 1.25, 1e-5, 'past a partial pixel');
  (* no edge inside a full plane *)
  for X := 0 to W * H - 1 do A[X] := 1;
  FxStrokeDistance(A, W, H, D);
  Check(D[0] <= -FxEdgeFar, 'full plane');
  (* symmetry: a square 8..20 x 9..17 mirrors about x = 14, y = 13 *)
  Square(W, H, 8, 9, 21, 18, A);
  FxStrokeDistance(A, W, H, D);
  Lo := 0;
  Hi := 0;
  for Y := 0 to 26 do
    for X := 0 to 28 do
    begin
      Lo := Max(Lo, Abs(D[Y * W + X] - D[Y * W + 28 - X]));
      Hi := Max(Hi, Abs(D[Y * W + X] - D[(26 - Y) * W + X]));
    end;
  Check(Lo < 1e-4, 'horizontal symmetry');
  Check(Hi < 1e-4, 'vertical symmetry');
end;

procedure TestSpread;
const
  W = 30;
  H = 30;
var
  A, G, Cov: TFxSingleArray;
  I: Integer;
  Same: Boolean;
begin
  Square(W, H, 10, 10, 20, 20, A);
  FxEdgeSpread(A, W, H, 2, G);
  Near(G[15 * W + 20], 1, 1e-6, 'spread 1 px out');
  Near(G[15 * W + 21], 1, 1e-6, 'spread 2 px out');
  Near(G[15 * W + 22], 0, 1e-6, 'spread 3 px out');
  Near(G[9 * W + 21], 2.5 - (-0.5 + 572 / 256), 1e-5, 'spread at the corner (knight)');
  Near(G[8 * W + 21], 2.5 - (-0.5 + 2 * 362 / 256), 1e-5, 'spread at the corner (diagonals)');
  Near(G[8 * W + 22], 0, 1e-6, 'spread past the corner');
  FxEdgeSpread(A, W, H, 0, G);
  Same := True;
  for I := 0 to W * H - 1 do
    if G[I] <> A[I] then Same := False;
  Check(Same, 'spread 0 is the shape');
  (* spread 100 %: the grown shape, no blur *)
  FxOuterCoverage(A, W, H, 3, 100, 0, 0, Linear, 1, Cov);
  FxEdgeSpread(A, W, H, 3, G);
  Same := True;
  for I := 0 to W * H - 1 do
    if Abs(G[I] - Cov[I]) > 1e-6 then Same := False;
  Check(Same, 'spread 100 % = grown shape');
  (* a fractional spread is rounded half up: size 5 at 50 % grows 3 px *)
  FxOuterCoverage(A, W, H, 5, 50, 0, 0, Linear, 1, Cov);
  FxEdgeSpread(A, W, H, 3, G);
  FxEdgeBlur(G, W, H, 2);
  Same := True;
  for I := 0 to W * H - 1 do
    if Abs(G[I] - Cov[I]) > 1e-6 then Same := False;
  Check(Same, 'spread 2.5 px grows 3 px, blur 2');
end;

procedure TestBlur;
const
  W = 21;
  H = 21;
var
  P: TFxSingleArray;
  I: Integer;
  S: Double;
begin
  SetLength(P, W * H);
  for I := 0 to W * H - 1 do P[I] := 0;
  P[10 * W + 10] := 1;
  FxEdgeBlur(P, W, H, 2);
  (* radius 2: two passes of a 2 px box, (1 2 1) / 4 *)
  Near(P[10 * W + 10], 0.25, 1e-6, 'blur 2 centre');
  Near(P[10 * W + 11], 0.125, 1e-6, 'blur 2 side');
  Near(P[11 * W + 11], 0.0625, 1e-6, 'blur 2 corner');
  Near(P[10 * W + 12], 0, 1e-6, 'blur 2 reach');
  for I := 0 to W * H - 1 do P[I] := 0;
  P[10 * W + 10] := 1;
  FxEdgeBlur(P, W, H, 5.5);
  S := 0;
  for I := 0 to W * H - 1 do S := S + P[I];
  Near(S, 1, 1e-5, 'blur 5.5 keeps the sum');
  Near(P[10 * W + 7], P[10 * W + 13], 1e-7, 'blur 5.5 symmetric');
  Near(P[7 * W + 10], P[10 * W + 7], 1e-7, 'blur 5.5 separable');
  Check(P[10 * W + 10] > P[10 * W + 11], 'blur 5.5 peaks in the middle');
  (* radius 3: box (1 1 1), triangle (1 2 3 2 1) / 9 *)
  for I := 0 to W * H - 1 do P[I] := 0;
  P[10 * W + 10] := 1;
  FxEdgeBlur(P, W, H, 3);
  Near(P[10 * W + 10], 9 / 81, 1e-6, 'blur 3 centre');
  Near(P[10 * W + 12], 3 / 81, 1e-6, 'blur 3 two out');
  Near(P[10 * W + 13], 0, 1e-6, 'blur 3 reach');
end;

procedure TestOffsets;
begin
  Near(FxEdgeWhole(2.5), 3, 0, 'offset 2.5');
  Near(FxEdgeWhole(-2.5), -3, 0, 'offset -2.5');
  Near(FxEdgeWhole(1.49), 1, 0, 'offset 1.49');
  Near(FxEdgeWhole(-0.4), 0, 0, 'offset -0.4');
  Near(FxEdgeWhole(7), 7, 0, 'offset 7');
end;

procedure TestPrecise;
const
  W = 30;
  H = 30;
var
  A, Cov: TFxSingleArray;
begin
  Square(W, H, 10, 10, 20, 20, A);
  FxPreciseOuter(A, W, H, 4, 0, 1, Linear, Cov);
  Near(Cov[15 * W + 15], 0.5, 1e-6, 'precise inside');
  Near(Cov[15 * W + 20], (1 - 1 / 5) / 2, 1e-6, 'precise 1 out');
  Near(Cov[15 * W + 23], (1 - 4 / 5) / 2, 1e-6, 'precise 4 out');
  Near(Cov[15 * W + 24], 0, 1e-6, 'precise 5 out');
  Near(Cov[9 * W + 20], (1 - 362 / 256 / 5) / 2, 1e-6, 'precise diagonal');
  (* spread holds it at full for Grow pixels; the gain lifts it *)
  FxPreciseOuter(A, W, H, 4, 50, 2, Linear, Cov);
  Near(Cov[15 * W + 21], 1, 1e-6, 'precise spread 2 out, gain 2');
  Near(Cov[15 * W + 22], (1 - 1 / 3) / 2 * 2, 1e-6, 'precise spread 3 out, gain 2');
end;

procedure TestSoft;
var
  R, G, B, A: Double;
  D8, S8: TPixel;
  D16, S16: TPixel16;
  I, Worst: Integer;
  K: Double;
  M: TBlendMode;
const
  Modes: array[0..7] of TBlendMode = (bmColorBurn, bmLinearBurn, bmColorDodge, bmAdd, bmVividLight,
    bmLinearLight, bmHardMix, bmDifference);
begin
  Check(FxEdgeSoftMode(bmColorBurn) and FxEdgeSoftMode(bmHardMix) and FxEdgeSoftMode(bmDifference),
    'special modes');
  Check(not FxEdgeSoftMode(bmNormal) and not FxEdgeSoftMode(bmMultiply) and not FxEdgeSoftMode(bmOverlay),
    'ordinary modes');
  (* Color Burn: the colour moves towards white by k, then burns fully *)
  R := 0.6; G := 0.6; B := 0.6; A := 1;
  FxEdgeSoftBlend(bmColorBurn, R, G, B, A, 0.2, 0.2, 0.2, 0.5);
  Near(R, 1 - 0.4 / 0.6, 1e-9, 'soft color burn');
  (* Linear Dodge: towards black *)
  R := 0.3; G := 0.3; B := 0.3; A := 1;
  FxEdgeSoftBlend(bmAdd, R, G, B, A, 0.4, 0.4, 0.4, 0.5);
  Near(R, 0.5, 1e-9, 'soft linear dodge');
  (* Linear Light: towards grey *)
  R := 0.3; G := 0.3; B := 0.3; A := 1;
  FxEdgeSoftBlend(bmLinearLight, R, G, B, A, 0.9, 0.9, 0.9, 0.5);
  Near(R, 0.3 + 2 * (0.5 + 0.4 * 0.5) - 1, 1e-9, 'soft linear light');
  (* Hard Mix *)
  R := 0.7; G := 0.7; B := 0.7; A := 1;
  FxEdgeSoftBlend(bmHardMix, R, G, B, A, 0.5, 0.5, 0.5, 0.5);
  Near(R, 0.9, 1e-9, 'soft hard mix');
  R := 0.7; G := 0.2; B := 0.7; A := 1;
  FxEdgeSoftBlend(bmHardMix, R, G, B, A, 0.5, 0.5, 0.5, 1);
  Near(R, 1, 0, 'hard mix at full coverage');
  Near(G, 0, 0, 'hard mix at full coverage, dark');
  (* no coverage: nothing changes; a transparent backdrop takes the colour *)
  R := 0.3; G := 0.4; B := 0.5; A := 1;
  FxEdgeSoftBlend(bmColorDodge, R, G, B, A, 0.9, 0.9, 0.9, 0);
  Near(R + G + B, 1.2, 1e-9, 'no coverage');
  R := 0; G := 0; B := 0; A := 0;
  FxEdgeSoftBlend(bmColorBurn, R, G, B, A, 0.2, 0.4, 0.6, 0.3);
  Near(A, 0.3, 1e-9, 'transparent backdrop: alpha');
  Near(G, 0.4, 1e-9, 'transparent backdrop: colour');
  (* 8 and 16 bits agree *)
  Worst := 0;
  for I := 0 to 3999 do
  begin
    M := Modes[Rnd(8)];
    D8 := MakePixel(Rnd(256), Rnd(256), Rnd(256), Rnd(256));
    S8 := MakePixel(Rnd(256), Rnd(256), Rnd(256), 255);
    K := Rnd(1001) / 1000;
    D16.R := D8.R * 257; D16.G := D8.G * 257; D16.B := D8.B * 257; D16.A := D8.A * 257;
    S16.R := S8.R * 257; S16.G := S8.G * 257; S16.B := S8.B * 257; S16.A := 65535;
    FxEdgeSoft8(D8, S8, M, K);
    FxEdgeSoft16(D16, S16, M, K);
    Worst := Max(Worst, Abs(D8.R - Round(D16.R / 257)));
    Worst := Max(Worst, Abs(D8.G - Round(D16.G / 257)));
    Worst := Max(Worst, Abs(D8.B - Round(D16.B / 257)));
    Worst := Max(Worst, Abs(D8.A - Round(D16.A / 257)));
  end;
  Check(Worst <= 1, Format('8 and 16 bits agree (worst %d)', [Worst]));
end;

begin
  SetLength(Linear.Pts, 0);
  TestChamfer;
  TestStrokeCorner;
  TestSpread;
  TestBlur;
  TestOffsets;
  TestPrecise;
  TestSoft;
  WriteLn(Format('TestFxEdge: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
