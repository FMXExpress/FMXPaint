program TestCafMacro;

(*
  FMXPaint - Content-Aware Fill as a macro command (ImgHealMacro).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestCafMacro.dpr
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgHeal, ImgHiBit, ImgHiHeal, ImgMacro,
  ImgHealMacro;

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

(* stripes with a hole selected in the middle *)
function MakeDoc(W, H: Integer; Hi: Boolean): TImgDocument;
var
  X, Y: Integer;
  R: TRaster16;
begin
  if Hi then
  begin
    R := TRaster16.Create(W, H);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        R.Pixels[X, Y] := MakePixel16(((X div 4) and 1) * 50000 + Y * 97, 20000 + X * 131,
          (Y * 523) and $FFFF, 65535);
    Result := HiNewDocument(R);
  end
  else
  begin
    Result := TImgDocument.Create(W, H, clWhitePx);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        Result[0].Raster.Pixels[X, Y] := MakePixel(((X div 4) and 1) * 200 + Y mod 50, 80 + X mod 100,
          (Y * 2) and 255, 255);
  end;
  for Y := 20 to 31 do
    for X := 25 to 36 do
      Result.Mask[X, Y] := 255;
end;

function SameRaster(A, B: TRaster): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    CompareMem(@A.Data[0], @B.Data[0], A.Width * A.Height * SizeOf(TPixel));
end;

function Same16(A, B: TRaster16): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    CompareMem(@A.Data[0], @B.Data[0], A.Width * A.Height * SizeOf(TPixel16));
end;

function ProxyMatches(O: TImgObject): Boolean;
var
  I: Integer;
  A, B: TPixel;
begin
  Result := (ObjHi(O) <> nil) and (ObjHi(O).Width = O.Raster.Width) and (ObjHi(O).Height = O.Raster.Height);
  if not Result then Exit;
  for I := 0 to O.Raster.Width * O.Raster.Height - 1 do
  begin
    A := Px16To8(ObjHi(O).Data[I]);
    B := O.Raster.Data[I];
    if (A.R <> B.R) or (A.G <> B.G) or (A.B <> B.B) or (A.A <> B.A) then
    begin
      Result := False;
      Exit;
    end;
  end;
end;

procedure TestRegistry;
var
  C: TMacroCommand;
  P, R: TMacroParams;
  Opt: TContentFillOptions;
  Ok: Boolean;
begin
  C := FindMacroCommand(CafCommandId);
  Check(C <> nil, 'edit.content-aware-fill is registered');
  if C = nil then Exit;
  Check((C.Category = 'Edit') and (C.Caption = 'Content-Aware Fill'), 'caption and category');
  Check((C.ParamIndex('sampling') >= 0) and (C.ParamIndex('margin') >= 0) and
    (C.ParamIndex('adapt') >= 0) and (C.ParamIndex('seed') >= 0), 'typed parameters');
  (* options <-> parameters *)
  Opt := DefaultContentFillOptions;
  Opt.Sampling := fsAroundSelection;
  Opt.Margin := 40;
  Opt.ColorAdapt := False;
  Opt.Seed := 77;
  P := CafParams(Opt);
  try
    R := ResolveMacroParams(C, P);
    try
      Opt := CafOptions(R);
      Check((Opt.Sampling = fsAroundSelection) and (Opt.Margin = 40) and not Opt.ColorAdapt and
        (Opt.Seed = 77), 'parameters round trip');
    finally
      R.Free;
    end;
  finally
    P.Free;
  end;
  (* bad values are refused *)
  P := TMacroParams.Create;
  try
    P.SetStr('sampling', 'everywhere');
    Ok := False;
    try
      ResolveMacroParams(C, P).Free;
    except
      on EMacroError do Ok := True;
    end;
    Check(Ok, 'unknown sampling value refused');
  finally
    P.Free;
  end;
  Check(Pos('Content-Aware Fill', C.Describe(nil)) > 0, 'describe: ' + C.Describe(nil));
end;

procedure TestRun(Hi: Boolean);
var
  D, D2: TImgDocument;
  Opt: TContentFillOptions;
  Want: TRaster;
  Want16: TRaster16;
  P: TMacroParams;
  M: TMacro;
  L: TStringList;
  X, Y, Outside: Integer;
  Before: TRaster;
  Tag: string;
  Err: Boolean;
begin
  if Hi then Tag := ' (16-bit)' else Tag := ' (8-bit)';
  Opt := DefaultContentFillOptions;
  Opt.Seed := 5;
  (* reference: the library call *)
  D := MakeDoc(64, 52, Hi);
  try
    Want := D[0].Raster.Clone;
    Want16 := nil;
    if Hi then
    begin
      Want16 := ObjHi(D[0]).Clone;
      Check(HiContentAwareFill(Want, Want16, D.Mask, 0, 0, Opt, nil), 'reference fill' + Tag);
    end
    else
      Check(ContentAwareFill(Want, D.Mask, 0, 0, Opt, nil), 'reference fill' + Tag);
  finally
    D.Free;
  end;
  D := MakeDoc(64, 52, Hi);
  P := CafParams(Opt);
  M := TMacro.Create;
  L := TStringList.Create;
  try
    Before := D[0].Raster.Clone;
    try
      ExecuteMacroCommand(D, CafCommandId, P, nil);
      Check(SameRaster(D[0].Raster, Want), 'command = ContentAwareFill' + Tag);
      if Hi then
      begin
        Check(HiDocIs16(D) and Same16(ObjHi(D[0]), Want16), 'command fills at 16 bits');
        Check(ProxyMatches(D[0]), 'the proxy is the 16-bit result rounded');
      end;
      Outside := 0;
      for Y := 0 to D.Height - 1 do
        for X := 0 to D.Width - 1 do
          if (D.Mask[X, Y] = 0) and (PCardinal(@D[0].Raster.Data[Y * D.Width + X])^ <>
            PCardinal(@Before.Data[Y * D.Width + X])^) then Inc(Outside);
      Check(Outside = 0, 'nothing changes outside the selection' + Tag);
      Check(not SameRaster(D[0].Raster, Before), 'the hole was filled' + Tag);
    finally
      Before.Free;
    end;
    (* a recorded macro with the step plays back the same *)
    M.Add(CafCommandId, P);
    M.SaveToStrings(L);
    M.Clear;
    M.LoadFromStrings(L);
    Check((M.Count = 1) and (M[0].CommandId = CafCommandId) and (M[0].Params.Int('seed', 0) = 5),
      'macro file round trip' + Tag);
    D2 := MakeDoc(64, 52, Hi);
    try
      PlayMacro(M, D2, nil);
      Check(SameRaster(D2[0].Raster, Want), 'played macro = ContentAwareFill' + Tag);
      if Hi then Check(Same16(ObjHi(D2[0]), Want16), 'played macro at 16 bits');
      (* no selection: an error naming the reason *)
      D2.Mask.Clear;
      Err := False;
      try
        ExecuteMacroCommand(D2, CafCommandId, P, nil);
      except
        on E: EMacroError do Err := Pos('select', E.Message) > 0;
      end;
      Check(Err, 'no selection: error' + Tag);
      (* locked object *)
      D2.Mask[30, 25] := 255;
      D2[0].Locked := True;
      Err := False;
      try
        ExecuteMacroCommand(D2, CafCommandId, P, nil);
      except
        on E: EMacroError do Err := Pos('locked', E.Message) > 0;
      end;
      Check(Err, 'locked object: error' + Tag);
    finally
      D2.Free;
    end;
    (* a result computed ahead (the dialog's worker thread) is used, once *)
    D2 := MakeDoc(64, 52, Hi);
    try
      if Hi then CafOfferResult(D2, D2[0], Opt, Want.Clone, Want16.Clone)
      else CafOfferResult(D2, D2[0], Opt, Want.Clone, nil);
      X := CafOffersUsed;
      ExecuteMacroCommand(D2, CafCommandId, P, nil);
      Check((CafOffersUsed = X + 1) and SameRaster(D2[0].Raster, Want), 'offered result used' + Tag);
      if Hi then Check(Same16(ObjHi(D2[0]), Want16), 'offered 16-bit result used');
    finally
      D2.Free;
    end;
    (* ... but not for other options or other pixels *)
    D2 := MakeDoc(64, 52, Hi);
    try
      CafOfferResult(D2, D2[0], Opt, TRaster.Create(64, 52), nil);
      D2.Mask[2, 2] := 255;   (* the selection changed *)
      X := CafOffersUsed;
      ExecuteMacroCommand(D2, CafCommandId, P, nil);
      Check(CafOffersUsed = X, 'stale offer ignored' + Tag);
    finally
      D2.Free;
    end;
  finally
    D.Free;
    P.Free;
    M.Free;
    L.Free;
    Want.Free;
    Want16.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestRegistry;
    TestRun(False);
    TestRun(True);
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('EXCEPTION: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestCafMacro: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
  begin
    WriteLn('FAIL');
    Halt(1);
  end;
  WriteLn('PASS');
end.
