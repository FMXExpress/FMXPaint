program TestCompose32;

(*
  FMXPaint - engine tests for compositing in linear light (ImgLinear32, the
  wsLinear working space of a 32-bit file) and this round's fill-opacity
  rules (ImgBlendOpts):
  - the sRGB <-> linear tables against the exact curves, and every 16-bit
    level surviving decode + encode;
  - blend modes, opacity and soft edges composited in linear light at 16
    and 8 bits, against the formulas worked out here; RGB left alone;
  - the white matte of a 32-bit merged image taken out in linear light;
  - the working space kept by undo, AssignFrom, .fxp and PSD (FXPD flag), and
    the macro command (space=linear);
  - a Pass Through group with fill under 100 % around an adjustment: the
    same as an isolated group at opacity x fill; one without adjustments
    keeps mixing its pass-through composite;
  - "Transparency shapes layer" off in a special fill mode: the content
    the effects get (colour pulled to the neutral colour by alpha,
    opaque).
  The match with Photoshop's own composites is TestPsdFidelity's job.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgLayersHi, ImgUndo, ImgFile,
  ImgAdjust, ImgMacro, ImgHiBit, ImgPsd, ImgBlendOpts,
  ImgWorkSpace, ImgWorkSpaceAdj, ImgWorkSpaceCmd, ImgLinear32;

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

function Px(R, G, B: Integer): TPixel;
begin
  Result := MakePixel(R, G, B, 255);
end;

(* a 4x4 document: Back below, Top above with Mode, alpha and opacity *)
function TwoLayers(const Back, Top: TPixel; Mode: TBlendMode; Opacity: Byte): TImgDocument;
var
  O: TImgObject;
begin
  Result := TImgDocument.Create(4, 4, Back);
  O := TImgObject.Create('Top', 4, 4);
  O.Raster.Clear(Top);
  O.BlendMode := Mode;
  O.Opacity := Opacity;
  Result.AddObject(O);
end;

function Comp16(D: TImgDocument): TPixel16;
var
  R: TRaster16;
begin
  R := TRaster16.Create(0, 0);
  try
    HiComposite(D, R);
    Result := R.Data[5];
  finally
    R.Free;
  end;
end;

function Comp8(D: TImgDocument): TPixel;
var
  R: TRaster;
begin
  R := TRaster.Create(D.Width, D.Height);
  try
    D.Composite(R, False);
    Result := R.Data[5];
  finally
    R.Free;
  end;
end;

function Lin(V: Integer): Double;
begin
  Result := Lin32DecodeExact(V / 255);
end;

function Enc16(V: Double): Integer;
begin
  Result := Round(Lin32EncodeExact(EnsureRange(V, 0, 1)) * 65535);
end;

procedure TestTables;
var
  I, Worst: Integer;
  V, E, MaxErr: Double;
begin
  WriteLn('the sRGB <-> linear tables');
  Worst := 0;
  MaxErr := 0;
  for I := 0 to 65535 do
  begin
    if Lin32Enc16(Lin32Dec16(I)) <> I then Inc(Worst);
    E := Abs(Lin32Dec16(I) - Lin32DecodeExact(I / 65535));
    if E > MaxErr then MaxErr := E;
  end;
  Check(Worst = 0, 'every 16-bit level survives decode + encode');
  Check(MaxErr < 1E-12, 'the decode table is the exact curve');
  MaxErr := 0;
  for I := 0 to 100000 do
  begin
    V := I / 100000;
    E := Abs(Lin32Encode(V) - Lin32EncodeExact(V));
    if E > MaxErr then MaxErr := E;
  end;
  Check(MaxErr * 65535 < 0.05, Format('the encode table is within 1/20 of a 16-bit level (%.4f)', [MaxErr * 65535]));
  Check(Abs(Lin32DecodeExact(Lin32EncodeExact(0.3)) - 0.3) < 1E-12, 'the exact curves invert each other');
end;

procedure TestBlend;
var
  D: TImgDocument;
  P: TPixel16;
  Q: TPixel;
  Want: Integer;
begin
  WriteLn('blending in linear light');
  (* 50 % white over black: linear 0.5 *)
  D := TwoLayers(Px(0, 0, 0), Px(255, 255, 255), bmNormal, 128);
  try
    HiSetDocumentDepth(D, 16);
    SetDocWorkSpace(D, wsLinear, nil);
    Check(D.LinearBlend and (DocWorkSpace(D) = wsLinear), 'the working space is set');
    P := Comp16(D);
    Want := Enc16(128 / 255);
    Check(Abs(P.R - Want) <= 2, Format('opacity mixes linear values (%d, want %d)', [P.R, Want]));
    SetDocWorkSpace(D, wsRGB, nil);
    P := Comp16(D);
    Check(Abs(P.R - 128 * 257) <= 160, Format('RGB is left alone (%d)', [P.R]));
  finally
    D.Free;
  end;
  (* Multiply: the product of the linear values *)
  D := TwoLayers(Px(200, 100, 50), Px(128, 230, 90), bmMultiply, 255);
  try
    HiSetDocumentDepth(D, 16);
    SetDocWorkSpace(D, wsLinear, nil);
    P := Comp16(D);
    Check((Abs(P.R - Enc16(Lin(200) * Lin(128))) <= 2) and (Abs(P.G - Enc16(Lin(100) * Lin(230))) <= 2) and
      (Abs(P.B - Enc16(Lin(50) * Lin(90))) <= 2), 'Multiply multiplies linear values');
  finally
    D.Free;
  end;
  (* Screen at 16 bits; Linear Dodge (Add) at 8 bits *)
  D := TwoLayers(Px(60, 120, 180), Px(100, 20, 200), bmScreen, 255);
  try
    HiSetDocumentDepth(D, 16);
    SetDocWorkSpace(D, wsLinear, nil);
    P := Comp16(D);
    Want := Enc16(1 - (1 - Lin(60)) * (1 - Lin(100)));
    Check(Abs(P.R - Want) <= 2, 'Screen in linear light');
  finally
    D.Free;
  end;
  D := TwoLayers(Px(60, 120, 180), Px(100, 20, 200), bmAdd, 255);
  try
    SetDocWorkSpace(D, wsLinear, nil);
    Q := Comp8(D);
    Want := Round(Lin32EncodeExact(Min(1, Lin(60) + Lin(100))) * 255);
    Check(Abs(Q.R - Want) <= 1, Format('Linear Dodge adds linear values at 8 bits (%d, want %d)', [Q.R, Want]));
    Check(Q.B = 255, 'and clips at white');
  finally
    D.Free;
  end;
  (* a soft edge: a half-transparent pixel of a Normal layer *)
  D := TwoLayers(Px(0, 0, 0), MakePixel(255, 255, 255, 64), bmNormal, 255);
  try
    HiSetDocumentDepth(D, 16);
    SetDocWorkSpace(D, wsLinear, nil);
    P := Comp16(D);
    Want := Enc16(64 / 255);
    Check(Abs(P.G - Want) <= 2, 'coverage mixes linear values');
  finally
    D.Free;
  end;
end;

procedure TestUnmatte;
var
  C, A: TBytes;
  Lv, Al: Double;
  M: Word;
  Ok: Boolean;
  V: Integer;
begin
  WriteLn('the merged image''s matte');
  (* linear 0.2 at alpha 0.25 over white: 0.2 * 0.25 + 0.75 *)
  SetLength(C, 2);
  SetLength(A, 2);
  Lv := 0.2;
  Al := 0.25;
  M := Round((Lv * Al + 1 - Al) * 65535);
  C[0] := M shr 8;
  C[1] := M and 255;
  M := Round(Al * 65535);
  A[0] := M shr 8;
  A[1] := M and 255;
  Ok := Lin32Unmatte16(C, A, 1);
  V := C[0] shl 8 or C[1];
  Check(Ok and (Abs(V - Round(Lv * 65535)) <= 2), Format('un-matted in linear light (%d)', [V]));
end;

procedure TestPersistence;
var
  D, D2: TImgDocument;
  S: TMemoryStream;
  U: TUndoStack;
  P: TMacroParams;
begin
  WriteLn('undo, files and the macro command');
  D := TwoLayers(Px(10, 20, 30), Px(200, 100, 50), bmMultiply, 255);
  S := TMemoryStream.Create;
  try
    HiSetDocumentDepth(D, 16);
    SetDocWorkSpace(D, wsLinear, nil);
    SaveNativeToStream(D, S);
    S.Position := 0;
    D2 := LoadNativeFromStream(S);
    try
      Check(DocWorkSpace(D2) = wsLinear, '.fxp keeps the linear working space');
    finally
      D2.Free;
    end;
    S.Clear;
    SavePsdToStream(D, S);
    S.Position := 0;
    D2 := LoadPsdFromStream(S);
    try
      Check(DocWorkSpace(D2) = wsLinear, 'a PSD saved from a 32-bit file''s document opens linear again');
    finally
      D2.Free;
    end;
    D2 := TImgDocument.Create(1, 1, Px(0, 0, 0));
    try
      D2.AssignFrom(D);
      Check(D2.LinearBlend, 'AssignFrom copies it');
    finally
      D2.Free;
    end;
    U := TUndoStack.Create(D);
    try
      U.Push('ws');
      SetDocWorkSpace(D, wsRGB, nil);
      U.Undo;
      Check(DocWorkSpace(D) = wsLinear, 'undo restores it');
    finally
      U.Free;
    end;
    P := TMacroParams.Create;
    try
      P.SetStr('space', 'rgb');
      ExecuteMacroCommand(D, WorkSpaceCommandId, P);
      Check(not D.LinearBlend, 'mode.working-space space=rgb');
      P.SetStr('space', 'linear');
      ExecuteMacroCommand(D, WorkSpaceCommandId, P);
      Check(DocWorkSpace(D) = wsLinear, 'mode.working-space space=linear');
      P.SetStr('space', 'lab');
      ExecuteMacroCommand(D, WorkSpaceCommandId, P);
      Check((DocWorkSpace(D) = wsLab) and not D.LinearBlend, 'another space turns it off');
    finally
      P.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

(* Background, a red half-transparent layer, and a Pass Through group
   holding a copy of it (and an Invert adjustment when Adj) *)
function PassDoc(Adj: Boolean; Fill: Byte; Isolated: Boolean): TImgDocument;
var
  O: TImgObject;
  P: TAdjustParams;
  BO: TBlendOptions;
  N: Integer;
begin
  Result := TImgDocument.Create(4, 4, Px(250, 240, 200));
  O := TImgObject.Create('Red', 4, 4);
  O.Raster.Clear(MakePixel(230, 30, 20, 140));
  Result.AddObject(O);
  O := TImgObject.Create('Copy', 4, 4);
  O.Raster.Clear(MakePixel(30, 60, 230, 160));
  O.BlendMode := bmMultiply;
  Result.AddObject(O);
  N := 2;
  if Adj then
  begin
    P := AdjustDefaults(akInvert);
    Result.ActiveIndex := Result.Count - 1;
    AddAdjustmentLayer(Result, P, 'Invert');
    N := 3;
  end;
  GroupRange(Result, 2, N, 'Pass');
  O := Result[Result.Count - 1];
  if Isolated then
  begin
    O.BlendMode := bmNormal;
    O.Opacity := (255 * Fill + 127) div 255;
  end
  else
  begin
    O.BlendMode := bmPassThrough;
    BO := GetBlendOptions(O);
    BO.Fill := Fill;
    SetBlendOptions(O, BO);
  end;
end;

procedure TestPassThroughFill;
var
  D: TImgDocument;
  A, B: TPixel;
  A16, B16: TPixel16;
begin
  WriteLn('Pass Through groups with fill opacity');
  D := PassDoc(True, 102, False);
  try
    Check(PassFillIsolated(D, D.Count - 1), 'one around an adjustment is drawn isolated');
    A := Comp8(D);
  finally
    D.Free;
  end;
  D := PassDoc(True, 102, True);
  try
    B := Comp8(D);
  finally
    D.Free;
  end;
  Check((Abs(A.R - B.R) <= 1) and (Abs(A.G - B.G) <= 1) and (Abs(A.B - B.B) <= 1),
    'as a Normal group at opacity x fill (8-bit)');
  D := PassDoc(True, 102, False);
  try
    HiSetDocumentDepth(D, 16);
    A16 := Comp16(D);
  finally
    D.Free;
  end;
  D := PassDoc(True, 102, True);
  try
    HiSetDocumentDepth(D, 16);
    B16 := Comp16(D);
  finally
    D.Free;
  end;
  Check((Abs(A16.R - B16.R) <= 300) and (Abs(A16.G - B16.G) <= 300) and (Abs(A16.B - B16.B) <= 300),
    'and at 16 bits');
  D := PassDoc(False, 102, False);
  try
    Check(not PassFillIsolated(D, D.Count - 1), 'one without adjustments keeps passing through');
  finally
    D.Free;
  end;
  D := PassDoc(True, 255, False);
  try
    Check(not PassFillIsolated(D, D.Count - 1), 'and so does one at 100 % fill');
  finally
    D.Free;
  end;
end;

procedure TestShapesOff;
var
  D: TImgDocument;
  O: TImgObject;
  BO: TBlendOptions;
  R: TRaster;
  Q: TPixel;
begin
  WriteLn('"Transparency shapes layer" off in a special fill mode');
  D := TwoLayers(Px(100, 100, 100), MakePixel(200, 120, 40, 128), bmColorDodge, 255);
  try
    O := D[1];
    BO := GetBlendOptions(O);
    BO.Fill := 128;
    BO.TransShapes := False;
    SetBlendOptions(O, BO);
    R := FillShapesContent8(O, O.Raster, O.Left, O.Top, bmColorDodge);
    try
      Check(R <> nil, 'the effects get substitute content');
      if R <> nil then
      begin
        Q := R[1, 1];
        Check((Q.A = 255) and (Abs(Q.R - 100) <= 1) and (Abs(Q.G - 60) <= 1) and (Abs(Q.B - 20) <= 1),
          Format('colour pulled to the neutral black by alpha, opaque (%d,%d,%d,%d)', [Q.R, Q.G, Q.B, Q.A]));
      end;
    finally
      R.Free;
    end;
    BO.TransShapes := True;
    SetBlendOptions(O, BO);
    R := FillShapesContent8(O, O.Raster, O.Left, O.Top, bmColorDodge);
    Check(R = nil, 'not with the option on');
    R.Free;
    BO.TransShapes := False;
    BO.Fill := 255;
    SetBlendOptions(O, BO);
    R := FillShapesContent8(O, O.Raster, O.Left, O.Top, bmColorDodge);
    Check(R = nil, 'nor at 100 % fill');
    R.Free;
    R := FillShapesContent8(O, O.Raster, O.Left, O.Top, bmNormal);
    Check(R = nil, 'nor in Normal');
    R.Free;
  finally
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestTables;
    TestBlend;
    TestUnmatte;
    TestPersistence;
    TestPassThroughFill;
    TestShapesOff;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('  FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn;
  WriteLn(Format('TestCompose32: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
