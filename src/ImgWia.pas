unit ImgWia;

(*
  FMXPaint - Windows Image Acquisition (WIA 2.0) logic, without COM.

  TWiaBackend is the narrow set of WIA operations FMXPaint needs (list
  devices, WIA's own chooser and scan dialog, scan items, properties,
  children, transfer to a file). The Windows implementation (app/FPWiaCom)
  drives the WIA Automation Layer through late-bound COM; tests use a mock.

  TWiaAcquirer holds the logic on top: which device to use, which item
  (flatbed or feeder), the scan properties from TAcquireSettings for
  "Acquire without Dialog", looping over feeder pages until WIA reports an
  empty feeder, walking a camera's folders for its pictures, loading every
  transferred file into a TRaster, deleting the temporary files, and
  turning WIA error codes into sentences.

  Property ids and error codes are the published WIA values (wiadef.h).

  Pure Object Pascal (FPC and Delphi).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgAcquire;

const
  WIA_ERROR_GENERAL_ERROR = $80210001;
  WIA_ERROR_PAPER_JAM = $80210002;
  WIA_ERROR_PAPER_EMPTY = $80210003;
  WIA_ERROR_PAPER_PROBLEM = $80210004;
  WIA_ERROR_OFFLINE = $80210005;
  WIA_ERROR_BUSY = $80210006;
  WIA_ERROR_WARMING_UP = $80210007;
  WIA_ERROR_USER_INTERVENTION = $80210008;
  WIA_ERROR_ITEM_DELETED = $80210009;
  WIA_ERROR_DEVICE_COMMUNICATION = $8021000A;
  WIA_ERROR_INVALID_COMMAND = $8021000B;
  WIA_ERROR_INCORRECT_HARDWARE_SETTING = $8021000C;
  WIA_ERROR_DEVICE_LOCKED = $8021000D;
  WIA_ERROR_EXCEPTION_IN_DRIVER = $8021000E;
  WIA_ERROR_INVALID_DRIVER_RESPONSE = $8021000F;
  WIA_S_NO_DEVICE_AVAILABLE = $80210015;
  WIA_ERROR_COVER_OPEN = $80210016;
  WIA_ERROR_LAMP_OFF = $80210017;
  (* the user pressed Cancel (automation layer and Win32 ERROR_CANCELLED) *)
  WIA_ERROR_USER_CANCELLED = $80210064;
  HRESULT_ERROR_CANCELLED = $800704C7;
  HRESULT_CO_E_CLASSSTRING = $800401F3;
  HRESULT_REGDB_E_CLASSNOTREG = $80040154;
  HRESULT_E_ACCESSDENIED = $80070005;
  HRESULT_E_OUTOFMEMORY = $8007000E;

  (* item properties *)
  WIA_IPA_ITEM_NAME = 4098;
  WIA_IPA_FULL_ITEM_NAME = 4099;
  WIA_IPA_ITEM_FLAGS = 4101;
  WIA_IPA_DATATYPE = 4103;
  WIA_IPA_DEPTH = 4104;
  WIA_IPA_ITEM_SIZE = 4116;
  WIA_IPS_CUR_INTENT = 6146;
  WIA_IPS_XRES = 6147;
  WIA_IPS_YRES = 6148;
  WIA_IPS_XPOS = 6149;
  WIA_IPS_YPOS = 6150;
  WIA_IPS_XEXTENT = 6151;
  WIA_IPS_YEXTENT = 6152;
  (* device properties *)
  WIA_DPS_DOCUMENT_HANDLING_SELECT = 3088;
  WIA_DPS_PAGES = 3096;

  WIA_INTENT_IMAGE_TYPE_COLOR = 1;
  WIA_INTENT_IMAGE_TYPE_GRAYSCALE = 2;
  WIA_INTENT_IMAGE_TYPE_TEXT = 4;
  WIA_DATA_THRESHOLD = 0;
  WIA_DATA_GRAYSCALE = 2;
  WIA_DATA_COLOR = 3;
  WIA_FEEDER = 1;
  WIA_FLATBED = 2;

  (* WiaItemFlag *)
  WiaImageItemFlag = $1;
  WiaFileItemFlag = $2;
  WiaFolderItemFlag = $4;
  WiaVideoItemFlag = $10000;

  WiaFormatBMP = '{B96B3CAB-0728-11D3-9D7B-0000F81EF32E}';
  WiaFormatPNG = '{B96B3CAF-0728-11D3-9D7B-0000F81EF32E}';
  WiaFormatJPEG = '{B96B3CAE-0728-11D3-9D7B-0000F81EF32E}';
  WiaFormatTIFF = '{B96B3CB1-0728-11D3-9D7B-0000F81EF32E}';

  WiaMaxFeederPages = 2000;
  WiaMaxCameraItems = 20000;

type
  TWiaDeviceKind = (wdUnknown, wdScanner, wdCamera, wdVideo);

  TWiaDevice = record
    Id: string;
    Name: string;
    Kind: TWiaDeviceKind;
  end;
  TWiaDeviceArray = array of TWiaDevice;

  TWiaItem = record
    Id: string;          (* WIA ItemID *)
    Name: string;
    Path: string;        (* folders from the device root, '/'-separated *)
    IsFolder: Boolean;
    IsImage: Boolean;
    Size: Int64;         (* bytes, 0 = unknown *)
  end;
  TWiaItemArray = array of TWiaItem;
  TWiaIdArray = array of string;

  TWiaTransfer = record
    FileName: string;    (* temporary file written by the backend *)
    DPI: Integer;        (* 0 = unknown *)
  end;

  EWiaError = class(Exception)
  public
    Code: Cardinal;
    constructor CreateCode(ACode: Cardinal; const Msg: string);
  end;

  TWiaBackend = class
  public
    (* False with a reason when WIA cannot be used at all *)
    function Available(out Reason: string): Boolean; virtual; abstract;
    function Devices: TWiaDeviceArray; virtual; abstract;
    (* WIA's own device chooser for Kind; False when cancelled *)
    function ChooseDevice(Kind: TWiaDeviceKind; out Id: string): Boolean; virtual; abstract;
    (* WIA's own scan dialog (preview, area, colour); the items to
       transfer; False when cancelled *)
    function ChooseScanItems(const DeviceId: string; out ItemIds: TWiaIdArray): Boolean; virtual; abstract;
    (* the flatbed or the feeder item, '' when the device has none *)
    function ScanItem(const DeviceId: string; Feeder: Boolean): string; virtual; abstract;
    function IsFeederItem(const DeviceId, ItemId: string): Boolean; virtual; abstract;
    (* sets an item property (a device property when ItemId = ''), clamped
       to what the driver allows; False when not supported *)
    function SetProperty(const DeviceId, ItemId: string; PropId, Value: Integer): Boolean; virtual; abstract;
    (* child items of ItemId ('' = the device root) *)
    function Children(const DeviceId, ItemId: string): TWiaItemArray; virtual; abstract;
    (* transfers an item into a new temporary file; FormatId '' = the
       item's own format. Raises EWiaError. *)
    function Transfer(const DeviceId, ItemId, FormatId: string; ShowProgress: Boolean): TWiaTransfer; virtual; abstract;
  end;

  (* loads a transferred file; raises on failure *)
  TWiaRasterLoader = function(const FileName: string; out DPI: Integer): TRaster;

  TWiaAcquirer = class
  private
    FBackend: TWiaBackend;
    FLoader: TWiaRasterLoader;
    FWarnings: string;
    procedure Warn(const S: string);
    function LoadTransfer(const T: TWiaTransfer; DefaultDPI: Integer; out DPI: Integer): TRaster;
    function TransferPages(const DeviceId, ItemId, FormatId: string; Feeder, ShowProgress: Boolean;
      DefaultDPI: Integer; Pages: TAcquiredPages; out Msg: string): TAcquireOutcome;
    procedure ApplyScanSettings(const DeviceId, ItemId: string; const S: TAcquireSettings);
    procedure CollectImages(const DeviceId, ItemId, Path: string; Depth: Integer;
      var List: TWiaItemArray; var N: Integer);
  public
    constructor Create(ABackend: TWiaBackend; ALoader: TWiaRasterLoader);
    (* the device to use: S.DeviceId when connected, else the only device
       of Kind, else WIA's chooser (when AllowChooser). Updates S.
       Raises EAcquireError (aeNoDevice, aeCancelled, aeNotAvailable). *)
    function ResolveDevice(var S: TAcquireSettings; Kind: TWiaDeviceKind; AllowChooser: Boolean): string;
    (* scan with WIA's dialog (ShowUI) or with the settings in S *)
    function Scan(var S: TAcquireSettings; ShowUI: Boolean; Pages: TAcquiredPages;
      out Msg: string): TAcquireOutcome;
    (* every picture on a camera or phone, folders walked *)
    function CameraImages(const DeviceId: string): TWiaItemArray;
    (* transfers the chosen pictures; unreadable ones are skipped and named in Msg *)
    function ImportItems(const DeviceId: string; const Items: TWiaItemArray;
      Pages: TAcquiredPages; out Msg: string): TAcquireOutcome;
    property Warnings: string read FWarnings;
  end;

function WiaErrorText(Code: Cardinal): string;
function WiaErrorKind(Code: Cardinal): TAcquireErrorKind;
function WiaIsCancel(Code: Cardinal): Boolean;
function WiaKindFromType(DeviceType: Integer): TWiaDeviceKind;

implementation

constructor EWiaError.CreateCode(ACode: Cardinal; const Msg: string);
begin
  inherited Create(Msg);
  Code := ACode;
end;

function WiaIsCancel(Code: Cardinal): Boolean;
begin
  Result := (Code = WIA_ERROR_USER_CANCELLED) or (Code = HRESULT_ERROR_CANCELLED);
end;

function WiaKindFromType(DeviceType: Integer): TWiaDeviceKind;
begin
  case DeviceType of
    1: Result := wdScanner;
    2: Result := wdCamera;
    3: Result := wdVideo;
  else
    Result := wdUnknown;
  end;
end;

function WiaErrorText(Code: Cardinal): string;
begin
  case Code of
    WIA_ERROR_GENERAL_ERROR: Result := 'The device reported a general error.';
    WIA_ERROR_PAPER_JAM: Result := 'The paper is jammed in the document feeder.';
    WIA_ERROR_PAPER_EMPTY: Result := 'The document feeder is empty. Load the pages and try again.';
    WIA_ERROR_PAPER_PROBLEM: Result := 'There is a problem with the paper in the document feeder.';
    WIA_ERROR_OFFLINE: Result := 'The device is switched off or not connected.';
    WIA_ERROR_BUSY: Result := 'The device is busy. Close other programs that use it and try again.';
    WIA_ERROR_WARMING_UP: Result := 'The scanner is warming up. Try again in a moment.';
    WIA_ERROR_USER_INTERVENTION: Result := 'The device needs attention (check its display or lid).';
    WIA_ERROR_ITEM_DELETED: Result := 'The picture was deleted from the device.';
    WIA_ERROR_DEVICE_COMMUNICATION: Result := 'The connection to the device failed. Check the cable or network.';
    WIA_ERROR_INVALID_COMMAND: Result := 'The device does not support this request.';
    WIA_ERROR_INCORRECT_HARDWARE_SETTING: Result := 'A device setting is incorrect.';
    WIA_ERROR_DEVICE_LOCKED: Result := 'The device is locked (in use by another program, or its transport lock is on).';
    WIA_ERROR_EXCEPTION_IN_DRIVER: Result := 'The device driver failed.';
    WIA_ERROR_INVALID_DRIVER_RESPONSE: Result := 'The device driver gave an invalid answer.';
    WIA_S_NO_DEVICE_AVAILABLE: Result := 'No WIA scanner or camera is connected.';
    WIA_ERROR_COVER_OPEN: Result := 'The scanner cover is open.';
    WIA_ERROR_LAMP_OFF: Result := 'The scanner lamp is off.';
    WIA_ERROR_USER_CANCELLED, HRESULT_ERROR_CANCELLED: Result := 'Cancelled.';
    HRESULT_CO_E_CLASSSTRING, HRESULT_REGDB_E_CLASSNOTREG:
      Result := 'Windows Image Acquisition (WIA) is not installed on this computer.';
    HRESULT_E_ACCESSDENIED: Result := 'Access to the device was denied.';
    HRESULT_E_OUTOFMEMORY: Result := 'There is not enough memory.';
  else
    Result := Format('The device reported error 0x%.8x.', [Code]);
  end;
end;

function WiaErrorKind(Code: Cardinal): TAcquireErrorKind;
begin
  case Code of
    WIA_ERROR_BUSY, WIA_ERROR_DEVICE_LOCKED, WIA_ERROR_WARMING_UP: Result := aeBusy;
    WIA_ERROR_OFFLINE, WIA_S_NO_DEVICE_AVAILABLE, WIA_ERROR_DEVICE_COMMUNICATION: Result := aeNoDevice;
    HRESULT_CO_E_CLASSSTRING, HRESULT_REGDB_E_CLASSNOTREG: Result := aeNotAvailable;
  else
    if WiaIsCancel(Code) then Result := aeCancelled else Result := aeFailed;
  end;
end;

{ TWiaAcquirer }

constructor TWiaAcquirer.Create(ABackend: TWiaBackend; ALoader: TWiaRasterLoader);
begin
  inherited Create;
  FBackend := ABackend;
  FLoader := ALoader;
end;

procedure TWiaAcquirer.Warn(const S: string);
begin
  if Pos(S, FWarnings) > 0 then Exit;
  if FWarnings <> '' then FWarnings := FWarnings + ' ';
  FWarnings := FWarnings + S;
end;

procedure RaiseWia(E: EWiaError);
begin
  raise EAcquireError.CreateKind(WiaErrorKind(E.Code), WiaErrorText(E.Code), E.Code);
end;

function TWiaAcquirer.ResolveDevice(var S: TAcquireSettings; Kind: TWiaDeviceKind;
  AllowChooser: Boolean): string;
var
  Why, Id: string;
  L: TWiaDeviceArray;
  I, N, Found: Integer;
begin
  Result := '';
  if not FBackend.Available(Why) then
    raise EAcquireError.CreateKind(aeNotAvailable, Why);
  try
    L := FBackend.Devices;
  except
    on E: EWiaError do
    begin
      RaiseWia(E);
      Exit;
    end;
  end;
  (* the saved device, when it is still there *)
  if (S.Api = aaWia) and (S.DeviceId <> '') then
    for I := 0 to High(L) do
      if L[I].Id = S.DeviceId then
      begin
        S.DeviceName := L[I].Name;
        Exit(L[I].Id);
      end;
  N := 0;
  Found := -1;
  for I := 0 to High(L) do
    if (Kind = wdUnknown) or (L[I].Kind = Kind) or
      ((Kind = wdCamera) and (L[I].Kind = wdUnknown)) then
    begin
      Inc(N);
      if Found < 0 then Found := I;
    end;
  if N = 0 then
  begin
    if Kind = wdCamera then
      raise EAcquireError.CreateKind(aeNoDevice, 'No camera or phone was found. Connect it, ' +
        'unlock it and allow access to photos (on Android choose "Transfer photos (PTP)").')
    else
      raise EAcquireError.CreateKind(aeNoDevice, 'No WIA scanner was found. Check that it is ' +
        'switched on and connected, and that its driver is installed.');
  end;
  if (N = 1) or not AllowChooser then
  begin
    S.DeviceName := L[Found].Name;
    Exit(L[Found].Id);
  end;
  try
    if not FBackend.ChooseDevice(Kind, Id) then
      raise EAcquireError.CreateKind(aeCancelled, 'Cancelled.');
  except
    on E: EWiaError do
    begin
      RaiseWia(E);
      Exit;
    end;
  end;
  Result := Id;
  S.DeviceName := '';
  for I := 0 to High(L) do
    if L[I].Id = Id then S.DeviceName := L[I].Name;
end;

function TWiaAcquirer.LoadTransfer(const T: TWiaTransfer; DefaultDPI: Integer; out DPI: Integer): TRaster;
var
  FileDpi: Integer;
begin
  try
    Result := FLoader(T.FileName, FileDpi);
  finally
    if (T.FileName <> '') and FileExists(T.FileName) then DeleteFile(T.FileName);
  end;
  DPI := T.DPI;
  if DPI <= 0 then DPI := FileDpi;
  if DPI <= 0 then DPI := DefaultDPI;
end;

function TWiaAcquirer.TransferPages(const DeviceId, ItemId, FormatId: string;
  Feeder, ShowProgress: Boolean; DefaultDPI: Integer; Pages: TAcquiredPages;
  out Msg: string): TAcquireOutcome;
var
  T: TWiaTransfer;
  R: TRaster;
  DPI, Count: Integer;
begin
  Msg := '';
  Result := aoDone;
  Count := 0;
  repeat
    try
      T := FBackend.Transfer(DeviceId, ItemId, FormatId, ShowProgress);
    except
      on E: EWiaError do
      begin
        if Feeder and (E.Code = WIA_ERROR_PAPER_EMPTY) and (Count > 0) then
          Exit(aoDone);  (* the feeder ran out: the batch is complete *)
        if WiaIsCancel(E.Code) then
        begin
          Msg := 'Scanning was cancelled.';
          Exit(aoCancelled);
        end;
        if Pages.Count = 0 then RaiseWia(E);
        Msg := WiaErrorText(E.Code);
        Exit(aoFailed);
      end;
    end;
    try
      R := LoadTransfer(T, DefaultDPI, DPI);
    except
      on E: Exception do
      begin
        if E is EAcquireError then raise;
        Msg := 'The scanned image could not be read: ' + E.Message;
        if Pages.Count = 0 then raise EAcquireError.CreateKind(aeFailed, Msg);
        Exit(aoFailed);
      end;
    end;
    Pages.Add(R, DPI, 'Page ' + IntToStr(Pages.Count + 1));
    Inc(Count);
  until not Feeder or (Count >= WiaMaxFeederPages);
end;

procedure TWiaAcquirer.ApplyScanSettings(const DeviceId, ItemId: string; const S: TAcquireSettings);
var
  Intent, DataType, X, Y, W, H: Integer;
begin
  case S.Color of
    acGray:
      begin
        Intent := WIA_INTENT_IMAGE_TYPE_GRAYSCALE;
        DataType := WIA_DATA_GRAYSCALE;
      end;
    acBW:
      begin
        Intent := WIA_INTENT_IMAGE_TYPE_TEXT;
        DataType := WIA_DATA_THRESHOLD;
      end;
  else
    Intent := WIA_INTENT_IMAGE_TYPE_COLOR;
    DataType := WIA_DATA_COLOR;
  end;
  (* the intent first: drivers reset resolution and area from it *)
  if not FBackend.SetProperty(DeviceId, ItemId, WIA_IPS_CUR_INTENT, Intent) then
    if not FBackend.SetProperty(DeviceId, ItemId, WIA_IPA_DATATYPE, DataType) then
      Warn('The colour mode was not accepted.');
  if not FBackend.SetProperty(DeviceId, ItemId, WIA_IPS_XRES, S.DPI) then
    Warn('The resolution was not accepted.');
  FBackend.SetProperty(DeviceId, ItemId, WIA_IPS_YRES, S.DPI);
  if AcquireAreaPixels(S, X, Y, W, H) then
  begin
    if not (FBackend.SetProperty(DeviceId, ItemId, WIA_IPS_XPOS, X) and
      FBackend.SetProperty(DeviceId, ItemId, WIA_IPS_YPOS, Y) and
      FBackend.SetProperty(DeviceId, ItemId, WIA_IPS_XEXTENT, W) and
      FBackend.SetProperty(DeviceId, ItemId, WIA_IPS_YEXTENT, H)) then
      Warn('The scan area was not accepted.');
  end;
end;

function TWiaAcquirer.Scan(var S: TAcquireSettings; ShowUI: Boolean; Pages: TAcquiredPages;
  out Msg: string): TAcquireOutcome;
var
  Dev, Item: string;
  Ids: TWiaIdArray;
  I: Integer;
  Feeder: Boolean;
  M: string;
begin
  Msg := '';
  FWarnings := '';
  Dev := ResolveDevice(S, wdScanner, ShowUI);
  S.Api := aaWia;
  S.DeviceId := Dev;
  Result := aoDone;
  if ShowUI then
  begin
    try
      if not FBackend.ChooseScanItems(Dev, Ids) then
      begin
        Msg := 'Scanning was cancelled.';
        Exit(aoCancelled);
      end;
    except
      on E: EWiaError do
      begin
        if WiaIsCancel(E.Code) then
        begin
          Msg := 'Scanning was cancelled.';
          Exit(aoCancelled);
        end;
        RaiseWia(E);
      end;
    end;
    for I := 0 to High(Ids) do
    begin
      Feeder := FBackend.IsFeederItem(Dev, Ids[I]);
      Result := TransferPages(Dev, Ids[I], WiaFormatBMP, Feeder, True, 0, Pages, M);
      if M <> '' then Msg := M;
      if Result <> aoDone then Break;
    end;
  end
  else
  begin
    Item := FBackend.ScanItem(Dev, S.UseFeeder);
    if Item = '' then
    begin
      if S.UseFeeder then
        raise EAcquireError.CreateKind(aeFailed, 'This scanner has no document feeder.');
      raise EAcquireError.CreateKind(aeFailed, 'This device has nothing to scan from.');
    end;
    Feeder := S.UseFeeder;
    if Feeder then
    begin
      FBackend.SetProperty(Dev, '', WIA_DPS_DOCUMENT_HANDLING_SELECT, WIA_FEEDER);
      FBackend.SetProperty(Dev, '', WIA_DPS_PAGES, 0);
    end;
    ApplyScanSettings(Dev, Item, S);
    Result := TransferPages(Dev, Item, WiaFormatBMP, Feeder, False, S.DPI, Pages, Msg);
  end;
  if (Result = aoDone) and (FWarnings <> '') then Msg := Trim(Msg + ' ' + FWarnings);
end;

procedure TWiaAcquirer.CollectImages(const DeviceId, ItemId, Path: string; Depth: Integer;
  var List: TWiaItemArray; var N: Integer);
var
  C: TWiaItemArray;
  I: Integer;
  Sub: string;
begin
  if (Depth > 12) or (N >= WiaMaxCameraItems) then Exit;
  C := FBackend.Children(DeviceId, ItemId);
  for I := 0 to High(C) do
  begin
    if N >= WiaMaxCameraItems then Exit;
    if C[I].IsFolder then
    begin
      if Path = '' then Sub := C[I].Name else Sub := Path + '/' + C[I].Name;
      CollectImages(DeviceId, C[I].Id, Sub, Depth + 1, List, N);
    end
    else if C[I].IsImage then
    begin
      if N >= Length(List) then SetLength(List, Max(16, N * 2));
      List[N] := C[I];
      List[N].Path := Path;
      Inc(N);
    end;
  end;
end;

function TWiaAcquirer.CameraImages(const DeviceId: string): TWiaItemArray;
var
  N: Integer;
begin
  Result := nil;
  N := 0;
  try
    CollectImages(DeviceId, '', '', 0, Result, N);
  except
    on E: EWiaError do RaiseWia(E);
  end;
  SetLength(Result, N);
end;

function TWiaAcquirer.ImportItems(const DeviceId: string; const Items: TWiaItemArray;
  Pages: TAcquiredPages; out Msg: string): TAcquireOutcome;
var
  I, DPI, Failed: Integer;
  T: TWiaTransfer;
  R: TRaster;
  FirstErr: string;
begin
  Msg := '';
  Result := aoDone;
  Failed := 0;
  FirstErr := '';
  for I := 0 to High(Items) do
  begin
    try
      T := FBackend.Transfer(DeviceId, Items[I].Id, '', True);
      R := LoadTransfer(T, 0, DPI);
      Pages.Add(R, DPI, ChangeFileExt(Items[I].Name, ''));
    except
      on E: EWiaError do
      begin
        if WiaIsCancel(E.Code) then
        begin
          Msg := 'The import was cancelled.';
          Exit(aoCancelled);
        end;
        if WiaErrorKind(E.Code) in [aeNoDevice, aeBusy] then
        begin
          if Pages.Count = 0 then RaiseWia(E);
          Msg := WiaErrorText(E.Code);
          Exit(aoFailed);
        end;
        Inc(Failed);
        if FirstErr = '' then FirstErr := Items[I].Name + ': ' + WiaErrorText(E.Code);
      end;
      on E: Exception do
      begin
        if E is EAcquireError then raise;
        Inc(Failed);
        if FirstErr = '' then FirstErr := Items[I].Name + ': ' + E.Message;
      end;
    end;
  end;
  if Failed > 0 then
  begin
    Msg := Format('%d of %d pictures could not be imported (%s).', [Failed, Length(Items), FirstErr]);
    if Pages.Count = 0 then Result := aoFailed;
  end;
end;

end.
