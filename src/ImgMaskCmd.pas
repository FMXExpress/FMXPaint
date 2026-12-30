unit ImgMaskCmd;

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

(*
  FMXPaint - layer masks as macro commands (maskcmd workstream).

  Every layer-mask operation the UI offers is one macro command, so it is
  undoable through the app's runner, recordable, batchable and an agent
  tool. They work on ordinary objects, groups and adjustment layers (an
  adjustment layer's mask is its own raster, ImgAdjust).

  In FMXPaint "mask" on its own is the selection (the mask.* commands:
  mask.invert inverts the selection), so the layer-mask commands keep the
  object.mask-* names they already had in ImgMacro. This unit registers
  them again (a later registration with the same id replaces the earlier
  one, in its place in the list): the ids and parameters of the old
  commands stay valid, so macros recorded before still play, and every
  command now takes an optional object index and works on adjustment
  layers where that makes sense.

  Commands (index = an object index, 0 = bottom; default: the active
  object; the active object does not change):

    object.mask-add   [init=reveal|hide|selection|hide-selection] [index=]
        adds a layer mask (reveal all, hide all, the selection, the
        inverted selection). Not for adjustment layers (their mask is
        built in) or an object that already has one; selection and
        hide-selection need a selection.
    object.mask-delete [index=]       deletes the mask
    object.mask-apply  [index=]       multiplies the mask into the object's
        alpha (16 bits: into the 16-bit alpha) and deletes it; not for
        groups
    object.mask-enable on=true|false [index=]
    object.mask-link   on=true|false [index=]   (the mask moves with the
        object when linked)
    object.mask-to-selection   [index=]  the selection := the mask
    object.mask-from-selection [index=]  the mask := the selection (needs
        a selection); an object without a mask gets one
    object.mask-invert [index=]       inverts the mask (and its colour
        outside its raster)
    object.mask-reset  [index=]       the mask reveals everything again
    object.mask-set    [index=] [default=0..255] [enabled=] [linked=]
        [density=0..100] [feather=0..1000]
        the mask's colour outside its raster, enabled, linked, and (mask
        properties, maskfeather) its density in percent (100 = as painted;
        lower lifts the hidden side: v' = 255 - d (255 - v)) and feather in
        pixels (a blur of the mask: ImgMaskFx)
    object.mask-get    [index=]   (read-only query)
        {"ok":true,"index":..,"name":..,"object":"layer|group|adjustment",
         "has_mask":..,"kind":"layer|adjustment","enabled":..,"linked":..,
         "bounds":{"x","y","width","height"},"default":..,"density":..,
         "density_raw":..,"feather":..,"mean":..,"effective_mean":..,
         "editing":..,"viewing":..}
        (density: percent, density_raw 0..255, feather: pixels, adjustment
        layers' too (shapemask); mean is the average mask value over
        the document as painted, effective_mean with density and feather)

  object.mask-apply applies the mask with its density and feather.

  Adjustment layers: add, delete, apply, enable and link are refused
  (the mask is part of the layer, always on and moving with it); invert,
  reset, from-selection and to-selection work; set takes density and
  feather (shapemask; not default, enabled or linked).

  Errors (no such object, no mask, no selection, wrong kind of object)
  raise EMacroError before anything changes.

  Mask painting stays a paint tool (Doc.MaskTarget); viewing a mask alone
  (Doc.MaskView) is view state, as a zoom, and not a command.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgJson, ImgMacro, ImgLayers, ImgAdjust,
  ImgMaskFx; (* maskfeather: density and feather *)

(* ---- engine operations on ordinary objects and groups (no undo push;
   False when the object has no layer mask) ---- *)
(* inverts the mask values and DefaultColor *)
function InvertLayerMask(Doc: TImgDocument; Index: Integer): Boolean;
(* the mask covers the document, white, DefaultColor 255 (Enabled and
   Linked are kept) *)
function ResetLayerMask(Doc: TImgDocument; Index: Integer): Boolean;
(* the mask := the selection over the document (as AddLayerMask with
   miFromSelection; Enabled and Linked are kept); an object without a mask
   gets one. False for an adjustment layer or without a selection. *)
function LayerMaskFromSelection(Doc: TImgDocument; Index: Integer): Boolean;

const
  MaskAddId = 'object.mask-add';
  MaskDeleteId = 'object.mask-delete';
  MaskApplyId = 'object.mask-apply';
  MaskEnableId = 'object.mask-enable';
  MaskLinkId = 'object.mask-link';
  MaskToSelectionId = 'object.mask-to-selection';
  MaskFromSelectionId = 'object.mask-from-selection';
  MaskInvertId = 'object.mask-invert';
  MaskResetId = 'object.mask-reset';
  MaskSetId = 'object.mask-set';
  MaskGetId = 'object.mask-get';

implementation

(* ====================================================================== *)
(* engine                                                                  *)
(* ====================================================================== *)

function PlainMask(Doc: TImgDocument; Index: Integer): TLayerMask;
begin
  Result := nil;
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  Result := Doc[Index].LayerMask;
  if Result <> nil then Result.SyncToOwner(Doc[Index]);
end;

function InvertLayerMask(Doc: TImgDocument; Index: Integer): Boolean;
var
  M: TLayerMask;
  X, Y: Integer;
  P: PPixel;
  V: Byte;
begin
  M := PlainMask(Doc, Index);
  Result := M <> nil;
  if not Result then Exit;
  for Y := 0 to M.Raster.Height - 1 do
  begin
    P := M.Raster.PixelPtr(0, Y);
    for X := 0 to M.Raster.Width - 1 do
    begin
      V := 255 - (Luminance(P^) * P^.A + 127) div 255;
      P^ := MakePixel(V, V, V, 255);
      Inc(P);
    end;
  end;
  M.DefaultColor := 255 - M.DefaultColor;
  Doc.Changed;
end;

function ResetLayerMask(Doc: TImgDocument; Index: Integer): Boolean;
var
  M: TLayerMask;
begin
  M := PlainMask(Doc, Index);
  Result := M <> nil;
  if not Result then Exit;
  M.Raster.SetSize(Doc.Width, Doc.Height);
  M.Raster.Clear(clWhitePx);
  M.Left := 0;
  M.Top := 0;
  M.DefaultColor := 255;
  Doc.Changed;
end;

function LayerMaskFromSelection(Doc: TImgDocument; Index: Integer): Boolean;
var
  O: TImgObject;
  M: TLayerMask;
  X, Y: Integer;
  V: Byte;
  P: PPixel;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) or not Doc.HasSelection then Exit;
  O := Doc[Index];
  if O.IsAdjustment then Exit;
  if O.LayerMask = nil then
  begin
    Result := AddLayerMask(Doc, Index, miFromSelection);
    Exit;
  end;
  M := PlainMask(Doc, Index);
  M.Raster.SetSize(Doc.Width, Doc.Height);
  for Y := 0 to Doc.Height - 1 do
  begin
    P := M.Raster.PixelPtr(0, Y);
    for X := 0 to Doc.Width - 1 do
    begin
      V := Doc.SelectionAt(X, Y);
      P^ := MakePixel(V, V, V, 255);
      Inc(P);
    end;
  end;
  M.Left := 0;
  M.Top := 0;
  M.DefaultColor := 255;
  Doc.Changed;
  Result := True;
end;

(* ====================================================================== *)
(* commands                                                                *)
(* ====================================================================== *)

const
  TagAdd = 0;
  TagDelete = 1;
  TagApply = 2;
  TagEnable = 3;
  TagLink = 4;
  TagToSel = 5;
  TagFromSel = 6;
  TagInvert = 7;
  TagReset = 8;
  TagSet = 9;

function ObjText(Doc: TImgDocument; I: Integer; Given: Boolean): string;
begin
  if Given then Result := Format('Object %d ("%s")', [I, Doc[I].Name])
  else Result := 'The active object';
end;

function TargetIndex(Doc: TImgDocument; P: TMacroParams): Integer;
begin
  if Doc.Count = 0 then raise EMacroError.Create('There is no object');
  if P.Has('index') then Result := P.Int('index') else Result := Doc.ActiveIndex;
  if (Result < 0) or (Result >= Doc.Count) then
    raise EMacroError.CreateFmt('There is no object %d (0..%d)', [Result, Doc.Count - 1]);
end;

function ObjKind(O: TImgObject): string;
begin
  if O.IsGroup then Result := 'group'
  else if O.IsAdjustment then Result := 'adjustment'
  else Result := 'layer';
end;

procedure ExecMask(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
  O: TImgObject;
  A: TAdjustmentObject;
  Given: Boolean;
  S, Who: string;
  Init: TMaskInit;
  Dens: Integer; (* maskfeather *)
  Fea: Double;
begin
  I := TargetIndex(Doc, P);
  Given := P.Has('index');
  O := Doc[I];
  Who := ObjText(Doc, I, Given);
  A := AdjustmentAt(Doc, I);
  (* ---- adjustment layers: the mask is the layer's own raster ---- *)
  if O.IsAdjustment then
  begin
    if A = nil then raise EMacroError.Create(Who + ' has no editable mask');
    case Cmd.Tag of
      TagToSel: AdjustMaskToSelection(Doc, A);
      TagFromSel:
        begin
          if not Doc.HasSelection then
            raise EMacroError.Create('There is no selection (object.mask-reset makes the mask white)');
          AdjustMaskFromSelection(Doc, A);
        end;
      TagInvert: AdjustMaskInvert(A);
      TagReset: AdjustMaskReset(Doc, A);
      TagAdd:
        raise EMacroError.Create(Who + ' is an adjustment layer: its mask is built in ' +
          '(object.mask-from-selection, -invert and -reset change it)');
      (* ---- shapemask ---- density and feather (ImgMaskFx) *)
      TagSet:
        begin
          if P.Has('default') or P.Has('enabled') or P.Has('linked') then
            raise EMacroError.Create(Who + ' is an adjustment layer: its mask cannot be ' +
              'disabled, unlinked or given a default (density and feather can be set)');
          if not (P.Has('density') or P.Has('feather')) then
            raise EMacroError.Create('Give density or feather');
          Dens := A.MaskDensity;
          Fea := A.MaskFeather;
          if P.Has('density') then Dens := DensityFromPercent(P.Float('density'));
          if P.Has('feather') then Fea := EnsureRange(P.Float('feather'), 0, MaxMaskFeather);
          SetMaskFx(Doc, I, Dens, Fea);
        end;
      (* ---- end shapemask ---- *)
    else
      raise EMacroError.Create(Who + ' is an adjustment layer: its mask cannot be ' +
        'deleted, applied, disabled, unlinked or given a default (object.mask-reset makes it white)');
    end;
    Exit;
  end;
  (* ---- ordinary objects and groups ---- *)
  if Cmd.Tag = TagAdd then
  begin
    if O.LayerMask <> nil then raise EMacroError.Create(Who + ' already has a layer mask');
    S := P.Str('init');
    if S = 'hide' then Init := miHideAll
    else if S = 'selection' then Init := miFromSelection
    else if S = 'hide-selection' then Init := miHideSelection
    else Init := miRevealAll;
    if (Init in [miFromSelection, miHideSelection]) and not Doc.HasSelection then
      raise EMacroError.Create('There is no selection');
    AddLayerMask(Doc, I, Init);
    Exit;
  end;
  if Cmd.Tag = TagFromSel then
  begin
    if not Doc.HasSelection then raise EMacroError.Create('There is no selection');
    LayerMaskFromSelection(Doc, I);
    Exit;
  end;
  if O.LayerMask = nil then
    raise EMacroError.Create(Who + ' has no layer mask (object.mask-add adds one)');
  case Cmd.Tag of
    TagDelete:
      begin
        DeleteLayerMask(Doc, I);
        if I = Doc.ActiveIndex then Doc.MaskTarget := False;
      end;
    TagApply:
      begin
        if O.IsGroup then
          raise EMacroError.Create(Who + ' is a group: its mask cannot be applied (it has no pixels)');
        BakeMaskFx(Doc, I); (* maskfeather: with its density and feather *)
        ApplyLayerMask(Doc, I);
        if I = Doc.ActiveIndex then Doc.MaskTarget := False;
      end;
    TagEnable: SetMaskEnabled(Doc, I, P.Bool('on'));
    TagLink: SetMaskLinked(Doc, I, P.Bool('on'));
    TagToSel: MaskToSelection(Doc, I);
    TagInvert: InvertLayerMask(Doc, I);
    TagReset: ResetLayerMask(Doc, I);
    TagSet:
      begin
        if not (P.Has('default') or P.Has('enabled') or P.Has('linked') or P.Has('density') or
          P.Has('feather')) then
          raise EMacroError.Create('Give default, enabled, linked, density or feather');
        (* ---- maskfeather ---- *)
        if P.Has('density') or P.Has('feather') then
        begin
          Dens := O.LayerMask.Density;
          Fea := O.LayerMask.Feather;
          if P.Has('density') then Dens := DensityFromPercent(P.Float('density'));
          if P.Has('feather') then Fea := EnsureRange(P.Float('feather'), 0, MaxMaskFeather);
          SetMaskFx(Doc, I, Dens, Fea);
        end;
        (* ---- end maskfeather ---- *)
        if P.Has('enabled') then SetMaskEnabled(Doc, I, P.Bool('enabled'));
        if P.Has('linked') then SetMaskLinked(Doc, I, P.Bool('linked'));
        if P.Has('default') then
        begin
          O.LayerMask.SyncToOwner(O);
          O.LayerMask.DefaultColor := P.Int('default');
        end;
      end;
  end;
end;

(* ---- object.mask-get ---- *)

function MaskMean(Doc: TImgDocument; O: TImgObject; A: TAdjustmentObject; DX, DY: Integer): Integer;
var
  X, Y: Integer;
  Sum: Int64;
  M: TLayerMask;
begin
  Sum := 0;
  M := O.LayerMask;
  for Y := 0 to Doc.Height - 1 do
    for X := 0 to Doc.Width - 1 do
      if A <> nil then Inc(Sum, A.MaskAt(X, Y))
      else Inc(Sum, M.ValueAt(X - DX, Y - DY));
  if Int64(Doc.Width) * Doc.Height = 0 then Result := 255
  else Result := Round(Sum / (Int64(Doc.Width) * Doc.Height));
end;

(* ---- maskfeather ---- the mean of the effective mask (density and
   feather) over the document, without changing the mask *)
function EffMean(Doc: TImgDocument; O: TImgObject; M: TLayerMask): Integer;
var
  C, E: TLayerMask;
  X, Y: Integer;
  Sum: Int64;
begin
  C := TLayerMask(M.Clone);
  try
    C.SyncToOwner(O);
    C.FxCanvas := IntRect(0, 0, Doc.Width, Doc.Height);
    E := MaskFxBuild(O, C);
    try
      Sum := 0;
      for Y := 0 to Doc.Height - 1 do
        for X := 0 to Doc.Width - 1 do Inc(Sum, E.ValueAt(X, Y));
      if Int64(Doc.Width) * Doc.Height = 0 then Result := 255
      else Result := Round(Sum / (Int64(Doc.Width) * Doc.Height));
    finally
      E.Free;
    end;
  finally
    C.Free;
  end;
end;
(* ---- end maskfeather ---- *)

(* ---- shapemask ---- an adjustment layer's effective mask *)
function AdjEffMean(Doc: TImgDocument; A: TAdjustmentObject): Integer;
var
  X, Y: Integer;
  Sum: Int64;
begin
  A.MaskFxCanvas := IntRect(0, 0, Doc.Width, Doc.Height);
  Sum := 0;
  for Y := 0 to Doc.Height - 1 do
    for X := 0 to Doc.Width - 1 do Inc(Sum, A.EffMaskAt(X, Y));
  if Int64(Doc.Width) * Doc.Height = 0 then Result := 255
  else Result := Round(Sum / (Int64(Doc.Width) * Doc.Height));
end;
(* ---- end shapemask ---- *)

function QueryMaskGet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  N, B, L: TJsonNode;
  I, K, DX, DY: Integer;
  O: TImgObject;
  A: TAdjustmentObject;
  M: TLayerMask;
  Has: Boolean;
begin
  I := TargetIndex(Doc, P);
  O := Doc[I];
  A := AdjustmentAt(Doc, I);
  M := O.LayerMask;
  Has := (A <> nil) or ((M <> nil) and not O.IsAdjustment);
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    N.AddInt('index', I);
    N.AddStr('name', O.Name);
    N.AddStr('object', ObjKind(O));
    N.AddBool('has_mask', Has);
    if not Has then
    begin
      L := N.AddArray('objects_with_masks');
      for K := 0 to Doc.Count - 1 do
        if (AdjustmentAt(Doc, K) <> nil) or
          ((Doc[K].LayerMask <> nil) and not Doc[K].IsAdjustment) then
          L.Add(TJsonNode.NewInt(K));
    end
    else
    begin
      DX := 0;
      DY := 0;
      if A <> nil then
      begin
        N.AddStr('kind', 'adjustment');
        N.AddBool('enabled', True);
        N.AddBool('linked', True);
      end
      else
      begin
        N.AddStr('kind', 'layer');
        N.AddBool('enabled', M.Enabled);
        N.AddBool('linked', M.Linked);
        (* where SyncToOwner would move a linked mask, without changing it *)
        if M.Linked then
        begin
          DX := O.Left - M.OwnerLeft;
          DY := O.Top - M.OwnerTop;
        end;
      end;
      B := N.AddObject('bounds');
      if A <> nil then
      begin
        B.AddInt('x', A.Left);
        B.AddInt('y', A.Top);
        B.AddInt('width', A.Raster.Width);
        B.AddInt('height', A.Raster.Height);
        N.AddInt('default', 255);
      end
      else
      begin
        B.AddInt('x', M.Left + DX);
        B.AddInt('y', M.Top + DY);
        B.AddInt('width', M.Raster.Width);
        B.AddInt('height', M.Raster.Height);
        N.AddInt('default', M.DefaultColor);
      end;
      (* ---- maskfeather ---- *)
      if A <> nil then
      begin
        (* shapemask: an adjustment's own density and feather *)
        N.AddNum('density', RoundTo(DensityPercent(A.MaskDensity), -2));
        N.AddInt('density_raw', A.MaskDensity);
        N.AddNum('feather', A.MaskFeather);
      end
      else
      begin
        N.AddNum('density', RoundTo(DensityPercent(M.Density), -2));
        N.AddInt('density_raw', M.Density);
        N.AddNum('feather', M.Feather);
      end;
      N.AddInt('mean', MaskMean(Doc, O, A, DX, DY));
      if (A = nil) and MaskHasFx(M) then N.AddInt('effective_mean', EffMean(Doc, O, M))
      else if (A <> nil) and A.MaskHasFx then N.AddInt('effective_mean', AdjEffMean(Doc, A)) (* shapemask *)
      else N.AddInt('effective_mean', MaskMean(Doc, O, A, DX, DY));
      (* ---- end maskfeather ---- *)
      N.AddBool('editing', (I = Doc.ActiveIndex) and Doc.MaskTarget);
      N.AddBool('viewing', (I = Doc.ActiveIndex) and Doc.MaskView);
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

(* ====================================================================== *)
(* registration                                                            *)
(* ====================================================================== *)

function IndexParam: TMacroParamDef;
begin
  Result := MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000));
end;

const
  CommonHelp = ' index is an object index (0 = the bottom; default: the active object). ' +
    'Works on ordinary objects and groups; adjustment layers have a built-in mask that ' +
    'only object_mask-invert, -reset, -from-selection and -to-selection change (and ' +
    'object_mask-set its density and feather). ' +
    'object_mask-get reads the mask''s state.';

procedure Reg(const Id, Caption: string; const Params: array of TMacroParamDef;
  ATag: Integer; const Help: string);
var
  C: TMacroCommand;
begin
  C := RegisterMacroCommand(Id, Caption, 'Object/Layer Mask', Params, ExecMask);
  C.Tag := ATag;
  C.Help := Help + CommonHelp;
end;

procedure RegisterMaskCommands;
var
  C: TMacroCommand;
begin
  Reg(MaskAddId, 'Add Layer Mask',
    [MPStr('init', 'Start with', 'reveal', 'reveal|hide|selection|hide-selection'), IndexParam],
    TagAdd, 'Adds a layer mask (white shows, black hides): init=reveal (all white), hide ' +
    '(all black), selection (the selection shows) or hide-selection (the selection hides; ' +
    'these two need a selection).');
  Reg(MaskDeleteId, 'Delete Layer Mask', [IndexParam], TagDelete,
    'Deletes the layer mask (the object shows in full again).');
  Reg(MaskApplyId, 'Apply Layer Mask', [IndexParam], TagApply,
    'Multiplies the layer mask into the object''s transparency and deletes the mask ' +
    '(not for groups).');
  Reg(MaskEnableId, 'Enable Layer Mask', [MPBool('on', 'Enabled', True), IndexParam], TagEnable,
    'Turns the layer mask on or off (off: the object shows in full; the mask is kept).');
  Reg(MaskLinkId, 'Link Layer Mask', [MPBool('on', 'Linked', True), IndexParam], TagLink,
    'Links the layer mask to the object (it moves with it) or unlinks it.');
  Reg(MaskToSelectionId, 'Layer Mask to Selection', [IndexParam], TagToSel,
    'Replaces the selection by the layer mask (white = selected).');
  Reg(MaskFromSelectionId, 'Layer Mask from Selection', [IndexParam], TagFromSel,
    'Replaces the layer mask by the selection (selected = shows); an object without a mask ' +
    'gets one. Needs a selection.');
  Reg(MaskInvertId, 'Invert Layer Mask', [IndexParam], TagInvert,
    'Inverts the layer mask (what showed is hidden and the other way round).');
  Reg(MaskResetId, 'Reset Layer Mask', [IndexParam], TagReset,
    'Makes the layer mask white everywhere (the object shows in full; the mask is kept).');
  Reg(MaskSetId, 'Layer Mask Settings',
    [IndexParam,
     MPOptional(MPInt('default', 'Value outside the mask''s area (0 hides, 255 shows)', 255, 0, 255)),
     MPOptional(MPBool('enabled', 'Enabled', True)),
     MPOptional(MPBool('linked', 'Linked', True)),
     MPOptional(MPFloat('density', 'Density (%)', 100, 0, 100)),
     MPOptional(MPFloat('feather', 'Feather (pixels)', 0, 0, MaxMaskFeather))],
    TagSet, 'Changes the layer mask''s settings: default (its value outside its own area), ' +
    'enabled, linked, density (percent: 100 = as painted, lower lets the hidden part show ' +
    'through: 50 hides half as much) and feather (pixels: softens the mask''s edges). ' +
    'Adjustment layers take density and feather only.');
  C := RegisterMacroQuery(MaskGetId, 'Get Layer Mask', 'Object/Layer Mask', [IndexParam],
    QueryMaskGet);
  C.Help := 'Returns the layer mask of an object: has_mask, kind (layer or adjustment), ' +
    'enabled, linked, bounds {x,y,width,height} of its raster, default (value outside it), ' +
    'density (percent), density_raw (0..255), feather (pixels), mean (average value over ' +
    'the image as painted: 255 all shown, 0 all hidden), effective_mean (the same with ' +
    'density and feather), editing, viewing; without a mask the indices of the objects that ' +
    'have one. index: an object index (default: the active object).';
end;

initialization
  RegisterMaskCommands;

end.
