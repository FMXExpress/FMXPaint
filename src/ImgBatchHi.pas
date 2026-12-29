unit ImgBatchHi;

(*
  FMXPaint - batch processing at 16 bits per channel (hiperf).

  ImgBatch.TBatchRunner keeps a 16-bit source (PNG, TIFF, PSD/PSB, .fxp,
  AVIF with more than 8 bits) at 16 bits through every step:
  - resize: ImgHiFx's 16-bit resampling (bicubic, as the 8-bit step);
  - canvas size, frame, rotate, flip: the TRaster16 operations;
  - effects, Auto Levels, Grayscale: the 16-bit effects (ImgHiBit / ImgHiFx);
  - Run Macro: the macro is played on a one-object 16-bit document (the
    macro commands have 16-bit paths) and flattened back at 16 bits.
  The result is saved at 16 bits when the output format has a 16-bit form
  (PNG, TIFF, PSD, PSB, .fxp); for any other format it is rounded to 8 bits
  and the file's result message says so.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgFile, ImgHiBit, ImgMacro, ImgBatch;

(* the output format keeps 16 bits per channel *)
function BatchExtKeeps16(const Ext: string): Boolean;
(* the input format can hold more than 8 bits per channel *)
function BatchExtMayBe16(const Ext: string): Boolean;
(* loads FileName through ImgFile: a 16-bit image into R16, any other into R
   (as ImgFile.LoadRasterFromFile gives it). False (both nil) when the
   extension cannot hold 16 bits or ImgFile cannot read it: the caller
   uses its 8-bit loaders. *)
function BatchLoadKeep16(const FileName: string; out R: TRaster; out R16: TRaster16): Boolean;
(* one step on a 16-bit image (bsConvert / bsRename / bsMacro: nothing) *)
procedure ApplyBatchStepHi(Step: TBatchStep; R: TRaster16);
(* plays Macro on R at 16 bits (one-object document, flattened back) *)
procedure ApplyMacroToRasterHi(Macro: TMacro; R: TRaster16; Ctx: TMacroContext);
(* saves R at 16 bits (BatchExtKeeps16 formats) *)
procedure BatchSaveHi(R: TRaster16; const FileName: string);

implementation

uses
  ImgTransform, ImgHiFx;

function NormE(const E: string): string;
begin
  Result := LowerCase(E);
  if (Result <> '') and (Result[1] <> '.') then Result := '.' + Result;
end;

function BatchExtKeeps16(const Ext: string): Boolean;
var
  E: string;
begin
  E := NormE(Ext);
  Result := ((E = '.png') or (E = '.tif') or (E = '.tiff') or (E = '.psd') or (E = '.psb') or
    (E = '.fxp')) and CanSaveExt(E);
end;

function BatchExtMayBe16(const Ext: string): Boolean;
var
  E: string;
begin
  E := NormE(Ext);
  Result := ((E = '.png') or (E = '.tif') or (E = '.tiff') or (E = '.psd') or (E = '.psb') or
    (E = '.fxp') or (E = '.avif')) and CanLoadExt(E);
end;

function BatchLoadKeep16(const FileName: string; out R: TRaster; out R16: TRaster16): Boolean;
var
  Doc: TImgDocument;
begin
  R := nil;
  R16 := nil;
  Result := False;
  if not BatchExtMayBe16(ExtractFileExt(FileName)) then Exit;
  Doc := LoadImageFile(FileName);
  try
    if HiDocIs16(Doc) then
      R16 := HiFlattenDocument(Doc)
    else
    begin
      (* as ImgFile.LoadRasterFromStream: one plain object exactly, else flattened *)
      R := TRaster.Create(0, 0);
      try
        if (Doc.Count = 1) and (Doc[0].Left = 0) and (Doc[0].Top = 0) and
          (Doc[0].Raster.Width = Doc.Width) and (Doc[0].Raster.Height = Doc.Height) and
          (Doc[0].Opacity = 255) and Doc[0].Visible then
          R.Assign(Doc[0].Raster)
        else
          Doc.Composite(R, False);
      except
        FreeAndNil(R);
        raise;
      end;
    end;
  finally
    Doc.Free;
  end;
  Result := True;
end;

(* a one-object 16-bit document holding a copy of R *)
function DocOf(R: TRaster16): TImgDocument;
begin
  Result := HiNewDocument(R.Clone);
end;

procedure TakeFlat(D: TImgDocument; R: TRaster16);
var
  F: TRaster16;
begin
  F := HiFlattenDocument(D);
  try
    R.Assign(F);
  finally
    F.Free;
  end;
end;

procedure Resample16(R: TRaster16; NewW, NewH: Integer);
var
  D: TImgDocument;
  Fix: TRaster16;
  O: TImgObject;
begin
  if (NewW < 1) or (NewH < 1) or (R.Width < 1) or (R.Height < 1) then Exit;
  if (NewW = R.Width) and (NewH = R.Height) then Exit;
  D := DocOf(R);
  try
    O := D[0];
    HiFxResizeObject(D, O, NewW, NewH, rqBicubic);
    if (ObjHi(O) <> nil) and (ObjHi(O).Width = NewW) and (ObjHi(O).Height = NewH) then
      R.Assign(ObjHi(O))
    else if ObjHi(O) <> nil then
    begin
      (* guard against rounding of the transformed bounding box *)
      Fix := TRaster16.Create(NewW, NewH);
      try
        Fix.CopyRect(ObjHi(O), ObjHi(O).BoundsRect, 0, 0);
        R.Assign(Fix);
      finally
        Fix.Free;
      end;
    end;
  finally
    D.Free;
  end;
end;

procedure AnchorOffset16(Anchor, OldW, OldH, NewW, NewH: Integer; out OX, OY: Integer);
begin
  Anchor := EnsureRange(Anchor, 0, 8);
  case Anchor mod 3 of
    0: OX := 0;
    1: OX := (NewW - OldW) div 2;
  else
    OX := NewW - OldW;
  end;
  case Anchor div 3 of
    0: OY := 0;
    1: OY := (NewH - OldH) div 2;
  else
    OY := NewH - OldH;
  end;
end;

procedure Filter16(const Name: string; R: TRaster16; const P: array of Single; const C: TPixel);
var
  Idx: Integer;
  T: TRaster;
begin
  Idx := FindFilter(Name);
  if Idx < 0 then raise Exception.Create('Unknown effect "' + Name + '"');
  if HiApplyFilterRaster(Idx, R, nil, 0, 0, P, C) then Exit;
  (* no 16-bit version: at 8 bits, widened *)
  T := TRaster.Create(0, 0);
  try
    Raster16ToRaster(R, T);
    ApplyFilter(Idx, T, nil, 0, 0, P, C);
    RasterToRaster16(T, R);
  finally
    T.Free;
  end;
end;

procedure ApplyBatchStepHi(Step: TBatchStep; R: TRaster16);
var
  NW, NH, OX, OY, Idx, I: Integer;
  P: TFilterParamArray;
  Info: TFilterInfo;
  Fit: TBatchStep;
begin
  if (Step = nil) or not Step.Enabled then Exit;
  if (R.Width < 1) or (R.Height < 1) then Exit;
  case Step.Kind of
    bsResize:
      if (Step.ResizeMode = rmExact) and Step.KeepAspect and (Step.Width >= 1) and
        (Step.Height >= 1) then
      begin
        Fit := Step.Clone;
        try
          Fit.ResizeMode := rmFit;
          ResizeTarget(Fit, R.Width, R.Height, NW, NH);
        finally
          Fit.Free;
        end;
        Resample16(R, NW, NH);
        R.ResizeCanvas(Step.Width, Step.Height, (Step.Width - R.Width) div 2,
          (Step.Height - R.Height) div 2, Px8To16(Step.Color));
      end
      else
      begin
        ResizeTarget(Step, R.Width, R.Height, NW, NH);
        Resample16(R, NW, NH);
      end;
    bsCanvas:
      begin
        if Step.Relative then
        begin
          NW := R.Width + Step.Width;
          NH := R.Height + Step.Height;
        end
        else
        begin
          NW := Step.Width;
          NH := Step.Height;
        end;
        if (NW < 1) or (NH < 1) or (NW > MaxImageDim) or (NH > MaxImageDim) then
          raise Exception.CreateFmt('Canvas size %d x %d is out of range', [NW, NH]);
        AnchorOffset16(Step.Anchor, R.Width, R.Height, NW, NH, OX, OY);
        R.ResizeCanvas(NW, NH, OX, OY, Px8To16(Step.Color));
      end;
    bsRotate:
      case ((Step.Angle mod 360) + 360) mod 360 of
        90: R.Rotate90CW;
        180: R.Rotate180;
        270: R.Rotate90CCW;
      end;
    bsFlip:
      if Step.Vertical then R.FlipVertical else R.FlipHorizontal;
    bsEffect:
      begin
        Idx := FindFilter(Step.EffectName);
        if Idx < 0 then raise Exception.Create('Unknown effect "' + Step.EffectName + '"');
        Info := FilterInfo(Idx);
        P := FilterDefaults(Idx);
        for I := 0 to Min(Info.ParamCount, 3) - 1 do
          if I <= High(P) then
            P[I] := EnsureRange(Step.Params[I], Info.Params[I].MinValue, Info.Params[I].MaxValue);
        Filter16(Step.EffectName, R, P, Step.Color);
      end;
    bsAutoLevels: Filter16('Auto Contrast', R, [], clBlackPx);
    bsGrayscale: Filter16('Grayscale', R, [], clBlackPx);
    bsFrame:
      if Step.Size > 0 then
      begin
        NW := R.Width + 2 * Step.Size;
        NH := R.Height + 2 * Step.Size;
        if (NW > MaxImageDim) or (NH > MaxImageDim) then
          raise Exception.Create('Frame makes the image too large');
        R.ResizeCanvas(NW, NH, Step.Size, Step.Size, Px8To16(Step.Color));
      end;
  end;
end;

procedure ApplyMacroToRasterHi(Macro: TMacro; R: TRaster16; Ctx: TMacroContext);
var
  D: TImgDocument;
begin
  D := DocOf(R);
  try
    if Ctx <> nil then D.FileName := Ctx.SourceFile;
    PlayMacro(Macro, D, Ctx);
    if HiDocIs16(D) then TakeFlat(D, R)
    else
    begin
      (* the macro turned the image to 8 bits (image.bitdepth): keep its result *)
      HiSetDocumentDepth(D, 16);
      TakeFlat(D, R);
    end;
  finally
    D.Free;
  end;
end;

procedure BatchSaveHi(R: TRaster16; const FileName: string);
var
  D: TImgDocument;
begin
  D := DocOf(R);
  try
    SaveImageFile(D, FileName);
  finally
    D.Free;
  end;
end;

end.
