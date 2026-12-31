unit ImgVecFill;

(*
  FMXPaint - fill and shape layers drawn from their path and fill.

  Photoshop may store a fill layer (solid colour, gradient, pattern) or a
  shape layer (the same with a vector path, and maybe its own stroke)
  without pixels: it draws them from their data. So does this unit, when
  such a layer is read (ImgPsd), into the object's pixels (8 and 16 bit);
  pixels Photoshop did store are kept as they are.

  - Area: the path's exact area coverage (ImgPsdVector.VecCoverage: shape
    operations, even-odd components, the vector mask's invert flag); the
    whole canvas for a fill layer without a path (or with a disabled one).
  - Fill ('SoCo' / 'GdFl' / 'PtFl', or 'vscg' for a shape with a stroke):
    read as a colour / gradient / pattern overlay (ImgLayerFxPsd) and
    painted by the overlays' own code (ImgLayerFx): the gradient laid out
    on the path's box (aligned) or the canvas, the pattern tiled from the
    layer's reference point (linked) or the document origin, plus its
    phase. 'fillEnabled' off in 'vstk': no fill.
  - The shape's own stroke ('vstk' strokeStyle): the flattened path
    stroked with the stroke's width, caps, joins, miter limit and dashes
    by ImgSvgRaster's stroker (polygons, rasterised by area); an inside
    stroke is the stroke of twice the width inside the path's coverage, an
    outside one outside it; its content (colour / gradient / pattern) at
    its opacity, over the fill.

  The path is attached again at the object's new position afterwards, so
  it keeps describing the pixels (layer effects follow it).

  RenderVecFill draws an object from a path, a fill and a stroke; it can
  re-render a shape after its path or fill was edited (no UI does that
  yet: the PSD keeps the blocks, the object keeps the path).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgPsdVector;

type
  TVecFillPlane = record
    Col: TFxSingleArray;    (* R, G, B 0..1 per pixel *)
    Alpha: TFxSingleArray;  (* 0..1 per pixel *)
  end;

(* the colour of effect E (colour / gradient / pattern overlay) over WR:
   Box is the gradient's box, (AX, AY) the pattern's anchor *)
procedure VecContentPlane(E: TLayerEffect; const Box, WR: TIntRect; AX, AY: Double;
  out P: TVecFillPlane);
(* coverage (0..1) over WR of the stroke of V's path (origin OX, OY) with
   V.Stroke's width, alignment, caps, joins, miter limit; Dashes in stroke
   widths (empty: solid) *)
procedure VecStrokePlane(V: TVecShape; OX, OY: Double; const WR: TIntRect;
  const Dashes: TFxSingleArray; DashOffset: Double; out C: TFxSingleArray);
(* draws O from V (origin OX, OY; nil = the whole canvas) filled by Fill
   (nil = no fill) and stroked by Stroke (nil = no stroke) inside Canvas;
   the object's pixels (and 16-bit companion when Hi) are replaced and it
   moves to the drawn area. GradBox: the box a gradient is laid out on
   (empty: the path's bounds, or Canvas without a path); PatAX / PatAY:
   the patterns' anchor. Linear:
   the colours are linear light (a 32-bit file), sRGB-encoded as the
   file's pixels are when read. True when some pixels are partly
   covered (antialiased edges, soft gradients). *)
function RenderVecFill(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi, Linear: Boolean): Boolean;
(* ---- a clipping base's own stroke ----
   Photoshop draws a shape's own stroke over the layers clipped to it. The
   stroke's colour and share of every pixel are kept with the path (built
   by VecClipStrokesPrepare, before rendering starts); the compositors
   paint it over the clipped layers. Seed / Base: the clipping group's
   colour and the base's own pixels (the same place, SL / ST in the
   document). *)
function VecClipStrokeOf(O: TImgObject): TObject;
procedure VecClipStrokesPrepare(Doc: TImgDocument);
procedure VecClipStroke8(O: TImgObject; Seed, Base: TRaster; SL, ST: Integer);
procedure VecClipStroke16(O: TImgObject; Seed, Base: TRaster16; SL, ST: Integer);
procedure ClipStroke16Obj(O: TImgObject; Seed, Base: TObject; SL, ST: Integer);
(* the same stroke for the layer effects: colour / gradient / pattern
   overlays cover the fill, not the shape's own stroke (Photoshop). Its
   share of the object's pixels over WR (Shape: their alpha 0..1) and its
   colour (R G B interleaved); False when the object has none *)
function VecOwnStrokeShare(O: TImgObject; const WR: TIntRect; const Shape: TFxSingleArray;
  out Cov, Col: TFxSingleArray): Boolean;

(* ---- shapemask ---- V is a shape's own path (not a vector mask) with a
   density below full or a feather: RenderVecFill draws the fill through
   its feathered coverage, d * v + (1 - d) (the fill shows past the path at
   1 - d, over the canvas) *)
function ShapePathHasFx(V: TVecShape): Boolean;
(* ---- end shapemask ---- *)

(* ImgPsd: a fill or shape layer read without pixels; False when it cannot
   be drawn (the reason is named then) *)
function PsdVecFillDraw(Doc: TImgDocument; O: TImgObject; const Keep, GlobalKeep, FxBlocks: TBytes;
  DocW, DocH: Integer; Hi, Linear: Boolean; Mode: Integer; var Reasons: string): Boolean;

(* ---- pat11 ---- tests: draw every fill and shape layer read from a PSD
   from its path and fill, even when Photoshop stored its pixels (to
   compare our drawing with Photoshop's) *)
var
  PsdVecFillRedrawAll: Boolean = False;
(* ---- end pat11 ---- *)

implementation

uses
  ImgSvgRaster, ImgLayerFxPsd, ImgPsdLayers, ImgVecMask,
  ImgCmykFill, (* cmyk12 *)
  ImgLabFill, (* lab13 *)
  ImgLabFillX; (* lab14 *)

procedure VecContentPlane(E: TLayerEffect; const Box, WR: TIntRect; AX, AY: Double;
  out P: TVecFillPlane);
var
  N, I: Integer;
begin
  N := RectWidth(WR) * RectHeight(WR);
  case E.Kind of
    fxGradientOverlay: FxGradientPlane(E, Box, WR, P.Col, P.Alpha);
    fxPatternOverlay:
      if E.Pattern <> nil then FxPatternPlane(E, AX, AY, WR, P.Col, P.Alpha)
      else
      begin
        SetLength(P.Col, N * 3);
        SetLength(P.Alpha, N);
        for I := 0 to N - 1 do
        begin
          P.Col[I * 3] := 0;
          P.Col[I * 3 + 1] := 0;
          P.Col[I * 3 + 2] := 0;
          P.Alpha[I] := 0;
        end;
      end;
  else
    SetLength(P.Col, N * 3);
    SetLength(P.Alpha, N);
    for I := 0 to N - 1 do
    begin
      P.Col[I * 3] := E.Color.R / 255;
      P.Col[I * 3 + 1] := E.Color.G / 255;
      P.Col[I * 3 + 2] := E.Color.B / 255;
      P.Alpha[I] := 1;
    end;
  end;
end;

{ ---- the stroke ---- }

(* the outline of a path of several subpaths: the pieces of its boundary
   (where the shape operations leave inside on one side only) chained into
   polylines, in document coordinates; every vertex is a corner *)
function BoundaryPolys(V: TVecShape; OX, OY: Double): TPolyPath;
const
  Eps = 1e-6;
var
  B: TVecSegArray;
  Used: TVecBoolArray;
  N, I, J, K, Start: Integer;
  CX, CY, SX, SY: Double;
  Found: Boolean;
  function Near(X0, Y0, X1, Y1: Double): Boolean;
  begin
    Near := (Abs(X0 - X1) < Eps) and (Abs(Y0 - Y1) < Eps);
  end;
begin
  Result := TPolyPath.Create;
  B := V.Boundary;
  N := Length(B);
  SetLength(Used, N);
  for I := 0 to N - 1 do Used[I] := False;
  Start := 0;
  while Start < N do
  begin
    if Used[Start] then
    begin
      Inc(Start);
      Continue;
    end;
    Used[Start] := True;
    SX := B[Start].X0;
    SY := B[Start].Y0;
    Result.MoveTo(SX + OX, SY + OY);
    CX := B[Start].X1;
    CY := B[Start].Y1;
    Result.LineTo(CX + OX, CY + OY);
    I := Start;
    repeat
      if Near(CX, CY, SX, SY) then Break;
      Found := False;
      (* the next piece, most often the following one *)
      for K := 0 to N - 1 do
      begin
        J := (I + 1 + K) mod N;
        if Used[J] then Continue;
        if Near(B[J].X0, B[J].Y0, CX, CY) then
        begin
          CX := B[J].X1;
          CY := B[J].Y1;
        end
        else if Near(B[J].X1, B[J].Y1, CX, CY) then
        begin
          CX := B[J].X0;
          CY := B[J].Y0;
        end
        else
          Continue;
        Used[J] := True;
        I := J;
        Result.LineTo(CX + OX, CY + OY);
        Found := True;
        Break;
      end;
    until not Found;
    if Near(CX, CY, SX, SY) then Result.Close;
  end;
end;

(* the path flattened as polylines in document coordinates; anchors are
   corners. A path of several subpaths: its outline (BoundaryPolys). *)
function PathPolys(V: TVecShape; OX, OY: Double): TPolyPath;
var
  S, K, N, J, M, Steps: Integer;
  A, B: TVecKnot;
  T, MT, L, X, Y: Double;
begin
  if Length(V.Subpaths) > 1 then
  begin
    Result := BoundaryPolys(V, OX, OY);
    Exit;
  end;
  Result := TPolyPath.Create;
  for S := 0 to High(V.Subpaths) do
  begin
    N := Length(V.Subpaths[S].Knots);
    if N < 1 then Continue;
    A := V.Subpaths[S].Knots[0];
    Result.MoveTo(A.X + OX, A.Y + OY);
    if V.Subpaths[S].Closed then K := N else K := N - 1;
    for J := 0 to K - 1 do
    begin
      A := V.Subpaths[S].Knots[J];
      B := V.Subpaths[S].Knots[(J + 1) mod N];
      L := Hypot(A.OutX - A.X, A.OutY - A.Y) + Hypot(B.InX - A.OutX, B.InY - A.OutY) +
        Hypot(B.X - B.InX, B.Y - B.InY);
      if (Abs(A.OutX - A.X) + Abs(A.OutY - A.Y) + Abs(B.InX - B.X) + Abs(B.InY - B.Y)) < 1e-9 then
        Steps := 1
      else
        Steps := EnsureRange(Ceil(Sqrt(L / VecFlatTol) / 2), 1, 1000);
      for M := 1 to Steps do
      begin
        T := M / Steps;
        MT := 1 - T;
        X := MT * MT * MT * A.X + 3 * MT * MT * T * A.OutX + 3 * MT * T * T * B.InX + T * T * T * B.X;
        Y := MT * MT * MT * A.Y + 3 * MT * MT * T * A.OutY + 3 * MT * T * T * B.InY + T * T * T * B.Y;
        Result.LineTo(X + OX, Y + OY, M = Steps);
      end;
    end;
    if V.Subpaths[S].Closed then Result.Close;
  end;
end;

procedure VecStrokePlane(V: TVecShape; OX, OY: Double; const WR: TIntRect;
  const Dashes: TFxSingleArray; DashOffset: Double; out C: TFxSingleArray);
var
  W, H, I, X, Y, NX, NY: Integer;
  P, S: TPolyPath;
  St: TStrokeStyle;
  M: TAlphaMask;
  Cov: TVecSingleArray;
begin
  W := RectWidth(WR);
  H := RectHeight(WR);
  SetLength(C, Max(W * H, 0));
  for I := 0 to High(C) do C[I] := 0;
  if (W <= 0) or (H <= 0) or (V.Stroke.Width <= 0) then Exit;
  St.Width := V.Stroke.Width;
  if V.Stroke.Align <> 1 then St.Width := 2 * V.Stroke.Width;
  case V.Stroke.Join of
    1: St.Join := ljRound;
    2: St.Join := ljBevel;
  else
    St.Join := ljMiter;
  end;
  case V.Stroke.Cap of
    1: St.Cap := lcRound;
    2: St.Cap := lcSquare;
  else
    St.Cap := lcButt;
  end;
  (* the miter limit as a ratio of the width (as SVG) *)
  St.MiterLimit := Max(1, V.Stroke.MiterLimit);
  SetLength(St.Dashes, Length(Dashes));
  for I := 0 to High(Dashes) do St.Dashes[I] := Max(0, Dashes[I]) * V.Stroke.Width;
  St.DashOffset := DashOffset * V.Stroke.Width;
  P := PathPolys(V, OX - WR.Left, OY - WR.Top);
  try
    S := StrokePolyPath(P, St, 0.05);
    try
      RasterizePoly(S, W, H, False, M);
    finally
      S.Free;
    end;
  finally
    P.Free;
  end;
  for Y := 0 to M.H - 1 do
  begin
    NY := Y + M.Y0;
    if (NY < 0) or (NY >= H) then Continue;
    for X := 0 to M.W - 1 do
    begin
      NX := X + M.X0;
      if (NX < 0) or (NX >= W) then Continue;
      C[NY * W + NX] := M.Data[Y * M.W + X] / 255;
    end;
  end;
  (* a sided stroke: the doubled pen on its side of the path *)
  if V.Stroke.Align <> 1 then
  begin
    SetLength(Cov, W * H);
    VecCoverage(V, OX, OY, WR, Cov);
    for I := 0 to W * H - 1 do
      if V.Stroke.Align = 0 then C[I] := C[I] * Cov[I] else C[I] := C[I] * (1 - Cov[I]);
  end;
end;

{ ---- drawing ---- }

function PathBox(V: TVecShape; OX, OY: Integer; out B: TIntRect): Boolean;
var
  X0, Y0, X1, Y1: Double;
begin
  Result := (V <> nil) and V.Bounds(X0, Y0, X1, Y1);
  if Result then
    B := IntRect(Floor(X0 + OX + 1e-4), Floor(Y0 + OY + 1e-4), Ceil(X1 + OX - 1e-4), Ceil(Y1 + OY - 1e-4));
end;

function LinToSrgb(V: Double): Double;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if V <= 0.0031308 then Result := 12.92 * V
  else Result := 1.055 * Power(V, 1 / 2.4) - 0.055;
end;

(* ---- shapemask ---- the density and feather of a shape's own path
   (Photoshop's vector mask density / feather of a shape layer) *)
function ShapePathHasFx(V: TVecShape): Boolean;
begin
  Result := (V <> nil) and not V.IsMask and ((V.VDensity < 255) or (V.VFeather > 0));
end;

procedure ShapePathCoverage(V: TVecShape; OX, OY: Integer; const WR: TIntRect; var Cov: TVecSingleArray);
var
  N, GW, GH, X, Y: Integer;
  GR: TIntRect;
  G: TVecSingleArray;
  Outside, D: Double;
begin
  (* the coverage over WR grown by the feather's reach (the path past the
     canvas still feathers in), feathered as a vector mask is
     (ImgVecMask.VecFeather), then the density: d * v + (1 - d) *)
  if V.VFeather > 0 then N := 3 * Ceil(V.VFeather) + 1 else N := 0;
  GR := IntRect(WR.Left - N, WR.Top - N, WR.Right + N, WR.Bottom + N);
  GW := RectWidth(GR);
  GH := RectHeight(GR);
  SetLength(G, GW * GH);
  VecCoverage(V, OX, OY, GR, G);
  if V.Invert then Outside := 1 else Outside := 0;
  if V.VFeather > 0 then VecFeather(G, GW, GH, V.VFeather, Outside);
  D := V.VDensity / 255;
  for Y := 0 to RectHeight(WR) - 1 do
    for X := 0 to RectWidth(WR) - 1 do
      Cov[Y * RectWidth(WR) + X] := D * EnsureRange(G[(Y + N) * GW + X + N], 0, 1) + (1 - D);
end;
(* ---- end shapemask ---- *)

(* ---- shapestroke ---- the path's density and feather with a stroke:
   they are the layer's vector mask parameters, so they act on what the
   layer draws, the stroke too. The mask is the shape the layer covers
   (its fill's path and its stroke, U = F + S - overlap) feathered as a
   vector mask is, then d * v + (1 - d) *)
procedure ShapeStrokeMask(V: TVecShape; OX, OY: Integer; const WR: TIntRect;
  const Dashes: TFxSingleArray; DashOffset: Double; HasFill: Boolean; var M: TVecSingleArray);
var
  N, GW, GH, X, Y, I: Integer;
  GR: TIntRect;
  G: TVecSingleArray;
  SC: TFxSingleArray;
  Fc, Sk, Ov, D: Double;
begin
  if V.VFeather > 0 then N := 3 * Ceil(V.VFeather) + 1 else N := 0;
  GR := IntRect(WR.Left - N, WR.Top - N, WR.Right + N, WR.Bottom + N);
  GW := RectWidth(GR);
  GH := RectHeight(GR);
  SetLength(G, GW * GH);
  VecCoverage(V, OX, OY, GR, G);
  VecStrokePlane(V, OX, OY, GR, Dashes, DashOffset, SC);
  for I := 0 to GW * GH - 1 do
  begin
    if HasFill then Fc := EnsureRange(G[I], 0, 1) else Fc := 0;
    Sk := SC[I];
    if V.Stroke.Align = 2 then Ov := Max(0, Fc + Sk - 1)
    else if V.Stroke.Align = 0 then Ov := Min(Fc, Sk)
    else Ov := Fc * Sk;
    G[I] := EnsureRange(Fc + Sk - Ov, 0, 1);
  end;
  if V.VFeather > 0 then VecFeather(G, GW, GH, V.VFeather, 0);
  D := V.VDensity / 255;
  SetLength(M, RectWidth(WR) * RectHeight(WR));
  for Y := 0 to RectHeight(WR) - 1 do
    for X := 0 to RectWidth(WR) - 1 do
      M[Y * RectWidth(WR) + X] := D * EnsureRange(G[(Y + N) * GW + X + N], 0, 1) + (1 - D);
end;
(* ---- end shapestroke ---- *)

function RenderVecFill(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi, Linear: Boolean): Boolean;
var
  WR, PB, Box, SB: TIntRect;
  W, H, I, X, Y, Reach: Integer;
  Cov: TVecSingleArray;
  SC: TFxSingleArray;
  FP, SP: TVecFillPlane;
  HasPath: Boolean;
  ShFx: Boolean; (* shapemask *)
  ShReach: Integer; (* shapemask *)
  SkMask: TVecSingleArray; (* shapestroke *)
  SkFx: Boolean; (* shapestroke *)
  SkDens: Boolean; (* pat11 *)
  Ug: Double; (* shapestroke *)
  Af, As_, A, R, G, B, Fc, Sk, Ov: Double;
  Px: PPixel;
  H16: TRaster16;
  Q: PPixel16;
begin
  Result := False;
  HasPath := (V <> nil) and not V.Disabled;
  (* ---- shapemask ---- the shape's own path with a density below full
     (the fill shows past the path: the whole canvas) or a feather *)
  ShFx := HasPath and ShapePathHasFx(V);
  ShReach := 0;
  if ShFx and (V.VFeather > 0) then ShReach := 3 * Ceil(V.VFeather) + 1;
  (* ---- end shapemask ---- *)
  if HasPath and PathBox(V, OX, OY, PB) and not V.Invert and not (ShFx and (V.VDensity < 255)) then
  begin
    Reach := 0;
    if Stroke <> nil then Reach := Ceil(V.Stroke.Width * Min(100, Max(1, V.Stroke.MiterLimit))) + 2;
    Reach := Max(Reach, ShReach); (* shapemask *)
    WR := IntersectIntRect(IntRect(PB.Left - Reach, PB.Top - Reach, PB.Right + Reach, PB.Bottom + Reach), Canvas);
  end
  else
  begin
    WR := Canvas;
    if not PathBox(V, OX, OY, PB) then PB := Canvas;
  end;
  W := RectWidth(WR);
  H := RectHeight(WR);
  if (W <= 0) or (H <= 0) then
  begin
    O.Raster.SetSize(1, 1);
    O.Raster.Clear(clTransparentPx);
    FreeAndNil(O.Hi);
    Exit;
  end;
  (* the area *)
  SetLength(Cov, W * H);
  (* ---- shapestroke ---- with a stroke (not inverted) the mask covers
     both: the path's own coverage here, the mask over the result *)
  SkFx := ShFx and (Stroke <> nil) and not V.Invert and (V.Stroke.Width > 0);
  (* ---- pat11 ---- *)
  SkDens := SkFx and (V.VFeather <= 0);
  if SkDens then
  begin
    SkFx := False;
    VecCoverage(V, OX, OY, WR, Cov);
  end
  else
  (* ---- end pat11 ---- *)
  if SkFx then
  begin
    VecCoverage(V, OX, OY, WR, Cov);
    ShapeStrokeMask(V, OX, OY, WR, Dashes, DashOffset, Fill <> nil, SkMask);
  end
  else
  (* ---- end shapestroke ---- *)
  if ShFx then ShapePathCoverage(V, OX, OY, WR, Cov) (* shapemask *)
  else if HasPath then VecCoverage(V, OX, OY, WR, Cov)
  else
    for I := 0 to W * H - 1 do Cov[I] := 1;
  (* the fill *)
  if Fill <> nil then
  begin
    if not RectIsEmpty(GradBox) then Box := GradBox
    else if HasPath then Box := PB
    else Box := Canvas;
    VecContentPlane(Fill, Box, WR, PatAX, PatAY, FP);
  end;
  (* the stroke *)
  if Stroke <> nil then
  begin
    VecStrokePlane(V, OX, OY, WR, Dashes, DashOffset, SC);
    SB := PB;
    if V.Stroke.Align = 2 then
      SB := IntRect(PB.Left - Round(V.Stroke.Width), PB.Top - Round(V.Stroke.Width),
        PB.Right + Round(V.Stroke.Width), PB.Bottom + Round(V.Stroke.Width))
    else if V.Stroke.Align = 1 then
      SB := IntRect(PB.Left - Round(V.Stroke.Width / 2), PB.Top - Round(V.Stroke.Width / 2),
        PB.Right + Round(V.Stroke.Width / 2), PB.Bottom + Round(V.Stroke.Width / 2));
    if not Stroke.Align then SB := Canvas;
    VecContentPlane(Stroke, SB, WR, PatAX, PatAY, SP);
  end;
  O.Raster.SetSize(W, H);
  (* ---- cmyk13 ---- the layer drawn in a new place: its mask stays where
     it is (a layer without pixels, its mask in document coordinates:
     TwelveMonkeys fruit-cmyk-MeSa) *)
  if O.LayerMask <> nil then O.LayerMask.SyncToOwner(O);
  O.Left := WR.Left;
  O.Top := WR.Top;
  if O.LayerMask <> nil then
  begin
    O.LayerMask.OwnerLeft := O.Left;
    O.LayerMask.OwnerTop := O.Top;
  end;
  (* ---- end cmyk13 ---- *)
  H16 := nil;
  if Hi then H16 := TRaster16.Create(W, H);
  try
    for Y := 0 to H - 1 do
    begin
      Px := O.Raster.PixelPtr(0, Y);
      if H16 <> nil then Q := H16.PixelPtr(0, Y) else Q := nil;
      for X := 0 to W - 1 do
      begin
        I := Y * W + X;
        R := 0;
        G := 0;
        B := 0;
        A := 0;
        (* the pixel's parts: covered by the stroke (Sk), by the fill
           (Fc), and by both (Ov). An inside stroke lies on the fill, an
           outside one beside it; a centred one, both: its parts on and
           beside the fill are taken as independent there *)
        if Fill <> nil then Fc := Cov[I] else Fc := 0;
        if Stroke <> nil then Sk := SC[I] else Sk := 0;
        (* ---- pat11 ---- density without feather, with a stroke: the stroke's
           paint shows past it at 1 - d, over the fill's own path
           (Patchy photoshop-shape-density-stroke) *)
        if SkDens then Sk := Sk + (1 - Sk) * (1 - V.VDensity / 255);
        (* ---- end pat11 ---- *)
        if Stroke = nil then Ov := 0
        else if V.Stroke.Align = 2 then Ov := Max(0, Fc + Sk - 1)
        else if V.Stroke.Align = 0 then Ov := Min(Fc, Sk)
        else Ov := Fc * Sk;
        if Fill <> nil then
        begin
          Af := FP.Alpha[I] * (Fc - Ov);
          R := FP.Col[I * 3] * Af;
          G := FP.Col[I * 3 + 1] * Af;
          B := FP.Col[I * 3 + 2] * Af;
          A := Af;
        end;
        if Stroke <> nil then
        begin
          As_ := SP.Alpha[I] * EnsureRange(Stroke.Opacity / 100, 0, 1);
          (* under the stroke, where it is not opaque: the fill *)
          if Fill <> nil then
          begin
            Af := FP.Alpha[I] * Ov * (1 - As_);
            R := R + FP.Col[I * 3] * Af;
            G := G + FP.Col[I * 3 + 1] * Af;
            B := B + FP.Col[I * 3 + 2] * Af;
            A := A + Af;
          end;
          As_ := As_ * Sk;
          R := R + SP.Col[I * 3] * As_;
          G := G + SP.Col[I * 3 + 1] * As_;
          B := B + SP.Col[I * 3 + 2] * As_;
          A := A + As_;
        end;
        (* ---- shapestroke ---- through the mask: what the layer draws
           where its shape covers, its fill's paint past it *)
        if SkFx then
        begin
          Ug := Fc + Sk - Ov;
          if Ug > 1e-6 then
          begin
            R := R / Ug;
            G := G / Ug;
            B := B / Ug;
            A := A / Ug;
          end
          else if Fill <> nil then
          begin
            A := FP.Alpha[I];
            R := FP.Col[I * 3] * A;
            G := FP.Col[I * 3 + 1] * A;
            B := FP.Col[I * 3 + 2] * A;
          end;
          R := R * SkMask[I];
          G := G * SkMask[I];
          B := B * SkMask[I];
          A := A * SkMask[I];
        end;
        (* ---- end shapestroke ---- *)
        if A > 1e-9 then
        begin
          R := R / A;
          G := G / A;
          B := B / A;
        end;
        if (A > 1e-4) and (A < 1 - 1e-4) then Result := True;
        if Linear then
        begin
          R := LinToSrgb(R);
          G := LinToSrgb(G);
          B := LinToSrgb(B);
        end;
        if H16 <> nil then
        begin
          Q^.R := ClampD65535(R * 65535);
          Q^.G := ClampD65535(G * 65535);
          Q^.B := ClampD65535(B * 65535);
          Q^.A := ClampD65535(A * 65535);
          Inc(Q);
        end;
        Px^.R := ClampF255(R * 255);
        Px^.G := ClampF255(G * 255);
        Px^.B := ClampF255(B * 255);
        Px^.A := ClampF255(A * 255);
        Inc(Px);
      end;
    end;
    FreeAndNil(O.Hi);
    if H16 <> nil then
    begin
      O.Hi := H16;
      H16 := nil;
      HiUpdateProxy(O);
    end;
  finally
    H16.Free;
  end;
end;

{ ---- a clipping base's own stroke ---- }

type
  TClipStroke = class
  public
    Area: TIntRect;      (* document *)
    Px: TRaster;         (* the stroke's colour; alpha: its share 0..255 *)
    destructor Destroy; override;
  end;

destructor TClipStroke.Destroy;
begin
  Px.Free;
  inherited;
end;

var
  CSLock: TMultiReadExclusiveWriteSynchronizer;

function ClipStrokeKey(O: TImgObject; V: TVecShape): string;
begin
  Result := Format('%d,%d,%d,%d,%s,%d', [O.Left, O.Top, O.Raster.Width, O.Raster.Height,
    IntToHex(Int64(VecPixelSig(O)), 16), Length(O.PsdKeep)]);
end;

function BuildClipStroke(Doc: TImgDocument; O: TImgObject; V: TVecShape): TClipStroke;
var
  E: TLayerEffect;
  Dashes: TFxSingleArray;
  DashOfs, Op, Ac: Double;
  WR, PB, SB: TIntRect;
  SC: TFxSingleArray;
  SP: TVecFillPlane;
  W, H, I: Integer;
  P: PPixel;
begin
  Result := nil;
  E := PsdStrokeContentEffect(Doc, O.PsdKeep, Doc.PsdGlobalKeep);
  if E = nil then Exit;
  try
    PsdStrokeDashes(O.PsdKeep, Dashes, DashOfs);
    WR := O.DocRect;
    W := RectWidth(WR);
    H := RectHeight(WR);
    if (W <= 0) or (H <= 0) then Exit;
    VecStrokePlane(V, O.Left, O.Top, WR, Dashes, DashOfs, SC);
    if not PathBox(V, O.Left, O.Top, PB) then PB := WR;
    SB := PB;
    if V.Stroke.Align = 2 then
      SB := IntRect(PB.Left - Round(V.Stroke.Width), PB.Top - Round(V.Stroke.Width),
        PB.Right + Round(V.Stroke.Width), PB.Bottom + Round(V.Stroke.Width))
    else if V.Stroke.Align = 1 then
      SB := IntRect(PB.Left - Round(V.Stroke.Width / 2), PB.Top - Round(V.Stroke.Width / 2),
        PB.Right + Round(V.Stroke.Width / 2), PB.Bottom + Round(V.Stroke.Width / 2));
    VecContentPlane(E, SB, WR, 0, 0, SP);
    Op := EnsureRange(E.Opacity / 100, 0, 1);
    Result := TClipStroke.Create;
    Result.Area := WR;
    Result.Px := TRaster.Create(W, H);
    P := Result.Px.PixelPtr(0, 0);
    for I := 0 to W * H - 1 do
    begin
      Ac := SC[I] * SP.Alpha[I] * Op;
      P^.R := ClampF255(SP.Col[I * 3] * 255);
      P^.G := ClampF255(SP.Col[I * 3 + 1] * 255);
      P^.B := ClampF255(SP.Col[I * 3 + 2] * 255);
      P^.A := ClampF255(Ac * 255);
      Inc(P);
    end;
  finally
    E.Free;
  end;
end;

function HasOverlay(O: TImgObject): Boolean;
var
  Fx: TLayerFx;
  J: Integer;
begin
  Result := False;
  Fx := ObjFx(O);
  if Fx = nil then Exit;
  for J := 0 to Fx.Count - 1 do
    if Fx[J].Enabled and (Fx[J].Kind in [fxColorOverlay, fxGradientOverlay, fxPatternOverlay]) then
    begin
      Result := True;
      Exit;
    end;
end;

(* the object is a clipping base, or has overlays, and its own stroke *)
function ClipStrokeBase(Doc: TImgDocument; I: Integer; out V: TVecShape): Boolean;
var
  J: Integer;
begin
  Result := False;
  V := ObjVecShape(Doc[I]);
  if (V = nil) or V.IsMask or not VecHasStroke(V) or (Length(Doc[I].PsdKeep) = 0) or
    not Doc[I].Visible then Exit;
  J := I + 1;
  Result := ((J < Doc.Count) and Doc[J].Clipped) or HasOverlay(Doc[I]);
end;

procedure VecClipStrokesPrepare(Doc: TImgDocument);
var
  I: Integer;
  V: TVecShape;
  Key: string;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    if not ClipStrokeBase(Doc, I, V) then Continue;
    Key := ClipStrokeKey(Doc[I], V);
    CSLock.BeginWrite;
    try
      if (V.StrokeKey <> Key) then
      begin
        FreeAndNil(V.StrokeCache);
        V.StrokeCache := BuildClipStroke(Doc, Doc[I], V);
        V.StrokeKey := Key;
      end;
    finally
      CSLock.EndWrite;
    end;
  end;
end;

function VecClipStrokeOf(O: TImgObject): TObject;
var
  V: TVecShape;
begin
  Result := nil;
  V := ObjVecShape(O);
  if (V = nil) or (V.StrokeCache = nil) then Exit;
  if V.StrokeKey <> ClipStrokeKey(O, V) then Exit;
  Result := V.StrokeCache;
end;

procedure VecClipStroke8(O: TImgObject; Seed, Base: TRaster; SL, ST: Integer);
var
  CS: TClipStroke;
  R: TIntRect;
  X, Y: Integer;
  S, D, B: PPixel;
  K: Double;
begin
  CSLock.BeginRead;
  try
    CS := TClipStroke(VecClipStrokeOf(O));
    if CS = nil then Exit;
    R := IntersectIntRect(CS.Area, IntRect(SL, ST, SL + Seed.Width, ST + Seed.Height));
    for Y := R.Top to R.Bottom - 1 do
    begin
      S := CS.Px.PixelPtr(R.Left - CS.Area.Left, Y - CS.Area.Top);
      D := Seed.PixelPtr(R.Left - SL, Y - ST);
      B := Base.PixelPtr(R.Left - SL, Y - ST);
      for X := R.Left to R.Right - 1 do
      begin
        if (S^.A > 0) and (B^.A > 0) then
        begin
          (* the stroke's share of the base's colour *)
          K := Min(1, S^.A / B^.A);
          D^.R := Round(D^.R + (S^.R - D^.R) * K);
          D^.G := Round(D^.G + (S^.G - D^.G) * K);
          D^.B := Round(D^.B + (S^.B - D^.B) * K);
        end;
        Inc(S);
        Inc(D);
        Inc(B);
      end;
    end;
  finally
    CSLock.EndRead;
  end;
end;

procedure VecClipStroke16(O: TImgObject; Seed, Base: TRaster16; SL, ST: Integer);
var
  CS: TClipStroke;
  R: TIntRect;
  X, Y: Integer;
  S: PPixel;
  D, B: PPixel16;
  K: Double;
begin
  CSLock.BeginRead;
  try
    CS := TClipStroke(VecClipStrokeOf(O));
    if CS = nil then Exit;
    R := IntersectIntRect(CS.Area, IntRect(SL, ST, SL + Seed.Width, ST + Seed.Height));
    for Y := R.Top to R.Bottom - 1 do
    begin
      S := CS.Px.PixelPtr(R.Left - CS.Area.Left, Y - CS.Area.Top);
      D := Seed.PixelPtr(R.Left - SL, Y - ST);
      B := Base.PixelPtr(R.Left - SL, Y - ST);
      for X := R.Left to R.Right - 1 do
      begin
        if (S^.A > 0) and (B^.A > 0) then
        begin
          K := Min(1, S^.A * 257.0 / B^.A);
          D^.R := Round(D^.R + (S^.R * 257 - D^.R) * K);
          D^.G := Round(D^.G + (S^.G * 257 - D^.G) * K);
          D^.B := Round(D^.B + (S^.B * 257 - D^.B) * K);
        end;
        Inc(S);
        Inc(D);
        Inc(B);
      end;
    end;
  finally
    CSLock.EndRead;
  end;
end;

function VecOwnStrokeShare(O: TImgObject; const WR: TIntRect; const Shape: TFxSingleArray;
  out Cov, Col: TFxSingleArray): Boolean;
var
  CS: TClipStroke;
  R: TIntRect;
  W, X, Y, I: Integer;
  S: PPixel;
begin
  Result := False;
  Cov := nil;
  Col := nil;
  CSLock.BeginRead;
  try
    CS := TClipStroke(VecClipStrokeOf(O));
    if CS = nil then Exit;
    W := RectWidth(WR);
    if Length(Shape) <> W * RectHeight(WR) then Exit;
    SetLength(Cov, Length(Shape));
    SetLength(Col, Length(Shape) * 3);
    for I := 0 to High(Cov) do Cov[I] := 0;
    for I := 0 to High(Col) do Col[I] := 0;
    R := IntersectIntRect(CS.Area, WR);
    for Y := R.Top to R.Bottom - 1 do
    begin
      S := CS.Px.PixelPtr(R.Left - CS.Area.Left, Y - CS.Area.Top);
      for X := R.Left to R.Right - 1 do
      begin
        I := (Y - WR.Top) * W + X - WR.Left;
        if (S^.A > 0) and (Shape[I] > 0) then
        begin
          Cov[I] := Min(1, S^.A / 255 / Shape[I]);
          Col[I * 3] := S^.R / 255;
          Col[I * 3 + 1] := S^.G / 255;
          Col[I * 3 + 2] := S^.B / 255;
          Result := True;
        end;
        Inc(S);
      end;
    end;
  finally
    CSLock.EndRead;
  end;
end;

procedure ClipStroke16Obj(O: TImgObject; Seed, Base: TObject; SL, ST: Integer);
begin
  VecClipStroke16(O, TRaster16(Seed), TRaster16(Base), SL, ST);
end;

{ ---- PSD ---- }

function BF64(const D: TBytes; P: Integer): Double;
var
  T: array[0..7] of Byte;
  I: Integer;
begin
  Result := 0;
  for I := 0 to 7 do T[7 - I] := D[P + I];
  Move(T, Result, 8);
  if IsNan(Result) or IsInfinite(Result) then Result := 0;
end;

function PsdVecFillDraw(Doc: TImgDocument; O: TImgObject; const Keep, GlobalKeep, FxBlocks: TBytes;
  DocW, DocH: Integer; Hi, Linear: Boolean; Mode: Integer; var Reasons: string): Boolean;
var
  V: TVecShape;
  Fill, Stroke: TLayerEffect;
  Dashes: TFxSingleArray;
  DashOfs, AX, AY: Double;
  I, Ofs, Len: Integer;
  Sig, Key: string;
  HasRef: Boolean;
  LB, GB: TIntRect;
  SDens: Byte; (* shapemask *)
  SFeat: Double; (* shapemask *)
  OL, OT: Integer; (* cmyk12 *)
  LabDrawn: Boolean; (* lab13 *)
begin
  Result := False;
  (* colours of other modes would be converted differently from the
     file's pixels *)
  if not (Mode in [1, 3, 4, 9]) then Exit; (* cmyk12: 4, drawn in inks (ImgCmykFill); lab12: 9, Lab too *)
  Fill := PsdFillContentEffect(Doc, Keep, GlobalKeep);
  if Fill = nil then Exit;
  Stroke := nil;
  Dashes := nil;
  DashOfs := 0;
  try
    V := ObjVecShapeRaw(O);
    if (V <> nil) and V.Stroke.Present and not V.Stroke.FillEnabled then FreeAndNil(Fill);
    if (V <> nil) and not V.Disabled and VecHasStroke(V) then
    begin
      Stroke := PsdStrokeContentEffect(Doc, Keep, GlobalKeep);
      PsdStrokeDashes(Keep, Dashes, DashOfs);
    end;
    (* where patterns start: the layer's reference point when linked *)
    AX := 0;
    AY := 0;
    HasRef := False;
    I := 0;
    while PsdKeepBlock(FxBlocks, I, Sig, Key, Ofs, Len) do
    begin
      Inc(I);
      if (Key = 'fxrp') and (Len >= 16) then
      begin
        AX := BF64(FxBlocks, Ofs);
        AY := BF64(FxBlocks, Ofs + 8);
        HasRef := True;
      end;
    end;
    if (Fill <> nil) and (Fill.Kind = fxPatternOverlay) then
    begin
      if not Fill.Link or not HasRef then
      begin
        AX := 0;
        AY := 0;
      end;
      AX := AX + Fill.PhaseX;
      AY := AY + Fill.PhaseY;
      if Abs(Fill.Scale - 100) < 1e-9 then
      begin
        AX := Floor(AX + 0.5);
        AY := Floor(AY + 0.5);
      end;
    end;
    (* the gradient's box (as psd-tools lays it out): a shape's path, the
       mask that confines a gradient fill layer, else the layer's bounds *)
    LB := O.DocRect;
    if (V <> nil) and not V.Disabled then GB := IntRect(0, 0, 0, 0)
    else if (O.LayerMask <> nil) and O.LayerMask.Enabled and (O.LayerMask.DefaultColor = 0) and
      not RectIsEmpty(O.LayerMask.DocRect) then
      GB := O.LayerMask.DocRect
    else if not RectIsEmpty(LB) and (RectWidth(LB) * RectHeight(LB) > 1) then GB := LB
    else GB := IntRect(0, 0, DocW, DocH);
    (* without a reference point, a linked pattern starts at the layer *)
    if (Fill <> nil) and (Fill.Kind = fxPatternOverlay) and Fill.Link and not HasRef then
    begin
      AX := AX + LB.Left;
      AY := AY + LB.Top;
    end;
    (* ---- compose32 ---- a 32-bit file composites in linear light
       (ImgLinear32), soft edges included: no reason any more *)
    OL := O.Left; (* cmyk12 *)
    OT := O.Top; (* cmyk12 *)
    RenderVecFill(O, V, O.Left, O.Top, Fill, Stroke, Dashes, DashOfs, IntRect(0, 0, DocW, DocH),
      GB, AX, AY, Hi, Linear);
    (* ---- end compose32 ---- *)
    (* ---- cmyk12 ---- a CMYK file: the content's own inks *)
    if (Mode = 4) and not CmykFillInks(O, V, OL, OT, Fill, Stroke, Dashes, DashOfs, IntRect(0, 0, DocW, DocH),
      GB, AX, AY, Hi, Keep, Reasons) then
      PsdAddReason(Reasons, 'fill layers in CMYK files: inks rebuilt from RGB');
    (* ---- end cmyk12 ---- *)
    (* ---- lab13 ---- a Lab file: the content's own Lab values (ImgLabFill) *)
    LabDrawn := (Mode = 9) and LabFillPlane(O, V, OL, OT, Fill, Stroke, Dashes, DashOfs,
      IntRect(0, 0, DocW, DocH), GB, AX, AY, Hi, Keep);
    (* ---- lab14 ---- the rest (strokes, patterns, other gradients) in Lab
       too (ImgLabFillX) *)
    if (Mode = 9) and not LabDrawn and LabFillPlaneAll(O, V, OL, OT, Fill, Stroke, Dashes, DashOfs,
      IntRect(0, 0, DocW, DocH), GB, AX, AY, Hi, Keep) then
      (* Perceptual, Linear, Smooth and Stripes fills keep their reason
         (no Photoshop-made Lab file checks them) *)
      LabDrawn := (Fill = nil) or (Fill.Kind <> fxGradientOverlay) or Fill.Gradient.Noise or
        (Fill.Method = 'Gcls') or (Fill.Method = '');
    (* ---- end lab14 ---- *)
    (* ---- end lab13 ---- *)
    (* the path again, at the object's new place and for its new pixels *)
    if V <> nil then
    begin
      (* ---- shapemask ---- the path's density and feather stay *)
      SDens := V.VDensity;
      SFeat := V.VFeather;
      FreeAndNil(O.VecShape);
      PsdVecAttach(O, Keep, DocW, DocH);
      V := ObjVecShapeRaw(O);
      if (V <> nil) and not V.IsMask then
      begin
        V.VDensity := SDens;
        V.VFeather := SFeat;
      end;
      (* ---- end shapemask ---- *)
    end;
    (* ---- pat13 ---- greyscale gradient fills: Classic's Catmull-Rom
       tangents (ImgLayerFx) match Photoshop's 16 and 32-bit files *)
    (* ---- lab12 ---- a Lab file: Photoshop mixes the stops in Lab, this
       program in RGB (the stops are RGB colours); lab13: the stops' own Lab
       colours mixed in Lab where it can (ImgLabFill) *)
    if (Mode = 9) and (Fill <> nil) and (Fill.Kind = fxGradientOverlay) and not LabDrawn then
      PsdAddReason(Reasons, 'gradient fill layers in Lab files: Photoshop mixes the colours between stops in Lab');
    (* ---- end lab12 ---- *)
    Result := True;
  finally
    Fill.Free;
    Stroke.Free;
  end;
end;

initialization
  CSLock := TMultiReadExclusiveWriteSynchronizer.Create;
  FxOwnStrokeHook := VecOwnStrokeShare;
  VecClipPrepareHook := VecClipStrokesPrepare;
  VecClipStroke8Hook := VecClipStroke8;
  VecClipStroke16Hook := ClipStroke16Obj;

finalization
  FreeAndNil(CSLock);

end.
