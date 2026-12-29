program HarnessFrames;

(* Stand-alone harness for FPFrames (picture frames, edge masks) and
   FPChannels (saved mask channels). *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

uses
  System.StartUpCopy,
  System.SysUtils,
  FMX.Forms,
  FMX.Types,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgMask in '..\..\src\ImgMask.pas',
  ImgFilters in '..\..\src\ImgFilters.pas',
  ImgPaint in '..\..\src\ImgPaint.pas',
  ImgUndo in '..\..\src\ImgUndo.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgFile in '..\..\src\ImgFile.pas',
  ImgTransform in '..\..\src\ImgTransform.pas',
  ImgFrames in '..\..\src\ImgFrames.pas',
  ImgChannels in '..\..\src\ImgChannels.pas',
  FPBridge in '..\..\app\FPBridge.pas',
  FPDialogs in '..\..\app\FPDialogs.pas',
  FPPlugins in '..\..\app\FPPlugins.pas',
  FPHarness in '..\..\app\FPHarness.pas',
  FPFrames in '..\..\app\FPFrames.pas',
  FPChannels in '..\..\app\FPChannels.pas';

begin
  RunHarness('FMXPaint frames and channels harness');
end.
