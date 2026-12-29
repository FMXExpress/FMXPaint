program TestLayers;

(*
  FMXPaint - engine tests for ImgLayers: layer groups, layer masks and
  clipping masks.

  Compositing is checked against references built from plain
  ImgCore operations (an isolated group = its children flattened, then
  drawn as one layer; a mask = alpha multiplied; a clipping group = clip
  drawn on the base taken as opaque, then the base's alpha), and the
  partial (rectangle) compositor against the full one. Then the group
  commands, clipping and mask commands, merge, flatten, the .fxp round
  trip (and what an older reader sees), undo, the mask edit target and
  image geometry with masks. The PSD side (psd-tools as the reference) is
  in TestFormatsPsd.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgUndo, ImgFile, ImgAdjust,
  ImgPaint, ImgMacro, ImgHiBit;

var
  Passed, Failed: Integer;
  Seed: Cardinal = 777;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function NoiseObj(const Name: string; W, H, L, T: Integer; Alpha: Boolean): TImgObject;
var
  X, Y: Integer;
begin
  Result := TImgObject.Create(Name, W, H);
  Result.Left := L;
  Result.Top := T;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if Alpha then
        Result.Raster[X, Y] := MakePixel(Rnd(256), Rnd(256), Rnd(256), Rnd(256))
      else
        Result.Raster[X, Y] := MakePixel(Rnd(256), Rnd(256), Rnd(256), 255);
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
  P, Q: TPixel;
begin
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(9999);
  Result := 0;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    if (P.A = 0) and (Q.A = 0) then Continue;
    Result := Max(Result, Abs(P.A - Q.A));
    Result := Max(Result, Abs(P.R - Q.R));
    Result := Max(Result, Abs(P.G - Q.G));
    Result := Max(Result, Abs(P.B - Q.B));
  end;
end;

function Comp(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

(* doc: background, A, B (in a group G), C on top *)
function MakeGroupDoc(GroupMode: TBlendMode; GroupOpacity: Byte): TImgDocument;
var
  G: TImgGroup;
  A, B, C: TImgObject;
begin
  Seed := 777; (* the same pixels every time *)
  Result := TImgDocument.Create(40, 30, clWhitePx);
  Result.ReplaceObject(0, NoiseObj('Background', 40, 30, 0, 0, False));
  A := NoiseObj('A', 20, 15, 3, 4, True);
  A.BlendMode := bmMultiply;
  B := NoiseObj('B', 25, 18, 12, 9, True);
  B.BlendMode := bmScreen;
  B.Opacity := 200;
  C := NoiseObj('C', 10, 10, 25, 2, True);
  Result.AddObject(A);
  Result.AddObject(B);
  Result.AddObject(C);
  (* group A and B *)
  Check(GroupRange(Result, 1, 2, 'G'), 'group two objects');
  G := TImgGroup(Result[3]);
  G.BlendMode := GroupMode;
  G.Opacity := GroupOpacity;
end;

procedure TestComposite;
var
  D, Ref: TImgDocument;
  R1, R2, Iso: TRaster;
  G: TImgObject;
  Part: TRaster;
  E: Integer;
begin
  (* isolated group (Normal, 60 %) = children flattened alone, then drawn *)
  D := MakeGroupDoc(bmNormal, 153);
  try
    Check((D.Count = 5) and D[3].IsGroup and (D[1].Depth = 1) and (D[2].Depth = 1) and (D[4].Depth = 0),
      'group structure: header above its children');
    R1 := Comp(D);
    Iso := TRaster.Create(40, 30);
    Iso.Draw(D[1].Raster, D[1].Left, D[1].Top, D[1].Opacity, D[1].BlendMode);
    Iso.Draw(D[2].Raster, D[2].Left, D[2].Top, D[2].Opacity, D[2].BlendMode);
    R2 := TRaster.Create(40, 30);
    R2.Draw(D[0].Raster, 0, 0, 255, bmNormal);
    R2.Draw(Iso, 0, 0, 153, bmNormal);
    R2.Draw(D[4].Raster, D[4].Left, D[4].Top, 255, bmNormal);
    E := MaxDiff(R1, R2);
    Check(E <= 1, Format('isolated group = children flattened then drawn (max %d)', [E]));
    (* the rectangle compositor gives the same pixels *)
    Part := TRaster.Create(40, 30);
    D.CompositeRect(Part, IntRect(5, 5, 23, 17), False);
    D.CompositeRect(Part, IntRect(0, 0, 40, 5), False);
    D.CompositeRect(Part, IntRect(0, 5, 5, 30), False);
    D.CompositeRect(Part, IntRect(5, 17, 40, 30), False);
    D.CompositeRect(Part, IntRect(23, 5, 40, 17), False);
    Check(MaxDiff(Part, R1) = 0, 'partial composites match the full one');
    Part.Free;
    R1.Free;
    R2.Free;
    Iso.Free;
  finally
    D.Free;
  end;
  (* pass-through at 100 % = no group at all *)
  D := MakeGroupDoc(bmPassThrough, 255);
  Ref := MakeGroupDoc(bmPassThrough, 255);
  try
    UngroupAt(Ref, 3);
    Check((Ref.Count = 4) and (Ref[1].Depth = 0), 'ungroup restores the flat list');
    Check(not Ref.HasLayerStructure, 'flat document needs no structured compositor');
    R1 := Comp(D);
    R2 := Comp(Ref);
    E := MaxDiff(R1, R2);
    Check(E = 0, Format('pass-through group at 100 %% = ungrouped (max %d)', [E]));
    R1.Free;
    R2.Free;
    (* pass-through at 50 %: the children over the backdrop, mixed back *)
    D[3].Opacity := 128;
    R1 := Comp(D);
    Iso := TRaster.Create(40, 30);
    Iso.Draw(D[0].Raster, 0, 0, 255, bmNormal);
    R2 := Iso.Clone;
    R2.Draw(D[1].Raster, D[1].Left, D[1].Top, D[1].Opacity, D[1].BlendMode);
    R2.Draw(D[2].Raster, D[2].Left, D[2].Top, D[2].Opacity, D[2].BlendMode);
    Iso.Draw(R2, 0, 0, 128, bmNormal);  (* opaque backdrop: a plain lerp *)
    Iso.Draw(D[4].Raster, D[4].Left, D[4].Top, 255, bmNormal);
    E := MaxDiff(R1, Iso);
    Check(E <= 1, Format('pass-through group at 50 %% (max %d)', [E]));
    (* isolated Multiply group differs from pass-through when children blend *)
    D[3].Opacity := 255;
    D[3].BlendMode := bmNormal;
    R2.Free;
    R2 := Comp(D);
    Check(MaxDiff(R1, R2) > 10, 'isolated and pass-through groups differ with blending children');
    R1.Free;
    R2.Free;
    Iso.Free;
    (* hidden group hides its children *)
    D[3].Visible := False;
    R1 := Comp(D);
    R2 := TRaster.Create(40, 30);
    R2.Draw(D[0].Raster, 0, 0, 255, bmNormal);
    R2.Draw(D[4].Raster, D[4].Left, D[4].Top, 255, bmNormal);
    Check(MaxDiff(R1, R2) = 0, 'hidden group hides its children');
    R1.Free;
    R2.Free;
  finally
    D.Free;
    Ref.Free;
  end;
  (* nested groups *)
  D := MakeGroupDoc(bmNormal, 255);
  try
    Check(GroupRange(D, 2, 2, 'Inner'), 'nested group');
    Check((D[3].IsGroup) and (D[3].Depth = 1) and (D[2].Depth = 2) and (D[4].IsGroup) and (D[4].Depth = 0),
      'nested depths');
    Check(ParentGroup(D, 2) = 3, 'parent of a nested child');
    Check(ParentGroup(D, 3) = 4, 'parent of the inner group');
    Check(UnitStart(D, 4) = 1, 'outer unit spans the inner group');
    G := D[3];
    G.Opacity := 100;
    G.BlendMode := bmNormal; (* isolated (a new group is Pass Through) *)
    R1 := Comp(D);
    Iso := TRaster.Create(40, 30);
    Iso.Draw(D[1].Raster, D[1].Left, D[1].Top, D[1].Opacity, D[1].BlendMode);
    R2 := TRaster.Create(40, 30);
    R2.Draw(D[2].Raster, D[2].Left, D[2].Top, D[2].Opacity, D[2].BlendMode);
    Iso.Draw(R2, 0, 0, 100, bmNormal);
    R2.Free;
    R2 := TRaster.Create(40, 30);
    R2.Draw(D[0].Raster, 0, 0, 255, bmNormal);
    R2.Draw(Iso, 0, 0, 255, bmNormal);
    R2.Draw(D[5].Raster, D[5].Left, D[5].Top, 255, bmNormal);
    E := MaxDiff(R1, R2);
    Check(E <= 1, Format('nested isolated groups (max %d)', [E]));
    R1.Free;
    R2.Free;
    Iso.Free;
  finally
    D.Free;
  end;
end;

procedure TestClipAndMask;
var
  D: TImgDocument;
  Base, Clip, Clip2: TImgObject;
  R1, R2, T: TRaster;
  X, Y, E: Integer;
  P: TPixel;
  Ok: Boolean;
begin
  D := TImgDocument.Create(30, 30, clWhitePx);
  try
    D.ReplaceObject(0, NoiseObj('Background', 30, 30, 0, 0, False));
    Base := NoiseObj('Base', 12, 12, 5, 5, True);
    Clip := NoiseObj('Clip', 30, 30, 0, 0, True);
    Clip.BlendMode := bmOverlay;
    D.AddObject(Base);
    D.AddObject(Clip);
    Check(SetClipped(D, 2, True), 'create clipping mask');
    Check(ClipBase(D, 2) = 1, 'clip base found');
    Check(not SetClipped(D, 0, True), 'the bottom object cannot be clipped');
    R1 := Comp(D);
    (* reference: clip drawn on the base taken as opaque, base alpha back *)
    T := Base.Raster.Clone;
    for Y := 0 to 11 do
      for X := 0 to 11 do
      begin
        P := T[X, Y];
        P.A := 255;
        T[X, Y] := P;
      end;
    T.Draw(Clip.Raster, -5, -5, 255, bmOverlay);
    for Y := 0 to 11 do
      for X := 0 to 11 do
      begin
        P := T[X, Y];
        P.A := Base.Raster[X, Y].A;
        T[X, Y] := P;
      end;
    R2 := TRaster.Create(30, 30);
    R2.Draw(D[0].Raster, 0, 0, 255, bmNormal);
    R2.Draw(T, 5, 5, 255, bmNormal);
    E := MaxDiff(R1, R2);
    Check(E <= 1, Format('clipping mask: clip shows only inside the base (max %d)', [E]));
    Ok := True;
    for Y := 0 to 29 do
      for X := 0 to 29 do
        if ((X < 5) or (Y < 5) or (X >= 17) or (Y >= 17)) and
          ((R1[X, Y].R <> D[0].Raster[X, Y].R) or (R1[X, Y].G <> D[0].Raster[X, Y].G)) then Ok := False;
    Check(Ok, 'nothing of the clip outside the base');
    R1.Free;
    R2.Free;
    T.Free;
    (* a second clip stacks on the same base *)
    Clip2 := NoiseObj('Clip2', 8, 8, 0, 0, True);
    D.ActiveIndex := 2;
    D.AddObject(Clip2);
    SetClipped(D, 3, True);
    Check(ClipBase(D, 3) = 1, 'two clips on one base');
    (* hiding the base hides the clipping group *)
    Base.Visible := False;
    R1 := Comp(D);
    Check(MaxDiff(R1, D[0].Raster) = 0, 'hidden base hides its clipped objects');
    R1.Free;
    Base.Visible := True;
    SetClipped(D, 3, False);
    SetClipped(D, 2, False);
    Check(not D.HasLayerStructure, 'clipping released');

    (* layer mask: hide the left half of the base *)
    Check(AddLayerMask(D, 1, miRevealAll), 'add a reveal-all mask');
    Check(not AddLayerMask(D, 1, miRevealAll), 'one mask per object');
    for Y := 0 to D.Height - 1 do
      for X := 0 to 10 do
        Base.LayerMask.Raster[X, Y] := clBlackPx;
    D[2].Visible := False;
    D[3].Visible := False;
    R1 := Comp(D);
    R2 := TRaster.Create(30, 30);
    R2.Draw(D[0].Raster, 0, 0, 255, bmNormal);
    T := Base.Raster.Clone;
    for Y := 0 to 11 do
      for X := 0 to 5 do
      begin
        P := T[X, Y];
        P.A := 0;
        T[X, Y] := P;
      end;
    R2.Draw(T, 5, 5, 255, bmNormal);
    E := MaxDiff(R1, R2);
    Check(E <= 1, Format('layer mask hides where black (max %d)', [E]));
    (* disabled mask: as if none *)
    SetMaskEnabled(D, 1, False);
    R1.Free;
    R1 := Comp(D);
    R2.Free;
    R2 := TRaster.Create(30, 30);
    R2.Draw(D[0].Raster, 0, 0, 255, bmNormal);
    R2.Draw(Base.Raster, 5, 5, 255, bmNormal);
    Check(MaxDiff(R1, R2) = 0, 'disabled mask is ignored');
    SetMaskEnabled(D, 1, True);
    (* linked mask follows a move; unlinked does not *)
    Base.Left := Base.Left + 3;
    D.SyncLayerMasks;
    Check(Base.LayerMask.Left = 3, 'linked mask follows the object');
    SetMaskLinked(D, 1, False);
    Base.Left := Base.Left - 3;
    D.SyncLayerMasks;
    Check(Base.LayerMask.Left = 3, 'unlinked mask stays');
    SetMaskLinked(D, 1, True);
    Base.Left := Base.Left + 3;
    (* mask target: Active is the mask *)
    D.ActiveIndex := 1;
    D.MaskTarget := True;
    Check(D.Active = Base.LayerMask, 'mask target: Active returns the layer mask');
    Check(D.ActiveLayer = Base, 'ActiveLayer is still the object');
    D.MaskTarget := False;
    Check(D.Active = Base, 'pixel target again');
    (* mask view *)
    D.MaskView := True;
    R1.Free;
    R1 := Comp(D);
    Check((R1[8, 8].R = 0) and (R1[20, 20].R = 255) and (R1[1, 1].R = 255), 'mask view shows the mask alone');
    D.MaskView := False;
    (* apply the mask *)
    Check(ApplyLayerMask(D, 1), 'apply mask');
    Check((Base.LayerMask = nil) and (Base.Raster[0, 0].A = 0) and
      (Base.Raster[11, 11].A = NoiseObj('x', 1, 1, 0, 0, False).Raster[0, 0].A * 0 + Base.Raster[11, 11].A),
      'applied mask is in the alpha');
    Check(AddLayerMask(D, 1, miHideAll), 'hide-all mask');
    Check(Base.LayerMask.ValueAt(8, 8) = 0, 'hide-all mask is black');
    D.Mask.Clear;
    for Y := 0 to 9 do
      for X := 0 to 9 do D.Mask[X, Y] := 255;
    DeleteLayerMask(D, 1);
    Check(AddLayerMask(D, 1, miFromSelection), 'mask from selection');
    Check((Base.LayerMask.ValueAt(2, 2) = 255) and (Base.LayerMask.ValueAt(20, 20) = 0), 'mask = selection');
    R1.Free;
    R2.Free;
    T.Free;
  finally
    D.Free;
  end;
end;

procedure TestAdjustInGroup;
var
  D, Ref: TImgDocument;
  P: TAdjustParams;
  R1, R2: TRaster;
  E: Integer;
begin
  (* an adjustment inside an isolated group changes only the group's content *)
  D := MakeGroupDoc(bmNormal, 255);
  Ref := MakeGroupDoc(bmNormal, 255);
  try
    P := AdjustDefaults(akInvert);
    D.ActiveIndex := 2;
    AddAdjustmentLayer(D, P);
    Check((D.Count = 6) and D[3].IsAdjustment and (D[3].Depth = 1), 'adjustment added inside the group');
    R1 := Comp(D);
    (* reference: invert the children's pixels, alpha kept *)
    ApplyAdjustParams(Ref[1].Raster, P);
    ApplyAdjustParams(Ref[2].Raster, P);
    Ref[1].BlendMode := bmMultiply;
    R2 := TRaster.Create(40, 30);
    R2.Draw(Ref[0].Raster, 0, 0, 255, bmNormal);
    (* the group composite, inverted *)
    R2.Free;
    R2 := RenderRange(D, 1, 2, 1, IntRect(0, 0, 40, 30));
    ApplyAdjustParams(R2, P);
    Ref.Free;
    Ref := TImgDocument.Create(40, 30, clWhitePx);
    Ref.ReplaceObject(0, D[0].Clone);
    Ref.AddObject(TImgObject.Create('g', 40, 30));
    Ref[1].Raster.Assign(R2);
    Ref.AddObject(D[5].Clone);
    Ref[2].Depth := 0;
    R2.Free;
    R2 := Comp(Ref);
    E := MaxDiff(R1, R2);
    Check(E <= 1, Format('adjustment in a group applies to what is below it in the group (max %d)', [E]));
    R1.Free;
    R2.Free;
  finally
    D.Free;
    Ref.Free;
  end;
end;

(* Photoshop's rules for two kinds of clipping base: layers clipped to an
   adjustment paint onto the adjusted colours, through the adjustment's
   coverage (the alpha below is kept); a Pass Through group as the base
   gives its composite over the backdrop, inside the group's own coverage *)
procedure TestClipBases;
var
  D: TImgDocument;
  O, K: TImgObject;
  R: TRaster;
  X, Y: Integer;
  G: TImgGroup;
  Ok: Boolean;
begin
  D := TImgDocument.Create(10, 10, clTransparentPx);
  try
    O := D[0];
    O.Raster.Clear(clTransparentPx);
    for Y := 0 to 9 do
      for X := 0 to 4 do O.Raster[X, Y] := MakePixel(200, 100, 50, 255);
    D.ActiveIndex := 0;
    AddAdjustmentLayer(D, AdjustDefaults(akInvert));
    K := TImgObject.Create('Black', 10, 10);
    K.Raster.Clear(MakePixel(0, 0, 0, 255));
    K.Opacity := 128;
    D.AddObject(K);
    Check(SetClipped(D, 2, True), 'clip a layer to an adjustment');
    R := Comp(D);
    Ok := (Abs(R[2, 2].R - 27) <= 1) and (Abs(R[2, 2].G - 77) <= 1) and (Abs(R[2, 2].B - 102) <= 1) and
      (R[2, 2].A = 255) and (R[7, 7].A = 0);
    Check(Ok, Format('clip onto an adjustment: half black over the inverted colour (%d,%d,%d,%d), nothing where there was nothing (alpha %d)',
      [R[2, 2].R, R[2, 2].G, R[2, 2].B, R[2, 2].A, R[7, 7].A]));
    R.Free;
  finally
    D.Free;
  end;
  D := TImgDocument.Create(10, 10, clWhitePx);
  try
    O := TImgObject.Create('Red', 4, 4);
    O.Left := 2;
    O.Top := 2;
    O.Raster.Clear(MakePixel(255, 0, 0, 255));
    O.BlendMode := bmDifference;
    D.AddObject(O);
    Check(GroupRange(D, 1, 1, 'G'), 'group the difference layer');
    G := TImgGroup(D[2]);
    G.BlendMode := bmPassThrough;
    K := TImgObject.Create('White', 10, 10);
    K.Raster.Clear(MakePixel(255, 255, 255, 255));
    K.BlendMode := bmMultiply;
    D.AddObject(K);
    Check(SetClipped(D, 3, True), 'clip a layer to a pass-through group');
    R := Comp(D);
    Ok := (R[3, 3].R = 0) and (R[3, 3].G = 255) and (R[3, 3].B = 255) and
      (R[8, 8].R = 255) and (R[8, 8].G = 255) and (R[8, 8].B = 255);
    Check(Ok, Format('clip onto a pass-through group sees its composite over the backdrop (%d,%d,%d), limited to the group (%d,%d,%d)',
      [R[3, 3].R, R[3, 3].G, R[3, 3].B, R[8, 8].R, R[8, 8].G, R[8, 8].B]));
    R.Free;
  finally
    D.Free;
  end;
end;

procedure TestCommands;
var
  D, L: TImgDocument;
  R1, R2: TRaster;
  S: TMemoryStream;
  U: TUndoStack;
  E, N, I: Integer;
  G: TImgGroup;
begin
  D := MakeGroupDoc(bmNormal, 180);
  try
    AddLayerMask(D, 2, miRevealAll);
    D[2].LayerMask.Raster[20, 15] := clBlackPx;
    SetClipped(D, 2, True);
    TImgGroup(D[3]).Collapsed := True;
    Check(IsHiddenByCollapse(D, 1) and not IsHiddenByCollapse(D, 3), 'collapsed group hides its rows');
    R1 := Comp(D);
    (* .fxp round trip *)
    S := TMemoryStream.Create;
    try
      SaveNativeToStream(D, S);
      S.Position := 0;
      L := LoadNativeFromStream(S);
      try
        Check((L.Count = D.Count) and L[3].IsGroup and TImgGroup(L[3]).Collapsed and
          (L[3].BlendMode = bmNormal) and (L[3].Opacity = 180) and (L[1].Depth = 1) and L[2].Clipped and
          (L[2].LayerMask <> nil) and (L[2].LayerMask.ValueAt(20, 15) = 0), '.fxp keeps groups, clipping and masks');
        R2 := Comp(L);
        Check(MaxDiff(R1, R2) = 0, '.fxp round trip composites the same');
        R2.Free;
      finally
        L.Free;
      end;
    finally
      S.Free;
    end;
    (* undo *)
    U := TUndoStack.Create(D);
    try
      U.Push('Ungroup');
      UngroupAt(D, 3);
      Check(GroupCount(D) = 0, 'ungrouped');
      U.Push('Delete mask');
      DeleteLayerMask(D, 2);
      U.Undo;
      Check(D[2].LayerMask <> nil, 'undo restores the mask');
      U.Undo;
      Check((GroupCount(D) = 1) and D[3].IsGroup and TImgGroup(D[3]).Collapsed and (D[1].Depth = 1) and D[2].Clipped,
        'undo restores the group');
      R2 := Comp(D);
      Check(MaxDiff(R1, R2) = 0, 'undo composites the same');
      R2.Free;
      U.Redo;
      Check(GroupCount(D) = 0, 'redo');
      U.Undo;
    finally
      U.Free;
    end;
    (* merge group: one object that looks the same *)
    Check(MergeGroup(D, 3), 'merge group');
    Check((D.Count = 3) and not D[1].IsGroup and (D[1].Depth = 0), 'merged group is one object');
    R2 := Comp(D);
    E := MaxDiff(R1, R2);
    Check(E <= 1, Format('merged group looks the same (max %d)', [E]));
    R2.Free;
    R1.Free;
  finally
    D.Free;
  end;
  (* move into / out of a group; delete group with / without contents *)
  D := MakeGroupDoc(bmNormal, 255);
  try
    Check(MoveIntoGroup(D, 4, 3), 'move into group');
    Check((D[3].Depth = 1) and (D[4].IsGroup) and (D[3].Name = 'C'), 'moved to the top of the group');
    Check(MoveOutOfGroup(D, 3), 'move out of group');
    Check((D[4].Name = 'C') and (D[4].Depth = 0) and D[3].IsGroup, 'moved above the group');
    Check(not MoveIntoGroup(D, 3, 3), 'a group does not move into itself');
    N := D.Count;
    I := DuplicateUnit(D, 3);
    Check((D.Count = N + 3) and D[I].IsGroup and (UnitStart(D, I) = 4), 'duplicate a group with its children');
    Check(DeleteGroup(D, I, True) and (D.Count = N), 'delete group with contents');
    Check(DeleteGroup(D, 3, False) and (D.Count = N - 1) and (GroupCount(D) = 0) and (D[1].Depth = 0),
      'delete group keeping contents');
    G := NewGroup(D, 'Empty');
    Check((G <> nil) and (GroupCount(D) = 1), 'new empty group');
    D.ActiveIndex := D.Count - 1;
    D.AddObject(TImgObject.Create('top', 5, 5));
    Check(D[D.Count - 1].Depth = 0, 'new object above a group stays outside');
    (* merge down with a mask *)
    D.ActiveIndex := 2;
    D[1].BlendMode := bmNormal; (* a merge draws the lower object as Normal *)
    AddLayerMask(D, 2, miHideAll);
    R1 := Comp(D);
    D.MergeDown(2);
    R2 := Comp(D);
    E := MaxDiff(R1, R2);
    Check(E <= 1, Format('merge down of a masked object looks the same (max %d)', [E]));
    R1.Free;
    R2.Free;
    (* flatten *)
    R1 := Comp(D);
    D.Flatten;
    R2 := Comp(D);
    Check((D.Count = 1) and (MaxDiff(R1, R2) <= 1), 'flatten');
    R1.Free;
    R2.Free;
  finally
    D.Free;
  end;
end;

procedure TestGeometryAndOldReader;
var
  D, L: TImgDocument;
  S: TMemoryStream;
  B: TBytes;
  I: Integer;
  R1, R2: TRaster;
begin
  D := MakeGroupDoc(bmNormal, 255);
  try
    AddLayerMask(D, 1, miRevealAll);
    D[1].LayerMask.Raster.Clear(clBlackPx);
    D[1].LayerMask.Raster[0, 0] := clWhitePx;
    D.RotateImage90CW;
    Check((D.Width = 30) and (D[1].LayerMask.Raster.Width = 30) and
      (D[1].LayerMask.ValueAt(29, 0) = 255), 'rotating the image rotates the masks');
    D.FlipImageHorizontal;
    Check(D[1].LayerMask.ValueAt(0, 0) = 255, 'flipping flips the masks');
    D.ResizeCanvas(40, 50, 5, 5);
    Check(D[1].LayerMask.ValueAt(5, 5) = 255, 'canvas size moves the masks');
    R1 := Comp(D);
    (* an older reader skips LGRP / LMSK: simulate by renaming them *)
    S := TMemoryStream.Create;
    try
      SaveNativeToStream(D, S);
      SetLength(B, S.Size);
      Move(S.Memory^, B[0], S.Size);
      for I := 0 to Length(B) - 4 do
        if (B[I] = Ord('L')) and (((B[I + 1] = Ord('G')) and (B[I + 2] = Ord('R')) and (B[I + 3] = Ord('P'))) or
          ((B[I + 1] = Ord('M')) and (B[I + 2] = Ord('S')) and (B[I + 3] = Ord('K')))) then
          B[I] := Ord('x');
      S.Clear;
      S.WriteBuffer(B[0], Length(B));
      S.Position := 0;
      L := LoadNativeFromStream(S);
      try
        Check((L.Count = D.Count) and (GroupCount(L) = 0) and (L[1].LayerMask = nil),
          'older reader: every object loads (groups as empty objects)');
        R2 := Comp(L);
        Check((R2.Width = R1.Width), 'older reader composites');
        R2.Free;
      finally
        L.Free;
      end;
    finally
      S.Free;
    end;
    R1.Free;
  finally
    D.Free;
  end;
end;

procedure TestNormalize;
var
  D: TImgDocument;
begin
  D := TImgDocument.Create(10, 10, clWhitePx);
  try
    D.AddObject(TImgObject.Create('a', 2, 2));
    D.AddObject(TImgObject.Create('b', 2, 2));
    D[1].Depth := 3;   (* no group above: invalid *)
    D.NormalizeDepths;
    Check(D[1].Depth = 0, 'normalize: no depth without an enclosing group');
    D.InsertObjectAt(3, TImgGroup.CreateGroup('g'));
    D[2].Depth := 1;
    D[1].Depth := 1;
    D.NormalizeDepths;
    Check((D[2].Depth = 1) and (D[1].Depth = 1), 'normalize keeps a valid group');
    D.DeleteObject(3);
    Check((D[2].Depth = 0) and (D[1].Depth = 0), 'deleting a group header lifts its children');
  finally
    D.Free;
  end;
end;

procedure Run(D: TImgDocument; const Id: string; const K: string = ''; const V: string = '');
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    if K <> '' then
    begin
      if (V = 'true') or (V = 'false') then P.SetBool(K, V = 'true')
      else P.SetStr(K, V);
    end;
    ExecuteMacroCommand(D, Id, P);
  finally
    P.Free;
  end;
end;

procedure TestMacroCommands;
var
  D: TImgDocument;
  Ok: Boolean;
  I, X, Y: Integer;
  Before: TRaster;
begin
  D := MakeGroupDoc(bmNormal, 255);
  try
    (* D: 0 Background, 1 A, 2 B (in G), 3 G, 4 C *)
    D.ActiveIndex := 4;
    Run(D, 'object.group', 'name', 'Outer');
    Check(D[5].IsGroup and (D[5].Name = 'Outer') and (D[4].Depth = 1), 'macro: object.group');
    Run(D, 'object.ungroup');
    Check((D.Count = 5) and (D[4].Depth = 0), 'macro: object.ungroup');
    D.ActiveIndex := 4;
    Run(D, 'object.arrange', 'to', 'back');
    Check((D[1].Name = 'C') and D[4].IsGroup and (D[3].Depth = 1), 'macro: arrange moves a unit past a whole group');
    D.ActiveIndex := 1;
    Run(D, 'object.arrange', 'to', 'back');
    Check(D[4].IsGroup and (D[1].Name = 'C') and (D[0].Name = 'Background'), 'macro: arrange keeps the background at the bottom');
    D.ActiveIndex := 1;
    Run(D, 'object.move-group', 'to', 'in');
    Check((D[3].Name = 'C') and (D[3].Depth = 1), 'macro: move into the adjacent group');
    D.ActiveIndex := 3;
    Run(D, 'object.move-group', 'to', 'out');
    Check((D[4].Name = 'C') and (D[4].Depth = 0), 'macro: move out of the group');
    D.ActiveIndex := 4;
    Run(D, 'object.clipping-mask', 'mode', 'create');
    Check(D[4].Clipped and (ClipBase(D, 4) = 3), 'macro: clipping mask onto a group');
    Run(D, 'object.clipping-mask', 'mode', 'release');
    Check(not D[4].Clipped, 'macro: release clipping mask');
    Run(D, 'object.mask-add', 'init', 'hide');
    Check((D[4].LayerMask <> nil) and (D[4].LayerMask.DefaultColor = 0), 'macro: hide-all mask');
    Run(D, 'object.mask-enable', 'on', 'false');
    Check(not D[4].LayerMask.Enabled, 'macro: disable mask');
    Run(D, 'object.mask-enable', 'on', 'true');
    Run(D, 'object.mask-apply');
    Check((D[4].LayerMask = nil) and (D[4].Raster[2, 2].A = 0), 'macro: apply a hide-all mask');
    Ok := False;
    try
      D.ActiveIndex := 3;
      Run(D, 'object.blend', 'blend', 'pass-through');
      D.ActiveIndex := 4;
      Run(D, 'object.blend', 'blend', 'pass-through');
    except
      on E: EMacroError do Ok := True;
    end;
    Check(Ok and (D[3].BlendMode = bmPassThrough), 'macro: Pass Through only for groups');
    D.ActiveIndex := 3;
    Run(D, 'object.duplicate');
    Check((D.Count = 8) and D[6].IsGroup and D[3].IsGroup, 'macro: duplicating a group copies its contents');
    D.ActiveIndex := 6;
    Run(D, 'object.delete');
    Check(D.Count = 5, 'macro: deleting a group deletes its contents');
    D.ActiveIndex := 3;
    Run(D, 'object.merge-group');
    Check((D.Count = 3) and not D[1].IsGroup and (D[1].Name = 'G'), 'macro: merge group');
  finally
    D.Free;
  end;
  (* 16 bits: applying a mask keeps the 16-bit alpha in step *)
  D := MakeGroupDoc(bmNormal, 255);
  try
    HiSetDocumentDepth(D, 16);
    D.ActiveIndex := 4;
    D.Mask.Clear;
    for Y := 0 to D.Height - 1 do
      for X := 25 to 29 do D.Mask[X, Y] := 255;
    Run(D, 'object.mask-add', 'init', 'selection');
    Before := D[4].Raster.Clone;
    try
      Run(D, 'object.mask-apply');
      D.SyncHi;
      Ok := True;
      for Y := 0 to D[4].Raster.Height - 1 do
        for X := 0 to D[4].Raster.Width - 1 do
        begin
          I := Before[X, Y].A;
          if X + 25 >= 30 then I := 0;
          if Abs(D[4].Raster[X, Y].A - I) > 1 then Ok := False;
        end;
      Check(Ok, '16-bit: apply mask from a selection');
      Check(D.HiPrecisionLost = 0, '16-bit: apply mask keeps every pixel at 16 bits');
    finally
      Before.Free;
    end;
  finally
    D.Free;
  end;
end;

function Names(D: TImgDocument): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to D.Count - 1 do
  begin
    if I > 0 then Result := Result + ' ';
    Result := Result + D[I].Name + ':' + IntToStr(D[I].Depth);
  end;
end;

function Sel3(A, B, C: Integer): TObjIndexArray;
begin
  if C < 0 then SetLength(Result, 2) else SetLength(Result, 3);
  Result[0] := A;
  Result[1] := B;
  if C >= 0 then Result[2] := C;
end;

(* several selected units: group, delete, duplicate, merge, move *)
procedure TestMultiSelection;
var
  D: TImgDocument;
  T: TObjIndexArray;
  R1, R2: TRaster;
  E: Integer;
  Ok: Boolean;
  U: TUndoStack;
begin
  D := MakeGroupDoc(bmNormal, 255);
  try
    (* 0 Background, 1 A, 2 B, 3 G, 4 C *)
    T := SelectedUnits(D, Sel3(4, 2, 3));
    Check((Length(T) = 2) and (T[0] = 4) and (T[1] = 3), 'selected units: a child of a selected group counts with it');
    D.ActiveIndex := 4;
    Check(GroupUnits(D, Sel3(4, 0, -1), 'S'), 'group two non-adjacent units');
    Check(Names(D) = 'A:1 B:1 G:0 Background:1 C:1 S:0',
      'the group sits at the topmost unit, the units keep their order: ' + Names(D));
  finally
    D.Free;
  end;
  D := MakeGroupDoc(bmNormal, 255);
  try
    (* a unit inside a group and one outside: the group goes where the topmost is *)
    Check(GroupUnits(D, Sel3(2, 4, -1), 'S'), 'group a unit in a group with one outside');
    Check(Names(D) = 'Background:0 A:1 G:0 B:1 C:1 S:0', 'the child leaves its group, below the topmost: ' + Names(D));
  finally
    D.Free;
  end;
  D := MakeGroupDoc(bmNormal, 255);
  try
    Check(GroupUnits(D, Sel3(1, 4, -1), 'S'), 'group a child and a top-level unit (topmost outside)');
    Check(Names(D) = 'Background:0 B:1 G:0 A:1 C:1 S:0', 'the child leaves its group for the new one: ' + Names(D));
  finally
    D.Free;
  end;
  D := MakeGroupDoc(bmNormal, 255);
  try
    T := DuplicateUnits(D, Sel3(4, 3, -1));
    Check((Length(T) = 2) and (Names(D) = 'Background:0 A:1 B:1 G:0 A:1 B:1 G copy:0 C:0 C copy:0'),
      'duplicate two units, each above itself: ' + Names(D));
    Check(DeleteUnits(D, Sel3(T[0], T[1], -1)) and (Names(D) = 'Background:0 A:1 B:1 G:0 C:0'),
      'delete the two copies: ' + Names(D));
    Check(not DeleteUnits(D, Sel3(0, 3, 4)) and (D.Count = 5), 'deleting everything is refused');
    Ok := MoveUnits(D, Sel3(4, 0, -1), 3, 1);
    Check(Ok and (Names(D) = 'A:1 B:1 Background:1 C:1 G:0'), 'move two units into the group, order kept: ' + Names(D));
  finally
    D.Free;
  end;
  D := MakeGroupDoc(bmNormal, 255);
  try
    R1 := Comp(D);
    Ok := MergeUnits(D, Sel3(3, 4, -1));
    Check(Ok and (D.Count = 2) and (D[1].Name = 'C'), 'merge a group and a layer: ' + Names(D));
    R2 := Comp(D);
    E := MaxDiff(R1, R2);
    Check(E <= 2, Format('merging keeps the look (max %d)', [E]));
    R1.Free;
    R2.Free;
  finally
    D.Free;
  end;
  (* the macro command, with names, as one undo step *)
  D := MakeGroupDoc(bmNormal, 255);
  U := TUndoStack.Create(D);
  try
    U.Push('Group');
    Run(D, 'object.group', 'objects', 'C, Background');
    Check(Names(D) = 'A:1 B:1 G:0 Background:1 C:1 Group 2:0', 'macro: object.group with a list of objects: ' + Names(D));
    U.Undo;
    Check(Names(D) = 'Background:0 A:1 B:1 G:0 C:0', 'one undo step restores the order: ' + Names(D));
    Run(D, 'object.merge', 'objects', '4,3');
    Check((D.Count = 2) and (D[1].Name = 'C'), 'macro: object.merge');
  finally
    U.Free;
    D.Free;
  end;
end;

procedure TestBake;
var
  D: TImgDocument;
  A, B: TRaster;
begin
  D := MakeGroupDoc(bmNormal, 200);
  try
    AddLayerMask(D, 4, miHideAll);
    D[4].LayerMask.Raster.Clear(MakePixel(255, 255, 255));
    D[4].LayerMask.Raster[1, 1] := MakePixel(0, 0, 0);
    SetClipped(D, 4, True);
    A := Comp(D);
    BakeLayerStructure(D);
    B := Comp(D);
    Check(not D.HasLayerStructure and (GroupCount(D) = 0), 'bake: no structure left');
    Check(MaxDiff(A, B) <= 2, Format('bake: looks the same (%d)', [MaxDiff(A, B)]));
    A.Free;
    B.Free;
  finally
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestMacroCommands;
  TestBake;
  TestComposite;
  TestClipAndMask;
  TestAdjustInGroup;
  TestClipBases;
  TestMultiSelection;
  TestCommands;
  TestGeometryAndOldReader;
  TestNormalize;
  WriteLn(Format('TestLayers: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
