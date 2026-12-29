program HarnessPshost;

(* Stand-alone harness for the .8bf filter plug-in host (FP8bf).
   Put TestFilter.8bf into a "Plugins" folder next to this exe, start it,
   then run Effects > Plug-in Filters > FMXPaint Test: Test Invert
   (or set FPH_AUTORUN='FMXPaint Test: Test Invert'). *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

uses
  System.StartUpCopy,
  System.SysUtils,
  FMX.Forms,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgMask in '..\..\src\ImgMask.pas',
  ImgFilters in '..\..\src\ImgFilters.pas',
  ImgPaint in '..\..\src\ImgPaint.pas',
  ImgUndo in '..\..\src\ImgUndo.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgFile in '..\..\src\ImgFile.pas',
  FPBridge in '..\..\app\FPBridge.pas',
  FPPlugins in '..\..\app\FPPlugins.pas',
  FPHarness in '..\..\app\FPHarness.pas',
  FP8bf in '..\..\app\FP8bf.pas';

(* harness-only helpers, so selection and flat-image cases can be tested *)
procedure SelectEllipse(Host: TFPHost);
var
  D: TImgDocument;
  X, Y: Integer;
  DX, DY, R: Single;
begin
  D := Host.Doc;
  Host.Undo.Push('Select Ellipse');
  for Y := 0 to D.Height - 1 do
    for X := 0 to D.Width - 1 do
    begin
      DX := (X - D.Width * 0.35) / (D.Width * 0.3);
      DY := (Y - D.Height * 0.5) / (D.Height * 0.35);
      R := Sqrt(DX * DX + DY * DY);
      (* soft edge, to see the blend with the mask *)
      if R <= 0.9 then D.Mask[X, Y] := 255
      else if R >= 1.0 then D.Mask[X, Y] := 0
      else D.Mask[X, Y] := Round(255 * (1.0 - R) / 0.1);
    end;
  D.Changed;
  Host.DocChanged;
end;

procedure SelectNone(Host: TFPHost);
begin
  Host.Undo.Push('Select None');
  Host.Doc.SelectNone;
  Host.Doc.Changed;
  Host.DocChanged;
end;

procedure ActivateBackground(Host: TFPHost);
begin
  Host.Doc.ActiveIndex := 0;
  Host.SetStatus('Active object: ' + Host.Doc.Active.Name);
end;

begin
  RegisterCommand('Edit', 'Test', 'Select Ellipse', 0, fnDoc, SelectEllipse);
  RegisterCommand('Edit', 'Test', 'Select None', 0, fnDoc, SelectNone);
  RegisterCommand('Edit', 'Test', 'Activate Background', 0, fnDoc, ActivateBackground);
  RunHarness('FMXPaint plug-in filter host harness');
end.
