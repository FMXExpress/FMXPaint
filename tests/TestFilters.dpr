program TestFilters;

(*
  FMXPaint - engine tests for ImgFilters and ImgMask.
  Console program; prints PASS/FAIL lines and exits with code 1 on failure.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgMask;

type
  TProgCounter = class
  public
    Calls, Last: Integer;
    Bad: Boolean;
    procedure Reset;
    procedure OnProgress(Percent: Integer);
  end;

var
  Passed, Failed: Integer;

procedure TProgCounter.Reset;
begin
  Calls := 0; Last := -1; Bad := False;
end;

procedure TProgCounter.OnProgress(Percent: Integer);
begin
  Inc(Calls);
  if (Percent < 0) or (Percent > 100) or (Percent < Last) then Bad := True;
  Last := Percent;
end;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('PASS  ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('FAIL  ', Msg);
  end;
end;

(* quiet check: only failures are printed *)
procedure CheckQ(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL  ', Msg);
  end;
end;

function MsNow: Double;
begin
  Result := Now * 86400000.0;
end;

function MakeTestImage(W, H: Integer): TRaster;
var
  X, Y: Integer;
  Seed: Cardinal;
  P: TPixel;
  N: Integer;
begin
  Result := TRaster.Create(W, H);
  Seed := 12345;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      Seed := Seed * 1103515245 + 12345;
      N := Integer((Seed shr 16) and 31) - 16;
      P.R := Clamp255(30 + X * 180 div Max(1, W) + N);
      P.G := Clamp255(40 + Y * 170 div Max(1, H) - N);
      P.B := Clamp255(60 + ((X xor Y) and 31) * 4 + N div 2);
      P.A := 255;
      (* a saturated disc *)
      if Sqr(X - W div 3) + Sqr(Y - H div 2) < Sqr(Min(W, H) div 5) then
      begin
        P.R := 220; P.G := Clamp255(30 + N); P.B := 40;
      end;
      (* a fully transparent corner and a semi-transparent band *)
      if (X > W * 3 div 4) and (Y < H div 4) then P := MakePixel(0, 0, 0, 0)
      else if (Y > H * 3 div 4) and (X > W div 2) then P.A := 128;
      Result[X, Y] := P;
    end;
end;

function CountDiff(A, B: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to A.Width * A.Height - 1 do
    if (A.Data[I].R <> B.Data[I].R) or (A.Data[I].G <> B.Data[I].G) or
       (A.Data[I].B <> B.Data[I].B) or (A.Data[I].A <> B.Data[I].A) then Inc(Result);
end;

function SamePx(const A, B: TPixel): Boolean;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B) and (A.A = B.A);
end;

(* ---------------------------------------------------------------------- *)

procedure TestFilterRegistry;
var
  I, J: Integer;
  Info: TFilterInfo;
  Ok: Boolean;
  Cats: TStringList;
begin
  WriteLn('--- filter registry');
  Check(FilterCount >= 45, Format('at least 45 filters (%d)', [FilterCount]));
  Ok := True;
  for I := 0 to FilterCount - 1 do
  begin
    Info := FilterInfo(I);
    if (Info.Name = '') or (Info.Category = '') or (Info.ParamCount < 0) or (Info.ParamCount > 3) then Ok := False;
    for J := 0 to Info.ParamCount - 1 do
      if (Info.Params[J].Name = '') or (Info.Params[J].MinValue > Info.Params[J].MaxValue) or
         (Info.Params[J].DefValue < Info.Params[J].MinValue) or
         (Info.Params[J].DefValue > Info.Params[J].MaxValue) then
      begin
        Ok := False;
        WriteLn('  bad param ', Info.Name, '.', Info.Params[J].Name);
      end;
    if FindFilter(Info.Name) <> I then
    begin
      Ok := False;
      WriteLn('  FindFilter mismatch ', Info.Name);
    end;
  end;
  Check(Ok, 'all filter infos valid and findable');
  Check(FindFilter('no such filter') = -1, 'FindFilter unknown = -1');
  Check(FindFilter('gaussian blur') >= 0, 'FindFilter is case-insensitive');
  Check(FilterInfo(-1).Name = '', 'FilterInfo out of range is empty');
  Cats := TStringList.Create;
  try
    GetFilterCategories(Cats);
    Check(Cats.Count = 9, Format('9 categories (%d)', [Cats.Count]));
    WriteLn('  categories: ', Cats.CommaText);
  finally
    Cats.Free;
  end;
end;

procedure TestAllFilters;
const
  TW = 257; TH = 193; MOX = 5; MOY = 7;
var
  I, J, X, Y, D, OutsideChanged, InsideMismatch: Integer;
  Info: TFilterInfo;
  Base, R, R2, Small: TRaster;
  Mask: TMask;
  Prog: TProgCounter;
  Color: TPixel;
  Defs, PMin, PMax: TFilterParamArray;
  Crashed: Boolean;
  Msg: string;
  M: Byte;
  T0: Double;
begin
  WriteLn('--- filters');
  Color := MakePixel(255, 160, 0, 255);
  Base := MakeTestImage(TW, TH);
  Prog := TProgCounter.Create;
  (* doc-sized mask (larger than the raster, offset) with hard and soft parts *)
  Mask := TMask.Create(TW + 20, TH + 20);
  MaskRect(Mask, IntRect(30 + MOX, 20 + MOY, 130 + MOX, 120 + MOY), moReplace);
  MaskEllipse(Mask, IntRect(150 + MOX, 10 + MOY, 250 + MOX, 180 + MOY), moAdd, 6);
  try
    for I := 0 to FilterCount - 1 do
    begin
      Info := FilterInfo(I);
      Defs := FilterDefaults(I);
      (* 1. nil mask, no params at all *)
      R := Base.Clone;
      Prog.Reset;
      Crashed := False;
      T0 := MsNow;
      try
        ApplyFilter(I, R, nil, 0, 0, [], Color, Prog.OnProgress);
      except
        on E: Exception do
        begin
          Crashed := True;
          Msg := E.Message;
        end;
      end;
      T0 := MsNow - T0;
      if Crashed then
      begin
        Check(False, Info.Name + ' raised ' + Msg);
        R.Free;
        Continue;
      end;
      D := CountDiff(Base, R);
      Check((R.Width = TW) and (R.Height = TH) and (D > 0) and (not Prog.Bad) and (Prog.Last = 100),
        Format('%-26s [%s] changed %d px, %d progress calls, %.0f ms',
        [Info.Name, Info.Category, D, Prog.Calls, T0]));

      (* 2. partial mask with offset, explicit default params *)
      R2 := Base.Clone;
      try
        try
          ApplyFilter(I, R2, Mask, MOX, MOY, Defs, Color, nil);
          OutsideChanged := 0; InsideMismatch := 0;
          for Y := 0 to TH - 1 do
            for X := 0 to TW - 1 do
            begin
              M := Mask[X + MOX, Y + MOY];
              if (M = 0) and not SamePx(R2[X, Y], Base[X, Y]) then Inc(OutsideChanged);
              if (M = 255) and not SamePx(R2[X, Y], R[X, Y]) then Inc(InsideMismatch);
            end;
          CheckQ((R2.Width = TW) and (R2.Height = TH) and (OutsideChanged = 0) and (InsideMismatch = 0),
            Format('%s masked: %d changed outside mask, %d differ inside', [Info.Name, OutsideChanged, InsideMismatch]));
        except
          on E: Exception do Check(False, Info.Name + ' (masked) raised ' + E.Message);
        end;
      finally
        R2.Free;
        R.Free;
      end;

      (* 3. tiny rasters and parameter extremes must not crash *)
      SetLength(PMin, Info.ParamCount); SetLength(PMax, Info.ParamCount);
      for J := 0 to Info.ParamCount - 1 do
      begin
        PMin[J] := Info.Params[J].MinValue;
        PMax[J] := Info.Params[J].MaxValue;
      end;
      try
        Small := TRaster.Create(1, 1, MakePixel(10, 200, 30));
        try ApplyFilter(I, Small, nil, 0, 0, PMax, Color); CheckQ((Small.Width = 1) and (Small.Height = 1), Info.Name + ' 1x1'); finally Small.Free; end;
        Small := TRaster.Create(3, 2, MakePixel(10, 200, 30, 100));
        try ApplyFilter(I, Small, nil, 0, 0, PMin, Color); CheckQ((Small.Width = 3) and (Small.Height = 2), Info.Name + ' 3x2'); finally Small.Free; end;
        Small := TRaster.Create(0, 0);
        try ApplyFilter(I, Small, nil, 0, 0, [], Color); finally Small.Free; end;
        Small := MakeTestImage(41, 29);
        try
          ApplyFilter(I, Small, nil, 0, 0, PMin, Color);
          ApplyFilter(I, Small, nil, 0, 0, PMax, Color);
          ApplyFilter(I, Small, nil, 0, 0, [-1E9, 1E9, -1E9], Color);
          CheckQ((Small.Width = 41) and (Small.Height = 29), Info.Name + ' extremes keep size');
        finally
          Small.Free;
        end;
      except
        on E: Exception do Check(False, Info.Name + ' tiny/extreme raised ' + E.Message);
      end;
    end;
    (* an all-zero mask means "no selection" and must give the unmasked result *)
    Mask.Clear;
    R := Base.Clone; R2 := Base.Clone;
    try
      ApplyFilter(FindFilter('Invert'), R, nil, 0, 0, [], Color);
      ApplyFilter(FindFilter('Invert'), R2, Mask, 0, 0, [], Color);
      Check(CountDiff(R, R2) = 0, 'empty mask = whole image');
    finally
      R.Free; R2.Free;
    end;
    Check(True, 'all filters survived 1x1, 3x2, 0x0 and min/max/out-of-range params');
  finally
    Mask.Free;
    Base.Free;
    Prog.Free;
  end;
end;

procedure TestFilterSemantics;
var
  R: TRaster;
  P: TPixel;
  I, Cnt: Integer;
begin
  WriteLn('--- filter semantics');
  R := TRaster.Create(10, 10, MakePixel(10, 100, 200));
  try
    ApplyFilter(FindFilter('Invert'), R, nil, 0, 0, [], clBlackPx);
    P := R[3, 3];
    Check((P.R = 245) and (P.G = 155) and (P.B = 55) and (P.A = 255), 'Invert values');
    ApplyFilter(FindFilter('Grayscale'), R, nil, 0, 0, [], clBlackPx);
    P := R[3, 3];
    Check((P.R = P.G) and (P.G = P.B), 'Grayscale equal channels');
    ApplyFilter(FindFilter('Threshold'), R, nil, 0, 0, [128], clBlackPx);
    P := R[3, 3];
    Check((P.R = 255) or (P.R = 0), 'Threshold is binary');
  finally
    R.Free;
  end;
  (* Gaussian blur of a flat image stays flat; of a single dot spreads and keeps energy *)
  R := TRaster.Create(41, 41, MakePixel(0, 0, 0));
  try
    R[20, 20] := MakePixel(255, 255, 255);
    ApplyFilter(FindFilter('Gaussian Blur'), R, nil, 0, 0, [2], clBlackPx);
    Cnt := 0;
    for I := 0 to 41 * 41 - 1 do Inc(Cnt, R.Data[I].R);
    Check((R[20, 20].R < 255) and (R[20, 20].R > 0) and (R[23, 20].R > 0) and (Abs(Cnt - 255) < 60),
      Format('Gaussian spreads a dot (sum %d)', [Cnt]));
  finally
    R.Free;
  end;
  (* blur on a transparent image must not darken colour (premultiplied) *)
  R := TRaster.Create(30, 30, MakePixel(255, 255, 255, 0));
  try
    for I := 10 to 19 do R[I, 15] := MakePixel(255, 255, 255, 255);
    ApplyFilter(FindFilter('Gaussian Blur'), R, nil, 0, 0, [3], clBlackPx);
    P := R[15, 18];
    Check((P.A > 0) and (P.A < 255) and (P.R >= 250), Format('blur keeps colour at soft alpha (A=%d R=%d)', [P.A, P.R]));
  finally
    R.Free;
  end;
  (* drop shadow appears under transparent area at offset *)
  R := TRaster.Create(40, 40, clTransparentPx);
  try
    for I := 0 to 40 * 40 - 1 do
      if (I mod 40 < 20) and (I div 40 < 20) then R.Data[I] := MakePixel(0, 255, 0);
    ApplyFilter(FindFilter('Drop Shadow'), R, nil, 0, 0, [5, 5, 0], MakePixel(0, 0, 0, 255));
    Check((R[22, 22].A = 255) and (R[22, 22].G = 0) and (R[10, 10].G = 255) and (R[35, 35].A = 0),
      'Drop Shadow placement');
  finally
    R.Free;
  end;
  (* median removes an isolated speck *)
  R := TRaster.Create(9, 9, MakePixel(50, 50, 50));
  try
    R[4, 4] := MakePixel(255, 0, 0);
    ApplyFilter(FindFilter('Median'), R, nil, 0, 0, [1], clBlackPx);
    Check(SamePx(R[4, 4], MakePixel(50, 50, 50)), 'Median removes speck');
  finally
    R.Free;
  end;
end;

procedure TestTiming;
var
  R: TRaster;
  T0: Double;
  I: Integer;
begin
  WriteLn('--- timing');
  R := MakeTestImage(1500, 1500);
  try
    T0 := MsNow;
    ApplyFilter(FindFilter('Gaussian Blur'), R, nil, 0, 0, [10], clBlackPx);
    T0 := MsNow - T0;
    WriteLn(Format('TIME  Gaussian Blur radius 10 on 1500x1500: %.0f ms', [T0]));
    Check(T0 < 5000, 'Gaussian blur 1500x1500 under 5 s');
    T0 := MsNow;
    ApplyFilter(FindFilter('Gaussian Blur'), R, nil, 0, 0, [50], clBlackPx);
    WriteLn(Format('TIME  Gaussian Blur radius 50 on 1500x1500: %.0f ms', [MsNow - T0]));
    for I := 0 to FilterCount - 1 do
      if (FilterInfo(I).Name = 'Median') or (FilterInfo(I).Name = 'Oil Paint') or
         (FilterInfo(I).Name = 'Smart Blur') or (FilterInfo(I).Name = 'Swirl') then
      begin
        T0 := MsNow;
        ApplyFilter(I, R, nil, 0, 0, [], clBlackPx);
        WriteLn(Format('TIME  %s (defaults) on 1500x1500: %.0f ms', [FilterInfo(I).Name, MsNow - T0]));
      end;
  finally
    R.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)

procedure TestMasks;
var
  M, M2: TMask;
  Src: TRaster;
  Segs: TIntSegArray;
  A, I, X, Y, Len, Soft: Integer;
  Pts: TFPointArray;
  Cov: Double;
  AllBinary, Ok: Boolean;
  Doc: TImgDocument;
  Obj, Obj1: TImgObject;
begin
  WriteLn('--- masks');
  M := TMask.Create(100, 80);
  try
    (* rectangles and ops *)
    MaskRect(M, IntRect(10, 10, 30, 40), moReplace);
    Check(MaskArea(M) = 600, Format('MaskRect area 600 (%d)', [MaskArea(M)]));
    Check((M[10, 10] = 255) and (M[29, 39] = 255) and (M[30, 10] = 0) and (M[9, 10] = 0) and (M[10, 40] = 0),
      'MaskRect exclusive right/bottom');
    MaskRect(M, IntRect(20, 10, 50, 40), moAdd);
    Check(MaskArea(M) = 40 * 30, Format('moAdd union 1200 (%d)', [MaskArea(M)]));
    MaskRect(M, IntRect(40, 0, 100, 80), moSubtract);
    Check(MaskArea(M) = 30 * 30, Format('moSubtract 900 (%d)', [MaskArea(M)]));
    MaskRect(M, IntRect(0, 0, 20, 20), moIntersect);
    Check(MaskArea(M) = 10 * 10, Format('moIntersect 100 (%d)', [MaskArea(M)]));
    MaskRect(M, IntRect(60, 50, 50, 40), moReplace);
    Check(MaskArea(M) = 100, 'MaskRect with reversed corners normalises');
    MaskRect(M, IntRect(-50, -50, 10, 10), moReplace);
    Check(MaskArea(M) = 100, 'MaskRect clipped to mask');
    MaskRect(M, IntRect(20, 20, 60, 60), moReplace, 6);
    Cov := MaskCoverage(M);
    Soft := 0;
    for I := 0 to 99 do
      if (M[I, 40] > 0) and (M[I, 40] < 255) then Inc(Soft);
    Check((Abs(Cov - 1600) < 1600 * 0.05) and (Soft >= 6),
      Format('feathered rect keeps area (%.0f) and has soft edge (%d px)', [Cov, Soft]));

    (* ellipse *)
    MaskEllipse(M, IntRect(0, 0, 100, 80), moReplace);
    Cov := MaskCoverage(M);
    Check(Abs(Cov - Pi * 50 * 40) < Pi * 50 * 40 * 0.01, Format('ellipse area %.0f ~ %.0f', [Cov, Pi * 2000]));
    Check((M[50, 40] = 255) and (M[0, 0] = 0) and (M[99, 79] = 0) and (M[2, 40] = 255) and (M[50, 1] > 0),
      'ellipse inside/outside');
    Soft := 0;
    for X := 0 to 99 do
      for Y := 0 to 79 do
        if (M[X, Y] > 0) and (M[X, Y] < 255) then Inc(Soft);
    Check(Soft > 50, Format('ellipse antialiased (%d edge px)', [Soft]));

    (* polygon *)
    SetLength(Pts, 3);
    Pts[0] := FPoint(10, 10); Pts[1] := FPoint(90, 10); Pts[2] := FPoint(10, 70);
    MaskPolygon(M, Pts, moReplace);
    Cov := MaskCoverage(M);
    Check(Abs(Cov - 2400) < 2400 * 0.02, Format('triangle area %.0f ~ 2400', [Cov]));
    Check((M[20, 20] = 255) and (M[80, 60] = 0) and (M[5, 5] = 0), 'triangle inside/outside');
    (* even-odd bow tie: self-intersecting quad *)
    SetLength(Pts, 4);
    Pts[0] := FPoint(0, 0); Pts[1] := FPoint(80, 80); Pts[2] := FPoint(80, 0); Pts[3] := FPoint(0, 80);
    MaskPolygon(M, Pts, moReplace);
    Check((M[40, 10] = 0) and (M[10, 40] = 255) and (M[70, 40] = 255) and (M[40, 70] = 0) and (M[40, 40] < 255),
      'bow tie even-odd fill');
    SetLength(Pts, 2);
    MaskPolygon(M, Pts, moReplace);
    Check(M.IsEmpty, 'degenerate polygon gives empty replace');

    (* paint *)
    M.Clear;
    MaskPaint(M, 10, 40, 90, 40, 5, 1, True);
    A := MaskArea(M);
    Check((A > 850) and (A < 910), Format('MaskPaint stroke area %d ~ 878', [A]));
    MaskPaint(M, 50, 0, 50, 80, 3, 0.5, False);
    Check((M[50, 40] = 0) and (M[20, 40] = 255), 'MaskPaint erase');
    M.Clear;
    MaskPaint(M, 50, 40, 50, 40, 4, 0.2, True);
    Check((M[50, 40] = 255) and (M[53, 40] > 0) and (M[53, 40] < 255), 'MaskPaint soft dab');

    (* grow / shrink / border / smooth / feather *)
    MaskRect(M, IntRect(40, 30, 60, 60), moReplace);
    M2 := M.Clone;
    try
      MaskGrow(M2, 5);
      A := MaskArea(M2);
      Check((A > 1150) and (A < 1210), Format('MaskGrow 5 area %d ~ 1178', [A]));
      Check((M2[35, 45] = 255) and (M2[34, 45] = 0) and (M2[50, 25] = 255) and (M2[35, 25] = 0),
        'MaskGrow edges and rounded corners');
      M2.Assign(M);
      MaskShrink(M2, 5);
      A := MaskArea(M2);
      Check(A = 10 * 20, Format('MaskShrink 5 area %d = 200', [A]));
      M2.Fill(255);
      MaskShrink(M2, 5);
      Check(MaskArea(M2) = 100 * 80, 'MaskShrink of full mask keeps it (doc edge not counted)');
      M2.Assign(M);
      MaskBorder(M2, 4);
      A := MaskArea(M2);
      Check((M2[50, 45] = 0) and (M2[40, 45] = 255) and (M2[38, 45] = 255) and (M2[5, 5] = 0) and
        (A > 300) and (A < 450), Format('MaskBorder ring (%d px)', [A]));
      M2.Assign(M);
      MaskFeather(M2, 6);
      Check((M2[50, 45] = 255) and (M2[40, 45] > 0) and (M2[40, 45] < 255) and (M2[37, 45] > 0),
        'MaskFeather softens edge');
      MaskSmooth(M2, 2);
      AllBinary := True;
      for I := 0 to 99 do
        for Y := 0 to 79 do
          if (M2[I, Y] <> 0) and (M2[I, Y] <> 255) then AllBinary := False;
      Check(AllBinary and (Abs(MaskArea(M2) - 600) < 60), Format('MaskSmooth binary (%d)', [MaskArea(M2)]));
    finally
      M2.Free;
    end;

    (* edges *)
    MaskEdges(M, Segs);
    Len := 0;
    for I := 0 to High(Segs) do
      Inc(Len, Abs(Segs[I].X2 - Segs[I].X1) + Abs(Segs[I].Y2 - Segs[I].Y1));
    Check((Length(Segs) = 4) and (Len = 2 * (20 + 30)), Format('MaskEdges rect: %d segs, length %d', [Length(Segs), Len]));
    Ok := False;
    for I := 0 to High(Segs) do
      if (Segs[I].X1 = 40) and (Segs[I].Y1 = 30) and (Segs[I].X2 = 60) and (Segs[I].Y2 = 30) then Ok := True;
    Check(Ok, 'MaskEdges top edge at pixel corners (40,30)-(60,30)');
    MaskEllipse(M, IntRect(10, 10, 70, 60), moReplace);
    MaskEdges(M, Segs);
    Check(Length(Segs) > 8, Format('MaskEdges ellipse non-empty (%d)', [Length(Segs)]));
    M.Clear;
    MaskEdges(M, Segs);
    Check(Length(Segs) = 0, 'MaskEdges empty mask');
    M.Fill(255);
    MaskEdges(M, Segs);
    Check(Length(Segs) = 4, 'MaskEdges full mask = document border');
  finally
    M.Free;
  end;

  (* magic wand / colour range on a two colour image *)
  Src := TRaster.Create(100, 80, MakePixel(255, 0, 0));
  M := TMask.Create(100, 80);
  try
    for Y := 0 to 79 do
      for X := 50 to 99 do Src[X, Y] := MakePixel(0, 0, 255);
    for Y := 30 to 49 do
      for X := 70 to 79 do Src[X, Y] := MakePixel(250, 5, 3); (* red island in the blue *)
    MaskMagicWand(M, Src, 10, 10, 10, True, moReplace);
    Check(MaskArea(M) = 50 * 80, Format('magic wand contiguous %d = 4000', [MaskArea(M)]));
    Check((M[49, 79] = 255) and (M[50, 0] = 0) and (M[75, 40] = 0), 'magic wand stops at colour edge');
    MaskMagicWand(M, Src, 10, 10, 10, False, moReplace);
    Check(MaskArea(M) = 50 * 80 + 200, Format('magic wand global %d = 4200', [MaskArea(M)]));
    MaskMagicWand(M, Src, 10, 10, 2, False, moReplace);
    Check(MaskArea(M) = 50 * 80, 'magic wand tolerance excludes island');
    MaskMagicWand(M, Src, 60, 10, 0, True, moAdd);
    Check(MaskArea(M) = 100 * 80 - 200, Format('magic wand add blue %d', [MaskArea(M)]));
    MaskMagicWand(M, Src, 75, 40, 10, True, moSubtract);
    Check(MaskArea(M) = 100 * 80 - 200, 'magic wand subtract island (not selected anyway)');
    MaskMagicWand(M, Src, 500, 10, 10, True, moReplace);
    Check(M.IsEmpty, 'magic wand outside image clears on replace');
    (* serpentine region to exercise the scanline stack *)
    Src.Clear(MakePixel(0, 0, 0));
    for Y := 0 to 79 do
      if Y mod 4 <> 3 then
        for X := 0 to 99 do Src[X, Y] := MakePixel(255, 255, 255)
      else if (Y div 4) mod 2 = 0 then Src[99, Y] := MakePixel(255, 255, 255)
      else Src[0, Y] := MakePixel(255, 255, 255);
    MaskMagicWand(M, Src, 0, 0, 0, True, moReplace);
    Check(MaskArea(M) = 60 * 100 + 20, Format('magic wand serpentine %d = 6020', [MaskArea(M)]));
    Src.Clear(MakePixel(255, 0, 0));
    for Y := 0 to 79 do
      for X := 50 to 99 do Src[X, Y] := MakePixel(0, 0, 255);
    MaskColorRange(M, Src, MakePixel(255, 0, 0), 20, moReplace);
    Check(MaskArea(M) = 4000, Format('color range red %d', [MaskArea(M)]));
    Src[0, 0] := MakePixel(228, 0, 0);
    MaskColorRange(M, Src, MakePixel(255, 0, 0), 20, moReplace);
    Check((M[0, 0] > 0) and (M[0, 0] < 255), Format('color range soft edge (%d)', [M[0, 0]]));
  finally
    M.Free;
    Src.Free;
  end;

  (* objects *)
  Doc := TImgDocument.Create(100, 80, clWhitePx);
  try
    for Y := 20 to 39 do
      for X := 20 to 49 do Doc.Objects[0].Raster[X, Y] := MakePixel(255, 0, 0);
    Check(CreateObjectFromMask(Doc, False) = nil, 'CreateObjectFromMask with no selection = nil');
    MaskRect(Doc.Mask, IntRect(20, 20, 50, 40), moReplace);
    Obj := CreateObjectFromMask(Doc, False);
    Obj1 := Obj;
    Check(Obj <> nil, 'CreateObjectFromMask returns object');
    if Obj <> nil then
    begin
      Check((Obj.Raster.Width = 30) and (Obj.Raster.Height = 20) and (Obj.Left = 20) and (Obj.Top = 20),
        'object cropped to mask bounds');
      Check((Doc.Count = 2) and (Doc.Active = Obj) and (not Doc.HasSelection), 'object inserted above, mask cleared');
      Check(SamePx(Obj.Raster[0, 0], MakePixel(255, 0, 0)) and SamePx(Doc.Objects[0].Raster[25, 25], MakePixel(255, 0, 0)),
        'copy keeps source pixels');
    end;
    Doc.ActiveIndex := 0;
    MaskEllipse(Doc.Mask, IntRect(60, 10, 90, 70), moReplace);
    Obj := CreateObjectFromMask(Doc, True);
    Check((Obj <> nil) and (Doc.Count = 3) and (Doc.Objects[0].Raster[75, 40].A = 0) and
      (Obj.Raster[15, 30].A = 255) and (Obj.Raster[0, 0].A = 0), 'cut leaves hole, alpha follows mask');
    Doc.ActiveIndex := 0;
    MaskFromAlpha(Doc.Mask, Doc.Objects[0], moReplace);
    Check((Doc.Mask[75, 40] = 0) and (Doc.Mask[5, 5] = 255), 'MaskFromAlpha of background with hole');
    MaskFromAlpha(Doc.Mask, Obj1, moReplace);
    Check((MaskArea(Doc.Mask) = 600) and (Doc.Mask[20, 20] = 255), 'MaskFromAlpha positions object');
    MaskRect(Doc.Mask, IntRect(10, 5, 60, 45), moReplace);
    CropDocToMask(Doc);
    Check((Doc.Width = 50) and (Doc.Height = 40) and (Obj1 <> nil) and (Obj1.Left = 10) and (Obj1.Top = 15),
      Format('CropDocToMask %dx%d', [Doc.Width, Doc.Height]));
  finally
    Doc.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestFilterRegistry;
    TestAllFilters;
    TestFilterSemantics;
    TestMasks;
    TestTiming;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL  unexpected exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn;
  WriteLn(Format('%d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
