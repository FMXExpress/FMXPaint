unit FPFrames;

(*
  FMXPaint - picture frames and edge masks (UI for ImgFrames).

  Effects > Frames > Picture Frame...
    A gallery of the procedural frame styles: a list with a live thumbnail
    of each style rendered on a small copy of the picture, a large preview
    of the chosen style, and its settings (width, roughness, seed, colours,
    cut-out edge, expand canvas). OK applies it with undo.
  Mask > Edge Masks > Rounded... / Torn... / Vignette...
    Builds an edge-shaped selection, combined with the current one.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Edit,
  FMX.ListBox, FMX.Layouts, FMX.SpinBox, FMX.Objects,
  ImgCore, ImgMask, ImgFrames, FPBridge, FPDialogs, FPPlugins;

(* frame gallery; True on OK. P and Expand are in/out. *)
function DlgPictureFrame(Doc: TImgDocument; var P: TFrameParams; var Expand: Boolean): Boolean;
(* edge mask settings; True on OK *)
function DlgEdgeMask(Doc: TImgDocument; Kind: TEdgeMaskKind; var Size, Roughness, Seed: Integer;
  var Op: TMaskOp): Boolean;
(* a sensible frame width for a document of this size *)
function DefaultFrameWidth(Doc: TImgDocument): Integer;

implementation

const
  ThumbSide = 96;
  PreviewW = 440;
  PreviewH = 330;

function DefaultFrameWidth(Doc: TImgDocument): Integer;
begin
  if Doc = nil then Exit(32);
  Result := Max(4, Round(Min(Doc.Width, Doc.Height) * 0.06));
end;

(* ---------- frame gallery ---------- *)

type
  TFrameDlg = class(TFPDialog)
  private
    FDoc: TImgDocument;
    FParams: array[TFrameStyle] of TFrameParams;
    FStyle: TFrameStyle;
    FThumbSrc, FPrevSrc: TRaster;
    FThumbFactor, FPrevFactor: Single;
    FList: TListBox;
    FThumbs: array[TFrameStyle] of TImage;
    FPreview: TImage;
    FWidth, FSeed: TSpinBox;
    FRough: TTrackBar;
    FRoughVal: TLabel;
    FColor1, FColor2: TRectangle;
    FColor2Lbl: TLabel;
    FCut, FExpand: TCheckBox;
    FInfo: TLabel;
    FLoading: Boolean;
    procedure BuildSources;
    procedure RenderThumb(S: TFrameStyle);
    procedure RenderThumbs;
    procedure RenderPreview;
    procedure LoadControls;
    procedure ListChange(Sender: TObject);
    procedure ParamChange(Sender: TObject);
    procedure ExpandChange(Sender: TObject);
    procedure Color1Click(Sender: TObject);
    procedure Color2Click(Sender: TObject);
    procedure RandomClick(Sender: TObject);
  public
    constructor Create(ADoc: TImgDocument; const P: TFrameParams; AExpand: Boolean); reintroduce;
    destructor Destroy; override;
    function Params: TFrameParams;
  end;

constructor TFrameDlg.Create(ADoc: TImgDocument; const P: TFrameParams; AExpand: Boolean);
var
  S: TFrameStyle;
  Item: TListBoxItem;
  Lbl: TLabel;
  Btn: TButton;
  L: TLabel;
  X0: Single;
begin
  inherited CreateDlg('Picture Frame', 800, 560);
  FDoc := ADoc;
  for S := FrameStyleFirst to FrameStyleLast do
  begin
    FParams[S] := DefaultFrameParams(S);
    FParams[S].Width := DefaultFrameWidth(ADoc);
  end;
  FStyle := P.Style;
  FParams[FStyle] := P;

  AddLabel('Styles', 10, 6, 200);
  FList := TListBox.Create(Self);
  FList.Parent := Self;
  FList.SetBounds(10, 28, 300, 522);
  FList.ItemHeight := 84;
  for S := FrameStyleFirst to FrameStyleLast do
  begin
    Item := TListBoxItem.Create(FList);
    Item.Parent := FList;
    Item.Height := 84;
    Item.Text := '';
    FThumbs[S] := TImage.Create(Item);
    FThumbs[S].Parent := Item;
    FThumbs[S].SetBounds(4, 4, 112, 76);
    FThumbs[S].WrapMode := TImageWrapMode.Fit;
    FThumbs[S].HitTest := False;
    Lbl := TLabel.Create(Item);
    Lbl.Parent := Item;
    Lbl.SetBounds(124, 30, 160, 22);
    Lbl.Text := FrameStyleName(S);
    Lbl.HitTest := False;
  end;

  X0 := 325;
  AddLabel('Preview', X0, 6, 200);
  FPreview := TImage.Create(Self);
  FPreview.Parent := Self;
  FPreview.SetBounds(X0, 28, PreviewW, PreviewH);
  FPreview.WrapMode := TImageWrapMode.Fit;

  AddLabel('Width (px)', X0, 368, 80);
  FWidth := AddSpin(X0 + 80, 366, 80, 1, 2000, 32);
  FWidth.OnChange := ParamChange;
  AddLabel('Seed', X0 + 180, 368, 40);
  FSeed := AddSpin(X0 + 220, 366, 80, 0, 99999, 1);
  FSeed.OnChange := ParamChange;
  Btn := AddButton('New Seed', X0 + 308, 364, 80);
  Btn.OnClick := RandomClick;

  AddLabel('Roughness', X0, 400, 80);
  FRough := AddTrack(X0 + 80, 400, 260, 0, 100, 50);
  FRough.OnChange := ParamChange;
  FRoughVal := AddLabel('', X0 + 350, 400, 50);

  AddLabel('Colour', X0, 432, 60);
  FColor1 := TRectangle.Create(Self);
  FColor1.Parent := Self;
  FColor1.SetBounds(X0 + 80, 430, 56, 24);
  FColor1.Cursor := crHandPoint;
  FColor1.OnClick := Color1Click;
  FColor2Lbl := AddLabel('Accent', X0 + 166, 432, 70);
  FColor2 := TRectangle.Create(Self);
  FColor2.Parent := Self;
  FColor2.SetBounds(X0 + 236, 430, 56, 24);
  FColor2.Cursor := crHandPoint;
  FColor2.OnClick := Color2Click;

  FCut := AddCheck('Cut edge (transparent)', X0, 462, False, 190);
  FCut.OnChange := ParamChange;
  FExpand := AddCheck('Expand canvas', X0 + 200, 462, AExpand, 140);
  FExpand.OnChange := ExpandChange;
  L := AddLabel('', X0, 492, 300);
  FInfo := L;

  AddOkCancel('Apply');
  BuildSources;
  RenderThumbs;
  FLoading := True;
  FList.ItemIndex := Ord(FStyle);
  FLoading := False;
  FList.OnChange := ListChange;
  LoadControls;
  RenderPreview;
end;

destructor TFrameDlg.Destroy;
begin
  FThumbSrc.Free;
  FPrevSrc.Free;
  inherited;
end;

procedure TFrameDlg.BuildSources;
var
  Comp: TRaster;
begin
  Comp := TRaster.Create(0, 0);
  try
    FDoc.Composite(Comp, False);
    FThumbSrc := DownscaleRaster(Comp, ThumbSide);
    FPrevSrc := DownscaleRaster(Comp, Max(PreviewW, PreviewH) - 60);
    FThumbFactor := FThumbSrc.Width / Max(1, Comp.Width);
    FPrevFactor := FPrevSrc.Width / Max(1, Comp.Width);
  finally
    Comp.Free;
  end;
end;

procedure TFrameDlg.RenderThumb(S: TFrameStyle);
var
  R: TRaster;
  P: TFrameParams;
begin
  P := ScaleFrameParams(FParams[S], FThumbFactor);
  (* keep the frame readable in a small thumbnail *)
  P.Width := Max(P.Width, 6);
  R := FramePreview(FThumbSrc, P, FExpand.IsChecked);
  try
    RasterToBitmapChecker(R, FThumbs[S].Bitmap);
  finally
    R.Free;
  end;
end;

procedure TFrameDlg.RenderThumbs;
var
  S: TFrameStyle;
begin
  for S := FrameStyleFirst to FrameStyleLast do RenderThumb(S);
end;

procedure TFrameDlg.RenderPreview;
var
  R: TRaster;
  L, T, Rr, B: Integer;
  P: TFrameParams;
begin
  P := FParams[FStyle];
  R := FramePreview(FPrevSrc, ScaleFrameParams(P, FPrevFactor), FExpand.IsChecked);
  try
    RasterToBitmapChecker(R, FPreview.Bitmap);
  finally
    R.Free;
  end;
  if FExpand.IsChecked then
  begin
    FrameMargins(P, L, T, Rr, B);
    FInfo.Text := Format('New size: %d x %d px', [FDoc.Width + L + Rr, FDoc.Height + T + B]);
  end
  else
    FInfo.Text := Format('Size stays %d x %d px', [FDoc.Width, FDoc.Height]);
end;

procedure TFrameDlg.LoadControls;
var
  P: TFrameParams;
begin
  P := FParams[FStyle];
  FLoading := True;
  try
    FWidth.Value := P.Width;
    FSeed.Value := P.Seed;
    FRough.Value := P.Roughness;
    FRoughVal.Text := IntToStr(P.Roughness);
    FColor1.Fill.Color := PixelToAlphaColor(MakePixel(P.Color.R, P.Color.G, P.Color.B));
    FColor2.Fill.Color := PixelToAlphaColor(MakePixel(P.Color2.R, P.Color2.G, P.Color2.B));
    FColor2.Visible := FrameStyleUsesColor2(FStyle);
    FColor2Lbl.Visible := FColor2.Visible;
    case FStyle of
      fsTornPaper: FColor2Lbl.Text := 'Backdrop';
      fsStampEdge, fsFilmStrip: FColor2Lbl.Text := 'Holes';
      fsShadowMat: FColor2Lbl.Text := 'Shadow';
    else
      FColor2Lbl.Text := 'Lines';
    end;
    FCut.IsChecked := P.Transparent;
    FCut.Enabled := FrameStyleCanCut(FStyle);
    if FStyle = fsRoundedCorners then FWidth.Hint := 'Corner radius'
    else FWidth.Hint := 'Frame width';
  finally
    FLoading := False;
  end;
end;

procedure TFrameDlg.ListChange(Sender: TObject);
begin
  if FLoading or (FList.ItemIndex < 0) then Exit;
  FStyle := TFrameStyle(FList.ItemIndex);
  LoadControls;
  RenderPreview;
end;

procedure TFrameDlg.ParamChange(Sender: TObject);
var
  P: TFrameParams;
  OldW: Integer;
  S: TFrameStyle;
begin
  if FLoading then Exit;
  P := FParams[FStyle];
  OldW := P.Width;
  P.Width := Max(1, Round(FWidth.Value));
  P.Seed := Round(FSeed.Value);
  P.Roughness := Round(FRough.Value);
  P.Transparent := FCut.IsChecked;
  FRoughVal.Text := IntToStr(P.Roughness);
  FParams[FStyle] := P;
  if P.Width <> OldW then
  begin
    (* one width for all styles keeps the thumbnails comparable *)
    for S := FrameStyleFirst to FrameStyleLast do
      FParams[S].Width := P.Width;
    RenderThumbs;
  end
  else
    RenderThumb(FStyle);
  RenderPreview;
end;

procedure TFrameDlg.ExpandChange(Sender: TObject);
begin
  RenderThumbs;
  RenderPreview;
end;

procedure TFrameDlg.Color1Click(Sender: TObject);
var
  C: TPixel;
begin
  C := FParams[FStyle].Color;
  if DlgPickColor(C, 'Frame Colour') then
  begin
    C.A := 255;
    FParams[FStyle].Color := C;
    LoadControls;
    RenderThumb(FStyle);
    RenderPreview;
  end;
end;

procedure TFrameDlg.Color2Click(Sender: TObject);
var
  C: TPixel;
  A: Byte;
begin
  C := FParams[FStyle].Color2;
  A := C.A;
  if DlgPickColor(C, 'Accent Colour') then
  begin
    C.A := A;   (* the shadow keeps its strength *)
    FParams[FStyle].Color2 := C;
    LoadControls;
    RenderThumb(FStyle);
    RenderPreview;
  end;
end;

procedure TFrameDlg.RandomClick(Sender: TObject);
begin
  FSeed.Value := Random(99999);
end;

function TFrameDlg.Params: TFrameParams;
begin
  Result := FParams[FStyle];
end;

function DlgPictureFrame(Doc: TImgDocument; var P: TFrameParams; var Expand: Boolean): Boolean;
var
  D: TFrameDlg;
begin
  D := TFrameDlg.Create(Doc, P, Expand);
  try
    Result := D.Execute;
    if Result then
    begin
      P := D.Params;
      Expand := D.FExpand.IsChecked;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- edge mask dialog ---------- *)

type
  TEdgeDlg = class(TFPDialog)
  private
    FDoc: TImgDocument;
    FKind: TEdgeMaskKind;
    FSize, FSeed: TSpinBox;
    FRough: TTrackBar;
    FOp: TComboBox;
    FPreview: TImage;
    FFactor: Single;
    procedure Changed(Sender: TObject);
  public
    constructor Create(ADoc: TImgDocument; AKind: TEdgeMaskKind; ASize, ARough, ASeed: Integer;
      AOp: TMaskOp); reintroduce;
  end;

constructor TEdgeDlg.Create(ADoc: TImgDocument; AKind: TEdgeMaskKind; ASize, ARough, ASeed: Integer;
  AOp: TMaskOp);
var
  SizeCap: string;
begin
  inherited CreateDlg(EdgeMaskName(AKind) + ' Edge Mask', 520, 290);
  FDoc := ADoc;
  FKind := AKind;
  case AKind of
    emRounded: SizeCap := 'Corner radius';
    emTorn: SizeCap := 'Tear depth';
  else
    SizeCap := 'Fade width';
  end;
  AddLabel(SizeCap, 10, 14, 100);
  FSize := AddSpin(110, 12, 90, 1, 5000, ASize);
  FSize.OnChange := Changed;
  AddLabel('Roughness', 10, 48, 100);
  FRough := AddTrack(110, 48, 120, 0, 100, ARough);
  FRough.OnChange := Changed;
  FRough.Enabled := AKind <> emRounded;
  AddLabel('Seed', 10, 82, 100);
  FSeed := AddSpin(110, 80, 90, 0, 99999, ASeed);
  FSeed.OnChange := Changed;
  FSeed.Enabled := AKind <> emRounded;
  AddLabel('Combine', 10, 116, 100);
  FOp := AddCombo(110, 114, 120, ['Replace', 'Add', 'Subtract', 'Intersect'], Ord(AOp));
  FPreview := TImage.Create(Self);
  FPreview.Parent := Self;
  FPreview.SetBounds(250, 10, 260, 220);
  FPreview.WrapMode := TImageWrapMode.Fit;
  FFactor := Min(1.0, 240 / Max(1, Max(ADoc.Width, ADoc.Height)));
  AddOkCancel;
  Changed(nil);
end;

procedure TEdgeDlg.Changed(Sender: TObject);
var
  W, H, X, Y: Integer;
  M: TMask;
  R: TRaster;
  V: Byte;
begin
  W := Max(1, Round(FDoc.Width * FFactor));
  H := Max(1, Round(FDoc.Height * FFactor));
  M := MakeEdgeMask(W, H, FKind, Max(1, Round(FSize.Value * FFactor)), Round(FRough.Value),
    Round(FSeed.Value));
  R := TRaster.Create(W, H);
  try
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        V := M[X, Y];
        R[X, Y] := MakePixel(V, V, V);
      end;
    RasterToBitmap(R, FPreview.Bitmap);
  finally
    R.Free;
    M.Free;
  end;
end;

function DlgEdgeMask(Doc: TImgDocument; Kind: TEdgeMaskKind; var Size, Roughness, Seed: Integer;
  var Op: TMaskOp): Boolean;
var
  D: TEdgeDlg;
begin
  D := TEdgeDlg.Create(Doc, Kind, Size, Roughness, Seed, Op);
  try
    Result := D.Execute;
    if Result then
    begin
      Size := Max(1, Round(D.FSize.Value));
      Roughness := Round(D.FRough.Value);
      Seed := Round(D.FSeed.Value);
      if D.FOp.ItemIndex >= 0 then Op := TMaskOp(D.FOp.ItemIndex);
    end;
  finally
    D.Free;
  end;
end;

(* ---------- commands ---------- *)

var
  GFrame: TFrameParams;
  GFrameSet: Boolean = False;
  GExpand: Boolean = False;
  GEdgeSize: array[TEdgeMaskKind] of Integer;
  GEdgeRough: Integer = 50;
  GEdgeSeed: Integer = 1;
  GEdgeOp: TMaskOp = moReplace;

procedure CmdPictureFrame(Host: TFPHost);
var
  P: TFrameParams;
  E: Boolean;
begin
  if GFrameSet then P := GFrame
  else
  begin
    P := DefaultFrameParams(fsSolidMat);
    P.Width := DefaultFrameWidth(Host.Doc);
  end;
  E := GExpand;
  if not DlgPictureFrame(Host.Doc, P, E) then Exit;
  GFrame := P;
  GFrameSet := True;
  GExpand := E;
  Host.Undo.Push('Picture Frame');
  ApplyFrame(Host.Doc, P, E);
  Host.Doc.Changed;
  Host.DocChanged;
  Host.SetStatus('Frame: ' + FrameStyleName(P.Style));
end;

procedure RunEdge(Host: TFPHost; K: TEdgeMaskKind);
var
  Size, R, S: Integer;
  Op: TMaskOp;
begin
  Size := GEdgeSize[K];
  if Size <= 0 then Size := DefaultFrameWidth(Host.Doc) * 2;
  R := GEdgeRough; S := GEdgeSeed; Op := GEdgeOp;
  if not DlgEdgeMask(Host.Doc, K, Size, R, S, Op) then Exit;
  GEdgeSize[K] := Size; GEdgeRough := R; GEdgeSeed := S; GEdgeOp := Op;
  Host.Undo.Push(EdgeMaskName(K) + ' Edge Mask');
  ApplyEdgeMask(Host.Doc, K, Size, R, S, Op);
  Host.DocChanged;
end;

procedure CmdEdgeRounded(Host: TFPHost);
begin
  RunEdge(Host, emRounded);
end;

procedure CmdEdgeTorn(Host: TFPHost);
begin
  RunEdge(Host, emTorn);
end;

procedure CmdEdgeVignette(Host: TFPHost);
begin
  RunEdge(Host, emVignette);
end;

initialization
  RegisterCommand('Effects', 'Frames', 'Picture Frame...', 0, fnDoc, CmdPictureFrame);
  RegisterCommand('Mask', 'Edge Masks', 'Rounded...', 0, fnDoc, CmdEdgeRounded);
  RegisterCommand('Mask', 'Edge Masks', 'Torn...', 0, fnDoc, CmdEdgeTorn);
  RegisterCommand('Mask', 'Edge Masks', 'Vignette...', 0, fnDoc, CmdEdgeVignette);

end.
