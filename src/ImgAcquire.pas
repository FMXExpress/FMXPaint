unit ImgAcquire;

(*
  FMXPaint - scanner / camera import: shared types.

  Both acquisition back ends (ImgTwain, ImgWia) deliver their pictures as
  TAcquiredPage objects. This unit holds:
  - TAcquireSettings, the plain parameter record of File > Acquire (saved
    between sessions, used by "Acquire without Dialog"),
  - TAcquiredPages, the list of transferred pages,
  - EAcquireError with a kind (no device, not available, cancelled, busy,
    failed) so the UI can choose a calm message,
  - the step that turns pages into documents: one document per page, all
    pages as objects of one new document, or as objects added to an open
    document.

  Pure Object Pascal (FPC and Delphi); no platform code.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  TAcquireApi = (aaNone, aaWia, aaTwain);
  TAcquireColor = (acColor, acGray, acBW);
  TAcquirePagesAs = (apNewDocs, apObjects, apIntoCurrent);
  TAcquireXfer = (axAuto, axNative, axMemory);

  (* parameters of a scan; plain data, independent of any dialog *)
  TAcquireSettings = record
    Api: TAcquireApi;          (* aaNone = first device found *)
    DeviceId: string;          (* WIA DeviceID or TWAIN product name *)
    DeviceName: string;        (* shown to the user *)
    DPI: Integer;
    Color: TAcquireColor;
    (* scan area in inches from the top-left corner of the bed;
       AreaWidth or AreaHeight <= 0 means the whole bed *)
    AreaLeft, AreaTop, AreaWidth, AreaHeight: Double;
    UseFeeder: Boolean;        (* document feeder (ADF) instead of the flatbed *)
    PagesAs: TAcquirePagesAs;
    Xfer: TAcquireXfer;        (* TWAIN transfer mechanism *)
  end;

  TAcquireErrorKind = (aeFailed, aeNotAvailable, aeNoDevice, aeCancelled, aeBusy);

  EAcquireError = class(Exception)
  public
    Kind: TAcquireErrorKind;
    Code: Cardinal;            (* TWAIN condition code or WIA HRESULT, 0 = none *)
    constructor CreateKind(AKind: TAcquireErrorKind; const Msg: string; ACode: Cardinal = 0);
  end;

  (* how an acquisition ended *)
  TAcquireOutcome = (aoDone, aoCancelled, aoFailed);

  TAcquiredPage = class
  public
    Raster: TRaster;           (* owned *)
    DPI: Integer;              (* 0 = unknown *)
    Name: string;
    destructor Destroy; override;
  end;

  TAcquiredPages = class
  private
    FList: TObjectList;
    function GetPage(I: Integer): TAcquiredPage;
    function GetCount: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    (* takes ownership of R *)
    function Add(R: TRaster; ADPI: Integer; const AName: string): TAcquiredPage;
    procedure Clear;
    (* removes page I from the list without freeing it *)
    function Extract(I: Integer): TAcquiredPage;
    property Count: Integer read GetCount;
    property Pages[I: Integer]: TAcquiredPage read GetPage; default;
  end;

  TImgDocumentArray = array of TImgDocument;

procedure DefaultAcquireSettings(out S: TAcquireSettings);
(* name=value lines, for an ini section or a settings file *)
procedure AcquireSettingsToStrings(const S: TAcquireSettings; L: TStrings);
procedure AcquireSettingsFromStrings(var S: TAcquireSettings; L: TStrings);
(* clamps values read from a file into sane ranges *)
procedure SanitizeAcquireSettings(var S: TAcquireSettings);

(* the scan area in pixels at S.DPI; False when the whole bed is meant *)
function AcquireAreaPixels(const S: TAcquireSettings; out X, Y, W, H: Integer): Boolean;

(* One white-background document per page. Pages keep their DPI. The
   rasters move into the documents; Pages is empty afterwards. *)
function PagesToDocuments(Pages: TAcquiredPages): TImgDocumentArray;
(* One document as large as the largest page, white background, each page
   an object named after the page at the top-left corner. *)
function PagesToObjectDocument(Pages: TAcquiredPages): TImgDocument;
(* Adds every page as a new object of Doc (top-left), above the active one.
   Returns the number of objects added. *)
function AddPagesToDocument(Doc: TImgDocument; Pages: TAcquiredPages): Integer;

function AcquireApiName(A: TAcquireApi): string;

implementation

{ EAcquireError }

constructor EAcquireError.CreateKind(AKind: TAcquireErrorKind; const Msg: string; ACode: Cardinal);
begin
  inherited Create(Msg);
  Kind := AKind;
  Code := ACode;
end;

{ TAcquiredPage }

destructor TAcquiredPage.Destroy;
begin
  Raster.Free;
  inherited;
end;

{ TAcquiredPages }

constructor TAcquiredPages.Create;
begin
  inherited Create;
  FList := TObjectList.Create(True);
end;

destructor TAcquiredPages.Destroy;
begin
  FList.Free;
  inherited;
end;

function TAcquiredPages.GetPage(I: Integer): TAcquiredPage;
begin
  Result := TAcquiredPage(FList[I]);
end;

function TAcquiredPages.GetCount: Integer;
begin
  Result := FList.Count;
end;

function TAcquiredPages.Add(R: TRaster; ADPI: Integer; const AName: string): TAcquiredPage;
begin
  Result := TAcquiredPage.Create;
  Result.Raster := R;
  Result.DPI := ADPI;
  Result.Name := AName;
  FList.Add(Result);
end;

procedure TAcquiredPages.Clear;
begin
  FList.Clear;
end;

function TAcquiredPages.Extract(I: Integer): TAcquiredPage;
begin
  Result := TAcquiredPage(FList[I]);
  FList.Extract(Result);
end;

{ settings }

procedure DefaultAcquireSettings(out S: TAcquireSettings);
begin
  S.Api := aaNone;
  S.DeviceId := '';
  S.DeviceName := '';
  S.DPI := 300;
  S.Color := acColor;
  S.AreaLeft := 0;
  S.AreaTop := 0;
  S.AreaWidth := 0;
  S.AreaHeight := 0;
  S.UseFeeder := False;
  S.PagesAs := apNewDocs;
  S.Xfer := axAuto;
end;

function FloatStr(V: Double): string;
var
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Result := FormatFloat('0.###', V, FS);
end;

function StrFloat(const S: string; Def: Double): Double;
var
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Result := StrToFloatDef(Trim(S), Def, FS);
end;

procedure AcquireSettingsToStrings(const S: TAcquireSettings; L: TStrings);
begin
  L.Values['Api'] := IntToStr(Ord(S.Api));
  L.Values['DeviceId'] := S.DeviceId;
  L.Values['DeviceName'] := S.DeviceName;
  L.Values['DPI'] := IntToStr(S.DPI);
  L.Values['Color'] := IntToStr(Ord(S.Color));
  L.Values['AreaLeft'] := FloatStr(S.AreaLeft);
  L.Values['AreaTop'] := FloatStr(S.AreaTop);
  L.Values['AreaWidth'] := FloatStr(S.AreaWidth);
  L.Values['AreaHeight'] := FloatStr(S.AreaHeight);
  L.Values['UseFeeder'] := IntToStr(Ord(S.UseFeeder));
  L.Values['PagesAs'] := IntToStr(Ord(S.PagesAs));
  L.Values['Xfer'] := IntToStr(Ord(S.Xfer));
end;

function EnumVal(const V: string; Max, Def: Integer): Integer;
begin
  Result := StrToIntDef(Trim(V), Def);
  if (Result < 0) or (Result > Max) then Result := Def;
end;

procedure AcquireSettingsFromStrings(var S: TAcquireSettings; L: TStrings);
begin
  if L.IndexOfName('Api') >= 0 then
    S.Api := TAcquireApi(EnumVal(L.Values['Api'], Ord(High(TAcquireApi)), Ord(S.Api)));
  if L.IndexOfName('DeviceId') >= 0 then S.DeviceId := L.Values['DeviceId'];
  if L.IndexOfName('DeviceName') >= 0 then S.DeviceName := L.Values['DeviceName'];
  if L.IndexOfName('DPI') >= 0 then S.DPI := StrToIntDef(Trim(L.Values['DPI']), S.DPI);
  if L.IndexOfName('Color') >= 0 then
    S.Color := TAcquireColor(EnumVal(L.Values['Color'], Ord(High(TAcquireColor)), Ord(S.Color)));
  if L.IndexOfName('AreaLeft') >= 0 then S.AreaLeft := StrFloat(L.Values['AreaLeft'], S.AreaLeft);
  if L.IndexOfName('AreaTop') >= 0 then S.AreaTop := StrFloat(L.Values['AreaTop'], S.AreaTop);
  if L.IndexOfName('AreaWidth') >= 0 then S.AreaWidth := StrFloat(L.Values['AreaWidth'], S.AreaWidth);
  if L.IndexOfName('AreaHeight') >= 0 then S.AreaHeight := StrFloat(L.Values['AreaHeight'], S.AreaHeight);
  if L.IndexOfName('UseFeeder') >= 0 then S.UseFeeder := EnumVal(L.Values['UseFeeder'], 1, 0) = 1;
  if L.IndexOfName('PagesAs') >= 0 then
    S.PagesAs := TAcquirePagesAs(EnumVal(L.Values['PagesAs'], Ord(High(TAcquirePagesAs)), Ord(S.PagesAs)));
  if L.IndexOfName('Xfer') >= 0 then
    S.Xfer := TAcquireXfer(EnumVal(L.Values['Xfer'], Ord(High(TAcquireXfer)), Ord(S.Xfer)));
  SanitizeAcquireSettings(S);
end;

procedure SanitizeAcquireSettings(var S: TAcquireSettings);
begin
  S.DPI := EnsureRange(S.DPI, 25, 4800);
  if IsNan(S.AreaLeft) or (S.AreaLeft < 0) then S.AreaLeft := 0;
  if IsNan(S.AreaTop) or (S.AreaTop < 0) then S.AreaTop := 0;
  if IsNan(S.AreaWidth) or (S.AreaWidth < 0) then S.AreaWidth := 0;
  if IsNan(S.AreaHeight) or (S.AreaHeight < 0) then S.AreaHeight := 0;
  S.AreaLeft := Min(S.AreaLeft, 100);
  S.AreaTop := Min(S.AreaTop, 100);
  S.AreaWidth := Min(S.AreaWidth, 100);
  S.AreaHeight := Min(S.AreaHeight, 100);
end;

function AcquireAreaPixels(const S: TAcquireSettings; out X, Y, W, H: Integer): Boolean;
begin
  X := Round(S.AreaLeft * S.DPI);
  Y := Round(S.AreaTop * S.DPI);
  W := Round(S.AreaWidth * S.DPI);
  H := Round(S.AreaHeight * S.DPI);
  Result := (S.AreaWidth > 0) and (S.AreaHeight > 0) and (W > 0) and (H > 0);
end;

function AcquireApiName(A: TAcquireApi): string;
begin
  case A of
    aaWia: Result := 'WIA';
    aaTwain: Result := 'TWAIN';
  else
    Result := '';
  end;
end;

{ pages to documents }

function PagesToDocuments(Pages: TAcquiredPages): TImgDocumentArray;
var
  I, N: Integer;
  P: TAcquiredPage;
  D: TImgDocument;
begin
  Result := nil;
  N := 0;
  try
    while Pages.Count > 0 do
    begin
      P := Pages.Extract(0);
      try
        D := TImgDocument.Create(P.Raster.Width, P.Raster.Height, clWhitePx);
        SetLength(Result, N + 1);
        Result[N] := D;
        Inc(N);
        D[0].Raster.Clear(clWhitePx);
        D[0].Raster.Draw(P.Raster, 0, 0);
        if P.DPI > 0 then D.DPI := P.DPI;
        D.Modified := True;
      finally
        P.Free;
      end;
    end;
  except
    for I := 0 to N - 1 do Result[I].Free;
    SetLength(Result, 0);
    raise;
  end;
end;

function MakePageObject(P: TAcquiredPage; Index: Integer): TImgObject;
var
  AName: string;
begin
  AName := P.Name;
  if AName = '' then AName := 'Page ' + IntToStr(Index + 1);
  Result := TImgObject.Create(AName, P.Raster.Width, P.Raster.Height);
  Result.Raster.Assign(P.Raster);
  Result.Left := 0;
  Result.Top := 0;
end;

function PagesToObjectDocument(Pages: TAcquiredPages): TImgDocument;
var
  I, W, H, DPI: Integer;
begin
  if Pages.Count = 0 then
    raise EAcquireError.CreateKind(aeFailed, 'No pages were transferred.');
  W := 1;
  H := 1;
  DPI := 0;
  for I := 0 to Pages.Count - 1 do
  begin
    W := Max(W, Pages[I].Raster.Width);
    H := Max(H, Pages[I].Raster.Height);
    if (DPI = 0) and (Pages[I].DPI > 0) then DPI := Pages[I].DPI;
  end;
  Result := TImgDocument.Create(W, H, clWhitePx);
  try
    if DPI > 0 then Result.DPI := DPI;
    Result.BeginUpdate;
    try
      for I := 0 to Pages.Count - 1 do
        Result.AddObject(MakePageObject(Pages[I], I));
    finally
      Result.EndUpdate;
    end;
    Result.Modified := True;
  except
    Result.Free;
    raise;
  end;
  Pages.Clear;
end;

function AddPagesToDocument(Doc: TImgDocument; Pages: TAcquiredPages): Integer;
var
  I: Integer;
begin
  Result := 0;
  Doc.BeginUpdate;
  try
    for I := 0 to Pages.Count - 1 do
    begin
      Doc.AddObject(MakePageObject(Pages[I], I));
      Inc(Result);
    end;
  finally
    Doc.EndUpdate;
  end;
  if Result > 0 then Doc.Modified := True;
  Pages.Clear;
end;

end.
