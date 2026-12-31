program TestPsdFidelity;

(*
  FMXPaint - PSD fidelity against Photoshop itself.

  Every .psd / .psb file under a folder (argument 1, or FMX_PSD_CORPUS;
  e.g. the test files of the MIT-licensed psd-tools project, which were
  saved by Photoshop) is opened twice:
    - as editable objects: our compositor draws the layers, groups,
      masks, clipping, blend modes and adjustment layers;
    - with Photoshop's flattened preview (the merged image Photoshop
      stored in the file).
  Both are matted over white and compared. A file whose differences are
  explained by things editable objects do not show (the "reasons", e.g.
  layer effects) is listed as such; the others must match. Each file is
  also saved again and re-read: its objects must composite the same.

  Exit code 1 when an unexplained file differs or a file fails to load.
  Prints one line per file and a summary.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPsd, ImgPsdLayers, ImgLayers, ImgAdjust, ImgHiBit;

var
  Files: TStringList;
  NOk, NExplained, NBad, NFail, NSkip, NNoRef: Integer;
  Detail: Boolean;

procedure FindFiles(const Dir: string);
var
  SR: TSearchRec;
  Ext: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, SR) = 0 then
  begin
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) <> 0 then
        FindFiles(IncludeTrailingPathDelimiter(Dir) + SR.Name)
      else
      begin
        Ext := LowerCase(ExtractFileExt(SR.Name));
        if (Ext = '.psd') or (Ext = '.psb') then
          Files.Add(IncludeTrailingPathDelimiter(Dir) + SR.Name);
      end;
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
end;

function OverWhite(D: TImgDocument): TRaster;
var
  I: Integer;
  P, W: TPixel;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    P := Result.Data[I];
    (* ---- comp15 ---- the white matte Photoshop stores: the premultiplied
       8-bit colour round(C * A / 255) plus 255 - A (exact for the values
       the reader recovers with Unmatte and the compositor writes); prec14
       measured with a truncating BlendPixelTrunc matte *)
    W.R := (P.R * P.A + 127) div 255 + 255 - P.A;
    W.G := (P.G * P.A + 127) div 255 + 255 - P.A;
    W.B := (P.B * P.A + 127) div 255 + 255 - P.A;
    W.A := 255;
    (* ---- end comp15 ---- *)
    Result.Data[I] := W;
  end;
end;

procedure Compare(A, B: TRaster; out MaxD: Integer; out Pct: Double; out MeanD: Double);
var
  I, D, N, Big: Integer;
  P, Q: TPixel;
  Sum: Double;
begin
  MaxD := 0;
  Big := 0;
  Sum := 0;
  N := Min(A.Width * A.Height, B.Width * B.Height);
  for I := 0 to N - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    D := Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Abs(P.B - Q.B)));
    Sum := Sum + D;
    if D > MaxD then MaxD := D;
    if D > 8 then Inc(Big);
  end;
  if N > 0 then
  begin
    Pct := Big * 100.0 / N;
    MeanD := Sum / N;
  end
  else
  begin
    Pct := 0;
    MeanD := 0;
  end;
end;

function LoadWith(const FileName: string; Preview: Boolean): TImgDocument;
begin
  PsdForcePreview := Preview;
  try
    Result := LoadImageFile(FileName);
  finally
    PsdForcePreview := False;
  end;
end;

function Short(const S, Root: string): string;
begin
  Result := S;
  if Copy(S, 1, Length(Root)) = Root then Result := Copy(S, Length(Root) + 2, MaxInt);
end;

function OneLine(const S: string): string;
begin
  Result := StringReplace(S, #10, '; ', [rfReplaceAll]);
end;

procedure DumpDetail(Ed, Pv: TImgDocument; A, B: TRaster);
var
  I, X, Y: Integer;
  O: TImgObject;
begin
  for I := 0 to Ed.Count - 1 do
  begin
    O := Ed[I];
    Write(Format('  [%d] %-20s d%d %s op %d vis %d mode %s clip %d at %d,%d %dx%d kind %d',
      [I, O.Name, O.Depth, O.ClassName, O.Opacity, Ord(O.Visible), BlendModeName(O.BlendMode), Ord(O.Clipped),
       O.Left, O.Top, O.Raster.Width, O.Raster.Height, O.PsdKind]));
    if O.LayerMask <> nil then
      Write(Format(' mask %d,%d %dx%d def %d en %d', [O.LayerMask.Left, O.LayerMask.Top,
        O.LayerMask.Raster.Width, O.LayerMask.Raster.Height, O.LayerMask.DefaultColor, Ord(O.LayerMask.Enabled)]));
    if O.Raster.Width * O.Raster.Height > 0 then
      Write(Format(' px0 %d,%d,%d,%d', [O.Raster.Data[0].R, O.Raster.Data[0].G, O.Raster.Data[0].B, O.Raster.Data[0].A]));
    WriteLn;
  end;
  for Y := 0 to Min(A.Height, 4) - 1 do
  begin
    for X := 0 to Min(A.Width, 6) - 1 do
      Write(Format('%3d,%3d,%3d/%3d,%3d,%3d  ', [A[X, Y].R, A[X, Y].G, A[X, Y].B, B[X, Y].R, B[X, Y].G, B[X, Y].B]));
    WriteLn;
  end;
end;

function IsFlat(R: TRaster): Boolean;
var
  I: Integer;
begin
  Result := True;
  for I := 1 to R.Width * R.Height - 1 do
    if (R.Data[I].R <> R.Data[0].R) or (R.Data[I].G <> R.Data[0].G) or (R.Data[I].B <> R.Data[0].B) then
      Exit(False);
end;

procedure TestFile(const FileName, Root: string);
var
  Ed, Pv, Back: TImgDocument;
  A, B, C: TRaster;
  MaxD, MaxR: Integer;
  Pct, PctR, MeanD, MeanR: Double;
  Reasons, Verdict, Writer: string;
  S: TMemoryStream;
  HasLayers: Boolean;
begin
  Ed := nil;
  Pv := nil;
  A := nil;
  B := nil;
  try
    try
      Ed := LoadWith(FileName, False);
      Reasons := PsdLastReasons;
      Pv := LoadWith(FileName, True);
      HasLayers := PsdLastUsedPreview;
      A := OverWhite(Ed);
      if not PsdLastMergedValid then
      begin
        Inc(NSkip);
        WriteLn(Format('%-46s  no merged image stored (maximize compatibility off)', [Short(FileName, Root)]));
        Exit;
      end;
      if not HasLayers then
      begin
        Inc(NSkip);
        WriteLn(Format('%-46s  no layers (merged image only)', [Short(FileName, Root)]));
        Exit;
      end;
      B := OverWhite(Pv);
      Compare(A, B, MaxD, Pct, MeanD);
      Writer := PsdLastWriter;
      (* round trip of the editable objects *)
      S := TMemoryStream.Create;
      try
        if LowerCase(ExtractFileExt(FileName)) = '.psb' then SavePsbToStream(Ed, S)
        else SavePsdToStream(Ed, S);
        S.Position := 0;
        Back := LoadPsdFromStream(S);
        try
          C := OverWhite(Back);
          Compare(A, C, MaxR, PctR, MeanR);
          C.Free;
        finally
          Back.Free;
        end;
      finally
        S.Free;
      end;
      if (Pct < 0.5) and (MeanD < 1.5) then
      begin
        Verdict := 'MATCH';
        Inc(NOk);
      end
      (* a merged image that is one flat colour, written by a program other
         than Photoshop, is a placeholder, not a rendering *)
      else if (Pos('Photoshop', Writer) = 0) and IsFlat(B) then
      begin
        Verdict := 'no-ref';
        Inc(NNoRef);
        Reasons := Format('no usable reference: the merged image is one flat colour (%d,%d,%d) written by "%s"',
          [B[0, 0].R, B[0, 0].G, B[0, 0].B, Writer]);
      end
      else if Reasons <> '' then
      begin
        Verdict := 'explained';
        Inc(NExplained);
      end
      else
      begin
        Verdict := 'DIFFERS';
        Inc(NBad);
      end;
      if (MaxR > 2) then
      begin
        Verdict := Verdict + ' ROUNDTRIP-DIFF';
        if Pos('DIFFERS', Verdict) = 0 then Inc(NBad);
      end;
      if Detail then DumpDetail(Ed, Pv, A, B);
      WriteLn(Format('%-46s  %-9s max %3d  mean %5.2f  >8: %5.2f%%  trip %d  %s',
        [Short(FileName, Root), Verdict, MaxD, MeanD, Pct, MaxR, OneLine(Reasons)]));
    except
      on E: Exception do
      begin
        Inc(NFail);
        WriteLn(Format('%-46s  LOAD-FAIL %s: %s', [Short(FileName, Root), E.ClassName, E.Message]));
      end;
    end;
  finally
    A.Free;
    B.Free;
    Ed.Free;
    Pv.Free;
  end;
end;

var
  Root: string;
  I: Integer;
begin
  Root := '';
  if ParamCount >= 1 then Root := ParamStr(1)
  else Root := GetEnvironmentVariable('FMX_PSD_CORPUS');
  Detail := ParamCount >= 2;
  if (Root = '') or not DirectoryExists(Root) then
  begin
    WriteLn('SKIP: no PSD corpus (pass a folder or set FMX_PSD_CORPUS)');
    Exit;
  end;
  Root := ExcludeTrailingPathDelimiter(Root);
  Files := TStringList.Create;
  try
    FindFiles(Root);
    Files.Sort;
    for I := 0 to Files.Count - 1 do TestFile(Files[I], Root);
  finally
    Files.Free;
  end;
  WriteLn(Format('TestPsdFidelity: %d match, %d explained by reasons, %d differ, %d failed to load, ' +
    '%d without layers or merged image, %d without a usable reference',
    [NOk, NExplained, NBad, NFail, NSkip, NNoRef]));
  if (NBad > 0) or (NFail > 0) then Halt(1);
end.
