unit ImgSelCmd;

(*
  FMXPaint - the selection tools as macro commands (smartplus workstream).

  The Rectangle, Ellipse, Freehand (lasso), Polygon, Magic Wand and Color
  Range mask tools draw their selection by running one of these commands
  on mouse-up (SelRun), so a macro being recorded gets the step, and
  playing it back gives the same selection byte for byte: the tool draws
  from the very parameters it records (lasso points are rounded to 1/100
  pixel first). Coordinates are image pixels.

    mask.rect     rect=x,y,w,h mode= feather=           (ImgMacro's, kept)
    mask.ellipse  rect=x,y,w,h mode= feather= [antialias=true]
    mask.polygon  points="x,y x,y ..." mode= feather= [antialias=true]
    mask.lasso    points="x,y x,y ..." mode= feather= [antialias=true]
    mask.wand     x= y= tolerance= contiguous= sample-merged= mode=
    mask.color-range x= y= tolerance= sample-merged= mode=

  mode: replace (a new selection) | add | subtract | intersect.
  Fixed ratio and fixed size marquees (ImgGuides.MarqueeOpts), snapping
  and Shift / Alt constraints are resolved by the tool before it records:
  the step holds the rectangle that was drawn, so playback does not depend
  on the tool options. sample-merged: the colours of the visible image
  (true, the tools' behaviour) or of the active object alone.
  mask.rect and mask.ellipse are registered again here with the same
  parameters (plus antialias for the ellipse), so older macros still play.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgMask, ImgMacro, ImgUndo;

const
  SelModeChoices = 'replace|add|subtract|intersect';

function SelModeName(Op: TMaskOp): string;
(* points as text: 'x,y x,y ...' with at most two decimals *)
function SelPointsText(const Pts: TFPointArray): string;
(* the points of SelPointsText; raises EMacroError on bad text *)
function SelTextPoints(const S: string): TFPointArray;
(* the lasso keeps a pointer position when it is at least 2 screen pixels
   from the last one kept (Zoom: screen pixels per image pixel) *)
function SelLassoKeeps(const Last, P: TFPoint; Zoom: Single): Boolean;

(* parameters of the commands (the caller frees them) *)
function SelRectParams(const R: TIntRect; Op: TMaskOp; Feather: Integer): TMacroParams;
function SelEllipseParams(const R: TIntRect; Op: TMaskOp; Feather: Integer; AntiAlias: Boolean): TMacroParams;
function SelPointsParams(const Pts: TFPointArray; Op: TMaskOp; Feather: Integer; AntiAlias: Boolean): TMacroParams;
function SelWandParams(X, Y, Tolerance: Integer; Contiguous, SampleMerged: Boolean; Op: TMaskOp): TMacroParams;
function SelColorRangeParams(X, Y, Tolerance: Integer; SampleMerged: Boolean; Op: TMaskOp): TMacroParams;

(* runs selection command Id on Doc as a tool does: an undo step (Undo
   may be nil), the command, Doc.Changed, and the step recorded when a
   macro is being recorded. Takes ownership of P. *)
procedure SelRun(Doc: TImgDocument; Undo: TUndoStack; const Id: string; P: TMacroParams;
  const UndoName: string);

implementation

function SelModeName(Op: TMaskOp): string;
begin
  case Op of
    moAdd: Result := 'add';
    moSubtract: Result := 'subtract';
    moIntersect: Result := 'intersect';
  else
    Result := 'replace';
  end;
end;

function ModeOf(const S: string): TMaskOp;
begin
  if SameText(S, 'add') then Result := moAdd
  else if SameText(S, 'subtract') then Result := moSubtract
  else if SameText(S, 'intersect') then Result := moIntersect
  else Result := moReplace;
end;

function Hundredths(V: Single): string;
var
  N: Int64;
  Neg: Boolean;
  F: Integer;
begin
  N := Round(V * 100);
  Neg := N < 0;
  if Neg then N := -N;
  Result := IntToStr(N div 100);
  F := N mod 100;
  if F <> 0 then
  begin
    if F mod 10 = 0 then Result := Result + '.' + IntToStr(F div 10)
    else if F < 10 then Result := Result + '.0' + IntToStr(F)
    else Result := Result + '.' + IntToStr(F);
  end;
  if Neg and (N <> 0) then Result := '-' + Result;
end;

function SelPointsText(const Pts: TFPointArray): string;
var
  I: Integer;
  SB: TStringBuilder;
begin
  SB := TStringBuilder.Create;
  try
    for I := 0 to High(Pts) do
    begin
      if I > 0 then SB.Append(' ');
      SB.Append(Hundredths(Pts[I].X));
      SB.Append(',');
      SB.Append(Hundredths(Pts[I].Y));
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

function SelTextPoints(const S: string): TFPointArray;
var
  I, N, Code, C: Integer;
  Tok: string;
  X, Y: Double;
  Pts: TFPointArray;

  procedure AddTok;
  begin
    if Tok = '' then Exit;
    C := Pos(',', Tok);
    if C = 0 then raise EMacroError.Create('a point needs x,y: "' + Tok + '"');
    Val(Copy(Tok, 1, C - 1), X, Code);
    if Code <> 0 then raise EMacroError.Create('not a number: "' + Tok + '"');
    Val(Copy(Tok, C + 1, MaxInt), Y, Code);
    if Code <> 0 then raise EMacroError.Create('not a number: "' + Tok + '"');
    if N >= Length(Pts) then SetLength(Pts, N * 2 + 16);
    Pts[N] := FPoint(X, Y);
    Inc(N);
    Tok := '';
  end;

begin
  Pts := nil;
  N := 0;
  Tok := '';
  for I := 1 to Length(S) do
    if (S[I] = ' ') or (S[I] = #9) or (S[I] = ';') then AddTok
    else Tok := Tok + S[I];
  AddTok;
  SetLength(Pts, N);
  Result := Pts;
end;

function SelLassoKeeps(const Last, P: TFPoint; Zoom: Single): Boolean;
begin
  Result := Hypot(P.X - Last.X, P.Y - Last.Y) * Zoom >= 2;
end;

function SelRectParams(const R: TIntRect; Op: TMaskOp; Feather: Integer): TMacroParams;
begin
  Result := TMacroParams.Create;
  Result.SetRect('rect', IntRect(Min(R.Left, R.Right), Min(R.Top, R.Bottom),
    Max(R.Left, R.Right), Max(R.Top, R.Bottom)));
  Result.SetStr('mode', SelModeName(Op));
  Result.SetInt('feather', Feather);
end;

function SelEllipseParams(const R: TIntRect; Op: TMaskOp; Feather: Integer; AntiAlias: Boolean): TMacroParams;
begin
  Result := SelRectParams(R, Op, Feather);
  if not AntiAlias then Result.SetBool('antialias', False);
end;

function SelPointsParams(const Pts: TFPointArray; Op: TMaskOp; Feather: Integer; AntiAlias: Boolean): TMacroParams;
begin
  Result := TMacroParams.Create;
  Result.SetStr('points', SelPointsText(Pts));
  Result.SetStr('mode', SelModeName(Op));
  Result.SetInt('feather', Feather);
  if not AntiAlias then Result.SetBool('antialias', False);
end;

function SelWandParams(X, Y, Tolerance: Integer; Contiguous, SampleMerged: Boolean; Op: TMaskOp): TMacroParams;
begin
  Result := TMacroParams.Create;
  Result.SetInt('x', X);
  Result.SetInt('y', Y);
  Result.SetInt('tolerance', Tolerance);
  Result.SetBool('contiguous', Contiguous);
  Result.SetBool('sample-merged', SampleMerged);
  Result.SetStr('mode', SelModeName(Op));
end;

function SelColorRangeParams(X, Y, Tolerance: Integer; SampleMerged: Boolean; Op: TMaskOp): TMacroParams;
begin
  Result := TMacroParams.Create;
  Result.SetInt('x', X);
  Result.SetInt('y', Y);
  Result.SetInt('tolerance', Tolerance);
  Result.SetBool('sample-merged', SampleMerged);
  Result.SetStr('mode', SelModeName(Op));
end;

procedure SelRun(Doc: TImgDocument; Undo: TUndoStack; const Id: string; P: TMacroParams;
  const UndoName: string);
var
  Cmd: TMacroCommand;
  R: TMacroParams;
  Ctx: TMacroContext;
begin
  R := nil;
  Ctx := nil;
  try
    Cmd := FindMacroCommand(Id);
    if Cmd = nil then raise EMacroError.CreateFmt('Unknown command "%s"', [Id]);
    R := ResolveMacroParams(Cmd, P);
    Ctx := TMacroContext.Create;
    if Undo <> nil then Undo.Push(UndoName);
    Cmd.Exec(Cmd, Doc, R, Ctx);
    Doc.Changed;
    MacroRecorder.Add(Id, R);
  finally
    Ctx.Free;
    R.Free;
    P.Free;
  end;
end;

(* ---- the commands ---- *)

(* a shape mask without antialiasing: thresholded at half *)
procedure Hard(Shape: TMask);
var
  X, Y: Integer;
  Row: PByte;
begin
  for Y := 0 to Shape.Height - 1 do
  begin
    Row := Shape.RowPtr(Y);
    for X := 0 to Shape.Width - 1 do
    begin
      if Row^ >= 128 then Row^ := 255 else Row^ := 0;
      Inc(Row);
    end;
  end;
end;

(* draws the shape alone, then (maybe hard edged, feathered) combines it *)
procedure ShapeInto(Doc: TImgDocument; Kind: Integer; const R: TIntRect; const Pts: TFPointArray;
  Op: TMaskOp; Feather: Integer; AntiAlias: Boolean);
var
  Shape: TMask;
begin
  if AntiAlias or (Kind = 0) then
  begin
    case Kind of
      0: MaskRect(Doc.Mask, R, Op, Feather);
      1: MaskEllipse(Doc.Mask, R, Op, Feather);
    else
      MaskPolygon(Doc.Mask, Pts, Op, Feather);
    end;
    Exit;
  end;
  Shape := TMask.Create(Doc.Mask.Width, Doc.Mask.Height);
  try
    if Kind = 1 then MaskEllipse(Shape, R, moReplace, 0) else MaskPolygon(Shape, Pts, moReplace, 0);
    Hard(Shape);
    if (Feather > 0) and (Shape.Width > 0) and (Shape.Height > 0) then
      MaskFeather(Shape, Feather);
    CombineMask(Doc.Mask, Shape, Op);
  finally
    Shape.Free;
  end;
end;

procedure ExecRect(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
begin
  ShapeInto(Doc, Cmd.Tag, P.Rect('rect'), nil, ModeOf(P.Str('mode')), P.Int('feather'),
    P.Bool('antialias', True));
end;

procedure ExecPoints(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Pts: TFPointArray;
begin
  Pts := SelTextPoints(P.Str('points'));
  if Length(Pts) < 3 then raise EMacroError.Create('a polygon needs at least three points');
  ShapeInto(Doc, 2, IntRect(0, 0, 0, 0), Pts, ModeOf(P.Str('mode')), P.Int('feather'),
    P.Bool('antialias', True));
end;

(* the colours the wand / colour range look at, document sized *)
function SampleSource(Doc: TImgDocument; Merged: Boolean): TRaster;
var
  O: TImgObject;
begin
  Result := TRaster.Create(Doc.Width, Doc.Height);
  if Merged or (Doc.Active = nil) then
  begin
    Doc.Composite(Result, False);
    Exit;
  end;
  Result.Clear(MakePixel(0, 0, 0, 0));
  O := Doc.Active;
  Result.CopyRect(O.Raster, IntRect(0, 0, O.Raster.Width, O.Raster.Height), O.Left, O.Top);
end;

procedure ExecWand(Cmd: TMacroCommand; Doc: TImgDocument; P: TMacroParams; Ctx: TMacroContext);
var
  Src: TRaster;
  X, Y: Integer;
begin
  X := P.Int('x');
  Y := P.Int('y');
  if (X < 0) or (Y < 0) or (X >= Doc.Width) or (Y >= Doc.Height) then
    raise EMacroError.Create('the point is outside the image');
  Src := SampleSource(Doc, P.Bool('sample-merged', True));
  try
    if Cmd.Tag = 0 then
      MaskMagicWand(Doc.Mask, Src, X, Y, P.Int('tolerance'), P.Bool('contiguous', True), ModeOf(P.Str('mode')))
    else
      MaskColorRange(Doc.Mask, Src, Src[X, Y], P.Int('tolerance'), ModeOf(P.Str('mode')));
  finally
    Src.Free;
  end;
end;

procedure RegisterCommands;
var
  C: TMacroCommand;
begin
  C := RegisterMacroCommand('mask.rect', 'Rectangle Mask', 'Mask',
    [MPRect('rect', 'Rectangle'), MPStr('mode', 'Mode', 'replace', SelModeChoices),
     MPInt('feather', 'Feather', 0, 0, 250)], ExecRect);
  C.Tag := 0;
  C := RegisterMacroCommand('mask.ellipse', 'Ellipse Mask', 'Mask',
    [MPRect('rect', 'Rectangle'), MPStr('mode', 'Mode', 'replace', SelModeChoices),
     MPInt('feather', 'Feather', 0, 0, 250), MPOptional(MPBool('antialias', 'Antialiased', True))], ExecRect);
  C.Tag := 1;
  RegisterMacroCommand('mask.polygon', 'Polygon Mask', 'Mask',
    [MPStr('points', 'Points (x,y x,y ...)', ''), MPStr('mode', 'Mode', 'replace', SelModeChoices),
     MPInt('feather', 'Feather', 0, 0, 250), MPOptional(MPBool('antialias', 'Antialiased', True))], ExecPoints);
  RegisterMacroCommand('mask.lasso', 'Freehand Mask', 'Mask',
    [MPStr('points', 'Points (x,y x,y ...)', ''), MPStr('mode', 'Mode', 'replace', SelModeChoices),
     MPInt('feather', 'Feather', 0, 0, 250), MPOptional(MPBool('antialias', 'Antialiased', True))], ExecPoints);
  C := RegisterMacroCommand('mask.wand', 'Magic Wand', 'Mask',
    [MPInt('x', 'X', 0, 0, MaxInt div 2), MPInt('y', 'Y', 0, 0, MaxInt div 2),
     MPInt('tolerance', 'Tolerance', 32, 0, 255), MPBool('contiguous', 'Contiguous', True),
     MPBool('sample-merged', 'Sample merged', True), MPStr('mode', 'Mode', 'replace', SelModeChoices)],
    ExecWand);
  C.Tag := 0;
  C := RegisterMacroCommand('mask.color-range', 'Color Range Mask', 'Mask',
    [MPInt('x', 'X', 0, 0, MaxInt div 2), MPInt('y', 'Y', 0, 0, MaxInt div 2),
     MPInt('tolerance', 'Tolerance', 32, 0, 255),
     MPBool('sample-merged', 'Sample merged', True), MPStr('mode', 'Mode', 'replace', SelModeChoices)],
    ExecWand);
  C.Tag := 1;
end;

initialization
  RegisterCommands;

end.
