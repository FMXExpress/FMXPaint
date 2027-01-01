program TestAnim;

(*
  FMXPaint - animation engine tests (console).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestAnim.dpr
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgAnim;

var
  Passed, Failed: Integer;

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

function SamePx(const A, B: TPixel): Boolean;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B) and (A.A = B.A);
end;

function Near(const A, B: TPixel; Tol: Integer): Boolean;
begin
  Result := (Abs(A.R - B.R) <= Tol) and (Abs(A.G - B.G) <= Tol) and
    (Abs(A.B - B.B) <= Tol) and (Abs(A.A - B.A) <= Tol);
end;

(* background + square sprite frames at different positions *)
function MakeSpriteDoc(Frames: Integer; KeepBg: Boolean): TImgDocument;
var
  I: Integer;
  O: TImgObject;
begin
  Result := TImgDocument.Create(64, 48, MakePixel(20, 40, 200));
  Result[0].Name := 'Background';
  for I := 0 to Frames - 1 do
  begin
    O := TImgObject.Create('Frame ' + IntToStr(I + 1), 10, 10);
    O.Raster.Clear(MakePixel(250, 220, 0));
    O.Left := 5 + I * 8;
    O.Top := 10;
    Result.ActiveIndex := Result.Count - 1;
    Result.AddObject(O);
    AnimSetFrameDelay(O, 50 + I * 10);
  end;
  AnimSetKeepBackground(Result, KeepBg);
end;

procedure TestTags;
var
  B: string;
  T: TAnimTags;
  O: TImgObject;
begin
  AnimParseName('Frame 3 [120ms]', B, T);
  Check((B = 'Frame 3') and T.HasDelay and (T.DelayMs = 120), 'parse delay');
  AnimParseName('Background [loop 2] [bg] [80ms]', B, T);
  Check((B = 'Background') and T.HasLoop and (T.LoopCount = 2) and T.KeepBackground
    and (T.DelayMs = 80), 'parse multi tags any order');
  Check(AnimBuildName(B, T) = 'Background [80ms] [loop 2] [bg]', 'build canonical order');
  AnimParseName('Logo [draft]', B, T);
  Check((B = 'Logo [draft]') and not T.HasDelay, 'foreign tag kept in name');
  AnimParseName('Plain', B, T);
  Check((B = 'Plain') and (T.DelayMs = AnimDefaultDelayMs) and not T.HasLoop, 'no tags');
  AnimParseName('Odd [loop x]', B, T);
  Check(B = 'Odd [loop x]', 'bad loop tag not parsed');
  O := TImgObject.Create('Frame 1 [draft]', 2, 2);
  try
    Check(AnimFrameDelay(O) = 100, 'default delay');
    AnimSetFrameDelay(O, 250);
    Check(O.Name = 'Frame 1 [draft] [250ms]', 'set delay keeps name: ' + O.Name);
    AnimSetFrameDelay(O, 120);
    Check((O.Name = 'Frame 1 [draft] [120ms]') and (AnimFrameDelay(O) = 120), 'rewrite delay');
    AnimSetFrameDelay(O, 1);
    Check(AnimFrameDelay(O) = AnimMinDelayMs, 'delay clamped');
    Check(AnimBaseName(O.Name) = 'Frame 1 [draft]', 'base name');
  finally
    O.Free;
  end;
end;

procedure TestModel;
var
  D: TImgDocument;
begin
  D := MakeSpriteDoc(3, False);
  try
    Check(AnimFrameCount(D) = 4, 'frames incl. object 0');
    Check(AnimFrameObjectIndex(D, 0) = 0, 'frame 0 = obj 0');
    AnimSetKeepBackground(D, True);
    Check(AnimKeepBackground(D), 'bg flag set');
    Check(Pos('[bg]', D[0].Name) > 0, 'bg flag stored in name');
    Check(AnimFrameCount(D) = 3, 'bg mode frame count');
    Check(AnimFrameObjectIndex(D, 0) = 1, 'bg mode frame 0 = obj 1');
    Check(AnimFrameOfObject(D, 0) = -1, 'bg is not a frame');
    Check(AnimFrameOfObject(D, 3) = 2, 'frame of obj 3');
    Check(AnimTotalMs(D) = 50 + 60 + 70, 'total ms');
    Check(Abs(AnimNominalFps(D) - 3000 / 180) < 0.001, 'fps');
    Check(AnimLoopCount(D) = 0, 'default loop');
    AnimSetLoopCount(D, 3);
    Check((AnimLoopCount(D) = 3) and AnimKeepBackground(D), 'loop stored');
    Check(D[0].Name = 'Background [loop 3] [bg]', 'obj0 name ' + D[0].Name);
  finally
    D.Free;
  end;
end;

procedure TestRender;
var
  D: TImgDocument;
  R: TRaster;
begin
  D := MakeSpriteDoc(3, True);
  R := TRaster.Create(0, 0);
  try
    AnimRenderFrame(D, 1, R);
    Check((R.Width = 64) and (R.Height = 48), 'render size');
    Check(SamePx(R[0, 0], MakePixel(20, 40, 200)), 'bg drawn');
    Check(SamePx(R[13 + 2, 12], MakePixel(250, 220, 0)), 'frame 1 sprite drawn');
    Check(SamePx(R[6, 12], MakePixel(20, 40, 200)), 'frame 0 sprite not drawn in frame 1');
    AnimSetKeepBackground(D, False);
    AnimRenderFrame(D, 2, R); (* = object 2 (Frame 2) alone *)
    Check(R[0, 0].A = 0, 'no bg when mode off');
    Check(SamePx(R[14, 12], MakePixel(250, 220, 0)), 'object alone');
    AnimSetKeepBackground(D, True);
    D[0].Visible := False;
    AnimRenderFrame(D, 0, R);
    Check(R[0, 0].A = 0, 'hidden bg not drawn');
    D[0].Visible := True;
    (* onion: frame 1, previous ghost at 50% *)
    AnimRenderOnion(D, 1, R, 1, 1, 128);
    Check(Near(R[6, 12], LerpPixel(MakePixel(20, 40, 200), MakePixel(250, 220, 0), 128), 2),
      'onion prev ghost');
    Check(SamePx(R[15, 12], MakePixel(250, 220, 0)), 'onion current full');
    Check(Near(R[30, 12], LerpPixel(MakePixel(20, 40, 200), MakePixel(250, 220, 0), 128), 2),
      'onion next ghost');
    Check(SamePx(R[50, 30], MakePixel(20, 40, 200)), 'onion untouched area');
  finally
    R.Free;
    D.Free;
  end;
end;

procedure TestEditing;
var
  D: TImgDocument;
  Idx, F: Integer;
begin
  D := MakeSpriteDoc(2, True);
  try
    D.ActiveIndex := 2;
    Idx := AnimAddFrame(D);
    Check((Idx = 3) and (D.Count = 4), 'add frame position');
    Check(AnimBaseName(D[3].Name) = 'Frame 3', 'add frame name ' + D[3].Name);
    Check(AnimFrameDelay(D[3]) = 60, 'add frame copies delay');
    Check(D[3].Left = D[2].Left, 'add frame duplicates');
    D[3].Left := 40;
    F := AnimMoveFrame(D, 2, -1);
    Check((F = 1) and (D[2].Left = 40) and (D.ActiveIndex = 2), 'move frame left');
    F := AnimMoveFrame(D, 0, -1);
    Check((F = 0) and (AnimBaseName(D[0].Name) = 'Background'), 'bg never moved');
    Check(AnimDeleteFrame(D, 1), 'delete frame');
    Check((D.Count = 3) and (AnimFrameCount(D) = 2), 'after delete');
    Check(AnimDeleteFrame(D, 1) and not AnimDeleteFrame(D, 0), 'last frame kept');
    Check(AnimKeepBackground(D), 'bg kept');
  finally
    D.Free;
  end;
  (* no-bg mode: deleting / moving frame 0 keeps the document tags *)
  D := MakeSpriteDoc(2, False);
  try
    AnimSetLoopCount(D, 4);
    AnimMoveFrame(D, 0, 1);
    Check((AnimLoopCount(D) = 4) and (AnimBaseName(D[0].Name) = 'Frame 1'), 'loop follows index 0');
    Check(Pos('[loop', D[1].Name) = 0, 'loop tag removed from moved object');
    AnimDeleteFrame(D, 0);
    Check(AnimLoopCount(D) = 4, 'loop survives delete of frame 0');
  finally
    D.Free;
  end;
end;

procedure TestTween;
var
  D: TImgDocument;
  N: Integer;
  O: TImgObject;
  R: TRaster;
  P: TPixel;
begin
  D := MakeSpriteDoc(2, True);
  try
    D[2].Left := 45;
    Check(AnimSameImage(D[1], D[2]), 'same image detected');
    N := AnimTween(D, 1, 2, 3, atmAuto);
    Check((N = 3) and (D.Count = 6), 'tween inserted');
    Check((D[2].Left = 5 + 10) and (D[3].Left = 25) and (D[4].Left = 35) and (D[5].Left = 45),
      Format('tween positions %d %d %d', [D[2].Left, D[3].Left, D[4].Left]));
    Check((D[2].Raster.Width = 10) and (D[3].Top = 10), 'position tween keeps raster');
    Check(AnimFrameDelay(D[3]) = 55, 'tween delay interpolated');
    Check(AnimBaseName(D[2].Name) = 'Tween 1', 'tween name');
  finally
    D.Free;
  end;
  (* cross-fade red -> blue full-size objects *)
  D := TImgDocument.Create(8, 8, MakePixel(255, 0, 0));
  try
    O := TImgObject.Create('B', 8, 8);
    O.Raster.Clear(MakePixel(0, 0, 255));
    D.AddObject(O);
    Check(not AnimSameImage(D[0], D[1]), 'different images');
    N := AnimTween(D, 0, 1, 1, atmAuto);
    Check((N = 1) and (D.Count = 3), 'crossfade inserted');
    P := D[1].Raster[3, 3];
    Check((Abs(P.R - 128) <= 1) and (Abs(P.B - 128) <= 1) and (P.A = 255), 'crossfade midpoint');
    (* fade from opaque to transparent keeps colour (premultiplied) *)
    D[2].Raster.Clear(clTransparentPx);
    N := AnimTween(D, 0, 2, 1, atmCrossFade);
    P := D[1].Raster[0, 0];
    Check((P.R = 255) and (P.B = 0) and (Abs(P.A - 128) <= 1), 'fade to transparent');
    R := TRaster.Create(0, 0);
    try
      AnimRenderFrame(D, 1, R);
      Check(R[0, 0].A > 100, 'tween frame renders');
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
  (* cross-fade of offset objects covers the union rect *)
  D := TImgDocument.Create(40, 20, clWhitePx);
  try
    O := TImgObject.Create('A', 5, 5); O.Raster.Clear(clBlackPx); O.Left := 2; O.Top := 2;
    D.AddObject(O);
    O := TImgObject.Create('B', 6, 6); O.Raster.Clear(MakePixel(0, 255, 0)); O.Left := 30; O.Top := 10;
    D.AddObject(O);
    AnimTween(D, 1, 2, 1, atmAuto);
    Check((D[2].Left = 2) and (D[2].Top = 2) and (D[2].Raster.Width = 34) and (D[2].Raster.Height = 14),
      'union rect');
    Check(Abs(D[2].Raster[0, 0].A - 128) <= 1, 'half of A');
    Check(D[2].Raster[10, 0].A = 0, 'outside both');
  finally
    D.Free;
  end;
end;

function DecodeBack(M: TMemoryStream): TGifAnimation;
begin
  Result := TGifAnimation.Create;
  M.Position := 0;
  Result.LoadFromStream(M);
end;

procedure TestExport;
var
  D: TImgDocument;
  Opts: TAnimExportOptions;
  St, St2: TAnimExportStats;
  A, B: TGifAnimation;
  M: TMemoryStream;
  R: TRaster;
  I, X, Y, Bad: Integer;
  SizeOpt, SizeFull: Int64;
  P: PPixel;
begin
  D := MakeSpriteDoc(4, True);
  AnimSetLoopCount(D, 2);
  M := TMemoryStream.Create;
  R := TRaster.Create(0, 0);
  try
    Opts := AnimDefaultExportOptions;
    A := AnimBuildGif(D, Opts, St);
    try
      Check(A.FrameCount = 4, 'gif frames');
      Check(not St.Transparent and St.ExactColors and St.SharedPalette, 'opaque exact shared');
      Check((A.Frame(0).Raster.Width = 64) and (A.Frame(0).Raster.Height = 48), 'first frame full');
      (* frame 1 vs 0: sprite moved from x 5..14 to 13..22 -> changed 5..22, y 10..19 *)
      Check((A.Frame(1).Left = 5) and (A.Frame(1).Top = 10) and (A.Frame(1).Raster.Width = 18)
        and (A.Frame(1).Raster.Height = 10), Format('delta rect %d,%d %dx%d', [A.Frame(1).Left,
        A.Frame(1).Top, A.Frame(1).Raster.Width, A.Frame(1).Raster.Height]));
      Check(St.PixelsWritten < St.PixelsFull div 2, 'delta saves pixels');
      Check((A.LoopCount = 2) and (A.Frame(2).DelayMs = 70), 'loop/delay passed');
    finally
      A.Free;
    end;
    AnimEncodeGif(D, Opts, M, St);
    Check(St.Bytes = M.Size, 'stats bytes');
    B := DecodeBack(M);
    try
      Check(B.FrameCount = 4, 'decoded frame count');
      Bad := 0;
      for I := 0 to 3 do
      begin
        AnimRenderFrame(D, I, R);
        for Y := 0 to 47 do
          for X := 0 to 63 do
            if not SamePx(R[X, Y], B.Frame(I).Raster[X, Y]) then Inc(Bad);
      end;
      Check(Bad = 0, 'delta GIF decodes to exact frames, bad=' + IntToStr(Bad));
      Check((B.LoopCount = 2) and (B.Frame(3).DelayMs = 80), 'decoded loop/delay');
    finally
      B.Free;
    end;
    SizeOpt := AnimEstimateGifSize(D, Opts);
    Opts.Optimize := False;
    SizeFull := AnimEstimateGifSize(D, Opts);
    Check(SizeOpt < SizeFull, Format('optimised smaller %d < %d', [SizeOpt, SizeFull]));
    Check(SizeOpt = M.Size, 'estimate = encoded size');
  finally
    R.Free;
    M.Free;
    D.Free;
  end;

  (* many colours: gradient background, shared quantised palette *)
  D := MakeSpriteDoc(3, True);
  M := TMemoryStream.Create;
  R := TRaster.Create(0, 0);
  try
    for Y := 0 to 47 do
    begin
      P := D[0].Raster.PixelPtr(0, Y);
      for X := 0 to 63 do
      begin
        P^ := MakePixel(X * 4, Y * 5, (X * Y) and 255);
        Inc(P);
      end;
    end;
    Opts := AnimDefaultExportOptions;
    Opts.MaxColors := 64;
    Opts.Dither := gdOrdered;
    AnimEncodeGif(D, Opts, M, St);
    Check(not St.ExactColors and St.SharedPalette, 'quantised shared palette');
    B := DecodeBack(M);
    try
      Check(B.FrameCount = 3, 'q frame count');
      Bad := 0;
      for I := 0 to 2 do
      begin
        AnimRenderFrame(D, I, R);
        for Y := 0 to 47 do
          for X := 0 to 63 do
            if not Near(R[X, Y], B.Frame(I).Raster[X, Y], 60) then Inc(Bad);
      end;
      Check(Bad < 30, 'quantised frames close, bad=' + IntToStr(Bad));
      (* ordered dither is position-stable: unchanged pixels identical across frames *)
      Check(SamePx(B.Frame(0).Raster[60, 40], B.Frame(2).Raster[60, 40]), 'stable static area');
    finally
      B.Free;
    end;
    (* Floyd-Steinberg path *)
    Opts.Dither := gdFloydSteinberg;
    M.Clear;
    AnimEncodeGif(D, Opts, M, St2);
    B := DecodeBack(M);
    try
      Check(B.FrameCount = 3, 'fs decodes');
    finally
      B.Free;
    end;
  finally
    R.Free;
    M.Free;
    D.Free;
  end;

  (* transparency: frames cropped to own opaque box *)
  D := MakeSpriteDoc(3, False);
  M := TMemoryStream.Create;
  R := TRaster.Create(0, 0);
  try
    D.DeleteObject(0); (* only sprites, transparent around them *)
    Check(AnimFrameCount(D) = 3, 'sprite-only frames');
    Opts := AnimDefaultExportOptions;
    A := AnimBuildGif(D, Opts, St);
    try
      Check(St.Transparent, 'transparent detected');
      Check((A.Frame(1).Left = 13) and (A.Frame(1).Raster.Width = 10) and (A.Frame(1).Raster.Height = 10),
        'cropped to opaque box');
    finally
      A.Free;
    end;
    AnimEncodeGif(D, Opts, M, St);
    B := DecodeBack(M);
    try
      Bad := 0;
      for I := 0 to 2 do
      begin
        AnimRenderFrame(D, I, R);
        for Y := 0 to 47 do
          for X := 0 to 63 do
            if (R[X, Y].A >= 128) <> (B.Frame(I).Raster[X, Y].A >= 128) then Inc(Bad)
            else if (R[X, Y].A >= 128) and not SamePx(R[X, Y], B.Frame(I).Raster[X, Y]) then Inc(Bad);
      end;
      Check(Bad = 0, 'transparent frames decode exactly, bad=' + IntToStr(Bad));
    finally
      B.Free;
    end;
  finally
    R.Free;
    M.Free;
    D.Free;
  end;

  (* identical consecutive frames -> 1x1 delta *)
  D := MakeSpriteDoc(2, True);
  try
    D[2].Left := D[1].Left;
    A := AnimBuildGif(D, AnimDefaultExportOptions, St);
    try
      Check((A.Frame(1).Raster.Width = 1) and (A.Frame(1).Raster.Height = 1), 'unchanged frame 1x1');
    finally
      A.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestImport;
var
  D, D2: TImgDocument;
  M: TMemoryStream;
  St: TAnimExportStats;
  R, R2: TRaster;
  I, X, Y, Bad: Integer;
  FN: string;
begin
  D := MakeSpriteDoc(3, True);
  AnimSetLoopCount(D, 5);
  M := TMemoryStream.Create;
  R := TRaster.Create(0, 0);
  R2 := TRaster.Create(0, 0);
  try
    AnimEncodeGif(D, AnimDefaultExportOptions, M, St);
    M.Position := 0;
    D2 := AnimImportGifStream(M);
    try
      Check(D2.Count = 3, 'import objects');
      Check((D2.Width = 64) and (D2.Height = 48), 'import size');
      Check(not AnimKeepBackground(D2) and (AnimFrameCount(D2) = 3), 'import frame model');
      Check(AnimLoopCount(D2) = 5, 'import loop');
      Check((AnimFrameDelay(D2[0]) = 50) and (AnimFrameDelay(D2[2]) = 70), 'import delays');
      Check(AnimBaseName(D2[1].Name) = 'Frame 2', 'import names');
      Bad := 0;
      for I := 0 to 2 do
      begin
        AnimRenderFrame(D, I, R);
        AnimRenderFrame(D2, I, R2);
        for Y := 0 to 47 do
          for X := 0 to 63 do
            if not SamePx(R[X, Y], R2[X, Y]) then Inc(Bad);
      end;
      Check(Bad = 0, 'import frames match');
    finally
      D2.Free;
    end;
    FN := GetTempDir + 'fxanim_test.gif';
    AnimExportGifFile(D, FN, AnimDefaultExportOptions);
    D2 := AnimImportGifFile(FN);
    try
      Check(D2.Count = 3, 'file round trip');
    finally
      D2.Free;
    end;
    DeleteFile(FN);
  finally
    R.Free;
    R2.Free;
    M.Free;
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestTags;
  TestModel;
  TestRender;
  TestEditing;
  TestTween;
  TestExport;
  TestImport;
  WriteLn(Format('TestAnim: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
  begin
    WriteLn('FAIL');
    Halt(1);
  end;
  WriteLn('PASS');
end.
