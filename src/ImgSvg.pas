unit ImgSvg;

(*
  FMXPaint - SVG import (a pure-Pascal SVG 1.1 rasteriser) and export.

  Import
  - small XML parser (elements, attributes, text, CDATA, comments,
    character and simple internal entities); gzip-compressed .svgz;
  - svg, g, a, switch, defs, symbol, use, path (every command, arcs
    included), rect (rx/ry), circle, ellipse, line, polyline, polygon,
    image (data: URIs with PNG or JPEG, or files next to the SVG), text
    and tspan (basic: one line per element, drawn by an optional font
    callback the app installs; skipped without it);
  - transform attribute, viewBox and preserveAspectRatio (svg, symbol,
    image), nested viewports;
  - fill / stroke paints with fill-rule, stroke-width, joins, caps,
    miter limit, dash arrays and offsets; fill-opacity, stroke-opacity and
    opacity (group opacity through an offscreen layer);
  - linear and radial gradients (gradientUnits, gradientTransform,
    spreadMethod pad/reflect/repeat, focal points, xlink:href inheritance
    of attributes and stops);
  - presentation attributes, the style attribute and <style> sheets with
    type, class, id, universal and descendant / child selectors;
  - CSS colours (#rgb, #rgba, #rrggbb, #rrggbbaa, rgb(), rgba(), hsl(),
    hsla(), the named colours, transparent, currentColor);
  - clip-path (shapes, use and text in clipPath, clipPathUnits) and
    luminance masks;
  - patterns (patternUnits, patternContentUnits, patternTransform, viewBox,
    href inheritance) as fill and stroke paint;
  - markers (marker-start / -mid / -end and the marker shorthand, orient
    auto / auto-start-reverse / angle, markerUnits, refX / refY, viewBox,
    overflow clipping) on path, line, polyline and polygon;
  - textPath (href or path, startOffset, side, text-anchor along the path),
    glyphs drawn one by one along the tangent;
  - filters (filterUnits, primitiveUnits, regions and subregions, in / in2 /
    result, SourceGraphic / SourceAlpha, linearRGB and sRGB) with every
    SVG 1.1 primitive plus feDropShadow; pixel work in ImgSvgFilter.
  Patterns, markers, textPath and the filter driver are in ImgSvgPlus.inc.
  Not supported: CSS animations, BackgroundImage (transparent).

  Output is straight-alpha BGRA (ImgCore.TPixel); drawing happens in 8-bit
  premultiplied RGBA with 16x vertical / exact horizontal anti-aliasing.

  Export
  - every visible object becomes an <image> with an embedded PNG at its
    position, inside a <g> that carries its opacity and CSS mix-blend-mode;
    or the flattened document as a single image.

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

interface

uses
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgZlib, ImgPng, ImgSvgRaster;

type
  TSvgImageDecoder = function(const Data: TBytes): TRaster;
  (* draws Text at SizePx; returns a raster whose alpha is the glyph
     coverage and the distance from its top to the baseline *)
  TSvgTextRenderer = function(const Text, Family: string; SizePx: Double; Bold, Italic: Boolean;
    out Baseline: Double): TRaster;

  TSvgExportOptions = record
    Flatten: Boolean;        (* one image of the composite instead of one per object *)
  end;

var
  SvgJpegDecoder: TSvgImageDecoder = nil;
  SvgTextRenderer: TSvgTextRenderer = nil;

(* size in CSS pixels (96 per inch) from width/height/viewBox; False if the
   data is not an SVG document *)
function SvgIntrinsicSize(const Data: TBytes; out W, H: Double): Boolean;
(* renders at W x H pixels (the viewport is scaled to that size); BaseDir is
   used for relative image references *)
function RenderSvg(const Data: TBytes; W, H: Integer; const BaseDir: string = ''): TRaster;
(* gunzips .svgz data; other data is returned as it is *)
function SvgUnpack(const Data: TBytes): TBytes;
function IsSvgHeader(const Header: TBytes): Boolean;
function LoadSvgDoc(S: TStream): TImgDocument;
(* scale 1 = 96 dpi *)
function LoadSvgScaled(const Data: TBytes; Scale: Double; const BaseDir: string = ''): TImgDocument;

function DefaultSvgExportOptions: TSvgExportOptions;
procedure SaveSvg(Doc: TImgDocument; S: TStream; const Opts: TSvgExportOptions);
procedure SaveSvgDoc(Doc: TImgDocument; S: TStream);
(* gzip-compressed SVG (.svgz) *)
procedure SaveSvgz(Doc: TImgDocument; S: TStream; const Opts: TSvgExportOptions);
procedure SaveSvgzDoc(Doc: TImgDocument; S: TStream);
function SvgBlendModeName(M: TBlendMode): string;
function Base64Encode(const B: TBytes): string;
function Base64Decode(const S: string): TBytes;

implementation

uses
  ImgFile, ImgSvgFilter;

const
  MaxSvgPixels = 16000;
  FlatTol = 0.03;      (* curve flattening tolerance, device pixels *)

(* ====================================================================== *)
(* small helpers                                                          *)
(* ====================================================================== *)

procedure SvgFail(const Msg: string);
begin
  raise EImgFormat.Create('SVG: ' + Msg);
end;

function IsWs(C: Char): Boolean; inline;
begin
  Result := (C = ' ') or (C = #9) or (C = #10) or (C = #13);
end;

(* locale-independent number parser; P is advanced past the number *)
function ParseNum(const S: string; var P: Integer; out V: Double): Boolean;
var
  Start, L, EStart: Integer;
  Neg, ENeg, HasDig: Boolean;
  IntV, Scale: Double;
  E: Integer;
begin
  Result := False;
  V := 0;
  L := Length(S);
  while (P <= L) and (IsWs(S[P]) or (S[P] = ',')) do Inc(P);
  if P > L then Exit;
  Start := P;
  Neg := False;
  if (S[P] = '+') or (S[P] = '-') then
  begin
    Neg := S[P] = '-';
    Inc(P);
  end;
  IntV := 0;
  HasDig := False;
  while (P <= L) and (S[P] >= '0') and (S[P] <= '9') do
  begin
    IntV := IntV * 10 + (Ord(S[P]) - 48);
    HasDig := True;
    Inc(P);
  end;
  if (P <= L) and (S[P] = '.') then
  begin
    Inc(P);
    Scale := 0.1;
    while (P <= L) and (S[P] >= '0') and (S[P] <= '9') do
    begin
      IntV := IntV + (Ord(S[P]) - 48) * Scale;
      Scale := Scale / 10;
      HasDig := True;
      Inc(P);
    end;
  end;
  if not HasDig then
  begin
    P := Start;
    Exit;
  end;
  if (P <= L) and ((S[P] = 'e') or (S[P] = 'E')) then
  begin
    EStart := P;
    Inc(P);
    ENeg := False;
    if (P <= L) and ((S[P] = '+') or (S[P] = '-')) then
    begin
      ENeg := S[P] = '-';
      Inc(P);
    end;
    if (P <= L) and (S[P] >= '0') and (S[P] <= '9') then
    begin
      E := 0;
      while (P <= L) and (S[P] >= '0') and (S[P] <= '9') do
      begin
        if E < 400 then E := E * 10 + (Ord(S[P]) - 48);
        Inc(P);
      end;
      if ENeg then E := -E;
      if E > 300 then E := 300;
      if E < -300 then E := -300;
      IntV := IntV * Power(10, E);
    end
    else
      P := EStart; (* "2em" *)
  end;
  if Neg then V := -IntV else V := IntV;
  Result := True;
end;

function StrToNum(const S: string; Def: Double): Double;
var
  P: Integer;
begin
  P := 1;
  if not ParseNum(S, P, Result) then Result := Def;
end;

function ParseNumList(const S: string): TDoubleArray;
var
  P, N: Integer;
  V: Double;
begin
  Result := nil;
  N := 0;
  P := 1;
  while ParseNum(S, P, V) do
  begin
    if N >= Length(Result) then SetLength(Result, N * 2 + 8);
    Result[N] := V;
    Inc(N);
  end;
  SetLength(Result, N);
end;

function LowerTrim(const S: string): string;
begin
  Result := LowerCase(Trim(S));
end;

const
  B64: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

function Base64Encode(const B: TBytes): string;
var
  I, N, V, K: Integer;
  SB: TStringBuilder;
begin
  N := Length(B);
  SB := TStringBuilder.Create(((N + 2) div 3) * 4 + 4);
  try
    I := 0;
    while I + 2 < N do
    begin
      V := (B[I] shl 16) or (B[I + 1] shl 8) or B[I + 2];
      SB.Append(B64[(V shr 18) + 1]);
      SB.Append(B64[((V shr 12) and 63) + 1]);
      SB.Append(B64[((V shr 6) and 63) + 1]);
      SB.Append(B64[(V and 63) + 1]);
      Inc(I, 3);
    end;
    K := N - I;
    if K = 1 then
    begin
      V := B[I] shl 16;
      SB.Append(B64[(V shr 18) + 1]);
      SB.Append(B64[((V shr 12) and 63) + 1]);
      SB.Append('==');
    end
    else if K = 2 then
    begin
      V := (B[I] shl 16) or (B[I + 1] shl 8);
      SB.Append(B64[(V shr 18) + 1]);
      SB.Append(B64[((V shr 12) and 63) + 1]);
      SB.Append(B64[((V shr 6) and 63) + 1]);
      SB.Append('=');
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function Base64Decode(const S: string): TBytes;
var
  I, N, V, Bits, C: Integer;
  Ch: Char;
begin
  Result := nil;
  SetLength(Result, Length(S) * 3 div 4 + 3);
  N := 0;
  V := 0;
  Bits := 0;
  for I := 1 to Length(S) do
  begin
    Ch := S[I];
    case Ch of
      'A'..'Z': C := Ord(Ch) - Ord('A');
      'a'..'z': C := Ord(Ch) - Ord('a') + 26;
      '0'..'9': C := Ord(Ch) - Ord('0') + 52;
      '+', '-': C := 62;
      '/', '_': C := 63;
      '=': Break;
    else
      Continue;
    end;
    V := (V shl 6) or C;
    Inc(Bits, 6);
    if Bits >= 8 then
    begin
      Dec(Bits, 8);
      Result[N] := (V shr Bits) and $FF;
      Inc(N);
    end;
  end;
  SetLength(Result, N);
end;

(* ====================================================================== *)
(* XML                                                                    *)
(* ====================================================================== *)

type
  TSvgNode = class
  public
    Name: string;           (* local name (an "svg:" prefix is dropped) *)
    Attrs: TStringList;     (* name=value *)
    Children: TObjectList;
    Parent: TSvgNode;
    Text: string;           (* character data directly inside *)
    Props: TStringList;     (* resolved declarations (attributes < CSS < style) *)
    Classes: TStringList;
    constructor Create(AParent: TSvgNode; const AName: string);
    destructor Destroy; override;
    function Attr(const N: string): string;
    function HasAttr(const N: string): Boolean;
    function Child(I: Integer): TSvgNode;
    function Count: Integer;
    function AllText: string;
  end;

constructor TSvgNode.Create(AParent: TSvgNode; const AName: string);
begin
  inherited Create;
  Parent := AParent;
  Name := AName;
  Attrs := TStringList.Create;
  Attrs.NameValueSeparator := #1;
  Children := TObjectList.Create(True);
end;

destructor TSvgNode.Destroy;
begin
  Attrs.Free;
  Children.Free;
  Props.Free;
  Classes.Free;
  inherited;
end;

function TSvgNode.Attr(const N: string): string;
var
  I: Integer;
begin
  I := Attrs.IndexOfName(N);
  if I >= 0 then Result := Attrs.ValueFromIndex[I] else Result := '';
end;

function TSvgNode.HasAttr(const N: string): Boolean;
begin
  Result := Attrs.IndexOfName(N) >= 0;
end;

function TSvgNode.Child(I: Integer): TSvgNode;
begin
  Result := TSvgNode(Children[I]);
end;

function TSvgNode.Count: Integer;
begin
  Result := Children.Count;
end;

function TSvgNode.AllText: string;
var
  I: Integer;
begin
  Result := Text;
  for I := 0 to Count - 1 do
    Result := Result + Child(I).AllText;
end;

type
  TXmlParser = record
    S: string;
    P, L: Integer;
    Entities: TStringList;
  end;

function Utf8BytesToString(const B: TBytes): string;
var
  I, N: Integer;
  C, C2, C3, C4: Integer;
  Cp: Cardinal;
  Buf: array of Cardinal;
begin
  (* decode UTF-8 to code points, then into the native string type *)
  SetLength(Buf, Length(B));
  N := 0;
  I := 0;
  if (Length(B) >= 3) and (B[0] = $EF) and (B[1] = $BB) and (B[2] = $BF) then I := 3;
  while I < Length(B) do
  begin
    C := B[I];
    if C < $80 then
    begin
      Cp := C;
      Inc(I);
    end
    else if (C and $E0 = $C0) and (I + 1 < Length(B)) then
    begin
      C2 := B[I + 1];
      Cp := ((C and $1F) shl 6) or (C2 and $3F);
      Inc(I, 2);
    end
    else if (C and $F0 = $E0) and (I + 2 < Length(B)) then
    begin
      C2 := B[I + 1]; C3 := B[I + 2];
      Cp := ((C and $0F) shl 12) or ((C2 and $3F) shl 6) or (C3 and $3F);
      Inc(I, 3);
    end
    else if (C and $F8 = $F0) and (I + 3 < Length(B)) then
    begin
      C2 := B[I + 1]; C3 := B[I + 2]; C4 := B[I + 3];
      Cp := ((C and $07) shl 18) or ((C2 and $3F) shl 12) or ((C3 and $3F) shl 6) or (C4 and $3F);
      Inc(I, 4);
    end
    else
    begin
      Cp := C; (* Latin-1 fallback *)
      Inc(I);
    end;
    Buf[N] := Cp;
    Inc(N);
  end;
{$IFDEF FPC}
  (* FPC: string is UTF-8 encoded AnsiString in Delphi mode; re-encode *)
  Result := '';
  SetLength(Result, N * 4);
  C := 0;
  for I := 0 to N - 1 do
  begin
    Cp := Buf[I];
    if Cp < $80 then
    begin
      Inc(C); Result[C] := Chr(Cp);
    end
    else if Cp < $800 then
    begin
      Inc(C); Result[C] := Chr($C0 or (Cp shr 6));
      Inc(C); Result[C] := Chr($80 or (Cp and $3F));
    end
    else if Cp < $10000 then
    begin
      Inc(C); Result[C] := Chr($E0 or (Cp shr 12));
      Inc(C); Result[C] := Chr($80 or ((Cp shr 6) and $3F));
      Inc(C); Result[C] := Chr($80 or (Cp and $3F));
    end
    else
    begin
      Inc(C); Result[C] := Chr($F0 or (Cp shr 18));
      Inc(C); Result[C] := Chr($80 or ((Cp shr 12) and $3F));
      Inc(C); Result[C] := Chr($80 or ((Cp shr 6) and $3F));
      Inc(C); Result[C] := Chr($80 or (Cp and $3F));
    end;
  end;
  SetLength(Result, C);
{$ELSE}
  Result := '';
  SetLength(Result, N * 2);
  C := 0;
  for I := 0 to N - 1 do
  begin
    Cp := Buf[I];
    if Cp < $10000 then
    begin
      Inc(C); Result[C] := Char(Cp);
    end
    else
    begin
      Cp := Cp - $10000;
      Inc(C); Result[C] := Char($D800 or (Cp shr 10));
      Inc(C); Result[C] := Char($DC00 or (Cp and $3FF));
    end;
  end;
  SetLength(Result, C);
{$ENDIF}
end;

function CodePointToStr(Cp: Cardinal): string;
begin
{$IFDEF FPC}
  if Cp < $80 then Result := Chr(Cp)
  else if Cp < $800 then Result := Chr($C0 or (Cp shr 6)) + Chr($80 or (Cp and $3F))
  else if Cp < $10000 then
    Result := Chr($E0 or (Cp shr 12)) + Chr($80 or ((Cp shr 6) and $3F)) + Chr($80 or (Cp and $3F))
  else
    Result := Chr($F0 or (Cp shr 18)) + Chr($80 or ((Cp shr 12) and $3F)) +
      Chr($80 or ((Cp shr 6) and $3F)) + Chr($80 or (Cp and $3F));
{$ELSE}
  if Cp < $10000 then Result := Char(Cp)
  else Result := Char($D800 or ((Cp - $10000) shr 10)) + Char($DC00 or ((Cp - $10000) and $3FF));
{$ENDIF}
end;

function DecodeEntities(var X: TXmlParser; const S: string): string;
var
  I, J, K: Integer;
  E: string;
  Cp: Cardinal;
  V: string;
begin
  if Pos('&', S) = 0 then
  begin
    Result := S;
    Exit;
  end;
  Result := '';
  I := 1;
  while I <= Length(S) do
  begin
    if S[I] = '&' then
    begin
      J := I + 1;
      while (J <= Length(S)) and (J - I < 40) and (S[J] <> ';') do Inc(J);
      if (J <= Length(S)) and (S[J] = ';') then
      begin
        E := Copy(S, I + 1, J - I - 1);
        if E = 'amp' then Result := Result + '&'
        else if E = 'lt' then Result := Result + '<'
        else if E = 'gt' then Result := Result + '>'
        else if E = 'quot' then Result := Result + '"'
        else if E = 'apos' then Result := Result + ''''
        else if (Length(E) > 1) and (E[1] = '#') then
        begin
          Cp := 0;
          if (Length(E) > 2) and ((E[2] = 'x') or (E[2] = 'X')) then
          begin
            for K := 3 to Length(E) do
              case E[K] of
                '0'..'9': Cp := Cp * 16 + Cardinal(Ord(E[K]) - 48);
                'a'..'f': Cp := Cp * 16 + Cardinal(Ord(E[K]) - 87);
                'A'..'F': Cp := Cp * 16 + Cardinal(Ord(E[K]) - 55);
              end;
          end
          else
            for K := 2 to Length(E) do
              if (E[K] >= '0') and (E[K] <= '9') then Cp := Cp * 10 + Cardinal(Ord(E[K]) - 48);
          if (Cp > 0) and (Cp < $110000) then Result := Result + CodePointToStr(Cp);
        end
        else if (X.Entities <> nil) and (X.Entities.IndexOfName(E) >= 0) then
        begin
          V := X.Entities.Values[E];
          Result := Result + V;
        end
        else
          Result := Result + '&' + E + ';';
        I := J + 1;
        Continue;
      end;
    end;
    Result := Result + S[I];
    Inc(I);
  end;
end;

function XmlStartsAt(const X: TXmlParser; const T: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  if X.P + Length(T) - 1 > X.L then Exit;
  for I := 1 to Length(T) do
    if X.S[X.P + I - 1] <> T[I] then Exit;
  Result := True;
end;

function XmlFind(const X: TXmlParser; const T: string; From: Integer): Integer;
var
  I, J: Integer;
  Ok: Boolean;
begin
  Result := 0;
  for I := From to X.L - Length(T) + 1 do
    if X.S[I] = T[1] then
    begin
      Ok := True;
      for J := 2 to Length(T) do
        if X.S[I + J - 1] <> T[J] then
        begin
          Ok := False;
          Break;
        end;
      if Ok then
      begin
        Result := I;
        Exit;
      end;
    end;
end;

procedure ParseDoctype(var X: TXmlParser);
var
  E, Q, NameStart: Integer;
  Name, Val: string;
  Quote: Char;
  Depth: Integer;
begin
  (* <!DOCTYPE svg ... [ <!ENTITY name "value"> ... ]> *)
  Depth := 0;
  while X.P <= X.L do
  begin
    if X.S[X.P] = '[' then Inc(Depth)
    else if X.S[X.P] = ']' then Dec(Depth)
    else if (X.S[X.P] = '>') and (Depth <= 0) then
    begin
      Inc(X.P);
      Exit;
    end
    else if XmlStartsAt(X, '<!ENTITY') then
    begin
      Inc(X.P, 8);
      while (X.P <= X.L) and IsWs(X.S[X.P]) do Inc(X.P);
      NameStart := X.P;
      while (X.P <= X.L) and not IsWs(X.S[X.P]) and (X.S[X.P] <> '>') do Inc(X.P);
      Name := Copy(X.S, NameStart, X.P - NameStart);
      while (X.P <= X.L) and IsWs(X.S[X.P]) do Inc(X.P);
      if (X.P <= X.L) and ((X.S[X.P] = '"') or (X.S[X.P] = '''')) then
      begin
        Quote := X.S[X.P];
        Q := X.P + 1;
        E := Q;
        while (E <= X.L) and (X.S[E] <> Quote) do Inc(E);
        Val := Copy(X.S, Q, E - Q);
        if X.Entities = nil then
        begin
          X.Entities := TStringList.Create;
          X.Entities.NameValueSeparator := #1;
        end;
        if (Name <> '') and (X.Entities.Count < 1000) and (Length(Val) < 100000) then
          X.Entities.Add(Name + #1 + Val);
        X.P := E;
      end;
      while (X.P <= X.L) and (X.S[X.P] <> '>') do Inc(X.P);
    end;
    Inc(X.P);
  end;
end;

function StripPrefix(const N: string): string;
begin
  if Copy(N, 1, 4) = 'svg:' then Result := Copy(N, 5, MaxInt) else Result := N;
end;

(* character data after a child element goes into a '#text' node so that
   the text of <text> with <tspan> children keeps its order *)
procedure AddText(Cur: TSvgNode; const T: string);
var
  N: TSvgNode;
begin
  if T = '' then Exit;
  if Cur.Count = 0 then
    Cur.Text := Cur.Text + T
  else
  begin
    N := Cur.Child(Cur.Count - 1);
    if N.Name <> '#text' then
    begin
      N := TSvgNode.Create(Cur, '#text');
      Cur.Children.Add(N);
    end;
    N.Text := N.Text + T;
  end;
end;

function ParseXml(const Src: string): TSvgNode;
var
  X: TXmlParser;
  Cur, Node: TSvgNode;
  Start, E, Depth: Integer;
  Name, AName, AVal: string;
  Quote: Char;
  SelfClose: Boolean;
begin
  X.S := Src;
  X.L := Length(Src);
  X.P := 1;
  X.Entities := nil;
  Result := TSvgNode.Create(nil, '#document');
  Cur := Result;
  Depth := 0;
  try
    while X.P <= X.L do
    begin
      if X.S[X.P] <> '<' then
      begin
        Start := X.P;
        while (X.P <= X.L) and (X.S[X.P] <> '<') do Inc(X.P);
        if Cur <> Result then AddText(Cur, DecodeEntities(X, Copy(X.S, Start, X.P - Start)));
        Continue;
      end;
      if XmlStartsAt(X, '<!--') then
      begin
        E := XmlFind(X, '-->', X.P + 4);
        if E = 0 then Break;
        X.P := E + 3;
        Continue;
      end;
      if XmlStartsAt(X, '<![CDATA[') then
      begin
        E := XmlFind(X, ']]>', X.P + 9);
        if E = 0 then E := X.L + 1;
        if Cur <> Result then AddText(Cur, Copy(X.S, X.P + 9, E - X.P - 9));
        X.P := E + 3;
        Continue;
      end;
      if XmlStartsAt(X, '<!DOCTYPE') then
      begin
        Inc(X.P, 9);
        ParseDoctype(X);
        Continue;
      end;
      if XmlStartsAt(X, '<?') or XmlStartsAt(X, '<!') then
      begin
        E := XmlFind(X, '>', X.P + 2);
        if E = 0 then Break;
        X.P := E + 1;
        Continue;
      end;
      if XmlStartsAt(X, '</') then
      begin
        E := XmlFind(X, '>', X.P + 2);
        if E = 0 then Break;
        X.P := E + 1;
        if Cur.Parent <> nil then
        begin
          Cur := Cur.Parent;
          Dec(Depth);
        end;
        Continue;
      end;
      (* start tag *)
      Inc(X.P);
      Start := X.P;
      while (X.P <= X.L) and not IsWs(X.S[X.P]) and (X.S[X.P] <> '>') and (X.S[X.P] <> '/') do Inc(X.P);
      Name := StripPrefix(Copy(X.S, Start, X.P - Start));
      Node := TSvgNode.Create(Cur, Name);
      Cur.Children.Add(Node);
      SelfClose := False;
      while X.P <= X.L do
      begin
        while (X.P <= X.L) and IsWs(X.S[X.P]) do Inc(X.P);
        if X.P > X.L then Break;
        if X.S[X.P] = '>' then
        begin
          Inc(X.P);
          Break;
        end;
        if XmlStartsAt(X, '/>') then
        begin
          Inc(X.P, 2);
          SelfClose := True;
          Break;
        end;
        Start := X.P;
        while (X.P <= X.L) and not IsWs(X.S[X.P]) and (X.S[X.P] <> '=') and (X.S[X.P] <> '>') and
          (X.S[X.P] <> '/') do Inc(X.P);
        AName := Copy(X.S, Start, X.P - Start);
        if AName = '' then
        begin
          Inc(X.P);
          Continue;
        end;
        while (X.P <= X.L) and IsWs(X.S[X.P]) do Inc(X.P);
        AVal := '';
        if (X.P <= X.L) and (X.S[X.P] = '=') then
        begin
          Inc(X.P);
          while (X.P <= X.L) and IsWs(X.S[X.P]) do Inc(X.P);
          if (X.P <= X.L) and ((X.S[X.P] = '"') or (X.S[X.P] = '''')) then
          begin
            Quote := X.S[X.P];
            Inc(X.P);
            Start := X.P;
            while (X.P <= X.L) and (X.S[X.P] <> Quote) do Inc(X.P);
            AVal := Copy(X.S, Start, X.P - Start);
            Inc(X.P);
          end
          else
          begin
            Start := X.P;
            while (X.P <= X.L) and not IsWs(X.S[X.P]) and (X.S[X.P] <> '>') do Inc(X.P);
            AVal := Copy(X.S, Start, X.P - Start);
          end;
        end;
        AVal := DecodeEntities(X, AVal);
        if Node.Attrs.IndexOfName(AName) < 0 then Node.Attrs.Add(AName + #1 + AVal);
      end;
      if not SelfClose then
      begin
        if Depth > 256 then SvgFail('elements nested too deeply');
        Cur := Node;
        Inc(Depth);
      end;
    end;
  finally
    X.Entities.Free;
  end;
end;

(* ====================================================================== *)
(* CSS                                                                    *)
(* ====================================================================== *)

type
  TCssRule = class
    Selector: string;      (* one selector of a list *)
    Specificity: Integer;
    Order: Integer;
    Decls: TStringList;    (* name=value *)
    destructor Destroy; override;
  end;

destructor TCssRule.Destroy;
begin
  Decls.Free;
  inherited;
end;

procedure ParseDecls(const S: string; Dest: TStringList);
var
  Parts: TStringList;
  I, P: Integer;
  Item, N, V: string;
begin
  Parts := TStringList.Create;
  try
    (* split on ';' outside parentheses / quotes *)
    Item := '';
    P := 0;
    for I := 1 to Length(S) do
    begin
      if S[I] = '(' then Inc(P)
      else if S[I] = ')' then Dec(P);
      if (S[I] = ';') and (P <= 0) then
      begin
        Parts.Add(Item);
        Item := '';
      end
      else
        Item := Item + S[I];
    end;
    Parts.Add(Item);
    for I := 0 to Parts.Count - 1 do
    begin
      P := Pos(':', Parts[I]);
      if P = 0 then Continue;
      N := LowerTrim(Copy(Parts[I], 1, P - 1));
      V := Trim(Copy(Parts[I], P + 1, MaxInt));
      P := Pos('!important', LowerCase(V));
      if P > 0 then V := Trim(Copy(V, 1, P - 1));
      if (N <> '') and (V <> '') then Dest.Values[N] := V;
    end;
  finally
    Parts.Free;
  end;
end;

function SelectorSpecificity(const Sel: string): Integer;
var
  I: Integer;
  InWord: Boolean;
begin
  Result := 0;
  InWord := False;
  for I := 1 to Length(Sel) do
  begin
    case Sel[I] of
      '#': begin Inc(Result, 100); InWord := True; end;
      '.', '[', ':': begin Inc(Result, 10); InWord := True; end;
      ' ', '>', '+', '~', ',': InWord := False;
      '*': InWord := True;
    else
      if not InWord then
      begin
        Inc(Result, 1);
        InWord := True;
      end;
    end;
  end;
end;

procedure ParseCss(const S: string; Rules: TObjectList);
var
  I, J, K, Order: Integer;
  Sel, Body: string;
  Sels: TStringList;
  R: TCssRule;
  Clean: string;
begin
  (* drop comments *)
  Clean := S;
  I := Pos('/*', Clean);
  while I > 0 do
  begin
    J := I + 2;
    while (J < Length(Clean)) and not ((Clean[J] = '*') and (Clean[J + 1] = '/')) do Inc(J);
    Delete(Clean, I, J - I + 2);
    I := Pos('/*', Clean);
  end;
  Order := Rules.Count;
  I := 1;
  Sels := TStringList.Create;
  try
    while I <= Length(Clean) do
    begin
      J := I;
      while (J <= Length(Clean)) and (Clean[J] <> '{') do Inc(J);
      if J > Length(Clean) then Break;
      Sel := Trim(Copy(Clean, I, J - I));
      K := J + 1;
      while (K <= Length(Clean)) and (Clean[K] <> '}') do Inc(K);
      Body := Copy(Clean, J + 1, K - J - 1);
      I := K + 1;
      if (Sel = '') or (Sel[1] = '@') then Continue;  (* @media, @font-face ... *)
      Sels.Clear;
      Sels.Delimiter := ',';
      Sels.StrictDelimiter := True;
      Sels.DelimitedText := Sel;
      for K := 0 to Sels.Count - 1 do
      begin
        if Trim(Sels[K]) = '' then Continue;
        R := TCssRule.Create;
        R.Selector := Trim(Sels[K]);
        R.Specificity := SelectorSpecificity(R.Selector);
        R.Order := Order;
        Inc(Order);
        R.Decls := TStringList.Create;
        ParseDecls(Body, R.Decls);
        Rules.Add(R);
      end;
    end;
  finally
    Sels.Free;
  end;
end;

function NodeClasses(N: TSvgNode): TStringList;
var
  S: string;
begin
  if N.Classes = nil then
  begin
    N.Classes := TStringList.Create;
    N.Classes.Delimiter := ' ';
    S := StringReplace(Trim(N.Attr('class')), #9, ' ', [rfReplaceAll]);
    N.Classes.DelimitedText := S;
  end;
  Result := N.Classes;
end;

(* compound selector like rect.a#b or * or .c *)
function MatchCompound(N: TSvgNode; const C: string): Boolean;
var
  I, J: Integer;
  Part, TypeName: string;
  Kind: Char;
begin
  Result := False;
  if (C = '') then Exit;
  I := 1;
  (* type name *)
  J := I;
  while (J <= Length(C)) and not CharInSet(C[J], ['.', '#', '[', ':']) do Inc(J);
  TypeName := Copy(C, I, J - I);
  if (TypeName <> '') and (TypeName <> '*') and (StripPrefix(TypeName) <> N.Name) then Exit;
  I := J;
  while I <= Length(C) do
  begin
    Kind := C[I];
    J := I + 1;
    if Kind = '[' then
    begin
      while (J <= Length(C)) and (C[J] <> ']') do Inc(J);
      Part := Copy(C, I + 1, J - I - 1);
      Inc(J);
      (* [attr] or [attr=value] *)
      if Pos('=', Part) > 0 then
      begin
        if N.Attr(Trim(Copy(Part, 1, Pos('=', Part) - 1))) <>
          StringReplace(StringReplace(Trim(Copy(Part, Pos('=', Part) + 1, MaxInt)), '"', '', [rfReplaceAll]),
          '''', '', [rfReplaceAll]) then Exit;
      end
      else if not N.HasAttr(Trim(Part)) then Exit;
    end
    else
    begin
      while (J <= Length(C)) and not CharInSet(C[J], ['.', '#', '[', ':']) do Inc(J);
      Part := Copy(C, I + 1, J - I - 1);
      case Kind of
        '.': if NodeClasses(N).IndexOf(Part) < 0 then Exit;
        '#': if N.Attr('id') <> Part then Exit;
        ':':
          begin
            if Part = 'first-child' then
            begin
              if (N.Parent = nil) or (N.Parent.Children.IndexOf(N) <> 0) then Exit;
            end
            else if Part <> 'root' then Exit;  (* hover etc. never match *)
          end;
      end;
    end;
    I := J;
  end;
  Result := True;
end;

function MatchSelector(N: TSvgNode; const Sel: string): Boolean;
var
  Parts: TStringList;
  I: Integer;
  S, Tok: string;
  Cur: TSvgNode;
  Child: Boolean;
begin
  (* split into compounds and combinators (descendant ' ' and child '>') *)
  S := StringReplace(Sel, '>', ' > ', [rfReplaceAll]);
  Parts := TStringList.Create;
  try
    Parts.Delimiter := ' ';
    Parts.DelimitedText := S;
    for I := Parts.Count - 1 downto 0 do
      if Trim(Parts[I]) = '' then Parts.Delete(I);
    Result := False;
    if Parts.Count = 0 then Exit;
    if not MatchCompound(N, Parts[Parts.Count - 1]) then Exit;
    Cur := N;
    I := Parts.Count - 2;
    while I >= 0 do
    begin
      Tok := Parts[I];
      Child := False;
      if Tok = '>' then
      begin
        Child := True;
        Dec(I);
        if I < 0 then Exit;
        Tok := Parts[I];
      end
      else if (Tok = '+') or (Tok = '~') then Exit; (* sibling combinators: not supported *)
      if Child then
      begin
        Cur := Cur.Parent;
        if (Cur = nil) or not MatchCompound(Cur, Tok) then Exit;
      end
      else
      begin
        Cur := Cur.Parent;
        while (Cur <> nil) and not MatchCompound(Cur, Tok) do Cur := Cur.Parent;
        if Cur = nil then Exit;
      end;
      Dec(I);
    end;
    Result := True;
  finally
    Parts.Free;
  end;
end;

const
  PresentationAttrs: array[0..41] of string = ('fill', 'fill-opacity', 'fill-rule', 'stroke',
    'stroke-width', 'stroke-linecap', 'stroke-linejoin', 'stroke-miterlimit', 'stroke-dasharray',
    'stroke-dashoffset', 'stroke-opacity', 'opacity', 'color', 'display', 'visibility',
    'clip-path', 'clip-rule', 'mask', 'stop-color', 'stop-opacity', 'font-family', 'font-size',
    'font-weight', 'font-style', 'text-anchor', 'mix-blend-mode', 'overflow', 'font',
    'dominant-baseline', 'alignment-baseline', 'letter-spacing', 'transform', 'paint-order',
    'vector-effect',
    (* ---- svgplus ---- *)
    'marker-start', 'marker-mid', 'marker-end', 'filter', 'flood-color', 'flood-opacity',
    'lighting-color', 'color-interpolation-filters');

procedure ResolveProps(Root: TSvgNode; Rules: TObjectList);
  procedure Walk(N: TSvgNode);
  var
    I, K: Integer;
    R: TCssRule;
    V: string;
  begin
    N.Props := TStringList.Create;
    for I := 0 to High(PresentationAttrs) do
      if (PresentationAttrs[I] <> 'transform') and N.HasAttr(PresentationAttrs[I]) then
        N.Props.Values[PresentationAttrs[I]] := Trim(N.Attr(PresentationAttrs[I]));
    (* Rules are sorted by specificity, then order *)
    for I := 0 to Rules.Count - 1 do
    begin
      R := TCssRule(Rules[I]);
      if MatchSelector(N, R.Selector) then
        for K := 0 to R.Decls.Count - 1 do
          N.Props.Values[R.Decls.Names[K]] := R.Decls.ValueFromIndex[K];
    end;
    V := N.Attr('style');
    if V <> '' then ParseDecls(V, N.Props);
    for I := 0 to N.Count - 1 do Walk(N.Child(I));
  end;
begin
  Walk(Root);
end;

function CompareRules(A, B: Pointer): Integer;
begin
  Result := TCssRule(A).Specificity - TCssRule(B).Specificity;
  if Result = 0 then Result := TCssRule(A).Order - TCssRule(B).Order;
end;

(* ====================================================================== *)
(* colours                                                                *)
(* ====================================================================== *)

const
  NamedColors: string =
    'aliceblue:f0f8ff,antiquewhite:faebd7,aqua:00ffff,aquamarine:7fffd4,azure:f0ffff,' +
    'beige:f5f5dc,bisque:ffe4c4,black:000000,blanchedalmond:ffebcd,blue:0000ff,' +
    'blueviolet:8a2be2,brown:a52a2a,burlywood:deb887,cadetblue:5f9ea0,chartreuse:7fff00,' +
    'chocolate:d2691e,coral:ff7f50,cornflowerblue:6495ed,cornsilk:fff8dc,crimson:dc143c,' +
    'cyan:00ffff,darkblue:00008b,darkcyan:008b8b,darkgoldenrod:b8860b,darkgray:a9a9a9,' +
    'darkgreen:006400,darkgrey:a9a9a9,darkkhaki:bdb76b,darkmagenta:8b008b,' +
    'darkolivegreen:556b2f,darkorange:ff8c00,darkorchid:9932cc,darkred:8b0000,' +
    'darksalmon:e9967a,darkseagreen:8fbc8f,darkslateblue:483d8b,darkslategray:2f4f4f,' +
    'darkslategrey:2f4f4f,darkturquoise:00ced1,darkviolet:9400d3,deeppink:ff1493,' +
    'deepskyblue:00bfff,dimgray:696969,dimgrey:696969,dodgerblue:1e90ff,firebrick:b22222,' +
    'floralwhite:fffaf0,forestgreen:228b22,fuchsia:ff00ff,gainsboro:dcdcdc,ghostwhite:f8f8ff,' +
    'gold:ffd700,goldenrod:daa520,gray:808080,grey:808080,green:008000,greenyellow:adff2f,' +
    'honeydew:f0fff0,hotpink:ff69b4,indianred:cd5c5c,indigo:4b0082,ivory:fffff0,khaki:f0e68c,' +
    'lavender:e6e6fa,lavenderblush:fff0f5,lawngreen:7cfc00,lemonchiffon:fffacd,' +
    'lightblue:add8e6,lightcoral:f08080,lightcyan:e0ffff,lightgoldenrodyellow:fafad2,' +
    'lightgray:d3d3d3,lightgreen:90ee90,lightgrey:d3d3d3,lightpink:ffb6c1,lightsalmon:ffa07a,' +
    'lightseagreen:20b2aa,lightskyblue:87cefa,lightslategray:778899,lightslategrey:778899,' +
    'lightsteelblue:b0c4de,lightyellow:ffffe0,lime:00ff00,limegreen:32cd32,linen:faf0e6,' +
    'magenta:ff00ff,maroon:800000,mediumaquamarine:66cdaa,mediumblue:0000cd,' +
    'mediumorchid:ba55d3,mediumpurple:9370db,mediumseagreen:3cb371,mediumslateblue:7b68ee,' +
    'mediumspringgreen:00fa9a,mediumturquoise:48d1cc,mediumvioletred:c71585,' +
    'midnightblue:191970,mintcream:f5fffa,mistyrose:ffe4e1,moccasin:ffe4b5,' +
    'navajowhite:ffdead,navy:000080,oldlace:fdf5e6,olive:808000,olivedrab:6b8e23,' +
    'orange:ffa500,orangered:ff4500,orchid:da70d6,palegoldenrod:eee8aa,palegreen:98fb98,' +
    'paleturquoise:afeeee,palevioletred:db7093,papayawhip:ffefd5,peachpuff:ffdab9,peru:cd853f,' +
    'pink:ffc0cb,plum:dda0dd,powderblue:b0e0e6,purple:800080,rebeccapurple:663399,red:ff0000,' +
    'rosybrown:bc8f8f,royalblue:4169e1,saddlebrown:8b4513,salmon:fa8072,sandybrown:f4a460,' +
    'seagreen:2e8b57,seashell:fff5ee,sienna:a0522d,silver:c0c0c0,skyblue:87ceeb,' +
    'slateblue:6a5acd,slategray:708090,slategrey:708090,snow:fffafa,springgreen:00ff7f,' +
    'steelblue:4682b4,tan:d2b48c,teal:008080,thistle:d8bfd8,tomato:ff6347,turquoise:40e0d0,' +
    'violet:ee82ee,wheat:f5deb3,white:ffffff,whitesmoke:f5f5f5,yellow:ffff00,yellowgreen:9acd32';

var
  ColorTable: TStringList = nil;

function HexDigit(C: Char): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - 48;
    'a'..'f': Result := Ord(C) - 87;
    'A'..'F': Result := Ord(C) - 55;
  else
    Result := -1;
  end;
end;

type
  TSvgColor = record
    R, G, B: Byte;
    A: Double;      (* 0..1 *)
  end;

function SvgColor(R, G, B: Byte; A: Double): TSvgColor;
begin
  Result.R := R; Result.G := G; Result.B := B; Result.A := A;
end;

function ParseFuncArgs(const S: string; out Args: TDoubleArray; out Pct: TBoolArray): Integer;
var
  P, N: Integer;
  V: Double;
begin
  Args := nil;
  Pct := nil;
  SetLength(Args, 8);
  SetLength(Pct, 8);
  N := 0;
  P := 1;
  while (N < 8) and ParseNum(S, P, V) do
  begin
    Args[N] := V;
    Pct[N] := (P <= Length(S)) and (S[P] = '%');
    if Pct[N] then Inc(P);
    (* skip units like deg and separators like '/' *)
    while (P <= Length(S)) and CharInSet(S[P], ['a'..'z', 'A'..'Z', '/']) do Inc(P);
    Inc(N);
  end;
  Result := N;
end;

function HueToRgbF(P, Q, T: Double): Double;
begin
  if T < 0 then T := T + 1;
  if T > 1 then T := T - 1;
  if T < 1 / 6 then Result := P + (Q - P) * 6 * T
  else if T < 1 / 2 then Result := Q
  else if T < 2 / 3 then Result := P + (Q - P) * (2 / 3 - T) * 6
  else Result := P;
end;

function ParseColor(const S0: string; out C: TSvgColor; out IsCurrent: Boolean): Boolean;
var
  S, Inner, Hex: string;
  I, N, P: Integer;
  D: array[0..7] of Integer;
  Args: TDoubleArray;
  Pct: TBoolArray;
  H, Sat, L, Q, PP: Double;
  function Comp(K: Integer): Byte;
  begin
    if Pct[K] then Comp := ClampF255(Args[K] * 2.55) else Comp := ClampF255(Args[K]);
  end;
  function AlphaArg(K: Integer): Double;
  begin
    if K >= N then AlphaArg := 1
    else if Pct[K] then AlphaArg := EnsureRange(Args[K] / 100, 0, 1)
    else AlphaArg := EnsureRange(Args[K], 0, 1);
  end;
begin
  Result := False;
  IsCurrent := False;
  C := SvgColor(0, 0, 0, 1);
  S := LowerTrim(S0);
  if S = '' then Exit;
  if S = 'currentcolor' then
  begin
    IsCurrent := True;
    Result := True;
    Exit;
  end;
  if S = 'transparent' then
  begin
    C := SvgColor(0, 0, 0, 0);
    Result := True;
    Exit;
  end;
  if S[1] = '#' then
  begin
    Hex := Copy(S, 2, MaxInt);
    N := Length(Hex);
    if not (N in [3, 4, 6, 8]) then Exit;
    for I := 1 to N do
    begin
      D[I - 1] := HexDigit(Hex[I]);
      if D[I - 1] < 0 then Exit;
    end;
    case N of
      3, 4:
        begin
          C := SvgColor(D[0] * 17, D[1] * 17, D[2] * 17, 1);
          if N = 4 then C.A := D[3] * 17 / 255;
        end;
      6, 8:
        begin
          C := SvgColor(D[0] * 16 + D[1], D[2] * 16 + D[3], D[4] * 16 + D[5], 1);
          if N = 8 then C.A := (D[6] * 16 + D[7]) / 255;
        end;
    end;
    Result := True;
    Exit;
  end;
  P := Pos('(', S);
  if P > 0 then
  begin
    Inner := Copy(S, P + 1, MaxInt);
    if Pos(')', Inner) > 0 then Inner := Copy(Inner, 1, Pos(')', Inner) - 1);
    N := ParseFuncArgs(Inner, Args, Pct);
    if (Copy(S, 1, 3) = 'rgb') and (N >= 3) then
    begin
      C := SvgColor(Comp(0), Comp(1), Comp(2), AlphaArg(3));
      Result := True;
    end
    else if (Copy(S, 1, 3) = 'hsl') and (N >= 3) then
    begin
      H := Args[0] / 360;
      H := H - Floor(H);
      Sat := EnsureRange(Args[1] / 100, 0, 1);
      L := EnsureRange(Args[2] / 100, 0, 1);
      if Sat = 0 then
        C := SvgColor(ClampF255(L * 255), ClampF255(L * 255), ClampF255(L * 255), AlphaArg(3))
      else
      begin
        if L < 0.5 then Q := L * (1 + Sat) else Q := L + Sat - L * Sat;
        PP := 2 * L - Q;
        C := SvgColor(ClampF255(HueToRgbF(PP, Q, H + 1 / 3) * 255), ClampF255(HueToRgbF(PP, Q, H) * 255),
          ClampF255(HueToRgbF(PP, Q, H - 1 / 3) * 255), AlphaArg(3));
      end;
      Result := True;
    end;
    Exit;
  end;
  if ColorTable = nil then
  begin
    ColorTable := TStringList.Create;
    ColorTable.NameValueSeparator := ':';
    ColorTable.Delimiter := ',';
    ColorTable.StrictDelimiter := True;
    ColorTable.DelimitedText := NamedColors;
    ColorTable.Sorted := True;
  end;
  I := ColorTable.IndexOfName(S);
  if I < 0 then Exit;
  Hex := ColorTable.ValueFromIndex[I];
  C := SvgColor(HexDigit(Hex[1]) * 16 + HexDigit(Hex[2]), HexDigit(Hex[3]) * 16 + HexDigit(Hex[4]),
    HexDigit(Hex[5]) * 16 + HexDigit(Hex[6]), 1);
  Result := True;
end;

(* ====================================================================== *)
(* canvas                                                                 *)
(* ====================================================================== *)

type
  TPremul = packed record
    R, G, B, A: Byte;
  end;
  TPremulArray = array of TPremul;

  TCanvas8 = class
  public
    W, H: Integer;
    Px: TPremulArray;
    (* painted region (for cheap compositing) *)
    DX0, DY0, DX1, DY1: Integer;
    constructor Create(AW, AH: Integer);
    procedure Touch(X0, Y0, X1, Y1: Integer);
  end;

constructor TCanvas8.Create(AW, AH: Integer);
begin
  inherited Create;
  W := AW;
  H := AH;
  SetLength(Px, W * H);
  if Length(Px) > 0 then FillChar(Px[0], Length(Px) * 4, 0);
  DX0 := W; DY0 := H; DX1 := 0; DY1 := 0;
end;

procedure TCanvas8.Touch(X0, Y0, X1, Y1: Integer);
begin
  if X0 < DX0 then DX0 := Max(0, X0);
  if Y0 < DY0 then DY0 := Max(0, Y0);
  if X1 > DX1 then DX1 := Min(W, X1);
  if Y1 > DY1 then DY1 := Min(H, Y1);
end;

type
  TPaintKind = (ptNone, ptSolid, ptLinear, ptRadial, ptPattern);

  (* ---- svgplus ---- *)
  (* one rendered pattern tile; the paint repeats it *)
  TPatternTile = class
  public
    W, H: Integer;
    Px: TPremulArray;
    Inv: TAffine;                  (* device -> tile pixels *)
    Op: Integer;                   (* opacity 0..255 *)
  end;
  (* ---- end svgplus ---- *)

  TPaint = record
    Kind: TPaintKind;
    Color: TPremul;                (* solid, premultiplied *)
    Lut: array[0..255] of TPremul; (* gradients *)
    Inv: TAffine;                  (* device -> gradient space *)
    X1, Y1, X2, Y2: Double;        (* linear *)
    CX, CY, R, FX, FY: Double;     (* radial *)
    Spread: Integer;               (* 0 pad, 1 reflect, 2 repeat *)
    Tile: TPatternTile;            (* pattern (owned; see FreePaint) *)
  end;

procedure FreePaint(var P: TPaint);
begin
  if P.Kind = ptPattern then FreeAndNil(P.Tile);
  P.Tile := nil;
end;

(* bilinear, wrapping sample of a pattern tile at device pixel X, Y *)
function PatternAt(T: TPatternTile; X, Y: Integer): TPremul;
var
  U, V, FX, FY, W00, W10, W01, W11: Double;
  X0, Y0, X1, Y1: Integer;
  P00, P10, P01, P11: TPremul;
begin
  AffApply(T.Inv, X + 0.5, Y + 0.5, U, V);
  U := U - 0.5;
  V := V - 0.5;
  X0 := Floor(U);
  Y0 := Floor(V);
  FX := U - X0;
  FY := V - Y0;
  X0 := X0 mod T.W; if X0 < 0 then Inc(X0, T.W);
  Y0 := Y0 mod T.H; if Y0 < 0 then Inc(Y0, T.H);
  X1 := X0 + 1; if X1 >= T.W then X1 := 0;
  Y1 := Y0 + 1; if Y1 >= T.H then Y1 := 0;
  P00 := T.Px[Y0 * T.W + X0];
  P10 := T.Px[Y0 * T.W + X1];
  P01 := T.Px[Y1 * T.W + X0];
  P11 := T.Px[Y1 * T.W + X1];
  W00 := (1 - FX) * (1 - FY) * T.Op / 255;
  W10 := FX * (1 - FY) * T.Op / 255;
  W01 := (1 - FX) * FY * T.Op / 255;
  W11 := FX * FY * T.Op / 255;
  Result.R := Min(255, Round(P00.R * W00 + P10.R * W10 + P01.R * W01 + P11.R * W11));
  Result.G := Min(255, Round(P00.G * W00 + P10.G * W10 + P01.G * W01 + P11.G * W11));
  Result.B := Min(255, Round(P00.B * W00 + P10.B * W10 + P01.B * W01 + P11.B * W11));
  Result.A := Min(255, Round(P00.A * W00 + P10.A * W10 + P01.A * W01 + P11.A * W11));
end;

function PremulOf(const C: TSvgColor; Opacity: Double): TPremul;
var
  A: Double;
begin
  A := EnsureRange(C.A * Opacity, 0, 1);
  Result.A := Round(A * 255);
  Result.R := Round(C.R * A);
  Result.G := Round(C.G * A);
  Result.B := Round(C.B * A);
end;

function SpreadT(T: Double; Spread: Integer): Double;
begin
  case Spread of
    1:
      begin
        T := Abs(T);
        T := T - 2 * Floor(T / 2);
        if T > 1 then T := 2 - T;
      end;
    2: T := T - Floor(T);
  else
    if T < 0 then T := 0;
    if T > 1 then T := 1;
  end;
  Result := T;
end;

function GradientT(const P: TPaint; X, Y: Double): Double;
var
  GX, GY, DX, DY, L2, A, B, C, Disc, FXr, FYr: Double;
begin
  AffApply(P.Inv, X, Y, GX, GY);
  if P.Kind = ptLinear then
  begin
    DX := P.X2 - P.X1;
    DY := P.Y2 - P.Y1;
    L2 := DX * DX + DY * DY;
    if L2 < 1E-18 then Result := 1
    else Result := ((GX - P.X1) * DX + (GY - P.Y1) * DY) / L2;
  end
  else
  begin
    (* focal radial: find t with |G - F| = t * |E - F| where E on circle *)
    FXr := P.FX;
    FYr := P.FY;
    DX := GX - FXr;
    DY := GY - FYr;
    if P.R <= 1E-12 then
    begin
      Result := 1;
      Exit;
    end;
    (* solve |F + s*(D) - C| = R for s>0, t = 1/s *)
    A := DX * DX + DY * DY;
    if A < 1E-18 then
    begin
      Result := 0;
      Exit;
    end;
    B := 2 * (DX * (FXr - P.CX) + DY * (FYr - P.CY));
    C := Sqr(FXr - P.CX) + Sqr(FYr - P.CY) - P.R * P.R;
    Disc := B * B - 4 * A * C;
    if Disc < 0 then Disc := 0;
    A := (-B + Sqrt(Disc)) / (2 * A);
    if A <= 1E-12 then Result := 1 else Result := 1 / A;
  end;
  Result := SpreadT(Result, P.Spread);
end;

function PaintAt(const P: TPaint; X, Y: Integer): TPremul; inline;
var
  T: Double;
begin
  if P.Kind = ptSolid then
    Result := P.Color
  else if P.Kind = ptPattern then
    Result := PatternAt(P.Tile, X, Y)
  else
  begin
    T := GradientT(P, X + 0.5, Y + 0.5);
    Result := P.Lut[Round(T * 255)];
  end;
end;

(* src-over of a premultiplied colour scaled by Cov (0..255) *)
procedure BlendPremul(var D: TPremul; const S: TPremul; Cov: Integer); inline;
var
  SA, SR, SG, SB, Inv: Integer;
begin
  if Cov >= 255 then
  begin
    SA := S.A; SR := S.R; SG := S.G; SB := S.B;
  end
  else
  begin
    SA := (S.A * Cov + 127) div 255;
    SR := (S.R * Cov + 127) div 255;
    SG := (S.G * Cov + 127) div 255;
    SB := (S.B * Cov + 127) div 255;
  end;
  if SA = 0 then Exit;
  if SA = 255 then
  begin
    D.R := SR; D.G := SG; D.B := SB; D.A := 255;
    Exit;
  end;
  Inv := 255 - SA;
  D.R := SR + (D.R * Inv + 127) div 255;
  D.G := SG + (D.G * Inv + 127) div 255;
  D.B := SB + (D.B * Inv + 127) div 255;
  D.A := SA + (D.A * Inv + 127) div 255;
end;

(* Clip: optional full-size coverage plane (nil = none) *)
procedure FillMask(C: TCanvas8; const M: TAlphaMask; const P: TPaint; const Clip: TByteArr);
var
  X, Y, Cov: Integer;
  Row: Integer;
begin
  if (P.Kind = ptNone) or (M.W <= 0) or (M.H <= 0) then Exit;
  for Y := 0 to M.H - 1 do
  begin
    Row := (M.Y0 + Y) * C.W;
    for X := 0 to M.W - 1 do
    begin
      Cov := M.Data[Y * M.W + X];
      if Cov = 0 then Continue;
      if Clip <> nil then
      begin
        Cov := (Cov * Clip[Row + M.X0 + X] + 127) div 255;
        if Cov = 0 then Continue;
      end;
      BlendPremul(C.Px[Row + M.X0 + X], PaintAt(P, M.X0 + X, M.Y0 + Y), Cov);
    end;
  end;
  C.Touch(M.X0, M.Y0, M.X0 + M.W, M.Y0 + M.H);
end;

(* composites Src onto Dst with Opacity and optional clip / mask planes *)
procedure CompositeLayer(Dst, Src: TCanvas8; Opacity: Double; const Clip, MaskPlane: TByteArr);
var
  X, Y, I, Cov, Op: Integer;
  S: TPremul;
begin
  if Src.DX1 <= Src.DX0 then Exit;
  Op := Round(EnsureRange(Opacity, 0, 1) * 255);
  if Op = 0 then Exit;
  for Y := Src.DY0 to Src.DY1 - 1 do
    for X := Src.DX0 to Src.DX1 - 1 do
    begin
      I := Y * Src.W + X;
      S := Src.Px[I];
      if S.A = 0 then Continue;
      Cov := Op;
      if Clip <> nil then Cov := (Cov * Clip[I] + 127) div 255;
      if MaskPlane <> nil then Cov := (Cov * MaskPlane[I] + 127) div 255;
      if Cov = 0 then Continue;
      BlendPremul(Dst.Px[I], S, Cov);
    end;
  Dst.Touch(Src.DX0, Src.DY0, Src.DX1, Src.DY1);
end;

(* ====================================================================== *)
(* renderer                                                               *)
(* ====================================================================== *)

type
  TSvgPaintSpec = record
    None: Boolean;
    IsCurrent: Boolean;
    Url: string;
    Color: TSvgColor;
    HasFallback: Boolean;
    Fallback: TSvgColor;
    FallbackNone: Boolean;
  end;

  TSvgStyle = record
    Fill, Stroke: TSvgPaintSpec;
    FillOpacity, StrokeOpacity: Double;
    FillEvenOdd, ClipEvenOdd: Boolean;
    StrokeWidth: string;      (* resolved at use (percentages) *)
    Cap: TLineCap;
    Join: TLineJoin;
    MiterLimit: Double;
    DashArray: string;
    DashOffset: string;
    Color: TSvgColor;
    Visible: Boolean;
    FontFamily: string;
    FontSize: Double;
    Bold, Italic: Boolean;
    Anchor: Integer;          (* 0 start, 1 middle, 2 end *)
    (* ---- svgplus ---- *)
    MarkerStart, MarkerMid, MarkerEnd: string;   (* references, '' = none *)
    LinearFilters: Boolean;   (* color-interpolation-filters *)
    (* ---- end svgplus ---- *)
  end;

  TSvgRenderer = class
  private
    FRoot: TSvgNode;
    FIds: TStringList;
    FW, FH: Integer;
    FBaseDir: string;
    FVPW, FVPH: Double;       (* current viewport, user units, for percentages *)
    FDepth: Integer;
    FUseStack: TList;
    procedure IndexIds(N: TSvgNode);
    function Lookup(const Ref: string): TSvgNode;
    function Len(const S: string; Axis: Integer; FontSize: Double; Def: Double): Double;
    procedure ApplyStyle(N: TSvgNode; var St: TSvgStyle);
    function ParseTransform(const S: string): TAffine;
    function ViewBoxTransform(const VB: TDoubleArray; const PAR: string; X, Y, W, H: Double): TAffine;
    function BuildShape(N: TSvgNode; const St: TSvgStyle; Path: TCurvePath): Boolean;
    function ElementBBox(N: TSvgNode; const St: TSvgStyle; out X0, Y0, X1, Y1: Double): Boolean;
    function MakePaint(const Spec: TSvgPaintSpec; const St: TSvgStyle; Opacity: Double;
      const CTM: TAffine; HaveBox: Boolean; BX0, BY0, BX1, BY1: Double; out P: TPaint): Boolean;
    function BuildGradient(G: TSvgNode; Opacity: Double; const CTM: TAffine; HaveBox: Boolean;
      BX0, BY0, BX1, BY1: Double; out P: TPaint): Boolean;
    procedure RenderNode(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const Parent: TSvgStyle;
      const Clip: TByteArr);
    procedure RenderChildren(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
      const Clip: TByteArr);
    procedure DrawShape(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
      const Clip: TByteArr; Opacity: Double);
    procedure DrawImage(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
      const Clip: TByteArr);
    procedure DrawText(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
      const Clip: TByteArr; AsMask: Boolean; var Plane: TByteArr);
    function ClipPlane(const Ref: string; const CTM: TAffine; N: TSvgNode; const St: TSvgStyle): TByteArr;
    function MaskPlane(const Ref: string; const CTM: TAffine; N: TSvgNode; const St: TSvgStyle): TByteArr;
    procedure SetupRoot(out CTM: TAffine);
    (* ---- svgplus (ImgSvgPlus.inc) ---- *)
    function InheritedStyle(N: TSvgNode): TSvgStyle;
    function LoadHrefImage(const Href: string): TRaster;
    function BuildPattern(G: TSvgNode; Opacity: Double; const CTM: TAffine; HaveBox: Boolean;
      BX0, BY0, BX1, BY1: Double; out P: TPaint): Boolean;
    procedure DrawOneMarker(MN: TSvgNode; C: TCanvas8; const CTM: TAffine; X, Y, Angle, SW: Double;
      IsStart: Boolean; const Clip: TByteArr; var Plane: TByteArr);
    procedure DrawMarkers(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
      const Clip: TByteArr; Path: TCurvePath);
    procedure DrawTextPath(TP: TSvgNode; C: TCanvas8; const CTM: TAffine; const TextSt: TSvgStyle;
      const Clip: TByteArr; AsMask: Boolean; var Plane: TByteArr);
    function ApplyFilter(const Ref: string; Layer: TCanvas8; const M: TAffine; N: TSvgNode;
      const St: TSvgStyle): Boolean;
    (* ---- end svgplus ---- *)
  public
    constructor Create(ARoot: TSvgNode; W, H: Integer; const BaseDir: string);
    destructor Destroy; override;
    function Render: TRaster;
  end;

function DefaultStyle: TSvgStyle;
const
  NoPaint: TSvgPaintSpec = (None: False; IsCurrent: False; Url: ''; Color: (R: 0; G: 0; B: 0; A: 1);
    HasFallback: False; Fallback: (R: 0; G: 0; B: 0; A: 1); FallbackNone: False);
begin
  Result.Fill := NoPaint;
  Result.Stroke := NoPaint;
  Result.FillEvenOdd := False;
  Result.ClipEvenOdd := False;
  Result.Bold := False;
  Result.Italic := False;
  Result.Anchor := 0;
  Result.Fill.Color := SvgColor(0, 0, 0, 1);
  Result.Stroke.None := True;
  Result.FillOpacity := 1;
  Result.StrokeOpacity := 1;
  Result.StrokeWidth := '1';
  Result.Cap := lcButt;
  Result.Join := ljMiter;
  Result.MiterLimit := 4;
  Result.DashArray := 'none';
  Result.DashOffset := '0';
  Result.Color := SvgColor(0, 0, 0, 1);
  Result.Visible := True;
  Result.FontFamily := 'sans-serif';
  Result.FontSize := 16;
  Result.MarkerStart := '';
  Result.MarkerMid := '';
  Result.MarkerEnd := '';
  Result.LinearFilters := True;
end;

function ParsePaint(const V: string; var P: TSvgPaintSpec): Boolean;
var
  S, Rest: string;
  I: Integer;
  C: TSvgColor;
  Cur: Boolean;
begin
  Result := True;
  S := Trim(V);
  P.Url := '';
  P.HasFallback := False;
  P.FallbackNone := False;
  P.None := False;
  P.IsCurrent := False;
  if LowerCase(S) = 'none' then
  begin
    P.None := True;
    Exit;
  end;
  if LowerCase(Copy(S, 1, 4)) = 'url(' then
  begin
    I := Pos(')', S);
    if I = 0 then I := Length(S) + 1;
    P.Url := Trim(Copy(S, 5, I - 5));
    P.Url := StringReplace(StringReplace(P.Url, '"', '', [rfReplaceAll]), '''', '', [rfReplaceAll]);
    Rest := Trim(Copy(S, I + 1, MaxInt));
    if LowerCase(Rest) = 'none' then
    begin
      P.HasFallback := True;
      P.FallbackNone := True;
    end
    else if (Rest <> '') and ParseColor(Rest, C, Cur) then
    begin
      P.HasFallback := True;
      P.Fallback := C;
    end;
    Exit;
  end;
  if ParseColor(S, C, Cur) then
  begin
    P.IsCurrent := Cur;
    P.Color := C;
  end
  else
    Result := False;
end;

constructor TSvgRenderer.Create(ARoot: TSvgNode; W, H: Integer; const BaseDir: string);
begin
  inherited Create;
  FRoot := ARoot;
  FW := W;
  FH := H;
  FBaseDir := BaseDir;
  FIds := TStringList.Create;
  FIds.Sorted := True;
  FIds.Duplicates := dupIgnore;
  FUseStack := TList.Create;
  IndexIds(FRoot);
end;

destructor TSvgRenderer.Destroy;
begin
  FIds.Free;
  FUseStack.Free;
  inherited;
end;

procedure TSvgRenderer.IndexIds(N: TSvgNode);
var
  I: Integer;
  Id: string;
begin
  Id := N.Attr('id');
  if (Id <> '') and (FIds.IndexOf(Id) < 0) then FIds.AddObject(Id, N);
  for I := 0 to N.Count - 1 do IndexIds(N.Child(I));
end;

function TSvgRenderer.Lookup(const Ref: string): TSvgNode;
var
  S: string;
  I: Integer;
begin
  Result := nil;
  S := Trim(Ref);
  if (S = '') then Exit;
  if S[1] = '#' then S := Copy(S, 2, MaxInt)
  else
  begin
    I := Pos('#', S);
    if I = 0 then Exit;
    S := Copy(S, I + 1, MaxInt);
  end;
  I := FIds.IndexOf(S);
  if I >= 0 then Result := TSvgNode(FIds.Objects[I]);
end;

function HrefOf(N: TSvgNode): string;
begin
  Result := N.Attr('xlink:href');
  if Result = '' then Result := N.Attr('href');
end;

(* Axis: 0 x, 1 y, 2 other (diagonal) *)
function TSvgRenderer.Len(const S: string; Axis: Integer; FontSize: Double; Def: Double): Double;
var
  P: Integer;
  V: Double;
  U: string;
begin
  P := 1;
  if not ParseNum(S, P, V) then
  begin
    Result := Def;
    Exit;
  end;
  U := LowerTrim(Copy(S, P, MaxInt));
  if (U = '') or (U = 'px') then Result := V
  else if U = '%' then
  begin
    case Axis of
      0: Result := V / 100 * FVPW;
      1: Result := V / 100 * FVPH;
    else
      Result := V / 100 * Sqrt((Sqr(FVPW) + Sqr(FVPH)) / 2);
    end;
  end
  else if U = 'pt' then Result := V * 4 / 3
  else if U = 'pc' then Result := V * 16
  else if U = 'mm' then Result := V * 96 / 25.4
  else if U = 'cm' then Result := V * 96 / 2.54
  else if U = 'in' then Result := V * 96
  else if U = 'em' then Result := V * FontSize
  else if U = 'ex' then Result := V * FontSize / 2
  else Result := V;
end;

(* ---- svgplus ---- *)
(* url(#id) of a marker property; '' for none *)
function MarkerUrl(const V: string): string;
var
  P, Q: Integer;
begin
  Result := '';
  P := Pos('url(', LowerCase(V));
  if P = 0 then Exit;
  Q := Pos(')', V);
  if Q = 0 then Q := Length(V) + 1;
  Result := Trim(Copy(V, P + 4, Q - P - 4));
  Result := StringReplace(StringReplace(Result, '"', '', [rfReplaceAll]), '''', '', [rfReplaceAll]);
end;
(* ---- end svgplus ---- *)

procedure TSvgRenderer.ApplyStyle(N: TSvgNode; var St: TSvgStyle);
var
  I: Integer;
  K, V, LV: string;
  C: TSvgColor;
  Cur: Boolean;
  Tmp: TSvgPaintSpec;
  Parent: TSvgStyle;
begin
  Parent := St;
  for I := 0 to N.Props.Count - 1 do
  begin
    K := N.Props.Names[I];
    V := N.Props.ValueFromIndex[I];
    LV := LowerTrim(V);
    if LV = 'inherit' then Continue;
    if K = 'fill' then
    begin
      Tmp := St.Fill;
      if ParsePaint(V, Tmp) then St.Fill := Tmp;
    end
    else if K = 'stroke' then
    begin
      Tmp := St.Stroke;
      if ParsePaint(V, Tmp) then St.Stroke := Tmp;
    end
    else if K = 'fill-opacity' then
    begin
      if Pos('%', V) > 0 then St.FillOpacity := EnsureRange(StrToNum(V, 100) / 100, 0, 1)
      else St.FillOpacity := EnsureRange(StrToNum(V, 1), 0, 1);
    end
    else if K = 'stroke-opacity' then
    begin
      if Pos('%', V) > 0 then St.StrokeOpacity := EnsureRange(StrToNum(V, 100) / 100, 0, 1)
      else St.StrokeOpacity := EnsureRange(StrToNum(V, 1), 0, 1);
    end
    else if K = 'fill-rule' then St.FillEvenOdd := LV = 'evenodd'
    else if K = 'clip-rule' then St.ClipEvenOdd := LV = 'evenodd'
    else if K = 'stroke-width' then St.StrokeWidth := V
    else if K = 'stroke-linecap' then
    begin
      if LV = 'round' then St.Cap := lcRound
      else if LV = 'square' then St.Cap := lcSquare
      else if LV = 'butt' then St.Cap := lcButt;
    end
    else if K = 'stroke-linejoin' then
    begin
      if LV = 'round' then St.Join := ljRound
      else if LV = 'bevel' then St.Join := ljBevel
      else if (LV = 'miter') or (LV = 'miter-clip') or (LV = 'arcs') then St.Join := ljMiter;
    end
    else if K = 'stroke-miterlimit' then St.MiterLimit := Max(1, StrToNum(V, 4))
    else if K = 'stroke-dasharray' then St.DashArray := V
    else if K = 'stroke-dashoffset' then St.DashOffset := V
    else if K = 'color' then
    begin
      if ParseColor(V, C, Cur) and not Cur then St.Color := C;
    end
    else if K = 'visibility' then St.Visible := (LV <> 'hidden') and (LV <> 'collapse')
    else if K = 'font-family' then St.FontFamily := Trim(StringReplace(StringReplace(V, '"', '', [rfReplaceAll]), '''', '', [rfReplaceAll]))
    else if K = 'font-size' then
    begin
      if Pos('%', V) > 0 then St.FontSize := Parent.FontSize * StrToNum(V, 100) / 100
      else if Pos('em', LV) > 0 then St.FontSize := Parent.FontSize * StrToNum(V, 1)
      else St.FontSize := Max(0, Len(V, 2, Parent.FontSize, Parent.FontSize));
    end
    else if K = 'font-weight' then St.Bold := (LV = 'bold') or (LV = 'bolder') or (StrToNum(LV, 400) >= 600)
    else if K = 'font-style' then St.Italic := (LV = 'italic') or (LV = 'oblique')
    else if K = 'text-anchor' then
    begin
      if LV = 'middle' then St.Anchor := 1 else if LV = 'end' then St.Anchor := 2 else St.Anchor := 0;
    end
    (* ---- svgplus ---- *)
    else if K = 'marker-start' then St.MarkerStart := MarkerUrl(V)
    else if K = 'marker-mid' then St.MarkerMid := MarkerUrl(V)
    else if K = 'marker-end' then St.MarkerEnd := MarkerUrl(V)
    else if K = 'marker' then
    begin
      St.MarkerStart := MarkerUrl(V);
      St.MarkerMid := St.MarkerStart;
      St.MarkerEnd := St.MarkerStart;
    end
    else if K = 'color-interpolation-filters' then St.LinearFilters := LV <> 'srgb';
    (* ---- end svgplus ---- *)
  end;
end;

function TSvgRenderer.ParseTransform(const S: string): TAffine;
var
  P, Q, N: Integer;
  Name: string;
  Args: TDoubleArray;
  M: TAffine;
  A, CA, SA: Double;
begin
  Result := AffIdentity;
  P := 1;
  while P <= Length(S) do
  begin
    while (P <= Length(S)) and (IsWs(S[P]) or (S[P] = ',')) do Inc(P);
    Q := P;
    while (P <= Length(S)) and CharInSet(S[P], ['a'..'z', 'A'..'Z']) do Inc(P);
    Name := LowerCase(Copy(S, Q, P - Q));
    if Name = '' then Break;
    while (P <= Length(S)) and (S[P] <> '(') do Inc(P);
    Q := P + 1;
    while (P <= Length(S)) and (S[P] <> ')') do Inc(P);
    Args := ParseNumList(Copy(S, Q, P - Q));
    Inc(P);
    N := Length(Args);
    M := AffIdentity;
    if (Name = 'matrix') and (N >= 6) then
      M := Affine(Args[0], Args[1], Args[2], Args[3], Args[4], Args[5])
    else if (Name = 'translate') and (N >= 1) then
    begin
      if N >= 2 then M := Affine(1, 0, 0, 1, Args[0], Args[1]) else M := Affine(1, 0, 0, 1, Args[0], 0);
    end
    else if (Name = 'scale') and (N >= 1) then
    begin
      if N >= 2 then M := Affine(Args[0], 0, 0, Args[1], 0, 0) else M := Affine(Args[0], 0, 0, Args[0], 0, 0);
    end
    else if (Name = 'rotate') and (N >= 1) then
    begin
      A := DegToRad(Args[0]);
      CA := Cos(A);
      SA := Sin(A);
      M := Affine(CA, SA, -SA, CA, 0, 0);
      if N >= 3 then
        M := AffMul(AffMul(Affine(1, 0, 0, 1, -Args[1], -Args[2]), M), Affine(1, 0, 0, 1, Args[1], Args[2]));
    end
    else if (Name = 'skewx') and (N >= 1) then
      M := Affine(1, 0, Tan(DegToRad(Args[0])), 1, 0, 0)
    else if (Name = 'skewy') and (N >= 1) then
      M := Affine(1, Tan(DegToRad(Args[0])), 0, 1, 0, 0);
    (* the list applies right to left: later transforms first *)
    Result := AffMul(M, Result);
  end;
end;

function TSvgRenderer.ViewBoxTransform(const VB: TDoubleArray; const PAR: string; X, Y, W, H: Double): TAffine;
var
  SX, SY, S, TX, TY: Double;
  Al: string;
  Slice: Boolean;
  P: string;
begin
  Result := Affine(1, 0, 0, 1, X, Y);
  if (Length(VB) < 4) or (VB[2] <= 0) or (VB[3] <= 0) then Exit;
  P := LowerTrim(PAR);
  if Copy(P, 1, 5) = 'defer' then P := Trim(Copy(P, 6, MaxInt));
  Slice := Pos('slice', P) > 0;
  Al := P;
  if Pos(' ', Al) > 0 then Al := Copy(Al, 1, Pos(' ', Al) - 1);
  if Al = '' then Al := 'xmidymid';
  SX := W / VB[2];
  SY := H / VB[3];
  if Al = 'none' then
  begin
    Result := Affine(SX, 0, 0, SY, X - VB[0] * SX, Y - VB[1] * SY);
    Exit;
  end;
  if Slice then S := Max(SX, SY) else S := Min(SX, SY);
  TX := X - VB[0] * S;
  TY := Y - VB[1] * S;
  if Pos('xmid', Al) > 0 then TX := TX + (W - VB[2] * S) / 2
  else if Pos('xmax', Al) > 0 then TX := TX + (W - VB[2] * S);
  if Pos('ymid', Al) > 0 then TY := TY + (H - VB[3] * S) / 2
  else if Pos('ymax', Al) > 0 then TY := TY + (H - VB[3] * S);
  Result := Affine(S, 0, 0, S, TX, TY);
end;

(* ---------------------------------------------------------------- path data *)

procedure ParsePathData(const D: string; Path: TCurvePath);
var
  P, L: Integer;
  Cmd, LastCmd: Char;
  V: array[0..6] of Double;
  CX, CY, LCX, LCY, X0, Y0: Double;   (* current, last control *)
  Rel: Boolean;
  I, NArgs: Integer;
  Ok, First: Boolean;
  function Flag(out B: Boolean): Boolean;
  begin
    while (P <= L) and (IsWs(D[P]) or (D[P] = ',')) do Inc(P);
    if (P <= L) and ((D[P] = '0') or (D[P] = '1')) then
    begin
      B := D[P] = '1';
      Inc(P);
      Flag := True;
    end
    else
      Flag := False;
  end;
  function ReadArgs(N: Integer): Boolean;
  var
    K: Integer;
    B1, B2: Boolean;
  begin
    ReadArgs := False;
    if UpCase(Cmd) = 'A' then
    begin
      if not ParseNum(D, P, V[0]) then Exit;
      if not ParseNum(D, P, V[1]) then Exit;
      if not ParseNum(D, P, V[2]) then Exit;
      if not Flag(B1) then Exit;
      if not Flag(B2) then Exit;
      if B1 then V[3] := 1 else V[3] := 0;
      if B2 then V[4] := 1 else V[4] := 0;
      if not ParseNum(D, P, V[5]) then Exit;
      if not ParseNum(D, P, V[6]) then Exit;
      ReadArgs := True;
      Exit;
    end;
    for K := 0 to N - 1 do
      if not ParseNum(D, P, V[K]) then Exit;
    ReadArgs := True;
  end;
begin
  L := Length(D);
  P := 1;
  CX := 0; CY := 0; LCX := 0; LCY := 0; X0 := 0; Y0 := 0;
  LastCmd := ' ';
  Cmd := ' ';
  while P <= L do
  begin
    while (P <= L) and (IsWs(D[P]) or (D[P] = ',')) do Inc(P);
    if P > L then Break;
    First := False;
    if CharInSet(D[P], ['M', 'm', 'L', 'l', 'H', 'h', 'V', 'v', 'C', 'c', 'S', 's', 'Q', 'q',
      'T', 't', 'A', 'a', 'Z', 'z']) then
    begin
      Cmd := D[P];
      Inc(P);
      First := True;
    end
    else if Cmd = ' ' then
      Exit  (* path must start with a command *)
    else if (Cmd = 'Z') or (Cmd = 'z') then
      Exit; (* numbers after Z: error, stop rendering here *)
    if (LastCmd = ' ') and (UpCase(Cmd) <> 'M') then Exit;
    Rel := (Cmd >= 'a') and (Cmd <= 'z');
    case UpCase(Cmd) of
      'Z':
        begin
          Path.Close;
          CX := X0; CY := Y0;
          LCX := CX; LCY := CY;
          LastCmd := 'Z';
          Continue;
        end;
      'M', 'L', 'T': NArgs := 2;
      'H', 'V': NArgs := 1;
      'C': NArgs := 6;
      'S', 'Q': NArgs := 4;
      'A': NArgs := 7;
    else
      NArgs := 0;
    end;
    Ok := ReadArgs(NArgs);
    if not Ok then Exit;
    if Rel then
      case UpCase(Cmd) of
        'M', 'L', 'T', 'C', 'S', 'Q':
          begin
            I := 0;
            while I < NArgs do
            begin
              V[I] := V[I] + CX;
              V[I + 1] := V[I + 1] + CY;
              Inc(I, 2);
            end;
          end;
        'H': V[0] := V[0] + CX;
        'V': V[0] := V[0] + CY;
        'A':
          begin
            V[5] := V[5] + CX;
            V[6] := V[6] + CY;
          end;
      end;
    case UpCase(Cmd) of
      'M':
        begin
          if First then
          begin
            Path.MoveTo(V[0], V[1]);
            X0 := V[0]; Y0 := V[1];
          end
          else
            Path.LineTo(V[0], V[1]);
          CX := V[0]; CY := V[1];
          LCX := CX; LCY := CY;
          (* following pairs are implicit lineto *)
          if Rel then Cmd := 'l' else Cmd := 'L';
          LastCmd := 'M';
          Continue;
        end;
      'L':
        begin
          if LastCmd = 'Z' then begin Path.MoveTo(CX, CY); X0 := CX; Y0 := CY; end;
          Path.LineTo(V[0], V[1]);
          CX := V[0]; CY := V[1];
          LCX := CX; LCY := CY;
        end;
      'H':
        begin
          if LastCmd = 'Z' then begin Path.MoveTo(CX, CY); X0 := CX; Y0 := CY; end;
          Path.LineTo(V[0], CY);
          CX := V[0];
          LCX := CX; LCY := CY;
        end;
      'V':
        begin
          if LastCmd = 'Z' then begin Path.MoveTo(CX, CY); X0 := CX; Y0 := CY; end;
          Path.LineTo(CX, V[0]);
          CY := V[0];
          LCX := CX; LCY := CY;
        end;
      'C':
        begin
          if LastCmd = 'Z' then begin Path.MoveTo(CX, CY); X0 := CX; Y0 := CY; end;
          Path.CubicTo(V[0], V[1], V[2], V[3], V[4], V[5]);
          LCX := V[2]; LCY := V[3];
          CX := V[4]; CY := V[5];
        end;
      'S':
        begin
          if LastCmd = 'Z' then begin Path.MoveTo(CX, CY); X0 := CX; Y0 := CY; end;
          if CharInSet(LastCmd, ['C', 'S']) then
            Path.CubicTo(2 * CX - LCX, 2 * CY - LCY, V[0], V[1], V[2], V[3])
          else
            Path.CubicTo(CX, CY, V[0], V[1], V[2], V[3]);
          LCX := V[0]; LCY := V[1];
          CX := V[2]; CY := V[3];
        end;
      'Q':
        begin
          if LastCmd = 'Z' then begin Path.MoveTo(CX, CY); X0 := CX; Y0 := CY; end;
          Path.QuadTo(V[0], V[1], V[2], V[3]);
          LCX := V[0]; LCY := V[1];
          CX := V[2]; CY := V[3];
        end;
      'T':
        begin
          if LastCmd = 'Z' then begin Path.MoveTo(CX, CY); X0 := CX; Y0 := CY; end;
          if CharInSet(LastCmd, ['Q', 'T']) then
          begin
            LCX := 2 * CX - LCX;
            LCY := 2 * CY - LCY;
          end
          else
          begin
            LCX := CX; LCY := CY;
          end;
          Path.QuadTo(LCX, LCY, V[0], V[1]);
          CX := V[0]; CY := V[1];
        end;
      'A':
        begin
          if LastCmd = 'Z' then begin Path.MoveTo(CX, CY); X0 := CX; Y0 := CY; end;
          Path.ArcTo(V[0], V[1], V[2], V[3] <> 0, V[4] <> 0, V[5], V[6]);
          CX := V[5]; CY := V[6];
          LCX := CX; LCY := CY;
        end;
    end;
    LastCmd := UpCase(Cmd);
  end;
end;

function TSvgRenderer.BuildShape(N: TSvgNode; const St: TSvgStyle; Path: TCurvePath): Boolean;
var
  X, Y, W, H, RX, RY, R: Double;
  Pts: TDoubleArray;
  I: Integer;
  HasRX, HasRY: Boolean;
begin
  Result := False;
  Path.Clear;
  if N.Name = 'path' then
    ParsePathData(N.Attr('d'), Path)
  else if N.Name = 'rect' then
  begin
    X := Len(N.Attr('x'), 0, St.FontSize, 0);
    Y := Len(N.Attr('y'), 1, St.FontSize, 0);
    W := Len(N.Attr('width'), 0, St.FontSize, 0);
    H := Len(N.Attr('height'), 1, St.FontSize, 0);
    if (W <= 0) or (H <= 0) then Exit;
    HasRX := N.HasAttr('rx') and (LowerTrim(N.Attr('rx')) <> 'auto');
    HasRY := N.HasAttr('ry') and (LowerTrim(N.Attr('ry')) <> 'auto');
    RX := Len(N.Attr('rx'), 0, St.FontSize, 0);
    RY := Len(N.Attr('ry'), 1, St.FontSize, 0);
    if HasRX and not HasRY then RY := RX;
    if HasRY and not HasRX then RX := RY;
    if (RX < 0) or (RY < 0) then
    begin
      RX := 0;
      RY := 0;
    end;
    Path.AddRect(X, Y, W, H, RX, RY);
  end
  else if N.Name = 'circle' then
  begin
    R := Len(N.Attr('r'), 2, St.FontSize, 0);
    if R <= 0 then Exit;
    Path.AddEllipse(Len(N.Attr('cx'), 0, St.FontSize, 0), Len(N.Attr('cy'), 1, St.FontSize, 0), R, R);
  end
  else if N.Name = 'ellipse' then
  begin
    RX := Len(N.Attr('rx'), 0, St.FontSize, -1);
    RY := Len(N.Attr('ry'), 1, St.FontSize, -1);
    if (RX < 0) and (RY >= 0) then RX := RY;
    if (RY < 0) and (RX >= 0) then RY := RX;
    if (RX <= 0) or (RY <= 0) then Exit;
    Path.AddEllipse(Len(N.Attr('cx'), 0, St.FontSize, 0), Len(N.Attr('cy'), 1, St.FontSize, 0), RX, RY);
  end
  else if N.Name = 'line' then
  begin
    Path.MoveTo(Len(N.Attr('x1'), 0, St.FontSize, 0), Len(N.Attr('y1'), 1, St.FontSize, 0));
    Path.LineTo(Len(N.Attr('x2'), 0, St.FontSize, 0), Len(N.Attr('y2'), 1, St.FontSize, 0));
  end
  else if (N.Name = 'polyline') or (N.Name = 'polygon') then
  begin
    Pts := ParseNumList(N.Attr('points'));
    if Length(Pts) < 2 then Exit;
    Path.MoveTo(Pts[0], Pts[1]);
    I := 2;
    while I + 1 < Length(Pts) do
    begin
      Path.LineTo(Pts[I], Pts[I + 1]);
      Inc(I, 2);
    end;
    if N.Name = 'polygon' then Path.Close;
  end
  else
    Exit;
  Result := not Path.IsEmpty;
end;

(* ---- svgplus ---- *)
function AffBoundsBox(const M: TAffine; X0, Y0, X1, Y1: Double; out MinX, MinY, MaxX, MaxY: Double): Boolean;
var
  Pt: array[0..3] of TDPoint;
  K: Integer;
begin
  AffApply(M, X0, Y0, Pt[0].X, Pt[0].Y);
  AffApply(M, X1, Y0, Pt[1].X, Pt[1].Y);
  AffApply(M, X0, Y1, Pt[2].X, Pt[2].Y);
  AffApply(M, X1, Y1, Pt[3].X, Pt[3].Y);
  MinX := Pt[0].X; MaxX := MinX; MinY := Pt[0].Y; MaxY := MinY;
  for K := 1 to 3 do
  begin
    MinX := Min(MinX, Pt[K].X); MaxX := Max(MaxX, Pt[K].X);
    MinY := Min(MinY, Pt[K].Y); MaxY := Max(MaxY, Pt[K].Y);
  end;
  Result := (MaxX >= MinX) and (MaxY >= MinY);
end;
(* ---- end svgplus ---- *)

function TSvgRenderer.ElementBBox(N: TSvgNode; const St: TSvgStyle; out X0, Y0, X1, Y1: Double): Boolean;
var
  Path: TCurvePath;
  Poly: TPolyPath;
  I: Integer;
  CX0, CY0, CX1, CY1: Double;
  Sub: TSvgNode;
  M: TAffine;
  Have: Boolean;
  Pts: array[0..3] of TDPoint;
  K: Integer;
  SubSt: TSvgStyle;
begin
  Result := False;
  X0 := 0; Y0 := 0; X1 := 0; Y1 := 0;
  if (N.Name = 'g') or (N.Name = 'a') or (N.Name = 'switch') then
  begin
    Have := False;
    for I := 0 to N.Count - 1 do
    begin
      Sub := N.Child(I);
      SubSt := St;
      if ElementBBox(Sub, SubSt, CX0, CY0, CX1, CY1) then
      begin
        M := ParseTransform(Sub.Attr('transform'));
        AffApply(M, CX0, CY0, Pts[0].X, Pts[0].Y);
        AffApply(M, CX1, CY0, Pts[1].X, Pts[1].Y);
        AffApply(M, CX0, CY1, Pts[2].X, Pts[2].Y);
        AffApply(M, CX1, CY1, Pts[3].X, Pts[3].Y);
        for K := 0 to 3 do
        begin
          if not Have then
          begin
            X0 := Pts[K].X; X1 := X0; Y0 := Pts[K].Y; Y1 := Y0;
            Have := True;
          end;
          X0 := Min(X0, Pts[K].X); X1 := Max(X1, Pts[K].X);
          Y0 := Min(Y0, Pts[K].Y); Y1 := Max(Y1, Pts[K].Y);
        end;
      end;
    end;
    Result := Have;
    Exit;
  end;
  (* ---- svgplus ---- *)
  if N.Name = 'use' then
  begin
    Sub := Lookup(HrefOf(N));
    if (Sub = nil) or (FUseStack.IndexOf(Sub) >= 0) or (Sub.Name = 'symbol') or (Sub.Name = 'svg') then Exit;
    FUseStack.Add(Sub);
    try
      SubSt := St;
      if not ElementBBox(Sub, SubSt, CX0, CY0, CX1, CY1) then Exit;
    finally
      FUseStack.Delete(FUseStack.IndexOf(Sub));
    end;
    M := AffMul(ParseTransform(Sub.Attr('transform')),
      Affine(1, 0, 0, 1, Len(N.Attr('x'), 0, St.FontSize, 0), Len(N.Attr('y'), 1, St.FontSize, 0)));
    Result := AffBoundsBox(M, CX0, CY0, CX1, CY1, X0, Y0, X1, Y1);
    Exit;
  end;
  (* ---- end svgplus ---- *)
  if N.Name = 'image' then
  begin
    X0 := Len(N.Attr('x'), 0, St.FontSize, 0);
    Y0 := Len(N.Attr('y'), 1, St.FontSize, 0);
    X1 := X0 + Len(N.Attr('width'), 0, St.FontSize, 0);
    Y1 := Y0 + Len(N.Attr('height'), 1, St.FontSize, 0);
    Result := (X1 > X0) and (Y1 > Y0);
    Exit;
  end;
  Path := TCurvePath.Create;
  try
    if not BuildShape(N, St, Path) then Exit;
    Poly := Path.Flatten(AffIdentity, 0.01);
    try
      if Poly.NPts = 0 then Exit;
      Poly.Bounds(X0, Y0, X1, Y1);
      Result := True;
    finally
      Poly.Free;
    end;
  finally
    Path.Free;
  end;
end;

(* ---------------------------------------------------------------- gradients *)

function TSvgRenderer.BuildGradient(G: TSvgNode; Opacity: Double; const CTM: TAffine; HaveBox: Boolean;
  BX0, BY0, BX1, BY1: Double; out P: TPaint): Boolean;
var
  Chain: TList;
  Cur, StopsNode, S: TSvgNode;
  I, K, NS, Idx: Integer;
  Units, Spread, V: string;
  GT, M, Full: TAffine;
  Offs: TDoubleArray;
  Cols: array of TSvgColor;
  C: TSvgColor;
  Cur2: Boolean;
  T, F, Op, OffV, SavedW, SavedH: Double;
  Linear: Boolean;
  function ChainAttr(const A: string; out Val: string): Boolean;
  var
    J: Integer;
  begin
    for J := 0 to Chain.Count - 1 do
      if TSvgNode(Chain[J]).HasAttr(A) then
      begin
        Val := TSvgNode(Chain[J]).Attr(A);
        ChainAttr := True;
        Exit;
      end;
    Val := '';
    ChainAttr := False;
  end;
  function LenAttr(const A: string; Axis: Integer; const Def: string): Double;
  var
    Val: string;
  begin
    if not ChainAttr(A, Val) then Val := Def;
    if Units = 'objectboundingbox' then
    begin
      (* fractions or percentages of the box *)
      if Pos('%', Val) > 0 then LenAttr := StrToNum(Val, 0) / 100
      else LenAttr := StrToNum(Val, 0);
    end
    else
      LenAttr := Len(Val, Axis, 16, 0);
  end;
begin
  Result := False;
  FillChar(P, SizeOf(P), 0);
  P.Kind := ptNone;
  Chain := TList.Create;
  try
    Cur := G;
    while (Cur <> nil) and (Chain.IndexOf(Cur) < 0) and (Chain.Count < 16) and
      ((Cur.Name = 'linearGradient') or (Cur.Name = 'radialGradient')) do
    begin
      Chain.Add(Cur);
      Cur := Lookup(HrefOf(Cur));
    end;
    Linear := G.Name = 'linearGradient';
    if not ChainAttr('gradientUnits', Units) then Units := 'objectBoundingBox';
    Units := LowerTrim(Units);
    if not ChainAttr('spreadMethod', Spread) then Spread := 'pad';
    Spread := LowerTrim(Spread);
    if Spread = 'reflect' then P.Spread := 1 else if Spread = 'repeat' then P.Spread := 2 else P.Spread := 0;
    if ChainAttr('gradientTransform', V) then GT := ParseTransform(V) else GT := AffIdentity;
    (* stops: from the first gradient in the chain that has any *)
    StopsNode := nil;
    for I := 0 to Chain.Count - 1 do
    begin
      for K := 0 to TSvgNode(Chain[I]).Count - 1 do
        if TSvgNode(Chain[I]).Child(K).Name = 'stop' then
        begin
          StopsNode := TSvgNode(Chain[I]);
          Break;
        end;
      if StopsNode <> nil then Break;
    end;
    if StopsNode = nil then Exit; (* no stops: paint is none *)
    NS := 0;
    SetLength(Offs, StopsNode.Count);
    SetLength(Cols, StopsNode.Count);
    for K := 0 to StopsNode.Count - 1 do
    begin
      S := StopsNode.Child(K);
      if S.Name <> 'stop' then Continue;
      V := S.Attr('offset');
      if S.Props.IndexOfName('offset') >= 0 then V := S.Props.Values['offset'];
      if Pos('%', V) > 0 then OffV := StrToNum(V, 0) / 100 else OffV := StrToNum(V, 0);
      OffV := EnsureRange(OffV, 0, 1);
      if (NS > 0) and (OffV < Offs[NS - 1]) then OffV := Offs[NS - 1];
      C := SvgColor(0, 0, 0, 1);
      V := S.Props.Values['stop-color'];
      if V <> '' then
      begin
        if not ParseColor(V, C, Cur2) then C := SvgColor(0, 0, 0, 1);
        if Cur2 then
        begin
          C := SvgColor(0, 0, 0, 1);
          V := S.Props.Values['color'];
          if V <> '' then ParseColor(V, C, Cur2);
        end;
      end;
      V := S.Props.Values['stop-opacity'];
      if V <> '' then
      begin
        if Pos('%', V) > 0 then Op := StrToNum(V, 100) / 100 else Op := StrToNum(V, 1);
        C.A := C.A * EnsureRange(Op, 0, 1);
      end;
      Offs[NS] := OffV;
      Cols[NS] := C;
      Inc(NS);
    end;
    if NS = 0 then Exit;
    if NS = 1 then
    begin
      P.Kind := ptSolid;
      P.Color := PremulOf(Cols[0], Opacity);
      Result := True;
      Exit;
    end;
    (* geometry *)
    SavedW := FVPW;
    SavedH := FVPH;
    if Linear then
    begin
      P.Kind := ptLinear;
      P.X1 := LenAttr('x1', 0, '0%');
      P.Y1 := LenAttr('y1', 1, '0%');
      P.X2 := LenAttr('x2', 0, '100%');
      P.Y2 := LenAttr('y2', 1, '0%');
    end
    else
    begin
      P.Kind := ptRadial;
      P.CX := LenAttr('cx', 0, '50%');
      P.CY := LenAttr('cy', 1, '50%');
      P.R := LenAttr('r', 2, '50%');
      if ChainAttr('fx', V) then P.FX := LenAttr('fx', 0, '50%') else P.FX := P.CX;
      if ChainAttr('fy', V) then P.FY := LenAttr('fy', 1, '50%') else P.FY := P.CY;
      if P.R <= 0 then
      begin
        (* r = 0: the last stop colour *)
        P.Kind := ptSolid;
        P.Color := PremulOf(Cols[NS - 1], Opacity);
        Result := True;
        Exit;
      end;
      (* keep the focal point inside the circle *)
      T := Sqrt(Sqr(P.FX - P.CX) + Sqr(P.FY - P.CY));
      if T > P.R * 0.999 then
      begin
        F := P.R * 0.999 / T;
        P.FX := P.CX + (P.FX - P.CX) * F;
        P.FY := P.CY + (P.FY - P.CY) * F;
      end;
    end;
    FVPW := SavedW;
    FVPH := SavedH;
    M := GT;
    if Units = 'objectboundingbox' then
    begin
      if not HaveBox or (BX1 - BX0 <= 0) or (BY1 - BY0 <= 0) then Exit; (* not rendered *)
      M := AffMul(M, Affine(BX1 - BX0, 0, 0, BY1 - BY0, BX0, BY0));
    end;
    Full := AffMul(M, CTM);
    if not AffInvert(Full, P.Inv) then Exit;
    (* lookup table, colours interpolated unpremultiplied *)
    Idx := 0;
    for I := 0 to 255 do
    begin
      T := I / 255;
      while (Idx < NS - 1) and (Offs[Idx + 1] < T) do Inc(Idx);
      if T <= Offs[0] then C := Cols[0]
      else if T >= Offs[NS - 1] then C := Cols[NS - 1]
      else
      begin
        K := Idx;
        while (K < NS - 1) and (Offs[K + 1] < T) do Inc(K);
        if Offs[K + 1] - Offs[K] < 1E-9 then F := 1 else F := (T - Offs[K]) / (Offs[K + 1] - Offs[K]);
        C.R := Round(Cols[K].R + (Cols[K + 1].R - Cols[K].R) * F);
        C.G := Round(Cols[K].G + (Cols[K + 1].G - Cols[K].G) * F);
        C.B := Round(Cols[K].B + (Cols[K + 1].B - Cols[K].B) * F);
        C.A := Cols[K].A + (Cols[K + 1].A - Cols[K].A) * F;
      end;
      P.Lut[I] := PremulOf(C, Opacity);
    end;
    Result := True;
  finally
    Chain.Free;
  end;
end;

function TSvgRenderer.MakePaint(const Spec: TSvgPaintSpec; const St: TSvgStyle; Opacity: Double;
  const CTM: TAffine; HaveBox: Boolean; BX0, BY0, BX1, BY1: Double; out P: TPaint): Boolean;
var
  Ref: TSvgNode;
begin
  FillChar(P, SizeOf(P), 0);
  P.Kind := ptNone;
  Result := False;
  if Spec.None then Exit;
  if Spec.Url <> '' then
  begin
    Ref := Lookup(Spec.Url);
    if (Ref <> nil) and ((Ref.Name = 'linearGradient') or (Ref.Name = 'radialGradient')) then
    begin
      Result := BuildGradient(Ref, Opacity, CTM, HaveBox, BX0, BY0, BX1, BY1, P);
      Exit;
    end;
    (* ---- svgplus ---- *)
    if (Ref <> nil) and (Ref.Name = 'pattern') then
    begin
      Result := BuildPattern(Ref, Opacity, CTM, HaveBox, BX0, BY0, BX1, BY1, P);
      if Result or (P.Kind = ptPattern) then
      begin
        if not Result then FreePaint(P);
        Exit;
      end;
      (* a pattern that cannot draw (no size, no content): the fallback colour *)
    end;
    (* ---- end svgplus ---- *)
    (* missing reference: fallback colour *)
    if Spec.HasFallback and not Spec.FallbackNone then
    begin
      P.Kind := ptSolid;
      P.Color := PremulOf(Spec.Fallback, Opacity);
      Result := True;
    end;
    Exit;
  end;
  P.Kind := ptSolid;
  if Spec.IsCurrent then P.Color := PremulOf(St.Color, Opacity)
  else P.Color := PremulOf(Spec.Color, Opacity);
  Result := P.Color.A > 0;
end;

(* ---------------------------------------------------------------- drawing *)

procedure TSvgRenderer.DrawShape(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
  const Clip: TByteArr; Opacity: Double);
var
  Path: TCurvePath;
  Poly, Stroked, UserPoly: TPolyPath;
  Mask: TAlphaMask;
  P: TPaint;
  BX0, BY0, BX1, BY1, SW, Sc, Off, Tot: Double;
  HaveBox: Boolean;
  SS: TStrokeStyle;
  Dash: TDoubleArray;
  I: Integer;
  DashStr: string;
begin
  Path := TCurvePath.Create;
  try
    if not BuildShape(N, St, Path) then Exit;
    HaveBox := False;
    BX0 := 0; BY0 := 0; BX1 := 0; BY1 := 0;
    if (St.Fill.Url <> '') or (St.Stroke.Url <> '') then
    begin
      UserPoly := Path.Flatten(AffIdentity, 0.01);
      try
        if UserPoly.NPts > 0 then
        begin
          UserPoly.Bounds(BX0, BY0, BX1, BY1);
          HaveBox := True;
        end;
      finally
        UserPoly.Free;
      end;
    end;
    Sc := AffScale(CTM);
    if Sc <= 0 then Exit;
    (* fill (lines have no interior) *)
    if (N.Name <> 'line') and MakePaint(St.Fill, St, St.FillOpacity * Opacity, CTM, HaveBox,
      BX0, BY0, BX1, BY1, P) then
    begin
      Poly := Path.Flatten(CTM, FlatTol);
      try
        RasterizePoly(Poly, C.W, C.H, St.FillEvenOdd, Mask);
        FillMask(C, Mask, P, Clip);
      finally
        Poly.Free;
        FreePaint(P);   (* svgplus *)
      end;
    end;
    (* stroke, built in user space so non-uniform transforms are right *)
    SW := Len(St.StrokeWidth, 2, St.FontSize, 1);
    if (SW > 0) and MakePaint(St.Stroke, St, St.StrokeOpacity * Opacity, CTM, HaveBox,
      BX0, BY0, BX1, BY1, P) then
    begin
      SS.Width := SW;
      SS.Join := St.Join;
      SS.Cap := St.Cap;
      SS.MiterLimit := St.MiterLimit;
      SS.Dashes := nil;
      DashStr := LowerTrim(St.DashArray);
      if (DashStr <> '') and (DashStr <> 'none') then
      begin
        Dash := ParseNumList(StringReplace(DashStr, '%', '', [rfReplaceAll]));
        Tot := 0;
        for I := 0 to High(Dash) do
        begin
          if Pos('%', DashStr) > 0 then Dash[I] := Dash[I] / 100 * Sqrt((Sqr(FVPW) + Sqr(FVPH)) / 2);
          if Dash[I] < 0 then
          begin
            Tot := 0;
            Break;
          end;
          Tot := Tot + Dash[I];
        end;
        if Tot > 0 then
        begin
          if Odd(Length(Dash)) then
          begin
            SetLength(Dash, Length(Dash) * 2);
            for I := 0 to Length(Dash) div 2 - 1 do Dash[Length(Dash) div 2 + I] := Dash[I];
          end;
          SS.Dashes := Dash;
        end;
      end;
      Off := Len(St.DashOffset, 2, St.FontSize, 0);
      SS.DashOffset := Off;
      UserPoly := Path.Flatten(AffIdentity, FlatTol / Sc);
      try
        Stroked := StrokePolyPath(UserPoly, SS, FlatTol / Sc);
        try
          Stroked.Transform(CTM);
          RasterizePoly(Stroked, C.W, C.H, False, Mask);
          FillMask(C, Mask, P, Clip);
        finally
          Stroked.Free;
        end;
      finally
        UserPoly.Free;
        FreePaint(P);   (* svgplus *)
      end;
    end;
    (* ---- svgplus ---- *)
    DrawMarkers(N, C, CTM, St, Clip, Path);
    (* ---- end svgplus ---- *)
  finally
    Path.Free;
  end;
end;

function DecodeDataUri(const Uri: string; out Data: TBytes): Boolean;
var
  P: Integer;
  Head, Body: string;
  I: Integer;
begin
  Result := False;
  Data := nil;
  P := Pos(',', Uri);
  if (LowerCase(Copy(Trim(Uri), 1, 5)) <> 'data:') or (P = 0) then Exit;
  Head := LowerCase(Copy(Uri, 1, P - 1));
  Body := Copy(Uri, P + 1, MaxInt);
  if Pos(';base64', Head) > 0 then
    Data := Base64Decode(Body)
  else
  begin
    (* percent-encoded *)
    SetLength(Data, Length(Body));
    P := 0;
    I := 1;
    while I <= Length(Body) do
    begin
      if (Body[I] = '%') and (I + 2 <= Length(Body)) and (HexDigit(Body[I + 1]) >= 0) and
        (HexDigit(Body[I + 2]) >= 0) then
      begin
        Data[P] := HexDigit(Body[I + 1]) * 16 + HexDigit(Body[I + 2]);
        Inc(I, 3);
      end
      else
      begin
        Data[P] := Ord(Body[I]) and $FF;
        Inc(I);
      end;
      Inc(P);
    end;
    SetLength(Data, P);
  end;
  Result := Length(Data) > 0;
end;

function DecodeImageBytes(const Data: TBytes; const BaseDir: string): TRaster;
var
  D: Integer;
  MS: TMemoryStream;
  Doc: TImgDocument;
begin
  Result := nil;
  if Length(Data) < 8 then Exit;
  if IsPNGSignature(Data) then
  begin
    Result := DecodePNG(Data, 0, Length(Data), D);
    Exit;
  end;
  if (Data[0] = $FF) and (Data[1] = $D8) then
  begin
    if Assigned(SvgJpegDecoder) then Result := SvgJpegDecoder(Data);
    Exit;
  end;
  (* any other format the engine knows (GIF, BMP, WebP ...) *)
  MS := TMemoryStream.Create;
  try
    MS.WriteBuffer(Data[0], Length(Data));
    MS.Position := 0;
    try
      Doc := LoadImageFromStream(MS, '');
      try
        Result := TRaster.Create(Doc.Width, Doc.Height);
        Doc.Composite(Result, False);
      finally
        Doc.Free;
      end;
    except
      on E: Exception do Result := nil;
    end;
  finally
    MS.Free;
  end;
  if BaseDir = '' then ;
end;

(* draws Img mapped by M (image pixels -> device) *)
procedure DrawRaster(C: TCanvas8; Img: TRaster; const M: TAffine; Opacity: Double; const Clip: TByteArr);
var
  Inv: TAffine;
  X0, Y0, X1, Y1, X, Y, K, Cov, Op: Integer;
  Pt: array[0..3] of TDPoint;
  U, V, MinX, MaxX, MinY, MaxY: Double;
  S: TPixel;
  PM: TPremul;
begin
  if not AffInvert(M, Inv) then Exit;
  AffApply(M, 0, 0, Pt[0].X, Pt[0].Y);
  AffApply(M, Img.Width, 0, Pt[1].X, Pt[1].Y);
  AffApply(M, 0, Img.Height, Pt[2].X, Pt[2].Y);
  AffApply(M, Img.Width, Img.Height, Pt[3].X, Pt[3].Y);
  MinX := Pt[0].X; MaxX := MinX; MinY := Pt[0].Y; MaxY := MinY;
  for K := 1 to 3 do
  begin
    MinX := Min(MinX, Pt[K].X); MaxX := Max(MaxX, Pt[K].X);
    MinY := Min(MinY, Pt[K].Y); MaxY := Max(MaxY, Pt[K].Y);
  end;
  X0 := Max(0, Floor(MinX));
  Y0 := Max(0, Floor(MinY));
  X1 := Min(C.W, Ceil(MaxX));
  Y1 := Min(C.H, Ceil(MaxY));
  Op := Round(EnsureRange(Opacity, 0, 1) * 255);
  if Op = 0 then Exit;
  for Y := Y0 to Y1 - 1 do
    for X := X0 to X1 - 1 do
    begin
      AffApply(Inv, X + 0.5, Y + 0.5, U, V);
      if (U < 0) or (V < 0) or (U >= Img.Width) or (V >= Img.Height) then Continue;
      S := Img.SampleBilinear(U - 0.5, V - 0.5);
      if S.A = 0 then Continue;
      PM.A := S.A;
      PM.R := (S.R * S.A + 127) div 255;
      PM.G := (S.G * S.A + 127) div 255;
      PM.B := (S.B * S.A + 127) div 255;
      Cov := Op;
      if Clip <> nil then Cov := (Cov * Clip[Y * C.W + X] + 127) div 255;
      BlendPremul(C.Px[Y * C.W + X], PM, Cov);
    end;
  C.Touch(X0, Y0, X1, Y1);
end;

procedure TSvgRenderer.DrawImage(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
  const Clip: TByteArr);
var
  Href, FN: string;
  Data: TBytes;
  Img: TRaster;
  X, Y, W, H: Double;
  VB: TDoubleArray;
  M: TAffine;
  FS: TFileStream;
begin
  Href := Trim(HrefOf(N));
  if Href = '' then Exit;
  Data := nil;
  if not DecodeDataUri(Href, Data) then
  begin
    (* relative file next to the SVG *)
    if (FBaseDir = '') or (Pos('://', Href) > 0) then Exit;
    FN := StringReplace(Href, '/', PathDelim, [rfReplaceAll]);
    if LowerCase(Copy(FN, 1, 5)) = 'file:' then Exit;
    FN := IncludeTrailingPathDelimiter(FBaseDir) + FN;
    if not FileExists(FN) then Exit;
    FS := TFileStream.Create(FN, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Data, FS.Size);
      if FS.Size > 0 then FS.ReadBuffer(Data[0], FS.Size);
    finally
      FS.Free;
    end;
  end;
  try
    Img := DecodeImageBytes(Data, FBaseDir);
  except
    on E: Exception do Img := nil;
  end;
  if Img = nil then Exit;
  try
    if (Img.Width < 1) or (Img.Height < 1) then Exit;
    X := Len(N.Attr('x'), 0, St.FontSize, 0);
    Y := Len(N.Attr('y'), 1, St.FontSize, 0);
    if N.HasAttr('width') then W := Len(N.Attr('width'), 0, St.FontSize, 0) else W := Img.Width;
    if N.HasAttr('height') then H := Len(N.Attr('height'), 1, St.FontSize, 0) else H := Img.Height;
    if not N.HasAttr('width') and N.HasAttr('height') then W := H * Img.Width / Img.Height;
    if not N.HasAttr('height') and N.HasAttr('width') then H := W * Img.Height / Img.Width;
    if (W <= 0) or (H <= 0) then Exit;
    SetLength(VB, 4);
    VB[0] := 0; VB[1] := 0; VB[2] := Img.Width; VB[3] := Img.Height;
    M := ViewBoxTransform(VB, N.Attr('preserveAspectRatio'), X, Y, W, H);
    DrawRaster(C, Img, AffMul(M, CTM), 1, Clip);
  finally
    Img.Free;
  end;
end;

(* ---- svgplus ---- *)
{$I ImgSvgPlus.inc}
(* ---- end svgplus ---- *)

procedure TSvgRenderer.DrawText(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
  const Clip: TByteArr; AsMask: Boolean; var Plane: TByteArr);
var
  Txt: string;
  Xs, Ys: TDoubleArray;
  X, Y, Sc, Base, Adv: Double;
  Ras: TRaster;
  M, Inv, Full: TAffine;
  Mask: TAlphaMask;
  P: TPaint;
  Pt: array[0..3] of TDPoint;
  MinX, MaxX, MinY, MaxY, U, V: Double;
  I, K, PX, PY, A: Integer;
  S: TPixel;
begin
  if not Assigned(SvgTextRenderer) then Exit;
  Txt := N.AllText;
  (* ---- svgplus ---- *)
  if HasTextPath(N) then
  begin
    for I := 0 to N.Count - 1 do
      if N.Child(I).Name = 'textPath' then
        DrawTextPath(N.Child(I), C, CTM, St, Clip, AsMask, Plane);
    Txt := TextOutsidePaths(N);
  end;
  (* ---- end svgplus ---- *)
  Txt := StringReplace(Txt, #13, ' ', [rfReplaceAll]);
  Txt := StringReplace(Txt, #10, ' ', [rfReplaceAll]);
  Txt := StringReplace(Txt, #9, ' ', [rfReplaceAll]);
  while Pos('  ', Txt) > 0 do Txt := StringReplace(Txt, '  ', ' ', [rfReplaceAll]);
  Txt := Trim(Txt);
  if Txt = '' then Exit;
  Xs := ParseNumList(N.Attr('x'));
  Ys := ParseNumList(N.Attr('y'));
  if Length(Xs) > 0 then X := Xs[0] else X := 0;
  if Length(Ys) > 0 then Y := Ys[0] else Y := 0;
  (* first tspan with coordinates *)
  for I := 0 to N.Count - 1 do
    if (N.Child(I).Name = 'tspan') and (Length(Xs) = 0) and N.Child(I).HasAttr('x') then
    begin
      Xs := ParseNumList(N.Child(I).Attr('x'));
      Ys := ParseNumList(N.Child(I).Attr('y'));
      if Length(Xs) > 0 then X := Xs[0];
      if Length(Ys) > 0 then Y := Ys[0];
      Break;
    end;
  X := X + Len(N.Attr('dx'), 0, St.FontSize, 0);
  Y := Y + Len(N.Attr('dy'), 1, St.FontSize, 0);
  Sc := AffScale(CTM);
  if (Sc <= 0) or (St.FontSize <= 0) then Exit;
  Ras := SvgTextRenderer(Txt, St.FontFamily, St.FontSize * Sc, St.Bold, St.Italic, Base);
  if Ras = nil then Exit;
  try
    (* raster pixels -> user units *)
    Adv := Ras.Width / Sc;
    case St.Anchor of
      1: X := X - Adv / 2;
      2: X := X - Adv;
    end;
    M := Affine(1 / Sc, 0, 0, 1 / Sc, X, Y - Base / Sc);
    Full := AffMul(M, CTM);
    if not AffInvert(Full, Inv) then Exit;
    AffApply(Full, 0, 0, Pt[0].X, Pt[0].Y);
    AffApply(Full, Ras.Width, 0, Pt[1].X, Pt[1].Y);
    AffApply(Full, 0, Ras.Height, Pt[2].X, Pt[2].Y);
    AffApply(Full, Ras.Width, Ras.Height, Pt[3].X, Pt[3].Y);
    MinX := Pt[0].X; MaxX := MinX; MinY := Pt[0].Y; MaxY := MinY;
    for K := 1 to 3 do
    begin
      MinX := Min(MinX, Pt[K].X); MaxX := Max(MaxX, Pt[K].X);
      MinY := Min(MinY, Pt[K].Y); MaxY := Max(MaxY, Pt[K].Y);
    end;
    Mask.X0 := Max(0, Floor(MinX));
    Mask.Y0 := Max(0, Floor(MinY));
    Mask.W := Min(C.W, Ceil(MaxX)) - Mask.X0;
    Mask.H := Min(C.H, Ceil(MaxY)) - Mask.Y0;
    if (Mask.W <= 0) or (Mask.H <= 0) then Exit;
    SetLength(Mask.Data, Mask.W * Mask.H);
    for PY := 0 to Mask.H - 1 do
      for PX := 0 to Mask.W - 1 do
      begin
        AffApply(Inv, Mask.X0 + PX + 0.5, Mask.Y0 + PY + 0.5, U, V);
        if (U < 0) or (V < 0) or (U >= Ras.Width) or (V >= Ras.Height) then A := 0
        else
        begin
          S := Ras.SampleBilinear(U - 0.5, V - 0.5);
          A := S.A;
        end;
        Mask.Data[PY * Mask.W + PX] := A;
      end;
    if AsMask then
    begin
      for PY := 0 to Mask.H - 1 do
        for PX := 0 to Mask.W - 1 do
        begin
          I := (Mask.Y0 + PY) * C.W + Mask.X0 + PX;
          A := Mask.Data[PY * Mask.W + PX];
          Plane[I] := Plane[I] + (A * (255 - Plane[I]) + 127) div 255;
        end;
      Exit;
    end;
    if MakePaint(St.Fill, St, St.FillOpacity, CTM, True, X, Y - St.FontSize, X + Adv, Y, P) then
      FillMask(C, Mask, P, Clip);
    FreePaint(P);   (* svgplus *)
  finally
    Ras.Free;
  end;
end;

(* coverage plane of a clipPath (union of its children), nil = no clip *)
function TSvgRenderer.ClipPlane(const Ref: string; const CTM: TAffine; N: TSvgNode;
  const St: TSvgStyle): TByteArr;
var
  CP, Ch, Target: TSvgNode;
  M, ChM: TAffine;
  I, K: Integer;
  Path: TCurvePath;
  Poly: TPolyPath;
  Mask: TAlphaMask;
  ChSt: TSvgStyle;
  BX0, BY0, BX1, BY1: Double;
  Inner: TByteArr;
  Dummy: TCanvas8;
  procedure AddMask(const MM: TAlphaMask);
  var
    X, Y, J, A: Integer;
  begin
    for Y := 0 to MM.H - 1 do
      for X := 0 to MM.W - 1 do
      begin
        A := MM.Data[Y * MM.W + X];
        if A = 0 then Continue;
        J := (MM.Y0 + Y) * FW + MM.X0 + X;
        Result[J] := Result[J] + (A * (255 - Result[J]) + 127) div 255;
      end;
  end;
begin
  Result := nil;
  CP := Lookup(Ref);
  if (CP = nil) or (CP.Name <> 'clipPath') then
  begin
    (* a reference to a missing clip path: SVG says the element is not rendered *)
    SetLength(Result, FW * FH);
    if Length(Result) > 0 then FillChar(Result[0], Length(Result), 0);
    Exit;
  end;
  if FUseStack.IndexOf(CP) >= 0 then Exit;
  FUseStack.Add(CP);
  try
    SetLength(Result, FW * FH);
    if Length(Result) > 0 then FillChar(Result[0], Length(Result), 0);
    M := AffMul(ParseTransform(CP.Attr('transform')), CTM);
    if LowerTrim(CP.Attr('clipPathUnits')) = 'objectboundingbox' then
    begin
      if not ElementBBox(N, St, BX0, BY0, BX1, BY1) then Exit;
      M := AffMul(Affine(BX1 - BX0, 0, 0, BY1 - BY0, BX0, BY0), M);
    end;
    Path := TCurvePath.Create;
    try
      for I := 0 to CP.Count - 1 do
      begin
        Ch := CP.Child(I);
        ChSt := DefaultStyle;
        ApplyStyle(CP, ChSt);
        ApplyStyle(Ch, ChSt);
        if LowerTrim(Ch.Props.Values['display']) = 'none' then Continue;
        if not ChSt.Visible then Continue;
        ChM := AffMul(ParseTransform(Ch.Attr('transform')), M);
        Target := Ch;
        if Ch.Name = 'use' then
        begin
          Target := Lookup(HrefOf(Ch));
          if Target = nil then Continue;
          ChM := AffMul(Affine(1, 0, 0, 1, Len(Ch.Attr('x'), 0, 16, 0), Len(Ch.Attr('y'), 1, 16, 0)), ChM);
          ChM := AffMul(ParseTransform(Target.Attr('transform')), ChM);
          ApplyStyle(Target, ChSt);
        end;
        if Target.Name = 'text' then
        begin
          Dummy := TCanvas8.Create(0, 0);
          try
            Dummy.W := FW;
            Dummy.H := FH;
            Inner := Result;
            DrawText(Target, Dummy, ChM, ChSt, nil, True, Inner);
            Result := Inner;
          finally
            Dummy.Free;
          end;
          Continue;
        end;
        if not BuildShape(Target, ChSt, Path) then Continue;
        Poly := Path.Flatten(ChM, FlatTol);
        try
          RasterizePoly(Poly, FW, FH, ChSt.ClipEvenOdd, Mask);
          AddMask(Mask);
        finally
          Poly.Free;
        end;
      end;
    finally
      Path.Free;
    end;
    (* a clip path can itself be clipped *)
    if Pos('url(', CP.Props.Values['clip-path']) > 0 then
    begin
      Inner := ClipPlane(Copy(CP.Props.Values['clip-path'], 5, Pos(')', CP.Props.Values['clip-path']) - 5),
        CTM, N, St);
      if Inner <> nil then
        for K := 0 to High(Result) do Result[K] := (Result[K] * Inner[K] + 127) div 255;
    end;
  finally
    FUseStack.Delete(FUseStack.IndexOf(CP));
  end;
end;

(* luminance mask plane, nil = no mask *)
function TSvgRenderer.MaskPlane(const Ref: string; const CTM: TAffine; N: TSvgNode;
  const St: TSvgStyle): TByteArr;
var
  MN: TSvgNode;
  Layer: TCanvas8;
  I: Integer;
  L: Integer;
  M: TAffine;
  BX0, BY0, BX1, BY1: Double;
  MSt: TSvgStyle;
  Px: TPremul;
begin
  Result := nil;
  MN := Lookup(Ref);
  if (MN = nil) or (MN.Name <> 'mask') then Exit;
  if FUseStack.IndexOf(MN) >= 0 then Exit;
  FUseStack.Add(MN);
  Layer := TCanvas8.Create(FW, FH);
  try
    M := CTM;
    if LowerTrim(MN.Attr('maskContentUnits')) = 'objectboundingbox' then
    begin
      if not ElementBBox(N, St, BX0, BY0, BX1, BY1) then Exit;
      M := AffMul(Affine(BX1 - BX0, 0, 0, BY1 - BY0, BX0, BY0), M);
    end;
    MSt := DefaultStyle;
    ApplyStyle(MN, MSt);
    RenderChildren(MN, Layer, M, MSt, nil);
    SetLength(Result, FW * FH);
    for I := 0 to FW * FH - 1 do
    begin
      Px := Layer.Px[I];
      (* luminance of the premultiplied colour = luminance * alpha *)
      L := (Px.R * 54 + Px.G * 183 + Px.B * 19 + 128) shr 8;
      if L > 255 then L := 255;
      Result[I] := L;
    end;
  finally
    Layer.Free;
    FUseStack.Delete(FUseStack.IndexOf(MN));
  end;
end;

procedure TSvgRenderer.RenderChildren(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
  const Clip: TByteArr);
var
  I: Integer;
begin
  for I := 0 to N.Count - 1 do
    RenderNode(N.Child(I), C, CTM, St, Clip);
end;

function UrlRef(const V: string): string;
var
  P, Q: Integer;
begin
  Result := '';
  P := Pos('url(', LowerCase(V));
  if P = 0 then Exit;
  Q := Pos(')', V);
  if Q = 0 then Q := Length(V) + 1;
  Result := Trim(Copy(V, P + 4, Q - P - 4));
  Result := StringReplace(StringReplace(Result, '"', '', [rfReplaceAll]), '''', '', [rfReplaceAll]);
end;

procedure TSvgRenderer.RenderNode(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const Parent: TSvgStyle;
  const Clip: TByteArr);
var
  St: TSvgStyle;
  M, VBM: TAffine;
  Opacity: Double;
  Layer: TCanvas8;
  ClipP, MaskP, Dummy, RectClip: TByteArr;
  Nm, ClipRef, MaskRef, FilterRef: string;
  NeedLayer, IsShape: Boolean;
  Target: TSvgNode;
  X, Y, W, H, SavedW, SavedH: Double;
  VB: TDoubleArray;
  I: Integer;
  Poly: TPolyPath;
  RPath: TCurvePath;
  RMask: TAlphaMask;
  K, PX, PY: Integer;
begin
  Nm := N.Name;
  if (Nm = 'defs') or (Nm = 'symbol') or (Nm = 'clipPath') or (Nm = 'mask') or (Nm = 'style') or
    (Nm = 'linearGradient') or (Nm = 'radialGradient') or (Nm = 'pattern') or (Nm = 'marker') or
    (Nm = 'title') or (Nm = 'desc') or (Nm = 'metadata') or (Nm = 'filter') or (Nm = 'script') or
    (Nm = 'stop') or (Nm = 'font') or (Nm = 'foreignObject') or (Pos(':', Nm) > 0) or
    (Nm = '#document') and False then Exit;
  if FDepth > 64 then Exit;
  if N.Props = nil then Exit;
  if LowerTrim(N.Props.Values['display']) = 'none' then Exit;
  St := Parent;
  ApplyStyle(N, St);
  M := AffMul(ParseTransform(N.Attr('transform')), CTM);
  Opacity := 1;
  if N.Props.Values['opacity'] <> '' then
  begin
    if Pos('%', N.Props.Values['opacity']) > 0 then
      Opacity := EnsureRange(StrToNum(N.Props.Values['opacity'], 100) / 100, 0, 1)
    else
      Opacity := EnsureRange(StrToNum(N.Props.Values['opacity'], 1), 0, 1);
  end;
  if Opacity <= 0 then Exit;
  ClipRef := UrlRef(N.Props.Values['clip-path']);
  MaskRef := UrlRef(N.Props.Values['mask']);
  FilterRef := UrlRef(N.Props.Values['filter']);   (* svgplus *)
  IsShape := (Nm = 'path') or (Nm = 'rect') or (Nm = 'circle') or (Nm = 'ellipse') or (Nm = 'line') or
    (Nm = 'polyline') or (Nm = 'polygon');
  (* a shape with only a fill or only a stroke can take the opacity directly *)
  NeedLayer := (ClipRef <> '') or (MaskRef <> '') or (FilterRef <> '') or
    ((Opacity < 1) and not (IsShape and (St.Fill.None or St.Stroke.None) and
    (St.MarkerStart + St.MarkerMid + St.MarkerEnd = '')) and (Nm <> 'image'));
  Inc(FDepth);
  try
    if NeedLayer then
    begin
      ClipP := nil;
      MaskP := nil;
      if ClipRef <> '' then
      begin
        ClipP := ClipPlane(ClipRef, M, N, St);
        if ClipP = nil then ClipRef := '';
      end;
      if MaskRef <> '' then MaskP := MaskPlane(MaskRef, M, N, St);
      Layer := TCanvas8.Create(C.W, C.H);
      try
        if IsShape then
        begin
          if St.Visible then DrawShape(N, Layer, M, St, nil, 1);
        end
        else if Nm = 'image' then
        begin
          if St.Visible then DrawImage(N, Layer, M, St, nil);
        end
        else if Nm = 'text' then
        begin
          Dummy := nil;
          if St.Visible then DrawText(N, Layer, M, St, nil, False, Dummy);
        end
        else
        begin
          (* group-like: render the element itself without its opacity/clip again *)
          Target := N;
          N.Props.Values['opacity'] := '';
          N.Props.Values['clip-path'] := '';
          N.Props.Values['mask'] := '';
          N.Props.Values['filter'] := '';   (* svgplus *)
          try
            RenderNode(Target, Layer, CTM, Parent, nil);
          finally
            N.Props.Values['opacity'] := FloatToStr(Opacity);
            if ClipRef <> '' then N.Props.Values['clip-path'] := 'url(' + ClipRef + ')';
            if MaskRef <> '' then N.Props.Values['mask'] := 'url(' + MaskRef + ')';
            if FilterRef <> '' then N.Props.Values['filter'] := 'url(' + FilterRef + ')';   (* svgplus *)
          end;
        end;
        (* ---- svgplus ---- *)
        if (FilterRef <> '') and not ApplyFilter(FilterRef, Layer, M, N, St) then Exit;
        (* ---- end svgplus ---- *)
        (* combine with the clip of the caller *)
        if Clip <> nil then
        begin
          if ClipP = nil then ClipP := Clip
          else
          begin
            ClipP := Copy(ClipP, 0, Length(ClipP));
            for K := 0 to High(ClipP) do ClipP[K] := (ClipP[K] * Clip[K] + 127) div 255;
          end;
        end;
        CompositeLayer(C, Layer, Opacity, ClipP, MaskP);
      finally
        Layer.Free;
      end;
      Exit;
    end;

    if IsShape then
    begin
      if St.Visible then DrawShape(N, C, M, St, Clip, Opacity);
    end
    else if (Nm = 'g') or (Nm = 'a') then
      RenderChildren(N, C, M, St, Clip)
    else if Nm = 'switch' then
    begin
      for I := 0 to N.Count - 1 do
        if (Pos(':', N.Child(I).Name) = 0) and (N.Child(I).Name <> 'foreignObject') then
        begin
          RenderNode(N.Child(I), C, M, St, Clip);
          Break;
        end;
    end
    else if Nm = 'image' then
    begin
      if St.Visible then
      begin
        if Opacity < 1 then
        begin
          Layer := TCanvas8.Create(C.W, C.H);
          try
            DrawImage(N, Layer, M, St, nil);
            CompositeLayer(C, Layer, Opacity, Clip, nil);
          finally
            Layer.Free;
          end;
        end
        else
          DrawImage(N, C, M, St, Clip);
      end;
    end
    else if Nm = 'text' then
    begin
      Dummy := nil;
      if St.Visible then DrawText(N, C, M, St, Clip, False, Dummy);
    end
    else if Nm = 'use' then
    begin
      Target := Lookup(HrefOf(N));
      if (Target = nil) or (FUseStack.IndexOf(Target) >= 0) or (FUseStack.Count > 32) then Exit;
      (* a use may not reference one of its own ancestors *)
      FUseStack.Add(Target);
      try
        M := AffMul(Affine(1, 0, 0, 1, Len(N.Attr('x'), 0, St.FontSize, 0), Len(N.Attr('y'), 1, St.FontSize, 0)), M);
        if (Target.Name = 'symbol') or (Target.Name = 'svg') then
        begin
          SavedW := FVPW;
          SavedH := FVPH;
          if N.HasAttr('width') then W := Len(N.Attr('width'), 0, St.FontSize, 0)
          else if Target.HasAttr('width') then W := Len(Target.Attr('width'), 0, St.FontSize, FVPW)
          else W := FVPW;
          if N.HasAttr('height') then H := Len(N.Attr('height'), 1, St.FontSize, 0)
          else if Target.HasAttr('height') then H := Len(Target.Attr('height'), 1, St.FontSize, FVPH)
          else H := FVPH;
          VB := ParseNumList(Target.Attr('viewBox'));
          X := 0;
          Y := 0;
          if Target.Name = 'svg' then
          begin
            X := Len(Target.Attr('x'), 0, St.FontSize, 0);
            Y := Len(Target.Attr('y'), 1, St.FontSize, 0);
          end;
          VBM := ViewBoxTransform(VB, Target.Attr('preserveAspectRatio'), X, Y, W, H);
          if Length(VB) >= 4 then
          begin
            FVPW := VB[2];
            FVPH := VB[3];
          end;
          St.Visible := St.Visible;
          ApplyStyle(Target, St);
          M := AffMul(AffMul(ParseTransform(Target.Attr('transform')), VBM), M);
          RenderChildren(Target, C, M, St, Clip);
          FVPW := SavedW;
          FVPH := SavedH;
        end
        else
        begin
          (* render the referenced element as a child of use *)
          RenderNode(Target, C, M, St, Clip);
        end;
      finally
        FUseStack.Delete(FUseStack.IndexOf(Target));
      end;
    end
    else if Nm = 'svg' then
    begin
      (* nested viewport *)
      SavedW := FVPW;
      SavedH := FVPH;
      X := Len(N.Attr('x'), 0, St.FontSize, 0);
      Y := Len(N.Attr('y'), 1, St.FontSize, 0);
      W := Len(N.Attr('width'), 0, St.FontSize, FVPW);
      if not N.HasAttr('width') then W := FVPW;
      H := Len(N.Attr('height'), 1, St.FontSize, FVPH);
      if not N.HasAttr('height') then H := FVPH;
      if (W <= 0) or (H <= 0) then Exit;
      VB := ParseNumList(N.Attr('viewBox'));
      VBM := ViewBoxTransform(VB, N.Attr('preserveAspectRatio'), X, Y, W, H);
      (* viewport clip (overflow hidden by default) *)
      RectClip := nil;
      if (LowerTrim(N.Props.Values['overflow']) <> 'visible') and
        (LowerTrim(N.Props.Values['overflow']) <> 'auto') then
      begin
        RPath := TCurvePath.Create;
        try
          RPath.AddRect(X, Y, W, H, 0, 0);
          Poly := RPath.Flatten(M, FlatTol);
          try
            RasterizePoly(Poly, FW, FH, False, RMask);
          finally
            Poly.Free;
          end;
        finally
          RPath.Free;
        end;
        SetLength(RectClip, FW * FH);
        if Length(RectClip) > 0 then FillChar(RectClip[0], Length(RectClip), 0);
        for PY := 0 to RMask.H - 1 do
          for PX := 0 to RMask.W - 1 do
          begin
            K := (RMask.Y0 + PY) * FW + RMask.X0 + PX;
            RectClip[K] := RMask.Data[PY * RMask.W + PX];
            if Clip <> nil then RectClip[K] := (RectClip[K] * Clip[K] + 127) div 255;
          end;
      end
      else
        RectClip := Clip;
      if Length(VB) >= 4 then
      begin
        FVPW := VB[2];
        FVPH := VB[3];
      end
      else
      begin
        FVPW := W;
        FVPH := H;
      end;
      RenderChildren(N, C, AffMul(VBM, M), St, RectClip);
      FVPW := SavedW;
      FVPH := SavedH;
    end;
  finally
    Dec(FDepth);
  end;
end;

function FindSvgRoot(Doc: TSvgNode): TSvgNode;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to Doc.Count - 1 do
    if Doc.Child(I).Name = 'svg' then
    begin
      Result := Doc.Child(I);
      Exit;
    end;
end;

(* intrinsic size of a root svg element in px *)
procedure RootSize(R: TSvgNode; out W, H: Double; out VB: TDoubleArray);
var
  Tmp: TSvgRenderer;
  WS, HS: string;
begin
  VB := ParseNumList(R.Attr('viewBox'));
  if (Length(VB) >= 4) and ((VB[2] <= 0) or (VB[3] <= 0)) then SetLength(VB, 0);
  Tmp := TSvgRenderer.Create(R, 1, 1, '');
  try
    if Length(VB) >= 4 then
    begin
      Tmp.FVPW := VB[2];
      Tmp.FVPH := VB[3];
    end
    else
    begin
      Tmp.FVPW := 300;
      Tmp.FVPH := 150;
    end;
    WS := Trim(R.Attr('width'));
    HS := Trim(R.Attr('height'));
    if Pos('%', WS) > 0 then WS := '';
    if Pos('%', HS) > 0 then HS := '';
    W := Tmp.Len(WS, 0, 16, -1);
    H := Tmp.Len(HS, 1, 16, -1);
    if (W <= 0) and (H <= 0) then
    begin
      if Length(VB) >= 4 then
      begin
        W := VB[2];
        H := VB[3];
      end
      else
      begin
        W := 300;
        H := 150;
      end;
    end
    else if W <= 0 then
    begin
      if Length(VB) >= 4 then W := H * VB[2] / VB[3] else W := 300;
    end
    else if H <= 0 then
    begin
      if Length(VB) >= 4 then H := W * VB[3] / VB[2] else H := 150;
    end;
  finally
    Tmp.Free;
  end;
end;

procedure TSvgRenderer.SetupRoot(out CTM: TAffine);
var
  W, H: Double;
  VB: TDoubleArray;
begin
  RootSize(FRoot, W, H, VB);
  (* the root viewport is W x H user px, scaled to the output *)
  CTM := ViewBoxTransform(VB, FRoot.Attr('preserveAspectRatio'), 0, 0, W, H);
  CTM := AffMul(CTM, Affine(FW / W, 0, 0, FH / H, 0, 0));
  if Length(VB) >= 4 then
  begin
    FVPW := VB[2];
    FVPH := VB[3];
  end
  else
  begin
    FVPW := W;
    FVPH := H;
  end;
end;

function TSvgRenderer.Render: TRaster;
var
  C: TCanvas8;
  CTM: TAffine;
  St: TSvgStyle;
  I: Integer;
  P: PPixel;
  Q: TPremul;
begin
  C := TCanvas8.Create(FW, FH);
  try
    SetupRoot(CTM);
    St := DefaultStyle;
    ApplyStyle(FRoot, St);
    (* the root element: its children (its own transform is ignored in SVG 1.1) *)
    FRoot.Props.Values['transform'] := '';
    if (FRoot.Props.Values['opacity'] <> '') or (FRoot.Props.Values['clip-path'] <> '') or
      (FRoot.Props.Values['mask'] <> '') or (FRoot.Props.Values['filter'] <> '') then
    begin
      FRoot.Name := 'g';
      try
        RenderNode(FRoot, C, CTM, DefaultStyle, nil);
      finally
        FRoot.Name := 'svg';
      end;
    end
    else
      RenderChildren(FRoot, C, CTM, St, nil);
    Result := TRaster.Create(FW, FH);
    for I := 0 to FW * FH - 1 do
    begin
      Q := C.Px[I];
      P := @Result.Data[I];
      if Q.A = 0 then P^ := clTransparentPx
      else
      begin
        P^.A := Q.A;
        P^.R := Min(255, (Q.R * 255 + Q.A div 2) div Q.A);
        P^.G := Min(255, (Q.G * 255 + Q.A div 2) div Q.A);
        P^.B := Min(255, (Q.B * 255 + Q.A div 2) div Q.A);
      end;
    end;
  finally
    C.Free;
  end;
end;

(* ====================================================================== *)
(* public API                                                             *)
(* ====================================================================== *)

function SvgUnpack(const Data: TBytes): TBytes;
var
  P, Flags, XLen: Integer;
begin
  Result := Data;
  if (Length(Data) < 18) or (Data[0] <> $1F) or (Data[1] <> $8B) or (Data[2] <> 8) then Exit;
  Flags := Data[3];
  P := 10;
  if Flags and 4 <> 0 then
  begin
    XLen := Data[P] or (Data[P + 1] shl 8);
    Inc(P, 2 + XLen);
  end;
  if Flags and 8 <> 0 then
  begin
    while (P < Length(Data)) and (Data[P] <> 0) do Inc(P);
    Inc(P);
  end;
  if Flags and 16 <> 0 then
  begin
    while (P < Length(Data)) and (Data[P] <> 0) do Inc(P);
    Inc(P);
  end;
  if Flags and 2 <> 0 then Inc(P, 2);
  if P >= Length(Data) - 8 then SvgFail('damaged gzip data');
  Result := ZDecompressBuf(Data, P, Length(Data) - P - 8, -1, True);
end;

function ParseSvgData(const Data: TBytes): TSvgNode;
var
  Src: string;
  Rules: TObjectList;
  Root: TSvgNode;
  procedure CollectStyles(N: TSvgNode);
  var
    I: Integer;
  begin
    if (N.Name = 'style') and ((N.Attr('type') = '') or (Pos('css', LowerCase(N.Attr('type'))) > 0)) then
      ParseCss(N.AllText, Rules);
    for I := 0 to N.Count - 1 do CollectStyles(N.Child(I));
  end;
begin
  Src := Utf8BytesToString(SvgUnpack(Data));
  Result := ParseXml(Src);
  try
    Root := FindSvgRoot(Result);
    if Root = nil then SvgFail('no <svg> element found');
    Rules := TObjectList.Create(True);
    try
      CollectStyles(Result);
      Rules.Sort(CompareRules);
      ResolveProps(Result, Rules);
    finally
      Rules.Free;
    end;
  except
    Result.Free;
    raise;
  end;
end;

function SvgIntrinsicSize(const Data: TBytes; out W, H: Double): Boolean;
var
  Doc, Root: TSvgNode;
  VB: TDoubleArray;
begin
  Result := False;
  W := 0;
  H := 0;
  try
    Doc := ParseSvgData(Data);
  except
    on E: EImgFormat do Exit;
  end;
  try
    Root := FindSvgRoot(Doc);
    RootSize(Root, W, H, VB);
    Result := (W > 0) and (H > 0);
  finally
    Doc.Free;
  end;
end;

function RenderSvg(const Data: TBytes; W, H: Integer; const BaseDir: string): TRaster;
var
  Doc: TSvgNode;
  R: TSvgRenderer;
begin
  if (W < 1) or (H < 1) or (W > MaxSvgPixels) or (H > MaxSvgPixels) then
    SvgFail(Format('invalid output size %d x %d', [W, H]));
  Doc := ParseSvgData(Data);
  try
    R := TSvgRenderer.Create(FindSvgRoot(Doc), W, H, BaseDir);
    try
      Result := R.Render;
    finally
      R.Free;
    end;
  finally
    Doc.Free;
  end;
end;

function IsSvgHeader(const Header: TBytes): Boolean;
var
  S: string;
  I: Integer;
begin
  Result := False;
  if (Length(Header) >= 3) and (Header[0] = $1F) and (Header[1] = $8B) then Exit; (* svgz: by extension *)
  S := '';
  for I := 0 to High(Header) do
    if Header[I] >= 32 then S := S + Char(Header[I]) else S := S + ' ';
  S := LowerCase(S);
  Result := (Pos('<svg', S) > 0) or ((Pos('<?xml', S) > 0) and (Pos('svg', S) > 0));
end;

function LoadSvgScaled(const Data: TBytes; Scale: Double; const BaseDir: string): TImgDocument;
var
  W, H: Double;
  R: TRaster;
  IW, IH: Integer;
begin
  if not SvgIntrinsicSize(Data, W, H) then SvgFail('not an SVG document');
  if Scale <= 0 then Scale := 1;
  IW := Max(1, Round(W * Scale));
  IH := Max(1, Round(H * Scale));
  if (IW > MaxSvgPixels) or (IH > MaxSvgPixels) then
    SvgFail(Format('the image would be too large (%d x %d)', [IW, IH]));
  R := RenderSvg(Data, IW, IH, BaseDir);
  try
    Result := TImgDocument.Create(IW, IH, clTransparentPx);
    Result[0].Raster.Assign(R);
    Result.DPI := Max(1, Round(96 * Scale));
    Result.Modified := False;
  finally
    R.Free;
  end;
end;

function LoadSvgDoc(S: TStream): TImgDocument;
var
  B: TBytes;
  N: Int64;
  BaseDir: string;
begin
  N := S.Size - S.Position;
  if N <= 0 then SvgFail('empty file');
  if N > 256 * 1024 * 1024 then SvgFail('file too large');
  SetLength(B, N);
  S.ReadBuffer(B[0], N);
  BaseDir := '';
  if S is TFileStream then BaseDir := ExtractFilePath(TFileStream(S).FileName);
  Result := LoadSvgScaled(B, 1, BaseDir);
end;

(* ---------------------------------------------------------------- export *)

function DefaultSvgExportOptions: TSvgExportOptions;
begin
  Result.Flatten := False;
end;

function SvgBlendModeName(M: TBlendMode): string;
begin
  case M of
    bmMultiply: Result := 'multiply';
    bmScreen: Result := 'screen';
    bmOverlay: Result := 'overlay';
    bmDarken: Result := 'darken';
    bmLighten: Result := 'lighten';
    bmDifference: Result := 'difference';
    bmAdd: Result := 'plus-lighter';
    bmColorDodge: Result := 'color-dodge';
    bmColorBurn: Result := 'color-burn';
  else
    Result := 'normal';  (* bmNormal, and bmSubtract which CSS cannot express *)
  end;
end;

function XmlEscape(const S: string): string;
begin
  Result := StringReplace(S, '&', '&amp;', [rfReplaceAll]);
  Result := StringReplace(Result, '<', '&lt;', [rfReplaceAll]);
  Result := StringReplace(Result, '>', '&gt;', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '&quot;', [rfReplaceAll]);
end;

function NumStr(V: Double): string;
var
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Result := FormatFloat('0.###', V, FS);
end;

procedure WriteStr(S: TStream; const T: string);
var
  B: TBytes;
  I, N: Integer;
begin
  (* ASCII only is written (names are escaped as character references) *)
  SetLength(B, Length(T) * 8);
  N := 0;
  for I := 1 to Length(T) do
  begin
    if Ord(T[I]) < 128 then
    begin
      B[N] := Ord(T[I]);
      Inc(N);
    end
    else
    begin
      (* FPC strings are UTF-8 bytes, Delphi UTF-16 units: write a character reference per unit
         (FPC) or code unit (Delphi); good enough for object names *)
      B[N] := Ord('?');
      Inc(N);
    end;
  end;
  if N > 0 then S.WriteBuffer(B[0], N);
end;

function AsciiName(const S: string): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    if (Ord(S[I]) >= 32) and (Ord(S[I]) < 127) then Result := Result + S[I]
    else Result := Result + '_';
end;

procedure SaveSvg(Doc: TImgDocument; S: TStream; const Opts: TSvgExportOptions);
var
  I: Integer;
  O: TImgObject;
  R: TRaster;
  Png: TBytes;
  Line: string;
  procedure WriteImage(Ras: TRaster; X, Y: Integer; Opacity: Byte; Mode: TBlendMode; const Name: string);
  var
    Attrs: string;
  begin
    Png := EncodePNG(Ras, Doc.DPI, 6);
    Attrs := '';
    if Opacity < 255 then Attrs := Attrs + ' opacity="' + NumStr(Opacity / 255) + '"';
    if Mode <> bmNormal then Attrs := Attrs + ' style="mix-blend-mode:' + SvgBlendModeName(Mode) + '"';
    if Name <> '' then Attrs := Attrs + ' id="' + XmlEscape(Name) + '"';
    WriteStr(S, '  <g' + Attrs + '>'#10);
    WriteStr(S, Format('    <image x="%d" y="%d" width="%d" height="%d" preserveAspectRatio="none" ' +
      'xlink:href="data:image/png;base64,', [X, Y, Ras.Width, Ras.Height]));
    WriteStr(S, Base64Encode(Png));
    WriteStr(S, '"/>'#10'  </g>'#10);
  end;
  function SafeId(const N: string; Idx: Integer): string;
  var
    K: Integer;
  begin
    Result := '';
    for K := 1 to Length(N) do
      if CharInSet(N[K], ['a'..'z', 'A'..'Z', '0'..'9', '-', '_']) then Result := Result + N[K]
      else Result := Result + '_';
    Result := 'obj' + IntToStr(Idx) + '_' + Result;
  end;
begin
  Line := '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    Format('<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" ' +
    'version="1.1" width="%d" height="%d" viewBox="0 0 %d %d"', [Doc.Width, Doc.Height, Doc.Width, Doc.Height]);
  if Opts.Flatten then Line := Line + '>'#10
  else Line := Line + ' style="isolation:isolate">'#10;
  WriteStr(S, Line);
  WriteStr(S, '  <!-- written by FMXPaint -->'#10);
  if Opts.Flatten then
  begin
    R := TRaster.Create(Doc.Width, Doc.Height);
    try
      Doc.Composite(R, False);
      WriteImage(R, 0, 0, 255, bmNormal, '');
    finally
      R.Free;
    end;
  end
  else
    for I := 0 to Doc.Count - 1 do
    begin
      O := Doc[I];
      if not O.Visible or (O.Raster.Width < 1) or (O.Raster.Height < 1) then Continue;
      WriteImage(O.Raster, O.Left, O.Top, O.Opacity, O.BlendMode, SafeId(AsciiName(O.Name), I));
    end;
  WriteStr(S, '</svg>'#10);
end;

procedure SaveSvgDoc(Doc: TImgDocument; S: TStream);
begin
  SaveSvg(Doc, S, DefaultSvgExportOptions);
end;

procedure SaveSvgz(Doc: TImgDocument; S: TStream; const Opts: TSvgExportOptions);
var
  MS: TMemoryStream;
  Plain, Deflated: TBytes;
  Hdr: array[0..9] of Byte;
  Tail: array[0..7] of Byte;
  Crc: Cardinal;
  N: Integer;
begin
  MS := TMemoryStream.Create;
  try
    SaveSvg(Doc, MS, Opts);
    SetLength(Plain, MS.Size);
    if MS.Size > 0 then Move(MS.Memory^, Plain[0], MS.Size);
  finally
    MS.Free;
  end;
  Deflated := DeflateRaw(Plain, 9);
  FillChar(Hdr, SizeOf(Hdr), 0);
  Hdr[0] := $1F; Hdr[1] := $8B; Hdr[2] := 8; Hdr[9] := 255;
  S.WriteBuffer(Hdr, 10);
  if Length(Deflated) > 0 then S.WriteBuffer(Deflated[0], Length(Deflated));
  Crc := Crc32Update($FFFFFFFF, Plain, 0, Length(Plain)) xor $FFFFFFFF;
  N := Length(Plain);
  Tail[0] := Crc and $FF; Tail[1] := (Crc shr 8) and $FF; Tail[2] := (Crc shr 16) and $FF; Tail[3] := Crc shr 24;
  Tail[4] := N and $FF; Tail[5] := (N shr 8) and $FF; Tail[6] := (N shr 16) and $FF; Tail[7] := (N shr 24) and $FF;
  S.WriteBuffer(Tail, 8);
end;

procedure SaveSvgzDoc(Doc: TImgDocument; S: TStream);
begin
  SaveSvgz(Doc, S, DefaultSvgExportOptions);
end;

initialization
  RegisterImageFormat('.svg', 'SVG drawing', LoadSvgDoc, SaveSvgDoc, IsSvgHeader);
  RegisterImageFormat('.svgz', 'SVG drawing, compressed', LoadSvgDoc, SaveSvgzDoc, nil);
finalization
  ColorTable.Free;
end.
