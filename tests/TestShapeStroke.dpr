program TestShapeStroke;

(*
  FMXPaint - strokes and patterns as Photoshop draws them (shapestroke
  workstream):
  - a vector shape's coverage in pixels two subpaths of one component
    share (exact, not folded even-odd), quantised to 8 bits for the
    stroke's distance;
  - inside and centre strokes knocking the layer out (ImgFxStroke
    FxStrokeKnock / FxStrokeKnockBand, and composited: a 50 % stroke over
    a white layer lands on the backdrop);
  - Classic gradients: a stop the colour turns back at rests flat
    (FxClassicTurn / FxClassicBend), other stops keep the plain bend;
  - patterns at a half turn scaled up (FxPatternHalfTurn): the kernel
    keeps a flat tile flat, the measured weights at phase 1/4, the
    turned tile's mapping and its clamped seam row; other angles and
    scales are left to the old sampling;
  - a shape's own path density and feather over its stroke (ImgVecFill;
    density without feather: pat11, TestPat11).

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

function Knot(X, Y: Double): TVecKnot;
begin
  Result.X := X;
  Result.Y := Y;
  Result.InX := X;
  Result.InY := Y;
  Result.OutX := X;
  Result.OutY := Y;
  Result.Linked := False;
end;

(* ---- coverage ---- *)

procedure TestSharedCells;
var
  V: TVecShape;
  C: array of Single;
  WR: TIntRect;
  W: Integer;
begin
  WriteLn('-- coverage where two subpaths of one component meet');
  V := TVecShape.Create;
  try
    V.Key := 'vmsk';
    V.Version := 3;
    SetLength(V.Subpaths, 2);
    V.Subpaths[0].Closed := True;
    V.Subpaths[0].Op := 1;
    SetLength(V.Subpaths[0].Knots, 3);
    V.Subpaths[0].Knots[0] := Knot(0.3, 0.3);
    V.Subpaths[0].Knots[1] := Knot(10.3, 0.3);
    V.Subpaths[0].Knots[2] := Knot(10.3, 10.3);
    V.Subpaths[1].Closed := True;
    V.Subpaths[1].Op := -1;
    SetLength(V.Subpaths[1].Knots, 3);
    V.Subpaths[1].Knots[0] := Knot(0.3, 0.3);
    V.Subpaths[1].Knots[1] := Knot(10.3, 10.3);
    V.Subpaths[1].Knots[2] := Knot(0.3, 10.3);
    V.Changed;
    WR := IntRect(0, 0, 12, 12);
    W := 12;
    SetLength(C, W * 12);
    VecCoverage(V, 0, 0, WR, C);
    Near(C[5 * W + 5], 1, 1e-3, 'a cell on the shared diagonal is covered');
    Near(C[3 * W + 3], 1, 1e-3, 'another diagonal cell');
    Near(C[5 * W + 0], 0.7, 1e-3, 'the left edge cell');
    Near(C[0 * W + 5], 0.7, 1e-3, 'the top edge cell');
    Near(C[0], 0.49, 5e-3, 'the corner cell');
    Near(C[5 * W + 11], 0, 1e-6, 'outside');
  finally
    V.Free;
  end;
end;

(* ---- knockout ---- *)

procedure TestKnock;
var
  D, Band, Cut, A: TFxSingleArray;
begin
  WriteLn('-- stroke knockout');
  SetLength(D, 4);
  D[0] := -3;      (* deep inside *)
  D[1] := -0.25;   (* just inside the edge *)
  D[2] := 0.5;     (* half a pixel out *)
  D[3] := 3;       (* outside *)
  FxStrokeKnock(D, 4, 2, 2, Band, Cut);   (* centred 2 px: -1 .. 1 *)
  Near(Band[0], 0, 1e-6, 'centre: no band deep inside');
  Near(Band[1], 1, 1e-6, 'centre: band at the edge');
  Near(Band[2], 1, 1e-6, 'centre: band half out');
  Near(Band[3], 0, 1e-6, 'centre: no band outside');
  Near(Cut[0], 0, 1e-6, 'centre: deep inside not cut');
  Near(Cut[1], 1, 1e-6, 'centre: cut under the band');
  FxStrokeKnock(D, 4, 1, 1, Band, Cut);   (* inside 1 px *)
  Near(Band[1], 0.75, 1e-6, 'inside: the band a quarter in from the edge');
  Near(Band[3], 0, 1e-6, 'inside: none outside');
  Near(Cut[0], 0, 1e-6, 'inside: deep inside not cut');
  Near(Cut[1], 1, 1e-6, 'inside: cut at the edge');
  (* the band never covers more than the layer leaves *)
  SetLength(A, 4);
  A[0] := 1; A[1] := 0.8; A[2] := 0.5; A[3] := 0;
  SetLength(Band, 4);
  SetLength(Cut, 4);
  Band[0] := 1; Band[1] := 1; Band[2] := 0.3; Band[3] := 1;
  Cut[0] := 0; Cut[1] := 0.5; Cut[2] := 1; Cut[3] := 0;
  FxStrokeKnockBand(Band, Cut, A);
  Near(Band[0], 0, 1e-6, 'no room under an uncut opaque layer');
  Near(Band[1], 0.6, 1e-6, 'room left by a half cut: 1 - 0.8 x 0.5');
  Near(Band[2], 0.3, 1e-6, 'a fully cut pixel keeps its band');
  Near(Band[3], 1, 1e-6, 'over nothing the band stays');
end;

(* a white opaque square with a 50 % black inside stroke over red: the
   stroke lands on the red, not on the white *)
procedure TestKnockComposite;
var
  Doc: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  R: TRaster;
  X, Y: Integer;
  P: TPixel;
begin
  WriteLn('-- stroke knockout composited');
  Doc := TImgDocument.Create(40, 40, MakePixel(255, 0, 0));
  try
    O := TImgObject.Create('Square', 20, 20);
    O.Left := 10;
    O.Top := 10;
    for Y := 0 to 19 do
      for X := 0 to 19 do O.Raster[X, Y] := MakePixel(255, 255, 255);
    Doc.AddObject(O);
    E := EnsureObjFx(O).AddNew(fxStroke);
    E.UseGlobal := False;
    E.Size := 3;
    E.Position := 1;
    E.Opacity := 50;
    E.Color := MakePixel(0, 0, 0);
    R := TRaster.Create(40, 40);
    try
      LayersComposite(Doc, R, IntRect(0, 0, 40, 40), False);
      P := R[11, 20];
      Check((Abs(P.R - 128) <= 2) and (P.G <= 2) and (P.B <= 2),
        Format('inside the stroke: half black over the red backdrop, got %d,%d,%d', [P.R, P.G, P.B]));
      P := R[20, 20];
      Check((P.R = 255) and (P.G = 255) and (P.B = 255), 'the layer inside the stroke stays white');
      P := R[5, 5];
      Check((P.R = 255) and (P.G = 0) and (P.B = 0), 'outside: the backdrop');
    finally
      R.Free;
    end;
  finally
    Doc.Free;
  end;
end;

(* ---- Classic gradients ---- *)

procedure Stop(var G: TFxGradient; I, Loc: Integer; R, Gr, B: Byte);
begin
  G.Stops[I].Loc := Loc;
  G.Stops[I].Mid := 50;
  G.Stops[I].Color := MakePixel(R, Gr, B);
end;

procedure TestClassic;
var
  G: TFxGradient;
  T: TFxSingleArray;
  U, Plain, Turned: Double;
  K: Integer;
begin
  WriteLn('-- Classic gradients: stops the colour turns back at');
  G.Name := '';
  G.Smooth := 100;
  G.Noise := False;
  SetLength(G.Alphas, 0);
  SetLength(G.Stops, 3);
  Stop(G, 0, 410, 11, 1, 184);
  Stop(G, 1, 2048, 253, 250, 3);
  Stop(G, 2, 3686, 11, 2, 170);
  Check(FxClassicTurn(G, 1), 'blue, yellow, blue: the yellow stop turns');
  Check(not FxClassicTurn(G, 0) and not FxClassicTurn(G, 2), 'end stops never turn');
  (* the plain bend at k = 1/2 *)
  for K := 0 to 4 do
  begin
    U := K / 4;
    Plain := 0.5 * U + 0.5 * U * U * (3 - 2 * U);
    Near(FxClassicBend(U, 0.5, False, False), Plain, 1e-9, Format('plain bend at %.2f', [U]));
  end;
  (* a turning end: tangent 0 *)
  Near(FxClassicBend(1, 0.5, False, True), 1, 1e-9, 'turning end reaches the stop');
  Near((FxClassicBend(1, 0.5, False, True) - FxClassicBend(0.999, 0.5, False, True)) / 0.001, 0, 0.01,
    'turning end: flat at the stop');
  Near(FxClassicBend(0.5, 0.5, False, True), 0.5625, 1e-9, 'the middle of the segment, h01 + m0 h10 = 0.5 + 0.5 / 8');
  Near(FxClassicBend(0.25, 0, True, True), 0.25, 1e-9, 'smoothness 0 stays linear even at a turn');
  (* in the table: the middle of the first segment is past the plain bend *)
  FxGradientTable(G, 'Gcls', 4096, T);
  K := (410 + 2048) div 2;
  Turned := T[K * 4];
  Plain := (11 + 0.5 * (253 - 11)) / 255;
  Check(Turned > Plain + 10 / 255, Format('the table rises faster towards the turning stop: %.3f vs %.3f', [Turned, Plain]));
  (* a monotone ramp keeps the plain bend *)
  Stop(G, 1, 2048, 128, 128, 128);
  Stop(G, 0, 0, 0, 0, 0);
  Stop(G, 2, 4096, 255, 255, 255);
  Check(not FxClassicTurn(G, 1), 'black, grey, white: no turn');
  FxGradientTable(G, 'Gcls', 4096, T);
  (* ---- comp13 ---- with more than two stops each channel follows the
     Catmull-Rom curve through the neighbouring stops (ImgComp13, after
     Patchy's MIT gradient_color; colormodes/4x4_16bit_grayscale.psd and
     4x4_32bit_grayscale.psd match Photoshop exactly with it): halfway
     from black to the grey stop, 0.5 (0 + 64 + 257 / 4 - 129 / 8) / 255 *)
  Near(T[1024 * 4], 56.0625 / 255, 1 / 255, 'monotone: the Catmull-Rom curve');
  (* ---- end comp13 ---- *)
  (* a sharp angle short of a reversal keeps it too *)
  Stop(G, 0, 0, 255, 0, 0);
  Stop(G, 1, 2048, 255, 252, 0);
  Stop(G, 2, 4096, 1, 180, 57);
  Check(not FxClassicTurn(G, 1), 'red, yellow, green: not a turn');
end;

(* ---- patterns ---- *)

procedure TestHalfTurn;
var
  Pat: TRaster;
  Col, Alpha: TFxSingleArray;
  X, Y, I: Integer;
  WR: TIntRect;
  Ok: Boolean;
  V, Want: Double;
begin
  WriteLn('-- patterns at a half turn, scaled up');
  Pat := TRaster.Create(10, 8);
  try
    for Y := 0 to 7 do
      for X := 0 to 9 do Pat[X, Y] := MakePixel(100, 150, 200, 255);
    WR := IntRect(0, 0, 30, 24);
    Check(not FxPatternHalfTurn(Pat, 2, 90, 0, 0, WR, Col, Alpha), 'a quarter turn is left to the old sampling');
    Check(not FxPatternHalfTurn(Pat, 1, 180, 0, 0, WR, Col, Alpha), 'unscaled: left to the old sampling');
    Check(not FxPatternHalfTurn(Pat, 0.5, 180, 0, 0, WR, Col, Alpha), 'scaled down: left to the old sampling');
    Check(FxPatternHalfTurn(Pat, 2, 180, 0, 0, WR, Col, Alpha), 'a half turn at 200 %');
    Check(FxPatternHalfTurn(Pat, 1.5, -180, 0, 0, WR, Col, Alpha), '-180 is a half turn too');
    FxPatternHalfTurn(Pat, 2, 180, 0, 0, WR, Col, Alpha);
    Ok := True;
    for I := 0 to 30 * 24 - 1 do
      if (Abs(Col[I * 3] - 100 / 255) > 1e-5) or (Abs(Col[I * 3 + 2] - 200 / 255) > 1e-5) or
        (Abs(Alpha[I] - 1) > 1e-5) then Ok := False;
    Check(Ok, 'a flat tile stays flat (the weights sum to 1)');
    (* one bright texel: column 3 of row 2 *)
    for Y := 0 to 7 do
      for X := 0 to 9 do Pat[X, Y] := MakePixel(0, 0, 0, 255);
    for Y := 0 to 7 do Pat[3, Y] := MakePixel(255, 0, 0, 255);
    FxPatternHalfTurn(Pat, 2, 180, 0, 0, WR, Col, Alpha);
    (* output column x reads scaled column k = 19 - x; its source is
       (k + 0.5) / 2 - 0.5: k = 7 (x = 12) -> 3.25, the bright texel at
       distance 1/4; k = 8 (x = 11) -> 3.75, at 3/4; k = 9 (x = 10) ->
       4.25, at 5/4 (a negative lobe) *)
    Want := 0.7778 + 0.3178 - 0.0337 - 0.0637;
    Near(Col[12 * 3 + 2 * 30 * 3], 0.7778 / Want, 2e-3, 'k = 7: the measured weight at distance 1/4');
    Near(Col[11 * 3 + 2 * 30 * 3], 0.3178 / Want, 2e-3, 'k = 8: the measured weight at distance 3/4');
    V := Col[10 * 3 + 2 * 30 * 3];
    Check(V <= 1e-6, 'k = 9: the texel at distance 5/4 has a negative weight, clamped to 0');
    (* the seam: the first row of each turned tile is the clamped row -1 *)
    for Y := 0 to 7 do
      for X := 0 to 9 do Pat[X, Y] := MakePixel(Y * 30, 0, 0, 255);
    FxPatternHalfTurn(Pat, 2, 180, 0, 0, WR, Col, Alpha);
    (* row y reads k = (16 - 2) - (y - 1) mod 16: y = 16 -> k = -1, y = 15 -> k = 0 *)
    Near(Col[16 * 30 * 3], Col[15 * 30 * 3], 2e-2, 'the seam row repeats the clamped edge');
    Check(Col[17 * 30 * 3] > Col[16 * 30 * 3] + 0.3, 'the row after the seam starts the next tile from the far edge');
  finally
    Pat.Free;
  end;
end;

(* ---- a shape's own density and feather over its stroke ---- *)

procedure TestShapeStrokeMask;
var
  D: TImgDocument;
  O: TImgObject;
  St: TShapeStyle;
  V: TVecShape;
  P, Q: TPixel;

  function OPx(X, Y: Integer): TPixel;
  begin
    if (X - O.Left >= 0) and (Y - O.Top >= 0) and (X - O.Left < O.Raster.Width) and (Y - O.Top < O.Raster.Height) then
      OPx := O.Raster[X - O.Left, Y - O.Top]
    else
      OPx := MakePixel(0, 0, 0, 0);
  end;

begin
  WriteLn('-- a shape''s own density and feather over its stroke');
  D := TImgDocument.Create(80, 60, MakePixel(255, 255, 255));
  try
    St := DefaultShapeStyle(MakePixel(200, 30, 30));
    try
      St.StrokeOn := True;
      St.Width := 4;
      St.Align := 2;
      St.Stroke.Color := MakePixel(0, 0, 255);
      O := NewShapeLayer(D, VecRectPath(20, 15, 60, 45), St, 'S');
    finally
      St.Free;
    end;
    P := OPx(18, 30);
    Check((P.A = 255) and (P.B >= 250) and (P.R <= 5), 'plain: the outside stroke opaque blue');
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
    P := OPx(18, 30);
    Check((P.A = 255) and (P.B >= 250), 'density: the stroke is inside the mask, opaque, got ' + IntToStr(P.A));
    Q := OPx(5, 5);
    (* pat11: Photoshop shows the stroke's paint past the shape (Patchy
       photoshop-shape-density-stroke), not the fill's *)
    Check(Abs(Q.A - 127) <= 1, 'density 128: past the shape the stroke at half, got ' + IntToStr(Q.A));
    Check((Q.B = 255) and (Q.R = 0), 'past the shape: the stroke colour');
    V := ObjVecShape(O);
    V.VDensity := 255;
    V.VFeather := 3;
    St := ShapeStyleOf(D, O);
    try
      ApplyShapeStyle(D, O, St);
    finally
      St.Free;
    end;
    P := OPx(16, 30);
    Check((P.A > 20) and (P.A < 235), 'feather: the stroke''s outer edge is soft, got ' + IntToStr(P.A));
    P := OPx(18, 30);
    Check((P.B >= 200) and (P.R <= 40), 'feather: the stroke keeps its colour, got ' + IntToStr(P.B));
    P := OPx(8, 30);
    Check(P.A <= 8, 'feather: well past the stroke clear, got ' + IntToStr(P.A));
    P := OPx(40, 30);
    Check(P.A = 255, 'feather: inside opaque');
  finally
    D.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestSharedCells;
    TestKnock;
    TestKnockComposite;
    TestClassic;
    TestHalfTurn;
    TestShapeStrokeMask;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestShapeStroke: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
