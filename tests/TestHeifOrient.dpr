program TestHeifOrient;

(* Tests ImgHeifOrient: transforms read from HEIC files with injected irot/imir
   must give exactly the pixels libheif (pillow-heif) produces.
   Fixtures: HEIF_FIXTURES=<dir> with raw.png, t_<ops>.heic and t_<ops>.png
   (made by inject.py); without it only the synthetic tests run. *)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgFile, ImgZlib, ImgPng, ImgHeifOrient;

var
  Passed, FailedN: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(FailedN);
    Writeln('FAIL: ', Msg);
  end;
end;

function LoadBytes(const FN: string): TBytes;
var
  FS: TFileStream;
begin
  Result := nil;
  FS := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, FS.Size);
    if FS.Size > 0 then FS.ReadBuffer(Result[0], FS.Size);
  finally
    FS.Free;
  end;
end;

function SameRaster(A, B: TRaster): Boolean;
var
  X, Y: Integer;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height);
  if not Result then Exit;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
      if (A[X, Y].R <> B[X, Y].R) or (A[X, Y].G <> B[X, Y].G) or (A[X, Y].B <> B[X, Y].B) then
        Exit(False);
end;

function OpsText(const T: THeifTransform): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(T.Ops) do
  begin
    if Result <> '' then Result := Result + '_';
    if T.Ops[I].Kind = hoRotateCCW then Result := Result + 'rot' + IntToStr(T.Ops[I].Value)
    else Result := Result + 'mir' + IntToStr(T.Ops[I].Value);
  end;
end;

procedure FixtureTests(const Dir: string);
var
  SR: TSearchRec;
  Raw, Want: TImgDocument;
  R: TRaster;
  T: THeifTransform;
  Name, Expect: string;
  D: TBytes;
  I, K: Integer;
begin
  Raw := LoadImageFile(IncludeTrailingPathDelimiter(Dir) + 'raw.png');
  try
    if FindFirst(IncludeTrailingPathDelimiter(Dir) + 't_*.heic', faAnyFile, SR) = 0 then
    try
      repeat
        Name := SR.Name;
        Expect := Copy(Name, 3, Length(Name) - 7);
        D := LoadBytes(IncludeTrailingPathDelimiter(Dir) + Name);
        Check(ReadHeifTransform(D, T), Name + ': parse');
        Check(OpsText(T) = Expect, Name + ': ops ' + OpsText(T) + ' <> ' + Expect);
        Check((T.IspeW = 900) and (T.IspeH = 620), Name + ': ispe');
        R := Raw[0].Raster.Clone;
        Want := LoadImageFile(IncludeTrailingPathDelimiter(Dir) + ChangeFileExt(Name, '.png'));
        try
          ApplyHeifTransform(R, T);
          Check(SameRaster(R, Want[0].Raster), Name + ': pixels match libheif');
          (* a decoder that returned the raw coded picture *)
          if (HeifQuarterTurns(T) and 1) = 1 then
          begin
            Check(HeifTransformApplied(T, 900, 620) = haNotApplied, Name + ': raw size -> not applied');
            Check(HeifTransformApplied(T, 620, 900) = haApplied, Name + ': swapped size -> applied');
          end
          else
            Check(HeifTransformApplied(T, 900, 620) = haUnknown, Name + ': even turns undecidable');
        finally
          Want.Free;
          R.Free;
        end;
        (* corrupt copies must never raise *)
        for I := 1 to 300 do
        begin
          D := LoadBytes(IncludeTrailingPathDelimiter(Dir) + Name);
          if I mod 3 = 0 then SetLength(D, Random(Length(D)))
          else
            for K := 1 to 1 + Random(8) do
              if Length(D) > 0 then D[Random(Min(Length(D), 2000))] := Random(256);
          try
            ReadHeifTransform(D, T);
            Inc(Passed);
          except
            on E: Exception do Check(False, Name + ': raised ' + E.ClassName + ' on corrupt input');
          end;
        end;
      until FindNext(SR) <> 0;
    finally
      FindClose(SR);
    end;
  finally
    Raw.Free;
  end;
end;

var
  T: THeifTransform;
  D: TBytes;
  Dir: string;
begin
  Randomize;
  Passed := 0;
  FailedN := 0;
  SetLength(D, 0);
  Check(not ReadHeifTransform(D, T), 'empty input');
  SetLength(D, 3);
  Check(not ReadHeifTransform(D, T), 'tiny input');
  SetLength(T.Ops, 0);
  Check(HeifTransformApplied(T, 10, 20) = haApplied, 'no ops: nothing to apply');
  Dir := GetEnvironmentVariable('HEIF_FIXTURES');
  if (Dir <> '') and DirectoryExists(Dir) then FixtureTests(Dir)
  else Writeln('HEIF_FIXTURES not set: fixture tests skipped');
  Writeln(Passed, ' passed, ', FailedN, ' failed');
  if FailedN > 0 then Halt(1);
end.
