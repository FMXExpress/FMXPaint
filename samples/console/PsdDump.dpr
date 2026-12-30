program PsdDump;

(*
  PsdDump - lists the layers of a Photoshop file (or any layered file
  FxCodecs reads) and optionally exports them.

    PsdDump file.psd                 the layer tree, top layer first
    PsdDump file.psd outdir          also writes every layer, every mask
                                     and the composite as PNG files

  Builds with Delphi (console) and Free Pascal:
    fpc -Mdelphi -Fu../../src -Fi../../src -Fu../../lib PsdDump.dpr
  Licence: MIT.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, FxCodecs, FxPsd;

const
  KindNames: array[TFxLayerKind] of string = ('pixels', 'text', 'smart object', 'fill',
    'adjustment', 'group', 'other');

function SafeName(const S: string): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if not CharInSet(Result[I], ['A'..'Z', 'a'..'z', '0'..'9', '-', '_']) then Result[I] := '_';
  if Result = '' then Result := 'layer';
end;

procedure Dump(const FileName, OutDir: string);
var
  Doc: TFxPsdDocument;
  I: Integer;
  L: TFxLayerInfo;
  Line, Base: string;
  Img: TFxImage;
begin
  Doc := TFxPsdDocument.Create(nil);
  try
    Doc.LoadFromFile(FileName);
    WriteLn(Format('%s: %d x %d, %d bits per channel, %d layers, format %s',
      [ExtractFileName(FileName), Doc.Width, Doc.Height, Doc.BitsPerChannel, Doc.LayerCount,
       Doc.SourceFormat]));
    if Length(Doc.IccProfile) > 0 then WriteLn(Format('  ICC profile: %d bytes', [Length(Doc.IccProfile)]));
    if Doc.HasStoredComposite then WriteLn('  stored composite: yes');
    for I := Doc.LayerCount - 1 downto 0 do
    begin
      L := Doc.Layers[I];
      Line := StringOfChar(' ', 2 + 2 * L.Depth) + Format('[%d] "%s" %s', [I, L.Name, KindNames[L.Kind]]);
      if L.Kind <> lkGroup then
        Line := Line + Format(' at %d,%d size %dx%d', [L.Left, L.Top, L.Width, L.Height]);
      Line := Line + Format(', %s, opacity %d', [L.BlendMode, L.Opacity]);
      if L.FillOpacity < 255 then Line := Line + Format(', fill %d', [L.FillOpacity]);
      if not L.Visible then Line := Line + ', hidden';
      if L.Clipped then Line := Line + ', clipped';
      if L.HasMask then
        Line := Line + Format(', mask %dx%d', [L.MaskWidth, L.MaskHeight]);
      if L.HasVectorMask then Line := Line + ', vector';
      if L.Effects <> '' then Line := Line + ', effects: ' + L.Effects;
      if L.AdjustmentKind <> '' then Line := Line + ', ' + L.AdjustmentKind;
      if L.SmartFileType <> '' then Line := Line + ', embedded ' + Trim(L.SmartFileType);
      if L.SmartFilters <> '' then Line := Line + ', filters: ' + L.SmartFilters;
      if L.Text <> '' then
        Line := Line + ', text "' + StringReplace(L.Text, #13, '\n', [rfReplaceAll]) + '"';
      WriteLn(Line);
    end;
    if Doc.RenderNotes <> '' then
      WriteLn('  not drawn by FMXPaint: ' + StringReplace(Doc.RenderNotes, #10, '; ', [rfReplaceAll]));
    if OutDir <> '' then
    begin
      ForceDirectories(OutDir);
      Base := IncludeTrailingPathDelimiter(OutDir);
      Img := Doc.GetComposite(pcRendered);
      try
        FxSaveImage(Img, Base + 'composite.png');
      finally
        Img.Free;
      end;
      for I := 0 to Doc.LayerCount - 1 do
      begin
        Img := Doc.GetLayerImage(I);
        if Img <> nil then
        try
          FxSaveImage(Img, Base + Format('%.3d_%s.png', [I, SafeName(Doc.Layers[I].Name)]));
        finally
          Img.Free;
        end;
        Img := Doc.GetLayerMask(I);
        if Img <> nil then
        try
          FxSaveImage(Img, Base + Format('%.3d_%s_mask.png', [I, SafeName(Doc.Layers[I].Name)]));
        finally
          Img.Free;
        end;
      end;
      WriteLn('  written to ' + OutDir);
    end;
  finally
    Doc.Free;
  end;
end;

begin
  if ParamCount < 1 then
  begin
    WriteLn('usage: PsdDump file.psd [outdir]');
    Halt(2);
  end;
  try
    Dump(ParamStr(1), ParamStr(2));
  except
    on E: Exception do
    begin
      WriteLn('error: ', E.Message);
      Halt(1);
    end;
  end;
end.
