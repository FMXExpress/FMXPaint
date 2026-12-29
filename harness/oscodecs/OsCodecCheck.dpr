program OsCodecCheck;

(* Console check of FPOsCodecs: decodes each file given on the command line
   through the normal registry path and directly through WIC, and prints the
   size and a few pixels (so orientation handling can be verified). *)

{$APPTYPE CONSOLE}

uses
  System.SysUtils,
  System.Classes,
  ImgCore in '..\..\src\ImgCore.pas',
  ImgGif in '..\..\src\ImgGif.pas',
  ImgFile in '..\..\src\ImgFile.pas',
  ImgHeifOrient in '..\..\src\ImgHeifOrient.pas',
  FPOsCodecs in '..\..\app\FPOsCodecs.pas';

var
  I: Integer;
  FS: TFileStream;
  D: TImgDocument;
  R: TRaster;
  P: TPixel;

procedure ShowPx(R: TRaster; X, Y: Integer);
begin
  P := R[X, Y];
  Write(Format(' (%d,%d)=%d,%d,%d', [X, Y, P.R, P.G, P.B]));
end;

begin
  for I := 1 to ParamCount do
  begin
    Write(ExtractFileName(ParamStr(I)), ': ');
    try
      D := LoadImageFile(ParamStr(I));
      try
        Write(Format('registry %dx%d', [D.Width, D.Height]));
        ShowPx(D[0].Raster, 5, 5);
        ShowPx(D[0].Raster, D.Width - 5, D.Height - 5);
      finally
        D.Free;
      end;
    except
      on E: Exception do Write('registry FAILED ', E.ClassName, ': ', E.Message);
    end;
    Writeln;
    {$IFDEF MSWINDOWS}
    Write('   direct WIC: ');
    try
      FS := TFileStream.Create(ParamStr(I), fmOpenRead or fmShareDenyNone);
      try
        R := WicDecodeRaster(FS, 'test');
        try
          Write(Format('%dx%d', [R.Width, R.Height]));
          ShowPx(R, 5, 5);
          ShowPx(R, R.Width - 5, R.Height - 5);
        finally
          R.Free;
        end;
      finally
        FS.Free;
      end;
    except
      on E: Exception do Write('FAILED ', E.ClassName, ': ', E.Message);
    end;
    Writeln;
    {$ENDIF}
  end;
end.
