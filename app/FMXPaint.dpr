program FMXPaint;

(*
  FMXPaint - an object-and-mask raster image editor (FMX).
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

uses
  System.StartUpCopy,
  FMX.Forms,
  ImgCore in '..\src\ImgCore.pas',
  ImgMask in '..\src\ImgMask.pas',
  ImgFilters in '..\src\ImgFilters.pas',
  ImgPaint in '..\src\ImgPaint.pas',
  ImgUndo in '..\src\ImgUndo.pas',
  ImgGif in '..\src\ImgGif.pas',
  ImgFile in '..\src\ImgFile.pas',
  ImgTransform in '..\src\ImgTransform.pas',
  FPBridge in 'FPBridge.pas',
  FPCanvas in 'FPCanvas.pas',
  FPTools in 'FPTools.pas',
  FPDialogs in 'FPDialogs.pas',
  FPMain in 'FPMain.pas';

begin
  ReportMemoryLeaksOnShutdown := False;
  Application.Initialize;
  Application.Title := 'FMXPaint';
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
