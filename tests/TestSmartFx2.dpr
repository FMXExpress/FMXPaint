program TestSmartFx2;

(*
  FMXPaint - tests for the smartfx2 workstream (ImgSmartFx2 and the filter
  masks written to PSD by ImgSmartObj):

  * Camera Raw Filter: the descriptor as Photoshop's ScriptListener logs
    it (every key at its default draws nothing), XMP crs: settings, key
    and XMP precedence, descriptor and byte round trips, and the sanity of
    each setting (direction and where it acts: exposure doubles linear
    light, temperature warms, contrast spreads, saturation -100 is grey,
    curves, HSL bands, clarity, dehaze, noise reduction, sharpening,
    vignette, transform, grey).
  * Lens Correction: identity, distortion, scale, angle, perspective,
    vignette, fringes, edges, the key spellings read and kept.
  * Liquify: the mesh layouts (raw f32, run-length coded) decode, a
    uniform displacement moves the picture, an unreadable mesh (version
    4) is kept with its reason; through a descriptor and a smart object.
  * Adaptive Wide Angle, Vanishing Point, Shake Reduction: kept, with
    their reasons in the import message.
  * PSD: a smart object with Camera Raw / Lens Correction comes back with
    its settings and live; the filter mask is written to 'FEid' with
    filterMaskEnable, read back, kept unchanged on an unchanged save,
    rewritten after an edit (no stale data), dropped when deleted;
    duplicates get their own ids; 16-bit; a file for psd-tools
    (FMX_TEST_OUT/smartfx2_mask.psd, checked by TestSmartFx2_xcheck.py).
  * .fxp and the macro command keep Camera Raw's whole setting.

  NOTE: no Photoshop file with these filters was available. The tests
  check parsing and that the drawing goes the right way, not that it
  equals Photoshop's pixels.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPng, ImgPsd, ImgPsdLayers, ImgLayers, ImgHiBit,
  ImgFilters, ImgTransform, ImgWarp, ImgMacro, ImgPsdDesc, ImgSmartObj, ImgSmartFx, ImgSmartFx2;

var
  Passed, Failed: Integer;
  Seed: Cardinal = 4242;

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
      Result[X, Y] := MakePixel(Clamp255((X * 255) div Max(1, W - 1) + Rnd(30) - 15),
        Clamp255((Y * 255) div Max(1, H - 1) + Rnd(30) - 15),
        Clamp255(128 + Round(90 * Sin((X + Y) / 4)) + Rnd(20)), 255);
end;

function Solid(W, H: Integer; R, G, B: Byte): TRaster;
begin
  Result := TRaster.Create(W, H, MakePixel(R, G, B, 255));
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(A.PixelPtr(0, 0), B.PixelPtr(0, 0), A.Width * A.Height * 4));
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
  P, Q: PPixel;
begin
  Result := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(999);
  if A.Width * A.Height = 0 then Exit;
  P := A.PixelPtr(0, 0);
  Q := B.PixelPtr(0, 0);
  for I := 0 to A.Width * A.Height - 1 do
  begin
    Result := Max(Result, Max(Abs(P^.R - Q^.R), Max(Abs(P^.G - Q^.G), Max(Abs(P^.B - Q^.B), Abs(P^.A - Q^.A)))));
    Inc(P);
    Inc(Q);
  end;
end;

function Lum(const P: TPixel): Double;
begin
  Result := 0.2126 * P.R + 0.7152 * P.G + 0.0722 * P.B;
end;

function FindBytes(const D: TBytes; const S: AnsiString; From: Integer): Integer;
var
  I, J: Integer;
  Ok: Boolean;
begin
  Result := -1;
  for I := Max(0, From) to Length(D) - Length(S) do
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
end;

function PixD(const A, B: TPixel): Integer;
begin
  Result := Max(Max(Abs(A.R - B.R), Abs(A.G - B.G)), Max(Abs(A.B - B.B), Abs(A.A - B.A)));
end;

function StdDevLum(R: TRaster): Double;
var
  X, Y, N: Integer;
  S, S2, V: Double;
begin
  S := 0;
  S2 := 0;
  N := 0;
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
    begin
      V := Lum(R[X, Y]);
      S := S + V;
      S2 := S2 + V * V;
      Inc(N);
    end;
  Result := Sqrt(Max(0, S2 / N - Sqr(S / N)));
end;

(* the mean absolute difference between neighbours (noise / detail) *)
function Rough(R: TRaster): Double;
var
  X, Y, N: Integer;
begin
  Result := 0;
  N := 0;
  for Y := 0 to R.Height - 1 do
    for X := 1 to R.Width - 1 do
    begin
      Result := Result + Abs(Lum(R[X, Y]) - Lum(R[X - 1, Y]));
      Inc(N);
    end;
  Result := Result / Max(1, N);
end;

function ChromaNoise(R: TRaster): Double;
var
  X, Y, N: Integer;
  A, B: TPixel;
begin
  Result := 0;
  N := 0;
  for Y := 0 to R.Height - 1 do
    for X := 1 to R.Width - 1 do
    begin
      A := R[X, Y];
      B := R[X - 1, Y];
      Result := Result + Abs((A.R - A.G) - (B.R - B.G)) + Abs((A.B - A.G) - (B.B - B.G));
      Inc(N);
    end;
  Result := Result / Max(1, N);
end;

function CrsWith(K: Integer; V: Single): TCrsSettings;
begin
  Result := CrsDefaults;
  Result.V[K] := V;
end;

function CrsOn(R: TRaster; const S: TCrsSettings): TRaster;
begin
  Result := R.Clone;
  CrsApply(S, Result);
end;

function LongList(const Key: string; const A: array of Integer): TPsdDescNode;
var
  N: TPsdDescNode;
  I: Integer;
begin
  Result := TPsdDescNode.Create(Key, 'VlLs');
  for I := 0 to High(A) do
  begin
    N := TPsdDescNode.Create('', 'long');
    N.IntVal := A[I];
    Result.Add(N);
  end;
end;

(* the Camera Raw Filter descriptor as Photoshop's ScriptListener logs it
   (all at the defaults) *)
function AcrDesc: TPsdDescNode;
const
  Zero: array[0..62] of string = ('Strt', 'Shrp', 'LNR ', 'CNR ', 'VigA', 'BlkB', 'RHue', 'RSat', 'GHue',
    'GSat', 'BHue', 'BSat', 'Vibr', 'HA_R', 'HA_O', 'HA_Y', 'HA_G', 'HA_A', 'HA_B', 'HA_P', 'HA_M', 'SA_R',
    'SA_O', 'SA_Y', 'SA_G', 'SA_A', 'SA_B', 'SA_P', 'SA_M', 'LA_R', 'LA_O', 'LA_Y', 'LA_G', 'LA_A', 'LA_B',
    'LA_P', 'LA_M', 'STSH', 'STSS', 'STHH', 'STHS', 'STB ', 'PC_S', 'PC_D', 'PC_L', 'PC_H', 'ShpM', 'PCVA',
    'GRNA', 'LPEn', 'MDis', 'PerV', 'PerH', 'PerA', 'PerU', 'AuCA', 'Cr12', 'Hi12', 'Sh12', 'Wh12', 'Bk12',
    'Cl12', 'Dhze');
var
  I: Integer;
begin
  Result := TPsdDescNode.Create('Fltr', 'Objc');
  Result.ClassId := 'Adobe Camera Raw Filter';
  Result.SetStr('CMod', 'Filter');
  Result.SetEnum('Sett', 'Sett', 'Cst ');
  Result.SetEnum('WBal', 'WBal', 'AsSh');
  Result.SetInt('Temp', 0);
  Result.SetInt('Tint', 0);
  Result.SetBool('CtoG', False);
  for I := 0 to High(Zero) do Result.SetInt(Zero[I], 0);
  Result.SetInt('PC_1', 25);
  Result.SetInt('PC_2', 50);
  Result.SetInt('PC_3', 75);
  Result.SetDbl('ShpR', 1);
  Result.SetInt('ShpD', 25);
  Result.SetDbl('PerR', 0);
  Result.SetInt('PerS', 100);
  Result.SetDbl('PerX', 0);
  Result.SetDbl('PerY', 0);
  Result.SetDbl('Ex12', 0);
  Result.SetInt('DfPA', 0);
  Result.SetInt('DPHL', 30);
  Result.SetInt('DPHH', 70);
  Result.SetInt('TMMs', 0);
  Result.Add(LongList('Crv ', [0, 0, 255, 255]));
  Result.Add(LongList('CrvR', [0, 0, 255, 255]));
  Result.Add(LongList('CrvG', [0, 0, 255, 255]));
  Result.Add(LongList('CrvB', [0, 0, 255, 255]));
  Result.SetStr('CamP', 'Embedded');
  Result.SetInt('PrVe', 167772160);
  Result.SetStr('Rtch', '');
  Result.SetStr('Upri', '<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF><rdf:Description ' +
    'crs:UprightVersion="151388160" crs:UprightCenterMode="0"/></rdf:RDF></x:xmpmeta>');
  Result.SetStr('Look', '');
  Result.SetStr('Pset', '');
end;

function FilterItemFor(Fltr: TPsdDescNode; const Nm: string): TPsdDescNode;
begin
  Result := PsdDescNew('null');
  Result.SetBool('enab', True);
  Result.SetStr('Nm  ', Nm);
  Fltr.Key := 'Fltr';
  Result.Add(Fltr);
end;

function ParseItem(N: TPsdDescNode; out F: TSmartFilter): Boolean;
var
  B: TBytes;
begin
  B := PsdDescWrite(N);
  N.Free;
  Result := SmartFilterFromPsBytes(B, F);
end;

(* ---------------------------------------------------------------------- *)
(* Camera Raw                                                              *)
(* ---------------------------------------------------------------------- *)

procedure TestCameraRaw;
var
  Ph, G, T, U: TRaster;
  S, S2: TCrsSettings;
  N, Fl: TPsdDescNode;
  F: TSmartFilter;
  B: TBytes;
  I, Used: Integer;
  Ok: Boolean;
  P, Q: TPixel;
  X: string;
  D1, D2: Double;
begin
  Ph := MakePhoto(40, 30);
  try
    S := CrsDefaults;
    Check(CrsIsIdentity(S), 'Camera Raw: the defaults are the identity');
    T := CrsOn(Ph, S);
    Check(SameRaster(T, Ph), 'Camera Raw: the defaults leave every pixel unchanged');
    T.Free;
    (* the descriptor as Photoshop logs it *)
    N := AcrDesc;
    CrsFromDesc(N, S);
    Check(CrsIsIdentity(S), 'Camera Raw: the logged descriptor at its defaults reads as the identity');
    Check(ParseItem(FilterItemFor(N, 'Camera Raw Filter...'), F) and (F.FilterName = 'PS:Camera Raw Filter') and
      (F.Name = 'Camera Raw Filter'), 'Camera Raw: a filterFX item is drawn by FMXPaint');
    Check(SmartFilterParamCount(F) = CrsSliderCount, Format('Camera Raw: %d sliders', [CrsSliderCount]));
    (* exposure: +1 doubles linear light (sRGB 118 = 0.181 linear -> 0.362 = sRGB 161) *)
    G := Solid(8, 8, 118, 118, 118);
    try
      T := CrsOn(G, CrsWith(crExposure, 1));
      Check(Abs(T[3, 3].G - 161) <= 2, Format('Camera Raw: exposure +1 doubles linear light (118 -> %d)', [T[3, 3].G]));
      T.Free;
      T := CrsOn(G, CrsWith(crExposure, -1));
      Check(Abs(T[3, 3].G - 84) <= 2, Format('Camera Raw: exposure -1 halves it (118 -> %d)', [T[3, 3].G]));
      T.Free;
      T := CrsOn(G, CrsWith(crTemp, 50));
      P := T[3, 3];
      Check((P.R > 118) and (P.B < 118) and (Abs(Lum(P) - 118) < 4),
        Format('Camera Raw: temperature +50 warms grey, about the same luminance (%d %d %d)', [P.R, P.G, P.B]));
      T.Free;
      T := CrsOn(G, CrsWith(crTint, 50));
      P := T[3, 3];
      Check((P.G < P.R) and (P.G < P.B), Format('Camera Raw: tint +50 is magenta (%d %d %d)', [P.R, P.G, P.B]));
      T.Free;
      T := CrsOn(G, CrsWith(crSaturation, 100));
      Check(SameRaster(T, G), 'Camera Raw: saturation leaves grey alone');
      T.Free;
    finally
      G.Free;
    end;
    (* contrast *)
    G := TRaster.Create(3, 1);
    try
      G[0, 0] := MakePixel(60, 60, 60, 255);
      G[1, 0] := MakePixel(128, 128, 128, 255);
      G[2, 0] := MakePixel(200, 200, 200, 255);
      T := CrsOn(G, CrsWith(crContrast, 60));
      Check((T[0, 0].R < 60) and (T[2, 0].R > 200) and (Abs(T[1, 0].R - 128) <= 1),
        Format('Camera Raw: contrast +60 spreads the tones about the middle (%d %d %d)', [T[0, 0].R, T[1, 0].R, T[2, 0].R]));
      T.Free;
      T := CrsOn(G, CrsWith(crContrast, -60));
      Check((T[0, 0].R > 60) and (T[2, 0].R < 200), 'Camera Raw: contrast -60 narrows them');
      T.Free;
      T := CrsOn(G, CrsWith(crHighlights, -100));
      Check((T[2, 0].R < 200) and (Abs(T[0, 0].R - 60) < Abs(T[2, 0].R - 200)),
        Format('Camera Raw: highlights -100 darkens the bright tones most (%d %d)', [T[0, 0].R, T[2, 0].R]));
      T.Free;
      T := CrsOn(G, CrsWith(crShadows, 100));
      Check((T[0, 0].R > 60) and (Abs(T[0, 0].R - 60) > Abs(T[2, 0].R - 200)),
        Format('Camera Raw: shadows +100 lifts the dark tones most (%d %d)', [T[0, 0].R, T[2, 0].R]));
      T.Free;
      T := CrsOn(G, CrsWith(crWhites, 100));
      Check((T[2, 0].R > 200) and (T[0, 0].R - 60 <= 2), 'Camera Raw: whites +100 brightens the top end');
      T.Free;
      T := CrsOn(G, CrsWith(crBlacks, -100));
      Check((T[0, 0].R < 60) and (Abs(T[2, 0].R - 200) <= 2), 'Camera Raw: blacks -100 darkens the bottom end');
      T.Free;
      S := CrsDefaults;
      S.V[crParDarks] := 100;
      T := CrsOn(G, S);
      Check((T[0, 0].R > 60) and (Abs(T[2, 0].R - 200) < T[0, 0].R - 60), 'Camera Raw: parametric darks +100');
      T.Free;
      (* point curve as 'Crv ' writes it: (0,0) (128,170) (255,255) *)
      S := CrsDefaults;
      SetLength(S.Curve[0], 6);
      S.Curve[0][0] := 0; S.Curve[0][1] := 0; S.Curve[0][2] := 128; S.Curve[0][3] := 170;
      S.Curve[0][4] := 255; S.Curve[0][5] := 255;
      T := CrsOn(G, S);
      Check(Abs(T[1, 0].R - 170) <= 1, Format('Camera Raw: the point curve puts 128 at 170 (%d)', [T[1, 0].R]));
      T.Free;
      S := CrsDefaults;
      SetLength(S.Curve[3], 4);
      S.Curve[3][0] := 0; S.Curve[3][1] := 60; S.Curve[3][2] := 255; S.Curve[3][3] := 255;
      T := CrsOn(G, S);
      Check((T[0, 0].B > 60) and (T[0, 0].R = 60), 'Camera Raw: the blue curve changes blue only');
      T.Free;
      T := CrsOn(G, CrsWith(crGray, 1));
      Check(SameRaster(T, G), 'Camera Raw: grey stays grey under Convert to Grayscale');
      T.Free;
    finally
      G.Free;
    end;
    (* colour *)
    G := TRaster.Create(4, 1);
    try
      G[0, 0] := MakePixel(220, 40, 40, 255);   (* red *)
      G[1, 0] := MakePixel(40, 200, 40, 255);   (* green *)
      G[2, 0] := MakePixel(40, 60, 220, 255);   (* blue *)
      G[3, 0] := MakePixel(140, 128, 120, 255); (* a little colour *)
      T := CrsOn(G, CrsWith(crSaturation, -100));
      Ok := True;
      for I := 0 to 3 do
        if (Abs(T[I, 0].R - T[I, 0].G) > 1) or (Abs(T[I, 0].B - T[I, 0].G) > 1) then Ok := False;
      Check(Ok, 'Camera Raw: saturation -100 is grey');
      T.Free;
      T := CrsOn(G, CrsWith(crVibrance, 100));
      D1 := (T[3, 0].R - T[3, 0].B) / (140 - 120);
      D2 := (T[1, 0].G - T[1, 0].R) / (200 - 40);
      Check((D1 > D2) and (D1 > 1.2), Format('Camera Raw: vibrance boosts the dull colour more (%.2f vs %.2f)', [D1, D2]));
      T.Free;
      S := CrsDefaults;
      S.V[crLum0 + 5] := -100; (* blue luminance *)
      S.V[crSat0 + 3] := -100; (* green saturation *)
      T := CrsOn(G, S);
      Check((Lum(T[2, 0]) < Lum(G[2, 0]) - 5) and (MaxDiff(T, G) > 0) and (T[0, 0].R = 220) and (T[0, 0].G = 40),
        Format('Camera Raw: HSL blue luminance -100 darkens blue, red untouched (%.0f -> %.0f)', [Lum(G[2, 0]), Lum(T[2, 0])]));
      Check(Abs(T[1, 0].G - T[1, 0].R) < 20, 'Camera Raw: HSL green saturation -100 greys green');
      T.Free;
      S := CrsDefaults;
      S.V[crHue0] := 100; (* red towards orange / yellow *)
      T := CrsOn(G, S);
      Check((T[0, 0].G > 40 + 20) and (T[2, 0].B = G[2, 0].B), 'Camera Raw: HSL red hue +100 turns red to orange');
      T.Free;
      S := CrsDefaults;
      S.V[crSTHS] := 80;
      S.V[crSTHH] := 240;
      T := CrsOn(G, S);
      Check(T[3, 0].B > G[3, 0].B, 'Camera Raw: split toning (blue highlights) adds blue');
      T.Free;
    finally
      G.Free;
    end;
    (* local: clarity, texture, dehaze, noise reduction, sharpening *)
    T := CrsOn(Ph, CrsWith(crClarity, 100));
    Check(Rough(T) > Rough(Ph) * 1.02, Format('Camera Raw: clarity +100 raises local contrast (%.2f -> %.2f)', [Rough(Ph), Rough(T)]));
    T.Free;
    T := CrsOn(Ph, CrsWith(crTexture, -100));
    Check(Rough(T) < Rough(Ph), 'Camera Raw: texture -100 smooths detail');
    T.Free;
    G := Ph.Clone;
    try
      for I := 0 to G.Width * G.Height - 1 do
      begin
        P := G[I mod G.Width, I div G.Width];
        (* haze: everything pulled towards light grey *)
        G[I mod G.Width, I div G.Width] := MakePixel(P.R div 3 + 150, P.G div 3 + 150, P.B div 3 + 150, 255);
      end;
      T := CrsOn(G, CrsWith(crDehaze, 80));
      Check(StdDevLum(T) > StdDevLum(G) * 1.3, Format('Camera Raw: dehaze +80 restores contrast (%.1f -> %.1f)',
        [StdDevLum(G), StdDevLum(T)]));
      T.Free;
      T := CrsOn(G, CrsWith(crDehaze, -80));
      Check(StdDevLum(T) < StdDevLum(G), 'Camera Raw: dehaze -80 adds haze');
      T.Free;
    finally
      G.Free;
    end;
    G := Solid(40, 30, 128, 128, 128);
    try
      for I := 0 to G.Width * G.Height - 1 do
        G[I mod G.Width, I div G.Width] := MakePixel(Clamp255(128 + Rnd(60) - 30), Clamp255(128 + Rnd(60) - 30),
          Clamp255(128 + Rnd(60) - 30), 255);
      T := CrsOn(G, CrsWith(crColorNR, 100));
      Check(ChromaNoise(T) < ChromaNoise(G) * 0.7, Format('Camera Raw: colour noise reduction (%.1f -> %.1f)',
        [ChromaNoise(G), ChromaNoise(T)]));
      T.Free;
      T := CrsOn(G, CrsWith(crLumNR, 80));
      Check(Rough(T) < Rough(G) * 0.8, Format('Camera Raw: luminance noise reduction (%.1f -> %.1f)', [Rough(G), Rough(T)]));
      T.Free;
    finally
      G.Free;
    end;
    G := TRaster.Create(20, 10);
    try
      for I := 0 to 199 do
        if I mod 20 < 10 then G[I mod 20, I div 20] := MakePixel(90, 90, 90, 255)
        else G[I mod 20, I div 20] := MakePixel(160, 160, 160, 255);
      T := CrsOn(G, CrsWith(crSharpen, 100));
      Check((T[9, 5].R < 90) and (T[10, 5].R > 160) and (T[2, 5].R = 90),
        Format('Camera Raw: sharpening overshoots at the edge only (%d %d %d)', [T[9, 5].R, T[10, 5].R, T[2, 5].R]));
      T.Free;
      S := CrsWith(crSharpen, 100);
      S.V[crSharpMask] := 100;
      U := CrsOn(Ph, S);
      T := CrsOn(Ph, CrsWith(crSharpen, 100));
      Check(MaxDiff(U, Ph) <= MaxDiff(T, Ph), 'Camera Raw: edge masking holds sharpening back');
      T.Free;
      U.Free;
    finally
      G.Free;
    end;
    (* vignette *)
    G := Solid(40, 30, 150, 150, 150);
    try
      T := CrsOn(G, CrsWith(crVigAmount, -100));
      Check((T[0, 0].R < 110) and (T[20, 15].R = 150), Format('Camera Raw: post-crop vignette -100 darkens the corners (%d, centre %d)',
        [T[0, 0].R, T[20, 15].R]));
      T.Free;
      T := CrsOn(G, CrsWith(crLensVig, 100));
      Check((T[0, 0].R > 160) and (T[20, 15].R = 150), 'Camera Raw: lens vignetting +100 lightens the corners');
      T.Free;
      (* transform: scale 150 % keeps the centre, crops the edges *)
      U := MakePhoto(41, 31);
      T := CrsOn(U, CrsWith(crPerS, 150));
      Check((MaxDiff(T, U) > 0) and (Abs(T[20, 15].R - U[20, 15].R) <= 2), 'Camera Raw: transform scale keeps the centre');
      T.Free;
      T := CrsOn(U, CrsWith(crPerV, 50));
      Check((T[0, 0].A < 255) xor (T[0, 30].A < 255), 'Camera Raw: vertical perspective +50 tilts one end in');
      T.Free;
      U.Free;
    finally
      G.Free;
    end;
    (* XMP: attributes and elements; the keys win *)
    S := CrsDefaults;
    X := '<x:xmpmeta><rdf:RDF><rdf:Description crs:Exposure2012="+1.00" crs:Contrast2012="-25" ' +
      'crs:IncrementalTemperature="+12" crs:HueAdjustmentBlue="-30" crs:ConvertToGrayscale="True">' +
      '<crs:Clarity2012>40</crs:Clarity2012><crs:ToneCurvePV2012><rdf:Seq><rdf:li>0, 0</rdf:li>' +
      '<rdf:li>128, 150</rdf:li><rdf:li>255, 255</rdf:li></rdf:Seq></crs:ToneCurvePV2012>' +
      '</rdf:Description></rdf:RDF></x:xmpmeta>';
    CrsFromXmp(X, S);
    Check((S.V[crExposure] = 1) and (S.V[crContrast] = -25) and (S.V[crTemp] = 12) and (S.V[crHue0 + 5] = -30) and
      (S.V[crClarity] = 40) and (S.V[crGray] = 1) and (Length(S.Curve[0]) = 6) and (S.Curve[0][3] = 150),
      'Camera Raw: crs: settings read from XMP (attributes, elements, the tone curve)');
    N := TPsdDescNode.Create('Fltr', 'Objc');
    N.ClassId := 'Adobe Camera Raw Filter';
    N.SetStr('xmpS', X);
    N.SetInt('Cr12', 10);
    CrsFromDesc(N, S);
    Check((S.V[crExposure] = 1) and (S.V[crContrast] = 10), 'Camera Raw: XMP fills in, the descriptor keys win');
    (* writing: keys set, XMP attributes updated, unknown members kept *)
    N.SetInt('zzzz', 5);
    S.V[crExposure] := -0.5;
    S.V[crVibrance] := 33;
    S.V[crTexture] := 20;
    CrsToDesc(S, N);
    CrsFromDesc(N, S2);
    Ok := True;
    for I := 0 to CrsCount - 1 do
      if Abs(S.V[I] - S2.V[I]) > 1E-4 then Ok := False;
    for I := 0 to 3 do
      if Length(S2.Curve[I]) < 4 then Ok := False;
    Check(Ok and (S2.Curve[0][3] = 150), 'Camera Raw: written and read back, every setting the same');
    Check((N.GetInt('zzzz', 0) = 5) and (Pos('crs:Exposure2012="-0.50"', N.GetStr('xmpS', '')) > 0) and
      (N.GetInt('Vibr', 0) = 33) and (N.GetInt('CrTx', 0) = 20) and (N.Find('PCVH') = nil), (* smartui: CrTx is Photoshop's key *)
      'Camera Raw: unknown members kept, XMP updated, guessed keys only when set');
    N.Free;
    B := CrsToBytes(S);
    Ok := CrsFromBytes(B, S2);
    for I := 0 to CrsCount - 1 do
      if S.V[I] <> S2.V[I] then Ok := False;
    Check(Ok and (Length(S2.Curve[0]) = 6), 'Camera Raw: the whole setting as bytes and back');
    Check(not CrsFromBytes(nil, S2) and CrsIsIdentity(S2), 'Camera Raw: no bytes read as the defaults');
    (* every slider through the smart filter API *)
    Used := 0;
    for I := 0 to CrsSliderCount - 1 do
    begin
      SmartFilterNew('Camera Raw Filter', F);
      SmartFilterSetValue(F, I, CrsDefaults.V[I] + 20);
      if I = crExposure then SmartFilterSetValue(F, I, 0.7);
      T := Ph.Clone;
      SmartApplyFilter(F, T);
      if not SameRaster(T, Ph) then Inc(Used) else WriteLn('  no change: ', CrsName(I));
      T.Free;
    end;
    Check(Used = CrsSliderCount, Format('Camera Raw: each slider changes the picture (%d of %d)', [Used, CrsSliderCount]));
    (* the sliders override the setting kept in Data *)
    SmartFilterNew('Camera Raw Filter', F);
    S := CrsDefaults;
    S.V[crGray] := 1;
    S.V[crExposure] := 1;
    F.Data := CrsToBytes(S);
    SmartFilterSetValue(F, crExposure, 0);
    T := Ph.Clone;
    SmartApplyFilter(F, T);
    Q := T[5, 5];
    Check((Abs(Q.R - Q.G) <= 1) and (Abs(Q.B - Q.G) <= 1), 'Camera Raw: settings beyond the sliders come from Data');
    U := CrsOn(Ph, CrsWith(crGray, 1));
    Check(SameRaster(T, U), 'Camera Raw: the slider (exposure 0) overrides Data''s exposure');
    U.Free;
    T.Free;
  finally
    Ph.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Lens Correction                                                         *)
(* ---------------------------------------------------------------------- *)

function LensWith(K: Integer; V: Single): TFx2Values;
begin
  Result := LensDefaults;
  Result[K] := V;
end;

function LensOn(R: TRaster; const V: TFx2Values): TRaster;
begin
  Result := R.Clone;
  LensApply(V, Result);
end;

procedure TestLens;
var
  Ph, T, G: TRaster;
  V: TFx2Values;
  N: TPsdDescNode;
  F: TSmartFilter;
  X, Y: Integer;
  Ok: Boolean;
  D1, D2: Integer;
begin
  Ph := MakePhoto(41, 41);
  try
    T := LensOn(Ph, LensDefaults);
    Check(SameRaster(T, Ph), 'Lens Correction: the defaults change nothing');
    T.Free;
    T := LensOn(Ph, LensWith(lcDistort, 60));
    Check((MaxDiff(T, Ph) > 20) and (T[20, 20].R = Ph[20, 20].R) and (Abs(T[21, 20].R - Ph[21, 20].R) <= 3),
      'Lens Correction: distortion changes the edges, not the centre');
    (* +: barrel removed, the corners sample nearer the centre *)
    D1 := Abs(T[2, 20].R - Ph[2, 20].R);
    T.Free;
    Check(D1 > 0, 'Lens Correction: remove distortion moves the edge pixels');
    T := LensOn(Ph, LensWith(lcScale, 150));
    (* scale 150 %: output x = 20 + 6 samples x = 20 + 4 *)
    Check(Abs(T[26, 20].R - Ph[24, 20].R) <= 4, Format('Lens Correction: scale 150 %% magnifies about the centre (%d vs %d)',
      [T[26, 20].R, Ph[24, 20].R]));
    T.Free;
    T := LensOn(Ph, LensWith(lcAngle, 90));
    Ok := True;
    for Y := 5 to 35 do
      for X := 5 to 35 do
        if PixD(T[X, Y], Ph[Y, 40 - X]) > 2 then Ok := False;
    Check(Ok, 'Lens Correction: angle 90 turns the picture a quarter clockwise');
    T.Free;
    T := LensOn(Ph, LensWith(lcVert, -60));
    (* the top row's ends come from outside: empty *)
    Check((T[0, 0].A = 0) xor (T[0, 40].A = 0), 'Lens Correction: vertical perspective tilts one end in');
    T.Free;
    T := LensOn(Ph, LensWith(lcHoriz, 60));
    Check((T[0, 0].A = 0) xor (T[40, 0].A = 0), 'Lens Correction: horizontal perspective tilts one side in');
    T.Free;
    G := Solid(41, 41, 150, 150, 150);
    try
      T := LensOn(G, LensWith(lcVigAmount, -100));
      Check((T[0, 0].R < 140) and (T[20, 20].R = 150), 'Lens Correction: vignette -100 darkens the corners');
      T.Free;
      V := LensWith(lcVigAmount, -100);
      V[lcVigMid] := 90;
      T := LensOn(G, V);
      D2 := T[0, 0].R;
      T.Free;
      T := LensOn(G, LensWith(lcVigAmount, -100));
      Check((D2 > T[0, 0].R) or (T[5, 20].R < 150), 'Lens Correction: the midpoint moves the vignette out');
      T.Free;
    finally
      G.Free;
    end;
    T := LensOn(Ph, LensWith(lcCARed, 100));
    Ok := True;
    for Y := 0 to 40 do
      for X := 0 to 40 do
        if (T[X, Y].G <> Ph[X, Y].G) or (T[X, Y].B <> Ph[X, Y].B) then Ok := False;
    Check(Ok and (MaxDiff(T, Ph) > 0), 'Lens Correction: the red/cyan fringe moves red only');
    T.Free;
    T := LensOn(Ph, LensWith(lcScale, 80));
    Check(T[0, 0].A = 0, 'Lens Correction: scale 80 %, edges transparent');
    T.Free;
    V := LensWith(lcScale, 80);
    V[lcEdge] := 1;
    T := LensOn(Ph, V);
    Check(T[0, 0].A = 255, 'Lens Correction: edge extension fills them');
    T.Free;
  finally
    Ph.Free;
  end;
  (* the descriptor: other spellings are read, the spelling found is kept *)
  N := TPsdDescNode.Create('Fltr', 'Objc');
  N.ClassId := 'lensCorrection';
  N.SetDbl('RmvD', 25);
  N.SetInt('Scl ', 110);
  N.SetDbl('vignetteAmount', -40);
  N.SetEnum('EdgF', 'EdgF', 'edgeExtension');
  N.SetInt('zzzz', 1);
  LensFromDesc(N, V);
  Check((V[lcDistort] = 25) and (V[lcScale] = 110) and (V[lcVigAmount] = -40) and (V[lcEdge] = 1),
    'Lens Correction: settings read from the descriptor (several spellings)');
  V[lcDistort] := -10;
  V[lcAngle] := 3;
  LensToDesc(V, N);
  (* smartui: a new setting gets Photoshop's spelling ('LnRa') *)
  Check((N.GetDbl('RmvD', 0) = -10) and (N.Find('removeDistortion') = nil) and (N.GetDbl('LnRa', 0) = 3) and
    (N.GetInt('zzzz', 0) = 1), 'Lens Correction: written back in the spelling found, unknown members kept');
  Check(ParseItem(FilterItemFor(N, 'Lens Correction...'), F) and (F.FilterName = 'PS:Lens Correction') and
    (SmartFilterValue(F, lcDistort) = -10), 'Lens Correction: a filterFX item is drawn by FMXPaint');
  N := TPsdDescNode.Create('Fltr', 'Objc');
  N.ClassId := 'LnCr';
  Check(ParseItem(FilterItemFor(N, 'Lens Correction...'), F) and (F.FilterName = 'PS:Lens Correction'),
    'Lens Correction: the class ''LnCr'' is read too');
end;

(* ---------------------------------------------------------------------- *)
(* Liquify                                                                 *)
(* ---------------------------------------------------------------------- *)

procedure LeW(var B: TBytes; V: Cardinal);
var
  N: Integer;
begin
  N := Length(B);
  SetLength(B, N + 4);
  B[N] := V and $FF;
  B[N + 1] := (V shr 8) and $FF;
  B[N + 2] := (V shr 16) and $FF;
  B[N + 3] := (V shr 24) and $FF;
end;

procedure LeF(var B: TBytes; F: Single);
var
  C: Cardinal;
begin
  Move(F, C, 4);
  LeW(B, C);
end;

procedure Marker(var B: TBytes);
const
  M: AnsiString = 'yfqLhseM';
var
  I, N: Integer;
begin
  N := Length(B);
  SetLength(B, N + 8);
  for I := 1 to 8 do B[N + I - 1] := Ord(M[I]);
end;

(* a mesh as the public notes describe it: version, marker, 2, w, h, data *)
function MeshRaw(Ver, GW, GH: Integer; DX, DY: Single; Rle: Boolean): TBytes;
var
  X, Y: Integer;
begin
  Result := nil;
  LeW(Result, Ver);
  Marker(Result);
  LeW(Result, 2);
  LeW(Result, GW);
  LeW(Result, GH);
  for Y := 0 to GH - 1 do
    if not Rle then
      for X := 0 to GW - 1 do
      begin
        LeF(Result, DX);
        LeF(Result, DY);
      end
    else
    begin
      (* the first two points empty, then the rest *)
      LeW(Result, 2);
      LeW(Result, GW - 2);
      for X := 2 to GW - 1 do
      begin
        LeF(Result, DX);
        LeF(Result, DY);
      end;
    end;
end;

function LqDesc(const Raw: TBytes): TPsdDescNode;
begin
  Result := TPsdDescNode.Create('Fltr', 'Objc');
  Result.ClassId := 'LqFy';
  Result.SetRaw('LqMe', Raw);
end;

procedure TestLiquify;
var
  Ph, T: TRaster;
  D, D2: TBytes;
  Why, Missing: string;
  X, Y: Integer;
  Ok: Boolean;
  N: TPsdDescNode;
  F: TSmartFilter;
  Doc: TImgDocument;
  O: TImgObject;
  S: TSmartObject;
begin
  Ph := MakePhoto(32, 24);
  try
    Check(LiquifyDecodeMesh(MeshRaw(2, 32, 24, 0, 0, False), D, Why), 'Liquify: a raw f32 mesh decodes');
    T := Ph.Clone;
    LiquifyApply(D, T);
    Check(SameRaster(T, Ph), 'Liquify: a zero mesh changes nothing');
    T.Free;
    Check(LiquifyDecodeMesh(MeshRaw(2, 32, 24, 5, 0, False), D, Why), 'Liquify: a uniform mesh decodes');
    T := Ph.Clone;
    LiquifyApply(D, T);
    Ok := True;
    for Y := 2 to 21 do
      for X := 8 to 30 do
        if Abs(T[X - 6, Y].R - Ph[X - 1, Y].R) > 2 then Ok := False;
    (* smartui: a backward map, as Photoshop's (ImgLiquify): each pixel shows the picture 5 to its right *)
    Check(Ok and (T[30, 10].A = 0), 'Liquify: every point displaced 5 right shows the picture 5 further right (a backward map)');
    T.Free;
    (* a coarse mesh (5 x 4 points) spans the picture *)
    Check(LiquifyDecodeMesh(MeshRaw(2, 5, 4, 0.5, 0, False), D, Why), 'Liquify: a coarse mesh decodes');
    T := Ph.Clone;
    LiquifyApply(D, T);
    Check(MaxDiff(T, Ph) > 0, 'Liquify: a coarse mesh is scaled to the picture');
    T.Free;
    Check(LiquifyDecodeMesh(MeshRaw(3, 32, 24, 5, 0, True), D2, Why), 'Liquify: a run-length coded mesh decodes');
    Check(Length(D2) = 12 + 32 * 24 * 8 + 16, 'Liquify: the run-length mesh has every point'); (* smartui: + the 'LQG1' geometry *)
    Check(LiquifyDecodeMesh(MeshRaw(4, 32, 24, 5, 0, False), D, Why), 'Liquify: a version 4 mesh with plain data still decodes');
    D := MeshRaw(4, 32, 24, 5, 0, False);
    SetLength(D, 20 + 500); (* compressed: much shorter than the points *)
    Check(not LiquifyDecodeMesh(D, D2, Why) and (Pos('version 4', Why) > 0) and (Pos('not', Why) > 0),
      'Liquify: a compressed version 4 mesh is not guessed at (' + Why + ')');
    Check(not LiquifyDecodeMesh(nil, D2, Why) and (Why <> ''), 'Liquify: no mesh, a reason');
    (* through a descriptor and a smart object *)
    Check(ParseItem(FilterItemFor(LqDesc(MeshRaw(2, 24, 18, 3, 2, False)), 'Liquify...'), F) and
      (F.FilterName = 'PS:Liquify') and (Length(F.Data) > 0), 'Liquify: a filterFX item with its mesh is drawn');
    Doc := TImgDocument.Create(60, 40, MakePixel(255, 255, 255));
    try
      O := TImgObject.Create('P', 0, 0);
      T := MakePhoto(24, 18);
      O.Raster.Assign(T);
      T.Free;
      O.Left := 10;
      O.Top := 8;
      Doc.AddObject(O);
      S := SmartConvertToSmart(Doc, 1);
      SetLength(S.Filters, 1);
      S.Filters[0] := F;
      T := S.Raster.Clone;
      Check(S.Render and (MaxDiff(S.Raster, T) > 0), 'Liquify: the smart object renders the mesh');
      T.Free;
      D := PsdDescWrite(FilterItemFor(LqDesc(D), 'Liquify...'));
      SmartFilterFromPsBytes(D, F);
      S.Filters[0] := F;
      Check((F.FilterName = '') and not S.AllFiltersSupported(Missing) and (Pos('version 4', Missing) > 0),
        'Liquify: an unreadable mesh is kept, the reason names it (' + Missing + ')');
      D2 := SmartFilterToPsBytes(F);
      Check(FindBytes(D2, 'yfqLhseM', 0) > 0, 'Liquify: a kept filter is written back with its mesh');
    finally
      Doc.Free;
    end;
  finally
    Ph.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* the kept filters                                                        *)
(* ---------------------------------------------------------------------- *)

procedure TestKept;
const
  Cls: array[0..2] of string = ('adaptiveWideAngle', 'VnPt', 'shakeReduction');
  Nm: array[0..2] of string = ('Adaptive Wide Angle', 'Vanishing Point', 'Shake Reduction');
var
  I: Integer;
  F: TSmartFilter;
  N: TPsdDescNode;
  Ok: Boolean;
begin
  for I := 0 to 2 do
  begin
    N := TPsdDescNode.Create('Fltr', 'Objc');
    N.ClassId := Cls[I];
    Ok := ParseItem(FilterItemFor(N, ''), F);
    Check(Ok and (F.FilterName = '') and (F.Name = Nm[I]) and (SmartFx2KeptWhy(Cls[I], F.PsDesc) <> ''),
      Nm[I] + ': kept, named, with a reason: ' + SmartFx2KeptWhy(Cls[I], F.PsDesc));
  end;
  Check(SmartFx2KeptWhy('GsnB', nil) = '', 'kept reasons: none for a drawn filter');
end;

(* ---------------------------------------------------------------------- *)
(* PSD                                                                     *)
(* ---------------------------------------------------------------------- *)

const
  DW = 64;
  DH = 48;

function MakeDoc(out S: TSmartObject): TImgDocument;
var
  O: TImgObject;
  Ph: TRaster;
begin
  Seed := 4242;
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

function Comp(Doc: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  Doc.Composite(Result, False);
end;

function PsdBytes(Doc: TImgDocument): TBytes;
var
  Ms: TMemoryStream;
begin
  Ms := TMemoryStream.Create;
  try
    SavePsdToStream(Doc, Ms);
    SetLength(Result, Ms.Size);
    Move(Ms.Memory^, Result[0], Ms.Size);
  finally
    Ms.Free;
  end;
end;

function LoadPsdBytes(const B: TBytes; out Reasons: string): TImgDocument;
var
  Ms: TMemoryStream;
begin
  Ms := TMemoryStream.Create;
  try
    Ms.WriteBuffer(B[0], Length(B));
    Ms.Position := 0;
    Result := LoadPsdFromStream(Ms);
    Reasons := PsdLastReasons;
  finally
    Ms.Free;
  end;
end;

function CountBytes(const D: TBytes; const S: AnsiString): Integer;
var
  P: Integer;
begin
  Result := 0;
  P := FindBytes(D, S, 0);
  while P >= 0 do
  begin
    Inc(Result);
    P := FindBytes(D, S, P + 1);
  end;
end;

function SmartOf(Doc: TImgDocument): TSmartObject;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TSmartObject then Exit(TSmartObject(Doc[I]));
end;

(* the 'FEid' block's bytes (after the length) *)
function FEidBlock(const Psd: TBytes): TBytes;
var
  P, L: Integer;
begin
  Result := nil;
  P := FindBytes(Psd, '8BIMFEid', 0);
  if P < 0 then Exit;
  L := (Psd[P + 8] shl 24) or (Psd[P + 9] shl 16) or (Psd[P + 10] shl 8) or Psd[P + 11];
  Result := Copy(Psd, P + 12, L);
end;

procedure SetMask(S: TSmartObject; Shift: Integer);
var
  X, Y, V: Integer;
begin
  S.FilterMask.Free;
  S.FilterMask := TLayerMask.CreateMask(30, 20, 255);
  S.FilterMask.Left := 5;
  S.FilterMask.Top := 4;
  for Y := 0 to 19 do
    for X := 0 to 29 do
    begin
      V := ((X + Shift) * 9) and $FF;
      S.FilterMask.Raster[X, Y] := MakePixel(V, V, V, 255);
    end;
  S.FilterMaskEnabled := True;
end;

function MaskSame(A, B: TLayerMask): Boolean;
var
  X, Y: Integer;
begin
  Result := (A <> nil) and (B <> nil) and (A.Left = B.Left) and (A.Top = B.Top) and
    (A.Raster.Width = B.Raster.Width) and (A.Raster.Height = B.Raster.Height);
  if not Result then Exit;
  for Y := 0 to A.Raster.Height - 1 do
    for X := 0 to A.Raster.Width - 1 do
      if A.Raster[X, Y].R <> B.Raster[X, Y].R then Exit(False);
end;

procedure TestPsdFilters;
var
  Doc, L: TImgDocument;
  S, T: TSmartObject;
  F: TSmartFilter;
  B: TBytes;
  Reasons: string;
  Want, Got: TRaster;
begin
  Doc := MakeDoc(S);
  try
    SmartFilterNew('Camera Raw Filter', F);
    SmartFilterSetValue(F, crExposure, 0.6);
    SmartFilterSetValue(F, crVibrance, 40);
    AddF(S, F);
    SmartFilterNew('Lens Correction', F);
    SmartFilterSetValue(F, lcDistort, 30);
    SmartFilterSetValue(F, lcEdge, 1);
    AddF(S, F);
    S.Render;
    Want := Comp(Doc);
    B := PsdBytes(Doc);
    Check(FindBytes(B, 'Adobe Camera Raw Filter', 0) > 0, 'PSD: the Camera Raw filter is written with its class');
    L := LoadPsdBytes(B, Reasons);
    try
      T := SmartOf(L);
      Check((T <> nil) and (Length(T.Filters) = 2) and (T.Filters[0].FilterName = 'PS:Camera Raw Filter') and
        (Abs(SmartFilterValue(T.Filters[0], crExposure) - 0.6) < 1E-6) and
        (SmartFilterValue(T.Filters[0], crVibrance) = 40) and (T.Filters[1].FilterName = 'PS:Lens Correction') and
        (SmartFilterValue(T.Filters[1], lcDistort) = 30), 'PSD: Camera Raw and Lens Correction read back with their settings');
      Check((T <> nil) and T.Live, 'PSD: the smart object is redrawn live (' + Reasons + ')');
      Got := Comp(L);
      Check(MaxDiff(Got, Want) <= 1, 'PSD: the same picture');
      Got.Free;
    finally
      L.Free;
    end;
    Want.Free;
  finally
    Doc.Free;
  end;
end;

procedure TestPsdMasks;
var
  Doc, L, L2: TImgDocument;
  S, T, T2, Dup: TSmartObject;
  F: TSmartFilter;
  B, B2, Blk, Blk2: TBytes;
  Reasons, Out_: string;
  Want, Got: TRaster;
  Ms: TFileStream;
  I, Uniq: Integer;
begin
  Doc := MakeDoc(S);
  try
    SmartFilterNew('Invert', F);
    AddF(S, F);
    SetMask(S, 0);
    S.Render;
    Want := Comp(Doc);
    B := PsdBytes(Doc);
    Blk := FEidBlock(B);
    Check(Length(Blk) > 30 * 20, 'PSD: the filter mask is written to a global ''FEid'' block');
    Check(FindBytes(B, 'filterMaskEnablebool'#1, 0) > 0, 'PSD: filterMaskEnable is true');
    (* u32 version, u64 item length, the id's length byte *)
    Check(FindBytes(Blk, AnsiString(S.PlacedId), 0) = 13, 'PSD: the item''s id is the ''placed'' id of the SoLd block');
    Check(FindBytes(B, 'placedTEXT', 0) > 0, 'PSD: the SoLd block has its placed id');
    Out_ := GetEnvironmentVariable('FMX_TEST_OUT');
    if Out_ <> '' then
    begin
      Ms := TFileStream.Create(IncludeTrailingPathDelimiter(Out_) + 'smartfx2_mask.psd', fmCreate);
      try
        Ms.WriteBuffer(B[0], Length(B));
      finally
        Ms.Free;
      end;
      WriteLn('  wrote ', IncludeTrailingPathDelimiter(Out_) + 'smartfx2_mask.psd (placed ', S.PlacedId, ')');
    end;
    L := LoadPsdBytes(B, Reasons);
    try
      T := SmartOf(L);
      Check((T <> nil) and MaskSame(T.FilterMask, S.FilterMask) and T.FilterMaskEnabled,
        'PSD: the filter mask reads back, pixel for pixel, enabled');
      Check((T <> nil) and T.Live and (Pos('filter mask', Reasons) = 0), 'PSD: redrawn live with its mask (' + Reasons + ')');
      Got := Comp(L);
      Check(MaxDiff(Got, Want) <= 1, 'PSD: the mask limits the filter as before');
      Got.Free;
      (* saved again unchanged: the item as read *)
      B2 := PsdBytes(L);
      Blk2 := FEidBlock(B2);
      Check((Length(Blk2) = Length(Blk)) and CompareMem(@Blk2[0], @Blk[0], Length(Blk)),
        'PSD: an unchanged save keeps the item byte for byte');
      Check(CountBytes(B2, '8BIMFEid') = 1, 'PSD: one ''FEid'' block (the kept one is replaced, not doubled)');
      (* the mask edited: the new pixels, not the stale ones *)
      SetMask(T, 7);
      T.Render;
      B2 := PsdBytes(L);
      Check(CountBytes(B2, '8BIMFEid') = 1, 'PSD: after an edit, still one ''FEid'' block');
      L2 := LoadPsdBytes(B2, Reasons);
      try
        T2 := SmartOf(L2);
        Check((T2 <> nil) and MaskSame(T2.FilterMask, T.FilterMask) and not MaskSame(T2.FilterMask, S.FilterMask),
          'PSD: an edited mask is written anew (no stale data)');
        Check(FindBytes(FEidBlock(B2), AnsiString(S.PlacedId), 0) < 0, 'PSD: the old item is gone');
      finally
        L2.Free;
      end;
      (* the mask deleted *)
      FreeAndNil(T.FilterMask);
      T.Render;
      B2 := PsdBytes(L);
      Check((CountBytes(B2, '8BIMFEid') = 0) and (FindBytes(B2, 'filterMaskEnablebool'#0, 0) > 0),
        'PSD: a deleted mask leaves no item, filterMaskEnable false');
      L2 := LoadPsdBytes(B2, Reasons);
      try
        Check((SmartOf(L2) <> nil) and (SmartOf(L2).FilterMask = nil), 'PSD: and reads back without a mask');
      finally
        L2.Free;
      end;
    finally
      L.Free;
    end;
    (* duplicates with their own masks *)
    Dup := TSmartObject(S.Clone);
    Dup.Name := 'Copy';
    Dup.Left := S.Left + 2;
    Doc.AddObject(Dup);
    SetMask(Dup, 3);
    Dup.Render;
    S.Render;
    B := PsdBytes(Doc);
    Check(S.PlacedId <> Dup.PlacedId, 'PSD: duplicates get their own placed ids');
    L := LoadPsdBytes(B, Reasons);
    try
      Uniq := 0;
      for I := 0 to L.Count - 1 do
        if L[I] is TSmartObject then
        begin
          if (L[I].Name = 'Copy') and MaskSame(TSmartObject(L[I]).FilterMask, Dup.FilterMask) then Inc(Uniq);
          if (L[I].Name <> 'Copy') and MaskSame(TSmartObject(L[I]).FilterMask, S.FilterMask) then Inc(Uniq);
        end;
      Check(Uniq = 2, 'PSD: each duplicate reads its own mask');
    finally
      L.Free;
    end;
    Want.Free;
  finally
    Doc.Free;
  end;
  (* 16 bits *)
  Doc := MakeDoc(S);
  try
    Doc.BitDepth := 16;
    Doc.SyncHi;
    SmartFilterNew('Invert', F);
    AddF(S, F);
    SetMask(S, 2);
    S.Render;
    Doc.SyncHi;
    B := PsdBytes(Doc);
    L := LoadPsdBytes(B, Reasons);
    try
      T := SmartOf(L);
      Check((T <> nil) and MaskSame(T.FilterMask, S.FilterMask), '16-bit PSD: the filter mask (depth 16) reads back');
    finally
      L.Free;
    end;
  finally
    Doc.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* .fxp and macros                                                         *)
(* ---------------------------------------------------------------------- *)

procedure TestFxpMacro;
var
  Doc, L: TImgDocument;
  S, T: TSmartObject;
  F: TSmartFilter;
  Cs, C2: TCrsSettings;
  M: TMemoryStream;
  P: TMacroParams;
  A: TRaster;
begin
  Doc := MakeDoc(S);
  try
    SmartFilterNew('Camera Raw Filter', F);
    Cs := CrsDefaults;
    Cs.V[crHue0 + 5] := -40;
    Cs.V[crVigAmount] := -30;
    Cs.V[crExposure] := 0.3;
    F.Data := CrsToBytes(Cs);
    SmartFilterSetValue(F, crExposure, 0.3);
    AddF(S, F);
    S.Render;
    M := TMemoryStream.Create;
    try
      SaveNativeToStream(Doc, M);
      M.Position := 0;
      L := LoadNativeFromStream(M);
      try
        T := SmartOf(L);
        Check((T <> nil) and (Length(T.Filters) = 1) and CrsFromBytes(T.Filters[0].Data, C2) and
          (C2.V[crHue0 + 5] = -40) and (C2.V[crVigAmount] = -30) and
          (Abs(SmartFilterValue(T.Filters[0], crExposure) - 0.3) < 1E-6), '.fxp: Camera Raw''s whole setting comes back');
      finally
        L.Free;
      end;
    finally
      M.Free;
    end;
  finally
    Doc.Free;
  end;
  Doc := MakeDoc(S);
  P := TMacroParams.Create;
  try
    A := Comp(Doc);
    P.SetStr('filter', 'Camera Raw Filter');
    P.SetFloat('p2', 1);
    P.SetFloat('p13', 50);
    ExecuteMacroCommand(Doc, 'object.smart-filter-add', P);
    S := TSmartObject(Doc[Doc.ActiveIndex]);
    Check((Length(S.Filters) = 1) and (SmartFilterValue(S.Filters[0], crExposure) = 1) and
      (SmartFilterValue(S.Filters[0], crSharpen) = 50), 'macro: Camera Raw added with p2 (exposure) and p13 (sharpening)');
    P.Clear;
    P.SetStr('filter', 'Lens Correction');
    P.SetFloat('p0', 40);
    ExecuteMacroCommand(Doc, 'object.smart-filter-add', P);
    Check((Length(S.Filters) = 2) and (SmartFilterValue(S.Filters[1], lcDistort) = 40), 'macro: Lens Correction added');
    A.Free;
  finally
    P.Free;
    Doc.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestCameraRaw;
  TestLens;
  TestLiquify;
  TestKept;
  TestPsdFilters;
  TestPsdMasks;
  TestFxpMacro;
  WriteLn(Format('TestSmartFx2: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
