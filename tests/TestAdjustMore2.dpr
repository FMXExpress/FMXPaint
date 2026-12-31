program TestAdjustMore2;

(*
  FMXPaint - engine tests for the adjmore adjustments:
  - Gradient Map with every setting of Photoshop's gradient (ImgGradMap):
    multi-stop colour gradients, midpoints, smoothness, the four
    interpolation methods, reverse, dither and noise gradients; the
    adjustment layer at 8 and 16 bits; JSON, .fxp and PSD ('grdm') round
    trips. With PSD_CORPUS / FMX_PSD_CORPUS set, the corpus' gradient
    maps are read with the values psd-tools reports and written back
    byte for byte.
  - Shadows/Highlights (ImgShadowHigh): identity, monotonic in its
    amounts, the effect of each setting, 8 = 16 bits, the destructive
    effect command with all ten settings, the Filter adjustment layer,
    JSON and .fxp.
  - Exposure in 32-bit documents (linear light, ImgExposure): the maths,
    the layer, JSON, .fxp, a 32-bit PSD opening with linear exposure and
    its block written back unchanged.
  - The 16-bit table cache (ImgLayersHi CachedLuts / LutKey) follows every
    new setting.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgAdjust, ImgHiBit, ImgLayers, ImgLayersHi,
  ImgJson, ImgMacro, ImgAdjustCmd, ImgPsd, ImgPsdLayers, ImgFile, ImgGradMap, ImgGradMapFx,
  ImgShadowHigh, ImgExposure;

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

function Px(R, G, B: Integer): TPixel;
begin
  Result := MakePixel(R, G, B, 255);
end;

function PxStr(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d)', [P.R, P.G, P.B]);
end;

function Near(const A, B: TPixel; Tol: Integer): Boolean;
begin
  Result := (Abs(A.R - B.R) <= Tol) and (Abs(A.G - B.G) <= Tol) and (Abs(A.B - B.B) <= Tol);
end;

function JsonFails(const S: string): Boolean;
begin
  Result := False;
  try
    AdjustParamsFromJson(S);
  except
    on E: EMacroError do Result := True;
  end;
end;

function HasTag(const B: TBytes; const T: string): Boolean;
var
  I, J: Integer;
  Ok: Boolean;
begin
  Result := False;
  for I := 0 to Length(B) - Length(T) do
  begin
    Ok := True;
    for J := 1 to Length(T) do
      if B[I + J - 1] <> Ord(T[J]) then
      begin
        Ok := False;
        Break;
      end;
    if Ok then Exit(True);
  end;
end;

function StreamBytes(S: TStream): TBytes;
begin
  Result := nil;
  SetLength(Result, S.Size);
  S.Position := 0;
  if Length(Result) > 0 then S.ReadBuffer(Result[0], Length(Result));
end;

(* the Key blocks of a PSD file, in order, as hex *)
procedure KeyBlocks(const B: TBytes; const Key: string; L: TStrings);
var
  I, J, N: Integer;
  S: string;
  Ok: Boolean;
begin
  L.Clear;
  for I := 0 to Length(B) - 12 do
    if (B[I] = Ord('8')) and (B[I + 1] = Ord('B')) and (B[I + 2] = Ord('I')) and (B[I + 3] = Ord('M')) then
    begin
      Ok := True;
      for J := 1 to 4 do
        if B[I + 3 + J] <> Ord(Key[J]) then Ok := False;
      if not Ok then Continue;
      N := (B[I + 8] shl 24) or (B[I + 9] shl 16) or (B[I + 10] shl 8) or B[I + 11];
      if (N < 0) or (I + 12 + N > Length(B)) then Continue;
      S := '';
      for J := 0 to N - 1 do S := S + IntToHex(B[I + 12 + J], 2);
      L.Add(S);
    end;
end;

function HexBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S) div 2);
  for I := 0 to High(Result) do Result[I] := StrToInt('$' + Copy(S, 1 + I * 2, 2));
end;

function CorpusDir: string;
begin
  Result := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if Result = '' then Result := GetEnvironmentVariable('PSD_CORPUS');
end;

(* a grey ramp 256 x 4, X = grey level *)
function GreyRamp: TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(256, 4);
  for Y := 0 to 3 do
    for X := 0 to 255 do Result[X, Y] := Px(X, X, X);
end;

(* a test "photo": gradients and fine texture *)
function MakePhoto(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[X, Y] := MakePixel(Clamp255(X * 255 div Max(1, W - 1) + ((X * 7 + Y * 3) mod 11) - 5),
        Clamp255(Y * 255 div Max(1, H - 1) + ((X * 5 + Y * 11) mod 9) - 4),
        Clamp255(60 + Round(50 * Sin((X + Y) / 5))), 255);
end;

procedure SetPhoto(R: TRaster; W, H: Integer);
var
  T: TRaster;
begin
  T := MakePhoto(W, H);
  try
    R.Assign(T);
  finally
    T.Free;
  end;
end;

function ThreeStops: TGradMapX;
begin
  Result := GmDefaults;
  SetLength(Result.Stops, 3);
  Result.Stops[0] := GmStop(0, 50, Px(0, 0, 0));
  Result.Stops[1] := GmStop(2048, 50, Px(255, 0, 0));
  Result.Stops[2] := GmStop(4096, 50, Px(255, 255, 255));
  Result.Smooth := 0;
  GmNormalize(Result);
end;

function Doc8(const P: TAdjustParams; out A: TAdjustmentObject): TImgDocument;
var
  X, Y: Integer;
begin
  Result := TImgDocument.Create(64, 8, clWhitePx);
  for Y := 0 to 7 do
    for X := 0 to 63 do
      Result[0].Raster[X, Y] := MakePixel(X * 4, 255 - X * 4, (X * 9 + Y * 30) and 255, 255);
  Result.ActiveIndex := 0;
  A := AddAdjustmentLayer(Result, P);
end;

function Same16(A, B: TRaster16): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(A.PixelPtr(0, 0), B.PixelPtr(0, 0), A.Width * A.Height * SizeOf(TPixel16)));
end;

(* the worst difference (8-bit levels) between a 16-bit and an 8-bit composite *)
function Worst16vs8(D8: TImgDocument; D16: TImgDocument): Integer;
var
  R8: TRaster;
  R16: TRaster16;
  X, Y: Integer;
  P: TPixel16;
  Q: TPixel;
begin
  Result := 0;
  R8 := TRaster.Create(0, 0);
  R16 := TRaster16.Create(0, 0);
  try
    D8.Composite(R8, False);
    HiLayersRender(D16, R16, IntRect(0, 0, D16.Width, D16.Height));
    for Y := 0 to R8.Height - 1 do
      for X := 0 to R8.Width - 1 do
      begin
        P := R16.PixelPtr(X, Y)^;
        Q := R8[X, Y];
        Result := Max(Result, Abs(Round(P.R / 257) - Q.R));
        Result := Max(Result, Abs(Round(P.G / 257) - Q.G));
        Result := Max(Result, Abs(Round(P.B / 257) - Q.B));
      end;
  finally
    R8.Free;
    R16.Free;
  end;
end;

(* ====================================================================== *)
(* gradient maps                                                           *)
(* ====================================================================== *)

procedure TestGradient;
var
  X: TGradMapX;
  T, T2: TGmTable;
  R: TRaster;
  I, Worst: Integer;
  C, C2: TPixel;
  M: TGmMap8;
  Mono: Boolean;
  Mid: array[0..3] of Double;
begin
  Check(Assigned(GmTableHook), 'gradient: ImgGradMapFx installs the layer effects'' gradient engine');
  (* three stops, smoothness 0: straight lines between the stops *)
  X := ThreeStops;
  C := GmColorAt(X, False, 0);
  Check(Near(C, Px(0, 0, 0), 0), 'three stops: black at 0 ' + PxStr(C));
  C := GmColorAt(X, False, 0.5);
  Check(Near(C, Px(255, 0, 0), 1), 'three stops: red at 50 % ' + PxStr(C));
  C := GmColorAt(X, False, 1);
  Check(Near(C, Px(255, 255, 255), 0), 'three stops: white at 100 % ' + PxStr(C));
  C := GmColorAt(X, False, 0.25);
  Check(Near(C, Px(128, 0, 0), 2), 'three stops, smoothness 0: halfway black-red at 25 % ' + PxStr(C));
  C := GmColorAt(X, False, 0.75);
  Check(Near(C, Px(255, 128, 128), 2), 'three stops, smoothness 0: halfway red-white at 75 % ' + PxStr(C));
  (* the classic fallback engine gives the same table *)
  GmClassicTable(X, 256, T);
  GmBuildTable(X, False, 256, T2);
  Worst := 0;
  for I := 0 to High(T) do Worst := Max(Worst, Round(Abs(T[I] - T2[I]) * 255));
  Check(Worst <= 1, Format('ImgGradMap''s own classic engine = the layer effects engine (%d)', [Worst]));
  (* a midpoint at 25 %: the halfway colour moves to a quarter of the segment *)
  (* the midpoint between two stops is kept on the right one, as Photoshop does *)
  X.Stops[1].Mid := 25;
  C := GmColorAt(X, False, 0.125);
  Check(Near(C, Px(128, 0, 0), 3), 'midpoint 25 %: halfway colour at 12.5 % ' + PxStr(C));
  C2 := GmColorAt(X, False, 0.25);
  Check(C2.R > 160, 'midpoint 25 %: past halfway at 25 % ' + PxStr(C2));
  X.Stops[1].Mid := 50;
  (* smoothness 100 %: the midpoint stays, the curve eases in *)
  X.Smooth := 4096;
  C := GmColorAt(X, False, 0.25);
  C2 := GmColorAt(X, False, 0.0625);
  Check(Near(C, Px(128, 0, 0), 3) and (C2.R < 32), 'smoothness 100 %: same halfway colour, eased ends ' +
    PxStr(C) + ' ' + PxStr(C2));
  (* the methods on black to white *)
  X := GmTwoStops(Px(0, 0, 0), Px(255, 255, 255));
  X.Smooth := 0;
  for I := 0 to 3 do
  begin
    case I of
      0: X.Method := GmMethodClassic;
      1: X.Method := GmMethodPerceptual;
      2: X.Method := GmMethodLinear;
      3: X.Method := GmMethodSmooth;
    end;
    GmBuildTable(X, False, 256, T);
    Mid[I] := T[128 * 3];
    Mono := True;
    for Worst := 1 to 256 do
      if T[Worst * 3] < T[(Worst - 1) * 3] - 1E-6 then Mono := False;
    Check(Mono and (T[0] < 0.01) and (T[256 * 3] > 0.99), 'method ' + GmMethodCaption(X.Method) +
      ': black to white, monotonic');
  end;
  Check(Abs(Mid[0] - 0.5) < 0.01, Format('Classic: sRGB halfway (%.3f)', [Mid[0]]));
  Check(Mid[2] > 0.7, Format('Linear: linear-light halfway is brighter (%.3f)', [Mid[2]]));
  Check(Abs(Mid[1] - Mid[0]) > 0.02, Format('Perceptual differs from Classic (%.3f)', [Mid[1]]));
  (* reverse *)
  X := ThreeStops;
  Check(Near(GmColorAt(X, True, 0), Px(255, 255, 255), 0) and Near(GmColorAt(X, True, 0.75), Px(128, 0, 0), 2),
    'reverse flips the gradient');
  (* the mapping: luminance -> colour *)
  R := GreyRamp;
  try
    GmApply8(R, X, False, 0, 0);
    Check(Near(R[0, 0], Px(0, 0, 0), 0) and Near(R[255, 0], Px(255, 255, 255), 0) and
      Near(R[128, 1], GmColorAt(X, False, 128 / 255), 1), 'gradient map: grey level picks the colour ' +
      PxStr(R[128, 1]));
  finally
    R.Free;
  end;
  (* dither: within half a level of the table, the average kept *)
  X := GmTwoStops(Px(20, 40, 60), Px(30, 41, 200));
  X.Dither := True;
  GmBuildMap8(X, False, M);
  R := TRaster.Create(64, 64);
  try
    R.Clear(Px(100, 100, 100));
    GmApply8(R, X, False, 3, 5);
    Worst := 0;
    Mono := False;
    Mid[0] := 0;
    for I := 0 to 64 * 64 - 1 do
    begin
      C := R[I mod 64, I div 64];
      Worst := Max(Worst, Round(Abs(C.B - M[100, 2]) * 100));
      Mid[0] := Mid[0] + C.B;
      if C.B <> R[0, 0].B then Mono := True;
    end;
    Check(Mono and (Worst <= 100), 'dither: values within one level of the table and not all equal');
    Check(Abs(Mid[0] / 4096 - M[100, 2]) < 0.1, Format('dither: the average is the table''s value (%.3f / %.3f)',
      [Mid[0] / 4096, M[100, 2]]));
  finally
    R.Free;
  end;
end;

function TableRoughness(const T: TGmTable): Double;
var
  I: Integer;
begin
  Result := 0;
  for I := 1 to Length(T) div 3 - 1 do
    Result := Result + Abs(T[I * 3] - T[I * 3 - 3]) + Abs(T[I * 3 + 1] - T[I * 3 - 2]) + Abs(T[I * 3 + 2] - T[I * 3 - 1]);
end;

procedure TestNoise;
var
  X, Y: TGradMapX;
  T, T2: TGmTable;
  I: Integer;
  Same, InRange: Boolean;
  Mx, Mn, S: Double;
begin
  X := GmDefaults;
  X.Noise := True;
  GmBuildTable(X, False, 1024, T);
  GmBuildTable(X, False, 1024, T2);
  Same := True;
  for I := 0 to High(T) do
    if T[I] <> T2[I] then Same := False;
  Check(Same, 'noise: the same seed gives the same gradient');
  Y := GmCopy(X);
  Y.Seed := X.Seed + 1;
  GmBuildTable(Y, False, 1024, T2);
  Same := True;
  for I := 0 to High(T) do
    if T[I] <> T2[I] then Same := False;
  Check(not Same, 'noise: another seed gives another gradient');
  InRange := True;
  for I := 0 to High(T) do
    if (T[I] < 0) or (T[I] > 1) then InRange := False;
  Check(InRange, 'noise: values in 0..1');
  (* roughness *)
  Y := GmCopy(X);
  Y.Roughness := 400;
  GmBuildTable(Y, False, 1024, T2);
  Y.Roughness := 4096;
  GmBuildTable(Y, False, 1024, T);
  Check(TableRoughness(T) > TableRoughness(T2) * 1.5, Format('noise: roughness 100 %% varies more than 10 %% (%.1f / %.1f)',
    [TableRoughness(T), TableRoughness(T2)]));
  (* the channel ranges (RGB) *)
  Y := GmCopy(X);
  Y.RestrictColors := False;
  Y.MinC[0] := 0; Y.MaxC[0] := 0;                       (* red 0 *)
  Y.MinC[1] := GmRangeMax div 2; Y.MaxC[1] := GmRangeMax;  (* green 50..100 % *)
  GmBuildTable(Y, False, 1024, T);
  Mx := 0;
  Mn := 1;
  for I := 0 to Length(T) div 3 - 1 do
  begin
    Mx := Max(Mx, T[I * 3]);
    Mn := Min(Mn, T[I * 3 + 1]);
  end;
  Check((Mx < 0.002) and (Mn > 0.495), Format('noise: the channel ranges hold (red max %.3f, green min %.3f)', [Mx, Mn]));
  (* restrict colours limits the saturation *)
  Y := GmCopy(X);
  Y.RestrictColors := True;
  Y.Roughness := 4096;
  GmBuildTable(Y, False, 1024, T);
  (* ---- pat13 ---- Photoshop's rule (ImgNoiseGrad): every colour within
     127.5 levels of mid grey *)
  S := 0;
  for I := 0 to Length(T) div 3 - 1 do
    S := Max(S, Sqrt(Sqr(T[I * 3] * 255 - 127.5) + Sqr(T[I * 3 + 1] * 255 - 127.5) + Sqr(T[I * 3 + 2] * 255 - 127.5)));
  Check(S <= 128.5, Format('noise: restrict colours keeps colours within 127.5 of mid grey (%.1f)', [S]));
  (* ---- end pat13 ---- *)
  (* the other models give gradients in range *)
  for I := 0 to 1 do
  begin
    Y := GmCopy(X);
    if I = 0 then Y.Model := GmModelHSB else Y.Model := GmModelLab;
    GmBuildTable(Y, False, 256, T);
    InRange := Length(T) = 257 * 3;
    Check(InRange and (TableRoughness(T) > 0), 'noise: colour model ' + IntToStr(Y.Model) + ' builds a gradient');
  end;
  Check(not GmMatchesPhotoshop(X), 'noise gradients are reported as approximated');
end;

procedure TestGradLayer;
var
  P: TAdjustParams;
  D, D16, D2: TImgDocument;
  A: TAdjustmentObject;
  R, Ref: TRaster;
  R1, R2, R3: TRaster16;
  Step, W, W2, C3: Integer;
  M: TGmMap8;
begin
  (* the layer = GmApply8 on the composite below *)
  P := AdjustDefaults(akGradientMap);
  P.GradX := ThreeStops;
  P.GradX.Stops[1].Color := Px(20, 160, 90);
  P.GradX.Stops[1].Mid := 30;
  P.GradStart := Px(0, 0, 0);
  P.GradEnd := Px(255, 255, 255);
  D := Doc8(P, A);
  R := TRaster.Create(0, 0);
  Ref := D[0].Raster.Clone;
  try
    D.Composite(R, False);
    GmApply8(Ref, GmEffective(P.GradX, P.GradStart, P.GradEnd), False, 0, 0);
    Check(CompareMem(R.PixelPtr(0, 0), Ref.PixelPtr(0, 0), R.Width * R.Height * 4),
      'gradient map layer = the multi-stop gradient on the picture below (8 bits)');
    (* GradStart / GradEnd still set the end colours (older settings) *)
    P.GradStart := Px(0, 0, 255);
    A.Params := P;
    D.Composite(R, False);
    Check(Near(R[0, 0], GmColorAt(GmEffective(P.GradX, P.GradStart, P.GradEnd), False,
      Luminance(D[0].Raster[0, 0]) / 255), 1) and
      (GmFirstColor(GmEffective(A.Params.GradX, A.Params.GradStart, A.Params.GradEnd)).B = 255),
      'GradStart sets the first stop');
    (* 16 bits *)
    D16 := D.Clone;
    HiSetDocumentDepth(D16, 16);
    W := Worst16vs8(D, D16);
    (* the 8-bit luminance rounds to a whole level first *)
    Check(W <= 2, Format('gradient map 16 bits = 8 bits within 2 levels (%d)', [W]));
    D16.Free;
    P.GradX.Noise := True;
    P.GradX.Roughness := 300;
    A.Params := P;
    D16 := D.Clone;
    HiSetDocumentDepth(D16, 16);
    W := Worst16vs8(D, D16);
    (* a noise gradient changes fast: one level of luminance moves along it *)
    GmBuildMap8(GmEffective(P.GradX, P.GradStart, P.GradEnd), False, M);
    Step := 0;
    for W2 := 1 to 255 do
      for C3 := 0 to 2 do Step := Max(Step, Ceil(Abs(M[W2, C3] - M[W2 - 1, C3])));
    Check(W <= Step + 2, Format('noise gradient map 16 bits = 8 bits within one luminance step (%d, step %d)', [W, Step]));
    D16.Free;
  finally
    R.Free;
    Ref.Free;
    D.Free;
  end;
  (* the 16-bit cache follows each setting *)
  R1 := TRaster16.Create(0, 0);
  R2 := TRaster16.Create(0, 0);
  R3 := TRaster16.Create(0, 0);
  try
    for Step := 0 to 7 do
    begin
      P := AdjustDefaults(akGradientMap);
      P.GradX := ThreeStops;
      P.GradStart := Px(0, 0, 0);
      P.GradEnd := Px(255, 255, 255);
      D := Doc8(P, A);
      HiSetDocumentDepth(D, 16);
      A := AdjustmentAt(D, 1);
      HiLayersRender(D, R1, IntRect(0, 0, 64, 8));
      case Step of
        0: P.GradX.Stops[1].Color := Px(255, 10, 0);   (* a middle stop's colour *)
        1: P.GradX.Stops[1].Loc := 1500;                 (* its location *)
        2: P.GradX.Stops[1].Mid := 70;                   (* a midpoint *)
        3: P.GradX.Smooth := 4096;                       (* smoothness *)
        4: P.GradX.Method := GmMethodLinear;             (* method *)
        5: P.GradX.Noise := True;                        (* noise *)
        6: P.GradReverse := True;
        7: P.GradX.Dither := True;
      end;
      A.Params := P;
      HiLayersRender(D, R2, IntRect(0, 0, 64, 8));
      HiLayersFlushCaches;
      D2 := D.Clone;
      HiLayersRender(D2, R3, IntRect(0, 0, 64, 8));
      D2.Free;
      if Step = 7 then
        (* dither works on the 8-bit result only; 16 bits need none *)
        Check(Same16(R2, R3), '16-bit cache: dither is an 8-bit setting')
      else
        Check(not Same16(R1, R2) and Same16(R2, R3),
          Format('16-bit cache: gradient step %d follows the change of the settings', [Step]));
      D.Free;
    end;
  finally
    R1.Free;
    R2.Free;
    R3.Free;
  end;
end;

procedure TestGradJson;
var
  P, Q: TAdjustParams;
  S: string;
  D: TImgDocument;
  MP: TMacroParams;
  A: TAdjustmentObject;
  N: TJsonNode;
begin
  P := AdjustParamsFromJson('{"kind":"gradient-map","stops":[{"location":0,"color":"#000000"},' +
    '{"location":40,"midpoint":30,"color":"#FF8000"},{"location":100,"color":"#FFFFFF"}],' +
    '"smoothness":25,"method":"perceptual","dither":true,"name":"Sunset"}');
  Check((Length(P.GradX.Stops) = 3) and (P.GradX.Stops[1].Loc = Round(40 * 40.96)) and
    (P.GradX.Stops[1].Mid = 30) and (P.GradX.Stops[1].Color.G = $80), 'JSON: three stops with location, midpoint, colour');
  Check((P.GradX.Smooth = 1024) and (P.GradX.Method = GmMethodPerceptual) and (P.GradX.Version = 3) and
    P.GradX.Dither and (GmName(P.GradX) = 'Sunset'), 'JSON: smoothness, method, dither, name');
  Check((P.GradStart.R = 0) and (P.GradEnd.R = 255) and (P.GradEnd.B = 255), 'JSON: start / end follow the end stops');
  Q := AdjustParamsFromJson(AdjustParamsToJson(P));
  Check(AdjustParamsEqual(P, Q), 'JSON: multi-stop gradient round-trips');
  S := StringReplace(AdjustParamsToJson(P), ' ', '', [rfReplaceAll]);
  Check((Pos('"stops":[{"location":0,"midpoint":50,"color":"#000000"}', S) > 0) and
    (Pos('"method":"perceptual"', S) > 0), 'JSON: written as documented');
  P := AdjustParamsFromJson('{"kind":"gradient-map","noise":true,"seed":1234,"roughness":80,' +
    '"color_model":"hsb","min":[0,10,20,0],"max":[100,90,80,100],"restrict_colors":false,"add_transparency":true}');
  Check(P.GradX.Noise and (P.GradX.Seed = 1234) and (P.GradX.Roughness = Round(80 * 40.96)) and
    (P.GradX.Model = GmModelHSB) and (P.GradX.MinC[1] = Round(10 * GmRangeMax / 100)) and
    (P.GradX.MaxC[2] = Round(80 * GmRangeMax / 100)) and not P.GradX.RestrictColors and P.GradX.AddTransparency,
    'JSON: noise settings');
  Q := AdjustParamsFromJson(AdjustParamsToJson(P));
  Check(AdjustParamsEqual(P, Q), 'JSON: noise gradient round-trips');
  (* the old keys still work and set the end stops *)
  P := AdjustParamsFromJson('{"kind":"gradient-map","start":"#102030","end":"#F0E0D0","reverse":true}');
  Check((Length(P.GradX.Stops) = 2) and (GmFirstColor(P.GradX).R = $10) and (GmLastColor(P.GradX).B = $D0) and
    P.GradReverse, 'JSON: start / end / reverse alone give the two-stop gradient');
  (* a patch changes only what it names *)
  P := AdjustParamsFromJson('{"kind":"gradient-map","stops":[{"location":0,"color":"#000000"},' +
    '{"location":50,"color":"#00FF00"},{"location":100,"color":"#FFFFFF"}]}');
  N := JsonParse('{"end":"#FF0000"}');
  try
    AdjustPatchFromJson(P, N);
  finally
    N.Free;
  end;
  Check((Length(P.GradX.Stops) = 3) and (P.GradX.Stops[1].Color.G = 255) and (GmLastColor(P.GradX).R = 255) and
    (GmLastColor(P.GradX).G = 0), 'JSON: "end" patches the last stop, the middle one stays');
  (* validation *)
  Check(JsonFails('{"kind":"gradient-map","stops":[{"location":0,"color":"#000000"}]}'), 'JSON: one stop refused');
  Check(JsonFails('{"kind":"gradient-map","stops":[{"location":120,"color":"#000000"},{"location":0,"color":"#FFFFFF"}]}'),
    'JSON: location 120 refused');
  Check(JsonFails('{"kind":"gradient-map","stops":[{"loc":0},{"location":0}]}'), 'JSON: unknown stop key refused');
  Check(JsonFails('{"kind":"gradient-map","method":"cubic"}'), 'JSON: unknown method refused');
  Check(JsonFails('{"kind":"gradient-map","smoothness":101}'), 'JSON: smoothness 101 refused');
  Check(JsonFails('{"kind":"gradient-map","seed":-1}'), 'JSON: negative seed refused');
  Check(JsonFails('{"kind":"gradient-map","min":[0,0,0]}'), 'JSON: three ranges refused');
  Check(JsonFails('{"kind":"gradient-map","color_model":"cmyk"}'), 'JSON: unknown colour model refused');
  Check(JsonFails('{"kind":"gradient-map","opacity_stops":[{"location":0,"opacity":150},{"location":100}]}'),
    'JSON: opacity 150 refused');
  (* the macro commands *)
  D := TImgDocument.Create(8, 8, clWhitePx);
  MP := TMacroParams.Create;
  try
    MP.SetStr('kind', 'gradient-map');
    MP.SetStr('settings', '{"stops":[{"location":0,"color":"#000000"},{"location":50,"color":"#0000FF"},' +
      '{"location":100,"color":"#FFFFFF"}]}');
    ExecuteMacroCommand(D, AdjustAddId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check((A <> nil) and (Length(A.Params.GradX.Stops) = 3), 'adjust.add: a three-stop gradient map');
    MP.Clear;
    MP.SetStr('settings', '{"noise":true,"seed":99}');
    ExecuteMacroCommand(D, AdjustSetId, MP);
    A := AdjustmentAt(D, D.ActiveIndex);
    Check(A.Params.GradX.Noise and (A.Params.GradX.Seed = 99) and (Length(A.Params.GradX.Stops) = 3),
      'adjust.set: the patch merges');
    MP.Clear;
    S := StringReplace(RunMacroQuery(D, AdjustGetId, MP), ' ', '', [rfReplaceAll]);
    Check((Pos('"noise":true', S) > 0) and (Pos('"seed":99', S) > 0) and (Pos('"color":"#0000FF"', S) > 0),
      'adjust.get reports the stops and the noise settings');
  finally
    MP.Free;
    D.Free;
  end;
end;

procedure TestGradFxp;
var
  P, Q: TAdjustParams;
  B, Old: TBytes;
  I, Cut: Integer;
  D, D2: TImgDocument;
  S: TMemoryStream;
  Found: Boolean;
begin
  P := AdjustDefaults(akGradientMap);
  P.GradX := ThreeStops;
  P.GradX.Noise := True;
  P.GradX.Seed := 77;
  P.GradX.Dither := True;
  GmSetName(P.GradX, 'Test');
  P.GradX.PsdTail := TBytes.Create(9, 8);
  P.GradStart := Px(0, 0, 0);
  P.GradEnd := Px(255, 255, 255);
  B := AdjustParamsToBytes(P);
  Check(HasTag(B, 'GMX1'), '.fxp: GMX1 extension written');
  Check(AdjustParamsFromBytes(B, 0, Length(B), Q) and AdjustParamsEqual(P, Q) and (Length(Q.GradX.Stops) = 3) and
    Q.GradX.Noise and (Q.GradX.Seed = 77) and Q.GradX.Dither and (GmName(Q.GradX) = 'Test') and
    (Length(Q.GradX.PsdTail) = 2), '.fxp: every gradient setting round-trips');
  (* what an older file holds: the payload without the extension *)
  Cut := -1;
  for I := 0 to Length(B) - 4 do
    if (B[I] = Ord('G')) and (B[I + 1] = Ord('M')) and (B[I + 2] = Ord('X')) and (B[I + 3] = Ord('1')) then Cut := I;
  Old := Copy(B, 0, Cut);
  Check((Cut > 0) and AdjustParamsFromBytes(Old, 0, Length(Old), Q) and (Length(Q.GradX.Stops) = 2) and
    (GmFirstColor(Q.GradX).R = 0) and (GmLastColor(Q.GradX).R = 255), '.fxp: an older payload reads as two stops');
  SetLength(B, Length(B) - 3);
  Check(not AdjustParamsFromBytes(B, 0, Length(B), Q), '.fxp: a cut extension is refused');
  D := TImgDocument.Create(16, 16, clWhitePx);
  D2 := nil;
  S := TMemoryStream.Create;
  try
    P.GradX.PsdTail := nil;
    AddAdjustmentLayer(D, P);
    SaveNativeToStream(D, S);
    S.Position := 0;
    D2 := LoadNativeFromStream(S);
    Found := False;
    for I := 0 to D2.Count - 1 do
      if D2[I] is TAdjustmentObject then Found := AdjustParamsEqual(TAdjustmentObject(D2[I]).Params, P);
    Check(Found, '.fxp: document round trip keeps the gradient');
  finally
    S.Free;
    D.Free;
    D2.Free;
  end;
end;

procedure TestGradPsd;
const
  Files: array[0..4] of string = ('layers/gradient-map.psd', 'layers/gradient-map-v3-classic.psd',
    'layers/gradient-map-v3-linear.psd', 'layers/gradient-map-v3-perceptual.psd', 'fill_adjustments.psd');
  Methods: array[0..4] of string = (GmMethodClassic, GmMethodClassic, GmMethodLinear, GmMethodPerceptual, '');
var
  P, Q: TAdjustParams;
  Key, Dir, Fn: string;
  Blk, B: TBytes;
  Exact, Rev: Boolean;
  X: TGradMapX;
  I, K: Integer;
  F: TMemoryStream;
  D: TImgDocument;
  L1, L2: TStringList;
begin
  (* multi-stop, opacity stops, smoothness, method: write and read back *)
  P := AdjustDefaults(akGradientMap);
  P.GradX := ThreeStops;
  P.GradX.Smooth := 1500;
  P.GradX.Method := GmMethodLinear;
  P.GradX.Version := 3;
  P.GradX.Stops[1].Mid := 35;
  SetLength(P.GradX.Alphas, 3);
  P.GradX.Alphas[2] := P.GradX.Alphas[1];
  P.GradX.Alphas[1].Loc := 1000;
  P.GradX.Alphas[1].Opacity := 128;
  GmNormalize(P.GradX);
  P.GradStart := GmFirstColor(P.GradX);
  P.GradEnd := GmLastColor(P.GradX);
  P.GradReverse := True;
  Check(PsdWriteAdjustment(P, Key, Blk) and (Key = 'grdm') and (Blk[0] = 0) and (Blk[1] = 3) and (Blk[2] = 1) and
    (Blk[4] = Ord('L')), 'PSD: grdm version 3, reverse, method Lnr');
  Check(PsdReadAdjustment('grdm', Blk, 0, Length(Blk), Q, Exact) and Exact and (Length(Q.GradX.Stops) = 3) and
    (Q.GradX.Stops[1].Mid = 35) and (Length(Q.GradX.Alphas) = 3) and (Q.GradX.Alphas[1].Opacity = 128) and
    (Q.GradX.Smooth = 1500) and Q.GradReverse, 'PSD: three stops, midpoints, opacity stops, smoothness read back');
  Check(AdjustParamsEqual(P, Q), 'PSD: grdm round trip, equal settings');
  Check(PsdWriteAdjustment(Q, Key, B) and (Length(B) = Length(Blk)) and CompareMem(@B[0], @Blk[0], Length(B)),
    'PSD: written again byte for byte');
  P.GradX.Noise := True;
  P.GradX.Seed := 4242;
  P.GradX.Roughness := 3000;
  P.GradX.MaxC[1] := 20000;
  Check(PsdWriteAdjustment(P, Key, Blk) and PsdReadAdjustment('grdm', Blk, 0, Length(Blk), Q, Exact) and
    Q.GradX.Noise and (Q.GradX.Seed = 4242) and (Q.GradX.Roughness = 3000) and (Q.GradX.MaxC[1] = 20000),
    'PSD: noise settings round-trip');
  Check(not PsdAdjustmentMatchesPhotoshop(Q), 'PSD: a noise gradient map is reported as computed differently');
  P.GradX.Noise := False;
  P.GradX.Method := GmMethodSmooth;
  Check(not PsdAdjustmentMatchesPhotoshop(P), 'PSD: the Smooth method is reported as computed differently');
  P.GradX.Method := GmMethodClassic;
  Check(PsdAdjustmentMatchesPhotoshop(P), 'PSD: a classic multi-stop gradient map matches');
  (* a document round trip *)
  D := TImgDocument.Create(16, 16, clWhitePx);
  F := TMemoryStream.Create;
  L1 := TStringList.Create;
  L2 := TStringList.Create;
  try
    P.GradX.Seed := 4242;
    AddAdjustmentLayer(D, P);
    SavePsdToStream(D, F);
    FreeAndNil(D);
    F.Position := 0;
    D := LoadPsdFromStream(F);
    K := 0;
    for I := 0 to D.Count - 1 do
      if (D[I] is TAdjustmentObject) and AdjustParamsEqual(TAdjustmentObject(D[I]).Params, P) then Inc(K);
    Check(K = 1, 'PSD: document round trip keeps the multi-stop gradient');
    FreeAndNil(D);
    Dir := CorpusDir;
    if Dir = '' then
      WriteLn('(PSD_CORPUS not set: the corpus checks are skipped)')
    else
      for K := 0 to High(Files) do
      begin
        Fn := IncludeTrailingPathDelimiter(Dir) + StringReplace(Files[K], '/', PathDelim, [rfReplaceAll]);
        if not FileExists(Fn) then
        begin
          WriteLn('(not found: ', Fn, ')');
          Continue;
        end;
        F.Clear;
        F.LoadFromFile(Fn);
        KeyBlocks(StreamBytes(F), 'grdm', L1);
        (* the values psd-tools reads from these files *)
        for I := 0 to L1.Count - 1 do
        begin
          B := HexBytes(L1[I]);
          Check(GmPsdRead(B, 0, Length(B), X, Rev, Exact) and Exact and (Length(X.Stops) = 2) and
            (X.Smooth = 4096) and (X.Roughness = 2048) and (X.Model = 3) and (X.MaxC[0] = 32768) and
            (Length(X.Alphas) = 2) and (X.Alphas[0].Opacity = 255) and not X.Noise,
            Format('PSD corpus %s: block %d reads as psd-tools does', [Files[K], I]));
          if K < 4 then
            Check((X.Method = Methods[K]) and (X.Seed = 691687736) and (X.Stops[0].PsdWords[0] = 65535) and
              (X.Stops[0].Color.R = 255) and (X.Stops[0].Color.G = 0) and (X.Stops[1].Color.G = 255) and
              (GmName(X) <> ''), Format('PSD corpus %s: red to white, method %s, seed 691687736',
              [Files[K], GmMethodCaption(Methods[K])]))
          else
            Check((X.Seed = 470415386) and (X.Stops[0].PsdWords[0] = 31610) and (X.Stops[0].PsdWords[1] = 23304),
              Format('PSD corpus %s: colour words (31610, 23304, 23304), seed 470415386', [Files[K]]));
          Check(CompareMem(@GmPsdWrite(X, Rev)[0], @B[0], Length(B)) and (Length(GmPsdWrite(X, Rev)) = Length(B)),
            Format('PSD corpus %s: block %d written again byte for byte', [Files[K], I]));
        end;
        F.Position := 0;
        D := LoadPsdFromStream(F);
        F.Clear;
        SavePsdToStream(D, F);
        FreeAndNil(D);
        KeyBlocks(StreamBytes(F), 'grdm', L2);
        Check((L1.Count > 0) and (L1.Text = L2.Text),
          Format('PSD corpus %s: %d grdm blocks kept by a load and save', [Files[K], L1.Count]));
      end;
  finally
    D.Free;
    F.Free;
    L1.Free;
    L2.Free;
  end;
end;

(* ====================================================================== *)
(* Shadows/Highlights                                                      *)
(* ====================================================================== *)

function MeanLum(R: TRaster; X0, X1: Integer): Double;
var
  X, Y, N: Integer;
begin
  Result := 0;
  N := 0;
  for Y := 0 to R.Height - 1 do
    for X := X0 to X1 do
    begin
      Result := Result + Luminance(R[X, Y]);
      Inc(N);
    end;
  if N > 0 then Result := Result / N;
end;

(* the local detail: mean absolute difference of horizontal neighbours *)
function Detail(R: TRaster; X0, X1: Integer): Double;
var
  X, Y, N: Integer;
begin
  Result := 0;
  N := 0;
  for Y := 0 to R.Height - 1 do
    for X := X0 + 1 to X1 do
    begin
      Result := Result + Abs(Luminance(R[X, Y]) - Luminance(R[X - 1, Y]));
      Inc(N);
    end;
  if N > 0 then Result := Result / N;
end;

function Saturation(R: TRaster; X0, X1: Integer): Double;
var
  X, Y, N: Integer;
  C: TPixel;
begin
  Result := 0;
  N := 0;
  for Y := 0 to R.Height - 1 do
    for X := X0 to X1 do
    begin
      C := R[X, Y];
      Result := Result + Max(C.R, Max(C.G, C.B)) - Min(C.R, Min(C.G, C.B));
      Inc(N);
    end;
  if N > 0 then Result := Result / N;
end;

function ShOn(const S: TShParams; Src: TRaster): TRaster;
begin
  Result := Src.Clone;
  ShApply8(Result, S);
end;

function Zero: TShParams;
begin
  Result := ShDefaults;
  Result.ShAmount := 0;
  Result.HiAmount := 0;
  Result.BlackClip := 0;
  Result.WhiteClip := 0;
end;

procedure TestShadowHigh;
var
  Src, A, B: TRaster;
  S: TShParams;
  I: Integer;
  Last, V: Double;
  Mono: Boolean;
  Y: Double;
begin
  Src := MakePhoto(96, 48);
  try
    S := Zero;
    A := ShOn(S, Src);
    Check(CompareMem(A.PixelPtr(0, 0), Src.PixelPtr(0, 0), 96 * 48 * 4), 'S/H: both amounts 0, no clip: unchanged');
    A.Free;
    (* the tone curve alone is monotonic and lifts shadows *)
    S := ShDefaults;
    S.ShAmount := 80;
    Mono := True;
    Last := -1;
    for I := 0 to 100 do
    begin
      Y := I / 100;
      V := ShToneAt(S, Y, Y, Y);
      if V < Last - 1E-9 then Mono := False;
      Last := V;
    end;
    Check(Mono, 'S/H: the tone curve rises with the luminance');
    Check((ShToneAt(S, 0.1, 0.1, 0.1) > 0.15) and (Abs(ShToneAt(S, 0.95, 0.95, 0.95) - 0.95) < 0.01),
      'S/H: shadows lifted, highlights untouched by the shadow amount');
    S := Zero;
    S.HiAmount := 80;
    Check((ShToneAt(S, 0.9, 0.9, 0.9) < 0.85) and (Abs(ShToneAt(S, 0.05, 0.05, 0.05) - 0.05) < 0.01),
      'S/H: highlights brought down, shadows untouched by the highlight amount');
    (* monotonic in the shadow amount: the dark side brighter each step *)
    Last := MeanLum(Src, 0, 20);
    Mono := True;
    for I := 1 to 5 do
    begin
      S := Zero;
      S.ShAmount := I * 20;
      A := ShOn(S, Src);
      V := MeanLum(A, 0, 20);
      if V <= Last then Mono := False;
      Last := V;
      A.Free;
    end;
    Check(Mono, 'S/H: the dark side brightens with each step of the shadow amount');
    Last := MeanLum(Src, 75, 95);
    Mono := True;
    for I := 1 to 5 do
    begin
      S := Zero;
      S.HiAmount := I * 20;
      A := ShOn(S, Src);
      V := MeanLum(A, 75, 95);
      if V >= Last then Mono := False;
      Last := V;
      A.Free;
    end;
    Check(Mono, 'S/H: the bright side darkens with each step of the highlight amount');
    (* tone width: a wider tone reaches further into the midtones *)
    S := Zero;
    S.ShAmount := 60;
    S.ShTone := 20;
    A := ShOn(S, Src);
    S.ShTone := 80;
    B := ShOn(S, Src);
    Check(MeanLum(B, 40, 55) - MeanLum(Src, 40, 55) > MeanLum(A, 40, 55) - MeanLum(Src, 40, 55) + 1,
      'S/H: a wider shadow tone changes the midtones more');
    A.Free;
    B.Free;
    (* radius: local detail survives better with a larger radius *)
    S := Zero;
    S.ShAmount := 100;
    S.ShRadius := 0;
    A := ShOn(S, Src);
    S.ShRadius := 30;
    B := ShOn(S, Src);
    Check(not CompareMem(A.PixelPtr(0, 0), B.PixelPtr(0, 0), 96 * 48 * 4), 'S/H: the radius changes the result');
    Check(Detail(B, 0, 20) > Detail(A, 0, 20), Format('S/H: radius 30 keeps more local detail than radius 0 (%.2f / %.2f)',
      [Detail(B, 0, 20), Detail(A, 0, 20)]));
    A.Free;
    B.Free;
    (* colour: more saturation in the lifted shadows *)
    S := Zero;
    S.ShAmount := 70;
    S.Color := -100;
    A := ShOn(S, Src);
    S.Color := 100;
    B := ShOn(S, Src);
    Check(Saturation(B, 0, 30) > Saturation(A, 0, 30), 'S/H: colour correction +100 is more saturated than -100');
    A.Free;
    B.Free;
    (* midtone contrast *)
    S := Zero;
    S.Midtone := 80;
    A := ShOn(S, Src);
    S.Midtone := -80;
    B := ShOn(S, Src);
    Check((MeanLum(A, 0, 15) < MeanLum(B, 0, 15)) and (MeanLum(A, 80, 95) > MeanLum(B, 80, 95)),
      'S/H: midtone contrast +80 spreads the tones, -80 gathers them');
    A.Free;
    B.Free;
    (* clipping: more clip, more contrast *)
    S := ShDefaults;
    S.ShAmount := 50;
    S.BlackClip := 0;
    S.WhiteClip := 0;
    A := ShOn(S, Src);
    S.BlackClip := 5;
    S.WhiteClip := 5;
    B := ShOn(S, Src);
    Check((MeanLum(B, 0, 10) < MeanLum(A, 0, 10)) and (MeanLum(B, 85, 95) >= MeanLum(A, 85, 95)),
      'S/H: black / white clip 5 % deepen the ends');
    A.Free;
    B.Free;
    (* alpha kept *)
    A := Src.Clone;
    A[3, 3] := MakePixel(10, 10, 10, 77);
    S := ShDefaults;
    ShApply8(A, S);
    Check(A[3, 3].A = 77, 'S/H: alpha kept');
    A.Free;
  finally
    Src.Free;
  end;
end;

procedure TestShadowHigh16;
var
  Src: TRaster;
  R16: TRaster16;
  S: TShParams;
  X, Y, W, Step: Integer;
  P: TPixel16;
  Q: TPixel;
begin
  for Step := 0 to 2 do
  begin
    Src := MakePhoto(64, 40);
    R16 := TRaster16.Create(64, 40);
    try
      for Y := 0 to 39 do
        for X := 0 to 63 do
        begin
          Q := Src[X, Y];
          P.R := Q.R * 257;
          P.G := Q.G * 257;
          P.B := Q.B * 257;
          P.A := 65535;
          R16.PixelPtr(X, Y)^ := P;
        end;
      S := ShDefaults;
      case Step of
        0: ;
        1: begin S.HiAmount := 60; S.Midtone := 30; end;
        2: begin S.ShAmount := 90; S.Color := 80; S.BlackClip := 1; S.WhiteClip := 1; end;
      end;
      ShApply8(Src, S);
      ShApply16(R16.PixelPtr(0, 0), 64, 40, S);
      W := 0;
      for Y := 0 to 39 do
        for X := 0 to 63 do
        begin
          P := R16.PixelPtr(X, Y)^;
          Q := Src[X, Y];
          W := Max(W, Abs(Round(P.R / 257) - Q.R));
          W := Max(W, Abs(Round(P.G / 257) - Q.G));
          W := Max(W, Abs(Round(P.B / 257) - Q.B));
        end;
      Check(W <= 2, Format('S/H: 16 bits = 8 bits within 2 levels (settings %d: %d)', [Step, W]));
    finally
      Src.Free;
      R16.Free;
    end;
  end;
end;

procedure TestShadowHighCmd;
var
  D, D2: TImgDocument;
  MP: TMacroParams;
  Ref, R: TRaster;
  S: TShParams;
  Idx: Integer;
  Cmd: TMacroCommand;
  R16a: TRaster16;
  W, X, Y: Integer;
begin
  Idx := FindFilter(ShFilterName);
  Check((Idx >= 0) and (FilterInfo(Idx).ParamCount = 3) and (FilterInfo(Idx).Category = 'Adjust'),
    'S/H: registered as an Adjust effect with shadows, highlights, radius');
  Cmd := FindMacroCommand('effect.shadows-highlights');
  Check((Cmd <> nil) and (Length(Cmd.Params) = 3 + Length(ShExtraKeys)), 'S/H: effect.shadows-highlights takes all ten settings');
  (* the effect with its three values = ShApply8 with those *)
  D := TImgDocument.Create(48, 32, clWhitePx);
  MP := TMacroParams.Create;
  Ref := nil;
  try
    SetPhoto(D[0].Raster, 48, 32);
    D.ActiveIndex := 0;
    Ref := D[0].Raster.Clone;
    MP.SetFloat('shadows', 60);
    MP.SetFloat('highlights', 20);
    MP.SetFloat('radius', 12);
    ExecuteMacroCommand(D, 'effect.shadows-highlights', MP);
    ShApply8(Ref, ShFromFilterParams(60, 20, 12));
    Check(CompareMem(Ref.PixelPtr(0, 0), D[0].Raster.PixelPtr(0, 0), 48 * 32 * 4), 'S/H effect: three values');
    (* the other seven *)
    SetPhoto(D[0].Raster, 48, 32);
    SetPhoto(Ref, 48, 32);
    MP.SetFloat('shadow-tone', 80);
    MP.SetFloat('highlight-radius', 40);
    MP.SetFloat('color', -30);
    MP.SetFloat('midtone', 25);
    MP.SetFloat('black-clip', 0.5);
    MP.SetFloat('white-clip', 0.2);
    ExecuteMacroCommand(D, 'effect.shadows-highlights', MP);
    S := ShFromFilterParams(60, 20, 12);
    S.ShTone := 80;
    S.HiRadius := 40;
    S.Color := -30;
    S.Midtone := 25;
    S.BlackClip := 0.5;
    S.WhiteClip := 0.2;
    ShApply8(Ref, S);
    Check(CompareMem(Ref.PixelPtr(0, 0), D[0].Raster.PixelPtr(0, 0), 48 * 32 * 4), 'S/H effect: all ten settings');
    Check(not ShFilterOverrideOn, 'S/H effect: the settings do not stay for later runs');
    (* a selection limits it *)
    SetPhoto(D[0].Raster, 48, 32);
    Ref.Assign(D[0].Raster);
    D.Mask.Clear;
    for Y := 0 to 31 do
      for X := 0 to 9 do D.Mask[X, Y] := 255;
    ExecuteMacroCommand(D, 'effect.shadows-highlights', MP);
    Check(CompareMem(Ref.PixelPtr(40, 5), D[0].Raster.PixelPtr(40, 5), 4) and
      not CompareMem(Ref.PixelPtr(2, 5), D[0].Raster.PixelPtr(2, 5), 4), 'S/H effect: inside the selection only');
    D.Mask.Clear;
    (* 16 bits *)
    D2 := TImgDocument.Create(48, 32, clWhitePx);
    try
      SetPhoto(D2[0].Raster, 48, 32);
      D2.ActiveIndex := 0;
      HiSetDocumentDepth(D2, 16);
      SetPhoto(D[0].Raster, 48, 32);
      ExecuteMacroCommand(D, 'effect.shadows-highlights', MP);
      ExecuteMacroCommand(D2, 'effect.shadows-highlights', MP);
      R16a := ObjHi(D2[0]);
      W := 0;
      for Y := 0 to 31 do
        for X := 0 to 47 do
        begin
          W := Max(W, Abs(Round(R16a.PixelPtr(X, Y)^.R / 257) - D[0].Raster[X, Y].R));
          W := Max(W, Abs(Round(R16a.PixelPtr(X, Y)^.B / 257) - D[0].Raster[X, Y].B));
        end;
      Check(W <= 2, Format('S/H effect on a 16-bit document = 8 bits within 2 levels (%d)', [W]));
    finally
      D2.Free;
    end;
  finally
    Ref.Free;
    MP.Free;
    D.Free;
  end;
  (* the Filter adjustment layer *)
  D := TImgDocument.Create(48, 32, clWhitePx);
  R := TRaster.Create(0, 0);
  try
    SetPhoto(D[0].Raster, 48, 32);
    D.ActiveIndex := 0;
    S := ShDefaults;
    S.ShAmount := 70;
    S.HiAmount := 30;
    S.Midtone := -20;
    S.Color := 50;
    MP := TMacroParams.Create;
    try
      MP.SetStr('kind', 'filter');
      MP.SetStr('settings', '{"filter":"Shadows/Highlights","shadows_highlights":{"shadow_amount":70,' +
        '"highlight_amount":30,"midtone":-20,"color":50}}');
      ExecuteMacroCommand(D, AdjustAddId, MP);
    finally
      MP.Free;
    end;
    Check((AdjustmentAt(D, 1) <> nil) and ShEqual(AdjustmentAt(D, 1).Params.ShX, S) and
      (AdjustmentAt(D, 1).Params.FilterParams[0] = 70) and (AdjustmentAt(D, 1).Params.FilterParams[1] = 30),
      'S/H layer: adjust.add with all its settings');
    D.Composite(R, False);
    Ref := D[0].Raster.Clone;
    try
      ShApply8(Ref, S);
      Check(CompareMem(Ref.PixelPtr(0, 0), R.PixelPtr(0, 0), 48 * 32 * 4), 'S/H layer = the effect on the picture below');
    finally
      Ref.Free;
    end;
    D2 := D.Clone;
    try
      HiSetDocumentDepth(D2, 16);
      W := Worst16vs8(D, D2);
      Check(W <= 2, Format('S/H layer 16 bits = 8 bits within 2 levels (%d)', [W]));
    finally
      D2.Free;
    end;
  finally
    R.Free;
    D.Free;
  end;
end;

procedure TestShadowHighFormats;
var
  P, Q: TAdjustParams;
  B, Old: TBytes;
  I, Cut: Integer;
  S: string;
begin
  P := AdjustFilterDefaults(ShFilterName);
  Check(ShEqual(P.ShX, ShDefaults) and (P.FilterParams[0] = 35), 'S/H layer defaults: Photoshop''s');
  P.ShX.HiTone := 70;
  P.ShX.WhiteClip := 2.5;
  P.FilterParams[1] := 40;
  B := AdjustParamsToBytes(P);
  Check(HasTag(B, 'SHX1'), '.fxp: SHX1 extension written');
  Check(AdjustParamsFromBytes(B, 0, Length(B), Q) and AdjustParamsEqual(P, Q) and (Q.ShX.HiTone = 70) and
    (Q.ShX.WhiteClip = 2.5), '.fxp: the ten settings round-trip');
  Cut := -1;
  for I := 0 to Length(B) - 4 do
    if (B[I] = Ord('S')) and (B[I + 1] = Ord('H')) and (B[I + 2] = Ord('X')) and (B[I + 3] = Ord('1')) then Cut := I;
  Old := Copy(B, 0, Cut);
  Check((Cut > 0) and AdjustParamsFromBytes(Old, 0, Length(Old), Q) and (Q.ShX.HiAmount = 40) and
    (Q.ShX.HiTone = 50), '.fxp: an older payload reads its three values, the rest default');
  S := AdjustParamsToJson(P);
  Q := AdjustParamsFromJson(S);
  Check(AdjustParamsEqual(P, Q) and (Pos('"shadows_highlights"', S) > 0), 'JSON: S/H layer round-trips');
  Check(JsonFails('{"kind":"filter","filter":"Shadows/Highlights","shadows_highlights":{"midtone":200}}'),
    'JSON: S/H midtone 200 refused');
  Check(JsonFails('{"kind":"filter","filter":"Shadows/Highlights","shadows_highlights":{"glow":1}}'),
    'JSON: S/H unknown key refused');
  Check(JsonFails('{"kind":"filter","filter":"Gaussian Blur","shadows_highlights":{"midtone":2}}'),
    'JSON: shadows_highlights on another filter refused');
  P := AdjustParamsFromJson('{"kind":"filter","filter":"Shadows/Highlights","params":{"shadows":10}}');
  Check((P.ShX.ShAmount = 10) and (P.FilterParams[0] = 10), 'JSON: "params" keeps ShX in step');
  P := AdjustParamsFromJson('{"kind":"filter","filter":"Shadows/Highlights","shadows_highlights":{"shadow_amount":15}}');
  Check((P.ShX.ShAmount = 15) and (P.FilterParams[0] = 15), 'JSON: "shadows_highlights" keeps the params in step');
end;

(* ====================================================================== *)
(* Exposure                                                                *)
(* ====================================================================== *)

procedure W16(S: TStream; V: Integer);
var
  B: array[0..1] of Byte;
begin
  B[0] := (V shr 8) and $FF;
  B[1] := V and $FF;
  S.WriteBuffer(B, 2);
end;

procedure W32(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := (V shr 24) and $FF;
  B[1] := (V shr 16) and $FF;
  B[2] := (V shr 8) and $FF;
  B[3] := V and $FF;
  S.WriteBuffer(B, 4);
end;

procedure WF(S: TStream; V: Single);
var
  C: Cardinal;
begin
  Move(V, C, 4);
  W32(S, C);
end;

procedure WStr(S: TStream; const T: string);
var
  I: Integer;
  B: Byte;
begin
  for I := 1 to Length(T) do
  begin
    B := Ord(T[I]);
    S.WriteBuffer(B, 1);
  end;
end;

(* a 2 x 2 32-bit RGB PSD: one Exposure layer (expA) over the composite *)
function Make32BitPsd(Exposure, Offset, Gamma: Single): TMemoryStream;
var
  L, Info: TMemoryStream;
  I, C: Integer;
begin
  Result := TMemoryStream.Create;
  Info := TMemoryStream.Create;
  L := TMemoryStream.Create;
  try
    (* the layer record *)
    W16(Info, 1);
    W32(Info, 0); W32(Info, 0); W32(Info, 0); W32(Info, 0);
    W16(Info, 0);                       (* no channels *)
    WStr(Info, '8BIMnorm');
    Info.WriteBuffer(PAnsiChar(#255#0#0#0)^, 4); (* opacity, clipping, flags, filler *)
    W32(Info, 4 + 4 + 4 + 12 + 14 + 2);  (* extra data *)
    W32(Info, 0);                       (* mask *)
    W32(Info, 0);                       (* blending ranges *)
    Info.WriteBuffer(PAnsiChar(#0#0#0#0)^, 4); (* empty name, padded *)
    WStr(Info, '8BIMexpA');
    W32(Info, 16);
    W16(Info, 1);
    WF(Info, Exposure);
    WF(Info, Offset);
    WF(Info, Gamma);
    W16(Info, 0);
    if Info.Size mod 2 = 1 then Info.WriteBuffer(PAnsiChar(#0)^, 1);
    W32(L, Info.Size);
    L.CopyFrom(Info, 0);
    W32(L, 0);                          (* global mask *)
    (* header *)
    WStr(Result, '8BPS');
    W16(Result, 1);
    Result.WriteBuffer(PAnsiChar(#0#0#0#0#0#0)^, 6);
    W16(Result, 3);
    W32(Result, 2);
    W32(Result, 2);
    W16(Result, 32);
    W16(Result, 3);
    W32(Result, 0);
    W32(Result, 0);
    W32(Result, L.Size);
    Result.CopyFrom(L, 0);
    (* the composite: raw linear floats *)
    W16(Result, 0);
    for C := 0 to 2 do
      for I := 0 to 3 do WF(Result, 0.25);
    Result.Position := 0;
  finally
    Info.Free;
    L.Free;
  end;
end;

procedure TestExposure;
var
  P, Q: TAdjustParams;
  B: TBytes;
  D: TImgDocument;
  A: TAdjustmentObject;
  F: TMemoryStream;
  R16: TRaster16;
  R8: TRaster;
  I, K: Integer;
  V: Double;
  L1, L2: TStringList;
  Fn: string;
  Ok: Boolean;
begin
  (* the maths *)
  Check(Abs(ExposureMap(0.25, 1, 0, 1, True) - 0.5) < 1E-9, 'exposure 32-bit: +1 stop doubles the linear value');
  Check(Abs(ExposureMap(0.25, 0, 0.1, 1, True) - 0.35) < 1E-9, 'exposure 32-bit: the offset adds in linear light');
  Check(Abs(ExposureMap(0.25, 0, 0, 2, True) - 0.5) < 1E-9, 'exposure 32-bit: gamma 2 is a square root');
  Check(Abs(ExposureMap(0.2, -1, 0.05, 1.5, True) - Power(0.2 * 0.5 + 0.05, 1 / 1.5)) < 1E-6,
    'exposure 32-bit: (v 2^E + O) ^ (1 / G)');
  Check((ExposureMap(0.1, 0, -0.2, 1, True) = 0) and (ExposureMap(0.9, 2, 0, 1, True) = 1),
    'exposure 32-bit: clipped to 0..1');
  V := ExposureMap(0.5, 1, 0, 1, False);
  Check(Abs(V - Power(Power(0.5, 2.2) * 2, 1 / 2.2)) < 1E-9, 'exposure 8 / 16-bit: unchanged formula');
  (* the layer *)
  P := AdjustDefaults(akExposure);
  P.Exposure := 1;
  P.ExpLinear := True;
  D := Doc8(P, A);
  R8 := TRaster.Create(0, 0);
  try
    D[0].Raster.Clear(Px(64, 128, 200));
    D.Composite(R8, False);
    Check(Near(R8[0, 0], Px(128, 255, 255), 1), 'exposure 32-bit layer (8 bits): +1 stop on the values ' + PxStr(R8[0, 0]));
    HiSetDocumentDepth(D, 16);
    R16 := TRaster16.Create(0, 0);
    try
      HiLayersRender(D, R16, IntRect(0, 0, 64, 8));
      Check(Abs(R16.PixelPtr(0, 0)^.R - 64 * 257 * 2) <= 2, 'exposure 32-bit layer (16 bits): +1 stop doubles');
      (* the cache follows the linear flag *)
      P.ExpLinear := False;
      AdjustmentAt(D, 1).Params := P;
      HiLayersRender(D, R16, IntRect(0, 0, 64, 8));
      Check(Abs(R16.PixelPtr(0, 0)^.R - Round(65535 * ExposureMap(64 / 255, 1, 0, 1, False))) <= 2,
        '16-bit cache: the linear flag is in the table key');
    finally
      R16.Free;
    end;
  finally
    R8.Free;
    D.Free;
  end;
  (* JSON and .fxp *)
  P := AdjustParamsFromJson('{"kind":"exposure","exposure":0.5,"linear":true}');
  Check(P.ExpLinear and AdjustParamsEqual(P, AdjustParamsFromJson(AdjustParamsToJson(P))), 'JSON: "linear" round-trips');
  Check(JsonFails('{"kind":"exposure","linear":2}'), 'JSON: "linear" must be a bool');
  B := AdjustParamsToBytes(P);
  Check(HasTag(B, 'EXPL') and AdjustParamsFromBytes(B, 0, Length(B), Q) and Q.ExpLinear, '.fxp: EXPL round-trips');
  P.ExpLinear := False;
  B := AdjustParamsToBytes(P);
  Check(not HasTag(B, 'EXPL') and AdjustParamsFromBytes(B, 0, Length(B), Q) and not Q.ExpLinear,
    '.fxp: no EXPL for 8 / 16-bit exposure (the old payload)');
  (* a 32-bit PSD opens with linear exposure; its block is written back unchanged *)
  F := Make32BitPsd(0.75, 0.02, 1.25);
  L1 := TStringList.Create;
  L2 := TStringList.Create;
  D := nil;
  try
    KeyBlocks(StreamBytes(F), 'expA', L1);
    F.Position := 0;
    D := LoadPsdFromStream(F);
    Ok := False;
    for I := 0 to D.Count - 1 do
      if (D[I] is TAdjustmentObject) and (TAdjustmentObject(D[I]).Kind = akExposure) then
        Ok := TAdjustmentObject(D[I]).Params.ExpLinear and (Abs(TAdjustmentObject(D[I]).Params.Exposure - 0.75) < 1E-6);
    Check(Ok, 'PSD: an Exposure layer of a 32-bit file is linear');
    F.Clear;
    SavePsdToStream(D, F);
    KeyBlocks(StreamBytes(F), 'expA', L2);
    Check((L1.Count = 1) and (L1.Text = L2.Text), 'PSD: the 32-bit exposure block is written back byte for byte');
    FreeAndNil(D);
    (* the corpus' 8-bit exposure files stay non-linear and unchanged *)
    if CorpusDir <> '' then
      for K := 0 to 1 do
      begin
        if K = 0 then Fn := 'adjustments' + PathDelim + 'exposure_rgb.psd' else Fn := 'layers' + PathDelim + 'exposure.psd';
        Fn := IncludeTrailingPathDelimiter(CorpusDir) + Fn;
        if not FileExists(Fn) then Continue;
        F.Clear;
        F.LoadFromFile(Fn);
        KeyBlocks(StreamBytes(F), 'expA', L1);
        F.Position := 0;
        D := LoadPsdFromStream(F);
        Ok := True;
        for I := 0 to D.Count - 1 do
          if (D[I] is TAdjustmentObject) and TAdjustmentObject(D[I]).Params.ExpLinear then Ok := False;
        F.Clear;
        SavePsdToStream(D, F);
        FreeAndNil(D);
        KeyBlocks(StreamBytes(F), 'expA', L2);
        Check(Ok and (L1.Count > 0) and (L1.Text = L2.Text), 'PSD corpus ' + ExtractFileName(Fn) +
          ': 8-bit exposure, blocks kept');
      end;
  finally
    D.Free;
    F.Free;
    L1.Free;
    L2.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestGradient;
  TestNoise;
  TestGradLayer;
  TestGradJson;
  TestGradFxp;
  TestGradPsd;
  TestShadowHigh;
  TestShadowHigh16;
  TestShadowHighCmd;
  TestShadowHighFormats;
  TestExposure;
  WriteLn(Format('TestAdjustMore2: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
