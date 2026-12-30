unit ImgPsdVector;

(*
  FMXPaint - vector shapes of Photoshop shape layers: the path model, its
  PSD and .fxp forms, and its geometry for the layer effects.

  Model (TVecShape, TImgObject.VecShape)
  - Subpaths of Bezier knots (anchor, preceding and leaving control points)
    in pixels relative to the object's position when the path was attached,
    so moving the object moves its path. Each subpath is open or closed and
    has Photoshop's shape operation: -1 merges into the component before it,
    0 exclude (xor), 1 combine (union), 2 subtract, 3 intersect. The
    subpaths of one component are filled by the even-odd rule.
  - The vector mask flags (invert, not linked, disabled) and the initial
    fill rule record.
  - Photoshop's own stroke of the shape ('vstk' strokeStyle): enabled,
    width, alignment (inside / centre / outside), caps, joins, miter limit,
    opacity.
  - A signature of the object's pixels (raster size and bytes) taken when
    the path was attached: once the pixels change (painting, transforms,
    resampling) the path no longer describes them and is not used, the
    way Photoshop rasterises a shape that is painted on.

  PSD
  - 'vmsk' / 'vsms' (version, flags, 26-byte path records: selector 0/3
    subpath length + operation, 1/2/4/5 knots as 8.24 fixed-point
    fractions of the document height then width, 6 path fill rule,
    7 clipboard, 8 initial fill rule) and 'vstk' (version 16 + descriptor)
    are read from the blocks kept with the layer. The original blocks stay
    in TImgObject.PsdKeep and are written back unchanged while the object
    is unchanged; a moved shape gets a new 'vmsk' from the model
    (PsdVecBlock).

  .fxp chunk 'VSHP' (see SaveVecChunk): per object u32 index, u32 length,
  then version byte 1, the flags, the stroke style, the signature and the
  subpaths (little-endian doubles). Unknown versions are skipped.
  [vecshape] After the subpaths, an optional extension that
  version-1 readers ignore: u32 length (27), flags (bit 0: the path is a
  vector mask), i32 anchor x, y, u8 vector density, f64 vector feather,
  u8 user-mask density, f64 user-mask feather (the PSD mask parameters).

  Geometry (document pixels; a pixel (x, y) spans x..x+1, y..y+1)
  - Flattening: cubics to polylines within VecFlatTol pixels.
  - Inside test at a point: per component even-odd, components combined
    by their operations.
  - Exact area coverage of the filled shape (signed-area accumulation per
    component, folded even-odd, combined by the operations).
  - Signed distance (negative inside) from pixel centres to the shape's
    boundary: segments are cut where they cross one another and the
    pieces that do not separate inside from outside (the shared edges of
    a union, the part of a subtracted path outside the shape) are left
    out.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

type
  TVecKnot = record
    X, Y: Double;           (* anchor *)
    InX, InY: Double;       (* preceding control point *)
    OutX, OutY: Double;     (* leaving control point *)
    Linked: Boolean;
  end;
  TVecKnotArray = array of TVecKnot;

  TVecSubpath = record
    Closed: Boolean;
    Op: Integer;            (* -1 merge, 0 xor, 1 union, 2 subtract, 3 intersect *)
    Rest: TBytes;           (* the 20 bytes of the length record after the operation *)
    Knots: TVecKnotArray;
  end;
  TVecSubpathArray = array of TVecSubpath;

  TVecPoint = record
    X, Y: Double;
  end;
  TVecPointArray = array of TVecPoint;

  (* one flattened subpath *)
  TVecPoly = record
    Pts: TVecPointArray;    (* closed polygons do not repeat the first point *)
    Closed: Boolean;
    Comp: Integer;          (* component index *)
  end;
  TVecPolyArray = array of TVecPoly;

  TVecSeg = record
    X0, Y0, X1, Y1: Double;
    Comp: Integer;
  end;
  TVecSegArray = array of TVecSeg;
  TVecIntArray = array of Integer;
  TVecBoolArray = array of Boolean;
  TVecSingleArray = array of Single;

  TVecStrokeStyle = record
    Present: Boolean;       (* the file had a 'vstk' block *)
    Enabled: Boolean;
    FillEnabled: Boolean;
    Width: Double;          (* pixels *)
    Align: Integer;         (* 0 inside, 1 centre, 2 outside *)
    Cap: Integer;           (* 0 butt, 1 round, 2 square *)
    Join: Integer;          (* 0 miter, 1 round, 2 bevel *)
    MiterLimit: Double;
    Opacity: Double;        (* 0..100 *)
  end;

  TVecShape = class(TImgObjectExtra)
  private
    FPolys: TVecPolyArray;
    FCompOps: TVecIntArray;
    FNComp: Integer;
    FBound: TVecSegArray;
    FFlat: Boolean;
    FBoundDone: Boolean;
    procedure Flatten;
    procedure FindBoundary;
  public
    Key: string;            (* 'vmsk' or 'vsms' *)
    Version: Cardinal;
    Invert, NotLink, Disabled: Boolean;
    Head: TBytes;           (* the records before the first subpath (fill rules, clipboard) *)
    InitialFill: Boolean;   (* an initial fill rule record with a non-zero value *)
    Subpaths: TVecSubpathArray;
    Stroke: TVecStrokeStyle;
    SigW, SigH: Integer;    (* the pixels the path belongs to *)
    Sig: UInt64;
    (* ---- vecshape ---- the path as a vector mask of an ordinary layer or
       a group (ImgVecMask): IsMask, where an unlinked path stays (the
       object's position when it was attached), the vector and user mask
       densities (0..255, 255 = full) and feathers (pixels) of the layer's
       mask parameters; the effective mask built from them (not cloned) *)
    IsMask: Boolean;
    AnchorX, AnchorY: Integer;
    VDensity, UDensity: Byte;
    VFeather, UFeather: Double;
    MaskCache: TObject;
    MaskKey: string;
    MaskHash: UInt64;
    (* the shape's own stroke as a clipping base draws it over its clipped
       layers (ImgVecFill; not cloned) *)
    StrokeCache: TObject;
    StrokeKey: string;
    constructor Create;
    destructor Destroy; override;
    (* ---- end vecshape ---- *)
    function CloneExtra: TImgObjectExtra; override;
    function IsActive: Boolean; override;
    function Clone: TVecShape;
    (* drops the flattened geometry (after the knots change) *)
    procedure Changed;
    (* has a subpath that encloses something *)
    function HasArea: Boolean;
    function Polys: TVecPolyArray;
    (* inside the filled shape at (X, Y), path coordinates *)
    function Inside(X, Y: Double): Boolean;
    (* bounds of the flattened path, path coordinates; False when empty *)
    function Bounds(out X0, Y0, X1, Y1: Double): Boolean;
    (* the boundary pieces (path coordinates) *)
    function Boundary: TVecSegArray;
  end;

const
  VecFlatTol = 0.005;
  VecFar = 1e6;

(* ---- the object's path ---- *)
(* the object's path while it still describes the object's pixels; nil
   otherwise, or when the object has none or it is disabled *)
function ObjVecShape(O: TImgObject): TVecShape;
(* the object's path whatever its state (nil when none) *)
function ObjVecShapeRaw(O: TImgObject): TVecShape;
(* attaches V (owned by the object afterwards) and takes the signature of
   the object's pixels; nil removes the path *)
procedure SetObjVecShape(O: TImgObject; V: TVecShape);
function VecPixelSig(O: TImgObject): UInt64;

(* ---- PSD ---- *)
(* a 'vmsk' / 'vsms' block (data only) of a document of DocW x DocH, path
   coordinates relative to (OrgX, OrgY); nil when malformed *)
function PsdVecRead(const D: TBytes; Ofs, Len: Integer; const Key: string;
  DocW, DocH, OrgX, OrgY: Integer): TVecShape;
(* the 'vstk' block (data only) into V.Stroke *)
procedure PsdVecReadStroke(V: TVecShape; const D: TBytes; Ofs, Len: Integer);
(* the 'vmsk' / 'vsms' block data of V at (OrgX, OrgY) *)
function PsdVecBlock(V: TVecShape; DocW, DocH, OrgX, OrgY: Integer): TBytes;
(* reads the path and stroke from an object's kept PSD blocks (PsdKeep
   format) and attaches them; True when a path was attached *)
function PsdVecAttach(O: TImgObject; const Keep: TBytes; DocW, DocH: Integer): Boolean;
(* the shape's own stroke draws (enabled, with a width) *)
function VecHasStroke(V: TVecShape): Boolean;

(* ---- geometry over a pixel rectangle WR (document coordinates); the
   path's origin is at (OffX, OffY) in the document ---- *)
(* exact area of the filled shape in every pixel of WR, row by row *)
procedure VecCoverage(V: TVecShape; OffX, OffY: Double; const WR: TIntRect; var C: array of Single);
(* signed distance (negative inside) from every pixel centre of WR to the
   shape's boundary; exact within Reach, +-VecFar beyond *)
procedure VecSignedDistance(V: TVecShape; OffX, OffY: Double; const WR: TIntRect; Reach: Double;
  var D: array of Single);
(* coverage of the band of the path's outline between distances Lo and Hi
   (negative inside), as a stroke of that band; the stroke of the shape
   itself for its alignment and width *)
procedure VecStrokeCoverage(V: TVecShape; OffX, OffY: Double; const WR: TIntRect;
  var C: array of Single);

(* ---- .fxp ---- *)
function VecShapeToBytes(V: TVecShape): TBytes;
function VecShapeFromBytes(const B: TBytes; Ofs, Len: Integer): TVecShape;

implementation

uses
  ImgFile, ImgUndo, ImgPsdLayers, ImgPsdDesc;

{ ====================================================================== }
{ model                                                                  }
{ ====================================================================== }

function TVecShape.CloneExtra: TImgObjectExtra;
begin
  Result := Clone;
end;

function TVecShape.IsActive: Boolean;
begin
  (* ---- vecshape ---- a vector mask needs the general compositor *)
  Result := IsMask and (not Disabled or (UDensity < 255) or (UFeather > 0));
  (* ---- end vecshape ---- *)
  (* maskfeather: UDensity / UFeather are only set while an older file
     loads (ImgVecMask.VecMaskAdoptUser moves them to the raster mask) *)
end;

(* ---- vecshape ---- *)
constructor TVecShape.Create;
begin
  inherited Create;
  VDensity := 255;
  UDensity := 255;
end;

destructor TVecShape.Destroy;
begin
  FreeAndNil(MaskCache);
  FreeAndNil(StrokeCache);
  inherited;
end;
(* ---- end vecshape ---- *)

function TVecShape.Clone: TVecShape;
var
  I: Integer;
begin
  Result := TVecShape.Create;
  Result.Key := Key;
  Result.Version := Version;
  Result.Invert := Invert;
  Result.NotLink := NotLink;
  Result.Disabled := Disabled;
  Result.Head := Copy(Head, 0, Length(Head));
  Result.InitialFill := InitialFill;
  SetLength(Result.Subpaths, Length(Subpaths));
  for I := 0 to High(Subpaths) do
  begin
    Result.Subpaths[I].Closed := Subpaths[I].Closed;
    Result.Subpaths[I].Op := Subpaths[I].Op;
    Result.Subpaths[I].Rest := Copy(Subpaths[I].Rest, 0, Length(Subpaths[I].Rest));
    Result.Subpaths[I].Knots := Copy(Subpaths[I].Knots, 0, Length(Subpaths[I].Knots));
  end;
  Result.Stroke := Stroke;
  Result.SigW := SigW;
  Result.SigH := SigH;
  Result.Sig := Sig;
  (* ---- vecshape ---- *)
  Result.IsMask := IsMask;
  Result.AnchorX := AnchorX;
  Result.AnchorY := AnchorY;
  Result.VDensity := VDensity;
  Result.UDensity := UDensity;
  Result.VFeather := VFeather;
  Result.UFeather := UFeather;
  (* ---- end vecshape ---- *)
end;

procedure TVecShape.Changed;
begin
  FFlat := False;
  FBoundDone := False;
  FPolys := nil;
  FBound := nil;
  (* ---- vecshape ---- *)
  FreeAndNil(MaskCache);
  MaskKey := '';
  FreeAndNil(StrokeCache);
  StrokeKey := '';
  (* ---- end vecshape ---- *)
end;

function TVecShape.HasArea: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(Subpaths) do
    if Length(Subpaths[I].Knots) >= 2 then
    begin
      Result := True;
      Exit;
    end;
end;

procedure AddPt(var P: TVecPointArray; var N: Integer; X, Y: Double);
begin
  if N >= Length(P) then SetLength(P, N * 2 + 8);
  P[N].X := X;
  P[N].Y := Y;
  Inc(N);
end;

procedure FlattenCubic(var P: TVecPointArray; var N: Integer; X0, Y0, X1, Y1, X2, Y2, X3, Y3: Double);
var
  DD, T, U, A, B, C, D: Double;
  Steps, K: Integer;
begin
  DD := Max(Hypot(X0 - 2 * X1 + X2, Y0 - 2 * Y1 + Y2), Hypot(X1 - 2 * X2 + X3, Y1 - 2 * Y2 + Y3));
  if DD < 1e-9 then
  begin
    AddPt(P, N, X3, Y3);
    Exit;
  end;
  Steps := Ceil(Sqrt(0.75 * DD / VecFlatTol));
  if Steps < 1 then Steps := 1;
  if Steps > 1000 then Steps := 1000;
  for K := 1 to Steps do
  begin
    T := K / Steps;
    U := 1 - T;
    A := U * U * U;
    B := 3 * U * U * T;
    C := 3 * U * T * T;
    D := T * T * T;
    AddPt(P, N, A * X0 + B * X1 + C * X2 + D * X3, A * Y0 + B * Y1 + C * Y2 + D * Y3);
  end;
end;

procedure TVecShape.Flatten;
var
  I, K, N, NK, Comp, NP: Integer;
  S: TVecSubpath;
  A, B: TVecKnot;
  Pts: TVecPointArray;
  Last: Integer;
begin
  if FFlat then Exit;
  FFlat := True;
  FPolys := nil;
  FNComp := 0;
  SetLength(FCompOps, 0);
  Comp := -1;
  NP := 0;
  for I := 0 to High(Subpaths) do
  begin
    S := Subpaths[I];
    NK := Length(S.Knots);
    (* a new component unless this one merges into the one before *)
    if (S.Op <> -1) or (Comp < 0) then
    begin
      Inc(Comp);
      SetLength(FCompOps, Comp + 1);
      if S.Op = -1 then FCompOps[Comp] := 1 else FCompOps[Comp] := S.Op;
    end;
    if NK < 2 then Continue;
    Pts := nil;
    N := 0;
    AddPt(Pts, N, S.Knots[0].X, S.Knots[0].Y);
    if S.Closed then Last := NK else Last := NK - 1;
    for K := 0 to Last - 1 do
    begin
      A := S.Knots[K];
      B := S.Knots[(K + 1) mod NK];
      FlattenCubic(Pts, N, A.X, A.Y, A.OutX, A.OutY, B.InX, B.InY, B.X, B.Y);
    end;
    (* a closed polygon does not repeat its first point *)
    if S.Closed and (N > 1) and (Abs(Pts[N - 1].X - Pts[0].X) < 1e-12) and
      (Abs(Pts[N - 1].Y - Pts[0].Y) < 1e-12) then Dec(N);
    SetLength(Pts, N);
    SetLength(FPolys, NP + 1);
    FPolys[NP].Pts := Pts;
    FPolys[NP].Closed := S.Closed;
    FPolys[NP].Comp := Comp;
    Inc(NP);
  end;
  FNComp := Comp + 1;
end;

function TVecShape.Polys: TVecPolyArray;
begin
  Flatten;
  Result := FPolys;
end;

function TVecShape.Bounds(out X0, Y0, X1, Y1: Double): Boolean;
var
  I, K: Integer;
begin
  Flatten;
  X0 := MaxDouble;
  Y0 := MaxDouble;
  X1 := -MaxDouble;
  Y1 := -MaxDouble;
  for I := 0 to High(FPolys) do
    for K := 0 to High(FPolys[I].Pts) do
    begin
      X0 := Min(X0, FPolys[I].Pts[K].X);
      Y0 := Min(Y0, FPolys[I].Pts[K].Y);
      X1 := Max(X1, FPolys[I].Pts[K].X);
      Y1 := Max(Y1, FPolys[I].Pts[K].Y);
    end;
  Result := X1 >= X0;
end;

(* combines component states by the operations; In[c] = inside component c *)
function Combine(const Ops: array of Integer; const InCp: array of Boolean; N: Integer;
  InitialFill: Boolean): Boolean;
var
  C: Integer;
  M, First: Boolean;
begin
  M := InitialFill and (N = 0);
  First := True;
  for C := 0 to N - 1 do
  begin
    case Ops[C] of
      0: M := M xor InCp[C];
      2:
        begin
          if First then M := not M;
          M := M and not InCp[C];
        end;
      3:
        begin
          if First then M := not M;
          M := M and InCp[C];
        end;
    else
      M := M or InCp[C];
    end;
    First := False;
  end;
  Result := M;
end;

function TVecShape.Inside(X, Y: Double): Boolean;
var
  I, K, N, J: Integer;
  InCp: TVecBoolArray;
  P: TVecPointArray;
  AX, AY, BX, BY: Double;
begin
  Flatten;
  SetLength(InCp, FNComp);
  for I := 0 to FNComp - 1 do InCp[I] := False;
  for I := 0 to High(FPolys) do
  begin
    P := FPolys[I].Pts;
    N := Length(P);
    if N < 2 then Continue;
    (* open subpaths are filled as if closed *)
    for K := 0 to N - 1 do
    begin
      J := (K + 1) mod N;
      AX := P[K].X; AY := P[K].Y;
      BX := P[J].X; BY := P[J].Y;
      if ((AY <= Y) and (BY > Y)) or ((BY <= Y) and (AY > Y)) then
        if AX + (Y - AY) / (BY - AY) * (BX - AX) > X then
          InCp[FPolys[I].Comp] := not InCp[FPolys[I].Comp];
    end;
  end;
  Result := Combine(FCompOps, InCp, FNComp, InitialFill);
  if Invert then Result := not Result;
end;

{ ---- the boundary: segments cut at crossings, pieces that separate ---- }

procedure AllSegments(const Polys: TVecPolyArray; out S: TVecSegArray);
var
  I, K, N, J, M: Integer;
begin
  M := 0;
  for I := 0 to High(Polys) do Inc(M, Length(Polys[I].Pts));
  SetLength(S, M);
  M := 0;
  for I := 0 to High(Polys) do
  begin
    N := Length(Polys[I].Pts);
    if N < 2 then Continue;
    for K := 0 to N - 1 do
    begin
      J := (K + 1) mod N;
      (* the closing segment of an open subpath bounds its fill too *)
      S[M].X0 := Polys[I].Pts[K].X;
      S[M].Y0 := Polys[I].Pts[K].Y;
      S[M].X1 := Polys[I].Pts[J].X;
      S[M].Y1 := Polys[I].Pts[J].Y;
      S[M].Comp := Polys[I].Comp;
      if (S[M].X0 <> S[M].X1) or (S[M].Y0 <> S[M].Y1) then Inc(M);
    end;
  end;
  SetLength(S, M);
end;

type
  TDblArray = array of Double;
  TDblArrayArray = array of TDblArray;

procedure SortDbl(var A: TDblArray; N: Integer);
var
  I, J: Integer;
  T: Double;
begin
  for I := 1 to N - 1 do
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
end;

procedure TVecShape.FindBoundary;
const
  MaxCut = 3000;
var
  S: TVecSegArray;
  I, J, N, NT, M: Integer;
  T: TDblArray;
  DX, DY, EX, EY, Den, TA, TB, L, MX, MY, NX, NY, Eps: Double;
  X0, Y0, X1, Y1: Double;
begin
  if FBoundDone then Exit;
  FBoundDone := True;
  Flatten;
  AllSegments(FPolys, S);
  N := Length(S);
  if N > MaxCut then
  begin
    (* too many to cut: every segment counts as boundary *)
    FBound := S;
    Exit;
  end;
  SetLength(FBound, 0);
  M := 0;
  SetLength(T, 16);
  for I := 0 to N - 1 do
  begin
    NT := 0;
    T[NT] := 0; Inc(NT);
    DX := S[I].X1 - S[I].X0;
    DY := S[I].Y1 - S[I].Y0;
    for J := 0 to N - 1 do
    begin
      if J = I then Continue;
      if (Max(S[J].X0, S[J].X1) < Min(S[I].X0, S[I].X1)) or (Min(S[J].X0, S[J].X1) > Max(S[I].X0, S[I].X1)) or
        (Max(S[J].Y0, S[J].Y1) < Min(S[I].Y0, S[I].Y1)) or (Min(S[J].Y0, S[J].Y1) > Max(S[I].Y0, S[I].Y1)) then
        Continue;
      EX := S[J].X1 - S[J].X0;
      EY := S[J].Y1 - S[J].Y0;
      Den := DX * EY - DY * EX;
      if Abs(Den) < 1e-12 then Continue;
      TA := ((S[J].X0 - S[I].X0) * EY - (S[J].Y0 - S[I].Y0) * EX) / Den;
      TB := ((S[J].X0 - S[I].X0) * DY - (S[J].Y0 - S[I].Y0) * DX) / Den;
      if (TA > 1e-9) and (TA < 1 - 1e-9) and (TB >= -1e-9) and (TB <= 1 + 1e-9) then
      begin
        if NT >= Length(T) then SetLength(T, NT * 2);
        T[NT] := TA;
        Inc(NT);
      end;
    end;
    if NT >= Length(T) then SetLength(T, NT + 1);
    T[NT] := 1;
    Inc(NT);
    SortDbl(T, NT);
    L := Hypot(DX, DY);
    if L <= 0 then Continue;
    NX := -DY / L;
    NY := DX / L;
    Eps := 1e-4;
    for J := 0 to NT - 2 do
    begin
      if T[J + 1] - T[J] < 1e-12 then Continue;
      X0 := S[I].X0 + DX * T[J];
      Y0 := S[I].Y0 + DY * T[J];
      X1 := S[I].X0 + DX * T[J + 1];
      Y1 := S[I].Y0 + DY * T[J + 1];
      MX := (X0 + X1) / 2;
      MY := (Y0 + Y1) / 2;
      if Inside(MX + NX * Eps, MY + NY * Eps) = Inside(MX - NX * Eps, MY - NY * Eps) then Continue;
      if M >= Length(FBound) then SetLength(FBound, M * 2 + 8);
      FBound[M].X0 := X0;
      FBound[M].Y0 := Y0;
      FBound[M].X1 := X1;
      FBound[M].Y1 := Y1;
      FBound[M].Comp := S[I].Comp;
      Inc(M);
    end;
  end;
  SetLength(FBound, M);
end;

function TVecShape.Boundary: TVecSegArray;
begin
  FindBoundary;
  Result := FBound;
end;

{ ====================================================================== }
{ the object's path                                                      }
{ ====================================================================== }

function VecPixelSig(O: TImgObject): UInt64;
var
  N: Integer;
begin
  N := O.Raster.Width * O.Raster.Height * 4;
  if N > 0 then Result := HashMemory(O.Raster.PixelPtr(0, 0), N) else Result := 0;
  Result := Result xor (UInt64(Cardinal(O.Raster.Width)) shl 32) xor UInt64(Cardinal(O.Raster.Height));
end;

function ObjVecShapeRaw(O: TImgObject): TVecShape;
begin
  if (O <> nil) and (O.VecShape is TVecShape) then Result := TVecShape(O.VecShape) else Result := nil;
end;

function ObjVecShape(O: TImgObject): TVecShape;
begin
  Result := ObjVecShapeRaw(O);
  if Result = nil then Exit;
  (* ---- vecshape ---- a group's vector mask does not describe pixels *)
  if O.IsGroup then
  begin
    Result := nil;
    Exit;
  end;
  (* ---- end vecshape ---- *)
  if Result.Disabled or not Result.HasArea or (Result.SigW <> O.Raster.Width) or
    (Result.SigH <> O.Raster.Height) or (Result.Sig <> VecPixelSig(O)) then Result := nil;
end;

procedure SetObjVecShape(O: TImgObject; V: TVecShape);
begin
  if O.VecShape = V then Exit;
  FreeAndNil(O.VecShape);
  O.VecShape := V;
  if V <> nil then
  begin
    V.SigW := O.Raster.Width;
    V.SigH := O.Raster.Height;
    V.Sig := VecPixelSig(O);
  end;
end;

function VecHasStroke(V: TVecShape): Boolean;
begin
  Result := (V <> nil) and V.Stroke.Present and V.Stroke.Enabled and (V.Stroke.Width > 0);
end;

{ ====================================================================== }
{ PSD                                                                    }
{ ====================================================================== }

function BI32(const D: TBytes; P: Integer): Integer;
begin
  Result := Integer((Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or
    (Cardinal(D[P + 2]) shl 8) or Cardinal(D[P + 3]));
end;

function Fix(const D: TBytes; P: Integer): Double;
begin
  Result := BI32(D, P) / 16777216.0;
end;

function PsdVecRead(const D: TBytes; Ofs, Len: Integer; const Key: string;
  DocW, DocH, OrgX, OrgY: Integer): TVecShape;
var
  P, E, Sel, Cnt, NS, NK: Integer;
  Flags: Cardinal;
  K: TVecKnot;
  V: TVecShape;
  InSub: Boolean;
begin
  Result := nil;
  if (Len < 8) or (Ofs < 0) or (Ofs + Len > Length(D)) then Exit;
  V := TVecShape.Create;
  try
    V.Key := Key;
    V.Version := PdU32(D, Ofs);
    Flags := PdU32(D, Ofs + 4);
    V.Invert := (Flags and 1) <> 0;
    V.NotLink := (Flags and 2) <> 0;
    V.Disabled := (Flags and 4) <> 0;
    P := Ofs + 8;
    E := Ofs + Len;
    NS := 0;
    InSub := False;
    Cnt := 0;
    while P + 26 <= E do
    begin
      Sel := PdU16(D, P);
      case Sel of
        0, 3:
          begin
            SetLength(V.Subpaths, NS + 1);
            V.Subpaths[NS].Closed := Sel = 0;
            Cnt := PdU16(D, P + 2);
            V.Subpaths[NS].Op := PdI16(D, P + 4);
            V.Subpaths[NS].Rest := Copy(D, P + 6, 20);
            V.Subpaths[NS].Knots := nil;
            Inc(NS);
            InSub := Cnt > 0;
          end;
        1, 2, 4, 5:
          if InSub and (NS > 0) then
          begin
            K.InY := Fix(D, P + 2) * DocH - OrgY;
            K.InX := Fix(D, P + 6) * DocW - OrgX;
            K.Y := Fix(D, P + 10) * DocH - OrgY;
            K.X := Fix(D, P + 14) * DocW - OrgX;
            K.OutY := Fix(D, P + 18) * DocH - OrgY;
            K.OutX := Fix(D, P + 22) * DocW - OrgX;
            K.Linked := (Sel = 1) or (Sel = 4);
            NK := Length(V.Subpaths[NS - 1].Knots);
            SetLength(V.Subpaths[NS - 1].Knots, NK + 1);
            V.Subpaths[NS - 1].Knots[NK] := K;
            if NK + 1 >= Cnt then InSub := False;
          end;
        6, 7, 8:
          begin
            if NS = 0 then
            begin
              NK := Length(V.Head);
              SetLength(V.Head, NK + 26);
              Move(D[P], V.Head[NK], 26);
            end;
            if Sel = 8 then V.InitialFill := PdU16(D, P + 2) <> 0;
          end;
      end;
      Inc(P, 26);
    end;
    Result := V;
  except
    V.Free;
    Result := nil;
  end;
end;

procedure PsdVecReadStroke(V: TVecShape; const D: TBytes; Ofs, Len: Integer);
var
  N, W: TPsdDescNode; (* vecshape: W *)
  Used: Integer;
  S: string;
begin
  if (V = nil) or (Len < 8) then Exit;
  N := PsdDescParse(D, Ofs + 4, Len - 4, Used);
  if N = nil then Exit;
  try
    V.Stroke.Present := True;
    V.Stroke.Enabled := N.GetBool('strokeEnabled', True);
    V.Stroke.FillEnabled := N.GetBool('fillEnabled', True);
    V.Stroke.Width := N.GetDbl('strokeStyleLineWidth', 1);
    (* ---- vecshape ---- a width in points: at the stroke's resolution *)
    W := N.Find('strokeStyleLineWidth');
    if (W <> nil) and (W.Units = '#Pnt') then
      V.Stroke.Width := V.Stroke.Width * N.GetDbl('strokeStyleResolution', 72) / 72;
    (* ---- end vecshape ---- *)
    S := N.GetEnum('strokeStyleLineAlignment', 'strokeStyleAlignInside');
    if S = 'strokeStyleAlignCenter' then V.Stroke.Align := 1
    else if S = 'strokeStyleAlignOutside' then V.Stroke.Align := 2
    else V.Stroke.Align := 0;
    S := N.GetEnum('strokeStyleLineCapType', 'strokeStyleButtCap');
    if S = 'strokeStyleRoundCap' then V.Stroke.Cap := 1
    else if S = 'strokeStyleSquareCap' then V.Stroke.Cap := 2
    else V.Stroke.Cap := 0;
    S := N.GetEnum('strokeStyleLineJoinType', 'strokeStyleMiterJoin');
    if S = 'strokeStyleRoundJoin' then V.Stroke.Join := 1
    else if S = 'strokeStyleBevelJoin' then V.Stroke.Join := 2
    else V.Stroke.Join := 0;
    V.Stroke.MiterLimit := N.GetDbl('strokeStyleMiterLimit', 100);
    V.Stroke.Opacity := N.GetDbl('strokeStyleOpacity', 100);
  finally
    N.Free;
  end;
end;

procedure PutFix(var O: TPdOut; V: Double);
begin
  PdW32(O, Cardinal(Integer(Round(EnsureRange(V, -127, 127) * 16777216.0))));
end;

function PsdVecBlock(V: TVecShape; DocW, DocH, OrgX, OrgY: Integer): TBytes;
var
  O: TPdOut;
  I, K, Sel: Integer;
  Flags: Cardinal;
  Kn: TVecKnot;
  FW, FH: Double;
begin
  O.B := nil;
  O.N := 0;
  FW := Max(DocW, 1);
  FH := Max(DocH, 1);
  if V.Version = 0 then PdW32(O, 3) else PdW32(O, V.Version);
  Flags := 0;
  if V.Invert then Flags := Flags or 1;
  if V.NotLink then Flags := Flags or 2;
  if V.Disabled then Flags := Flags or 4;
  PdW32(O, Flags);
  if Length(V.Head) > 0 then PdWBytes(O, V.Head)
  else
  begin
    (* path fill rule record *)
    PdW16(O, 6);
    for K := 1 to 24 do PdW8(O, 0);
  end;
  for I := 0 to High(V.Subpaths) do
  begin
    if V.Subpaths[I].Closed then PdW16(O, 0) else PdW16(O, 3);
    PdW16(O, Length(V.Subpaths[I].Knots));
    PdW16(O, V.Subpaths[I].Op and $FFFF);
    if Length(V.Subpaths[I].Rest) = 20 then PdWBytes(O, V.Subpaths[I].Rest)
    else
    begin
      PdW16(O, 1);
      for K := 1 to 18 do PdW8(O, 0);
    end;
    for K := 0 to High(V.Subpaths[I].Knots) do
    begin
      Kn := V.Subpaths[I].Knots[K];
      if V.Subpaths[I].Closed then Sel := 1 else Sel := 4;
      if not Kn.Linked then Inc(Sel);
      PdW16(O, Sel);
      PutFix(O, (Kn.InY + OrgY) / FH);
      PutFix(O, (Kn.InX + OrgX) / FW);
      PutFix(O, (Kn.Y + OrgY) / FH);
      PutFix(O, (Kn.X + OrgX) / FW);
      PutFix(O, (Kn.OutY + OrgY) / FH);
      PutFix(O, (Kn.OutX + OrgX) / FW);
    end;
  end;
  Result := PdDone(O);
end;

function PsdVecAttach(O: TImgObject; const Keep: TBytes; DocW, DocH: Integer): Boolean;
var
  I, Ofs, Len, SOfs, SLen: Integer;
  Sig, Key: string;
  V: TVecShape;
begin
  Result := False;
  V := nil;
  SOfs := -1;
  SLen := 0;
  I := 0;
  while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if ((Key = 'vmsk') or (Key = 'vsms')) and (V = nil) then
      V := PsdVecRead(Keep, Ofs, Len, Key, DocW, DocH, O.Left, O.Top)
    else if Key = 'vstk' then
    begin
      SOfs := Ofs;
      SLen := Len;
    end;
  end;
  if V = nil then Exit;
  if SOfs >= 0 then PsdVecReadStroke(V, Keep, SOfs, SLen);
  SetObjVecShape(O, V);
  Result := True;
end;

{ ====================================================================== }
{ coverage                                                               }
{ ====================================================================== }

(* Max / Min of doubles (an integer argument must not pick the Single overload) *)
function DMax(A, B: Double): Double;
begin
  if A > B then Result := A else Result := B;
end;

function DMin(A, B: Double): Double;
begin
  if A < B then Result := A else Result := B;
end;

type
  TAccum = record
    W, H, L, T: Integer;
    Area, Cover: TDblArray;   (* W x H; Cover has the cells right of a piece *)
    Carry: TDblArray;         (* H: pieces left of the rectangle *)
    (* ---- shapestroke ---- the poly that first touched each cell, and the
       cells two polys (or a self-overlap) share: their folded area is not
       their coverage, ExactCells works them out again *)
    CurPoly: Integer;
    Owner: TVecIntArray;
    Shared: TVecBoolArray;
    (* ---- end shapestroke ---- *)
  end;

procedure AccInit(var A: TAccum; const WR: TIntRect);
var
  I: Integer;
begin
  A.W := RectWidth(WR);
  A.H := RectHeight(WR);
  A.L := WR.Left;
  A.T := WR.Top;
  SetLength(A.Area, A.W * A.H);
  SetLength(A.Cover, A.W * A.H);
  SetLength(A.Carry, A.H);
  for I := 0 to High(A.Area) do
  begin
    A.Area[I] := 0;
    A.Cover[I] := 0;
  end;
  for I := 0 to A.H - 1 do A.Carry[I] := 0;
end;

(* a piece inside cell C of a row: Mid = its mean x, Dy = signed height *)
procedure AccCell(var A: TAccum; Row, C: Integer; Mid, Dy: Double);
var
  I: Integer;
begin
  I := Row * A.W;
  if C < A.L then
    A.Carry[Row] := A.Carry[Row] + Dy
  else if C < A.L + A.W then
  begin
    A.Area[I + C - A.L] := A.Area[I + C - A.L] + Dy * (1 - (Mid - C));
    (* ---- shapestroke ---- *)
    if Length(A.Owner) > 0 then
    begin
      if A.Owner[I + C - A.L] < 0 then A.Owner[I + C - A.L] := A.CurPoly
      else if A.Owner[I + C - A.L] <> A.CurPoly then A.Shared[I + C - A.L] := True;
    end;
    (* ---- end shapestroke ---- *)
    if C + 1 < A.L + A.W then A.Cover[I + C + 1 - A.L] := A.Cover[I + C + 1 - A.L] + Dy;
  end;
end;

(* a piece inside one row from x = XA to XB (Dy = signed height), cut at
   the cell edges; a straight piece rises evenly along x *)
procedure AccRowPiece(var A: TAccum; Row: Integer; XA, XB, Dy: Double);
var
  Lo, Hi, X0, X1, Span: Double;
  K, K0, K1: Integer;
begin
  Lo := Min(XA, XB);
  Hi := Max(XA, XB);
  Span := Hi - Lo;
  if Span < 1e-12 then
  begin
    AccCell(A, Row, Floor(Lo), Lo, Dy);
    Exit;
  end;
  K0 := Floor(Lo);
  K1 := Ceil(Hi) - 1;
  if K1 < K0 then K1 := K0;
  for K := K0 to K1 do
  begin
    X0 := DMax(Lo, K);
    X1 := DMin(Hi, K + 1);
    if X1 <= X0 then Continue;
    AccCell(A, Row, K, (X0 + X1) / 2, Dy * (X1 - X0) / Span);
  end;
end;

procedure AccLine(var A: TAccum; X0, Y0, X1, Y1: Double);
var
  YT, YB, YA, YZ, XA, XZ, S: Double;
  R, R0, R1: Integer;
begin
  if Y0 = Y1 then Exit;
  if Y1 > Y0 then S := 1 else S := -1;
  YT := Min(Y0, Y1);
  YB := Max(Y0, Y1);
  R0 := Max(Floor(YT), A.T);
  R1 := Min(Ceil(YB) - 1, A.T + A.H - 1);
  for R := R0 to R1 do
  begin
    YA := DMax(YT, R);
    YZ := DMin(YB, R + 1);
    if YZ <= YA then Continue;
    (* x at YA and YZ, in the direction of travel *)
    XA := X0 + (YA - Y0) / (Y1 - Y0) * (X1 - X0);
    XZ := X0 + (YZ - Y0) / (Y1 - Y0) * (X1 - X0);
    if S > 0 then AccRowPiece(A, R - A.T, XA, XZ, YZ - YA)
    else AccRowPiece(A, R - A.T, XZ, XA, -(YZ - YA));
  end;
end;

procedure AccResult(var A: TAccum; var Out_: TDblArray);
var
  X, Y, I: Integer;
  Run, V: Double;
begin
  SetLength(Out_, A.W * A.H);
  for Y := 0 to A.H - 1 do
  begin
    Run := A.Carry[Y];
    for X := 0 to A.W - 1 do
    begin
      I := Y * A.W + X;
      Run := Run + A.Cover[I];
      V := Abs(Run + A.Area[I]);
      if (Length(A.Shared) > 0) and (V > 1 + 1e-6) then A.Shared[I] := True; (* shapestroke *)
      (* even-odd *)
      V := V - 2 * Floor(V / 2);
      if V > 1 then V := 2 - V;
      if V < 1e-5 then V := 0;
      if V > 1 - 1e-5 then V := 1;
      Out_[I] := V;
    end;
  end;
end;

(* ---- shapestroke ---- the exact coverage of a component in the cells
   where pieces of two of its polys meet (or one poly overlaps itself):
   there the folded signed area is not the area of the even-odd inside.
   Each such cell is cut into ExactRows strips; on the centre line of each
   the even-odd crossings give the inside as x spans, and their length in
   the cell is its coverage there. (Components are still combined by
   their coverages: Photoshop's intersections, vector-mask2, follow the
   product, not the exact overlap.)
   Before (Photoshop, effects/stroke-effects "Effect InsetFrame copy"): a
   1 px inside stroke 135 levels off where a hole nearly touches the outer
   edge, because the cell's coverage was folded from the summed areas. *)
const
  ExactRows = 128;

procedure ExactCells(V: TVecShape; Comp: Integer; OffX, OffY: Double; const WR: TIntRect;
  const ShrC: TVecBoolArray; var M: TDblArray);
var
  W, H, Row, X, I, K, J, NS, NRow, NX, Sub, P0: Integer;
  Polys: TVecPolyArray;
  SX0, SY0, SX1, SY1, Xs, Sum: TDblArray;
  RowSeg: TVecIntArray;
  Any, Ins, St: Boolean;
  Y, YT, YB, AY, BY, L, CL, CR, Acc: Double;
begin
  W := RectWidth(WR);
  H := RectHeight(WR);
  Any := False;
  for I := 0 to W * H - 1 do
    if ShrC[I] then
    begin
      Any := True;
      Break;
    end;
  if not Any then Exit;
  Polys := V.Polys;
  NS := 0;
  for I := 0 to High(Polys) do
    if Polys[I].Comp = Comp then Inc(NS, Length(Polys[I].Pts));
  SetLength(SX0, NS);
  SetLength(SY0, NS);
  SetLength(SX1, NS);
  SetLength(SY1, NS);
  NS := 0;
  for I := 0 to High(Polys) do
  begin
    K := Length(Polys[I].Pts);
    if (K < 2) or (Polys[I].Comp <> Comp) then Continue;
    for J := 0 to K - 1 do
    begin
      SX0[NS] := Polys[I].Pts[J].X + OffX;
      SY0[NS] := Polys[I].Pts[J].Y + OffY;
      SX1[NS] := Polys[I].Pts[(J + 1) mod K].X + OffX;
      SY1[NS] := Polys[I].Pts[(J + 1) mod K].Y + OffY;
      if SY0[NS] <> SY1[NS] then Inc(NS);
    end;
  end;
  SetLength(RowSeg, NS);
  SetLength(Xs, NS + 1);
  SetLength(Sum, W);
  for Row := 0 to H - 1 do
  begin
    Any := False;
    for X := 0 to W - 1 do
      if ShrC[Row * W + X] then
      begin
        Any := True;
        Break;
      end;
    if not Any then Continue;
    YT := WR.Top + Row;
    YB := YT + 1;
    NRow := 0;
    for I := 0 to NS - 1 do
      if (Max(SY0[I], SY1[I]) > YT) and (Min(SY0[I], SY1[I]) <= YB) then
      begin
        RowSeg[NRow] := I;
        Inc(NRow);
      end;
    for X := 0 to W - 1 do Sum[X] := 0;
    for Sub := 0 to ExactRows - 1 do
    begin
      Y := YT + (Sub + 0.5) / ExactRows;
      NX := 0;
      for K := 0 to NRow - 1 do
      begin
        I := RowSeg[K];
        AY := SY0[I];
        BY := SY1[I];
        if ((AY <= Y) and (BY > Y)) or ((BY <= Y) and (AY > Y)) then
        begin
          Xs[NX] := SX0[I] + (Y - AY) / (BY - AY) * (SX1[I] - SX0[I]);
          Inc(NX);
        end;
      end;
      if NX > 1 then SortDbl(Xs, NX);
      (* the spans' length in each shared cell of the row *)
      Ins := False;
      P0 := 0;
      for X := 0 to W - 1 do
      begin
        if not ShrC[Row * W + X] then Continue;
        CL := WR.Left + X;
        CR := CL + 1;
        while (P0 < NX) and (Xs[P0] <= CL) do
        begin
          Ins := not Ins;
          Inc(P0);
        end;
        Acc := 0;
        L := CL;
        J := P0;
        St := Ins;
        while (J < NX) and (Xs[J] < CR) do
        begin
          if St then Acc := Acc + Xs[J] - L;
          L := Xs[J];
          St := not St;
          Inc(J);
        end;
        if St then Acc := Acc + CR - L;
        Sum[X] := Sum[X] + Acc;
      end;
    end;
    for X := 0 to W - 1 do
      if ShrC[Row * W + X] then M[Row * W + X] := Sum[X] / ExactRows;
  end;
end;
(* ---- end shapestroke ---- *)

procedure VecCoverage(V: TVecShape; OffX, OffY: Double; const WR: TIntRect; var C: array of Single);
var
  Polys: TVecPolyArray;
  Comp, I, K, N, J: Integer;
  A: TAccum;
  M, P: TDblArray;
  Ops: TVecIntArray;
  NComp: Integer;
  IsFirst: Boolean;
  Own: TVecIntArray; (* shapestroke *)
  ShrC: TVecBoolArray;
begin
  N := RectWidth(WR) * RectHeight(WR);
  if N <= 0 then Exit;
  Polys := V.Polys;
  NComp := V.FNComp;
  Ops := V.FCompOps;
  SetLength(M, N);
  if V.InitialFill and (NComp = 0) then
    for I := 0 to N - 1 do M[I] := 1
  else
    for I := 0 to N - 1 do M[I] := 0;
  IsFirst := True;
  (* ---- shapestroke ---- *)
  SetLength(Own, N);
  SetLength(ShrC, N);
  (* ---- end shapestroke ---- *)
  for Comp := 0 to NComp - 1 do
  begin
    AccInit(A, WR);
    (* ---- shapestroke ---- *)
    for I := 0 to N - 1 do
    begin
      Own[I] := -1;
      ShrC[I] := False;
    end;
    A.Owner := Own;
    A.Shared := ShrC;
    (* ---- end shapestroke ---- *)
    for I := 0 to High(Polys) do
    begin
      if Polys[I].Comp <> Comp then Continue;
      K := Length(Polys[I].Pts);
      if K < 2 then Continue;
      A.CurPoly := I; (* shapestroke *)
      for J := 0 to K - 1 do
        AccLine(A, Polys[I].Pts[J].X + OffX, Polys[I].Pts[J].Y + OffY,
          Polys[I].Pts[(J + 1) mod K].X + OffX, Polys[I].Pts[(J + 1) mod K].Y + OffY);
    end;
    AccResult(A, P);
    ExactCells(V, Comp, OffX, OffY, WR, ShrC, P); (* shapestroke *)
    case Ops[Comp] of
      0: for I := 0 to N - 1 do M[I] := M[I] + P[I] - 2 * M[I] * P[I];
      2:
        begin
          if IsFirst then for I := 0 to N - 1 do M[I] := 1 - M[I];
          for I := 0 to N - 1 do M[I] := DMax(0, M[I] - P[I]);
        end;
      3:
        begin
          if IsFirst then for I := 0 to N - 1 do M[I] := 1 - M[I];
          for I := 0 to N - 1 do M[I] := M[I] * P[I];
        end;
    else
      for I := 0 to N - 1 do M[I] := M[I] + P[I] - M[I] * P[I];
    end;
    IsFirst := False;
  end;
  for I := 0 to N - 1 do
  begin
    if V.Invert then M[I] := 1 - M[I];
    if M[I] < 1e-5 then M[I] := 0 else if M[I] > 1 - 1e-5 then M[I] := 1;
    C[I] := M[I];
  end;
end;

{ ====================================================================== }
{ signed distance                                                        }
{ ====================================================================== }

(* the inside state of every pixel centre of WR (row crossings) *)
procedure CentresInside(V: TVecShape; OffX, OffY: Double; const WR: TIntRect; var Ins: array of Boolean);
var
  Polys: TVecPolyArray;
  W, H, X, Y, I, K, J, N, C, NX, XI: Integer;
  YC, AX, AY, BX, BY, XC: Double;
  Xs: TDblArrayArray;
  NXs: TVecIntArray;
  InCp: TVecBoolArray;
  Pos_: TVecIntArray;
begin
  W := RectWidth(WR);
  H := RectHeight(WR);
  Polys := V.Polys;
  SetLength(Xs, V.FNComp);
  SetLength(NXs, V.FNComp);
  SetLength(InCp, V.FNComp);
  SetLength(Pos_, V.FNComp);
  for Y := 0 to H - 1 do
  begin
    YC := WR.Top + Y + 0.5 - OffY;
    for C := 0 to V.FNComp - 1 do NXs[C] := 0;
    for I := 0 to High(Polys) do
    begin
      N := Length(Polys[I].Pts);
      if N < 2 then Continue;
      C := Polys[I].Comp;
      for K := 0 to N - 1 do
      begin
        J := (K + 1) mod N;
        AX := Polys[I].Pts[K].X; AY := Polys[I].Pts[K].Y;
        BX := Polys[I].Pts[J].X; BY := Polys[I].Pts[J].Y;
        if ((AY <= YC) and (BY > YC)) or ((BY <= YC) and (AY > YC)) then
        begin
          if NXs[C] >= Length(Xs[C]) then SetLength(Xs[C], NXs[C] * 2 + 8);
          Xs[C][NXs[C]] := AX + (YC - AY) / (BY - AY) * (BX - AX) + OffX;
          Inc(NXs[C]);
        end;
      end;
    end;
    for C := 0 to V.FNComp - 1 do
    begin
      SortDbl(Xs[C], NXs[C]);
      Pos_[C] := 0;
      InCp[C] := False;
    end;
    for X := 0 to W - 1 do
    begin
      XC := WR.Left + X + 0.5;
      for C := 0 to V.FNComp - 1 do
      begin
        NX := NXs[C];
        XI := Pos_[C];
        while (XI < NX) and (Xs[C][XI] <= XC) do
        begin
          InCp[C] := not InCp[C];
          Inc(XI);
        end;
        Pos_[C] := XI;
      end;
      Ins[Y * W + X] := Combine(V.FCompOps, InCp, V.FNComp, V.InitialFill) xor V.Invert;
    end;
  end;
end;

procedure VecSignedDistance(V: TVecShape; OffX, OffY: Double; const WR: TIntRect; Reach: Double;
  var D: array of Single);
var
  B: TVecSegArray;
  W, H, I, X, Y, X0, X1, Y0, Y1: Integer;
  Ins: TVecBoolArray;
  Best: TDblArray;
  AX, AY, BX, BY, DX, DY, L2, PX, PY, T, QX, QY, Dist: Double;
begin
  W := RectWidth(WR);
  H := RectHeight(WR);
  if W * H <= 0 then Exit;
  SetLength(Ins, W * H);
  CentresInside(V, OffX, OffY, WR, Ins);
  SetLength(Best, W * H);
  for I := 0 to W * H - 1 do Best[I] := VecFar;
  B := V.Boundary;
  for I := 0 to High(B) do
  begin
    AX := B[I].X0 + OffX; AY := B[I].Y0 + OffY;
    BX := B[I].X1 + OffX; BY := B[I].Y1 + OffY;
    X0 := Max(Floor(Min(AX, BX) - Reach - 1), WR.Left);
    X1 := Min(Ceil(Max(AX, BX) + Reach + 1), WR.Right - 1);
    Y0 := Max(Floor(Min(AY, BY) - Reach - 1), WR.Top);
    Y1 := Min(Ceil(Max(AY, BY) + Reach + 1), WR.Bottom - 1);
    DX := BX - AX;
    DY := BY - AY;
    L2 := DX * DX + DY * DY;
    for Y := Y0 to Y1 do
    begin
      PY := Y + 0.5;
      for X := X0 to X1 do
      begin
        PX := X + 0.5;
        if L2 > 0 then
        begin
          T := ((PX - AX) * DX + (PY - AY) * DY) / L2;
          if T < 0 then T := 0 else if T > 1 then T := 1;
        end
        else
          T := 0;
        QX := AX + T * DX - PX;
        QY := AY + T * DY - PY;
        Dist := QX * QX + QY * QY;
        if Dist < Best[(Y - WR.Top) * W + (X - WR.Left)] then
          Best[(Y - WR.Top) * W + (X - WR.Left)] := Dist;
      end;
    end;
  end;
  for I := 0 to W * H - 1 do
  begin
    if Best[I] >= VecFar then Dist := VecFar else Dist := Sqrt(Best[I]);
    if Dist > Reach + 1 then Dist := VecFar;
    if Ins[I] then D[I] := -Dist else D[I] := Dist;
  end;
end;

procedure VecStrokeCoverage(V: TVecShape; OffX, OffY: Double; const WR: TIntRect;
  var C: array of Single);
var
  D: TVecSingleArray;
  N, I: Integer;
  Lo, Hi, W: Double;
begin
  N := RectWidth(WR) * RectHeight(WR);
  if N <= 0 then Exit;
  W := V.Stroke.Width;
  case V.Stroke.Align of
    0: begin Lo := -W; Hi := 0; end;
    2: begin Lo := 0; Hi := W; end;
  else
    Lo := -W / 2;
    Hi := W / 2;
  end;
  SetLength(D, N);
  VecSignedDistance(V, OffX, OffY, WR, Max(Abs(Lo), Abs(Hi)) + 1, D);
  for I := 0 to N - 1 do
    C[I] := EnsureRange(Hi - D[I] + 0.5, 0, 1) * EnsureRange(D[I] - Lo + 0.5, 0, 1);
end;

{ ====================================================================== }
{ .fxp                                                                   }
{ ====================================================================== }

procedure WLE32(var O: TPdOut; V: Cardinal);
begin
  PdW8(O, V and $FF);
  PdW8(O, (V shr 8) and $FF);
  PdW8(O, (V shr 16) and $FF);
  PdW8(O, (V shr 24) and $FF);
end;

procedure WDbl(var O: TPdOut; V: Double);
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  Move(V, B[0], 8);
  for I := 0 to 7 do PdW8(O, B[I]);
end;

function RLE32(const B: TBytes; var P: Integer; E: Integer): Cardinal;
begin
  if P + 4 > E then raise Exception.Create('VSHP: short');
  Result := Cardinal(B[P]) or (Cardinal(B[P + 1]) shl 8) or (Cardinal(B[P + 2]) shl 16) or
    (Cardinal(B[P + 3]) shl 24);
  Inc(P, 4);
end;

function RDbl(const B: TBytes; var P: Integer; E: Integer): Double;
begin
  if P + 8 > E then raise Exception.Create('VSHP: short');
  Move(B[P], Result, 8);
  Inc(P, 8);
  if IsNan(Result) or IsInfinite(Result) then Result := 0;
end;

function R8(const B: TBytes; var P: Integer; E: Integer): Integer;
begin
  if P + 1 > E then raise Exception.Create('VSHP: short');
  Result := B[P];
  Inc(P);
end;

function VecShapeToBytes(V: TVecShape): TBytes;
var
  O: TPdOut;
  I, K, F: Integer;
  Kn: TVecKnot;
  KB: TBytes;
begin
  O.B := nil;
  O.N := 0;
  PdW8(O, 1); (* version *)
  F := 0;
  if V.Invert then F := F or 1;
  if V.NotLink then F := F or 2;
  if V.Disabled then F := F or 4;
  if V.InitialFill then F := F or 8;
  PdW8(O, F);
  KB := nil;
  SetLength(KB, 4);
  for I := 1 to 4 do
    if I <= Length(V.Key) then KB[I - 1] := Ord(V.Key[I]) else KB[I - 1] := 32;
  PdWBytes(O, KB);
  WLE32(O, V.Version);
  WLE32(O, Length(V.Head));
  PdWBytes(O, V.Head);
  (* the shape's own stroke *)
  F := 0;
  if V.Stroke.Present then F := F or 1;
  if V.Stroke.Enabled then F := F or 2;
  if V.Stroke.FillEnabled then F := F or 4;
  PdW8(O, F);
  PdW8(O, V.Stroke.Align);
  PdW8(O, V.Stroke.Cap);
  PdW8(O, V.Stroke.Join);
  WDbl(O, V.Stroke.Width);
  WDbl(O, V.Stroke.MiterLimit);
  WDbl(O, V.Stroke.Opacity);
  (* the pixels the path belongs to *)
  WLE32(O, Cardinal(V.SigW));
  WLE32(O, Cardinal(V.SigH));
  WLE32(O, Cardinal(V.Sig and $FFFFFFFF));
  WLE32(O, Cardinal(V.Sig shr 32));
  WLE32(O, Length(V.Subpaths));
  for I := 0 to High(V.Subpaths) do
  begin
    F := 0;
    if V.Subpaths[I].Closed then F := 1;
    PdW8(O, F);
    WLE32(O, Cardinal(V.Subpaths[I].Op));
    WLE32(O, Length(V.Subpaths[I].Rest));
    PdWBytes(O, V.Subpaths[I].Rest);
    WLE32(O, Length(V.Subpaths[I].Knots));
    for K := 0 to High(V.Subpaths[I].Knots) do
    begin
      Kn := V.Subpaths[I].Knots[K];
      if Kn.Linked then PdW8(O, 1) else PdW8(O, 0);
      WDbl(O, Kn.X); WDbl(O, Kn.Y);
      WDbl(O, Kn.InX); WDbl(O, Kn.InY);
      WDbl(O, Kn.OutX); WDbl(O, Kn.OutY);
    end;
  end;
  (* ---- vecshape ---- an extension after the subpaths (readers of the
     first form stop before it): u32 length, then flags (bit 0 vector mask
     of the object), i32 anchor x, y, u8 vector density, f64 vector
     feather, u8 user mask density, f64 user mask feather *)
  WLE32(O, 1 + 8 + 1 + 8 + 1 + 8);
  if V.IsMask then PdW8(O, 1) else PdW8(O, 0);
  WLE32(O, Cardinal(V.AnchorX));
  WLE32(O, Cardinal(V.AnchorY));
  PdW8(O, V.VDensity);
  WDbl(O, V.VFeather);
  PdW8(O, V.UDensity);
  WDbl(O, V.UFeather);
  (* ---- end vecshape ---- *)
  Result := PdDone(O);
end;

function VecShapeFromBytes(const B: TBytes; Ofs, Len: Integer): TVecShape;
var
  P, E, F, I, K, N, NK: Integer;
  V: TVecShape;
  Lo, Hi: Cardinal;
begin
  Result := nil;
  P := Ofs;
  E := Ofs + Len;
  if (Len < 2) or (B[P] <> 1) then Exit; (* unknown version: skipped *)
  Inc(P);
  V := TVecShape.Create;
  try
    F := R8(B, P, E);
    V.Invert := (F and 1) <> 0;
    V.NotLink := (F and 2) <> 0;
    V.Disabled := (F and 4) <> 0;
    V.InitialFill := (F and 8) <> 0;
    if P + 4 > E then raise Exception.Create('VSHP: short');
    V.Key := Chr(B[P]) + Chr(B[P + 1]) + Chr(B[P + 2]) + Chr(B[P + 3]);
    Inc(P, 4);
    V.Version := RLE32(B, P, E);
    N := Integer(RLE32(B, P, E));
    if (N < 0) or (P + N > E) then raise Exception.Create('VSHP: bad head');
    V.Head := Copy(B, P, N);
    Inc(P, N);
    F := R8(B, P, E);
    V.Stroke.Present := (F and 1) <> 0;
    V.Stroke.Enabled := (F and 2) <> 0;
    V.Stroke.FillEnabled := (F and 4) <> 0;
    V.Stroke.Align := R8(B, P, E);
    V.Stroke.Cap := R8(B, P, E);
    V.Stroke.Join := R8(B, P, E);
    V.Stroke.Width := RDbl(B, P, E);
    V.Stroke.MiterLimit := RDbl(B, P, E);
    V.Stroke.Opacity := RDbl(B, P, E);
    V.SigW := Integer(RLE32(B, P, E));
    V.SigH := Integer(RLE32(B, P, E));
    Lo := RLE32(B, P, E);
    Hi := RLE32(B, P, E);
    V.Sig := UInt64(Lo) or (UInt64(Hi) shl 32);
    N := Integer(RLE32(B, P, E));
    if (N < 0) or (N > (E - P) div 9 + 1) then raise Exception.Create('VSHP: bad count');
    SetLength(V.Subpaths, N);
    for I := 0 to N - 1 do
    begin
      V.Subpaths[I].Closed := R8(B, P, E) = 1;
      V.Subpaths[I].Op := Integer(RLE32(B, P, E));
      NK := Integer(RLE32(B, P, E));
      if (NK < 0) or (P + NK > E) then raise Exception.Create('VSHP: bad record');
      V.Subpaths[I].Rest := Copy(B, P, NK);
      Inc(P, NK);
      NK := Integer(RLE32(B, P, E));
      if (NK < 0) or (NK > (E - P) div 49) then raise Exception.Create('VSHP: bad knots');
      SetLength(V.Subpaths[I].Knots, NK);
      for K := 0 to NK - 1 do
      begin
        V.Subpaths[I].Knots[K].Linked := R8(B, P, E) = 1;
        V.Subpaths[I].Knots[K].X := RDbl(B, P, E);
        V.Subpaths[I].Knots[K].Y := RDbl(B, P, E);
        V.Subpaths[I].Knots[K].InX := RDbl(B, P, E);
        V.Subpaths[I].Knots[K].InY := RDbl(B, P, E);
        V.Subpaths[I].Knots[K].OutX := RDbl(B, P, E);
        V.Subpaths[I].Knots[K].OutY := RDbl(B, P, E);
      end;
    end;
    (* ---- vecshape ---- the extension, when there is one *)
    if P + 4 <= E then
    begin
      N := Integer(RLE32(B, P, E));
      if (N >= 27) and (P + N <= E) then
      begin
        V.IsMask := (R8(B, P, E) and 1) <> 0;
        V.AnchorX := Integer(RLE32(B, P, E));
        V.AnchorY := Integer(RLE32(B, P, E));
        V.VDensity := R8(B, P, E);
        V.VFeather := EnsureRange(RDbl(B, P, E), 0, 1000);
        V.UDensity := R8(B, P, E);
        V.UFeather := EnsureRange(RDbl(B, P, E), 0, 1000);
      end;
    end;
    (* ---- end vecshape ---- *)
    Result := V;
  except
    V.Free;
    Result := nil;
  end;
end;

procedure PutU32LE(S: TStream; V: Cardinal);
var
  B: array[0..3] of Byte;
begin
  B[0] := V and $FF;
  B[1] := (V shr 8) and $FF;
  B[2] := (V shr 16) and $FF;
  B[3] := (V shr 24) and $FF;
  S.WriteBuffer(B, 4);
end;

procedure SaveVecChunk(Doc: TImgDocument; Data: TStream);
var
  I: Integer;
  V: TVecShape;
  B: TBytes;
begin
  for I := 0 to Doc.Count - 1 do
  begin
    V := ObjVecShapeRaw(Doc[I]);
    if V = nil then Continue;
    (* ---- maskfeather ---- the raster mask's density and feather are
       written where older builds read them (the path's tail) *)
    if V.IsMask and (Doc[I].LayerMask <> nil) then
    begin
      V.UDensity := Doc[I].LayerMask.Density;
      V.UFeather := Doc[I].LayerMask.Feather;
    end;
    B := VecShapeToBytes(V);
    V.UDensity := 255;
    V.UFeather := 0;
    (* ---- end maskfeather ---- *)
    PutU32LE(Data, I);
    PutU32LE(Data, Length(B));
    if Length(B) > 0 then Data.WriteBuffer(B[0], Length(B));
  end;
end;

procedure LoadVecChunk(Doc: TImgDocument; const Data: TBytes; Ofs, Len: Integer);
var
  P, E, N: Integer;
  Idx: Cardinal;
  V: TVecShape;
begin
  P := Ofs;
  E := Ofs + Len;
  while P + 8 <= E do
  begin
    Idx := Cardinal(Data[P]) or (Cardinal(Data[P + 1]) shl 8) or (Cardinal(Data[P + 2]) shl 16) or
      (Cardinal(Data[P + 3]) shl 24);
    N := Integer(Cardinal(Data[P + 4]) or (Cardinal(Data[P + 5]) shl 8) or (Cardinal(Data[P + 6]) shl 16) or
      (Cardinal(Data[P + 7]) shl 24));
    Inc(P, 8);
    if (N < 0) or (P + N > E) then Exit;
    if Idx < Cardinal(Doc.Count) then
    begin
      V := VecShapeFromBytes(Data, P, N);
      if V <> nil then
      begin
        FreeAndNil(Doc[Integer(Idx)].VecShape);
        (* keeps the stored signature: the pixels it belongs to *)
        Doc[Integer(Idx)].VecShape := V;
      end;
    end;
    Inc(P, N);
  end;
end;

{ ---- undo: the paths travel with the objects ---- }

type
  TVecUndoData = class
  public
    List: TList;  (* per object index: TVecShape clone or nil *)
    constructor Create;
    destructor Destroy; override;
  end;

constructor TVecUndoData.Create;
begin
  inherited;
  List := TList.Create;
end;

destructor TVecUndoData.Destroy;
var
  I: Integer;
begin
  for I := 0 to List.Count - 1 do TObject(List[I]).Free;
  List.Free;
  inherited;
end;

function VecUndoCapture(Doc: TImgDocument): TObject;
var
  U: TVecUndoData;
  I: Integer;
  V: TVecShape;
  Any: Boolean;
begin
  Any := False;
  for I := 0 to Doc.Count - 1 do
    if ObjVecShapeRaw(Doc[I]) <> nil then Any := True;
  if not Any then
  begin
    Result := nil;
    Exit;
  end;
  U := TVecUndoData.Create;
  for I := 0 to Doc.Count - 1 do
  begin
    V := ObjVecShapeRaw(Doc[I]);
    if V = nil then U.List.Add(nil) else U.List.Add(V.Clone);
  end;
  Result := U;
end;

procedure VecUndoRestore(Doc: TImgDocument; Data: TObject);
var
  U: TVecUndoData;
  I: Integer;
begin
  if Data = nil then
  begin
    for I := 0 to Doc.Count - 1 do FreeAndNil(Doc[I].VecShape);
    Exit;
  end;
  if not (Data is TVecUndoData) then Exit;
  U := TVecUndoData(Data);
  for I := 0 to Doc.Count - 1 do
  begin
    FreeAndNil(Doc[I].VecShape);
    if (I < U.List.Count) and (U.List[I] <> nil) then Doc[I].VecShape := TVecShape(U.List[I]).Clone;
  end;
end;

initialization
  RegisterFxpChunk('VSHP', SaveVecChunk, LoadVecChunk);
  RegisterUndoExtension(VecUndoCapture, VecUndoRestore);
end.
