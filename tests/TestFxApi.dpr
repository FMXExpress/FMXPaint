program TestFxApi;

(*
  FMXPaint - tests for the public codec API (lib/FxCodecs, lib/FxPsd and,
  with FPC, lib/FxCodecs.FPImage).

  Build:
    fpc -Mdelphi -O2 -Fu../src -Fi../src -Fu../lib TestFxApi.dpr
  Corpora (optional, skipped when missing):
    FMX_PSD_CORPUS  folder of .psd / .psb files (psd-tools' tests/psd_files)
    AVIF_CORPUS     folder of .avif files
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, FxCodecs, FxPsd,
  {$IFDEF FPC}FPImage, FxCodecs.FPImage,{$ENDIF}
  ImgIcc;

var
  Passed, Failed: Integer;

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

function Px(R, G, B, A: Byte): TFxPixel8;
begin
  Result.R := R; Result.G := G; Result.B := B; Result.A := A;
end;

(* a smooth picture (lossy codecs do well on it); Alpha: a ramp of alpha *)
function MakeImage(W, H: Integer; Alpha: Boolean): TFxImage;
var
  X, Y: Integer;
  A: Byte;
begin
  Result := TFxImage.Create(W, H, 8);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      if Alpha then A := 55 + (X * 200) div Max(1, W - 1) else A := 255;
      Result.SetPixel8(X, Y, Px((X * 255) div Max(1, W - 1), (Y * 255) div Max(1, H - 1),
        128 + Round(100 * Sin((X + Y) / 9)), A));
    end;
end;

(* black and white (1-bit formats) *)
function MakeBW(W, H: Integer): TFxImage;
var
  X, Y: Integer;
begin
  Result := TFxImage.Create(W, H, 8);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if ((X div 4) + (Y div 3)) mod 2 = 0 then Result.SetPixel8(X, Y, Px(0, 0, 0, 255))
      else Result.SetPixel8(X, Y, Px(255, 255, 255, 255));
end;

(* few colours (palette formats) *)
function MakePalette(W, H: Integer): TFxImage;
var
  X, Y: Integer;
begin
  Result := TFxImage.Create(W, H, 8);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      case ((X div 5) + (Y div 4)) mod 4 of
        0: Result.SetPixel8(X, Y, Px(200, 30, 40, 255));
        1: Result.SetPixel8(X, Y, Px(20, 180, 60, 255));
        2: Result.SetPixel8(X, Y, Px(10, 20, 220, 255));
      else
        Result.SetPixel8(X, Y, Px(250, 240, 10, 255));
      end;
end;

function Make16(W, H: Integer): TFxImage;
var
  X, Y: Integer;
  P: TFxPixel16;
begin
  Result := TFxImage.Create(W, H, 16);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      P.R := (X * 65535) div Max(1, W - 1);
      P.G := (Y * 65535) div Max(1, H - 1);
      P.B := 1000 + X * 37 + Y * 11;      (* values 8 bits cannot hold *)
      P.A := 65535;
      Result.SetPixel16(X, Y, P);
    end;
end;

(* the largest channel difference, alpha included; colours where both
   alphas are 0 do not count *)
function MaxDiff(A, B: TFxImage; WithAlpha: Boolean): Integer;
var
  X, Y: Integer;
  P, Q: TFxPixel8;
begin
  Result := 9999;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit;
  Result := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A.GetPixel8(X, Y);
      Q := B.GetPixel8(X, Y);
      if WithAlpha then
      begin
        Result := Max(Result, Abs(P.A - Q.A));
        if (P.A = 0) and (Q.A = 0) then Continue;
      end;
      Result := Max(Result, Abs(P.R - Q.R));
      Result := Max(Result, Abs(P.G - Q.G));
      Result := Max(Result, Abs(P.B - Q.B));
    end;
end;

function MeanDiff(A, B: TFxImage): Double;
var
  X, Y: Integer;
  P, Q: TFxPixel8;
  S: Double;
begin
  Result := 999;
  if (A.Width <> B.Width) or (A.Height <> B.Height) or A.Empty then Exit;
  S := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A.GetPixel8(X, Y);
      Q := B.GetPixel8(X, Y);
      S := S + Abs(P.R - Q.R) + Abs(P.G - Q.G) + Abs(P.B - Q.B);
    end;
  Result := S / (3.0 * A.Width * A.Height);
end;

function MaxDiff16(A, B: TFxImage): Integer;
var
  X, Y: Integer;
  P, Q: TFxPixel16;
begin
  Result := 99999;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit;
  Result := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      P := A.GetPixel16(X, Y);
      Q := B.GetPixel16(X, Y);
      Result := Max(Result, Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Max(Abs(P.B - Q.B), Abs(P.A - Q.A)))));
    end;
end;

function RoundTrip(Img: TFxImage; const Ext: string; const O: TFxSaveOptions; out Size: Integer): TFxImage;
var
  B: TBytes;
  L: TFxLoadOptions;
begin
  B := FxSaveImageToBytes(Img, Ext, O);
  Size := Length(B);
  L := FxDefaultLoadOptions;
  L.Format := Ext;
  Result := FxLoadImageFromBytes(B, L);
end;

(* ---------------------------------------------------------------- formats *)

procedure TestFormatTable;
var
  I: Integer;
  F: TFxFormatInfo;
  S: string;
begin
  Check(FxFormatCount >= 25, 'format count');
  for I := 0 to FxFormatCount - 1 do
  begin
    F := FxFormat(I);
    Check((F.Ext <> '') and (F.Ext[1] = '.') and (F.Description <> ''), 'format row ' + IntToStr(I));
    Check(FxCanLoad(F.Ext) = F.CanLoad, 'CanLoad ' + F.Ext);
  end;
  Check(FxCanLoad('photo.AVIF'), 'CanLoad file name');
  Check(FxCanLoad('C:\pics\a.b\x.jpeg'), 'CanLoad path');
  Check(FxCanLoad('webp'), 'CanLoad bare ext');
  Check(not FxCanLoad('.doc'), 'not .doc');
  Check(FxCanSave('.psd') and FxCanSave('.avif') and FxCanSave('.webp') and FxCanSave('.qoi'), 'CanSave');
  Check(not FxCanSave('.heic'), 'heic is read-only');
  Check(FxFindFormat('.tiff', F) and (F.Ext = '.tif') and (F.SaveBits = 16), 'FindFormat tiff');
  S := FxLoadFilter;
  Check((Pos('*.avif', S) > 0) and (Pos('*.psd', S) > 0) and (Pos('All supported images|', S) = 1),
    'load filter');
  S := FxSaveFilter;
  Check((Pos('*.webp', S) > 0) and (Pos('*.heic', S) = 0), 'save filter');
end;

type
  TCase = record
    Ext: string;
    Kind: Integer;    (* 0 smooth opaque, 1 smooth alpha, 2 palette, 3 b/w *)
    Tol: Integer;     (* max channel difference; < 0: mean difference -Tol *)
  end;

procedure TestRoundTrips;
const
  N = 30;
  Cases: array[0..N - 1] of TCase = (
    (Ext: '.png'; Kind: 1; Tol: 0), (Ext: '.tif'; Kind: 1; Tol: 0), (Ext: '.tiff'; Kind: 0; Tol: 0),
    (Ext: '.psd'; Kind: 1; Tol: 0), (Ext: '.psb'; Kind: 1; Tol: 0), (Ext: '.fxp'; Kind: 1; Tol: 0),
    (Ext: '.bmp'; Kind: 0; Tol: 0), (Ext: '.tga'; Kind: 1; Tol: 0), (Ext: '.pcx'; Kind: 0; Tol: 0),
    (Ext: '.ppm'; Kind: 0; Tol: 0), (Ext: '.pgm'; Kind: 3; Tol: 0), (Ext: '.pbm'; Kind: 3; Tol: 0),
    (Ext: '.qoi'; Kind: 1; Tol: 0), (Ext: '.dds'; Kind: 1; Tol: 0), (Ext: '.sgi'; Kind: 1; Tol: 0),
    (Ext: '.ras'; Kind: 0; Tol: 0), (Ext: '.ff'; Kind: 1; Tol: 0), (Ext: '.xpm'; Kind: 2; Tol: 0),
    (Ext: '.xbm'; Kind: 3; Tol: 0), (Ext: '.wbmp'; Kind: 3; Tol: 0), (Ext: '.ico'; Kind: 1; Tol: 0),
    (Ext: '.cur'; Kind: 1; Tol: 0), (Ext: '.gif'; Kind: 2; Tol: 0), (Ext: '.webp'; Kind: 1; Tol: -3),
    (Ext: '.avif'; Kind: 1; Tol: -3), (Ext: '.jpg'; Kind: 0; Tol: -3), (Ext: '.jpeg'; Kind: 0; Tol: -3),
    (Ext: '.svg'; Kind: 0; Tol: -2), (Ext: '.svgz'; Kind: 0; Tol: -2), (Ext: '.pdf'; Kind: 0; Tol: -3));
var
  I, Size, D: Integer;
  Src, Back: TFxImage;
  O: TFxSaveOptions;
  M: Double;
  B: TBytes;
  Fmt: TFxFormatInfo;
begin
  O := FxDefaultSaveOptions;
  for I := 0 to N - 1 do
  begin
    case Cases[I].Kind of
      0: Src := MakeImage(40, 30, False);
      1: if (Cases[I].Ext = '.ico') or (Cases[I].Ext = '.cur') then
           Src := MakeImage(32, 32, True)    (* icons are square *)
         else
           Src := MakeImage(40, 30, True);
      2: Src := MakePalette(40, 30);
    else
      Src := MakeBW(40, 30);
    end;
    Back := nil;
    try
      try
        B := FxSaveImageToBytes(Src, Cases[I].Ext, O);
        Check(Length(B) > 0, Cases[I].Ext + ' wrote bytes');
        if (Cases[I].Ext <> '.tga') and (Cases[I].Ext <> '.wbmp') then
          Check(FxFindFormat(FxDetectFormatBytes(B), Fmt) and (Pos(Cases[I].Ext, Fmt.Extensions) > 0),
            Cases[I].Ext + ' detected (' + FxDetectFormatBytes(B) + ')');
        Back := RoundTrip(Src, Cases[I].Ext, O, Size);
        Check((Back.Width = Src.Width) and (Back.Height = Src.Height), Cases[I].Ext + ' size');
        if Cases[I].Tol >= 0 then
        begin
          D := MaxDiff(Src, Back, Cases[I].Kind = 1);
          Check(D <= Cases[I].Tol, Format('%s exact (max diff %d)', [Cases[I].Ext, D]));
        end
        else
        begin
          M := MeanDiff(Src, Back);
          Check(M <= -Cases[I].Tol, Format('%s close (mean diff %.2f)', [Cases[I].Ext, M]));
        end;
      except
        on E: Exception do Check(False, Cases[I].Ext + ' raised ' + E.ClassName + ': ' + E.Message);
      end;
    finally
      Back.Free;
      Src.Free;
    end;
  end;
end;

procedure TestOptions;
var
  Src, Back: TFxImage;
  O: TFxSaveOptions;
  S1, S2, Size: Integer;
  C: TFxTiffCompression;
begin
  Src := MakeImage(64, 48, True);
  try
    (* WebP: lossless is exact, lossy is smaller at low quality *)
    O := FxDefaultSaveOptions;
    O.WebP.Lossless := True;
    Back := RoundTrip(Src, '.webp', O, S1);
    Check(MaxDiff(Src, Back, True) = 0, 'webp lossless exact');
    Back.Free;
    O.WebP.Lossless := False;
    O.WebP.Quality := 30;
    Back := RoundTrip(Src, '.webp', O, S2);
    Check(S2 < S1, Format('webp lossy smaller (%d < %d)', [S2, S1]));
    Back.Free;
    (* AVIF: quality 100 4:4:4 is lossless *)
    O := FxDefaultSaveOptions;
    O.Avif.Quality := 100;
    O.Avif.Chroma444 := True;
    O.Avif.Speed := 8;
    Back := RoundTrip(Src, '.avif', O, S1);
    Check(MaxDiff(Src, Back, True) = 0, Format('avif lossless exact (%d)', [MaxDiff(Src, Back, True)]));
    Check(Back.BitsPerChannel = 8, 'avif lossless 8-bit');
    Back.Free;
    O.Avif.Quality := 40;
    O.Avif.Chroma444 := False;
    Back := RoundTrip(Src, '.avif', O, S2);
    Check(S2 < S1, Format('avif q40 smaller (%d < %d)', [S2, S1]));
    Check(MeanDiff(Src, Back) < 6, 'avif q40 close');
    Back.Free;
    (* AVIF 10 bits from an 8-bit image loads as 16 bits *)
    O.Avif.BitDepth := 10;
    O.Avif.Quality := 90;
    Back := RoundTrip(Src, '.avif', O, Size);
    Check(Back.BitsPerChannel = 16, 'avif 10-bit loads 16-bit');
    Check(MeanDiff(Src, Back) < 3, 'avif 10-bit close');
    Back.Free;
    (* JPEG quality *)
    O := FxDefaultSaveOptions;
    O.Jpeg.Quality := 95;
    Back := RoundTrip(Src, '.jpg', O, S1);
    Back.Free;
    O.Jpeg.Quality := 40;
    Back := RoundTrip(Src, '.jpg', O, S2);
    Check(S2 < S1, 'jpeg quality changes the size');
    Check(not Back.HasAlpha, 'jpeg is opaque');
    Back.Free;
    O.Jpeg.Grayscale := True;
    Back := RoundTrip(Src, '.jpg', O, S2);
    Check(Back.GetPixel8(10, 10).R = Back.GetPixel8(10, 10).G, 'jpeg grayscale');
    Back.Free;
    (* TIFF compressions are all exact *)
    O := FxDefaultSaveOptions;
    for C := Low(TFxTiffCompression) to High(TFxTiffCompression) do
    begin
      O.Tiff.Compression := C;
      Back := RoundTrip(Src, '.tif', O, Size);
      Check(MaxDiff(Src, Back, True) = 0, 'tiff compression ' + IntToStr(Ord(C)));
      Back.Free;
    end;
    (* PNG level 0 is larger than 9 *)
    O := FxDefaultSaveOptions;
    O.Png.Level := 0;
    Back := RoundTrip(Src, '.png', O, S1);
    Back.Free;
    O.Png.Level := 9;
    Back := RoundTrip(Src, '.png', O, S2);
    Check(S2 < S1, 'png level');
    Back.Free;
    (* PNG 16 from 8 *)
    O.Png.BitDepth := 16;
    Back := RoundTrip(Src, '.png', O, Size);
    Check((Back.BitsPerChannel = 16) and (MaxDiff(Src, Back, True) = 0), 'png 16 from 8');
    Back.Free;
    (* GIF colours *)
    O := FxDefaultSaveOptions;
    O.Gif.MaxColors := 4;
    O.Gif.Dither := fdNone;
    Back := RoundTrip(Src, '.gif', O, Size);
    Check(Back.Width = 64, 'gif 4 colours');
    Back.Free;
    (* Format in the options wins over the extension *)
    O := FxDefaultSaveOptions;
    O.Format := '.qoi';
    Check(FxDetectFormatBytes(FxSaveImageToBytes(Src, '.png', O)) = '.qoi', 'Options.Format');
  finally
    Src.Free;
  end;
end;

procedure Test16;
const
  Exts: array[0..4] of string = ('.png', '.tif', '.psd', '.psb', '.fxp');
var
  Src, Back: TFxImage;
  O: TFxSaveOptions;
  L: TFxLoadOptions;
  I, Size: Integer;
begin
  Src := Make16(50, 40);
  try
    O := FxDefaultSaveOptions;
    for I := 0 to High(Exts) do
    begin
      Back := RoundTrip(Src, Exts[I], O, Size);
      try
        Check(Back.BitsPerChannel = 16, Exts[I] + ' 16-bit kept');
        Check(MaxDiff16(Src, Back) = 0, Format('%s 16-bit exact (%d)', [Exts[I], MaxDiff16(Src, Back)]));
      finally
        Back.Free;
      end;
    end;
    (* 8-bit options *)
    O.Png.BitDepth := 8;
    Back := RoundTrip(Src, '.png', O, Size);
    Check(Back.BitsPerChannel = 8, 'png forced 8');
    Back.Free;
    O := FxDefaultSaveOptions;
    O.Tiff.BitDepth := 8;
    Back := RoundTrip(Src, '.tif', O, Size);
    Check(Back.BitsPerChannel = 8, 'tiff forced 8');
    Back.Free;
    (* AVIF 10 and 12 bits *)
    O := FxDefaultSaveOptions;
    O.Avif.Quality := 95;
    O.Avif.BitDepth := 12;
    Back := RoundTrip(Src, '.avif', O, Size);
    Check(Back.BitsPerChannel = 16, 'avif 12-bit');
    Check(MaxDiff16(Src, Back) < 2500, Format('avif 12-bit close (%d)', [MaxDiff16(Src, Back)]));
    Back.Free;
    (* Force8Bit on load *)
    L := FxDefaultLoadOptions;
    L.Force8Bit := True;
    Back := FxLoadImageFromBytes(FxSaveImageToBytes(Src, '.png', FxDefaultSaveOptions), L);
    Check(Back.BitsPerChannel = 8, 'Force8Bit');
    Back.Free;
    (* 16 -> 8 conversion rounds *)
    Back := Src.Clone;
    Back.ConvertToBits(8);
    Check((Back.BitsPerChannel = 8) and (Back.GetPixel8(49, 0).R = 255), 'ConvertToBits 8');
    Back.ConvertToBits(16);
    Check(Back.GetPixel16(49, 0).R = 65535, 'ConvertToBits 16');
    Back.Free;
  finally
    Src.Free;
  end;
end;

procedure TestIcc;
const
  Exts: array[0..5] of string = ('.png', '.jpg', '.tif', '.webp', '.avif', '.psd');
var
  Src, Back: TFxImage;
  P3: TBytes;
  I, Size: Integer;
  O: TFxSaveOptions;
begin
  P3 := IccBuiltinProfile(ibDisplayP3);
  Src := MakeImage(32, 24, False);
  try
    Src.IccProfile := P3;
    Check(not Src.IsSRGB, 'P3 is not sRGB');
    O := FxDefaultSaveOptions;
    for I := 0 to High(Exts) do
    begin
      Back := RoundTrip(Src, Exts[I], O, Size);
      try
        Check(IccSameProfile(Back.IccProfile, P3), Exts[I] + ' keeps the ICC profile');
      finally
        Back.Free;
      end;
    end;
    O.EmbedIcc := False;
    Back := RoundTrip(Src, '.png', O, Size);
    Check(Back.IsSRGB, 'EmbedIcc off');
    Back.Free;
    Back := Src.Clone;
    try
      Check(Src.ConvertToSRGB and Src.IsSRGB, 'ConvertToSRGB');
      Check(MaxDiff(Src, Back, False) > 5, 'ConvertToSRGB changes saturated pixels');
      Check(MeanDiff(Src, Back) < 20, 'ConvertToSRGB keeps the picture');
    finally
      Back.Free;
    end;
  finally
    Src.Free;
  end;
end;

procedure TestImageBasics;
var
  A, B: TFxImage;
  Buf: array of TFxPixel8;
  M: TMemoryStream;
begin
  A := MakeImage(20, 10, True);
  B := nil;
  try
    SetLength(Buf, 20 * 10);
    A.CopyToPremultiplied(@Buf[0], 20 * 4);
    Check(Buf[0].A = A.GetPixel8(0, 0).A, 'premultiplied alpha');
    Check(Buf[0].R <= A.GetPixel8(0, 0).R, 'premultiplied colour');
    B := TFxImage.Create;
    B.CopyFromPremultiplied(@Buf[0], 20 * 4, 20, 10);
    Check(MaxDiff(A, B, True) <= 3, 'premultiplied round trip');
    A.Resize(40, 5);
    Check((A.Width = 40) and (A.Height = 5), 'Resize');
    Check(A.HasAlpha, 'HasAlpha');
    (* streams: load from a position after other data *)
    M := TMemoryStream.Create;
    try
      M.WriteBuffer(PAnsiChar('junk')^, 4);
      FxSaveImage(B, M, '.qoi');
      M.Position := 4;
      Check(FxDetectFormat(M) = '.qoi', 'detect at stream position');
      Check(M.Position = 4, 'detect keeps the position');
      A.Free;
      A := FxLoadImage(M);
      Check((A.Width = 20) and (A.SourceFormat = '.qoi'), 'load from stream position');
    finally
      M.Free;
    end;
    try
      FxLoadImageFromBytes(TBytes.Create(1, 2, 3, 4, 5), FxDefaultLoadOptions);
      Check(False, 'garbage raises');
    except
      on E: EFxImage do Check(True, 'garbage raises EFxImage');
    end;
  finally
    A.Free;
    B.Free;
  end;
end;

(* ---------------------------------------------------------------- PSD *)

function CorpusDir(const Env: string): string;
begin
  Result := GetEnvironmentVariable(Env);
  if (Result <> '') and not DirectoryExists(Result) then Result := '';
end;

procedure FindFiles(const Dir, Ext1, Ext2: string; L: TStringList);
var
  SR: TSearchRec;
  E: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(Dir) + '*', faAnyFile, SR) = 0 then
  begin
    repeat
      if (SR.Name = '.') or (SR.Name = '..') then Continue;
      if (SR.Attr and faDirectory) <> 0 then
        FindFiles(IncludeTrailingPathDelimiter(Dir) + SR.Name, Ext1, Ext2, L)
      else
      begin
        E := LowerCase(ExtractFileExt(SR.Name));
        if (E = Ext1) or (E = Ext2) then L.Add(IncludeTrailingPathDelimiter(Dir) + SR.Name);
      end;
    until FindNext(SR) <> 0;
    FindClose(SR);
  end;
end;

function FindLayer(D: TFxPsdDocument; K: TFxLayerKind): Integer;
var
  I: Integer;
begin
  for I := 0 to D.LayerCount - 1 do
    if D.Layers[I].Kind = K then Exit(I);
  Result := -1;
end;

procedure TestPsdCorpus;
var
  Dir: string;
  L: TStringList;
  I, J, NOk, NText, NSmart, NFx, NGroup, NMask, NClip, NAdj, NCmp: Integer;
  D: TFxPsdDocument;
  Info: TFxLayerInfo;
  Img, Img2: TFxImage;
  Opt: TFxLoadOptions;
begin
  Dir := CorpusDir('FMX_PSD_CORPUS');
  if Dir = '' then
  begin
    WriteLn('  (no FMX_PSD_CORPUS: PSD corpus skipped)');
    Exit;
  end;
  L := TStringList.Create;
  D := TFxPsdDocument.Create(nil);
  try
    FindFiles(Dir, '.psd', '.psb', L);
    L.Sort;
    NOk := 0; NText := 0; NSmart := 0; NFx := 0; NGroup := 0; NMask := 0; NClip := 0; NAdj := 0;
    NCmp := 0;
    for I := 0 to L.Count - 1 do
    begin
      try
        D.LoadFromFile(L[I]);
        Inc(NOk);
        for J := 0 to D.LayerCount - 1 do
        begin
          Info := D.Layers[J];
          if Info.Kind = lkText then
          begin
            Inc(NText);
            if Info.Text = '' then Check(False, 'empty text: ' + L[I]);
          end;
          if Info.Kind = lkSmartObject then Inc(NSmart);
          if Info.HasEffects then Inc(NFx);
          if Info.Kind = lkGroup then Inc(NGroup);
          if Info.HasMask then Inc(NMask);
          if Info.Clipped then Inc(NClip);
          if Info.Kind = lkAdjustment then Inc(NAdj);
          if (Info.Parent >= 0) and ((Info.Parent <= J) or (D.Layers[Info.Parent].Kind <> lkGroup)) then
            Check(False, 'parent above and a group: ' + L[I]);
        end;
        (* the stored composite equals what FxLoadImage(pcStored) returns *)
        if D.HasStoredComposite and (NCmp < 40) then
        begin
          Inc(NCmp);
          Img := D.GetComposite(pcStored);
          Opt := FxDefaultLoadOptions;
          Opt.PsdComposite := pcStored;
          Img2 := FxLoadImage(L[I], Opt);
          try
            Check((Img2.Width = D.Width) and (MaxDiff16(Img, Img2) = 0), 'stored composite: ' + L[I]);
          finally
            Img.Free;
            Img2.Free;
          end;
        end;
      except
        on E: Exception do Check(False, 'PSD corpus ' + L[I] + ': ' + E.Message);
      end;
    end;
    WriteLn(Format('  PSD corpus: %d of %d files; text %d, smart %d, effects %d, groups %d, masks %d, ' +
      'clipped %d, adjustments %d', [NOk, L.Count, NText, NSmart, NFx, NGroup, NMask, NClip, NAdj]));
    Check(NOk = L.Count, 'every corpus file opens');
    Check((NText > 0) and (NSmart > 0) and (NFx > 0) and (NGroup > 0) and (NMask > 0) and (NClip > 0)
      and (NAdj > 0), 'corpus has every kind of layer');
    (* specific files *)
    if FileExists(IncludeTrailingPathDelimiter(Dir) + 'text.psd') then
    begin
      D.LoadFromFile(IncludeTrailingPathDelimiter(Dir) + 'text.psd');
      J := FindLayer(D, lkText);
      Check((J >= 0) and (D.Layers[J].Text <> ''), 'text.psd has text');
      if J >= 0 then
      begin
        Img := D.GetLayerImage(J);
        Check((Img <> nil) and (Img.Width = D.Layers[J].Width), 'text layer pixels');
        Img.Free;
      end;
    end;
    (* text layers keep their layer effects (and draw them) *)
    if FileExists(IncludeTrailingPathDelimiter(Dir) + 'layer_effects.psd') then
    begin
      D.LoadFromFile(IncludeTrailingPathDelimiter(Dir) + 'layer_effects.psd');
      NFx := 0;
      for J := 0 to D.LayerCount - 1 do
        if (D.Layers[J].Kind = lkText) and D.Layers[J].HasEffects then Inc(NFx);
      Check(NFx = 11, 'layer_effects.psd: text layers keep their effects');
      Img := D.GetComposite(pcRendered);
      Img2 := D.GetComposite(pcStored);
      try
        Check((Img2 <> nil) and (MeanDiff(Img, Img2) < 4), 'layer_effects.psd rendered close to stored');
      finally
        Img.Free;
        Img2.Free;
      end;
    end;
    if FileExists(IncludeTrailingPathDelimiter(Dir) + 'placedLayer.psd') then
    begin
      D.LoadFromFile(IncludeTrailingPathDelimiter(Dir) + 'placedLayer.psd');
      NSmart := 0;
      for J := 0 to D.LayerCount - 1 do
        if D.Layers[J].Kind = lkSmartObject then Inc(NSmart);
      Check(NSmart = 3, 'placedLayer.psd smart objects');
    end;
    if FileExists(IncludeTrailingPathDelimiter(Dir) + 'group.psd') then
    begin
      D.LoadFromFile(IncludeTrailingPathDelimiter(Dir) + 'group.psd');
      Img := D.GetComposite(pcRendered);
      Img2 := D.GetComposite(pcStored);
      try
        Check((Img2 <> nil) and (MeanDiff(Img, Img2) < 1), 'group.psd rendered = stored');
      finally
        Img.Free;
        Img2.Free;
      end;
    end;
    if FileExists(IncludeTrailingPathDelimiter(Dir) + '16bit5x5.psd') then
    begin
      D.LoadFromFile(IncludeTrailingPathDelimiter(Dir) + '16bit5x5.psd');
      Check(D.BitsPerChannel = 16, '16-bit PSD');
      Img := FxLoadImage(IncludeTrailingPathDelimiter(Dir) + '16bit5x5.psd');
      Check(Img.BitsPerChannel = 16, 'FxLoadImage 16-bit PSD');
      Img.Free;
    end;
    if FileExists(IncludeTrailingPathDelimiter(Dir) + 'mask.psd') then
    begin
      D.LoadFromFile(IncludeTrailingPathDelimiter(Dir) + 'mask.psd');
      for J := 0 to D.LayerCount - 1 do
        if D.Layers[J].HasMask then
        begin
          Img := D.GetLayerMask(J);
          Check((Img <> nil) and (Img.Width = D.Layers[J].MaskWidth), 'mask image');
          Img.Free;
          Break;
        end;
    end;
  finally
    D.Free;
    L.Free;
  end;
end;

procedure TestPsdBuild(Bits: Integer; const Ext: string);
var
  D, R: TFxPsdDocument;
  Bg, Fg, Mask: TFxImage;
  IGrp, ILogo, IClip, X, Y: Integer;
  M: TMemoryStream;
  C1, C2: TFxImage;
  Info: TFxLayerInfo;
begin
  D := TFxPsdDocument.Create(nil);
  R := TFxPsdDocument.Create(nil);
  Bg := MakeImage(64, 48, False);
  Fg := MakePalette(30, 20);
  Mask := TFxImage.Create(30, 20, 8);
  M := TMemoryStream.Create;
  C1 := nil;
  C2 := nil;
  try
    if Bits = 16 then Bg.ConvertToBits(16);
    for Y := 0 to 19 do
      for X := 0 to 29 do
        if X < 15 then Mask.SetPixel8(X, Y, Px(255, 255, 255, 255)) else Mask.SetPixel8(X, Y, Px(0, 0, 0, 255));
    D.NewDocument(64, 48, Bits);
    Check(D.BitsPerChannel = Bits, 'new document bits');
    D.AddLayer(Bg, 'Background');
    D.BeginGroup('Group A', 200, 'pass');
    ILogo := D.AddLayer(Fg, 'Logo', 10, 8, 255, 'mul ');
    IClip := D.AddLayer(Fg, 'Clipped', 12, 10, 128, 'scrn');
    D.SetLayerClipped(IClip, True);
    D.SetLayerMask(ILogo, Mask, 10, 8, 0);
    D.SetLayerFillOpacity(ILogo, 180);
    IGrp := D.EndGroup;
    D.AddLayer(Fg, 'Hidden', 40, 30, 255, 'norm', False);
    Check((D.LayerCount = 5) and (IGrp = 3), 'built layer count');
    Check(D.Layers[ILogo].Parent = IGrp, 'logo in the group');
    C1 := D.GetComposite(pcRendered);
    D.SaveToStream(M, Ext);
    M.Position := 0;
    R.LoadFromStream(M);
    Check(R.LayerCount = 5, Ext + ' reread layer count');
    if R.LayerCount = 5 then
    begin
      Check(R.Layers[0].Name = 'Background', Ext + ' name 0');
      Info := R.Layers[ILogo];
      Check((Info.Name = 'Logo') and (Info.BlendKey = 'mul ') and (Info.Left = 10) and (Info.Top = 8),
        Ext + ' logo props');
      Check(Info.HasMask and (Info.MaskWidth = 30), Ext + ' logo mask');
      Check(Info.FillOpacity = 180, Ext + ' fill opacity');
      Check(Info.Parent = IGrp, Ext + ' parent');
      Info := R.Layers[IClip];
      Check(Info.Clipped and (Info.Opacity = 128) and (Info.BlendKey = 'scrn'), Ext + ' clipped props');
      Info := R.Layers[IGrp];
      Check((Info.Kind = lkGroup) and (Info.Name = 'Group A') and (Info.Opacity = 200) and
        (Info.BlendKey = 'pass'), Ext + ' group props');
      Check(not R.Layers[4].Visible, Ext + ' hidden layer');
      Check(R.BitsPerChannel = Bits, Ext + ' bits kept');
      C2 := R.GetComposite(pcRendered);
      Check(MaxDiff(C1, C2, True) <= 1, Format('%s composite kept (%d)', [Ext, MaxDiff(C1, C2, True)]));
      FreeAndNil(C2);
      C2 := R.GetComposite(pcStored);
      Check((C2 <> nil) and (MaxDiff(C1, C2, False) <= 2), Ext + ' stored composite written');
    end;
  finally
    C1.Free;
    C2.Free;
    M.Free;
    Mask.Free;
    Fg.Free;
    Bg.Free;
    R.Free;
    D.Free;
  end;
end;

procedure TestAvifCorpus;
var
  Dir: string;
  L: TStringList;
  I, NOk, N16: Integer;
  Img: TFxImage;
begin
  Dir := CorpusDir('AVIF_CORPUS');
  if Dir = '' then
  begin
    WriteLn('  (no AVIF_CORPUS: AVIF corpus skipped)');
    Exit;
  end;
  L := TStringList.Create;
  try
    FindFiles(Dir, '.avif', '', L);
    NOk := 0;
    N16 := 0;
    for I := 0 to L.Count - 1 do
    begin
      try
        Img := FxLoadImage(L[I]);
        try
          if not Img.Empty then Inc(NOk);
          if (Pos('cicp', ExtractFileName(L[I])) = 0) and ((Pos('_10', ExtractFileName(L[I])) > 0) or
            (Pos('_12', ExtractFileName(L[I])) > 0)) then
          begin
            if Img.BitsPerChannel = 16 then Inc(N16)
            else Check(False, 'high bit depth AVIF opened as 8 bits: ' + L[I]);
          end;
        finally
          Img.Free;
        end;
      except
        on E: Exception do Check(False, 'AVIF corpus ' + L[I] + ': ' + E.Message);
      end;
    end;
    WriteLn(Format('  AVIF corpus: %d of %d files, %d at 16 bits', [NOk, L.Count, N16]));
    Check((NOk = L.Count) and (L.Count > 0), 'every AVIF corpus file opens');
  finally
    L.Free;
  end;
end;

{$IFDEF FPC}
procedure TestFPImage;
var
  Src: TFxImage;
  FI: TFPMemoryImage;
  M: TMemoryStream;
  C: TFPColor;
  P: TFxPixel8;
  Rd: TFPCustomImageReader;
  Wr: TFPCustomImageWriter;
begin
  Src := MakeImage(24, 16, True);
  FI := TFPMemoryImage.Create(0, 0);
  M := TMemoryStream.Create;
  try
    FxSaveImage(Src, M, '.avif');
    M.Position := 0;
    Rd := TFxFPReader.Create;
    FI.LoadFromStream(M, Rd);
    Rd.Free;
    Check((FI.Width = 24) and (FI.Height = 16), 'FPImage reads AVIF');
    M.Clear;
    Wr := TFxWebPFPWriter.Create;
    FI.SaveToStream(M, Wr);
    Wr.Free;
    M.Position := 0;
    Check(FxDetectFormat(M) = '.webp', 'FPImage writes WebP');
    M.Clear;
    FxSaveImage(Src, M, '.qoi');
    M.Position := 0;
    Rd := TFxFPReader.Create; (* any format *)
    FI.LoadFromStream(M, Rd);
    Rd.Free;
    C := FI.Colors[5, 5];
    P := Src.GetPixel8(5, 5);
    Check((C.Red shr 8 = P.R) and (C.Alpha shr 8 = P.A), 'FPImage pixels');
    Check(ImageHandlers.ImageReader['AVIF image'] <> nil, 'FPImage handler registered');
  finally
    M.Free;
    FI.Free;
    Src.Free;
  end;
end;
{$ENDIF}

begin
  Passed := 0;
  Failed := 0;
  try
    TestFormatTable;
    TestImageBasics;
    TestRoundTrips;
    TestOptions;
    Test16;
    TestIcc;
    TestPsdBuild(8, '.psd');
    TestPsdBuild(16, '.psd');
    TestPsdBuild(8, '.psb');
    TestPsdCorpus;
    TestAvifCorpus;
    {$IFDEF FPC}
    TestFPImage;
    {$ENDIF}
  except
    on E: Exception do Check(False, 'unexpected ' + E.ClassName + ': ' + E.Message);
  end;
  WriteLn(Format('TestFxApi: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
