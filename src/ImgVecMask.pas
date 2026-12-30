unit ImgVecMask;

(*
  FMXPaint - vector masks of ordinary layers and groups.

  A layer's 'vmsk' / 'vsms' path (ImgPsdVector.TVecShape with IsMask set)
  masks the layer the way its raster layer mask does; the two multiply.
  The compositors (ImgLayers / ImgLayersHi) ask MaskOn for an object's
  mask; for an object with a vector mask VecMaskOn hands them an
  effective mask instead: a TLayerMask holding

      (user mask, feathered, with its density)
    x (exact area coverage of the path, inverted when the path says so,
       feathered, with its density)

  over the area where it is not constant, and that constant outside it
  (DefaultColor). It is built once and kept on the path (MaskCache) with a
  key of what it was built from (the path's position, the raster mask, the
  parameters); VecMasksPrepare refreshes the keys of a document before a
  composite (the compositors call it on their own thread, before any
  bands run), and VecMaskOn rebuilds a stale mask under a lock, so threads
  rendering bands at once read the same finished mask.

  Density d (0..1): v' = d * v + (1 - d) (Photoshop: a mask at 50 % density
  hides half as much). Feather f (pixels): a blur of three box passes along
  each axis whose combined variance is f^2, each pass integrating the box
  over whole pixels (partial pixels at its ends included), the value past
  the plane's edges being the plane's constant outside value.

  A disabled vector mask (vmsk flag bit 2) is not applied; the vmsk invert
  flag inverts the path's coverage; an unlinked path (flag bit 1) stays
  where it was when it was attached (AnchorX / AnchorY) when the object
  moves.

  The user mask's density and feather are the raster mask's own
  (TLayerMask.Density / Feather, maskfeather); ImgMaskFx applies them to a
  raster mask without a vector mask through VecMaskBuild (V = nil).

  PSD: the parameters come from the layer's mask data (flag bit 4: user
  and vector density and feather); Photoshop's rendering of the vector
  mask into the user mask channel (mask flag bit 3, "from render") is not
  used for such layers, the real user mask (-3) is. Written back: the
  'vmsk' block (kept unchanged while the object is unchanged, else from
  the model) and the parameters (VecMaskParamBytes).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgPsdVector;

(* the object's vector mask, when it acts as one (nil otherwise) *)
function ObjVecMask(O: TImgObject): TVecShape;
(* where the object's path sits in the document (path origin) *)
procedure VecMaskOrigin(O: TImgObject; V: TVecShape; out OX, OY: Integer);
(* the mask the compositor applies to O: Raster (its enabled raster mask
   or nil) when O has no vector mask, else the effective mask (owned by
   the object's path) *)
function VecMaskOn(O: TImgObject; Raster: TLayerMask): TLayerMask;
(* refreshes the effective masks of a document's objects (one thread) *)
procedure VecMasksPrepare(Doc: TImgDocument);
(* the effective mask as a new TLayerMask (caller owns it); Raster as for
   VecMaskOn; Domain: the document area that matters *)
function VecMaskBuild(O: TImgObject; V: TVecShape; Raster: TLayerMask; const Domain: TIntRect): TLayerMask;
(* ---- maskfeather ---- the document area O's mask is read in (its own
   pixels; anywhere for a group); V may be nil in VecMaskBuild (the raster
   mask alone, with its density and feather) *)
function VecMaskDomain(O: TImgObject): TIntRect;
(* an older file's user mask density / feather kept on the path (VSHP):
   moved to O's raster mask (called once O has its mask) *)
procedure VecMaskAdoptUser(O: TImgObject);
(* ---- end maskfeather ---- *)
(* feathers a W x H plane in place: Outside is its value past the edges *)
procedure VecFeather(var P: TVecSingleArray; W, H: Integer; Feather: Double; Outside: Double);
(* marks the object's path as its vector mask, with the PSD mask
   parameters (density 0..255, feather pixels; 255 / 0 = none) *)
procedure VecMaskSetup(O: TImgObject; VDensity: Integer; VFeather: Double; UDensity: Integer;
  UFeather: Double);
(* the PSD mask parameters to write for O: the flags byte and the fields
   (empty when there are none) *)
function VecMaskParamBytes(O: TImgObject): TBytes;
(* the same for any object: also a raster mask's own density and feather
   without a vector mask (maskfeather) *)
function MaskParamBytes(O: TImgObject): TBytes;

(* clipping bases' own strokes over their clipped layers (ImgVecFill sets
   these in its initialization; nil when it is not linked in): prepare
   before rendering, then draw onto the clipping group's Seed (Base: the
   base's own pixels; SL, ST: where Seed sits). The 16-bit form takes
   TRaster16s. *)
type
  TVecClipPrepare = procedure(Doc: TImgDocument);
  TVecClipStroke8 = procedure(O: TImgObject; Seed, Base: TRaster; SL, ST: Integer);
  TVecClipStroke16 = procedure(O: TImgObject; Seed, Base: TObject; SL, ST: Integer);
var
  VecClipPrepareHook: TVecClipPrepare = nil;
  VecClipStroke8Hook: TVecClipStroke8 = nil;
  VecClipStroke16Hook: TVecClipStroke16 = nil;

implementation

uses
  ImgUndo,
  ImgAdjust, (* shapemask: adjustment layers' mask density / feather *)
  ImgFrameHook; (* frame12 *)

var
  GLock: TMultiReadExclusiveWriteSynchronizer;

function ObjVecMask(O: TImgObject): TVecShape;
begin
  Result := ObjVecShapeRaw(O);
  if (Result <> nil) and not Result.IsMask then Result := nil;
end;

procedure VecMaskOrigin(O: TImgObject; V: TVecShape; out OX, OY: Integer);
begin
  if V.NotLink then
  begin
    OX := V.AnchorX;
    OY := V.AnchorY;
  end
  else
  begin
    OX := O.Left;
    OY := O.Top;
  end;
end;

{ ---- feather ---- }

(* the variance of one box pass of half-width Half over whole pixels *)
function PassVariance(Half: Double; Reach: Integer): Double;
var
  C: Integer;
  W, S, SW: Double;
begin
  S := 0;
  SW := 0;
  for C := -Reach - 1 to Reach + 1 do
  begin
    W := Min(C + 0.5, Half) - Max(C - 0.5, -Half);
    if W > 0 then
    begin
      S := S + W * C * C;
      SW := SW + W;
    end;
  end;
  if SW > 0 then Result := S / SW else Result := 0;
end;

(* the half-width of each of three passes with combined variance F^2 *)
function PassHalf(F: Double): Double;
var
  Lo, Hi, Mid: Double;
  Reach, I: Integer;
begin
  Reach := Ceil(F);
  Lo := 0.5;
  Hi := Max(Reach, 1);
  if 3 * PassVariance(Lo, Reach) >= F * F then
  begin
    Result := Lo;
    Exit;
  end;
  for I := 1 to 40 do
  begin
    Mid := (Lo + Hi) / 2;
    if 3 * PassVariance(Mid, Reach) < F * F then Lo := Mid else Hi := Mid;
  end;
  Result := Hi;
end;

(* one box pass over a line of N values (zero past its ends) *)
procedure BoxLine(var L: array of Double; N: Integer; Half: Double; var Cum, Tmp: array of Double);
var
  I, C: Integer;

  function Integral(X: Double): Double;
  begin
    if X <= 0 then
    begin
      Integral := 0;
      Exit;
    end;
    if X >= N then
    begin
      Integral := Cum[N];
      Exit;
    end;
    C := Trunc(X);
    Integral := Cum[C] + (X - C) * L[C];
  end;

begin
  Cum[0] := 0;
  for I := 0 to N - 1 do Cum[I + 1] := Cum[I] + L[I];
  for I := 0 to N - 1 do
    Tmp[I] := (Integral(I + 0.5 + Half) - Integral(I + 0.5 - Half)) / (2 * Half);
  for I := 0 to N - 1 do L[I] := Tmp[I];
end;

procedure VecFeather(var P: TVecSingleArray; W, H: Integer; Feather: Double; Outside: Double);
type
  TDbl = array of Double;
var
  Half: Double;
  X, Y, K, N: Integer;
  L, Cum, Tmp: TDbl;
begin
  if (Feather <= 0) or (W <= 0) or (H <= 0) then Exit;
  Half := PassHalf(Feather);
  N := Max(W, H);
  SetLength(L, N);
  SetLength(Cum, N + 1);
  SetLength(Tmp, N);
  (* rows *)
  for Y := 0 to H - 1 do
  begin
    for X := 0 to W - 1 do L[X] := P[Y * W + X] - Outside;
    for K := 1 to 3 do BoxLine(L, W, Half, Cum, Tmp);
    for X := 0 to W - 1 do P[Y * W + X] := L[X] + Outside;
  end;
  (* columns *)
  for X := 0 to W - 1 do
  begin
    for Y := 0 to H - 1 do L[Y] := P[Y * W + X] - Outside;
    for K := 1 to 3 do BoxLine(L, H, Half, Cum, Tmp);
    for Y := 0 to H - 1 do P[Y * W + X] := L[Y] + Outside;
  end;
end;

{ ---- building ---- }

function Reach(F: Double): Integer;
begin
  if F > 0 then Result := 3 * Ceil(F) + 1 else Result := 0;
end;

function Grow(const R: TIntRect; N: Integer): TIntRect;
begin
  if RectIsEmpty(R) then Result := R
  else Result := IntRect(R.Left - N, R.Top - N, R.Right + N, R.Bottom + N);
end;

function VecMaskBuild(O: TImgObject; V: TVecShape; Raster: TLayerMask; const Domain: TIntRect): TLayerMask;
var
  OX, OY, X, Y, W, H, VW, VH, UW, UH: Integer;
  UseVec, VecConst: Boolean;
  Cv0, U0, VD, UD, UF, Val, A, B: Double;
  X0, Y0, X1, Y1: Double;
  VR, UR, RR: TIntRect;
  VP, UP: TVecSingleArray;
  Px: PPixel;
  G: Byte;
begin
  (* ---- maskfeather ---- V = nil: the raster mask alone; the user
     mask's density and feather are the raster mask's own *)
  OX := 0;
  OY := 0;
  VD := 1;
  if V <> nil then
  begin
    VecMaskOrigin(O, V, OX, OY);
    VD := V.VDensity / 255;
  end;
  UD := 1;
  UF := 0;
  if Raster <> nil then
  begin
    UD := Raster.Density / 255;
    UF := Raster.Feather;
  end;
  UseVec := (V <> nil) and not V.Disabled;
  (* ---- end maskfeather ---- *)
  (* the path's value away from it *)
  VecConst := True;
  Cv0 := 1;
  VR := IntRect(0, 0, 0, 0);
  if UseVec then
  begin
    if V.Bounds(X0, Y0, X1, Y1) then
    begin
      VecConst := False;
      VR := IntRect(Floor(X0 + OX) - 1, Floor(Y0 + OY) - 1, Ceil(X1 + OX) + 1, Ceil(Y1 + OY) + 1);
      VR := IntersectIntRect(Grow(VR, Reach(V.VFeather)), Grow(Domain, Reach(V.VFeather)));
      Cv0 := 0;
    end
    else if V.InitialFill then Cv0 := 1
    else Cv0 := 0;
    if V.Invert then Cv0 := 1 - Cv0;
    Cv0 := VD * Cv0 + (1 - VD);
  end;
  (* the user mask *)
  U0 := 1;
  UR := IntRect(0, 0, 0, 0);
  if Raster <> nil then
  begin
    U0 := UD * (Raster.DefaultColor / 255) + (1 - UD);
    UR := IntersectIntRect(Grow(Raster.DocRect, Reach(UF)), Grow(Domain, Reach(UF)));
  end;
  (* where the product is not constant *)
  RR := IntRect(0, 0, 0, 0);
  if not VecConst and not RectIsEmpty(VR) then RR := VR;
  if (Cv0 > 0) and not RectIsEmpty(UR) then RR := UnionIntRect(RR, UR);
  RR := IntersectIntRect(RR, Domain);
  W := RectWidth(RR);
  H := RectHeight(RR);
  Result := TLayerMask.CreateMask(Max(W, 0), Max(H, 0), 0);
  if V <> nil then Result.Name := 'Vector mask' else Result.Name := 'Mask'; (* maskfeather *)
  Result.Left := RR.Left;
  Result.Top := RR.Top;
  Result.DefaultColor := ClampF255(Cv0 * U0 * 255);
  Result.OwnerLeft := O.Left;
  Result.OwnerTop := O.Top;
  Result.Linked := False; (* rebuilt when the object moves *)
  if (W <= 0) or (H <= 0) then Exit;
  (* the path's coverage over VR, feathered *)
  VW := RectWidth(VR);
  VH := RectHeight(VR);
  if not VecConst and (VW > 0) and (VH > 0) then
  begin
    SetLength(VP, VW * VH);
    VecCoverage(V, OX, OY, VR, VP); (* inverted there when the path is *)
    if V.VFeather > 0 then
    begin
      if V.Invert then VecFeather(VP, VW, VH, V.VFeather, 1) else VecFeather(VP, VW, VH, V.VFeather, 0);
    end;
  end;
  (* the user mask over UR, feathered *)
  UW := RectWidth(UR);
  UH := RectHeight(UR);
  if (Raster <> nil) and (UW > 0) and (UH > 0) and (UF > 0) then
  begin
    SetLength(UP, UW * UH);
    for Y := 0 to UH - 1 do
      for X := 0 to UW - 1 do
        (* ---- maskfeather ---- past the canvas the canvas edge repeats
           (Photoshop: a mask filling the canvas keeps its edges) *)
        if RectIsEmpty(Raster.FxCanvas) then
          UP[Y * UW + X] := Raster.ValueAt(X + UR.Left, Y + UR.Top) / 255
        else
          UP[Y * UW + X] := Raster.ValueAt(EnsureRange(X + UR.Left, Raster.FxCanvas.Left,
            Raster.FxCanvas.Right - 1), EnsureRange(Y + UR.Top, Raster.FxCanvas.Top,
            Raster.FxCanvas.Bottom - 1)) / 255;
    VecFeather(UP, UW, UH, UF, Raster.DefaultColor / 255);
  end;
  for Y := 0 to H - 1 do
  begin
    Px := Result.Raster.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      (* the path *)
      if VecConst then A := Cv0
      else if (X + RR.Left >= VR.Left) and (X + RR.Left < VR.Right) and (Y + RR.Top >= VR.Top) and
        (Y + RR.Top < VR.Bottom) then
        A := VD * EnsureRange(VP[(Y + RR.Top - VR.Top) * VW + X + RR.Left - VR.Left], 0, 1) + (1 - VD)
      else
        A := Cv0;
      (* the user mask *)
      if Raster = nil then B := 1
      else if Length(UP) > 0 then
      begin
        if (X + RR.Left >= UR.Left) and (X + RR.Left < UR.Right) and (Y + RR.Top >= UR.Top) and
          (Y + RR.Top < UR.Bottom) then
          B := EnsureRange(UP[(Y + RR.Top - UR.Top) * UW + X + RR.Left - UR.Left], 0, 1)
        else
          B := Raster.DefaultColor / 255;
        B := UD * B + (1 - UD);
      end
      else
        B := UD * (Raster.ValueAt(X + RR.Left, Y + RR.Top) / 255) + (1 - UD);
      Val := A * B;
      G := ClampF255(Val * 255);
      Px^.R := G;
      Px^.G := G;
      Px^.B := G;
      Px^.A := 255;
      Inc(Px);
    end;
  end;
end;

{ ---- the cache ---- }

function NeedsMask(V: TVecShape; Raster: TLayerMask): Boolean;
begin
  Result := (V <> nil) and V.IsMask and
    (not V.Disabled or ((Raster <> nil) and ((Raster.Density < 255) or (Raster.Feather > 0))));
end;

(* what the effective mask depends on, apart from the raster mask's
   values (and the path itself: a new path is a new object) *)
function CheapKey(O: TImgObject; V: TVecShape; Raster: TLayerMask): string;
var
  OX, OY: Integer;
begin
  VecMaskOrigin(O, V, OX, OY);
  Result := Format('%d,%d,%d,%d,%d,%g,%d', [OX, OY, Ord(V.Invert), Ord(V.Disabled),
    V.VDensity, V.VFeather, Ord(V.InitialFill)]);
  Result := Format('%d,%d,%d,%d|', [O.Left, O.Top, O.Raster.Width, O.Raster.Height]) + Result;
  if Raster <> nil then
    Result := Result + Format('|%p,%d,%d,%d,%d,%d,%d,%g,%d,%d,%d,%d', [Pointer(Raster), Raster.Left,
      Raster.Top, Raster.Raster.Width, Raster.Raster.Height, Raster.DefaultColor, Raster.Density,
      Raster.Feather, Raster.FxCanvas.Left, Raster.FxCanvas.Top, Raster.FxCanvas.Right,
      Raster.FxCanvas.Bottom]);
end;

function RasterHash(Raster: TLayerMask): UInt64;
var
  N: Integer;
begin
  Result := 0;
  if Raster = nil then Exit;
  N := Raster.Raster.Width * Raster.Raster.Height * 4;
  if N > 0 then Result := HashMemory(Raster.Raster.PixelPtr(0, 0), N);
end;

(* the area the mask is read in: an object's own pixels; a group's
   children can be anywhere *)
function VecMaskDomain(O: TImgObject): TIntRect;
begin
  Result := O.DocRect;
  if O.IsGroup or RectIsEmpty(Result) then Result := IntRect(-32768, -32768, 32768, 32768);
end;

procedure Rebuild(O: TImgObject; V: TVecShape; Raster: TLayerMask; const Key: string; Hash: UInt64);
begin
  FreeAndNil(V.MaskCache);
  V.MaskCache := VecMaskBuild(O, V, Raster, VecMaskDomain(O));
  V.MaskKey := Key;
  V.MaskHash := Hash;
end;

function VecMaskOn(O: TImgObject; Raster: TLayerMask): TLayerMask;
var
  V: TVecShape;
  Key: string;
begin
  Result := Raster;
  V := ObjVecMask(O);
  if not NeedsMask(V, Raster) then Exit;
  Key := CheapKey(O, V, Raster);
  Result := nil;
  GLock.BeginRead;
  try
    if (V.MaskCache <> nil) and (V.MaskKey = Key) then Result := TLayerMask(V.MaskCache);
  finally
    GLock.EndRead;
  end;
  if Result <> nil then Exit;
  GLock.BeginWrite;
  try
    if (V.MaskCache = nil) or (V.MaskKey <> Key) then Rebuild(O, V, Raster, Key, RasterHash(Raster));
    Result := TLayerMask(V.MaskCache);
  finally
    GLock.EndWrite;
  end;
end;

procedure VecMasksPrepare(Doc: TImgDocument);
var
  I: Integer;
  O: TImgObject;
  V: TVecShape;
  M: TLayerMask;
  Key: string;
  H: UInt64;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    V := ObjVecMask(O);
    if V = nil then Continue;
    M := O.LayerMask;
    if (M <> nil) and (not M.Enabled or O.IsAdjustment) then M := nil;
    if M <> nil then M.SyncToOwner(O);
    if not NeedsMask(V, M) then Continue;
    Key := CheapKey(O, V, M);
    H := RasterHash(M);
    GLock.BeginWrite;
    try
      if (V.MaskCache = nil) or (V.MaskKey <> Key) or (V.MaskHash <> H) then Rebuild(O, V, M, Key, H);
    finally
      GLock.EndWrite;
    end;
  end;  (* clipping bases' own strokes (ImgVecFill) *)
  if Assigned(VecClipPrepareHook) then VecClipPrepareHook(Doc);
  if Assigned(FramePrepareHook) then FramePrepareHook(Doc); (* frame12: frames' strokes *)
end;

{ ---- PSD ---- }

procedure VecMaskSetup(O: TImgObject; VDensity: Integer; VFeather: Double; UDensity: Integer;
  UFeather: Double);
var
  V: TVecShape;
begin
  V := ObjVecShapeRaw(O);
  if V = nil then Exit;
  V.IsMask := True;
  V.AnchorX := O.Left;
  V.AnchorY := O.Top;
  V.VDensity := EnsureRange(VDensity, 0, 255);
  if IsNan(VFeather) or (VFeather < 0) then VFeather := 0;
  V.VFeather := Min(VFeather, 1000);
  (* ---- maskfeather ---- the user mask's are the raster mask's own *)
  V.UDensity := 255;
  V.UFeather := 0;
  if O.LayerMask <> nil then
  begin
    if IsNan(UFeather) or (UFeather < 0) then UFeather := 0;
    O.LayerMask.Density := EnsureRange(UDensity, 0, 255);
    O.LayerMask.Feather := Min(UFeather, 1000);
  end;
  (* ---- end maskfeather ---- *)
  V.Changed;
end;

procedure PutF64BE(var B: TBytes; V: Double);
var
  T: array[0..7] of Byte;
  I, N: Integer;
begin
  Move(V, T, 8);
  N := Length(B);
  SetLength(B, N + 8);
  for I := 0 to 7 do B[N + I] := T[7 - I];
end;

procedure PutU8(var B: TBytes; V: Byte);
begin
  SetLength(B, Length(B) + 1);
  B[High(B)] := V;
end;

(* ---- maskfeather ---- V may be nil: the raster mask's own only *)
function ParamBytes(O: TImgObject; V: TVecShape): TBytes;
var
  M: TLayerMask;
  F: Byte;
  UD: Integer;
  UF: Double;
begin
  Result := nil;
  M := O.LayerMask;
  if O.IsAdjustment then M := nil;
  (* ---- shapemask ---- an adjustment layer's own mask; a shape's own
     path (not a vector mask) *)
  UD := 255;
  UF := 0;
  if M <> nil then
  begin
    UD := M.Density;
    UF := M.Feather;
  end
  else if O is TAdjustmentObject then
  begin
    UD := TAdjustmentObject(O).MaskDensity;
    UF := TAdjustmentObject(O).MaskFeather;
  end;
  if (V = nil) and not O.IsGroup and not O.IsAdjustment then
  begin
    V := ObjVecShape(O);
    if (V <> nil) and V.IsMask then V := nil;
  end;
  (* ---- end shapemask ---- *)
  F := 0;
  if UD < 255 then F := F or 1;
  if UF > 0 then F := F or 2;
  if (V <> nil) and (V.VDensity < 255) then F := F or 4;
  if (V <> nil) and (V.VFeather > 0) then F := F or 8;
  if F = 0 then Exit;
  PutU8(Result, F);
  if (F and 1) <> 0 then PutU8(Result, UD);
  if (F and 2) <> 0 then PutF64BE(Result, UF);
  if (F and 4) <> 0 then PutU8(Result, V.VDensity);
  if (F and 8) <> 0 then PutF64BE(Result, V.VFeather);
end;

function VecMaskParamBytes(O: TImgObject): TBytes;
var
  V: TVecShape;
begin
  Result := nil;
  V := ObjVecMask(O);
  if V = nil then Exit;
  Result := ParamBytes(O, V);
end;

function MaskParamBytes(O: TImgObject): TBytes;
begin
  Result := ParamBytes(O, ObjVecMask(O));
end;

procedure VecMaskAdoptUser(O: TImgObject);
var
  V: TVecShape;
begin
  V := ObjVecShapeRaw(O);
  if V = nil then Exit;
  if (O.LayerMask <> nil) and ((V.UDensity < 255) or (V.UFeather > 0)) then
  begin
    O.LayerMask.Density := V.UDensity;
    O.LayerMask.Feather := V.UFeather;
  end;
  V.UDensity := 255;
  V.UFeather := 0;
end;
(* ---- end maskfeather ---- *)

initialization
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;

finalization
  FreeAndNil(GLock);

end.
