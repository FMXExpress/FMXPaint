program TestBatch;

(*
  FMXPaint - batch engine tests (console).
  Build:
    fpc -Mdelphi -O2 -Cr -Fu../src TestBatch.dpr
  Works in a fresh folder under the system temp dir with BMP/TGA/PPM files.
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgFile, ImgTransform, ImgMacro, ImgBatch,
  ImgHiBit, ImgTiff, ImgBatchHi; (* hiperf: batch at 16 bits *)

type
  TEvents = class
  public
    Calls, CancelAt, Done: Integer;
    LastIndex, LastCount: Integer;
    procedure Progress(Sender: TObject; Index, Count: Integer; const FileName: string;
      var Cancel: Boolean);
    procedure FileDone(Sender: TObject; Res: TBatchFileResult);
  end;

var
  Passed, Failed: Integer;
  Root: string;
  FakeSaves: Integer;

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

procedure TEvents.Progress(Sender: TObject; Index, Count: Integer; const FileName: string;
  var Cancel: Boolean);
begin
  Inc(Calls);
  LastIndex := Index;
  LastCount := Count;
  if (CancelAt >= 0) and (Index = CancelAt) then Cancel := True;
end;

procedure TEvents.FileDone(Sender: TObject; Res: TBatchFileResult);
begin
  Inc(Done);
end;

(* fake "FMX" codec for .png: stores a BMP under the .png name *)
function FakeSave(R: TRaster; const FileName: string; Quality: Integer): Boolean;
var
  M: TMemoryStream;
begin
  Inc(FakeSaves);
  M := TMemoryStream.Create;
  try
    WriteBMP(R, M, 96);
    M.SaveToFile(FileName);
  finally
    M.Free;
  end;
  Result := True;
end;

function FakeLoad(const FileName: string): TRaster;
var
  FS: TFileStream;
  DPI: Integer;
begin
  FS := TFileStream.Create(FileName, fmOpenRead);
  try
    Result := ReadBMP(FS, DPI);
  finally
    FS.Free;
  end;
end;

function Gradient(W, H: Integer): TRaster;
var
  X, Y: Integer;
begin
  Result := TRaster.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[X, Y] := MakePixel(40 + (X * 150) div Max(1, W - 1), 60 + (Y * 120) div Max(1, H - 1), 100);
end;

procedure MakeFile(const Name: string; W, H: Integer);
var
  R: TRaster;
begin
  R := Gradient(W, H);
  try
    SaveRasterToFile(R, Root + Name);
  finally
    R.Free;
  end;
end;

procedure DeleteTree(const Dir: string);
var
  SR: TSearchRec;
  D: string;
begin
  D := IncludeTrailingPathDelimiter(Dir);
  if FindFirst(D + '*', faAnyFile, SR) = 0 then
  begin
    repeat
      if (SR.Name <> '.') and (SR.Name <> '..') then
      begin
        if (SR.Attr and faDirectory) <> 0 then DeleteTree(D + SR.Name)
        else DeleteFile(D + SR.Name);
      end;
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
  RemoveDir(Dir);
end;

function SizeOfFile(const FN: string; out W, H: Integer): Boolean;
var
  R: TRaster;
begin
  Result := False;
  W := 0;
  H := 0;
  if not FileExists(FN) then Exit;
  R := LoadRasterFromFile(FN);
  try
    W := R.Width;
    H := R.Height;
    Result := True;
  finally
    R.Free;
  end;
end;

procedure TestResizeTargets;
var
  S: TBatchStep;
  W, H: Integer;
begin
  S := TBatchStep.Create(bsResize);
  try
    S.ResizeMode := rmFit; S.Width := 100; S.Height := 100;
    ResizeTarget(S, 400, 200, W, H);
    Check((W = 100) and (H = 50), 'fit 400x200 in 100x100');
    ResizeTarget(S, 50, 20, W, H);
    Check((W = 100) and (H = 40), 'fit enlarges');
    S.NoEnlarge := True;
    ResizeTarget(S, 50, 20, W, H);
    Check((W = 50) and (H = 20), 'fit no enlarge');
    S.NoEnlarge := False;
    S.Height := 0;
    ResizeTarget(S, 400, 200, W, H);
    Check((W = 100) and (H = 50), 'fit width only');
    S.ResizeMode := rmPercent; S.Percent := 25;
    ResizeTarget(S, 400, 200, W, H);
    Check((W = 100) and (H = 50), 'percent 25');
    S.ResizeMode := rmExact; S.Width := 33; S.Height := 77;
    ResizeTarget(S, 400, 200, W, H);
    Check((W = 33) and (H = 77), 'exact');
    S.Width := 0; S.Height := 50;
    ResizeTarget(S, 400, 200, W, H);
    Check((W = 100) and (H = 50), 'exact width from aspect');
  finally
    S.Free;
  end;
end;

procedure TestSteps;
var
  S: TBatchStep;
  R: TRaster;
  P: TPixel;
  I: Integer;
begin
  R := Gradient(40, 20);
  S := TBatchStep.Create(bsResize);
  try
    S.ResizeMode := rmExact; S.Width := 30; S.Height := 30; S.KeepAspect := True;
    S.Color := MakePixel(255, 0, 0);
    ApplyBatchStep(S, R);
    Check((R.Width = 30) and (R.Height = 30), 'exact keep aspect pads to 30x30');
    P := R[15, 0];
    Check((P.R = 255) and (P.G = 0) and (P.B = 0), 'pad colour at top');
    P := R[15, 15];
    Check(P.B = 100, 'image in the middle');
    S.KeepAspect := False; S.Width := 10; S.Height := 7;
    ApplyBatchStep(S, R);
    Check((R.Width = 10) and (R.Height = 7), 'exact no aspect 10x7');
    S.Enabled := False; S.Width := 99;
    ApplyBatchStep(S, R);
    Check(R.Width = 10, 'disabled step does nothing');
  finally
    S.Free;
    R.Free;
  end;

  R := Gradient(40, 20);
  S := TBatchStep.Create(bsCanvas);
  try
    S.Relative := False; S.Width := 50; S.Height := 30; S.Anchor := 0;
    S.Color := MakePixel(0, 255, 0);
    ApplyBatchStep(S, R);
    Check((R.Width = 50) and (R.Height = 30), 'canvas absolute');
    Check(R[0, 0].B = 100, 'canvas anchor top-left keeps image at 0,0');
    Check(R[49, 29].G = 255, 'canvas fill bottom-right');
    S.Relative := True; S.Width := 10; S.Height := 10; S.Anchor := 8;
    ApplyBatchStep(S, R);
    Check((R.Width = 60) and (R.Height = 40), 'canvas relative');
    Check((R[0, 0].G = 255) and (R[0, 0].B = 0), 'canvas anchor bottom-right fills top-left');
  finally
    S.Free;
    R.Free;
  end;

  R := Gradient(40, 20);
  S := TBatchStep.Create(bsRotate);
  try
    P := R[0, 0];
    S.Angle := 90;
    ApplyBatchStep(S, R);
    Check((R.Width = 20) and (R.Height = 40), 'rotate 90 swaps size');
    Check(CompareMem(@P, R.PixelPtr(19, 0), 4), 'rotate 90 CW moves top-left to top-right');
    S.Angle := 270;
    ApplyBatchStep(S, R);
    Check(CompareMem(@P, R.PixelPtr(0, 0), 4), 'rotate 270 undoes 90');
    S.Angle := 180;
    ApplyBatchStep(S, R);
    Check(CompareMem(@P, R.PixelPtr(39, 19), 4), 'rotate 180');
  finally
    S.Free;
    R.Free;
  end;

  R := Gradient(40, 20);
  S := TBatchStep.Create(bsFlip);
  try
    P := R[0, 0];
    ApplyBatchStep(S, R);
    Check(CompareMem(@P, R.PixelPtr(39, 0), 4), 'flip horizontal');
    S.Vertical := True;
    ApplyBatchStep(S, R);
    Check(CompareMem(@P, R.PixelPtr(39, 19), 4), 'flip vertical');
  finally
    S.Free;
    R.Free;
  end;

  R := Gradient(40, 20);
  S := TBatchStep.Create(bsGrayscale);
  try
    ApplyBatchStep(S, R);
    P := R[30, 10];
    Check((P.R = P.G) and (P.G = P.B), 'grayscale');
    S.Kind := bsFrame; S.Size := 3; S.Color := MakePixel(0, 0, 255);
    ApplyBatchStep(S, R);
    Check((R.Width = 46) and (R.Height = 26), 'frame grows by 2N');
    Check((R[0, 0].B = 255) and (R[2, 2].B = 255) and (R[3, 3].R = R[3, 3].G), 'frame colour and inner');
  finally
    S.Free;
    R.Free;
  end;

  R := TRaster.Create(20, 20, MakePixel(80, 80, 80));
  for I := 0 to 199 do R.Data[I] := MakePixel(120, 120, 120);
  S := TBatchStep.Create(bsAutoLevels);
  try
    ApplyBatchStep(S, R);
    Check((R[0, 0].R > 200) and (R[5, 15].R < 50), 'auto levels stretches contrast');
    S.Kind := bsEffect;
    S.EffectName := 'Invert';
    S.SetEffectDefaults;
    ApplyBatchStep(S, R);
    Check(R[0, 0].R < 55, 'effect by name (Invert)');
    S.EffectName := 'No Such Effect';
    try
      ApplyBatchStep(S, R);
      Check(False, 'unknown effect raises');
    except
      on E: Exception do Check(Pos('Unknown effect', E.Message) > 0, 'unknown effect raises');
    end;
  finally
    S.Free;
    R.Free;
  end;

  S := TBatchStep.Create(bsEffect);
  try
    S.EffectName := 'Gaussian Blur';
    S.SetEffectDefaults;
    Check(S.Params[0] > 0, 'effect defaults loaded');
    Check(Pos('Gaussian Blur', S.Describe) > 0, 'describe effect');
  finally
    S.Free;
  end;
end;

procedure TestRename;
begin
  Check(ExpandRenamePattern('{name}_{n:3}', 'photo', 7, 10, 20, '.bmp') = 'photo_007', 'rename n:3');
  Check(ExpandRenamePattern('img-{n}-{w}x{h}.{ext}', 'a', 12, 640, 480, '.TGA') = 'img-12-640x480.tga', 'rename all tokens');
  Check(ExpandRenamePattern('{name}/{bogus}', 'x', 1, 1, 1, '.bmp') = 'x_{bogus}', 'rename unknown token kept, slash sanitised');
  Check(ExpandRenamePattern('', 'keep', 1, 1, 1, '.bmp') = 'keep', 'rename empty pattern');
  Check(ExpandRenamePattern('{N:2}', 'x', 3, 1, 1, '') = '03', 'rename token case-insensitive');
end;

procedure TestJobFile;
var
  J, J2: TBatchJob;
  S: TBatchStep;
  L1, L2: TStringList;
begin
  J := TBatchJob.Create;
  J2 := TBatchJob.Create;
  L1 := TStringList.Create;
  L2 := TStringList.Create;
  try
    J.UseFolder := False;
    J.Files.Add('C:\pics\a|b=c%.bmp');
    J.Files.Add('/tmp/x.tga');
    J.Folder := 'Z:\some folder';
    J.Mask := '*.bmp;*.tga';
    J.Recurse := True;
    J.OutputDir := '/tmp/out dir';
    J.Existing := beSkip;
    S := J.AddStep(bsResize); S.ResizeMode := rmPercent; S.Percent := 33.5; S.NoEnlarge := True;
    S := J.AddStep(bsEffect); S.EffectName := 'Dust & Scratches'; S.Params[0] := 2; S.Params[1] := 12.25;
    S := J.AddStep(bsCanvas); S.Anchor := 6; S.Color := MakePixel(1, 2, 3, 4); S.Enabled := False;
    S := J.AddStep(bsRename); S.Pattern := 'x|y={n:4}'; S.StartNumber := 100;
    S := J.AddStep(bsConvert); S.Ext := '.jpg'; S.Quality := 77;
    J.SaveToStrings(L1);
    J2.LoadFromStrings(L1);
    J2.SaveToStrings(L2);
    Check(L1.Text = L2.Text, 'job round trip text');
    Check(not J2.UseFolder and (J2.Files.Count = 2) and (J2.Files[0] = 'C:\pics\a|b=c%.bmp'), 'job files');
    Check((J2.Folder = 'Z:\some folder') and (J2.Mask = '*.bmp;*.tga') and J2.Recurse, 'job folder');
    Check((J2.OutputDir = '/tmp/out dir') and (J2.Existing = beSkip), 'job output');
    Check(J2.StepCount = 5, 'job step count');
    if J2.StepCount = 5 then
    begin
      Check((J2[0].Kind = bsResize) and (J2[0].ResizeMode = rmPercent) and SameValue(J2[0].Percent, 33.5) and J2[0].NoEnlarge, 'step resize');
      Check((J2[1].EffectName = 'Dust & Scratches') and SameValue(J2[1].Params[1], 12.25), 'step effect');
      Check((J2[2].Anchor = 6) and (J2[2].Color.A = 4) and (J2[2].Color.B = 3) and not J2[2].Enabled, 'step canvas');
      Check((J2[3].Pattern = 'x|y={n:4}') and (J2[3].StartNumber = 100), 'step rename');
      Check((J2[4].Ext = '.jpg') and (J2[4].Quality = 77), 'step convert');
    end;
    J2.MoveStep(4, 0);
    Check(J2[0].Kind = bsConvert, 'move step');
    J2.DeleteStep(0);
    Check((J2.StepCount = 4) and (J2[0].Kind = bsResize), 'delete step');
    J.SaveToFile(Root + 'job' + BatchJobExt);
    J2.LoadFromFile(Root + 'job' + BatchJobExt);
    Check(J2.StepCount = 5, 'job file on disk');
    L1.Text := 'hello=1';
    try
      J2.LoadFromStrings(L1);
      Check(False, 'non-job rejected');
    except
      Check(True, 'non-job rejected');
    end;
  finally
    J.Free;
    J2.Free;
    L1.Free;
    L2.Free;
  end;
end;

procedure TestRun;
var
  J: TBatchJob;
  Run: TBatchRunner;
  Ev: TEvents;
  S: TBatchStep;
  Src: TStringList;
  W, H, I, N: Integer;
  Out: string;
begin
  ForceDirectories(Root + 'sub');
  MakeFile('a.bmp', 200, 100);
  MakeFile('b.tga', 120, 240);
  MakeFile('c.ppm', 64, 64);
  MakeFile('sub' + PathDelim + 'd.bmp', 300, 300);
  with TStringList.Create do
  try
    Text := 'not an image';
    SaveToFile(Root + 'notes.txt');
    SaveToFile(Root + 'broken.bmp');
  finally
    Free;
  end;
  Out := Root + 'out' + PathDelim;

  J := TBatchJob.Create;
  Ev := TEvents.Create;
  Src := TStringList.Create;
  try
    J.UseFolder := True;
    J.Folder := Root;
    J.CollectSources(Src);
    Check(Src.Count = 4, 'collect: a, b, broken, c (no txt, no recurse)');
    J.Recurse := True;
    J.CollectSources(Src);
    Check(Src.Count = 5, 'collect recurse');
    J.Mask := '*.bmp';
    J.CollectSources(Src);
    Check(Src.Count = 3, 'collect mask *.bmp recursive');
    J.OutputDir := Root + 'sub';
    J.CollectSources(Src);
    Check(Src.Count = 2, 'collect recurse skips the output folder');
    J.OutputDir := '';
    J.Mask := '';
    J.Recurse := False;

    J.OutputDir := Out;
    S := J.AddStep(bsResize); S.ResizeMode := rmFit; S.Width := 50; S.Height := 50;
    J.AddStep(bsGrayscale);
    S := J.AddStep(bsFrame); S.Size := 2;
    S := J.AddStep(bsConvert); S.Ext := '.bmp';
    S := J.AddStep(bsRename); S.Pattern := 'thumb_{n:2}_{name}_{w}x{h}'; S.StartNumber := 1;

    Run := TBatchRunner.Create(J);
    try
      Run.OnProgress := Ev.Progress;
      Run.OnFileDone := Ev.FileDone;
      Ev.CancelAt := -1;
      N := Run.Run;
      Check(N = 3, 'run: 3 ok');
      Check(Run.FailCount = 1, 'run: broken.bmp failed');
      Check(Run.ResultCount = 4, 'run: 4 results');
      Check(Ev.Done = 4, 'file done events');
      Check((Ev.LastIndex = 4) and (Ev.LastCount = 4), 'final progress call');
      for I := 0 to Run.ResultCount - 1 do
        if Run.Results[I].Status = bfFailed then
          Check(Pos('broken', Run.Results[I].Source) > 0, 'failed one is broken.bmp: ' + Run.Results[I].Message);
      Check(SizeOfFile(Out + 'thumb_01_a_54x29.bmp', W, H) and (W = 54) and (H = 29), 'a: fit 50 + frame 2');
      Check(SizeOfFile(Out + 'thumb_02_b_29x54.bmp', W, H) and (W = 29) and (H = 54), 'b output');
      Check(SizeOfFile(Out + 'thumb_04_c_54x54.bmp', W, H), 'c numbered by source index');

      (* second run, same names: unique suffix *)
      Run.Run;
      Check(FileExists(Out + 'thumb_01_a_54x29 (2).bmp'), 'existing -> unique name');
      J.Existing := beSkip;
      Run.Run;
      Check((Run.SkipCount = 3) and (Run.OKCount = 0), 'existing -> skip');
      J.Existing := beOverwrite;
      Run.Run;
      Check((Run.OKCount = 3) and not FileExists(Out + 'thumb_01_a_54x29 (3).bmp'), 'existing -> overwrite');

      (* cancel after the first file *)
      Ev.CancelAt := 1;
      Ev.Done := 0;
      Run.Run;
      Check(Run.Cancelled and (Run.ResultCount = 1) and (Ev.Done = 1), 'cancel');
      Ev.CancelAt := -1;

      (* no rename, two sources with the same base name -> distinct outputs *)
      J.DeleteStep(J.StepCount - 1);
      J.Existing := beUnique;
      J.UseFolder := False;
      J.Files.Clear;
      MakeFile('dup.bmp', 10, 10);
      MakeFile('dup.tga', 10, 10);
      J.Files.Add(Root + 'dup.bmp');
      J.Files.Add(Root + 'dup.tga');
      J.Files.Add(Root + 'missing.bmp');
      Run.Run;
      Check(FileExists(Out + 'dup.bmp') and FileExists(Out + 'dup (2).bmp'), 'collision within a run');
      Check((Run.FailCount = 1) and (Pos('not found', Run.Results[2].Message) > 0), 'missing file reported');

      (* .png needs the callback *)
      J.Files.Delete(2);
      J[J.StepCount - 1].Ext := '.png';
      Run.Run;
      Check((Run.FailCount = 2) and (Pos('No encoder', Run.Results[0].Message) > 0), 'png without callback fails');
      Run.SaveFunc := FakeSave;
      FakeSaves := 0;
      Run.Run;
      Check((Run.OKCount = 2) and (FakeSaves = 2) and FileExists(Out + 'dup.png'), 'png through callback');
      Run.ExtraSaveExts := '.jpg';
      Run.Run;
      Check(Run.FailCount = 2, 'ExtraSaveExts limits the callback');
      Run.ExtraSaveExts := '';

      (* .png sources need the load callback *)
      J.Files.Clear;
      J.Files.Add(Out + 'dup.png');
      J[J.StepCount - 1].Ext := '.tga';
      Run.Run;
      Check(Run.FailCount = 1, 'png load without callback fails');
      Run.LoadFunc := FakeLoad;
      Run.Run;
      Check((Run.OKCount = 1) and FileExists(Out + 'dup.tga'), 'png load through callback');

      (* folder mode picks up callback extensions *)
      J.UseFolder := True;
      J.Folder := Out;
      J.CollectSources(Src, '.png');
      N := Src.Count;
      J.CollectSources(Src);
      Check(N = Src.Count + 2, 'extra load exts in folder mode');

      (* dry run writes nothing *)
      J.UseFolder := False;
      J.OutputDir := Root + 'dry' + PathDelim;
      Run.DryRun := True;
      Run.Run;
      Check((Run.OKCount = 1) and not DirectoryExists(Root + 'dry'), 'dry run');
    finally
      Run.Free;
    end;
  finally
    J.Free;
    Ev.Free;
    Src.Free;
  end;
end;

(* bsMacro: a recorded .fxmacro replayed headless on every file *)
procedure TestMacroStep;
var
  J, J2: TBatchJob;
  Run: TBatchRunner;
  S: TBatchStep;
  M: TMacro;
  St: TMacroStep;
  Dir, MacroFN, BadFN: string;
  I, W, H: Integer;
  R, Want, Got: TRaster;
  D: TImgDocument;
  Same: Boolean;
  L: TStringList;
const
  Names: array[0..2] of string = ('m1.bmp', 'm2.tga', 'm3.ppm');
  Sizes: array[0..2, 0..1] of Integer = ((90, 60), (40, 80), (33, 33));
begin
  Dir := Root + 'macro' + PathDelim;
  ForceDirectories(Dir + 'in');
  for I := 0 to 2 do MakeFile('macro' + PathDelim + 'in' + PathDelim + Names[I], Sizes[I, 0], Sizes[I, 1]);
  (* Image Size 50% -> Invert -> Rotate 90 -> export a TGA copy *)
  M := TMacro.Create;
  try
    M.Name := 'Half, invert, rotate';
    St := M.Add('image.size', nil);
    St.Params.SetInt('width', 50);
    St.Params.SetInt('height', 50);
    St.Params.SetStr('units', 'percent');
    M.Add('effect.invert', nil);
    St := M.Add('image.rotate', nil);
    St.Params.SetInt('angle', 90);
    St := M.Add('file.export', nil);
    St.Params.SetStr('folder', Dir + 'extra');
    St.Params.SetStr('name', '{name}_{n}');
    St.Params.SetStr('format', '.tga');
    MacroFN := Dir + 'half' + MacroFileExt;
    M.SaveToFile(MacroFN);
    (* the same macro with a bad second step *)
    M[1].CommandId := 'effect.no-such-effect';
    BadFN := Dir + 'bad' + MacroFileExt;
    M.SaveToFile(BadFN);
  finally
    M.Free;
  end;

  J := TBatchJob.Create;
  J2 := TBatchJob.Create;
  L := TStringList.Create;
  try
    J.UseFolder := True;
    J.Folder := Dir + 'in';
    J.OutputDir := Dir + 'out';
    S := J.AddStep(bsMacro);
    S.MacroFile := MacroFN;
    S := J.AddStep(bsConvert);
    S.Ext := '.bmp';
    Check(Pos('half', J[0].Describe) > 0, 'macro step describe: ' + J[0].Describe);
    (* job file round trip keeps the macro step *)
    J.SaveToStrings(L);
    J2.LoadFromStrings(L);
    Check((J2.StepCount = 2) and (J2[0].Kind = bsMacro) and (J2[0].MacroFile = MacroFN),
      'macro step in job file');
    (* dry run: processes, writes nothing (not even the macro's exports) *)
    Run := TBatchRunner.Create(J);
    try
      Run.DryRun := True;
      Run.Run;
      Check((Run.OKCount = 3) and not DirectoryExists(Dir + 'out') and
        not DirectoryExists(Dir + 'extra'), 'macro dry run writes nothing');
    finally
      Run.Free;
    end;
    Run := TBatchRunner.Create(J);
    try
      Run.Run;
      Check(Run.OKCount = 3, Format('macro batch: %d ok, %d failed', [Run.OKCount, Run.FailCount]));
      for I := 0 to Run.ResultCount - 1 do
        if Run.Results[I].Status <> bfOK then WriteLn('  ', Run.Results[I].Message);
    finally
      Run.Free;
    end;
    for I := 0 to 2 do
    begin
      Check(SizeOfFile(Dir + 'out' + PathDelim + ChangeFileExt(Names[I], '.bmp'), W, H) and
        (W = Round(Sizes[I, 1] / 2)) and (H = Round(Sizes[I, 0] / 2)), 'macro output size ' + Names[I]);
      (* the same steps run directly on a document give the same pixels *)
      R := LoadRasterFromFile(Dir + 'in' + PathDelim + Names[I]);
      D := TImgDocument.Create(R.Width, R.Height, clTransparentPx);
      Want := TRaster.Create(1, 1);
      Got := nil;
      try
        D[0].Raster.Assign(R);
        D.ResizeImage(Max(1, Round(R.Width * 50 / 100)), Max(1, Round(R.Height * 50 / 100)));
        ApplyFilter(FindFilter('Invert'), D[0].Raster, D.Mask, 0, 0, [], clBlackPx);
        D.RotateImage90CW;
        D.Composite(Want);
        Got := LoadRasterFromFile(Dir + 'out' + PathDelim + ChangeFileExt(Names[I], '.bmp'));
        Same := (Got.Width = Want.Width) and (Got.Height = Want.Height);
        if Same then
          for W := 0 to Want.Width * Want.Height - 1 do
            if PCardinal(@Got.Data[W])^ <> PCardinal(@Want.Data[W])^ then Same := False;
        Check(Same, 'macro pixels = direct ' + Names[I]);
      finally
        R.Free;
        D.Free;
        Want.Free;
        Got.Free;
      end;
    end;
    (* the macro's own export step ran for each file, {n} = file number *)
    Check(FileExists(Dir + 'extra' + PathDelim + 'm1_1.tga') and
      FileExists(Dir + 'extra' + PathDelim + 'm2_2.tga') and
      FileExists(Dir + 'extra' + PathDelim + 'm3_3.tga'), 'macro export step per file');
    (* a failing macro fails each file with the step in the message *)
    J[0].MacroFile := BadFN;
    J.OutputDir := Dir + 'out2';
    Run := TBatchRunner.Create(J);
    try
      Run.Run;
      Check((Run.FailCount = 3) and (Pos('Step 2', Run.Results[0].Message) > 0) and
        (Pos('unknown command', Run.Results[0].Message) > 0), 'bad macro: ' + Run.Results[0].Message);
      Check(not DirectoryExists(Dir + 'out2'), 'bad macro writes nothing');
    finally
      Run.Free;
    end;
    J[0].MacroFile := Dir + 'missing' + MacroFileExt;
    Run := TBatchRunner.Create(J);
    try
      Run.Run;
      Check((Run.FailCount = 3) and (Pos('not found', Run.Results[0].Message) > 0),
        'missing macro: ' + Run.Results[0].Message);
    finally
      Run.Free;
    end;
    (* ApplyBatchStep runs a macro step too *)
    R := Gradient(20, 10);
    try
      S := TBatchStep.Create(bsMacro);
      try
        S.MacroFile := MacroFN;
        ApplyBatchStep(S, R);
        Check((R.Width = 5) and (R.Height = 10), 'ApplyBatchStep macro');
      finally
        S.Free;
      end;
    finally
      R.Free;
    end;
  finally
    J.Free;
    J2.Free;
    L.Free;
  end;
end;

(* ---- hiperf: 16-bit sources stay at 16 bits ---- *)

function Grad16(W, H: Integer): TRaster16;
var
  X, Y: Integer;
begin
  Result := TRaster16.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result.Pixels[X, Y] := MakePixel16(X * 65535 div Max(1, W - 1), Y * 65535 div Max(1, H - 1),
        (X * 977 + Y * 131) and $FFFF, 65535);
end;

procedure Save16(R: TRaster16; const FN: string);
var
  D: TImgDocument;
begin
  D := HiNewDocument(R.Clone);
  try
    SaveImageFile(D, FN);
  finally
    D.Free;
  end;
end;

function Load16(const FN: string; out Is16: Boolean): TRaster16;
var
  D: TImgDocument;
begin
  D := LoadImageFile(FN);
  try
    Is16 := HiDocIs16(D);
    if Is16 then Result := HiFlattenDocument(D)
    else
    begin
      Result := TRaster16.Create(0, 0);
      RasterToRaster16(D[0].Raster, Result);
    end;
  finally
    D.Free;
  end;
end;

function Same16(A, B: TRaster16): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((A.Width * A.Height = 0) or CompareMem(@A.Data[0], @B.Data[0], A.Width * A.Height * SizeOf(TPixel16)));
end;

procedure TestHiBatch;
var
  Dir: string;
  Src, Want, Got: TRaster16;
  J: TBatchJob;
  S: TBatchStep;
  Run: TBatchRunner;
  Is16: Boolean;
  R8: TRaster;
  I, Bad: Integer;
  M: TMacro;
  St: TMacroStep;
  MacroFN: string;
  P: TPixel;
begin
  Dir := Root + 'hi' + PathDelim;
  ForceDirectories(Dir + 'in');
  Src := Grad16(70, 40);
  Want := nil;
  Got := nil;
  J := TBatchJob.Create;
  try
    Save16(Src, Dir + 'in' + PathDelim + 'a.tif');
    Save16(Src, Dir + 'in' + PathDelim + 'b.fxp');
    Got := Load16(Dir + 'in' + PathDelim + 'a.tif', Is16);
    Check(Is16 and Same16(Got, Src), 'a 16-bit TIFF source round trip');
    FreeAndNil(Got);
    (* rotate, canvas, invert, frame, to TIFF: every step at 16 bits *)
    J.UseFolder := True;
    J.Folder := Dir + 'in';
    J.OutputDir := Dir + 'out';
    S := J.AddStep(bsRotate);
    S.Angle := 90;
    S := J.AddStep(bsCanvas);
    S.Relative := True;
    S.Width := 10;
    S.Height := 6;
    S.Anchor := 4;
    S.Color := MakePixel(10, 20, 30, 255);
    S := J.AddStep(bsEffect);
    S.EffectName := 'Invert';
    S := J.AddStep(bsFrame);
    S.Size := 3;
    S.Color := MakePixel(200, 100, 50, 255);
    S := J.AddStep(bsConvert);
    S.Ext := '.tif';
    Run := TBatchRunner.Create(J);
    try
      Run.Run;
      Check(Run.OKCount = 2, Format('16-bit batch: %d ok, %d failed %s', [Run.OKCount, Run.FailCount,
        Run.Results[0].Message]));
      Check(Pos('16 bits', Run.Results[0].Message) > 0, '16-bit result message: ' + Run.Results[0].Message);
    finally
      Run.Free;
    end;
    (* the same steps on the 16-bit raster directly *)
    Want := Src.Clone;
    for I := 0 to J.StepCount - 1 do ApplyBatchStepHi(J[I], Want);
    Check((Want.Width = 40 + 10 + 6) and (Want.Height = 70 + 6 + 6), Format('16-bit steps size %d x %d',
      [Want.Width, Want.Height]));
    for I := 0 to 1 do
    begin
      if I = 0 then Got := Load16(Dir + 'out' + PathDelim + 'a.tif', Is16)
      else Got := Load16(Dir + 'out' + PathDelim + 'b.tif', Is16);
      Check(Is16, 'the output TIFF is 16-bit');
      Check(Same16(Got, Want), 'the output = the steps at 16 bits');
      Check(CountValues16(Got, 0) > 256, Format('the output keeps more than 256 levels (%d)', [CountValues16(Got, 0)]));
      FreeAndNil(Got);
    end;
    (* an 8-bit output format: rounded, and the message says so *)
    J[J.StepCount - 1].Ext := '.bmp';
    J.OutputDir := Dir + 'out8';
    Run := TBatchRunner.Create(J);
    try
      Run.Run;
      Check((Run.OKCount = 2) and (Pos('8 bits', Run.Results[0].Message) > 0),
        '16-bit source to BMP: ' + Run.Results[0].Message);
    finally
      Run.Free;
    end;
    R8 := LoadRasterFromFile(Dir + 'out8' + PathDelim + 'a.bmp');
    try
      Bad := 0;
      if (R8.Width <> Want.Width) or (R8.Height <> Want.Height) then Bad := 1
      else
        for I := 0 to R8.Width * R8.Height - 1 do
        begin
          P := Px16To8(Want.Data[I]);
          if (P.R <> R8.Data[I].R) or (P.G <> R8.Data[I].G) or (P.B <> R8.Data[I].B) then Inc(Bad);
        end;
      Check(Bad = 0, 'the BMP is the 16-bit result rounded');
    finally
      R8.Free;
    end;
    (* Keep16Bit off: the old 8-bit way *)
    J[J.StepCount - 1].Ext := '.tif';
    J.OutputDir := Dir + 'off';
    Run := TBatchRunner.Create(J);
    try
      Run.Keep16Bit := False;
      Run.Run;
      Check(Run.OKCount = 2, 'Keep16Bit off runs');
    finally
      Run.Free;
    end;
    Got := Load16(Dir + 'off' + PathDelim + 'a.tif', Is16);
    Check(not Is16, 'Keep16Bit off writes 8 bits');
    FreeAndNil(Got);
    (* resize and a macro (half size, invert, levels) at 16 bits *)
    M := TMacro.Create;
    try
      St := M.Add('image.size', nil);
      St.Params.SetInt('width', 50);
      St.Params.SetInt('height', 50);
      St.Params.SetStr('units', 'percent');
      M.Add('effect.invert', nil);
      MacroFN := Dir + 'half' + MacroFileExt;
      M.SaveToFile(MacroFN);
    finally
      M.Free;
    end;
    J.Clear;
    J.UseFolder := True;
    J.Folder := Dir + 'in';
    J.OutputDir := Dir + 'mac';
    S := J.AddStep(bsResize);
    S.ResizeMode := rmPercent;
    S.Percent := 150;
    S := J.AddStep(bsMacro);
    S.MacroFile := MacroFN;
    S := J.AddStep(bsConvert);
    S.Ext := '.fxp';
    Run := TBatchRunner.Create(J);
    try
      Run.Run;
      Check(Run.OKCount = 2, Format('16-bit macro batch: %d ok %s', [Run.OKCount, Run.Results[0].Message]));
    finally
      Run.Free;
    end;
    Got := Load16(Dir + 'mac' + PathDelim + 'a.fxp', Is16);
    Check(Is16 and ((Got.Width = 52) or (Got.Width = 53)) and (Got.Height = 30), Format('16-bit resize + macro: %d x %d, 16 bits %s',
      [Got.Width, Got.Height, BoolToStr(Is16, True)]));
    Check(CountValues16(Got, 0) > 256, Format('after resize + macro: more than 256 levels (%d)',
      [CountValues16(Got, 0)]));
    FreeAndNil(Got);
  finally
    J.Free;
    Src.Free;
    Want.Free;
    Got.Free;
  end;
end;

(* ---- end hiperf ---- *)

begin
  Passed := 0;
  Failed := 0;
  Randomize;
  Root := IncludeTrailingPathDelimiter(GetTempDir) + 'fxbatch_test_' + IntToStr(Random(1000000)) + PathDelim;
  ForceDirectories(Root);
  try
    TestResizeTargets;
    TestSteps;
    TestRename;
    TestJobFile;
    TestRun;
    TestMacroStep;
    TestHiBatch; (* hiperf *)
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  DeleteTree(Root);
  WriteLn(Format('TestBatch: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then
  begin
    WriteLn('FAIL');
    Halt(1);
  end;
  WriteLn('PASS');
end.
