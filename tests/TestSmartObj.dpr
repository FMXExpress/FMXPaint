program TestSmartObj;

(*
  FMXPaint - tests for ImgSmartObj (smart objects with smart filters).

  Engine: a smart object renders source -> corners -> filters (opacity,
  blend mode) -> filter mask, and the result equals doing the same steps
  by hand with ImgFilters / ImgWarp. Then moves, clones and undo, the
  .fxp chunk 'SMOB' (and what an older reader sees), the macro commands,
  16-bit documents, Convert to Pixels / to Smart Object.

  PSD: a smart object written by FMXPaint ('SoLd' + global 'lnk2') reads
  back as the same smart object, rendered live because its pixels agree;
  a filter FMXPaint does not draw, stale pixels or a filter mask keep the
  stored pixels with a reason naming the cause; an unedited object is
  written back with the blocks it was read with.

  With PSD_CORPUS set to the psd-tools test file folder, the smart object
  layers of the corpus are checked too: their embedded file placed on
  their corners gives Photoshop's pixels.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPng, ImgPsd, ImgPsdLayers, ImgLayers,
  ImgAdjust, ImgHiBit, ImgFilters, ImgWarp, ImgTransform, ImgUndo, ImgMacro,
  ImgPsdDesc, ImgSmartObj, ImgSmartFx,
  ImgSmartResample; (* smart15 *)

var
  Passed, Failed: Integer;
  Seed: Cardinal = 777;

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
      Result[X, Y] := MakePixel(Clamp255((X * 255) div Max(1, W - 1) + Rnd(40) - 20),
        Clamp255((Y * 255) div Max(1, H - 1) + Rnd(40) - 20),
        Clamp255(128 + Round(100 * Sin((X + Y) / 5)) + Rnd(30)), 255);
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(A.PixelPtr(0, 0), B.PixelPtr(0, 0), A.Width * A.Height * 4));
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(999);
  for I := 0 to A.Width * A.Height - 1 do
  begin
    Result := Max(Result, Abs(A.Data[I].R - B.Data[I].R));
    Result := Max(Result, Abs(A.Data[I].G - B.Data[I].G));
    Result := Max(Result, Abs(A.Data[I].B - B.Data[I].B));
    Result := Max(Result, Abs(A.Data[I].A - B.Data[I].A));
  end;
end;

function Comp(Doc: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  Doc.Composite(Result, False);
end;

(* a document with a background and a 24 x 18 picture at (12, 9) made a
   smart object; the object is active *)
function MakeDoc(out S: TSmartObject): TImgDocument;
var
  O: TImgObject;
  Ph: TRaster;
begin
  Seed := 777;
  Result := TImgDocument.Create(64, 48, MakePixel(240, 240, 250));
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

function NewFilter(const Name: string; P0: Single): TSmartFilter;
begin
  if not SmartFilterNew(Name, Result) then raise Exception.Create('no filter ' + Name);
  Result.Params[0] := P0;
end;

procedure AddF(S: TSmartObject; const F: TSmartFilter);
begin
  SetLength(S.Filters, Length(S.Filters) + 1);
  S.Filters[High(S.Filters)] := F;
end;

(* the filter by hand on the source padded like the renderer pads *)
function ByHand(Src: TRaster; Pad: Integer; const Name: string; const P: array of Single): TRaster;
begin
  Result := TRaster.Create(Src.Width + 2 * Pad, Src.Height + 2 * Pad);
  Result.Clear(MakePixel(0, 0, 0, 0));
  Result.CopyRect(Src, Src.BoundsRect, Pad, Pad);
  ApplyFilter(FindFilter(Name), Result, nil, 0, 0, P, clBlackPx);
end;

(* place R (at L, T) on a transparent document-size canvas *)
function OnCanvas(R: TRaster; L, T, W, H: Integer): TRaster;
begin
  Result := TRaster.Create(W, H);
  Result.Clear(MakePixel(0, 0, 0, 0));
  Result.CopyRect(R, R.BoundsRect, L, T);
end;

(* ---------------------------------------------------------------------- *)

procedure TestEngine;
var
  Doc: TImgDocument;
  S, C: TSmartObject;
  Src, Want, A, B: TRaster;
  L, T, X, Y, Pad: Integer;
  F: TSmartFilter;
  Q: TWarpQuad;
  Ok: Boolean;
begin
  Doc := MakeDoc(S);
  try
    Check(S <> nil, 'Convert to Smart Object makes a smart object');
    Check((Doc[Doc.ActiveIndex] = S) and (Doc.Count = 2), 'it replaces the pixel object');
    Src := S.Source.Picture.Clone;
    try
      Check(S.Render and (S.Left = 12) and (S.Top = 9) and SameRaster(S.Raster, Src),
        'no filters: the render is the source on its corners');
      (* Gaussian Blur *)
      AddF(S, NewFilter('Gaussian Blur', 2));
      Check(S.Render, 'renders with Gaussian Blur');
      Pad := Ceil(2 * 3) + 1;
      Want := ByHand(Src, Pad, 'Gaussian Blur', [2]);
      try
        A := OnCanvas(S.Raster, S.Left, S.Top, 64, 48);
        B := OnCanvas(Want, 12 - Pad, 9 - Pad, 64, 48);
        Check(SameRaster(A, B), 'Gaussian Blur = ApplyFilter on the padded source (the blur spreads out)');
        A.Free;
        B.Free;
      finally
        Want.Free;
      end;
      (* opacity 0 = the source again; a disabled filter = no filter *)
      S.Filters[0].Opacity := 0;
      S.Render;
      A := OnCanvas(S.Raster, S.Left, S.Top, 64, 48);
      B := OnCanvas(Src, 12, 9, 64, 48);
      Check(MaxDiff(A, B) = 0, 'filter opacity 0 leaves the source');
      A.Free;
      S.Filters[0].Opacity := 255;
      S.Filters[0].Enabled := False;
      S.Render;
      A := OnCanvas(S.Raster, S.Left, S.Top, 64, 48);
      Check(SameRaster(A, B), 'a hidden filter is not applied');
      A.Free;
      S.Filters[0].Enabled := True;
      S.FiltersEnabled := False;
      S.Render;
      A := OnCanvas(S.Raster, S.Left, S.Top, 64, 48);
      Check(SameRaster(A, B), 'smart filters switched off as a whole');
      A.Free;
      B.Free;
      S.FiltersEnabled := True;
      (* opacity 50%: between the two *)
      S.Filters[0] := NewFilter('Invert', 0);
      S.Filters[0].Opacity := 128;
      S.Render;
      Ok := True;
      for Y := 0 to 17 do
        for X := 0 to 23 do
          if Abs(S.Raster[X, Y].R - (Src[X, Y].R * 127 + (255 - Src[X, Y].R) * 128 + 127) div 255) > 1 then Ok := False;
      Check(Ok, 'Invert at 50% opacity mixes half way');
      (* blend mode: Multiply of the inverted over the source *)
      S.Filters[0].Opacity := 255;
      S.Filters[0].Blend := bmMultiply;
      S.Render;
      Ok := True;
      for Y := 0 to 17 do
        for X := 0 to 23 do
          if Abs(S.Raster[X, Y].G - (Src[X, Y].G * (255 - Src[X, Y].G) + 127) div 255) > 1 then Ok := False;
      Check(Ok, 'filter blend mode Multiply');
      (* High Pass: flat areas go grey *)
      S.Filters[0] := NewFilter('High Pass', 3);
      S.Render;
      Check(S.Raster[S.Raster.Width div 2, S.Raster.Height div 2].A = 255, 'High Pass keeps alpha');
      (* two filters in order: Invert then Invert = source *)
      SetLength(S.Filters, 0);
      AddF(S, NewFilter('Invert', 0));
      AddF(S, NewFilter('Invert', 0));
      S.Render;
      Check(SameRaster(S.Raster, Src), 'filters apply in list order (two Inverts cancel)');
      (* filter mask: left half filtered only *)
      SetLength(S.Filters, 0);
      AddF(S, NewFilter('Invert', 0));
      S.FilterMask := TLayerMask.CreateMask(64, 48, 0);
      for Y := 0 to 47 do
        for X := 0 to 23 do S.FilterMask.Raster[X, Y] := MakePixel(255, 255, 255, 255);
      S.Render;
      Check((S.Raster[0, 5].R = 255 - Src[0, 5].R) and (S.Raster[20, 5].R = Src[20, 5].R),
        'the filter mask limits the filters (white filtered, black not)');
      S.FilterMaskEnabled := False;
      S.Render;
      Check(S.Raster[20, 5].R = 255 - Src[20, 5].R, 'a disabled filter mask');
      S.FilterMaskEnabled := True;
      (* move, then render: the corners move along *)
      S.Left := S.Left + 5;
      S.Top := S.Top - 2;
      S.Render;
      Check((S.Left = 17) and (S.Top = 7) and (Round(S.Corners[0].X) = 17) and (Round(S.Corners[0].Y) = 7),
        'a moved smart object renders where it was moved');
      (* perspective corners = PerspectiveWarp *)
      FreeAndNil(S.FilterMask);
      SetLength(S.Filters, 0);
      Q[0].X := 10; Q[0].Y := 5;
      Q[1].X := 40; Q[1].Y := 8;
      Q[2].X := 44; Q[2].Y := 40;
      Q[3].X := 6; Q[3].Y := 30;
      S.Corners := Q;
      S.RenderLeft := S.Left;
      S.RenderTop := S.Top;
      (* ---- smart15: with the filtered resampler off, PerspectiveWarp
         exactly; on, the same place, the inside within a few levels ---- *)
      SmartXformEnabled := False;
      S.Render;
      SmartXformEnabled := True;
      Want := PerspectiveWarp(Src, 0, 0, Q, rqBilinear, L, T);
      Check(SameRaster(Want, S.Raster) and (S.Left = L) and (S.Top = T), 'free-transform corners = PerspectiveWarp (resampler off)');
      S.Render;
      Check((Abs(S.Left - L) <= 1) and (Abs(S.Top - T) <= 1) and (Abs(S.Raster.Width - Want.Width) <= 2) and
        (Abs(S.Raster.Height - Want.Height) <= 2) and (S.Raster[25 - S.Left, 20 - S.Top].A = 255),
        'free-transform corners: the filtered resampler draws the same quad');
      (* ---- end smart15 ---- *)
      Want.Free;
      (* clones share the source, own the rest *)
      AddF(S, NewFilter('Gaussian Blur', 1.5));
      C := TSmartObject(S.Clone);
      try
        Check((C.Source = S.Source) and (Length(C.Filters) = 1) and (C.Filters[0].Params[0] = 1.5),
          'clone: same source, copied filters');
        C.Filters[0].Params[0] := 4;
        Check(S.Filters[0].Params[0] = 1.5, 'clone: its filters are its own');
      finally
        C.Free;
      end;
      Check(S.Source.Picture <> nil, 'freeing a clone keeps the shared source');
    finally
      Src.Free;
    end;
    (* Convert to Pixels *)
    Want := Comp(Doc);
    try
      Check(SmartConvertToPixels(Doc, Doc.ActiveIndex) <> nil, 'Convert to Pixels');
      Check(not (Doc[Doc.ActiveIndex] is TSmartObject), 'the object is plain pixels now');
      A := Comp(Doc);
      Check(SameRaster(A, Want), 'Convert to Pixels keeps the picture');
      A.Free;
    finally
      Want.Free;
    end;
  finally
    Doc.Free;
  end;
  (* the filter list *)
  Check(SmartFilterChoiceCount >= 10, 'smart filter choices');
  Ok := True;
  for X := 0 to SmartFilterChoiceCount - 1 do
    if not SmartFilterNew(SmartFilterChoice(X), F) or (F.FilterName = '') or (F.PsClass = '') then Ok := False
    else if not SameText(F.FilterName, 'High Pass') and (FindFilter(F.FilterName) < 0) and
      (SmartFxFindId(F.FilterName) < 0) then Ok := False;
  Check(Ok, 'every choice maps to an FMXPaint filter and a Photoshop class');
end;

procedure TestUndoAndHiBit;
var
  Doc: TImgDocument;
  S: TSmartObject;
  U: TUndoStack;
  Before, A: TRaster;
begin
  Doc := MakeDoc(S);
  U := TUndoStack.Create(Doc, 64 * 1024 * 1024);
  try
    Before := Comp(Doc);
    U.Push('Add smart filter');
    AddF(S, NewFilter('Gaussian Blur', 3));
    S.Render;
    Doc.Changed;
    A := Comp(Doc);
    Check(not SameRaster(A, Before), 'the filter changes the picture');
    A.Free;
    U.Undo;
    A := Comp(Doc);
    Check(SameRaster(A, Before), 'undo brings the picture back');
    A.Free;
    Check((Doc[Doc.Count - 1] is TSmartObject) and (Length(TSmartObject(Doc[Doc.Count - 1]).Filters) = 0),
      'undo restores a smart object without the filter');
    Before.Free;
  finally
    U.Free;
    Doc.Free;
  end;
  (* 16-bit document: the render gets a 16-bit companion *)
  Doc := MakeDoc(S);
  try
    Doc.BitDepth := 16;
    Doc.SyncHi;
    Doc.ActiveIndex := Doc.Count - 1;
    ExecuteMacroCommand(Doc, 'object.smart-filter-add', nil);
    S := TSmartObject(Doc[Doc.Count - 1]);
    Check((S.Hi <> nil) and (S.Hi.HiWidth = S.Raster.Width) and (S.Hi.HiHeight = S.Raster.Height),
      '16-bit document: the render has its 16-bit pixels');
  finally
    Doc.Free;
  end;
end;

function StripChunk(S: TMemoryStream; const Skip: AnsiString): TMemoryStream;
var
  P: PByte;
  Pos, Len: Integer;
  Id: AnsiString;
begin
  Result := TMemoryStream.Create;
  P := S.Memory;
  Result.WriteBuffer(P^, 8);
  Pos := 8;
  while Pos + 8 <= S.Size do
  begin
    SetLength(Id, 4);
    Move((P + Pos)^, Id[1], 4);
    Len := PInteger(P + Pos + 4)^;
    if Id <> Skip then Result.WriteBuffer((P + Pos)^, 8 + Len);
    Inc(Pos, 8 + Len);
  end;
  Result.Position := 0;
end;

procedure TestFxp;
var
  Doc, L: TImgDocument;
  S, T: TSmartObject;
  M, M2: TMemoryStream;
  Want, Got: TRaster;
  F: TSmartFilter;
  X, Y: Integer;
begin
  Doc := MakeDoc(S);
  try
    AddF(S, NewFilter('Gaussian Blur', 1.5));
    F := NewFilter('Unsharp Mask', 1);
    F.Params[1] := 150;
    F.Opacity := 200;
    F.Blend := bmScreen;
    AddF(S, F);
    S.Filters[0].Enabled := False;
    S.FilterMask := TLayerMask.CreateMask(30, 20, 255);
    S.FilterMask.Left := 5;
    S.FilterMask.Top := 4;
    for Y := 0 to 19 do
      for X := 0 to 9 do S.FilterMask.Raster[X, Y] := MakePixel(0, 0, 0, 255);
    S.Render;
    Want := Comp(Doc);
    M := TMemoryStream.Create;
    try
      SaveNativeToStream(Doc, M);
      M.Position := 0;
      L := LoadNativeFromStream(M);
      try
        Check(L[L.Count - 1] is TSmartObject, '.fxp: the smart object comes back');
        T := TSmartObject(L[L.Count - 1]);
        Check((Length(T.Filters) = 2) and not T.Filters[0].Enabled and (T.Filters[1].FilterName = 'Unsharp Mask') and
          (T.Filters[1].Params[1] = 150) and (T.Filters[1].Opacity = 200) and (T.Filters[1].Blend = bmScreen),
          '.fxp: filters, order, settings, opacity and blend mode');
        Check((T.FilterMask <> nil) and (T.FilterMask.Left = 5) and (T.FilterMask.ValueAt(6, 6) = 0) and
          (T.FilterMask.ValueAt(20, 6) = 255) and (T.FilterMask.DefaultColor = 255), '.fxp: the filter mask');
        Check((T.Source <> nil) and (T.Source.Picture <> nil) and SameRaster(T.Source.Picture, S.Source.Picture),
          '.fxp: the embedded source');
        Got := Comp(L);
        Check(SameRaster(Got, Want), '.fxp: same picture');
        Got.Free;
        (* rendering again after the round trip gives the same pixels *)
        T.Render;
        L.Changed;
        Got := Comp(L);
        Check(SameRaster(Got, Want), '.fxp: the reloaded object renders the same');
        Got.Free;
      finally
        L.Free;
      end;
      (* an older reader skips SMOB: plain pixels, same picture *)
      M2 := StripChunk(M, 'SMOB');
      try
        L := LoadNativeFromStream(M2);
        try
          Check(not (L[L.Count - 1] is TSmartObject), '.fxp without SMOB: a plain object');
          Got := Comp(L);
          Check(SameRaster(Got, Want), '.fxp without SMOB: the same picture');
          Got.Free;
        finally
          L.Free;
        end;
      finally
        M2.Free;
      end;
    finally
      M.Free;
      Want.Free;
    end;
  finally
    Doc.Free;
  end;
end;

procedure TestMacros;
var
  Doc: TImgDocument;
  S: TSmartObject;
  P: TMacroParams;
  Ids: array[0..9] of string;
  I: Integer;
  Ok: Boolean;
  A, B: TRaster;
begin
  Ids[0] := 'object.to-smart';
  Ids[1] := 'object.smart-to-pixels';
  Ids[2] := 'object.smart-filter-add';
  Ids[3] := 'object.smart-filter-toggle';
  Ids[4] := 'object.smart-filter-move';
  Ids[5] := 'object.smart-filter-delete';
  Ids[6] := 'object.smart-filter-params';
  Ids[7] := 'object.smart-filters-enable';
  Ids[8] := 'object.smart-filter-mask-from-selection';
  Ids[9] := 'object.smart-filter-mask-delete';
  Ok := True;
  for I := 0 to 9 do
    if FindMacroCommand(Ids[I]) = nil then Ok := False;
  Check(Ok, 'the ten smart object commands are registered');
  Doc := MakeDoc(S);
  P := TMacroParams.Create;
  try
    A := Comp(Doc);
    P.SetStr('filter', 'Gaussian Blur');
    P.SetFloat('p0', 2.5);
    ExecuteMacroCommand(Doc, 'object.smart-filter-add', P);
    P.Clear;
    P.SetStr('filter', 'Invert');
    ExecuteMacroCommand(Doc, 'object.smart-filter-add', P);
    S := TSmartObject(Doc[Doc.ActiveIndex]);
    Check((Length(S.Filters) = 2) and (S.Filters[0].Params[0] = 2.5) and (S.Filters[1].FilterName = 'Invert'),
      'macro: add two filters');
    P.Clear;
    P.SetInt('index', 1);
    P.SetInt('to', 0);
    ExecuteMacroCommand(Doc, 'object.smart-filter-move', P);
    Check(S.Filters[0].FilterName = 'Invert', 'macro: move a filter');
    P.Clear;
    P.SetInt('index', 0);
    P.SetBool('enabled', False);
    ExecuteMacroCommand(Doc, 'object.smart-filter-toggle', P);
    Check(not S.Filters[0].Enabled, 'macro: hide a filter');
    P.Clear;
    P.SetInt('index', 1);
    P.SetFloat('p0', 4);
    P.SetInt('opacity', 128);
    P.SetStr('blend', 'Screen');
    ExecuteMacroCommand(Doc, 'object.smart-filter-params', P);
    Check((S.Filters[1].Params[0] = 4) and (S.Filters[1].Opacity = 128) and (S.Filters[1].Blend = bmScreen),
      'macro: filter settings, opacity and blend mode');
    Doc.Mask.Clear;
    Doc.Mask[20, 15] := 255;
    ExecuteMacroCommand(Doc, 'object.smart-filter-mask-from-selection', nil);
    Check((S.FilterMask <> nil) and (S.FilterMask.ValueAt(20, 15) = 255) and (S.FilterMask.ValueAt(21, 15) = 0),
      'macro: filter mask from the selection');
    ExecuteMacroCommand(Doc, 'object.smart-filter-mask-delete', nil);
    Check(S.FilterMask = nil, 'macro: delete the filter mask');
    P.Clear;
    P.SetBool('enabled', False);
    ExecuteMacroCommand(Doc, 'object.smart-filters-enable', P);
    Doc.Changed;
    B := Comp(Doc);
    Check(SameRaster(A, B), 'macro: smart filters off = the plain source');
    B.Free;
    P.Clear;
    P.SetInt('index', 0);
    ExecuteMacroCommand(Doc, 'object.smart-filter-delete', P);
    Check(Length(S.Filters) = 1, 'macro: delete a filter');
    ExecuteMacroCommand(Doc, 'object.smart-to-pixels', nil);
    Check(not (Doc[Doc.ActiveIndex] is TSmartObject), 'macro: convert to pixels');
    ExecuteMacroCommand(Doc, 'object.to-smart', nil);
    Check(Doc[Doc.ActiveIndex] is TSmartObject, 'macro: convert to smart object');
    Ok := False;
    try
      P.Clear;
      P.SetInt('index', 5);
      ExecuteMacroCommand(Doc, 'object.smart-filter-delete', P);
    except
      on E: EMacroError do Ok := True;
    end;
    Check(Ok, 'macro: a missing filter is an error');
    A.Free;
  finally
    P.Free;
    Doc.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* PSD                                                                     *)
(* ---------------------------------------------------------------------- *)

function SaveLoadPsd(Doc: TImgDocument; out Reasons: string): TImgDocument;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    SavePsdToStream(Doc, M);
    if GetEnvironmentVariable('FMX_TEST_OUT') <> '' then
      M.SaveToFile(IncludeTrailingPathDelimiter(GetEnvironmentVariable('FMX_TEST_OUT')) + 'smart_last.psd');
    M.Position := 0;
    Result := LoadPsdFromStream(M);
    Reasons := PsdLastReasons;
  finally
    M.Free;
  end;
end;

function LastSmart(Doc: TImgDocument): TSmartObject;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to Doc.Count - 1 do
    if Doc[I] is TSmartObject then Result := TSmartObject(Doc[I]);
end;

procedure TestPsd;
var
  Doc, L, L2: TImgDocument;
  S, T: TSmartObject;
  F: TSmartFilter;
  Why, Why2: string;
  Want, Got: TRaster;
  D: TPsdDescNode;
  Used: Integer;
  Keep: TBytes;
begin
  (* a smart object with three filters *)
  Doc := MakeDoc(S);
  try
    AddF(S, NewFilter('Gaussian Blur', 1.5));
    F := NewFilter('Unsharp Mask', 1);
    F.Params[1] := 80;
    F.Params[2] := 3;
    AddF(S, F);
    F := NewFilter('Invert', 0);
    F.Opacity := 102;
    F.Blend := bmMultiply;
    AddF(S, F);
    S.Render;
    Want := Comp(Doc);
    L := SaveLoadPsd(Doc, Why);
    try
      T := LastSmart(L);
      Check(T <> nil, 'PSD: the smart object reads back as one');
      if T <> nil then
      begin
        Check((Length(T.Filters) = 3) and (T.Filters[0].FilterName = 'Gaussian Blur') and
          (T.Filters[1].FilterName = 'Unsharp Mask') and (T.Filters[2].FilterName = 'Invert'),
          'PSD: the filters in order');
        Check((Abs(T.Filters[0].Params[0] - 1.5) < 1e-4) and (Abs(T.Filters[1].Params[1] - 80) < 1e-4) and
          (Abs(T.Filters[1].Params[2] - 3) < 1e-4), 'PSD: filter settings');
        Check((Abs(T.Filters[2].Opacity - 102) <= 1) and (T.Filters[2].Blend = bmMultiply),
          'PSD: per-filter opacity and blend mode');
        Check((T.Source.Picture <> nil) and SameRaster(T.Source.Picture, S.Source.Picture),
          'PSD: the embedded source (lnk2) decodes to the same picture');
        Check((Round(T.Corners[0].X) = 12) and (Round(T.Corners[2].Y) = 27), 'PSD: the corners');
        Check(T.Live and (Pos('smart', Why) = 0), 'PSD: pixels agree, so the object is drawn here (no reason)');
        Got := Comp(L);
        Check(MaxDiff(Got, Want) <= 1, 'PSD: same picture');
        Got.Free;
        (* unedited: written back with the blocks it was read with *)
        Keep := Copy(T.PsdKeep);
        L2 := SaveLoadPsd(L, Why2);
        try
          Check((LastSmart(L2) <> nil) and (Length(LastSmart(L2).Filters) = 3), 'PSD: saved again unchanged');
          Check(Length(Keep) > 8, 'PSD: the read object keeps its blocks for the round trip');
        finally
          L2.Free;
        end;
        (* edit after reading: the edited filter list is written *)
        T.Filters[0].Params[0] := 3;
        T.Render;
        L2 := SaveLoadPsd(L, Why2);
        try
          Check((LastSmart(L2) <> nil) and (Abs(LastSmart(L2).Filters[0].Params[0] - 3) < 1e-4),
            'PSD: an edited filter is written back');
        finally
          L2.Free;
        end;
      end;
    finally
      L.Free;
    end;
    Want.Free;
    (* stored pixels that do not match the filters: kept, with a reason *)
    S.Raster.Clear(MakePixel(255, 0, 0, 255));
    L := SaveLoadPsd(Doc, Why);
    try
      T := LastSmart(L);
      Check((T <> nil) and not T.Live and (T.Raster[3, 3].R = 255) and (T.Raster[3, 3].G = 0),
        'PSD: pixels that differ from the render are kept');
      Check(Pos('computed differently', Why) > 0, 'PSD: ... with the reason "computed differently"');
    finally
      L.Free;
    end;
    (* a filter FMXPaint does not draw *)
    S.Render;
    SetLength(S.Filters, 1);
    S.Filters[0].Name := 'Liquify';
    S.Filters[0].PsClass := 'LqFy';
    S.Filters[0].FilterName := '';
    D := PsdDescNew('filterFX');
    try
      D.SetStr('Nm  ', 'Liquify...');
      D.SetBool('enab', True);
      D.AddObj('Fltr', 'LqFy').SetInt('Angl', 50);
      S.Filters[0].PsDesc := PsdDescWrite(D);
    finally
      D.Free;
    end;
    L := SaveLoadPsd(Doc, Why);
    try
      T := LastSmart(L);
      Check((T <> nil) and not T.Live and (Length(T.Filters) = 1) and (T.Filters[0].Name = 'Liquify') and
        (T.Filters[0].FilterName = ''), 'PSD: an unsupported filter is listed but not drawn');
      Check(Pos('smart filter Liquify', Why) > 0, 'PSD: the reason names it ("smart filter Liquify")');
      if (T <> nil) and (Length(T.Filters) = 1) then
      begin
        D := PsdDescParse(T.Filters[0].PsDesc, 0, Length(T.Filters[0].PsDesc), Used);
        Check((D <> nil) and (D.Find('Fltr') <> nil) and (D.Find('Fltr').GetInt('Angl', 0) = 50),
          'PSD: its Photoshop settings are kept for the next save');
        D.Free;
      end;
    finally
      L.Free;
    end;
  finally
    Doc.Free;
  end;
end;

(* the corpus: smart objects without filters, source placed on corners *)
procedure TestCorpus;
var
  Dir: string;
  Files: TStringList;
  I, J, N, Agree, Refused: Integer;
  Doc: TImgDocument;
  S: TSmartObject;
  R: TRaster;
  RL, RT: Integer;
  Mean, Pct: Double;

  procedure Scan(const D: string);
  var
    R0: TSearchRec;
  begin
    if FindFirst(D + '*', faAnyFile, R0) = 0 then
    begin
      repeat
        if (R0.Name = '.') or (R0.Name = '..') then Continue;
        if (R0.Attr and faDirectory) <> 0 then Scan(D + R0.Name + PathDelim)
        else if (Pos('smart', LowerCase(R0.Name)) > 0) and
          ((LowerCase(ExtractFileExt(R0.Name)) = '.psd') or (LowerCase(ExtractFileExt(R0.Name)) = '.psb')) then
          Files.Add(D + R0.Name);
      until FindNext(R0) <> 0;
      FindClose(R0);
    end;
  end;

begin
  Dir := GetEnvironmentVariable('PSD_CORPUS');
  if Dir = '' then
  begin
    WriteLn('(PSD_CORPUS not set: corpus smart objects skipped)');
    Exit;
  end;
  Dir := IncludeTrailingPathDelimiter(Dir);
  Files := TStringList.Create;
  try
    Scan(Dir);
    Files.Sort;
    N := 0;
    Agree := 0;
    Refused := 0;
    for I := 0 to Files.Count - 1 do
    begin
      try
        Doc := LoadImageFile(Files[I]);
      except
        on E: Exception do Continue;
      end;
      try
        for J := 0 to Doc.Count - 1 do
          if Doc[J] is TSmartObject then
          begin
            S := TSmartObject(Doc[J]);
            if Length(S.Filters) > 0 then Continue;
            Inc(N);
            if not S.CanRender then
            begin
              Inc(Refused);
              WriteLn(Format('  %s / %s: not redrawn here (%s)', [ExtractFileName(Files[I]), S.Name, S.NoRenderWhy]));
              Continue;
            end;
            R := S.RenderRaster(RL, RT);
            try
              if (R <> nil) and SmartRastersAgree(R, RL, RT, S.Raster, S.Left, S.Top, Mean, Pct) then Inc(Agree)
              else WriteLn(Format('  %s / %s: mean %.2f, %.2f%% over 8', [ExtractFileName(Files[I]), S.Name, Mean, Pct]));
            finally
              R.Free;
            end;
          end;
      finally
        Doc.Free;
      end;
    end;
    WriteLn(Format('  corpus: %d smart objects in %d files: %d agree with Photoshop, %d marked as not redrawable',
      [N, Files.Count, Agree, Refused]));
    Check(N > 0, 'corpus: smart objects found and their embedded files decoded');
    Check(Agree + Refused = N, 'corpus: every redrawable smart object = Photoshop''s pixels (source on its corners)');
    Check(Agree >= 14, 'corpus: at least 14 of them redrawable');
  finally
    Files.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestEngine;
  TestUndoAndHiBit;
  TestFxp;
  TestMacros;
  TestPsd;
  TestCorpus;
  WriteLn(Format('TestSmartObj: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
