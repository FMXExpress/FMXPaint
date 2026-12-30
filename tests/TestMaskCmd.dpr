program TestMaskCmd;

(*
  FMXPaint - tests for the layer-mask macro commands (ImgMaskCmd):
  object.mask-add / -delete / -apply / -enable / -link / -to-selection /
  -from-selection / -invert / -reset / -set and the object.mask-get query.

  - every command, at 8 and 16 bits, on a pixel object, a group and an
    adjustment layer, gives the same pixels, masks and selection as the
    direct engine call (or is refused, changing nothing, where it does not
    apply); invert / reset / from-selection are also checked value by
    value;
  - the default target is the active object; index picks another;
  - undo / redo through the app's runner pattern (push, exec, record);
  - record -> save -> load -> replay gives identical pixels (8 and 16
    bits); a batch job plays the macro over two files;
  - bad parameters (no object, no mask, no selection, wrong kind of
    object, values out of range) are refused and change nothing;
  - object.mask-get reports the state;
  - the agent's tool list has every command and the query, and they run.

  Build: fpc -Mdelphi -O2 -Fu<wt>/src -Fi<wt>/src -FU<dir> -FE<dir> tests/TestMaskCmd.dpr
  Uses FMX_TEST_OUT (or the temp folder) for its files.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile, ImgJson, ImgMask,
  ImgMacro, ImgBatch, ImgAdjust, ImgAdjustCmd, ImgMaskCmd, ImgHiBit, ImgLayers,
  ImgLayersHi, ImgAi, ImgAgent;

var
  Passed, Failed: Integer;
  Root: string;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* documents                                                               *)
(* ---------------------------------------------------------------------- *)

const
  IxPixel = 1;
  IxChild = 2;
  IxGroup = 3;
  IxAdjust = 4;
  CurvesJson = '{"kind":"curves","rgb":[[0,60],[128,210],[255,255]]}';

(* 0 background, 1 'Top' (partly transparent), 2 'Child' inside 3 group
   'G', 4 a Curves adjustment layer (white mask) *)
function MakeDoc(Bits: Integer): TImgDocument;
var
  X, Y: Integer;
  O: TImgObject;
  H: TRaster16;
begin
  Result := TImgDocument.Create(40, 28, clWhitePx);
  for Y := 0 to 27 do
    for X := 0 to 39 do
      Result[0].Raster[X, Y] := MakePixel(X * 6, Y * 9, (X * Y) mod 256);
  O := Result.AddObject('Top');
  for Y := 4 to 20 do
    for X := 8 to 30 do
      O.Raster[X, Y] := MakePixel(200, 40 + X * 4, 90, 150 + Y * 4);
  O := Result.AddObject('Child');
  for Y := 10 to 26 do
    for X := 2 to 36 do
      O.Raster[X, Y] := MakePixel(30 + X * 5, 220, 60 + Y * 6, 230);
  Result.ActiveIndex := IxChild;
  GroupActive(Result, 'G');
  Result.ActiveIndex := IxGroup;
  AddAdjustmentLayer(Result, AdjustParamsFromJson(CurvesJson));
  Result.ActiveIndex := 0;
  if Bits = 16 then
  begin
    HiSetDocumentDepth(Result, 16);
    (* detail 8 bits cannot hold, also in the alpha a mask is applied to *)
    H := ObjHi(Result[IxPixel]);
    if H <> nil then
      for Y := 4 to 20 do
        for X := 8 to 30 do
        begin
          H.PixelPtr(X, Y)^.G := (40 + X * 4) * 257 + X * 3;
          H.PixelPtr(X, Y)^.A := (150 + Y * 4) * 257 + Y * 5;
        end;
    HiUpdateProxy(Result[IxPixel]);
  end;
  Result.Changed;
end;

procedure SelEllipse(D: TImgDocument);
begin
  MaskEllipse(D.Mask, IntRect(5, 3, 33, 25), moReplace, 3);
end;

procedure SelRect(D: TImgDocument);
begin
  MaskRect(D.Mask, IntRect(12, 2, 38, 14), moReplace, 0);
end;

function Comp8(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  D.Composite(Result);
end;

function SameRaster(A, B: TRaster): Boolean;
var
  I: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if Result then
    for I := 0 to A.Width * A.Height - 1 do
      if PCardinal(@A.Data[I])^ <> PCardinal(@B.Data[I])^ then Exit(False);
end;

function SameComposite(A, B: TImgDocument): Boolean;
var
  RA, RB: TRaster;
  HA, HB: TRaster16;
  X, Y: Integer;
  PA, PB: PPixel16;
begin
  RA := Comp8(A);
  RB := Comp8(B);
  try
    Result := SameRaster(RA, RB);
  finally
    RA.Free;
    RB.Free;
  end;
  if Result and (A.BitDepth = 16) then
  begin
    HA := TRaster16.Create(0, 0);
    HB := TRaster16.Create(0, 0);
    try
      HiComposite(A, HA);
      HiComposite(B, HB);
      Result := (HA.Width = HB.Width) and (HA.Height = HB.Height);
      if Result then
        for Y := 0 to HA.Height - 1 do
          for X := 0 to HA.Width - 1 do
          begin
            PA := HA.PixelPtr(X, Y);
            PB := HB.PixelPtr(X, Y);
            if (PA^.R <> PB^.R) or (PA^.G <> PB^.G) or (PA^.B <> PB^.B) or (PA^.A <> PB^.A) then
              Exit(False);
          end;
    finally
      HA.Free;
      HB.Free;
    end;
  end;
end;

function HashRaster(R: TRaster): Cardinal;
var
  I: Integer;
begin
  Result := 2166136261;
  for I := 0 to R.Width * R.Height - 1 do
    Result := (Result xor PCardinal(@R.Data[I])^) * 16777619;
end;

(* a fingerprint of everything a mask command could change: the composite,
   the objects, every mask and the selection *)
function DocSig(D: TImgDocument): string;
var
  R: TRaster;
  I, X, Y: Integer;
  H: Cardinal;
  M: TLayerMask;
  O: TImgObject;
begin
  D.SyncLayerMasks;
  R := Comp8(D);
  try
    Result := Format('%d/%d/%x', [D.Count, D.ActiveIndex, HashRaster(R)]);
  finally
    R.Free;
  end;
  for I := 0 to D.Count - 1 do
  begin
    O := D[I];
    Result := Result + Format('|%s,%d,%d,%d,%d,%x', [O.Name, O.Left, O.Top, O.Raster.Width,
      O.Raster.Height, HashRaster(O.Raster)]);
    M := O.LayerMask;
    if M <> nil then
      Result := Result + Format(',m%d,%d,%d,%d,%d,%d,%d,%x', [M.Left, M.Top, M.Raster.Width,
        M.Raster.Height, M.DefaultColor, Ord(M.Enabled), Ord(M.Linked), HashRaster(M.Raster)]);
    (* undo does not keep the (unused) Hi copy of an adjustment layer's
       mask or of a group *)
    if (D.BitDepth = 16) and (ObjHi(O) <> nil) and not O.IsAdjustment and not O.IsGroup then
    begin
      H := 2166136261;
      for Y := 0 to ObjHi(O).Height - 1 do
        for X := 0 to ObjHi(O).Width - 1 do
          H := (H xor ObjHi(O).PixelPtr(X, Y)^.A) * 16777619;
      Result := Result + Format(',h%x', [H]);
    end;
  end;
  H := 2166136261;
  for Y := 0 to D.Height - 1 do
    for X := 0 to D.Width - 1 do
      H := (H xor D.SelectionAt(X, Y)) * 16777619;
  Result := Result + Format('|sel%x', [H]);
end;

(* ---------------------------------------------------------------------- *)
(* the app's runner, without the UI: undo push, execute, record             *)
(* ---------------------------------------------------------------------- *)

var
  LastError: string;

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
    U.Push(Cmd.Caption);
    try
      Cmd.Exec(Cmd, D, R, nil);
    except
      on E: EMacroError do
      begin
        LastError := E.Message;
        U.Undo;
        Exit;
      end;
    end;
    D.Changed;
    MacroRecorder.Add(Id, R);
    Result := True;
  finally
    R.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* every command against the engine                                        *)
(* ---------------------------------------------------------------------- *)

type
  TOpCase = record
    Id, Key, Value: string;
    NeedsMask: Boolean;
  end;

const
  Ops: array[0..13] of TOpCase = (
    (Id: MaskAddId; Key: 'init'; Value: 'reveal'; NeedsMask: False),
    (Id: MaskAddId; Key: 'init'; Value: 'hide'; NeedsMask: False),
    (Id: MaskAddId; Key: 'init'; Value: 'selection'; NeedsMask: False),
    (Id: MaskAddId; Key: 'init'; Value: 'hide-selection'; NeedsMask: False),
    (Id: MaskDeleteId; Key: ''; Value: ''; NeedsMask: True),
    (Id: MaskApplyId; Key: ''; Value: ''; NeedsMask: True),
    (Id: MaskEnableId; Key: 'on'; Value: 'false'; NeedsMask: True),
    (Id: MaskLinkId; Key: 'on'; Value: 'false'; NeedsMask: True),
    (Id: MaskToSelectionId; Key: ''; Value: ''; NeedsMask: True),
    (Id: MaskFromSelectionId; Key: ''; Value: ''; NeedsMask: True),
    (Id: MaskFromSelectionId; Key: ''; Value: ''; NeedsMask: False),
    (Id: MaskInvertId; Key: ''; Value: ''; NeedsMask: True),
    (Id: MaskResetId; Key: ''; Value: ''; NeedsMask: True),
    (Id: MaskSetId; Key: 'default'; Value: '40'; NeedsMask: True));

  TargetNames: array[0..2] of string = ('pixel', 'group', 'adjustment');
  Targets: array[0..2] of Integer = (IxPixel, IxGroup, IxAdjust);

(* the state before op K on object T: a feathered mask (moved with its
   linked object), then another selection *)
procedure Prepare(D: TImgDocument; T, K: Integer);
begin
  if Ops[K].NeedsMask then
  begin
    SelEllipse(D);
    if AdjustmentAt(D, T) <> nil then AdjustMaskFromSelection(D, AdjustmentAt(D, T))
    else
    begin
      AddLayerMask(D, T, miFromSelection);
      D[T].LayerMask.DefaultColor := 200;
      if not D[T].IsGroup then
      begin
        (* the object moves after its mask was made: the linked mask follows *)
        D[T].Left := D[T].Left + 3;
        D[T].Top := D[T].Top - 1;
      end;
    end;
  end;
  SelRect(D);
  D.Changed;
end;

function Applies(K, TI: Integer): Boolean;
begin
  if TI = 2 then Result := K in [8, 9, 10, 11, 12] (* adjustment layers *)
  else if TI = 1 then Result := K <> 5            (* a group's mask is not applied *)
  else Result := True;
end;

procedure Direct(D: TImgDocument; T, K: Integer);
var
  A: TAdjustmentObject;
begin
  A := AdjustmentAt(D, T);
  case K of
    0: AddLayerMask(D, T, miRevealAll);
    1: AddLayerMask(D, T, miHideAll);
    2: AddLayerMask(D, T, miFromSelection);
    3: AddLayerMask(D, T, miHideSelection);
    4: DeleteLayerMask(D, T);
    5: ApplyLayerMask(D, T);
    6: SetMaskEnabled(D, T, False);
    7: SetMaskLinked(D, T, False);
    8: if A <> nil then AdjustMaskToSelection(D, A) else MaskToSelection(D, T);
    9, 10: if A <> nil then AdjustMaskFromSelection(D, A) else LayerMaskFromSelection(D, T);
    11: if A <> nil then AdjustMaskInvert(A) else InvertLayerMask(D, T);
    12: if A <> nil then AdjustMaskReset(D, A) else ResetLayerMask(D, T);
    13:
      begin
        D[T].LayerMask.SyncToOwner(D[T]);
        D[T].LayerMask.DefaultColor := 40;
      end;
  end;
  D.Changed;
end;

(* the mask value of object T at a document position *)
function MaskVal(D: TImgDocument; T, X, Y: Integer): Integer;
begin
  if AdjustmentAt(D, T) <> nil then Result := AdjustmentAt(D, T).MaskAt(X, Y)
  else if D[T].LayerMask = nil then Result := -1
  else Result := D[T].LayerMask.ValueAt(X, Y);
end;

procedure TestEveryCommand;
var
  Bits, TI, T, K, X, Y: Integer;
  A, B: TImgDocument;
  U: TUndoStack;
  MP: TMacroParams;
  Name, S0: string;
  Ok, Good: Boolean;
  Before: array of Integer;
begin
  for Bits := 8 to 16 do
  begin
    if (Bits <> 8) and (Bits <> 16) then Continue;
    for TI := 0 to 2 do
      for K := 0 to High(Ops) do
      begin
        T := Targets[TI];
        Name := Format('%d-bit %s %s %s=%s', [Bits, TargetNames[TI], Ops[K].Id, Ops[K].Key,
          Ops[K].Value]);
        A := MakeDoc(Bits);
        B := MakeDoc(Bits);
        U := TUndoStack.Create(A);
        MP := TMacroParams.Create;
        try
          Check((A.Count = 5) and A[IxGroup].IsGroup and (A[IxChild].Depth = 1) and
            (AdjustmentAt(A, IxAdjust) <> nil) and (A[IxAdjust].Depth = 0), 'document layout');
          Prepare(A, T, K);
          Prepare(B, T, K);
          (* the mask values before, for the value checks *)
          A.SyncLayerMasks;
          SetLength(Before, A.Width * A.Height);
          for Y := 0 to A.Height - 1 do
            for X := 0 to A.Width - 1 do Before[Y * A.Width + X] := MaskVal(A, T, X, Y);
          S0 := DocSig(A);
          if Ops[K].Key <> '' then MP.SetStr(Ops[K].Key, Ops[K].Value);
          if K = 13 then
          begin
            MP.SetBool('enabled', False);
            MP.SetBool('linked', False);
          end;
          MP.SetInt('index', T);
          Ok := RunCmd(A, U, Ops[K].Id, MP);
          if not Applies(K, TI) then
          begin
            Check(not Ok and (LastError <> '') and (DocSig(A) = S0) and (U.CurrentIndex = 0),
              Name + ': refused, nothing changed (' + LastError + ')');
            Continue;
          end;
          Check(Ok, Name + ': runs (' + LastError + ')');
          if K = 13 then
          begin
            SetMaskEnabled(B, T, False);
            SetMaskLinked(B, T, False);
          end;
          Direct(B, T, K);
          Check(SameComposite(A, B), Name + ': pixels = the engine call');
          Check(DocSig(A) = DocSig(B), Name + ': masks and selection = the engine call');
          Check(DocSig(A) <> S0, Name + ': the document changed');
          (* value checks that do not rely on the engine functions *)
          Good := True;
          for Y := 0 to A.Height - 1 do
            for X := 0 to A.Width - 1 do
              case K of
                9, 10: if MaskVal(A, T, X, Y) <> A.SelectionAt(X, Y) then Good := False;
                11: if MaskVal(A, T, X, Y) <> 255 - Before[Y * A.Width + X] then Good := False;
                12: if MaskVal(A, T, X, Y) <> 255 then Good := False;
                8: if A.SelectionAt(X, Y) <> Before[Y * A.Width + X] then Good := False;
              end;
          Check(Good, Name + ': mask values');
          if (K = 11) and (A[T].LayerMask <> nil) then
            Check(A[T].LayerMask.DefaultColor = 55, Name + ': the colour outside is inverted');
          (* undo gives the state before *)
          U.Undo;
          Check(DocSig(A) = S0, Name + ': undo');
        finally
          MP.Free;
          U.Free;
          A.Free;
          B.Free;
        end;
      end;
  end;
end;

(* the active object is the default target *)
procedure TestActiveDefault;
var
  A, B: TImgDocument;
  U: TUndoStack;
begin
  A := MakeDoc(8);
  B := MakeDoc(8);
  U := TUndoStack.Create(A);
  try
    SelRect(A);
    SelRect(B);
    A.ActiveIndex := IxAdjust;
    Check(RunCmd(A, U, MaskFromSelectionId, nil), 'active: from-selection on the adjustment');
    Check(RunCmd(A, U, MaskInvertId, nil), 'active: invert');
    AdjustMaskFromSelection(B, AdjustmentAt(B, IxAdjust));
    AdjustMaskInvert(AdjustmentAt(B, IxAdjust));
    B.ActiveIndex := IxAdjust;
    B.Changed;
    Check(SameComposite(A, B) and (DocSig(A) = DocSig(B)), 'active: = the engine on the active object');
    A.ActiveIndex := IxPixel;
    Check(RunCmd(A, U, MaskAddId, nil) and (A[IxPixel].LayerMask <> nil) and
      (A[IxPixel].LayerMask.ValueAt(1, 1) = 255), 'active: add (reveal by default)');
    Check(A.ActiveIndex = IxPixel, 'active: unchanged');
  finally
    U.Free;
    A.Free;
    B.Free;
  end;
end;

procedure TestUndoRedo;
var
  D: TImgDocument;
  U: TUndoStack;
  MP: TMacroParams;
  Sig: array[0..8] of string;
  I: Integer;

  procedure Step(N: Integer; const Id: string);
  begin
    Check(RunCmd(D, U, Id, MP), 'undo chain: ' + Id + ' (' + LastError + ')');
    Sig[N] := DocSig(D);
    Check(Sig[N] <> Sig[N - 1], 'undo chain: ' + Id + ' changes the document');
    MP.Clear;
  end;

begin
  D := MakeDoc(16);
  U := TUndoStack.Create(D);
  MP := TMacroParams.Create;
  try
    SelEllipse(D);
    D.Changed;
    Sig[0] := DocSig(D);
    MP.SetStr('init', 'selection');
    MP.SetInt('index', IxPixel);
    Step(1, MaskAddId);
    MP.SetInt('index', IxPixel);
    Step(2, MaskInvertId);
    MP.SetInt('index', IxPixel);
    MP.SetInt('default', 90);
    Step(3, MaskSetId);
    MP.SetInt('index', IxGroup);
    MP.SetStr('init', 'hide-selection');
    Step(4, MaskAddId);
    MP.SetInt('index', IxGroup);
    MP.SetBool('on', False);
    Step(5, MaskEnableId);
    MP.SetInt('index', IxAdjust);
    Step(6, MaskFromSelectionId);
    MP.SetInt('index', IxAdjust);
    Step(7, MaskInvertId);
    MP.SetInt('index', IxPixel);
    Step(8, MaskApplyId);
    for I := 7 downto 0 do
    begin
      U.Undo;
      Check(DocSig(D) = Sig[I], 'undo to step ' + IntToStr(I));
    end;
    for I := 1 to 8 do
    begin
      U.Redo;
      Check(DocSig(D) = Sig[I], 'redo to step ' + IntToStr(I));
    end;
  finally
    MP.Free;
    U.Free;
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* record, replay, batch                                                   *)
(* ---------------------------------------------------------------------- *)

procedure Rec(D: TImgDocument; U: TUndoStack; const Id, Args: string);
var
  MP: TMacroParams;
begin
  MP := TMacroParams.Create;
  try
    MP.Decode(Args);
    Check(RunCmd(D, U, Id, MP), 'record: ' + Id + ' ' + Args + ' (' + LastError + ')');
  finally
    MP.Free;
  end;
end;

(* the Wine scenario: a Curves layer whose mask is a rectangle, inverted *)
procedure CurvesMaskDirect(D: TImgDocument);
var
  A: TAdjustmentObject;
begin
  A := AddAdjustmentLayer(D, AdjustParamsFromJson(CurvesJson));
  MaskRect(D.Mask, IntRect(4, 3, 19, 13), moReplace, 0);
  AdjustMaskFromSelection(D, A);
  AdjustMaskInvert(A);
  D.Changed;
end;

procedure TestRecordReplayBatch;
var
  D, D2, Want: TImgDocument;
  U: TUndoStack;
  M, M2: TMacro;
  FN, FN2, Dir: string;
  I, Bits: Integer;
  J: TBatchJob;
  Run: TBatchRunner;
  S: TBatchStep;
  R, Got, WantR: TRaster;
  MP: TMacroParams;
begin
  (* a macro over every kind of target *)
  D := MakeDoc(8);
  U := TUndoStack.Create(D);
  M := nil;
  try
    MacroRecorder.Start('Layer masks');
    Rec(D, U, 'mask.ellipse', 'rect=5,3,28,22 feather=2');
    Rec(D, U, MaskAddId, 'init=selection index=1');
    Rec(D, U, MaskInvertId, 'index=1');
    Rec(D, U, MaskSetId, 'index=1 default=0');
    Rec(D, U, MaskLinkId, 'index=1 on=false');
    Rec(D, U, MaskAddId, 'init=hide-selection index=3');
    Rec(D, U, 'mask.rect', 'rect=10,2,20,12');
    Rec(D, U, MaskFromSelectionId, 'index=4');
    Rec(D, U, MaskInvertId, 'index=4');
    Rec(D, U, MaskToSelectionId, 'index=1');
    Rec(D, U, MaskResetId, 'index=3');
    Rec(D, U, MaskEnableId, 'index=3 on=false');
    Rec(D, U, MaskApplyId, 'index=1');
    M := MacroRecorder.Stop;
    Check((M <> nil) and (M.Count = 13), 'recorded 13 steps');
    FN := Root + 'masks' + MacroFileExt;
    M.SaveToFile(FN);
    M2 := TMacro.Create;
    try
      M2.LoadFromFile(FN);
      D2 := MakeDoc(8);
      try
        PlayMacro(M2, D2);
        Check(SameComposite(D, D2) and (DocSig(D) = DocSig(D2)), 'replay from file = recorded document');
      finally
        D2.Free;
      end;
    finally
      M2.Free;
    end;
    (* the same steps on a 16-bit document, recorded and replayed *)
    D2 := MakeDoc(16);
    Want := MakeDoc(16);
    try
      PlayMacro(M, D2);
      U.Free;
      U := TUndoStack.Create(Want);
      for I := 0 to M.Count - 1 do
        Check(RunCmd(Want, U, M[I].CommandId, M[I].Params), '16-bit run ' + M[I].CommandId);
      Check(SameComposite(D2, Want) and (DocSig(D2) = DocSig(Want)), 'replay on a 16-bit document = run');
    finally
      D2.Free;
      Want.Free;
    end;
  finally
    M.Free;
    U.Free;
    D.Free;
  end;

  (* the Wine scenario, recorded, replayed and batched *)
  for Bits := 8 to 16 do
  begin
    if (Bits <> 8) and (Bits <> 16) then Continue;
    D := MakeDoc(Bits);
    D.ActiveIndex := 0;
    U := TUndoStack.Create(D);
    M := nil;
    try
      MacroRecorder.Start('Curves mask');
      MP := TMacroParams.Create;
      try
        AdjustAddToParams(AdjustParamsFromJson(CurvesJson), MP);
        Check(RunCmd(D, U, AdjustAddId, MP), 'scenario: adjust.add');
      finally
        MP.Free;
      end;
      Rec(D, U, 'mask.rect', 'rect=4,3,15,10');
      Rec(D, U, MaskFromSelectionId, '');
      Rec(D, U, MaskInvertId, '');
      M := MacroRecorder.Stop;
      Check((M <> nil) and (M.Count = 4) and (M[2].CommandId = MaskFromSelectionId) and
        (M[3].CommandId = MaskInvertId), 'scenario: four steps recorded');
      Want := MakeDoc(Bits);
      try
        Want.ActiveIndex := 0;
        CurvesMaskDirect(Want);
        Check(SameComposite(D, Want) and (DocSig(D) = DocSig(Want)),
          Format('scenario %d-bit: recorded = direct', [Bits]));
      finally
        Want.Free;
      end;
      FN2 := Root + 'curvesmask' + MacroFileExt;
      M.SaveToFile(FN2);
    finally
      M.Free;
      U.Free;
      D.Free;
    end;
  end;

  (* batch: the scenario macro over two files *)
  Dir := Root + 'batch' + PathDelim;
  ForceDirectories(Dir + 'in');
  for I := 0 to 1 do
  begin
    R := TRaster.Create(30 + I * 7, 20 + I * 5);
    try
      R.Clear(MakePixel(40 + I * 100, 120, 200 - I * 50));
      R[3, 3] := MakePixel(250, 10, 10);
      R[10, 8] := MakePixel(10, 250, 10);
      SaveRasterToFile(R, Dir + 'in' + PathDelim + 'f' + IntToStr(I) + '.bmp');
    finally
      R.Free;
    end;
  end;
  J := TBatchJob.Create;
  try
    J.UseFolder := True;
    J.Folder := Dir + 'in';
    J.OutputDir := Dir + 'out';
    S := J.AddStep(bsMacro);
    S.MacroFile := FN2;
    S := J.AddStep(bsConvert);
    S.Ext := '.bmp';
    Run := TBatchRunner.Create(J);
    try
      Run.Run;
      Check(Run.OKCount = 2, Format('batch: %d ok, %d failed', [Run.OKCount, Run.FailCount]));
      for I := 0 to Run.ResultCount - 1 do
        if Run.Results[I].Status <> bfOK then WriteLn('  ', Run.Results[I].Message);
    finally
      Run.Free;
    end;
  finally
    J.Free;
  end;
  for I := 0 to 1 do
  begin
    R := LoadRasterFromFile(Dir + 'in' + PathDelim + 'f' + IntToStr(I) + '.bmp');
    Want := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
    WantR := TRaster.Create(0, 0);
    Got := nil;
    try
      Want[0].Raster.Assign(R);
      CurvesMaskDirect(Want);
      Want.Composite(WantR);
      Got := LoadRasterFromFile(Dir + 'out' + PathDelim + 'f' + IntToStr(I) + '.bmp');
      Check(SameRaster(Got, WantR), 'batch output = direct, file ' + IntToStr(I));
      (* and the mask made a difference *)
      Check((PCardinal(@Got.Data[4 * Got.Width + 5])^ = PCardinal(@R.Data[4 * R.Width + 5])^) and
        (PCardinal(@Got.Data[15 * Got.Width + 25])^ <> PCardinal(@R.Data[15 * R.Width + 25])^),
        'batch: the curve is masked out inside the rectangle only, file ' + IntToStr(I));
    finally
      R.Free;
      Want.Free;
      WantR.Free;
      Got.Free;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* bad parameters                                                          *)
(* ---------------------------------------------------------------------- *)

procedure TestBadParams;
var
  D: TImgDocument;
  U: TUndoStack;
  S0: string;
  MP: TMacroParams;

  procedure Bad(const Id, Args, What: string);
  var
    MP: TMacroParams;
    N: Integer;
  begin
    MP := TMacroParams.Create;
    try
      MP.Decode(Args);
      N := U.CurrentIndex;
      Check(not RunCmd(D, U, Id, MP) and (LastError <> '') and (DocSig(D) = S0) and
        (U.CurrentIndex = N), 'refused: ' + What + ' (' + LastError + ')');
    finally
      MP.Free;
    end;
  end;

begin
  D := MakeDoc(8);
  U := TUndoStack.Create(D);
  try
    D.ActiveIndex := IxPixel;
    S0 := DocSig(D);
    Bad(MaskInvertId, 'index=5', 'no object 5');
    Bad(MaskAddId, 'index=99', 'no object 99');
    Bad(MaskDeleteId, '', 'delete without a mask');
    Bad(MaskApplyId, 'index=1', 'apply without a mask');
    Bad(MaskEnableId, 'on=false', 'enable without a mask');
    Bad(MaskLinkId, 'on=false index=3', 'link without a mask (group)');
    Bad(MaskInvertId, 'index=0', 'invert without a mask');
    Bad(MaskResetId, '', 'reset without a mask');
    Bad(MaskSetId, 'default=0', 'set without a mask');
    Bad(MaskToSelectionId, '', 'to-selection without a mask');
    Bad(MaskAddId, 'init=selection', 'add from the selection without one');
    Bad(MaskAddId, 'init=hide-selection index=3', 'hide-selection without a selection');
    Bad(MaskFromSelectionId, '', 'from-selection without a selection');
    Bad(MaskFromSelectionId, 'index=4', 'adjustment from-selection without a selection');
    Bad(MaskAddId, 'index=4', 'add on an adjustment layer');
    Bad(MaskDeleteId, 'index=4', 'delete an adjustment layer''s mask');
    Bad(MaskApplyId, 'index=4', 'apply an adjustment layer''s mask');
    Bad(MaskEnableId, 'index=4 on=false', 'disable an adjustment layer''s mask');
    Bad(MaskLinkId, 'index=4 on=false', 'unlink an adjustment layer''s mask');
    Bad(MaskSetId, 'index=4 default=0', 'set on an adjustment layer');
    Bad(MaskAddId, 'init=bogus', 'unknown init');
    Bad(MaskAddId, 'index=-1', 'negative index');
    Bad(MaskSetId, 'default=300', 'default out of range');
    Bad(MaskInvertId, 'colour=1', 'unknown parameter');
    (* with masks: already has one, group apply, empty set *)
    SelEllipse(D);
    AddLayerMask(D, IxPixel, miFromSelection);
    AddLayerMask(D, IxGroup, miRevealAll);
    D.Changed;
    U.Free;
    U := TUndoStack.Create(D);
    S0 := DocSig(D);
    Bad(MaskAddId, 'index=1', 'add over an existing mask');
    Bad(MaskApplyId, 'index=3', 'apply a group''s mask');
    Bad(MaskSetId, 'index=1', 'set with nothing to set');
    try
      RunMacroQuery(D, MaskGetId, nil);
      Check(True, 'get on the active object');
    except
      on E: Exception do Check(False, 'get on the active object: ' + E.Message);
    end;
    MP := TMacroParams.Create;
    try
      MP.SetInt('index', 9);
      try
        RunMacroQuery(D, MaskGetId, MP);
        Check(False, 'get: no object 9 is an error');
      except
        on E: EMacroError do Check(Pos('no object 9', E.Message) > 0, 'get: no object 9 is an error');
      end;
    finally
      MP.Free;
    end;
    Check(DocSig(D) = S0, 'queries change nothing');
  finally
    U.Free;
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* object.mask-get                                                         *)
(* ---------------------------------------------------------------------- *)

function GetJson(D: TImgDocument; Index: Integer): TJsonNode;
var
  MP: TMacroParams;
begin
  MP := TMacroParams.Create;
  try
    if Index >= 0 then MP.SetInt('index', Index);
    Result := JsonTryParse(RunMacroQuery(D, MaskGetId, MP));
  finally
    MP.Free;
  end;
end;

procedure TestGet;
var
  D: TImgDocument;
  N: TJsonNode;
begin
  D := MakeDoc(8);
  try
    D.ActiveIndex := IxPixel;
    N := GetJson(D, -1);
    try
      Check((N <> nil) and N.GetBool('ok') and not N.GetBool('has_mask') and
        (N.Find('index').Num = IxPixel) and (N.Find('object').Str = 'layer') and
        (N.Find('objects_with_masks').Count = 1) and
        (N.Find('objects_with_masks').Items[0].Num = IxAdjust), 'get: no mask, lists the adjustment');
    finally
      N.Free;
    end;
    MaskRect(D.Mask, IntRect(0, 0, 20, 28), moReplace, 0);
    AddLayerMask(D, IxPixel, miHideSelection);
    D[IxPixel].LayerMask.DefaultColor := 10;
    SetMaskEnabled(D, IxPixel, False);
    D[IxPixel].Left := 4; (* the linked mask follows on the next sync *)
    D.MaskTarget := True;
    N := GetJson(D, IxPixel);
    try
      Check((N <> nil) and N.GetBool('has_mask') and (N.Find('kind').Str = 'layer') and
        not N.GetBool('enabled') and N.GetBool('linked') and (N.Find('default').Num = 10) and
        (N.Find('density').Num = 100) and (N.Find('feather').Num = 0) and
        (N.FindPath('bounds.x').Num = 4) and (N.FindPath('bounds.width').Num = 40) and
        (N.FindPath('bounds.height').Num = 28) and N.GetBool('editing') and
        not N.GetBool('viewing') and (N.GetInt('mean') = 103), 'get: layer mask state ' +
        N.ToJson);
    finally
      N.Free;
    end;
    N := GetJson(D, IxAdjust);
    try
      Check((N <> nil) and N.GetBool('has_mask') and (N.Find('kind').Str = 'adjustment') and
        (N.Find('object').Str = 'adjustment') and N.GetBool('enabled') and
        (N.Find('mean').Num = 255) and not N.GetBool('editing'), 'get: adjustment mask');
    finally
      N.Free;
    end;
    N := GetJson(D, IxGroup);
    try
      Check((N <> nil) and (N.Find('object').Str = 'group') and not N.GetBool('has_mask') and
        (N.Find('objects_with_masks').Count = 2), 'get: group without a mask');
    finally
      N.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* agent tools                                                             *)
(* ---------------------------------------------------------------------- *)

type
  TTestHost = class(TAgentHost)
  public
    FDoc: TImgDocument;
    Ran: TStringList;
    function Doc: TImgDocument; override;
    procedure RunCommand(const Id: string; P: TMacroParams; const UndoName: string); override;
    function Confirm(const Title, Question: string): Boolean; override;
  end;

function TTestHost.Doc: TImgDocument;
begin
  Result := FDoc;
end;

procedure TTestHost.RunCommand(const Id: string; P: TMacroParams; const UndoName: string);
begin
  Ran.Add(Id);
  ExecuteMacroCommand(FDoc, Id, P);
  FDoc.Changed;
end;

function TTestHost.Confirm(const Title, Question: string): Boolean;
begin
  Result := True;
end;

procedure TestAgentTools;
const
  Ids: array[0..9] of string = (MaskAddId, MaskDeleteId, MaskApplyId, MaskEnableId, MaskLinkId,
    MaskToSelectionId, MaskFromSelectionId, MaskInvertId, MaskResetId, MaskSetId);
var
  L: TAgentToolList;
  T: TAgentTool;
  H: TTestHost;
  St: TAgentToolStatus;
  Sum, Res: string;
  I: Integer;
  N: TJsonNode;
begin
  L := TAgentToolList.Create;
  H := TTestHost.Create;
  H.Ran := TStringList.Create;
  H.FDoc := MakeDoc(8);
  try
    L.Build;
    Check(L.Count = MacroCommandCount + MacroQueryCount + 4, 'agent: one tool per command and query');
    for I := 0 to High(Ids) do
    begin
      T := L.FindCommand(Ids[I]);
      Check((T <> nil) and (T.Name = AgentToolName(Ids[I])) and
        (T.Schema.Find('properties').Find('index') <> nil) and
        (Pos('Layer Mask', T.Description) > 0), 'agent: tool for ' + Ids[I]);
    end;
    T := L.Find(AgentToolName(MaskGetId));
    Check((T <> nil) and (T.Kind = atQuery) and (Pos('read-only', T.Description) > 0) and
      (Pos('density', T.Description) > 0), 'agent: object_mask-get query tool');
    T := L.FindCommand(MaskAddId);
    Check((T <> nil) and (T.Schema.FindPath('properties.init.enum') <> nil) and
      (T.Schema.FindPath('properties.init.enum').Count = 4), 'agent: init choices');
    Check(Pos('object_mask-get', AgentDefaultSystemPrompt) > 0, 'agent: system prompt explains layer masks');

    Res := AgentExecuteTool(H, L, AgentToolName(MaskAddId), '{"init":"hide","index":1}', St, Sum);
    Check((St = tsOk) and (H.FDoc[1].LayerMask <> nil) and (H.Ran.Count = 1), 'agent: add runs: ' + Res);
    Res := AgentExecuteTool(H, L, AgentToolName(MaskGetId), '{"index":1}', St, Sum);
    N := JsonTryParse(Res);
    try
      Check((St = tsOk) and (N <> nil) and N.GetBool('has_mask') and (N.Find('mean').Num = 0) and
        (H.Ran.Count = 1), 'agent: get reports a hidden mask, runs nothing: ' + Res);
    finally
      N.Free;
    end;
    Res := AgentExecuteTool(H, L, AgentToolName(MaskInvertId), '{"index":1}', St, Sum);
    Check((St = tsOk) and (H.FDoc[1].LayerMask.ValueAt(3, 3) = 255), 'agent: invert: ' + Res);
    Res := AgentExecuteTool(H, L, AgentToolName(MaskDeleteId), '{"index":42}', St, Sum);
    Check((St = tsError) and (Pos('"ok":false', Res) > 0) and (H.FDoc[1].LayerMask <> nil),
      'agent: a bad index is a tool error: ' + Res);
    Res := AgentExecuteTool(H, L, AgentToolName(MaskApplyId), '{"index":4}', St, Sum);
    Check((St = tsError) and (Pos('adjustment', Res) > 0), 'agent: apply on an adjustment is refused: ' + Res);
  finally
    H.FDoc.Free;
    H.Ran.Free;
    H.Free;
    L.Free;
  end;
end;

(* the commands replace ImgMacro's object.mask-* in place: same ids, same
   parameters, the same place in the list *)
procedure TestRegistry;
var
  C: TMacroCommand;
begin
  C := FindMacroCommand(MaskAddId);
  Check((C <> nil) and (C.ParamIndex('init') >= 0) and (C.ParamIndex('index') >= 0) and
    (C.Category = 'Object/Layer Mask'), 'registry: object.mask-add replaced, init kept');
  C := FindMacroCommand(MaskEnableId);
  Check((C <> nil) and (C.ParamIndex('on') >= 0), 'registry: enable keeps on');
  Check(FindMacroQuery(MaskGetId) <> nil, 'registry: the query');
  Check(FindMacroCommand(MaskGetId) = nil, 'registry: the query is not a command');
end;

begin
  Passed := 0;
  Failed := 0;
  Root := GetEnvironmentVariable('FMX_TEST_OUT');
  if Root = '' then Root := GetTempDir;
  Root := IncludeTrailingPathDelimiter(Root) + 'maskcmd' + PathDelim;
  ForceDirectories(Root);
  try
    TestRegistry;
    TestEveryCommand;
    TestActiveDefault;
    TestUndoRedo;
    TestBadParams;
    TestGet;
    TestRecordReplayBatch;
    TestAgentTools;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestMaskCmd: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
