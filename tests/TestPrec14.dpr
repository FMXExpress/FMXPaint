program TestPrec14;

(*
  FMXPaint - the rounded 8-bit mixes (ImgPrec14, round 14).

  - the compositors' mixes over an opaque backdrop: Normal, Darken and
    Lighten round to the nearest level, (S a + D (255 - a) + 127) div 255
    (BlendPixelPs, layer effects; BlendPixelLayer, a layer's pixels and
    TRaster.Draw), for every coverage and a grid of colours; a layer's
    pixels also round Multiply, Screen and Overlay ((D S + 127) div 255
    ...); BlendPixel (tools) and BlendPixelTrunc keep the truncating mix;
    other modes and non-opaque backdrops are unchanged;
  - a synthetic "nested composition": an opaque grey, a white layer at
    coverage 1 / 255 (61 + 194 / 255 = 61.76: rounds to 62, truncates to
    61) and a Threshold at 62 above it - white with rounding, black with
    truncation - through the plain, the adjustment-only and the general
    compositors (a Pass Through group), and with the document's
    truncating mixes (BlendTrunc8);
  - a Darken layer and an adjustment layer's 50 % mask in the same way;
  - clipped layers over an opaque base round;
  (round 15, comp15: the other modes, non-opaque backdrops and clips over
  a half-transparent base now follow ImgComp15's rules - checked here
  against those formulas, in detail in TestComp15)
  - PsdTruncWriter: 1005 + 1024 without 1057 only.
  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgAdjust, ImgPrec14,
  ImgComp15; (* comp15 *)

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Grey(V: Integer; A: Integer = 255): TPixel;
begin
  Result := MakePixel(V, V, V, A);
end;

procedure TestBlendPixel;
var
  A, S, D, Want, WantT, Bad, BadT, BadM, BadMT: Integer;
  SR, SG, SB: Integer; (* comp15 *)
  P, Q, Src: TPixel;
  M: TBlendMode;
  R, R2: TRaster;
begin
  Bad := 0;
  BadT := 0;
  for A := 1 to 255 do
    for S := 0 to 15 do
      for D := 0 to 15 do
      begin
        Src := MakePixel(S * 17, 255 - S * 17, (S * 53) mod 256, A);
        P := MakePixel(D * 17, (D * 91) mod 256, 255 - D * 17, 255);
        Q := P;
        BlendPixelPs(Q, Src, bmNormal, 255);
        Want := (Src.R * A + P.R * (255 - A) + 127) div 255;
        if (Q.R <> Want) or (Q.G <> (Src.G * A + P.G * (255 - A) + 127) div 255) or
          (Q.B <> (Src.B * A + P.B * (255 - A) + 127) div 255) or (Q.A <> 255) then Inc(Bad);
        Q := P;
        BlendPixelTrunc(Q, Src, bmNormal, 255);
        WantT := P.R + ((Src.R - P.R) * A) div 255;
        if Q.R <> WantT then Inc(BadT);
        Q := P;
        BlendPixel(Q, Src, bmNormal, 255);
        if Q.R <> WantT then Inc(BadT);
        Q := P;
        BlendPixelLayer(Q, Src, bmNormal, 255);
        if Q.R <> Want then Inc(Bad);
      end;
  Check(Bad = 0, Format('Normal over opaque rounds (%d misses)', [Bad]));
  Check(BadT = 0, Format('BlendPixel and BlendPixelTrunc keep the truncating mix (%d misses)', [BadT]));
  (* coverage: the source alpha times the coverage, rounded *)
  P := Grey(61);
  BlendPixelPs(P, Grey(255, 255), bmNormal, 1);
  Check(P.R = 62, Format('61 + 194 x 1/255 rounds to 62 (%d)', [P.R]));
  P := Grey(61);
  BlendPixelTrunc(P, Grey(255, 255), bmNormal, 1);
  Check(P.R = 61, Format('... truncates to 61 (%d)', [P.R]));
  (* Darken / Lighten *)
  P := Grey(200);
  BlendPixelPs(P, Grey(10, 128), bmDarken, 255);
  Check(P.R = (10 * 128 + 200 * 127 + 127) div 255, 'Darken rounds');
  P := Grey(10);
  BlendPixelPs(P, Grey(200, 128), bmLighten, 255);
  Check(P.R = (200 * 128 + 10 * 127 + 127) div 255, 'Lighten rounds');
  (* Multiply: tools / effects truncate, a layer's pixels round *)
  BadM := 0;
  BadMT := 0;
  for S := 0 to 255 do
    for D := 0 to 31 do
    begin
      P := Grey(D * 8 + 3);
      Q := P;
      BlendPixelLayer(Q, Grey(S), bmMultiply, 255);
      if Q.R <> (P.R * S + 127) div 255 then Inc(BadM);
      Q := P;
      BlendPixelPs(Q, Grey(S), bmMultiply, 255);
      if Q.R <> (P.R * S) div 255 then Inc(BadMT);
    end;
  Check(BadM = 0, Format('a layer''s Multiply rounds (%d misses)', [BadM]));
  Check(BadMT = 0, Format('an effect''s Multiply (BlendPixelPs) truncates (%d misses)', [BadMT]));
  P := Grey(40);
  BlendPixelLayer(P, Grey(60, 255), bmScreen, 255);
  Check(P.R = 255 - (215 * 195 + 127) div 255, 'a layer''s Screen rounds');
  (* ---- comp15 ---- the other modes round the mix of Photoshop's 8-bit
     kernel (ImgComp15.PsBlendRGB8); a backdrop that is not opaque mixes
     premultiplied *)
  for M := Low(TBlendMode) to High(TBlendMode) do
    if not (M in [bmNormal, bmDissolve, bmPassThrough, bmDarken, bmLighten, bmMultiply, bmScreen, bmOverlay]) then
    begin
      P := MakePixel(90, 140, 200, 255);
      BlendPixelLayer(P, MakePixel(200, 30, 120, 77), M, 200);
      PsBlendRGB8(M, 90, 140, 200, 200, 30, 120, SR, SG, SB);
      A := (77 * 200 + 127) div 255;
      Check((P.R = (SR * A + 90 * (255 - A) + 127) div 255) and (P.G = (SG * A + 140 * (255 - A) + 127) div 255) and
        (P.B = (SB * A + 200 * (255 - A) + 127) div 255), BlendModeName(M) + ' rounds the mix of its kernel');
    end;
  P := MakePixel(90, 140, 200, 180);
  BlendPixelLayer(P, MakePixel(200, 30, 120, 77), bmNormal, 255);
  (* alpha 77 + round(180 x 178 / 255) = 203; red round((200 x 77 +
     round(90 x 180 / 255) x 178) / 255) = 105, straight round(105 x 255 /
     203) = 132 *)
  Check((P.A = 203) and (P.R = 132), Format('a backdrop that is not opaque mixes premultiplied (%d, %d)', [P.R, P.A]));
  (* ---- end comp15 ---- *)
  R := TRaster.Create(2, 2);
  R2 := TRaster.Create(2, 2);
  try
    R.Clear(Grey(61));
    R2.Clear(Grey(255));
    R.Draw(R2, 0, 0, 1, bmNormal);
    Check(R[1, 1].R = 62, Format('TRaster.Draw mixes as a layer (%d)', [R[1, 1].R]));
  finally
    R.Free;
    R2.Free;
  end;
end;

(* grey 61, a white layer at opacity 1, optionally a Threshold at 62 *)
function GreyDoc(Thresh, Grouped: Boolean): TImgDocument;
var
  O: TImgObject;
  P: TAdjustParams;
begin
  Result := TImgDocument.Create(8, 6, Grey(61));
  O := Result.AddObject('White');
  O.Raster.Clear(Grey(255));
  O.Opacity := 1;
  if Grouped then
  begin
    GroupRange(Result, 1, 1, 'G');
    Result[Result.Count - 1].BlendMode := bmPassThrough;
  end;
  if Thresh then
  begin
    P := AdjustDefaults(akThreshold);
    P.Threshold := 62;
    AddAdjustmentLayer(Result, P);
  end;
end;

function CompAt(D: TImgDocument; X, Y: Integer): TPixel;
var
  R: TRaster;
begin
  R := TRaster.Create(D.Width, D.Height);
  try
    D.Composite(R, False);
    Result := R[X, Y];
  finally
    R.Free;
  end;
end;

procedure TestNested;
var
  D: TImgDocument;
  G, T: Integer;
  P: TPixel;
  What: string;
begin
  for G := 0 to 1 do
    for T := 0 to 1 do
    begin
      if G = 1 then What := 'Pass Through group' else What := 'no group';
      D := GreyDoc(False, G = 1);
      try
        D.BlendTrunc8 := T = 1;
        P := CompAt(D, 3, 3);
        Check(P.R = 62 - T, Format('%s, truncating %d: the mix is %d (want %d)', [What, T, P.R, 62 - T]));
      finally
        D.Free;
      end;
      D := GreyDoc(True, G = 1);
      try
        D.BlendTrunc8 := T = 1;
        P := CompAt(D, 3, 3);
        Check(P.R = 255 * (1 - T), Format('%s, truncating %d: a Threshold at 62 above it gives %d', [What, T, P.R]));
      finally
        D.Free;
      end;
    end;
end;

procedure TestDarkenAndMask;
var
  D: TImgDocument;
  O: TImgObject;
  A: TAdjustmentObject;
  P: TAdjustParams;
  Px: TPixel;
  X, Y: Integer;
begin
  (* Darken: 200 with 10 at 1/255 -> 199.25: rounds to 199 *)
  D := TImgDocument.Create(4, 4, Grey(200));
  try
    O := D.AddObject('Dark');
    O.Raster.Clear(Grey(10));
    O.BlendMode := bmDarken;
    O.Opacity := 1;
    GroupRange(D, 1, 1, 'G');
    D[D.Count - 1].BlendMode := bmPassThrough;
    Px := CompAt(D, 1, 1);
    Check(Px.R = 199, Format('Darken at 1/255 over 200 rounds to 199 (%d)', [Px.R]));
  finally
    D.Free;
  end;
  (* an Invert layer at opacity 128 over 100: 100 + 55 x 128/255 = 127.6 -> 128 *)
  D := TImgDocument.Create(4, 4, Grey(100));
  try
    P := AdjustDefaults(akInvert);
    A := AddAdjustmentLayer(D, P);
    A.Opacity := 128;
    Px := CompAt(D, 1, 1);
    Check(Px.R = 128, Format('an adjustment at opacity 128 mixes with rounding (%d)', [Px.R]));
    (* and through its mask (128 = half) *)
    A.Opacity := 255;
    for Y := 0 to A.Raster.Height - 1 do
      for X := 0 to A.Raster.Width - 1 do
        A.Raster[X, Y] := Grey(128);
    D.Changed;
    Px := CompAt(D, 1, 1);
    Check(Px.R = 128, Format('... through a 50 %% mask (%d)', [Px.R]));
  finally
    D.Free;
  end;
end;

(* a clip at opacity 1 (white) over a base of grey 61, alpha BaseA *)
function ClipDoc(BaseA: Integer): TImgDocument;
var
  O: TImgObject;
begin
  Result := TImgDocument.Create(4, 4, Grey(0, 0));
  O := Result.AddObject('Base');
  O.Raster.Clear(Grey(61, BaseA));
  O := Result.AddObject('Clip');
  O.Raster.Clear(Grey(255));
  O.Opacity := 1;
  SetClipped(Result, 2, True);
end;

procedure TestClip;
var
  D: TImgDocument;
  P: TPixel;
begin
  D := ClipDoc(255);
  try
    P := CompAt(D, 1, 1);
    Check((P.R = 62) and (P.A = 255), Format('a clip over an opaque base rounds (%d)', [P.R]));
  finally
    D.Free;
  end;
  D := ClipDoc(128);
  try
    P := CompAt(D, 1, 1);
    (* ---- comp15 ---- premultiplied by the base's alpha: round((round(61 x
       128 / 255) x 254 + 128) / 255) = 31, straight round(31 x 255 / 128)
       = 62 *)
    Check((P.R = 62) and (P.A = 128), Format('a clip over a half-transparent base mixes premultiplied (%d, %d)', [P.R, P.A]));
  finally
    D.Free;
  end;
end;

procedure TestWriter;
begin
  Check(PsdTruncWriter(True, True, False), '1005 + 1024, no 1057: truncating writer');
  Check(not PsdTruncWriter(True, True, True), 'version info: Photoshop');
  Check(not PsdTruncWriter(True, False, False), '1005 alone (FMXPaint''s own files): rounding');
  Check(not PsdTruncWriter(False, False, False), 'no resources: rounding');
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestBlendPixel;
    TestNested;
    TestDarkenAndMask;
    TestClip;
    TestWriter;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestPrec14: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
