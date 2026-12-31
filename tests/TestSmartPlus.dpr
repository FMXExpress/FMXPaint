program TestSmartPlus;

(*
  FMXPaint - tests for the smartplus workstream:

  * ImgSmartFx: every new smart filter, drawn through a smart object,
    equals the same effect called directly (the distortions, blurs and
    sharpening of ImgSmartFx; the adjustments through ImgAdjust); the
    'filterFX' items as Photoshop writes them are read into the right
    filter and values, and written back (unknown members kept).
  * Filter masks: the 'FEid' block's mask (raw, PackBits, zip) is read;
    a PSD whose smart object has an enabled filter mask with its pixels in
    the file is redrawn live.
  * ImgSmartWarp: Bezier mesh sanity (corners stay on the corners, a flat
    mesh changes nothing), presets, descriptor, PSD and .fxp round trips.
  * The painting policy: painting tools refuse a smart object.
  * ImgSelCmd: the selection tools' mouse events (simulated as FPTools
    handles them) record macro steps; playing the macro gives the same
    selection byte for byte.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPng, ImgPsd, ImgPsdLayers, ImgLayers,
  ImgAdjust, ImgTone, ImgFilters, ImgTransform, ImgWarp, ImgMask, ImgMacro, ImgZlib,
  ImgPsdDesc, ImgSmartObj, ImgSmartFx, ImgSmartWarp, ImgSelCmd, ImgGuides,
  ImgSmartFx2, (* smartfx2 *)
  ImgShadowHigh, ImgSmartSh; (* smart13 *)

var
  Passed, Failed: Integer;
  Seed: Cardinal = 777;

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

function MakePhoto(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[X, Y] := MakePixel(Clamp255((X * 255) div Max(1, W - 1) + Rnd(40) - 20),
        Clamp255((Y * 255) div Max(1, H - 1) + Rnd(40) - 20),
        Clamp255(128 + Round(100 * Sin((X + Y) / 5)) + Rnd(30)), 255);
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(A.PixelPtr(0, 0), B.PixelPtr(0, 0), A.Width * A.Height * 4));
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(999);
  for I := 0 to A.Width * A.Height - 1 do
  begin
    Result := Max(Result, Abs(A.Data[I].R - B.Data[I].R));
    Result := Max(Result, Abs(A.Data[I].G - B.Data[I].G));
    Result := Max(Result, Abs(A.Data[I].B - B.Data[I].B));
    Result := Max(Result, Abs(A.Data[I].A - B.Data[I].A));
  end;
end;

function Comp(Doc: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  Doc.Composite(Result, False);
end;

const
  DW = 64;
  DH = 48;

(* a document with a 24 x 18 picture at (12, 9) made a smart object *)
function MakeDoc(out S: TSmartObject): TImgDocument;
var
  O: TImgObject;
  Ph: TRaster;
begin
  Seed := 777;
  Result := TImgDocument.Create(DW, DH, MakePixel(240, 240, 250));
  O := TImgObject.Create('Picture', 0, 0);
  Ph := MakePhoto(24, 18);
  try
    O.Raster.Assign(Ph);
  finally
    Ph.Free;
  end;
  O.Left := 12;
  O.Top := 9;
  Result.AddObject(O);
  Result.ActiveIndex := Result.Count - 1;
  S := SmartConvertToSmart(Result, Result.ActiveIndex);
end;

procedure AddF(S: TSmartObject; const F: TSmartFilter);
begin
  SetLength(S.Filters, Length(S.Filters) + 1);
  S.Filters[High(S.Filters)] := F;
end;

function OnCanvas(R: TRaster; L, T: Integer): TRaster;
begin
  Result := TRaster.Create(DW, DH);
  Result.Clear(MakePixel(0, 0, 0, 0));
  Result.CopyRect(R, IntRect(0, 0, R.Width, R.Height), L, T);
end;

(* ---------------------------------------------------------------------- *)
(* the filters                                                             *)
(* ---------------------------------------------------------------------- *)

(* the effect called directly (not through ImgSmartFx's dispatcher) *)
procedure Direct(I: Integer; const V: TSmartFxValues; R: TRaster);
var
  A: TAdjustParams;
  Crs: TCrsSettings; (* smartfx2 *)
  LV: TFx2Values;
  K: Integer;
begin
  case SmartFxKind(I) of
    sfTwirl: PsTwirl(R, V[0]);
    sfPinch: PsPinch(R, V[0]);
    sfSpherize: PsSpherize(R, V[0], Round(V[1]));
    sfRipple: PsRipple(R, V[0], Round(V[1]));
    sfWave: PsWave(R, V[0], V[1], V[2], V[3], V[4], V[5], V[6], Round(V[7]), Round(V[8]), Round(V[9]));
    sfZigZag: PsZigZag(R, V[0], V[1], Round(V[2]));
    sfPolar: PsPolar(R, V[0] >= 0.5);
    sfOffset: PsOffset(R, Round(V[0]), Round(V[1]), Round(V[2]));
    sfLensBlur: PsLensBlurEx(R, V[0], V[1], V[2], V[3], Round(V[4]), V[5], V[6], V[7] >= 0.5, V[8] >= 0.5); (* smart15 *)
    sfSurfaceBlur: PsSurfaceBlur(R, V[0], V[1]);
    sfSmartSharpen: PsSmartSharpen(R, V[0], V[1], V[2]);
    sfReduceNoise: PsReduceNoise(R, V[0], V[1], V[2], V[3]);
    sfDust: PsDustScratches(R, Round(V[0]), Round(V[1]));
    sfMaximum: PsMaxMin(R, Round(V[0]), True);
    sfMinimum: PsMaxMin(R, Round(V[0]), False);
    sfAverage: PsAverage(R);
    sfOilPaint: PsOilPaint(R, V[0], V[1], V[2], V[3], V[4] >= 0.5, V[5], V[6]);
    sfCrystallize: ApplyFilter(FindFilter('Crystallize'), R, nil, 0, 0, [V[0]], clBlackPx);
    sfEqualize: ApplyFilter(FindFilter('Equalize'), R, nil, 0, 0, [], clBlackPx);
    (* smartfx2 (TestSmartFx2 tests these in detail) *)
    sfCameraRaw:
      begin
        Crs := CrsDefaults;
        for K := 0 to High(V) do Crs.V[K] := V[K];
        CrsApply(Crs, R);
      end;
    sfLensCorr:
      begin
        LV := LensDefaults;
        for K := 0 to Min(High(V), High(LV)) do LV[K] := V[K];
        LensApply(LV, R);
      end;
    sfLiquify: ;
    sfShadowHigh: ShApply8(R, SmartShParams(V)); (* smart13 *)
  else
    begin
      case SmartFxKind(I) of
        sfHueSat:
          begin
            A := AdjustDefaults(akHueSat);
            A.Hue := Round(V[0]);
            A.Saturation := Round(V[1]);
            A.Lightness := Round(V[2]);
          end;
        sfDesaturate:
          begin
            A := AdjustDefaults(akHueSat);
            A.Saturation := -100;
          end;
        sfLevels:
          begin
            A := AdjustDefaults(akLevels);
            A.Levels[tcMaster].InBlack := Round(V[0]);
            A.Levels[tcMaster].InWhite := Round(V[1]);
            A.Levels[tcMaster].Gamma := V[2];
          end;
        sfBrightCon:
          begin
            A := AdjustDefaults(akBrightContrast);
            A.BcModern := V[2] < 0.5;
            A.Brightness := Round(V[0]);
            A.Contrast := Round(V[1]);
          end;
        sfBalance:
          begin
            A := AdjustDefaults(akColorBalance);
            A.Balance[1][0] := Round(V[0]);
            A.Balance[1][1] := Round(V[1]);
            A.Balance[1][2] := Round(V[2]);
            A.BalancePreserveLum := V[3] >= 0.5;
          end;
        sfExposure:
          begin
            A := AdjustDefaults(akExposure);
            A.Exposure := V[0];
            A.ExpOffset := V[1];
            A.ExpGamma := V[2];
          end;
        sfThreshold:
          begin
            A := AdjustDefaults(akThreshold);
            A.Threshold := Round(V[0]);
          end;
        sfPosterize:
          begin
            A := AdjustDefaults(akPosterize);
            A.PosterizeLevels := Round(V[0]);
          end;
        sfVibrance:
          begin
            A := AdjustDefaults(akVibrance);
            A.More.Vibrance := Round(V[0]);
            A.More.VibSaturation := Round(V[1]);
          end;
        sfBlackWhite:
          begin
            A := AdjustDefaults(akBlackWhite);
            A.More.BW[0] := Round(V[0]);
            A.More.BW[1] := Round(V[1]);
            A.More.BW[2] := Round(V[2]);
            A.More.BW[3] := Round(V[3]);
            A.More.BW[4] := Round(V[4]);
            A.More.BW[5] := Round(V[5]);
          end;
        sfPhotoFilter:
          begin
            A := AdjustDefaults(akPhotoFilter);
            A.PhotoDensity := Round(V[0]);
            A.PhotoPreserveLum := V[1] >= 0.5;
          end;
        sfCurves: A := AdjustDefaults(akCurves);
        sfMixer: A := AdjustDefaults(akChannelMixer);
      else
        Exit;
      end;
      ApplyAdjustParams(R, A);
    end;
  end;
end;

(* settings other than the defaults where the defaults do nothing *)
procedure TestValues(I: Integer; var V: TSmartFxValues);
begin
  case SmartFxKind(I) of
    sfHueSat: begin V[0] := 40; V[1] := 25; V[2] := -10; end;
    sfLevels: begin V[0] := 20; V[1] := 230; V[2] := 1.4; end;
    sfBrightCon: begin V[0] := 30; V[1] := 20; end;
    sfBalance: begin V[0] := 30; V[1] := -20; V[2] := 10; end;
    sfExposure: begin V[0] := 0.7; V[1] := 0.02; V[2] := 1.1; end;
    sfVibrance: begin V[0] := 50; V[1] := 10; end;
    sfOffset: begin V[0] := 7; V[1] := -3; end;
    sfLensBlur: begin V[0] := 3; V[1] := 20; V[2] := 200; end;
    sfSurfaceBlur: begin V[0] := 3; V[1] := 30; end;
    sfMaximum, sfMinimum: V[0] := 2;
    sfDust: begin V[0] := 2; V[1] := 10; end;
    sfOilPaint: begin V[0] := 2; V[2] := 0.5; end;
    sfWave: begin V[1] := 6; V[2] := 20; V[3] := 2; V[4] := 6; end;
    sfCameraRaw: begin V[2] := 0.5; V[3] := 20; V[11] := 30; end; (* smartfx2 *)
    sfLensCorr: begin V[0] := 20; V[7] := -30; end;
  end;
end;

procedure TestFilters;
var
  I, K, Pad, NOk, NAll, NChanged: Integer;
  Doc: TImgDocument;
  S: TSmartObject;
  F: TSmartFilter;
  V: TSmartFxValues;
  Src, Want, A, B, Plain: TRaster;
  Bad: string;
begin
  NOk := 0;
  NAll := 0;
  NChanged := 0;
  Bad := '';
  for I := 0 to SmartFxCount - 1 do
  begin
    Doc := MakeDoc(S);
    try
      Check(SmartFilterNew(SmartFxName(I), F) and (F.FilterName = SmartFxId(I)) and
        (F.PsClass = SmartFxClass(I)), 'filter ' + SmartFxName(I) + ': made by name, with its id and class');
      V := SmartFxDefaults(I);
      TestValues(I, V);
      for K := 0 to High(V) do SmartFilterSetValue(F, K, V[K]);
      Check(SmartFilterParamCount(F) = Length(V), 'filter ' + SmartFxName(I) + ': its parameter count');
      AddF(S, F);
      Src := S.Source.Picture.Clone;
      try
        Check(S.Render, 'filter ' + SmartFxName(I) + ': renders');
        Pad := SmartFxSpread(I, V);
        Want := TRaster.Create(Src.Width + 2 * Pad, Src.Height + 2 * Pad);
        Want.Clear(MakePixel(0, 0, 0, 0));
        Want.CopyRect(Src, IntRect(0, 0, Src.Width, Src.Height), Pad, Pad);
        Direct(I, V, Want);
        A := OnCanvas(S.Raster, S.Left, S.Top);
        B := OnCanvas(Want, 12 - Pad, 9 - Pad);
        Plain := OnCanvas(Src, 12, 9);
        Inc(NAll);
        if SameRaster(A, B) then Inc(NOk) else Bad := Bad + ' ' + SmartFxName(I) +
          Format('(%d)', [MaxDiff(A, B)]);
        if not SameRaster(A, Plain) then Inc(NChanged);
        A.Free;
        B.Free;
        Plain.Free;
        Want.Free;
      finally
        Src.Free;
      end;
    finally
      Doc.Free;
    end;
  end;
  if Bad <> '' then WriteLn('  differ:', Bad);
  Check(NOk = NAll, Format('every ImgSmartFx filter through a smart object = the effect called directly (%d of %d)',
    [NOk, NAll]));
  Check(NChanged >= NAll - 3, Format('the filters change the picture (%d of %d; Curves and Channel Mixer at ' +
    'their defaults and Liquify without a mesh do not)', [NChanged, NAll]));
  Check(SmartFxCount >= 30, Format('%d filters in ImgSmartFx', [SmartFxCount]));
  (* the Add list *)
  K := 0;
  for I := 0 to SmartFilterChoiceCount - 1 do
    if SmartFxFindName(SmartFilterChoice(I)) >= 0 then Inc(K);
  Check(K >= 28, Format('the Add list offers the new filters (%d)', [K]));
end;

(* ---- descriptors as Photoshop writes them ---- *)

function Item(const Cls, Nm: string): TPsdDescNode;
begin
  Result := PsdDescNew('null');
  Result.SetBool('enab', True);
  Result.SetStr('Nm  ', Nm);
  Result.AddObj('Fltr', Cls);
end;

function Parse(N: TPsdDescNode; out F: TSmartFilter): Boolean;
var
  B: TBytes;
begin
  B := PsdDescWrite(N);
  N.Free;
  Result := SmartFilterFromPsBytes(B, F);
end;

function ChRef(const Ch: string): TPsdDescNode;
var
  O: TPdOut;
begin
  O.B := nil;
  O.N := 0;
  PdW32(O, 1);
  PdWKey(O, 'Enmr');
  PdW32(O, 0);
  PdW32(O, 0); PdWKey(O, 'Chnl');
  PdW32(O, 0); PdWKey(O, 'Chnl');
  PdW32(O, 0); PdWKey(O, Ch);
  Result := TPsdDescNode.Create('Chnl', 'obj ');
  Result.Raw := PdDone(O);
end;

function LongList(const Key: string; A, B: Integer): TPsdDescNode;
var
  N: TPsdDescNode;
begin
  Result := TPsdDescNode.Create(Key, 'VlLs');
  N := TPsdDescNode.Create('', 'long');
  N.IntVal := A;
  Result.Add(N);
  N := TPsdDescNode.Create('', 'long');
  N.IntVal := B;
  Result.Add(N);
end;

function ListObj(L: TPsdDescNode; const Cls: string): TPsdDescNode;
begin
  Result := TPsdDescNode.Create('', 'Objc');
  Result.ClassId := Cls;
  L.Add(Result);
end;

procedure TestDescriptors;
var
  N, Fl, L, O, C, P: TPsdDescNode;
  F, G: TSmartFilter;
  A: TAdjustParams;
  B: TBytes;
  Used: Integer;
  Doc: TImgDocument;
  S: TSmartObject;
  R1, R2: TRaster;
  K, J: Integer;
  V: TSmartFxValues;
  Ok: Boolean;
begin
  (* Twirl: Angl, a long *)
  N := Item('Twrl', 'Twirl...');
  N.Find('Fltr').SetInt('Angl', 120);
  Check(Parse(N, F) and (F.FilterName = 'PS:Twirl') and (F.Name = 'Twirl') and (F.Params[0] = 120),
    'descriptor: Twirl (Angl 120)');
  (* Spherize: Amnt, mode enum *)
  N := Item('Sphr', 'Spherize...');
  N.Find('Fltr').SetInt('Amnt', -60);
  N.Find('Fltr').SetEnum('SphM', 'SphM', 'HrzO');
  Check(Parse(N, F) and (F.FilterName = 'PS:Spherize') and (F.Params[0] = -60) and (F.Params[1] = 1),
    'descriptor: Spherize (Amnt -60, horizontal only)');
  (* Wave: ten members *)
  N := Item('Wave', 'Wave...');
  Fl := N.Find('Fltr');
  Fl.SetEnum('Wvtp', 'Wvtp', 'WvTr');
  Fl.SetInt('NmbG', 3);
  Fl.SetInt('WLMn', 20);
  Fl.SetInt('WLMx', 80);
  Fl.SetInt('AmMn', 4);
  Fl.SetInt('AmMx', 30);
  Fl.SetInt('SclH', 90);
  Fl.SetInt('SclV', 80);
  Fl.SetEnum('UndA', 'UndA', 'WrpA');
  Fl.SetInt('RndS', 4242);
  Check(Parse(N, F) and (F.FilterName = 'PS:Wave') and (F.Params[0] = 3) and (F.Params[1] = 20) and
    (F.Params[2] = 80) and (SmartFilterValue(F, 3) = 4) and (SmartFilterValue(F, 4) = 30) and
    (SmartFilterValue(F, 5) = 90) and (SmartFilterValue(F, 6) = 80) and (SmartFilterValue(F, 7) = 1) and
    (SmartFilterValue(F, 8) = 0) and (SmartFilterValue(F, 9) = 4242), 'descriptor: Wave (all ten members)');
  (* Smart Sharpen: a long class id, unit floats *)
  N := Item('smartSharpen', 'Smart Sharpen...');
  Fl := N.Find('Fltr');
  Fl.SetUnit('Amnt', '#Prc', 150);
  Fl.SetUnit('Rds ', '#Pxl', 2.5);
  Fl.SetUnit('noiseReduction', '#Prc', 20);
  Check(Parse(N, F) and (F.FilterName = 'PS:Smart Sharpen') and (F.Params[0] = 150) and
    (F.Params[1] = 2.5) and (F.Params[2] = 20), 'descriptor: Smart Sharpen (string class id, unit floats)');
  (* Reduce Noise: a list of per-channel objects *)
  N := Item('denoise', 'Reduce Noise...');
  Fl := N.Find('Fltr');
  L := TPsdDescNode.Create('channelDenoise', 'VlLs');
  Fl.Add(L);
  O := ListObj(L, 'channelDenoiseParams');
  O.Add(ChRef('Cmps'));
  O.SetInt('Amnt', 8);
  O.SetInt('EdgF', 40);
  Fl.SetUnit('ClNs', '#Prc', 30);
  Fl.SetUnit('Shrp', '#Prc', 10);
  Check(Parse(N, F) and (F.FilterName = 'PS:Reduce Noise') and (F.Params[0] = 8) and (F.Params[1] = 40) and
    (F.Params[2] = 30) and (SmartFilterValue(F, 3) = 10), 'descriptor: Reduce Noise (channel list)');
  (* blend options *)
  N := Item('Avrg', 'Average');
  O := N.AddObj('blendOptions', 'blendOptions');
  O.SetUnit('Opct', '#Prc', 50);
  O.SetEnum('Md  ', 'BlnM', 'Mltp');
  Check(Parse(N, F) and (F.FilterName = 'PS:Average') and (Abs(F.Opacity - 128) <= 1) and (F.Blend = bmMultiply),
    'descriptor: Average with blend options (50 %, Multiply)');
  (* Hue/Saturation: the master and one range *)
  N := Item('HStr', 'Hue/Saturation...');
  Fl := N.Find('Fltr');
  Fl.SetBool('Clrz', False);
  L := TPsdDescNode.Create('Adjs', 'VlLs');
  Fl.Add(L);
  O := ListObj(L, 'Hst2');
  O.SetInt('H   ', 20);
  O.SetInt('Strt', -30);
  O.SetInt('Lght', 10);
  O := ListObj(L, 'Hst2');
  O.SetInt('LclR', 1);
  O.SetInt('BgnR', 315);
  O.SetInt('BgnS', 345);
  O.SetInt('EndS', 15);
  O.SetInt('EndR', 45);
  O.SetInt('H   ', 0);
  O.SetInt('Strt', 50);
  O.SetInt('Lght', 0);
  Check(Parse(N, F) and (F.FilterName = 'PS:Hue/Saturation') and (F.Params[0] = 20) and (F.Params[1] = -30) and
    (F.Params[2] = 10), 'descriptor: Hue/Saturation master (20, -30, 10)');
  Check(AdjustParamsFromBytes(F.Data, 0, Length(F.Data), A) and (A.HueSatX.Ranges[0].Sat = 50) and
    (A.HueSatX.Ranges[0].A = 315), 'descriptor: Hue/Saturation keeps the reds range in its setting');
  (* drawn = ApplyAdjustParams with that whole setting *)
  Doc := MakeDoc(S);
  try
    AddF(S, F);
    S.Render;
    R1 := S.Source.Picture.Clone;
    ApplyAdjustParams(R1, A);
    R2 := OnCanvas(R1, 12, 9);
    R1.Free;
    R1 := OnCanvas(S.Raster, S.Left, S.Top);
    Check(SameRaster(R1, R2), 'descriptor: Hue/Saturation drawn with its ranges');
    R1.Free;
    R2.Free;
  finally
    Doc.Free;
  end;
  (* Levels: composite and red *)
  N := Item('Lvls', 'Levels...');
  Fl := N.Find('Fltr');
  L := TPsdDescNode.Create('Adjs', 'VlLs');
  Fl.Add(L);
  O := ListObj(L, 'LvlA');
  O.Add(ChRef('Cmps'));
  O.Add(LongList('Inpt', 10, 240));
  O.SetDbl('Gmm ', 1.2);
  O := ListObj(L, 'LvlA');
  O.Add(ChRef('Rd  '));
  O.Add(LongList('Otpt', 0, 200));
  Check(Parse(N, F) and (F.FilterName = 'PS:Levels') and (F.Params[0] = 10) and (F.Params[1] = 240) and
    (Abs(F.Params[2] - 1.2) < 1E-6), 'descriptor: Levels composite (10, 240, gamma 1.2)');
  Check(AdjustParamsFromBytes(F.Data, 0, Length(F.Data), A) and (A.Levels[tcRed].OutWhite = 200),
    'descriptor: Levels red channel output 200');
  (* Curves: a point list *)
  N := Item('Crvs', 'Curves...');
  Fl := N.Find('Fltr');
  L := TPsdDescNode.Create('Adjs', 'VlLs');
  Fl.Add(L);
  O := ListObj(L, 'CrvA');
  O.Add(ChRef('Cmps'));
  C := TPsdDescNode.Create('Crv ', 'VlLs');
  O.Add(C);
  P := ListObj(C, 'Pnt ');
  P.SetDbl('Hrzn', 0);
  P.SetDbl('Vrtc', 0);
  P := ListObj(C, 'Pnt ');
  P.SetDbl('Hrzn', 128);
  P.SetDbl('Vrtc', 170);
  P := ListObj(C, 'Pnt ');
  P.SetDbl('Hrzn', 255);
  P.SetDbl('Vrtc', 255);
  Check(Parse(N, F) and (F.FilterName = 'PS:Curves') and AdjustParamsFromBytes(F.Data, 0, Length(F.Data), A) and
    (Length(A.Curves.Points[tcMaster]) = 3) and (A.Curves.Points[tcMaster][1].X = 128) and
    (A.Curves.Points[tcMaster][1].Y = 170), 'descriptor: Curves (0,0) (128,170) (255,255)');
  (* smartfx2: Camera Raw is drawn now; Liquify only with a mesh (TestSmartFx2) *)
  N := Item('Adobe Camera Raw Filter', 'Camera Raw Filter...');
  Check(Parse(N, F) and (F.FilterName = 'PS:Camera Raw Filter') and (Pos('Camera Raw', F.Name) > 0),
    'descriptor: Camera Raw is listed by name and drawn');
  N := Item('LqFy', 'Liquify...');
  Check(Parse(N, F) and (F.FilterName = ''), 'descriptor: Liquify without a mesh is not drawn');
  (* written back: values set, Photoshop's other members kept *)
  N := Item('Twrl', 'Twirl...');
  N.Find('Fltr').SetInt('Angl', 120);
  N.Find('Fltr').SetInt('xtra', 7);
  N.SetInt('xItm', 3);
  Parse(N, F);
  F.Params[0] := -45;
  B := SmartFilterToPsBytes(F);
  N := PsdDescParse(B, 0, Length(B), Used);
  try
    Check((N <> nil) and (N.Find('Fltr') <> nil) and (N.Find('Fltr').ClassId = 'Twrl') and
      (Round(N.Find('Fltr').GetDbl('Angl', 0)) = -45) and
      (N.Find('Fltr').GetInt('xtra', 0) = 7) and (N.GetInt('xItm', 0) = 3),
      'written back: the new angle, unknown members kept');
  finally
    N.Free;
  end;
  Check(SmartFilterFromPsBytes(B, G) and (G.FilterName = 'PS:Twirl') and (G.Params[0] = -45),
    'written back: reads as the same filter');
  (* every filter round-trips through its descriptor *)
  Used := 0;
  for K := 0 to SmartFxCount - 1 do
  begin
    if SmartFxKind(K) = sfLiquify then (* smartfx2: needs a mesh, TestSmartFx2 *)
    begin
      Inc(Used);
      Continue;
    end;
    SmartFilterNew(SmartFxName(K), F);
    V := SmartFxDefaults(K);
    TestValues(K, V);
    for J := 0 to High(V) do SmartFilterSetValue(F, J, V[J]);
    B := SmartFilterToPsBytes(F);
    if SmartFilterFromPsBytes(B, G) and (G.FilterName = F.FilterName) then
    begin
      Ok := SmartFilterParamCount(G) = Length(V);
      for J := 0 to High(V) do
        if Abs(SmartFilterValue(G, J) - V[J]) > 1E-4 then Ok := False;
      if Ok then Inc(Used) else WriteLn('  round trip differs: ', SmartFxName(K));
    end
    else
      WriteLn('  round trip fails: ', SmartFxName(K));
  end;
  Check(Used = SmartFxCount, Format('every filter reads back from the descriptor it writes (%d of %d)',
    [Used, SmartFxCount]));
end;


(* ---------------------------------------------------------------------- *)
(* filter masks                                                            *)
(* ---------------------------------------------------------------------- *)

procedure BeW(var B: TBytes; V: Int64; N: Integer);
var
  I, L: Integer;
begin
  L := Length(B);
  SetLength(B, L + N);
  for I := 0 to N - 1 do B[L + I] := (V shr (8 * (N - 1 - I))) and $FF;
end;

procedure BeBytes(var B: TBytes; const D: TBytes);
var
  L: Integer;
begin
  L := Length(B);
  SetLength(B, L + Length(D));
  if Length(D) > 0 then Move(D[0], B[L], Length(D));
end;

(* the mask plane (W x H bytes) compressed as Comp *)
function PackPlane(const Plane: TBytes; W, H, Comp: Integer): TBytes;
var
  Y: Integer;
  Row: TBytes;
  Rows: array of TBytes;
begin
  Result := nil;
  case Comp of
    0: Result := Copy(Plane);
    1:
      begin
        SetLength(Rows, H);
        for Y := 0 to H - 1 do
        begin
          Row := Copy(Plane, Y * W, W);
          Rows[Y] := PackBitsEncode(Row, W);
          BeW(Result, Length(Rows[Y]), 2);
        end;
        for Y := 0 to H - 1 do BeBytes(Result, Rows[Y]);
      end;
    2: Result := ZCompress(Plane);
  end;
end;

(* an 'FEid' block body: one item for Id with the mask rect L, T, R, B *)
function FEidBody(const Id: string; L, T, R, B: Integer; const Plane: TBytes; Comp: Integer): TBytes;
var
  Item, Body, Data: TBytes;
  I: Integer;
begin
  Body := nil;
  BeW(Body, 0, 4); BeW(Body, 0, 4); BeW(Body, 0, 4); BeW(Body, 0, 4); (* the input's rect *)
  BeW(Body, 8, 4);  (* depth *)
  BeW(Body, 0, 4);  (* channel count: then 2 channels, not written *)
  BeW(Body, 0, 4);
  BeW(Body, 0, 4);
  Item := nil;
  BeW(Item, Length(Id), 1);
  for I := 1 to Length(Id) do BeW(Item, Ord(Id[I]), 1);
  BeW(Item, 1, 4);
  BeW(Item, Length(Body), 8);
  BeBytes(Item, Body);
  (* the extra: the mask *)
  BeW(Item, 1, 1);
  BeW(Item, T, 4); BeW(Item, L, 4); BeW(Item, B, 4); BeW(Item, R, 4);
  Data := PackPlane(Plane, R - L, B - T, Comp);
  BeW(Item, Length(Data) + 2, 8);
  BeW(Item, Comp, 2);
  BeBytes(Item, Data);
  Result := nil;
  BeW(Result, 3, 4);
  BeW(Result, Length(Item), 8);
  BeBytes(Result, Item);
  while Length(Result) mod 4 <> 0 do BeW(Result, 0, 1);
end;

function MaskPlane(W, H: Integer): TBytes;
var
  X, Y: Integer;
begin
  Result := nil;
  SetLength(Result, W * H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if X < W div 3 then Result[Y * W + X] := 0
      else Result[Y * W + X] := Min(255, 100 + X * 5 + Y);
end;

function FindBytes(const D: TBytes; const S: AnsiString; From: Integer): Integer;
var
  I, J: Integer;
  Ok: Boolean;
begin
  for I := From to Length(D) - Length(S) do
  begin
    Ok := True;
    for J := 1 to Length(S) do
      if D[I + J - 1] <> Ord(S[J]) then
      begin
        Ok := False;
        Break;
      end;
    if Ok then Exit(I);
  end;
  Result := -1;
end;

function U32At(const D: TBytes; P: Integer): Cardinal;
begin
  Result := (Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or (Cardinal(D[P + 2]) shl 8) or D[P + 3];
end;

procedure PutU32(var D: TBytes; P: Integer; V: Cardinal);
begin
  D[P] := (V shr 24) and $FF;
  D[P + 1] := (V shr 16) and $FF;
  D[P + 2] := (V shr 8) and $FF;
  D[P + 3] := V and $FF;
end;

procedure TestFilterMasks;
var
  G, Plane, Body, Psd, Blk, Out_: TBytes;
  M: TLayerMask;
  Cm, X, Y, P, LM: Integer;
  Ok: Boolean;
  Doc, L: TImgDocument;
  S, T: TSmartObject;
  F: TSmartFilter;
  Ms: TMemoryStream;
  Want, Got: TRaster;
  Reasons: string;
begin
  Plane := MaskPlane(30, 20);
  for Cm := 0 to 2 do
  begin
    G := nil;
    Body := FEidBody('abc-123', 5, 4, 35, 24, Plane, Cm);
    PsdKeepAdd(G, '8BIM', 'FEid', Body, 0, Length(Body));
    Ok := SmartFilterMaskFromPsd(G, ['nope', 'abc-123'], True, M);
    if Ok then
    begin
      Ok := (M.Left = 5) and (M.Top = 4) and (M.Raster.Width = 30) and (M.Raster.Height = 20) and
        (M.DefaultColor = 255);
      for Y := 0 to 19 do
        for X := 0 to 29 do
          if M.ValueAt(5 + X, 4 + Y) <> Plane[Y * 30 + X] then Ok := False;
      Check(M.ValueAt(0, 0) = 255, Format('filter mask (compression %d): white outside its rectangle', [Cm]));
      M.Free;
    end;
    Check(Ok, Format('filter mask read from ''FEid'' (compression %d)', [Cm]));
  end;
  Check(not SmartFilterMaskFromPsd(G, ['other'], True, M) and (M = nil), 'filter mask: another id is not taken');
  (* a PSD: smart object, Invert, the filter mask on; the mask's pixels in 'FEid' *)
  Doc := MakeDoc(S);
  try
    SmartFilterNew('Invert', F);
    AddF(S, F);
    S.FilterMask := TLayerMask.CreateMask(30, 20, 255);
    S.FilterMask.Left := 5;
    S.FilterMask.Top := 4;
    for Y := 0 to 19 do
      for X := 0 to 29 do
        S.FilterMask.Raster[X, Y] := MakePixel(Plane[Y * 30 + X], Plane[Y * 30 + X], Plane[Y * 30 + X], 255);
    S.FilterMaskEnabled := True;
    S.Render;
    Want := Comp(Doc);
    Ms := TMemoryStream.Create;
    try
      SavePsdToStream(Doc, Ms);
      SetLength(Psd, Ms.Size);
      Move(Ms.Memory^, Psd[0], Ms.Size);
    finally
      Ms.Free;
    end;
    (* filterMaskEnable true *)
    P := FindBytes(Psd, 'filterMaskEnablebool', 0);
    Check(P > 0, 'PSD: the smart object''s filterMaskEnable is written');
    if P > 0 then Psd[P + 20] := 1;
    (* the 'FEid' block before 'lnk2', the layer and mask section longer *)
    Body := FEidBody(S.Source.Uuid, 5, 4, 35, 24, Plane, 1);
    Blk := nil;
    BeW(Blk, Ord('8'), 1); BeW(Blk, Ord('B'), 1); BeW(Blk, Ord('I'), 1); BeW(Blk, Ord('M'), 1);
    BeW(Blk, Ord('F'), 1); BeW(Blk, Ord('E'), 1); BeW(Blk, Ord('i'), 1); BeW(Blk, Ord('d'), 1);
    BeW(Blk, Length(Body), 4);
    BeBytes(Blk, Body);
    LM := 26;
    LM := LM + 4 + Integer(U32At(Psd, LM));
    LM := LM + 4 + Integer(U32At(Psd, LM));
    P := FindBytes(Psd, '8BIMlnk2', LM);
    Check(P > 0, 'PSD: the global ''lnk2'' block is there');
    if P > 0 then
    begin
      PutU32(Psd, LM, U32At(Psd, LM) + Cardinal(Length(Blk)));
      Out_ := Copy(Psd, 0, P);
      BeBytes(Out_, Blk);
      BeBytes(Out_, Copy(Psd, P, Length(Psd) - P));
      Ms := TMemoryStream.Create;
      try
        Ms.WriteBuffer(Out_[0], Length(Out_));
        Ms.Position := 0;
        L := LoadPsdFromStream(Ms);
        Reasons := PsdLastReasons;
      finally
        Ms.Free;
      end;
      try
        T := nil;
        for X := 0 to L.Count - 1 do
          if L[X] is TSmartObject then T := TSmartObject(L[X]);
        Check((T <> nil) and (T.FilterMask <> nil) and T.FilterMaskEnabled and (T.FilterMask.ValueAt(5, 4) = 0) and
          (T.FilterMask.ValueAt(30, 10) = Plane[6 * 30 + 25]), 'PSD: the filter mask''s pixels are read');
        Check((T <> nil) and T.Live and (Pos('filter mask', Reasons) = 0),
          'PSD: the smart object with its filter mask is redrawn live (' + StringReplace(Reasons, #10, '; ', [rfReplaceAll]) + ')');
        if (T <> nil) and T.Live then
        begin
          T.Render;
          Got := Comp(L);
          Check(MaxDiff(Got, Want) <= 1, 'PSD: re-rendered, the filter mask limits the filter as before');
          Got.Free;
        end;
      finally
        L.Free;
      end;
    end;
    Want.Free;
  finally
    Doc.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* warps                                                                   *)
(* ---------------------------------------------------------------------- *)

function Pinched(PW, PH: Integer): TSmartWarp;
begin
  Result := SmartWarpNone;
  Result.Style := 'warpCustom';
  Result.BoundsR := PW;
  Result.BoundsB := PH;
  Result.Mesh := SmartWarpFlatMesh(0, 0, PW, PH);
  Result.HasMesh := True;
  (* the inner points pulled towards the middle; the edges stay straight *)
  Result.Mesh[5] := FPoint(Result.Mesh[5].X + 3, Result.Mesh[5].Y + 2);
  Result.Mesh[6] := FPoint(Result.Mesh[6].X - 3, Result.Mesh[6].Y + 2);
  Result.Mesh[9] := FPoint(Result.Mesh[9].X + 3, Result.Mesh[9].Y - 2);
  Result.Mesh[10] := FPoint(Result.Mesh[10].X - 3, Result.Mesh[10].Y - 2);
end;

function PixDiff(A, B: TPixel): Integer;
begin
  Result := Max(Max(Abs(A.R - B.R), Abs(A.G - B.G)), Max(Abs(A.B - B.B), Abs(A.A - B.A)));
end;

function StripChunk(S: TMemoryStream; const Skip: AnsiString): TMemoryStream;
var
  P: PByte;
  Pos, Len: Integer;
  Id: AnsiString;
begin
  Result := TMemoryStream.Create;
  P := S.Memory;
  Result.WriteBuffer(P^, 8);
  Pos := 8;
  while Pos + 8 <= S.Size do
  begin
    SetLength(Id, 4);
    Move((P + Pos)^, Id[1], 4);
    Len := PInteger(P + Pos + 4)^;
    if Id <> Skip then Result.WriteBuffer((P + Pos)^, 8 + Len);
    Inc(Pos, 8 + Len);
  end;
  Result.Position := 0;
end;

procedure TestWarp;
const
  Presets: array[0..14] of string = ('warpArc', 'warpArcLower', 'warpArcUpper', 'warpArch', 'warpBulge',
    'warpShellLower', 'warpShellUpper', 'warpFlag', 'warpWave', 'warpFish', 'warpRise', 'warpFisheye',
    'warpInflate', 'warpSqueeze', 'warpTwist');
var
  W, W2: TSmartWarp;
  Pt: TFPoint;
  Pic, R, R0: TRaster;
  Q: TWarpQuad;
  NL, NT, I, Used: Integer;
  Doc, L: TImgDocument;
  S, T: TSmartObject;
  N, N2: TPsdDescNode;
  B: TBytes;
  Why, Reasons: string;
  Ok: Boolean;
  Ms, Ms2: TMemoryStream;
  F: TSmartFilter;
begin
  Pic := MakePhoto(24, 18);
  try
    W := SmartWarpNone;
    W.Style := 'warpCustom';
    W.BoundsR := 24;
    W.BoundsB := 18;
    W.Mesh := SmartWarpFlatMesh(0, 0, 24, 18);
    W.HasMesh := True;
    Check(not SmartWarpActive(W), 'warp: a flat mesh changes nothing (not drawn)');
    W := Pinched(24, 18);
    Check(SmartWarpActive(W), 'warp: a bent mesh is drawn');
    Pt := SmartWarpEval(W, 0, 0);
    Ok := (Abs(Pt.X) < 1E-4) and (Abs(Pt.Y) < 1E-4);
    Pt := SmartWarpEval(W, 1, 1);
    Ok := Ok and (Abs(Pt.X - 24) < 1E-4) and (Abs(Pt.Y - 18) < 1E-4);
    Pt := SmartWarpEval(W, 1, 0);
    Ok := Ok and (Abs(Pt.X - 24) < 1E-4) and (Abs(Pt.Y) < 1E-4);
    Check(Ok, 'warp: the patch''s corners are the mesh''s corners');
    Pt := SmartWarpEval(W, 0.5, 0);
    Check((Abs(Pt.X - 12) < 1E-4) and (Abs(Pt.Y) < 1E-4), 'warp: a straight edge stays straight');
    (* placed on its own rectangle *)
    Q := RectQuad(12, 9, 36, 27);
    R := SmartWarpRender(Pic, W, Q, NL, NT);
    try
      Check((NL = 12) and (NT = 9) and (R.Width = 24) and (R.Height = 18),
        Format('warp: the result covers the placement (%d, %d, %d x %d)', [NL, NT, R.Width, R.Height]));
      Check((PixDiff(R[0, 0], Pic[0, 0]) <= 24) and (PixDiff(R[23, 0], Pic[23, 0]) <= 24) and
        (PixDiff(R[0, 17], Pic[0, 17]) <= 24) and (PixDiff(R[23, 17], Pic[23, 17]) <= 24),
        'warp: the corner pixels stay at the corners');
      Check(PixDiff(R[6, 4], Pic[6, 4]) > 0, 'warp: inside, the picture moves');
    finally
      R.Free;
    end;
    (* placed on a perspective quad: the corners stay right *)
    Q[0] := FPoint(10, 8);
    Q[1] := FPoint(50, 12);
    Q[2] := FPoint(44, 40);
    Q[3] := FPoint(14, 36);
    R := SmartWarpRender(Pic, W, Q, NL, NT);
    R0 := PerspectiveWarp(Pic, 0, 0, Q, rqBilinear, I, Used);
    try
      Check((Abs(NL - I) <= 1) and (Abs(NT - Used) <= 1) and (Abs(R.Width - R0.Width) <= 1) and
        (Abs(R.Height - R0.Height) <= 1), Format('warp on a perspective quad: the same bounds as the quad ' +
        '(%d,%d %dx%d / %d,%d %dx%d)', [NL, NT, R.Width, R.Height, I, Used, R0.Width, R0.Height]));
    finally
      R.Free;
      R0.Free;
    end;
    (* the presets *)
    Ok := True;
    for I := 0 to High(Presets) do
    begin
      W2 := SmartWarpNone;
      W2.Style := Presets[I];
      W2.Value := 50;
      W2.BoundsR := 24;
      W2.BoundsB := 18;
      W2.Mesh := SmartWarpFlatMesh(0, 0, 24, 18);
      if not SmartWarpActive(W2) or not SmartWarpStyleKnown(Presets[I]) then Ok := False;
      Pt := SmartWarpEval(W2, 0.3, 0.6);
      if IsNan(Pt.X) or IsNan(Pt.Y) or (Abs(Pt.X) > 100) or (Abs(Pt.Y) > 100) then Ok := False;
      R := SmartWarpRender(Pic, W2, RectQuad(12, 9, 36, 27), NL, NT);
      if (R.Width = 0) or (R.Height = 0) then Ok := False;
      R.Free;
      W2.Value := 0;
      if SmartWarpActive(W2) then Ok := False;
    end;
    Check(Ok, 'warp presets: every style draws, bend 0 is no warp');
    (* descriptor *)
    N := PsdDescNew('warp');
    try
      SmartWarpToDesc(W, N);
      B := PsdDescWrite(N);
    finally
      N.Free;
    end;
    N2 := PsdDescParse(B, 0, Length(B), I);
    try
      Ok := (N2 <> nil) and SmartWarpFromDesc(N2, 24, 18, W2, Why) and W2.HasMesh and (W2.Style = 'warpCustom');
      for I := 0 to 15 do
        if Ok and ((Abs(W2.Mesh[I].X - W.Mesh[I].X) > 1E-4) or (Abs(W2.Mesh[I].Y - W.Mesh[I].Y) > 1E-4)) then Ok := False;
      Check(Ok, 'warp descriptor: written and read back (customEnvelopeWarp meshPoints)');
      Check((N2 <> nil) and (N2.Find('customEnvelopeWarp') <> nil) and
        (Length(N2.Find('customEnvelopeWarp').Find('meshPoints').Find('Hrzn').Doubles) = 16),
        'warp descriptor: 16 horizontal mesh values as Photoshop writes them');
    finally
      N2.Free;
    end;
    N := PsdDescNew('warp');
    try
      SmartWarpToDesc(W, N);
      N.SetEnum('warpStyle', 'warpStyle', 'warpSomethingNew');
      Ok := not SmartWarpFromDesc(N, 24, 18, W2, Why);
      Check(Ok and (Why <> ''), 'warp descriptor: an unknown style is refused, with a reason');
    finally
      N.Free;
    end;
  finally
    Pic.Free;
  end;
  (* a warped smart object: render, PSD, .fxp *)
  Doc := MakeDoc(S);
  try
    R0 := Comp(Doc);
    S.Warp := Pinched(24, 18);
    Check(S.Render and (S.Left = 12) and (S.Top = 9), 'warped smart object: renders in place');
    R := Comp(Doc);
    Check(not SameRaster(R, R0), 'warped smart object: the warp shows');
    R0.Free;
    SmartFilterNew('Twirl', F);
    AddF(S, F);
    S.Render;
    R.Free;
    R := Comp(Doc);
    L := nil;
    Ms := TMemoryStream.Create;
    try
      SavePsdToStream(Doc, Ms);
      Ms.Position := 0;
      L := LoadPsdFromStream(Ms);
      Reasons := PsdLastReasons;
      T := nil;
      for I := 0 to L.Count - 1 do
        if L[I] is TSmartObject then T := TSmartObject(L[I]);
      Ok := (T <> nil) and T.Warp.HasMesh and SmartWarpActive(T.Warp);
      if Ok then
        for I := 0 to 15 do
          if (Abs(T.Warp.Mesh[I].X - S.Warp.Mesh[I].X) > 1E-3) or (Abs(T.Warp.Mesh[I].Y - S.Warp.Mesh[I].Y) > 1E-3) then
            Ok := False;
      Check(Ok, 'PSD: the warp is written and read back');
      Check((T <> nil) and T.CanRender and T.Live and (Pos('warp', Reasons) = 0),
        'PSD: the warped smart object with Twirl is redrawn live (' + StringReplace(Reasons, #10, '; ', [rfReplaceAll]) + ')');
    finally
      Ms.Free;
      L.Free;
    end;
    (* .fxp: 'SMPL' keeps the warp and the extra parameters *)
    SmartFilterNew('Wave', F);
    SmartFilterSetValue(F, 9, 31);
    AddF(S, F);
    S.Render;
    Ms := TMemoryStream.Create;
    try
      SaveNativeToStream(Doc, Ms);
      Ms.Position := 0;
      L := LoadNativeFromStream(Ms);
      try
        T := TSmartObject(L[L.Count - 1]);
        Check((L[L.Count - 1] is TSmartObject) and T.Warp.HasMesh and (Abs(T.Warp.Mesh[5].X - S.Warp.Mesh[5].X) < 1E-4) and
          (Length(T.Filters) = 2) and (T.Filters[1].FilterName = 'PS:Wave') and (SmartFilterValue(T.Filters[1], 9) = 31),
          '.fxp: the warp and the tenth Wave parameter come back');
        T.Render;
        R0 := Comp(L);
        R.Free;
        R := Comp(Doc);
        Check(SameRaster(R, R0), '.fxp: the same picture');
        R0.Free;
      finally
        L.Free;
      end;
      (* an older reader: no 'SMPL' *)
      Ms2 := StripChunk(Ms, 'SMPL');
      try
        Check(Ms2.Size < Ms.Size, '.fxp: the ''SMPL'' chunk is written');
        L := LoadNativeFromStream(Ms2);
        try
          T := TSmartObject(L[L.Count - 1]);
          Check((L[L.Count - 1] is TSmartObject) and not SmartWarpActive(T.Warp) and (Length(T.Filters) = 2),
            '.fxp without ''SMPL'' (an older writer): loads, no warp');
        finally
          L.Free;
        end;
      finally
        Ms2.Free;
      end;
    finally
      Ms.Free;
    end;
    R.Free;
  finally
    Doc.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* the painting policy                                                     *)
(* ---------------------------------------------------------------------- *)

procedure TestPaintPolicy;
var
  Doc: TImgDocument;
  S: TSmartObject;
  Msg: string;
begin
  Doc := MakeDoc(S);
  try
    Check(SmartPaintRefused(Doc, Msg) and (Pos('Rasterize', Msg) > 0) and (Pos('new layer', Msg) > 0),
      'painting on a smart object is refused, with what to do instead');
    Doc.MaskTarget := True;
    Check(not SmartPaintRefused(Doc, Msg), 'painting its layer mask is allowed');
    Doc.MaskTarget := False;
    Doc.ActiveIndex := 0;
    Check(not SmartPaintRefused(Doc, Msg), 'painting a pixel object is allowed');
    Doc.ActiveIndex := Doc.Count - 1;
    ExecuteMacroCommand(Doc, 'object.smart-to-pixels', nil, nil);
    Check(not (Doc[Doc.ActiveIndex] is TSmartObject) and not SmartPaintRefused(Doc, Msg),
      'after Convert to Pixels it can be painted');
  finally
    Doc.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* selection tools -> macro -> replay                                      *)
(* ---------------------------------------------------------------------- *)

function SameMask(A, B: TMask): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(A.RowPtr(0), B.RowPtr(0), A.Width * A.Height));
end;

function SelDoc: TImgDocument;
var
  O: TImgObject;
  X, Y: Integer;
begin
  Result := TImgDocument.Create(80, 60, MakePixel(250, 250, 250));
  O := Result.AddObject('Shapes');
  for Y := 0 to 59 do
    for X := 0 to 79 do
      if Sqr(X - 50) + Sqr(Y - 30) < 200 then O.Raster[X, Y] := MakePixel(200, 30, 30, 255)
      else if (X < 20) and (Y > 35) then O.Raster[X, Y] := MakePixel(30, 30, 200, 255)
      else O.Raster[X, Y] := MakePixel(0, 0, 0, 0);
end;

(* FPTools' lasso: a pointer position is kept when it is 2 screen pixels
   from the last one kept; the selection is drawn at mouse-up *)
procedure SimLasso(Doc: TImgDocument; Zoom: Single; const Path: array of TFPoint; Op: TMaskOp; Feather: Integer);
var
  Pts: TFPointArray;
  I: Integer;
begin
  SetLength(Pts, 1);
  Pts[0] := Path[0];
  for I := 1 to High(Path) do
    if SelLassoKeeps(Pts[High(Pts)], Path[I], Zoom) then
    begin
      SetLength(Pts, Length(Pts) + 1);
      Pts[High(Pts)] := Path[I];
    end;
  if Length(Pts) >= 3 then
    SelRun(Doc, nil, 'mask.lasso', SelPointsParams(Pts, Op, Feather, True), 'Freehand Mask');
end;

procedure TestSelections;
var
  Doc, D2: TImgDocument;
  Snaps: TList;
  M: TMacro;
  Mac2: TMacro;
  Lines: TStringList;
  Path: array of TFPoint;
  I, K, W, H: Integer;
  Ok, AllOk: Boolean;
  Direct: TMask;
  Pts: TFPointArray;
  Txt: string;
  Sub: TMacro;
  Mo: TMarqueeOptions;
  R: TIntRect;
  Pm: TMacroParams;

  procedure Snap;
  begin
    Snaps.Add(Doc.Mask.Clone);
  end;

begin
  Snaps := TList.Create;
  Doc := SelDoc;
  Lines := TStringList.Create;
  try
    MacroRecorder.Start('selections');
    (* rectangle: mouse-down (10.4, 8.6), up at (41.2, 30.5); the tool rounds *)
    SelRun(Doc, nil, 'mask.rect', SelRectParams(IntRect(Round(10.4), Round(8.6), Round(41.2), Round(30.5)),
      moReplace, 0), 'Rectangle Mask');
    Snap;
    Direct := TMask.Create(80, 60);
    MaskRect(Direct, IntRect(Round(10.4), Round(8.6), Round(41.2), Round(30.5)), moReplace, 0);
    Check(SameMask(Direct, Doc.Mask), 'rectangle tool: the same selection as before (MaskRect)');
    Direct.Free;
    (* lasso, adding, at 150 % zoom, with fractional positions *)
    SetLength(Path, 60);
    for I := 0 to 59 do
      Path[I] := FPoint(45 + 18 * Cos(I * 2 * Pi / 60) + 0.137 * (I mod 3),
        28 + 14 * Sin(I * 2 * Pi / 60) + 0.071 * (I mod 5));
    SimLasso(Doc, 1.5, Path, moAdd, 0);
    Snap;
    (* ellipse, subtract, feathered *)
    SelRun(Doc, nil, 'mask.ellipse', SelEllipseParams(IntRect(30, 20, 52, 40), moSubtract, 4, True), 'Ellipse Mask');
    Snap;
    (* a fixed size marquee: the rectangle the tool works out is recorded *)
    DefaultMarqueeOptions(Mo);
    Mo.Style := msFixedSize;
    Mo.SizeW := 12;
    Mo.SizeH := 7;
    FixedSizePixels(Mo, 72, W, H);
    R := MarqueeFixedRect(W, H, 60.3, 44.8, False);
    SelRun(Doc, nil, 'mask.rect', SelRectParams(R, moAdd, 0), 'Rectangle Mask');
    Snap;
    (* polygon, intersect, hard edged ellipse after it *)
    SetLength(Pts, 5);
    Pts[0] := FPoint(2.5, 2.25);
    Pts[1] := FPoint(75.75, 4);
    Pts[2] := FPoint(70.1, 57.9);
    Pts[3] := FPoint(30, 50.33);
    Pts[4] := FPoint(4, 40);
    SelRun(Doc, nil, 'mask.polygon', SelPointsParams(Pts, moIntersect, 0, True), 'Polygon Mask');
    Snap;
    SelRun(Doc, nil, 'mask.ellipse', SelEllipseParams(IntRect(5, 40, 25, 58), moAdd, 0, False), 'Ellipse Mask');
    Snap;
    (* magic wand: the red disc, then the blue corner added *)
    SelRun(Doc, nil, 'mask.wand', SelWandParams(50, 30, 20, True, True, moReplace), 'Magic Wand');
    Snap;
    SelRun(Doc, nil, 'mask.wand', SelWandParams(5, 50, 10, False, True, moAdd), 'Magic Wand');
    Snap;
    SelRun(Doc, nil, 'mask.color-range', SelColorRangeParams(52, 31, 40, True, moSubtract), 'Color Range Mask');
    Snap;
    M := MacroRecorder.Stop;
    try
      Check((M <> nil) and (M.Count = Snaps.Count), Format('recorded: one step per selection (%d)', [M.Count]));
      Txt := '';
      for I := 0 to M.Count - 1 do Txt := Txt + M[I].CommandId + ' ';
      Check(Txt = 'mask.rect mask.lasso mask.ellipse mask.rect mask.polygon mask.ellipse mask.wand mask.wand ' +
        'mask.color-range ', 'recorded: ' + Txt);
      Check((Pos('.', M[1].Params.Str('points')) > 0) and (M[3].Params.Rect('rect').Right - M[3].Params.Rect('rect').Left = W),
        'recorded: lasso points with their fractions, the fixed size rectangle as drawn');
      (* through text, as a macro file *)
      M.SaveToStrings(Lines);
      Mac2 := TMacro.Create;
      try
        Mac2.LoadFromStrings(Lines);
        AllOk := Mac2.Count = Snaps.Count;
        for K := 1 to Mac2.Count do
        begin
          D2 := SelDoc;
          Sub := TMacro.Create;
          try
            for I := 0 to K - 1 do Sub.Add(Mac2[I].Clone);
            PlayMacro(Sub, D2);
            Ok := SameMask(D2.Mask, TMask(Snaps[K - 1]));
            if not Ok then
            begin
              AllOk := False;
              WriteLn('  replay differs after step ', K, ' (', Mac2[K - 1].CommandId, ')');
            end;
          finally
            Sub.Free;
            D2.Free;
          end;
        end;
        Check(AllOk, 'replayed from the macro file: the same selection after every step, byte for byte');
      finally
        Mac2.Free;
      end;
    finally
      M.Free;
    end;
    Check(not TMask(Snaps[4]).IsEmpty and not TMask(Snaps[6]).IsEmpty, 'the selections are not empty');
    (* the step the old macros have still plays *)
    D2 := SelDoc;
    Direct := TMask.Create(80, 60);
    Mac2 := TMacro.Create;
    Pm := TMacroParams.Create;
    try
      try
        Pm.SetRect('rect', IntRect(10, 10, 40, 30));
        Pm.SetStr('mode', 'replace');
        Pm.SetInt('feather', 0);
        Mac2.Add('mask.ellipse', Pm);
        PlayMacro(Mac2, D2);
        MaskEllipse(Direct, Mac2[0].Params.Rect('rect'), moReplace, 0);
        Check(SameMask(Direct, D2.Mask), 'an old mask.ellipse step plays as before (antialiased)');
      except
        on E: Exception do Check(False, 'old mask.ellipse step: ' + E.Message);
      end;
    finally
      Pm.Free;
      Mac2.Free;
      Direct.Free;
      D2.Free;
    end;
  finally
    for I := 0 to Snaps.Count - 1 do TMask(Snaps[I]).Free;
    Snaps.Free;
    Lines.Free;
    Doc.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestFilters;
  TestDescriptors;
  TestFilterMasks;
  TestWarp;
  TestPaintPolicy;
  TestSelections;
  WriteLn(Format('TestSmartPlus: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
