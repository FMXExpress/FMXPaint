unit FxViewerVclMain;

(* the sample's window, built in code: a toolbar, an image and a status bar *)

interface

uses
  System.SysUtils, System.Classes, Vcl.Graphics, Vcl.Controls, Vcl.Forms,
  Vcl.StdCtrls, Vcl.ExtCtrls, Vcl.ComCtrls, Vcl.Dialogs, Vcl.ExtDlgs,
  FxCodecs, FxCodecs.VCL;

type
  TViewerForm = class(TForm)
  private
    FBar: TPanel;
    FImage: TImage;
    FStatus: TStatusBar;
    FOpen: TOpenPictureDialog;
    FSave: TSaveDialog;
    FFileName: string;
    procedure AddButton(const ACaption: string; ATag: Integer; AHandler: TNotifyEvent);
    procedure OpenClick(Sender: TObject);
    procedure SaveClick(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    procedure OpenFile(const AFileName: string);
    procedure SaveFile(const AFileName: string; AClass: TFxVclImageClass);
  end;

var
  ViewerForm: TViewerForm;

implementation

constructor TViewerForm.Create(AOwner: TComponent);
begin
  inherited CreateNew(AOwner);
  Caption := 'FxCodecs VCL sample';
  Width := 900;
  Height := 640;
  Position := poScreenCenter;
  FBar := TPanel.Create(Self);
  FBar.Parent := Self;
  FBar.Align := alTop;
  FBar.Height := 36;
  FBar.BevelOuter := bvNone;
  FStatus := TStatusBar.Create(Self);
  FStatus.Parent := Self;
  FStatus.SimplePanel := True;
  FImage := TImage.Create(Self);
  FImage.Parent := Self;
  FImage.Align := alClient;
  FImage.Center := True;
  FImage.Proportional := True;
  FImage.Stretch := True;
  (* added from right to left: alLeft puts each new one left of the last *)
  AddButton('Save as PSD', 3, SaveClick);
  AddButton('Save as WebP', 2, SaveClick);
  AddButton('Save as AVIF', 1, SaveClick);
  AddButton('Open...', 0, OpenClick);
  FOpen := TOpenPictureDialog.Create(Self);   (* its filter lists the new formats *)
  FSave := TSaveDialog.Create(Self);
  FSave.Options := FSave.Options + [ofOverwritePrompt];
  if ParamCount >= 1 then OpenFile(ParamStr(1));
end;

procedure TViewerForm.AddButton(const ACaption: string; ATag: Integer; AHandler: TNotifyEvent);
var
  B: TButton;
begin
  B := TButton.Create(Self);
  B.Parent := FBar;
  B.Caption := ACaption;
  B.Tag := ATag;
  B.Width := 100;
  B.Align := alLeft;
  B.AlignWithMargins := True;
  B.OnClick := AHandler;
end;

procedure TViewerForm.OpenFile(const AFileName: string);
var
  Bits: string;
begin
  FImage.Picture.LoadFromFile(AFileName);
  FFileName := AFileName;
  Bits := '';
  if FImage.Picture.Graphic is TFxVclImage then
    Bits := Format(', %d bits per channel in the file', [TFxVclImage(FImage.Picture.Graphic).SourceBits]);
  FStatus.SimpleText := Format('%s: %d x %d, %s%s', [ExtractFileName(AFileName),
    FImage.Picture.Width, FImage.Picture.Height, FImage.Picture.Graphic.ClassName, Bits]);
end;

procedure TViewerForm.SaveFile(const AFileName: string; AClass: TFxVclImageClass);
var
  G: TFxVclImage;
begin
  G := AClass.Create;
  try
    G.Assign(FImage.Picture.Graphic);   (* any TGraphic the VCL can draw *)
    if AClass = TAvifImage then G.SaveOptions.Avif.Quality := 80;
    G.SaveToFile(AFileName);
  finally
    G.Free;
  end;
  FStatus.SimpleText := 'Saved ' + AFileName;
end;

procedure TViewerForm.OpenClick(Sender: TObject);
begin
  if FOpen.Execute then OpenFile(FOpen.FileName);
end;

procedure TViewerForm.SaveClick(Sender: TObject);
var
  Cls: TFxVclImageClass;
begin
  if FImage.Picture.Graphic = nil then Exit;
  case TComponent(Sender).Tag of
    1: Cls := TAvifImage;
    2: Cls := TWebPImage;
  else
    Cls := TPsdImage;
  end;
  FSave.DefaultExt := Copy(Cls.FormatExt, 2, MaxInt);
  FSave.Filter := UpperCase(FSave.DefaultExt) + ' files|*' + Cls.FormatExt;
  FSave.FileName := ChangeFileExt(ExtractFileName(FFileName), Cls.FormatExt);
  if FSave.Execute then SaveFile(FSave.FileName, Cls);
end;

end.
