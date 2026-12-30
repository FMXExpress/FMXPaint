unit ImgShapeMask;

(*
  FMXPaint - shape layers, their own path's density and feather, the
  masks of adjustment layers and artboards (shapemask workstream).

  - Painting on a shape or fill layer. Its pixels are drawn from its path
    and fill (ImgVecFill), so paint would end it being a shape. Painting
    tools refuse it (ShapePaintRefused) and the app offers Rasterize Shape
    (object.shape-rasterize: the object keeps its pixels and becomes an
    ordinary layer; its effects stay) or a new layer above it (object.new),
    as for smart objects. Painting its layer mask stays allowed.
  - A shape's own path (not a vector mask) with a density below full or a
    feather (Photoshop's "vector mask" density / feather of a shape layer,
    TVecShape.VDensity / VFeather): drawn by ImgVecFill.RenderVecFill, the
    fill through d * feather(coverage) + (1 - d) (the mask feather of
    ImgVecMask over the path's exact coverage). PSD: read from the layer's
    mask parameters (PsdShapeMaskSetup; ImgPsd draws the shape again, as
    Photoshop stores its pixels without them) and written back
    (ImgVecMask.MaskParamBytes); .fxp: VSHP keeps them.
  - Adjustment layers: their mask's density and feather (ImgAdjust
    MaskDensity / MaskFeather, drawn by ImgMaskFx); PSD: the user mask
    parameters (PsdAdjMaskSetup).
  - View Mask Alone: ImgMaskFx.MaskViewMask, the effective mask of a
    layer (its density, feather and the vector mask it multiplies with).
  - Artboards: PsdArtboardSetup (ImgArtboard).

  Macro command (in ImgShapeMaskCmd; undo through the host):
    object.shape-rasterize [index=]   the shape or fill layer becomes an
                                      ordinary pixel layer

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgAdjust;

const
  ShapeRasterizeId = 'object.shape-rasterize';

(* the active object is a shape or fill layer and the paint would go to
   its pixels (not its layer mask); Msg says so *)
function ShapePaintRefused(Doc: TImgDocument; out Msg: string): Boolean;
(* O is a shape or fill layer drawn from its data *)
function IsShapeOrFill(O: TImgObject): Boolean;
(* turns Doc[Index] into an ordinary layer with the same pixels (no undo
   push); False when it is no shape or fill layer *)
function RasterizeShape(Doc: TImgDocument; Index: Integer): Boolean;


(* ---- PSD reading (ImgPsd) ---- *)
(* a shape layer's own path gets the mask parameters' vector density and
   feather (Params: the flags byte); True when the shape must be drawn
   again with them. Names a reason when it has no path to draw them. *)
function PsdShapeMaskSetup(O: TImgObject; Params: Byte; VDens: Integer; VFeat: Double;
  var Reasons: string): Boolean;
(* an adjustment layer's mask gets the user density and feather; with a
   feather its raster grows (white) by the feather's reach inside the
   canvas, so the blur reaches past it *)
procedure PsdAdjMaskSetup(A: TAdjustmentObject; Params: Byte; UDens: Integer; UFeat: Double;
  DocW, DocH: Integer);
(* a group's artboard blocks (Mode: the file's colour mode) *)
procedure PsdArtboardSetup(G: TImgObject; const Blocks: TBytes; Mode: Integer; var Reasons: string);

implementation

uses
  ImgPsdVector, ImgPsdLayers, ImgVecMask, ImgMaskFx, ImgVecFill, ImgArtboard;

{ ---- painting on shapes ---- }

(* as ImgShapeEdit.ShapeEditable (that unit registers macro commands, so
   the engine units that use this one cannot use it) *)
function IsShapeOrFill(O: TImgObject): Boolean;
var
  V: TVecShape;
begin
  Result := False;
  if (O = nil) or O.IsGroup or O.IsAdjustment then Exit;
  V := ObjVecShape(O);
  if V <> nil then Result := not V.IsMask
  else
    Result := (O.PsdKind = PsdKindFill) and (ObjVecShapeRaw(O) = nil) and PsdKeepValid(O) and
      (PsdKeepHas(O.PsdKeep, 'SoCo') or PsdKeepHas(O.PsdKeep, 'GdFl') or PsdKeepHas(O.PsdKeep, 'PtFl'));
end;

function ShapePaintRefused(Doc: TImgDocument; out Msg: string): Boolean;
var
  O: TImgObject;
begin
  Msg := '';
  Result := False;
  if (Doc = nil) or (Doc.ActiveIndex < 0) or (Doc.ActiveIndex >= Doc.Count) then Exit;
  O := Doc[Doc.ActiveIndex];
  (* a layer mask being painted is not the shape's pixels *)
  if Doc.MaskTarget then Exit;
  if not IsShapeOrFill(O) then Exit;
  Result := True;
  if ObjVecShape(O) <> nil then
    Msg := '"' + O.Name + '" is a shape layer: it is drawn from its path and fill, so paint ' +
      'would end it being a shape. Rasterize it (it becomes an ordinary layer) or paint on a ' +
      'new layer above it.'
  else
    Msg := '"' + O.Name + '" is a fill layer: it is drawn from its fill, so paint would end it ' +
      'being a fill layer. Rasterize it (it becomes an ordinary layer) or paint on a new layer ' +
      'above it.';
end;

function RasterizeShape(Doc: TImgDocument; Index: Integer): Boolean;
var
  O: TImgObject;
  V: TVecShape;
  K: TBytes;
  I, Ofs, Len: Integer;
  Sig, Key: string;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  O := Doc[Index];
  if not IsShapeOrFill(O) then Exit;
  (* the path goes (a vector mask would stay: a shape has none) *)
  V := ObjVecShapeRaw(O);
  if (V <> nil) and not V.IsMask then SetObjVecShape(O, nil);
  (* the fill and stroke blocks go: what stays is an ordinary layer's *)
  K := nil;
  I := 0;
  while PsdKeepBlock(O.PsdKeep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if (Key = 'SoCo') or (Key = 'GdFl') or (Key = 'PtFl') or (Key = 'vscg') or (Key = 'vstk') or
      (Key = 'vmsk') or (Key = 'vsms') or (Key = 'vogk') then Continue;
    PsdKeepAdd(K, Sig, Key, O.PsdKeep, Ofs, Len);
  end;
  O.PsdKeep := K;
  O.PsdKind := PsdKindPixels;
  if Length(O.PsdKeep) > 0 then PsdKeepSeal(O);
  Doc.Changed;
  Result := True;
end;

{ ---- PSD ---- }

function PsdShapeMaskSetup(O: TImgObject; Params: Byte; VDens: Integer; VFeat: Double;
  var Reasons: string): Boolean;
var
  V: TVecShape;
begin
  Result := False;
  V := ObjVecShapeRaw(O);
  if (V = nil) or V.IsMask then
  begin
    PsdAddReason(Reasons, 'vector mask density or feather of shape layers and adjustments');
    Exit;
  end;
  if (Params and 4) <> 0 then V.VDensity := EnsureRange(VDens, 0, 255) else V.VDensity := 255;
  if ((Params and 8) <> 0) and not IsNan(VFeat) and (VFeat > 0) then V.VFeather := Min(VFeat, 1000)
  else V.VFeather := 0;
  Result := ShapePathHasFx(V);
  (* ---- shapestroke ---- with a stroke they mask it too (ImgVecFill
     ShapeStrokeMask): no file shows Photoshop doing so *)
  if Result and V.Stroke.Enabled and (V.Stroke.Width > 0)
    and (V.VFeather > 0) (* pat11: density alone matches Patchy photoshop-shape-density-stroke *) then
    PsdAddReason(Reasons, 'vector mask density or feather over a shape''s own stroke (unchecked)');
  (* ---- end shapestroke ---- *)
end;

procedure PsdAdjMaskSetup(A: TAdjustmentObject; Params: Byte; UDens: Integer; UFeat: Double;
  DocW, DocH: Integer);
var
  N, X, Y: Integer;
  R, G: TIntRect;
  T: TRaster;
begin
  if (Params and 1) <> 0 then A.MaskDensity := EnsureRange(UDens, 0, 255);
  if ((Params and 2) <> 0) and not IsNan(UFeat) and (UFeat > 0) then
    A.MaskFeather := Min(UFeat, MaxMaskFeather);
  if A.MaskFeather <= 0 then Exit;
  (* the blur reaches 3 * ceil(f) + 1 past the mask's raster (white there) *)
  N := 3 * Ceil(A.MaskFeather) + 1;
  R := A.DocRect;
  G := IntersectIntRect(IntRect(R.Left - N, R.Top - N, R.Right + N, R.Bottom + N), IntRect(0, 0, DocW, DocH));
  G := UnionIntRect(G, R);
  if (G.Left = R.Left) and (G.Top = R.Top) and (G.Right = R.Right) and (G.Bottom = R.Bottom) then Exit;
  T := TRaster.Create(RectWidth(G), RectHeight(G));
  try
    T.Clear(clWhitePx);
    for Y := 0 to A.Raster.Height - 1 do
      for X := 0 to A.Raster.Width - 1 do
        T[X + R.Left - G.Left, Y + R.Top - G.Top] := A.Raster[X, Y];
    A.Raster.Assign(T);
  finally
    T.Free;
  end;
  A.Left := G.Left;
  A.Top := G.Top;
end;

procedure PsdArtboardSetup(G: TImgObject; const Blocks: TBytes; Mode: Integer; var Reasons: string);
var
  P: TPixel;
begin
  if not PsdArtboardRead(G, Blocks) then
  begin
    PsdAddReason(Reasons, 'artboards');
    Exit;
  end;
  (* the CMYK compositor (ImgCmykComp) cuts an artboard to its rectangle
     but does not paint its background *)
  if (Mode = 4) and ObjArtboard(G).Background(P) then PsdAddReason(Reasons, 'artboards');
end;

end.
