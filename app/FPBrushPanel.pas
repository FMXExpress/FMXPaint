unit FPBrushPanel;

(*
  FMXPaint - Brushes panel.
  A scrolling list of brush presets (ImgBrushPresets). Each row shows a
  stroke preview in the current primary colour, the name and the tool.
  Clicking a row asks the owner (OnApply) to select the preset's tool and
  settings; the panel then remembers what the property bar ended up with
  and shows "(modified)" once the brush is changed by hand.
  The list is loaded from DefaultPresetFileName and saved after every
  change and when the panel is destroyed.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.Generics.Collections,
  FMX.Types, FMX.Controls, FMX.Graphics, FMX.StdCtrls, FMX.ListBox, FMX.Layouts,
  FMX.Objects, FMX.Menus, FMX.Dialogs, FMX.DialogService,
  ImgCore, ImgPaint, ImgBrushPresets, FPBridge, FPDialogs;

type
  TPresetApplyEvent = procedure(Sender: TObject; P: TBrushPreset) of object;
  (* the brush tool and settings in use now; False when no brush tool is active *)
  TCurrentBrushEvent = function(Sender: TObject; out Tool: TToolKind;
    out S: TBrushSettings): Boolean of object;
  TPanelMessageEvent = procedure(Sender: TObject; const Msg: string) of object;

  TBrushPanel = class(TLayout)
  private
    FPresets: TBrushPresetList;
    FList: TListBox;
    FInfo: TLabel;
    FBtnUpdate, FBtnRename, FBtnDelete: TSpeedButton;
    FMenu: TPopupMenu;
    FMiUpdate, FMiRename, FMiDelete: TMenuItem;
    FPreviews: TObjectDictionary<TBrushPreset, TBitmap>;
    FRowNames, FRowInfos: array of TLabel;
    FRowImgs: array of TImage;
    FColor: TPixel;
    FSelected: TBrushPreset;
    FBaseTool: TToolKind;
    FBase: TBrushSettings;     (* what the brush was right after the preset was applied *)
    FHasBase: Boolean;
    FModified: Boolean;
    FFileName: string;
    (* list scrolling is applied on the next CheckModified tick, once the
       rebuilt rows have been laid out *)
    FViewport: TPointF;
    FRestoreView, FScrollToSel: Boolean;
    FRestoreTries: Integer;
    FOnApply: TPresetApplyEvent;
    FOnCurrentBrush: TCurrentBrushEvent;
    FOnMessage: TPanelMessageEvent;
    function MakeButton(Bar: TControl; const ACaption, AHint: string; X, W: Single;
      Handler: TNotifyEvent): TSpeedButton;
    function MakeMenuItem(const ACaption: string; Handler: TNotifyEvent): TMenuItem;
    procedure Rebuild;
    function Preview(P: TBrushPreset): TBitmap;
    function SelectedIndex: Integer;
    function IndexOfPreset(P: TBrushPreset): Integer;
    procedure UpdateRowName(I: Integer);
    procedure UpdateButtons;
    procedure UpdateInfo;
    procedure TakeBaseline;
    procedure Say(const S: string);
    function CurrentBrush(out K: TToolKind; out S: TBrushSettings): Boolean;
    procedure ItemClick(const Sender: TCustomListBox; const Item: TListBoxItem);
    procedure ItemMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
    procedure ListChange(Sender: TObject);
    (* the highlighted row: what Update / Rename / Delete act on. It is the
       applied preset, or a row picked with the right button (not applied) *)
    function Target: TBrushPreset;
    procedure CmdNew(Sender: TObject);
    procedure CmdUpdate(Sender: TObject);
    procedure CmdRename(Sender: TObject);
    procedure CmdDelete(Sender: TObject);
    procedure CmdReset(Sender: TObject);
  public
    (* path data of a small icon per tool, filled in by the owner *)
    ToolGlyph: array[TToolKind] of string;
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure LoadPresets;
    procedure SavePresets;
    (* the primary colour; previews are re-rendered when it changes *)
    procedure SetColor(const C: TPixel);
    (* compares the current brush with the applied preset ("(modified)") *)
    procedure CheckModified;
    (* creates the rows; later calls do nothing (start20: the owner calls it
       when the panel is first shown) *)
    procedure Build;
    property Presets: TBrushPresetList read FPresets;
    property Selected: TBrushPreset read FSelected;
    property OnApply: TPresetApplyEvent read FOnApply write FOnApply;
    property OnCurrentBrush: TCurrentBrushEvent read FOnCurrentBrush write FOnCurrentBrush;
    property OnMessage: TPanelMessageEvent read FOnMessage write FOnMessage;
  end;

function SameBrushSettings(const A, B: TBrushSettings): Boolean;

implementation

const
  PrevW = 92;
  PrevH = 34;
  RowH = 44;

function SameBrushSettings(const A, B: TBrushSettings): Boolean;
begin
  Result := (Abs(A.Size - B.Size) < 0.01) and (Abs(A.Hardness - B.Hardness) < 0.001) and
    (A.Opacity = B.Opacity) and (A.Flow = B.Flow) and
    (Abs(A.Spacing - B.Spacing) < 0.001) and (A.Shape = B.Shape);
end;

{ TBrushPanel }

constructor TBrushPanel.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FPresets := TBrushPresetList.Create;
  FPreviews := TObjectDictionary<TBrushPreset, TBitmap>.Create([doOwnsValues]);
  FColor := clBlackPx;
  FFileName := DefaultPresetFileName;
end;

destructor TBrushPanel.Destroy;
begin
  SavePresets;
  FPreviews.Free;
  FPresets.Free;
  inherited;
end;

function TBrushPanel.MakeButton(Bar: TControl; const ACaption, AHint: string; X, W: Single;
  Handler: TNotifyEvent): TSpeedButton;
begin
  Result := TSpeedButton.Create(Self);
  Result.Parent := Bar;
  Result.SetBounds(X, 2, W, 24);
  Result.Text := ACaption;
  Result.Hint := AHint;
  Result.ShowHint := True;
  Result.StyledSettings := Result.StyledSettings - [TStyledSetting.Size];
  Result.TextSettings.Font.Size := 11;
  Result.OnClick := Handler;
end;

function TBrushPanel.MakeMenuItem(const ACaption: string; Handler: TNotifyEvent): TMenuItem;
begin
  Result := TMenuItem.Create(Self);
  Result.Text := ACaption;
  Result.OnClick := Handler;
  Result.Parent := FMenu;
end;

procedure TBrushPanel.Build;
var
  Bar: TLayout;
begin
  if FList <> nil then Exit; (* start20: built once, when the tab is first shown *)
  FInfo := TLabel.Create(Self);
  FInfo.Parent := Self;
  FInfo.Align := TAlignLayout.Top;
  FInfo.Height := 20;
  FInfo.Margins.Rect := RectF(6, 2, 4, 0);
  FInfo.StyledSettings := FInfo.StyledSettings - [TStyledSetting.Size, TStyledSetting.FontColor];
  FInfo.TextSettings.Font.Size := 11;
  FInfo.TextSettings.FontColor := $FF505860;
  Bar := TLayout.Create(Self);
  Bar.Parent := Self;
  Bar.Align := TAlignLayout.Bottom;
  Bar.Height := 28;
  MakeButton(Bar, 'New', 'New preset from the current brush settings', 4, 44, CmdNew);
  FBtnUpdate := MakeButton(Bar, 'Update', 'Store the current settings in the selected preset (user presets only)', 50, 52, CmdUpdate);
  FBtnRename := MakeButton(Bar, 'Rename', 'Rename the selected preset (user presets only)', 104, 54, CmdRename);
  FBtnDelete := MakeButton(Bar, 'Delete', 'Delete the selected preset (user presets only)', 160, 48, CmdDelete);
  MakeButton(Bar, 'Reset', 'Restore the built-in presets and remove your own', 210, 42, CmdReset);
  FMenu := TPopupMenu.Create(Self);
  FMenu.Parent := Self;
  MakeMenuItem('New from Current Settings...', CmdNew);
  FMiUpdate := MakeMenuItem('Update Selected', CmdUpdate);
  FMiRename := MakeMenuItem('Rename...', CmdRename);
  FMiDelete := MakeMenuItem('Delete', CmdDelete);
  MakeMenuItem('-', nil);
  MakeMenuItem('Reset to Defaults...', CmdReset);
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.Align := TAlignLayout.Client;
  FList.Margins.Rect := RectF(4, 0, 4, 2);
  FList.ItemHeight := RowH;
  FList.OnItemClick := ItemClick;
  FList.OnChange := ListChange;
  FList.OnMouseDown := ItemMouseDown;
  FList.PopupMenu := FMenu;
  Rebuild;
end;

procedure TBrushPanel.Say(const S: string);
begin
  if Assigned(FOnMessage) then FOnMessage(Self, S);
end;

function TBrushPanel.CurrentBrush(out K: TToolKind; out S: TBrushSettings): Boolean;
begin
  K := tkPaint;
  S := DefaultBrushSettings;
  Result := Assigned(FOnCurrentBrush) and FOnCurrentBrush(Self, K, S);
end;

procedure TBrushPanel.LoadPresets;
begin
  try
    if FileExists(FFileName) then FPresets.LoadFromFile(FFileName);
  except
    (* a broken file leaves the built-ins *)
  end;
  FSelected := nil;
  FHasBase := False;
  FPreviews.Clear;
  if FList <> nil then Rebuild;
end;

procedure TBrushPanel.SavePresets;
begin
  try
    ForceDirectories(ExtractFilePath(FFileName));
    FPresets.SaveToFile(FFileName);
  except
    (* not fatal: a read-only profile just loses the presets *)
  end;
end;

function TBrushPanel.Preview(P: TBrushPreset): TBitmap;
var
  R: TRaster;
begin
  if FPreviews.TryGetValue(P, Result) then Exit;
  Result := TBitmap.Create;
  R := RenderPresetPreview(P, PrevW, PrevH, FColor, clTransparentPx);
  try
    RasterToBitmap(R, Result);
  finally
    R.Free;
  end;
  FPreviews.Add(P, Result);
end;

procedure TBrushPanel.SetColor(const C: TPixel);
var
  I: Integer;
begin
  if (C.R = FColor.R) and (C.G = FColor.G) and (C.B = FColor.B) then Exit;
  FColor := MakePixel(C.R, C.G, C.B, 255);
  FPreviews.Clear;
  for I := 0 to High(FRowImgs) do
    if FPresets.Item(I) <> nil then
      FRowImgs[I].Bitmap.Assign(Preview(FPresets.Item(I)));
end;

function TBrushPanel.IndexOfPreset(P: TBrushPreset): Integer;
var
  I: Integer;
begin
  if P <> nil then
    for I := 0 to FPresets.Count - 1 do
      if FPresets.Item(I) = P then Exit(I);
  Result := -1;
end;

function TBrushPanel.SelectedIndex: Integer;
begin
  Result := IndexOfPreset(FSelected);
end;

procedure TBrushPanel.Rebuild;
var
  I: Integer;
  P: TBrushPreset;
  Item: TListBoxItem;
  Img: TImage;
  Ic: TPath;
  L: TLabel;
  Gone: TList<TBrushPreset>;
  K: TBrushPreset;
begin
  (* drop previews of presets that no longer exist *)
  Gone := TList<TBrushPreset>.Create;
  try
    for K in FPreviews.Keys do
      if IndexOfPreset(K) < 0 then Gone.Add(K);
    for K in Gone do FPreviews.Remove(K);
  finally
    Gone.Free;
  end;
  if SelectedIndex < 0 then
  begin
    FSelected := nil;
    FHasBase := False;
  end;
  FViewport := FList.ViewportPosition;
  FRestoreView := True;
  FRestoreTries := 0;
  FList.BeginUpdate;
  try
    FList.Clear;
    SetLength(FRowNames, FPresets.Count);
    SetLength(FRowImgs, FPresets.Count);
    SetLength(FRowInfos, FPresets.Count);
    for I := 0 to FPresets.Count - 1 do
    begin
      P := FPresets.Item(I);
      Item := TListBoxItem.Create(FList);
      Item.Height := RowH;
      Item.Text := '';
      Item.Tag := I;
      Item.TagObject := P;
      Item.Hint := P.Name;
      Item.PopupMenu := FMenu;
      Item.OnMouseDown := ItemMouseDown;
      FList.AddObject(Item);
      Img := TImage.Create(Item);
      Img.Parent := Item;
      Img.HitTest := False;
      Img.SetBounds(4, (RowH - PrevH) / 2, PrevW, PrevH);
      Img.WrapMode := TImageWrapMode.Original;
      Img.Bitmap.Assign(Preview(P));
      FRowImgs[I] := Img;
      Ic := TPath.Create(Item);
      Ic.Parent := Item;
      Ic.HitTest := False;
      Ic.SetBounds(PrevW + 10, 24, 13, 13);
      Ic.WrapMode := TPathWrapMode.Fit;
      Ic.Data.Data := ToolGlyph[P.Tool];
      Ic.Stroke.Color := $FF37474F;
      Ic.Stroke.Thickness := 1.2;
      Ic.Fill.Kind := TBrushKind.None;
      L := TLabel.Create(Item);
      L.Parent := Item;
      L.HitTest := False;
      L.SetBounds(PrevW + 10, 4, 136, 18);
      L.WordWrap := False;
      L.Trimming := TTextTrimming.Character;
      FRowNames[I] := L;
      L := TLabel.Create(Item);
      L.Parent := Item;
      L.HitTest := False;
      L.SetBounds(PrevW + 27, 22, 126, 18);
      FRowInfos[I] := L;
      L.WordWrap := False;
      L.Trimming := TTextTrimming.Character;
      L.StyledSettings := L.StyledSettings - [TStyledSetting.Size, TStyledSetting.FontColor];
      L.TextSettings.Font.Size := 10;
      L.TextSettings.FontColor := $FF60656C;
      L.Text := Format('%s, %d px', [ToolKindName(P.Tool), Round(P.Settings.Size)]);
      if not P.BuiltIn then L.Text := L.Text + ', user';
      L.TagString := L.Text;
      UpdateRowName(I);
    end;
    FList.ItemIndex := SelectedIndex;
  finally
    FList.EndUpdate;
  end;
  UpdateButtons;
  UpdateInfo;
end;

procedure TBrushPanel.UpdateRowName(I: Integer);
var
  P: TBrushPreset;
  L: TLabel;
  S: string;
begin
  if (I < 0) or (I > High(FRowNames)) then Exit;
  P := FPresets.Item(I);
  L := FRowNames[I];
  if (P = nil) or (L = nil) then Exit;
  S := P.Name;
  if FRowInfos[I] <> nil then
  begin
    if (P = FSelected) and FModified then FRowInfos[I].Text := FRowInfos[I].TagString + ' (modified)'
    else FRowInfos[I].Text := FRowInfos[I].TagString;
  end;
  L.StyledSettings := L.StyledSettings - [TStyledSetting.Style, TStyledSetting.FontColor];
  if P = FSelected then
  begin
    L.TextSettings.Font.Style := [TFontStyle.fsBold];
    L.TextSettings.FontColor := $FF1E5AA8;
  end
  else
  begin
    L.TextSettings.Font.Style := [];
    L.TextSettings.FontColor := $FF202020;
  end;
  if L.Text <> S then L.Text := S;
end;

procedure TBrushPanel.UpdateButtons;
var
  User: Boolean;
begin
  if FBtnUpdate = nil then Exit;
  User := (Target <> nil) and not Target.BuiltIn;
  FBtnUpdate.Enabled := User;
  FBtnRename.Enabled := User;
  FBtnDelete.Enabled := User;
  FMiUpdate.Enabled := User;
  FMiRename.Enabled := User;
  FMiDelete.Enabled := User;
end;

procedure TBrushPanel.UpdateInfo;
var
  S: string;
begin
  if FInfo = nil then Exit;
  if FSelected = nil then S := Format('%d presets - click one to use it', [FPresets.Count])
  else
  begin
    S := 'Preset: ' + FSelected.Name;
    if FModified then S := S + ' (modified)';
  end;
  if FInfo.Text <> S then FInfo.Text := S;
end;

procedure TBrushPanel.TakeBaseline;
begin
  FHasBase := CurrentBrush(FBaseTool, FBase);
  FModified := False;
end;

procedure TBrushPanel.CheckModified;
var
  K: TToolKind;
  S: TBrushSettings;
  M: Boolean;
begin
  if FRestoreView or FScrollToSel then
  begin
    if FScrollToSel and (FList.Selected <> nil) then
    begin
      FList.ScrollToItem(FList.Selected);
      Inc(FRestoreTries);
      (* as below: retry until the laid-out row is really in view *)
      if ((FList.Selected.AbsoluteRect.Top >= FList.AbsoluteRect.Top - 1) and
        (FList.Selected.AbsoluteRect.Bottom <= FList.AbsoluteRect.Bottom + 1)) or
        (FRestoreTries > 8) then
      begin
        FRestoreView := False;
        FScrollToSel := False;
      end;
    end
    else
    begin
      (* the rebuilt list may not be laid out yet (e.g. right after a
         context-menu command), which clamps the position: retry a few ticks *)
      FList.ViewportPosition := FViewport;
      Inc(FRestoreTries);
      if (Abs(FList.ViewportPosition.Y - FViewport.Y) < 1) or (FRestoreTries > 8) then
      begin
        FRestoreView := False;
        FScrollToSel := False;
      end;
    end;
  end;
  if (FSelected = nil) or not FHasBase then Exit;
  (* while a non-brush tool (mask, picker ...) is in use the state stays *)
  if not CurrentBrush(K, S) then Exit;
  M := (K <> FBaseTool) or not SameBrushSettings(S, FBase);
  if M = FModified then Exit;
  FModified := M;
  UpdateRowName(SelectedIndex);
  UpdateInfo;
end;

function TBrushPanel.Target: TBrushPreset;
begin
  Result := nil;
  if (FList <> nil) and (FList.Selected <> nil) and (FList.Selected.TagObject is TBrushPreset) then
    Result := TBrushPreset(FList.Selected.TagObject);
  if IndexOfPreset(Result) < 0 then Result := nil;
end;

procedure TBrushPanel.ListChange(Sender: TObject);
begin
  UpdateButtons;
end;

procedure TBrushPanel.ItemMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  Item: TListBoxItem;
  P: TPointF;
begin
  (* the right button picks the row for the context menu without applying
     it, so "Update" can still store the brush in use now. The press lands
     on the list (rows are not hit-tested on every platform) or on a row. *)
  if Button <> TMouseButton.mbRight then Exit;
  if not (Sender is TControl) then Exit;
  P := FList.AbsoluteToLocal(TControl(Sender).LocalToAbsolute(PointF(X, Y)));
  Item := FList.ItemByPoint(P.X, P.Y);
  if Item = nil then Exit;
  if FList.ItemIndex <> Item.Index then FList.ItemIndex := Item.Index;
  UpdateButtons;
end;

procedure TBrushPanel.ItemClick(const Sender: TCustomListBox; const Item: TListBoxItem);
var
  P, Old: TBrushPreset;
begin
  if (Item = nil) or not (Item.TagObject is TBrushPreset) then Exit;
  P := TBrushPreset(Item.TagObject);
  Old := FSelected;
  FSelected := P;
  if Assigned(FOnApply) then FOnApply(Self, P);
  TakeBaseline;
  if Old <> nil then
    UpdateRowName(IndexOfPreset(Old));
  UpdateRowName(Item.Tag);
  if FList.ItemIndex <> Item.Index then FList.ItemIndex := Item.Index;
  UpdateButtons;
  UpdateInfo;
  Say('Brush preset: ' + P.Name);
end;

procedure TBrushPanel.CmdNew(Sender: TObject);
var
  K: TToolKind;
  S: TBrushSettings;
  N: string;
begin
  if not CurrentBrush(K, S) then
  begin
    Say('Select a brush tool first, then save its settings as a preset');
    Exit;
  end;
  N := ToolKindName(K) + ' ' + IntToStr(Round(S.Size));
  if not DlgString('New Brush Preset', 'Name', N) then Exit;
  FSelected := FPresets.Add(N, K, S);
  TakeBaseline;
  SavePresets;
  Rebuild;
  FScrollToSel := True;
  Say('Saved brush preset ' + FSelected.Name);
end;

procedure TBrushPanel.CmdUpdate(Sender: TObject);
var
  K: TToolKind;
  S: TBrushSettings;
  P: TBrushPreset;
begin
  P := Target;
  if (P = nil) or P.BuiltIn then Exit;
  if not CurrentBrush(K, S) then
  begin
    Say('Select a brush tool first');
    Exit;
  end;
  FPresets.Update(IndexOfPreset(P), K, S);
  FPreviews.Remove(P);
  (* the preset now holds the brush in use: it is the applied one *)
  FSelected := P;
  TakeBaseline;
  SavePresets;
  Rebuild;
  FScrollToSel := True;
  Say('Updated brush preset ' + FSelected.Name);
end;

procedure TBrushPanel.CmdRename(Sender: TObject);
var
  N: string;
  P: TBrushPreset;
begin
  P := Target;
  if (P = nil) or P.BuiltIn then Exit;
  N := P.Name;
  if not DlgString('Rename Brush Preset', 'Name', N) then Exit;
  FPresets.Rename(IndexOfPreset(P), N);
  SavePresets;
  Rebuild;
  FList.ItemIndex := IndexOfPreset(P);
  FScrollToSel := True;
  UpdateButtons;
  Say('Renamed brush preset to ' + P.Name);
end;

procedure TBrushPanel.CmdDelete(Sender: TObject);
var
  I: Integer;
  R: TModalResult;
  P: TBrushPreset;
  N: string;
begin
  P := Target;
  if (P = nil) or P.BuiltIn then Exit;
  N := P.Name;
  R := mrNo;
  TDialogService.MessageDialog('Delete the brush preset "' + N + '"?',
    TMsgDlgType.mtConfirmation, [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo], TMsgDlgBtn.mbNo, 0,
    procedure(const AResult: TModalResult)
    begin
      R := AResult;
    end);
  if R <> mrYes then Exit;
  I := IndexOfPreset(P);
  if I < 0 then Exit;
  FPreviews.Remove(P);
  if P = FSelected then
  begin
    FSelected := nil;
    FHasBase := False;
    FModified := False;
  end;
  FPresets.Delete(I);
  SavePresets;
  Rebuild;
  Say('Deleted brush preset ' + N);
end;

procedure TBrushPanel.CmdReset(Sender: TObject);
var
  R: TModalResult;
begin
  R := mrNo;
  TDialogService.MessageDialog('Restore the built-in brush presets? Your own presets will be removed.',
    TMsgDlgType.mtConfirmation, [TMsgDlgBtn.mbYes, TMsgDlgBtn.mbNo], TMsgDlgBtn.mbNo, 0,
    procedure(const AResult: TModalResult)
    begin
      R := AResult;
    end);
  if R <> mrYes then Exit;
  FSelected := nil;
  FHasBase := False;
  FModified := False;
  FPreviews.Clear;
  FPresets.ResetToDefaults;
  SavePresets;
  Rebuild;
  Say('Brush presets reset to the defaults');
end;

end.
