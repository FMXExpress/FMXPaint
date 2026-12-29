program TestLayerFx;

(*
  FMXPaint - layer effects (ImgLayerFx, ImgLayerFxPsd, ImgLayerFxCmd).

  - the text form: every kind survives JSON, defaults, bad text raises
  - drawing: drop shadow, stroke, colour overlay, glow on a square, in
    8 and 16 bits, effects off, fill opacity, clipping
  - .fxp: effects and the global light survive the LYFX chunk
  - PSD: effects written as lfx2 come back the same; untouched effects read
    from a file are written back byte for byte
  - undo / redo of an effects change; macro commands object.layer-fx and
    object.clear-fx
  - reference renders: when FMX_PSD_CORPUS names psd-tools' test files,
    effects files there must match Photoshop's merged image

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPsd, ImgPsdLayers, ImgLayers, ImgHiBit,
  ImgUndo, ImgMacro, ImgLayerFx, ImgLayerFxPsd, ImgLayerFxCmd, ImgLayersHi, ImgHiPar;

var
  NPass, NFail: Integer;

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

(* white 64x64 document with a red 20x20 square object at (22, 22) *)
function SameBytes(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) > 0) and (Length(A) = Length(B)) and CompareMem(@A[0], @B[0], Length(A));
end;

(* effects in kind order, the order of each kind kept (PSD stores them by kind) *)
procedure SortByKind(Fx: TLayerFx);
var
  I, J: Integer;
begin
  for I := 1 to Fx.Count - 1 do
  begin
    J := I;
    while (J > 0) and (Ord(Fx[J - 1].Kind) > Ord(Fx[J].Kind)) do
    begin
      Fx.Move(J, J - 1);
      Dec(J);
    end;
  end;
end;

function SquareDoc: TImgDocument;
var
  O: TImgObject;
begin
  Result := TImgDocument.Create(64, 64, MakePixel(255, 255, 255));
  O := TImgObject.Create('Square', 20, 20);
  O.Raster.Clear(MakePixel(255, 0, 0));
  O.Left := 22;
  O.Top := 22;
  Result.AddObject(O);
  Result.ActiveIndex := 1;
end;

function Render(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

function Render16(D: TImgDocument): TRaster16;
begin
  Result := TRaster16.Create(D.Width, D.Height);
  HiComposite(D, Result);
end;

function Px(R: TRaster; X, Y: Integer): TPixel;
begin
  Result := R.PixelPtr(X, Y)^;
end;

function Near(const P: TPixel; R, G, B, Tol: Integer): Boolean;
begin
  Result := (Abs(P.R - R) <= Tol) and (Abs(P.G - G) <= Tol) and (Abs(P.B - B) <= Tol);
end;

function PS(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

procedure TestJson;
var
  Fx, Back: TLayerFx;
  K: TFxKind;
  E: TLayerEffect;
  Ok: Boolean;
begin
  Fx := TLayerFx.Create;
  try
    for K := Low(TFxKind) to High(TFxKind) do Fx.AddNew(K);
    Fx[0].Color := MakePixel(10, 20, 30);
    Fx[0].Distance := 7;
    Fx[0].Mode := bmScreen;
    E := Fx.FirstOf(fxStroke);
    E.Position := 2;
    E.FillType := 1;
    E.Gradient := FxGradientDefault(MakePixel(0, 0, 255), MakePixel(255, 255, 0));
    Fx.FirstOf(fxBevel).Contour := FxTextToContour('0,0 128,200* 255,255');
    Fx.FillOpacity := 128;
    Back := LayerFxFromJson(LayerFxToJson(Fx));
    try
      Check(Back.Signature = Fx.Signature, 'JSON round trip keeps every kind and parameter');
      Check(Back.Count = Ord(High(TFxKind)) + 1, 'JSON round trip: ten effects');
    finally
      Back.Free;
    end;
  finally
    Fx.Free;
  end;
  Back := LayerFxFromJson('{"effects":[{"type":"drop-shadow"}]}');
  try
    Check((Back.Count = 1) and (Back[0].Kind = fxDropShadow) and (Back[0].Mode = bmMultiply) and
      (Abs(Back[0].Opacity - 75) < 1e-6) and (Back[0].Distance = 5), 'JSON: missing keys take Photoshop''s defaults');
  finally
    Back.Free;
  end;
  Ok := False;
  try
    LayerFxFromJson('{"effects":[{"type":"no-such-effect"').Free;
  except
    Ok := True;
  end;
  Check(Ok, 'JSON: malformed text raises');
end;

procedure TestDrawing;
var
  D: TImgDocument;
  Fx: TLayerFx;
  E: TLayerEffect;
  R: TRaster;
  H: TRaster16;
  P: TPixel;
  Q: TPixel16;
begin
  D := SquareDoc;
  try
    R := Render(D);
    Check(Near(Px(R, 50, 50), 255, 255, 255, 0), 'no effects: white beside the square');
    R.Free;
    Fx := EnsureObjFx(D[1]);
    E := Fx.AddNew(fxDropShadow);
    E.Size := 0;
    E.Distance := 4;
    E.Angle := 90;
    E.UseGlobal := False;
    E.Opacity := 100;
    E.Mode := bmNormal;
    R := Render(D);
    try
      Check(Near(Px(R, 30, 43), 0, 0, 0, 2), 'drop shadow: black under the square ' + PS(Px(R, 30, 43)));
      Check(Near(Px(R, 30, 30), 255, 0, 0, 0), 'drop shadow: the square stays on top');
      Check(Near(Px(R, 30, 20), 255, 255, 255, 0), 'drop shadow: nothing above the square');
    finally
      R.Free;
    end;
    E.Enabled := False;
    E := Fx.AddNew(fxStroke);
    E.Size := 3;
    E.Position := 0;
    E.Color := MakePixel(0, 0, 255);
    R := Render(D);
    try
      Check(Near(Px(R, 20, 30), 0, 0, 255, 2), 'outside stroke: blue beside the square ' + PS(Px(R, 20, 30)));
      Check(Near(Px(R, 17, 30), 255, 255, 255, 2), 'outside stroke: 3 pixels wide');
      Check(Near(Px(R, 30, 30), 255, 0, 0, 0), 'outside stroke: inside untouched');
    finally
      R.Free;
    end;
    E.Position := 1;
    R := Render(D);
    try
      Check(Near(Px(R, 22, 30), 0, 0, 255, 2) and Near(Px(R, 21, 30), 255, 255, 255, 0),
        'inside stroke: on the square''s edge only');
    finally
      R.Free;
    end;
    E.Enabled := False;
    E := Fx.AddNew(fxColorOverlay);
    E.Color := MakePixel(0, 255, 0);
    E.Opacity := 50;
    R := Render(D);
    try
      Check(Near(Px(R, 30, 30), 128, 128, 0, 2), 'colour overlay 50%: red and green mixed ' + PS(Px(R, 30, 30)));
    finally
      R.Free;
    end;
    Fx.Master := False;
    R := Render(D);
    try
      Check(Near(Px(R, 30, 30), 255, 0, 0, 0), 'effects switched off: plain square');
    finally
      R.Free;
    end;
    Fx.Master := True;
    (* fill opacity fades the pixels, not the overlay *)
    E.Opacity := 100;
    Fx.FillOpacity := 0;
    R := Render(D);
    try
      Check(Near(Px(R, 30, 30), 0, 255, 0, 2), 'fill 0: the overlay still shows ' + PS(Px(R, 30, 30)));
    finally
      R.Free;
    end;
    Fx.FillOpacity := 255;
    E.Enabled := False;
    E := Fx.AddNew(fxOuterGlow);
    E.Color := MakePixel(255, 255, 0);
    E.Size := 6;
    E.Mode := bmNormal;
    E.Opacity := 100;
    R := Render(D);
    try
      P := Px(R, 20, 30);
      Check((P.B < 200) and (P.R > 240), 'outer glow: yellow near the edge ' + PS(P));
      Check(Near(Px(R, 10, 30), 255, 255, 255, 0), 'outer glow: gone beyond its size');
    finally
      R.Free;
    end;
    (* 16 bits: the same picture *)
    HiSetDocumentDepth(D, 16);
    H := Render16(D);
    try
      Q := H.PixelPtr(20, 30)^;
      Check((Abs(Q.R div 257 - P.R) <= 2) and (Abs(Q.G div 257 - P.G) <= 2) and (Abs(Q.B div 257 - P.B) <= 2),
        Format('16 bits: the glow matches 8 bits (%d,%d,%d)', [Q.R div 257, Q.G div 257, Q.B div 257]));
      Q := H.PixelPtr(30, 30)^;
      Check((Q.R = 65535) and (Q.G = 0), '16 bits: the square');
    finally
      H.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestClipping;
var
  D: TImgDocument;
  C: TImgObject;
  E: TLayerEffect;
  R: TRaster;
begin
  D := SquareDoc;
  try
    E := EnsureObjFx(D[1]).AddNew(fxStroke);
    E.Size := 2;
    E.Position := 1;
    E.Color := MakePixel(0, 0, 0);
    C := TImgObject.Create('Clip', 64, 64);
    C.Raster.Clear(MakePixel(0, 255, 0));
    C.Clipped := True;
    D.AddObject(C);
    R := Render(D);
    try
      Check(Near(Px(R, 30, 30), 0, 255, 0, 0), 'clipped layer paints inside the base');
      Check(Near(Px(R, 22, 30), 0, 0, 0, 2), 'base effects go over the clipping group ' + PS(Px(R, 22, 30)));
      Check(Near(Px(R, 10, 30), 255, 255, 255, 0), 'clipped layer stays inside the base');
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestFxp;
var
  D, B: TImgDocument;
  S: TMemoryStream;
  E: TLayerEffect;
begin
  D := SquareDoc;
  S := TMemoryStream.Create;
  try
    E := EnsureObjFx(D[1]).AddNew(fxBevel);
    E.Depth := 250;
    EnsureObjFx(D[1]).AddNew(fxDropShadow).Size := 11;
    D.FxGlobalAngle := 45;
    D.FxGlobalAltitude := 60;
    SaveImageToStream(D, S, '.fxp');
    S.Position := 0;
    B := LoadImageFromStream(S, '.fxp');
    try
      Check((ObjFx(B[1]) <> nil) and (ObjFx(B[1]).Signature = ObjFx(D[1]).Signature), '.fxp: effects survive');
      Check(ObjFx(B[0]) = nil, '.fxp: objects without effects stay without');
      Check((B.FxGlobalAngle = 45) and (B.FxGlobalAltitude = 60), '.fxp: global light survives');
    finally
      B.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

procedure TestPsd;
var
  D, B, C: TImgDocument;
  S, S2: TMemoryStream;
  E: TLayerEffect;
  R1, R2: TRaster;
  I, Diff: Integer;
begin
  D := SquareDoc;
  S := TMemoryStream.Create;
  S2 := TMemoryStream.Create;
  try
    E := EnsureObjFx(D[1]).AddNew(fxDropShadow);
    E.Distance := 6;
    E.Size := 4;
    E := EnsureObjFx(D[1]).AddNew(fxStroke);
    E.Size := 3;
    E.Color := MakePixel(0, 0, 255);
    E := EnsureObjFx(D[1]).AddNew(fxStroke);
    E.Size := 6;
    E.Color := MakePixel(0, 255, 0);
    EnsureObjFx(D[1]).FillOpacity := 200;
    SavePsdToStream(D, S);
    S.Position := 0;
    B := LoadPsdFromStream(S);
    try
      Check(ObjFx(B[1]) <> nil, 'PSD: effects read back');
      if ObjFx(B[1]) <> nil then
      begin
        Check(ObjFx(B[1]).Count = 3, Format('PSD: three effects (two strokes: lmfx) - %d', [ObjFx(B[1]).Count]));
        Check(ObjFx(B[1]).FillOpacity = 200, 'PSD: fill opacity read back');
        SortByKind(ObjFx(B[1]));
        SortByKind(ObjFx(D[1]));
        Check(LayerFxToJson(ObjFx(B[1]), False) = LayerFxToJson(ObjFx(D[1]), False),
          'PSD: the same parameters');
        if LayerFxToJson(ObjFx(B[1]), False) <> LayerFxToJson(ObjFx(D[1]), False) then
        begin
          WriteLn(LayerFxToJson(ObjFx(D[1]), False));
          WriteLn(LayerFxToJson(ObjFx(B[1]), False));
        end;
      end;
      R1 := Render(D);
      R2 := Render(B);
      try
        Diff := 0;
        for I := 0 to R1.Width * R1.Height - 1 do
          Diff := Max(Diff, Max(Abs(R1.Data[I].R - R2.Data[I].R), Abs(R1.Data[I].B - R2.Data[I].B)));
        Check(Diff <= 1, Format('PSD: the same picture (max %d)', [Diff]));
      finally
        R1.Free;
        R2.Free;
      end;
      (* untouched: the blocks read are written again unchanged *)
      SavePsdToStream(B, S2);
      S2.Position := 0;
      C := LoadPsdFromStream(S2);
      try
        Check((ObjFx(C[1]) <> nil) and SameBytes(ObjFx(C[1]).PsdRaw, ObjFx(B[1]).PsdRaw),
          'PSD: unchanged effects are written back byte for byte');
      finally
        C.Free;
      end;
    finally
      B.Free;
    end;
  finally
    S.Free;
    S2.Free;
    D.Free;
  end;
end;

procedure TestUndoMacro;
var
  D: TImgDocument;
  U: TUndoStack;
  P: TMacroParams;
  Sig: string;
begin
  D := SquareDoc;
  U := TUndoStack.Create(D);
  P := TMacroParams.Create;
  try
    P.SetStr('fx', '{"effects":[{"type":"stroke","size":5,"color":"#00FF00"}]}');
    P.SetFloat('global-angle', 30);
    U.Push('Layer Effects');
    ExecuteMacroCommand(D, 'object.layer-fx', P);
    Check((ObjFx(D[1]) <> nil) and (ObjFx(D[1]).Count = 1) and (ObjFx(D[1])[0].Size = 5),
      'object.layer-fx sets the effects');
    Check(D.FxGlobalAngle = 30, 'object.layer-fx sets the global light');
    Sig := ObjFx(D[1]).Signature;
    U.Undo;
    Check((ObjFx(D[1]) = nil) or not ObjFx(D[1]).IsActive, 'undo removes them');
    Check(D.FxGlobalAngle = 120, 'undo restores the global light');
    U.Redo;
    Check((ObjFx(D[1]) <> nil) and (ObjFx(D[1]).Signature = Sig), 'redo brings them back');
    P.Clear;
    U.Push('Clear Layer Effects');
    ExecuteMacroCommand(D, 'object.clear-fx', P);
    Check(ObjFx(D[1]) = nil, 'object.clear-fx removes them');
    U.Undo;
    Check((ObjFx(D[1]) <> nil) and (ObjFx(D[1]).Signature = Sig), 'undo of clear');
    Check(ObjectFxJson(D[1]) <> '', 'copy: the effects as text');
    SetObjectFxJson(D, 0, ObjectFxJson(D[1]));
    Check((ObjFx(D[0]) <> nil) and (ObjFx(D[0]).Signature = Sig), 'paste onto another object');
  finally
    P.Free;
    U.Free;
    D.Free;
  end;
end;

(* psd-tools' effects test files (saved by Photoshop): our objects against
   Photoshop's merged image, over white *)
procedure TestCorpus;
const
  Files: array[0..11] of string = ('effects/drop-shadow-stroke-outer.psd', 'effects/stroke-positions.psd',
    'effects/inset-stroke-sizes.psd', 'effects/stroke-fills.psd', 'effects/outer-glow-softer.psd',
    'effects/stroke-blend-mode.psd', 'effects/drop-shadow-stroke-hollow.psd', 'effects/feathered-stroke.psd',
    'stroke.psd', 'stroke-center.psd', 'effects/group-stroke-off-canvas.psd', 'patterns.psd');
var
  Root, F: string;
  I, J, Big, MaxD, Dd: Integer;
  Ed, Pv: TImgDocument;
  A, B: TRaster;
  W, P: TPixel;
begin
  Root := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if (Root = '') or not DirectoryExists(Root) then
  begin
    WriteLn('NOTE: FMX_PSD_CORPUS not set, reference renders skipped');
    Exit;
  end;
  for I := 0 to High(Files) do
  begin
    F := IncludeTrailingPathDelimiter(Root) + Files[I];
    if not FileExists(F) then
    begin
      WriteLn('NOTE: missing ', Files[I]);
      Continue;
    end;
    Ed := LoadImageFile(F);
    PsdForcePreview := True;
    try
      Pv := LoadImageFile(F);
    finally
      PsdForcePreview := False;
    end;
    A := TRaster.Create(Ed.Width, Ed.Height);
    B := TRaster.Create(Pv.Width, Pv.Height);
    try
      Ed.Composite(A, False);
      Pv.Composite(B, False);
      Big := 0;
      MaxD := 0;
      for J := 0 to A.Width * A.Height - 1 do
      begin
        W := MakePixel(255, 255, 255);
        P := W;
        BlendPixel(W, A.Data[J], bmNormal, 255);
        BlendPixel(P, B.Data[J], bmNormal, 255);
        Dd := Max(Abs(W.R - P.R), Max(Abs(W.G - P.G), Abs(W.B - P.B)));
        if Dd > MaxD then MaxD := Dd;
        if Dd > 8 then Inc(Big);
      end;
      Check(Big * 100.0 / (A.Width * A.Height) < 0.5,
        Format('%s matches Photoshop (%.2f%% off by more than 8, max %d)',
          [Files[I], Big * 100.0 / (A.Width * A.Height), MaxD]));
    finally
      A.Free;
      B.Free;
      Ed.Free;
      Pv.Free;
    end;
  end;
end;

(* 16 bits with the compositor's bounds and row bands on threads: the
   effects reach past their layers (a shadow inside a group, a stroked
   clipping base) and come out the same as drawn plainly *)
procedure TestHiBands;
var
  D: TImgDocument;
  O, C: TImgObject;
  E: TLayerEffect;
  SavedPar: THiParallelProc;
  SavedMin: Integer;

  procedure Compare(const What: string);
  var
    A, B: TRaster16;
    CR: TIntRect;
    Q: TPixel16;
  begin
    A := TRaster16.Create(0, 0);
    B := TRaster16.Create(0, 0);
    try
      CR := IntRect(0, 0, D.Width, D.Height);
      HiParallel := nil;
      HiBandMinPixels := SavedMin;
      HiLayersBounds := False;
      HiLayersRender(D, A, CR);
      HiLayersBounds := True;
      Q := A.PixelPtr(50, 86)^;
      Check(Q.R < 20000, What + ': the shadow inside a group reaches past the layer');
      HiLayersRender(D, B, CR);
      Check(CompareMem(@A.Data[0], @B.Data[0], Length(A.Data) * SizeOf(TPixel16)),
        What + ': bounds on, the same picture');
      HiBandMinPixels := 1;
      HiParallelInstall(4);
      HiLayersRender(D, B, CR);
      Check(CompareMem(@A.Data[0], @B.Data[0], Length(A.Data) * SizeOf(TPixel16)),
        What + ': bands on four threads, the same picture');
      HiParallelInstall(1);
    finally
      A.Free;
      B.Free;
    end;
  end;

begin
  D := TImgDocument.Create(240, 200, MakePixel(255, 255, 255));
  SavedPar := HiParallel;
  SavedMin := HiBandMinPixels;
  try
    O := TImgObject.Create('Shadowed', 40, 40);
    O.Raster.Clear(MakePixel(255, 0, 0));
    O.Left := 30;
    O.Top := 30;
    D.AddObject(O);
    E := EnsureObjFx(O).AddNew(fxDropShadow);
    E.Size := 6;
    E.Distance := 20;
    E.Angle := 90;
    E.UseGlobal := False;
    E.Opacity := 100;
    E.Mode := bmNormal;
    E := EnsureObjFx(O).AddNew(fxOuterGlow);
    E.Size := 8;
    E.Color := MakePixel(255, 255, 0);
    E.Mode := bmNormal;
    E.Opacity := 80;
    GroupRange(D, 1, 1, 'G');
    O := TImgObject.Create('Plain', 50, 50);
    O.Raster.Clear(MakePixel(0, 128, 0));
    O.Left := 150;
    O.Top := 20;
    D.AddObject(O);
    E := EnsureObjFx(O).AddNew(fxStroke);
    E.Size := 4;
    E.Position := 0;
    E.Color := MakePixel(0, 0, 0);
    HiSetDocumentDepth(D, 16);
    Compare('group');
    O := TImgObject.Create('Base', 60, 50);
    O.Raster.Clear(MakePixel(0, 0, 255));
    O.Left := 140;
    O.Top := 100;
    D.AddObject(O);
    E := EnsureObjFx(O).AddNew(fxStroke);
    E.Size := 5;
    E.Position := 0;
    E.Color := MakePixel(0, 0, 0);
    C := TImgObject.Create('Clip', 240, 200);
    C.Raster.Clear(MakePixel(0, 255, 0));
    C.Clipped := True;
    D.AddObject(C);
    HiSetDocumentDepth(D, 16);
    Compare('clipping base');
  finally
    HiParallel := SavedPar;
    HiBandMinPixels := SavedMin;
    HiLayersBounds := True;
    D.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestJson;
    TestDrawing;
    TestClipping;
    TestHiBands;
    TestFxp;
    TestPsd;
    TestUndoMacro;
    TestCorpus;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestLayerFx: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
