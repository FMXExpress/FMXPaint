unit ImgShapeEdit;

(*
  FMXPaint - editing the fill and stroke of shape and fill layers, and new
  vector shape layers.

  A shape layer (a PSD shape, or one made here) keeps its path
  (ImgPsdVector.TVecShape, TImgObject.VecShape) and its fill and stroke in
  the Photoshop blocks kept with the object (TImgObject.PsdKeep): the fill
  content 'SoCo' / 'GdFl' / 'PtFl' (and 'vscg', the same content as
  Photoshop CS6 and later store it), the path 'vmsk' / 'vsms' and the
  stroke 'vstk' (strokeStyle descriptor: on / off, fill on / off, width,
  alignment, caps, joins, miter limit, dashes, blend mode, opacity and its
  own content). Editing replaces those blocks, draws the object again from
  its path (ImgVecFill.RenderVecFill) and attaches the path again with the
  new pixel signature, so it keeps describing the pixels; the blocks are
  sealed with the new pixels (ImgPsdLayers.PsdKeepSeal), so PSD files get
  a real shape layer Photoshop reopens as editable, and .fxp files keep
  them in the 'PSDX' chunk (with the path in 'VSHP'). Descriptor keys this
  program does not model stay as they were. A fill layer without a path
  (solid colour / gradient / pattern over the canvas) has its fill edited
  the same way.

  Patterns: a pattern with no id gets one; patterns the document's kept
  'Patt' block does not hold are added to it (one 'Patt' block).

  Before a PSD file is written, a shape that was only moved (pixels
  unchanged, path still valid) gets its path block at its new place and
  its blocks sealed again (ImgPsd.PsdShapeBeforeWriteHook).

  Style as text (JSON; every key optional when merging):
    {"fill":{"type":"none"|"solid"|"gradient"|"pattern", ...content},
     "stroke":{"enabled":true,"width":3,"align":"inside"|"center"|"outside",
       "cap":"butt"|"round"|"square","join":"miter"|"round"|"bevel",
       "miter-limit":100,"dashes":[4,2],"dash-offset":0,"opacity":100,
       "mode":"normal","content":{"type":"solid"|"gradient"|"pattern",...}}}
  Content keys are the layer-effect keys (ImgLayerFx) of a colour /
  gradient / pattern overlay: "color"; "gradient", "style", "angle",
  "scale", "reverse", "align", "dither", "offset-x", "offset-y", "method";
  "pattern" {"id","name","width","height","data"}, "scale", "angle",
  "link", "phase-x", "phase-y".

  Macro commands (undo through the host):
    object.shape-set  style=<JSON>      the active shape's fill / stroke
    object.shape-new  kind=rect|ellipse|polygon rect=x,y,w,h
                      [points="x,y x,y ..."] [style=<JSON>] [name=...]
                      [opacity=0..100]
                                        a new shape layer above the active
                                        object
  Query:
    object.shape-get                    the active object's style, as above,
                                        with "kind" (shape / fill) and
                                        "path-valid"

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgPsdVector;

type
  TShapeFillType = (sfNone, sfSolid, sfGradient, sfPattern);

  TShapeStyle = class
  public
    FillType: TShapeFillType;
    (* the fill's content (a colour / gradient / pattern overlay), kept
       while the fill is off; never nil *)
    Fill: TLayerEffect;
    StrokeOn: Boolean;
    Width: Double;            (* pixels *)
    Align: Integer;           (* 0 inside, 1 centre, 2 outside *)
    Cap: Integer;             (* 0 butt, 1 round, 2 square *)
    Join: Integer;            (* 0 miter, 1 round, 2 bevel *)
    MiterLimit: Double;
    Dashes: TFxSingleArray;   (* in stroke widths; empty = solid *)
    DashOffset: Double;
    Opacity: Double;          (* 0..100 *)
    Mode: TBlendMode;
    Stroke: TLayerEffect;     (* the stroke's content; never nil *)
    constructor Create;
    destructor Destroy; override;
    function Clone: TShapeStyle;
    procedure SetFillKind(K: TFxKind);
    procedure SetStrokeKind(K: TFxKind);
  end;

(* O is a shape layer (a path that still describes its pixels) or a fill
   layer whose kept blocks are valid *)
function ShapeEditable(O: TImgObject): Boolean;
(* the fill and stroke of O (nil when O is neither a shape nor a fill layer) *)
function ShapeStyleOf(Doc: TImgDocument; O: TImgObject): TShapeStyle;
function ShapeStyleToJson(St: TShapeStyle): string;
(* applies the keys of S over St; raises EJsonError on malformed text *)
procedure ShapeStyleMerge(St: TShapeStyle; const S: string);
(* draws O again from its path with St, replaces its kept blocks and
   attaches the path again (raises Exception when O is not editable) *)
procedure ApplyShapeStyle(Doc: TImgDocument; O: TImgObject; St: TShapeStyle);
(* the pixels RenderVecFill draws for O with St, into a new object (tests,
   previews); nil when O is not editable *)
function RenderShapeStyle(Doc: TImgDocument; O: TImgObject; St: TShapeStyle): TImgObject;

(* ---- new shapes ---- (path coordinates: document pixels) *)
function VecRectPath(X0, Y0, X1, Y1: Double): TVecShape;
function VecEllipsePath(X0, Y0, X1, Y1: Double): TVecShape;
function VecPolygonPath(const Xs, Ys: array of Double): TVecShape;
(* a new shape layer from V (owned) styled by St, added above the active
   object; it becomes active *)
function NewShapeLayer(Doc: TImgDocument; V: TVecShape; St: TShapeStyle; const AName: string): TImgObject;
(* the default style: a solid fill of Color, no stroke *)
function DefaultShapeStyle(const Color: TPixel): TShapeStyle;
(* a Photoshop-style pattern id *)
function NewPatternId: string;

implementation

uses
  ImgJson, ImgMacro, ImgHiBit, ImgPsdDesc, ImgPsdLayers, ImgLayerFxPsd, ImgVecFill, ImgPsd;

const
  AlignIds: array[0..2] of string = ('inside', 'center', 'outside');
  CapIds: array[0..2] of string = ('butt', 'round', 'square');
  JoinIds: array[0..2] of string = ('miter', 'round', 'bevel');
  AlignPs: array[0..2] of string = ('strokeStyleAlignInside', 'strokeStyleAlignCenter', 'strokeStyleAlignOutside');
  CapPs: array[0..2] of string = ('strokeStyleButtCap', 'strokeStyleRoundCap', 'strokeStyleSquareCap');
  JoinPs: array[0..2] of string = ('strokeStyleMiterJoin', 'strokeStyleRoundJoin', 'strokeStyleBevelJoin');
  BlendPs: array[TBlendMode] of string = ('Nrml', 'Mltp', 'Scrn', 'Ovrl', 'Drkn', 'Lghn', 'Dfrn',
    'linearDodge', 'blendSubtraction', 'CDdg', 'CBrn', 'SftL', 'HrdL', 'vividLight', 'linearLight',
    'pinLight', 'hardMix', 'Xclu', 'blendDivide', 'linearBurn', 'darkerColor', 'lighterColor',
    'H   ', 'Strt', 'Clr ', 'Lmns', 'Dslv', 'passThrough');

type
  TShapeDblArray = array of Double;

var
  GIdCounter: Cardinal = 0;

function IdOf(const Ids: array of string; const S: string; Def: Integer): Integer;
var
  I: Integer;
begin
  Result := Def;
  for I := 0 to High(Ids) do
    if Ids[I] = LowerCase(Trim(S)) then
    begin
      Result := I;
      Exit;
    end;
end;

function NewPatternId: string;
var
  A, B: Cardinal;
begin
  Inc(GIdCounter);
  A := Cardinal(Trunc(Frac(Now) * 86400000)) xor (GIdCounter * 2654435761);
  B := Cardinal(Random($7FFFFFFF)) xor Cardinal(Trunc(Now)) xor (GIdCounter shl 16);
  Result := LowerCase(Format('%.8x-%.4x-%.4x-%.4x-%.8x%.4x', [A, (B shr 16) and $FFFF, B and $FFFF,
    (GIdCounter * 40503) and $FFFF, Cardinal(Random($7FFFFFFF)), Random($FFFF)]));
end;

{ ---- TShapeStyle ---- }

constructor TShapeStyle.Create;
begin
  inherited Create;
  FillType := sfSolid;
  Fill := TLayerEffect.Create(fxColorOverlay);
  Fill.Color := MakePixel(0, 0, 0);
  StrokeOn := False;
  Width := 3;
  Align := 0;
  Cap := 0;
  Join := 0;
  MiterLimit := 100;
  Dashes := nil;
  DashOffset := 0;
  Opacity := 100;
  Mode := bmNormal;
  Stroke := TLayerEffect.Create(fxColorOverlay);
  Stroke.Color := MakePixel(0, 0, 0);
end;

destructor TShapeStyle.Destroy;
begin
  Fill.Free;
  Stroke.Free;
  inherited;
end;

function TShapeStyle.Clone: TShapeStyle;
begin
  Result := TShapeStyle.Create;
  Result.FillType := FillType;
  Result.Fill.Free;
  Result.Fill := Fill.Clone;
  Result.StrokeOn := StrokeOn;
  Result.Width := Width;
  Result.Align := Align;
  Result.Cap := Cap;
  Result.Join := Join;
  Result.MiterLimit := MiterLimit;
  Result.Dashes := Copy(Dashes, 0, Length(Dashes));
  Result.DashOffset := DashOffset;
  Result.Opacity := Opacity;
  Result.Mode := Mode;
  Result.Stroke.Free;
  Result.Stroke := Stroke.Clone;
end;

(* a content effect of kind K that keeps the colour (and gradient, pattern) *)
function Rekind(E: TLayerEffect; K: TFxKind): TLayerEffect;
begin
  Result := TLayerEffect.Create(K);
  Result.Color := E.Color;
  if K = fxGradientOverlay then
  begin
    if E.Kind = fxGradientOverlay then Result.Gradient := E.Gradient
    else Result.Gradient := FxGradientDefault(E.Color, MakePixel(255, 255, 255));
    Result.Angle := 90;
    Result.FillType := 1;
  end
  else if K = fxPatternOverlay then
    Result.FillType := 2;
  Result.Mode := bmNormal;
  Result.Opacity := 100;
end;

procedure TShapeStyle.SetFillKind(K: TFxKind);
var
  E: TLayerEffect;
begin
  if Fill.Kind = K then Exit;
  E := Rekind(Fill, K);
  Fill.Free;
  Fill := E;
end;

procedure TShapeStyle.SetStrokeKind(K: TFxKind);
var
  E: TLayerEffect;
begin
  if Stroke.Kind = K then Exit;
  E := Rekind(Stroke, K);
  Stroke.Free;
  Stroke := E;
end;

function DefaultShapeStyle(const Color: TPixel): TShapeStyle;
begin
  Result := TShapeStyle.Create;
  Result.Fill.Color := Color;
  Result.Stroke.Color := Color;
end;

{ ---- reading ---- }

function IsFillLayer(O: TImgObject): Boolean;
begin
  Result := (O <> nil) and (O.PsdKind = PsdKindFill) and (ObjVecShapeRaw(O) = nil) and
    PsdKeepValid(O) and (PsdKeepHas(O.PsdKeep, 'SoCo') or PsdKeepHas(O.PsdKeep, 'GdFl') or
    PsdKeepHas(O.PsdKeep, 'PtFl'));
end;

function ShapeEditable(O: TImgObject): Boolean;
var
  V: TVecShape;
begin
  Result := False;
  if (O = nil) or O.IsGroup or O.IsAdjustment then Exit;
  V := ObjVecShape(O);
  if V <> nil then Result := not V.IsMask
  else Result := IsFillLayer(O);
end;

(* the colour a shape without kept fill was drawn with: its most opaque pixels *)
function GuessColor(O: TImgObject): TPixel;
var
  I, Best: Integer;
  P: TPixel;
begin
  Result := MakePixel(0, 0, 0);
  Best := -1;
  for I := 0 to O.Raster.Width * O.Raster.Height - 1 do
  begin
    P := O.Raster.Data[I];
    if P.A > Best then
    begin
      Best := P.A;
      Result := MakePixel(P.R, P.G, P.B);
      if Best = 255 then Exit;
    end;
  end;
end;

function ShapeStyleOf(Doc: TImgDocument; O: TImgObject): TShapeStyle;
var
  V: TVecShape;
  E: TLayerEffect;
begin
  Result := nil;
  if not ShapeEditable(O) then Exit;
  V := ObjVecShape(O);
  Result := TShapeStyle.Create;
  E := PsdFillContentEffect(Doc, O.PsdKeep, Doc.PsdGlobalKeep);
  if E <> nil then
  begin
    Result.Fill.Free;
    Result.Fill := E;
    case E.Kind of
      fxGradientOverlay: Result.FillType := sfGradient;
      fxPatternOverlay: Result.FillType := sfPattern;
    else
      Result.FillType := sfSolid;
    end;
  end
  else
  begin
    Result.FillType := sfSolid;
    Result.Fill.Color := GuessColor(O);
  end;
  Result.Stroke.Color := Result.Fill.Color;
  if V = nil then Exit;
  if V.Stroke.Present then
  begin
    if not V.Stroke.FillEnabled then Result.FillType := sfNone;
    Result.StrokeOn := V.Stroke.Enabled;
    Result.Width := V.Stroke.Width;
    Result.Align := EnsureRange(V.Stroke.Align, 0, 2);
    Result.Cap := EnsureRange(V.Stroke.Cap, 0, 2);
    Result.Join := EnsureRange(V.Stroke.Join, 0, 2);
    Result.MiterLimit := V.Stroke.MiterLimit;
    Result.Opacity := V.Stroke.Opacity;
    E := PsdStrokeContentEffect(Doc, O.PsdKeep, Doc.PsdGlobalKeep);
    if E <> nil then
    begin
      Result.Mode := E.Mode;
      E.Mode := bmNormal;
      E.Opacity := 100;
      Result.Stroke.Free;
      Result.Stroke := E;
    end;
    PsdStrokeDashes(O.PsdKeep, Result.Dashes, Result.DashOffset);
  end;
end;

{ ---- text ---- }

function ContentType(E: TLayerEffect): string;
begin
  case E.Kind of
    fxGradientOverlay: Result := 'gradient';
    fxPatternOverlay: Result := 'pattern';
  else
    Result := 'solid';
  end;
end;

function ContentNode(E: TLayerEffect; const AType: string): TJsonNode;
begin
  Result := JsonParse(FxEffectToJsonText(E));
  Result.Remove('enabled');
  Result.Remove('mode');
  Result.Remove('opacity');
  Result.Remove('type');
  Result.Remove('psd');
  Result.Add('type', TJsonNode.NewString(AType));
end;

function ShapeStyleToJson(St: TShapeStyle): string;
var
  J, F, S, A: TJsonNode;
  I: Integer;
  T: string;
begin
  J := TJsonNode.NewObject;
  try
    if St.FillType = sfNone then
    begin
      F := ContentNode(St.Fill, ContentType(St.Fill));
      F.Remove('type');
      F.Add('type', TJsonNode.NewString('none'));
      (* the content kept while the fill is off *)
      F.Add('content', TJsonNode.NewString(ContentType(St.Fill)));
    end
    else
    begin
      T := ContentType(St.Fill);
      F := ContentNode(St.Fill, T);
    end;
    J.Add('fill', F);
    S := J.AddObject('stroke');
    S.AddBool('enabled', St.StrokeOn);
    S.AddNum('width', St.Width);
    S.AddStr('align', AlignIds[EnsureRange(St.Align, 0, 2)]);
    S.AddStr('cap', CapIds[EnsureRange(St.Cap, 0, 2)]);
    S.AddStr('join', JoinIds[EnsureRange(St.Join, 0, 2)]);
    S.AddNum('miter-limit', St.MiterLimit);
    A := S.AddArray('dashes');
    for I := 0 to High(St.Dashes) do A.Add(TJsonNode.NewNumber(St.Dashes[I]));
    S.AddNum('dash-offset', St.DashOffset);
    S.AddNum('opacity', St.Opacity);
    S.AddStr('mode', FxBlendId(St.Mode));
    S.Add('content', ContentNode(St.Stroke, ContentType(St.Stroke)));
    Result := J.ToJson(False);
  finally
    J.Free;
  end;
end;

(* E with the keys of N laid over it (N's "type": the content's kind) *)
function MergeContent(E: TLayerEffect; N: TJsonNode; const AType: string): TLayerEffect;
var
  Base: TJsonNode;
  K: TFxKind;
  I: Integer;
  Src: TLayerEffect;
begin
  if AType = 'gradient' then K := fxGradientOverlay
  else if AType = 'pattern' then K := fxPatternOverlay
  else if (AType = 'solid') or (AType = 'color') then K := fxColorOverlay
  else raise EJsonError.Create('shape: unknown content type "' + AType + '"');
  if E.Kind = K then Src := E.Clone else Src := Rekind(E, K);
  try
    Base := JsonParse(FxEffectToJsonText(Src));
  finally
    Src.Free;
  end;
  try
    for I := 0 to N.Count - 1 do
    begin
      if (N.Keys[I] = 'type') or (N.Keys[I] = 'content') then Continue;
      Base.Remove(N.Keys[I]);
      Base.Add(N.Keys[I], N.Items[I].Clone);
    end;
    Base.Remove('type');
    Base.Add('type', TJsonNode.NewString(FxKindIds[K]));
    Result := FxEffectFromJsonText(Base.ToJson(False));
    Result.Enabled := True;
    Result.Mode := bmNormal;
    Result.Opacity := 100;
  finally
    Base.Free;
  end;
end;

procedure ShapeStyleMerge(St: TShapeStyle; const S: string);
var
  J, F, K, A: TJsonNode;
  T: string;
  E: TLayerEffect;
  I: Integer;
begin
  J := JsonParse(S);
  try
    if J.Kind <> jkObject then raise EJsonError.Create('shape: an object expected');
    F := J.Find('fill');
    if F <> nil then
    begin
      if F.Kind <> jkObject then raise EJsonError.Create('shape: "fill" must be an object');
      T := LowerCase(F.GetStr('type', ''));
      if T = '' then T := ContentType(St.Fill);
      if T = 'none' then
      begin
        St.FillType := sfNone;
        T := LowerCase(F.GetStr('content', ContentType(St.Fill)));
        E := MergeContent(St.Fill, F, T);
        St.Fill.Free;
        St.Fill := E;
      end
      else
      begin
        E := MergeContent(St.Fill, F, T);
        St.Fill.Free;
        St.Fill := E;
        case E.Kind of
          fxGradientOverlay: St.FillType := sfGradient;
          fxPatternOverlay: St.FillType := sfPattern;
        else
          St.FillType := sfSolid;
        end;
      end;
    end;
    K := J.Find('stroke');
    if K <> nil then
    begin
      if K.Kind <> jkObject then raise EJsonError.Create('shape: "stroke" must be an object');
      St.StrokeOn := K.GetBool('enabled', St.StrokeOn);
      St.Width := EnsureRange(K.GetNum('width', St.Width), 0, 1000);
      if K.Has('align') then St.Align := IdOf(AlignIds, K.GetStr('align'), St.Align);
      if LowerCase(K.GetStr('align', '')) = 'centre' then St.Align := 1;
      if K.Has('cap') then St.Cap := IdOf(CapIds, K.GetStr('cap'), St.Cap);
      if K.Has('join') then St.Join := IdOf(JoinIds, K.GetStr('join'), St.Join);
      St.MiterLimit := EnsureRange(K.GetNum('miter-limit', St.MiterLimit), 1, 100);
      A := K.Find('dashes');
      if A <> nil then
      begin
        if A.Kind <> jkArray then raise EJsonError.Create('shape: "dashes" must be a list');
        SetLength(St.Dashes, A.Count);
        for I := 0 to A.Count - 1 do St.Dashes[I] := EnsureRange(A.Items[I].AsNumber(0), 0, 1000);
      end;
      St.DashOffset := K.GetNum('dash-offset', St.DashOffset);
      St.Opacity := EnsureRange(K.GetNum('opacity', St.Opacity), 0, 100);
      if K.Has('mode') then St.Mode := FxBlendFromId(K.GetStr('mode'), St.Mode);
      F := K.Find('content');
      if F <> nil then
      begin
        if F.Kind <> jkObject then raise EJsonError.Create('shape: "content" must be an object');
        T := LowerCase(F.GetStr('type', ContentType(St.Stroke)));
        E := MergeContent(St.Stroke, F, T);
        St.Stroke.Free;
        St.Stroke := E;
      end;
    end;
  finally
    J.Free;
  end;
end;

{ ---- PSD blocks ---- }

function BlockDesc(const K: TBytes; Ofs, Len, Skip: Integer): TPsdDesc;
var
  P: Integer;
begin
  Result := nil;
  if Len <= Skip then Exit;
  P := Ofs + Skip;
  try
    Result := PsdReadDescriptor(K, P, Ofs + Len);
  except
    Result := nil;
  end;
end;

function Be32(V: Cardinal): TBytes;
begin
  SetLength(Result, 4);
  Result[0] := (V shr 24) and $FF;
  Result[1] := (V shr 16) and $FF;
  Result[2] := (V shr 8) and $FF;
  Result[3] := V and $FF;
end;

function Cat(const A, B: TBytes): TBytes;
begin
  SetLength(Result, Length(A) + Length(B));
  if Length(A) > 0 then Move(A[0], Result[0], Length(A));
  if Length(B) > 0 then Move(B[0], Result[Length(A)], Length(B));
end;

function KeyBytes(const K: string): TBytes;
var
  I: Integer;
begin
  SetLength(Result, 4);
  for I := 0 to 3 do Result[I] := Ord(K[I + 1]);
end;

function PadTo4(const B: TBytes): TBytes;
var
  N: Integer;
begin
  Result := Copy(B, 0, Length(B));
  N := Length(Result);
  while N mod 4 <> 0 do
  begin
    SetLength(Result, N + 1);
    Result[N] := 0;
    Inc(N);
  end;
end;

(* a pattern of E gets an id; the document's 'Patt' block gets the pattern
   when it does not hold it yet *)
procedure EnsurePattern(Doc: TImgDocument; var Id: string; const Name: string; R: TRaster);
var
  K, NewK, Rec, Data: TBytes;
  I, Ofs, Len, PIdx: Integer;
  Sig, Key: string;
  Found: Boolean;
  Ids, Names: TStringList;
  L: TList;
begin
  if R = nil then Exit;
  if Id = '' then Id := NewPatternId;
  K := Doc.PsdGlobalKeep;
  PIdx := -1;
  Ids := TStringList.Create;
  Names := TStringList.Create;
  try
    I := 0;
    while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
    begin
      if (Key = 'Patt') or (Key = 'Pat2') or (Key = 'Pat3') then
      begin
        if (Key = 'Patt') and (PIdx < 0) then PIdx := I;
        L := PsdReadPatterns(K, Ofs, Len, Ids, Names);
        for Ofs := 0 to L.Count - 1 do TObject(L[Ofs]).Free;
        L.Free;
      end;
      Inc(I);
    end;
    Found := Ids.IndexOf(Id) >= 0;
  finally
    Ids.Free;
    Names.Free;
  end;
  if Found then Exit;
  Rec := PsdWritePattern(R, Id, Name);
  Rec := PadTo4(Cat(Be32(Length(Rec)), Rec));
  NewK := nil;
  I := 0;
  while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
  begin
    if I = PIdx then
    begin
      Data := Cat(Copy(K, Ofs, Len), Rec);
      PsdKeepAdd(NewK, Sig, Key, Data, 0, Length(Data));
    end
    else
      PsdKeepAdd(NewK, Sig, Key, K, Ofs, Len);
    Inc(I);
  end;
  if PIdx < 0 then PsdKeepAdd(NewK, '8BIM', 'Patt', Rec, 0, Length(Rec));
  Doc.PsdGlobalKeep := NewK;
end;

function FillKey(E: TLayerEffect): string;
begin
  case E.Kind of
    fxGradientOverlay: Result := 'GdFl';
    fxPatternOverlay: Result := 'PtFl';
  else
    Result := 'SoCo';
  end;
end;

function StrokeContentClass(E: TLayerEffect): string;
begin
  case E.Kind of
    fxGradientOverlay: Result := 'gradientLayer';
    fxPatternOverlay: Result := 'patternLayer';
  else
    Result := 'solidColorLayer';
  end;
end;

(* the new kept blocks of O: the old ones but the fill, path and stroke *)
function BuildKeep(Doc: TImgDocument; O: TImgObject; V: TVecShape; St: TShapeStyle): TBytes;
var
  K, B, DB: TBytes;
  I, Ofs, Len: Integer;
  Sig, Key: string;
  OldFill, OldStroke: TPsdDesc;
  OldFillKey: string;
  D, C, L: TPsdDesc;
begin
  K := O.PsdKeep;
  Result := nil;
  OldFill := nil;
  OldStroke := nil;
  OldFillKey := '';
  try
    (* the descriptors to edit in place *)
    I := 0;
    while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
    begin
      Inc(I);
      if (OldFill = nil) and ((Key = 'SoCo') or (Key = 'GdFl') or (Key = 'PtFl')) then
      begin
        OldFillKey := Key;
        OldFill := BlockDesc(K, Ofs, Len, 4);
      end
      else if (OldStroke = nil) and (Key = 'vstk') then
        OldStroke := BlockDesc(K, Ofs, Len, 4);
    end;
    (* the other blocks stay *)
    I := 0;
    while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
    begin
      Inc(I);
      if (Key = 'SoCo') or (Key = 'GdFl') or (Key = 'PtFl') or (Key = 'vscg') or (Key = 'vstk') or
        (Key = 'vmsk') or (Key = 'vsms') or (Key = 'vogk') then Continue;
      PsdKeepAdd(Result, Sig, Key, K, Ofs, Len);
    end;
    (* the fill *)
    if St.Fill.Kind = fxPatternOverlay then
      EnsurePattern(Doc, St.Fill.PatternId, St.Fill.PatternName, St.Fill.Pattern);
    if (OldFill <> nil) and (OldFillKey = FillKey(St.Fill)) then D := OldFill
    else
    begin
      D := NewPsdObject('null');
      FreeAndNil(OldFill);
      OldFill := D;
    end;
    PsdContentToDesc(Doc, St.Fill, D);
    DB := PsdWriteDescriptor(D);
    B := PadTo4(Cat(Be32(16), DB));
    PsdKeepAdd(Result, '8BIM', FillKey(St.Fill), B, 0, Length(B));
    if V <> nil then
    begin
      (* the same content as Photoshop CS6 and later store it *)
      B := PadTo4(Cat(Cat(KeyBytes(FillKey(St.Fill)), Be32(16)), DB));
      PsdKeepAdd(Result, '8BIM', 'vscg', B, 0, Length(B));
      (* the path *)
      if V.Key = '' then V.Key := 'vmsk';
      B := PsdVecBlock(V, Doc.Width, Doc.Height, O.Left, O.Top);
      PsdKeepAdd(Result, '8BIM', V.Key, B, 0, Length(B));
      (* the stroke *)
      if OldStroke <> nil then D := OldStroke
      else
      begin
        D := NewPsdObject('strokeStyle');
        OldStroke := D;
        D.SetLong('strokeStyleVersion', 2);
      end;
      D.SetBool('strokeEnabled', St.StrokeOn);
      D.SetBool('fillEnabled', St.FillType <> sfNone);
      D.SetUnit('strokeStyleLineWidth', '#Pxl', St.Width);
      D.SetUnit('strokeStyleLineDashOffset', '#Pnt', St.DashOffset);
      D.SetDouble('strokeStyleMiterLimit', St.MiterLimit);
      D.SetEnum('strokeStyleLineCapType', 'strokeStyleLineCapType', CapPs[EnsureRange(St.Cap, 0, 2)]);
      D.SetEnum('strokeStyleLineJoinType', 'strokeStyleLineJoinType', JoinPs[EnsureRange(St.Join, 0, 2)]);
      D.SetEnum('strokeStyleLineAlignment', 'strokeStyleLineAlignment', AlignPs[EnsureRange(St.Align, 0, 2)]);
      if D.Find('strokeStyleScaleLock') = nil then D.SetBool('strokeStyleScaleLock', False);
      if D.Find('strokeStyleStrokeAdjust') = nil then D.SetBool('strokeStyleStrokeAdjust', False);
      L := D.SetList('strokeStyleLineDashSet');
      for I := 0 to High(St.Dashes) do
      begin
        C := TPsdDesc.Create(dkUnitFloat, 'UntF');
        C.ClassId := '#Nne';
        C.Num := St.Dashes[I];
        L.Add(C);
      end;
      D.SetEnum('strokeStyleBlendMode', 'BlnM', BlendPs[St.Mode]);
      D.SetUnit('strokeStyleOpacity', '#Prc', St.Opacity);
      if St.Stroke.Kind = fxPatternOverlay then
        EnsurePattern(Doc, St.Stroke.PatternId, St.Stroke.PatternName, St.Stroke.Pattern);
      C := D.GetObj('strokeStyleContent');
      if (C = nil) or (C.ClassId <> StrokeContentClass(St.Stroke)) then
        C := D.SetObj('strokeStyleContent', StrokeContentClass(St.Stroke));
      PsdContentToDesc(Doc, St.Stroke, C);
      if D.Find('strokeStyleResolution') = nil then D.SetDouble('strokeStyleResolution', Max(Doc.DPI, 1));
      if D.Find('strokeStyleVisible') = nil then D.SetBool('strokeStyleVisible', True);
      B := PadTo4(Cat(Be32(16), PsdWriteDescriptor(D)));
      PsdKeepAdd(Result, '8BIM', 'vstk', B, 0, Length(B));
    end;
  finally
    OldFill.Free;
    OldStroke.Free;
  end;
end;

{ ---- drawing ---- }

(* draws O (in place) from V (path origin OX, OY) with St; the pattern's
   anchor as PsdVecFillDraw lays it out *)
procedure DrawStyled(Doc: TImgDocument; O: TImgObject; V: TVecShape; OX, OY: Integer; St: TShapeStyle);
var
  Fill, Stroke: TLayerEffect;
  AX, AY: Double;
  GB, LB: TIntRect;
  Fx: TLayerFx;
begin
  Fill := nil;
  Stroke := nil;
  try
    if St.FillType <> sfNone then Fill := St.Fill.Clone;
    if (V <> nil) and St.StrokeOn and (St.Width > 0) then
    begin
      Stroke := St.Stroke.Clone;
      Stroke.Opacity := St.Opacity;
      Stroke.Mode := St.Mode;
    end;
    if V <> nil then
    begin
      V.Stroke.Present := True;
      V.Stroke.Enabled := St.StrokeOn;
      V.Stroke.FillEnabled := St.FillType <> sfNone;
      V.Stroke.Width := St.Width;
      V.Stroke.Align := St.Align;
      V.Stroke.Cap := St.Cap;
      V.Stroke.Join := St.Join;
      V.Stroke.MiterLimit := St.MiterLimit;
      V.Stroke.Opacity := St.Opacity;
      V.Changed;
    end;
    LB := O.DocRect;
    AX := 0;
    AY := 0;
    if (Fill <> nil) and (Fill.Kind = fxPatternOverlay) then
    begin
      Fx := ObjFx(O);
      if Fill.Link then
      begin
        if (Fx <> nil) and Fx.HasRef then
        begin
          AX := Fx.RefX + O.Left;
          AY := Fx.RefY + O.Top;
        end
        else
        begin
          AX := LB.Left;
          AY := LB.Top;
        end;
      end;
      AX := AX + Fill.PhaseX;
      AY := AY + Fill.PhaseY;
      if Abs(Fill.Scale - 100) < 1e-9 then
      begin
        AX := Floor(AX + 0.5);
        AY := Floor(AY + 0.5);
      end;
    end;
    if V <> nil then GB := IntRect(0, 0, 0, 0)
    else if (O.LayerMask <> nil) and O.LayerMask.Enabled and (O.LayerMask.DefaultColor = 0) and
      not RectIsEmpty(O.LayerMask.DocRect) then
      GB := O.LayerMask.DocRect
    else
      GB := IntRect(0, 0, Doc.Width, Doc.Height);
    RenderVecFill(O, V, OX, OY, Fill, Stroke, St.Dashes, St.DashOffset, IntRect(0, 0, Doc.Width, Doc.Height),
      GB, AX, AY, HiDocIs16(Doc), False);
  finally
    Fill.Free;
    Stroke.Free;
  end;
end;

procedure ShiftPath(V: TVecShape; DX, DY: Double);
var
  I, K: Integer;
begin
  for I := 0 to High(V.Subpaths) do
    for K := 0 to High(V.Subpaths[I].Knots) do
      with V.Subpaths[I].Knots[K] do
      begin
        X := X + DX;
        Y := Y + DY;
        InX := InX + DX;
        InY := InY + DY;
        OutX := OutX + DX;
        OutY := OutY + DY;
      end;
  V.Changed;
end;

(* ---- shapemask ---- a fill layer without a path that gets a stroke:
   the path of the canvas (as Photoshop gives a full fill one), relative to
   the object's place; nil without a stroke *)
function FillStrokePath(Doc: TImgDocument; O: TImgObject; St: TShapeStyle): TVecShape;
begin
  Result := nil;
  if St.StrokeOn and (St.Width > 0) then
    Result := VecRectPath(-O.Left, -O.Top, Doc.Width - O.Left, Doc.Height - O.Top);
end;
(* ---- end shapemask ---- *)

function RenderShapeStyle(Doc: TImgDocument; O: TImgObject; St: TShapeStyle): TImgObject;
var
  V: TVecShape;
begin
  Result := nil;
  if not ShapeEditable(O) then Exit;
  V := ObjVecShape(O);
  if V <> nil then V := V.Clone;
  if V = nil then V := FillStrokePath(Doc, O, St); (* shapemask *)
  Result := TImgObject.Create(O.Name, 1, 1);
  try
    Result.Left := O.Left;
    Result.Top := O.Top;
    if O.LayerMask <> nil then Result.LayerMask := TLayerMask(O.LayerMask.Clone);
    DrawStyled(Doc, Result, V, O.Left, O.Top, St);
  finally
    V.Free;
  end;
end;

procedure ApplyShapeStyle(Doc: TImgDocument; O: TImgObject; St: TShapeStyle);
var
  V: TVecShape;
  OL, OT: Integer;
  Fx: TLayerFx;
begin
  if not ShapeEditable(O) then
    raise Exception.Create('The object is not a shape or fill layer (or it was painted on)');
  V := ObjVecShape(O);
  if V <> nil then V := V.Clone;
  if V = nil then V := FillStrokePath(Doc, O, St); (* shapemask *)
  try
    OL := O.Left;
    OT := O.Top;
    DrawStyled(Doc, O, V, OL, OT, St);
    (* the effects' reference point stays where it was in the document *)
    Fx := ObjFx(O);
    if (Fx <> nil) and Fx.HasRef then
    begin
      Fx.RefX := Fx.RefX + OL - O.Left;
      Fx.RefY := Fx.RefY + OT - O.Top;
    end;
    if Fx <> nil then Fx.DropCache;
    if V <> nil then
    begin
      (* the path, relative to the object's new place *)
      ShiftPath(V, OL - O.Left, OT - O.Top);
      SetObjVecShape(O, V);
    end;
    O.PsdKeep := BuildKeep(Doc, O, V, St);
    V := nil;
  finally
    V.Free;
  end;
  O.PsdKind := PsdKindFill;
  PsdKeepSeal(O);
end;

{ ---- new shapes ---- }

function OneSubpath(const K: TVecKnotArray): TVecShape;
begin
  Result := TVecShape.Create;
  Result.Key := 'vmsk';
  Result.Version := 3;
  SetLength(Result.Subpaths, 1);
  Result.Subpaths[0].Closed := True;
  Result.Subpaths[0].Op := 1;
  Result.Subpaths[0].Rest := nil;
  Result.Subpaths[0].Knots := K;
  Result.Changed;
end;

function Knot(X, Y, IX, IY, OX, OY: Double): TVecKnot;
begin
  Result.X := X;
  Result.Y := Y;
  Result.InX := IX;
  Result.InY := IY;
  Result.OutX := OX;
  Result.OutY := OY;
  Result.Linked := False;
end;

function VecRectPath(X0, Y0, X1, Y1: Double): TVecShape;
var
  K: TVecKnotArray;
begin
  SetLength(K, 4);
  K[0] := Knot(X0, Y0, X0, Y0, X0, Y0);
  K[1] := Knot(X1, Y0, X1, Y0, X1, Y0);
  K[2] := Knot(X1, Y1, X1, Y1, X1, Y1);
  K[3] := Knot(X0, Y1, X0, Y1, X0, Y1);
  Result := OneSubpath(K);
end;

function VecEllipsePath(X0, Y0, X1, Y1: Double): TVecShape;
const
  Kappa = 0.5522847498307936;
var
  K: TVecKnotArray;
  CX, CY, RX, RY: Double;
  I: Integer;
begin
  CX := (X0 + X1) / 2;
  CY := (Y0 + Y1) / 2;
  RX := Abs(X1 - X0) / 2;
  RY := Abs(Y1 - Y0) / 2;
  SetLength(K, 4);
  K[0] := Knot(CX, CY - RY, CX - Kappa * RX, CY - RY, CX + Kappa * RX, CY - RY);
  K[1] := Knot(CX + RX, CY, CX + RX, CY - Kappa * RY, CX + RX, CY + Kappa * RY);
  K[2] := Knot(CX, CY + RY, CX + Kappa * RX, CY + RY, CX - Kappa * RX, CY + RY);
  K[3] := Knot(CX - RX, CY, CX - RX, CY + Kappa * RY, CX - RX, CY - Kappa * RY);
  for I := 0 to 3 do K[I].Linked := True;
  Result := OneSubpath(K);
end;

function VecPolygonPath(const Xs, Ys: array of Double): TVecShape;
var
  K: TVecKnotArray;
  I, N: Integer;
begin
  N := Min(Length(Xs), Length(Ys));
  SetLength(K, N);
  for I := 0 to N - 1 do K[I] := Knot(Xs[I], Ys[I], Xs[I], Ys[I], Xs[I], Ys[I]);
  Result := OneSubpath(K);
end;

function NewShapeLayer(Doc: TImgDocument; V: TVecShape; St: TShapeStyle; const AName: string): TImgObject;
var
  O: TImgObject;
  Nm: string;
begin
  Nm := AName;
  if Nm = '' then Nm := 'Shape ' + IntToStr(Doc.Count);
  O := TImgObject.Create(Nm, 1, 1);
  try
    O.Left := 0;
    O.Top := 0;
    (* path coordinates relative to (0, 0): the document's *)
    DrawStyled(Doc, O, V, 0, 0, St);
    ShiftPath(V, -O.Left, -O.Top);
    SetObjVecShape(O, V);
    V := nil;
    O.PsdKeep := BuildKeep(Doc, O, ObjVecShapeRaw(O), St);
    O.PsdKind := PsdKindFill;
    PsdKeepSeal(O);
  except
    V.Free;
    O.Free;
    raise;
  end;
  Doc.AddObject(O);
  Result := O;
end;

{ ---- PSD writing: moved shapes ---- }

procedure RefreshMovedShapes(Doc: TImgDocument);
var
  I, Ofs, Len, J: Integer;
  O: TImgObject;
  V: TVecShape;
  K, B: TBytes;
  Sig, Key: string;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    if (O.PsdKind <> PsdKindFill) or (Length(O.PsdKeep) < 8) or PsdKeepValid(O) then Continue;
    if O.IsGroup or O.IsAdjustment then Continue;
    V := ObjVecShape(O);
    if (V = nil) or V.IsMask then Continue;
    if not (PsdKeepHas(O.PsdKeep, 'vmsk') or PsdKeepHas(O.PsdKeep, 'vsms')) then Continue;
    (* the pixels are the ones the blocks were sealed with, at a new place *)
    K := nil;
    J := 0;
    while PsdKeepBlock(O.PsdKeep, J, Sig, Key, Ofs, Len) do
    begin
      Inc(J);
      if Key = 'vogk' then Continue;
      if (Key = 'vmsk') or (Key = 'vsms') then
      begin
        B := PsdVecBlock(V, Doc.Width, Doc.Height, O.Left, O.Top);
        PsdKeepAdd(K, Sig, Key, B, 0, Length(B));
      end
      else
        PsdKeepAdd(K, Sig, Key, O.PsdKeep, Ofs, Len);
    end;
    O.PsdKeep := K;
    PsdKeepSeal(O);
  end;
end;

{ ---- macro commands ---- }

function ActiveShape(Doc: TImgDocument): TImgObject;
begin
  if (Doc = nil) or (Doc.Count = 0) then raise EMacroError.Create('There is no object');
  if (Doc.ActiveIndex < 0) or (Doc.ActiveIndex >= Doc.Count) then raise EMacroError.Create('There is no active object');
  Result := Doc[Doc.ActiveIndex];
  if not ShapeEditable(Result) then
    raise EMacroError.Create('The active object is not a shape or fill layer (or it was painted on)');
end;

procedure ExecShapeSet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  O: TImgObject;
  St: TShapeStyle;
begin
  O := ActiveShape(Doc);
  if O.Locked then raise EMacroError.Create('The active object is locked');
  St := ShapeStyleOf(Doc, O);
  try
    try
      ShapeStyleMerge(St, P.Str('style'));
    except
      on E: Exception do raise EMacroError.Create('Shape style: ' + E.Message);
    end;
    ApplyShapeStyle(Doc, O, St);
  finally
    St.Free;
  end;
end;

function QueryShapeGet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  O: TImgObject;
  St: TShapeStyle;
  J, S: TJsonNode;
  I: Integer;
begin
  if (Doc = nil) or (Doc.Count = 0) or (Doc.ActiveIndex < 0) or (Doc.ActiveIndex >= Doc.Count) then
    raise EMacroError.Create('There is no active object');
  O := Doc[Doc.ActiveIndex];
  St := ShapeStyleOf(Doc, O);
  if St = nil then
  begin
    J := TJsonNode.NewObject;
    try
      J.AddBool('shape', False);
      J.AddBool('path-valid', False);
      J.AddBool('has-path', ObjVecShapeRaw(O) <> nil);
      Result := J.ToJson(False);
    finally
      J.Free;
    end;
    Exit;
  end;
  try
    S := JsonParse(ShapeStyleToJson(St));
  finally
    St.Free;
  end;
  J := TJsonNode.NewObject;
  try
    J.AddBool('shape', True);
    if ObjVecShape(O) <> nil then J.AddStr('kind', 'shape') else J.AddStr('kind', 'fill');
    J.AddBool('path-valid', ObjVecShape(O) <> nil);
    J.AddBool('psd-blocks-valid', PsdKeepValid(O));
    for I := 0 to S.Count - 1 do J.Add(S.Keys[I], S.Items[I].Clone);
    Result := J.ToJson(False);
  finally
    J.Free;
    S.Free;
  end;
end;

procedure ParsePoints(const S: string; out Xs, Ys: TFxSingleArray);
var
  L: TStringList;
  I, P, N: Integer;
  T: string;
  X, Y: Double;
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Xs := nil;
  Ys := nil;
  L := TStringList.Create;
  try
    L.Delimiter := ' ';
    L.StrictDelimiter := True;
    L.DelimitedText := Trim(S);
    N := 0;
    for I := 0 to L.Count - 1 do
    begin
      T := Trim(L[I]);
      P := Pos(',', T);
      if P = 0 then Continue;
      if not TryStrToFloat(Copy(T, 1, P - 1), X, FS) or not TryStrToFloat(Copy(T, P + 1, MaxInt), Y, FS) then
        raise EMacroError.CreateFmt('Shape: bad point "%s"', [T]);
      SetLength(Xs, N + 1);
      SetLength(Ys, N + 1);
      Xs[N] := X;
      Ys[N] := Y;
      Inc(N);
    end;
  finally
    L.Free;
  end;
end;

procedure ExecShapeNew(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Kind: string;
  R: TIntRect;
  V: TVecShape;
  St: TShapeStyle;
  Xs, Ys: TFxSingleArray;
  DX, DY: TShapeDblArray;
  I: Integer;
  O: TImgObject;
begin
  if Doc = nil then raise EMacroError.Create('There is no document');
  Kind := LowerCase(P.Str('kind', 'rect'));
  if Kind = 'polygon' then
  begin
    ParsePoints(P.Str('points', ''), Xs, Ys);
    if Length(Xs) < 3 then raise EMacroError.Create('Shape: a polygon needs three points or more');
    SetLength(DX, Length(Xs));
    SetLength(DY, Length(Ys));
    for I := 0 to High(Xs) do
    begin
      DX[I] := Xs[I];
      DY[I] := Ys[I];
    end;
    V := VecPolygonPath(DX, DY);
  end
  else
  begin
    R := P.Rect('rect', IntRect(0, 0, 0, 0));
    if (RectWidth(R) < 1) or (RectHeight(R) < 1) then raise EMacroError.Create('Shape: the rectangle is empty');
    if Kind = 'ellipse' then V := VecEllipsePath(R.Left, R.Top, R.Right, R.Bottom)
    else if Kind = 'rect' then V := VecRectPath(R.Left, R.Top, R.Right, R.Bottom)
    else raise EMacroError.CreateFmt('Shape: unknown kind "%s"', [Kind]);
  end;
  St := DefaultShapeStyle(MakePixel(0, 0, 0));
  try
    try
      if P.Str('style', '') <> '' then ShapeStyleMerge(St, P.Str('style'));
    except
      on E: Exception do
      begin
        V.Free;
        raise EMacroError.Create('Shape style: ' + E.Message);
      end;
    end;
    O := NewShapeLayer(Doc, V, St, P.Str('name', ''));
    if P.Has('opacity') then O.Opacity := EnsureRange(Round(P.Float('opacity', 100) * 2.55), 0, 255);
  finally
    St.Free;
  end;
end;

initialization
  PsdShapeBeforeWriteHook := RefreshMovedShapes;
  RegisterMacroCommand('object.shape-set', 'Shape Properties', 'Object',
    [MPStr('style', 'Fill and stroke (JSON)', '{}')], ExecShapeSet);
  RegisterMacroCommand('object.shape-new', 'New Shape Layer', 'Object',
    [MPStr('kind', 'Kind', 'rect', 'rect|ellipse|polygon'),
     MPOptional(MPRect('rect', 'Rectangle')),
     MPOptional(MPStr('points', 'Polygon points', '')),
     MPOptional(MPStr('style', 'Fill and stroke (JSON)', '')),
     MPOptional(MPStr('name', 'Name', '')),
     MPOptional(MPFloat('opacity', 'Opacity (%)', 100, 0, 100))],
    ExecShapeNew);
  RegisterMacroQuery('object.shape-get', 'Shape Properties', 'Object', [], QueryShapeGet);
end.
