program HarnessPrint;

(* Stand-alone host for FPPrint: File > Print Preview..., Print..., Page Setup... *)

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
  ImgPrintLayout in '..\..\src\ImgPrintLayout.pas',
  FPBridge in '..\..\app\FPBridge.pas',
  FPPlugins in '..\..\app\FPPlugins.pas',
  FPHarness in '..\..\app\FPHarness.pas',
  FPPrint in '..\..\app\FPPrint.pas';

begin
  RunHarness('FMXPaint print harness');
end.
