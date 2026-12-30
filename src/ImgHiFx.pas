unit ImgHiFx;

(*
  FMXPaint - effects and resampling at 16 bits per channel.

  The effect kernels of ImgFilters (ImgFxBody.inc) and the transform
  kernels of ImgTransform (ImgXfBody.inc) are written once against a small
  set of names (TFxRaster, TFxPixel, TFxChan, FXMAX, FXS, ClampFx...). The
  8-bit units compile them with TRaster / Byte / 255; this unit compiles
  the very same source with TRaster16 / Word / 65535, so every effect and
  every resampling transform has one implementation serving both depths.

  - Parameters keep their 0..255 meaning: a threshold T compares against
    T * 257 (FxThrGE / FxThrGT pick the 16-bit value whose rounding to 8
    bits crosses T), lengths are in pixels as before.
  - Random effects (Add Noise, Crystallize) draw the same sequence as at 8
    bits, so their 16-bit result rounds to about the 8-bit one.
  - Accumulators are Int64 here (TFxAcc), Integer at 8 bits.
  - The Adjust effects ImgHiBit already maps exactly (levels, HSL, ...)
    stay there; ImgHiBit.HiApplyFilterRaster falls back to HiFxApplyFilter
    for every other effect.

  Not here: the 8bf plug-in host (FPPlugins) and batch processing
  (ImgBatch) work on 8-bit rasters only.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}
{$DEFINE FX16}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgTransform, ImgWarp, ImgHiBit,
  ImgShadowHigh; (* adjmore *)

(* True when ImgFilters effect Index has a 16-bit kernel in this unit *)
function HiFxSupported(Index: Integer): Boolean;
(* Runs ImgFilters effect Index on R at 16 bits; Mask, offsets, parameters
   and progress exactly as ImgFilters.ApplyFilter (the 8-bit mask blends
   at full precision). False (R untouched) when there is no 16-bit kernel. *)
function HiFxApplyFilter(Index: Integer; R: TRaster16; Mask: TMask; MaskOffX, MaskOffY: Integer;
  const P: array of Single; const Color: TPixel; Progress: TFilterProgress = nil): Boolean;

(* 16-bit counterparts of the ImgFilters helpers *)
procedure HiFxGaussianBlur(R: TRaster16; Sigma: Single);
procedure HiFxBoxBlur(R: TRaster16; Radius: Integer);
procedure HiFxMedian(Src, Dst: TRaster16; Radius: Integer);

(* ImgTransform.TransformRaster at 16 bits: same geometry (output size and
   NewLeft / NewTop are identical to the 8-bit call), same sampling *)
function TransformRaster16(Src: TRaster16; SrcLeft, SrcTop: Integer; const T: TObjTransform;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster16;
(* Transforms Obj (any scale / angle) keeping 16 bits: Obj.Hi is resampled,
   the proxy is rebuilt from it. An object without Hi gets the 8-bit
   ImgTransform.TransformObject. Doc may be nil; it is synchronised first. *)
procedure HiFxTransformObject(Doc: TImgDocument; Obj: TImgObject; const T: TObjTransform;
  Quality: TResampleQuality);
(* ImgTransform.ResizeObject keeping 16 bits (top-left fixed) *)
procedure HiFxResizeObject(Doc: TImgDocument; Obj: TImgObject; NewW, NewH: Integer;
  Quality: TResampleQuality);

(* ImgWarp's resampling at 16 bits: same geometry as the 8-bit calls *)
function PerspectiveWarp16(Src: TRaster16; SrcLeft, SrcTop: Integer; const Corners: TWarpQuad;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster16;
function MeshWarp16(Src: TRaster16; const Mesh: TWarpMesh; Quality: TResampleQuality;
  out OffX, OffY: Integer): TRaster16;
function LensCorrect16(Src: TRaster16; K1, K2, Scale: Single; Quality: TResampleQuality): TRaster16;
function StraightenRaster16(Src: TRaster16; AngleDeg: Single; AutoCrop: Boolean;
  Quality: TResampleQuality): TRaster16;
(* Replaces the 16-bit data of Obj by R (taken over) at (NewLeft, NewTop)
   and rebuilds the proxy. False (R freed, Obj untouched) when R is empty. *)
function HiFxReplaceObject(Obj: TImgObject; R: TRaster16; NewLeft, NewTop: Integer): Boolean;

implementation

type
  TFParams = array[0..2] of Single;
  THiFilterProc = procedure(R: TRaster16; const P: TFParams; const C: TPixel);
  TIntArr = array of Integer;
  TSingleArr = array of Single;
  TMaskRow = array[0..MaxInt div 2] of Byte;
  PMaskRow = ^TMaskRow;

(* ======================================================================
   The TFx names at 16 bits per channel
   ====================================================================== *)

type
  TFxRaster = TRaster16;
  TFxPixel = TPixel16;
  PFxPixel = PPixel16;
  PFxRow = PPixel16Array;
  TFxChan = Word;
  PFxChan = PWord;
  TFxChanArr = array[0..(MaxInt div 2) - 1] of Word;
  PFxChanArr = ^TFxChanArr;
  TFxPix4 = array[0..3] of Word;
  PFxPix4 = ^TFxPix4;
  TFxPlane = array of Word;
  TFxLut = array of Word;
  TFxRowTable = array of PPixel16Array;
  TFxAcc = Int64;
  TFxAccArr = array of Int64;
  TFxHist = array of Integer;
  TFxMedHist = array of Integer;

const
  FXMAX = 65535;
  FXS = 257;
  FXBITS = 16;
  FXHALF = 32767;
  FXBOXONE = 16777216;
  FXBOXHALF = 8388608;
  FXBOXSHIFT = 24;
  FxTransparent: TPixel16 = (B: 0; G: 0; R: 0; A: 0);

var
  GProgress: TFilterProgress;
  GLastPct: Integer;
  GSeed: Cardinal;
  GHiProcs: array of THiFilterProc;

function ClampFx(V: Single): Word; inline;
begin
  if V <= 0 then Result := 0
  else if V >= 65535 then Result := 65535
  else Result := Round(V);
end;

function ClampFxI(V: Int64): Word; inline;
begin
  if V < 0 then Result := 0
  else if V > 65535 then Result := 65535
  else Result := V;
end;

function FxLum(const P: TPixel16): Word; inline;
begin
  Result := Luminance16(P);
end;

function FxColor(const C: TPixel): TPixel16; inline;
begin
  Result := Px8To16(C);
end;

(* "value >= T" on the 0..255 scale holds for exactly the 16-bit values
   whose rounding to 8 bits (round(v / 257)) is >= T; likewise for ">" *)
function FxThrGE(T: Integer): Integer; inline;
begin
  Result := T * 257 - 128;
end;

function FxThrGT(T: Integer): Integer; inline;
begin
  Result := T * 257 + 128;
end;

procedure FxLutInit(var L: TFxLut); inline;
begin
  SetLength(L, 65536);
end;

procedure FxHistInit(var H: TFxHist); inline;
begin
  SetLength(H, 65536);
end;

procedure FxMedHistInit(var H: TFxMedHist); inline;
begin
  SetLength(H, 4 * 65536);
end;

{$I ImgFxBody.inc}

{$I ImgXfBody.inc}

{$I ImgWarpBody.inc}

(* ======================================================================
   Registry: the 16-bit kernel of each ImgFilters effect, by name
   ====================================================================== *)

procedure Reg(const Name: string; Proc: THiFilterProc);
var
  I: Integer;
begin
  I := FindFilter(Name);
  if I < 0 then Exit;
  if Length(GHiProcs) < FilterCount then SetLength(GHiProcs, FilterCount);
  GHiProcs[I] := Proc;
end;

(* ---- adjmore: Shadows/Highlights at 16 bits ---- *)
procedure FltShadowHigh16(R: TRaster16; const P: TFParams; const C: TPixel);
begin
  if R.Width * R.Height > 0 then
    ShApply16(R.PixelPtr(0, 0), R.Width, R.Height, ShFilterSettings(P[0], P[1], P[2]));
end;
(* ---- end adjmore ---- *)

procedure RegisterHiFilters;
var
  I: Integer;
begin
  SetLength(GHiProcs, FilterCount);
  for I := 0 to High(GHiProcs) do GHiProcs[I] := nil;
  (* Adjust (the others: ImgHiBit) *)
  Reg('Equalize', FltEqualize);
  Reg('Auto Contrast', FltAutoContrast);
  (* Blur *)
  Reg('Gaussian Blur', FltGaussian);
  Reg('Box Blur', FltBoxBlur);
  Reg('Motion Blur', FltMotionBlur);
  Reg('Zoom Blur', FltZoomBlur);
  Reg('Smart Blur', FltSmartBlur);
  Reg('Median', FltMedian);
  (* Sharpen *)
  Reg('Sharpen', FltSharpen);
  Reg('Unsharp Mask', FltUnsharp);
  (* Edge *)
  Reg('Find Edges', FltFindEdges);
  Reg('Emboss', FltEmboss);
  Reg('Trace Contour', FltOutline);
  Reg('Laplacian', FltLaplacian);
  (* Noise *)
  Reg('Add Noise', FltAddNoise);
  Reg('Despeckle', FltDespeckle);
  Reg('Dust & Scratches', FltDustScratches);
  (* Artistic *)
  Reg('Oil Paint', FltOilPaint);
  Reg('Watercolor', FltWatercolor);
  Reg('Pencil Sketch', FltPencilSketch);
  Reg('Charcoal', FltCharcoal);
  Reg('Mosaic', FltMosaic);
  Reg('Crystallize', FltCrystallize);
  Reg('Posterized Cartoon', FltCartoon);
  Reg('Glowing Edges', FltGlowingEdges);
  Reg('Halftone', FltHalftone);
  (* Distort *)
  Reg('Swirl', FltSwirl);
  Reg('Pinch/Bulge', FltPinch);
  Reg('Ripple', FltRipple);
  Reg('Spherize', FltSpherize);
  Reg('Polar Coordinates', FltPolar);
  Reg('Offset', FltOffset);
  Reg('Tile', FltTile);
  (* Stylize *)
  Reg('Solarize', FltSolarize);
  Reg('Bevel', FltBevel);
  Reg('Drop Shadow', FltDropShadow);
  Reg('Glow', FltGlow);
  Reg('Vignette', FltVignette);
  Reg('Lens Flare', FltLensFlare);
  Reg('Canvas Texture', FltTexture);
  (* Web *)
  Reg('Button Bevel', FltButtonBevel);
  Reg('Web-safe Palette', FltWebSafe);
  Reg(ShFilterName, FltShadowHigh16); (* adjmore *)
end;

function HiFxSupported(Index: Integer): Boolean;
begin
  Result := (Index >= 0) and (Index < Length(GHiProcs)) and Assigned(GHiProcs[Index]);
end;

(* Q + (V - Q) * M / 255, rounded *)
function MixM(Q, V, M: Integer): Word; inline;
var
  D: Integer;
begin
  D := (V - Q) * M;
  if D >= 0 then Result := Q + (D + 127) div 255
  else Result := Q - ((-D) + 127) div 255;
end;

function HiFxApplyFilter(Index: Integer; R: TRaster16; Mask: TMask; MaskOffX, MaskOffY: Integer;
  const P: array of Single; const Color: TPixel; Progress: TFilterProgress): Boolean;
var
  Info: TFilterInfo;
  Prm: TFParams;
  I, X, Y, MX, MY, M: Integer;
  Orig: TRaster16;
  UseMask: Boolean;
  Row, ORow: PPixel16Array;
  MRow: PMaskRow;
begin
  Result := HiFxSupported(Index) and (R <> nil);
  if not Result then Exit;
  GProgress := Progress;
  GLastPct := -1;
  if Assigned(GProgress) then
  begin
    GLastPct := 0;
    GProgress(0);
  end;
  try
    if (R.Width > 0) and (R.Height > 0) then
    begin
      Info := FilterInfo(Index);
      for I := 0 to 2 do
      begin
        if I < Info.ParamCount then
        begin
          if I <= High(P) then Prm[I] := P[I] else Prm[I] := Info.Params[I].DefValue;
          Prm[I] := ClampF(Prm[I], Info.Params[I].MinValue, Info.Params[I].MaxValue);
        end
        else
          Prm[I] := 0;
      end;
      UseMask := (Mask <> nil) and (Mask.Width > 0) and (Mask.Height > 0) and (not Mask.IsEmpty);
      Orig := nil;
      if UseMask then Orig := R.Clone;
      try
        GHiProcs[Index](R, Prm, Color);
        if UseMask then
          for Y := 0 to R.Height - 1 do
          begin
            Row := R.Scanline(Y);
            ORow := Orig.Scanline(Y);
            MY := Y + MaskOffY;
            if (MY < 0) or (MY >= Mask.Height) then
            begin
              Move(ORow^[0], Row^[0], R.Width * SizeOf(TPixel16));
              Continue;
            end;
            MRow := PMaskRow(Mask.RowPtr(MY));
            for X := 0 to R.Width - 1 do
            begin
              MX := X + MaskOffX;
              if (MX < 0) or (MX >= Mask.Width) then M := 0
              else M := MRow^[MX];
              if M = 0 then Row^[X] := ORow^[X]
              else if M < 255 then
              begin
                Row^[X].R := MixM(ORow^[X].R, Row^[X].R, M);
                Row^[X].G := MixM(ORow^[X].G, Row^[X].G, M);
                Row^[X].B := MixM(ORow^[X].B, Row^[X].B, M);
                Row^[X].A := MixM(ORow^[X].A, Row^[X].A, M);
              end;
            end;
          end;
      finally
        Orig.Free;
      end;
    end;
  finally
    if Assigned(GProgress) then GProgress(100);
    GProgress := nil;
  end;
end;

procedure HiFxGaussianBlur(R: TRaster16; Sigma: Single);
begin
  GaussianBlurRaster(R, Sigma);
end;

procedure HiFxBoxBlur(R: TRaster16; Radius: Integer);
begin
  BoxBlurRaster(R, Radius);
end;

procedure HiFxMedian(Src, Dst: TRaster16; Radius: Integer);
begin
  MedianRaster(Src, Dst, Radius);
end;

(* ======================================================================
   Transforms
   ====================================================================== *)

function TransformRaster16(Src: TRaster16; SrcLeft, SrcTop: Integer; const T: TObjTransform;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster16;
begin
  Result := TransformRaster(Src, SrcLeft, SrcTop, T, Quality, NewLeft, NewTop);
end;

procedure HiFxTransformObject(Doc: TImgDocument; Obj: TImgObject; const T: TObjTransform;
  Quality: TResampleQuality);
var
  Hi, R: TRaster16;
  NL, NT: Integer;
begin
  if (Obj = nil) or (Obj.Raster = nil) then Exit;
  if Assigned(ObjTransformHook) and ObjTransformHook(Doc, Obj, T) then Exit; (* textplus *)
  if Doc <> nil then Doc.SyncHi;
  Hi := ObjHi(Obj);
  if Hi = nil then
  begin
    ImgTransform.TransformObject(Obj, T, Quality);
    Exit;
  end;
  R := TransformRaster(Hi, Obj.Left, Obj.Top, T, Quality, NL, NT);
  try
    Hi.Assign(R);
  finally
    R.Free;
  end;
  Obj.Left := NL;
  Obj.Top := NT;
  HiUpdateProxy(Obj);
end;

procedure HiFxResizeObject(Doc: TImgDocument; Obj: TImgObject; NewW, NewH: Integer;
  Quality: TResampleQuality);
var
  T: TObjTransform;
begin
  if (Obj = nil) or (NewW < 1) or (NewH < 1) then Exit;
  if (Obj.Raster.Width = 0) or (Obj.Raster.Height = 0) then Exit;
  if (NewW = Obj.Raster.Width) and (NewH = Obj.Raster.Height) then Exit;
  T := IdentityTransform(Obj.Left, Obj.Top);
  T.ScaleX := NewW / Obj.Raster.Width;
  T.ScaleY := NewH / Obj.Raster.Height;
  HiFxTransformObject(Doc, Obj, T, Quality);
end;

function PerspectiveWarp16(Src: TRaster16; SrcLeft, SrcTop: Integer; const Corners: TWarpQuad;
  Quality: TResampleQuality; out NewLeft, NewTop: Integer): TRaster16;
begin
  Result := PerspectiveWarp(Src, SrcLeft, SrcTop, Corners, Quality, NewLeft, NewTop);
end;

function MeshWarp16(Src: TRaster16; const Mesh: TWarpMesh; Quality: TResampleQuality;
  out OffX, OffY: Integer): TRaster16;
begin
  Result := MeshWarp(Src, Mesh, Quality, OffX, OffY);
end;

function LensCorrect16(Src: TRaster16; K1, K2, Scale: Single; Quality: TResampleQuality): TRaster16;
begin
  Result := LensCorrect(Src, K1, K2, Scale, Quality);
end;

function StraightenRaster16(Src: TRaster16; AngleDeg: Single; AutoCrop: Boolean;
  Quality: TResampleQuality): TRaster16;
begin
  Result := StraightenRaster(Src, AngleDeg, AutoCrop, Quality);
end;

function HiFxReplaceObject(Obj: TImgObject; R: TRaster16; NewLeft, NewTop: Integer): Boolean;
begin
  Result := (Obj <> nil) and (ObjHi(Obj) <> nil) and (R <> nil) and (R.Width > 0) and (R.Height > 0);
  if Result then
  begin
    ObjHi(Obj).Assign(R);
    Obj.Left := NewLeft;
    Obj.Top := NewTop;
    HiUpdateProxy(Obj);
  end;
  R.Free;
end;

initialization
  RegisterHiFilters;

end.
