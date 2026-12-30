unit ImgShapeMaskCmd;

(*
  FMXPaint - the macro commands of the shapemask workstream. They live
  apart from ImgShapeMask and ImgArtboard because engine units (ImgPsd,
  ImgLayers, ImgMaskFx) use those, and a unit those use initializes before
  ImgMacro; no engine unit uses this one. Undo through the host.

    object.shape-rasterize [index=]
        the shape or fill layer becomes an ordinary pixel layer with the
        same pixels (ImgShapeMask.RasterizeShape)
    object.artboard-set [index=] [rect=x,y,w,h]
                        [background=white|black|transparent|color]
                        [color=#rrggbb] [off=true] [name=] [clip=true]
        makes a group an artboard (rect: default the group's contents, or
        the canvas) or changes one; off=true turns it back into a plain
        group (ImgArtboard); smartui: name renames, clip=false shows the
        layers outside the rectangle too
  Query:
    object.artboard-get [index=]
        {"ok":true,"index":..,"artboard":true|false,"rect":{x,y,width,
         height},"background":"white|black|transparent|color",
         "color":"#rrggbb"} and, without an index, "artboards":[indices].

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgMacro, ImgJson, ImgShapeMask, ImgArtboard;

implementation

{ ---- artboards ---- }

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

procedure ExecArtboardSet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I, T: Integer;
  O: TImgObject;
  A: TArtboard;
  R: TIntRect;
begin
  I := TargetIndex(Doc, P);
  O := Doc[I];
  if not O.IsGroup then raise EMacroError.Create('"' + O.Name + '" is not a group: only groups can be artboards');
  if O.Locked then raise EMacroError.Create('"' + O.Name + '" is locked');
  if P.Bool('off', False) then
  begin
    SetObjArtboard(O, nil);
    Doc.Changed;
    Exit;
  end;
  T := 0;
  if P.Has('background') then
  begin
    T := ArtBgFromName(P.Str('background'));
    if T = 0 then raise EMacroError.Create('background: white, black, transparent or color');
  end;
  A := ObjArtboard(O);
  if A = nil then
  begin
    A := TArtboard.Create;
    SetObjArtboard(O, A);
    SetArtRect(O, ContentRect(Doc, I));
  end;
  if P.Has('rect') then
  begin
    R := P.Rect('rect');
    if RectIsEmpty(R) then raise EMacroError.Create('rect: a rectangle with a width and a height');
    SetArtRect(O, R);
  end;
  if P.Has('color') then
  begin
    A.Color := P.Color('color');
    A.Color.A := 255;
    if T = 0 then T := ArtBgColor;
  end;
  if T <> 0 then A.BgType := T;
  (* ---- smartui: the name and whether the artboard clips ---- *)
  if P.Has('clip') then A.Clip := P.Bool('clip', True);
  if P.Has('name') and (Trim(P.Str('name')) <> '') then O.Name := Trim(P.Str('name'));
  (* ---- end smartui ---- *)
  Doc.Changed;
end;

function QueryArtboardGet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  N, B, L: TJsonNode;
  I: Integer;
  A: TArtboard;
  R: TIntRect;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    if not P.Has('index') then
    begin
      L := N.AddArray('artboards');
      for I := 0 to Doc.Count - 1 do
        if ObjArtboard(Doc[I]) <> nil then L.Add(TJsonNode.NewInt(I));
    end;
    if Doc.Count > 0 then
    begin
      I := TargetIndex(Doc, P);
      N.AddInt('index', I);
      N.AddStr('name', Doc[I].Name);
      A := ObjArtboard(Doc[I]);
      N.AddBool('artboard', A <> nil);
      if A <> nil then
      begin
        R := ArtRect(Doc[I]);
        B := N.AddObject('rect');
        B.AddInt('x', R.Left);
        B.AddInt('y', R.Top);
        B.AddInt('width', RectWidth(R));
        B.AddInt('height', RectHeight(R));
        N.AddStr('background', ArtBgName(A.BgType));
        N.AddStr('color', Format('#%.2x%.2x%.2x', [A.Color.R, A.Color.G, A.Color.B]));
        N.AddBool('clip', A.Clip); (* smartui *)
      end;
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

procedure RegisterArtboardCommands;
var
  C: TMacroCommand;
begin
  C := RegisterMacroCommand(ArtboardSetId, 'Artboard Settings', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPOptional(MPRect('rect', 'Rectangle (x,y,width,height)')),
     MPOptional(MPStr('background', 'Background', 'white', 'white|black|transparent|color')),
     MPOptional(MPColor('color', 'Background colour', MakePixel(255, 255, 255, 255))),
     MPOptional(MPBool('off', 'Back to a plain group', False)),
     MPOptional(MPStr('name', 'Name', '')), (* smartui *)
     MPOptional(MPBool('clip', 'Clip the layers to the artboard', True))],
    ExecArtboardSet);
  C.Help := 'Makes a group an artboard or changes one: rect (x,y,width,height; default the ' +
    'group''s contents), background (white, black, transparent or color; color sets the ' +
    'colour and implies background=color). The artboard shows its background inside its ' +
    'rectangle and its layers only there (clip=false: everywhere). name renames it. off=true makes it ' +
    'a plain group again.';
  C := RegisterMacroQuery(ArtboardGetId, 'Get Artboard', 'Object/Artboard',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000))],
    QueryArtboardGet);
  C.Help := 'Returns whether an object is an artboard, its rect {x,y,width,height}, ' +
    'background and color; without an index also "artboards": the indices of all artboards.';
end;

{ ---- Rasterize Shape ---- }

procedure ExecRasterize(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
begin
  I := TargetIndex(Doc, P);
  if Doc[I].Locked then raise EMacroError.Create('"' + Doc[I].Name + '" is locked');
  if not RasterizeShape(Doc, I) then
    raise EMacroError.Create('"' + Doc[I].Name + '" is not a shape or fill layer');
end;

procedure RegisterRasterizeCommand;
var
  C: TMacroCommand;
begin
  C := RegisterMacroCommand(ShapeRasterizeId, 'Rasterize Shape', 'Object',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000))],
    ExecRasterize);
  C.Help := 'Turns a shape or fill layer into an ordinary layer with the same pixels (its path ' +
    'and fill settings go; layer effects and masks stay), so it can be painted on. index: an ' +
    'object index (default: the active object).';
end;

initialization
  RegisterRasterizeCommand;
  RegisterArtboardCommands;

end.
