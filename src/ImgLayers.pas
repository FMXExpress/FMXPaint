unit ImgLayers;

(*
  FMXPaint - layer groups, layer masks and clipping masks.

  Model (fields in ImgCore.TImgObject):
  - Groups live in the flat object list. A group (TImgGroup, no pixels)
    sits above its children: the run of objects directly below it with a
    greater Depth. Groups nest. A group has a name, visibility, opacity,
    blend mode (default Pass Through), Collapsed and Locked.
  - Layer mask: TImgObject.LayerMask (TLayerMask, itself an object with a
    grey raster, so the painting tools edit it when Doc.MaskTarget is on),
    with Enabled and Linked, and DefaultColor outside its raster.
  - Clipping: TImgObject.Clipped. A clipped object (or group) shows only
    where its base is opaque: the base is the nearest unclipped unit below
    it at the same depth. Several clipped units can stack on one base.

  Compositing follows Photoshop (and psd-tools, the reference of the
  tests):
  - a group that is not Pass Through is composited in isolation (on a
    transparent buffer) and then blended as one layer with its mode,
    opacity and mask;
  - a Pass Through group composites its children straight onto what is
    below it; the result is mixed with the backdrop by the group's opacity
    and mask (in premultiplied space);
  - a clipping group (base + its clipped units): the clipped units are
    composited onto the base's colour taken as opaque; the result gets the
    base's alpha and is blended with the base's mode, opacity and mask
    ("blend clipped layers as group");
  - an adjustment object applies to what has been composited below it
    within its group (a Pass Through group: everything below), and a
    clipped adjustment only to its base.
  The compositor is installed in ImgCore (LayerCompositeProc) and used
  whenever Doc.HasLayerStructure. It works on any rectangle of the
  document (the view's partial updates); with a non-pointwise (Filter)
  adjustment it renders the whole document.

  Adjustment layers keep their mask in their own raster (ImgAdjust): that
  raster IS their layer mask, edited like any mask, and is what the
  objects panel shows; they do not take a second, general LayerMask.

  .fxp chunks (an older build skips them and still loads every object:
  a group then reads as an empty object, masks are not applied):
    'LGRP' u32 count, then per object: u32 index, u8 flags (1 group,
           2 collapsed, 4 clipped), i32 depth
    'LMSK' per mask: u32 index, i32 left, i32 top, u8 default, u8 flags
           (1 enabled, 2 linked), i32 ownerLeft, i32 ownerTop, i32 w,
           i32 h, u32 len, PackBits grey plane (mask values)
    'LMDF' (maskfeather, after 'LMSK') per mask with a density or
           feather: u32 index, u8 density, f64 feather (ImgMaskFx)

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

type
  TMaskInit = (miRevealAll, miHideAll, miFromSelection, miHideSelection);
  (* object indices (several selected rows of the objects panel) *)
  TObjIndexArray = array of Integer;

(* ---- structure queries ---- *)
(* lowest index of the unit whose top object is Top (a group's first child) *)
function UnitStart(Doc: TImgDocument; Top: Integer): Integer;
(* the group directly containing Doc[Index], or -1 *)
function ParentGroup(Doc: TImgDocument; Index: Integer): Integer;
(* the base Doc[Index] is clipped to, or -1 when it is not clipped / has no base *)
function ClipBase(Doc: TImgDocument; Index: Integer): Integer;
(* a collapsed group above it hides Doc[Index] in the objects panel *)
function IsHiddenByCollapse(Doc: TImgDocument; Index: Integer): Boolean;
(* the union of the pixel bounds of a unit (document coordinates) *)
function UnitBounds(Doc: TImgDocument; Top: Integer): TIntRect;
function GroupCount(Doc: TImgDocument): Integer;

(* ---- group commands (no undo push; return False when nothing changed) ---- *)
(* puts the units Doc[Lo..Hi] (same depth, Hi a unit top) into a new group *)
function GroupRange(Doc: TImgDocument; Lo, Hi: Integer; const AName: string = ''): Boolean;
(* groups the active unit *)
function GroupActive(Doc: TImgDocument; const AName: string = ''): Boolean;
(* removes the group header; the children move up one level *)
function UngroupAt(Doc: TImgDocument; Index: Integer): Boolean;
(* a new empty group above the active object *)
function NewGroup(Doc: TImgDocument; const AName: string = ''): TImgGroup;
(* deletes a group, with its contents or keeping them *)
function DeleteGroup(Doc: TImgDocument; Index: Integer; WithContents: Boolean): Boolean;
(* moves the unit whose top is Top so that it sits directly below index
   Before (Count = at the very top), at depth NewDepth *)
function MoveUnit(Doc: TImgDocument; Top, Before, NewDepth: Integer): Boolean;
(* moves a unit into group G (at its top) or out of its group (above it) *)
function MoveIntoGroup(Doc: TImgDocument; Top, G: Integer): Boolean;
function MoveOutOfGroup(Doc: TImgDocument; Top: Integer): Boolean;
(* moves a unit among the units of its own group: 'forward', 'backward',
   'front' or 'back' (the bottom object of the document stays at the bottom) *)
function ArrangeUnit(Doc: TImgDocument; Top: Integer; const Where: string): Boolean;
(* the group unit directly above (else directly below) the unit Top in the
   same group, or -1 *)
function AdjacentGroup(Doc: TImgDocument; Top: Integer): Integer;
(* moves every object of a unit (and linked masks) by DX, DY *)
procedure OffsetUnit(Doc: TImgDocument; Top, DX, DY: Integer);
(* duplicates a whole unit above itself; returns the new top index *)
function DuplicateUnit(Doc: TImgDocument; Top: Integer): Integer;
(* renders a group to one pixel object (Merge Group) *)
function MergeGroup(Doc: TImgDocument; Index: Integer): Boolean;
(* for writers that keep objects but not groups, masks or clipping (multi-
   page TIFF): every top-level group is merged, layer masks are applied and
   each clipping group becomes one object *)
procedure BakeLayerStructure(Doc: TImgDocument);

(* ---- several units at once (a multiple selection; no undo push) ----
   Sel holds object indices in any order; an index inside a group that is
   itself selected counts with that group. *)
(* the selected units' top indices, topmost first, nested ones dropped *)
function SelectedUnits(Doc: TImgDocument; const Sel: TObjIndexArray): TObjIndexArray;
(* puts the selected units into one new group, in their stacking order, at
   the place (and level) of the topmost one *)
function GroupUnits(Doc: TImgDocument; const Sel: TObjIndexArray; const AName: string = ''): Boolean;
(* deletes the selected units (False, and nothing deleted, when that would
   leave the document without an object) *)
function DeleteUnits(Doc: TImgDocument; const Sel: TObjIndexArray): Boolean;
(* duplicates each selected unit above itself; returns the new tops *)
function DuplicateUnits(Doc: TImgDocument; const Sel: TObjIndexArray): TObjIndexArray;
(* merges the selected units into one pixel object at the topmost's place *)
function MergeUnits(Doc: TImgDocument; const Sel: TObjIndexArray): Boolean;
(* moves the selected units into group G (at its top), order kept *)
function MoveUnitsIntoGroup(Doc: TImgDocument; const Sel: TObjIndexArray; G: Integer): Boolean;
(* moves the selected units, order kept, to sit directly below index
   Before at depth NewDepth (as MoveUnit) *)
function MoveUnits(Doc: TImgDocument; const Sel: TObjIndexArray; Before, NewDepth: Integer): Boolean;
(* parses a list of objects: indices (0 = bottom) or names, separated by
   commas; raises an exception on an unknown entry *)
function ParseObjectList(Doc: TImgDocument; const S: string): TObjIndexArray;

(* ---- clipping ---- *)
function SetClipped(Doc: TImgDocument; Index: Integer; Value: Boolean): Boolean;

(* ---- layer masks ---- *)
function AddLayerMask(Doc: TImgDocument; Index: Integer; Init: TMaskInit): Boolean;
function DeleteLayerMask(Doc: TImgDocument; Index: Integer): Boolean;
(* multiplies the mask into the object's alpha and deletes it *)
function ApplyLayerMask(Doc: TImgDocument; Index: Integer): Boolean;
function SetMaskEnabled(Doc: TImgDocument; Index: Integer; Value: Boolean): Boolean;
function SetMaskLinked(Doc: TImgDocument; Index: Integer; Value: Boolean): Boolean;
(* the mask raster covers the whole document (filled with DefaultColor) *)
procedure ExpandMaskToDocument(Doc: TImgDocument; M: TLayerMask);
(* selection := the mask; mask := the selection *)
procedure MaskToSelection(Doc: TImgDocument; Index: Integer);
(* builds a mask from a plane of values (document area R, W*H bytes) *)
function MakeLayerMask(const Values: TBytes; const R: TIntRect; DefaultColor: Byte): TLayerMask;
(* the mask values of M inside R (document coordinates), W*H bytes *)
function LayerMaskValues(M: TLayerMask; const R: TIntRect): TBytes;

(* ---- compositing ---- *)
procedure LayersComposite(Doc: TImgDocument; Dest: TRaster; const R: TIntRect; Checker: Boolean);
(* the units Doc[First..Last] at Depth, isolated on transparency, inside R *)
function RenderRange(Doc: TImgDocument; First, Last, Depth: Integer; const R: TIntRect): TRaster;
(* ---- lab12 ---- the same as Lab codes (ImgLabStore: R = L * 2.55, G = a +
   128, B = b + 128), as the compositor keeps them; nil when the document
   does not composite in Lab (ImgLabStore.LabStoreFor) *)
function RenderRangeLab(Doc: TImgDocument; First, Last, Depth: Integer; const R: TIntRect): TRaster;
(* ---- end lab12 ---- *)

implementation

uses
  ImgAdjust, ImgFile,
  ImgPsdLayers, (* Lab mixing *)
  ImgWorkSpace, ImgWorkSpaceAdj, (* labmix: Lab / CMYK working space *)
  ImgLayersHi,  (* 16-bit documents *)
  ImgVecMask,   (* vecshape: vector masks *)
  ImgMaskFx,    (* maskfeather: mask density and feather *)
  ImgLayerFx,   (* fxpsd: layer effects *)
  ImgClipFill,  (* comp12 *)
  ImgComp13,  (* comp13 *)
  ImgComp15,  (* comp15: 8-bit mixing rules, the BTR8 chunk *)
  ImgBlendOpts, (* blendopt: fill opacity, knockout, clipped layers *)
  ImgChanBlend, (* compose2: channels left out of the blend *)
  ImgCmykComp,  (* cmykdata: CMYK documents from their inks *)
  ImgGradMapFx, (* adjmore: gradient maps drawn by the layer effects' gradient engine *)
  ImgHiPar, ImgFxPrep, (* hifx16: row bands, effects prepared before them *)
  ImgArtboard, (* shapemask: artboards *)
  ImgFrameHook, (* frame12 *)
  ImgLabStore, (* lab12: Lab pixel storage *)
  ImgLabPlane, (* lab13: the layers' own Lab values *)
  ImgLabFx; (* lab14: layer effects in Lab *)

type
  TIntArr = array of Integer;

(* ====================================================================== *)
(* structure                                                               *)
(* ====================================================================== *)

function UnitStart(Doc: TImgDocument; Top: Integer): Integer;
var
  I, D: Integer;
begin
  Result := Top;
  if (Top < 0) or (Top >= Doc.Count) then Exit;
  if not Doc[Top].IsGroup then Exit;
  D := Doc[Top].Depth;
  I := Top - 1;
  while (I >= 0) and (Doc[I].Depth > D) do Dec(I);
  Result := I + 1;
end;

function ParentGroup(Doc: TImgDocument; Index: Integer): Integer;
var
  I, D: Integer;
begin
  Result := -1;
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  D := Doc[Index].Depth;
  if D = 0 then Exit;
  for I := Index + 1 to Doc.Count - 1 do
    if Doc[I].Depth < D then
    begin
      if Doc[I].IsGroup then Result := I;
      Exit;
    end;
end;

(* the top index of the unit directly below the unit starting at S, at depth D *)
function UnitBelow(Doc: TImgDocument; S, D: Integer): Integer;
begin
  Result := S - 1;
  if Result < 0 then Exit;
  if Doc[Result].Depth <> D then Result := -1; (* the bottom of a group *)
end;

function ClipBase(Doc: TImgDocument; Index: Integer): Integer;
var
  T, D: Integer;
begin
  Result := -1;
  if (Index < 0) or (Index >= Doc.Count) or not Doc[Index].Clipped then Exit;
  D := Doc[Index].Depth;
  T := UnitBelow(Doc, UnitStart(Doc, Index), D);
  while T >= 0 do
  begin
    if not Doc[T].Clipped then
    begin
      Result := T;
      Exit;
    end;
    T := UnitBelow(Doc, UnitStart(Doc, T), D);
  end;
end;

function IsHiddenByCollapse(Doc: TImgDocument; Index: Integer): Boolean;
var
  G: Integer;
begin
  Result := False;
  G := ParentGroup(Doc, Index);
  while G >= 0 do
  begin
    if (Doc[G] is TImgGroup) and TImgGroup(Doc[G]).Collapsed then
    begin
      Result := True;
      Exit;
    end;
    G := ParentGroup(Doc, G);
  end;
end;

function UnitBounds(Doc: TImgDocument; Top: Integer): TIntRect;
var
  I: Integer;
  O: TImgObject;
begin
  Result := IntRect(0, 0, 0, 0);
  for I := UnitStart(Doc, Top) to Top do
  begin
    O := Doc[I];
    if O.IsGroup then Continue;
    if O.IsAdjustment then
      Result := UnionIntRect(Result, IntRect(0, 0, Doc.Width, Doc.Height))
    else if (O.Raster.Width > 0) and (O.Raster.Height > 0) then
      Result := UnionIntRect(Result, O.DocRect);
  end;
end;

function GroupCount(Doc: TImgDocument): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].IsGroup then Inc(Result);
end;

(* ====================================================================== *)
(* group commands                                                          *)
(* ====================================================================== *)

function NextGroupName(Doc: TImgDocument): string;
begin
  Result := 'Group ' + IntToStr(GroupCount(Doc) + 1);
end;

function GroupRange(Doc: TImgDocument; Lo, Hi: Integer; const AName: string): Boolean;
var
  I, D: Integer;
  G: TImgGroup;
begin
  Result := False;
  if (Lo < 0) or (Hi >= Doc.Count) or (Lo > Hi) then Exit;
  D := Doc[Hi].Depth;
  for I := Lo to Hi do
    if Doc[I].Depth < D then Exit;
  if Doc[Lo].Depth <> D then
  begin
    (* Lo must start the unit of the first object at depth D above it *)
    I := Lo;
    while (I < Hi) and (Doc[I].Depth <> D) do Inc(I);
    if UnitStart(Doc, I) <> Lo then Exit;
  end;
  if AName <> '' then G := TImgGroup.CreateGroup(AName)
  else G := TImgGroup.CreateGroup(NextGroupName(Doc));
  G.Depth := D;
  for I := Lo to Hi do Doc[I].Depth := Doc[I].Depth + 1;
  (* the bottom unit of a range cannot stay clipped to something outside *)
  if Doc[Lo].Clipped then Doc[Lo].Clipped := False;
  Doc.InsertObjectAt(Hi + 1, G);
  Doc.ActiveIndex := Hi + 1;
  Doc.NormalizeDepths;
  Doc.Changed;
  Result := True;
end;

function GroupActive(Doc: TImgDocument; const AName: string): Boolean;
var
  T: Integer;
begin
  T := Doc.ActiveIndex;
  Result := GroupRange(Doc, UnitStart(Doc, T), T, AName);
end;

function UngroupAt(Doc: TImgDocument; Index: Integer): Boolean;
var
  I, S: Integer;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) or not Doc[Index].IsGroup then Exit;
  S := UnitStart(Doc, Index);
  for I := S to Index - 1 do Doc[I].Depth := Doc[I].Depth - 1;
  Doc.ExtractObjectAt(Index).Free;
  if Doc.Count = 0 then Doc.InsertObjectAt(0, TImgObject.Create('Background', Doc.Width, Doc.Height));
  Doc.ActiveIndex := Min(Max(S, Index - 1), Doc.Count - 1);
  Doc.NormalizeDepths;
  Doc.Changed;
  Result := True;
end;

function NewGroup(Doc: TImgDocument; const AName: string): TImgGroup;
var
  A: Integer;
begin
  if AName <> '' then Result := TImgGroup.CreateGroup(AName)
  else Result := TImgGroup.CreateGroup(NextGroupName(Doc));
  A := Doc.ActiveIndex;
  if (A >= 0) and (A < Doc.Count) then
  begin
    (* inside the active group, at its top; else beside the active object *)
    if Doc[A].IsGroup then Result.Depth := Doc[A].Depth + 1
    else Result.Depth := Doc[A].Depth;
    if Doc[A].IsGroup then
    begin
      Doc.InsertObjectAt(A, Result);
      Doc.ActiveIndex := A;
    end
    else
    begin
      Doc.InsertObjectAt(A + 1, Result);
      Doc.ActiveIndex := A + 1;
    end;
  end
  else
  begin
    Doc.InsertObjectAt(Doc.Count, Result);
    Doc.ActiveIndex := Doc.Count - 1;
  end;
  Doc.NormalizeDepths;
  Doc.Changed;
end;

function DeleteGroup(Doc: TImgDocument; Index: Integer; WithContents: Boolean): Boolean;
var
  S, I: Integer;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) or not Doc[Index].IsGroup then Exit;
  if not WithContents then
  begin
    Result := UngroupAt(Doc, Index);
    Exit;
  end;
  S := UnitStart(Doc, Index);
  if (S = 0) and (Index = Doc.Count - 1) then
  begin
    (* everything goes: keep an empty background *)
    Doc.InsertObjectAt(Doc.Count, TImgObject.Create('Background', Doc.Width, Doc.Height));
  end;
  for I := Index downto S do Doc.ExtractObjectAt(I).Free;
  Doc.ActiveIndex := Min(Max(0, S), Doc.Count - 1);
  Doc.NormalizeDepths;
  Doc.Changed;
  Result := True;
end;

function MoveUnit(Doc: TImgDocument; Top, Before, NewDepth: Integer): Boolean;
var
  S, N, I, Delta, Ins: Integer;
  Items: array of TImgObject;
  WasActive: Boolean;
begin
  Result := False;
  if (Top < 0) or (Top >= Doc.Count) then Exit;
  S := UnitStart(Doc, Top);
  if (Before > S) and (Before <= Top + 1) and (NewDepth = Doc[Top].Depth) then Exit; (* no move *)
  if (Before > S) and (Before <= Top) then Exit; (* into itself *)
  N := Top - S + 1;
  WasActive := (Doc.ActiveIndex >= S) and (Doc.ActiveIndex <= Top);
  Delta := NewDepth - Doc[Top].Depth;
  SetLength(Items, N);
  for I := Top downto S do Items[I - S] := Doc.ExtractObjectAt(I);
  Ins := Before;
  if Ins > Top then Dec(Ins, N);
  if Ins < 0 then Ins := 0;
  if Ins > Doc.Count then Ins := Doc.Count;
  for I := 0 to N - 1 do
  begin
    Items[I].Depth := Max(0, Items[I].Depth + Delta);
    Doc.InsertObjectAt(Ins + I, Items[I]);
  end;
  if WasActive then Doc.ActiveIndex := Ins + N - 1;
  Doc.NormalizeDepths;
  Doc.Changed;
  Result := True;
end;

function MoveIntoGroup(Doc: TImgDocument; Top, G: Integer): Boolean;
begin
  Result := False;
  if (G < 0) or (G >= Doc.Count) or not Doc[G].IsGroup or (Top = G) then Exit;
  (* not into itself or one of its own subgroups *)
  if (G >= UnitStart(Doc, Top)) and (G <= Top) then Exit;
  Result := MoveUnit(Doc, Top, G, Doc[G].Depth + 1);
end;

function MoveOutOfGroup(Doc: TImgDocument; Top: Integer): Boolean;
var
  G: Integer;
begin
  Result := False;
  G := ParentGroup(Doc, Top);
  if G < 0 then Exit;
  Result := MoveUnit(Doc, Top, G + 1, Doc[G].Depth);
end;

(* the top of the unit directly above the unit Top in the same group, or -1 *)
function SiblingAboveTop(Doc: TImgDocument; Top: Integer): Integer;
var
  I, D: Integer;
begin
  Result := -1;
  D := Doc[Top].Depth;
  I := Top + 1;
  if (I >= Doc.Count) or (Doc[I].Depth < D) then Exit;
  while (I < Doc.Count) and (Doc[I].Depth > D) do Inc(I);
  if (I < Doc.Count) and (Doc[I].Depth = D) then Result := I;
end;

(* the lowest index of the unit directly below the unit Top, or -1 *)
function SiblingBelowStart(Doc: TImgDocument; Top: Integer): Integer;
var
  S: Integer;
begin
  Result := -1;
  S := UnitStart(Doc, Top);
  if (S <= 0) or (Doc[S - 1].Depth <> Doc[Top].Depth) then Exit;
  Result := UnitStart(Doc, S - 1);
  if (Result = 0) and (Doc[Top].Depth = 0) and not Doc[0].IsGroup then Result := -1; (* the background *)
end;

function ArrangeStep(Doc: TImgDocument; var Top: Integer; Up: Boolean): Boolean;
var
  T, S, N: Integer;
begin
  Result := False;
  N := Top - UnitStart(Doc, Top) + 1;
  if Up then
  begin
    T := SiblingAboveTop(Doc, Top);
    if T < 0 then Exit;
    Result := MoveUnit(Doc, Top, T + 1, Doc[Top].Depth);
    if Result then Top := T;
  end
  else
  begin
    S := SiblingBelowStart(Doc, Top);
    if S < 0 then Exit;
    Result := MoveUnit(Doc, Top, S, Doc[Top].Depth);
    if Result then Top := S + N - 1;
  end;
end;

function AdjacentGroup(Doc: TImgDocument; Top: Integer): Integer;
var
  S: Integer;
begin
  Result := SiblingAboveTop(Doc, Top);
  if (Result >= 0) and Doc[Result].IsGroup then Exit;
  Result := -1;
  S := UnitStart(Doc, Top);
  if (S > 0) and (Doc[S - 1].Depth = Doc[Top].Depth) and Doc[S - 1].IsGroup then Result := S - 1;
end;

function ArrangeUnit(Doc: TImgDocument; Top: Integer; const Where: string): Boolean;
var
  Up: Boolean;
begin
  Result := False;
  if (Top < 0) or (Top >= Doc.Count) then Exit;
  Up := (Where = 'forward') or (Where = 'front');
  if (Where = 'front') or (Where = 'back') then
  begin
    while ArrangeStep(Doc, Top, Up) do Result := True;
  end
  else
    Result := ArrangeStep(Doc, Top, Up);
end;

procedure OffsetUnit(Doc: TImgDocument; Top, DX, DY: Integer);
var
  I: Integer;
begin
  if (Top < 0) or (Top >= Doc.Count) then Exit;
  for I := UnitStart(Doc, Top) to Top do
  begin
    if Doc[I].LayerMask <> nil then Doc[I].LayerMask.SyncToOwner(Doc[I]);
    Inc(Doc[I].Left, DX);
    Inc(Doc[I].Top, DY);
  end;
end;

function DuplicateUnit(Doc: TImgDocument; Top: Integer): Integer;
var
  S, I, N: Integer;
  C: TImgObject;
begin
  S := UnitStart(Doc, Top);
  N := Top - S + 1;
  for I := 0 to N - 1 do
  begin
    C := Doc[S + I].Clone;
    if I = N - 1 then C.Name := C.Name + ' copy';
    Doc.InsertObjectAt(Top + 1 + I, C);
  end;
  Result := Top + N;
  Doc.ActiveIndex := Result;
  Doc.Changed;
end;

(* ====================================================================== *)
(* several units at once (a multiple selection)                            *)
(* ====================================================================== *)

function IndexOfObj(Doc: TImgDocument; O: TImgObject): Integer;
var
  I: Integer;
begin
  for I := 0 to Doc.Count - 1 do
    if Doc[I] = O then
    begin
      Result := I;
      Exit;
    end;
  Result := -1;
end;

function SelectedUnits(Doc: TImgDocument; const Sel: TObjIndexArray): TObjIndexArray;
var
  Mark: array of Boolean;
  I, N, P: Integer;
  Inside: Boolean;
begin
  SetLength(Mark, Doc.Count);
  for I := 0 to Length(Sel) - 1 do
    if (Sel[I] >= 0) and (Sel[I] < Doc.Count) then Mark[Sel[I]] := True;
  Result := nil;
  SetLength(Result, Doc.Count);
  N := 0;
  for I := Doc.Count - 1 downto 0 do
    if Mark[I] then
    begin
      (* covered by a selected group above it? *)
      Inside := False;
      P := ParentGroup(Doc, I);
      while P >= 0 do
      begin
        if Mark[P] then Inside := True;
        P := ParentGroup(Doc, P);
      end;
      if Inside then Continue;
      Result[N] := I;
      Inc(N);
    end;
  SetLength(Result, N);
end;

function UnitRefs(Doc: TImgDocument; const Tops: TObjIndexArray): TList;
var
  I: Integer;
begin
  Result := TList.Create;
  for I := 0 to Length(Tops) - 1 do Result.Add(Doc[Tops[I]]);
end;

function ActiveObject(Doc: TImgDocument): TImgObject;
begin
  Result := nil;
  if (Doc.ActiveIndex >= 0) and (Doc.ActiveIndex < Doc.Count) then Result := Doc[Doc.ActiveIndex];
end;

procedure RestoreActive(Doc: TImgDocument; O: TImgObject);
var
  I: Integer;
begin
  if O = nil then Exit;
  I := IndexOfObj(Doc, O);
  if I >= 0 then Doc.ActiveIndex := I;
end;

(* moves the units Refs[1..] directly below Refs[0], at Refs[0]'s depth *)
procedure GatherUnits(Doc: TImgDocument; Refs: TList);
var
  I, Prev, Cur, D: Integer;
begin
  D := TImgObject(Refs[0]).Depth;
  for I := 1 to Refs.Count - 1 do
  begin
    Prev := IndexOfObj(Doc, TImgObject(Refs[I - 1]));
    Cur := IndexOfObj(Doc, TImgObject(Refs[I]));
    MoveUnit(Doc, Cur, UnitStart(Doc, Prev), D);
  end;
end;

function GroupUnits(Doc: TImgDocument; const Sel: TObjIndexArray; const AName: string): Boolean;
var
  Tops: TObjIndexArray;
  Refs: TList;
  Hi, Lo: Integer;
  ActiveObj: TImgObject;
begin
  Result := False;
  Tops := SelectedUnits(Doc, Sel);
  if Length(Tops) = 0 then Exit;
  Refs := UnitRefs(Doc, Tops);
  try
    ActiveObj := ActiveObject(Doc);
    GatherUnits(Doc, Refs);
    Hi := IndexOfObj(Doc, TImgObject(Refs[0]));
    Lo := UnitStart(Doc, IndexOfObj(Doc, TImgObject(Refs[Refs.Count - 1])));
    Result := GroupRange(Doc, Lo, Hi, AName);
    if not Result then RestoreActive(Doc, ActiveObj);
  finally
    Refs.Free;
  end;
end;

function DeleteUnits(Doc: TImgDocument; const Sel: TObjIndexArray): Boolean;
var
  Tops: TObjIndexArray;
  I, N, T, Lowest: Integer;
begin
  Result := False;
  Tops := SelectedUnits(Doc, Sel);
  if Length(Tops) = 0 then Exit;
  N := 0;
  for I := 0 to Length(Tops) - 1 do Inc(N, Tops[I] - UnitStart(Doc, Tops[I]) + 1);
  if N >= Doc.Count then Exit;
  Lowest := Doc.Count;
  (* topmost first: deleting a unit does not move the ones below it *)
  for I := 0 to Length(Tops) - 1 do
  begin
    T := Tops[I];
    Lowest := UnitStart(Doc, T);
    if Doc[T].IsGroup then DeleteGroup(Doc, T, True)
    else Doc.DeleteObject(T);
  end;
  Doc.ActiveIndex := EnsureRange(Lowest - 1, 0, Doc.Count - 1);
  Doc.NormalizeDepths;
  Doc.Changed;
  Result := True;
end;

function DuplicateUnits(Doc: TImgDocument; const Sel: TObjIndexArray): TObjIndexArray;
var
  Tops: TObjIndexArray;
  Refs, Copies: TList;
  I, T: Integer;
begin
  Tops := SelectedUnits(Doc, Sel);
  Result := nil;
  if Length(Tops) = 0 then Exit;
  Refs := UnitRefs(Doc, Tops);
  Copies := TList.Create;
  try
    for I := 0 to Refs.Count - 1 do
    begin
      T := DuplicateUnit(Doc, IndexOfObj(Doc, TImgObject(Refs[I])));
      if T >= 0 then Copies.Add(Doc[T]);
    end;
    SetLength(Result, Copies.Count);
    for I := 0 to Copies.Count - 1 do Result[I] := IndexOfObj(Doc, TImgObject(Copies[I]));
    if Length(Result) > 0 then Doc.ActiveIndex := Result[0];
  finally
    Refs.Free;
    Copies.Free;
  end;
end;

function MergeUnits(Doc: TImgDocument; const Sel: TObjIndexArray): Boolean;
var
  Tops: TObjIndexArray;
  Name: string;
  G: Integer;
begin
  Result := False;
  Tops := SelectedUnits(Doc, Sel);
  if Length(Tops) < 2 then Exit;
  Name := Doc[Tops[0]].Name;
  if not GroupUnits(Doc, Tops, Name) then Exit;
  G := Doc.ActiveIndex;
  (* the units composited onto what is below them, as they look: the
     new group passes through and the merged object is Normal *)
  Doc[G].BlendMode := bmPassThrough;
  Result := MergeGroup(Doc, G);
end;

function MoveUnitsIntoGroup(Doc: TImgDocument; const Sel: TObjIndexArray; G: Integer): Boolean;
var
  Tops: TObjIndexArray;
  Refs: TList;
  I: Integer;
  GO, ActiveObj: TImgObject;
begin
  Result := False;
  if (G < 0) or (G >= Doc.Count) or not Doc[G].IsGroup then Exit;
  Tops := SelectedUnits(Doc, Sel);
  Refs := UnitRefs(Doc, Tops);
  try
    GO := Doc[G];
    ActiveObj := ActiveObject(Doc);
    (* bottom first, each to the top of the group: the order is kept *)
    for I := Refs.Count - 1 downto 0 do
      if MoveIntoGroup(Doc, IndexOfObj(Doc, TImgObject(Refs[I])), IndexOfObj(Doc, GO)) then
        Result := True;
    RestoreActive(Doc, ActiveObj);
  finally
    Refs.Free;
  end;
end;

function MoveUnits(Doc: TImgDocument; const Sel: TObjIndexArray; Before, NewDepth: Integer): Boolean;
var
  Tops: TObjIndexArray;
  Refs: TList;
  I, A: Integer;
  Anchor, ActiveObj: TImgObject;
begin
  Result := False;
  Tops := SelectedUnits(Doc, Sel);
  if Length(Tops) = 0 then Exit;
  (* not into one of the moving units *)
  for I := 0 to Length(Tops) - 1 do
    if (Before > UnitStart(Doc, Tops[I])) and (Before <= Tops[I]) then Exit;
  Refs := UnitRefs(Doc, Tops);
  try
    ActiveObj := ActiveObject(Doc);
    (* the object that ends up directly above the moved block *)
    Anchor := nil;
    if (Before >= 0) and (Before < Doc.Count) then Anchor := Doc[Before];
    for I := 0 to Refs.Count - 1 do
    begin
      if I = 0 then
      begin
        if Anchor = nil then A := Doc.Count
        else A := IndexOfObj(Doc, Anchor);
      end
      else
        A := UnitStart(Doc, IndexOfObj(Doc, TImgObject(Refs[I - 1])));
      if MoveUnit(Doc, IndexOfObj(Doc, TImgObject(Refs[I])), A, NewDepth) then Result := True;
    end;
    RestoreActive(Doc, ActiveObj);
  finally
    Refs.Free;
  end;
end;

function ParseObjectList(Doc: TImgDocument; const S: string): TObjIndexArray;
var
  I, J, K, N, P: Integer;
  Rest, T: string;
begin
  Result := nil;
  N := 0;
  Rest := S;
  while Rest <> '' do
  begin
    P := Pos(',', Rest);
    if P = 0 then
    begin
      T := Trim(Rest);
      Rest := '';
    end
    else
    begin
      T := Trim(Copy(Rest, 1, P - 1));
      Rest := Copy(Rest, P + 1, MaxInt);
    end;
    if T = '' then Continue;
    K := -1;
    if TryStrToInt(T, J) then
    begin
      if (J >= 0) and (J < Doc.Count) then K := J;
    end
    else
      for I := Doc.Count - 1 downto 0 do
        if SameText(Doc[I].Name, T) then
        begin
          K := I;
          Break;
        end;
    if K < 0 then raise Exception.CreateFmt('There is no object "%s"', [T]);
    SetLength(Result, N + 1);
    Result[N] := K;
    Inc(N);
  end;
end;

(* ====================================================================== *)
(* clipping and masks                                                      *)
(* ====================================================================== *)

function SetClipped(Doc: TImgDocument; Index: Integer; Value: Boolean): Boolean;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  if Doc[Index].Clipped = Value then Exit;
  (* the bottom object of a level has nothing to clip to *)
  if Value and (UnitBelow(Doc, UnitStart(Doc, Index), Doc[Index].Depth) < 0) then Exit;
  Doc[Index].Clipped := Value;
  Doc.Changed;
  Result := True;
end;

function MakeLayerMask(const Values: TBytes; const R: TIntRect; DefaultColor: Byte): TLayerMask;
var
  X, Y, W, H: Integer;
  P: PPixel;
  V: Byte;
begin
  W := Max(0, RectWidth(R));
  H := Max(0, RectHeight(R));
  Result := TLayerMask.CreateMask(W, H, DefaultColor);
  Result.Left := R.Left;
  Result.Top := R.Top;
  if Length(Values) < W * H then Exit;
  for Y := 0 to H - 1 do
  begin
    P := Result.Raster.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      V := Values[Y * W + X];
      P^ := MakePixel(V, V, V, 255);
      Inc(P);
    end;
  end;
end;

function LayerMaskValues(M: TLayerMask; const R: TIntRect): TBytes;
var
  X, Y, W: Integer;
begin
  W := RectWidth(R);
  Result := nil;
  SetLength(Result, Max(0, W * RectHeight(R)));
  for Y := R.Top to R.Bottom - 1 do
    for X := R.Left to R.Right - 1 do
      Result[(Y - R.Top) * W + X - R.Left] := M.ValueAt(X, Y);
end;

function AddLayerMask(Doc: TImgDocument; Index: Integer; Init: TMaskInit): Boolean;
var
  O: TImgObject;
  M: TLayerMask;
  X, Y: Integer;
  V: Byte;
  HasSel: Boolean;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  O := Doc[Index];
  if O.IsAdjustment or (O.LayerMask <> nil) then Exit; (* adjustments have their own *)
  if Init = miHideAll then V := 0 else V := 255;
  M := TLayerMask.CreateMask(Doc.Width, Doc.Height, V);
  HasSel := Doc.HasSelection;
  if (Init in [miFromSelection, miHideSelection]) and HasSel then
    for Y := 0 to Doc.Height - 1 do
      for X := 0 to Doc.Width - 1 do
      begin
        V := Doc.SelectionAt(X, Y);
        if Init = miHideSelection then V := 255 - V;
        M.Raster.PixelPtr(X, Y)^ := MakePixel(V, V, V, 255);
      end;
  M.Name := O.Name + ' mask';
  M.OwnerLeft := O.Left;
  M.OwnerTop := O.Top;
  O.LayerMask := M;
  Doc.Changed;
  Result := True;
end;

function DeleteLayerMask(Doc: TImgDocument; Index: Integer): Boolean;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) or (Doc[Index].LayerMask = nil) then Exit;
  FreeAndNil(Doc[Index].LayerMask);
  Doc.MaskView := False;
  Doc.Changed;
  Result := True;
end;

function ApplyLayerMask(Doc: TImgDocument; Index: Integer): Boolean;
var
  O: TImgObject;
  X, Y, V: Integer;
  P: PPixel;
  H: Pointer;
  W: PWord;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  O := Doc[Index];
  if (O.LayerMask = nil) or O.IsGroup then Exit;
  O.LayerMask.SyncToOwner(O);
  (* 16 bits: the full-precision alpha (B, G, R, A words) is masked too and
     the 8-bit alpha is taken from it, so the two stay in step *)
  H := nil;
  if (O.Hi <> nil) and (O.Hi.HiWidth = O.Raster.Width) and (O.Hi.HiHeight = O.Raster.Height) and
    (O.Hi.DataBytes = Int64(O.Raster.Width) * O.Raster.Height * 8) then
    H := O.Hi.DataPtr;
  if O.LayerMask.Enabled then
    for Y := 0 to O.Raster.Height - 1 do
    begin
      P := O.Raster.PixelPtr(0, Y);
      for X := 0 to O.Raster.Width - 1 do
      begin
        V := O.LayerMask.ValueAt(X + O.Left, Y + O.Top);
        if H <> nil then
        begin
          W := PWord(PAnsiChar(H) + (Int64(Y) * O.Raster.Width + X) * 8 + 6);
          W^ := (Cardinal(W^) * Cardinal(V) + 127) div 255;
          P^.A := (Cardinal(W^) * 255 + 32767) div 65535;
        end
        else
          P^.A := (P^.A * V + 127) div 255;
        Inc(P);
      end;
    end;
  FreeAndNil(O.LayerMask);
  Doc.MaskView := False;
  Doc.Changed;
  Result := True;
end;

function SetMaskEnabled(Doc: TImgDocument; Index: Integer; Value: Boolean): Boolean;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) or (Doc[Index].LayerMask = nil) then Exit;
  if Doc[Index].LayerMask.Enabled = Value then Exit;
  Doc[Index].LayerMask.Enabled := Value;
  Doc.Changed;
  Result := True;
end;

function SetMaskLinked(Doc: TImgDocument; Index: Integer; Value: Boolean): Boolean;
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) or (Doc[Index].LayerMask = nil) then Exit;
  Doc[Index].LayerMask.SyncToOwner(Doc[Index]);
  if Doc[Index].LayerMask.Linked = Value then Exit;
  Doc[Index].LayerMask.Linked := Value;
  Doc.Changed;
  Result := True;
end;

procedure ExpandMaskToDocument(Doc: TImgDocument; M: TLayerMask);
var
  R, Full: TIntRect;
  Tmp: TRaster;
begin
  Full := IntRect(0, 0, Doc.Width, Doc.Height);
  R := UnionIntRect(M.DocRect, Full);
  if (R.Left = M.Left) and (R.Top = M.Top) and (RectWidth(R) = M.Raster.Width) and
    (RectHeight(R) = M.Raster.Height) then Exit;
  Tmp := TRaster.Create(RectWidth(R), RectHeight(R),
    MakePixel(M.DefaultColor, M.DefaultColor, M.DefaultColor, 255));
  try
    Tmp.CopyRect(M.Raster, M.Raster.BoundsRect, M.Left - R.Left, M.Top - R.Top);
    M.Raster.Assign(Tmp);
  finally
    Tmp.Free;
  end;
  M.Left := R.Left;
  M.Top := R.Top;
end;

procedure MaskToSelection(Doc: TImgDocument; Index: Integer);
var
  X, Y: Integer;
  M: TLayerMask;
begin
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  M := Doc[Index].LayerMask;
  if M = nil then Exit;
  M.SyncToOwner(Doc[Index]);
  for Y := 0 to Doc.Height - 1 do
    for X := 0 to Doc.Width - 1 do
      Doc.Mask[X, Y] := M.ValueAt(X, Y);
  Doc.Changed;
end;

(* ====================================================================== *)
(* compositing                                                             *)
(* ====================================================================== *)

type
  TCtx = record
    Doc: TImgDocument;
    CR: TIntRect;  (* the document area the buffers cover *)
    (* ---- blendopt ---- knockout backdrops (ImgBlendOpts): shallow = KoSh
       (its pixel (0,0) at document KoShL, KoShT) or else KoShObj's pixels;
       deep = KoDeepObj's pixels; nil = transparent *)
    KoSh: TRaster;
    KoShL, KoShT: Integer;
    KoShObj, KoDeepObj: TImgObject;
    WsFill: TWsFill; (* a CMYK document's fill opacity, while one object blends *)
    (* ---- end blendopt ---- *)
    (* ---- hifx16 ---- effects prepared before the bands (ImgFxPrep: a
       PFxJobs, or nil); while one is being prepared, its object (else -1) *)
    FxPre: Pointer;
    FxCap: Integer;
    (* ---- end hifx16 ---- *)
    (* ---- compose2 ---- the object drawn as if in Normal mode (its
       backdrop-less half of a special fill, ImgChanBlend), or -1 *)
    NormalK: Integer;
    (* ---- end compose2 ---- *)
    LabBuf: Boolean; (* lab12: the buffers hold Lab (ImgLabStore) *)
    (* ---- prec14 ---- TruncBuf: a buffer taken as opaque for clipped
       layers (a clipping group's seed), whose real alpha is TruncA's (same
       size); where that is below 255 BlendLayer keeps the truncating mix *)
    TruncBuf, TruncA: TRaster;
    (* ---- end prec14 ---- *)
    (* ---- comp15 ---- a special-Fill source: FillOrig the layer's own
       pixels (aligned with the neutralised source), FillB its fill byte,
       FillShapes: "transparency shapes layer" (else the pixels' alpha
       fades with the fill) *)
    FillOrig: TRaster;
    FillB: Integer;
    FillShapes: Boolean;
    (* ClipRule: how Normal clips store their premultiplied mix over the
       base's half-transparent pixels (Comp15ClipRule) *)
    ClipRule: Integer;
    (* ---- end comp15 ---- *)
    LabFx: TLabFxSet; (* lab14: effects prepared in Lab (ImgLabFx), or nil *)
    (* ---- comp16 ---- KoDp: the deep knockout backdrop as a buffer (its
       pixel (0,0) at document KoDpL, KoDpT), or nil: KoDeepObj's pixels.
       Set for the layers clipped to a base whose clipped layers blend as a
       group: their knockouts reveal the base (ClipFloorCtx) *)
    KoDp: TRaster;
    KoDpL, KoDpT: Integer;
    (* ---- end comp16 ---- *)
  end;
  PCtx = ^TCtx; (* hifx16 *)

procedure RenderLevel(const C: TCtx; First, Last, Depth: Integer; Buf: TRaster); forward;

function MaskOn(O: TImgObject): TLayerMask;
begin
  Result := O.LayerMask;
  if (Result <> nil) and not Result.Enabled then Result := nil;
  if (Result <> nil) and O.IsAdjustment then Result := nil;
  if Result <> nil then Result.SyncToOwner(O);
  (* ---- vecshape ---- the vector mask multiplies in *)
  if O.VecShape <> nil then Result := VecMaskOn(O, Result);
  (* ---- end vecshape ---- *)
  Result := MaskFxOn(O, Result); (* maskfeather: density and feather *)
end;

(* text gamma: Src over Dst with the coverage mixed in gamma space *)
procedure GammaMixPixel(var Dst: TPixel; const Src: TPixel; Cov: Integer; G: Single);
var
  WS, WD, WO: Double;

  function Ch(D, S: Byte): Byte;
  begin
    Ch := ClampF255(255 * Power((Power(S / 255, G) * WS + Power(D / 255, G) * WD) / WO, 1 / G));
  end;

begin
  WS := Src.A * Cov / (255.0 * 255.0);
  if WS <= 0 then Exit;
  if (WS >= 1) or (Dst.A = 0) then
  begin
    BlendPixel(Dst, Src, bmNormal, Cov);
    Exit;
  end;
  WD := Dst.A / 255 * (1 - WS);
  WO := WS + WD;
  Dst.R := Ch(Dst.R, Src.R);
  Dst.G := Ch(Dst.G, Src.G);
  Dst.B := Ch(Dst.B, Src.B);
  Dst.A := Clamp255(Round(WO * 255));
end;

(* blends Src (its pixel (0,0) at document SrcL, SrcT) onto Buf; Gamma > 0
   (and not 1): a text object's coverage mixed in gamma space; a Lab
   document mixes Normal pixels in Lab *)
procedure BlendLayer(const C: TCtx; Buf, Src: TRaster; SrcL, SrcT: Integer;
  Mode: TBlendMode; Opacity: Byte; M: TLayerMask; Gamma: Single = 0);
var
  R: TIntRect;
  X, Y, Cov: Integer;
  S, D: PPixel;
  Special: Integer; (* 0 plain, 1 text gamma, 2 Lab, 3 working space *)
  Ws: TWsBlender; (* labmix *)
  TA: PPixel; (* prec14 *)
  S0: PPixel; (* comp15 *)
begin
  if Opacity = 0 then Exit;
  Special := 0;
  if (Mode = bmNormal) or (Mode = bmPassThrough) then
  begin
    if (Gamma > 0) and (Abs(Gamma - 1) > 0.001) then Special := 1
    else if C.Doc.LabBlend then Special := 2;
  end;
  (* ---- labmix ---- the document's working space (ImgWorkSpace) *)
  Ws := nil;
  if Special = 0 then
  begin
    Ws := WsBlenderFor(C.Doc, Mode);
    if Ws <> nil then Special := 3;
  end;
  (* ---- end labmix ---- *)
  R := IntersectIntRect(C.CR, IntRect(SrcL, SrcT, SrcL + Src.Width, SrcT + Src.Height));
  if RectIsEmpty(R) then Exit;
  for Y := R.Top to R.Bottom - 1 do
  begin
    S := Src.PixelPtr(R.Left - SrcL, Y - SrcT);
    D := Buf.PixelPtr(R.Left - C.CR.Left, Y - C.CR.Top);
    (* ---- prec14 ---- *)
    if (Buf = C.TruncBuf) and (C.TruncA <> nil) then TA := C.TruncA.PixelPtr(R.Left - C.CR.Left, Y - C.CR.Top)
    else TA := nil;
    (* ---- end prec14 ---- *)
    if C.FillOrig <> nil then S0 := C.FillOrig.PixelPtr(R.Left - SrcL, Y - SrcT) else S0 := nil; (* comp15 *)
    for X := R.Left to R.Right - 1 do
    begin
      if S^.A <> 0 then
      begin
        if M = nil then Cov := Opacity
        else Cov := (Opacity * M.ValueAt(X, Y) + 127) div 255;
        if Cov > 0 then
          case Special of
            1: GammaMixPixel(D^, S^, Cov, Gamma);
            2: PsdLabMixPixel(D^, S^, Cov);
            3: if C.WsFill.Use then WsFillBlend8(Ws, C.WsFill, D^, S^, Mode, Cov) (* blendopt *)
               else Ws.Blend8(D^, S^, Mode, Cov); (* labmix *)
          else
            (* ---- prec14 ---- *)
            (* ---- comp15 ---- a clip over a base that is not opaque mixes
               premultiplied by the base's alpha (ImgComp15) *)
            if C.Doc.BlendTrunc8 then BlendPixelTruncAt(D^, S^, Mode, Cov, X, Y)
            else if (TA <> nil) and (TA^.A < 255) then
            begin
              if (TA^.A = 0) or (Mode = bmDissolve) then BlendPixelTruncAt(D^, S^, Mode, Cov, X, Y)
              (* a Normal clip with a layer mask truncates (fitted on
                 clipping-order/smart-partial-both, the corpus's only
                 such file; a smart-object base fits it as well) *)
              else if (M <> nil) and (Mode = bmNormal) then BlendPixelTruncAt(D^, S^, Mode, Cov, X, Y)
              else if (C.ClipRule = 1) and (Mode = bmNormal) and (S0 = nil) then BlendPixelLayerAt(D^, S^, Mode, Cov, X, Y)
              else if S0 = nil then Comp15BlendClip(D^, S^, Mode, Cov, TA^.A, nil, 0, C.ClipRule = 2)
              else if C.FillShapes then Comp15BlendClip(D^, S^, Mode, Cov, TA^.A, S0, C.FillB)
              else Comp15BlendClip(D^, S^, Mode, Cov, TA^.A, S0, (C.FillB * S0^.A + 127) div 255);
            end
            else if S0 <> nil then
            begin
              if C.FillShapes then Comp15BlendFill(D^, S^, S0^, Mode, Cov, C.FillB)
              else Comp15BlendFill(D^, S^, S0^, Mode, Cov, (C.FillB * S0^.A + 127) div 255);
            end
            else
            (* ---- end comp15 ---- *)
            (* ---- end prec14 ---- *)
            BlendPixelLayerAt(D^, S^, Mode, Cov, X, Y); (* prec14: was BlendPixelAt *)
          end;
      end;
      Inc(S);
      Inc(D);
      if TA <> nil then Inc(TA); (* prec14 *)
      if S0 <> nil then Inc(S0); (* comp15 *)
    end;
  end;
end;

(* Buf := Buf mixed with T by the group's opacity and mask (premultiplied) *)
procedure MixPassThrough(const C: TCtx; Buf, T: TRaster; Opacity: Byte; M: TLayerMask);
var
  X, Y, K, Ab, At, A: Integer;
  B, P: PPixel;
  Mf, Wb, Wt: Double;
  Ws: TWsBlender; (* labmix *)
begin
  if (Opacity = 255) and (M = nil) then
  begin
    Buf.Assign(T);
    Exit;
  end;
  (* ---- labmix ---- mixed in the document's working space *)
  Ws := WsMixerFor(C.Doc);
  if Ws <> nil then
  begin
    for Y := 0 to Buf.Height - 1 do
    begin
      B := Buf.PixelPtr(0, Y);
      P := T.PixelPtr(0, Y);
      for X := 0 to Buf.Width - 1 do
      begin
        if M = nil then K := Opacity
        else K := (Opacity * M.ValueAt(X + C.CR.Left, Y + C.CR.Top) + 127) div 255;
        Ws.Mix8(B^, P^, K / 255);
        Inc(B);
        Inc(P);
      end;
    end;
    Exit;
  end;
  (* ---- end labmix ---- *)
  for Y := 0 to Buf.Height - 1 do
  begin
    B := Buf.PixelPtr(0, Y);
    P := T.PixelPtr(0, Y);
    for X := 0 to Buf.Width - 1 do
    begin
      if M = nil then K := Opacity
      else K := (Opacity * M.ValueAt(X + C.CR.Left, Y + C.CR.Top) + 127) div 255;
      if K = 255 then B^ := P^
      else if K > 0 then
      begin
        Mf := K / 255;
        Ab := B^.A;
        At := P^.A;
        Wb := Ab * (1 - Mf);
        Wt := At * Mf;
        A := Round(Wb + Wt);
        if Wb + Wt > 0 then
        begin
          B^.R := ClampF255((B^.R * Wb + P^.R * Wt) / (Wb + Wt));
          B^.G := ClampF255((B^.G * Wb + P^.G * Wt) / (Wb + Wt));
          B^.B := ClampF255((B^.B * Wb + P^.B * Wt) / (Wb + Wt));
        end;
        B^.A := Clamp255(A);
      end;
      Inc(B);
      Inc(P);
    end;
  end;
end;

(* the gamma a text object's coverage is mixed with (0 = plain) *)
function ObjGamma(const C: TCtx; O: TImgObject): Single;
begin
  Result := 0;
  if O.TextGammaBlend and (C.Doc.TextGamma > 0) then Result := C.Doc.TextGamma;
end;

function NewBuf(const C: TCtx): TRaster;
begin
  Result := TRaster.Create(RectWidth(C.CR), RectHeight(C.CR));
end;

procedure DrawUnit(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster); forward;

(* ---- blendopt ---- Advanced Blending (ImgBlendOpts) *)
procedure InitKnock(var C: TCtx);
begin
  C.KoSh := nil;
  C.KoShL := 0;
  C.KoShT := 0;
  C.KoDeepObj := KnockBackground(C.Doc);
  C.KoShObj := C.KoDeepObj; (* the top level: shallow = deep *)
  C.WsFill.Use := False;
  C.FxPre := nil; (* hifx16 *)
  C.FxCap := -1; (* hifx16 *)
  C.NormalK := -1; (* compose2 *)
  C.LabBuf := False; (* lab12 *)
  C.TruncBuf := nil; (* prec14 *)
  C.TruncA := nil; (* prec14 *)
  C.FillOrig := nil; (* comp15 *)
  C.ClipRule := 0; (* comp15 *)
  C.LabFx := nil; (* lab14 *)
  C.KoDp := nil; (* comp16 *)
end;

(* the context for the children Doc[S..K - 1] of a group: where their
   knockouts reach (Own: a copy of Buf to free afterwards, or nil) *)
function ChildCtx(const C: TCtx; S, K: Integer; Isolated: Boolean; Buf: TRaster;
  out Own: TRaster): TCtx;
begin
  Result := C;
  Own := nil;
  if not RangeHasKnockout(C.Doc, S, K - 1) then Exit;
  if Isolated then
  begin
    Result.KoSh := nil;
    Result.KoShObj := nil;
    Result.KoDeepObj := nil;
    Result.KoDp := nil; (* comp16 *)
  end
  else
  begin
    Own := Buf.Clone;
    Result.KoSh := Own;
    Result.KoShL := C.CR.Left;
    Result.KoShT := C.CR.Top;
    Result.KoShObj := nil;
  end;
end;

(* ---- comp16 ---- "Blend clipped layers as group" off (as
   ImgCmykComp.ClipsBlendOff) *)
function ClipsBlendSeparately(O: TImgObject): Boolean;
begin
  Result := (ObjFx(O) <> nil) and ObjFx(O).ClipsOver and not O.IsAdjustment;
end;

(* the context for the layers ClipS..ClipK clipped to O
   (Seed: the base's colour taken as opaque, covering C.CR). With "Blend
   clipped layers as group" on, their knockouts, shallow and deep, reveal
   the clipping base (Floor: a copy of Seed to free afterwards), never what
   is below the clipping group, and do not widen the base's transparency
   (its alpha goes back on afterwards). Photoshop's rule as Patchy (MIT;
   docs/blend-modes-groups.md, "Knockout transparency", COM captures;
   compositor_knockout_clipped_member_reveals_base) pins it, as
   ImgCmykComp.ClipFloorJob does on the inks. With the option off they
   knock out to the real backdrop (unchanged). *)
function ClipFloorCtx(const C: TCtx; O: TImgObject; const ClipS, ClipK: TIntArr; NClips: Integer;
  Seed: TRaster; out Floor: TRaster): TCtx;
begin
  Result := C;
  Floor := nil;
  if (NClips = 0) or (Seed = nil) or ClipsBlendSeparately(O) or
    not RangeHasKnockout(C.Doc, ClipS[0], ClipK[NClips - 1]) then Exit;
  Floor := Seed.Clone;
  Result.KoSh := Floor;
  Result.KoShL := C.CR.Left;
  Result.KoShT := C.CR.Top;
  Result.KoShObj := nil;
  Result.KoDp := Floor;
  Result.KoDpL := C.CR.Left;
  Result.KoDpT := C.CR.Top;
  Result.KoDeepObj := nil;
end;
(* ---- end comp16 ---- *)

(* ---- comp15 ---- O is drawn with a special Fill (ImgBlendOpts.FillSource8) *)
function Comp15ClipRule(O: TImgObject; Mode: TBlendMode): Integer;
var
  Fx: TLayerFx;
begin
  (* 0: the straight colour nearest the straight mix among those that
     stand for the premultiplied result (clipping-mask2; storing round(P
     255 / a) there loses the clips' colour under the adjustment clip) *)
  Result := 0;
  Fx := ObjFx(O);
  if (Fx = nil) or (Fx.FillOpacity >= 255) or O.IsAdjustment or not FillIsSpecial(Mode) then Exit;
  (* a special-Fill base (fitted on the fill-scaled-blend baseclip files):
     1 the straight mix; 2, with "Transparency shapes layer" off and a
     black neutral colour (Linear / Color Dodge), round(P 255 / a) *)
  if not Fx.TransShapes and (FillNeutral(Mode) = 0) then Result := 2
  else Result := 1;
end;
(* ---- end comp15 ---- *)

(* O's own colour Src blended with its fill opacity *)
procedure DrawFilled(const C: TCtx; O: TImgObject; Buf, Src: TRaster; SrcL, SrcT: Integer;
  Mode: TBlendMode; Opacity: Byte; M: TLayerMask; Gamma: Single);
var
  F: TRaster;
  Op: Byte;
  FC: TCtx;
begin
  FC := C;
  FC.WsFill := WsFillFor(C.Doc, O, Mode);
  if FC.WsFill.Use then
  begin
    BlendLayer(FC, Buf, Src, SrcL, SrcT, Mode, Opacity, M, Gamma);
    Exit;
  end;
  Op := Opacity;
  F := FillSource8(O, Src, Mode, Op);
  try
    (* ---- comp15 ---- the light modes and Burn / Dodge fade their own terms *)
    if (F <> nil) and Comp15FillKernel(Mode) and (ObjFx(O) <> nil) then
    begin
      FC.FillOrig := Src;
      FC.FillB := ObjFx(O).FillOpacity;
      FC.FillShapes := ObjFx(O).TransShapes;
      BlendLayer(FC, Buf, F, SrcL, SrcT, Mode, Op, M, Gamma);
    end
    else
    (* ---- end comp15 ---- *)
    if F <> nil then BlendLayer(C, Buf, F, SrcL, SrcT, Mode, Op, M, Gamma)
    else BlendLayer(C, Buf, Src, SrcL, SrcT, Mode, Op, M, Gamma);
  finally
    F.Free;
  end;
end;

(* O knocks out: blended (as opaque, with its fill) onto the knockout
   backdrop, which then replaces Buf by O's alpha, opacity and mask *)
procedure DrawKnockout(const C: TCtx; O: TImgObject; Buf, Src: TRaster; SrcL, SrcT: Integer;
  Mode: TBlendMode; Gamma: Single);
var
  X, F: TRaster;
  Op: Byte;
  FC: TCtx; (* comp15 *)
begin
  if Mode = bmPassThrough then Mode := bmNormal;
  X := NewBuf(C);
  F := nil;
  try
    if ObjKnockout(O) = KnockShallow then KnockBackdrop8(X, C.CR, C.KoSh, C.KoShL, C.KoShT, C.KoShObj)
    else KnockBackdrop8(X, C.CR, C.KoDp, C.KoDpL, C.KoDpT, C.KoDeepObj); (* comp16: KoDp *)
    Op := 255;
    F := FillSource8(O, Src, Mode, Op);
    (* ---- comp15 ---- the light modes and Burn / Dodge fade their own
       terms (the knocked-out layer counts as opaque) *)
    if (F <> nil) and Comp15FillKernel(Mode) and (ObjFx(O) <> nil) then
    begin
      OpaqueRaster8(F);
      FC := C;
      FC.FillOrig := Src.Clone;
      try
        OpaqueRaster8(FC.FillOrig);
        FC.FillB := ObjFx(O).FillOpacity;
        FC.FillShapes := True;
        BlendLayer(FC, X, F, SrcL, SrcT, Mode, Op, nil, Gamma);
      finally
        FC.FillOrig.Free;
      end;
    end
    else
    begin
    (* ---- end comp15 ---- *)
    if F = nil then F := Src.Clone;
    OpaqueRaster8(F);
    BlendLayer(C, X, F, SrcL, SrcT, Mode, Op, nil, Gamma);
    end; (* comp15 *)
    MixShape8(Buf, X, C.CR, Src, SrcL, SrcT, O.Opacity, MaskOn(O));
  finally
    X.Free;
    F.Free;
  end;
end;

(* O's own colour or composite Src, its fill and knockout *)
procedure DrawOwn(const C: TCtx; O: TImgObject; Buf, Src: TRaster; SrcL, SrcT: Integer;
  Mode: TBlendMode; Gamma: Single);
begin
  if ObjKnockout(O) <> KnockNone then DrawKnockout(C, O, Buf, Src, SrcL, SrcT, Mode, Gamma)
  else DrawFilled(C, O, Buf, Src, SrcL, SrcT, Mode, O.Opacity, MaskOn(O), Gamma);
end;
(* ---- end blendopt ---- *)

(* ---- fxpsd ----
   an object with layer effects: what goes below it onto Buf, its pixels with
   fill opacity and the interior effects in them blended with its mode,
   opacity and mask, then interior effects that go over the backdrop *)
(* ---- hifx16 ---- effects prepared before the bands (ImgFxPrep; as in
   ImgLayersHi) *)
var
  GFxLock: TMultiReadExclusiveWriteSynchronizer;

(* the prepared effects of Doc[K] in a band, or nil *)
function FxEntry(const C: TCtx; K: Integer): TLayerFxPass;
begin
  Result := nil;
  if (C.FxPre <> nil) and (C.FxCap < 0) then Result := PFxJobs(C.FxPre)^.Items[K];
end;

(* True while the effects of O are being prepared *)
function FxCapturing(const C: TCtx; O: TImgObject): Boolean;
begin
  Result := (C.FxPre <> nil) and (C.FxCap >= 0) and (C.Doc[C.FxCap] = O);
end;

procedure FxStore(const C: TCtx; P: TLayerFxPass);
begin
  PFxJobs(C.FxPre)^.Items[C.FxCap].Free;
  PFxJobs(C.FxPre)^.Items[C.FxCap] := P;
end;

(* in a band: an object met without prepared effects (not expected) *)
function FxMiss(const C: TCtx): Boolean;
begin
  Result := (C.FxPre <> nil) and (C.FxCap < 0);
  if Result then
  begin
    GFxLock.BeginWrite;
    Inc(HiFxMisses);
  end;
end;

(* ---- comp13 ---- an object in a mode other than Normal and its outer
   effects add up against the backdrop they both met (ImgComp13): Buf
   holds Snap with the outer effects painted; the object is blended onto
   Snap on its own and the two changes are summed where the backdrop is
   opaque (elsewhere the object goes over the effects as before). False
   (nothing done) when it does not apply. *)
function OuterAdd8(const C: TCtx; O: TImgObject; Buf, Snap: TRaster; FX: TLayerFxPass;
  Mode: TBlendMode; Gamma: Single): Boolean;
var
  L, Old: TRaster;
  X, Y: Integer;
  B, S, Q, D: PPixel;
  K: Double;
begin
  Result := False;
  if (FX.Styled = nil) or FX.Separate or not LayerFxHasOuter(FX) then Exit;
  Result := True;
  L := Snap.Clone;
  Old := Buf.Clone;
  try
    BlendLayer(C, L, FX.Styled, FX.OutL, FX.OutT, Mode, O.Opacity, MaskOn(O), Gamma);
    BlendLayer(C, Old, FX.Styled, FX.OutL, FX.OutT, Mode, O.Opacity, MaskOn(O), Gamma);
    for Y := 0 to Buf.Height - 1 do
    begin
      B := Buf.PixelPtr(0, Y);
      S := Snap.PixelPtr(0, Y);
      Q := L.PixelPtr(0, Y);
      D := Old.PixelPtr(0, Y);
      for X := 0 to Buf.Width - 1 do
      begin
        if (S^.A = 255) and (B^.A = 255) and (Q^.A = 255) then
        begin
          K := LayerFxPaintShare(FX, X + C.CR.Left, Y + C.CR.Top);
          B^.R := OuterAddChannel(S^.R, B^.R, Q^.R, K, 255);
          B^.G := OuterAddChannel(S^.G, B^.G, Q^.G, K, 255);
          B^.B := OuterAddChannel(S^.B, B^.B, Q^.B, K, 255);
        end
        else
          B^ := D^;
        Inc(B);
        Inc(S);
        Inc(Q);
        Inc(D);
      end;
    end;
  finally
    L.Free;
    Old.Free;
  end;
end;
(* ---- end comp13 ---- *)

(* an object with prepared effects, as BlendStyled *)
procedure BlendFromPass(const C: TCtx; O: TImgObject; Buf: TRaster; Prep: TLayerFxPass;
  Mode: TBlendMode; Gamma: Single);
var
  FX: TLayerFxPass;
  Snap: TRaster; (* comp13 *)
begin
  Snap := nil; (* comp13 *)
  if OuterAdditive(O, Mode) then Snap := Buf.Clone; (* comp13 *)
  FX := LayerFxApply8(Prep, Buf, C.CR);
  try
    if (Snap <> nil) and OuterAdd8(C, O, Buf, Snap, FX, Mode, Gamma) then (* comp13 *)
    else
    begin
    if FX.Styled <> nil then
      BlendLayer(C, Buf, FX.Styled, FX.OutL, FX.OutT, Mode, O.Opacity, MaskOn(O), Gamma);
    LayerFxEnd8(FX, Buf, C.CR);
    end; (* comp13 *)
  finally
    FX.Free;
    Snap.Free; (* comp13 *)
  end;
end;
(* ---- end hifx16 ---- *)

procedure BlendStyled(const C: TCtx; O: TImgObject; Buf, Src: TRaster; SrcL, SrcT: Integer;
  Mode: TBlendMode; Gamma: Single);
var
  FX: TLayerFxPass;
  Snap: TRaster; (* comp13 *)
  Locked: Boolean; (* hifx16 *)
begin
  (* ---- hifx16 ---- preparing O: its effects from this content, no more *)
  if FxCapturing(C, O) then
  begin
    FxStore(C, LayerFxPrepare8(C.Doc, O, Src, SrcL, SrcT, MaskOn(O), Mode, O.Opacity,
      PFxJobs(C.FxPre)^.Limit));
    Exit;
  end;
  Locked := FxMiss(C);
  try
  (* ---- end hifx16 ---- *)
  Snap := nil; (* comp13 *)
  if OuterAdditive(O, Mode) then Snap := Buf.Clone; (* comp13 *)
  FX := LayerFxBegin8(C.Doc, O, Src, SrcL, SrcT, MaskOn(O), Mode, O.Opacity, Buf, C.CR);
  try
    if (Snap <> nil) and OuterAdd8(C, O, Buf, Snap, FX, Mode, Gamma) then (* comp13 *)
    else
    begin
    if FX.Styled <> nil then
      BlendLayer(C, Buf, FX.Styled, FX.OutL, FX.OutT, Mode, O.Opacity, MaskOn(O), Gamma);
    LayerFxEnd8(FX, Buf, C.CR);
    end; (* comp13 *)
  finally
    FX.Free;
    Snap.Free; (* comp13 *)
  end;
  (* ---- hifx16 ---- *)
  finally
    if Locked then GFxLock.EndWrite;
  end;
  (* ---- end hifx16 ---- *)
end;
(* ---- end fxpsd ---- *)

(* the base's own colour and alpha, isolated, in a buffer *)
function UnitLayer(const C: TCtx; S, K: Integer): TRaster;
var
  O: TImgObject;
begin
  O := C.Doc[K];
  Result := NewBuf(C);
  if O.IsGroup then
    RenderLevel(C, S, K - 1, O.Depth + 1, Result)
  else
    Result.CopyRect(O.Raster, O.Raster.BoundsRect, O.Left - C.CR.Left, O.Top - C.CR.Top);
end;

function ClampB(V: Integer): Byte;
begin
  if V < 0 then Result := 0 else if V > 255 then Result := 255 else Result := V;
end;

type
  TAdjClipCtx = record
    C: ^TCtx;
    ClipS, ClipK: TIntArr;
    N: Integer;
    Base: TRaster; (* prec14: the buffer the adjustment applies to *)
  end;
  PAdjClipCtx = ^TAdjClipCtx;

procedure AdjClips(T: TRaster; Ctx: Pointer);
var
  I: Integer;
  NoClips: TIntArr;
  A: PAdjClipCtx;
  C2: TCtx; (* prec14 *)
begin
  A := PAdjClipCtx(Ctx);
  NoClips := nil;
  (* ---- prec14 ---- T is the backdrop taken as opaque: its alpha is Base's *)
  C2 := A^.C^;
  C2.TruncBuf := T;
  C2.TruncA := A^.Base;
  (* ---- end prec14 ---- *)
  for I := 0 to A^.N - 1 do DrawUnit(C2, A^.ClipS[I], A^.ClipK[I], NoClips, NoClips, 0, T);
end;

(* ---- compose2 ---- the blend mode Doc[K] is drawn with *)
function UnitMode(const C: TCtx; K: Integer): TBlendMode;
begin
  if C.NormalK = K then Result := bmNormal else Result := C.Doc[K].BlendMode;
end;
(* ---- end compose2 ---- *)

(* ---- comp13 ---- Photoshop does not isolate a Pass Through group for
   its layer effects: its layers keep blending with what is below the
   group, its drop shadow and outer glow (from the group's merged
   silhouette) go under them, knocked out by that silhouette as a layer's
   are (Patchy's MIT docs/ps-compat.md, "Layer effects on GROUPS";
   photoshop-group-fx-passthrough.psd / .bmp). Only groups whose active
   effects are all outer ones take this path (PassGroupOuterOnly); while
   the effects are prepared (FxCapturing) the group is drawn as before. *)
function PassOuterOnly(const C: TCtx; K: Integer): Boolean;
var
  O: TImgObject;
begin
  O := C.Doc[K];
  Result := (UnitMode(C, K) = bmPassThrough) and PassOuterGroup(C.Doc, K) and
    not FxCapturing(C, O);
end;

procedure DrawPassOuter8(const C: TCtx; S, K: Integer; Buf: TRaster);
var
  O: TImgObject;
  GC: TCtx;
  T: TRaster;
  Own: TRaster;
  FX: TLayerFxPass;
  Locked: Boolean;
begin
  O := C.Doc[K];
  (* the outer effects, under the group *)
  if FxEntry(C, K) <> nil then
    FX := LayerFxApply8(FxEntry(C, K), Buf, C.CR)
  else
  begin
    Locked := FxMiss(C);
    try
      GC := C;
      GC.CR := LayerFxGroupArea(C.Doc, S, K - 1, C.CR);
      T := NewBuf(GC);
      GC := ChildCtx(GC, S, K, True, T, Own);
      try
        RenderLevel(GC, S, K - 1, O.Depth + 1, T);
        FX := LayerFxBegin8(C.Doc, O, T, GC.CR.Left, GC.CR.Top, MaskOn(O), bmNormal, O.Opacity, Buf, C.CR);
      finally
        T.Free;
        Own.Free;
      end;
    finally
      if Locked then GFxLock.EndWrite;
    end;
  end;
  FX.Free;
  (* the layers, passing through *)
  T := Buf.Clone;
  GC := ChildCtx(C, S, K, False, Buf, Own);
  try
    RenderLevel(GC, S, K - 1, O.Depth + 1, T);
    MixPassThrough(C, Buf, T, FillTimes(O, O.Opacity), MaskOn(O));
  finally
    T.Free;
    Own.Free;
  end;
end;
(* ---- end comp13 ---- *)

procedure DrawUnitBody(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster);
var
  AC: TAdjClipCtx;
  PT: TRaster;
  B: PPixel;
  Ai: Integer;
  O: TImgObject;
  T, Seed: TRaster;
  I, N: Integer;
  Mode: TBlendMode;
  NoClips: TIntArr;
  P, Q: PPixel;
  FX: TLayerFxPass; (* fxpsd *)
  GC: TCtx; (* fxpsd *)
  Own: TRaster; (* blendopt *)
  SC: TCtx; (* prec14 *)
  Floor: TRaster; (* comp16 *)
begin
  Floor := nil; (* comp16 *)
  O := C.Doc[K];
  if not O.Visible then Exit; (* a hidden base hides its clipping group *)
  NoClips := nil;
  if O.IsAdjustment and not O.IsGroup then
  begin
    if (NClips > 0) and (O is TAdjustmentObject) then
    begin
      (* Photoshop: the clips paint onto the adjusted colours, which then
         go through the adjustment's mask and opacity; alpha is unchanged *)
      AC.C := @C;
      AC.ClipS := ClipS;
      AC.ClipK := ClipK;
      AC.N := NClips;
      AC.Base := Buf; (* prec14 *)
      TAdjustmentObject(O).ApplyAdjustmentClipped(Buf, C.CR.Left, C.CR.Top, AdjClips, @AC);
    end
    (* ---- labmix ---- in the document's working space *)
    else if WsApplyAdjustment8(C.Doc, O, Buf, C.CR.Left, C.CR.Top) then
    (* ---- end labmix ---- *)
    else
      O.ApplyAdjustment(Buf, C.CR.Left, C.CR.Top, Buf.BoundsRect);
    Exit;
  end;
  if NClips = 0 then
  begin
    if O.IsGroup then
    begin
      (* ---- comp13 ---- a Pass Through group with only outer effects is
         not isolated by them (DrawPassOuter8) *)
      if PassOuterOnly(C, K) then
        DrawPassOuter8(C, S, K, Buf)
      else
      (* ---- end comp13 ---- *)
      (* ---- hifx16 ---- prepared before the bands *)
      if FxEntry(C, K) <> nil then
      begin
        Mode := UnitMode(C, K);
        if Mode = bmPassThrough then Mode := bmNormal;
        BlendFromPass(C, O, Buf, FxEntry(C, K), Mode, 0);
      end
      else
      (* ---- end hifx16 ---- *)
      (* ---- fxpsd ---- a group with effects: its composite, isolated *)
      if LayerFxActive(O) then
      begin
        (* children past the area still give the effects their edge *)
        GC := C;
        GC.CR := LayerFxGroupArea(C.Doc, S, K - 1, C.CR);
        (* hifx16: being prepared: only where the layers leave pixels *)
        if FxCapturing(C, O) then GC.CR := FxContentArea(C.Doc, S, K - 1, GC.CR);
        T := NewBuf(GC);
        GC := ChildCtx(GC, S, K, True, T, Own); (* blendopt *)
        try
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          Mode := UnitMode(C, K);
          if Mode = bmPassThrough then Mode := bmNormal;
          BlendStyled(C, O, Buf, T, GC.CR.Left, GC.CR.Top, Mode, 0);
        finally
          T.Free;
          Own.Free; (* blendopt *)
        end;
      end
      else
      (* ---- end fxpsd ---- *)
      (* ---- blendopt ---- a group that knocks out: its composite *)
      if ObjKnockout(O) <> KnockNone then
      begin
        T := NewBuf(C);
        GC := ChildCtx(C, S, K, True, T, Own);
        try
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          DrawKnockout(C, O, Buf, T, C.CR.Left, C.CR.Top, UnitMode(C, K), 0);
        finally
          T.Free;
          Own.Free;
        end;
      end
      else
      (* ---- end blendopt ---- *)
      if (UnitMode(C, K) = bmPassThrough) and not PassFillIsolated(C.Doc, K) then (* compose32 *)
      begin
        T := Buf.Clone;
        GC := ChildCtx(C, S, K, False, Buf, Own); (* blendopt *)
        try
          if O.Artboard <> nil then ArtboardPaintBg8(O, T, C.CR.Left, C.CR.Top); (* shapemask *)
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          MixPassThrough(C, Buf, T, FillTimes(O, O.Opacity), MaskOn(O)); (* blendopt: fill *)
        finally
          T.Free;
          Own.Free; (* blendopt *)
        end;
      end
      else
      begin
        T := NewBuf(C);
        GC := ChildCtx(C, S, K, True, T, Own); (* blendopt *)
        try
          if O.Artboard <> nil then ArtboardPaintBg8(O, T, C.CR.Left, C.CR.Top); (* shapemask *)
          RenderLevel(GC, S, K - 1, O.Depth + 1, T);
          (* blendopt: with its fill opacity *)
          DrawFilled(C, O, Buf, T, C.CR.Left, C.CR.Top, UnitMode(C, K), O.Opacity, MaskOn(O), 0);
        finally
          T.Free;
          Own.Free; (* blendopt *)
        end;
      end;
      FrameStroke8(O, Buf, C.CR.Left, C.CR.Top); (* frame12: a frame's stroke over the group *)
    end
    else
    (* ---- hifx16 ---- *)
    if FxEntry(C, K) <> nil then BlendFromPass(C, O, Buf, FxEntry(C, K), UnitMode(C, K), ObjGamma(C, O))
    else
    (* ---- end hifx16 ---- *)
    (* ---- fxpsd ---- *)
    if LayerFxActive(O) then
      BlendStyled(C, O, Buf, O.Raster, O.Left, O.Top, UnitMode(C, K), ObjGamma(C, O))
    else
    (* ---- end fxpsd ---- *)
      (* blendopt: fill opacity, knockout *)
      DrawOwn(C, O, Buf, O.Raster, O.Left, O.Top, UnitMode(C, K), ObjGamma(C, O));
    Exit;
  end;
  (* ---- blendopt ---- "Blend clipped layers as group" off: the base blends
     onto a copy of the backdrop as if opaque, the clipped layers onto
     that, and the result replaces the backdrop by the base's alpha *)
  if ObjClipsSeparate(O) then
  begin
    T := UnitLayer(C, S, K);
    Seed := Buf.Clone;
    PT := T.Clone;
    try
      (* "Transparency shapes layer" off: the base keeps its transparency
         here and does not shape the result *)
      if GetBlendOptions(O).TransShapes then OpaqueRaster8(PT) else OpaqueRaster8(T);
      DrawFilled(C, O, Seed, PT, C.CR.Left, C.CR.Top, UnitMode(C, K), 255, nil, ObjGamma(C, O));
      for I := 0 to NClips - 1 do DrawUnit(C, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed);
      if Assigned(VecClipStroke8Hook) then VecClipStroke8Hook(O, Seed, T, C.CR.Left, C.CR.Top);
      MixShape8(Buf, Seed, C.CR, T, C.CR.Left, C.CR.Top, O.Opacity, MaskOn(O));
    finally
      T.Free;
      Seed.Free;
      PT.Free;
    end;
    Exit;
  end;
  (* ---- end blendopt ---- *)
  (* ---- hifx16 ---- a base whose effects go on the clipping group's
     composite, prepared before the bands *)
  if (FxEntry(C, K) <> nil) and not LayerFxClipsOver(O) then
  begin
    Mode := UnitMode(C, K);
    if Mode = bmPassThrough then Mode := bmNormal;
    BlendFromPass(C, O, Buf, FxEntry(C, K), Mode, 0);
    Exit;
  end;
  (* ---- end hifx16 ---- *)
  (* a clipping group: clips painted onto the base's colour taken as opaque *)
  (* ---- hifx16 ---- prepared: the base's styled pixels replace it below *)
  if FxEntry(C, K) <> nil then T := NewBuf(C) else
  (* ---- end hifx16 ---- *)
  T := UnitLayer(C, S, K);
  Seed := nil;
  FX := nil; (* fxpsd *)
  try
    (* ---- fxpsd ---- "Blend clipped layers as group" off: the clips paint
       onto the base with its interior effects in it *)
    if LayerFxClipsOver(O) then
    begin
      Mode := UnitMode(C, K);
      if Mode = bmPassThrough then Mode := bmNormal;
      (* ---- hifx16 ---- *)
      if FxEntry(C, K) <> nil then FX := LayerFxApply8(FxEntry(C, K), Buf, C.CR)
      else if FxCapturing(C, O) then
      begin
        FxStore(C, LayerFxPrepare8(C.Doc, O, T, C.CR.Left, C.CR.Top, MaskOn(O), Mode, O.Opacity,
          PFxJobs(C.FxPre)^.Limit, True)); (* comp12: True, LayerFxOverClips8 *)
        Exit;
      end
      else
      begin
        if FxMiss(C) then GFxLock.EndWrite;
      (* ---- end hifx16 ---- *)
      FX := LayerFxBegin8(C.Doc, O, T, C.CR.Left, C.CR.Top, MaskOn(O), Mode, O.Opacity, Buf, C.CR, True); (* comp12 *)
      end; (* hifx16 *)
      T.Clear(clTransparentPx);
      if FX.Styled <> nil then
        T.CopyRect(FX.Styled, FX.Styled.BoundsRect, FX.OutL - C.CR.Left, FX.OutT - C.CR.Top);
      (* comp12: the clipped layers masked by the base's shape, not its Fill *)
      if (Mode = bmNormal) and not O.IsGroup and (FX.FoldFill > 0) then ClipFillPremix8(T, Buf, FX.FoldFill);
    end;
    (* ---- end fxpsd ---- *)
    Seed := T.Clone;
    N := Seed.Width * Seed.Height;
    (* a Pass Through group as the base: its colour is what its contents
       make of the backdrop (Photoshop), taken back out of the backdrop by
       the group's own coverage *)
    if O.IsGroup and (UnitMode(C, K) = bmPassThrough) and not PassFillIsolated(C.Doc, K) and (N > 0) then (* compose32 *)
    begin
      PT := Buf.Clone;
      try
        RenderLevel(C, S, K - 1, O.Depth + 1, PT);
        P := Seed.PixelPtr(0, 0);
        Q := PT.PixelPtr(0, 0);
        B := Buf.PixelPtr(0, 0);
        for I := 0 to N - 1 do
        begin
          if P^.A > 0 then
          begin
            (* premultiplied: result = iso * a + backdrop * (1 - a) *)
            Ai := P^.A;
            P^.R := ClampB((Q^.R * Q^.A - B^.R * B^.A * (255 - Ai) div 255) div Ai);
            P^.G := ClampB((Q^.G * Q^.A - B^.G * B^.A * (255 - Ai) div 255) div Ai);
            P^.B := ClampB((Q^.B * Q^.A - B^.B * B^.A * (255 - Ai) div 255) div Ai);
          end;
          Inc(P);
          Inc(Q);
          Inc(B);
        end;
      finally
        PT.Free;
      end;
    end;
    if N > 0 then
    begin
      P := Seed.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.A := 255;
        Inc(P);
      end;
    end;
    (* ---- prec14 ---- Seed is T taken as opaque *)
    SC := ClipFloorCtx(C, O, ClipS, ClipK, NClips, Seed, Floor); (* comp16: was SC := C *)
    SC.TruncBuf := Seed;
    SC.TruncA := T;
    SC.ClipRule := Comp15ClipRule(O, UnitMode(C, K)); (* comp15 *)
    for I := 0 to NClips - 1 do DrawUnit(SC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed);
    (* ---- end prec14 ---- *)
    if FX <> nil then LayerFxOverClips8(FX, Seed, C.CR); (* comp12: the Inner Shadow over the clipped layers *)
    (* ---- vecshape ---- the base's own stroke over its clipped layers *)
    if Assigned(VecClipStroke8Hook) then VecClipStroke8Hook(O, Seed, T, C.CR.Left, C.CR.Top);
    (* ---- end vecshape ---- *)
    if N > 0 then
    begin
      P := Seed.PixelPtr(0, 0);
      Q := T.PixelPtr(0, 0);
      for I := 0 to N - 1 do
      begin
        P^.A := Q^.A;
        Inc(P);
        Inc(Q);
      end;
    end;
    Mode := UnitMode(C, K);
    if Mode = bmPassThrough then Mode := bmNormal;
    (* ---- fxpsd ---- a base with effects: they go on the clipping group's
       composite (Photoshop) *)
    if FX <> nil then
    begin
      BlendLayer(C, Buf, Seed, C.CR.Left, C.CR.Top, Mode, O.Opacity, MaskOn(O));
      LayerFxEnd8(FX, Buf, C.CR);
    end
    else if LayerFxActive(O) then BlendStyled(C, O, Buf, Seed, C.CR.Left, C.CR.Top, Mode, 0)
    else
    (* ---- end fxpsd ---- *)
    DrawOwn(C, O, Buf, Seed, C.CR.Left, C.CR.Top, Mode, 0); (* blendopt: fill, knockout *)
  finally
    T.Free;
    Seed.Free;
    FX.Free; (* fxpsd *)
    Floor.Free; (* comp16 *)
  end;
end;

(* ---- compose2 ---- a special-mode fill with layer effects over a
   backdrop that is not opaque (ImgChanBlend.FillSplitNeeded): drawn over
   the backdrop made opaque and over transparency (as Normal: the layer
   alone, its fill fading it), the two mixed by the backdrop's alpha *)
procedure DrawUnitSplit(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster);
var
  Op, Tr: TRaster;
  C2: TCtx;
begin
  if (Buf = nil) or not FillSplitNeeded(C.Doc[K]) or FxCapturing(C, C.Doc[K]) or
    not FillSplitBackdrop8(Buf) then
  begin
    DrawUnitBody(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  Op := Buf.Clone;
  Tr := nil;
  try
    FillSplitOpaque8(Op);
    DrawUnitBody(C, S, K, ClipS, ClipK, NClips, Op);
    Tr := TRaster.Create(Buf.Width, Buf.Height);
    C2 := C;
    C2.NormalK := K;
    DrawUnitBody(C2, S, K, ClipS, ClipK, NClips, Tr);
    FillSplitMix8(C.Doc, Buf, Op, Tr);
  finally
    Op.Free;
    Tr.Free;
  end;
end;
(* ---- end compose2 ---- *)

(* ---- lab12 ---- a Lab document composited with Lab buffers
   (ImgLabStore): Buf holds Lab. What is drawn natively here mixes in Lab;
   anything else is drawn by the RGB code on an RGB copy of Buf, the
   pixels it changes written back *)
function LabPlainObj(const C: TCtx; K: Integer; O: TImgObject): Boolean;
begin
  Result := (FxEntry(C, K) = nil) and not FxCapturing(C, O) and not LayerFxActive(O) and
    (ObjKnockout(O) = KnockNone) and (ObjChanOff(O) = 0) and not FillSplitNeeded(O) and
    (ObjGamma(C, O) = 0) and (O.Artboard = nil) and
    ((ObjFillOpacity(O) >= 255) or not FillIsSpecial(UnitMode(C, K)));
end;

procedure LabDetour8(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster);
var
  R, B0: TRaster;
  C2: TCtx;
  Ko: TRaster; (* lab14 *)
  KoD: TRaster; (* comp16 *)
begin
  R := Buf.Clone;
  B0 := nil;
  Ko := nil; (* lab14 *)
  KoD := nil; (* comp16 *)
  try
    LabRasterToRgb8(R);
    B0 := R.Clone;
    C2 := C;
    C2.LabBuf := False;
    (* ---- lab14 ---- a shallow knockout's backdrop in RGB too *)
    if C.KoSh <> nil then
    begin
      Ko := C.KoSh.Clone;
      LabRasterToRgb8(Ko);
      C2.KoSh := Ko;
    end;
    (* ---- end lab14 ---- *)
    (* ---- comp16 ---- the clipping base's floor too *)
    if C.KoDp = C.KoSh then C2.KoDp := C2.KoSh
    else if C.KoDp <> nil then
    begin
      KoD := C.KoDp.Clone;
      LabRasterToRgb8(KoD);
      C2.KoDp := KoD;
    end;
    (* ---- end comp16 ---- *)
    DrawUnit(C2, S, K, ClipS, ClipK, NClips, R);
    LabWriteBack8(Buf, B0, R);
  finally
    R.Free;
    B0.Free;
    Ko.Free; (* lab14 *)
    KoD.Free; (* comp16 *)
  end;
end;

procedure SetAlpha8(T: TRaster; From: TRaster);
var
  I: Integer;
  P, Q: PPixel;
begin
  if T.Width * T.Height = 0 then Exit;
  P := T.PixelPtr(0, 0);
  if From <> nil then Q := From.PixelPtr(0, 0) else Q := nil;
  for I := 0 to T.Width * T.Height - 1 do
  begin
    if Q = nil then P^.A := 255
    else
    begin
      P^.A := Q^.A;
      Inc(Q);
    end;
    Inc(P);
  end;
end;

(* ---- lab14 ---- layer effects and knockouts in Lab (ImgLabFx): the
   effects drawn by ImgLayerFx on stand-ins whose R, G, B are the L, a, b
   codes (one pass, or two when an effect is in Multiply / Screen: L from
   pass 0, a and b from pass 1), prepared before the bands (LabFxPrepare8);
   a knockout's backdrop and content taken in Lab *)

function UnitTopFrom(Doc: TImgDocument; I, Last, Depth: Integer): Integer; forward;

(* O's pixels as Lab codes (same size and place as its raster) *)
function LabObjCodes8(const C: TCtx; O: TImgObject): TRaster;
begin
  if LabPlaneSrc8(C.Doc, O) <> nil then Result := LabPlaneSrc8(C.Doc, O).Clone
  else
  begin
    Result := O.Raster.Clone;
    LabRasterFromRgb8(Result);
  end;
end;

(* the unit of Doc[K] (its first object S, its NClips clipped units) can
   have its effects drawn in Lab *)
function LabFxEligible(const C: TCtx; S, K, NClips: Integer): Boolean;
var
  O: TImgObject;
  Mode: TBlendMode;
begin
  O := C.Doc[K];
  Mode := UnitMode(C, K);
  Result := O.Visible and not O.IsAdjustment and LayerFxActive(O) and LabFxSupported(O) and
    ((ObjKnockout(O) = KnockNone) or (NClips = 0)) (* lab15 *) and (ObjChanOff(O) = 0) and not FillSplitNeeded(O) and
    (ObjGamma(C, O) = 0) and (O.Artboard = nil) and
    ((ObjFillOpacity(O) >= 255) or not FillIsSpecial(Mode)) and not OuterAdditive(O, Mode);
  if not Result then Exit;
  if O.IsGroup and (Mode = bmPassThrough) and PassOuterGroup(C.Doc, K) then Result := False;
  if (NClips > 0) and (ObjClipsSeparate(O) or LayerFxClipsOver(O) or (O.VecShape <> nil) or
    (O.IsGroup and (Mode = bmPassThrough))) then Result := False;
end;

(* the content the effects of the unit are made from, Lab codes, at
   document (L, T) *)
(* the area the content of the unit of Doc[K] (first object S) is drawn
   over: the document and, within the effects' reach, its layers (a group)
   or itself *)
function LabFxArea(const C: TCtx; S, K: Integer): TIntRect;
var
  O: TImgObject;
  Whole: TIntRect;
  I: Integer;
begin
  O := C.Doc[K];
  Whole := IntRect(0, 0, C.Doc.Width, C.Doc.Height);
  if O.IsGroup then Result := LayerFxGroupArea(C.Doc, S, K - 1, Whole)
  else
  begin
    I := LayerFxReach(ObjFx(O));
    Result := UnionIntRect(Whole, IntersectIntRect(O.DocRect,
      IntRect(-I, -I, C.Doc.Width + I, C.Doc.Height + I)));
  end;
end;

function LabFxContent8(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; out L, T: Integer): TRaster;
var
  O: TImgObject;
  GC, GC2: TCtx;
  B, Own, Seed: TRaster;
  I: Integer;
  NoClips: TIntArr;
  SC: TCtx; (* comp16 *)
  Floor: TRaster; (* comp16 *)
begin
  O := C.Doc[K];
  NoClips := nil;
  if (NClips = 0) and not O.IsGroup then
  begin
    Result := LabObjCodes8(C, O);
    L := O.Left;
    T := O.Top;
    Exit;
  end;
  GC := C;
  GC.LabBuf := True;
  GC.FxPre := nil;
  GC.FxCap := -1;
  GC.CR := LabFxArea(C, S, K);
  B := NewBuf(GC);
  if O.IsGroup then
  begin
    GC2 := ChildCtx(GC, S, K, True, B, Own);
    try
      RenderLevel(GC2, S, K - 1, O.Depth + 1, B);
    finally
      Own.Free;
    end;
  end
  else
  begin
    Seed := LabObjCodes8(C, O);
    try
      B.CopyRect(Seed, Seed.BoundsRect, O.Left - GC.CR.Left, O.Top - GC.CR.Top);
    finally
      Seed.Free;
    end;
  end;
  if NClips > 0 then
  begin
    Seed := B.Clone;
    try
      SetAlpha8(Seed, nil);
      SC := ClipFloorCtx(GC, O, ClipS, ClipK, NClips, Seed, Floor); (* comp16 *)
      try
        for I := 0 to NClips - 1 do DrawUnit(SC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed); (* comp16: SC *)
      finally
        Floor.Free; (* comp16 *)
      end;
      SetAlpha8(Seed, B);
    except
      Seed.Free;
      B.Free;
      raise;
    end;
    B.Free;
    B := Seed;
  end;
  Result := B;
  L := GC.CR.Left;
  T := GC.CR.Top;
end;

(* before the bands: the passes of every unit of Doc[First..Last] (at
   Depth) whose effects are drawn in Lab, the ones inside first *)
(* Lim: the area the passes must cover (the band's, or the content area
   of the unit with effects these are inside) *)
procedure LabFxWalk8(const C: TCtx; Fs: TLabFxSet; First, Last, Depth: Integer; const Lim: TIntRect);
var
  I, K, J, K2, N, CL, CT: Integer;
  ClipS, ClipK: TIntArr;
  O: TImgObject;
  Content: TRaster;
  Mode: TBlendMode;
  Ok: Boolean;
  In_: TIntRect;
begin
  I := First;
  while I <= Last do
  begin
    K := UnitTopFrom(C.Doc, I, Last, Depth);
    N := 0;
    ClipS := nil;
    ClipK := nil;
    J := K + 1;
    while J <= Last do
    begin
      K2 := UnitTopFrom(C.Doc, J, Last, Depth);
      if not C.Doc[K2].Clipped then Break;
      SetLength(ClipS, N + 1);
      SetLength(ClipK, N + 1);
      ClipS[N] := J;
      ClipK[N] := K2;
      Inc(N);
      J := K2 + 1;
    end;
    O := C.Doc[K];
    Ok := LabFxEligible(C, I, K, N);
    if Ok then In_ := UnionIntRect(Lim, LabFxArea(C, I, K)) else In_ := Lim;
    if O.IsGroup and (I < K) then LabFxWalk8(C, Fs, I, K - 1, O.Depth + 1, In_);
    for K2 := 0 to N - 1 do LabFxWalk8(C, Fs, ClipS[K2], ClipK[K2], C.Doc[ClipK[K2]].Depth, In_);
    if Ok then
    begin
      Fs.Items[K].O0 := LabFxProxyObject(O, 0);
      if LabFxTwoPass(ObjFx(O)) then Fs.Items[K].O1 := LabFxProxyObject(O, 1);
      if Fs.Items[K].O0 <> nil then
      begin
        Mode := UnitMode(C, K);
        if Mode = bmPassThrough then Mode := bmNormal;
        Content := LabFxContent8(C, I, K, ClipS, ClipK, N, CL, CT);
        try
          Fs.Items[K].P0 := LayerFxPrepare8(C.Doc, Fs.Items[K].O0, Content, CL, CT, MaskOn(O), Mode,
            O.Opacity, Lim);
          if Fs.Items[K].O1 <> nil then
            Fs.Items[K].P1 := LayerFxPrepare8(C.Doc, Fs.Items[K].O1, Content, CL, CT, MaskOn(O), Mode,
              O.Opacity, Lim);
        finally
          Content.Free;
        end;
      end;
    end;
    I := J;
  end;
end;

(* a group's isolated composite into T (its knockouts reach no further) *)
procedure LabGroupIso8(const C: TCtx; S, K: Integer; T: TRaster);
var
  GC: TCtx;
  Own: TRaster;
begin
  GC := ChildCtx(C, S, K, True, T, Own);
  try
    RenderLevel(GC, S, K - 1, C.Doc[K].Depth + 1, T);
  finally
    Own.Free;
  end;
end;

(* the Lab effects of Doc[First..Last] (nil when none), for C.LabFx *)
function LabFxPrepare8(const C: TCtx; First, Last, Depth: Integer): TLabFxSet;
var
  I: Integer;
  Any: Boolean;
  CC: TCtx;
begin
  Result := nil;
  if not LabStoreFor(C.Doc) then Exit;
  Any := False;
  for I := First to Last do
    if C.Doc[I].Visible and LayerFxActive(C.Doc[I]) and LabFxSupported(C.Doc[I]) then Any := True;
  if not Any then Exit;
  Result := TLabFxSet.Create(C.Doc.Count);
  CC := C;
  CC.LabBuf := True;
  CC.LabFx := Result;
  LabFxWalk8(CC, Result, First, Last, Depth, C.CR);
end;

(* Doc[K]'s prepared Lab effects drawn onto Buf (Lab) *)
procedure LabKnockBackdrop8(const C: TCtx; X: TRaster; Ko: TRaster; KL, KT: Integer; Obj: TImgObject); forward; (* lab15 *)
(* ---- lab15 ---- a layer or group with effects that knocks out (as
   ImgCmykComp.FxKnockout, fitted there on a Photoshop-made CMYK file; NO
   PHOTOSHOP REFERENCE in Lab): once what goes below it is painted, its
   shape takes the knockout backdrop back by its opacity and mask, its
   styled pixels then go over that *)
procedure LabFxKnock8(const C: TCtx; S, K: Integer; Buf: TRaster);
var
  O: TImgObject;
  X, T: TRaster;
  SL, ST: Integer;
begin
  O := C.Doc[K];
  if ObjKnockout(O) = KnockNone then Exit;
  if O.IsGroup then
  begin
    T := NewBuf(C);
    LabGroupIso8(C, S, K, T);
    SL := C.CR.Left;
    ST := C.CR.Top;
  end
  else
  begin
    T := LabObjCodes8(C, O);
    SL := O.Left;
    ST := O.Top;
  end;
  X := NewBuf(C);
  try
    if ObjKnockout(O) = KnockShallow then LabKnockBackdrop8(C, X, C.KoSh, C.KoShL, C.KoShT, C.KoShObj)
    else LabKnockBackdrop8(C, X, C.KoDp, C.KoDpL, C.KoDpT, C.KoDeepObj); (* comp16: KoDp *)
    MixShape8(Buf, X, C.CR, T, SL, ST, O.Opacity, MaskOn(O));
  finally
    X.Free;
    T.Free;
  end;
end;
(* ---- end lab15 ---- *)

function LabFxDrawn8(const C: TCtx; S, K: Integer; Buf: TRaster): Boolean; (* lab15: S *)
var
  O: TImgObject;
  E: TLabFxEntry;
  Mode: TBlendMode;
  A, B, St: TRaster;
  FA, FB: TLayerFxPass;
begin
  Result := (C.LabFx <> nil) and TLabFxSet(C.LabFx).Has(K);
  if not Result then Exit;
  O := C.Doc[K];
  E := TLabFxSet(C.LabFx).Items[K];
  Mode := UnitMode(C, K);
  if Mode = bmPassThrough then Mode := bmNormal;
  if E.P1 = nil then
  begin
    FA := LayerFxApply8(E.P0, Buf, C.CR);
    try
      LabFxKnock8(C, S, K, Buf); (* lab15 *)
      if FA.Styled <> nil then
        LabBlendLayer8(Buf, C.CR, FA.Styled, FA.OutL, FA.OutT, True, Mode, O.Opacity, MaskOn(O));
      LayerFxEnd8(FA, Buf, C.CR);
    finally
      FA.Free;
    end;
    Exit;
  end;
  A := Buf.Clone;
  B := Buf.Clone;
  FA := nil;
  FB := nil;
  try
    FA := LayerFxApply8(E.P0, A, C.CR);
    FB := LayerFxApply8(E.P1, B, C.CR);
    LabFxMerge8(Buf, A, B);
    LabFxKnock8(C, S, K, Buf); (* lab15 *)
    if (FA.Styled <> nil) and (FB.Styled <> nil) then
    begin
      St := LabFxStyled8(FA.Styled, FB.Styled);
      try
        LabBlendLayer8(Buf, C.CR, St, FA.OutL, FA.OutT, True, Mode, O.Opacity, MaskOn(O));
      finally
        St.Free;
      end;
    end;
    if FA.Separate or FB.Separate then
    begin
      A.Assign(Buf);
      B.Assign(Buf);
      LayerFxEnd8(FA, A, C.CR);
      LayerFxEnd8(FB, B, C.CR);
      LabFxMerge8(Buf, A, B);
    end;
  finally
    FA.Free;
    FB.Free;
    A.Free;
    B.Free;
  end;
end;

(* the knockout backdrop in Lab: Ko (Lab, pixel (0,0) at KL, KT) or else
   Obj's pixels, transparent elsewhere *)
procedure LabKnockBackdrop8(const C: TCtx; X: TRaster; Ko: TRaster; KL, KT: Integer; Obj: TImgObject);
var
  T: TRaster;
begin
  if Ko <> nil then
  begin
    KnockBackdrop8(X, C.CR, Ko, KL, KT, nil);
    Exit;
  end;
  X.Clear(clTransparentPx);
  if Obj = nil then Exit;
  T := LabObjCodes8(C, Obj);
  try
    X.CopyRect(T, T.BoundsRect, Obj.Left - C.CR.Left, Obj.Top - C.CR.Top);
  finally
    T.Free;
  end;
end;

(* O knocks out (ImgLayers.DrawKnockout in Lab): Src (Lab codes, at SL,
   ST) as opaque onto the knockout backdrop, which then replaces Buf by
   Src's alpha, O's opacity and mask *)
procedure LabKnockout8(const C: TCtx; O: TImgObject; Buf, Src: TRaster; SL, ST: Integer; Mode: TBlendMode);
var
  X, F: TRaster;
begin
  if Mode = bmPassThrough then Mode := bmNormal;
  X := NewBuf(C);
  F := nil;
  try
    if ObjKnockout(O) = KnockShallow then LabKnockBackdrop8(C, X, C.KoSh, C.KoShL, C.KoShT, C.KoShObj)
    else LabKnockBackdrop8(C, X, C.KoDp, C.KoDpL, C.KoDpT, C.KoDeepObj); (* comp16: KoDp *)
    F := Src.Clone;
    OpaqueRaster8(F);
    LabBlendLayer8(X, C.CR, F, SL, ST, True, Mode, FillTimes(O, 255), nil);
    MixShape8(Buf, X, C.CR, Src, SL, ST, O.Opacity, MaskOn(O));
  finally
    X.Free;
    F.Free;
  end;
end;

(* a layer or a group that knocks out, drawn in Lab; False: not one *)
function LabKnockDrawn8(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr; (* lab15: clips *)
  NClips: Integer; Buf: TRaster): Boolean;
var
  O: TImgObject;
  Mode: TBlendMode;
  T, Own: TRaster;
  GC: TCtx;
  Seed: TRaster; (* lab15 *)
  I: Integer; (* lab15 *)
  NoClips: TIntArr; (* lab15 *)
  SC: TCtx; (* comp16 *)
  Floor: TRaster; (* comp16 *)
begin
  Floor := nil; (* comp16 *)
  NoClips := nil; (* lab15 *)
  O := C.Doc[K];
  Mode := UnitMode(C, K);
  (* lab15: with clipped layers blended as a group too *)
  Result := ((NClips = 0) or not (ObjClipsSeparate(O) or (O.VecShape <> nil) or
    (O.IsGroup and (Mode = bmPassThrough)))) and (ObjKnockout(O) <> KnockNone) and not O.IsAdjustment and
    (FxEntry(C, K) = nil) and not FxCapturing(C, O) and not LayerFxActive(O) and
    (ObjChanOff(O) = 0) and not FillSplitNeeded(O) and (ObjGamma(C, O) = 0) and (O.Artboard = nil) and
    ((ObjFillOpacity(O) >= 255) or not FillIsSpecial(Mode));
  if not Result then Exit;
  (* ---- lab15 ---- clipped layers: the clipping group's composite
     (the base's alpha) knocks out, as DrawUnitBody's Seed in RGB *)
  if NClips > 0 then
  begin
    T := NewBuf(C);
    Seed := nil;
    try
      if O.IsGroup then LabGroupIso8(C, S, K, T)
      else
      begin
        Own := LabObjCodes8(C, O);
        try
          T.CopyRect(Own, Own.BoundsRect, O.Left - C.CR.Left, O.Top - C.CR.Top);
        finally
          Own.Free;
        end;
      end;
      Seed := T.Clone;
      SetAlpha8(Seed, nil);
      SC := ClipFloorCtx(C, O, ClipS, ClipK, NClips, Seed, Floor); (* comp16 *)
      for I := 0 to NClips - 1 do DrawUnit(SC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed); (* comp16: SC *)
      SetAlpha8(Seed, T);
      LabKnockout8(C, O, Buf, Seed, C.CR.Left, C.CR.Top, Mode);
    finally
      T.Free;
      Seed.Free;
      Floor.Free; (* comp16 *)
    end;
    Exit;
  end;
  (* ---- end lab15 ---- *)
  if O.IsGroup then
  begin
    T := NewBuf(C);
    GC := ChildCtx(C, S, K, True, T, Own);
    try
      RenderLevel(GC, S, K - 1, O.Depth + 1, T);
      LabKnockout8(C, O, Buf, T, C.CR.Left, C.CR.Top, Mode);
    finally
      T.Free;
      Own.Free;
    end;
  end
  else
  begin
    T := LabObjCodes8(C, O);
    try
      LabKnockout8(C, O, Buf, T, O.Left, O.Top, Mode);
    finally
      T.Free;
    end;
  end;
end;
(* ---- end lab14 ---- *)

procedure LabDrawUnit8(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster);
var
  O: TImgObject;
  GC: TCtx; (* lab14 *)
  Own: TRaster; (* lab14 *)
  T, Seed: TRaster;
  Kn: Pointer;
  Mode: TBlendMode;
  I: Integer;
  NoClips: TIntArr;
  SC: TCtx; (* comp16 *)
  Floor: TRaster; (* comp16 *)
begin
  Floor := nil; (* comp16 *)
  O := C.Doc[K];
  if not O.Visible then Exit;
  NoClips := nil;
  if O.IsAdjustment and not O.IsGroup then
  begin
    Kn := LabAdjustNew(C.Doc, O);
    if Kn = nil then
    begin
      LabDetour8(C, S, K, ClipS, ClipK, NClips, Buf);
      Exit;
    end;
    try
      if NClips = 0 then LabAdjust8(Kn, O, Buf, C.CR.Left, C.CR.Top)
      else if O.Opacity > 0 then
      begin
        (* the clips paint onto the adjusted colours (as DrawUnitBody) *)
        T := Buf.Clone;
        try
          LabAdjustRaw8(Kn, T);
          SetAlpha8(T, nil);
          for I := 0 to NClips - 1 do DrawUnit(C, ClipS[I], ClipK[I], NoClips, NoClips, 0, T);
          SetAlpha8(T, Buf);
          LabAdjustBack8(O, Buf, T, C.CR.Left, C.CR.Top);
        finally
          T.Free;
        end;
      end;
    finally
      LabAdjustFree(Kn);
    end;
    Exit;
  end;
  Mode := UnitMode(C, K);
  (* ---- lab14 ---- effects and knockouts in Lab *)
  if LabFxDrawn8(C, S, K, Buf) then Exit; (* lab15: S *)
  if LabKnockDrawn8(C, S, K, ClipS, ClipK, NClips, Buf) then Exit; (* lab15: clips *)
  (* ---- end lab14 ---- *)
  if not LabPlainObj(C, K, O) or ((NClips > 0) and (ObjClipsSeparate(O) or
    (O.IsGroup and (Mode = bmPassThrough)) or (O.VecShape <> nil))) then
  begin
    LabDetour8(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  if NClips = 0 then
  begin
    (* ---- lab13 ---- the layer's own Lab values (ImgLabPlane) *)
    if not O.IsGroup and (LabPlaneSrc8(C.Doc, O) <> nil) then
      LabBlendLayer8(Buf, C.CR, LabPlaneSrc8(C.Doc, O), O.Left, O.Top, True, Mode, FillTimes(O, O.Opacity), MaskOn(O))
    else
    (* ---- end lab13 ---- *)
    if not O.IsGroup then
      LabBlendLayer8(Buf, C.CR, O.Raster, O.Left, O.Top, False, Mode, FillTimes(O, O.Opacity), MaskOn(O))
    else if (Mode = bmPassThrough) and not PassFillIsolated(C.Doc, K) then
    begin
      T := Buf.Clone;
      GC := ChildCtx(C, S, K, False, Buf, Own); (* lab14: knockouts inside *)
      try
        RenderLevel(GC, S, K - 1, O.Depth + 1, T);
        LabMixPass8(Buf, T, C.CR, FillTimes(O, O.Opacity), MaskOn(O));
      finally
        T.Free;
        Own.Free; (* lab14 *)
      end;
    end
    else
    begin
      T := NewBuf(C);
      GC := ChildCtx(C, S, K, True, T, Own); (* lab14: knockouts inside *)
      try
        RenderLevel(GC, S, K - 1, O.Depth + 1, T);
        LabBlendLayer8(Buf, C.CR, T, C.CR.Left, C.CR.Top, True, Mode, FillTimes(O, O.Opacity), MaskOn(O));
      finally
        T.Free;
        Own.Free; (* lab14 *)
      end;
    end;
    Exit;
  end;
  (* a clipping group: the clips painted onto the base's colour taken as
     opaque, the result blended with the base's alpha *)
  if Mode = bmPassThrough then Mode := bmNormal;
  T := NewBuf(C);
  Seed := nil;
  try
    if O.IsGroup then LabGroupIso8(C, S, K, T) (* lab14: knockouts inside *)
    else if LabPlaneSrc8(C.Doc, O) <> nil then (* lab13 *)
      T.CopyRect(LabPlaneSrc8(C.Doc, O), O.Raster.BoundsRect, O.Left - C.CR.Left, O.Top - C.CR.Top)
    else
    begin
      T.CopyRect(O.Raster, O.Raster.BoundsRect, O.Left - C.CR.Left, O.Top - C.CR.Top);
      LabRasterFromRgb8(T);
    end;
    Seed := T.Clone;
    SetAlpha8(Seed, nil);
    SC := ClipFloorCtx(C, O, ClipS, ClipK, NClips, Seed, Floor); (* comp16 *)
    for I := 0 to NClips - 1 do DrawUnit(SC, ClipS[I], ClipK[I], NoClips, NoClips, 0, Seed); (* comp16: SC *)
    SetAlpha8(Seed, T);
    LabBlendLayer8(Buf, C.CR, Seed, C.CR.Left, C.CR.Top, True, Mode, FillTimes(O, O.Opacity), MaskOn(O));
  finally
    T.Free;
    Seed.Free;
    Floor.Free; (* comp16 *)
  end;
end;
(* ---- end lab12 ---- *)

(* ---- compose2 ---- the channels the unit's top object leaves out of the
   blend (Advanced Blending's channel checkboxes, ImgChanBlend): drawn as
   usual, then taken back from the backdrop *)
procedure DrawUnit(const C: TCtx; S, K: Integer; const ClipS, ClipK: TIntArr;
  NClips: Integer; Buf: TRaster);
var
  Off: Cardinal;
  Snap: TRaster;
begin
  (* ---- lab12 ---- *)
  if C.LabBuf and (Buf <> nil) then
  begin
    LabDrawUnit8(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  (* ---- end lab12 ---- *)
  Off := ObjChanOff(C.Doc[K]);
  if (Off = 0) or (Buf = nil) or not C.Doc[K].Visible or FxCapturing(C, C.Doc[K]) then
  begin
    DrawUnitSplit(C, S, K, ClipS, ClipK, NClips, Buf);
    Exit;
  end;
  Snap := Buf.Clone;
  try
    DrawUnitSplit(C, S, K, ClipS, ClipK, NClips, Buf);
    ChanRestore8(C.Doc, Buf, Snap, Off);
  finally
    Snap.Free;
  end;
end;
(* ---- end compose2 ---- *)

(* the top index of the unit whose lowest object is I, within [I..Last] at Depth *)
function UnitTopFrom(Doc: TImgDocument; I, Last, Depth: Integer): Integer;
begin
  Result := I;
  while (Result < Last) and (Doc[Result].Depth > Depth) do Inc(Result);
end;

procedure RenderLevel(const C: TCtx; First, Last, Depth: Integer; Buf: TRaster);
var
  I, K, J, K2, N: Integer;
  ClipS, ClipK: TIntArr;
begin
  I := First;
  while I <= Last do
  begin
    K := UnitTopFrom(C.Doc, I, Last, Depth);
    N := 0;
    ClipS := nil;
    ClipK := nil;
    J := K + 1;
    while J <= Last do
    begin
      K2 := UnitTopFrom(C.Doc, J, Last, Depth);
      if not C.Doc[K2].Clipped then Break;
      SetLength(ClipS, N + 1);
      SetLength(ClipK, N + 1);
      ClipS[N] := J;
      ClipK[N] := K2;
      Inc(N);
      J := K2 + 1;
    end;
    DrawUnit(C, I, K, ClipS, ClipK, N, Buf);
    I := J;
  end;
end;

function NeedsWholeImage(Doc: TImgDocument): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and (Doc[I] is TAdjustmentObject) and
      not TAdjustmentObject(Doc[I]).Pointwise then
    begin
      Result := True;
      Exit;
    end;
  (* ---- compose2 ---- a special fill drawn in two halves (DrawUnitSplit):
     its effects are drawn live, not prepared *)
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and FillSplitNeeded(Doc[I]) and LayerFxActive(Doc[I]) then
    begin
      Result := True;
      Exit;
    end;
  (* ---- end compose2 ---- *)
  (* ---- fxpsd ---- effects of a group or a clipping base are computed from
     its composite: the composite must cover everything *)
  for I := 0 to Doc.Count - 1 do
    if Doc[I].Visible and LayerFxActive(Doc[I]) and
      (Doc[I].IsGroup or ((I + 1 < Doc.Count) and Doc[I + 1].Clipped) or
      (HiFxPrepare and FxHasClips(Doc, I))) and (* hifx16: a clipped group too *)
      not FxPreparable(Doc, I) then (* hifx16: else prepared before the bands *)
    begin
      Result := True;
      Exit;
    end;
  (* ---- end fxpsd ---- *)
end;

(* ---- hifx16 ---- the 8-bit composite in row bands (ImgHiPar), as the
   16-bit compositor: the effects prepared before the bands (ImgFxPrep),
   the adjustments' tables built before them; one band when something
   needs the whole image (a filter adjustment; effects that cannot be
   prepared) *)
type
  TBand8Job = record
    C: TCtx;
    Bands: Integer;
    Dest: TRaster;
  end;
  PBand8Job = ^TBand8Job;

procedure Render8Band(Ctx: Pointer; Band: Integer);
var
  J: PBand8Job;
  C: TCtx;
  H, Y0, Y1: Integer;
  Buf: TRaster;
begin
  J := PBand8Job(Ctx);
  C := J^.C;
  H := RectHeight(J^.C.CR);
  Y0 := J^.C.CR.Top + (Int64(H) * Band) div J^.Bands;
  Y1 := J^.C.CR.Top + (Int64(H) * (Band + 1)) div J^.Bands;
  if Y1 <= Y0 then Exit;
  C.CR.Top := Y0;
  C.CR.Bottom := Y1;
  C.LabBuf := LabStoreFor(C.Doc); (* lab12 *)
  Buf := NewBuf(C);
  try
    RenderLevel(C, 0, C.Doc.Count - 1, 0, Buf);
    if C.LabBuf then LabRasterToRgb8(Buf) (* lab12 *)
    (* ---- comp15 ---- the straight colour Photoshop's premultiplied value
       stands for (ImgComp15) *)
    else if not C.Doc.BlendTrunc8 then CanonStraight8(Buf, Buf.BoundsRect);
    (* ---- end comp15 ---- *)
    J^.Dest.CopyRect(Buf, Buf.BoundsRect, C.CR.Left, C.CR.Top);
  finally
    Buf.Free;
  end;
end;

procedure Fx8CaptureJob(Ctx: Pointer; Job: Integer);
var
  P: PFxJobs;
  Cc: TCtx;
  ClipS, ClipK: TIntArr;
  I: Integer;
begin
  P := PFxJobs(Ctx);
  Cc := PCtx(P^.Owner)^;
  Cc.CR := FxJobArea(Cc.Doc, P^, Job);
  Cc.FxCap := P^.K[Job];
  SetLength(ClipS, P^.N[Job]);
  SetLength(ClipK, P^.N[Job]);
  for I := 0 to P^.N[Job] - 1 do
  begin
    ClipS[I] := P^.ClipS[Job][I];
    ClipK[I] := P^.ClipK[Job][I];
  end;
  DrawUnit(Cc, P^.S[Job], P^.K[Job], ClipS, ClipK, P^.N[Job], nil);
end;

procedure Render8Bands(const C: TCtx; Dest: TRaster);
var
  J: TBand8Job;
  FP: TFxJobs;
begin
  J.C := C;
  J.Dest := Dest;
  if NeedsWholeImage(C.Doc) then J.Bands := 1
  else J.Bands := HiBandCount(RectHeight(C.CR), Int64(RectWidth(C.CR)) * RectHeight(C.CR));
  FP.Items := nil;
  FP.Count := 0;
  try
    if FxIn(C.Doc, 0, C.Doc.Count - 1) then
    begin
      if HiFxPrepare and not NeedsWholeImage(C.Doc) then
      begin
        FxJobsCollect(C.Doc, FP, C.CR);
        J.C.FxPre := @FP;
        FxJobsRun(FP, Fx8CaptureJob, @J.C);
        if FP.Missing then J.Bands := 1;
      end
      else J.Bands := 1;
    end;
    if J.Bands > 1 then WarmAdjustments(C.Doc);
    LabPlanesPrepare(C.Doc, False); (* lab13 *)
    J.C.LabFx := LabFxPrepare8(J.C, 0, C.Doc.Count - 1, 0); (* lab14: before the bands *)
    HiRunBands(Render8Band, @J, J.Bands);
  finally
    FxJobsFree(FP);
    J.C.LabFx.Free; (* lab14 *)
  end;
end;
(* ---- end hifx16 ---- *)

procedure DrawMaskView(Doc: TImgDocument; Dest: TRaster; const CR: TIntRect);
var
  O: TImgObject;
  X, Y: Integer;
  V: Byte;
  M: TLayerMask; (* shapemask *)
  MOwn: Boolean; (* shapemask *)
begin
  O := Doc.ActiveLayer;
  (* ---- shapemask ---- the effective mask: with its density, feather
     and the vector mask it multiplies with (ImgMaskFx.MaskViewMask) *)
  M := nil;
  MOwn := False;
  if (O <> nil) and (O.LayerMask <> nil) then M := MaskViewMask(O, MOwn);
  try
  (* ---- end shapemask ---- *)
  for Y := CR.Top to CR.Bottom - 1 do
    for X := CR.Left to CR.Right - 1 do
    begin
      if M <> nil then V := M.ValueAt(X, Y) (* shapemask *)
      else if (O <> nil) and (O.LayerMask <> nil) then V := O.LayerMask.ValueAt(X, Y)
      else if (O <> nil) and (O is TAdjustmentObject) then V := TAdjustmentObject(O).EffMaskAt(X, Y) (* shapemask *)
      else V := 255;
      Dest.PixelPtr(X, Y)^ := MakePixel(V, V, V, 255);
    end;
  (* ---- shapemask ---- *)
  finally
    if MOwn then M.Free;
  end;
  (* ---- end shapemask ---- *)
end;

function RenderRange(Doc: TImgDocument; First, Last, Depth: Integer; const R: TIntRect): TRaster;
var
  C: TCtx;
begin
  C.Doc := Doc;
  C.CR := R;
  InitKnock(C); (* blendopt *)
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc); (* vecshape *)
  Result := NewBuf(C);
  C.LabBuf := LabStoreFor(Doc); (* lab12 *)
  if C.LabBuf then LabPlanesPrepare(Doc, False); (* lab13 *)
  if C.LabBuf then C.LabFx := LabFxPrepare8(C, First, Last, Depth); (* lab14 *)
  try
  if not RectIsEmpty(R) then RenderLevel(C, First, Last, Depth, Result);
  finally
    C.LabFx.Free; (* lab14 *)
  end;
  if C.LabBuf then LabRasterToRgb8(Result); (* lab12 *)
end;

(* ---- lab12 ---- *)
function RenderRangeLab(Doc: TImgDocument; First, Last, Depth: Integer; const R: TIntRect): TRaster;
var
  C: TCtx;
begin
  Result := nil;
  if not LabStoreFor(Doc) then Exit;
  C.Doc := Doc;
  C.CR := R;
  InitKnock(C);
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc);
  VecMasksPrepare(Doc);
  C.LabBuf := True;
  LabPlanesPrepare(Doc, False); (* lab13 *)
  Result := NewBuf(C);
  C.LabFx := LabFxPrepare8(C, First, Last, Depth); (* lab14 *)
  try
  if not RectIsEmpty(R) then RenderLevel(C, First, Last, Depth, Result);
  finally
    C.LabFx.Free; (* lab14 *)
  end;
end;
(* ---- end lab12 ---- *)

procedure LayersComposite(Doc: TImgDocument; Dest: TRaster; const R: TIntRect; Checker: Boolean);
var
  C: TCtx;
  X, Y: Integer;
  P: PPixel;
  Ch: Byte;
  Bg: TPixel;
begin
  if (Dest.Width <> Doc.Width) or (Dest.Height <> Doc.Height) then Dest.SetSize(Doc.Width, Doc.Height);
  C.Doc := Doc;
  C.CR := IntersectIntRect(R, IntRect(0, 0, Doc.Width, Doc.Height));
  InitKnock(C); (* blendopt *)
  if RectIsEmpty(C.CR) then Exit;
  Doc.SyncLayerMasks;
  MaskFxPrepare(Doc); (* maskfeather (before vecshape: the canvas) *)
  VecMasksPrepare(Doc); (* vecshape *)
  if Doc.MaskView and (Doc.ActiveLayer <> nil) and
    ((Doc.ActiveLayer.LayerMask <> nil) or Doc.ActiveLayer.IsAdjustment) then
  begin
    DrawMaskView(Doc, Dest, C.CR);
    Exit;
  end;
  (* hifx16: a 16-bit document's compositor decides for itself (effects are
     prepared over the whole document there) *)
  if NeedsWholeImage(Doc) and not Doc.IsHiBit then C.CR := IntRect(0, 0, Doc.Width, Doc.Height);
  (* ---- cmykdata ---- a CMYK document from its own inks (ImgCmykComp) *)
  if CmykCompositeTry(Doc, Dest, nil, C.CR) then
  else
  (* ---- end cmykdata ---- *)
  if Doc.IsHiBit then
    (* 16-bit documents: composited at 16 bits, rounded *)
    HiLayersCompositeTo8(Doc, Dest, C.CR)
  else
    Render8Bands(C, Dest); (* hifx16: row bands *)
  if Checker then
    for Y := C.CR.Top to C.CR.Bottom - 1 do
    begin
      P := Dest.PixelPtr(C.CR.Left, Y);
      for X := C.CR.Left to C.CR.Right - 1 do
      begin
        if P^.A < 255 then
        begin
          if ((X shr 3) xor (Y shr 3)) and 1 = 0 then Ch := 255 else Ch := 204;
          Bg := MakePixel(Ch, Ch, Ch);
          if P^.A > 0 then BlendPixel(Bg, P^, bmNormal, 255);
          P^ := Bg;
        end;
        Inc(P);
      end;
    end;
end;

(* ====================================================================== *)
(* merging                                                                 *)
(* ====================================================================== *)

(* replaces the objects Doc[S..K] by Obj *)
procedure ReplaceRange(Doc: TImgDocument; S, K: Integer; Obj: TImgObject);
var
  I: Integer;
begin
  Doc.InsertObjectAt(K + 1, Obj);
  for I := K downto S do Doc.ExtractObjectAt(I).Free;
  Doc.ActiveIndex := S;
end;

function MergeGroup(Doc: TImgDocument; Index: Integer): Boolean;
var
  G, O: TImgObject;
  S: Integer;
  R: TIntRect;
  Ras: TRaster;
  Bg: TRaster; (* shapemask *)
begin
  Result := False;
  if (Index < 0) or (Index >= Doc.Count) or not Doc[Index].IsGroup then Exit;
  G := Doc[Index];
  S := UnitStart(Doc, Index);
  R := IntersectIntRect(UnitBounds(Doc, Index), IntRect(0, 0, Doc.Width, Doc.Height));
  (* ---- shapemask ---- an artboard: its rectangle, the background under *)
  if G.Artboard <> nil then R := IntersectIntRect(ArtRect(G), IntRect(0, 0, Doc.Width, Doc.Height));
  (* ---- end shapemask ---- *)
  if RectIsEmpty(R) then R := IntRect(0, 0, 1, 1);
  if S < Index then Ras := RenderRange(Doc, S, Index - 1, G.Depth + 1, R)
  else Ras := TRaster.Create(RectWidth(R), RectHeight(R));
  (* ---- shapemask ---- *)
  if G.Artboard <> nil then
  begin
    Bg := TRaster.Create(Ras.Width, Ras.Height);
    Bg.Clear(MakePixel(0, 0, 0, 0));
    ArtboardPaintBg8(G, Bg, R.Left, R.Top);
    Bg.Draw(Ras, 0, 0);
    Ras.Free;
    Ras := Bg;
  end;
  (* ---- end shapemask ---- *)
  O := TImgObject.Create(G.Name, 0, 0);
  O.Raster.Free;
  O.Raster := Ras;
  O.Left := R.Left;
  O.Top := R.Top;
  O.Opacity := G.Opacity;
  O.Visible := G.Visible;
  O.Locked := G.Locked;
  O.BlendMode := G.BlendMode;
  if O.BlendMode = bmPassThrough then O.BlendMode := bmNormal;
  O.Depth := G.Depth;
  O.Clipped := G.Clipped;
  if G.LayerMask <> nil then
  begin
    G.LayerMask.SyncToOwner(G);
    O.LayerMask := TLayerMask(G.LayerMask.Clone);
    O.LayerMask.OwnerLeft := O.Left;
    O.LayerMask.OwnerTop := O.Top;
  end;
  ReplaceRange(Doc, S, Index, O);
  Doc.NormalizeDepths;
  Doc.Changed;
  Result := True;
end;

procedure BakeLayerStructure(Doc: TImgDocument);
var
  I, J, S: Integer;
  R: TIntRect;
  Ras: TRaster;
  O, B: TImgObject;
begin
  I := Doc.Count - 1;
  while I >= 0 do
  begin
    if Doc[I].IsGroup and (Doc[I].Depth = 0) then
    begin
      S := UnitStart(Doc, I);
      MergeGroup(Doc, I);
      I := S - 1;
    end
    else
      Dec(I);
  end;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].LayerMask <> nil then ApplyLayerMask(Doc, I);
  I := 0;
  while I < Doc.Count do
  begin
    J := I + 1;
    while (J < Doc.Count) and Doc[J].Clipped do Inc(J);
    if (J > I + 1) and not Doc[I].Clipped then
    begin
      B := Doc[I];
      R := IntRect(0, 0, Doc.Width, Doc.Height);
      Ras := RenderRange(Doc, I, J - 1, 0, R);
      O := TImgObject.Create(B.Name, 0, 0);
      O.Raster.Free;
      O.Raster := Ras;
      O.Left := R.Left;
      O.Top := R.Top;
      O.Visible := B.Visible;
      O.BlendMode := B.BlendMode;
      if O.BlendMode = bmPassThrough then O.BlendMode := bmNormal;
      ReplaceRange(Doc, I, J - 1, O);
    end;
    Inc(I);
  end;
  for I := 0 to Doc.Count - 1 do
  begin
    Doc[I].Clipped := False;
    Doc[I].Depth := 0;
  end;
  Doc.Changed;
end;

function LayerMergeDown(Doc: TImgDocument; Index: Integer): Boolean;
var
  Up, Lo, O: TImgObject;
  LT, LS: Integer;
  R: TIntRect;
  Ras: TRaster;
  KeepMode: TBlendMode;
  KeepClip: Boolean;
begin
  Result := True;
  Up := Doc[Index];
  if Up.IsGroup then
  begin
    MergeGroup(Doc, Index);
    Exit;
  end;
  LT := Index - 1;
  if Doc[LT].Depth <> Up.Depth then Exit;  (* bottom of a group: nothing below in it *)
  Lo := Doc[LT];
  if Lo.IsGroup then Exit;                 (* merge into a group: not offered *)
  if (Up.LayerMask = nil) and (Lo.LayerMask = nil) and not Up.Clipped and not Lo.Clipped and
    (Up.Depth = 0) then
  begin
    Result := False; (* ImgCore's plain merge *)
    Exit;
  end;
  if Up.IsAdjustment or Lo.IsAdjustment then
  begin
    Result := False;
    Exit;
  end;
  LS := LT;
  R := UnionIntRect(Up.DocRect, Lo.DocRect);
  if Up.Clipped then R := Lo.DocRect;
  R := IntersectIntRect(R, IntRect(-MaxInt div 4, -MaxInt div 4, MaxInt div 4, MaxInt div 4));
  if RectIsEmpty(R) then R := IntRect(Lo.Left, Lo.Top, Lo.Left + 1, Lo.Top + 1);
  (* the lower object draws as Normal (as ImgCore's merge), unclipped *)
  KeepMode := Lo.BlendMode;
  KeepClip := Lo.Clipped;
  Lo.BlendMode := bmNormal;
  Lo.Clipped := False;
  try
    Ras := RenderRange(Doc, LS, Index, Up.Depth, R);
  finally
    Lo.BlendMode := KeepMode;
    Lo.Clipped := KeepClip;
  end;
  O := TImgObject.Create(Lo.Name, 0, 0);
  O.Raster.Free;
  O.Raster := Ras;
  O.Left := R.Left;
  O.Top := R.Top;
  O.Depth := Lo.Depth;
  O.Clipped := Lo.Clipped;
  O.Locked := Lo.Locked;
  ReplaceRange(Doc, LS, Index, O);
  Doc.NormalizeDepths;
  Doc.Changed;
end;

(* ====================================================================== *)
(* .fxp chunks                                                             *)
(* ====================================================================== *)

procedure PutU8(S: TStream; V: Byte);
begin
  S.WriteBuffer(V, 1);
end;

procedure PutI32(S: TStream; V: Integer);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B, 4);
end;

type
  TChunkRd = record
    D: TBytes;
    P, Lim: Integer;
    Ok: Boolean;
  end;

function GetU8(var R: TChunkRd): Integer;
begin
  if R.P >= R.Lim then
  begin
    R.Ok := False;
    Result := 0;
    Exit;
  end;
  Result := R.D[R.P];
  Inc(R.P);
end;

function GetI32(var R: TChunkRd): Integer;
var
  V: Cardinal;
begin
  V := Cardinal(GetU8(R));
  V := V or (Cardinal(GetU8(R)) shl 8);
  V := V or (Cardinal(GetU8(R)) shl 16);
  V := V or (Cardinal(GetU8(R)) shl 24);
  Result := Integer(V);
end;

procedure SaveGroupsChunk(Doc: TImgDocument; Data: TStream);
var
  I, N: Integer;
  O: TImgObject;
  F: Byte;
begin
  N := 0;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].IsGroup or (Doc[I].Depth > 0) or Doc[I].Clipped then Inc(N);
  if N = 0 then Exit;
  PutI32(Data, N);
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    if not (O.IsGroup or (O.Depth > 0) or O.Clipped) then Continue;
    F := 0;
    if O.IsGroup then F := F or 1;
    if (O is TImgGroup) and TImgGroup(O).Collapsed then F := F or 2;
    if O.Clipped then F := F or 4;
    PutI32(Data, I);
    PutU8(Data, F);
    PutI32(Data, O.Depth);
  end;
end;

procedure LoadGroupsChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  R: TChunkRd;
  N, I, Idx, F, D: Integer;
  Old: TImgObject;
  G: TImgGroup;
begin
  R.D := Data;
  R.P := Ofs;
  R.Lim := Ofs + Len;
  R.Ok := True;
  N := GetI32(R);
  for I := 0 to N - 1 do
  begin
    Idx := GetI32(R);
    F := GetU8(R);
    D := GetI32(R);
    if not R.Ok then Break;
    if (Idx < 0) or (Idx >= Doc.Count) then Continue;
    Old := Doc[Idx];
    if (F and 1) <> 0 then
    begin
      G := TImgGroup.CreateGroup(Old.Name);
      G.Left := Old.Left;
      G.Top := Old.Top;
      G.Opacity := Old.Opacity;
      G.Visible := Old.Visible;
      G.Locked := Old.Locked;
      G.BlendMode := Old.BlendMode;
      G.CopyLayerProps(Old);
      G.Collapsed := (F and 2) <> 0;
      Doc.ReplaceObject(Idx, G);
      Old := G;
    end;
    Old.Clipped := (F and 4) <> 0;
    Old.Depth := Max(0, Min(D, 1000));
  end;
  Doc.NormalizeDepths;
end;

(* 'LMIX': how the document mixes: version, flags (1 = Lab mixing), text
   gamma * 1000, then the objects whose edges use the text gamma *)
procedure SaveMixChunk(Doc: TImgDocument; Data: TStream);
var
  I, N: Integer;
begin
  N := 0;
  for I := 0 to Doc.Count - 1 do
    if Doc[I].TextGammaBlend then Inc(N);
  if not Doc.LabBlend and (N = 0) and (Abs(Doc.TextGamma - 1) < 0.0005) then Exit;
  PutU8(Data, 1);
  PutU8(Data, Ord(Doc.LabBlend));
  PutI32(Data, Round(Doc.TextGamma * 1000));
  PutI32(Data, N);
  for I := 0 to Doc.Count - 1 do
    if Doc[I].TextGammaBlend then PutI32(Data, I);
end;

procedure LoadMixChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  R: TChunkRd;
  V, F, G, N, I, Idx: Integer;
begin
  R.D := Data;
  R.P := Ofs;
  R.Lim := Ofs + Len;
  R.Ok := True;
  V := GetU8(R);
  if V < 1 then Exit;
  F := GetU8(R);
  G := GetI32(R);
  N := GetI32(R);
  if not R.Ok then Exit;
  Doc.LabBlend := (F and 1) <> 0;
  if (G >= 100) and (G <= 10000) then Doc.TextGamma := G / 1000;
  for I := 0 to N - 1 do
  begin
    Idx := GetI32(R);
    if not R.Ok then Break;
    if (Idx >= 0) and (Idx < Doc.Count) then Doc[Idx].TextGammaBlend := True;
  end;
end;

procedure SaveMasksChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  M: TLayerMask;
  V, Pk: TBytes;
  F: Byte;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    M := Doc[I].LayerMask;
    if M = nil then Continue;
    M.SyncToOwner(Doc[I]);
    PutI32(Data, I);
    PutI32(Data, M.Left);
    PutI32(Data, M.Top);
    PutU8(Data, M.DefaultColor);
    F := 0;
    if M.Enabled then F := F or 1;
    if M.Linked then F := F or 2;
    PutU8(Data, F);
    PutI32(Data, M.OwnerLeft);
    PutI32(Data, M.OwnerTop);
    PutI32(Data, M.Raster.Width);
    PutI32(Data, M.Raster.Height);
    V := LayerMaskValues(M, M.DocRect);
    Pk := PackBitsEncode(V, Length(V));
    PutI32(Data, Length(Pk));
    if Length(Pk) > 0 then Data.WriteBuffer(Pk[0], Length(Pk));
  end;
end;

procedure LoadMasksChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  R: TChunkRd;
  Idx, L, T, Def, F, OL, OT, W, H, PL: Integer;
  V: TBytes;
  M: TLayerMask;
begin
  R.D := Data;
  R.P := Ofs;
  R.Lim := Ofs + Len;
  R.Ok := True;
  while R.Ok and (R.P + 34 <= R.Lim) do
  begin
    Idx := GetI32(R);
    L := GetI32(R);
    T := GetI32(R);
    Def := GetU8(R);
    F := GetU8(R);
    OL := GetI32(R);
    OT := GetI32(R);
    W := GetI32(R);
    H := GetI32(R);
    PL := GetI32(R);
    if (not R.Ok) or (W < 0) or (H < 0) or (Int64(W) * H > 1 shl 30) or (PL < 0) or
      (PL > R.Lim - R.P) then Break;
    V := nil;
    SetLength(V, W * H);
    if W * H > 0 then PackBitsDecode(R.D, R.P, PL, V, W * H);
    Inc(R.P, PL);
    if (Idx < 0) or (Idx >= Doc.Count) then Continue;
    M := MakeLayerMask(V, IntRect(L, T, L + W, T + H), Def);
    M.Enabled := (F and 1) <> 0;
    M.Linked := (F and 2) <> 0;
    M.OwnerLeft := OL;
    M.OwnerTop := OT;
    M.Name := Doc[Idx].Name + ' mask';
    Doc[Idx].LayerMask.Free;
    Doc[Idx].LayerMask := M;
    VecMaskAdoptUser(Doc[Idx]); (* maskfeather: an older file's density / feather *)
  end;
end;

initialization
  LayerCompositeProc := LayersComposite;
  LayerMergeDownProc := LayerMergeDown;
  RegisterFxpChunk('LGRP', SaveGroupsChunk, LoadGroupsChunk);
  RegisterFxpChunk('LMSK', SaveMasksChunk, LoadMasksChunk);
  RegisterFxpChunk('LMDF', SaveMaskFxChunk, LoadMaskFxChunk); (* maskfeather: after LMSK *)
  RegisterFxpLateChunk('AMDF', SaveAdjMaskFxChunk, LoadAdjMaskFxChunk); (* shapemask: adjustment masks *)
  RegisterFxpChunk('LMIX', SaveMixChunk, LoadMixChunk);
  RegisterFxpChunk(FxpChunkBlendTrunc, SaveBlendTruncChunk, LoadBlendTruncChunk); (* comp15 *)
  GFxLock := TMultiReadExclusiveWriteSynchronizer.Create; (* hifx16 *)

finalization
  FreeAndNil(GFxLock); (* hifx16 *)

end.
