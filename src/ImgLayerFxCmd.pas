unit ImgLayerFxCmd;

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

(*
  FMXPaint - macro commands for layer effects (ImgLayerFx).

    object.layer-fx   fx=<JSON>           sets the active object's effects
                      [global-angle=<deg>] [global-altitude=<deg>]
                                          and, optionally, the document's
                                          global light
    object.clear-fx                       removes the active object's effects

  The JSON is LayerFxToJson's text (ImgLayerFx). An empty fx clears the
  effects. Effects the new text keeps from a PSD file keep their original
  descriptors, so what Photoshop stored and FMXPaint does not draw survives.
  Copy / Paste Effects in the app are object.layer-fx with the copied text.
  The caller pushes undo (ImgLayerFx registers an undo extension for the
  effects and the global light).
*)

interface

uses
  SysUtils, Classes, ImgCore, ImgMacro, ImgLayerFx;

(* sets the effects of Doc[Index] from JSON ('' clears); raises on bad text *)
procedure SetObjectFxJson(Doc: TImgDocument; Index: Integer; const Json: string);
(* the effects of O as text for the clipboard / the macro ('' when none) *)
function ObjectFxJson(O: TImgObject): string;

implementation

function ObjectFxJson(O: TImgObject): string;
var
  Fx: TLayerFx;
begin
  Fx := ObjFx(O);
  if Fx = nil then Result := '' else Result := LayerFxToJson(Fx, False);
end;

(* what the new effects keep from the old ones: PSD descriptors of effects of
   the same kind at the same place among their kind, the raw blocks when
   nothing changed, the reference point *)
procedure CarryPsd(Old, New: TLayerFx);
var
  I, J, N, M: Integer;
  E, F: TLayerEffect;
begin
  if Old = nil then Exit;
  for I := 0 to New.Count - 1 do
  begin
    E := New[I];
    if Length(E.PsdDesc) > 0 then Continue;
    N := 0;
    for J := 0 to I - 1 do
      if New[J].Kind = E.Kind then Inc(N);
    M := 0;
    for J := 0 to Old.Count - 1 do
    begin
      F := Old[J];
      if F.Kind <> E.Kind then Continue;
      if M = N then
      begin
        E.PsdDesc := Copy(F.PsdDesc, 0, Length(F.PsdDesc));
        Break;
      end;
      Inc(M);
    end;
  end;
  if not New.HasRef and Old.HasRef then
  begin
    New.HasRef := True;
    New.RefX := Old.RefX;
    New.RefY := Old.RefY;
  end;
  if (Length(New.PsdRaw) = 0) and (Length(Old.PsdRaw) > 0) then
  begin
    New.PsdRaw := Copy(Old.PsdRaw, 0, Length(Old.PsdRaw));
    New.PsdSig := Old.PsdSig;
  end;
end;

procedure SetObjectFxJson(Doc: TImgDocument; Index: Integer; const Json: string);
var
  O: TImgObject;
  Fx: TLayerFx;
begin
  O := Doc[Index];
  if Trim(Json) = '' then
  begin
    ClearObjFx(O);
    Exit;
  end;
  Fx := LayerFxFromJson(Json);
  try
    CarryPsd(ObjFx(O), Fx);
  except
    Fx.Free;
    raise;
  end;
  ClearObjFx(O);
  O.LayerFx := Fx;
end;

function ActiveForFx(Doc: TImgDocument): Integer;
var
  O: TImgObject;
begin
  if (Doc = nil) or (Doc.Count = 0) then raise EMacroError.Create('There is no object');
  Result := Doc.ActiveIndex;
  if (Result < 0) or (Result >= Doc.Count) then raise EMacroError.Create('There is no active object');
  O := Doc[Result];
  if O.IsAdjustment and not O.IsGroup then
    raise EMacroError.Create('An adjustment object cannot have layer effects');
end;

procedure ExecLayerFx(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
begin
  I := ActiveForFx(Doc);
  try
    SetObjectFxJson(Doc, I, P.Str('fx'));
  except
    on E: EMacroError do raise;
    on E: Exception do raise EMacroError.Create('Layer effects: ' + E.Message);
  end;
  if P.Has('global-angle') then Doc.FxGlobalAngle := P.Float('global-angle');
  if P.Has('global-altitude') then Doc.FxGlobalAltitude := P.Float('global-altitude');
end;

procedure ExecClearFx(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  ClearObjFx(Doc[ActiveForFx(Doc)]);
end;

initialization
  RegisterMacroCommand('object.layer-fx', 'Layer Effects', 'Object',
    [MPStr('fx', 'Effects (JSON)', ''),
     MPOptional(MPFloat('global-angle', 'Global light angle', 120, -180, 180)),
     MPOptional(MPFloat('global-altitude', 'Global light altitude', 30, 0, 90))],
    ExecLayerFx);
  RegisterMacroCommand('object.clear-fx', 'Clear Layer Effects', 'Object', [], ExecClearFx);
end.
