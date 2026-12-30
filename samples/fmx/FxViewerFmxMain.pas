unit FxViewerFmxMain;

(* the sample's window, built in code: a toolbar, an image and a status line *)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Objects,
  FMX.StdCtrls, FMX.Dialogs, FMX.Layouts,
  FxCodecs, FxCodecs.FMX;

type
  TViewerForm = class(TForm)
  private
    FBar: TToolBar;
    FImage: TImage;
    FStatus: TLabel;
    FOpen: TOpenDialog;
    FSave: TSaveDialog;
    FFileName: string;
    function AddButton(const ACaption: string; AHandler: TNotifyEvent): TButton;
    procedure OpenClick(Sender: TObject);
    procedure SaveClick(Sender: TObject);
    procedure SaveAs(const Ext: string);
  public
    constructor Create(AOwner: TComponent); override;
    procedure OpenFile(const AFileName: string);
    procedure SaveFile(const AFileName: string);
  end;

var
  ViewerForm: TViewerForm;

implementation

constructor TViewerForm.Create(AOwner: TComponent);
var
  I: Integer;
  S: string;
begin
  inherited CreateNew(AOwner);
  Caption := 'FxCodecs FMX sample';
  Width := 900;
  Height := 640;
  Position := TFormPosition.ScreenCenter;
  FBar := TToolBar.Create(Self);
  FBar.Parent := Self;
  FStatus := TLabel.Create(Self);
  FStatus.Parent := Self;
  FStatus.Align := TAlignLayout.Bottom;
  FStatus.Margins.Rect := TRectF.Create(8, 2, 8, 2);
  FImage := TImage.Create(Self);
  FImage.Parent := Self;
  FImage.Align := TAlignLayout.Client;
  FImage.WrapMode := TImageWrapMode.Fit;
  (* added from right to left: alLeft puts each new one left of the last *)
  AddButton('Save as PSD', SaveClick).Tag := 3;
  AddButton('Save as WebP', SaveClick).Tag := 2;
  AddButton('Save as AVIF', SaveClick).Tag := 1;
  AddButton('Open...', OpenClick);
  FOpen := TOpenDialog.Create(Self);
  (* FMX's own filter string lists the formats FxCodecs.FMX added *)
  FOpen.Filter := TBitmapCodecManager.GetFilterString;
  FSave := TSaveDialog.Create(Self);
  FStatus.Text := 'Formats added to FMX: ' + FxFmxFormats;
  for I := 1 to ParamCount do
  begin
    S := ParamStr(I);
    if SameText(Copy(S, 1, 6), '/save:') then SaveFile(Copy(S, 7, MaxInt))
    else OpenFile(S);
  end;
end;

function TViewerForm.AddButton(const ACaption: string; AHandler: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := FBar;
  Result.Text := ACaption;
  Result.Align := TAlignLayout.Left;
  Result.Width := 110;
  Result.Margins.Rect := TRectF.Create(4, 4, 0, 4);
  Result.OnClick := AHandler;
end;

procedure TViewerForm.OpenFile(const AFileName: string);
var
  W, H: Integer;
begin
  (* the bitmap codec manager picks FxCodecs' codec by extension *)
  FImage.Bitmap.LoadFromFile(AFileName);
  FFileName := AFileName;
  W := FImage.Bitmap.Width;
  H := FImage.Bitmap.Height;
  Caption := ExtractFileName(AFileName) + ' - FxCodecs FMX sample';
  FStatus.Text := Format('%s: %d x %d', [ExtractFileName(AFileName), W, H]);
end;

procedure TViewerForm.SaveFile(const AFileName: string);
begin
  FImage.Bitmap.SaveToFile(AFileName);
  FStatus.Text := 'Saved ' + AFileName;
end;

procedure TViewerForm.OpenClick(Sender: TObject);
begin
  if FOpen.Execute then OpenFile(FOpen.FileName);
end;

procedure TViewerForm.SaveAs(const Ext: string);
begin
  FSave.Filter := UpperCase(Copy(Ext, 2, MaxInt)) + ' files|*' + Ext;
  FSave.DefaultExt := Copy(Ext, 2, MaxInt);
  FSave.FileName := ChangeFileExt(ExtractFileName(FFileName), Ext);
  if FSave.Execute then SaveFile(FSave.FileName);
end;

procedure TViewerForm.SaveClick(Sender: TObject);
begin
  if FImage.Bitmap.IsEmpty then Exit;
  case TComponent(Sender).Tag of
    1: SaveAs('.avif');
    2: SaveAs('.webp');
    3: SaveAs('.psd');
  end;
end;

end.
