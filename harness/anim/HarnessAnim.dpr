program HarnessAnim;

(* Stand-alone harness for the Animation panel (app/FPAnimation.pas).
   Extra harness-only commands help scripted runs:
     Object > Nudge Active Object   moves the active object 70 px right, 25 px down
     Web > Animation > Export Test GIF  writes %TEMP%\fxanim_test.gif without dialogs *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

uses
  System.StartUpCopy,
  System.SysUtils,
  FMX.Forms,
  FMX.Types,
  FMX.Controls,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgMask in '..\..\src\ImgMask.pas',
  ImgFilters in '..\..\src\ImgFilters.pas',
  ImgPaint in '..\..\src\ImgPaint.pas',
  ImgUndo in '..\..\src\ImgUndo.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgFile in '..\..\src\ImgFile.pas',
  ImgTransform in '..\..\src\ImgTransform.pas',
  ImgAnim in '..\..\src\ImgAnim.pas',
  FPBridge in '..\..\app\FPBridge.pas',
  FPPlugins in '..\..\app\FPPlugins.pas',
  FPDialogs in '..\..\app\FPDialogs.pas',
  FPHarness in '..\..\app\FPHarness.pas',
  FPAnimation in '..\..\app\FPAnimation.pas';

procedure DoNudge(Host: TFPHost);
var
  O: TImgObject;
begin
  O := Host.Doc.Active;
  Host.Undo.Push('Nudge');
  O.Left := O.Left + 70;
  O.Top := O.Top + 25;
  Host.Doc.Changed;
  Host.DocChanged;
end;

procedure DoExportTest(Host: TFPHost);
var
  FN: string;
  St: TAnimExportStats;
  A: TGifAnimation;
begin
  FN := IncludeTrailingPathDelimiter(GetEnvironmentVariable('TEMP')) + 'fxanim_test.gif';
  AnimExportGifFile(Host.Doc, FN, AnimDefaultExportOptions);
  A := AnimBuildGif(Host.Doc, AnimDefaultExportOptions, St);
  A.Free;
  Host.SetStatus(Format('Wrote %s: %d frames, %d of %d pixels stored', [FN, St.FrameCount,
    St.PixelsWritten, St.PixelsFull]));
end;

begin
  RegisterCommand('Object', '', 'Nudge Active Object', 0, fnDoc, DoNudge);
  RegisterCommand('Web', 'Animation', 'Export Test GIF', 0, fnDoc, DoExportTest);
  RunHarness('FMXPaint animation harness');
end.
