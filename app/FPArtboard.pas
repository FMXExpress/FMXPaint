unit FPArtboard;

(*
  FMXPaint - Object > Artboard: New Artboard..., Artboard Properties...,
  Convert to Artboard, Remove Artboard, Remove Artboard and Ungroup,
  (frame12) Artboard Guides..., Artboard Presets....

  Every change is a macro command (ImgSmartUiCmd: object.artboard-new,
  -convert, -remove; ImgShapeMaskCmd: object.artboard-set) run through
  Host.RunCommand, so it is one undo step and is recorded in macros.
  (frame12) The properties choose the size preset the artboard records
  (object.artboard-preset); the guides dialog adds, moves and deletes the
  artboard's own guides (object.artboard-guide-add / -move / -delete), each an undo step; the
  presets dialog defines and deletes the user's own size presets
  (object.artboard-preset-define / -delete), kept in the settings folder
  (artboard-presets.txt).
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.SpinBox, FMX.EditBox, FMX.Edit, FMX.Objects,
  ImgCore, ImgFile, ImgMacro, ImgArtboard, ImgShapeMaskCmd, ImgSmartUiCmd, FPPlugins, FPDialogs,
  ImgUndo, ImgArtboardPresets, ImgArtboardCmd; (* frame12 *)

(* the artboard of object I (I itself, or the top-level group holding it); -1 when none *)
function ArtboardIndexFor(Doc: TImgDocument; I: Integer): Integer;
procedure ShowNewArtboard(Host: TFPHost);
procedure ShowArtboardProps(Host: TFPHost);
(* frame12 *)
procedure ShowArtboardGuides(Host: TFPHost);
procedure ShowArtboardPresets(Host: TFPHost);
(* the user's presets from the settings folder (once) *)
procedure EnsureArtboardPresets(Host: TFPHost);

implementation

const
  BgNames: array[0..3] of string = ('White', 'Black', 'Transparent', 'Colour');
  BgKeys: array[0..3] of string = ('white', 'black', 'transparent', 'color');

function ArtboardIndexFor(Doc: TImgDocument; I: Integer): Integer;
var
  D: Integer;
begin
  Result := -1;
  if (Doc = nil) or (I < 0) or (I >= Doc.Count) then Exit;
  D := Doc[I].Depth;
  while I < Doc.Count do
  begin
    if (Doc[I].Depth <= D) then
    begin
      if Doc[I].IsGroup and (ObjArtboard(Doc[I]) <> nil) then Exit(I);
      D := Doc[I].Depth - 1;
      if D < 0 then Exit;
    end;
    Inc(I);
  end;
end;

function HexOf(const C: TPixel): string;
begin
  Result := Format('#%.2x%.2x%.2x', [C.R, C.G, C.B]);
end;

function BgIndex(T: Integer): Integer;
begin
  case T of
    ArtBgBlack: Result := 1;
    ArtBgTransparent: Result := 2;
    ArtBgColor: Result := 3;
  else
    Result := 0;
  end;
end;

type
  (* the settings both dialogs share *)
  TArtDlg = class(TFPDialog)
  protected
    FName: TEdit;
    FX, FY, FW, FH: TSpinBox;
    FBg: TComboBox;
    FColorBtn: TButton;
    FSwatch: TRectangle;
    FClip: TCheckBox;
    FColor: TPixel;
    FY0: Single;
    procedure BuildCommon(Y: Single; const AName: string; const R: TIntRect; BgType: Integer;
      const C: TPixel; Clip: Boolean);
    procedure ColorClick(Sender: TObject);
    procedure BgChange(Sender: TObject);
    procedure ShowColor;
  public
    procedure FillParams(P: TMacroParams; WithRect: Boolean);
  end;

  TNewArtDlg = class(TArtDlg)
  private
    FFrom: TComboBox;
    FPreset: TComboBox;
    FDoc: TImgDocument;
    procedure FromChange(Sender: TObject);
  public
    constructor CreateFor(Doc: TImgDocument);
    procedure FillNew(P: TMacroParams);
  end;

  TArtPropsDlg = class(TArtDlg)
  private
    FPresetBox: TComboBox; (* frame12: '(none)', then the presets *)
    procedure PresetChange(Sender: TObject);
  public
    constructor CreateFor(Doc: TImgDocument; Index: Integer);
    function PresetChoice: string; (* frame12 *)
  end;

  (* ---- frame12 ---- the artboard's guides: each button runs a command *)
  TArtGuidesDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FIndex: Integer;
    FList: TListBox;
    FOrient: TComboBox;
    FPos: TSpinBox;
    procedure Fill;
    procedure ListChange(Sender: TObject);
    procedure AddClick(Sender: TObject);
    procedure MoveClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
    procedure DeleteAllClick(Sender: TObject);
    procedure RunGuide(const Id: string; P: TMacroParams; const UndoName: string);
  public
    constructor CreateFor(Host: TFPHost; Index: Integer);
  end;

  (* the user's own size presets *)
  TArtPresetsDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FList: TListBox;
    FName: TEdit;
    FW, FH: TSpinBox;
    procedure Fill;
    procedure ListChange(Sender: TObject);
    procedure DefineClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
  public
    constructor CreateFor(Host: TFPHost);
  end;
  (* ---- end frame12 ---- *)

{ TArtDlg }

procedure TArtDlg.BuildCommon(Y: Single; const AName: string; const R: TIntRect; BgType: Integer;
  const C: TPixel; Clip: Boolean);
begin
  AddLabel('Name:', 16, Y + 2, 90);
  FName := AddEdit(110, Y, 260, AName);
  Y := Y + 34;
  AddLabel('X:', 16, Y + 2, 30);
  FX := AddSpin(40, Y, 90, -MaxImageDim, MaxImageDim, R.Left);
  AddLabel('Y:', 150, Y + 2, 30);
  FY := AddSpin(174, Y, 90, -MaxImageDim, MaxImageDim, R.Top);
  Y := Y + 32;
  AddLabel('Width:', 16, Y + 2, 60);
  FW := AddSpin(80, Y, 90, 1, MaxImageDim, Max(1, RectWidth(R)));
  AddLabel('Height:', 186, Y + 2, 60);
  FH := AddSpin(250, Y, 90, 1, MaxImageDim, Max(1, RectHeight(R)));
  Y := Y + 40;
  AddLabel('Background:', 16, Y + 2, 90);
  FBg := AddCombo(110, Y, 150, BgNames, BgIndex(BgType));
  FBg.OnChange := BgChange;
  FColorBtn := AddButton('Colour...', 272, Y - 2, 90);
  FColorBtn.OnClick := ColorClick;
  FSwatch := TRectangle.Create(Self);
  FSwatch.Parent := Self;
  FSwatch.SetBounds(370, Y, 24, 24);
  FColor := C;
  Y := Y + 36;
  FClip := AddCheck('Clip the layers to the artboard', 16, Y, Clip, 320);
  FY0 := Y + 30;
  ShowColor;
end;

procedure TArtDlg.ShowColor;
begin
  FSwatch.Fill.Color := TAlphaColor($FF000000 or (Cardinal(FColor.R) shl 16) or (Cardinal(FColor.G) shl 8) or
    FColor.B);
  FColorBtn.Enabled := FBg.ItemIndex = 3;
  FSwatch.Visible := FBg.ItemIndex = 3;
end;

procedure TArtDlg.BgChange(Sender: TObject);
begin
  ShowColor;
end;

procedure TArtDlg.ColorClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FColor;
  if DlgPickColor(C, 'Artboard Background') then
  begin
    FColor := C;
    FColor.A := 255;
    ShowColor;
  end;
end;

procedure TArtDlg.FillParams(P: TMacroParams; WithRect: Boolean);
begin
  if Trim(FName.Text) <> '' then P.SetStr('name', Trim(FName.Text));
  if WithRect then
    P.SetStr('rect', Format('%d,%d,%d,%d', [Round(FX.Value), Round(FY.Value), Round(FW.Value), Round(FH.Value)]));
  if FBg.ItemIndex >= 0 then P.SetStr('background', BgKeys[FBg.ItemIndex]);
  if FBg.ItemIndex = 3 then P.SetStr('color', HexOf(FColor));
  P.SetBool('clip', FClip.IsChecked);
end;

{ TNewArtDlg }

constructor TNewArtDlg.CreateFor(Doc: TImgDocument);
var
  I: Integer;
  R: TIntRect;
begin
  inherited CreateDlg('New Artboard', 420, 310);
  FDoc := Doc;
  AddLabel('From:', 16, 14, 90);
  FFrom := AddCombo(110, 12, 260, ['The selection', 'The canvas', 'A size preset', 'Custom'], 1);
  if Doc.HasSelection then FFrom.ItemIndex := 0;
  FFrom.OnChange := FromChange;
  AddLabel('Preset:', 16, 46, 90);
  FPreset := AddCombo(110, 44, 260, [], 0);
  for I := 0 to ArtboardPresetCount - 1 do FPreset.Items.Add(ArtboardPresetName(I));
  FPreset.ItemIndex := 0;
  FPreset.OnChange := FromChange;
  R := IntRect(0, 0, Doc.Width, Doc.Height);
  BuildCommon(82, '', R, ArtBgWhite, MakePixel(255, 255, 255, 255), True);
  FName.TextPrompt := 'Artboard N';
  AddOkCancel('Create');
  FromChange(nil);
end;

procedure TNewArtDlg.FromChange(Sender: TObject);
var
  R: TIntRect;
  W, H: Integer;
begin
  FPreset.Enabled := FFrom.ItemIndex = 2;
  case FFrom.ItemIndex of
    0:
      if FDoc.HasSelection then R := IntersectIntRect(FDoc.Mask.Bounds, IntRect(0, 0, FDoc.Width, FDoc.Height))
      else R := IntRect(0, 0, FDoc.Width, FDoc.Height);
    2:
      begin
        ArtboardPresetSize(FPreset.ItemIndex, W, H);
        R := IntRect(0, 0, W, H);
      end;
    3: Exit;
  else
    R := IntRect(0, 0, FDoc.Width, FDoc.Height);
  end;
  FX.Value := R.Left;
  FY.Value := R.Top;
  FW.Value := Max(1, RectWidth(R));
  FH.Value := Max(1, RectHeight(R));
end;

procedure TNewArtDlg.FillNew(P: TMacroParams);
begin
  case FFrom.ItemIndex of
    0:
      if FDoc.HasSelection then P.SetStr('from', 'selection') else P.SetStr('from', 'canvas');
    1: P.SetStr('from', 'canvas');
    2:
      begin
        P.SetStr('from', 'preset');
        P.SetStr('preset', Copy(FPreset.Items[FPreset.ItemIndex], 1,
          Pos(' (', FPreset.Items[FPreset.ItemIndex]) - 1));
      end;
  else
    P.SetStr('from', 'rect');
  end;
  FillParams(P, FFrom.ItemIndex = 3);
end;

{ TArtPropsDlg }

constructor TArtPropsDlg.CreateFor(Doc: TImgDocument; Index: Integer);
var
  A: TArtboard;
  I: Integer; (* frame12 *)
begin
  inherited CreateDlg('Artboard Properties', 420, 300); (* frame12: + preset *)
  A := ObjArtboard(Doc[Index]);
  BuildCommon(14, Doc[Index].Name, ArtRect(Doc[Index]), A.BgType, A.Color, A.Clip);
  (* ---- frame12 ---- the size preset it records *)
  AddLabel('Preset:', 16, 222, 90);
  FPresetBox := AddCombo(110, 220, 260, ['(none)'], 0);
  for I := 0 to ArtboardPresetCount - 1 do
  begin
    FPresetBox.Items.Add(ArtboardPresetName(I));
    if (A.PresetName <> '') and SameText(PresetBaseName(I), A.PresetName) then FPresetBox.ItemIndex := I + 1;
  end;
  if (A.PresetName <> '') and (FPresetBox.ItemIndex = 0) then
  begin
    FPresetBox.Items.Add(A.PresetName);
    FPresetBox.ItemIndex := FPresetBox.Items.Count - 1;
  end;
  FPresetBox.OnChange := PresetChange;
  (* ---- end frame12 ---- *)
  AddOkCancel;
end;

(* ---- frame12 ---- *)
procedure TArtPropsDlg.PresetChange(Sender: TObject);
var
  W, H: Integer;
begin
  if (FPresetBox.ItemIndex >= 1) and ArtboardPresetSize(FPresetBox.ItemIndex - 1, W, H) then
  begin
    FW.Value := W;
    FH.Value := H;
  end;
end;

function TArtPropsDlg.PresetChoice: string;
var
  S: string;
begin
  if FPresetBox.ItemIndex <= 0 then Exit('');
  S := FPresetBox.Items[FPresetBox.ItemIndex];
  if Pos(' (', S) > 0 then Result := Copy(S, 1, Pos(' (', S) - 1) else Result := S;
end;

{ TArtGuidesDlg }

constructor TArtGuidesDlg.CreateFor(Host: TFPHost; Index: Integer);
var
  B: TButton;
begin
  inherited CreateDlg('Artboard Guides - ' + Host.Doc[Index].Name, 440, 330);
  FHost := Host;
  FIndex := Index;
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(16, 14, 250, 250);
  FList.OnChange := ListChange;
  AddLabel('Orientation:', 280, 14, 140);
  FOrient := AddCombo(280, 36, 144, ['Horizontal', 'Vertical'], 0);
  AddLabel('Position (px):', 280, 70, 140);
  FPos := AddSpin(280, 92, 144, -MaxImageDim, MaxImageDim, 0);
  FPos.DecimalDigits := 2;
  B := AddButton('Add', 280, 130, 144);
  B.OnClick := AddClick;
  B := AddButton('Move', 280, 164, 144);
  B.OnClick := MoveClick;
  B := AddButton('Delete', 280, 198, 144);
  B.OnClick := DeleteClick;
  B := AddButton('Delete All', 280, 232, 144);
  B.OnClick := DeleteAllClick;
  AddLabel('Counted from the artboard''s left or top edge; they move with it.', 16, 274, 410);
  B := AddButton('Close', 334, 296, 90, mrOk);
  B.Default := True;
  Fill;
end;

procedure TArtGuidesDlg.Fill;
var
  A: TArtboard;
  I, K: Integer;
  S: string;
begin
  K := FList.ItemIndex;
  FList.Clear;
  A := ObjArtboard(FHost.Doc[FIndex]);
  if A = nil then Exit;
  for I := 0 to High(A.Guides) do
  begin
    if A.Guides[I].Vertical then S := 'Vertical' else S := 'Horizontal';
    FList.Items.Add(Format('%d: %s at %s px', [I + 1, S, FloatToStrF(A.Guides[I].Pos, ffGeneral, 8, 2)]));
  end;
  if K >= FList.Items.Count then K := FList.Items.Count - 1;
  FList.ItemIndex := K;
end;

procedure TArtGuidesDlg.ListChange(Sender: TObject);
var
  A: TArtboard;
  K: Integer;
begin
  A := ObjArtboard(FHost.Doc[FIndex]);
  K := FList.ItemIndex;
  if (A = nil) or (K < 0) or (K > High(A.Guides)) then Exit;
  if A.Guides[K].Vertical then FOrient.ItemIndex := 1 else FOrient.ItemIndex := 0;
  FPos.Value := A.Guides[K].Pos;
end;

procedure TArtGuidesDlg.RunGuide(const Id: string; P: TMacroParams; const UndoName: string);
begin
  P.SetInt('index', FIndex);
  try
    FHost.RunCommand(Id, P, UndoName);
  except
    on E: Exception do FHost.SetStatus(UndoName + ': ' + E.Message);
  end;
  Fill;
end;

function OrientKey(I: Integer): string;
begin
  if I = 1 then Result := 'vertical' else Result := 'horizontal';
end;

procedure TArtGuidesDlg.AddClick(Sender: TObject);
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.SetStr('orientation', OrientKey(FOrient.ItemIndex));
    P.SetFloat('position', FPos.Value);
    RunGuide(ArtGuideAddId, P, 'Add Artboard Guide');
    FList.ItemIndex := FList.Items.Count - 1;
  finally
    P.Free;
  end;
end;

procedure TArtGuidesDlg.MoveClick(Sender: TObject);
var
  P: TMacroParams;
begin
  if FList.ItemIndex < 0 then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('guide', FList.ItemIndex);
    P.SetStr('orientation', OrientKey(FOrient.ItemIndex));
    P.SetFloat('position', FPos.Value);
    RunGuide(ArtGuideMoveId, P, 'Move Artboard Guide');
  finally
    P.Free;
  end;
end;

procedure TArtGuidesDlg.DeleteClick(Sender: TObject);
var
  P: TMacroParams;
begin
  if FList.ItemIndex < 0 then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('guide', FList.ItemIndex);
    RunGuide(ArtGuideDeleteId, P, 'Delete Artboard Guide');
  finally
    P.Free;
  end;
end;

procedure TArtGuidesDlg.DeleteAllClick(Sender: TObject);
var
  P: TMacroParams;
begin
  if FList.Items.Count = 0 then Exit;
  P := TMacroParams.Create;
  try
    P.SetBool('all', True);
    RunGuide(ArtGuideDeleteId, P, 'Delete Artboard Guides');
  finally
    P.Free;
  end;
end;

{ TArtPresetsDlg }

constructor TArtPresetsDlg.CreateFor(Host: TFPHost);
var
  B: TButton;
begin
  inherited CreateDlg('Artboard Presets', 460, 330);
  FHost := Host;
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(16, 14, 250, 250);
  FList.OnChange := ListChange;
  AddLabel('Name:', 280, 14, 160);
  FName := AddEdit(280, 36, 164, '');
  AddLabel('Width:', 280, 70, 70);
  FW := AddSpin(350, 68, 94, 1, MaxImageDim, 1080);
  AddLabel('Height:', 280, 102, 70);
  FH := AddSpin(350, 100, 94, 1, MaxImageDim, 1080);
  B := AddButton('Add / Change', 280, 140, 164);
  B.OnClick := DefineClick;
  B := AddButton('Delete', 280, 174, 164);
  B.OnClick := DeleteClick;
  AddLabel('Built-in presets (marked *) cannot be changed.', 16, 274, 430);
  B := AddButton('Close', 354, 296, 90, mrOk);
  B.Default := True;
  Fill;
end;

procedure TArtPresetsDlg.Fill;
var
  I, Builtin: Integer;
begin
  FList.Clear;
  Builtin := ArtboardPresetCount - UserPresetCount;
  for I := 0 to ArtboardPresetCount - 1 do
    if I < Builtin then FList.Items.Add('* ' + ArtboardPresetName(I))
    else FList.Items.Add(ArtboardPresetName(I));
end;

procedure TArtPresetsDlg.ListChange(Sender: TObject);
var
  W, H: Integer;
begin
  if FList.ItemIndex < 0 then Exit;
  FName.Text := PresetBaseName(FList.ItemIndex);
  if ArtboardPresetSize(FList.ItemIndex, W, H) then
  begin
    FW.Value := W;
    FH.Value := H;
  end;
end;

procedure RunPreset(Host: TFPHost; const Id: string; P: TMacroParams);
var
  R: TMacroParams;
  C: TMacroCommand;
begin
  (* no document change: run without an undo step, but recorded *)
  C := FindMacroCommand(Id);
  R := ResolveMacroParams(C, P);
  try
    C.Exec(C, Host.Doc, R, nil);
    MacroRecorder.Add(Id, R);
  finally
    R.Free;
  end;
end;

procedure TArtPresetsDlg.DefineClick(Sender: TObject);
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.SetStr('name', Trim(FName.Text));
    P.SetInt('width', Round(FW.Value));
    P.SetInt('height', Round(FH.Value));
    try
      RunPreset(FHost, ArtPresetDefineId, P);
    except
      on E: Exception do FHost.SetStatus('Artboard preset: ' + E.Message);
    end;
  finally
    P.Free;
  end;
  Fill;
end;

procedure TArtPresetsDlg.DeleteClick(Sender: TObject);
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.SetStr('name', Trim(FName.Text));
    try
      RunPreset(FHost, ArtPresetDeleteId, P);
    except
      on E: Exception do FHost.SetStatus('Artboard preset: ' + E.Message);
    end;
  finally
    P.Free;
  end;
  Fill;
end;

procedure EnsureArtboardPresets(Host: TFPHost);
begin
  if (ArtboardPresetsFile = '') and (Host <> nil) and (Host.SettingsDir <> '') then
    ArtboardPresetsLoad(IncludeTrailingPathDelimiter(Host.SettingsDir) + 'artboard-presets.txt');
end;
(* ---- end frame12 ---- *)

{ ---- commands ---- }

procedure Run(Host: TFPHost; const Id: string; P: TMacroParams; const UndoName: string);
begin
  try
    Host.RunCommand(Id, P, UndoName);
  except
    on E: Exception do Host.SetStatus(UndoName + ': ' + E.Message);
  end;
end;

procedure ShowNewArtboard(Host: TFPHost);
var
  D: TNewArtDlg;
  P: TMacroParams;
begin
  if Host.Doc = nil then Exit;
  EnsureArtboardPresets(Host); (* frame12 *)
  P := TMacroParams.Create;
  try
    D := TNewArtDlg.CreateFor(Host.Doc);
    try
      if not D.Execute then Exit;
      D.FillNew(P);
    finally
      D.Free;
    end;
    Run(Host, ArtboardNewId, P, 'New Artboard');
  finally
    P.Free;
  end;
end;

procedure ShowArtboardProps(Host: TFPHost);
var
  D: TArtPropsDlg;
  P: TMacroParams;
  K: Integer;
  Pre: string; (* frame12 *)
begin
  if Host.Doc = nil then Exit;
  EnsureArtboardPresets(Host); (* frame12 *)
  K := ArtboardIndexFor(Host.Doc, Host.Doc.ActiveIndex);
  if K < 0 then
  begin
    Host.SetStatus('The active object is not on an artboard (Object > Artboard > New Artboard)');
    Exit;
  end;
  P := TMacroParams.Create;
  try
    D := TArtPropsDlg.CreateFor(Host.Doc, K);
    try
      if not D.Execute then Exit;
      P.SetInt('index', K);
      D.FillParams(P, True);
      Pre := D.PresetChoice; (* frame12 *)
    finally
      D.Free;
    end;
    Run(Host, ArtboardSetId, P, 'Artboard Properties');
    (* ---- frame12 ---- the preset it records, in the same undo step *)
    if (ObjArtboard(Host.Doc[K]) <> nil) and not SameText(ObjArtboard(Host.Doc[K]).PresetName, Pre) then
    begin
      P.Clear;
      P.SetInt('index', K);
      P.SetStr('preset', Pre);
      P.SetBool('resize', False);
      try
        if Host.RunCommand(ArtboardPresetId, P, 'Artboard Properties') then Host.Undo.DiscardLast;
      except
        on E: Exception do Host.SetStatus('Artboard Properties: ' + E.Message);
      end;
    end;
    (* ---- end frame12 ---- *)
  finally
    P.Free;
  end;
end;

(* ---- frame12 ---- *)
procedure ShowArtboardGuides(Host: TFPHost);
var
  D: TArtGuidesDlg;
  K: Integer;
begin
  if Host.Doc = nil then Exit;
  K := ArtboardIndexFor(Host.Doc, Host.Doc.ActiveIndex);
  if K < 0 then
  begin
    Host.SetStatus('The active object is not on an artboard (Object > Artboard > New Artboard)');
    Exit;
  end;
  D := TArtGuidesDlg.CreateFor(Host, K);
  try
    D.Execute;
  finally
    D.Free;
  end;
end;

procedure ShowArtboardPresets(Host: TFPHost);
var
  D: TArtPresetsDlg;
begin
  EnsureArtboardPresets(Host);
  D := TArtPresetsDlg.CreateFor(Host);
  try
    D.Execute;
  finally
    D.Free;
  end;
end;

procedure CmdGuides(Host: TFPHost);
begin
  ShowArtboardGuides(Host);
end;

procedure CmdPresets(Host: TFPHost);
begin
  ShowArtboardPresets(Host);
end;
(* ---- end frame12 ---- *)

procedure CmdNew(Host: TFPHost);
begin
  ShowNewArtboard(Host);
end;

procedure CmdProps(Host: TFPHost);
begin
  ShowArtboardProps(Host);
end;

procedure CmdConvert(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  Run(Host, ArtboardConvertId, nil, 'Convert to Artboard');
end;

procedure RemoveWith(Host: TFPHost; Ungroup: Boolean);
var
  P: TMacroParams;
  K: Integer;
begin
  if Host.Doc = nil then Exit;
  K := ArtboardIndexFor(Host.Doc, Host.Doc.ActiveIndex);
  if K < 0 then
  begin
    Host.SetStatus('The active object is not on an artboard');
    Exit;
  end;
  P := TMacroParams.Create;
  try
    P.SetInt('index', K);
    P.SetBool('ungroup', Ungroup);
    Run(Host, ArtboardRemoveId, P, 'Remove Artboard');
  finally
    P.Free;
  end;
end;

procedure CmdRemove(Host: TFPHost);
begin
  RemoveWith(Host, False);
end;

procedure CmdRemoveUngroup(Host: TFPHost);
begin
  RemoveWith(Host, True);
end;

initialization
  RegisterCommand('Object', 'Artboard', 'New Artboard...', 0, fnDoc, CmdNew);
  RegisterCommand('Object', 'Artboard', 'Artboard Properties...', 0, fnDoc, CmdProps);
  RegisterCommand('Object', 'Artboard', 'Convert to Artboard', 0, fnDoc, CmdConvert);
  RegisterCommand('Object', 'Artboard', 'Remove Artboard', 0, fnDoc, CmdRemove);
  RegisterCommand('Object', 'Artboard', 'Remove Artboard and Ungroup', 0, fnDoc, CmdRemoveUngroup);
  RegisterCommand('Object', 'Artboard', 'Artboard Guides...', 0, fnDoc, CmdGuides); (* frame12 *)
  RegisterCommand('Object', 'Artboard', 'Artboard Presets...', 0, fnNone, CmdPresets); (* frame12 *)

end.
