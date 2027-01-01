unit FPMarkdown;

(*
  FMXPaint - a Markdown answer drawn in the Agent panel: TMdView lays out
  the blocks ImgMarkdown parses (headings, paragraphs with bold / italic /
  strike / code / links, nested bullet, numbered and task lists, block
  quotes, fenced code, GitHub tables, rules) and paints them itself.

  Adapted from PasClaw Studio's PasclawRichText.pas and its chat renderer
  in MasterDetail.pas (github.com/FMXExpress/PasClaw, MIT licence,
  Copyright (c) 2026 FMXExpress; licence text in src/ImgMarkdown.pas):
  a paragraph drawn from its inline spans, links in an accent colour and
  underlined by hand, a hand cursor and the address as hint over a link,
  a click opens it; NeededHeight(width) for the caller that sizes rows;
  the bullet per list depth; code blocks with a language tag and Copy.
  Changed for FMXPaint: the text is laid out word by word with the canvas
  (a TTextLayout's attribute ranges are dropped by FMX's GDI+ canvas, which
  FMXPaint uses under Wine, so bold and code would vanish there), markers
  and task boxes are drawn as shapes (no glyph the font may lack), tables
  size their columns from their text, code blocks do not wrap and scroll
  sideways (drag, or Shift + wheel), FMXPaint's chat colours.
*)

interface

uses
  System.SysUtils, System.Classes, System.Types, System.UITypes, System.Math,
  System.Generics.Collections,
  FMX.Types, FMX.Controls, FMX.Graphics, FMX.Platform,
  ImgMarkdown;

type
  TMdLinkEvent = procedure(Sender: TObject; const Url: string) of object;
  TMdContextEvent = procedure(Sender: TObject; const X, Y: Single) of object;

  TMdPiece = record
    R: TRectF;          (* the text's box *)
    Text: string;
    Font: Integer;      (* index into FFonts *)
    Color: TAlphaColor;
    Link: Integer;      (* index into FLinks, -1 = none *)
    Code: Boolean;      (* inline code: shaded *)
    Strike: Boolean;
  end;

  TMdPrimKind = (pkFill, pkFrame, pkLine, pkDisc, pkRing, pkSquare, pkBox, pkCheckBox);

  TMdPrim = record
    Kind: TMdPrimKind;
    R: TRectF;
    Color: TAlphaColor;
    Radius: Single;
  end;

  TMdCodeBox = record
    Box: TRectF;        (* the whole block, header included *)
    Body: TRectF;       (* where the lines are drawn *)
    Lines: TArray<string>;
    LineH: Single;
    ContentW: Single;
    ScrollX: Single;
    Lang: string;
    CopyR: TRectF;
    Source: string;
  end;

  TMdFontSpec = record
    Family: string;
    Size: Single;
    Style: TFontStyles;
  end;

  TMdView = class(TControl)
  private
    FSource: string;
    FBlocks: TMdBlocks;
    FLaidW: Single;
    FHeight: Single;
    FPieces: TList<TMdPiece>;
    FPrims: TList<TMdPrim>;
    FCodes: TArray<TMdCodeBox>;
    FLinks: TList<string>;
    FFonts: TList<TMdFontSpec>;
    FHoverLink: Integer;
    FHoverCopy: Integer;
    FCopied: Integer;
    FDragCode: Integer;
    FDragX, FDragScroll: Single;
    FDown: TPointF;
    FMouse: TPointF;
    FOnLink: TMdLinkEvent;
    FOnContext: TMdContextEvent;
    procedure Build(W: Single);
    function FontIndex(const Family: string; Size: Single; Style: TFontStyles): Integer;
    function Flow(const Spans: TMdSpans; X, Y, W, Size: Single; Bold: Boolean;
      Color: TAlphaColor; Align: TMdAlign): Single;
    procedure SpanWidths(const Spans: TMdSpans; Size: Single; Bold: Boolean;
      out Natural, Longest: Single);
    procedure AddPrim(Kind: TMdPrimKind; const R: TRectF; Color: TAlphaColor; Radius: Single = 0);
    function LinkAt(X, Y: Single): Integer;
    function CodeIndexAt(X, Y: Single): Integer;
    function CopyAt(X, Y: Single): Integer;
  protected
    procedure Paint; override;
    procedure Resize; override;
    procedure MouseMove(Shift: TShiftState; X, Y: Single); override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single); override;
    procedure MouseWheel(Shift: TShiftState; WheelDelta: Integer; var Handled: Boolean); override;
    procedure DoMouseLeave; override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    procedure SetMarkdown(const S: string);
    (* how tall the answer is at width W *)
    function NeededHeight(W: Single): Single;
    (* the code block at a point ('' = none), the answer as plain text *)
    function CodeAt(X, Y: Single): string;
    function PlainText: string;
    property Source: string read FSource;
    property OnLink: TMdLinkEvent read FOnLink write FOnLink;
    property OnContext: TMdContextEvent read FOnContext write FOnContext;
  end;

(* the system browser (or mail program) for an http(s) / mailto address *)
procedure MdOpenUrl(const Url: string);
procedure MdCopyText(const S: string);

implementation

uses
  {$IFDEF MSWINDOWS}Winapi.Windows, Winapi.ShellAPI,{$ENDIF}
  {$IFDEF POSIX}Posix.Stdlib,{$ENDIF}
  FMX.Clipboard;

const
  BodySize = 12;
  TextInk = $FF202020;
  HeadInk = $FF101418;
  MutedInk = $FF6A7078;
  LinkInk = $FF1A5FB4;
  CodeInk = $FF7A2E0E;
  CodeBack = $FFF0F2F5;
  CodeBorder = $FFD8DCE2;
  QuoteBar = $FFB9C6D8;
  QuoteInk = $FF4A5462;
  RuleInk = $FFD3D7DD;
  TableBorder = $FFCDD2D9;
  TableHead = $FFEDF1F6;
  IndentStep = 20;
  QuoteStep = 13;
  CellPad = 5;
  CodePad = 7;
  CodeHeadH = 18;
  HeadSizes: array[1..6] of Single = (18, 16, 14, 13, 12, 12);

var
  GWidths: TDictionary<string, Single> = nil;
  GBodyFamily: string = '';
  GCodeFamily: string = '';

(* ---------------------------------------------------------------------- *)
(* fonts and measuring                                                    *)
(* ---------------------------------------------------------------------- *)

{$IFDEF MSWINDOWS}
function EnumFontProc(var LogFont: TLogFont; var TextMetric: TTextMetric; FontType: Integer;
  Data: LPARAM): Integer; stdcall;
begin
  PBoolean(Data)^ := True;
  Result := 0;
end;

function FontInstalled(const Name: string): Boolean;
var
  DC: HDC;
  LF: TLogFont;
  Found: Boolean;
begin
  Found := False;
  DC := GetDC(0);
  try
    FillChar(LF, SizeOf(LF), 0);
    LF.lfCharSet := DEFAULT_CHARSET;
    StrPLCopy(PChar(@LF.lfFaceName[0]), Name, Length(LF.lfFaceName) - 1);
    EnumFontFamiliesEx(DC, LF, @EnumFontProc, LPARAM(@Found), 0);
  finally
    ReleaseDC(0, DC);
  end;
  Result := Found;
end;
{$ENDIF}

procedure InitFamilies;
var
  F: TFont;
  {$IFDEF MSWINDOWS}
  I: Integer;
  {$ENDIF}
const
  {$IFDEF MSWINDOWS}
  CodeFonts: array[0..5] of string = ('Consolas', 'Cascadia Mono', 'Courier New',
    'Liberation Mono', 'DejaVu Sans Mono', 'Lucida Console');
  (* when the default family is missing (Wine has no Segoe UI) the canvas
     falls back to a face without bold: take one that has it *)
  BodyFonts: array[0..3] of string = ('Tahoma', 'Liberation Sans', 'DejaVu Sans', 'Arial');
  {$ENDIF}
begin
  if GBodyFamily <> '' then Exit;
  F := TFont.Create;
  try
    GBodyFamily := F.Family;
  finally
    F.Free;
  end;
  {$IF DEFINED(MSWINDOWS)}
  if not FontInstalled(GBodyFamily) then
    for I := 0 to High(BodyFonts) do
      if FontInstalled(BodyFonts[I]) then
      begin
        GBodyFamily := BodyFonts[I];
        Break;
      end;
  GCodeFamily := 'Courier New';
  for I := 0 to High(CodeFonts) do
    if FontInstalled(CodeFonts[I]) then
    begin
      GCodeFamily := CodeFonts[I];
      Break;
    end;
  {$ELSEIF DEFINED(MACOS)}
  GCodeFamily := 'Menlo';
  {$ELSE}
  GCodeFamily := 'DejaVu Sans Mono';
  {$ENDIF}
end;

function SpecKey(const F: TMdFontSpec): string;
begin
  Result := F.Family + '|' + FloatToStr(F.Size) + '|' +
    IntToStr(Ord(TFontStyle.fsBold in F.Style)) + IntToStr(Ord(TFontStyle.fsItalic in F.Style));
end;

procedure UseFont(C: TCanvas; const F: TMdFontSpec);
begin
  if C.Font.Family <> F.Family then C.Font.Family := F.Family;
  if C.Font.Size <> F.Size then C.Font.Size := F.Size;
  if C.Font.Style <> F.Style then C.Font.Style := F.Style;
end;

function MeasureW(const F: TMdFontSpec; const S: string): Single;
var
  K: string;
  C: TCanvas;
begin
  if S = '' then Exit(0);
  if GWidths = nil then GWidths := TDictionary<string, Single>.Create;
  K := SpecKey(F) + #0 + S;
  if GWidths.TryGetValue(K, Result) then Exit;
  C := TCanvasManager.MeasureCanvas;
  UseFont(C, F);
  (* between two bars, less the bars: GDI+ pads every measured string (and
     makes a lone space far too wide), so words would drift apart *)
  Result := Max(0, C.TextWidth('|' + S + '|') - C.TextWidth('||'));
  if GWidths.Count > 50000 then GWidths.Clear;
  GWidths.Add(K, Result);
end;

function MeasureH(const F: TMdFontSpec): Single;
begin
  Result := Round(F.Size * 1.4);
  if GWidths = nil then GWidths := TDictionary<string, Single>.Create;
  if not GWidths.TryGetValue(SpecKey(F) + #1, Result) then
  begin
    UseFont(TCanvasManager.MeasureCanvas, F);
    Result := Max(F.Size * 1.2, TCanvasManager.MeasureCanvas.TextHeight('Ag'));
    GWidths.Add(SpecKey(F) + #1, Result);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* opening links, copying                                                 *)
(* ---------------------------------------------------------------------- *)

procedure MdOpenUrl(const Url: string);
{$IFDEF POSIX}
var
  Cmd: string;
{$ENDIF}
begin
  if not MdLinkAllowed(Url) then Exit;
  {$IFDEF MSWINDOWS}
  ShellExecute(0, 'open', PChar(Url), nil, nil, SW_SHOWNORMAL);
  {$ENDIF}
  {$IFDEF POSIX}
  (* MdLinkAllowed has refused spaces, quotes and < > \ `; a ' is escaped *)
  Cmd := StringReplace(Url, '''', '%27', [rfReplaceAll]);
  {$IFDEF MACOS}
  Cmd := 'open ''' + Cmd + '''';
  {$ELSE}
  Cmd := 'xdg-open ''' + Cmd + ''' >/dev/null 2>&1 &';
  {$ENDIF}
  _system(PAnsiChar(AnsiString(Cmd)));
  {$ENDIF}
end;

procedure MdCopyText(const S: string);
var
  Svc: IFMXClipboardService;
begin
  if TPlatformServices.Current.SupportsPlatformService(IFMXClipboardService, Svc) then
    Svc.SetClipboard(S);
end;

(* ---------------------------------------------------------------------- *)
(* TMdView                                                                *)
(* ---------------------------------------------------------------------- *)

constructor TMdView.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  InitFamilies;
  FPieces := TList<TMdPiece>.Create;
  FPrims := TList<TMdPrim>.Create;
  FLinks := TList<string>.Create;
  FFonts := TList<TMdFontSpec>.Create;
  FLaidW := -1;
  FHoverLink := -1;
  FHoverCopy := -1;
  FCopied := -1;
  FDragCode := -1;
  HitTest := True;
  ClipChildren := True;
end;

destructor TMdView.Destroy;
begin
  FPieces.Free;
  FPrims.Free;
  FLinks.Free;
  FFonts.Free;
  inherited;
end;

procedure TMdView.SetMarkdown(const S: string);
begin
  FSource := S;
  FBlocks := MdParse(S);
  FLaidW := -1;
  Repaint;
end;

function TMdView.PlainText: string;
begin
  Result := MdPlainText(FBlocks);
end;

function TMdView.NeededHeight(W: Single): Single;
begin
  Build(W);
  Result := FHeight;
end;

procedure TMdView.Resize;
begin
  inherited;
  if Abs(Width - FLaidW) > 0.5 then FLaidW := -1;
end;

function TMdView.FontIndex(const Family: string; Size: Single; Style: TFontStyles): Integer;
var
  I: Integer;
  F: TMdFontSpec;
begin
  for I := 0 to FFonts.Count - 1 do
    if (FFonts[I].Family = Family) and (FFonts[I].Size = Size) and (FFonts[I].Style = Style) then
      Exit(I);
  F.Family := Family;
  F.Size := Size;
  F.Style := Style;
  Result := FFonts.Add(F);
end;

procedure TMdView.AddPrim(Kind: TMdPrimKind; const R: TRectF; Color: TAlphaColor; Radius: Single);
var
  P: TMdPrim;
begin
  P.Kind := Kind;
  P.R := R;
  P.Color := Color;
  P.Radius := Radius;
  FPrims.Add(P);
end;

type
  (* one run of text that does not break: a word, a space or a line end *)
  TAtom = record
    Text: string;
    Font: Integer;
    Color: TAlphaColor;
    Link: Integer;
    Code, Strike: Boolean;
    Kind: Integer;      (* 0 word part, 1 space, 2 line end *)
    W: Single;
  end;

function IsLowSurrogate(C: Char): Boolean; inline;
begin
  Result := (Ord(C) >= $DC00) and (Ord(C) <= $DFFF);
end;

(* Spans laid out from (X, Y) in width W; returns the height used. *)
function TMdView.Flow(const Spans: TMdSpans; X, Y, W, Size: Single; Bold: Boolean;
  Color: TAlphaColor; Align: TMdAlign): Single;
var
  Atoms: TList<TAtom>;
  Line: TList<TMdPiece>;
  LineX, LineTop, BaseH: Single;
  I, J, K, Start: Integer;
  GroupW: Single;

  procedure AddAtom(const T: string; F: Integer; C: TAlphaColor; L: Integer; Cd, St: Boolean; Kd: Integer);
  var
    A: TAtom;
  begin
    A.Text := T;
    A.Font := F;
    A.Color := C;
    A.Link := L;
    A.Code := Cd;
    A.Strike := St;
    A.Kind := Kd;
    if Kd = 2 then A.W := 0 else A.W := MeasureW(FFonts[F], T);
    Atoms.Add(A);
  end;

  procedure EndLine;
  var
    N: Integer;
    P: TMdPiece;
    Shift, Used, H: Single;
  begin
    H := BaseH;
    for N := 0 to Line.Count - 1 do H := Max(H, Line[N].R.Height);
    Used := LineX - X;
    Shift := 0;
    if Align = maCenter then Shift := Max(0, (W - Used) / 2)
    else if Align = maRight then Shift := Max(0, W - Used);
    for N := 0 to Line.Count - 1 do
    begin
      P := Line[N];
      (* bottoms together: the fonts' baselines come out close enough *)
      P.R.Offset(Shift, LineTop + H - P.R.Bottom);
      FPieces.Add(P);
    end;
    Line.Clear;
    LineTop := LineTop + H;
    LineX := X;
  end;

  procedure Place(const A: TAtom; const T: string; TW: Single);
  var
    P: TMdPiece;
  begin
    P.R := RectF(LineX, 0, LineX + TW, MeasureH(FFonts[A.Font]));
    P.Text := T;
    P.Font := A.Font;
    P.Color := A.Color;
    P.Link := A.Link;
    P.Code := A.Code;
    P.Strike := A.Strike;
    Line.Add(P);
    LineX := LineX + TW;
  end;

  (* a word wider than the whole line: character by character *)
  procedure PlaceBroken(const A: TAtom);
  var
    P0, P1: Integer;
    T: string;
    TW: Single;
  begin
    P0 := 1;
    while P0 <= Length(A.Text) do
    begin
      P1 := P0;
      while P1 <= Length(A.Text) do
      begin
        T := Copy(A.Text, P0, P1 - P0 + 1);
        if (LineX + MeasureW(FFonts[A.Font], T) > X + W) and (P1 > P0) then Break;
        Inc(P1);
        while (P1 <= Length(A.Text)) and IsLowSurrogate(A.Text[P1]) do Inc(P1);
      end;
      T := Copy(A.Text, P0, P1 - P0);
      TW := MeasureW(FFonts[A.Font], T);
      if (LineX + TW > X + W) and (LineX > X) then
      begin
        EndLine;
        Continue;
      end;
      Place(A, T, TW);
      P0 := P1;
      if P0 <= Length(A.Text) then EndLine;
    end;
  end;

var
  Sp: TMdSpan;
  St: TFontStyles;
  F, L: Integer;
  C: TAlphaColor;
  T, Piece: string;
  P: Integer;
begin
  Atoms := TList<TAtom>.Create;
  Line := TList<TMdPiece>.Create;
  try
    BaseH := MeasureH(FFonts[FontIndex(GBodyFamily, Size, [])]);
    (* the spans as atoms *)
    for I := 0 to High(Spans) do
    begin
      Sp := Spans[I];
      St := [];
      if Bold or Sp.Bold then Include(St, TFontStyle.fsBold);
      if Sp.Italic then Include(St, TFontStyle.fsItalic);
      C := Color;
      L := -1;
      if Sp.Kind = mkCode then
      begin
        F := FontIndex(GCodeFamily, Size - 1, St);
        C := CodeInk;
      end
      else
        F := FontIndex(GBodyFamily, Size, St);
      T := Sp.Text;
      if Sp.Kind in [mkLink, mkImage] then
      begin
        C := LinkInk;
        L := FLinks.Add(Sp.Url);
        if (Sp.Kind = mkImage) then
        begin
          if T = '' then T := 'image';
          T := '[' + T + ']';
        end;
        if T = '' then T := MdShortUrl(Sp.Url);
      end;
      P := 1;
      while P <= Length(T) do
      begin
        if T[P] = #10 then
        begin
          AddAtom('', F, C, L, False, False, 2);
          Inc(P);
        end
        else if T[P] = ' ' then
        begin
          J := P;
          while (J <= Length(T)) and (T[J] = ' ') do Inc(J);
          (* runs of spaces collapse, except in code *)
          if Sp.Kind = mkCode then Piece := Copy(T, P, J - P) else Piece := ' ';
          AddAtom(Piece, F, C, L, Sp.Kind = mkCode, Sp.Strike, 1);
          P := J;
        end
        else
        begin
          J := P;
          while (J <= Length(T)) and (T[J] <> ' ') and (T[J] <> #10) do Inc(J);
          AddAtom(Copy(T, P, J - P), F, C, L, Sp.Kind = mkCode, Sp.Strike, 0);
          P := J;
        end;
      end;
    end;
    (* words to lines *)
    LineX := X;
    LineTop := Y;
    I := 0;
    while I < Atoms.Count do
    begin
      case Atoms[I].Kind of
        2:
          begin
            EndLine;
            Inc(I);
          end;
        1:
          begin
            if LineX > X then Place(Atoms[I], Atoms[I].Text, Atoms[I].W);
            Inc(I);
          end;
      else
        begin
          (* the word: parts up to the next space or line end *)
          Start := I;
          GroupW := 0;
          while (I < Atoms.Count) and (Atoms[I].Kind = 0) do
          begin
            GroupW := GroupW + Atoms[I].W;
            Inc(I);
          end;
          if (LineX + GroupW > X + W + 0.5) and (LineX > X) then
          begin
            (* a space the line ended on is not drawn *)
            if (Line.Count > 0) and (Trim(Line[Line.Count - 1].Text) = '') and
              not Line[Line.Count - 1].Code then
            begin
              LineX := Line[Line.Count - 1].R.Left;
              Line.Delete(Line.Count - 1);
            end;
            EndLine;
          end;
          for K := Start to I - 1 do
            if Atoms[K].W > W then PlaceBroken(Atoms[K])
            else
            begin
              if (LineX + Atoms[K].W > X + W + 0.5) and (LineX > X) then EndLine;
              Place(Atoms[K], Atoms[K].Text, Atoms[K].W);
            end;
        end;
      end;
    end;
    if (Line.Count > 0) or (LineTop = Y) then EndLine;
    Result := LineTop - Y;
  finally
    Line.Free;
    Atoms.Free;
  end;
end;

procedure TMdView.SpanWidths(const Spans: TMdSpans; Size: Single; Bold: Boolean;
  out Natural, Longest: Single);
var
  I, J: Integer;
  St: TFontStyles;
  F: TMdFontSpec;
  Words: TArray<string>;
  Cur: Single;
begin
  Natural := 0;
  Longest := 0;
  Cur := 0;
  for I := 0 to High(Spans) do
  begin
    St := [];
    if Bold or Spans[I].Bold then Include(St, TFontStyle.fsBold);
    if Spans[I].Italic then Include(St, TFontStyle.fsItalic);
    if Spans[I].Kind = mkCode then
    begin
      F.Family := GCodeFamily;
      F.Size := Size - 1;
    end
    else
    begin
      F.Family := GBodyFamily;
      F.Size := Size;
    end;
    F.Style := St;
    Natural := Natural + MeasureW(F, Spans[I].Text);
    Words := Spans[I].Text.Split([' ', #10]);
    for J := 0 to High(Words) do
    begin
      if J > 0 then Cur := 0;
      Cur := Cur + MeasureW(F, Words[J]);
      Longest := Max(Longest, Cur);
    end;
    if (Spans[I].Text <> '') and CharInSet(Spans[I].Text[Length(Spans[I].Text)], [' ', #10]) then
      Cur := 0;
  end;
end;

procedure TMdView.Build(W: Single);
var
  I, Q, R, C, NCols, CI: Integer;
  Blk: TMdBlock;
  Y, X, H, Top, MarkX, TextX, Dot, AvailW, Sum, SumMin, RowH, CX, CellH: Single;
  Prev: Integer;
  QuoteTop: array[1..8] of Single;
  Nat, Min_, Cols: TArray<Single>;
  N0, L0: Single;
  Fi: Integer;
  F: TMdFontSpec;
  Pc: TMdPiece;
  Pr: TMdPrim;
  TaskW: Single;
  Ink: TAlphaColor;
  Mark: string;
  CB: TMdCodeBox;
  TopY: Single;

  function Spacing(const B, PrevB: TMdBlock): Single;
  begin
    if (B.Kind = mbItem) and (PrevB.Kind = mbItem) and not B.Gap then Result := 3
    else if (B.Kind = mbItem) and (PrevB.Kind = mbItem) then Result := 7
    else if B.Kind = mbHeading then Result := 12
    else if (B.Indent > 0) and (PrevB.Kind = mbItem) and not B.Gap then Result := 3
    else Result := 8;
  end;

begin
  if W < 40 then W := 40;
  if (FLaidW >= 0) and SameValue(W, FLaidW, 0.5) then Exit;
  FPieces.Clear;
  FPrims.Clear;
  FLinks.Clear;
  SetLength(FCodes, 0);
  FHoverLink := -1;
  FHoverCopy := -1;
  Y := 0;
  Prev := -1;
  for Q := 1 to 8 do QuoteTop[Q] := -1;
  for I := 0 to High(FBlocks) do
  begin
    Blk := FBlocks[I];
    if Prev >= 0 then Y := Y + Spacing(Blk, FBlocks[Prev]);
    Top := Y;
    X := Min(Blk.Quote, 8) * QuoteStep + Blk.Indent * IndentStep;
    if X > W - 40 then X := Max(0, W - 40);
    AvailW := W - X;
    if Blk.Quote > 0 then Ink := QuoteInk else Ink := TextInk;
    case Blk.Kind of
      mbParagraph:
        Y := Y + Flow(Blk.Spans, X, Y, AvailW, BodySize, False, Ink, maNone);
      mbHeading:
        begin
          if Blk.Quote = 0 then Ink := HeadInk;
          Y := Y + Flow(Blk.Spans, X, Y, AvailW, HeadSizes[EnsureRange(Blk.Level, 1, 6)], True, Ink, maNone);
          if Blk.Level <= 2 then
          begin
            Y := Y + 3;
            AddPrim(pkLine, RectF(X, Y, W, Y), RuleInk);
            Y := Y + 1;
          end;
        end;
      mbItem:
        begin
          MarkX := X;
          TextX := X + IndentStep;
          if Blk.Ordered then
          begin
            Mark := IntToStr(Blk.Number) + '.';
            F.Family := GBodyFamily;
            F.Size := BodySize;
            F.Style := [];
            Dot := MeasureW(F, Mark);
            TextX := Max(TextX, MarkX + Dot + 6);
          end;
          if Blk.Task > 0 then TaskW := 18 else TaskW := 0;
          (* a task item: its box stands where the bullet would *)
          if (Blk.Task > 0) and not Blk.Ordered then TaskW := 0;
          TextX := TextX + TaskW;
          if TextX > W - 30 then TextX := Max(0, W - 30);
          H := Flow(Blk.Spans, TextX, Y, W - TextX, BodySize, False, Ink, maNone);
          (* the marker, on the first line *)
          F.Family := GBodyFamily;
          F.Size := BodySize;
          F.Style := [];
          CX := Y + MeasureH(F) / 2;
          if Blk.Ordered then
          begin
            Fi := FontIndex(GBodyFamily, BodySize, []);
            Pc.R := RectF(TextX - 5 - TaskW - Dot, Y, TextX - 5 - TaskW, Y + MeasureH(F));
            Pc.Text := Mark;
            Pc.Font := Fi;
            Pc.Color := Ink;
            Pc.Link := -1;
            Pc.Code := False;
            Pc.Strike := False;
            FPieces.Add(Pc);
          end
          else if Blk.Task = 0 then
            case Blk.Indent mod 3 of
              0: AddPrim(pkDisc, RectF(MarkX + 7, CX - 2.5, MarkX + 12, CX + 2.5), Ink);
              1: AddPrim(pkRing, RectF(MarkX + 7, CX - 2.5, MarkX + 12, CX + 2.5), Ink);
            else
              AddPrim(pkSquare, RectF(MarkX + 7.5, CX - 2, MarkX + 11.5, CX + 2), Ink);
            end;
          if Blk.Task > 0 then
          begin
            if Blk.Task = 2 then
              AddPrim(pkCheckBox, RectF(TextX - 16, CX - 6, TextX - 4, CX + 6), LinkInk, 2)
            else
              AddPrim(pkBox, RectF(TextX - 16, CX - 6, TextX - 4, CX + 6), MutedInk, 2);
          end;
          Y := Y + H;
        end;
      mbRule:
        begin
          Y := Y + 5;
          AddPrim(pkLine, RectF(X, Y, W, Y), RuleInk);
          Y := Y + 5;
        end;
      mbCode:
        begin
          CB := Default(TMdCodeBox);
          CB.Source := Blk.Text;
          CB.Lines := Blk.Text.Replace(#9, '    ').Split([#10]);
          CB.Lang := Blk.Lang;
          F.Family := GCodeFamily;
          F.Size := BodySize - 1;
          F.Style := [];
          CB.LineH := Round(MeasureH(F));
          CB.ContentW := 0;
          for C := 0 to High(CB.Lines) do
            CB.ContentW := Max(CB.ContentW, MeasureW(F, CB.Lines[C]));
          CB.Box := RectF(X, Y, W, Y + CodeHeadH + Length(CB.Lines) * CB.LineH + CodePad * 2);
          CB.Body := RectF(X + 1, Y + CodeHeadH, W - 1, CB.Box.Bottom - 1);
          F.Family := GBodyFamily;
          F.Size := 10;
          CB.CopyR := RectF(W - MeasureW(F, 'Copied') - 14, Y + 2, W - 4, Y + CodeHeadH - 1);
          AddPrim(pkFill, CB.Box, CodeBack, 4);
          AddPrim(pkFrame, CB.Box, CodeBorder, 4);
          AddPrim(pkLine, RectF(X, Y + CodeHeadH, W, Y + CodeHeadH), CodeBorder);
          FCodes := FCodes + [CB];
          Y := CB.Box.Bottom;
        end;
      mbTable:
        begin
          NCols := 0;
          for R := 0 to High(Blk.Rows) do NCols := Max(NCols, Length(Blk.Rows[R]));
          if NCols = 0 then Continue;
          SetLength(Nat, NCols);
          SetLength(Min_, NCols);
          SetLength(Cols, NCols);
          for C := 0 to NCols - 1 do
          begin
            Nat[C] := 24;
            Min_[C] := 24;
          end;
          for R := 0 to High(Blk.Rows) do
            for C := 0 to High(Blk.Rows[R]) do
            begin
              SpanWidths(Blk.Rows[R][C], BodySize, R = 0, N0, L0);
              Nat[C] := Max(Nat[C], N0 + 2 * CellPad + 2);
              Min_[C] := Max(Min_[C], Min(L0, 160) + 2 * CellPad + 2);
            end;
          Sum := 0;
          SumMin := 0;
          for C := 0 to NCols - 1 do
          begin
            Sum := Sum + Nat[C];
            SumMin := SumMin + Min_[C];
          end;
          for C := 0 to NCols - 1 do
            if Sum <= AvailW then Cols[C] := Nat[C]
            else if SumMin < AvailW then
              Cols[C] := Min_[C] + (Nat[C] - Min_[C]) * (AvailW - SumMin) / Max(1, Sum - SumMin)
            else
              Cols[C] := AvailW * Min_[C] / SumMin;
          TopY := Y;
          CX := X;
          for C := 0 to NCols - 1 do CX := CX + Cols[C];
          for R := 0 to High(Blk.Rows) do
          begin
            RowH := 0;
            CX := X;
            for C := 0 to NCols - 1 do
            begin
              if C <= High(Blk.Rows[R]) then
              begin
                if C <= High(Blk.Aligns) then CI := Ord(Blk.Aligns[C]) else CI := 0;
                CellH := Flow(Blk.Rows[R][C], CX + CellPad, Y + 4, Cols[C] - 2 * CellPad, BodySize,
                  R = 0, Ink, TMdAlign(CI));
                RowH := Max(RowH, CellH);
              end;
              CX := CX + Cols[C];
            end;
            RowH := Max(RowH, MeasureH(FFonts[FontIndex(GBodyFamily, BodySize, [])])) + 8;
            if R = 0 then
            begin
              (* the header's shade goes under its text: insert before *)
              Pr.Kind := pkFill;
              Pr.R := RectF(X, Y, CX, Y + RowH);
              Pr.Color := TableHead;
              Pr.Radius := 0;
              FPrims.Insert(0, Pr);
            end;
            Y := Y + RowH;
            AddPrim(pkLine, RectF(X, Y, CX, Y), TableBorder);
          end;
          AddPrim(pkFrame, RectF(X, TopY, CX, Y), TableBorder);
          CX := X;
          for C := 0 to NCols - 2 do
          begin
            CX := CX + Cols[C];
            AddPrim(pkLine, RectF(CX, TopY, CX, Y), TableBorder);
          end;
        end;
    end;
    (* quote bars: from where the quote began to this block's end *)
    for Q := 1 to 8 do
      if Q <= Blk.Quote then
      begin
        if QuoteTop[Q] < 0 then QuoteTop[Q] := Top;
        AddPrim(pkFill, RectF((Q - 1) * QuoteStep + 1, QuoteTop[Q], (Q - 1) * QuoteStep + 4, Y), QuoteBar);
        QuoteTop[Q] := Y;
      end
      else
        QuoteTop[Q] := -1;
    Prev := I;
  end;
  FHeight := Ceil(Y) + 2;
  FLaidW := W;
end;

procedure TMdView.Paint;
var
  I, CurFont: Integer;
  P: TMdPiece;
  Pr: TMdPrim;
  CB: TMdCodeBox;
  F: TMdFontSpec;
  Y: Single;
  St: TCanvasSaveState;
  R: TRectF;
  Op: Single;
  S: string;
begin
  Build(Width);
  Op := AbsoluteOpacity;
  Canvas.Stroke.Kind := TBrushKind.Solid;
  Canvas.Stroke.Thickness := 1;
  Canvas.Fill.Kind := TBrushKind.Solid;
  (* shapes *)
  for I := 0 to FPrims.Count - 1 do
  begin
    Pr := FPrims[I];
    case Pr.Kind of
      pkFill:
        begin
          Canvas.Fill.Color := Pr.Color;
          Canvas.FillRect(Pr.R, Pr.Radius, Pr.Radius, AllCorners, Op);
        end;
      pkFrame:
        begin
          Canvas.Stroke.Color := Pr.Color;
          R := Pr.R;
          R.Inflate(-0.5, -0.5);
          Canvas.DrawRect(R, Pr.Radius, Pr.Radius, AllCorners, Op);
        end;
      pkLine:
        begin
          Canvas.Stroke.Color := Pr.Color;
          Canvas.DrawLine(PointF(Round(Pr.R.Left) + 0.5, Round(Pr.R.Top) + 0.5),
            PointF(Round(Pr.R.Right) + 0.5, Round(Pr.R.Bottom) + 0.5), Op);
        end;
      pkDisc:
        begin
          Canvas.Fill.Color := Pr.Color;
          Canvas.FillEllipse(Pr.R, Op);
        end;
      pkRing:
        begin
          Canvas.Stroke.Color := Pr.Color;
          Canvas.DrawEllipse(Pr.R, Op);
        end;
      pkSquare:
        begin
          Canvas.Fill.Color := Pr.Color;
          Canvas.FillRect(Pr.R, 0, 0, AllCorners, Op);
        end;
      pkBox, pkCheckBox:
        begin
          Canvas.Stroke.Color := Pr.Color;
          R := Pr.R;
          R.Inflate(-0.5, -0.5);
          if Pr.Kind = pkCheckBox then
          begin
            Canvas.Fill.Color := Pr.Color;
            Canvas.FillRect(R, 2, 2, AllCorners, Op);
            Canvas.Stroke.Color := TAlphaColors.White;
            Canvas.Stroke.Thickness := 1.6;
            Canvas.DrawLine(PointF(R.Left + 2.5, R.CenterPoint.Y), PointF(R.Left + 5, R.Bottom - 3), Op);
            Canvas.DrawLine(PointF(R.Left + 5, R.Bottom - 3), PointF(R.Right - 2.5, R.Top + 3), Op);
            Canvas.Stroke.Thickness := 1;
          end
          else
            Canvas.DrawRect(R, 2, 2, AllCorners, Op);
        end;
    end;
  end;
  (* inline code shading, then the text *)
  Canvas.Fill.Color := CodeBack;
  for I := 0 to FPieces.Count - 1 do
    if FPieces[I].Code then
    begin
      R := FPieces[I].R;
      R.Inflate(1, 0);
      Canvas.FillRect(R, 0, 0, AllCorners, Op);
    end;
  CurFont := -1;
  for I := 0 to FPieces.Count - 1 do
  begin
    P := FPieces[I];
    if Trim(P.Text) = '' then Continue;
    if P.Font <> CurFont then
    begin
      UseFont(Canvas, FFonts[P.Font]);
      CurFont := P.Font;
    end;
    Canvas.Fill.Color := P.Color;
    R := P.R;
    R.Right := R.Right + 6;   (* room for an italic's overhang *)
    Canvas.FillText(R, P.Text, False, Op, [], TTextAlign.Leading, TTextAlign.Leading);
    if (P.Link >= 0) or P.Strike then
    begin
      Canvas.Stroke.Color := P.Color;
      if P.Link >= 0 then
      begin
        Y := Round(P.R.Bottom - 2) + 0.5;
        (* the link's underline runs under its spaces too *)
        Canvas.DrawLine(PointF(P.R.Left, Y), PointF(P.R.Right, Y), Op);
      end;
      if P.Strike then
      begin
        Y := Round(P.R.CenterPoint.Y + 1) + 0.5;
        Canvas.DrawLine(PointF(P.R.Left, Y), PointF(P.R.Right, Y), Op);
      end;
    end;
  end;
  (* code blocks: header, then the lines clipped to the box *)
  for I := 0 to High(FCodes) do
  begin
    CB := FCodes[I];
    F.Family := GBodyFamily;
    F.Size := 10;
    F.Style := [];
    UseFont(Canvas, F);
    Canvas.Fill.Color := MutedInk;
    if CB.Lang <> '' then S := LowerCase(CB.Lang) else S := 'code';
    Canvas.FillText(RectF(CB.Box.Left + 8, CB.Box.Top + 1, CB.CopyR.Left, CB.Box.Top + CodeHeadH),
      S, False, Op, [], TTextAlign.Leading, TTextAlign.Center);
    if I = FHoverCopy then Canvas.Fill.Color := LinkInk;
    if I = FCopied then S := 'Copied' else S := 'Copy';
    Canvas.FillText(CB.CopyR, S, False, Op, [], TTextAlign.Trailing, TTextAlign.Center);
    F.Family := GCodeFamily;
    F.Size := BodySize - 1;
    UseFont(Canvas, F);
    CurFont := -1;
    St := Canvas.SaveState;
    try
      Canvas.IntersectClipRect(CB.Body);
      Canvas.Fill.Color := TextInk;
      Y := CB.Body.Top + CodePad;
      for S in CB.Lines do
      begin
        if (Y + CB.LineH >= 0) and (S <> '') then
          Canvas.FillText(RectF(CB.Body.Left + CodePad - CB.ScrollX, Y,
            CB.Body.Left + CodePad - CB.ScrollX + CB.ContentW + 20, Y + CB.LineH),
            S, False, Op, [], TTextAlign.Leading, TTextAlign.Leading);
        Y := Y + CB.LineH;
      end;
      (* a thin bar says there is more to the side *)
      if CB.ContentW + 2 * CodePad > CB.Body.Width then
      begin
        R := CB.Body;
        Canvas.Fill.Color := $50000000;
        Canvas.FillRect(RectF(R.Left + R.Width * CB.ScrollX / (CB.ContentW + 2 * CodePad),
          R.Bottom - 3, R.Left + R.Width * Min(1, (CB.ScrollX + R.Width) / (CB.ContentW + 2 * CodePad)),
          R.Bottom - 1), 1, 1, AllCorners, Op);
      end;
    finally
      Canvas.RestoreState(St);
    end;
  end;
end;

function TMdView.LinkAt(X, Y: Single): Integer;
var
  I: Integer;
begin
  for I := 0 to FPieces.Count - 1 do
    if (FPieces[I].Link >= 0) and FPieces[I].R.Contains(PointF(X, Y)) then
      Exit(FPieces[I].Link);
  Result := -1;
end;

function TMdView.CodeIndexAt(X, Y: Single): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FCodes) do
    if FCodes[I].Box.Contains(PointF(X, Y)) then Exit(I);
  Result := -1;
end;

function TMdView.CopyAt(X, Y: Single): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FCodes) do
    if FCodes[I].CopyR.Contains(PointF(X, Y)) then Exit(I);
  Result := -1;
end;

function TMdView.CodeAt(X, Y: Single): string;
var
  I: Integer;
begin
  I := CodeIndexAt(X, Y);
  if I >= 0 then Result := FCodes[I].Source else Result := '';
end;

procedure TMdView.MouseMove(Shift: TShiftState; X, Y: Single);
var
  L, Cp: Integer;
  M: Single;
begin
  inherited;
  FMouse := PointF(X, Y);
  if FDragCode >= 0 then
  begin
    M := Max(0, FCodes[FDragCode].ContentW + 2 * CodePad - FCodes[FDragCode].Body.Width);
    FCodes[FDragCode].ScrollX := EnsureRange(FDragScroll - (X - FDragX), 0, M);
    Repaint;
    Exit;
  end;
  L := LinkAt(X, Y);
  Cp := CopyAt(X, Y);
  if (L <> FHoverLink) or (Cp <> FHoverCopy) then
  begin
    FHoverLink := L;
    if Cp <> FHoverCopy then
    begin
      FHoverCopy := Cp;
      Repaint;
    end;
    if (L >= 0) or (Cp >= 0) then Cursor := crHandPoint else Cursor := crDefault;
    if L >= 0 then
    begin
      Hint := FLinks[L];
      ShowHint := True;
    end
    else if Cp >= 0 then
    begin
      Hint := 'Copy the code';
      ShowHint := True;
    end
    else
      Hint := '';
  end;
end;

procedure TMdView.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  I: Integer;
begin
  inherited;
  FDown := PointF(X, Y);
  if Button = TMouseButton.mbLeft then
  begin
    I := CodeIndexAt(X, Y);
    if (I >= 0) and (CopyAt(X, Y) < 0) and FCodes[I].Body.Contains(PointF(X, Y)) and
      (FCodes[I].ContentW + 2 * CodePad > FCodes[I].Body.Width) then
    begin
      FDragCode := I;
      FDragX := X;
      FDragScroll := FCodes[I].ScrollX;
      Capture;
    end;
  end;
end;

procedure TMdView.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Single);
var
  L, Cp: Integer;
begin
  inherited;
  if FDragCode >= 0 then
  begin
    FDragCode := -1;
    ReleaseCapture;
  end;
  if Button = TMouseButton.mbRight then
  begin
    if Assigned(FOnContext) then FOnContext(Self, X, Y);
    Exit;
  end;
  if (Button <> TMouseButton.mbLeft) or (Abs(X - FDown.X) > 4) or (Abs(Y - FDown.Y) > 4) then Exit;
  Cp := CopyAt(X, Y);
  if Cp >= 0 then
  begin
    MdCopyText(FCodes[Cp].Source);
    FCopied := Cp;
    Repaint;
    Exit;
  end;
  L := LinkAt(X, Y);
  if L >= 0 then
  begin
    if Assigned(FOnLink) then FOnLink(Self, FLinks[L]) else MdOpenUrl(FLinks[L]);
  end;
end;

procedure TMdView.MouseWheel(Shift: TShiftState; WheelDelta: Integer; var Handled: Boolean);
var
  I: Integer;
  M: Single;
  P: TPointF;
begin
  inherited;
  if Handled or not (ssShift in Shift) then Exit;
  P := FMouse;
  I := CodeIndexAt(P.X, P.Y);
  if I < 0 then Exit;
  M := Max(0, FCodes[I].ContentW + 2 * CodePad - FCodes[I].Body.Width);
  if M <= 0 then Exit;
  FCodes[I].ScrollX := EnsureRange(FCodes[I].ScrollX - WheelDelta / 2, 0, M);
  Repaint;
  Handled := True;
end;

procedure TMdView.DoMouseLeave;
begin
  inherited;
  if (FHoverCopy >= 0) or (FCopied >= 0) then
  begin
    FHoverCopy := -1;
    FCopied := -1;
    Repaint;
  end;
  FHoverLink := -1;
  Cursor := crDefault;
end;

initialization

finalization
  FreeAndNil(GWidths);

end.
