unit FPImageMap;

(*
  FMXPaint - Web > Image Map Editor... and Web > Slice Image...

  Image Map Editor: shows the composite (zoom to fit), lets the user draw
  rectangle / circle / polygon hotspots, move them and resize them with
  handles, edit link URL, alt text, target and tooltip, make hotspots from
  the document's objects and export the image plus an HTML page.

  Slice Image: place vertical / horizontal cut lines on the composite
  (click to add, drag to move, right-click to delete), then export every
  slice as an image plus a page that reassembles them (HTML table or CSS
  grid).

  Neither dialog changes the document. The hotspot set and the cut lines
  are remembered for the document while the program runs, and the map can
  be saved / loaded as an .fxmap text file.

  Engine: src/ImgWeb.pas.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.Rtti,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Edit,
  FMX.ComboEdit, FMX.ListBox, FMX.Layouts, FMX.SpinBox, FMX.Objects, FMX.Memo,
  FMX.Dialogs, FMX.Platform,
  ImgCore, ImgFile, ImgWeb, FPBridge, FPPlugins;

procedure ShowImageMapEditor(Host: TFPHost);
procedure ShowSliceDialog(Host: TFPHost);

implementation

const
  HandleSize = 7;      (* view pixels *)
  HitTol = 6;          (* view pixels *)

type
  TViewMouseEvent = procedure(Button: TMouseButton; Shift: TShiftState;
    IX, IY: Single) of object;
  TViewMoveEvent = procedure(Shift: TShiftState; IX, IY: Single) of object;
  TViewKeyEvent = procedure(var Key: Word; Shift: TShiftState) of object;
  TViewPaintEvent = procedure(Canvas: TCanvas) of object;

  (* the composite, zoomed to fit, with an overlay painted by the dialog.
     Mouse events are reported in image coordinates. *)
  TWebView = class(TControl)
  private
    FBitmap: TBitmap;
    FImgW, FImgH: Integer;
    FOnDown: TViewMouseEvent;
    FOnUp: TViewMouseEvent;
    FOnMove: TViewMoveEvent;
    FOnKey: TViewKeyEvent;
    FOnOverlay: TViewPaintEvent;
  protected
    procedure Paint; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Single); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure KeyDown(var Key: Word; var KeyChar: System.WideChar; Shift: TShiftState); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure SetImage(Doc: TImgDocument);
    function ImageRect: TRectF;
    function Scale: Single;
    function ToView(X, Y: Single): TPointF;
    function ToImg(X, Y: Single): TPointF;
    property ImgW: Integer read FImgW;
    property ImgH: Integer read FImgH;
    property OnDown: TViewMouseEvent read FOnDown write FOnDown;
    property OnUp: TViewMouseEvent read FOnUp write FOnUp;
    property OnMove: TViewMoveEvent read FOnMove write FOnMove;
    property OnKey: TViewKeyEvent read FOnKey write FOnKey;
    property OnOverlay: TViewPaintEvent read FOnOverlay write FOnOverlay;
  end;

  (* small base for code-built dialogs *)
  TWebDialog = class(TForm)
  protected
    function AddLabel(const AText: string; X, Y, W: Single): TLabel;
    function AddEdit(X, Y, W: Single): TEdit;
    function AddButton(const AText: string; X, Y, W: Single; Click: TNotifyEvent): TButton;
    function AddTool(const AText, Group: string; X, Y, W: Single; ATag: Integer;
      Click: TNotifyEvent): TSpeedButton;
    function AddCombo(X, Y, W: Single; const Items: array of string; Index: Integer): TComboBox;
    function AddMemo(X, Y, W, H: Single): TMemo;
  public
    constructor CreateDlg(const ACaption: string; AWidth, AHeight: Integer);
  end;

  TMapTool = (mtSelect, mtRect, mtCircle, mtPolygon);
  TMapDrag = (mdNone, mdCreate, mdMove, mdHandle);

  TImageMapDlg = class(TWebDialog)
  private
    FHost: TFPHost;
    FDoc: TImgDocument;
    FList: THotspotList;
    FSel: Integer;
    FTool: TMapTool;
    FDrag: TMapDrag;
    FHandle: Integer;
    FStart: TPointF;
    FHover: TPointF;
    FOrig: THotspot;
    FNew: THotspot;
    FUpdating: Boolean;
    FView: TWebView;
    FToolBtns: array[TMapTool] of TSpeedButton;
    FListBox: TListBox;
    FName, FURL, FAlt, FTitle, FMapName: TEdit;
    FTarget: TComboEdit;
    FShapeLbl, FHint, FStatus: TLabel;
    FFormat: TComboBox;
    FQuality: TSpinBox;
    FMemo: TMemo;
    procedure ToolClick(Sender: TObject);
    procedure FromObjectsClick(Sender: TObject);
    procedure DeleteClick(Sender: TObject);
    procedure UpClick(Sender: TObject);
    procedure DownClick(Sender: TObject);
    procedure LoadClick(Sender: TObject);
    procedure SaveClick(Sender: TObject);
    procedure CopyClick(Sender: TObject);
    procedure ExportClick(Sender: TObject);
    procedure CloseClick(Sender: TObject);
    procedure ListChange(Sender: TObject);
    procedure PropChange(Sender: TObject);
    procedure FormatChange(Sender: TObject);
    procedure ViewDown(Button: TMouseButton; Shift: TShiftState; IX, IY: Single);
    procedure ViewMove(Shift: TShiftState; IX, IY: Single);
    procedure ViewUp(Button: TMouseButton; Shift: TShiftState; IX, IY: Single);
    procedure ViewKey(var Key: Word; Shift: TShiftState);
    procedure PaintOverlay(Canvas: TCanvas);
    procedure SetTool(T: TMapTool);
    procedure Select(Index: Integer);
    procedure RebuildList;
    procedure UpdateListItem(Index: Integer);
    procedure UpdateProps;
    procedure UpdateHtml;
    procedure Changed;
    procedure FinishPolygon;
    procedure CancelNew;
    procedure DeleteSelected;
    function ImgPt(IX, IY: Single): TWebPoint;
    function ImageExt: string;
    function BaseName: string;
    function HitHandle(IX, IY: Single): Integer;
  public
    constructor Create(AHost: TFPHost; AList: THotspotList); reintroduce;
    destructor Destroy; override;
    property List: THotspotList read FList;
  end;

  TSliceDlg = class(TWebDialog)
  private
    FHost: TFPHost;
    FDoc: TImgDocument;
    FGrid: TSliceGrid;
    FView: TWebView;
    FVertBtn, FHorzBtn: TSpeedButton;
    FCols, FRows: TSpinBox;
    FFormat, FLayout: TComboBox;
    FBase: TEdit;
    FInfo, FStatus: TLabel;
    FMemo: TMemo;
    FDragVert: Boolean;
    FDragIndex: Integer;   (* -1 = no drag *)
    FHoverVert: Integer;   (* cut under the mouse, for highlighting *)
    FHoverHorz: Integer;
    procedure OrientClick(Sender: TObject);
    procedure GridClick(Sender: TObject);
    procedure ClearClick(Sender: TObject);
    procedure ExportClick(Sender: TObject);
    procedure CopyClick(Sender: TObject);
    procedure CloseClick(Sender: TObject);
    procedure OptionChange(Sender: TObject);
    procedure ViewDown(Button: TMouseButton; Shift: TShiftState; IX, IY: Single);
    procedure ViewMove(Shift: TShiftState; IX, IY: Single);
    procedure ViewUp(Button: TMouseButton; Shift: TShiftState; IX, IY: Single);
    procedure PaintOverlay(Canvas: TCanvas);
    procedure HitCuts(IX, IY: Single; out V, H: Integer);
    procedure Changed;
    function SliceExt: string;
  public
    constructor Create(AHost: TFPHost; AGrid: TSliceGrid); reintroduce;
    destructor Destroy; override;
    property Grid: TSliceGrid read FGrid;
  end;

var
  (* remembered per document while the program runs *)
  GMapDoc: TImgDocument = nil;
  GMap: THotspotList = nil;
  GGridDoc: TImgDocument = nil;
  GGrid: TSliceGrid = nil;

(* ---------- helpers ---------- *)

function ToCRLF(const S: string): string;
begin
  Result := StringReplace(S, #10, sLineBreak, [rfReplaceAll]);
end;

procedure CopyToClipboard(const S: string);
var
  Svc: IFMXClipboardService;
begin
  if TPlatformServices.Current.SupportsPlatformService(IFMXClipboardService, Svc) then
    Svc.SetClipboard(TValue.From<string>(ToCRLF(S)));
end;

function DocBaseName(Doc: TImgDocument): string;
begin
  if Doc.FileName <> '' then
    Result := ChangeFileExt(ExtractFileName(Doc.FileName), '')
  else
    Result := 'image';
  Result := SanitizeHtmlName(Result);
end;

(* PNG / JPEG through the FMX codecs, GIF / BMP through ImgFile *)
procedure SaveFlat(R: TRaster; const FileName: string; Quality: Integer);
var
  E: string;
begin
  E := LowerCase(ExtractFileExt(FileName));
  if IsFmxImageExt(E) then
  begin
    if not SaveRasterFmx(R, FileName, Quality) then
      raise EImgWeb.Create('Could not encode ' + E + ' file');
  end
  else
    SaveRasterToFile(R, FileName);
end;

function PtDist(const A, B: TPointF): Single;
begin
  Result := Sqrt(Sqr(A.X - B.X) + Sqr(A.Y - B.Y));
end;

(* handle positions in image coordinates *)
function HandlePoints(H: THotspot): TWebPointArray;
var
  B: TIntRect;
  MX, MY, I: Integer;
  A: TWebPointArray;

  procedure Put(Index, X, Y: Integer);
  begin
    A[Index].X := X;
    A[Index].Y := Y;
  end;

begin
  SetLength(A, 0);
  if H.PointCount > 0 then
    case H.Shape of
      hsRect:
        begin
          B := H.Bounds;
          MX := (B.Left + B.Right) div 2;
          MY := (B.Top + B.Bottom) div 2;
          SetLength(A, 8);
          Put(0, B.Left, B.Top);
          Put(1, MX, B.Top);
          Put(2, B.Right, B.Top);
          Put(3, B.Right, MY);
          Put(4, B.Right, B.Bottom);
          Put(5, MX, B.Bottom);
          Put(6, B.Left, B.Bottom);
          Put(7, B.Left, MY);
        end;
      hsCircle:
        begin
          SetLength(A, 4);
          Put(0, H.Points[0].X + H.Radius, H.Points[0].Y);
          Put(1, H.Points[0].X, H.Points[0].Y + H.Radius);
          Put(2, H.Points[0].X - H.Radius, H.Points[0].Y);
          Put(3, H.Points[0].X, H.Points[0].Y - H.Radius);
        end;
    else
      begin
        SetLength(A, H.PointCount);
        for I := 0 to H.PointCount - 1 do A[I] := H.Points[I];
      end;
    end;
  Result := A;
end;

procedure ApplyHandle(H, Orig: THotspot; Index: Integer; const P: TWebPoint);
var
  L, T, R, B: Integer;
begin
  H.Assign(Orig);
  case H.Shape of
    hsRect:
      begin
        L := Orig.Points[0].X; T := Orig.Points[0].Y;
        R := Orig.Points[1].X; B := Orig.Points[1].Y;
        if Index in [0, 6, 7] then L := P.X;
        if Index in [2, 3, 4] then R := P.X;
        if Index in [0, 1, 2] then T := P.Y;
        if Index in [4, 5, 6] then B := P.Y;
        H.SetRect(L, T, R, B);
      end;
    hsCircle:
      H.Radius := Max(1, Round(Sqrt(Sqr(1.0 * P.X - Orig.Points[0].X) +
        Sqr(1.0 * P.Y - Orig.Points[0].Y))));
  else
    if (Index >= 0) and (Index < H.PointCount) then H.Points[Index] := P;
  end;
end;

function HotspotCaption(Index: Integer; H: THotspot): string;
begin
  Result := Format('%d. %s  %s', [Index + 1, H.ShapeText, H.Name]);
  if H.URL <> '' then Result := Result + '  -> ' + H.URL;
end;

(* ---------- TWebView ---------- *)

constructor TWebView.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FBitmap := TBitmap.Create;
  HitTest := True;
  CanFocus := True;
  AutoCapture := True;
  FImgW := 1;
  FImgH := 1;
end;

destructor TWebView.Destroy;
begin
  FBitmap.Free;
  inherited;
end;

procedure TWebView.SetImage(Doc: TImgDocument);
var
  R, Small: TRaster;
begin
  FImgW := Max(1, Doc.Width);
  FImgH := Max(1, Doc.Height);
  R := TRaster.Create(Doc.Width, Doc.Height);
  try
    Doc.Composite(R, True);
    if Max(R.Width, R.Height) > 2048 then
    begin
      Small := DownscaleRaster(R, 2048);
      try
        RasterToBitmap(Small, FBitmap);
      finally
        Small.Free;
      end;
    end
    else
      RasterToBitmap(R, FBitmap);
  finally
    R.Free;
  end;
  Repaint;
end;

function TWebView.Scale: Single;
begin
  Result := Min((Width - 16) / FImgW, (Height - 16) / FImgH);
  if Result <= 0 then Result := 0.01;
end;

function TWebView.ImageRect: TRectF;
var
  S, W, H: Single;
begin
  S := Scale;
  W := FImgW * S;
  H := FImgH * S;
  Result := RectF(Round((Width - W) / 2), Round((Height - H) / 2), 0, 0);
  Result.Right := Result.Left + W;
  Result.Bottom := Result.Top + H;
end;

function TWebView.ToView(X, Y: Single): TPointF;
var
  R: TRectF;
  S: Single;
begin
  R := ImageRect;
  S := Scale;
  Result := PointF(R.Left + X * S, R.Top + Y * S);
end;

function TWebView.ToImg(X, Y: Single): TPointF;
var
  R: TRectF;
  S: Single;
begin
  R := ImageRect;
  S := Scale;
  Result := PointF((X - R.Left) / S, (Y - R.Top) / S);
end;

procedure TWebView.Paint;
var
  R: TRectF;
begin
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := $FF6E6E74;
  Canvas.FillRect(LocalRect, 0, 0, AllCorners, 1);
  R := ImageRect;
  if (FBitmap.Width > 0) and (FBitmap.Height > 0) then
    Canvas.DrawBitmap(FBitmap, RectF(0, 0, FBitmap.Width, FBitmap.Height), R, 1, False);
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Color := $FF202020;
  Canvas.Stroke.Thickness := 1;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  Canvas.DrawRect(RectF(R.Left - 0.5, R.Top - 0.5, R.Right + 0.5, R.Bottom + 0.5), 0, 0, AllCorners, 1);
  if Assigned(FOnOverlay) then FOnOverlay(Canvas);
end;

procedure TWebView.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  P: TPointF;
begin
  inherited;
  if CanFocus then SetFocus;
  P := ToImg(X, Y);
  if Assigned(FOnDown) then FOnDown(Button, Shift, P.X, P.Y);
end;

procedure TWebView.MouseMove(Shift: TShiftState; X, Y: Single);
var
  P: TPointF;
begin
  inherited;
  P := ToImg(X, Y);
  if Assigned(FOnMove) then FOnMove(Shift, P.X, P.Y);
end;

procedure TWebView.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  P: TPointF;
begin
  inherited;
  P := ToImg(X, Y);
  if Assigned(FOnUp) then FOnUp(Button, Shift, P.X, P.Y);
end;

procedure TWebView.KeyDown(var Key: Word; var KeyChar: System.WideChar; Shift: TShiftState);
begin
  if Assigned(FOnKey) then FOnKey(Key, Shift);
  if Key <> 0 then inherited;
end;

(* ---------- TWebDialog ---------- *)

constructor TWebDialog.CreateDlg(const ACaption: string; AWidth, AHeight: Integer);
begin
  inherited CreateNew(nil);
  Caption := ACaption;
  BorderStyle := TFmxFormBorderStyle.Single;
  BorderIcons := [TBorderIcon.biSystemMenu];
  Position := TFormPosition.MainFormCenter;
  ClientWidth := AWidth;
  ClientHeight := AHeight;
end;

function TWebDialog.AddLabel(const AText: string; X, Y, W: Single): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := AText;
end;

function TWebDialog.AddEdit(X, Y, W: Single): TEdit;
begin
  Result := TEdit.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 24);
end;

function TWebDialog.AddButton(const AText: string; X, Y, W: Single; Click: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 28);
  Result.Text := AText;
  Result.OnClick := Click;
end;

function TWebDialog.AddTool(const AText, Group: string; X, Y, W: Single; ATag: Integer;
  Click: TNotifyEvent): TSpeedButton;
begin
  Result := TSpeedButton.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 28);
  Result.Text := AText;
  Result.GroupName := Group;
  Result.StaysPressed := True;
  Result.Tag := ATag;
  Result.OnClick := Click;
end;

function TWebDialog.AddCombo(X, Y, W: Single; const Items: array of string; Index: Integer): TComboBox;
var
  I: Integer;
begin
  Result := TComboBox.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, 24);
  for I := 0 to High(Items) do Result.Items.Add(Items[I]);
  if (Index >= 0) and (Index < Result.Items.Count) then Result.ItemIndex := Index;
end;

function TWebDialog.AddMemo(X, Y, W, H: Single): TMemo;
begin
  Result := TMemo.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(X, Y, W, H);
  Result.ReadOnly := True;
  Result.TextSettings.Font.Family := 'Courier New';
  Result.TextSettings.Font.Size := 11;
  Result.StyledSettings := Result.StyledSettings - [TStyledSetting.Family, TStyledSetting.Size];
end;

(* ---------- TImageMapDlg ---------- *)

const
  MapDlgW = 1180;
  MapDlgH = 780;

constructor TImageMapDlg.Create(AHost: TFPHost; AList: THotspotList);
var
  X, Y: Single;
  T: TMapTool;
const
  ToolNames: array[TMapTool] of string = ('Select', 'Rectangle', 'Circle', 'Polygon');
  ToolW: array[TMapTool] of Integer = (64, 82, 64, 72);

  function Row(const ACaption: string): TEdit;
  begin
    AddLabel(ACaption, 820, Y + 2, 74);
    Result := AddEdit(896, Y, 276);
    Result.OnChangeTracking := PropChange;
    Y := Y + 32;
  end;

begin
  inherited CreateDlg('Image Map Editor', MapDlgW, MapDlgH);
  FHost := AHost;
  FDoc := AHost.Doc;
  FList := THotspotList.Create;
  FList.Assign(AList);
  FList.ImageWidth := FDoc.Width;
  FList.ImageHeight := FDoc.Height;
  FSel := -1;
  FHandle := -1;

  X := 8;
  for T := Low(TMapTool) to High(TMapTool) do
  begin
    FToolBtns[T] := AddTool(ToolNames[T], 'maptool', X, 8, ToolW[T], Ord(T), ToolClick);
    X := X + ToolW[T] + 2;
  end;
  X := X + 14;
  AddButton('Hotspots from Objects', X, 8, 160, FromObjectsClick);
  X := X + 164;
  AddButton('Delete', X, 8, 64, DeleteClick);
  X := X + 68;
  AddButton('Up', X, 8, 44, UpClick);
  X := X + 46;
  AddButton('Down', X, 8, 54, DownClick);
  X := X + 70;
  AddButton('Load Map...', X, 8, 92, LoadClick);
  X := X + 96;
  AddButton('Save Map...', X, 8, 92, SaveClick);

  FView := TWebView.Create(Self);
  FView.Parent := Self;
  FView.SetBounds(8, 44, 800, 520);
  FView.OnDown := ViewDown;
  FView.OnMove := ViewMove;
  FView.OnUp := ViewUp;
  FView.OnKey := ViewKey;
  FView.OnOverlay := PaintOverlay;
  FView.SetImage(FDoc);

  AddLabel('Hotspots (first one wins where they overlap)', 820, 44, 352);
  FListBox := TListBox.Create(Self);
  FListBox.Parent := Self;
  FListBox.SetBounds(820, 66, 352, 196);
  FListBox.OnChange := ListChange;

  Y := 272;
  FName := Row('Name');
  FURL := Row('URL');
  FAlt := Row('Alt text');
  AddLabel('Target', 820, Y + 2, 74);
  FTarget := TComboEdit.Create(Self);
  FTarget.Parent := Self;
  FTarget.SetBounds(896, Y, 276, 24);
  FTarget.Items.Add('');
  FTarget.Items.Add('_blank');
  FTarget.Items.Add('_self');
  FTarget.Items.Add('_parent');
  FTarget.Items.Add('_top');
  FTarget.OnChangeTracking := PropChange;
  FTarget.OnChange := PropChange;
  Y := Y + 32;
  FTitle := Row('Tooltip');
  FShapeLbl := AddLabel('', 820, Y, 352);
  Y := Y + 30;
  FMapName := Row('Map name');
  AddLabel('Image', 820, Y + 2, 74);
  FFormat := AddCombo(896, Y, 120, ['PNG', 'JPEG', 'GIF'], 0);
  FFormat.OnChange := FormatChange;
  AddLabel('Quality', 1028, Y + 2, 50);
  FQuality := TSpinBox.Create(Self);
  FQuality.Parent := Self;
  FQuality.SetBounds(1080, Y, 92, 24);
  FQuality.Min := 1;
  FQuality.Max := 100;
  FQuality.Value := 85;
  Y := Y + 32;
  FHint := AddLabel('', 820, Y, 352);
  FHint.Height := 44;
  FHint.WordWrap := True;

  AddLabel('HTML', 8, 572, 200);
  FMemo := AddMemo(8, 594, MapDlgW - 16, 134);

  AddButton('Copy HTML', 8, MapDlgH - 40, 100, CopyClick);
  FStatus := AddLabel('', 120, MapDlgH - 37, 700);
  AddButton('Export HTML...', MapDlgW - 236, MapDlgH - 40, 120, ExportClick);
  AddButton('Close', MapDlgW - 108, MapDlgH - 40, 100, CloseClick);

  FUpdating := True;
  FMapName.Text := FList.MapName;
  FUpdating := False;
  if FList.Count = 0 then SetTool(mtRect) else SetTool(mtSelect);
  RebuildList;
  if FList.Count > 0 then Select(0) else Select(-1);
  UpdateHtml;
end;

destructor TImageMapDlg.Destroy;
begin
  FOrig.Free;
  FNew.Free;
  FList.Free;
  inherited;
end;

function TImageMapDlg.ImgPt(IX, IY: Single): TWebPoint;
begin
  Result.X := EnsureRange(Round(IX), 0, FDoc.Width);
  Result.Y := EnsureRange(Round(IY), 0, FDoc.Height);
end;

function TImageMapDlg.ImageExt: string;
begin
  case FFormat.ItemIndex of
    1: Result := '.jpg';
    2: Result := '.gif';
  else
    Result := '.png';
  end;
end;

function TImageMapDlg.BaseName: string;
begin
  Result := DocBaseName(FDoc);
end;

procedure TImageMapDlg.SetTool(T: TMapTool);
const
  Hints: array[TMapTool] of string = (
    'Click a hotspot to select it. Drag it to move, drag the white handles to resize. Arrow keys nudge, Delete removes.',
    'Drag on the image to draw a rectangle hotspot.',
    'Drag from the centre outwards to draw a circle hotspot.',
    'Click to add corners. Double-click, right-click, Enter or click the first corner to finish; Esc cancels.');
begin
  if T <> mtPolygon then CancelNew;
  FTool := T;
  FToolBtns[T].IsPressed := True;
  FHint.Text := Hints[T];
  if T = mtSelect then FView.Cursor := crDefault else FView.Cursor := crCross;
end;

procedure TImageMapDlg.ToolClick(Sender: TObject);
begin
  SetTool(TMapTool(TSpeedButton(Sender).Tag));
end;

procedure TImageMapDlg.RebuildList;
var
  I: Integer;
begin
  FUpdating := True;
  try
    FListBox.BeginUpdate;
    try
      FListBox.Clear;
      for I := 0 to FList.Count - 1 do
        FListBox.Items.Add(HotspotCaption(I, FList[I]));
    finally
      FListBox.EndUpdate;
    end;
    if (FSel >= 0) and (FSel < FList.Count) then FListBox.ItemIndex := FSel
    else FListBox.ItemIndex := -1;
  finally
    FUpdating := False;
  end;
end;

procedure TImageMapDlg.UpdateListItem(Index: Integer);
begin
  if (Index >= 0) and (Index < FListBox.Count) then
    FListBox.ListItems[Index].Text := HotspotCaption(Index, FList[Index]);
end;

procedure TImageMapDlg.UpdateProps;
var
  H: THotspot;
  En: Boolean;
  B: TIntRect;
begin
  FUpdating := True;
  try
    En := (FSel >= 0) and (FSel < FList.Count);
    FName.Enabled := En;
    FURL.Enabled := En;
    FAlt.Enabled := En;
    FTarget.Enabled := En;
    FTitle.Enabled := En;
    if not En then
    begin
      FName.Text := '';
      FURL.Text := '';
      FAlt.Text := '';
      FTarget.Text := '';
      FTitle.Text := '';
      FShapeLbl.Text := Format('%d hotspots. Image %d x %d px', [FList.Count, FDoc.Width, FDoc.Height]);
      Exit;
    end;
    H := FList[FSel];
    FName.Text := H.Name;
    FURL.Text := H.URL;
    FAlt.Text := H.Alt;
    FTarget.Text := H.Target;
    FTitle.Text := H.Title;
    B := H.Bounds;
    case H.Shape of
      hsRect: FShapeLbl.Text := Format('Rectangle %d,%d - %d,%d (%d x %d)',
        [B.Left, B.Top, B.Right, B.Bottom, RectWidth(B), RectHeight(B)]);
      hsCircle: FShapeLbl.Text := Format('Circle at %d,%d radius %d',
        [H.Points[0].X, H.Points[0].Y, H.Radius]);
    else
      FShapeLbl.Text := Format('Polygon, %d corners', [H.PointCount]);
    end;
  finally
    FUpdating := False;
  end;
end;

procedure TImageMapDlg.UpdateHtml;
var
  S: string;
begin
  S := BuildMapSnippet(FList, BaseName + ImageExt, BaseName, FDoc.Width, FDoc.Height);
  FMemo.Text := ToCRLF(S);
end;

procedure TImageMapDlg.Changed;
begin
  UpdateListItem(FSel);
  UpdateProps;
  UpdateHtml;
  FView.Repaint;
end;

procedure TImageMapDlg.Select(Index: Integer);
begin
  if (Index < 0) or (Index >= FList.Count) then Index := -1;
  FSel := Index;
  FUpdating := True;
  try
    FListBox.ItemIndex := Index;
  finally
    FUpdating := False;
  end;
  UpdateProps;
  FView.Repaint;
end;

procedure TImageMapDlg.ListChange(Sender: TObject);
begin
  if FUpdating then Exit;
  Select(FListBox.ItemIndex);
end;

procedure TImageMapDlg.PropChange(Sender: TObject);
var
  H: THotspot;
begin
  if FUpdating then Exit;
  if Sender = FMapName then
  begin
    FList.MapName := FMapName.Text;
    UpdateHtml;
    Exit;
  end;
  if (FSel < 0) or (FSel >= FList.Count) then Exit;
  H := FList[FSel];
  if Sender = FName then H.Name := FName.Text
  else if Sender = FURL then H.URL := FURL.Text
  else if Sender = FAlt then H.Alt := FAlt.Text
  else if Sender = FTarget then H.Target := FTarget.Text
  else if Sender = FTitle then H.Title := FTitle.Text;
  UpdateListItem(FSel);
  UpdateHtml;
  FView.Repaint;
end;

procedure TImageMapDlg.FormatChange(Sender: TObject);
begin
  FQuality.Enabled := FFormat.ItemIndex = 1;
  UpdateHtml;
end;

procedure TImageMapDlg.CancelNew;
begin
  FreeAndNil(FNew);
  FDrag := mdNone;
  if FView <> nil then FView.Repaint;
end;

procedure TImageMapDlg.FinishPolygon;
var
  H: THotspot;
begin
  if FNew = nil then Exit;
  H := FNew;
  FNew := nil;
  FDrag := mdNone;
  if H.IsValid then
  begin
    H.Name := Format('Area %d', [FList.Count + 1]);
    H.Alt := H.Name;
    FList.Add(H);
    RebuildList;
    Select(FList.Count - 1);
    UpdateHtml;
    FStatus.Text := 'Polygon added';
  end
  else
  begin
    H.Free;
    FStatus.Text := 'A polygon needs at least 3 corners';
  end;
  FView.Repaint;
end;

procedure TImageMapDlg.DeleteSelected;
begin
  if (FSel < 0) or (FSel >= FList.Count) then Exit;
  FList.Delete(FSel);
  if FSel >= FList.Count then FSel := FList.Count - 1;
  RebuildList;
  Select(FSel);
  UpdateHtml;
end;

function TImageMapDlg.HitHandle(IX, IY: Single): Integer;
var
  Pts: TWebPointArray;
  I: Integer;
  Tol: Single;
begin
  Result := -1;
  if (FSel < 0) or (FSel >= FList.Count) then Exit;
  Pts := HandlePoints(FList[FSel]);
  Tol := HitTol / FView.Scale;
  for I := 0 to High(Pts) do
    if (Abs(Pts[I].X - IX) <= Tol) and (Abs(Pts[I].Y - IY) <= Tol) then Exit(I);
end;

procedure TImageMapDlg.ViewDown(Button: TMouseButton; Shift: TShiftState; IX, IY: Single);
var
  P: TWebPoint;
  I: Integer;
begin
  P := ImgPt(IX, IY);
  FStart := PointF(P.X, P.Y);
  FHover := FStart;
  if FTool = mtPolygon then
  begin
    if Button = TMouseButton.mbRight then
    begin
      FinishPolygon;
      Exit;
    end;
    if Button <> TMouseButton.mbLeft then Exit;
    if FNew = nil then
    begin
      FNew := THotspot.Create(hsPolygon);
      FNew.AddPoint(P.X, P.Y);
      FDrag := mdCreate;
    end
    else if (ssDouble in Shift) or ((FNew.PointCount >= 3) and
      (PtDist(FView.ToView(FNew.Points[0].X, FNew.Points[0].Y), FView.ToView(IX, IY)) <= HitTol + 2)) then
      FinishPolygon
    else if (FNew.Points[FNew.PointCount - 1].X <> P.X) or (FNew.Points[FNew.PointCount - 1].Y <> P.Y) then
      FNew.AddPoint(P.X, P.Y);
    FView.Repaint;
    Exit;
  end;
  if Button <> TMouseButton.mbLeft then Exit;
  case FTool of
    mtRect:
      begin
        FreeAndNil(FNew);
        FNew := THotspot.Create(hsRect);
        FNew.SetRect(P.X, P.Y, P.X, P.Y);
        FDrag := mdCreate;
      end;
    mtCircle:
      begin
        FreeAndNil(FNew);
        FNew := THotspot.Create(hsCircle);
        FNew.SetCircle(P.X, P.Y, 0);
        FDrag := mdCreate;
      end;
    mtSelect:
      begin
        FHandle := HitHandle(IX, IY);
        if FHandle >= 0 then
          FDrag := mdHandle
        else
        begin
          I := FList.HitTest(IX, IY);
          (* keep the selection when clicking inside it, even if another
             hotspot with higher priority overlaps there *)
          if (FSel >= 0) and (FSel < FList.Count) and FList[FSel].Contains(IX, IY) then
            I := FSel;
          if I <> FSel then Select(I);
          if I >= 0 then FDrag := mdMove else FDrag := mdNone;
        end;
        if FDrag <> mdNone then
        begin
          FreeAndNil(FOrig);
          FOrig := FList[FSel].Clone;
        end;
      end;
  end;
  FView.Repaint;
end;

procedure TImageMapDlg.ViewMove(Shift: TShiftState; IX, IY: Single);
var
  P: TWebPoint;
  H: THotspot;
  Pts: TWebPointArray;
  I: Integer;
  Tol: Single;
  Over: Boolean;
begin
  P := ImgPt(IX, IY);
  FHover := PointF(P.X, P.Y);
  case FDrag of
    mdCreate:
      if FNew <> nil then
      begin
        case FNew.Shape of
          hsRect: FNew.SetRect(Round(FStart.X), Round(FStart.Y), P.X, P.Y);
          hsCircle: FNew.Radius := Round(PtDist(FStart, PointF(P.X, P.Y)));
        end;
        FView.Repaint;
      end;
    mdMove:
      begin
        H := FList[FSel];
        H.Assign(FOrig);
        H.Offset(P.X - Round(FStart.X), P.Y - Round(FStart.Y));
        H.ClampTo(FDoc.Width, FDoc.Height);
        Changed;
      end;
    mdHandle:
      begin
        H := FList[FSel];
        ApplyHandle(H, FOrig, FHandle, P);
        Changed;
      end;
  else
    begin
      if FTool = mtPolygon then
        FView.Repaint
      else if FTool = mtSelect then
      begin
        (* cursor feedback *)
        Over := False;
        if (FSel >= 0) and (FSel < FList.Count) then
        begin
          Pts := HandlePoints(FList[FSel]);
          Tol := HitTol / FView.Scale;
          for I := 0 to High(Pts) do
            if (Abs(Pts[I].X - IX) <= Tol) and (Abs(Pts[I].Y - IY) <= Tol) then
              Over := True;
        end;
        if Over then FView.Cursor := crSizeAll
        else if FList.HitTest(IX, IY) >= 0 then FView.Cursor := crHandPoint
        else FView.Cursor := crDefault;
      end;
    end;
  end;
end;

procedure TImageMapDlg.ViewUp(Button: TMouseButton; Shift: TShiftState; IX, IY: Single);
var
  H: THotspot;
begin
  case FDrag of
    mdCreate:
      if (FNew <> nil) and (FNew.Shape <> hsPolygon) then
      begin
        H := FNew;
        FNew := nil;
        FDrag := mdNone;
        if H.IsValid and (Max(RectWidth(H.Bounds), RectHeight(H.Bounds)) >= 3) then
        begin
          H.ClampTo(FDoc.Width, FDoc.Height);
          H.Name := Format('Area %d', [FList.Count + 1]);
          H.Alt := H.Name;
          FList.Add(H);
          RebuildList;
          Select(FList.Count - 1);
          UpdateHtml;
          FStatus.Text := H.ShapeText + ' hotspot added';
        end
        else
          H.Free;
        FView.Repaint;
      end;
    mdMove, mdHandle:
      begin
        FDrag := mdNone;
        FreeAndNil(FOrig);
        RebuildList;
        UpdateProps;
      end;
  end;
  if FTool <> mtPolygon then FDrag := mdNone;
end;

procedure TImageMapDlg.ViewKey(var Key: Word; Shift: TShiftState);
var
  D: Integer;
  H: THotspot;
begin
  case Key of
    vkEscape:
      if FNew <> nil then
      begin
        CancelNew;
        Key := 0;
      end;
    vkReturn:
      if FNew <> nil then
      begin
        FinishPolygon;
        Key := 0;
      end;
    vkDelete, vkBack:
      begin
        DeleteSelected;
        Key := 0;
      end;
    vkLeft, vkRight, vkUp, vkDown:
      if (FSel >= 0) and (FSel < FList.Count) then
      begin
        if ssShift in Shift then D := 10 else D := 1;
        H := FList[FSel];
        case Key of
          vkLeft: H.Offset(-D, 0);
          vkRight: H.Offset(D, 0);
          vkUp: H.Offset(0, -D);
          vkDown: H.Offset(0, D);
        end;
        H.ClampTo(FDoc.Width, FDoc.Height);
        Changed;
        Key := 0;
      end;
  end;
end;

procedure TImageMapDlg.PaintOverlay(Canvas: TCanvas);

  procedure ShapePath(H: THotspot; Path: TPathData);
  var
    I: Integer;
  begin
    Path.Clear;
    for I := 0 to H.PointCount - 1 do
      if I = 0 then Path.MoveTo(FView.ToView(H.Points[I].X, H.Points[I].Y))
      else Path.LineTo(FView.ToView(H.Points[I].X, H.Points[I].Y));
    Path.ClosePath;
  end;

  procedure DrawShape(H: THotspot; FillColor, LineColor: TAlphaColor; Dashed: Boolean);
  var
    R: TRectF;
    A, B: TPointF;
    Path: TPathData;
  begin
    Canvas.Fill.Kind := TBrushKind.Solid;
    Canvas.Fill.Color := FillColor;
    Canvas.Stroke.Kind := TBrushKind.Solid;
    Canvas.Stroke.Color := LineColor;
    Canvas.Stroke.Thickness := 2;
    if Dashed then Canvas.Stroke.Dash := TStrokeDash.Dash
    else Canvas.Stroke.Dash := TStrokeDash.Solid;
    case H.Shape of
      hsRect:
        if H.PointCount >= 2 then
        begin
          A := FView.ToView(H.Points[0].X, H.Points[0].Y);
          B := FView.ToView(H.Points[1].X, H.Points[1].Y);
          R := RectF(A.X, A.Y, B.X, B.Y);
          Canvas.FillRect(R, 0, 0, AllCorners, 1);
          Canvas.DrawRect(R, 0, 0, AllCorners, 1);
        end;
      hsCircle:
        if H.PointCount >= 1 then
        begin
          A := FView.ToView(H.Points[0].X - H.Radius, H.Points[0].Y - H.Radius);
          B := FView.ToView(H.Points[0].X + H.Radius, H.Points[0].Y + H.Radius);
          R := RectF(A.X, A.Y, B.X, B.Y);
          Canvas.FillEllipse(R, 1);
          Canvas.DrawEllipse(R, 1);
        end;
    else
      if H.PointCount >= 2 then
      begin
        Path := TPathData.Create;
        try
          ShapePath(H, Path);
          if H.PointCount >= 3 then Canvas.FillPath(Path, 1);
          Canvas.DrawPath(Path, 1);
        finally
          Path.Free;
        end;
      end;
    end;
  end;

  procedure DrawLabel(H: THotspot; Index: Integer; Selected: Boolean);
  var
    B: TIntRect;
    P: TPointF;
    S: string;
    W: Single;
    R: TRectF;
  begin
    B := H.Bounds;
    P := FView.ToView(B.Left, B.Top);
    S := IntToStr(Index + 1);
    if H.Name <> '' then S := S + ' ' + H.Name;
    Canvas.Font.Size := 11;
    W := Canvas.TextWidth(S) + 8;
    R := RectF(P.X + 1, P.Y + 1, P.X + 1 + W, P.Y + 17);
    Canvas.Fill.Kind := TBrushKind.Solid;
    if Selected then Canvas.Fill.Color := $E0D06010 else Canvas.Fill.Color := $D0204080;
    Canvas.FillRect(R, 0, 0, AllCorners, 1);
    Canvas.Fill.Color := TAlphaColors.White;
    Canvas.FillText(RectF(R.Left + 4, R.Top, R.Right, R.Bottom), S, False, 1, [],
      TTextAlign.Leading, TTextAlign.Center);
  end;

var
  I: Integer;
  H: THotspot;
  Pts: TWebPointArray;
  P, Q: TPointF;
  R: TRectF;
begin
  (* lowest priority first, so the first hotspot ends up on top *)
  for I := FList.Count - 1 downto 0 do
  begin
    H := FList[I];
    if I = FSel then Continue;
    DrawShape(H, $402E7DFF, $FF1E5AD0, False);
  end;
  if (FSel >= 0) and (FSel < FList.Count) then
    DrawShape(FList[FSel], $50FF8C1A, $FFE06A00, False);
  for I := FList.Count - 1 downto 0 do
    DrawLabel(FList[I], I, I = FSel);

  (* handles of the selected hotspot *)
  if (FSel >= 0) and (FSel < FList.Count) and (FTool = mtSelect) then
  begin
    Pts := HandlePoints(FList[FSel]);
    Canvas.Stroke.Dash := TStrokeDash.Solid;
    Canvas.Stroke.Thickness := 1;
    Canvas.Stroke.Color := $FF000000;
    Canvas.Fill.Color := TAlphaColors.White;
    for I := 0 to High(Pts) do
    begin
      P := FView.ToView(Pts[I].X, Pts[I].Y);
      R := RectF(P.X - HandleSize / 2, P.Y - HandleSize / 2, P.X + HandleSize / 2, P.Y + HandleSize / 2);
      Canvas.FillRect(R, 0, 0, AllCorners, 1);
      Canvas.DrawRect(R, 0, 0, AllCorners, 1);
    end;
  end;

  (* shape being drawn *)
  if FNew <> nil then
  begin
    DrawShape(FNew, $3020C040, $FF109030, True);
    if FNew.Shape = hsPolygon then
    begin
      Canvas.Stroke.Dash := TStrokeDash.Dot;
      Canvas.Stroke.Thickness := 1;
      Canvas.Stroke.Color := $FF109030;
      P := FView.ToView(FNew.Points[FNew.PointCount - 1].X, FNew.Points[FNew.PointCount - 1].Y);
      Q := FView.ToView(FHover.X, FHover.Y);
      Canvas.DrawLine(P, Q, 1);
      Canvas.Fill.Color := $FF109030;
      for I := 0 to FNew.PointCount - 1 do
      begin
        P := FView.ToView(FNew.Points[I].X, FNew.Points[I].Y);
        Canvas.FillEllipse(RectF(P.X - 3, P.Y - 3, P.X + 3, P.Y + 3), 1);
      end;
    end;
  end;
end;

procedure TImageMapDlg.FromObjectsClick(Sender: TObject);
var
  N: Integer;
begin
  N := AddHotspotsFromObjects(FDoc, FList, FDoc.Count > 1);
  RebuildList;
  if N > 0 then Select(FList.Count - N) else Select(FSel);
  UpdateHtml;
  FStatus.Text := Format('%d hotspots made from objects', [N]);
  SetTool(mtSelect);
end;

procedure TImageMapDlg.DeleteClick(Sender: TObject);
begin
  DeleteSelected;
end;

procedure TImageMapDlg.UpClick(Sender: TObject);
begin
  if FSel <= 0 then Exit;
  FList.Move(FSel, FSel - 1);
  Dec(FSel);
  RebuildList;
  Select(FSel);
  UpdateHtml;
end;

procedure TImageMapDlg.DownClick(Sender: TObject);
begin
  if (FSel < 0) or (FSel >= FList.Count - 1) then Exit;
  FList.Move(FSel, FSel + 1);
  Inc(FSel);
  RebuildList;
  Select(FSel);
  UpdateHtml;
end;

procedure TImageMapDlg.LoadClick(Sender: TObject);
var
  OD: TOpenDialog;
  L: THotspotList;
begin
  OD := TOpenDialog.Create(nil);
  try
    OD.Title := 'Load Image Map';
    OD.Filter := 'FMXPaint image map (*.fxmap)|*.fxmap|All files (*.*)|*.*';
    if not OD.Execute then Exit;
    L := THotspotList.Create;
    try
      try
        L.LoadFromFile(OD.FileName);
      except
        on E: Exception do
        begin
          FStatus.Text := 'Could not load: ' + E.Message;
          Exit;
        end;
      end;
      FList.Assign(L);
    finally
      L.Free;
    end;
    FUpdating := True;
    FMapName.Text := FList.MapName;
    FUpdating := False;
    FSel := -1;
    RebuildList;
    Select(IfThen(FList.Count > 0, 0, -1));
    UpdateHtml;
    FStatus.Text := Format('Loaded %d hotspots from %s', [FList.Count, ExtractFileName(OD.FileName)]);
  finally
    OD.Free;
  end;
end;

procedure TImageMapDlg.SaveClick(Sender: TObject);
var
  SD: TSaveDialog;
  FN: string;
begin
  SD := TSaveDialog.Create(nil);
  try
    SD.Title := 'Save Image Map';
    SD.Filter := 'FMXPaint image map (*.fxmap)|*.fxmap';
    SD.DefaultExt := 'fxmap';
    SD.FileName := BaseName + '.fxmap';
    SD.Options := SD.Options + [TOpenOption.ofOverwritePrompt];
    if not SD.Execute then Exit;
    FN := SD.FileName;
    if ExtractFileExt(FN) = '' then FN := FN + '.fxmap';
    FList.SaveToFile(FN);
    FStatus.Text := 'Saved ' + ExtractFileName(FN);
  finally
    SD.Free;
  end;
end;

procedure TImageMapDlg.CopyClick(Sender: TObject);
begin
  CopyToClipboard(BuildMapSnippet(FList, BaseName + ImageExt, BaseName, FDoc.Width, FDoc.Height));
  FStatus.Text := 'HTML copied to the clipboard';
end;

procedure TImageMapDlg.ExportClick(Sender: TObject);
var
  SD: TSaveDialog;
  FN, Dir, Base, ImgName: string;
  Flat: TRaster;
begin
  SD := TSaveDialog.Create(nil);
  try
    SD.Title := 'Export Image Map - choose folder and page name';
    SD.Filter := 'HTML page (*.html)|*.html';
    SD.DefaultExt := 'html';
    SD.FileName := BaseName + '.html';
    SD.Options := SD.Options + [TOpenOption.ofOverwritePrompt];
    if not SD.Execute then Exit;
    FN := SD.FileName;
    if ExtractFileExt(FN) = '' then FN := FN + '.html';
  finally
    SD.Free;
  end;
  Dir := ExtractFilePath(FN);
  Base := ChangeFileExt(ExtractFileName(FN), '');
  ImgName := Base + ImageExt;
  try
    Flat := TRaster.Create(FDoc.Width, FDoc.Height);
    try
      FDoc.Composite(Flat, False);
      SaveFlat(Flat, Dir + ImgName, Round(FQuality.Value));
    finally
      Flat.Free;
    end;
    SaveTextUtf8(BuildMapPage(FList, ImgName, Base, FDoc.Width, FDoc.Height), FN);
    FList.SaveToFile(Dir + Base + '.fxmap');
    FStatus.Text := Format('Exported %s, %s and %s', [ExtractFileName(FN), ImgName, Base + '.fxmap']);
    FHost.SetStatus('Image map exported to ' + FN);
  except
    on E: Exception do
      FStatus.Text := 'Export failed: ' + E.Message;
  end;
end;

procedure TImageMapDlg.CloseClick(Sender: TObject);
begin
  ModalResult := mrOk;
end;

(* ---------- TSliceDlg ---------- *)

const
  SliceDlgW = 1180;
  SliceDlgH = 780;

constructor TSliceDlg.Create(AHost: TFPHost; AGrid: TSliceGrid);
var
  I, Y: Integer;
begin
  inherited CreateDlg('Slice Image', SliceDlgW, SliceDlgH);
  FHost := AHost;
  FDoc := AHost.Doc;
  FGrid := TSliceGrid.Create(FDoc.Width, FDoc.Height);
  for I := 0 to AGrid.XCutCount - 1 do FGrid.AddXCut(AGrid.XCut(I));
  for I := 0 to AGrid.YCutCount - 1 do FGrid.AddYCut(AGrid.YCut(I));
  FDragIndex := -1;
  FHoverVert := -1;
  FHoverHorz := -1;

  FVertBtn := AddTool('Vertical Cut', 'slicedir', 8, 8, 110, 0, OrientClick);
  FHorzBtn := AddTool('Horizontal Cut', 'slicedir', 120, 8, 120, 1, OrientClick);
  FVertBtn.IsPressed := True;
  AddButton('Clear Cuts', 256, 8, 96, ClearClick);
  AddLabel('Click to add a cut (Shift+click adds the other direction), drag a cut to move it, right-click a cut to delete it.',
    364, 11, 800);

  FView := TWebView.Create(Self);
  FView.Parent := Self;
  FView.SetBounds(8, 44, 800, 520);
  FView.OnDown := ViewDown;
  FView.OnMove := ViewMove;
  FView.OnUp := ViewUp;
  FView.OnOverlay := PaintOverlay;
  FView.Cursor := crCross;
  FView.SetImage(FDoc);

  Y := 44;
  AddLabel('Even grid', 820, Y + 2, 80);
  AddLabel('Columns', 900, Y + 2, 60);
  FCols := TSpinBox.Create(Self);
  FCols.Parent := Self;
  FCols.SetBounds(962, Y, 70, 24);
  FCols.Min := 1;
  FCols.Max := 50;
  FCols.Value := Max(1, FGrid.ColCount);
  AddLabel('Rows', 1042, Y + 2, 40);
  FRows := TSpinBox.Create(Self);
  FRows.Parent := Self;
  FRows.SetBounds(1084, Y, 70, 24);
  FRows.Min := 1;
  FRows.Max := 50;
  FRows.Value := Max(1, FGrid.RowCount);
  Y := Y + 30;
  AddButton('Make Even Grid', 900, Y, 160, GridClick);
  Y := Y + 44;
  AddLabel('Slice format', 820, Y + 2, 80);
  FFormat := AddCombo(900, Y, 140, ['PNG', 'JPEG', 'GIF', 'BMP'], 0);
  FFormat.OnChange := OptionChange;
  Y := Y + 32;
  AddLabel('Page layout', 820, Y + 2, 80);
  FLayout := AddCombo(900, Y, 200, ['HTML table', 'CSS grid'], 0);
  FLayout.OnChange := OptionChange;
  Y := Y + 32;
  AddLabel('File names', 820, Y + 2, 80);
  FBase := AddEdit(900, Y, 200);
  FBase.Text := DocBaseName(FDoc);
  FBase.OnChangeTracking := OptionChange;
  Y := Y + 32;
  FInfo := AddLabel('', 820, Y, 352);
  FInfo.Height := 60;
  FInfo.WordWrap := True;

  AddLabel('HTML', 8, 572, 200);
  FMemo := AddMemo(8, 594, SliceDlgW - 16, 134);

  AddButton('Copy HTML', 8, SliceDlgH - 40, 100, CopyClick);
  FStatus := AddLabel('', 120, SliceDlgH - 37, 700);
  AddButton('Export Slices...', SliceDlgW - 236, SliceDlgH - 40, 120, ExportClick);
  AddButton('Close', SliceDlgW - 108, SliceDlgH - 40, 100, CloseClick);
  Changed;
end;

destructor TSliceDlg.Destroy;
begin
  FGrid.Free;
  inherited;
end;

function TSliceDlg.SliceExt: string;
begin
  case FFormat.ItemIndex of
    1: Result := '.jpg';
    2: Result := '.gif';
    3: Result := '.bmp';
  else
    Result := '.png';
  end;
end;

procedure TSliceDlg.Changed;
var
  Base, S: string;
begin
  Base := SanitizeHtmlName(FBase.Text);
  if FLayout.ItemIndex = 1 then
    S := BuildSliceGridPage(FGrid, Base, SliceExt, Base)
  else
    S := BuildSliceTablePage(FGrid, Base, SliceExt, Base);
  FMemo.Text := ToCRLF(S);
  FCols.Value := FGrid.ColCount;
  FRows.Value := FGrid.RowCount;
  FInfo.Text := Format('%d columns x %d rows = %d slices'#10'%s ... %s',
    [FGrid.ColCount, FGrid.RowCount, FGrid.ColCount * FGrid.RowCount,
     FGrid.SliceFileName(Base, 0, 0, SliceExt),
     FGrid.SliceFileName(Base, FGrid.RowCount - 1, FGrid.ColCount - 1, SliceExt)]);
  FView.Repaint;
end;

procedure TSliceDlg.OrientClick(Sender: TObject);
begin
  TSpeedButton(Sender).IsPressed := True;
end;

procedure TSliceDlg.GridClick(Sender: TObject);
begin
  FGrid.MakeUniform(Round(FCols.Value), Round(FRows.Value));
  Changed;
end;

procedure TSliceDlg.ClearClick(Sender: TObject);
begin
  FGrid.Clear;
  Changed;
end;

procedure TSliceDlg.OptionChange(Sender: TObject);
begin
  Changed;
end;

procedure TSliceDlg.HitCuts(IX, IY: Single; out V, H: Integer);
var
  Tol: Integer;
begin
  Tol := Max(1, Round(HitTol / FView.Scale));
  V := FGrid.FindXCut(Round(IX), Tol);
  H := FGrid.FindYCut(Round(IY), Tol);
  if (V >= 0) and (H >= 0) then
  begin
    (* keep the closer one *)
    if Abs(FGrid.XCut(V) - IX) <= Abs(FGrid.YCut(H) - IY) then H := -1 else V := -1;
  end;
end;

procedure TSliceDlg.ViewDown(Button: TMouseButton; Shift: TShiftState; IX, IY: Single);
var
  V, H: Integer;
  Vert: Boolean;
begin
  if (IX < 0) or (IY < 0) or (IX > FDoc.Width) or (IY > FDoc.Height) then Exit;
  HitCuts(IX, IY, V, H);
  if Button = TMouseButton.mbRight then
  begin
    if V >= 0 then FGrid.DeleteXCut(V)
    else if H >= 0 then FGrid.DeleteYCut(H)
    else Exit;
    FHoverVert := -1;
    FHoverHorz := -1;
    FStatus.Text := 'Cut deleted';
    Changed;
    Exit;
  end;
  if Button <> TMouseButton.mbLeft then Exit;
  if V >= 0 then
  begin
    FDragVert := True;
    FDragIndex := V;
  end
  else if H >= 0 then
  begin
    FDragVert := False;
    FDragIndex := H;
  end
  else
  begin
    Vert := FVertBtn.IsPressed;
    if ssShift in Shift then Vert := not Vert;
    FDragVert := Vert;
    if Vert then FDragIndex := FGrid.AddXCut(Round(IX))
    else FDragIndex := FGrid.AddYCut(Round(IY));
    if FDragIndex >= 0 then FStatus.Text := 'Cut added';
    Changed;
  end;
end;

procedure TSliceDlg.ViewMove(Shift: TShiftState; IX, IY: Single);
var
  V, H, NewPos, N: Integer;
begin
  if FDragIndex >= 0 then
  begin
    if FDragVert then
    begin
      NewPos := EnsureRange(Round(IX), 1, FDoc.Width - 1);
      if (NewPos <> FGrid.XCut(FDragIndex)) and (FGrid.FindXCut(NewPos, 0) < 0) then
      begin
        N := FGrid.MoveXCut(FDragIndex, NewPos);
        FDragIndex := N;
        Changed;
      end;
    end
    else
    begin
      NewPos := EnsureRange(Round(IY), 1, FDoc.Height - 1);
      if (NewPos <> FGrid.YCut(FDragIndex)) and (FGrid.FindYCut(NewPos, 0) < 0) then
      begin
        N := FGrid.MoveYCut(FDragIndex, NewPos);
        FDragIndex := N;
        Changed;
      end;
    end;
    Exit;
  end;
  HitCuts(IX, IY, V, H);
  if (V <> FHoverVert) or (H <> FHoverHorz) then
  begin
    FHoverVert := V;
    FHoverHorz := H;
    if V >= 0 then FView.Cursor := crSizeWE
    else if H >= 0 then FView.Cursor := crSizeNS
    else FView.Cursor := crCross;
    FView.Repaint;
  end;
end;

procedure TSliceDlg.ViewUp(Button: TMouseButton; Shift: TShiftState; IX, IY: Single);
begin
  FDragIndex := -1;
end;

procedure TSliceDlg.PaintOverlay(Canvas: TCanvas);
var
  I, R, C: Integer;
  A, B: TPointF;
  Cell: TIntRect;
  S: string;
  Active: Boolean;
begin
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Dash := TStrokeDash.Solid;
  for I := 0 to FGrid.XCutCount - 1 do
  begin
    A := FView.ToView(FGrid.XCut(I), 0);
    B := FView.ToView(FGrid.XCut(I), FDoc.Height);
    Active := (I = FHoverVert) or (FDragVert and (I = FDragIndex));
    Canvas.Stroke.Thickness := 4;
    Canvas.Stroke.Color := $C0000000;
    Canvas.DrawLine(A, B, 1);
    Canvas.Stroke.Thickness := 2;
    if Active then Canvas.Stroke.Color := $FFFFD000 else Canvas.Stroke.Color := $FF00E0FF;
    Canvas.DrawLine(A, B, 1);
  end;
  for I := 0 to FGrid.YCutCount - 1 do
  begin
    A := FView.ToView(0, FGrid.YCut(I));
    B := FView.ToView(FDoc.Width, FGrid.YCut(I));
    Active := (I = FHoverHorz) or (not FDragVert and (I = FDragIndex));
    Canvas.Stroke.Thickness := 4;
    Canvas.Stroke.Color := $C0000000;
    Canvas.DrawLine(A, B, 1);
    Canvas.Stroke.Thickness := 2;
    if Active then Canvas.Stroke.Color := $FFFFD000 else Canvas.Stroke.Color := $FF00E0FF;
    Canvas.DrawLine(A, B, 1);
  end;
  (* cell labels *)
  Canvas.Font.Size := 10;
  for R := 0 to FGrid.RowCount - 1 do
    for C := 0 to FGrid.ColCount - 1 do
    begin
      Cell := FGrid.CellRect(R, C);
      A := FView.ToView(Cell.Left, Cell.Top);
      B := FView.ToView(Cell.Right, Cell.Bottom);
      if (B.X - A.X < 30) or (B.Y - A.Y < 16) then Continue;
      S := Format('r%d c%d', [R + 1, C + 1]);
      Canvas.Fill.Kind := TBrushKind.Solid;
      Canvas.Fill.Color := $B0000000;
      Canvas.FillRect(RectF(A.X + 3, A.Y + 3, A.X + 7 + Canvas.TextWidth(S), A.Y + 18), 0, 0, AllCorners, 1);
      Canvas.Fill.Color := TAlphaColors.White;
      Canvas.FillText(RectF(A.X + 5, A.Y + 3, A.X + 80, A.Y + 18), S, False, 1, [],
        TTextAlign.Leading, TTextAlign.Center);
    end;
end;

procedure TSliceDlg.CopyClick(Sender: TObject);
begin
  CopyToClipboard(ToCRLF(FMemo.Text));
  FStatus.Text := 'HTML copied to the clipboard';
end;

procedure TSliceDlg.ExportClick(Sender: TObject);
var
  SD: TSaveDialog;
  FN, Dir, Base, Page: string;
  Flat, Piece: TRaster;
  R, C: Integer;
begin
  SD := TSaveDialog.Create(nil);
  try
    SD.Title := 'Export Slices - choose folder and page name';
    SD.Filter := 'HTML page (*.html)|*.html';
    SD.DefaultExt := 'html';
    SD.FileName := SanitizeHtmlName(FBase.Text) + '.html';
    SD.Options := SD.Options + [TOpenOption.ofOverwritePrompt];
    if not SD.Execute then Exit;
    FN := SD.FileName;
    if ExtractFileExt(FN) = '' then FN := FN + '.html';
  finally
    SD.Free;
  end;
  Dir := ExtractFilePath(FN);
  Base := SanitizeHtmlName(FBase.Text);
  try
    Flat := TRaster.Create(FDoc.Width, FDoc.Height);
    try
      FDoc.Composite(Flat, False);
      for R := 0 to FGrid.RowCount - 1 do
        for C := 0 to FGrid.ColCount - 1 do
        begin
          Piece := FGrid.ExtractSlice(Flat, R, C);
          try
            SaveFlat(Piece, Dir + FGrid.SliceFileName(Base, R, C, SliceExt), 85);
          finally
            Piece.Free;
          end;
        end;
    finally
      Flat.Free;
    end;
    if FLayout.ItemIndex = 1 then
      Page := BuildSliceGridPage(FGrid, Base, SliceExt, ChangeFileExt(ExtractFileName(FN), ''))
    else
      Page := BuildSliceTablePage(FGrid, Base, SliceExt, ChangeFileExt(ExtractFileName(FN), ''));
    SaveTextUtf8(Page, FN);
    FStatus.Text := Format('Exported %d slices and %s', [FGrid.RowCount * FGrid.ColCount,
      ExtractFileName(FN)]);
    FHost.SetStatus('Slices exported to ' + Dir);
  except
    on E: Exception do
      FStatus.Text := 'Export failed: ' + E.Message;
  end;
end;

procedure TSliceDlg.CloseClick(Sender: TObject);
begin
  ModalResult := mrOk;
end;

(* ---------- commands ---------- *)

procedure ShowImageMapEditor(Host: TFPHost);
var
  D: TImageMapDlg;
  Doc: TImgDocument;
begin
  Doc := Host.Doc;
  if Doc = nil then Exit;
  if GMap = nil then GMap := THotspotList.Create;
  if (GMapDoc <> Doc) or (GMap.ImageWidth <> Doc.Width) or (GMap.ImageHeight <> Doc.Height) then
  begin
    GMap.Clear;
    GMap.MapName := DocBaseName(Doc) + '_map';
    GMapDoc := Doc;
  end;
  D := TImageMapDlg.Create(Host, GMap);
  try
    D.ShowModal;
    GMap.Assign(D.List);
    GMap.ImageWidth := Doc.Width;
    GMap.ImageHeight := Doc.Height;
  finally
    D.Free;
  end;
end;

procedure ShowSliceDialog(Host: TFPHost);
var
  D: TSliceDlg;
  Doc: TImgDocument;
  I: Integer;
begin
  Doc := Host.Doc;
  if Doc = nil then Exit;
  if GGrid = nil then GGrid := TSliceGrid.Create(Doc.Width, Doc.Height);
  if (GGridDoc <> Doc) or (GGrid.Width <> Doc.Width) or (GGrid.Height <> Doc.Height) then
  begin
    GGrid.SetSize(Doc.Width, Doc.Height);
    GGrid.Clear;
    GGridDoc := Doc;
  end;
  D := TSliceDlg.Create(Host, GGrid);
  try
    D.ShowModal;
    GGrid.Clear;
    for I := 0 to D.Grid.XCutCount - 1 do GGrid.AddXCut(D.Grid.XCut(I));
    for I := 0 to D.Grid.YCutCount - 1 do GGrid.AddYCut(D.Grid.YCut(I));
  finally
    D.Free;
  end;
end;

initialization
  RegisterCommand('Web', '', 'Image Map Editor...', 0, fnDoc, ShowImageMapEditor);
  RegisterCommand('Web', '', 'Slice Image...', 0, fnDoc, ShowSliceDialog);

finalization
  FreeAndNil(GMap);
  FreeAndNil(GGrid);

end.
