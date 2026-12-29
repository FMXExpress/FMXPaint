unit FPWiaCom;

(*
  FMXPaint - the WIA back end on Windows: the WIA 2.0 Automation Layer
  (wiaaut.dll: WIA.DeviceManager, WIA.CommonDialog) through late-bound COM.

  It implements ImgWia.TWiaBackend; all logic (which item, feeder loop,
  errors, camera folders) lives in ImgWia.TWiaAcquirer and is tested with a
  mock. Every COM failure is turned into EWiaError carrying the HRESULT.

  Transfers are written to temporary files (ImageFile.SaveFile), loaded by
  the caller and deleted.

  On other platforms CreateWiaBackend returns a backend that reports
  "not available".
*)

interface

uses
  System.SysUtils, System.Classes,
  ImgCore, ImgAcquire, ImgWia;

function CreateWiaBackend: TWiaBackend;

implementation

{$IFDEF MSWINDOWS}

uses
  System.Variants, System.Win.ComObj, System.IOUtils, Winapi.Windows, Winapi.ActiveX;

type
  TWiaComBackend = class(TWiaBackend)
  private
    FManager: OleVariant;
    FDialog: OleVariant;
    FDevice: OleVariant;
    FDeviceId: string;
    FComInit: Boolean;
    function Manager: OleVariant;
    function Dialog: OleVariant;
    function Device(const DeviceId: string): OleVariant;
    function ItemOf(const DeviceId, ItemId: string): OleVariant;
    function PropValue(const Obj: OleVariant; PropId: Integer; out Value: OleVariant): Boolean;
    function ItemName(const Item: OleVariant): string;
  public
    constructor Create;
    destructor Destroy; override;
    function Available(out Reason: string): Boolean; override;
    function Devices: TWiaDeviceArray; override;
    function ChooseDevice(Kind: TWiaDeviceKind; out Id: string): Boolean; override;
    function ChooseScanItems(const DeviceId: string; out ItemIds: TWiaIdArray): Boolean; override;
    function ScanItem(const DeviceId: string; Feeder: Boolean): string; override;
    function IsFeederItem(const DeviceId, ItemId: string): Boolean; override;
    function SetProperty(const DeviceId, ItemId: string; PropId, Value: Integer): Boolean; override;
    function Children(const DeviceId, ItemId: string): TWiaItemArray; override;
    function Transfer(const DeviceId, ItemId, FormatId: string; ShowProgress: Boolean): TWiaTransfer; override;
  end;

const
  WIA_DPS_DOCUMENT_HANDLING_CAPABILITIES = 3086;
  WIA_DPS_DOCUMENT_HANDLING_STATUS = 3087;
  FEED = 1;
  (* WiaSubType *)
  RangeSubType = 1;
  ListSubType = 2;

procedure RaiseCom(E: Exception);
begin
  if E is EWiaError then raise EWiaError.CreateCode(EWiaError(E).Code, E.Message);
  if E is EOleSysError then
    raise EWiaError.CreateCode(Cardinal(EOleSysError(E).ErrorCode), E.Message);
  raise EWiaError.CreateCode(WIA_ERROR_GENERAL_ERROR, E.Message);
end;

function IsNothing(const V: OleVariant): Boolean;
begin
  Result := VarIsClear(V) or VarIsNull(V) or VarIsEmpty(V) or
    ((VarType(V) = varDispatch) and (TVarData(V).VDispatch = nil));
end;

constructor TWiaComBackend.Create;
var
  HR: HResult;
begin
  inherited Create;
  HR := CoInitializeEx(nil, COINIT_APARTMENTTHREADED);
  FComInit := (HR = S_OK) or (HR = S_FALSE);
end;

destructor TWiaComBackend.Destroy;
begin
  FDevice := Unassigned;
  FDialog := Unassigned;
  FManager := Unassigned;
  if FComInit then CoUninitialize;
  inherited;
end;

function TWiaComBackend.Manager: OleVariant;
begin
  if IsNothing(FManager) then
    try
      FManager := CreateOleObject('WIA.DeviceManager');
    except
      on E: Exception do RaiseCom(E);
    end;
  Result := FManager;
end;

function TWiaComBackend.Dialog: OleVariant;
begin
  if IsNothing(FDialog) then
    try
      FDialog := CreateOleObject('WIA.CommonDialog');
    except
      on E: Exception do RaiseCom(E);
    end;
  Result := FDialog;
end;

function TWiaComBackend.Available(out Reason: string): Boolean;
begin
  Reason := '';
  try
    Manager;
    Dialog;
    Result := True;
  except
    on E: EWiaError do
    begin
      Result := False;
      if WiaErrorKind(E.Code) = aeNotAvailable then
        Reason := 'Windows Image Acquisition (WIA) is not available on this computer.'
      else
        Reason := 'Windows Image Acquisition (WIA) could not be started: ' + WiaErrorText(E.Code);
    end;
  end;
end;

function TWiaComBackend.Devices: TWiaDeviceArray;
var
  Infos, Info, Props, Prop, Idx: OleVariant;
  I, N: Integer;
begin
  Result := nil;
  try
    Infos := Manager.DeviceInfos;
    N := Infos.Count;
    SetLength(Result, N);
    for I := 1 to N do
    begin
      Idx := I;
      Info := Infos.Item[Idx];
      Result[I - 1].Id := Info.DeviceID;
      Result[I - 1].Kind := WiaKindFromType(Info.Type);
      Result[I - 1].Name := Result[I - 1].Id;
      Props := Info.Properties;
      Idx := 'Name';
      if Props.Exists(Idx) then
      begin
        Prop := Props.Item[Idx];
        Result[I - 1].Name := VarToStr(Prop.Value);
      end;
    end;
  except
    on E: Exception do RaiseCom(E);
  end;
end;

function TWiaComBackend.Device(const DeviceId: string): OleVariant;
var
  Infos, Info, Idx: OleVariant;
  I: Integer;
begin
  if (FDeviceId = DeviceId) and not IsNothing(FDevice) then Exit(FDevice);
  FDevice := Unassigned;
  FDeviceId := '';
  try
    Infos := Manager.DeviceInfos;
    for I := 1 to Integer(Infos.Count) do
    begin
      Idx := I;
      Info := Infos.Item[Idx];
      if VarToStr(Info.DeviceID) = DeviceId then
      begin
        FDevice := Info.Connect;
        FDeviceId := DeviceId;
        Exit(FDevice);
      end;
    end;
  except
    on E: Exception do RaiseCom(E);
  end;
  raise EWiaError.CreateCode(WIA_ERROR_OFFLINE, 'device not connected');
end;

function TWiaComBackend.ItemOf(const DeviceId, ItemId: string): OleVariant;
begin
  if ItemId = '' then Exit(Device(DeviceId));
  try
    Result := Device(DeviceId).GetItem(ItemId);
  except
    on E: Exception do RaiseCom(E);
  end;
end;

function TWiaComBackend.PropValue(const Obj: OleVariant; PropId: Integer; out Value: OleVariant): Boolean;
var
  Props, Idx: OleVariant;
begin
  Result := False;
  Value := Unassigned;
  try
    Props := Obj.Properties;
    Idx := PropId;
    if Props.Exists(Idx) then
    begin
      Value := Props.Item[Idx].Value;
      Result := True;
    end;
  except
    Result := False;
  end;
end;

function TWiaComBackend.ItemName(const Item: OleVariant): string;
var
  V: OleVariant;
begin
  if PropValue(Item, WIA_IPA_ITEM_NAME, V) then Result := VarToStr(V) else Result := '';
end;

function TWiaComBackend.ChooseDevice(Kind: TWiaDeviceKind; out Id: string): Boolean;
var
  Dev: OleVariant;
  T: Integer;
begin
  Id := '';
  case Kind of
    wdScanner: T := 1;
    wdCamera: T := 2;
    wdVideo: T := 3;
  else
    T := 0;
  end;
  try
    Dev := Dialog.ShowSelectDevice(T, True, False);
    Result := not IsNothing(Dev);
    if Result then
    begin
      Id := Dev.DeviceID;
      FDevice := Dev;
      FDeviceId := Id;
    end;
  except
    on E: Exception do
    begin
      Result := False;
      RaiseCom(E);
    end;
  end;
end;

function TWiaComBackend.ChooseScanItems(const DeviceId: string; out ItemIds: TWiaIdArray): Boolean;
var
  Items, Idx: OleVariant;
  I, N: Integer;
begin
  ItemIds := nil;
  try
    (* intent unspecified, bias "maximize quality", one item, WIA's own UI *)
    Items := Dialog.ShowSelectItems(Device(DeviceId), 0, 131072, True, True, False);
    Result := not IsNothing(Items);
    if not Result then Exit;
    N := Items.Count;
    SetLength(ItemIds, N);
    for I := 1 to N do
    begin
      Idx := I;
      ItemIds[I - 1] := Items.Item[Idx].ItemID;
    end;
    Result := N > 0;
  except
    on E: Exception do
    begin
      Result := False;
      RaiseCom(E);
    end;
  end;
end;

function TWiaComBackend.ScanItem(const DeviceId: string; Feeder: Boolean): string;
var
  Dev, Items, Item, Idx, V: OleVariant;
  I, N: Integer;
  Name, First: string;
begin
  Result := '';
  try
    Dev := Device(DeviceId);
    Items := Dev.Items;
    N := Items.Count;
    First := '';
    for I := 1 to N do
    begin
      Idx := I;
      Item := Items.Item[Idx];
      Name := LowerCase(ItemName(Item));
      (* WIA 2.0 drivers name their child items "Flatbed" and "Feeder" *)
      if Feeder and (Pos('feeder', Name) > 0) then Exit(VarToStr(Item.ItemID));
      if not Feeder and (Pos('flatbed', Name) > 0) then Exit(VarToStr(Item.ItemID));
      if (First = '') and (Pos('feeder', Name) = 0) then First := VarToStr(Item.ItemID);
    end;
    if not Feeder then Exit(First);
    (* WIA 1.0 style: one item; the device property chooses the feeder *)
    if (First <> '') and PropValue(Dev, WIA_DPS_DOCUMENT_HANDLING_CAPABILITIES, V) and
      ((Integer(V) and FEED) <> 0) then
      Result := First;
  except
    on E: EWiaError do raise;
    on E: Exception do RaiseCom(E);
  end;
end;

function TWiaComBackend.IsFeederItem(const DeviceId, ItemId: string): Boolean;
var
  V: OleVariant;
begin
  Result := False;
  try
    if Pos('feeder', LowerCase(ItemName(ItemOf(DeviceId, ItemId)))) > 0 then Exit(True);
    if PropValue(Device(DeviceId), WIA_DPS_DOCUMENT_HANDLING_SELECT, V) then
      Result := (Integer(V) and WIA_FEEDER) <> 0;
  except
    Result := False;
  end;
end;

function TWiaComBackend.SetProperty(const DeviceId, ItemId: string; PropId, Value: Integer): Boolean;
var
  Obj, Props, Prop, Idx, Vals: OleVariant;
  V, MinV, MaxV, Step, Best, Cand, I, N: Integer;
begin
  Result := False;
  try
    Obj := ItemOf(DeviceId, ItemId);
    Props := Obj.Properties;
    Idx := PropId;
    if not Props.Exists(Idx) then Exit;
    Prop := Props.Item[Idx];
    if Prop.IsReadOnly then Exit;
    V := Value;
    case Integer(Prop.SubType) of
      RangeSubType:
        begin
          MinV := Prop.SubTypeMin;
          MaxV := Prop.SubTypeMax;
          Step := Prop.SubTypeStep;
          if V < MinV then V := MinV;
          if V > MaxV then V := MaxV;
          if Step > 1 then V := MinV + ((V - MinV) div Step) * Step;
        end;
      ListSubType:
        begin
          Vals := Prop.SubTypeValues;
          N := Vals.Count;
          Best := V;
          for I := 1 to N do
          begin
            Idx := I;
            Cand := Vals.Item[Idx];
            if (I = 1) or (Abs(Cand - Value) < Abs(Best - Value)) then Best := Cand;
          end;
          if N > 0 then V := Best;
        end;
    end;
    Prop.Value := V;
    Result := True;
  except
    Result := False;
  end;
end;

function TWiaComBackend.Children(const DeviceId, ItemId: string): TWiaItemArray;
const
  ImageExts = '.jpg.jpeg.png.tif.tiff.bmp.heic.heif.dng.gif.webp.avif.';
var
  Parent, Items, Item, Idx, V: OleVariant;
  I, N, Flags: Integer;
  Ext: string;
begin
  Result := nil;
  try
    Parent := ItemOf(DeviceId, ItemId);
    Items := Parent.Items;
    N := Items.Count;
    SetLength(Result, N);
    for I := 1 to N do
    begin
      Idx := I;
      Item := Items.Item[Idx];
      Result[I - 1].Id := VarToStr(Item.ItemID);
      Result[I - 1].Name := ItemName(Item);
      Result[I - 1].Path := '';
      Flags := 0;
      if PropValue(Item, WIA_IPA_ITEM_FLAGS, V) then Flags := V;
      Result[I - 1].IsFolder := (Flags and WiaFolderItemFlag) <> 0;
      Ext := LowerCase(ExtractFileExt(Result[I - 1].Name));
      Result[I - 1].IsImage := not Result[I - 1].IsFolder and
        ((Flags and WiaVideoItemFlag) = 0) and
        (((Flags and WiaImageItemFlag) <> 0) or
         ((Ext <> '') and (Pos(Ext + '.', ImageExts) > 0)));
      Result[I - 1].Size := 0;
      if PropValue(Item, WIA_IPA_ITEM_SIZE, V) then
        try
          Result[I - 1].Size := V;
        except
          Result[I - 1].Size := 0;
        end;
    end;
  except
    on E: EWiaError do raise;
    on E: Exception do RaiseCom(E);
  end;
end;

function TWiaComBackend.Transfer(const DeviceId, ItemId, FormatId: string;
  ShowProgress: Boolean): TWiaTransfer;
var
  Item, Img, Fmts, Idx: OleVariant;
  Fmt, Ext, Path: string;
  G: TGUID;
begin
  Result.FileName := '';
  Result.DPI := 0;
  try
    Item := ItemOf(DeviceId, ItemId);
    Fmt := FormatId;
    if Fmt = '' then
    begin
      (* a camera picture in its own format (JPEG, HEIC ...) *)
      Fmts := Item.Formats;
      if Integer(Fmts.Count) > 0 then
      begin
        Idx := 1;
        Fmt := VarToStr(Fmts.Item[Idx]);
      end
      else
        Fmt := WiaFormatBMP;
    end;
    if ShowProgress then
      Img := Dialog.ShowTransfer(Item, Fmt, False)
    else
      Img := Item.Transfer(Fmt);
    if IsNothing(Img) then
      raise EWiaError.CreateCode(WIA_ERROR_USER_CANCELLED, 'cancelled');
    Ext := VarToStr(Img.FileExtension);
    if Ext = '' then Ext := 'bmp';
    CreateGUID(G);
    Path := TPath.Combine(TPath.GetTempPath, 'FMXPaint-wia-' +
      Copy(GUIDToString(G), 2, 36) + '.' + Ext);
    Img.SaveFile(Path);
    Result.FileName := Path;
    try
      Result.DPI := Round(Double(Img.HorizontalResolution));
    except
      Result.DPI := 0;
    end;
  except
    on E: EWiaError do raise;
    on E: Exception do RaiseCom(E);
  end;
end;

function CreateWiaBackend: TWiaBackend;
begin
  Result := TWiaComBackend.Create;
end;

{$ELSE}

type
  TWiaNone = class(TWiaBackend)
  public
    function Available(out Reason: string): Boolean; override;
    function Devices: TWiaDeviceArray; override;
    function ChooseDevice(Kind: TWiaDeviceKind; out Id: string): Boolean; override;
    function ChooseScanItems(const DeviceId: string; out ItemIds: TWiaIdArray): Boolean; override;
    function ScanItem(const DeviceId: string; Feeder: Boolean): string; override;
    function IsFeederItem(const DeviceId, ItemId: string): Boolean; override;
    function SetProperty(const DeviceId, ItemId: string; PropId, Value: Integer): Boolean; override;
    function Children(const DeviceId, ItemId: string): TWiaItemArray; override;
    function Transfer(const DeviceId, ItemId, FormatId: string; ShowProgress: Boolean): TWiaTransfer; override;
  end;

function TWiaNone.Available(out Reason: string): Boolean;
begin
  Reason := 'Windows Image Acquisition (WIA) needs Windows.';
  Result := False;
end;

function TWiaNone.Devices: TWiaDeviceArray;
begin
  Result := nil;
end;

function TWiaNone.ChooseDevice(Kind: TWiaDeviceKind; out Id: string): Boolean;
begin
  Id := '';
  Result := False;
end;

function TWiaNone.ChooseScanItems(const DeviceId: string; out ItemIds: TWiaIdArray): Boolean;
begin
  ItemIds := nil;
  Result := False;
end;

function TWiaNone.ScanItem(const DeviceId: string; Feeder: Boolean): string;
begin
  Result := '';
end;

function TWiaNone.IsFeederItem(const DeviceId, ItemId: string): Boolean;
begin
  Result := False;
end;

function TWiaNone.SetProperty(const DeviceId, ItemId: string; PropId, Value: Integer): Boolean;
begin
  Result := False;
end;

function TWiaNone.Children(const DeviceId, ItemId: string): TWiaItemArray;
begin
  Result := nil;
end;

function TWiaNone.Transfer(const DeviceId, ItemId, FormatId: string; ShowProgress: Boolean): TWiaTransfer;
begin
  raise EWiaError.CreateCode(HRESULT_REGDB_E_CLASSNOTREG, 'WIA needs Windows');
end;

function CreateWiaBackend: TWiaBackend;
begin
  Result := TWiaNone.Create;
end;

{$ENDIF}

end.
