program TestAdjust;

(*
  FMXPaint - engine tests for ImgAdjust (adjustment layers).

  The central check: compositing a document with an adjustment layer gives
  exactly the pixels of applying the same tone command destructively to the
  flattened picture below it (ImgTone lookup tables or the ImgFilters
  effect), also with masks, opacity, blend modes and several adjustments in
  a stack. Then cache invalidation, merge / flatten / export, clone, the
  .fxp round trip (including what an older reader sees) and undo.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTone, ImgFilters, ImgUndo, ImgFile, ImgPsd,
  ImgTiff, ImgPng, ImgPaint, ImgAdjust,
  ImgAdjustMore, ImgHiBit, ImgPsdLayers; (* smartadj *)

var
  Passed, Failed: Integer;
  Seed: Cardinal = 12345;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

(* a colourful opaque "photo" *)
function MakePhoto(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[X, Y] := MakePixel(Clamp255((X * 255) div Max(1, W - 1) + Rnd(40) - 20),
        Clamp255((Y * 255) div Max(1, H - 1) + Rnd(40) - 20),
        Clamp255(128 + Round(100 * Sin((X + Y) / 7)) + Rnd(30)), 255);
end;

(* background photo plus a half-transparent object offset inside the image *)
function MakeDoc: TImgDocument;
var
  O: TImgObject;
  X, Y: Integer;
  Ph: TRaster;
begin
  Seed := 12345; (* every call builds the same picture *)
  Result := TImgDocument.Create(64, 48, clWhitePx);
  Ph := MakePhoto(64, 48);
  try
    Result[0].Raster.Assign(Ph);
  finally
    Ph.Free;
  end;
  O := TImgObject.Create('Spot', 24, 20);
  O.Left := 10;
  O.Top := 6;
  for Y := 0 to 19 do
    for X := 0 to 23 do
      O.Raster[X, Y] := MakePixel(200, 40 + X * 5, 90, Clamp255(60 + X * 8));
  Result.AddObject(O);
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(A.PixelPtr(0, 0), B.PixelPtr(0, 0), A.Width * A.Height * 4));
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(999);
  for I := 0 to A.Width * A.Height - 1 do
  begin
    Result := Max(Result, Abs(A.Data[I].R - B.Data[I].R));
    Result := Max(Result, Abs(A.Data[I].G - B.Data[I].G));
    Result := Max(Result, Abs(A.Data[I].B - B.Data[I].B));
    Result := Max(Result, Abs(A.Data[I].A - B.Data[I].A));
  end;
end;

function Comp(Doc: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  Doc.Composite(Result, False);
end;

(* composite of a fresh copy (no caches) *)
function FreshComp(Doc: TImgDocument): TRaster;
var
  C: TImgDocument;
begin
  C := Doc.Clone;
  try
    Result := Comp(C);
  finally
    C.Free;
  end;
end;

function Pt(X, Y: Integer): TCurvePoint;
begin
  Result.X := X;
  Result.Y := Y;
end;

(* the destructive reference for each type *)
procedure ReferenceOp(R: TRaster; const P: TAdjustParams);
var
  L: TToneLuts;
begin
  case P.Kind of
    akLevels:
      begin
        LevelsSetToLuts(P.Levels, L);
        IdentityLut(L.A);
        ApplyToneLuts(R, nil, 0, 0, L);
      end;
    akCurves:
      begin
        CurveSetToLuts(P.Curves, L);
        IdentityLut(L.A);
        ApplyToneLuts(R, nil, 0, 0, L);
      end;
    akBrightContrast:
      ApplyFilter(FindFilter('Brightness/Contrast'), R, nil, 0, 0, [P.Brightness, P.Contrast], clBlackPx);
    akHueSat:
      ApplyFilter(FindFilter('Hue/Saturation/Lightness'), R, nil, 0, 0,
        [P.Hue, P.Saturation, P.Lightness], clBlackPx);
    akInvert:
      ApplyFilter(FindFilter('Invert'), R, nil, 0, 0, [], clBlackPx);
    akThreshold:
      ApplyFilter(FindFilter('Threshold'), R, nil, 0, 0, [P.Threshold], clBlackPx);
    akPosterize:
      ApplyFilter(FindFilter('Posterize'), R, nil, 0, 0, [P.PosterizeLevels], clBlackPx);
    akFilter:
      ApplyFilter(FindFilter(P.FilterName), R, nil, 0, 0,
        [P.FilterParams[0], P.FilterParams[1], P.FilterParams[2]], P.FilterColor);
  else
    ApplyAdjustParams(R, P);
  end;
end;

(* ---- smartadj ---- *)
function StrBytes(const S: string): TBytes;
begin
  SetLength(Result, Length(S));
  if S <> '' then Move(S[1], Result[0], Length(S));
end;

(* a 2x2x2 .cube table: identity, or red and blue swapped *)
function CubeBytes(Swap: Boolean): TBytes;
var
  S: string;
  R, G, B: Integer;
begin
  S := 'TITLE "t"'#10'# comment'#10'LUT_3D_SIZE 2'#10;
  for B := 0 to 1 do
    for G := 0 to 1 do
      for R := 0 to 1 do
        if Swap then S := S + Format('%d %d %d'#10, [B, G, R])
        else S := S + Format('%d %d %d'#10, [R, G, B]);
  Result := StrBytes(S);
end;
(* ---- end smartadj ---- *)

function SampleParams(K: TAdjustKind): TAdjustParams;
begin
  Result := AdjustDefaults(K);
  case K of
    akLevels:
      begin
        Result.Levels[tcMaster].InBlack := 20;
        Result.Levels[tcMaster].InWhite := 230;
        Result.Levels[tcMaster].Gamma := 1.4;
        Result.Levels[tcRed].OutWhite := 220;
      end;
    akCurves:
      begin
        CurveAddPoint(Result.Curves.Points[tcMaster], 64, 40);
        CurveAddPoint(Result.Curves.Points[tcMaster], 180, 210);
        CurveAddPoint(Result.Curves.Points[tcBlue], 128, 150);
      end;
    akBrightContrast:
      begin
        Result.Brightness := 15;
        Result.Contrast := 30;
      end;
    akHueSat:
      begin
        Result.Hue := 60;
        Result.Saturation := 40;
        Result.Lightness := -10;
      end;
    akColorBalance:
      begin
        Result.Balance[0][2] := 30;
        Result.Balance[1][0] := 25;
        Result.Balance[2][1] := -20;
      end;
    akExposure:
      begin
        Result.Exposure := 0.7;
        Result.ExpGamma := 1.2;
      end;
    akThreshold: Result.Threshold := 110;
    akPosterize: Result.PosterizeLevels := 5;
    akGradientMap:
      begin
        Result.GradStart := MakePixel(20, 0, 80);
        Result.GradEnd := MakePixel(255, 220, 120);
      end;
    akChannelMixer:
      begin
        Result.Mixer[0][1] := 30;
        Result.Mixer[0][0] := 70;
        Result.Mixer[2][3] := 10;
      end;
    akPhotoFilter: Result.PhotoDensity := 60;
    akFilter:
      begin
        Result := AdjustFilterDefaults('Gaussian Blur');
        Result.FilterParams[0] := 2.5;
      end;
    (* ---- smartadj ---- *)
    akBlackWhite:
      begin
        Result.More.BW[0] := 70;
        Result.More.BW[4] := -20;
        Result.More.BWTint := True;
      end;
    akSelectiveColor:
      begin
        Result.More.Sel[0][0] := -40;
        Result.More.Sel[4][2] := 30;
        Result.More.Sel[8][3] := 15;
      end;
    akVibrance:
      begin
        Result.More.Vibrance := 50;
        Result.More.VibSaturation := -10;
      end;
    akColorLookup:
      begin
        Result.More.LutName := 'swap';
        Result.More.LutFormat := 'CUBE';
        Result.More.LutFile := CubeBytes(True);
        MoreCompileLut(Result.More);
      end;
    (* ---- end smartadj ---- *)
  end;
end;

(* ---------------------------------------------------------------------- *)

procedure TestEveryType;
var
  K: TAdjustKind;
  Doc: TImgDocument;
  Below, Got: TRaster;
  P: TAdjustParams;
begin
  for K := Low(TAdjustKind) to High(TAdjustKind) do
  begin
    Doc := MakeDoc;
    try
      Below := Comp(Doc);
      try
        P := SampleParams(K);
        AddAdjustmentLayer(Doc, P);
        Check(Doc.HasAdjustments, AdjustKindNames[K] + ': document has adjustments');
        ReferenceOp(Below, P);
        Got := Comp(Doc);
        try
          Check(SameRaster(Got, Below), AdjustKindNames[K] + ': layer = destructive op on the flattened image');
        finally
          Got.Free;
        end;
      finally
        Below.Free;
      end;
    finally
      Doc.Free;
    end;
  end;
end;

(* mask values: a diagonal ramp with an erased (transparent) corner *)
procedure PaintMask(A: TAdjustmentObject);
var
  X, Y, V: Integer;
begin
  for Y := 0 to A.Raster.Height - 1 do
    for X := 0 to A.Raster.Width - 1 do
    begin
      V := Clamp255((X + Y) * 3);
      if (X < 8) and (Y < 8) then A.Raster[X, Y] := clTransparentPx
      else A.Raster[X, Y] := MakePixel(V, V, V);
    end;
end;

procedure TestMaskOpacityBlend;
var
  Doc, RefDoc: TImgDocument;
  A: TAdjustmentObject;
  Below, Adj, Ref, Got: TRaster;
  P: TAdjustParams;
  M: TMask;
  X, Y: Integer;
  Dup: TImgObject;
  BM: TBlendMode;
  Op: Integer;
  AllOk: Boolean;
begin
  (* mask only: equals the destructive filter run with the same selection *)
  Doc := MakeDoc;
  try
    Below := Comp(Doc);
    P := SampleParams(akHueSat);
    A := AddAdjustmentLayer(Doc, P);
    PaintMask(A);
    M := TMask.Create(Doc.Width, Doc.Height);
    try
      for Y := 0 to Doc.Height - 1 do
        for X := 0 to Doc.Width - 1 do M[X, Y] := A.MaskAt(X, Y);
      Check(M[2, 2] = 0, 'erased mask pixel = no effect');
      Check(A.MaskAt(-5, -5) = 255, 'outside the mask = full effect');
      ApplyFilter(FindFilter('Hue/Saturation/Lightness'), Below, M, 0, 0, [P.Hue, P.Saturation, P.Lightness], clBlackPx);
      Got := Comp(Doc);
      (* prec14: the layer's mask mix rounds as Photoshop's does (ImgPrec14:
         nested_composition_3, invert_rgb, threshold_grayscale ... now match
         exactly); the selection mix of a destructive filter still truncates *)
      Check(MaxDiff(Got, Below) <= 1, 'masked Hue/Saturation layer = Hue/Saturation applied to that selection (within the rounding of the mask mix)');
      Got.Free;
    finally
      M.Free;
      Below.Free;
    end;
  finally
    Doc.Free;
  end;

  (* opacity, blend mode, mask: equals an adjusted duplicate whose alpha is
     the mask, drawn with the same opacity and mode *)
  AllOk := True;
  for BM := Low(TBlendMode) to High(TBlendMode) do
    for Op := 0 to 2 do
    begin
      Doc := MakeDoc;
      RefDoc := MakeDoc;
      try
        P := SampleParams(akCurves);
        A := AddAdjustmentLayer(Doc, P);
        PaintMask(A);
        A.Opacity := Op * 100 + 40;
        A.BlendMode := BM;
        Adj := Comp(RefDoc);
        ReferenceOp(Adj, P);
        for Y := 0 to Doc.Height - 1 do
          for X := 0 to Doc.Width - 1 do
            Adj.PixelPtr(X, Y)^.A := A.MaskAt(X, Y);
        RefDoc.Flatten;
        Dup := TImgObject.Create('dup', 0, 0);
        Dup.Raster.Assign(Adj);
        Dup.Opacity := A.Opacity;
        Dup.BlendMode := BM;
        RefDoc.AddObject(Dup);
        Adj.Free;
        Ref := Comp(RefDoc);
        Got := Comp(Doc);
        if not SameRaster(Ref, Got) then
        begin
          AllOk := False;
          WriteLn('  blend ', BlendModeName(BM), ' opacity ', A.Opacity, ' max diff ', MaxDiff(Ref, Got));
        end;
        Ref.Free;
        Got.Free;
      finally
        Doc.Free;
        RefDoc.Free;
      end;
    end;
  Check(AllOk, 'every blend mode x 3 opacities with a mask = adjusted duplicate layer');
end;

procedure TestStack;
var
  Doc: TImgDocument;
  A1, A2: TAdjustmentObject;
  Below, Got, Ref: TRaster;
  P1, P2: TAdjustParams;
  Top: TImgObject;
begin
  Doc := MakeDoc;
  try
    Below := Comp(Doc);
    P1 := SampleParams(akLevels);
    P2 := SampleParams(akInvert);
    A1 := AddAdjustmentLayer(Doc, P1);
    A2 := AddAdjustmentLayer(Doc, P2);
    ReferenceOp(Below, P1);
    ReferenceOp(Below, P2);
    Got := Comp(Doc);
    Check(SameRaster(Got, Below), 'Levels then Invert = both in that order');
    Got.Free;
    (* swap the order *)
    Doc.MoveObject(Doc.Count - 1, Doc.Count - 2);
    Check(Doc[Doc.Count - 1] = A1, 'reordered');
    Below.Free;
    Doc.MoveObject(Doc.Count - 1, Doc.Count - 2);
    Doc.MoveObject(Doc.Count - 1, Doc.Count - 2);
    Below := Nil;
    Ref := FreshComp(Doc);
    Got := Comp(Doc);
    Check(SameRaster(Got, Ref), 'composite after reorder = composite of a fresh copy');
    Got.Free;
    Ref.Free;
    (* an object above the adjustments is not adjusted *)
    Top := TImgObject.Create('top', 5, 5);
    Top.Raster.Clear(MakePixel(10, 20, 30));
    Top.Left := 1;
    Top.Top := 1;
    Doc.ActiveIndex := Doc.Count - 1;
    Doc.AddObject(Top);
    Got := Comp(Doc);
    Check((Got[2, 2].R = 10) and (Got[2, 2].G = 20) and (Got[2, 2].B = 30), 'object above the adjustments is untouched');
    Got.Free;
    (* hidden adjustment does nothing *)
    A2.Visible := False;
    A1.Visible := False;
    Got := Comp(Doc);
    Doc.DeleteObject(Doc.Count - 1);
    Ref := TRaster.Create(0, 0);
    Doc.Composite(Ref, False);
    Doc.Free;
    Doc := MakeDoc;
    Below := Comp(Doc);
    Check(SameRaster(Ref, Below), 'hidden adjustments are ignored');
    Got.Free;
    Ref.Free;
    Below.Free;
  finally
    Doc.Free;
  end;
end;

procedure TestRectAndChecker;
var
  Doc: TImgDocument;
  Full, Part, FullC: TRaster;
  A: TAdjustmentObject;
  R: TIntRect;
  X, Y: Integer;
  Ok: Boolean;
begin
  Doc := MakeDoc;
  try
    A := AddAdjustmentLayer(Doc, SampleParams(akHueSat));
    PaintMask(A);
    Full := Comp(Doc);
    Check(Cardinal(CompositePixelAt(Doc, 20, 20)) = Cardinal(Full[20, 20]) , 'CompositePixelAt sees pointwise adjustments');
    Full.Free;
    AddAdjustmentLayer(Doc, SampleParams(akFilter));
    Full := Comp(Doc);
    Part := TRaster.Create(Doc.Width, Doc.Height);
    R := IntRect(5, 7, 33, 29);
    Doc.CompositeRect(Part, R, False);
    Ok := True;
    for Y := R.Top to R.Bottom - 1 do
      for X := R.Left to R.Right - 1 do
        if Cardinal(Part[X, Y]) <> Cardinal(Full[X, Y]) then Ok := False;
    Check(Ok, 'CompositeRect = Composite inside the rectangle (Hue/Sat + blur filter layer)');
    FullC := TRaster.Create(0, 0);
    Doc.Composite(FullC, True);
    Doc.CompositeRect(Part, IntRect(0, 0, Doc.Width, Doc.Height), True);
    Check(SameRaster(FullC, Part), 'CompositeRect with checker = Composite with checker');
    Full.Free;
    Part.Free;
    FullC.Free;
  finally
    Doc.Free;
  end;
end;

procedure TestCache;
var
  Doc: TImgDocument;
  A1, A2: TAdjustmentObject;
  G1, G2: Cardinal;
  P: TAdjustParams;
  C1, C2, Ref: TRaster;
  Top: TImgObject;
begin
  Doc := MakeDoc;
  try
    A1 := AddAdjustmentLayer(Doc, SampleParams(akCurves));
    A2 := AddAdjustmentLayer(Doc, SampleParams(akHueSat));
    Top := TImgObject.Create('top', 6, 6);
    Top.Raster.Clear(MakePixel(1, 2, 3));
    Doc.AddObject(Top);
    C1 := Comp(Doc);
    C1.Free;
    G1 := A1.CacheGeneration;
    G2 := A2.CacheGeneration;
    (* slider on the upper adjustment: no cache below it is rebuilt *)
    P := A2.Params;
    P.Hue := -45;
    A2.Params := P;
    C1 := Comp(Doc);
    Check((A1.CacheGeneration = G1) and (A2.CacheGeneration = G2),
      'changing the top adjustment re-renders no cached layer');
    Ref := FreshComp(Doc);
    Check(SameRaster(C1, Ref), 'top adjustment change: result = fresh composite');
    C1.Free;
    Ref.Free;
    (* moving an object above both: caches stay *)
    Top.Left := 20;
    C1 := Comp(Doc);
    Check((A1.CacheGeneration = G1) and (A2.CacheGeneration = G2), 'moving an object above keeps the caches');
    C1.Free;
    (* change the lower adjustment: only the cache above it is rebuilt *)
    P := A1.Params;
    CurveAddPoint(P.Curves.Points[tcRed], 100, 160);
    A1.Params := P;
    C1 := Comp(Doc);
    Check((A1.CacheGeneration = G1) and (A2.CacheGeneration = G2 + 1),
      'changing the lower adjustment rebuilds only the cache above it');
    Ref := FreshComp(Doc);
    Check(SameRaster(C1, Ref), 'lower adjustment change: result = fresh composite');
    C1.Free;
    Ref.Free;
    (* moving the object below the adjustments invalidates by signature *)
    Doc[1].Left := Doc[1].Left + 3;
    C1 := Comp(Doc);
    Ref := FreshComp(Doc);
    Check(SameRaster(C1, Ref), 'moving an object below: result = fresh composite');
    C1.Free;
    Ref.Free;
    (* pixels changed behind the document's back: the cache is used ... *)
    G1 := A1.CacheGeneration;
    C1 := Comp(Doc);
    Doc[0].Raster.Clear(MakePixel(0, 0, 255));
    C2 := Comp(Doc);
    Check(SameRaster(C1, C2) and (A1.CacheGeneration = G1), 'unreported pixel change: the cached composite is reused');
    (* ... until it is reported, for a rectangle ... *)
    Doc.InvalidateAdjustCaches(IntRect(0, 0, 10, 10));
    C2.Free;
    C2 := Comp(Doc);
    Check((C2[5, 5].R <> C1[5, 5].R) or (C2[5, 5].B <> C1[5, 5].B), 'reported rectangle is re-rendered');
    Check(Cardinal(C2[40, 40]) = Cardinal(C1[40, 40]), 'outside the reported rectangle the cache is kept');
    (* ... or for everything (Changed) *)
    Doc.Changed;
    C2.Free;
    C2 := Comp(Doc);
    Ref := FreshComp(Doc);
    Check(SameRaster(C2, Ref), 'after Changed: result = fresh composite');
    C1.Free;
    C2.Free;
    Ref.Free;
  finally
    Doc.Free;
  end;
end;

procedure TestMergeFlattenClone;
var
  Doc: TImgDocument;
  A, B: TAdjustmentObject;
  Want, Got: TRaster;
  P: TAdjustParams;
  N: Integer;
begin
  Doc := MakeDoc;
  try
    A := AddAdjustmentLayer(Doc, SampleParams(akBrightContrast));
    Want := Doc[1].Raster.Clone;
    ReferenceOp(Want, A.Params);
    N := Doc.Count;
    Doc.MergeDown(Doc.Count - 1);
    Check(Doc.Count = N - 1, 'merge down removes the adjustment');
    Check(not Doc[Doc.Count - 1].IsAdjustment, 'merged into a plain object');
    (* merge down applies the adjustment to the layer below only *)
    Check(SameRaster(Doc[1].Raster, Want), 'merge down = the op applied to the object below (alpha kept)');
    Want.Free;
  finally
    Doc.Free;
  end;
  (* merging into a full-size opaque background equals the composite *)
  Doc := MakeDoc;
  try
    Doc.DeleteObject(1);
    Doc.ActiveIndex := 0;
    AddAdjustmentLayer(Doc, SampleParams(akHueSat));
    Want := Comp(Doc);
    Doc.MergeDown(1);
    Got := Comp(Doc);
    Check(SameRaster(Got, Want), 'merge down onto the background = composite');
    Got.Free;
    Want.Free;
    (* nothing merges into an adjustment *)
    AddAdjustmentLayer(Doc, SampleParams(akInvert));
    Doc.AddObject('above');
    N := Doc.Count;
    Doc.MergeDown(Doc.Count - 1);
    Check(Doc.Count = N, 'merging an object into an adjustment is refused');
  finally
    Doc.Free;
  end;
  Doc := MakeDoc;
  try
    AddAdjustmentLayer(Doc, SampleParams(akCurves));
    AddAdjustmentLayer(Doc, SampleParams(akPhotoFilter));
    Doc.AddObject('empty top');
    Want := Comp(Doc);
    Doc.Flatten;
    Got := Comp(Doc);
    Check((Doc.Count = 1) and SameRaster(Got, Want), 'flatten = composite');
    Got.Free;
    Want.Free;
  finally
    Doc.Free;
  end;
  (* clone / duplicate deep-copy the parameters *)
  Doc := MakeDoc;
  try
    A := AddAdjustmentLayer(Doc, SampleParams(akCurves));
    PaintMask(A);
    A.Opacity := 99;
    B := TAdjustmentObject(Doc.DuplicateObject(Doc.ActiveIndex));
    Check(B is TAdjustmentObject, 'duplicate keeps the adjustment class');
    Check(AdjustParamsEqual(A.Params, B.Params) and (B.Opacity = 99) and SameRaster(A.Raster, B.Raster),
      'duplicate copies parameters, opacity and mask');
    P := B.Params;
    P.Curves.Points[tcMaster][1].Y := 7;
    B.Params := P;
    Check(A.Params.Curves.Points[tcMaster][1].Y <> 7, 'changing the duplicate leaves the original alone');
    Check(not AdjustParamsEqual(A.Params, B.Params), 'parameters differ after the change');
  finally
    Doc.Free;
  end;
end;

procedure TestGeometryAndExport;
var
  Doc, L: TImgDocument;
  Want, Got: TRaster;
  S: TMemoryStream;
  Ok: Boolean;
begin
  Doc := MakeDoc;
  try
    AddAdjustmentLayer(Doc, SampleParams(akLevels));
    Want := Comp(Doc);
    Want.Rotate90CW;
    Doc.RotateImage90CW;
    Got := Comp(Doc);
    Check(SameRaster(Got, Want), 'rotate image: the mask turns with the picture');
    Got.Free;
    Want.Free;
    (* flattening exports include the adjustment *)
    Want := Comp(Doc);
    S := TMemoryStream.Create;
    try
      SavePngDoc(Doc, S);
      S.Position := 0;
      L := LoadPngDoc(S);
      Got := Comp(L);
      Check(SameRaster(Got, Want), 'PNG export includes the adjustment');
      Got.Free;
      L.Free;
      S.Clear;
      SavePsdToStream(Doc, S);
      S.Position := 0;
      L := LoadPsdFromStream(S);
      Got := Comp(L);
      Check(SameRaster(Got, Want), 'PSD export: layers look the same (adjustment layer)');
      Ok := True;
      Check(Ok and DocHasAdjustmentObjects(L), 'PSD keeps the adjustment layer');
      Got.Free;
      L.Free;
      S.Clear;
      SaveTiff(Doc, S, True, TiffCompLZW, False);
      S.Position := 0;
      L := LoadTiffDoc(S);
      Check(L.Count = 1, 'multi-page TIFF: the objects below the adjustment merge into one page');
      L.Free;
    finally
      S.Free;
      Want.Free;
    end;
    Check(DocHasAdjustmentObjects(Doc), 'exports leave the document unchanged');
  finally
    Doc.Free;
  end;
end;

(* drops every ADJL chunk: what a build without adjustment layers reads *)
function StripAdjl(S: TMemoryStream): TMemoryStream;
var
  P: PByte;
  Pos, Len: Integer;
  Id: AnsiString;
begin
  Result := TMemoryStream.Create;
  P := S.Memory;
  Result.WriteBuffer(P^, 8);
  Pos := 8;
  while Pos + 8 <= S.Size do
  begin
    SetLength(Id, 4);
    Move((P + Pos)^, Id[1], 4);
    Len := PInteger(P + Pos + 4)^;
    if Id <> 'ADJL' then Result.WriteBuffer((P + Pos)^, 8 + Len);
    Inc(Pos, 8 + Len);
  end;
  Result.Position := 0;
end;

procedure TestFxp;
var
  Doc, L, Old: TImgDocument;
  A, B: TAdjustmentObject;
  S, S2: TMemoryStream;
  Want, Got, Below: TRaster;
  I: Integer;
  Ok: Boolean;
  P: TAdjustParams;
begin
  Doc := MakeDoc;
  try
    Below := Comp(Doc);
    A := AddAdjustmentLayer(Doc, SampleParams(akCurves));
    PaintMask(A);
    A.Left := 3;
    A.Opacity := 180;
    A.BlendMode := bmScreen;
    A.Name := 'My curves ' + #$C3#$A9;
    P := SampleParams(akFilter);
    B := AddAdjustmentLayer(Doc, P);
    B.Visible := False;
    AddAdjustmentLayer(Doc, SampleParams(akGradientMap));
    Doc.AddObject('top');
    Want := Comp(Doc);
    S := TMemoryStream.Create;
    try
      SaveNativeToStream(Doc, S);
      S.Position := 0;
      L := LoadNativeFromStream(S);
      try
        Check(L.Count = Doc.Count, '.fxp: same object count');
        Ok := True;
        for I := 0 to Doc.Count - 1 do
        begin
          if Doc[I].IsAdjustment <> L[I].IsAdjustment then Ok := False
          else if Doc[I].IsAdjustment then
          begin
            if not AdjustParamsEqual(TAdjustmentObject(Doc[I]).Params, TAdjustmentObject(L[I]).Params) then Ok := False;
            if not SameRaster(Doc[I].Raster, L[I].Raster) then Ok := False;
          end;
          if (Doc[I].Name <> L[I].Name) or (Doc[I].Left <> L[I].Left) or (Doc[I].Opacity <> L[I].Opacity) or
            (Doc[I].Visible <> L[I].Visible) or (Doc[I].BlendMode <> L[I].BlendMode) then Ok := False;
        end;
        Check(Ok, '.fxp: adjustment objects, parameters, masks and properties round-trip');
        Got := Comp(L);
        Check(SameRaster(Got, Want), '.fxp: composite after loading = before saving');
        Got.Free;
        Check(not L.Modified, '.fxp: loaded document is unmodified');
      finally
        L.Free;
      end;
      (* an older build: skips ADJL, keeps every object, adjustments are empty *)
      S2 := StripAdjl(S);
      try
        Old := LoadNativeFromStream(S2);
        try
          Check(Old.Count = Doc.Count, 'older reader: every object loads');
          Ok := True;
          for I := 0 to Old.Count - 1 do
            if Doc[I].IsAdjustment then
              if Old[I].IsAdjustment or (Old[I].Raster.Width <> 1) or (Old[I].Raster[0, 0].A <> 0) then Ok := False;
          Check(Ok, 'older reader: adjustment entries are 1x1 transparent objects');
          Got := Comp(Old);
          Old.DeleteObject(Old.Count - 1);
          Check(MaxDiff(Got, Below) = 0, 'older reader: the picture shows without the adjustments');
          Got.Free;
        finally
          Old.Free;
        end;
      finally
        S2.Free;
      end;
      (* a file of the plain format still loads *)
      S.Clear;
      Old := MakeDoc;
      SaveNativeToStream(Old, S);
      Old.Free;
      S.Position := 0;
      L := LoadNativeFromStream(S);
      Check((L.Count = 2) and not DocHasAdjustmentObjects(L), '.fxp without adjustments loads as before');
      L.Free;
    finally
      S.Free;
      Want.Free;
      Below.Free;
    end;
    (* params payload: corrupt data is refused *)
    Check(not AdjustParamsFromBytes(Copy(AdjustParamsToBytes(P), 0, 10), 0, 10, P), 'truncated parameters are refused');
  finally
    Doc.Free;
  end;
end;

procedure TestUndo;
var
  Doc: TImgDocument;
  U: TUndoStack;
  A: TAdjustmentObject;
  P: TAdjustParams;
  Want, Got: TRaster;
  N: Integer;
begin
  Doc := MakeDoc;
  U := TUndoStack.Create(Doc);
  try
    N := Doc.Count;
    U.Push('New Adjustment Layer');
    A := AddAdjustmentLayer(Doc, SampleParams(akHueSat));
    Want := Comp(Doc);
    U.Undo;
    Check((Doc.Count = N) and not DocHasAdjustmentObjects(Doc), 'undo create');
    U.Redo;
    Got := Comp(Doc);
    Check((Doc.Count = N + 1) and Doc[Doc.Count - 1].IsAdjustment and SameRaster(Got, Want), 'redo create');
    Got.Free;
    (* edit parameters *)
    A := TAdjustmentObject(Doc[Doc.Count - 1]);
    U.Push('Edit Adjustment');
    P := A.Params;
    P.Hue := -120;
    A.Params := P;
    Doc.Changed;
    U.Undo;
    A := TAdjustmentObject(Doc[Doc.Count - 1]);
    Check(A.Params.Hue = SampleParams(akHueSat).Hue, 'undo parameter edit');
    Got := Comp(Doc);
    Check(SameRaster(Got, Want), 'undo parameter edit: picture restored');
    Got.Free;
    U.Redo;
    A := TAdjustmentObject(Doc[Doc.Count - 1]);
    Check(A.Params.Hue = -120, 'redo parameter edit');
    (* mask painting *)
    Got := Comp(Doc);
    Want.Free;
    Want := Got;
    U.Push('Paint');
    PaintMask(A);
    Doc.Changed;
    U.Undo;
    A := TAdjustmentObject(Doc[Doc.Count - 1]);
    Check(A.MaskAt(2, 2) = 255, 'undo mask painting');
    Got := Comp(Doc);
    Check(SameRaster(Got, Want), 'undo mask painting: picture restored');
    Got.Free;
    (* delete *)
    U.Push('Delete Object');
    Doc.DeleteObject(Doc.Count - 1);
    U.Undo;
    Check(Doc[Doc.Count - 1] is TAdjustmentObject, 'undo delete brings the adjustment back');
    Got := Comp(Doc);
    Check(SameRaster(Got, Want), 'undo delete: picture restored');
    Got.Free;
    (* an adjustment as the bottom object *)
    U.Push('Delete Background');
    Doc.DeleteObject(1);
    Doc.DeleteObject(0);
    Check((Doc.Count = 1) and Doc[0].IsAdjustment, 'adjustment at the bottom');
    U.Push('x');
    Doc.AddObject('y');
    U.Undo;
    Check((Doc.Count = 1) and (Doc[0] is TAdjustmentObject), 'undo restores an adjustment at index 0');
    U.Undo;
    Got := Comp(Doc);
    Check(SameRaster(Got, Want), 'undo back to the full stack');
    Got.Free;
    Want.Free;
  finally
    U.Free;
    Doc.Free;
  end;
end;

procedure TestSerialiseAll;
var
  K: TAdjustKind;
  P, Q: TAdjustParams;
  B: TBytes;
  Ok: Boolean;
begin
  Ok := True;
  for K := Low(TAdjustKind) to High(TAdjustKind) do
  begin
    P := SampleParams(K);
    B := AdjustParamsToBytes(P);
    if not AdjustParamsFromBytes(B, 0, Length(B), Q) then Ok := False
    else if not AdjustParamsEqual(P, Q) then Ok := False;
  end;
  Check(Ok, 'every type''s parameters round-trip through bytes');
  P := AdjustBlackWhiteDefaults;
  Check(AdjustParamsCaption(P) = 'Black & White', 'black and white caption');
end;

(* ---- smartadj: Black & White, Selective Color, Vibrance, Color Lookup ---- *)

function Px1(R, G, B: Byte): TRaster;
begin
  Result := TRaster.Create(1, 1);
  Result[0, 0] := MakePixel(R, G, B);
end;

function ApplyOne(K: TAdjustKind; const M: TAdjustMore; R, G, B: Byte): TPixel;
var
  T: TRaster;
  MK: TMoreKind;
begin
  T := Px1(R, G, B);
  try
    AdjustMoreKindOf(K, MK);
    MoreApply8(MK, M, T);
    Result := T[0, 0];
  finally
    T.Free;
  end;
end;

function Near(const P: TPixel; R, G, B, Tol: Integer): Boolean;
begin
  Result := (Abs(P.R - R) <= Tol) and (Abs(P.G - G) <= Tol) and (Abs(P.B - B) <= Tol);
end;

procedure TestMoreKinds;
var
  P, Q: TAdjustParams;
  M: TAdjustMore;
  Px: TPixel;
  B1, B2, Link: TBytes;
  Ok, Prefix: Boolean;
  I, D, MaxD: Integer;
  Photo, Copy8: TRaster;
  H: TRaster16;
  MK: TMoreKind;
  K: TAdjustKind;
  Doc, L: TImgDocument;
  S: TMemoryStream;
begin
  (* Black & White: Photoshop's default weights; a primary takes its weight *)
  M := AdjustMoreDefaults;
  Px := ApplyOne(akBlackWhite, M, 255, 0, 0);
  Check(Near(Px, 102, 102, 102, 1), 'B&W: red becomes 40% grey');
  Px := ApplyOne(akBlackWhite, M, 0, 0, 255);
  Check(Near(Px, 51, 51, 51, 1), 'B&W: blue becomes 20% grey');
  Px := ApplyOne(akBlackWhite, M, 128, 128, 128);
  Check(Near(Px, 128, 128, 128, 0), 'B&W: grey unchanged');
  M.BWTint := True;
  Px := ApplyOne(akBlackWhite, M, 128, 128, 128);
  Check((Px.R > Px.G) and (Px.G > Px.B), 'B&W: tint colours the grey');

  (* Selective Color *)
  M := AdjustMoreDefaults;
  Check(MoreIsIdentity(mkSelectiveColor, M), 'Selective Color: defaults are identity');
  M.Sel[0][0] := 100; (* reds: +100% cyan, absolute *)
  M.SelAbsolute := True;
  Px := ApplyOne(akSelectiveColor, M, 255, 0, 0);
  Check(Px.R < 128, 'Selective Color: cyan in reds removes red');
  Px := ApplyOne(akSelectiveColor, M, 128, 128, 128);
  Check(Near(Px, 128, 128, 128, 0), 'Selective Color: reds leave neutrals alone');
  Px := ApplyOne(akSelectiveColor, M, 0, 0, 255);
  Check(Near(Px, 0, 0, 255, 0), 'Selective Color: reds leave blue alone');

  (* Vibrance *)
  M := AdjustMoreDefaults;
  M.Vibrance := 80;
  Px := ApplyOne(akVibrance, M, 128, 128, 128);
  Check(Near(Px, 128, 128, 128, 0), 'Vibrance: grey unchanged');
  Px := ApplyOne(akVibrance, M, 100, 140, 180);
  Check((Px.B - Px.R) > 80, 'Vibrance: a muted colour gets more saturated');
  Px := ApplyOne(akVibrance, M, 0, 0, 255);
  Check(Near(Px, 0, 0, 255, 0), 'Vibrance: a saturated colour stays');
  M.Vibrance := 0;
  M.VibSaturation := -100;
  Px := ApplyOne(akVibrance, M, 40, 90, 200);
  Check((Abs(Px.R - Px.G) <= 1) and (Abs(Px.G - Px.B) <= 1), 'Vibrance: saturation -100 is grey');

  (* Color Lookup from .cube and .3dl text *)
  M := AdjustMoreDefaults;
  Check(MoreLoadLutFile(M, CubeBytes(False), 'id.cube') and (M.LutFormat = 'CUBE'), 'LUT: identity .cube loads');
  Px := ApplyOne(akColorLookup, M, 10, 120, 240);
  Check(Near(Px, 10, 120, 240, 1), 'LUT: identity .cube keeps colours');
  M := AdjustMoreDefaults;
  Check(MoreLoadLutFile(M, CubeBytes(True), 'swap.cube'), 'LUT: swap .cube loads');
  Px := ApplyOne(akColorLookup, M, 10, 120, 240);
  Check(Near(Px, 240, 120, 10, 1), 'LUT: .cube swaps red and blue (red index fastest)');
  M := AdjustMoreDefaults;
  Check(MoreLoadLutFile(M, StrBytes('0 1023'#10'0 0 0'#10'1023 0 0'#10'0 1023 0'#10'1023 1023 0'#10 +
    '0 0 1023'#10'1023 0 1023'#10'0 1023 1023'#10'1023 1023 1023'#10), 'swap.3dl') and (M.LutFormat = '3DL'),
    'LUT: .3dl loads');
  Px := ApplyOne(akColorLookup, M, 10, 120, 240);
  Check(Near(Px, 240, 120, 10, 1), 'LUT: .3dl table (blue index fastest)');
  M := AdjustMoreDefaults;
  Check(not MoreLoadLutFile(M, StrBytes('nothing here'), 'x.cube'), 'LUT: junk is refused');

  (* the ICC device link written to PSD reads back as the same lookup *)
  M := AdjustMoreDefaults;
  MoreLoadLutFile(M, CubeBytes(True), 'swap.cube');
  Link := MoreMakeDeviceLink(M, 'swap');
  Q := AdjustDefaults(akColorLookup);
  Q.More.LutProfile := Link;
  Check(MoreCompileLut(Q.More), 'LUT: generated device link parses');
  Photo := MakePhoto(40, 30);
  Copy8 := Photo.Clone;
  try
    MoreApply8(mkColorLookup, M, Photo);
    MoreApply8(mkColorLookup, Q.More, Copy8);
    Check(MaxDiff(Photo, Copy8) <= 1, 'LUT: device link = .cube table');
  finally
    Photo.Free;
    Copy8.Free;
  end;

  (* 16 bits per channel agree with 8 *)
  Ok := True;
  for K := akBlackWhite to akColorLookup do
  begin
    P := SampleParams(K);
    AdjustMoreKindOf(K, MK);
    Photo := MakePhoto(32, 24);
    H := TRaster16.Create(32, 24);
    Copy8 := TRaster.Create(32, 24);
    try
      H.FromRaster(Photo);
      MoreApply8(MK, P.More, Photo);
      MoreApply16(MK, P.More, H);
      H.ToRaster(Copy8);
      MaxD := MaxDiff(Photo, Copy8);
      if MaxD > 1 then
      begin
        Ok := False;
        WriteLn('  16-bit ', AdjustKindNames[K], ' max ', MaxD);
      end;
    finally
      Photo.Free;
      H.Free;
      Copy8.Free;
    end;
  end;
  Check(Ok, '16-bit results = 8-bit results (within 1)');

  (* .fxp: a version-1 reader (which ignores trailing bytes) sees the stand-in *)
  Ok := True;
  for K := akBlackWhite to akColorLookup do
  begin
    P := SampleParams(K);
    B1 := AdjustParamsToBytes(P);
    B2 := AdjustParamsToBytes(AdjustStandIn(P));
    Prefix := Length(B1) > Length(B2);
    if Prefix then
      for I := 0 to Length(B2) - 1 do
        if B1[I] <> B2[I] then Prefix := False;
    if not Prefix then Ok := False;
    if AdjustStandIn(P).Kind in [akBlackWhite..akColorLookup] then Ok := False;
    if not AdjustParamsFromBytes(B1, 0, Length(B1), Q) or (Q.Kind <> K) or
      not AdjustParamsEqual(P, Q) then Ok := False;
  end;
  Check(Ok, '.fxp: new kinds extend a valid version-1 payload');
  P := AdjustStandIn(SampleParams(akBlackWhite));
  Check(P.Kind = akChannelMixer, '.fxp: Black & White stands in as a monochrome Channel Mixer');

  (* PSD round trip of all four *)
  Doc := MakeDoc;
  try
    for K := akBlackWhite to akColorLookup do AddAdjustmentLayer(Doc, SampleParams(K));
    S := TMemoryStream.Create;
    try
      SavePsdToStream(Doc, S);
      S.Position := 0;
      L := LoadPsdFromStream(S);
      try
        Ok := L.Count = Doc.Count;
        D := 0;
        for I := 0 to Doc.Count - 1 do
          if Ok and (Doc[I] is TAdjustmentObject) then
          begin
            Inc(D);
            if not (L[I] is TAdjustmentObject) then begin Ok := False; WriteLn('  not adj ', I, ' ', L[I].ClassName); end
            else
            begin
              P := TAdjustmentObject(Doc[I]).Params;
              Q := TAdjustmentObject(L[I]).Params;
              if (Q.Kind <> P.Kind) then Ok := False
              else if (P.Kind = akColorLookup) then
              begin
                (* written as an ICC device link: same colours *)
                Px := ApplyOne(akColorLookup, Q.More, 10, 120, 240);
                if not Near(Px, 240, 120, 10, 1) then Ok := False;
              end
              else if not AdjustMoreEqual(P.More, Q.More) then Ok := False;
            end;
          end;
        if not Ok then WriteLn('  PSD round trip: object ', I, ' count ', L.Count, '/', Doc.Count);
        Check(Ok and (D = 4), 'PSD: Black & White, Selective Color, Vibrance, Color Lookup round-trip');
      finally
        L.Free;
      end;
    finally
      S.Free;
    end;
  finally
    Doc.Free;
  end;
end;
(* ---- end smartadj ---- *)

begin
  Passed := 0;
  Failed := 0;
  TestEveryType;
  TestMaskOpacityBlend;
  TestStack;
  TestRectAndChecker;
  TestCache;
  TestMergeFlattenClone;
  TestGeometryAndExport;
  TestFxp;
  TestUndo;
  TestSerialiseAll;
  TestMoreKinds; (* smartadj *)
  WriteLn(Format('TestAdjust: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
