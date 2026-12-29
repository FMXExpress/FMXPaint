unit FPPrint;

(*
  FMXPaint - printing.

    File > Print Preview...   live preview of the page(s) with all options
    File > Print...  (Ctrl+P) prints at once with the last used settings,
                              or opens the preview when there are none yet
    File > Page Setup...      paper size, orientation, margins, units

  The page geometry comes from ImgPrintLayout (pure maths, unit-tested).
  The preview and the printer share RenderPageContent, so the preview
  shows exactly what goes to the printer. Printing goes through
  FMX.Printer: BeginDoc, Canvas.DrawBitmap in device pixels at the
  printer's ActiveDPI, NewPage per tile/copy, EndDoc.

  When no printer is installed (common under Wine) everything still works
  on a virtual A4/Letter sheet; only the Print button is disabled.

  Settings live in Host.SettingsDir/print.ini.
*)

{$IFDEF FPC}{$MODE DELPHI}{$ENDIF}

interface

uses
  {$IFDEF MSWINDOWS}Winapi.Windows, Winapi.WinSpool,{$ENDIF}
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.IniFiles, System.TypInfo,
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.StdCtrls, FMX.ListBox,
  FMX.Layouts, FMX.SpinBox, FMX.Objects, FMX.Dialogs, FMX.Printer, FMX.NumberBox,
  FMX.Edit, FMX.EditBox,
  ImgCore, ImgPrintLayout, FPBridge, FPPlugins;

(* flattened (over white) copy of the document, or of the selected part
   only (cropped to the mask bounds, unselected pixels faded to white) *)
function MakePrintSource(Doc: TImgDocument; SelectionOnly: Boolean): TRaster;

procedure LoadPrintSettings(Host: TFPHost; out S: TPrintSettings; out Ready: Boolean);
procedure SavePrintSettings(Host: TFPHost; const S: TPrintSettings; Ready: Boolean);

(* installed printer titles (empty when there is none or FMX.Printer fails) *)
function PrinterTitles: TStringList;

(* prints Doc with S; Msg describes the outcome *)
function PrintDocumentNow(Host: TFPHost; const S: TPrintSettings; out Msg: string): Boolean;

(* Page Setup dialog; True on OK *)
function DlgPageSetup(var S: TPrintSettings; HavePrinter: Boolean): Boolean;

(* Print Preview dialog; True when the user printed *)
function DlgPrintPreview(Host: TFPHost; var S: TPrintSettings): Boolean;

implementation

const
  PreviewMaxSide = 1600;
  PosterGapMM = 8;

type
  TPageXform = record
    OX, OY, SX, SY: Single;   (* device = O + mm * S *)
  end;

{ ---------------------------------------------------------------- helpers }

procedure Trace(const T: string);
var
  F: TextFile;
  FN: string;
begin
  FN := GetEnvironmentVariable('FPPRINT_TRACE');
  if FN = '' then Exit;
  AssignFile(F, FN);
  if FileExists(FN) then Append(F) else Rewrite(F);
  WriteLn(F, T);
  CloseFile(F);
end;

function InvFS: TFormatSettings;
begin
  Result := FormatSettings;
  Result.DecimalSeparator := '.';
  Result.ThousandSeparator := ',';
end;

function XPt(const X: TPageXform; MX, MY: Double): TPointF;
begin
  Result := PointF(X.OX + MX * X.SX, X.OY + MY * X.SY);
end;

function XRect(const X: TPageXform; const R: TMMRect): TRectF;
begin
  Result := RectF(X.OX + R.L * X.SX, X.OY + R.T * X.SY, X.OX + R.R * X.SX, X.OY + R.B * X.SY);
end;

function DocTitle(Doc: TImgDocument): string;
begin
  if (Doc <> nil) and (Doc.FileName <> '') then
    Result := ExtractFileName(Doc.FileName)
  else
    Result := 'Untitled';
end;

function MakePrintSource(Doc: TImgDocument; SelectionOnly: Boolean): TRaster;
var
  Comp, Flat: TRaster;
  R: TIntRect;
  X, Y: Integer;
  M: Byte;
  P: PPixel;
begin
  Comp := TRaster.Create(Doc.Width, Doc.Height);
  try
    Doc.Composite(Comp, False);
    Flat := FlattenOver(Comp, clWhitePx);
  finally
    Comp.Free;
  end;
  if SelectionOnly and Doc.HasSelection then
  begin
    R := IntersectIntRect(Doc.Mask.Bounds, Flat.BoundsRect);
    if not RectIsEmpty(R) then
    begin
      for Y := R.Top to R.Bottom - 1 do
      begin
        P := Flat.PixelPtr(R.Left, Y);
        for X := R.Left to R.Right - 1 do
        begin
          M := Doc.SelectionAt(X, Y);
          if M < 255 then
            P^ := LerpPixel(clWhitePx, P^, M);
          Inc(P);
        end;
      end;
      Flat.Crop(R);
    end;
  end;
  Result := Flat;
end;

{ ---------------------------------------------------------------- settings }

function SettingsFile(Host: TFPHost): string;
begin
  Result := IncludeTrailingPathDelimiter(Host.SettingsDir) + 'print.ini';
end;

function RdF(Ini: TIniFile; const Key: string; Def: Double): Double;
var
  T: string;
begin
  T := Ini.ReadString('Print', Key, '');
  if not TryStrToFloat(T, Result, InvFS) then Result := Def;
end;

procedure WrF(Ini: TIniFile; const Key: string; V: Double);
begin
  Ini.WriteString('Print', Key, FloatToStrF(V, ffGeneral, 8, 3, InvFS));
end;

procedure LoadPrintSettings(Host: TFPHost; out S: TPrintSettings; out Ready: Boolean);
var
  Ini: TIniFile;
  D: TPrintSettings;
begin
  D := DefaultPrintSettings;
  S := D;
  Ready := False;
  if not FileExists(SettingsFile(Host)) then Exit;
  Ini := TIniFile.Create(SettingsFile(Host));
  try
    Ready := Ini.ReadBool('Print', 'Ready', False);
    S.PrinterName := Ini.ReadString('Print', 'Printer', '');
    S.PaperName := Ini.ReadString('Print', 'Paper', '');
    S.PaperW := RdF(Ini, 'PaperW', D.PaperW);
    S.PaperH := RdF(Ini, 'PaperH', D.PaperH);
    S.Orientation := TPrintOrient(EnsureRange(Ini.ReadInteger('Print', 'Orientation', 0), 0, 1));
    S.MarginL := RdF(Ini, 'MarginL', D.MarginL);
    S.MarginT := RdF(Ini, 'MarginT', D.MarginT);
    S.MarginR := RdF(Ini, 'MarginR', D.MarginR);
    S.MarginB := RdF(Ini, 'MarginB', D.MarginB);
    S.ScaleMode := TPrintScale(EnsureRange(Ini.ReadInteger('Print', 'Scale', 0), 0, 2));
    S.CustomPct := RdF(Ini, 'CustomPct', D.CustomPct);
    S.Centered := Ini.ReadBool('Print', 'Centered', True);
    S.OffsetX := RdF(Ini, 'OffsetX', 0);
    S.OffsetY := RdF(Ini, 'OffsetY', 0);
    S.Units := TPrintUnit(EnsureRange(Ini.ReadInteger('Print', 'Units', 0), 0, 1));
    S.Copies := EnsureRange(Ini.ReadInteger('Print', 'Copies', 1), 1, 999);
    S.SelectionOnly := Ini.ReadBool('Print', 'SelectionOnly', False);
    S.Poster := Ini.ReadBool('Print', 'Poster', False);
    S.TilesX := EnsureRange(Ini.ReadInteger('Print', 'TilesX', 2), 1, 20);
    S.TilesY := EnsureRange(Ini.ReadInteger('Print', 'TilesY', 2), 1, 20);
    S.OverlapMM := RdF(Ini, 'Overlap', D.OverlapMM);
    S.CropMarks := Ini.ReadBool('Print', 'CropMarks', False);
    S.Caption := Ini.ReadBool('Print', 'Caption', False);
  finally
    Ini.Free;
  end;
end;

procedure SavePrintSettings(Host: TFPHost; const S: TPrintSettings; Ready: Boolean);
var
  Ini: TIniFile;
begin
  try
    Ini := TIniFile.Create(SettingsFile(Host));
    try
      Ini.WriteBool('Print', 'Ready', Ready);
      Ini.WriteString('Print', 'Printer', S.PrinterName);
      Ini.WriteString('Print', 'Paper', S.PaperName);
      WrF(Ini, 'PaperW', S.PaperW);
      WrF(Ini, 'PaperH', S.PaperH);
      Ini.WriteInteger('Print', 'Orientation', Ord(S.Orientation));
      WrF(Ini, 'MarginL', S.MarginL);
      WrF(Ini, 'MarginT', S.MarginT);
      WrF(Ini, 'MarginR', S.MarginR);
      WrF(Ini, 'MarginB', S.MarginB);
      Ini.WriteInteger('Print', 'Scale', Ord(S.ScaleMode));
      WrF(Ini, 'CustomPct', S.CustomPct);
      Ini.WriteBool('Print', 'Centered', S.Centered);
      WrF(Ini, 'OffsetX', S.OffsetX);
      WrF(Ini, 'OffsetY', S.OffsetY);
      Ini.WriteInteger('Print', 'Units', Ord(S.Units));
      Ini.WriteInteger('Print', 'Copies', S.Copies);
      Ini.WriteBool('Print', 'SelectionOnly', S.SelectionOnly);
      Ini.WriteBool('Print', 'Poster', S.Poster);
      Ini.WriteInteger('Print', 'TilesX', S.TilesX);
      Ini.WriteInteger('Print', 'TilesY', S.TilesY);
      WrF(Ini, 'Overlap', S.OverlapMM);
      Ini.WriteBool('Print', 'CropMarks', S.CropMarks);
      Ini.WriteBool('Print', 'Caption', S.Caption);
      Ini.UpdateFile;
    finally
      Ini.Free;
    end;
  except
    (* settings are a convenience; never fail a print because of them *)
  end;
end;

{ ---------------------------------------------------------------- printer access }

(* asks the spooler directly, so FMX.Printer is never touched on a system
   without printers (FMX raises EPrinter from odd places then) *)
function SpoolerHasPrinters: Boolean;
{$IFDEF MSWINDOWS}
var
  Needed, Returned: DWORD;
begin
  Needed := 0;
  Returned := 0;
  EnumPrinters(PRINTER_ENUM_LOCAL or PRINTER_ENUM_CONNECTIONS, nil, 4, nil, 0, Needed, Returned);
  Result := Needed > 0;
  Trace('spooler needs ' + IntToStr(Needed));
end;
{$ELSE}
begin
  Result := True;
end;
{$ENDIF}

function PrinterTitles: TStringList;
var
  I: Integer;
begin
  Result := TStringList.Create;
  if not SpoolerHasPrinters then Exit;
  try
    Trace('count ' + IntToStr(Printer.Count));
    for I := 0 to Printer.Count - 1 do
      Result.Add(Printer.Printers[I].Title);
  except
    on E: Exception do
    begin
      Trace('titles failed: ' + E.Message);
      Result.Clear;
    end;
  end;
end;

(* selects the printer by title ('' = keep the default); False when none *)
function SelectPrinter(const Name: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if not SpoolerHasPrinters then Exit;
  try
    if Printer.Count = 0 then Exit;
    if Name <> '' then
      for I := 0 to Printer.Count - 1 do
        if SameText(Printer.Printers[I].Title, Name) then
        begin
          Printer.ActivePrinter := Printer.Printers[I];
          Break;
        end;
    Result := Printer.ActivePrinter <> nil;
  except
    Result := False;
  end;
end;

(* page size of the active printer in mm (as the printer reports it in the
   current orientation) and its resolution *)
type
  (* physical sheet and printable area of the active printer, in mm, in the
     orientation that will be printed *)
  TPrinterGeom = record
    PhysW, PhysH: Double;
    OffX, OffY: Double;       (* printable origin inside the sheet *)
    PrintW, PrintH: Double;   (* printable area *)
    DpiX, DpiY: Integer;
  end;

function ActivePrinterTitle: string;
begin
  try
    Result := Printer.ActivePrinter.Title;
  except
    Result := '';
  end;
end;

(* FMX first: ActiveDPI and PageWidth/Height (printable area in device
   pixels). Some drivers (Wine's PostScript driver) report no ActiveDPI or
   page size before BeginDoc, so on Windows the spooler is asked directly
   with an information context, which also gives the physical sheet and the
   unprintable border. *)
function PrinterGeometry(Landscape: Boolean; out G: TPrinterGeom): Boolean;
var
  D: TPoint;
  T: Double;
{$IFDEF MSWINDOWS}
  DC: HDC;
  Name: string;
{$ENDIF}
begin
  FillChar(G, SizeOf(G), 0);
  Result := False;
{$IFDEF MSWINDOWS}
  Name := ActivePrinterTitle;
  if Name <> '' then
  begin
    DC := CreateIC('WINSPOOL', PChar(Name), nil, nil);
    if DC <> 0 then
    try
      G.DpiX := GetDeviceCaps(DC, LOGPIXELSX);
      G.DpiY := GetDeviceCaps(DC, LOGPIXELSY);
      if (G.DpiX > 0) and (G.DpiY > 0) then
      begin
        G.PhysW := GetDeviceCaps(DC, PHYSICALWIDTH) / G.DpiX * MMPerInch;
        G.PhysH := GetDeviceCaps(DC, PHYSICALHEIGHT) / G.DpiY * MMPerInch;
        G.OffX := GetDeviceCaps(DC, PHYSICALOFFSETX) / G.DpiX * MMPerInch;
        G.OffY := GetDeviceCaps(DC, PHYSICALOFFSETY) / G.DpiY * MMPerInch;
        G.PrintW := GetDeviceCaps(DC, HORZRES) / G.DpiX * MMPerInch;
        G.PrintH := GetDeviceCaps(DC, VERTRES) / G.DpiY * MMPerInch;
        if G.PhysW <= 0 then
        begin
          G.PhysW := G.PrintW;
          G.PhysH := G.PrintH;
        end;
        Result := (G.PrintW > 1) and (G.PrintH > 1);
      end;
    finally
      DeleteDC(DC);
    end;
    Trace(Format('IC %s: dpi %d x %d, sheet %.1f x %.1f, offset %.1f,%.1f, printable %.1f x %.1f',
      [Name, G.DpiX, G.DpiY, G.PhysW, G.PhysH, G.OffX, G.OffY, G.PrintW, G.PrintH]));
  end;
{$ENDIF}
  if not Result then
  try
    D := Printer.ActivePrinter.ActiveDPI;
    Trace(Format('FMX: dpi %d x %d, page %d x %d', [D.X, D.Y, Printer.PageWidth, Printer.PageHeight]));
    if (D.X > 0) and (D.Y > 0) then
    begin
      G.DpiX := D.X;
      G.DpiY := D.Y;
      G.PrintW := Printer.PageWidth / D.X * MMPerInch;
      G.PrintH := Printer.PageHeight / D.Y * MMPerInch;
      G.PhysW := G.PrintW;
      G.PhysH := G.PrintH;
      Result := (G.PrintW > 1) and (G.PrintH > 1);
    end;
  except
    on E: Exception do Trace('FMX geometry: ' + E.Message);
  end;
  if not Result then Exit;
  (* the information context is in the driver's default orientation *)
  if Landscape <> (G.PhysW > G.PhysH) then
  begin
    T := G.PhysW; G.PhysW := G.PhysH; G.PhysH := T;
    T := G.PrintW; G.PrintW := G.PrintH; G.PrintH := T;
    T := G.OffX; G.OffX := G.OffY; G.OffY := T;
  end;
end;

function PrinterPage(out WMM, HMM: Double; out DpiX, DpiY: Integer): Boolean;
var
  G: TPrinterGeom;
begin
  Result := PrinterGeometry(False, G);
  WMM := G.PhysW;
  HMM := G.PhysH;
  DpiX := G.DpiX;
  DpiY := G.DpiY;
end;

(* the paper the layout is computed for (portrait, mm) *)
procedure ResolvePaper(const S: TPrintSettings; HavePrinter: Boolean;
  out W, H: Double; out Desc: string);
var
  I, DX, DY: Integer;
begin
  I := FindPaper(S.PaperName);
  if I >= 0 then
  begin
    PaperSizeAt(I, W, H);
    Desc := PaperNameAt(I);
    Exit;
  end;
  if SameText(S.PaperName, 'Custom') then
  begin
    W := Max(20, S.PaperW);
    H := Max(20, S.PaperH);
    Desc := Format('Custom %.0f x %.0f mm', [W, H]);
    Exit;
  end;
  if HavePrinter and PrinterPage(W, H, DX, DY) then
  begin
    Desc := Format('Printer page %.0f x %.0f mm', [Min(W, H), Max(W, H)]);
    Exit;
  end;
  PaperSizeAt(0, W, H);
  Desc := 'A4 (no printer)';
end;

{ ---------------------------------------------------------------- rendering }

(* draws page (Col, Row) of layout L onto C. Bmp is the print source at any
   resolution (full for printing, reduced for the preview); ImgW/ImgH are
   the source dimensions the layout was computed for. *)
procedure RenderPageContent(C: TCanvas; const X: TPageXform; const L: TPrintLayout;
  const S: TPrintSettings; Col, Row: Integer; Bmp: TBitmap; ImgW, ImgH: Integer;
  const CaptionText: string; TextAsBitmap: Boolean);
var
  TP: TTextParams;
  TR, TF: TRaster;
  TB: TBitmap;
  K, TW, TH: Single;
  Src: TDblRect;
  Dst: TMMRect;
  BX, BY: Double;
  M: TMMSegArray;
  I: Integer;
  T: string;
  CR: TRectF;
begin
  if TilePart(L, Col, Row, ImgW, ImgH, Src, Dst) then
  begin
    BX := Bmp.Width / ImgW;
    BY := Bmp.Height / ImgH;
    C.DrawBitmap(Bmp, RectF(Src.L * BX, Src.T * BY, Src.R * BX, Src.B * BY),
      XRect(X, Dst), 1, False);
    if S.CropMarks then
    begin
      M := CropMarkSegs(Dst);
      C.Stroke.Kind := TBrushKind.Solid;
      C.Stroke.Color := TAlphaColors.Black;
      C.Stroke.Dash := TStrokeDash.Solid;
      C.Stroke.Thickness := Max(1, 0.2 * X.SX);
      for I := 0 to High(M) do
        C.DrawLine(XPt(X, M[I].X1, M[I].Y1), XPt(X, M[I].X2, M[I].Y2), 1);
    end;
  end;
  if S.Caption and (L.CaptionBand > 0) then
  begin
    T := CaptionText;
    if L.PageCount > 1 then
      T := Format('%s  -  page %d of %d (column %d, row %d)',
        [T, Row * L.TilesX + Col + 1, L.PageCount, Col + 1, Row + 1]);
    CR := XRect(X, CaptionRect(L));
    if TextAsBitmap then
    begin
      (* printer drivers differ in how they take antialiased text (Wine's
         PostScript driver turns it into solid blocks), so print the caption
         as an opaque bitmap rendered at device resolution *)
      TP.Text := T;
      TP.FontFamily := 'Arial';
      TP.FontSize := Max(4, 3.2 * X.SY);
      TP.Bold := False;
      TP.Italic := False;
      TP.Color := clBlackPx;
      TR := RenderTextToRaster(TP);
      TF := nil;
      TB := TBitmap.Create;
      try
        TF := FlattenOver(TR, clWhitePx);
        RasterToBitmap(TF, TB);
        K := Min(1, Min(CR.Width / TB.Width, CR.Height / TB.Height));
        TW := TB.Width * K;
        TH := TB.Height * K;
        C.DrawBitmap(TB, RectF(0, 0, TB.Width, TB.Height),
          RectF(CR.CenterPoint.X - TW / 2, CR.CenterPoint.Y - TH / 2,
                CR.CenterPoint.X + TW / 2, CR.CenterPoint.Y + TH / 2), 1, False);
      finally
        TB.Free;
        TF.Free;
        TR.Free;
      end;
      Exit;
    end;
    C.Font.Family := 'Arial';
    C.Font.Size := Max(4, 3.2 * X.SY);
    C.Font.Style := [];
    C.Fill.Kind := TBrushKind.Solid;
    C.Fill.Color := TAlphaColors.Black;
    C.FillText(CR, T, False, 1, [], TTextAlign.Center, TTextAlign.Center);
  end;
end;

{ ---------------------------------------------------------------- printing }

function PrintRaster(Src: TRaster; const S: TPrintSettings; DocDPI: Integer;
  const CaptionText: string; out Msg: string): Boolean;
var
  Bmp: TBitmap;
  L: TPrintLayout;
  PW, PH: Double;
  DX, DY, CopyNo, Row, Col, Pages: Integer;
  Desc: string;
  X: TPageXform;
  G: TPrinterGeom;
  First: Boolean;
begin
  Result := False;
  if not SelectPrinter(S.PrinterName) then
  begin
    Msg := 'No printer is installed.';
    Exit;
  end;
  try
    if S.Orientation = orLandscape then
      Printer.Orientation := TPrinterOrientation.poLandscape
    else
      Printer.Orientation := TPrinterOrientation.poPortrait;
    if not PrinterGeometry(S.Orientation = orLandscape, G) then
    begin
      Msg := 'The printer did not report its page size.';
      Exit;
    end;
    DX := G.DpiX;
    DY := G.DpiY;
    ResolvePaper(S, True, PW, PH, Desc);
    L := ComputePrintLayout(S, Src.Width, Src.Height, DocDPI, PW, PH);
    Bmp := TBitmap.Create;
    try
      RasterToBitmap(Src, Bmp);
      Printer.Title := 'FMXPaint - ' + CaptionText;
      Pages := 0;
      Trace(Format('print: page %.1f x %.1f mm, dpi %d x %d, %d x %d pages',
        [L.PageW, L.PageH, DX, DY, L.TilesX, L.TilesY]));
      Printer.BeginDoc;
      (* The FMX printer canvas works in device pixels and its origin is the
         printable origin of the sheet, not the paper corner. Derive the
         scale from the canvas page size once printing has started (the
         most reliable figure), falling back to the resolution. *)
      if (Printer.PageWidth > 0) and (G.PrintW > 1) then
      begin
        X.SX := Printer.PageWidth / G.PrintW;
        X.SY := Printer.PageHeight / G.PrintH;
      end
      else
      begin
        X.SX := DX / MMPerInch;
        X.SY := DY / MMPerInch;
      end;
      X.OX := -G.OffX * X.SX;
      X.OY := -G.OffY * X.SY;
      Trace(Format('print: BeginDoc ok, canvas %d x %d, scale %.3f x %.3f px/mm, origin %.1f,%.1f',
        [Printer.PageWidth, Printer.PageHeight, X.SX, X.SY, X.OX, X.OY]));
      try
        First := True;
        for CopyNo := 1 to Max(1, S.Copies) do
          for Row := 0 to L.TilesY - 1 do
            for Col := 0 to L.TilesX - 1 do
            begin
              if not First then Printer.NewPage;
              First := False;
              RenderPageContent(Printer.Canvas, X, L, S, Col, Row, Bmp,
                Src.Width, Src.Height, CaptionText, True);
              Inc(Pages);
            end;
        Printer.EndDoc;
        Trace('print: EndDoc ok, pages ' + IntToStr(Pages));
      except
        try
          Printer.Abort;
        except
        end;
        raise;
      end;
    finally
      Bmp.Free;
    end;
    Msg := Format('Printed %d page(s) on %s at %d x %d dpi (%s)',
      [Pages, Printer.ActivePrinter.Title, DX, DY, Desc]);
    Result := True;
  except
    on E: Exception do
      Msg := 'Printing failed: ' + E.Message;
  end;
end;

function PrintDocumentNow(Host: TFPHost; const S: TPrintSettings; out Msg: string): Boolean;
var
  Src: TRaster;
begin
  Result := False;
  Msg := '';
  if Host.Doc = nil then Exit;
  Src := MakePrintSource(Host.Doc, S.SelectionOnly);
  try
    Result := PrintRaster(Src, S, Host.Doc.DPI, DocTitle(Host.Doc), Msg);
  finally
    Src.Free;
  end;
end;

{ ---------------------------------------------------------------- dialog base }

type
  TPrintDlgBase = class(TForm)
  protected
    FBox: TFmxObject;
    function Lbl(const T: string; X, Y: Single; W: Single = 90): TLabel;
    function Spin(X, Y, W: Single; AMin, AMax, AValue: Double; Digits: Integer): TSpinBox;
    function Combo(X, Y, W: Single; const Items: array of string; Index: Integer): TComboBox;
    function Check(const T: string; X, Y: Single; Checked: Boolean; W: Single = 200): TCheckBox;
    function Btn(const T: string; X, Y, W: Single; R: TModalResult): TButton;
    function Group(const T: string; X, Y, W, H: Single): TGroupBox;
  end;

function TPrintDlgBase.Lbl(const T: string; X, Y: Single; W: Single): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := FBox;
  Result.SetBounds(X, Y + 2, W, 20);
  Result.Text := T;
end;

function TPrintDlgBase.Spin(X, Y, W: Single; AMin, AMax, AValue: Double; Digits: Integer): TSpinBox;
begin
  Result := TSpinBox.Create(Self);
  Result.Parent := FBox;
  Result.SetBounds(X, Y, W, 24);
  if Digits > 0 then
  begin
    try
      SetEnumProp(Result, 'ValueType', 'Float');  (* TNumValueType is not reachable by name on every Delphi *)
    except
      on E: Exception do Trace('ValueType: ' + E.Message);
    end;
    Result.DecimalDigits := Digits;
    Result.Increment := 1;
  end;
  Result.Min := AMin;
  Result.Max := AMax;
  Result.Value := AValue;
end;

function TPrintDlgBase.Combo(X, Y, W: Single; const Items: array of string; Index: Integer): TComboBox;
var
  I: Integer;
begin
  Result := TComboBox.Create(Self);
  Result.Parent := FBox;
  Result.SetBounds(X, Y, W, 24);
  for I := 0 to High(Items) do
    Result.Items.Add(Items[I]);
  if Result.Count > 0 then
    Result.ItemIndex := EnsureRange(Index, 0, Result.Count - 1);
end;

function TPrintDlgBase.Check(const T: string; X, Y: Single; Checked: Boolean; W: Single): TCheckBox;
begin
  Result := TCheckBox.Create(Self);
  Result.Parent := FBox;
  Result.SetBounds(X, Y, W, 22);
  Result.Text := T;
  Result.IsChecked := Checked;
end;

function TPrintDlgBase.Btn(const T: string; X, Y, W: Single; R: TModalResult): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := FBox;
  Result.SetBounds(X, Y, W, 28);
  Result.Text := T;
  Result.ModalResult := R;
end;

function TPrintDlgBase.Group(const T: string; X, Y, W, H: Single): TGroupBox;
begin
  Result := TGroupBox.Create(Self);
  Result.Parent := FBox;
  Result.SetBounds(X, Y, W, H);
  Result.Text := T;
end;

{ ---------------------------------------------------------------- page setup }

type
  TPageSetupForm = class(TPrintDlgBase)
  private
    FPaper, FOrient, FUnits: TComboBox;
    FW, FH, FML, FMT, FMR, FMB: TSpinBox;
    FUnit: TPrintUnit;
    FLblW, FLblH: TLabel;
    procedure PaperChange(Sender: TObject);
    procedure UnitsChange(Sender: TObject);
  public
    constructor CreateSetup(const S: TPrintSettings; HavePrinter: Boolean);
    procedure GetSettings(var S: TPrintSettings);
  end;

constructor TPageSetupForm.CreateSetup(const S: TPrintSettings; HavePrinter: Boolean);
var
  Items: array of string;
  I, Sel: Integer;
  OkB, CanB: TButton;
  Mx: Double;
begin
  inherited CreateNew(nil);
  Caption := 'Page Setup';
  Width := 400;
  Height := 380;
  Position := TFormPosition.ScreenCenter;
  BorderIcons := [TBorderIcon.biSystemMenu];
  FBox := Self;
  FUnit := S.Units;
  Mx := MMToUnits(2000, FUnit);

  SetLength(Items, PaperCount + 2);
  if HavePrinter then Items[0] := 'Printer''s paper' else Items[0] := 'Default (A4)';
  for I := 0 to PaperCount - 1 do
    Items[I + 1] := PaperNameAt(I);
  Items[PaperCount + 1] := 'Custom';
  Sel := 0;
  if FindPaper(S.PaperName) >= 0 then Sel := FindPaper(S.PaperName) + 1
  else if SameText(S.PaperName, 'Custom') then Sel := PaperCount + 1;

  Lbl('Paper size', 16, 16);
  FPaper := Combo(120, 16, 250, Items, Sel);
  FLblW := Lbl('Width', 16, 50);
  FW := Spin(120, 50, 100, 1, Mx, MMToUnits(S.PaperW, FUnit), 2);
  FLblH := Lbl('Height', 16, 80);
  FH := Spin(120, 80, 100, 1, Mx, MMToUnits(S.PaperH, FUnit), 2);
  Lbl('Orientation', 16, 116);
  FOrient := Combo(120, 116, 150, ['Portrait', 'Landscape'], Ord(S.Orientation));
  Lbl('Units', 16, 150);
  FUnits := Combo(120, 150, 150, ['Millimetres', 'Inches'], Ord(S.Units));

  Group('Margins', 16, 184, 360, 100);
  Lbl('Left', 30, 212, 50);
  FML := Spin(80, 210, 100, 0, Mx, MMToUnits(S.MarginL, FUnit), 2);
  Lbl('Right', 200, 212, 50);
  FMR := Spin(255, 210, 100, 0, Mx, MMToUnits(S.MarginR, FUnit), 2);
  Lbl('Top', 30, 246, 50);
  FMT := Spin(80, 244, 100, 0, Mx, MMToUnits(S.MarginT, FUnit), 2);
  Lbl('Bottom', 200, 246, 50);
  FMB := Spin(255, 244, 100, 0, Mx, MMToUnits(S.MarginB, FUnit), 2);

  OkB := Btn('OK', 190, 300, 88, mrOk);
  OkB.Default := True;
  CanB := Btn('Cancel', 288, 300, 88, mrCancel);
  CanB.Cancel := True;
  FPaper.OnChange := PaperChange;
  FUnits.OnChange := UnitsChange;
  PaperChange(nil);
end;

procedure TPageSetupForm.PaperChange(Sender: TObject);
var
  I: Integer;
  W, H: Double;
  Custom: Boolean;
begin
  I := FPaper.ItemIndex - 1;
  Custom := FPaper.ItemIndex = PaperCount + 1;
  if (I >= 0) and (I < PaperCount) then
  begin
    PaperSizeAt(I, W, H);
    FW.Value := MMToUnits(W, FUnit);
    FH.Value := MMToUnits(H, FUnit);
  end;
  FW.Enabled := Custom;
  FH.Enabled := Custom;
end;

procedure TPageSetupForm.UnitsChange(Sender: TObject);
var
  NewU: TPrintUnit;

  procedure Conv(B: TSpinBox);
  var
    MM: Double;
  begin
    MM := UnitsToMM(B.Value, FUnit);
    B.Max := MMToUnits(2000, NewU);
    B.Value := MMToUnits(MM, NewU);
  end;

begin
  NewU := TPrintUnit(Max(0, FUnits.ItemIndex));
  if NewU = FUnit then Exit;
  Conv(FW);
  Conv(FH);
  Conv(FML);
  Conv(FMT);
  Conv(FMR);
  Conv(FMB);
  FUnit := NewU;
end;

procedure TPageSetupForm.GetSettings(var S: TPrintSettings);
var
  I: Integer;
begin
  I := FPaper.ItemIndex;
  if I <= 0 then S.PaperName := ''
  else if I = PaperCount + 1 then S.PaperName := 'Custom'
  else S.PaperName := PaperNameAt(I - 1);
  S.PaperW := UnitsToMM(FW.Value, FUnit);
  S.PaperH := UnitsToMM(FH.Value, FUnit);
  S.Orientation := TPrintOrient(Max(0, FOrient.ItemIndex));
  S.Units := FUnit;
  S.MarginL := UnitsToMM(FML.Value, FUnit);
  S.MarginT := UnitsToMM(FMT.Value, FUnit);
  S.MarginR := UnitsToMM(FMR.Value, FUnit);
  S.MarginB := UnitsToMM(FMB.Value, FUnit);
end;

function DlgPageSetup(var S: TPrintSettings; HavePrinter: Boolean): Boolean;
var
  F: TPageSetupForm;
begin
  F := TPageSetupForm.CreateSetup(S, HavePrinter);
  try
    Result := F.ShowModal = mrOk;
    if Result then F.GetSettings(S);
  finally
    F.Free;
  end;
end;

{ ---------------------------------------------------------------- preview }

type
  TPrintPreviewForm = class(TPrintDlgBase)
  private
    FHost: TFPHost;
    FS: TPrintSettings;
    FUpdating: Boolean;
    FHavePrinter: Boolean;
    FPrinters: TStringList;
    FSrcWhole, FSrcSel: TRaster;      (* full resolution print sources *)
    FPvWhole, FPvSel: TBitmap;        (* reduced copies for the preview *)
    FLayout: TPrintLayout;
    FPaperDesc: string;
    FPaint: TPaintBox;
    FInfo: TLabel;
    FPrinterCombo, FOrient, FScale, FUnits, FArea: TComboBox;
    FPct, FOffX, FOffY, FCopies, FTX, FTY, FOverlap: TSpinBox;
    FCentre, FPoster, FCrop, FCaption: TCheckBox;
    FLblOffX, FLblOffY: TLabel;
    FPrintBtn: TButton;
    FPrinterNote: TLabel;
    procedure BuildUI;
    procedure LoadControls;
    procedure ReadControls;
    procedure UpdateEnables;
    procedure Recalc;
    procedure AnyChange(Sender: TObject);
    procedure UnitsChange(Sender: TObject);
    procedure PageSetupClick(Sender: TObject);
    procedure PrintClick(Sender: TObject);
    procedure PaintPreview(Sender: TObject; Canvas: TCanvas);
    function CurSrc: TRaster;
    function CurPv: TBitmap;
  public
    Printed: Boolean;
    constructor CreatePreview(AHost: TFPHost; const S: TPrintSettings);
    destructor Destroy; override;
    property Settings: TPrintSettings read FS;
  end;

constructor TPrintPreviewForm.CreatePreview(AHost: TFPHost; const S: TPrintSettings);
var
  R: TRaster;
begin
  inherited CreateNew(nil);
  FHost := AHost;
  FS := S;
  Trace('titles');
  FPrinters := PrinterTitles;
  FHavePrinter := FPrinters.Count > 0;
  Trace('printers: ' + IntToStr(FPrinters.Count));
  if FHavePrinter then SelectPrinter(FS.PrinterName);
  FSrcWhole := MakePrintSource(FHost.Doc, False);
  FPvWhole := TBitmap.Create;
  R := DownscaleRaster(FSrcWhole, PreviewMaxSide);
  try
    RasterToBitmap(R, FPvWhole);
  finally
    R.Free;
  end;
  if FHost.Doc.HasSelection then
  begin
    FSrcSel := MakePrintSource(FHost.Doc, True);
    FPvSel := TBitmap.Create;
    R := DownscaleRaster(FSrcSel, PreviewMaxSide);
    try
      RasterToBitmap(R, FPvSel);
    finally
      R.Free;
    end;
  end
  else
    FS.SelectionOnly := False;
  Trace('build');
  try
    BuildUI;
  except
    on E: Exception do
    begin
      Trace('BuildUI: ' + E.ClassName + ': ' + E.Message);
      raise;
    end;
  end;
  Trace('load');
  LoadControls;
  Trace('recalc');
  Recalc;
  Trace('created');
end;

destructor TPrintPreviewForm.Destroy;
begin
  FPrinters.Free;
  FSrcWhole.Free;
  FSrcSel.Free;
  FPvWhole.Free;
  FPvSel.Free;
  inherited;
end;

function TPrintPreviewForm.CurSrc: TRaster;
begin
  if FS.SelectionOnly and (FSrcSel <> nil) then Result := FSrcSel else Result := FSrcWhole;
end;

function TPrintPreviewForm.CurPv: TBitmap;
begin
  if FS.SelectionOnly and (FPvSel <> nil) then Result := FPvSel else Result := FPvWhole;
end;

procedure TPrintPreviewForm.BuildUI;
var
  Side: TVertScrollBox;
  Bottom, SideWrap, Btns: TLayout;
  Items: array of string;
  I: Integer;
  Y: Single;
  B: TButton;
const
  LX = 10;
  CX = 104;
  CW = 176;
begin
  Caption := 'Print Preview - ' + DocTitle(FHost.Doc);
  Width := 1120;
  Height := 800;
  Position := TFormPosition.ScreenCenter;

  SideWrap := TLayout.Create(Self);
  SideWrap.Parent := Self;
  SideWrap.Align := TAlignLayout.Right;
  SideWrap.Width := 304;
  Btns := TLayout.Create(Self);
  Btns.Parent := SideWrap;
  Btns.Align := TAlignLayout.Bottom;
  Btns.Height := 70;
  Side := TVertScrollBox.Create(Self);
  Side.Parent := SideWrap;
  Side.Align := TAlignLayout.Client;
  FBox := Side;

  Bottom := TLayout.Create(Self);
  Bottom.Parent := Self;
  Bottom.Align := TAlignLayout.Bottom;
  Bottom.Height := 30;
  FInfo := TLabel.Create(Self);
  FInfo.Parent := Bottom;
  FInfo.Align := TAlignLayout.Client;
  FInfo.Margins.Left := 10;
  FInfo.TextSettings.WordWrap := False;

  FPaint := TPaintBox.Create(Self);
  FPaint.Parent := Self;
  FPaint.Align := TAlignLayout.Client;
  FPaint.OnPaint := PaintPreview;

  Y := 10;
  Lbl('Printer', LX, Y);
  if FHavePrinter then
  begin
    SetLength(Items, FPrinters.Count);
    for I := 0 to FPrinters.Count - 1 do
      Items[I] := FPrinters[I];
  end
  else
  begin
    SetLength(Items, 1);
    Items[0] := '(no printer installed)';
  end;
  FPrinterCombo := Combo(CX, Y, CW, Items, 0);
  FPrinterCombo.Enabled := FHavePrinter;
  Y := Y + 30;
  FPrinterNote := Lbl('', LX, Y, 270);
  FPrinterNote.TextSettings.FontColor := TAlphaColors.Darkred;
  FPrinterNote.StyledSettings := FPrinterNote.StyledSettings - [TStyledSetting.FontColor];
  if FHavePrinter then FPrinterNote.Visible := False
  else
  begin
    FPrinterNote.Text := 'No printer: preview only, on a virtual sheet.';
    Y := Y + 22;
  end;
  B := Btn('Page Setup...', CX, Y, CW, mrNone);
  B.OnClick := PageSetupClick;
  Y := Y + 36;
  Lbl('Orientation', LX, Y);
  FOrient := Combo(CX, Y, CW, ['Portrait', 'Landscape'], 0);
  Y := Y + 30;
  Lbl('Units', LX, Y);
  FUnits := Combo(CX, Y, CW, ['Millimetres', 'Inches'], 0);
  Y := Y + 40;

  Group('Size', LX - 4, Y, 282, 92);
  Y := Y + 22;
  Lbl('Scaling', LX, Y);
  FScale := Combo(CX, Y, CW, ['Fit to page', 'Actual size (document dpi)', 'Custom %'], 0);
  Y := Y + 30;
  Lbl('Percent', LX, Y);
  FPct := Spin(CX, Y, 100, 1, 5000, 100, 1);
  Y := Y + 48;

  Group('Position', LX - 4, Y, 282, 120);
  Y := Y + 22;
  FCentre := Check('Centre on page', LX, Y, True);
  Y := Y + 28;
  FLblOffX := Lbl('Left (mm)', LX, Y);
  FOffX := Spin(CX, Y, 100, -2000, 2000, 0, 2);
  Y := Y + 30;
  FLblOffY := Lbl('Top (mm)', LX, Y);
  FOffY := Spin(CX, Y, 100, -2000, 2000, 0, 2);
  Y := Y + 46;

  Lbl('Print', LX, Y);
  FArea := Combo(CX, Y, CW, ['Whole image', 'Selection only'], 0);
  FArea.Enabled := FSrcSel <> nil;
  Y := Y + 30;
  Lbl('Copies', LX, Y);
  FCopies := Spin(CX, Y, 100, 1, 999, 1, 0);
  Y := Y + 40;

  Group('Poster', LX - 4, Y, 282, 142);
  Y := Y + 22;
  FPoster := Check('Tile across several pages', LX, Y, False, 260);
  Y := Y + 28;
  Lbl('Pages across', LX, Y);
  FTX := Spin(CX, Y, 100, 1, 20, 2, 0);
  Y := Y + 30;
  Lbl('Pages down', LX, Y);
  FTY := Spin(CX, Y, 100, 1, 20, 2, 0);
  Y := Y + 30;
  Lbl('Overlap (mm)', LX, Y);
  FOverlap := Spin(CX, Y, 100, 0, 100, 10, 1);
  Y := Y + 48;

  FCrop := Check('Crop marks', LX, Y, False);
  Y := Y + 26;
  FCaption := Check('Caption with file name', LX, Y, False, 260);
  Y := Y + 40;

  FBox := Btns;
  Y := 6;
  FPrintBtn := Btn('Print', CX - 94, Y, 130, mrNone);
  FPrintBtn.OnClick := PrintClick;
  FPrintBtn.Default := True;
  B := Btn('Close', CX + 46, Y, 130, mrCancel);
  B.Cancel := True;
  if not FHavePrinter then
  begin
    FPrintBtn.Enabled := False;
    FPrintBtn.Hint := 'No printer is installed. Add a printer in the system settings to print.';
    FPrintBtn.ShowHint := True;
    Lbl('Printing is off: no printer is installed.', LX, Y + 34, 270);
  end;

  FPrinterCombo.OnChange := AnyChange;
  FOrient.OnChange := AnyChange;
  FUnits.OnChange := UnitsChange;
  FScale.OnChange := AnyChange;
  FPct.OnChange := AnyChange;
  FCentre.OnChange := AnyChange;
  FOffX.OnChange := AnyChange;
  FOffY.OnChange := AnyChange;
  FArea.OnChange := AnyChange;
  FCopies.OnChange := AnyChange;
  FPoster.OnChange := AnyChange;
  FTX.OnChange := AnyChange;
  FTY.OnChange := AnyChange;
  FOverlap.OnChange := AnyChange;
  FCrop.OnChange := AnyChange;
  FCaption.OnChange := AnyChange;
end;

procedure TPrintPreviewForm.LoadControls;
var
  I: Integer;
begin
  FUpdating := True;
  try
    if FHavePrinter then
    begin
      I := FPrinters.IndexOf(FS.PrinterName);
      if I < 0 then
        try
          I := FPrinters.IndexOf(Printer.ActivePrinter.Title);
        except
          I := 0;
        end;
      FPrinterCombo.ItemIndex := Max(0, I);
    end;
    FOrient.ItemIndex := Ord(FS.Orientation);
    FUnits.ItemIndex := Ord(FS.Units);
    FScale.ItemIndex := Ord(FS.ScaleMode);
    FPct.Value := FS.CustomPct;
    FCentre.IsChecked := FS.Centered;
    FLblOffX.Text := 'Left (' + ImgPrintLayout.UnitName(FS.Units) + ')';
    FLblOffY.Text := 'Top (' + ImgPrintLayout.UnitName(FS.Units) + ')';
    FOffX.Min := MMToUnits(-2000, FS.Units);
    FOffX.Max := MMToUnits(2000, FS.Units);
    FOffY.Min := FOffX.Min;
    FOffY.Max := FOffX.Max;
    FOffX.Value := MMToUnits(FS.OffsetX, FS.Units);
    FOffY.Value := MMToUnits(FS.OffsetY, FS.Units);
    FArea.ItemIndex := Ord(FS.SelectionOnly);
    FCopies.Value := FS.Copies;
    FPoster.IsChecked := FS.Poster;
    FTX.Value := FS.TilesX;
    FTY.Value := FS.TilesY;
    FOverlap.Value := FS.OverlapMM;
    FCrop.IsChecked := FS.CropMarks;
    FCaption.IsChecked := FS.Caption;
  finally
    FUpdating := False;
  end;
  UpdateEnables;
end;

procedure TPrintPreviewForm.ReadControls;
begin
  if FHavePrinter and (FPrinterCombo.ItemIndex >= 0) then
    FS.PrinterName := FPrinters[FPrinterCombo.ItemIndex];
  FS.Orientation := TPrintOrient(Max(0, FOrient.ItemIndex));
  FS.ScaleMode := TPrintScale(Max(0, FScale.ItemIndex));
  FS.CustomPct := FPct.Value;
  FS.Centered := FCentre.IsChecked;
  FS.OffsetX := UnitsToMM(FOffX.Value, FS.Units);
  FS.OffsetY := UnitsToMM(FOffY.Value, FS.Units);
  FS.SelectionOnly := (FArea.ItemIndex = 1) and (FSrcSel <> nil);
  FS.Copies := Round(FCopies.Value);
  FS.Poster := FPoster.IsChecked;
  FS.TilesX := Round(FTX.Value);
  FS.TilesY := Round(FTY.Value);
  FS.OverlapMM := FOverlap.Value;
  FS.CropMarks := FCrop.IsChecked;
  FS.Caption := FCaption.IsChecked;
end;

procedure TPrintPreviewForm.UpdateEnables;
var
  Fixed: Boolean;
begin
  FPct.Enabled := FS.ScaleMode = psCustom;
  Fixed := FS.ScaleMode = psFit;
  FCentre.Enabled := not Fixed;
  FOffX.Enabled := (not Fixed) and (not FS.Centered);
  FOffY.Enabled := FOffX.Enabled;
  FTX.Enabled := FS.Poster;
  FTY.Enabled := FS.Poster;
  FOverlap.Enabled := FS.Poster;
end;

procedure TPrintPreviewForm.Recalc;
var
  PW, PH: Double;
  Src: TRaster;
begin
  if FHavePrinter then
  begin
    SelectPrinter(FS.PrinterName);
    try
      if FS.Orientation = orLandscape then
        Printer.Orientation := TPrinterOrientation.poLandscape
      else
        Printer.Orientation := TPrinterOrientation.poPortrait;
    except
    end;
  end;
  ResolvePaper(FS, FHavePrinter, PW, PH, FPaperDesc);
  Src := CurSrc;
  FLayout := ComputePrintLayout(FS, Src.Width, Src.Height, FHost.Doc.DPI, PW, PH);
  FInfo.Text := Format('%s  |  %s  |  source %d x %d px at %d dpi',
    [FPaperDesc, LayoutSummary(FLayout, FS.Units), Src.Width, Src.Height,
     Max(1, FHost.Doc.DPI)]);
  if FS.Copies > 1 then
    FInfo.Text := FInfo.Text + Format('  |  %d copies', [FS.Copies]);
  FPaint.Repaint;
end;

procedure TPrintPreviewForm.AnyChange(Sender: TObject);
begin
  if FUpdating then Exit;
  ReadControls;
  UpdateEnables;
  Recalc;
end;

procedure TPrintPreviewForm.UnitsChange(Sender: TObject);
begin
  if FUpdating then Exit;
  ReadControls;   (* offsets read in the old unit *)
  FS.Units := TPrintUnit(Max(0, FUnits.ItemIndex));
  LoadControls;
  Recalc;
end;

procedure TPrintPreviewForm.PageSetupClick(Sender: TObject);
begin
  ReadControls;
  if DlgPageSetup(FS, FHavePrinter) then
  begin
    LoadControls;
    Recalc;
  end;
end;

procedure TPrintPreviewForm.PrintClick(Sender: TObject);
var
  Msg: string;
  Ok: Boolean;
begin
  ReadControls;
  Ok := PrintRaster(CurSrc, FS, FHost.Doc.DPI, DocTitle(FHost.Doc), Msg);
  FHost.SetStatus(Msg);
  if Ok then
  begin
    Printed := True;
    ModalResult := mrOk;
  end
  else
    ShowMessage(Msg);
end;

procedure TPrintPreviewForm.PaintPreview(Sender: TObject; Canvas: TCanvas);
var
  W, H, TotW, TotH, Sc, OX0, OY0, Gap: Single;
  Row, Col: Integer;
  X: TPageXform;
  PageR, R: TRectF;
  L: TPrintLayout;
  Src: TRaster;
begin
  L := FLayout;
  W := FPaint.Width;
  H := FPaint.Height;
  Canvas.Fill.Kind := TBrushKind.Solid;
  Canvas.Fill.Color := $FF6E747C;
  Canvas.FillRect(RectF(0, 0, W, H), 0, 0, AllCorners, 1);
  if (L.PageW <= 0) or (L.PageH <= 0) then Exit;
  if L.PageCount > 1 then Gap := PosterGapMM else Gap := 0;
  TotW := L.TilesX * L.PageW + (L.TilesX - 1) * Gap;
  TotH := L.TilesY * L.PageH + (L.TilesY - 1) * Gap;
  Sc := Min((W - 40) / TotW, (H - 40) / TotH);
  if Sc <= 0 then Exit;
  OX0 := (W - TotW * Sc) / 2;
  OY0 := (H - TotH * Sc) / 2;
  Src := CurSrc;
  for Row := 0 to L.TilesY - 1 do
    for Col := 0 to L.TilesX - 1 do
    begin
      X.OX := OX0 + Col * (L.PageW + Gap) * Sc;
      X.OY := OY0 + Row * (L.PageH + Gap) * Sc;
      X.SX := Sc;
      X.SY := Sc;
      PageR := XRect(X, MMRect(0, 0, L.PageW, L.PageH));
      (* shadow + sheet *)
      R := PageR;
      R.Offset(4, 4);
      Canvas.Fill.Color := $60000000;
      Canvas.FillRect(R, 0, 0, AllCorners, 1);
      Canvas.Fill.Color := TAlphaColors.White;
      Canvas.FillRect(PageR, 0, 0, AllCorners, 1);
      RenderPageContent(Canvas, X, L, FS, Col, Row, CurPv, Src.Width, Src.Height,
        DocTitle(FHost.Doc), False);
      (* overlap strips shared with neighbours *)
      if L.Overlap > 0 then
      begin
        Canvas.Fill.Color := $50FFC000;
        if Col > 0 then
          Canvas.FillRect(XRect(X, MMRect(L.Area.L, L.Area.T, L.Area.L + L.Overlap, L.Area.B)),
            0, 0, AllCorners, 1);
        if Col < L.TilesX - 1 then
          Canvas.FillRect(XRect(X, MMRect(L.Area.R - L.Overlap, L.Area.T, L.Area.R, L.Area.B)),
            0, 0, AllCorners, 1);
        if Row > 0 then
          Canvas.FillRect(XRect(X, MMRect(L.Area.L, L.Area.T, L.Area.R, L.Area.T + L.Overlap)),
            0, 0, AllCorners, 1);
        if Row < L.TilesY - 1 then
          Canvas.FillRect(XRect(X, MMRect(L.Area.L, L.Area.B - L.Overlap, L.Area.R, L.Area.B)),
            0, 0, AllCorners, 1);
      end;
      (* margins (not printed) *)
      Canvas.Stroke.Kind := TBrushKind.Solid;
      Canvas.Stroke.Color := $FF6FA8DC;
      Canvas.Stroke.Thickness := 1;
      Canvas.Stroke.Dash := TStrokeDash.Dash;
      Canvas.DrawRect(XRect(X, MMRect(L.Area.L, L.Area.T, L.Area.R, L.Area.B + L.CaptionBand)),
        0, 0, AllCorners, 1);
      if L.Overlap > 0 then
      begin
        (* dashed overlap edges = where to trim *)
        Canvas.Stroke.Color := $FFE0A000;
        if Col > 0 then
          Canvas.DrawLine(XPt(X, L.Area.L + L.Overlap, L.Area.T), XPt(X, L.Area.L + L.Overlap, L.Area.B), 1);
        if Row > 0 then
          Canvas.DrawLine(XPt(X, L.Area.L, L.Area.T + L.Overlap), XPt(X, L.Area.R, L.Area.T + L.Overlap), 1);
      end;
      Canvas.Stroke.Dash := TStrokeDash.Solid;
      Canvas.Stroke.Color := $FF404040;
      Canvas.DrawRect(PageR, 0, 0, AllCorners, 1);
      if L.PageCount > 1 then
      begin
        Canvas.Font.Size := 11;
        Canvas.Fill.Color := $FF3060A0;
        Canvas.FillText(RectF(PageR.Left + 4, PageR.Top + 2, PageR.Right - 4, PageR.Top + 18),
          Format('%d', [Row * L.TilesX + Col + 1]), False, 1, [], TTextAlign.Trailing,
          TTextAlign.Leading);
      end;
    end;
end;

function DlgPrintPreview(Host: TFPHost; var S: TPrintSettings): Boolean;
var
  F: TPrintPreviewForm;
begin
  F := TPrintPreviewForm.CreatePreview(Host, S);
  try
    F.ShowModal;
    S := F.Settings;
    Result := F.Printed;
  finally
    F.Free;
  end;
end;

{ ---------------------------------------------------------------- commands }

procedure CmdPrintPreview(Host: TFPHost);
var
  S: TPrintSettings;
  Ready, Printed: Boolean;
begin
  if Host.Doc = nil then Exit;
  Trace('preview');
  LoadPrintSettings(Host, S, Ready);
  Trace('loaded');
  Printed := DlgPrintPreview(Host, S);
  SavePrintSettings(Host, S, Ready or Printed);
end;

procedure CmdPrint(Host: TFPHost);
var
  S: TPrintSettings;
  Ready: Boolean;
  Msg: string;
  Names: TStringList;
  HaveOne: Boolean;
begin
  if Host.Doc = nil then Exit;
  LoadPrintSettings(Host, S, Ready);
  Names := PrinterTitles;
  try
    HaveOne := Names.Count > 0;
  finally
    Names.Free;
  end;
  if Ready and HaveOne then
  begin
    if PrintDocumentNow(Host, S, Msg) then
      Host.SetStatus(Msg)
    else
    begin
      Host.SetStatus(Msg);
      ShowMessage(Msg);
    end;
  end
  else
    CmdPrintPreview(Host);
end;

procedure CmdPageSetup(Host: TFPHost);
var
  S: TPrintSettings;
  Ready: Boolean;
  Names: TStringList;
begin
  LoadPrintSettings(Host, S, Ready);
  Names := PrinterTitles;
  try
    if DlgPageSetup(S, Names.Count > 0) then
      SavePrintSettings(Host, S, Ready);
  finally
    Names.Free;
  end;
end;

initialization
  RegisterCommand('File', '', 'Print Preview...', 0, fnDoc, CmdPrintPreview);
  RegisterCommand('File', '', 'Print...', scCtrl or Ord('P'), fnDoc, CmdPrint);
  RegisterCommand('File', '', 'Page Setup...', 0, fnNone, CmdPageSetup);
end.
