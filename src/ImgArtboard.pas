unit ImgArtboard;

(*
  FMXPaint - artboards (shapemask workstream).

  A Photoshop artboard is a layer group with an artboard record (the layer
  block 'artb'; 'artd' and 'abdd' are other spellings of the same data):
  a rectangle in the document and a background. Photoshop draws an
  artboard as its group, over the background, cut to the rectangle:

    inside the rectangle: the background (artboardBackgroundType 1 white,
      2 black, 3 transparent, 4 the colour 'Clr '), then the group's layers
      over it;
    outside it: nothing of the artboard (its layers are cut off there).

  Here an artboard is a group (TImgGroup) whose TImgObject.Artboard holds a
  TArtboard. The compositors draw it as a group: they paint the background
  into the group's buffer before its layers (ArtboardPaintBg8 / 16; a
  pass-through group's buffer is the backdrop, so the background covers it
  inside the rectangle) and apply the rectangle as part of the group's
  mask (ArtboardMaskOn, from ImgMaskFx.MaskFxOn: the rectangle x the
  group's own mask), so outside the rectangle the backdrop stays as it
  was. The effective mask is kept on the TArtboard, rebuilt under a lock
  when what it was built from changes, so bands rendering at once read one
  finished mask.

  Files:
    PSD: the 'artb' / 'artd' / 'abdd' blocks are read into the TArtboard
      (PsdArtboardRead) and written back (PsdArtboardBlocks): byte for byte
      while unchanged, else the descriptor with the new rectangle and
      background (keys this unit does not model stay). An artboard made
      here gets a new 'artb' block.
    .fxp chunk 'ARTC' (smartui; only for artboards that do not clip):
      u32 index, u8 0.
    .fxp chunk 'ARTB' (only when some object is an artboard): per artboard
      u32 index, i32 left, top, right, bottom, u8 background type, u8 R,
      G, B, u32 n + n bytes of the PSD blocks (keep list; may be 0).

  Macro commands (in ImgShapeMaskCmd, which no engine unit uses, so that
  ImgMacro is set up before they register; undo through the host):
    object.artboard-set [index=] [rect=x,y,w,h]
                        [background=white|black|transparent|color]
                        [color=#rrggbb] [off=true]
        makes a group an artboard (rect: default the group's contents, or
        the canvas) or changes one; off=true turns it back into a plain
        group.
  Query:
    object.artboard-get [index=]
        {"ok":true,"index":..,"artboard":true|false,"rect":{x,y,width,
         height},"background":"white|black|transparent|color",
         "color":"#rrggbb"} and, without an index, "artboards":[indices].

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit;

const
  ArtBgWhite = 1;
  ArtBgBlack = 2;
  ArtBgTransparent = 3;
  ArtBgColor = 4;

type
  (* ---- frame12 ---- an artboard's own guide: Pos counts from the
     artboard's left (vertical) or top (horizontal) edge *)
  TArtGuide = record
    Vertical: Boolean;
    Pos: Double;
  end;
  TArtGuideArray = array of TArtGuide;
  TArtIntArray = array of Integer;
  (* ---- end frame12 ---- *)

  TArtboard = class(TImgObjectExtra)
  public
    Rect: TIntRect;      (* document, while the group is at OrgX, OrgY *)
    OrgX, OrgY: Integer; (* the group's Left / Top then: it moves with the group *)
    BgType: Integer;     (* ArtBgWhite .. ArtBgColor *)
    Color: TPixel;       (* the background colour of ArtBgColor *)
    (* the PSD blocks it was read from (a keep list), and what they said *)
    Blocks: TBytes;
    ReadRect: TIntRect;
    ReadBg: Integer;
    ReadColor: TPixel;
    (* the effective mask (ArtboardMaskOn) and what it was built from *)
    MaskCache: TObject;
    MaskKey: string;
    (* ---- smartui: False shows the layers outside the rectangle too
       (the background stays inside it). FMXPaint only: saved in the
       .fxp chunk 'ARTC'; a PSD keeps Photoshop's artboard blocks, and
       Photoshop always clips. ---- *)
    Clip: Boolean;
    (* ---- frame12 ---- the size preset it was made from ('artboardPresetName';
       '' = none) and its own guides ('guideIndeces': indices into the
       document's guides, resource 1032; ImgPsdGuides reads and writes
       them). ReadPreset / ReadGuides: what the blocks said (unchanged:
       written back byte for byte); GuideIdx: the indices read;
       WriteIdx: the indices the guide resource being written gives them. *)
    PresetName: string;
    ReadPreset: string;
    Guides: TArtGuideArray;
    ReadGuides: TArtGuideArray;
    GuideIdx: TArtIntArray;
    WriteIdx: TArtIntArray;
    (* ---- end frame12 ---- *)
    constructor Create;
    destructor Destroy; override;
    function CloneExtra: TImgObjectExtra; override;
    function IsActive: Boolean; override;
    (* the background's colour; False when it is transparent *)
    function Background(out P: TPixel): Boolean;
  end;

(* O's artboard (nil when O is not one) *)
function ObjArtboard(O: TImgObject): TArtboard;
(* the artboard's rectangle in the document now (it moves with its group) *)
function ArtRect(O: TImgObject): TIntRect;
procedure SetArtRect(O: TImgObject; const R: TIntRect);
(* makes O an artboard of A (owned; nil turns it back into a group) *)
procedure SetObjArtboard(O: TImgObject; A: TArtboard);
function ArtBgName(T: Integer): string;
function ArtBgFromName(const S: string): Integer;
(* ---- frame12 ---- the artboard's guides as they were read / are now
   the same *)
function ArtGuidesSame(const A, B: TArtGuideArray): Boolean;
(* ---- end frame12 ---- *)

(* ---- compositing ---- *)
(* paints the background of artboard O into Buf (Buf pixel (x, y) is
   document (x + BL, y + BT)) inside its rectangle, over what is there *)
procedure ArtboardPaintBg8(O: TImgObject; Buf: TRaster; BL, BT: Integer);
procedure ArtboardPaintBg16(O: TImgObject; Buf: TRaster16; BL, BT: Integer);
(* the mask the compositors apply to artboard O: its rectangle x M (M: the
   group's own effective mask or nil); owned by the artboard. M itself
   when O is not an artboard. *)
function ArtboardMaskOn(O: TImgObject; M: TLayerMask): TLayerMask;

(* ---- PSD ---- *)
(* True for the layer block keys of an artboard *)
function PsdIsArtboardKey(const Key: string): Boolean;
(* O (a group) gets the artboard the blocks (a keep list) describe; False
   when they say nothing readable (the blocks are kept anyway) *)
function PsdArtboardRead(O: TImgObject; const Blocks: TBytes): Boolean;
(* the blocks to write for O (a keep list; nil when O is no artboard) *)
function PsdArtboardBlocks(O: TImgObject): TBytes;

(* ---- .fxp ---- *)
procedure SaveArtboardChunk(Doc: TImgDocument; Data: TStream);
procedure LoadArtboardChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);

const
  ArtboardSetId = 'object.artboard-set';
  ArtboardGetId = 'object.artboard-get';

implementation

uses
  ImgFile, ImgUndo, ImgPsdDesc, ImgPsdLayers;

var
  GLock: TMultiReadExclusiveWriteSynchronizer;

{ ---- TArtboard ---- }

constructor TArtboard.Create;
begin
  inherited Create;
  BgType := ArtBgWhite;
  Color := MakePixel(255, 255, 255, 255);
  ReadBg := -1;
  Clip := True; (* smartui *)
end;

destructor TArtboard.Destroy;
begin
  MaskCache.Free;
  inherited;
end;

function TArtboard.CloneExtra: TImgObjectExtra;
var
  A: TArtboard;
begin
  A := TArtboard.Create;
  A.Rect := Rect;
  A.OrgX := OrgX;
  A.OrgY := OrgY;
  A.BgType := BgType;
  A.Color := Color;
  A.Blocks := Copy(Blocks, 0, Length(Blocks));
  A.ReadRect := ReadRect;
  A.ReadBg := ReadBg;
  A.ReadColor := ReadColor;
  A.Clip := Clip; (* smartui *)
  (* ---- frame12 ---- *)
  A.PresetName := PresetName;
  A.ReadPreset := ReadPreset;
  A.Guides := Copy(Guides, 0, Length(Guides));
  A.ReadGuides := Copy(ReadGuides, 0, Length(ReadGuides));
  A.GuideIdx := Copy(GuideIdx, 0, Length(GuideIdx));
  (* ---- end frame12 ---- *)
  Result := A;
end;

function TArtboard.IsActive: Boolean;
begin
  Result := True;
end;

function TArtboard.Background(out P: TPixel): Boolean;
begin
  case BgType of
    ArtBgBlack: P := MakePixel(0, 0, 0, 255);
    ArtBgTransparent: P := MakePixel(0, 0, 0, 0);
    ArtBgColor: P := MakePixel(Color.R, Color.G, Color.B, 255);
  else
    P := MakePixel(255, 255, 255, 255);
  end;
  Result := BgType <> ArtBgTransparent;
end;

function ObjArtboard(O: TImgObject): TArtboard;
begin
  Result := nil;
  if (O <> nil) and (O.Artboard is TArtboard) then Result := TArtboard(O.Artboard);
end;

function ArtRect(O: TImgObject): TIntRect;
var
  A: TArtboard;
  DX, DY: Integer;
begin
  A := ObjArtboard(O);
  if A = nil then
  begin
    Result := IntRect(0, 0, 0, 0);
    Exit;
  end;
  DX := O.Left - A.OrgX;
  DY := O.Top - A.OrgY;
  Result := IntRect(A.Rect.Left + DX, A.Rect.Top + DY, A.Rect.Right + DX, A.Rect.Bottom + DY);
end;

procedure SetArtRect(O: TImgObject; const R: TIntRect);
var
  A: TArtboard;
begin
  A := ObjArtboard(O);
  if A = nil then Exit;
  A.Rect := R;
  A.OrgX := O.Left;
  A.OrgY := O.Top;
end;

procedure SetObjArtboard(O: TImgObject; A: TArtboard);
begin
  if O.Artboard = A then Exit;
  O.Artboard.Free;
  O.Artboard := A;
end;

function ArtBgName(T: Integer): string;
begin
  case T of
    ArtBgBlack: Result := 'black';
    ArtBgTransparent: Result := 'transparent';
    ArtBgColor: Result := 'color';
  else
    Result := 'white';
  end;
end;

function ArtBgFromName(const S: string): Integer;
var
  L: string;
begin
  L := LowerCase(Trim(S));
  if L = 'black' then Result := ArtBgBlack
  else if L = 'transparent' then Result := ArtBgTransparent
  else if (L = 'color') or (L = 'colour') or (L = 'other') then Result := ArtBgColor
  else if L = 'white' then Result := ArtBgWhite
  else Result := 0;
end;

(* ---- frame12 ---- *)
function ArtGuidesSame(const A, B: TArtGuideArray): Boolean;
var
  I: Integer;
begin
  Result := Length(A) = Length(B);
  if not Result then Exit;
  for I := 0 to High(A) do
    if (A[I].Vertical <> B[I].Vertical) or (Abs(A[I].Pos - B[I].Pos) > 1e-6) then
    begin
      Result := False;
      Exit;
    end;
end;
(* ---- end frame12 ---- *)

{ ---- compositing ---- }

procedure ArtboardPaintBg8(O: TImgObject; Buf: TRaster; BL, BT: Integer);
var
  A: TArtboard;
  P: TPixel;
  R: TIntRect;
  X, Y: Integer;
  D: PPixel;
begin
  A := ObjArtboard(O);
  if (A = nil) or not A.Background(P) then Exit;
  R := ArtRect(O);
  R := IntersectIntRect(IntRect(R.Left - BL, R.Top - BT, R.Right - BL, R.Bottom - BT),
    Buf.BoundsRect);
  for Y := R.Top to R.Bottom - 1 do
  begin
    D := Buf.PixelPtr(R.Left, Y);
    for X := R.Left to R.Right - 1 do
    begin
      D^ := P; (* opaque: over anything is the colour itself *)
      Inc(D);
    end;
  end;
end;

procedure ArtboardPaintBg16(O: TImgObject; Buf: TRaster16; BL, BT: Integer);
var
  A: TArtboard;
  P: TPixel;
  Q: TPixel16;
  R: TIntRect;
  X, Y: Integer;
  D: PPixel16;
begin
  A := ObjArtboard(O);
  if (A = nil) or not A.Background(P) then Exit;
  Q.R := P.R * 257;
  Q.G := P.G * 257;
  Q.B := P.B * 257;
  Q.A := 65535;
  R := ArtRect(O);
  R := IntersectIntRect(IntRect(R.Left - BL, R.Top - BT, R.Right - BL, R.Bottom - BT),
    IntRect(0, 0, Buf.Width, Buf.Height));
  for Y := R.Top to R.Bottom - 1 do
  begin
    D := Buf.PixelPtr(R.Left, Y);
    for X := R.Left to R.Right - 1 do
    begin
      D^ := Q;
      Inc(D);
    end;
  end;
end;

function MaskKeyOf(const AR: TIntRect; M: TLayerMask): string;
var
  N: Integer;
  H: UInt64;
begin
  Result := Format('%d,%d,%d,%d', [AR.Left, AR.Top, AR.Right, AR.Bottom]);
  if M <> nil then
  begin
    H := 0;
    N := M.Raster.Width * M.Raster.Height * 4;
    if N > 0 then H := HashMemory(M.Raster.PixelPtr(0, 0), N);
    Result := Result + Format('|%d,%d,%d,%d,%d,%d', [M.Left, M.Top, M.Raster.Width, M.Raster.Height,
      M.DefaultColor, Ord(M.Enabled)]) + '|' + IntToHex(H, 16);
  end;
end;

function BuildMask(const AR: TIntRect; M: TLayerMask): TLayerMask;
var
  W, H, X, Y: Integer;
  V: Byte;
  P: PPixel;
begin
  W := Max(0, RectWidth(AR));
  H := Max(0, RectHeight(AR));
  Result := TLayerMask.CreateMask(W, H, 255);
  Result.Name := 'Artboard';
  Result.Left := AR.Left;
  Result.Top := AR.Top;
  Result.DefaultColor := 0;
  Result.Linked := False;
  if M = nil then Exit;
  for Y := 0 to H - 1 do
  begin
    P := Result.Raster.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      V := M.ValueAt(X + AR.Left, Y + AR.Top);
      P^ := MakePixel(V, V, V, 255);
      Inc(P);
    end;
  end;
end;

function ArtboardMaskOn(O: TImgObject; M: TLayerMask): TLayerMask;
var
  A: TArtboard;
  Key: string;
begin
  Result := M;
  A := ObjArtboard(O);
  if (A = nil) or not A.Clip then Exit; (* smartui: not clipped: the group's own mask *)
  Key := MaskKeyOf(ArtRect(O), M);
  Result := nil;
  GLock.BeginRead;
  try
    if (A.MaskCache <> nil) and (A.MaskKey = Key) then Result := TLayerMask(A.MaskCache);
  finally
    GLock.EndRead;
  end;
  if Result <> nil then Exit;
  GLock.BeginWrite;
  try
    if (A.MaskCache = nil) or (A.MaskKey <> Key) then
    begin
      FreeAndNil(A.MaskCache);
      A.MaskCache := BuildMask(ArtRect(O), M);
      A.MaskKey := Key;
    end;
    Result := TLayerMask(A.MaskCache);
  finally
    GLock.EndWrite;
  end;
end;

{ ---- PSD ---- }

function PsdIsArtboardKey(const Key: string): Boolean;
begin
  Result := (Key = 'artb') or (Key = 'artd') or (Key = 'abdd');
end;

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

function DescToArtboard(Desc: TPsdDesc; A: TArtboard): Boolean;
var
  R, C: TPsdDesc;
  I: Integer; (* frame12 *)
begin
  Result := False;
  R := Desc.GetObj('artboardRect');
  if R = nil then Exit;
  A.Rect := IntRect(Round(R.GetNum('Left', 0)), Round(R.GetNum('Top ', 0)),
    Round(R.GetNum('Rght', 0)), Round(R.GetNum('Btom', 0)));
  A.BgType := Round(Desc.GetNum('artboardBackgroundType', ArtBgWhite));
  if (A.BgType < ArtBgWhite) or (A.BgType > ArtBgColor) then A.BgType := ArtBgWhite;
  C := Desc.GetObj('Clr ');
  if C <> nil then
    A.Color := MakePixel(EnsureRange(Round(C.GetNum('Rd  ', 255)), 0, 255),
      EnsureRange(Round(C.GetNum('Grn ', 255)), 0, 255), EnsureRange(Round(C.GetNum('Bl  ', 255)), 0, 255), 255);
  (* ---- frame12 ---- the preset's name and the guides' indices *)
  A.PresetName := Trim(string(Desc.GetText('artboardPresetName', '')));
  R := Desc.GetList('guideIndeces');
  A.GuideIdx := nil;
  if R <> nil then
    for I := 0 to R.Count - 1 do
    begin
      SetLength(A.GuideIdx, Length(A.GuideIdx) + 1);
      if R[I].Kind in [dkLong, dkLargeInt] then A.GuideIdx[High(A.GuideIdx)] := Integer(R[I].Int)
      else A.GuideIdx[High(A.GuideIdx)] := Round(R[I].Num);
    end;
  (* ---- end frame12 ---- *)
  Result := True;
end;

function PsdArtboardRead(O: TImgObject; const Blocks: TBytes): Boolean;
var
  A: TArtboard;
  I, Ofs, Len: Integer;
  Sig, Key: string;
  D: TPsdDesc;
begin
  Result := False;
  A := TArtboard.Create;
  A.Blocks := Copy(Blocks, 0, Length(Blocks));
  I := 0;
  while not Result and PsdKeepBlock(Blocks, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if not PsdIsArtboardKey(Key) then Continue;
    D := ReadDesc(Blocks, Ofs, Len);
    if D = nil then Continue;
    try
      Result := DescToArtboard(D, A);
    finally
      D.Free;
    end;
  end;
  A.OrgX := O.Left;
  A.OrgY := O.Top;
  if Result then
  begin
    A.ReadRect := A.Rect;
    A.ReadBg := A.BgType;
    A.ReadColor := A.Color;
    A.ReadPreset := A.PresetName; (* frame12 *)
  end
  else
    A.Rect := IntRect(0, 0, 0, 0);
  SetObjArtboard(O, A);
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

procedure ArtboardToDesc(A: TArtboard; const AR: TIntRect; Desc: TPsdDesc);
var
  R, C: TPsdDesc;
  I: Integer; (* frame12 *)
begin
  R := Desc.GetObj('artboardRect');
  if R = nil then R := Desc.SetObj('artboardRect', 'classFloatRect');
  R.SetDouble('Top ', AR.Top);
  R.SetDouble('Left', AR.Left);
  R.SetDouble('Btom', AR.Bottom);
  R.SetDouble('Rght', AR.Right);
  C := Desc.GetObj('Clr ');
  if C = nil then C := Desc.SetObj('Clr ', 'RGBC');
  C.SetDouble('Rd  ', A.Color.R);
  C.SetDouble('Grn ', A.Color.G);
  C.SetDouble('Bl  ', A.Color.B);
  Desc.SetLong('artboardBackgroundType', A.BgType);
  (* ---- frame12 ---- the preset's name and the guides' indices in the
     guide resource being written (ImgPsdGuides) *)
  Desc.SetText('artboardPresetName', UnicodeString(A.PresetName));
  R := Desc.SetList('guideIndeces');
  for I := 0 to High(A.WriteIdx) do
  begin
    C := TPsdDesc.Create(dkLong, 'long');
    C.Int := A.WriteIdx[I];
    R.Add(C);
  end;
  (* ---- end frame12 ---- *)
end;

function SameIntRect(const A, B: TIntRect): Boolean;
begin
  Result := (A.Left = B.Left) and (A.Top = B.Top) and (A.Right = B.Right) and (A.Bottom = B.Bottom);
end;

function SameColor(const P, Q: TPixel): Boolean;
begin
  Result := (P.R = Q.R) and (P.G = Q.G) and (P.B = Q.B);
end;

function PsdArtboardBlocks(O: TImgObject): TBytes;
var
  A: TArtboard;
  I, Ofs, Len: Integer;
  Sig, Key: string;
  D: TPsdDesc;
  B: TBytes;
  Done: Boolean;
begin
  Result := nil;
  A := ObjArtboard(O);
  if A = nil then Exit;
  (* unchanged: the blocks as they were read *)
  if (Length(A.Blocks) > 0) and (A.ReadBg >= 0) and SameIntRect(ArtRect(O), A.ReadRect) and
    (A.BgType = A.ReadBg) and SameColor(A.Color, A.ReadColor) and
    (A.PresetName = A.ReadPreset) and (Length(A.Guides) = 0) and (Length(A.GuideIdx) = 0) then (* frame12 *)
  begin
    Result := Copy(A.Blocks, 0, Length(A.Blocks));
    Exit;
  end;
  Done := False;
  I := 0;
  while PsdKeepBlock(A.Blocks, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    D := nil;
    if PsdIsArtboardKey(Key) then D := ReadDesc(A.Blocks, Ofs, Len);
    if (D <> nil) and (D.GetObj('artboardRect') <> nil) then
    begin
      try
        ArtboardToDesc(A, ArtRect(O), D);
        B := DescBlock(D);
      finally
        D.Free;
      end;
      PsdKeepAdd(Result, Sig, Key, B, 0, Length(B));
      Done := True;
    end
    else
    begin
      D.Free;
      PsdKeepAdd(Result, Sig, Key, A.Blocks, Ofs, Len);
    end;
  end;
  if not Done then
  begin
    D := NewPsdObject('artboard');
    try
      D.SetList('guideIndeces');
      D.SetText('artboardPresetName', '');
      ArtboardToDesc(A, ArtRect(O), D);
      B := DescBlock(D);
    finally
      D.Free;
    end;
    PsdKeepAdd(Result, '8BIM', 'artb', B, 0, Length(B));
  end;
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

procedure SaveArtboardChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  A: TArtboard;
  B: array[0..3] of Byte;
  R: TIntRect;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    A := ObjArtboard(Doc[I]);
    if (A = nil) or not Doc[I].IsGroup then Continue;
    R := ArtRect(Doc[I]);
    WrU32(Data, Cardinal(I));
    WrU32(Data, Cardinal(R.Left));
    WrU32(Data, Cardinal(R.Top));
    WrU32(Data, Cardinal(R.Right));
    WrU32(Data, Cardinal(R.Bottom));
    B[0] := A.BgType;
    B[1] := A.Color.R;
    B[2] := A.Color.G;
    B[3] := A.Color.B;
    Data.WriteBuffer(B, 4);
    WrU32(Data, Cardinal(Length(A.Blocks)));
    if Length(A.Blocks) > 0 then Data.WriteBuffer(A.Blocks[0], Length(A.Blocks));
  end;
end;

procedure LoadArtboardChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, Idx, N: Integer;
  A: TArtboard;
begin
  P := Ofs;
  E := Ofs + Len;
  while P + 28 <= E do
  begin
    Idx := Integer(RdU32(Data, P));
    N := Integer(RdU32(Data, P + 24));
    if (N < 0) or (N > E - P - 28) then Exit;
    if (Idx >= 0) and (Idx < Doc.Count) and Doc[Idx].IsGroup then
    begin
      A := TArtboard.Create;
      A.Rect := IntRect(Integer(RdU32(Data, P + 4)), Integer(RdU32(Data, P + 8)),
        Integer(RdU32(Data, P + 12)), Integer(RdU32(Data, P + 16)));
      A.OrgX := Doc[Idx].Left;
      A.OrgY := Doc[Idx].Top;
      A.BgType := Data[P + 20];
      if (A.BgType < ArtBgWhite) or (A.BgType > ArtBgColor) then A.BgType := ArtBgWhite;
      A.Color := MakePixel(Data[P + 21], Data[P + 22], Data[P + 23], 255);
      A.Blocks := Copy(Data, P + 28, N);
      (* the blocks describe the artboard as saved: written back unchanged
         while it stays so *)
      if N > 0 then
      begin
        A.ReadRect := A.Rect;
        A.ReadBg := A.BgType;
        A.ReadColor := A.Color;
      end;
      SetObjArtboard(Doc[Idx], A);
    end;
    Inc(P, 28 + N);
  end;
end;

(* ---- smartui: 'ARTC' - per artboard that does not clip: u32 index,
   u8 clip (0). Loaded after 'ARTB' (registered after it). ---- *)
procedure SaveArtClipChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  A: TArtboard;
  B: Byte;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    A := ObjArtboard(Doc[I]);
    if (A = nil) or A.Clip or not Doc[I].IsGroup then Continue;
    WrU32(Data, Cardinal(I));
    B := 0;
    Data.WriteBuffer(B, 1);
  end;
end;

procedure LoadArtClipChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, Idx: Integer;
  A: TArtboard;
begin
  P := Ofs;
  while P + 5 <= Ofs + Len do
  begin
    Idx := Integer(RdU32(Data, P));
    if (Idx >= 0) and (Idx < Doc.Count) then
    begin
      A := ObjArtboard(Doc[Idx]);
      if A <> nil then A.Clip := Data[P + 4] <> 0;
    end;
    Inc(P, 5);
  end;
end;
(* ---- end smartui ---- *)

initialization
  GLock := TMultiReadExclusiveWriteSynchronizer.Create;
  RegisterFxpLateChunk('ARTB', SaveArtboardChunk, LoadArtboardChunk); (* after the groups exist *)
  RegisterFxpLateChunk('ARTC', SaveArtClipChunk, LoadArtClipChunk); (* smartui: after 'ARTB' *)

finalization
  FreeAndNil(GLock);

end.
