unit FPTextRender;

(*
  FMXPaint - the glyph rasterizer for live text objects (ImgTextLayer),
  drawn with FireMonkey's canvas text output.

  Metrics are measured once per font (family, bold, italic) at 100 px and
  scaled: the baseline from where FMX puts the bottom of an "H", advances
  as width("x" + ch + "x") - width("xx"), so spaces and kerning-free
  advances come out right. Glyphs are drawn one by one at their layout
  positions in white on a transparent bitmap; the alpha is the coverage.

  Installed families come from the system (Windows: EnumFontFamiliesEx);
  where they cannot be listed every family counts as installed.

  text3: kerning comes from the font's own tables, read with GDI
  GetFontData ('GPOS', 'kern', 'cmap', 'head', text4: 'GDEF') and parsed
  by the engine (ImgOtKern: the GPOS 'kern' feature's lookups, else the
  kern table). text4: on macOS / iOS through Core Text, on Android and
  Linux from the font's file (FPFontFiles; not compiled here). Fonts whose tables cannot be read fall back to GDI's
  kern pairs (GetKerningPairsW, textplus). A whole cluster of a complex script (Devanagari, Thai,
  ...) is drawn and measured as one string, so FMX's text output
  (DirectWrite, Core Text) shapes it.

  text13: a base and its combining marks come composed where the font has
  the precomposed character; marks the font's GPOS positions come as
  glyphs of their own (ImgTextLayer), each drawn alone at its offset in
  DrawGlyphs like any glyph; a cluster the font does not position stays
  one string for FMX's text output.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  FMX.Types, FMX.Graphics,
  ImgCore, ImgTextLayer, FPFontFiles;

type
  TFmxTextRasterizer = class(TTxRasterizer)
  private
    FFamilies: TStringList;   (* sorted, case-insensitive; nil = unknown *)
    FFamiliesDone: Boolean;   (* start20: FFamilies is listed on first use *)
    FMetrics: TStringList;    (* key -> TMetricBox *)
    FAdv: TStringList;        (* key + char -> advance at 100 px (as Objects) *)
    FBmp: TBitmap;
    FKern: TStringList;       (* textplus: key -> TStringList of pairs *)
    function FontKey(const F: TTxFont): string;
    procedure EnsureFamilies; (* start20 *)
    procedure SetupFont(C: TCanvas; const F: TTxFont; Size: Single);
    function Measure(const F: TTxFont): TObject;
  public
    constructor Create;
    destructor Destroy; override;
    function HasFont(const Family: string): Boolean; override;
    procedure Metrics(const F: TTxFont; out Ascent, Descent: Single); override;
    function Advance(const F: TTxFont; const Ch: UnicodeString): Single; override;
    procedure DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster); override;
    function Kerning(const F: TTxFont; const Left, Right: UnicodeString): Single; override;
    function ShapesClusters: Boolean; override;
    function FontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean; override;
    (* installed families, sorted (empty when they cannot be listed) *)
    procedure ListFamilies(L: TStrings);
  end;

(* installs the FMX rasterizer as TextRasterizer (once) *)
procedure InstallTextRasterizer;
function FmxTextRasterizer: TFmxTextRasterizer;

implementation

{$IFDEF MSWINDOWS}
uses
  Winapi.Windows;
{$ENDIF}

const
  RefSize = 100;

type
  TMetricBox = class
    Ascent, Descent: Single;   (* at RefSize *)
  end;

  TAdvBox = class
    Adv: Single;
  end;

var
  GRasterizer: TFmxTextRasterizer = nil;

{$IFDEF MSWINDOWS}
(* textplus: the kern table pairs of the selected font *)
type
  TGdiKernPair = record
    wFirst, wSecond: Word;
    iKernAmount: Integer;
  end;
  PGdiKernPair = ^TGdiKernPair;

function GdiKerningPairs(DC: HDC; Count: DWORD; Pairs: PGdiKernPair): DWORD; stdcall;
  external gdi32 name 'GetKerningPairsW';
{$ENDIF}

{$IFDEF MSWINDOWS}
function EnumFamProc(const LogFont: TLogFont; const TextMetric: TTextMetric; FontType: DWORD;
  Data: LPARAM): Integer; stdcall;
var
  S: string;
begin
  S := LogFont.lfFaceName;
  if (S <> '') and (S[1] <> '@') then TStringList(Data).Add(S);
  Result := 1;
end;
{$ENDIF}

constructor TFmxTextRasterizer.Create;
begin
  inherited Create;
  FMetrics := TStringList.Create;
  FMetrics.Sorted := True;
  FMetrics.OwnsObjects := True;
  FAdv := TStringList.Create;
  FAdv.Sorted := True;
  FAdv.CaseSensitive := True;
  FAdv.OwnsObjects := True;
  FBmp := FMX.Graphics.TBitmap.Create(8, 8);
  FKern := TStringList.Create;
  FKern.Sorted := True;
  FKern.OwnsObjects := True;
  (* start20: the installed families are listed on first use (HasFont,
     ListFamilies), not when the main window is created *)
end;

(* ---- start20: lazy font family list ---- *)
procedure TFmxTextRasterizer.EnsureFamilies;
{$IFDEF MSWINDOWS}
var
  DC: HDC;
  LF: TLogFont;
  L: TStringList;
{$ENDIF}
begin
  if FFamiliesDone then Exit;
  TMonitor.Enter(Self);
  try
    if FFamiliesDone then Exit;
{$IFDEF MSWINDOWS}
    L := TStringList.Create;
    L.Sorted := True;
    L.Duplicates := dupIgnore;
    L.CaseSensitive := False;
    DC := GetDC(0);
    try
      FillChar(LF, SizeOf(LF), 0);
      LF.lfCharSet := DEFAULT_CHARSET;
      EnumFontFamiliesEx(DC, LF, @EnumFamProc, LPARAM(L), 0);
    finally
      ReleaseDC(0, DC);
    end;
    if L.Count = 0 then FreeAndNil(L);
    FFamilies := L;
{$ENDIF}
    FFamiliesDone := True;
  finally
    TMonitor.Exit(Self);
  end;
end;
(* ---- end start20 ---- *)

destructor TFmxTextRasterizer.Destroy;
begin
  FFamilies.Free;
  FMetrics.Free;
  FAdv.Free;
  FKern.Free;
  FBmp.Free;
  inherited;
end;

function TFmxTextRasterizer.HasFont(const Family: string): Boolean;
begin
  EnsureFamilies; (* start20 *)
  if FFamilies = nil then Exit(Family <> '');
  Result := FFamilies.IndexOf(Family) >= 0;
end;

procedure TFmxTextRasterizer.ListFamilies(L: TStrings);
begin
  L.Clear;
  EnsureFamilies; (* start20 *)
  if FFamilies <> nil then L.AddStrings(FFamilies);
end;

function TFmxTextRasterizer.FontKey(const F: TTxFont): string;
begin
  Result := LowerCase(F.Family) + '|' + IntToStr(Ord(F.Bold)) + IntToStr(Ord(F.Italic));
end;

procedure TFmxTextRasterizer.SetupFont(C: TCanvas; const F: TTxFont; Size: Single);
var
  St: TFontStyles;
begin
  St := [];
  if F.Bold then Include(St, TFontStyle.fsBold);
  if F.Italic then Include(St, TFontStyle.fsItalic);
  C.Font.Family := F.Family;
  C.Font.Size := Size;
  C.Font.Style := St;
end;

(* the baseline: draw "H" at the top of a bitmap and find its lowest ink *)
function TFmxTextRasterizer.Measure(const F: TTxFont): TObject;
var
  K, I, X, Y, Bottom: Integer;
  M: TMetricBox;
  Bmp: FMX.Graphics.TBitmap;
  Data: TBitmapData;
  H: Single;
begin
  K := FMetrics.IndexOf(FontKey(F));
  if K >= 0 then Exit(FMetrics.Objects[K]);
  M := TMetricBox.Create;
  Bmp := FMX.Graphics.TBitmap.Create(RefSize * 3, RefSize * 3);
  try
    SetupFont(Bmp.Canvas, F, RefSize);
    H := Bmp.Canvas.TextHeight('Hg');
    if H <= 0 then H := RefSize * 1.2;
    Bottom := -1;
    if Bmp.Canvas.BeginScene then
    try
      Bmp.Canvas.Clear(0);
      SetupFont(Bmp.Canvas, F, RefSize);
      Bmp.Canvas.Fill.Kind := TBrushKind.Solid;
      Bmp.Canvas.Fill.Color := TAlphaColors.White;
      Bmp.Canvas.FillText(RectF(RefSize * 0.5, 0, RefSize * 3, H + 2), 'H', False, 1, [],
        TTextAlign.Leading, TTextAlign.Leading);
    finally
      Bmp.Canvas.EndScene;
    end;
    if Bmp.Map(TMapAccess.Read, Data) then
    try
      for Y := Bmp.Height - 1 downto 0 do
      begin
        for X := 0 to Bmp.Width - 1 do
          if (Data.GetPixel(X, Y) shr 24) > 127 then
          begin
            Bottom := Y;
            Break;
          end;
        if Bottom >= 0 then Break;
      end;
    finally
      Bmp.Unmap(Data);
    end;
    if Bottom < 0 then M.Ascent := H * 0.8 else M.Ascent := Bottom + 1;
    M.Descent := Max(1, H - M.Ascent);
  finally
    Bmp.Free;
  end;
  I := FMetrics.AddObject(FontKey(F), M);
  Result := FMetrics.Objects[I];
end;

procedure TFmxTextRasterizer.Metrics(const F: TTxFont; out Ascent, Descent: Single);
var
  M: TMetricBox;
begin
  M := TMetricBox(Measure(F));
  Ascent := M.Ascent * F.Size / RefSize;
  Descent := M.Descent * F.Size / RefSize;
end;

function TFmxTextRasterizer.Advance(const F: TTxFont; const Ch: UnicodeString): Single;
var
  Key: string;
  K: Integer;
  B: TAdvBox;
begin
  if (Ch = #13) or (Ch = #10) or (Ch = TxLineBreak) or (Ch = '') then Exit(0);
  Key := FontKey(F) + '|' + Ch;
  K := FAdv.IndexOf(Key);
  if K < 0 then
  begin
    B := TAdvBox.Create;
    SetupFont(FBmp.Canvas, F, RefSize);
    B.Adv := Max(0, FBmp.Canvas.TextWidth('x' + Ch + 'x') - FBmp.Canvas.TextWidth('xx'));
    K := FAdv.AddObject(Key, B);
  end;
  Result := TAdvBox(FAdv.Objects[K]).Adv * F.Size / RefSize;
end;

procedure TFmxTextRasterizer.DrawGlyphs(const F: TTxFont; const G: TTxDrawGlyphs; Cov: TRaster);
var
  M: TMetricBox;
  Bmp: FMX.Graphics.TBitmap;
  Data: TBitmapData;
  I, X, Y, X0, Y0, X1, Y1, W, H: Integer;
  Asc, LineH, MinX, MinY, MaxX, MaxY: Single;
  A: Cardinal;
  P: PPixel;
begin
  if (Length(G) = 0) or (Cov.Width = 0) or (Cov.Height = 0) or (F.Size <= 0) then Exit;
  M := TMetricBox(Measure(F));
  Asc := M.Ascent * F.Size / RefSize;
  LineH := (M.Ascent + M.Descent) * F.Size / RefSize;
  (* the glyphs' area (with a margin for overhangs) *)
  MinX := G[0].X;
  MaxX := G[0].X + F.Size * 1.2 * (Length(G[0].Ch) - 1);
  MinY := G[0].Y;
  MaxY := G[0].Y;
  for I := 1 to High(G) do
  begin
    MinX := Min(MinX, G[I].X);
    (* textplus: a shaped cluster is several characters wide *)
    MaxX := Max(MaxX, G[I].X + F.Size * 1.2 * (Length(G[I].Ch) - 1));
    MinY := Min(MinY, G[I].Y);
    MaxY := Max(MaxY, G[I].Y);
  end;
  X0 := Max(0, Floor(MinX - F.Size));
  Y0 := Max(0, Floor(MinY - Asc - F.Size * 0.5));
  X1 := Min(Cov.Width, Ceil(MaxX + F.Size * 2));
  Y1 := Min(Cov.Height, Ceil(MaxY + LineH + F.Size * 0.5));
  W := X1 - X0;
  H := Y1 - Y0;
  if (W <= 0) or (H <= 0) then Exit;
  Bmp := FMX.Graphics.TBitmap.Create(W, H);
  try
    if Bmp.Canvas.BeginScene then
    try
      Bmp.Canvas.Clear(0);
      SetupFont(Bmp.Canvas, F, F.Size);
      Bmp.Canvas.Fill.Kind := TBrushKind.Solid;
      Bmp.Canvas.Fill.Color := TAlphaColors.White;
      for I := 0 to High(G) do
        if (G[I].Ch <> '') and (G[I].Ch <> ' ') and (G[I].Ch <> #13) and (G[I].Ch <> TxLineBreak) then
          Bmp.Canvas.FillText(RectF(G[I].X - X0, G[I].Y - Asc - Y0, G[I].X - X0 + F.Size * (4 + 1.2 * Length(G[I].Ch)),
            G[I].Y - Asc - Y0 + LineH + 2), G[I].Ch, False, 1, [], TTextAlign.Leading,
            TTextAlign.Leading);
    finally
      Bmp.Canvas.EndScene;
    end;
    if Bmp.Map(TMapAccess.Read, Data) then
    try
      for Y := 0 to H - 1 do
        for X := 0 to W - 1 do
        begin
          A := Data.GetPixel(X, Y) shr 24;
          if A = 0 then Continue;
          P := Cov.PixelPtr(X0 + X, Y0 + Y);
          if A > P^.A then P^.A := A;
        end;
    finally
      Bmp.Unmap(Data);
    end;
  finally
    Bmp.Free;
  end;
end;

(* textplus: the kern table's pairs of a font at RefSize, as "LR" keys
   (two UTF-16 units) with the amount in a TAdvBox; read once per font *)
function TFmxTextRasterizer.Kerning(const F: TTxFont; const Left, Right: UnicodeString): Single;
var
  K: Integer;
  L: TStringList;
  B: TAdvBox;
  B0: Single;
{$IFDEF MSWINDOWS}
  DC: HDC;
  LF: TLogFont;
  Fnt, Old: HFONT;
  N, I: Integer;
  Pairs: array of TGdiKernPair;
  S: string;
{$ENDIF}
begin
  (* text3: the font's GPOS / kern tables *)
  Result := inherited Kerning(F, Left, Right);
  if FontKerning(F, 'x', 'x', B0) then Exit;
  Result := 0;
  if (Length(Left) <> 1) or (Length(Right) <> 1) or (F.Size <= 0) then Exit;
  K := FKern.IndexOf(FontKey(F));
  if K < 0 then
  begin
    L := TStringList.Create;
    L.Sorted := True;
    L.CaseSensitive := True;
    L.Duplicates := dupIgnore;
    L.OwnsObjects := True;
{$IFDEF MSWINDOWS}
    FillChar(LF, SizeOf(LF), 0);
    LF.lfHeight := -RefSize;
    if F.Bold then LF.lfWeight := FW_BOLD else LF.lfWeight := FW_NORMAL;
    LF.lfItalic := Ord(F.Italic);
    LF.lfCharSet := DEFAULT_CHARSET;
    LF.lfOutPrecision := OUT_TT_PRECIS;
    LF.lfQuality := ANTIALIASED_QUALITY;
    S := Copy(F.Family, 1, LF_FACESIZE - 1);
    if S <> '' then Move(S[1], LF.lfFaceName[0], Length(S) * SizeOf(Char));
    Fnt := CreateFontIndirect(LF);
    if Fnt <> 0 then
    begin
      DC := CreateCompatibleDC(0);
      try
        Old := SelectObject(DC, Fnt);
        N := Integer(GdiKerningPairs(DC, 0, nil));
        if N > 0 then
        begin
          SetLength(Pairs, N);
          N := Integer(GdiKerningPairs(DC, DWORD(N), @Pairs[0]));
          for I := 0 to N - 1 do
            if Pairs[I].iKernAmount <> 0 then
            begin
              B := TAdvBox.Create;
              B.Adv := Pairs[I].iKernAmount;
              L.AddObject(WideChar(Pairs[I].wFirst) + WideChar(Pairs[I].wSecond), B);
            end;
        end;
        SelectObject(DC, Old);
      finally
        DeleteDC(DC);
        DeleteObject(Fnt);
      end;
    end;
{$ENDIF}
    K := FKern.AddObject(FontKey(F), L);
  end;
  L := TStringList(FKern.Objects[K]);
  if L.Count = 0 then Exit;
  K := L.IndexOf(Left + Right);
  if K >= 0 then Result := TAdvBox(L.Objects[K]).Adv * F.Size / RefSize;
end;

(* text3: a table of the font through GDI *)
function TFmxTextRasterizer.FontTable(const F: TTxFont; const Tag: string; out Data: TBytes): Boolean;
{$IFDEF MSWINDOWS}
var
  DC: HDC;
  LF: TLogFont;
  Fnt, Old: HFONT;
  S: string;
  T: DWORD;
  N: DWORD;
{$ENDIF}
begin
  SetLength(Data, 0);
  Result := False;
{$IFNDEF MSWINDOWS}
  (* text4: Core Text on macOS / iOS, the font's file elsewhere *)
  if HasPlatformFontTables then Result := PlatformFontTable(F, Tag, Data)
  else Result := inherited FontTable(F, Tag, Data);
{$ELSE}
  if Length(Tag) <> 4 then Exit;
  FillChar(LF, SizeOf(LF), 0);
  LF.lfHeight := -RefSize;
  if F.Bold then LF.lfWeight := FW_BOLD else LF.lfWeight := FW_NORMAL;
  LF.lfItalic := Ord(F.Italic);
  LF.lfCharSet := DEFAULT_CHARSET;
  LF.lfOutPrecision := OUT_TT_PRECIS;
  S := Copy(F.Family, 1, LF_FACESIZE - 1);
  if S <> '' then Move(S[1], LF.lfFaceName[0], Length(S) * SizeOf(Char));
  (* the tag as GetFontData wants it: the first character in the low byte *)
  T := DWORD(Ord(Tag[1])) or (DWORD(Ord(Tag[2])) shl 8) or (DWORD(Ord(Tag[3])) shl 16) or
    (DWORD(Ord(Tag[4])) shl 24);
  Fnt := CreateFontIndirect(LF);
  if Fnt = 0 then Exit;
  DC := CreateCompatibleDC(0);
  try
    Old := SelectObject(DC, Fnt);
    N := GetFontData(DC, T, 0, nil, 0);
    if (N <> GDI_ERROR) and (N > 0) then
    begin
      SetLength(Data, N);
      if GetFontData(DC, T, 0, @Data[0], N) = N then Result := True
      else SetLength(Data, 0);
    end;
    SelectObject(DC, Old);
  finally
    DeleteDC(DC);
    DeleteObject(Fnt);
  end;
{$ENDIF}
end;

function TFmxTextRasterizer.ShapesClusters: Boolean;
begin
  Result := True;
end;

function FmxTextRasterizer: TFmxTextRasterizer;
begin
  if GRasterizer = nil then GRasterizer := TFmxTextRasterizer.Create;
  Result := GRasterizer;
end;

procedure InstallTextRasterizer;
begin
  (* text4: where the tables come from font files *)
  InstallFontFileHook;
  TextRasterizer := FmxTextRasterizer;
end;

initialization

finalization
  if TextRasterizer = GRasterizer then TextRasterizer := nil;
  FreeAndNil(GRasterizer);
end.
