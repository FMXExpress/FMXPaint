program BenchHiComposite;

(*
  FMXPaint - timing of the layer compositor on a large layered document,
  8-bit against 16-bit, and the display path (LayersComposite) at the
  rectangles a view asks for at typical zooms.

  Usage: BenchHiComposite [width height [threads]]   (default 4000 3000 0)
         BenchHiComposite --hash [threads]           (checksums only)
         BenchHiComposite --save file [width height] (writes the document, e.g. .fxp / .psd)

  threads: 0 = one worker per CPU, 1 = no threads.
  The document: an opaque background, nine layers and objects (an
  isolated group with a mask holding two layers, one in Screen mode; a
  Pass Through group; a layer clipped to the group; layers with masks;
  Multiply and Overlay layers) and two adjustment layers (Curves, and
  Hue/Saturation through a mask), all with 16-bit gradients.

  --hash prints a checksum of the 16-bit composite of the big document
  and of 200 small random structured documents, so the results before
  and after a change of the compositor can be compared exactly.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgAdjust, ImgHiBit,
  ImgLayersHi, ImgHiPar, ImgTone, ImgFile;

var
  Seed: Cardinal = 12345;

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function Ticks: Int64;
begin
{$IFDEF FPC}
  Result := GetTickCount64;
{$ELSE}
  Result := TThread.GetTickCount64;
{$ENDIF}
end;

(* a layer of W x H at L, T: smooth 16-bit gradients, an elliptic alpha
   (opaque inside, soft edge) when Shape *)
function GradObj(D: TImgDocument; const Name: string; W, H, L, T: Integer; Shape: Boolean;
  Phase: Integer): TImgObject;
var
  X, Y: Integer;
  P: PPixel16;
  Hi: TRaster16;
  FX, FY, R: Double;
begin
  Result := TImgObject.Create(Name, W, H);
  Result.Left := L;
  Result.Top := T;
  D.ActiveIndex := D.Count - 1;
  D.AddObject(Result);
  D.SyncHi;
  Hi := ObjHi(Result);
  for Y := 0 to H - 1 do
  begin
    P := Hi.PixelPtr(0, Y);
    FY := (Y + 0.5) / H * 2 - 1;
    for X := 0 to W - 1 do
    begin
      FX := (X + 0.5) / W * 2 - 1;
      P^.R := (Int64(X) * 65535 div Max(1, W - 1) + Phase * 7919) and $FFFF;
      P^.G := (Int64(Y) * 65535 div Max(1, H - 1) + Phase * 104729) and $FFFF;
      P^.B := ((Int64(X + Y) * 65535) div Max(1, W + H - 2) + Phase * 1299709) and $FFFF;
      if Shape then
      begin
        R := Sqrt(FX * FX + FY * FY);
        if R >= 1 then P^.A := 0
        else if R < 0.8 then P^.A := 65535
        else P^.A := Round((1 - R) / 0.2 * 65535);
      end
      else P^.A := 65535;
      Inc(P);
    end;
  end;
  Hi.ToRaster(Result.Raster);
end;

procedure NoiseMaskOf(D: TImgDocument; Index: Integer);
var
  M: TRaster;
  X, Y: Integer;
  V: Byte;
begin
  AddLayerMask(D, Index, miRevealAll);
  M := D[Index].LayerMask.Raster;
  for Y := 0 to M.Height - 1 do
    for X := 0 to M.Width - 1 do
    begin
      V := (X * 255 div Max(1, M.Width - 1) + (Y div 7) * 3) and 255;
      M[X, Y] := MakePixel(V, V, V, 255);
    end;
end;

function BigDoc(W, H: Integer): TImgDocument;
var
  D: TImgDocument;
  P: TAdjustParams;
  A: TAdjustmentObject;
  X, Y: Integer;
  I: Integer;
begin
  D := TImgDocument.Create(W, H, clWhitePx);
  HiSetDocumentDepth(D, 16);
  GradObj(D, 'Background', W, H, 0, 0, False, 0);
  D.DeleteObject(0);
  (* 1 *) GradObj(D, 'Photo', W * 3 div 4, H * 3 div 4, W div 8, H div 8, True, 1).Opacity := 210;
  D[1].BlendMode := bmMultiply;
  (* 2 *) GradObj(D, 'Masked', W div 2, H div 2, W div 10, H div 3, True, 2);
  NoiseMaskOf(D, 2);
  (* 3, 4 in a group *)
  GradObj(D, 'G-in-1', W div 2, H div 2, W div 3, H div 5, True, 3);
  GradObj(D, 'G-in-2', W div 3, H div 3, W div 2, H div 3, True, 4).BlendMode := bmScreen;
  GroupRange(D, 3, 4, 'Group');
  (* 5 = the group *)
  D[5].Opacity := 230;
  NoiseMaskOf(D, 5);
  (* 6: clipped to the group *)
  GradObj(D, 'Clip', W div 2, H div 4, W div 4, H div 3, False, 5).Opacity := 180;
  SetClipped(D, 6, True);
  (* 7: Curves *)
  P := AdjustDefaults(akCurves);
  SetLength(P.Curves.Points[tcMaster], 3);
  P.Curves.Points[tcMaster][0].X := 0;   P.Curves.Points[tcMaster][0].Y := 0;
  P.Curves.Points[tcMaster][1].X := 100; P.Curves.Points[tcMaster][1].Y := 140;
  P.Curves.Points[tcMaster][2].X := 255; P.Curves.Points[tcMaster][2].Y := 255;
  D.ActiveIndex := D.Count - 1;
  A := AddAdjustmentLayer(D, P, 'Curves');
  A.Opacity := 220;
  (* 8, 9 in a Pass Through group *)
  GradObj(D, 'PT-1', W div 4, H div 4, W * 5 div 8, H div 2, True, 6).BlendMode := bmOverlay;
  GradObj(D, 'PT-2', W div 5, H div 6, W div 6, H * 2 div 3, True, 7);
  I := D.Count - 1;
  GroupRange(D, I - 1, I, 'Pass');
  D[D.Count - 1].BlendMode := bmPassThrough;
  (* Hue/Saturation through a mask *)
  P := AdjustDefaults(akHueSat);
  P.Hue := 25;
  P.Saturation := -15;
  D.ActiveIndex := D.Count - 1;
  A := AddAdjustmentLayer(D, P, 'Hue/Sat');
  for Y := 0 to A.Raster.Height - 1 do
    for X := 0 to A.Raster.Width - 1 do
      if X > A.Raster.Width div 2 then A.Raster[X, Y] := MakePixel(64, 64, 64, 255);
  (* a small layer at the top *)
  GradObj(D, 'Top', W div 5, H div 15, W div 20, H div 20, False, 8).Opacity := 200;
  D.Modified := False;
  Result := D;
end;

(* a small random structured document (as TestLayers' RandomStructDoc) *)
function NoiseObj(const Name: string; W, H, L, T: Integer; Alpha: Boolean): TImgObject;
var
  X, Y: Integer;
begin
  Result := TImgObject.Create(Name, W, H);
  Result.Left := L;
  Result.Top := T;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if Alpha then
        Result.Raster[X, Y] := MakePixel(Rnd(256), Rnd(256), Rnd(256), Rnd(4) * 85)
      else
        Result.Raster[X, Y] := MakePixel(Rnd(256), Rnd(256), Rnd(256), 255);
end;

function RandomStructDoc(S: Cardinal): TImgDocument;
const
  Kinds: array[0..11] of TAdjustKind = (akLevels, akCurves, akBrightContrast, akHueSat, akColorBalance,
    akExposure, akInvert, akGradientMap, akChannelMixer, akPhotoFilter, akThreshold, akPosterize);
var
  I, N, K, X, Y: Integer;
  O: TImgObject;
  P: TAdjustParams;
  A: TAdjustmentObject;
  M: TRaster;
  Hi: TRaster16;
begin
  Seed := S;
  Result := TImgDocument.Create(37, 29, clWhitePx);
  Result.ReplaceObject(0, NoiseObj('Background', 37, 29, 0, 0, Rnd(3) = 0));
  N := 4 + Rnd(7);
  for I := 1 to N do
  begin
    if Rnd(4) = 0 then
    begin
      P := AdjustDefaults(Kinds[Rnd(Length(Kinds))]);
      case P.Kind of
        akBrightContrast: begin P.Brightness := 20; P.Contrast := 15; end;
        akHueSat: begin P.Hue := 40; P.Saturation := -20; end;
        akExposure: P.Exposure := 0.4;
        akColorBalance: P.Balance[1][0] := 30;
        akPhotoFilter: P.PhotoDensity := 40;
        akThreshold: P.Threshold := 100;
        akPosterize: P.PosterizeLevels := 5;
      end;
      Result.ActiveIndex := Result.Count - 1;
      A := AddAdjustmentLayer(Result, P);
      A.Opacity := 128 + Rnd(128);
      if Rnd(3) = 0 then A.BlendMode := TBlendMode(Rnd(Ord(bmDissolve) + 1));
      for Y := 0 to A.Raster.Height - 1 do
        for X := 0 to A.Raster.Width - 1 do
          if (X + Y) mod 5 = 0 then A.Raster[X, Y] := MakePixel(120, 120, 120, 255);
      Continue;
    end;
    O := NoiseObj('L' + IntToStr(I), 6 + Rnd(24), 6 + Rnd(20), Rnd(30) - 4, Rnd(24) - 4, True);
    O.BlendMode := TBlendMode(Rnd(Ord(bmDissolve) + 1));
    O.Opacity := 60 + Rnd(196);
    Result.AddObject(O);
    if Rnd(3) = 0 then
    begin
      AddLayerMask(Result, Result.Count - 1, miRevealAll);
      M := O.LayerMask.Raster;
      for Y := 0 to M.Height - 1 do
        for X := 0 to M.Width - 1 do
          M[X, Y] := MakePixel(Rnd(256), Rnd(256), Rnd(256), Rnd(256));
      if Rnd(4) = 0 then O.LayerMask.Enabled := False;
      if Rnd(4) = 0 then O.LayerMask.Linked := False;
      if Rnd(3) = 0 then O.LayerMask.DefaultColor := 0;
    end;
    if (Result.Count > 2) and (Rnd(3) = 0) then SetClipped(Result, Result.Count - 1, True);
  end;
  for K := 0 to Rnd(3) do
  begin
    I := 1 + Rnd(Result.Count - 2);
    if GroupRange(Result, I, Min(Result.Count - 1, I + Rnd(3)), 'G' + IntToStr(K)) then
      for I := 0 to Result.Count - 1 do
        if Result[I].IsGroup and (Result[I].Name = 'G' + IntToStr(K)) then
        begin
          O := Result[I];
          if Rnd(2) = 0 then O.BlendMode := bmPassThrough
          else O.BlendMode := TBlendMode(Rnd(Ord(bmDissolve) + 1));
          O.Opacity := 120 + Rnd(136);
          if Rnd(3) = 0 then
          begin
            AddLayerMask(Result, I, miRevealAll);
            O.LayerMask.Raster[3, 3] := MakePixel(0, 0, 0);
            O.LayerMask.Raster[4, 3] := MakePixel(90, 90, 90);
          end;
          if (I + 1 < Result.Count) and (Rnd(2) = 0) then SetClipped(Result, I + 1, True);
        end;
  end;
  if Rnd(5) = 0 then
  begin
    Result.TextGamma := 1.8;
    Result[Result.Count - 1].TextGammaBlend := True;
  end;
  HiSetDocumentDepth(Result, 16);
  (* real 16-bit detail; and a few pixels where the proxy was edited *)
  for I := 0 to Result.Count - 1 do
    if not Result[I].IsGroup and not Result[I].IsAdjustment then
    begin
      Hi := ObjHi(Result[I]);
      if Hi = nil then Continue;
      for K := 0 to Hi.Width * Hi.Height - 1 do
      begin
        Hi.Data[K].R := Hi.Data[K].R + Rnd(129) - 64;
        Hi.Data[K].G := Hi.Data[K].G + Rnd(129) - 64;
        if Hi.Data[K].A > 0 then Hi.Data[K].A := Max(1, Hi.Data[K].A - Rnd(64));
      end;
      Hi.ToRaster(Result[I].Raster);
      if Rnd(3) = 0 then Result[I].Raster.Data[0] := MakePixel(1, 2, 3, 200);
    end;
end;

function Hash16(R: TRaster16): Cardinal;
var
  I: Integer;
  H: Cardinal;
begin
  H := 2166136261;
  for I := 0 to R.Width * R.Height - 1 do
  begin
    H := (H xor R.Data[I].B) * 16777619;
    H := (H xor R.Data[I].G) * 16777619;
    H := (H xor R.Data[I].R) * 16777619;
    H := (H xor R.Data[I].A) * 16777619;
  end;
  Result := H xor Cardinal(R.Width * 31 + R.Height);
end;

procedure DoHash;
var
  D: TImgDocument;
  R: TRaster16;
  I: Integer;
  Rc: TIntRect;
begin
  R := TRaster16.Create(0, 0);
  try
    D := BigDoc(400, 300);
    HiLayersRender(D, R, IntRect(0, 0, D.Width, D.Height));
    WriteLn(Format('big %.8x', [Hash16(R)]));
    HiLayersRender(D, R, IntRect(37, 51, 333, 200));
    WriteLn(Format('bigrect %.8x', [Hash16(R)]));
    D.Free;
    for I := 1 to 200 do
    begin
      D := RandomStructDoc(5000 + I);
      HiLayersRender(D, R, IntRect(0, 0, D.Width, D.Height));
      Write(Format('%d %.8x', [I, Hash16(R)]));
      Rc := IntRect(3, 5, 30, 21);
      HiLayersRender(D, R, Rc);
      WriteLn(Format(' %.8x', [Hash16(R)]));
      D.Free;
    end;
  finally
    R.Free;
  end;
end;

var
  W, H, Th, I, Rep: Integer;
  D, D8: TImgDocument;
  T0, Best: Int64;
  R8: TRaster;
  R16: TRaster16;
  Rects: array[0..3] of TIntRect;
  RectNames: array[0..3] of string;

procedure Line(const Name: string; Ms: Int64);
begin
  WriteLn(Format('  %-52s %7d ms', [Name, Ms]));
end;

begin
  if (ParamCount >= 1) and (ParamStr(1) = '--hash') then
  begin
    if ParamCount >= 2 then HiParallelInstall(StrToInt(ParamStr(2)))
    else HiParallelInstall(1);
    HiBandMinPixels := 0;
    DoHash;
    Exit;
  end;
  if (ParamCount >= 2) and (ParamStr(1) = '--save') then
  begin
    W := 4000;
    H := 3000;
    if ParamCount >= 4 then
    begin
      W := StrToInt(ParamStr(3));
      H := StrToInt(ParamStr(4));
    end;
    D := BigDoc(W, H);
    try
      SaveImageFile(D, ParamStr(2));
    finally
      D.Free;
    end;
    Exit;
  end;
  W := 4000;
  H := 3000;
  Th := 0;
  if ParamCount >= 2 then
  begin
    W := StrToInt(ParamStr(1));
    H := StrToInt(ParamStr(2));
  end;
  if ParamCount >= 3 then Th := StrToInt(ParamStr(3));
  HiParallelInstall(Th);
  WriteLn(Format('BenchHiComposite: %d x %d, threads %d (%d CPUs)', [W, H, Th, HiCpuCount])); (* ---- jpx19: HiCpuCount ---- *)
  T0 := Ticks;
  D := BigDoc(W, H);
  WriteLn(Format('  document: %d objects, built in %d ms', [D.Count, Ticks - T0]));
  D8 := D.Clone;
  HiSetDocumentDepth(D8, 8);
  R8 := TRaster.Create(0, 0);
  R16 := TRaster16.Create(0, 0);
  Rep := 2;
  try
    Best := High(Int64);
    for I := 1 to Rep do
    begin
      T0 := Ticks;
      D8.Composite(R8, False);
      Best := Min(Best, Ticks - T0);
    end;
    Line('8-bit composite (whole image)', Best);
    Best := High(Int64);
    for I := 1 to Rep do
    begin
      T0 := Ticks;
      HiComposite(D, R16);
      Best := Min(Best, Ticks - T0);
    end;
    Line('16-bit composite (HiComposite, whole image)', Best);
    WriteLn(Format('  16-bit composite checksum %.8x', [Hash16(R16)]));
    (* the display: LayersComposite at the rectangles the view composites *)
    Rects[0] := IntRect(0, 0, W, H);
    RectNames[0] := 'display, zoom to fit (whole image)';
    Rects[1] := IntRect(W div 2 - 600, H div 2 - 400, W div 2 + 600, H div 2 + 400);
    RectNames[1] := 'display, 100% (1200 x 800 visible)';
    Rects[2] := IntRect(W div 2 - 150, H div 2 - 100, W div 2 + 150, H div 2 + 100);
    RectNames[2] := 'display, 400% (300 x 200 visible)';
    Rects[3] := IntRect(W div 2 - 32, H div 2 - 32, W div 2 + 32, H div 2 + 32);
    RectNames[3] := 'display, a brush dab (64 x 64 dirty)';
    for I := 0 to High(Rects) do
    begin
      Best := High(Int64);
      for Rep := 1 to 2 do
      begin
        T0 := Ticks;
        if I = 0 then D.Composite(R8, True)
        else D.CompositeRect(R8, Rects[I], True);
        Best := Min(Best, Ticks - T0);
      end;
      Line('16-bit ' + RectNames[I], Best);
      Best := High(Int64);
      for Rep := 1 to 2 do
      begin
        T0 := Ticks;
        if I = 0 then D8.Composite(R8, True)
        else D8.CompositeRect(R8, Rects[I], True);
        Best := Min(Best, Ticks - T0);
      end;
      Line(' 8-bit ' + RectNames[I], Best);
    end;
  finally
    R8.Free;
    R16.Free;
    D8.Free;
    D.Free;
  end;
end.
