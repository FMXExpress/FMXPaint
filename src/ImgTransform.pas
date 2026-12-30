unit ImgTransform;

(*
  FMXPaint - free transform of objects (scale, rotate, flip).

  A transform maps a document point p to
      p' = Pivot + Rotate(Angle) * Scale(ScaleX, ScaleY) * (p - Pivot)
  with Angle in degrees, clockwise on screen (y axis pointing down).

  TransformRaster works by inverse mapping: every output pixel centre is
  mapped back into the source and sampled there (nearest, bilinear or
  Catmull-Rom bicubic). The source coordinates are stepped incrementally
  along each output row. Sampling is done on premultiplied colour, so
  transparent pixels never bleed dark fringes into opaque ones. The outer
  edges of the transformed rectangle get an analytic one-pixel coverage
  ramp, which antialiases them at any scale. Strong reductions (scale
  below 1/2) are pre-filtered with a box average so they do not alias.

  When the transform is an exact quarter turn and/or flip at unit scale,
  pixels are copied one to one (no resampling, the result is bit exact);
  the output position is then rounded to whole pixels.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  TResampleQuality = (rqNearest, rqBilinear, rqBicubic);

  TObjTransform = record
    ScaleX, ScaleY: Single;   (* 1 = unchanged; negative = flip *)
    Angle: Single;            (* degrees, clockwise on screen (y down) *)
    PivotX, PivotY: Single;   (* DOCUMENT coords of the rotate/scale pivot *)
  end;

function IdentityTransform(PivotX, PivotY: Single): TObjTransform;

(* Returns a NEW raster = Src transformed, plus the doc-space Left/Top where it goes.
   SrcLeft/SrcTop = the object's current doc position. Output is the tight bounding box of
   the transformed rectangle; pixels outside the source are transparent. Edges antialiased.
   Bicubic is premultiplied-alpha correct (no dark fringes). *)
function TransformRaster(Src: TRaster; SrcLeft, SrcTop: Integer; const T: TObjTransform;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster;

(* Applies to an object in place (replaces Obj.Raster, updates Left/Top) *)
procedure TransformObject(Obj: TImgObject; const T: TObjTransform; Quality: TResampleQuality);

(* Maps a point through T (doc coords): for drawing handles/outline previews *)
function TransformPoint(const T: TObjTransform; X, Y: Single): TFPoint;

(* The 4 transformed corners of rect (L,T,R,B) in doc coords, order TL,TR,BR,BL *)
procedure TransformedCorners(const T: TObjTransform; L, T0, R, B: Single; out P: array of TFPoint);

(* Convenience: scale object to new size with its top-left fixed *)
procedure ResizeObject(Obj: TImgObject; NewW, NewH: Integer; Quality: TResampleQuality);
procedure RotateObject(Obj: TImgObject; AngleDeg: Single; Quality: TResampleQuality); (* around object centre *)

(* ---- textplus: objects that redraw themselves under an affine transform
   (live text) instead of being resampled: called first by
   TransformObject and ImgHiFx.HiFxTransformObject; True = done. Set by
   ImgTextGeom. ---- *)
var
  ObjTransformHook: function(Doc: TImgDocument; Obj: TImgObject; const T: TObjTransform): Boolean = nil;
(* ---- end textplus ---- *)

implementation
(* The resampling kernels live in ImgXfBody.inc, written once against the
   TFx* names below; this unit compiles them for 8 bits per channel and
   ImgHiFx compiles the same source for 16 bits (TRaster16). *)
type
  TFxRaster = TRaster;
  TFxPixel = TPixel;
  PFxPixel = PPixel;

const
  FXMAX = 255;
  FXS = 1;
  FxTransparent: TPixel = (B: 0; G: 0; R: 0; A: 0);

{$I ImgXfBody.inc}

function IdentityTransform(PivotX, PivotY: Single): TObjTransform;
begin
  Result.ScaleX := 1;
  Result.ScaleY := 1;
  Result.Angle := 0;
  Result.PivotX := PivotX;
  Result.PivotY := PivotY;
end;

function TransformPoint(const T: TObjTransform; X, Y: Single): TFPoint;
var
  M: TMat;
  OX, OY: Double;
begin
  M := MakeMat(T);
  MapPoint(M, X, Y, OX, OY);
  Result.X := OX;
  Result.Y := OY;
end;

procedure TransformedCorners(const T: TObjTransform; L, T0, R, B: Single; out P: array of TFPoint);
var
  M: TMat;
  I: Integer;
  CX, CY: array[0..3] of Double;
  OX, OY: Double;
begin
  M := MakeMat(T);
  CX[0] := L; CY[0] := T0;
  CX[1] := R; CY[1] := T0;
  CX[2] := R; CY[2] := B;
  CX[3] := L; CY[3] := B;
  for I := 0 to Min(3, High(P)) do
  begin
    MapPoint(M, CX[I], CY[I], OX, OY);
    P[I].X := OX;
    P[I].Y := OY;
  end;
end;

procedure TransformObject(Obj: TImgObject; const T: TObjTransform; Quality: TResampleQuality);
var
  R: TRaster;
  NL, NT: Integer;
begin
  if (Obj = nil) or (Obj.Raster = nil) then Exit;
  if Assigned(ObjTransformHook) and ObjTransformHook(nil, Obj, T) then Exit; (* textplus *)
  R := TransformRaster(Obj.Raster, Obj.Left, Obj.Top, T, Quality, NL, NT);
  try
    Obj.Raster.Assign(R);
  finally
    R.Free;
  end;
  Obj.Left := NL;
  Obj.Top := NT;
end;

procedure ResizeObject(Obj: TImgObject; NewW, NewH: Integer; Quality: TResampleQuality);
var
  T: TObjTransform;
begin
  if (Obj = nil) or (NewW < 1) or (NewH < 1) then Exit;
  if (Obj.Raster.Width = 0) or (Obj.Raster.Height = 0) then Exit;
  if (NewW = Obj.Raster.Width) and (NewH = Obj.Raster.Height) then Exit;
  T := IdentityTransform(Obj.Left, Obj.Top);
  T.ScaleX := NewW / Obj.Raster.Width;
  T.ScaleY := NewH / Obj.Raster.Height;
  TransformObject(Obj, T, Quality);
end;

procedure RotateObject(Obj: TImgObject; AngleDeg: Single; Quality: TResampleQuality);
var
  T: TObjTransform;
begin
  if Obj = nil then Exit;
  T := IdentityTransform(Obj.Left + Obj.Raster.Width / 2, Obj.Top + Obj.Raster.Height / 2);
  T.Angle := AngleDeg;
  TransformObject(Obj, T, Quality);
end;

end.
