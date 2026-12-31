unit ImgLiquify;

(*
  FMXPaint - Liquify (smartui workstream): the displacement mesh, its
  brushes, drawing, and the mesh as FMXPaint and Photoshop store it.

  The mesh. A grid of GW x GH points, one per Cell x Cell block of pixels
  (Photoshop uses 4), centred on its block: point (i, j) sits at document
  (OrgX + Cell (i + 1/2), OrgY + Cell (j + 1/2)). Each point holds a
  displacement (DX, DY) in pixels. It is a BACKWARD map: the output pixel
  at p shows the picture at p + d(p), d interpolated bilinearly between
  the points (held at the outer points' value up to the mesh's edge; zero
  outside the mesh). The picture is sampled bilinearly in premultiplied
  colour.

  This is how Photoshop's Liquify smart filter reads: fitted on a
  Photoshop-made file (ag-psd's test 'smart-filters-2', MIT) - a 64 x 64
  mesh on a 256 x 256 canvas. A forward reading of the same mesh is 15x
  worse. smart13: with the smart object's picture reduced the way
  Photoshop reduces it (ImgSmartPlace) the render agrees with Photoshop's
  stored pixels (mean 1.13, 0.4 % of pixels more than 8 off, premultiplied;
  before: 4.41, 19.9 %), so such a file opens with Liquify drawn live. A
  local optical-flow check of the residual shows the geometry right to
  about 0.1 px everywhere. Measured there: the mesh interpolated
  bilinearly fits as well as bicubically, and the picture sampled
  bilinearly fits better than bicubic (Keys / B-spline) or supersampled
  bilinear once the placement is right (Patchy's notes on Photoshop's
  other distortion filters say the same: bilinear, with sub-pixel jitter).

  Photoshop's mesh ('LqMe' raw data in the 'LqFy' filter object):
    u32 BE 4 (a version), 'yfqLhseM' ("LqfyMesh" as little-endian
    four-character codes), then little-endian:
    i32 2, i32 GW, i32 GH,
    i32 0, i32 1, i32 left, top, right, bottom (the edited area, pixels),
    i32 0, i32 0, i32 image width, image height,
    then per row of points: alternating runs, starting with an empty one:
    i32 n (n points with no displacement), i32 m, m x (f32 dx, f32 dy)
    (m points with data), ... until the row's GW points are covered.
    dx, dy are in units of the cell (image width / GW).
  Read by LiqDecodePs (also the older layouts ImgSmartFx2 documents: raw
  f32 pairs, or runs without the 40-byte header) and written by
  LiqEncodePs in the layout above, so FMXPaint reads its own files back.
  Whether Photoshop accepts a mesh written here could not be checked.
  The fields 0, 1 and 0, 0 are written as Photoshop wrote them; their
  meaning is unknown.

  FMXPaint's bytes ('LQM1', the smart filter's Data): 'LQM1', i32 GW,
  i32 GH, GW x GH x (f32 dx, f32 dy) in cell units, then optionally
  'LQG1', f32 cell (pixels; 0 = fit the mesh to the picture it draws on),
  i32 OrgX, i32 OrgY. Older data without 'LQG1' fits the picture.

  Brushes (LiqDab): forward warp, reconstruct, twirl clockwise / counter-
  clockwise, pucker, bloat, push left, freeze and thaw. Each dab maps the
  output under the brush by a small transform T (a push, a rotation, a
  scale) weighted by the brush: d'(p) = q - p + d(q), q = T^-1(p), so the
  content under the brush moves by T. Weight: Pressure / 100 x a falloff
  that is flat to (1 - Density / 100) of the radius and eases out to the
  edge (cosine), x (1 - frozen). Twirl, pucker, bloat and reconstruct
  apply per dab at Rate / 100. The freeze mask lives with the mesh in the
  editor only (it is not stored).

  Strokes as text (for macros and replay, LiqReplay):
    "<tool> <size> <density> <pressure> <rate> x,y x,y ...;<tool> ..."
    tools: forward reconstruct twirl-cw twirl-ccw pucker bloat push-left
    freeze thaw; "reset" alone clears the mesh. Coordinates in document
    pixels; repeated points are dabs held in place (twirl, bloat...).
    Dabs are spaced along the stroke at a tenth of the brush size.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore;

type
  TLiqSingles = array of Single;

  TLiqTool = (ltForward, ltReconstruct, ltTwirlCW, ltTwirlCCW, ltPucker, ltBloat,
    ltPushLeft, ltFreeze, ltThaw);

  TLiqBrush = record
    Size: Single;      (* diameter, pixels *)
    Density: Single;   (* 0..100: how far in the edge softens *)
    Pressure: Single;  (* 0..100 *)
    Rate: Single;      (* 0..100: twirl / pucker / bloat / reconstruct per dab *)
  end;

  TLiquifyMesh = class
  public
    GW, GH: Integer;
    Cell: Single;            (* pixels per point; 0 = fit the picture drawn on *)
    OrgX, OrgY: Integer;     (* document position of the mesh's corner *)
    DX, DY: TLiqSingles;     (* pixels *)
    Freeze: TLiqSingles;     (* 0..1; editor only *)
    constructor CreateGrid(AGW, AGH: Integer; ACell: Single; AOrgX, AOrgY: Integer);
    (* a mesh over a W x H canvas, one point per Cell pixels *)
    constructor CreateFor(W, H: Integer; ACell: Single = 4);
    function Clone: TLiquifyMesh;
    procedure Assign(M: TLiquifyMesh);
    procedure Reset;
    function IsIdentity: Boolean;
    function Same(M: TLiquifyMesh): Boolean;
    (* the displacement at document point (X, Y) (pixels) *)
    procedure DispAt(X, Y: Single; out ADX, ADY: Single);
    (* the area the mesh covers (document) *)
    function Bounds: TIntRect;
    function PointX(I: Integer): Single;
    function PointY(J: Integer): Single;
    (* Cell for drawing on a W wide picture *)
    function CellFor(W: Integer): Single;
  end;

  (* a stroke in progress (the editor and the replay share it, so a live
     stroke and its replay give the same mesh) *)
  TLiqStroke = record
    Tool: TLiqTool;
    Brush: TLiqBrush;
    LastX, LastY: Single; (* the last dab *)
    Started: Boolean;
  end;

(* ---- bytes ---- *)
function LiqToBytes(M: TLiquifyMesh): TBytes;
(* nil when the bytes are not a mesh *)
function LiqFromBytes(const B: TBytes): TLiquifyMesh;
(* Photoshop's raw 'LqMe' data *)
function LiqEncodePs(M: TLiquifyMesh): TBytes;
function LiqDecodePs(const Raw: TBytes; out M: TLiquifyMesh; out Why: string): Boolean;

(* ---- drawing ---- *)
(* Out (pixel (u, v) covers document OutL + u / OutScale ...) shows Src
   (pixel (i, j) covers document SrcL + i / SrcScale ...) through the mesh.
   Scales let the editor preview at a reduced size. *)
procedure LiqRender(M: TLiquifyMesh; Src: TRaster; SrcL, SrcT, SrcScale: Single;
  Dst: TRaster; OutL, OutT, OutScale: Single);
(* R (at document RL, RT) through the mesh; R may grow to the mesh's area
   (then cropped to what is not transparent): RL, RT follow *)
procedure LiqApply(M: TLiquifyMesh; var R: TRaster; var RL, RT: Integer);
(* the same for bytes (LiqToBytes); a mesh with Cell 0 fits R *)
procedure LiqApplyBytes(const Data: TBytes; var R: TRaster; var RL, RT: Integer);

(* ---- brushes ---- *)
function LiqBrush(Size, Density, Pressure, Rate: Single): TLiqBrush;
function LiqToolName(T: TLiqTool): string;
function LiqToolFromName(const S: string; out T: TLiqTool): Boolean;
(* one dab at (X, Y); (VX, VY): the stroke's move since the last dab *)
procedure LiqDab(M: TLiquifyMesh; Tool: TLiqTool; const B: TLiqBrush; X, Y, VX, VY: Single);
procedure LiqStrokeBegin(M: TLiquifyMesh; var S: TLiqStroke; Tool: TLiqTool; const B: TLiqBrush; X, Y: Single);
procedure LiqStrokeTo(M: TLiquifyMesh; var S: TLiqStroke; X, Y: Single);
(* replays strokes (the text form above) on M; raises EConvertError on bad text *)
procedure LiqReplay(M: TLiquifyMesh; const Strokes: string);
(* the text of one stroke *)
function LiqStrokeText(Tool: TLiqTool; const B: TLiqBrush; const Pts: array of Single): string;

const
  LiqMagic = 'LQM1';
  LiqGeoMagic = 'LQG1';
  LiqPsMarker = 'yfqLhseM';

implementation

{ ---- little helpers ---- }

function LeI32(const B: TBytes; P: Integer): Integer;
begin
  Result := Integer(Cardinal(B[P]) or (Cardinal(B[P + 1]) shl 8) or (Cardinal(B[P + 2]) shl 16) or
    (Cardinal(B[P + 3]) shl 24));
end;

function BeI32(const B: TBytes; P: Integer): Integer;
begin
  Result := Integer((Cardinal(B[P]) shl 24) or (Cardinal(B[P + 1]) shl 16) or (Cardinal(B[P + 2]) shl 8) or
    Cardinal(B[P + 3]));
end;

function LeF32(const B: TBytes; P: Integer): Single;
var
  C: Cardinal;
  F: Single;
begin
  C := Cardinal(LeI32(B, P));
  Move(C, F, 4);
  Result := F;
end;

type
  TOut = record
    B: TBytes;
    N: Integer;
  end;

procedure OGrow(var O: TOut; K: Integer);
begin
  if O.N + K > Length(O.B) then SetLength(O.B, Max(64, 2 * (O.N + K)));
end;

procedure OI32(var O: TOut; V: Integer);
var
  C: Cardinal;
begin
  OGrow(O, 4);
  C := Cardinal(V);
  O.B[O.N] := C and $FF;
  O.B[O.N + 1] := (C shr 8) and $FF;
  O.B[O.N + 2] := (C shr 16) and $FF;
  O.B[O.N + 3] := (C shr 24) and $FF;
  Inc(O.N, 4);
end;

procedure OBeI32(var O: TOut; V: Integer);
var
  C: Cardinal;
begin
  OGrow(O, 4);
  C := Cardinal(V);
  O.B[O.N] := (C shr 24) and $FF;
  O.B[O.N + 1] := (C shr 16) and $FF;
  O.B[O.N + 2] := (C shr 8) and $FF;
  O.B[O.N + 3] := C and $FF;
  Inc(O.N, 4);
end;

procedure OF32(var O: TOut; V: Single);
var
  C: Cardinal;
begin
  Move(V, C, 4);
  OI32(O, Integer(C));
end;

procedure OStr(var O: TOut; const S: string);
var
  I: Integer;
begin
  OGrow(O, Length(S));
  for I := 1 to Length(S) do
  begin
    O.B[O.N] := Ord(S[I]) and $FF;
    Inc(O.N);
  end;
end;

function ODone(var O: TOut): TBytes;
begin
  SetLength(O.B, O.N);
  Result := O.B;
end;

function HasStr(const B: TBytes; P: Integer; const S: string): Boolean;
var
  I: Integer;
begin
  Result := (P >= 0) and (P + Length(S) <= Length(B));
  if not Result then Exit;
  for I := 1 to Length(S) do
    if B[P + I - 1] <> Ord(S[I]) then Exit(False);
end;

function FindStr(const B: TBytes; const S: string): Integer;
var
  I: Integer;
begin
  for I := 0 to Length(B) - Length(S) do
    if HasStr(B, I, S) then Exit(I);
  Result := -1;
end;

{ ---- TLiquifyMesh ---- }

constructor TLiquifyMesh.CreateGrid(AGW, AGH: Integer; ACell: Single; AOrgX, AOrgY: Integer);
begin
  inherited Create;
  GW := Max(1, AGW);
  GH := Max(1, AGH);
  Cell := ACell;
  OrgX := AOrgX;
  OrgY := AOrgY;
  SetLength(DX, GW * GH);
  SetLength(DY, GW * GH);
  SetLength(Freeze, GW * GH);
  Reset;
end;

constructor TLiquifyMesh.CreateFor(W, H: Integer; ACell: Single);
begin
  if ACell <= 0 then ACell := 4;
  CreateGrid(Max(1, Ceil(W / ACell)), Max(1, Ceil(H / ACell)), ACell, 0, 0);
end;

function TLiquifyMesh.Clone: TLiquifyMesh;
begin
  Result := TLiquifyMesh.CreateGrid(GW, GH, Cell, OrgX, OrgY);
  Result.Assign(Self);
end;

procedure TLiquifyMesh.Assign(M: TLiquifyMesh);
begin
  GW := M.GW;
  GH := M.GH;
  Cell := M.Cell;
  OrgX := M.OrgX;
  OrgY := M.OrgY;
  DX := Copy(M.DX, 0, Length(M.DX));
  DY := Copy(M.DY, 0, Length(M.DY));
  Freeze := Copy(M.Freeze, 0, Length(M.Freeze));
  if Length(Freeze) <> GW * GH then
  begin
    SetLength(Freeze, GW * GH);
    FillChar(Freeze[0], Length(Freeze) * SizeOf(Single), 0);
  end;
end;

procedure TLiquifyMesh.Reset;
var
  I: Integer;
begin
  for I := 0 to GW * GH - 1 do
  begin
    DX[I] := 0;
    DY[I] := 0;
  end;
end;

function TLiquifyMesh.IsIdentity: Boolean;
var
  I: Integer;
begin
  for I := 0 to GW * GH - 1 do
    if (DX[I] <> 0) or (DY[I] <> 0) then Exit(False);
  Result := True;
end;

function TLiquifyMesh.Same(M: TLiquifyMesh): Boolean;
var
  I: Integer;
begin
  Result := (M <> nil) and (M.GW = GW) and (M.GH = GH) and (M.OrgX = OrgX) and (M.OrgY = OrgY) and
    (Abs(M.Cell - Cell) < 1E-4);
  if not Result then Exit;
  for I := 0 to GW * GH - 1 do
    if (Abs(M.DX[I] - DX[I]) > 1E-4) or (Abs(M.DY[I] - DY[I]) > 1E-4) then Exit(False);
end;

function TLiquifyMesh.CellFor(W: Integer): Single;
begin
  if Cell > 0 then Result := Cell else Result := W / GW;
end;

function TLiquifyMesh.PointX(I: Integer): Single;
begin
  Result := OrgX + Cell * (I + 0.5);
end;

function TLiquifyMesh.PointY(J: Integer): Single;
begin
  Result := OrgY + Cell * (J + 0.5);
end;

function TLiquifyMesh.Bounds: TIntRect;
begin
  Result := IntRect(OrgX, OrgY, OrgX + Ceil(GW * Cell), OrgY + Ceil(GH * Cell));
end;

procedure TLiquifyMesh.DispAt(X, Y: Single; out ADX, ADY: Single);
var
  GX, GY, FX, FY: Single;
  I0, J0, I1, J1, K00, K10, K01, K11: Integer;
begin
  ADX := 0;
  ADY := 0;
  if Cell <= 0 then Exit;
  X := X - OrgX;
  Y := Y - OrgY;
  if (X < 0) or (Y < 0) or (X >= GW * Cell) or (Y >= GH * Cell) then Exit;
  GX := EnsureRange(X / Cell - 0.5, 0, GW - 1);
  GY := EnsureRange(Y / Cell - 0.5, 0, GH - 1);
  I0 := Min(Trunc(GX), GW - 1);
  J0 := Min(Trunc(GY), GH - 1);
  I1 := Min(I0 + 1, GW - 1);
  J1 := Min(J0 + 1, GH - 1);
  FX := GX - I0;
  FY := GY - J0;
  K00 := J0 * GW + I0;
  K10 := J0 * GW + I1;
  K01 := J1 * GW + I0;
  K11 := J1 * GW + I1;
  ADX := (DX[K00] * (1 - FX) + DX[K10] * FX) * (1 - FY) + (DX[K01] * (1 - FX) + DX[K11] * FX) * FY;
  ADY := (DY[K00] * (1 - FX) + DY[K10] * FX) * (1 - FY) + (DY[K01] * (1 - FX) + DY[K11] * FX) * FY;
end;

{ ---- bytes ---- }

function LiqToBytes(M: TLiquifyMesh): TBytes;
var
  O: TOut;
  I: Integer;
  C: Single;
begin
  O.N := 0;
  O.B := nil;
  OStr(O, LiqMagic);
  OI32(O, M.GW);
  OI32(O, M.GH);
  C := M.Cell;
  if C <= 0 then C := 1;
  for I := 0 to M.GW * M.GH - 1 do
  begin
    OF32(O, M.DX[I] / C);
    OF32(O, M.DY[I] / C);
  end;
  OStr(O, LiqGeoMagic);
  OF32(O, M.Cell);
  OI32(O, M.OrgX);
  OI32(O, M.OrgY);
  Result := ODone(O);
end;

function LiqFromBytes(const B: TBytes): TLiquifyMesh;
var
  GW, GH, I, P: Integer;
  C: Single;
begin
  Result := nil;
  if (Length(B) < 12) or not HasStr(B, 0, LiqMagic) then Exit;
  GW := LeI32(B, 4);
  GH := LeI32(B, 8);
  if (GW < 1) or (GH < 1) or (GW > 30000) or (GH > 30000) or (12 + Int64(GW) * GH * 8 > Length(B)) then Exit;
  P := 12 + GW * GH * 8;
  Result := TLiquifyMesh.CreateGrid(GW, GH, 0, 0, 0);
  if HasStr(B, P, LiqGeoMagic) and (P + 16 <= Length(B)) then
  begin
    Result.Cell := LeF32(B, P + 4);
    if IsNan(Result.Cell) or (Result.Cell < 0) or (Result.Cell > 4096) then Result.Cell := 0;
    Result.OrgX := LeI32(B, P + 8);
    Result.OrgY := LeI32(B, P + 12);
  end;
  (* cell units; a fitted mesh (Cell 0) keeps them until it is drawn *)
  C := Result.Cell;
  if C <= 0 then C := 1;
  for I := 0 to GW * GH - 1 do
  begin
    Result.DX[I] := LeF32(B, 12 + 8 * I) * C;
    Result.DY[I] := LeF32(B, 16 + 8 * I) * C;
  end;
end;

function LiqEncodePs(M: TLiquifyMesh): TBytes;
var
  O: TOut;
  X, Y, X0, N, K, L, T, R, Bt, W, H: Integer;
  C, Dv: Single;

  function Moved(I: Integer): Boolean;
  begin
    Moved := (M.DX[I] <> 0) or (M.DY[I] <> 0);
  end;

begin
  O.N := 0;
  O.B := nil;
  C := M.Cell;
  Dv := C;
  (* a fitted mesh keeps cell units; it is written as 4 pixels a cell *)
  if C <= 0 then
  begin
    C := 4;
    Dv := 1;
  end;
  W := Round(M.GW * C);
  H := Round(M.GH * C);
  (* the edited area *)
  L := W;
  T := H;
  R := 0;
  Bt := 0;
  for Y := 0 to M.GH - 1 do
    for X := 0 to M.GW - 1 do
      if Moved(Y * M.GW + X) then
      begin
        L := Min(L, Floor(X * C));
        T := Min(T, Floor(Y * C));
        R := Max(R, Ceil((X + 1) * C));
        Bt := Max(Bt, Ceil((Y + 1) * C));
      end;
  if R <= L then
  begin
    L := 0;
    T := 0;
    R := 0;
    Bt := 0;
  end;
  OBeI32(O, 4);
  OStr(O, LiqPsMarker);
  OI32(O, 2);
  OI32(O, M.GW);
  OI32(O, M.GH);
  OI32(O, 0);
  OI32(O, 1);
  OI32(O, L);
  OI32(O, T);
  OI32(O, R);
  OI32(O, Bt);
  OI32(O, 0);
  OI32(O, 0);
  OI32(O, W);
  OI32(O, H);
  for Y := 0 to M.GH - 1 do
  begin
    X := 0;
    while X < M.GW do
    begin
      (* an empty run (may be 0) *)
      X0 := X;
      while (X < M.GW) and not Moved(Y * M.GW + X) do Inc(X);
      OI32(O, X - X0);
      if X >= M.GW then Break;
      X0 := X;
      while (X < M.GW) and Moved(Y * M.GW + X) do Inc(X);
      N := X - X0;
      OI32(O, N);
      for K := X0 to X - 1 do
      begin
        OF32(O, M.DX[Y * M.GW + K] / Dv);
        OF32(O, M.DY[Y * M.GW + K] / Dv);
      end;
    end;
  end;
  Result := ODone(O);
end;

function SaneF(F: Single; Lim: Single): Boolean;
begin
  Result := not IsNan(F) and not IsInfinite(F) and (Abs(F) <= Lim);
end;

(* raw f32 pairs from P (cell units) *)
function TryRaw(const B: TBytes; P: Integer; M: TLiquifyMesh): Boolean;
var
  I: Integer;
  Lim: Single;
begin
  Result := False;
  if (P < 0) or (Int64(M.GW) * M.GH * 8 > Length(B) - P) then Exit;
  if Length(B) - P - Int64(M.GW) * M.GH * 8 > 64 then Exit;
  Lim := 4 * Max(M.GW, M.GH) + 64;
  for I := 0 to M.GW * M.GH - 1 do
  begin
    M.DX[I] := LeF32(B, P + 8 * I);
    M.DY[I] := LeF32(B, P + 8 * I + 4);
    if not SaneF(M.DX[I], Lim) or not SaneF(M.DY[I], Lim) then Exit;
  end;
  Result := True;
end;

(* per row: alternating empty runs and data runs, starting empty *)
function TryRle(const B: TBytes; P: Integer; M: TLiquifyMesh): Boolean;
var
  Y, X, N, I, K: Integer;
  Empty: Boolean;
  Lim: Single;
begin
  Result := False;
  M.Reset;
  Lim := 4 * Max(M.GW, M.GH) + 64;
  for Y := 0 to M.GH - 1 do
  begin
    X := 0;
    Empty := True;
    while X < M.GW do
    begin
      if P + 4 > Length(B) then Exit;
      N := LeI32(B, P);
      Inc(P, 4);
      if (N < 0) or (X + N > M.GW) then Exit;
      if not Empty then
      begin
        if N = 0 then Exit;
        if P + 8 * N > Length(B) then Exit;
        for I := 0 to N - 1 do
        begin
          K := Y * M.GW + X + I;
          M.DX[K] := LeF32(B, P);
          M.DY[K] := LeF32(B, P + 4);
          if not SaneF(M.DX[K], Lim) or not SaneF(M.DY[K], Lim) then Exit;
          Inc(P, 8);
        end;
      end;
      Inc(X, N);
      Empty := not Empty;
    end;
  end;
  Result := Length(B) - P <= 64;
end;

function LiqDecodePs(const Raw: TBytes; out M: TLiquifyMesh; out Why: string): Boolean;
var
  Mk, Ver, GW, GH, Hd, I, IW, IH: Integer;
  Ok, HasHeader: Boolean;
begin
  Result := False;
  M := nil;
  Mk := FindStr(Raw, LiqPsMarker);
  if Mk < 0 then
  begin
    Why := 'its mesh is not in the filter data';
    Exit;
  end;
  Ver := -1;
  if Mk >= 4 then
  begin
    Ver := LeI32(Raw, Mk - 4);
    if (Ver < 0) or (Ver > 255) then Ver := BeI32(Raw, Mk - 4);
  end;
  if Mk + 20 > Length(Raw) then
  begin
    Why := 'its mesh header is cut short';
    Exit;
  end;
  Hd := LeI32(Raw, Mk + 8);
  GW := LeI32(Raw, Mk + 12);
  GH := LeI32(Raw, Mk + 16);
  if (GW <= 0) or (GH <= 0) or (GW > 30000) or (GH > 30000) then
  begin
    GW := BeI32(Raw, Mk + 12);
    GH := BeI32(Raw, Mk + 16);
  end;
  if (GW <= 1) or (GH <= 1) or (GW > 30000) or (GH > 30000) or (Int64(GW) * GH > 64000000) then
  begin
    Why := Format('its mesh (version %d) has a size this program cannot read', [Ver]);
    Exit;
  end;
  M := TLiquifyMesh.CreateGrid(GW, GH, 0, 0, 0);
  (* the 40-byte header with the edited area and the image size *)
  HasHeader := Mk + 60 <= Length(Raw);
  IW := 0;
  IH := 0;
  if HasHeader then
  begin
    IW := LeI32(Raw, Mk + 52);
    IH := LeI32(Raw, Mk + 56);
  end;
  Ok := False;
  if HasHeader then Ok := TryRle(Raw, Mk + 60, M) or TryRaw(Raw, Mk + 60, M);
  if not Ok then Ok := TryRaw(Raw, Mk + 20, M) or TryRle(Raw, Mk + 20, M);
  if not Ok then
  begin
    FreeAndNil(M);
    Why := Format('its mesh (version %d, header %d, %d x %d points) is in a layout this program does not ' +
      'know', [Ver, Hd, GW, GH]);
    Exit;
  end;
  (* the image size gives the cell; without it the mesh fits the picture *)
  if HasHeader and (IW > 0) and (IH > 0) and (Abs(IW / GW - IH / GH) < 1) and (IW / GW >= 1) then
    M.Cell := IW / GW
  else
    M.Cell := 0;
  if M.Cell > 0 then
    for I := 0 to GW * GH - 1 do
    begin
      M.DX[I] := M.DX[I] * M.Cell;
      M.DY[I] := M.DY[I] * M.Cell;
    end;
  Why := '';
  Result := True;
end;

{ ---- drawing ---- }

procedure LiqRender(M: TLiquifyMesh; Src: TRaster; SrcL, SrcT, SrcScale: Single;
  Dst: TRaster; OutL, OutT, OutScale: Single);
var
  U, V, SW, SH, X0, Y0, X1, Y1: Integer;
  PX, PY, DDX, DDY, SX, SY, FX, FY, W00, W10, W01, W11, A, R, G, B, WA: Single;
  D: PPixel;
  Cell: Single;
  Saved: Single;

  procedure Acc(X, Y: Integer; Wt: Single);
  var
    P: PPixel;
    Pa: Single;
  begin
    if (Wt <= 0) or (X < 0) or (Y < 0) or (X >= SW) or (Y >= SH) then Exit;
    P := Src.PixelPtr(X, Y);
    if P^.A = 0 then Exit;
    Pa := P^.A * Wt;
    A := A + Pa;
    R := R + P^.R * Pa;
    G := G + P^.G * Pa;
    B := B + P^.B * Pa;
  end;

begin
  SW := Src.Width;
  SH := Src.Height;
  Saved := M.Cell;
  Cell := M.Cell;
  (* a fitted mesh: its cells follow the picture *)
  if Cell <= 0 then
  begin
    Cell := (SW / SrcScale) / M.GW;
    M.Cell := Cell;
    M.OrgX := Round(SrcL);
    M.OrgY := Round(SrcT);
    (* cell units to pixels for this draw *)
  end;
  try
    for V := 0 to Dst.Height - 1 do
    begin
      if Dst.Width = 0 then Break;
      D := Dst.PixelPtr(0, V);
      PY := OutT + (V + 0.5) / OutScale;
      for U := 0 to Dst.Width - 1 do
      begin
        PX := OutL + (U + 0.5) / OutScale;
        M.DispAt(PX, PY, DDX, DDY);
        if Saved <= 0 then
        begin
          DDX := DDX * Cell;
          DDY := DDY * Cell;
        end;
        SX := (PX + DDX - SrcL) * SrcScale - 0.5;
        SY := (PY + DDY - SrcT) * SrcScale - 0.5;
        X0 := Floor(SX);
        Y0 := Floor(SY);
        X1 := X0 + 1;
        Y1 := Y0 + 1;
        FX := SX - X0;
        FY := SY - Y0;
        W00 := (1 - FX) * (1 - FY);
        W10 := FX * (1 - FY);
        W01 := (1 - FX) * FY;
        W11 := FX * FY;
        A := 0;
        R := 0;
        G := 0;
        B := 0;
        Acc(X0, Y0, W00);
        Acc(X1, Y0, W10);
        Acc(X0, Y1, W01);
        Acc(X1, Y1, W11);
        if A <= 0.5 / 255 then
          D^ := MakePixel(0, 0, 0, 0)
        else
        begin
          WA := 1 / A;
          D^ := MakePixel(EnsureRange(Round(R * WA), 0, 255), EnsureRange(Round(G * WA), 0, 255),
            EnsureRange(Round(B * WA), 0, 255), EnsureRange(Round(A), 0, 255));
        end;
        Inc(D);
      end;
    end;
  finally
    if Saved <= 0 then
    begin
      M.Cell := Saved;
      M.OrgX := 0;
      M.OrgY := 0;
    end;
  end;
end;

function AlphaBox(R: TRaster): TIntRect;
var
  X, Y: Integer;
  P: PPixel;
begin
  Result := IntRect(R.Width, R.Height, 0, 0);
  for Y := 0 to R.Height - 1 do
  begin
    P := R.PixelPtr(0, Y);
    for X := 0 to R.Width - 1 do
    begin
      if P^.A <> 0 then
      begin
        if X < Result.Left then Result.Left := X;
        if X + 1 > Result.Right then Result.Right := X + 1;
        if Y < Result.Top then Result.Top := Y;
        if Y + 1 > Result.Bottom then Result.Bottom := Y + 1;
      end;
      Inc(P);
    end;
  end;
end;

procedure LiqApply(M: TLiquifyMesh; var R: TRaster; var RL, RT: Integer);
var
  Area, MB, B: TIntRect;
  T: TRaster;
  Fit: Boolean;
begin
  if (M = nil) or (R = nil) or (R.Width = 0) or (R.Height = 0) or M.IsIdentity then Exit;
  Fit := M.Cell <= 0;
  Area := IntRect(RL, RT, RL + R.Width, RT + R.Height);
  if not Fit then
  begin
    MB := M.Bounds;
    Area := UnionIntRect(Area, MB);
  end;
  T := TRaster.Create(RectWidth(Area), RectHeight(Area));
  try
    LiqRender(M, R, RL, RT, 1, T, Area.Left, Area.Top, 1);
    B := AlphaBox(T);
    if RectIsEmpty(B) then B := IntRect(0, 0, 1, 1);
    if (B.Left > 0) or (B.Top > 0) or (B.Right < T.Width) or (B.Bottom < T.Height) then T.Crop(B);
    R.Free;
    R := T;
    T := nil;
    RL := Area.Left + B.Left;
    RT := Area.Top + B.Top;
  finally
    T.Free;
  end;
end;

procedure LiqApplyBytes(const Data: TBytes; var R: TRaster; var RL, RT: Integer);
var
  M: TLiquifyMesh;
begin
  M := LiqFromBytes(Data);
  try
    LiqApply(M, R, RL, RT);
  finally
    M.Free;
  end;
end;

{ ---- brushes ---- }

const
  ToolNames: array[TLiqTool] of string = ('forward', 'reconstruct', 'twirl-cw', 'twirl-ccw', 'pucker',
    'bloat', 'push-left', 'freeze', 'thaw');

function LiqBrush(Size, Density, Pressure, Rate: Single): TLiqBrush;
begin
  Result.Size := Max(1, Size);
  Result.Density := EnsureRange(Density, 0, 100);
  Result.Pressure := EnsureRange(Pressure, 0, 100);
  Result.Rate := EnsureRange(Rate, 0, 100);
end;

function LiqToolName(T: TLiqTool): string;
begin
  Result := ToolNames[T];
end;

function LiqToolFromName(const S: string; out T: TLiqTool): Boolean;
var
  K: TLiqTool;
begin
  for K := Low(TLiqTool) to High(TLiqTool) do
    if SameText(ToolNames[K], Trim(S)) then
    begin
      T := K;
      Exit(True);
    end;
  T := ltForward;
  Result := False;
end;

function Falloff(T, Density: Single): Single;
var
  H: Single;
begin
  if T >= 1 then Exit(0);
  H := 1 - Density / 100;
  if T <= H then Exit(1);
  Result := 0.5 * (1 + Cos(Pi * (T - H) / Max(1E-6, 1 - H)));
end;

procedure LiqDab(M: TLiquifyMesh; Tool: TLiqTool; const B: TLiqBrush; X, Y, VX, VY: Single);
var
  Rad, Wt, PX, PY, QX, QY, ODX, ODY, Ang, Cs, Sn, Sc, K2: Single;
  I, J, I0, I1, J0, J1, K, F: Integer;
  Old: TLiquifyMesh;
  NDX, NDY: TLiqSingles;
begin
  if (M = nil) or (M.Cell <= 0) then Exit;
  Rad := B.Size / 2;
  I0 := Max(0, Floor((X - Rad - M.OrgX) / M.Cell - 0.5));
  I1 := Min(M.GW - 1, Ceil((X + Rad - M.OrgX) / M.Cell - 0.5));
  J0 := Max(0, Floor((Y - Rad - M.OrgY) / M.Cell - 0.5));
  J1 := Min(M.GH - 1, Ceil((Y + Rad - M.OrgY) / M.Cell - 0.5));
  if (I1 < I0) or (J1 < J0) then Exit;
  if Tool in [ltFreeze, ltThaw] then
  begin
    for J := J0 to J1 do
      for I := I0 to I1 do
      begin
        K := J * M.GW + I;
        Wt := B.Pressure / 100 * Falloff(Hypot(M.PointX(I) - X, M.PointY(J) - Y) / Rad, B.Density);
        if Tool = ltFreeze then M.Freeze[K] := Max(M.Freeze[K], Wt)
        else M.Freeze[K] := Max(0, M.Freeze[K] - Wt);
      end;
    Exit;
  end;
  (* M itself is written only after the loop, so it is the old mesh here *)
  Old := M;
  NDX := nil;
  NDY := nil;
  SetLength(NDX, (I1 - I0 + 1) * (J1 - J0 + 1));
  SetLength(NDY, Length(NDX));
  try
    for J := J0 to J1 do
      for I := I0 to I1 do
      begin
        K := J * M.GW + I;
        PX := M.PointX(I);
        PY := M.PointY(J);
        Wt := B.Pressure / 100 * Falloff(Hypot(PX - X, PY - Y) / Rad, B.Density) * (1 - M.Freeze[K]);
        F := (J - J0) * (I1 - I0 + 1) + (I - I0);
        NDX[F] := M.DX[K];
        NDY[F] := M.DY[K];
        if Wt <= 0 then Continue;
        if Tool = ltReconstruct then
        begin
          Sc := 1 - Wt * Max(0.02, B.Rate / 100) * 0.5;
          NDX[F] := M.DX[K] * Sc;
          NDY[F] := M.DY[K] * Sc;
          Continue;
        end;
        case Tool of
          ltForward:
            begin
              QX := PX - Wt * VX;
              QY := PY - Wt * VY;
            end;
          ltPushLeft:
            begin
              (* the move turned a quarter to the left: dragging up pushes left *)
              QX := PX - Wt * VY;
              QY := PY + Wt * VX;
            end;
          ltTwirlCW, ltTwirlCCW:
            begin
              Ang := Wt * Max(0.02, B.Rate / 100) * 0.15;
              if Tool = ltTwirlCCW then Ang := -Ang;
              (* the content turns by Ang (clockwise on screen): sample turned back *)
              Cs := Cos(Ang);
              Sn := Sin(Ang);
              QX := X + (PX - X) * Cs + (PY - Y) * Sn;
              QY := Y - (PX - X) * Sn + (PY - Y) * Cs;
            end;
        else
          begin
            (* pucker: the content shrinks towards the centre; bloat: grows *)
            K2 := Wt * Max(0.02, B.Rate / 100) * 0.08;
            if Tool = ltPucker then Sc := 1 + K2 else Sc := 1 - K2;
            QX := X + (PX - X) * Sc;
            QY := Y + (PY - Y) * Sc;
          end;
        end;
        Old.DispAt(QX, QY, ODX, ODY);
        (* outside the mesh the old displacement is none *)
        NDX[F] := QX - PX + ODX;
        NDY[F] := QY - PY + ODY;
      end;
    for J := J0 to J1 do
      for I := I0 to I1 do
      begin
        K := (J - J0) * (I1 - I0 + 1) + (I - I0);
        M.DX[J * M.GW + I] := NDX[K];
        M.DY[J * M.GW + I] := NDY[K];
      end;
  finally
    NDX := nil;
    NDY := nil;
  end;
end;

procedure LiqStrokeBegin(M: TLiquifyMesh; var S: TLiqStroke; Tool: TLiqTool; const B: TLiqBrush; X, Y: Single);
begin
  S.Tool := Tool;
  S.Brush := B;
  S.LastX := X;
  S.LastY := Y;
  S.Started := True;
  (* the tools that act in place dab at once; the pushing ones need a move *)
  if not (Tool in [ltForward, ltPushLeft]) then LiqDab(M, Tool, B, X, Y, 0, 0);
end;

procedure LiqStrokeTo(M: TLiquifyMesh; var S: TLiqStroke; X, Y: Single);
var
  Len, Step, UX, UY, NX, NY: Single;
  K, N: Integer;
begin
  if not S.Started then Exit;
  Len := Hypot(X - S.LastX, Y - S.LastY);
  if Len < 1E-6 then
  begin
    (* held in place *)
    if not (S.Tool in [ltForward, ltPushLeft]) then LiqDab(M, S.Tool, S.Brush, X, Y, 0, 0);
    Exit;
  end;
  (* dabs every Step along the way from the last dab; a shorter move
     waits for the next point *)
  Step := Max(0.5, S.Brush.Size / 10);
  N := Trunc(Len / Step);
  if N = 0 then Exit;
  UX := (X - S.LastX) / Len * Step;
  UY := (Y - S.LastY) / Len * Step;
  NX := S.LastX;
  NY := S.LastY;
  for K := 1 to N do
  begin
    NX := S.LastX + UX * K;
    NY := S.LastY + UY * K;
    LiqDab(M, S.Tool, S.Brush, NX, NY, UX, UY);
  end;
  S.LastX := NX;
  S.LastY := NY;
end;

function FloatStr(V: Single): string;
var
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Result := FloatToStrF(V, ffGeneral, 7, 0, FS);
end;

function ParseFloat(const S: string): Single;
var
  FS: TFormatSettings;
begin
  FS := FormatSettings;
  FS.DecimalSeparator := '.';
  Result := StrToFloat(Trim(S), FS);
end;

function LiqStrokeText(Tool: TLiqTool; const B: TLiqBrush; const Pts: array of Single): string;
var
  I: Integer;
begin
  Result := LiqToolName(Tool) + ' ' + FloatStr(B.Size) + ' ' + FloatStr(B.Density) + ' ' +
    FloatStr(B.Pressure) + ' ' + FloatStr(B.Rate);
  I := 0;
  while I + 1 <= High(Pts) do
  begin
    Result := Result + ' ' + FloatStr(Pts[I]) + ',' + FloatStr(Pts[I + 1]);
    Inc(I, 2);
  end;
end;

type
  TStrArr = array of string;

function SplitStr(const S: string; Sep: Char): TStrArr;
var
  I, N, St: Integer;
begin
  Result := nil;
  N := 0;
  St := 1;
  for I := 1 to Length(S) + 1 do
    if (I > Length(S)) or (S[I] = Sep) then
    begin
      if Trim(Copy(S, St, I - St)) <> '' then
      begin
        SetLength(Result, N + 1);
        Result[N] := Trim(Copy(S, St, I - St));
        Inc(N);
      end;
      St := I + 1;
    end;
end;

procedure LiqReplay(M: TLiquifyMesh; const Strokes: string);
var
  St, F: TStrArr;
  I, K, C: Integer;
  T: TLiqTool;
  B: TLiqBrush;
  S: TLiqStroke;
  X, Y: Single;
begin
  St := SplitStr(Strokes, ';');
  for I := 0 to High(St) do
  begin
    F := SplitStr(St[I], ' ');
    if Length(F) = 0 then Continue;
    if SameText(F[0], 'reset') then
    begin
      M.Reset;
      Continue;
    end;
    if not LiqToolFromName(F[0], T) then raise EConvertError.Create('Liquify: no tool "' + F[0] + '"');
    if Length(F) < 6 then raise EConvertError.Create('Liquify: a stroke needs size, density, pressure, rate and a point');
    B := LiqBrush(ParseFloat(F[1]), ParseFloat(F[2]), ParseFloat(F[3]), ParseFloat(F[4]));
    for K := 5 to High(F) do
    begin
      C := Pos(',', F[K]);
      if C = 0 then raise EConvertError.Create('Liquify: a point is x,y');
      X := ParseFloat(Copy(F[K], 1, C - 1));
      Y := ParseFloat(Copy(F[K], C + 1, MaxInt));
      if K = 5 then LiqStrokeBegin(M, S, T, B, X, Y) else LiqStrokeTo(M, S, X, Y);
    end;
  end;
end;

end.
