unit ImgFrameCmd;

(*
  FMXPaint - the macro commands for Photoshop frames (frame12; ImgFrame).
  No engine unit uses this one (so ImgMacro is set up before they
  register); undo through the host, like every macro command.

    object.frame-new [kind=rect|ellipse] [rect=x,y,w,h] [stroke=0]
                     [align=inside|center|outside] [color=#rrggbb] [name=]
        a new empty frame above the active object (rect: default the
        selection's bounds, else the canvas); stroke: its width in pixels
        (0 = no stroke). The frame becomes active.
    object.frame-convert [index=] [kind=rect|ellipse]
        the layer becomes the content of a new frame around its bounds.
    object.frame-place [index=] (file=<path> | layer=<index>) [fit=fill|fit|none]
        the frame index's content is replaced by the image (a file's merged
        picture, or the layer moved into the frame), scaled to fill the
        frame (fit: to fit inside it; none: as it is) and centred on it.
    object.frame-set [index=] [kind=] [rect=] [stroke=] [align=] [color=]
                     [opacity=] [name=] [off=true]
        changes a frame; off=true makes it a plain group (its vector mask
        stays).
  Query:
    object.frame-get [index=]
        {"ok":true,"index":..,"frame":true|false,"kind":"rect|ellipse",
         "rect":{x,y,width,height},"stroke":{"enabled":..,"width":..,
         "align":"inside|center|outside","color":"#rrggbb","opacity":..},
         "content":[indices]} and, without an index, "frames":[indices].

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgMacro, ImgJson, ImgFrame, ImgPsdVector;

const
  FrameNewId = 'object.frame-new';
  FrameConvertId = 'object.frame-convert';
  FramePlaceId = 'object.frame-place';
  FrameSetId = 'object.frame-set';
  FrameGetId = 'object.frame-get';

(* the frame of object I (I itself, or the group holding it); -1 when none *)
function FrameIndexFor(Doc: TImgDocument; I: Integer): Integer;
function FrameAlignName(A: Integer): string;
function FrameAlignFromName(const S: string): Integer;

implementation

uses
  ImgFile, ImgHiBit, ImgVecMask,
  ImgSmartObj, ImgFrameSmart; (* smart13 *)

const
  AlignIds: array[0..2] of string = ('inside', 'center', 'outside');

function FrameAlignName(A: Integer): string;
begin
  Result := AlignIds[EnsureRange(A, 0, 2)];
end;

function FrameAlignFromName(const S: string): Integer;
var
  L: string;
begin
  L := LowerCase(Trim(S));
  if L = 'inside' then Result := 0
  else if (L = 'center') or (L = 'centre') then Result := 1
  else if L = 'outside' then Result := 2
  else Result := -1;
end;

function FrameIndexFor(Doc: TImgDocument; I: Integer): Integer;
var
  D: Integer;
begin
  Result := -1;
  if (Doc = nil) or (I < 0) or (I >= Doc.Count) then Exit;
  if ObjFrame(Doc[I]) <> nil then Exit(I);
  D := Doc[I].Depth;
  Inc(I);
  while I < Doc.Count do
  begin
    if Doc[I].Depth < D then
    begin
      (* the group holding the object *)
      if ObjFrame(Doc[I]) <> nil then Exit(I);
      Exit;
    end;
    Inc(I);
  end;
end;

function ObjIndex(Doc: TImgDocument; O: TImgObject): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to Doc.Count - 1 do
    if Doc[I] = O then
    begin
      Result := I;
      Exit;
    end;
end;

function TargetIndex(Doc: TImgDocument; P: TMacroParams): Integer;
begin
  if Doc.Count = 0 then raise EMacroError.Create('There is no object');
  Result := P.Int('index', Doc.ActiveIndex);
  if (Result < 0) or (Result >= Doc.Count) then raise EMacroError.Create('No object ' + IntToStr(Result));
end;

function FrameTarget(Doc: TImgDocument; P: TMacroParams): Integer;
begin
  Result := FrameIndexFor(Doc, TargetIndex(Doc, P));
  if Result < 0 then raise EMacroError.Create('The object is not a frame (Object > Frame > New Frame)');
end;

function KindOf(P: TMacroParams; Def: Integer): Integer;
var
  K: string;
begin
  Result := Def;
  if not P.Has('kind') then Exit;
  K := LowerCase(Trim(P.Str('kind')));
  if (K = 'ellipse') or (K = 'circle') then Result := FrameEllipse
  else if (K = 'rect') or (K = 'rectangle') then Result := FrameRect_
  else raise EMacroError.Create('kind: rect or ellipse');
end;

(* the first object below the group (its last child + 1 counts down) *)
function UnitStart(Doc: TImgDocument; G: Integer): Integer;
begin
  Result := G;
  while (Result > 0) and (Doc[Result - 1].Depth > Doc[G].Depth) do Dec(Result);
end;

procedure ApplyStroke(Doc: TImgDocument; G: TImgObject; P: TMacroParams);
var
  V: TVecShape;
  F: TFrame;
  A: Integer;
begin
  F := ObjFrame(G);
  V := FramePath(G);
  if (F = nil) or (V = nil) then Exit;
  if P.Has('stroke') then
  begin
    V.Stroke.Present := True;
    V.Stroke.Enabled := P.Float('stroke', 0) > 0;
    if V.Stroke.Enabled then V.Stroke.Width := Min(1000, P.Float('stroke', 1));
  end;
  if P.Has('align') then
  begin
    A := FrameAlignFromName(P.Str('align'));
    if A < 0 then raise EMacroError.Create('align: inside, center or outside');
    V.Stroke.Align := A;
  end;
  if P.Has('color') then
  begin
    F.Color := P.Color('color');
    F.Color.A := 255;
    FreeAndNil(F.Content);
  end;
  if P.Has('opacity') then V.Stroke.Opacity := EnsureRange(P.Float('opacity', 100), 0, 100);
end;

procedure ExecFrameNew(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  R: TIntRect;
  G: TImgGroup;
  I, D, N: Integer;
  S, A: Integer;
  C: TPixel;
begin
  S := KindOf(P, FrameRect_);
  if P.Has('rect') then R := P.Rect('rect')
  else if Doc.HasSelection then R := IntersectIntRect(Doc.Mask.Bounds, IntRect(0, 0, Doc.Width, Doc.Height))
  else R := IntRect(0, 0, Doc.Width, Doc.Height);
  if RectIsEmpty(R) then raise EMacroError.Create('rect: a rectangle with a width and a height');
  A := 1;
  if P.Has('align') then
  begin
    A := FrameAlignFromName(P.Str('align'));
    if A < 0 then raise EMacroError.Create('align: inside, center or outside');
  end;
  C := P.Color('color', MakePixel(0, 0, 0, 255));
  N := 1;
  for I := 0 to Doc.Count - 1 do
    if ObjFrame(Doc[I]) <> nil then Inc(N);
  G := TImgGroup.CreateGroup(Trim(P.Str('name', '')));
  if G.Name = '' then G.Name := 'Frame ' + IntToStr(N);
  MakeFrame(G, S, R, Max(0, P.Float('stroke', 0)), A, C);
  if Doc.Count = 0 then
  begin
    I := 0;
    D := 0;
  end
  else
  begin
    I := EnsureRange(Doc.ActiveIndex, 0, Doc.Count - 1);
    (* frames do not nest: above the frame holding the active object *)
    if FrameIndexFor(Doc, I) >= 0 then I := FrameIndexFor(Doc, I);
    D := Doc[I].Depth;
    Inc(I);
  end;
  G.Depth := D;
  Doc.InsertObjectAt(I, G);
  Doc.NormalizeDepths;
  Doc.ActiveIndex := ObjIndex(Doc, G);
  Doc.Changed;
end;

(* ---- smart13: the smart object drawn onto the fitted rectangle ---- *)
procedure FitSmartInto(Doc: TImgDocument; S: TSmartObject; const R: TIntRect; const Fit: string);
var
  X0, Y0, X1, Y1, W, H: Integer;
  H16: TRaster16;
begin
  if (S.Source <> nil) and (S.Source.Picture <> nil) and (Fit = 'none') then
  begin
    W := S.Source.Picture.Width;
    H := S.Source.Picture.Height;
  end
  else
  begin
    W := S.Raster.Width;
    H := S.Raster.Height;
    if (W = 0) and (S.Source <> nil) and (S.Source.Picture <> nil) then
    begin
      W := S.Source.Picture.Width;
      H := S.Source.Picture.Height;
    end;
  end;
  FrameSmartFitRect(W, H, R, Fit, X0, Y0, X1, Y1);
  if not FrameSmartPlace(S, X0, Y0, X1, Y1) then
  begin
    (* a smart object this program cannot draw: its pixels, moved *)
    S.Left := (R.Left + R.Right - S.Raster.Width) div 2;
    S.Top := (R.Top + R.Bottom - S.Raster.Height) div 2;
  end;
  if HiDocIs16(Doc) and (S.Hi = nil) then
  begin
    H16 := TRaster16.Create(S.Raster.Width, S.Raster.Height);
    H16.FromRaster(S.Raster);
    S.Hi := H16;
  end;
end;
(* ---- end smart13 ---- *)

(* removes the frame's present content (its children) *)
procedure ClearContent(Doc: TImgDocument; var G: Integer);
var
  S, I: Integer;
begin
  S := UnitStart(Doc, G);
  for I := G - 1 downto S do Doc.ExtractObjectAt(I).Free;
  G := S;
end;

procedure ExecFramePlace(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  G, L: Integer;
  GO, O: TImgObject;
  Fit: string;
begin
  G := FrameTarget(Doc, P);
  GO := Doc[G];
  if GO.Locked then raise EMacroError.Create('"' + GO.Name + '" is locked');
  Fit := LowerCase(Trim(P.Str('fit', 'fill')));
  if (Fit <> 'fill') and (Fit <> 'fit') and (Fit <> 'none') then raise EMacroError.Create('fit: fill, fit or none');
  if P.Has('file') then
  begin
    if not FileExists(P.Str('file')) then raise EMacroError.Create('No file ' + P.Str('file'));
    (* ---- smart13: the picture is placed as a smart object ---- *)
    O := FrameSmartFromFile(P.Str('file'), ChangeFileExt(ExtractFileName(P.Str('file')), ''));
    if O = nil then raise EMacroError.Create('Cannot read ' + P.Str('file'));
    (* ---- end smart13 ---- *)
  end
  else if P.Has('layer') then
  begin
    L := P.Int('layer', -1);
    if (L < 0) or (L >= Doc.Count) then raise EMacroError.Create('No layer ' + IntToStr(L));
    if Doc[L].IsGroup or Doc[L].IsAdjustment then raise EMacroError.Create('layer: a pixel layer');
    if (L < G) and (L >= UnitStart(Doc, G)) then raise EMacroError.Create('The layer is in the frame already');
    O := Doc.ExtractObjectAt(L);
    if L < G then Dec(G);
    O.Clipped := False;
    O := FrameSmartFromLayer(O); (* smart13: a smart object, as in Photoshop *)
    if O = nil then raise EMacroError.Create('The layer is empty');
  end
  else
    raise EMacroError.Create('file= or layer=');
  try
    FitSmartInto(Doc, TSmartObject(O), FrameRectOf(GO), Fit); (* smart13 *)
    ClearContent(Doc, G);
    O.Depth := GO.Depth + 1;
    Doc.InsertObjectAt(G, O);
  except
    O.Free;
    raise;
  end;
  Doc.NormalizeDepths;
  Doc.ActiveIndex := ObjIndex(Doc, O);
  Doc.Changed;
end;

procedure ExecFrameConvert(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  I: Integer;
  O: TImgObject;
  G: TImgGroup;
  R: TIntRect;
begin
  I := TargetIndex(Doc, P);
  O := Doc[I];
  if O.IsGroup or O.IsAdjustment then raise EMacroError.Create('"' + O.Name + '": only a pixel layer becomes a frame');
  if O.Locked then raise EMacroError.Create('"' + O.Name + '" is locked');
  R := IntersectIntRect(O.DocRect, IntRect(0, 0, Doc.Width, Doc.Height));
  if RectIsEmpty(R) then R := O.DocRect;
  if RectIsEmpty(R) then raise EMacroError.Create('"' + O.Name + '" is empty');
  G := TImgGroup.CreateGroup(O.Name + ' frame');
  MakeFrame(G, KindOf(P, FrameRect_), R, 0, 1, MakePixel(0, 0, 0, 255));
  G.Depth := O.Depth;
  O.Depth := O.Depth + 1;
  O.Clipped := False;
  Doc.InsertObjectAt(I + 1, G);
  Doc.NormalizeDepths;
  Doc.ActiveIndex := ObjIndex(Doc, G);
  Doc.Changed;
end;

procedure ExecFrameSet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  G: Integer;
  GO: TImgObject;
  F: TFrame;
  R: TIntRect;
  S: Integer;
begin
  G := FrameTarget(Doc, P);
  GO := Doc[G];
  if GO.Locked then raise EMacroError.Create('"' + GO.Name + '" is locked');
  if P.Bool('off', False) then
  begin
    SetObjFrame(GO, nil);
    Doc.Changed;
    Exit;
  end;
  F := ObjFrame(GO);
  S := KindOf(P, F.Shape);
  R := FrameRectOf(GO);
  if P.Has('rect') then
  begin
    R := P.Rect('rect');
    if RectIsEmpty(R) then raise EMacroError.Create('rect: a rectangle with a width and a height');
  end;
  if (S <> F.Shape) or P.Has('rect') then SetFrameShape(GO, S, R);
  ApplyStroke(Doc, GO, P);
  if P.Has('name') and (Trim(P.Str('name')) <> '') then GO.Name := Trim(P.Str('name'));
  Doc.Changed;
end;

function QueryFrameGet(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams): string;
var
  N, B, L: TJsonNode;
  I, G, S: Integer;
  F: TFrame;
  V: TVecShape;
  R: TIntRect;
begin
  N := TJsonNode.NewObject;
  try
    N.AddBool('ok', True);
    if not P.Has('index') then
    begin
      L := N.AddArray('frames');
      for I := 0 to Doc.Count - 1 do
        if ObjFrame(Doc[I]) <> nil then L.Add(TJsonNode.NewInt(I));
    end;
    if Doc.Count > 0 then
    begin
      I := TargetIndex(Doc, P);
      G := FrameIndexFor(Doc, I);
      N.AddBool('frame', G >= 0);
      if G >= 0 then
      begin
        N.AddInt('index', G);
        N.AddStr('name', Doc[G].Name);
        F := ObjFrame(Doc[G]);
        N.AddStr('kind', FrameShapeName(F.Shape));
        R := FrameRectOf(Doc[G]);
        B := N.AddObject('rect');
        B.AddInt('x', R.Left);
        B.AddInt('y', R.Top);
        B.AddInt('width', RectWidth(R));
        B.AddInt('height', RectHeight(R));
        V := FramePath(Doc[G]);
        B := N.AddObject('stroke');
        B.AddBool('enabled', (V <> nil) and VecHasStroke(V));
        if V <> nil then
        begin
          B.AddNum('width', V.Stroke.Width);
          B.AddStr('align', FrameAlignName(V.Stroke.Align));
          B.AddNum('opacity', V.Stroke.Opacity);
        end;
        B.AddStr('color', Format('#%.2x%.2x%.2x', [F.Color.R, F.Color.G, F.Color.B]));
        if F.Content <> nil then B.AddStr('content', 'file');
        L := N.AddArray('content');
        S := UnitStart(Doc, G);
        for I := S to G - 1 do L.Add(TJsonNode.NewInt(I));
      end
      else
        N.AddInt('index', I);
    end;
    Result := N.ToJson;
  finally
    N.Free;
  end;
end;

procedure RegisterFrameCommands;
var
  C: TMacroCommand;
begin
  C := RegisterMacroCommand(FrameNewId, 'New Frame', 'Object/Frame',
    [MPOptional(MPStr('kind', 'Shape', 'rect', 'rect|ellipse')),
     MPOptional(MPRect('rect', 'Rectangle (x,y,width,height)')),
     MPOptional(MPFloat('stroke', 'Stroke width (px, 0 = none)', 0, 0, 1000)),
     MPOptional(MPStr('align', 'Stroke position', 'center', 'inside|center|outside')),
     MPOptional(MPColor('color', 'Stroke colour', MakePixel(0, 0, 0, 255))),
     MPOptional(MPStr('name', 'Name', ''))],
    ExecFrameNew);
  C.Help := 'A new empty Photoshop frame (a group whose vector mask is the frame''s shape) above ' +
    'the active object: kind rect or ellipse, rect (default the selection, else the canvas), ' +
    'stroke width in pixels (0 = none), align and color of the stroke.';
  C := RegisterMacroCommand(FrameConvertId, 'Convert to Frame', 'Object/Frame',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000)),
     MPOptional(MPStr('kind', 'Shape', 'rect', 'rect|ellipse'))],
    ExecFrameConvert);
  C.Help := 'The layer becomes the content of a new frame around its bounds.';
  C := RegisterMacroCommand(FramePlaceId, 'Place into Frame', 'Object/Frame',
    [MPOptional(MPInt('index', 'Frame index (default: the active object''s frame)', 0, 0, 100000)),
     MPOptional(MPStr('file', 'Image file', '')),
     MPOptional(MPInt('layer', 'Layer index', 0, 0, 100000)),
     MPOptional(MPStr('fit', 'Fit', 'fill', 'fill|fit|none'))],
    ExecFramePlace);
  C.Help := 'Replaces a frame''s content with an image file''s merged picture (file=) or a layer ' +
    '(layer=), scaled to fill the frame (fit=fit: to fit inside it; none: as it is), centred.';
  C := RegisterMacroCommand(FrameSetId, 'Frame Settings', 'Object/Frame',
    [MPOptional(MPInt('index', 'Frame index (default: the active object''s frame)', 0, 0, 100000)),
     MPOptional(MPStr('kind', 'Shape', 'rect', 'rect|ellipse')),
     MPOptional(MPRect('rect', 'Rectangle (x,y,width,height)')),
     MPOptional(MPFloat('stroke', 'Stroke width (px, 0 = none)', 0, 0, 1000)),
     MPOptional(MPStr('align', 'Stroke position', 'center', 'inside|center|outside')),
     MPOptional(MPColor('color', 'Stroke colour', MakePixel(0, 0, 0, 255))),
     MPOptional(MPFloat('opacity', 'Stroke opacity (%)', 100, 0, 100)),
     MPOptional(MPStr('name', 'Name', '')),
     MPOptional(MPBool('off', 'Back to a plain group', False))],
    ExecFrameSet);
  C.Help := 'Changes a frame: its shape (kind, rect), stroke (width, align, color, opacity) or ' +
    'name; off=true makes it a plain group.';
  C := RegisterMacroQuery(FrameGetId, 'Get Frame', 'Object/Frame',
    [MPOptional(MPInt('index', 'Object index (default: the active object)', 0, 0, 100000))],
    QueryFrameGet);
  C.Help := 'Returns the frame of an object (itself or the group holding it): kind, rect, ' +
    'stroke and the indices of its content; without an index also "frames".';
end;

initialization
  RegisterFrameCommands;

end.
