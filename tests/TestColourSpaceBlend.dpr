program TestColourSpaceBlend;

(*
  FMXPaint - engine tests for working colour spaces (ImgWorkSpace,
  ImgWorkSpaceAdj, ImgWorkSpaceCmd): blend modes, semi-transparent mixing,
  Pass Through groups and adjustment layers composited in Lab or CMYK, at
  8 and 16 bits; the RGB path left alone; undo, .fxp ('WSPC') and PSD
  round trips; the macro command. Expected values are worked out here
  from the conversions and the plain formulas, not from the compositor.
  The match with Photoshop's own composites is TestPsdFidelity's job.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgLayersHi, ImgUndo, ImgFile,
  ImgAdjust, ImgMacro, ImgHiBit, ImgPsd, ImgPsdLayers,
  ImgWorkSpace, ImgWorkSpaceAdj, ImgWorkSpaceCmd;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('  ok   ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('  FAIL ', Msg);
  end;
end;

function Comp(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

function To8(V: Word): Integer;
begin
  Result := (V * 255 + 32767) div 65535;
end;

function PxDiff(const P: TPixel; R, G, B: Double): Integer;
begin
  Result := Max(Abs(P.R - Round(R * 255)), Max(Abs(P.G - Round(G * 255)), Abs(P.B - Round(B * 255))));
end;

function Px(R, G, B: Integer): TPixel;
begin
  Result := MakePixel(R, G, B, 255);
end;

(* a 4x4 document: Back below, Top above with Mode and alpha *)
function TwoLayers(const Back, Top: TPixel; Mode: TBlendMode): TImgDocument;
var
  O: TImgObject;
begin
  Result := TImgDocument.Create(4, 4, Back);
  O := TImgObject.Create('Top', 4, 4);
  O.Raster.Clear(Top);
  O.BlendMode := Mode;
  Result.AddObject(O);
end;

const
  BackC: TPixel = (B: 40; G: 150; R: 200; A: 255);
  TopC: TPixel = (B: 200; G: 60; R: 90; A: 255);

procedure Rgb01(const P: TPixel; out R, G, B: Double);
begin
  R := P.R / 255;
  G := P.G / 255;
  B := P.B / 255;
end;

(* ---------- CMYK ---------- *)

procedure TestCmyk;
var
  D: TImgDocument;
  R: TRaster;
  H: TRaster16;
  DV, SV, RV: TWsVec;
  RR, GG, BB, R0, G0, B0: Double;
  I, Err, MaxErr: Integer;
  Hp: PPixel16;
  Ms: TBlendMode;
  Seps: array[0..3] of TBlendMode;
  T0: Int64;
  SumErr: Double;
begin
  WriteLn('CMYK working space');
  (* the inverse: a colour the CMYK space can print comes back from
     RGB -> CMYK -> RGB (colours outside the gamut cannot) *)
  T0 := GetTickCount64;
  MaxErr := 0;
  SumErr := 0;
  for I := 0 to 255 do
  begin
    SV[0] := (I mod 4) / 3;
    SV[1] := ((I div 4) mod 4) / 3;
    SV[2] := ((I div 16) mod 4) / 3;
    SV[3] := 0.4 + 0.2 * (I div 64);
    WsCmykToRgb(nil, SV, R0, G0, B0);
    WsRgbToCmyk(nil, R0, G0, B0, DV);
    WsCmykToRgb(nil, DV, RR, GG, BB);
    Err := Round(255 * Max(Abs(RR - R0), Max(Abs(GG - G0), Abs(BB - B0))));
    if Err > MaxErr then MaxErr := Err;
    SumErr := SumErr + Err;
  end;
  (* the generic profile has no B2A table: colours at the gamut's edge
     (an ink at 0 or 100%) come back a few levels off *)
  Check((MaxErr <= 10) and (SumErr / 256 <= 1), Format('generic profile: CMYK colours come back from RGB -> CMYK -> RGB (max %d, mean %.2f levels, 256 colours)', [MaxErr, SumErr / 256]));
  WriteLn(Format('       (tables built and checked in %d ms)', [GetTickCount64 - T0]));
  (* opaque white is no ink *)
  WsRgbToCmyk(nil, 1, 1, 1, DV);
  Check((DV[0] > 0.99) and (DV[1] > 0.99) and (DV[2] > 0.99) and (DV[3] > 0.99), 'white is stored as 1 (no ink) in every channel');

  (* separable modes on the stored values *)
  Seps[0] := bmMultiply;
  Seps[1] := bmScreen;
  Seps[2] := bmOverlay;
  Seps[3] := bmColorBurn;
  for I := 0 to 3 do
  begin
    Ms := Seps[I];
    D := TwoLayers(BackC, TopC, Ms);
    try
      SetDocWorkSpace(D, wsCmyk, nil);
      Check(D.CmykBlend and not D.LabBlend and (DocWorkSpace(D) = wsCmyk), 'SetDocWorkSpace sets CMYK');
      R := Comp(D);
      Rgb01(BackC, R0, G0, B0);
      WsRgbToCmyk(nil, R0, G0, B0, DV);
      Rgb01(TopC, R0, G0, B0);
      WsRgbToCmyk(nil, R0, G0, B0, SV);
      for Err := 0 to 3 do RV[Err] := BlendSepF(Ms, DV[Err], SV[Err]);
      WsCmykToRgb(nil, RV, RR, GG, BB);
      Err := PxDiff(R[1, 1], RR, GG, BB);
      Check(Err <= 2, Format('%s: the RGB formula on each stored CMYK channel (off by %d)', [BlendModeName(Ms), Err]));
      R.Free;
      (* 16 bits agrees *)
      HiSetDocumentDepth(D, 16);
      H := TRaster16.Create(0, 0);
      HiComposite(D, H);
      Hp := H.PixelPtr(1, 1);
      Err := Max(Abs(To8(Hp^.R) - Round(RR * 255)), Max(Abs(To8(Hp^.G) - Round(GG * 255)), Abs(To8(Hp^.B) - Round(BB * 255))));
      Check(Err <= 2, Format('%s at 16 bits (off by %d)', [BlendModeName(Ms), Err]));
      H.Free;
      (* RGB stays RGB *)
      HiSetDocumentDepth(D, 8);
      SetDocWorkSpace(D, wsRGB, nil);
      R := Comp(D);
      Rgb01(BackC, R0, G0, B0);
      Rgb01(TopC, RR, GG, BB);
      Err := PxDiff(R[1, 1], BlendSepF(Ms, R0, RR), BlendSepF(Ms, G0, GG), BlendSepF(Ms, B0, BB));
      Check(Err <= 1, Format('%s in an RGB document is unchanged (off by %d)', [BlendModeName(Ms), Err]));
      R.Free;
    finally
      D.Free;
    end;
  end;

  (* Luminosity: K from the source, CMY from the backdrop *)
  D := TwoLayers(BackC, TopC, bmLuminosity);
  try
    SetDocWorkSpace(D, wsCmyk, nil);
    R := Comp(D);
    Rgb01(BackC, R0, G0, B0);
    WsRgbToCmyk(nil, R0, G0, B0, DV);
    Rgb01(TopC, R0, G0, B0);
    WsRgbToCmyk(nil, R0, G0, B0, SV);
    WsBlenderOf(wsCmyk, nil).BlendVec(DV, SV, bmLuminosity, RV);
    WsCmykToRgb(nil, RV, RR, GG, BB);
    Err := PxDiff(R[1, 1], RR, GG, BB);
    Check((Abs(RV[3] - SV[3]) < 1e-9) and (Err <= 2), Format('Luminosity in CMYK: K from the source (off by %d)', [Err]));
    R.Free;
  finally
    D.Free;
  end;

  (* Normal at 50%: the mix happens on the inks *)
  D := TwoLayers(BackC, MakePixel(TopC.R, TopC.G, TopC.B, 128), bmNormal);
  try
    SetDocWorkSpace(D, wsCmyk, nil);
    R := Comp(D);
    Rgb01(BackC, R0, G0, B0);
    WsRgbToCmyk(nil, R0, G0, B0, DV);
    Rgb01(TopC, R0, G0, B0);
    WsRgbToCmyk(nil, R0, G0, B0, SV);
    for Err := 0 to 3 do RV[Err] := DV[Err] + (SV[Err] - DV[Err]) * (128 / 255);
    WsCmykToRgb(nil, RV, RR, GG, BB);
    Err := PxDiff(R[1, 1], RR, GG, BB);
    Check(Err <= 2, Format('semi-transparent Normal mixes in CMYK (off by %d)', [Err]));
    R.Free;
  finally
    D.Free;
  end;

  (* opaque Normal is a copy: no conversion error *)
  D := TwoLayers(BackC, TopC, bmNormal);
  try
    SetDocWorkSpace(D, wsCmyk, nil);
    R := Comp(D);
    Check((R[1, 1].R = TopC.R) and (R[1, 1].G = TopC.G) and (R[1, 1].B = TopC.B), 'opaque Normal in CMYK copies the pixel exactly');
    R.Free;
  finally
    D.Free;
  end;
end;

(* ---------- Lab ---------- *)

function Overlay(D, S: Double): Double;
begin
  if D < 0.5 then Result := 2 * D * S else Result := 1 - 2 * (1 - D) * (1 - S);
end;

procedure TestLab;
var
  D: TImgDocument;
  R: TRaster;
  H: TRaster16;
  DV, SV, RV: TWsVec;
  RR, GG, BB, R0, G0, B0, R1, G1, B1: Double;
  Err: Integer;
  Hp: PPixel16;
begin
  WriteLn('Lab working space');
  Rgb01(BackC, R0, G0, B0);
  Rgb01(TopC, R1, G1, B1);
  WsRgbToLabEnc(R0, G0, B0, DV);
  WsRgbToLabEnc(R1, G1, B1, SV);
  (* Multiply: L multiplies, a and b take Overlay (Margulis) *)
  D := TwoLayers(BackC, TopC, bmMultiply);
  try
    SetDocWorkSpace(D, wsLab, nil);
    Check(D.LabBlend and not D.CmykBlend, 'SetDocWorkSpace sets Lab');
    R := Comp(D);
    RV := DV;
    RV[0] := DV[0] * SV[0];
    RV[1] := Overlay(DV[1], SV[1]);
    RV[2] := Overlay(DV[2], SV[2]);
    WsLabEncToRgb(RV, RR, GG, BB);
    Err := PxDiff(R[1, 1], RR, GG, BB);
    Check(Err <= 2, Format('Lab Multiply: L multiplied, a/b as Overlay (off by %d)', [Err]));
    R.Free;
    HiSetDocumentDepth(D, 16);
    H := TRaster16.Create(0, 0);
    HiComposite(D, H);
    Hp := H.PixelPtr(1, 1);
    Err := Max(Abs(To8(Hp^.R) - Round(RR * 255)), Max(Abs(To8(Hp^.G) - Round(GG * 255)), Abs(To8(Hp^.B) - Round(BB * 255))));
    Check(Err <= 2, Format('Lab Multiply at 16 bits (off by %d)', [Err]));
    H.Free;
  finally
    D.Free;
  end;
  (* Luminosity: L from the source, a/b from the backdrop *)
  D := TwoLayers(BackC, TopC, bmLuminosity);
  try
    SetDocWorkSpace(D, wsLab, nil);
    R := Comp(D);
    RV := DV;
    RV[0] := SV[0];
    WsLabEncToRgb(RV, RR, GG, BB);
    Err := PxDiff(R[1, 1], RR, GG, BB);
    Check(Err <= 2, Format('Lab Luminosity: the source''s L (off by %d)', [Err]));
    R.Free;
  finally
    D.Free;
  end;
  (* modes Photoshop does not offer in Lab composite in RGB *)
  Check(not WsModeAvailable(wsLab, bmDifference) and not WsModeAvailable(wsLab, bmColorDodge) and
    WsModeAvailable(wsLab, bmOverlay) and WsModeAvailable(wsCmyk, bmDifference), 'Lab mode availability');
  D := TwoLayers(BackC, TopC, bmDifference);
  try
    SetDocWorkSpace(D, wsLab, nil);
    R := Comp(D);
    Err := PxDiff(R[1, 1], Abs(R0 - R1), Abs(G0 - G1), Abs(B0 - B1));
    Check(Err <= 1, Format('Difference in a Lab document composites in RGB (off by %d)', [Err]));
    R.Free;
  finally
    D.Free;
  end;
end;

(* ---------- Pass Through ---------- *)

procedure TestPassThrough;
var
  D: TImgDocument;
  O: TImgObject;
  G: TImgObject;
  R: TRaster;
  H: TRaster16;
  DV, SV, RV: TWsVec;
  RR, GG, BB, R0, G0, B0: Double;
  Err, K: Integer;
  Hp: PPixel16;
begin
  WriteLn('Pass Through groups');
  D := TImgDocument.Create(4, 4, BackC);
  try
    O := TImgObject.Create('Top', 4, 4);
    O.Raster.Clear(TopC);
    D.AddObject(O);
    Check(GroupRange(D, 1, 1, 'G'), 'group the layer');
    G := D[D.Count - 1];
    G.BlendMode := bmPassThrough;
    G.Opacity := 128;
    SetDocWorkSpace(D, wsCmyk, nil);
    R := Comp(D);
    Rgb01(BackC, R0, G0, B0);
    WsRgbToCmyk(nil, R0, G0, B0, DV);
    Rgb01(TopC, R0, G0, B0);
    WsRgbToCmyk(nil, R0, G0, B0, SV);
    for K := 0 to 3 do RV[K] := DV[K] + (SV[K] - DV[K]) * (128 / 255);
    WsCmykToRgb(nil, RV, RR, GG, BB);
    Err := PxDiff(R[1, 1], RR, GG, BB);
    Check(Err <= 2, Format('a 50%% Pass Through group mixes in CMYK (off by %d)', [Err]));
    R.Free;
    HiSetDocumentDepth(D, 16);
    H := TRaster16.Create(0, 0);
    HiComposite(D, H);
    Hp := H.PixelPtr(1, 1);
    Err := Max(Abs(To8(Hp^.R) - Round(RR * 255)), Max(Abs(To8(Hp^.G) - Round(GG * 255)), Abs(To8(Hp^.B) - Round(BB * 255))));
    Check(Err <= 2, Format('... and at 16 bits (off by %d)', [Err]));
    H.Free;
  finally
    D.Free;
  end;
end;

(* ---------- adjustments ---------- *)

procedure TestAdjustments;
var
  D: TImgDocument;
  R: TRaster;
  DV: TWsVec;
  RR, GG, BB, R0, G0, B0: Double;
  K, Err: Integer;
begin
  WriteLn('adjustment layers');
  D := TImgDocument.Create(4, 4, BackC);
  try
    AddAdjustmentLayer(D, AdjustDefaults(akInvert));
    SetDocWorkSpace(D, wsCmyk, nil);
    R := Comp(D);
    Rgb01(BackC, R0, G0, B0);
    WsRgbToCmyk(nil, R0, G0, B0, DV);
    for K := 0 to 3 do DV[K] := 1 - DV[K];
    WsCmykToRgb(nil, DV, RR, GG, BB);
    Err := PxDiff(R[1, 1], RR, GG, BB);
    Check(Err <= 2, Format('Invert in CMYK inverts all four channels (off by %d)', [Err]));
    R.Free;
    SetDocWorkSpace(D, wsRGB, nil);
    R := Comp(D);
    Check((R[1, 1].R = 255 - BackC.R) and (R[1, 1].G = 255 - BackC.G) and (R[1, 1].B = 255 - BackC.B),
      'Invert in RGB is unchanged');
    R.Free;
  finally
    D.Free;
  end;
end;

(* ---------- files, undo, macro ---------- *)

procedure TestPersistence;
var
  D, D2: TImgDocument;
  S: TMemoryStream;
  U: TUndoStack;
  P: TMacroParams;
  Blob: TBytes;
  Ok: Boolean;
begin
  WriteLn('undo, files and the macro command');
  D := TwoLayers(BackC, TopC, bmMultiply);
  S := TMemoryStream.Create;
  try
    SetLength(Blob, 8);
    FillChar(Blob[0], 8, 7);
    D[1].WsAdjust := Blob;
    SetDocWorkSpace(D, wsCmyk, nil);
    SaveNativeToStream(D, S);
    S.Position := 0;
    D2 := LoadNativeFromStream(S);
    try
      Check((DocWorkSpace(D2) = wsCmyk) and (Length(D2[1].WsAdjust) = 8) and (D2[1].WsAdjust[3] = 7),
        '.fxp keeps the CMYK working space and the object''s data (WSPC)');
    finally
      D2.Free;
    end;
    SetDocWorkSpace(D, wsLab, nil);
    S.Clear;
    SaveNativeToStream(D, S);
    S.Position := 0;
    D2 := LoadNativeFromStream(S);
    try
      Check(DocWorkSpace(D2) = wsLab, '.fxp keeps the Lab working space');
    finally
      D2.Free;
    end;
    SetDocWorkSpace(D, wsCmyk, nil);
    S.Clear;
    SavePsdToStream(D, S);
    S.Position := 0;
    D2 := LoadPsdFromStream(S);
    try
      Check(DocWorkSpace(D2) = wsCmyk, 'an RGB PSD saved with a CMYK working space opens with it');
    finally
      D2.Free;
    end;
    (* undo *)
    U := TUndoStack.Create(D);
    try
      U.Push('ws');
      SetDocWorkSpace(D, wsRGB, nil);
      U.Undo;
      Check(DocWorkSpace(D) = wsCmyk, 'undo restores the working space');
    finally
      U.Free;
    end;
    (* the macro command *)
    P := TMacroParams.Create;
    try
      P.SetStr('space', 'lab');
      ExecuteMacroCommand(D, WorkSpaceCommandId, P);
      Check(DocWorkSpace(D) = wsLab, 'mode.working-space space=lab');
      P.SetStr('space', 'rgb');
      ExecuteMacroCommand(D, WorkSpaceCommandId, P);
      Check(DocWorkSpace(D) = wsRGB, 'mode.working-space space=rgb');
      P.SetStr('space', 'cmyk');
      P.SetStr('profile', '/no/such/profile.icc');
      Ok := False;
      try
        ExecuteMacroCommand(D, WorkSpaceCommandId, P);
      except
        on E: Exception do Ok := True;
      end;
      Check(Ok and (DocWorkSpace(D) = wsRGB), 'a missing profile is refused and changes nothing');
    finally
      P.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestCmyk;
  TestLab;
  TestPassThrough;
  TestAdjustments;
  TestPersistence;
  WriteLn;
  WriteLn(Format('TestColourSpaceBlend: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
