program TestShapeEdit;

(*
  FMXPaint - editing shape layers' fill and stroke (ImgShapeEdit) and the
  layer-effect details the dialog edits: contours, the bevel's texture and
  contour, gradient stops (ImgLayerFx / ImgLayerFxPsd).

  - object.shape-new / object.shape-set draw the same pixels as
    ImgVecFill.RenderVecFill given the same path, fill and stroke; the
    path stays attached (valid) afterwards, its PSD blocks sealed
  - undo restores pixels, path and style; a recorded macro replays to the
    same pixels; object.shape-get reports the style
  - PSD: an edited shape is written as a shape layer (fill block, vscg,
    vmsk, vstk) and read back with the same style and pixels; patterns go
    into the document's Patt block; a moved shape keeps its blocks and
    path at its new place; .fxp keeps everything
  - writes shapeedit_*.psd into FMX_TEST_OUT for TestShapeEdit_xcheck.py
    (psd-tools reads the fill type, stroke width, alignment, caps...)
  - effects: contours, a bevel texture and contour, gradient middle stops
    change the render as expected and survive the PSD round trip; effects
    that are not edited are written back byte for byte

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPsd, ImgPsdLayers, ImgLayers, ImgHiBit,
  ImgUndo, ImgMacro, ImgLayerFx, ImgLayerFxPsd, ImgLayerFxCmd, ImgLayersHi, ImgPsdVector,
  ImgVecFill, ImgShapeEdit, ImgJson;

var
  NPass, NFail: Integer;
  OutDir: string;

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

function Px(R: TRaster; X, Y: Integer): TPixel;
begin
  Result := R.PixelPtr(X, Y)^;
end;

function PS(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

(* the object's pixel at document (X, Y); transparent outside *)
function OPx(O: TImgObject; X, Y: Integer): TPixel;
begin
  if (X < O.Left) or (Y < O.Top) or (X >= O.Left + O.Raster.Width) or (Y >= O.Top + O.Raster.Height) then
    Result := MakePixel(0, 0, 0, 0)
  else
    Result := O.Raster.PixelPtr(X - O.Left, Y - O.Top)^;
end;

function SameObjPixels(A, B: TImgObject; out Info: string): Boolean;
var
  I: Integer;
  P, Q: TPixel;
begin
  Info := Format('A %d,%d %dx%d  B %d,%d %dx%d', [A.Left, A.Top, A.Raster.Width, A.Raster.Height,
    B.Left, B.Top, B.Raster.Width, B.Raster.Height]);
  Result := (A.Left = B.Left) and (A.Top = B.Top) and (A.Raster.Width = B.Raster.Width) and
    (A.Raster.Height = B.Raster.Height);
  if not Result then Exit;
  for I := 0 to A.Raster.Width * A.Raster.Height - 1 do
  begin
    P := A.Raster.Data[I];
    Q := B.Raster.Data[I];
    if (P.R <> Q.R) or (P.G <> Q.G) or (P.B <> Q.B) or (P.A <> Q.A) then
    begin
      Info := Info + Format(' first diff at %d: %s %s', [I, PS(P), PS(Q)]);
      Result := False;
      Exit;
    end;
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
    Result := Max(Result, Max(Max(Abs(P.R - Q.R), Abs(P.G - Q.G)), Max(Abs(P.B - Q.B), Abs(P.A - Q.A))));
  end;
end;

function Render(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

function NewDoc: TImgDocument;
begin
  Result := TImgDocument.Create(160, 120, MakePixel(255, 255, 255));
end;

function RunCmd(Doc: TImgDocument; const Id: string; const Keys, Vals: array of string): Boolean;
var
  P: TMacroParams;
  I: Integer;
begin
  P := TMacroParams.Create;
  try
    for I := 0 to High(Keys) do P.SetStr(Keys[I], Vals[I]);
    try
      ExecuteMacroCommand(Doc, Id, P);
      Result := True;
    except
      on E: Exception do
      begin
        WriteLn('  ', Id, ': ', E.Message);
        Result := False;
      end;
    end;
  finally
    P.Free;
  end;
end;

function SaveLoadPsd(D: TImgDocument; const FileName: string): TImgDocument;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SavePsdToStream(D, M);
    if FileName <> '' then M.SaveToFile(FileName);
    M.Position := 0;
    Result := LoadPsdFromStream(M);
  finally
    M.Free;
  end;
end;

function SaveLoadFxp(D: TImgDocument): TImgDocument;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SaveNativeToStream(D, M);
    M.Position := 0;
    Result := LoadNativeFromStream(M);
  finally
    M.Free;
  end;
end;

(* the reference: RenderVecFill on a fresh object, path in document pixels *)
function Reference(Doc: TImgDocument; V: TVecShape; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray): TImgObject;
begin
  Result := TImgObject.Create('ref', 1, 1);
  RenderVecFill(Result, V, 0, 0, Fill, Stroke, Dashes, 0, IntRect(0, 0, Doc.Width, Doc.Height),
    IntRect(0, 0, 0, 0), 0, 0, False, False);
end;

function Checker(N: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(N, N);
  for Y := 0 to N - 1 do
    for X := 0 to N - 1 do
      if ((X * 2 div N) + (Y * 2 div N)) mod 2 = 0 then Result.PixelPtr(X, Y)^ := MakePixel(250, 250, 250)
      else Result.PixelPtr(X, Y)^ := MakePixel(10, 10, 10);
end;

const
  RedBlue = '{"fill":{"type":"solid","color":"#FF0000"},"stroke":{"enabled":true,"width":4,' +
    '"align":"inside","content":{"type":"solid","color":"#0000FF"}}}';
  GradOut = '{"fill":{"type":"gradient","gradient":{"colors":"0:50:#FFFF00 2048:50:#00FF00 4096:50:#0000FF",' +
    '"alphas":"0:50:100 4096:50:100"},"style":"linear","angle":0},' +
    '"stroke":{"enabled":true,"width":6,"align":"outside","cap":"round","join":"round",' +
    '"dashes":[2,1],"opacity":80,"content":{"type":"solid","color":"#202020"}}}';

{ ---- shapes ---- }

procedure TestNewAndSet;
var
  Doc, D2, D3: TImgDocument;
  O, R, O2: TImgObject;
  V: TVecShape;
  F, S: TLayerEffect;
  St: TShapeStyle;
  U: TUndoStack;
  Info, Js, Before: string;
  Dashes: TFxSingleArray;
  B1: TRaster;
  M: TMacro;
  L: TStringList;
  J: TJsonNode;
begin
  WriteLn('-- object.shape-new / object.shape-set');
  Doc := NewDoc;
  U := TUndoStack.Create(Doc);
  try
    U.Push('New Shape');
    Check(RunCmd(Doc, 'object.shape-new', ['kind', 'rect', 'style'], ['rect', '20,20,100,80', RedBlue]),
      'shape-new runs');
    O := Doc.ActiveLayer;
    Check(Doc.Count = 2, 'a new object');
    Check(ObjVecShape(O) <> nil, 'the new shape has a valid path');
    Check(PsdKeepValid(O) and PsdKeepHas(O.PsdKeep, 'SoCo') and PsdKeepHas(O.PsdKeep, 'vmsk') and
      PsdKeepHas(O.PsdKeep, 'vstk') and PsdKeepHas(O.PsdKeep, 'vscg'), 'its PSD blocks are sealed: SoCo vscg vmsk vstk');
    (* the reference *)
    V := VecRectPath(20, 20, 120, 100);
    F := TLayerEffect.Create(fxColorOverlay);
    F.Color := MakePixel(255, 0, 0);
    S := TLayerEffect.Create(fxColorOverlay);
    S.Color := MakePixel(0, 0, 255);
    V.Stroke.Present := True;
    V.Stroke.Enabled := True;
    V.Stroke.FillEnabled := True;
    V.Stroke.Width := 4;
    V.Stroke.Align := 0;
    V.Stroke.MiterLimit := 100;
    V.Stroke.Opacity := 100;
    R := Reference(Doc, V, F, S, nil);
    Check(SameObjPixels(O, R, Info), 'shape-new draws what RenderVecFill draws: ' + Info);
    R.Free;
    V.Free;
    F.Free;
    S.Free;
    Check((OPx(O, 70, 60).R = 255) and (OPx(O, 70, 60).B = 0) and (OPx(O, 70, 60).A = 255), 'inside: red ' + PS(OPx(O, 70, 60)));
    Check((OPx(O, 21, 60).B = 255) and (OPx(O, 21, 60).A = 255), 'the inside stroke: blue ' + PS(OPx(O, 21, 60)));
    Check(OPx(O, 18, 60).A = 0, 'outside: nothing');
    B1 := O.Raster.Clone;
    Before := ShapeStyleToJson(ShapeStyleOf(Doc, O));
    (* shape-set *)
    U.Push('Shape Properties');
    Check(RunCmd(Doc, 'object.shape-set', ['style'], [GradOut]), 'shape-set runs');
    O := Doc.ActiveLayer;
    Check(ObjVecShape(O) <> nil, 'the path stays valid after the edit');
    Check(PsdKeepValid(O) and PsdKeepHas(O.PsdKeep, 'GdFl') and not PsdKeepHas(O.PsdKeep, 'SoCo'),
      'the fill block is now GdFl');
    Check((O.Left < 20) and (O.Top < 20), Format('an outside stroke grows the object (%d,%d)', [O.Left, O.Top]));
    V := VecRectPath(20, 20, 120, 100);
    F := TLayerEffect.Create(fxGradientOverlay);
    F.Gradient := FxGradientDefault(MakePixel(255, 255, 0), MakePixel(0, 0, 255));
    SetLength(F.Gradient.Stops, 3);
    F.Gradient.Stops[2] := F.Gradient.Stops[1];
    F.Gradient.Stops[1].Loc := 2048;
    F.Gradient.Stops[1].Color := MakePixel(0, 255, 0);
    F.Angle := 0;
    F.FillType := 1;
    S := TLayerEffect.Create(fxColorOverlay);
    S.Color := MakePixel(32, 32, 32);
    S.Opacity := 80;
    V.Stroke.Present := True;
    V.Stroke.Enabled := True;
    V.Stroke.FillEnabled := True;
    V.Stroke.Width := 6;
    V.Stroke.Align := 2;
    V.Stroke.Cap := 1;
    V.Stroke.Join := 1;
    V.Stroke.MiterLimit := 100;
    V.Stroke.Opacity := 80;
    SetLength(Dashes, 2);
    Dashes[0] := 2;
    Dashes[1] := 1;
    R := Reference(Doc, V, F, S, Dashes);
    Check(SameObjPixels(O, R, Info), 'shape-set re-renders as RenderVecFill does: ' + Info);
    R.Free;
    V.Free;
    F.Free;
    S.Free;
    Check(OPx(O, 70, 60).G > 200, 'the middle gradient stop (green) in the middle ' + PS(OPx(O, 70, 60)));
    (* the query *)
    Js := RunMacroQuery(Doc, 'object.shape-get', nil);
    J := JsonParse(Js);
    try
      Check((J.GetStr('kind') = 'shape') and J.GetBool('path-valid') and
        (J.Find('fill').GetStr('type') = 'gradient') and (J.Find('stroke').GetNum('width') = 6) and
        (J.Find('stroke').GetStr('align') = 'outside') and (J.Find('stroke').GetStr('cap') = 'round') and
        (J.Find('stroke').Find('dashes').Count = 2), 'shape-get reports the style');
    finally
      J.Free;
    end;
    (* undo *)
    U.Undo;
    O := Doc.ActiveLayer;
    Check((MaxDiff(O.Raster, B1) = 0) and (ObjVecShape(O) <> nil) and
      (ShapeStyleToJson(ShapeStyleOf(Doc, O)) = Before), 'undo brings back the pixels, the path and the style');
    U.Redo;
    O := Doc.ActiveLayer;
    Check(PsdKeepHas(O.PsdKeep, 'GdFl') and (ObjVecShape(O) <> nil), 'redo');
    (* record / replay *)
    D2 := NewDoc;
    M := TMacro.Create;
    L := TStringList.Create;
    try
      M.Add('object.shape-new', nil);
      M[0].Params.SetStr('kind', 'ellipse');
      M[0].Params.SetStr('rect', '10,10,60,50');
      M[0].Params.SetStr('style', RedBlue);
      M.Add('object.shape-set', nil);
      M[1].Params.SetStr('style', '{"fill":{"color":"#00FF00"},"stroke":{"width":2,"align":"center"}}');
      M.SaveToStrings(L);
      M.Clear;
      M.LoadFromStrings(L);
      PlayMacro(M, D2);
      D3 := NewDoc;
      RunCmd(D3, 'object.shape-new', ['kind', 'rect', 'style'], ['ellipse', '10,10,60,50', RedBlue]);
      RunCmd(D3, 'object.shape-set', ['style'], ['{"fill":{"color":"#00FF00"},"stroke":{"width":2,"align":"center"}}']);
      Check(SameObjPixels(D2.ActiveLayer, D3.ActiveLayer, Info), 'a saved macro replays to the same pixels: ' + Info);
      Check((OPx(D2.ActiveLayer, 35, 30).G = 255) and (OPx(D2.ActiveLayer, 35, 30).R = 0), 'the replayed fill is green');
      D3.Free;
    finally
      L.Free;
      M.Free;
      D2.Free;
    end;
    (* .fxp *)
    D2 := SaveLoadFxp(Doc);
    try
      O2 := D2[1];
      Check((ObjVecShape(O2) <> nil) and SameObjPixels(O, O2, Info), '.fxp keeps the shape and its path: ' + Info);
      Check((ShapeStyleOf(D2, O2) <> nil) and (ShapeStyleToJson(ShapeStyleOf(D2, O2)) = ShapeStyleToJson(ShapeStyleOf(Doc, O))),
        '.fxp keeps the style');
      D2.ActiveIndex := 1;
      Check(RunCmd(D2, 'object.shape-set', ['style'], ['{"stroke":{"enabled":false}}']), 'a shape read from .fxp can be edited');
      Check(OPx(D2[1], 70, 60).A = 255, 'still filled after turning the stroke off');
    finally
      D2.Free;
    end;
    (* PSD *)
    D2 := SaveLoadPsd(Doc, OutDir + 'shapeedit_grad.psd');
    try
      O2 := D2[1];
      Check(ObjVecShape(O2) <> nil, 'PSD: the path comes back');
      St := ShapeStyleOf(D2, O2);
      Check((St <> nil) and (St.FillType = sfGradient) and (Length(St.Fill.Gradient.Stops) = 3) and St.StrokeOn and
        (Abs(St.Width - 6) < 1e-6) and (St.Align = 2) and (St.Cap = 1) and (St.Join = 1) and
        (Length(St.Dashes) = 2) and (Abs(St.Opacity - 80) < 1e-6), 'PSD: the style comes back');
      Check(MaxDiff(O2.Raster, O.Raster) = 0, 'PSD: the pixels come back');
      St.Free;
      D2.ActiveIndex := 1;
      Check(RunCmd(D2, 'object.shape-set', ['style'], ['{"fill":{"type":"none"},"stroke":{"width":3,"align":"inside"}}']),
        'a shape read from PSD can be edited');
      O2 := D2[1];
      Check((OPx(O2, 70, 60).A = 0) and (OPx(O2, 21, 60).A > 0), 'fill off: only the stroke ' + PS(OPx(O2, 21, 60)));
      D3 := SaveLoadPsd(D2, OutDir + 'shapeedit_nofill.psd');
      St := ShapeStyleOf(D3, D3[1]);
      Check((St <> nil) and (St.FillType = sfNone) and (St.Align = 0), 'PSD: fill off comes back');
      St.Free;
      D3.Free;
    finally
      D2.Free;
    end;
    (* a moved shape *)
    O.Left := O.Left + 7;
    O.Top := O.Top + 3;
    D2 := SaveLoadPsd(Doc, OutDir + 'shapeedit_moved.psd');
    try
      O2 := D2[1];
      St := ShapeStyleOf(D2, O2);
      Check((St <> nil) and (St.FillType = sfGradient) and (O2.Left = O.Left) and (O2.Top = O.Top) and
        (ObjVecShape(O2) <> nil), 'PSD: a moved shape stays a shape at its new place');
      St.Free;
      if ObjVecShape(O2) <> nil then
        Check(ObjVecShape(O2).Inside(70 + 7 - O2.Left, 60 + 3 - O2.Top) and
          not ObjVecShape(O2).Inside(18 + 7 - O2.Left, 60 + 3 - O2.Top), 'PSD: the moved path is at its new place');
    finally
      D2.Free;
    end;
    B1.Free;
  finally
    U.Free;
    Doc.Free;
  end;
end;

procedure TestPatternAndShapes;
var
  Doc, D2: TImgDocument;
  O: TImgObject;
  St: TShapeStyle;
  P: TRaster;
  Info: string;
begin
  WriteLn('-- pattern fills, ellipses, polygons');
  Doc := NewDoc;
  try
    RunCmd(Doc, 'object.shape-new', ['kind', 'rect'], ['ellipse', '10,10,100,80']);
    O := Doc.ActiveLayer;
    Check((OPx(O, 60, 50).A = 255) and (OPx(O, 12, 12).A = 0), 'an ellipse is round');
    St := ShapeStyleOf(Doc, O);
    St.SetFillKind(fxPatternOverlay);
    P := Checker(8);
    St.Fill.Pattern := P;
    St.Fill.PatternName := 'checker';
    St.Fill.Link := False;
    ApplyShapeStyle(Doc, O, St);
    Check(St.Fill.PatternId <> '', 'a new pattern gets an id');
    Check(PsdKeepHas(Doc.PsdGlobalKeep, 'Patt') and PsdKeepHas(O.PsdKeep, 'PtFl'), 'the pattern goes into the Patt block');
    Check((OPx(O, 50, 40).R in [10, 250]) and (OPx(O, 50, 40).A = 255), 'pattern pixels ' + PS(OPx(O, 50, 40)));
    D2 := SaveLoadPsd(Doc, OutDir + 'shapeedit_pattern.psd');
    try
      St.Free;
      St := ShapeStyleOf(D2, D2[1]);
      Check((St <> nil) and (St.FillType = sfPattern) and (St.Fill.Pattern <> nil) and
        (St.Fill.Pattern.Width = 8), 'PSD: the pattern fill comes back with its pattern');
      Check(SameObjPixels(D2[1], O, Info), 'PSD: pattern pixels ' + Info);
      (* the same pattern again: no second copy *)
      D2.ActiveIndex := 1;
      RunCmd(D2, 'object.shape-set', ['style'], ['{"stroke":{"enabled":true,"width":2}}']);
      Check(PsdKeepCount(D2.PsdGlobalKeep) >= 1, 'the document keeps its Patt block');
    finally
      D2.Free;
      St.Free;
    end;
    RunCmd(Doc, 'object.shape-new', ['kind', 'points', 'style'], ['polygon', '100,10 150,10 125,60',
      '{"fill":{"color":"#00FF00"}}']);
    O := Doc.ActiveLayer;
    Check((OPx(O, 125, 30).G = 255) and (OPx(O, 102, 50).A = 0), 'a polygon');
    Check(not RunCmd(Doc, 'object.shape-new', ['kind', 'points'], ['polygon', '1,1 2,2']), 'two points are refused');
    (* the shape tools' "Shape layer" option: a centred stroke, no fill, the tool's opacity *)
    Check(RunCmd(Doc, 'object.shape-new', ['kind', 'rect', 'style', 'opacity'], ['ellipse', '90,20,60,40',
      '{"fill":{"type":"none","color":"#FF0000"},"stroke":{"enabled":true,"width":4,"align":"center",' +
      '"content":{"type":"solid","color":"#FF0000"}}}', '50']), 'a stroked ellipse from the tool');
    Check((Doc.ActiveLayer.Opacity = 128) and (OPx(Doc.ActiveLayer, 120, 40).A = 0) and
      (OPx(Doc.ActiveLayer, 120, 20).R = 255) and (OPx(Doc.ActiveLayer, 120, 20).A > 128), 'its opacity, hollow inside, the stroke on the path');
    Doc.ActiveIndex := Doc.Count - 2;
    (* a painted shape is pixels *)
    O.Raster.PixelPtr(1, 1)^ := MakePixel(1, 2, 3);
    Check(not RunCmd(Doc, 'object.shape-set', ['style'], ['{}']), 'a painted shape is not editable');
    Doc.ActiveIndex := 0;
    Check(not RunCmd(Doc, 'object.shape-set', ['style'], ['{}']), 'a plain object is not editable');
  finally
    Doc.Free;
  end;
end;

{ ---- effects ---- }

function FxDoc(const Json: string): TImgDocument;
var
  O: TImgObject;
begin
  Result := TImgDocument.Create(120, 100, MakePixel(255, 255, 255));
  O := TImgObject.Create('box', 60, 50);
  O.Raster.Clear(MakePixel(200, 120, 60));
  O.Left := 30;
  O.Top := 25;
  Result.AddObject(O);
  Result.ActiveIndex := 1;
  SetObjectFxJson(Result, 1, Json);
end;

function RenderJson(const Json: string): TRaster;
var
  D: TImgDocument;
begin
  D := FxDoc(Json);
  try
    Result := Render(D);
  finally
    D.Free;
  end;
end;

function FirstFx(D: TImgDocument; I: Integer): TLayerEffect;
begin
  if ObjFx(D[I]) = nil then Result := nil else Result := ObjFx(D[I])[0];
end;

procedure TestEffects;
var
  A, B: TRaster;
  D, D2, D3: TImgDocument;
  E: TLayerEffect;
  Fx: TLayerFx;
  J, Pat: string;
  T: TRaster;
  M: TMemoryStream;
  I, K, Ofs, Len: Integer;
  Sig, Key: string;
  Raw1, Raw2: TBytes;
begin
  WriteLn('-- contours, textures, gradient stops');
  (* contours: drop shadow, linear vs. cone *)
  A := RenderJson('{"effects":[{"type":"drop-shadow","distance":0,"size":10,"opacity":100}]}');
  B := RenderJson('{"effects":[{"type":"drop-shadow","distance":0,"size":10,"opacity":100,"contour":"0,0 128,255 255,0"}]}');
  Check(MaxDiff(A, B) > 20, Format('a cone contour changes the shadow (%d)', [MaxDiff(A, B)]));
  (* a cone: the middle of the falloff is darkest, the shadow's core light again *)
  Check(Px(B, 25, 50).R < Px(A, 25, 50).R, 'the cone darkens the shadow halfway out ' + PS(Px(A, 25, 50)) + PS(Px(B, 25, 50)));
  A.Free;
  B.Free;
  (* contour round trip through lfx2 *)
  D := FxDoc('{"effects":[{"type":"outer-glow","size":12,"contour":"0,0 64,200 255,255"},' +
    '{"type":"satin","contour":"0,0 128,255* 255,0*"}]}');
  try
    D2 := SaveLoadPsd(D, '');
    try
      Fx := ObjFx(D2[1]);
      Check((Fx <> nil) and (Fx.Count = 2), 'PSD: two effects');
      if (Fx <> nil) and (Fx.Count = 2) then
      begin
        E := Fx.FirstOf(fxOuterGlow);
        Check((E <> nil) and (FxContourToText(E.Contour) = '0,0 64,200 255,255'), 'PSD: the glow contour comes back');
        E := Fx.FirstOf(fxSatin);
        Check((E <> nil) and (FxContourToText(E.Contour) = '0,0 128,255* 255,0*'), 'PSD: the satin corner contour comes back');
      end;
      A := Render(D);
      B := Render(D2);
      Check(MaxDiff(A, B) <= 1, Format('PSD: contoured effects draw the same (%d)', [MaxDiff(A, B)]));
      A.Free;
      B.Free;
      (* unchanged: byte for byte *)
      D3 := SaveLoadPsd(D2, '');
      try
        Check((ObjFx(D3[1]) <> nil) and (Length(ObjFx(D3[1]).PsdRaw) > 0) and
          (Length(ObjFx(D3[1]).PsdRaw) = Length(ObjFx(D2[1]).PsdRaw)) and
          CompareMem(@ObjFx(D3[1]).PsdRaw[0], @ObjFx(D2[1]).PsdRaw[0], Length(ObjFx(D2[1]).PsdRaw)),
          'PSD: unchanged effects are written back byte for byte');
      finally
        D3.Free;
      end;
    finally
      D2.Free;
    end;
  finally
    D.Free;
  end;
  (* the bevel's contour *)
  A := RenderJson('{"effects":[{"type":"bevel-emboss","size":10,"contour":"0,0 128,255 255,0"}]}');
  B := RenderJson('{"effects":[{"type":"bevel-emboss","size":10,"contour":"0,0 128,255 255,0","use-contour":true}]}');
  Check(MaxDiff(A, B) > 20, Format('the bevel''s own contour changes its shading (%d)', [MaxDiff(A, B)]));
  A.Free;
  B.Free;
  (* gloss contour *)
  A := RenderJson('{"effects":[{"type":"bevel-emboss","size":10}]}');
  B := RenderJson('{"effects":[{"type":"bevel-emboss","size":10,"gloss-contour":"0,0 128,255 255,0"}]}');
  Check(MaxDiff(A, B) > 20, Format('the gloss contour changes the shading (%d)', [MaxDiff(A, B)]));
  A.Free;
  B.Free;
  (* the texture *)
  T := Checker(8);
  D := FxDoc('{"effects":[{"type":"bevel-emboss","size":3}]}');
  try
    A := Render(D);
    E := FirstFx(D, 1);
    E.UseTexture := True;
    E.TexPattern := T.Clone;
    E.TexPatternName := 'checker';
    E.TexPatternId := NewPatternId;
    E.TexDepth := 300;
    E.TexScale := 100;
    ObjFx(D[1]).DropCache;
    B := Render(D);
    Check(MaxDiff(A, B) > 20, Format('a texture shades the flat inside of a bevel (%d)', [MaxDiff(A, B)]));
    K := 0;
    for I := 40 to 80 do
      if (Px(A, I, 50).R = 200) and (Px(B, I, 50).R <> 200) then Inc(K);
    Check(K >= 8, Format('the texture: relief at the cells'' edges inside (%d pixels of a row)', [K]));
    A.Free;
    E.TexInvert := True;
    ObjFx(D[1]).DropCache;
    A := Render(D);
    Check(MaxDiff(A, B) > 20, 'inverting the texture swaps its relief');
    (* the JSON *)
    J := LayerFxToJson(ObjFx(D[1]), False);
    Fx := LayerFxFromJson(J);
    try
      Check((Fx[0].TexPattern <> nil) and Fx[0].UseTexture and Fx[0].TexInvert and (Fx[0].TexDepth = 300),
        'JSON keeps the texture');
    finally
      Fx.Free;
    end;
    D2 := SaveLoadPsd(D, '');
    try
      E := FirstFx(D2, 1);
      Check((E <> nil) and E.UseTexture and (E.TexPattern <> nil) and (E.TexPattern.Width = 8) and
        E.TexInvert and (Abs(E.TexDepth - 300) < 1e-6) and (E.TexPatternId = FirstFx(D, 1).TexPatternId),
        'PSD: the texture comes back (pattern, depth, invert)');
      B.Free;
      B := Render(D2);
      Check(MaxDiff(A, B) <= 1, Format('PSD: the textured bevel draws the same (%d)', [MaxDiff(A, B)]));
    finally
      D2.Free;
    end;
    A.Free;
    B.Free;
  finally
    D.Free;
    T.Free;
  end;
  (* gradient middle stops: overlay, stroke, glow *)
  D := FxDoc('{"effects":[{"type":"gradient-overlay","angle":0,"gradient":{"colors":' +
    '"0:50:#FF0000 2048:50:#00FF00 4096:50:#0000FF","alphas":"0:50:100 4096:50:100"}},' +
    '{"type":"stroke","size":3,"fill":"gradient","gradient":{"colors":"0:50:#000000 1024:30:#FFFFFF 4096:50:#000000",' +
    '"alphas":"0:50:100 4096:50:100"}},{"type":"outer-glow","use-gradient":true,"size":8,"gradient":{"colors":' +
    '"0:50:#FF00FF 2000:50:#00FFFF 4096:50:#FFFF00","alphas":"0:50:100 3000:50:40 4096:50:0"}}]}');
  try
    A := Render(D);
    Check((Px(A, 60, 50).G > 200) and (Px(A, 60, 50).R < 60), 'the middle stop of a gradient overlay ' + PS(Px(A, 60, 50)));
    D2 := SaveLoadPsd(D, '');
    try
      Fx := ObjFx(D2[1]);
      Check((Fx <> nil) and (Length(Fx.FirstOf(fxGradientOverlay).Gradient.Stops) = 3) and
        (Fx.FirstOf(fxGradientOverlay).Gradient.Stops[1].Color.G = 255), 'PSD: the overlay''s middle stop');
      Check((Fx <> nil) and (Length(Fx.FirstOf(fxStroke).Gradient.Stops) = 3) and
        (Fx.FirstOf(fxStroke).Gradient.Stops[1].Mid = 30), 'PSD: the stroke''s middle stop and its midpoint');
      Check((Fx <> nil) and (Length(Fx.FirstOf(fxOuterGlow).Gradient.Stops) = 3) and
        (Length(Fx.FirstOf(fxOuterGlow).Gradient.Alphas) = 3), 'PSD: the glow''s middle colour and opacity stops');
      B := Render(D2);
      Check(MaxDiff(A, B) <= 1, Format('PSD: gradients with middle stops draw the same (%d)', [MaxDiff(A, B)]));
      B.Free;
    finally
      D2.Free;
    end;
    (* removing the middle stop changes the render *)
    E := ObjFx(D[1]).FirstOf(fxGradientOverlay);
    E.Gradient.Stops[1] := E.Gradient.Stops[2];
    SetLength(E.Gradient.Stops, 2);
    ObjFx(D[1]).DropCache;
    B := Render(D);
    Check(Px(B, 60, 50).G < 60, 'without the middle stop the middle is no longer green ' + PS(Px(B, 60, 50)));
    A.Free;
    B.Free;
  finally
    D.Free;
  end;
  (* an edited effect next to unchanged ones: lfx2 rebuilt, the others keep
     their descriptors *)
  D := FxDoc('{"effects":[{"type":"drop-shadow","size":4},{"type":"bevel-emboss","size":6}]}');
  try
    D2 := SaveLoadPsd(D, '');
    try
      Raw1 := ObjFx(D2[1]).FirstOf(fxDropShadow).PsdDesc;
      ObjFx(D2[1]).FirstOf(fxBevel).UseShape := True;
      ObjFx(D2[1]).FirstOf(fxBevel).Contour := FxTextToContour('0,0 128,255 255,0');
      D3 := SaveLoadPsd(D2, '');
      try
        Raw2 := ObjFx(D3[1]).FirstOf(fxDropShadow).PsdDesc;
        Check((Length(Raw1) = Length(Raw2)) and (Length(Raw1) > 0) and CompareMem(@Raw1[0], @Raw2[0], Length(Raw1)),
          'PSD: the shadow next to an edited bevel keeps its descriptor');
        E := ObjFx(D3[1]).FirstOf(fxBevel);
        Check((E <> nil) and E.UseShape and (FxContourToText(E.Contour) = '0,0 128,255 255,0'),
          'PSD: the bevel''s contour switch and curve come back');
      finally
        D3.Free;
      end;
    finally
      D2.Free;
    end;
  finally
    D.Free;
  end;
  (* the corpus: every file with effects writes them back unchanged *)
  if GetEnvironmentVariable('FMX_PSD_CORPUS') <> '' then
  begin
    Pat := IncludeTrailingPathDelimiter(GetEnvironmentVariable('FMX_PSD_CORPUS')) + 'layer_effects.psd';
    if FileExists(Pat) then
    begin
      M := TMemoryStream.Create;
      try
        M.LoadFromFile(Pat);
        M.Position := 0;
        D := LoadPsdFromStream(M);
      finally
        M.Free;
      end;
      try
        D2 := SaveLoadPsd(D, '');
        try
          K := 0;
          for I := 0 to Min(D.Count, D2.Count) - 1 do
            if (ObjFx(D[I]) <> nil) and (Length(ObjFx(D[I]).PsdRaw) > 0) then
            begin
              Raw1 := ObjFx(D[I]).PsdRaw;
              if (ObjFx(D2[I]) = nil) then Inc(K)
              else
              begin
                Raw2 := ObjFx(D2[I]).PsdRaw;
                if (Length(Raw1) <> Length(Raw2)) or not CompareMem(@Raw1[0], @Raw2[0], Length(Raw1)) then Inc(K);
              end;
            end;
          Check(K = 0, 'layer_effects.psd: every layer''s effect blocks come back byte for byte');
        finally
          D2.Free;
        end;
      finally
        D.Free;
      end;
    end;
  end;
  Ofs := 0; Len := 0; Sig := ''; Key := '';
end;

begin
  NPass := 0;
  NFail := 0;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := GetTempDir;
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  try
    TestNewAndSet;
    TestPatternAndShapes;
    TestEffects;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestShapeEdit: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
