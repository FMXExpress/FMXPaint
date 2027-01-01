program TestMacro;

(*
  FMXPaint - macro engine tests (console).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestMacro.dpr
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgTone, ImgFile, ImgMask, ImgMacro;

var
  Passed, Failed: Integer;
  Root: string;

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

(* 64 x 48 document: gradient background, a half-transparent second object
   (active) and a rectangular mask *)
function MakeDoc: TImgDocument;
var
  X, Y: Integer;
  Obj: TImgObject;
begin
  Result := TImgDocument.Create(64, 48, clWhitePx);
  for Y := 0 to 47 do
    for X := 0 to 63 do
      Result[0].Raster[X, Y] := MakePixel(X * 4, Y * 5, (X * Y) and 255);
  Obj := Result.AddObject('Top');
  for Y := 10 to 30 do
    for X := 8 to 40 do
      Obj.Raster[X, Y] := MakePixel(200, 40, 90, 180);
  MaskRect(Result.Mask, IntRect(4, 4, 44, 36), moReplace);
end;

function SameComposite(A, B: TImgDocument): Boolean;
var
  RA, RB: TRaster;
  I: Integer;
begin
  Result := False;
  if (A.Width <> B.Width) or (A.Height <> B.Height) or (A.Count <> B.Count) then Exit;
  RA := TRaster.Create(1, 1);
  RB := TRaster.Create(1, 1);
  try
    A.Composite(RA);
    B.Composite(RB);
    for I := 0 to RA.Width * RA.Height - 1 do
      if PCardinal(@RA.Data[I])^ <> PCardinal(@RB.Data[I])^ then Exit;
    Result := True;
  finally
    RA.Free;
    RB.Free;
  end;
end;

function DocHash(D: TImgDocument): Cardinal;
var
  R: TRaster;
  I: Integer;
begin
  R := TRaster.Create(1, 1);
  try
    D.Composite(R);
    Result := 2166136261;
    for I := 0 to R.Width * R.Height - 1 do
      Result := (Result xor PCardinal(@R.Data[I])^) * 16777619;
    Result := Result xor Cardinal(D.Width * 31 + D.Height);
  finally
    R.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)

procedure TestParams;
var
  P: TMacroParams;
  C: TPixel;
  R: TIntRect;
  Raised: Boolean;
  SV: Single;
begin
  P := TMacroParams.Create;
  try
    P.SetInt('w', -12);
    P.SetFloat('f', 2.7);
    P.SetFloat('s', Single(0.1));
    P.SetBool('b', True);
    P.SetColor('c', MakePixel(1, 2, 255, 128));
    P.SetRect('r', IntRect(3, 4, 13, 24));
    P.SetStr('t', 'a "quoted" \ value'#9'x');
    P.SetStr('e', '');
    Check(P.Int('w') = -12, 'int');
    Check(P.Float('f') = Double(2.7), 'float exact');
    Check(MacroFloatStr(2.7) = '2.7', 'float text ' + MacroFloatStr(2.7));
    SV := P.Float('s');
    Check(SV = Single(0.1), 'single round trip');
    Check(P.Str('s') = '0.1', 'single text short: ' + P.Str('s'));
    Check(P.Bool('b'), 'bool');
    C := P.Color('c');
    Check((C.R = 1) and (C.G = 2) and (C.B = 255) and (C.A = 128), 'colour');
    Check(P.Str('c') = '#0102FF80', 'colour text');
    R := P.Rect('r');
    Check((R.Left = 3) and (R.Top = 4) and (R.Right = 13) and (R.Bottom = 24), 'rect');
    Check(P.Str('r') = '3,4,10,20', 'rect text');
    Check(P.Int('missing', 7) = 7, 'default');
    (* encode / decode *)
    with TMacroParams.Create do
    try
      Decode(P.Encode);
      Check(SameAs(P), 'params encode/decode: ' + P.Encode);
      Check(Str('t') = 'a "quoted" \ value'#9'x', 'quoted string');
      Check(Has('e') and (Str('e', 'x') = ''), 'empty string');
    finally
      Free;
    end;
    (* bad typed reads *)
    P.SetStr('w', 'abc');
    Raised := False;
    try
      P.Int('w');
    except
      on E: EMacroError do Raised := Pos('whole number', E.Message) > 0;
    end;
    Check(Raised, 'bad int raises');
    Raised := False;
    try
      P.Decode('a=1 b="open');
    except
      on E: EMacroError do Raised := True;
    end;
    Check(Raised, 'unterminated quote raises');
    Raised := False;
    try
      P.Decode('a=1 a=2');
    except
      on E: EMacroError do Raised := True;
    end;
    Check(Raised, 'duplicate parameter raises');
    Raised := False;
    try
      P.Decode('justaword');
    except
      on E: EMacroError do Raised := True;
    end;
    Check(Raised, 'missing = raises');
  finally
    P.Free;
  end;
end;

procedure TestRoundTrip;
var
  M, M2: TMacro;
  L, L2: TStringList;
  St: TMacroStep;
  I: Integer;
  Same: Boolean;
  FN: string;
begin
  M := TMacro.Create;
  M2 := TMacro.Create;
  L := TStringList.Create;
  L2 := TStringList.Create;
  try
    M.Name := 'Web thumbnail';
    M.Description := 'Resize, sharpen, rotate';
    St := M.Add('image.size', nil);
    St.Params.SetInt('width', 320);
    St.Params.SetInt('height', 240);
    St := M.Add('effect.unsharp-mask', nil);
    St.Params.SetFloat('radius', Single(1.3));
    St.Params.SetFloat('amount', 120);
    St.ShowDialog := True;
    St := M.Add('image.rotate', nil);
    St.Params.SetInt('angle', 90);
    St.Enabled := False;
    St := M.Add('file.export', nil);
    St.Params.SetStr('folder', 'C:\My Pictures\out "x"');
    St.Params.SetStr('name', '{name}_web');
    St.Params.SetStr('format', '.jpg');
    St.ShowDialog := True;
    St.Enabled := False;
    St := M.Add('tone.curves', nil);
    St.Params.SetStr('rgb', '0,0 128,150 255,255');
    M.SaveToStrings(L);
    M2.LoadFromStrings(L);
    M2.SaveToStrings(L2);
    Check(L.Text = L2.Text, 'serialise round trip text');
    Same := (M2.Name = M.Name) and (M2.Description = M.Description) and (M2.Count = M.Count);
    if Same then
      for I := 0 to M.Count - 1 do
        if (M[I].CommandId <> M2[I].CommandId) or (M[I].ShowDialog <> M2[I].ShowDialog) or
          (M[I].Enabled <> M2[I].Enabled) or not M[I].Params.SameAs(M2[I].Params) then Same := False;
    Check(Same, 'parse round trip steps');
    Check(Pos('Step[dialog,off]: file.export', L.Text) > 0, 'flags written');
    Check(M2[3].Params.Str('folder') = 'C:\My Pictures\out "x"', 'quoted folder');
    (* file, UTF-8 *)
    FN := Root + 'm' + MacroFileExt;
    M.Name := 'Größe ändern';
    M.SaveToFile(FN);
    M2.LoadFromFile(FN);
    Check(M2.Name = M.Name, 'UTF-8 name through file');
    Check(M2.Count = 5, 'file step count');
    (* hand-written text with comments, blank lines, odd spacing *)
    L.Clear;
    L.Add('# my macro');
    L.Add('');
    L.Add('  FXMacro 1  ');
    L.Add('name = Hand made');
    L.Add('Future=ignored');
    L.Add('; comment');
    L.Add('step :   image.flip    direction=vertical  ');
    L.Add('Step[ dialog ]: effect.gaussian-blur radius=2.5');
    M2.LoadFromStrings(L);
    Check((M2.Name = 'Hand made') and (M2.Count = 2) and (M2[0].CommandId = 'image.flip') and
      (M2[0].Params.Str('direction') = 'vertical') and M2[1].ShowDialog, 'hand-written macro');
  finally
    M.Free;
    M2.Free;
    L.Free;
    L2.Free;
  end;
end;

function LoadErr(const Lines: array of string): string;
var
  M: TMacro;
  L: TStringList;
  I: Integer;
begin
  Result := '';
  M := TMacro.Create;
  L := TStringList.Create;
  try
    for I := 0 to High(Lines) do L.Add(Lines[I]);
    try
      M.LoadFromStrings(L);
    except
      on E: EMacroError do Result := E.Message;
    end;
  finally
    L.Free;
    M.Free;
  end;
end;

procedure TestParseErrors;
var
  S: string;
begin
  S := LoadErr(['Name=x', 'Step: image.flip']);
  Check(Pos('not an FMXPaint macro', S) > 0, 'missing header: ' + S);
  S := LoadErr(['FXMacro 2']);
  Check(Pos('version', S) > 0, 'bad version: ' + S);
  S := LoadErr(['FXMacro 1', 'Step: image.flip direction="vertical']);
  Check((Pos('Line 2', S) > 0) and (Pos('quote', S) > 0), 'bad quote with line: ' + S);
  S := LoadErr(['FXMacro 1', '', 'Step[fast]: image.flip']);
  Check((Pos('Line 3', S) > 0) and (Pos('flag', S) > 0), 'bad flag: ' + S);
  S := LoadErr(['FXMacro 1', 'Step: Image Flip']);
  Check(Pos('Line 2', S) > 0, 'bad id: ' + S);
  S := LoadErr(['FXMacro 1', 'garbage line']);
  Check(Pos('Line 2', S) > 0, 'garbage line: ' + S);
  S := LoadErr([]);
  Check(S <> '', 'empty file');
end;

(* parameters that let a command run on MakeDoc *)
procedure SetupParams(Cmd: TMacroCommand; P: TMacroParams);
begin
  if Cmd.Id = 'image.size' then
  begin
    P.SetInt('width', 50);
    P.SetInt('height', 30);
  end
  else if Cmd.Id = 'image.canvas-size' then
  begin
    P.SetInt('width', 80);
    P.SetInt('height', 60);
  end
  else if (Cmd.Id = 'image.crop') or (Cmd.Id = 'mask.rect') or (Cmd.Id = 'mask.ellipse') then
    P.SetRect('rect', IntRect(5, 6, 35, 40))
  else if Cmd.Id = 'file.export' then
  begin
    P.SetStr('folder', Root + 'export');
    P.SetStr('format', '.bmp');
  end
  else if Cmd.Id = 'tone.curves' then
    P.SetStr('rgb', '0,0 100,160 255,255')
  else if Cmd.Id = 'tone.levels' then
  begin
    P.SetStr('rgb', '10,240,1.3,0,255');
    P.SetStr('blue', '0,200,1,20,255');
  end
  else if Cmd.Id = 'object.transform' then
  begin
    P.SetInt('width', 70);
    P.SetInt('height', 50);
    P.SetFloat('angle', 15);
  end
  else if Cmd.Id = 'object.select' then
    P.SetStr('which', 'bottom')
  else if Cmd.Id = 'object.properties' then
  begin
    P.SetInt('opacity', 100);
    P.SetStr('blend', 'multiply');
  end
  else if Cmd.Id = 'mode.indexed' then
    P.SetInt('colors', 16);
end;

procedure TestEveryCommand;
var
  I, Changed, Unchanged: Integer;
  Cmd: TMacroCommand;
  D: TImgDocument;
  P: TMacroParams;
  Ctx: TMacroContext;
  H0: Cardinal;
  Ok: Boolean;
  Names: string;
begin
  Check(MacroCommandCount >= 40 + FilterCount, Format('command count %d', [MacroCommandCount]));
  Check(FindMacroCommand(EffectCommandId(FindFilter('Gaussian Blur'))) <> nil, 'effect registered');
  Check(EffectCommandId(FindFilter('Gaussian Blur')) = 'effect.gaussian-blur', 'effect id');
  Changed := 0;
  Unchanged := 0;
  Names := '';
  Ctx := TMacroContext.Create;
  try
    Ctx.SourceFile := Root + 'source.bmp';
    for I := 0 to MacroCommandCount - 1 do
    begin
      Cmd := MacroCommandAt(I);
      D := MakeDoc;
      P := TMacroParams.Create;
      try
        SetupParams(Cmd, P);
        H0 := DocHash(D);
        Ok := True;
        try
          ExecuteMacroCommand(D, Cmd.Id, P, Ctx);
        except
          on E: Exception do
          begin
            Ok := False;
            WriteLn('  ', Cmd.Id, ': ', E.Message);
          end;
        end;
        Check(Ok, 'headless: ' + Cmd.Id);
        if DocHash(D) <> H0 then Inc(Changed)
        else
        begin
          Inc(Unchanged);
          Names := Names + ' ' + Cmd.Id;
        end;
      finally
        P.Free;
        D.Free;
      end;
    end;
    Check(Ctx.Exported.Count = 1, 'export wrote a file');
    if Ctx.Exported.Count = 1 then
      Check(FileExists(Ctx.Exported[0]) and SameText(ExtractFileName(Ctx.Exported[0]), 'source.bmp'),
        'export name ' + Ctx.Exported[0]);
  finally
    Ctx.Free;
  end;
  (* the composite hash cannot see mask-only, selection and no-op commands *)
  WriteLn(Format('  %d commands changed the composite; unchanged:%s', [Changed, Names]));
  Check(Changed >= 70, 'most commands change pixels');
end;

procedure TestReplay;
var
  Direct, Played, Played2: TImgDocument;
  M, M2: TMacro;
  St: TMacroStep;
  Idx: Integer;
  P: array of Single;
  L: TStringList;
  Obj: TImgObject;
begin
  Idx := FindFilter('Unsharp Mask');
  SetLength(P, 3);
  P[0] := 1.7;
  P[1] := 140;
  P[2] := 3;
  (* direct: the engine calls the menu commands make *)
  Direct := MakeDoc;
  Direct.ResizeImage(57, 41);
  Obj := Direct.Active;
  ApplyFilter(Idx, Obj.Raster, Direct.Mask, Obj.Left, Obj.Top, P, clBlackPx);
  Direct.RotateImage90CW;
  Direct.FlipImageHorizontal;
  Direct.Active.Opacity := 77;
  Direct.Flatten;

  (* recorded: the same commands as macro steps, saved and loaded as text *)
  M := TMacro.Create;
  M2 := TMacro.Create;
  L := TStringList.Create;
  Played := MakeDoc;
  Played2 := MakeDoc;
  try
    St := M.Add('image.size', nil);
    St.Params.SetInt('width', 57);
    St.Params.SetInt('height', 41);
    St := M.Add(EffectCommandId(Idx), nil);
    EffectToParams(Idx, P, clBlackPx, St.Params);
    St := M.Add('image.rotate', nil);
    St.Params.SetInt('angle', 90);
    St := M.Add('image.flip', nil);
    St.Params.SetStr('direction', 'horizontal');
    St := M.Add('object.opacity', nil);
    St.Params.SetInt('opacity', 77);
    M.Add('image.flatten', nil);
    M.SaveToStrings(L);
    M2.LoadFromStrings(L);
    PlayMacro(M2, Played);
    Check(SameComposite(Direct, Played), 'replay = direct (same pixels)');
    Check((Played.Width = 41) and (Played.Height = 57) and (Played.Count = 1), 'replay geometry');
    (* step by step through ExecuteMacroCommand gives the same too *)
    for Idx := 0 to M2.Count - 1 do
      ExecuteMacroCommand(Played2, M2[Idx].CommandId, M2[Idx].Params);
    Check(SameComposite(Direct, Played2), 'execute step by step = direct');
    (* a disabled step is skipped *)
    M2[2].Enabled := False;
    Played2.Free;
    Played2 := MakeDoc;
    PlayMacro(M2, Played2);
    Check((Played2.Width = 41) and (Played2.Height = 57) = False, 'disabled step skipped');
    (* non-interactive playback ignores show-dialog *)
    M2[2].Enabled := True;
    M2[1].ShowDialog := True;
    Played2.Free;
    Played2 := MakeDoc;
    PlayMacro(M2, Played2);
    Check(SameComposite(Direct, Played2), 'show dialog ignored headless');
  finally
    L.Free;
    M.Free;
    M2.Free;
    Direct.Free;
    Played.Free;
    Played2.Free;
  end;
end;

(* the app path: run each command (as RunCmd does) and record it; the
   recording, saved and reloaded, replays to the same pixels *)
procedure RecRun(D: TImgDocument; const Id, Params: string);
var
  P, R: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.Decode(Params);
    R := ResolveMacroParams(FindMacroCommand(Id), P);
    try
      ExecuteMacroCommand(D, Id, R);
      MacroRecorder.Add(Id, R);
    finally
      R.Free;
    end;
  finally
    P.Free;
  end;
end;

procedure TestRecorder;
var
  Live, Played: TImgDocument;
  M, M2: TMacro;
  L: TStringList;
begin
  Check(not MacroRecorder.Recording, 'not recording at start');
  MacroRecorder.Add('image.flip', nil);
  Check(MacroRecorder.Macro.Count = 0, 'not recorded when idle');
  Live := MakeDoc;
  Played := MakeDoc;
  M2 := TMacro.Create;
  L := TStringList.Create;
  M := nil;
  try
    MacroRecorder.Start('Session');
    RecRun(Live, 'image.size', 'width=70 height=52');
    RecRun(Live, 'effect.gaussian-blur', 'radius=2.3');
    RecRun(Live, 'image.rotate', 'angle=90');
    RecRun(Live, 'edit.fill', 'color=#20406080');
    RecRun(Live, 'mask.none', '');
    RecRun(Live, 'tone.levels', 'rgb=12,230,0.8,0,255');
    RecRun(Live, 'object.properties', 'blend=screen opacity=200');
    Check(MacroRecorder.Recording and (MacroRecorder.Macro.Count = 7), 'recorded 7 steps');
    M := MacroRecorder.Stop;
    Check((M <> nil) and not MacroRecorder.Recording and (M.Name = 'Session'), 'stop returns macro');
    Check(M[1].Params.Str('radius') = '2.3', 'recorded value ' + M[1].Params.Str('radius'));
    Check(M[0].Params.Str('units') = 'pixels', 'recorded params are complete');
    M.SaveToStrings(L);
    M2.LoadFromStrings(L);
    PlayMacro(M2, Played);
    Check(SameComposite(Live, Played), 'recorded sequence replays to the same pixels');
    Check(Played.Active.BlendMode = bmScreen, 'recorded object properties');
    (* playing while recording appends the played steps *)
    MacroRecorder.Start('Nested');
    MacroRecorder.AddMacro(M2);
    Check(MacroRecorder.Macro.Count = 7, 'played macro appended');
    MacroRecorder.Cancel;
    Check(not MacroRecorder.Recording and (MacroRecorder.Stop = nil), 'cancel');
  finally
    M.Free;
    M2.Free;
    L.Free;
    Live.Free;
    Played.Free;
  end;
end;

var
  GDialogCalls: Integer;

function TestDialog(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): Boolean;
begin
  Inc(GDialogCalls);
  if P.Int('angle') = 180 then
  begin
    Result := False;
    Exit;
  end;
  P.SetInt('angle', 270);
  Result := True;
end;

procedure TestDialogs;
var
  M: TMacro;
  D, D2: TImgDocument;
  Ctx: TMacroContext;
  Raised: Boolean;
begin
  SetMacroCommandDialog('image.rotate', TestDialog);
  M := TMacro.Create;
  D := MakeDoc;
  D2 := MakeDoc;
  Ctx := TMacroContext.Create;
  try
    Ctx.Interactive := True;
    M.Add('image.rotate', nil).ShowDialog := True;
    PlayMacro(M, D, Ctx);
    D2.RotateImage90CCW;
    Check((GDialogCalls = 1) and SameComposite(D, D2), 'dialog edits the parameters');
    M[0].Params.SetInt('angle', 180);
    Raised := False;
    try
      PlayMacro(M, D, Ctx);
    except
      on E: EMacroCancelled do Raised := True;
    end;
    Check(Raised and SameComposite(D, D2), 'dialog cancel stops playback');
  finally
    SetMacroCommandDialog('image.rotate', nil);
    Ctx.Free;
    M.Free;
    D.Free;
    D2.Free;
  end;
end;

function PlayErr(const Id, Params: string; out StepIdx: Integer; out Unchanged: Boolean): string;
var
  M: TMacro;
  D: TImgDocument;
  H: Cardinal;
begin
  Result := '';
  StepIdx := -1;
  M := TMacro.Create;
  D := MakeDoc;
  try
    M.Add('image.rotate', nil).Params.SetInt('angle', 90);
    M.Add(Id, nil).Params.Decode(Params);
    H := DocHash(D);
    try
      PlayMacro(M, D);
    except
      on E: EMacroStepError do
      begin
        Result := E.Message;
        StepIdx := E.StepIndex;
      end;
    end;
    Unchanged := DocHash(D) = H;
  finally
    M.Free;
    D.Free;
  end;
end;

procedure TestErrors;
var
  S: string;
  Idx: Integer;
  Same: Boolean;
  D: TImgDocument;
  Raised: Boolean;
  M: TMacro;
  Errs: TStringList;
begin
  S := PlayErr('image.sharpen-a-lot', '', Idx, Same);
  Check((Idx = 1) and Same and (Pos('unknown command', S) > 0), 'unknown command: ' + S);
  S := PlayErr('image.size', 'width=abc height=10', Idx, Same);
  Check((Idx = 1) and Same and (Pos('whole number', S) > 0), 'bad int: ' + S);
  S := PlayErr('image.size', 'width=0 height=10', Idx, Same);
  Check((Idx = 1) and Same and (Pos('out of range', S) > 0), 'out of range: ' + S);
  S := PlayErr('image.size', 'width=10 height=10 depth=3', Idx, Same);
  Check((Idx = 1) and Same and (Pos('unknown parameter "depth"', S) > 0), 'unknown param: ' + S);
  S := PlayErr('image.flip', 'direction=diagonal', Idx, Same);
  Check((Idx = 1) and Same and (Pos('not one of', S) > 0), 'bad choice: ' + S);
  S := PlayErr('edit.fill', 'color=red', Idx, Same);
  Check((Idx = 1) and Same and (Pos('colour', S) > 0), 'bad colour: ' + S);
  S := PlayErr('image.crop', 'rect=1,2,3', Idx, Same);
  Check((Idx = 1) and Same and (Pos('rectangle', S) > 0), 'bad rect: ' + S);
  S := PlayErr('effect.gaussian-blur', 'radius=1e9', Idx, Same);
  Check((Idx = 1) and Same, 'effect out of range: ' + S);
  S := PlayErr('tone.levels', 'rgb=1,2,3', Idx, Same);
  (* tone strings are checked when the step runs: step 1 already ran *)
  Check((Idx = 1) and not Same and (Pos('Step 2', S) > 0), 'bad levels at run time: ' + S);
  (* state errors at run time name the step *)
  S := PlayErr('object.delete', '', Idx, Same);
  Check(S = '', 'delete with two objects works');
  D := MakeDoc;
  M := TMacro.Create;
  try
    D.Active.Locked := True;
    M.Add('effect.invert', nil);
    Raised := False;
    try
      PlayMacro(M, D);
    except
      on E: EMacroStepError do Raised := (E.StepIndex = 0) and (Pos('locked', E.Message) > 0);
    end;
    Check(Raised, 'locked object error');
    Raised := False;
    try
      ExecuteMacroCommand(D, 'no.such', nil);
    except
      on E: EMacroError do Raised := Pos('Unknown command', E.Message) > 0;
    end;
    Check(Raised, 'ExecuteMacroCommand unknown');
    (* Validate lists every problem *)
    M.Clear;
    M.Add('x.y', nil);
    M.Add('image.size', nil).Params.SetStr('width', '-5');
    M.Add('image.flip', nil);
    Errs := TStringList.Create;
    try
      Check(not M.Validate(Errs) and (Errs.Count = 2), 'validate collects errors');
    finally
      Errs.Free;
    end;
  finally
    M.Free;
    D.Free;
  end;
end;

procedure TestRegisterApi;
var
  C: TMacroCommand;
  N: Integer;
  D: TImgDocument;
begin
  N := MacroCommandCount;
  C := RegisterMacroCommand('test.noop', 'No-op', 'Test',
    [MPInt('n', 'N', 1, 0, 9), MPOptional(MPStr('s', 'S', ''))], nil);
  Check((MacroCommandCount = N + 1) and (FindMacroCommand('TEST.NOOP') = C), 'register');
  C := RegisterMacroCommand('test.noop', 'No-op 2', 'Test', [], nil);
  Check((MacroCommandCount = N + 1) and (FindMacroCommand('test.noop').Caption = 'No-op 2'),
    're-register replaces');
  D := MakeDoc;
  try
    Check(FindMacroCommand('image.size').Describe(nil) = 'Image Size', 'describe');
  finally
    D.Free;
  end;
end;

procedure TestToneHelpers;
var
  S: TCurveSet;
  LS: TLevelsSet;
  P: TMacroParams;
  D1, D2: TImgDocument;
  L: TToneLuts;
begin
  CurveSetReset(S);
  CurveAddPoint(S.Points[tcMaster], 64, 100);
  CurveAddPoint(S.Points[tcRed], 200, 180);
  LevelsSetReset(LS);
  LS[tcMaster].Gamma := 1.4;
  LS[tcGreen].InBlack := 20;
  P := TMacroParams.Create;
  D1 := MakeDoc;
  D2 := MakeDoc;
  try
    CurveSetToParams(S, P);
    Check((P.Count = 2) and P.Has('rgb') and P.Has('red'), 'curves params');
    ExecuteMacroCommand(D1, 'tone.curves', P);
    CurveSetToLuts(S, L);
    ApplyToneLuts(D2.Active.Raster, D2.Mask, D2.Active.Left, D2.Active.Top, L);
    Check(SameComposite(D1, D2), 'curves = direct LUTs');
    LevelsSetToParams(LS, P);
    Check((P.Count = 2) and (P.Str('rgb') = '0,255,1.4,0,255'), 'levels params ' + P.Str('rgb'));
    ExecuteMacroCommand(D1, 'tone.levels', P);
    LevelsSetToLuts(LS, L);
    ApplyToneLuts(D2.Active.Raster, D2.Mask, D2.Active.Left, D2.Active.Top, L);
    Check(SameComposite(D1, D2), 'levels = direct LUTs');
  finally
    P.Free;
    D1.Free;
    D2.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  Randomize;
  Root := IncludeTrailingPathDelimiter(GetTempDir) + 'fxmacro_test_' + IntToStr(Random(1000000)) + PathDelim;
  ForceDirectories(Root);
  try
    TestParams;
    TestRoundTrip;
    TestParseErrors;
    TestEveryCommand;
    TestReplay;
    TestRecorder;
    TestDialogs;
    TestErrors;
    TestToneHelpers;
    TestRegisterApi;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestMacro: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
  begin
    WriteLn('FAIL');
    Halt(1);
  end;
  WriteLn('PASS');
end.
