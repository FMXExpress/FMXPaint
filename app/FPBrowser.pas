unit FPBrowser;

(*
  FMXPaint - media browser panel and batch processing dialog.

  Browser panel: a folder path with browse / up buttons and a grid of
  thumbnails of every image the application can open (ImgFile formats plus
  the FMX codecs). Thumbnails are made a few per timer tick, visible tiles
  first, so the UI stays responsive, and are cached by path + date + size.
  Sort by name, date or size; thumbnail size S / M / L; a name filter.
  Double-click an image to open it, a folder to enter it.

  File > Batch Convert...: sources (folder + mask + recurse, or a file list),
  an ordered list of steps with a parameter editor for the selected step,
  output folder and what to do with existing files, Preview (dry run), Run
  with progress bar, log and cancel, Save / Load of .fxbatch job files.
  The engine is ImgBatch; PNG / JPEG / TIFF go through FPBridge.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.IOUtils, System.Masks,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Edit,
  FMX.ListBox, FMX.Layouts, FMX.SpinBox, FMX.Colors, FMX.Objects, FMX.Memo,
  FMX.Dialogs, FMX.Memo.Types,
  ImgCore, ImgFilters, ImgFile, ImgBatch, FPBridge, FPPlugins, FPMacro;

(* shows the batch dialog; Folder presets the source folder when no saved job exists *)
procedure ShowBatchDialog(Host: TFPHost; const Folder: string = '');

(* True for every extension the browser lists ('.png', '.bmp' ...) *)
function BrowserCanShow(const Ext: string): Boolean;

(* FMX-backed callbacks for TBatchRunner *)
function FmxBatchLoad(const FileName: string): TRaster;
function FmxBatchSave(R: TRaster; const FileName: string; Quality: Integer): Boolean;

implementation

const
  ThumbCacheSide = 144;
  ThumbSides: array[0..2] of Integer = (64, 96, 144);
  FmxLoadExts = '.png;.jpg;.jpeg;.jpe;.tif;.tiff';
  FmxSaveExts = '.png;.jpg;.jpeg;.tif;.tiff';
  TileGap = 6;

type
  TThumbEntry = class
  public
    Bmp: TBitmap;
    W, H: Integer;
    destructor Destroy; override;
  end;

  TBrowserEntry = class
  public
    Name, Path: string;
    IsDir: Boolean;
    Size: Int64;
    Date: TDateTime;
  end;

  TThumbTile = class(TRectangle)
  public
    Entry: TBrowserEntry;
    Img: TImage;
    NameLbl, InfoLbl: TLabel;
    Loaded: Boolean;
    InfoLong, InfoShort: string;
  end;

  TBrowserView = class(TLayout)
  private
    FHost: TFPHost;
    FPath, FFilter: TEdit;
    FBrowse, FUp, FRefresh, FBatch: TButton;
    FSort, FSize: TComboBox;
    FScroll: TVertScrollBox;
    FStatus: TLabel;
    FTimer: TTimer;
    FEntries: TList;    (* TBrowserEntry, owned *)
    FTiles: TList;      (* TThumbTile, owned by FScroll *)
    FSelected: TThumbTile;
    FFolder: string;
    FDirCount, FImgCount, FLoadedCount: Integer;
    FLoadingSettings: Boolean;
    FSettingsFile: string;
    procedure ClearTiles;
    procedure BuildTiles;
    procedure LayoutTiles;
    procedure UpdateStatus;
    procedure LoadTile(T: TThumbTile);
    function NextTileToLoad: TThumbTile;
    procedure TimerTick(Sender: TObject);
    procedure PathKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
    procedure FilterKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char; Shift: TShiftState);
    procedure BrowseClick(Sender: TObject);
    procedure UpClick(Sender: TObject);
    procedure RefreshClick(Sender: TObject);
    procedure BatchClick(Sender: TObject);
    procedure SortChange(Sender: TObject);
    procedure SizeChange(Sender: TObject);
    procedure ScrollResize(Sender: TObject);
    procedure TileClick(Sender: TObject);
    procedure TileDblClick(Sender: TObject);
    procedure SelectTile(T: TThumbTile);
    procedure SaveSettings;
    procedure LoadSettings(out Folder: string);
    function SettingsFile: string;
  public
    constructor CreateView(AOwner: TComponent; AHost: TFPHost);
    destructor Destroy; override;
    procedure Navigate(const Dir: string);
    procedure ReloadFolder;
    property Folder: string read FFolder;
  end;

  TBatchDialog = class(TForm)
  private
    FHost: TFPHost;
    FJob: TBatchJob;
    FRunner: TBatchRunner;
    FRunning, FCancelReq, FBuilding: Boolean;
    (* sources *)
    FUseFolder, FUseFiles: TRadioButton;
    FSrcFolder, FMask: TEdit;
    FRecurse: TCheckBox;
    FFileList: TListBox;
    (* steps *)
    FAddKind: TComboBox;
    FStepList: TListBox;
    FStepOn: TCheckBox;
    FEditor: TLayout;
    FRebuild: TTimer;
    (* editor controls of the selected step (nil when not shown) *)
    EdMode, EdAnchor, EdAngle, EdFlip, EdEffect, EdFormat: TComboBox;
    EdW, EdH, EdPct, EdSize, EdQuality, EdStart: TSpinBox;
    EdP: array[0..2] of TSpinBox;
    EdKeep, EdNoEnlarge, EdRelative: TCheckBox;
    EdColor: TComboColorBox;
    EdPattern: TEdit;
    EdMacro: TEdit;           (* bsMacro: the .fxmacro file *)
    EdExample: TLabel;
    (* output *)
    FOutDir: TEdit;
    FExisting: TComboBox;
    FRunBtn, FPreviewBtn, FCloseBtn, FLoadBtn, FSaveBtn: TButton;
    FProgress: TProgressBar;
    FProgLabel: TLabel;
    FLog: TMemo;
    FFormats: TStringList;
    function AddLabel(Parent: TFmxObject; const AText: string; X, Y, W: Single): TLabel;
    function AddButton(Parent: TFmxObject; const AText: string; X, Y, W: Single;
      AClick: TNotifyEvent): TButton;
    function AddEdit(Parent: TFmxObject; X, Y, W: Single; const AText: string): TEdit;
    function AddSpin(Parent: TFmxObject; X, Y, W: Single; AMin, AMax, AValue: Double;
      Digits: Integer = 0): TSpinBox;
    function AddCombo(Parent: TFmxObject; X, Y, W: Single; const Items: array of string;
      Index: Integer): TComboBox;
    function AddCheck(Parent: TFmxObject; const AText: string; X, Y, W: Single;
      Checked: Boolean): TCheckBox;
    function AddGroup(const AText: string; X, Y, W, H: Single): TGroupBox;
    procedure BuildUI;
    procedure JobToUI;
    procedure UIToJob;
    procedure FillStepList;
    function CurStep: TBatchStep;
    procedure BuildEditor;
    procedure ClearEditorRefs;
    procedure EditorChange(Sender: TObject);
    procedure EffectChange(Sender: TObject);
    procedure ModeChange(Sender: TObject);
    procedure MacroBrowseClick(Sender: TObject);
    procedure MacroManageClick(Sender: TObject);
    procedure RebuildTick(Sender: TObject);
    procedure UpdateEditorEnabled;
    procedure UpdateExample;
    procedure StepSelect(Sender: TObject);
    procedure StepOnChange(Sender: TObject);
    procedure AddStepClick(Sender: TObject);
    procedure RemoveStepClick(Sender: TObject);
    procedure UpStepClick(Sender: TObject);
    procedure DownStepClick(Sender: TObject);
    procedure SrcModeChange(Sender: TObject);
    procedure BrowseSrcClick(Sender: TObject);
    procedure AddFilesClick(Sender: TObject);
    procedure RemoveFileClick(Sender: TObject);
    procedure ClearFilesClick(Sender: TObject);
    procedure BrowseOutClick(Sender: TObject);
    procedure LoadJobClick(Sender: TObject);
    procedure SaveJobClick(Sender: TObject);
    procedure RunClick(Sender: TObject);
    procedure PreviewClick(Sender: TObject);
    procedure CloseClick(Sender: TObject);
    procedure DoRun(Dry: Boolean);
    procedure RunProgress(Sender: TObject; Index, Count: Integer; const FileName: string;
      var Cancel: Boolean);
    procedure RunFileDone(Sender: TObject; Res: TBatchFileResult);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure Log(const S: string);
    procedure SetRunning(Value: Boolean);
    function LastJobFile: string;
  public
    constructor CreateDlg(AHost: TFPHost; const Folder: string);
    destructor Destroy; override;
  end;

var
  GThumbCache: TStringList;     (* key -> TThumbEntry, owned *)
  GFolderBmp: TBitmap;
  GBrowser: TBrowserView;       (* last created browser, refreshed after a batch run *)
  GSortMode: Integer;           (* 0 name, 1 date, 2 size *)

(* ====================================================================== *)
(* helpers                                                                *)
(* ====================================================================== *)

destructor TThumbEntry.Destroy;
begin
  Bmp.Free;
  inherited;
end;

function BrowserCanShow(const Ext: string): Boolean;
var
  E: string;
begin
  E := LowerCase(Ext);
  Result := (E <> '') and (CanLoadExt(E) or IsFmxImageExt(E));
end;

function FmxBatchLoad(const FileName: string): TRaster;
var
  Bmp: TBitmap;
begin
  Result := LoadCmykJpegRaster(FileName); (* CMYK / YCCK JPEG, colour-managed *)
  if Result <> nil then Exit;
  Bmp := TBitmap.CreateFromFile(FileName);
  try
    if (Bmp.Width < 1) or (Bmp.Height < 1) then
      raise Exception.Create('Could not decode the image');
    Result := BitmapToRaster(Bmp);
  finally
    Bmp.Free;
  end;
end;

function FmxBatchSave(R: TRaster; const FileName: string; Quality: Integer): Boolean;
begin
  Result := SaveRasterFmx(R, FileName, Quality);
end;

function FileSizeText(Bytes: Int64): string;
begin
  if Bytes < 1024 then Result := Format('%d B', [Bytes])
  else if Bytes < 1024 * 1024 then Result := Format('%.1f KB', [Bytes / 1024])
  else Result := Format('%.1f MB', [Bytes / (1024 * 1024)]);
end;

function ThumbKey(E: TBrowserEntry): string;
begin
  Result := LowerCase(E.Path) + '|' + FloatToStr(E.Date) + '|' + IntToStr(E.Size);
end;

function FolderBitmap: TBitmap;
var
  R: TRaster;
  Body, Tab, Edge: TPixel;
  X, Y: Integer;
begin
  if GFolderBmp = nil then
  begin
    R := TRaster.Create(96, 80, clTransparentPx);
    try
      Body := MakePixel(242, 200, 92);
      Tab := MakePixel(226, 178, 64);
      Edge := MakePixel(170, 128, 40);
      for Y := 10 to 22 do
        for X := 8 to 40 do R[X, Y] := Tab;
      for Y := 18 to 72 do
        for X := 6 to 90 do
          if (Y = 18) or (Y = 72) or (X = 6) or (X = 90) then R[X, Y] := Edge
          else R[X, Y] := Body;
      for X := 7 to 89 do R[X, 26] := Edge;
      GFolderBmp := TBitmap.Create;
      RasterToBitmap(R, GFolderBmp);
    finally
      R.Free;
    end;
  end;
  Result := GFolderBmp;
end;

(* makes a thumbnail entry for an image file; raises on undecodable data *)
function MakeThumbEntry(const Path: string): TThumbEntry;
var
  Ext: string;
  R, T: TRaster;
  S: Double;
  Sz: TPointF;
begin
  Result := TThumbEntry.Create;
  try
    Result.Bmp := TBitmap.Create;
    Ext := LowerCase(ExtractFileExt(Path));
    R := LoadCmykJpegRaster(Path); (* CMYK / YCCK JPEG, colour-managed *)
    if (R <> nil) or CanLoadExt(Ext) then
    begin
      if R = nil then R := LoadRasterFromFile(Path);
      try
        Result.W := R.Width;
        Result.H := R.Height;
        T := R.Clone;
        try
          if (T.Width > ThumbCacheSide) or (T.Height > ThumbCacheSide) then
          begin
            S := ThumbCacheSide / Max(T.Width, T.Height);
            BatchResample(T, Max(1, Round(T.Width * S)), Max(1, Round(T.Height * S)));
          end;
          RasterToBitmapChecker(T, Result.Bmp);
        finally
          T.Free;
        end;
      finally
        R.Free;
      end;
    end
    else
    begin
      Sz := TBitmapCodecManager.GetImageSize(Path);
      Result.W := Round(Sz.X);
      Result.H := Round(Sz.Y);
      Result.Bmp.LoadThumbnailFromFile(Path, ThumbCacheSide, ThumbCacheSide, False);
      if (Result.Bmp.Width < 1) or (Result.Bmp.Height < 1) then
        raise Exception.Create('Could not decode the image');
    end;
  except
    Result.Free;
    raise;
  end;
end;

function CompareEntries(Item1, Item2: Pointer): Integer;
var
  A, B: TBrowserEntry;
begin
  A := TBrowserEntry(Item1);
  B := TBrowserEntry(Item2);
  if A.IsDir <> B.IsDir then
  begin
    if A.IsDir then Exit(-1) else Exit(1);
  end;
  Result := 0;
  case GSortMode of
    1: Result := CompareValue(B.Date, A.Date);    (* newest first *)
    2: if not A.IsDir then Result := CompareValue(B.Size, A.Size); (* largest first *)
  end;
  if Result = 0 then Result := CompareText(A.Name, B.Name);
end;

procedure SetLabelFont(L: TLabel; Size: Single; Color: TAlphaColor);
begin
  L.StyledSettings := L.StyledSettings - [TStyledSetting.Size, TStyledSetting.FontColor];
  L.TextSettings.Font.Size := Size;
  L.TextSettings.FontColor := Color;
end;

(* ====================================================================== *)
(* TBrowserView                                                           *)
(* ====================================================================== *)

constructor TBrowserView.CreateView(AOwner: TComponent; AHost: TFPHost);
var
  Row1, Row2, Bottom, LeftBox: TLayout;
  StartDir: string;
begin
  inherited Create(AOwner);
  FHost := AHost;
  FEntries := TList.Create;
  FTiles := TList.Create;

  Row1 := TLayout.Create(Self);
  Row1.Parent := Self;
  Row1.Align := TAlignLayout.Top;
  Row1.Height := 30;
  Row1.Padding.Rect := RectF(4, 4, 4, 2);

  FUp := TButton.Create(Self);
  FUp.Parent := Row1;
  FUp.Align := TAlignLayout.Left;
  FUp.Width := 38;
  FUp.Text := 'Up';
  FUp.Hint := 'Parent folder';
  FUp.OnClick := UpClick;

  FBrowse := TButton.Create(Self);
  FBrowse.Parent := Row1;
  FBrowse.Align := TAlignLayout.Right;
  FBrowse.Width := 30;
  FBrowse.Text := '...';
  FBrowse.Hint := 'Choose a folder';
  FBrowse.OnClick := BrowseClick;

  FPath := TEdit.Create(Self);
  FPath.Parent := Row1;
  FPath.Align := TAlignLayout.Client;
  FPath.Margins.Rect := RectF(4, 0, 4, 0);
  FPath.OnKeyDown := PathKeyDown;

  Row2 := TLayout.Create(Self);
  Row2.Parent := Self;
  Row2.Align := TAlignLayout.Top;
  Row2.Height := 28;
  Row2.Position.Y := 40;
  Row2.Padding.Rect := RectF(4, 2, 4, 2);

  LeftBox := TLayout.Create(Self);
  LeftBox.Parent := Row2;
  LeftBox.Align := TAlignLayout.Left;
  LeftBox.Width := 140;

  FSort := TComboBox.Create(Self);
  FSort.Parent := LeftBox;
  FSort.SetBounds(0, 0, 84, 24);
  FSort.Items.Add('By name');
  FSort.Items.Add('By date');
  FSort.Items.Add('By size');
  FSort.ItemIndex := 0;
  FSort.OnChange := SortChange;

  FSize := TComboBox.Create(Self);
  FSize.Parent := LeftBox;
  FSize.SetBounds(88, 0, 50, 24);
  FSize.Hint := 'Thumbnail size';
  FSize.Items.Add('S');
  FSize.Items.Add('M');
  FSize.Items.Add('L');
  FSize.ItemIndex := 1;
  FSize.OnChange := SizeChange;

  FRefresh := TButton.Create(Self);
  FRefresh.Parent := Row2;
  FRefresh.Align := TAlignLayout.Right;
  FRefresh.Width := 58;
  FRefresh.Text := 'Refresh';
  FRefresh.OnClick := RefreshClick;

  FFilter := TEdit.Create(Self);
  FFilter.Parent := Row2;
  FFilter.Align := TAlignLayout.Client;
  FFilter.Margins.Rect := RectF(4, 0, 4, 0);
  FFilter.TextPrompt := 'Filter, e.g. *.png';
  FFilter.OnKeyDown := FilterKeyDown;

  Bottom := TLayout.Create(Self);
  Bottom.Parent := Self;
  Bottom.Align := TAlignLayout.Bottom;
  Bottom.Height := 30;
  Bottom.Padding.Rect := RectF(4, 2, 4, 4);

  FBatch := TButton.Create(Self);
  FBatch.Parent := Bottom;
  FBatch.Align := TAlignLayout.Right;
  FBatch.Width := 96;
  FBatch.Text := 'Batch...';
  FBatch.Hint := 'Batch convert the images of this folder';
  FBatch.OnClick := BatchClick;

  FStatus := TLabel.Create(Self);
  FStatus.Parent := Bottom;
  FStatus.Align := TAlignLayout.Client;
  FStatus.Margins.Left := 2;
  SetLabelFont(FStatus, 11, $FF404040);

  FScroll := TVertScrollBox.Create(Self);
  FScroll.Parent := Self;
  FScroll.Align := TAlignLayout.Client;
  FScroll.Margins.Rect := RectF(2, 2, 2, 2);
  FScroll.OnResize := ScrollResize;

  FTimer := TTimer.Create(Self);
  FTimer.Interval := 15;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;

  FSettingsFile := '';
  if FHost <> nil then
    FSettingsFile := IncludeTrailingPathDelimiter(FHost.SettingsDir) + 'browser.cfg';
  LoadSettings(StartDir);
  if GetEnvironmentVariable('FPB_FOLDER') <> '' then
    StartDir := GetEnvironmentVariable('FPB_FOLDER');
  if (StartDir = '') or not DirectoryExists(StartDir) then
    StartDir := System.IOUtils.TPath.GetPicturesPath;
  if (StartDir = '') or not DirectoryExists(StartDir) then
    StartDir := System.IOUtils.TPath.GetDocumentsPath;
  GBrowser := Self;
  Navigate(StartDir);
end;

destructor TBrowserView.Destroy;
var
  I: Integer;
begin
  if GBrowser = Self then GBrowser := nil;
  FTimer.Enabled := False;
  for I := 0 to FEntries.Count - 1 do TBrowserEntry(FEntries[I]).Free;
  FEntries.Free;
  FTiles.Free;
  inherited;
end;

function TBrowserView.SettingsFile: string;
begin
  (* resolved once in the constructor: the host may be gone when the view is destroyed *)
  Result := FSettingsFile;
end;

procedure TBrowserView.SaveSettings;
var
  L: TStringList;
begin
  if (SettingsFile = '') or (FFolder = '') then Exit;
  L := TStringList.Create;
  try
    L.Values['folder'] := FFolder;
    L.Values['sort'] := IntToStr(FSort.ItemIndex);
    L.Values['size'] := IntToStr(FSize.ItemIndex);
    try
      ForceDirectories(ExtractFilePath(SettingsFile));
      L.SaveToFile(SettingsFile);
    except
      (* settings are a convenience only *)
    end;
  finally
    L.Free;
  end;
end;

procedure TBrowserView.LoadSettings(out Folder: string);
var
  L: TStringList;
begin
  Folder := '';
  if (SettingsFile = '') or not FileExists(SettingsFile) then Exit;
  L := TStringList.Create;
  FLoadingSettings := True;
  try
    try
      L.LoadFromFile(SettingsFile);
      Folder := L.Values['folder'];
      FSort.ItemIndex := EnsureRange(StrToIntDef(L.Values['sort'], 0), 0, 2);
      FSize.ItemIndex := EnsureRange(StrToIntDef(L.Values['size'], 1), 0, 2);
    except
      Folder := '';
    end;
  finally
    FLoadingSettings := False;
    L.Free;
  end;
end;

procedure TBrowserView.Navigate(const Dir: string);
var
  D: string;
begin
  D := Trim(Dir);
  if D = '' then Exit;
  if not DirectoryExists(D) then
  begin
    FStatus.Text := 'Folder not found';
    if FHost <> nil then FHost.SetStatus('Browser: folder not found: ' + D);
    Exit;
  end;
  D := ExcludeTrailingPathDelimiter(ExpandFileName(D));
  if (Length(D) = 2) and (D[2] = ':') then D := D + PathDelim;
  FFolder := D;
  FPath.Text := D;
  ReloadFolder;
  SaveSettings;
end;

procedure TBrowserView.ReloadFolder;
var
  SR: TSearchRec;
  E: TBrowserEntry;
  Base, Masks: string;
  I: Integer;

  function PassFilter(const Name: string): Boolean;
  var
    L: TStringList;
    J: Integer;
    M: string;
  begin
    if Masks = '' then Exit(True);
    Result := False;
    L := TStringList.Create;
    try
      L.StrictDelimiter := True;
      L.Delimiter := ';';
      L.DelimitedText := Masks;
      for J := 0 to L.Count - 1 do
      begin
        M := Trim(L[J]);
        if M = '' then Continue;
        if (Pos('*', M) = 0) and (Pos('?', M) = 0) then M := '*' + M + '*';
        if MatchesMask(Name, M) then Exit(True);
      end;
    finally
      L.Free;
    end;
  end;

begin
  FTimer.Enabled := False;
  ClearTiles;
  for I := 0 to FEntries.Count - 1 do TBrowserEntry(FEntries[I]).Free;
  FEntries.Clear;
  FDirCount := 0;
  FImgCount := 0;
  FLoadedCount := 0;
  if FFolder = '' then Exit;
  Masks := Trim(FFilter.Text);
  Base := IncludeTrailingPathDelimiter(FFolder);
  if FindFirst(Base + '*', faAnyFile, SR) = 0 then
  try
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      {$WARN SYMBOL_PLATFORM OFF}
      if (SR.Attr and faHidden) <> 0 then Continue;
      {$WARN SYMBOL_PLATFORM ON}
      if (SR.Attr and faDirectory) <> 0 then
      begin
        E := TBrowserEntry.Create;
        E.IsDir := True;
        Inc(FDirCount);
      end
      else if BrowserCanShow(ExtractFileExt(SR.Name)) and PassFilter(SR.Name) then
      begin
        E := TBrowserEntry.Create;
        Inc(FImgCount);
      end
      else
        Continue;
      E.Name := SR.Name;
      E.Path := Base + SR.Name;
      E.Size := SR.Size;
      E.Date := SR.TimeStamp;
      FEntries.Add(E);
    until FindNext(SR) <> 0;
  finally
    FindClose(SR);
  end;
  GSortMode := Max(0, FSort.ItemIndex);
  FEntries.Sort(CompareEntries);
  BuildTiles;
  FTimer.Enabled := FImgCount > 0;
  UpdateStatus;
end;

procedure TBrowserView.ClearTiles;
var
  I: Integer;
begin
  FSelected := nil;
  for I := FTiles.Count - 1 downto 0 do TThumbTile(FTiles[I]).Free;
  FTiles.Clear;
  FScroll.ViewportPosition := PointF(0, 0);
end;

procedure TBrowserView.BuildTiles;
var
  I: Integer;
  E: TBrowserEntry;
  T: TThumbTile;
  Idx: Integer;
begin
  FScroll.BeginUpdate;
  try
    for I := 0 to FEntries.Count - 1 do
    begin
      E := TBrowserEntry(FEntries[I]);
      T := TThumbTile.Create(FScroll);
      T.Entry := E;
      T.Fill.Color := TAlphaColorRec.Null;
      T.Stroke.Color := $FFD0D0D0;
      T.Stroke.Thickness := 1;
      T.XRadius := 3;
      T.YRadius := 3;
      T.Hint := E.Name;
      T.ShowHint := True;
      T.OnClick := TileClick;
      T.OnDblClick := TileDblClick;

      T.Img := TImage.Create(T);
      T.Img.Parent := T;
      T.Img.HitTest := False;
      T.Img.WrapMode := TImageWrapMode.Fit;

      T.NameLbl := TLabel.Create(T);
      T.NameLbl.Parent := T;
      T.NameLbl.HitTest := False;
      T.NameLbl.Text := E.Name;
      T.NameLbl.TextSettings.HorzAlign := TTextAlign.Center;
      T.NameLbl.TextSettings.WordWrap := False;
      T.NameLbl.TextSettings.Trimming := TTextTrimming.Character;
      SetLabelFont(T.NameLbl, 11, $FF202020);

      T.InfoLbl := TLabel.Create(T);
      T.InfoLbl.Parent := T;
      T.InfoLbl.HitTest := False;
      T.InfoLbl.TextSettings.HorzAlign := TTextAlign.Center;
      T.InfoLbl.TextSettings.WordWrap := False;
      T.InfoLbl.TextSettings.Trimming := TTextTrimming.Character;
      SetLabelFont(T.InfoLbl, 9.5, $FF707070);

      if E.IsDir then
      begin
        T.Img.Bitmap.Assign(FolderBitmap);
        T.InfoLong := 'Folder';
        T.InfoShort := 'Folder';
        T.Loaded := True;
      end
      else
      begin
        T.InfoLong := FileSizeText(E.Size);
        T.InfoShort := T.InfoLong;
        Idx := GThumbCache.IndexOf(ThumbKey(E));
        if Idx >= 0 then
        begin
          T.Img.Bitmap.Assign(TThumbEntry(GThumbCache.Objects[Idx]).Bmp);
          T.InfoLong := Format('%d x %d, %s', [TThumbEntry(GThumbCache.Objects[Idx]).W,
            TThumbEntry(GThumbCache.Objects[Idx]).H, FileSizeText(E.Size)]);
          T.InfoShort := Format('%d x %d', [TThumbEntry(GThumbCache.Objects[Idx]).W,
            TThumbEntry(GThumbCache.Objects[Idx]).H]);
          T.Hint := E.Name + #13#10 + T.InfoLong;
          T.Loaded := True;
          Inc(FLoadedCount);
        end;
      end;
      T.Parent := FScroll;
      FTiles.Add(T);
    end;
  finally
    FScroll.EndUpdate;
  end;
  LayoutTiles;
end;

procedure TBrowserView.LayoutTiles;
var
  Side, TileW, TileH, AvailW: Single;
  Cols, I: Integer;
  T: TThumbTile;
begin
  Side := ThumbSides[EnsureRange(FSize.ItemIndex, 0, 2)];
  TileW := Side + 10;
  TileH := Side + 40;
  AvailW := FScroll.Width - 16;
  Cols := Max(1, Trunc((AvailW + TileGap) / (TileW + TileGap)));
  (* spread spare width over the columns *)
  if Cols > 1 then TileW := Max(TileW, Trunc((AvailW - (Cols - 1) * TileGap) / Cols));
  for I := 0 to FTiles.Count - 1 do
  begin
    T := TThumbTile(FTiles[I]);
    T.SetBounds(2 + (I mod Cols) * (TileW + TileGap), 2 + (I div Cols) * (TileH + TileGap),
      TileW, TileH);
    T.Img.SetBounds(5, 4, TileW - 10, Side);
    T.NameLbl.SetBounds(2, Side + 6, TileW - 4, 16);
    T.InfoLbl.SetBounds(2, Side + 21, TileW - 4, 15);
    if TileW < 110 then T.InfoLbl.Text := T.InfoShort else T.InfoLbl.Text := T.InfoLong;
  end;
  FScroll.RealignContent;
end;

procedure TBrowserView.UpdateStatus;
var
  S: string;
begin
  S := Format('%d image(s)', [FImgCount]);
  if FDirCount > 0 then S := S + Format(', %d folder(s)', [FDirCount]);
  if (FImgCount > 0) and (FLoadedCount < FImgCount) then
    S := S + Format('  -  thumbnails %d/%d', [FLoadedCount, FImgCount]);
  if FSelected <> nil then S := FSelected.Entry.Name + '  -  ' + S;
  FStatus.Text := S;
end;

function TBrowserView.NextTileToLoad: TThumbTile;
var
  I: Integer;
  T: TThumbTile;
  Top, Bot: Single;
begin
  Top := FScroll.ViewportPosition.Y;
  Bot := Top + FScroll.Height;
  Result := nil;
  (* visible tiles first *)
  for I := 0 to FTiles.Count - 1 do
  begin
    T := TThumbTile(FTiles[I]);
    if T.Loaded then Continue;
    if (T.Position.Y + T.Height >= Top) and (T.Position.Y <= Bot) then Exit(T);
    if Result = nil then Result := T;
  end;
end;

procedure TBrowserView.LoadTile(T: TThumbTile);
var
  Key: string;
  Entry: TThumbEntry;
  I: Integer;
begin
  T.Loaded := True;
  Key := ThumbKey(T.Entry);
  try
    Entry := MakeThumbEntry(T.Entry.Path);
  except
    on E: Exception do
    begin
      T.InfoLong := 'unreadable';
      T.InfoShort := T.InfoLong;
      T.InfoLbl.Text := T.InfoLong;
      T.Hint := T.Entry.Name + ': ' + E.Message;
      Inc(FLoadedCount);
      Exit;
    end;
  end;
  if GThumbCache.Count >= 600 then
    for I := 0 to 99 do GThumbCache.Delete(0);
  GThumbCache.AddObject(Key, Entry);
  T.Img.Bitmap.Assign(Entry.Bmp);
  T.InfoLong := Format('%d x %d, %s', [Entry.W, Entry.H, FileSizeText(T.Entry.Size)]);
  T.InfoShort := Format('%d x %d', [Entry.W, Entry.H]);
  if T.Width < 110 then T.InfoLbl.Text := T.InfoShort else T.InfoLbl.Text := T.InfoLong;
  T.Hint := Format('%s'#13#10'%d x %d pixels, %s', [T.Entry.Name, Entry.W, Entry.H,
    FileSizeText(T.Entry.Size)]);
  Inc(FLoadedCount);
end;

procedure TBrowserView.TimerTick(Sender: TObject);
var
  T: TThumbTile;
  Start: Cardinal;
  N: Integer;
begin
  Start := TThread.GetTickCount;
  N := 0;
  repeat
    T := NextTileToLoad;
    if T = nil then
    begin
      FTimer.Enabled := False;
      Break;
    end;
    LoadTile(T);
    Inc(N);
  until (N >= 4) or (TThread.GetTickCount - Start > 40);
  UpdateStatus;
end;

procedure TBrowserView.PathKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char;
  Shift: TShiftState);
begin
  if Key = vkReturn then
  begin
    Key := 0;
    Navigate(FPath.Text);
  end;
end;

procedure TBrowserView.FilterKeyDown(Sender: TObject; var Key: Word; var KeyChar: Char;
  Shift: TShiftState);
begin
  if Key = vkReturn then
  begin
    Key := 0;
    ReloadFolder;
  end;
end;

procedure TBrowserView.BrowseClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := FFolder;
  if SelectDirectory('Choose a folder', '', Dir) then Navigate(Dir);
end;

procedure TBrowserView.UpClick(Sender: TObject);
var
  P: string;
begin
  if FFolder = '' then Exit;
  P := ExtractFileDir(ExcludeTrailingPathDelimiter(FFolder));
  if (P <> '') and not SameText(P, FFolder) then Navigate(P);
end;

procedure TBrowserView.RefreshClick(Sender: TObject);
begin
  ReloadFolder;
end;

procedure TBrowserView.BatchClick(Sender: TObject);
begin
  ShowBatchDialog(FHost, FFolder);
end;

procedure TBrowserView.SortChange(Sender: TObject);
begin
  if FLoadingSettings or (FFolder = '') then Exit;
  ReloadFolder;
  SaveSettings;
end;

procedure TBrowserView.SizeChange(Sender: TObject);
begin
  if FLoadingSettings then Exit;
  LayoutTiles;
  SaveSettings;
end;

procedure TBrowserView.ScrollResize(Sender: TObject);
begin
  LayoutTiles;
end;

procedure TBrowserView.SelectTile(T: TThumbTile);
begin
  if FSelected <> nil then
  begin
    FSelected.Fill.Color := TAlphaColorRec.Null;
    FSelected.Stroke.Color := $FFD0D0D0;
  end;
  FSelected := T;
  if T <> nil then
  begin
    T.Fill.Color := $FFD6E6FA;
    T.Stroke.Color := $FF3C78D8;
  end;
  UpdateStatus;
end;

procedure TBrowserView.TileClick(Sender: TObject);
begin
  if Sender is TThumbTile then SelectTile(TThumbTile(Sender));
end;

procedure TBrowserView.TileDblClick(Sender: TObject);
var
  T: TThumbTile;
  P: string;
begin
  if not (Sender is TThumbTile) then Exit;
  T := TThumbTile(Sender);
  P := T.Entry.Path;
  if T.Entry.IsDir then
  begin
    (* navigating frees the tile: do it after this event returns *)
    TThread.ForceQueue(nil,
      procedure
      begin
        Navigate(P);
      end);
    Exit;
  end;
  if FHost = nil then Exit;
  try
    FHost.OpenFile(P);
    FHost.SetStatus('Opened ' + ExtractFileName(P));
  except
    on E: Exception do FHost.SetStatus('Could not open ' + ExtractFileName(P) + ': ' + E.Message);
  end;
end;

(* ====================================================================== *)
(* TBatchDialog                                                           *)
(* ====================================================================== *)

const
  KindOrder: array[0..10] of TBatchStepKind = (bsResize, bsCanvas, bsRotate, bsFlip,
    bsEffect, bsAutoLevels, bsGrayscale, bsFrame, bsMacro, bsConvert, bsRename);
  AnchorCaptions: array[0..8] of string = ('Top left', 'Top', 'Top right', 'Left', 'Centre',
    'Right', 'Bottom left', 'Bottom', 'Bottom right');

constructor TBatchDialog.CreateDlg(AHost: TFPHost; const Folder: string);
var
  JobFile: string;
  S: TBatchStep;
  I: Integer;
  E: string;
begin
  inherited CreateNew(nil);
  FHost := AHost;
  FJob := TBatchJob.Create;
  FFormats := TStringList.Create;
  (* every format we can write: engine formats + FMX codecs, from the save filter *)
  for I := 1 to 64 do
  begin
    E := ExtFromFilter(SaveFilter, I);
    if (E <> '') and (FFormats.IndexOf(E) < 0) then FFormats.Add(E);
  end;
  if FFormats.IndexOf('.png') < 0 then FFormats.Insert(0, '.png');
  if FFormats.IndexOf('.jpg') < 0 then FFormats.Insert(1, '.jpg');

  Caption := 'Batch Convert';
  BorderStyle := TFmxFormBorderStyle.Single;
  BorderIcons := [TBorderIcon.biSystemMenu];
  Position := TFormPosition.MainFormCenter;
  ClientWidth := 930;
  ClientHeight := 650;
  OnCloseQuery := FormCloseQuery;

  FRebuild := TTimer.Create(Self);
  FRebuild.Enabled := False;
  FRebuild.Interval := 1;
  FRebuild.OnTimer := RebuildTick;

  BuildUI;

  JobFile := GetEnvironmentVariable('FPB_JOB');
  if (JobFile = '') or not FileExists(JobFile) then JobFile := LastJobFile;
  if (JobFile <> '') and FileExists(JobFile) then
    try
      FJob.LoadFromFile(JobFile);
      Log('Loaded job ' + ExtractFileName(JobFile));
    except
      on Ex: Exception do
      begin
        FJob.Clear;
        Log('Could not load ' + JobFile + ': ' + Ex.Message);
      end;
    end;
  if FJob.StepCount = 0 then
  begin
    S := FJob.AddStep(bsResize);
    S.ResizeMode := rmFit;
    S.Width := 1024;
    S.Height := 1024;
    S.NoEnlarge := True;
    S := FJob.AddStep(bsConvert);
    S.Ext := '.jpg';
    S.Quality := 85;
  end;
  if (Folder <> '') and DirectoryExists(Folder) then
  begin
    (* follow the browser's folder; move a default output folder along with it *)
    if (FJob.OutputDir = '') or SameText(ExcludeTrailingPathDelimiter(FJob.OutputDir),
      IncludeTrailingPathDelimiter(FJob.Folder) + 'converted') then
      FJob.OutputDir := IncludeTrailingPathDelimiter(Folder) + 'converted';
    FJob.UseFolder := True;
    FJob.Folder := Folder;
  end;
  JobToUI;
end;

destructor TBatchDialog.Destroy;
begin
  FJob.Free;
  FFormats.Free;
  inherited;
end;

function TBatchDialog.LastJobFile: string;
begin
  Result := '';
  if FHost <> nil then
    Result := IncludeTrailingPathDelimiter(FHost.SettingsDir) + 'last' + BatchJobExt;
end;

function TBatchDialog.AddLabel(Parent: TFmxObject; const AText: string; X, Y, W: Single): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Parent;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := AText;
end;

function TBatchDialog.AddButton(Parent: TFmxObject; const AText: string; X, Y, W: Single;
  AClick: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Parent;
  Result.SetBounds(X, Y, W, 26);
  Result.Text := AText;
  Result.OnClick := AClick;
end;

function TBatchDialog.AddEdit(Parent: TFmxObject; X, Y, W: Single; const AText: string): TEdit;
begin
  Result := TEdit.Create(Self);
  Result.Parent := Parent;
  Result.SetBounds(X, Y, W, 24);
  Result.Text := AText;
end;

function TBatchDialog.AddSpin(Parent: TFmxObject; X, Y, W: Single; AMin, AMax, AValue: Double;
  Digits: Integer): TSpinBox;
begin
  Result := TSpinBox.Create(Self);
  Result.Parent := Parent;
  Result.SetBounds(X, Y, W, 24);
  Result.DecimalDigits := Digits;
  if Digits > 0 then Result.Increment := Power(10, -Digits) * 10 else Result.Increment := 1;
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Value := AValue;
  Result.OnChange := EditorChange;
end;

function TBatchDialog.AddCombo(Parent: TFmxObject; X, Y, W: Single; const Items: array of string;
  Index: Integer): TComboBox;
var
  I: Integer;
begin
  Result := TComboBox.Create(Self);
  Result.Parent := Parent;
  Result.SetBounds(X, Y, W, 24);
  for I := 0 to High(Items) do Result.Items.Add(Items[I]);
  if (Index >= 0) and (Index < Result.Items.Count) then Result.ItemIndex := Index;
end;

function TBatchDialog.AddCheck(Parent: TFmxObject; const AText: string; X, Y, W: Single;
  Checked: Boolean): TCheckBox;
begin
  Result := TCheckBox.Create(Self);
  Result.Parent := Parent;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := AText;
  Result.IsChecked := Checked;
end;

function TBatchDialog.AddGroup(const AText: string; X, Y, W, H: Single): TGroupBox;
begin
  Result := TGroupBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, H);
  Result.Text := AText;
end;

procedure TBatchDialog.BuildUI;
var
  G: TGroupBox;
  I: Integer;
  Names: array of string;
  L: TLabel;
begin
  (* ---- sources ---- *)
  G := AddGroup('Sources', 10, 8, 290, 412);
  FUseFolder := TRadioButton.Create(Self);
  FUseFolder.Parent := G;
  FUseFolder.GroupName := 'fpbatchsrc';
  FUseFolder.SetBounds(10, 22, 200, 22);
  FUseFolder.Text := 'All images in a folder';
  FUseFolder.OnChange := SrcModeChange;
  FSrcFolder := AddEdit(G, 10, 48, 230, '');
  AddButton(G, '...', 245, 47, 34, BrowseSrcClick);
  AddLabel(G, 'Mask', 10, 78, 40);
  FMask := AddEdit(G, 50, 77, 229, '');
  FMask.TextPrompt := 'e.g. *.jpg;*.png (empty = all)';
  FRecurse := AddCheck(G, 'Include subfolders', 10, 106, 200, False);

  FUseFiles := TRadioButton.Create(Self);
  FUseFiles.Parent := G;
  FUseFiles.GroupName := 'fpbatchsrc';
  FUseFiles.SetBounds(10, 140, 200, 22);
  FUseFiles.Text := 'These files';
  FUseFiles.OnChange := SrcModeChange;
  FFileList := TListBox.Create(Self);
  FFileList.Parent := G;
  FFileList.SetBounds(10, 166, 270, 200);
  FFileList.MultiSelectStyle := TMultiSelectStyle.Extended;
  AddButton(G, 'Add...', 10, 374, 84, AddFilesClick);
  AddButton(G, 'Remove', 98, 374, 84, RemoveFileClick);
  AddButton(G, 'Clear', 186, 374, 84, ClearFilesClick);

  (* ---- steps ---- *)
  G := AddGroup('Steps (applied top to bottom)', 310, 8, 340, 412);
  SetLength(Names, Length(KindOrder));
  for I := 0 to High(KindOrder) do Names[I] := StepKindCaption(KindOrder[I]);
  FAddKind := AddCombo(G, 10, 22, 210, Names, 0);
  FAddKind.DropDownCount := Length(KindOrder);
  AddButton(G, 'Add Step', 226, 21, 104, AddStepClick);
  FStepList := TListBox.Create(Self);
  FStepList.Parent := G;
  FStepList.SetBounds(10, 52, 320, 140);
  FStepList.OnChange := StepSelect;
  AddButton(G, 'Remove', 10, 198, 72, RemoveStepClick);
  AddButton(G, 'Up', 86, 198, 52, UpStepClick);
  AddButton(G, 'Down', 142, 198, 52, DownStepClick);
  FStepOn := AddCheck(G, 'Enabled', 206, 200, 110, True);
  FStepOn.OnChange := StepOnChange;
  L := AddLabel(G, 'Step settings', 10, 228, 200);
  SetLabelFont(L, 12, $FF3C5A8C);
  FEditor := TLayout.Create(Self);
  FEditor.Parent := G;
  FEditor.SetBounds(10, 252, 320, 152);

  (* ---- output ---- *)
  G := AddGroup('Output', 660, 8, 260, 412);
  AddLabel(G, 'Output folder', 10, 20, 200);
  FOutDir := AddEdit(G, 10, 42, 200, '');
  FOutDir.TextPrompt := 'empty = next to each source';
  AddButton(G, '...', 214, 41, 34, BrowseOutClick);
  AddLabel(G, 'If the output file exists', 10, 74, 220);
  FExisting := AddCombo(G, 10, 96, 238, ['Save under a new name', 'Overwrite it', 'Skip the file'], 0);
  L := AddLabel(G, 'The file format comes from a Convert Format step; without one each file keeps its own format. Rename tokens: {name} {n} {n:3} {w} {h} {ext}.',
    10, 128, 238);
  L.Height := 80;
  L.TextSettings.WordWrap := True;
  L.TextSettings.VertAlign := TTextAlign.Leading;
  SetLabelFont(L, 11, $FF505050);
  FLoadBtn := AddButton(G, 'Load Job...', 10, 222, 116, LoadJobClick);
  FSaveBtn := AddButton(G, 'Save Job...', 132, 222, 116, SaveJobClick);
  FPreviewBtn := AddButton(G, 'Preview Names', 10, 262, 238, PreviewClick);
  FRunBtn := AddButton(G, 'Run', 10, 300, 238, RunClick);
  FRunBtn.Height := 34;
  FCloseBtn := AddButton(G, 'Close', 10, 372, 238, CloseClick);

  (* ---- progress + log ---- *)
  FProgLabel := AddLabel(Self, 'Ready', 10, 426, 910);
  FProgress := TProgressBar.Create(Self);
  FProgress.Parent := Self;
  FProgress.SetBounds(10, 450, 910, 14);
  FProgress.Min := 0;
  FProgress.Max := 1;
  FLog := TMemo.Create(Self);
  FLog.Parent := Self;
  FLog.SetBounds(10, 470, 910, 170);
  FLog.ReadOnly := True;
  FLog.TextSettings.WordWrap := False;
end;

procedure TBatchDialog.JobToUI;
var
  I: Integer;
begin
  FBuilding := True;
  try
    FUseFolder.IsChecked := FJob.UseFolder;
    FUseFiles.IsChecked := not FJob.UseFolder;
    FSrcFolder.Text := FJob.Folder;
    FMask.Text := FJob.Mask;
    FRecurse.IsChecked := FJob.Recurse;
    FFileList.Clear;
    for I := 0 to FJob.Files.Count - 1 do FFileList.Items.Add(FJob.Files[I]);
    FOutDir.Text := FJob.OutputDir;
    FExisting.ItemIndex := Ord(FJob.Existing);
  finally
    FBuilding := False;
  end;
  SrcModeChange(nil);
  FillStepList;
  if FStepList.Count > 0 then FStepList.ItemIndex := 0;
  BuildEditor;
end;

procedure TBatchDialog.UIToJob;
var
  I: Integer;
begin
  FJob.UseFolder := FUseFolder.IsChecked;
  FJob.Folder := Trim(FSrcFolder.Text);
  FJob.Mask := Trim(FMask.Text);
  FJob.Recurse := FRecurse.IsChecked;
  FJob.Files.Clear;
  for I := 0 to FFileList.Count - 1 do FJob.Files.Add(FFileList.Items[I]);
  FJob.OutputDir := Trim(FOutDir.Text);
  FJob.Existing := TBatchExisting(EnsureRange(FExisting.ItemIndex, 0, Ord(High(TBatchExisting))));
end;

procedure TBatchDialog.FillStepList;
var
  I, Sel: Integer;
begin
  Sel := FStepList.ItemIndex;
  FStepList.BeginUpdate;
  try
    FStepList.Clear;
    for I := 0 to FJob.StepCount - 1 do
      FStepList.Items.Add(Format('%d. %s', [I + 1, FJob[I].Describe]));
  finally
    FStepList.EndUpdate;
  end;
  if Sel >= FStepList.Count then Sel := FStepList.Count - 1;
  FBuilding := True;
  try
    FStepList.ItemIndex := Sel;
  finally
    FBuilding := False;
  end;
end;

function TBatchDialog.CurStep: TBatchStep;
var
  I: Integer;
begin
  I := FStepList.ItemIndex;
  if (I >= 0) and (I < FJob.StepCount) then Result := FJob[I] else Result := nil;
end;

procedure TBatchDialog.ClearEditorRefs;
var
  I: Integer;
begin
  EdMode := nil; EdAnchor := nil; EdAngle := nil; EdFlip := nil; EdEffect := nil; EdFormat := nil;
  EdW := nil; EdH := nil; EdPct := nil; EdSize := nil; EdQuality := nil; EdStart := nil;
  for I := 0 to 2 do EdP[I] := nil;
  EdKeep := nil; EdNoEnlarge := nil; EdRelative := nil;
  EdColor := nil; EdPattern := nil; EdExample := nil;
  EdMacro := nil;
end;

procedure TBatchDialog.BuildEditor;
var
  S: TBatchStep;
  I, Idx: Integer;
  Info: TFilterInfo;
  Names: array of string;
  Y: Single;

  procedure AddColor(X, Yc: Single; const C: TPixel);
  begin
    EdColor := TComboColorBox.Create(Self);
    EdColor.Parent := FEditor;
    EdColor.SetBounds(X, Yc, 120, 24);
    EdColor.Color := PixelToAlphaColor(C);
    EdColor.OnChange := EditorChange;
  end;

begin
  FBuilding := True;
  try
    FEditor.DeleteChildren;
    ClearEditorRefs;
    S := CurStep;
    FStepOn.Enabled := S <> nil;
    if S = nil then
    begin
      AddLabel(FEditor, 'Add a step, then select it to edit it.', 0, 0, 300);
      Exit;
    end;
    FStepOn.IsChecked := S.Enabled;
    case S.Kind of
      bsResize:
        begin
          AddLabel(FEditor, 'Mode', 0, 2, 60);
          EdMode := AddCombo(FEditor, 70, 0, 200, ['Fit within', 'Percent', 'Exact size'], Ord(S.ResizeMode));
          EdMode.OnChange := ModeChange;
          AddLabel(FEditor, 'Width', 0, 32, 60);
          EdW := AddSpin(FEditor, 70, 30, 80, 0, MaxImageDim, S.Width);
          AddLabel(FEditor, 'Height', 162, 32, 50);
          EdH := AddSpin(FEditor, 214, 30, 80, 0, MaxImageDim, S.Height);
          AddLabel(FEditor, 'Percent', 0, 62, 60);
          EdPct := AddSpin(FEditor, 70, 60, 80, 1, 1000, S.Percent, 1);
          EdKeep := AddCheck(FEditor, 'Keep aspect (pad)', 162, 62, 150, S.KeepAspect);
          EdKeep.OnChange := EditorChange;
          EdNoEnlarge := AddCheck(FEditor, 'Never enlarge', 0, 92, 150, S.NoEnlarge);
          EdNoEnlarge.OnChange := EditorChange;
          AddLabel(FEditor, 'Pad', 162, 92, 40);
          AddColor(200, 90, S.Color);
          AddLabel(FEditor, 'Width or height 0 = from the aspect ratio.', 0, 122, 310);
        end;
      bsCanvas:
        begin
          EdRelative := AddCheck(FEditor, 'Add to the current size', 0, 0, 220, S.Relative);
          EdRelative.OnChange := EditorChange;
          AddLabel(FEditor, 'Width', 0, 32, 60);
          EdW := AddSpin(FEditor, 70, 30, 80, -MaxImageDim, MaxImageDim, S.Width);
          AddLabel(FEditor, 'Height', 162, 32, 50);
          EdH := AddSpin(FEditor, 214, 30, 80, -MaxImageDim, MaxImageDim, S.Height);
          AddLabel(FEditor, 'Anchor', 0, 62, 60);
          EdAnchor := AddCombo(FEditor, 70, 60, 140, AnchorCaptions, S.Anchor);
          EdAnchor.OnChange := EditorChange;
          AddLabel(FEditor, 'Fill', 0, 92, 60);
          AddColor(70, 90, S.Color);
        end;
      bsRotate:
        begin
          AddLabel(FEditor, 'Angle', 0, 2, 60);
          EdAngle := AddCombo(FEditor, 70, 0, 200, ['90'#176' clockwise', '180'#176,
            '90'#176' counter-clockwise'], Max(0, (S.Angle div 90) - 1));
          EdAngle.OnChange := EditorChange;
        end;
      bsFlip:
        begin
          AddLabel(FEditor, 'Direction', 0, 2, 60);
          EdFlip := AddCombo(FEditor, 70, 0, 200, ['Horizontal (mirror)', 'Vertical'], Ord(S.Vertical));
          EdFlip.OnChange := EditorChange;
        end;
      bsEffect:
        begin
          SetLength(Names, FilterCount);
          for I := 0 to FilterCount - 1 do Names[I] := FilterInfo(I).Name;
          AddLabel(FEditor, 'Effect', 0, 2, 60);
          Idx := FindFilter(S.EffectName);
          EdEffect := AddCombo(FEditor, 70, 0, 240, Names, Idx);
          EdEffect.DropDownCount := 20;
          EdEffect.OnChange := EffectChange;
          Y := 30;
          if Idx >= 0 then
          begin
            Info := FilterInfo(Idx);
            for I := 0 to Info.ParamCount - 1 do
            begin
              AddLabel(FEditor, Info.Params[I].Name, 0, Y + 2, 150);
              if Frac(Info.Params[I].MinValue) + Frac(Info.Params[I].MaxValue) +
                Frac(Info.Params[I].DefValue) <> 0 then
                EdP[I] := AddSpin(FEditor, 160, Y, 100, Info.Params[I].MinValue,
                  Info.Params[I].MaxValue, S.Params[I], 2)
              else
                EdP[I] := AddSpin(FEditor, 160, Y, 100, Info.Params[I].MinValue,
                  Info.Params[I].MaxValue, S.Params[I], 1);
              Y := Y + 28;
            end;
            if Info.ParamCount = 0 then
            begin
              AddLabel(FEditor, 'This effect has no settings.', 0, Y + 2, 300);
              Y := Y + 28;
            end;
            if Info.UsesColor then
            begin
              AddLabel(FEditor, 'Colour', 0, Y + 2, 60);
              AddColor(160, Y, S.Color);
            end;
          end;
        end;
      bsAutoLevels:
        AddLabel(FEditor, 'Stretches the tonal range of each image. No settings.', 0, 0, 320);
      bsGrayscale:
        AddLabel(FEditor, 'Converts each image to shades of grey. No settings.', 0, 0, 320);
      bsFrame:
        begin
          AddLabel(FEditor, 'Border', 0, 2, 60);
          EdSize := AddSpin(FEditor, 70, 0, 80, 0, 2000, S.Size);
          AddLabel(FEditor, 'px', 156, 2, 30);
          AddLabel(FEditor, 'Colour', 0, 32, 60);
          AddColor(70, 30, S.Color);
        end;
      bsConvert:
        begin
          AddLabel(FEditor, 'Format', 0, 2, 60);
          SetLength(Names, FFormats.Count);
          for I := 0 to FFormats.Count - 1 do
            Names[I] := UpperCase(Copy(FFormats[I], 2, MaxInt)) + '  (' + FFormats[I] + ')';
          EdFormat := AddCombo(FEditor, 70, 0, 200, Names, FFormats.IndexOf(S.Ext));
          EdFormat.OnChange := EditorChange;
          AddLabel(FEditor, 'Quality', 0, 32, 60);
          EdQuality := AddSpin(FEditor, 70, 30, 80, 1, 100, S.Quality);
          AddLabel(FEditor, '(JPEG only)', 156, 32, 120);
        end;
      bsRename:
        begin
          AddLabel(FEditor, 'Pattern', 0, 2, 60);
          EdPattern := AddEdit(FEditor, 70, 0, 240, S.Pattern);
          EdPattern.OnChangeTracking := EditorChange;
          AddLabel(FEditor, 'Start at', 0, 32, 60);
          EdStart := AddSpin(FEditor, 70, 30, 80, 0, 999999, S.StartNumber);
          AddLabel(FEditor, '{name} {n} {n:3} {w} {h} {ext}', 0, 62, 310);
          EdExample := AddLabel(FEditor, '', 0, 88, 310);
          SetLabelFont(EdExample, 11, $FF2060A0);
        end;
      bsMacro:
        begin
          AddLabel(FEditor, 'Macro', 0, 2, 60);
          EdMacro := AddEdit(FEditor, 70, 0, 240, S.MacroFile);
          EdMacro.OnChangeTracking := EditorChange;
          AddButton(FEditor, 'Choose...', 70, 30, 100, MacroBrowseClick);
          AddButton(FEditor, 'Manage...', 176, 30, 100, MacroManageClick);
          AddLabel(FEditor, 'Plays a recorded macro (Macro > Record...) on each', 0, 66, 320);
          AddLabel(FEditor, 'image before it is saved. Its Export steps write', 0, 86, 320);
          AddLabel(FEditor, 'extra files; {name} there is the source name.', 0, 106, 320);
        end;
    end;
  finally
    FBuilding := False;
  end;
  UpdateEditorEnabled;
  UpdateExample;
end;

procedure TBatchDialog.UpdateEditorEnabled;
var
  S: TBatchStep;
begin
  S := CurStep;
  if (S = nil) or (S.Kind <> bsResize) or (EdMode = nil) then Exit;
  EdPct.Enabled := S.ResizeMode = rmPercent;
  EdW.Enabled := S.ResizeMode <> rmPercent;
  EdH.Enabled := S.ResizeMode <> rmPercent;
  EdKeep.Enabled := S.ResizeMode = rmExact;
  if EdColor <> nil then EdColor.Enabled := (S.ResizeMode = rmExact) and S.KeepAspect;
end;

procedure TBatchDialog.UpdateExample;
var
  S: TBatchStep;
begin
  S := CurStep;
  if (S = nil) or (EdExample = nil) then Exit;
  EdExample.Text := 'Example: ' + ExpandRenamePattern(S.Pattern, 'holiday', S.StartNumber,
    800, 600, '.jpg') + '.png';
end;

procedure TBatchDialog.EditorChange(Sender: TObject);
var
  S: TBatchStep;
  I: Integer;
begin
  if FBuilding then Exit;
  S := CurStep;
  if S = nil then Exit;
  if EdMode <> nil then S.ResizeMode := TBatchResizeMode(EnsureRange(EdMode.ItemIndex, 0, 2));
  if EdW <> nil then S.Width := Round(EdW.Value);
  if EdH <> nil then S.Height := Round(EdH.Value);
  if EdPct <> nil then S.Percent := EdPct.Value;
  if EdKeep <> nil then S.KeepAspect := EdKeep.IsChecked;
  if EdNoEnlarge <> nil then S.NoEnlarge := EdNoEnlarge.IsChecked;
  if EdRelative <> nil then S.Relative := EdRelative.IsChecked;
  if EdAnchor <> nil then S.Anchor := EnsureRange(EdAnchor.ItemIndex, 0, 8);
  if EdColor <> nil then S.Color := AlphaColorToPx(EdColor.Color);
  if EdAngle <> nil then S.Angle := (EnsureRange(EdAngle.ItemIndex, 0, 2) + 1) * 90;
  if EdFlip <> nil then S.Vertical := EdFlip.ItemIndex = 1;
  for I := 0 to 2 do
    if EdP[I] <> nil then S.Params[I] := EdP[I].Value;
  if EdSize <> nil then S.Size := Round(EdSize.Value);
  if (EdFormat <> nil) and (EdFormat.ItemIndex >= 0) then S.Ext := FFormats[EdFormat.ItemIndex];
  if EdQuality <> nil then S.Quality := Round(EdQuality.Value);
  if EdPattern <> nil then S.Pattern := EdPattern.Text;
  if EdMacro <> nil then S.MacroFile := Trim(EdMacro.Text);
  if EdStart <> nil then S.StartNumber := Round(EdStart.Value);
  I := FStepList.ItemIndex;
  if (I >= 0) and (I < FStepList.Count) then
    FStepList.ListItems[I].Text := Format('%d. %s', [I + 1, S.Describe]);
  UpdateEditorEnabled;
  UpdateExample;
end;

procedure TBatchDialog.MacroBrowseClick(Sender: TObject);
var
  S: TBatchStep;
  FN: string;
begin
  S := CurStep;
  if (S = nil) or (EdMacro = nil) or (FHost = nil) then Exit;
  FN := S.MacroFile;
  if not DlgPickMacro(FHost, FN) then Exit;
  EdMacro.Text := FN;
  EditorChange(Sender);
end;

procedure TBatchDialog.MacroManageClick(Sender: TObject);
begin
  if FHost <> nil then CmdMacroManage(FHost);
end;

procedure TBatchDialog.ModeChange(Sender: TObject);
begin
  EditorChange(Sender);
end;

procedure TBatchDialog.EffectChange(Sender: TObject);
var
  S: TBatchStep;
begin
  if FBuilding then Exit;
  S := CurStep;
  if (S = nil) or (EdEffect = nil) or (EdEffect.ItemIndex < 0) then Exit;
  S.EffectName := FilterInfo(EdEffect.ItemIndex).Name;
  S.SetEffectDefaults;
  FStepList.ListItems[FStepList.ItemIndex].Text :=
    Format('%d. %s', [FStepList.ItemIndex + 1, S.Describe]);
  (* the parameter rows change: rebuild once this event has returned *)
  FRebuild.Enabled := True;
end;

procedure TBatchDialog.RebuildTick(Sender: TObject);
begin
  FRebuild.Enabled := False;
  BuildEditor;
end;

procedure TBatchDialog.StepSelect(Sender: TObject);
begin
  if FBuilding then Exit;
  FRebuild.Enabled := True;
end;

procedure TBatchDialog.StepOnChange(Sender: TObject);
var
  S: TBatchStep;
begin
  if FBuilding then Exit;
  S := CurStep;
  if S = nil then Exit;
  S.Enabled := FStepOn.IsChecked;
  FStepList.ListItems[FStepList.ItemIndex].Text :=
    Format('%d. %s', [FStepList.ItemIndex + 1, S.Describe]);
end;

procedure TBatchDialog.AddStepClick(Sender: TObject);
var
  K: TBatchStepKind;
  S: TBatchStep;
  I: Integer;
begin
  K := KindOrder[EnsureRange(FAddKind.ItemIndex, 0, High(KindOrder))];
  S := TBatchStep.Create(K);
  if K = bsRename then S.Pattern := '{name}_{n:3}';
  (* insert after the selection, but keep Convert / Rename-style settings anywhere *)
  I := FStepList.ItemIndex;
  FJob.AddStep(S);
  if (I >= 0) and (I < FJob.StepCount - 2) then
  begin
    FJob.MoveStep(FJob.StepCount - 1, I + 1);
    I := I + 1;
  end
  else
    I := FJob.StepCount - 1;
  FillStepList;
  FBuilding := True;
  try
    FStepList.ItemIndex := I;
  finally
    FBuilding := False;
  end;
  BuildEditor;
end;

procedure TBatchDialog.RemoveStepClick(Sender: TObject);
var
  I: Integer;
begin
  I := FStepList.ItemIndex;
  if I < 0 then Exit;
  FJob.DeleteStep(I);
  FillStepList;
  FBuilding := True;
  try
    FStepList.ItemIndex := Min(I, FJob.StepCount - 1);
  finally
    FBuilding := False;
  end;
  BuildEditor;
end;

procedure TBatchDialog.UpStepClick(Sender: TObject);
var
  I: Integer;
begin
  I := FStepList.ItemIndex;
  if I < 1 then Exit;
  FJob.MoveStep(I, I - 1);
  FillStepList;
  FBuilding := True;
  try
    FStepList.ItemIndex := I - 1;
  finally
    FBuilding := False;
  end;
end;

procedure TBatchDialog.DownStepClick(Sender: TObject);
var
  I: Integer;
begin
  I := FStepList.ItemIndex;
  if (I < 0) or (I >= FJob.StepCount - 1) then Exit;
  FJob.MoveStep(I, I + 1);
  FillStepList;
  FBuilding := True;
  try
    FStepList.ItemIndex := I + 1;
  finally
    FBuilding := False;
  end;
end;

procedure TBatchDialog.SrcModeChange(Sender: TObject);
begin
  FSrcFolder.Enabled := FUseFolder.IsChecked;
  FMask.Enabled := FUseFolder.IsChecked;
  FRecurse.Enabled := FUseFolder.IsChecked;
  FFileList.Enabled := FUseFiles.IsChecked;
end;

procedure TBatchDialog.BrowseSrcClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := FSrcFolder.Text;
  if SelectDirectory('Source folder', '', Dir) then
  begin
    FSrcFolder.Text := Dir;
    FUseFolder.IsChecked := True;
  end;
end;

procedure TBatchDialog.AddFilesClick(Sender: TObject);
var
  D: TOpenDialog;
  I: Integer;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Title := 'Add images';
    D.Filter := OpenFilter;
    D.Options := D.Options + [TOpenOption.ofAllowMultiSelect, TOpenOption.ofFileMustExist];
    if D.Execute then
    begin
      for I := 0 to D.Files.Count - 1 do
        if FFileList.Items.IndexOf(D.Files[I]) < 0 then FFileList.Items.Add(D.Files[I]);
      FUseFiles.IsChecked := True;
    end;
  finally
    D.Free;
  end;
end;

procedure TBatchDialog.RemoveFileClick(Sender: TObject);
var
  I: Integer;
begin
  for I := FFileList.Count - 1 downto 0 do
    if FFileList.ListItems[I].IsSelected then FFileList.Items.Delete(I);
end;

procedure TBatchDialog.ClearFilesClick(Sender: TObject);
begin
  FFileList.Clear;
end;

procedure TBatchDialog.BrowseOutClick(Sender: TObject);
var
  Dir: string;
begin
  Dir := FOutDir.Text;
  if SelectDirectory('Output folder', '', Dir) then FOutDir.Text := Dir;
end;

procedure TBatchDialog.LoadJobClick(Sender: TObject);
var
  D: TOpenDialog;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Title := 'Load batch job';
    D.Filter := 'FMXPaint batch job (*' + BatchJobExt + ')|*' + BatchJobExt + '|All files (*.*)|*.*';
    if D.Execute then
      try
        FJob.LoadFromFile(D.FileName);
        JobToUI;
        Log('Loaded job ' + D.FileName);
      except
        on E: Exception do Log('Could not load ' + D.FileName + ': ' + E.Message);
      end;
  finally
    D.Free;
  end;
end;

procedure TBatchDialog.SaveJobClick(Sender: TObject);
var
  D: TSaveDialog;
  FN: string;
begin
  D := TSaveDialog.Create(nil);
  try
    D.Title := 'Save batch job';
    D.Filter := 'FMXPaint batch job (*' + BatchJobExt + ')|*' + BatchJobExt;
    D.DefaultExt := Copy(BatchJobExt, 2, MaxInt);
    D.Options := D.Options + [TOpenOption.ofOverwritePrompt];
    if D.Execute then
    begin
      FN := D.FileName;
      if ExtractFileExt(FN) = '' then FN := FN + BatchJobExt;
      UIToJob;
      try
        FJob.SaveToFile(FN);
        Log('Saved job ' + FN);
      except
        on E: Exception do Log('Could not save ' + FN + ': ' + E.Message);
      end;
    end;
  finally
    D.Free;
  end;
end;

procedure TBatchDialog.Log(const S: string);
begin
  FLog.Lines.Add(S);
  FLog.GoToTextEnd;
end;

procedure TBatchDialog.SetRunning(Value: Boolean);
begin
  FRunning := Value;
  FPreviewBtn.Enabled := not Value;
  FCloseBtn.Enabled := not Value;
  FLoadBtn.Enabled := not Value;
  FSaveBtn.Enabled := not Value;
  if Value then FRunBtn.Text := 'Stop' else FRunBtn.Text := 'Run';
end;

procedure TBatchDialog.RunClick(Sender: TObject);
begin
  if FRunning then
  begin
    FCancelReq := True;
    if FRunner <> nil then FRunner.Cancel;
    Exit;
  end;
  DoRun(False);
end;

procedure TBatchDialog.PreviewClick(Sender: TObject);
begin
  if not FRunning then DoRun(True);
end;

procedure TBatchDialog.CloseClick(Sender: TObject);
begin
  if not FRunning then ModalResult := mrClose;
end;

procedure TBatchDialog.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  if FRunning then
  begin
    FCancelReq := True;
    if FRunner <> nil then FRunner.Cancel;
    CanClose := False;
    Exit;
  end;
  CanClose := True;
  UIToJob;
  if LastJobFile <> '' then
    try
      ForceDirectories(ExtractFilePath(LastJobFile));
      FJob.SaveToFile(LastJobFile);
    except
      (* remembering the last job is a convenience only *)
    end;
end;

procedure TBatchDialog.RunProgress(Sender: TObject; Index, Count: Integer;
  const FileName: string; var Cancel: Boolean);
begin
  FProgress.Max := Max(1, Count);
  FProgress.Value := Index;
  if FileName <> '' then
    FProgLabel.Text := Format('%d of %d: %s', [Index + 1, Count, ExtractFileName(FileName)]);
  Application.ProcessMessages;
  if FCancelReq then Cancel := True;
end;

procedure TBatchDialog.RunFileDone(Sender: TObject; Res: TBatchFileResult);
var
  S: string;
begin
  case Res.Status of
    bfOK:
      S := Format('[ok] %s  ->  %s  (%d x %d)', [ExtractFileName(Res.Source),
        ExtractFileName(Res.Dest), Res.Width, Res.Height]);
    bfSkipped:
      S := Format('[skipped] %s: %s', [ExtractFileName(Res.Source), Res.Message]);
  else
    S := Format('[FAILED] %s: %s', [ExtractFileName(Res.Source), Res.Message]);
  end;
  Log(S);
end;

procedure TBatchDialog.DoRun(Dry: Boolean);
var
  Src: TStringList;
  T0: TDateTime;
  Done: Integer;
  OutDir: string;
begin
  UIToJob;
  if FJob.UseFolder and ((FJob.Folder = '') or not DirectoryExists(FJob.Folder)) then
  begin
    Log('Choose an existing source folder first.');
    Exit;
  end;
  Src := TStringList.Create;
  try
    FJob.CollectSources(Src, FmxLoadExts);
    if Src.Count = 0 then
    begin
      Log('No images found in the sources.');
      Exit;
    end;
  finally
    Src.Free;
  end;

  FRunner := TBatchRunner.Create(FJob);
  try
    FRunner.LoadFunc := FmxBatchLoad;
    FRunner.SaveFunc := FmxBatchSave;
    FRunner.ExtraLoadExts := FmxLoadExts;
    FRunner.ExtraSaveExts := FmxSaveExts;
    FRunner.DryRun := Dry;
    FRunner.OnProgress := RunProgress;
    FRunner.OnFileDone := RunFileDone;
    FCancelReq := False;
    if Dry then Log('--- Preview (nothing is written) ---')
    else Log('--- Run ---');
    SetRunning(True);
    T0 := Now;
    try
      Done := FRunner.Run;
    finally
      SetRunning(False);
    end;
    if FRunner.Cancelled then
      Log(Format('Cancelled after %d file(s).', [FRunner.ResultCount]));
    Log(Format('%d done, %d skipped, %d failed in %.1f s', [Done, FRunner.SkipCount,
      FRunner.FailCount, (Now - T0) * 86400]));
    FProgLabel.Text := Format('Finished: %d done, %d skipped, %d failed', [Done,
      FRunner.SkipCount, FRunner.FailCount]);
    FProgress.Value := FProgress.Max;
    if FHost <> nil then
      FHost.SetStatus(Format('Batch: %d done, %d failed', [Done, FRunner.FailCount]));
    (* show new files in the browser when it looks at the output folder *)
    if (not Dry) and (GBrowser <> nil) then
    begin
      OutDir := ExcludeTrailingPathDelimiter(FJob.OutputDir);
      if (OutDir = '') or SameText(OutDir, ExcludeTrailingPathDelimiter(GBrowser.Folder)) then
        GBrowser.ReloadFolder;
    end;
  finally
    FreeAndNil(FRunner);
  end;
end;

(* ====================================================================== *)
(* registration                                                           *)
(* ====================================================================== *)

procedure ShowBatchDialog(Host: TFPHost; const Folder: string);
var
  D: TBatchDialog;
  F: string;
begin
  F := Folder;
  if (F = '') and (GBrowser <> nil) then F := GBrowser.Folder;
  D := TBatchDialog.CreateDlg(Host, F);
  try
    D.ShowModal;
  finally
    D.Free;
  end;
end;

procedure CmdBatch(Host: TFPHost);
begin
  ShowBatchDialog(Host, '');
end;

function MakeBrowserPanel(Host: TFPHost; Parent: TFmxObject): TControl;
var
  V: TBrowserView;
begin
  V := TBrowserView.CreateView(Parent, Host);
  V.Parent := Parent;
  V.Align := TAlignLayout.Client;
  Result := V;
end;

initialization
  GThumbCache := TStringList.Create(True);
  GThumbCache.CaseSensitive := False;
  RegisterCommand('File', '', 'Batch Convert...', 0, fnNone, CmdBatch);
  RegisterPanel('Browser', MakeBrowserPanel);

finalization
  GThumbCache.Free;
  GFolderBmp.Free;

end.
