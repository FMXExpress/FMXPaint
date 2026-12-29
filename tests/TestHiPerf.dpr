program TestHiPerf;

(*
  FMXPaint - the speed-ups of the 16-bit compositor (ImgLayersHi, hiperf)
  give the same pixels as the plain way:
  - row bands on worker threads (ImgHiPar) = one band on one thread;
  - groups and clipping drawn inside their bounds = over the whole image;
  - a rectangle = the same rectangle of the whole composite;
  - the adjustment tables kept between renders follow parameter changes;
  - the display of a 16-bit layered document (LayersComposite) is its
    16-bit composite, rounded, with threads too.
  Random documents: groups (isolated, Pass Through, masks, opacity, blend
  modes), layer masks (disabled, unlinked, default black), clipping,
  adjustment layers of every pointwise kind and a blur filter layer, text
  gamma, Lab mixing, 16-bit detail and pixels edited on the 8-bit proxy.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgAdjust, ImgHiBit,
  ImgLayersHi, ImgHiPar, ImgTone;

var
  Passed, Failed: Integer;
  Seed: Cardinal = 1;
  FilterEvery: Integer = 0;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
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
      if (FilterEvery > 0) and (Rnd(FilterEvery) = 0) then
      begin
        P := AdjustDefaults(akFilter);
        P.FilterName := 'Gaussian Blur';
        P.FilterParams[0] := 2;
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
  if Rnd(6) = 0 then Result.LabBlend := True
  else if Rnd(5) = 0 then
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

function Same16(A, B: TRaster16): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(@A.Data[0], @B.Data[0], A.Width * A.Height * SizeOf(TPixel16)));
end;

(* the plain way: one band, no bounds, no threads *)
procedure Plain(D: TImgDocument; R: TRaster16; const CR: TIntRect);
var
  SavedPar: THiParallelProc;
begin
  SavedPar := HiParallel;
  HiParallel := nil;
  HiLayersBounds := False;
  try
    HiLayersRender(D, R, CR);
  finally
    HiLayersBounds := True;
    HiParallel := SavedPar;
  end;
end;

procedure TestRandomDocs;
var
  I, Bad, BadRect, BadBand, X, Y: Integer;
  D: TImgDocument;
  A, B, W: TRaster16;
  CR: TIntRect;
  Ok: Boolean;
begin
  Bad := 0;
  BadRect := 0;
  BadBand := 0;
  A := TRaster16.Create(0, 0);
  B := TRaster16.Create(0, 0);
  W := TRaster16.Create(0, 0);
  try
    for I := 1 to 240 do
    begin
      if I > 160 then FilterEvery := 3 else FilterEvery := 0;
      D := RandomStructDoc(9000 + I);
      try
        CR := IntRect(0, 0, D.Width, D.Height);
        Plain(D, A, CR);
        (* bounds, one thread *)
        HiParallelInstall(1);
        HiLayersRender(D, B, CR);
        if not Same16(A, B) then Inc(Bad);
        (* bands on four threads *)
        HiParallelInstall(4);
        HiLayersRender(D, B, CR);
        if not Same16(A, B) then Inc(BadBand);
        (* a rectangle *)
        W.Assign(A);
        CR := IntRect(3 + Rnd(5), 2 + Rnd(5), 20 + Rnd(17), 14 + Rnd(15));
        HiLayersRender(D, B, CR);
        Ok := (B.Width = RectWidth(CR)) and (B.Height = RectHeight(CR));
        if Ok then
          for Y := 0 to B.Height - 1 do
            for X := 0 to B.Width - 1 do
              if not CompareMem(B.PixelPtr(X, Y), W.PixelPtr(X + CR.Left, Y + CR.Top), SizeOf(TPixel16)) then
                Ok := False;
        (* a filter layer needs its whole input: only whole-image renders compare *)
        if not Ok and (FilterEvery = 0) then Inc(BadRect);
        HiParallelInstall(1);
      finally
        D.Free;
      end;
    end;
  finally
    A.Free;
    B.Free;
    W.Free;
  end;
  Check(Bad = 0, Format('groups and clipping inside their bounds = over the whole image (240 documents, %d differ)', [Bad]));
  Check(BadBand = 0, Format('row bands on 4 threads = one band (240 documents, %d differ)', [BadBand]));
  Check(BadRect = 0, Format('a rectangle = that part of the whole composite (160 documents, %d differ)', [BadRect]));
end;

procedure TestLutCache;
var
  D, D2: TImgDocument;
  A: TAdjustmentObject;
  P: TAdjustParams;
  R1, R2, R3: TRaster16;
  I, K: Integer;
  Kinds: array[0..4] of TAdjustKind;
begin
  Kinds[0] := akCurves;
  Kinds[1] := akLevels;
  Kinds[2] := akExposure;
  Kinds[3] := akPosterize;
  Kinds[4] := akColorBalance;
  R1 := TRaster16.Create(0, 0);
  R2 := TRaster16.Create(0, 0);
  R3 := TRaster16.Create(0, 0);
  try
    for K := 0 to High(Kinds) do
    begin
      Seed := 77 + K;
      D := TImgDocument.Create(40, 30, clWhitePx);
      D.ReplaceObject(0, NoiseObj('Background', 40, 30, 0, 0, False));
      D.ActiveIndex := 0;
      A := AddAdjustmentLayer(D, AdjustDefaults(Kinds[K]));
      HiSetDocumentDepth(D, 16);
      P := A.Params;
      case P.Kind of
        akCurves:
          begin
            SetLength(P.Curves.Points[tcMaster], 3);
            P.Curves.Points[tcMaster][0].X := 0; P.Curves.Points[tcMaster][0].Y := 0;
            P.Curves.Points[tcMaster][1].X := 90; P.Curves.Points[tcMaster][1].Y := 160;
            P.Curves.Points[tcMaster][2].X := 255; P.Curves.Points[tcMaster][2].Y := 255;
          end;
        akLevels: P.Levels[tcMaster].Gamma := 1.7;
        akExposure: P.Exposure := 0.8;
        akPosterize: P.PosterizeLevels := 7;
        akColorBalance: P.Balance[2][1] := -40;
      end;
      HiLayersRender(D, R1, IntRect(0, 0, 40, 30));   (* defaults, kept *)
      A.Params := P;
      HiLayersRender(D, R2, IntRect(0, 0, 40, 30));   (* the new settings *)
      HiLayersFlushCaches;
      D2 := D.Clone;
      HiLayersRender(D2, R3, IntRect(0, 0, 40, 30));  (* built afresh *)
      D2.Free;
      I := 0;
      if Same16(R1, R2) then I := 1;
      Check((I = 0) and Same16(R2, R3), Format('%s: the kept tables follow a change of the settings',
        [AdjustKindNames[Kinds[K]]]));
      D.Free;
    end;
  finally
    R1.Free;
    R2.Free;
    R3.Free;
  end;
end;

procedure TestDisplay;
var
  I, X, Y, E: Integer;
  D: TImgDocument;
  H: TRaster16;
  Disp: TRaster;
  P, Q: TPixel;
begin
  HiParallelInstall(4);
  E := 0;
  H := TRaster16.Create(0, 0);
  Disp := TRaster.Create(0, 0);
  try
    for I := 1 to 40 do
    begin
      FilterEvery := 0;
      D := RandomStructDoc(300 + I);
      try
        HiLayersRender(D, H, IntRect(0, 0, D.Width, D.Height));
        D.Composite(Disp, False);
        for Y := 0 to D.Height - 1 do
          for X := 0 to D.Width - 1 do
          begin
            P := Disp[X, Y];
            Q := Px16To8(H.PixelPtr(X, Y)^);
            E := Max(E, Max(Max(Abs(P.R - Q.R), Abs(P.G - Q.G)), Max(Abs(P.B - Q.B), Abs(P.A - Q.A))));
          end;
        (* a rectangle of the display *)
        D.CompositeRect(Disp, IntRect(5, 4, 22, 19), False);
        for Y := 4 to 18 do
          for X := 5 to 21 do
          begin
            P := Disp[X, Y];
            Q := Px16To8(H.PixelPtr(X, Y)^);
            E := Max(E, Max(Max(Abs(P.R - Q.R), Abs(P.G - Q.G)), Max(Abs(P.B - Q.B), Abs(P.A - Q.A))));
          end;
      finally
        D.Free;
      end;
    end;
  finally
    H.Free;
    Disp.Free;
    HiParallelInstall(1);
  end;
  Check(E = 0, Format('the display (threads) is the 16-bit composite rounded (max %d)', [E]));
end;

procedure TestBigBands;
var
  D: TImgDocument;
  O: TImgObject;
  A, B: TRaster16;
  X, Y: Integer;
  Hi: TRaster16;
begin
  (* above the default band threshold, real 16-bit gradients *)
  HiBandMinPixels := 65536;
  D := TImgDocument.Create(500, 300, clWhitePx);
  HiSetDocumentDepth(D, 16);
  O := TImgObject.Create('G', 400, 250);
  O.Left := 30;
  O.Top := 20;
  D.AddObject(O);
  D.SyncHi;
  Hi := ObjHi(O);
  for Y := 0 to Hi.Height - 1 do
    for X := 0 to Hi.Width - 1 do
      Hi.Pixels[X, Y] := MakePixel16(X * 163, Y * 262, (X + Y) * 101, 20000 + X * 100);
  Hi.ToRaster(O.Raster);
  O.BlendMode := bmSoftLight;
  GroupRange(D, 1, 1, 'G');
  D.ActiveIndex := D.Count - 1;
  AddAdjustmentLayer(D, AdjustDefaults(akInvert)).Opacity := 100;
  A := TRaster16.Create(0, 0);
  B := TRaster16.Create(0, 0);
  try
    Plain(D, A, IntRect(0, 0, 500, 300));
    HiParallelInstall(3);
    HiLayersRender(D, B, IntRect(0, 0, 500, 300));
    Check(HiBandCount(300, 150000) > 1, 'a 500 x 300 render is split into bands');
    Check(Same16(A, B), 'a 500 x 300 document in bands on 3 threads = one band');
  finally
    HiParallelInstall(1);
    HiBandMinPixels := 0;
    A.Free;
    B.Free;
    D.Free;
  end;
end;

begin
  HiBandMinPixels := 0;
  TestRandomDocs;
  TestLutCache;
  TestDisplay;
  TestBigBands;
  WriteLn(Format('TestHiPerf: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
