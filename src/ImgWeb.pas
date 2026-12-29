unit ImgWeb;

(*
  FMXPaint - web image maps and slicing.

  Image maps
  - THotspot is one clickable area: a rectangle, a circle or a polygon in
    document pixel coordinates, plus link URL, alt text, target and title.
  - THotspotList owns hotspots in priority order: when areas overlap, a
    browser uses the FIRST matching <area>, so index 0 is the "top" hotspot.
  - BuildMapHtml / BuildImageTag / BuildMapPage produce HTML5 markup with
    LF line endings on every platform (so output is byte-for-byte stable).
  - SaveToFile / LoadFromFile use a small line based text format (.fxmap).
  - AddHotspotsFromObjects makes one rect hotspot per visible object, from
    the bounding box of its non-transparent pixels.

  Slicing
  - TSliceGrid holds vertical cut positions (XCuts) and horizontal cut
    positions (YCuts). N cuts give N + 1 columns / rows.
  - ExtractSlice copies one cell out of a flat raster; SliceFileName names
    it; BuildSliceTablePage / BuildSliceGridPage write a page that puts the
    pieces back together (HTML table or CSS grid).

  Pure Object Pascal (FPC -Mdelphi and Delphi), no UI.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore;

type
  EImgWeb = class(Exception);

  TWebPoint = record
    X, Y: Integer;
  end;
  TWebPointArray = array of TWebPoint;
  TWebIntArray = array of Integer;

  THotspotShape = (hsRect, hsCircle, hsPolygon);

  THotspot = class
  public
    Shape: THotspotShape;
    Name: string;       (* label in the editor, not written to HTML *)
    URL: string;
    Alt: string;
    Target: string;     (* '' , '_blank', '_self', '_parent', '_top' or a frame name *)
    Title: string;      (* tooltip *)
    (* rect: Points[0] = top-left, Points[1] = bottom-right (exclusive edge
       the way HTML expects: x2,y2 is the far corner);
       circle: Points[0] = centre, Radius;
       polygon: every vertex *)
    Points: TWebPointArray;
    Radius: Integer;
    constructor Create(AShape: THotspotShape);
    function Clone: THotspot;
    procedure Assign(Src: THotspot);
    procedure SetRect(X1, Y1, X2, Y2: Integer);     (* normalises the corners *)
    procedure SetCircle(CX, CY, R: Integer);
    procedure AddPoint(X, Y: Integer);
    procedure ClearPoints;
    function PointCount: Integer;
    function IsValid: Boolean;          (* rect/circle non-empty, polygon >= 3 points *)
    function Bounds: TIntRect;          (* Right/Bottom exclusive *)
    function Contains(X, Y: Single): Boolean;
    procedure Offset(DX, DY: Integer);
    (* keeps the hotspot inside 0..W, 0..H (moves first, then clips) *)
    procedure ClampTo(W, H: Integer);
    function CoordsText: string;        (* the HTML coords attribute value *)
    function ShapeText: string;         (* 'rect', 'circle', 'poly' *)
  end;

  THotspotList = class
  private
    FItems: TObjectList;
    function GetItem(Index: Integer): THotspot;
    function GetCount: Integer;
  public
    MapName: string;
    ImageWidth, ImageHeight: Integer;   (* informational, saved in .fxmap *)
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    procedure Assign(Src: THotspotList);
    function Add(H: THotspot): THotspot;        (* takes ownership, appends *)
    function AddRect(X1, Y1, X2, Y2: Integer; const AURL: string = ''): THotspot;
    function AddCircle(CX, CY, R: Integer; const AURL: string = ''): THotspot;
    procedure Insert(Index: Integer; H: THotspot);
    procedure Delete(Index: Integer);
    procedure Move(FromIndex, ToIndex: Integer);
    function IndexOf(H: THotspot): Integer;
    (* first hotspot (highest priority) containing the point, -1 if none *)
    function HitTest(X, Y: Single): Integer;
    procedure SaveToStrings(L: TStrings);
    procedure LoadFromStrings(L: TStrings);
    procedure SaveToFile(const FileName: string);
    procedure LoadFromFile(const FileName: string);
    property Count: Integer read GetCount;
    property Items[Index: Integer]: THotspot read GetItem; default;
  end;

  TSliceGrid = class
  private
    FWidth, FHeight: Integer;
    FXCuts, FYCuts: TWebIntArray;
    procedure Normalize(var A: TWebIntArray; Limit: Integer);
  public
    constructor Create(AWidth, AHeight: Integer);
    procedure SetSize(AWidth, AHeight: Integer);   (* drops cuts outside *)
    procedure Clear;
    (* return the index of the cut after sorting, -1 if rejected
       (on the border or a duplicate) *)
    function AddXCut(X: Integer): Integer;
    function AddYCut(Y: Integer): Integer;
    procedure DeleteXCut(Index: Integer);
    procedure DeleteYCut(Index: Integer);
    (* move a cut; returns its new index after re-sorting (-1 if it merged
       with another cut or left the image and was removed) *)
    function MoveXCut(Index, X: Integer): Integer;
    function MoveYCut(Index, Y: Integer): Integer;
    (* evenly spaced cuts: Cols columns x Rows rows *)
    procedure MakeUniform(Cols, Rows: Integer);
    function XCutCount: Integer;
    function YCutCount: Integer;
    function XCut(Index: Integer): Integer;
    function YCut(Index: Integer): Integer;
    function ColCount: Integer;
    function RowCount: Integer;
    function ColLeft(Col: Integer): Integer;
    function ColWidth(Col: Integer): Integer;
    function RowTop(Row: Integer): Integer;
    function RowHeight(Row: Integer): Integer;
    function CellRect(Row, Col: Integer): TIntRect;
    (* nearest cut within Tolerance pixels, -1 if none *)
    function FindXCut(X, Tolerance: Integer): Integer;
    function FindYCut(Y, Tolerance: Integer): Integer;
    function ExtractSlice(Src: TRaster; Row, Col: Integer): TRaster;
    function SliceFileName(const Base: string; Row, Col: Integer; const Ext: string): string;
    property Width: Integer read FWidth;
    property Height: Integer read FHeight;
  end;

(* &, <, >, " and ' become entities *)
function HtmlEscape(const S: string): string;
(* map/id names: letters, digits, '-', '_' only; never empty *)
function SanitizeHtmlName(const S: string): string;

(* '<map name="x">' ... '</map>' with one <area> per valid hotspot.
   Every line ends with LF. Indent is put in front of each <area>. *)
function BuildAreaTag(H: THotspot): string;
function BuildMapHtml(List: THotspotList; const Indent: string = '  '): string;
function BuildImageTag(List: THotspotList; const ImageSrc, AltText: string;
  W, H: Integer): string;
(* img + map snippet, as pasted into an existing page *)
function BuildMapSnippet(List: THotspotList; const ImageSrc, AltText: string;
  W, H: Integer): string;
(* complete HTML5 document *)
function BuildMapPage(List: THotspotList; const ImageSrc, PageTitle: string;
  W, H: Integer): string;

(* reassembly pages for a slice grid. Slice files are named by
   Grid.SliceFileName(Base, Row, Col, Ext). *)
function BuildSliceTablePage(Grid: TSliceGrid; const Base, Ext, PageTitle: string): string;
function BuildSliceGridPage(Grid: TSliceGrid; const Base, Ext, PageTitle: string): string;

(* bounding box of pixels with alpha > Threshold, in raster coordinates;
   empty rect when the raster is fully transparent *)
function AlphaBounds(R: TRaster; Threshold: Byte = 0): TIntRect;
(* appends a rect hotspot per visible object (top object first, so it gets
   priority). SkipBase leaves out Objects[0]. Returns the number added. *)
function AddHotspotsFromObjects(Doc: TImgDocument; List: THotspotList;
  SkipBase: Boolean = True): Integer;

(* writes S as UTF-8 without BOM *)
procedure SaveTextUtf8(const S, FileName: string);

const
  FXMapHeader = 'FXMAP 1';

implementation

const
  LF = #10;

function WebPoint(X, Y: Integer): TWebPoint;
begin
  Result.X := X;
  Result.Y := Y;
end;

(* ---------- text helpers ---------- *)

function HtmlEscape(const S: string): string;
var
  I: Integer;
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create;
  try
    for I := 1 to Length(S) do
      case S[I] of
        '&': SB.Append('&amp;');
        '<': SB.Append('&lt;');
        '>': SB.Append('&gt;');
        '"': SB.Append('&quot;');
        '''': SB.Append('&#39;');
      else
        SB.Append(S[I]);
      end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function SanitizeHtmlName(const S: string): string;
var
  I: Integer;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := S[I];
    if CharInSet(C, ['A'..'Z', 'a'..'z', '0'..'9', '-', '_']) then
      Result := Result + C
    else if (C = ' ') or (C = '.') then
      Result := Result + '_';
  end;
  if Result = '' then Result := 'map';
end;

(* .fxmap value escaping: backslash, CR, LF *)
function EscapeValue(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    case S[I] of
      '\': Result := Result + '\\';
      #10: Result := Result + '\n';
      #13: Result := Result + '\r';
    else
      Result := Result + S[I];
    end;
end;

function UnescapeValue(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if (S[I] = '\') and (I < Length(S)) then
    begin
      Inc(I);
      case S[I] of
        'n': Result := Result + #10;
        'r': Result := Result + #13;
      else
        Result := Result + S[I];
      end;
    end
    else
      Result := Result + S[I];
    Inc(I);
  end;
end;

procedure SaveTextUtf8(const S, FileName: string);
var
  B: TBytes;
  FS: TFileStream;
begin
  {$IFDEF FPC}
  SetLength(B, Length(S));
  if Length(S) > 0 then System.Move(S[1], B[0], Length(S));
  {$ELSE}
  B := TEncoding.UTF8.GetBytes(S);
  {$ENDIF}
  FS := TFileStream.Create(FileName, fmCreate);
  try
    if Length(B) > 0 then FS.WriteBuffer(B[0], Length(B));
  finally
    FS.Free;
  end;
end;

(* ---------- THotspot ---------- *)

constructor THotspot.Create(AShape: THotspotShape);
begin
  inherited Create;
  Shape := AShape;
end;

procedure THotspot.Assign(Src: THotspot);
begin
  Shape := Src.Shape;
  Name := Src.Name;
  URL := Src.URL;
  Alt := Src.Alt;
  Target := Src.Target;
  Title := Src.Title;
  Points := Copy(Src.Points, 0, Length(Src.Points));
  Radius := Src.Radius;
end;

function THotspot.Clone: THotspot;
begin
  Result := THotspot.Create(Shape);
  Result.Assign(Self);
end;

procedure THotspot.SetRect(X1, Y1, X2, Y2: Integer);
begin
  Shape := hsRect;
  SetLength(Points, 2);
  Points[0] := WebPoint(Min(X1, X2), Min(Y1, Y2));
  Points[1] := WebPoint(Max(X1, X2), Max(Y1, Y2));
  Radius := 0;
end;

procedure THotspot.SetCircle(CX, CY, R: Integer);
begin
  Shape := hsCircle;
  SetLength(Points, 1);
  Points[0] := WebPoint(CX, CY);
  Radius := Abs(R);
end;

procedure THotspot.AddPoint(X, Y: Integer);
var
  N: Integer;
begin
  N := Length(Points);
  SetLength(Points, N + 1);
  Points[N] := WebPoint(X, Y);
end;

procedure THotspot.ClearPoints;
begin
  SetLength(Points, 0);
end;

function THotspot.PointCount: Integer;
begin
  Result := Length(Points);
end;

function THotspot.IsValid: Boolean;
begin
  case Shape of
    hsRect: Result := (Length(Points) >= 2) and (Points[1].X > Points[0].X) and
      (Points[1].Y > Points[0].Y);
    hsCircle: Result := (Length(Points) >= 1) and (Radius > 0);
  else
    Result := Length(Points) >= 3;
  end;
end;

function THotspot.Bounds: TIntRect;
var
  I: Integer;
begin
  Result := IntRect(0, 0, 0, 0);
  if Length(Points) = 0 then Exit;
  case Shape of
    hsRect:
      if Length(Points) >= 2 then
        Result := IntRect(Points[0].X, Points[0].Y, Points[1].X, Points[1].Y)
      else
        Result := IntRect(Points[0].X, Points[0].Y, Points[0].X, Points[0].Y);
    hsCircle:
      Result := IntRect(Points[0].X - Radius, Points[0].Y - Radius,
        Points[0].X + Radius, Points[0].Y + Radius);
  else
    begin
      Result := IntRect(Points[0].X, Points[0].Y, Points[0].X, Points[0].Y);
      for I := 1 to High(Points) do
      begin
        Result.Left := Min(Result.Left, Points[I].X);
        Result.Top := Min(Result.Top, Points[I].Y);
        Result.Right := Max(Result.Right, Points[I].X);
        Result.Bottom := Max(Result.Bottom, Points[I].Y);
      end;
    end;
  end;
end;

function THotspot.Contains(X, Y: Single): Boolean;
var
  I, J: Integer;
  XI, YI, XJ, YJ: Single;
begin
  Result := False;
  if not IsValid then Exit;
  case Shape of
    hsRect:
      Result := (X >= Points[0].X) and (X < Points[1].X) and
        (Y >= Points[0].Y) and (Y < Points[1].Y);
    hsCircle:
      Result := Sqr(X - Points[0].X) + Sqr(Y - Points[0].Y) <= Sqr(1.0 * Radius);
  else
    begin
      (* even-odd ray casting *)
      J := High(Points);
      for I := 0 to High(Points) do
      begin
        XI := Points[I].X; YI := Points[I].Y;
        XJ := Points[J].X; YJ := Points[J].Y;
        if ((YI > Y) <> (YJ > Y)) and
          (X < (XJ - XI) * (Y - YI) / (YJ - YI) + XI) then
          Result := not Result;
        J := I;
      end;
    end;
  end;
end;

procedure THotspot.Offset(DX, DY: Integer);
var
  I: Integer;
begin
  for I := 0 to High(Points) do
  begin
    Inc(Points[I].X, DX);
    Inc(Points[I].Y, DY);
  end;
end;

procedure THotspot.ClampTo(W, H: Integer);
var
  B: TIntRect;
  DX, DY, I: Integer;
begin
  if Length(Points) = 0 then Exit;
  B := Bounds;
  DX := 0;
  DY := 0;
  if B.Right > W then DX := W - B.Right;
  if B.Left + DX < 0 then DX := -B.Left;
  if B.Bottom > H then DY := H - B.Bottom;
  if B.Top + DY < 0 then DY := -B.Top;
  Offset(DX, DY);
  if Shape = hsCircle then
  begin
    Points[0].X := EnsureRange(Points[0].X, 0, W);
    Points[0].Y := EnsureRange(Points[0].Y, 0, H);
  end
  else
    for I := 0 to High(Points) do
    begin
      Points[I].X := EnsureRange(Points[I].X, 0, W);
      Points[I].Y := EnsureRange(Points[I].Y, 0, H);
    end;
end;

function THotspot.ShapeText: string;
begin
  case Shape of
    hsRect: Result := 'rect';
    hsCircle: Result := 'circle';
  else
    Result := 'poly';
  end;
end;

function THotspot.CoordsText: string;
var
  I: Integer;
begin
  Result := '';
  case Shape of
    hsRect:
      if Length(Points) >= 2 then
        Result := Format('%d,%d,%d,%d', [Points[0].X, Points[0].Y, Points[1].X, Points[1].Y]);
    hsCircle:
      if Length(Points) >= 1 then
        Result := Format('%d,%d,%d', [Points[0].X, Points[0].Y, Radius]);
  else
    for I := 0 to High(Points) do
    begin
      if I > 0 then Result := Result + ',';
      Result := Result + IntToStr(Points[I].X) + ',' + IntToStr(Points[I].Y);
    end;
  end;
end;

(* ---------- THotspotList ---------- *)

constructor THotspotList.Create;
begin
  inherited Create;
  FItems := TObjectList.Create(True);
  MapName := 'imagemap';
end;

destructor THotspotList.Destroy;
begin
  FItems.Free;
  inherited;
end;

function THotspotList.GetItem(Index: Integer): THotspot;
begin
  Result := THotspot(FItems[Index]);
end;

function THotspotList.GetCount: Integer;
begin
  Result := FItems.Count;
end;

procedure THotspotList.Clear;
begin
  FItems.Clear;
end;

procedure THotspotList.Assign(Src: THotspotList);
var
  I: Integer;
begin
  if Src = Self then Exit;
  Clear;
  MapName := Src.MapName;
  ImageWidth := Src.ImageWidth;
  ImageHeight := Src.ImageHeight;
  for I := 0 to Src.Count - 1 do
    Add(Src[I].Clone);
end;

function THotspotList.Add(H: THotspot): THotspot;
begin
  FItems.Add(H);
  Result := H;
end;

function THotspotList.AddRect(X1, Y1, X2, Y2: Integer; const AURL: string): THotspot;
begin
  Result := THotspot.Create(hsRect);
  Result.SetRect(X1, Y1, X2, Y2);
  Result.URL := AURL;
  Add(Result);
end;

function THotspotList.AddCircle(CX, CY, R: Integer; const AURL: string): THotspot;
begin
  Result := THotspot.Create(hsCircle);
  Result.SetCircle(CX, CY, R);
  Result.URL := AURL;
  Add(Result);
end;

procedure THotspotList.Insert(Index: Integer; H: THotspot);
begin
  FItems.Insert(Index, H);
end;

procedure THotspotList.Delete(Index: Integer);
begin
  FItems.Delete(Index);
end;

procedure THotspotList.Move(FromIndex, ToIndex: Integer);
begin
  FItems.Move(FromIndex, ToIndex);
end;

function THotspotList.IndexOf(H: THotspot): Integer;
begin
  Result := FItems.IndexOf(H);
end;

function THotspotList.HitTest(X, Y: Single): Integer;
var
  I: Integer;
begin
  for I := 0 to Count - 1 do
    if Items[I].Contains(X, Y) then Exit(I);
  Result := -1;
end;

procedure THotspotList.SaveToStrings(L: TStrings);
var
  I, J: Integer;
  H: THotspot;
  S: string;
begin
  L.Clear;
  L.Add(FXMapHeader);
  L.Add('map=' + EscapeValue(MapName));
  L.Add(Format('image=%dx%d', [ImageWidth, ImageHeight]));
  for I := 0 to Count - 1 do
  begin
    H := Items[I];
    L.Add('');
    L.Add('[hotspot]');
    L.Add('shape=' + H.ShapeText);
    L.Add('name=' + EscapeValue(H.Name));
    L.Add('url=' + EscapeValue(H.URL));
    L.Add('alt=' + EscapeValue(H.Alt));
    L.Add('target=' + EscapeValue(H.Target));
    L.Add('title=' + EscapeValue(H.Title));
    S := '';
    for J := 0 to High(H.Points) do
    begin
      if J > 0 then S := S + ' ';
      S := S + IntToStr(H.Points[J].X) + ',' + IntToStr(H.Points[J].Y);
    end;
    L.Add('points=' + S);
    if H.Shape = hsCircle then L.Add('radius=' + IntToStr(H.Radius));
  end;
end;

procedure ParsePoints(H: THotspot; const S: string);
var
  Parts: TStringList;
  I, P: Integer;
  Item: string;
begin
  H.ClearPoints;
  Parts := TStringList.Create;
  try
    Parts.StrictDelimiter := True;
    Parts.Delimiter := ' ';
    Parts.DelimitedText := S;
    for I := 0 to Parts.Count - 1 do
    begin
      Item := Trim(Parts[I]);
      if Item = '' then Continue;
      P := Pos(',', Item);
      if P = 0 then raise EImgWeb.Create('Bad point "' + Item + '"');
      H.AddPoint(StrToInt(Trim(Copy(Item, 1, P - 1))), StrToInt(Trim(Copy(Item, P + 1, MaxInt))));
    end;
  finally
    Parts.Free;
  end;
end;

procedure THotspotList.LoadFromStrings(L: TStrings);
var
  I, P: Integer;
  Line, Key, Value: string;
  H: THotspot;
begin
  Clear;
  MapName := 'imagemap';
  ImageWidth := 0;
  ImageHeight := 0;
  if (L.Count = 0) or (Trim(L[0]) <> FXMapHeader) then
    raise EImgWeb.Create('Not an FMXPaint image map file');
  H := nil;
  for I := 1 to L.Count - 1 do
  begin
    Line := L[I];
    if (Line <> '') and (Line[Length(Line)] = #13) then Line := Copy(Line, 1, Length(Line) - 1);
    if Trim(Line) = '' then Continue;
    if Copy(Line, 1, 1) = '#' then Continue;
    if Trim(Line) = '[hotspot]' then
    begin
      H := Add(THotspot.Create(hsRect));
      Continue;
    end;
    P := Pos('=', Line);
    if P = 0 then Continue;
    Key := LowerCase(Trim(Copy(Line, 1, P - 1)));
    Value := Copy(Line, P + 1, MaxInt);
    if H = nil then
    begin
      if Key = 'map' then MapName := UnescapeValue(Value)
      else if Key = 'image' then
      begin
        P := Pos('x', Value);
        if P > 0 then
        begin
          ImageWidth := StrToIntDef(Copy(Value, 1, P - 1), 0);
          ImageHeight := StrToIntDef(Copy(Value, P + 1, MaxInt), 0);
        end;
      end;
    end
    else if Key = 'shape' then
    begin
      Value := LowerCase(Trim(Value));
      if Value = 'rect' then H.Shape := hsRect
      else if (Value = 'circle') or (Value = 'circ') then H.Shape := hsCircle
      else if (Value = 'poly') or (Value = 'polygon') then H.Shape := hsPolygon
      else raise EImgWeb.Create('Unknown shape "' + Value + '"');
    end
    else if Key = 'name' then H.Name := UnescapeValue(Value)
    else if Key = 'url' then H.URL := UnescapeValue(Value)
    else if Key = 'alt' then H.Alt := UnescapeValue(Value)
    else if Key = 'target' then H.Target := UnescapeValue(Value)
    else if Key = 'title' then H.Title := UnescapeValue(Value)
    else if Key = 'points' then ParsePoints(H, Value)
    else if Key = 'radius' then H.Radius := StrToInt(Trim(Value));
  end;
end;

procedure THotspotList.SaveToFile(const FileName: string);
var
  L: TStringList;
  I: Integer;
  S: string;
begin
  L := TStringList.Create;
  try
    SaveToStrings(L);
    S := '';
    for I := 0 to L.Count - 1 do S := S + L[I] + LF;
    SaveTextUtf8(S, FileName);
  finally
    L.Free;
  end;
end;

procedure THotspotList.LoadFromFile(const FileName: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    {$IFDEF FPC}
    L.LoadFromFile(FileName);
    {$ELSE}
    L.LoadFromFile(FileName, TEncoding.UTF8);
    {$ENDIF}
    LoadFromStrings(L);
  finally
    L.Free;
  end;
end;

(* ---------- HTML ---------- *)

function BuildAreaTag(H: THotspot): string;
begin
  Result := '<area shape="' + H.ShapeText + '" coords="' + H.CoordsText + '"';
  if H.URL <> '' then
    Result := Result + ' href="' + HtmlEscape(H.URL) + '"';
  Result := Result + ' alt="' + HtmlEscape(H.Alt) + '"';
  if H.Title <> '' then
    Result := Result + ' title="' + HtmlEscape(H.Title) + '"';
  if (H.Target <> '') and (H.URL <> '') then
    Result := Result + ' target="' + HtmlEscape(H.Target) + '"';
  Result := Result + '>';
end;

function BuildMapHtml(List: THotspotList; const Indent: string): string;
var
  I: Integer;
begin
  Result := '<map name="' + SanitizeHtmlName(List.MapName) + '">' + LF;
  for I := 0 to List.Count - 1 do
    if List[I].IsValid then
      Result := Result + Indent + BuildAreaTag(List[I]) + LF;
  Result := Result + '</map>' + LF;
end;

function BuildImageTag(List: THotspotList; const ImageSrc, AltText: string;
  W, H: Integer): string;
begin
  Result := Format('<img src="%s" width="%d" height="%d" alt="%s" usemap="#%s">',
    [HtmlEscape(ImageSrc), W, H, HtmlEscape(AltText), SanitizeHtmlName(List.MapName)]);
end;

function BuildMapSnippet(List: THotspotList; const ImageSrc, AltText: string;
  W, H: Integer): string;
begin
  Result := BuildImageTag(List, ImageSrc, AltText, W, H) + LF + BuildMapHtml(List);
end;

function PageHead(const PageTitle, Style: string): string;
begin
  Result := '<!DOCTYPE html>' + LF +
    '<html lang="en">' + LF +
    '<head>' + LF +
    '<meta charset="utf-8">' + LF +
    '<title>' + HtmlEscape(PageTitle) + '</title>' + LF;
  if Style <> '' then
    Result := Result + '<style>' + LF + Style + '</style>' + LF;
  Result := Result + '</head>' + LF + '<body>' + LF;
end;

const
  PageTail = '</body>' + LF + '</html>' + LF;

function BuildMapPage(List: THotspotList; const ImageSrc, PageTitle: string;
  W, H: Integer): string;
begin
  Result := PageHead(PageTitle, '') +
    BuildMapSnippet(List, ImageSrc, PageTitle, W, H) + PageTail;
end;

function BuildSliceTablePage(Grid: TSliceGrid; const Base, Ext, PageTitle: string): string;
var
  R, C: Integer;
begin
  Result := PageHead(PageTitle, 'table.slices { border-collapse: collapse; }' + LF +
    'table.slices td { padding: 0; }' + LF +
    'table.slices img { display: block; border: 0; }' + LF);
  Result := Result + Format('<table class="slices" width="%d">', [Grid.Width]) + LF;
  for R := 0 to Grid.RowCount - 1 do
  begin
    Result := Result + '  <tr>' + LF;
    for C := 0 to Grid.ColCount - 1 do
      Result := Result + Format('    <td><img src="%s" width="%d" height="%d" alt=""></td>',
        [HtmlEscape(Grid.SliceFileName(Base, R, C, Ext)), Grid.ColWidth(C), Grid.RowHeight(R)]) + LF;
    Result := Result + '  </tr>' + LF;
  end;
  Result := Result + '</table>' + LF + PageTail;
end;

function BuildSliceGridPage(Grid: TSliceGrid; const Base, Ext, PageTitle: string): string;
var
  R, C: Integer;
  Cols, Rows: string;
begin
  Cols := '';
  for C := 0 to Grid.ColCount - 1 do
  begin
    if C > 0 then Cols := Cols + ' ';
    Cols := Cols + IntToStr(Grid.ColWidth(C)) + 'px';
  end;
  Rows := '';
  for R := 0 to Grid.RowCount - 1 do
  begin
    if R > 0 then Rows := Rows + ' ';
    Rows := Rows + IntToStr(Grid.RowHeight(R)) + 'px';
  end;
  Result := PageHead(PageTitle,
    '.slices {' + LF +
    '  display: grid;' + LF +
    '  grid-template-columns: ' + Cols + ';' + LF +
    '  grid-template-rows: ' + Rows + ';' + LF +
    Format('  width: %dpx;', [Grid.Width]) + LF +
    '}' + LF +
    '.slices img { display: block; }' + LF);
  Result := Result + '<div class="slices">' + LF;
  for R := 0 to Grid.RowCount - 1 do
    for C := 0 to Grid.ColCount - 1 do
      Result := Result + Format('  <img src="%s" width="%d" height="%d" alt="">',
        [HtmlEscape(Grid.SliceFileName(Base, R, C, Ext)), Grid.ColWidth(C), Grid.RowHeight(R)]) + LF;
  Result := Result + '</div>' + LF + PageTail;
end;

(* ---------- objects -> hotspots ---------- *)

function AlphaBounds(R: TRaster; Threshold: Byte): TIntRect;
var
  X, Y: Integer;
  Row: PPixelArray;
  Found: Boolean;
begin
  Result := IntRect(0, 0, 0, 0);
  Found := False;
  for Y := 0 to R.Height - 1 do
  begin
    Row := R.Scanline(Y);
    for X := 0 to R.Width - 1 do
      if Row^[X].A > Threshold then
      begin
        if not Found then
        begin
          Result := IntRect(X, Y, X + 1, Y + 1);
          Found := True;
        end
        else
        begin
          if X < Result.Left then Result.Left := X;
          if X + 1 > Result.Right then Result.Right := X + 1;
          Result.Bottom := Y + 1;
        end;
      end;
  end;
end;

function AddHotspotsFromObjects(Doc: TImgDocument; List: THotspotList;
  SkipBase: Boolean): Integer;
var
  I, First: Integer;
  O: TImgObject;
  B: TIntRect;
  H: THotspot;
begin
  Result := 0;
  if SkipBase then First := 1 else First := 0;
  for I := Doc.Count - 1 downto First do
  begin
    O := Doc[I];
    if not O.Visible then Continue;
    B := AlphaBounds(O.Raster, 0);
    if RectIsEmpty(B) then Continue;
    B := IntRect(B.Left + O.Left, B.Top + O.Top, B.Right + O.Left, B.Bottom + O.Top);
    B := IntersectIntRect(B, IntRect(0, 0, Doc.Width, Doc.Height));
    if RectIsEmpty(B) then Continue;
    H := List.AddRect(B.Left, B.Top, B.Right, B.Bottom);
    H.Name := O.Name;
    H.Alt := O.Name;
    H.Title := O.Name;
    Inc(Result);
  end;
end;

(* ---------- TSliceGrid ---------- *)

constructor TSliceGrid.Create(AWidth, AHeight: Integer);
begin
  inherited Create;
  FWidth := Max(1, AWidth);
  FHeight := Max(1, AHeight);
end;

procedure TSliceGrid.Normalize(var A: TWebIntArray; Limit: Integer);
var
  I, J, T, N: Integer;
begin
  (* insertion sort, then drop out-of-range values and duplicates *)
  for I := 1 to High(A) do
  begin
    T := A[I];
    J := I - 1;
    while (J >= 0) and (A[J] > T) do
    begin
      A[J + 1] := A[J];
      Dec(J);
    end;
    A[J + 1] := T;
  end;
  N := 0;
  for I := 0 to High(A) do
    if (A[I] > 0) and (A[I] < Limit) and ((N = 0) or (A[N - 1] <> A[I])) then
    begin
      A[N] := A[I];
      Inc(N);
    end;
  SetLength(A, N);
end;

procedure TSliceGrid.SetSize(AWidth, AHeight: Integer);
begin
  FWidth := Max(1, AWidth);
  FHeight := Max(1, AHeight);
  Normalize(FXCuts, FWidth);
  Normalize(FYCuts, FHeight);
end;

procedure TSliceGrid.Clear;
begin
  SetLength(FXCuts, 0);
  SetLength(FYCuts, 0);
end;

function IndexOfValue(const A: TWebIntArray; V: Integer): Integer;
var
  I: Integer;
begin
  for I := 0 to High(A) do
    if A[I] = V then Exit(I);
  Result := -1;
end;

function TSliceGrid.AddXCut(X: Integer): Integer;
var
  N: Integer;
begin
  if (X <= 0) or (X >= FWidth) or (IndexOfValue(FXCuts, X) >= 0) then Exit(-1);
  N := Length(FXCuts);
  SetLength(FXCuts, N + 1);
  FXCuts[N] := X;
  Normalize(FXCuts, FWidth);
  Result := IndexOfValue(FXCuts, X);
end;

function TSliceGrid.AddYCut(Y: Integer): Integer;
var
  N: Integer;
begin
  if (Y <= 0) or (Y >= FHeight) or (IndexOfValue(FYCuts, Y) >= 0) then Exit(-1);
  N := Length(FYCuts);
  SetLength(FYCuts, N + 1);
  FYCuts[N] := Y;
  Normalize(FYCuts, FHeight);
  Result := IndexOfValue(FYCuts, Y);
end;

procedure DeleteAt(var A: TWebIntArray; Index: Integer);
var
  I: Integer;
begin
  if (Index < 0) or (Index > High(A)) then Exit;
  for I := Index to High(A) - 1 do A[I] := A[I + 1];
  SetLength(A, Length(A) - 1);
end;

procedure TSliceGrid.DeleteXCut(Index: Integer);
begin
  DeleteAt(FXCuts, Index);
end;

procedure TSliceGrid.DeleteYCut(Index: Integer);
begin
  DeleteAt(FYCuts, Index);
end;

function TSliceGrid.MoveXCut(Index, X: Integer): Integer;
begin
  Result := -1;
  if (Index < 0) or (Index > High(FXCuts)) then Exit;
  DeleteAt(FXCuts, Index);
  Result := AddXCut(X);
end;

function TSliceGrid.MoveYCut(Index, Y: Integer): Integer;
begin
  Result := -1;
  if (Index < 0) or (Index > High(FYCuts)) then Exit;
  DeleteAt(FYCuts, Index);
  Result := AddYCut(Y);
end;

procedure TSliceGrid.MakeUniform(Cols, Rows: Integer);
var
  I: Integer;
begin
  Clear;
  for I := 1 to Cols - 1 do AddXCut(Round(I * FWidth / Cols));
  for I := 1 to Rows - 1 do AddYCut(Round(I * FHeight / Rows));
end;

function TSliceGrid.XCutCount: Integer;
begin
  Result := Length(FXCuts);
end;

function TSliceGrid.YCutCount: Integer;
begin
  Result := Length(FYCuts);
end;

function TSliceGrid.XCut(Index: Integer): Integer;
begin
  Result := FXCuts[Index];
end;

function TSliceGrid.YCut(Index: Integer): Integer;
begin
  Result := FYCuts[Index];
end;

function TSliceGrid.ColCount: Integer;
begin
  Result := Length(FXCuts) + 1;
end;

function TSliceGrid.RowCount: Integer;
begin
  Result := Length(FYCuts) + 1;
end;

function TSliceGrid.ColLeft(Col: Integer): Integer;
begin
  if Col <= 0 then Result := 0
  else if Col > Length(FXCuts) then Result := FWidth
  else Result := FXCuts[Col - 1];
end;

function TSliceGrid.ColWidth(Col: Integer): Integer;
begin
  Result := ColLeft(Col + 1) - ColLeft(Col);
end;

function TSliceGrid.RowTop(Row: Integer): Integer;
begin
  if Row <= 0 then Result := 0
  else if Row > Length(FYCuts) then Result := FHeight
  else Result := FYCuts[Row - 1];
end;

function TSliceGrid.RowHeight(Row: Integer): Integer;
begin
  Result := RowTop(Row + 1) - RowTop(Row);
end;

function TSliceGrid.CellRect(Row, Col: Integer): TIntRect;
begin
  Result := IntRect(ColLeft(Col), RowTop(Row), ColLeft(Col + 1), RowTop(Row + 1));
end;

function TSliceGrid.FindXCut(X, Tolerance: Integer): Integer;
var
  I, Best: Integer;
begin
  Result := -1;
  Best := Tolerance + 1;
  for I := 0 to High(FXCuts) do
    if Abs(FXCuts[I] - X) < Best then
    begin
      Best := Abs(FXCuts[I] - X);
      Result := I;
    end;
end;

function TSliceGrid.FindYCut(Y, Tolerance: Integer): Integer;
var
  I, Best: Integer;
begin
  Result := -1;
  Best := Tolerance + 1;
  for I := 0 to High(FYCuts) do
    if Abs(FYCuts[I] - Y) < Best then
    begin
      Best := Abs(FYCuts[I] - Y);
      Result := I;
    end;
end;

function TSliceGrid.ExtractSlice(Src: TRaster; Row, Col: Integer): TRaster;
var
  R: TIntRect;
begin
  R := CellRect(Row, Col);
  Result := TRaster.Create(RectWidth(R), RectHeight(R));
  Result.CopyRect(Src, R, 0, 0);
end;

function TSliceGrid.SliceFileName(const Base: string; Row, Col: Integer;
  const Ext: string): string;
var
  E: string;
begin
  E := Ext;
  if (E <> '') and (E[1] <> '.') then E := '.' + E;
  Result := Format('%s_r%d_c%d%s', [Base, Row + 1, Col + 1, LowerCase(E)]);
end;

end.
