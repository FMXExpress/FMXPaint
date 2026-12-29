library FakeTwainDsm;

(* A fake TWAIN data source manager as a DLL, for trying File > Acquire
   without a scanner (for example under Wine). Rename the built DLL to
   TWAINDSM.dll and put it next to FMXPaint.exe. NEVER ship it.

   It is tests/FakeTwain.pas behind an exported DSM_Entry. The scenario
   comes from the environment variable FAKE_TWAIN, comma-separated, e.g.
     FAKE_TWAIN=pages=3,w=850,h=1100,dpi=100,mem=1,feeder=1
   keys: pages w h dpi bpp (native DIB bits) mem (memory transfer, RGB)
   gray (memory, 8-bit grey) feeder sources busy (open fails: in use)
   dsm2 (0: no memory entry points, which a real DSM always gives)
   offline cancel (page) jam (page) close (user closes the window)
   never (never ready). *)

uses
  Winapi.Windows, Winapi.Messages, System.SysUtils, System.Classes,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgFile in '..\..\src\ImgFile.pas',
  ImgDib in '..\..\src\ImgDib.pas',
  ImgAcquire in '..\..\src\ImgAcquire.pas',
  ImgTwain in '..\..\src\ImgTwain.pas',
  FakeTwain in '..\..\tests\FakeTwain.pas';

procedure WakeParent(Parent: Pointer);
begin
  if Parent <> nil then PostMessage(HWND(Parent), WM_NULL, 0, 0)
  else PostThreadMessage(GetCurrentThreadId, WM_NULL, 0, 0);
end;

procedure ApplyEnv;
var
  L: TStringList;
  V: Integer;
  function Num(const K: string; Def: Integer): Integer;
  begin
    if L.IndexOfName(K) >= 0 then Num := StrToIntDef(L.Values[K], Def) else Num := Def;
  end;
begin
  FakeReset;
  FakeWake := WakeParent;
  FakeScenario.Width := 850;
  FakeScenario.Height := 1100;
  FakeScenario.DPI := 100;
  L := TStringList.Create;
  try
    L.CommaText := GetEnvironmentVariable('FAKE_TWAIN');
    (* like TWAINDSM.dll: a DSM2 application gets the memory entry points *)
    FakeScenario.DSM2 := Num('dsm2', 1) = 1;
    FakeScenario.SourceCount := Num('sources', 2);
    FakeScenario.Pages := Num('pages', 1);
    FakeScenario.Width := Num('w', FakeScenario.Width);
    FakeScenario.Height := Num('h', FakeScenario.Height);
    FakeScenario.DPI := Num('dpi', FakeScenario.DPI);
    FakeScenario.DibBpp := Num('bpp', 24);
    FakeScenario.HasFeeder := Num('feeder', 0) = 1;
    FakeScenario.CancelAtPage := Num('cancel', 0);
    FakeScenario.FailAtPage := Num('jam', 0);
    FakeScenario.CloseInsteadOfScan := Num('close', 0) = 1;
    FakeScenario.NeverReady := Num('never', 0) = 1;
    FakeScenario.Online := Num('offline', 0) = 0;
    if Num('busy', 0) = 1 then FakeScenario.OpenFailCC := TWCC_MAXCONNECTIONS;
    V := Num('mem', 0);
    if V = 1 then FakeScenario.SupportsNative := False;
    if Num('gray', 0) = 1 then
    begin
      FakeScenario.SupportsNative := False;
      FakeScenario.PixelType := TWPT_GRAY;
    end;
    FakeScenario.StripRows := 64;
    FakeScenario.PrefBuf := 256 * 1024;
  finally
    L.Free;
  end;
end;

function DSM_Entry(pOrigin, pDest: pTW_IDENTITY; DG: TW_UINT32; DAT: TW_UINT16;
  MSG: TW_UINT16; pData: TW_MEMREF): TW_UINT16; stdcall;
begin
  if (DAT = DAT_PARENT) and (MSG = MSG_OPENDSM) and not FakeDSMOpen then ApplyEnv;
  Result := FakeDSMEntry(pOrigin, pDest, DG, DAT, MSG, pData);
end;

exports
  DSM_Entry;

begin
end.
