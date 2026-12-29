unit FPHiBit;

(*
  FMXPaint - 16 bits per channel: commands and the bits of UI around them.

  - Image > Bit Depth > 8 Bits per Channel / 16 Bits per Channel (undoable).
    Running out of memory while widening leaves the image at 8 bits and
    says so (32-bit builds hit this first).
  - A watcher (a timer on the main form) keeps the 16-bit data in step with
    the 8-bit proxy when the program is idle (TImgDocument.SyncHi). When an
    8-bit tool changed pixels of a 16-bit image it says once per document
    that the affected area lost its extra precision; the message has a
    "don't show again" box (stored in hibit.ini in the feature settings).
  - The save prompt for 16-bit images: PNG, TIFF and PSD at 16 or 8 bits,
    AVIF at 12, 10 or 8 bits.
  - Text for the window title (bits per channel of the active image).

  The engine side is ImgHiBit; FPMain calls HiBitAttach, HiBitTitleSuffix and
  HiBitSaveOptions from small marked blocks.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  System.SysUtils, System.Classes, System.UITypes,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.StdCtrls, FMX.ListBox, FMX.Dialogs,
  ImgCore, ImgUndo, ImgHiBit, ImgPng, ImgTiff, ImgPsd, ImgAvif, ImgMacro,
  FPPlugins, FPDialogs;

type
  (* parameters of Image > Bit Depth (kept apart from any UI so a recorded
     step can replay them) *)
  THiDepthParams = record
    Depth: Integer;   (* 8 or 16 *)
  end;

  (* bits per channel a save writes for a 16-bit image *)
  THiSaveParams = record
    Bits: Integer;    (* PNG / TIFF / PSD: 16 or 8; AVIF: 12, 10 or 8 *)
  end;

(* Image > Bit Depth: converts Host.Doc to P.Depth with an undo step;
   False (and a message) when there is not enough memory *)
function HiBitSetDepth(Host: TFPHost; const P: THiDepthParams): Boolean;
(* applies P to the encoder options for Ext *)
procedure HiBitApplySaveParams(const Ext: string; const P: THiSaveParams);
(* before a save: for a 16-bit image and an extension that can keep more
   than 8 bits, sets the encoder options, asking when Ask is True. False
   when the user cancelled. 8-bit images and other formats: True, nothing
   changes (they save exactly as before). *)
function HiBitSaveOptions(Doc: TImgDocument; const Ext: string; Ask: Boolean): Boolean;
(* '8-bit' / '16-bit' *)
function HiBitDepthText(Doc: TImgDocument): string;
(* for the window title: ' (16 bits per channel)' for a 16-bit image, else '' *)
function HiBitTitleSuffix(Doc: TImgDocument): string;
(* starts the watcher; called once by the main form *)
procedure HiBitAttach(Host: TFPHost);

implementation

const
  SettingsFile = 'hibit.ini';
  KeyNoWarning = 'NoToolWarning';

type
  THiWatcher = class(TComponent)
  private
    FHost: TFPHost;
    FTimer: TTimer;
    FDoc: TImgDocument;
    FSeenStamp, FSyncedStamp: Cardinal;
    procedure Tick(Sender: TObject);
  public
    constructor CreateWatcher(AOwner: TComponent; AHost: TFPHost);
  end;

  THiWarnDlg = class(TFPDialog)
  public
    Check: TCheckBox;
    constructor CreateWarn;
  end;

  THiSaveDlg = class(TFPDialog)
  public
    Combo: TComboBox;
    constructor CreateSave(const Ext: string; Index: Integer);
  end;

var
  GHost: TFPHost;
  GNoWarning: Boolean;
  GSettingsRead: Boolean;
  (* last choices, used again by a plain Save *)
  GBits16: Integer = 16;      (* PNG / TIFF / PSD *)
  GBitsAvif: Integer = 10;

(* ---------- settings ---------- *)

function SettingsPath: string;
begin
  Result := '';
  if GHost <> nil then
    Result := IncludeTrailingPathDelimiter(GHost.SettingsDir) + SettingsFile;
end;

procedure ReadSettings;
var
  L: TStringList;
begin
  if GSettingsRead then Exit;
  GSettingsRead := True;
  if (SettingsPath = '') or not FileExists(SettingsPath) then Exit;
  L := TStringList.Create;
  try
    try
      L.LoadFromFile(SettingsPath);
      GNoWarning := L.Values[KeyNoWarning] = '1';
    except
      on Exception do ;
    end;
  finally
    L.Free;
  end;
end;

procedure WriteSettings;
var
  L: TStringList;
begin
  if SettingsPath = '' then Exit;
  L := TStringList.Create;
  try
    if GNoWarning then L.Values[KeyNoWarning] := '1' else L.Values[KeyNoWarning] := '0';
    try
      ForceDirectories(ExtractFilePath(SettingsPath));
      L.SaveToFile(SettingsPath);
    except
      on Exception do ;
    end;
  finally
    L.Free;
  end;
end;

(* ---------- dialogs ---------- *)

constructor THiWarnDlg.CreateWarn;
var
  L: TLabel;
begin
  inherited CreateDlg('16 Bits per Channel', 380, 150);
  L := AddLabel(HiToolMessage, 16, 14, 348);
  L.WordWrap := True;
  L.Height := 48;
  Check := AddCheck('Don''t show this message again', 16, 70, False, 300);
  AddButton('OK', 284, 110, 80, mrOk);
end;

constructor THiSaveDlg.CreateSave(const Ext: string; Index: Integer);
begin
  inherited CreateDlg('Bit Depth', 320, 120);
  AddLabel('Save ' + UpperCase(Copy(Ext, 2, MaxInt)) + ' with', 12, 16, 120);
  if Ext = '.avif' then
    Combo := AddCombo(140, 14, 168, ['12 bits per channel', '10 bits per channel', '8 bits per channel'], Index)
  else
    Combo := AddCombo(140, 14, 168, ['16 bits per channel', '8 bits per channel'], Index);
  AddOkCancel('Save');
end;

procedure ShowToolWarning;
var
  D: THiWarnDlg;
begin
  ReadSettings;
  if GNoWarning then Exit;
  D := THiWarnDlg.CreateWarn;
  try
    D.ShowModal;
    if D.Check.IsChecked then
    begin
      GNoWarning := True;
      WriteSettings;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- watcher ---------- *)

constructor THiWatcher.CreateWatcher(AOwner: TComponent; AHost: TFPHost);
begin
  inherited Create(AOwner);
  FHost := AHost;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 300;
  FTimer.OnTimer := Tick;
  FTimer.Enabled := True;
end;

procedure THiWatcher.Tick(Sender: TObject);
var
  D: TImgDocument;
begin
  D := FHost.Doc;
  if (D = nil) or not HiDocIs16(D) then
  begin
    FDoc := nil;
    Exit;
  end;
  (* not while a dialog previews on the document, nor while another window
     (a modal dialog) is active *)
  if (HiSyncHold > 0) or not FHost.MainForm.Active then Exit;
  if D <> FDoc then
  begin
    FDoc := D;
    FSeenStamp := D.ChangeStamp;
    FSyncedStamp := D.ChangeStamp - 1;
    Exit;
  end;
  (* wait for one quiet tick after a change, so a stroke in progress is
     not synchronised pixel by pixel *)
  if D.ChangeStamp <> FSeenStamp then
  begin
    FSeenStamp := D.ChangeStamp;
    Exit;
  end;
  if FSyncedStamp = D.ChangeStamp then Exit;
  FSyncedStamp := D.ChangeStamp;
  try
    D.SyncHi;
  except
    on E: EOutOfMemory do
    begin
      FTimer.Enabled := False;
      try
        ShowMessage(HiMemoryMessage);
      finally
        FTimer.Enabled := True;
      end;
      Exit;
    end;
  end;
  if (D.HiPrecisionLost > 0) and not D.HiWarned then
  begin
    D.HiWarned := True;
    FTimer.Enabled := False;
    try
      ShowToolWarning;
    finally
      FTimer.Enabled := True;
    end;
  end;
end;

(* ---------- commands ---------- *)

function HiBitSetDepth(Host: TFPHost; const P: THiDepthParams): Boolean;
var
  D: TImgDocument;
  Depth: Integer;
  MP: TMacroParams;
begin
  Result := False;
  D := Host.Doc;
  if D = nil then Exit;
  if P.Depth = 16 then Depth := 16 else Depth := 8;
  if D.BitDepth = Depth then
  begin
    Host.SetStatus(Format('The image already has %d bits per channel', [Depth]));
    Result := True;
    Exit;
  end;
  (* through the macro command, so it is recorded and has its undo step *)
  MP := TMacroParams.Create;
  try
    MP.SetStr('bits', IntToStr(Depth));
    if not Host.RunCommand('image.bit-depth', MP, Format('Bit Depth: %d bits per channel', [Depth])) then Exit;
  finally
    MP.Free;
  end;
  Host.SetStatus(Format('%d bits per channel', [Depth]));
  Result := True;
end;

procedure CmdDepth8(Host: TFPHost);
var
  P: THiDepthParams;
begin
  P.Depth := 8;
  HiBitSetDepth(Host, P);
end;

procedure CmdDepth16(Host: TFPHost);
var
  P: THiDepthParams;
begin
  P.Depth := 16;
  HiBitSetDepth(Host, P);
end;

(* ---------- saving ---------- *)

function IsHiExt(const Ext: string): Boolean;
begin
  Result := (Ext = '.png') or (Ext = '.tif') or (Ext = '.tiff') or (Ext = '.psd') or (Ext = '.avif');
end;

procedure HiBitApplySaveParams(const Ext: string; const P: THiSaveParams);
begin
  if Ext = '.avif' then
  begin
    if (P.Bits = 12) or (P.Bits = 10) then AvifSaveBitDepth := P.Bits else AvifSaveBitDepth := 8;
  end
  else if Ext = '.png' then
    PngSave8 := P.Bits <= 8
  else if (Ext = '.tif') or (Ext = '.tiff') then
    TiffSave8 := P.Bits <= 8
  else if Ext = '.psd' then
    PsdSave8 := P.Bits <= 8;
end;

function HiBitSaveOptions(Doc: TImgDocument; const Ext: string; Ask: Boolean): Boolean;
var
  E: string;
  P: THiSaveParams;
  D: THiSaveDlg;
  Index: Integer;
begin
  Result := True;
  E := LowerCase(Ext);
  if (Doc = nil) or not HiDocIs16(Doc) or not IsHiExt(E) then Exit;
  if E = '.avif' then P.Bits := GBitsAvif else P.Bits := GBits16;
  if Ask then
  begin
    if E = '.avif' then
    begin
      if P.Bits = 12 then Index := 0 else if P.Bits = 10 then Index := 1 else Index := 2;
    end
    else if P.Bits = 16 then Index := 0
    else Index := 1;
    D := THiSaveDlg.CreateSave(E, Index);
    try
      if not D.Execute then Exit(False);
      Index := D.Combo.ItemIndex;
    finally
      D.Free;
    end;
    if E = '.avif' then
    begin
      case Index of
        0: P.Bits := 12;
        1: P.Bits := 10;
      else
        P.Bits := 8;
      end;
      GBitsAvif := P.Bits;
    end
    else
    begin
      if Index = 0 then P.Bits := 16 else P.Bits := 8;
      GBits16 := P.Bits;
    end;
  end;
  HiBitApplySaveParams(E, P);
end;

function HiBitDepthText(Doc: TImgDocument): string;
begin
  if (Doc <> nil) and HiDocIs16(Doc) then Result := '16-bit' else Result := '8-bit';
end;

function HiBitTitleSuffix(Doc: TImgDocument): string;
begin
  if (Doc <> nil) and HiDocIs16(Doc) then Result := ' (16 bits per channel)' else Result := '';
end;

procedure HiBitAttach(Host: TFPHost);
begin
  GHost := Host;
  if (Host <> nil) and (Host.MainForm <> nil) then
    THiWatcher.CreateWatcher(Host.MainForm, Host);
end;

initialization
  RegisterCommand('Image', 'Bit Depth', '8 Bits per Channel', 0, fnDoc, CmdDepth8);
  RegisterCommand('Image', 'Bit Depth', '16 Bits per Channel', 0, fnDoc, CmdDepth16);
end.
