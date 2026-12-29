unit ImgSmartObj;

(*
  FMXPaint - smart objects with smart filters.

  A TSmartObject is a pixel object that also keeps what its pixels are made
  of: the embedded source picture (the file bytes, decoded once), where its
  four corners sit in the document (a perspective quad) and an ordered list
  of smart filters, each with its parameters, opacity and blend mode, plus
  an optional filter mask. Render rebuilds the pixels from those:

    source -> transform onto the corners -> each enabled filter in turn
    (mixed over the picture before it with the filter's blend mode and
    opacity) -> the filter mask mixes filtered and unfiltered.

  Until a render the object shows the pixels it was given (Photoshop's for
  a PSD layer): Live says whether Raster is this unit's own render.

  PSD import (PsdSmartImport, called by ImgPsd once the layers are built):
  a layer with a 'SoLd' block whose embedded file ('lnk2' / 'lnk3' / 'lnkD'
  'liFD' records in the document's global blocks) FMXPaint can decode
  becomes a TSmartObject. Its 'filterFX' list is mapped to FMXPaint
  filters (SmartFilterMap). With filters, all of them known and no filter
  mask or warp, the object is rendered here and the render is used when it
  agrees with Photoshop's pixels (the same limits as TestPsdFidelity: mean
  difference under 1.5, under 0.5% of pixels off by more than 8);
  otherwise Photoshop's pixels stay and the reason names the filter. The
  object stays editable either way. The kept PSD blocks are written back
  unchanged while the object is not edited.

  Smart filter list order: FMXPaint lists filters in the order they are
  applied (first = applied first). Photoshop's 'filterFXList' is read as
  top of the panel first, i.e. last applied first, and reversed.

  .fxp chunk 'SMOB' (registered here): u32 version 1, then per smart
  object: u32 object index, u32 length, payload (SmartToBytes). An older
  reader skips the chunk and loads the objects as plain pixels.

  Macro commands (registered here): object.to-smart, object.smart-to-pixels,
  object.smart-filter-add, object.smart-filter-toggle,
  object.smart-filter-move, object.smart-filter-delete,
  object.smart-filter-params, object.smart-filters-enable,
  object.smart-filter-mask-from-selection, object.smart-filter-mask-delete.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTransform, ImgWarp, ImgFilters, ImgMacro;

type
  TSmartParams = array[0..2] of Single;

  TSmartFilter = record
    Name: string;        (* shown in the list: 'Gaussian Blur' *)
    PsClass: string;     (* Photoshop's filter class ('GsnB'), '' when unknown *)
    FilterName: string;  (* the FMXPaint filter ('Gaussian Blur', 'High Pass'), '' = not supported *)
    Params: TSmartParams;
    Enabled: Boolean;
    Opacity: Byte;
    Blend: TBlendMode;
    PsDesc: TBytes;      (* Photoshop's 'filterFX' item, kept as read *)
  end;
  TSmartFilterArray = array of TSmartFilter;

  (* the embedded file, shared between clones (undo) *)
  TSmartSource = class
  private
    FRefs: Integer;
  public
    Data: TBytes;        (* the file as embedded (PNG, JPEG, PSD, ...) *)
    FileType: string;    (* 4 characters: 'png ', 'JPEG', '8BPS', ... *)
    FileName: string;
    Uuid: string;
    Picture: TRaster;    (* decoded; owned *)
    constructor Create;
    destructor Destroy; override;
    function AddRef: TSmartSource;
    procedure Release;
  end;

  TSmartObject = class(TImgObject)
  private
    FSource: TSmartSource;
  public
    Corners: TWarpQuad;        (* document coordinates of the source's TL, TR, BR, BL *)
    Filters: TSmartFilterArray;
    FiltersEnabled: Boolean;
    FilterMask: TLayerMask;    (* owned, nil = none; document coordinates *)
    FilterMaskEnabled: Boolean;
    Live: Boolean;             (* Raster is this unit's render *)
    CanRender: Boolean;        (* False: a warp or other content this unit cannot draw *)
    NoRenderWhy: string;
    RenderLeft, RenderTop: Integer; (* Left / Top right after the last render or import *)
    constructor CreateSmart(const AName: string; ASource: TSmartSource);
    (* a smart object with O's pixels, position and layer properties *)
    constructor CreateFrom(O: TImgObject; ASource: TSmartSource);
    destructor Destroy; override;
    function Clone: TImgObject; override;
    property Source: TSmartSource read FSource;
    (* rebuilds Raster / Left / Top (frees Hi: the document's SyncHi makes
       it again); False when it cannot (CanRender, no picture) *)
    function Render: Boolean;
    (* the render without changing the object; nil when it cannot *)
    function RenderRaster(out ALeft, ATop: Integer): TRaster;
    function FilterCount: Integer;
    (* True when every enabled filter is one FMXPaint draws *)
    function AllFiltersSupported(out Missing: string): Boolean;
  end;

(* ---- the filters ---- *)

(* number of filters smart objects can add (FMXPaint filters with a Photoshop
   counterpart, High Pass included) and their names *)
function SmartFilterChoiceCount: Integer;
function SmartFilterChoice(I: Integer): string;
(* a new filter record with defaults; False if Name is not a choice *)
function SmartFilterNew(const Name: string; out F: TSmartFilter): Boolean;
(* parameter count and names of a supported filter *)
function SmartFilterParamCount(const F: TSmartFilter): Integer;
function SmartFilterParamName(const F: TSmartFilter; I: Integer): string;
procedure SmartFilterParamRange(const F: TSmartFilter; I: Integer; out AMin, AMax: Single);
(* applies one filter (without its opacity / blend) to R in place *)
procedure SmartApplyFilter(const F: TSmartFilter; R: TRaster);

(* ---- document helpers ---- *)

(* makes Doc[Index] a smart object of its own pixels (identity corners);
   returns it (the existing one when already smart), nil if impossible *)
function SmartConvertToSmart(Doc: TImgDocument; Index: Integer): TSmartObject;
(* replaces the smart object Doc[Index] by a plain object with its pixels *)
function SmartConvertToPixels(Doc: TImgDocument; Index: Integer): TImgObject;
(* PNG bytes of R (for sources made in FMXPaint) *)
function SmartEncodePng(R: TRaster): TBytes;
(* decodes a source file; nil when FMXPaint cannot read it *)
function SmartDecodeSource(const Data: TBytes; const FileType: string): TRaster;

(* ---- PSD ---- *)

(* turns the smart object layers of a just-read PSD document into
   TSmartObjects (see the unit comment); adds reasons with PsdAddReason *)
procedure PsdSmartImport(Doc: TImgDocument; var Reasons: string);
(* mean / share-over-8 comparison of two placed rasters (premultiplied) *)
function SmartRastersAgree(A: TRaster; AL, AT: Integer; B: TRaster; BL, BT: Integer;
  out Mean, Pct: Double): Boolean;

(* PSD writing, for a smart object whose kept blocks no longer apply (edited,
   or made in FMXPaint): the 'SoLd' block (soLD, version 4, descriptor with
   Idnt, Trnf, nonAffineTransform, Sz, filterFX). Gives the source a uuid
   when it has none. *)
function SmartPsdLayerBlock(S: TSmartObject): TBytes;
(* the global 'lnk2' / 'lnk3' / 'lnkD' block with the embedded files those
   layers need (ones the kept global blocks do not already hold); False
   when nothing is needed *)
function SmartPsdGlobalBlock(Doc: TImgDocument; out Key: string; out Data: TBytes): Boolean;

(* the descriptor enumeration ('BlnM') of a blend mode, e.g. 'Mltp' *)
function SmartBlendEnum(M: TBlendMode): string;

(* ---- .fxp ---- *)
function SmartToBytes(S: TSmartObject): TBytes;
(* restores the smart data into a new object made from O (O is not freed) *)
function SmartFromBytes(O: TImgObject; const B: TBytes; Ofs, Len: Integer): TSmartObject;

implementation

uses
  ImgFile, ImgPsdLayers, ImgPsdDesc,
  ImgPng, ImgJpegDec; (* sources: PNG and JPEG decoders (PSD comes through ImgFile) *)

type
  TMap = record
    PsClass: string;
    Name: string;      (* FMXPaint filter / own name *)
    Keys: string;      (* Photoshop keys of P0, P1, P2 separated by ',' *)
    Defaults: TSmartParams;
  end;

const
  MapCount = 13;
  Maps: array[0..MapCount - 1] of TMap = (
    (PsClass: 'GsnB'; Name: 'Gaussian Blur'; Keys: 'Rds '; Defaults: (3, 0, 0)),
    (PsClass: 'UnsM'; Name: 'Unsharp Mask'; Keys: 'Rds ,Amnt,Thsh'; Defaults: (2, 100, 0)),
    (PsClass: 'AdNs'; Name: 'Add Noise'; Keys: 'Nose,Mnch'; Defaults: (20, 0, 0)),
    (PsClass: 'MtnB'; Name: 'Motion Blur'; Keys: 'Angl,Dstn'; Defaults: (0, 10, 0)),
    (PsClass: 'Mdn '; Name: 'Median'; Keys: 'Rds '; Defaults: (1, 0, 0)),
    (PsClass: 'HghP'; Name: 'High Pass'; Keys: 'Rds '; Defaults: (10, 0, 0)),
    (PsClass: 'Invr'; Name: 'Invert'; Keys: ''; Defaults: (0, 0, 0)),
    (PsClass: 'boxblur'; Name: 'Box Blur'; Keys: 'Rds '; Defaults: (3, 0, 0)),
    (PsClass: 'FndE'; Name: 'Find Edges'; Keys: ''; Defaults: (0, 0, 0)),
    (PsClass: 'Msc '; Name: 'Mosaic'; Keys: 'ClSz'; Defaults: (8, 0, 0)),
    (PsClass: 'Slrz'; Name: 'Solarize'; Keys: ''; Defaults: (128, 0, 0)),
    (PsClass: 'Embs'; Name: 'Emboss'; Keys: 'Angl,Hght'; Defaults: (135, 3, 0)),
    (PsClass: 'Dspc'; Name: 'Despeckle'; Keys: ''; Defaults: (40, 0, 0)));

  HighPassName = 'High Pass';

function MapIndexByName(const Name: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to MapCount - 1 do
    if SameText(Maps[I].Name, Name) then Exit(I);
end;

function MapIndexByClass(const C: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to MapCount - 1 do
    if Maps[I].PsClass = C then Exit(I);
end;

function KeyOf(const Keys: string; I: Integer): string;
var
  S: string;
  P, N: Integer;
begin
  S := Keys + ',';
  N := 0;
  Result := '';
  while S <> '' do
  begin
    P := Pos(',', S);
    if N = I then Exit(Copy(S, 1, P - 1));
    Delete(S, 1, P);
    Inc(N);
  end;
end;

function KeyCount(const Keys: string): Integer;
var
  I: Integer;
begin
  if Keys = '' then Exit(0);
  Result := 1;
  for I := 1 to Length(Keys) do
    if Keys[I] = ',' then Inc(Result);
end;

(* ====================================================================== *)
(* TSmartSource                                                            *)
(* ====================================================================== *)

constructor TSmartSource.Create;
begin
  inherited Create;
  FRefs := 1;
end;

destructor TSmartSource.Destroy;
begin
  Picture.Free;
  inherited Destroy;
end;

function TSmartSource.AddRef: TSmartSource;
begin
  Inc(FRefs);
  Result := Self;
end;

procedure TSmartSource.Release;
begin
  Dec(FRefs);
  if FRefs <= 0 then Free;
end;

(* ====================================================================== *)
(* TSmartObject                                                            *)
(* ====================================================================== *)

constructor TSmartObject.CreateSmart(const AName: string; ASource: TSmartSource);
var
  W, H: Integer;
begin
  inherited Create(AName, 0, 0);
  FSource := ASource;
  FiltersEnabled := True;
  FilterMaskEnabled := True;
  CanRender := True;
  W := 0;
  H := 0;
  if (FSource <> nil) and (FSource.Picture <> nil) then
  begin
    W := FSource.Picture.Width;
    H := FSource.Picture.Height;
  end;
  Corners := RectQuad(0, 0, W, H);
end;

constructor TSmartObject.CreateFrom(O: TImgObject; ASource: TSmartSource);
begin
  CreateSmart(O.Name, ASource);
  Raster.Assign(O.Raster);
  Left := O.Left;
  Top := O.Top;
  Opacity := O.Opacity;
  Visible := O.Visible;
  Locked := O.Locked;
  BlendMode := O.BlendMode;
  if O.Hi <> nil then Hi := O.Hi.CloneHi;
  CopyLayerProps(O);
  PsdKind := 2;
  RenderLeft := Left;
  RenderTop := Top;
  Corners := RectQuad(Left, Top, Left + Raster.Width, Top + Raster.Height);
end;

destructor TSmartObject.Destroy;
begin
  FilterMask.Free;
  if FSource <> nil then FSource.Release;
  inherited Destroy;
end;

function TSmartObject.Clone: TImgObject;
var
  S: TSmartObject;
  I: Integer;
begin
  if FSource <> nil then S := TSmartObject.CreateFrom(Self, FSource.AddRef)
  else S := TSmartObject.CreateFrom(Self, nil);
  S.Corners := Corners;
  SetLength(S.Filters, Length(Filters));
  for I := 0 to High(Filters) do
  begin
    S.Filters[I] := Filters[I];
    S.Filters[I].PsDesc := Copy(Filters[I].PsDesc);
  end;
  S.FiltersEnabled := FiltersEnabled;
  if FilterMask <> nil then S.FilterMask := TLayerMask(FilterMask.Clone);
  S.FilterMaskEnabled := FilterMaskEnabled;
  S.Live := Live;
  S.CanRender := CanRender;
  S.NoRenderWhy := NoRenderWhy;
  S.RenderLeft := RenderLeft;
  S.RenderTop := RenderTop;
  S.PsdKind := PsdKind;
  Result := S;
end;

function TSmartObject.FilterCount: Integer;
begin
  Result := Length(Filters);
end;

function TSmartObject.AllFiltersSupported(out Missing: string): Boolean;
var
  I: Integer;
begin
  Result := True;
  Missing := '';
  for I := 0 to High(Filters) do
    if Filters[I].Enabled and (Filters[I].FilterName = '') then
    begin
      Result := False;
      if Missing <> '' then Missing := Missing + ', ';
      Missing := Missing + Filters[I].Name;
    end;
end;

(* how far a filter spreads pixels outward *)
function FilterSpread(const F: TSmartFilter): Integer;
var
  N: string;
begin
  N := F.FilterName;
  if SameText(N, 'Gaussian Blur') or SameText(N, 'Unsharp Mask') or SameText(N, HighPassName) then
    Result := Ceil(F.Params[0] * 3) + 1
  else if SameText(N, 'Box Blur') or SameText(N, 'Median') then
    Result := Ceil(F.Params[0]) + 1
  else if SameText(N, 'Motion Blur') then
    Result := Ceil(F.Params[1]) + 1
  else
    Result := 0;
end;

procedure HighPass(R: TRaster; Radius: Single);
var
  B: TRaster;
  I, N: Integer;
  P, Q: PPixel;

  function Hp(S, L: Integer): Byte;
  var
    V: Integer;
  begin
    V := 128 + S - L;
    if V < 0 then V := 0 else if V > 255 then V := 255;
    Hp := V;
  end;

begin
  B := R.Clone;
  try
    GaussianBlurRaster(B, Radius);
    N := R.Width * R.Height;
    if N = 0 then Exit;
    P := R.PixelPtr(0, 0);
    Q := B.PixelPtr(0, 0);
    for I := 0 to N - 1 do
    begin
      if P^.A > 0 then
      begin
        P^.R := Hp(P^.R, Q^.R);
        P^.G := Hp(P^.G, Q^.G);
        P^.B := Hp(P^.B, Q^.B);
      end;
      Inc(P);
      Inc(Q);
    end;
  finally
    B.Free;
  end;
end;

procedure SmartApplyFilter(const F: TSmartFilter; R: TRaster);
var
  Idx: Integer;
begin
  if F.FilterName = '' then Exit;
  if SameText(F.FilterName, HighPassName) then
  begin
    HighPass(R, F.Params[0]);
    Exit;
  end;
  Idx := FindFilter(F.FilterName);
  if Idx < 0 then Exit;
  ApplyFilter(Idx, R, nil, 0, 0, [F.Params[0], F.Params[1], F.Params[2]], clBlackPx);
end;

(* Dst := Before mixed with After by the filter's mode and opacity *)
procedure MixFiltered(Before, After: TRaster; Mode: TBlendMode; Op: Byte);
var
  I, N: Integer;
  P, Q: PPixel;
  D: TPixel;
  A, B: Integer;

  function Lerp(X, Y, T: Integer): Integer;
  begin
    Lerp := X + ((Y - X) * T + 127) div 255;
  end;

begin
  N := After.Width * After.Height;
  if (N = 0) or ((Mode = bmNormal) and (Op = 255)) then Exit;
  P := Before.PixelPtr(0, 0);
  Q := After.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    if Mode = bmNormal then
    begin
      (* premultiplied interpolation: a blur's spread alpha mixes too *)
      A := Lerp(P^.A, Q^.A, Op);
      if A = 0 then D := MakePixel(0, 0, 0, 0)
      else
      begin
        D.A := A;
        B := (Lerp(P^.R * P^.A, Q^.R * Q^.A, Op) + A div 2) div A;
        D.R := Min(255, B);
        B := (Lerp(P^.G * P^.A, Q^.G * Q^.A, Op) + A div 2) div A;
        D.G := Min(255, B);
        B := (Lerp(P^.B * P^.A, Q^.B * Q^.A, Op) + A div 2) div A;
        D.B := Min(255, B);
      end;
    end
    else
    begin
      D := P^;
      BlendPixel(D, Q^, Mode, Op);
    end;
    Q^ := D;
    Inc(P);
    Inc(Q);
  end;
end;

(* Filtered := Plain mixed with Filtered by the mask (document coordinates) *)
procedure ApplyFilterMask(Plain, Filtered: TRaster; L, T: Integer; M: TLayerMask);
var
  X, Y, V, A: Integer;
  P, Q: PPixel;
  D: TPixel;

  function Lerp(X0, Y0, T0: Integer): Integer;
  begin
    Lerp := X0 + ((Y0 - X0) * T0 + 127) div 255;
  end;

begin
  for Y := 0 to Filtered.Height - 1 do
  begin
    P := Plain.PixelPtr(0, Y);
    Q := Filtered.PixelPtr(0, Y);
    for X := 0 to Filtered.Width - 1 do
    begin
      V := M.ValueAt(X + L, Y + T);
      if V < 255 then
      begin
        A := Lerp(P^.A, Q^.A, V);
        if A = 0 then D := MakePixel(0, 0, 0, 0)
        else
        begin
          D.A := A;
          D.R := Min(255, (Lerp(P^.R * P^.A, Q^.R * Q^.A, V) + A div 2) div A);
          D.G := Min(255, (Lerp(P^.G * P^.A, Q^.G * Q^.A, V) + A div 2) div A);
          D.B := Min(255, (Lerp(P^.B * P^.A, Q^.B * Q^.A, V) + A div 2) div A);
        end;
        Q^ := D;
      end;
      Inc(P);
      Inc(Q);
    end;
  end;
end;

function IsPlainPlacement(const Q: TWarpQuad; W, H: Integer): Boolean;
begin
  Result := (Q[0].X = Round(Q[0].X)) and (Q[0].Y = Round(Q[0].Y)) and
    (Q[1].X = Q[0].X + W) and (Q[1].Y = Q[0].Y) and
    (Q[2].X = Q[0].X + W) and (Q[2].Y = Q[0].Y + H) and
    (Q[3].X = Q[0].X) and (Q[3].Y = Q[0].Y + H);
end;

(* the box of the non-transparent pixels *)
function AlphaBounds(R: TRaster): TIntRect;
var
  X, Y: Integer;
  P: PPixel;
begin
  Result := IntRect(R.Width, R.Height, 0, 0);
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if P^.A <> 0 then
      begin
        if X < Result.Left then Result.Left := X;
        if Y < Result.Top then Result.Top := Y;
        if X >= Result.Right then Result.Right := X + 1;
        if Y >= Result.Bottom then Result.Bottom := Y + 1;
      end;
      Inc(P);
    end;
  end;
  if Result.Right <= Result.Left then Result := IntRect(0, 0, 0, 0);
end;

function TSmartObject.RenderRaster(out ALeft, ATop: Integer): TRaster;
var
  Q: TWarpQuad;
  I, DX, DY, Pad: Integer;
  T, Plain, Before: TRaster;
  Any: Boolean;
  B: TIntRect;
begin
  Result := nil;
  ALeft := Left;
  ATop := Top;
  if not CanRender or (FSource = nil) or (FSource.Picture = nil) then Exit;
  (* a move since the last render moves the corners with it *)
  DX := Left - RenderLeft;
  DY := Top - RenderTop;
  Q := Corners;
  for I := 0 to 3 do
  begin
    Q[I].X := Q[I].X + DX;
    Q[I].Y := Q[I].Y + DY;
  end;
  if IsPlainPlacement(Q, FSource.Picture.Width, FSource.Picture.Height) then
  begin
    T := FSource.Picture.Clone;
    ALeft := Round(Q[0].X);
    ATop := Round(Q[0].Y);
  end
  else
    T := PerspectiveWarp(FSource.Picture, 0, 0, Q, rqBilinear, ALeft, ATop);
  Any := False;
  Pad := 0;
  if FiltersEnabled then
    for I := 0 to High(Filters) do
      if Filters[I].Enabled and (Filters[I].FilterName <> '') then
      begin
        Any := True;
        Inc(Pad, FilterSpread(Filters[I]));
      end;
  if not Any then
  begin
    Result := T;
    Exit;
  end;
  Plain := nil;
  try
    if Pad > 0 then
    begin
      Plain := TRaster.Create(T.Width + 2 * Pad, T.Height + 2 * Pad);
      Plain.Clear(MakePixel(0, 0, 0, 0));
      Plain.CopyRect(T, T.BoundsRect, Pad, Pad);
      T.Free;
      T := Plain.Clone;
      Dec(ALeft, Pad);
      Dec(ATop, Pad);
    end
    else
      Plain := T.Clone;
    for I := 0 to High(Filters) do
      if Filters[I].Enabled and (Filters[I].FilterName <> '') then
      begin
        Before := nil;
        if (Filters[I].Blend <> bmNormal) or (Filters[I].Opacity < 255) then Before := T.Clone;
        try
          SmartApplyFilter(Filters[I], T);
          if Before <> nil then MixFiltered(Before, T, Filters[I].Blend, Filters[I].Opacity);
        finally
          Before.Free;
        end;
      end;
    if (FilterMask <> nil) and FilterMaskEnabled then ApplyFilterMask(Plain, T, ALeft, ATop, FilterMask);
  finally
    Plain.Free;
  end;
  if Pad > 0 then
  begin
    B := AlphaBounds(T);
    if (B.Right > B.Left) and ((B.Left > 0) or (B.Top > 0) or (B.Right < T.Width) or (B.Bottom < T.Height)) then
    begin
      T.Crop(B);
      Inc(ALeft, B.Left);
      Inc(ATop, B.Top);
    end;
  end;
  Result := T;
end;

function TSmartObject.Render: Boolean;
var
  R: TRaster;
  L, T, I: Integer;
begin
  R := RenderRaster(L, T);
  Result := R <> nil;
  if not Result then Exit;
  try
    (* the corners now include the move *)
    for I := 0 to 3 do
    begin
      Corners[I].X := Corners[I].X + (Left - RenderLeft);
      Corners[I].Y := Corners[I].Y + (Top - RenderTop);
    end;
    Raster.Assign(R);
  finally
    R.Free;
  end;
  (* a linked layer mask follows a move, not the new bounds of a render *)
  if LayerMask <> nil then LayerMask.SyncToOwner(Self);
  Left := L;
  Top := T;
  if LayerMask <> nil then
  begin
    LayerMask.OwnerLeft := L;
    LayerMask.OwnerTop := T;
  end;
  RenderLeft := L;
  RenderTop := T;
  FreeAndNil(Hi);
  Live := True;
end;

(* ====================================================================== *)
(* filter choices                                                          *)
(* ====================================================================== *)

function SmartFilterChoiceCount: Integer;
begin
  Result := MapCount;
end;

function SmartFilterChoice(I: Integer): string;
begin
  if (I >= 0) and (I < MapCount) then Result := Maps[I].Name else Result := '';
end;

function SmartFilterNew(const Name: string; out F: TSmartFilter): Boolean;
var
  M, Fi, I: Integer;
  D: TFilterParamArray;
begin
  F.Name := Name;
  F.PsClass := '';
  F.FilterName := '';
  F.Params[0] := 0;
  F.Params[1] := 0;
  F.Params[2] := 0;
  F.Enabled := True;
  F.Opacity := 255;
  F.Blend := bmNormal;
  F.PsDesc := nil;
  M := MapIndexByName(Name);
  Result := M >= 0;
  if not Result then Exit;
  F.Name := Maps[M].Name;
  F.PsClass := Maps[M].PsClass;
  F.FilterName := Maps[M].Name;
  F.Params := Maps[M].Defaults;
  Fi := FindFilter(F.FilterName);
  if Fi >= 0 then
  begin
    D := FilterDefaults(Fi);
    for I := 0 to Min(2, High(D)) do F.Params[I] := D[I];
  end;
end;

function SmartFilterParamCount(const F: TSmartFilter): Integer;
var
  Fi: Integer;
begin
  Result := 0;
  if SameText(F.FilterName, HighPassName) then Exit(1);
  Fi := FindFilter(F.FilterName);
  if Fi >= 0 then Result := FilterInfo(Fi).ParamCount;
end;

function SmartFilterParamName(const F: TSmartFilter; I: Integer): string;
var
  Fi: Integer;
begin
  Result := '';
  if SameText(F.FilterName, HighPassName) then
  begin
    if I = 0 then Result := 'Radius';
    Exit;
  end;
  Fi := FindFilter(F.FilterName);
  if (Fi >= 0) and (I >= 0) and (I < FilterInfo(Fi).ParamCount) then Result := FilterInfo(Fi).Params[I].Name;
end;

procedure SmartFilterParamRange(const F: TSmartFilter; I: Integer; out AMin, AMax: Single);
var
  Fi: Integer;
begin
  AMin := 0;
  AMax := 100;
  if SameText(F.FilterName, HighPassName) then
  begin
    AMin := 0.1;
    AMax := 250;
    Exit;
  end;
  Fi := FindFilter(F.FilterName);
  if (Fi >= 0) and (I >= 0) and (I < FilterInfo(Fi).ParamCount) then
  begin
    AMin := FilterInfo(Fi).Params[I].MinValue;
    AMax := FilterInfo(Fi).Params[I].MaxValue;
  end;
end;

(* ====================================================================== *)
(* sources                                                                 *)
(* ====================================================================== *)

function SmartEncodePng(R: TRaster): TBytes;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SaveRasterToStream(R, M, '.png');
    SetLength(Result, M.Size);
    if M.Size > 0 then Move(M.Memory^, Result[0], M.Size);
  finally
    M.Free;
  end;
end;

function SniffExt(const Data: TBytes; const FileType: string): string;
begin
  Result := '';
  if Length(Data) < 8 then Exit;
  if (Data[0] = $89) and (Data[1] = Ord('P')) and (Data[2] = Ord('N')) and (Data[3] = Ord('G')) then
    Result := '.png'
  else if (Data[0] = $FF) and (Data[1] = $D8) then Result := '.jpg'
  else if (Data[0] = Ord('8')) and (Data[1] = Ord('B')) and (Data[2] = Ord('P')) and (Data[3] = Ord('S')) then
  begin
    if (Data[4] = 0) and (Data[5] = 2) then Result := '.psb' else Result := '.psd';
  end
  else if ((Data[0] = Ord('I')) and (Data[1] = Ord('I')) and (Data[2] = 42)) or
    ((Data[0] = Ord('M')) and (Data[1] = Ord('M')) and (Data[3] = 42)) then Result := '.tif'
  else if (Data[0] = Ord('G')) and (Data[1] = Ord('I')) and (Data[2] = Ord('F')) then Result := '.gif'
  else if (Data[0] = Ord('B')) and (Data[1] = Ord('M')) then Result := '.bmp';
end;

function SmartDecodeSource(const Data: TBytes; const FileType: string): TRaster;
var
  Ext: string;
  M: TMemoryStream;
  D: TImgDocument;
begin
  Result := nil;
  Ext := SniffExt(Data, FileType);
  if Ext = '.jpg' then
  begin
    try
      Result := JpegDecodeRaster(Data);
    except
      on E: Exception do
        FreeAndNil(Result);
    end;
    Exit;
  end;
  if (Ext = '') or not CanLoadExt(Ext) then Exit;
  M := TMemoryStream.Create;
  try
    M.WriteBuffer(Data[0], Length(Data));
    M.Position := 0;
    D := nil;
    try
      try
        D := LoadImageFromStream(M, Ext);
        if D <> nil then
        begin
          Result := TRaster.Create(0, 0);
          D.Composite(Result, False);
        end;
      except
        on E: Exception do
          FreeAndNil(Result);
      end;
    finally
      D.Free;
    end;
  finally
    M.Free;
  end;
end;

(* ====================================================================== *)
(* conversions                                                             *)
(* ====================================================================== *)

function SmartConvertToSmart(Doc: TImgDocument; Index: Integer): TSmartObject;
var
  O: TImgObject;
  Src: TSmartSource;
begin
  Result := nil;
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  O := Doc[Index];
  if O is TSmartObject then Exit(TSmartObject(O));
  if O.IsGroup or O.IsAdjustment or (O is TLayerMask) then Exit;
  if (O.Raster.Width = 0) or (O.Raster.Height = 0) then Exit;
  Src := TSmartSource.Create;
  Src.Picture := O.Raster.Clone;
  Src.Data := SmartEncodePng(O.Raster);
  Src.FileType := 'png ';
  Src.FileName := O.Name + '.png';
  Result := TSmartObject.CreateFrom(O, Src);
  Result.PsdKeep := nil; (* the PSD blocks described other pixels *)
  Result.Live := True;
  Doc.ReplaceObject(Index, Result);
end;

function SmartConvertToPixels(Doc: TImgDocument; Index: Integer): TImgObject;
var
  O: TImgObject;
  S: TSmartObject;
begin
  Result := nil;
  if (Index < 0) or (Index >= Doc.Count) then Exit;
  O := Doc[Index];
  if not (O is TSmartObject) then Exit;
  S := TSmartObject(O);
  Result := TImgObject.Create(S.Name, 0, 0);
  Result.Raster.Assign(S.Raster);
  Result.Left := S.Left;
  Result.Top := S.Top;
  Result.Opacity := S.Opacity;
  Result.Visible := S.Visible;
  Result.Locked := S.Locked;
  Result.BlendMode := S.BlendMode;
  if S.Hi <> nil then Result.Hi := S.Hi.CloneHi;
  Result.CopyLayerProps(S);
  Result.PsdKind := 0;
  Result.PsdKeep := nil;
  Doc.ReplaceObject(Index, Result);
end;

(* ====================================================================== *)
(* PSD                                                                     *)
(* ====================================================================== *)

function SmartRastersAgree(A: TRaster; AL, AT: Integer; B: TRaster; BL, BT: Integer;
  out Mean, Pct: Double): Boolean;
var
  R: TIntRect;
  X, Y, D, M, N, Over, C: Integer;
  PA, PB: TPixel;
  Sum: Double;
  Z: TPixel;

  function Pm(V, Al: Integer): Integer;
  begin
    Pm := (V * Al + 127) div 255;
  end;

begin
  Z := MakePixel(0, 0, 0, 0);
  R.Left := Min(AL, BL);
  R.Top := Min(AT, BT);
  R.Right := Max(AL + A.Width, BL + B.Width);
  R.Bottom := Max(AT + A.Height, BT + B.Height);
  N := 0;
  Over := 0;
  Sum := 0;
  for Y := R.Top to R.Bottom - 1 do
    for X := R.Left to R.Right - 1 do
    begin
      if (X - AL >= 0) and (Y - AT >= 0) and (X - AL < A.Width) and (Y - AT < A.Height) then
        PA := A[X - AL, Y - AT]
      else PA := Z;
      if (X - BL >= 0) and (Y - BT >= 0) and (X - BL < B.Width) and (Y - BT < B.Height) then
        PB := B[X - BL, Y - BT]
      else PB := Z;
      if (PA.A = 0) and (PB.A = 0) then Continue;
      M := Abs(PA.A - PB.A);
      D := Abs(Pm(PA.R, PA.A) - Pm(PB.R, PB.A));
      if D > M then M := D;
      D := Abs(Pm(PA.G, PA.A) - Pm(PB.G, PB.A));
      if D > M then M := D;
      D := Abs(Pm(PA.B, PA.A) - Pm(PB.B, PB.A));
      if D > M then M := D;
      Inc(N);
      Sum := Sum + M;
      if M > 8 then Inc(Over);
    end;
  C := Max(1, N);
  Mean := Sum / C;
  Pct := 100 * Over / C;
  Result := (Mean < 1.5) and (Pct < 0.5);
end;

function ReadUni(const D: TBytes; var P: Integer; E: Integer; out S: string): Boolean;
var
  N, I: Integer;
  U: UnicodeString;
begin
  Result := False;
  S := '';
  if P + 4 > E then Exit;
  N := Integer(PdU32(D, P));
  Inc(P, 4);
  if (N < 0) or (P + 2 * N > E) then Exit;
  SetLength(U, N);
  for I := 1 to N do U[I] := WideChar(PdU16(D, P + 2 * (I - 1)));
  Inc(P, 2 * N);
  while (Length(U) > 0) and (U[Length(U)] = #0) do SetLength(U, Length(U) - 1);
{$IFDEF FPC}
  S := string(UTF8Encode(U));
{$ELSE}
  S := U;
{$ENDIF}
  Result := True;
end;

function U64At(const D: TBytes; P: Integer): Int64;
begin
  Result := (Int64(PdU32(D, P)) shl 32) or Int64(PdU32(D, P + 4));
end;

(* finds the embedded file with that uuid in the global linked-layer blocks *)
function FindLinked(const G: TBytes; const Uuid: string; out Src: TSmartSource): Boolean;
var
  K, Ofs, Len, P, E, RecEnd, N, Used, J: Integer;
  RecLen, DataLen: Int64;
  Sig, Key, Kind, U, FName, FType: string;
  Desc: TPsdDescNode;
begin
  Result := False;
  Src := nil;
  K := 0;
  while PsdKeepBlock(G, K, Sig, Key, Ofs, Len) do
  begin
    Inc(K);
    if (Key <> 'lnk2') and (Key <> 'lnk3') and (Key <> 'lnkD') then Continue;
    P := Ofs;
    E := Ofs + Len;
    while P + 8 <= E do
    begin
      RecLen := U64At(G, P);
      Inc(P, 8);
      if (RecLen <= 0) or (RecLen > E - P) then Break;
      RecEnd := P + Integer(RecLen);
      if P + 9 <= RecEnd then
      begin
        Kind := PdKey(G, P);
        Inc(P, 8); (* type, version *)
        N := G[P];
        Inc(P);
        if P + N <= RecEnd then
        begin
          (* a Pascal string of single-byte characters *)
          U := '';
          for J := 0 to N - 1 do U := U + Chr(G[P + J]);
          Inc(P, N);
          if (U = Uuid) and (Kind = 'liFD') and ReadUni(G, P, RecEnd, FName) and (P + 4 + 4 + 8 + 1 <= RecEnd) then
          begin
            FType := PdKey(G, P);
            Inc(P, 8); (* type, creator *)
            DataLen := U64At(G, P);
            Inc(P, 8);
            if G[P] <> 0 then
            begin
              Inc(P);
              (* the open-file descriptor: version, descriptor *)
              Desc := nil;
              if P + 4 <= RecEnd then Desc := PsdDescParse(G, P + 4, RecEnd - P - 4, Used);
              if Desc = nil then Exit;
              Desc.Free;
              Inc(P, 4 + Used);
            end
            else
              Inc(P);
            if (DataLen > 0) and (DataLen <= RecEnd - P) then
            begin
              Src := TSmartSource.Create;
              Src.Data := Copy(G, P, Integer(DataLen));
              Src.FileType := FType;
              Src.FileName := FName;
              Src.Uuid := U;
              Result := True;
              Exit;
            end;
            Exit;
          end;
        end;
      end;
      P := RecEnd;
      while (P - Ofs) mod 4 <> 0 do Inc(P);
    end;
  end;
end;

function QuadFrom(L: TPsdDescNode; out Q: TWarpQuad): Boolean;
var
  I: Integer;
begin
  Result := (L <> nil) and (L.Typ = 'VlLs') and (L.Count = 8);
  if not Result then Exit;
  for I := 0 to 7 do
    if (L[I].Typ <> 'doub') and (L[I].Typ <> 'UntF') then Exit(False);
  for I := 0 to 3 do
  begin
    Q[I].X := L[I * 2].DblVal;
    Q[I].Y := L[I * 2 + 1].DblVal;
  end;
end;

function DescNum(N: TPsdDescNode; const Key: string; Def: Double): Double;
var
  C: TPsdDescNode;
begin
  Result := Def;
  if N = nil then Exit;
  C := N.Find(Key);
  if C = nil then Exit;
  if (C.Typ = 'UntF') or (C.Typ = 'doub') then Result := C.DblVal
  else if (C.Typ = 'long') or (C.Typ = 'comp') or (C.Typ = 'bool') then Result := C.IntVal;
end;

(* the 'BlnM' enumeration of descriptors *)
function BlendFromEnum(const E: string): TBlendMode;
begin
  if E = 'Mltp' then Result := bmMultiply
  else if E = 'Scrn' then Result := bmScreen
  else if E = 'Ovrl' then Result := bmOverlay
  else if E = 'Drkn' then Result := bmDarken
  else if E = 'Lghn' then Result := bmLighten
  else if E = 'Dfrn' then Result := bmDifference
  else if E = 'linearDodge' then Result := bmAdd
  else if E = 'blendSubtraction' then Result := bmSubtract
  else if E = 'CDdg' then Result := bmColorDodge
  else if E = 'CBrn' then Result := bmColorBurn
  else if E = 'SftL' then Result := bmSoftLight
  else if E = 'HrdL' then Result := bmHardLight
  else if E = 'vividLight' then Result := bmVividLight
  else if E = 'linearLight' then Result := bmLinearLight
  else if E = 'pinLight' then Result := bmPinLight
  else if E = 'hardMix' then Result := bmHardMix
  else if E = 'Xclu' then Result := bmExclusion
  else if E = 'blendDivide' then Result := bmDivide
  else if E = 'linearBurn' then Result := bmLinearBurn
  else if E = 'darkerColor' then Result := bmDarkerColor
  else if E = 'lighterColor' then Result := bmLighterColor
  else if E = 'H   ' then Result := bmHue
  else if E = 'Strt' then Result := bmSaturation
  else if E = 'Clr ' then Result := bmColor
  else if E = 'Lmns' then Result := bmLuminosity
  else if E = 'Dslv' then Result := bmDissolve
  else Result := bmNormal;
end;

function SmartBlendEnum(M: TBlendMode): string;
const
  E: array[TBlendMode] of string = ('Nrml', 'Mltp', 'Scrn', 'Ovrl', 'Drkn', 'Lghn',
    'Dfrn', 'linearDodge', 'blendSubtraction', 'CDdg', 'CBrn', 'SftL', 'HrdL',
    'vividLight', 'linearLight', 'pinLight', 'hardMix', 'Xclu', 'blendDivide',
    'linearBurn', 'darkerColor', 'lighterColor', 'H   ', 'Strt', 'Clr ', 'Lmns',
    'Dslv', 'Nrml');
begin
  Result := E[M];
end;

(* one Photoshop 'filterFX' item to a filter record *)
function FilterFromDesc(N: TPsdDescNode; const Raw: TBytes): TSmartFilter;
var
  F, B: TPsdDescNode;
  M, I: Integer;
  Cls, Md: string;
begin
  F := N.Find('Fltr');
  Cls := '';
  if F <> nil then Cls := F.ClassId;
  Result.Name := N.GetStr('Nm  ', '');
  while (Length(Result.Name) > 0) and ((Result.Name[Length(Result.Name)] = '.') or
    (Result.Name[Length(Result.Name)] = #0)) do
    SetLength(Result.Name, Length(Result.Name) - 1);
  Result.PsClass := Cls;
  Result.FilterName := '';
  Result.Params[0] := 0;
  Result.Params[1] := 0;
  Result.Params[2] := 0;
  Result.Enabled := N.GetBool('enab', True);
  Result.Opacity := 255;
  Result.Blend := bmNormal;
  Result.PsDesc := Raw;
  B := N.Find('blendOptions');
  if B <> nil then
  begin
    Result.Opacity := EnsureRange(Round(DescNum(B, 'Opct', 100) * 2.55), 0, 255);
    Md := B.GetEnum('Md  ', 'Nrml');
    Result.Blend := BlendFromEnum(Md);
  end;
  M := MapIndexByClass(Cls);
  if Result.Name = '' then
  begin
    if M >= 0 then Result.Name := Maps[M].Name else Result.Name := Trim(Cls);
  end;
  if M < 0 then Exit;
  Result.FilterName := Maps[M].Name;
  Result.Params := Maps[M].Defaults;
  for I := 0 to KeyCount(Maps[M].Keys) - 1 do
    Result.Params[I] := DescNum(F, KeyOf(Maps[M].Keys, I), Result.Params[I]);
  (* Add Noise: Photoshop's 'Nose' is the amount in percent; 'Mnch' bool *)
end;

(* the descriptor of a 'SoLd' block in O's kept blocks; nil when none *)
function SoLdDesc(O: TImgObject): TPsdDescNode;
var
  K, Ofs, Len, Used: Integer;
  Sig, Key: string;
begin
  Result := nil;
  K := 0;
  while PsdKeepBlock(O.PsdKeep, K, Sig, Key, Ofs, Len) do
  begin
    Inc(K);
    if (Key = 'SoLd') or (Key = 'SoLE') then
    begin
      if (Len < 16) or (PdKey(O.PsdKeep, Ofs) <> 'soLD') then Continue;
      Result := PsdDescParse(O.PsdKeep, Ofs + 12, Len - 12, Used);
      if Result <> nil then Exit;
    end;
  end;
end;

function HasRawFilterFX(O: TImgObject): Boolean;
var
  K, Ofs, Len: Integer;
  Sig, Key: string;
begin
  Result := False;
  K := 0;
  while PsdKeepBlock(O.PsdKeep, K, Sig, Key, Ofs, Len) do
  begin
    Inc(K);
    if ((Key = 'SoLd') or (Key = 'PlLd') or (Key = 'SoLE')) and
      (PsdDescFind(O.PsdKeep, Ofs, Len, 'filterFX', 'Objc') >= 0) then Exit(True);
  end;
end;

procedure PsdSmartImport(Doc: TImgDocument; var Reasons: string);
var
  I, J, N: Integer;
  O: TImgObject;
  D, FX, L, Wp: TPsdDescNode;
  Src: TSmartSource;
  S: TSmartObject;
  Q: TWarpQuad;
  Missing, Why, Uuid: string;
  R: TRaster;
  RL, RT: Integer;
  Mean, Pct: Double;
  HasFilters, MaskOn: Boolean;
  Raw: TBytes;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    if (O.PsdKind <> 2) or (O is TSmartObject) or O.IsGroup or O.IsAdjustment then Continue;
    D := SoLdDesc(O);
    if D = nil then
    begin
      if HasRawFilterFX(O) then PsdAddReason(Reasons, 'smart filters');
      Continue;
    end;
    try
      FX := D.Find('filterFX');
      HasFilters := FX <> nil;
      Uuid := D.GetStr('Idnt', '');
      while (Length(Uuid) > 0) and (Uuid[Length(Uuid)] = #0) do SetLength(Uuid, Length(Uuid) - 1);
      if not FindLinked(Doc.PsdGlobalKeep, Uuid, Src) then
      begin
        if HasFilters then PsdAddReason(Reasons, 'smart filters (the embedded file is linked or missing)');
        Continue;
      end;
      Src.Picture := SmartDecodeSource(Src.Data, Src.FileType);
      if Src.Picture = nil then
      begin
        if HasFilters then
          PsdAddReason(Reasons, 'smart filters (the embedded ' + Trim(Src.FileType) + ' file is not readable here)');
        Src.Release;
        Continue;
      end;
      S := TSmartObject.CreateFrom(O, Src);
      if QuadFrom(D.Find('nonAffineTransform'), Q) or QuadFrom(D.Find('Trnf'), Q) then S.Corners := Q;
      Wp := D.Find('warp');
      if (Wp <> nil) and (Wp.GetEnum('warpStyle', 'warpNone') <> 'warpNone') then
      begin
        S.CanRender := False;
        S.NoRenderWhy := 'a warp';
      end;
      MaskOn := False;
      if FX <> nil then
      begin
        S.FiltersEnabled := FX.GetBool('enab', True);
        MaskOn := FX.GetBool('filterMaskEnable', False);
        L := FX.Find('filterFXList');
        if (L = nil) and (FX.Typ = 'VlLs') then L := FX;
        if L <> nil then
        begin
          N := 0;
          for J := L.Count - 1 downto 0 do
            if L[J].Typ = 'Objc' then
            begin
              Raw := PsdDescWrite(L[J]);
              SetLength(S.Filters, N + 1);
              S.Filters[N] := FilterFromDesc(L[J], Raw);
              Inc(N);
            end;
        end;
      end;
      Doc.ReplaceObject(I, S);
      if not HasFilters then
      begin
        (* no filters: Photoshop's pixels stay; check that the source on
           its corners gives them, or editing would change the picture *)
        if S.CanRender then
        begin
          R := S.RenderRaster(RL, RT);
          try
            if (R = nil) or not SmartRastersAgree(R, RL, RT, S.Raster, S.Left, S.Top, Mean, Pct) then
            begin
              S.CanRender := False;
              S.NoRenderWhy := 'an embedded file this program draws differently';
            end;
          finally
            R.Free;
          end;
        end;
        Continue;
      end;
      (* decide between the render and Photoshop's pixels *)
      Why := '';
      if not S.CanRender then Why := 'smart object with ' + S.NoRenderWhy
      else if not S.AllFiltersSupported(Missing) then Why := 'smart filter ' + Missing
      else if MaskOn then Why := 'smart filter mask (its pixels are not read)';
      if Why = '' then
      begin
        R := S.RenderRaster(RL, RT);
        try
          if (R <> nil) and SmartRastersAgree(R, RL, RT, S.Raster, S.Left, S.Top, Mean, Pct) then
          begin
            S.Raster.Assign(R);
            S.Left := RL;
            S.Top := RT;
            S.RenderLeft := RL;
            S.RenderTop := RT;
            FreeAndNil(S.Hi);
            if Doc.IsHiBit then
            begin
              S.Hi := HiRasterClass.Create(S.Raster.Width, S.Raster.Height);
              S.Hi.FromRaster(S.Raster);
            end;
            S.Live := True;
            PsdKeepSeal(S);
          end
          else
          begin
            Missing := '';
            for J := 0 to High(S.Filters) do
              if S.Filters[J].Enabled then
              begin
                if Missing <> '' then Missing := Missing + ', ';
                Missing := Missing + S.Filters[J].Name;
              end;
            Why := 'smart filter ' + Missing + ' computed differently';
          end;
        finally
          R.Free;
        end;
      end;
      if Why <> '' then PsdAddReason(Reasons, Why);
    finally
      D.Free;
    end;
  end;
end;


(* ---- PSD writing ---- *)

var
  GUuidCounter: Integer = 0;

function DataHash(const D: TBytes): Cardinal;
var
  I: Integer;
begin
  Result := 2166136261;
  for I := 0 to High(D) do Result := (Result xor D[I]) * 16777619;
end;

procedure EnsureUuid(Src: TSmartSource);
var
  H: Cardinal;
begin
  if Src.Uuid <> '' then Exit;
  Inc(GUuidCounter);
  H := DataHash(Src.Data);
  Src.Uuid := LowerCase(Format('%.8x-%.4x-4%.3x-8%.3x-%.12x',
    [H, (GUuidCounter * 7919) and $FFFF, Length(Src.Data) and $FFF, GUuidCounter and $FFF,
     Int64(H) * 2654435761 and $FFFFFFFFFFFF]));
end;

function NewList(const Key: string): TPsdDescNode;
begin
  Result := TPsdDescNode.Create(Key, 'VlLs');
end;

procedure AddDoub(L: TPsdDescNode; V: Double);
var
  N: TPsdDescNode;
begin
  N := TPsdDescNode.Create('', 'doub');
  N.DblVal := V;
  L.Add(N);
end;

function QuadList(const Key: string; const Q: TWarpQuad): TPsdDescNode;
var
  I: Integer;
begin
  Result := NewList(Key);
  for I := 0 to 3 do
  begin
    AddDoub(Result, Q[I].X);
    AddDoub(Result, Q[I].Y);
  end;
end;

function ClassAsLong(const C: string): Integer;
var
  I: Integer;
  V: Cardinal;
begin
  V := 0;
  if Length(C) = 4 then
    for I := 1 to 4 do V := (V shl 8) or (Ord(C[I]) and $FF);
  Result := Integer(V);
end;

(* the 'Fltr' object of a supported filter *)
procedure AddFilterParams(Item: TPsdDescNode; const F: TSmartFilter);
var
  M, I: Integer;
  O: TPsdDescNode;
  K: string;
  V: Single;
begin
  M := MapIndexByName(F.FilterName);
  if M < 0 then Exit;
  O := Item.AddObj('Fltr', Maps[M].PsClass);
  for I := 0 to KeyCount(Maps[M].Keys) - 1 do
  begin
    K := KeyOf(Maps[M].Keys, I);
    V := F.Params[I];
    if (K = 'Rds ') or (K = 'Dstn') or (K = 'ClSz') then O.SetUnit(K, '#Pxl', V)
    else if (K = 'Amnt') or (K = 'Nose') then O.SetUnit(K, '#Prc', V)
    else if K = 'Mnch' then O.SetBool(K, V >= 0.5)
    else O.SetInt(K, Round(V));
  end;
end;

function FilterItem(const F: TSmartFilter): TPsdDescNode;
var
  B: TPsdDescNode;
  Used: Integer;
begin
  (* a filter FMXPaint does not draw goes back as Photoshop wrote it *)
  if (F.FilterName = '') and (Length(F.PsDesc) > 0) then
  begin
    Result := PsdDescParse(F.PsDesc, 0, Length(F.PsDesc), Used);
    if Result <> nil then
    begin
      Result.Key := '';
      Result.SetBool('enab', F.Enabled);
      Exit;
    end;
  end;
  Result := PsdDescNew('filterFX');
  Result.SetStr('Nm  ', F.Name + '...');
  B := Result.AddObj('blendOptions', 'blendOptions');
  B.SetUnit('Opct', '#Prc', F.Opacity * 100 / 255);
  B.SetEnum('Md  ', 'BlnM', SmartBlendEnum(F.Blend));
  Result.SetBool('enab', F.Enabled);
  Result.SetBool('hasoptions', SmartFilterParamCount(F) > 0);
  AddFilterParams(Result, F);
  if F.PsClass <> '' then Result.SetInt('filterID', ClassAsLong(F.PsClass));
end;

function SmartPsdLayerBlock(S: TSmartObject): TBytes;
var
  D, FX, L, Sz, W: TPsdDescNode;
  O: TPdOut;
  I, PW, PH: Integer;
  Q: TWarpQuad;
  Body: TBytes;
begin
  Result := nil;
  if (S.Source = nil) or (Length(S.Source.Data) = 0) then Exit;
  EnsureUuid(S.Source);
  PW := 0;
  PH := 0;
  if S.Source.Picture <> nil then
  begin
    PW := S.Source.Picture.Width;
    PH := S.Source.Picture.Height;
  end;
  (* the corners after a move that was not rendered yet *)
  Q := S.Corners;
  for I := 0 to 3 do
  begin
    Q[I].X := Q[I].X + (S.Left - S.RenderLeft);
    Q[I].Y := Q[I].Y + (S.Top - S.RenderTop);
  end;
  D := PsdDescNew('null');
  try
    D.SetStr('Idnt', S.Source.Uuid);
    D.SetStr('placed', S.Source.Uuid);
    D.SetInt('PgNm', 1);
    D.SetInt('totalPages', 1);
    D.SetInt('Annt', 16);
    D.SetInt('Type', 2);
    D.Add(QuadList('Trnf', Q));
    D.Add(QuadList('nonAffineTransform', Q));
    W := D.AddObj('warp', 'warp');
    W.SetEnum('warpStyle', 'warpStyle', 'warpNone');
    W.SetDbl('warpValue', 0);
    W.SetDbl('warpPerspective', 0);
    W.SetDbl('warpPerspectiveOther', 0);
    W.SetEnum('warpRotate', 'Ornt', 'Hrzn');
    Sz := D.AddObj('Sz  ', 'Pnt ');
    Sz.SetDbl('Wdth', PW);
    Sz.SetDbl('Hght', PH);
    D.SetUnit('Rslt', '#Rsl', 72);
    if Length(S.Filters) > 0 then
    begin
      FX := D.AddObj('filterFX', 'filterFXStyle');
      FX.SetBool('enab', S.FiltersEnabled);
      FX.SetBool('validAtPosition', True);
      (* the filter mask's pixels are not written *)
      FX.SetBool('filterMaskEnable', False);
      FX.SetBool('filterMaskLinked', True);
      FX.SetBool('filterMaskExtendWithWhite', True);
      L := NewList('filterFXList');
      FX.Add(L);
      (* Photoshop lists the last applied filter first *)
      for I := High(S.Filters) downto 0 do L.Add(FilterItem(S.Filters[I]));
    end;
    Body := PsdDescWrite(D);
  finally
    D.Free;
  end;
  O.B := nil;
  O.N := 0;
  PdWKey(O, 'soLD');
  PdW32(O, 4);
  PdW32(O, 16);
  PdWBytes(O, Body);
  while O.N mod 4 <> 0 do PdW8(O, 0);
  Result := PdDone(O);
end;

(* uuids of the embedded files in the kept global blocks *)
function KeptHasUuid(const G: TBytes; const Uuid: string): Boolean;
var
  Src: TSmartSource;
begin
  Result := FindLinked(G, Uuid, Src);
  if Src <> nil then Src.Free;
end;

function SmartPsdGlobalBlock(Doc: TImgDocument; out Key: string; out Data: TBytes): Boolean;
var
  I, J, Start, N: Integer;
  S: TSmartObject;
  O: TPdOut;
  Done: array of string;
  Dup: Boolean;
  Name: string;
  U: UnicodeString;
  Rec: TBytes;
  R: TPdOut;
begin
  Result := False;
  Key := '';
  Data := nil;
  O.B := nil;
  O.N := 0;
  Done := nil;
  for I := 0 to Doc.Count - 1 do
  begin
    if not (Doc[I] is TSmartObject) then Continue;
    S := TSmartObject(Doc[I]);
    if PsdKeepValid(S) or (S.Source = nil) or (Length(S.Source.Data) = 0) then Continue;
    EnsureUuid(S.Source);
    if KeptHasUuid(Doc.PsdGlobalKeep, S.Source.Uuid) then Continue;
    Dup := False;
    for J := 0 to High(Done) do
      if Done[J] = S.Source.Uuid then Dup := True;
    if Dup then Continue;
    SetLength(Done, Length(Done) + 1);
    Done[High(Done)] := S.Source.Uuid;
    (* one 'liFD' record, version 7 *)
    R.B := nil;
    R.N := 0;
    PdWKey(R, 'liFD');
    PdW32(R, 7);
    PdW8(R, Length(S.Source.Uuid));
    for J := 1 to Length(S.Source.Uuid) do PdW8(R, Ord(S.Source.Uuid[J]));
    Name := S.Source.FileName;
    if Name = '' then Name := S.Name + '.png';
{$IFDEF FPC}
    U := UTF8Decode(Name);
{$ELSE}
    U := Name;
{$ENDIF}
    PdW32(R, Length(U));
    for J := 1 to Length(U) do PdW16(R, Ord(U[J]));
    if Length(S.Source.FileType) = 4 then PdWKey(R, S.Source.FileType) else PdWKey(R, 'png ');
    PdWKey(R, '8BIM');
    PdW64(R, Length(S.Source.Data));
    PdW8(R, 0); (* no open-file descriptor *)
    PdWBytes(R, S.Source.Data);
    PdW32(R, 0); (* child document id: empty *)
    PdWF64(R, 0); (* modification time *)
    PdW8(R, 0); (* not locked *)
    Rec := PdDone(R);
    Start := O.N;
    PdW64(O, Length(Rec));
    PdWBytes(O, Rec);
    while (O.N - Start) mod 4 <> 0 do PdW8(O, 0);
  end;
  if O.N = 0 then Exit;
  Data := PdDone(O);
  (* a key the kept blocks do not use already *)
  N := 0;
  Key := 'lnk2';
  while PsdKeepHas(Doc.PsdGlobalKeep, Key) and (N < 2) do
  begin
    Inc(N);
    if N = 1 then Key := 'lnk3' else Key := 'lnkD';
  end;
  Result := True;
end;

(* ====================================================================== *)
(* .fxp                                                                    *)
(* ====================================================================== *)

type
  TLeOut = record
    B: TBytes;
    N: Integer;
  end;

procedure LeW(var O: TLeOut; const V; Size: Integer);
begin
  if O.N + Size > Length(O.B) then SetLength(O.B, (O.N + Size) * 2 + 64);
  if Size > 0 then Move(V, O.B[O.N], Size);
  Inc(O.N, Size);
end;

procedure LeU8(var O: TLeOut; V: Byte);
begin
  LeW(O, V, 1);
end;

procedure LeI32(var O: TLeOut; V: Integer);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  LeW(O, B, 4);
end;

procedure LeF32(var O: TLeOut; V: Single);
var
  C: Cardinal;
begin
  Move(V, C, 4);
  LeI32(O, Integer(C));
end;

procedure LeBytes(var O: TLeOut; const D: TBytes);
begin
  LeI32(O, Length(D));
  if Length(D) > 0 then LeW(O, D[0], Length(D));
end;

procedure LeStr(var O: TLeOut; const S: string);
var
  U: UTF8String;
  B: TBytes;
begin
{$IFDEF FPC}
  U := UTF8String(S);
{$ELSE}
  U := UTF8Encode(S);
{$ENDIF}
  SetLength(B, Length(U));
  if Length(U) > 0 then Move(U[1], B[0], Length(U));
  LeBytes(O, B);
end;

type
  TLeIn = record
    P, E: Integer;
    Ok: Boolean;
  end;

function RdI32(const B: TBytes; var R: TLeIn): Integer;
begin
  Result := 0;
  if not R.Ok or (R.P + 4 > R.E) then
  begin
    R.Ok := False;
    Exit;
  end;
  Result := Integer(Cardinal(B[R.P]) or (Cardinal(B[R.P + 1]) shl 8) or
    (Cardinal(B[R.P + 2]) shl 16) or (Cardinal(B[R.P + 3]) shl 24));
  Inc(R.P, 4);
end;

function RdU8(const B: TBytes; var R: TLeIn): Byte;
begin
  Result := 0;
  if not R.Ok or (R.P + 1 > R.E) then
  begin
    R.Ok := False;
    Exit;
  end;
  Result := B[R.P];
  Inc(R.P);
end;

function RdF32(const B: TBytes; var R: TLeIn): Single;
var
  C: Cardinal;
begin
  C := Cardinal(RdI32(B, R));
  Move(C, Result, 4);
end;

function RdBytes(const B: TBytes; var R: TLeIn): TBytes;
var
  N: Integer;
begin
  Result := nil;
  N := RdI32(B, R);
  if not R.Ok or (N < 0) or (N > R.E - R.P) then
  begin
    R.Ok := False;
    Exit;
  end;
  Result := Copy(B, R.P, N);
  Inc(R.P, N);
end;

function RdStr(const B: TBytes; var R: TLeIn): string;
var
  D: TBytes;
  U: UTF8String;
begin
  D := RdBytes(B, R);
  SetLength(U, Length(D));
  if Length(D) > 0 then Move(D[0], U[1], Length(D));
{$IFDEF FPC}
  Result := string(U);
{$ELSE}
  Result := UTF8ToString(U);
{$ENDIF}
end;

const
  SmobVersion = 1;

function SmartToBytes(S: TSmartObject): TBytes;
var
  O: TLeOut;
  I, X, Y: Integer;
  F: TSmartFilter;
  Flags: Integer;
  M: TLayerMask;
begin
  O.B := nil;
  O.N := 0;
  LeI32(O, SmobVersion);
  if S.Source <> nil then
  begin
    LeBytes(O, S.Source.Data);
    LeStr(O, S.Source.FileType);
    LeStr(O, S.Source.FileName);
    LeStr(O, S.Source.Uuid);
  end
  else
  begin
    LeBytes(O, nil);
    LeStr(O, '');
    LeStr(O, '');
    LeStr(O, '');
  end;
  for I := 0 to 3 do
  begin
    LeF32(O, S.Corners[I].X);
    LeF32(O, S.Corners[I].Y);
  end;
  Flags := 0;
  if S.FiltersEnabled then Flags := Flags or 1;
  if S.FilterMaskEnabled then Flags := Flags or 2;
  if S.Live then Flags := Flags or 4;
  if S.CanRender then Flags := Flags or 8;
  LeI32(O, Flags);
  LeStr(O, S.NoRenderWhy);
  LeI32(O, S.RenderLeft);
  LeI32(O, S.RenderTop);
  LeI32(O, Length(S.Filters));
  for I := 0 to High(S.Filters) do
  begin
    F := S.Filters[I];
    LeStr(O, F.Name);
    LeStr(O, F.PsClass);
    LeStr(O, F.FilterName);
    LeF32(O, F.Params[0]);
    LeF32(O, F.Params[1]);
    LeF32(O, F.Params[2]);
    LeU8(O, Ord(F.Enabled));
    LeU8(O, F.Opacity);
    LeU8(O, Ord(F.Blend));
    LeBytes(O, F.PsDesc);
  end;
  M := S.FilterMask;
  if M = nil then LeU8(O, 0)
  else
  begin
    LeU8(O, 1);
    LeU8(O, M.DefaultColor);
    LeI32(O, M.Left);
    LeI32(O, M.Top);
    LeI32(O, M.Raster.Width);
    LeI32(O, M.Raster.Height);
    for Y := 0 to M.Raster.Height - 1 do
      for X := 0 to M.Raster.Width - 1 do
        LeU8(O, M.ValueAt(M.Left + X, M.Top + Y));
  end;
  SetLength(O.B, O.N);
  Result := O.B;
end;

function SmartFromBytes(O: TImgObject; const B: TBytes; Ofs, Len: Integer): TSmartObject;
var
  R: TLeIn;
  Src: TSmartSource;
  S: TSmartObject;
  I, N, Flags, X, Y, W, H, V: Integer;
  F: TSmartFilter;
  Bl: Integer;
  M: TLayerMask;
begin
  Result := nil;
  R.P := Ofs;
  R.E := Min(Length(B), Ofs + Len);
  R.Ok := True;
  if RdI32(B, R) <> SmobVersion then Exit;
  Src := TSmartSource.Create;
  Src.Data := RdBytes(B, R);
  Src.FileType := RdStr(B, R);
  Src.FileName := RdStr(B, R);
  Src.Uuid := RdStr(B, R);
  if not R.Ok then
  begin
    Src.Free;
    Exit;
  end;
  if Length(Src.Data) > 0 then Src.Picture := SmartDecodeSource(Src.Data, Src.FileType);
  S := TSmartObject.CreateFrom(O, Src);
  try
    for I := 0 to 3 do
    begin
      S.Corners[I].X := RdF32(B, R);
      S.Corners[I].Y := RdF32(B, R);
    end;
    Flags := RdI32(B, R);
    S.FiltersEnabled := (Flags and 1) <> 0;
    S.FilterMaskEnabled := (Flags and 2) <> 0;
    S.Live := (Flags and 4) <> 0;
    S.CanRender := ((Flags and 8) <> 0) and (Src.Picture <> nil);
    S.NoRenderWhy := RdStr(B, R);
    if (Src.Picture = nil) and (S.NoRenderWhy = '') then S.NoRenderWhy := 'an embedded file this program cannot read';
    S.RenderLeft := RdI32(B, R);
    S.RenderTop := RdI32(B, R);
    N := RdI32(B, R);
    if not R.Ok or (N < 0) or (N > 10000) then Exit;
    SetLength(S.Filters, N);
    for I := 0 to N - 1 do
    begin
      F.Name := RdStr(B, R);
      F.PsClass := RdStr(B, R);
      F.FilterName := RdStr(B, R);
      F.Params[0] := RdF32(B, R);
      F.Params[1] := RdF32(B, R);
      F.Params[2] := RdF32(B, R);
      F.Enabled := RdU8(B, R) <> 0;
      F.Opacity := RdU8(B, R);
      Bl := RdU8(B, R);
      if Bl <= Ord(High(TBlendMode)) then F.Blend := TBlendMode(Bl) else F.Blend := bmNormal;
      F.PsDesc := RdBytes(B, R);
      (* a filter this build does not know is kept but not drawn *)
      if (F.FilterName <> '') and not SameText(F.FilterName, HighPassName) and
        (FindFilter(F.FilterName) < 0) then F.FilterName := '';
      S.Filters[I] := F;
    end;
    if RdU8(B, R) = 1 then
    begin
      V := RdU8(B, R);
      X := RdI32(B, R);
      Y := RdI32(B, R);
      W := RdI32(B, R);
      H := RdI32(B, R);
      if R.Ok and (W >= 0) and (H >= 0) and (Int64(W) * H <= R.E - R.P) then
      begin
        M := TLayerMask.CreateMask(W, H, V);
        M.Left := X;
        M.Top := Y;
        for Y := 0 to H - 1 do
          for X := 0 to W - 1 do
          begin
            V := RdU8(B, R);
            M.Raster[X, Y] := MakePixel(V, V, V, 255);
          end;
        S.FilterMask := M;
      end;
    end;
    if not R.Ok then Exit;
    Result := S;
    S := nil;
  finally
    S.Free;
  end;
end;

procedure SaveSmobChunk(Doc: TImgDocument; Data: TStream);
var
  I, N: Integer;
  B: TBytes;
  Hdr: array[0..3] of Byte;

  procedure W32(V: Integer);
  begin
    Hdr[0] := V and $FF;
    Hdr[1] := (V shr 8) and $FF;
    Hdr[2] := (V shr 16) and $FF;
    Hdr[3] := (V shr 24) and $FF;
    Data.WriteBuffer(Hdr, 4);
  end;

begin
  N := 0;
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TSmartObject then Inc(N);
  if N = 0 then Exit;
  W32(SmobVersion);
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TSmartObject then
    begin
      B := SmartToBytes(TSmartObject(Doc[I]));
      W32(I);
      W32(Length(B));
      if Length(B) > 0 then Data.WriteBuffer(B[0], Length(B));
    end;
end;

procedure LoadSmobChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, Idx, L: Integer;
  S: TSmartObject;

  function G32(Q: Integer): Integer;
  begin
    G32 := Integer(Cardinal(Data[Q]) or (Cardinal(Data[Q + 1]) shl 8) or
      (Cardinal(Data[Q + 2]) shl 16) or (Cardinal(Data[Q + 3]) shl 24));
  end;

begin
  P := Ofs;
  E := Min(Length(Data), Ofs + Len);
  if (P + 4 > E) or (G32(P) <> SmobVersion) then Exit;
  Inc(P, 4);
  while P + 8 <= E do
  begin
    Idx := G32(P);
    L := G32(P + 4);
    Inc(P, 8);
    if (L < 0) or (L > E - P) then Break;
    if (Idx >= 0) and (Idx < Doc.Count) and not Doc[Idx].IsGroup and not Doc[Idx].IsAdjustment then
    begin
      S := SmartFromBytes(Doc[Idx], Data, P, L);
      if S <> nil then Doc.ReplaceObject(Idx, S);
    end;
    Inc(P, L);
  end;
end;

(* ====================================================================== *)
(* macro commands                                                          *)
(* ====================================================================== *)

function ActiveSmart(Doc: TImgDocument): TSmartObject;
var
  O: TImgObject;
begin
  O := nil;
  if (Doc.ActiveIndex >= 0) and (Doc.ActiveIndex < Doc.Count) then O := Doc[Doc.ActiveIndex];
  if not (O is TSmartObject) then raise EMacroError.Create('the active object is not a smart object');
  Result := TSmartObject(O);
end;

function FilterAt(S: TSmartObject; P: TMacroParams): Integer;
begin
  Result := P.Int('index', 0);
  if (Result < 0) or (Result >= Length(S.Filters)) then
    raise EMacroError.CreateFmt('the smart object has no filter %d', [Result]);
end;

procedure ReRender(Doc: TImgDocument; S: TSmartObject);
begin
  if S.Render then
  begin
    if Doc.IsHiBit then Doc.SyncHi;
  end
  else
  begin
    if S.NoRenderWhy <> '' then
      raise EMacroError.Create('this smart object cannot be redrawn here (' + S.NoRenderWhy + ')')
    else
      raise EMacroError.Create('this smart object cannot be redrawn here');
  end;
end;

procedure ExecToSmart(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  if SmartConvertToSmart(Doc, Doc.ActiveIndex) = nil then
    raise EMacroError.Create('the active object cannot become a smart object');
end;

procedure ExecToPixels(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  ActiveSmart(Doc);
  SmartConvertToPixels(Doc, Doc.ActiveIndex);
end;

function BlendByName(const N: string): TBlendMode;
var
  M: TBlendMode;
begin
  Result := bmNormal;
  for M := Low(TBlendMode) to High(TBlendMode) do
    if SameText(BlendModeName(M), N) then Exit(M);
end;

procedure ExecAdd(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
  F: TSmartFilter;
  N: Integer;
begin
  S := ActiveSmart(Doc);
  if not SmartFilterNew(P.Str('filter', 'Gaussian Blur'), F) then
    raise EMacroError.Create('smart objects have no filter "' + P.Str('filter') + '"');
  if P.Has('p0') then F.Params[0] := P.Float('p0');
  if P.Has('p1') then F.Params[1] := P.Float('p1');
  if P.Has('p2') then F.Params[2] := P.Float('p2');
  N := Length(S.Filters);
  SetLength(S.Filters, N + 1);
  S.Filters[N] := F;
  ReRender(Doc, S);
end;

procedure ExecToggle(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
  I: Integer;
begin
  S := ActiveSmart(Doc);
  I := FilterAt(S, P);
  if P.Has('enabled') then S.Filters[I].Enabled := P.Bool('enabled')
  else S.Filters[I].Enabled := not S.Filters[I].Enabled;
  ReRender(Doc, S);
end;

procedure ExecMove(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
  I, J, K: Integer;
  F: TSmartFilter;
begin
  S := ActiveSmart(Doc);
  I := FilterAt(S, P);
  J := EnsureRange(P.Int('to', I), 0, High(S.Filters));
  if I = J then Exit;
  F := S.Filters[I];
  if J > I then
    for K := I to J - 1 do S.Filters[K] := S.Filters[K + 1]
  else
    for K := I downto J + 1 do S.Filters[K] := S.Filters[K - 1];
  S.Filters[J] := F;
  ReRender(Doc, S);
end;

procedure ExecDelete(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
  I, K: Integer;
begin
  S := ActiveSmart(Doc);
  I := FilterAt(S, P);
  for K := I to High(S.Filters) - 1 do S.Filters[K] := S.Filters[K + 1];
  SetLength(S.Filters, Length(S.Filters) - 1);
  ReRender(Doc, S);
end;

procedure ExecParams(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
  I: Integer;
begin
  S := ActiveSmart(Doc);
  I := FilterAt(S, P);
  if P.Has('p0') then S.Filters[I].Params[0] := P.Float('p0');
  if P.Has('p1') then S.Filters[I].Params[1] := P.Float('p1');
  if P.Has('p2') then S.Filters[I].Params[2] := P.Float('p2');
  if P.Has('opacity') then S.Filters[I].Opacity := EnsureRange(P.Int('opacity'), 0, 255);
  if P.Has('blend') then S.Filters[I].Blend := BlendByName(P.Str('blend'));
  ReRender(Doc, S);
end;

procedure ExecEnableAll(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
begin
  S := ActiveSmart(Doc);
  S.FiltersEnabled := P.Bool('enabled', True);
  ReRender(Doc, S);
end;

procedure ExecMaskFromSel(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
  M: TLayerMask;
  X, Y: Integer;
  V: Byte;
begin
  S := ActiveSmart(Doc);
  if not Doc.HasSelection then raise EMacroError.Create('there is no selection');
  M := TLayerMask.CreateMask(Doc.Width, Doc.Height, 0);
  for Y := 0 to Doc.Height - 1 do
    for X := 0 to Doc.Width - 1 do
    begin
      V := Doc.Mask[X, Y];
      if V <> 0 then M.Raster[X, Y] := MakePixel(V, V, V, 255);
    end;
  S.FilterMask.Free;
  S.FilterMask := M;
  S.FilterMaskEnabled := True;
  ReRender(Doc, S);
end;

procedure ExecMaskDelete(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  S: TSmartObject;
begin
  S := ActiveSmart(Doc);
  FreeAndNil(S.FilterMask);
  ReRender(Doc, S);
end;

function BlendChoices: string;
var
  M: TBlendMode;
begin
  Result := '';
  for M := Low(TBlendMode) to High(TBlendMode) do
    if (M <> bmPassThrough) and (M <> bmDissolve) then
    begin
      if Result <> '' then Result := Result + '|';
      Result := Result + BlendModeName(M);
    end;
end;

function FilterChoices: string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to MapCount - 1 do
  begin
    if Result <> '' then Result := Result + '|';
    Result := Result + Maps[I].Name;
  end;
end;

procedure RegisterCommands;
begin
  RegisterMacroCommand('object.to-smart', 'Convert to Smart Object', 'Object', [], ExecToSmart);
  RegisterMacroCommand('object.smart-to-pixels', 'Convert Smart Object to Pixels', 'Object', [], ExecToPixels);
  RegisterMacroCommand('object.smart-filter-add', 'Add Smart Filter', 'Object',
    [MPStr('filter', 'Filter', 'Gaussian Blur', FilterChoices),
     MPOptional(MPFloat('p0', 'Parameter 1', 0, -10000, 10000)),
     MPOptional(MPFloat('p1', 'Parameter 2', 0, -10000, 10000)),
     MPOptional(MPFloat('p2', 'Parameter 3', 0, -10000, 10000))], ExecAdd);
  RegisterMacroCommand('object.smart-filter-toggle', 'Show / Hide Smart Filter', 'Object',
    [MPInt('index', 'Filter', 0, 0, 999), MPOptional(MPBool('enabled', 'Enabled', True))], ExecToggle);
  RegisterMacroCommand('object.smart-filter-move', 'Move Smart Filter', 'Object',
    [MPInt('index', 'Filter', 0, 0, 999), MPInt('to', 'To', 0, 0, 999)], ExecMove);
  RegisterMacroCommand('object.smart-filter-delete', 'Delete Smart Filter', 'Object',
    [MPInt('index', 'Filter', 0, 0, 999)], ExecDelete);
  RegisterMacroCommand('object.smart-filter-params', 'Smart Filter Settings', 'Object',
    [MPInt('index', 'Filter', 0, 0, 999),
     MPOptional(MPFloat('p0', 'Parameter 1', 0, -10000, 10000)),
     MPOptional(MPFloat('p1', 'Parameter 2', 0, -10000, 10000)),
     MPOptional(MPFloat('p2', 'Parameter 3', 0, -10000, 10000)),
     MPOptional(MPInt('opacity', 'Opacity', 255, 0, 255)),
     MPOptional(MPStr('blend', 'Blend mode', 'Normal', BlendChoices))], ExecParams);
  RegisterMacroCommand('object.smart-filters-enable', 'Enable Smart Filters', 'Object',
    [MPBool('enabled', 'Enabled', True)], ExecEnableAll);
  RegisterMacroCommand('object.smart-filter-mask-from-selection', 'Smart Filter Mask from Selection',
    'Object', [], ExecMaskFromSel);
  RegisterMacroCommand('object.smart-filter-mask-delete', 'Delete Smart Filter Mask', 'Object', [],
    ExecMaskDelete);
end;

initialization
  RegisterFxpChunk('SMOB', SaveSmobChunk, LoadSmobChunk);
  RegisterCommands;

end.
