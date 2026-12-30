unit FPFrameTool;

(*
  FMXPaint - Object > Frame (frame12): Photoshop-style frames, a group whose
  rectangle or ellipse cuts its content, with an optional stroke
  (ImgFrame, ImgFrameCmd).

    New Frame...              shape, rectangle (the selection's bounds or
                              the canvas), stroke width, position, colour
    Convert to Frame          the active layer into a new frame around it
    Place Image into Frame... an image file or a layer, filling or fitting
                              the frame (the frame's old content goes)
    Frame Properties...       the same settings as New Frame, and opacity
    Remove Frame              back to a plain group

  Every change is a macro command (object.frame-new and the others) run through
  Host.RunCommand: one undo step, recorded in macros. Not to be confused
  with FPFrames (Effects > Frames: picture frames painted on the image).
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.SpinBox, FMX.EditBox, FMX.Edit, FMX.Objects, FMX.Dialogs,
  ImgCore, ImgFile, ImgMacro, ImgPsdVector, ImgVecMask, ImgFrame, ImgFrameCmd, FPPlugins, FPDialogs;

procedure ShowNewFrame(Host: TFPHost);
procedure ShowFrameProps(Host: TFPHost);
procedure ShowPlaceIntoFrame(Host: TFPHost);

implementation

const
  ShapeNames: array[0..1] of string = ('Rectangle', 'Ellipse');
  ShapeKeys: array[0..1] of string = ('rect', 'ellipse');
  AlignNames: array[0..2] of string = ('Inside', 'Center', 'Outside');
  AlignKeys: array[0..2] of string = ('inside', 'center', 'outside');

type
  TFrameDlg = class(TFPDialog)
  private
    FName: TEdit;
    FShape: TComboBox;
    FX, FY, FW, FH: TSpinBox;
    FStroke: TSpinBox;
    FAlign: TComboBox;
    FOpacity: TSpinBox;
    FColorBtn: TButton;
    FSwatch: TRectangle;
    FColor: TPixel;
    procedure ColorClick(Sender: TObject);
    procedure ShowColor;
  public
    constructor CreateFor(const ACaption, AName: string; Shape: Integer; const R: TIntRect; Stroke: Double;
      Align: Integer; const C: TPixel; Opacity: Integer; WithOpacity: Boolean);
    procedure FillParams(P: TMacroParams);
  end;

  TPlaceDlg = class(TFPDialog)
  private
    FSource: TComboBox;
    FFit: TComboBox;
    FFile: TEdit;
    FBrowse: TButton;
    FLayers: array of Integer;
    procedure BrowseClick(Sender: TObject);
    procedure SourceChange(Sender: TObject);
  public
    constructor CreateFor(Doc: TImgDocument; Frame: Integer);
    procedure FillParams(P: TMacroParams);
  end;

{ TFrameDlg }

constructor TFrameDlg.CreateFor(const ACaption, AName: string; Shape: Integer; const R: TIntRect;
  Stroke: Double; Align: Integer; const C: TPixel; Opacity: Integer; WithOpacity: Boolean);
var
  Y: Single;
begin
  inherited CreateDlg(ACaption, 420, 314);
  Y := 14;
  AddLabel('Name:', 16, Y + 2, 90);
  FName := AddEdit(110, Y, 260, AName);
  FName.TextPrompt := 'Frame N';
  Y := Y + 34;
  AddLabel('Shape:', 16, Y + 2, 90);
  FShape := AddCombo(110, Y, 150, ShapeNames, EnsureRange(Shape, 0, 1));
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
  AddLabel('Stroke (px):', 16, Y + 2, 90);
  FStroke := AddSpin(110, Y, 80, 0, 1000, Stroke);
  FStroke.DecimalDigits := 1;
  AddLabel('Position:', 206, Y + 2, 70);
  FAlign := AddCombo(276, Y, 120, AlignNames, EnsureRange(Align, 0, 2));
  Y := Y + 34;
  FColorBtn := AddButton('Colour...', 16, Y - 2, 90);
  FColorBtn.OnClick := ColorClick;
  FSwatch := TRectangle.Create(Self);
  FSwatch.Parent := Self;
  FSwatch.SetBounds(114, Y, 24, 24);
  FColor := C;
  ShowColor;
  if WithOpacity then
  begin
    AddLabel('Opacity (%):', 206, Y + 2, 90);
    FOpacity := AddSpin(296, Y, 80, 0, 100, Opacity);
  end;
  AddOkCancel;
end;

procedure TFrameDlg.ShowColor;
begin
  FSwatch.Fill.Color := TAlphaColor($FF000000 or (Cardinal(FColor.R) shl 16) or (Cardinal(FColor.G) shl 8) or
    FColor.B);
end;

procedure TFrameDlg.ColorClick(Sender: TObject);
var
  C: TPixel;
begin
  C := FColor;
  if DlgPickColor(C, 'Frame Stroke') then
  begin
    FColor := C;
    FColor.A := 255;
    ShowColor;
  end;
end;

procedure TFrameDlg.FillParams(P: TMacroParams);
begin
  if Trim(FName.Text) <> '' then P.SetStr('name', Trim(FName.Text));
  P.SetStr('kind', ShapeKeys[EnsureRange(FShape.ItemIndex, 0, 1)]);
  P.SetRect('rect', IntRect(Round(FX.Value), Round(FY.Value), Round(FX.Value) + Round(FW.Value),
    Round(FY.Value) + Round(FH.Value)));
  P.SetFloat('stroke', FStroke.Value);
  P.SetStr('align', AlignKeys[EnsureRange(FAlign.ItemIndex, 0, 2)]);
  P.SetColor('color', FColor);
  if FOpacity <> nil then P.SetFloat('opacity', FOpacity.Value);
end;

{ TPlaceDlg }

constructor TPlaceDlg.CreateFor(Doc: TImgDocument; Frame: Integer);
var
  I: Integer;
  Items: array of string;
begin
  inherited CreateDlg('Place into Frame', 440, 190);
  SetLength(Items, 1);
  Items[0] := 'An image file';
  SetLength(FLayers, 0);
  for I := Doc.Count - 1 downto 0 do
    if (I <> Frame) and not Doc[I].IsGroup and (Doc[I].Raster <> nil) and (FrameIndexFor(Doc, I) <> Frame) then
    begin
      SetLength(FLayers, Length(FLayers) + 1);
      FLayers[High(FLayers)] := I;
      SetLength(Items, Length(Items) + 1);
      Items[High(Items)] := 'Layer: ' + Doc[I].Name;
    end;
  AddLabel('Place:', 16, 16, 80);
  FSource := AddCombo(100, 14, 320, Items, 0);
  FSource.OnChange := SourceChange;
  AddLabel('File:', 16, 50, 80);
  FFile := AddEdit(100, 48, 220, '');
  FBrowse := AddButton('Browse...', 330, 46, 90);
  FBrowse.OnClick := BrowseClick;
  AddLabel('Fit:', 16, 86, 80);
  FFit := AddCombo(100, 84, 220, ['Fill the frame', 'Fit inside the frame', 'Actual size'], 0);
  AddOkCancel('Place');
end;

procedure TPlaceDlg.SourceChange(Sender: TObject);
begin
  FFile.Enabled := FSource.ItemIndex = 0;
  FBrowse.Enabled := FSource.ItemIndex = 0;
end;

procedure TPlaceDlg.BrowseClick(Sender: TObject);
var
  D: TOpenDialog;
begin
  D := TOpenDialog.Create(nil);
  try
    D.Filter := 'Images|*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.tif;*.tiff;*.webp;*.psd;*.fxp;*.avif;*.heic|' +
      'All files (*.*)|*.*';
    if D.Execute then FFile.Text := D.FileName;
  finally
    D.Free;
  end;
end;

procedure TPlaceDlg.FillParams(P: TMacroParams);
const
  FitKeys: array[0..2] of string = ('fill', 'fit', 'none');
begin
  if FSource.ItemIndex <= 0 then P.SetStr('file', Trim(FFile.Text))
  else P.SetInt('layer', FLayers[FSource.ItemIndex - 1]);
  P.SetStr('fit', FitKeys[EnsureRange(FFit.ItemIndex, 0, 2)]);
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

function ActiveFrame(Host: TFPHost): Integer;
begin
  Result := -1;
  if Host.Doc = nil then Exit;
  Result := FrameIndexFor(Host.Doc, Host.Doc.ActiveIndex);
  if Result < 0 then
    Host.SetStatus('The active object is not in a frame (Object > Frame > New Frame)');
end;

procedure ShowNewFrame(Host: TFPHost);
var
  D: TFrameDlg;
  P: TMacroParams;
  R: TIntRect;
  Doc: TImgDocument;
begin
  Doc := Host.Doc;
  if Doc = nil then Exit;
  if Doc.HasSelection then R := IntersectIntRect(Doc.Mask.Bounds, IntRect(0, 0, Doc.Width, Doc.Height))
  else R := IntRect(0, 0, Doc.Width, Doc.Height);
  if RectIsEmpty(R) then R := IntRect(0, 0, Doc.Width, Doc.Height);
  P := TMacroParams.Create;
  try
    D := TFrameDlg.CreateFor('New Frame', '', 0, R, 0, 1, MakePixel(0, 0, 0, 255), 100, False);
    try
      if not D.Execute then Exit;
      D.FillParams(P);
    finally
      D.Free;
    end;
    Run(Host, FrameNewId, P, 'New Frame');
  finally
    P.Free;
  end;
end;

procedure ShowFrameProps(Host: TFPHost);
var
  D: TFrameDlg;
  P: TMacroParams;
  K, Align: Integer;
  F: ImgFrame.TFrame; (* not FMX.Forms.TFrame *)
  V: TVecShape;
  W: Double;
  Op: Integer;
begin
  K := ActiveFrame(Host);
  if K < 0 then Exit;
  F := ObjFrame(Host.Doc[K]);
  V := FramePath(Host.Doc[K]);
  W := 0;
  Align := 1;
  Op := 100;
  if (V <> nil) and VecHasStroke(V) and V.Stroke.Enabled then
  begin
    W := V.Stroke.Width;
    Align := V.Stroke.Align;
    Op := Round(V.Stroke.Opacity);
  end;
  P := TMacroParams.Create;
  try
    D := TFrameDlg.CreateFor('Frame Properties', Host.Doc[K].Name, F.Shape, FrameRectOf(Host.Doc[K]), W, Align,
      F.Color, Op, True);
    try
      if not D.Execute then Exit;
      P.SetInt('index', K);
      D.FillParams(P);
    finally
      D.Free;
    end;
    Run(Host, FrameSetId, P, 'Frame Properties');
  finally
    P.Free;
  end;
end;

procedure ShowPlaceIntoFrame(Host: TFPHost);
var
  D: TPlaceDlg;
  P: TMacroParams;
  K: Integer;
begin
  K := ActiveFrame(Host);
  if K < 0 then Exit;
  P := TMacroParams.Create;
  try
    D := TPlaceDlg.CreateFor(Host.Doc, K);
    try
      if not D.Execute then Exit;
      P.SetInt('index', K);
      D.FillParams(P);
    finally
      D.Free;
    end;
    if P.Has('file') and (P.Str('file') = '') then
    begin
      Host.SetStatus('Place into Frame: choose an image file');
      Exit;
    end;
    Run(Host, FramePlaceId, P, 'Place into Frame');
  finally
    P.Free;
  end;
end;

procedure CmdNew(Host: TFPHost);
begin
  ShowNewFrame(Host);
end;

procedure CmdConvert(Host: TFPHost);
begin
  if Host.Doc = nil then Exit;
  Run(Host, FrameConvertId, nil, 'Convert to Frame');
end;

procedure CmdPlace(Host: TFPHost);
begin
  ShowPlaceIntoFrame(Host);
end;

procedure CmdProps(Host: TFPHost);
begin
  ShowFrameProps(Host);
end;

procedure CmdRemove(Host: TFPHost);
var
  P: TMacroParams;
  K: Integer;
begin
  K := ActiveFrame(Host);
  if K < 0 then Exit;
  P := TMacroParams.Create;
  try
    P.SetInt('index', K);
    P.SetBool('off', True);
    Run(Host, FrameSetId, P, 'Remove Frame');
  finally
    P.Free;
  end;
end;

initialization
  RegisterCommand('Object', 'Frame', 'New Frame...', 0, fnDoc, CmdNew);
  RegisterCommand('Object', 'Frame', 'Convert to Frame', 0, fnDoc, CmdConvert);
  RegisterCommand('Object', 'Frame', 'Place Image into Frame...', 0, fnDoc, CmdPlace);
  RegisterCommand('Object', 'Frame', 'Frame Properties...', 0, fnDoc, CmdProps);
  RegisterCommand('Object', 'Frame', 'Remove Frame', 0, fnDoc, CmdRemove);

end.
