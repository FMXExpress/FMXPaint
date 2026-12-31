program TestPat13;

(*
  FMXPaint - noise gradients, Smooth gradients' turning stops and hard
  edges, Classic Catmull-Rom tangents and the half-covered box of an
  effect's gradient (pat13 workstream). Synthetic checks; the few numbers
  measured on Photoshop files are kept here as numbers, the files are not:
  - NoiseGradientTable (ImgNoiseGrad): Photoshop's ramps at seven
    locations for RGB seeds 9052369 / 1 / 2126732 at several roughnesses,
    Restrict Colors, ranges, HSB and Add Transparency, within one level
    (the values PhotoSplice published from its Photoshop renders); seed 0
    is grey and starts at 127; Restrict keeps every colour within 127.5 of
    mid grey; a Lab ramp stays in range;
  - FxGradientTable with a noise gradient reads the ramp entry by entry;
  - Smooth: red / green / blue at 0, 50, 100 % (psd-tools corpus
    effects/gradient-overlay-smooth "three-colors", 257 px) and 40 / 120 |
    220 / 240 with a hard edge at 50 % ("hard-edge"): Photoshop's pixels
    at a few places within 3 levels;
  - Classic: three greys 24 / 95 / 241 at 100 % smoothness give 50.0 and
    172.4 half way along each segment (psd-tools corpus
    colormodes/4x4_16bit_grayscale: 50.01 and 172.39 from 23.85 / 94.54 /
    241.42); a turning stop rests (tangent 0); two stops stay the old
    smoothstep bend;
  - FxHalfBounds: the box of the pixels at least half covered;
  - the noise settings survive the effect's JSON and a PSD round trip, and
    the PSD reasons no longer name noise or Smooth gradients.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayerFx, ImgFxStroke, ImgFxGlow, ImgNoiseGrad, ImgPsd, ImgPsdLayers;

var
  NPass, NFail: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(NPass)
  else
  begin
    Inc(NFail);
    WriteLn('FAIL ', Msg);
  end;
end;

procedure Near(A, B, Tol: Double; const Msg: string);
begin
  Check(Abs(A - B) <= Tol, Format('%s: %.4f, expected %.4f', [Msg, A, B]));
end;

type
  TLevels = array[0..6, 0..2] of Integer;

const
  At: array[0..6] of Integer = (0, 300, 1000, 2047, 3000, 4000, 4095);

function Range(A, B, C, D: Double): TNoiseRange;
begin
  Result[0] := A;
  Result[1] := B;
  Result[2] := C;
  Result[3] := D;
end;

procedure CheckRamp(Seed: Cardinal; Rough: Double; Model: Integer; Restrict: Boolean;
  const MinC, MaxC: TNoiseRange; const Want: TLevels; const Msg: string);
var
  T: TNoiseTable;
  I, C, Worst: Integer;
begin
  NoiseGradientTable(Seed, Rough, Model, Restrict, False, MinC, MaxC, T);
  Worst := 0;
  for I := 0 to 6 do
    for C := 0 to 2 do
      Worst := Max(Worst, Abs(Round(T[At[I] * 4 + C] * 255) - Want[I, C]));
  Check(Worst <= 1, Format('noise %s: within one level of Photoshop (worst %d)', [Msg, Worst]));
end;

procedure TestNoise;
const
  R1: TLevels = ((196, 139, 255), (194, 81, 255), (255, 147, 196), (255, 248, 170), (248, 189, 114), (59, 255, 137), (69, 255, 127));
  R2: TLevels = ((0, 0, 76), (102, 0, 0), (0, 107, 117), (0, 27, 0), (119, 0, 255), (0, 107, 255), (0, 97, 255));
  R3: TLevels = ((199, 92, 255), (202, 101, 255), (208, 125, 231), (201, 155, 199), (185, 169, 173), (149, 187, 157), (147, 188, 155));
  R4: TLevels = ((91, 227, 255), (11, 191, 255), (0, 235, 255), (0, 68, 195), (20, 81, 106), (114, 86, 140), (123, 117, 74));
  R5: TLevels = ((167, 134, 249), (170, 98, 244), (244, 141, 178), (221, 210, 157), (240, 185, 115), (72, 242, 135), (82, 247, 127));
  R6: TLevels = ((162, 133, 191), (161, 104, 191), (191, 137, 162), (191, 188, 149), (188, 158, 121), (93, 191, 132), (98, 191, 127));
  R7: TLevels = ((202, 116, 255), (219, 174, 255), (196, 84, 84), (170, 5, 5), (114, 29, 44), (84, 137, 0), (48, 127, 0));
  WantA: array[0..6] of Integer = (255, 243, 149, 171, 0, 5, 11);
var
  Lo, Hi: TNoiseRange;
  T: TNoiseTable;
  I, Worst: Integer;
  Ok: Boolean;
  D, Len: Double;
  G: TFxGradient;
  F: TFxSingleArray;
begin
  Lo := Range(0, 0, 0, 0);
  Hi := Range(1, 1, 1, 1);
  CheckRamp(9052369, 0.5, NoiseModelRGB, False, Lo, Hi, R1, 'RGB 9052369 50 %');
  CheckRamp(1, 1, NoiseModelRGB, False, Lo, Hi, R2, 'RGB 1 100 %');
  CheckRamp(9052369, 0, NoiseModelRGB, False, Lo, Hi, R3, 'RGB 9052369 0 %');
  CheckRamp(2126732, 0.5, NoiseModelRGB, False, Lo, Hi, R4, 'RGB 2126732 50 %');
  CheckRamp(9052369, 0.5, NoiseModelRGB, True, Lo, Hi, R5, 'restricted');
  CheckRamp(9052369, 0.5, NoiseModelRGB, False, Range(0.25, 0.25, 0.25, 0), Range(0.75, 0.75, 0.75, 1), R6, 'ranges 25..75 %');
  CheckRamp(9052369, 0.5, NoiseModelHSB, False, Lo, Hi, R7, 'HSB');
  (* Add Transparency: the fourth channel *)
  NoiseGradientTable(9052369, 0.5, NoiseModelRGB, False, True, Lo, Range(0, 0, 0, 1), T);
  Worst := 0;
  for I := 0 to 6 do Worst := Max(Worst, Abs(Round(T[At[I] * 4 + 3] * 255) - WantA[I]));
  Check(Worst <= 1, Format('noise transparency within one level (worst %d)', [Worst]));
  (* seed 0: grey, from 127 *)
  NoiseGradientTable(0, 0.5, NoiseModelRGB, False, False, Lo, Hi, T);
  Check(Round(T[0] * 255) = 127, 'seed 0 starts at 127');
  Check(Round(T[4 * 4] * 255) = 171, 'seed 0 entry 4 is 171');
  Ok := True;
  for I := 0 to NoiseEntries - 1 do
    if (T[I * 4] <> T[I * 4 + 1]) or (T[I * 4 + 1] <> T[I * 4 + 2]) then Ok := False;
  Check(Ok, 'seed 0 is grey');
  (* Restrict keeps colours near mid grey *)
  NoiseGradientTable(632413682, 1, NoiseModelRGB, True, True, Lo, Hi, T);
  Ok := True;
  for I := 0 to NoiseEntries - 1 do
  begin
    Len := 0;
    D := T[I * 4] * 255 - 127.5; Len := Len + D * D;
    D := T[I * 4 + 1] * 255 - 127.5; Len := Len + D * D;
    D := T[I * 4 + 2] * 255 - 127.5; Len := Len + D * D;
    if Sqrt(Len) > 128.5 then Ok := False;
  end;
  Check(Ok, 'Restrict Colors stays within 127.5 of mid grey');
  NoiseGradientTable(632413682, 3000 / 4096, NoiseModelLab, False, False, Lo, Hi, T);
  Ok := True;
  for I := 0 to High(T) do
    if not ((T[I] >= 0) and (T[I] <= 1)) then Ok := False;
  Check(Ok, 'a Lab ramp stays in range');
  (* the layer effects' table reads the ramp entry by entry *)
  G := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  G.Noise := True;
  G.NSeed := 2126732;
  G.NRough := 0.5;
  FxGradientTable(G, 'Gcls', 4096, F);
  Worst := 0;
  for I := 0 to 6 do
    Worst := Max(Worst, Abs(Round(F[At[I] * 4 + 1] * 255) - R4[I, 1]));
  Check(Worst <= 1, Format('FxGradientTable reads the noise ramp (worst %d)', [Worst]));
  Near(F[3], 1, 0, 'no transparency: opaque');
end;

function Stop(Loc: Integer; R, G, B: Byte): TFxGradStop;
begin
  Result.Loc := Loc;
  Result.Mid := 50;
  Result.Color := MakePixel(R, G, B);
end;

procedure LevelAt(const F: TFxSingleArray; Px: Integer; C, Want, Tol: Integer; const Msg: string);
var
  K: Integer;
begin
  K := Round(Px / 257 * 4096);
  Check(Abs(Round(F[K * 4 + C] * 255) - Want) <= Tol,
    Format('%s at %d: %d, Photoshop %d', [Msg, Px, Round(F[K * 4 + C] * 255), Want]));
end;

procedure TestSmooth;
var
  G: TFxGradient;
  F: TFxSingleArray;
begin
  G := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  SetLength(G.Stops, 3);
  G.Stops[0] := Stop(0, 255, 0, 0);
  G.Stops[1] := Stop(2048, 0, 255, 0);
  G.Stops[2] := Stop(4096, 0, 0, 255);
  FxGradientTable(G, 'Smoo', 4096, F);
  (* Photoshop: x 104 (132, 236, 0), 112 (103, 246, 0), 120 (67, 253, 0) *)
  LevelAt(F, 104, 0, 132, 2, 'three colours, red');
  LevelAt(F, 112, 0, 103, 2, 'three colours, red');
  LevelAt(F, 120, 0, 67, 2, 'three colours, red');
  LevelAt(F, 120, 1, 253, 2, 'three colours, green');
  LevelAt(F, 180, 2, 173, 2, 'three colours, blue');
  G.Stops := nil;
  SetLength(G.Stops, 4);
  G.Stops[0] := Stop(0, 40, 40, 40);
  G.Stops[1] := Stop(2048, 120, 120, 120);
  G.Stops[2] := Stop(2048, 220, 220, 220);
  G.Stops[3] := Stop(4096, 240, 240, 240);
  FxGradientTable(G, 'Smoo', 4096, F);
  (* Photoshop holds near the middle before the edge, 230 after it *)
  LevelAt(F, 64, 0, 78, 3, 'hard edge');
  LevelAt(F, 96, 0, 78, 3, 'hard edge');
  LevelAt(F, 112, 0, 78, 3, 'hard edge');
  LevelAt(F, 140, 0, 230, 3, 'hard edge');
  LevelAt(F, 176, 0, 230, 3, 'hard edge');
  LevelAt(F, 228, 0, 236, 3, 'hard edge');
end;

procedure TestClassic;
var
  G: TFxGradient;
  F: TFxSingleArray;
begin
  G := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  SetLength(G.Stops, 3);
  G.Stops[0] := Stop(0, 24, 24, 24);
  G.Stops[1] := Stop(2048, 95, 95, 95);
  G.Stops[2] := Stop(4096, 241, 241, 241);
  FxGradientTable(G, 'Gcls', 4096, F);
  Near(F[1024 * 4] * 255, 50.375, 0.01, 'Classic, first half way');
  Near(F[3072 * 4] * 255, 172.4375, 0.01, 'Classic, second half way');
  Near(F[1024 * 4] * 255, 50.01, 0.5, 'Classic vs Photoshop (greyscale file)');
  Near(F[3072 * 4] * 255, 172.39, 0.5, 'Classic vs Photoshop (greyscale file)');
  (* a stop the colour turns back at: the curve rests there *)
  Near(FxClassicValue(0, 100, 0, -100, 0.95, 1), 100 * (3 * 0.9025 - 2 * 0.857375) +
    50 * (0.857375 - 2 * 0.9025 + 0.95), 1e-9, 'turning stop: tangent 0');
  (* two stops: the old smoothstep bend, (1 - k) u + k smoothstep u, k = s / 2 *)
  Near(FxClassicValue(0, 1, 0, 0, 0.3, 0.6), 0.7 * 0.3 + 0.3 * (0.09 * (3 - 0.6)), 1e-9, 'two stops: smoothstep bend');
  Near(FxClassicValue(10, 20, 30, -50, 0.5, 0), 15, 1e-9, 'smoothness 0: linear');
  Near(FxClassicValue(0, 10, 100, 0, 0.5, 1), 10, 1e-9, 'clamped to the segment (11.25 unclamped)');
end;

procedure TestHalfBounds;
var
  S: TFxSingleArray;
  R: TIntRect;
  X, Y: Integer;
begin
  SetLength(S, 10 * 8);
  for Y := 0 to 7 do
    for X := 0 to 9 do
      S[Y * 10 + X] := 0;
  for Y := 2 to 5 do
    for X := 1 to 8 do
      S[Y * 10 + X] := 1;
  for X := 1 to 8 do
  begin
    S[1 * 10 + X] := 0.4;
    S[6 * 10 + X] := 0.5;
  end;
  S[3 * 10 + 9] := 0.2;
  R := FxHalfBounds(S, IntRect(100, 50, 110, 58), IntRect(0, 0, 0, 0));
  Check((R.Left = 101) and (R.Top = 52) and (R.Right = 109) and (R.Bottom = 57),
    Format('half-covered box %d,%d,%d,%d', [R.Left, R.Top, R.Right, R.Bottom]));
  for X := 0 to High(S) do S[X] := 0.3;
  R := FxHalfBounds(S, IntRect(100, 50, 110, 58), IntRect(1, 2, 3, 4));
  Check((R.Left = 1) and (R.Bottom = 4), 'nothing half covered: the default box');
end;

function NoiseFx(O: TImgObject): TLayerEffect;
begin
  Result := EnsureObjFx(O).AddNew(fxStroke);
  Result.FillType := 1;
  Result.Size := 3;
  Result.Gradient.Noise := True;
  Result.Gradient.NSeed := 2126732;
  Result.Gradient.NRough := 0.75;
  Result.Gradient.NModel := NoiseModelHSB;
  Result.Gradient.NRestrict := True;
  Result.Gradient.NTransp := True;
  Result.Gradient.NMin := Range(0.1, 0.2, 0.3, 0.4);
  Result.Gradient.NMax := Range(0.9, 0.8, 0.7, 0.6);
end;

procedure CheckNoise(const G: TFxGradient; const Msg: string);
begin
  Check(G.Noise and (G.NSeed = 2126732) and (Abs(G.NRough - 0.75) < 1e-6) and (G.NModel = NoiseModelHSB) and
    G.NRestrict and G.NTransp, Msg + ': settings kept');
  Check((Abs(G.NMin[1] - 0.2) < 1e-6) and (Abs(G.NMax[3] - 0.6) < 1e-6), Msg + ': ranges kept');
end;

procedure TestRoundTrips;
var
  D, B: TImgDocument;
  O: TImgObject;
  E, E2: TLayerEffect;
  S: TMemoryStream;
  I: Integer;
  Found: Boolean;
begin
  D := TImgDocument.Create(64, 64, MakePixel(255, 255, 255));
  S := TMemoryStream.Create;
  try
    O := TImgObject.Create('noisy', 40, 40);
    O.Left := 10;
    O.Top := 10;
    O.Raster.Clear(MakePixel(200, 100, 50, 255));
    D.AddObject(O);
    E := NoiseFx(O);
    E2 := FxEffectFromJsonText(FxEffectToJsonText(E));
    try
      CheckNoise(E2.Gradient, 'JSON');
    finally
      E2.Free;
    end;
    E := EnsureObjFx(O).AddNew(fxGradientOverlay);
    E.FillType := 1;
    E.Method := 'Smoo';
    SavePsdToStream(D, S);
    S.Position := 0;
    B := LoadPsdFromStream(S);
    try
      Check(Pos('noise gradients', PsdLastReasons) = 0, 'PSD: noise gradients not a reason');
      Check(Pos('Smooth gradients', PsdLastReasons) = 0, 'PSD: Smooth gradients not a reason');
      Found := False;
      for I := 0 to B.Count - 1 do
        if (ObjFx(B[I]) <> nil) then
        begin
          E := ObjFx(B[I]).FirstOf(fxStroke);
          if E <> nil then
          begin
            Found := True;
            CheckNoise(E.Gradient, 'PSD');
          end;
        end;
      Check(Found, 'PSD: the stroke is kept');
    finally
      B.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

(* gradient glows: the alpha is held to Ramp * strength (ImgFxGlow) *)
procedure TestGlowRamp;
var
  G: TFxGradient;
  Cov, Raw, Col: TFxSingleArray;
  I: Integer;
begin
  G := FxGradientDefault(MakePixel(255, 0, 0), MakePixel(0, 0, 255));
  SetLength(Cov, 5);
  SetLength(Raw, 5);
  for I := 0 to 4 do
  begin
    Cov[I] := I * 0.1;
    Raw[I] := 1;
  end;
  FxGlowGradientMap(G, Cov, Raw, 5, 1, 0, 0, Col, 4);
  Near(Cov[0], 0, 1e-6, 'glow ramp: no strength, no glow');
  Near(Cov[1], 0.4, 1e-6, 'glow ramp: 4 x 0.1');
  Near(Cov[2], 0.8, 1e-6, 'glow ramp: 4 x 0.2');
  Near(Cov[3], 1, 1e-6, 'glow ramp: held to the opacity');
  Check(Col[2 * 3 + 2] > Col[2 * 3], 'glow ramp: the colour still at t = 1 - c (bluer than red)');
end;

begin
  NPass := 0;
  NFail := 0;
  try
    TestNoise;
    TestSmooth;
    TestClassic;
    TestHalfBounds;
    TestRoundTrips;
    TestGlowRamp;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPat13: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
