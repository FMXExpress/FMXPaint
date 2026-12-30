program TestMaskFeather;

(*
  FMXPaint - tests for the Density and Feather of layer masks (ImgMaskFx,
  maskfeather workstream).

  - density: every mask value at several densities against
    v' = 255 - d (255 - v) / 255, in the effective mask and in the
    composite (8 and 16 bits);
  - feather: a step edge against a Gaussian of sigma = feather computed
    here by hand; the edge stays at half; the blur reaches out of the
    mask's raster into its DefaultColor area; a mask filling the canvas
    keeps its edges (the canvas edge repeats); feather and density
    together;
  - the cache: a changed pixel, density or feather is seen; a disabled
    mask shows everything;
  - 8 and 16 bits agree; row bands on four threads (HiBandMinPixels = 1)
    give the same image as one thread, also for a part of the image;
  - a vector mask and a feathered raster mask multiply;
  - .fxp round trip (chunk LMDF; none without a setting), PSD round trip
    (the mask parameters; bytes unchanged without a setting), an older
    file's settings kept on the path (VSHP) are adopted;
  - Photoshop's own composites of the corpus (FMX_PSD_CORPUS:
    masks/mask-feather-4, -21, -48, -21-density-50, -fill-21,
    -fill-selection-21, mask-density-layermask): within 2 levels;
  - the commands: object.mask-set density= feather= and object.mask-get,
    undo, refusals, apply with the settings, record -> save -> load ->
    replay.

  Build: fpc -Mdelphi -O2 -Fu<wt>/src -Fi<wt>/src -FU<dir> -FE<dir> tests/TestMaskFeather.dpr
  Uses FMX_TEST_OUT (or the temp folder) for its files. Exit code 1 when
  a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile, ImgJson, ImgMacro, ImgHiBit, ImgHiPar,
  ImgLayers, ImgLayersHi, ImgPsd, ImgPsdLayers, ImgPsdVector, ImgVecMask, ImgMaskFx, ImgMaskCmd;

var
  Passed, Failed: Integer;
  OutDir: string;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

function Near(V, Want, Tol: Integer): Boolean;
begin
  Result := Abs(V - Want) <= Tol;
end;

(* ---------------------------------------------------------------------- *)
(* documents                                                               *)
(* ---------------------------------------------------------------------- *)

(* a black background, an opaque white layer over it all, with a mask:
   white inside R, DefaultColor Def outside its raster MR *)
function MaskDoc(W, H: Integer; const MR, R: TIntRect; Def, Inside, Outside: Byte): TImgDocument;
var
  X, Y: Integer;
  M: TLayerMask;
  O: TImgObject;
  V: Byte;
begin
  Result := TImgDocument.Create(W, H, MakePixel(0, 0, 0, 255));
  O := Result.AddObject('Top');
  O.Raster.Clear(MakePixel(255, 255, 255, 255));
  M := TLayerMask.CreateMask(RectWidth(MR), RectHeight(MR), Outside);
  M.Left := MR.Left;
  M.Top := MR.Top;
  M.DefaultColor := Def;
  M.OwnerLeft := O.Left;
  M.OwnerTop := O.Top;
  for Y := MR.Top to MR.Bottom - 1 do
    for X := MR.Left to MR.Right - 1 do
    begin
      if (X >= R.Left) and (X < R.Right) and (Y >= R.Top) and (Y < R.Bottom) then V := Inside
      else V := Outside;
      M.Raster[X - MR.Left, Y - MR.Top] := MakePixel(V, V, V, 255);
    end;
  O.LayerMask := M;
  Result.Changed;
end;

function Comp8(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  D.Composite(Result);
end;

function Comp16(D: TImgDocument; const CR: TIntRect): TRaster;
var
  H: TRaster16;
begin
  H := TRaster16.Create(0, 0);
  try
    HiLayersRender(D, H, CR);
    Result := TRaster.Create(H.Width, H.Height);
    H.ToRaster(Result);
  finally
    H.Free;
  end;
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
  P, Q: TPixel;
begin
  Result := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then
  begin
    Result := 999;
    Exit;
  end;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    Result := Max(Result, Abs(P.R - Q.R));
    Result := Max(Result, Abs(P.G - Q.G));
    Result := Max(Result, Abs(P.B - Q.B));
    Result := Max(Result, Abs(P.A - Q.A));
  end;
end;

function G(R: TRaster; X, Y: Integer): Integer;
begin
  Result := R.PixelPtr(X, Y)^.G;
end;

(* ---------------------------------------------------------------------- *)
(* density                                                                 *)
(* ---------------------------------------------------------------------- *)

procedure TestDensity;
const
  Dens: array[0..4] of Integer = (0, 64, 128, 191, 255);
var
  D: TImgDocument;
  K, V, Bad, Want: Integer;
  E: TLayerMask;
  R, R16: TRaster;
begin
  (* the effective mask, every value *)
  D := MaskDoc(256, 4, IntRect(0, 0, 256, 4), IntRect(0, 0, 0, 0), 0, 0, 0);
  try
    for V := 0 to 255 do
      D[1].LayerMask.Raster[V, 0] := MakePixel(V, V, V, 255);
    for K := 0 to High(Dens) do
    begin
      D[1].LayerMask.Density := Dens[K];
      E := MaskFxBuild(D[1], D[1].LayerMask);
      try
        Bad := 0;
        for V := 0 to 255 do
        begin
          Want := Round(255 - Dens[K] / 255 * (255 - V));
          if not Near(E.ValueAt(V, 0), Want, 1) then Inc(Bad);
        end;
        Check(Bad = 0, Format('density %d: v'' = 255 - d(255 - v) for every v (%d off)', [Dens[K], Bad]));
        Check(E.ValueAt(1000, 1000) = Round(255 - Dens[K] / 255 * 255),
          Format('density %d: outside the raster the default is lifted too', [Dens[K]]));
        Check(MaskDensityValue(0, Dens[K]) = Round(255 - Dens[K]), 'MaskDensityValue');
      finally
        E.Free;
      end;
    end;
    (* the composite: white over black, so the grey IS the mask value *)
    D[1].LayerMask.Density := 128;
    D.Changed;
    R := Comp8(D);
    try
      Bad := 0;
      for V := 0 to 255 do
        if not Near(G(R, V, 0), Round(255 - 128 / 255 * (255 - V)), 1) then Inc(Bad);
      Check(Bad = 0, Format('density 50%%: the 8-bit composite (%d off)', [Bad]));
      Check(Near(G(R, 100, 2), 255 - 128, 1), 'density 50%: the default (black) area is half shown');
      HiSetDocumentDepth(D, 16);
      R16 := Comp16(D, IntRect(0, 0, 256, 4));
      try
        Check(MaxDiff(R, R16) <= 1, Format('density: 16 bits agree with 8 (%d)', [MaxDiff(R, R16)]));
      finally
        R16.Free;
      end;
    finally
      R.Free;
    end;
    Check(DensityFromPercent(50) = 128, 'percent 50 -> 128');
    Check(DensityFromPercent(100) = 255, 'percent 100 -> 255');
    Check(DensityFromPercent(0) = 0, 'percent 0 -> 0');
    Check(Round(DensityPercent(128)) = 50, '128 -> 50 %');
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* feather                                                                 *)
(* ---------------------------------------------------------------------- *)

(* a step from 0 (x < E) to 255 blurred by a Gaussian of sigma S, by hand:
   the sum of the sampled Gaussian's weights over the white side *)
function GaussStep(X, E: Integer; S: Double): Double;
var
  K: Integer;
  W, Sum, SW: Double;
begin
  Sum := 0;
  SW := 0;
  for K := -Ceil(5 * S) to Ceil(5 * S) do
  begin
    W := Exp(-(K * K) / (2 * S * S));
    SW := SW + W;
    if X + K >= E then Sum := Sum + W;
  end;
  Result := 255 * Sum / SW;
end;

procedure TestFeather;
const
  Fs: array[0..2] of Double = (2, 4, 9);
var
  D: TImgDocument;
  R, R2: TRaster;
  K, X, Y, Bad, Worst: Integer;
  F: Double;
begin
  (* a step edge at x = 60 in the middle of a 120 x 40 mask: white right *)
  for K := 0 to High(Fs) do
  begin
    F := Fs[K];
    D := MaskDoc(120, 40, IntRect(0, 0, 120, 40), IntRect(60, 0, 120, 40), 0, 255, 0);
    try
      D[1].LayerMask.Feather := F;
      D.Changed;
      R := Comp8(D);
      try
        Bad := 0;
        Worst := 0;
        for X := 20 to 100 do
        begin
          Worst := Max(Worst, Abs(G(R, X, 20) - Round(GaussStep(X, 60, F))));
          if not Near(G(R, X, 20), Round(GaussStep(X, 60, F)), 3) then Inc(Bad);
        end;
        Check(Bad = 0, Format('feather %g: a step edge matches a Gaussian of sigma %g by hand (worst %d)',
          [F, F, Worst]));
        Check(Near(G(R, 59, 20) + G(R, 60, 20), 255, 3), Format('feather %g: the edge stays at half', [F]));
        Check((G(R, 60 - Ceil(F), 20) > 0) and (G(R, 59 + Ceil(F), 20) < 255),
          Format('feather %g: soft on both sides', [F]));
        Check((G(R, 5, 20) = 0) and (G(R, 115, 20) = 255), Format('feather %g: far away unchanged', [F]));
        (* the column stays the same top to bottom: the canvas edge repeats *)
        Check((G(R, 70, 0) = G(R, 70, 20)) and (G(R, 70, 39) = G(R, 70, 20)),
          Format('feather %g: the canvas edges keep the mask', [F]));
      finally
        R.Free;
      end;
    finally
      D.Free;
    end;
  end;
  (* the blur reaches out of the raster into the DefaultColor area: a
     white 40 x 20 mask raster (default black) in a 120 x 60 document *)
  D := MaskDoc(120, 60, IntRect(40, 20, 80, 40), IntRect(40, 20, 80, 40), 0, 255, 255);
  try
    D[1].LayerMask.Feather := 4;
    D.Changed;
    R := Comp8(D);
    try
      Check((G(R, 38, 30) > 0) and (G(R, 38, 30) < 128), Format('feather: shows past the raster (%d)', [G(R, 38, 30)]));
      Check(G(R, 41, 30) < 255, Format('feather: fades in from the default inside the raster (%d)', [G(R, 41, 30)]));
      Check(Near(G(R, 39, 30) + G(R, 40, 30), 255, 3), 'feather: the raster''s edge stays at half');
      Check(G(R, 20, 30) = 0, 'feather: far outside hidden');
      Check(Near(G(R, 60, 30), 255, 4), Format('feather: the middle shown (%d)', [G(R, 60, 30)]));
      (* density with feather: the hidden side lifted after the blur *)
      D[1].LayerMask.Density := 128;
      D.Changed;
      R2 := Comp8(D);
      try
        Check(Near(G(R2, 20, 30), 127, 1), 'feather + density: far outside half shown');
        Check(Near(G(R2, 38, 30), Round(255 - 128 / 255 * (255 - G(R, 38, 30))), 1),
          'feather + density: density of the feathered value');
      finally
        R2.Free;
      end;
      (* the cache sees a pixel change, a feather change, a disabled mask *)
      D[1].LayerMask.Density := 255;
      for X := 18 to 22 do
        for Y := 8 to 12 do D[1].LayerMask.Raster[X, Y] := MakePixel(0, 0, 0, 255);
      D.Changed;
      R2 := Comp8(D);
      try
        Check(G(R2, 60, 30) < G(R, 60, 30) - 20, Format('cache: a painted pixel is seen (%d)', [G(R2, 60, 30)]));
      finally
        R2.Free;
      end;
      D[1].LayerMask.Feather := 0;
      D.Changed;
      R2 := Comp8(D);
      try
        Check((G(R2, 38, 30) = 0) and (G(R2, 41, 30) = 255), 'cache: feather 0 is hard again');
      finally
        R2.Free;
      end;
      D[1].LayerMask.Feather := 6;
      D[1].LayerMask.Enabled := False;
      D.Changed;
      R2 := Comp8(D);
      try
        Check(G(R2, 5, 5) = 255, 'a disabled feathered mask shows everything');
      finally
        R2.Free;
      end;
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
  (* a mask filling the canvas (default white past it): its edges stay *)
  D := MaskDoc(60, 40, IntRect(0, 0, 60, 40), IntRect(0, 0, 0, 0), 255, 0, 0);
  try
    D[1].LayerMask.Feather := 10;
    D.Changed;
    R := Comp8(D);
    try
      Check((G(R, 0, 0) = 0) and (G(R, 59, 39) = 0), 'a black mask filling the canvas stays black at the corners');
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* 8 / 16 bits, bands, a moved object, a group, a vector mask             *)
(* ---------------------------------------------------------------------- *)

procedure SetKnot(var K: TVecKnot; X, Y: Double);
begin
  K.X := X;
  K.Y := Y;
  K.InX := X;
  K.InY := Y;
  K.OutX := X;
  K.OutY := Y;
  K.Linked := False;
end;

procedure TestBits;
var
  D: TImgDocument;
  R8, R16, RB, RP: TRaster;
  V: TVecShape;
  M: TLayerMask;
  W: Integer;
begin
  D := MaskDoc(96, 64, IntRect(20, 10, 70, 50), IntRect(30, 20, 60, 40), 0, 255, 40);
  try
    D[1].LayerMask.Feather := 5;
    D[1].LayerMask.Density := 200;
    D.Changed;
    R8 := Comp8(D);
    try
      HiSetDocumentDepth(D, 16);
      HiParallelInstall(1);
      R16 := Comp16(D, IntRect(0, 0, 96, 64));
      try
        Check(MaxDiff(R8, R16) <= 1, Format('16 bits agree with 8 (%d)', [MaxDiff(R8, R16)]));
        HiBandMinPixels := 1;
        HiParallelInstall(4);
        RB := Comp16(D, IntRect(0, 0, 96, 64));
        try
          Check(MaxDiff(R16, RB) = 0, 'row bands on four threads give the same image');
        finally
          RB.Free;
        end;
        RP := Comp16(D, IntRect(15, 7, 61, 33));
        try
          Check((RP.Width = 46) and (G(RP, 10, 5) = G(R16, 25, 12)) and (G(RP, 40, 20) = G(R16, 55, 27)),
            'a part of the image in bands matches the whole');
        finally
          RP.Free;
        end;
        (* a fresh document: built in bands from the start *)
        D[1].LayerMask.Feather := 7;
        D.Changed;
        RB := Comp16(D, IntRect(0, 0, 96, 64));
        HiParallelInstall(1);
        HiBandMinPixels := 65536;
        RP := Comp16(D, IntRect(0, 0, 96, 64));
        try
          Check(MaxDiff(RB, RP) = 0, 'a mask rebuilt while bands run gives the one-thread image');
        finally
          RP.Free;
          RB.Free;
        end;
      finally
        R16.Free;
      end;
    finally
      R8.Free;
    end;
  finally
    HiParallelInstall(1);
    HiBandMinPixels := 65536;
    D.Free;
  end;
  (* a moved object: a linked mask moves with it, the feather too *)
  D := MaskDoc(96, 64, IntRect(20, 10, 70, 50), IntRect(30, 20, 60, 40), 0, 255, 0);
  try
    D[1].LayerMask.Feather := 3;
    D.Changed;
    R8 := Comp8(D);
    try
      D[1].Raster.SetSize(96 + 10, 64);
      D[1].Raster.Clear(MakePixel(255, 255, 255, 255));
      D[1].Left := 0;
      D.Changed;
      D[1].Left := 10;
      D[1].Raster.SetSize(86, 64);
      D[1].Raster.Clear(MakePixel(255, 255, 255, 255));
      D.Changed;
      R16 := Comp8(D);
      try
        Check(G(R16, 45 + 10, 30) = G(R8, 45, 30), 'a moved object''s feathered mask moves with it');
        Check(G(R16, 31 + 10, 30) = G(R8, 31, 30), 'the feathered edge moves with it');
      finally
        R16.Free;
      end;
    finally
      R8.Free;
    end;
  finally
    D.Free;
  end;
  (* a vector mask and a feathered raster mask multiply *)
  D := MaskDoc(80, 40, IntRect(0, 0, 80, 40), IntRect(0, 0, 40, 40), 0, 255, 0);
  try
    V := TVecShape.Create;
    V.Key := 'vmsk';
    V.Version := 3;
    SetLength(V.Subpaths, 1);
    V.Subpaths[0].Closed := True;
    V.Subpaths[0].Op := 1;
    SetLength(V.Subpaths[0].Knots, 4);
    SetKnot(V.Subpaths[0].Knots[0], 20, 0);
    SetKnot(V.Subpaths[0].Knots[1], 80, 0);
    SetKnot(V.Subpaths[0].Knots[2], 80, 40);
    SetKnot(V.Subpaths[0].Knots[3], 20, 40);
    SetObjVecShape(D[1], V);
    VecMaskSetup(D[1], 255, 0, 255, 0);
    D[1].LayerMask.Feather := 4;
    D.Changed;
    R8 := Comp8(D);
    try
      Check(G(R8, 10, 20) = 0, 'vector x raster: hidden by the path');
      Check(Near(G(R8, 30, 20), 255, 1), 'vector x raster: shown by both');
      Check(G(R8, 60, 20) = 0, 'vector x raster: hidden by the raster mask');
      Check(Near(G(R8, 39, 20) + G(R8, 40, 20), 255, 3), 'vector x raster: the raster mask''s edge feathered');
      (* the same through ImgVecMask's own path, 16 bits *)
      HiSetDocumentDepth(D, 16);
      R16 := Comp16(D, IntRect(0, 0, 80, 40));
      try
        Check(MaxDiff(R8, R16) <= 1, '16-bit vector x feathered raster agree with 8');
      finally
        R16.Free;
      end;
    finally
      R8.Free;
    end;
    (* an older file kept the user settings on the path *)
    M := D[1].LayerMask;
    M.Density := 255;
    M.Feather := 0;
    V := ObjVecShapeRaw(D[1]);
    V.UDensity := 100;
    V.UFeather := 3;
    VecMaskAdoptUser(D[1]);
    Check((M.Density = 100) and (Abs(M.Feather - 3) < 1e-9) and (V.UDensity = 255) and (V.UFeather = 0),
      'an older file''s user density / feather move to the raster mask');
    W := Length(MaskParamBytes(D[1]));
    Check(W = 1 + 1 + 8, Format('PSD parameters: user density and feather (%d bytes)', [W]));
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* files                                                                   *)
(* ---------------------------------------------------------------------- *)

function SaveFxp(D: TImgDocument): TBytes;
var
  S: TMemoryStream;
begin
  S := TMemoryStream.Create;
  try
    SaveNativeToStream(D, S);
    SetLength(Result, S.Size);
    if S.Size > 0 then Move(S.Memory^, Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function LoadFxp(const B: TBytes): TImgDocument;
var
  S: TMemoryStream;
begin
  S := TMemoryStream.Create;
  try
    if Length(B) > 0 then S.WriteBuffer(B[0], Length(B));
    S.Position := 0;
    Result := LoadNativeFromStream(S);
  finally
    S.Free;
  end;
end;

function SavePsd(D: TImgDocument): TBytes;
var
  S: TMemoryStream;
begin
  S := TMemoryStream.Create;
  try
    SavePsdToStream(D, S);
    SetLength(Result, S.Size);
    if S.Size > 0 then Move(S.Memory^, Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function LoadPsd(const B: TBytes): TImgDocument;
var
  S: TMemoryStream;
begin
  S := TMemoryStream.Create;
  try
    if Length(B) > 0 then S.WriteBuffer(B[0], Length(B));
    S.Position := 0;
    Result := LoadPsdFromStream(S);
  finally
    S.Free;
  end;
end;

function HasTag(const B: TBytes; const Tag: string): Boolean;
var
  I, K: Integer;
  Ok: Boolean;
begin
  Result := False;
  for I := 0 to Length(B) - Length(Tag) do
  begin
    Ok := True;
    for K := 1 to Length(Tag) do
      if B[I + K - 1] <> Ord(Tag[K]) then
      begin
        Ok := False;
        Break;
      end;
    if Ok then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

function SameBytes(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

procedure TestFiles;
var
  D, D2: TImgDocument;
  B, B2: TBytes;
  R, R2: TRaster;
  Bits: Integer;
begin
  for Bits := 8 to 9 do
  begin
    D := MaskDoc(64, 40, IntRect(10, 5, 50, 35), IntRect(20, 10, 40, 30), 0, 255, 30);
    try
      if Bits = 9 then HiSetDocumentDepth(D, 16);
      (* without settings: no LMDF chunk, no PSD parameters *)
      B := SaveFxp(D);
      Check(not HasTag(B, 'LMDF'), 'fxp: no LMDF chunk without a setting');
      B := SavePsd(D);
      Check(SameBytes(B, SavePsd(D)), 'psd: the same bytes twice');
      (* settings set and taken back: the same bytes as never set *)
      D[1].LayerMask.Density := 10;
      D[1].LayerMask.Feather := 2;
      Check(not SameBytes(B, SavePsd(D)), 'psd: the settings change the file');
      D[1].LayerMask.Density := 255;
      D[1].LayerMask.Feather := 0;
      Check(SameBytes(B, SavePsd(D)), 'psd: without settings the file is as before (no parameters)');
      D2 := LoadPsd(B);
      try
        Check((D2[1].LayerMask <> nil) and (D2[1].LayerMask.Density = 255) and (D2[1].LayerMask.Feather = 0),
          'psd: no settings read back');
      finally
        D2.Free;
      end;
      D[1].LayerMask.Density := 140;
      D[1].LayerMask.Feather := 3.5;
      D.Changed;
      R := Comp8(D);
      try
        (* .fxp *)
        B := SaveFxp(D);
        Check(HasTag(B, 'LMDF'), 'fxp: the LMDF chunk is written');
        D2 := LoadFxp(B);
        try
          Check((D2[1].LayerMask <> nil) and (D2[1].LayerMask.Density = 140) and
            (Abs(D2[1].LayerMask.Feather - 3.5) < 1e-12), Format('fxp (%d bits): density and feather read back', [(Bits - 8) * 8 + 8]));
          R2 := Comp8(D2);
          try
            Check(MaxDiff(R, R2) = 0, 'fxp: the same image');
          finally
            R2.Free;
          end;
          Check(SameBytes(B, SaveFxp(D2)), 'fxp: saved again byte for byte');
        finally
          D2.Free;
        end;
        (* PSD *)
        B := SavePsd(D);
        D2 := LoadPsd(B);
        try
          Check((D2[1].LayerMask <> nil) and (D2[1].LayerMask.Density = 140) and
            (Abs(D2[1].LayerMask.Feather - 3.5) < 1e-12), 'psd: density and feather read back');
          R2 := Comp8(D2);
          try
            Check(MaxDiff(R, R2) <= 1, Format('psd: the same image (%d)', [MaxDiff(R, R2)]));
          finally
            R2.Free;
          end;
          B2 := SavePsd(D2);
          Check(SameBytes(B2, SavePsd(D2)), 'psd: the read-back file saved twice gives the same bytes');
        finally
          D2.Free;
        end;
      finally
        R.Free;
      end;
    finally
      D.Free;
    end;
  end;
  (* an older reader: a chunk it does not know is skipped (the masks
     still load, without the settings) *)
  D := MaskDoc(32, 32, IntRect(0, 0, 32, 32), IntRect(8, 8, 24, 24), 0, 255, 0);
  try
    D[1].LayerMask.Feather := 2;
    B := SaveFxp(D);
    Check(Pos('LMSK', TEncoding.ASCII.GetString(B)) < Pos('LMDF', TEncoding.ASCII.GetString(B)),
      'fxp: LMDF comes after LMSK');
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Photoshop's own composites                                              *)
(* ---------------------------------------------------------------------- *)

function OverWhite(D: TImgDocument): TRaster;
var
  I: Integer;
  P, W: TPixel;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    P := Result.Data[I];
    W := MakePixel(255, 255, 255, 255);
    BlendPixel(W, P, bmNormal, 255);
    Result.Data[I] := W;
  end;
end;

procedure TestCorpus;
const
  Files: array[0..7] of string = ('masks/mask-feather-4.psd', 'masks/mask-feather-21.psd',
    'masks/mask-feather-48.psd', 'masks/mask-feather-21-density-50.psd', 'masks/mask-feather-fill-21.psd',
    'masks/mask-feather-fill-selection-21.psd', 'mask-density-layermask.psd',
    'masks/mask-feather-user-21-vector-10.psd');
var
  Root, FN: string;
  I, Md: Integer;
  Ed, Pv: TImgDocument;
  A, B: TRaster;
begin
  Root := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if (Root = '') or not FileExists(IncludeTrailingPathDelimiter(Root) + Files[0]) then
  begin
    WriteLn('(no PSD corpus: FMX_PSD_CORPUS; the corpus checks are skipped)');
    Exit;
  end;
  for I := 0 to High(Files) do
  begin
    FN := IncludeTrailingPathDelimiter(Root) + StringReplace(Files[I], '/', PathDelim, [rfReplaceAll]);
    if not FileExists(FN) then
    begin
      Check(False, 'corpus file missing: ' + Files[I]);
      Continue;
    end;
    PsdForcePreview := True;
    try
      Pv := LoadImageFile(FN);
    finally
      PsdForcePreview := False;
    end;
    Ed := LoadImageFile(FN);
    try
      A := OverWhite(Ed);
      B := OverWhite(Pv);
      try
        Md := MaxDiff(A, B);
        Check(Md <= 2, Format('corpus %s: Photoshop''s composite within 2 levels (%d)', [Files[I], Md]));
        Check(Pos('density or feather', PsdLastReasons) = 0, 'corpus ' + Files[I] + ': no reason named');
      finally
        A.Free;
        B.Free;
      end;
      if I = 3 then
        Check((Ed[1].LayerMask <> nil) and (Ed[1].LayerMask.Density = 128) and
          (Abs(Ed[1].LayerMask.Feather - 21) < 1e-9), 'corpus: density 128 and feather 21 read');
    finally
      Ed.Free;
      Pv.Free;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* commands                                                                *)
(* ---------------------------------------------------------------------- *)

var
  LastError: string;

function RunCmd(D: TImgDocument; U: TUndoStack; const Id: string; P: TMacroParams): Boolean;
var
  Cmd: TMacroCommand;
  R: TMacroParams;
begin
  Result := False;
  LastError := '';
  Cmd := FindMacroCommand(Id);
  if Cmd = nil then
  begin
    LastError := 'unknown command ' + Id;
    Exit;
  end;
  try
    R := ResolveMacroParams(Cmd, P);
  except
    on E: EMacroError do
    begin
      LastError := E.Message;
      Exit;
    end;
  end;
  try
    U.Push(Cmd.Caption);
    try
      Cmd.Exec(Cmd, D, R, nil);
    except
      on E: EMacroError do
      begin
        LastError := E.Message;
        U.Undo;
        Exit;
      end;
    end;
    D.Changed;
    MacroRecorder.Add(Id, R);
    Result := True;
  finally
    R.Free;
  end;
end;

procedure ParseArgs(P: TMacroParams; const Args: string);
var
  L: TStringList;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Delimiter := ' ';
    L.StrictDelimiter := True;
    L.DelimitedText := Args;
    for I := 0 to L.Count - 1 do
      if Pos('=', L[I]) > 0 then P.SetStr(L.Names[I], L.ValueFromIndex[I]);
  finally
    L.Free;
  end;
end;

function Run(D: TImgDocument; U: TUndoStack; const Id, Args: string): Boolean;
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    ParseArgs(P, Args);
    Result := RunCmd(D, U, Id, P);
  finally
    P.Free;
  end;
end;

function Query(D: TImgDocument; const Args: string): TJsonNode;
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    ParseArgs(P, Args);
    Result := JsonParse(RunMacroQuery(D, MaskGetId, P));
  finally
    P.Free;
  end;
end;

procedure TestCommands;
var
  D, D2: TImgDocument;
  U: TUndoStack;
  N: TJsonNode;
  R, R2, R0: TRaster;
  M: TMacro;
  FN: string;
begin
  D := MaskDoc(64, 40, IntRect(10, 5, 50, 35), IntRect(20, 10, 40, 30), 0, 255, 0);
  U := TUndoStack.Create(D);
  try
    D.ActiveIndex := 1;
    R0 := Comp8(D);
    N := Query(D, '');
    try
      Check((N.Find('density').Num = 100) and (N.GetInt('density_raw') = 255) and
        (N.Find('feather').Num = 0), 'mask-get: no settings at first');
    finally
      N.Free;
    end;
    MacroRecorder.Start('Mask properties');
    Check(Run(D, U, MaskSetId, 'density=50 feather=4.5'), 'mask-set density=50 feather=4.5 ' + LastError);
    Check((D[1].LayerMask.Density = 128) and (Abs(D[1].LayerMask.Feather - 4.5) < 1e-9),
      'mask-set: the mask has the settings');
    N := Query(D, 'index=1');
    try
      Check((Abs(N.Find('density').Num - 50.2) < 0.01) and (N.GetInt('density_raw') = 128) and
        (Abs(N.Find('feather').Num - 4.5) < 1e-9), 'mask-get reports density and feather');
      Check(N.GetInt('effective_mean') > N.GetInt('mean'), 'mask-get: the effective mean is lifted by density');
    finally
      N.Free;
    end;
    R := Comp8(D);
    try
      Check(MaxDiff(R, R0) > 50, 'mask-set: the image changes');
      Check(Run(D, U, MaskSetId, 'feather=0'), 'mask-set feather=0 alone');
      Check((D[1].LayerMask.Density = 128) and (D[1].LayerMask.Feather = 0), 'mask-set: density kept');
      U.Undo;
      Check((D[1].LayerMask.Density = 128) and (Abs(D[1].LayerMask.Feather - 4.5) < 1e-9), 'undo: feather back');
      R2 := Comp8(D);
      try
        Check(MaxDiff(R, R2) = 0, 'undo: the image back');
      finally
        R2.Free;
      end;
      U.Undo;
      Check((D[1].LayerMask.Density = 255) and (D[1].LayerMask.Feather = 0), 'undo: no settings again');
      R2 := Comp8(D);
      try
        Check(MaxDiff(R0, R2) = 0, 'undo: the first image back');
      finally
        R2.Free;
      end;
      U.Redo;
      Check((D[1].LayerMask.Density = 128) and (Abs(D[1].LayerMask.Feather - 4.5) < 1e-9), 'redo');
      (* refusals *)
      Check(not Run(D, U, MaskSetId, 'index=0 density=40'), 'mask-set: an object without a mask is refused');
      Check(not Run(D, U, MaskSetId, 'density=140'), 'mask-set: density over 100 is refused');
      Check(not Run(D, U, MaskSetId, 'feather=-2'), 'mask-set: a negative feather is refused');
      Check(D[1].LayerMask.Density = 128, 'refusals change nothing');
      M := MacroRecorder.Stop;
      try
        FN := IncludeTrailingPathDelimiter(OutDir) + 'maskfeather.fxm';
        M.SaveToFile(FN);
        M.Free;
        M := TMacro.Create;
        M.LoadFromFile(FN);
        DeleteFile(FN);
        D2 := MaskDoc(64, 40, IntRect(10, 5, 50, 35), IntRect(20, 10, 40, 30), 0, 255, 0);
        try
          D2.ActiveIndex := 1;
          PlayMacro(M, D2);
          Check((D2[1].LayerMask.Density = 128) and (D2[1].LayerMask.Feather = 0),
            'replay: the recorded settings (both steps, as the recorder kept them)');
          D2[1].LayerMask.Feather := 4.5;
          D2.Changed;
          R2 := Comp8(D2);
          try
            Check(MaxDiff(R, R2) = 0, 'replay: the same image');
          finally
            R2.Free;
          end;
        finally
          D2.Free;
        end;
      finally
        M.Free;
      end;
      (* apply with the settings: the object's alpha is the effective mask *)
      Check(Run(D, U, MaskApplyId, ''), 'mask-apply ' + LastError);
      Check(D[1].LayerMask = nil, 'mask-apply: the mask is gone');
      R2 := Comp8(D);
      try
        Check(MaxDiff(R, R2) <= 1, Format('mask-apply: the image keeps density and feather (%d)', [MaxDiff(R, R2)]));
      finally
        R2.Free;
      end;
      U.Undo;
      Check((D[1].LayerMask <> nil) and (D[1].LayerMask.Density = 128), 'undo apply: the mask and its settings');
    finally
      R.Free;
    end;
    R0.Free;
  finally
    U.Free;
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := GetTempDir;
  TestDensity;
  TestFeather;
  TestBits;
  TestFiles;
  TestCorpus;
  TestCommands;
  WriteLn(Format('TestMaskFeather: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
