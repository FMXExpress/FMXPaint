program HarnessWebmap;

(* Stand-alone host for Web > Image Map Editor... and Web > Slice Image... *)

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
  ImgWeb in '..\..\src\ImgWeb.pas',
  FPBridge in '..\..\app\FPBridge.pas',
  FPPlugins in '..\..\app\FPPlugins.pas',
  FPHarness in '..\..\app\FPHarness.pas',
  FPImageMap in '..\..\app\FPImageMap.pas';

begin
  RunHarness('FMXPaint - web image maps and slicing');
end.
