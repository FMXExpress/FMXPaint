program TestGuides;

(*
  FMXPaint - guides, ruler units, grid snapping, marquee (fixed ratio /
  fixed size) geometry and the .fxp 'GUID' chunk.
  Build:
    fpc -Mdelphi -O2 -Fu../src TestGuides.dpr
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile, ImgGuides;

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

function Near(A, B: Double; Eps: Double = 1E-9): Boolean;
begin
  Result := Abs(A - B) <= Eps;
end;

function RectIs(const R: TIntRect; L, T, RR, B: Integer): Boolean;
begin
  Result := (R.Left = L) and (R.Top = T) and (R.Right = RR) and (R.Bottom = B);
end;

function RectStr(const R: TIntRect): string;
begin
  Result := Format('(%d,%d)-(%d,%d)', [R.Left, R.Top, R.Right, R.Bottom]);
end;

(* ---------- units ---------- *)

procedure TestUnits;
var
  U: TRulerUnit;
  V: Double;
begin
  Check(Near(PixelsPerUnit(ruPixels, 300), 1), 'px per px');
  Check(Near(PixelsPerUnit(ruInches, 300), 300), 'px per inch @300');
  Check(Near(PixelsPerUnit(ruCentimeters, 254), 100), 'px per cm @254');
  Check(Near(PixelsPerUnit(ruMillimeters, 254), 10), 'px per mm @254');
  Check(Near(PixelsPerUnit(ruPoints, 72), 1), 'px per pt @72');
  Check(Near(PixelsPerUnit(ruPicas, 72), 12), 'px per pica @72');
  Check(Near(PixelsPerUnit(ruInches, 0), 96), 'DPI 0 counts as 96');
  (* 1 in = 2.54 cm = 25.4 mm = 72 pt = 6 pc at any DPI *)
  Check(Near(UnitsToPixels(1, ruInches, 96), UnitsToPixels(2.54, ruCentimeters, 96), 1E-9), 'in = 2.54 cm');
  Check(Near(UnitsToPixels(1, ruInches, 96), UnitsToPixels(25.4, ruMillimeters, 96), 1E-9), 'in = 25.4 mm');
  Check(Near(UnitsToPixels(1, ruInches, 96), UnitsToPixels(72, ruPoints, 96)), 'in = 72 pt');
  Check(Near(UnitsToPixels(1, ruInches, 96), UnitsToPixels(6, ruPicas, 96)), 'in = 6 pc');
  Check(Near(UnitsToPixels(12, ruPoints, 96), 16), '12 pt @96 = 16 px');
  Check(Near(PixelsToUnits(37.795275590551, ruCentimeters, 96), 1, 1E-9), '37.795 px @96 = 1 cm');
  for U := Low(TRulerUnit) to High(TRulerUnit) do
  begin
    V := PixelsToUnits(UnitsToPixels(3.7, U, 150), U, 150);
    Check(Near(V, 3.7, 1E-12), 'round trip ' + RulerUnitNames[U]);
    Check(RulerUnitFromName(RulerUnitNames[U], ruPixels) = U, 'name ' + RulerUnitNames[U]);
    Check(RulerUnitFromName(RulerUnitAbbrev[U], ruPixels) = U, 'abbrev ' + RulerUnitAbbrev[U]);
  end;
  Check(RulerUnitFromName('furlongs', ruPicas) = ruPicas, 'unknown unit name -> default');
  Check(FormatUnitValue(2.5) = FormatFloat('0.0', 2.5), 'format 2.5');
  Check(FormatUnitValue(10) = '10', 'format 10');
  Check(FormatUnitValue(-0.0001) = '0', 'format -0.0001 -> 0');
  Check(FormatUnitValue(1 / 3, 2) = FormatFloat('0.00', 0.33), 'format 1/3 with 2 decimals');
end;

(* ---------- ruler steps ---------- *)

procedure TestRulerSteps;
var
  M: Double;
  S: Integer;
begin
  RulerSteps(ruPixels, 1, 50, 4, M, S);
  Check(Near(M, 50) and (S = 5), Format('px @100%%: %g / %d', [M, S]));
  RulerSteps(ruPixels, 2, 50, 4, M, S);
  Check(Near(M, 50) and (S = 5), Format('px @200%%: %g / %d', [M, S]));
  RulerSteps(ruPixels, 16, 50, 4, M, S);
  Check(Near(M, 5) and (S = 5), Format('px @1600%%: %g / %d', [M, S]));
  RulerSteps(ruPixels, 0.25, 50, 4, M, S);
  Check(Near(M, 200) and (S = 4), Format('px @25%%: %g / %d', [M, S]));
  RulerSteps(ruPixels, 0.1, 50, 4, M, S);
  Check(Near(M, 500) and (S = 5), Format('px @10%%: %g / %d', [M, S]));
  (* 96 screen px per inch: whole inches in eighths *)
  RulerSteps(ruInches, 96, 50, 4, M, S);
  Check(Near(M, 1) and (S = 8), Format('in @96: %g / %d', [M, S]));
  (* 1536 px per inch (96 dpi at 1600%): 1/16 in steps *)
  RulerSteps(ruInches, 1536, 50, 4, M, S);
  Check(Near(M, 1 / 16) and (S = 8), Format('in @1536: %g / %d', [M, S]));
  RulerSteps(ruInches, 9.6, 50, 4, M, S);
  Check(Near(M, 10) and (S = 10), Format('in @9.6: %g / %d', [M, S]));
  RulerSteps(ruCentimeters, 37.795, 50, 4, M, S);
  Check(Near(M, 2) and (S = 4), Format('cm @37.8: %g / %d', [M, S]));
  RulerSteps(ruMillimeters, 3.7795, 50, 4, M, S);
  Check(Near(M, 20) and (S = 4), Format('mm @3.78: %g / %d', [M, S]));
  RulerSteps(ruPoints, 1.3333, 50, 4, M, S);
  Check(Near(M, 50) and (S = 5), Format('pt @1.33: %g / %d', [M, S]));
  RulerSteps(ruPixels, 1000, 50, 4, M, S);
  Check(Near(M, 1) and (S = 10), Format('px huge zoom: %g / %d', [M, S]));
  RulerSteps(ruPixels, 0, 50, 4, M, S);
  Check(Near(M, 1) and (S = 1), 'degenerate scale');
end;

(* ---------- snapping ---------- *)

procedure TestSnapping;
var
  C: TSnapContext;
  L: TGuideList;
  X, Y, S, D: Double;
  R: Integer;
begin
  L := TGuideList.Create;
  try
    L.Add(goVertical, 100.5);
    L.Add(goHorizontal, 40);
    L.Add(goVertical, 300);
    InitSnapContext(C);
    C.Tolerance := 3;
    Check(not SnapAxis(C, 0, 100, S) and Near(S, 100), 'no targets');
    SnapContextAddGuides(C, L);
    Check((Length(C.GuideX) = 2) and (Length(C.GuideY) = 1), 'guides split by axis');
    Check(SnapAxis(C, 0, 102, S) and Near(S, 100.5), 'snap X to guide 100.5');
    Check(not SnapAxis(C, 0, 104, S) and Near(S, 104), 'X 3.5 away does not snap');
    Check(SnapAxis(C, 0, 103.5, S) and Near(S, 100.5), 'exactly on tolerance snaps');
    Check(SnapAxis(C, 1, 38, S) and Near(S, 40), 'snap Y to horizontal guide');
    Check(not SnapAxis(C, 1, 100.5, S), 'vertical guide does not snap Y');
    C.UseEdges := True;
    C.DocW := 640; C.DocH := 480;
    Check(SnapAxis(C, 0, 638.5, S) and Near(S, 640), 'snap to right edge');
    Check(SnapAxis(C, 1, -2, S) and Near(S, 0), 'snap to top edge from outside');
    C.UseGrid := True;
    C.GridStep := 25; C.GridOX := 10; C.GridOY := 10;
    Check(SnapAxis(C, 0, 61, S) and Near(S, 60), 'grid line at 60 (origin 10)');
    Check(SnapAxis(C, 0, -16, S) and Near(S, -15), 'grid line at -15');
    Check(not SnapAxis(C, 0, 72, S), 'between grid lines');
    Check(SnapAxis(C, 0, 99.5, S) and Near(S, 100.5), 'nearest target: guide');
    C.GridOX := 0.5;  (* a grid line also at 100.5 *)
    Check(SnapAxis(C, 0, 101, S) and Near(S, 100.5), 'guide/grid tie');
    C.GridOX := 10;
    X := 299; Y := 41;
    R := SnapPoint(C, X, Y);
    Check((R = snapX or snapY) and Near(X, 300) and Near(Y, 40), 'snap point both axes');
    X := 200; Y := 200;
    R := SnapPoint(C, X, Y);
    Check((R = 0) and Near(X, 200) and Near(Y, 200), 'snap point none');
    Check(SnapSpan(C, 0, [248, 273, 298], D) and Near(D, 2), 'span snaps right edge');
    C.Tolerance := 5;
    Check(SnapSpan(C, 0, [1, 50.5, 98.5], D) and Near(D, -1), 'span picks the smallest shift');
    C.Tolerance := 0.4;
    Check(not SnapSpan(C, 0, [1, 50.5, 98.5], D) and Near(D, 0), 'span none within tolerance');
  finally
    L.Free;
  end;
end;

(* ---------- guide list ---------- *)

procedure TestList;
var
  L, M: TGuideList;
begin
  L := TGuideList.Create;
  M := TGuideList.Create;
  try
    Check(L.Add(goHorizontal, 10) = 0, 'add 0');
    Check(L.Add(goVertical, 20.25) = 1, 'add 1');
    Check(L.Add(goVertical, 22) = 2, 'add 2');
    Check(L.Count = 3, 'count 3');
    Check(L.HitTest(21, 500, 2) = 1, 'hit nearest vertical');
    Check(L.HitTest(21.5, 500, 2) = 2, 'hit nearest vertical (other)');
    Check(L.HitTest(500, 11, 2) = 0, 'hit horizontal');
    Check(L.HitTest(500, 500, 2) = -1, 'hit none');
    M.Assign(L);
    Check(M.SameGuides(L), 'assign copies');
    L.Delete(1);
    Check((L.Count = 2) and Near(L[1].Position, 22), 'delete middle');
    Check(not M.SameGuides(L), 'differs after delete');
    L.Clear;
    Check(L.Count = 0, 'clear');
    L.Add(goVertical, 30);
    L.Add(goHorizontal, 10);
    L.Rotate90(True, 200, 100);
    Check((L[0].Orientation = goHorizontal) and Near(L[0].Position, 30), 'rotate CW: vertical -> horizontal');
    Check((L[1].Orientation = goVertical) and Near(L[1].Position, 90), 'rotate CW: horizontal -> vertical');
    L.Rotate90(False, 100, 200);
    Check((L[0].Orientation = goVertical) and Near(L[0].Position, 30), 'rotate CCW restores x');
    Check((L[1].Orientation = goHorizontal) and Near(L[1].Position, 10), 'rotate CCW restores y');
    L.FlipH(200);
    Check(Near(L[0].Position, 170) and Near(L[1].Position, 10), 'flip h');
    L.FlipV(100);
    Check(Near(L[1].Position, 90), 'flip v');
    L.Scale(0.5, 2);
    Check(Near(L[0].Position, 85) and Near(L[1].Position, 180), 'scale');
    L.Offset(-5, -30);
    Check(Near(L[0].Position, 80) and Near(L[1].Position, 150), 'offset');
  finally
    L.Free;
    M.Free;
  end;
end;

(* ---------- marquee ---------- *)

procedure TestMarquee;
var
  O: TMarqueeOptions;
  R: TIntRect;
  W, H: Integer;
begin
  DefaultMarqueeOptions(O);
  (* unit rounding *)
  Check(UnitsToPixelCount(2, ruInches, 300) = 600, '2 in @300 = 600 px');
  Check(UnitsToPixelCount(1, ruCentimeters, 300) = 118, '1 cm @300 = 118 px (118.11)');
  Check(UnitsToPixelCount(2.54, ruCentimeters, 300) = 300, '2.54 cm @300 = 300 px');
  Check(UnitsToPixelCount(25.4, ruMillimeters, 72) = 72, '25.4 mm @72 = 72 px');
  Check(UnitsToPixelCount(10, ruPoints, 96) = 13, '10 pt @96 = 13.33 -> 13');
  Check(UnitsToPixelCount(1.5, ruPixels, 96) = 2, '1.5 px rounds up to 2');
  Check(UnitsToPixelCount(0.2, ruPixels, 96) = 1, 'at least 1 px');
  Check(UnitsToPixelCount(1, ruPicas, 300) = 50, '1 pica @300 = 50 px');
  Check(UnitsToPixelCount(6.4, ruInches, 300) = 1920, '6.4 in @300 = 1920 px');
  (* fixed size *)
  O.Style := msFixedSize;
  O.SizeW := 2; O.SizeH := 4 / 3; O.SizeUnits := ruInches;
  FixedSizePixels(O, 300, W, H);
  Check((W = 600) and (H = 400), Format('fixed 2 x 1.333 in @300 = %d x %d', [W, H]));
  R := MarqueeFixedRect(600, 400, 10.4, 20.6, False);
  Check(RectIs(R, 10, 21, 610, 421), 'fixed size top-left at the pointer ' + RectStr(R));
  R := MarqueeFixedRect(600, 400, 400, 300, True);
  Check(RectIs(R, 100, 100, 700, 500), 'fixed size centred ' + RectStr(R));
  R := MarqueeFixedRect(5, 3, 10, 10, True);
  Check((R.Right - R.Left = 5) and (R.Bottom - R.Top = 3), 'odd fixed size keeps exact size');
  (* fixed ratio 16:9 *)
  O.Style := msFixedRatio;
  O.RatioW := 16; O.RatioH := 9;
  R := MarqueeDragRect(O, 0, 0, 160, 10, False, False);
  Check(RectIs(R, 0, 0, 160, 90), '16:9 width drives ' + RectStr(R));
  R := MarqueeDragRect(O, 0, 0, 10, 90, False, False);
  Check(RectIs(R, 0, 0, 160, 90), '16:9 height drives ' + RectStr(R));
  R := MarqueeDragRect(O, 100, 100, 20, 95, False, False);
  Check(RectIs(R, 20, 55, 100, 100), '16:9 dragging up-left ' + RectStr(R));
  R := MarqueeDragRect(O, 100, 100, 180, 100, True, True);
  Check(RectIs(R, 20, 55, 180, 145), '16:9 from centre (Shift ignored) ' + RectStr(R));
  R := MarqueeDragRect(O, 0, 0, 333, 1, False, False);
  Check((R.Right = 333) and (R.Bottom = 187), '16:9 rounding 333 -> 187 ' + RectStr(R));
  O.RatioW := 1.5; O.RatioH := 1;
  R := MarqueeDragRect(O, 0, 0, 30, 30, False, False);
  Check(RectIs(R, 0, 0, 45, 30), 'decimal ratio 1.5:1 ' + RectStr(R));
  O.RatioW := 0; (* invalid: square *)
  R := MarqueeDragRect(O, 0, 0, 30, 10, False, False);
  Check(RectIs(R, 0, 0, 30, 30), 'invalid ratio falls back to 1:1 ' + RectStr(R));
  (* normal *)
  O.Style := msNormal;
  R := MarqueeDragRect(O, 10.6, 10.4, 50.5, 30.2, False, False);
  Check(RectIs(R, 11, 10, 51, 30), 'normal ' + RectStr(R));
  R := MarqueeDragRect(O, 10, 10, 50, 30, True, False);
  Check(RectIs(R, 10, 10, 50, 50), 'normal square ' + RectStr(R));
  R := MarqueeDragRect(O, 10, 10, 0, 5, True, False);
  Check(RectIs(R, 0, 0, 10, 10), 'normal square up-left ' + RectStr(R));
  R := MarqueeDragRect(O, 100, 100, 130, 110, False, True);
  Check(RectIs(R, 70, 90, 130, 110), 'normal from centre ' + RectStr(R));
  R := MarqueeDragRect(O, 100, 100, 130, 110, True, True);
  Check(RectIs(R, 70, 70, 130, 130), 'square from centre ' + RectStr(R));
end;

(* ---------- .fxp round trip ---------- *)

function SaveFxp(D: TImgDocument): TMemoryStream;
begin
  Result := TMemoryStream.Create;
  SaveImageToStream(D, Result, '.fxp');
  Result.Position := 0;
end;

function FindTag(M: TMemoryStream; const Tag: string): Integer;
var
  I, J: Integer;
  P: PByte;
  Ok: Boolean;
begin
  Result := -1;
  P := M.Memory;
  for I := 0 to M.Size - Length(Tag) do
  begin
    Ok := True;
    for J := 1 to Length(Tag) do
      if P[I + J - 1] <> Ord(Tag[J]) then
      begin
        Ok := False;
        Break;
      end;
    if Ok then Exit(I);
  end;
end;

procedure TestChunk;
var
  D, E: TImgDocument;
  L, LE: TGuideList;
  M: TMemoryStream;
  P: PByte;
  I: Integer;
  NG: TNewGuideParams;
begin
  D := TImgDocument.Create(120, 80, clWhitePx);
  try
    D.DPI := 300;
    M := SaveFxp(D);
    try
      Check(FindTag(M, 'GUID') < 0, 'no guide chunk when there are no guides');
      E := LoadImageFromStream(M, '.fxp');
      try
        Check(DocGuides(E, False) = nil, 'file without the chunk: no guides');
      finally
        E.Free;
      end;
    finally
      M.Free;
    end;
    L := DocGuides(D);
    L.Add(goHorizontal, 12.75);
    L.Add(goVertical, 1 / 3);
    L.Add(goVertical, -4);
    L.Add(goHorizontal, 1234.5);
    L.OriginX := 10.5;
    L.OriginY := -3;
    (* New Guide: 0.1 in from the origin at 300 dpi = 30 px + 10.5 *)
    NG.Orientation := goVertical;
    NG.Position := 0.1;
    NG.Units := ruInches;
    I := ApplyNewGuide(D, NG);
    Check((I = 4) and Near(L[4].Position, 40.5, 1E-9), 'ApplyNewGuide in inches from the origin');
    M := SaveFxp(D);
    try
      Check(FindTag(M, 'GUID') > 0, 'guide chunk written');
      Check(FindTag(M, 'GUID') < FindTag(M, 'END '), 'guide chunk before END');
      E := LoadImageFromStream(M, '.fxp');
      try
        LE := DocGuides(E, False);
        Check(LE <> nil, 'guides loaded');
        if LE <> nil then
        begin
          Check(LE.SameGuides(L), 'guides identical after round trip (bit exact)');
          Check((LE.OriginX = 10.5) and (LE.OriginY = -3), 'origin round trip');
        end;
        Check((E.Width = 120) and (E.Height = 80) and (E.DPI = 300), 'document intact');
      finally
        E.Free;
      end;
      (* corrupt the guide count: the chunk is ignored, the image still loads *)
      P := M.Memory;
      I := FindTag(M, 'GUID');
      P[I + 8 + 18] := $FF;
      P[I + 8 + 19] := $FF;
      M.Position := 0;
      E := LoadImageFromStream(M, '.fxp');
      try
        Check(DocGuides(E, False) = nil, 'corrupt guide chunk ignored');
        Check(E.Width = 120, 'image loads despite a bad guide chunk');
      finally
        E.Free;
      end;
    finally
      M.Free;
    end;
    L.Clear;
    M := SaveFxp(D);
    try
      Check(FindTag(M, 'GUID') > 0, 'chunk kept for a moved origin');
      E := LoadImageFromStream(M, '.fxp');
      try
        LE := DocGuides(E, False);
        Check((LE <> nil) and (LE.Count = 0) and (LE.OriginX = 10.5), 'origin-only chunk');
      finally
        E.Free;
      end;
    finally
      M.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- undo ---------- *)

procedure TestUndo;
var
  D: TImgDocument;
  U: TUndoStack;
  L: TGuideList;
begin
  D := TImgDocument.Create(64, 64, clWhitePx);
  U := TUndoStack.Create(D);
  try
    U.Push('New Guide');
    DocGuides(D).Add(goVertical, 10);
    U.Push('New Guide');
    DocGuides(D).Add(goHorizontal, 20);
    DocGuides(D).OriginX := 5;
    U.Push('Move Guide');
    DocGuides(D).SetPosition(0, 15);
    U.Push('Delete Guide');
    DocGuides(D).Delete(1);
    L := DocGuides(D);
    Check((L.Count = 1) and Near(L[0].Position, 15), 'state before undo');
    U.Undo;
    Check((L.Count = 2) and Near(L[1].Position, 20), 'undo delete');
    U.Undo;
    Check(Near(L[0].Position, 10), 'undo move');
    U.Undo;
    Check(L.Count = 1, 'undo second creation');
    U.Undo;
    Check(L.Count = 0, 'undo first creation');
    Check(L.OriginX = 5, 'origin is not part of undo');
    U.Redo; U.Redo; U.Redo;
    Check((L.Count = 2) and Near(L[0].Position, 15), 'redo create/create/move');
    U.Redo;
    Check(L.Count = 1, 'redo delete');
    U.Push('Fill');
    D[0].Raster.Clear(clBlackPx);
    U.Undo;
    Check((L.Count = 1) and Near(L[0].Position, 15), 'undo of a pixel command keeps guides');
    U.Push('Crop');
    D.CropTo(IntRect(5, 5, 40, 40));
    DocGuides(D).Offset(-5, -5);
    Check(Near(L[0].Position, 10), 'crop offsets guides');
    U.Undo;
    Check((D.Width = 64) and Near(L[0].Position, 15), 'undo crop restores guides');
  finally
    U.Free;
    D.Free;
  end;
  D := TImgDocument.Create(8, 8, clWhitePx);
  DocGuides(D).Add(goVertical, 1);
  D.Free;
  D := TImgDocument.Create(8, 8, clWhitePx);
  try
    Check(DocGuideCount(D) = 0, 'a new document never inherits guides');
  finally
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestUnits;
  TestRulerSteps;
  TestSnapping;
  TestList;
  TestMarquee;
  TestChunk;
  TestUndo;
  WriteLn(Format('TestGuides: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
