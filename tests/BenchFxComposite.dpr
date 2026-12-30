program BenchFxComposite;

(*
  FMXPaint - timing of the display compositor (LayersComposite) on a large
  document whose layers have layer effects, in RGB 8 and 16 bits and in
  the Lab and CMYK working spaces, at "fit" (the whole picture) and at
  100 % (a 1600 x 1000 view), on 1 and N threads.

  Usage: BenchFxComposite [width height [threads [kinds]]]
         (default 4000 3000 4 "rgb8,rgb16,lab8,lab16,cmyk8,cmyk16")
         BenchFxComposite --plain ...   the same document without effects

  The document: an opaque background and ten layers of about a third of
  the width with drop shadows, glows, strokes, bevels, satin, overlays and
  inner shadows, in Normal, Multiply, Screen and Overlay; two of them in a
  group with a drop shadow, one clipped to a base with a stroke.
  "cold": the first render (the effects are computed); "warm": the best of
  three renders after it (the effects come from the objects' caches).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgHiBit, ImgLayersHi, ImgHiPar, ImgLayerFx,
  ImgWorkSpace;

var
  Plain: Boolean = False;

function Ticks: Int64;
begin
{$IFDEF FPC}
  Result := GetTickCount64;
{$ELSE}
  Result := TThread.GetTickCount64;
{$ENDIF}
end;

function Blob(D: TImgDocument; const Name: string; W, H, L, T: Integer; const C: TPixel;
  Mode: TBlendMode): TImgObject;
var
  X, Y, A: Integer;
  FX, FY, R: Double;
  P: PPixel;
begin
  Result := TImgObject.Create(Name, W, H);
  Result.Left := L;
  Result.Top := T;
  Result.BlendMode := Mode;
  for Y := 0 to H - 1 do
  begin
    P := Result.Raster.PixelPtr(0, Y);
    FY := (Y + 0.5) / H * 2 - 1;
    for X := 0 to W - 1 do
    begin
      FX := (X + 0.5) / W * 2 - 1;
      R := Sqrt(FX * FX + FY * FY);
      if R >= 1 then A := 0
      else if R < 0.85 then A := 255
      else A := Round((1 - R) / 0.15 * 255);
      P^ := MakePixel(EnsureRange(C.R + (X * 60) div W - 30, 0, 255),
        EnsureRange(C.G + (Y * 60) div H - 30, 0, 255), C.B, A);
      Inc(P);
    end;
  end;
  D.AddObject(Result);
end;

function AddFx(O: TImgObject; K: TFxKind; Size, Dist: Double): TLayerEffect;
begin
  Result := nil;
  if Plain then Exit;
  Result := EnsureObjFx(O).AddNew(K);
  Result.UseGlobal := False;
  Result.Size := Size;
  Result.Distance := Dist;
end;

function BigDoc(W, H: Integer): TImgDocument;
const
  Cols: array[0..9] of TPixel = (
    (B: 40; G: 40; R: 220; A: 255), (B: 40; G: 200; R: 60; A: 255), (B: 220; G: 60; R: 40; A: 255),
    (B: 40; G: 200; R: 200; A: 255), (B: 200; G: 40; R: 200; A: 255), (B: 200; G: 200; R: 40; A: 255),
    (B: 120; G: 120; R: 250; A: 255), (B: 60; G: 160; R: 250; A: 255), (B: 250; G: 120; R: 120; A: 255),
    (B: 90; G: 90; R: 90; A: 255));
  Modes: array[0..9] of TBlendMode = (bmNormal, bmMultiply, bmNormal, bmScreen, bmOverlay, bmNormal,
    bmMultiply, bmNormal, bmNormal, bmNormal);
var
  D: TImgDocument;
  I, X, Y, LW, LH, N: Integer;
  O: TImgObject;
  E: TLayerEffect;
  P: PPixel;
begin
  D := TImgDocument.Create(W, H, clWhitePx);
  for Y := 0 to H - 1 do
  begin
    P := D[0].Raster.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      P^ := MakePixel(180 + (X * 70) div W, 170 + (Y * 80) div H, 150 + ((X + Y) * 60) div (W + H));
      Inc(P);
    end;
  end;
  LW := W * 3 div 10;
  LH := H * 3 div 10;
  for I := 0 to 9 do
  begin
    O := Blob(D, 'Layer ' + IntToStr(I), LW, LH, (I mod 4) * W div 4 + W div 40,
      (I div 4) * H * 3 div 10 + H div 30, Cols[I], Modes[I]);
    case I mod 5 of
      0:
        begin
          AddFx(O, fxDropShadow, 24, 40);
          AddFx(O, fxStroke, 6, 0);
        end;
      1:
        begin
          AddFx(O, fxOuterGlow, 30, 0);
          AddFx(O, fxInnerShadow, 12, 8);
        end;
      2:
        begin
          E := AddFx(O, fxBevel, 16, 0);
          if E <> nil then E.BevelStyle := 1;
          AddFx(O, fxSatin, 14, 10);
        end;
      3:
        begin
          E := AddFx(O, fxColorOverlay, 0, 0);
          if E <> nil then
          begin
            E.Color := MakePixel(255, 160, 0);
            E.Opacity := 35;
          end;
          AddFx(O, fxDropShadow, 16, 20);
        end;
      4:
        begin
          E := AddFx(O, fxGradientOverlay, 0, 0);
          if E <> nil then E.Opacity := 40;
          AddFx(O, fxOuterGlow, 18, 0);
        end;
    end;
  end;
  (* layers 9 and 10 (objects 9, 10) in a group with a shadow *)
  GroupRange(D, 9, 10, 'Group');
  N := D.Count - 1;
  D[N].BlendMode := bmNormal;
  AddFx(D[N], fxDropShadow, 20, 30);
  (* a clipped layer on layer 8 (object 8 has a stroke) *)
  O := TImgObject.Create('Clipped', LW, LH div 2);
  O.Raster.Clear(MakePixel(250, 250, 250, 160));
  O.Left := D[8].Left;
  O.Top := D[8].Top + LH div 4;
  D.InsertObjectAt(9, O);
  SetClipped(D, 9, True);
  AddFx(D[8], fxStroke, 8, 0);
  Result := D;
end;

procedure Bench(const Kind: string; W, H, Threads: Integer);
var
  D: TImgDocument;
  Dest: TRaster;
  T0, Cold, Warm, T: Int64;
  View: TIntRect;
  Pass, Th, K: Integer;
  Icc: TBytes;
begin
  D := BigDoc(W, H);
  Dest := TRaster.Create(W, H);
  try
    Icc := nil;
    if Pos('lab', Kind) = 1 then SetDocWorkSpace(D, wsLab, Icc);
    if Pos('cmyk', Kind) = 1 then SetDocWorkSpace(D, wsCmyk, Icc);
    if Pos('16', Kind) > 0 then HiSetDocumentDepth(D, 16);
    View := IntRect(W div 4, H * 3 div 10, W div 4 + 1600, H * 3 div 10 + 1000);
    for Th := 0 to 1 do
    begin
      if Th = 0 then HiParallelInstall(1) else HiParallelInstall(Threads);
      for Pass := 0 to 1 do
      begin
        (* the effects' caches are dropped: the first render is cold *)
        for K := 0 to D.Count - 1 do
          if ObjFx(D[K]) <> nil then ObjFx(D[K]).DropCache;
        Cold := 0;
        Warm := High(Int64);
        for K := 0 to 3 do
        begin
          T0 := Ticks;
          if Pass = 0 then LayersComposite(D, Dest, IntRect(0, 0, W, H), False)
          else LayersComposite(D, Dest, View, False);
          T := Ticks - T0;
          if K = 0 then Cold := T else Warm := Min(Warm, T);
        end;
        if Pass = 0 then Write(Format('%-7s fit  ', [Kind])) else Write(Format('%-7s 100%% ', [Kind]));
        if Th = 0 then Write('1 thread  ') else Write(Format('%d threads', [Threads]));
        WriteLn(Format('   cold %6d ms   warm %6d ms', [Cold, Warm]));
      end;
    end;
    HiParallelInstall(1);
  finally
    Dest.Free;
    D.Free;
  end;
end;

var
  W, H, Threads, A: Integer;
  Kinds: TStringList;
  I: Integer;
begin
  A := 1;
  if (ParamCount >= 1) and (ParamStr(1) = '--plain') then
  begin
    Plain := True;
    A := 2;
  end;
  W := 4000;
  H := 3000;
  Threads := 4;
  Kinds := TStringList.Create;
  try
    Kinds.CommaText := 'rgb8,rgb16,lab8,lab16,cmyk8,cmyk16';
    if ParamCount >= A + 1 then
    begin
      W := StrToInt(ParamStr(A));
      H := StrToInt(ParamStr(A + 1));
    end;
    if ParamCount >= A + 2 then Threads := StrToInt(ParamStr(A + 2));
    if ParamCount >= A + 3 then Kinds.CommaText := ParamStr(A + 3);
    WriteLn(Format('BenchFxComposite: %d x %d, %d threads%s', [W, H, Threads,
      Copy(' (no effects)', 1, Ord(Plain) * 20)]));
    for I := 0 to Kinds.Count - 1 do Bench(Kinds[I], W, H, Threads);
  finally
    Kinds.Free;
  end;
end.
