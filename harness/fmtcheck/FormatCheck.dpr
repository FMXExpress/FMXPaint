program FormatCheck;

(* Delphi build + runtime check of the registered engine formats:
   saves a 2-object test document in every registered format and reloads it. *)

{$APPTYPE CONSOLE}
{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

uses
  System.SysUtils,
  System.Classes,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgFile in '..\..\src\ImgFile.pas',
  ImgZlib in '..\..\src\ImgZlib.pas',
  ImgPng in '..\..\src\ImgPng.pas',
  ImgPsd in '..\..\src\ImgPsd.pas',
  ImgIco in '..\..\src\ImgIco.pas',
  ImgTiff in '..\..\src\ImgTiff.pas',
  ImgFormatsExtra in '..\..\src\ImgFormatsExtra.pas';

const
  Exts: array[0..13] of string = ('.png', '.psd', '.ico', '.cur', '.tif', '.qoi', '.dds',
    '.xpm', '.xbm', '.sgi', '.ras', '.wbmp', '.ff', '.fxp');

var
  Doc, Back: TImgDocument;
  Obj: TImgObject;
  X, Y, I, Fails: Integer;
  M: TMemoryStream;
  Flat1, Flat2: TRaster;
  Diff: Integer;
begin
  Fails := 0;
  Doc := TImgDocument.Create(64, 48, clWhitePx);
  for Y := 0 to 47 do
    for X := 0 to 63 do
      Doc[0].Raster[X, Y] := MakePixel(X * 4, Y * 5, 128);
  Obj := TImgObject.Create('Square', 20, 20);
  Obj.Raster.Clear(MakePixel(200, 30, 30));
  Obj.Left := 10;
  Obj.Top := 8;
  Doc.AddObject(Obj);
  Flat1 := TRaster.Create(0, 0);
  Flat2 := TRaster.Create(0, 0);
  Doc.Composite(Flat1, False);
  Writeln('registered formats: ', RegisteredFormatCount);
  for I := 0 to High(Exts) do
  begin
    M := TMemoryStream.Create;
    try
      try
        SaveImageToStream(Doc, M, Exts[I]);
        M.Position := 0;
        Back := LoadImageFromStream(M, Exts[I]);
        try
          Back.Composite(Flat2, False);
          Diff := 0;
          if (Flat2.Width = Flat1.Width) and (Flat2.Height = Flat1.Height) then
          begin
            for Y := 0 to Flat1.Height - 1 do
              for X := 0 to Flat1.Width - 1 do
                if Abs(Flat1[X, Y].R - Flat2[X, Y].R) > 8 then Inc(Diff);
          end
          else
            Diff := -1;
          Writeln(Format('%-6s %7d bytes  %dx%d  objects=%d  diffpx=%d', [Exts[I], M.Size,
            Back.Width, Back.Height, Back.Count, Diff]));
        finally
          Back.Free;
        end;
      except
        on E: Exception do
        begin
          Writeln(Exts[I], ' FAILED: ', E.ClassName, ': ', E.Message);
          Inc(Fails);
        end;
      end;
    finally
      M.Free;
    end;
  end;
  Writeln('failures: ', Fails);
  Flat1.Free;
  Flat2.Free;
  Doc.Free;
  if Fails > 0 then ExitCode := 1;
end.
