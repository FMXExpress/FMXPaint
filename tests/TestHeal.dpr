program TestHeal;

(*
  Console tests for ImgHeal: the Poisson solver, the healing and spot
  healing brushes and PatchMatch content-aware fill.
  Prints PASS / FAIL per check and exits with code 1 on any failure.
  "TestHeal bench [file.png]" also times a 1 MP fill in a 12 MP image.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgPaint, ImgHeal, ImgFile, ImgPng;

var
  Failures: Integer = 0;
  Passes: Integer = 0;

procedure Check(Cond: Boolean; const Name: string; const Info: string = '');
begin
  if Cond then
  begin
    Inc(Passes);
    if Info <> '' then WriteLn('PASS  ', Name, '  (', Info, ')')
    else WriteLn('PASS  ', Name);
  end
  else
  begin
    Inc(Failures);
    if Info <> '' then WriteLn('FAIL  ', Name, '  (', Info, ')')
    else WriteLn('FAIL  ', Name);
  end;
end;

function NowMs: Double;
begin
  Result := TThread.GetTickCount64;
end;

function SamePixels(const A, B: TPixelDynArray): Boolean;
var
  I: Integer;
begin
  Result := Length(A) = Length(B);
  if not Result then Exit;
  for I := 0 to High(A) do
    if PInteger(@A[I])^ <> PInteger(@B[I])^ then Exit(False);
end;

(* RMS error over R, G, B where Sel[i] <> 0 *)
function RmsErr(const A, B: TPixelDynArray; const Sel: THealByteArray): Double;
var
  I, N: Integer;
  S: Double;
begin
  S := 0; N := 0;
  for I := 0 to High(A) do
    if Sel[I] <> 0 then
    begin
      S := S + Sqr(A[I].R - B[I].R) + Sqr(A[I].G - B[I].G) + Sqr(A[I].B - B[I].B);
      Inc(N, 3);
    end;
  if N = 0 then Result := 0 else Result := Sqrt(S / N);
end;

(* ---------- Poisson solver ---------- *)

procedure TestSolver;
const
  N = 96;
var
  Kind: THealByteArray;
  U, B, Empty: THealDoubleArray;
  X, Y, I, It, It2: Integer;
  Err, Res, Ex: Double;
  CX, CY: Double;
begin
  Empty := nil;
  (* 1. Laplace on a square: u = x^2 - y^2 + 3xy is discretely harmonic *)
  SetLength(Kind, N * N);
  SetLength(U, N * N);
  for Y := 0 to N - 1 do
    for X := 0 to N - 1 do
    begin
      I := Y * N + X;
      if (X = 0) or (Y = 0) or (X = N - 1) or (Y = N - 1) then
      begin
        Kind[I] := hkKnown;
        U[I] := (Sqr(X - 40.0) - Sqr(Y - 50.0) + 3.0 * (X - 40) * (Y - 50)) / 10;
      end
      else
      begin
        Kind[I] := hkUnknown;
        U[I] := 0;
      end;
    end;
  Res := SolvePoisson(N, N, Kind, U, Empty, 1E-10, 5000, True, It);
  Err := 0;
  for Y := 0 to N - 1 do
    for X := 0 to N - 1 do
    begin
      Ex := (Sqr(X - 40.0) - Sqr(Y - 50.0) + 3.0 * (X - 40) * (Y - 50)) / 10;
      Err := Max(Err, Abs(U[Y * N + X] - Ex));
    end;
  Check(Err < 1E-4, 'Laplace (harmonic quadratic) converges to the analytic solution',
    Format('max error %.2e, %d CG iterations, residual %.1e', [Err, It, Res]));

  (* 2. Poisson with a source term: u = x^2 + y^2, -Lap u = -4, on a disc
        with a ragged border, Dirichlet outside, plus a void corner *)
  CX := N / 2; CY := N / 2;
  SetLength(B, N * N);
  for Y := 0 to N - 1 do
    for X := 0 to N - 1 do
    begin
      I := Y * N + X;
      B[I] := -4;
      if (X < 6) and (Y < 6) then Kind[I] := hkVoid
      else if Sqr(X - CX) + Sqr(Y - CY) < Sqr(40.0) then Kind[I] := hkUnknown
      else Kind[I] := hkKnown;
      if Kind[I] = hkUnknown then U[I] := 0
      else U[I] := (Sqr(X - CX) + Sqr(Y - CY)) / 4;
      B[I] := -4 / 4;
    end;
  Res := SolvePoisson(N, N, Kind, U, B, 1E-10, 5000, True, It);
  Err := 0;
  for Y := 0 to N - 1 do
    for X := 0 to N - 1 do
      if Kind[Y * N + X] = hkUnknown then
        Err := Max(Err, Abs(U[Y * N + X] - (Sqr(X - CX) + Sqr(Y - CY)) / 4));
  Check(Err < 1E-5, 'Poisson (-Lap u = const) on a disc converges to the analytic solution',
    Format('max error %.2e, %d CG iterations, residual %.1e', [Err, It, Res]));

  (* multilevel start needs fewer iterations than a cold CG *)
  for I := 0 to N * N - 1 do if Kind[I] = hkUnknown then U[I] := 0;
  SolvePoisson(N, N, Kind, U, B, 1E-10, 5000, False, It2);
  Check(It < It2, 'multigrid preconditioner: far fewer CG iterations',
    Format('%d vs %d single-level', [It, It2]));
  Check(It < 30, 'multigrid PCG iteration count is small', IntToStr(It));
end;

(* ---------- healing brush vs clone ---------- *)

const
  IW = 240;
  IH = 160;

function GradTex(X, Y: Integer): TPixel;
var
  T, G: Double;
begin
  (* brightness gradient plus a texture with period 8 *)
  G := 30 + 0.6 * X + 0.25 * Y;
  T := 22 * Sin(2 * Pi * X / 8) * Sin(2 * Pi * Y / 8);
  Result := MakePixel(ClampF255(G + T), ClampF255(G * 0.8 + T), ClampF255(G * 0.5 + 40 + T));
end;

function MakeGradDoc(out Truth: TPixelDynArray): TImgDocument;
var
  X, Y: Integer;
begin
  Result := TImgDocument.Create(IW, IH, clWhitePx);
  SetLength(Truth, IW * IH);
  for Y := 0 to IH - 1 do
    for X := 0 to IW - 1 do
    begin
      Truth[Y * IW + X] := GradTex(X, Y);
      Result[0].Raster[X, Y] := Truth[Y * IW + X];
    end;
  (* the scratch: a 3 px red line *)
  for Y := 79 to 81 do
    for X := 150 to 200 do
      Result[0].Raster[X, Y] := MakePixel(230, 20, 20);
end;

procedure StrokeScratch(Doc: TImgDocument; Kind: TToolKind; out Cov: THealByteArray);
var
  E: TBrushEngine;
  S: TBrushSettings;
  Before: TPixelDynArray;
  I: Integer;
begin
  Before := Copy(Doc[0].Raster.Data);
  E := TBrushEngine.Create(Doc);
  try
    E.Tool := Kind;
    S := DefaultBrushSettings;
    S.Size := 11;
    S.Hardness := 1;
    S.Spacing := 0.1;
    E.Settings := S;
    E.SetCloneSource(150 - 120, 80);   (* 120 px left: same texture phase, darker *)
    E.StrokeBegin(150, 80);
    E.StrokeTo(200, 80);
    E.StrokeEnd;
  finally
    E.Free;
  end;
  SetLength(Cov, IW * IH);
  for I := 0 to IW * IH - 1 do
    Cov[I] := Ord(PInteger(@Before[I])^ <> PInteger(@Doc[0].Raster.Data[I])^);
end;

(* the source overlaps the blemish: what it copies in stays local and does
   not wash out the rest of the stroke *)
procedure TestHealBadSource;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  S: TBrushSettings;
  X, Y, Worst, D: Integer;
begin
  Doc := TImgDocument.Create(120, 80, MakePixel(150, 150, 150));
  try
    for Y := 38 to 42 do
      for X := 30 to 90 do
        Doc[0].Raster[X, Y] := MakePixel(0, 0, 0);
    E := TBrushEngine.Create(Doc);
    try
      E.Tool := tkHeal;
      S := DefaultBrushSettings;
      S.Size := 21;
      S.Hardness := 1;
      S.Spacing := 0.1;
      E.Settings := S;
      E.SetCloneSource(40, 29);          (* 11 px up: the border below the stroke samples the bar *)
      E.StrokeBegin(40, 40);
      E.StrokeTo(80, 40);
      E.StrokeEnd;
    finally
      E.Free;
    end;
    (* rows 31..37 have a clean source (rows 20..26) and lie in the stroke *)
    Worst := 0;
    for Y := 31 to 37 do
      for X := 45 to 75 do
      begin
        D := Abs(Doc[0].Raster[X, Y].G - 150);
        if D > Worst then Worst := D;
      end;
    Check(Worst <= 12, 'healing with a source overlapping the blemish stays local',
      Format('max deviation %d where the source is clean', [Worst]));
  finally
    Doc.Free;
  end;
end;

(* a long, wide spot-heal stroke takes the tiled path (source offset per
   tile plus Poisson blend) *)
procedure TestSpotHealLarge;
const
  LW = 640; LH = 320;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  S: TBrushSettings;
  Truth, Dmg: TPixelDynArray;
  Cov: THealByteArray;
  X, Y, N, Outside: Integer;
  G, T, T0, ErrD, ErrH: Double;
begin
  Doc := TImgDocument.Create(LW, LH, clWhitePx);
  try
    SetLength(Truth, LW * LH);
    for Y := 0 to LH - 1 do
      for X := 0 to LW - 1 do
      begin
        G := 50 + 0.2 * X + 0.15 * Y;
        T := 20 * Sin(2 * Pi * X / 8) * Sin(2 * Pi * Y / 8);
        Truth[Y * LW + X] := MakePixel(ClampF255(G + T), ClampF255(G * 0.8 + T), ClampF255(G * 0.6 + 30 + T));
        Doc[0].Raster[X, Y] := Truth[Y * LW + X];
      end;
    (* a red band 12 px high *)
    for Y := 154 to 165 do
      for X := 80 to 560 do
        Doc[0].Raster[X, Y] := MakePixel(220, 30, 30);
    Dmg := Copy(Doc[0].Raster.Data);
    E := TBrushEngine.Create(Doc);
    try
      E.Tool := tkSpotHeal;
      S := DefaultBrushSettings;
      S.Size := 100;
      S.Hardness := 1;
      S.Spacing := 0.1;
      E.Settings := S;
      T0 := NowMs;
      E.StrokeBegin(80, 160);
      E.StrokeTo(560, 160);
      E.StrokeEnd;
      T0 := NowMs - T0;
    finally
      E.Free;
    end;
    SetLength(Cov, LW * LH);
    N := 0; Outside := 0;
    for Y := 0 to LH - 1 do
      for X := 0 to LW - 1 do
        if PInteger(@Dmg[Y * LW + X])^ <> PInteger(@Doc[0].Raster.Data[Y * LW + X])^ then
        begin
          Inc(N);
          if Abs(Y - 160) > 51 then Inc(Outside);
        end;
    for Y := 154 to 165 do
      for X := 80 to 560 do
        Cov[Y * LW + X] := 1;
    ErrD := RmsErr(Dmg, Truth, Cov);
    ErrH := RmsErr(Doc[0].Raster.Data, Truth, Cov);
    if GetEnvironmentVariable('HEAL_DUMP') <> '' then
      SaveRasterToFile(Doc[0].Raster, GetEnvironmentVariable('HEAL_DUMP') + '_spotlarge.png');
    Check((N > 0) and (Outside = 0) and (HealLastStats.Levels = 0),
      'large spot heal uses tiles and stays inside the stroke',
      Format('%d pixels changed, %d outside', [N, Outside]));
    Check(ErrH < ErrD / 10, 'large spot heal removes the band',
      Format('RMS on the band: damaged %.2f, healed %.2f, %.0f ms', [ErrD, ErrH, T0]));
  finally
    Doc.Free;
  end;
end;

procedure TestHealBrush;
var
  DC, DH, DS: TImgDocument;
  Truth, Dmg: TPixelDynArray;
  CovC, CovH, Sel: THealByteArray;
  EClone, EHeal, EDmg, ESpot: Double;
  I, X, Y, Outside: Integer;
  T0: Double;
  Raster: TRaster;
  Orig: TPixelDynArray;
  Cov: THealByteArray;
  R: TIntRect;
begin
  DC := MakeGradDoc(Truth);
  DH := MakeGradDoc(Truth);
  DS := MakeGradDoc(Truth);
  try
    Dmg := Copy(DC[0].Raster.Data);
    StrokeScratch(DC, tkClone, CovC);
    StrokeScratch(DH, tkHeal, CovH);
    SetLength(Sel, IW * IH);
    for Y := 70 to 90 do
      for X := 140 to 210 do Sel[Y * IW + X] := 1;
    EDmg := RmsErr(Dmg, Truth, Sel);
    EClone := RmsErr(DC[0].Raster.Data, Truth, Sel);
    EHeal := RmsErr(DH[0].Raster.Data, Truth, Sel);
    Check(EHeal < EClone / 3, 'healing error is far below cloning error',
      Format('RMS damaged %.2f, clone %.2f, heal %.2f', [EDmg, EClone, EHeal]));
    Check(EHeal < 3, 'healing restores the gradient image', Format('RMS %.2f', [EHeal]));
    Outside := 0;
    for I := 0 to IW * IH - 1 do
      if (Sel[I] = 0) and (PInteger(@DH[0].Raster.Data[I])^ <> PInteger(@Dmg[I])^) then Inc(Outside);
    Check(Outside = 0, 'healing changes nothing away from the stroke', IntToStr(Outside));

    (* spot healing: no source *)
    DS.ActiveIndex := 0;
    StrokeScratch(DS, tkSpotHeal, CovC);
    ESpot := RmsErr(DS[0].Raster.Data, Truth, Sel);
    Check(ESpot < EDmg / 4, 'spot healing removes the scratch',
      Format('RMS damaged %.2f, spot heal %.2f', [EDmg, ESpot]));
  finally
    DC.Free; DH.Free; DS.Free;
  end;

  (* healing respects the selection: only the upper half of the scratch *)
  DH := MakeGradDoc(Truth);
  try
    for Y := 0 to 79 do
      for X := 0 to IW - 1 do DH.Mask[X, Y] := 255;
    Dmg := Copy(DH[0].Raster.Data);
    StrokeScratch(DH, tkHeal, CovH);
    Outside := 0;
    for Y := 80 to IH - 1 do
      for X := 0 to IW - 1 do
        if PInteger(@DH[0].Raster.Data[Y * IW + X])^ <> PInteger(@Dmg[Y * IW + X])^ then Inc(Outside);
    Check(Outside = 0, 'healing leaves unselected pixels alone', IntToStr(Outside));
    Outside := 0;
    for Y := 70 to 79 do
      for X := 140 to 210 do
        if PInteger(@DH[0].Raster.Data[Y * IW + X])^ <> PInteger(@Dmg[Y * IW + X])^ then Inc(Outside);
    Check(Outside > 100, 'healing changes the selected part', IntToStr(Outside));
  finally
    DH.Free;
  end;

  (* interactive timing: one 200 px dab region *)
  Raster := TRaster.Create(800, 600);
  try
    for Y := 0 to 599 do
      for X := 0 to 799 do Raster[X, Y] := GradTex(X, Y);
    Orig := Copy(Raster.Data);
    SetLength(Cov, 800 * 600);
    for Y := 0 to 599 do
      for X := 0 to 799 do
        if Sqr(X - 500) + Sqr(Y - 300) < Sqr(100) then Cov[Y * 800 + X] := 255;
    T0 := NowMs;
    R := HealRaster(Raster, Orig, Cov, -300, 0);
    T0 := NowMs - T0;
    Check(not RectIsEmpty(R), 'heal of a 200 px dab region',
      Format('%.0f ms, %d CG iterations, residual %.1e', [T0, HealLastStats.Iterations, HealLastStats.Residual]));
  finally
    Raster.Free;
  end;
end;

(* ---------- PatchMatch ---------- *)

const
  PW = 160;
  PH = 140;

function PeriodicTex(X, Y: Integer): TPixel;
begin
  Result := MakePixel(Round(128 + 90 * Sin(2 * Pi * X / 10)),
    Round(128 + 90 * Cos(2 * Pi * Y / 12)),
    ((X + 2 * Y) mod 10) * 22 + 20);
end;

procedure DumpPx(const Px: TPixelDynArray; const FN: string);
var
  R: TRaster;
  I: Integer;
begin
  R := TRaster.Create(PW, PH);
  try
    for I := 0 to PW * PH - 1 do R.Data[I] := Px[I];
    SaveRasterToFile(R, FN);
  finally
    R.Free;
  end;
end;

procedure MakeTexture(out Px: TPixelDynArray; out Hole, Src: THealByteArray);
var
  X, Y: Integer;
begin
  SetLength(Px, PW * PH);
  SetLength(Hole, PW * PH);
  SetLength(Src, PW * PH);
  for Y := 0 to PH - 1 do
    for X := 0 to PW - 1 do
    begin
      Px[Y * PW + X] := PeriodicTex(X, Y);
      Src[Y * PW + X] := 1;
      if (X >= 55) and (X < 100) and (Y >= 50) and (Y < 90) then
      begin
        Hole[Y * PW + X] := 1;
        Px[Y * PW + X] := MakePixel(255, 0, 255);   (* garbage that must not leak *)
      end;
    end;
end;

function NNFValid(const NNF: THealIntArray; const Hole, Src: THealByteArray; out Bad: Integer): Integer;
var
  I, C, CX, CY, X, Y: Integer;
begin
  Result := 0; Bad := 0;
  for I := 0 to High(NNF) do
  begin
    C := NNF[I];
    if C < 0 then Continue;
    Inc(Result);
    CX := C mod PW; CY := C div PW;
    for Y := CY - HealPatchRadius to CY + HealPatchRadius do
      for X := CX - HealPatchRadius to CX + HealPatchRadius do
        if (X < 0) or (Y < 0) or (X >= PW) or (Y >= PH) or (Hole[Y * PW + X] <> 0) or
          (Src[Y * PW + X] = 0) then
        begin
          Inc(Bad);
          Exit;
        end;
  end;
end;

procedure TestPatchMatch;
var
  Px, P1, P2, P3, P4, Truth: TPixelDynArray;
  Hole, Src, Ring: THealByteArray;
  NNF: THealIntArray;
  I, X, Y, Bad, NT, Diff: Integer;
  E1, E2: Double;
  T0: Double;
  OK: Boolean;
  SaveThreads: Integer;
  Doc: TImgDocument;
  Obj: TImgObject;
  Opt: TContentFillOptions;
  Before: TPixelDynArray;
begin
  MakeTexture(Px, Hole, Src);
  SetLength(Truth, PW * PH);
  for Y := 0 to PH - 1 do
    for X := 0 to PW - 1 do Truth[Y * PW + X] := PeriodicTex(X, Y);

  SaveThreads := HealThreads;
  HealThreads := 4;
  P1 := Copy(Px);
  T0 := NowMs;
  OK := InpaintPatchMatchEx(PW, PH, P1, Hole, Src, False, 7, nil, NNF);
  T0 := NowMs - T0;
  E1 := RmsErr(P1, Truth, Hole);
  Check(OK and (E1 < 6), 'PatchMatch fills a hole in a periodic texture',
    Format('RMS %.2f in the hole, %d levels, %.0f ms', [E1, HealLastStats.Levels, T0]));
  NT := NNFValid(NNF, Hole, Src, Bad);
  Check((NT > 0) and (Bad = 0), 'no source patch overlaps the hole or leaves the image',
    Format('%d targets, %d bad', [NT, Bad]));
  Diff := 0;
  for I := 0 to PW * PH - 1 do
    if (Hole[I] = 0) and (PInteger(@P1[I])^ <> PInteger(@Px[I])^) then Inc(Diff);
  Check(Diff = 0, 'pixels outside the hole are unchanged', IntToStr(Diff));

  P2 := Copy(Px);
  P2[60 * PW + 70] := MakePixel(1, 2, 3);
  for I := 0 to PW * PH - 1 do
    if Hole[I] <> 0 then P2[I] := MakePixel(I mod 256, (I div 7) mod 256, 0);
  InpaintPatchMatch(PW, PH, P2, Hole, Src, False, 7, nil);
  Check(SamePixels(P1, P2), 'result does not depend on the old hole content');

  P3 := Copy(Px);
  HealThreads := 1;
  InpaintPatchMatch(PW, PH, P3, Hole, Src, False, 7, nil);
  HealThreads := 4;
  Check(SamePixels(P1, P3), 'deterministic for a seed: 1 thread = 4 threads');

  P4 := Copy(Px);
  InpaintPatchMatch(PW, PH, P4, Hole, Src, False, 8, nil);
  E2 := RmsErr(P4, Truth, Hole);
  Check(E2 < 6, 'another seed also fills well', Format('RMS %.2f', [E2]));

  P4 := Copy(Px);
  OK := InpaintPatchMatchEx(PW, PH, P4, Hole, Src, True, 7, nil, NNF);
  E2 := RmsErr(P4, Truth, Hole);
  Check(OK and (E2 < 6), 'colour adaptation on: fills a hole in a periodic texture',
    Format('RMS %.2f', [E2]));

  (* sampling restricted to a 12 px ring around the hole *)
  SetLength(Ring, PW * PH);
  for Y := 0 to PH - 1 do
    for X := 0 to PW - 1 do
      Ring[Y * PW + X] := Ord((X >= 55 - 16) and (X < 100 + 16) and (Y >= 50 - 16) and (Y < 90 + 16));
  P4 := Copy(Px);
  OK := InpaintPatchMatchEx(PW, PH, P4, Hole, Ring, False, 3, nil, NNF);
  NT := NNFValid(NNF, Hole, Ring, Bad);
  if GetEnvironmentVariable('HEAL_DUMP') <> '' then DumpPx(P4, GetEnvironmentVariable('HEAL_DUMP') + '_ring.png');
  Check(OK and (NT > 0) and (Bad = 0) and (RmsErr(P4, Truth, Hole) < 20), 'source patches stay inside the sampling area',
    Format('%d targets, %d bad, RMS %.2f', [NT, Bad, RmsErr(P4, Truth, Hole)]));

  (* nothing to sample: fails, leaves the pixels alone *)
  for I := 0 to PW * PH - 1 do Ring[I] := 0;
  P4 := Copy(Px);
  OK := InpaintPatchMatch(PW, PH, P4, Hole, Ring, False, 3, nil);
  Check(not OK and SamePixels(P4, Px), 'empty sampling area: no change');

  (* document level: object with an offset, feathered selection *)
  Doc := TImgDocument.Create(PW + 20, PH + 10, clWhitePx);
  try
    Obj := Doc.AddObject('tex');
    Obj.Raster.SetSize(PW, PH);
    Obj.Left := 20; Obj.Top := 10;
    for I := 0 to PW * PH - 1 do Obj.Raster.Data[I] := Px[I];
    Doc.ActiveIndex := Doc.Count - 1;
    for Y := 50 to 89 do
      for X := 55 to 99 do Doc.Mask[X + 20, Y + 10] := 255;
    Doc.Mask[54 + 20, 70 + 10] := 128;
    Before := Copy(Obj.Raster.Data);
    Opt := DefaultContentFillOptions;
    Opt.Sampling := fsAroundSelection;
    Opt.Margin := 30;
    OK := ContentAwareFillDoc(Doc, Opt, nil);
    E1 := RmsErr(Obj.Raster.Data, Truth, Hole);
    Diff := 0;
    for Y := 0 to PH - 1 do
      for X := 0 to PW - 1 do
        if (Doc.Mask[X + 20, Y + 10] = 0) and
          (PInteger(@Obj.Raster.Data[Y * PW + X])^ <> PInteger(@Before[Y * PW + X])^) then Inc(Diff);
    Check(OK and (E1 < 8) and (Diff = 0), 'content-aware fill of the active object honours the selection',
      Format('RMS %.2f, %d changed outside', [E1, Diff]));
  finally
    Doc.Free;
  end;
  HealThreads := SaveThreads;
end;

(* ---------- benchmark ---------- *)

procedure Bench(const FileName: string);
var
  R: TRaster;
  Px: TPixelDynArray;
  Hole, Src: THealByteArray;
  X, Y, W, H, N: Integer;
  T0: Double;
  M: TMask;
  Opt: TContentFillOptions;
begin
  if FileName <> '' then R := LoadRasterFromFile(FileName)
  else
  begin
    R := TRaster.Create(4032, 3024);
    for Y := 0 to R.Height - 1 do
      for X := 0 to R.Width - 1 do R[X, Y] := GradTex(X, Y);
  end;
  try
    W := R.Width; H := R.Height;
    M := TMask.Create(W, H);
    try
      N := 0;
      for Y := 0 to H - 1 do
        for X := 0 to W - 1 do
          if Sqr((X - W * 0.45) / 620) + Sqr((Y - H * 0.5) / 520) < 1 then
          begin
            M[X, Y] := 255;
            Inc(N);
          end;
      Opt := DefaultContentFillOptions;
      T0 := NowMs;
      ContentAwareFill(R, M, 0, 0, Opt, nil);
      T0 := NowMs - T0;
      WriteLn(Format('BENCH  %d x %d image, %.2f MP hole, %d threads: %.2f s (levels %d)',
        [W, H, N / 1E6, HealThreads, T0 / 1000, HealLastStats.Levels]));
      Opt.Sampling := fsAroundSelection;
      Opt.Margin := 200;
      T0 := NowMs;
      ContentAwareFill(R, M, 0, 0, Opt, nil);
      WriteLn(Format('BENCH  around selection (200 px): %.2f s (levels %d)', [(NowMs - T0) / 1000, HealLastStats.Levels]));
      SaveRasterToFile(R, ChangeFileExt(FileName, '') + '_caf.png');
    finally
      M.Free;
    end;
  finally
    R.Free;
  end;
  Px := nil; Hole := nil; Src := nil;
end;

begin
  HealThreads := 0;
  TestSolver;
  TestHealBrush;
  TestHealBadSource;
  TestSpotHealLarge;
  TestPatchMatch;
  if (ParamCount >= 1) and SameText(ParamStr(1), 'bench') then
  begin
    HealThreads := StrToIntDef(ParamStr(3), 4);
    Bench(ParamStr(2));
  end;
  WriteLn(Format('TestHeal: %d passed, %d failed', [Passes, Failures]));
  if Failures > 0 then Halt(1);
end.
