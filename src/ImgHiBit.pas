unit ImgHiBit;

(*
  FMXPaint - 16 bits per channel editing.

  TRaster16 is a BGRA raster with 16 bits per channel and straight
  (non-premultiplied) alpha, with the same geometry API as TRaster. It is
  the concrete class behind ImgCore.TRasterHi: in a 16-bit document
  (Doc.BitDepth = 16) every object keeps one in Obj.Hi next to its 8-bit
  Raster. The 8-bit Raster is the display / proxy copy and always equals
  Hi rounded to 8 bits (To8), so every existing 8-bit tool keeps working.

  - Operations with a 16-bit path change Hi and regenerate the proxy:
    document geometry, merge / flatten (ImgCore), tone (levels, curves,
    auto enhance, grayscale, sepia), the Adjust effects that are pure
    per-pixel maps, colour fill, and exact quarter turns / flips of objects.
  - Every other operation changes the 8-bit Raster only. Doc.SyncHi then
    rebuilds, channel by channel, the 16-bit samples whose rounding no
    longer matches the proxy; those samples lose their extra precision and
    Doc.HiPrecisionLost counts the pixels. Pixels an 8-bit tool left alone
    keep their 16-bit values.

  Value mapping: 8 -> 16 bits is v * 257 (exact: 255 -> 65535); 16 -> 8
  bits is round(v / 257) = (2v + 257) div 514 (never a tie).
  Optional ordered (8x8 Bayer) or error-diffusion (Floyd-Steinberg)
  dithering is available for display conversions.

  Also here: 16-bit compositing with the blend modes of ImgCore, 16-bit
  lookup tables built from the ImgTone levels / curves parameters at full
  precision, and the .fxp chunks that store the 16-bit data.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTone, ImgZlib, ImgFilters, ImgTransform;

type
  TPixel16 = packed record
    B, G, R, A: Word;
  end;
  PPixel16 = ^TPixel16;
  TPixel16Array = array[0..(MaxInt div SizeOf(TPixel16)) - 1] of TPixel16;
  PPixel16Array = ^TPixel16Array;
  TPixel16DynArray = array of TPixel16;

  THiDither = (hdNone, hdOrdered, hdDiffusion);

  (* 65536-entry lookup table *)
  THiLut = array of Word;
  THiLuts = record
    R, G, B, A: THiLut;
  end;

  { TRaster16 }

  TRaster16 = class(TRasterHi)
  private
    FWidth, FHeight: Integer;
    FData: TPixel16DynArray;
    function GetPixel(X, Y: Integer): TPixel16;
    procedure SetPixel(X, Y: Integer; const Value: TPixel16);
  public
    constructor Create(AWidth, AHeight: Integer); override;
    constructor CreateFilled(AWidth, AHeight: Integer; const Fill: TPixel16);
    procedure SetSize(AWidth, AHeight: Integer);
    procedure Clear(const Fill: TPixel16);
    procedure Assign(Source: TRaster16);
    function Clone: TRaster16;
    function Scanline(Y: Integer): PPixel16Array; inline;
    function PixelPtr(X, Y: Integer): PPixel16; inline;
    function InBounds(X, Y: Integer): Boolean; inline;
    function BoundsRect: TIntRect;
    (* Copies a rectangle of Source to (DX,DY) in Self, clipped, no blending *)
    procedure CopyRect(Source: TRaster16; const SrcRect: TIntRect; DX, DY: Integer);
    (* Alpha-composites Source onto Self at (DX,DY); Opacity 0..65535 *)
    procedure Draw(Source: TRaster16; DX, DY: Integer; Opacity: Word = 65535;
      Mode: TBlendMode = bmNormal);
    procedure Crop(const R: TIntRect);
    procedure FlipHorizontal;
    procedure FlipVertical;
    procedure Rotate90CW;
    procedure Rotate90CCW;
    procedure Rotate180;
    (* Bilinear resample to a new size (same sample positions as TRaster) *)
    procedure Resample(NewWidth, NewHeight: Integer);
    procedure ResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer; const Fill: TPixel16);
    function SampleBilinear(FX, FY: Single): TPixel16;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
    property Pixels[X, Y: Integer]: TPixel16 read GetPixel write SetPixel; default;
    property Data: TPixel16DynArray read FData;
    (* TRasterHi *)
    function HiWidth: Integer; override;
    function HiHeight: Integer; override;
    function CloneHi: TRasterHi; override;
    procedure HiCrop(const R: TIntRect); override;
    procedure HiFlipHorizontal; override;
    procedure HiFlipVertical; override;
    procedure HiRotate90CW; override;
    procedure HiRotate90CCW; override;
    procedure HiRotate180; override;
    procedure HiResample(NewWidth, NewHeight: Integer); override;
    procedure HiResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer; const Fill: TPixel); override;
    procedure HiDraw(Source: TRasterHi; DX, DY: Integer; Opacity: Byte; Mode: TBlendMode); override;
    procedure ToRaster(Dest: TRaster); override;
    procedure FromRaster(Src: TRaster); override;
    function SyncFrom(Src: TRaster): Int64; override;
    function DataPtr: Pointer; override;
    function DataBytes: Int64; override;
  end;

var
  (* > 0 while a dialog previews on a 16-bit document's 8-bit proxy: the
     application must not call SyncHi then (the preview is not an edit) *)
  HiSyncHold: Integer = 0;

const
  HiToolMessage = 'This tool works in 8 bits per channel; the affected area loses its extra precision.';
  HiMemoryMessage = 'There is not enough memory for 16 bits per channel at this image size.';

(* ---------- values and pixels ---------- *)

function To8(V: Word): Byte; inline;                (* round(V / 257) *)
function To16(V: Byte): Word; inline;               (* V * 257 *)
function Px8To16(const P: TPixel): TPixel16;
function Px16To8(const P: TPixel16): TPixel;
function MakePixel16(R, G, B: Word; A: Word = 65535): TPixel16; inline;
function ClampF65535(V: Single): Word; inline;      (* rounds, clamps *)
function ClampD65535(V: Double): Word; inline;
function Luminance16(const P: TPixel16): Word; inline;
procedure BlendPixel16(var Dst: TPixel16; const Src: TPixel16; Mode: TBlendMode; Coverage: Word);

(* ---------- rasters ---------- *)

(* Dest := Src reduced to 8 bits (Dest is resized). PatOffX/Y shift the
   ordered-dither pattern. Alpha is always rounded, never dithered. *)
procedure Raster16ToRaster(Src: TRaster16; Dest: TRaster; Dither: THiDither = hdNone;
  PatOffX: Integer = 0; PatOffY: Integer = 0);
(* Dest := Src widened exactly (Dest is resized) *)
procedure RasterToRaster16(Src: TRaster; Dest: TRaster16);
(* number of distinct 16-bit values in channel 0=B 1=G 2=R 3=A *)
function CountValues16(R: TRaster16; Channel: Integer): Integer;

(* ---------- documents ---------- *)

(* Obj.Hi as TRaster16 (nil when the object has none) *)
function ObjHi(Obj: TImgObject): TRaster16;
(* Converts the document to Depth (8 or 16). 8 -> 16 widens every object;
   16 -> 8 drops the 16-bit data (the proxies already hold the rounding).
   On EOutOfMemory the document is left at 8 bits and the exception is
   re-raised. Does not push undo or call Changed. *)
procedure HiSetDocumentDepth(Doc: TImgDocument; Depth: Integer);
(* True when the document keeps 16 bits per channel *)
function HiDocIs16(Doc: TImgDocument): Boolean;
(* New 16-bit document of Hi (proxy rounded from it); takes ownership of Hi *)
function HiNewDocument(Hi: TRaster16; DPI: Integer = 0): TImgDocument;
(* Flattened 16-bit copy (SyncHi first). A single plain object covering the
   canvas is copied exactly; otherwise all visible objects are composited.
   Caller frees. Raises if the document is not 16-bit. *)
function HiFlattenDocument(Doc: TImgDocument): TRaster16;
(* 16-bit composite of every visible object into Dest (resized to the doc) *)
procedure HiComposite(Doc: TImgDocument; Dest: TRaster16);
(* Rebuilds the proxy of Obj from its Hi *)
procedure HiUpdateProxy(Obj: TImgObject);

(* ---------- lookup tables ---------- *)

procedure HiIdentityLut(out L: THiLut);
procedure HiIdentityLuts(out L: THiLuts);
procedure HiComposeLut(const Inner, Outer: THiLut; var Res: THiLut);
(* the ImgTone levels / curves at full precision (input v/257 on the
   0..255 scale the parameters use, output rounded to 16 bits) *)
procedure HiLevelsLut(const P: TLevelsParams; out L: THiLut);
procedure HiLevelsSetToLuts(const S: TLevelsSet; out L: THiLuts);
procedure HiCurveLut(const Pts: TCurvePoints; out L: THiLut);
procedure HiCurveSetToLuts(const S: TCurveSet; out L: THiLuts);
(* applies the tables, mask-aware like ImgTone.ApplyToneLuts *)
procedure HiApplyLuts(R: TRaster16; Mask: TMask; OffX, OffY: Integer; const L: THiLuts);

(* ---------- 16-bit operations on a document (no undo push, no Changed) ---------- *)

(* SyncHi, applies L to Hi of Obj (selection-aware), regenerates the proxy *)
procedure HiApplyLutsToObject(Doc: TImgDocument; Obj: TImgObject; const L: THiLuts);
(* ImgTone.AutoToneObject in 16 bits (histogram from the proxy) *)
function HiAutoToneObject(Doc: TImgDocument; Kind: TAutoTone; ClipPercent: Single): Boolean;
procedure HiDocToGrayscale(Doc: TImgDocument);
procedure HiDocToDuotone(Doc: TImgDocument; const Ink, Paper: TPixel);
procedure HiDocToSepia(Doc: TImgDocument);
(* Fills Obj with C blended by the selection (whole object without one) *)
procedure HiFillObject(Doc: TImgDocument; Obj: TImgObject; const C: TPixel);
(* Edit > Clear in 16 bits: the background object (FillBg) is filled with
   Bg, any other object loses alpha by the selection *)
procedure HiClearObject(Doc: TImgDocument; Obj: TImgObject; FillBg: Boolean; const Bg: TPixel);
(* True when ImgFilters effect Index has a 16-bit implementation *)
function HiFilterSupported(Index: Integer): Boolean;
(* Runs effect Index on R in 16 bits, mask-blended like ImgFilters.ApplyFilter.
   False (R untouched) when there is no 16-bit implementation. *)
function HiApplyFilterRaster(Index: Integer; R: TRaster16; Mask: TMask; MaskOffX, MaskOffY: Integer;
  const P: array of Single; const Color: TPixel): Boolean;
(* the same on Obj of a 16-bit document: SyncHi, filter Hi, regenerate the proxy *)
function HiApplyFilter(Doc: TImgDocument; Obj: TImgObject; Index: Integer;
  const P: array of Single; const Color: TPixel): Boolean;
(* ImgTransform.TransformObject keeping 16 bits when T is an exact quarter
   turn / flip at unit scale (otherwise the 8-bit result is used and Hi is
   rebuilt by the next SyncHi). Doc may be nil for an object of no document. *)
procedure HiTransformObject(Doc: TImgDocument; Obj: TImgObject; const T: TObjTransform;
  Quality: TResampleQuality);
function HiIsExactTransform(const T: TObjTransform): Boolean;

(* ---------- .fxp chunks ---------- *)

const
  FxpChunkBitDepth = 'BITD';   (* i32 bits per channel *)
  FxpChunkHi16 = 'HI16';       (* one per object, see HiEncodeObjectChunk *)

(* payload of a 'HI16' chunk: i32 object index, i32 width, i32 height,
   u8 compression (1 = zlib), u32 length, data = zlib of the B, G, R, A
   planes, each as horizontally delta-coded words split into a high-byte
   and a low-byte plane *)
procedure HiEncodeObjectChunk(Obj: TImgObject; Index: Integer; M: TStream);
(* Applies a 'HI16' payload to Doc (ignored when the index or size does not
   match its object, or when its rounding does not equal the proxy, e.g.
   because an 8-bit editor changed the file) *)
procedure HiDecodeObjectChunk(Doc: TImgDocument; const Payload: TBytes);

implementation

uses
  ImgBlend; (* blend modes added for Photoshop parity *)

type
  TSingleArr = array of Single;

var
  GTo8: array[0..65535] of Byte;

(* ====================================================================== *)
(* values                                                                  *)
(* ====================================================================== *)

procedure InitTables;
var
  I: Integer;
begin
  for I := 0 to 65535 do GTo8[I] := (2 * I + 257) div 514;
end;

function To8(V: Word): Byte;
begin
  Result := (2 * Cardinal(V) + 257) div 514;
end;

function To16(V: Byte): Word;
begin
  Result := V * 257;
end;

function Px8To16(const P: TPixel): TPixel16;
begin
  Result.B := P.B * 257;
  Result.G := P.G * 257;
  Result.R := P.R * 257;
  Result.A := P.A * 257;
end;

function Px16To8(const P: TPixel16): TPixel;
begin
  Result.B := GTo8[P.B];
  Result.G := GTo8[P.G];
  Result.R := GTo8[P.R];
  Result.A := GTo8[P.A];
end;

function MakePixel16(R, G, B: Word; A: Word): TPixel16;
begin
  Result.R := R; Result.G := G; Result.B := B; Result.A := A;
end;

function ClampF65535(V: Single): Word;
begin
  if V <= 0 then Result := 0
  else if V >= 65535 then Result := 65535
  else Result := Trunc(V + 0.5);
end;

function ClampD65535(V: Double): Word;
begin
  if V <= 0 then Result := 0
  else if V >= 65535 then Result := 65535
  else Result := Trunc(V + 0.5);
end;

function ClampI65535(V: Int64): Word; inline;
begin
  if V < 0 then Result := 0
  else if V > 65535 then Result := 65535
  else Result := V;
end;

function Luminance16(const P: TPixel16): Word;
begin
  Result := (Cardinal(P.R) * 77 + Cardinal(P.G) * 150 + Cardinal(P.B) * 29) shr 8;
end;

(* ImgCore.BlendChannel at 16 bits *)
function BlendChannel16(D, S: Int64; Mode: TBlendMode): Int64; inline;
begin
  case Mode of
    bmMultiply: Result := (D * S) div 65535;
    bmScreen: Result := 65535 - ((65535 - D) * (65535 - S)) div 65535;
    bmOverlay:
      if D < 32768 then Result := (2 * D * S) div 65535
      else Result := 65535 - (2 * (65535 - D) * (65535 - S)) div 65535;
    bmDarken: Result := Min(D, S);
    bmLighten: Result := Max(D, S);
    bmDifference: Result := Abs(D - S);
    bmAdd: Result := Min(Int64(65535), D + S);
    bmSubtract: Result := Max(Int64(0), D - S);
    (* backdrop extremes first, as Photoshop (see ImgBlend) *)
    bmColorDodge:
      if D <= 0 then Result := 0
      else if S >= 65535 then Result := 65535 else Result := Min(Int64(65535), (D * 65535) div (65535 - S));
    bmColorBurn:
      if D >= 65535 then Result := 65535
      else if S <= 0 then Result := 0 else Result := Max(Int64(0), 65535 - ((65535 - D) * 65535) div S);
  else
    Result := S;
  end;
end;

(* ImgCore.BlendPixel at 16 bits, rounding to nearest *)
procedure BlendPixel16(var Dst: TPixel16; const Src: TPixel16; Mode: TBlendMode; Coverage: Word);
const
  F = Int64(65535) * 65535;
var
  SAx, DA: Int64;          (* SAx: source alpha * coverage, in 1/65535^2 *)
  SR, SG, SB: Int64;
  BR, BG, BB: Integer;     (* ImgBlend result of the extended modes *)
  WS, WD, WO: Double;      (* weights of source / destination, out alpha *)

  function Mix(D, S: Int64): Word;
  var
    T: Int64;
  begin
    T := (S - D) * SAx;
    if T >= 0 then Mix := ClampI65535(D + (T + F div 2) div F)
    else Mix := ClampI65535(D - (-T + F div 2) div F);
  end;

  function Over(D, S: Int64): Word;
  begin
    Over := ClampD65535((S * WS + D * WD) / WO);
  end;

begin
  SAx := Int64(Src.A) * Coverage;
  if SAx = 0 then Exit;
  DA := Dst.A;
  if (Mode = bmNormal) or (Mode = bmDissolve) or (Mode = bmPassThrough) then
  begin
    SR := Src.R; SG := Src.G; SB := Src.B;
  end
  else if BlendIsExtended(Mode) then
  begin
    (* blend modes added for Photoshop parity: the shared maths of ImgBlend *)
    BlendRGB16(Mode, Dst.R, Dst.G, Dst.B, Src.R, Src.G, Src.B, BR, BG, BB);
    SR := Src.R + ((Int64(BR) - Src.R) * DA) div 65535;
    SG := Src.G + ((Int64(BG) - Src.G) * DA) div 65535;
    SB := Src.B + ((Int64(BB) - Src.B) * DA) div 65535;
  end
  else
  begin
    SR := Src.R + ((BlendChannel16(Dst.R, Src.R, Mode) - Src.R) * DA) div 65535;
    SG := Src.G + ((BlendChannel16(Dst.G, Src.G, Mode) - Src.G) * DA) div 65535;
    SB := Src.B + ((BlendChannel16(Dst.B, Src.B, Mode) - Src.B) * DA) div 65535;
  end;
  if DA = 65535 then
  begin
    Dst.R := Mix(Dst.R, SR);
    Dst.G := Mix(Dst.G, SG);
    Dst.B := Mix(Dst.B, SB);
    Exit;
  end;
  (* straight alpha "over" with exact weights *)
  WS := SAx / F;
  WD := DA / 65535 * (1 - WS);
  WO := WS + WD;
  if WO <= 0 then
  begin
    FillChar(Dst, SizeOf(Dst), 0);
    Exit;
  end;
  Dst.R := Over(Dst.R, SR);
  Dst.G := Over(Dst.G, SG);
  Dst.B := Over(Dst.B, SB);
  Dst.A := ClampD65535(WO * 65535);
end;

(* ====================================================================== *)
(* TRaster16                                                               *)
(* ====================================================================== *)

constructor TRaster16.Create(AWidth, AHeight: Integer);
begin
  inherited Create(AWidth, AHeight);
  SetSize(AWidth, AHeight);
end;

constructor TRaster16.CreateFilled(AWidth, AHeight: Integer; const Fill: TPixel16);
begin
  Create(AWidth, AHeight);
  Clear(Fill);
end;

procedure TRaster16.SetSize(AWidth, AHeight: Integer);
begin
  if AWidth < 0 then AWidth := 0;
  if AHeight < 0 then AHeight := 0;
  FWidth := AWidth;
  FHeight := AHeight;
  FData := nil;
  SetLength(FData, Int64(AWidth) * AHeight);
  if Length(FData) > 0 then FillChar(FData[0], Length(FData) * SizeOf(TPixel16), 0);
end;

procedure TRaster16.Clear(const Fill: TPixel16);
var
  I: Integer;
begin
  for I := 0 to High(FData) do FData[I] := Fill;
end;

procedure TRaster16.Assign(Source: TRaster16);
begin
  if Source = Self then Exit;
  FWidth := Source.FWidth;
  FHeight := Source.FHeight;
  FData := Copy(Source.FData);
end;

function TRaster16.Clone: TRaster16;
begin
  Result := TRaster16.Create(0, 0);
  Result.Assign(Self);
end;

function TRaster16.Scanline(Y: Integer): PPixel16Array;
begin
  Result := PPixel16Array(@FData[Y * FWidth]);
end;

function TRaster16.PixelPtr(X, Y: Integer): PPixel16;
begin
  Result := @FData[Y * FWidth + X];
end;

function TRaster16.InBounds(X, Y: Integer): Boolean;
begin
  Result := (X >= 0) and (Y >= 0) and (X < FWidth) and (Y < FHeight);
end;

function TRaster16.BoundsRect: TIntRect;
begin
  Result := IntRect(0, 0, FWidth, FHeight);
end;

function TRaster16.GetPixel(X, Y: Integer): TPixel16;
begin
  if InBounds(X, Y) then Result := FData[Y * FWidth + X]
  else FillChar(Result, SizeOf(Result), 0);
end;

procedure TRaster16.SetPixel(X, Y: Integer; const Value: TPixel16);
begin
  if InBounds(X, Y) then FData[Y * FWidth + X] := Value;
end;

procedure TRaster16.CopyRect(Source: TRaster16; const SrcRect: TIntRect; DX, DY: Integer);
var
  SR: TIntRect;
  Y, W, OffL, OffT: Integer;
begin
  SR := IntersectIntRect(SrcRect, Source.BoundsRect);
  if RectIsEmpty(SR) then Exit;
  Inc(DX, SR.Left - SrcRect.Left);
  Inc(DY, SR.Top - SrcRect.Top);
  OffL := 0; OffT := 0;
  if DX < 0 then OffL := -DX;
  if DY < 0 then OffT := -DY;
  W := Min(RectWidth(SR) - OffL, FWidth - (DX + OffL));
  if W <= 0 then Exit;
  for Y := OffT to RectHeight(SR) - 1 do
  begin
    if DY + Y >= FHeight then Break;
    Move(Source.FData[(SR.Top + Y) * Source.FWidth + SR.Left + OffL],
      FData[(DY + Y) * FWidth + DX + OffL], W * SizeOf(TPixel16));
  end;
end;

procedure TRaster16.Draw(Source: TRaster16; DX, DY: Integer; Opacity: Word; Mode: TBlendMode);
var
  X, Y, X0, Y0, X1, Y1: Integer;
  S, D: PPixel16;
  Px: TPixel16;
begin
  X0 := Max(0, DX); Y0 := Max(0, DY);
  X1 := Min(FWidth, DX + Source.FWidth);
  Y1 := Min(FHeight, DY + Source.FHeight);
  for Y := Y0 to Y1 - 1 do
  begin
    S := Source.PixelPtr(X0 - DX, Y - DY);
    D := PixelPtr(X0, Y);
    for X := X0 to X1 - 1 do
    begin
      if Mode = bmDissolve then
      begin
        (* drawn fully where the position's hash is below the alpha *)
        if DissolveKeep16(X, Y, (Int64(S^.A) * Opacity + 32767) div 65535) then
        begin
          Px := S^;
          Px.A := 65535;
          BlendPixel16(D^, Px, bmNormal, 65535);
        end;
      end
      else
        BlendPixel16(D^, S^, Mode, Opacity);
      Inc(S);
      Inc(D);
    end;
  end;
end;

procedure TRaster16.Crop(const R: TIntRect);
var
  CR: TIntRect;
  Tmp: TRaster16;
begin
  CR := IntersectIntRect(R, BoundsRect);
  Tmp := TRaster16.Create(RectWidth(CR), RectHeight(CR));
  try
    Tmp.CopyRect(Self, CR, 0, 0);
    Assign(Tmp);
  finally
    Tmp.Free;
  end;
end;

procedure TRaster16.FlipHorizontal;
var
  X, Y: Integer;
  Row: PPixel16Array;
  T: TPixel16;
begin
  for Y := 0 to FHeight - 1 do
  begin
    Row := Scanline(Y);
    for X := 0 to FWidth div 2 - 1 do
    begin
      T := Row^[X];
      Row^[X] := Row^[FWidth - 1 - X];
      Row^[FWidth - 1 - X] := T;
    end;
  end;
end;

procedure TRaster16.FlipVertical;
var
  Y: Integer;
  Tmp: TPixel16DynArray;
begin
  if FWidth = 0 then Exit;
  SetLength(Tmp, FWidth);
  for Y := 0 to FHeight div 2 - 1 do
  begin
    Move(FData[Y * FWidth], Tmp[0], FWidth * SizeOf(TPixel16));
    Move(FData[(FHeight - 1 - Y) * FWidth], FData[Y * FWidth], FWidth * SizeOf(TPixel16));
    Move(Tmp[0], FData[(FHeight - 1 - Y) * FWidth], FWidth * SizeOf(TPixel16));
  end;
end;

procedure TRaster16.Rotate90CW;
var
  Tmp: TPixel16DynArray;
  X, Y, NW: Integer;
begin
  (* new(x', y') = old(y', H-1-x'), new width = old height *)
  SetLength(Tmp, Length(FData));
  NW := FHeight;
  for Y := 0 to FHeight - 1 do
    for X := 0 to FWidth - 1 do
      Tmp[X * NW + (FHeight - 1 - Y)] := FData[Y * FWidth + X];
  FData := Tmp;
  FHeight := FWidth;
  FWidth := NW;
end;

procedure TRaster16.Rotate90CCW;
var
  Tmp: TPixel16DynArray;
  X, Y, NW: Integer;
begin
  SetLength(Tmp, Length(FData));
  NW := FHeight;
  for Y := 0 to FHeight - 1 do
    for X := 0 to FWidth - 1 do
      Tmp[(FWidth - 1 - X) * NW + Y] := FData[Y * FWidth + X];
  FData := Tmp;
  FHeight := FWidth;
  FWidth := NW;
end;

procedure TRaster16.Rotate180;
var
  I, N: Integer;
  T: TPixel16;
begin
  N := Length(FData);
  for I := 0 to N div 2 - 1 do
  begin
    T := FData[I];
    FData[I] := FData[N - 1 - I];
    FData[N - 1 - I] := T;
  end;
end;

function TRaster16.SampleBilinear(FX, FY: Single): TPixel16;
var
  X0, Y0, X1, Y1: Integer;
  TX, TY: Single;
  P00, P10, P01, P11: TPixel16;

  function Mix(A, B, C, D: Word): Word;
  begin
    Mix := ClampF65535((A * (1 - TX) + B * TX) * (1 - TY) + (C * (1 - TX) + D * TX) * TY);
  end;

begin
  if (FWidth = 0) or (FHeight = 0) then
  begin
    FillChar(Result, SizeOf(Result), 0);
    Exit;
  end;
  if FX < 0 then FX := 0;
  if FY < 0 then FY := 0;
  if FX > FWidth - 1 then FX := FWidth - 1;
  if FY > FHeight - 1 then FY := FHeight - 1;
  X0 := Trunc(FX); Y0 := Trunc(FY);
  X1 := Min(X0 + 1, FWidth - 1); Y1 := Min(Y0 + 1, FHeight - 1);
  TX := FX - X0; TY := FY - Y0;
  P00 := FData[Y0 * FWidth + X0]; P10 := FData[Y0 * FWidth + X1];
  P01 := FData[Y1 * FWidth + X0]; P11 := FData[Y1 * FWidth + X1];
  Result.R := Mix(P00.R, P10.R, P01.R, P11.R);
  Result.G := Mix(P00.G, P10.G, P01.G, P11.G);
  Result.B := Mix(P00.B, P10.B, P01.B, P11.B);
  Result.A := Mix(P00.A, P10.A, P01.A, P11.A);
end;

procedure TRaster16.Resample(NewWidth, NewHeight: Integer);
var
  Tmp: TRaster16;
  X, Y: Integer;
  SX, SY: Single;
begin
  if (NewWidth < 1) or (NewHeight < 1) then Exit;
  if (NewWidth = FWidth) and (NewHeight = FHeight) then Exit;
  Tmp := TRaster16.Create(NewWidth, NewHeight);
  try
    SX := FWidth / NewWidth;
    SY := FHeight / NewHeight;
    for Y := 0 to NewHeight - 1 do
      for X := 0 to NewWidth - 1 do
        Tmp.FData[Y * NewWidth + X] := SampleBilinear((X + 0.5) * SX - 0.5, (Y + 0.5) * SY - 0.5);
    Assign(Tmp);
  finally
    Tmp.Free;
  end;
end;

procedure TRaster16.ResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer; const Fill: TPixel16);
var
  Tmp: TRaster16;
begin
  Tmp := TRaster16.CreateFilled(NewWidth, NewHeight, Fill);
  try
    Tmp.CopyRect(Self, BoundsRect, OffX, OffY);
    Assign(Tmp);
  finally
    Tmp.Free;
  end;
end;

(* ---- TRasterHi ---- *)

function TRaster16.HiWidth: Integer;
begin
  Result := FWidth;
end;

function TRaster16.HiHeight: Integer;
begin
  Result := FHeight;
end;

function TRaster16.CloneHi: TRasterHi;
begin
  Result := Clone;
end;

procedure TRaster16.HiCrop(const R: TIntRect);
begin
  Crop(R);
end;

procedure TRaster16.HiFlipHorizontal;
begin
  FlipHorizontal;
end;

procedure TRaster16.HiFlipVertical;
begin
  FlipVertical;
end;

procedure TRaster16.HiRotate90CW;
begin
  Rotate90CW;
end;

procedure TRaster16.HiRotate90CCW;
begin
  Rotate90CCW;
end;

procedure TRaster16.HiRotate180;
begin
  Rotate180;
end;

procedure TRaster16.HiResample(NewWidth, NewHeight: Integer);
begin
  Resample(NewWidth, NewHeight);
end;

procedure TRaster16.HiResizeCanvas(NewWidth, NewHeight, OffX, OffY: Integer; const Fill: TPixel);
begin
  ResizeCanvas(NewWidth, NewHeight, OffX, OffY, Px8To16(Fill));
end;

procedure TRaster16.HiDraw(Source: TRasterHi; DX, DY: Integer; Opacity: Byte; Mode: TBlendMode);
begin
  if Source is TRaster16 then Draw(TRaster16(Source), DX, DY, Opacity * 257, Mode);
end;

procedure TRaster16.ToRaster(Dest: TRaster);
begin
  Raster16ToRaster(Self, Dest, hdNone);
end;

procedure TRaster16.FromRaster(Src: TRaster);
begin
  RasterToRaster16(Src, Self);
end;

function TRaster16.SyncFrom(Src: TRaster): Int64;
var
  I: Integer;
  P: PPixel;
  Q: PPixel16;
  Changed: Boolean;
begin
  if (Src.Width <> FWidth) or (Src.Height <> FHeight) then
  begin
    RasterToRaster16(Src, Self);
    Result := Int64(FWidth) * FHeight;
    Exit;
  end;
  Result := 0;
  if Length(FData) = 0 then Exit;
  P := Src.PixelPtr(0, 0);
  Q := @FData[0];
  for I := 0 to High(FData) do
  begin
    if (GTo8[Q^.B] <> P^.B) or (GTo8[Q^.G] <> P^.G) or (GTo8[Q^.R] <> P^.R) or
      (GTo8[Q^.A] <> P^.A) then
    begin
      Changed := False;
      if GTo8[Q^.B] <> P^.B then begin Q^.B := P^.B * 257; Changed := True; end;
      if GTo8[Q^.G] <> P^.G then begin Q^.G := P^.G * 257; Changed := True; end;
      if GTo8[Q^.R] <> P^.R then begin Q^.R := P^.R * 257; Changed := True; end;
      if GTo8[Q^.A] <> P^.A then begin Q^.A := P^.A * 257; Changed := True; end;
      if Changed then Inc(Result);
    end;
    Inc(P);
    Inc(Q);
  end;
end;

function TRaster16.DataPtr: Pointer;
begin
  if Length(FData) > 0 then Result := @FData[0] else Result := nil;
end;

function TRaster16.DataBytes: Int64;
begin
  Result := Int64(Length(FData)) * SizeOf(TPixel16);
end;

(* ====================================================================== *)
(* conversions                                                             *)
(* ====================================================================== *)

const
  Bayer8: array[0..7, 0..7] of Byte = (
    (0, 32, 8, 40, 2, 34, 10, 42),
    (48, 16, 56, 24, 50, 18, 58, 26),
    (12, 44, 4, 36, 14, 46, 6, 38),
    (60, 28, 52, 20, 62, 30, 54, 22),
    (3, 35, 11, 43, 1, 33, 9, 41),
    (51, 19, 59, 27, 49, 17, 57, 25),
    (15, 47, 7, 39, 13, 45, 5, 37),
    (63, 31, 55, 23, 61, 29, 53, 21));

procedure Raster16ToRaster(Src: TRaster16; Dest: TRaster; Dither: THiDither;
  PatOffX, PatOffY: Integer);
var
  X, Y, W, H, Ch, V: Integer;
  S: PPixel16;
  D: PPixel;
  T: Integer;
  ErrCur, ErrNext, Tmp: TSingleArr;
  F, E: Single;

  function Chan16(const P: TPixel16; C: Integer): Word;
  begin
    case C of
      0: Chan16 := P.B;
      1: Chan16 := P.G;
    else
      Chan16 := P.R;
    end;
  end;

  procedure SetChan8(var P: TPixel; C: Integer; Value: Integer);
  begin
    if Value < 0 then Value := 0;
    if Value > 255 then Value := 255;
    case C of
      0: P.B := Value;
      1: P.G := Value;
    else
      P.R := Value;
    end;
  end;

begin
  W := Src.Width;
  H := Src.Height;
  if (Dest.Width <> W) or (Dest.Height <> H) then Dest.SetSize(W, H);
  if (W = 0) or (H = 0) then Exit;
  case Dither of
    hdOrdered:
      for Y := 0 to H - 1 do
      begin
        S := Src.PixelPtr(0, Y);
        D := Dest.PixelPtr(0, Y);
        for X := 0 to W - 1 do
        begin
          (* floor(v / 257 + t), t = (bayer + 0.5) / 64 - 0.5, in integers *)
          T := 2 * Bayer8[(Y + PatOffY) and 7, (X + PatOffX) and 7] + 1; (* 1..127, /128 *)
          D^.B := Min(255, (Integer(S^.B) * 128 + (T - 64) * 257 + 257 * 64) div (257 * 128));
          D^.G := Min(255, (Integer(S^.G) * 128 + (T - 64) * 257 + 257 * 64) div (257 * 128));
          D^.R := Min(255, (Integer(S^.R) * 128 + (T - 64) * 257 + 257 * 64) div (257 * 128));
          D^.A := GTo8[S^.A];
          Inc(S);
          Inc(D);
        end;
      end;
    hdDiffusion:
      begin
        for Y := 0 to H - 1 do
        begin
          S := Src.PixelPtr(0, Y);
          D := Dest.PixelPtr(0, Y);
          for X := 0 to W - 1 do
          begin
            D^.A := GTo8[S^.A];
            Inc(S);
            Inc(D);
          end;
        end;
        SetLength(ErrCur, W + 2);
        SetLength(ErrNext, W + 2);
        for Ch := 0 to 2 do
        begin
          for X := 0 to W + 1 do
          begin
            ErrCur[X] := 0;
            ErrNext[X] := 0;
          end;
          for Y := 0 to H - 1 do
          begin
            for X := 0 to W - 1 do
            begin
              F := Chan16(Src.FData[Y * W + X], Ch) / 257 + ErrCur[X + 1];
              V := Round(F);
              if V < 0 then V := 0;
              if V > 255 then V := 255;
              SetChan8(Dest.PixelPtr(X, Y)^, Ch, V);
              E := F - V;
              ErrCur[X + 2] := ErrCur[X + 2] + E * (7 / 16);
              ErrNext[X] := ErrNext[X] + E * (3 / 16);
              ErrNext[X + 1] := ErrNext[X + 1] + E * (5 / 16);
              ErrNext[X + 2] := ErrNext[X + 2] + E * (1 / 16);
            end;
            Tmp := ErrCur;
            ErrCur := ErrNext;
            ErrNext := Tmp;
            for X := 0 to W + 1 do ErrNext[X] := 0;
          end;
        end;
      end;
  else
    begin
      S := Src.PixelPtr(0, 0);
      D := Dest.PixelPtr(0, 0);
      for X := 0 to W * H - 1 do
      begin
        D^.B := GTo8[S^.B];
        D^.G := GTo8[S^.G];
        D^.R := GTo8[S^.R];
        D^.A := GTo8[S^.A];
        Inc(S);
        Inc(D);
      end;
    end;
  end;
end;

procedure RasterToRaster16(Src: TRaster; Dest: TRaster16);
var
  I, N: Integer;
  S: PPixel;
  D: PPixel16;
begin
  if (Dest.Width <> Src.Width) or (Dest.Height <> Src.Height) then
    Dest.SetSize(Src.Width, Src.Height);
  N := Src.Width * Src.Height;
  if N = 0 then Exit;
  S := Src.PixelPtr(0, 0);
  D := Dest.PixelPtr(0, 0);
  for I := 0 to N - 1 do
  begin
    D^.B := S^.B * 257;
    D^.G := S^.G * 257;
    D^.R := S^.R * 257;
    D^.A := S^.A * 257;
    Inc(S);
    Inc(D);
  end;
end;

function CountValues16(R: TRaster16; Channel: Integer): Integer;
var
  Seen: array of Boolean;
  I: Integer;
  V: Word;
begin
  SetLength(Seen, 65536);
  Result := 0;
  for I := 0 to High(R.FData) do
  begin
    case Channel of
      0: V := R.FData[I].B;
      1: V := R.FData[I].G;
      2: V := R.FData[I].R;
    else
      V := R.FData[I].A;
    end;
    if not Seen[V] then
    begin
      Seen[V] := True;
      Inc(Result);
    end;
  end;
end;

(* ====================================================================== *)
(* documents                                                               *)
(* ====================================================================== *)

function ObjHi(Obj: TImgObject): TRaster16;
begin
  if (Obj <> nil) and (Obj.Hi is TRaster16) then Result := TRaster16(Obj.Hi)
  else Result := nil;
end;

function HiDocIs16(Doc: TImgDocument): Boolean;
begin
  Result := (Doc <> nil) and Doc.IsHiBit;
end;

procedure HiUpdateProxy(Obj: TImgObject);
begin
  if Obj.Hi <> nil then Obj.Hi.ToRaster(Obj.Raster);
end;

procedure HiSetDocumentDepth(Doc: TImgDocument; Depth: Integer);
var
  I: Integer;
begin
  if Depth = 16 then
  begin
    if Doc.BitDepth = 16 then
    begin
      Doc.SyncHi;
      Exit;
    end;
    Doc.BitDepth := 16;
    try
      for I := 0 to Doc.Count - 1 do FreeAndNil(Doc[I].Hi);
      Doc.SyncHi; (* creates every Hi from its raster *)
    except
      Doc.BitDepth := 8;
      for I := 0 to Doc.Count - 1 do FreeAndNil(Doc[I].Hi);
      raise;
    end;
  end
  else
  begin
    if Doc.BitDepth = 16 then Doc.SyncHi;
    Doc.BitDepth := 8;
    for I := 0 to Doc.Count - 1 do FreeAndNil(Doc[I].Hi);
  end;
end;

function HiNewDocument(Hi: TRaster16; DPI: Integer): TImgDocument;
begin
  try
    Result := TImgDocument.Create(Hi.Width, Hi.Height, clTransparentPx);
  except
    Hi.Free;
    raise;
  end;
  Result.BitDepth := 16;
  Result[0].Hi := Hi;
  try
    Hi.ToRaster(Result[0].Raster);
  except
    Result.Free;
    raise;
  end;
  if DPI > 0 then Result.DPI := DPI;
  Result.Modified := False;
end;

procedure HiComposite(Doc: TImgDocument; Dest: TRaster16);
var
  I: Integer;
  Obj: TImgObject;
  Flat: TRaster;
begin
  Doc.SyncHi;
  Dest.SetSize(Doc.Width, Doc.Height);
  if Doc.NeedsGeneralCompositor then (* layers: groups, masks, clipping too *)
  begin
    (* adjustment layers are applied by the 8-bit compositor only: widen
       its result (the image is exact to 8 bits) *)
    Flat := TRaster.Create(Doc.Width, Doc.Height);
    try
      Doc.Composite(Flat, False);
      RasterToRaster16(Flat, Dest);
    finally
      Flat.Free;
    end;
    Exit;
  end;
  for I := 0 to Doc.Count - 1 do
  begin
    Obj := Doc[I];
    if Obj.Visible and (ObjHi(Obj) <> nil) then
      Dest.Draw(ObjHi(Obj), Obj.Left, Obj.Top, Obj.Opacity * 257, Obj.BlendMode);
  end;
end;

function HiFlattenDocument(Doc: TImgDocument): TRaster16;
var
  O: TImgObject;
begin
  if not HiDocIs16(Doc) then raise Exception.Create('HiFlattenDocument: not a 16-bit document');
  Doc.SyncHi;
  Result := TRaster16.Create(0, 0);
  try
    if Doc.Count = 1 then
    begin
      O := Doc[0];
      if (O.Left = 0) and (O.Top = 0) and (O.Raster.Width = Doc.Width) and
        (O.Raster.Height = Doc.Height) and (O.Opacity = 255) and O.Visible and
        (O.BlendMode = bmNormal) and (ObjHi(O) <> nil) then
      begin
        Result.Assign(ObjHi(O));
        Exit;
      end;
    end;
    HiComposite(Doc, Result);
  except
    Result.Free;
    raise;
  end;
end;

(* ====================================================================== *)
(* lookup tables                                                           *)
(* ====================================================================== *)

procedure HiIdentityLut(out L: THiLut);
var
  I: Integer;
begin
  SetLength(L, 65536);
  for I := 0 to 65535 do L[I] := I;
end;

procedure HiIdentityLuts(out L: THiLuts);
begin
  HiIdentityLut(L.R);
  HiIdentityLut(L.G);
  HiIdentityLut(L.B);
  HiIdentityLut(L.A);
end;

procedure HiComposeLut(const Inner, Outer: THiLut; var Res: THiLut);
var
  I: Integer;
  T: THiLut;
begin
  SetLength(T, 65536);
  for I := 0 to 65535 do T[I] := Outer[Inner[I]];
  Res := T;
end;

(* ImgTone.BuildLevelsLut's formula at X / 257 (X on the 16-bit scale,
   may be fractional); result on the 16-bit scale, clamped, not rounded *)
function HiLevelsF(const P: TLevelsParams; X: Double): Double;
var
  B, W: Integer;
  T, G: Double;
begin
  B := Min(Max(P.InBlack, 0), 254);
  W := Min(Max(P.InWhite, B + 1), 255);
  G := P.Gamma;
  if G < MinGamma then G := MinGamma;
  if G > MaxGamma then G := MaxGamma;
  T := (X / 257 - B) / (W - B);
  if T < 0 then T := 0;
  if T > 1 then T := 1;
  if (T > 0) and (T < 1) and (G <> 1) then T := Power(T, 1 / G);
  Result := (P.OutBlack + T * (P.OutWhite - P.OutBlack)) * 257;
  if Result < 0 then Result := 0;
  if Result > 65535 then Result := 65535;
end;

procedure HiLevelsLut(const P: TLevelsParams; out L: THiLut);
var
  I: Integer;
begin
  SetLength(L, 65536);
  for I := 0 to 65535 do L[I] := ClampD65535(HiLevelsF(P, I));
end;

(* channel then master, composed before rounding *)
procedure HiLevelsSetToLuts(const S: TLevelsSet; out L: THiLuts);

  procedure One(const P: TLevelsParams; var T: THiLut);
  var
    I: Integer;
  begin
    SetLength(T, 65536);
    for I := 0 to 65535 do T[I] := ClampD65535(HiLevelsF(S[tcMaster], HiLevelsF(P, I)));
  end;

begin
  One(S[tcRed], L.R);
  One(S[tcGreen], L.G);
  One(S[tcBlue], L.B);
  HiLevelsLut(S[tcAlpha], L.A);
end;

(* ImgTone's monotone spline at X / 257 (16-bit scale, fractional X),
   result on the 16-bit scale, clamped, not rounded *)
type
  THiCurveEval = record
    Identity: Boolean;
    Pts: TCurvePoints;
  end;

procedure HiCurvePrepare(const Pts: TCurvePoints; out E: THiCurveEval);
begin
  E.Pts := CurveNormalize(Pts);
  E.Identity := (Length(E.Pts) = 0) or CurveIsIdentity(Pts);
end;

function HiCurveF(const E: THiCurveEval; X: Double): Double;
begin
  if E.Identity then
    Result := X
  else
    Result := EvalCurve(E.Pts, X / 257) * 257;
  if Result < 0 then Result := 0;
  if Result > 65535 then Result := 65535;
end;

procedure HiCurveLut(const Pts: TCurvePoints; out L: THiLut);
var
  I: Integer;
  E: THiCurveEval;
begin
  SetLength(L, 65536);
  HiCurvePrepare(Pts, E);
  for I := 0 to 65535 do L[I] := ClampD65535(HiCurveF(E, I));
end;

procedure HiCurveSetToLuts(const S: TCurveSet; out L: THiLuts);
var
  M: THiCurveEval;

  procedure One(const Pts: TCurvePoints; var T: THiLut);
  var
    I: Integer;
    E: THiCurveEval;
  begin
    SetLength(T, 65536);
    HiCurvePrepare(Pts, E);
    if E.Identity then
      for I := 0 to 65535 do T[I] := ClampD65535(HiCurveF(M, I))
    else
      for I := 0 to 65535 do T[I] := ClampD65535(HiCurveF(M, HiCurveF(E, I)));
  end;

begin
  HiCurvePrepare(S.Points[tcMaster], M);
  One(S.Points[tcRed], L.R);
  One(S.Points[tcGreen], L.G);
  One(S.Points[tcBlue], L.B);
  HiCurveLut(S.Points[tcAlpha], L.A);
end;

function MaskAt(Mask: TMask; X, Y: Integer): Integer; inline;
begin
  if (X < 0) or (Y < 0) or (X >= Mask.Width) or (Y >= Mask.Height) then Result := 0
  else Result := Mask[X, Y];
end;

(* Q + (V - Q) * M / 255, rounded *)
function MixMask(Q, V, M: Integer): Word; inline;
var
  D: Integer;
begin
  D := (V - Q) * M;
  if D >= 0 then Result := Q + (D + 127) div 255
  else Result := Q - ((-D) + 127) div 255;
end;

procedure HiApplyLuts(R: TRaster16; Mask: TMask; OffX, OffY: Integer; const L: THiLuts);
var
  X, Y, M: Integer;
  P: PPixel16;
  UseMask: Boolean;
  Q: TPixel16;
begin
  if (R = nil) or (R.Width = 0) or (R.Height = 0) then Exit;
  UseMask := (Mask <> nil) and not Mask.IsEmpty;
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if UseMask then M := MaskAt(Mask, X + OffX, Y + OffY) else M := 255;
      if M = 255 then
      begin
        P^.R := L.R[P^.R];
        P^.G := L.G[P^.G];
        P^.B := L.B[P^.B];
        P^.A := L.A[P^.A];
      end
      else if M > 0 then
      begin
        Q := P^;
        P^.R := MixMask(Q.R, L.R[Q.R], M);
        P^.G := MixMask(Q.G, L.G[Q.G], M);
        P^.B := MixMask(Q.B, L.B[Q.B], M);
        P^.A := MixMask(Q.A, L.A[Q.A], M);
      end;
      Inc(P);
    end;
  end;
end;

(* ====================================================================== *)
(* 16-bit operations                                                       *)
(* ====================================================================== *)

procedure HiApplyLutsToObject(Doc: TImgDocument; Obj: TImgObject; const L: THiLuts);
var
  M: TMask;
begin
  Doc.SyncHi;
  if ObjHi(Obj) = nil then Exit;
  if Doc.HasSelection then M := Doc.Mask else M := nil;
  HiApplyLuts(ObjHi(Obj), M, Obj.Left, Obj.Top, L);
  HiUpdateProxy(Obj);
end;

function HiAutoToneObject(Doc: TImgDocument; Kind: TAutoTone; ClipPercent: Single): Boolean;
var
  H: TToneHistograms;
  S: TLevelsSet;
  L8: TToneLuts;
  L: THiLuts;
begin
  Result := False;
  if (Doc = nil) or (Doc.Active = nil) then Exit;
  Doc.SyncHi;
  ObjectHistogram(Doc, Doc.ActiveIndex, True, H);
  AutoToneLevels(H, Kind, ClipPercent, S);
  LevelsSetToLuts(S, L8);
  if LutsAreIdentity(L8) then Exit;
  HiLevelsSetToLuts(S, L);
  HiApplyLutsToObject(Doc, Doc.Active, L);
  Result := True;
end;

procedure HiDocToGrayscale(Doc: TImgDocument);
var
  I, K: Integer;
  R: TRaster16;
  V: Word;
begin
  Doc.SyncHi;
  for I := 0 to Doc.Count - 1 do
  begin
    R := ObjHi(Doc[I]);
    if R = nil then Continue;
    for K := 0 to High(R.FData) do
    begin
      V := Luminance16(R.FData[K]);
      R.FData[K].R := V;
      R.FData[K].G := V;
      R.FData[K].B := V;
    end;
    HiUpdateProxy(Doc[I]);
  end;
end;

procedure HiDocToDuotone(Doc: TImgDocument; const Ink, Paper: TPixel);
var
  I, K: Integer;
  R: TRaster16;
  V: Word;

  (* ImgTone.DuotoneLuts at full precision: 0 -> 0, 128 -> Mid, 255 -> Light *)
  function Ramp(Mid, Light: Integer; X: Double): Word;
  begin
    if X <= 128 then Ramp := ClampD65535(Mid * (X / 128) * 257)
    else Ramp := ClampD65535((Mid + (Light - Mid) * ((X - 128) / 127)) * 257);
  end;

begin
  Doc.SyncHi;
  for I := 0 to Doc.Count - 1 do
  begin
    R := ObjHi(Doc[I]);
    if R = nil then Continue;
    for K := 0 to High(R.FData) do
    begin
      V := Luminance16(R.FData[K]);
      R.FData[K].R := Ramp(Ink.R, Paper.R, V / 257);
      R.FData[K].G := Ramp(Ink.G, Paper.G, V / 257);
      R.FData[K].B := Ramp(Ink.B, Paper.B, V / 257);
    end;
    HiUpdateProxy(Doc[I]);
  end;
end;

procedure HiDocToSepia(Doc: TImgDocument);
begin
  HiDocToDuotone(Doc, SepiaInk, SepiaPaper);
end;

procedure HiFillObject(Doc: TImgDocument; Obj: TImgObject; const C: TPixel);
var
  R: TRaster16;
  X, Y, M: Integer;
  P: PPixel16;
  HasSel: Boolean;
  C16: TPixel16;
begin
  Doc.SyncHi;
  R := ObjHi(Obj);
  if R = nil then Exit;
  HasSel := Doc.HasSelection;
  C16 := Px8To16(C);
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if HasSel then M := MaskAt(Doc.Mask, X + Obj.Left, Y + Obj.Top) else M := 255;
      if M > 0 then BlendPixel16(P^, C16, bmNormal, M * 257);
      Inc(P);
    end;
  end;
  HiUpdateProxy(Obj);
end;

procedure HiClearObject(Doc: TImgDocument; Obj: TImgObject; FillBg: Boolean; const Bg: TPixel);
var
  R: TRaster16;
  X, Y, M: Integer;
  P: PPixel16;
  HasSel: Boolean;
begin
  if FillBg then
  begin
    HiFillObject(Doc, Obj, Bg);
    Exit;
  end;
  Doc.SyncHi;
  R := ObjHi(Obj);
  if R = nil then Exit;
  HasSel := Doc.HasSelection;
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if HasSel then M := MaskAt(Doc.Mask, X + Obj.Left, Y + Obj.Top) else M := 255;
      if M > 0 then P^.A := (Int64(P^.A) * (255 - M) + 127) div 255;
      Inc(P);
    end;
  end;
  HiUpdateProxy(Obj);
end;

(* ---------- Adjust effects in 16 bits ---------- *)

type
  THiFilterKind = (hfNone, hfBrightContrast, hfHSL, hfGamma, hfLevels, hfColorBalance,
    hfInvert, hfGrayscale, hfSepia, hfThreshold, hfPosterize, hfColorize, hfDesaturate,
    hfChannelMixer);

function FilterKind(Index: Integer): THiFilterKind;
var
  N: string;
begin
  Result := hfNone;
  if (Index < 0) or (Index >= FilterCount) then Exit;
  N := FilterInfo(Index).Name;
  if FilterInfo(Index).Category <> 'Adjust' then Exit;
  if N = 'Brightness/Contrast' then Result := hfBrightContrast
  else if N = 'Hue/Saturation/Lightness' then Result := hfHSL
  else if N = 'Gamma' then Result := hfGamma
  else if N = 'Levels' then Result := hfLevels
  else if N = 'Color Balance' then Result := hfColorBalance
  else if N = 'Invert' then Result := hfInvert
  else if N = 'Grayscale' then Result := hfGrayscale
  else if N = 'Sepia' then Result := hfSepia
  else if N = 'Threshold' then Result := hfThreshold
  else if N = 'Posterize' then Result := hfPosterize
  else if N = 'Colorize' then Result := hfColorize
  else if N = 'Desaturate' then Result := hfDesaturate
  else if N = 'Channel Mixer' then Result := hfChannelMixer;
end;

function HiFilterSupported(Index: Integer): Boolean;
begin
  Result := FilterKind(Index) <> hfNone;
end;

(* RGB (0..1) <-> HSL like ImgCore.RGBToHSL / HSLToRGB, in floating point *)
procedure RGBToHSLF(RF, GF, BF: Double; out H, S, L: Double);
var
  MaxC, MinC, D: Double;
begin
  MaxC := Max(RF, Max(GF, BF));
  MinC := Min(RF, Min(GF, BF));
  L := (MaxC + MinC) / 2;
  if MaxC = MinC then
  begin
    H := 0;
    S := 0;
    Exit;
  end;
  D := MaxC - MinC;
  if L > 0.5 then S := D / (2 - MaxC - MinC) else S := D / (MaxC + MinC);
  if MaxC = RF then
  begin
    H := (GF - BF) / D;
    if GF < BF then H := H + 6;
  end
  else if MaxC = GF then H := (BF - RF) / D + 2
  else H := (RF - GF) / D + 4;
  H := H * 60;
end;

function HueToRGBF(P, Q, T: Double): Double;
begin
  if T < 0 then T := T + 1;
  if T > 1 then T := T - 1;
  if T < 1 / 6 then Exit(P + (Q - P) * 6 * T);
  if T < 1 / 2 then Exit(Q);
  if T < 2 / 3 then Exit(P + (Q - P) * (2 / 3 - T) * 6);
  Result := P;
end;

procedure HSLToRGBF(H, S, L: Double; out RF, GF, BF: Double);
var
  Q, P: Double;
begin
  H := H - Floor(H / 360) * 360;
  if S <= 0 then
  begin
    RF := L; GF := L; BF := L;
    Exit;
  end;
  if L < 0.5 then Q := L * (1 + S) else Q := L + S - L * S;
  P := 2 * L - Q;
  RF := HueToRGBF(P, Q, H / 360 + 1 / 3);
  GF := HueToRGBF(P, Q, H / 360);
  BF := HueToRGBF(P, Q, H / 360 - 1 / 3);
end;

function ClampD(V, Lo, Hi: Double): Double; inline;
begin
  if V < Lo then Result := Lo
  else if V > Hi then Result := Hi
  else Result := V;
end;

(* a per-channel table from F(x), x and F on the 0..255 scale *)
type
  THiChannelFunc = function(X: Double; const P: array of Double; Ch: Integer): Double;

function FnBrightContrast(X: Double; const P: array of Double; Ch: Integer): Double;
begin
  Result := P[2] * (X - 128) + 128 + P[0];
end;

function FnGamma(X: Double; const P: array of Double; Ch: Integer): Double;
begin
  Result := 255 * Power(X / 255, 1 / P[0]);
end;

function FnLevels(X: Double; const P: array of Double; Ch: Integer): Double;
var
  T: Double;
begin
  T := ClampD((X - P[0]) / (P[1] - P[0]), 0, 1);
  Result := 255 * Power(T, 1 / P[2]);
end;

function FnColorBalance(X: Double; const P: array of Double; Ch: Integer): Double;
var
  W: Double;
begin
  W := 1.28 * (1 - 0.5 * Abs(X - 127.5) / 127.5);
  Result := X + P[Ch] * W;
end;

function FnInvert(X: Double; const P: array of Double; Ch: Integer): Double;
begin
  Result := 255 - X;
end;

function FnPosterize(X: Double; const P: array of Double; Ch: Integer): Double;
var
  N: Integer;
begin
  N := Round(P[0]);
  (* N equal bands of the input, as Photoshop (and the 8-bit filter) *)
  Result := Min(N - 1, Floor(X * N / 256)) * 255 / (N - 1);
end;

procedure BuildFuncLut(F: THiChannelFunc; const P: array of Double; Ch: Integer; out L: THiLut);
var
  I: Integer;
begin
  SetLength(L, 65536);
  for I := 0 to 65535 do L[I] := ClampD65535(F(I / 257, P, Ch) * 257);
end;

function HiApplyFilterRaster(Index: Integer; R: TRaster16; Mask: TMask; MaskOffX, MaskOffY: Integer;
  const P: array of Single; const Color: TPixel): Boolean;
var
  Kind: THiFilterKind;
  Info: TFilterInfo;
  Prm: array[0..2] of Double;
  FP: array[0..2] of Double;
  I, X, Y, M, N, V, A: Integer;
  L: THiLuts;
  UseLut, UseMask: Boolean;
  Orig: TRaster16;
  Px: TPixel16;
  Q: PPixel16;
  RF, GF, BF, H, S, LL, HC, SC, LC, NR, NG, NB, AF, CF, B: Double;
  Lum: Word;
begin
  Kind := FilterKind(Index);
  Result := Kind <> hfNone;
  if (not Result) or (R = nil) or (R.Width = 0) or (R.Height = 0) then Exit;
  Info := FilterInfo(Index);
  for I := 0 to 2 do
  begin
    if I < Info.ParamCount then
    begin
      if I <= High(P) then Prm[I] := P[I] else Prm[I] := Info.Params[I].DefValue;
      Prm[I] := ClampD(Prm[I], Info.Params[I].MinValue, Info.Params[I].MaxValue);
    end
    else
      Prm[I] := 0;
  end;
  UseMask := (Mask <> nil) and (Mask.Width > 0) and (Mask.Height > 0) and (not Mask.IsEmpty);
  Orig := nil;
  if UseMask then Orig := R.Clone;
  try
    UseLut := Kind in [hfBrightContrast, hfGamma, hfLevels, hfColorBalance, hfInvert, hfPosterize];
    if UseLut then
    begin
      HiIdentityLut(L.A);
      case Kind of
        hfBrightContrast:
          begin
            B := Prm[0] * 2.55;
            CF := Prm[1] * 2.55;
            if CF > 254 then CF := 254;
            FP[0] := B;
            FP[1] := 0;
            FP[2] := (259 * (CF + 255)) / (255 * (259 - CF));
            BuildFuncLut(FnBrightContrast, FP, 0, L.R);
          end;
        hfGamma:
          begin
            FP[0] := Max(0.01, Prm[0]);
            FP[1] := 0;
            FP[2] := 0;
            BuildFuncLut(FnGamma, FP, 0, L.R);
          end;
        hfLevels:
          begin
            FP[0] := Prm[0];
            FP[1] := Prm[1];
            if FP[1] < FP[0] + 1 then FP[1] := FP[0] + 1;
            FP[2] := Max(0.01, Prm[2]);
            BuildFuncLut(FnLevels, FP, 0, L.R);
          end;
        hfColorBalance:
          begin
            FP[0] := Prm[0];
            FP[1] := Prm[1];
            FP[2] := Prm[2];
            BuildFuncLut(FnColorBalance, FP, 0, L.R);
            BuildFuncLut(FnColorBalance, FP, 1, L.G);
            BuildFuncLut(FnColorBalance, FP, 2, L.B);
          end;
        hfInvert:
          begin
            FP[0] := 0; FP[1] := 0; FP[2] := 0;
            BuildFuncLut(FnInvert, FP, 0, L.R);
          end;
        hfPosterize:
          begin
            N := Round(Prm[0]);
            if N < 2 then N := 2;
            FP[0] := N; FP[1] := 0; FP[2] := 0;
            BuildFuncLut(FnPosterize, FP, 0, L.R);
          end;
      end;
      if Kind <> hfColorBalance then
      begin
        L.G := L.R;
        L.B := L.R;
      end;
      HiApplyLuts(R, nil, 0, 0, L);
    end
    else
    begin
      if Kind = hfColorize then RGBToHSLF(Color.R / 255, Color.G / 255, Color.B / 255, HC, SC, LC)
      else
      begin
        HC := 0; SC := 0; LC := 0;
      end;
      A := Round(Prm[0] * 2.55);
      for I := 0 to High(R.FData) do
      begin
        Q := @R.FData[I];
        Px := Q^;
        case Kind of
          hfHSL:
            begin
              RGBToHSLF(Px.R / 65535, Px.G / 65535, Px.B / 65535, H, S, LL);
              H := H + Prm[0];
              if Prm[1] >= 0 then S := S + (1 - S) * Prm[1] / 100
              else S := S * (1 + Prm[1] / 100);
              if Prm[2] >= 0 then LL := LL + (1 - LL) * Prm[2] / 100
              else LL := LL * (1 + Prm[2] / 100);
              HSLToRGBF(H, ClampD(S, 0, 1), ClampD(LL, 0, 1), RF, GF, BF);
              Q^.R := ClampD65535(RF * 65535);
              Q^.G := ClampD65535(GF * 65535);
              Q^.B := ClampD65535(BF * 65535);
            end;
          hfGrayscale:
            begin
              Lum := Luminance16(Px);
              Q^.R := Lum; Q^.G := Lum; Q^.B := Lum;
            end;
          hfSepia:
            begin
              AF := Prm[0] / 100;
              NR := 0.393 * Px.R + 0.769 * Px.G + 0.189 * Px.B;
              NG := 0.349 * Px.R + 0.686 * Px.G + 0.168 * Px.B;
              NB := 0.272 * Px.R + 0.534 * Px.G + 0.131 * Px.B;
              Q^.R := ClampD65535(Px.R + (NR - Px.R) * AF);
              Q^.G := ClampD65535(Px.G + (NG - Px.G) * AF);
              Q^.B := ClampD65535(Px.B + (NB - Px.B) * AF);
            end;
          hfThreshold:
            begin
              if Luminance16(Px) >= Round(Prm[0]) * 257 then V := 65535 else V := 0;
              Q^.R := V; Q^.G := V; Q^.B := V;
            end;
          hfColorize:
            begin
              AF := Prm[0] / 100;
              RGBToHSLF(Px.R / 65535, Px.G / 65535, Px.B / 65535, H, S, LL);
              HSLToRGBF(HC, SC, LL, NR, NG, NB);
              Q^.R := ClampD65535(Px.R + (NR * 65535 - Px.R) * AF);
              Q^.G := ClampD65535(Px.G + (NG * 65535 - Px.G) * AF);
              Q^.B := ClampD65535(Px.B + (NB * 65535 - Px.B) * AF);
            end;
          hfDesaturate:
            begin
              Lum := Luminance16(Px);
              Q^.R := Px.R + ((Integer(Lum) - Px.R) * A) div 255;
              Q^.G := Px.G + ((Integer(Lum) - Px.G) * A) div 255;
              Q^.B := Px.B + ((Integer(Lum) - Px.B) * A) div 255;
            end;
          hfChannelMixer:
            begin
              Q^.R := ClampD65535(Px.R + Prm[0] / 100 * (Integer(Px.G) - Px.R));
              Q^.G := ClampD65535(Px.G + Prm[1] / 100 * (Integer(Px.B) - Px.G));
              Q^.B := ClampD65535(Px.B + Prm[2] / 100 * (Integer(Px.R) - Px.B));
            end;
        end;
      end;
    end;
    if UseMask then
      for Y := 0 to R.Height - 1 do
        for X := 0 to R.Width - 1 do
        begin
          M := MaskAt(Mask, X + MaskOffX, Y + MaskOffY);
          if M = 255 then Continue;
          Q := R.PixelPtr(X, Y);
          Px := Orig.FData[Y * R.Width + X];
          if M = 0 then Q^ := Px
          else
          begin
            Q^.R := MixMask(Px.R, Q^.R, M);
            Q^.G := MixMask(Px.G, Q^.G, M);
            Q^.B := MixMask(Px.B, Q^.B, M);
            Q^.A := MixMask(Px.A, Q^.A, M);
          end;
        end;
  finally
    Orig.Free;
  end;
end;

function HiApplyFilter(Doc: TImgDocument; Obj: TImgObject; Index: Integer;
  const P: array of Single; const Color: TPixel): Boolean;
var
  M: TMask;
begin
  Result := False;
  if (not HiDocIs16(Doc)) or (not HiFilterSupported(Index)) then Exit;
  Doc.SyncHi;
  if ObjHi(Obj) = nil then Exit;
  if Doc.HasSelection then M := Doc.Mask else M := nil;
  Result := HiApplyFilterRaster(Index, ObjHi(Obj), M, Obj.Left, Obj.Top, P, Color);
  if Result then HiUpdateProxy(Obj);
end;

(* ---------- object transforms ---------- *)

function HiIsExactTransform(const T: TObjTransform): Boolean;
var
  A, CS, SN: Double;

  function IsUnitOrZero(V: Double): Boolean;
  begin
    IsUnitOrZero := (Abs(V) < 1E-9) or (Abs(Abs(V) - 1) < 1E-9);
  end;

begin
  A := T.Angle * Pi / 180;
  CS := Cos(A);
  SN := Sin(A);
  Result := (Abs(Abs(T.ScaleX) - 1) < 1E-9) and (Abs(Abs(T.ScaleY) - 1) < 1E-9) and
    IsUnitOrZero(CS) and IsUnitOrZero(SN);
end;

procedure HiTransformObject(Doc: TImgDocument; Obj: TImgObject; const T: TObjTransform;
  Quality: TResampleQuality);
var
  Hi: TRaster16;
  Parts: array[0..2] of TRaster;
  Outs: array[0..2] of TRaster;
  OldL, OldT, NL, NT, I, K, N: Integer;
  S: PPixel16;
  Ok: Boolean;
begin
  if Doc <> nil then Doc.SyncHi;
  Hi := ObjHi(Obj);
  OldL := Obj.Left;
  OldT := Obj.Top;
  if (Hi = nil) or not HiIsExactTransform(T) then
  begin
    TransformObject(Obj, T, Quality);
    Exit;
  end;
  (* An exact quarter turn / flip copies pixels one to one, so the 16 bits
     can travel through the 8-bit transform as three opaque byte rasters:
     high bytes of B, G, R; low bytes of B, G, R; high and low byte of A. *)
  for K := 0 to 2 do
  begin
    Parts[K] := nil;
    Outs[K] := nil;
  end;
  try
    N := Hi.Width * Hi.Height;
    for K := 0 to 2 do Parts[K] := TRaster.Create(Hi.Width, Hi.Height);
    S := Hi.DataPtr;
    for I := 0 to N - 1 do
    begin
      Parts[0].Data[I] := MakePixel(S^.R shr 8, S^.G shr 8, S^.B shr 8, 255);
      Parts[1].Data[I] := MakePixel(S^.R and $FF, S^.G and $FF, S^.B and $FF, 255);
      Parts[2].Data[I] := MakePixel(S^.A shr 8, S^.A and $FF, 0, 255);
      Inc(S);
    end;
    TransformObject(Obj, T, Quality);
    Ok := True;
    for K := 0 to 2 do
    begin
      Outs[K] := TransformRaster(Parts[K], OldL, OldT, T, rqNearest, NL, NT);
      if (Outs[K].Width <> Obj.Raster.Width) or (Outs[K].Height <> Obj.Raster.Height) then Ok := False;
    end;
    if Ok then
    begin
      Hi.SetSize(Obj.Raster.Width, Obj.Raster.Height);
      S := Hi.DataPtr;
      for I := 0 to Hi.Width * Hi.Height - 1 do
      begin
        S^.R := (Outs[0].Data[I].R shl 8) or Outs[1].Data[I].R;
        S^.G := (Outs[0].Data[I].G shl 8) or Outs[1].Data[I].G;
        S^.B := (Outs[0].Data[I].B shl 8) or Outs[1].Data[I].B;
        S^.A := (Outs[2].Data[I].R shl 8) or Outs[2].Data[I].G;
        Inc(S);
      end;
      (* pixels the transform could not copy exactly are picked up by SyncHi *)
    end;
  finally
    for K := 0 to 2 do
    begin
      Parts[K].Free;
      Outs[K].Free;
    end;
  end;
  if Doc <> nil then Doc.SyncHi;
end;

(* ====================================================================== *)
(* .fxp chunks                                                             *)
(* ====================================================================== *)

procedure WI32(S: TStream; V: Integer);
var
  A: array[0..3] of Byte;
begin
  A[0] := V and $FF;
  A[1] := (V shr 8) and $FF;
  A[2] := (V shr 16) and $FF;
  A[3] := (V shr 24) and $FF;
  S.WriteBuffer(A, 4);
end;

function RI32(const B: TBytes; P: Integer): Integer;
begin
  Result := Integer(Cardinal(B[P]) or (Cardinal(B[P + 1]) shl 8) or (Cardinal(B[P + 2]) shl 16) or
    (Cardinal(B[P + 3]) shl 24));
end;

function ChanOf(const P: TPixel16; C: Integer): Word; inline;
begin
  case C of
    0: Result := P.B;
    1: Result := P.G;
    2: Result := P.R;
  else
    Result := P.A;
  end;
end;

procedure SetChanOf(var P: TPixel16; C: Integer; V: Word); inline;
begin
  case C of
    0: P.B := V;
    1: P.G := V;
    2: P.R := V;
  else
    P.A := V;
  end;
end;

procedure HiEncodeObjectChunk(Obj: TImgObject; Index: Integer; M: TStream);
var
  R: TRaster16;
  N, C, X, Y, Base: Integer;
  Raw, Zipped: TBytes;
  Prev, V, D: Word;
  B: Byte;
begin
  R := ObjHi(Obj);
  if R = nil then Exit;
  N := R.Width * R.Height;
  WI32(M, Index);
  WI32(M, R.Width);
  WI32(M, R.Height);
  B := 1;
  M.WriteBuffer(B, 1);
  SetLength(Raw, Int64(N) * 8);
  for C := 0 to 3 do
  begin
    Base := C * 2 * N;
    for Y := 0 to R.Height - 1 do
    begin
      Prev := 0;
      for X := 0 to R.Width - 1 do
      begin
        V := ChanOf(R.FData[Y * R.Width + X], C);
        D := (Integer(V) - Prev) and $FFFF;
        Prev := V;
        Raw[Base + Y * R.Width + X] := D shr 8;
        Raw[Base + N + Y * R.Width + X] := D and $FF;
      end;
    end;
  end;
  Zipped := ZCompress(Raw, 6);
  WI32(M, Length(Zipped));
  if Length(Zipped) > 0 then M.WriteBuffer(Zipped[0], Length(Zipped));
end;

procedure HiDecodeObjectChunk(Doc: TImgDocument; const Payload: TBytes);
var
  Idx, W, H, Len, N, C, X, Y, Base: Integer;
  Raw: TBytes;
  R: TRaster16;
  Obj: TImgObject;
  Prev, D: Word;
  I: Integer;
  Px: TPixel16;
  Ok: Boolean;
begin
  if Length(Payload) < 17 then Exit;
  Idx := RI32(Payload, 0);
  W := RI32(Payload, 4);
  H := RI32(Payload, 8);
  if Payload[12] <> 1 then Exit;
  Len := RI32(Payload, 13);
  if (Len < 0) or (Len > Length(Payload) - 17) then Exit;
  if (Idx < 0) or (Idx >= Doc.Count) then Exit;
  Obj := Doc[Idx];
  if (W <> Obj.Raster.Width) or (H <> Obj.Raster.Height) then Exit;
  N := W * H;
  try
    Raw := ZDecompressBuf(Payload, 17, Len, N * 8, False);
  except
    Exit; (* a damaged chunk: the object stays at 8 bits *)
  end;
  if Length(Raw) < N * 8 then Exit;
  R := TRaster16.Create(W, H);
  try
    for C := 0 to 3 do
    begin
      Base := C * 2 * N;
      for Y := 0 to H - 1 do
      begin
        Prev := 0;
        for X := 0 to W - 1 do
        begin
          D := (Word(Raw[Base + Y * W + X]) shl 8) or Raw[Base + N + Y * W + X];
          Prev := (Integer(Prev) + D) and $FFFF;
          SetChanOf(R.FData[Y * W + X], C, Prev);
        end;
      end;
    end;
    (* the 16-bit data must belong to the stored 8-bit pixels *)
    Ok := True;
    for I := 0 to N - 1 do
    begin
      Px := R.FData[I];
      if (GTo8[Px.B] <> Obj.Raster.Data[I].B) or (GTo8[Px.G] <> Obj.Raster.Data[I].G) or
        (GTo8[Px.R] <> Obj.Raster.Data[I].R) or (GTo8[Px.A] <> Obj.Raster.Data[I].A) then
      begin
        Ok := False;
        Break;
      end;
    end;
    if not Ok then Exit;
    Obj.Hi.Free;
    Obj.Hi := R;
    R := nil;
  finally
    R.Free;
  end;
end;

initialization
  InitTables;
  HiRasterClass := TRaster16;
end.
