unit ImgPdfText;

(*
  FMXPaint - pdf14: the text of a rendered PDF page as editable text
  layers. Each line ImgPdfRender collected (PdfMergeTextRuns: one font,
  size and colour, its baseline and angle) becomes a point-text object at
  its place: the family of the PDF font (subset tag and style removed;
  the text engine substitutes when it is not installed), bold / italic,
  the size in pixels, the colour, the rotation, and a horizontal scale
  that makes the line as long as in the PDF. Invisible text (render
  mode 3, OCR layers) is left out.

  Macro command pdf.place-page (Object/Place PDF Page): a page of a PDF
  file rendered into the active document as an object (at x, y), with
  its text as text layers when text-layers is on (keep-text off leaves
  the text out of the page's pixels, so only the editable layers show
  it).

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgPdfRender;

const
  PdfMaxTextLayers = 2000;
  PdfCmdPlacePage = 'pdf.place-page';

(* adds the lines as text objects above the active object (OX, OY: where
   the page's (0, 0) is in the document); returns how many *)
function PdfAddTextLayers(Doc: TImgDocument; const Lines: TPdfTextRunArray; OX, OY: Integer): Integer;
(* runs of Hebrew / Arabic in drawing order -> reading order *)
function PdfVisualToLogical(const S: UnicodeString): UnicodeString;

implementation

uses
  ImgTextLayer, ImgMacro, ImgPdf;

(* PDF text comes in drawing order: right-to-left script is stored
   backwards. Each run of Hebrew / Arabic letters (with the spaces and
   marks inside it) is turned back into reading order; a combining mark
   stays after its letter. *)
function IsRtlUnit(C: Integer): Boolean;
begin
  Result := ((C >= $0590) and (C <= $08FF)) or ((C >= $FB1D) and (C <= $FDFF)) or
    ((C >= $FE70) and (C <= $FEFF));
end;

function IsMarkUnit(C: Integer): Boolean;
begin
  Result := ((C >= $0591) and (C <= $05C7) and (C <> $05BE) and (C <> $05C0) and (C <> $05C3) and (C <> $05C6)) or
    ((C >= $0610) and (C <= $061A)) or ((C >= $064B) and (C <= $065F)) or (C = $0670) or
    ((C >= $06D6) and (C <= $06ED)) or ((C >= $0300) and (C <= $036F));
end;

function PdfVisualToLogical(const S: UnicodeString): UnicodeString;
var
  I, J, K, E, N: Integer;
  Seg: UnicodeString;
begin
  Result := S;
  N := Length(S);
  I := 1;
  while I <= N do
  begin
    if not IsRtlUnit(Ord(S[I])) then
    begin
      Inc(I);
      Continue;
    end;
    (* the segment: RTL units, marks and the spaces between them *)
    E := I;
    J := I + 1;
    while J <= N do
    begin
      if IsRtlUnit(Ord(S[J])) or IsMarkUnit(Ord(S[J])) then E := J
      else if S[J] <> ' ' then Break;
      Inc(J);
    end;
    (* reverse cluster by cluster (a letter and the marks after it) *)
    Seg := '';
    K := I;
    while K <= E do
    begin
      J := K + 1;
      while (J <= E) and IsMarkUnit(Ord(S[J])) do Inc(J);
      Seg := Copy(S, K, J - K) + Seg;
      K := J;
    end;
    for K := 1 to Length(Seg) do Result[I + K - 1] := Seg[K];
    I := E + 1;
  end;
end;

function LayerName(const U: UnicodeString): string;
var
  T: UnicodeString;
begin
  T := Trim(U);
  if Length(T) > 24 then T := Copy(T, 1, 24) + UnicodeString('...');
  Result := 'Text: ' + TxStr(T);
end;

function PdfAddTextLayers(Doc: TImgDocument; const Lines: TPdfTextRunArray; OX, OY: Integer): Integer;
var
  I: Integer;
  S: TTxStyle;
  M: TTxModel;
  T: TImgTextObject;
  Flow: TTxFlow;
  L, Tp, Rt, Bt, W, CA, SA: Single;
  Rad: Double;
begin
  Result := 0;
  for I := 0 to High(Lines) do
  begin
    if Result >= PdfMaxTextLayers then Break;
    if Lines[I].Invisible or (Trim(Lines[I].Text) = '') or (Lines[I].SizePx < 1) then Continue;
    S := DefaultTxStyle;
    S.Family := Lines[I].Family;
    if S.Family = '' then S.Family := 'Arial';
    S.Bold := Lines[I].Bold;
    S.Italic := Lines[I].Italic;
    S.Size := Lines[I].SizePx;
    S.Color := Lines[I].Color;
    S.Color.A := 255;
    S.HScale := EnsureRange(Lines[I].HScale, 0.2, 5);
    M := NewPointTextModel(PdfVisualToLogical(Lines[I].Text), S, OX + Lines[I].X, OY + Lines[I].Y);
    M.AntiAlias := taSmooth;
    Rad := DegToRad(Lines[I].Angle);
    CA := Cos(Rad);
    SA := Sin(Rad);
    if Abs(Lines[I].Angle) > 0.01 then
    begin
      (* the baseline runs at Angle (counterclockwise on the screen) *)
      M.XX := CA;
      M.XY := -SA;
      M.YX := SA;
      M.YY := CA;
    end;
    (* as long as the PDF's line *)
    Flow := LayoutText(M, ActiveRasterizer);
    try
      if Flow.Bounds(L, Tp, Rt, Bt) then
      begin
        W := Rt - L;
        if (W > 1) and (Lines[I].Width > 1) and (Lines[I].Width / W > 0.7) and (Lines[I].Width / W < 1.4) then
        begin
          S.HScale := S.HScale * Lines[I].Width / W;
          M.SetUniformStyle(S);
          M.Normalize;
        end;
      end;
    finally
      Flow.Free;
    end;
    T := TImgTextObject.CreateText(LayerName(Lines[I].Text), M);
    T.Render;
    Doc.AddObject(T);
    Inc(Result);
  end;
  if Doc.IsHiBit then Doc.SyncHi;
end;

function ReadFile(const FN: string): TBytes;
var
  FS: TFileStream;
begin
  FS := TFileStream.Create(FN, fmOpenRead or fmShareDenyWrite);
  try
    SetLength(Result, FS.Size);
    if FS.Size > 0 then FS.ReadBuffer(Result[0], FS.Size);
  finally
    FS.Free;
  end;
end;

procedure ExecPlacePage(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  R: TPdfReader;
  O: TPdfImportOptions;
  Page: TImgDocument;
  Obj: TImgObject;
  I, X, Y: Integer;
  E: string;
begin
  if not FileExists(P.Str('file')) then raise EMacroError.Create('PDF file not found: ' + P.Str('file'));
  R := TPdfReader.Create(ReadFile(P.Str('file')));
  try
    if (P.Int('page', 1) < 1) or (P.Int('page', 1) > R.PageCount) then
      raise EMacroError.CreateFmt('The PDF has %d page(s)', [R.PageCount]);
    O := DefaultPdfImportOptions;
    O.Mode := pmRender;
    O.DPI := P.Float('dpi', 150);
    E := P.Str('engine', 'auto');
    if E = 'system' then O.Engine := peSystem
    else if E = 'builtin' then O.Engine := peBuiltin
    else O.Engine := peAuto;
    O.TextLayers := P.Bool('text-layers', False);
    O.KeepPageText := P.Bool('keep-text', False);
    O.Annotations := P.Bool('annotations', True);
    Page := PdfPageToDocument(R, P.Int('page', 1) - 1, O);
  finally
    R.Free;
  end;
  try
    X := P.Int('x', 0);
    Y := P.Int('y', 0);
    for I := 0 to Page.Count - 1 do
    begin
      Obj := Page[I].Clone;
      Obj.Left := Obj.Left + X;
      Obj.Top := Obj.Top + Y;
      if I = 0 then Obj.Name := 'PDF page ' + IntToStr(P.Int('page', 1));
      if Obj is TImgTextObject then TImgTextObject(Obj).SyncPosition;
      Doc.AddObject(Obj);
    end;
  finally
    Page.Free;
  end;
  if Doc.IsHiBit then Doc.SyncHi;
end;

initialization
  RegisterMacroCommand(PdfCmdPlacePage, 'Place PDF Page', 'Object',
    [MPStr('file', 'PDF file', ''),
     MPInt('page', 'Page', 1, 1, MaxInt),
     MPFloat('dpi', 'Resolution (dpi)', 150, 10, 2400),
     MPInt('x', 'X', 0, -1000000, 1000000), MPInt('y', 'Y', 0, -1000000, 1000000),
     MPStr('engine', 'Renderer', 'auto', 'auto|system|builtin'),
     MPBool('text-layers', 'Text as text layers', False),
     MPBool('keep-text', 'Keep the text in the page pixels', False),
     MPBool('annotations', 'Annotations', True)],
    ExecPlacePage);
end.
