program TestAdjustCmd;

(*
  FMXPaint - tests for the adjustment-layer macro commands (ImgAdjustCmd):
  adjust.add / adjust.set and the adjust.get query.

  - every kind added through adjust.add, at 8 and 16 bits, gives the same
    pixels (and parameters) as adding the layer directly;
  - the settings JSON round-trips every kind (sampled and random values);
  - typed parameters, adjust.set patches, kind changes, position, clip,
    mask, opacity, blend, colour lookup from a file;
  - undo / redo through the app's runner pattern (push, exec, record);
  - record -> save -> load -> replay on another document gives identical
    pixels; a batch job plays the macro over two files;
  - bad parameters are refused and change nothing;
  - the agent's tool list has the commands and the query, and the tools
    run (arguments as JSON objects).

  Build: fpc -Mdelphi -O2 -Fu<wt>/src -Fi<wt>/src -FU<dir> -FE<dir> tests/TestAdjustCmd.dpr
  Uses FMX_TEST_OUT (or the temp folder) for its files.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgTone, ImgFilters, ImgUndo, ImgFile, ImgJson,
  ImgMacro, ImgBatch, ImgAdjust, ImgAdjustMore, ImgAdjustCmd, ImgHiBit, ImgLayers,
  ImgLayersHi, ImgAi, ImgAgent;

var
  Passed, Failed: Integer;
  Root: string;
  Seed: Cardinal = 12345;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

function Rnd(N: Integer): Integer;
begin
  Seed := Seed * 1103515245 + 12345;
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function RndIn(A, B: Integer): Integer;
begin
  Result := A + Rnd(B - A + 1);
end;

function StrBytes(const S: string): TBytes;
begin
  SetLength(Result, Length(S));
  if S <> '' then Move(S[1], Result[0], Length(S));
end;

(* a 2x2x2 .cube table with red and blue swapped *)
function CubeText: string;
var
  R, G, B: Integer;
begin
  Result := 'TITLE "swap"'#10'LUT_3D_SIZE 2'#10;
  for B := 0 to 1 do
    for G := 0 to 1 do
      for R := 0 to 1 do Result := Result + Format('%d %d %d'#10, [B, G, R]);
end;

(* ---------------------------------------------------------------------- *)
(* documents                                                               *)
(* ---------------------------------------------------------------------- *)

function MakeDoc(Bits: Integer): TImgDocument;
var
  X, Y: Integer;
  O: TImgObject;
  H: TRaster16;
begin
  Result := TImgDocument.Create(40, 28, clWhitePx);
  for Y := 0 to 27 do
    for X := 0 to 39 do
      Result[0].Raster[X, Y] := MakePixel(X * 6, Y * 9, (X * Y) mod 256);
  O := Result.AddObject('Top');
  for Y := 4 to 20 do
    for X := 8 to 30 do
      O.Raster[X, Y] := MakePixel(200, 40 + X * 4, 90, 150 + Y * 4);
  Result.ActiveIndex := 1;
  if Bits = 16 then
  begin
    HiSetDocumentDepth(Result, 16);
    (* detail 8 bits cannot hold *)
    H := ObjHi(Result[0]);
    if H <> nil then
      for Y := 0 to 27 do
        for X := 0 to 39 do
          H.PixelPtr(X, Y)^.G := Y * 9 * 257 + X * 3;
  end;
  Result.Changed;
end;

function Comp8(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  D.Composite(Result);
end;

function SameRaster(A, B: TRaster): Boolean;
var
  I: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if Result then
    for I := 0 to A.Width * A.Height - 1 do
      if PCardinal(@A.Data[I])^ <> PCardinal(@B.Data[I])^ then Exit(False);
end;

function SameComposite(A, B: TImgDocument): Boolean;
var
  RA, RB: TRaster;
  HA, HB: TRaster16;
  X, Y: Integer;
  PA, PB: PPixel16;
begin
  RA := Comp8(A);
  RB := Comp8(B);
  try
    Result := SameRaster(RA, RB);
  finally
    RA.Free;
    RB.Free;
  end;
  if Result and (A.BitDepth = 16) then
  begin
    HA := TRaster16.Create(0, 0);
    HB := TRaster16.Create(0, 0);
    try
      HiComposite(A, HA);
      HiComposite(B, HB);
      Result := (HA.Width = HB.Width) and (HA.Height = HB.Height);
      if Result then
        for Y := 0 to HA.Height - 1 do
          for X := 0 to HA.Width - 1 do
          begin
            PA := HA.PixelPtr(X, Y);
            PB := HB.PixelPtr(X, Y);
            if (PA^.R <> PB^.R) or (PA^.G <> PB^.G) or (PA^.B <> PB^.B) or (PA^.A <> PB^.A) then
              Exit(False);
          end;
    finally
      HA.Free;
      HB.Free;
    end;
  end;
end;

(* a fingerprint of everything a command could change *)
function DocSig(D: TImgDocument): string;
var
  R: TRaster;
  I: Integer;
  H: Cardinal;
  A: TAdjustmentObject;
begin
  R := Comp8(D);
  try
    H := 2166136261;
    for I := 0 to R.Width * R.Height - 1 do
      H := (H xor PCardinal(@R.Data[I])^) * 16777619;
  finally
    R.Free;
  end;
  Result := Format('%d/%d/%x', [D.Count, D.ActiveIndex, H]);
  for I := 0 to D.Count - 1 do
  begin
    Result := Result + Format('|%s,%d,%d,%d,%d', [D[I].Name, D[I].Opacity, Ord(D[I].BlendMode),
      Ord(D[I].Visible), Ord(D[I].Clipped)]);
    A := AdjustmentAt(D, I);
    if A <> nil then Result := Result + ',' + AdjustParamsToJson(A.Params);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* parameters                                                              *)
(* ---------------------------------------------------------------------- *)

function SampleParams(K: TAdjustKind): TAdjustParams;
begin
  Result := AdjustDefaults(K);
  case K of
    akLevels:
      begin
        Result.Levels[tcMaster].InBlack := 20;
        Result.Levels[tcMaster].InWhite := 230;
        Result.Levels[tcMaster].Gamma := 1.4;
        Result.Levels[tcRed].OutWhite := 220;
      end;
    akCurves:
      begin
        CurveAddPoint(Result.Curves.Points[tcMaster], 64, 40);
        CurveAddPoint(Result.Curves.Points[tcMaster], 180, 210);
        CurveAddPoint(Result.Curves.Points[tcBlue], 128, 150);
      end;
    akBrightContrast:
      begin
        Result.Brightness := 15;
        Result.Contrast := 30;
      end;
    akHueSat:
      begin
        Result.Hue := 60;
        Result.Saturation := 40;
        Result.Lightness := -10;
      end;
    akColorBalance:
      begin
        Result.Balance[0][2] := 30;
        Result.Balance[1][0] := 25;
        Result.Balance[2][1] := -20;
        Result.BalancePreserveLum := False;
      end;
    akExposure:
      begin
        Result.Exposure := 0.7;
        Result.ExpOffset := 0.02;
        Result.ExpGamma := 1.2;
      end;
    akThreshold: Result.Threshold := 110;
    akPosterize: Result.PosterizeLevels := 5;
    akGradientMap:
      begin
        Result.GradStart := MakePixel(20, 0, 80);
        Result.GradEnd := MakePixel(255, 220, 120);
        Result.GradReverse := True;
      end;
    akChannelMixer:
      begin
        Result.Mixer[0][1] := 30;
        Result.Mixer[0][0] := 70;
        Result.Mixer[2][3] := 10;
      end;
    akPhotoFilter:
      begin
        Result.PhotoDensity := 60;
        Result.PhotoColor := MakePixel(0, 90, 200);
      end;
    akFilter:
      begin
        Result := AdjustFilterDefaults('Gaussian Blur');
        Result.FilterParams[0] := 2.5;
      end;
    akBlackWhite:
      begin
        Result.More.BW[0] := 70;
        Result.More.BW[4] := -20;
        Result.More.BWTint := True;
      end;
    akSelectiveColor:
      begin
        Result.More.Sel[0][0] := -40;
        Result.More.Sel[4][2] := 30;
        Result.More.Sel[8][3] := 15;
        Result.More.SelAbsolute := True;
      end;
    akVibrance:
      begin
        Result.More.Vibrance := 50;
        Result.More.VibSaturation := -10;
      end;
    akColorLookup:
      Check(MoreLoadLutFile(Result.More, StrBytes(CubeText), 'swap.cube'), 'sample LUT loads');
  end;
end;

function RndColor: TPixel;
begin
  Result := MakePixel(Rnd(256), Rnd(256), Rnd(256), RndIn(200, 255));
end;

function RndSingle(A, B: Double): Single;
begin
  Result := A + (B - A) * Rnd(100001) / 100000;
end;

function RndCurve: TCurvePoints;
var
  I, N: Integer;
begin
  CurveReset(Result);
  N := Rnd(4);
  for I := 1 to N do CurveAddPoint(Result, RndIn(1, 254), Rnd(256));
  Result[0].Y := Rnd(60);
end;

(* random values for every setting of K (the other fields keep their defaults) *)
function RandomParams(K: TAdjustKind): TAdjustParams;
var
  C: TToneChannel;
  I, J, F: Integer;
  Info: TFilterInfo;
begin
  Result := AdjustDefaults(K);
  case K of
    akLevels:
      for C := Low(TToneChannel) to High(TToneChannel) do
        if Rnd(3) > 0 then
        begin
          Result.Levels[C].InBlack := Rnd(120);
          Result.Levels[C].InWhite := RndIn(130, 255);
          Result.Levels[C].Gamma := RndSingle(MinGamma, MaxGamma);
          Result.Levels[C].OutBlack := Rnd(256);
          Result.Levels[C].OutWhite := Rnd(256);
        end;
    akCurves:
      for C := Low(TToneChannel) to High(TToneChannel) do
        if Rnd(3) > 0 then Result.Curves.Points[C] := RndCurve;
    akBrightContrast:
      begin
        Result.Brightness := RndIn(-100, 100);
        Result.Contrast := RndIn(-100, 100);
      end;
    akHueSat:
      begin
        Result.Hue := RndIn(-180, 180);
        Result.Saturation := RndIn(-100, 100);
        Result.Lightness := RndIn(-100, 100);
      end;
    akColorBalance:
      begin
        for I := 0 to 2 do
          for J := 0 to 2 do Result.Balance[I][J] := RndIn(-100, 100);
        Result.BalancePreserveLum := Rnd(2) = 0;
      end;
    akExposure:
      begin
        Result.Exposure := RndSingle(-20, 20);
        Result.ExpOffset := RndSingle(-1, 1);
        Result.ExpGamma := RndSingle(MinGamma, MaxGamma);
      end;
    akThreshold: Result.Threshold := Rnd(256);
    akPosterize: Result.PosterizeLevels := RndIn(2, 64);
    akGradientMap:
      begin
        Result.GradStart := RndColor;
        Result.GradEnd := RndColor;
        Result.GradReverse := Rnd(2) = 0;
      end;
    akChannelMixer:
      begin
        for I := 0 to 2 do
          for J := 0 to 3 do Result.Mixer[I][J] := RndIn(-200, 200);
        Result.Monochrome := Rnd(2) = 0;
      end;
    akPhotoFilter:
      begin
        Result.PhotoColor := RndColor;
        Result.PhotoDensity := Rnd(101);
        Result.PhotoPreserveLum := Rnd(2) = 0;
      end;
    akFilter:
      begin
        F := Rnd(FilterCount);
        Info := FilterInfo(F);
        Result := AdjustFilterDefaults(Info.Name);
        for I := 0 to Min(2, Info.ParamCount - 1) do
          Result.FilterParams[I] := RndSingle(Info.Params[I].MinValue, Info.Params[I].MaxValue);
        Result.FilterColor := RndColor;
      end;
    akBlackWhite:
      begin
        for I := 0 to 5 do Result.More.BW[I] := RndIn(-200, 300);
        Result.More.BWTint := Rnd(2) = 0;
        Result.More.BWTintColor := RndColor;
      end;
    akSelectiveColor:
      begin
        for I := 0 to 8 do
          for J := 0 to 3 do
            if Rnd(2) = 0 then Result.More.Sel[I][J] := RndIn(-100, 100);
        Result.More.SelAbsolute := Rnd(2) = 0;
      end;
    akVibrance:
      begin
        Result.More.Vibrance := RndIn(-100, 100);
        Result.More.VibSaturation := RndIn(-100, 100);
      end;
    akColorLookup:
      begin
        MoreLoadLutFile(Result.More, StrBytes(CubeText), 'r' + IntToStr(Rnd(1000)) + '.cube');
        if Rnd(2) = 0 then
          Result.More.LutProfile := MoreMakeDeviceLink(Result.More, 'link');
      end;
  end;
end;

function AddParams(const P: TAdjustParams): TMacroParams;
begin
  Result := TMacroParams.Create;
  AdjustAddToParams(P, Result);
end;

(* ---------------------------------------------------------------------- *)
(* the app's runner, without the UI: undo push, execute, record             *)
(* ---------------------------------------------------------------------- *)

function RunCmd(D: TImgDocument; U: TUndoStack; const Id: string; P: TMacroParams): Boolean;
var
  Cmd: TMacroCommand;
  R: TMacroParams;
begin
  Result := False;
  Cmd := FindMacroCommand(Id);
  R := ResolveMacroParams(Cmd, P);
  try
    U.Push(Cmd.Caption);
    try
      Cmd.Exec(Cmd, D, R, nil);
    except
      on E: EMacroError do
      begin
        U.Undo;
        Exit;
      end;
    end;
    D.Changed;
    MacroRecorder.Add(Id, R);
    Result := True;
  finally
    R.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* tests                                                                   *)
(* ---------------------------------------------------------------------- *)

procedure TestAddEveryKind;
var
  K: TAdjustKind;
  Bits: Integer;
  D1, D2: TImgDocument;
  P: TAdjustParams;
  MP: TMacroParams;
  A: TAdjustmentObject;
  Ok: Boolean;
begin
  for Bits := 8 to 16 do
  begin
    if (Bits <> 8) and (Bits <> 16) then Continue;
    for K := Low(TAdjustKind) to High(TAdjustKind) do
    begin
      P := SampleParams(K);
      D1 := MakeDoc(Bits);
      D2 := MakeDoc(Bits);
      MP := AddParams(P);
      try
        AddAdjustmentLayer(D1, P);
        D1.Changed;
        Ok := True;
        try
          ExecuteMacroCommand(D2, AdjustAddId, MP);
        except
          on E: Exception do
          begin
            Ok := False;
            WriteLn('  ', AdjustKindNames[K], ': ', E.Message);
          end;
        end;
        Check(Ok, Format('add %s %d-bit runs', [AdjustKindNames[K], Bits]));
        A := AdjustmentAt(D2, D2.ActiveIndex);
        Check((D2.Count = 3) and (D2.ActiveIndex = 2) and (A <> nil) and (A.Kind = K) and
          AdjustParamsEqual(A.Params, P) and (A.Name = D1[2].Name),
          Format('add %s %d-bit: layer and parameters', [AdjustKindNames[K], Bits]));
        Check(SameComposite(D1, D2), Format('add %s %d-bit: pixels = direct', [AdjustKindNames[K], Bits]));
      finally
        MP.Free;
        D1.Free;
        D2.Free;
      end;
    end;
  end;
end;

procedure TestJsonRoundTrip;
var
  K: TAdjustKind;
  I, Bad: Integer;
  P, Q: TAdjustParams;
  S: string;
  N: TJsonNode;
begin
  for K := Low(TAdjustKind) to High(TAdjustKind) do
  begin
    Bad := 0;
    for I := 0 to 40 do
    begin
      if I = 0 then P := AdjustDefaults(K)
      else if I = 1 then P := SampleParams(K)
      else P := RandomParams(K);
      if (K = akFilter) and (I = 0) then P := AdjustFilterDefaults('Gaussian Blur');
      S := AdjustParamsToJson(P);
      try
        Q := AdjustParamsFromJson(S);
        if not AdjustParamsEqual(P, Q) then
        begin
          Inc(Bad);
          if Bad = 1 then WriteLn('  differs: ', S, #10'       -> ', AdjustParamsToJson(Q));
        end
        else if AdjustParamsToJson(Q) <> S then Inc(Bad);
      except
        on E: Exception do
        begin
          Inc(Bad);
          if Bad = 1 then WriteLn('  ', AdjustKindNames[K], ': ', E.Message, ' in ', S);
        end;
      end;
    end;
    Check(Bad = 0, 'JSON round trip ' + AdjustKindNames[K]);
    (* the text is valid JSON with the kind *)
    N := JsonParse(AdjustParamsToJson(SampleParams(K)));
    try
      Check(N.GetStr('kind') = AdjustKindSlug(K), 'JSON kind ' + AdjustKindSlug(K));
    finally
      N.Free;
    end;
  end;
  (* every slug and its caption are kinds *)
  Bad := 0;
  for K := Low(TAdjustKind) to High(TAdjustKind) do
    if not (AdjustKindFromSlug(AdjustKindSlug(K), P.Kind) and (P.Kind = K) and
      AdjustKindFromSlug(AdjustKindNames[K], P.Kind) and (P.Kind = K)) then Inc(Bad);
  Check(Bad = 0, 'kind slugs and captions');
  Check(AdjustKindFromSlug('Colour Balance', P.Kind) and (P.Kind = akColorBalance), 'colour spelling');
  (* documented examples *)
  P := AdjustParamsFromJson('{"kind":"curves","rgb":[[0,0],[128,160],[255,255]]}');
  Check((Length(P.Curves.Points[tcMaster]) = 3) and (P.Curves.Points[tcMaster][1].Y = 160) and
    (Length(P.Curves.Points[tcRed]) = 2), 'curves example');
  P := AdjustParamsFromJson('{"kind":"curves","red":[[255,255],[0,10],[128,100]]}');
  Check((P.Curves.Points[tcRed][0].X = 0) and (P.Curves.Points[tcRed][2].X = 255), 'curve points sorted');
  P := AdjustParamsFromJson('{"kind":"filter","filter":"gaussian blur","params":{"radius":4}}');
  Check((P.FilterName = 'Gaussian Blur') and (P.FilterParams[0] = 4), 'filter example');
  P := AdjustParamsFromJson('{"kind":"levels","rgb":{"in_black":10,"gamma":1.5}}');
  Check((P.Levels[tcMaster].InBlack = 10) and (P.Levels[tcMaster].InWhite = 255) and
    (Abs(P.Levels[tcMaster].Gamma - 1.5) < 1E-6), 'levels partial channel');
end;

procedure TestTypedAndSet;
var
  D: TImgDocument;
  MP: TMacroParams;
  A: TAdjustmentObject;
  P: TAdjustParams;
  Cube, S: string;
  L: TStringList;
  I, J: Integer;
begin
  D := MakeDoc(8);
  MP := TMacroParams.Create;
  try
    (* typed parameters *)
    MP.SetStr('kind', 'hue-saturation');
    MP.SetInt('hue', 30);
    MP.SetInt('saturation', -20);
    MP.SetStr('name', 'Warm');
    MP.SetInt('opacity', 128);
    MP.SetStr('blend', 'multiply');
    ExecuteMacroCommand(D, AdjustAddId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check((A <> nil) and (A.Params.Hue = 30) and (A.Params.Saturation = -20) and
      (A.Params.Lightness = 0) and (A.Name = 'Warm') and (A.Opacity = 128) and
      (A.BlendMode = bmMultiply), 'typed parameters, name, opacity, blend');
    (* typed wins over settings *)
    MP.Clear;
    MP.SetStr('settings', '{"kind":"exposure","exposure":1,"gamma":2}');
    MP.SetFloat('exposure', -0.5);
    ExecuteMacroCommand(D, AdjustAddId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check((A <> nil) and (A.Kind = akExposure) and (A.Params.Exposure = -0.5) and
      (A.Params.ExpGamma = 2), 'kind from settings, typed parameter wins');
    (* adjust.set patches: one key changes, the others stay *)
    MP.Clear;
    MP.SetStr('settings', '{"offset":0.25}');
    ExecuteMacroCommand(D, AdjustSetId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check((A.Params.ExpOffset = 0.25) and (A.Params.Exposure = -0.5) and (A.Params.ExpGamma = 2),
      'adjust.set patch keeps the rest');
    (* adjust.set by index, other properties *)
    MP.Clear;
    MP.SetInt('index', 2);
    MP.SetInt('hue', -90);
    MP.SetBool('visible', False);
    MP.SetInt('opacity', 200);
    ExecuteMacroCommand(D, AdjustSetId, MP);
    A := AdjustmentAt(D, 2);
    Check((A.Params.Hue = -90) and (A.Params.Saturation = -20) and not A.Visible and
      (A.Opacity = 200) and (D.ActiveIndex = 3), 'adjust.set by index');
    (* kind change: defaults of the new kind, the automatic name follows *)
    MP.Clear;
    MP.SetStr('kind', 'posterize');
    MP.SetInt('levels', 6);
    ExecuteMacroCommand(D, AdjustSetId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check((A.Kind = akPosterize) and (A.Params.PosterizeLevels = 6) and (A.Name = 'Posterize'),
      'adjust.set kind change and automatic name');
    (* position top / above-index, clip, mask *)
    D.ActiveIndex := 0;
    MP.Clear;
    MP.SetStr('kind', 'invert');
    MP.SetStr('position', 'top');
    ExecuteMacroCommand(D, AdjustAddId, MP);
    Check((D.ActiveIndex = D.Count - 1) and (AdjustmentAt(D, D.Count - 1).Kind = akInvert), 'position top');
    MP.Clear;
    MP.SetStr('kind', 'threshold');
    MP.SetStr('position', 'above-index');
    MP.SetInt('index', 0);
    MP.SetBool('clip', True);
    ExecuteMacroCommand(D, AdjustAddId, MP);
    Check((D.ActiveIndex = 1) and (AdjustmentAt(D, 1).Kind = akThreshold) and D[1].Clipped,
      'position above-index, clip');
    MP.Clear;
    MP.SetBool('clip', False);
    ExecuteMacroCommand(D, AdjustSetId, MP);
    Check(not D[1].Clipped, 'adjust.set clip off');
    D.Mask.Clear;
    for I := 0 to 9 do
      for J := 0 to 9 do D.Mask[I, J] := 255;
    MP.Clear;
    MP.SetStr('kind', 'invert');
    ExecuteMacroCommand(D, AdjustAddId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check((A.MaskAt(2, 2) = 255) and (A.MaskAt(20, 20) = 0), 'mask = selection');
    MP.SetStr('mask', 'full');
    ExecuteMacroCommand(D, AdjustAddId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check((A.MaskAt(2, 2) = 255) and (A.MaskAt(20, 20) = 255), 'mask=full');
    D.Mask.Clear;
    (* colour lookup from a file *)
    Cube := Root + 'swap.cube';
    L := TStringList.Create;
    try
      L.Text := CubeText;
      L.SaveToFile(Cube);
    finally
      L.Free;
    end;
    MP.Clear;
    MP.SetStr('kind', 'color-lookup');
    MP.SetStr('settings', '{"file":' + JsonQuote(Cube) + '}');
    ExecuteMacroCommand(D, AdjustAddId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    P := AdjustDefaults(akColorLookup);
    MoreLoadLutFile(P.More, A.Params.More.LutFile, Cube);
    Check((A.Kind = akColorLookup) and (A.Params.More.LutFormat = 'CUBE') and
      (A.Params.More.LutName = 'swap.cube') and A.Params.More.LutOk and
      AdjustParamsEqual(A.Params, P), 'colour lookup from a file');
    (* the query *)
    MP.Clear;
    S := RunMacroQuery(D, AdjustGetId, MP);
    Check((Pos('"kind":"color-lookup"', S) > 0) and (Pos('"data_bytes":', S) > 0) and
      (Pos('"ok":true', S) > 0), 'adjust.get active (data left out)');
    MP.SetBool('data', True);
    S := RunMacroQuery(D, AdjustGetId, MP);
    Check(Pos('"data":"', S) > 0, 'adjust.get data=true');
    MP.Clear;
    MP.SetStr('kind', 'black-white');
    S := RunMacroQuery(D, AdjustGetId, MP);
    Check(Pos('"reds":40', S) > 0, 'adjust.get kind defaults');
    D.ActiveIndex := 0;
    MP.Clear;
    try
      RunMacroQuery(D, AdjustGetId, MP);
      S := '';
    except
      on E: EMacroError do S := E.Message;
    end;
    Check(Pos('adjustment layers are at index', S) > 0, 'adjust.get on a pixel layer explains');
  finally
    MP.Free;
    D.Free;
  end;
end;

procedure TestBadParams;
var
  D: TImgDocument;
  Sig: string;
  I, Bad: Integer;
  MP: TMacroParams;
  Raised: Boolean;
const
  (* id, then the parameters as macro text *)
  Cases: array[0..33] of string = (
    'adjust.add|kind=nothing',
    'adjust.add|',
    'adjust.add|kind=curves settings="{not json"',
    'adjust.add|kind=curves settings="[1,2]"',
    'adjust.add|kind=curves settings="{\"kind\":\"levels\"}"',
    'adjust.add|kind=curves brightness=10',
    'adjust.add|kind=curves settings="{\"rgb\":[[0,0]]}"',
    'adjust.add|kind=curves settings="{\"rgb\":[[0,0],[300,10]]}"',
    'adjust.add|kind=curves settings="{\"bogus\":1}"',
    'adjust.add|kind=levels settings="{\"rgb\":{\"in_black\":200,\"in_white\":100}}"',
    'adjust.add|kind=levels settings="{\"rgb\":{\"gamma\":20}}"',
    'adjust.add|kind=levels settings="{\"rgb\":[1,2,3]}"',
    'adjust.add|kind=brightness-contrast settings="{\"brightness\":101}"',
    'adjust.add|kind=brightness-contrast settings="{\"brightness\":1.5}"',
    'adjust.add|kind=brightness-contrast settings="{\"brightness\":\"10\"}"',
    'adjust.add|kind=hue-saturation hue=200',
    'adjust.add|kind=color-balance settings="{\"shadows\":[1,2]}"',
    'adjust.add|kind=gradient-map settings="{\"start\":\"#12\"}"',
    'adjust.add|kind=channel-mixer settings="{\"red\":[1,2,3,500]}"',
    'adjust.add|kind=photo-filter settings="{\"preserve_luminosity\":1}"',
    'adjust.add|kind=filter filter="No Such Effect"',
    'adjust.add|kind=filter settings="{\"params\":{\"bogus\":1}}"',
    'adjust.add|kind=black-white settings="{\"reds\":400}"',
    'adjust.add|kind=selective-color settings="{\"whites\":[0,0,0]}"',
    'adjust.add|kind=color-lookup settings="{\"file\":\"/no/such/file.cube\"}"',
    'adjust.add|kind=color-lookup settings="{\"data\":\"bm90IGEgbHV0\"}"',
    'adjust.add|kind=invert position=above-index',
    'adjust.add|kind=invert position=above-index index=50',
    'adjust.add|kind=invert blend=pass-through',
    'adjust.add|kind=invert blend=sparkly',
    'adjust.set|hue=10',
    'adjust.set|index=0 hue=10',
    'adjust.set|index=99',
    'adjust.add|kind=vibrance settings="{\"vibrance\":-101}"');
begin
  D := MakeDoc(8);
  MP := TMacroParams.Create;
  try
    Sig := DocSig(D);
    Bad := 0;
    for I := 0 to High(Cases) do
    begin
      MP.Clear;
      Raised := False;
      try
        MP.Decode(Copy(Cases[I], Pos('|', Cases[I]) + 1, MaxInt));
        ExecuteMacroCommand(D, Copy(Cases[I], 1, Pos('|', Cases[I]) - 1), MP);
      except
        on E: EMacroError do Raised := True;
      end;
      if not Raised then
      begin
        Inc(Bad);
        WriteLn('  accepted: ', Cases[I]);
      end;
      if DocSig(D) <> Sig then
      begin
        Inc(Bad);
        WriteLn('  changed the document: ', Cases[I]);
        D.Free;
        D := MakeDoc(8);
        Sig := DocSig(D);
      end;
    end;
    Check(Bad = 0, Format('%d bad parameter sets refused, nothing changed', [Length(Cases)]));
    (* adjust.set on an adjustment layer: bad settings change nothing *)
    MP.Clear;
    MP.SetStr('kind', 'curves');
    ExecuteMacroCommand(D, AdjustAddId, MP);
    Sig := DocSig(D);
    Raised := False;
    MP.Clear;
    MP.SetStr('settings', '{"rgb":[[0,0],[255,255]],"red":"x"}');
    MP.SetInt('opacity', 10);
    try
      ExecuteMacroCommand(D, AdjustSetId, MP);
    except
      on E: EMacroError do Raised := True;
    end;
    Check(Raised and (DocSig(D) = Sig), 'adjust.set with a bad key changes nothing');
    (* the macro layer refuses out-of-range typed values itself *)
    MP.Clear;
    MP.SetInt('opacity', 300);
    Raised := False;
    try
      ExecuteMacroCommand(D, AdjustSetId, MP);
    except
      on E: EMacroError do Raised := True;
    end;
    Check(Raised and (DocSig(D) = Sig), 'opacity out of range refused');
  finally
    MP.Free;
    D.Free;
  end;
end;

procedure TestUndoRedo;
var
  D: TImgDocument;
  U: TUndoStack;
  S0, S1, S2: string;
  MP: TMacroParams;
begin
  D := MakeDoc(16);
  U := TUndoStack.Create(D);
  MP := TMacroParams.Create;
  try
    S0 := DocSig(D);
    AdjustAddToParams(SampleParams(akCurves), MP);
    Check(RunCmd(D, U, AdjustAddId, MP), 'runner: add');
    S1 := DocSig(D);
    MP.Clear;
    MP.SetStr('settings', '{"rgb":[[0,30],[255,200]]}');
    MP.SetInt('opacity', 90);
    Check(RunCmd(D, U, AdjustSetId, MP), 'runner: set');
    S2 := DocSig(D);
    Check((S0 <> S1) and (S1 <> S2), 'add and set change the image');
    MP.Clear;
    MP.SetStr('settings', '{"rgb":"bad"}');
    Check(not RunCmd(D, U, AdjustSetId, MP) and (DocSig(D) = S2) and (U.CurrentIndex = 2),
      'runner: a failing command is undone at once');
    U.Undo;
    Check(DocSig(D) = S1, 'undo set');
    U.Undo;
    Check(DocSig(D) = S0, 'undo add');
    U.Redo;
    Check(DocSig(D) = S1, 'redo add');
    U.Redo;
    Check(DocSig(D) = S2, 'redo set');
    Check(AdjustmentAt(D, D.ActiveIndex).Opacity = 90, 'redo keeps opacity');
  finally
    MP.Free;
    U.Free;
    D.Free;
  end;
end;

procedure TestRecordReplayBatch;
var
  D, D2, Want: TImgDocument;
  U: TUndoStack;
  MP: TMacroParams;
  M, M2: TMacro;
  FN, Dir: string;
  P: TAdjustParams;
  I: Integer;
  J: TBatchJob;
  Run: TBatchRunner;
  S: TBatchStep;
  R, Got, WantR: TRaster;
begin
  D := MakeDoc(8);
  U := TUndoStack.Create(D);
  MP := TMacroParams.Create;
  M := nil;
  try
    MacroRecorder.Start('Curves and B&W');
    AdjustAddToParams(SampleParams(akCurves), MP);
    RunCmd(D, U, AdjustAddId, MP);
    MP.Clear;
    AdjustAddToParams(SampleParams(akBlackWhite), MP);
    MP.SetInt('opacity', 180);
    RunCmd(D, U, AdjustAddId, MP);
    MP.Clear;
    P := SampleParams(akBlackWhite);
    P.More.BW[2] := 120;
    P.More.BWTintColor := MakePixel(200, 180, 100);
    AdjustSetToParams(P, MP);
    RunCmd(D, U, AdjustSetId, MP);
    M := MacroRecorder.Stop;
    Check((M <> nil) and (M.Count = 3) and (M[0].CommandId = AdjustAddId) and
      (M[2].CommandId = AdjustSetId), 'recorded three steps');
    FN := Root + 'adj' + MacroFileExt;
    M.SaveToFile(FN);
    M2 := TMacro.Create;
    try
      M2.LoadFromFile(FN);
      (* replay on a document made the same way *)
      D2 := MakeDoc(8);
      try
        PlayMacro(M2, D2);
        Check(SameComposite(D, D2) and (DocSig(D) = DocSig(D2)), 'replay from file = recorded document');
      finally
        D2.Free;
      end;
      (* and at 16 bits *)
      D2 := MakeDoc(16);
      Want := MakeDoc(16);
      try
        PlayMacro(M2, D2);
        AddAdjustmentLayer(Want, SampleParams(akCurves));
        AddAdjustmentLayer(Want, SampleParams(akBlackWhite)).Opacity := 180;
        AdjustmentAt(Want, 3).Params := P;
        Want.Changed;
        Check(SameComposite(D2, Want), 'replay on a 16-bit document = direct');
      finally
        D2.Free;
        Want.Free;
      end;
    finally
      M2.Free;
    end;

    (* batch: the macro over two files *)
    Dir := Root + 'batch' + PathDelim;
    ForceDirectories(Dir + 'in');
    for I := 0 to 1 do
    begin
      R := TRaster.Create(30 + I * 7, 20 + I * 5);
      try
        R.Clear(MakePixel(40 + I * 100, 120, 200 - I * 50));
        R[3, 3] := MakePixel(250, 10, 10);
        SaveRasterToFile(R, Dir + 'in' + PathDelim + 'f' + IntToStr(I) + '.bmp');
      finally
        R.Free;
      end;
    end;
    J := TBatchJob.Create;
    try
      J.UseFolder := True;
      J.Folder := Dir + 'in';
      J.OutputDir := Dir + 'out';
      S := J.AddStep(bsMacro);
      S.MacroFile := FN;
      S := J.AddStep(bsConvert);
      S.Ext := '.bmp';
      Run := TBatchRunner.Create(J);
      try
        Run.Run;
        Check(Run.OKCount = 2, Format('batch: %d ok, %d failed', [Run.OKCount, Run.FailCount]));
        for I := 0 to Run.ResultCount - 1 do
          if Run.Results[I].Status <> bfOK then WriteLn('  ', Run.Results[I].Message);
      finally
        Run.Free;
      end;
    finally
      J.Free;
    end;
    for I := 0 to 1 do
    begin
      R := LoadRasterFromFile(Dir + 'in' + PathDelim + 'f' + IntToStr(I) + '.bmp');
      Want := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
      WantR := TRaster.Create(0, 0);
      Got := nil;
      try
        Want[0].Raster.Assign(R);
        AddAdjustmentLayer(Want, SampleParams(akCurves));
        AddAdjustmentLayer(Want, SampleParams(akBlackWhite)).Opacity := 180;
        AdjustmentAt(Want, 2).Params := P;
        Want.Changed;
        Want.Composite(WantR);
        Got := LoadRasterFromFile(Dir + 'out' + PathDelim + 'f' + IntToStr(I) + '.bmp');
        Check(SameRaster(Got, WantR), 'batch output = direct, file ' + IntToStr(I));
      finally
        R.Free;
        Want.Free;
        WantR.Free;
        Got.Free;
      end;
    end;
  finally
    M.Free;
    MP.Free;
    U.Free;
    D.Free;
  end;
end;

type
  TTestHost = class(TAgentHost)
  public
    FDoc: TImgDocument;
    Ran: TStringList;
    function Doc: TImgDocument; override;
    procedure RunCommand(const Id: string; P: TMacroParams; const UndoName: string); override;
    function Confirm(const Title, Question: string): Boolean; override;
  end;

function TTestHost.Doc: TImgDocument;
begin
  Result := FDoc;
end;

procedure TTestHost.RunCommand(const Id: string; P: TMacroParams; const UndoName: string);
begin
  Ran.Add(Id);
  ExecuteMacroCommand(FDoc, Id, P);
end;

function TTestHost.Confirm(const Title, Question: string): Boolean;
begin
  Result := True;
end;

procedure TestAgentTools;
var
  L: TAgentToolList;
  T: TAgentTool;
  Props, K: TJsonNode;
  H: TTestHost;
  St: TAgentToolStatus;
  Sum, Res: string;
  N: TJsonNode;
  A: TAdjustmentObject;
begin
  L := TAgentToolList.Create;
  H := TTestHost.Create;
  H.Ran := TStringList.Create;
  H.FDoc := MakeDoc(8);
  try
    L.Build;
    Check(L.Count = MacroCommandCount + MacroQueryCount + 4, 'agent: one tool per command and query');
    T := L.FindCommand(AdjustAddId);
    Check((T <> nil) and (T.Name = 'adjust_add'), 'agent: adjust_add tool');
    if T <> nil then
    begin
      Props := T.Schema.Find('properties');
      K := Props.Find('kind');
      Check((K <> nil) and (K.Find('enum') <> nil) and
        (K.Find('enum').Count = Ord(High(TAdjustKind)) + 1), 'agent: kind enum lists every kind');
      Check((Props.Find('settings') <> nil) and (Props.Find('opacity') <> nil) and
        (Props.Find('blend') <> nil) and (Props.Find('clip') <> nil) and
        (Props.Find('position') <> nil) and (Props.Find('hue') <> nil), 'agent: add parameters');
      Check((Pos('curves', T.Description) > 0) and (Pos('[[x,y]', T.Description) > 0),
        'agent: description explains the settings JSON');
    end;
    T := L.FindCommand(AdjustSetId);
    Check((T <> nil) and (T.Schema.Find('properties').Find('index') <> nil), 'agent: adjust_set tool');
    T := L.Find('adjust_get');
    Check((T <> nil) and (T.Kind = atQuery) and (Pos('read-only', T.Description) > 0), 'agent: adjust_get query tool');
    Check(Pos('adjust_add', AgentDefaultSystemPrompt) > 0, 'agent: system prompt mentions adjustment layers');

    (* run them: settings as a JSON object *)
    Res := AgentExecuteTool(H, L, 'adjust_add',
      '{"kind":"curves","settings":{"rgb":[[0,0],[128,170],[255,255]]},"opacity":200}', St, Sum);
    A := AdjustmentAt(H.FDoc, H.FDoc.ActiveIndex);
    Check((St = tsOk) and (A <> nil) and (A.Kind = akCurves) and (A.Params.Curves.Points[tcMaster][1].Y = 170) and
      (A.Opacity = 200) and (H.Ran.Count = 1), 'agent: adjust_add runs through the host: ' + Res);
    Res := AgentExecuteTool(H, L, 'adjust_get', '{}', St, Sum);
    N := JsonTryParse(Res);
    try
      Check((St = tsOk) and (N <> nil) and N.GetBool('ok') and (N.FindPath('settings.kind') <> nil) and
        (N.FindPath('settings.kind').Str = 'curves') and (N.FindPath('settings.rgb').Count = 3) and
        (H.Ran.Count = 1), 'agent: adjust_get returns the settings, runs nothing: ' + Res);
    finally
      N.Free;
    end;
    Res := AgentExecuteTool(H, L, 'adjust_set', '{"settings":"{\"rgb\":[[0,20],[255,240]]}"}', St, Sum);
    A := AdjustmentAt(H.FDoc, H.FDoc.ActiveIndex);
    Check((St = tsOk) and (Length(A.Params.Curves.Points[tcMaster]) = 2) and
      (A.Params.Curves.Points[tcMaster][0].Y = 20), 'agent: adjust_set (settings as text)');
    Res := AgentExecuteTool(H, L, 'adjust_set', '{"settings":{"rgb":"no"}}', St, Sum);
    Check((St = tsError) and (Pos('"ok":false', Res) > 0) and
      (A.Params.Curves.Points[tcMaster][0].Y = 20), 'agent: bad settings come back as a tool error');
    Res := AgentExecuteTool(H, L, 'adjust_get', '{"kind":"vibrance"}', St, Sum);
    Check((St = tsOk) and (Pos('"vibrance":0', Res) > 0), 'agent: adjust_get kind defaults');
  finally
    H.FDoc.Free;
    H.Ran.Free;
    H.Free;
    L.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  Root := GetEnvironmentVariable('FMX_TEST_OUT');
  if Root = '' then Root := GetTempDir;
  Root := IncludeTrailingPathDelimiter(Root) + 'adjustcmd' + PathDelim;
  ForceDirectories(Root);
  try
    TestJsonRoundTrip;
    TestAddEveryKind;
    TestTypedAndSet;
    TestBadParams;
    TestUndoRedo;
    TestRecordReplayBatch;
    TestAgentTools;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestAdjustCmd: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
