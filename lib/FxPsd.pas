unit FxPsd;

(*
  FxPsd - layered documents (PSD / PSB, and any other format FxCodecs reads).

  Open a Photoshop file and walk its layers:

    Doc := TFxPsdDocument.Create(nil);
    try
      Doc.LoadFromFile('art.psd');
      for I := Doc.LayerCount - 1 downto 0 do     // top layer first
        WriteLn(Doc.Layers[I].Name, ' ', Doc.Layers[I].BlendMode);
      Img := Doc.GetComposite(pcRendered);        // FMXPaint draws the layers
      Img.Free;
    finally
      Doc.Free;
    end;

  or build a new one and save it:

    Doc.NewDocument(800, 600);
    Doc.AddLayer(Background, 'Background');
    Doc.BeginGroup('Title');
    I := Doc.AddLayer(Logo, 'Logo', 20, 20, 200, 'mul ');
    Doc.EndGroup;
    Doc.SaveToFile('out.psd');

  Layer indices: 0 is the BOTTOM layer, LayerCount - 1 the top one (the
  order of a PSD file). A group comes directly ABOVE its children: the
  children are the layers below it with a greater Depth. Groups, adjustment
  layers and other non-pixel layers have no pixels (GetLayerImage = nil).

  What is read: names, bounds, opacity, fill opacity, blend modes,
  visibility, lock, clipping, layer masks (with density / feather), vector
  masks and shapes, groups, adjustment layers, text layers (text and pixels),
  smart objects (the embedded file and its smart filters), layer effects,
  knockout, CMYK / Lab / greyscale / indexed / bitmap / duotone colour modes
  (shown as RGB), 8 / 16 / 32 bits (32-bit is kept as 16). Saving keeps what
  FMXPaint did not change (text engine data, effects, smart objects ...).

  Other formats open too: a multi-page TIFF, animated GIF / WebP or an ICO
  give one layer per page / frame.

  Licence: MIT. Compiles with Delphi 11+ and FPC 3.2+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, FxCodecs;

type
  TFxLayerKind = (
    lkPixels,       (* an ordinary layer *)
    lkText,         (* a type layer: Text holds its text, the pixels are its rendering *)
    lkSmartObject,  (* a smart object: SmartFileType / SmartFileName name the embedded file *)
    lkFill,         (* a shape, solid colour, gradient or pattern fill layer *)
    lkAdjustment,   (* an adjustment layer (no pixels; AdjustmentKind) *)
    lkGroup,        (* a layer group (no pixels) *)
    lkOther);       (* something FMXPaint keeps but cannot show *)

  TFxLayerInfo = record
    Index: Integer;
    Name: string;
    Kind: TFxLayerKind;
    (* the pixels' rectangle in the document (0 x 0 for groups) *)
    Left, Top, Width, Height: Integer;
    Opacity: Byte;          (* 0..255 *)
    FillOpacity: Byte;      (* 0..255: fades the pixels but not the effects *)
    BlendMode: string;      (* 'Normal', 'Multiply', ... *)
    BlendKey: string;       (* Photoshop's key: 'norm', 'mul ', 'pass' ... *)
    Visible, Locked: Boolean;
    Clipped: Boolean;       (* clipped to the layer below *)
    Depth: Integer;         (* 0 = top level *)
    Parent: Integer;        (* index of the group it is in, -1 = none *)
    HasMask: Boolean;       (* a pixel layer mask *)
    MaskEnabled: Boolean;
    MaskLeft, MaskTop, MaskWidth, MaskHeight: Integer;
    MaskDefault: Byte;      (* the mask value outside its rectangle *)
    HasVectorMask: Boolean; (* a vector path (shape or vector mask) *)
    Text: string;           (* lkText: the text, paragraphs separated by #13 *)
    SmartFileType: string;  (* lkSmartObject: 'png ', 'JPEG', '8BPS' (PSD) ... *)
    SmartFileName: string;
    SmartFilters: string;   (* smart filter names, comma separated *)
    HasEffects: Boolean;    (* layer effects that draw *)
    Effects: string;        (* 'Drop Shadow, Stroke' (enabled effects) *)
    AdjustmentKind: string; (* lkAdjustment: 'Levels', 'Curves', ... *)
    Knockout: Byte;         (* 0 none, 1 shallow, 2 deep *)
  end;

  { TFxPsdDocument }

  TFxPsdDocument = class(TComponent)
  private
    FDoc: TObject;            (* the engine document (ImgCore.TImgDocument) *)
    FStored: TFxImage;        (* the composite stored in the file *)
    FFileName: string;
    FNotes: string;
    FSourceFormat: string;
    FPlaceholder: Boolean;
    FDepth: Integer;
    FGroupNames: TStringList;
    FGroupOpacity: array of Byte;
    FGroupBlend: array of string;
    function GetLayerCount: Integer;
    function GetLayer(Index: Integer): TFxLayerInfo;
    function GetWidth: Integer;
    function GetHeight: Integer;
    function GetBits: Integer;
    function GetIcc: TBytes;
    procedure SetIcc(const Value: TBytes);
    function GetDPI: Integer;
    procedure SetDPI(Value: Integer);
    procedure SetFileName(const Value: string);
    procedure CheckDoc;
    procedure CheckIndex(Index: Integer);
    procedure InsertTop(Obj: TObject);
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure Clear;
    function HasDocument: Boolean;
    (* opens any format FxCodecs reads (layered for PSD / PSB / FXP, pages
       or frames for TIFF / GIF / WebP / ICO) *)
    procedure LoadFromFile(const AFileName: string);
    procedure LoadFromStream(Stream: TStream; const FormatHint: string = '');
    procedure LoadFromBytes(const Data: TBytes; const FormatHint: string = '');
    (* a new, empty document (BitsPerChannel 8 or 16) *)
    procedure NewDocument(AWidth, AHeight: Integer; ABitsPerChannel: Integer = 8);
    (* '.psd' / '.psb' / '.fxp' keep the layers; any other format FxCodecs
       writes gets the rendered composite *)
    procedure SaveToFile(const AFileName: string); overload;
    procedure SaveToFile(const AFileName: string; const Options: TFxSaveOptions); overload;
    procedure SaveToStream(Stream: TStream; const Ext: string = '.psd');
    (* ---- reading ---- *)
    (* the layer's own pixels at its Left / Top (caller frees); nil for
       groups, adjustment and other layers without pixels *)
    function GetLayerImage(Index: Integer): TFxImage;
    (* the layer mask as an 8-bit grey image (R = G = B = mask value, A = 255)
       of MaskWidth x MaskHeight at MaskLeft / MaskTop; nil without a mask *)
    function GetLayerMask(Index: Integer): TFxImage;
    (* the whole picture (caller frees). pcRendered: FMXPaint draws the
       layers; pcStored: the composite saved in the file (nil when there is
       none); pcAuto: rendered, unless RenderNotes lists something FMXPaint
       cannot draw and the file has a stored composite *)
    function GetComposite(Source: TFxPsdComposite = pcAuto): TFxImage;
    function HasStoredComposite: Boolean;
    (* ---- building and editing ---- *)
    (* adds Img (copied) as a new top layer; BlendKey is Photoshop's
       ('norm', 'mul ', 'scrn', ...); returns its index *)
    function AddLayer(Img: TFxImage; const AName: string; ALeft: Integer = 0; ATop: Integer = 0;
      AOpacity: Byte = 255; const ABlendKey: string = 'norm'; AVisible: Boolean = True): Integer;
    (* the layers added until EndGroup go into a new group *)
    procedure BeginGroup(const AName: string; AOpacity: Byte = 255; const ABlendKey: string = 'pass');
    (* closes the group (it becomes the top layer); returns its index *)
    function EndGroup: Integer;
    (* Mask: its luminance is the mask value (white = shown) *)
    procedure SetLayerMask(Index: Integer; Mask: TFxImage; ALeft, ATop: Integer; DefaultValue: Byte = 0);
    procedure DeleteLayerMask(Index: Integer);
    procedure SetLayerPixels(Index: Integer; Img: TFxImage; ALeft, ATop: Integer);
    procedure SetLayerName(Index: Integer; const AName: string);
    procedure SetLayerVisible(Index: Integer; AVisible: Boolean);
    procedure SetLayerOpacity(Index: Integer; AOpacity: Byte);
    procedure SetLayerFillOpacity(Index: Integer; AFill: Byte);
    procedure SetLayerBlendMode(Index: Integer; const ABlendKey: string);
    procedure SetLayerClipped(Index: Integer; AClipped: Boolean);
    (* ---- properties ---- *)
    property Width: Integer read GetWidth;
    property Height: Integer read GetHeight;
    property BitsPerChannel: Integer read GetBits;
    property IccProfile: TBytes read GetIcc write SetIcc;
    property DPI: Integer read GetDPI write SetDPI;
    property LayerCount: Integer read GetLayerCount;
    property Layers[Index: Integer]: TFxLayerInfo read GetLayer; default;
    (* what FMXPaint's rendering does not show of the file ('' = nothing),
       one item per line, e.g. 'layer effects: satin contour' *)
    property RenderNotes: string read FNotes;
    property SourceFormat: string read FSourceFormat;
  published
    (* setting it loads the file (at design time too) *)
    property FileName: string read FFileName write SetFileName;
  end;

(* Photoshop blend key <-> FMXPaint's name ('mul ' <-> 'Multiply') *)
function FxBlendKeyName(const Key: string): string;
function FxBlendKeyCount: Integer;
function FxBlendKey(Index: Integer): string;

implementation

uses
  Math, ImgCore, ImgFile, ImgHiBit, ImgPng, ImgPsd, ImgPsdLayers, ImgLayers, ImgAdjust,
  ImgTextLayer, ImgSmartObj, ImgLayerFx, ImgBlendOpts, ImgIccIO;

function Doc0(D: TObject): TImgDocument;
begin
  Result := TImgDocument(D);
end;

(* ---- conversions (through the public TFxImage API) ---- *)

function ImgFromRaster(R: TRaster): TFxImage;
var
  Y: Integer;
begin
  Result := TFxImage.Create(R.Width, R.Height, 8);
  for Y := 0 to R.Height - 1 do
    Move(R.Scanline(Y)^, Result.Scanline8(Y)^, R.Width * SizeOf(TPixel));
end;

function ImgFromRaster16(R: TRaster16): TFxImage;
var
  Y: Integer;
begin
  Result := TFxImage.Create(R.Width, R.Height, 16);
  for Y := 0 to R.Height - 1 do
    Move(R.Scanline(Y)^, Result.Scanline16(Y)^, R.Width * SizeOf(TPixel16));
end;

function ObjImage(O: TImgObject; Is16: Boolean): TFxImage;
begin
  if Is16 and (O.Hi is TRaster16) then Result := ImgFromRaster16(TRaster16(O.Hi))
  else Result := ImgFromRaster(O.Raster);
end;

function RasterFromImg(Img: TFxImage): TRaster;
var
  Y: Integer;
  Tmp: TFxImage;
begin
  Result := TRaster.Create(Img.Width, Img.Height);
  if Img.BitsPerChannel = 8 then
  begin
    for Y := 0 to Img.Height - 1 do
      Move(Img.Scanline8(Y)^, Result.Scanline(Y)^, Img.Width * SizeOf(TPixel));
  end
  else
  begin
    Tmp := Img.Clone;
    try
      Tmp.ConvertToBits(8);
      for Y := 0 to Img.Height - 1 do
        Move(Tmp.Scanline8(Y)^, Result.Scanline(Y)^, Img.Width * SizeOf(TPixel));
    finally
      Tmp.Free;
    end;
  end;
end;

function Raster16FromImg(Img: TFxImage): TRaster16;
var
  Y: Integer;
  Tmp: TFxImage;
begin
  Result := TRaster16.Create(Img.Width, Img.Height);
  if Img.BitsPerChannel = 16 then
  begin
    for Y := 0 to Img.Height - 1 do
      Move(Img.Scanline16(Y)^, Result.Scanline(Y)^, Img.Width * SizeOf(TPixel16));
  end
  else
  begin
    Tmp := Img.Clone;
    try
      Tmp.ConvertToBits(16);
      for Y := 0 to Img.Height - 1 do
        Move(Tmp.Scanline16(Y)^, Result.Scanline(Y)^, Img.Width * SizeOf(TPixel16));
    finally
      Tmp.Free;
    end;
  end;
end;

(* puts Img's pixels into O (and its 16-bit companion in a 16-bit document) *)
procedure SetObjPixels(O: TImgObject; Img: TFxImage; Is16: Boolean);
var
  R: TRaster;
begin
  R := RasterFromImg(Img);
  try
    O.Raster.Assign(R);
  finally
    R.Free;
  end;
  FreeAndNil(O.Hi);
  if Is16 then O.Hi := Raster16FromImg(Img);
end;

(* ---- blend keys ---- *)

const
  BlendKeyCountC = 28;

function KeyOfIndex(I: Integer): string;
begin
  Result := BlendToPsdKey(TBlendMode(I));
end;

function FxBlendKeyCount: Integer;
begin
  Result := BlendKeyCountC;
end;

function FxBlendKey(Index: Integer): string;
begin
  if (Index < 0) or (Index >= BlendKeyCountC) then raise EFxImage.Create('FxBlendKey: index out of range');
  Result := KeyOfIndex(Index);
end;

function FxBlendKeyName(const Key: string): string;
begin
  Result := BlendModeName(PsdKeyToBlend(Key));
end;

function BlendOfKey(const Key: string): TBlendMode;
var
  K: string;
begin
  K := Key;
  while Length(K) < 4 do K := K + ' ';
  if not PsdKnownBlendKey(K) then raise EFxImage.Create('Unknown blend key "' + Key + '"');
  Result := PsdKeyToBlend(K);
end;

{ TFxPsdDocument }

constructor TFxPsdDocument.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FGroupNames := TStringList.Create;
end;

destructor TFxPsdDocument.Destroy;
begin
  Clear;
  FGroupNames.Free;
  inherited Destroy;
end;

procedure TFxPsdDocument.Clear;
begin
  FreeAndNil(FDoc);
  FreeAndNil(FStored);
  FNotes := '';
  FSourceFormat := '';
  FPlaceholder := False;
  FDepth := 0;
  FGroupNames.Clear;
  FGroupOpacity := nil;
  FGroupBlend := nil;
end;

function TFxPsdDocument.HasDocument: Boolean;
begin
  Result := FDoc <> nil;
end;

procedure TFxPsdDocument.CheckDoc;
begin
  if FDoc = nil then raise EFxImage.Create('TFxPsdDocument: no document (call LoadFromFile or NewDocument)');
end;

procedure TFxPsdDocument.CheckIndex(Index: Integer);
begin
  CheckDoc;
  if (Index < 0) or (Index >= Doc0(FDoc).Count) then
    raise EFxImage.CreateFmt('TFxPsdDocument: layer index %d out of range', [Index]);
end;

procedure TFxPsdDocument.SetFileName(const Value: string);
begin
  if Value = FFileName then Exit;
  if (Value <> '') and not (csLoading in ComponentState) and FileExists(Value) then
    LoadFromFile(Value)
  else
    FFileName := Value;
end;

procedure TFxPsdDocument.LoadFromFile(const AFileName: string);
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(AFileName, fmOpenRead or fmShareDenyWrite);
  try
    LoadFromStream(FS, ExtractFileExt(AFileName));
  finally
    FS.Free;
  end;
  FFileName := AFileName;
end;

procedure TFxPsdDocument.LoadFromStream(Stream: TStream; const FormatHint: string);
var
  B: TBytes;
  N: Int64;
begin
  N := Stream.Size - Stream.Position;
  if N < 0 then N := 0;
  B := nil;
  SetLength(B, N);
  if N > 0 then Stream.ReadBuffer(B[0], N);
  LoadFromBytes(B, FormatHint);
end;

procedure TFxPsdDocument.LoadFromBytes(const Data: TBytes; const FormatHint: string);
var
  M: TMemoryStream;
  E: string;
  D: TImgDocument;
  I: Integer;
  IsPsd, OldForce: Boolean;
  Pv: TImgObject;
begin
  Clear;
  M := TMemoryStream.Create;
  try
    if Length(Data) > 0 then M.WriteBuffer(Data[0], Length(Data));
    M.Position := 0;
    E := FxDetectFormat(M);
    if E = '' then E := FxNormExt(FormatHint);
    if not FxCanLoad(E) then raise EFxImage.Create('Cannot read files of type "' + E + '"');
    IsPsd := (E = '.psd') or (E = '.psb');
    FxLock;
    try
      OldForce := PsdForcePreview;
      PsdForcePreview := IsPsd;
      try
        try
          D := TImgDocument(FxEngineLoad(M, E));
        except
          on EFxImage do raise;
          on X: Exception do raise EFxImage.Create(X.Message);
        end;
      finally
        PsdForcePreview := OldForce;
      end;
      try
        if IsPsd then
        begin
          FNotes := PsdLastReasons;
          (* take Photoshop's preview and the group the engine wrapped the
             layers in back out: the document is the file's layers *)
          Pv := nil;
          for I := D.Count - 1 downto 0 do
            if D[I].PsdKind = PsdKindPreview then
            begin
              Pv := D.ExtractObjectAt(I);
              Break;
            end;
          if Pv <> nil then
          begin
            try
              if PsdLastMergedValid then FStored := ObjImage(Pv, HiDocIs16(D));
            finally
              Pv.Free;
            end;
            for I := D.Count - 1 downto 0 do
              if D[I].IsGroup and (D[I].PsdKind = PsdKindContainer) then
              begin
                D.ExtractObjectAt(I).Free;
                Break;
              end;
            for I := 0 to D.Count - 1 do
              if D[I].Depth > 0 then D[I].Depth := D[I].Depth - 1;
            D.NormalizeDepths;
          end
          else if PsdLastMergedValid and (D.Count = 1) then
            FStored := ObjImage(D[0], HiDocIs16(D)); (* no layers: the merged image *)
          D.ActiveIndex := D.Count - 1;
        end;
      except
        D.Free;
        raise;
      end;
      FDoc := D;
    finally
      FxUnlock;
    end;
    FSourceFormat := E;
  finally
    M.Free;
  end;
end;

procedure TFxPsdDocument.NewDocument(AWidth, AHeight: Integer; ABitsPerChannel: Integer);
var
  D: TImgDocument;
begin
  if (AWidth <= 0) or (AHeight <= 0) then raise EFxImage.Create('NewDocument: size must be positive');
  if (ABitsPerChannel <> 8) and (ABitsPerChannel <> 16) then
    raise EFxImage.Create('NewDocument: BitsPerChannel must be 8 or 16');
  Clear;
  D := TImgDocument.Create(AWidth, AHeight, clTransparentPx);
  if ABitsPerChannel = 16 then
  begin
    D.BitDepth := 16;
    D.SyncHi;
  end;
  D[0].Name := 'Layer 1';
  FDoc := D;
  FPlaceholder := True;
  FFileName := '';
end;

procedure TFxPsdDocument.InsertTop(Obj: TObject);
var
  D: TImgDocument;
begin
  D := Doc0(FDoc);
  D.InsertObjectAt(D.Count, TImgObject(Obj));
  if FPlaceholder then
  begin
    D.ExtractObjectAt(0).Free;
    FPlaceholder := False;
  end;
  D.ActiveIndex := D.Count - 1;
end;

function TFxPsdDocument.AddLayer(Img: TFxImage; const AName: string; ALeft, ATop: Integer;
  AOpacity: Byte; const ABlendKey: string; AVisible: Boolean): Integer;
var
  O: TImgObject;
  M: TBlendMode;
begin
  CheckDoc;
  if (Img = nil) or Img.Empty then raise EFxImage.Create('AddLayer: the image is empty');
  M := BlendOfKey(ABlendKey);
  O := TImgObject.Create(AName, Img.Width, Img.Height);
  try
    FxLock;
    try
      SetObjPixels(O, Img, Doc0(FDoc).IsHiBit);
    finally
      FxUnlock;
    end;
    O.Left := ALeft;
    O.Top := ATop;
    O.Opacity := AOpacity;
    O.BlendMode := M;
    O.Visible := AVisible;
    O.Depth := FDepth;
  except
    O.Free;
    raise;
  end;
  InsertTop(O);
  Result := Doc0(FDoc).Count - 1;
end;

procedure TFxPsdDocument.BeginGroup(const AName: string; AOpacity: Byte; const ABlendKey: string);
begin
  CheckDoc;
  BlendOfKey(ABlendKey); (* validates *)
  FGroupNames.Add(AName);
  SetLength(FGroupOpacity, Length(FGroupOpacity) + 1);
  FGroupOpacity[High(FGroupOpacity)] := AOpacity;
  SetLength(FGroupBlend, Length(FGroupBlend) + 1);
  FGroupBlend[High(FGroupBlend)] := ABlendKey;
  Inc(FDepth);
end;

function TFxPsdDocument.EndGroup: Integer;
var
  G: TImgGroup;
  N: Integer;
begin
  CheckDoc;
  if FDepth = 0 then raise EFxImage.Create('EndGroup without BeginGroup');
  Dec(FDepth);
  N := FGroupNames.Count - 1;
  G := TImgGroup.CreateGroup(FGroupNames[N]);
  G.Opacity := FGroupOpacity[N];
  G.BlendMode := BlendOfKey(FGroupBlend[N]);
  G.Depth := FDepth;
  FGroupNames.Delete(N);
  SetLength(FGroupOpacity, N);
  SetLength(FGroupBlend, N);
  InsertTop(G);
  Result := Doc0(FDoc).Count - 1;
end;

procedure TFxPsdDocument.SetLayerMask(Index: Integer; Mask: TFxImage; ALeft, ATop: Integer;
  DefaultValue: Byte);
var
  V: TBytes;
  X, Y: Integer;
  P: TFxPixel8;
  O: TImgObject;
begin
  CheckIndex(Index);
  if (Mask = nil) or Mask.Empty then raise EFxImage.Create('SetLayerMask: the mask is empty');
  O := Doc0(FDoc)[Index];
  V := nil;
  SetLength(V, Mask.Width * Mask.Height);
  for Y := 0 to Mask.Height - 1 do
    for X := 0 to Mask.Width - 1 do
    begin
      P := Mask.GetPixel8(X, Y);
      V[Y * Mask.Width + X] := (P.R * 77 + P.G * 150 + P.B * 29 + 128) shr 8;
    end;
  FxLock;
  try
    O.LayerMask.Free;
    O.LayerMask := MakeLayerMask(V, IntRect(ALeft, ATop, ALeft + Mask.Width, ATop + Mask.Height),
      DefaultValue);
    O.LayerMask.Enabled := True;
    O.LayerMask.Linked := True;
    O.LayerMask.OwnerLeft := O.Left;
    O.LayerMask.OwnerTop := O.Top;
    Doc0(FDoc).Changed;
  finally
    FxUnlock;
  end;
end;

procedure TFxPsdDocument.DeleteLayerMask(Index: Integer);
begin
  CheckIndex(Index);
  FreeAndNil(Doc0(FDoc)[Index].LayerMask);
  Doc0(FDoc).Changed;
end;

procedure TFxPsdDocument.SetLayerPixels(Index: Integer; Img: TFxImage; ALeft, ATop: Integer);
var
  O: TImgObject;
begin
  CheckIndex(Index);
  O := Doc0(FDoc)[Index];
  if O.IsGroup or O.IsAdjustment then raise EFxImage.Create('SetLayerPixels: the layer has no pixels');
  if (Img = nil) or Img.Empty then raise EFxImage.Create('SetLayerPixels: the image is empty');
  FxLock;
  try
    SetObjPixels(O, Img, Doc0(FDoc).IsHiBit);
    O.Left := ALeft;
    O.Top := ATop;
    if O.PsdKind in [PsdKindText, PsdKindSmart, PsdKindFill] then O.PsdKind := PsdKindPixels;
    Doc0(FDoc).Changed;
  finally
    FxUnlock;
  end;
end;

procedure TFxPsdDocument.SetLayerName(Index: Integer; const AName: string);
begin
  CheckIndex(Index);
  Doc0(FDoc)[Index].Name := AName;
end;

procedure TFxPsdDocument.SetLayerVisible(Index: Integer; AVisible: Boolean);
begin
  CheckIndex(Index);
  Doc0(FDoc)[Index].Visible := AVisible;
  Doc0(FDoc).Changed;
end;

procedure TFxPsdDocument.SetLayerOpacity(Index: Integer; AOpacity: Byte);
begin
  CheckIndex(Index);
  Doc0(FDoc)[Index].Opacity := AOpacity;
  Doc0(FDoc).Changed;
end;

procedure TFxPsdDocument.SetLayerFillOpacity(Index: Integer; AFill: Byte);
var
  B: TBlendOptions;
  O: TImgObject;
begin
  CheckIndex(Index);
  O := Doc0(FDoc)[Index];
  if O.IsAdjustment or O.IsGroup then Exit;
  B := GetBlendOptions(O);
  B.Fill := AFill;
  SetBlendOptions(O, B);
  Doc0(FDoc).Changed;
end;

procedure TFxPsdDocument.SetLayerBlendMode(Index: Integer; const ABlendKey: string);
begin
  CheckIndex(Index);
  Doc0(FDoc)[Index].BlendMode := BlendOfKey(ABlendKey);
  Doc0(FDoc).Changed;
end;

procedure TFxPsdDocument.SetLayerClipped(Index: Integer; AClipped: Boolean);
begin
  CheckIndex(Index);
  Doc0(FDoc)[Index].Clipped := AClipped;
  Doc0(FDoc).Changed;
end;

function TFxPsdDocument.GetLayerCount: Integer;
begin
  if FDoc = nil then Result := 0 else Result := Doc0(FDoc).Count;
end;

function TFxPsdDocument.GetWidth: Integer;
begin
  if FDoc = nil then Result := 0 else Result := Doc0(FDoc).Width;
end;

function TFxPsdDocument.GetHeight: Integer;
begin
  if FDoc = nil then Result := 0 else Result := Doc0(FDoc).Height;
end;

function TFxPsdDocument.GetBits: Integer;
begin
  if (FDoc <> nil) and Doc0(FDoc).IsHiBit then Result := 16 else Result := 8;
end;

function TFxPsdDocument.GetIcc: TBytes;
begin
  if FDoc = nil then Result := nil
  else Result := Copy(Doc0(FDoc).IccProfile, 0, Length(Doc0(FDoc).IccProfile));
end;

procedure TFxPsdDocument.SetIcc(const Value: TBytes);
begin
  CheckDoc;
  Doc0(FDoc).IccProfile := Copy(Value, 0, Length(Value));
end;

function TFxPsdDocument.GetDPI: Integer;
begin
  if FDoc = nil then Result := 0 else Result := Doc0(FDoc).DPI;
end;

procedure TFxPsdDocument.SetDPI(Value: Integer);
begin
  CheckDoc;
  Doc0(FDoc).DPI := Value;
end;

function TFxPsdDocument.GetLayer(Index: Integer): TFxLayerInfo;
var
  O: TImgObject;
  D: TImgDocument;
  Fx: TLayerFx;
  I: Integer;
  S: string;
  T: TImgTextObject;
  Sm: TSmartObject;
begin
  CheckIndex(Index);
  D := Doc0(FDoc);
  O := D[Index];
  Result.Index := Index;
  Result.Name := O.Name;
  if O.IsGroup then Result.Kind := lkGroup
  else if O.IsAdjustment then Result.Kind := lkAdjustment
  else if O is TImgTextObject then Result.Kind := lkText
  else if O is TSmartObject then Result.Kind := lkSmartObject
  else
    case O.PsdKind of
      PsdKindText: Result.Kind := lkText;
      PsdKindSmart: Result.Kind := lkSmartObject;
      PsdKindFill: Result.Kind := lkFill;
      PsdKindOther: Result.Kind := lkOther;
    else
      Result.Kind := lkPixels;
    end;
  if O.IsGroup or O.IsAdjustment then
  begin
    Result.Left := 0; Result.Top := 0; Result.Width := 0; Result.Height := 0;
  end
  else
  begin
    Result.Left := O.Left;
    Result.Top := O.Top;
    Result.Width := O.Raster.Width;
    Result.Height := O.Raster.Height;
  end;
  Result.Opacity := O.Opacity;
  Result.FillOpacity := ObjFillOpacity(O);
  Result.BlendMode := BlendModeName(O.BlendMode);
  Result.BlendKey := BlendToPsdKey(O.BlendMode);
  Result.Visible := O.Visible;
  Result.Locked := O.Locked;
  Result.Clipped := O.Clipped;
  Result.Depth := O.Depth;
  Result.Parent := ParentGroup(D, Index);
  Result.HasMask := O.LayerMask <> nil;
  if O.LayerMask <> nil then
  begin
    Result.MaskEnabled := O.LayerMask.Enabled;
    Result.MaskLeft := O.LayerMask.Left;
    Result.MaskTop := O.LayerMask.Top;
    Result.MaskWidth := O.LayerMask.Raster.Width;
    Result.MaskHeight := O.LayerMask.Raster.Height;
    Result.MaskDefault := O.LayerMask.DefaultColor;
  end
  else
  begin
    Result.MaskEnabled := False;
    Result.MaskLeft := 0; Result.MaskTop := 0; Result.MaskWidth := 0; Result.MaskHeight := 0;
    Result.MaskDefault := 255;
  end;
  Result.HasVectorMask := O.VecShape <> nil;
  Result.Text := '';
  if O is TImgTextObject then
  begin
    T := TImgTextObject(O);
    if T.Model <> nil then Result.Text := string(T.Model.Text);
  end;
  Result.SmartFileType := '';
  Result.SmartFileName := '';
  Result.SmartFilters := '';
  if O is TSmartObject then
  begin
    Sm := TSmartObject(O);
    if Sm.Source <> nil then
    begin
      Result.SmartFileType := Sm.Source.FileType;
      Result.SmartFileName := Sm.Source.FileName;
    end;
    S := '';
    for I := 0 to High(Sm.Filters) do
    begin
      if S <> '' then S := S + ', ';
      S := S + Sm.Filters[I].Name;
    end;
    Result.SmartFilters := S;
  end;
  Result.HasEffects := False;
  Result.Effects := '';
  Result.Knockout := ObjKnockout(O);
  if O.LayerFx is TLayerFx then
  begin
    Fx := TLayerFx(O.LayerFx);
    S := '';
    for I := 0 to Fx.Count - 1 do
      if Fx[I].Enabled then
      begin
        if S <> '' then S := S + ', ';
        S := S + FxKindNames[Fx[I].Kind];
      end;
    Result.Effects := S;
    Result.HasEffects := Fx.Master and (S <> '');
  end;
  Result.AdjustmentKind := '';
  if O is TAdjustmentObject then
    Result.AdjustmentKind := AdjustKindNames[TAdjustmentObject(O).Kind];
end;

function TFxPsdDocument.GetLayerImage(Index: Integer): TFxImage;
var
  O: TImgObject;
begin
  CheckIndex(Index);
  O := Doc0(FDoc)[Index];
  if O.IsGroup or O.IsAdjustment or (O.Raster.Width = 0) or (O.Raster.Height = 0) then
    Exit(nil);
  FxLock;
  try
    Doc0(FDoc).SyncHi;
    Result := ObjImage(O, Doc0(FDoc).IsHiBit);
  finally
    FxUnlock;
  end;
  Result.IccProfile := GetIcc;
  Result.DPI := GetDPI;
end;

function TFxPsdDocument.GetLayerMask(Index: Integer): TFxImage;
var
  M: TLayerMask;
  V: TBytes;
  X, Y, W, H: Integer;
  P: TFxPixel8;
begin
  CheckIndex(Index);
  M := Doc0(FDoc)[Index].LayerMask;
  if M = nil then Exit(nil);
  W := M.Raster.Width;
  H := M.Raster.Height;
  V := LayerMaskValues(M, IntRect(M.Left, M.Top, M.Left + W, M.Top + H));
  Result := TFxImage.Create(W, H, 8);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      P.R := V[Y * W + X]; P.G := P.R; P.B := P.R; P.A := 255;
      Result.SetPixel8(X, Y, P);
    end;
end;

function TFxPsdDocument.HasStoredComposite: Boolean;
begin
  Result := FStored <> nil;
end;

function TFxPsdDocument.GetComposite(Source: TFxPsdComposite): TFxImage;
var
  D: TImgDocument;
  R: TRaster;
  R16: TRaster16;
begin
  CheckDoc;
  if (Source = pcStored) or ((Source = pcAuto) and (FStored <> nil) and (FNotes <> '')) then
  begin
    if FStored = nil then Exit(nil);
    Result := FStored.Clone;
    Result.IccProfile := GetIcc;
    Result.DPI := GetDPI;
    Exit;
  end;
  D := Doc0(FDoc);
  FxLock;
  try
    if D.IsHiBit then
    begin
      R16 := HiFlattenDocument(D);
      try
        Result := ImgFromRaster16(R16);
      finally
        R16.Free;
      end;
    end
    else
    begin
      R := FlattenDocument(D);
      try
        Result := ImgFromRaster(R);
      finally
        R.Free;
      end;
    end;
  finally
    FxUnlock;
  end;
  Result.IccProfile := GetIcc;
  Result.DPI := GetDPI;
  Result.SourceFormat := FSourceFormat;
end;

procedure TFxPsdDocument.SaveToStream(Stream: TStream; const Ext: string);
var
  E: string;
  Img: TFxImage;
  M: TMemoryStream;
  O: TFxSaveOptions;
  Icc, Data, Res: TBytes;
begin
  CheckDoc;
  while FDepth > 0 do EndGroup;
  E := FxNormExt(Ext);
  if (E = '.psd') or (E = '.psb') or (E = '.fxp') then
  begin
    M := TMemoryStream.Create;
    FxLock;
    try
      Doc0(FDoc).SyncHi;
      try
        if E = '.psd' then SavePsdToStream(Doc0(FDoc), M)
        else if E = '.psb' then SavePsbToStream(Doc0(FDoc), M)
        else SaveNativeToStream(Doc0(FDoc), M);
      except
        on EFxImage do raise;
        on X: Exception do raise EFxImage.Create(X.Message);
      end;
      Icc := IccProfileToEmbed(Doc0(FDoc));
      if (E = '.psd') and (Length(Icc) > 0) then
      begin
        SetLength(Data, M.Size);
        if M.Size > 0 then Move(M.Memory^, Data[0], M.Size);
        if IccEmbedPsd(Data, Icc, Res) then
        begin
          M.Clear;
          if Length(Res) > 0 then M.WriteBuffer(Res[0], Length(Res));
        end;
      end;
      M.Position := 0;
      Stream.CopyFrom(M, M.Size);
    finally
      FxUnlock;
      M.Free;
    end;
  end
  else
  begin
    Img := GetComposite(pcRendered);
    try
      O := FxDefaultSaveOptions;
      FxSaveImage(Img, Stream, E, O);
    finally
      Img.Free;
    end;
  end;
end;

procedure TFxPsdDocument.SaveToFile(const AFileName: string; const Options: TFxSaveOptions);
var
  FS: TFileStream;
  E: string;
  Img: TFxImage;
begin
  CheckDoc;
  E := FxNormExt(AFileName);
  if (E = '.psd') or (E = '.psb') or (E = '.fxp') then
  begin
    FS := TFileStream.Create(AFileName, fmCreate);
    try
      SaveToStream(FS, E);
    finally
      FS.Free;
    end;
  end
  else
  begin
    while FDepth > 0 do EndGroup;
    Img := GetComposite(pcRendered);
    try
      FxSaveImage(Img, AFileName, Options);
    finally
      Img.Free;
    end;
  end;
end;

procedure TFxPsdDocument.SaveToFile(const AFileName: string);
begin
  SaveToFile(AFileName, FxDefaultSaveOptions);
end;

end.
