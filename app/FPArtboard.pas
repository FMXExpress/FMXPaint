unit FPArtboard;

(*
  FMXPaint - Object > Artboard: New Artboard..., Artboard Properties...,
  Convert to Artboard, Remove Artboard, Remove Artboard and Ungroup.

  Every change is a macro command (ImgSmartUiCmd: object.artboard-new,
  -convert, -remove; ImgShapeMaskCmd: object.artboard-set) run through
  Host.RunCommand, so it is one undo step and is recorded in macros.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.SpinBox, FMX.EditBox, FMX.Edit, FMX.Objects,
  ImgCore, ImgFile, ImgMacro, ImgArtboard, ImgShapeMaskCmd, ImgSmartUiCmd, FPPlugins, FPDialogs;

(* the artboard of object I (I itself, or the top-level group holding it); -1 when none *)
function ArtboardIndexFor(Doc: TImgDocument; I: Integer): Integer;
procedure ShowNewArtboard(Host: TFPHost);
procedure ShowArtboardProps(Host: TFPHost);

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
  public
    constructor CreateFor(Doc: TImgDocument; Index: Integer);
  end;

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
begin
  inherited CreateDlg('Artboard Properties', 420, 250);
  A := ObjArtboard(Doc[Index]);
  BuildCommon(14, Doc[Index].Name, ArtRect(Doc[Index]), A.BgType, A.Color, A.Clip);
  AddOkCancel;
end;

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
begin
  if Host.Doc = nil then Exit;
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
    finally
      D.Free;
    end;
    Run(Host, ArtboardSetId, P, 'Artboard Properties');
  finally
    P.Free;
  end;
end;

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

end.
