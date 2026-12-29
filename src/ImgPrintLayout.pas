unit ImgPrintLayout;

(*
  FMXPaint - print layout maths (pure Object Pascal, no UI).

  All page geometry is in millimetres. A "page" is the oriented sheet;
  the "area" is the part of each page inside the margins (minus a caption
  band when a caption is printed). In poster mode N x M pages are glued
  together into one big "poster" area; neighbouring pages share an overlap
  strip so they can be trimmed and pasted. Without poster mode the poster
  is simply the area of the single page.

  The image is placed in poster space (origin = top-left of the area of the
  first page). TilePart then tells, for each page, which source pixels go
  where on that page. Preview and real printing both use TilePart, so what
  the preview shows is what the printer gets.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math;

type
  TPrintOrient = (orPortrait, orLandscape);
  TPrintScale = (psFit, psActual, psCustom);
  TPrintUnit = (puMM, puInch);

  TPrintSettings = record
    PrinterName: string;     (* '' = system default printer *)
    PaperName: string;       (* '' = the printer's own paper (A4 when no printer) *)
    PaperW, PaperH: Double;  (* portrait paper size in mm, used when PaperName <> '' *)
    Orientation: TPrintOrient;
    MarginL, MarginT, MarginR, MarginB: Double;  (* mm *)
    ScaleMode: TPrintScale;
    CustomPct: Double;       (* percent of actual size *)
    Centered: Boolean;
    OffsetX, OffsetY: Double;  (* mm from the top-left of the area, when not centred *)
    Units: TPrintUnit;       (* display units only; values are stored in mm *)
    Copies: Integer;
    SelectionOnly: Boolean;
    Poster: Boolean;
    TilesX, TilesY: Integer;
    OverlapMM: Double;
    CropMarks: Boolean;
    Caption: Boolean;
  end;

  TMMRect = record
    L, T, R, B: Double;
  end;

  TDblRect = record
    L, T, R, B: Double;
  end;

  TMMSeg = record
    X1, Y1, X2, Y2: Double;
  end;
  TMMSegArray = array of TMMSeg;

  TPrintLayout = record
    PageW, PageH: Double;      (* oriented page size, mm *)
    Area: TMMRect;             (* printable area on every page, page coordinates *)
    CaptionBand: Double;       (* mm reserved below Area for the caption (0 = none) *)
    TilesX, TilesY: Integer;
    Overlap: Double;           (* effective overlap, mm *)
    PosterW, PosterH: Double;  (* size of the combined area in poster space *)
    Image: TMMRect;            (* image rectangle in poster space *)
    ImgWmm, ImgHmm: Double;    (* image size at 100 % (actual size at document DPI) *)
    Scale: Double;             (* 1.0 = actual size *)
    EffDPI: Double;            (* image pixels per printed inch *)
    PageCount: Integer;        (* pages per copy *)
    Clipped: Boolean;          (* part of the image falls outside the poster area *)
  end;

const
  MMPerInch = 25.4;
  CaptionBandMM = 8.0;
  CropMarkLen = 5.0;
  CropMarkGap = 1.5;

function DefaultPrintSettings: TPrintSettings;

(* built-in paper list (portrait sizes in mm) *)
function PaperCount: Integer;
function PaperNameAt(Index: Integer): string;
procedure PaperSizeAt(Index: Integer; out W, H: Double);
function FindPaper(const Name: string): Integer;   (* -1 when unknown *)

function MMRect(L, T, R, B: Double): TMMRect;
function MMToDevice(MM, DPI: Double): Double;
function MMToUnits(MM: Double; U: TPrintUnit): Double;
function UnitsToMM(V: Double; U: TPrintUnit): Double;
function UnitName(U: TPrintUnit): string;

(* PortraitW/H: the paper the layout is for (portrait, mm). *)
function ComputePrintLayout(const S: TPrintSettings; ImgW, ImgH, DocDPI: Integer;
  PortraitW, PortraitH: Double): TPrintLayout;

(* the part of poster space printed on page (Col, Row) *)
function TileWindow(const L: TPrintLayout; Col, Row: Integer): TMMRect;

(* For page (Col, Row): Src = source pixel rectangle (fractional, in image
   pixels), Dst = where it goes on that page (page mm). False when the
   image does not touch that page. *)
function TilePart(const L: TPrintLayout; Col, Row, ImgW, ImgH: Integer;
  out Src: TDblRect; out Dst: TMMRect): Boolean;

(* corner crop marks just outside R (8 segments) *)
function CropMarkSegs(const R: TMMRect): TMMSegArray;

(* where the caption text goes on a page (page mm) *)
function CaptionRect(const L: TPrintLayout): TMMRect;

(* short human readable summary *)
function LayoutSummary(const L: TPrintLayout; U: TPrintUnit): string;

implementation

type
  TPaperDef = record
    Name: string;
    W, H: Double;
  end;

const
  Papers: array[0..7] of TPaperDef = (
    (Name: 'A4'; W: 210; H: 297),
    (Name: 'Letter'; W: 215.9; H: 279.4),
    (Name: 'Legal'; W: 215.9; H: 355.6),
    (Name: 'A3'; W: 297; H: 420),
    (Name: 'A5'; W: 148; H: 210),
    (Name: 'Tabloid'; W: 279.4; H: 431.8),
    (Name: '10 x 15 cm photo'; W: 101.6; H: 152.4),
    (Name: '13 x 18 cm photo'; W: 127; H: 177.8));

function DefaultPrintSettings: TPrintSettings;
begin
  Result.PrinterName := '';
  Result.PaperName := '';
  Result.PaperW := 210;
  Result.PaperH := 297;
  Result.Orientation := orPortrait;
  Result.MarginL := 10;
  Result.MarginT := 10;
  Result.MarginR := 10;
  Result.MarginB := 10;
  Result.ScaleMode := psFit;
  Result.CustomPct := 100;
  Result.Centered := True;
  Result.OffsetX := 0;
  Result.OffsetY := 0;
  Result.Units := puMM;
  Result.Copies := 1;
  Result.SelectionOnly := False;
  Result.Poster := False;
  Result.TilesX := 2;
  Result.TilesY := 2;
  Result.OverlapMM := 10;
  Result.CropMarks := False;
  Result.Caption := False;
end;

function PaperCount: Integer;
begin
  Result := Length(Papers);
end;

function PaperNameAt(Index: Integer): string;
begin
  Result := Papers[Index].Name;
end;

procedure PaperSizeAt(Index: Integer; out W, H: Double);
begin
  W := Papers[Index].W;
  H := Papers[Index].H;
end;

function FindPaper(const Name: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Papers) do
    if SameText(Papers[I].Name, Name) then Exit(I);
  Result := -1;
end;

function MMRect(L, T, R, B: Double): TMMRect;
begin
  Result.L := L;
  Result.T := T;
  Result.R := R;
  Result.B := B;
end;

function MMToDevice(MM, DPI: Double): Double;
begin
  Result := MM / MMPerInch * DPI;
end;

function MMToUnits(MM: Double; U: TPrintUnit): Double;
begin
  if U = puInch then Result := MM / MMPerInch else Result := MM;
end;

function UnitsToMM(V: Double; U: TPrintUnit): Double;
begin
  if U = puInch then Result := V * MMPerInch else Result := V;
end;

function UnitName(U: TPrintUnit): string;
begin
  if U = puInch then Result := 'in' else Result := 'mm';
end;

function ComputePrintLayout(const S: TPrintSettings; ImgW, ImgH, DocDPI: Integer;
  PortraitW, PortraitH: Double): TPrintLayout;
var
  AW, AH, Dpi, Ov, FitS, MaxT: Double;
begin
  FillChar(Result, SizeOf(Result), 0);
  if PortraitW <= 0 then PortraitW := 210;
  if PortraitH <= 0 then PortraitH := 297;
  if S.Orientation = orLandscape then
  begin
    Result.PageW := Max(PortraitW, PortraitH);
    Result.PageH := Min(PortraitW, PortraitH);
  end
  else
  begin
    Result.PageW := Min(PortraitW, PortraitH);
    Result.PageH := Max(PortraitW, PortraitH);
  end;
  (* margins may not eat more than 90 % of the page *)
  Result.Area.L := EnsureRange(S.MarginL, 0, Result.PageW * 0.45);
  Result.Area.T := EnsureRange(S.MarginT, 0, Result.PageH * 0.45);
  Result.Area.R := Result.PageW - EnsureRange(S.MarginR, 0, Result.PageW * 0.45);
  Result.Area.B := Result.PageH - EnsureRange(S.MarginB, 0, Result.PageH * 0.45);
  if S.Caption then
  begin
    Result.CaptionBand := Min(CaptionBandMM, (Result.Area.B - Result.Area.T) * 0.3);
    Result.Area.B := Result.Area.B - Result.CaptionBand;
  end;
  AW := Result.Area.R - Result.Area.L;
  AH := Result.Area.B - Result.Area.T;

  if S.Poster then
  begin
    Result.TilesX := EnsureRange(S.TilesX, 1, 20);
    Result.TilesY := EnsureRange(S.TilesY, 1, 20);
    Ov := EnsureRange(S.OverlapMM, 0, Min(AW, AH) * 0.5);
  end
  else
  begin
    Result.TilesX := 1;
    Result.TilesY := 1;
    Ov := 0;
  end;
  Result.Overlap := Ov;
  Result.PosterW := Result.TilesX * AW - (Result.TilesX - 1) * Ov;
  Result.PosterH := Result.TilesY * AH - (Result.TilesY - 1) * Ov;
  Result.PageCount := Result.TilesX * Result.TilesY;

  Dpi := DocDPI;
  if Dpi <= 0 then Dpi := 96;
  ImgW := Max(1, ImgW);
  ImgH := Max(1, ImgH);
  Result.ImgWmm := ImgW / Dpi * MMPerInch;
  Result.ImgHmm := ImgH / Dpi * MMPerInch;

  FitS := Min(Result.PosterW / Result.ImgWmm, Result.PosterH / Result.ImgHmm);
  case S.ScaleMode of
    psFit: Result.Scale := FitS;
    psActual: Result.Scale := 1;
  else
    Result.Scale := EnsureRange(S.CustomPct, 1, 10000) / 100;
  end;
  Result.Image.L := 0;
  Result.Image.T := 0;
  Result.Image.R := Result.ImgWmm * Result.Scale;
  Result.Image.B := Result.ImgHmm * Result.Scale;
  if S.Centered or (S.ScaleMode = psFit) then
  begin
    Result.Image.L := (Result.PosterW - Result.Image.R) / 2;
    Result.Image.T := (Result.PosterH - Result.Image.B) / 2;
  end
  else
  begin
    Result.Image.L := S.OffsetX;
    Result.Image.T := S.OffsetY;
  end;
  Result.Image.R := Result.Image.R + Result.Image.L;
  Result.Image.B := Result.Image.B + Result.Image.T;
  Result.EffDPI := Dpi / Result.Scale;
  MaxT := 0.01;
  Result.Clipped := (Result.Image.L < -MaxT) or (Result.Image.T < -MaxT) or
    (Result.Image.R > Result.PosterW + MaxT) or (Result.Image.B > Result.PosterH + MaxT);
end;

function TileWindow(const L: TPrintLayout; Col, Row: Integer): TMMRect;
var
  AW, AH: Double;
begin
  AW := L.Area.R - L.Area.L;
  AH := L.Area.B - L.Area.T;
  Result.L := Col * (AW - L.Overlap);
  Result.T := Row * (AH - L.Overlap);
  Result.R := Result.L + AW;
  Result.B := Result.T + AH;
end;

function TilePart(const L: TPrintLayout; Col, Row, ImgW, ImgH: Integer;
  out Src: TDblRect; out Dst: TMMRect): Boolean;
var
  W, I: TMMRect;
  IW, IH: Double;
begin
  W := TileWindow(L, Col, Row);
  (* the poster area clips everything, also for a single page *)
  I.L := Max(Max(W.L, L.Image.L), 0);
  I.T := Max(Max(W.T, L.Image.T), 0);
  I.R := Min(Min(W.R, L.Image.R), L.PosterW);
  I.B := Min(Min(W.B, L.Image.B), L.PosterH);
  Result := (I.R - I.L > 1e-6) and (I.B - I.T > 1e-6);
  if not Result then
  begin
    FillChar(Src, SizeOf(Src), 0);
    FillChar(Dst, SizeOf(Dst), 0);
    Exit;
  end;
  IW := L.Image.R - L.Image.L;
  IH := L.Image.B - L.Image.T;
  Src.L := (I.L - L.Image.L) / IW * ImgW;
  Src.T := (I.T - L.Image.T) / IH * ImgH;
  Src.R := (I.R - L.Image.L) / IW * ImgW;
  Src.B := (I.B - L.Image.T) / IH * ImgH;
  Dst.L := L.Area.L + (I.L - W.L);
  Dst.T := L.Area.T + (I.T - W.T);
  Dst.R := L.Area.L + (I.R - W.L);
  Dst.B := L.Area.T + (I.B - W.T);
end;

function Seg(X1, Y1, X2, Y2: Double): TMMSeg;
begin
  Result.X1 := X1;
  Result.Y1 := Y1;
  Result.X2 := X2;
  Result.Y2 := Y2;
end;

function CropMarkSegs(const R: TMMRect): TMMSegArray;
const
  G = CropMarkGap;
  N = CropMarkLen;
begin
  Result := nil;
  SetLength(Result, 8);
  (* top-left *)
  Result[0] := Seg(R.L - G - N, R.T, R.L - G, R.T);
  Result[1] := Seg(R.L, R.T - G - N, R.L, R.T - G);
  (* top-right *)
  Result[2] := Seg(R.R + G, R.T, R.R + G + N, R.T);
  Result[3] := Seg(R.R, R.T - G - N, R.R, R.T - G);
  (* bottom-left *)
  Result[4] := Seg(R.L - G - N, R.B, R.L - G, R.B);
  Result[5] := Seg(R.L, R.B + G, R.L, R.B + G + N);
  (* bottom-right *)
  Result[6] := Seg(R.R + G, R.B, R.R + G + N, R.B);
  Result[7] := Seg(R.R, R.B + G, R.R, R.B + G + N);
end;

function CaptionRect(const L: TPrintLayout): TMMRect;
begin
  Result.L := L.Area.L;
  Result.R := L.Area.R;
  Result.T := L.Area.B;
  Result.B := L.Area.B + L.CaptionBand;
end;

function LayoutSummary(const L: TPrintLayout; U: TPrintUnit): string;
var
  FS: TFormatSettings;
  Fmt: string;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  if U = puInch then Fmt := '%.2f x %.2f %s' else Fmt := '%.0f x %.0f %s';
  Result := Format('Printed size ' + Fmt + ', %.0f %%, %.0f dpi',
    [MMToUnits(L.Image.R - L.Image.L, U), MMToUnits(L.Image.B - L.Image.T, U), UnitName(U),
     L.Scale * 100, L.EffDPI], FS);
  if L.PageCount > 1 then
    Result := Result + Format(', %d pages (%d x %d)', [L.PageCount, L.TilesX, L.TilesY]);
  if L.Clipped then Result := Result + ' - clipped';
end;

end.
