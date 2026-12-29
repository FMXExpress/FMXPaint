program HarnessSmoke;

(* Builds FPHarness with one sample command and panel, to prove the
   feature-module plumbing. *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

uses
  System.StartUpCopy,
  System.SysUtils,
  FMX.Forms,
  FMX.Types,
  FMX.Controls,
  FMX.StdCtrls,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgMask in '..\..\src\ImgMask.pas',
  ImgFilters in '..\..\src\ImgFilters.pas',
  ImgPaint in '..\..\src\ImgPaint.pas',
  ImgUndo in '..\..\src\ImgUndo.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgFile in '..\..\src\ImgFile.pas',
  FPBridge in '..\..\app\FPBridge.pas',
  FPPlugins in '..\..\app\FPPlugins.pas',
  FPHarness in '..\..\app\FPHarness.pas';

procedure DoInvert(Host: TFPHost);
var
  O: TImgObject;
begin
  O := Host.Doc.Active;
  Host.Undo.Push('Invert');
  ApplyFilter(FindFilter('Invert'), O.Raster, Host.Doc.Mask, O.Left, O.Top, [], clBlackPx);
  Host.Doc.Changed;
  Host.DocChanged;
end;

function MakeInfo(Host: TFPHost; Parent: TFmxObject): TControl;
var
  L: TLabel;
begin
  L := TLabel.Create(Parent);
  L.Parent := Parent;
  L.Align := TAlignLayout.Top;
  L.Text := 'Sample panel';
  Result := L;
end;

procedure InfoChanged(Host: TFPHost; Panel: TControl);
begin
  if Host.Doc <> nil then
    TLabel(Panel).Text := Format('Objects: %d', [Host.Doc.Count]);
end;

begin
  RegisterCommand('Effects', 'Sample', 'Invert Active', 0, fnDoc, DoInvert);
  RegisterPanel('Info', MakeInfo, InfoChanged);
  RunHarness('FMXPaint harness smoke test');
end.
