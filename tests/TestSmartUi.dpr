program TestSmartUi;

(*
  FMXPaint - artboard commands and Liquify (smartui workstream).

  - artboards: object.artboard-new (canvas, selection, preset, rect),
    -convert (a group, a layer), -remove (with and without ungroup),
    -set name= / clip=, -get; clip off shows the layers outside the
    rectangle; .fxp keeps clip and name; undo; a recorded macro replays.
  - Liquify meshes: FMXPaint's bytes and Photoshop's layout round trip;
    a mesh in Photoshop's layout (made here byte by byte as a Photoshop-
    made file has it) decodes with its cell; each brush does what it
    says (forward warp, push left, twirl, pucker, bloat, reconstruct,
    freeze / thaw); a live stroke and its text replay give the same
    mesh; filter.liquify on a layer, with undo; the Liquify smart filter
    (object.smart-filter-liquify add=true) renders, and PSD and .fxp keep
    its mesh; the descriptor object array ('ObAr') round trips.
  - optional: FMX_SMARTUI_LIQUIFY_PSD = a Photoshop-made Liquify PSD
    (e.g. ag-psd's test/read-write/smart-filters-2/src.psd): its mesh
    decodes and the render is compared with Photoshop's pixels (printed).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile, ImgJson, ImgMacro, ImgLayers, ImgPsd,
  ImgPsdDesc, ImgArtboard, ImgShapeMaskCmd, ImgLiquify, ImgSmartObj, ImgSmartFx, ImgSmartFx2,
  ImgSmartUiCmd;

var
  NPass, NFail: Integer;
  LastError: string;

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
    MacroRecorder.Add(Id, P);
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

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
  P, Q: TPixel;
begin
  Result := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(999);
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    Result := Max(Result, Max(Max(Abs(P.R - Q.R), Abs(P.G - Q.G)), Max(Abs(P.B - Q.B), Abs(P.A - Q.A))));
  end;
end;

(* the object's pixel at document (X, Y); transparent outside *)
function OPixel(O: TImgObject; X, Y: Integer): TPixel;
begin
  if (X < O.Left) or (Y < O.Top) or (X >= O.Left + O.Raster.Width) or (Y >= O.Top + O.Raster.Height) then
    Result := MakePixel(0, 0, 0, 0)
  else
    Result := O.Raster.PixelPtr(X - O.Left, Y - O.Top)^;
end;

function HasBytes(const B: TBytes; const S: string): Boolean;
var
  I, J: Integer;
  Ok: Boolean;
begin
  for I := 0 to Length(B) - Length(S) do
  begin
    Ok := True;
    for J := 1 to Length(S) do
      if B[I + J - 1] <> Ord(S[J]) then
      begin
        Ok := False;
        Break;
      end;
    if Ok then Exit(True);
  end;
  Result := False;
end;

function TempFile(const N: string): string;
begin
  Result := GetEnvironmentVariable('FMX_TEST_OUT');
  if Result = '' then Result := GetTempDir;
  Result := IncludeTrailingPathDelimiter(Result) + N;
end;

function FxpTrip(D: TImgDocument): TImgDocument;
var
  F: string;
begin
  F := TempFile('smartui_trip.fxp');
  SaveImageFile(D, F);
  Result := LoadImageFile(F);
  DeleteFile(F);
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

function FindName(D: TImgDocument; const N: string): Integer;
var
  I: Integer;
begin
  for I := 0 to D.Count - 1 do
    if D[I].Name = N then Exit(I);
  Result := -1;
end;

(* a white canvas with a red square layer *)
function ArtDoc: TImgDocument;
var
  O: TImgObject;
begin
  Result := TImgDocument.Create(100, 80, MakePixel(255, 255, 255));
  O := TImgObject.Create('Red', 0, 0);
  O.Raster.SetSize(30, 30);
  O.Raster.Clear(MakePixel(250, 20, 20, 255));
  O.Left := 5;
  O.Top := 40;
  Result.AddObject(O);
  Result.ActiveIndex := 1;
end;

(* ====================================================================== *)
(* artboards                                                               *)
(* ====================================================================== *)

procedure TestArtboards;
var
  D, E: TImgDocument;
  U: TUndoStack;
  J: TJsonNode;
  A: TArtboard;
  R: TRaster;
  I, G, N0: Integer;
  M: TMacro;
  Step: TMacroStep;
begin
  WriteLn('-- artboards');
  D := ArtDoc;
  U := TUndoStack.Create(D);
  try
    N0 := D.Count;
    (* from the canvas *)
    Check(Run(D, U, ArtboardNewId, [], []), 'artboard-new (the canvas)');
    G := D.Count - 1;
    A := ObjArtboard(D[G]);
    Check((D.Count = N0 + 1) and D[G].IsGroup and (D[G].Depth = 0) and (A <> nil) and (D[G].Name = 'Artboard 1') and
      (ArtRect(D[G]).Left = 0) and (ArtRect(D[G]).Right = 100) and (ArtRect(D[G]).Bottom = 80) and A.Clip,
      'a new top-level artboard over the canvas, named, clipping');
    U.Undo;
    Check((D.Count = N0) and (FindName(D, 'Artboard 1') < 0), 'undo removes the new artboard');
    (* from the selection *)
    D.Mask.SetSize(D.Width, D.Height);
    D.Mask.Clear;
    for I := 20 to 59 do D.Mask[I, 10] := 255;
    for I := 10 to 29 do D.Mask[20, I] := 255;
    Check(D.HasSelection, 'a selection');
    Check(Run(D, U, ArtboardNewId, ['name', 'background'], ['Sel', 'black']), 'artboard-new from the selection');
    G := FindName(D, 'Sel');
    Check((G >= 0) and (ArtRect(D[G]).Left = 20) and (ArtRect(D[G]).Top = 10) and (ArtRect(D[G]).Right = 60) and
      (ArtRect(D[G]).Bottom = 30) and (ObjArtboard(D[G]).BgType = ArtBgBlack), 'the selection''s bounds, black');
    D.Mask.Clear;
    (* a preset and a rect *)
    Check(Run(D, U, ArtboardNewId, ['from', 'preset', 'name'], ['preset', 'Icon 1024', 'Ico']), 'artboard-new preset');
    G := FindName(D, 'Ico');
    Check((G >= 0) and (RectWidth(ArtRect(D[G])) = 1024) and (RectHeight(ArtRect(D[G])) = 1024), 'the preset''s size');
    Check(not Run(D, U, ArtboardNewId, ['preset'], ['No Such Thing']), 'an unknown preset is refused');
    Check(Run(D, U, ArtboardNewId, ['rect', 'color', 'name'], ['10,20,30,40', '#00ff00', 'R']), 'artboard-new rect');
    G := FindName(D, 'R');
    Check((G >= 0) and (ArtRect(D[G]).Left = 10) and (RectHeight(ArtRect(D[G])) = 40) and
      (ObjArtboard(D[G]).BgType = ArtBgColor) and (ObjArtboard(D[G]).Color.G = 255), 'the rect, colour background');
  finally
    U.Free;
    D.Free;
  end;

  (* convert a layer, clip, name, .fxp, remove *)
  D := ArtDoc;
  U := TUndoStack.Create(D);
  try
    D.ActiveIndex := 1;
    Check(Run(D, U, ArtboardConvertId, [], []), 'artboard-convert on a layer');
    G := D.ActiveIndex;
    Check(D[G].IsGroup and (ObjArtboard(D[G]) <> nil) and (ArtRect(D[G]).Left = 5) and (ArtRect(D[G]).Top = 40) and
      (ArtRect(D[G]).Right = 35) and (D[G - 1].Name = 'Red'), 'the layer is in a new group, an artboard round it');
    Check(not Run(D, U, ArtboardConvertId, ['index'], [IntToStr(G)]), 'converting an artboard again is refused');
    (* shrink it: the red square is cut, then not with clip off *)
    Check(Run(D, U, ArtboardSetId, ['index', 'rect', 'background', 'name'], [IntToStr(G), '5,40,10,10', 'transparent', 'Board']),
      'artboard-set rect, name');
    Check(D[G].Name = 'Board', 'artboard-set name= renames');
    R := Comp8(D);
    Check(Near(Px(R, 7, 42), 250, 20, 20, 2) and Near(Px(R, 25, 55), 255, 255, 255, 0), 'clipped: only inside the rectangle');
    R.Free;
    Check(Run(D, U, ArtboardSetId, ['clip'], ['false']), 'artboard-set clip=false');
    R := Comp8(D);
    Check(Near(Px(R, 25, 55), 250, 20, 20, 2), 'clip off: the layer shows outside the rectangle');
    R.Free;
    J := Query(D, ArtboardGetId, [], []);
    try
      Check(J.GetBool('artboard') and not J.GetBool('clip', True) and (J.GetStr('name') = 'Board'),
        'artboard-get: clip and name ' + J.ToJson);
    finally
      J.Free;
    end;
    E := FxpTrip(D);
    try
      I := FindName(E, 'Board');
      Check((I >= 0) and (ObjArtboard(E[I]) <> nil) and not ObjArtboard(E[I]).Clip and
        (ArtRect(E[I]).Right = 15), '.fxp keeps the artboard, its name and clip off (chunk ARTC)');
    finally
      E.Free;
    end;
    U.Undo;
    Check(ObjArtboard(D[G]).Clip, 'undo: clipping again');
    Check(Run(D, U, ArtboardRemoveId, [], []), 'artboard-remove');
    Check(D[G].IsGroup and (ObjArtboard(D[G]) = nil), 'a plain group stays');
    U.Undo;
    Check(Run(D, U, ArtboardRemoveId, ['ungroup'], ['true']), 'artboard-remove ungroup=true');
    Check((FindName(D, 'Board') < 0) and (FindName(D, 'Red') >= 0) and (D[FindName(D, 'Red')].Depth = 0),
      'ungrouped: the layer is back at the top level');
    Check(not Run(D, U, ArtboardRemoveId, ['index'], ['0']), 'removing what is no artboard is refused');
  finally
    U.Free;
    D.Free;
  end;

  (* a recorded macro replays *)
  D := ArtDoc;
  try
    MacroRecorder.Start('ab');
    Run(D, nil, ArtboardNewId, ['rect', 'name', 'clip'], ['0,0,50,50', 'M1', 'false']);
    Run(D, nil, ArtboardSetId, ['background'], ['black']);
    M := MacroRecorder.Stop;
    try
      Check((M <> nil) and (M.Count = 2), 'the commands are recorded');
      if M <> nil then
      begin
        Step := M[0];
        Check(Pos('clip=false', Step.Encode) > 0, 'the step keeps its parameters: ' + Step.Encode);
        E := ArtDoc;
        try
          PlayMacro(M, E);
          I := FindName(E, 'M1');
          Check((I >= 0) and (ObjArtboard(E[I]) <> nil) and not ObjArtboard(E[I]).Clip and
            (ObjArtboard(E[I]).BgType = ArtBgBlack), 'the macro replays the artboard');
        finally
          E.Free;
        end;
      end;
    finally
      M.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ====================================================================== *)
(* Liquify                                                                 *)
(* ====================================================================== *)

(* a white picture with a black vertical bar at x = BX..BX+3 and a dot *)
function BarPic(W, H, BX: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  Result.Clear(MakePixel(255, 255, 255, 255));
  for Y := 0 to H - 1 do
    for X := BX to BX + 3 do Result[X, Y] := MakePixel(0, 0, 0, 255);
end;

function DotPic(W, H, R: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  Result.Clear(MakePixel(255, 255, 255, 255));
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if Sqr(X + 0.5 - W / 2) + Sqr(Y + 0.5 - H / 2) <= R * R then Result[X, Y] := MakePixel(0, 0, 0, 255);
end;

function Dark(R: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to R.Width * R.Height - 1 do
    if R.Data[I].R < 128 then Inc(Result);
end;

function Through(M: TLiquifyMesh; Src: TRaster): TRaster;
begin
  Result := TRaster.Create(Src.Width, Src.Height);
  LiqRender(M, Src, 0, 0, 1, Result, 0, 0, 1);
end;

function MaxDisp(M: TLiquifyMesh): Single;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to M.GW * M.GH - 1 do Result := Max(Result, Hypot(M.DX[I], M.DY[I]));
end;

procedure TestMeshBytes;
var
  M, M2: TLiquifyMesh;
  B: TBytes;
  Why: string;
  I: Integer;

  function I32(P: Integer): Integer;
  begin
    I32 := Integer(Cardinal(B[P]) or (Cardinal(B[P + 1]) shl 8) or (Cardinal(B[P + 2]) shl 16) or
      (Cardinal(B[P + 3]) shl 24));
  end;

begin
  WriteLn('-- mesh bytes');
  M := TLiquifyMesh.CreateFor(64, 48, 4);
  try
    Check((M.GW = 16) and (M.GH = 12) and (M.Cell = 4) and M.IsIdentity, 'a mesh over 64 x 48: 16 x 12 points, cell 4');
    M.DX[5 * 16 + 7] := 6;
    M.DY[5 * 16 + 7] := -2;
    M.DX[5 * 16 + 8] := 3;
    M.OrgX := 2;
    B := LiqToBytes(M);
    M2 := LiqFromBytes(B);
    Check((M2 <> nil) and M2.Same(M), 'LQM1 bytes round trip (with the LQG1 geometry)');
    M2.Free;
    M.OrgX := 0;
    B := LiqEncodePs(M);
    (* Photoshop's layout, as a Photoshop-made file has it *)
    Check((B[0] = 0) and (B[3] = 4) and (Chr(B[4]) + Chr(B[5]) + Chr(B[6]) + Chr(B[7]) = 'yfqL') and (I32(12) = 2) and
      (I32(16) = 16) and (I32(20) = 12) and (I32(24) = 0) and (I32(28) = 1) and (I32(56) = 64) and (I32(60) = 48),
      'LqMe: version, marker, 2, size, 0, 1, area, 0, 0, image size');
    Check((I32(32) = 28) and (I32(36) = 20) and (I32(40) = 36) and (I32(44) = 24), 'LqMe: the edited area in pixels');
    (* row 0: one empty run of 16 *)
    Check(I32(64) = 16, 'LqMe: an untouched row is one empty run');
    Check(LiqDecodePs(B, M2, Why) and M2.Same(M), 'LqMe round trip (' + Why + ')');
    M2.Free;
    (* the cell comes from the image size *)
    M.Free;
    M := TLiquifyMesh.CreateFor(256, 256, 4);
    for I := 0 to M.GW * M.GH - 1 do M.DX[I] := 4 * 1.25;
    B := LiqEncodePs(M);
    Check(LiqDecodePs(B, M2, Why) and (Abs(M2.Cell - 4) < 1E-6) and (Abs(M2.DX[100] - 5) < 1E-4) and (I32(64) = 0) and
      (I32(68) = 64), 'a 64 x 64 mesh on 256 x 256: cell 4, cell units, rows of one data run');
    M2.Free;
    Check(not LiqDecodePs(nil, M2, Why) and (Why <> ''), 'no mesh: a reason');
  finally
    M.Free;
  end;
end;

procedure TestBrushes;
var
  M, M2: TLiquifyMesh;
  Src, T: TRaster;
  S: TLiqStroke;
  B: TLiqBrush;
  N0, N1, K: Integer;
  Txt: string;
  Pts: array of Single;
  DXv, DYv: Single;
begin
  WriteLn('-- brushes');
  Src := BarPic(64, 64, 20);
  M := TLiquifyMesh.CreateFor(64, 64, 4);
  try
    B := LiqBrush(30, 50, 100, 80);
    LiqStrokeBegin(M, S, ltForward, B, 21, 32);
    LiqStrokeTo(M, S, 31, 32);
    T := Through(M, Src);
    try
      Check((T[30, 32].R < 128) and (T[21, 32].R > 128) and (T[21, 5].R < 128),
        'forward warp: the bar at the brush moves along the drag, away from it it stays');
    finally
      T.Free;
    end;
    (* the same stroke as text *)
    Txt := LiqStrokeText(ltForward, B, [21, 32, 31, 32]);
    M2 := TLiquifyMesh.CreateFor(64, 64, 4);
    try
      LiqReplay(M2, Txt);
      Check(M2.Same(M), 'a stroke and its text replay give the same mesh: ' + Txt);
      LiqReplay(M2, 'reset');
      Check(M2.IsIdentity, 'reset');
    finally
      M2.Free;
    end;
    (* reconstruct *)
    N0 := Round(MaxDisp(M) * 100);
    for K := 1 to 10 do LiqDab(M, ltReconstruct, LiqBrush(60, 50, 100, 80), 26, 32, 0, 0);
    Check(MaxDisp(M) * 100 < N0 / 2, 'reconstruct takes the displacement back');
    M.Reset;
    (* push left: dragging up moves the bar left *)
    LiqStrokeBegin(M, S, ltPushLeft, B, 22, 40);
    LiqStrokeTo(M, S, 22, 30);
    M.DispAt(22, 35, DXv, DYv);
    Check(DXv > 1, 'push left: dragging up shows what is to the right, the content goes left');
    T := Through(M, Src);
    try
      Check((T[13, 35].R < 128) and (T[21, 35].R > 128), 'push left: the bar moved left');
    finally
      T.Free;
    end;
    M.Reset;
    (* freeze: the frozen area keeps still *)
    LiqDab(M, ltFreeze, LiqBrush(24, 0, 100, 0), 21, 32, 0, 0);
    LiqStrokeBegin(M, S, ltForward, B, 21, 32);
    LiqStrokeTo(M, S, 31, 32);
    M.DispAt(21, 32, DXv, DYv);
    Check(Hypot(DXv, DYv) < 0.01, 'freeze: a frozen point does not move');
    LiqDab(M, ltThaw, LiqBrush(24, 0, 100, 0), 21, 32, 0, 0);
    LiqStrokeBegin(M, S, ltForward, B, 21, 32);
    LiqStrokeTo(M, S, 31, 32);
    M.DispAt(21, 32, DXv, DYv);
    Check(Hypot(DXv, DYv) > 1, 'thaw: it moves again');
  finally
    M.Free;
    Src.Free;
  end;
  (* twirl, pucker, bloat on a dot *)
  Src := DotPic(64, 64, 8);
  M := TLiquifyMesh.CreateFor(64, 64, 4);
  try
    N0 := Dark(Src);
    for K := 1 to 8 do LiqDab(M, ltBloat, LiqBrush(40, 50, 100, 80), 32, 32, 0, 0);
    T := Through(M, Src);
    N1 := Dark(T);
    T.Free;
    Check(N1 > N0 * 1.3, Format('bloat grows the dot (%d -> %d)', [N0, N1]));
    M.Reset;
    for K := 1 to 8 do LiqDab(M, ltPucker, LiqBrush(40, 50, 100, 80), 32, 32, 0, 0);
    T := Through(M, Src);
    N1 := Dark(T);
    T.Free;
    Check(N1 < N0 * 0.8, Format('pucker shrinks the dot (%d -> %d)', [N0, N1]));
    M.Reset;
    for K := 1 to 6 do LiqDab(M, ltTwirlCW, LiqBrush(40, 50, 100, 80), 32, 32, 0, 0);
    M.DispAt(32, 22, DXv, DYv);
    (* clockwise on screen: the content above the centre moves right, so it shows what was to its left *)
    Check(DXv < -0.5, 'twirl clockwise: above the centre the picture comes from the left');
    M.Reset;
    for K := 1 to 6 do LiqDab(M, ltTwirlCCW, LiqBrush(40, 50, 100, 80), 32, 32, 0, 0);
    M.DispAt(32, 22, DXv, DYv);
    Check(DXv > 0.5, 'twirl counter-clockwise: the other way');
    (* held in place: repeated points in the text are repeated dabs *)
    M.Reset;
    SetLength(Pts, 8);
    for K := 0 to 3 do
    begin
      Pts[2 * K] := 32;
      Pts[2 * K + 1] := 32;
    end;
    LiqReplay(M, LiqStrokeText(ltBloat, LiqBrush(40, 50, 100, 80), Pts));
    M2 := TLiquifyMesh.CreateFor(64, 64, 4);
    for K := 1 to 4 do LiqDab(M2, ltBloat, LiqBrush(40, 50, 100, 80), 32, 32, 0, 0);
    Check(M2.Same(M), 'four points held in place are four dabs');
    M2.Free;
    try
      LiqReplay(M, 'zap 1 2 3 4 5,5');
      Check(False, 'an unknown tool is refused');
    except
      on E: EConvertError do Check(True, 'an unknown tool is refused (' + E.Message + ')');
    end;
  finally
    M.Free;
    Src.Free;
  end;
end;

function StrokeAcross: string;
begin
  Result := LiqStrokeText(ltForward, LiqBrush(30, 50, 100, 80), [21, 32, 31, 32]);
end;

procedure TestLiquifyCommands;
var
  D, E: TImgDocument;
  U: TUndoStack;
  O: TImgObject;
  S, S2: TSmartObject;
  Before, R: TRaster;
  M, M2: TLiquifyMesh;
  K: Integer;
  J: TJsonNode;
  F: TSmartFilter;
  B: TBytes;
begin
  WriteLn('-- commands');
  D := TImgDocument.Create(64, 64, MakePixel(255, 255, 255));
  U := TUndoStack.Create(D);
  try
    O := TImgObject.Create('Bar', 0, 0);
    R := BarPic(64, 64, 20);
    O.Raster.Assign(R);
    R.Free;
    D.AddObject(O);
    D.ActiveIndex := 1;
    Before := D[1].Raster.Clone;
    Check(Run(D, U, LiquifyLayerId, ['strokes'], [StrokeAcross]), 'filter.liquify on a layer');
    Check((D[1].Raster[30, 32].R < 128) and (D[1].Raster[21, 32].R > 128), 'the layer is liquified');
    U.Undo;
    Check(MaxDiff(D[1].Raster, Before) = 0, 'undo restores the layer');
    Check(not Run(D, U, LiquifyLayerId, ['strokes'], ['zap 1 2 3 4 5,5']), 'bad strokes are refused');
    Before.Free;
    (* the smart filter *)
    S := SmartConvertToSmart(D, 1);
    Check(S <> nil, 'a smart object');
    Before := S.Raster.Clone;
    Check(Run(D, U, LiquifySmartId, ['add', 'strokes'], ['true', StrokeAcross]), 'object.smart-filter-liquify add=true');
    S := TSmartObject(D[1]);
    K := SmartLiquifyIndex(S);
    Check((K = 0) and (S.Filters[0].FilterName = 'PS:Liquify') and (Length(S.Filters[0].Data) > 0),
      'a Liquify smart filter with a mesh');
    Check((OPixel(S, 30, 32).R < 128) and (OPixel(S, 21, 32).R > 128), 'the smart object renders the mesh');
    J := Query(D, LiquifyGetId, [], []);
    try
      Check(J.GetBool('ok') and (J.GetInt('width') = 16) and not J.GetBool('identity') and
        (J.GetNum('maxDisplacement') > 3), 'object.liquify-get ' + J.ToJson);
    finally
      J.Free;
    end;
    M := SmartLiquifyMesh(D, S, 0);
    (* PSD keeps the mesh (Photoshop's layout) *)
    E := PsdTrip(D);
    try
      S2 := nil;
      if E[1] is TSmartObject then S2 := TSmartObject(E[1]);
      Check((S2 <> nil) and (SmartLiquifyIndex(S2) = 0), 'PSD: the Liquify smart filter comes back');
      if S2 <> nil then
      begin
        M2 := SmartLiquifyMesh(E, S2, 0);
        Check((M2 <> nil) and M2.Same(M), 'PSD: the same mesh');
        M2.Free;
        R := S2.RenderRaster(K, K);
        Check((R <> nil) and (MaxDiff(R, S.Raster) <= 1), 'PSD: the same render');
        R.Free;
        B := SmartFilterToPsBytes(S2.Filters[0]);
        Check(HasBytes(B, 'yfqLhseM'), 'PSD: the filter item holds LqMe');
      end;
    finally
      E.Free;
    end;
    E := FxpTrip(D);
    try
      S2 := nil;
      if E[1] is TSmartObject then S2 := TSmartObject(E[1]);
      Check(S2 <> nil, '.fxp: the smart object');
      if S2 <> nil then
      begin
        M2 := SmartLiquifyMesh(E, S2, 0);
        Check((M2 <> nil) and M2.Same(M), '.fxp: the same mesh');
        M2.Free;
      end;
    finally
      E.Free;
    end;
    M.Free;
    (* more strokes on it, then reset *)
    Check(Run(D, U, LiquifySmartId, ['strokes'], [LiqStrokeText(ltBloat, LiqBrush(20, 50, 100, 80), [40, 40])]),
      'more strokes on the mesh');
    Check(Run(D, U, LiquifySmartId, ['reset', 'strokes'], ['true', '']), 'reset the mesh');
    S := TSmartObject(D[1]);
    Check(MaxDiff(S.Raster, Before) = 0, 'a flat mesh draws the picture as it was');
    U.Undo;
    U.Undo;
    U.Undo;
    S := TSmartObject(D[1]);
    Check(Length(S.Filters) = 0, 'undo removes the filter');
    (* the Add list offers Liquify; a filter without a mesh draws nothing *)
    Check(SmartFilterNew('Liquify', F) and (F.FilterName = 'PS:Liquify'), 'Liquify can be added');
    Before.Free;
  finally
    U.Free;
    D.Free;
  end;
end;

procedure TestObAr;
var
  N, MP, H, V, N2, MP2: TPsdDescNode;
  B: TBytes;
  Used: Integer;
begin
  WriteLn('-- descriptor object array');
  N := PsdDescNew('customEnvelopeWarp');
  try
    MP := N.AddObj('meshPoints', 'rationalPoint');
    MP.Typ := 'ObAr';
    H := TPsdDescNode.Create('Hrzn', 'UnFl');
    H.Units := '#Pxl';
    SetLength(H.Doubles, 2);
    H.Doubles[0] := 1;
    H.Doubles[1] := 2;
    MP.Add(H);
    V := TPsdDescNode.Create('Vrtc', 'UnFl');
    V.Units := '#Pxl';
    SetLength(V.Doubles, 2);
    V.Doubles[0] := 3;
    V.Doubles[1] := 4;
    MP.Add(V);
    N.SetInt('after', 7);
    B := PsdDescWrite(N);
    N2 := PsdDescParse(B, 0, Length(B), Used);
    try
      Check(N2 <> nil, 'an ObAr descriptor parses');
      if N2 <> nil then
      begin
        MP2 := N2.Find('meshPoints');
        Check((MP2 <> nil) and (MP2.Typ = 'ObAr') and (MP2.ClassId = 'rationalPoint') and (MP2.Find('Vrtc') <> nil) and
          (MP2.Find('Vrtc').Doubles[1] = 4) and (N2.GetInt('after', 0) = 7), 'ObAr: members and what follows');
      end;
    finally
      N2.Free;
    end;
  finally
    N.Free;
  end;
end;

(* the Photoshop-made reference, when given *)
procedure TestReference;
var
  F: string;
  St: TFileStream;
  D: TImgDocument;
  I, L, T: Integer;
  S: TSmartObject;
  R: TRaster;
  Mean, Pct, Mean0, Pct0: Double;
  M: TLiquifyMesh;
begin
  F := GetEnvironmentVariable('FMX_SMARTUI_LIQUIFY_PSD');
  if (F = '') or not FileExists(F) then
  begin
    WriteLn('-- (no FMX_SMARTUI_LIQUIFY_PSD: the Photoshop reference is skipped)');
    Exit;
  end;
  WriteLn('-- Photoshop reference ', F);
  St := TFileStream.Create(F, fmOpenRead or fmShareDenyWrite);
  try
    D := LoadPsdFromStream(St);
  finally
    St.Free;
  end;
  try
    S := nil;
    for I := 0 to D.Count - 1 do
      if D[I] is TSmartObject then S := TSmartObject(D[I]);
    Check((S <> nil) and (SmartLiquifyIndex(S) >= 0), 'the reference: a smart object with Liquify');
    if S = nil then Exit;
    M := SmartLiquifyMesh(D, S, SmartLiquifyIndex(S));
    Check((M <> nil) and (Abs(M.Cell - 4) < 1E-6) and not M.IsIdentity, Format('its mesh decodes: %d x %d, cell %.2f',
      [M.GW, M.GH, M.Cell]));
    M.Free;
    R := S.RenderRaster(L, T);
    try
      Check((R <> nil) and (L = S.Left) and (T = S.Top) and (R.Width = S.Raster.Width) and (R.Height = S.Raster.Height),
        Format('the render covers what Photoshop''s does (%d,%d %dx%d)', [L, T, R.Width, R.Height]));
      SmartRastersAgree(R, L, T, S.Raster, S.Left, S.Top, Mean, Pct);
      WriteLn(Format('   with the mesh, against Photoshop''s pixels: mean %.2f, %.2f %% of pixels off by more than 8',
        [Mean, Pct]));
    finally
      R.Free;
    end;
    (* the same without the filter, and with the mesh read forward (as before) *)
    S.FiltersEnabled := False;
    R := S.RenderRaster(L, T);
    S.FiltersEnabled := True;
    try
      SmartRastersAgree(R, L, T, S.Raster, S.Left, S.Top, Mean0, Pct0);
      WriteLn(Format('   without the filter: mean %.2f, %.2f %%', [Mean0, Pct0]));
      Check(Mean < Mean0 / 3, 'the mesh brings the render far closer to Photoshop''s');
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  TestArtboards;
  TestMeshBytes;
  TestBrushes;
  TestLiquifyCommands;
  TestObAr;
  TestReference;
  WriteLn(Format('TestSmartUi: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
