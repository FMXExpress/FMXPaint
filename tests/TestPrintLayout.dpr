program TestPrintLayout;

(*
  Console tests for ImgPrintLayout.
  Build/run:
    mkdir -p /tmp/fxt_print && fpc -Mdelphi -O2 -Cr -Fu../src -FU/tmp/fxt_print
      -FE/tmp/fxt_print TestPrintLayout.dpr && /tmp/fxt_print/TestPrintLayout
  Exit code 1 when any check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgPrintLayout;

var
  Failures: Integer = 0;
  Passes: Integer = 0;

procedure Check(Cond: Boolean; const Name: string; const Info: string = '');
begin
  if Cond then
  begin
    Inc(Passes);
    WriteLn('PASS  ', Name);
  end
  else
  begin
    Inc(Failures);
    if Info <> '' then WriteLn('FAIL  ', Name, '  (', Info, ')')
    else WriteLn('FAIL  ', Name);
  end;
end;

function Near(A, B: Double; Eps: Double = 0.01): Boolean;
begin
  Result := Abs(A - B) <= Eps;
end;

function F(V: Double): string;
begin
  Result := FloatToStrF(V, ffFixed, 12, 3);
end;

procedure TestPapers;
var
  W, H: Double;
  I: Integer;
begin
  Check(PaperCount >= 2, 'paper list');
  I := FindPaper('a4');
  Check(I >= 0, 'find A4');
  PaperSizeAt(I, W, H);
  Check(Near(W, 210) and Near(H, 297), 'A4 size');
  I := FindPaper('Letter');
  PaperSizeAt(I, W, H);
  Check(Near(W, 215.9) and Near(H, 279.4), 'Letter size');
  Check(FindPaper('nonsense') = -1, 'unknown paper');
  Check(Near(MMToUnits(25.4, puInch), 1), 'mm to inch');
  Check(Near(UnitsToMM(2, puInch), 50.8), 'inch to mm');
  Check(Near(UnitsToMM(7, puMM), 7), 'mm to mm');
  Check(Near(MMToDevice(25.4, 600), 600), 'mm to device');
end;

procedure TestFit;
var
  S: TPrintSettings;
  L: TPrintLayout;
  Src: TDblRect;
  Dst: TMMRect;
  ExpS: Double;
begin
  S := DefaultPrintSettings;   (* 10 mm margins, fit, centred *)
  L := ComputePrintLayout(S, 2000, 1000, 300, 210, 297);
  Check(Near(L.PageW, 210) and Near(L.PageH, 297), 'portrait page');
  Check(Near(L.Area.L, 10) and Near(L.Area.R, 200) and Near(L.Area.B, 287), 'area from margins');
  Check(Near(L.ImgWmm, 2000 / 300 * 25.4), 'image mm at doc dpi');
  ExpS := 190 / L.ImgWmm;
  Check(Near(L.Scale, ExpS, 1e-6), 'fit scale by width', F(L.Scale));
  Check(Near(L.Image.R - L.Image.L, 190), 'fit width fills area');
  Check(Near(L.Image.L, 0) and Near(L.Image.T, (277 - L.ImgHmm * ExpS) / 2), 'fit centred');
  Check(Near(L.EffDPI, 300 / ExpS, 1e-3), 'effective dpi', F(L.EffDPI));
  Check(L.PageCount = 1, 'one page');
  Check(not L.Clipped, 'fit not clipped');
  Check(TilePart(L, 0, 0, 2000, 1000, Src, Dst), 'single page part');
  Check(Near(Src.L, 0) and Near(Src.R, 2000) and Near(Src.T, 0) and Near(Src.B, 1000), 'whole source');
  Check(Near(Dst.L, 10) and Near(Dst.R, 200), 'dst within margins');
  Check(Near((Dst.T + Dst.B) / 2, 10 + 277 / 2), 'dst vertically centred');

  (* tall image fits by height *)
  L := ComputePrintLayout(S, 500, 3000, 72, 210, 297);
  Check(Near(L.Image.B - L.Image.T, 277), 'fit by height');

  (* landscape swaps the page *)
  S.Orientation := orLandscape;
  L := ComputePrintLayout(S, 2000, 1000, 300, 210, 297);
  Check(Near(L.PageW, 297) and Near(L.PageH, 210), 'landscape page');
  Check(Near(L.Image.R - L.Image.L, 277), 'landscape fit width', F(L.Image.R - L.Image.L));
  (* a landscape-reported printer page still yields portrait/landscape properly *)
  S.Orientation := orPortrait;
  L := ComputePrintLayout(S, 100, 100, 96, 297, 210);
  Check(Near(L.PageW, 210) and Near(L.PageH, 297), 'portrait from swapped input');
end;

procedure TestActualCustom;
var
  S: TPrintSettings;
  L: TPrintLayout;
  Src: TDblRect;
  Dst: TMMRect;
begin
  S := DefaultPrintSettings;
  S.ScaleMode := psActual;
  L := ComputePrintLayout(S, 600, 300, 300, 210, 297);
  Check(Near(L.Image.R - L.Image.L, 50.8) and Near(L.Image.B - L.Image.T, 25.4), 'actual size 2x1 in');
  Check(Near(L.EffDPI, 300), 'actual dpi');
  S.ScaleMode := psCustom;
  S.CustomPct := 50;
  L := ComputePrintLayout(S, 600, 300, 300, 210, 297);
  Check(Near(L.Image.R - L.Image.L, 25.4), 'custom 50%');
  Check(Near(L.EffDPI, 600), 'custom dpi doubles');
  (* zero DPI falls back to 96 *)
  S.ScaleMode := psActual;
  L := ComputePrintLayout(S, 96, 96, 0, 210, 297);
  Check(Near(L.Image.R - L.Image.L, 25.4), 'dpi 0 -> 96');
  (* offsets *)
  S.Centered := False;
  S.OffsetX := 15;
  S.OffsetY := 20;
  L := ComputePrintLayout(S, 600, 300, 300, 210, 297);
  Check(Near(L.Image.L, 15) and Near(L.Image.T, 20), 'offset placement');
  TilePart(L, 0, 0, 600, 300, Src, Dst);
  Check(Near(Dst.L, 25) and Near(Dst.T, 30), 'offset on page');
  (* too big: clipped to the area *)
  S.CustomPct := 1000;
  S.ScaleMode := psCustom;
  L := ComputePrintLayout(S, 600, 300, 300, 210, 297);
  Check(L.Clipped, 'oversize clipped flag');
  Check(TilePart(L, 0, 0, 600, 300, Src, Dst), 'oversize part');
  Check(Near(Dst.R, 200) and Near(Src.L, 0) and (Src.R < 600), 'oversize clipped at area',
    F(Dst.R) + ' ' + F(Src.R));
  Check(Near((Src.R - Src.L) / (Dst.R - Dst.L), 300 / 25.4 / 10, 1e-6), 'clip keeps scale');
end;

procedure TestPoster;
var
  S: TPrintSettings;
  L: TPrintLayout;
  Src, Src2: TDblRect;
  Dst, Dst2, W0, W1: TMMRect;
  C, R, Hits: Integer;
  SumArea: Double;
begin
  S := DefaultPrintSettings;
  S.Poster := True;
  S.TilesX := 3;
  S.TilesY := 2;
  S.OverlapMM := 10;
  L := ComputePrintLayout(S, 3000, 2000, 300, 210, 297);
  Check(L.PageCount = 6, 'poster page count');
  Check(Near(L.PosterW, 3 * 190 - 20) and Near(L.PosterH, 2 * 277 - 10), 'poster size');
  W0 := TileWindow(L, 0, 0);
  W1 := TileWindow(L, 1, 0);
  Check(Near(W0.R - W1.L, 10), 'tiles overlap by 10 mm');
  Check(Near(TileWindow(L, 2, 1).R, L.PosterW) and Near(TileWindow(L, 2, 1).B, L.PosterH),
    'last tile ends at poster edge');
  Check(Near(L.Image.R - L.Image.L, L.PosterW) or Near(L.Image.B - L.Image.T, L.PosterH), 'poster fit');
  (* every page gets a part; neighbouring parts share the overlap *)
  Hits := 0;
  SumArea := 0;
  for R := 0 to 1 do
    for C := 0 to 2 do
      if TilePart(L, C, R, 3000, 2000, Src, Dst) then
      begin
        Inc(Hits);
        SumArea := SumArea + (Src.R - Src.L) * (Src.B - Src.T);
        Check((Dst.L >= L.Area.L - 1e-6) and (Dst.R <= L.Area.R + 1e-6) and
          (Dst.T >= L.Area.T - 1e-6) and (Dst.B <= L.Area.B + 1e-6),
          Format('tile %d,%d inside area', [C, R]));
      end;
  Check(Hits = 6, 'all tiles have content', IntToStr(Hits));
  Check(SumArea > 3000.0 * 2000, 'tiles cover image with overlap');
  TilePart(L, 0, 0, 3000, 2000, Src, Dst);
  TilePart(L, 1, 0, 3000, 2000, Src2, Dst2);
  Check(Src2.L < Src.R, 'neighbour source overlaps');
  Check(Near(Src.L, 0) and Near(Src.T, 0), 'first tile starts at 0,0');
  TilePart(L, 2, 1, 3000, 2000, Src, Dst);
  Check(Near(Src.R, 3000) and Near(Src.B, 2000), 'last tile ends at image end');
  Check(Pos('6 pages', LayoutSummary(L, puMM)) > 0, 'summary mentions pages', LayoutSummary(L, puMM));

  (* small image in a big poster: corner tiles may be empty *)
  S.ScaleMode := psActual;
  L := ComputePrintLayout(S, 300, 300, 300, 210, 297);
  Hits := 0;
  for R := 0 to 1 do
    for C := 0 to 2 do
      if TilePart(L, C, R, 300, 300, Src, Dst) then Inc(Hits);
  Check((Hits >= 1) and (Hits < 6), 'small image touches few tiles', IntToStr(Hits));
end;

procedure TestCaptionMarks;
var
  S: TPrintSettings;
  L: TPrintLayout;
  M: TMMSegArray;
  CR: TMMRect;
begin
  S := DefaultPrintSettings;
  S.Caption := True;
  L := ComputePrintLayout(S, 1000, 1000, 100, 210, 297);
  Check(Near(L.CaptionBand, CaptionBandMM), 'caption band');
  Check(Near(L.Area.B, 287 - CaptionBandMM), 'caption shrinks area');
  CR := CaptionRect(L);
  Check(Near(CR.T, L.Area.B) and Near(CR.B, 287), 'caption rect');
  M := CropMarkSegs(MMRect(20, 30, 120, 80));
  Check(Length(M) = 8, 'eight crop marks');
  Check(Near(M[0].Y1, 30) and (M[0].X2 < 20), 'tl mark outside');
  Check(Near(M[7].X1, 120) and (M[7].Y1 > 80), 'br mark outside');
  (* huge margins are limited *)
  S.MarginL := 500;
  L := ComputePrintLayout(S, 10, 10, 96, 210, 297);
  Check(L.Area.R > L.Area.L, 'huge margin limited');
end;

begin
  TestPapers;
  TestFit;
  TestActualCustom;
  TestPoster;
  TestCaptionMarks;
  WriteLn(Format('%d passed, %d failed', [Passes, Failures]));
  if Failures > 0 then Halt(1);
end.
