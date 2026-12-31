unit ImgFrame;

(*
  FMXPaint - Photoshop frames (the Frame tool), frame12 workstream.

  A Photoshop frame is a layer group carrying a 'frgb' block (framedGroup
  descriptor: framedGroupRect, framedGroupType, LockPPI,
  PreferredResolution, SavedIteratedName), a vector mask ('vsms', the
  frame's shape: a rectangle or an ellipse; 'vogk' keyOriginType 1 / 5
  names which) and a 'vstk' strokeStyle (often disabled). The image placed
  into a frame is a layer inside the group, cut to the shape by the vector
  mask. Photoshop's frame groups are Pass Through.

  Model: the group (TImgGroup) keeps its vector mask as any group does
  (ImgVecMask; the stroke's width, alignment, caps, joins, opacity and
  on / off are the path's TVecStrokeStyle); TImgObject.Frame holds a
  TFrame: the shape kind, the frame rectangle (it moves with the group),
  the framedGroupType, the stroke's content (a colour, or the gradient /
  pattern read from the file), its blend mode and dashes, and the blocks
  it was read from.

  Drawing: the stroke is drawn by ImgVecFill.RenderVecFill (the shape
  layers' stroker: inside / centre / outside, antialiased by area) from
  the group's path, cached on the TFrame (built before the row bands by
  FramePrepare, through ImgFrameHook), and blended over the group's result
  by the 8- and 16-bit compositors at the group's opacity (in the stroke's
  blend mode), outside the mask too. An empty frame draws nothing but its
  stroke. The CMYK compositor draws a colour stroke in the colour's own
  inks, a gradient or pattern stroke separated from its RGB pixels (the
  reason is named then; cmyk13).

  PSD: 'frgb' and the frame's 'vstk' are taken out of the group's kept
  blocks when read (PsdFrameSetup) and written by PsdFrameBlocks: byte for
  byte while the frame is unchanged, else rebuilt from the old descriptors
  with the new rectangle and stroke (new descriptors for a frame made
  here). The vector mask is written by ImgPsd as for any group.

  .fxp chunk 'FRMG' (late, after the groups exist): per frame
    u32 index, u8 shape, u8 flags (1: content read from the 'vstk' block),
    i32 rect left, top, right, bottom, i32 orgX, orgY, i32 group type,
    u8 R, G, B, A (stroke colour), u8 blend mode,
    u32 n + n bytes 'frgb' keep list, u32 n + n bytes 'vstk' keep list,
    u32 n + n bytes read signature (UTF-8).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgPsdVector;

const
  FrameRect_ = 0;
  FrameEllipse = 1;

type
  TFrame = class(TImgObjectExtra)
  public
    Shape: Integer;          (* FrameRect_ / FrameEllipse *)
    Rect: TIntRect;          (* document, while the group is at OrgX, OrgY *)
    OrgX, OrgY: Integer;
    GroupType: Integer;      (* framedGroupType *)
    Color: TPixel;           (* the stroke's colour when Content is nil *)
    Content: TLayerEffect;   (* the stroke's content read from the file; nil = Color *)
    Mode: TBlendMode;        (* the stroke's blend mode *)
    Dashes: TFxSingleArray;  (* in stroke widths; empty = solid *)
    DashOffset: Double;
    Frgb: TBytes;            (* keep list: the 'frgb' block as read *)
    Vstk: TBytes;            (* keep list: the 'vstk' block as read *)
    ReadSig: string;         (* FrameSig when read ('' = made here) *)
    (* the stroke drawn (a TImgObject: Raster, Hi, Left, Top) and its key *)
    Cache: TObject;
    CacheKey: string;
    constructor Create;
    destructor Destroy; override;
    function CloneExtra: TImgObjectExtra; override;
    function IsActive: Boolean; override;
  end;

(* O's frame (nil when O is not one) *)
function ObjFrame(O: TImgObject): TFrame;
(* the frame's rectangle in the document now (it moves with its group) *)
function FrameRectOf(O: TImgObject): TIntRect;
procedure SetFrameRect(O: TImgObject; const R: TIntRect);
(* makes O a frame of F (owned; nil: a plain group) *)
procedure SetObjFrame(O: TImgObject; F: TFrame);
(* the frame's path (the group's vector mask) or nil *)
function FramePath(O: TImgObject): TVecShape;
(* what the PSD blocks describe: rectangle, shape, stroke *)
function FrameSig(O: TImgObject): string;
function FrameShapeName(S: Integer): string;

(* the stroke drawn over the document area of O (nil when it has none);
   owned by the frame. Thread safe. *)
function FrameStrokeObject(Doc: TImgDocument; O: TImgObject): TImgObject;
(* builds every frame's stroke (before rendering) *)
procedure FramePrepare(Doc: TImgDocument);

(* ---- making frames ---- *)
(* the path of a frame of shape S over R (document pixels, path origin 0,0) *)
function FrameShapePath(S: Integer; const R: TIntRect): TVecShape;
(* G (a group) becomes a frame of shape S over R with a stroke of Width
   (0: none) aligned Align (0 inside, 1 centre, 2 outside) in Color; its
   vector mask is the shape *)
procedure MakeFrame(G: TImgObject; S: Integer; const R: TIntRect; Width: Double; Align: Integer;
  const Color: TPixel);
(* changes the shape or rectangle of frame G (its path follows) *)
procedure SetFrameShape(G: TImgObject; S: Integer; const R: TIntRect);
(* the kept blocks that describe the path's origin no longer apply *)
procedure FrameDropKeptPath(G: TImgObject);

(* ---- PSD ---- *)
(* O (a group with its kept blocks) gets the frame the 'frgb' blocks
   (keep list) describe; its 'vstk' moves to the frame *)
procedure PsdFrameSetup(Doc: TImgDocument; O: TImgObject; const FrgbBlocks, GlobalKeep: TBytes;
  Mode: Integer; var Reasons: string);
(* the frame's 'frgb' and 'vstk' blocks to write (keep list; nil when O
   is no frame) *)
function PsdFrameBlocks(Doc: TImgDocument; O: TImgObject): TBytes;

implementation

uses
  ImgFile, ImgVecMask, ImgVecFill, ImgLayerFxPsd, ImgPsdLayers, ImgPsdDesc, ImgFrameHook,
  ImgCmykFill, ImgCmykGrad; (* cmyk13 *)

var
  GLock: TMultiReadExclusiveWriteSynchronizer;

const
  AlignPs: array[0..2] of string = ('strokeStyleAlignInside', 'strokeStyleAlignCenter', 'strokeStyleAlignOutside');
  CapPs: array[0..2] of string = ('strokeStyleButtCap', 'strokeStyleRoundCap', 'strokeStyleSquareCap');
  JoinPs: array[0..2] of string = ('strokeStyleMiterJoin', 'strokeStyleRoundJoin', 'strokeStyleBevelJoin');

{ ---- TFrame ---- }

constructor TFrame.Create;
begin
  inherited Create;
  Color := MakePixel(0, 0, 0, 255);
  Mode := bmNormal;
  GroupType := 1;
end;

destructor TFrame.Destroy;
begin
  Content.Free;
  Cache.Free;
  inherited;
end;

function TFrame.CloneExtra: TImgObjectExtra;
var
  F: TFrame;
begin
  F := TFrame.Create;
  F.Shape := Shape;
  F.Rect := Rect;
  F.OrgX := OrgX;
  F.OrgY := OrgY;
  F.GroupType := GroupType;
  F.Color := Color;
  if Content <> nil then F.Content := Content.Clone;
  F.Mode := Mode;
  F.Dashes := Copy(Dashes, 0, Length(Dashes));
  F.DashOffset := DashOffset;
  F.Frgb := Copy(Frgb, 0, Length(Frgb));
  F.Vstk := Copy(Vstk, 0, Length(Vstk));
  F.ReadSig := ReadSig;
  Result := F;
end;

function TFrame.IsActive: Boolean;
begin
  Result := True;
end;

function ObjFrame(O: TImgObject): TFrame;
begin
  Result := nil;
  if (O <> nil) and (O.Frame is TFrame) then Result := TFrame(O.Frame);
end;

function FrameRectOf(O: TImgObject): TIntRect;
var
  F: TFrame;
  DX, DY: Integer;
begin
  F := ObjFrame(O);
  if F = nil then
  begin
    Result := IntRect(0, 0, 0, 0);
    Exit;
  end;
  DX := O.Left - F.OrgX;
  DY := O.Top - F.OrgY;
  Result := IntRect(F.Rect.Left + DX, F.Rect.Top + DY, F.Rect.Right + DX, F.Rect.Bottom + DY);
end;

procedure SetFrameRect(O: TImgObject; const R: TIntRect);
var
  F: TFrame;
begin
  F := ObjFrame(O);
  if F = nil then Exit;
  F.Rect := R;
  F.OrgX := O.Left;
  F.OrgY := O.Top;
end;

procedure SetObjFrame(O: TImgObject; F: TFrame);
begin
  if O.Frame = F then Exit;
  O.Frame.Free;
  O.Frame := F;
end;

function FramePath(O: TImgObject): TVecShape;
begin
  Result := ObjVecMask(O);
end;

function FrameShapeName(S: Integer): string;
begin
  if S = FrameEllipse then Result := 'ellipse' else Result := 'rect';
end;

function PixHex(const P: TPixel): string;
begin
  Result := Format('%.2x%.2x%.2x%.2x', [P.R, P.G, P.B, P.A]);
end;

function FrameSig(O: TImgObject): string;
var
  F: TFrame;
  V: TVecShape;
  R: TIntRect;
begin
  Result := '';
  F := ObjFrame(O);
  if F = nil then Exit;
  R := FrameRectOf(O);
  Result := Format('%d,%d,%d,%d|%d|%d', [R.Left, R.Top, R.Right, R.Bottom, F.Shape, F.GroupType]);
  if F.Content <> nil then Result := Result + '|C' else Result := Result + '|' + PixHex(F.Color);
  Result := Result + '|' + IntToStr(Ord(F.Mode));
  V := FramePath(O);
  if V <> nil then
    Result := Result + Format('|%d,%d,%.4f,%d,%d,%d,%.4f,%.4f',
      [Ord(V.Stroke.Present), Ord(V.Stroke.Enabled), V.Stroke.Width, V.Stroke.Align, V.Stroke.Cap,
       V.Stroke.Join, V.Stroke.MiterLimit, V.Stroke.Opacity]);
end;

{ ---- drawing ---- }

function PathHash(V: TVecShape): string;
var
  H: UInt64;
  S, K: Integer;
  procedure Mix(D: Double);
  begin
    H := (H xor (UInt64(Round(D * 4096)) and UInt64($FFFFFFFF))) * UInt64(1099511628211);
  end;
begin
  H := 14695981039346656037;
  for S := 0 to High(V.Subpaths) do
  begin
    Mix(V.Subpaths[S].Op + 10 * Ord(V.Subpaths[S].Closed));
    for K := 0 to High(V.Subpaths[S].Knots) do
    begin
      Mix(V.Subpaths[S].Knots[K].X);
      Mix(V.Subpaths[S].Knots[K].Y);
      Mix(V.Subpaths[S].Knots[K].InX);
      Mix(V.Subpaths[S].Knots[K].InY);
      Mix(V.Subpaths[S].Knots[K].OutX);
      Mix(V.Subpaths[S].Knots[K].OutY);
    end;
  end;
  Result := IntToHex(H, 16) + Format('|%d%d%d', [Ord(V.Invert), Ord(V.Disabled), Ord(V.NotLink)]);
end;

function StrokeKey(Doc: TImgDocument; O: TImgObject; F: TFrame; V: TVecShape): string;
var
  OX, OY, I: Integer;
begin
  VecMaskOrigin(O, V, OX, OY);
  Result := Format('%d,%d|%d,%d|', [OX, OY, Doc.Width, Doc.Height]) + FrameSig(O) + '|' + PathHash(V);
  if F.Content <> nil then
    Result := Result + Format('|%d,%s', [Ord(F.Content.Kind), PixHex(F.Content.Color)]);
  for I := 0 to High(F.Dashes) do Result := Result + Format(',%.3f', [F.Dashes[I]]);
  Result := Result + Format('|%.3f', [F.DashOffset]);
end;

function BuildStroke(Doc: TImgDocument; O: TImgObject; F: TFrame; V: TVecShape): TImgObject;
var
  E: TLayerEffect;
  OX, OY: Integer;
begin
  VecMaskOrigin(O, V, OX, OY);
  if F.Content <> nil then E := F.Content.Clone
  else
  begin
    E := TLayerEffect.Create(fxColorOverlay);
    E.Color := F.Color;
    E.Color.A := 255;
  end;
  try
    E.Enabled := True;
    E.Mode := bmNormal;
    E.Opacity := EnsureRange(V.Stroke.Opacity, 0, 100);
    Result := TImgObject.Create('frame stroke', 1, 1);
    try
      RenderVecFill(Result, V, OX, OY, nil, E, F.Dashes, F.DashOffset, IntRect(0, 0, Doc.Width, Doc.Height),
        IntRect(0, 0, 0, 0), 0, 0, True, False);
    except
      Result.Free;
      raise;
    end;
  finally
    E.Free;
  end;
end;

function FrameStrokeObject(Doc: TImgDocument; O: TImgObject): TImgObject;
var
  F: TFrame;
  V: TVecShape;
  Key: string;
begin
  Result := nil;
  F := ObjFrame(O);
  if F = nil then Exit;
  V := FramePath(O);
  if (V = nil) or V.Disabled or not VecHasStroke(V) then Exit;
  Key := StrokeKey(Doc, O, F, V);
  GLock.BeginRead;
  try
    if (F.Cache <> nil) and (F.CacheKey = Key) then Result := TImgObject(F.Cache);
  finally
    GLock.EndRead;
  end;
  if Result <> nil then Exit;
  GLock.BeginWrite;
  try
    if (F.Cache = nil) or (F.CacheKey <> Key) then
    begin
      FreeAndNil(F.Cache);
      F.Cache := BuildStroke(Doc, O, F, V);
      F.CacheKey := Key;
    end;
    Result := TImgObject(F.Cache);
  finally
    GLock.EndWrite;
  end;
end;

procedure FramePrepare(Doc: TImgDocument);
var
  I: Integer;
begin
  for I := 0 to Doc.Count - 1 do
    if (Doc[I].Frame <> nil) and Doc[I].Visible then FrameStrokeObject(Doc, Doc[I]);
end;

(* the document an object belongs to is not known to it: the compositors
   prepare the strokes first (FramePrepare), so the cache is read here *)
function CachedStroke(O: TImgObject): TImgObject;
var
  F: TFrame;
  V: TVecShape;
begin
  Result := nil;
  F := ObjFrame(O);
  if F = nil then Exit;
  V := FramePath(O);
  if (V = nil) or V.Disabled or not VecHasStroke(V) then Exit;
  GLock.BeginRead;
  try
    Result := TImgObject(F.Cache);
  finally
    GLock.EndRead;
  end;
end;

(* ---- cmyk13 ---- the stroke for the CMYK compositor (ImgCmykComp) *)
function HookCmykStroke(Doc: TImgDocument; O: TImgObject; out Mode: TBlendMode;
  out HasInk: Boolean; out Ink: TCmykInk): TImgObject;
var
  F: TFrame;
begin
  Mode := bmNormal;
  HasInk := False;
  Result := nil;
  F := ObjFrame(O);
  if F = nil then Exit;
  Result := FrameStrokeObject(Doc, O);
  Mode := F.Mode;
  if (F.Content <> nil) and (F.Content.Kind = fxColorOverlay) then HasInk := CmykStrokeColourInk(F.Vstk, Ink);
end;
(* ---- end cmyk13 ---- *)

procedure HookStroke8(O: TImgObject; Buf: TRaster; BL, BT: Integer);
var
  S: TImgObject;
begin
  S := CachedStroke(O);
  if (S = nil) or (O.Opacity = 0) then Exit;
  Buf.Draw(S.Raster, S.Left - BL, S.Top - BT, O.Opacity, ObjFrame(O).Mode);
end;

procedure HookStroke16(O: TImgObject; Buf: TObject; BL, BT: Integer);
var
  S: TImgObject;
begin
  S := CachedStroke(O);
  if (S = nil) or (O.Opacity = 0) or not (Buf is TRaster16) then Exit;
  if S.Hi is TRaster16 then
    TRaster16(Buf).Draw(TRaster16(S.Hi), S.Left - BL, S.Top - BT, O.Opacity * 257, ObjFrame(O).Mode);
end;

function HookBounds(O: TImgObject; const R: TIntRect): TIntRect;
var
  V: TVecShape;
  G: TIntRect;
  N: Integer;
begin
  Result := R;
  V := FramePath(O);
  if (V = nil) or not VecHasStroke(V) then Exit;
  N := Ceil(V.Stroke.Width * Max(1, Min(100, V.Stroke.MiterLimit))) + 2;
  G := FrameRectOf(O);
  G := IntRect(G.Left - N, G.Top - N, G.Right + N, G.Bottom + N);
  if RectIsEmpty(Result) then Result := G else Result := UnionIntRect(Result, G);
end;

{ ---- making frames ---- }

function Knot(X, Y, IX, IY, OX, OY: Double): TVecKnot;
begin
  Result.X := X;
  Result.Y := Y;
  Result.InX := IX;
  Result.InY := IY;
  Result.OutX := OX;
  Result.OutY := OY;
  Result.Linked := True;
end;

function FrameShapePath(S: Integer; const R: TIntRect): TVecShape;
const
  KC = 0.5522847498;
var
  CX, CY, RX, RY: Double;
begin
  Result := TVecShape.Create;
  Result.Key := 'vsms';
  Result.Version := 3;
  SetLength(Result.Subpaths, 1);
  Result.Subpaths[0].Closed := True;
  Result.Subpaths[0].Op := 1;
  SetLength(Result.Subpaths[0].Knots, 4);
  if S = FrameEllipse then
  begin
    CX := (R.Left + R.Right) / 2;
    CY := (R.Top + R.Bottom) / 2;
    RX := (R.Right - R.Left) / 2;
    RY := (R.Bottom - R.Top) / 2;
    (* clockwise from the top, as Photoshop draws an ellipse *)
    Result.Subpaths[0].Knots[0] := Knot(CX, CY - RY, CX - KC * RX, CY - RY, CX + KC * RX, CY - RY);
    Result.Subpaths[0].Knots[1] := Knot(CX + RX, CY, CX + RX, CY - KC * RY, CX + RX, CY + KC * RY);
    Result.Subpaths[0].Knots[2] := Knot(CX, CY + RY, CX + KC * RX, CY + RY, CX - KC * RX, CY + RY);
    Result.Subpaths[0].Knots[3] := Knot(CX - RX, CY, CX - RX, CY + KC * RY, CX - RX, CY - KC * RY);
  end
  else
  begin
    Result.Subpaths[0].Knots[0] := Knot(R.Left, R.Top, R.Left, R.Top, R.Left, R.Top);
    Result.Subpaths[0].Knots[1] := Knot(R.Right, R.Top, R.Right, R.Top, R.Right, R.Top);
    Result.Subpaths[0].Knots[2] := Knot(R.Right, R.Bottom, R.Right, R.Bottom, R.Right, R.Bottom);
    Result.Subpaths[0].Knots[3] := Knot(R.Left, R.Bottom, R.Left, R.Bottom, R.Left, R.Bottom);
  end;
  Result.Changed;
end;

procedure FrameDropKeptPath(G: TImgObject);
var
  K: TBytes;
  I, Ofs, Len: Integer;
  Sig, Key: string;
begin
  if Length(G.PsdKeep) = 0 then Exit;
  K := nil;
  I := 0;
  while PsdKeepBlock(G.PsdKeep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if (Key = 'vogk') or (Key = 'vsms') or (Key = 'vmsk') or (Key = 'vowv') then Continue;
    PsdKeepAdd(K, Sig, Key, G.PsdKeep, Ofs, Len);
  end;
  (* the kept blocks no longer hold the path: ImgPsd writes it from the
     model (the keep is unsealed, as for a changed object) *)
  G.PsdKeep := K;
end;

procedure AttachPath(G: TImgObject; S: Integer; const R: TIntRect; const Old: TVecStrokeStyle; HasOld: Boolean);
var
  V: TVecShape;
  P: TVecShape;
begin
  P := ObjVecShapeRaw(G);
  V := FrameShapePath(S, IntRect(R.Left - G.Left, R.Top - G.Top, R.Right - G.Left, R.Bottom - G.Top));
  if HasOld then V.Stroke := Old;
  if P <> nil then
  begin
    V.VDensity := P.VDensity;
    V.VFeather := P.VFeather;
  end;
  SetObjVecShape(G, V);
  VecMaskSetup(G, V.VDensity, V.VFeather, 255, 0);
  if P = nil then
  begin
    V.VDensity := 255;
    V.VFeather := 0;
  end;
end;

procedure MakeFrame(G: TImgObject; S: Integer; const R: TIntRect; Width: Double; Align: Integer;
  const Color: TPixel);
var
  F: TFrame;
  St: TVecStrokeStyle;
begin
  F := TFrame.Create;
  F.Shape := S;
  if S = FrameEllipse then F.GroupType := 3 else F.GroupType := 1;
  F.Color := Color;
  F.Color.A := 255;
  SetObjFrame(G, F);
  SetFrameRect(G, R);
  G.BlendMode := bmPassThrough;
  St.Present := True;
  St.Enabled := Width > 0;
  St.FillEnabled := True;
  if Width > 0 then St.Width := Width else St.Width := 1;
  St.Align := EnsureRange(Align, 0, 2);
  St.Cap := 0;
  St.Join := 0;
  St.MiterLimit := 100;
  St.Opacity := 100;
  FrameDropKeptPath(G);
  AttachPath(G, S, R, St, True);
end;

procedure SetFrameShape(G: TImgObject; S: Integer; const R: TIntRect);
var
  F: TFrame;
  V: TVecShape;
  St: TVecStrokeStyle;
begin
  F := ObjFrame(G);
  if F = nil then Exit;
  V := FramePath(G);
  FillChar(St, SizeOf(St), 0);
  if V <> nil then St := V.Stroke;
  F.Shape := S;
  if (S = FrameEllipse) and (F.GroupType = 1) then F.GroupType := 3
  else if (S = FrameRect_) and (F.GroupType = 3) then F.GroupType := 1;
  SetFrameRect(G, R);
  FrameDropKeptPath(G);
  AttachPath(G, S, R, St, V <> nil);
end;

{ ---- PSD ---- }

function ReadDesc(const D: TBytes; Ofs, Len: Integer): TPsdDesc;
var
  P: Integer;
begin
  Result := nil;
  if (Len < 8) or (PdU32(D, Ofs) <> 16) then Exit;
  P := Ofs + 4;
  try
    Result := PsdReadDescriptor(D, P, Ofs + Len);
  except
    on E: Exception do Result := nil;
  end;
end;

function FirstBlock(const K: TBytes; const AKey: string; out Ofs, Len: Integer): Boolean;
var
  I: Integer;
  Sig, Key: string;
begin
  Result := False;
  I := 0;
  while PsdKeepBlock(K, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if Key = AKey then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

(* keyOriginType of the path's origination ('vogk'): 1 rectangle, 5 ellipse; -1 *)
function OriginType(const K: TBytes): Integer;
var
  Ofs, Len, P: Integer;
  D, L, E: TPsdDesc;
begin
  Result := -1;
  if not FirstBlock(K, 'vogk', Ofs, Len) or (Len < 12) then Exit;
  (* version 1, then descriptor version 16 *)
  if PdU32(K, Ofs + 4) <> 16 then Exit;
  P := Ofs + 8;
  try
    D := PsdReadDescriptor(K, P, Ofs + Len);
  except
    on E: Exception do Exit;
  end;
  try
    L := D.GetList('keyDescriptorList');
    if (L <> nil) and (L.Count > 0) then
    begin
      E := L[0];
      Result := Round(E.GetNum('keyOriginType', -1));
    end;
  finally
    D.Free;
  end;
end;

procedure PsdFrameSetup(Doc: TImgDocument; O: TImgObject; const FrgbBlocks, GlobalKeep: TBytes;
  Mode: Integer; var Reasons: string);
var
  F: TFrame;
  Ofs, Len, I, T: Integer;
  Sig, Key: string;
  D, R: TPsdDesc;
  K: TBytes;
  V: TVecShape;
  Ink: TCmykInk; (* cmyk13 *)
begin
  F := TFrame.Create;
  F.Frgb := Copy(FrgbBlocks, 0, Length(FrgbBlocks));
  F.Rect := IntRect(0, 0, 0, 0);
  if FirstBlock(FrgbBlocks, 'frgb', Ofs, Len) then
  begin
    D := ReadDesc(FrgbBlocks, Ofs, Len);
    if D <> nil then
      try
        R := D.GetObj('framedGroupRect');
        if R <> nil then
          F.Rect := IntRect(Round(R.GetNum('Left', 0)), Round(R.GetNum('Top ', 0)),
            Round(R.GetNum('Rght', 0)), Round(R.GetNum('Btom', 0)));
        F.GroupType := Round(D.GetNum('framedGroupType', 1));
      finally
        D.Free;
      end;
  end;
  F.OrgX := O.Left;
  F.OrgY := O.Top;
  T := OriginType(O.PsdKeep);
  if (T = 5) or ((T < 0) and (F.GroupType = 3)) then F.Shape := FrameEllipse else F.Shape := FrameRect_;
  (* the stroke: its content and dashes; the block moves to the frame *)
  if FirstBlock(O.PsdKeep, 'vstk', Ofs, Len) then
  begin
    PsdKeepAdd(F.Vstk, '8BIM', 'vstk', O.PsdKeep, Ofs, Len);
    F.Content := PsdStrokeContentEffect(Doc, O.PsdKeep, GlobalKeep);
    if F.Content <> nil then
    begin
      F.Mode := F.Content.Mode;
      F.Content.Mode := bmNormal;
      F.Content.Opacity := 100;
      if F.Content.Kind = fxColorOverlay then
      begin
        F.Color := F.Content.Color;
        F.Color.A := 255;
      end;
    end;
    PsdStrokeDashes(O.PsdKeep, F.Dashes, F.DashOffset);
    K := nil;
    I := 0;
    while PsdKeepBlock(O.PsdKeep, I, Sig, Key, Ofs, Len) do
    begin
      Inc(I);
      if Key <> 'vstk' then PsdKeepAdd(K, Sig, Key, O.PsdKeep, Ofs, Len);
    end;
    O.PsdKeep := K;
    PsdKeepSeal(O);
  end;
  SetObjFrame(O, F);
  F.ReadSig := FrameSig(O);
  V := FramePath(O);
  (* ---- cmyk13 ---- a colour stroke is drawn in its own inks by the CMYK
     compositor (ImgCmykComp); a gradient or pattern stroke is separated
     from its RGB pixels *)
  if (Mode = 4) and (V <> nil) and VecHasStroke(V) and
    not ((F.Content <> nil) and (F.Content.Kind = fxColorOverlay) and CmykStrokeColourInk(F.Vstk, Ink)) then
    PsdAddReason(Reasons, 'gradient and pattern frame strokes in CMYK files: inks rebuilt from RGB');
  (* ---- end cmyk13 ---- *)
end;

function Be32(V: Cardinal): TBytes;
begin
  Result := nil;
  SetLength(Result, 4);
  Result[0] := (V shr 24) and $FF;
  Result[1] := (V shr 16) and $FF;
  Result[2] := (V shr 8) and $FF;
  Result[3] := V and $FF;
end;

function DescBlock(Desc: TPsdDesc): TBytes;
var
  B: TBytes;
  N: Integer;
begin
  B := PsdWriteDescriptor(Desc);
  Result := Be32(16);
  N := Length(Result);
  SetLength(Result, N + Length(B));
  if Length(B) > 0 then Move(B[0], Result[N], Length(B));
  while Length(Result) mod 4 <> 0 do
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := 0;
  end;
end;

function FrgbBlock(O: TImgObject; F: TFrame): TBytes;
var
  Ofs, Len: Integer;
  D, R: TPsdDesc;
  FR: TIntRect;
begin
  D := nil;
  if FirstBlock(F.Frgb, 'frgb', Ofs, Len) then D := ReadDesc(F.Frgb, Ofs, Len);
  if D = nil then
  begin
    D := NewPsdObject('framedGroup');
    D.SetObj('framedGroupRect', 'classFloatRect');
    D.SetLong('framedGroupType', F.GroupType);
    D.SetBool('LockPPI', False);
    D.SetDouble('PreferredResolution', 300);
    D.SetText('SavedIteratedName', '');
  end;
  try
    FR := FrameRectOf(O);
    R := D.GetObj('framedGroupRect');
    if R = nil then R := D.SetObj('framedGroupRect', 'classFloatRect');
    R.SetDouble('Top ', FR.Top);
    R.SetDouble('Left', FR.Left);
    R.SetDouble('Btom', FR.Bottom);
    R.SetDouble('Rght', FR.Right);
    D.SetLong('framedGroupType', F.GroupType);
    Result := DescBlock(D);
  finally
    D.Free;
  end;
end;

function VstkBlock(Doc: TImgDocument; O: TImgObject; F: TFrame; V: TVecShape): TBytes;
var
  Ofs, Len: Integer;
  D, C, Clr: TPsdDesc;
begin
  D := nil;
  if FirstBlock(F.Vstk, 'vstk', Ofs, Len) then D := ReadDesc(F.Vstk, Ofs, Len);
  if D = nil then
  begin
    D := NewPsdObject('strokeStyle');
    D.SetLong('strokeStyleVersion', 2);
  end;
  try
    D.SetBool('strokeEnabled', V.Stroke.Enabled);
    D.SetBool('fillEnabled', True);
    D.SetUnit('strokeStyleLineWidth', '#Pxl', V.Stroke.Width);
    if D.Find('strokeStyleLineDashOffset') = nil then D.SetUnit('strokeStyleLineDashOffset', '#Pnt', 0);
    D.SetDouble('strokeStyleMiterLimit', V.Stroke.MiterLimit);
    D.SetEnum('strokeStyleLineCapType', 'strokeStyleLineCapType', CapPs[EnsureRange(V.Stroke.Cap, 0, 2)]);
    D.SetEnum('strokeStyleLineJoinType', 'strokeStyleLineJoinType', JoinPs[EnsureRange(V.Stroke.Join, 0, 2)]);
    D.SetEnum('strokeStyleLineAlignment', 'strokeStyleLineAlignment', AlignPs[EnsureRange(V.Stroke.Align, 0, 2)]);
    if D.Find('strokeStyleScaleLock') = nil then D.SetBool('strokeStyleScaleLock', False);
    if D.Find('strokeStyleStrokeAdjust') = nil then D.SetBool('strokeStyleStrokeAdjust', False);
    if D.Find('strokeStyleLineDashSet') = nil then D.SetList('strokeStyleLineDashSet');
    if D.Find('strokeStyleBlendMode') = nil then D.SetEnum('strokeStyleBlendMode', 'BlnM', 'Nrml');
    D.SetUnit('strokeStyleOpacity', '#Prc', V.Stroke.Opacity);
    if F.Content = nil then
    begin
      (* a colour of our own *)
      C := D.SetObj('strokeStyleContent', 'solidColorLayer');
      Clr := C.SetObj('Clr ', 'RGBC');
      Clr.SetDouble('Rd  ', F.Color.R);
      Clr.SetDouble('Grn ', F.Color.G);
      Clr.SetDouble('Bl  ', F.Color.B);
    end
    else if D.GetObj('strokeStyleContent') = nil then
    begin
      C := D.SetObj('strokeStyleContent', 'solidColorLayer');
      PsdContentToDesc(Doc, F.Content, C);
    end;
    if D.Find('strokeStyleResolution') = nil then D.SetDouble('strokeStyleResolution', Max(Doc.DPI, 1));
    Result := DescBlock(D);
  finally
    D.Free;
  end;
end;

function PsdFrameBlocks(Doc: TImgDocument; O: TImgObject): TBytes;
var
  F: TFrame;
  V: TVecShape;
  B: TBytes;
begin
  Result := nil;
  F := ObjFrame(O);
  if (F = nil) or not O.IsGroup then Exit;
  V := FramePath(O);
  if (F.ReadSig <> '') and (F.ReadSig = FrameSig(O)) and (Length(F.Frgb) > 0) then
  begin
    (* unchanged: the blocks as they were read *)
    Result := Copy(F.Frgb, 0, Length(F.Frgb));
    if Length(F.Vstk) > 0 then
    begin
      SetLength(Result, Length(Result) + Length(F.Vstk) - 8);
      Move(F.Vstk[8], Result[Length(Result) - (Length(F.Vstk) - 8)], Length(F.Vstk) - 8);
    end;
    Exit;
  end;
  if V <> nil then
  begin
    B := VstkBlock(Doc, O, F, V);
    PsdKeepAdd(Result, '8BIM', 'vstk', B, 0, Length(B));
  end;
  B := FrgbBlock(O, F);
  PsdKeepAdd(Result, '8BIM', 'frgb', B, 0, Length(B));
end;

{ ---- .fxp ---- }

procedure WrU32(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B, 4);
end;

function RdU32(const D: TBytes; P: Integer): Cardinal;
begin
  Result := Cardinal(D[P]) or (Cardinal(D[P + 1]) shl 8) or (Cardinal(D[P + 2]) shl 16) or
    (Cardinal(D[P + 3]) shl 24);
end;

procedure WrBytes(S: TStream; const B: TBytes);
begin
  WrU32(S, Cardinal(Length(B)));
  if Length(B) > 0 then S.WriteBuffer(B[0], Length(B));
end;

procedure SaveFrameChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  F: TFrame;
  B: array[0..5] of Byte;
  U: UTF8String;
  T: TBytes;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    F := ObjFrame(Doc[I]);
    if (F = nil) or not Doc[I].IsGroup then Continue;
    WrU32(Data, Cardinal(I));
    B[0] := F.Shape;
    B[1] := Ord(F.Content <> nil);
    Data.WriteBuffer(B, 2);
    WrU32(Data, Cardinal(F.Rect.Left));
    WrU32(Data, Cardinal(F.Rect.Top));
    WrU32(Data, Cardinal(F.Rect.Right));
    WrU32(Data, Cardinal(F.Rect.Bottom));
    WrU32(Data, Cardinal(F.OrgX));
    WrU32(Data, Cardinal(F.OrgY));
    WrU32(Data, Cardinal(F.GroupType));
    B[0] := F.Color.R;
    B[1] := F.Color.G;
    B[2] := F.Color.B;
    B[3] := F.Color.A;
    B[4] := Ord(F.Mode);
    Data.WriteBuffer(B, 5);
    WrBytes(Data, F.Frgb);
    WrBytes(Data, F.Vstk);
    U := UTF8String(F.ReadSig);
    T := nil;
    SetLength(T, Length(U));
    if Length(U) > 0 then Move(U[1], T[0], Length(U));
    WrBytes(Data, T);
  end;
end;

procedure LoadFrameChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, Idx, N: Integer;
  F: TFrame;
  FromVstk: Boolean;
  U: UTF8String;

  function TakeBytes(out B: TBytes): Boolean;
  begin
    B := nil;
    Result := False;
    if P + 4 > E then Exit;
    N := Integer(RdU32(Data, P));
    Inc(P, 4);
    if (N < 0) or (N > E - P) then Exit;
    B := Copy(Data, P, N);
    Inc(P, N);
    Result := True;
  end;

var
  T: TBytes;
begin
  P := Ofs;
  E := Ofs + Len;
  while P + 39 <= E do
  begin
    Idx := Integer(RdU32(Data, P));
    F := TFrame.Create;
    try
      F.Shape := EnsureRange(Data[P + 4], 0, 1);
      FromVstk := Data[P + 5] <> 0;
      F.Rect := IntRect(Integer(RdU32(Data, P + 6)), Integer(RdU32(Data, P + 10)),
        Integer(RdU32(Data, P + 14)), Integer(RdU32(Data, P + 18)));
      F.OrgX := Integer(RdU32(Data, P + 22));
      F.OrgY := Integer(RdU32(Data, P + 26));
      F.GroupType := Integer(RdU32(Data, P + 30));
      F.Color := MakePixel(Data[P + 34], Data[P + 35], Data[P + 36], Data[P + 37]);
      if Integer(Data[P + 38]) <= Ord(High(TBlendMode)) then F.Mode := TBlendMode(Data[P + 38]);
      P := P + 39;
      if not TakeBytes(F.Frgb) or not TakeBytes(F.Vstk) or not TakeBytes(T) then Exit;
      SetLength(U, Length(T));
      if Length(T) > 0 then Move(T[0], U[1], Length(T));
      F.ReadSig := string(U);
      if FromVstk and (Length(F.Vstk) > 0) then
      begin
        F.Content := PsdStrokeContentEffect(Doc, F.Vstk, Doc.PsdGlobalKeep);
        if F.Content <> nil then
        begin
          F.Content.Mode := bmNormal;
          F.Content.Opacity := 100;
        end;
        PsdStrokeDashes(F.Vstk, F.Dashes, F.DashOffset);
      end;
      if (Idx >= 0) and (Idx < Doc.Count) and Doc[Idx].IsGroup then
      begin
        SetObjFrame(Doc[Idx], F);
        F := nil;
      end;
    finally
      F.Free;
    end;
  end;
end;

initialization
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;
  FramePrepareHook := FramePrepare;
  FrameStroke8Hook := HookStroke8;
  FrameStroke16Hook := HookStroke16;
  FrameBoundsHook := HookBounds;
  CmykFrameStrokeHook := HookCmykStroke; (* cmyk13 *)
  RegisterFxpLateChunk('FRMG', SaveFrameChunk, LoadFrameChunk); (* after the groups exist *)

finalization
  FramePrepareHook := nil;
  FrameStroke8Hook := nil;
  FrameStroke16Hook := nil;
  FrameBoundsHook := nil;
  CmykFrameStrokeHook := nil; (* cmyk13 *)
  FreeAndNil(GLock);

end.
