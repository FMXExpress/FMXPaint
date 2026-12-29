unit FPAnimation;

(*
  FMXPaint - Animation panel and GIF animation commands.

  Each object of the document is one frame (see src/ImgAnim.pas for the
  frame model and how delays / loop / background mode are stored in object
  names).

  Panel "Animation":
  - preview at panel width (plays from a cache of pre-rendered frames on a
    TTimer; playing never changes the document)
  - Play / Pause / Stop / Prev / Next, Loop, Onion skin, Background in all
    frames, FPS read-out
  - filmstrip of frame thumbnails (horizontal scroll), each with a delay box
  - Add Frame (duplicates the active object), Delete Frame, Tween...,
    Move left / right

  Commands:
    Web > Animation > Export Animated GIF...
    Web > Animation > Import GIF as Frames...
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Objects, FMX.StdCtrls,
  FMX.Layouts, FMX.EditBox, FMX.SpinBox, FMX.ListBox, FMX.Dialogs,
  ImgCore, ImgGif, ImgAnim, FPBridge, FPPlugins, FPDialogs;

type
  TAnimCell = class(TRectangle)
  public
    Thumb: TImage;
    Title: TLabel;
    Delay: TSpinBox;
    Frame: Integer;
  end;

  TAnimPanel = class(TLayout)
  private
    FHost: TFPHost;
    FPreviewBox: TRectangle;
    FPreview: TImage;
    FBtnPlay, FBtnPause, FBtnStop, FBtnPrev, FBtnNext: TButton;
    FChkLoop, FChkOnion, FChkBg: TCheckBox;
    FFps: TLabel;
    FStrip: THorzScrollBox;
    FCells: array of TAnimCell;
    FBtnAdd, FBtnDel, FBtnTween, FBtnLeft, FBtnRight: TButton;
    FInfo: TLabel;
    FTimer: TTimer;
    FPlaying, FPaused: Boolean;
    FPlayFrame: Integer;
    FCache: array of TBitmap;
    FCacheValid: Boolean;
    FUpdating: Boolean;
    FFpsStart: Cardinal;
    FFpsCount: Integer;
    FLastActive: Integer;
    procedure ScrollToActive;
    function Doc: TImgDocument;
    function CurrentFrame: Integer;
    function MakeButton(AParent: TFmxObject; const AText: string; AWidth: Single;
      AClick: TNotifyEvent): TButton;
    function MakeRow(AHeight: Single): TLayout;
    procedure ClearCache;
    procedure BuildCache;
    procedure PreviewSize(out PW, PH: Integer);
    procedure ShowStill;
    procedure ShowCached(Frame: Integer);
    procedure RebuildCells(N: Integer);
    procedure UpdateCells;
    procedure UpdateInfo;
    procedure UpdateButtons;
    procedure SelectFrame(Frame: Integer);
    procedure ApplyChange(const UndoName: string);
    procedure PlayClick(Sender: TObject);
    procedure PauseClick(Sender: TObject);
    procedure StopClick(Sender: TObject);
    procedure PrevClick(Sender: TObject);
    procedure NextClick(Sender: TObject);
    procedure LoopChange(Sender: TObject);
    procedure OnionChange(Sender: TObject);
    procedure BgChange(Sender: TObject);
    procedure AddClick(Sender: TObject);
    procedure DelClick(Sender: TObject);
    procedure TweenClick(Sender: TObject);
    procedure LeftClick(Sender: TObject);
    procedure RightClick(Sender: TObject);
    procedure CellClick(Sender: TObject);
    procedure DelayChange(Sender: TObject);
    procedure Tick(Sender: TObject);
    procedure StopPlayback;
  protected
    procedure Resize; override;
  public
    constructor CreatePanel(AOwner: TComponent; AHost: TFPHost);
    destructor Destroy; override;
    procedure DocChanged;
    property Playing: Boolean read FPlaying;
  end;

(* dialogs, also usable on their own *)
function DlgAnimTween(Doc: TImgDocument; var IndexA, IndexB, Count: Integer;
  var Mode: TAnimTweenMode): Boolean;
function DlgAnimExport(Doc: TImgDocument; var Opts: TAnimExportOptions): Boolean;
procedure CmdExportAnimatedGif(Host: TFPHost);
procedure CmdImportGifFrames(Host: TFPHost);

implementation

const
  CellW = 88;
  CellH = 112;
  ThumbW = 80;
  ThumbH = 60;
  clCellActive = $FFBFD9FF;
  clCellNormal = $FFF2F2F2;
  clCellStroke = $FF9A9A9A;
  clCellActiveStroke = $FF1E78D6;

(* ---------- TAnimPanel ---------- *)

constructor TAnimPanel.CreatePanel(AOwner: TComponent; AHost: TFPHost);
var
  Row: TLayout;
begin
  inherited Create(AOwner);
  FHost := AHost;
  FPlayFrame := 0;

  FPreviewBox := TRectangle.Create(Self);
  FPreviewBox.Parent := Self;
  FPreviewBox.Align := TAlignLayout.Top;
  FPreviewBox.Height := 180;
  FPreviewBox.Margins.Rect := RectF(4, 4, 4, 2);
  FPreviewBox.Fill.Color := $FF505050;
  FPreviewBox.Stroke.Color := $FF303030;
  FPreview := TImage.Create(Self);
  FPreview.Parent := FPreviewBox;
  FPreview.Align := TAlignLayout.Client;
  FPreview.Margins.Rect := RectF(2, 2, 2, 2);
  FPreview.WrapMode := TImageWrapMode.Fit;
  FPreview.HitTest := False;

  Row := MakeRow(30);
  Row.Position.Y := 1000;
  FBtnPlay := MakeButton(Row, 'Play', 52, PlayClick);
  FBtnPause := MakeButton(Row, 'Pause', 52, PauseClick);
  FBtnStop := MakeButton(Row, 'Stop', 52, StopClick);
  FBtnPrev := MakeButton(Row, '< Prev', 58, PrevClick);
  FBtnNext := MakeButton(Row, 'Next >', 58, NextClick);

  Row := MakeRow(24);
  Row.Position.Y := 1100;
  FChkLoop := TCheckBox.Create(Self);
  FChkLoop.Parent := Row;
  FChkLoop.Align := TAlignLayout.Left;
  FChkLoop.Width := 60;
  FChkLoop.Text := 'Loop';
  FChkLoop.IsChecked := True;
  FChkLoop.OnChange := LoopChange;
  FChkOnion := TCheckBox.Create(Self);
  FChkOnion.Parent := Row;
  FChkOnion.Align := TAlignLayout.Left;
  FChkOnion.Position.X := 100;
  FChkOnion.Width := 96;
  FChkOnion.Text := 'Onion skin';
  FChkOnion.OnChange := OnionChange;
  FFps := TLabel.Create(Self);
  FFps.Parent := Row;
  FFps.Align := TAlignLayout.Client;
  FFps.StyledSettings := FFps.StyledSettings - [TStyledSetting.Other];
  FFps.TextSettings.HorzAlign := TTextAlign.Trailing;
  FFps.Margins.Right := 6;
  FFps.Text := '';

  Row := MakeRow(24);
  Row.Position.Y := 1200;
  FChkBg := TCheckBox.Create(Self);
  FChkBg.Parent := Row;
  FChkBg.Align := TAlignLayout.Client;
  FChkBg.Text := 'Background (first object) in every frame';
  FChkBg.OnChange := BgChange;

  FStrip := THorzScrollBox.Create(Self);
  FStrip.Parent := Self;
  FStrip.Align := TAlignLayout.Top;
  FStrip.Position.Y := 1300;
  FStrip.Height := CellH + 20;
  FStrip.Margins.Rect := RectF(4, 4, 4, 2);

  Row := MakeRow(30);
  Row.Position.Y := 1400;
  FBtnAdd := MakeButton(Row, 'Add Frame', 82, AddClick);
  FBtnDel := MakeButton(Row, 'Delete', 62, DelClick);
  FBtnTween := MakeButton(Row, 'Tween...', 70, TweenClick);

  Row := MakeRow(30);
  Row.Position.Y := 1500;
  FBtnLeft := MakeButton(Row, '<< Move', 74, LeftClick);
  FBtnRight := MakeButton(Row, 'Move >>', 74, RightClick);

  FInfo := TLabel.Create(Self);
  FInfo.Parent := Self;
  FInfo.Align := TAlignLayout.Top;
  FInfo.Position.Y := 1600;
  FInfo.Height := 58;
  FInfo.Margins.Rect := RectF(8, 4, 6, 2);
  FInfo.WordWrap := True;
  FInfo.StyledSettings := FInfo.StyledSettings - [TStyledSetting.Other];
  FInfo.TextSettings.VertAlign := TTextAlign.Leading;
  FLastActive := -1;

  FTimer := TTimer.Create(Self);
  FTimer.Enabled := False;
  FTimer.OnTimer := Tick;
end;

destructor TAnimPanel.Destroy;
begin
  if FTimer <> nil then FTimer.Enabled := False;
  ClearCache;
  inherited;
end;

function TAnimPanel.MakeRow(AHeight: Single): TLayout;
begin
  Result := TLayout.Create(Self);
  Result.Parent := Self;
  Result.Align := TAlignLayout.Top;
  Result.Height := AHeight;
  Result.Margins.Rect := RectF(4, 3, 4, 0);
end;

function TAnimPanel.MakeButton(AParent: TFmxObject; const AText: string; AWidth: Single;
  AClick: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := AParent;
  Result.Align := TAlignLayout.Left;
  Result.Position.X := 10000;
  Result.Width := AWidth;
  Result.Margins.Right := 3;
  Result.Text := AText;
  Result.OnClick := AClick;
end;

function TAnimPanel.Doc: TImgDocument;
begin
  if FHost = nil then Result := nil else Result := FHost.Doc;
end;

function TAnimPanel.CurrentFrame: Integer;
var
  D: TImgDocument;
begin
  D := Doc;
  if D = nil then Exit(-1);
  Result := AnimFrameOfObject(D, D.ActiveIndex);
  if Result < 0 then Result := 0;
  if Result >= AnimFrameCount(D) then Result := AnimFrameCount(D) - 1;
end;

procedure TAnimPanel.Resize;
begin
  inherited;
  if FInfo <> nil then DocChanged;
end;

procedure TAnimPanel.PreviewSize(out PW, PH: Integer);
var
  D: TImgDocument;
  AW: Single;
begin
  D := Doc;
  AW := Max(60, Width - 16);
  if (D = nil) or (D.Width < 1) then
  begin
    PW := Round(AW); PH := 120;
    Exit;
  end;
  PW := Round(AW);
  PH := Round(AW * D.Height / D.Width);
  if PH > 240 then
  begin
    PH := 240;
    PW := Max(1, Round(240 * D.Width / D.Height));
  end;
  if PH < 40 then PH := 40;
end;

procedure TAnimPanel.ClearCache;
var
  I: Integer;
begin
  for I := 0 to High(FCache) do FCache[I].Free;
  SetLength(FCache, 0);
  FCacheValid := False;
end;

procedure TAnimPanel.BuildCache;
var
  D: TImgDocument;
  I, N, PW, PH: Integer;
  R, T: TRaster;
begin
  ClearCache;
  D := Doc;
  if D = nil then Exit;
  N := AnimFrameCount(D);
  PreviewSize(PW, PH);
  SetLength(FCache, N);
  R := TRaster.Create(0, 0);
  try
    for I := 0 to N - 1 do
    begin
      AnimRenderFrame(D, I, R);
      T := MakeThumbnail(R, PW, PH);
      try
        FCache[I] := TBitmap.Create;
        RasterToBitmap(T, FCache[I]);
      finally
        T.Free;
      end;
    end;
  finally
    R.Free;
  end;
  FCacheValid := True;
end;

procedure TAnimPanel.ShowCached(Frame: Integer);
begin
  if not FCacheValid then BuildCache;
  if (Frame >= 0) and (Frame < Length(FCache)) then
    FPreview.Bitmap.Assign(FCache[Frame]);
end;

procedure TAnimPanel.ShowStill;
var
  D: TImgDocument;
  R, T: TRaster;
  PW, PH, F: Integer;
begin
  D := Doc;
  if D = nil then
  begin
    FPreview.Bitmap.SetSize(1, 1);
    FPreview.Bitmap.Clear(0);
    Exit;
  end;
  F := CurrentFrame;
  PreviewSize(PW, PH);
  R := TRaster.Create(0, 0);
  try
    if FChkOnion.IsChecked then AnimRenderOnion(D, F, R, 1, 1, 110)
    else AnimRenderFrame(D, F, R);
    T := MakeThumbnail(R, PW, PH);
    try
      RasterToBitmap(T, FPreview.Bitmap);
    finally
      T.Free;
    end;
  finally
    R.Free;
  end;
end;

procedure TAnimPanel.RebuildCells(N: Integer);
var
  I: Integer;
  C: TAnimCell;
begin
  for I := 0 to High(FCells) do FCells[I].Free;
  SetLength(FCells, N);
  FLastActive := -1;
  for I := 0 to N - 1 do
  begin
    C := TAnimCell.Create(Self);
    C.Parent := FStrip;
    C.SetBounds(4 + I * (CellW + 4), 2, CellW, CellH);
    C.Frame := I;
    C.Tag := I;
    C.XRadius := 3;
    C.YRadius := 3;
    C.Fill.Color := clCellNormal;
    C.Stroke.Color := clCellStroke;
    C.HitTest := True;
    C.OnClick := CellClick;
    C.Cursor := crHandPoint;

    C.Thumb := TImage.Create(C);
    C.Thumb.Parent := C;
    C.Thumb.SetBounds((CellW - ThumbW) / 2, 4, ThumbW, ThumbH);
    C.Thumb.WrapMode := TImageWrapMode.Center;
    C.Thumb.HitTest := False;

    C.Title := TLabel.Create(C);
    C.Title.Parent := C;
    C.Title.SetBounds(2, ThumbH + 5, CellW - 4, 18);
    C.Title.StyledSettings := C.Title.StyledSettings - [TStyledSetting.Other, TStyledSetting.Size];
    C.Title.TextSettings.HorzAlign := TTextAlign.Center;
    C.Title.TextSettings.Font.Size := 11;
    C.Title.HitTest := False;

    C.Delay := TSpinBox.Create(C);
    C.Delay.Parent := C;
    C.Delay.SetBounds(4, ThumbH + 24, CellW - 8, 22);
    C.Delay.Min := AnimMinDelayMs;
    C.Delay.Max := 60000;
    C.Delay.Increment := 10;
    C.Delay.Tag := I;
    C.Delay.Value := AnimDefaultDelayMs;
    C.Delay.OnChange := DelayChange;
    FCells[I] := C;
  end;
end;

procedure TAnimPanel.UpdateCells;
var
  D: TImgDocument;
  I, N, Cur: Integer;
  R, T: TRaster;
  C: TAnimCell;
  B: string;
  Tags: TAnimTags;
begin
  D := Doc;
  if D = nil then N := 0 else N := AnimFrameCount(D);
  if N <> Length(FCells) then RebuildCells(N);
  if N = 0 then Exit;
  Cur := AnimFrameOfObject(D, D.ActiveIndex);
  R := TRaster.Create(0, 0);
  try
    for I := 0 to N - 1 do
    begin
      C := FCells[I];
      AnimRenderFrame(D, I, R);
      T := MakeThumbnail(R, ThumbW, ThumbH);
      try
        RasterToBitmap(T, C.Thumb.Bitmap);
      finally
        T.Free;
      end;
      AnimParseName(D[AnimFrameObjectIndex(D, I)].Name, B, Tags);
      C.Title.Text := Format('%d  %s', [I + 1, B]);
      if not C.Delay.IsFocused then
        if Round(C.Delay.Value) <> AnimFrameDelay(D[AnimFrameObjectIndex(D, I)]) then
          C.Delay.Value := AnimFrameDelay(D[AnimFrameObjectIndex(D, I)]);
      if I = Cur then
      begin
        C.Fill.Color := clCellActive;
        C.Stroke.Color := clCellActiveStroke;
        C.Stroke.Thickness := 2;
      end
      else
      begin
        C.Fill.Color := clCellNormal;
        C.Stroke.Color := clCellStroke;
        C.Stroke.Thickness := 1;
      end;
    end;
  finally
    R.Free;
  end;
end;

procedure TAnimPanel.ScrollToActive;
var
  F: Integer;
  X0, X1, VX: Single;
begin
  (* only when the active frame changed, so a manual scroll is not undone *)
  F := CurrentFrame;
  if (F = FLastActive) or (F < 0) or (F >= Length(FCells)) then Exit;
  FLastActive := F;
  X0 := FCells[F].Position.X - 4;
  X1 := FCells[F].Position.X + CellW + 4;
  VX := FStrip.ViewportPosition.X;
  if X0 < VX then VX := X0
  else if X1 > VX + FStrip.Width then VX := X1 - FStrip.Width;
  FStrip.ViewportPosition := PointF(Max(0, VX), 0);
end;

procedure TAnimPanel.UpdateInfo;
var
  D: TImgDocument;
  F, N: Integer;
  S: string;
begin
  D := Doc;
  if D = nil then
  begin
    FInfo.Text := 'No image open.';
    FFps.Text := '';
    Exit;
  end;
  N := AnimFrameCount(D);
  if FPlaying or FPaused then F := FPlayFrame else F := CurrentFrame;
  S := Format('Frame %d of %d - %d ms. One loop: %.2f s', [F + 1, N,
    AnimFrameDelay(D[AnimFrameObjectIndex(D, F)]), AnimTotalMs(D) / 1000]);
  if AnimLoopCount(D) = 0 then S := S + ', loops forever.'
  else S := S + Format(', plays %d time(s).', [AnimLoopCount(D)]);
  if FPlaying then S := S + ' Playing.' else if FPaused then S := S + ' Paused.';
  FInfo.Text := S;
  if not FPlaying then
    FFps.Text := Format('%.1f fps (avg)', [AnimNominalFps(D)]);
end;

procedure TAnimPanel.UpdateButtons;
var
  D: TImgDocument;
  N, F: Integer;
begin
  D := Doc;
  if D = nil then N := 0 else N := AnimFrameCount(D);
  F := CurrentFrame;
  FBtnPlay.Enabled := (N > 1) and not FPlaying;
  FBtnPause.Enabled := FPlaying;
  FBtnStop.Enabled := FPlaying or FPaused;
  FBtnPrev.Enabled := N > 1;
  FBtnNext.Enabled := N > 1;
  FBtnAdd.Enabled := (D <> nil) and not FPlaying;
  FBtnDel.Enabled := (N > 1) and not FPlaying;
  FBtnTween.Enabled := (N > 1) and not FPlaying;
  FBtnLeft.Enabled := (F > 0) and not FPlaying;
  FBtnRight.Enabled := (F >= 0) and (F < N - 1) and not FPlaying;
  FChkBg.Enabled := (D <> nil) and (D.Count > 1) and not FPlaying;
end;

procedure TAnimPanel.DocChanged;
var
  D: TImgDocument;
  PW, PH: Integer;
begin
  if FUpdating then Exit;
  FUpdating := True;
  try
    D := Doc;
    PreviewSize(PW, PH);
    FPreviewBox.Height := PH + 6;
    if D <> nil then
    begin
      FChkBg.IsChecked := AnimKeepBackground(D);
      FChkLoop.IsChecked := AnimLoopCount(D) = 0;
    end;
    if FPlaying or FPaused then
    begin
      if (D = nil) or (AnimFrameCount(D) <> Length(FCache)) then StopPlayback
      else
      begin
        FCacheValid := False;
        ShowCached(FPlayFrame);
      end;
    end;
    UpdateCells;
    ScrollToActive;
    if not (FPlaying or FPaused) then ShowStill;
    UpdateInfo;
    UpdateButtons;
  finally
    FUpdating := False;
  end;
end;

procedure TAnimPanel.ApplyChange(const UndoName: string);
begin
  (* called after the change; the undo snapshot was pushed before *)
  Doc.Changed;
  FHost.DocChanged;
  FHost.SetStatus(UndoName);
end;

procedure TAnimPanel.SelectFrame(Frame: Integer);
var
  D: TImgDocument;
begin
  D := Doc;
  if D = nil then Exit;
  Frame := EnsureRange(Frame, 0, AnimFrameCount(D) - 1);
  D.ActiveIndex := AnimFrameObjectIndex(D, Frame);
  FHost.DocChanged;
end;

procedure TAnimPanel.PlayClick(Sender: TObject);
var
  D: TImgDocument;
begin
  D := Doc;
  if (D = nil) or (AnimFrameCount(D) < 1) then Exit;
  if not FPaused then FPlayFrame := CurrentFrame;
  BuildCache;
  FPlaying := True;
  FPaused := False;
  FFpsStart := TThread.GetTickCount;
  FFpsCount := 1;
  ShowCached(FPlayFrame);
  FTimer.Interval := AnimFrameDelay(D[AnimFrameObjectIndex(D, FPlayFrame)]);
  FTimer.Enabled := True;
  FFps.Text := '';
  UpdateInfo;
  UpdateButtons;
end;

procedure TAnimPanel.PauseClick(Sender: TObject);
begin
  if not FPlaying then Exit;
  FTimer.Enabled := False;
  FPlaying := False;
  FPaused := True;
  UpdateInfo;
  UpdateButtons;
end;

procedure TAnimPanel.StopPlayback;
begin
  FTimer.Enabled := False;
  FPlaying := False;
  FPaused := False;
  ClearCache;
end;

procedure TAnimPanel.StopClick(Sender: TObject);
begin
  StopPlayback;
  ShowStill;
  UpdateInfo;
  UpdateButtons;
end;

procedure TAnimPanel.Tick(Sender: TObject);
var
  D: TImgDocument;
  N: Integer;
  El: Cardinal;
begin
  D := Doc;
  if (D = nil) or not FPlaying then
  begin
    FTimer.Enabled := False;
    Exit;
  end;
  N := AnimFrameCount(D);
  Inc(FPlayFrame);
  if FPlayFrame >= N then
  begin
    if not FChkLoop.IsChecked then
    begin
      (* play once, then rest on the last frame *)
      FPlayFrame := N - 1;
      FTimer.Enabled := False;
      FPlaying := False;
      FPaused := True;
      UpdateInfo;
      UpdateButtons;
      Exit;
    end;
    FPlayFrame := 0;
  end;
  ShowCached(FPlayFrame);
  FTimer.Interval := AnimFrameDelay(D[AnimFrameObjectIndex(D, FPlayFrame)]);
  Inc(FFpsCount);
  El := TThread.GetTickCount - FFpsStart;
  if El >= 500 then
  begin
    FFps.Text := Format('%.1f fps', [FFpsCount * 1000 / El]);
    if El > 3000 then
    begin
      FFpsStart := TThread.GetTickCount;
      FFpsCount := 0;
    end;
  end;
  UpdateInfo;
end;

procedure TAnimPanel.PrevClick(Sender: TObject);
var
  N: Integer;
begin
  if Doc = nil then Exit;
  N := AnimFrameCount(Doc);
  if FPlaying or FPaused then
  begin
    if FPlaying then PauseClick(nil);
    FPlayFrame := (FPlayFrame - 1 + N) mod N;
    ShowCached(FPlayFrame);
    UpdateInfo;
  end
  else
    SelectFrame((CurrentFrame - 1 + N) mod N);
end;

procedure TAnimPanel.NextClick(Sender: TObject);
var
  N: Integer;
begin
  if Doc = nil then Exit;
  N := AnimFrameCount(Doc);
  if FPlaying or FPaused then
  begin
    if FPlaying then PauseClick(nil);
    FPlayFrame := (FPlayFrame + 1) mod N;
    ShowCached(FPlayFrame);
    UpdateInfo;
  end
  else
    SelectFrame((CurrentFrame + 1) mod N);
end;

procedure TAnimPanel.LoopChange(Sender: TObject);
var
  D: TImgDocument;
  Want: Integer;
begin
  D := Doc;
  if FUpdating or (D = nil) then Exit;
  if FChkLoop.IsChecked then Want := 0 else Want := 1;
  if AnimLoopCount(D) = Want then Exit;
  FHost.Undo.Push('Animation Loop');
  AnimSetLoopCount(D, Want);
  ApplyChange('Animation loop changed');
end;

procedure TAnimPanel.OnionChange(Sender: TObject);
begin
  if FUpdating then Exit;
  if not (FPlaying or FPaused) then ShowStill;
end;

procedure TAnimPanel.BgChange(Sender: TObject);
var
  D: TImgDocument;
begin
  D := Doc;
  if FUpdating or (D = nil) then Exit;
  if AnimKeepBackground(D) = FChkBg.IsChecked then Exit;
  StopPlayback;
  FHost.Undo.Push('Animation Background');
  AnimSetKeepBackground(D, FChkBg.IsChecked);
  if AnimFrameOfObject(D, D.ActiveIndex) < 0 then
    D.ActiveIndex := AnimFrameObjectIndex(D, 0);
  ApplyChange('Background mode changed');
end;

procedure TAnimPanel.AddClick(Sender: TObject);
var
  D: TImgDocument;
begin
  D := Doc;
  if D = nil then Exit;
  StopPlayback;
  if AnimFrameOfObject(D, D.ActiveIndex) < 0 then
    D.ActiveIndex := AnimFrameObjectIndex(D, 0);
  FHost.Undo.Push('Add Frame');
  AnimAddFrame(D);
  ApplyChange(Format('Frame added (%d frames)', [AnimFrameCount(D)]));
end;

procedure TAnimPanel.DelClick(Sender: TObject);
var
  D: TImgDocument;
  F: Integer;
begin
  D := Doc;
  if (D = nil) or (AnimFrameCount(D) <= 1) then Exit;
  StopPlayback;
  F := CurrentFrame;
  FHost.Undo.Push('Delete Frame');
  if AnimDeleteFrame(D, F) then
  begin
    D.ActiveIndex := AnimFrameObjectIndex(D, Min(F, AnimFrameCount(D) - 1));
    ApplyChange('Frame deleted');
  end
  else
    FHost.Undo.DiscardLast;
end;

procedure TAnimPanel.TweenClick(Sender: TObject);
var
  D: TImgDocument;
  A, B, K, Done: Integer;
  M: TAnimTweenMode;
begin
  D := Doc;
  if (D = nil) or (AnimFrameCount(D) < 2) then Exit;
  StopPlayback;
  A := CurrentFrame;
  if A >= AnimFrameCount(D) - 1 then A := AnimFrameCount(D) - 2;
  B := A + 1;
  K := 3;
  M := atmAuto;
  if not DlgAnimTween(D, A, B, K, M) then
  begin
    ShowStill;
    Exit;
  end;
  FHost.Undo.Push('Tween Frames');
  Done := AnimTween(D, AnimFrameObjectIndex(D, A), AnimFrameObjectIndex(D, B), K, M);
  if Done = 0 then
  begin
    FHost.Undo.DiscardLast;
    Exit;
  end;
  ApplyChange(Format('%d in-between frames added', [Done]));
end;

procedure TAnimPanel.LeftClick(Sender: TObject);
var
  D: TImgDocument;
begin
  D := Doc;
  if (D = nil) or (CurrentFrame <= 0) then Exit;
  StopPlayback;
  FHost.Undo.Push('Move Frame');
  AnimMoveFrame(D, CurrentFrame, -1);
  ApplyChange('Frame moved');
end;

procedure TAnimPanel.RightClick(Sender: TObject);
var
  D: TImgDocument;
begin
  D := Doc;
  if (D = nil) or (CurrentFrame >= AnimFrameCount(D) - 1) then Exit;
  StopPlayback;
  FHost.Undo.Push('Move Frame');
  AnimMoveFrame(D, CurrentFrame, 1);
  ApplyChange('Frame moved');
end;

procedure TAnimPanel.CellClick(Sender: TObject);
begin
  if Sender is TAnimCell then
  begin
    if FPlaying or FPaused then StopPlayback;
    SelectFrame(TAnimCell(Sender).Frame);
  end;
end;

procedure TAnimPanel.DelayChange(Sender: TObject);
var
  D: TImgDocument;
  F, V: Integer;
  Obj: TImgObject;
begin
  D := Doc;
  if FUpdating or (D = nil) then Exit;
  F := TSpinBox(Sender).Tag;
  if (F < 0) or (F >= AnimFrameCount(D)) then Exit;
  Obj := D[AnimFrameObjectIndex(D, F)];
  V := Round(TSpinBox(Sender).Value);
  if V = AnimFrameDelay(Obj) then Exit;
  FHost.Undo.Push('Frame Delay');
  AnimSetFrameDelay(Obj, V);
  ApplyChange(Format('Frame %d: %d ms', [F + 1, AnimFrameDelay(Obj)]));
end;

(* ---------- panel registration ---------- *)

function MakeAnimPanel(Host: TFPHost; Parent: TFmxObject): TControl;
var
  P: TAnimPanel;
begin
  P := TAnimPanel.CreatePanel(Parent, Host);
  P.Parent := Parent;
  P.Align := TAlignLayout.Client;
  Result := P;
end;

procedure AnimPanelChanged(Host: TFPHost; Panel: TControl);
begin
  if Panel is TAnimPanel then TAnimPanel(Panel).DocChanged;
end;

(* ---------- Tween dialog ---------- *)

type
  TTweenDlg = class(TFPDialog)
  public
    FDoc: TImgDocument;
    FFrom, FTo, FCount: TSpinBox;
    FMode: TComboBox;
    FHint: TLabel;
    procedure Build(Doc: TImgDocument; A, B, K: Integer; M: TAnimTweenMode);
    procedure Changed(Sender: TObject);
  end;

procedure TTweenDlg.Build(Doc: TImgDocument; A, B, K: Integer; M: TAnimTweenMode);
var
  N: Integer;
begin
  FDoc := Doc;
  N := AnimFrameCount(Doc);
  AddLabel('From frame:', 16, 16, 140);
  FFrom := AddSpin(170, 14, 100, 1, N, A + 1);
  AddLabel('To frame:', 16, 48, 140);
  FTo := AddSpin(170, 46, 100, 1, N, B + 1);
  AddLabel('In-between frames:', 16, 80, 140);
  FCount := AddSpin(170, 78, 100, 1, 60, K);
  AddLabel('Method:', 16, 112, 140);
  FMode := AddCombo(170, 110, 200, ['Automatic', 'Cross-fade', 'Move (position)'], Ord(M));
  FHint := AddLabel('', 16, 146, 360);
  FHint.Height := 40;
  FHint.WordWrap := True;
  FFrom.OnChange := Changed;
  FTo.OnChange := Changed;
  FMode.OnChange := Changed;
  AddOkCancel('Tween');
  Changed(nil);
end;

procedure TTweenDlg.Changed(Sender: TObject);
var
  A, B: Integer;
  Same: Boolean;
begin
  A := AnimFrameObjectIndex(FDoc, Round(FFrom.Value) - 1);
  B := AnimFrameObjectIndex(FDoc, Round(FTo.Value) - 1);
  if A = B then
  begin
    FHint.Text := 'Choose two different frames.';
    FOkBtn.Enabled := False;
    Exit;
  end;
  FOkBtn.Enabled := True;
  Same := AnimSameImage(FDoc[A], FDoc[B]);
  case FMode.ItemIndex of
    1: FHint.Text := 'The new frames blend from the first picture to the second.';
    2: FHint.Text := 'Copies of the first frame move towards the second frame''s position.';
  else
    if Same then
      FHint.Text := 'Same picture at different positions: the new frames move it.'
    else
      FHint.Text := 'Different pictures: the new frames cross-fade between them.';
  end;
  FHint.Text := FHint.Text + ' Frames are inserted after the earlier frame.';
end;

function DlgAnimTween(Doc: TImgDocument; var IndexA, IndexB, Count: Integer;
  var Mode: TAnimTweenMode): Boolean;
var
  D: TTweenDlg;
begin
  D := TTweenDlg.CreateDlg('Tween Frames', 390, 240);
  try
    D.Build(Doc, IndexA, IndexB, Count, Mode);
    Result := D.Execute;
    if Result then
    begin
      IndexA := Round(D.FFrom.Value) - 1;
      IndexB := Round(D.FTo.Value) - 1;
      Count := Round(D.FCount.Value);
      if D.FMode.ItemIndex >= 0 then Mode := TAnimTweenMode(D.FMode.ItemIndex);
      Result := IndexA <> IndexB;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- Export dialog ---------- *)

const
  ColorChoices: array[0..7] of Integer = (2, 4, 8, 16, 32, 64, 128, 256);

type
  TExportDlg = class(TFPDialog)
  public
    FDoc: TImgDocument;
    FColors, FDither: TComboBox;
    FOptimize: TCheckBox;
    FLoop: TSpinBox;
    FLossy: TTrackBar;
    FLossyVal: TLabel;
    FPalMode: TComboBox;
    FSize, FDetail: TLabel;
    FTimer: TTimer;
    procedure Build(Doc: TImgDocument; const Opts: TAnimExportOptions);
    procedure Changed(Sender: TObject);
    procedure LossyChanged(Sender: TObject);
    procedure Estimate(Sender: TObject);
    function Options: TAnimExportOptions;
  end;

procedure TExportDlg.Build(Doc: TImgDocument; const Opts: TAnimExportOptions);
var
  I, CI, Loop: Integer;
  Items: array of string;
  L: TLabel;
begin
  FDoc := Doc;
  CI := High(ColorChoices);
  SetLength(Items, Length(ColorChoices));
  for I := 0 to High(ColorChoices) do
  begin
    Items[I] := IntToStr(ColorChoices[I]);
    if ColorChoices[I] = Opts.MaxColors then CI := I;
  end;
  L := AddLabel(Format('%d frames, %d x %d px, one loop %.2f s', [AnimFrameCount(Doc),
    Doc.Width, Doc.Height, AnimTotalMs(Doc) / 1000]), 16, 12, 380);
  L.Height := 22;
  AddLabel('Colours:', 16, 44, 140);
  FColors := AddCombo(170, 42, 120, Items, CI);
  AddLabel('Dithering:', 16, 76, 140);
  FDither := AddCombo(170, 74, 200, ['None', 'Ordered (pattern)', 'Diffusion'], Ord(Opts.Dither));
  FOptimize := AddCheck('Optimise (only changed areas, unchanged pixels transparent)', 16, 108,
    Opts.Optimize, 400);
  AddLabel('Palettes:', 16, 140, 140);
  FPalMode := AddCombo(170, 138, 230, ['Auto (per frame where it helps)', 'One global palette',
    'A palette per frame'], Ord(Opts.PaletteMode));
  AddLabel('Lossy compression:', 16, 174, 150);
  FLossy := AddTrack(170, 172, 190, 0, 200, Opts.Lossy);
  FLossy.Frequency := 10;
  FLossyVal := AddLabel('', 368, 174, 50);
  AddLabel('LZW-guided colour errors (Supergif-style): 0 = exact, 40 = light, 80 = medium, 160+ = strong.',
    16, 204, 410).Height := 20;
  AddLabel('Repeat (0 = forever):', 16, 236, 150);
  if Opts.LoopCount < 0 then Loop := AnimLoopCount(Doc) else Loop := Opts.LoopCount;
  FLoop := AddSpin(170, 234, 100, 0, 65535, Loop);
  AddLabel('Estimated size:', 16, 270, 140);
  FSize := AddLabel('...', 170, 270, 240);
  FDetail := AddLabel('', 16, 294, 410);
  FDetail.Height := 52;
  FDetail.WordWrap := True;
  FColors.OnChange := Changed;
  FDither.OnChange := Changed;
  FOptimize.OnChange := Changed;
  FPalMode.OnChange := Changed;
  FLossy.OnChange := LossyChanged;
  FLoop.OnChange := Changed;
  LossyChanged(nil);
  AddOkCancel('Export...');
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 250;
  FTimer.OnTimer := Estimate;
  FTimer.Enabled := True;
end;

function TExportDlg.Options: TAnimExportOptions;
begin
  Result := AnimDefaultExportOptions;
  if FColors.ItemIndex >= 0 then Result.MaxColors := ColorChoices[FColors.ItemIndex];
  if FDither.ItemIndex >= 0 then Result.Dither := TGifDither(FDither.ItemIndex);
  Result.Optimize := FOptimize.IsChecked;
  if FPalMode.ItemIndex >= 0 then Result.PaletteMode := TGifPaletteMode(FPalMode.ItemIndex);
  Result.Lossy := Round(FLossy.Value);
  Result.LoopCount := Round(FLoop.Value);
end;

procedure TExportDlg.LossyChanged(Sender: TObject);
var
  V: Integer;
begin
  V := Round(FLossy.Value);
  if V = 0 then FLossyVal.Text := 'off' else FLossyVal.Text := IntToStr(V);
  if Sender <> nil then Changed(Sender);
end;

procedure TExportDlg.Changed(Sender: TObject);
begin
  FSize.Text := '...';
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TExportDlg.Estimate(Sender: TObject);
var
  M: TMemoryStream;
  St: TAnimExportStats;
  S: string;
begin
  FTimer.Enabled := False;
  M := TMemoryStream.Create;
  try
    try
      AnimEncodeGif(FDoc, Options, M, St);
      FSize.Text := SizeText(St.Bytes);
      if St.ExactColors then S := 'All colours kept exactly'
      else if St.LocalPalettes > 0 then
        S := Format('Global palette, %d frame(s) with their own', [St.LocalPalettes])
      else if St.SharedPalette then S := 'One shared palette'
      else S := 'A palette per frame';
      if St.PixelsFull > 0 then
        S := S + Format('; %.0f%% of the frame pixels stored', [St.PixelsWritten * 100 / St.PixelsFull]);
      if (St.HoldPixels > 0) and (St.PixelsWritten > 0) then
        S := S + Format(', %.0f%% of them as unchanged', [St.HoldPixels * 100 / St.PixelsWritten]);
      if St.LossyFrames > 0 then
        S := S + Format('; lossy in %d of %d frames', [St.LossyFrames, St.FrameCount]);
      if St.Transparent then S := S + '; transparent';
      FDetail.Text := S + '.';
    except
      on E: Exception do
      begin
        FSize.Text := '-';
        FDetail.Text := E.Message;
      end;
    end;
  finally
    M.Free;
  end;
end;

function DlgAnimExport(Doc: TImgDocument; var Opts: TAnimExportOptions): Boolean;
var
  D: TExportDlg;
begin
  D := TExportDlg.CreateDlg('Export Animated GIF', 440, 390);
  try
    D.Build(Doc, Opts);
    Result := D.Execute;
    if Result then Opts := D.Options;
  finally
    D.FTimer.Enabled := False;
    D.Free;
  end;
end;

(* ---------- commands ---------- *)

procedure CmdExportAnimatedGif(Host: TFPHost);
var
  Opts: TAnimExportOptions;
  Dlg: TSaveDialog;
  FN: string;
begin
  if Host.Doc = nil then Exit;
  Opts := AnimDefaultExportOptions;
  if not DlgAnimExport(Host.Doc, Opts) then Exit;
  Dlg := TSaveDialog.Create(nil);
  try
    Dlg.Filter := 'GIF animation (*.gif)|*.gif';
    Dlg.DefaultExt := 'gif';
    if Host.Doc.FileName <> '' then
      Dlg.FileName := ChangeFileExt(ExtractFileName(Host.Doc.FileName), '.gif')
    else
      Dlg.FileName := 'animation.gif';
    if not Dlg.Execute then Exit;
    FN := Dlg.FileName;
  finally
    Dlg.Free;
  end;
  if ExtractFileExt(FN) = '' then FN := FN + '.gif';
  try
    AnimExportGifFile(Host.Doc, FN, Opts);
    Host.SetStatus(Format('Exported %d frames to %s', [AnimFrameCount(Host.Doc), FN]));
  except
    on E: Exception do
      ShowMessage('Could not export the animation: ' + E.Message);
  end;
end;

procedure CmdImportGifFrames(Host: TFPHost);
var
  Dlg: TOpenDialog;
  D: TImgDocument;
  FN: string;
begin
  Dlg := TOpenDialog.Create(nil);
  try
    Dlg.Filter := 'GIF images (*.gif)|*.gif|All files (*.*)|*.*';
    if not Dlg.Execute then Exit;
    FN := Dlg.FileName;
  finally
    Dlg.Free;
  end;
  try
    D := AnimImportGifFile(FN);
  except
    on E: Exception do
    begin
      ShowMessage('Could not read the GIF: ' + E.Message);
      Exit;
    end;
  end;
  Host.OpenDocument(D, ExtractFileName(FN));
  Host.SetStatus(Format('%s: %d frames', [ExtractFileName(FN), AnimFrameCount(D)]));
end;

initialization
  RegisterCommand('Web', 'Animation', 'Export Animated GIF...', 0, fnDoc, CmdExportAnimatedGif);
  RegisterCommand('Web', 'Animation', 'Import GIF as Frames...', 0, fnNone, CmdImportGifFrames);
  RegisterPanel('Animation', MakeAnimPanel, AnimPanelChanged);

end.
