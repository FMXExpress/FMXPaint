program TestSmart13;

(*
  FMXPaint - smart13 workstream.

  - ImgSmartPlace: a smart object placed smaller than its picture is
    filtered over each output pixel's footprint (flat colours stay exact,
    fine stripes average instead of aliasing, a fractional edge gets its
    coverage as alpha); an upright enlargement and a rotated quad are left
    to the old sampler; TSmartObject.RenderRaster uses it.
  - Shadows/Highlights as a smart filter ('adaptCorrect', ImgSmartSh):
    Photoshop's descriptor (as a Photoshop-made file holds it) reads into
    the filter's values, is written back with the same keys, the filter
    is drawn (dark pixels lifted), a smart object with it is fully
    supported, and a PSD keeps it.
  - object.frame-place puts a smart object into the frame: a file is
    embedded as the source (PNG kept as PNG), a pixel layer becomes a
    smart object, a smart object keeps its filters; undo; the PSD has
    'SoLd' and the embedded file, and reads back a smart object in the
    frame (FMX_TEST_OUT/smart13_frame.psd is left for a psd-tools check);
    .fxp keeps it too.
  - optional: FMX_SMART13_LIQUIFY_PSD = a Photoshop-made Liquify PSD
    (ag-psd's test/read-write/smart-filters-2/src.psd): the render agrees
    with Photoshop's pixels and the file opens with the filter live.

  FMX_TEST_OUT: where the files are written (default: the temp folder).
  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile, ImgMacro, ImgLayers, ImgPng, ImgPsd, ImgPsdLayers, ImgPsdDesc,
  ImgWarp, ImgSmartObj, ImgSmartFx, ImgSmartPlace, ImgSmartSh, ImgShadowHigh, ImgFrame, ImgFrameCmd,
  ImgFrameSmart, ImgSmartUiCmd;

var
  NPass, NFail: Integer;
  LastError: string;
  OutDir: string;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(NPass);
    WriteLn('PASS ', Msg);
  end
  else
  begin
    Inc(NFail);
    WriteLn('FAIL ', Msg);
  end;
end;

function Run(D: TImgDocument; U: TUndoStack; const Id: string; const Keys, Vals: array of string): Boolean;
var
  Cmd: TMacroCommand;
  P, R: TMacroParams;
  I: Integer;
begin
  Result := False;
  LastError := '';
  Cmd := FindMacroCommand(Id);
  if Cmd = nil then
  begin
    WriteLn('  unknown command ', Id);
    Exit;
  end;
  P := TMacroParams.Create;
  try
    for I := 0 to High(Keys) do P.SetStr(Keys[I], Vals[I]);
    R := ResolveMacroParams(Cmd, P);
    try
      if U <> nil then U.Push(Cmd.Caption);
      try
        Cmd.Exec(Cmd, D, R, nil);
        D.Changed;
        Result := True;
      except
        on E: Exception do
        begin
          LastError := E.Message;
          WriteLn('  ', Id, ': ', E.Message);
          if U <> nil then U.Undo;
        end;
      end;
    finally
      R.Free;
    end;
  finally
    P.Free;
  end;
end;

function Comp8(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result);
end;

function FileHas(const FN, Key: string): Boolean;
var
  M: TMemoryStream;
  S: AnsiString;
begin
  M := TMemoryStream.Create;
  try
    M.LoadFromFile(FN);
    SetLength(S, M.Size);
    if M.Size > 0 then Move(M.Memory^, S[1], M.Size);
    Result := Pos(AnsiString(Key), S) > 0;
  finally
    M.Free;
  end;
end;

function FindFrame(D: TImgDocument): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to D.Count - 1 do
    if ObjFrame(D[I]) <> nil then
    begin
      Result := I;
      Exit;
    end;
end;

(* ---------------------------------------------------------------------- *)
(* reductions                                                              *)
(* ---------------------------------------------------------------------- *)

procedure TestReduce;
var
  Src, R: TRaster;
  X, Y, L, T, MinV, MaxV: Integer;
  Q: TWarpQuad;
  O: TImgObject;
  D: TImgDocument;
  S: TSmartObject;
  Ok: Boolean;
begin
  Src := TRaster.Create(60, 40);
  try
    Src.Clear(MakePixel(30, 120, 200, 255));
    R := SmartResampleRect(Src, 10, 5, 30, 25, L, T);
    try
      Ok := (R <> nil) and (L = 10) and (T = 5) and (R.Width = 20) and (R.Height = 20);
      if Ok then
        for Y := 0 to R.Height - 1 do
          for X := 0 to R.Width - 1 do
            with R[X, Y] do
              if (R <> 30) or (G <> 120) or (B <> 200) or (A <> 255) then Ok := False;
      Check(Ok, 'a flat picture reduced stays exactly flat (ringing clamped)');
    finally
      R.Free;
    end;
    (* one-pixel stripes reduced by 3: each output averages its footprint *)
    for Y := 0 to Src.Height - 1 do
      for X := 0 to Src.Width - 1 do
        if Odd(X) then Src[X, Y] := MakePixel(255, 255, 255, 255) else Src[X, Y] := MakePixel(0, 0, 0, 255);
    R := SmartResampleRect(Src, 0, 0, 20, 40, L, T);
    try
      MinV := 255;
      MaxV := 0;
      for X := 2 to R.Width - 3 do
      begin
        MinV := Min(MinV, R[X, 20].R);
        MaxV := Max(MaxV, R[X, 20].R);
      end;
      Check((MinV > 70) and (MaxV < 185), Format('fine stripes average instead of aliasing (%d..%d)', [MinV, MaxV]));
    finally
      R.Free;
    end;
    (* a fractional edge: its coverage as alpha *)
    Src.Clear(MakePixel(255, 0, 0, 255));
    R := SmartResampleRect(Src, 0.5, 0, 20.5, 10, L, T);
    try
      Check((L = 0) and (R.Width = 21) and (Abs(R[0, 5].A - 128) <= 1) and (R[5, 5].A = 255) and
        (Abs(R[20, 5].A - 128) <= 1), Format('a half-covered edge pixel is half opaque (%d, %d)', [R[0, 5].A, R[20, 5].A]));
    finally
      R.Free;
    end;
    Q := RectQuad(0, 0, 120, 80);
    Check(SmartPlaceReduce(Src, Q, L, T) = nil, 'an enlargement is left to the old sampler');
    Q := RectQuad(0, 0, 30, 20);
    Q[1].Y := 3;
    Check(SmartPlaceReduce(Src, Q, L, T) = nil, 'a quad that is not upright is left to the old sampler');
    Q := RectQuad(0, 0, 30, 20);
    R := SmartPlaceReduce(Src, Q, L, T);
    Check((R <> nil) and (R.Width = 30) and (R.Height = 20), 'an upright reduction is filtered');
    R.Free;
  finally
    Src.Free;
  end;
  (* through a smart object *)
  D := TImgDocument.Create(80, 60, MakePixel(255, 255, 255));
  try
    O := TImgObject.Create('Stripes', 60, 40);
    for Y := 0 to 39 do
      for X := 0 to 59 do
        if Odd(X) then O.Raster[X, Y] := MakePixel(255, 255, 255, 255) else O.Raster[X, Y] := MakePixel(0, 0, 0, 255);
    D.AddObject(O);
    S := SmartConvertToSmart(D, 1);
    Check(S <> nil, 'a smart object of the stripes');
    S.Corners := RectQuad(0, 0, 20, 40);
    Check(S.Render and (S.Raster.Width = 20) and (S.Raster[10, 10].R > 70) and (S.Raster[10, 10].R < 185),
      Format('the smart object scaled to a third: grey, not stripes (%d)', [S.Raster[10, 10].R]));
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* Shadows/Highlights                                                      *)
(* ---------------------------------------------------------------------- *)

function ShFltr: TPsdDescNode;
var
  T: TPsdDescNode;
begin
  (* as Photoshop stores it (ag-psd's smart-filters-3, values changed) *)
  Result := PsdDescNew('adaptCorrect', 'Shadow/Highlight');
  T := Result.AddObj('sdwM', 'adaptCorrectTones', 'Parameters');
  T.SetUnit('Amnt', '#Prc', 60);
  T.SetUnit('Wdth', '#Prc', 40);
  T.SetInt('Rds ', 12);
  T := Result.AddObj('hglM', 'adaptCorrectTones', 'Parameters');
  T.SetUnit('Amnt', '#Prc', 10);
  T.SetUnit('Wdth', '#Prc', 55);
  T.SetInt('Rds ', 20);
  Result.SetDbl('BlcC', 0.02);
  Result.SetDbl('WhtC', 0.03);
  Result.SetInt('Cntr', 7);
  Result.SetInt('ClrC', 25);
end;

procedure TestShadowHigh;
var
  N, Item, N2: TPsdDescNode;
  P: TShParams;
  F: TSmartFilter;
  B: TBytes;
  I, Used: Integer;
  R: TRaster;
  D, D2: TImgDocument;
  O: TImgObject;
  S: TSmartObject;
  Miss, FN: string;
  X, Y: Integer;
begin
  I := SmartFxFindClass('adaptCorrect');
  Check((I >= 0) and (SmartFxName(I) = 'Shadows/Highlights') and not SmartFxIsAdjustment(I) and
    (SmartFxLeftOut('adaptCorrect') = ''), 'Shadows/Highlights is a smart filter this program draws');
  N := ShFltr;
  try
    SmartShFromDesc(N, P);
    Check((P.ShAmount = 60) and (P.ShTone = 40) and (P.ShRadius = 12) and (P.HiAmount = 10) and (P.HiTone = 55) and
      (P.HiRadius = 20) and (Abs(P.BlackClip - 0.02) < 1E-6) and (Abs(P.WhiteClip - 0.03) < 1E-6) and
      (P.Midtone = 7) and (P.Color = 25), 'the descriptor''s keys read (sdwM, hglM, BlcC, WhtC, Cntr, ClrC)');
  finally
    N.Free;
  end;
  (* a 'filterFX' item as Photoshop writes it *)
  Item := PsdDescNew('null');
  Item.SetStr('Nm  ', 'Shado&ws/Highlights...');
  Item.SetBool('enab', True);
  N := ShFltr;
  N.Key := 'Fltr';
  Item.Add(N);
  Item.SetInt('filterID', 655);
  B := PsdDescWrite(Item);
  Item.Free;
  Check(SmartFilterFromPsBytes(B, F) and (F.FilterName = 'PS:Shadows/Highlights') and
    (SmartFilterValue(F, 0) = 60) and (SmartFilterValue(F, 6) = 25), 'a Photoshop item becomes the smart filter');
  SmartFilterSetValue(F, 0, 45);
  B := SmartFilterToPsBytes(F);
  N2 := PsdDescParse(B, 0, Length(B), Used);
  try
    N := nil;
    if N2 <> nil then N := N2.Find('Fltr');
    Check((N <> nil) and (N.ClassId = 'adaptCorrect') and (N.Find('sdwM') <> nil) and
      (Round(N.Find('sdwM').GetDbl('Amnt', -1)) = 45) and (N.Find('hglM').GetInt('Rds ', -1) = 20) and
      (N.GetInt('ClrC', -1) = 25), 'written back with Photoshop''s keys, the edit in it');
  finally
    N2.Free;
  end;
  (* drawn: a dark gradient is lifted *)
  R := TRaster.Create(40, 20);
  try
    for Y := 0 to 19 do
      for X := 0 to 39 do
        R[X, Y] := MakePixel(X * 2, X * 2, X * 2 + 10, 255);
    SmartApplyFilter(F, R);
    Check((R[10, 10].R > 20) and (R[10, 10].A = 255), Format('the shadows are lifted (%d from 20)', [R[10, 10].R]));
  finally
    R.Free;
  end;
  (* a smart object with it: supported, saved and read back *)
  D := TImgDocument.Create(50, 40, MakePixel(255, 255, 255));
  try
    O := TImgObject.Create('Dark', 40, 30);
    for Y := 0 to 29 do
      for X := 0 to 39 do
        O.Raster[X, Y] := MakePixel(X, 20 + Y, 40, 255);
    D.AddObject(O);
    S := SmartConvertToSmart(D, 1);
    SetLength(S.Filters, 1);
    S.Filters[0] := F;
    Check(S.AllFiltersSupported(Miss) and S.Render, 'a smart object with Shadows/Highlights renders');
    FN := OutDir + 'smart13_sh.psd';
    SaveImageFile(D, FN);
    Check(FileHas(FN, 'adaptCorrect') and FileHas(FN, 'sdwM'), 'the PSD holds the adaptCorrect filter');
    D2 := LoadImageFile(FN);
    try
      S := nil;
      for I := 0 to D2.Count - 1 do
        if D2[I] is TSmartObject then S := TSmartObject(D2[I]);
      Check((S <> nil) and (Length(S.Filters) = 1) and (S.Filters[0].FilterName = 'PS:Shadows/Highlights') and
        (SmartFilterValue(S.Filters[0], 0) = 45), 'read back: the filter with its values');
      Check((S <> nil) and S.Live, 'read back: drawn live (FMXPaint''s own render agrees with itself)');
    finally
      D2.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* frames                                                                  *)
(* ---------------------------------------------------------------------- *)

procedure TestFramePlace;
var
  D, D2, Png: TImgDocument;
  U: TUndoStack;
  O: TImgObject;
  S: TSmartObject;
  G, I: Integer;
  FN, PFN: string;
  R: TRaster;
  F: TSmartFilter;
begin
  D := TImgDocument.Create(100, 80, MakePixel(255, 255, 255));
  U := TUndoStack.Create(D);
  try
    O := TImgObject.Create('Red', 10, 20);
    O.Raster.Clear(MakePixel(255, 0, 0, 255));
    D.AddObject(O);
    Check(Run(D, U, FrameNewId, ['rect', 'name'], ['20,20,40,40', 'Photo frame']), 'frame-new');
    G := FindFrame(D);
    Check(Run(D, U, FramePlaceId, ['index', 'layer'], [IntToStr(G), '1']), 'frame-place layer=');
    G := FindFrame(D);
    O := D[G - 1];
    Check(O is TSmartObject, 'the layer placed in the frame is a smart object');
    if O is TSmartObject then
    begin
      S := TSmartObject(O);
      Check((S.Source.FileType = 'png ') and (S.Source.Picture.Width = 10) and (S.Source.Picture.Height = 20),
        'its source is the layer''s own pixels (10 x 20, PNG)');
      Check((Round(S.Corners[0].X) = 20) and (Round(S.Corners[0].Y) = 0) and (Round(S.Corners[2].X) = 60) and
        (Round(S.Corners[2].Y) = 80) and (S.Raster.Width = 40) and (S.Raster.Height = 80) and (S.Left = 20),
        Format('placed on the fill rectangle (%dx%d at %d,%d)', [S.Raster.Width, S.Raster.Height, S.Left, S.Top]));
      Check(S.Live and (S.Raster[20, 40].R = 255) and (S.Raster[20, 40].A = 255), 'drawn from its source');
    end;
    U.Undo;
    G := FindFrame(D);
    Check((D[1].Name = 'Red') and not (D[1] is TSmartObject) and (D[1].Raster.Width = 10), 'undo: the plain layer again');
    (* a PNG file *)
    PFN := OutDir + 'smart13_place.png';
    Png := TImgDocument.Create(300, 100, MakePixel(0, 0, 255));
    try
      SaveImageFile(Png, PFN);
    finally
      Png.Free;
    end;
    Check(Run(D, U, FramePlaceId, ['file', 'fit'], [PFN, 'fit']), 'frame-place file= fit=fit');
    G := FindFrame(D);
    O := D[G - 1];
    Check((O is TSmartObject) and (TSmartObject(O).Source.FileType = 'png ') and
      (TSmartObject(O).Source.Picture.Width = 300), 'a file: a smart object embedding the file (PNG, 300 wide)');
    Check((O.Raster.Width = 40) and (O.Raster.Height = 13) and (O.Left = 20), Format('fitted: %dx%d at %d,%d',
      [O.Raster.Width, O.Raster.Height, O.Left, O.Top]));
    R := Comp8(D);
    try
      Check((R[40, 40].B = 255) and (R[40, 40].R = 0), 'the file''s picture shows in the frame');
    finally
      R.Free;
    end;
    (* a smart object placed keeps its filters *)
    U.Undo;
    O := TImgObject.Create('Grey', 30, 30);
    O.Raster.Clear(MakePixel(60, 60, 60, 255));
    D.AddObject(O);
    S := SmartConvertToSmart(D, D.Count - 1);
    SmartFilterNew('Gaussian Blur', F);
    SetLength(S.Filters, 1);
    S.Filters[0] := F;
    S.Render;
    G := FindFrame(D);
    Check(Run(D, U, FramePlaceId, ['index', 'layer'], [IntToStr(G), IntToStr(D.Count - 1)]), 'frame-place a smart object');
    G := FindFrame(D);
    O := D[G - 1];
    Check((O is TSmartObject) and (Length(TSmartObject(O).Filters) = 1) and (O.Raster.Width >= 40),
      'a smart object keeps its filters and is scaled to the frame');
    (* PSD *)
    U.Undo;
    G := FindFrame(D);
    Check(Run(D, U, FramePlaceId, ['index', 'file'], [IntToStr(G), PFN]), 'frame-place file= (fill)');
    FN := OutDir + 'smart13_frame.psd';
    SaveImageFile(D, FN);
    Check(FileHas(FN, 'frgb') and FileHas(FN, 'SoLd') and FileHas(FN, 'lnk2'),
      'the PSD has the frame (frgb), the placed layer (SoLd) and the embedded file (lnk2)');
    D2 := LoadImageFile(FN);
    try
      G := FindFrame(D2);
      Check((G > 0) and (D2[G - 1] is TSmartObject) and (D2[G - 1].Depth = D2[G].Depth + 1),
        'read back: a smart object inside the frame');
      if (G > 0) and (D2[G - 1] is TSmartObject) then
      begin
        S := TSmartObject(D2[G - 1]);
        Check((S.Source.Picture <> nil) and (S.Source.Picture.Width = 300) and (Round(S.Corners[2].X - S.Corners[0].X) = 120),
          Format('read back: the source (300 x 100) on its rectangle (%.1f wide)', [S.Corners[2].X - S.Corners[0].X]));
      end;
      I := FindFrame(D2);
      Check(I = G, 'read back: one frame');
    finally
      D2.Free;
    end;
    FN := OutDir + 'smart13_frame.fxp';
    SaveImageFile(D, FN);
    D2 := LoadImageFile(FN);
    try
      G := FindFrame(D2);
      Check((G > 0) and (D2[G - 1] is TSmartObject) and (TSmartObject(D2[G - 1]).Source.Picture <> nil) and
        (TSmartObject(D2[G - 1]).Source.Picture.Width = 300), '.fxp: the smart object in the frame, with its source');
    finally
      D2.Free;
    end;
  finally
    U.Free;
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* the Photoshop Liquify reference                                         *)
(* ---------------------------------------------------------------------- *)

procedure TestLiquifyReference;
var
  FN: string;
  St: TFileStream;
  D: TImgDocument;
  I, L, T: Integer;
  S: TSmartObject;
  R: TRaster;
  Mean, Pct, Mean0, Pct0: Double;
begin
  FN := GetEnvironmentVariable('FMX_SMART13_LIQUIFY_PSD');
  if (FN = '') or not FileExists(FN) then
  begin
    WriteLn('-- (no FMX_SMART13_LIQUIFY_PSD: the Photoshop Liquify reference is skipped)');
    Exit;
  end;
  (* read with the old sampling, so Photoshop's pixels stay to compare with *)
  SmartReduceEnabled := False;
  try
    St := TFileStream.Create(FN, fmOpenRead or fmShareDenyWrite);
    try
      D := LoadPsdFromStream(St);
    finally
      St.Free;
    end;
  finally
    SmartReduceEnabled := True;
  end;
  try
    S := nil;
    for I := 0 to D.Count - 1 do
      if D[I] is TSmartObject then S := TSmartObject(D[I]);
    Check((S <> nil) and not S.Live, 'the reference, read the old way: Photoshop''s pixels kept');
    if S = nil then Exit;
    SmartReduceEnabled := False;
    R := S.RenderRaster(L, T);
    SmartReduceEnabled := True;
    SmartRastersAgree(R, L, T, S.Raster, S.Left, S.Top, Mean0, Pct0);
    R.Free;
    R := S.RenderRaster(L, T);
    try
      SmartRastersAgree(R, L, T, S.Raster, S.Left, S.Top, Mean, Pct);
    finally
      R.Free;
    end;
    WriteLn(Format('   Liquify against Photoshop: before mean %.2f, %.2f %% > 8; now mean %.2f, %.2f %% > 8',
      [Mean0, Pct0, Mean, Pct]));
    Check((Mean < 1.5) and (Pct < 0.5), 'the Liquify render agrees with Photoshop''s pixels');
  finally
    D.Free;
  end;
  St := TFileStream.Create(FN, fmOpenRead or fmShareDenyWrite);
  try
    D := LoadPsdFromStream(St);
  finally
    St.Free;
  end;
  try
    S := nil;
    for I := 0 to D.Count - 1 do
      if D[I] is TSmartObject then S := TSmartObject(D[I]);
    Check((S <> nil) and S.Live and (PsdLastReasons = ''), 'the file opens with Liquify drawn live');
  finally
    D.Free;
  end;
end;

begin
  NPass := 0;
  NFail := 0;
  OutDir := GetEnvironmentVariable('FMX_TEST_OUT');
  if OutDir = '' then OutDir := GetTempDir;
  OutDir := IncludeTrailingPathDelimiter(OutDir);
  ForceDirectories(OutDir);
  try
    TestReduce;
    TestShadowHigh;
    TestFramePlace;
    TestLiquifyReference;
  except
    on E: Exception do
    begin
      Inc(NFail);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestSmart13: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
