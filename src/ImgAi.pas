unit ImgAi;

(*
  FMXPaint - AI image models: provider-neutral engine.

  Pieces
  - TAiModel: a model descriptor (preset). Where it runs (Provider +
    ModelRef/Version), its inputs (the image, the selection as a mask, and
    typed parameters with defaults/ranges/choices), what it returns
    (Output) and where the result goes (Placement). Presets are JSON
    (ImgAiPresets.json ships the defaults; the user's copy lives in the
    settings folder and may add or override models by id).
  - TAiProvider: runs a request. Providers register by name
    ('replicate' = ImgAiReplicate, 'onnx' = ImgOnnx). The engine never does
    networking itself; the Replicate provider talks through a TAiTransport
    (abstract HTTP request/response + cancel), which the app implements
    with System.Net.HttpClient and tests replace with a fake.
  - AiBuildRequest / AiPlaceResult: document -> request (active object,
    selection mask, sRGB 8-bit) and result -> document (new object, replace,
    object alpha, new document) for 8- and 16-bit documents.
  - The macro command 'ai.run' (model=<id> params="<name=value ...>"), so
    a recorded macro or a batch job runs a model on many files.

  Background removal is non-destructive: AiApplyMatte puts the matte into
  the object's layer mask (ImgLayers); the pixels stay as they were and
  the mask can be painted on.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgJson, ImgMacro, ImgIcc, ImgHiBit,
  ImgPng, ImgWebP, ImgFile, ImgBatch, ImgLayers;

type
  EAiError = class(Exception);
  EAiCancelled = class(EAiError);

  TAiParamKind = (akString, akText, akNumber, akInteger, akBool, akEnum,
    akImage, akImageList);

  (* what an image input receives *)
  TAiImageSource = (isNone, isImage, isComposite, isSelection, isSelectionInverted);

  TAiParam = record
    Name: string;          (* the provider's input name, as is *)
    Caption: string;
    Description: string;
    Kind: TAiParamKind;
    ValueType: TAiParamKind;   (* akEnum: akString, akInteger or akNumber *)
    Default: string;       (* text form; '' = no default (optional value left out) *)
    HasMin, HasMax: Boolean;
    MinValue, MaxValue: Double;
    Choices: string;       (* akEnum: '|' separated *)
    Required: Boolean;
    Hidden: Boolean;       (* fixed value, not shown in forms *)
    Source: TAiImageSource;
  end;
  TAiParamArray = array of TAiParam;

  TAiOutputKind = (aoImage, aoCutout, aoMatte, aoResized, aoMap, aoImages);
  TAiPlacement = (apNewObject, apReplace, apObjectMask, apNewDocument);
  TAiPriceKind = (pkUnknown, pkPerImage, pkPerMegapixel, pkTiers, pkPerRun);

  TAiPriceTier = record
    MaxPixels: Double;     (* tier applies up to this output pixel count; 0 = no limit *)
    Price: Double;
  end;
  TAiPriceTierArray = array of TAiPriceTier;
  TAiDouble3 = array[0..2] of Double;

  { TAiModel }

  TAiModel = class
  public
    Id: string;
    Name: string;
    Category: string;
    Description: string;
    Provider: string;      (* 'replicate' / 'onnx' *)
    ModelRef: string;      (* replicate: owner/name; onnx: file name in the models folder *)
    Version: string;       (* replicate version id; '' = the model's own endpoint *)
    Official: Boolean;     (* replicate official model (no version needed) *)
    Params: TAiParamArray;
    Output: TAiOutputKind;
    Placement: TAiPlacement;
    OutputKey: string;     (* output is an object: take this key *)
    OutputIndex: Integer;  (* output is a list: take this item (aoImages: all) *)
    MaxSide: Integer;      (* larger inputs are scaled down first; 0 = no limit *)
    ScaleParam: string;    (* input holding the output scale factor *)
    FixedScale: Double;    (* output scale when there is no ScaleParam (1) *)
    PriceKind: TAiPriceKind;
    Price: Double;
    PriceMin: Double;
    Tiers: TAiPriceTierArray;
    Notice: string;        (* extra warning shown before running *)
    (* onnx *)
    OnnxSize: Integer;     (* network input size (square) *)
    OnnxMean, OnnxStd: TAiDouble3;
    OnnxPost: string;      (* 'minmax' | 'clip-minmax' | 'sigmoid-minmax' *)
    DownloadUrl: string;   (* where the user may fetch the model file (onnx) *)
    DownloadMB: Integer;
    DownloadMd5: string;
    BuiltIn: Boolean;      (* came from the shipped defaults *)
    constructor Create;
    function Clone: TAiModel;
    procedure Assign(Src: TAiModel);
    function ParamIndex(const AName: string): Integer;    (* case-insensitive; -1 *)
    function FirstImageParam: Integer;
    function HasSelectionInput: Boolean;
    procedure AddParam(const P: TAiParam);
    procedure LoadFromJson(N: TJsonNode);    (* raises EAiError on missing id/provider *)
    function SaveToJson: TJsonNode;
    (* 'owner/name' part of ModelRef split *)
    function RefOwner: string;
    function RefName: string;
  end;

  { TAiModelList }

  TAiModelList = class
  private
    FList: TObjectList;
    function GetItem(I: Integer): TAiModel;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    function Count: Integer;
    function IndexOf(const Id: string): Integer;
    function Find(const Id: string): TAiModel;
    (* takes ownership; replaces a model with the same id *)
    function Add(M: TAiModel): TAiModel;
    procedure Delete(Index: Integer);
    (* parses a presets document; Merge = keep existing models (same ids are
       replaced). Raises EAiError / EJsonError on bad input. *)
    procedure LoadFromText(const S: string; Merge: Boolean = False; BuiltIn: Boolean = False);
    function SaveToText(UserOnly: Boolean = False): string;
    procedure LoadFromFile(const FileName: string; Merge: Boolean = False);
    procedure SaveToFile(const FileName: string; UserOnly: Boolean = False);
    property Items[I: Integer]: TAiModel read GetItem; default;
  end;

  { TAiJob - progress, cancel and log of one run (shared with a worker thread) }

  TAiJob = class;
  TAiStatusEvent = procedure(Job: TAiJob; const Text: string; Percent: Integer) of object;

  TAiJob = class
  public
    Cancelled: Boolean;    (* set from any thread; providers check it *)
    OnStatus: TAiStatusEvent;
    Log: TStringList;      (* never holds tokens *)
    PredictionId: string;
    Seconds: Double;       (* provider-reported run time, 0 = unknown *)
    constructor Create;
    destructor Destroy; override;
    procedure Status(const Text: string; Percent: Integer = -1);
    procedure AddLog(const S: string);
    procedure CheckCancel;    (* raises EAiCancelled *)
  end;

  { TAiRequest }

  TAiRequest = class
  public
    Model: TAiModel;           (* not owned *)
    Values: TStringList;       (* Name=Value per parameter (model's names) *)
    Image: TRaster;            (* sRGB, 8 bit, what the model sees *)
    Composite: TRaster;        (* the document composite when a param wants it, else nil *)
    Mask: TRaster;             (* selection: white = selected, opaque; nil = none *)
    Sel: TMask;                (* selection in object coordinates at full size; nil = none *)
    ObjIndex: Integer;         (* active object *)
    ObjW, ObjH: Integer;       (* object size before MaxSide scaling *)
    constructor Create;
    destructor Destroy; override;
    function Value(const AName: string): string;     (* default filled in *)
  end;

  { TAiResult }

  TAiResult = class
  public
    Images: TObjectList;       (* TRaster, owned *)
    Matte: TMask;              (* optional: a provider that makes a matte itself *)
    Info: string;
    constructor Create;
    destructor Destroy; override;
    function Image(I: Integer): TRaster;
    function ImageCount: Integer;
    procedure AddImage(R: TRaster);      (* takes ownership *)
  end;

  { TAiProvider }

  TAiProvider = class
  public
    function Name: string; virtual; abstract;
    function Caption: string; virtual;
    (* False with a reason when it cannot run now (no token, no DLL ...) *)
    function Available(out Why: string): Boolean; virtual;
    (* runs the model; raises EAiError (or EAiCancelled) *)
    function Run(Req: TAiRequest; Job: TAiJob): TAiResult; virtual; abstract;
    (* sends images to a third party (first-use notice) *)
    function IsRemote: Boolean; virtual;
  end;

  (* the app installs one that runs Provider.Run off the UI thread and
     waits; nil = call directly *)
  TAiSyncRunner = function(Provider: TAiProvider; Req: TAiRequest; Job: TAiJob): TAiResult;
  (* decodes image formats the engine does not know (JPEG ...); nil result = unknown *)
  TAiImageDecoder = function(const Data: TBytes): TRaster;

(* ---------- registry ---------- *)

procedure AiRegisterProvider(P: TAiProvider);    (* owned; same name replaces *)
function AiFindProvider(const Name: string): TAiProvider;
function AiProviderCount: Integer;
function AiProviderAt(I: Integer): TAiProvider;
(* the models the app shows and ai.run uses *)
function AiModels: TAiModelList;
(* shipped defaults (ImgAiPresets.inc) *)
function AiDefaultPresetsText: string;
(* AiModels := defaults, then the user's file merged over them (if it exists) *)
procedure AiLoadModels(const UserFile: string);

(* ---------- names ---------- *)

function AiOutputName(K: TAiOutputKind): string;
function AiOutputFromName(const S: string; Def: TAiOutputKind): TAiOutputKind;
function AiPlacementName(P: TAiPlacement): string;
function AiPlacementFromName(const S: string; Def: TAiPlacement): TAiPlacement;
function AiPlacementCaption(P: TAiPlacement): string;
function AiOutputCaption(K: TAiOutputKind): string;
function AiParamKindName(K: TAiParamKind): string;
function AiParamKindFromName(const S: string): TAiParamKind;
function AiSourceName(S: TAiImageSource): string;
function AiSourceFromName(const S: string): TAiImageSource;

(* ---------- OpenAPI (Replicate model schema) ---------- *)

(* Fills M.Params from an OpenAPI document (latest_version.openapi_schema
   or a version's openapi_schema), following $ref / allOf, ordered by
   x-order. Also guesses Output / Placement / ScaleParam from the output
   schema and the model name. Returns False when there is no Input schema. *)
function AiParamsFromOpenApi(M: TAiModel; Schema: TJsonNode): Boolean;
(* A model from GET /v1/models/{owner}/{name} (or a version object with
   openapi_schema); Ref = 'owner/name', Version = '' (latest) or an id. *)
function AiModelFromReplicate(const Ref, Version: string; ModelJson: TJsonNode): TAiModel;

(* ---------- values ---------- *)

(* the value a parameter gets (default when unset); '' = left out *)
function AiParamValue(const P: TAiParam; Values: TStrings): string;
(* checks the values against the model; '' = fine, else the first problem *)
function AiValidateValues(M: TAiModel; Values: TStrings): string;
(* encodes / decodes the ai.run 'params' string (only non-default, non-image values) *)
function AiEncodeValues(M: TAiModel; Values: TStrings): string;
procedure AiDecodeValues(M: TAiModel; const S: string; Values: TStrings);

(* ---------- estimates ---------- *)

(* output size and price (USD) for an input of InW x InH; Cost < 0 = unknown *)
procedure AiEstimate(M: TAiModel; Values: TStrings; InW, InH: Integer;
  out OutW, OutH: Integer; out Cost: Double);
function AiEstimateText(M: TAiModel; Values: TStrings; InW, InH: Integer): string;

(* ---------- document <-> request ---------- *)

(* raises EAiError when the document cannot be used (adjustment object ...) *)
function AiBuildRequest(Doc: TImgDocument; M: TAiModel; Values: TStrings): TAiRequest;
(* places Res into Doc. NewDoc receives a new document for apNewDocument
   when AllowNewDoc is True; otherwise apNewDocument replaces Doc's content
   (batch / playback). Caller pushes undo and calls Doc.Changed. *)
procedure AiPlaceResult(Doc: TImgDocument; Req: TAiRequest; Res: TAiResult;
  Placement: TAiPlacement; AllowNewDoc: Boolean; out NewDoc: TImgDocument);
(* Background removal: the single place where a matte meets the document.
   Gives Doc[ObjIndex] a layer mask holding Matte (object coordinates,
   object size); an existing mask is multiplied by the matte instead, so
   earlier mask edits survive. The pixels (8- and 16-bit) are not touched.
   Sel (optional) limits the change to the selection. Returns the object. *)
function AiApplyMatte(Doc: TImgDocument; ObjIndex: Integer; Matte: TMask;
  Sel: TMask = nil): TImgObject;
(* a matte from a cut-out (its alpha) or a grey matte image (its luminance) *)
function AiMatteFromImage(R: TRaster; FromAlpha: Boolean): TMask;

(* ---------- running ---------- *)

(* runs Req on its provider (through AiSyncRunner when installed) *)
function AiRun(Req: TAiRequest; Job: TAiJob): TAiResult;
(* a result computed before the command ran (interactive runs): the next
   ai.run with the same key uses it instead of running the model again *)
function AiResultKey(Doc: TImgDocument; const ModelId, Params: string): string;
procedure AiSetPendingResult(const Key: string; Res: TAiResult);
function AiTakePendingResult(const Key: string): TAiResult;
procedure AiClearPendingResult;

(* ---------- images ---------- *)

function AiEncodePng(R: TRaster): TBytes;
(* PNG, WebP, BMP, TGA..., then AiImageDecoder; raises EAiError *)
function AiDecodeImage(const Data: TBytes): TRaster;
function AiImageMime(const Data: TBytes): string;
function AiDataUrl(const Data: TBytes; const Mime: string): string;
(* decodes a data: URL; False when S is not one *)
function AiParseDataUrl(const S: string; out Data: TBytes): Boolean;
(* high-quality resample (area down, bicubic up) *)
procedure AiResample(R: TRaster; NewW, NewH: Integer);

const
  AiRunCommandId = 'ai.run';
  AiPresetsFormat = 'fmxpaint-ai-models';

var
  AiSyncRunner: TAiSyncRunner = nil;
  AiImageDecoder: TAiImageDecoder = nil;
  (* set by the app while a batch / macro playback should stop *)
  AiMacroCancel: Boolean = False;
  (* app: shows status of ai.run steps during playback *)
  AiMacroStatus: TAiStatusEvent = nil;

implementation

{$I ImgAiPresets.inc}

var
  GFS: TFormatSettings;
  GProviders: TObjectList = nil;
  GModels: TAiModelList = nil;
  GPendingKey: string = '';
  GPending: TAiResult = nil;

const
  OutputNames: array[TAiOutputKind] of string = ('image', 'cutout', 'matte',
    'resized', 'map', 'images');
  OutputCaptions: array[TAiOutputKind] of string = ('Image', 'Cut-out (RGBA)',
    'Matte (grey)', 'Image of a new size', 'Single-channel map', 'Several images');
  PlacementNames: array[TAiPlacement] of string = ('new-object', 'replace', 'mask',
    'new-document');
  PlacementCaptions: array[TAiPlacement] of string = ('New object above',
    'Replace object pixels', 'Layer mask (non-destructive)', 'New image');
  KindNames: array[TAiParamKind] of string = ('string', 'text', 'number', 'integer',
    'boolean', 'enum', 'image', 'images');
  SourceNames: array[TAiImageSource] of string = ('none', 'image', 'composite',
    'selection', 'selection-inverted');

function FloatStr(V: Double): string;
begin
  Result := JsonNumStr(V);
end;

function TryFloat(const S: string; out V: Double): Boolean;
begin
  Result := TryStrToFloat(Trim(S), V, GFS);
end;

{ names }

function AiOutputName(K: TAiOutputKind): string;
begin
  Result := OutputNames[K];
end;

function AiOutputCaption(K: TAiOutputKind): string;
begin
  Result := OutputCaptions[K];
end;

function AiOutputFromName(const S: string; Def: TAiOutputKind): TAiOutputKind;
var
  K: TAiOutputKind;
begin
  for K := Low(TAiOutputKind) to High(TAiOutputKind) do
    if SameText(S, OutputNames[K]) then Exit(K);
  Result := Def;
end;

function AiPlacementName(P: TAiPlacement): string;
begin
  Result := PlacementNames[P];
end;

function AiPlacementCaption(P: TAiPlacement): string;
begin
  Result := PlacementCaptions[P];
end;

function AiPlacementFromName(const S: string; Def: TAiPlacement): TAiPlacement;
var
  P: TAiPlacement;
begin
  for P := Low(TAiPlacement) to High(TAiPlacement) do
    if SameText(S, PlacementNames[P]) then Exit(P);
  Result := Def;
end;

function AiParamKindName(K: TAiParamKind): string;
begin
  Result := KindNames[K];
end;

function AiParamKindFromName(const S: string): TAiParamKind;
var
  K: TAiParamKind;
begin
  for K := Low(TAiParamKind) to High(TAiParamKind) do
    if SameText(S, KindNames[K]) then Exit(K);
  if SameText(S, 'bool') then Exit(akBool);
  if SameText(S, 'int') then Exit(akInteger);
  if SameText(S, 'float') then Exit(akNumber);
  if SameText(S, 'prompt') then Exit(akText);
  Result := akString;
end;

function AiSourceName(S: TAiImageSource): string;
begin
  Result := SourceNames[S];
end;

function AiSourceFromName(const S: string): TAiImageSource;
var
  K: TAiImageSource;
begin
  for K := Low(TAiImageSource) to High(TAiImageSource) do
    if SameText(S, SourceNames[K]) then Exit(K);
  if SameText(S, 'mask') then Exit(isSelection);
  Result := isNone;
end;

{ TAiModel }

constructor TAiModel.Create;
begin
  inherited Create;
  Provider := 'replicate';
  Output := aoImage;
  Placement := apNewObject;
  FixedScale := 1;
  OnnxSize := 320;
  OnnxMean[0] := 0.485; OnnxMean[1] := 0.456; OnnxMean[2] := 0.406;
  OnnxStd[0] := 0.229; OnnxStd[1] := 0.224; OnnxStd[2] := 0.225;
  OnnxPost := 'minmax';
end;

procedure TAiModel.Assign(Src: TAiModel);
var
  I: Integer;
begin
  Id := Src.Id;
  Name := Src.Name;
  Category := Src.Category;
  Description := Src.Description;
  Provider := Src.Provider;
  ModelRef := Src.ModelRef;
  Version := Src.Version;
  Official := Src.Official;
  SetLength(Params, Length(Src.Params));
  for I := 0 to High(Params) do Params[I] := Src.Params[I];
  Output := Src.Output;
  Placement := Src.Placement;
  OutputKey := Src.OutputKey;
  OutputIndex := Src.OutputIndex;
  MaxSide := Src.MaxSide;
  ScaleParam := Src.ScaleParam;
  FixedScale := Src.FixedScale;
  PriceKind := Src.PriceKind;
  Price := Src.Price;
  PriceMin := Src.PriceMin;
  SetLength(Tiers, Length(Src.Tiers));
  for I := 0 to High(Tiers) do Tiers[I] := Src.Tiers[I];
  Notice := Src.Notice;
  OnnxSize := Src.OnnxSize;
  OnnxMean := Src.OnnxMean;
  OnnxStd := Src.OnnxStd;
  OnnxPost := Src.OnnxPost;
  DownloadUrl := Src.DownloadUrl;
  DownloadMB := Src.DownloadMB;
  DownloadMd5 := Src.DownloadMd5;
  BuiltIn := Src.BuiltIn;
end;

function TAiModel.Clone: TAiModel;
begin
  Result := TAiModel.Create;
  Result.Assign(Self);
end;

function TAiModel.ParamIndex(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Params) do
    if SameText(Params[I].Name, AName) then Exit(I);
  Result := -1;
end;

function TAiModel.FirstImageParam: Integer;
var
  I: Integer;
begin
  for I := 0 to High(Params) do
    if (Params[I].Kind in [akImage, akImageList]) and (Params[I].Source in [isImage, isComposite]) then
      Exit(I);
  Result := -1;
end;

function TAiModel.HasSelectionInput: Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Params) do
    if (Params[I].Kind = akImage) and (Params[I].Source in [isSelection, isSelectionInverted]) then
      Exit(True);
  Result := False;
end;

procedure TAiModel.AddParam(const P: TAiParam);
var
  N: Integer;
begin
  N := Length(Params);
  SetLength(Params, N + 1);
  Params[N] := P;
end;

function TAiModel.RefOwner: string;
var
  P: Integer;
begin
  P := Pos('/', ModelRef);
  if P > 0 then Result := Copy(ModelRef, 1, P - 1) else Result := '';
end;

function TAiModel.RefName: string;
var
  P: Integer;
begin
  P := Pos('/', ModelRef);
  if P > 0 then Result := Copy(ModelRef, P + 1, MaxInt) else Result := ModelRef;
end;

function EmptyParam: TAiParam;
begin
  Result.Name := '';
  Result.Caption := '';
  Result.Description := '';
  Result.Kind := akString;
  Result.ValueType := akString;
  Result.Default := '';
  Result.HasMin := False;
  Result.HasMax := False;
  Result.MinValue := 0;
  Result.MaxValue := 0;
  Result.Choices := '';
  Result.Required := False;
  Result.Hidden := False;
  Result.Source := isNone;
end;

function CaptionFromName(const S: string): string;
var
  I: Integer;
  Up: Boolean;
begin
  Result := S;
  Up := True;
  for I := 1 to Length(Result) do
  begin
    if (Result[I] = '_') or (Result[I] = '-') then
    begin
      Result[I] := ' ';
      Up := False;
      Continue;
    end;
    if Up then Result[I] := UpCase(Result[I]);
    Up := False;
  end;
end;

procedure ReadDouble3(N: TJsonNode; var V: TAiDouble3);
var
  I: Integer;
begin
  if (N = nil) or (N.Kind <> jkArray) then Exit;
  for I := 0 to Min(2, N.Count - 1) do V[I] := N[I].AsNumber(V[I]);
end;

procedure TAiModel.LoadFromJson(N: TJsonNode);
var
  Inp, It, Ch, Pr, Tr, Ox: TJsonNode;
  I, K: Integer;
  P: TAiParam;
  S: string;
begin
  if (N = nil) or (N.Kind <> jkObject) then raise EAiError.Create('AI preset: not an object');
  Id := N.GetStr('id');
  if Id = '' then raise EAiError.Create('AI preset: missing "id"');
  Name := N.GetStr('name', Id);
  Category := N.GetStr('category');
  Description := N.GetStr('description');
  Provider := LowerCase(N.GetStr('provider', 'replicate'));
  ModelRef := N.GetStr('model');
  Version := N.GetStr('version');
  Official := N.GetBool('official', False);
  Output := AiOutputFromName(N.GetStr('output'), aoImage);
  Placement := AiPlacementFromName(N.GetStr('placement'), apNewObject);
  OutputKey := N.GetStr('output_key');
  OutputIndex := N.GetInt('output_index', 0);
  MaxSide := N.GetInt('max_side', 0);
  ScaleParam := N.GetStr('scale_param');
  FixedScale := N.GetNum('scale', 1);
  Notice := N.GetStr('notice');
  PriceKind := pkUnknown;
  Price := 0;
  PriceMin := 0;
  SetLength(Tiers, 0);
  Pr := N.Find('price');
  if (Pr <> nil) and (Pr.Kind = jkObject) then
  begin
    S := LowerCase(Pr.GetStr('per'));
    if S = 'image' then PriceKind := pkPerImage
    else if S = 'megapixel' then PriceKind := pkPerMegapixel
    else if S = 'tiers' then PriceKind := pkTiers
    else if S = 'run' then PriceKind := pkPerRun;
    Price := Pr.GetNum('usd', 0);
    PriceMin := Pr.GetNum('min', 0);
    Tr := Pr.Find('tiers');
    if (Tr <> nil) and (Tr.Kind = jkArray) then
      for I := 0 to Tr.Count - 1 do
        if (Tr[I].Kind = jkArray) and (Tr[I].Count >= 2) then
        begin
          K := Length(Tiers);
          SetLength(Tiers, K + 1);
          Tiers[K].MaxPixels := Tr[I][0].AsNumber(0) * 1000000;
          Tiers[K].Price := Tr[I][1].AsNumber(0);
        end;
  end;
  Ox := N.Find('onnx');
  if (Ox <> nil) and (Ox.Kind = jkObject) then
  begin
    OnnxSize := Ox.GetInt('size', 320);
    ReadDouble3(Ox.Find('mean'), OnnxMean);
    ReadDouble3(Ox.Find('std'), OnnxStd);
    OnnxPost := LowerCase(Ox.GetStr('post', 'minmax'));
  end;
  DownloadUrl := '';
  DownloadMB := 0;
  DownloadMd5 := '';
  Ox := N.Find('download');
  if (Ox <> nil) and (Ox.Kind = jkObject) then
  begin
    DownloadUrl := Ox.GetStr('url');
    DownloadMB := Ox.GetInt('mb', 0);
    DownloadMd5 := LowerCase(Ox.GetStr('md5'));
  end;
  SetLength(Params, 0);
  Inp := N.Find('inputs');
  if (Inp <> nil) and (Inp.Kind = jkArray) then
    for I := 0 to Inp.Count - 1 do
    begin
      It := Inp[I];
      if It.Kind <> jkObject then Continue;
      P := EmptyParam;
      P.Name := It.GetStr('name');
      if P.Name = '' then Continue;
      P.Kind := AiParamKindFromName(It.GetStr('kind', 'string'));
      P.ValueType := AiParamKindFromName(It.GetStr('type', 'string'));
      P.Caption := It.GetStr('caption', CaptionFromName(P.Name));
      P.Description := It.GetStr('description');
      P.Default := It.GetStr('default');
      if It.Has('min') then
      begin
        P.HasMin := True;
        P.MinValue := It.GetNum('min');
      end;
      if It.Has('max') then
      begin
        P.HasMax := True;
        P.MaxValue := It.GetNum('max');
      end;
      Ch := It.Find('choices');
      if (Ch <> nil) and (Ch.Kind = jkArray) then
      begin
        S := '';
        for K := 0 to Ch.Count - 1 do
        begin
          if K > 0 then S := S + '|';
          S := S + Ch[K].AsText;
        end;
        P.Choices := S;
        if P.Kind = akString then P.Kind := akEnum;
      end;
      P.Required := It.GetBool('required', False);
      P.Hidden := It.GetBool('hidden', False);
      if P.Kind in [akImage, akImageList] then
        P.Source := AiSourceFromName(It.GetStr('source', 'image'))
      else
        P.Source := isNone;
      AddParam(P);
    end;
end;

function TAiModel.SaveToJson: TJsonNode;
var
  N, Inp, It, Ch, Pr, Tr, T, Ox, A: TJsonNode;
  I, K: Integer;
  L: TStringList;
  P: TAiParam;
begin
  N := TJsonNode.NewObject;
  N.AddStr('id', Id);
  N.AddStr('name', Name);
  if Category <> '' then N.AddStr('category', Category);
  if Description <> '' then N.AddStr('description', Description);
  N.AddStr('provider', Provider);
  N.AddStr('model', ModelRef);
  if Version <> '' then N.AddStr('version', Version);
  if Official then N.AddBool('official', True);
  N.AddStr('output', AiOutputName(Output));
  N.AddStr('placement', AiPlacementName(Placement));
  if OutputKey <> '' then N.AddStr('output_key', OutputKey);
  if OutputIndex <> 0 then N.AddInt('output_index', OutputIndex);
  if MaxSide > 0 then N.AddInt('max_side', MaxSide);
  if ScaleParam <> '' then N.AddStr('scale_param', ScaleParam);
  if FixedScale <> 1 then N.AddNum('scale', FixedScale);
  if Notice <> '' then N.AddStr('notice', Notice);
  if PriceKind <> pkUnknown then
  begin
    Pr := N.AddObject('price');
    case PriceKind of
      pkPerImage: Pr.AddStr('per', 'image');
      pkPerMegapixel: Pr.AddStr('per', 'megapixel');
      pkTiers: Pr.AddStr('per', 'tiers');
      pkPerRun: Pr.AddStr('per', 'run');
    end;
    if PriceKind <> pkTiers then Pr.AddNum('usd', Price);
    if PriceMin > 0 then Pr.AddNum('min', PriceMin);
    if Length(Tiers) > 0 then
    begin
      Tr := Pr.AddArray('tiers');
      for I := 0 to High(Tiers) do
      begin
        T := Tr.Add(TJsonNode.NewArray);
        T.Add(TJsonNode.NewNumber(Tiers[I].MaxPixels / 1000000));
        T.Add(TJsonNode.NewNumber(Tiers[I].Price));
      end;
    end;
  end;
  if Provider = 'onnx' then
  begin
    Ox := N.AddObject('onnx');
    Ox.AddInt('size', OnnxSize);
    A := Ox.AddArray('mean');
    for I := 0 to 2 do A.Add(TJsonNode.NewNumber(RoundTo(OnnxMean[I], -6)));
    A := Ox.AddArray('std');
    for I := 0 to 2 do A.Add(TJsonNode.NewNumber(RoundTo(OnnxStd[I], -6)));
    Ox.AddStr('post', OnnxPost);
  end;
  if DownloadUrl <> '' then
  begin
    Ox := N.AddObject('download');
    Ox.AddStr('url', DownloadUrl);
    if DownloadMB > 0 then Ox.AddInt('mb', DownloadMB);
    if DownloadMd5 <> '' then Ox.AddStr('md5', DownloadMd5);
  end;
  Inp := N.AddArray('inputs');
  for I := 0 to High(Params) do
  begin
    P := Params[I];
    It := Inp.Add(TJsonNode.NewObject);
    It.AddStr('name', P.Name);
    It.AddStr('kind', AiParamKindName(P.Kind));
    if (P.Kind = akEnum) and (P.ValueType <> akString) then
      It.AddStr('type', AiParamKindName(P.ValueType));
    if P.Caption <> CaptionFromName(P.Name) then It.AddStr('caption', P.Caption);
    if P.Description <> '' then It.AddStr('description', P.Description);
    if P.Default <> '' then It.AddStr('default', P.Default);
    if P.HasMin then It.AddNum('min', P.MinValue);
    if P.HasMax then It.AddNum('max', P.MaxValue);
    if P.Choices <> '' then
    begin
      Ch := It.AddArray('choices');
      L := TStringList.Create;
      try
        L.Delimiter := '|';
        L.StrictDelimiter := True;
        L.DelimitedText := P.Choices;
        for K := 0 to L.Count - 1 do Ch.Add(TJsonNode.NewString(L[K]));
      finally
        L.Free;
      end;
    end;
    if P.Required then It.AddBool('required', True);
    if P.Hidden then It.AddBool('hidden', True);
    if P.Kind in [akImage, akImageList] then It.AddStr('source', AiSourceName(P.Source));
  end;
  Result := N;
end;

{ TAiModelList }

constructor TAiModelList.Create;
begin
  inherited Create;
  FList := TObjectList.Create(True);
end;

destructor TAiModelList.Destroy;
begin
  FList.Free;
  inherited;
end;

procedure TAiModelList.Clear;
begin
  FList.Clear;
end;

function TAiModelList.Count: Integer;
begin
  Result := FList.Count;
end;

function TAiModelList.GetItem(I: Integer): TAiModel;
begin
  Result := TAiModel(FList[I]);
end;

function TAiModelList.IndexOf(const Id: string): Integer;
var
  I: Integer;
begin
  for I := 0 to FList.Count - 1 do
    if SameText(GetItem(I).Id, Id) then Exit(I);
  Result := -1;
end;

function TAiModelList.Find(const Id: string): TAiModel;
var
  I: Integer;
begin
  I := IndexOf(Id);
  if I < 0 then Result := nil else Result := GetItem(I);
end;

function TAiModelList.Add(M: TAiModel): TAiModel;
var
  I: Integer;
begin
  Result := M;
  I := IndexOf(M.Id);
  if I >= 0 then FList[I] := M else FList.Add(M);
end;

procedure TAiModelList.Delete(Index: Integer);
begin
  FList.Delete(Index);
end;

procedure TAiModelList.LoadFromText(const S: string; Merge, BuiltIn: Boolean);
var
  Root, Arr: TJsonNode;
  I: Integer;
  M: TAiModel;
begin
  Root := JsonParse(S);
  try
    if Root.Kind = jkArray then
      Arr := Root
    else
      Arr := Root.Find('models');
    if (Arr = nil) or (Arr.Kind <> jkArray) then
      raise EAiError.Create('AI presets: no "models" list');
    if not Merge then Clear;
    for I := 0 to Arr.Count - 1 do
    begin
      M := TAiModel.Create;
      try
        M.LoadFromJson(Arr[I]);
        M.BuiltIn := BuiltIn;
      except
        M.Free;
        raise;
      end;
      Add(M);
    end;
  finally
    Root.Free;
  end;
end;

function TAiModelList.SaveToText(UserOnly: Boolean): string;
var
  Root, Arr: TJsonNode;
  I: Integer;
begin
  Root := TJsonNode.NewObject;
  try
    Root.AddStr('format', AiPresetsFormat);
    Root.AddInt('version', 1);
    Arr := Root.AddArray('models');
    for I := 0 to Count - 1 do
      if not (UserOnly and Items[I].BuiltIn) then
        Arr.Add(Items[I].SaveToJson);
    Result := Root.ToJson(True);
  finally
    Root.Free;
  end;
end;

function ReadTextFile(const FileName: string): string;
var
  F: TFileStream;
  B: TBytes;
begin
  F := TFileStream.Create(FileName, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(B, F.Size);
    if Length(B) > 0 then F.ReadBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
  Result := Utf8String(B);
end;

procedure WriteTextFile(const FileName, S: string);
var
  F: TFileStream;
  B: TBytes;
begin
  B := Utf8Bytes(S);
  F := TFileStream.Create(FileName, fmCreate);
  try
    if Length(B) > 0 then F.WriteBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
end;

procedure TAiModelList.LoadFromFile(const FileName: string; Merge: Boolean);
begin
  LoadFromText(ReadTextFile(FileName), Merge);
end;

procedure TAiModelList.SaveToFile(const FileName: string; UserOnly: Boolean);
begin
  WriteTextFile(FileName, SaveToText(UserOnly));
end;

{ TAiJob }

constructor TAiJob.Create;
begin
  inherited Create;
  Log := TStringList.Create;
end;

destructor TAiJob.Destroy;
begin
  Log.Free;
  inherited;
end;

procedure TAiJob.Status(const Text: string; Percent: Integer);
begin
  if Assigned(OnStatus) then OnStatus(Self, Text, Percent);
end;

procedure TAiJob.AddLog(const S: string);
begin
  Log.Add(S);
end;

procedure TAiJob.CheckCancel;
begin
  if Cancelled then raise EAiCancelled.Create('Cancelled');
end;

{ TAiRequest }

constructor TAiRequest.Create;
begin
  inherited Create;
  Values := TStringList.Create;
end;

destructor TAiRequest.Destroy;
begin
  Values.Free;
  Image.Free;
  Composite.Free;
  Mask.Free;
  Sel.Free;
  inherited;
end;

function TAiRequest.Value(const AName: string): string;
var
  I: Integer;
begin
  I := Model.ParamIndex(AName);
  if I < 0 then Result := Values.Values[AName]
  else Result := AiParamValue(Model.Params[I], Values);
end;

{ TAiResult }

constructor TAiResult.Create;
begin
  inherited Create;
  Images := TObjectList.Create(True);
end;

destructor TAiResult.Destroy;
begin
  Images.Free;
  Matte.Free;
  inherited;
end;

function TAiResult.Image(I: Integer): TRaster;
begin
  Result := TRaster(Images[I]);
end;

function TAiResult.ImageCount: Integer;
begin
  Result := Images.Count;
end;

procedure TAiResult.AddImage(R: TRaster);
begin
  Images.Add(R);
end;

{ TAiProvider }

function TAiProvider.Caption: string;
begin
  Result := Name;
end;

function TAiProvider.Available(out Why: string): Boolean;
begin
  Why := '';
  Result := True;
end;

function TAiProvider.IsRemote: Boolean;
begin
  Result := False;
end;

{ registry }

procedure AiRegisterProvider(P: TAiProvider);
var
  I: Integer;
begin
  if GProviders = nil then GProviders := TObjectList.Create(True);
  for I := 0 to GProviders.Count - 1 do
    if SameText(TAiProvider(GProviders[I]).Name, P.Name) then
    begin
      GProviders[I] := P;
      Exit;
    end;
  GProviders.Add(P);
end;

function AiFindProvider(const Name: string): TAiProvider;
var
  I: Integer;
begin
  Result := nil;
  if GProviders = nil then Exit;
  for I := 0 to GProviders.Count - 1 do
    if SameText(TAiProvider(GProviders[I]).Name, Name) then
      Exit(TAiProvider(GProviders[I]));
end;

function AiProviderCount: Integer;
begin
  if GProviders = nil then Result := 0 else Result := GProviders.Count;
end;

function AiProviderAt(I: Integer): TAiProvider;
begin
  Result := TAiProvider(GProviders[I]);
end;

function AiModels: TAiModelList;
begin
  if GModels = nil then
  begin
    GModels := TAiModelList.Create;
    GModels.LoadFromText(AiDefaultPresetsText, False, True);
  end;
  Result := GModels;
end;

procedure AiLoadModels(const UserFile: string);
var
  L: TAiModelList;
begin
  L := AiModels;
  L.LoadFromText(AiDefaultPresetsText, False, True);
  if (UserFile <> '') and FileExists(UserFile) then
    L.LoadFromFile(UserFile, True);
end;

{ OpenAPI }

(* follows $ref ('#/components/schemas/X') and a single-item allOf *)
function ResolveSchema(Root, N: TJsonNode): TJsonNode;
var
  Ref: string;
  A: TJsonNode;
  Guard: Integer;
begin
  Result := N;
  Guard := 0;
  while (Result <> nil) and (Result.Kind = jkObject) and (Guard < 8) do
  begin
    Inc(Guard);
    Ref := Result.GetStr('$ref');
    if Ref <> '' then
    begin
      if Copy(Ref, 1, 2) = '#/' then
        Result := Root.FindPath(StringReplace(Copy(Ref, 3, MaxInt), '/', '.', [rfReplaceAll]))
      else
        Result := nil;
      Continue;
    end;
    A := Result.Find('allOf');
    if (A <> nil) and (A.Kind = jkArray) and (A.Count > 0) then
    begin
      Result := A[0];
      Continue;
    end;
    Break;
  end;
end;

function SchemaType(S: TJsonNode): string;
var
  A: TJsonNode;
  I: Integer;
begin
  Result := S.GetStr('type');
  if Result <> '' then Exit;
  A := S.Find('anyOf');
  if (A <> nil) and (A.Kind = jkArray) then
    for I := 0 to A.Count - 1 do
      if (A[I].GetStr('type') <> '') and (A[I].GetStr('type') <> 'null') then
        Exit(A[I].GetStr('type'));
end;

function ContainsText(const S, Sub: string): Boolean;
begin
  Result := Pos(LowerCase(Sub), LowerCase(S)) > 0;
end;

function AiParamsFromOpenApi(M: TAiModel; Schema: TJsonNode): Boolean;
var
  Inp, Props, Prop, Res, Items, En, Req, Outp: TJsonNode;
  Order: TStringList;
  I, K, X, ImgCount: Integer;
  P: TAiParam;
  T, S, Nm: string;
  Names: TStringList;
begin
  Result := False;
  if Schema = nil then Exit;
  Inp := ResolveSchema(Schema, Schema.FindPath('components.schemas.Input'));
  if (Inp = nil) or (Inp.Kind <> jkObject) then Exit;
  Props := Inp.Find('properties');
  if (Props = nil) or (Props.Kind <> jkObject) then Exit;
  Req := Inp.Find('required');
  Names := TStringList.Create;
  Order := TStringList.Create;
  try
    if (Req <> nil) and (Req.Kind = jkArray) then
      for I := 0 to Req.Count - 1 do Names.Add(Req[I].AsText);
    (* x-order, then the order in the document *)
    for I := 0 to Props.Count - 1 do
    begin
      X := Props[I].GetInt('x-order', 1000 + I);
      Order.AddObject(Format('%.6d', [X + 100000]) + Format('%.6d', [I]), TObject(Props[I]));
      Order[Order.Count - 1] := Order[Order.Count - 1] + #1 + Props.Keys[I];
    end;
    Order.Sort;
    SetLength(M.Params, 0);
    ImgCount := 0;
    for K := 0 to Order.Count - 1 do
    begin
      Nm := Copy(Order[K], Pos(#1, Order[K]) + 1, MaxInt);
      Prop := TJsonNode(Order.Objects[K]);
      Res := ResolveSchema(Schema, Prop);
      if Res = nil then Res := Prop;
      P := EmptyParam;
      P.Name := Nm;
      P.Caption := Prop.GetStr('title', Res.GetStr('title', CaptionFromName(Nm)));
      if (P.Caption = '') or SameText(P.Caption, Nm) then P.Caption := CaptionFromName(Nm);
      P.Description := Prop.GetStr('description', Res.GetStr('description'));
      P.Required := Names.IndexOf(Nm) >= 0;
      T := SchemaType(Res);
      En := Res.Find('enum');
      if (En <> nil) and (En.Kind = jkArray) and (En.Count > 0) then
      begin
        P.Kind := akEnum;
        S := '';
        for I := 0 to En.Count - 1 do
        begin
          if I > 0 then S := S + '|';
          S := S + En[I].AsText;
        end;
        P.Choices := S;
        if T = 'integer' then P.ValueType := akInteger
        else if T = 'number' then P.ValueType := akNumber
        else if (T = '') and (En[0].Kind = jkNumber) then P.ValueType := akInteger
        else P.ValueType := akString;
      end
      else if (T = 'string') and (SameText(Res.GetStr('format'), 'uri') or
        SameText(Prop.GetStr('format'), 'uri')) then
        P.Kind := akImage
      else if T = 'array' then
      begin
        Items := ResolveSchema(Schema, Res.Find('items'));
        if (Items <> nil) and SameText(Items.GetStr('format'), 'uri') then
          P.Kind := akImageList
        else
          P.Kind := akString;
      end
      else if T = 'integer' then P.Kind := akInteger
      else if T = 'number' then P.Kind := akNumber
      else if T = 'boolean' then P.Kind := akBool
      else if ContainsText(Nm, 'prompt') then P.Kind := akText
      else P.Kind := akString;
      if (P.Kind = akString) and ContainsText(Nm, 'prompt') then P.Kind := akText;
      if P.Kind in [akInteger, akNumber] then
      begin
        if Prop.Has('minimum') or Res.Has('minimum') then
        begin
          P.HasMin := True;
          if Prop.Has('minimum') then P.MinValue := Prop.GetNum('minimum')
          else P.MinValue := Res.GetNum('minimum');
        end;
        if Prop.Has('maximum') or Res.Has('maximum') then
        begin
          P.HasMax := True;
          if Prop.Has('maximum') then P.MaxValue := Prop.GetNum('maximum')
          else P.MaxValue := Res.GetNum('maximum');
        end;
      end;
      if Prop.Has('default') then
      begin
        if Prop.Find('default').Kind in [jkString, jkNumber, jkBool] then
          P.Default := Prop.Find('default').AsText;
      end
      else if Res.Has('default') and (Res.Find('default').Kind in [jkString, jkNumber, jkBool]) then
        P.Default := Res.Find('default').AsText;
      if P.Kind in [akImage, akImageList] then
      begin
        if ContainsText(Nm, 'mask') then
          P.Source := isSelection
        else if ImgCount = 0 then
        begin
          P.Source := isImage;
          Inc(ImgCount);
        end
        else
          P.Source := isNone;
        P.Default := '';
      end;
      M.AddParam(P);
    end;
  finally
    Order.Free;
    Names.Free;
  end;
  (* output: list of uris, object of uris or a single uri *)
  Outp := ResolveSchema(Schema, Schema.FindPath('components.schemas.Output'));
  if Outp <> nil then
  begin
    T := SchemaType(Outp);
    if T = 'array' then
    begin
      M.Output := aoImage;
      M.OutputIndex := 0;
    end
    else if T = 'object' then
    begin
      Props := Outp.Find('properties');
      if (Props <> nil) and (Props.Kind = jkObject) then
        for I := 0 to Props.Count - 1 do
          if SameText(Props[I].GetStr('format'), 'uri') then
          begin
            M.OutputKey := Props.Keys[I];
            if ContainsText(M.OutputKey, 'grey') or ContainsText(M.OutputKey, 'gray') then Break;
          end;
    end;
  end;
  (* what the model probably does, from its name *)
  Nm := LowerCase(M.ModelRef);
  if ContainsText(Nm, 'background') or ContainsText(Nm, 'rembg') or ContainsText(Nm, 'remove-bg') or
    ContainsText(Nm, 'matting') or ContainsText(Nm, 'birefnet') then
  begin
    M.Output := aoCutout;
    M.Placement := apObjectMask;
  end
  else if ContainsText(Nm, 'upscal') or ContainsText(Nm, 'esrgan') or ContainsText(Nm, 'super-res') then
  begin
    M.Output := aoResized;
    M.Placement := apNewDocument;
  end
  else if ContainsText(Nm, 'depth') then
    M.Output := aoMap;
  for I := 0 to High(M.Params) do
    if (M.Params[I].Kind in [akNumber, akInteger, akEnum]) and
      (SameText(M.Params[I].Name, 'scale') or SameText(M.Params[I].Name, 'scale_factor') or
       SameText(M.Params[I].Name, 'upscale') or SameText(M.Params[I].Name, 'upscale_factor')) then
    begin
      M.ScaleParam := M.Params[I].Name;
      if M.Output = aoImage then M.Output := aoResized;
      if M.Placement = apNewObject then M.Placement := apNewDocument;
      Break;
    end;
  Result := True;
end;

function AiModelFromReplicate(const Ref, Version: string; ModelJson: TJsonNode): TAiModel;
var
  Schema, LV: TJsonNode;
  Owner, Nm: string;
begin
  Result := TAiModel.Create;
  try
    Result.Provider := 'replicate';
    Result.ModelRef := Ref;
    Owner := ModelJson.GetStr('owner');
    Nm := ModelJson.GetStr('name');
    if (Owner <> '') and (Nm <> '') then Result.ModelRef := Owner + '/' + Nm;
    Result.Id := MacroSlug(Result.ModelRef);
    Result.Name := Result.ModelRef;
    Result.Description := ModelJson.GetStr('description');
    Result.Category := 'Custom';
    Schema := ModelJson.Find('openapi_schema');
    LV := nil;
    if Schema = nil then
    begin
      LV := ModelJson.Find('latest_version');
      if (LV <> nil) and (LV.Kind = jkObject) then Schema := LV.Find('openapi_schema');
    end;
    if Version <> '' then
      Result.Version := Version
    else if (LV <> nil) and (LV.Kind = jkObject) then
      Result.Version := LV.GetStr('id')
    else
      Result.Version := ModelJson.GetStr('id');
    (* official models run through their own endpoint *)
    Result.Official := (Version = '') and ModelJson.GetBool('is_official', False);
    if not AiParamsFromOpenApi(Result, Schema) then
      raise EAiError.Create('The model has no readable input schema');
  except
    Result.Free;
    raise;
  end;
end;

{ values }

function AiParamValue(const P: TAiParam; Values: TStrings): string;
var
  I: Integer;
begin
  I := Values.IndexOfName(P.Name);
  if I < 0 then
  begin
    (* case-insensitive fallback (macro parameters are lower case) *)
    for I := 0 to Values.Count - 1 do
      if SameText(Values.Names[I], P.Name) then
        Exit(Values.ValueFromIndex[I]);
    Result := P.Default;
  end
  else
    Result := Values.ValueFromIndex[I];
end;

function InChoices(const V, Choices: string): Boolean;
var
  L: TStringList;
  D1, D2: Double;
  I: Integer;
begin
  L := TStringList.Create;
  try
    L.Delimiter := '|';
    L.StrictDelimiter := True;
    L.DelimitedText := Choices;
    Result := L.IndexOf(V) >= 0;
    if not Result and TryFloat(V, D1) then
      for I := 0 to L.Count - 1 do
        if TryFloat(L[I], D2) and (D1 = D2) then Exit(True);
  finally
    L.Free;
  end;
end;

function AiValidateValues(M: TAiModel; Values: TStrings): string;
var
  I: Integer;
  P: TAiParam;
  V: string;
  D: Double;
  N: Integer;
begin
  Result := '';
  for I := 0 to High(M.Params) do
  begin
    P := M.Params[I];
    if P.Kind in [akImage, akImageList] then Continue;
    V := AiParamValue(P, Values);
    if V = '' then
    begin
      if P.Required and (P.Kind in [akText, akString, akNumber, akInteger, akEnum]) then
        Exit(P.Caption + ' is required');
      Continue;
    end;
    case P.Kind of
      akInteger, akNumber:
        begin
          if P.Kind = akInteger then
          begin
            if not TryStrToInt(Trim(V), N) then Exit(P.Caption + ': whole number expected');
            D := N;
          end
          else if not TryFloat(V, D) then
            Exit(P.Caption + ': number expected');
          if P.HasMin and (D < P.MinValue) then
            Exit(Format('%s: at least %s', [P.Caption, FloatStr(P.MinValue)]));
          if P.HasMax and (D > P.MaxValue) then
            Exit(Format('%s: at most %s', [P.Caption, FloatStr(P.MaxValue)]));
        end;
      akBool:
        if not (SameText(V, 'true') or SameText(V, 'false')) then
          Exit(P.Caption + ': true or false expected');
      akEnum:
        if not InChoices(V, P.Choices) then
          Exit(Format('%s: "%s" is not one of %s', [P.Caption, V,
            StringReplace(P.Choices, '|', ', ', [rfReplaceAll])]));
    end;
  end;
end;

function AiEncodeValues(M: TAiModel; Values: TStrings): string;
var
  P: TMacroParams;
  I, K: Integer;
  V, Nm: string;
begin
  P := TMacroParams.Create;
  try
    for I := 0 to Values.Count - 1 do
    begin
      Nm := Values.Names[I];
      if Nm = '' then Continue;
      V := Values.ValueFromIndex[I];
      K := M.ParamIndex(Nm);
      if K >= 0 then
      begin
        if M.Params[K].Kind in [akImage, akImageList] then Continue;
        if M.Params[K].Hidden then Continue;
        if V = M.Params[K].Default then Continue;
      end;
      P.SetStr(Nm, V);
    end;
    Result := P.Encode;
  finally
    P.Free;
  end;
end;

procedure AiDecodeValues(M: TAiModel; const S: string; Values: TStrings);
var
  P: TMacroParams;
  I, K: Integer;
  Nm: string;
begin
  Values.Clear;
  if Trim(S) = '' then Exit;
  P := TMacroParams.Create;
  try
    P.Decode(S);
    for I := 0 to P.Count - 1 do
    begin
      Nm := P.Names[I];
      if M <> nil then
      begin
        K := M.ParamIndex(Nm);
        if K >= 0 then Nm := M.Params[K].Name;   (* the model's own spelling *)
      end;
      Values.Values[Nm] := P.Values[I];
      if P.Values[I] = '' then Values.Add(Nm + '=');
    end;
  finally
    P.Free;
  end;
end;

{ estimates }

procedure AiEstimate(M: TAiModel; Values: TStrings; InW, InH: Integer;
  out OutW, OutH: Integer; out Cost: Double);
var
  Scale, D, Px: Double;
  W, H, I: Integer;
  F: Double;
begin
  W := InW;
  H := InH;
  if (M.MaxSide > 0) and (Max(W, H) > M.MaxSide) then
  begin
    F := M.MaxSide / Max(W, H);
    W := Max(1, Round(W * F));
    H := Max(1, Round(H * F));
  end;
  Scale := M.FixedScale;
  if M.ScaleParam <> '' then
  begin
    I := M.ParamIndex(M.ScaleParam);
    if (I >= 0) and TryFloat(AiParamValue(M.Params[I], Values), D) and (D > 0) then
      Scale := D;
  end;
  if M.Output in [aoResized] then
  begin
    OutW := Max(1, Round(W * Scale));
    OutH := Max(1, Round(H * Scale));
  end
  else
  begin
    OutW := InW;
    OutH := InH;
  end;
  Px := (W * Scale) * (H * Scale);
  if not (M.Output in [aoResized]) then Px := W * H;
  case M.PriceKind of
    pkPerImage, pkPerRun: Cost := M.Price;
    pkPerMegapixel: Cost := Max(M.PriceMin, M.Price * Px / 1000000);
    pkTiers:
      begin
        Cost := -1;
        for I := 0 to High(M.Tiers) do
          if (M.Tiers[I].MaxPixels <= 0) or (Px <= M.Tiers[I].MaxPixels) then
          begin
            Cost := M.Tiers[I].Price;
            Break;
          end;
        if (Cost < 0) and (Length(M.Tiers) > 0) then Cost := M.Tiers[High(M.Tiers)].Price;
      end;
  else
    Cost := -1;
  end;
end;

function AiEstimateText(M: TAiModel; Values: TStrings; InW, InH: Integer): string;
var
  OW, OH: Integer;
  C: Double;
begin
  AiEstimate(M, Values, InW, InH, OW, OH, C);
  Result := Format('Output %d x %d (%.1f MP)', [OW, OH, OW * OH / 1000000.0], GFS);
  if M.Provider = 'onnx' then
    Result := Result + ', runs locally (free)'
  else if C >= 0 then
  begin
    if M.PriceKind = pkPerRun then
      Result := Result + Format(', about $%.4f per run', [C], GFS)
    else
      Result := Result + Format(', about $%.3f', [C], GFS);
  end
  else
    Result := Result + ', cost unknown (see the model page)';
end;

{ images }

function AiEncodePng(R: TRaster): TBytes;
begin
  Result := EncodePNG(R, 96, 6);
end;

function AiImageMime(const Data: TBytes): string;
begin
  Result := 'application/octet-stream';
  if Length(Data) < 12 then Exit;
  if (Data[0] = $89) and (Data[1] = Ord('P')) and (Data[2] = Ord('N')) and (Data[3] = Ord('G')) then
    Result := 'image/png'
  else if (Data[0] = $FF) and (Data[1] = $D8) then
    Result := 'image/jpeg'
  else if (Data[0] = Ord('R')) and (Data[1] = Ord('I')) and (Data[2] = Ord('F')) and
    (Data[3] = Ord('F')) and (Data[8] = Ord('W')) and (Data[9] = Ord('E')) then
    Result := 'image/webp'
  else if (Data[0] = Ord('B')) and (Data[1] = Ord('M')) then
    Result := 'image/bmp'
  else if (Data[0] = Ord('G')) and (Data[1] = Ord('I')) and (Data[2] = Ord('F')) then
    Result := 'image/gif';
end;

function AiDecodeImage(const Data: TBytes): TRaster;
var
  DPI: Integer;
  S: TBytesStream;
  Mime: string;
begin
  Result := nil;
  if Length(Data) = 0 then raise EAiError.Create('The model returned an empty file');
  Mime := AiImageMime(Data);
  try
    if Mime = 'image/png' then
      Result := DecodePNG(Data, 0, Length(Data), DPI)
    else if Mime = 'image/webp' then
    begin
      S := TBytesStream.Create(Data);
      try
        Result := ReadWebPRaster(S);
      finally
        S.Free;
      end;
    end
    else if Mime = 'image/bmp' then
    begin
      S := TBytesStream.Create(Data);
      try
        Result := LoadRasterFromStream(S, '.bmp');
      finally
        S.Free;
      end;
    end;
  except
    on E: Exception do
      raise EAiError.Create('Could not decode the model output: ' + E.Message);
  end;
  if (Result = nil) and Assigned(AiImageDecoder) then Result := AiImageDecoder(Data);
  if Result = nil then
    raise EAiError.CreateFmt('The model returned a file this build cannot decode (%s)', [Mime]);
end;

function AiDataUrl(const Data: TBytes; const Mime: string): string;
begin
  Result := 'data:' + Mime + ';base64,' + B64Encode(Data);
end;

function AiParseDataUrl(const S: string; out Data: TBytes): Boolean;
var
  P: Integer;
  Head: string;
begin
  Result := False;
  SetLength(Data, 0);
  if not SameText(Copy(S, 1, 5), 'data:') then Exit;
  P := Pos(',', S);
  if P = 0 then Exit;
  Head := Copy(S, 6, P - 6);
  if Pos(';base64', LowerCase(Head)) = 0 then Exit;
  Data := B64Decode(Copy(S, P + 1, MaxInt));
  Result := True;
end;

procedure AiResample(R: TRaster; NewW, NewH: Integer);
begin
  if (R.Width = NewW) and (R.Height = NewH) then Exit;
  BatchResample(R, NewW, NewH);
end;

procedure ResampleMask(M: TMask; NewW, NewH: Integer);
var
  R: TRaster;
  X, Y: Integer;
  P: PPixelArray;
  Row: PByte;
begin
  if (M.Width = NewW) and (M.Height = NewH) then Exit;
  R := TRaster.Create(M.Width, M.Height);
  try
    for Y := 0 to M.Height - 1 do
    begin
      P := R.Scanline(Y);
      Row := M.RowPtr(Y);
      for X := 0 to M.Width - 1 do
      begin
        P^[X] := MakePixel(Row^, Row^, Row^, 255);
        Inc(Row);
      end;
    end;
    AiResample(R, NewW, NewH);
    M.SetSize(NewW, NewH);
    for Y := 0 to NewH - 1 do
    begin
      P := R.Scanline(Y);
      Row := M.RowPtr(Y);
      for X := 0 to NewW - 1 do
      begin
        Row^ := P^[X].G;
        Inc(Row);
      end;
    end;
  finally
    R.Free;
  end;
end;

function AiMatteFromImage(R: TRaster; FromAlpha: Boolean): TMask;
var
  X, Y: Integer;
  P: PPixelArray;
  Row: PByte;
begin
  Result := TMask.Create(R.Width, R.Height);
  for Y := 0 to R.Height - 1 do
  begin
    P := R.Scanline(Y);
    Row := Result.RowPtr(Y);
    for X := 0 to R.Width - 1 do
    begin
      if FromAlpha then
        Row^ := P^[X].A
      else
        Row^ := (Luminance(P^[X]) * P^[X].A + 127) div 255;
      Inc(Row);
    end;
  end;
end;

function HasTransparency(R: TRaster): Boolean;
var
  X, Y: Integer;
  P: PPixelArray;
begin
  for Y := 0 to R.Height - 1 do
  begin
    P := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
      if P^[X].A < 255 then Exit(True);
  end;
  Result := False;
end;

{ document <-> request }

function AiBuildRequest(Doc: TImgDocument; M: TAiModel; Values: TStrings): TAiRequest;
var
  Obj: TImgObject;
  X, Y, I: Integer;
  Row: PByte;
  P: PPixelArray;
  NeedComposite, NeedMask, Inverted: Boolean;
  F: Double;
  NW, NH: Integer;
  V: Byte;
begin
  if (Doc = nil) or (Doc.Count = 0) then raise EAiError.Create('No image');
  Obj := Doc.Active;
  if Obj.IsAdjustment then
    raise EAiError.Create('The active object is an adjustment object; choose a picture object');
  if (Obj.Raster.Width < 1) or (Obj.Raster.Height < 1) then
    raise EAiError.Create('The active object is empty');
  Result := TAiRequest.Create;
  try
    Result.Model := M;
    if Values <> nil then Result.Values.Assign(Values);
    Result.ObjIndex := Doc.ActiveIndex;
    Result.ObjW := Obj.Raster.Width;
    Result.ObjH := Obj.Raster.Height;
    NeedComposite := False;
    NeedMask := False;
    Inverted := False;
    for I := 0 to High(M.Params) do
      if M.Params[I].Kind in [akImage, akImageList] then
        case M.Params[I].Source of
          isComposite: NeedComposite := True;
          isSelection: NeedMask := True;
          isSelectionInverted:
            begin
              NeedMask := True;
              Inverted := True;
            end;
        end;
    (* the object's pixels, as an opaque-aware sRGB copy *)
    Result.Image := Obj.Raster.Clone;
    if not IccIsSRGB(Doc.IccProfile) then
      IccConvertRaster(Result.Image, Doc.IccProfile, nil);
    if NeedComposite then
    begin
      Result.Composite := TRaster.Create(Doc.Width, Doc.Height);
      Doc.Composite(Result.Composite);
      Result.Composite.Crop(Obj.DocRect);
      if not IccIsSRGB(Doc.IccProfile) then
        IccConvertRaster(Result.Composite, Doc.IccProfile, nil);
    end;
    (* the selection in object coordinates *)
    if Doc.HasSelection then
    begin
      Result.Sel := TMask.Create(Obj.Raster.Width, Obj.Raster.Height);
      for Y := 0 to Obj.Raster.Height - 1 do
      begin
        Row := Result.Sel.RowPtr(Y);
        for X := 0 to Obj.Raster.Width - 1 do
        begin
          Row^ := Doc.SelectionAt(X + Obj.Left, Y + Obj.Top);
          Inc(Row);
        end;
      end;
    end;
    if NeedMask then
    begin
      Result.Mask := TRaster.Create(Obj.Raster.Width, Obj.Raster.Height);
      for Y := 0 to Obj.Raster.Height - 1 do
      begin
        P := Result.Mask.Scanline(Y);
        if Result.Sel <> nil then Row := Result.Sel.RowPtr(Y) else Row := nil;
        for X := 0 to Obj.Raster.Width - 1 do
        begin
          if Row <> nil then
          begin
            V := Row^;
            Inc(Row);
          end
          else
            V := 255;     (* no selection: the whole object *)
          if Inverted then V := 255 - V;
          P^[X] := MakePixel(V, V, V, 255);
        end;
      end;
    end;
    (* inputs larger than the model takes are scaled down *)
    if (M.MaxSide > 0) and (Max(Result.ObjW, Result.ObjH) > M.MaxSide) then
    begin
      F := M.MaxSide / Max(Result.ObjW, Result.ObjH);
      NW := Max(1, Round(Result.ObjW * F));
      NH := Max(1, Round(Result.ObjH * F));
      AiResample(Result.Image, NW, NH);
      if Result.Composite <> nil then AiResample(Result.Composite, NW, NH);
      if Result.Mask <> nil then AiResample(Result.Mask, NW, NH);
    end;
  except
    Result.Free;
    raise;
  end;
end;

procedure WidenToHi(Doc: TImgDocument; Obj: TImgObject);
begin
  if Doc.IsHiBit and (HiRasterClass <> nil) then
  begin
    FreeAndNil(Obj.Hi);
    Obj.Hi := HiRasterClass.Create(Obj.Raster.Width, Obj.Raster.Height);
    Obj.Hi.FromRaster(Obj.Raster);
  end;
end;

function AiApplyMatte(Doc: TImgDocument; ObjIndex: Integer; Matte: TMask; Sel: TMask): TImgObject;
var
  Obj: TImgObject;
  LM, NewLM: TLayerMask;
  X, Y, W, H, M, DX, DY, UW: Integer;
  Row, SRow: PByte;
  Values, Old: TBytes;
  R, U: TIntRect;
begin
  Obj := Doc[ObjIndex];
  W := Obj.Raster.Width;
  H := Obj.Raster.Height;
  if (Matte.Width <> W) or (Matte.Height <> H) then
    raise EAiError.Create('Matte size does not match the object');
  SetLength(Values, W * H);
  for Y := 0 to H - 1 do
  begin
    Row := Matte.RowPtr(Y);
    if Sel <> nil then SRow := Sel.RowPtr(Y) else SRow := nil;
    for X := 0 to W - 1 do
    begin
      M := Row^;
      Inc(Row);
      if SRow <> nil then
      begin
        (* outside the selection the object stays as it was *)
        M := 255 - ((255 - M) * SRow^ + 127) div 255;
        Inc(SRow);
      end;
      Values[Y * W + X] := M;
    end;
  end;
  R := IntRect(Obj.Left, Obj.Top, Obj.Left + W, Obj.Top + H);
  LM := Obj.LayerMask;
  if LM = nil then
  begin
    LM := MakeLayerMask(Values, R, 255);
    LM.Name := Obj.Name + ' mask';
    LM.OwnerLeft := Obj.Left;
    LM.OwnerTop := Obj.Top;
    Obj.LayerMask := LM;
  end
  else
  begin
    (* keep the user's mask: its values over the object and the mask,
       times the matte inside the object *)
    LM.SyncToOwner(Obj);
    U := IntRect(Min(R.Left, LM.Left), Min(R.Top, LM.Top),
      Max(R.Right, LM.Left + LM.Raster.Width), Max(R.Bottom, LM.Top + LM.Raster.Height));
    Old := LayerMaskValues(LM, U);
    UW := U.Right - U.Left;
    for Y := 0 to H - 1 do
    begin
      DY := Obj.Top + Y - U.Top;
      for X := 0 to W - 1 do
      begin
        DX := Obj.Left + X - U.Left;
        Old[DY * UW + DX] := (Old[DY * UW + DX] * Values[Y * W + X] + 127) div 255;
      end;
    end;
    NewLM := MakeLayerMask(Old, U, LM.DefaultColor);
    NewLM.Name := LM.Name;
    NewLM.Enabled := True;
    NewLM.Linked := LM.Linked;
    NewLM.OwnerLeft := Obj.Left;
    NewLM.OwnerTop := Obj.Top;
    LM.Free;
    Obj.LayerMask := NewLM;
  end;
  Doc.ActiveIndex := ObjIndex;
  Doc.Changed;
  Result := Obj;
end;

(* result image -> object size and the document's colour space *)
function PrepareImage(Doc: TImgDocument; Req: TAiRequest; Src: TRaster; ToDocSpace,
  Fit: Boolean): TRaster;
begin
  Result := Src.Clone;
  try
    if Fit then AiResample(Result, Req.ObjW, Req.ObjH);
    if ToDocSpace and not IccIsSRGB(Doc.IccProfile) then
      IccConvertRaster(Result, nil, Doc.IccProfile);
  except
    Result.Free;
    raise;
  end;
end;

procedure ApplySelectionToAlpha(R: TRaster; Sel: TMask);
var
  X, Y: Integer;
  P: PPixelArray;
  Row: PByte;
begin
  if Sel = nil then Exit;
  for Y := 0 to R.Height - 1 do
  begin
    P := R.Scanline(Y);
    Row := Sel.RowPtr(Y);
    for X := 0 to R.Width - 1 do
    begin
      P^[X].A := (P^[X].A * Row^ + 127) div 255;
      Inc(Row);
    end;
  end;
end;

procedure GreyFromLuminance(R: TRaster);
var
  X, Y: Integer;
  P: PPixelArray;
  L: Byte;
begin
  for Y := 0 to R.Height - 1 do
  begin
    P := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
    begin
      L := Luminance(P^[X]);
      P^[X] := MakePixel(L, L, L, 255);
    end;
  end;
end;

function NewDocFromImage(Src: TImgDocument; R: TRaster; const Name: string): TImgDocument;
begin
  Result := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
  Result[0].Raster.Assign(R);
  Result[0].Name := Name;
  Result.IccProfile := Copy(Src.IccProfile);
  Result.DPI := Src.DPI;
  Result.BitDepth := Src.BitDepth;
  Result.SyncHi;
end;

procedure AiPlaceResult(Doc: TImgDocument; Req: TAiRequest; Res: TAiResult;
  Placement: TAiPlacement; AllowNewDoc: Boolean; out NewDoc: TImgDocument);
var
  Obj, NewObj: TImgObject;
  Img: TRaster;
  Matte: TMask;
  I, X, Y, First, Last: Integer;
  P, Q: PPixelArray;
  Row, SRow: PByte;
  Kind: TAiOutputKind;
  Nm: string;
begin
  NewDoc := nil;
  if (Res = nil) or ((Res.ImageCount = 0) and (Res.Matte = nil)) then
    raise EAiError.Create('The model returned no image');
  Obj := Doc[Req.ObjIndex];
  Kind := Req.Model.Output;
  Nm := Req.Model.Name;
  (* a cut-out without any transparency is just an image *)
  if (Kind = aoCutout) and (Res.Matte = nil) and not HasTransparency(Res.Image(0)) then
    Kind := aoImage;

  (* ---- mattes ---- *)
  if (Kind in [aoCutout, aoMatte]) or ((Res.Matte <> nil) and (Res.ImageCount = 0)) then
  begin
    if Res.Matte <> nil then
      Matte := Res.Matte.Clone
    else
      Matte := AiMatteFromImage(Res.Image(0), Kind = aoCutout);
    try
      ResampleMask(Matte, Req.ObjW, Req.ObjH);
      case Placement of
        apObjectMask, apNewDocument:
          AiApplyMatte(Doc, Req.ObjIndex, Matte, Req.Sel);
        apReplace:
          begin
            (* destructive: the object's own alpha *)
            Img := Obj.Raster;
            for Y := 0 to Img.Height - 1 do
            begin
              P := Img.Scanline(Y);
              Row := Matte.RowPtr(Y);
              if Req.Sel <> nil then SRow := Req.Sel.RowPtr(Y) else SRow := nil;
              for X := 0 to Img.Width - 1 do
              begin
                I := Row^;
                if SRow <> nil then
                begin
                  I := 255 - ((255 - I) * SRow^ + 127) div 255;
                  Inc(SRow);
                end;
                P^[X].A := (P^[X].A * I + 127) div 255;
                Inc(Row);
              end;
            end;
            if Obj.Hi <> nil then
            begin
              (* keep the 16-bit colour: only alpha changes *)
              for Y := 0 to Img.Height - 1 do
              begin
                P := Img.Scanline(Y);
                for X := 0 to Img.Width - 1 do
                  TRaster16(Obj.Hi).Scanline(Y)^[X].A := To16(P^[X].A);
              end;
            end;
          end;
        apNewObject:
          begin
            (* the matte itself as a grey object *)
            NewObj := TImgObject.Create(Nm + ' matte', Req.ObjW, Req.ObjH);
            NewObj.Left := Obj.Left;
            NewObj.Top := Obj.Top;
            for Y := 0 to Req.ObjH - 1 do
            begin
              P := NewObj.Raster.Scanline(Y);
              Row := Matte.RowPtr(Y);
              for X := 0 to Req.ObjW - 1 do
              begin
                P^[X] := MakePixel(Row^, Row^, Row^, 255);
                Inc(Row);
              end;
            end;
            ApplySelectionToAlpha(NewObj.Raster, Req.Sel);
            Doc.ActiveIndex := Req.ObjIndex;
            Doc.AddObject(NewObj);
          end;
      end;
    finally
      Matte.Free;
    end;
    Doc.SyncHi;
    Exit;
  end;

  (* ---- images ---- *)
  First := 0;
  Last := 0;
  if Kind = aoImages then Last := Res.ImageCount - 1
  else
  begin
    First := Min(Max(Req.Model.OutputIndex, 0), Res.ImageCount - 1);
    Last := First;
  end;
  if (Kind = aoResized) and (Placement = apNewDocument) then
  begin
    Img := PrepareImage(Doc, Req, Res.Image(First), True, False);
    try
      if AllowNewDoc then
        NewDoc := NewDocFromImage(Doc, Img, Nm)
      else
      begin
        (* batch / playback: the document becomes the result *)
        Doc.ResizeImage(Img.Width, Img.Height);
        while Doc.Count > 1 do Doc.DeleteObject(Doc.Count - 1);
        Doc[0].Raster.Assign(Img);
        Doc[0].Left := 0;
        Doc[0].Top := 0;
        Doc[0].Visible := True;
        WidenToHi(Doc, Doc[0]);
        Doc.ActiveIndex := 0;
      end;
    finally
      Img.Free;
    end;
    Exit;
  end;
  if Placement = apNewDocument then
  begin
    if AllowNewDoc then
    begin
      Img := PrepareImage(Doc, Req, Res.Image(First), Kind <> aoMap, Kind <> aoResized);
      try
        if Kind = aoMap then GreyFromLuminance(Img);
        NewDoc := NewDocFromImage(Doc, Img, Nm);
      finally
        Img.Free;
      end;
      Exit;
    end;
    Placement := apNewObject;
  end;
  if Placement = apObjectMask then Placement := apNewObject;
  Doc.ActiveIndex := Req.ObjIndex;
  for I := First to Last do
  begin
    Img := PrepareImage(Doc, Req, Res.Image(I), Kind <> aoMap, True);
    try
      if Kind = aoMap then GreyFromLuminance(Img);
      if (Placement = apReplace) and (I = First) then
      begin
        if Req.Sel = nil then
          Obj.Raster.Assign(Img)
        else
          for Y := 0 to Img.Height - 1 do
          begin
            P := Obj.Raster.Scanline(Y);
            Q := Img.Scanline(Y);
            Row := Req.Sel.RowPtr(Y);
            for X := 0 to Img.Width - 1 do
            begin
              P^[X] := LerpPixel(P^[X], Q^[X], Row^);
              Inc(Row);
            end;
          end;
        WidenToHi(Doc, Obj);
      end
      else
      begin
        NewObj := TImgObject.Create(Nm, Img.Width, Img.Height);
        NewObj.Raster.Assign(Img);
        NewObj.Left := Obj.Left;
        NewObj.Top := Obj.Top;
        if Kind = aoImages then NewObj.Name := Format('%s %d', [Nm, I + 1]);
        ApplySelectionToAlpha(NewObj.Raster, Req.Sel);
        Doc.AddObject(NewObj);
        WidenToHi(Doc, NewObj);
      end;
    finally
      Img.Free;
    end;
  end;
  Doc.SyncHi;
end;

{ running }

function AiRun(Req: TAiRequest; Job: TAiJob): TAiResult;
var
  Pr: TAiProvider;
  Why: string;
begin
  Pr := AiFindProvider(Req.Model.Provider);
  if Pr = nil then
    raise EAiError.CreateFmt('No "%s" provider in this build', [Req.Model.Provider]);
  if not Pr.Available(Why) then raise EAiError.Create(Why);
  if Assigned(AiSyncRunner) then
    Result := AiSyncRunner(Pr, Req, Job)
  else
    Result := Pr.Run(Req, Job);
end;

function AiResultKey(Doc: TImgDocument; const ModelId, Params: string): string;
begin
  Result := Format('%p|%s|%s', [Pointer(Doc), LowerCase(ModelId), Params]);
end;

procedure AiSetPendingResult(const Key: string; Res: TAiResult);
begin
  FreeAndNil(GPending);
  GPending := Res;
  GPendingKey := Key;
end;

function AiTakePendingResult(const Key: string): TAiResult;
begin
  Result := nil;
  if (GPending <> nil) and (GPendingKey = Key) then
  begin
    Result := GPending;
    GPending := nil;
    GPendingKey := '';
  end;
end;

procedure AiClearPendingResult;
begin
  FreeAndNil(GPending);
  GPendingKey := '';
end;

{ macro command }

type
  TAiMacroBridge = class
  public
    Ctx: TMacroContext;
    procedure DoStatus(Job: TAiJob; const Text: string; Percent: Integer);
  end;

procedure TAiMacroBridge.DoStatus(Job: TAiJob; const Text: string; Percent: Integer);
begin
  if AiMacroCancel then Job.Cancelled := True;
  if Assigned(AiMacroStatus) then AiMacroStatus(Job, Text, Percent);
  if (Ctx <> nil) and Assigned(Ctx.Progress) and (Percent >= 0) then Ctx.Progress(Percent);
end;

procedure ExecAiRun(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  M: TAiModel;
  Values: TStringList;
  Req: TAiRequest;
  Res: TAiResult;
  Job: TAiJob;
  Bridge: TAiMacroBridge;
  Err, PS: string;
  Pl: TAiPlacement;
  NewDoc: TImgDocument;
begin
  M := AiModels.Find(P.Str('model'));
  if M = nil then raise EMacroError.CreateFmt('Unknown AI model "%s"', [P.Str('model')]);
  PS := P.Str('params', '');
  Values := TStringList.Create;
  Req := nil;
  Res := nil;
  try
    AiDecodeValues(M, PS, Values);
    Err := AiValidateValues(M, Values);
    if Err <> '' then raise EMacroError.Create(M.Name + ': ' + Err);
    Pl := M.Placement;
    if P.Has('placement') and (P.Str('placement') <> '') then
      Pl := AiPlacementFromName(P.Str('placement'), M.Placement);
    try
      Req := AiBuildRequest(Doc, M, Values);
    except
      on E: EAiError do raise EMacroError.Create(E.Message);
    end;
    Res := AiTakePendingResult(AiResultKey(Doc, M.Id, PS));
    if Res = nil then
    begin
      Job := TAiJob.Create;
      Bridge := TAiMacroBridge.Create;
      try
        Bridge.Ctx := Ctx;
        Job.OnStatus := Bridge.DoStatus;
        Job.Cancelled := AiMacroCancel;
        try
          Res := AiRun(Req, Job);
        except
          on E: EAiCancelled do raise EMacroCancelled.Create(M.Name + ': cancelled');
          on E: EAiError do raise EMacroError.Create(M.Name + ': ' + E.Message);
        end;
      finally
        Bridge.Free;
        Job.Free;
      end;
    end;
    AiPlaceResult(Doc, Req, Res, Pl, False, NewDoc);
    NewDoc.Free;
  finally
    Res.Free;
    Req.Free;
    Values.Free;
  end;
end;

initialization
  GFS := FormatSettings;
  GFS.DecimalSeparator := '.';
  GFS.ThousandSeparator := ',';
  RegisterMacroCommand(AiRunCommandId, 'AI Model', 'Effects',
    [MPStr('model', 'Model', 'remove-bg-fast'),
     MPOptional(MPStr('params', 'Parameters', '')),
     MPOptional(MPStr('placement', 'Placement', '', 'new-object|replace|mask|new-document'))],
    ExecAiRun);

finalization
  FreeAndNil(GPending);
  FreeAndNil(GModels);
  FreeAndNil(GProviders);

end.
