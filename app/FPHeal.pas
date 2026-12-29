unit FPHeal;

(*
  FMXPaint - Edit > Content-Aware Fill...
  Fills the selection on the active object with texture from the rest of
  the object (ImgHeal). The dialog shows a live preview computed on a
  reduced copy; OK runs the full-size fill on a worker thread, with a
  progress bar and a Cancel button, while the window stays live. The fill
  is computed on a copy, so cancelling changes nothing and a finished fill
  is one undo step.

  The command's parameters are a plain TContentFillOptions record;
  RunContentAwareFill applies them without the dialog.

  hiperf: both apply the fill through the macro command
  edit.content-aware-fill (ImgHealMacro) with Host.RunCommand, so it is
  recorded in macros; the dialog hands the command the result its worker
  thread computed, so the fill is not computed twice.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.Objects,
  FMX.ListBox, FMX.SpinBox,
  ImgCore, ImgHeal, FPBridge, FPDialogs, FPPlugins,
  ImgHiBit, ImgHiPaint, ImgHiHeal, (* hipaint: 16-bit fill *)
  ImgMacro, ImgHealMacro; (* hiperf: the fill runs as the edit.content-aware-fill macro command *)

var
  (* last used options, the dialog's starting point *)
  LastFillOptions: TContentFillOptions;

(* applies the fill to the active object with the document selection;
   Progress may be nil. False when nothing was filled (no selection,
   locked object, cancelled, nothing to sample). *)
function RunContentAwareFill(Host: TFPHost; const Opt: TContentFillOptions;
  Progress: THealProgress): Boolean;
procedure CmdContentAwareFill(Host: TFPHost);

implementation

type
  (* the full-size fill, off the main thread; reads the document's mask,
     which the modal dialog keeps unchanged *)
  TFillThread = class(TThread)
  public
    R: TRaster;
    Hi: TRaster16;   (* hipaint: 16-bit copy of the object in a 16-bit document, else nil *)
    Mask: TMask;
    OffX, OffY: Integer;
    Opt: TContentFillOptions;
    Percent: Integer;
    Cancel: Boolean;
    OK: Boolean;
    function Prog(P: Integer): Boolean;
  protected
    procedure Execute; override;
  end;

  TFillDlg = class(TFPDialog)
  private
    FHost: TFPHost;
    FObj: TImgObject;
    FPreview: TImage;
    FPrevLbl: TLabel;
    FSampling: TComboBox;
    FMargin: TSpinBox;
    FAdapt: TCheckBox;
    FSeed: TSpinBox;
    FNewSeed: TButton;
    FProgress: TProgressBar;
    FTimer: TTimer;
    FSmall: TRaster;       (* reduced copy of the object *)
    FSmallMask: TMask;
    FScale: Single;
    FView: TIntRect;       (* preview window inside FSmall *)
    FRunning: Boolean;
    FCancel: Boolean;
    FDone: Boolean;
    FThread: TFillThread;
    FPoll: TTimer;
    procedure OptChanged(Sender: TObject);
    procedure NewSeedClick(Sender: TObject);
    procedure TimerTick(Sender: TObject);
    procedure OkClick(Sender: TObject);
    procedure CancelClick(Sender: TObject);
    procedure FormCloseQuery(Sender: TObject; var CanClose: Boolean);
    procedure UpdatePreview;
    procedure PrepareSmall;
    procedure PollTick(Sender: TObject);
    procedure FinishFill;
  public
    constructor CreateFill(AHost: TFPHost); reintroduce;
    destructor Destroy; override;
    function Options: TContentFillOptions;
  end;

(* ---- hipaint: a 16-bit copy of Obj for a 16-bit document (made to match
   its proxy first), nil otherwise ---- *)
function HiFillCopy(Doc: TImgDocument; Obj: TImgObject): TRaster16;
var
  T: TRaster16;
begin
  Result := nil;
  T := HiPaintTargetRaster(Doc, Obj);
  if T <> nil then Result := T.Clone;
end;

(* ---- hiperf: through the macro command (recorded); R / Hi, when given,
   are the result computed ahead for Obj with Opt (ownership taken) ---- *)
function RunFillCommand(Host: TFPHost; Obj: TImgObject; const Opt: TContentFillOptions;
  R: TRaster; Hi: TRaster16): Boolean;
var
  P: TMacroParams;
begin
  if R <> nil then CafOfferResult(Host.Doc, Obj, Opt, R, Hi);
  P := CafParams(Opt);
  try
    Result := Host.RunCommand(CafCommandId, P, 'Content-Aware Fill');
  finally
    P.Free;
    CafDropOffer;
  end;
end;
(* ---- end hiperf ---- *)

function RunContentAwareFill(Host: TFPHost; const Opt: TContentFillOptions;
  Progress: THealProgress): Boolean;
var
  D: TImgDocument;
  Obj: TImgObject;
  R: TRaster;
  Hi: TRaster16;
begin
  Result := False;
  D := Host.Doc;
  if (D = nil) or not D.HasSelection then Exit;
  Obj := D.Active;
  if (Obj = nil) or Obj.Locked or not Obj.Visible then Exit;
  R := Obj.Raster.Clone;
  Hi := HiFillCopy(D, Obj); (* hipaint *)
  try
    if Hi <> nil then
    begin
      if not HiContentAwareFill(R, Hi, D.Mask, Obj.Left, Obj.Top, Opt, Progress) then Exit;
    end
    else if not ContentAwareFill(R, D.Mask, Obj.Left, Obj.Top, Opt, Progress) then Exit;
    (* hiperf: applied by the macro command, which records it *)
    Result := RunFillCommand(Host, Obj, Opt, R, Hi);
    R := nil;
    Hi := nil;
  finally
    R.Free;
    Hi.Free;
  end;
end;

{ TFillThread }

function TFillThread.Prog(P: Integer): Boolean;
begin
  Percent := P;
  Result := not Cancel;
end;

procedure TFillThread.Execute;
begin
  try
    if Hi <> nil then (* hipaint *)
      OK := HiContentAwareFill(R, Hi, Mask, OffX, OffY, Opt, Prog)
    else
      OK := ContentAwareFill(R, Mask, OffX, OffY, Opt, Prog);
  except
    OK := False;
  end;
end;

(* ---------- dialog ---------- *)

constructor TFillDlg.CreateFill(AHost: TFPHost);
var
  X: Single;
begin
  inherited CreateDlg('Content-Aware Fill', 640, 400);
  FHost := AHost;
  FObj := AHost.Doc.Active;
  OnCloseQuery := FormCloseQuery;
  FPreview := TImage.Create(Self);
  FPreview.Parent := Self;
  FPreview.SetBounds(10, 10, 380, 340);
  FPreview.WrapMode := TImageWrapMode.Fit;
  FPrevLbl := AddLabel('Preview (reduced size)', 10, 354, 380);
  X := 405;
  AddLabel('Sampling area', X, 12, 200);
  FSampling := AddCombo(X, 34, 220, ['Whole image', 'Around the selection'], Ord(LastFillOptions.Sampling));
  FSampling.OnChange := OptChanged;
  AddLabel('Margin (pixels)', X, 70, 120);
  FMargin := AddSpin(X + 120, 68, 100, 8, 2000, LastFillOptions.Margin);
  FMargin.OnChange := OptChanged;
  FAdapt := AddCheck('Colour adaptation', X, 106, LastFillOptions.ColorAdapt, 220);
  FAdapt.OnChange := OptChanged;
  AddLabel('Random seed', X, 142, 120);
  FSeed := AddSpin(X + 120, 140, 100, 0, 999999, LastFillOptions.Seed);
  FSeed.OnChange := OptChanged;
  FNewSeed := AddButton('New Seed', X + 120, 172, 100);
  FNewSeed.OnClick := NewSeedClick;
  AddLabel('The same seed gives the same result.', X, 208, 225);
  FProgress := TProgressBar.Create(Self);
  FProgress.Parent := Self;
  FProgress.SetBounds(X, 300, 220, 14);
  FProgress.Min := 0;
  FProgress.Max := 100;
  FProgress.Visible := False;
  AddOkCancel('Fill');
  FOkBtn.ModalResult := mrNone;
  FOkBtn.OnClick := OkClick;
  FCancelBtn.ModalResult := mrNone;
  FCancelBtn.OnClick := CancelClick;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 250;
  FTimer.Enabled := False;
  FTimer.OnTimer := TimerTick;
  FPoll := TTimer.Create(Self);
  FPoll.Interval := 100;
  FPoll.Enabled := False;
  FPoll.OnTimer := PollTick;
  FMargin.Enabled := FSampling.ItemIndex = 1;
  PrepareSmall;
  FTimer.Enabled := True;
end;

destructor TFillDlg.Destroy;
begin
  if FThread <> nil then
  begin
    FThread.Cancel := True;
    FThread.WaitFor;
    FThread.R.Free;
    FreeAndNil(FThread);
  end;
  FSmall.Free;
  FSmallMask.Free;
  inherited;
end;

function TFillDlg.Options: TContentFillOptions;
begin
  Result.Sampling := TFillSampling(Max(0, FSampling.ItemIndex));
  Result.Margin := Round(FMargin.Value);
  Result.ColorAdapt := FAdapt.IsChecked;
  Result.Seed := Cardinal(Round(FSeed.Value));
end;

procedure TFillDlg.PrepareSmall;
const
  MaxSide = 640;
var
  W, H, SW, SH, X, Y, MX, MY: Integer;
  D: TImgDocument;
  B: TIntRect;
  BW, BH: Integer;
begin
  D := FHost.Doc;
  W := FObj.Raster.Width; H := FObj.Raster.Height;
  FScale := Min(1, MaxSide / Max(W, H));
  SW := Max(1, Round(W * FScale)); SH := Max(1, Round(H * FScale));
  FSmall := FObj.Raster.Clone;
  if (SW <> W) or (SH <> H) then FSmall.Resample(SW, SH);
  FSmallMask := TMask.Create(SW, SH);
  B := IntRect(SW, SH, -1, -1);
  for Y := 0 to SH - 1 do
  begin
    MY := FObj.Top + Min(H - 1, Trunc((Y + 0.5) / FScale));
    if (MY < 0) or (MY >= D.Height) then Continue;
    for X := 0 to SW - 1 do
    begin
      MX := FObj.Left + Min(W - 1, Trunc((X + 0.5) / FScale));
      if (MX < 0) or (MX >= D.Width) then Continue;
      if D.Mask[MX, MY] <> 0 then
      begin
        FSmallMask[X, Y] := D.Mask[MX, MY];
        if X < B.Left then B.Left := X;
        if Y < B.Top then B.Top := Y;
        if X >= B.Right then B.Right := X + 1;
        if Y >= B.Bottom then B.Bottom := Y + 1;
      end;
    end;
  end;
  if B.Right < 0 then
    FView := IntRect(0, 0, SW, SH)
  else
  begin
    BW := RectWidth(B); BH := RectHeight(B);
    FView := IntersectIntRect(IntRect(B.Left - BW div 2 - 8, B.Top - BH div 2 - 8,
      B.Right + BW div 2 + 8, B.Bottom + BH div 2 + 8), IntRect(0, 0, SW, SH));
  end;
end;

procedure TFillDlg.UpdatePreview;
var
  R, V, F: TRaster;
  Opt: TContentFillOptions;
  Bmp: TBitmap;
begin
  if FSmall = nil then Exit;
  Opt := Options;
  Opt.Margin := Max(8, Round(Opt.Margin * FScale));
  R := FSmall.Clone;
  V := nil;
  try
    if ContentAwareFill(R, FSmallMask, 0, 0, Opt, nil) then
      FPrevLbl.Text := 'Preview (reduced size)'
    else
      FPrevLbl.Text := 'Nothing to sample from: widen the sampling area';
    V := TRaster.Create(RectWidth(FView), RectHeight(FView));
    V.CopyRect(R, FView, 0, 0);
    F := FlattenOver(V, clWhitePx);
    Bmp := TBitmap.Create;
    try
      RasterToBitmap(F, Bmp);
      FPreview.Bitmap.Assign(Bmp);
    finally
      Bmp.Free;
      F.Free;
    end;
  finally
    R.Free;
    V.Free;
  end;
end;

procedure TFillDlg.OptChanged(Sender: TObject);
begin
  if FRunning then Exit;
  FMargin.Enabled := FSampling.ItemIndex = 1;
  FTimer.Enabled := False;
  FTimer.Enabled := True;
end;

procedure TFillDlg.NewSeedClick(Sender: TObject);
begin
  FSeed.Value := Random(1000000);
end;

procedure TFillDlg.TimerTick(Sender: TObject);
begin
  FTimer.Enabled := False;
  if not FRunning then UpdatePreview;
end;

procedure TFillDlg.OkClick(Sender: TObject);
var
  Opt: TContentFillOptions;
begin
  if FRunning then Exit;
  FTimer.Enabled := False;
  Opt := Options;
  LastFillOptions := Opt;
  FRunning := True;
  FCancel := False;
  FOkBtn.Enabled := False;
  FSampling.Enabled := False;
  FMargin.Enabled := False;
  FAdapt.Enabled := False;
  FSeed.Enabled := False;
  FNewSeed.Enabled := False;
  FProgress.Value := 0;
  FProgress.Visible := True;
  FPrevLbl.Text := 'Filling... (Cancel stops)';
  FThread := TFillThread.Create(True);
  FThread.FreeOnTerminate := False;
  FThread.R := FObj.Raster.Clone;
  FThread.Hi := HiFillCopy(FHost.Doc, FObj); (* hipaint *)
  FThread.Mask := FHost.Doc.Mask;
  FThread.OffX := FObj.Left;
  FThread.OffY := FObj.Top;
  FThread.Opt := Opt;
  FThread.Start;
  FPoll.Enabled := True;
end;

procedure TFillDlg.PollTick(Sender: TObject);
begin
  if FThread = nil then Exit;
  if FCancel then FThread.Cancel := True;
  if Round(FProgress.Value) <> FThread.Percent then FProgress.Value := FThread.Percent;
  if FThread.Finished then FinishFill;
end;

procedure TFillDlg.FinishFill;
var
  OK: Boolean;
begin
  FPoll.Enabled := False;
  FThread.WaitFor;
  OK := FThread.OK and not FCancel;
  try
    if OK then
    begin
      (* hiperf: through the macro command, recorded; it takes R and Hi *)
      OK := RunFillCommand(FHost, FObj, FThread.Opt, FThread.R, FThread.Hi);
      FThread.R := nil;
      FThread.Hi := nil;
    end;
  finally
    FThread.R.Free;
    FThread.Hi.Free; (* hipaint *)
    FreeAndNil(FThread);
    FRunning := False;
  end;
  if OK then
  begin
    FDone := True;
    FHost.SetStatus('Content-aware fill done');
    ModalResult := mrOk;
  end
  else
  begin
    if FCancel then FHost.SetStatus('Content-aware fill cancelled')
    else FHost.SetStatus('Content-aware fill: nothing to sample from');
    ModalResult := mrCancel;
  end;
end;

procedure TFillDlg.CancelClick(Sender: TObject);
begin
  if FRunning then FCancel := True
  else ModalResult := mrCancel;
end;

procedure TFillDlg.FormCloseQuery(Sender: TObject; var CanClose: Boolean);
begin
  (* closing the window while filling cancels the fill first *)
  if FRunning then
  begin
    FCancel := True;
    CanClose := False;
  end;
end;

procedure CmdContentAwareFill(Host: TFPHost);
var
  Dlg: TFillDlg;
  D: TImgDocument;
begin
  D := Host.Doc;
  if D = nil then Exit;
  if not D.HasSelection then
  begin
    Host.SetStatus('Content-Aware Fill: select the area to fill first');
    Exit;
  end;
  if (D.Active = nil) or D.Active.Locked or not D.Active.Visible then
  begin
    Host.SetStatus('The active object is hidden or locked');
    Exit;
  end;
  Dlg := TFillDlg.CreateFill(Host);
  try
    Dlg.ShowModal;
  finally
    Dlg.Free;
  end;
end;

initialization
  LastFillOptions := DefaultContentFillOptions;
  RegisterCommand('Edit', '', 'Content-Aware Fill...', 0, fnSelection, CmdContentAwareFill);
end.
