unit ImgSmartWarp;

(*
  FMXPaint - warped smart objects (smartplus workstream).

  Photoshop keeps a smart object's warp in the 'warp' descriptor of its
  'SoLd' block:

    warpStyle            enum: warpNone, warpCustom, or a preset (warpArc,
                         warpArcLower, warpArcUpper, warpArch, warpBulge,
                         warpShellLower, warpShellUpper, warpFlag,
                         warpWave, warpFish, warpRise, warpFisheye,
                         warpInflate, warpSqueeze, warpTwist)
    warpValue            the preset's bend, percent -100..100
    warpPerspective      the preset's horizontal distortion, percent
    warpPerspectiveOther the preset's vertical distortion, percent
    warpRotate           enum Ornt: Hrzn / Vrtc (the preset's orientation)
    bounds               the warped rectangle in the embedded file's pixels
                         ('Top ', 'Left', 'Btom', 'Rght')
    uOrder, vOrder       4, 4
    customEnvelopeWarp   'meshPoints': 'Hrzn' and 'Vrtc' unit-float lists
                         of 16 values - the 4 x 4 control points of a
                         bicubic Bezier patch, row by row from the top,
                         in the embedded file's pixels

  The warp acts on the embedded picture first; the smart object's corners
  (Trnf / nonAffineTransform) then place the warped picture, a projective
  map from the picture's rectangle to the corners.

  Rendering (SmartWarpRender): the patch is evaluated on a dense grid
  (8 to 64 cells a side), each grid point is taken through the corners'
  homography, and ImgWarp's mesh warp draws the picture through that grid
  (bilinear cells, inverse mapping with premultiplied sampling and an
  antialiased outer edge). With 16 cells to the patch's 3 the bilinear
  cells follow the cubic within a small fraction of a pixel.

  Custom warps use the 16 control points exactly. A preset whose mesh is
  in the file is drawn from the mesh too; a preset without one is drawn
  from this unit's own formula for the style, which is close in kind but
  not Photoshop's (Photoshop's preset formulas are not published).
  warp11: a preset without a mesh now uses ImgTextWarp's envelopes, fitted
  to Photoshop-made warped text (the same presets); the unit-square
  formulas below (PresetMap) are only the fallback.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgTransform, ImgWarp, ImgPsdDesc,
  ImgTextWarp; (* warp11 *)

type
  TSmartWarpMesh = array[0..15] of TFPoint;

  TSmartWarp = record
    Style: string;          (* 'warpNone', 'warpCustom', 'warpArc', ... *)
    Value: Single;          (* bend, percent *)
    PerspH, PerspV: Single; (* horizontal / vertical distortion, percent *)
    Vertical: Boolean;      (* warpRotate = Vrtc *)
    BoundsL, BoundsT, BoundsR, BoundsB: Single;
    HasMesh: Boolean;
    Mesh: TSmartWarpMesh;   (* row major, 4 x 4, picture pixels *)
  end;

function SmartWarpNone: TSmartWarp;
(* True when the warp changes anything *)
function SmartWarpActive(const W: TSmartWarp): Boolean;
(* the control points of a flat warp over the bounds *)
function SmartWarpFlatMesh(L, T, R, B: Single): TSmartWarpMesh;
(* True when the preset style is one this unit knows (or none / custom) *)
function SmartWarpStyleKnown(const Style: string): Boolean;
(* the warped position (picture pixels) of the bounds point at U, V (0..1) *)
function SmartWarpEval(const W: TSmartWarp; U, V: Double): TFPoint;
(* the picture warped and placed on Corners (document coordinates, the
   picture's TL TR BR BL); NewLeft / NewTop: the result's position *)
function SmartWarpRender(Pic: TRaster; const W: TSmartWarp; const Corners: TWarpQuad;
  out NewLeft, NewTop: Integer): TRaster;

(* the 'warp' descriptor object; False when it is not one this unit can
   draw (then Why says what) *)
function SmartWarpFromDesc(N: TPsdDescNode; PicW, PicH: Integer; out W: TSmartWarp; out Why: string): Boolean;
(* fills the 'warp' descriptor object N (members set, others kept) *)
procedure SmartWarpToDesc(const W: TSmartWarp; N: TPsdDescNode);

(* .fxp payload *)
function SmartWarpToBytes(const W: TSmartWarp): TBytes;
function SmartWarpFromBytes(const B: TBytes; var P: Integer; E: Integer; out W: TSmartWarp): Boolean;

implementation

const
  StyleNames: array[0..16] of string = ('warpNone', 'warpCustom', 'warpArc', 'warpArcLower',
    'warpArcUpper', 'warpArch', 'warpBulge', 'warpShellLower', 'warpShellUpper', 'warpFlag',
    'warpWave', 'warpFish', 'warpRise', 'warpFisheye', 'warpInflate', 'warpSqueeze', 'warpTwist');

function SmartWarpNone: TSmartWarp;
begin
  Result.Style := 'warpNone';
  Result.Value := 0;
  Result.PerspH := 0;
  Result.PerspV := 0;
  Result.Vertical := False;
  Result.BoundsL := 0;
  Result.BoundsT := 0;
  Result.BoundsR := 0;
  Result.BoundsB := 0;
  Result.HasMesh := False;
  Result.Mesh := SmartWarpFlatMesh(0, 0, 0, 0);
end;

function SmartWarpFlatMesh(L, T, R, B: Single): TSmartWarpMesh;
var
  I, J: Integer;
begin
  for J := 0 to 3 do
    for I := 0 to 3 do
      Result[J * 4 + I] := FPoint(L + (R - L) * I / 3, T + (B - T) * J / 3);
end;

function MeshIsFlat(const W: TSmartWarp): Boolean;
var
  F: TSmartWarpMesh;
  I: Integer;
begin
  F := SmartWarpFlatMesh(W.BoundsL, W.BoundsT, W.BoundsR, W.BoundsB);
  Result := True;
  for I := 0 to 15 do
    if (Abs(F[I].X - W.Mesh[I].X) > 1E-3) or (Abs(F[I].Y - W.Mesh[I].Y) > 1E-3) then Exit(False);
end;

function SmartWarpStyleKnown(const Style: string): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(StyleNames) do
    if StyleNames[I] = Style then Exit(True);
end;

function SmartWarpActive(const W: TSmartWarp): Boolean;
begin
  if (W.BoundsR - W.BoundsL < 1E-6) or (W.BoundsB - W.BoundsT < 1E-6) then Exit(False);
  if W.Style = 'warpNone' then Exit(False);
  if W.Style = 'warpCustom' then Exit(W.HasMesh and not MeshIsFlat(W));
  if W.HasMesh and not MeshIsFlat(W) then Exit(True);
  Result := (W.Value <> 0) or (W.PerspH <> 0) or (W.PerspV <> 0);
end;

function Bern(I: Integer; T: Double): Double;
var
  S: Double;
begin
  S := 1 - T;
  case I of
    0: Result := S * S * S;
    1: Result := 3 * T * S * S;
    2: Result := 3 * T * T * S;
  else
    Result := T * T * T;
  end;
end;

(* a preset in the unit square: (U, V) -> (X, Y), horizontal orientation *)
procedure PresetMap(const Style: string; B: Double; U, V: Double; out X, Y: Double);
var
  S, Th, Rt, Rho, Phi, Cx, Cy, Dx, Dy, D, F: Double;
begin
  X := U;
  Y := V;
  S := 1 - Sqr(2 * U - 1);  (* 0 at the sides, 1 in the middle *)
  if Style = 'warpArc' then
  begin
    (* the rectangle bent onto rings round a centre below (B > 0) *)
    if Abs(B) < 1E-6 then Exit;
    Phi := B * Pi;
    Rt := 1 / Abs(Phi);
    Th := (U - 0.5) * Abs(Phi);
    if B > 0 then
    begin
      Rho := Rt - V * 0.5;
      X := 0.5 + Rho * Sin(Th);
      Y := Rt - Rho * Cos(Th);
    end
    else
    begin
      Rho := Rt - (1 - V) * 0.5;
      X := 0.5 + Rho * Sin(Th);
      Y := 1 - (Rt - Rho * Cos(Th));
    end;
  end
  else if Style = 'warpArcLower' then Y := V + B * 0.5 * S * V
  else if Style = 'warpArcUpper' then Y := V - B * 0.5 * S * (1 - V)
  else if Style = 'warpArch' then Y := V - B * 0.5 * S
  else if Style = 'warpBulge' then Y := 0.5 + (V - 0.5) * (1 + B * S)
  else if Style = 'warpShellLower' then
  begin
    Y := V + B * 0.5 * S * V;
    X := 0.5 + (U - 0.5) * (1 - B * 0.3 * V);
  end
  else if Style = 'warpShellUpper' then
  begin
    Y := V - B * 0.5 * S * (1 - V);
    X := 0.5 + (U - 0.5) * (1 - B * 0.3 * (1 - V));
  end
  else if Style = 'warpFlag' then Y := V + B * 0.25 * Sin(2 * Pi * U)
  else if Style = 'warpWave' then Y := V + B * 0.25 * Sin(2 * Pi * U) * (0.5 + 0.5 * (1 - V))
  else if Style = 'warpFish' then Y := V + B * 0.25 * Sin(2 * Pi * U) * (2 * V - 1)
  else if Style = 'warpRise' then Y := V - B * 0.5 * (U - 0.5) * 2 * 0.5
  else if (Style = 'warpFisheye') or (Style = 'warpInflate') then
  begin
    Dx := U - 0.5;
    Dy := V - 0.5;
    D := Sqrt(Dx * Dx + Dy * Dy) / Sqrt(0.5);
    F := 1 + B * 0.4 * (1 - D * D);
    if Style = 'warpFisheye' then
    begin
      (* the middle grows vertically *)
      Y := 0.5 + Dy * (1 + B * 0.5 * S);
    end
    else
    begin
      X := 0.5 + Dx * F;
      Y := 0.5 + Dy * F;
    end;
  end
  else if Style = 'warpSqueeze' then
  begin
    X := 0.5 + (U - 0.5) * (1 - B * 0.4 * (1 - Sqr(2 * V - 1)));
    Y := 0.5 + (V - 0.5) * (1 + B * 0.3 * S);
  end
  else if Style = 'warpTwist' then
  begin
    Cx := U - 0.5;
    Cy := V - 0.5;
    D := Sqrt(Cx * Cx + Cy * Cy) / Sqrt(0.5);
    Th := B * Pi / 2 * (1 - D);
    X := 0.5 + Cx * Cos(Th) - Cy * Sin(Th);
    Y := 0.5 + Cx * Sin(Th) + Cy * Cos(Th);
  end;
end;

function SmartWarpEval(const W: TSmartWarp; U, V: Double): TFPoint;
var
  I, J: Integer;
  X, Y, Bu, Bv, PU, PV, BW, BH: Double;
  TW: TTxWarp; (* warp11 *)
begin
  BW := W.BoundsR - W.BoundsL;
  BH := W.BoundsB - W.BoundsT;
  if (W.Style = 'warpCustom') or (W.HasMesh and not MeshIsFlat(W)) then
  begin
    X := 0;
    Y := 0;
    for J := 0 to 3 do
    begin
      Bv := Bern(J, V);
      for I := 0 to 3 do
      begin
        Bu := Bern(I, U) * Bv;
        X := X + Bu * W.Mesh[J * 4 + I].X;
        Y := Y + Bu * W.Mesh[J * 4 + I].Y;
      end;
    end;
    Exit(FPoint(X, Y));
  end;
  (* ---- warp11: presets are Photoshop's envelopes (ImgTextWarp) ---- *)
  if (BW > 0) and (BH > 0) and (TxWarpStyleFromName(W.Style) <> twNone) then
  begin
    FillChar(TW, SizeOf(TW), 0);
    TW.Style := TxWarpStyleFromName(W.Style);
    TW.Bend := W.Value / 100;
    TW.HDist := W.PerspH / 100;
    TW.VDist := W.PerspV / 100;
    TW.Vertical := W.Vertical;
    TW.L := W.BoundsL;
    TW.T := W.BoundsT;
    TW.R := W.BoundsR;
    TW.B := W.BoundsB;
    TxWarpPoint(TW, W.BoundsL + U * BW, W.BoundsT + V * BH, X, Y);
    Exit(FPoint(X, Y));
  end;
  (* ---- end warp11 ---- *)
  (* a preset in the unit square, turned for the vertical orientation *)
  if W.Vertical then
  begin
    (* the square turned a quarter: (u, v) -> (v, 1 - u), and back *)
    PresetMap(W.Style, W.Value / 100, V, 1 - U, PU, PV);
    X := 1 - PV;
    Y := PU;
  end
  else
    PresetMap(W.Style, W.Value / 100, U, V, X, Y);
  (* horizontal distortion: one side taller than the other; vertical:
     one end wider *)
  if W.PerspH <> 0 then Y := 0.5 + (Y - 0.5) * (1 + W.PerspH / 100 * (X - 0.5));
  if W.PerspV <> 0 then X := 0.5 + (X - 0.5) * (1 + W.PerspV / 100 * (Y - 0.5));
  Result := FPoint(W.BoundsL + X * BW, W.BoundsT + Y * BH);
end;

function SmartWarpRender(Pic: TRaster; const W: TSmartWarp; const Corners: TWarpQuad;
  out NewLeft, NewTop: Integer): TRaster;
var
  H: THomography;
  M: TWarpMesh;
  N, I, J, PW, PH: Integer;
  SX, SY, U, V: Double;
  P, D: TFPoint;
begin
  NewLeft := 0;
  NewTop := 0;
  PW := Pic.Width;
  PH := Pic.Height;
  if (PW = 0) or (PH = 0) or not ComputeHomography(RectQuad(0, 0, PW, PH), Corners, H) then
    Exit(TRaster.Create(0, 0));
  N := EnsureRange(Ceil(Max(PW, PH) / 16), 8, 64);
  M := MakeMesh(PW, PH, N, N);
  for J := 0 to N do
    for I := 0 to N do
    begin
      SX := I * PW / N;
      SY := J * PH / N;
      U := (SX - W.BoundsL) / (W.BoundsR - W.BoundsL);
      V := (SY - W.BoundsT) / (W.BoundsB - W.BoundsT);
      P := SmartWarpEval(W, U, V);
      D := ApplyHomography(H, P.X, P.Y);
      SetMeshPoint(M, I, J, D);
    end;
  Result := MeshWarp(Pic, M, rqBilinear, NewLeft, NewTop);
end;

(* ---- descriptors ---- *)

function Num(N: TPsdDescNode; const Key: string; Def: Double): Double;
var
  C: TPsdDescNode;
begin
  Result := Def;
  if N = nil then Exit;
  C := N.Find(Key);
  if C = nil then Exit;
  if (C.Typ = 'UntF') or (C.Typ = 'doub') then Result := C.DblVal
  else if (C.Typ = 'long') or (C.Typ = 'comp') then Result := C.IntVal;
end;

function SmartWarpFromDesc(N: TPsdDescNode; PicW, PicH: Integer; out W: TSmartWarp; out Why: string): Boolean;
var
  B, C, MP, HX, VY: TPsdDescNode;
  I: Integer;
begin
  W := SmartWarpNone;
  W.BoundsR := PicW;
  W.BoundsB := PicH;
  Why := '';
  Result := True;
  if N = nil then Exit;
  W.Style := N.GetEnum('warpStyle', 'warpNone');
  W.Value := Num(N, 'warpValue', 0);
  W.PerspH := Num(N, 'warpPerspective', 0);
  W.PerspV := Num(N, 'warpPerspectiveOther', 0);
  W.Vertical := N.GetEnum('warpRotate', 'Hrzn') = 'Vrtc';
  B := N.Find('bounds');
  if B <> nil then
  begin
    W.BoundsL := Num(B, 'Left', 0);
    W.BoundsT := Num(B, 'Top ', 0);
    W.BoundsR := Num(B, 'Rght', PicW);
    W.BoundsB := Num(B, 'Btom', PicH);
  end;
  W.Mesh := SmartWarpFlatMesh(W.BoundsL, W.BoundsT, W.BoundsR, W.BoundsB);
  C := N.Find('customEnvelopeWarp');
  if C <> nil then
  begin
    MP := C.Find('meshPoints');
    if MP <> nil then
    begin
      HX := MP.Find('Hrzn');
      VY := MP.Find('Vrtc');
      if (HX <> nil) and (VY <> nil) and (Length(HX.Doubles) = 16) and (Length(VY.Doubles) = 16) then
      begin
        for I := 0 to 15 do W.Mesh[I] := FPoint(HX.Doubles[I], VY.Doubles[I]);
        W.HasMesh := True;
      end
      else if (HX <> nil) or (VY <> nil) then
      begin
        Why := 'a warp with a split grid';
        Result := False;
      end;
    end;
    if (C.Find('quiltSliceX') <> nil) or (C.Find('quiltSliceY') <> nil) then
    begin
      Why := 'a warp with a split grid';
      Result := False;
    end;
  end;
  if (Integer(N.GetInt('uOrder', 4)) <> 4) or (Integer(N.GetInt('vOrder', 4)) <> 4) then
  begin
    Why := 'a warp of another order';
    Result := False;
  end;
  if not SmartWarpStyleKnown(W.Style) then
  begin
    Why := 'the warp style ' + W.Style;
    Result := False;
  end;
  if (W.Style = 'warpCustom') and not W.HasMesh then
  begin
    Why := 'a custom warp without its mesh';
    Result := False;
  end;
end;

procedure SetUnitFloats(Parent: TPsdDescNode; const Key: string; const V: array of Double);
var
  N: TPsdDescNode;
  I, K: Integer;
begin
  K := Parent.IndexOf(Key);
  if K >= 0 then Parent.Delete(K);
  N := TPsdDescNode.Create(Key, 'UnFl');
  N.Units := '#Pxl';
  SetLength(N.Doubles, Length(V));
  for I := 0 to High(V) do N.Doubles[I] := V[I];
  Parent.Add(N);
end;

procedure SmartWarpToDesc(const W: TSmartWarp; N: TPsdDescNode);
var
  B, C, MP: TPsdDescNode;
  HX, VY: array[0..15] of Double;
  I: Integer;
begin
  N.SetEnum('warpStyle', 'warpStyle', W.Style);
  N.SetDbl('warpValue', W.Value);
  N.SetDbl('warpPerspective', W.PerspH);
  N.SetDbl('warpPerspectiveOther', W.PerspV);
  if W.Vertical then N.SetEnum('warpRotate', 'Ornt', 'Vrtc') else N.SetEnum('warpRotate', 'Ornt', 'Hrzn');
  B := N.AddObj('bounds', 'classFloatRect');
  B.SetUnit('Top ', '#Pxl', W.BoundsT);
  B.SetUnit('Left', '#Pxl', W.BoundsL);
  B.SetUnit('Btom', '#Pxl', W.BoundsB);
  B.SetUnit('Rght', '#Pxl', W.BoundsR);
  N.SetInt('uOrder', 4);
  N.SetInt('vOrder', 4);
  C := N.AddObj('customEnvelopeWarp', 'customEnvelopeWarp');
  MP := C.AddObj('meshPoints', 'rationalPoint');
  MP.Typ := 'ObAr'; (* smartui: Photoshop writes an object array *)
  for I := 0 to 15 do
  begin
    HX[I] := W.Mesh[I].X;
    VY[I] := W.Mesh[I].Y;
  end;
  SetUnitFloats(MP, 'Hrzn', HX);
  SetUnitFloats(MP, 'Vrtc', VY);
end;

(* ---- .fxp ---- *)

procedure WF(var B: TBytes; V: Single);
var
  N: Integer;
begin
  N := Length(B);
  SetLength(B, N + 4);
  Move(V, B[N], 4);
end;

function RF(const B: TBytes; var P: Integer; E: Integer; out V: Single): Boolean;
begin
  Result := P + 4 <= E;
  if not Result then
  begin
    V := 0;
    Exit;
  end;
  Move(B[P], V, 4);
  Inc(P, 4);
end;

(* version byte, style as a length-prefixed ASCII string, the numbers *)
function SmartWarpToBytes(const W: TSmartWarp): TBytes;
var
  I, N: Integer;
  S: AnsiString;
begin
  S := AnsiString(W.Style);
  Result := nil;
  SetLength(Result, 2 + Length(S));
  Result[0] := 1;
  Result[1] := Length(S);
  for I := 1 to Length(S) do Result[1 + I] := Ord(S[I]);
  WF(Result, W.Value);
  WF(Result, W.PerspH);
  WF(Result, W.PerspV);
  WF(Result, W.BoundsL);
  WF(Result, W.BoundsT);
  WF(Result, W.BoundsR);
  WF(Result, W.BoundsB);
  N := Length(Result);
  SetLength(Result, N + 1);
  Result[N] := Ord(W.Vertical) or (Ord(W.HasMesh) shl 1);
  for I := 0 to 15 do
  begin
    WF(Result, W.Mesh[I].X);
    WF(Result, W.Mesh[I].Y);
  end;
end;

function SmartWarpFromBytes(const B: TBytes; var P: Integer; E: Integer; out W: TSmartWarp): Boolean;
var
  I, L: Integer;
  S: string;
  X, Y: Single;
  Fl: Byte;
begin
  W := SmartWarpNone;
  Result := False;
  if (P + 2 > E) or (B[P] <> 1) then Exit;
  L := B[P + 1];
  Inc(P, 2);
  if P + L > E then Exit;
  S := '';
  for I := 0 to L - 1 do S := S + Chr(B[P + I]);
  Inc(P, L);
  W.Style := S;
  if not (RF(B, P, E, W.Value) and RF(B, P, E, W.PerspH) and RF(B, P, E, W.PerspV) and
    RF(B, P, E, W.BoundsL) and RF(B, P, E, W.BoundsT) and RF(B, P, E, W.BoundsR) and
    RF(B, P, E, W.BoundsB)) then Exit;
  if P + 1 > E then Exit;
  Fl := B[P];
  Inc(P);
  W.Vertical := (Fl and 1) <> 0;
  W.HasMesh := (Fl and 2) <> 0;
  for I := 0 to 15 do
  begin
    if not (RF(B, P, E, X) and RF(B, P, E, Y)) then Exit;
    W.Mesh[I] := FPoint(X, Y);
  end;
  Result := True;
end;

end.
