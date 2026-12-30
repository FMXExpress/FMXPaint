unit ImgBlendOptsCmd;

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

(*
  FMXPaint - Advanced Blending options (ImgBlendOpts) as macro commands, so
  that they are undoable through the app's runner, recordable, batchable
  and an agent tool.

    object.fill-opacity fill=0..255 [index=]
        the object's fill opacity (what fades its own pixels but not its
        layer effects; in Color Burn, Linear Burn, Color Dodge, Linear
        Dodge, Vivid Light, Linear Light and Difference it moves the colour
        to the mode's neutral one instead)
    object.blending [index=] [fill=0..255] [knockout=none|shallow|deep]
        [blend-clipped=true|false] [blend-interior=true|false]
        [transparency-shapes=true|false] [channels-off=B|R,G|...]
        any of the options; the others stay. blend-clipped: "Blend clipped
        layers as group"; blend-interior: "Blend interior effects as
        group"; transparency-shapes: "Transparency shapes layer".
    object.blending-get [index=]   (read-only query)
        {"ok":true,"index":..,"name":..,"fill":..,"knockout":"none",
         "blend-clipped":true,"blend-interior":false,
         "transparency-shapes":true,"background":false}
        (background: the object is the Background layer deep knockouts
        reach)

  index is an object index (0 = the bottom; default: the active object).
  Adjustment layers have no blending options (their fill opacity is their
  opacity): refused. Errors raise EMacroError before anything changes. The
  runner pushes undo (the options live in the object's layer effects,
  which ImgLayerFx keeps in undo).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgJson, ImgMacro, ImgLayerFx, ImgBlendOpts,
  ImgChanBlend; (* compose2 *)

const
  FillOpacityId = 'object.fill-opacity';
  BlendingId = 'object.blending';
  BlendingGetId = 'object.blending-get';

implementation

function TargetIndex(Doc: TImgDocument; P: TMacroParams): Integer;
begin
  if (Doc = nil) or (Doc.Count = 0) then raise EMacroError.Create('There is no object');
  if P.Has('index') then Result := P.Int('index') else Result := Doc.ActiveIndex;
  if (Result < 0) or (Result >= Doc.Count) then
    raise EMacroError.CreateFmt('There is no object %d (0..%d)', [Result, Doc.Count - 1]);
end;

function TargetObject(Doc: TImgDocument; P: TMacroParams): TImgObject;
begin
  Result := Doc[TargetIndex(Doc, P)];
  if Result.IsAdjustment and not Result.IsGroup then
    raise EMacroError.Create('An adjustment layer has no blending options ' +
      '(its fill opacity is its opacity: object.opacity)');
end;

procedure ExecFill(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  O: TImgObject;
  B: TBlendOptions;
begin
  O := TargetObject(Doc, P);
  B := GetBlendOptions(O);
  B.Fill := EnsureRange(P.Int('fill', 255), 0, 255);
  SetBlendOptions(O, B);
  Doc.Changed;
end;

procedure ExecBlending(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  O: TImgObject;
  B: TBlendOptions;
  K: Integer;
begin
  O := TargetObject(Doc, P);
  B := GetBlendOptions(O);
  if P.Has('knockout') then
  begin
    K := KnockoutFromId(P.Str('knockout'));
    if K < 0 then
      raise EMacroError.CreateFmt('Unknown knockout "%s" (none, shallow or deep)', [P.Str('knockout')]);
    B.Knockout := K;
  end;
  if P.Has('fill') then B.Fill := EnsureRange(P.Int('fill'), 0, 255);
  if P.Has('blend-clipped') then B.BlendClips := P.Bool('blend-clipped');
  if P.Has('blend-interior') then B.BlendInterior := P.Bool('blend-interior');
  if P.Has('transparency-shapes') then B.TransShapes := P.Bool('transparency-shapes');
  (* ---- compose2 ---- the channel checkboxes *)
  if P.Has('channels-off') then
  try
    B.ChanOff := ParseChanList(Doc, P.Str('channels-off'));
  except
    on E: EConvertError do raise EMacroError.Create(E.Message + ' (channels-off: letters of ' +
      ChanListText(Doc, 15) + ', or a bit mask 0..15)');
  end;
  (* ---- end compose2 ---- *)
  SetBlendOptions(O, B);
  Doc.Changed;
end;

function QueryBlending(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  N: TJsonNode;
  I: Integer;
  O: TImgObject;
  B: TBlendOptions;
begin
  I := TargetIndex(Doc, P);
  O := Doc[I];
  B := GetBlendOptions(O);
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    N.AddInt('index', I);
    N.AddStr('name', O.Name);
    N.AddInt('fill', B.Fill);
    N.AddStr('knockout', KnockoutIds[Min(B.Knockout, KnockDeep)]);
    N.AddBool('blend-clipped', B.BlendClips);
    N.AddBool('blend-interior', B.BlendInterior);
    N.AddBool('transparency-shapes', B.TransShapes);
    N.AddStr('channels-off', ChanListText(Doc, B.ChanOff)); (* compose2 *)
    N.AddBool('background', KnockBackground(Doc) = O);
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

function IndexParam: TMacroParamDef;
begin
  Result := MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000));
end;

procedure RegisterBlendOptsCommands;
var
  C: TMacroCommand;
begin
  C := RegisterMacroCommand(FillOpacityId, 'Fill Opacity', 'Object',
    [MPInt('fill', 'Fill opacity (0..255)', 255, 0, 255), IndexParam], ExecFill);
  C.Help := 'Sets the fill opacity of an object (0..255): it fades the object''s own pixels ' +
    'but not its layer effects. In Color Burn, Linear Burn, Color Dodge, Linear Dodge, ' +
    'Vivid Light, Linear Light and Difference it moves the colour towards the mode''s ' +
    'neutral colour instead, as Photoshop. index: an object index (default: the active object).';
  C := RegisterMacroCommand(BlendingId, 'Blending Options', 'Object',
    [IndexParam,
     MPOptional(MPInt('fill', 'Fill opacity (0..255)', 255, 0, 255)),
     MPOptional(MPStr('knockout', 'Knockout', 'none', 'none|shallow|deep')),
     MPOptional(MPBool('blend-clipped', 'Blend clipped layers as group', True)),
     MPOptional(MPBool('blend-interior', 'Blend interior effects as group', False)),
     MPOptional(MPBool('transparency-shapes', 'Transparency shapes layer', True)),
     MPOptional(MPStr('channels-off', 'Channels left out of the blend', '', ''))], (* compose2 *)
    ExecBlending);
  C.Help := 'Sets Advanced Blending options of an object; the ones not given stay. ' +
    'fill: fill opacity 0..255; knockout: none, shallow (shows what is below the object''s ' +
    'group) or deep (shows the Background layer, or transparency); blend-clipped: the ' +
    'clipped layers blend with the base first (off: each blends onto what is below); ' +
    'blend-interior: inner effects blend with the pixels; transparency-shapes: the ' +
    'object''s transparency limits its effects and fill (off: the fill fades with it). ' +
    'channels-off: the channels the object leaves as they are below it (Advanced ' +
    'Blending''s channel checkboxes unchecked): letters of the document''s space, e.g. ' +
    '"B" or "R,G" (CMYK: C, M, Y, K; Lab: L, a, b); empty: all channels. ' +
    'index: an object index (default: the active object).';
  C := RegisterMacroQuery(BlendingGetId, 'Get Blending Options', 'Object', [IndexParam],
    QueryBlending);
  C.Help := 'Returns the Advanced Blending options of an object: fill (0..255), knockout ' +
    '(none, shallow, deep), blend-clipped, blend-interior, transparency-shapes, ' +
    'channels-off (the channels left out of the blend, e.g. "B"), and ' +
    'background (the object is the Background layer deep knockouts show). index: an ' +
    'object index (default: the active object).';
end;

initialization
  RegisterBlendOptsCommands;

end.
