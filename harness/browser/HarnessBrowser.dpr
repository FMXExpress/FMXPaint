program HarnessBrowser;

(* Stand-alone host for the media browser panel and File > Batch Convert...
   Env: FPB_FOLDER=<folder> starts the browser there, FPB_JOB=<file.fxbatch>
   preloads the batch dialog, plus the usual FPH_* variables of FPHarness. *)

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
  ImgTransform in '..\..\src\ImgTransform.pas',
  ImgBatch in '..\..\src\ImgBatch.pas',
  FPBridge in '..\..\app\FPBridge.pas',
  FPPlugins in '..\..\app\FPPlugins.pas',
  FPHarness in '..\..\app\FPHarness.pas',
  FPBrowser in '..\..\app\FPBrowser.pas';

begin
  RunHarness('FMXPaint media browser + batch');
end.
