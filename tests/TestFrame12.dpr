program TestFrame12;

(*
  FMXPaint - Photoshop frames, artboard presets and artboard guides
  (frame12 workstream).

  Frames (ImgFrame, ImgFrameCmd):
  - object.frame-new makes an empty Pass Through group with a vector mask
    and a stroke; a 2 px stroke on a rectangle frame lies exactly inside,
    on and outside the edge for align inside / center / outside (8 and 16
    bit); an empty frame without a stroke draws nothing;
  - object.frame-place moves a layer into the frame, scaled to fill it and
    centred, and the frame's shape cuts it (rectangle and ellipse);
    fit=fit; file= with a PNG written here; object.frame-convert;
  - object.frame-set / -get, off=true; undo;
  - PSD: the group keeps 'frgb' and 'vstk' (written, read back with the
    same shape, rectangle, stroke and pixels); a frame read and written
    unchanged writes its blocks byte for byte; .fxp keeps frames.
  Artboards (ImgArtboardCmd, ImgPsdGuides, ImgArtboardPresets):
  - presets of the user's own: define, list, use (object.artboard-new and
    object.artboard-preset, which records the preset's name and resizes),
    delete, kept in their file;
  - artboard guides: add, move, delete, query; they move with the
    artboard; PSD (resource 1032 + 'guideIndeces', the document's own
    guides first) and .fxp keep them and the preset's name.

  FMX_TEST_OUT: where the files are written (default: the temp folder).
  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile, ImgJson, ImgMacro, ImgLayers, ImgHiBit, ImgPng,
  ImgPsd, ImgPsdLayers, ImgPsdVector, ImgVecMask, ImgGuides, ImgArtboard, ImgFrame, ImgFrameCmd,
  ImgPsdGuides, ImgArtboardPresets, ImgSmartUiCmd, ImgShapeMaskCmd, ImgArtboardCmd;

var
  NPass, NFail: Integer;
  LastError: string;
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

function Run(D: TImgDocument; U: TUndoStack; const Id: string; const Keys, Vals: array of string): Boolean;
var
  P: TMacroParams;
  I: Integer;
begin
  P := TMacroParams.Create;
  try
    for I := 0 to High(Keys) do P.SetStr(Keys[I], Vals[I]);
    Result := RunCmd(D, U, Id, P);
    if not Result then WriteLn('  ', Id, ': ', LastError);
  finally
    P.Free;
  end;
end;

function Query(D: TImgDocument; const Id: string; const Keys, Vals: array of string): TJsonNode;
var
  P: TMacroParams;
  I: Integer;
begin
  P := TMacroParams.Create;
  try
    for I := 0 to High(Keys) do P.SetStr(Keys[I], Vals[I]);
    try
      Result := JsonTryParse(RunMacroQuery(D, Id, P));
    except
      on E: Exception do
      begin
        WriteLn('  ', Id, ': ', E.Message);
        Result := nil;
      end;
    end;
  finally
    P.Free;
  end;
  if Result = nil then Result := TJsonNode.NewObject;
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

function Near(const P: TPixel; R, G, B, Tol: Integer): Boolean;
begin
  Result := (Abs(P.R - R) <= Tol) and (Abs(P.G - G) <= Tol) and (Abs(P.B - B) <= Tol);
end;

function SameRaster(A, B: TRaster; Tol: Integer): Boolean;
var
  I: Integer;
  P, Q: TPixel;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    if (Abs(P.R - Q.R) > Tol) or (Abs(P.G - Q.G) > Tol) or (Abs(P.B - Q.B) > Tol) or (Abs(P.A - Q.A) > Tol) then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

function FindFrame(D: TImgDocument): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to D.Count - 1 do
    if ObjFrame(D[I]) <> nil then
    begin
      Result := I;
      Exit;
    end;
end;

function FindArtboard(D: TImgDocument; const Name: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to D.Count - 1 do
    if (ObjArtboard(D[I]) <> nil) and (D[I].Name = Name) then
    begin
      Result := I;
      Exit;
    end;
end;

function Reload(D: TImgDocument; const Ext: string): TImgDocument;
var
  FN: string;
begin
  FN := OutDir + 'frame12_rt' + Ext;
  SaveImageFile(D, FN);
  Result := LoadImageFile(FN);
end;

function FileHas(const FN, Key: string): Boolean;
var
  M: TMemoryStream;
  S: AnsiString;
begin
  M := TMemoryStream.Create;
  try
    M.LoadFromFile(FN);
    SetLength(S, M.Size);
    if M.Size > 0 then Move(M.Memory^, S[1], M.Size);
    Result := Pos(AnsiString(Key), S) > 0;
  finally
    M.Free;
  end;
end;

{ ---- frames ---- }

procedure TestStrokeAligns;
var
  D: TImgDocument;
  U: TUndoStack;
  R: TRaster;
  R16: TRaster16;
  G: Integer;
  J: TJsonNode;

  function V16(X, Y: Integer): Integer;
  begin
    Result := R16.PixelPtr(X, Y)^.R;
  end;

begin
  D := TImgDocument.Create(100, 80, MakePixel(255, 255, 255));
  U := TUndoStack.Create(D);
  try
    Check(Run(D, U, FrameNewId, ['kind', 'rect', 'stroke', 'align', 'color'],
      ['rect', '20,20,40,40', '2', 'inside', '#000000']), 'object.frame-new');
    G := FindFrame(D);
    Check((G >= 0) and D[G].IsGroup and (D[G].BlendMode = bmPassThrough) and (FramePath(D[G]) <> nil),
      'a frame is a Pass Through group with a vector mask');
    R := Comp8(D);
    Check(Near(Px(R, 20, 40), 0, 0, 0, 0) and Near(Px(R, 21, 40), 0, 0, 0, 0) and
      Near(Px(R, 22, 40), 255, 255, 255, 0) and Near(Px(R, 19, 40), 255, 255, 255, 0) and
      Near(Px(R, 59, 40), 0, 0, 0, 0) and Near(Px(R, 60, 40), 255, 255, 255, 0) and
      Near(Px(R, 40, 40), 255, 255, 255, 0), 'inside stroke: the 2 pixels inside the edge');
    R.Free;
    Check(Run(D, U, FrameSetId, ['align'], ['outside']), 'object.frame-set align=outside');
    R := Comp8(D);
    Check(Near(Px(R, 18, 40), 0, 0, 0, 0) and Near(Px(R, 19, 40), 0, 0, 0, 0) and
      Near(Px(R, 20, 40), 255, 255, 255, 0) and Near(Px(R, 17, 40), 255, 255, 255, 0) and
      Near(Px(R, 61, 40), 0, 0, 0, 0), 'outside stroke: the 2 pixels outside the edge');
    R.Free;
    Check(Run(D, U, FrameSetId, ['align', 'color'], ['center', '#ff0000']), 'object.frame-set align=center color');
    R := Comp8(D);
    Check(Near(Px(R, 19, 40), 255, 0, 0, 0) and Near(Px(R, 20, 40), 255, 0, 0, 0) and
      Near(Px(R, 18, 40), 255, 255, 255, 0) and Near(Px(R, 21, 40), 255, 255, 255, 0),
      'centre stroke: a pixel each side of the edge');
    R.Free;
    J := Query(D, FrameGetId, ['index'], [IntToStr(G)]);
    try
      Check(J.GetBool('frame') and (J.GetStr('kind') = 'rect') and (J.FindPath('rect.x').AsNumber = 20) and
        (J.FindPath('rect.width').AsNumber = 40) and (J.FindPath('stroke.width').AsNumber = 2) and
        (J.FindPath('stroke.align').Str = 'center') and (J.FindPath('stroke.color').Str = '#FF0000'),
        'object.frame-get: ' + J.ToJson);
    finally
      J.Free;
    end;
    (* 16 bit *)
    HiSetDocumentDepth(D, 16);
    R16 := TRaster16.Create(D.Width, D.Height);
    try
      HiComposite(D, R16);
      Check((V16(19, 40) = 65535) and (R16.PixelPtr(19, 40)^.G = 0) and (R16.PixelPtr(18, 40)^.G = 65535) and
        (R16.PixelPtr(21, 40)^.G = 65535) and (R16.PixelPtr(20, 40)^.G = 0), '16 bit: the centre stroke');
    finally
      R16.Free;
    end;
    HiSetDocumentDepth(D, 8);
    (* no stroke: an empty frame draws nothing *)
    Check(Run(D, U, FrameSetId, ['stroke'], ['0']), 'object.frame-set stroke=0');
    R := Comp8(D);
    Check(Near(Px(R, 19, 40), 255, 255, 255, 0) and Near(Px(R, 20, 40), 255, 255, 255, 0),
      'an empty frame without a stroke draws nothing');
    R.Free;
    U.Undo;
    R := Comp8(D);
    Check(Near(Px(R, 20, 40), 255, 0, 0, 0), 'undo: the stroke is back');
    R.Free;
    U.Undo;
    U.Undo;
    U.Undo;
    Check(FindFrame(D) < 0, 'undo: no frame');
  finally
    U.Free;
    D.Free;
  end;
end;

procedure TestPlace;
var
  D: TImgDocument;
  U: TUndoStack;
  O: TImgObject;
  R: TRaster;
  G, L: Integer;
  J: TJsonNode;
  Png: TImgDocument;
  FN: string;
begin
  D := TImgDocument.Create(100, 100, MakePixel(255, 255, 255));
  U := TUndoStack.Create(D);
  try
    O := TImgObject.Create('Red', 10, 20);
    O.Raster.Clear(MakePixel(255, 0, 0, 255));
    D.AddObject(O);
    Check(Run(D, U, FrameNewId, ['rect', 'name'], ['20,20,40,40', 'Photo frame']), 'frame-new (no stroke)');
    G := FindFrame(D);
    L := 1;
    Check(D[L].Name = 'Red', 'the red layer is index 1');
    Check(Run(D, U, FramePlaceId, ['index', 'layer'], [IntToStr(G), IntToStr(L)]), 'object.frame-place layer=');
    G := FindFrame(D);
    O := D[G - 1];
    Check((O.Name = 'Red') and (O.Depth = D[G].Depth + 1) and (O.Raster.Width = 40) and (O.Raster.Height = 80) and
      (O.Left = 20) and (O.Top = 0), Format('placed: scaled to fill and centred (%dx%d at %d,%d)',
      [O.Raster.Width, O.Raster.Height, O.Left, O.Top]));
    R := Comp8(D);
    Check(Near(Px(R, 40, 40), 255, 0, 0, 0) and Near(Px(R, 40, 10), 255, 255, 255, 0) and
      Near(Px(R, 40, 70), 255, 255, 255, 0), 'the frame cuts its content to its rectangle');
    R.Free;
    Check(Run(D, U, FrameSetId, ['kind'], ['ellipse']), 'frame-set kind=ellipse');
    R := Comp8(D);
    Check(Near(Px(R, 40, 40), 255, 0, 0, 0) and Near(Px(R, 21, 21), 255, 255, 255, 0) and
      Near(Px(R, 58, 58), 255, 255, 255, 0), 'an ellipse frame cuts it to the ellipse');
    R.Free;
    J := Query(D, FrameGetId, [], []);
    try
      Check((J.GetStr('kind') = 'ellipse') and (J.Find('content') <> nil) and (J.Find('content').Count = 1),
        'frame-get from the content: ' + J.ToJson);
    finally
      J.Free;
    end;
    (* a second frame made while the content is active: beside the first, not in it *)
    D.ActiveIndex := FindFrame(D) - 1;
    Check(Run(D, U, FrameNewId, ['rect'], ['70,70,20,20']), 'a second frame');
    G := FindFrame(D);
    L := D.ActiveIndex;
    Check((L > G) and (D[L].Depth = D[G].Depth) and (ObjFrame(D[L]) <> nil), 'frames do not nest');
    U.Undo;
    (* a PNG file into the frame, fitted inside *)
    FN := OutDir + 'frame12_place.png';
    Png := TImgDocument.Create(30, 10, MakePixel(0, 0, 255));
    try
      SaveImageFile(Png, FN);
    finally
      Png.Free;
    end;
    Check(Run(D, U, FramePlaceId, ['file', 'fit'], [FN, 'fit']), 'object.frame-place file= fit=fit');
    G := FindFrame(D);
    O := D[G - 1];
    Check((G = 1) or (D[G - 2].Depth <= D[G].Depth), 'the old content is replaced');
    Check((O.Raster.Width = 40) and (O.Raster.Height = 13) and (O.Left = 20), Format('fitted: %dx%d at %d,%d',
      [O.Raster.Width, O.Raster.Height, O.Left, O.Top]));
    R := Comp8(D);
    Check(Near(Px(R, 40, 40), 0, 0, 255, 0) and Near(Px(R, 40, 30), 255, 255, 255, 0), 'the file''s picture shows');
    R.Free;
    U.Undo;
    G := FindFrame(D);
    Check(D[G - 1].Name = 'Red', 'undo: the red layer again');
    (* convert *)
    Check(Run(D, U, FrameSetId, ['off'], ['true']), 'frame-set off=true');
    Check(FindFrame(D) < 0, 'a plain group again');
  finally
    U.Free;
    D.Free;
  end;
  D := TImgDocument.Create(60, 60, MakePixel(255, 255, 255));
  try
    O := TImgObject.Create('Blue', 20, 10);
    O.Raster.Clear(MakePixel(0, 0, 255, 255));
    O.Left := 5;
    O.Top := 7;
    D.AddObject(O);
    Check(Run(D, nil, FrameConvertId, ['index'], ['1']), 'object.frame-convert');
    G := FindFrame(D);
    Check((G = 2) and (D[1].Depth = 1) and (FrameRectOf(D[G]).Left = 5) and (FrameRectOf(D[G]).Right = 25),
      'the layer is in a frame around it');
  finally
    D.Free;
  end;
end;

procedure TestFramePsd;
var
  D, D2, D3: TImgDocument;
  R, R2: TRaster;
  G, G2: Integer;
  F, F2: TFrame;
  V: TVecShape;
  FN: string;
  O: TImgObject;
begin
  D := TImgDocument.Create(120, 90, MakePixel(255, 255, 255));
  try
    O := TImgObject.Create('Green', 50, 50);
    O.Raster.Clear(MakePixel(0, 160, 0, 255));
    O.Left := 30;
    O.Top := 20;
    D.AddObject(O);
    Check(Run(D, nil, FrameNewId, ['kind', 'rect', 'stroke', 'align', 'color'],
      ['ellipse', '25,15,61,47', '3', 'outside', '#2040c0']), 'frame-new ellipse');
    G := FindFrame(D);
    Check(Run(D, nil, FramePlaceId, ['index', 'layer'], [IntToStr(G), '1']), 'frame-place');
    R := Comp8(D);
    FN := OutDir + 'frame12_rt.psd';
    D2 := Reload(D, '.psd');
    try
      Check(FileHas(FN, 'frgb') and FileHas(FN, 'vstk') and FileHas(FN, 'vsms'), 'the PSD has frgb, vstk, vsms');
      G2 := FindFrame(D2);
      Check(G2 >= 0, 'PSD: the frame is read back');
      if G2 < 0 then Exit;
      F := ObjFrame(D2[G2]);
      V := FramePath(D2[G2]);
      Check((F.Shape = FrameEllipse) and (F.GroupType = 3) and (FrameRectOf(D2[G2]).Left = 25) and
        (FrameRectOf(D2[G2]).Bottom = 62), 'PSD: shape and rectangle');
      Check((V <> nil) and VecHasStroke(V) and (Abs(V.Stroke.Width - 3) < 1e-6) and (V.Stroke.Align = 2) and
        Near(F.Color, $20, $40, $C0, 0), 'PSD: the stroke');
      Check(D2[G2].BlendMode = bmPassThrough, 'PSD: Pass Through');
      Check((G2 > 0) and (D2[G2 - 1].Name = 'Green') and (D2[G2 - 1].Depth = D2[G2].Depth + 1), 'PSD: the content');
      R2 := Comp8(D2);
      Check(SameRaster(R, R2, 1), 'PSD: the same pixels');
      R2.Free;
      (* read and written again unchanged: the same blocks *)
      F := ObjFrame(D2[G2]);
      D3 := Reload(D2, '.psd');
      try
        G := FindFrame(D3);
        F2 := ObjFrame(D3[G]);
        Check((Length(F.Frgb) > 0) and (Length(F.Frgb) = Length(F2.Frgb)) and
          CompareMem(@F.Frgb[0], @F2.Frgb[0], Length(F.Frgb)) and (Length(F.Vstk) = Length(F2.Vstk)) and
          (Length(F2.Vstk) > 0) and CompareMem(@F.Vstk[0], @F2.Vstk[0], Length(F.Vstk)),
          'PSD: an unchanged frame writes its blocks byte for byte');
        Check(FrameSig(D3[G]) = F2.ReadSig, 'PSD: unchanged signature');
      finally
        D3.Free;
      end;
      (* changed after reading: new blocks *)
      Check(Run(D2, nil, FrameSetId, ['index', 'stroke', 'color'], [IntToStr(G2), '5', '#ff8000']), 'frame-set after reading');
      D3 := Reload(D2, '.psd');
      try
        G := FindFrame(D3);
        V := FramePath(D3[G]);
        Check((V <> nil) and (Abs(V.Stroke.Width - 5) < 1e-6) and Near(ObjFrame(D3[G]).Color, 255, 128, 0, 0) and
          (V.Stroke.Align = 2), 'PSD: a changed stroke is written');
      finally
        D3.Free;
      end;
    finally
      D2.Free;
      R.Free;
    end;
    (* .fxp *)
    R := Comp8(D);
    D2 := Reload(D, '.fxp');
    try
      G2 := FindFrame(D2);
      Check((G2 >= 0) and (ObjFrame(D2[G2]).Shape = FrameEllipse) and (FrameRectOf(D2[G2]).Right = 86),
        '.fxp: the frame');
      R2 := Comp8(D2);
      Check(SameRaster(R, R2, 0), '.fxp: the same pixels');
      R2.Free;
    finally
      D2.Free;
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

{ ---- artboards ---- }

procedure TestArtboards;
var
  D, D2: TImgDocument;
  U: TUndoStack;
  J, L: TJsonNode;
  A, I, K, N: Integer;
  B: TArtboard;
  PF: string;
  Found: Boolean;
begin
  PF := OutDir + 'frame12_presets.txt';
  DeleteFile(PF);
  ArtboardPresetsLoad(PF);
  D := TImgDocument.Create(800, 600, MakePixel(255, 255, 255));
  U := TUndoStack.Create(D);
  try
    Check(Run(D, U, ArtPresetDefineId, ['name', 'width', 'height'], ['My Board', '300', '200']),
      'object.artboard-preset-define');
    Check(FileExists(PF) and (UserPresetFind('My Board') = 0), 'the preset is kept in its file');
    J := Query(D, ArtPresetsGetId, [], []);
    try
      L := J.Find('presets');
      Found := False;
      if L <> nil then
        for I := 0 to L.Count - 1 do
          if (L[I].GetStr('name') = 'My Board') and (L[I].GetInt('width') = 300) and not L[I].GetBool('builtin') then
            Found := True;
      Check(Found and (L.Count = ArtboardPresetCount), 'object.artboard-presets lists it');
    finally
      J.Free;
    end;
    Check(not Run(D, U, ArtPresetDefineId, ['name', 'width', 'height'], ['Web 1280', '10', '10']),
      'a built-in preset cannot be redefined');
    Check(Run(D, U, ArtboardNewId, ['name', 'from', 'preset'], ['A1', 'preset', 'My Board']),
      'artboard-new from the user''s preset');
    A := FindArtboard(D, 'A1');
    B := ObjArtboard(D[A]);
    Check((RectWidth(ArtRect(D[A])) = 300) and (B.PresetName = 'My Board'), 'its size and preset name');
    Check(Run(D, U, ArtboardPresetId, ['index', 'preset'], [IntToStr(A), 'Web 1280']), 'object.artboard-preset');
    B := ObjArtboard(D[A]);
    Check((B.PresetName = 'Web 1280') and (RectWidth(ArtRect(D[A])) = 1280) and (RectHeight(ArtRect(D[A])) = 800),
      'the preset''s name and size');
    Check(Run(D, U, ArtboardSetId, ['index', 'rect'], [IntToStr(A), '100,50,400,300']), 'artboard-set rect');
    (* guides *)
    Check(Run(D, U, ArtGuideAddId, ['index', 'orientation', 'position'], [IntToStr(A), 'vertical', '50']),
      'object.artboard-guide-add vertical');
    Check(Run(D, U, ArtGuideAddId, ['index', 'orientation', 'position'], [IntToStr(A), 'horizontal', '30.5']),
      'object.artboard-guide-add horizontal');
    Check(Run(D, U, ArtGuideAddId, ['index', 'orientation', 'position'], [IntToStr(A), 'horizontal', '99']),
      'a third guide');
    Check(Run(D, U, ArtGuideMoveId, ['index', 'guide', 'position'], [IntToStr(A), '2', '120']),
      'object.artboard-guide-move');
    Check(Run(D, U, ArtGuideDeleteId, ['index', 'guide'], [IntToStr(A), '2']), 'object.artboard-guide-delete');
    J := Query(D, ArtGuidesGetId, ['index'], [IntToStr(A)]);
    try
      L := J.Find('guides');
      Check((J.GetStr('preset') = 'Web 1280') and (L <> nil) and (L.Count = 2) and
        (L[0].GetStr('orientation') = 'vertical') and (L[0].GetNum('position') = 50) and
        (L[0].GetNum('document') = 150) and (L[1].GetNum('document') = 80.5),
        'object.artboard-guides: ' + J.ToJson);
    finally
      J.Free;
    end;
    U.Undo;
    Check(Length(ObjArtboard(D[A]).Guides) = 3, 'undo: the guide is back');
    U.Redo;
    Check(Length(ObjArtboard(D[A]).Guides) = 2, 'redo');
    (* the document's own guide; a second artboard with a guide *)
    DocGuides(D).Add(goHorizontal, 10);
    Check(Run(D, U, ArtboardNewId, ['name', 'rect'], ['A2', '500,50,200,200']), 'a second artboard');
    K := FindArtboard(D, 'A2');
    Check(Run(D, U, ArtGuideAddId, ['index', 'orientation', 'position'], [IntToStr(K), 'vertical', '7']),
      'its guide');
    (* PSD *)
    D2 := Reload(D, '.psd');
    try
      Check((DocGuides(D2, False) <> nil) and (DocGuides(D2, False).Count = 1) and
        (DocGuides(D2, False)[0].Position = 10), 'PSD: the document''s guide stays the document''s');
      I := FindArtboard(D2, 'A1');
      N := FindArtboard(D2, 'A2');
      Check((I >= 0) and (N >= 0), 'PSD: the artboards');
      if (I >= 0) and (N >= 0) then
      begin
        B := ObjArtboard(D2[I]);
        Check((B.PresetName = 'Web 1280') and (Length(B.Guides) = 2) and B.Guides[0].Vertical and
          (B.Guides[0].Pos = 50) and not B.Guides[1].Vertical and (B.Guides[1].Pos = 30.5),
          'PSD: A1''s preset and guides');
        Check((Length(B.GuideIdx) = 2) and (B.GuideIdx[0] = 1) and (B.GuideIdx[1] = 2),
          'PSD: A1''s guideIndeces after the document''s guide');
        B := ObjArtboard(D2[N]);
        Check((Length(B.Guides) = 1) and (B.Guides[0].Pos = 7) and (B.PresetName = '') and
          (Length(B.GuideIdx) = 1) and (B.GuideIdx[0] = 3), 'PSD: A2''s guide');
      end;
    finally
      D2.Free;
    end;
    (* .fxp *)
    D2 := Reload(D, '.fxp');
    try
      I := FindArtboard(D2, 'A1');
      B := nil;
      if I >= 0 then B := ObjArtboard(D2[I]);
      Check((B <> nil) and (B.PresetName = 'Web 1280') and (Length(B.Guides) = 2) and (B.Guides[1].Pos = 30.5),
        '.fxp: preset and guides');
    finally
      D2.Free;
    end;
    Check(Run(D, U, ArtGuideDeleteId, ['index', 'all'], [IntToStr(A), 'true']), 'guide-delete all=true');
    Check(Length(ObjArtboard(D[A]).Guides) = 0, 'no guides');
    Check(Run(D, U, ArtPresetDeleteId, ['name'], ['My Board']), 'object.artboard-preset-delete');
    Check(UserPresetFind('My Board') < 0, 'deleted');
    ArtboardPresetsLoad(PF);
    Check(UserPresetCount = 0, 'the file has no preset');
  finally
    U.Free;
    D.Free;
  end;
  ArtboardPresetsLoad('');
end;

begin
  NPass := 0;
  NFail := 0;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := GetTempDir;
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  try
    TestStrokeAligns;
    TestPlace;
    TestFramePsd;
    TestArtboards;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestFrame12: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
