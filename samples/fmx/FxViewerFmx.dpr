program FxViewerFmx;

(*
  FxViewerFmx - FireMonkey sample for the FMXPaint codecs.

  Adding FxCodecs.FMX to the project is all it takes: TBitmap.LoadFromFile
  and SaveToFile then read and write AVIF, WebP, PSD and the other formats.

    FxViewerFmx [file] [/save:out.ext]

  opens the file given on the command line (and saves a copy if asked).
  Licence: MIT.
*)

uses
  {$IFDEF MSWINDOWS}
  Winapi.Windows,
  {$ENDIF}
  System.SysUtils,
  System.StartUpCopy,
  FMX.Types,
  FMX.Forms,
  FxViewerFmxMain in 'FxViewerFmxMain.pas';

(* Wine's Direct2D draws no bitmaps: use the GDI+ canvas there *)
function RunningUnderWine: Boolean;
{$IFDEF MSWINDOWS}
var
  H: HMODULE;
begin
  H := GetModuleHandle('ntdll.dll');
  Result := (H <> 0) and (GetProcAddress(H, 'wine_get_version') <> nil);
end;
{$ELSE}
begin
  Result := False;
end;
{$ENDIF}

begin
  if RunningUnderWine then
  begin
    GlobalUseDirect2D := False;
    GlobalUseGPUCanvas := False;
  end;
  Application.Initialize;
  Application.CreateForm(TViewerForm, ViewerForm);
  Application.Run;
end.
