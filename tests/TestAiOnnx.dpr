program TestAiOnnx;

(*
  FMXPaint - local ONNX Runtime provider tests (Free Pascal, needs the
  runtime library and the models; nothing here is committed).
  - Pillow-exact Lanczos resize against Pillow's own output
  - U2-Net / IS-Net / BiRefNet-lite mattes against rembg (max / mean diff)
  - ai.run with a local model, and graceful failure without the library
  Reference data: tests/TestAiOnnx_ref.py <photo> <models> <refdir>
  Build:
    fpc -Mdelphi -O2 -Fusrc -Fisrc tests/TestAiOnnx.dpr
  Run:
    TestAiOnnx <refdir> <models dir> <libonnxruntime.so | onnxruntime.dll>
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF} dynlibs,{$ELSE} Winapi.Windows,{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPng, ImgMacro, ImgAi, ImgOnnx;

var
  Passed, Failed: Integer;
  RefDir, ModelsDir, LibFile: string;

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

function Loader(const LibPath: string; out Err: string): Pointer;
var
{$IFDEF FPC}
  H: TLibHandle;
{$ELSE}
  H: HMODULE;
{$ENDIF}
  P: string;
begin
  Result := nil;
  Err := '';
  P := LibPath;
  if P = '' then P := LibFile;
{$IFDEF FPC}
  H := LoadLibrary(P);
  if H = NilHandle then
{$ELSE}
  H := LoadLibrary(PChar(P));
  if H = 0 then
{$ENDIF}
  begin
    Err := 'Cannot load ' + P;
    Exit;
  end;
{$IFDEF FPC}
  Result := GetProcedureAddress(H, 'OrtGetApiBase');
{$ELSE}
  Result := GetProcAddress(H, 'OrtGetApiBase');
{$ENDIF}
  if Result = nil then Err := 'OrtGetApiBase not found in ' + P;
end;

procedure ExecuteMacroCommandSimple(Doc: TImgDocument; const Id: string);
var
  P: TMacroParams;
begin
  P := TMacroParams.Create;
  try
    P.SetStr('model', Id);
    ExecuteMacroCommand(Doc, AiRunCommandId, P);
  finally
    P.Free;
  end;
end;

function LoadPng(const FN: string): TRaster;
begin
  Result := LoadRasterFromFile(FN);
end;

procedure TestLanczos;
const
  Sizes: array[0..4, 0..1] of Integer = ((64, 50), (13, 9), (37, 61), (100, 23), (30, 7));
var
  Src, Ref: TRaster;
  SrcB, Dst, SrcL: TOnnxBytes;
  I, X, Y, C, W, H, D, MaxD, Bad: Integer;
begin
  Src := LoadPng(RefDir + 'lz_src.png');
  try
    SetLength(SrcB, Src.Width * Src.Height * 3);
    SetLength(SrcL, Src.Width * Src.Height);
    for Y := 0 to Src.Height - 1 do
      for X := 0 to Src.Width - 1 do
      begin
        SrcB[(Y * Src.Width + X) * 3] := Src[X, Y].R;
        SrcB[(Y * Src.Width + X) * 3 + 1] := Src[X, Y].G;
        SrcB[(Y * Src.Width + X) * 3 + 2] := Src[X, Y].B;
        SrcL[Y * Src.Width + X] := Src[X, Y].R;
      end;
    for I := 0 to 4 do
    begin
      W := Sizes[I, 0];
      H := Sizes[I, 1];
      PilResizeLanczos(SrcB, Src.Width, Src.Height, 3, Dst, W, H);
      Ref := LoadPng(RefDir + Format('lz_%dx%d.png', [W, H]));
      try
        MaxD := 0;
        Bad := 0;
        for Y := 0 to H - 1 do
          for X := 0 to W - 1 do
            for C := 0 to 2 do
            begin
              case C of
                0: D := Abs(Dst[(Y * W + X) * 3] - Ref[X, Y].R);
                1: D := Abs(Dst[(Y * W + X) * 3 + 1] - Ref[X, Y].G);
              else
                D := Abs(Dst[(Y * W + X) * 3 + 2] - Ref[X, Y].B);
              end;
              if D > 0 then Inc(Bad);
              MaxD := Max(MaxD, D);
            end;
        WriteLn(Format('  lanczos RGB %dx%d: %d of %d samples differ, max %d', [W, H, Bad, W * H * 3, MaxD]));
        Check(Bad = 0, Format('lanczos RGB %dx%d identical to Pillow', [W, H]));
      finally
        Ref.Free;
      end;
      PilResizeLanczos(SrcL, Src.Width, Src.Height, 1, Dst, W, H);
      Ref := LoadPng(RefDir + Format('lzL_%dx%d.png', [W, H]));
      try
        Bad := 0;
        for Y := 0 to H - 1 do
          for X := 0 to W - 1 do
            if Dst[Y * W + X] <> Ref[X, Y].R then Inc(Bad);
        Check(Bad = 0, Format('lanczos L %dx%d identical to Pillow (%d differ)', [W, H, Bad]));
      finally
        Ref.Free;
      end;
    end;
  finally
    Src.Free;
  end;
end;

procedure TestMattes;
const
  Ids: array[0..2] of string = ('local-remove-bg', 'local-remove-bg-isnet', 'local-remove-bg-birefnet');
  Refs: array[0..2] of string = ('u2net', 'isnet-general-use', 'birefnet-general-lite');
var
  Doc: TImgDocument;
  Photo, Ref: TRaster;
  Req: TAiRequest;
  Res: TAiResult;
  Job: TAiJob;
  V: TStringList;
  I, X, Y, D, MaxD, Over2: Integer;
  Sum: Double;
  T0: TDateTime;
begin
  Photo := LoadPng(RefDir + 'photo.png');
  Doc := TImgDocument.Create(Photo.Width, Photo.Height, clWhitePx);
  V := TStringList.Create;
  Job := TAiJob.Create;
  try
    Doc[0].Raster.Assign(Photo);
    for I := 0 to 2 do
    begin
      Req := AiBuildRequest(Doc, AiModels.Find(Ids[I]), V);
      Res := nil;
      Ref := LoadPng(RefDir + 'matte_' + Refs[I] + '.png');
      try
        T0 := Now;
        Res := AiRun(Req, Job);
        Check((Res.Matte <> nil) and (Res.Matte.Width = Photo.Width) and (Res.Matte.Height = Photo.Height),
          Ids[I] + ': matte of the image size');
        MaxD := 0;
        Sum := 0;
        Over2 := 0;
        for Y := 0 to Photo.Height - 1 do
          for X := 0 to Photo.Width - 1 do
          begin
            D := Abs(Res.Matte[X, Y] - Ref[X, Y].R);
            MaxD := Max(MaxD, D);
            Sum := Sum + D;
            if D > 2 then Inc(Over2);
          end;
        WriteLn(Format('  %s vs rembg %s: max diff %d, mean diff %.4f, %d px > 2 (%.1f s)',
          [Ids[I], Refs[I], MaxD, Sum / (Photo.Width * Photo.Height), Over2, (Now - T0) * 86400]));
        Check(Sum / (Photo.Width * Photo.Height) < 0.05, Ids[I] + ': mean diff vs rembg < 0.05');
        Check(MaxD <= 8, Ids[I] + ': max diff vs rembg <= 8');
      finally
        Ref.Free;
        Res.Free;
        Req.Free;
      end;
    end;
    (* through the macro command: the matte becomes the object's layer mask
       (AiApplyMatte); the object and its pixels stay as they were *)
    ExecuteMacroCommandSimple(Doc, 'local-remove-bg');
    Check((Doc.Count = 1) and Doc[0].Visible and (Doc[0].LayerMask <> nil),
      'ai.run local: matte added as a layer mask');
  finally
    Job.Free;
    V.Free;
    Doc.Free;
    Photo.Free;
  end;
end;

procedure TestMissingLibrary;
var
  Why: string;
  Pr: TOnnxProvider;
begin
  Pr := TOnnxProvider.Create;
  try
    Pr.LibPath := ModelsDir + 'no-such-onnxruntime.so';
    Check(not Pr.Available(Why) and (Pos('Cannot load', Why) > 0), 'missing library: reported (' + Why + ')');
  finally
    Pr.Free;
  end;
end;

var
  Pr: TOnnxProvider;
  Why: string;
begin
  Passed := 0;
  Failed := 0;
  if ParamCount < 3 then
  begin
    WriteLn('usage: TestAiOnnx <refdir> <models dir> <onnxruntime library>');
    Halt(2);
  end;
  RefDir := IncludeTrailingPathDelimiter(ParamStr(1));
  ModelsDir := IncludeTrailingPathDelimiter(ParamStr(2));
  LibFile := ParamStr(3);
  OnnxLibLoader := Loader;
  try
    TestLanczos;
    TestMissingLibrary;
    Pr := TOnnxProvider.Create;
    Pr.ModelsDir := ModelsDir;
    AiRegisterProvider(Pr);
    Check(Pr.Available(Why), 'runtime loads: ' + Why);
    WriteLn('  ONNX Runtime ', OnnxVersion);
    if Pr.Available(Why) then TestMattes;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestAiOnnx: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
