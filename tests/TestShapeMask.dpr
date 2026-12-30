program TestShapeMask;

(*
  FMXPaint - shape layers, masks and artboards (shapemask workstream).

  - a shape's own path with a density below full and a feather
    (TVecShape.VDensity / VFeather): the fill covers the whole canvas at
    1 - density outside the path, the feather softens the edge; PSD and
    .fxp keep both; the corpus files that use them are read with them
  - painting tools refuse shape and fill layers (ShapePaintRefused, not
    while the mask is painted); object.shape-rasterize turns one into an
    ordinary layer with the same pixels, undo brings the shape back, PSD
    writes it as a pixel layer
  - a fill layer without a path gets the canvas as its path when a stroke
    is turned on (object.shape-set); PSD keeps the path
  - adjustment layers: object.mask-set density / feather, object.mask-get
    reports them, the composite (8 and 16 bit) follows, undo, PSD and
    .fxp keep them
  - View Mask Alone: MaskViewMask with the density and feather
  - artboards: object.artboard-set / -get, the background inside the
    rectangle and the layers cut to it (Normal and Pass Through, 8 and 16
    bit), undo, PSD and .fxp keep them, the corpus artboard read

  FMX_PSD_CORPUS / PSD_CORPUS: the psd-tools test files (corpus checks
  are skipped without). Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile, ImgJson, ImgMask, ImgMacro,
  ImgAdjust, ImgAdjustCmd, ImgMaskCmd, ImgMaskFx, ImgHiBit, ImgLayers, ImgLayersHi,
  ImgPsd, ImgPsdLayers, ImgPsdVector, ImgVecFill, ImgVecMask, ImgShapeEdit,
  ImgShapeMask, ImgShapeMaskCmd, ImgArtboard;

var
  NPass, NFail: Integer;
  LastError: string;
  Corpus: string;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(NPass);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(NFail);
    WriteLn('FAIL ', Msg);
  end;
end;

function Comp8(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result);
end;

function Px(R: TRaster; X, Y: Integer): TPixel;
begin
  Result := R.PixelPtr(X, Y)^;
end;

function PS(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

function Near(const P: TPixel; R, G, B, Tol: Integer): Boolean;
begin
  Result := (Abs(P.R - R) <= Tol) and (Abs(P.G - G) <= Tol) and (Abs(P.B - B) <= Tol);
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
    Result := Max(Result, Max(Max(Abs(P.R - Q.R), Abs(P.G - Q.G)), Max(Abs(P.B - Q.B), Abs(P.A - Q.A))));
  end;
end;

(* the object's pixel at document (X, Y); transparent outside *)
function OPx(O: TImgObject; X, Y: Integer): TPixel;
begin
  if (X < O.Left) or (Y < O.Top) or (X >= O.Left + O.Raster.Width) or (Y >= O.Top + O.Raster.Height) then
    Result := MakePixel(0, 0, 0, 0)
  else
    Result := O.Raster.PixelPtr(X - O.Left, Y - O.Top)^;
end;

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
    if U <> nil then U.Push(Cmd.Caption);
    try
      Cmd.Exec(Cmd, D, R, nil);
    except
      on E: Exception do
      begin
        LastError := E.Message;
        if U <> nil then U.Undo;
        Exit;
      end;
    end;
    D.Changed;
    Result := True;
  finally
    R.Free;
  end;
end;

function Params(const Keys, Vals: array of string): TMacroParams;
var
  I: Integer;
begin
  Result := TMacroParams.Create;
  for I := 0 to High(Keys) do Result.SetStr(Keys[I], Vals[I]);
end;

function Run(D: TImgDocument; U: TUndoStack; const Id: string; const Keys, Vals: array of string): Boolean;
var
  P: TMacroParams;
begin
  P := Params(Keys, Vals);
  try
    Result := RunCmd(D, U, Id, P);
    if not Result then WriteLn('  ', Id, ': ', LastError);
  finally
    P.Free;
  end;
end;

function Query(D: TImgDocument; const Id: string; const Keys, Vals: array of string): TJsonNode;
var
  P: TMacroParams;
begin
  P := Params(Keys, Vals);
  try
    Result := JsonTryParse(RunMacroQuery(D, Id, P));
  finally
    P.Free;
  end;
  if Result = nil then Result := TJsonNode.NewObject;
end;

function PsdTrip(D: TImgDocument): TImgDocument;
var
  S: TMemoryStream;
begin
  S := TMemoryStream.Create;
  try
    SavePsdToStream(D, S);
    S.Position := 0;
    Result := LoadPsdFromStream(S);
  finally
    S.Free;
  end;
end;

function FxpTrip(D: TImgDocument): TImgDocument;
var
  F: string;
begin
  F := GetEnvironmentVariable('FMX_TEST_OUT');
  if F = '' then F := GetTempDir;
  F := IncludeTrailingPathDelimiter(F) + 'shapemask_trip.fxp';
  SaveImageFile(D, F);
  Result := LoadImageFile(F);
  DeleteFile(F);
end;

function FindByName(D: TImgDocument; const N: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to D.Count - 1 do
    if D[I].Name = N then
    begin
      Result := I;
      Exit;
    end;
end;

function BgDoc(W, H: Integer): TImgDocument;
var
  X, Y: Integer;
begin
  Result := TImgDocument.Create(W, H, MakePixel(255, 255, 255));
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[0].Raster[X, Y] := MakePixel(40 + X * 2, 60 + Y * 2, 120);
end;

(* ====================================================================== *)
(* a shape's own path: density and feather                                 *)
(* ====================================================================== *)

function NewRectShape(D: TImgDocument): TImgObject;
var
  St: TShapeStyle;
begin
  St := DefaultShapeStyle(MakePixel(200, 30, 30));
  try
    Result := NewShapeLayer(D, VecRectPath(20, 15, 60, 45), St, 'S');
  finally
    St.Free;
  end;
end;

procedure Restyle(D: TImgDocument; O: TImgObject);
var
  St: TShapeStyle;
begin
  St := ShapeStyleOf(D, O);
  try
    ApplyShapeStyle(D, O, St);
  finally
    St.Free;
  end;
end;

procedure TestShapeDensity;
var
  D, E: TImgDocument;
  O: TImgObject;
  V: TVecShape;
  A, B: TRaster;
  I: Integer;
begin
  WriteLn('-- shape path density and feather');
  D := BgDoc(80, 60);
  try
    O := NewRectShape(D);
    Check(OPx(O, 5, 5).A = 0, 'plain shape: nothing outside the path');
    V := ObjVecShape(O);
    Check((V <> nil) and not V.IsMask and not ShapePathHasFx(V), 'plain shape: no density or feather');
    V.VDensity := 128;
    Restyle(D, O);
    Check((O.Left <= 0) and (O.Top <= 0) and (O.Left + O.Raster.Width >= 80) and
      (O.Top + O.Raster.Height >= 60), 'density: the shape covers the canvas');
    Check(Abs(OPx(O, 5, 5).A - 127) <= 1, 'density 128: outside the path alpha 127, got ' + PS(OPx(O, 5, 5)));
    Check(OPx(O, 40, 30).A = 255, 'density 128: inside the path opaque');
    Check(Near(OPx(O, 5, 5), 200, 30, 30, 0), 'density: the fill colour outside');
    I := FindByName(D, 'S');
    E := PsdTrip(D);
    try
      V := ObjVecShape(E[I]);
      Check((V <> nil) and (V.VDensity = 128), 'PSD keeps the path density');
      A := Comp8(D);
      B := Comp8(E);
      Check(MaxDiff(A, B) <= 1, 'PSD: the same composite, diff ' + IntToStr(MaxDiff(A, B)));
      A.Free;
      B.Free;
    finally
      E.Free;
    end;
    V := ObjVecShape(O);
    V.VDensity := 255;
    V.VFeather := 4;
    Restyle(D, O);
    Check(Abs(OPx(O, 20, 30).A - 128) <= 40, 'feather 4: the edge half covered, got ' + IntToStr(OPx(O, 20, 30).A));
    Check(OPx(O, 10, 30).A <= 3, 'feather 4: far outside clear, got ' + IntToStr(OPx(O, 10, 30).A));
    Check(OPx(O, 30, 30).A >= 252, 'feather 4: well inside opaque, got ' + IntToStr(OPx(O, 30, 30).A));
    Check((OPx(O, 18, 30).A > 0) and (OPx(O, 18, 30).A < OPx(O, 20, 30).A) and
      (OPx(O, 22, 30).A > OPx(O, 20, 30).A), 'feather: a ramp across the edge');
    E := FxpTrip(D);
    try
      V := ObjVecShape(E[I]);
      Check((V <> nil) and (Abs(V.VFeather - 4) < 1e-6), '.fxp keeps the path feather');
      A := Comp8(D);
      B := Comp8(E);
      Check(MaxDiff(A, B) = 0, '.fxp: the same composite');
      A.Free;
      B.Free;
    finally
      E.Free;
    end;
    E := PsdTrip(D);
    try
      V := ObjVecShape(E[I]);
      Check((V <> nil) and (Abs(V.VFeather - 4) < 1e-6), 'PSD keeps the path feather');
      A := Comp8(D);
      B := Comp8(E);
      Check(MaxDiff(A, B) <= 1, 'PSD: the feathered composite, diff ' + IntToStr(MaxDiff(A, B)));
      A.Free;
      B.Free;
    finally
      E.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestCorpusShapes;
var
  D: TImgDocument;
  I: Integer;
  V: TVecShape;
  F: string;
begin
  F := Corpus + 'layer_mask_data.psd';
  if (Corpus = '') or not FileExists(F) then
  begin
    WriteLn('-- (no corpus: layer_mask_data.psd skipped)');
    Exit;
  end;
  WriteLn('-- corpus shapes with path density / feather');
  D := LoadImageFile(F);
  try
    I := FindByName(D, '1');
    V := nil;
    if I >= 0 then V := ObjVecShape(D[I]);
    Check((V <> nil) and (V.VDensity = 204) and (V.VFeather = 0), 'layer_mask_data "1": vector density 204');
    I := FindByName(D, '4');
    V := nil;
    if I >= 0 then V := ObjVecShape(D[I]);
    Check((V <> nil) and (Abs(V.VFeather - 2) < 1e-6), 'layer_mask_data "4": vector feather 2');
    Check((I >= 0) and (D[I].LayerMask <> nil) and (D[I].LayerMask.Density = 191) and
      (Abs(D[I].LayerMask.Feather - 3) < 1e-6), 'layer_mask_data "4": the user mask''s density and feather');
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* painting on shapes, Rasterize Shape                                     *)
(* ====================================================================== *)

procedure TestRasterize;
var
  D, E: TImgDocument;
  U: TUndoStack;
  O: TImgObject;
  I: Integer;
  M: string;
  A, B: TRaster;
begin
  WriteLn('-- painting on a shape, Rasterize Shape');
  D := BgDoc(80, 60);
  U := TUndoStack.Create(D);
  try
    O := NewRectShape(D);
    I := FindByName(D, 'S');
    D.ActiveIndex := I;
    Check(IsShapeOrFill(O), 'a new shape is a shape layer');
    Check(ShapePaintRefused(D, M) and (Pos('shape layer', M) > 0), 'painting refuses the shape: ' + M);
    AddLayerMask(D, I, miRevealAll);
    D.MaskTarget := True;
    Check(not ShapePaintRefused(D, M), 'painting its mask is allowed');
    D.MaskTarget := False;
    DeleteLayerMask(D, I);
    D.ActiveIndex := 0;
    Check(not ShapePaintRefused(D, M), 'a pixel layer is not refused');
    D.ActiveIndex := I;
    A := Comp8(D);
    Check(Run(D, U, ShapeRasterizeId, [], []), 'object.shape-rasterize runs');
    O := D[I];
    Check(not IsShapeOrFill(O) and (ObjVecShape(O) = nil) and (O.PsdKind <> PsdKindFill),
      'rasterized: an ordinary layer');
    Check(not ShapePaintRefused(D, M), 'rasterized: painting allowed');
    B := Comp8(D);
    Check(MaxDiff(A, B) = 0, 'rasterized: the same pixels');
    B.Free;
    Check(not Run(D, U, ShapeRasterizeId, [], []), 'rasterize refuses a pixel layer');
    E := PsdTrip(D);
    try
      Check((E.Count = D.Count) and not IsShapeOrFill(E[I]) and (ObjVecShape(E[I]) = nil),
        'PSD: written as a pixel layer');
      B := Comp8(E);
      Check(MaxDiff(A, B) <= 1, 'PSD: the same composite');
      B.Free;
    finally
      E.Free;
    end;
    U.Undo;
    Check(IsShapeOrFill(D[I]) and (ObjVecShape(D[I]) <> nil), 'undo: the shape is back');
    U.Redo;
    Check(not IsShapeOrFill(D[I]), 'redo: rasterized again');
    A.Free;
  finally
    U.Free;
    D.Free;
  end;
end;

(* ====================================================================== *)
(* a stroke on a fill layer without a path                                 *)
(* ====================================================================== *)

procedure TestFillStroke;
var
  D, E: TImgDocument;
  U: TUndoStack;
  I: Integer;
  V: TVecShape;
  F: string;
  X0, Y0, X1, Y1: Double;
  P: TPixel;
begin
  F := Corpus + 'gradient-fill.psd';
  if (Corpus = '') or not FileExists(F) then
  begin
    WriteLn('-- (no corpus: gradient-fill.psd skipped)');
    Exit;
  end;
  WriteLn('-- a stroke on a fill layer');
  D := LoadImageFile(F);
  U := TUndoStack.Create(D);
  try
    I := FindByName(D, 'Gradient Fill 1');
    Check((I >= 0) and IsShapeOrFill(D[I]) and (ObjVecShape(D[I]) = nil), 'gradient-fill.psd: a fill layer without a path');
    if I < 0 then Exit;
    D.ActiveIndex := I;
    Check(Run(D, U, 'object.shape-set', ['style'],
      ['{"stroke":{"enabled":true,"width":4,"align":"inside","content":{"type":"color","color":"#00ff00"}}}']),
      'object.shape-set: a stroke on the fill layer');
    V := ObjVecShape(D[I]);
    Check((V <> nil) and not V.IsMask, 'the fill layer has a path now');
    if V <> nil then
    begin
      V.Bounds(X0, Y0, X1, Y1);
      X0 := X0 + D[I].Left;
      X1 := X1 + D[I].Left;
      Y0 := Y0 + D[I].Top;
      Y1 := Y1 + D[I].Top;
      Check((Abs(X0) < 0.01) and (Abs(Y0) < 0.01) and (Abs(X1 - D.Width) < 0.01) and
        (Abs(Y1 - D.Height) < 0.01), Format('its path is the canvas (%.2f,%.2f,%.2f,%.2f)',
        [X0, Y0, X1, Y1]));
    end;
    P := OPx(D[I], 1, 70);
    Check(Near(P, 0, 255, 0, 2) and (P.A = 255), 'the stroke along the canvas edge, got ' + PS(P));
    P := OPx(D[I], 50, 70);
    Check(not Near(P, 0, 255, 0, 40), 'the fill inside stays, got ' + PS(P));
    E := PsdTrip(D);
    try
      V := ObjVecShape(E[I]);
      Check((V <> nil) and IsShapeOrFill(E[I]), 'PSD keeps the new path');
      Check(Near(OPx(E[I], 1, 70), 0, 255, 0, 2), 'PSD: the stroke');
    finally
      E.Free;
    end;
    U.Undo;
    Check(ObjVecShape(D[I]) = nil, 'undo: no path again');
  finally
    U.Free;
    D.Free;
  end;
end;

(* ====================================================================== *)
(* adjustment layers: mask density and feather                             *)
(* ====================================================================== *)

function AdjDoc(out A: TAdjustmentObject): TImgDocument;
begin
  Result := BgDoc(60, 40);
  A := AddAdjustmentLayer(Result, AdjustParamsFromJson('{"kind":"invert"}'));
  MaskRect(Result.Mask, IntRect(20, 10, 40, 30), moReplace, 0);
  AdjustMaskFromSelection(Result, A);
  Result.Mask.Clear;
  Result.ActiveIndex := Result.Count - 1;
  Result.Changed;
end;

procedure TestAdjustMask;
var
  D, E: TImgDocument;
  U: TUndoStack;
  A, A2: TAdjustmentObject;
  R, R2, R16: TRaster;
  J: TJsonNode;
  I, M0, M1: Integer;
  P, Q: TPixel;
begin
  WriteLn('-- adjustment layer mask density and feather');
  D := AdjDoc(A);
  U := TUndoStack.Create(D);
  try
    I := D.Count - 1;
    R := Comp8(D);
    P := Px(R, 5, 5);
    Q := D[0].Raster[5, 5];
    Check(Near(P, Q.R, Q.G, Q.B, 0), 'outside the mask: unchanged');
    P := Px(R, 30, 20);
    Q := D[0].Raster[30, 20];
    Check(Near(P, 255 - Q.R, 255 - Q.G, 255 - Q.B, 0), 'inside the mask: inverted');
    R.Free;
    Check(Run(D, U, MaskSetId, ['density'], ['50']), 'object.mask-set density=50 on the adjustment');
    Check(A.MaskDensity = DensityFromPercent(50), 'MaskDensity set');
    R := Comp8(D);
    P := Px(R, 5, 5);
    Q := D[0].Raster[5, 5];
    Check(Near(P, (Q.R + 255 - Q.R) div 2, (Q.G + 255 - Q.G) div 2, 127, 2),
      'density 50: half inverted outside, got ' + PS(P));
    P := Px(R, 30, 20);
    Q := D[0].Raster[30, 20];
    Check(Near(P, 255 - Q.R, 255 - Q.G, 255 - Q.B, 0), 'density 50: inside fully inverted');
    R.Free;
    J := Query(D, MaskGetId, [], []);
    try
      Check(Abs(J.FindPath('density').AsNumber(-1) - 50) < 0.5, 'mask-get: density 50, got ' + J.ToJson);
      Check(J.FindPath('effective_mean').AsNumber(-1) > J.FindPath('mean').AsNumber(-1) + 50,
        'mask-get: the effective mean shows the density');
    finally
      J.Free;
    end;
    Check(Run(D, U, MaskSetId, ['density', 'feather'], ['100', '3']), 'mask-set feather=3');
    R := Comp8(D);
    M0 := Abs(Integer(Px(R, 20, 20).G) - Integer(D[0].Raster[20, 20].G));
    M1 := Abs(Integer(Px(R, 23, 20).G) - Integer(D[0].Raster[23, 20].G));
    Check((M0 > 5) and (M1 > M0), Format('feather: a soft edge (%d at the edge, %d inside)', [M0, M1]));
    J := Query(D, MaskGetId, [], []);
    try
      Check(Abs(J.FindPath('feather').AsNumber(-1) - 3) < 1e-6, 'mask-get: feather 3');
      Check(Abs(J.FindPath('effective_mean').AsNumber(-1) - J.FindPath('mean').AsNumber(-1)) <= 2,
        'mask-get: a feather keeps the mean');
    finally
      J.Free;
    end;
    Check(not Run(D, U, MaskSetId, ['default'], ['0']), 'mask-set default= is refused on the adjustment');
    R2 := Comp8(D);
    Check(MaxDiff(R, R2) = 0, 'the refused command changes nothing');
    R2.Free;
    (* PSD and .fxp *)
    E := PsdTrip(D);
    try
      A2 := nil;
      if (I < E.Count) and (E[I] is TAdjustmentObject) then A2 := TAdjustmentObject(E[I]);
      Check((A2 <> nil) and (A2.MaskDensity = 255) and (Abs(A2.MaskFeather - 3) < 1e-6), 'PSD keeps the feather');
      R2 := Comp8(E);
      Check(MaxDiff(R, R2) <= 1, 'PSD: the same composite, diff ' + IntToStr(MaxDiff(R, R2)));
      R2.Free;
    finally
      E.Free;
    end;
    E := FxpTrip(D);
    try
      A2 := nil;
      if (I < E.Count) and (E[I] is TAdjustmentObject) then A2 := TAdjustmentObject(E[I]);
      Check((A2 <> nil) and (Abs(A2.MaskFeather - 3) < 1e-6), '.fxp keeps the feather');
      R2 := Comp8(E);
      Check(MaxDiff(R, R2) = 0, '.fxp: the same composite');
      R2.Free;
    finally
      E.Free;
    end;
    (* 16 bit *)
    E := TImgDocument(D.Clone);
    try
      HiSetDocumentDepth(E, 16);
      R16 := Comp8(E);
      Check(MaxDiff(R, R16) <= 2, '16 bit: the same composite, diff ' + IntToStr(MaxDiff(R, R16)));
      R16.Free;
    finally
      E.Free;
    end;
    R.Free;
    U.Undo;
    A := TAdjustmentObject(D[I]);
    Check(A.MaskFeather = 0, 'undo: no feather');
    Check(A.MaskDensity = DensityFromPercent(50), 'undo: density 50');
    U.Undo;
    A := TAdjustmentObject(D[I]);
    Check(A.MaskDensity = 255, 'undo: full density');
  finally
    U.Free;
    D.Free;
  end;
end;

(* ====================================================================== *)
(* View Mask Alone                                                         *)
(* ====================================================================== *)

procedure TestMaskView;
var
  D: TImgDocument;
  O: TImgObject;
  M: TLayerMask;
  Owned: Boolean;
begin
  WriteLn('-- View Mask Alone');
  D := BgDoc(40, 30);
  try
    O := D.AddObject('L');
    MaskRect(D.Mask, IntRect(10, 10, 30, 20), moReplace, 0);
    AddLayerMask(D, 1, miFromSelection);
    D.Mask.Clear;
    O.LayerMask.Density := 128;
    M := MaskViewMask(O, Owned);
    try
      Check(Abs(M.ValueAt(2, 2) - 127) <= 1, 'density 128: the hidden part shows at 127, got ' + IntToStr(M.ValueAt(2, 2)));
      Check(M.ValueAt(15, 15) = 255, 'density: the shown part stays');
    finally
      if Owned then M.Free;
    end;
    O.LayerMask.Enabled := False;
    M := MaskViewMask(O, Owned);
    try
      Check(Owned and (Abs(M.ValueAt(2, 2) - 127) <= 1), 'a disabled mask: its effective mask still');
    finally
      if Owned then M.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* artboards                                                               *)
(* ====================================================================== *)

function ArtDoc(Pass: Boolean): TImgDocument;
var
  O: TImgObject;
  X, Y: Integer;
begin
  Result := TImgDocument.Create(80, 60, MakePixel(255, 255, 255));
  O := Result.AddObject('L');
  for Y := 20 to 40 do
    for X := 5 to 45 do
      O.Raster[X, Y] := MakePixel(250, 20, 20, 255);
  Result.ActiveIndex := 1;
  GroupActive(Result, 'Artboard 1');
  Result.ActiveIndex := 2;
  if Pass then Result[2].BlendMode := bmPassThrough;
  Result.Changed;
end;

procedure CheckArt(D: TImgDocument; const What: string);
var
  R: TRaster;
begin
  R := Comp8(D);
  try
    Check(Near(Px(R, 50, 15), 0, 0, 255, 0), What + ': the background inside, got ' + PS(Px(R, 50, 15)));
    Check(Near(Px(R, 30, 30), 250, 20, 20, 0), What + ': the layer inside');
    Check(Near(Px(R, 10, 30), 255, 255, 255, 0), What + ': the layer cut off outside, got ' + PS(Px(R, 10, 30)));
    Check(Near(Px(R, 75, 55), 255, 255, 255, 0), What + ': the document outside');
  finally
    R.Free;
  end;
end;

procedure TestArtboards;
var
  D, E: TImgDocument;
  U: TUndoStack;
  J: TJsonNode;
  R, R2: TRaster;
  Pass: Boolean;
  A: TArtboard;
  F: string;
  I: Integer;
begin
  WriteLn('-- artboards');
  for Pass := False to True do
  begin
    D := ArtDoc(Pass);
    U := TUndoStack.Create(D);
    try
      Check(Run(D, U, ArtboardSetId, ['rect', 'color'], ['20,10,50,40', '#0000ff']), 'object.artboard-set');
      CheckArt(D, BoolToStr(Pass, 'pass through', 'normal'));
      J := Query(D, ArtboardGetId, [], []);
      try
        Check(J.GetBool('artboard') and (J.FindPath('rect.x').AsNumber = 20) and
          (J.FindPath('rect.width').AsNumber = 50) and (J.GetStr('background') = 'color') and
          (J.GetStr('color') = '#0000FF'), 'object.artboard-get: ' + J.ToJson);
      finally
        J.Free;
      end;
      E := PsdTrip(D);
      try
        A := ObjArtboard(E[2]);
        Check((A <> nil) and (A.BgType = ArtBgColor) and (ArtRect(E[2]).Left = 20) and
          (ArtRect(E[2]).Bottom = 50), 'PSD keeps the artboard');
        CheckArt(E, 'PSD');
      finally
        E.Free;
      end;
      E := FxpTrip(D);
      try
        CheckArt(E, '.fxp');
      finally
        E.Free;
      end;
      E := TImgDocument(D.Clone);
      try
        Check(MergeGroup(E, 2) and (ObjArtboard(E[1]) = nil), 'Merge Group on the artboard');
        CheckArt(E, 'merged');
      finally
        E.Free;
      end;
      E := TImgDocument(D.Clone);
      try
        HiSetDocumentDepth(E, 16);
        CheckArt(E, '16 bit');
      finally
        E.Free;
      end;
      OffsetUnit(D, 2, 5, 3);
      Check((ArtRect(D[2]).Left = 25) and (ArtRect(D[2]).Top = 13), 'moving the group moves the artboard');
      OffsetUnit(D, 2, -5, -3);
      Check(Run(D, U, ArtboardSetId, ['background'], ['transparent']), 'artboard-set background=transparent');
      R := Comp8(D);
      Check(Near(Px(R, 50, 15), 255, 255, 255, 0) and Near(Px(R, 10, 30), 255, 255, 255, 0),
        'transparent: the document shows, still cut');
      R.Free;
      U.Undo;
      CheckArt(D, 'undo');
      U.Undo;
      Check(ObjArtboard(D[2]) = nil, 'undo: a plain group again');
      R := Comp8(D);
      Check(Near(Px(R, 10, 30), 250, 20, 20, 0), 'a plain group: not cut');
      R.Free;
    finally
      U.Free;
      D.Free;
    end;
  end;
  F := Corpus + 'artboard-bgcolor.psd';
  if (Corpus <> '') and FileExists(F) then
  begin
    D := LoadImageFile(F);
    try
      J := Query(D, ArtboardGetId, [], []);
      try
        Check(J.Find('artboards').Count = 2, 'artboard-bgcolor.psd: two artboards ' + J.ToJson);
      finally
        J.Free;
      end;
      R := Comp8(D);
      E := PsdTrip(D);
      try
        R2 := Comp8(E);
        Check(MaxDiff(R, R2) = 0, 'artboard-bgcolor.psd: PSD round trip');
        R2.Free;
        I := 0;
        while (I < E.Count) and (ObjArtboard(E[I]) = nil) do Inc(I);
        Check((I < E.Count) and (ObjArtboard(E[I]).BgType = ArtBgColor), 'the background colour kept');
      finally
        E.Free;
        R.Free;
      end;
    finally
      D.Free;
    end;
  end;
end;

begin
  Corpus := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if Corpus = '' then Corpus := GetEnvironmentVariable('PSD_CORPUS');
  if Corpus <> '' then Corpus := IncludeTrailingPathDelimiter(Corpus);
  TestShapeDensity;
  TestCorpusShapes;
  TestRasterize;
  TestFillStroke;
  TestAdjustMask;
  TestMaskView;
  TestArtboards;
  WriteLn(Format('TestShapeMask: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
