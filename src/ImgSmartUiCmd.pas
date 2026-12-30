unit ImgSmartUiCmd;

(*
  FMXPaint - the macro commands of the smartui workstream: artboards and
  Liquify. No engine unit uses this one (so ImgMacro is set up before they
  register); undo through the host, like every macro command.

  Artboards (ImgArtboard; object.artboard-set / -get are in
  ImgShapeMaskCmd and take name= and clip= too):
    object.artboard-new [name=] [from=selection|canvas|preset|rect]
                        [preset=<name>] [rect=x,y,w,h]
                        [background=white|black|transparent|color]
                        [color=#rrggbb] [clip=true]
        a new empty artboard at the top of the document. from: the
        selection's bounds (the default when there is a selection), the
        canvas (the default otherwise), a preset (ArtboardPresetCount ..,
        placed at the canvas's top left) or rect.
    object.artboard-convert [index=]
        the group (or, for another object, a new group holding it) becomes
        an artboard around its contents.
    object.artboard-remove [index=] [ungroup=false]
        the artboard becomes a plain group (ungroup=true: its layers leave
        the group too).

  Liquify (ImgLiquify; strokes as ImgLiquify.LiqReplay reads them):
    filter.liquify [index=] strokes=...
        a pixel layer through a mesh over the canvas made by the strokes.
    object.smart-filter-liquify [index=] [add=false] [reset=false] strokes=...
        the active smart object's Liquify filter index (add=true: a new
        Liquify filter at the end) gets the strokes on its mesh.
  Query:
    object.liquify-get [index=]
        {"ok":true,"filter":i,"width":GW,"height":GH,"cell":c,
         "identity":bool,"maxDisplacement":px} for the active smart
        object's Liquify filter index.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgMacro, ImgJson, ImgArtboard, ImgLayers, ImgLiquify,
  ImgSmartObj, ImgSmartFx,
  ImgArtboardPresets; (* frame12: the user's own presets after the built-in ones *)

const
  ArtboardNewId = 'object.artboard-new';
  ArtboardConvertId = 'object.artboard-convert';
  ArtboardRemoveId = 'object.artboard-remove';
  LiquifyLayerId = 'filter.liquify';
  LiquifySmartId = 'object.smart-filter-liquify';
  LiquifyGetId = 'object.liquify-get';

(* the artboard size presets (Photoshop's kinds of sizes, in pixels) *)
function ArtboardPresetCount: Integer;
function ArtboardPresetName(I: Integer): string;
function ArtboardPresetSize(I: Integer; out W, H: Integer): Boolean;
function ArtboardPresetFind(const Name: string): Integer;

(* the Liquify filter index K of S as a mesh over the canvas (a new, flat
   one when it has none yet); nil when K is no Liquify filter *)
function SmartLiquifyMesh(Doc: TImgDocument; S: TSmartObject; K: Integer): TLiquifyMesh;
(* the index of the first Liquify filter of S, -1 when none *)
function SmartLiquifyIndex(S: TSmartObject): Integer;

implementation

type
  TPreset = record
    Name: string;
    W, H: Integer;
  end;

const
  Presets: array[0..11] of TPreset = (
    (Name: 'iPhone 14 / 15'; W: 390; H: 844),
    (Name: 'iPhone 14 Pro Max'; W: 430; H: 932),
    (Name: 'Android 1080p'; W: 360; H: 800),
    (Name: 'iPad Pro 11"'; W: 834; H: 1194),
    (Name: 'iPad Pro 12.9"'; W: 1024; H: 1366),
    (Name: 'Web 1280'; W: 1280; H: 800),
    (Name: 'Web 1366'; W: 1366; H: 768),
    (Name: 'Web 1920'; W: 1920; H: 1080),
    (Name: 'Apple Watch 45mm'; W: 198; H: 242),
    (Name: 'Icon 1024'; W: 1024; H: 1024),
    (Name: 'A4 (72 ppi)'; W: 595; H: 842),
    (Name: 'Letter (72 ppi)'; W: 612; H: 792));

function ArtboardPresetCount: Integer;
begin
  Result := Length(Presets) + UserPresetCount; (* frame12 *)
end;

function ArtboardPresetName(I: Integer): string;
var
  W, H: Integer; (* frame12 *)
begin
  if (I >= 0) and (I < Length(Presets)) then
    Result := Format('%s (%d x %d)', [Presets[I].Name, Presets[I].W, Presets[I].H])
  else if UserPresetSize(I - Length(Presets), W, H) then (* frame12 *)
    Result := Format('%s (%d x %d)', [UserPresetName(I - Length(Presets)), W, H])
  else
    Result := '';
end;

function ArtboardPresetSize(I: Integer; out W, H: Integer): Boolean;
begin
  Result := (I >= 0) and (I < Length(Presets));
  W := 0;
  H := 0;
  if not Result then
  begin
    Result := UserPresetSize(I - Length(Presets), W, H); (* frame12 *)
    Exit;
  end;
  W := Presets[I].W;
  H := Presets[I].H;
end;

function ArtboardPresetFind(const Name: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Presets) do
    if SameText(Trim(Name), Presets[I].Name) or SameText(Trim(Name), ArtboardPresetName(I)) then Exit(I);
  (* ---- frame12 ---- *)
  for I := Length(Presets) to ArtboardPresetCount - 1 do
    if SameText(Trim(Name), UserPresetName(I - Length(Presets))) or SameText(Trim(Name), ArtboardPresetName(I)) then
      Exit(I);
  (* ---- end frame12 ---- *)
  Result := -1;
end;

function TargetIndex(Doc: TImgDocument; P: TMacroParams): Integer;
begin
  if Doc.Count = 0 then raise EMacroError.Create('There is no object');
  Result := P.Int('index', Doc.ActiveIndex);
  if (Result < 0) or (Result >= Doc.Count) then raise EMacroError.Create('No object ' + IntToStr(Result));
end;

(* the area of a group's children (the canvas when they have none) *)
function ContentRect(Doc: TImgDocument; G: Integer): TIntRect;
var
  I: Integer;
begin
  Result := IntRect(0, 0, 0, 0);
  I := G - 1;
  while (I >= 0) and (Doc[I].Depth > Doc[G].Depth) do
  begin
    if not Doc[I].IsGroup and not Doc[I].IsAdjustment then
      Result := UnionIntRect(Result, Doc[I].DocRect);
    Dec(I);
  end;
  Result := IntersectIntRect(Result, IntRect(0, 0, Doc.Width, Doc.Height));
  if RectIsEmpty(Result) then Result := IntRect(0, 0, Doc.Width, Doc.Height);
end;

function NextArtboardName(Doc: TImgDocument): string;
var
  N, I: Integer;
  Used: Boolean;
begin
  N := 1;
  repeat
    Result := 'Artboard ' + IntToStr(N);
    Used := False;
    for I := 0 to Doc.Count - 1 do
      if SameText(Doc[I].Name, Result) then Used := True;
    Inc(N);
  until not Used;
end;

procedure ApplyBackground(A: TArtboard; P: TMacroParams);
var
  T: Integer;
begin
  T := 0;
  if P.Has('background') then
  begin
    T := ArtBgFromName(P.Str('background'));
    if T = 0 then raise EMacroError.Create('background: white, black, transparent or color');
  end;
  if P.Has('color') then
  begin
    A.Color := P.Color('color');
    A.Color.A := 255;
    if T = 0 then T := ArtBgColor;
  end;
  if T <> 0 then A.BgType := T;
  if P.Has('clip') then A.Clip := P.Bool('clip', True);
end;

procedure ExecArtboardNew(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  G: TImgGroup;
  A: TArtboard;
  R: TIntRect;
  From, Nm: string;
  K, W, H: Integer;
begin
  From := LowerCase(P.Str('from', ''));
  if From = '' then
  begin
    if P.Has('rect') then From := 'rect'
    else if P.Has('preset') then From := 'preset'
    else if Doc.HasSelection then From := 'selection'
    else From := 'canvas';
  end;
  if From = 'selection' then
  begin
    if not Doc.HasSelection then raise EMacroError.Create('There is no selection');
    R := IntersectIntRect(Doc.Mask.Bounds, IntRect(0, 0, Doc.Width, Doc.Height));
  end
  else if From = 'preset' then
  begin
    K := ArtboardPresetFind(P.Str('preset', ''));
    if not ArtboardPresetSize(K, W, H) then raise EMacroError.Create('preset: no preset "' + P.Str('preset') + '"');
    R := IntRect(0, 0, W, H);
  end
  else if From = 'rect' then
    R := P.Rect('rect')
  else if From = 'canvas' then
    R := IntRect(0, 0, Doc.Width, Doc.Height)
  else
    raise EMacroError.Create('from: selection, canvas, preset or rect');
  if RectIsEmpty(R) then raise EMacroError.Create('the artboard needs a width and a height');
  Nm := Trim(P.Str('name', ''));
  if Nm = '' then Nm := NextArtboardName(Doc);
  (* artboards are top-level groups: at the top of the document *)
  G := TImgGroup.CreateGroup(Nm);
  G.Depth := 0;
  Doc.InsertObjectAt(Doc.Count, G);
  Doc.ActiveIndex := Doc.Count - 1;
  Doc.NormalizeDepths;
  A := TArtboard.Create;
  SetObjArtboard(G, A);
  SetArtRect(G, R);
  ApplyBackground(A, P);
  (* ---- frame12 ---- the preset it was made from *)
  if From = 'preset' then
  begin
    Nm := ArtboardPresetName(ArtboardPresetFind(P.Str('preset', '')));
    if Pos(' (', Nm) > 0 then A.PresetName := Copy(Nm, 1, Pos(' (', Nm) - 1) else A.PresetName := Nm;
  end;
  (* ---- end frame12 ---- *)
  Doc.Changed;
end;

procedure ExecArtboardConvert(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
  O: TImgObject;
  A: TArtboard;
begin
  I := TargetIndex(Doc, P);
  O := Doc[I];
  if O.Locked then raise EMacroError.Create('"' + O.Name + '" is locked');
  if not O.IsGroup then
  begin
    (* a layer: into a new group first *)
    Doc.ActiveIndex := I;
    if not GroupActive(Doc, NextArtboardName(Doc)) then
      raise EMacroError.Create('"' + O.Name + '" cannot be put into a group');
    I := Doc.ActiveIndex;
    if (I < 0) or not Doc[I].IsGroup then raise EMacroError.Create('the new group was not made');
    O := Doc[I];
  end;
  if ObjArtboard(O) <> nil then raise EMacroError.Create('"' + O.Name + '" is an artboard already');
  A := TArtboard.Create;
  SetObjArtboard(O, A);
  SetArtRect(O, ContentRect(Doc, I));
  ApplyBackground(A, P);
  Doc.Changed;
end;

procedure ExecArtboardRemove(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
  O: TImgObject;
begin
  I := TargetIndex(Doc, P);
  O := Doc[I];
  if ObjArtboard(O) = nil then raise EMacroError.Create('"' + O.Name + '" is not an artboard');
  if O.Locked then raise EMacroError.Create('"' + O.Name + '" is locked');
  SetObjArtboard(O, nil);
  if P.Bool('ungroup', False) then UngroupAt(Doc, I);
  Doc.Changed;
end;

{ ---- Liquify ---- }

function SmartLiquifyIndex(S: TSmartObject): Integer;
var
  I, Fx: Integer;
begin
  for I := 0 to High(S.Filters) do
  begin
    Fx := SmartFxFindId(S.Filters[I].FilterName);
    if (Fx >= 0) and (SmartFxKind(Fx) = sfLiquify) then Exit(I);
  end;
  Result := -1;
end;

function IsLiquifyAt(S: TSmartObject; K: Integer): Boolean;
var
  Fx: Integer;
begin
  Result := False;
  if (K < 0) or (K > High(S.Filters)) then Exit;
  Fx := SmartFxFindId(S.Filters[K].FilterName);
  Result := (Fx >= 0) and (SmartFxKind(Fx) = sfLiquify);
end;

function SmartLiquifyMesh(Doc: TImgDocument; S: TSmartObject; K: Integer): TLiquifyMesh;
var
  I: Integer;
  C: Single;
begin
  Result := nil;
  if not IsLiquifyAt(S, K) then Exit;
  Result := LiqFromBytes(S.Filters[K].Data);
  if Result = nil then
    Result := TLiquifyMesh.CreateFor(Doc.Width, Doc.Height, 4)
  else if Result.Cell <= 0 then
  begin
    (* a mesh that fits the picture (an older layout): over the canvas *)
    C := Doc.Width / Result.GW;
    Result.Cell := C;
    for I := 0 to Result.GW * Result.GH - 1 do
    begin
      Result.DX[I] := Result.DX[I] * C;
      Result.DY[I] := Result.DY[I] * C;
    end;
  end;
end;

procedure Replay(M: TLiquifyMesh; const Strokes: string);
begin
  try
    LiqReplay(M, Strokes);
  except
    on E: EConvertError do raise EMacroError.Create(E.Message);
  end;
end;

procedure ExecLiquifyLayer(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I, L, T: Integer;
  O: TImgObject;
  M: TLiquifyMesh;
  R: TRaster;
begin
  I := TargetIndex(Doc, P);
  O := Doc[I];
  if O.IsGroup or O.IsAdjustment then raise EMacroError.Create('"' + O.Name + '" has no pixels to liquify');
  if O is TSmartObject then
    raise EMacroError.Create('"' + O.Name + '" is a smart object: use its Liquify smart filter');
  if O.Locked then raise EMacroError.Create('"' + O.Name + '" is locked');
  M := TLiquifyMesh.CreateFor(Doc.Width, Doc.Height, 4);
  try
    Replay(M, P.Str('strokes', ''));
    if M.IsIdentity then Exit;
    R := O.Raster.Clone;
    L := O.Left;
    T := O.Top;
    try
      LiqApply(M, R, L, T);
      O.Raster.Assign(R);
      O.Left := L;
      O.Top := T;
    finally
      R.Free;
    end;
  finally
    M.Free;
  end;
  if Doc.IsHiBit then Doc.SyncHi;
  Doc.Changed;
end;

procedure ExecLiquifySmart(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
  K: Integer;
  F: TSmartFilter;
  M: TLiquifyMesh;
begin
  if (Doc.ActiveIndex < 0) or (Doc.ActiveIndex >= Doc.Count) or not (Doc[Doc.ActiveIndex] is TSmartObject) then
    raise EMacroError.Create('the active object is not a smart object');
  S := TSmartObject(Doc[Doc.ActiveIndex]);
  if P.Bool('add', False) then
  begin
    if not SmartFilterNew('Liquify', F) then raise EMacroError.Create('no Liquify filter');
    K := Length(S.Filters);
    SetLength(S.Filters, K + 1);
    S.Filters[K] := F;
  end
  else
  begin
    K := P.Int('index', SmartLiquifyIndex(S));
    if not IsLiquifyAt(S, K) then raise EMacroError.Create('the smart object has no Liquify filter there');
  end;
  M := SmartLiquifyMesh(Doc, S, K);
  try
    if P.Bool('reset', False) then M.Reset;
    Replay(M, P.Str('strokes', ''));
    S.Filters[K].Data := LiqToBytes(M);
  finally
    M.Free;
  end;
  if not S.Render then
    raise EMacroError.Create('this smart object cannot be redrawn here (' + S.NoRenderWhy + ')');
  if Doc.IsHiBit then Doc.SyncHi;
  Doc.Changed;
end;

function QueryLiquifyGet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  N: TJsonNode;
  S: TSmartObject;
  K, I: Integer;
  M: TLiquifyMesh;
  Mx: Double;
begin
  N := TJsonNode.NewObject;
  try
    if (Doc.ActiveIndex < 0) or (Doc.ActiveIndex >= Doc.Count) or not (Doc[Doc.ActiveIndex] is TSmartObject) then
      raise EMacroError.Create('the active object is not a smart object');
    S := TSmartObject(Doc[Doc.ActiveIndex]);
    K := P.Int('index', SmartLiquifyIndex(S));
    M := SmartLiquifyMesh(Doc, S, K);
    if M = nil then raise EMacroError.Create('the smart object has no Liquify filter there');
    try
      N.AddBool('ok', True);
      N.AddInt('filter', K);
      N.AddInt('width', M.GW);
      N.AddInt('height', M.GH);
      N.AddNum('cell', M.Cell);
      N.AddBool('identity', M.IsIdentity);
      Mx := 0;
      for I := 0 to M.GW * M.GH - 1 do Mx := Max(Mx, Hypot(M.DX[I], M.DY[I]));
      N.AddNum('maxDisplacement', Mx);
    finally
      M.Free;
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

procedure RegisterCommands;
var
  C: TMacroCommand;
  Pre: string;
  I: Integer;
begin
  Pre := '';
  for I := 0 to High(Presets) do (* frame12: the built-in ones *)
  begin
    if Pre <> '' then Pre := Pre + '|';
    Pre := Pre + Presets[I].Name;
  end;
  C := RegisterMacroCommand(ArtboardNewId, 'New Artboard', 'Object/Artboard',
    [MPOptional(MPStr('name', 'Name', '')),
     MPOptional(MPStr('from', 'From', 'canvas', 'selection|canvas|preset|rect')),
     MPOptional(MPStr('preset', 'Preset', Presets[0].Name)), (* frame12: the user's own presets too *)
     MPOptional(MPRect('rect', 'Rectangle (x,y,width,height)')),
     MPOptional(MPStr('background', 'Background', 'white', 'white|black|transparent|color')),
     MPOptional(MPColor('color', 'Background colour', MakePixel(255, 255, 255, 255))),
     MPOptional(MPBool('clip', 'Clip the layers to the artboard', True))],
    ExecArtboardNew);
  C.Help := 'Makes a new empty artboard at the top of the document: from the selection''s bounds ' +
    '(the default when there is one), the canvas, a size preset (at the top left) or rect.' +
    ' Presets: ' + StringReplace(Pre, '|', ', ', [rfReplaceAll]) + ' and the user''s own (object.artboard-presets).'; (* frame12 *)
  C := RegisterMacroCommand(ArtboardConvertId, 'Convert to Artboard', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPOptional(MPStr('background', 'Background', 'white', 'white|black|transparent|color')),
     MPOptional(MPColor('color', 'Background colour', MakePixel(255, 255, 255, 255)))],
    ExecArtboardConvert);
  C.Help := 'Makes a group an artboard around its contents (another object is put into a new group first).';
  C := RegisterMacroCommand(ArtboardRemoveId, 'Remove Artboard', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPOptional(MPBool('ungroup', 'Ungroup its layers too', False))],
    ExecArtboardRemove);
  C.Help := 'Turns an artboard back into a plain group (ungroup=true: its layers leave the group).';
  C := RegisterMacroCommand(LiquifyLayerId, 'Liquify', 'Filter',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPStr('strokes', 'Strokes', '')],
    ExecLiquifyLayer);
  C.Help := 'Liquify on a pixel layer. strokes: "<tool> <size> <density> <pressure> <rate> x,y x,y ...;..." ' +
    'with tool forward, reconstruct, twirl-cw, twirl-ccw, pucker, bloat, push-left, freeze or thaw ' +
    '(document pixels; "reset" clears the mesh).';
  C := RegisterMacroCommand(LiquifySmartId, 'Liquify Smart Filter', 'Object',
    [MPOptional(MPInt('index', 'Filter (default: the first Liquify)', 0, 0, 999)),
     MPOptional(MPBool('add', 'Add a new Liquify filter', False)),
     MPOptional(MPBool('reset', 'Start from a flat mesh', False)),
     MPStr('strokes', 'Strokes', '')],
    ExecLiquifySmart);
  C.Help := 'Edits the mesh of the active smart object''s Liquify filter with strokes (as filter.liquify); ' +
    'add=true adds a new Liquify filter.';
  C := RegisterMacroQuery(LiquifyGetId, 'Get Liquify Mesh', 'Object',
    [MPOptional(MPInt('index', 'Filter (default: the first Liquify)', 0, 0, 999))],
    QueryLiquifyGet);
  C.Help := 'The mesh of the active smart object''s Liquify filter: size, cell, identity, maxDisplacement.';
end;

initialization
  RegisterCommands;

end.
