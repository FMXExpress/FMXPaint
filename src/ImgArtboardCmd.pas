unit ImgArtboardCmd;

(*
  FMXPaint - macro commands for artboard presets and artboard guides
  (frame12; ImgArtboard, ImgPsdGuides, ImgArtboardPresets). No engine unit
  uses this one; undo through the host, like every macro command.

    object.artboard-preset [index=] preset=<name> [resize=true]
        the artboard index (default: the active object's) records the size
        preset it uses ('artboardPresetName' in PSD files) and, with
        resize, takes its size (its top-left stays); preset= '' clears it.
    object.artboard-guide-add [index=] orientation=horizontal|vertical position=<px>
        a guide of the artboard's own, position counted from its left
        (vertical) or top (horizontal) edge; it moves with the artboard.
    object.artboard-guide-move [index=] guide=<n> position=<px>
    object.artboard-guide-delete [index=] [guide=<n>] [all=false]
    object.artboard-preset-define name= width= height=
        adds a size preset of the user's own (or changes the one with
        that name); kept by the app in its settings folder.
    object.artboard-preset-delete name=
  Queries:
    object.artboard-guides [index=]
        {"ok":true,"index":..,"preset":"..","guides":[{"orientation":
         "horizontal|vertical","position":..,"document":..}]}
    object.artboard-presets
        {"ok":true,"presets":[{"name":..,"width":..,"height":..,
         "builtin":true|false}]}

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgMacro, ImgJson, ImgArtboard, ImgPsdGuides, ImgArtboardPresets,
  ImgSmartUiCmd;

const
  ArtboardPresetId = 'object.artboard-preset';
  ArtGuideAddId = 'object.artboard-guide-add';
  ArtGuideMoveId = 'object.artboard-guide-move';
  ArtGuideDeleteId = 'object.artboard-guide-delete';
  ArtPresetDefineId = 'object.artboard-preset-define';
  ArtPresetDeleteId = 'object.artboard-preset-delete';
  ArtGuidesGetId = 'object.artboard-guides';
  ArtPresetsGetId = 'object.artboard-presets';

(* the artboard of object I (I itself, or the group holding it at any
   depth); -1 when none *)
function ArtboardOf(Doc: TImgDocument; I: Integer): Integer;
(* the preset's own name (without its size) *)
function PresetBaseName(I: Integer): string;

implementation

function ArtboardOf(Doc: TImgDocument; I: Integer): Integer;
var
  D: Integer;
begin
  Result := -1;
  if (Doc = nil) or (I < 0) or (I >= Doc.Count) then Exit;
  D := Doc[I].Depth;
  while I < Doc.Count do
  begin
    if Doc[I].Depth <= D then
    begin
      if Doc[I].IsGroup and (ObjArtboard(Doc[I]) <> nil) then
      begin
        Result := I;
        Exit;
      end;
      D := Doc[I].Depth - 1;
      if D < 0 then Exit;
    end;
    Inc(I);
  end;
end;

function PresetBaseName(I: Integer): string;
var
  S: string;
begin
  S := ArtboardPresetName(I);
  if Pos(' (', S) > 0 then Result := Copy(S, 1, Pos(' (', S) - 1) else Result := S;
end;

function Target(Doc: TImgDocument; P: TMacroParams): Integer;
var
  I: Integer;
begin
  if Doc.Count = 0 then raise EMacroError.Create('There is no object');
  I := P.Int('index', Doc.ActiveIndex);
  if (I < 0) or (I >= Doc.Count) then raise EMacroError.Create('No object ' + IntToStr(I));
  Result := ArtboardOf(Doc, I);
  if Result < 0 then raise EMacroError.Create('"' + Doc[I].Name + '" is not on an artboard');
end;

procedure ExecPreset(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I, K, W, H: Integer;
  A: TArtboard;
  R: TIntRect;
  N: string;
begin
  I := Target(Doc, P);
  A := ObjArtboard(Doc[I]);
  N := Trim(P.Str('preset', ''));
  if N = '' then
  begin
    A.PresetName := '';
    Doc.Changed;
    Exit;
  end;
  K := ArtboardPresetFind(N);
  if not ArtboardPresetSize(K, W, H) then raise EMacroError.Create('preset: no preset "' + N + '"');
  A.PresetName := PresetBaseName(K);
  if P.Bool('resize', True) then
  begin
    R := ArtRect(Doc[I]);
    SetArtRect(Doc[I], IntRect(R.Left, R.Top, R.Left + W, R.Top + H));
  end;
  Doc.Changed;
end;

function OrientOf(const S: string): Boolean;
var
  L: string;
begin
  L := LowerCase(Trim(S));
  if (L = 'vertical') or (L = 'v') then Result := True
  else if (L = 'horizontal') or (L = 'h') then Result := False
  else raise EMacroError.Create('orientation: horizontal or vertical');
end;

function GuideIndex(A: TArtboard; P: TMacroParams): Integer;
begin
  Result := P.Int('guide', -1);
  if (Result < 0) or (Result > High(A.Guides)) then
    raise EMacroError.CreateFmt('guide: 0..%d', [High(A.Guides)]);
end;

procedure ExecGuideAdd(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  A: TArtboard;
  V: Boolean;
  X: Double;
begin
  A := ObjArtboard(Doc[Target(Doc, P)]);
  V := OrientOf(P.Str('orientation', 'horizontal'));
  X := P.Float('position', 0);
  if IsNan(X) or IsInfinite(X) then raise EMacroError.Create('position: a number');
  SetLength(A.Guides, Length(A.Guides) + 1);
  A.Guides[High(A.Guides)].Vertical := V;
  A.Guides[High(A.Guides)].Pos := X;
  Doc.Changed;
end;

procedure ExecGuideMove(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  A: TArtboard;
  G: Integer;
begin
  A := ObjArtboard(Doc[Target(Doc, P)]);
  G := GuideIndex(A, P);
  if not P.Has('position') then raise EMacroError.Create('position= is needed');
  A.Guides[G].Pos := P.Float('position', 0);
  if P.Has('orientation') then A.Guides[G].Vertical := OrientOf(P.Str('orientation'));
  Doc.Changed;
end;

procedure ExecGuideDelete(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  A: TArtboard;
  G, J: Integer;
begin
  A := ObjArtboard(Doc[Target(Doc, P)]);
  if P.Bool('all', False) then A.Guides := nil
  else
  begin
    G := GuideIndex(A, P);
    for J := G to High(A.Guides) - 1 do A.Guides[J] := A.Guides[J + 1];
    SetLength(A.Guides, Length(A.Guides) - 1);
  end;
  Doc.Changed;
end;

procedure ExecPresetDefine(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  N: string;
  K: Integer;
begin
  N := Trim(P.Str('name', ''));
  if N = '' then raise EMacroError.Create('name: the preset''s name');
  K := ArtboardPresetFind(N);
  if (K >= 0) and (UserPresetFind(N) < 0) then
    raise EMacroError.Create('"' + N + '" is a built-in preset');
  if not UserPresetSet(N, P.Int('width', 0), P.Int('height', 0)) then
    raise EMacroError.Create('width and height: 1 to 300000 pixels');
end;

procedure ExecPresetDelete(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  if not UserPresetDelete(P.Str('name', '')) then
    raise EMacroError.Create('No preset of the user''s own named "' + P.Str('name', '') + '"');
end;

function QueryGuides(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  N, L, G: TJsonNode;
  I, J: Integer;
  A: TArtboard;
begin
  I := Target(Doc, P);
  A := ObjArtboard(Doc[I]);
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    N.AddInt('index', I);
    N.AddStr('preset', A.PresetName);
    L := N.AddArray('guides');
    for J := 0 to High(A.Guides) do
    begin
      G := TJsonNode.NewObject;
      if A.Guides[J].Vertical then G.AddStr('orientation', 'vertical') else G.AddStr('orientation', 'horizontal');
      G.AddNum('position', A.Guides[J].Pos);
      G.AddNum('document', ArtGuideDocPos(Doc[I], A.Guides[J]));
      L.Add(G);
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

function QueryPresets(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  N, L, G: TJsonNode;
  I, W, H: Integer;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    L := N.AddArray('presets');
    for I := 0 to ArtboardPresetCount - 1 do
    begin
      ArtboardPresetSize(I, W, H);
      G := TJsonNode.NewObject;
      G.AddStr('name', PresetBaseName(I));
      G.AddInt('width', W);
      G.AddInt('height', H);
      G.AddBool('builtin', I < ArtboardPresetCount - UserPresetCount);
      L.Add(G);
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

procedure RegisterCommands;
var
  C: TMacroCommand;
begin
  C := RegisterMacroCommand(ArtboardPresetId, 'Artboard Preset', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPStr('preset', 'Preset', ''),
     MPOptional(MPBool('resize', 'Take the preset''s size', True))],
    ExecPreset);
  C.Help := 'The artboard records the size preset it uses (saved in PSD files) and, with resize, ' +
    'takes its size; preset='''' clears it. See object.artboard-presets.';
  C := RegisterMacroCommand(ArtGuideAddId, 'Add Artboard Guide', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPStr('orientation', 'Orientation', 'horizontal', 'horizontal|vertical'),
     MPFloat('position', 'Position (px from the artboard''s edge)', 0, -1000000, 1000000)],
    ExecGuideAdd);
  C.Help := 'A guide of the artboard''s own (it moves with the artboard), at position pixels ' +
    'from its left (vertical) or top (horizontal) edge.';
  C := RegisterMacroCommand(ArtGuideMoveId, 'Move Artboard Guide', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPInt('guide', 'Guide number', 0, 0, 100000),
     MPFloat('position', 'Position (px from the artboard''s edge)', 0, -1000000, 1000000),
     MPOptional(MPStr('orientation', 'Orientation', 'horizontal', 'horizontal|vertical'))],
    ExecGuideMove);
  C.Help := 'Moves an artboard guide (numbered from 0, see object.artboard-guides).';
  C := RegisterMacroCommand(ArtGuideDeleteId, 'Delete Artboard Guide', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPOptional(MPInt('guide', 'Guide number', 0, 0, 100000)),
     MPOptional(MPBool('all', 'All of them', False))],
    ExecGuideDelete);
  C.Help := 'Deletes an artboard guide (guide=) or all of them (all=true).';
  C := RegisterMacroCommand(ArtPresetDefineId, 'Define Artboard Preset', 'Object/Artboard',
    [MPStr('name', 'Name', ''),
     MPInt('width', 'Width (px)', 800, 1, 300000),
     MPInt('height', 'Height (px)', 600, 1, 300000)],
    ExecPresetDefine);
  C.Help := 'Adds a size preset of the user''s own to the artboard presets (or changes its size).';
  C := RegisterMacroCommand(ArtPresetDeleteId, 'Delete Artboard Preset', 'Object/Artboard',
    [MPStr('name', 'Name', '')], ExecPresetDelete);
  C.Help := 'Deletes a size preset of the user''s own.';
  C := RegisterMacroQuery(ArtGuidesGetId, 'Get Artboard Guides', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000))],
    QueryGuides);
  C.Help := 'The artboard''s preset name and guides (position from its edge, and in the document).';
  C := RegisterMacroQuery(ArtPresetsGetId, 'Get Artboard Presets', 'Object/Artboard', [], QueryPresets);
  C.Help := 'The artboard size presets: built-in ones, then the user''s own.';
end;

initialization
  RegisterCommands;

end.
