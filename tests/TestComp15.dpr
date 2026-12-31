program TestComp15;

(*
  FMXPaint - Photoshop's 8-bit and 16-bit mixing rules (ImgComp15,
  ImgLayersHi, round 15).

  - a layer's pixels over a backdrop that is not opaque mix premultiplied:
    alpha SA + round(DA (255 - SA) / 255), colour round((Cs SA +
    round(Cd DA / 255) (255 - SA)) / 255), stored straight as
    round(P 255 / OA) - for a grid of colours, alphas and coverages; the
    premultiplied value is recovered exactly;
  - Photoshop's calibrated 8-bit kernels (PsKernel8; Patchy's
    docs/blend-modes.md): Color Dodge / Burn half-up, Divide, Exclusion,
    Vivid Light, Linear Light (d + 2 s - 256), Pin Light (textbook), Hard
    Mix; a layer rounds the mix in every mode, a layer effect
    (BlendPixelPs) keeps the truncating mix in the modes prec14 left;
  - a clip over a half-transparent base: Normal premultiplied by the base's
    alpha, the other modes a rounded straight mix of their kernel;
  - Vivid Light at fill 128: the kernel's own terms faded by the fill
    (Patchy's special-fill formula), through the document compositor;
  - 16 bits: a composite of a 16-bit document lies on Photoshop's 15-bit
    grid (v = round(v15 65535 / 32768)); a half-opaque Normal mix;
  - the .fxp chunk BTR8 keeps TImgDocument.BlendTrunc8 (absent when off),
    an old file without it loads with the flag off; a PSD saved with the
    flag set loads with it set (resource 1024 written), one without does
    not;
  - one to four threads give the same 8-bit and 16-bit composites.
  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgLayers, ImgLayerFx, ImgHiBit, ImgLayersHi,
  ImgHiPar, ImgPsd, ImgPsdLayers, ImgUndo, ImgComp15;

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

function Premul(C, A: Integer): Integer;
begin
  Result := (C * A + 127) div 255;
end;

procedure TestPremul;
var
  DA, SA, Cov, CS, CD, OA, SAe, P, Want, Bad, BadA, BadBack: Integer;
  D: TPixel;
begin
  Bad := 0;
  BadA := 0;
  BadBack := 0;
  DA := 1;
  while DA < 255 do
  begin
    SA := 1;
    while SA <= 255 do
    begin
      for Cov := 0 to 2 do
        for CS := 0 to 7 do
          for CD := 0 to 7 do
          begin
            D := MakePixel(CD * 36, 255 - CD * 36, (CD * 97) mod 256, DA);
            BlendPixelLayer(D, MakePixel(CS * 36, (CS * 71) mod 256, 255 - CS * 36, SA), bmNormal,
              255 - Cov * 100);
            SAe := (SA * (255 - Cov * 100) + 127) div 255;
            if SAe = 0 then Continue;
            OA := SAe + (DA * (255 - SAe) + 127) div 255;
            if D.A <> OA then Inc(BadA);
            P := (CS * 36 * SAe + Premul(CD * 36, DA) * (255 - SAe) + 127) div 255;
            Want := Min(255, (P * 510 + OA) div (2 * OA));
            if D.R <> Want then Inc(Bad);
            if Premul(D.R, D.A) <> P then Inc(BadBack);
          end;
      Inc(SA, 23);
    end;
    Inc(DA, 17);
  end;
  Check(BadA = 0, Format('premultiplied mix: alpha SA + round(DA (1 - SA)) (%d misses)', [BadA]));
  Check(Bad = 0, Format('premultiplied mix: colour (%d misses)', [Bad]));
  Check(BadBack = 0, Format('premultiplied mix: the premultiplied value is recovered (%d misses)', [BadBack]));
  (* a transparent backdrop takes the source *)
  D := Grey(0, 0);
  BlendPixelLayer(D, MakePixel(10, 20, 30, 200), bmMultiply, 255);
  Check((D.R = 10) and (D.B = 30) and (D.A = 200), 'a transparent backdrop takes the source');
end;

procedure TestKernels;
var
  M: TBlendMode;
  P: TPixel;
  SR, SG, SB, A: Integer;
  Bad: Integer;
begin
  (* Color Dodge half-up: round(100 x 255 / 55) = 464 -> 255; 50 / 155 *)
  Check(PsKernel8(bmColorDodge, 50, 100) = (2 * 50 * 255 + 155) div 310, 'Color Dodge rounds half up');
  Check(PsKernel8(bmColorDodge, 0, 255) = 0, 'Color Dodge: a black backdrop stays black');
  Check(PsKernel8(bmColorBurn, 255, 0) = 255, 'Color Burn: a white backdrop stays white');
  Check(PsKernel8(bmColorBurn, 200, 100) = 255 - (2 * 55 * 255 + 100) div 200, 'Color Burn rounds half up');
  Check(PsKernel8(bmDivide, 100, 200) = (100 * 255 + 100) div 200, 'Divide: (d 255 + s / 2) / s');
  Check(PsKernel8(bmDivide, 0, 0) = 0, 'Divide: d = 0 gives 0');
  Check(PsKernel8(bmDivide, 10, 0) = 255, 'Divide: s = 0 gives 255');
  Check(PsKernel8(bmExclusion, 100, 200) = 300 - 2 * ((100 * 200 + 127) div 255), 'Exclusion: s + d - 2 round(s d)');
  Check(PsKernel8(bmLinearLight, 100, 100) = 44, 'Linear Light: d + 2 s - 256');
  Check(PsKernel8(bmPinLight, 10, 200) = 145, 'Pin Light: max(d, 2 s - 255)');
  Check(PsKernel8(bmPinLight, 200, 50) = 100, 'Pin Light: min(d, 2 s)');
  Check(PsKernel8(bmHardMix, 100, 200) = 255, 'Hard Mix: vivid > 127 gives 255');
  Check(PsKernel8(bmHardMix, 100, 40) = 0, 'Hard Mix: vivid <= 127 gives 0');
  Check(PsKernel8(bmMultiply, 100, 200) = (100 * 200 + 127) div 255, 'Multiply rounds');
  (* a layer rounds the mix in every mode; an effect keeps truncation where prec14 left it *)
  Bad := 0;
  for M := Low(TBlendMode) to High(TBlendMode) do
    if not (M in [bmNormal, bmDissolve, bmPassThrough]) then
    begin
      P := MakePixel(90, 140, 200, 255);
      BlendPixelLayer(P, MakePixel(200, 30, 120, 77), M, 200);
      PsBlendRGB8(M, 90, 140, 200, 200, 30, 120, SR, SG, SB);
      A := (77 * 200 + 127) div 255;
      if (P.R <> (SR * A + 90 * (255 - A) + 127) div 255) or (P.G <> (SG * A + 140 * (255 - A) + 127) div 255) or
        (P.B <> (SB * A + 200 * (255 - A) + 127) div 255) then
      begin
        Inc(Bad);
        WriteLn('  ', BlendModeName(M));
      end;
    end;
  Check(Bad = 0, Format('a layer rounds the mix of the kernel in every mode (%d modes off)', [Bad]));
  P := Grey(100);
  BlendPixelPs(P, Grey(201, 128), bmColorDodge, 255);
  (* effects: the truncating Color Dodge 100 x 255 div 54 = 472 -> 255, truncated mix *)
  Check(P.R = 100 + ((255 - 100) * 128) div 255, Format('an effect''s Color Dodge truncates (%d)', [P.R]));
end;

function DocOf(W, H: Integer; Back: TPixel): TImgDocument;
begin
  Result := TImgDocument.Create(W, H, Back);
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

procedure TestClips;
var
  D: TImgDocument;
  O: TImgObject;
  P: TPixel;
  Pb, Q, Want, K: Integer;
begin
  (* Normal: a white clip at opacity 100 over grey 61 at alpha 128 *)
  D := DocOf(4, 4, Grey(0, 0));
  try
    O := D.AddObject('Base');
    O.Raster.Clear(Grey(61, 128));
    O := D.AddObject('Clip');
    O.Raster.Clear(Grey(255));
    O.Opacity := 100;
    SetClipped(D, 2, True);
    P := CompAt(D, 1, 1);
    Pb := Premul(61, 128);
    Q := (Pb * 155 + Premul(255, 128) * 100 + 127) div 255;
    Want := (Q * 510 + 128) div 256;
    Check((P.R = Want) and (P.A = 128), Format('a Normal clip over a half-transparent base mixes premultiplied (%d, want %d)', [P.R, Want]));
  finally
    D.Free;
  end;
  (* Multiply: a rounded straight mix of the kernel *)
  D := DocOf(4, 4, Grey(0, 0));
  try
    O := D.AddObject('Base');
    O.Raster.Clear(Grey(200, 128));
    O := D.AddObject('Clip');
    O.Raster.Clear(Grey(100));
    O.Opacity := 100;
    O.BlendMode := bmMultiply;
    SetClipped(D, 2, True);
    P := CompAt(D, 1, 1);
    K := (200 * 100 + 127) div 255;
    Want := CanonC((K * 100 + 200 * 155 + 127) div 255, 128);
    Check((P.R = Want) and (P.A = 128), Format('a Multiply clip over a half-transparent base: rounded straight mix (%d, want %d)', [P.R, Want]));
  finally
    D.Free;
  end;
end;

(* the Normal clip's premultiplied result kept as the straight colour
   nearest the straight mix; a masked Normal clip truncates; the composite
   stores the canonical straight colour *)
procedure TestClipStore;
var
  D: TImgDocument;
  O: TImgObject;
  P, Dp, Sp: TPixel;
  I, BA, SA, Q, St, Bad, BadNear, Lo, Hi, Want: Integer;
begin
  RandSeed := 1515;
  Bad := 0;
  BadNear := 0;
  for I := 1 to 20000 do
  begin
    BA := 1 + Random(254);
    Dp := MakePixel(Random(256), Random(256), Random(256), 255);
    Sp := MakePixel(Random(256), Random(256), Random(256), Random(256));
    SA := (Sp.A * 255 + 127) div 255;
    P := Dp;
    Comp15BlendClip(P, Sp, bmNormal, 255, BA, nil, 0);
    if SA = 0 then Continue;
    Q := (((Dp.R * BA + 127) div 255) * (255 - SA) + ((Sp.R * BA + 127) div 255) * SA + 127) div 255;
    if (P.R * BA + 127) div 255 <> Q then Inc(Bad);
    St := (Dp.R * (255 - SA) + Sp.R * SA + 127) div 255;
    Lo := P.R;
    while (Lo > 0) and (((Lo - 1) * BA + 127) div 255 = Q) do Dec(Lo);
    Hi := P.R;
    while (Hi < 255) and (((Hi + 1) * BA + 127) div 255 = Q) do Inc(Hi);
    if Abs(P.R - St) > Min(Abs(Lo - St), Abs(Hi - St)) then Inc(BadNear);
  end;
  Check(Bad = 0, Format('a Normal clip stands for the premultiplied mix (%d misses)', [Bad]));
  Check(BadNear = 0, Format('a Normal clip keeps the straight colour nearest the straight mix (%d misses)', [BadNear]));

  (* a masked Normal clip: the truncating mix *)
  D := DocOf(4, 4, Grey(0, 0));
  try
    O := D.AddObject('Base');
    O.Raster.Clear(Grey(192, 128));
    O := D.AddObject('Clip');
    O.Raster.Clear(Grey(32, 128));
    O.Opacity := 161;
    AddLayerMask(D, 2, miRevealAll);
    D[2].LayerMask.Raster.Clear(Grey(128));
    SetClipped(D, 2, True);
    P := CompAt(D, 1, 1);
    Want := CanonC(167, 128);
    Check((P.R = Want) and (P.A = 128), Format('a masked Normal clip over a half-transparent base truncates (%d, want %d)', [P.R, Want]));
  finally
    D.Free;
  end;

  (* the composite stores round(P 255 / A) for 0 < A < 255 *)
  D := DocOf(8, 8, Grey(0, 0));
  try
    O := D.AddObject('A');
    O.Raster.Clear(Grey(77, 90));
    O := D.AddObject('B');
    O.Raster.Clear(Grey(201, 133));
    O.BlendMode := bmScreen;
    P := CompAt(D, 2, 2);
    Check((P.A > 0) and (P.A < 255) and (CanonC(P.R, P.A) = P.R),
      Format('the composite stores the canonical straight colour (%d at %d)', [P.R, P.A]));
  finally
    D.Free;
  end;
end;

(* TestPsdFidelity's white matte: over every 8-bit (A, M) pair of a merged
   image stored over white (M = premultiplied colour + 255 - A), the
   reader's straight colour C (ImgPsd.Unmatte's formula) matted again as
   round(C A / 255) + 255 - A gives M back; round 15's truncating matte
   (BlendPixelTrunc of C over white) does not *)
procedure TestMatte;
var
  A, M, C, N, Tot, NewBad, OldBad, OldMax: Integer;
  W, P: TPixel;
begin
  Tot := 0;
  NewBad := 0;
  OldBad := 0;
  OldMax := 0;
  for A := 1 to 255 do
    for M := 255 - A to 255 do
    begin
      C := ((M - (255 - A)) * 255 + A div 2) div A;
      if C > 255 then C := 255;
      if C < 0 then C := 0;
      Inc(Tot);
      N := (C * A + 127) div 255 + 255 - A;
      if N <> M then Inc(NewBad);
      W := MakePixel(255, 255, 255, 255);
      P := MakePixel(C, C, C, A);
      BlendPixelTrunc(W, P, bmNormal, 255);
      if W.R <> M then
      begin
        Inc(OldBad);
        OldMax := Max(OldMax, Abs(W.R - M));
      end;
    end;
  Check((Tot = 32895) and (NewBad = 0), Format('the exact white matte gives the stored merged value back (%d of %d off)', [NewBad, Tot]));
  Check((OldBad = 15885) and (OldMax = 1), Format('the truncating matte does not (%d of %d off, max %d)', [OldBad, Tot, OldMax]));
end;

procedure TestSpecialFill;
var
  D: TImgDocument;
  O: TImgObject;
  P: TPixel;
  Want, Dbl, Dv: Integer;
begin
  (* Vivid Light 200 at fill 128 over grey 100: Dbl = round(72 x 255 /
     127) = 145, faded round(145 x 128 / 255) = 73, divisor 255 - 73 = 182,
     round(100 x 255 / 182) = 140 *)
  D := DocOf(4, 4, Grey(100));
  try
    O := D.AddObject('Vivid');
    O.Raster.Clear(Grey(200));
    O.BlendMode := bmVividLight;
    EnsureObjFx(O).FillOpacity := 128;
    P := CompAt(D, 1, 1);
    Dbl := (2 * 72 * 255 + 127) div 254;
    Dv := 255 - (2 * Dbl * 128 + 255) div 510;
    Want := (2 * 100 * 255 + Dv) div (2 * Dv);
    Check(P.R = Want, Format('Vivid Light at fill 128 fades its own terms (%d, want %d)', [P.R, Want]));
  finally
    D.Free;
  end;
end;

function On15(V: Integer): Boolean;
var
  T: Integer;
begin
  T := (V * 32768 + 32767) div 65535;
  Result := (T * 65535 + 16384) div 32768 = V;
end;

procedure Test16;
var
  D: TImgDocument;
  O: TImgObject;
  R: TRaster16;
  I, Bad: Integer;
  P: PPixel16;
  H: TRaster16;
begin
  D := DocOf(16, 8, Grey(0, 0));
  try
    O := D.AddObject('A');
    for I := 0 to 15 do
    begin
      O.Raster[I, 0] := MakePixel(I * 16, 255 - I * 16, 77, 40 + I * 13);
      O.Raster[I, 1] := MakePixel(I * 7, 30, 200, 255);
    end;
    O := D.AddObject('B');
    O.Raster.Clear(MakePixel(180, 20, 90, 133));
    O.BlendMode := bmMultiply;
    O.Opacity := 201;
    HiSetDocumentDepth(D, 16);
    H := ObjHi(D[1]);
    if H <> nil then H.PixelPtr(3, 0)^.R := 12345;
    R := TRaster16.Create(16, 8);
    try
      HiLayersRender(D, R, IntRect(0, 0, 16, 8));
      Bad := 0;
      for I := 0 to 16 * 8 - 1 do
      begin
        P := R.PixelPtr(I mod 16, I div 16);
        if not (On15(P^.R) and On15(P^.G) and On15(P^.B) and On15(P^.A)) then Inc(Bad);
      end;
      Check(Bad = 0, Format('a 16-bit composite lies on the 15-bit grid (%d pixels off)', [Bad]));
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestBtr8;
var
  D, Back: TImgDocument;
  S: TMemoryStream;
  T: Integer;
  Txt: AnsiString;
begin
  for T := 0 to 1 do
  begin
    D := DocOf(4, 4, Grey(10));
    S := TMemoryStream.Create;
    try
      D.AddObject('L').Raster.Clear(Grey(200, 100));
      D.BlendTrunc8 := T = 1;
      SaveNativeToStream(D, S);
      SetLength(Txt, S.Size);
      Move(S.Memory^, Txt[1], S.Size);
      Check((Pos('BTR8', string(Txt)) > 0) = (T = 1), Format('.fxp: the BTR8 chunk is written only when set (%d)', [T]));
      S.Position := 0;
      Back := LoadNativeFromStream(S);
      try
        Check(Back.BlendTrunc8 = (T = 1), Format('.fxp keeps BlendTrunc8 (%d)', [T]));
      finally
        Back.Free;
      end;
      S.Clear;
      SavePsdToStream(D, S);
      S.Position := 0;
      Back := LoadPsdFromStream(S);
      try
        Check(Back.BlendTrunc8 = (T = 1), Format('PSD re-save keeps BlendTrunc8 (%d)', [T]));
      finally
        Back.Free;
      end;
    finally
      S.Free;
      D.Free;
    end;
  end;
  (* a chunk of a later version keeps bit 0; a short one is ignored *)
  D := DocOf(2, 2, Grey(0));
  try
    LoadBlendTruncChunk(D, TBytes.Create(2, 1, 0), 0, 3);
    Check(D.BlendTrunc8, 'BTR8 version 2: bit 0 read');
    D.BlendTrunc8 := False;
    LoadBlendTruncChunk(D, TBytes.Create(1), 0, 1);
    Check(not D.BlendTrunc8, 'BTR8 too short: ignored');
  finally
    D.Free;
  end;
end;

procedure TestThreads;
var
  D: TImgDocument;
  O: TImgObject;
  R1, R4: TRaster;
  H1, H4: TRaster16;
  X, Y, T: Integer;
  Same: Boolean;
begin
  D := DocOf(64, 300, Grey(0, 0));
  try
    O := D.AddObject('Base');
    for Y := 0 to 299 do
      for X := 0 to 63 do
        O.Raster[X, Y] := MakePixel(X * 4, Y mod 256, 128, (X * 3 + Y) mod 256);
    O := D.AddObject('Clip');
    O.Raster.Clear(MakePixel(30, 200, 90, 180));
    O.BlendMode := bmHardLight;
    SetClipped(D, 2, True);
    O := D.AddObject('Vivid');
    O.Raster.Clear(MakePixel(220, 40, 130, 200));
    O.BlendMode := bmVividLight;
    EnsureObjFx(O).FillOpacity := 150;
    for T := 0 to 1 do
    begin
      if T = 1 then HiSetDocumentDepth(D, 16);
      R1 := TRaster.Create(64, 300);
      R4 := TRaster.Create(64, 300);
      H1 := TRaster16.Create(64, 300);
      H4 := TRaster16.Create(64, 300);
      try
        HiParallelInstall(1);
        D.Composite(R1, False);
        HiLayersRender(D, H1, IntRect(0, 0, 64, 300));
        HiParallelInstall(4);
        D.Composite(R4, False);
        HiLayersRender(D, H4, IntRect(0, 0, 64, 300));
        HiParallelInstall(1);
        Same := CompareMem(R1.PixelPtr(0, 0), R4.PixelPtr(0, 0), 64 * 300 * SizeOf(TPixel));
        Check(Same, Format('%d-bit document: one and four threads give the same composite', [8 + 8 * T]));
        Same := CompareMem(H1.PixelPtr(0, 0), H4.PixelPtr(0, 0), 64 * 300 * SizeOf(TPixel16));
        Check(Same, Format('%d-bit document: one and four threads give the same 16-bit render', [8 + 8 * T]));
      finally
        R1.Free;
        R4.Free;
        H1.Free;
        H4.Free;
      end;
    end;
  finally
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestPremul;
  TestKernels;
  TestClips;
  TestClipStore;
  TestMatte;
  TestSpecialFill;
  Test16;
  TestBtr8;
  TestThreads;
  WriteLn(Format('TestComp15: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
