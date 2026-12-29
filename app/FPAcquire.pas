unit FPAcquire;

(*
  FMXPaint - File > Acquire: scanners and cameras (Windows: WIA and TWAIN).

  Commands (File > Acquire):
    Select Source...            lists WIA and TWAIN devices; the choice is saved
    Acquire...                  scans from the chosen (or first) device with the
                                device's own window
    Acquire without Dialog      scans with the saved settings (resolution,
                                colour, area, feeder) and no device window
    Import from Camera/Phone... lists the pictures on a WIA camera or phone
                                and imports the chosen ones
    Acquire Settings...         the settings used by Acquire without Dialog,
                                and how pages are placed

  Every command's parameters are a TAcquireSettings record (ImgAcquire),
  kept apart from the dialogs: RunAcquire and RunCameraImport do the work
  for a given record, so a recorded macro can replay them.

  Pages become one new image each, objects of one new image, or objects
  added to the open image (one undo step). The DPI reported by the device
  is kept in the document.

  The protocol code is in ImgTwain / ImgWia (tested against a fake TWAIN
  source manager and a mock WIA); FPTwainWin and FPWiaCom connect it to
  Windows. On other platforms every command says that scanning needs
  Windows.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.ListBox, FMX.Edit, FMX.SpinBox,
  FMX.Dialogs, FMX.Layouts, FMX.EditBox,
  ImgCore, ImgAcquire, ImgWia, ImgTwain, FPDialogs, FPPlugins;

(* the saved File > Acquire settings *)
function AcquireSettings(Host: TFPHost): TAcquireSettings;
procedure SetAcquireSettings(Host: TFPHost; const S: TAcquireSettings);

(* scans with S (ShowDeviceUI: the device's own window) and opens the pages *)
procedure RunAcquire(Host: TFPHost; const S: TAcquireSettings; ShowDeviceUI: Boolean);
(* imports Items of a WIA camera and opens them as PagesAs says *)
procedure RunCameraImport(Host: TFPHost; const DeviceId: string; const Items: TWiaItemArray;
  PagesAs: TAcquirePagesAs);

implementation

uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows, FMX.Platform.Win,
  {$ENDIF}
  System.TypInfo, FPBridge, FPWiaCom, FPTwainWin;

const
  NotOnThisPlatform = 'Scanner and camera import uses Windows Image Acquisition (WIA) ' +
    'or TWAIN, which are only available on Windows. It is not available on this platform.';
  SettingsFile = 'acquire.ini';

var
  GLoaded: Boolean = False;
  GSettings: TAcquireSettings;
  GCameraId: string = '';
  GCameraName: string = '';
  GScanNo: Integer = 0;

{ ---------- settings ---------- }

procedure LoadSettings(Host: TFPHost);
var
  L: TStringList;
  FN: string;
begin
  if GLoaded then Exit;
  GLoaded := True;
  DefaultAcquireSettings(GSettings);
  FN := Host.SettingsDir + SettingsFile;
  if not FileExists(FN) then Exit;
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(FN);
      AcquireSettingsFromStrings(GSettings, L);
      GCameraId := L.Values['CameraId'];
      GCameraName := L.Values['CameraName'];
    except
      DefaultAcquireSettings(GSettings);
    end;
  finally
    L.Free;
  end;
end;

procedure SaveSettings(Host: TFPHost);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    AcquireSettingsToStrings(GSettings, L);
    L.Values['CameraId'] := GCameraId;
    L.Values['CameraName'] := GCameraName;
    try
      L.SaveToFile(Host.SettingsDir + SettingsFile);
    except
      (* settings are a convenience; a read-only folder must not stop a scan *)
    end;
  finally
    L.Free;
  end;
end;

function AcquireSettings(Host: TFPHost): TAcquireSettings;
begin
  LoadSettings(Host);
  Result := GSettings;
end;

procedure SetAcquireSettings(Host: TFPHost; const S: TAcquireSettings);
begin
  LoadSettings(Host);
  GSettings := S;
  SanitizeAcquireSettings(GSettings);
  SaveSettings(Host);
end;

{ ---------- helpers ---------- }

function ParentWnd(Host: TFPHost): NativeUInt;
begin
  Result := 0;
  {$IFDEF MSWINDOWS}
  try
    if (Host.MainForm <> nil) and (Host.MainForm.Handle <> nil) then
      Result := NativeUInt(WindowHandleToPlatform(Host.MainForm.Handle).Wnd);
  except
    Result := 0;
  end;
  {$ENDIF}
end;

(* loads a file WIA wrote, with FMXPaint's own readers and the OS codecs *)
function LoadForWia(const FileName: string; out DPI: Integer): TRaster;
var
  D: TImgDocument;
begin
  D := LoadDocument(FileName);
  try
    Result := TRaster.Create(D.Width, D.Height);
    try
      D.Composite(Result);
    except
      Result.Free;
      raise;
    end;
    DPI := D.DPI;
  finally
    D.Free;
  end;
end;

function Plural(N: Integer; const One, Many: string): string;
begin
  if N = 1 then Result := '1 ' + One else Result := IntToStr(N) + ' ' + Many;
end;

(* opens the pages; returns how many were placed *)
function DeliverPages(Host: TFPHost; Pages: TAcquiredPages; PagesAs: TAcquirePagesAs;
  const BaseTitle: string): Integer;
var
  Docs: TImgDocumentArray;
  D: TImgDocument;
  I: Integer;
begin
  Result := Pages.Count;
  if Result = 0 then Exit;
  if (PagesAs = apIntoCurrent) and (Host.Doc = nil) then PagesAs := apObjects;
  if (PagesAs = apObjects) and (Pages.Count = 1) then PagesAs := apNewDocs;
  case PagesAs of
    apIntoCurrent:
      begin
        Host.Undo.Push('Acquire');
        AddPagesToDocument(Host.Doc, Pages);
        Host.DocChanged;
      end;
    apObjects:
      begin
        D := PagesToObjectDocument(Pages);
        Inc(GScanNo);
        Host.OpenDocument(D, Format('%s %d', [BaseTitle, GScanNo]));
      end;
  else
    Docs := PagesToDocuments(Pages);
    for I := 0 to High(Docs) do
    begin
      Inc(GScanNo);
      Host.OpenDocument(Docs[I], Format('%s %d', [BaseTitle, GScanNo]));
      Docs[I] := nil;
    end;
  end;
end;

{ ---------- device list ---------- }

type
  TSourceEntry = record
    Api: TAcquireApi;
    Id: string;
    Name: string;
    KindText: string;
  end;
  TSourceEntryArray = array of TSourceEntry;

procedure AddEntry(var L: TSourceEntryArray; Api: TAcquireApi; const Id, Name, Kind: string);
var
  N: Integer;
begin
  N := Length(L);
  SetLength(L, N + 1);
  L[N].Api := Api;
  L[N].Id := Id;
  L[N].Name := Name;
  L[N].KindText := Kind;
end;

function ListSources(Host: TFPHost; out Notes: string): TSourceEntryArray;
var
  B: TWiaBackend;
  Devs: TWiaDeviceArray;
  Tw: TTwainSourceArray;
  Reason, K: string;
  I: Integer;
begin
  Result := nil;
  Notes := '';
  B := CreateWiaBackend;
  try
    if B.Available(Reason) then
    begin
      try
        Devs := B.Devices;
        for I := 0 to High(Devs) do
        begin
          case Devs[I].Kind of
            wdScanner: K := 'WIA scanner';
            wdCamera: K := 'WIA camera';
            wdVideo: K := 'WIA video';
          else
            K := 'WIA device';
          end;
          AddEntry(Result, aaWia, Devs[I].Id, Devs[I].Name, K);
        end;
        if Length(Devs) = 0 then Notes := Notes + 'WIA: no device is connected.' + sLineBreak;
      except
        on E: EWiaError do Notes := Notes + 'WIA: ' + WiaErrorText(E.Code) + sLineBreak;
      end;
    end
    else
      Notes := Notes + 'WIA: ' + Reason + sLineBreak;
  finally
    B.Free;
  end;
  Tw := TwainSourcesWin(ParentWnd(Host), Reason);
  for I := 0 to High(Tw) do
    AddEntry(Result, aaTwain, Tw[I].Name, Tw[I].Name, 'TWAIN');
  if Length(Tw) = 0 then Notes := Notes + 'TWAIN: ' + Reason + sLineBreak;
  Notes := Trim(Notes);
end;

{ ---------- the scan ---------- }

function ScanWia(Host: TFPHost; var S: TAcquireSettings; ShowUI: Boolean; Pages: TAcquiredPages;
  out Msg: string): TAcquireOutcome;
var
  B: TWiaBackend;
  A: TWiaAcquirer;
begin
  B := CreateWiaBackend;
  A := TWiaAcquirer.Create(B, LoadForWia);
  try
    Result := A.Scan(S, ShowUI, Pages, Msg);
  finally
    A.Free;
    B.Free;
  end;
end;

function WiaHasScanner(out Reason: string): Boolean;
var
  B: TWiaBackend;
  Devs: TWiaDeviceArray;
  I: Integer;
begin
  Result := False;
  B := CreateWiaBackend;
  try
    if not B.Available(Reason) then Exit;
    try
      Devs := B.Devices;
    except
      on E: EWiaError do
      begin
        Reason := WiaErrorText(E.Code);
        Exit;
      end;
    end;
    for I := 0 to High(Devs) do
      if Devs[I].Kind = wdScanner then Exit(True);
    Reason := 'no WIA scanner is connected.';
  finally
    B.Free;
  end;
end;

function DoScan(Host: TFPHost; var S: TAcquireSettings; ShowUI: Boolean; Pages: TAcquiredPages;
  out Msg: string): TAcquireOutcome;
var
  WiaWhy, TwWhy: string;
  Tw: TTwainSourceArray;
begin
  case S.Api of
    aaWia: Result := ScanWia(Host, S, ShowUI, Pages, Msg);
    aaTwain: Result := TwainAcquireWin(ParentWnd(Host), S, ShowUI, Pages, Msg);
  else
    (* no source chosen: a WIA scanner, else the default TWAIN source *)
    if WiaHasScanner(WiaWhy) then
      Result := ScanWia(Host, S, ShowUI, Pages, Msg)
    else
    begin
      Tw := TwainSourcesWin(ParentWnd(Host), TwWhy);
      if Length(Tw) = 0 then
        raise EAcquireError.CreateKind(aeNoDevice, 'No scanner was found.' + sLineBreak + sLineBreak +
          'WIA: ' + WiaWhy + sLineBreak + 'TWAIN: ' + TwWhy + sLineBreak + sLineBreak +
          'Connect and switch on the scanner, install its driver, then use ' +
          'File > Acquire > Select Source.');
      S.Api := aaTwain;
      S.DeviceId := '';
      Result := TwainAcquireWin(ParentWnd(Host), S, ShowUI, Pages, Msg);
    end;
  end;
end;

procedure RunAcquire(Host: TFPHost; const S: TAcquireSettings; ShowDeviceUI: Boolean);
var
  T: TAcquireSettings;
  Pages: TAcquiredPages;
  Outcome: TAcquireOutcome;
  Msg: string;
  N: Integer;
begin
  {$IFNDEF MSWINDOWS}
  ShowMessage(NotOnThisPlatform);
  Exit;
  {$ENDIF}
  LoadSettings(Host);
  T := S;
  Outcome := aoFailed;
  N := 0;
  Pages := TAcquiredPages.Create;
  try
    Host.SetStatus('Acquiring...');
    try
      Outcome := DoScan(Host, T, ShowDeviceUI, Pages, Msg);
    except
      on E: EAcquireError do
      begin
        if E.Kind = aeCancelled then Host.SetStatus('Acquire cancelled.')
        else
        begin
          Host.SetStatus('');
          ShowMessage(E.Message);
        end;
        Exit;
      end;
      on E: Exception do
      begin
        Host.SetStatus('');
        ShowMessage('Acquiring failed: ' + E.Message);
        Exit;
      end;
    end;
    (* remember the device that worked *)
    if (T.Api <> aaNone) and ((T.Api <> GSettings.Api) or (T.DeviceId <> GSettings.DeviceId)) and
      (T.DeviceId <> '') then
    begin
      GSettings.Api := T.Api;
      GSettings.DeviceId := T.DeviceId;
      GSettings.DeviceName := T.DeviceName;
      SaveSettings(Host);
    end;
    try
      N := DeliverPages(Host, Pages, T.PagesAs, 'Scan');
    except
      on E: Exception do
      begin
        ShowMessage('The scanned pages could not be opened: ' + E.Message);
        Exit;
      end;
    end;
    case Outcome of
      aoFailed:
        begin
          Host.SetStatus('');
          if N > 0 then
            Msg := Msg + sLineBreak + sLineBreak + Plural(N, 'page was', 'pages were') +
              ' scanned before the problem and opened.';
          ShowMessage(Msg);
        end;
      aoCancelled:
        if N = 0 then Host.SetStatus('Acquire cancelled.')
        else Host.SetStatus(Plural(N, 'page', 'pages') + ' acquired, then cancelled.');
    else
      if N = 0 then Host.SetStatus('Nothing was scanned.')
      else Host.SetStatus(Trim(Plural(N, 'page', 'pages') + ' acquired. ' + Msg));
    end;
  finally
    Pages.Free;
  end;
end;

procedure RunCameraImport(Host: TFPHost; const DeviceId: string; const Items: TWiaItemArray;
  PagesAs: TAcquirePagesAs);
var
  B: TWiaBackend;
  A: TWiaAcquirer;
  Pages: TAcquiredPages;
  Outcome: TAcquireOutcome;
  Msg: string;
  N: Integer;
begin
  {$IFNDEF MSWINDOWS}
  ShowMessage(NotOnThisPlatform);
  Exit;
  {$ENDIF}
  if Length(Items) = 0 then Exit;
  Outcome := aoFailed;
  N := 0;
  B := CreateWiaBackend;
  A := TWiaAcquirer.Create(B, LoadForWia);
  Pages := TAcquiredPages.Create;
  try
    Host.SetStatus(Format('Importing %s...', [Plural(Length(Items), 'picture', 'pictures')]));
    try
      Outcome := A.ImportItems(DeviceId, Items, Pages, Msg);
      N := DeliverPages(Host, Pages, PagesAs, 'Photo');
    except
      on E: EAcquireError do
      begin
        Host.SetStatus('');
        if E.Kind <> aeCancelled then ShowMessage(E.Message);
        Exit;
      end;
      on E: Exception do
      begin
        Host.SetStatus('');
        ShowMessage('The import failed: ' + E.Message);
        Exit;
      end;
    end;
    Host.SetStatus(Plural(N, 'picture', 'pictures') + ' imported.');
    if (Outcome = aoFailed) or (Msg <> '') and (Outcome <> aoCancelled) then ShowMessage(Msg);
  finally
    Pages.Free;
    A.Free;
    B.Free;
  end;
end;

{ ---------- Select Source dialog ---------- }

type
  TSourceDlg = class(TFPDialog)
  private
    FList: TListBox;
    FNotes: TLabel;
    FEntries: TSourceEntryArray;
  public
    constructor CreateSources(const Entries: TSourceEntryArray; const Notes: string;
      const Current: TAcquireSettings);
    function Chosen(out E: TSourceEntry): Boolean;
  end;

constructor TSourceDlg.CreateSources(const Entries: TSourceEntryArray; const Notes: string;
  const Current: TAcquireSettings);
var
  I: Integer;
  It: TListBoxItem;
begin
  inherited CreateDlg('Select Source', 460, 360);
  FEntries := Entries;
  AddLabel('Scan from:', 12, 10, 300);
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(12, 34, 436, 190);
  It := TListBoxItem.Create(FList);
  It.Parent := FList;
  It.Text := 'Automatic (the first scanner found)';
  It.Tag := -1;
  FList.ItemIndex := 0;
  for I := 0 to High(Entries) do
  begin
    It := TListBoxItem.Create(FList);
    It.Parent := FList;
    It.Text := Format('%s   (%s)', [Entries[I].Name, Entries[I].KindText]);
    It.Tag := I;
    if (Entries[I].Api = Current.Api) and (Entries[I].Id = Current.DeviceId) then
      FList.ItemIndex := I + 1;
  end;
  FNotes := AddLabel(Notes, 12, 230, 436);
  FNotes.Height := 76;
  FNotes.WordWrap := True;
  FNotes.VertTextAlign := TTextAlign.Leading;
  if Length(Entries) = 0 then
    FNotes.Text := 'No scanners or cameras were found.' + sLineBreak + Notes;
  AddOkCancel('Select');
end;

function TSourceDlg.Chosen(out E: TSourceEntry): Boolean;
var
  I: Integer;
begin
  Result := False;
  if (FList.Selected = nil) then Exit;
  I := FList.Selected.Tag;
  if (I < 0) or (I > High(FEntries)) then Exit;
  E := FEntries[I];
  Result := True;
end;

procedure CmdSelectSource(Host: TFPHost);
var
  Entries: TSourceEntryArray;
  Notes: string;
  D: TSourceDlg;
  E: TSourceEntry;
  S: TAcquireSettings;
begin
  {$IFNDEF MSWINDOWS}
  ShowMessage(NotOnThisPlatform);
  Exit;
  {$ENDIF}
  S := AcquireSettings(Host);
  Host.SetStatus('Looking for scanners and cameras...');
  Entries := ListSources(Host, Notes);
  Host.SetStatus('');
  D := TSourceDlg.CreateSources(Entries, Notes, S);
  try
    if not D.Execute then Exit;
    if D.Chosen(E) then
    begin
      S.Api := E.Api;
      S.DeviceId := E.Id;
      S.DeviceName := E.Name;
    end
    else
    begin
      S.Api := aaNone;
      S.DeviceId := '';
      S.DeviceName := '';
    end;
    SetAcquireSettings(Host, S);
    if S.DeviceName <> '' then Host.SetStatus('Source: ' + S.DeviceName)
    else Host.SetStatus('Source: automatic');
  finally
    D.Free;
  end;
end;

procedure CmdAcquire(Host: TFPHost);
begin
  RunAcquire(Host, AcquireSettings(Host), True);
end;

procedure CmdAcquireDirect(Host: TFPHost);
begin
  RunAcquire(Host, AcquireSettings(Host), False);
end;

{ ---------- Acquire Settings dialog ---------- }

type
  TAcqSettingsDlg = class(TFPDialog)
  private
    FDpi: TComboBox;
    FColor, FPagesAs, FXfer: TComboBox;
    FWhole, FFeeder: TCheckBox;
    FL, FT, FW, FH: TSpinBox;
    procedure WholeChange(Sender: TObject);
    function InchSpin(X, Y: Single; V, IfNone: Double): TSpinBox;
  public
    constructor CreateFor(const S: TAcquireSettings; HasDoc: Boolean);
    procedure Read(var S: TAcquireSettings);
  end;

const
  DpiChoices: array[0..8] of Integer = (75, 100, 150, 200, 300, 400, 600, 1200, 2400);

constructor TAcqSettingsDlg.CreateFor(const S: TAcquireSettings; HasDoc: Boolean);
var
  I, Sel: Integer;
  Src: string;
begin
  inherited CreateDlg('Acquire Settings', 430, 410);
  if S.DeviceName <> '' then Src := S.DeviceName + ' (' + AcquireApiName(S.Api) + ')'
  else Src := 'automatic (first scanner found)';
  AddLabel('Source: ' + Src, 12, 10, 406);
  AddLabel('Resolution', 12, 44, 110);
  FDpi := AddCombo(130, 42, 110, [], 0);
  Sel := 4;
  for I := 0 to High(DpiChoices) do
  begin
    FDpi.Items.Add(IntToStr(DpiChoices[I]) + ' dpi');
    if DpiChoices[I] = S.DPI then Sel := I;
  end;
  FDpi.ItemIndex := Sel;
  AddLabel('Colour', 12, 76, 110);
  FColor := AddCombo(130, 74, 160, ['Colour', 'Grey', 'Black and white'], Ord(S.Color));
  FWhole := AddCheck('Scan the whole bed', 12, 110, (S.AreaWidth <= 0) or (S.AreaHeight <= 0), 250);
  FWhole.OnChange := WholeChange;
  AddLabel('Left (in)', 30, 140, 70);
  FL := InchSpin(100, 138, S.AreaLeft, 0);
  AddLabel('Top (in)', 210, 140, 70);
  FT := InchSpin(280, 138, S.AreaTop, 0);
  AddLabel('Width (in)', 30, 172, 70);
  FW := InchSpin(100, 170, S.AreaWidth, 8.5);
  AddLabel('Height (in)', 210, 172, 70);
  FH := InchSpin(280, 170, S.AreaHeight, 11);
  FFeeder := AddCheck('Use the document feeder (several pages)', 12, 206, S.UseFeeder, 330);
  AddLabel('Pages become', 12, 242, 110);
  if HasDoc then
    FPagesAs := AddCombo(130, 240, 288, ['One new image per page', 'Objects in one new image',
      'Objects in the current image'], Ord(S.PagesAs))
  else
    FPagesAs := AddCombo(130, 240, 288, ['One new image per page', 'Objects in one new image'],
      Min(Ord(S.PagesAs), 1));
  AddLabel('TWAIN transfer', 12, 276, 110);
  FXfer := AddCombo(130, 274, 160, ['Automatic', 'Native (DIB)', 'Memory buffers'], Ord(S.Xfer));
  AddLabel('Resolution, colour, area and feeder are used by Acquire without Dialog. ' +
    'Acquire... uses the scanner''s own window.', 12, 312, 406).WordWrap := True;
  AddOkCancel;
  WholeChange(nil);
end;

function TAcqSettingsDlg.InchSpin(X, Y: Single; V, IfNone: Double): TSpinBox;
begin
  Result := TSpinBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, 80, 24);
  (* fractions of an inch; TNumValueType is not reachable by name on every Delphi *)
  try
    SetEnumProp(Result, 'ValueType', 'Float');
  except
    (* older FMX: whole inches only *)
  end;
  Result.DecimalDigits := 2;
  Result.Increment := 0.25;
  Result.Min := 0;
  Result.Max := 50;
  if V <= 0 then V := IfNone;
  Result.Value := V;
end;

procedure TAcqSettingsDlg.WholeChange(Sender: TObject);
begin
  FL.Enabled := not FWhole.IsChecked;
  FT.Enabled := FL.Enabled;
  FW.Enabled := FL.Enabled;
  FH.Enabled := FL.Enabled;
end;

procedure TAcqSettingsDlg.Read(var S: TAcquireSettings);
begin
  if FDpi.ItemIndex >= 0 then S.DPI := DpiChoices[FDpi.ItemIndex];
  if FColor.ItemIndex >= 0 then S.Color := TAcquireColor(FColor.ItemIndex);
  if FWhole.IsChecked then
  begin
    S.AreaLeft := 0;
    S.AreaTop := 0;
    S.AreaWidth := 0;
    S.AreaHeight := 0;
  end
  else
  begin
    S.AreaLeft := FL.Value;
    S.AreaTop := FT.Value;
    S.AreaWidth := FW.Value;
    S.AreaHeight := FH.Value;
  end;
  S.UseFeeder := FFeeder.IsChecked;
  if FPagesAs.ItemIndex >= 0 then S.PagesAs := TAcquirePagesAs(FPagesAs.ItemIndex);
  if FXfer.ItemIndex >= 0 then S.Xfer := TAcquireXfer(FXfer.ItemIndex);
end;

procedure CmdAcquireSettings(Host: TFPHost);
var
  D: TAcqSettingsDlg;
  S: TAcquireSettings;
begin
  S := AcquireSettings(Host);
  D := TAcqSettingsDlg.CreateFor(S, Host.Doc <> nil);
  try
    if D.Execute then
    begin
      D.Read(S);
      SetAcquireSettings(Host, S);
    end;
  finally
    D.Free;
  end;
end;

{ ---------- camera import ---------- }

type
  TCameraDlg = class(TFPDialog)
  private
    FList: TListBox;
    FPagesAs: TComboBox;
    FCount: TLabel;
    FItems: TWiaItemArray;
    procedure AllClick(Sender: TObject);
    procedure NoneClick(Sender: TObject);
    procedure ListChange(Sender: TObject);
    procedure UpdateCount;
  public
    constructor CreateFor(const DeviceName: string; const Items: TWiaItemArray; HasDoc: Boolean;
      PagesAs: TAcquirePagesAs);
    function Selected: TWiaItemArray;
    function PagesAs: TAcquirePagesAs;
  end;

function SizeStr(N: Int64): string;
begin
  if N <= 0 then Result := ''
  else if N < 1024 * 1024 then Result := Format('%d KB', [(N + 1023) div 1024])
  else Result := Format('%.1f MB', [N / (1024 * 1024)]);
end;

constructor TCameraDlg.CreateFor(const DeviceName: string; const Items: TWiaItemArray;
  HasDoc: Boolean; PagesAs: TAcquirePagesAs);
var
  I: Integer;
  It: TListBoxItem;
  T: string;
begin
  inherited CreateDlg('Import from Camera/Phone', 520, 470);
  FItems := Items;
  AddLabel(Format('%s: %s', [DeviceName, Plural(Length(Items), 'picture', 'pictures')]), 12, 10, 496);
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(12, 34, 496, 300);
  FList.ShowCheckboxes := True;
  FList.OnChangeCheck := ListChange;
  FList.BeginUpdate;
  try
    for I := 0 to High(Items) do
    begin
      It := TListBoxItem.Create(FList);
      It.Parent := FList;
      if Items[I].Path <> '' then T := Items[I].Path + '/' + Items[I].Name else T := Items[I].Name;
      if Items[I].Size > 0 then T := T + '    ' + SizeStr(Items[I].Size);
      It.Text := T;
      It.Tag := I;
      It.IsChecked := False;
    end;
  finally
    FList.EndUpdate;
  end;
  AddButton('Select All', 12, 342, 90).OnClick := AllClick;
  AddButton('Select None', 108, 342, 90).OnClick := NoneClick;
  FCount := AddLabel('', 210, 346, 290);
  AddLabel('Import as', 12, 384, 90);
  if HasDoc then
    FPagesAs := AddCombo(104, 382, 260, ['One new image per picture', 'Objects in one new image',
      'Objects in the current image'], Ord(PagesAs))
  else
    FPagesAs := AddCombo(104, 382, 260, ['One new image per picture', 'Objects in one new image'],
      Min(Ord(PagesAs), 1));
  AddOkCancel('Import');
  UpdateCount;
end;

procedure TCameraDlg.UpdateCount;
var
  I, N: Integer;
begin
  N := 0;
  for I := 0 to FList.Count - 1 do
    if FList.ListItems[I].IsChecked then Inc(N);
  FCount.Text := Plural(N, 'picture', 'pictures') + ' selected';
  FOkBtn.Enabled := N > 0;
end;

procedure TCameraDlg.ListChange(Sender: TObject);
begin
  UpdateCount;
end;

procedure TCameraDlg.AllClick(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to FList.Count - 1 do FList.ListItems[I].IsChecked := True;
  UpdateCount;
end;

procedure TCameraDlg.NoneClick(Sender: TObject);
var
  I: Integer;
begin
  for I := 0 to FList.Count - 1 do FList.ListItems[I].IsChecked := False;
  UpdateCount;
end;

function TCameraDlg.Selected: TWiaItemArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to FList.Count - 1 do
    if FList.ListItems[I].IsChecked then
    begin
      SetLength(Result, N + 1);
      Result[N] := FItems[FList.ListItems[I].Tag];
      Inc(N);
    end;
end;

function TCameraDlg.PagesAs: TAcquirePagesAs;
begin
  if FPagesAs.ItemIndex < 0 then Result := apNewDocs
  else Result := TAcquirePagesAs(FPagesAs.ItemIndex);
end;

procedure CmdImportCamera(Host: TFPHost);
var
  B: TWiaBackend;
  A: TWiaAcquirer;
  Cam, S: TAcquireSettings;
  Dev: string;
  Items, Chosen: TWiaItemArray;
  D: TCameraDlg;
  PagesAs: TAcquirePagesAs;
  Why: string;
begin
  {$IFNDEF MSWINDOWS}
  ShowMessage(NotOnThisPlatform);
  Exit;
  {$ENDIF}
  S := AcquireSettings(Host);
  Chosen := nil;
  PagesAs := apNewDocs;
  B := CreateWiaBackend;
  A := TWiaAcquirer.Create(B, LoadForWia);
  try
    if not B.Available(Why) then
    begin
      ShowMessage('Importing from a camera or phone needs Windows Image Acquisition (WIA).' +
        sLineBreak + sLineBreak + Why);
      Exit;
    end;
    DefaultAcquireSettings(Cam);
    Cam.Api := aaWia;
    Cam.DeviceId := GCameraId;
    Host.SetStatus('Looking for cameras and phones...');
    try
      Dev := A.ResolveDevice(Cam, wdCamera, True);
      Items := A.CameraImages(Dev);
    except
      on E: EAcquireError do
      begin
        Host.SetStatus('');
        if E.Kind <> aeCancelled then ShowMessage(E.Message);
        Exit;
      end;
    end;
    Host.SetStatus('');
    GCameraId := Dev;
    GCameraName := Cam.DeviceName;
    SaveSettings(Host);
    if Length(Items) = 0 then
    begin
      ShowMessage(Format('No pictures were found on "%s". If it is a phone, unlock it and ' +
        'allow access to its photos.', [Cam.DeviceName]));
      Exit;
    end;
    D := TCameraDlg.CreateFor(Cam.DeviceName, Items, Host.Doc <> nil, S.PagesAs);
    try
      if not D.Execute then Exit;
      Chosen := D.Selected;
      PagesAs := D.PagesAs;
    finally
      D.Free;
    end;
  finally
    A.Free;
    B.Free;
  end;
  RunCameraImport(Host, GCameraId, Chosen, PagesAs);
end;

initialization
  RegisterCommand('File', 'Acquire', 'Select Source...', 0, fnNone, CmdSelectSource);
  RegisterCommand('File', 'Acquire', 'Acquire...', 0, fnNone, CmdAcquire);
  RegisterCommand('File', 'Acquire', 'Acquire without Dialog', 0, fnNone, CmdAcquireDirect);
  RegisterCommand('File', 'Acquire', 'Import from Camera/Phone...', 0, fnNone, CmdImportCamera);
  RegisterCommand('File', 'Acquire', 'Acquire Settings...', 0, fnNone, CmdAcquireSettings);

end.
