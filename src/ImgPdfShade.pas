unit ImgPdfShade;

(*
  FMXPaint - pdf14: PDF shadings (ISO 32000-1, 8.7.4.5), pure Pascal, for
  the page renderer.

  - Type 1 (function-based): /Domain, /Matrix, a 2-in function;
  - Type 2 (axial) and Type 3 (radial, the general two-circle form with
    the larger parameter winning), /Domain, /Extend, the colour from the
    function through a 1024-entry table;
  - Types 4 and 5 (free-form and lattice-form Gouraud triangle meshes)
    and 6 and 7 (Coons and tensor-product patch meshes): the stream's
    packed coordinates, flags and colours (/BitsPerCoordinate,
    /BitsPerComponent, /BitsPerFlag, /Decode, /VerticesPerRow), edge
    flags that reuse the previous triangle's or patch's vertices; patches
    are evaluated on a grid (finer for larger patches on the device) and
    drawn as Gouraud triangles; colours are interpolated as the function's
    parameter (then the function) or as RGB;
  - /Background and /BBox are kept for the renderer (Background paints
    outside the shading's extent for pattern fills).
  The colour space is any that ImgPdf resolves (Indexed for meshes,
  Separation / DeviceN through their tint transforms).

  Compiles with Free Pascal ({$MODE DELPHI}) and Delphi 11+.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgGif, ImgPdfParser, ImgPdfFunc, ImgPdf, ImgSvgRaster;

type
  TShadeVertex = record
    X, Y: Double;
    T: Double;           (* function parameter (meshes with /Function) *)
    C: TPixel;           (* colour (meshes without) *)
    CI: Integer;         (* pdf17: its components in FVComp (-1 = none) *)
  end;
  TShadeVertexArray = array of TShadeVertex;
  TShadeLut = array of TPixel;

  TPdfShading = class
  private
    FFile: TPdfFile;
    FType: Integer;
    FCS: TColorSpace;
    FFn: TPdfFunction;
    FCoords: array[0..5] of Double;
    FDomain: array[0..3] of Double;
    FExtend: array[0..1] of Boolean;
    FMatrix: TAffine;      (* type 1: domain -> shading space *)
    FInvMatrix: TAffine;
    FLut: TShadeLut;
    FTris: TShadeVertexArray;  (* meshes: 3 vertices per triangle *)
    FNTris: Integer;
    FPatches: TShadeVertexArray; (* patches: 16 control points + 4 corner colours (in 4 entries) *)
    FNPatches: Integer;
    FHasBackground: Boolean;
    FBackground: TPixel;
    FHasBBox: Boolean;
    FBBox: array[0..3] of Double;
    FNComp: Integer;
    (* pdf17: the native colour components (overprint preview): of the
       function by parameter (LutSize x FNComp), of mesh vertices without
       a function (FNComp a vertex), of /Background *)
    FCompLut: array of Single;
    FVComp: array of Single;
    FNVComp: Integer;
    FNOut: Integer;          (* components a vertex keeps: an Indexed space's base ones *)
    FBgComps: array[0..31] of Double;
    function AddComps(const V: array of Double): Integer;
    function ParamAt(X, Y: Double; out T, U, V: Double): Boolean;
    procedure DrawTriComps(var Buf: TBytes; W, H: Integer; const A, B, C: TShadeVertex;
      const CA, CB, CC: array of Double; const M: TAffine);
    procedure VertexComps(const A: TShadeVertex; var V: array of Double);
    function CompColor(const V: array of Double): TPixel;
    function LutColor(T: Double): TPixel;
    procedure BuildLut;
    procedure LoadMesh(S: TPdfObj);
    procedure LoadPatches(S: TPdfObj);
    procedure AddTri(const A, B, C: TShadeVertex);
    procedure DrawTri(Buf: TRaster; const A, B, C: TShadeVertex; const M: TAffine);
  public
    destructor Destroy; override;
    function Load(F: TPdfFile; Obj, Res: TPdfObj): Boolean;
    function IsMesh: Boolean;
    (* types 1..3: the colour at a point of shading space; False outside
       its extent *)
    function ColorAt(X, Y: Double; out Px: TPixel): Boolean;
    (* meshes: draws the triangles into Buf (opaque where covered), M maps
       shading space to Buf's pixels *)
    procedure RenderMesh(Buf: TRaster; const M: TAffine);
    (* pdf17: the shading's colour space and its native components:
       types 1..3 at a point (False outside the extent), meshes drawn into
       Buf (W x H pixels, ComponentCount bytes each: value x 255; meshes
       in an Indexed space keep their base space's components) *)
    function CompsAt(X, Y: Double; var V: array of Double): Boolean;
    procedure RenderMeshComps(var Buf: TBytes; W, H: Integer; const M: TAffine);
    procedure BackgroundComps(var V: array of Double);
    property ColorSpace: TColorSpace read FCS;
    property ComponentCount: Integer read FNOut;
    property ShadingType: Integer read FType;
    property HasBackground: Boolean read FHasBackground;
    property Background: TPixel read FBackground;
    property HasBBox: Boolean read FHasBBox;
    function BBox(I: Integer): Double;
  end;

implementation

const
  LutSize = 1024;

destructor TPdfShading.Destroy;
begin
  FFn.Free;
  inherited;
end;

function TPdfShading.BBox(I: Integer): Double;
begin
  Result := FBBox[I];
end;

function TPdfShading.IsMesh: Boolean;
begin
  Result := FType >= 4;
end;

function TPdfShading.CompColor(const V: array of Double): TPixel;
var
  Inp, Outp: TPdfFnValues;
  I: Integer;
begin
  if FFn <> nil then
  begin
    for I := 0 to PdfFnMaxIO - 1 do Inp[I] := 0;
    for I := 0 to Min(High(V), PdfFnMaxIO - 1) do Inp[I] := V[I];
    FFn.Eval(Inp, Outp);
    Result := ColorSpaceToPixel(FCS, Outp);
  end
  else
    Result := ColorSpaceToPixel(FCS, V);
end;

procedure TPdfShading.BuildLut;
var
  I: Integer;
  V: array[0..0] of Double;
  procedure CompsFromFn(Idx: Integer);
  var
    Inp, Outp: TPdfFnValues;
    K: Integer;
  begin
    for K := 0 to PdfFnMaxIO - 1 do Inp[K] := 0;
    Inp[0] := V[0];
    FFn.Eval(Inp, Outp);
    for K := 0 to FNComp - 1 do
      if K < PdfFnMaxIO then FCompLut[Idx * FNComp + K] := Outp[K];
  end;
begin
  SetLength(FLut, LutSize);
  SetLength(FCompLut, LutSize * FNComp);   (* pdf17 *)
  for I := 0 to LutSize - 1 do
  begin
    V[0] := FDomain[0] + (FDomain[1] - FDomain[0]) * I / (LutSize - 1);
    FLut[I] := CompColor(V);
    CompsFromFn(I);
  end;
end;

function TPdfShading.LutColor(T: Double): TPixel;
var
  I: Integer;
begin
  if FDomain[1] = FDomain[0] then I := 0
  else I := Round((T - FDomain[0]) / (FDomain[1] - FDomain[0]) * (LutSize - 1));
  if I < 0 then I := 0;
  if I >= LutSize then I := LutSize - 1;
  Result := FLut[I];
end;

function NumArr(F: TPdfFile; O: TPdfObj; var A: array of Double): Integer;
var
  I: Integer;
begin
  Result := 0;
  O := F.Resolve(O);
  if (O = nil) or (O.Kind <> pkArray) then Exit;
  for I := 0 to Min(O.Count, Length(A)) - 1 do A[I] := F.Resolve(O.Item(I)).AsNum;
  Result := O.Count;
end;

function TPdfShading.Load(F: TPdfFile; Obj, Res: TPdfObj): Boolean;
var
  O: TPdfObj;
  BG: array[0..31] of Double;
  N, I: Integer;
begin
  Result := False;
  FFile := F;
  Obj := F.Resolve(Obj);
  if (Obj = nil) or not (Obj.Kind in [pkDict, pkStream]) then Exit;
  FType := F.DictInt(Obj, 'ShadingType', 0);
  if (FType < 1) or (FType > 7) then Exit;
  if not ResolveColorSpace(F, F.DictGet(Obj, 'ColorSpace'), Res, 0, FCS) then
  begin
    O := F.DictGet(Obj, 'ColorSpace');
    if (O <> nil) and (O.Kind = pkName) and (O.Str = 'Pattern') then Exit;
    FCS.Kind := ckRGB;
    FCS.N := 3;
  end;
  FNComp := FCS.N;
  O := F.DictGet(Obj, 'Function');
  if O <> nil then FFn := PdfLoadFunction(F, O);
  (* pdf17 *)
  if (FCS.Kind = ckIndexed) and (FFn = nil) then FNOut := Max(1, FCS.BaseN) else FNOut := FNComp;
  FDomain[0] := 0; FDomain[1] := 1; FDomain[2] := 0; FDomain[3] := 1;
  NumArr(F, F.DictGet(Obj, 'Domain'), FDomain);
  FExtend[0] := False;
  FExtend[1] := False;
  O := F.DictGet(Obj, 'Extend');
  if (O <> nil) and (O.Kind = pkArray) and (O.Count >= 2) then
  begin
    FExtend[0] := F.Resolve(O.Item(0)).AsInt <> 0;
    FExtend[1] := F.Resolve(O.Item(1)).AsInt <> 0;
  end;
  N := NumArr(F, F.DictGet(Obj, 'Background'), BG);
  if N >= FCS.N then
  begin
    FHasBackground := True;
    FBackground := ColorSpaceToPixel(FCS, BG);
    for I := 0 to Min(31, FCS.N - 1) do FBgComps[I] := BG[I];   (* pdf17 *)
  end;
  FHasBBox := NumArr(F, F.DictGet(Obj, 'BBox'), FBBox) >= 4;
  case FType of
    1:
      begin
        FMatrix := AffIdentity;
        N := NumArr(F, F.DictGet(Obj, 'Matrix'), BG);
        if N >= 6 then FMatrix := Affine(BG[0], BG[1], BG[2], BG[3], BG[4], BG[5]);
        if not AffInvert(FMatrix, FInvMatrix) then Exit;
        if FFn = nil then Exit;
      end;
    2, 3:
      begin
        for I := 0 to 5 do FCoords[I] := 0;
        if NumArr(F, F.DictGet(Obj, 'Coords'), FCoords) < 4 then Exit;
        if FFn = nil then Exit;
        BuildLut;
      end;
    4, 5:
      begin
        if Obj.Kind <> pkStream then Exit;
        if FFn <> nil then BuildLut;
        LoadMesh(Obj);
      end;
    6, 7:
      begin
        if Obj.Kind <> pkStream then Exit;
        if FFn <> nil then BuildLut;
        LoadPatches(Obj);
      end;
  end;
  Result := True;
end;

(* pdf17: the position in the shading's parameter space: T for types 2
   and 3, (U, V) for type 1; False outside its extent *)
function TPdfShading.ParamAt(X, Y: Double; out T, U, V: Double): Boolean;
var
  DX, DY, D2, A, B, C, Disc, S1, S2, R0, DR, CX, CY, S, SQ: Double;
  function Accept(SS: Double): Boolean;
  begin
    Result := False;
    if R0 + SS * DR < 0 then Exit;
    if (SS < 0) and not FExtend[0] then Exit;
    if (SS > 1) and not FExtend[1] then Exit;
    Result := True;
  end;
begin
  Result := False;
  T := 0; U := 0; V := 0;
  case FType of
    1:
      begin
        AffApply(FInvMatrix, X, Y, U, V);
        if (U < Min(FDomain[0], FDomain[1])) or (U > Max(FDomain[0], FDomain[1])) or
          (V < Min(FDomain[2], FDomain[3])) or (V > Max(FDomain[2], FDomain[3])) then Exit;
        Result := True;
      end;
    2:
      begin
        DX := FCoords[2] - FCoords[0];
        DY := FCoords[3] - FCoords[1];
        D2 := DX * DX + DY * DY;
        if D2 = 0 then Exit;
        S := ((X - FCoords[0]) * DX + (Y - FCoords[1]) * DY) / D2;
        if S < 0 then
        begin
          if not FExtend[0] then Exit;
          S := 0;
        end
        else if S > 1 then
        begin
          if not FExtend[1] then Exit;
          S := 1;
        end;
        T := FDomain[0] + S * (FDomain[1] - FDomain[0]);
        Result := True;
      end;
    3:
      begin
        CX := FCoords[3] - FCoords[0];
        CY := FCoords[4] - FCoords[1];
        R0 := FCoords[2];
        DR := FCoords[5] - FCoords[2];
        U := X - FCoords[0];
        V := Y - FCoords[1];
        A := CX * CX + CY * CY - DR * DR;
        B := U * CX + V * CY + R0 * DR;
        C := U * U + V * V - R0 * R0;
        if Abs(A) < 1E-9 then
        begin
          if Abs(B) < 1E-12 then Exit;
          S := C / (2 * B);
          if not Accept(S) then Exit;
        end
        else
        begin
          Disc := B * B - A * C;
          if Disc < 0 then Exit;
          SQ := Sqrt(Disc);
          S1 := (B + SQ) / A;
          S2 := (B - SQ) / A;
          if S1 < S2 then
          begin
            S := S1; S1 := S2; S2 := S;
          end;
          if Accept(S1) then S := S1
          else if Accept(S2) then S := S2
          else Exit;
        end;
        if S < 0 then S := 0;
        if S > 1 then S := 1;
        T := FDomain[0] + S * (FDomain[1] - FDomain[0]);
        Result := True;
      end;
  end;
end;

function TPdfShading.ColorAt(X, Y: Double; out Px: TPixel): Boolean;
var
  T, U, V: Double;
  In2: array[0..1] of Double;
begin
  Px := clTransparentPx;
  Result := ParamAt(X, Y, T, U, V);
  if not Result then Exit;
  if FType = 1 then
  begin
    In2[0] := U;
    In2[1] := V;
    Px := CompColor(In2);
  end
  else
    Px := LutColor(T);
end;

(* ---- pdf17: native colour components ---- *)

function TPdfShading.AddComps(const V: array of Double): Integer;
var
  K, I: Integer;
begin
  if (FNVComp + 1) * FNOut > Length(FVComp) then SetLength(FVComp, (FNVComp * 2 + 64) * FNOut);
  if FCS.Kind = ckIndexed then
  begin
    I := EnsureRange(Round(V[0]), 0, FCS.HiVal);
    for K := 0 to FNOut - 1 do
      if I * FNOut + K < Length(FCS.Lookup) then FVComp[FNVComp * FNOut + K] := FCS.Lookup[I * FNOut + K] / 255
      else FVComp[FNVComp * FNOut + K] := 0;
  end
  else
    for K := 0 to FNOut - 1 do
      if K <= High(V) then FVComp[FNVComp * FNOut + K] := V[K] else FVComp[FNVComp * FNOut + K] := 0;
  Result := FNVComp;
  Inc(FNVComp);
end;

procedure TPdfShading.BackgroundComps(var V: array of Double);
var
  K: Integer;
begin
  for K := 0 to Min(High(V), 31) do V[K] := FBgComps[K];
end;

function TPdfShading.CompsAt(X, Y: Double; var V: array of Double): Boolean;
var
  T, U, W: Double;
  Inp, Outp: TPdfFnValues;
  I, K: Integer;
begin
  Result := ParamAt(X, Y, T, U, W);
  if not Result or (FFn = nil) then
  begin
    Result := False;
    Exit;
  end;
  if FType = 1 then
  begin
    for K := 0 to PdfFnMaxIO - 1 do Inp[K] := 0;
    Inp[0] := U;
    Inp[1] := W;
    FFn.Eval(Inp, Outp);
    for K := 0 to Min(High(V), FNComp - 1) do V[K] := Outp[K];
  end
  else
  begin
    if FDomain[1] = FDomain[0] then I := 0
    else I := Round((T - FDomain[0]) / (FDomain[1] - FDomain[0]) * (LutSize - 1));
    if I < 0 then I := 0;
    if I >= LutSize then I := LutSize - 1;
    for K := 0 to Min(High(V), FNComp - 1) do V[K] := FCompLut[I * FNComp + K];
  end;
end;

procedure TPdfShading.VertexComps(const A: TShadeVertex; var V: array of Double);
var
  I, K: Integer;
begin
  if FFn <> nil then
  begin
    if FDomain[1] = FDomain[0] then I := 0
    else I := Round((A.T - FDomain[0]) / (FDomain[1] - FDomain[0]) * (LutSize - 1));
    if I < 0 then I := 0;
    if I >= LutSize then I := LutSize - 1;
    for K := 0 to FNComp - 1 do V[K] := FCompLut[I * FNComp + K];
  end
  else if (A.CI >= 0) and (A.CI < FNVComp) then
    for K := 0 to FNOut - 1 do V[K] := FVComp[A.CI * FNOut + K]
  else
    for K := 0 to FNOut - 1 do V[K] := 0;
end;

(* ---- meshes ---- *)

type
  TBitReader = record
    D: TBytes;
    Bit: Int64;
  end;

function ReadBits(var R: TBitReader; N: Integer): Cardinal;
var
  I, P: Integer;
  V: Cardinal;
begin
  V := 0;
  for I := 0 to N - 1 do
  begin
    P := Integer(R.Bit shr 3);
    if P < Length(R.D) then V := (V shl 1) or ((R.D[P] shr (7 - (R.Bit and 7))) and 1)
    else V := V shl 1;
    Inc(R.Bit);
  end;
  Result := V;
end;

procedure AlignByte(var R: TBitReader);
begin
  R.Bit := (R.Bit + 7) and not Int64(7);
end;

function BitsLeft(const R: TBitReader): Int64;
begin
  Result := Int64(Length(R.D)) * 8 - R.Bit;
end;

procedure TPdfShading.AddTri(const A, B, C: TShadeVertex);
begin
  if FNTris * 3 + 3 > Length(FTris) then SetLength(FTris, FNTris * 6 + 48);
  FTris[FNTris * 3] := A;
  FTris[FNTris * 3 + 1] := B;
  FTris[FNTris * 3 + 2] := C;
  Inc(FNTris);
end;

procedure TPdfShading.LoadMesh(S: TPdfObj);
var
  Sd: TPdfStreamData;
  R: TBitReader;
  BPC, BPComp, BPF, NC, I, VPR, Row, K, Flag, Count: Integer;
  DecA: array[0..63] of Double;
  NDec: Integer;
  V: TShadeVertex;
  Va, Vb, Vc: TShadeVertex;
  Comp: array[0..31] of Double;
  Grid: TShadeVertexArray;
  MaxC: Double;
  function ReadVertex(out VV: TShadeVertex): Boolean;
  var
    J: Integer;
    Raw: Cardinal;
    Mx: Double;
  begin
    Result := False;
    if BitsLeft(R) < 2 * BPC + NC * BPComp then Exit;
    Mx := Power(2, BPC) - 1;
    Raw := ReadBits(R, BPC);
    VV.X := DecA[0] + Raw * (DecA[1] - DecA[0]) / Mx;
    Raw := ReadBits(R, BPC);
    VV.Y := DecA[2] + Raw * (DecA[3] - DecA[2]) / Mx;
    for J := 0 to NC - 1 do
    begin
      Raw := ReadBits(R, BPComp);
      Comp[J] := DecA[4 + 2 * J] + Raw * (DecA[5 + 2 * J] - DecA[4 + 2 * J]) / MaxC;
    end;
    if FFn <> nil then
    begin
      VV.T := Comp[0];
      VV.C := LutColor(VV.T);
      VV.CI := -1;
    end
    else
    begin
      VV.T := 0;
      VV.C := ColorSpaceToPixel(FCS, Comp);
      VV.CI := AddComps(Comp);   (* pdf17 *)
    end;
    Result := True;
  end;
begin
  Sd := FFile.DecodeStream(S);
  R.D := Sd.Data;
  R.Bit := 0;
  BPC := FFile.DictInt(S, 'BitsPerCoordinate', 16);
  BPComp := FFile.DictInt(S, 'BitsPerComponent', 8);
  BPF := FFile.DictInt(S, 'BitsPerFlag', 8);
  if (BPC < 1) or (BPC > 32) or (BPComp < 1) or (BPComp > 16) then Exit;
  if FFn <> nil then NC := 1 else NC := FNComp;
  MaxC := Power(2, BPComp) - 1;
  for I := 0 to 63 do DecA[I] := 0;
  NDec := NumArr(FFile, FFile.DictGet(S, 'Decode'), DecA);
  if NDec < 4 + 2 * NC then Exit;
  Count := 0;
  FillChar(Va, SizeOf(Va), 0);
  Vb := Va;
  Vc := Va;
  if FType = 4 then
  begin
    (* one vertex at a time: flag, coordinates, colour, padded to a byte *)
    K := 0;   (* vertices still needed for a fresh triangle *)
    while BitsLeft(R) >= BPF + 2 * BPC + NC * BPComp do
    begin
      Flag := ReadBits(R, BPF);
      if not ReadVertex(V) then Break;
      AlignByte(R);
      if K > 0 then
      begin
        if K = 2 then Vb := V else
        begin
          Vc := V;
          AddTri(Va, Vb, Vc);
        end;
        Dec(K);
      end
      else
        case Flag of
          1: (* b, c of the previous triangle and the new vertex *)
            if FNTris > 0 then
            begin
              Va := Vb;
              Vb := Vc;
              Vc := V;
              AddTri(Va, Vb, Vc);
            end;
          2: (* a, c *)
            if FNTris > 0 then
            begin
              Vb := Vc;
              Vc := V;
              AddTri(Va, Vb, Vc);
            end;
        else
          begin
            Va := V;
            K := 2;
          end;
        end;
      Inc(Count);
      if Count > 2000000 then Break;
    end;
  end
  else
  begin
    VPR := FFile.DictInt(S, 'VerticesPerRow', 2);
    if VPR < 2 then Exit;
    SetLength(Grid, 0);
    K := 0;
    while BitsLeft(R) >= 2 * BPC + NC * BPComp do
    begin
      if not ReadVertex(V) then Break;
      if K >= Length(Grid) then SetLength(Grid, K * 2 + VPR * 4);
      Grid[K] := V;
      Inc(K);
      if K > 4000000 then Break;
    end;
    Row := K div VPR;
    for I := 0 to Row - 2 do
      for K := 0 to VPR - 2 do
      begin
        AddTri(Grid[I * VPR + K], Grid[I * VPR + K + 1], Grid[(I + 1) * VPR + K]);
        AddTri(Grid[I * VPR + K + 1], Grid[(I + 1) * VPR + K + 1], Grid[(I + 1) * VPR + K]);
      end;
  end;
end;

procedure TPdfShading.LoadPatches(S: TPdfObj);
var
  Sd: TPdfStreamData;
  R: TBitReader;
  BPC, BPComp, BPF, NC, I, J, NPts, Flag, Base, PrevBase: Integer;
  DecA: array[0..63] of Double;
  Comp: array[0..31] of Double;
  Pts: array[0..15, 0..1] of Double;
  Cols: array[0..3] of TShadeVertex;
  PrevPts: array[0..15, 0..1] of Double;
  PrevCols: array[0..3] of TShadeVertex;
  HavePrev: Boolean;
  Mx, MaxC: Double;
  Raw: Cardinal;
  Count, NewPts, NewCols: Integer;
  (* boundary order of the 12 points: p00 p01 p02 p03 p13 p23 p33 p32
     p31 p30 p20 p10 (row = u index along the first edge) *)
  procedure ReadPt(K: Integer);
  begin
    Raw := ReadBits(R, BPC);
    Pts[K, 0] := DecA[0] + Raw * (DecA[1] - DecA[0]) / Mx;
    Raw := ReadBits(R, BPC);
    Pts[K, 1] := DecA[2] + Raw * (DecA[3] - DecA[2]) / Mx;
  end;
  procedure ReadCol(K: Integer);
  var
    JJ: Integer;
  begin
    for JJ := 0 to NC - 1 do
    begin
      Raw := ReadBits(R, BPComp);
      Comp[JJ] := DecA[4 + 2 * JJ] + Raw * (DecA[5 + 2 * JJ] - DecA[4 + 2 * JJ]) / MaxC;
    end;
    if FFn <> nil then
    begin
      Cols[K].T := Comp[0];
      Cols[K].C := LutColor(Comp[0]);
      Cols[K].CI := -1;
    end
    else
    begin
      Cols[K].T := 0;
      Cols[K].C := ColorSpaceToPixel(FCS, Comp);
      Cols[K].CI := AddComps(Comp);   (* pdf17 *)
    end;
  end;
begin
  Sd := FFile.DecodeStream(S);
  R.D := Sd.Data;
  R.Bit := 0;
  BPC := FFile.DictInt(S, 'BitsPerCoordinate', 16);
  BPComp := FFile.DictInt(S, 'BitsPerComponent', 8);
  BPF := FFile.DictInt(S, 'BitsPerFlag', 8);
  if (BPC < 1) or (BPC > 32) or (BPComp < 1) or (BPComp > 16) then Exit;
  if FFn <> nil then NC := 1 else NC := FNComp;
  Mx := Power(2, BPC) - 1;
  MaxC := Power(2, BPComp) - 1;
  for I := 0 to 63 do DecA[I] := 0;
  if NumArr(FFile, FFile.DictGet(S, 'Decode'), DecA) < 4 + 2 * NC then Exit;
  if FType = 6 then NPts := 12 else NPts := 16;
  HavePrev := False;
  Count := 0;
  PrevBase := 0;
  FillChar(PrevPts, SizeOf(PrevPts), 0);
  FillChar(PrevCols, SizeOf(PrevCols), 0);
  while BitsLeft(R) >= BPF + 4 * (2 * BPC) do
  begin
    Flag := ReadBits(R, BPF);
    if (Flag <> 0) and not HavePrev then Flag := 0;
    if Flag = 0 then
    begin
      NewPts := NPts;
      NewCols := 4;
      Base := 0;
    end
    else
    begin
      NewPts := NPts - 4;
      NewCols := 2;
      Base := 4;
    end;
    if BitsLeft(R) < NewPts * 2 * BPC + NewCols * NC * BPComp then Break;
    if Flag <> 0 then
    begin
      (* the shared edge of the previous patch becomes points 0..3 and
         colours 0, 1 (boundary order) *)
      case Flag of
        1: begin I := 3; PrevBase := 1; end;
        2: begin I := 6; PrevBase := 2; end;
      else
        begin I := 9; PrevBase := 3; end;
      end;
      for J := 0 to 3 do
      begin
        Pts[J, 0] := PrevPts[(I + J) mod 12, 0];
        Pts[J, 1] := PrevPts[(I + J) mod 12, 1];
      end;
      Cols[0] := PrevCols[PrevBase];
      Cols[1] := PrevCols[(PrevBase + 1) mod 4];
    end;
    for J := Base to NPts - 1 do ReadPt(J);
    for J := 4 - NewCols to 3 do ReadCol(J);
    AlignByte(R);
    (* store as the boundary order (12) plus the 4 interior points *)
    if FNPatches * 20 + 20 > Length(FPatches) then
    begin
      SetLength(FPatches, FNPatches * 40 + 200);
    end;
    for J := 0 to 15 do
    begin
      if J < NPts then
      begin
        FPatches[FNPatches * 20 + J].X := Pts[J, 0];
        FPatches[FNPatches * 20 + J].Y := Pts[J, 1];
      end
      else
      begin
        FPatches[FNPatches * 20 + J].X := 0;
        FPatches[FNPatches * 20 + J].Y := 0;
      end;
    end;
    for J := 0 to 3 do FPatches[FNPatches * 20 + 16 + J] := Cols[J];
    (* type 6 marker: interior points computed later *)
    FPatches[FNPatches * 20 + 15].T := NPts;
    Inc(FNPatches);
    for J := 0 to 11 do
    begin
      PrevPts[J, 0] := Pts[J, 0];
      PrevPts[J, 1] := Pts[J, 1];
    end;
    for J := 0 to 3 do PrevCols[J] := Cols[J];
    HavePrev := True;
    Inc(Count);
    if Count > 200000 then Break;
  end;
end;

(* fills one Gouraud triangle (pixel centres, no anti-aliasing so that
   adjacent triangles leave no seams) *)
procedure TPdfShading.DrawTri(Buf: TRaster; const A, B, C: TShadeVertex; const M: TAffine);
var
  X0, Y0, X1, Y1, X2, Y2, Den, L0, L1, L2, PX, PY, T: Double;
  MinX, MaxX, MinY, MaxY, X, Y: Integer;
  Col: TPixel;
  P: PPixel;
  UseT: Boolean;
  E0X, E0Y, E1X, E1Y, E2X, E2Y: Double;
begin
  AffApply(M, A.X, A.Y, X0, Y0);
  AffApply(M, B.X, B.Y, X1, Y1);
  AffApply(M, C.X, C.Y, X2, Y2);
  Den := (Y1 - Y2) * (X0 - X2) + (X2 - X1) * (Y0 - Y2);
  if Abs(Den) < 1E-12 then Exit;
  MinX := Max(0, Floor(Min(X0, Min(X1, X2))));
  MaxX := Min(Buf.Width - 1, Ceil(Max(X0, Max(X1, X2))));
  MinY := Max(0, Floor(Min(Y0, Min(Y1, Y2))));
  MaxY := Min(Buf.Height - 1, Ceil(Max(Y0, Max(Y1, Y2))));
  if (MinX > MaxX) or (MinY > MaxY) then Exit;
  UseT := FFn <> nil;
  E0X := X0; E0Y := Y0; E1X := X1; E1Y := Y1; E2X := X2; E2Y := Y2;
  for Y := MinY to MaxY do
  begin
    PY := Y + 0.5;
    P := Buf.PixelPtr(MinX, Y);
    for X := MinX to MaxX do
    begin
      PX := X + 0.5;
      L0 := ((E1Y - E2Y) * (PX - E2X) + (E2X - E1X) * (PY - E2Y)) / Den;
      L1 := ((E2Y - E0Y) * (PX - E2X) + (E0X - E2X) * (PY - E2Y)) / Den;
      L2 := 1 - L0 - L1;
      if (L0 >= -1E-9) and (L1 >= -1E-9) and (L2 >= -1E-9) then
      begin
        if UseT then
        begin
          T := L0 * A.T + L1 * B.T + L2 * C.T;
          Col := LutColor(T);
        end
        else
        begin
          Col.R := ClampF255(L0 * A.C.R + L1 * B.C.R + L2 * C.C.R);
          Col.G := ClampF255(L0 * A.C.G + L1 * B.C.G + L2 * C.C.G);
          Col.B := ClampF255(L0 * A.C.B + L1 * B.C.B + L2 * C.C.B);
          Col.A := 255;
        end;
        Col.A := 255;
        P^ := Col;
      end;
      Inc(P);
    end;
  end;
end;

procedure TPdfShading.RenderMesh(Buf: TRaster; const M: TAffine);
var
  I, J, K, A, B, N, Base: Integer;
  P: array[0..3, 0..3, 0..1] of Double;   (* P[i][j]: i along u, j along v *)
  G: TShadeVertexArray;
  U, V, X, Y, MinX, MaxX, MinY, MaxY, Wt: Double;
  BU, BV: array[0..3] of Double;
  C00, C03, C33, C30: TShadeVertex;
  Q: TShadeVertex;
  IsTensor: Boolean;
  procedure SetB(Idx, R, C: Integer);
  begin
    P[R, C, 0] := FPatches[Base + Idx].X;
    P[R, C, 1] := FPatches[Base + Idx].Y;
  end;
  procedure Bern(T: Double; var Bb: array of Double);
  var
    S: Double;
  begin
    S := 1 - T;
    Bb[0] := S * S * S;
    Bb[1] := 3 * T * S * S;
    Bb[2] := 3 * T * T * S;
    Bb[3] := T * T * T;
  end;
begin
  for I := 0 to FNTris - 1 do
    DrawTri(Buf, FTris[3 * I], FTris[3 * I + 1], FTris[3 * I + 2], M);
  for K := 0 to FNPatches - 1 do
  begin
    Base := K * 20;
    IsTensor := FPatches[Base + 15].T = 16;
    (* ISO 32000-1 8.7.4.5.7: the 12 boundary points p00 p01 p02 p03 p13
       p23 p33 p32 p31 p30 p20 p10 *)
    SetB(0, 0, 0); SetB(1, 0, 1); SetB(2, 0, 2); SetB(3, 0, 3);
    SetB(4, 1, 3); SetB(5, 2, 3); SetB(6, 3, 3); SetB(7, 3, 2);
    SetB(8, 3, 1); SetB(9, 3, 0); SetB(10, 2, 0); SetB(11, 1, 0);
    if IsTensor then
    begin
      SetB(12, 1, 1); SetB(13, 1, 2); SetB(14, 2, 2); SetB(15, 2, 1);
    end
    else
    begin
      (* Coons: the interior points of the equivalent tensor patch *)
      for J := 0 to 1 do
      begin
        P[1, 1, J] := (-4 * P[0, 0, J] + 6 * (P[0, 1, J] + P[1, 0, J]) - 2 * (P[0, 3, J] + P[3, 0, J]) +
          3 * (P[3, 1, J] + P[1, 3, J]) - P[3, 3, J]) / 9;
        P[1, 2, J] := (-4 * P[0, 3, J] + 6 * (P[0, 2, J] + P[1, 3, J]) - 2 * (P[0, 0, J] + P[3, 3, J]) +
          3 * (P[3, 2, J] + P[1, 0, J]) - P[3, 0, J]) / 9;
        P[2, 1, J] := (-4 * P[3, 0, J] + 6 * (P[3, 1, J] + P[2, 0, J]) - 2 * (P[3, 3, J] + P[0, 0, J]) +
          3 * (P[0, 1, J] + P[2, 3, J]) - P[0, 3, J]) / 9;
        P[2, 2, J] := (-4 * P[3, 3, J] + 6 * (P[3, 2, J] + P[2, 3, J]) - 2 * (P[3, 0, J] + P[0, 3, J]) +
          3 * (P[0, 2, J] + P[2, 0, J]) - P[0, 0, J]) / 9;
      end;
    end;
    (* corner colours in boundary order: p00, p03, p33, p30 *)
    C00 := FPatches[Base + 16];
    C03 := FPatches[Base + 17];
    C33 := FPatches[Base + 18];
    C30 := FPatches[Base + 19];
    (* grid density from the size on the device *)
    MinX := 0; MaxX := 0; MinY := 0; MaxY := 0;
    for I := 0 to 3 do
      for J := 0 to 3 do
      begin
        AffApply(M, P[I, J, 0], P[I, J, 1], X, Y);
        if (I = 0) and (J = 0) then
        begin
          MinX := X; MaxX := X; MinY := Y; MaxY := Y;
        end
        else
        begin
          MinX := Min(MinX, X); MaxX := Max(MaxX, X); MinY := Min(MinY, Y); MaxY := Max(MaxY, Y);
        end;
      end;
    N := EnsureRange(Ceil(Max(MaxX - MinX, MaxY - MinY) / 4), 2, 64);
    SetLength(G, (N + 1) * (N + 1));
    for I := 0 to N do
      for J := 0 to N do
      begin
        U := I / N;
        V := J / N;
        Bern(U, BU);
        Bern(V, BV);
        Q.X := 0;
        Q.Y := 0;
        for A := 0 to 3 do
          for B := 0 to 3 do
          begin
            Wt := BU[A] * BV[B];
            Q.X := Q.X + Wt * P[A, B, 0];
            Q.Y := Q.Y + Wt * P[A, B, 1];
          end;
        (* colour: bilinear between the corners (u from p0x to p3x, v
           from px0 to px3) *)
        Q.T := (1 - U) * (1 - V) * C00.T + (1 - U) * V * C03.T + U * V * C33.T + U * (1 - V) * C30.T;
        Q.C.R := ClampF255((1 - U) * (1 - V) * C00.C.R + (1 - U) * V * C03.C.R + U * V * C33.C.R + U * (1 - V) * C30.C.R);
        Q.C.G := ClampF255((1 - U) * (1 - V) * C00.C.G + (1 - U) * V * C03.C.G + U * V * C33.C.G + U * (1 - V) * C30.C.G);
        Q.C.B := ClampF255((1 - U) * (1 - V) * C00.C.B + (1 - U) * V * C03.C.B + U * V * C33.C.B + U * (1 - V) * C30.C.B);
        Q.C.A := 255;
        G[I * (N + 1) + J] := Q;
      end;
    for I := 0 to N - 1 do
      for J := 0 to N - 1 do
      begin
        DrawTri(Buf, G[I * (N + 1) + J], G[(I + 1) * (N + 1) + J], G[I * (N + 1) + J + 1], M);
        DrawTri(Buf, G[(I + 1) * (N + 1) + J], G[(I + 1) * (N + 1) + J + 1], G[I * (N + 1) + J + 1], M);
      end;
  end;
end;

(* ---- pdf17: meshes drawn as native components ---- *)

procedure TPdfShading.DrawTriComps(var Buf: TBytes; W, H: Integer; const A, B, C: TShadeVertex;
  const CA, CB, CC: array of Double; const M: TAffine);
var
  X0, Y0, X1, Y1, X2, Y2, Den, L0, L1, L2, PX, PY, T: Double;
  MinX, MaxX, MinY, MaxY, X, Y, K, I, N: Integer;
  P: PByte;
  UseT: Boolean;
begin
  AffApply(M, A.X, A.Y, X0, Y0);
  AffApply(M, B.X, B.Y, X1, Y1);
  AffApply(M, C.X, C.Y, X2, Y2);
  Den := (Y1 - Y2) * (X0 - X2) + (X2 - X1) * (Y0 - Y2);
  if Abs(Den) < 1E-12 then Exit;
  MinX := Max(0, Floor(Min(X0, Min(X1, X2))));
  MaxX := Min(W - 1, Ceil(Max(X0, Max(X1, X2))));
  MinY := Max(0, Floor(Min(Y0, Min(Y1, Y2))));
  MaxY := Min(H - 1, Ceil(Max(Y0, Max(Y1, Y2))));
  if (MinX > MaxX) or (MinY > MaxY) then Exit;
  UseT := FFn <> nil;
  N := FNOut;
  for Y := MinY to MaxY do
  begin
    PY := Y + 0.5;
    P := @Buf[(Int64(Y) * W + MinX) * N];
    for X := MinX to MaxX do
    begin
      PX := X + 0.5;
      L0 := ((Y1 - Y2) * (PX - X2) + (X2 - X1) * (PY - Y2)) / Den;
      L1 := ((Y2 - Y0) * (PX - X2) + (X0 - X2) * (PY - Y2)) / Den;
      L2 := 1 - L0 - L1;
      if (L0 >= -1E-9) and (L1 >= -1E-9) and (L2 >= -1E-9) then
      begin
        if UseT then
        begin
          T := L0 * A.T + L1 * B.T + L2 * C.T;
          if FDomain[1] = FDomain[0] then I := 0
          else I := Round((T - FDomain[0]) / (FDomain[1] - FDomain[0]) * (LutSize - 1));
          if I < 0 then I := 0;
          if I >= LutSize then I := LutSize - 1;
          for K := 0 to N - 1 do
          begin
            P^ := ClampF255(FCompLut[I * FNComp + K] * 255);
            Inc(P);
          end;
        end
        else
          for K := 0 to N - 1 do
          begin
            P^ := ClampF255((L0 * CA[K] + L1 * CB[K] + L2 * CC[K]) * 255);
            Inc(P);
          end;
      end
      else
        Inc(P, N);
    end;
  end;
end;

procedure TPdfShading.RenderMeshComps(var Buf: TBytes; W, H: Integer; const M: TAffine);
var
  I, J, K, A, B, N, Base, NO: Integer;
  P: array[0..3, 0..3, 0..1] of Double;
  G: TShadeVertexArray;
  GC: array of Double;            (* the grid's components, NO a vertex *)
  U, V, X, Y, MinX, MaxX, MinY, MaxY, Wt: Double;
  BU, BV: array[0..3] of Double;
  C00, C03, C33, C30: array[0..31] of Double;
  CA, CB, CC: array[0..31] of Double;
  Q: TShadeVertex;
  IsTensor: Boolean;
  procedure SetB(Idx, R, C: Integer);
  begin
    P[R, C, 0] := FPatches[Base + Idx].X;
    P[R, C, 1] := FPatches[Base + Idx].Y;
  end;
  procedure Bern(T: Double; var Bb: array of Double);
  var
    S: Double;
  begin
    S := 1 - T;
    Bb[0] := S * S * S;
    Bb[1] := 3 * T * S * S;
    Bb[2] := 3 * T * T * S;
    Bb[3] := T * T * T;
  end;
  procedure GridComps(Idx: Integer; var Dst: array of Double);
  var
    KK: Integer;
  begin
    for KK := 0 to NO - 1 do Dst[KK] := GC[Idx * NO + KK];
  end;
begin
  NO := FNOut;
  if (NO < 1) or (NO > 32) or (Length(Buf) < Int64(W) * H * NO) then Exit;
  for I := 0 to FNTris - 1 do
  begin
    VertexComps(FTris[3 * I], CA);
    VertexComps(FTris[3 * I + 1], CB);
    VertexComps(FTris[3 * I + 2], CC);
    DrawTriComps(Buf, W, H, FTris[3 * I], FTris[3 * I + 1], FTris[3 * I + 2], CA, CB, CC, M);
  end;
  for K := 0 to FNPatches - 1 do
  begin
    Base := K * 20;
    IsTensor := FPatches[Base + 15].T = 16;
    SetB(0, 0, 0); SetB(1, 0, 1); SetB(2, 0, 2); SetB(3, 0, 3);
    SetB(4, 1, 3); SetB(5, 2, 3); SetB(6, 3, 3); SetB(7, 3, 2);
    SetB(8, 3, 1); SetB(9, 3, 0); SetB(10, 2, 0); SetB(11, 1, 0);
    if IsTensor then
    begin
      SetB(12, 1, 1); SetB(13, 1, 2); SetB(14, 2, 2); SetB(15, 2, 1);
    end
    else
      for J := 0 to 1 do
      begin
        P[1, 1, J] := (-4 * P[0, 0, J] + 6 * (P[0, 1, J] + P[1, 0, J]) - 2 * (P[0, 3, J] + P[3, 0, J]) +
          3 * (P[3, 1, J] + P[1, 3, J]) - P[3, 3, J]) / 9;
        P[1, 2, J] := (-4 * P[0, 3, J] + 6 * (P[0, 2, J] + P[1, 3, J]) - 2 * (P[0, 0, J] + P[3, 3, J]) +
          3 * (P[3, 2, J] + P[1, 0, J]) - P[3, 0, J]) / 9;
        P[2, 1, J] := (-4 * P[3, 0, J] + 6 * (P[3, 1, J] + P[2, 0, J]) - 2 * (P[3, 3, J] + P[0, 0, J]) +
          3 * (P[0, 1, J] + P[2, 3, J]) - P[0, 3, J]) / 9;
        P[2, 2, J] := (-4 * P[3, 3, J] + 6 * (P[3, 2, J] + P[2, 3, J]) - 2 * (P[3, 0, J] + P[0, 3, J]) +
          3 * (P[0, 2, J] + P[2, 0, J]) - P[0, 0, J]) / 9;
      end;
    VertexComps(FPatches[Base + 16], C00);
    VertexComps(FPatches[Base + 17], C03);
    VertexComps(FPatches[Base + 18], C33);
    VertexComps(FPatches[Base + 19], C30);
    MinX := 0; MaxX := 0; MinY := 0; MaxY := 0;
    for I := 0 to 3 do
      for J := 0 to 3 do
      begin
        AffApply(M, P[I, J, 0], P[I, J, 1], X, Y);
        if (I = 0) and (J = 0) then
        begin
          MinX := X; MaxX := X; MinY := Y; MaxY := Y;
        end
        else
        begin
          MinX := Min(MinX, X); MaxX := Max(MaxX, X); MinY := Min(MinY, Y); MaxY := Max(MaxY, Y);
        end;
      end;
    (* the same grid as RenderMesh *)
    N := EnsureRange(Ceil(Max(MaxX - MinX, MaxY - MinY) / 4), 2, 64);
    SetLength(G, (N + 1) * (N + 1));
    SetLength(GC, (N + 1) * (N + 1) * NO);
    for I := 0 to N do
      for J := 0 to N do
      begin
        U := I / N;
        V := J / N;
        Bern(U, BU);
        Bern(V, BV);
        Q.X := 0;
        Q.Y := 0;
        for A := 0 to 3 do
          for B := 0 to 3 do
          begin
            Wt := BU[A] * BV[B];
            Q.X := Q.X + Wt * P[A, B, 0];
            Q.Y := Q.Y + Wt * P[A, B, 1];
          end;
        Q.T := (1 - U) * (1 - V) * FPatches[Base + 16].T + (1 - U) * V * FPatches[Base + 17].T +
          U * V * FPatches[Base + 18].T + U * (1 - V) * FPatches[Base + 19].T;
        Q.CI := -1;
        for A := 0 to NO - 1 do
          GC[(I * (N + 1) + J) * NO + A] := (1 - U) * (1 - V) * C00[A] + (1 - U) * V * C03[A] +
            U * V * C33[A] + U * (1 - V) * C30[A];
        G[I * (N + 1) + J] := Q;
      end;
    for I := 0 to N - 1 do
      for J := 0 to N - 1 do
      begin
        GridComps(I * (N + 1) + J, CA);
        GridComps((I + 1) * (N + 1) + J, CB);
        GridComps(I * (N + 1) + J + 1, CC);
        DrawTriComps(Buf, W, H, G[I * (N + 1) + J], G[(I + 1) * (N + 1) + J], G[I * (N + 1) + J + 1], CA, CB, CC, M);
        GridComps((I + 1) * (N + 1) + J, CA);
        GridComps((I + 1) * (N + 1) + J + 1, CB);
        GridComps(I * (N + 1) + J + 1, CC);
        DrawTriComps(Buf, W, H, G[(I + 1) * (N + 1) + J], G[(I + 1) * (N + 1) + J + 1], G[I * (N + 1) + J + 1], CA, CB, CC, M);
      end;
  end;
end;

end.
