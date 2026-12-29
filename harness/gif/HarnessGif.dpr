program HarnessGif;

(* Stand-alone harness for the GIF features: the Export Animated GIF dialog
   (app/FPAnimation.pas, with the Lossy slider) and the large-GIF open dialog
   (app/FPGifOpen.pas).
   Harness-only commands for scripted runs:
     File > Open Test GIF       opens %FPH_GIFFILE% the way File > Open does
                                (large GIFs always ask)
     Web > Animation > Export Test GIFs  writes %TEMP%\fxgif_L<n>.gif for
                                Lossy 0 / 40 / 80 / 160 without dialogs *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

uses
  System.StartUpCopy,
  System.SysUtils,
  System.Classes,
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
  FPAnimation in '..\..\app\FPAnimation.pas',
  FPGifOpen in '..\..\app\FPGifOpen.pas';

procedure DoOpenTest(Host: TFPHost);
var
  FN: string;
begin
  FN := GetEnvironmentVariable('FPH_GIFFILE');
  if (FN = '') or not FileExists(FN) then
  begin
    Host.SetStatus('FPH_GIFFILE not set or missing');
    Exit;
  end;
  try
    Host.OpenFile(FN);
    Host.SetStatus(Format('Opened %s: %d objects', [ExtractFileName(FN), Host.Doc.Count]));
  except
    on E: EAbort do Host.SetStatus('Open cancelled');
    on E: Exception do Host.SetStatus('Open failed: ' + E.Message);
  end;
end;

procedure DoExportTests(Host: TFPHost);
const
  Levels: array[0..3] of Integer = (0, 40, 80, 160);
var
  I: Integer;
  O: TAnimExportOptions;
  St: TAnimExportStats;
  M: TMemoryStream;
  S, FN: string;
begin
  S := '';
  for I := 0 to High(Levels) do
  begin
    O := AnimDefaultExportOptions;
    O.Optimize := True;
    O.Lossy := Levels[I];
    FN := IncludeTrailingPathDelimiter(GetEnvironmentVariable('TEMP')) +
      'fxgif_L' + IntToStr(Levels[I]) + '.gif';
    M := TMemoryStream.Create;
    try
      AnimEncodeGif(Host.Doc, O, M, St);
      M.SaveToFile(FN);
    finally
      M.Free;
    end;
    S := S + Format('L%d=%d ', [Levels[I], St.Bytes]);
  end;
  Host.SetStatus(S);
end;

begin
  GifOpenAlwaysAsk := True;
  RegisterCommand('File', '', 'Open Test GIF', 0, fnNone, DoOpenTest);
  RegisterCommand('Web', 'Animation', 'Export Test GIFs', 0, fnDoc, DoExportTests);
  RunHarness('FMXPaint GIF harness');
end.
