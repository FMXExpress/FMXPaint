unit ImgMaskFx;

(*
  FMXPaint - Density and Feather of layer masks (maskfeather workstream).

  A raster layer mask (TLayerMask) has two settings beside its pixels, as
  in Photoshop's mask properties:

    Density d (TLayerMask.Density, 0..255; 255 = the mask as painted):
      v' = 255 - d * (255 - v) / 255
    i.e. it lifts the hidden side: at 50 % a black pixel hides half the
    layer, white stays white.

    Feather f (TLayerMask.Feather, pixels; 0 = none): the mask is blurred
    first, with a blur of variance f^2 along each axis (three box passes
    integrated over whole pixels: ImgVecMask.VecFeather, the blur the
    vector masks use), its value past its own raster being DefaultColor,
    so the blur also reaches out of the raster into the DefaultColor area
    and in from it; past the document's canvas the canvas edge repeats
    (a mask filling the canvas keeps its edges, as in Photoshop).

  The effective mask = density(feather(mask)). It is built by
  ImgVecMask.VecMaskBuild (the path of vector masks, with no path), so an
  object with both a vector mask and a raster mask multiplies the two the
  same way, and kept on the mask (FxCache) with a key of what it was
  built from (position, size, default, density, feather, the owner's
  rectangle) and a hash of the mask's pixels. MaskFxPrepare refreshes the
  masks of a document on the compositing thread before any bands run;
  MaskFxOn hands the compositors the effective mask (rebuilding a stale
  one under a lock), so threads rendering bands at once read one finished
  mask. The effective mask covers the object's own pixels (a group: the
  whole grown mask area), so the feather's reach past the mask's raster
  is inside it.

  Formulas checked against Photoshop's own composites in the PSD corpus
  (masks/mask-feather-4, -21, -48, -21-density-50, mask-density-layermask
  and others; see tests/TestMaskFeather.dpr).

  Files:
    .fxp chunk 'LMDF' (written only when some mask has a setting; older
      builds skip it): per mask u32 index, u8 density, f64 feather (little
      endian, IEEE double).
    PSD: the layer's mask parameters (flag bit 4 of the mask data: bit 0
      user density, bit 1 user feather), read in ImgPsd and written by
      ImgVecMask.MaskParamBytes.

  ---- shapemask ---- Adjustment layers keep their mask in their own
  raster (ImgAdjust); their density and feather are the adjustment's own
  (TAdjustmentObject.MaskDensity / MaskFeather) and work the same way: the
  effective mask (AdjMaskFxRaster, the hook ImgAdjust's MaskRaster calls)
  is a raster the size and place of the adjustment's, its value past that
  raster 255 (full effect), past the canvas the canvas edge repeating; it
  is kept on the adjustment (MaskFxCache, with what it was built from and
  a hash of the mask's pixels) and refreshed by MaskFxPrepare before any
  bands run. SetMaskFx / BakeMaskFx work on them; .fxp chunk 'AMDF' (the
  layout of 'LMDF', for adjustment layers; older builds skip it). An
  artboard's rectangle is part of its group's mask (MaskFxOn ->
  ImgArtboard.ArtboardMaskOn). ---- end shapemask ----

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

const
  MaxMaskFeather = 1000;

(* the mask has a density below full or a feather *)
function MaskHasFx(M: TLayerMask): Boolean;
(* the mask the compositors apply for O: M itself unless M is O's own
   raster mask with a density or feather; then its effective mask (owned
   by M) *)
function MaskFxOn(O: TImgObject; M: TLayerMask): TLayerMask;
(* refreshes the effective masks of a document's objects (one thread,
   before compositing) *)
procedure MaskFxPrepare(Doc: TImgDocument);
(* the effective mask of O's raster mask M as a new TLayerMask (caller
   owns it); a copy of M when it has no setting *)
function MaskFxBuild(O: TImgObject; M: TLayerMask): TLayerMask;
(* ---- shapemask ---- the effective layer mask of O as View Mask Alone
   shows it (O has a LayerMask: its density, feather and the vector mask
   it multiplies with, also while it is disabled); Owned: the caller frees
   it *)
function MaskViewMask(O: TImgObject; out Owned: Boolean): TLayerMask;
(* one effective value, 0..255, for density alone (no feather) *)
function MaskDensityValue(V, Density: Integer): Integer;

(* ---- engine operations (no undo push; False when Doc[Index] has no
   raster layer mask or is an adjustment layer) ---- *)
(* sets density (0..255) and feather (pixels, clamped to 0..1000) *)
function SetMaskFx(Doc: TImgDocument; Index: Integer; Density: Integer; Feather: Double): Boolean;
(* replaces the mask's pixels by its effective mask (density 255,
   feather 0); what it shows is unchanged *)
function BakeMaskFx(Doc: TImgDocument; Index: Integer): Boolean;

(* percent (0..100) <-> density (0..255) *)
function DensityFromPercent(P: Double): Integer;
function DensityPercent(D: Integer): Double;

(* the .fxp chunk 'LMDF' (ImgLayers registers it after 'LMSK') *)
procedure SaveMaskFxChunk(Doc: TImgDocument; Data: TStream);
procedure LoadMaskFxChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
(* ---- shapemask ---- the .fxp chunk 'AMDF' (adjustment layers; ImgLayers
   registers it after 'LMDF'); the effective mask of an adjustment *)
procedure SaveAdjMaskFxChunk(Doc: TImgDocument; Data: TStream);
procedure LoadAdjMaskFxChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
(* ---- end shapemask ---- *)

implementation

uses
  ImgUndo, ImgVecMask,
  ImgAdjust, ImgArtboard, (* shapemask: adjustment masks, artboards *)
  ImgPsdVector; (* shapemask: the vector mask View Mask Alone shows *)

var
  GLock: TMultiReadExclusiveWriteSynchronizer;

function MaskHasFx(M: TLayerMask): Boolean;
begin
  Result := (M <> nil) and ((M.Density < 255) or (M.Feather > 0));
end;

function MaskDensityValue(V, Density: Integer): Integer;
begin
  Result := ClampF255(255 - (Density / 255) * (255 - V));
end;

function DensityFromPercent(P: Double): Integer;
begin
  if IsNan(P) then P := 100;
  Result := EnsureRange(Round(EnsureRange(P, 0, 100) * 255 / 100), 0, 255);
end;

function DensityPercent(D: Integer): Double;
begin
  Result := EnsureRange(D, 0, 255) * 100 / 255;
end;

{ ---- the cache ---- }

function CheapKey(O: TImgObject; M: TLayerMask): string;
begin
  Result := Format('%d,%d,%d,%d,%d|%d,%d,%d,%d,%d,%d,%g|%d,%d,%d,%d', [O.Left, O.Top,
    O.Raster.Width, O.Raster.Height, Ord(O.IsGroup), M.Left, M.Top, M.Raster.Width,
    M.Raster.Height, M.DefaultColor, M.Density, M.Feather, M.FxCanvas.Left, M.FxCanvas.Top,
    M.FxCanvas.Right, M.FxCanvas.Bottom]);
end;

function PixelHash(M: TLayerMask): UInt64;
var
  N: Integer;
begin
  Result := 0;
  N := M.Raster.Width * M.Raster.Height * 4;
  if N > 0 then Result := HashMemory(M.Raster.PixelPtr(0, 0), N);
end;

function MaskFxBuild(O: TImgObject; M: TLayerMask): TLayerMask;
begin
  if not MaskHasFx(M) then
  begin
    Result := TLayerMask(M.Clone);
    Exit;
  end;
  Result := VecMaskBuild(O, nil, M, VecMaskDomain(O));
end;

procedure Rebuild(O: TImgObject; M: TLayerMask; const Key: string; Hash: UInt64);
begin
  FreeAndNil(M.FxCache);
  M.FxCache := MaskFxBuild(O, M);
  M.FxKey := Key;
  M.FxHash := Hash;
end;

function MaskFxOnOwn(O: TImgObject; M: TLayerMask): TLayerMask;
var
  Key: string;
begin
  Result := M;
  if (M = nil) or (M <> O.LayerMask) or not MaskHasFx(M) then Exit;
  Key := CheapKey(O, M);
  Result := nil;
  GLock.BeginRead;
  try
    if (M.FxCache <> nil) and (M.FxKey = Key) then Result := TLayerMask(M.FxCache);
  finally
    GLock.EndRead;
  end;
  if Result <> nil then Exit;
  GLock.BeginWrite;
  try
    if (M.FxCache = nil) or (M.FxKey <> Key) then Rebuild(O, M, Key, PixelHash(M));
    Result := TLayerMask(M.FxCache);
  finally
    GLock.EndWrite;
  end;
end;

(* ---- shapemask ---- *)
function MaskFxOn(O: TImgObject; M: TLayerMask): TLayerMask;
begin
  Result := MaskFxOnOwn(O, M);
  if O.Artboard <> nil then Result := ArtboardMaskOn(O, Result);
end;

{ ---- adjustment layers ---- }

type
  TAdjFxCache = class
  public
    R: TRaster;
    KL, KT, KW, KH, KD: Integer;
    KF: Double;
    KC: TIntRect;
    destructor Destroy; override;
  end;

destructor TAdjFxCache.Destroy;
begin
  R.Free;
  inherited;
end;

function AdjKeyMatches(A: TAdjustmentObject; C: TAdjFxCache): Boolean;
begin
  Result := (C <> nil) and (C.KL = A.Left) and (C.KT = A.Top) and (C.KW = A.Raster.Width) and
    (C.KH = A.Raster.Height) and (C.KD = A.MaskDensity) and (C.KF = A.MaskFeather) and
    (C.KC.Left = A.MaskFxCanvas.Left) and (C.KC.Top = A.MaskFxCanvas.Top) and
    (C.KC.Right = A.MaskFxCanvas.Right) and (C.KC.Bottom = A.MaskFxCanvas.Bottom);
end;

function AdjPixelHash(A: TAdjustmentObject): UInt64;
var
  N: Integer;
begin
  Result := 0;
  N := A.Raster.Width * A.Raster.Height * 4;
  if N > 0 then Result := HashMemory(A.Raster.PixelPtr(0, 0), N);
end;

(* the adjustment's mask as a layer mask (255 past it), with its settings *)
function AdjAsLayerMask(A: TAdjustmentObject): TLayerMask;
var
  X, Y: Integer;
  V: Byte;
  P: PPixel;
begin
  Result := TLayerMask.CreateMask(A.Raster.Width, A.Raster.Height, 255);
  Result.Left := A.Left;
  Result.Top := A.Top;
  Result.DefaultColor := 255;
  Result.OwnerLeft := A.Left;
  Result.OwnerTop := A.Top;
  Result.Density := A.MaskDensity;
  Result.Feather := A.MaskFeather;
  Result.FxCanvas := A.MaskFxCanvas;
  for Y := 0 to A.Raster.Height - 1 do
  begin
    P := Result.Raster.PixelPtr(0, Y);
    for X := 0 to A.Raster.Width - 1 do
    begin
      V := A.MaskAt(X + A.Left, Y + A.Top);
      P^ := MakePixel(V, V, V, 255);
      Inc(P);
    end;
  end;
end;

function AdjFxBuild(A: TAdjustmentObject): TRaster;
var
  M, E: TLayerMask;
  X, Y: Integer;
  V: Byte;
  P: PPixel;
begin
  M := AdjAsLayerMask(A);
  try
    E := VecMaskBuild(A, nil, M, A.DocRect);
    try
      Result := TRaster.Create(A.Raster.Width, A.Raster.Height);
      for Y := 0 to A.Raster.Height - 1 do
      begin
        P := Result.PixelPtr(0, Y);
        for X := 0 to A.Raster.Width - 1 do
        begin
          V := E.ValueAt(X + A.Left, Y + A.Top);
          P^ := MakePixel(V, V, V, 255);
          Inc(P);
        end;
      end;
    finally
      E.Free;
    end;
  finally
    M.Free;
  end;
end;

procedure AdjRebuild(A: TAdjustmentObject; Hash: UInt64);
var
  C: TAdjFxCache;
begin
  FreeAndNil(A.MaskFxCache);
  C := TAdjFxCache.Create;
  C.R := AdjFxBuild(A);
  C.KL := A.Left;
  C.KT := A.Top;
  C.KW := A.Raster.Width;
  C.KH := A.Raster.Height;
  C.KD := A.MaskDensity;
  C.KF := A.MaskFeather;
  C.KC := A.MaskFxCanvas;
  A.MaskFxCache := C;
  A.MaskFxHash := Hash;
end;

function AdjMaskFxRaster(A: TAdjustmentObject): TRaster;
var
  C: TAdjFxCache;
begin
  Result := nil;
  GLock.BeginRead;
  try
    C := TAdjFxCache(A.MaskFxCache);
    if AdjKeyMatches(A, C) then Result := C.R;
  finally
    GLock.EndRead;
  end;
  if Result <> nil then Exit;
  GLock.BeginWrite;
  try
    if not AdjKeyMatches(A, TAdjFxCache(A.MaskFxCache)) then AdjRebuild(A, AdjPixelHash(A));
    Result := TAdjFxCache(A.MaskFxCache).R;
  finally
    GLock.EndWrite;
  end;
end;

procedure AdjFxPrepare(Doc: TImgDocument; A: TAdjustmentObject);
var
  H: UInt64;
begin
  A.MaskFxCanvas := IntRect(0, 0, Doc.Width, Doc.Height);
  if not A.MaskHasFx then
  begin
    if A.MaskFxCache <> nil then
    begin
      GLock.BeginWrite;
      try
        FreeAndNil(A.MaskFxCache);
      finally
        GLock.EndWrite;
      end;
    end;
    Exit;
  end;
  H := AdjPixelHash(A);
  GLock.BeginWrite;
  try
    if not AdjKeyMatches(A, TAdjFxCache(A.MaskFxCache)) or (A.MaskFxHash <> H) then AdjRebuild(A, H);
  finally
    GLock.EndWrite;
  end;
end;
(* ---- end shapemask ---- *)

procedure MaskFxPrepare(Doc: TImgDocument);
var
  I: Integer;
  O: TImgObject;
  M: TLayerMask;
  Key: string;
  H: UInt64;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    (* ---- shapemask ---- an adjustment's own mask *)
    if O is TAdjustmentObject then
    begin
      AdjFxPrepare(Doc, TAdjustmentObject(O));
      Continue;
    end;
    (* ---- end shapemask ---- *)
    M := O.LayerMask;
    if (M = nil) or O.IsAdjustment then Continue;
    M.FxCanvas := IntRect(0, 0, Doc.Width, Doc.Height);
    if not MaskHasFx(M) then
    begin
      if M.FxCache <> nil then
      begin
        GLock.BeginWrite;
        try
          FreeAndNil(M.FxCache);
        finally
          GLock.EndWrite;
        end;
      end;
      Continue;
    end;
    if not M.Enabled then Continue;
    (* a vector mask builds its effective mask with this one in it *)
    if ObjVecMask(O) <> nil then Continue;
    M.SyncToOwner(O);
    Key := CheapKey(O, M);
    H := PixelHash(M);
    GLock.BeginWrite;
    try
      if (M.FxCache = nil) or (M.FxKey <> Key) or (M.FxHash <> H) then Rebuild(O, M, Key, H);
    finally
      GLock.EndWrite;
    end;
  end;
end;

{ ---- engine operations ---- }

function OwnMask(Doc: TImgDocument; Index: Integer): TLayerMask;
begin
  Result := nil;
  if (Index < 0) or (Index >= Doc.Count) or Doc[Index].IsAdjustment then Exit;
  Result := Doc[Index].LayerMask;
  if Result <> nil then Result.SyncToOwner(Doc[Index]);
end;

function SetMaskFx(Doc: TImgDocument; Index: Integer; Density: Integer; Feather: Double): Boolean;
var
  M: TLayerMask;
  A: TAdjustmentObject;
begin
  (* ---- shapemask ---- an adjustment layer's mask *)
  if (Index >= 0) and (Index < Doc.Count) and (Doc[Index] is TAdjustmentObject) then
  begin
    A := TAdjustmentObject(Doc[Index]);
    if IsNan(Feather) or (Feather < 0) then Feather := 0;
    A.MaskDensity := EnsureRange(Density, 0, 255);
    A.MaskFeather := Min(Feather, MaxMaskFeather);
    Doc.Changed;
    Result := True;
    Exit;
  end;
  (* ---- end shapemask ---- *)
  M := OwnMask(Doc, Index);
  Result := M <> nil;
  if not Result then Exit;
  if IsNan(Feather) or (Feather < 0) then Feather := 0;
  M.Density := EnsureRange(Density, 0, 255);
  M.Feather := Min(Feather, MaxMaskFeather);
  Doc.Changed;
end;

function BakeMaskFx(Doc: TImgDocument; Index: Integer): Boolean;
var
  M, E: TLayerMask;
  O: TImgObject;
  A: TAdjustmentObject;
  R: TRaster;
begin
  (* ---- shapemask ---- an adjustment layer: its raster := the effective mask *)
  if (Index >= 0) and (Index < Doc.Count) and (Doc[Index] is TAdjustmentObject) then
  begin
    A := TAdjustmentObject(Doc[Index]);
    Result := True;
    if not A.MaskHasFx then Exit;
    A.MaskFxCanvas := IntRect(0, 0, Doc.Width, Doc.Height);
    R := AdjFxBuild(A);
    try
      A.Raster.Assign(R);
    finally
      R.Free;
    end;
    A.MaskDensity := 255;
    A.MaskFeather := 0;
    FreeAndNil(A.MaskFxCache);
    Doc.Changed;
    Exit;
  end;
  (* ---- end shapemask ---- *)
  M := OwnMask(Doc, Index);
  Result := M <> nil;
  if not Result then Exit;
  if not MaskHasFx(M) then Exit;
  O := Doc[Index];
  M.FxCanvas := IntRect(0, 0, Doc.Width, Doc.Height);
  E := MaskFxBuild(O, M);
  try
    M.Raster.Assign(E.Raster);
    M.Left := E.Left;
    M.Top := E.Top;
    M.DefaultColor := E.DefaultColor;
    M.OwnerLeft := O.Left;
    M.OwnerTop := O.Top;
    M.Density := 255;
    M.Feather := 0;
    FreeAndNil(M.FxCache);
  finally
    E.Free;
  end;
  Doc.Changed;
end;

{ ---- .fxp ---- }

procedure WrU32(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B, 4);
end;

procedure SaveMaskFxChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  M: TLayerMask;
  D: Byte;
  F: Double;
  B: array[0..7] of Byte;
  {$IFDEF ENDIAN_BIG}
  K: Integer;
  T: Byte;
  {$ENDIF}
begin
  for I := 0 to Doc.Count - 1 do
  begin
    M := Doc[I].LayerMask;
    if (M = nil) or Doc[I].IsAdjustment or not MaskHasFx(M) then Continue;
    WrU32(Data, Cardinal(I));
    D := M.Density;
    Data.WriteBuffer(D, 1);
    F := M.Feather;
    Move(F, B, 8);
    {$IFDEF ENDIAN_BIG}
    for K := 0 to 3 do
    begin
      T := B[K];
      B[K] := B[7 - K];
      B[7 - K] := T;
    end;
    {$ENDIF}
    Data.WriteBuffer(B, 8);
  end;
end;

(* ---- shapemask ---- 'AMDF': the same records for adjustment layers *)
procedure SaveAdjMaskFxChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  A: TAdjustmentObject;
  D: Byte;
  F: Double;
  B: array[0..7] of Byte;
  {$IFDEF ENDIAN_BIG}
  K: Integer;
  T: Byte;
  {$ENDIF}
begin
  for I := 0 to Doc.Count - 1 do
  begin
    if not (Doc[I] is TAdjustmentObject) then Continue;
    A := TAdjustmentObject(Doc[I]);
    if not A.MaskHasFx then Continue;
    WrU32(Data, Cardinal(I));
    D := A.MaskDensity;
    Data.WriteBuffer(D, 1);
    F := A.MaskFeather;
    Move(F, B, 8);
    {$IFDEF ENDIAN_BIG}
    for K := 0 to 3 do
    begin
      T := B[K];
      B[K] := B[7 - K];
      B[7 - K] := T;
    end;
    {$ENDIF}
    Data.WriteBuffer(B, 8);
  end;
end;

procedure LoadAdjMaskFxChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, Idx, K: Integer;
  F: Double;
  B: array[0..7] of Byte;
  A: TAdjustmentObject;
begin
  P := Ofs;
  E := Ofs + Len;
  while P + 13 <= E do
  begin
    Idx := Integer(Cardinal(Data[P]) or (Cardinal(Data[P + 1]) shl 8) or (Cardinal(Data[P + 2]) shl 16) or
      (Cardinal(Data[P + 3]) shl 24));
    for K := 0 to 7 do
    {$IFDEF ENDIAN_BIG}
      B[7 - K] := Data[P + 5 + K];
    {$ELSE}
      B[K] := Data[P + 5 + K];
    {$ENDIF}
    Move(B, F, 8);
    if (Idx >= 0) and (Idx < Doc.Count) and (Doc[Idx] is TAdjustmentObject) then
    begin
      A := TAdjustmentObject(Doc[Idx]);
      A.MaskDensity := Data[P + 4];
      if IsNan(F) or IsInfinite(F) or (F < 0) then F := 0;
      A.MaskFeather := Min(F, MaxMaskFeather);
    end;
    Inc(P, 13);
  end;
end;
(* ---- end shapemask ---- *)

procedure LoadMaskFxChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, Idx: Integer;
  F: Double;
  B: array[0..7] of Byte;
  K: Integer;
  M: TLayerMask;
begin
  P := Ofs;
  E := Ofs + Len;
  while P + 13 <= E do
  begin
    Idx := Integer(Cardinal(Data[P]) or (Cardinal(Data[P + 1]) shl 8) or (Cardinal(Data[P + 2]) shl 16) or
      (Cardinal(Data[P + 3]) shl 24));
    for K := 0 to 7 do
    {$IFDEF ENDIAN_BIG}
      B[7 - K] := Data[P + 5 + K];
    {$ELSE}
      B[K] := Data[P + 5 + K];
    {$ENDIF}
    Move(B, F, 8);
    if (Idx >= 0) and (Idx < Doc.Count) and not Doc[Idx].IsAdjustment then
    begin
      M := Doc[Idx].LayerMask;
      if M <> nil then
      begin
        M.Density := Data[P + 4];
        if IsNan(F) or IsInfinite(F) or (F < 0) then F := 0;
        M.Feather := Min(F, MaxMaskFeather);
      end;
    end;
    Inc(P, 13);
  end;
end;

(* ---- shapemask ---- *)

function MaskViewMask(O: TImgObject; out Owned: Boolean): TLayerMask;
var
  M: TLayerMask;
  V: TVecShape;
begin
  Owned := False;
  M := O.LayerMask;
  Result := M;
  if M = nil then Exit;
  M.SyncToOwner(O);
  V := ObjVecMask(O);
  if not M.Enabled then
  begin
    (* the compositors do not keep a disabled mask's effective mask *)
    if (V <> nil) and not V.Disabled then
    begin
      Result := VecMaskBuild(O, V, M, VecMaskDomain(O));
      Owned := True;
    end
    else if MaskHasFx(M) then
    begin
      Result := MaskFxBuild(O, M);
      Owned := True;
    end;
    Exit;
  end;
  if V <> nil then Result := VecMaskOn(O, M)
  else Result := MaskFxOn(O, M);
  if Result = nil then Result := M;
end;

(* ---- end shapemask ---- *)

initialization
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;
  AdjMaskFxHook := AdjMaskFxRaster; (* shapemask *)

finalization
  FreeAndNil(GLock);

end.
