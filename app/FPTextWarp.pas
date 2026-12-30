unit FPTextWarp;

(*
  FMXPaint - Object > Text > Warp Text...: the warp of the active text
  object (the styles of ImgTextWarp: Arc ... Twist), its orientation,
  bend and horizontal / vertical distortion, with a preview of the text
  drawn through the warp (upright, without the object's transform).

  OK runs the 'text.warp' macro command (ImgTextCmds) through
  Host.RunCommand: one undo step, recorded in macros. The text stays live:
  it can be retyped, restyled and warped again.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox, FMX.Objects,
  ImgCore, ImgMacro, ImgTextLayer, ImgTextWarp, ImgTextCmds, FPPlugins, FPDialogs, FPBridge,
  FPTextEdit;

(* the dialog for the active text object; False when cancelled *)
function ShowWarpText(Host: TFPHost): Boolean;

implementation

const
  PrevW = 400;
  PrevH = 180;

type
  TWarpDlg = class(TFPDialog)
  private
    FModel: TTxModel;      (* a copy of the text's model *)
    FStyle, FOrient: TComboBox;
    FBend, FHDist, FVDist: TTrackBar;
    FBendL, FHDistL, FVDistL: TLabel;
    FPreview: TImage;
    procedure Changed(Sender: TObject);
    procedure UpdatePreview;
  public
    constructor CreateFor(M: TTxModel);
    destructor Destroy; override;
    procedure Params(P: TMacroParams);
  end;

constructor TWarpDlg.CreateFor(M: TTxModel);
var
  Names: array of string;
  St: TTxWarpStyle;
  Y: Single;
begin
  inherited CreateDlg('Warp Text', PrevW + 32, 410);
  FModel := M.Clone;
  SetLength(Names, Ord(High(TTxWarpStyle)) + 1);
  for St := Low(TTxWarpStyle) to High(TTxWarpStyle) do Names[Ord(St)] := TxWarpCaptions[St];
  Y := 14;
  AddLabel('Style:', 16, Y, 90);
  FStyle := AddCombo(110, Y, 160, Names, Ord(M.WarpStyleId));
  FOrient := AddCombo(280, Y, PrevW - 264, ['Horizontal', 'Vertical'], Ord(M.WarpVertical));
  Y := Y + 34;
  AddLabel('Bend:', 16, Y, 90);
  FBend := AddTrack(110, Y, PrevW - 150, -100, 100, M.WarpBend);
  FBendL := AddLabel('', PrevW - 32, Y, 50);
  Y := Y + 30;
  AddLabel('Horizontal:', 16, Y, 90);
  FHDist := AddTrack(110, Y, PrevW - 150, -100, 100, M.WarpHDist);
  FHDistL := AddLabel('', PrevW - 32, Y, 50);
  Y := Y + 30;
  AddLabel('Vertical:', 16, Y, 90);
  FVDist := AddTrack(110, Y, PrevW - 150, -100, 100, M.WarpVDist);
  FVDistL := AddLabel('', PrevW - 32, Y, 50);
  Y := Y + 34;
  FPreview := TImage.Create(Self);
  FPreview.Parent := Self;
  FPreview.SetBounds(16, Y, PrevW, PrevH);
  FPreview.WrapMode := TImageWrapMode.Original;
  FPreview.DisableInterpolation := True;
  AddOkCancel;
  FStyle.OnChange := Changed;
  FOrient.OnChange := Changed;
  FBend.OnChange := Changed;
  FHDist.OnChange := Changed;
  FVDist.OnChange := Changed;
  Changed(nil);
end;

destructor TWarpDlg.Destroy;
begin
  FModel.Free;
  inherited;
end;

procedure TWarpDlg.Params(P: TMacroParams);
begin
  P.SetStr('style', TxWarpNames[TTxWarpStyle(Max(0, FStyle.ItemIndex))]);
  P.SetFloat('bend', Round(FBend.Value));
  P.SetFloat('horizontal', Round(FHDist.Value));
  P.SetFloat('vertical', Round(FVDist.Value));
  if FOrient.ItemIndex = 1 then P.SetStr('orientation', 'vertical')
  else P.SetStr('orientation', 'horizontal');
end;

procedure TWarpDlg.Changed(Sender: TObject);
var
  On_: Boolean;
begin
  On_ := FStyle.ItemIndex > 0;
  FOrient.Enabled := On_;
  FBend.Enabled := On_;
  FHDist.Enabled := On_;
  FVDist.Enabled := On_;
  FBendL.Text := IntToStr(Round(FBend.Value)) + '%';
  FHDistL.Text := IntToStr(Round(FHDist.Value)) + '%';
  FVDistL.Text := IntToStr(Round(FVDist.Value)) + '%';
  UpdatePreview;
end;

(* the text drawn upright through the warp, scaled to fit the preview *)
procedure TWarpDlg.UpdatePreview;
var
  M: TTxModel;
  P: TMacroParams;
  R, Back: TRaster;
  L, T, Pass: Integer;
  S, F: Double;
begin
  M := FModel.Clone;
  P := TMacroParams.Create;
  R := nil;
  Back := TRaster.Create(PrevW, PrevH);
  try
    Params(P);
    TextApplyWarp(M, P);
    (* the warp is not linear in the size: fit in a few passes *)
    S := 1;
    for Pass := 0 to 3 do
    begin
      M.XX := S; M.XY := 0; M.YX := 0; M.YY := S; M.TX := 0; M.TY := 0;
      FreeAndNil(R);
      R := RenderTextModel(M, nil, L, T);
      if (R.Width <= 0) or (R.Height <= 0) then Break;
      F := Min((PrevW - 16) / R.Width, (PrevH - 16) / R.Height);
      if (F >= 0.97) and (F <= 1.03) then Break;
      if (F > 1) and (S >= 4) then Break;
      S := Min(S * F, 4);
    end;
    Back.Clear(MakePixel(255, 255, 255, 255));
    if (R.Width > 0) and (R.Height > 0) then
      Back.Draw(R, (PrevW - R.Width) div 2, (PrevH - R.Height) div 2);
    RasterToBitmap(Back, FPreview.Bitmap);
  finally
    R.Free;
    Back.Free;
    P.Free;
    M.Free;
  end;
end;

function ShowWarpText(Host: TFPHost): Boolean;
var
  T: TImgTextObject;
  D: TWarpDlg;
  P: TMacroParams;
begin
  Result := False;
  TextEditCommit;
  if (Host.Doc = nil) or not (Host.Doc.ActiveLayer is TImgTextObject) then
  begin
    Host.SetStatus('Select a text object first');
    Exit;
  end;
  T := TImgTextObject(Host.Doc.ActiveLayer);
  if T.Locked then
  begin
    Host.SetStatus('The text object is locked');
    Exit;
  end;
  D := TWarpDlg.CreateFor(T.Model);
  P := TMacroParams.Create;
  try
    if not D.Execute then Exit;
    D.Params(P);
    Result := Host.RunCommand(TextCmdWarp, P, 'Warp Text');
  finally
    P.Free;
    D.Free;
  end;
end;

procedure CmdWarpText(Host: TFPHost);
begin
  ShowWarpText(Host);
end;

initialization
  RegisterCommand('Object', 'Text', 'Warp Text...', 0, fnDoc, CmdWarpText);
end.
