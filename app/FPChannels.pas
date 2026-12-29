unit FPChannels;

(*
  FMXPaint - Channels panel and commands (UI for ImgChannels).

  The 'Channels' panel lists the saved masks of the active document with a
  thumbnail each. Buttons: Save Selection, Load (with the combine mode in
  the combo next to it), Duplicate, Delete, Rename, Invert, Export .pgm,
  Import .pgm and From Image (luminance or a colour channel). Double-click
  a row to load it.

  Commands:
    Mask > Save Selection as Channel...
    Mask > Load Channel...
    Mask > New Channel from Image...
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.Objects, FMX.Dialogs, FMX.Edit,
  ImgCore, ImgMask, ImgChannels, FPBridge, FPDialogs, FPPlugins;

type
  TChannelsPanel = class(TLayout)
  private
    FHost: TFPHost;
    FDoc: TImgDocument;
    FVersion: Cardinal;
    FList: TListBox;
    FOp: TComboBox;
    FInfo: TLabel;
    FBtns: array of TButton;
    function AddBtn(Parent: TFmxObject; const ACaption, AHint: string; W: Single;
      Handler: TNotifyEvent): TButton;
    function Channels: TChannelList;
    function Sel: Integer;
    procedure UpdateButtons;
    procedure ListChange(Sender: TObject);
    procedure ListDblClick(Sender: TObject);
    procedure DoSave(Sender: TObject);
    procedure DoLoad(Sender: TObject);
    procedure DoDuplicate(Sender: TObject);
    procedure DoDelete(Sender: TObject);
    procedure DoRename(Sender: TObject);
    procedure DoInvert(Sender: TObject);
    procedure DoExport(Sender: TObject);
    procedure DoImport(Sender: TObject);
    procedure DoFromImage(Sender: TObject);
  public
    constructor CreatePanel(AOwner: TComponent; AHost: TFPHost);
    (* rebuilds the rows when the document or the channels changed *)
    procedure Refresh(Force: Boolean = False);
  end;

(* grey picture of a mask fitting MaxW x MaxH (never upscaled) *)
function MaskPreviewRaster(M: TMask; MaxW, MaxH: Integer): TRaster;
function DlgLoadChannel(Doc: TImgDocument; var Index: Integer; var Op: TMaskOp): Boolean;
function DlgChannelFromImage(var Source: TColorChannel; var AName: string): Boolean;

implementation

const
  OpNames: array[0..3] of string = ('Replace', 'Add', 'Subtract', 'Intersect');

function MaskPreviewRaster(M: TMask; MaxW, MaxH: Integer): TRaster;
var
  W, H, X, Y: Integer;
  F: Single;
  V: Byte;
begin
  if (M.Width = 0) or (M.Height = 0) then Exit(TRaster.Create(1, 1, clBlackPx));
  F := Min(1.0, Min(MaxW / M.Width, MaxH / M.Height));
  W := Max(1, Round(M.Width * F));
  H := Max(1, Round(M.Height * F));
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      V := M[Min(M.Width - 1, Trunc((X + 0.5) / F)), Min(M.Height - 1, Trunc((Y + 0.5) / F))];
      Result[X, Y] := MakePixel(V, V, V);
    end;
end;

{ TChannelsPanel }

function TChannelsPanel.AddBtn(Parent: TFmxObject; const ACaption, AHint: string; W: Single;
  Handler: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Parent;
  Result.Width := W;
  Result.Height := 26;
  Result.Margins.Rect := RectF(2, 2, 2, 2);
  Result.Text := ACaption;
  Result.Hint := AHint;
  Result.ShowHint := True;
  Result.OnClick := Handler;
  SetLength(FBtns, Length(FBtns) + 1);
  FBtns[High(FBtns)] := Result;
end;

constructor TChannelsPanel.CreatePanel(AOwner: TComponent; AHost: TFPHost);
var
  Flow: TFlowLayout;
  I: Integer;
begin
  inherited Create(AOwner);
  FHost := AHost;
  Flow := TFlowLayout.Create(Self);
  Flow.Parent := Self;
  Flow.Align := TAlignLayout.Top;
  Flow.Height := 98;
  Flow.Padding.Rect := RectF(4, 4, 4, 0);
  AddBtn(Flow, 'Save Selection', 'Save the selection as a new channel', 104, DoSave);
  AddBtn(Flow, 'Load', 'Load the channel into the selection with the mode on the right', 50, DoLoad);
  FOp := TComboBox.Create(Self);
  FOp.Parent := Flow;
  FOp.Width := 92;
  FOp.Height := 26;
  FOp.Margins.Rect := RectF(2, 2, 2, 2);
  for I := 0 to High(OpNames) do FOp.Items.Add(OpNames[I]);
  FOp.ItemIndex := 0;
  AddBtn(Flow, 'Duplicate', 'Duplicate the channel', 72, DoDuplicate);
  AddBtn(Flow, 'Delete', 'Delete the channel', 56, DoDelete);
  AddBtn(Flow, 'Rename', 'Rename the channel', 62, DoRename);
  AddBtn(Flow, 'Invert', 'Invert the channel', 54, DoInvert);
  AddBtn(Flow, 'Export .pgm', 'Save the channel as a greyscale PGM file', 84, DoExport);
  AddBtn(Flow, 'Import .pgm', 'Add a channel from a greyscale PGM file', 84, DoImport);
  AddBtn(Flow, 'From Image', 'New channel from the luminance or a colour channel', 80, DoFromImage);

  FInfo := TLabel.Create(Self);
  FInfo.Parent := Self;
  FInfo.Align := TAlignLayout.Bottom;
  FInfo.Height := 22;
  FInfo.Margins.Left := 6;

  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.Align := TAlignLayout.Client;
  FList.Margins.Rect := RectF(4, 4, 4, 4);
  FList.ItemHeight := 60;
  FList.OnChange := ListChange;
  FList.OnDblClick := ListDblClick;
  Refresh(True);
end;

function TChannelsPanel.Channels: TChannelList;
begin
  Result := DocChannels(FHost.Doc, True);
end;

function TChannelsPanel.Sel: Integer;
var
  L: TChannelList;
begin
  Result := FList.ItemIndex;
  L := DocChannels(FHost.Doc, False);
  if (L = nil) or (Result >= L.Count) then Result := -1;
end;

procedure TChannelsPanel.Refresh(Force: Boolean);
var
  L: TChannelList;
  I, Keep: Integer;
  Item: TListBoxItem;
  Img: TImage;
  Lbl: TLabel;
  R: TRaster;
  C: TImgChannel;
begin
  if (not Force) and (FHost.Doc = FDoc) and (ChannelsVersion = FVersion) then
  begin
    UpdateButtons;
    Exit;
  end;
  Keep := FList.ItemIndex;
  if FHost.Doc <> FDoc then Keep := -1;
  FDoc := FHost.Doc;
  FVersion := ChannelsVersion;
  FList.BeginUpdate;
  try
    FList.Clear;
    L := DocChannels(FDoc, False);
    if L <> nil then
      for I := 0 to L.Count - 1 do
      begin
        C := L[I];
        Item := TListBoxItem.Create(FList);
        Item.Parent := FList;
        Item.Height := 60;
        Item.Text := '';
        Img := TImage.Create(Item);
        Img.Parent := Item;
        Img.SetBounds(4, 4, 70, 52);
        Img.WrapMode := TImageWrapMode.Fit;
        Img.HitTest := False;
        R := MaskPreviewRaster(C.Mask, 70, 52);
        try
          RasterToBitmap(R, Img.Bitmap);
        finally
          R.Free;
        end;
        Lbl := TLabel.Create(Item);
        Lbl.Parent := Item;
        Lbl.SetBounds(82, 8, 220, 20);
        Lbl.Text := C.Name;
        Lbl.HitTest := False;
        Lbl := TLabel.Create(Item);
        Lbl.Parent := Item;
        Lbl.SetBounds(82, 30, 220, 20);
        Lbl.Text := Format('%d x %d, %.0f%% selected',
          [C.Mask.Width, C.Mask.Height,
           100 * MaskCoverage(C.Mask) / Max(1, C.Mask.Width * C.Mask.Height)]);
        Lbl.HitTest := False;
        Lbl.Opacity := 0.7;
      end;
  finally
    FList.EndUpdate;
  end;
  if FList.Count > 0 then
    FList.ItemIndex := Max(0, Min(Keep, FList.Count - 1));
  UpdateButtons;
end;

procedure TChannelsPanel.UpdateButtons;
var
  HasDoc, HasSel: Boolean;
  I: Integer;
begin
  HasDoc := FHost.Doc <> nil;
  HasSel := HasDoc and (Sel >= 0);
  for I := 0 to High(FBtns) do
    if (FBtns[I].Text = 'Save Selection') or (FBtns[I].Text = 'Import .pgm')
      or (FBtns[I].Text = 'From Image') then
      FBtns[I].Enabled := HasDoc
    else
      FBtns[I].Enabled := HasSel;
  if not HasDoc then FInfo.Text := 'No image'
  else FInfo.Text := Format('%d channel(s)', [FList.Count]);
end;

procedure TChannelsPanel.ListChange(Sender: TObject);
begin
  UpdateButtons;
end;

procedure TChannelsPanel.ListDblClick(Sender: TObject);
begin
  DoLoad(Sender);
end;

procedure TChannelsPanel.DoSave(Sender: TObject);
var
  N: string;
begin
  if FHost.Doc = nil then Exit;
  N := Channels.UniqueName('Channel');
  if not DlgString('Save Selection as Channel', 'Channel name:', N) then Exit;
  SaveSelectionAsChannel(FHost.Doc, N);
  Refresh;
  FList.ItemIndex := FList.Count - 1;
  FHost.SetStatus('Saved channel "' + Channels[Channels.Count - 1].Name + '"');
end;

procedure TChannelsPanel.DoLoad(Sender: TObject);
var
  I: Integer;
begin
  I := Sel;
  if I < 0 then Exit;
  FHost.Undo.Push('Load Channel');
  LoadChannelToSelection(FHost.Doc, I, TMaskOp(Max(0, FOp.ItemIndex)));
  FHost.DocChanged;
  FHost.SetStatus('Loaded channel "' + Channels[I].Name + '" (' + OpNames[Max(0, FOp.ItemIndex)] + ')');
end;

procedure TChannelsPanel.DoDuplicate(Sender: TObject);
var
  I: Integer;
begin
  I := Sel;
  if I < 0 then Exit;
  DuplicateChannel(FHost.Doc, I);
  Refresh;
  FList.ItemIndex := I + 1;
end;

procedure TChannelsPanel.DoDelete(Sender: TObject);
var
  I: Integer;
begin
  I := Sel;
  if I < 0 then Exit;
  DeleteChannel(FHost.Doc, I);
  Refresh;
end;

procedure TChannelsPanel.DoRename(Sender: TObject);
var
  I: Integer;
  N: string;
begin
  I := Sel;
  if I < 0 then Exit;
  N := Channels[I].Name;
  if not DlgString('Rename Channel', 'Channel name:', N) then Exit;
  RenameChannel(FHost.Doc, I, N);
  Refresh;
end;

procedure TChannelsPanel.DoInvert(Sender: TObject);
var
  I: Integer;
begin
  I := Sel;
  if I < 0 then Exit;
  InvertChannel(FHost.Doc, I);
  Refresh;
end;

procedure TChannelsPanel.DoExport(Sender: TObject);
var
  I: Integer;
  D: TSaveDialog;
begin
  I := Sel;
  if I < 0 then Exit;
  D := TSaveDialog.Create(nil);
  try
    D.Filter := 'PGM greyscale (*.pgm)|*.pgm';
    D.DefaultExt := 'pgm';
    D.FileName := Channels[I].Name + '.pgm';
    if not D.Execute then Exit;
    ExportChannelPGM(FHost.Doc, I, D.FileName);
    FHost.SetStatus('Exported ' + D.FileName);
  finally
    D.Free;
  end;
end;

procedure TChannelsPanel.DoImport(Sender: TObject);
var
  D: TOpenDialog;
begin
  if FHost.Doc = nil then Exit;
  D := TOpenDialog.Create(nil);
  try
    D.Filter := 'PGM greyscale (*.pgm)|*.pgm|All files (*.*)|*.*';
    if not D.Execute then Exit;
    try
      ImportChannelPGM(FHost.Doc, D.FileName);
    except
      on E: Exception do
      begin
        ShowMessage('Could not import the channel: ' + E.Message);
        Exit;
      end;
    end;
    Refresh;
    FList.ItemIndex := FList.Count - 1;
  finally
    D.Free;
  end;
end;

procedure TChannelsPanel.DoFromImage(Sender: TObject);
var
  Src: TColorChannel;
  N: string;
begin
  if FHost.Doc = nil then Exit;
  Src := ccLuminance;
  N := '';
  if not DlgChannelFromImage(Src, N) then Exit;
  ChannelFromImage(FHost.Doc, Src, N);
  Refresh;
  FList.ItemIndex := FList.Count - 1;
end;

(* ---------- dialogs ---------- *)

type
  TLoadChanDlg = class(TFPDialog)
  private
    FDoc: TImgDocument;
    FChan, FOpBox: TComboBox;
    FPreview: TImage;
    procedure ChanChange(Sender: TObject);
  public
    constructor Create(ADoc: TImgDocument; AIndex: Integer; AOp: TMaskOp); reintroduce;
  end;

constructor TLoadChanDlg.Create(ADoc: TImgDocument; AIndex: Integer; AOp: TMaskOp);
var
  L: TChannelList;
  I: Integer;
begin
  inherited CreateDlg('Load Channel', 460, 230);
  FDoc := ADoc;
  AddLabel('Channel', 10, 14, 80);
  FChan := AddCombo(90, 12, 160, [], -1);
  L := DocChannels(ADoc, False);
  if L <> nil then
    for I := 0 to L.Count - 1 do FChan.Items.Add(L[I].Name);
  if FChan.Items.Count > 0 then FChan.ItemIndex := Max(0, Min(AIndex, FChan.Items.Count - 1));
  FChan.OnChange := ChanChange;
  AddLabel('Combine', 10, 48, 80);
  FOpBox := AddCombo(90, 46, 160, OpNames, Ord(AOp));
  FPreview := TImage.Create(Self);
  FPreview.Parent := Self;
  FPreview.SetBounds(270, 10, 180, 160);
  FPreview.WrapMode := TImageWrapMode.Fit;
  AddOkCancel('Load');
  ChanChange(nil);
end;

procedure TLoadChanDlg.ChanChange(Sender: TObject);
var
  L: TChannelList;
  R: TRaster;
begin
  L := DocChannels(FDoc, False);
  if (L = nil) or (FChan.ItemIndex < 0) or (FChan.ItemIndex >= L.Count) then Exit;
  R := MaskPreviewRaster(L[FChan.ItemIndex].Mask, 180, 160);
  try
    RasterToBitmap(R, FPreview.Bitmap);
  finally
    R.Free;
  end;
end;

function DlgLoadChannel(Doc: TImgDocument; var Index: Integer; var Op: TMaskOp): Boolean;
var
  D: TLoadChanDlg;
begin
  D := TLoadChanDlg.Create(Doc, Index, Op);
  try
    Result := D.Execute and (D.FChan.ItemIndex >= 0);
    if Result then
    begin
      Index := D.FChan.ItemIndex;
      Op := TMaskOp(Max(0, D.FOpBox.ItemIndex));
    end;
  finally
    D.Free;
  end;
end;

type
  TFromImageDlg = class(TFPDialog)
  public
    Src: TComboBox;
    NameEd: TEdit;
    constructor Create(ASource: TColorChannel; const AName: string); reintroduce;
  end;

constructor TFromImageDlg.Create(ASource: TColorChannel; const AName: string);
var
  C: TColorChannel;
begin
  inherited CreateDlg('New Channel from Image', 340, 140);
  AddLabel('Source', 10, 14, 80);
  Src := AddCombo(90, 12, 150, [], -1);
  for C := Low(TColorChannel) to High(TColorChannel) do Src.Items.Add(ColorChannelName(C));
  Src.ItemIndex := Ord(ASource);
  AddLabel('Name', 10, 48, 80);
  NameEd := AddEdit(90, 46, 230, AName);
  AddOkCancel;
end;

function DlgChannelFromImage(var Source: TColorChannel; var AName: string): Boolean;
var
  D: TFromImageDlg;
begin
  D := TFromImageDlg.Create(Source, AName);
  try
    Result := D.Execute;
    if Result then
    begin
      if D.Src.ItemIndex >= 0 then Source := TColorChannel(D.Src.ItemIndex);
      AName := Trim(D.NameEd.Text);
      if AName = '' then AName := ColorChannelName(Source);
    end;
  finally
    D.Free;
  end;
end;

(* ---------- commands ---------- *)

var
  GLoadIndex: Integer = 0;
  GLoadOp: TMaskOp = moReplace;

procedure CmdSaveChannel(Host: TFPHost);
var
  N: string;
  C: TImgChannel;
begin
  N := DocChannels(Host.Doc).UniqueName('Channel');
  if not DlgString('Save Selection as Channel', 'Channel name:', N) then Exit;
  C := SaveSelectionAsChannel(Host.Doc, N);
  Host.DocChanged;  (* refreshes the Channels panel *)
  Host.SetStatus('Saved channel "' + C.Name + '"');
end;

procedure CmdLoadChannel(Host: TFPHost);
var
  L: TChannelList;
begin
  L := DocChannels(Host.Doc, False);
  if (L = nil) or (L.Count = 0) then
  begin
    ShowMessage('This image has no saved channels. Use Mask > Save Selection as Channel first.');
    Exit;
  end;
  if not DlgLoadChannel(Host.Doc, GLoadIndex, GLoadOp) then Exit;
  Host.Undo.Push('Load Channel');
  LoadChannelToSelection(Host.Doc, GLoadIndex, GLoadOp);
  Host.DocChanged;
end;

procedure CmdChannelFromImage(Host: TFPHost);
var
  Src: TColorChannel;
  N: string;
begin
  Src := ccLuminance;
  N := '';
  if not DlgChannelFromImage(Src, N) then Exit;
  ChannelFromImage(Host.Doc, Src, N);
  Host.DocChanged;
end;

function MakeChannelsPanel(Host: TFPHost; Parent: TFmxObject): TControl;
var
  P: TChannelsPanel;
begin
  P := TChannelsPanel.CreatePanel(Parent, Host);
  P.Parent := Parent;
  P.Align := TAlignLayout.Client;
  Result := P;
end;

procedure ChannelsDocChanged(Host: TFPHost; Panel: TControl);
begin
  if Panel is TChannelsPanel then TChannelsPanel(Panel).Refresh;
end;

initialization
  RegisterCommand('Mask', '', 'Save Selection as Channel...', 0, fnDoc, CmdSaveChannel);
  RegisterCommand('Mask', '', 'Load Channel...', 0, fnDoc, CmdLoadChannel);
  RegisterCommand('Mask', '', 'New Channel from Image...', 0, fnDoc, CmdChannelFromImage);
  RegisterPanel('Channels', MakeChannelsPanel, ChannelsDocChanged);

end.
