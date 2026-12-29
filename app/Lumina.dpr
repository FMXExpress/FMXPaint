program Lumina;

(*
  Lumina Image Studio - an object-and-mask raster image editor (FMX).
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
  LumBridge in 'LumBridge.pas',
  LumCanvas in 'LumCanvas.pas',
  LumTools in 'LumTools.pas',
  LumDialogs in 'LumDialogs.pas',
  LumMain in 'LumMain.pas';

begin
  ReportMemoryLeaksOnShutdown := False;
  Application.Initialize;
  Application.Title := 'Lumina Image Studio';
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
