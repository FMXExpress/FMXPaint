program TestTone;

(*
  FMXPaint - engine tests for ImgTone (histograms, curves, levels, auto tone,
  image modes). Prints PASS/FAIL lines and exits with code 1 on failure.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgTone;

var
  Passed, Failed: Integer;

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

function Pt(X, Y: Integer): TCurvePoint;
begin
  Result.X := X;
  Result.Y := Y;
end;

(* horizontal grey ramp 256 x H *)
function GreyRamp(H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(256, H);
  for Y := 0 to H - 1 do
    for X := 0 to 255 do
      Result[X, Y] := MakePixel(X, X, X);
end;

procedure TestHistogram;
var
  R: TRaster;
  H: TToneHistograms;
  M: TMask;
  I: Integer;
  Ok: Boolean;
  Cnt: Int64;
  Mean, Med, Sd: Double;
  Bins: THistogram;
  Doc: TImgDocument;
  Lo, Hi: Integer;
begin
  R := GreyRamp(4);
  try
    HistogramClear(H);
    HistogramAdd(H, R, nil, 0, 0);
    Check(H.Count = 1024, 'histogram counts all pixels');
    Ok := True;
    for I := 0 to 255 do
      if (H.Lum[I] <> 4) or (H.R[I] <> 4) or (H.G[I] <> 4) or (H.B[I] <> 4) then Ok := False;
    Check(Ok, 'ramp gives 4 per bin in every channel');
    Check(H.A[255] = 1024, 'alpha histogram all opaque');
    HistogramStats(H.Lum, Cnt, Mean, Med, Sd);
    Check(Cnt = 1024, 'stats count');
    Check(Abs(Mean - 127.5) < 0.01, Format('ramp mean 127.5 (%.3f)', [Mean]));
    Check((Med = 127) or (Med = 128), Format('ramp median ~127.5 (%.0f)', [Med]));
    Check(Abs(Sd - 73.9) < 0.2, Format('ramp std dev ~73.9 (%.2f)', [Sd]));

    (* mask: only the left 64 columns, raster placed at offset 10 *)
    M := TMask.Create(300, 10);
    try
      for I := 0 to 63 do
      begin
        M[I + 10, 0] := 255; M[I + 10, 1] := 255; M[I + 10, 2] := 255; M[I + 10, 3] := 255;
      end;
      HistogramClear(H);
      HistogramAdd(H, R, M, 10, 0);
      Check(H.Count = 256, 'mask-aware histogram count');
      Check((H.Lum[0] = 4) and (H.Lum[63] = 4) and (H.Lum[64] = 0), 'mask-aware histogram bins');
    finally
      M.Free;
    end;

    (* transparent pixels are left out of the colour channels *)
    R[0, 0] := clTransparentPx;
    HistogramClear(H);
    HistogramAdd(H, R, nil, 0, 0);
    Check((H.Count = 1023) and (H.AlphaCount = 1024) and (H.A[0] = 1), 'transparent pixels excluded from RGB');
  finally
    R.Free;
  end;

  FillChar(Bins, SizeOf(Bins), 0);
  Bins[10] := 1; Bins[20] := 98; Bins[250] := 1;
  FindClipPoints(Bins, 0, Lo, Hi);
  Check((Lo = 10) and (Hi = 250), 'clip points without clipping');
  FindClipPoints(Bins, 1.5, Lo, Hi);
  Check((Lo = 20) and (Hi = 20), Format('clip points with 1.5%% clip (%d,%d)', [Lo, Hi]));

  Doc := TImgDocument.Create(20, 10, MakePixel(100, 100, 100));
  try
    Doc.AddObject('top');
    Doc[1].Raster.Clear(MakePixel(200, 0, 0));
    ObjectHistogram(Doc, 0, True, H);
    Check(H.Lum[100] = 200, 'object histogram of background');
    CompositeHistogram(Doc, True, H);
    Check(H.R[200] = 200, 'composite histogram sees top object');
    Doc.Mask.Values[0, 0] := 255;
    CompositeHistogram(Doc, True, H);
    Check(H.Count = 1, 'composite histogram restricted to selection');
  finally
    Doc.Free;
  end;
end;

procedure TestCurves;
var
  P: TCurvePoints;
  L: TToneLut;
  I: Integer;
  Ok: Boolean;
  S, S2: TCurveSet;
  Lst: TStringList;
  Ls: TToneLuts;
  R: TRaster;
  M: TMask;
  FN: string;
begin
  CurveReset(P);
  BuildCurveLut(P, L);
  Check(LutIsIdentity(L), 'default curve is identity');
  Check(CurveIsIdentity(P), 'CurveIsIdentity');

  CurveAddPoint(P, 64, 128);
  CurveAddPoint(P, 192, 220);
  Check((Length(P) = 4) and (P[1].X = 64) and (P[2].X = 192), 'points inserted in X order');
  BuildCurveLut(P, L);
  Check((L[0] = 0) and (L[64] = 128) and (L[192] = 220) and (L[255] = 255), 'curve passes through its points');
  Ok := True;
  for I := 1 to 255 do
    if L[I] < L[I - 1] then Ok := False;
  Check(Ok, 'monotone data gives a monotone curve (no overshoot)');
  Check(Abs(EvalCurve(P, 64) - 128) < 0.01, 'EvalCurve at a point');

  CurveAddPoint(P, 64, 100);
  Check((Length(P) = 4) and (P[1].Y = 100), 'same X replaces the point');
  CurveDeletePoint(P, 1);
  Check(Length(P) = 3, 'delete point');

  (* inverted curve *)
  SetLength(P, 2);
  P[0] := Pt(0, 255);
  P[1] := Pt(255, 0);
  BuildCurveLut(P, L);
  Check((L[0] = 255) and (L[255] = 0) and (Abs(L[128] - 127) <= 1), 'inverted curve');

  (* flat outside the end points *)
  SetLength(P, 2);
  P[0] := Pt(50, 20);
  P[1] := Pt(200, 230);
  BuildCurveLut(P, L);
  Check((L[0] = 20) and (L[49] = 20) and (L[255] = 230), 'flat outside end points');

  (* a peak in the middle: no overshoot above the peak *)
  SetLength(P, 3);
  P[0] := Pt(0, 0);
  P[1] := Pt(128, 200);
  P[2] := Pt(255, 0);
  BuildCurveLut(P, L);
  Ok := True;
  for I := 0 to 255 do
    if L[I] > 200 then Ok := False;
  Check(Ok and (L[128] = 200), 'peak curve does not overshoot');

  (* curve set: master + channel compose *)
  CurveSetReset(S);
  Check(CurveSetIsIdentity(S), 'reset curve set is identity');
  SetLength(S.Points[tcMaster], 2);
  S.Points[tcMaster][0] := Pt(0, 255);
  S.Points[tcMaster][1] := Pt(255, 0);
  CurveAddPoint(S.Points[tcRed], 100, 150);
  CurveSetToLuts(S, Ls);
  BuildCurveLut(S.Points[tcRed], L);
  Check((Ls.R[100] = 255 - 150) and (Ls.G[100] = 155) and (Ls.A[100] = 100), 'channel curve then master');

  (* text round trip *)
  Lst := TStringList.Create;
  try
    CurveSetSaveToStrings(S, Lst);
    Check(CurveSetLoadFromStrings(S2, Lst), 'load curves text');
    Check((Length(S2.Points[tcRed]) = 3) and (S2.Points[tcRed][1].X = 100) and
      (S2.Points[tcRed][1].Y = 150) and (S2.Points[tcMaster][0].Y = 255), 'curves text round trip');
    Lst.Clear;
    Lst.Add('garbage: 1;2');
    Lst.Add('Red: 1,x');
    Check(not CurveSetLoadFromStrings(S2, Lst), 'bad curves text rejected');
  finally
    Lst.Free;
  end;
  FN := GetTempDir + 'fmxpaint_test.crv';
  CurveSetSaveToFile(S, FN);
  Check(CurveSetLoadFromFile(S2, FN) and (S2.Points[tcRed][1].Y = 150), 'curves file round trip');
  DeleteFile(FN);

  (* mask-aware apply *)
  R := GreyRamp(2);
  M := TMask.Create(256, 2);
  try
    for I := 0 to 255 do
    begin
      M[I, 0] := 255;
      M[I, 1] := 128;
    end;
    M[0, 0] := 0;
    IdentityLuts(Ls);
    for I := 0 to 255 do Ls.R[I] := 255 - I;
    ApplyToneLuts(R, M, 0, 0, Ls);
    Check((R[10, 0].R = 245) and (R[10, 0].G = 10), 'apply full mask');
    Check(R[0, 0].R = 0, 'apply mask zero keeps pixel');
    Check(Abs(R[10, 1].R - 128) <= 1, Format('apply half mask blends (%d)', [R[10, 1].R]));
  finally
    R.Free;
    M.Free;
  end;
end;

procedure TestLevels;
var
  P: TLevelsParams;
  L: TToneLut;
  S: TLevelsSet;
  Ls: TToneLuts;
  G: Single;
begin
  LevelsReset(P);
  BuildLevelsLut(P, L);
  Check(LutIsIdentity(L), 'default levels identity');
  P.InBlack := 50;
  P.InWhite := 200;
  BuildLevelsLut(P, L);
  Check((L[50] = 0) and (L[200] = 255) and (L[0] = 0) and (L[255] = 255) and (Abs(L[125] - 128) <= 1),
    'input levels stretch');
  LevelsReset(P);
  P.Gamma := 2;
  BuildLevelsLut(P, L);
  Check((L[64] > 64) and (L[0] = 0) and (L[255] = 255), 'gamma > 1 brightens');
  Check(Abs(LevelsGammaPos(P) - 63.75) < 0.1, 'gamma handle position');
  G := LevelsGammaFromPos(P, 63.75);
  Check(Abs(G - 2) < 0.01, 'gamma from handle position');
  LevelsReset(P);
  P.OutBlack := 20;
  P.OutWhite := 220;
  BuildLevelsLut(P, L);
  Check((L[0] = 20) and (L[255] = 220), 'output levels');
  LevelsReset(P);
  P.OutBlack := 255;
  P.OutWhite := 0;
  BuildLevelsLut(P, L);
  Check((L[0] = 255) and (L[255] = 0), 'output levels invert');

  LevelsSetReset(S);
  S[tcMaster].InWhite := 128;
  S[tcBlue].OutWhite := 100;
  LevelsSetToLuts(S, Ls);
  Check((Ls.R[128] = 255) and (Ls.B[255] = 199) and (Ls.A[50] = 50), 'levels set composes');
end;

procedure TestAuto;
var
  R: TRaster;
  X, Y: Integer;
  H: TToneHistograms;
  S: TLevelsSet;
  Ls: TToneLuts;
  Doc: TImgDocument;
  Cnt: Int64;
  MR, MG, MB, Med, Sd: Double;
begin
  (* low-contrast image 60..180, red-tinted *)
  R := TRaster.Create(121, 4);
  try
    for Y := 0 to 3 do
      for X := 0 to 120 do
        R[X, Y] := MakePixel(Min(255, 60 + X + 30), 60 + X, 60 + X div 2);
    HistogramClear(H);
    HistogramAdd(H, R, nil, 0, 0);

    AutoToneLevels(H, atLevels, 0, S);
    Check((S[tcRed].InBlack = 90) and (S[tcRed].InWhite = 210) and (S[tcGreen].InBlack = 60) and
      (S[tcGreen].InWhite = 180) and (S[tcBlue].InWhite = 120), 'auto levels per channel');

    AutoToneLevels(H, atContrast, 0, S);
    Check((S[tcMaster].InBlack = 60) and (S[tcMaster].InWhite = 210) and
      (S[tcRed].InBlack = 0), 'auto contrast on master');

    AutoToneLevels(H, atColor, 0, S);
    LevelsSetToLuts(S, Ls);
    ApplyToneLuts(R, nil, 0, 0, Ls);
    HistogramClear(H);
    HistogramAdd(H, R, nil, 0, 0);
    HistogramStats(H.R, Cnt, MR, Med, Sd);
    HistogramStats(H.G, Cnt, MG, Med, Sd);
    HistogramStats(H.B, Cnt, MB, Med, Sd);
    Check((Abs(MR - MG) < 8) and (Abs(MB - MG) < 8), Format('auto color evens channel means (%.0f %.0f %.0f)', [MR, MG, MB]));
    Check((H.G[0] > 0) and (H.G[255] > 0), 'auto color stretches range');
  finally
    R.Free;
  end;

  Doc := TImgDocument.Create(10, 10, MakePixel(100, 100, 100));
  try
    Check(not AutoToneObject(Doc, atLevels, 0.5), 'auto on flat image changes nothing');
    Doc[0].Raster[0, 0] := MakePixel(120, 120, 120);
    Check(AutoToneObject(Doc, atContrast, 0), 'auto contrast changes image');
    Check((Doc[0].Raster[0, 0].R = 255) and (Doc[0].Raster[5, 5].R = 0), 'auto contrast result');
  finally
    Doc.Free;
  end;
end;

procedure TestModes;
var
  Doc: TImgDocument;
  P: TPixel;
  R: TRaster;
  X, Y, White: Integer;
  Ok: Boolean;
  N: Integer;
  M: TBWMethod;
begin
  Doc := TImgDocument.Create(16, 16, MakePixel(200, 100, 50));
  try
    Doc.AddObject('top');
    Doc[1].Raster[3, 3] := MakePixel(0, 255, 0, 128);
    DocToGrayscale(Doc);
    P := Doc[0].Raster[0, 0];
    Check((P.R = P.G) and (P.G = P.B) and (P.R = Luminance(MakePixel(200, 100, 50))), 'grayscale background');
    P := Doc[1].Raster[3, 3];
    Check((P.R = P.G) and (P.R = 149) and (P.A = 128), 'grayscale all objects, alpha kept');
  finally
    Doc.Free;
  end;

  (* B&W: only 0/255, dithered average close to the grey level *)
  for M := Low(TBWMethod) to High(TBWMethod) do
  begin
    R := TRaster.Create(64, 64, MakePixel(64, 64, 64));
    try
      RasterToBlackWhite(R, 128, M);
      Ok := True;
      White := 0;
      for Y := 0 to 63 do
        for X := 0 to 63 do
        begin
          P := R[X, Y];
          if not (((P.R = 0) or (P.R = 255)) and (P.R = P.G) and (P.G = P.B)) then Ok := False;
          if P.R = 255 then Inc(White);
        end;
      Check(Ok, Format('black & white method %d gives pure B/W', [Ord(M)]));
      if M = bwThreshold then
        Check(White = 0, 'threshold: 64 grey -> black')
      else
        Check(Abs(White / 4096 - 64 / 255) < 0.04, Format('dither method %d keeps tone (%.3f)', [Ord(M), White / 4096]));
    finally
      R.Free;
    end;
  end;

  (* indexed: shared palette across objects *)
  Doc := TImgDocument.Create(64, 64, clWhitePx);
  try
    for Y := 0 to 63 do
      for X := 0 to 63 do
        Doc[0].Raster[X, Y] := MakePixel(X * 4, Y * 4, (X + Y) * 2);
    Doc.AddObject('top');
    for Y := 10 to 30 do
      for X := 10 to 30 do
        Doc[1].Raster[X, Y] := MakePixel(255 - X * 3, 50, Y * 5, 200);
    N := DocToIndexed(Doc, 8, gdNone);
    Check((N >= 2) and (N <= 8), Format('indexed palette size %d', [N]));
    R := TRaster.Create(64, 128);
    try
      R.CopyRect(Doc[0].Raster, Doc[0].Raster.BoundsRect, 0, 0);
      R.CopyRect(Doc[1].Raster, Doc[1].Raster.BoundsRect, 0, 64);
      Check(CountColors(R) <= 8, Format('all objects share <= 8 colours (%d)', [CountColors(R)]));
    finally
      R.Free;
    end;
    Check((Doc[1].Raster[20, 20].A = 200) and (Doc[1].Raster[0, 0].A = 0), 'indexed keeps alpha');
    N := DocToIndexed(Doc, 4, gdFloydSteinberg);
    Check(N <= 4, 'indexed with dither');
  finally
    Doc.Free;
  end;
  Doc := TImgDocument.Create(64, 64, clWhitePx);
  try
    for Y := 0 to 63 do
      for X := 0 to 63 do
        Doc[0].Raster[X, Y] := MakePixel(X * 4, Y * 4, (X * Y) and 255);
    N := DocToIndexed(Doc, 256, gdNone);
    Check((N > 200) and (N <= 256) and (CountColors(Doc[0].Raster) <= 256),
      Format('opaque image indexed to 256 colours (%d)', [N]));
  finally
    Doc.Free;
  end;

  (* sepia *)
  Doc := TImgDocument.Create(4, 4, MakePixel(128, 128, 128));
  try
    DocToSepia(Doc);
    P := Doc[0].Raster[0, 0];
    Check((P.R = SepiaInk.R) and (P.G = SepiaInk.G) and (P.B = SepiaInk.B), 'sepia midtone = ink');
    Doc[0].Raster.Clear(clWhitePx);
    DocToSepia(Doc);
    P := Doc[0].Raster[0, 0];
    Check((P.R = SepiaPaper.R) and (P.B = SepiaPaper.B), 'sepia white = paper');
    Doc[0].Raster.Clear(clBlackPx);
    DocToSepia(Doc);
    P := Doc[0].Raster[0, 0];
    Check((P.R = 0) and (P.G = 0), 'sepia black stays black');
  finally
    Doc.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestHistogram;
  TestCurves;
  TestLevels;
  TestAuto;
  TestModes;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
