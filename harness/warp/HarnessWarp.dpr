program HarnessWarp;

(* Stand-alone harness for the distortion and red-eye dialogs (FPWarp). *)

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
  ImgWarp in '..\..\src\ImgWarp.pas',
  FPBridge in '..\..\app\FPBridge.pas',
  FPPlugins in '..\..\app\FPPlugins.pas',
  FPHarness in '..\..\app\FPHarness.pas',
  FPWarp in '..\..\app\FPWarp.pas';

begin
  RunHarness('FMXPaint harness - distort and retouch');
end.
