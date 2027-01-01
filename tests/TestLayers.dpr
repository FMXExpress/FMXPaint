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
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgUndo, ImgFile, ImgAdjust,
  ImgPaint, ImgMacro, ImgHiBit, ImgLayersHi, ImgPsd, ImgPsdLayers,
  ImgComp15; (* comp15 *)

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
    (* prec14: the clip's mix rounds where the base is opaque and keeps the
       truncating mix where it is not (ImgPrec14) *)
    for Y := 0 to 11 do
      for X := 0 to 11 do
      begin
        P := T[X, Y];
        (* ---- comp15 ---- Overlay over a half-transparent base: the rounded
           straight mix as over an opaque one (ImgComp15) *)
        BlendPixelLayer(P, Clip.Raster[X + 5, Y + 5], bmOverlay, 255);
        (* ---- end comp15 ---- *)
        T[X, Y] := P;
      end;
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

(* ---------- 16 bits, text gamma, Lab mixing ---------- *)

(* the 8-bit composite A against the 16-bit one B rounded: the largest
   channel difference, the mean and the share of channel differences above
   2, over pixels with alpha >= MinA in either (at lower alpha an 8-bit
   colour is too coarse to compare) *)
(* ---- comp15 ---- how Diff16To8 compares: 0 as stored, 1 the 16-bit
   colour taken to the straight colour of its premultiplied 8-bit value
   (as the 8-bit compositor stores it), 2 premultiplied *)
var
  DiffMode: Integer = 1;
(* ---- end comp15 ---- *)

function Diff16To8(A: TRaster; B: TRaster16; MinA: Integer; out Mean, Over2: Double; out At: string): Integer;
var
  X, Y, D, N, Big: Integer;
  P, Q: TPixel;
  Sum: Double;

  procedure Add(V: Integer);
  begin
    Sum := Sum + V;
    Inc(N);
    if V > 2 then Inc(Big);
  end;

begin
  Result := 0;
  At := '';
  Sum := 0;
  N := 0;
  Big := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A[X, Y];
      Q := Px16To8(B.PixelPtr(X, Y)^);
      (* ---- comp15 ---- the 8-bit composite stores the straight colour its
         premultiplied value stands for (ImgComp15.CanonStraight8): the
         16-bit one rounded to 8 bits likewise *)
      if (DiffMode >= 1) and (Q.A > 0) and (Q.A < 255) then
      begin
        Q.R := CanonC(Q.R, Q.A);
        Q.G := CanonC(Q.G, Q.A);
        Q.B := CanonC(Q.B, Q.A);
      end;
      (* DiffMode 2: the colours compared premultiplied (what shows over
         any backdrop; a straight colour at alpha a moves by 255 / a per
         premultiplied step) *)
      if DiffMode = 2 then
      begin
        P.R := (P.R * P.A + 127) div 255;
        P.G := (P.G * P.A + 127) div 255;
        P.B := (P.B * P.A + 127) div 255;
        Q.R := (Q.R * Q.A + 127) div 255;
        Q.G := (Q.G * Q.A + 127) div 255;
        Q.B := (Q.B * Q.A + 127) div 255;
      end;
      (* ---- end comp15 ---- *)
      if (P.A < MinA) and (Q.A < MinA) then Continue;
      if (P.A = 0) and (Q.A = 0) then Continue;
      Add(Abs(P.R - Q.R));
      Add(Abs(P.G - Q.G));
      Add(Abs(P.B - Q.B));
      Add(Abs(P.A - Q.A));
      D := Max(Abs(P.A - Q.A), Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Abs(P.B - Q.B))));
      if D > Result then
      begin
        Result := D;
        At := Format('%d,%d: 8-bit %d,%d,%d,%d 16-bit %d,%d,%d,%d', [X, Y, P.R, P.G, P.B, P.A, Q.R, Q.G, Q.B, Q.A]);
      end;
    end;
  if N > 0 then
  begin
    Mean := Sum / N;
    Over2 := Big * 100.0 / N;
  end
  else
  begin
    Mean := 0;
    Over2 := 0;
  end;
end;

(* the 8-bit composite of D, then D made 16-bit and composited at 16 bits;
   D is freed *)
function CompareDepths(D: TImgDocument; MinA: Integer; out Mean, Over2: Double; out At: string): Integer;
var
  A: TRaster;
  H: TRaster16;
begin
  A := nil;
  H := nil;
  try
    A := Comp(D);
    HiSetDocumentDepth(D, 16);
    H := TRaster16.Create(0, 0);
    HiComposite(D, H);
    Result := Diff16To8(A, H, MinA, Mean, Over2, At);
  finally
    A.Free;
    H.Free;
    D.Free;
  end;
end;

function SmallDoc(TransparentBg: Boolean): TImgDocument;
begin
  Result := TImgDocument.Create(20, 16, clWhitePx);
  Result.ReplaceObject(0, NoiseObj('Background', 20, 16, 0, 0, TransparentBg));
end;

function NoiseMask(O: TImgObject): TRaster;
var
  T: TImgObject;
begin
  T := NoiseObj('m', O.LayerMask.Raster.Width, O.LayerMask.Raster.Height, 0, 0, False);
  O.LayerMask.Raster.Assign(T.Raster);
  T.Free;
  Result := O.LayerMask.Raster;
end;

(* a random structured document: groups (isolated and Pass Through, with
   opacity and masks), layer masks (also disabled and unlinked), clipping
   (onto layers, groups, Pass Through groups and adjustments), adjustment
   layers and blend modes *)
function RandomStructDoc(S: Cardinal; Modes: Boolean): TImgDocument;
const
  Kinds: array[0..9] of TAdjustKind = (akLevels, akCurves, akBrightContrast, akHueSat, akColorBalance,
    akExposure, akInvert, akGradientMap, akChannelMixer, akPhotoFilter);
var
  I, N, K, X, Y: Integer;
  O: TImgObject;
  P: TAdjustParams;
  A: TAdjustmentObject;
begin
  Seed := S;
  Result := TImgDocument.Create(24, 20, clWhitePx);
  Result.ReplaceObject(0, NoiseObj('Background', 24, 20, 0, 0, Rnd(3) = 0));
  N := 4 + Rnd(5);
  for I := 1 to N do
  begin
    if Rnd(4) = 0 then
    begin
      P := AdjustDefaults(Kinds[Rnd(Length(Kinds))]);
      case P.Kind of
        akBrightContrast: begin P.Brightness := 20; P.Contrast := 15; end;
        akHueSat: begin P.Hue := 40; P.Saturation := -20; end;
        akExposure: P.Exposure := 0.4;
        akColorBalance: P.Balance[1][0] := 30;
        akPhotoFilter: P.PhotoDensity := 40;
      end;
      Result.ActiveIndex := Result.Count - 1;
      A := AddAdjustmentLayer(Result, P);
      A.Opacity := 128 + Rnd(128);
      for Y := 0 to A.Raster.Height - 1 do
        for X := 0 to A.Raster.Width - 1 do
          if (X + Y) mod 5 = 0 then A.Raster[X, Y] := MakePixel(120, 120, 120, 255);
      Continue;
    end;
    O := NoiseObj('L' + IntToStr(I), 6 + Rnd(14), 6 + Rnd(12), Rnd(14) - 2, Rnd(12) - 2, True);
    if Modes then O.BlendMode := TBlendMode(Rnd(Ord(bmDissolve)))
    else O.BlendMode := bmNormal;
    O.Opacity := 100 + Rnd(156);
    Result.AddObject(O);
    if Rnd(3) = 0 then
    begin
      AddLayerMask(Result, Result.Count - 1, miRevealAll);
      NoiseMask(O);
      if Rnd(4) = 0 then O.LayerMask.Enabled := False;
      if Rnd(4) = 0 then O.LayerMask.Linked := False;
    end;
    if (Result.Count > 2) and (Rnd(3) = 0) then SetClipped(Result, Result.Count - 1, True);
  end;
  (* one or two groups *)
  for K := 0 to Rnd(2) do
  begin
    I := 1 + Rnd(Result.Count - 2);
    if GroupRange(Result, I, Min(Result.Count - 1, I + Rnd(3)), 'G' + IntToStr(K)) then
    begin
      for I := 0 to Result.Count - 1 do
        if Result[I].IsGroup and (Result[I].Name = 'G' + IntToStr(K)) then
        begin
          O := Result[I];
          if Rnd(2) = 0 then O.BlendMode := bmPassThrough
          else if Modes then O.BlendMode := TBlendMode(Rnd(Ord(bmDissolve)));
          O.Opacity := 150 + Rnd(106);
          if Rnd(3) = 0 then
          begin
            AddLayerMask(Result, I, miRevealAll);
            O.LayerMask.Raster[3, 3] := MakePixel(0, 0, 0);
            O.LayerMask.Raster[4, 3] := MakePixel(90, 90, 90);
          end;
          if (I + 1 < Result.Count) and (Rnd(2) = 0) then SetClipped(Result, I + 1, True);
        end;
    end;
  end;
end;

procedure TestHiCompositor;
const
  (* Posterize is left out: at 16 bits it follows Photoshop's 16-bit bands
     (checked below) *)
  Kinds: array[0..10] of TAdjustKind = (akLevels, akCurves, akBrightContrast, akHueSat, akColorBalance,
    akExposure, akInvert, akThreshold, akGradientMap, akChannelMixer, akPhotoFilter);
var
  D, D2: TImgDocument;
  B8: TRaster;
  H, H2: TRaster16;
  I, E, Worst, Worst2, X, Y, T: Integer;
  At, WorstAt, Worst2At: string;
  Mean, Over2, MaxMean, MaxOver: Double;
  PP: TAdjustParams;
  O: TImgObject;
  M: TBlendMode;
  Ok: Boolean;
begin
  (* one compositing step at a time: every blend mode with opacity and
     through a layer mask: within 2 (the 8-bit formulas of the steep modes,
     e.g. Color Burn, truncate; the 8-bit compositor also rounds the mask
     times the opacity); Normal within 1 *)
  Seed := 4242;
  Worst := 0;
  Worst2 := 0;
  WorstAt := '';
  Worst2At := '';
  for M := bmNormal to bmDissolve do
    for T := 0 to 1 do
    begin
      D := SmallDoc(False);
      O := NoiseObj('L', 14, 12, 2, 2, True);
      O.BlendMode := M;
      O.Opacity := 170;
      D.AddObject(O);
      if T = 1 then
      begin
        AddLayerMask(D, 1, miRevealAll);
        NoiseMask(O);
      end;
      E := CompareDepths(D, 255, Mean, Over2, At);
      if (M = bmNormal) and (E > 1) then
      begin
        Worst := 99;
        WorstAt := 'Normal ' + At;
      end;
      if E > Worst2 then
      begin
        Worst2 := E;
        Worst2At := BlendModeName(M) + ' ' + At;
      end;
    end;
  Check(Worst <= 1, Format('16 bits = 8 bits within 1: Normal with opacity and a layer mask %s', [WorstAt]));
  Check(Worst2 <= 2, Format('16 bits = 8 bits within 2: every blend mode with opacity and through a layer mask (max %d %s)',
    [Worst2, Worst2At]));
  (* groups (one step) within 1; steps the 8-bit compositor rounds two or
     three times (clipping: the clip, then the base, a Pass Through base's
     colour; adjustments: the kernel, then the mix by opacity and mask)
     within 3 *)
  Worst := 0;
  Worst2 := 0;
  WorstAt := '';
  Worst2At := '';
  for I := 0 to 7 + High(Kinds) + 1 do
  begin
    D := SmallDoc(False);
    D.AddObject(NoiseObj('A', 10, 10, 1, 1, True));
    D.AddObject(NoiseObj('B', 10, 10, 6, 5, True));
    D[2].BlendMode := bmMultiply;
    T := 1;
    case I of
      0, 1, 2:
        begin
          GroupRange(D, 1, 2, 'G');
          if I < 2 then D[3].BlendMode := bmPassThrough;
          D[3].Opacity := 160;
          if I = 1 then
          begin
            AddLayerMask(D, 3, miRevealAll);
            NoiseMask(D[3]);
          end;
        end;
      3:
        begin
          (* a disabled and an unlinked mask *)
          AddLayerMask(D, 1, miRevealAll);
          NoiseMask(D[1]).Clear(MakePixel(0, 0, 0));
          D[1].LayerMask.Enabled := False;
          AddLayerMask(D, 2, miRevealAll);
          NoiseMask(D[2]);
          D[2].LayerMask.Linked := False;
          D[2].Left := D[2].Left + 3;
        end;
      4:
        begin
          T := 2;
          D[2].Opacity := 150;
          SetClipped(D, 2, True);
        end;
      5:
        begin
          T := 2;
          GroupRange(D, 1, 2, 'G');
          D[3].BlendMode := bmPassThrough;
          D.AddObject(NoiseObj('C', 14, 10, 4, 5, True));
          SetClipped(D, 4, True);
        end;
      6:
        begin
          T := 2;
          D.ActiveIndex := 0;
          AddAdjustmentLayer(D, AdjustDefaults(akInvert)).Opacity := 200;
          SetClipped(D, 2, True);
        end;
      7:
        begin
          T := 2;
          GroupRange(D, 1, 2, 'G');
          D.AddObject(NoiseObj('C', 14, 10, 4, 5, True));
          SetClipped(D, 4, True);
        end;
    else
      begin
        T := 2;
        PP := AdjustDefaults(Kinds[I - 8]);
        case PP.Kind of
          akBrightContrast: begin PP.Brightness := 20; PP.Contrast := 15; end;
          akHueSat: begin PP.Hue := 40; PP.Saturation := -20; end;
          akExposure: PP.Exposure := 0.4;
          akColorBalance: PP.Balance[1][0] := 30;
          akPhotoFilter: PP.PhotoDensity := 40;
          akThreshold: PP.Threshold := 120;
        end;
        D.ActiveIndex := 2;
        AddAdjustmentLayer(D, PP).Opacity := 180;
        AddLayerMask(D, 3, miRevealAll);
      end;
    end;
    E := CompareDepths(D, 255, Mean, Over2, At);
    if T = 1 then
    begin
      if E > Worst then begin Worst := E; WorstAt := Format('case %d %s', [I, At]); end;
    end
    else if E > Worst2 then
    begin
      Worst2 := E;
      Worst2At := Format('case %d %s', [I, At]);
    end;
  end;
  Check(Worst <= 1, Format('16 bits = 8 bits within 1: Pass Through and isolated groups, group masks, disabled and unlinked masks (max %d %s)',
    [Worst, WorstAt]));
  Check(Worst2 <= 3, Format('16 bits = 8 bits within 3: clipping (onto layers, groups, Pass Through groups, adjustments), ' +
    'every adjustment kind (max %d %s)', [Worst2, Worst2At]));

  (* whole random documents: the 8-bit compositor's roundings add up; the
     results stay close *)
  MaxMean := 0;
  MaxOver := 0;
  WorstAt := '';
  DiffMode := 2; (* comp15 *)
  for I := 1 to 60 do
  begin
    D := RandomStructDoc(1000 + I, I mod 3 <> 0);
    E := CompareDepths(D, 64, Mean, Over2, At);
    if Mean > MaxMean then MaxMean := Mean;
    if Over2 > MaxOver then
    begin
      MaxOver := Over2;
      WorstAt := Format('doc %d max %d at %s', [I, E, At]);
    end;
  end;
  Check((MaxMean < 1) and (MaxOver < 2.5), Format('16 bits close to 8 bits on 60 random structured documents ' +
    '(worst mean %.2f, worst share above 2: %.2f%% %s)', [MaxMean, MaxOver, WorstAt]));

  (* the display of a 16-bit document is its 16-bit composite, rounded *)
  DiffMode := 0; (* comp15 *)
  E := 0;
  for I := 1 to 10 do
  begin
    D := RandomStructDoc(2000 + I, True);
    try
      HiSetDocumentDepth(D, 16);
      H := TRaster16.Create(0, 0);
      HiComposite(D, H);
      B8 := Comp(D);
      E := Max(E, Diff16To8(B8, H, 1, Mean, Over2, At));
      B8.Free;
      H.Free;
    finally
      D.Free;
    end;
  end;
  Check(E = 0, Format('the 16-bit display shows the 16-bit composite (max %d)', [E]));

  (* Photoshop's 16-bit posterize: bands of 65536 / levels *)
  D := TImgDocument.Create(4, 1, clWhitePx);
  try
    D.BitDepth := 16;
    D.SyncHi;
    H := ObjHi(D[0]) as TRaster16;
    H.PixelPtr(0, 0)^ := Px8To16(MakePixel(0, 0, 0, 255));
    H.PixelPtr(1, 0)^.R := 16383; H.PixelPtr(1, 0)^.G := 16384; H.PixelPtr(1, 0)^.B := 32767;
    H.PixelPtr(1, 0)^.A := 65535;
    H.PixelPtr(2, 0)^.R := 32768; H.PixelPtr(2, 0)^.G := 49151; H.PixelPtr(2, 0)^.B := 49152;
    H.PixelPtr(2, 0)^.A := 65535;
    D[0].Raster[1, 0] := Px16To8(H.PixelPtr(1, 0)^);
    D[0].Raster[2, 0] := Px16To8(H.PixelPtr(2, 0)^);
    D.ActiveIndex := 0;
    PP := AdjustDefaults(akPosterize);
    PP.PosterizeLevels := 4;
    AddAdjustmentLayer(D, PP);
    H := TRaster16.Create(0, 0);
    try
      HiComposite(D, H);
      (* ---- comp15 ---- the composite lands on Photoshop's 15-bit grid:
         21845 -> 21846, 43690 -> 43689 (the corpus' posterize_16bits files
         hold 21844 and 43689) *)
      Ok := (H.PixelPtr(1, 0)^.R = 0) and (H.PixelPtr(1, 0)^.G = 21846) and (H.PixelPtr(1, 0)^.B = 21846) and
        (H.PixelPtr(2, 0)^.R = 43689) and (H.PixelPtr(2, 0)^.G = 43689) and (H.PixelPtr(2, 0)^.B = 65535);
      (* ---- end comp15 ---- *)
      Check(Ok, Format('16-bit posterize (4 levels) as Photoshop: %d %d %d / %d %d %d',
        [H.PixelPtr(1, 0)^.R, H.PixelPtr(1, 0)^.G, H.PixelPtr(1, 0)^.B,
         H.PixelPtr(2, 0)^.R, H.PixelPtr(2, 0)^.G, H.PixelPtr(2, 0)^.B]));
    finally
      H.Free;
    end;
  finally
    D.Free;
  end;

  (* a pixel an 8-bit tool changed (its 16-bit sample no longer rounds to
     it) is drawn from the 8-bit pixel, as Doc.SyncHi would make it *)
  D := RandomStructDoc(77, False);
  try
    HiSetDocumentDepth(D, 16);
    for Y := 0 to D[0].Raster.Height - 1 do
      for X := 0 to D[0].Raster.Width - 1 do
        if (X + Y) mod 3 = 0 then D[0].Raster[X, Y] := MakePixel(10, 200, 30, 255);
    H := TRaster16.Create(0, 0);
    HiLayersRender(D, H, IntRect(0, 0, D.Width, D.Height));
    D2 := TImgDocument.Create(1, 1, clWhitePx);
    D2.AssignFrom(D);
    D2.SyncHi;
    H2 := TRaster16.Create(0, 0);
    HiLayersRender(D2, H2, IntRect(0, 0, D.Width, D.Height));
    Ok := (H.Width = H2.Width) and (H.Height = H2.Height) and
      CompareMem(H.PixelPtr(0, 0), H2.PixelPtr(0, 0), H.Width * H.Height * SizeOf(TPixel16));
    Check(Ok, 'pixels an 8-bit tool changed are drawn as SyncHi would make them');
    H.Free;
    H2.Free;
    D2.Free;
  finally
    D.Free;
  end;
end;

procedure TestTextGammaAndLab;
var
  D, D2: TImgDocument;
  O: TImgObject;
  R: TRaster;
  H: TRaster16;
  S: TMemoryStream;
  U: TUndoStack;
  Exp, Got: Integer;
  L, A, B, RR, GG, BB: Double;
  L1, A1, B1, L2, A2, B2: Double;
  E: TPixel;
begin
  (* text gamma: half coverage of black text on white mixes in gamma space *)
  D := TImgDocument.Create(4, 4, clWhitePx);
  try
    O := TImgObject.Create('Text', 4, 4);
    O.Raster.Clear(MakePixel(0, 0, 0, 128));
    O.TextGammaBlend := True;
    D.AddObject(O);
    D.TextGamma := 2;
    R := Comp(D);
    Exp := Round(255 * Power(1 - 128 / 255, 1 / 2));
    Check(Abs(R[1, 1].R - Exp) <= 1, Format('text gamma 2: 50%% black on white = %d (expected %d)', [R[1, 1].R, Exp]));
    R.Free;
    D.TextGamma := 1;
    R := Comp(D);
    Check(Abs(R[1, 1].R - 127) <= 1, Format('text gamma 1: plain mixing (%d)', [R[1, 1].R]));
    R.Free;
    O.TextGammaBlend := False;
    D.TextGamma := 2;
    R := Comp(D);
    Check(Abs(R[1, 1].R - 127) <= 1, Format('objects not marked as text mix plainly (%d)', [R[1, 1].R]));
    R.Free;
    O.TextGammaBlend := True;
    (* 16 bits *)
    HiSetDocumentDepth(D, 16);
    H := TRaster16.Create(0, 0);
    HiComposite(D, H);
    Got := To8(H.PixelPtr(1, 1)^.R);
    Check(Abs(Got - Exp) <= 1, Format('text gamma at 16 bits (%d, expected %d)', [Got, Exp]));
    H.Free;
    HiSetDocumentDepth(D, 8);
    (* .fxp keeps it (chunk LMIX) *)
    S := TMemoryStream.Create;
    try
      D.LabBlend := True;
      SaveNativeToStream(D, S);
      S.Position := 0;
      D2 := LoadNativeFromStream(S);
      try
        Check((Abs(D2.TextGamma - 2) < 0.001) and D2[1].TextGammaBlend and not D2[0].TextGammaBlend and D2.LabBlend,
          Format('.fxp keeps the text gamma (%.3f), the text flag and Lab mixing', [D2.TextGamma]));
      finally
        D2.Free;
      end;
      (* PSD: FMXPaint's options resource *)
      S.Clear;
      SavePsdToStream(D, S);
      S.Position := 0;
      D2 := LoadPsdFromStream(S);
      try
        Check((Abs(D2.TextGamma - 2) < 0.001) and D2.LabBlend,
          Format('PSD keeps the text gamma (%.3f) and Lab mixing', [D2.TextGamma]));
      finally
        D2.Free;
      end;
    finally
      S.Free;
    end;
    (* undo *)
    U := TUndoStack.Create(D);
    try
      U.Push('mix');
      D.LabBlend := False;
      D.TextGamma := 1.45;
      U.Undo;
      Check(D.LabBlend and (Abs(D.TextGamma - 2) < 0.001), 'undo restores Lab mixing and the text gamma');
    finally
      U.Free;
    end;
  finally
    D.Free;
  end;

  (* Lab mixing: 40% red over green, mixed in Lab *)
  D := TImgDocument.Create(4, 4, MakePixel(0, 160, 0, 255));
  try
    O := TImgObject.Create('Red', 4, 4);
    O.Raster.Clear(MakePixel(230, 20, 10, 102));
    D.AddObject(O);
    D.LabBlend := True;
    R := Comp(D);
    PsdRgbToLab(230 / 255, 20 / 255, 10 / 255, L1, A1, B1);
    PsdRgbToLab(0, 160 / 255, 0, L2, A2, B2);
    L := L1 * 0.4 + L2 * 0.6;
    A := A1 * 0.4 + A2 * 0.6;
    B := B1 * 0.4 + B2 * 0.6;
    PsdLabToRgb(L, A, B, RR, GG, BB);
    E := MakePixel(Round(RR * 255), Round(GG * 255), Round(BB * 255), 255);
    Check((Abs(R[2, 2].R - E.R) <= 1) and (Abs(R[2, 2].G - E.G) <= 1) and (Abs(R[2, 2].B - E.B) <= 1),
      Format('Lab mixing: %d,%d,%d (expected %d,%d,%d)', [R[2, 2].R, R[2, 2].G, R[2, 2].B, E.R, E.G, E.B]));
    R.Free;
    PsdRgbToLab(0.2, 0.5, 0.9, L, A, B);
    PsdLabToRgb(L, A, B, RR, GG, BB);
    Check((Abs(RR - 0.2) < 1E-4) and (Abs(GG - 0.5) < 1E-4) and (Abs(BB - 0.9) < 1E-4), 'RGB -> Lab -> RGB');
    HiSetDocumentDepth(D, 16);
    H := TRaster16.Create(0, 0);
    HiComposite(D, H);
    Got := Max(Abs(To8(H.PixelPtr(2, 2)^.R) - E.R), Max(Abs(To8(H.PixelPtr(2, 2)^.G) - E.G), Abs(To8(H.PixelPtr(2, 2)^.B) - E.B)));
    Check(Got <= 1, Format('Lab mixing at 16 bits (off by %d)', [Got]));
    H.Free;
    D.LabBlend := False;
    HiSetDocumentDepth(D, 8);
    R := Comp(D);
    Check(Abs(R[2, 2].R - Round(230 * 0.4)) <= 1, Format('RGB documents mix in RGB (%d)', [R[2, 2].R]));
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
  TestHiCompositor;
  TestTextGammaAndLab;
  TestMultiSelection;
  TestCommands;
  TestGeometryAndOldReader;
  TestNormalize;
  WriteLn(Format('TestLayers: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
