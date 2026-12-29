(* ====================================================================== *)
(* ---- svgplus: patterns, markers, text on a path and filters ---------- *)
(* Included by ImgSvg.pas (implementation section).                       *)
(* ====================================================================== *)

(* style of N computed from the root down (markers and patterns inherit from
   their own ancestors, not from the element that uses them) *)
function TSvgRenderer.InheritedStyle(N: TSvgNode): TSvgStyle;
var
  Chain: TList;
  P: TSvgNode;
  I: Integer;
begin
  Result := DefaultStyle;
  Chain := TList.Create;
  try
    P := N;
    while (P <> nil) and (Chain.Count < 256) do
    begin
      Chain.Add(P);
      P := P.Parent;
    end;
    for I := Chain.Count - 1 downto 0 do
      if TSvgNode(Chain[I]).Props <> nil then ApplyStyle(TSvgNode(Chain[I]), Result);
  finally
    Chain.Free;
  end;
end;

function AffBounds(const M: TAffine; X0, Y0, X1, Y1: Double; out MinX, MinY, MaxX, MaxY: Double): Boolean;
begin
  Result := AffBoundsBox(M, X0, Y0, X1, Y1, MinX, MinY, MaxX, MaxY) and (MaxX > MinX) and (MaxY > MinY);
end;

(* a number, or a percentage as a fraction (objectBoundingBox units) *)
function FracNum(const S: string; Def: Double): Double;
begin
  if Trim(S) = '' then Result := Def
  else if Pos('%', S) > 0 then Result := StrToNum(S, Def * 100) / 100
  else Result := StrToNum(S, Def);
end;

function TSvgRenderer.LoadHrefImage(const Href: string): TRaster;
var
  Data: TBytes;
  FN: string;
  FS: TFileStream;
begin
  Result := nil;
  Data := nil;
  if not DecodeDataUri(Href, Data) then
  begin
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
    Result := DecodeImageBytes(Data, FBaseDir);
  except
    on E: Exception do Result := nil;
  end;
  if (Result <> nil) and ((Result.Width < 1) or (Result.Height < 1)) then FreeAndNil(Result);
end;

(* ---------------------------------------------------------------- patterns *)

function TSvgRenderer.BuildPattern(G: TSvgNode; Opacity: Double; const CTM: TAffine; HaveBox: Boolean;
  BX0, BY0, BX1, BY1: Double; out P: TPaint): Boolean;
var
  Chain: TList;
  Cur, Content: TSvgNode;
  I, TW, TH: Integer;
  Units, CUnits, V: string;
  X, Y, W, H, BW, BH, SX, SY, F: Double;
  PatM, TileToDev, ContM: TAffine;
  VB: TDoubleArray;
  Tile: TPatternTile;
  Cv: TCanvas8;
  CSt: TSvgStyle;
  SavedFW, SavedFH: Integer;
  SavedVW, SavedVH: Double;
  function ChainAttr(const A: string; out Val: string): Boolean;
  var
    K: Integer;
  begin
    for K := 0 to Chain.Count - 1 do
      if TSvgNode(Chain[K]).HasAttr(A) then
      begin
        Val := TSvgNode(Chain[K]).Attr(A);
        ChainAttr := True;
        Exit;
      end;
    Val := '';
    ChainAttr := False;
  end;
  function LenA(const A: string; Axis: Integer; IsSize: Boolean): Double;
  var
    Val: string;
  begin
    if not ChainAttr(A, Val) then Val := '0';
    if Units = 'objectboundingbox' then
    begin
      if Axis = 0 then
      begin
        if IsSize then LenA := FracNum(Val, 0) * BW else LenA := BX0 + FracNum(Val, 0) * BW;
      end
      else
      begin
        if IsSize then LenA := FracNum(Val, 0) * BH else LenA := BY0 + FracNum(Val, 0) * BH;
      end;
    end
    else
      LenA := Len(Val, Axis, 16, 0);
  end;
begin
  Result := False;
  FillChar(P, SizeOf(P), 0);
  P.Kind := ptNone;
  if FUseStack.IndexOf(G) >= 0 then Exit;
  Chain := TList.Create;
  try
    Cur := G;
    while (Cur <> nil) and (Chain.IndexOf(Cur) < 0) and (Chain.Count < 16) and (Cur.Name = 'pattern') do
    begin
      Chain.Add(Cur);
      Cur := Lookup(HrefOf(Cur));
    end;
    if not ChainAttr('patternUnits', Units) then Units := 'objectBoundingBox';
    Units := LowerTrim(Units);
    if not ChainAttr('patternContentUnits', CUnits) then CUnits := 'userSpaceOnUse';
    CUnits := LowerTrim(CUnits);
    BW := BX1 - BX0;
    BH := BY1 - BY0;
    if ((Units = 'objectboundingbox') or (CUnits = 'objectboundingbox')) and
      (not HaveBox or (BW <= 0) or (BH <= 0)) then Exit;
    X := LenA('x', 0, False);
    Y := LenA('y', 1, False);
    W := LenA('width', 0, True);
    H := LenA('height', 1, True);
    if (W <= 0) or (H <= 0) then Exit;
    Content := nil;
    for I := 0 to Chain.Count - 1 do
      if TSvgNode(Chain[I]).Count > 0 then
      begin
        Content := TSvgNode(Chain[I]);
        Break;
      end;
    if Content = nil then
    begin
      P.Kind := ptPattern;   (* valid but empty: transparent, no fallback *)
      Exit;
    end;
    if ChainAttr('patternTransform', V) then PatM := ParseTransform(V) else PatM := AffIdentity;
    PatM := AffMul(PatM, CTM);
    SX := Sqrt(Sqr(PatM.A) + Sqr(PatM.B));
    SY := Sqrt(Sqr(PatM.C) + Sqr(PatM.D));
    TW := Max(1, Ceil(W * SX - 1E-6));
    TH := Max(1, Ceil(H * SY - 1E-6));
    (* keep the tile within a sensible size *)
    if Int64(TW) * TH > 4000000 then
    begin
      F := Sqrt(4000000 / (Int64(TW) * TH));
      TW := Max(1, Round(TW * F));
      TH := Max(1, Round(TH * F));
    end;
    TileToDev := AffMul(Affine(W / TW, 0, 0, H / TH, X, Y), PatM);
    Tile := TPatternTile.Create;
    if not AffInvert(TileToDev, Tile.Inv) then
    begin
      Tile.Free;
      Exit;
    end;
    VB := nil;
    if ChainAttr('viewBox', V) then VB := ParseNumList(V);
    if (Length(VB) >= 4) and (VB[2] > 0) and (VB[3] > 0) then
    begin
      ChainAttr('preserveAspectRatio', V);
      ContM := ViewBoxTransform(VB, V, 0, 0, W, H);
    end
    else if CUnits = 'objectboundingbox' then
      ContM := Affine(BW, 0, 0, BH, 0, 0)
    else
      ContM := AffIdentity;
    ContM := AffMul(ContM, Affine(TW / W, 0, 0, TH / H, 0, 0));
    SavedFW := FW; SavedFH := FH; SavedVW := FVPW; SavedVH := FVPH;
    Cv := TCanvas8.Create(TW, TH);
    FUseStack.Add(G);
    try
      FW := TW;
      FH := TH;
      if (Length(VB) >= 4) and (VB[2] > 0) and (VB[3] > 0) then
      begin
        FVPW := VB[2];
        FVPH := VB[3];
      end;
      CSt := InheritedStyle(Content);
      RenderChildren(Content, Cv, ContM, CSt, nil);
      Tile.W := TW;
      Tile.H := TH;
      Tile.Px := Cv.Px;
      Tile.Op := Round(EnsureRange(Opacity, 0, 1) * 255);
    finally
      FUseStack.Delete(FUseStack.IndexOf(G));
      FW := SavedFW; FH := SavedFH; FVPW := SavedVW; FVPH := SavedVH;
      Cv.Free;
    end;
    P.Kind := ptPattern;
    P.Tile := Tile;
    Result := Tile.Op > 0;
  finally
    Chain.Free;
  end;
end;

(* ---------------------------------------------------------------- markers *)

type
  TMarkSeg = record
    SDX, SDY, EDX, EDY: Double;   (* tangents at the start and the end *)
    Degen: Boolean;
    Sub: Integer;
  end;
  TMarkSegArray = array of TMarkSeg;
  TMarkVert = record
    X, Y: Double;
    InSeg, OutSeg: Integer;
  end;
  TMarkVertArray = array of TMarkVert;

procedure CollectMarkerVertices(Path: TCurvePath; out Segs: TMarkSegArray; out NSeg: Integer;
  out Verts: TMarkVertArray; out NVert: Integer);
var
  I, CI, Sub, SubFirstSeg, SubFirstVert: Integer;
  CX, CY, SX, SY, X1, Y1, X2, Y2, X3, Y3: Double;
  S: TMarkSeg;
  Piece: Boolean;
  procedure AddSeg(const Sg: TMarkSeg);
  begin
    if NSeg >= Length(Segs) then SetLength(Segs, NSeg * 2 + 8);
    Segs[NSeg] := Sg;
    Inc(NSeg);
  end;
  procedure AddVert(X, Y: Double; InS: Integer);
  begin
    if NVert >= Length(Verts) then SetLength(Verts, NVert * 2 + 8);
    Verts[NVert].X := X;
    Verts[NVert].Y := Y;
    Verts[NVert].InSeg := InS;
    Verts[NVert].OutSeg := -1;
    Inc(NVert);
  end;
  procedure Dir(AX, AY, BX, BY: Double; out DX, DY: Double; out Ok: Boolean);
  begin
    DX := BX - AX;
    DY := BY - AY;
    Ok := Sqr(DX) + Sqr(DY) > 1E-18;
  end;
  procedure Segment(IsCubic: Boolean);
  var
    Ok: Boolean;
  begin
    S.Sub := Sub;
    if not IsCubic then
    begin
      Dir(CX, CY, X3, Y3, S.SDX, S.SDY, Ok);
      S.EDX := S.SDX;
      S.EDY := S.SDY;
      S.Degen := not Ok;
    end
    else
    begin
      Dir(CX, CY, X1, Y1, S.SDX, S.SDY, Ok);
      if not Ok then Dir(CX, CY, X2, Y2, S.SDX, S.SDY, Ok);
      if not Ok then Dir(CX, CY, X3, Y3, S.SDX, S.SDY, Ok);
      S.Degen := not Ok;
      Dir(X2, Y2, X3, Y3, S.EDX, S.EDY, Ok);
      if not Ok then Dir(X1, Y1, X3, Y3, S.EDX, S.EDY, Ok);
      if not Ok then Dir(CX, CY, X3, Y3, S.EDX, S.EDY, Ok);
    end;
    if Piece and (NSeg > 0) and (NVert > 0) then
    begin
      (* continuation of an arc: the same segment *)
      if Segs[NSeg - 1].Degen and not S.Degen then
      begin
        Segs[NSeg - 1].SDX := S.SDX;
        Segs[NSeg - 1].SDY := S.SDY;
      end;
      Segs[NSeg - 1].EDX := S.EDX;
      Segs[NSeg - 1].EDY := S.EDY;
      Segs[NSeg - 1].Degen := Segs[NSeg - 1].Degen and S.Degen;
      Verts[NVert - 1].X := X3;
      Verts[NVert - 1].Y := Y3;
    end
    else
    begin
      if NVert = 0 then
      begin
        AddVert(CX, CY, -1);
        SubFirstVert := 0;
      end;
      AddSeg(S);
      if SubFirstSeg < 0 then SubFirstSeg := NSeg - 1;
      Verts[NVert - 1].OutSeg := NSeg - 1;
      AddVert(X3, Y3, NSeg - 1);
    end;
    CX := X3;
    CY := Y3;
  end;
begin
  Segs := nil;
  Verts := nil;
  NSeg := 0;
  NVert := 0;
  CI := 0;
  CX := 0; CY := 0; SX := 0; SY := 0;
  Sub := 0;
  SubFirstSeg := -1;
  SubFirstVert := 0;
  X1 := 0; Y1 := 0; X2 := 0; Y2 := 0;
  for I := 0 to Path.NOps - 1 do
  begin
    Piece := (I < Length(Path.ArcPiece)) and Path.ArcPiece[I];
    case Path.Ops[I] of
      0:
        begin
          CX := Path.Coords[CI];
          CY := Path.Coords[CI + 1];
          Inc(CI, 2);
          SX := CX; SY := CY;
          Inc(Sub);
          SubFirstSeg := -1;
          AddVert(CX, CY, -1);
          SubFirstVert := NVert - 1;
        end;
      1:
        begin
          X3 := Path.Coords[CI];
          Y3 := Path.Coords[CI + 1];
          Inc(CI, 2);
          Segment(False);
        end;
      2:
        begin
          X1 := Path.Coords[CI]; Y1 := Path.Coords[CI + 1];
          X2 := Path.Coords[CI + 2]; Y2 := Path.Coords[CI + 3];
          X3 := Path.Coords[CI + 4]; Y3 := Path.Coords[CI + 5];
          Inc(CI, 6);
          Segment(True);
        end;
      3:
        begin
          X3 := SX;
          Y3 := SY;
          Piece := False;
          Segment(False);
          (* SVG 2: a closed subpath joins its last and first segments *)
          if (SubFirstSeg >= 0) and (SubFirstSeg < NSeg - 1) then
          begin
            Verts[NVert - 1].OutSeg := SubFirstSeg;
            Verts[SubFirstVert].InSeg := NSeg - 1;
          end;
          SubFirstSeg := -1;
          SubFirstVert := NVert - 1;
        end;
    end;
  end;
end;

function MarkerAngle(const Segs: TMarkSegArray; NSeg: Integer; const V: TMarkVert): Double;
var
  K: Integer;
  HasIn, HasOut: Boolean;
  IX, IY, OX, OY, A1, A2, D: Double;
begin
  HasIn := False;
  HasOut := False;
  IX := 0; IY := 0; OX := 0; OY := 0;
  K := V.InSeg;
  while K >= 0 do
  begin
    if not Segs[K].Degen then
    begin
      IX := Segs[K].EDX; IY := Segs[K].EDY;
      HasIn := True;
      Break;
    end;
    if (K > 0) and (Segs[K - 1].Sub = Segs[K].Sub) then Dec(K) else Break;
  end;
  K := V.OutSeg;
  while (K >= 0) and (K < NSeg) do
  begin
    if not Segs[K].Degen then
    begin
      OX := Segs[K].SDX; OY := Segs[K].SDY;
      HasOut := True;
      Break;
    end;
    if (K < NSeg - 1) and (Segs[K + 1].Sub = Segs[K].Sub) then Inc(K) else Break;
  end;
  if HasIn and HasOut then
  begin
    A1 := ArcTan2(IY, IX);
    A2 := ArcTan2(OY, OX);
    D := A2 - A1;
    while D > Pi do D := D - 2 * Pi;
    while D <= -Pi do D := D + 2 * Pi;
    Result := A1 + D / 2;
  end
  else if HasIn then Result := ArcTan2(IY, IX)
  else if HasOut then Result := ArcTan2(OY, OX)
  else Result := 0;
end;

procedure TSvgRenderer.DrawOneMarker(MN: TSvgNode; C: TCanvas8; const CTM: TAffine; X, Y, Angle,
  SW: Double; IsStart: Boolean; const Clip: TByteArr; var Plane: TByteArr);
var
  MW, MH, RX, RY, A, Deg: Double;
  VB: TDoubleArray;
  VBT, Place, Full: TAffine;
  Orient, Ov, U: string;
  St: TSvgStyle;
  RPath: TCurvePath;
  Poly: TPolyPath;
  RMask: TAlphaMask;
  PX, PY, K: Integer;
  UseClip: TByteArr;
  P: Integer;
  Clipped: Boolean;
begin
  (* display does not apply to marker elements *)
  MW := Len(MN.Attr('markerWidth'), 0, 16, 3);
  MH := Len(MN.Attr('markerHeight'), 1, 16, 3);
  if (MW <= 0) or (MH <= 0) then Exit;
  VB := ParseNumList(MN.Attr('viewBox'));
  if (Length(VB) >= 4) and ((VB[2] <= 0) or (VB[3] <= 0)) then Exit;
  VBT := ViewBoxTransform(VB, MN.Attr('preserveAspectRatio'), 0, 0, MW, MH);
  AffApply(VBT, Len(MN.Attr('refX'), 0, 16, 0), Len(MN.Attr('refY'), 1, 16, 0), RX, RY);
  Orient := LowerTrim(MN.Attr('orient'));
  if Orient = 'auto' then A := Angle
  else if Orient = 'auto-start-reverse' then
  begin
    A := Angle;
    if IsStart then A := A + Pi;
  end
  else
  begin
    P := 1;
    if not ParseNum(Orient, P, Deg) then Deg := 0;
    U := Trim(Copy(Orient, P, MaxInt));
    if U = 'rad' then A := Deg
    else if U = 'grad' then A := Deg * Pi / 200
    else if U = 'turn' then A := Deg * 2 * Pi
    else A := DegToRad(Deg);
  end;
  if LowerTrim(MN.Attr('markerUnits')) = 'userspaceonuse' then SW := 1;
  (* marker viewport -> user space of the shape *)
  Place := AffMul(Affine(1, 0, 0, 1, -RX, -RY), Affine(SW, 0, 0, SW, 0, 0));
  Place := AffMul(Place, Affine(Cos(A), Sin(A), -Sin(A), Cos(A), X, Y));
  Place := AffMul(Place, CTM);
  Full := AffMul(VBT, Place);
  UseClip := Clip;
  Clipped := False;
  Ov := '';
  if MN.Props <> nil then Ov := LowerTrim(MN.Props.Values['overflow']);
  if (Ov <> 'visible') and (Ov <> 'auto') then
  begin
    RPath := TCurvePath.Create;
    try
      if Length(VB) >= 4 then
      begin
        RPath.AddRect(VB[0], VB[1], VB[2], VB[3], 0, 0);
        Poly := RPath.Flatten(Full, FlatTol);
      end
      else
      begin
        RPath.AddRect(0, 0, MW, MH, 0, 0);
        Poly := RPath.Flatten(Place, FlatTol);
      end;
      try
        RasterizePoly(Poly, FW, FH, False, RMask);
      finally
        Poly.Free;
      end;
    finally
      RPath.Free;
    end;
    if Length(Plane) <> FW * FH then
    begin
      SetLength(Plane, FW * FH);
      if Length(Plane) > 0 then FillChar(Plane[0], Length(Plane), 0);
    end;
    for PY := 0 to RMask.H - 1 do
      for PX := 0 to RMask.W - 1 do
      begin
        K := (RMask.Y0 + PY) * FW + RMask.X0 + PX;
        Plane[K] := RMask.Data[PY * RMask.W + PX];
        if Clip <> nil then Plane[K] := (Plane[K] * Clip[K] + 127) div 255;
      end;
    UseClip := Plane;
    Clipped := True;
  end;
  St := InheritedStyle(MN);
  FUseStack.Add(MN);
  try
    RenderChildren(MN, C, Full, St, UseClip);
  finally
    FUseStack.Delete(FUseStack.IndexOf(MN));
  end;
  if Clipped then
    for PY := 0 to RMask.H - 1 do
      if RMask.W > 0 then FillChar(Plane[(RMask.Y0 + PY) * FW + RMask.X0], RMask.W, 0);
end;

procedure TSvgRenderer.DrawMarkers(N: TSvgNode; C: TCanvas8; const CTM: TAffine; const St: TSvgStyle;
  const Clip: TByteArr; Path: TCurvePath);
var
  Segs: TMarkSegArray;
  Verts: TMarkVertArray;
  NSeg, NVert, I: Integer;
  MS, MM, ME, MN: TSvgNode;
  SW: Double;
  Plane: TByteArr;
begin
  if (St.MarkerStart = '') and (St.MarkerMid = '') and (St.MarkerEnd = '') then Exit;
  if not ((N.Name = 'path') or (N.Name = 'line') or (N.Name = 'polyline') or (N.Name = 'polygon')) then Exit;
  MS := nil; MM := nil; ME := nil;
  if St.MarkerStart <> '' then MS := Lookup(St.MarkerStart);
  if St.MarkerMid <> '' then MM := Lookup(St.MarkerMid);
  if St.MarkerEnd <> '' then ME := Lookup(St.MarkerEnd);
  if (MS <> nil) and ((MS.Name <> 'marker') or (FUseStack.IndexOf(MS) >= 0)) then MS := nil;
  if (MM <> nil) and ((MM.Name <> 'marker') or (FUseStack.IndexOf(MM) >= 0)) then MM := nil;
  if (ME <> nil) and ((ME.Name <> 'marker') or (FUseStack.IndexOf(ME) >= 0)) then ME := nil;
  if (MS = nil) and (MM = nil) and (ME = nil) then Exit;
  CollectMarkerVertices(Path, Segs, NSeg, Verts, NVert);
  if NVert = 0 then Exit;
  SW := Len(St.StrokeWidth, 2, St.FontSize, 1);
  Plane := nil;
  for I := 0 to NVert - 1 do
  begin
    if I = 0 then MN := MS
    else if I = NVert - 1 then MN := ME
    else MN := MM;
    if MN = nil then Continue;
    DrawOneMarker(MN, C, CTM, Verts[I].X, Verts[I].Y, MarkerAngle(Segs, NSeg, Verts[I]), SW, I = 0, Clip, Plane);
  end;
end;

(* ---------------------------------------------------------------- text on a path *)

(* unions the glyph coverage of Ras (alpha) mapped by Full into Plane *)
procedure AddGlyphCoverage(Ras: TRaster; const Full: TAffine; W, H: Integer; var Plane: TByteArr;
  var X0, Y0, X1, Y1: Integer);
var
  Inv: TAffine;
  MinX, MinY, MaxX, MaxY, U, V: Double;
  GX0, GY0, GX1, GY1, PX, PY, A, I: Integer;
  S: TPixel;
begin
  if not AffInvert(Full, Inv) then Exit;
  AffBounds(Full, 0, 0, Ras.Width, Ras.Height, MinX, MinY, MaxX, MaxY);
  GX0 := Max(0, Floor(MinX));
  GY0 := Max(0, Floor(MinY));
  GX1 := Min(W, Ceil(MaxX));
  GY1 := Min(H, Ceil(MaxY));
  if (GX1 <= GX0) or (GY1 <= GY0) then Exit;
  for PY := GY0 to GY1 - 1 do
    for PX := GX0 to GX1 - 1 do
    begin
      AffApply(Inv, PX + 0.5, PY + 0.5, U, V);
      if (U < 0) or (V < 0) or (U >= Ras.Width) or (V >= Ras.Height) then Continue;
      S := Ras.SampleBilinear(U - 0.5, V - 0.5);
      A := S.A;
      if A = 0 then Continue;
      I := PY * W + PX;
      Plane[I] := Plane[I] + (A * (255 - Plane[I]) + 127) div 255;
    end;
  X0 := Min(X0, GX0); Y0 := Min(Y0, GY0);
  X1 := Max(X1, GX1); Y1 := Max(Y1, GY1);
end;

function CollapseText(const S: string): string;
begin
  Result := StringReplace(S, #13, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #10, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #9, ' ', [rfReplaceAll]);
  while Pos('  ', Result) > 0 do Result := StringReplace(Result, '  ', ' ', [rfReplaceAll]);
end;

(* text of N without its textPath children *)
function TextOutsidePaths(N: TSvgNode): string;
var
  I: Integer;
begin
  Result := N.Text;
  for I := 0 to N.Count - 1 do
    if N.Child(I).Name <> 'textPath' then Result := Result + TextOutsidePaths(N.Child(I));
end;

function HasTextPath(N: TSvgNode): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to N.Count - 1 do
    if N.Child(I).Name = 'textPath' then
    begin
      Result := True;
      Exit;
    end;
end;

procedure TSvgRenderer.DrawTextPath(TP: TSvgNode; C: TCanvas8; const CTM: TAffine; const TextSt: TSvgStyle;
  const Clip: TByteArr; AsMask: Boolean; var Plane: TByteArr);
var
  St: TSvgStyle;
  Target: TSvgNode;
  Path: TCurvePath;
  Poly: TPolyPath;
  Pts: TDPointArray;
  Cum: TDoubleArray;
  Valid: TBoolArray;
  NP, I, K, Sub, CX0, CY0, CX1, CY1, PX, PY: Integer;
  Txt, Ch, Off: string;
  Sc, Total, PathLen, S0, Mid, Base, T, GX, GY, Ang, SpaceAdv: Double;
  Advs: TDoubleArray;
  Ras: TRaster;
  Rasters: array of TRaster;
  Bases: TDoubleArray;
  Full: TAffine;
  Cov: TByteArr;
  Mask: TAlphaMask;
  P: TPaint;
  BX0, BY0, BX1, BY1, MinX, MinY, MaxX, MaxY: Double;
  HaveB, Reverse: Boolean;
  Tmp: TDPoint;
  J: Integer;
  W1: Double;

  (* width of S's raster in user units; 0 when nothing is drawn *)
  function RasW(const S: string): Double;
  var
    R2: TRaster;
    B2: Double;
  begin
    R2 := SvgTextRenderer(S, St.FontFamily, St.FontSize * Sc, St.Bold, St.Italic, B2);
    if R2 = nil then RasW := 0
    else
    begin
      RasW := R2.Width / Sc;
      R2.Free;
    end;
  end;

begin
  if not Assigned(SvgTextRenderer) then Exit;
  St := TextSt;
  ApplyStyle(TP, St);
  if not St.Visible then Exit;
  if (TP.Props <> nil) and (LowerTrim(TP.Props.Values['display']) = 'none') then Exit;
  Sc := AffScale(CTM);
  if (Sc <= 0) or (St.FontSize <= 0) then Exit;
  Txt := Trim(CollapseText(TP.AllText));
  if Txt = '' then Exit;
  Path := TCurvePath.Create;
  try
    if TP.HasAttr('path') then
    begin
      ParsePathData(TP.Attr('path'), Path);
      Poly := Path.Flatten(AffIdentity, FlatTol / Sc);
    end
    else
    begin
      Target := Lookup(HrefOf(TP));
      if Target = nil then Exit;
      if not BuildShape(Target, St, Path) then Exit;
      Poly := Path.Flatten(ParseTransform(Target.Attr('transform')), FlatTol / Sc);
    end;
  finally
    Path.Free;
  end;
  Rasters := nil;
  try
    NP := 0;
    SetLength(Pts, Poly.NPts + Poly.NSub);
    SetLength(Valid, Poly.NPts + Poly.NSub);
    (* Valid[i]: the piece from point i to i + 1 lies on the path *)
    for Sub := 0 to Poly.NSub - 1 do
    begin
      for K := Poly.SubStart[Sub] to Poly.SubEnd(Sub) - 1 do
      begin
        Pts[NP] := Poly.Pts[K];
        Valid[NP] := K < Poly.SubEnd(Sub) - 1;
        Inc(NP);
      end;
      if Poly.SubClosed[Sub] and (Poly.SubEnd(Sub) - Poly.SubStart[Sub] >= 2) then
      begin
        Valid[NP - 1] := True;
        Pts[NP] := Poly.Pts[Poly.SubStart[Sub]];
        Valid[NP] := False;
        Inc(NP);
      end;
    end;
    if NP < 2 then Exit;
    Reverse := LowerTrim(TP.Attr('side')) = 'right';
    if Reverse then
    begin
      for I := 0 to NP div 2 - 1 do
      begin
        Tmp := Pts[I];
        Pts[I] := Pts[NP - 1 - I];
        Pts[NP - 1 - I] := Tmp;
      end;
      for I := 0 to (NP - 1) div 2 - 1 do
      begin
        HaveB := Valid[I];
        Valid[I] := Valid[NP - 2 - I];
        Valid[NP - 2 - I] := HaveB;
      end;
    end;
    SetLength(Cum, NP);
    Cum[0] := 0;
    for I := 1 to NP - 1 do
    begin
      Cum[I] := Cum[I - 1];
      if Valid[I - 1] then Cum[I] := Cum[I] + Sqrt(Sqr(Pts[I].X - Pts[I - 1].X) + Sqr(Pts[I].Y - Pts[I - 1].Y));
    end;
    PathLen := Cum[NP - 1];
    if PathLen <= 0 then Exit;
    (* glyphs and advances *)
    SetLength(Rasters, Length(Txt));
    SetLength(Advs, Length(Txt));
    SetLength(Bases, Length(Txt));
    (* advances from differences of widths, so that a renderer's fixed
       padding (GDI+ measures with some on each side) cancels out *)
    W1 := RasW('xx');
    SpaceAdv := RasW('x x') - W1;
    if (W1 <= 0) or (SpaceAdv <= 0) then SpaceAdv := St.FontSize * 0.28;
    Total := 0;
    for I := 1 to Length(Txt) do
    begin
      Ch := Txt[I];
      Ras := nil;
      if Ch <> ' ' then Ras := SvgTextRenderer(Ch, St.FontFamily, St.FontSize * Sc, St.Bold, St.Italic, Base)
      else Base := 0;
      Rasters[I - 1] := Ras;
      Bases[I - 1] := Base;
      if Ras = nil then Advs[I - 1] := SpaceAdv
      else
      begin
        J := 1;
        while (J < I) and (Txt[J] <> Ch) do Inc(J);
        if J < I then Advs[I - 1] := Advs[J - 1]
        else
        begin
          Advs[I - 1] := RasW(Ch + Ch) - Ras.Width / Sc;
          if Advs[I - 1] <= 0 then Advs[I - 1] := Ras.Width / Sc;
        end;
      end;
      Total := Total + Advs[I - 1];
    end;
    Off := Trim(TP.Attr('startOffset'));
    if Pos('%', Off) > 0 then S0 := StrToNum(Off, 0) / 100 * PathLen
    else S0 := Len(Off, 2, St.FontSize, 0);
    case St.Anchor of
      1: S0 := S0 - Total / 2;
      2: S0 := S0 - Total;
    end;
    if AsMask then Cov := Plane
    else
    begin
      SetLength(Cov, C.W * C.H);
      if Length(Cov) > 0 then FillChar(Cov[0], Length(Cov), 0);
    end;
    CX0 := C.W; CY0 := C.H; CX1 := 0; CY1 := 0;
    HaveB := False;
    BX0 := 0; BY0 := 0; BX1 := 0; BY1 := 0;
    K := 0;
    for I := 0 to Length(Txt) - 1 do
    begin
      Mid := S0 + Advs[I] / 2;
      S0 := S0 + Advs[I];
      if (Rasters[I] = nil) or (Mid < 0) or (Mid > PathLen) then Continue;
      (* point and tangent at Mid *)
      while (K > 0) and (Cum[K] > Mid) do Dec(K);
      while (K < NP - 2) and ((Cum[K + 1] < Mid) or not Valid[K]) do Inc(K);
      if not Valid[K] then Continue;
      if Cum[K + 1] - Cum[K] > 0 then T := (Mid - Cum[K]) / (Cum[K + 1] - Cum[K]) else T := 0;
      GX := Pts[K].X + (Pts[K + 1].X - Pts[K].X) * T;
      GY := Pts[K].Y + (Pts[K + 1].Y - Pts[K].Y) * T;
      Ang := ArcTan2(Pts[K + 1].Y - Pts[K].Y, Pts[K + 1].X - Pts[K].X);
      (* glyph pixels -> glyph space (origin at the middle of its advance on the baseline) *)
      Full := Affine(1 / Sc, 0, 0, 1 / Sc, -Rasters[I].Width / Sc / 2, -Bases[I] / Sc);
      Full := AffMul(Full, Affine(Cos(Ang), Sin(Ang), -Sin(Ang), Cos(Ang), GX, GY));
      AffBounds(Full, 0, 0, Rasters[I].Width, Rasters[I].Height, MinX, MinY, MaxX, MaxY);
      if not HaveB then
      begin
        BX0 := MinX; BY0 := MinY; BX1 := MaxX; BY1 := MaxY;
        HaveB := True;
      end
      else
      begin
        BX0 := Min(BX0, MinX); BY0 := Min(BY0, MinY); BX1 := Max(BX1, MaxX); BY1 := Max(BY1, MaxY);
      end;
      AddGlyphCoverage(Rasters[I], AffMul(Full, CTM), C.W, C.H, Cov, CX0, CY0, CX1, CY1);
    end;
    if AsMask then
    begin
      Plane := Cov;
      Exit;
    end;
    if (CX1 <= CX0) or (CY1 <= CY0) then Exit;
    Mask.X0 := CX0;
    Mask.Y0 := CY0;
    Mask.W := CX1 - CX0;
    Mask.H := CY1 - CY0;
    SetLength(Mask.Data, Mask.W * Mask.H);
    for PY := 0 to Mask.H - 1 do
      for PX := 0 to Mask.W - 1 do
        Mask.Data[PY * Mask.W + PX] := Cov[(CY0 + PY) * C.W + CX0 + PX];
    if MakePaint(St.Fill, St, St.FillOpacity, CTM, HaveB, BX0, BY0, BX1, BY1, P) then
      FillMask(C, Mask, P, Clip);
    FreePaint(P);
  finally
    for I := 0 to High(Rasters) do Rasters[I].Free;
    Poly.Free;
  end;
end;

(* ---------------------------------------------------------------- filters *)

type
  TFxResult = class
  public
    Img: TFxImage;
    R: TFxRect;
    destructor Destroy; override;
  end;

destructor TFxResult.Destroy;
begin
  Img.Free;
  inherited;
end;

function BlendModeOf(const S: string): TFxBlendMode;
var
  L: string;
begin
  L := LowerTrim(S);
  if L = 'multiply' then Result := fbMultiply
  else if L = 'screen' then Result := fbScreen
  else if L = 'darken' then Result := fbDarken
  else if L = 'lighten' then Result := fbLighten
  else if L = 'overlay' then Result := fbOverlay
  else if L = 'color-dodge' then Result := fbColorDodge
  else if L = 'color-burn' then Result := fbColorBurn
  else if L = 'hard-light' then Result := fbHardLight
  else if L = 'soft-light' then Result := fbSoftLight
  else if L = 'difference' then Result := fbDifference
  else if L = 'exclusion' then Result := fbExclusion
  else if L = 'hue' then Result := fbHue
  else if L = 'saturation' then Result := fbSaturation
  else if L = 'color' then Result := fbColor
  else if L = 'luminosity' then Result := fbLuminosity
  else Result := fbNormal;
end;

function EdgeModeOf(const S: string; Def: TFxEdge): TFxEdge;
var
  L: string;
begin
  L := LowerTrim(S);
  if L = 'none' then Result := feNone
  else if L = 'duplicate' then Result := feDuplicate
  else if L = 'wrap' then Result := feWrap
  else Result := Def;
end;

function ChannelOf(const S: string): Integer;
var
  L: string;
begin
  L := UpperCase(Trim(S));
  if L = 'R' then Result := 0
  else if L = 'G' then Result := 1
  else if L = 'B' then Result := 2
  else Result := 3;
end;

procedure SaturateMatrix(S: Double; var M: TFxMatrix);
var
  I: Integer;
begin
  for I := 0 to 19 do M[I] := 0;
  M[0] := 0.213 + 0.787 * S; M[1] := 0.715 - 0.715 * S; M[2] := 0.072 - 0.072 * S;
  M[5] := 0.213 - 0.213 * S; M[6] := 0.715 + 0.285 * S; M[7] := 0.072 - 0.072 * S;
  M[10] := 0.213 - 0.213 * S; M[11] := 0.715 - 0.715 * S; M[12] := 0.072 + 0.928 * S;
  M[18] := 1;
end;

procedure HueRotateMatrix(Deg: Double; var M: TFxMatrix);
var
  I: Integer;
  CA, SA: Double;
begin
  CA := Cos(DegToRad(Deg));
  SA := Sin(DegToRad(Deg));
  for I := 0 to 19 do M[I] := 0;
  M[0] := 0.213 + CA * 0.787 - SA * 0.213;
  M[1] := 0.715 - CA * 0.715 - SA * 0.715;
  M[2] := 0.072 - CA * 0.072 + SA * 0.928;
  M[5] := 0.213 - CA * 0.213 + SA * 0.143;
  M[6] := 0.715 + CA * 0.285 + SA * 0.140;
  M[7] := 0.072 - CA * 0.072 - SA * 0.283;
  M[10] := 0.213 - CA * 0.213 - SA * 0.787;
  M[11] := 0.715 - CA * 0.715 + SA * 0.715;
  M[12] := 0.072 + CA * 0.928 + SA * 0.072;
  M[18] := 1;
end;

function PropColor(N: TSvgNode; const ColorProp, OpProp: string; const St: TSvgStyle; Linear: Boolean;
  out R, G, B, A: Double): Boolean;
var
  V: string;
  C: TSvgColor;
  Cur: Boolean;
  Op: Double;
begin
  Result := True;
  C := SvgColor(0, 0, 0, 1);
  if ColorProp = 'lighting-color' then C := SvgColor(255, 255, 255, 1);
  V := '';
  if N.Props <> nil then V := Trim(N.Props.Values[ColorProp]);
  if V <> '' then
  begin
    if ParseColor(V, C, Cur) then
    begin
      if Cur then C := St.Color;
    end;
  end;
  Op := 1;
  if (OpProp <> '') and (N.Props <> nil) and (N.Props.Values[OpProp] <> '') then
    Op := EnsureRange(FracNum(N.Props.Values[OpProp], 1), 0, 1);
  R := C.R / 255;
  G := C.G / 255;
  B := C.B / 255;
  A := C.A * Op;
  if Linear then
  begin
    R := SrgbToLinear(R);
    G := SrgbToLinear(G);
    B := SrgbToLinear(B);
  end;
end;

(* filters the content of Layer (the element N drawn with M); False when the
   element must not be drawn at all *)
function TSvgRenderer.ApplyFilter(const Ref: string; Layer: TCanvas8; const M: TAffine; N: TSvgNode;
  const St: TSvgStyle): Boolean;
var
  FN, Prim, Sub, Target: TSvgNode;
  BoxF, BoxP, HaveBox, Lin: Boolean;
  BX0, BY0, BX1, BY1, BW, BH, FX, FY, FWd, FHt, MinX, MinY, MaxX, MaxY, SXs, SYs: Double;
  Inv, Map: TAffine;
  FMap: TFxMap;
  RX0, RY0, RW, RH, I, K, J, X, Y, A8: Integer;
  Src, Res, InA, InB, Tmp: TFxImage;
  FR, PR, RA, RB: TFxRect;
  Results: TStringList;
  Last: TFxResult;
  Nm, V: string;
  PSt: TSvgStyle;
  Nums: TDoubleArray;
  Mat: TFxMatrix;
  Tr: TFxTransfers;
  Lt: TFxLight;
  CR, CG, CB, CA, D1, D2, D3, D4: Double;
  Cv: TCanvas8;
  Px: TPremul;
  Img: TRaster;
  VB: TDoubleArray;
  UX, UY, UW, UH: Double;
  Saved: string;

  (* user-space rectangle -> buffer pixels, clipped to the filter region *)
  function DevRect(X0u, Y0u, Wu, Hu: Double): TFxRect;
  var
    A0, B0, A1, B1: Double;
    Rr: TFxRect;
  begin
    if (Wu <= 0) or (Hu <= 0) then
    begin
      DevRect := FxRect(0, 0, 0, 0);
      Exit;
    end;
    AffBounds(M, X0u, Y0u, X0u + Wu, Y0u + Hu, A0, B0, A1, B1);
    Rr.X0 := Floor(A0 + 1E-6) - RX0;
    Rr.Y0 := Floor(B0 + 1E-6) - RY0;
    Rr.X1 := Ceil(A1 - 1E-6) - RX0;
    Rr.Y1 := Ceil(B1 - 1E-6) - RY0;
    DevRect := FxIntersect(Rr, FxRect(0, 0, RW, RH));
  end;
  function XLen(const S: string; Def: Double): Double;
  begin
    if BoxP then XLen := FracNum(S, Def) * BW else XLen := Len(S, 0, St.FontSize, Def);
  end;
  function YLen(const S: string; Def: Double): Double;
  begin
    if BoxP then YLen := FracNum(S, Def) * BH else YLen := Len(S, 1, St.FontSize, Def);
  end;
  (* primitive subregion in user space (unset values from the filter region) *)
  procedure UserSub(P: TSvgNode; out SX0, SY0, SW, SH: Double);
  begin
    SX0 := FX; SY0 := FY; SW := FWd; SH := FHt;
    if P.HasAttr('x') then
    begin
      if BoxP then SX0 := BX0 + FracNum(P.Attr('x'), 0) * BW else SX0 := Len(P.Attr('x'), 0, St.FontSize, 0);
    end;
    if P.HasAttr('y') then
    begin
      if BoxP then SY0 := BY0 + FracNum(P.Attr('y'), 0) * BH else SY0 := Len(P.Attr('y'), 1, St.FontSize, 0);
    end;
    if P.HasAttr('width') then SW := XLen(P.Attr('width'), 0);
    if P.HasAttr('height') then SH := YLen(P.Attr('height'), 0);
  end;
  function SubRegion(P: TSvgNode; const Def: TFxRect): TFxRect;
  var
    SX0, SY0, SW, SH: Double;
  begin
    if not (P.HasAttr('x') or P.HasAttr('y') or P.HasAttr('width') or P.HasAttr('height')) then
    begin
      SubRegion := Def;
      Exit;
    end;
    UserSub(P, SX0, SY0, SW, SH);
    SubRegion := DevRect(SX0, SY0, SW, SH);
  end;
  function FindRes(const Name: string): Integer;
  var
    Q: Integer;
  begin
    FindRes := -1;
    if Name = '' then Exit;
    for Q := Results.Count - 1 downto 0 do
      if Results[Q] = Name then
      begin
        FindRes := Q;
        Exit;
      end;
  end;
  (* FillPaint / StrokePaint: the paint over the whole filter region (as rsvg) *)
  function PaintImg(const Spec: TSvgPaintSpec; Op: Double): TFxImage;
  var
    Pt: TPaint;
    Q, XX, YY: Integer;
    C8: TPremul;
    Img3: TFxImage;
  begin
    Img3 := TFxImage.Create(RW, RH);
    if MakePaint(Spec, St, Op, M, HaveBox, BX0, BY0, BX1, BY1, Pt) then
      for YY := 0 to RH - 1 do
        for XX := 0 to RW - 1 do
        begin
          C8 := PaintAt(Pt, XX + RX0, YY + RY0);
          Q := (YY * RW + XX) * 4;
          Img3.Px[Q] := C8.R / 255;
          Img3.Px[Q + 1] := C8.G / 255;
          Img3.Px[Q + 2] := C8.B / 255;
          Img3.Px[Q + 3] := C8.A / 255;
        end;
    FreePaint(Pt);
    PaintImg := Img3;
  end;
  function GetIn(const Name: string; ToLinear: Boolean; out R: TFxRect): TFxImage;
  var
    S: string;
    Idx: Integer;
    Img2: TFxImage;
  begin
    S := Trim(Name);
    R := FR;
    Idx := FindRes(S);
    if S = 'SourceGraphic' then Img2 := Src.Clone
    else if S = 'SourceAlpha' then Img2 := FxSourceAlpha(Src)
    else if S = 'FillPaint' then Img2 := PaintImg(St.Fill, St.FillOpacity)
    else if S = 'StrokePaint' then Img2 := PaintImg(St.Stroke, St.StrokeOpacity)
    else if (S = 'BackgroundImage') or (S = 'BackgroundAlpha') then
      Img2 := TFxImage.Create(RW, RH)
    else if Idx >= 0 then
    begin
      Img2 := TFxResult(Results.Objects[Idx]).Img.Clone;
      R := TFxResult(Results.Objects[Idx]).R;
    end
    else if Last <> nil then
    begin
      Img2 := Last.Img.Clone;
      R := Last.R;
    end
    else
      Img2 := Src.Clone;
    FxConvertSpace(Img2, ToLinear);
    GetIn := Img2;
  end;
  function IsStdIn(const Name: string): Boolean;
  begin
    IsStdIn := (Name = 'SourceGraphic') or (Name = 'SourceAlpha') or (Name = 'BackgroundImage') or
      (Name = 'BackgroundAlpha') or (Name = 'FillPaint') or (Name = 'StrokePaint');
  end;
  function NumAttr(P: TSvgNode; const A: string; Def: Double): Double;
  begin
    if P.HasAttr(A) then NumAttr := StrToNum(P.Attr(A), Def) else NumAttr := Def;
  end;
  procedure ParseTransfer(F: TSvgNode; var T: TFxTransfer);
  var
    Ty: string;
  begin
    Ty := LowerTrim(F.Attr('type'));
    T.Table := ParseNumList(F.Attr('tableValues'));
    T.Slope := NumAttr(F, 'slope', 1);
    T.Intercept := NumAttr(F, 'intercept', 0);
    T.Amplitude := NumAttr(F, 'amplitude', 1);
    T.Exponent := NumAttr(F, 'exponent', 1);
    T.Offset := NumAttr(F, 'offset', 0);
    if Ty = 'table' then T.Kind := ftTable
    else if Ty = 'discrete' then T.Kind := ftDiscrete
    else if Ty = 'linear' then T.Kind := ftLinear
    else if Ty = 'gamma' then T.Kind := ftGamma
    else T.Kind := ftIdentity;
    if (T.Kind in [ftTable, ftDiscrete]) and (Length(T.Table) = 0) then T.Kind := ftIdentity;
  end;
  (* default subregion: the union of the input subregions, or the filter region *)
  function DefSub(const Ins: array of string): TFxRect;
  var
    Q, Idx2: Integer;
    Rr: TFxRect;
  begin
    Rr := FxRect(0, 0, 0, 0);
    for Q := 0 to High(Ins) do
    begin
      if IsStdIn(Trim(Ins[Q])) then Rr := FxUnion(Rr, FR)
      else
      begin
        Idx2 := FindRes(Trim(Ins[Q]));
        if Idx2 >= 0 then Rr := FxUnion(Rr, TFxResult(Results.Objects[Idx2]).R)
        else if Last <> nil then Rr := FxUnion(Rr, Last.R)
        else Rr := FxUnion(Rr, FR);
      end;
    end;
    if FxEmpty(Rr) then Rr := FR;
    DefSub := Rr;
  end;
begin
  Result := True;
  FN := Lookup(Ref);
  (* Filter Effects 1: a reference to a missing object, or to something that
     is not a filter, is ignored and the element is drawn unfiltered (rsvg) *)
  if (FN = nil) or (FN.Name <> 'filter') then Exit;
  if FUseStack.IndexOf(FN) >= 0 then
  begin
    Result := False;
    Exit;
  end;
  BoxF := LowerTrim(FN.Attr('filterUnits')) <> 'userspaceonuse';
  BoxP := LowerTrim(FN.Attr('primitiveUnits')) = 'objectboundingbox';
  HaveBox := ElementBBox(N, St, BX0, BY0, BX1, BY1);
  if (not HaveBox) and (Layer.DX1 > Layer.DX0) and AffInvert(M, Inv) then
  begin
    (* no geometric box (text): the painted area mapped back *)
    HaveBox := AffBounds(Inv, Layer.DX0, Layer.DY0, Layer.DX1, Layer.DY1, BX0, BY0, BX1, BY1);
  end;
  BW := BX1 - BX0;
  BH := BY1 - BY0;
  if (BoxF or BoxP) and (not HaveBox or (BW <= 0) or (BH <= 0)) then
  begin
    Result := False;
    Exit;
  end;
  if BoxF then
  begin
    FX := BX0 + FracNum(FN.Attr('x'), -0.1) * BW;
    FY := BY0 + FracNum(FN.Attr('y'), -0.1) * BH;
    FWd := FracNum(FN.Attr('width'), 1.2) * BW;
    FHt := FracNum(FN.Attr('height'), 1.2) * BH;
  end
  else
  begin
    if FN.HasAttr('x') then FX := Len(FN.Attr('x'), 0, St.FontSize, 0) else FX := -0.1 * FVPW;
    if FN.HasAttr('y') then FY := Len(FN.Attr('y'), 1, St.FontSize, 0) else FY := -0.1 * FVPH;
    if FN.HasAttr('width') then FWd := Len(FN.Attr('width'), 0, St.FontSize, 0) else FWd := 1.2 * FVPW;
    if FN.HasAttr('height') then FHt := Len(FN.Attr('height'), 1, St.FontSize, 0) else FHt := 1.2 * FVPH;
  end;
  if (FWd <= 0) or (FHt <= 0) then
  begin
    Result := False;
    Exit;
  end;
  AffBounds(M, FX, FY, FX + FWd, FY + FHt, MinX, MinY, MaxX, MaxY);
  RX0 := Max(0, Floor(MinX + 1E-6));
  RY0 := Max(0, Floor(MinY + 1E-6));
  RW := Min(Layer.W, Ceil(MaxX - 1E-6)) - RX0;
  RH := Min(Layer.H, Ceil(MaxY - 1E-6)) - RY0;
  if (RW <= 0) or (RH <= 0) then
  begin
    Result := False;
    Exit;
  end;
  FR := FxRect(0, 0, RW, RH);
  SXs := Sqrt(Sqr(M.A) + Sqr(M.B));
  SYs := Sqrt(Sqr(M.C) + Sqr(M.D));
  Src := TFxImage.Create(RW, RH);
  Results := TStringList.Create;
  Results.Sorted := False;
  Last := nil;
  FUseStack.Add(FN);
  try
    for Y := 0 to RH - 1 do
      for X := 0 to RW - 1 do
      begin
        Px := Layer.Px[(Y + RY0) * Layer.W + X + RX0];
        K := (Y * RW + X) * 4;
        Src.Px[K] := Px.R / 255;
        Src.Px[K + 1] := Px.G / 255;
        Src.Px[K + 2] := Px.B / 255;
        Src.Px[K + 3] := Px.A / 255;
      end;
    for I := 0 to FN.Count - 1 do
    begin
      Prim := FN.Child(I);
      Nm := Prim.Name;
      if Copy(Nm, 1, 2) <> 'fe' then Continue;
      PSt := InheritedStyle(Prim);
      Lin := PSt.LinearFilters;
      Res := nil;
      InA := nil;
      InB := nil;
      try
        if Nm = 'feGaussianBlur' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          Nums := ParseNumList(Prim.Attr('stdDeviation'));
          if Length(Nums) = 0 then begin SetLength(Nums, 1); Nums[0] := 0; end;
          if Length(Nums) = 1 then begin SetLength(Nums, 2); Nums[1] := Nums[0]; end;
          if BoxP then
          begin
            D1 := Nums[0] * BW * SXs;
            D2 := Nums[1] * BH * SYs;
          end
          else
          begin
            D1 := Nums[0] * SXs;
            D2 := Nums[1] * SYs;
          end;
          if (Nums[0] < 0) or (Nums[1] < 0) then Res := TFxImage.Create(RW, RH)
          else Res := FxGaussianBlur(InA, D1, D2, EdgeModeOf(Prim.Attr('edgeMode'), feNone), PR);
          Res.Linear := InA.Linear;
        end
        else if Nm = 'feOffset' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          D1 := XLen(Prim.Attr('dx'), 0);
          D2 := YLen(Prim.Attr('dy'), 0);
          Res := FxOffset(InA, M.A * D1 + M.C * D2, M.B * D1 + M.D * D2, PR);
        end
        else if Nm = 'feFlood' then
        begin
          PR := SubRegion(Prim, FR);
          PropColor(Prim, 'flood-color', 'flood-opacity', PSt, Lin, CR, CG, CB, CA);
          Res := FxFlood(RW, RH, CR, CG, CB, CA, PR);
          Res.Linear := Lin;
        end
        else if Nm = 'feBlend' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in'), Prim.Attr('in2')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          InB := GetIn(Prim.Attr('in2'), Lin, RB);
          Res := FxBlend(InA, InB, BlendModeOf(Prim.Attr('mode')), PR);
        end
        else if Nm = 'feComposite' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in'), Prim.Attr('in2')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          InB := GetIn(Prim.Attr('in2'), Lin, RB);
          V := LowerTrim(Prim.Attr('operator'));
          if V = 'in' then Res := FxComposite(InA, InB, fcIn, 0, 0, 0, 0, PR)
          else if V = 'out' then Res := FxComposite(InA, InB, fcOut, 0, 0, 0, 0, PR)
          else if V = 'atop' then Res := FxComposite(InA, InB, fcAtop, 0, 0, 0, 0, PR)
          else if V = 'xor' then Res := FxComposite(InA, InB, fcXor, 0, 0, 0, 0, PR)
          else if V = 'lighter' then Res := FxComposite(InA, InB, fcLighter, 0, 0, 0, 0, PR)
          else if V = 'arithmetic' then
            Res := FxComposite(InA, InB, fcArithmetic, NumAttr(Prim, 'k1', 0), NumAttr(Prim, 'k2', 0),
              NumAttr(Prim, 'k3', 0), NumAttr(Prim, 'k4', 0), PR)
          else Res := FxComposite(InA, InB, fcOver, 0, 0, 0, 0, PR);
        end
        else if Nm = 'feMerge' then
        begin
          RA := FxRect(0, 0, 0, 0);
          for K := 0 to Prim.Count - 1 do
            if Prim.Child(K).Name = 'feMergeNode' then
              RA := FxUnion(RA, DefSub([Prim.Child(K).Attr('in')]));
          if FxEmpty(RA) then RA := FR;
          PR := SubRegion(Prim, RA);
          Res := TFxImage.Create(RW, RH);
          Res.Linear := Lin;
          for K := 0 to Prim.Count - 1 do
            if Prim.Child(K).Name = 'feMergeNode' then
            begin
              Tmp := GetIn(Prim.Child(K).Attr('in'), Lin, RB);
              try
                FxOver(Res, Tmp);
              finally
                Tmp.Free;
              end;
            end;
          Res.ClipTo(PR);
        end
        else if Nm = 'feColorMatrix' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          V := LowerTrim(Prim.Attr('type'));
          Nums := ParseNumList(Prim.Attr('values'));
          for K := 0 to 19 do Mat[K] := 0;
          Mat[0] := 1; Mat[6] := 1; Mat[12] := 1; Mat[18] := 1;
          if V = 'saturate' then
          begin
            if Length(Nums) >= 1 then SaturateMatrix(Nums[0], Mat) else SaturateMatrix(1, Mat);
          end
          else if V = 'huerotate' then
          begin
            if Length(Nums) >= 1 then HueRotateMatrix(Nums[0], Mat) else HueRotateMatrix(0, Mat);
          end
          else if V = 'luminancetoalpha' then
          begin
            for K := 0 to 19 do Mat[K] := 0;
            Mat[15] := 0.2125; Mat[16] := 0.7154; Mat[17] := 0.0721;
          end
          else if Length(Nums) = 20 then
            for K := 0 to 19 do Mat[K] := Nums[K];
          Res := FxColorMatrix(InA, Mat, PR);
        end
        else if Nm = 'feComponentTransfer' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          for K := 0 to 3 do
          begin
            Tr[K].Kind := ftIdentity;
            Tr[K].Table := nil;
          end;
          for K := 0 to Prim.Count - 1 do
          begin
            Sub := Prim.Child(K);
            if Sub.Name = 'feFuncR' then ParseTransfer(Sub, Tr[0])
            else if Sub.Name = 'feFuncG' then ParseTransfer(Sub, Tr[1])
            else if Sub.Name = 'feFuncB' then ParseTransfer(Sub, Tr[2])
            else if Sub.Name = 'feFuncA' then ParseTransfer(Sub, Tr[3]);
          end;
          Res := FxComponentTransfer(InA, Tr, PR);
        end
        else if Nm = 'feMorphology' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          Nums := ParseNumList(Prim.Attr('radius'));
          if Length(Nums) = 0 then begin SetLength(Nums, 1); Nums[0] := 0; end;
          if Length(Nums) = 1 then begin SetLength(Nums, 2); Nums[1] := Nums[0]; end;
          if BoxP then begin D1 := Nums[0] * BW * SXs; D2 := Nums[1] * BH * SYs; end
          else begin D1 := Nums[0] * SXs; D2 := Nums[1] * SYs; end;
          if (Nums[0] <= 0) or (Nums[1] <= 0) then
          begin
            (* a zero or negative radius disables the effect: the input passes *)
            Res := InA.Clone;
            Res.ClipTo(PR);
          end
          else
            Res := FxMorphology(InA, LowerTrim(Prim.Attr('operator')) = 'dilate', Trunc(D1), Trunc(D2), PR);
        end
        else if Nm = 'feTile' then
        begin
          PR := SubRegion(Prim, FR);
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          Res := FxTile(InA, RA, PR);
        end
        else if Nm = 'feTurbulence' then
        begin
          PR := SubRegion(Prim, FR);
          Nums := ParseNumList(Prim.Attr('baseFrequency'));
          if Length(Nums) = 0 then begin SetLength(Nums, 1); Nums[0] := 0; end;
          if Length(Nums) = 1 then begin SetLength(Nums, 2); Nums[1] := Nums[0]; end;
          if not AffInvert(M, Inv) then Inv := AffIdentity;
          Map := AffMul(Affine(1, 0, 0, 1, RX0, RY0), Inv);
          UserSub(Prim, UX, UY, UW, UH);
          FMap.A := Map.A; FMap.B := Map.B; FMap.C := Map.C; FMap.D := Map.D; FMap.E := Map.E; FMap.F := Map.F;
          Res := FxTurbulence(RW, RH, FMap, Nums[0], Nums[1], Max(0, Round(NumAttr(Prim, 'numOctaves', 1))),
            NumAttr(Prim, 'seed', 0), LowerTrim(Prim.Attr('type')) = 'fractalnoise',
            LowerTrim(Prim.Attr('stitchTiles')) = 'stitch', UX, UY, UW, UH, PR);
          Res.Linear := Lin;
        end
        else if Nm = 'feDisplacementMap' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in'), Prim.Attr('in2')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          InB := GetIn(Prim.Attr('in2'), Lin, RB);
          D1 := NumAttr(Prim, 'scale', 0);
          if BoxP then begin D2 := D1 * BH * SYs; D1 := D1 * BW * SXs; end
          else begin D2 := D1 * SYs; D1 := D1 * SXs; end;
          Res := FxDisplacement(InA, InB, D1, D2, ChannelOf(Prim.Attr('xChannelSelector')),
            ChannelOf(Prim.Attr('yChannelSelector')), PR);
        end
        else if Nm = 'feConvolveMatrix' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          Nums := ParseNumList(Prim.Attr('order'));
          if Length(Nums) = 0 then begin SetLength(Nums, 1); Nums[0] := 3; end;
          if Length(Nums) = 1 then begin SetLength(Nums, 2); Nums[1] := Nums[0]; end;
          X := Trunc(Nums[0]);
          Y := Trunc(Nums[1]);
          Nums := ParseNumList(Prim.Attr('kernelMatrix'));
          D1 := 0;
          for K := 0 to High(Nums) do D1 := D1 + Nums[K];
          if Prim.HasAttr('divisor') then D1 := NumAttr(Prim, 'divisor', 1);
          if D1 = 0 then D1 := 1;
          J := X div 2;
          K := Y div 2;
          if Prim.HasAttr('targetX') then J := Trunc(NumAttr(Prim, 'targetX', J));
          if Prim.HasAttr('targetY') then K := Trunc(NumAttr(Prim, 'targetY', K));
          if (J < 0) or (J >= X) or (K < 0) or (K >= Y) then Res := TFxImage.Create(RW, RH)
          else
            Res := FxConvolve(InA, X, Y, Nums, D1, NumAttr(Prim, 'bias', 0), J, K,
              EdgeModeOf(Prim.Attr('edgeMode'), feDuplicate), LowerTrim(Prim.Attr('preserveAlpha')) = 'true', PR);
          Res.Linear := InA.Linear;
        end
        else if Nm = 'feDropShadow' then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          Nums := ParseNumList(Prim.Attr('stdDeviation'));
          if Length(Nums) = 0 then begin SetLength(Nums, 1); Nums[0] := 2; end;
          if Length(Nums) = 1 then begin SetLength(Nums, 2); Nums[1] := Nums[0]; end;
          if BoxP then begin D1 := Nums[0] * BW * SXs; D2 := Nums[1] * BH * SYs; end
          else begin D1 := Nums[0] * SXs; D2 := Nums[1] * SYs; end;
          Tmp := FxGaussianBlur(InA, Max(0, D1), Max(0, D2), feNone, FR);
          try
            if Prim.HasAttr('dx') then D3 := XLen(Prim.Attr('dx'), 2) else D3 := XLen('2', 2);
            if Prim.HasAttr('dy') then D4 := YLen(Prim.Attr('dy'), 2) else D4 := YLen('2', 2);
            InB := FxOffset(Tmp, M.A * D3 + M.C * D4, M.B * D3 + M.D * D4, FR);
          finally
            Tmp.Free;
          end;
          PropColor(Prim, 'flood-color', 'flood-opacity', PSt, Lin, CR, CG, CB, CA);
          Res := FxFlood(RW, RH, CR, CG, CB, CA, PR);
          Res.Linear := Lin;
          Tmp := FxComposite(Res, InB, fcIn, 0, 0, 0, 0, PR);
          Res.Free;
          Res := Tmp;
          FxOver(Res, InA);
          Res.ClipTo(PR);
        end
        else if (Nm = 'feDiffuseLighting') or (Nm = 'feSpecularLighting') then
        begin
          PR := SubRegion(Prim, DefSub([Prim.Attr('in')]));
          InA := GetIn(Prim.Attr('in'), Lin, RA);
          FillChar(Lt, SizeOf(Lt), 0);
          Lt.Kind := flNone;
          for K := 0 to Prim.Count - 1 do
          begin
            Sub := Prim.Child(K);
            if Sub.Name = 'feDistantLight' then
            begin
              Lt.Kind := flDistant;
              Lt.Azimuth := NumAttr(Sub, 'azimuth', 0);
              Lt.Elevation := NumAttr(Sub, 'elevation', 0);
              Break;
            end
            else if (Sub.Name = 'fePointLight') or (Sub.Name = 'feSpotLight') then
            begin
              if Sub.Name = 'fePointLight' then Lt.Kind := flPoint else Lt.Kind := flSpot;
              D1 := NumAttr(Sub, 'x', 0); D2 := NumAttr(Sub, 'y', 0); D3 := NumAttr(Sub, 'z', 0);
              if BoxP then
              begin
                D1 := BX0 + D1 * BW; D2 := BY0 + D2 * BH; D3 := D3 * Sqrt((Sqr(BW) + Sqr(BH)) / 2);
              end;
              AffApply(M, D1, D2, Lt.X, Lt.Y);
              Lt.Z := D3 * Sqrt((Sqr(SXs) + Sqr(SYs)) / 2);
              D1 := NumAttr(Sub, 'pointsAtX', 0); D2 := NumAttr(Sub, 'pointsAtY', 0); D3 := NumAttr(Sub, 'pointsAtZ', 0);
              if BoxP then
              begin
                D1 := BX0 + D1 * BW; D2 := BY0 + D2 * BH; D3 := D3 * Sqrt((Sqr(BW) + Sqr(BH)) / 2);
              end;
              AffApply(M, D1, D2, Lt.PX, Lt.PY);
              Lt.PZ := D3 * Sqrt((Sqr(SXs) + Sqr(SYs)) / 2);
              Lt.SpecExp := NumAttr(Sub, 'specularExponent', 1);
              if Sub.HasAttr('limitingConeAngle') then Lt.Cone := Max(1E-6, Abs(NumAttr(Sub, 'limitingConeAngle', 90)))
              else Lt.Cone := 0;
              Break;
            end;
          end;
          PropColor(Prim, 'lighting-color', '', PSt, Lin, Lt.R, Lt.G, Lt.B, CA);
          if Lt.Kind = flNone then
          begin
            Res := TFxImage.Create(RW, RH);
          end
          else if Nm = 'feDiffuseLighting' then
            Res := FxLighting(InA, False, Lt, NumAttr(Prim, 'surfaceScale', 1), NumAttr(Prim, 'diffuseConstant', 1),
              1, RX0, RY0, PR)
          else
            Res := FxLighting(InA, True, Lt, NumAttr(Prim, 'surfaceScale', 1), NumAttr(Prim, 'specularConstant', 1),
              EnsureRange(NumAttr(Prim, 'specularExponent', 1), 1, 128), RX0, RY0, PR);
          Res.Linear := Lin;
        end
        else if Nm = 'feImage' then
        begin
          PR := SubRegion(Prim, FR);
          Res := TFxImage.Create(RW, RH);
          Res.Linear := False;
          V := Trim(HrefOf(Prim));
          Cv := TCanvas8.Create(Layer.W, Layer.H);
          try
            if (V <> '') and (V[1] = '#') then
            begin
              Target := Lookup(V);
              if (Target <> nil) and (FUseStack.IndexOf(Target) < 0) then
              begin
                FUseStack.Add(Target);
                try
                  RenderNode(Target, Cv, M, InheritedStyle(Target.Parent), nil);
                finally
                  FUseStack.Delete(FUseStack.IndexOf(Target));
                end;
              end;
            end
            else if V <> '' then
            begin
              Img := LoadHrefImage(V);
              if Img <> nil then
                try
                  UserSub(Prim, UX, UY, UW, UH);
                  SetLength(VB, 4);
                  VB[0] := 0; VB[1] := 0; VB[2] := Img.Width; VB[3] := Img.Height;
                  if (UW > 0) and (UH > 0) then
                    DrawRaster(Cv, Img, AffMul(ViewBoxTransform(VB, Prim.Attr('preserveAspectRatio'), UX, UY, UW, UH), M),
                      1, nil);
                finally
                  Img.Free;
                end;
            end;
            for Y := PR.Y0 to PR.Y1 - 1 do
              for X := PR.X0 to PR.X1 - 1 do
              begin
                Px := Cv.Px[(Y + RY0) * Cv.W + X + RX0];
                K := (Y * RW + X) * 4;
                Res.Px[K] := Px.R / 255;
                Res.Px[K + 1] := Px.G / 255;
                Res.Px[K + 2] := Px.B / 255;
                Res.Px[K + 3] := Px.A / 255;
              end;
          finally
            Cv.Free;
          end;
        end
        else
          Continue;   (* unknown primitive: ignored *)
        FxQuantize(Res);
        Last := TFxResult.Create;
        Last.Img := Res;
        Res := nil;
        Last.R := PR;
        Saved := Trim(Prim.Attr('result'));
        Results.AddObject(Saved, Last);
      finally
        InA.Free;
        InB.Free;
        Res.Free;
      end;
    end;
    (* write the result back, sRGB, premultiplied 8-bit *)
    if Length(Layer.Px) > 0 then FillChar(Layer.Px[0], Length(Layer.Px) * 4, 0);
    Layer.DX0 := Layer.W; Layer.DY0 := Layer.H; Layer.DX1 := 0; Layer.DY1 := 0;
    if Last = nil then Exit;   (* no primitives: transparent *)
    FxConvertSpace(Last.Img, False);
    for Y := 0 to RH - 1 do
      for X := 0 to RW - 1 do
      begin
        K := (Y * RW + X) * 4;
        A8 := Round(EnsureRange(Last.Img.Px[K + 3], 0, 1) * 255);
        if A8 = 0 then Continue;
        Px.A := A8;
        Px.R := Min(A8, Round(EnsureRange(Last.Img.Px[K], 0, 1) * 255));
        Px.G := Min(A8, Round(EnsureRange(Last.Img.Px[K + 1], 0, 1) * 255));
        Px.B := Min(A8, Round(EnsureRange(Last.Img.Px[K + 2], 0, 1) * 255));
        Layer.Px[(Y + RY0) * Layer.W + X + RX0] := Px;
      end;
    Layer.Touch(RX0, RY0, RX0 + RW, RY0 + RH);
  finally
    FUseStack.Delete(FUseStack.IndexOf(FN));
    for I := 0 to Results.Count - 1 do Results.Objects[I].Free;
    Results.Free;
    Src.Free;
  end;
end;

(* ---- end svgplus ---- *)
