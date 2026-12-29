unit FPHarness;

(*
  FMXPaint - stand-alone test host for feature modules.

  A feature agent builds a tiny program:

    program HarnessCurves;
    uses System.StartUpCopy, FMX.Forms, FPHarness, FPCurves;
    begin
      RunHarness('Curves harness');
    end.

  The window shows the active document (fit to the view), a main menu built
  from every RegisterCommand, a tab per RegisterPanel on the right, and an
  undo/redo pair. It starts with a generated test picture (gradient, shapes,
  text-like stripes, a transparent second object) so effects have content.

  Environment variables for automated runs (Wine + xdotool):
    FPH_OPEN=<file>          open this image instead of the test picture
    FPH_AUTORUN=<Caption>    after 1.5 s run the command with that caption
    FPH_PANEL=<Caption>      select that panel tab at startup
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  {$IFDEF MSWINDOWS}Winapi.Windows,{$ENDIF}
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Objects, FMX.Menus,
  FMX.StdCtrls, FMX.TabControl, FMX.Layouts, FMX.Dialogs,
  ImgCore, ImgUndo, ImgFile, FPPlugins, FPBridge;

procedure RunHarness(const Title: string);
function MakeTestDocument(W, H: Integer): TImgDocument;

implementation

type
  THarnessForm = class;

  THarnessHost = class(TFPHost)
  public
    Form: THarnessForm;
    function Doc: TImgDocument; override;
    function Undo: TUndoStack; override;
    function MainForm: TCommonCustomForm; override;
    function PrimaryColor: TPixel; override;
    function SecondaryColor: TPixel; override;
    procedure SetPrimaryColor(const C: TPixel); override;
    procedure DocChanged; override;
    procedure OpenDocument(ADoc: TImgDocument; const Title: string); override;
    procedure OpenFile(const FileName: string); override;
    procedure SetStatus(const Text: string); override;
    function SettingsDir: string; override;
  end;

  TCmdItem = class(TMenuItem)
  public
    CmdIndex: Integer;
  end;

  THarnessForm = class(TForm)
  private
    FHost: THarnessHost;
    FDoc: TImgDocument;
    FUndo: TUndoStack;
    FPrimary, FSecondary: TPixel;
    FImage: TImage;
    FStatus: TLabel;
    FTabs: TTabControl;
    FPanels: array of TControl;
    FMenu: TMainMenu;
    FAutoTimer: TTimer;
    procedure BuildMenu;
    procedure BuildPanels;
    procedure CmdClick(Sender: TObject);
    procedure UndoClick(Sender: TObject);
    procedure RedoClick(Sender: TObject);
    procedure OpenClick(Sender: TObject);
    procedure SaveClick(Sender: TObject);
    procedure MenuPopup(Sender: TObject);
    procedure AutoTick(Sender: TObject);
    procedure DocChangeEvent(Sender: TObject);
    function FindMenu(Parent: TFmxObject; const Caption: string): TMenuItem;
    procedure UpdateStates(Item: TFmxObject);
  public
    constructor CreateHarness(const Title: string);
    destructor Destroy; override;
    procedure SetDoc(ADoc: TImgDocument);
    procedure RefreshView;
    procedure RunCommand(Index: Integer);
  end;

function MakeTestDocument(W, H: Integer): TImgDocument;
var
  X, Y, CX, CY: Integer;
  P: PPixel;
  Obj: TImgObject;
  D: Single;
begin
  Result := TImgDocument.Create(W, H, clWhitePx);
  for Y := 0 to H - 1 do
  begin
    P := Result[0].Raster.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      P^ := MakePixel(Round(255 * X / Max(1, W - 1)), Round(255 * Y / Max(1, H - 1)),
        Round(128 + 127 * Sin(X / 23 + Y / 37)));
      (* dark stripes give edges for sharpen/edge effects *)
      if ((X div 40) mod 2 = 0) and (Y > H * 3 div 4) then
        P^ := MakePixel(P^.R div 3, P^.G div 3, P^.B div 3);
      Inc(P);
    end;
  end;
  Result[0].Name := 'Background';
  (* a second, smaller object with transparency *)
  Obj := TImgObject.Create('Disc', W div 3, W div 3);
  CX := Obj.Raster.Width div 2;
  CY := Obj.Raster.Height div 2;
  for Y := 0 to Obj.Raster.Height - 1 do
    for X := 0 to Obj.Raster.Width - 1 do
    begin
      D := Sqrt(Sqr(X - CX) + Sqr(Y - CY)) / CX;
      if D < 1 then
        Obj.Raster[X, Y] := MakePixel(250, 200, 40, Round(255 * Min(1, (1 - D) * 8)));
    end;
  Obj.Left := W div 2;
  Obj.Top := H div 6;
  Result.ActiveIndex := 0;
  Result.AddObject(Obj);
  Result.Modified := False;
end;

{ THarnessHost }

function THarnessHost.Doc: TImgDocument;
begin
  Result := Form.FDoc;
end;

function THarnessHost.Undo: TUndoStack;
begin
  if Form.FDoc = nil then Result := nil else Result := Form.FUndo;
end;

function THarnessHost.MainForm: TCommonCustomForm;
begin
  Result := Form;
end;

function THarnessHost.PrimaryColor: TPixel;
begin
  Result := Form.FPrimary;
end;

function THarnessHost.SecondaryColor: TPixel;
begin
  Result := Form.FSecondary;
end;

procedure THarnessHost.SetPrimaryColor(const C: TPixel);
begin
  Form.FPrimary := C;
end;

procedure THarnessHost.DocChanged;
begin
  Form.RefreshView;
end;

procedure THarnessHost.OpenDocument(ADoc: TImgDocument; const Title: string);
begin
  Form.SetDoc(ADoc);
  Form.Caption := 'Harness - ' + Title;
end;

procedure THarnessHost.OpenFile(const FileName: string);
var
  D: TImgDocument;
begin
  D := LoadDocument(FileName);
  if D <> nil then OpenDocument(D, ExtractFileName(FileName));
end;

procedure THarnessHost.SetStatus(const Text: string);
begin
  Form.FStatus.Text := Text;
end;

function THarnessHost.SettingsDir: string;
var
  Base: string;
begin
  Base := GetEnvironmentVariable('APPDATA');
  if Base = '' then Base := GetEnvironmentVariable('HOME');
  if Base = '' then Base := GetCurrentDir;
  Result := IncludeTrailingPathDelimiter(Base) + 'FMXPaint';
  ForceDirectories(Result);
end;

{ THarnessForm }

constructor THarnessForm.CreateHarness(const Title: string);
var
  Right: TLayout;
  Bottom: TLayout;
  FN: string;
  D: TImgDocument;
begin
  inherited CreateNew(nil);
  Caption := Title;
  Width := 1280;
  Height := 820;
  Position := TFormPosition.ScreenCenter;
  FPrimary := MakePixel(200, 30, 60);
  FSecondary := clWhitePx;
  FHost := THarnessHost.Create;
  FHost.Form := Self;

  Bottom := TLayout.Create(Self);
  Bottom.Parent := Self;
  Bottom.Align := TAlignLayout.Bottom;
  Bottom.Height := 24;
  FStatus := TLabel.Create(Self);
  FStatus.Parent := Bottom;
  FStatus.Align := TAlignLayout.Client;
  FStatus.Margins.Left := 8;

  Right := TLayout.Create(Self);
  Right.Parent := Self;
  Right.Align := TAlignLayout.Right;
  Right.Width := 340;
  FTabs := TTabControl.Create(Self);
  FTabs.Parent := Right;
  FTabs.Align := TAlignLayout.Client;

  FImage := TImage.Create(Self);
  FImage.Parent := Self;
  FImage.Align := TAlignLayout.Client;
  FImage.WrapMode := TImageWrapMode.Fit;
  FImage.Margins.Rect := RectF(6, 6, 6, 6);

  FUndo := TUndoStack.Create(nil);
  FN := GetEnvironmentVariable('FPH_OPEN');
  D := nil;
  if (FN <> '') and FileExists(FN) then
    try
      D := LoadDocument(FN);
    except
      D := nil;
    end;
  if D = nil then D := MakeTestDocument(800, 600);
  SetDoc(D);

  BuildMenu;
  BuildPanels;

  FAutoTimer := TTimer.Create(Self);
  FAutoTimer.Interval := 1500;
  FAutoTimer.OnTimer := AutoTick;
  FAutoTimer.Enabled := GetEnvironmentVariable('FPH_AUTORUN') <> '';
end;

destructor THarnessForm.Destroy;
begin
  FUndo.Free;
  FDoc.Free;
  FHost.Free;
  inherited;
end;

procedure THarnessForm.DocChangeEvent(Sender: TObject);
begin
  RefreshView;
end;

procedure THarnessForm.SetDoc(ADoc: TImgDocument);
begin
  if ADoc = FDoc then Exit;
  FUndo.SetDocument(ADoc);
  FDoc.Free;
  FDoc := ADoc;
  if FDoc <> nil then FDoc.OnChange := DocChangeEvent;
  RefreshView;
end;

procedure THarnessForm.RefreshView;
var
  R: TRaster;
  I: Integer;
  P: TFPPanel;
begin
  if FDoc = nil then
  begin
    FImage.Bitmap.SetSize(1, 1);
    FStatus.Text := 'No document';
  end
  else
  begin
    R := TRaster.Create(0, 0);
    try
      FDoc.Composite(R, True);
      RasterToBitmap(R, FImage.Bitmap);
    finally
      R.Free;
    end;
    FStatus.Text := Format('%d x %d px, %d objects, undo: %d steps',
      [FDoc.Width, FDoc.Height, FDoc.Count, FUndo.Count]);
  end;
  for I := 0 to High(FPanels) do
  begin
    P := GetPanel(I);
    if Assigned(P.OnDocChanged) and (FPanels[I] <> nil) then
      P.OnDocChanged(FHost, FPanels[I]);
  end;
end;

function THarnessForm.FindMenu(Parent: TFmxObject; const Caption: string): TMenuItem;
var
  I: Integer;
  Items: Integer;
  Child: TFmxObject;
begin
  Result := nil;
  if Parent is TMainMenu then Items := TMainMenu(Parent).ItemsCount
  else Items := TMenuItem(Parent).ItemsCount;
  for I := 0 to Items - 1 do
  begin
    if Parent is TMainMenu then Child := TMainMenu(Parent).Items[I]
    else Child := TMenuItem(Parent).Items[I];
    if (Child is TMenuItem) and SameText(TMenuItem(Child).Text, Caption) then
      Exit(TMenuItem(Child));
  end;
  Result := TMenuItem.Create(Self);
  Result.Text := Caption;
  Result.Parent := Parent;
end;

procedure THarnessForm.BuildMenu;
var
  I: Integer;
  C: TFPCommand;
  Top, Sub: TMenuItem;
  Item: TCmdItem;
  Fixed: TMenuItem;
begin
  FMenu := TMainMenu.Create(Self);
  FMenu.Parent := Self;
  Top := FindMenu(FMenu, 'File');
  Fixed := TMenuItem.Create(Self);
  Fixed.Text := 'Open...';
  Fixed.ShortCut := scCtrl or Ord('O');
  Fixed.OnClick := OpenClick;
  Fixed.Parent := Top;
  Fixed := TMenuItem.Create(Self);
  Fixed.Text := 'Save As...';
  Fixed.ShortCut := scCtrl or Ord('S');
  Fixed.OnClick := SaveClick;
  Fixed.Parent := Top;
  Top := FindMenu(FMenu, 'Edit');
  Fixed := TMenuItem.Create(Self);
  Fixed.Text := 'Undo';
  Fixed.ShortCut := scCtrl or Ord('Z');
  Fixed.OnClick := UndoClick;
  Fixed.Parent := Top;
  Fixed := TMenuItem.Create(Self);
  Fixed.Text := 'Redo';
  Fixed.ShortCut := scCtrl or Ord('Y');
  Fixed.OnClick := RedoClick;
  Fixed.Parent := Top;
  for I := 0 to CommandCount - 1 do
  begin
    C := GetCommand(I);
    Top := FindMenu(FMenu, C.Menu);
    if C.SubMenu <> '' then Sub := FindMenu(Top, C.SubMenu) else Sub := Top;
    Item := TCmdItem.Create(Self);
    Item.Text := C.Caption;
    Item.ShortCut := C.ShortCut;
    Item.CmdIndex := I;
    Item.OnClick := CmdClick;
    Item.Parent := Sub;
  end;
  for I := 0 to FMenu.ItemsCount - 1 do
    if FMenu.Items[I] is TMenuItem then
      TMenuItem(FMenu.Items[I]).OnClick := MenuPopup;
end;

procedure THarnessForm.UpdateStates(Item: TFmxObject);
var
  I: Integer;
begin
  if Item is TCmdItem then
    TCmdItem(Item).Enabled := NeedSatisfied(FHost, GetCommand(TCmdItem(Item).CmdIndex).Needs);
  if Item is TMenuItem then
    for I := 0 to TMenuItem(Item).ItemsCount - 1 do
      UpdateStates(TMenuItem(Item).Items[I]);
end;

procedure THarnessForm.MenuPopup(Sender: TObject);
begin
  UpdateStates(TFmxObject(Sender));
end;

procedure THarnessForm.BuildPanels;
var
  I: Integer;
  Tab: TTabItem;
  P: TFPPanel;
  Want: string;
begin
  SetLength(FPanels, PanelCount);
  Want := GetEnvironmentVariable('FPH_PANEL');
  for I := 0 to PanelCount - 1 do
  begin
    P := GetPanel(I);
    Tab := TTabItem.Create(FTabs);
    Tab.Text := P.Caption;
    FTabs.AddObject(Tab);
    FPanels[I] := P.Factory(FHost, Tab);
    if (FPanels[I] <> nil) and (FPanels[I].Parent = nil) then
    begin
      FPanels[I].Parent := Tab;
      FPanels[I].Align := TAlignLayout.Client;
    end;
    if SameText(P.Caption, Want) then FTabs.ActiveTab := Tab;
  end;
  RefreshView;
end;

procedure THarnessForm.RunCommand(Index: Integer);
var
  C: TFPCommand;
begin
  C := GetCommand(Index);
  if not NeedSatisfied(FHost, C.Needs) then
  begin
    FStatus.Text := C.Caption + ': not available now';
    Exit;
  end;
  C.Proc(FHost);
  RefreshView;
end;

procedure THarnessForm.CmdClick(Sender: TObject);
begin
  RunCommand(TCmdItem(Sender).CmdIndex);
end;

procedure THarnessForm.UndoClick(Sender: TObject);
begin
  if FUndo.CanUndo then FUndo.Undo;
  RefreshView;
end;

procedure THarnessForm.RedoClick(Sender: TObject);
begin
  if FUndo.CanRedo then FUndo.Redo;
  RefreshView;
end;

procedure THarnessForm.OpenClick(Sender: TObject);
var
  Dlg: TOpenDialog;
begin
  Dlg := TOpenDialog.Create(Self);
  try
    if Dlg.Execute then FHost.OpenFile(Dlg.FileName);
  finally
    Dlg.Free;
  end;
end;

procedure THarnessForm.SaveClick(Sender: TObject);
var
  Dlg: TSaveDialog;
begin
  if FDoc = nil then Exit;
  Dlg := TSaveDialog.Create(Self);
  try
    Dlg.Filter := SaveFilterString;
    if Dlg.Execute then SaveDocument(FDoc, Dlg.FileName);
  finally
    Dlg.Free;
  end;
end;

procedure THarnessForm.AutoTick(Sender: TObject);
var
  I: Integer;
  Want: string;
begin
  FAutoTimer.Enabled := False;
  Want := GetEnvironmentVariable('FPH_AUTORUN');
  for I := 0 to CommandCount - 1 do
    if SameText(GetCommand(I).Caption, Want) then
    begin
      RunCommand(I);
      Exit;
    end;
  FStatus.Text := 'FPH_AUTORUN: no command "' + Want + '"';
end;

procedure RunHarness(const Title: string);
var
  F: THarnessForm;
{$IFDEF MSWINDOWS}
  H: HMODULE;
{$ENDIF}
begin
{$IFDEF MSWINDOWS}
  (* same Wine workaround as FMXPaint.dpr: Direct2D draws nothing there *)
  H := GetModuleHandle('ntdll.dll');
  if (H <> 0) and (GetProcAddress(H, 'wine_get_version') <> nil) then
  begin
    GlobalUseDirect2D := False;
    GlobalUseGPUCanvas := False;
  end;
{$ENDIF}
  Application.Initialize;
  F := THarnessForm.CreateHarness(Title);
  Application.MainForm := F;
  F.Show;
  Application.Run;
end;

end.
