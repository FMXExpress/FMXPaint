program TestSvg;

(*
  FMXPaint - SVG import / export tests (console, Free Pascal).
  Build:
    fpc -Mdelphi -O2 -Fu../src TestSvg.dpr
  Run:
    TestSvg [workdir] [corpus-script]
  The corpus script (TestSvg_corpus.py) writes the SVG files and renders
  reference images with resvg (and rsvg-convert when installed).

  1. Parsing helpers: base64, rasteriser coverage of simple shapes.
  2. Corpus: every file rendered and compared with the resvg reference;
     PSNR and maximum error printed per file (colour composited over white
     plus alpha). The rsvg-convert PSNR is printed for comparison.
  3. .svgz, intrinsic size rules, registry (File > Open / Save As).
  4. Export: objects with opacity and blend modes as <image> elements,
     flattened mode; re-imported by our renderer and by rsvg-convert.
  5. Fuzzing: truncated / corrupted SVG text must load or raise EImgFormat.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, DateUtils, StrUtils, ImgCore, ImgGif, ImgFile, ImgPng, ImgZlib,
  ImgSvgRaster, ImgSvg, FPImage, FPReadJPEG;

var
  Passed, Failed: Integer;
  WorkDir, ScriptPath: string;
  HaveRsvg, HavePython: Boolean;
  Seed: Cardinal = 777;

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

function Rnd(N: Integer): Integer;
begin
  Seed := Cardinal((UInt64(Seed) * 1103515245 + 12345) and $FFFFFFFF);
  Result := Integer((Seed shr 8) mod Cardinal(N));
end;

function Sh(const Cmd: string): Integer;
begin
  try
    Result := ExecuteProcess('/bin/sh', ['-c', Cmd]);
  except
    Result := -1;
  end;
end;

function ToolExists(const Name: string): Boolean;
begin
  Result := Sh('command -v ' + Name + ' >/dev/null 2>&1') = 0;
end;

function ReadFileBytes(const FN: string): TBytes;
var
  F: TFileStream;
begin
  Result := nil;
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, F.Size);
    if F.Size > 0 then F.ReadBuffer(Result[0], F.Size);
  finally
    F.Free;
  end;
end;

procedure WriteFileBytes(const FN: string; const B: TBytes);
var
  F: TFileStream;
begin
  F := TFileStream.Create(FN, fmCreate);
  try
    if Length(B) > 0 then F.WriteBuffer(B[0], Length(B));
  finally
    F.Free;
  end;
end;

function StrBytes(const S: string): TBytes;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(S));
  for I := 1 to Length(S) do Result[I - 1] := Ord(S[I]) and $FF;
end;

function LoadPngFile(const FN: string): TRaster;
var
  F: TFileStream;
  D: Integer;
begin
  F := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
  try
    Result := ReadPNG(F, D);
  finally
    F.Free;
  end;
end;

function FpcDecodeJpeg(const Data: TBytes): TRaster;
var
  Img: TFPMemoryImage;
  Rd: TFPReaderJPEG;
  MS: TMemoryStream;
  X, Y: Integer;
  C: TFPColor;
begin
  Result := nil;
  Img := TFPMemoryImage.Create(0, 0);
  Rd := TFPReaderJPEG.Create;
  MS := TMemoryStream.Create;
  try
    try
      if Length(Data) > 0 then MS.WriteBuffer(Data[0], Length(Data));
      MS.Position := 0;
      Img.LoadFromStream(MS, Rd);
      Result := TRaster.Create(Img.Width, Img.Height);
      for Y := 0 to Img.Height - 1 do
        for X := 0 to Img.Width - 1 do
        begin
          C := Img.Colors[X, Y];
          Result.PixelPtr(X, Y)^ := MakePixel(C.Red shr 8, C.Green shr 8, C.Blue shr 8);
        end;
    except
      FreeAndNil(Result);
    end;
  finally
    MS.Free;
    Rd.Free;
    Img.Free;
  end;
end;

(* stand-in for the app's font renderer: a solid block per character *)
function FakeText(const Text, Family: string; SizePx: Double; Bold, Italic: Boolean;
  out Baseline: Double): TRaster;
begin
  Result := TRaster.Create(Round(Length(Text) * SizePx / 2), Round(SizePx));
  Result.Clear(MakePixel(0, 0, 0, 255));
  Baseline := SizePx * 0.8;
end;

(* ---- svgplus ---- *)
(* as the FxBlock font of TestSvg_corpus.py: 0.5 em glyphs, 0.28 em spaces *)
function FakeBlockText(const Text, Family: string; SizePx: Double; Bold, Italic: Boolean;
  out Baseline: Double): TRaster;
var
  I: Integer;
  Em: Double;
begin
  Em := 0;
  for I := 1 to Length(Text) do
    if Text[I] = ' ' then Em := Em + 0.28 else Em := Em + 0.5;
  Result := TRaster.Create(Max(1, Round(Em * SizePx)), Round(SizePx));
  Result.Clear(MakePixel(0, 0, 0, 255));
  Baseline := SizePx * 0.8;
end;

(* the same with 4 px of padding on each side, as GDI+ measuring adds *)
function PaddedText(const Text, Family: string; SizePx: Double; Bold, Italic: Boolean;
  out Baseline: Double): TRaster;
var
  Inner: TRaster;
  Y: Integer;
begin
  Inner := FakeBlockText(Text, Family, SizePx, Bold, Italic, Baseline);
  try
    Result := TRaster.Create(Inner.Width + 8, Inner.Height);
    Result.Clear(MakePixel(0, 0, 0, 0));
    for Y := 0 to Inner.Height - 1 do
      Move(Inner.PixelPtr(0, Y)^, Result.PixelPtr(4, Y)^, Inner.Width * SizeOf(TPixel));
  finally
    Inner.Free;
  end;
end;
(* ---- end svgplus ---- *)

(* colour composited over white, plus alpha *)
procedure Compare(A, B: TRaster; out Psnr: Double; out MaxErr: Integer; out MeanErr: Double);
var
  X, Y, K, D: Integer;
  PA, PB: TPixel;
  CA, CB: array[0..3] of Integer;
  Sum, SumAbs: Double;
begin
  Psnr := 0;
  MaxErr := 255;
  MeanErr := 255;
  if (A = nil) or (B = nil) or (A.Width <> B.Width) or (A.Height <> B.Height) then Exit;
  Sum := 0;
  SumAbs := 0;
  MaxErr := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
    begin
      PA := A.PixelPtr(X, Y)^;
      PB := B.PixelPtr(X, Y)^;
      CA[0] := (PA.R * PA.A + 255 * (255 - PA.A)) div 255;
      CA[1] := (PA.G * PA.A + 255 * (255 - PA.A)) div 255;
      CA[2] := (PA.B * PA.A + 255 * (255 - PA.A)) div 255;
      CA[3] := PA.A;
      CB[0] := (PB.R * PB.A + 255 * (255 - PB.A)) div 255;
      CB[1] := (PB.G * PB.A + 255 * (255 - PB.A)) div 255;
      CB[2] := (PB.B * PB.A + 255 * (255 - PB.A)) div 255;
      CB[3] := PB.A;
      for K := 0 to 3 do
      begin
        D := Abs(CA[K] - CB[K]);
        if D > MaxErr then MaxErr := D;
        Sum := Sum + D * D;
        SumAbs := SumAbs + D;
      end;
    end;
  Sum := Sum / (A.Width * A.Height * 4);
  MeanErr := SumAbs / (A.Width * A.Height * 4);
  if Sum < 1E-9 then Psnr := 99 else Psnr := 10 * Log10(255 * 255 / Sum);
end;

function SvgStr(const Body: string; W, H: Integer): TBytes;
begin
  Result := StrBytes('<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="' +
    IntToStr(W) + '" height="' + IntToStr(H) + '">' + Body + '</svg>');
end;

(* ------------------------------------------------------------------ *)

procedure TestBasics;
var
  B: TBytes;
  S: string;
  I, N: Integer;
  R: TRaster;
  P: TPixel;
  W, H: Double;
  Sum: Int64;
begin
  WriteLn('-- basics');
  for N := 0 to 7 do
  begin
    SetLength(B, N);
    for I := 0 to N - 1 do B[I] := (I * 77 + 3) and $FF;
    S := Base64Encode(B);
    Check(Length(S) = ((N + 2) div 3) * 4, 'base64 length ' + IntToStr(N));
    B := Base64Decode(S);
    Check(Length(B) = N, 'base64 round trip length ' + IntToStr(N));
    for I := 0 to Length(B) - 1 do
      if B[I] <> (I * 77 + 3) and $FF then
      begin
        Check(False, 'base64 round trip data');
        Break;
      end;
  end;
  Check(Base64Encode(StrBytes('Man')) = 'TWFu', 'base64 Man');
  Check(Base64Encode(StrBytes('Ma')) = 'TWE=', 'base64 Ma');
  (* a 10x10 square at a half-pixel offset covers 0.5 of its border pixels *)
  R := RenderSvg(SvgStr('<rect x="2.5" y="2" width="10" height="10" fill="#000"/>', 20, 20), 20, 20);
  try
    Check(R.PixelPtr(5, 5)^.A = 255, 'solid inside');
    P := R.PixelPtr(2, 5)^;
    Check(Abs(P.A - 128) <= 2, 'half-covered left edge ' + IntToStr(P.A));
    P := R.PixelPtr(12, 5)^;
    Check(Abs(P.A - 128) <= 2, 'half-covered right edge ' + IntToStr(P.A));
    Check(R.PixelPtr(1, 5)^.A = 0, 'outside');
    Sum := 0;
    for I := 0 to 399 do Sum := Sum + R.Data[I].A;
    Check(Abs(Sum - 100 * 255) <= 100, 'total coverage equals area ' + IntToStr(Sum));
  finally
    R.Free;
  end;
  (* circle area *)
  R := RenderSvg(SvgStr('<circle cx="50" cy="50" r="30"/>', 100, 100), 100, 100);
  try
    Sum := 0;
    for I := 0 to 9999 do Sum := Sum + R.Data[I].A;
    (* flattening tolerance 0.03 px along a 188 px perimeter *)
    Check(Abs(Sum / 255 - Pi * 900) < 4, Format('circle area %.1f', [Sum / 255]));
  finally
    R.Free;
  end;
  (* intrinsic sizes *)
  Check(SvgIntrinsicSize(StrBytes('<svg xmlns="http://www.w3.org/2000/svg" width="2in" height="30mm"/>'), W, H) and
    (Abs(W - 192) < 0.01) and (Abs(H - 113.386) < 0.01), 'size in units');
  Check(SvgIntrinsicSize(StrBytes('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 20"/>'), W, H) and
    (W = 40) and (H = 20), 'size from viewBox');
  Check(SvgIntrinsicSize(StrBytes('<svg xmlns="http://www.w3.org/2000/svg" width="100" viewBox="0 0 40 20"/>'), W, H) and
    (W = 100) and (H = 50), 'height from viewBox ratio');
  Check(SvgIntrinsicSize(StrBytes('<svg xmlns="http://www.w3.org/2000/svg"/>'), W, H) and
    (W = 300) and (H = 150), 'default size');
  Check(not SvgIntrinsicSize(StrBytes('<html><body/></html>'), W, H), 'not svg');
  Check(IsSvgHeader(StrBytes('<?xml version="1.0"?><svg ')), 'header detect');
  Check(not IsSvgHeader(StrBytes('<?xml version="1.0"?><html>')), 'header reject');
  (* stroke width: a 4 px horizontal line covers 4 rows *)
  R := RenderSvg(SvgStr('<line x1="0" y1="10" x2="20" y2="10" stroke="red" stroke-width="4"/>', 20, 20), 20, 20);
  try
    Check((R.PixelPtr(10, 8)^.A = 255) and (R.PixelPtr(10, 11)^.A = 255) and (R.PixelPtr(10, 7)^.A = 0) and
      (R.PixelPtr(10, 12)^.A = 0), 'stroke width rows');
    Check((R.PixelPtr(10, 9)^.R = 255) and (R.PixelPtr(10, 9)^.G = 0), 'stroke colour');
  finally
    R.Free;
  end;
end;

procedure TestText;
var
  R: TRaster;
begin
  WriteLn('-- text');
  SvgTextRenderer := nil;
  R := RenderSvg(SvgStr('<text x="10" y="40" font-size="20" fill="red">Hello</text>', 100, 60), 100, 60);
  try
    Check(R.PixelPtr(20, 35)^.A = 0, 'text skipped without a font renderer');
  finally
    R.Free;
  end;
  SvgTextRenderer := FakeText;
  (* 5 chars x 10 px wide, 20 px tall, baseline at 16: covers x 10..60, y 24..44 *)
  R := RenderSvg(SvgStr('<text x="10" y="40" font-size="20" fill="red">Hello</text>', 100, 60), 100, 60);
  try
    Check((R.PixelPtr(12, 30)^.A = 255) and (R.PixelPtr(12, 30)^.R = 255), 'text drawn with fill');
    Check((R.PixelPtr(58, 42)^.A = 255) and (R.PixelPtr(62, 30)^.A = 0) and (R.PixelPtr(30, 22)^.A = 0),
      'text box placed at the baseline');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<text x="50" y="40" font-size="20" text-anchor="middle" transform="scale(1)">' +
    '<tspan>Hi</tspan> <tspan>yo</tspan></text>', 100, 60), 100, 60);
  try
    (* "Hi yo" = 5 chars = 50 px, centred on 50: 25..75 *)
    Check((R.PixelPtr(27, 30)^.A = 255) and (R.PixelPtr(23, 30)^.A = 0) and (R.PixelPtr(73, 30)^.A = 255),
      'text-anchor middle with tspans');
  finally
    R.Free;
  end;
  SvgTextRenderer := nil;
end;


(* ---- svgplus: exact checks of patterns, markers, textPath and filters ---- *)

function Px(R: TRaster; X, Y: Integer): TPixel;
begin
  Result := R.PixelPtr(X, Y)^;
end;

function Near(P: TPixel; R, G, B, A, Tol: Integer): Boolean;
begin
  Result := (Abs(P.R - R) <= Tol) and (Abs(P.G - G) <= Tol) and (Abs(P.B - B) <= Tol) and (Abs(P.A - A) <= Tol);
end;

procedure TestSvgPlus;
var
  R: TRaster;
  I: Integer;
  Sum: Int64;
begin
  WriteLn('-- patterns, markers, textPath, filters');
  SvgTextRenderer := FakeBlockText;
  (* textPath: FakeText glyphs are 10 x 20 px boxes, baseline 16 px down *)
  R := RenderSvg(SvgStr('<path id="p" d="M10,50 L190,50"/><text font-size="20" fill="red">' +
    '<textPath href="#p">AB</textPath></text>', 200, 100), 200, 100);
  try
    Check(Near(Px(R, 12, 36), 255, 0, 0, 255, 0) and Near(Px(R, 28, 52), 255, 0, 0, 255, 0),
      'textPath glyphs on a straight path');
    Check((Px(R, 32, 40).A = 0) and (Px(R, 15, 32).A = 0) and (Px(R, 15, 56).A = 0) and (Px(R, 8, 40).A = 0),
      'textPath glyph extent');
  finally
    R.Free;
  end;
  SvgTextRenderer := PaddedText;
  R := RenderSvg(SvgStr('<path id="p" d="M10,50 L190,50"/><text font-size="20" fill="red">' +
    '<textPath href="#p">A B</textPath></text>', 200, 100), 200, 100);
  try
    (* advances 10 + 5.6 + 10: the padding must not widen them *)
    Check((Px(R, 12, 40).A = 255) and (Px(R, 19, 40).A = 255) and (Px(R, 21, 40).A = 0) and
      (Px(R, 25, 40).A = 0) and (Px(R, 26, 40).A = 255) and (Px(R, 35, 40).A = 255) and (Px(R, 37, 40).A = 0),
      'textPath advances ignore renderer padding');
  finally
    R.Free;
  end;
  SvgTextRenderer := FakeBlockText;
  R := RenderSvg(SvgStr('<path id="p" d="M10,50 L190,50"/><text font-size="20" text-anchor="middle">' +
    '<textPath href="#p" startOffset="50%">ABCD</textPath></text>', 200, 100), 200, 100);
  try
    (* 4 glyphs = 40 px centred on 100 (x = 10 + 90) *)
    Check((Px(R, 81, 40).A = 255) and (Px(R, 118, 40).A = 255) and (Px(R, 78, 40).A = 0) and
      (Px(R, 122, 40).A = 0), 'textPath startOffset % with text-anchor middle');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<text font-size="20"><textPath path="M50,10 L50,190">AB</textPath></text>', 100, 200), 100, 200);
  try
    (* tangent pointing down: the glyph tops face +x *)
    Check((Px(R, 60, 20).A = 255) and (Px(R, 47, 20).A = 255) and (Px(R, 40, 20).A = 0) and
      (Px(R, 68, 20).A = 0) and (Px(R, 60, 28).A = 255) and (Px(R, 60, 32).A = 0),
      'textPath path attribute, glyphs rotated along the tangent');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<path id="p" d="M10,50 L40,50"/><text font-size="20">' +
    '<textPath href="#p">ABCD</textPath></text>', 100, 100), 100, 100);
  try
    Check((Px(R, 35, 40).A = 255) and (Px(R, 45, 40).A = 0), 'glyph past the path end is dropped');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<path id="p" d="M10,50 L190,50"/><text font-size="20">' +
    '<textPath href="#p" side="right">AB</textPath></text>', 200, 100), 200, 100);
  try
    (* reversed path: glyphs from x = 190 leftwards, upside down (below the line) *)
    Check((Px(R, 185, 60).A = 255) and (Px(R, 172, 60).A = 255) and (Px(R, 185, 40).A = 0) and
      (Px(R, 12, 40).A = 0), 'textPath side=right');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<clipPath id="c"><text font-size="20"><textPath path="M0,30 L100,30">AB</textPath></text></clipPath>' +
    '<rect width="100" height="60" fill="blue" clip-path="url(#c)"/>', 100, 60), 100, 60);
  try
    Check((Px(R, 5, 25).A = 255) and (Px(R, 25, 25).A = 0), 'textPath inside clipPath');
  finally
    R.Free;
  end;
  (* markers: a 4x4 square at every vertex, user units, not rotated *)
  R := RenderSvg(SvgStr('<marker id="m" markerWidth="4" markerHeight="4" refX="2" refY="2" markerUnits="userSpaceOnUse">' +
    '<rect width="4" height="4" fill="lime"/></marker>' +
    '<polyline points="10,10 50,10 50,50" fill="none" stroke="black" stroke-width="0.5" style="marker:url(#m)"/>', 60, 60), 60, 60);
  try
    Check(Near(Px(R, 9, 8), 0, 255, 0, 255, 0) and Near(Px(R, 51, 11), 0, 255, 0, 255, 0) and
      Near(Px(R, 48, 51), 0, 255, 0, 255, 0), 'markers at start, mid and end');
    Check(Px(R, 30, 30).A = 0, 'nothing between vertices');
  finally
    R.Free;
  end;
  (* orient auto: a marker extending to +x of its origin follows the tangent (down) *)
  R := RenderSvg(SvgStr('<marker id="m" markerWidth="10" markerHeight="2" refX="0" refY="1" orient="auto" markerUnits="userSpaceOnUse">' +
    '<rect width="10" height="2" fill="red"/></marker>' +
    '<line x1="30" y1="5" x2="30" y2="30" stroke="black" stroke-width="0.1" marker-end="url(#m)"/>', 60, 60), 60, 60);
  try
    Check((Px(R, 30, 35).R > 200) and (Px(R, 30, 35).A = 255) and (Px(R, 36, 30).A = 0), 'orient auto rotates');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<marker id="m" markerWidth="10" markerHeight="2" refX="0" refY="1" orient="auto-start-reverse" markerUnits="userSpaceOnUse">' +
    '<rect width="10" height="2" fill="red"/></marker>' +
    '<line x1="20" y1="30" x2="50" y2="30" stroke="none" marker-start="url(#m)"/>', 60, 60), 60, 60);
  try
    Check((Px(R, 15, 30).A = 255) and (Px(R, 25, 30).A = 0), 'auto-start-reverse flips the start marker');
  finally
    R.Free;
  end;
  (* patterns: 10x10 tiles, left half red *)
  R := RenderSvg(SvgStr('<pattern id="p" width="10" height="10" patternUnits="userSpaceOnUse">' +
    '<rect width="5" height="10" fill="#f00"/></pattern><rect width="40" height="20" fill="url(#p)"/>', 40, 20), 40, 20);
  try
    Check(Near(Px(R, 2, 5), 255, 0, 0, 255, 0) and Near(Px(R, 32, 15), 255, 0, 0, 255, 0) and
      (Px(R, 7, 5).A = 0) and (Px(R, 37, 15).A = 0), 'pattern tiles repeat exactly');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<pattern id="p" width="0" height="10"><rect width="5" height="10"/></pattern>' +
    '<rect width="20" height="20" fill="url(#p) #00f"/>', 20, 20), 20, 20);
  try
    Check(Near(Px(R, 10, 10), 0, 0, 255, 255, 0), 'pattern without a size: fallback colour');
  finally
    R.Free;
  end;
  (* filters *)
  R := RenderSvg(SvgStr('<filter id="f" filterUnits="userSpaceOnUse" x="10" y="10" width="20" height="20">' +
    '<feFlood flood-color="#336699"/></filter><rect width="5" height="5" filter="url(#f)"/>', 40, 40), 40, 40);
  try
    Check(Near(Px(R, 10, 10), $33, $66, $99, 255, 1) and Near(Px(R, 29, 29), $33, $66, $99, 255, 1) and
      (Px(R, 9, 10).A = 0) and (Px(R, 30, 30).A = 0) and (Px(R, 2, 2).A = 0),
      'feFlood fills the filter region (linearRGB round trip)');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<filter id="f" x="-1" y="-1" width="3" height="3"><feOffset dx="7" dy="-3"/></filter>' +
    '<rect x="20" y="20" width="10" height="10" fill="lime" filter="url(#f)"/>', 60, 60), 60, 60);
  try
    Check(Near(Px(R, 27, 17), 0, 255, 0, 255, 0) and Near(Px(R, 36, 26), 0, 255, 0, 255, 0) and
      (Px(R, 26, 17).A = 0) and (Px(R, 37, 26).A = 0) and (Px(R, 30, 26).A = 255) and (Px(R, 30, 27).A = 0),
      'feOffset moves by whole pixels');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<filter id="f" x="-1" y="-1" width="3" height="3"><feGaussianBlur stdDeviation="3"/></filter>' +
    '<rect x="40" y="40" width="20" height="20" filter="url(#f)"/>', 100, 100), 100, 100);
  try
    Sum := 0;
    for I := 0 to 100 * 100 - 1 do Sum := Sum + R.Data[I].A;
    Check(Abs(Sum / 255 - 400) < 8, Format('blur keeps the coverage (%.1f)', [Sum / 255]));
    Check((Px(R, 50, 50).A > 200) and (Px(R, 40, 50).A > 100) and (Px(R, 40, 50).A < 160) and (Px(R, 33, 50).A < 20),
      'blur profile');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<filter id="f" color-interpolation-filters="sRGB"><feColorMatrix type="matrix" values="0 0 1 0 0 0 1 0 0 0 1 0 0 0 0 0 0 0 1 0"/></filter>' +
    '<rect width="20" height="20" fill="#c08040" filter="url(#f)"/>', 20, 20), 20, 20);
  try
    Check(Near(Px(R, 10, 10), $40, $80, $C0, 255, 1), 'feColorMatrix swaps channels (sRGB)');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<filter id="f" x="0" y="0" width="1" height="1" color-interpolation-filters="sRGB"><feFlood flood-color="#808080" result="a"/>' +
    '<feComposite in="SourceGraphic" in2="a" operator="arithmetic" k2="1" k3="1"/></filter>' +
    '<rect width="20" height="20" fill="#404040" filter="url(#f)"/>', 20, 20), 20, 20);
  try
    Check(Near(Px(R, 10, 10), $C0, $C0, $C0, 255, 1), 'feComposite arithmetic adds');
  finally
    R.Free;
  end;
  (* the property comes from the filter element, not the filtered element *)
  R := RenderSvg(SvgStr('<filter id="f" x="0" y="0" width="1" height="1"><feFlood flood-color="#808080" result="a"/>' +
    '<feComposite in="SourceGraphic" in2="a" operator="arithmetic" k2="1" k3="1"/></filter>' +
    '<rect width="20" height="20" fill="#404040" filter="url(#f)" color-interpolation-filters="sRGB"/>', 20, 20), 20, 20);
  try
    Check(Near(Px(R, 10, 10), 141, 141, 141, 255, 1), 'feComposite arithmetic in linearRGB');
  finally
    R.Free;
  end;
  R := RenderSvg(SvgStr('<rect width="20" height="20" fill="#0f0" filter="url(#nothing)"/>' +
    '<filter id="e"/><rect x="20" width="20" height="20" fill="#0f0" filter="url(#e)"/>', 40, 20), 40, 20);
  try
    Check(Near(Px(R, 10, 10), 0, 255, 0, 255, 0), 'missing filter: drawn unfiltered');
    Check(Px(R, 30, 10).A = 0, 'empty filter: nothing drawn');
  finally
    R.Free;
  end;
  SvgTextRenderer := nil;
end;

procedure TestCorpus;
var
  L: TStringList;
  I, W, H, MaxE, MaxE2, NOk, NTotal: Integer;
  Parts: TStringList;
  Name, Base: string;
  Ours, Ref, Ref2: TRaster;
  P, P2, Mean, Mean2, MinPsnr, SumPsnr: Double;
  T0: TDateTime;
  Ms: Int64;
begin
  WriteLn('-- corpus');
  (* text cases use a block font that matches FakeText *)
  SvgTextRenderer := FakeBlockText;
  if not HavePython then
  begin
    WriteLn('   python3 not found: corpus skipped');
    Exit;
  end;
  ForceDirectories(WorkDir + 'corpus');
  if Sh('python3 "' + ScriptPath + '" "' + WorkDir + 'corpus" >/dev/null') <> 0 then
  begin
    Check(False, 'corpus script failed (needs resvg-py and Pillow)');
    Exit;
  end;
  L := TStringList.Create;
  Parts := TStringList.Create;
  try
    L.LoadFromFile(WorkDir + 'corpus/manifest.txt');
    Parts.Delimiter := ' ';
    NOk := 0;
    NTotal := 0;
    SumPsnr := 0;
    for I := 0 to L.Count - 1 do
    begin
      if Trim(L[I]) = '' then Continue;
      Parts.DelimitedText := L[I];
      Name := Parts[0];
      W := StrToInt(Parts[1]);
      H := StrToInt(Parts[2]);
      MinPsnr := StrToFloat(Parts[3], DefaultFormatSettings);
      Base := WorkDir + 'corpus/' + Name;
      Ours := nil;
      Ref := nil;
      Ref2 := nil;
      try
        T0 := Now;
        try
          Ours := RenderSvg(ReadFileBytes(Base + '.svg'), W, H, WorkDir + 'corpus');
        except
          on E: Exception do
            WriteLn('   ', Name, ': ', E.ClassName, ': ', E.Message);
        end;
        Ms := MilliSecondsBetween(Now, T0);
        Ref := LoadPngFile(Base + '.resvg.png');
        Compare(Ours, Ref, P, MaxE, Mean);
        P2 := 0;
        MaxE2 := 0;
        Mean2 := 0;
        if FileExists(Base + '.rsvg.png') then
        begin
          Ref2 := LoadPngFile(Base + '.rsvg.png');
          Compare(Ours, Ref2, P2, MaxE2, Mean2);
        end;
        WriteLn(Format('   %-26s resvg PSNR %5.1f dB max %3d mean %5.2f | rsvg %5.1f dB max %3d mean %5.2f | %d ms',
          [Name, P, MaxE, Mean, P2, MaxE2, Mean2, Ms]));
        (* the reference renderers have gaps of their own (the resvg-py build
           used here has no rebeccapurple and drops absolute units), so a file
           passes when it matches either reference *)
        P := Max(P, P2);
        Inc(NTotal);
        SumPsnr := SumPsnr + Min(P, 60);
        if P >= MinPsnr then Inc(NOk);
        Check(P >= MinPsnr, Format('%s: PSNR %.1f < %.1f', [Name, P, MinPsnr]));
        (* save ours for inspection *)
        if Ours <> nil then
          WriteFileBytes(Base + '.ours.png', EncodePNG(Ours, 96, 6));
      finally
        Ours.Free;
        Ref.Free;
        Ref2.Free;
      end;
    end;
    if NTotal > 0 then
      WriteLn(Format('   corpus: %d / %d within threshold, mean PSNR %.1f dB', [NOk, NTotal, SumPsnr / NTotal]));
    Check(NTotal >= 30, 'corpus has 30+ files');
  finally
    Parts.Free;
    L.Free;
  end;
  (* svgz must give the same image as the plain file *)
  if FileExists(WorkDir + 'corpus/compressed.svgz') then
  begin
    Ours := RenderSvg(ReadFileBytes(WorkDir + 'corpus/compressed.svgz'), 200, 200);
    Ref := RenderSvg(ReadFileBytes(WorkDir + 'corpus/circle_ellipse.svg'), 200, 200);
    try
      Compare(Ours, Ref, P, MaxE, Mean);
      Check(MaxE = 0, 'svgz equals svg');
    finally
      Ours.Free;
      Ref.Free;
    end;
  end;
end;

procedure TestRegistry;
var
  Doc: TImgDocument;
  FN: string;
begin
  WriteLn('-- registry');
  Check(CanLoadExt('.svg') and CanLoadExt('.SVGZ') and CanSaveExt('.svg'), 'svg registered');
  Check(Pos('*.svg', LoadFilterString) > 0, 'svg in open filter');
  Check(Pos('*.svg', SaveFilterString) > 0, 'svg in save filter');
  FN := WorkDir + 'reg.svg';
  WriteFileBytes(FN, SvgStr('<rect width="30" height="20" fill="blue"/>', 30, 20));
  Doc := LoadImageFile(FN);
  try
    Check((Doc.Width = 30) and (Doc.Height = 20) and (Doc.Count = 1), 'LoadImageFile svg');
    Check(Doc[0].Raster.PixelPtr(10, 10)^.B = 255, 'svg pixels');
  finally
    Doc.Free;
  end;
  Doc := LoadImageFile(FN);
  try
    SaveImageFile(Doc, WorkDir + 'reg.svgz');
  finally
    Doc.Free;
  end;
  Check(Sh('gzip -t "' + WorkDir + 'reg.svgz"') = 0, 'svgz is valid gzip');
  Doc := LoadImageFile(WorkDir + 'reg.svgz');
  try
    Check((Doc.Width = 30) and (Doc.Height = 20) and (Doc[0].Raster.PixelPtr(10, 10)^.B = 255), 'svgz round trip');
  finally
    Doc.Free;
  end;
  Doc := LoadSvgScaled(SvgStr('<rect width="30" height="20" fill="blue"/>', 30, 20), 2.5);
  try
    Check((Doc.Width = 75) and (Doc.Height = 50) and (Doc.DPI = 240), 'scaled import');
  finally
    Doc.Free;
  end;
end;

procedure TestExport;
var
  Doc, Back: TImgDocument;
  O: TImgObject;
  X, Y, MaxE: Integer;
  FN: string;
  Opts: TSvgExportOptions;
  Comp, Ours, Ref: TRaster;
  P, Mean: Double;
  FS: TFileStream;
  Txt: string;
  B: TBytes;
begin
  WriteLn('-- export');
  Doc := TImgDocument.Create(120, 90, MakePixel(240, 240, 200));
  try
    for Y := 0 to 89 do
      for X := 0 to 119 do
        Doc[0].Raster.PixelPtr(X, Y)^ := MakePixel(X * 2, Y * 2, 100);
    O := TImgObject.Create('Red box', 40, 30);
    O.Raster.Clear(MakePixel(255, 0, 0, 200));
    O.Left := 10;
    O.Top := 15;
    O.Opacity := 128;
    Doc.AddObject(O);
    O := TImgObject.Create('Mul', 50, 50);
    O.Raster.Clear(MakePixel(0, 0, 255));
    O.Left := 60;
    O.Top := 30;
    O.BlendMode := bmMultiply;
    Doc.AddObject(O);
    O := TImgObject.Create('Hidden', 10, 10);
    O.Visible := False;
    Doc.AddObject(O);
    FN := WorkDir + 'export_objects.svg';
    FS := TFileStream.Create(FN, fmCreate);
    try
      SaveSvg(Doc, FS, DefaultSvgExportOptions);
    finally
      FS.Free;
    end;
    B := ReadFileBytes(FN);
    SetLength(Txt, Length(B));
    for X := 0 to Length(B) - 1 do Txt[X + 1] := Char(B[X]);
    Check(Pos('width="120" height="90" viewBox="0 0 120 90"', Txt) > 0, 'svg size and viewBox');
    Check(Pos('opacity="0.502"', Txt) > 0, 'object opacity');
    Check(Pos('mix-blend-mode:multiply', Txt) > 0, 'blend mode');
    Check(Pos('<image x="10" y="15" width="40" height="30"', Txt) > 0, 'object position');
    Check(Pos('Hidden', Txt) = 0, 'hidden object skipped');
    (* our importer: normal-mode objects compose exactly like the document
       (except the multiply object, which our renderer draws as normal) *)
    Comp := TRaster.Create(Doc.Width, Doc.Height);
    try
      Doc.Composite(Comp, False);
      if HaveRsvg then
      begin
        Sh('rsvg-convert -o "' + WorkDir + 'export_objects.rsvg.png" "' + FN + '"');
        Ref := LoadPngFile(WorkDir + 'export_objects.rsvg.png');
        try
          Compare(Comp, Ref, P, MaxE, Mean);
          WriteLn(Format('   objects export vs rsvg-convert: PSNR %.1f dB max %d', [P, MaxE]));
          Check(P > 40, 'rsvg-convert renders the exported objects like the document');
        finally
          Ref.Free;
        end;
      end;
      Opts.Flatten := True;
      FN := WorkDir + 'export_flat.svg';
      FS := TFileStream.Create(FN, fmCreate);
      try
        SaveSvg(Doc, FS, Opts);
      finally
        FS.Free;
      end;
      Ours := RenderSvg(ReadFileBytes(FN), Doc.Width, Doc.Height);
      try
        Compare(Comp, Ours, P, MaxE, Mean);
        Check(MaxE <= 1, 'flattened export re-imports exactly, max ' + IntToStr(MaxE));
      finally
        Ours.Free;
      end;
      if HaveRsvg then
      begin
        Sh('rsvg-convert -o "' + WorkDir + 'export_flat.rsvg.png" "' + FN + '"');
        Ref := LoadPngFile(WorkDir + 'export_flat.rsvg.png');
        try
          Compare(Comp, Ref, P, MaxE, Mean);
          Check(MaxE <= 1, 'flattened export in rsvg-convert, max ' + IntToStr(MaxE));
        finally
          Ref.Free;
        end;
      end;
    finally
      Comp.Free;
    end;
    (* registry save path: SaveImageFile writes the layered form *)
    SaveImageFile(Doc, WorkDir + 'export_reg.svg');
    Back := LoadImageFile(WorkDir + 'export_reg.svg');
    try
      Check((Back.Width = 120) and (Back.Height = 90), 'saved svg re-opens');
    finally
      Back.Free;
    end;
  finally
    Doc.Free;
  end;
end;

procedure TestFuzz;
var
  Files: TStringList;
  SR: TSearchRec;
  I, K, N, Bad, Runs, Pos0: Integer;
  B, M: TBytes;
  R: TRaster;
  T0: TDateTime;
  Ms, Slowest: Int64;
  W, H: Double;
begin
  WriteLn('-- fuzz');
  Files := TStringList.Create;
  try
    if FindFirst(WorkDir + 'corpus/*.svg', faAnyFile, SR) = 0 then
    begin
      repeat
        Files.Add(WorkDir + 'corpus/' + SR.Name);
      until FindNext(SR) <> 0;
      FindClose(SR);
    end;
    (* hand-made hostile inputs *)
    Files.Add('');
    Bad := 0;
    Runs := 0;
    Slowest := 0;
    for I := 0 to Files.Count - 1 do
    begin
      if Files[I] = '' then Continue;
      B := ReadFileBytes(Files[I]);
      for K := 0 to 29 do
      begin
        if K < 10 then
          M := Copy(B, 0, (Length(B) * K) div 10)
        else
        begin
          M := Copy(B, 0, Length(B));
          for N := 0 to 1 + Rnd(8) do
          begin
            if Length(M) = 0 then Break;
            Pos0 := Rnd(Length(M));
            case Rnd(4) of
              0: M[Pos0] := Rnd(256);
              1: M[Pos0] := Ord('<');
              2: M[Pos0] := Ord('"');
              3: M[Pos0] := Ord('-');
            end;
          end;
        end;
        Inc(Runs);
        T0 := Now;
        try
          if SvgIntrinsicSize(M, W, H) then
          begin
            R := RenderSvg(M, 64, 64);
            R.Free;
          end;
        except
          on E: EImgFormat do ;
          on E: Exception do
          begin
            Inc(Bad);
            WriteLn('   ', ExtractFileName(Files[I]), ' #', K, ': ', E.ClassName, ': ', E.Message);
          end;
        end;
        Ms := MilliSecondsBetween(Now, T0);
        if Ms > Slowest then Slowest := Ms;
      end;
    end;
    (* recursion and blow-up attempts *)
    B := SvgStr('<defs><g id="a"><use href="#b"/></g><g id="b"><use href="#a"/></g></defs><use href="#a"/>', 50, 50);
    try
      R := RenderSvg(B, 50, 50);
      R.Free;
      Check(True, 'use cycle');
    except
      on E: Exception do Check(False, 'use cycle: ' + E.Message);
    end;
    B := SvgStr('<defs><linearGradient id="a" href="#b"/><linearGradient id="b" href="#a"/></defs>' +
      '<rect width="50" height="50" fill="url(#a)"/>', 50, 50);
    try
      R := RenderSvg(B, 50, 50);
      R.Free;
      Check(True, 'gradient href cycle');
    except
      on E: Exception do Check(False, 'gradient cycle: ' + E.Message);
    end;
    B := SvgStr('<clipPath id="c" clip-path="url(#c)"><rect width="10" height="10"/></clipPath>' +
      '<rect width="50" height="50" clip-path="url(#c)"/>', 50, 50);
    try
      R := RenderSvg(B, 50, 50);
      R.Free;
      Check(True, 'clip self reference');
    except
      on E: Exception do Check(False, 'clip cycle: ' + E.Message);
    end;
    M := nil;
    SetLength(M, 0);
    B := StrBytes('<svg xmlns="http://www.w3.org/2000/svg" width="50" height="50">' +
      DupeString('<g>', 2000) + '<rect width="5" height="5"/>' + '</svg>');
    try
      R := RenderSvg(B, 50, 50);
      R.Free;
      Check(True, 'deep nesting');
    except
      on E: EImgFormat do Check(True, 'deep nesting rejected');
      on E: Exception do Check(False, 'deep nesting: ' + E.ClassName);
    end;
    WriteLn(Format('   %d runs over %d files, %d unexpected exceptions, slowest %d ms',
      [Runs, Files.Count - 1, Bad, Slowest]));
    Check(Bad = 0, 'fuzz: no unexpected exceptions');
    Check(Slowest < 5000, 'fuzz: no slow case');
  finally
    Files.Free;
  end;
end;

begin
  if ParamCount >= 1 then WorkDir := IncludeTrailingPathDelimiter(ParamStr(1))
  else WorkDir := IncludeTrailingPathDelimiter(GetCurrentDir) + 'svgtest' + PathDelim;
  ForceDirectories(WorkDir);
  if ParamCount >= 2 then ScriptPath := ParamStr(2)
  else
  begin
    ScriptPath := ExtractFilePath(ParamStr(0)) + 'TestSvg_corpus.py';
    if not FileExists(ScriptPath) then
      ScriptPath := ExtractFilePath(ParamStr(0)) + '../tests/TestSvg_corpus.py';
  end;
  HaveRsvg := ToolExists('rsvg-convert');
  HavePython := ToolExists('python3') and FileExists(ScriptPath);
  SvgJpegDecoder := FpcDecodeJpeg;
  try
    TestBasics;
    TestText;
    TestSvgPlus;
    TestCorpus;
    TestRegistry;
    TestExport;
    TestFuzz;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: unexpected ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestSvg: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then ExitCode := 1;
end.
