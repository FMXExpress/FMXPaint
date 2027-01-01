program TestPresets;

(*
  Console tests for ImgBrushPresets.
  Build/run:
    mkdir -p /tmp/fxpresets && fpc -Mdelphi -O2 -Cr -Fu../src -FU/tmp/fxpresets
      -FE/tmp/fxpresets TestPresets.dpr && /tmp/fxpresets/TestPresets
  Writes the previews of all built-ins, stacked, to /tmp/fxpresets/previews.bmp.
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, Contnrs, DateUtils, ImgCore, ImgPaint, ImgFile, ImgBrushPresets;

const
  OutDir = '/tmp/fxpresets/';

var
  Failures: Integer = 0;
  Passes: Integer = 0;

procedure Check(Cond: Boolean; const Name: string; const Info: string = '');
begin
  if Cond then
  begin
    Inc(Passes);
    WriteLn('PASS  ', Name);
  end
  else
  begin
    Inc(Failures);
    if Info <> '' then WriteLn('FAIL  ', Name, '  (', Info, ')')
    else WriteLn('FAIL  ', Name);
  end;
end;

function Sets(Size, Hard: Single; Op, Flow: Byte; Spacing: Single; Shape: TBrushShape): TBrushSettings;
begin
  Result := DefaultBrushSettings;
  Result.Size := Size; Result.Hardness := Hard; Result.Opacity := Op;
  Result.Flow := Flow; Result.Spacing := Spacing; Result.Shape := Shape;
end;

function SameSettings(const A, B: TBrushSettings): Boolean;
begin
  Result := (Abs(A.Size - B.Size) < 1E-4) and (Abs(A.Hardness - B.Hardness) < 1E-4) and
    (Abs(A.Spacing - B.Spacing) < 1E-4) and (A.Opacity = B.Opacity) and
    (A.Flow = B.Flow) and (A.Shape = B.Shape);
end;

function CountBuiltIns(L: TBrushPresetList): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to L.Count - 1 do
    if L.Item(I).BuiltIn then Inc(Result);
end;

procedure WriteText(const FileName, Text: string);
var
  F: TFileStream;
  U: UTF8String;
begin
  U := UTF8Encode(Text);
  F := TFileStream.Create(FileName, fmCreate);
  try
    if Length(U) > 0 then F.WriteBuffer(U[1], Length(U));
  finally
    F.Free;
  end;
end;

procedure TestBuiltIns;
var
  L: TBrushPresetList;
  I, J: Integer;
  Unique: Boolean;
begin
  L := TBrushPresetList.Create;
  try
    Check(L.Count >= 18, 'at least 18 built-ins', IntToStr(L.Count));
    Check(CountBuiltIns(L) = L.Count, 'all initial presets are built-in');
    Unique := True;
    for I := 0 to L.Count - 1 do
      for J := I + 1 to L.Count - 1 do
        if SameText(L.Item(I).Name, L.Item(J).Name) then Unique := False;
    Check(Unique, 'built-in names unique');
    Check(L.IndexOfName('soft round 20') >= 0, 'IndexOfName case-insensitive');
    Check(L.IndexOfName('No Such Brush') = -1, 'IndexOfName missing = -1');
    Check(L.Item(-1) = nil, 'Item(-1) = nil');
    Check(L.Item(L.Count) = nil, 'Item(Count) = nil');
    Check(DefaultPresetFileName <> '', 'DefaultPresetFileName');
    Check(Pos('FMXPaint', DefaultPresetFileName) > 0, 'DefaultPresetFileName has FMXPaint');
    Check(ExtractFileName(DefaultPresetFileName) = 'brushes.ini', 'DefaultPresetFileName = brushes.ini');
  finally
    L.Free;
  end;
end;

procedure TestEditing;
var
  L: TBrushPresetList;
  P, Q: TBrushPreset;
  N, I, Idx: Integer;
  OldName: string;
  S: TBrushSettings;
begin
  L := TBrushPresetList.Create;
  try
    N := L.Count;
    P := L.Add('Soft Round 20', tkPaint, Sets(20, 0, 255, 255, 0.1, bsRound));
    Check(P.Name = 'Soft Round 20 2', 'Add unique-ifies name', P.Name);
    Check(not P.BuiltIn, 'added preset is not built-in');
    Q := L.Add('soft round 20', tkPaint, Sets(20, 0, 255, 255, 0.1, bsRound));
    Check(Q.Name = 'soft round 20 3', 'Add unique-ifies again (case-insensitive)', Q.Name);
    P := L.Add('My Brush', tkAirbrush, Sets(33, 0.25, 200, 40, 0.07, bsSquare));
    Check(P.Name = 'My Brush', 'Add keeps a free name');
    P := L.Add('   ', tkPaint, DefaultBrushSettings);
    Check(P.Name = 'Preset', 'blank name becomes Preset', P.Name);
    Check(L.Count = N + 4, 'count after Add');

    (* built-ins protected *)
    OldName := L.Item(0).Name;
    L.Delete(0);
    Check((L.Count = N + 4) and (L.Item(0).Name = OldName), 'Delete ignored for built-in');
    L.Rename(0, 'Hacked');
    Check(L.Item(0).Name = OldName, 'Rename ignored for built-in');
    S := L.Item(0).Settings;
    L.Update(0, tkEraser, Sets(99, 0.5, 10, 10, 1, bsSquare));
    Check(SameSettings(L.Item(0).Settings, S) and (L.Item(0).Tool = tkPaint), 'Update ignored for built-in');

    (* user preset editing *)
    Idx := L.IndexOfName('My Brush');
    L.Rename(Idx, 'Hard Round 20');
    Check(L.Item(Idx).Name = 'Hard Round 20 2', 'Rename unique-ifies', L.Item(Idx).Name);
    L.Rename(Idx, 'Renamed');
    Check(L.Item(Idx).Name = 'Renamed', 'Rename user preset');
    L.Rename(Idx, 'Renamed');
    Check(L.Item(Idx).Name = 'Renamed', 'Rename to own name keeps it');
    L.Rename(Idx, '');
    Check(L.Item(Idx).Name = 'Renamed', 'Rename to empty ignored');
    L.Update(Idx, tkSmudge, Sets(1000, 3, 0, 0, 0, bsDiagSlash));
    P := L.Item(Idx);
    Check((P.Tool = tkSmudge) and (P.Settings.Size = 500) and (P.Settings.Hardness = 1) and
      (P.Settings.Opacity >= 1) and (P.Settings.Flow >= 1) and (P.Settings.Spacing >= 0.01 - 1E-6) and
      (P.Settings.Shape = bsDiagSlash), 'Update overwrites and clamps',
      Format('%d %g %g %d %d %g', [Ord(P.Tool), P.Settings.Size, P.Settings.Hardness, P.Settings.Opacity, P.Settings.Flow, P.Settings.Spacing]));

    (* Move *)
    P := L.Item(L.Count - 1);
    L.Move(L.Count - 1, 0);
    Check(L.Item(0) = P, 'Move last to first');
    L.Move(0, 3);
    Check(L.Item(3) = P, 'Move first to 3');
    L.Move(3, 1000);
    Check(L.Item(L.Count - 1) = P, 'Move clamps target');
    L.Move(-5, 0);
    Check(L.Item(L.Count - 1) = P, 'Move bad source ignored');

    (* Delete user preset *)
    I := L.Count;
    L.Delete(L.IndexOfName('Renamed'));
    Check((L.Count = I - 1) and (L.IndexOfName('Renamed') = -1), 'Delete user preset');
    L.Delete(1000);
    Check(L.Count = I - 1, 'Delete out of range ignored');

    (* Clone *)
    P := L.Item(0).Clone;
    try
      Check((P.Name = L.Item(0).Name) and (P.BuiltIn = L.Item(0).BuiltIn) and
        SameSettings(P.Settings, L.Item(0).Settings), 'Clone');
    finally
      P.Free;
    end;

    L.ResetToDefaults;
    Check((L.Count = N) and (CountBuiltIns(L) = N), 'ResetToDefaults');
    Check(L.IndexOfName('Soft Round 20 2') = -1, 'ResetToDefaults removed user presets');
  finally
    L.Free;
  end;
end;

procedure TestRoundTrip;
var
  A, B: TBrushPresetList;
  I, N: Integer;
  Ok: Boolean;
  FN: string;
  P, Q: TBrushPreset;
begin
  FN := OutDir + 'roundtrip.ini';
  A := TBrushPresetList.Create;
  B := TBrushPresetList.Create;
  try
    N := A.Count;
    A.Add('Wobbly 13.37', tkAirbrush, Sets(13.37, 0.333, 201, 17, 0.0731, bsVertSlash));
    A.Add('Ünïcödé Pinsel ✓', tkTint, Sets(77.7, 0.9876, 1, 255, 2.5, bsDiagSlash));
    A.Add('Key=Value; ok', tkColorReplace, Sets(1, 0, 255, 1, 0.01, bsSquare));
    A.Add('[Not a section]', tkSharpenBrush, Sets(500, 1, 128, 64, 5, bsHorzSlash));
    A.Move(N, 0);          (* a user preset first *)
    A.Move(N + 1, 5);      (* and one in the middle *)
    A.Move(2, A.Count - 1); (* a built-in last *)
    A.SaveToFile(FN);
    B.LoadFromFile(FN);
    Check(B.Count = A.Count, 'round trip count', IntToStr(B.Count) + ' vs ' + IntToStr(A.Count));
    Ok := B.Count = A.Count;
    if Ok then
      for I := 0 to A.Count - 1 do
      begin
        P := A.Item(I); Q := B.Item(I);
        if (P.Name <> Q.Name) or (P.BuiltIn <> Q.BuiltIn) or (P.Tool <> Q.Tool) or
          not SameSettings(P.Settings, Q.Settings) then
        begin
          Ok := False;
          WriteLn('  mismatch at ', I, ': ', P.Name, ' / ', Q.Name);
        end;
      end;
    Check(Ok, 'round trip exact (order, names, tools, settings)');
    (* loading again merges instead of duplicating *)
    B.LoadFromFile(FN);
    Check(B.Count = A.Count, 'second load does not duplicate');
    (* loading into a list that has other user presets keeps them *)
    B.ResetToDefaults;
    B.Add('Keep Me', tkPaint, DefaultBrushSettings);
    B.LoadFromFile(FN);
    Check((B.Count = A.Count + 1) and (B.IndexOfName('Keep Me') >= 0), 'load merges with existing user presets');
  finally
    A.Free;
    B.Free;
  end;
end;

procedure TestJunk;
var
  L: TBrushPresetList;
  FN, S: string;
  Raised: Boolean;
  I, N, Idx: Integer;
  Bytes: TBytes;
  F: TFileStream;
  P: TBrushPreset;
  M: TMemoryStream;
begin
  FN := OutDir + 'junk.ini';
  L := TBrushPresetList.Create;
  try
    N := L.Count;
    (* text junk *)
    WriteText(FN,
      'garbage line without equals'#13#10 +
      '=no key'#10 +
      '[Preset'#10 +
      '[Preset]'#10 +
      'Size=12'#10 +                        (* no name: dropped *)
      '[Preset]'#10 +
      'Name=Clamped'#10 +
      'Tool=Nonsense Tool'#10 +
      'Size=99999'#10 +
      'Hardness=-4'#10 +
      'Opacity=900'#10 +
      'Flow=-3'#10 +
      'Spacing=abc'#10 +
      'Shape=Hexagon'#10 +
      'Unknown=whatever'#10 +
      '[Preset]'#13 +
      'Name=Clamped Low'#13 +
      'Tool=Airbrush'#13 +
      'Size=0'#13 +
      'Hardness=7'#13 +
      'Opacity=0'#13 +
      'Flow=1e30'#13 +
      'Spacing=-1'#13 +
      'Shape=4'#13 +
      '[Preset]'#10 +
      'Name=Comma Decimal'#10 +
      'Size=12,5'#10 +
      'Spacing=NaN'#10 +
      '[Preset]'#10 +
      'Name=Soft Round 20'#10 +             (* not marked built-in: becomes a user copy *)
      'Size=3'#10 +
      '[Preset]'#10 +
      'Name=Hard Round 5'#10 +
      'BuiltIn=1'#10 +
      'Size=400'#10);                       (* built-in settings are not read *)
    Raised := False;
    try
      L.LoadFromFile(FN);
    except
      Raised := True;
    end;
    Check(not Raised, 'junk text does not raise');
    Check(L.Count = N + 4, 'junk text: 4 presets added', IntToStr(L.Count - N));
    Idx := L.IndexOfName('Clamped');
    Check(Idx >= 0, 'clamped preset loaded');
    if Idx >= 0 then
    begin
      P := L.Item(Idx);
      Check((P.Settings.Size = 500) and (P.Settings.Hardness = 0) and (P.Settings.Opacity = 255) and
        (P.Settings.Flow = 1) and (P.Tool = tkPaint) and (P.Settings.Shape = bsRound) and
        (Abs(P.Settings.Spacing - DefaultBrushSettings.Spacing) < 1E-6), 'high values clamped, bad values defaulted');
    end;
    Idx := L.IndexOfName('Clamped Low');
    Check(Idx >= 0, 'CR-only line endings parsed');
    if Idx >= 0 then
    begin
      P := L.Item(Idx);
      Check((P.Settings.Size = 1) and (P.Settings.Hardness = 1) and (P.Settings.Opacity = 1) and
        (P.Settings.Flow = 255) and (P.Tool = tkAirbrush) and (P.Settings.Shape = bsDiagSlash) and
        (Abs(P.Settings.Spacing - 0.01) < 1E-6), 'low values clamped, ordinals accepted');
    end;
    Idx := L.IndexOfName('Comma Decimal');
    Check((Idx >= 0) and (Abs(L.Item(Idx).Settings.Size - 12.5) < 1E-4), 'comma decimal accepted');
    Check(L.IndexOfName('Soft Round 20 2') >= 0, 'unmarked built-in name becomes a user copy');
    Idx := L.IndexOfName('Hard Round 5');
    Check((Idx >= 0) and L.Item(Idx).BuiltIn and (L.Item(Idx).Settings.Size = 5), 'built-in settings not overwritten');
    Check(CountBuiltIns(L) = N, 'built-ins kept');

    (* binary garbage *)
    RandSeed := 1234;
    for I := 1 to 20 do
    begin
      SetLength(Bytes, 1 + Random(4000));
      for N := 0 to High(Bytes) do Bytes[N] := Random(256);
      if I mod 4 = 0 then
      begin
        S := '[Preset]'#10'Name=';
        System.Move(S[1], Bytes[0], Min(Length(S), Length(Bytes)));
      end;
      F := TFileStream.Create(FN, fmCreate);
      try
        F.WriteBuffer(Bytes[0], Length(Bytes));
      finally
        F.Free;
      end;
      Raised := False;
      try
        L.LoadFromFile(FN);
      except
        Raised := True;
      end;
      if Raised then Break;
    end;
    Check(not Raised, 'binary garbage does not raise');
    (* empty stream *)
    M := TMemoryStream.Create;
    try
      Raised := False;
      try
        L.LoadFromStream(M);
      except
        Raised := True;
      end;
      Check(not Raised, 'empty stream does not raise');
    finally
      M.Free;
    end;
    Raised := False;
    try
      L.LoadFromFile(OutDir + 'does-not-exist.ini');
    except
      Raised := True;
    end;
    Check(Raised, 'missing file raises (I/O error)');
  finally
    L.Free;
  end;
end;

function VisiblePixels(R, Bg: TRaster): Integer;
var
  I: Integer;
  A, B: TPixel;
begin
  Result := 0;
  for I := 0 to R.Width * R.Height - 1 do
  begin
    A := R.Data[I];
    if Bg = nil then
    begin
      if A.A > 16 then Inc(Result);
    end
    else
    begin
      B := Bg.Data[I];
      if Abs(A.R - B.R) + Abs(A.G - B.G) + Abs(A.B - B.B) + Abs(A.A - B.A) > 24 then Inc(Result);
    end;
  end;
end;

procedure TestPreviews;
const
  PW = 120; PH = 40; Reps = 5;
var
  L: TBrushPresetList;
  I, J, K, Changed, Y: Integer;
  R, Sheet, Big: TRaster;
  P: TBrushPreset;
  T0: TDateTime;
  Ms, Worst: Double;
  WorstName: string;
  Ink, Panel: TPixel;
  AllVisible, AllSize: Boolean;
begin
  L := TBrushPresetList.Create;
  Ink := MakePixel(30, 60, 200);
  Panel := MakePixel(250, 250, 250);
  Sheet := TRaster.Create(PW * 2 + 6, (PH + 2) * L.Count, MakePixel(255, 255, 255));
  try
    AllVisible := True;
    AllSize := True;
    Worst := 0;
    for I := 0 to L.Count - 1 do
    begin
      P := L.Item(I);
      (* warm-up and timing *)
      R := RenderPresetPreview(P, PW, PH, Ink, clTransparentPx);
      R.Free;
      T0 := Now;
      for K := 1 to Reps do
      begin
        R := RenderPresetPreview(P, PW, PH, Ink, clTransparentPx);
        R.Free;
      end;
      Ms := MilliSecondsBetween(Now, T0) / Reps;
      if Ms > Worst then begin Worst := Ms; WorstName := P.Name; end;

      R := RenderPresetPreview(P, PW, PH, Ink, clTransparentPx);
      try
        if (R.Width <> PW) or (R.Height <> PH) then AllSize := False;
        (* stroke changes the swatch for retouch tools, so compare against a no-op render *)
        Changed := VisiblePixels(R, nil);
        if Changed < 40 then
        begin
          AllVisible := False;
          WriteLn('  few visible pixels: ', P.Name, ' ', Changed);
        end;
        Sheet.Draw(R, 2, I * (PH + 2) + 1);
      finally
        R.Free;
      end;
      R := RenderPresetPreview(P, PW, PH, Ink, Panel);
      try
        Sheet.Draw(R, PW + 4, I * (PH + 2) + 1);
        Changed := 0;
        for Y := 0 to PH - 1 do
          for J := 0 to PW - 1 do
            if (Abs(R[J, Y].R - Panel.R) + Abs(R[J, Y].G - Panel.G) + Abs(R[J, Y].B - Panel.B) > 30) then Inc(Changed);
        if Changed < 40 then
        begin
          AllVisible := False;
          WriteLn('  few visible pixels on panel: ', P.Name, ' ', Changed);
        end;
        if R[0, 0].A <> 255 then AllVisible := False;
      finally
        R.Free;
      end;
      WriteLn(Format('  %-22s %5.2f ms', [P.Name, Ms]));
    end;
    Check(AllSize, 'preview size 120x40');
    Check(AllVisible, 'every built-in preview has visible pixels');
    Check(Worst < 15, 'preview < 15 ms', Format('worst %.2f ms (%s)', [Worst, WorstName]));

    R := RenderPresetPreview(L.Item(0), 0, 10, Ink, clTransparentPx);
    Check((R <> nil) and (R.Width = 0), 'zero-size preview');
    R.Free;
    R := RenderPresetPreview(L.Item(L.IndexOfName('Hard Round 60')), 7, 5, Ink, clTransparentPx);
    Check((R.Width = 7) and (R.Height = 5), 'tiny preview');
    R.Free;
    Big := RenderPresetPreview(L.Item(L.IndexOfName('Hard Round 60')), 240, 80, Ink, clTransparentPx);
    Check((Big.Width = 240) and (VisiblePixels(Big, nil) > 1000), 'large preview');
    Big.Free;

    SaveRasterToFile(Sheet, OutDir + 'previews.bmp');
    Check(FileExists(OutDir + 'previews.bmp'), 'previews.bmp written');
  finally
    Sheet.Free;
    L.Free;
  end;
end;

begin
  ForceDirectories(OutDir);
  TestBuiltIns;
  TestEditing;
  TestRoundTrip;
  TestJunk;
  TestPreviews;
  WriteLn;
  WriteLn(Passes, ' passed, ', Failures, ' failed');
  if Failures > 0 then Halt(1);
end.
