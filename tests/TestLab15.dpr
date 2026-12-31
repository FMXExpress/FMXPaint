program TestLab15;

(*
  FMXPaint - engine tests for round 15 of the Lab work (lab15), at 8 and
  16 bits:
    - the vector mask of an adjustment layer (ImgAdjVecMask): drawn with
      its density and feather, times the user mask;
    - Gradient Maps other than Classic (Perceptual, noise) drawn in Lab
      (ImgLabAdj): the end stops keep their Lab;
    - Photo Filter in Lab (ImgLabAdjX): the filter in XYZ D50 from the
      pixel's own L, a, b; Preserve Luminosity keeps L;
    - Hue/Saturation, Color Balance, Exposure on the pixels' sRGB with the
      change taken back as a Lab difference: an unchanged pixel keeps its
      Lab exactly, also outside sRGB;
    - effects in Color, Luminosity and Dissolve drawn in Lab (ImgLabFx):
      Photoshop's Lab Color takes a, b from the effect and L from below,
      Luminosity the reverse (ImgWorkSpace.TLabBlender);
    - knockouts with layer effects and with clipped layers drawn in Lab.
  Expected values come from the encodings and the definitions above, not
  from the compositor. NO PHOTOSHOP REFERENCE for any of these but the
  vector mask (fitted on Patchy's Photoshop-made adjustment-records files):
  these check the model, not Photoshop.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayersHi, ImgFile, ImgHiBit, ImgPsd,
  ImgPsdLayers, ImgWorkSpace, ImgLabStore, ImgLabPlane, ImgLayerFx, ImgPsdDesc, ImgBlendOpts,
  ImgLabFx, ImgAdjust, ImgWorkSpaceAdj, ImgGradMap, ImgLabAdj, ImgLabAdjX, ImgAdjVecMask;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('  ok   ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('  FAIL ', Msg);
  end;
end;

{ ---------- a Lab PSD written here ---------- }

type
  TCodes = array[0..2] of Integer;   (* 8-bit Lab codes: L * 2.55, a + 128, b + 128 *)
  TLayerSpec = record
    Rect: TIntRect;
    C: TCodes;
    Opacity: Byte;
  end;
  TLayerSpecs = array of TLayerSpec;

procedure W8(S: TStream; V: Byte);
begin
  S.WriteBuffer(V, 1);
end;

procedure W16(S: TStream; V: Integer);
begin
  W8(S, (V shr 8) and $FF);
  W8(S, V and $FF);
end;

procedure W32(S: TStream; V: Integer);
begin
  W16(S, (V shr 16) and $FFFF);
  W16(S, V and $FFFF);
end;

procedure WStr(S: TStream; const T: AnsiString);
begin
  if T <> '' then S.WriteBuffer(T[1], Length(T));
end;

(* a code as the file stores it *)
function FileVal(C, Ch, Bits: Integer): Integer;
begin
  if Bits = 8 then Result := C
  else if Ch = 0 then Result := C * 257
  else Result := EnsureRange(32768 + (C - 128) * 256, 0, 65535);
end;

procedure WSample(S: TStream; V, Bits: Integer);
begin
  if Bits = 8 then W8(S, V) else W16(S, V);
end;

function MakeLabPsd(W, H, Bits: Integer; const L: TLayerSpecs): TBytes;
var
  S, LI, Ch: TMemoryStream;
  I, C, N, Bp: Integer;
  LW, LH: Integer;
begin
  S := TMemoryStream.Create;
  LI := TMemoryStream.Create;
  Ch := TMemoryStream.Create;
  try
    Bp := Bits div 8;
    WStr(S, '8BPS');
    W16(S, 1);
    W32(S, 0);
    W16(S, 0);
    W16(S, 3);
    W32(S, H);
    W32(S, W);
    W16(S, Bits);
    W16(S, 9);
    W32(S, 0); (* colour mode data *)
    W32(S, 0); (* image resources *)
    (* layer info *)
    W16(LI, Length(L));
    for I := 0 to High(L) do
    begin
      LW := L[I].Rect.Right - L[I].Rect.Left;
      LH := L[I].Rect.Bottom - L[I].Rect.Top;
      W32(LI, L[I].Rect.Top);
      W32(LI, L[I].Rect.Left);
      W32(LI, L[I].Rect.Bottom);
      W32(LI, L[I].Rect.Right);
      W16(LI, 4);
      for C := -1 to 2 do
      begin
        W16(LI, C);
        W32(LI, 2 + LW * LH * Bp);
      end;
      WStr(LI, '8BIMnorm');
      W8(LI, L[I].Opacity);
      W8(LI, 0);
      W8(LI, 0);
      W8(LI, 0);
      W32(LI, 4 + 4 + 4);
      W32(LI, 0); (* mask *)
      W32(LI, 0); (* blending ranges *)
      W8(LI, 1);
      WStr(LI, 'L');
      W16(LI, 0);
      for C := -1 to 2 do
      begin
        W16(Ch, 0);
        for N := 0 to LW * LH - 1 do
          if C < 0 then WSample(Ch, (1 shl Bits) - 1, Bits)
          else WSample(Ch, FileVal(L[I].C[C], C, Bits), Bits);
      end;
    end;
    LI.CopyFrom(Ch, 0);
    if LI.Size mod 2 = 1 then W8(LI, 0);
    W32(S, LI.Size + 4 + 4);
    W32(S, LI.Size);
    S.CopyFrom(LI, 0);
    W32(S, 0); (* global mask *)
    (* merged image: the bottom layer's colour *)
    W16(S, 0);
    for C := 0 to 2 do
      for N := 0 to W * H - 1 do WSample(S, FileVal(L[0].C[C], C, Bits), Bits);
    Result := nil;
    SetLength(Result, S.Size);
    Move(S.Memory^, Result[0], S.Size);
  finally
    S.Free;
    LI.Free;
    Ch.Free;
  end;
end;

function LoadBytes(const B: TBytes): TImgDocument;
var
  S: TMemoryStream;
begin
  S := TMemoryStream.Create;
  try
    S.WriteBuffer(B[0], Length(B));
    S.Position := 0;
    Result := LoadPsdFromStream(S);
  finally
    S.Free;
  end;
end;

function Spec(L, T, R, B: Integer; C0, C1, C2: Integer; Op: Byte): TLayerSpec;
begin
  Result.Rect := IntRect(L, T, R, B);
  Result.C[0] := C0;
  Result.C[1] := C1;
  Result.C[2] := C2;
  Result.Opacity := Op;
end;

(* two layers: an opaque one far outside sRGB (L 50, a +100, b -100), a
   half-opaque one over its left half *)
function TwoLayers: TLayerSpecs;
begin
  Result := nil;
  SetLength(Result, 2);
  Result[0] := Spec(0, 0, 8, 6, 128, 228, 28, 255);
  Result[1] := Spec(0, 0, 4, 6, 180, 60, 200, 128);
end;

(* the Lab composite in 8-bit codes (16-bit documents: rounded) *)
procedure LabAt(D: TImgDocument; X, Y: Integer; out C: TCodes);
var
  R: TRaster;
  H: TRaster16;
  L, A, B: Word;
begin
  if D.BitDepth = 16 then
  begin
    H := HiRenderRangeLab(D, 0, D.Count - 1, 0, IntRect(0, 0, D.Width, D.Height));
    try
      L := H[X, Y].R;
      A := H[X, Y].G;
      B := H[X, Y].B;
      LabStore16ToFile16(L, A, B);
      C[0] := Round(L / 257);
      C[1] := Round((A - 32768) / 256 + 128);
      C[2] := Round((B - 32768) / 256 + 128);
    finally
      H.Free;
    end;
  end
  else
  begin
    R := RenderRangeLab(D, 0, D.Count - 1, 0, IntRect(0, 0, D.Width, D.Height));
    try
      C[0] := R[X, Y].R;
      C[1] := R[X, Y].G;
      C[2] := R[X, Y].B;
    finally
      R.Free;
    end;
  end;
end;

function Near(const C: TCodes; C0, C1, C2, Tol: Integer): Boolean;
begin
  Result := (Abs(C[0] - C0) <= Tol) and (Abs(C[1] - C1) <= Tol) and (Abs(C[2] - C2) <= Tol);
end;

function CodesTxt(const C: TCodes): string;
begin
  Result := Format('%d %d %d', [C[0], C[1], C[2]]);
end;

{ ---------- helpers ---------- }

(* the descriptor of an effect whose colour 'Clr ' is Lab L, a, b *)
function LabDesc(L, A, B: Double): TBytes;
var
  N, C: TPsdDescNode;
begin
  N := PsdDescNew('null');
  try
    C := N.AddObj('Clr ', 'LbCl');
    C.SetDbl('Lmnc', L);
    C.SetDbl('A   ', A);
    C.SetDbl('B   ', B);
    Result := PsdDescWrite(N);
  finally
    N.Free;
  end;
end;

(* the RGB a Lab colour is read as (clipped) *)
function RgbOfLab(L, A, B: Double): TPixel;
begin
  Result := MakePixel(EnsureRange(Round(L * 2.55), 0, 255), EnsureRange(Round(A + 128), 0, 255),
    EnsureRange(Round(B + 128), 0, 255));
  LabPxToRgb8(Result);
end;

function NewFx(O: TImgObject; K: TFxKind; M: TBlendMode): TLayerEffect;
begin
  Result := EnsureObjFx(O).AddNew(K);
  Result.Enabled := True;
  Result.Mode := M;
  Result.Opacity := 100;
end;

procedure SetLabColor(E: TLayerEffect; L, A, B: Double);
begin
  E.PsdDesc := LabDesc(L, A, B);
  E.Color := RgbOfLab(L, A, B);
end;

(* separable formulas on 0..255 codes *)
function Mul(D, S: Double): Double;
begin
  Result := D * S / 255;
end;

function Ovl(D, S: Double): Double;
begin
  if D < 127.5 then Result := 2 * D * S / 255
  else Result := 255 - 2 * (255 - D) * (255 - S) / 255;
end;

(* bg (out of sRGB: L 50, a +100, b -100) and a neutral square 12..28 *)
function BaseDoc(Bits: Integer): TImgDocument;
var
  L: TLayerSpecs;
begin
  SetLength(L, 2);
  L[0] := Spec(0, 0, 40, 40, 128, 228, 28, 255);
  L[1] := Spec(12, 12, 28, 28, 200, 128, 128, 255);
  Result := LoadBytes(MakeLabPsd(40, 40, Bits, L));
  Result[0].Name := 'Background';
end;

(* the same composite in RGB from the banded renderer and from Lab *)
function BandsAgree(D: TImgDocument): Boolean;
var
  R, Q: TRaster;
  H, G: TRaster16;
  X, Y: Integer;
begin
  Result := True;
  if D.BitDepth = 16 then
  begin
    H := TRaster16.Create(D.Width, D.Height);
    G := HiRenderRangeLab(D, 0, D.Count - 1, 0, IntRect(0, 0, D.Width, D.Height));
    try
      HiLayersRender(D, H, IntRect(0, 0, D.Width, D.Height));
      LabRasterToRgb16(G);
      for Y := 0 to D.Height - 1 do
        for X := 0 to D.Width - 1 do
          if (H[X, Y].R <> G[X, Y].R) or (H[X, Y].G <> G[X, Y].G) or (H[X, Y].B <> G[X, Y].B) or
            (H[X, Y].A <> G[X, Y].A) then Result := False;
    finally
      H.Free;
      G.Free;
    end;
  end
  else
  begin
    R := TRaster.Create(D.Width, D.Height);
    Q := RenderRangeLab(D, 0, D.Count - 1, 0, IntRect(0, 0, D.Width, D.Height));
    try
      LayersComposite(D, R, IntRect(0, 0, D.Width, D.Height), False);
      LabRasterToRgb8(Q);
      for Y := 0 to D.Height - 1 do
        for X := 0 to D.Width - 1 do
          if (R[X, Y].R <> Q[X, Y].R) or (R[X, Y].G <> Q[X, Y].G) or (R[X, Y].B <> Q[X, Y].B) or
            (R[X, Y].A <> Q[X, Y].A) then Result := False;
    finally
      R.Free;
      Q.Free;
    end;
  end;
end;


(* one adjustment over a flat layer of codes (C0, C1, C2), as a Lab file's
   adjustment layer: its PSD block kept (Key, Data) *)
function AdjDoc(Bits: Integer; C0, C1, C2: Integer; const P: TAdjustParams; const Key: string;
  const Data: TBytes): TImgDocument;
var
  L: TLayerSpecs;
  A: TAdjustmentObject;
begin
  SetLength(L, 1);
  L[0] := Spec(0, 0, 8, 8, C0, C1, C2, 255);
  Result := LoadBytes(MakeLabPsd(8, 8, Bits, L));
  A := TAdjustmentObject.CreateAdjust('adj', 8, 8, P);
  Result.InsertObjectAt(1, A);
  if Key <> '' then WsKeepPsdAdjustment(A, 9, Key, Data)
  else WsKeepPsdAdjustment(A, 9, 'none', nil);
  Result.Changed;
end;


procedure PutW(var B: TBytes; P, V: Integer);
begin
  B[P] := (V shr 8) and $FF;
  B[P + 1] := V and $FF;
end;

{ ---------- adjustment vector masks (ImgAdjVecMask) ---------- }

procedure PutFix(S: TStream; V: Double);
begin
  W32(S, Round(V * (1 shl 24)));
end;

(* a 'vmsk' block: one closed rectangle (document fractions) *)
function VmskBlock(X0, Y0, X1, Y1: Double): TBytes;
var
  S: TMemoryStream;
  I: Integer;
  Xs, Ys: array[0..3] of Double;

  procedure Rec(Sel: Integer);
  begin
    W16(S, Sel);
  end;

  procedure Zero(N: Integer);
  var
    J: Integer;
  begin
    for J := 1 to N do W8(S, 0);
  end;

begin
  Xs[0] := X0; Ys[0] := Y0;
  Xs[1] := X1; Ys[1] := Y0;
  Xs[2] := X1; Ys[2] := Y1;
  Xs[3] := X0; Ys[3] := Y1;
  S := TMemoryStream.Create;
  try
    W32(S, 3);
    W32(S, 0);
    Rec(6); Zero(24);              (* path fill rule *)
    Rec(8); Zero(24);              (* initial fill rule *)
    Rec(0); W16(S, 4); Zero(22);   (* closed subpath, 4 knots *)
    for I := 0 to 3 do
    begin
      Rec(1);
      PutFix(S, Ys[I]); PutFix(S, Xs[I]);
      PutFix(S, Ys[I]); PutFix(S, Xs[I]);
      PutFix(S, Ys[I]); PutFix(S, Xs[I]);
    end;
    Result := nil;
    SetLength(Result, S.Size);
    Move(S.Memory^, Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function MaskAt(A: TAdjustmentObject; X, Y: Integer): Integer;
begin
  X := X - A.Left;
  Y := Y - A.Top;
  if (X < 0) or (Y < 0) or (X >= A.Raster.Width) or (Y >= A.Raster.Height) then Result := 255
  else Result := A.Raster[X, Y].R;
end;

procedure TestVecMask;
var
  A: TAdjustmentObject;
  Keep, B: TBytes;
  U: TLayerMask;
  V, E: Integer;
begin
  B := VmskBlock(0.25, 0.25, 0.75, 0.75);
  Keep := nil;
  PsdKeepAdd(Keep, '8BIM', 'vmsk', B, 0, Length(B));
  A := TAdjustmentObject.CreateAdjust('levels', 40, 40, AdjustDefaults(akLevels));
  try
    Check(PsdAdjVecMaskBuild(A, Keep, nil, 153, 0, 40, 40), 'an adjustment''s vector mask is drawn');
    Check(not PsdKeepHas(Keep, 'vmsk'), 'its path leaves the kept blocks');
    V := MaskAt(A, 20, 20);
    Check(V = 255, Format('inside: shown: %d', [V]));
    V := MaskAt(A, 2, 2);
    Check(Abs(V - 102) <= 1, Format('outside: the vector density 60 %% hides 60 %% (102): %d', [V]));
  finally
    A.Free;
  end;
  (* feather 2 px *)
  Keep := nil;
  PsdKeepAdd(Keep, '8BIM', 'vmsk', B, 0, Length(B));
  A := TAdjustmentObject.CreateAdjust('levels', 40, 40, AdjustDefaults(akLevels));
  try
    PsdAdjVecMaskBuild(A, Keep, nil, 255, 2, 40, 40);
    E := MaskAt(A, 10, 20);
    V := MaskAt(A, 20, 20);
    Check((E > 10) and (E < 245) and (V >= 250), Format('feather 2 px: soft at the edge (%d), full inside (%d)', [E, V]));
  finally
    A.Free;
  end;
  (* times a user mask of 128 *)
  Keep := nil;
  PsdKeepAdd(Keep, '8BIM', 'vmsk', B, 0, Length(B));
  A := TAdjustmentObject.CreateAdjust('levels', 40, 40, AdjustDefaults(akLevels));
  U := TLayerMask.CreateMask(40, 40, 128);
  try
    U.DefaultColor := 128;
    PsdAdjVecMaskBuild(A, Keep, U, 255, 0, 40, 40);
    V := MaskAt(A, 20, 20);
    Check(Abs(V - 128) <= 1, Format('with a user mask of 128: their product inside (%d)', [V]));
    V := MaskAt(A, 2, 2);
    Check(V = 0, Format('and nothing outside the path (%d)', [V]));
  finally
    A.Free;
    U.Free;
  end;
end;

{ ---------- Gradient Maps ---------- }

function LabStopsGm: TGradMapX;
var
  X: TGradMapX;
  B: TBytes;
  Q: Integer;
  Rev, Ex: Boolean;
begin
  X := GmTwoStops(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  X.Smooth := 0;
  B := GmPsdWrite(X, False);
  Q := 4 + 4 + 2 * Length(X.NameW) + 2;
  PutW(B, Q + 8, 7);
  PutW(B, Q + 10, 0);
  PutW(B, Q + 12, 8000);
  PutW(B, Q + 14, 65536 - 8000);
  Inc(Q, 20);
  PutW(B, Q + 8, 7);
  PutW(B, Q + 10, 10000);
  PutW(B, Q + 12, 65536 - 8000);
  PutW(B, Q + 14, 8000);
  GmPsdRead(B, 0, Length(B), Result, Rev, Ex);
end;

procedure TestGradMap(Bits: Integer);
var
  D: TImgDocument;
  P: TAdjustParams;
  C, C2: TCodes;
  T: string;
  X: TGradMapX;
  M: Integer;
  K: Pointer;
const
  Methods: array[0..2] of string = ('Perc', 'Lnr ', 'Smoo');
begin
  T := Format(' (%d bits)', [Bits]);
  for M := 0 to 2 do
  begin
    X := LabStopsGm;
    X.Method := Methods[M];
    P := AdjustDefaults(akGradientMap);
    P.GradX := X;
    P.GradStart := GmFirstColor(X);
    P.GradEnd := GmLastColor(X);
    P.GradReverse := False;
    D := AdjDoc(Bits, 0, 200, 40, P, '', nil);
    try
      K := LabAdjustNew(D, D[1]);
      Check(K <> nil, 'a ' + Methods[M] + ' Gradient Map is drawn in Lab' + T);
      LabAdjustFree(K);
      LabAt(D, 3, 3, C);
      Check(Near(C, 0, 208, 48, 1), Methods[M] + ': L* 0 gives the first stop''s Lab (0 +80 -80): ' + CodesTxt(C) + T);
    finally
      D.Free;
    end;
    D := AdjDoc(Bits, 255, 60, 90, P, '', nil);
    try
      LabAt(D, 3, 3, C);
      Check(Near(C, 255, 48, 208, 1), Methods[M] + ': L* 100 gives the last stop''s Lab (100 -80 +80): ' + CodesTxt(C) + T);
    finally
      D.Free;
    end;
  end;
  (* a noise gradient in the Lab model *)
  X := LabStopsGm;
  X.Noise := True;
  X.Seed := 1234;
  X.Roughness := 2048;
  X.Model := GmModelLab;
  P := AdjustDefaults(akGradientMap);
  P.GradX := X;
  D := AdjDoc(Bits, 128, 128, 128, P, '', nil);
  try
    K := LabAdjustNew(D, D[1]);
    Check(K <> nil, 'a noise Gradient Map is drawn in Lab' + T);
    LabAdjustFree(K);
    LabAt(D, 3, 3, C);
    LabAt(D, 3, 3, C2);
    Check(Near(C, C2[0], C2[1], C2[2], 0), 'noise: the same twice ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
end;

{ ---------- Photo Filter ---------- }

function PhflLab(L, A, B: Double; Density: Integer; Preserve: Boolean): TBytes;
begin
  Result := nil;
  SetLength(Result, 15);
  FillChar(Result[0], 15, 0);
  Result[1] := 2;
  Result[3] := 7;
  PutW(Result, 4, Round(L * 100));
  PutW(Result, 6, Round(A * 100) and $FFFF);
  PutW(Result, 8, Round(B * 100) and $FFFF);
  Result[13] := Density;
  if Preserve then Result[14] := 1;
end;

function FInv(T: Double): Double;
begin
  if T > 6 / 29 then Result := T * T * T else Result := 3 * Sqr(6 / 29) * (T - 4 / 29);
end;

function FFwd(T: Double): Double;
begin
  if T > Power(6 / 29, 3) then Result := Power(T, 1 / 3) else Result := T / (3 * Sqr(6 / 29)) + 4 / 29;
end;

(* the filter by its definition (XYZ D50), on Lab L, a, b: the codes *)
procedure Filtered(L, A, B, FL, FA, FB, D: Double; Preserve: Boolean; out C: TCodes);
var
  Y, X, Z, FX, FY, FZ, GX, GY, GZ, L1, A1, B1: Double;
begin
  FY := (FL + 16) / 116;
  GX := 1 - D + D * FInv(FY + FA / 500);
  GY := 1 - D + D * FInv(FY);
  GZ := 1 - D + D * FInv(FY - FB / 200);
  FY := (L + 16) / 116;
  X := 0.9642 * FInv(FY + A / 500) * GX;
  Y := FInv(FY) * GY;
  Z := 0.8249 * FInv(FY - B / 200) * GZ;
  FX := FFwd(X / 0.9642);
  FY := FFwd(Y);
  FZ := FFwd(Z / 0.8249);
  L1 := 116 * FY - 16;
  A1 := 500 * (FX - FY);
  B1 := 200 * (FY - FZ);
  if Preserve then L1 := L;
  C[0] := Round(L1 * 2.55);
  C[1] := Round(A1 + 128);
  C[2] := Round(B1 + 128);
end;

procedure TestPhoto(Bits: Integer);
var
  D: TImgDocument;
  P: TAdjustParams;
  C, E: TCodes;
  T: string;
  K: Pointer;
begin
  T := Format(' (%d bits)', [Bits]);
  P := AdjustDefaults(akPhotoFilter);
  P.PhotoDensity := 50;
  P.PhotoPreserveLum := False;
  P.PhotoColor := RgbOfLab(67.06, 32, 120);
  (* a colour outside sRGB: L 50 a +100 b -100 *)
  D := AdjDoc(Bits, 128, 228, 28, P, 'phfl', PhflLab(67.06, 32, 120, 50, False));
  try
    K := LabAdjustNew(D, D[1]);
    Check(K <> nil, 'a Photo Filter is drawn in Lab' + T);
    LabAdjustFree(K);
    LabAt(D, 3, 3, C);
    Filtered(128 / 2.55, 100, -100, 67.06, 32, 120, 0.5, False, E);
    Check(Near(C, E[0], E[1], E[2], 1), Format('Photo Filter (L 67 a 32 b 120, 50 %%) in XYZ from the Lab values (%d %d %d): ',
      [E[0], E[1], E[2]]) + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  P.PhotoPreserveLum := True;
  D := AdjDoc(Bits, 128, 228, 28, P, 'phfl', PhflLab(67.06, 32, 120, 50, True));
  try
    LabAt(D, 3, 3, C);
    Filtered(128 / 2.55, 100, -100, 67.06, 32, 120, 0.5, True, E);
    Check(Near(C, E[0], E[1], E[2], 1) and (C[0] = 128), 'Preserve Luminosity keeps L: ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
end;

{ ---------- adjustments on sRGB, back as a Lab difference ---------- }

procedure TestRgbKinds(Bits: Integer);
var
  D: TImgDocument;
  P: TAdjustParams;
  C: TCodes;
  T: string;
  K: Pointer;
  Px: TPixel;
  R1: TRaster;
begin
  T := Format(' (%d bits)', [Bits]);
  (* Color Balance at zero: nothing changes, even outside sRGB *)
  P := AdjustDefaults(akColorBalance);
  D := AdjDoc(Bits, 128, 228, 28, P, '', nil);
  try
    K := LabAdjustNew(D, D[1]);
    Check(K <> nil, 'Color Balance is drawn in Lab' + T);
    LabAdjustFree(K);
    LabAt(D, 3, 3, C);
    Check(Near(C, 128, 228, 28, 0), 'Color Balance at zero keeps a colour outside sRGB exactly: ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  (* Hue/Saturation: saturation -100 makes greys; a grey stays exactly *)
  P := AdjustDefaults(akHueSat);
  P.Saturation := -100;
  D := AdjDoc(Bits, 77, 128, 128, P, '', nil);
  try
    LabAt(D, 3, 3, C);
    Check(Near(C, 77, 128, 128, 0), 'Hue/Saturation -100 keeps a grey''s Lab exactly: ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  D := AdjDoc(Bits, 140, 170, 100, P, '', nil);
  try
    LabAt(D, 3, 3, C);
    Check((Abs(C[1] - 128) <= 1) and (Abs(C[2] - 128) <= 1), 'and turns a colour grey (a, b neutral): ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  D := AdjDoc(Bits, 128, 228, 28, P, '', nil);
  try
    LabAt(D, 3, 3, C);
    Check((Abs(C[1] - 128) <= 1) and (Abs(C[2] - 128) <= 1), 'also outside sRGB: ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  (* the RGB result for an in-gamut colour: Hue +180 *)
  P := AdjustDefaults(akHueSat);
  P.Hue := 180;
  D := AdjDoc(Bits, 140, 170, 100, P, '', nil);
  try
    LabAt(D, 3, 3, C);
    Px := MakePixel(140, 170, 100);
    LabPxToRgb8(Px);
    R1 := TRaster.Create(1, 1);
    try
      R1[0, 0] := MakePixel(Px.R, Px.G, Px.B);
      ApplyAdjustParams(R1, P);
      Px := R1[0, 0];
    finally
      R1.Free;
    end;
    LabPxFromRgb8(Px);
    Check(Near(C, Px.R, Px.G, Px.B, 2), Format('Hue +180 in sRGB, back to Lab (%d %d %d): ', [Px.R, Px.G, Px.B]) + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  LabAdjXOn := False;
  D := AdjDoc(Bits, 140, 170, 100, P, '', nil);
  try
    Check(LabAdjustNew(D, D[1]) = nil, 'switched off: left to the RGB copy' + T);
  finally
    D.Free;
    LabAdjXOn := True;
  end;
end;

{ ---------- effects in Color, Luminosity, Dissolve ---------- }

procedure TestFxModes(Bits: Integer);
var
  D: TImgDocument;
  E: TLayerEffect;
  C: TCodes;
  T: string;
  Tol: Integer;
begin
  T := Format(' (%d bits)', [Bits]);
  if Bits = 16 then Tol := 1 else Tol := 0;
  D := BaseDoc(Bits);
  try
    E := NewFx(D[1], fxColorOverlay, bmColor);
    SetLabColor(E, 50, 50, -50);
    D.Changed;
    Check(LabFxSupported(D[1]), 'an effect in Color mode is drawn in Lab' + T);
    LabAt(D, 20, 20, C);
    Check(Near(C, 200, 178, 78, Tol + 1), 'Color overlay: L from below, a b from the effect: ' + CodesTxt(C) + T);
    E.Opacity := 50;
    D.Changed;
    LabAt(D, 20, 20, C);
    Check(Near(C, 200, 153, 103, Tol + 1), 'at 50 %: a b half way: ' + CodesTxt(C) + T);
    E.Opacity := 100;
    E.Mode := bmLuminosity;
    D.Changed;
    LabAt(D, 20, 20, C);
    Check(Near(C, 128, 128, 128, Tol + 1), 'Luminosity overlay: L from the effect, a b from below: ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render (Luminosity)' + T);
    E.Mode := bmDissolve;
    E.Opacity := 100;
    D.Changed;
    LabAt(D, 20, 20, C);
    Check(Near(C, 128, 178, 78, Tol + 1), 'Dissolve at 100 %: the effect''s colour: ' + CodesTxt(C) + T);
    E.Opacity := 50;
    D.Changed;
    LabAt(D, 20, 20, C);
    (* ImgLayerFx draws a Dissolve effect as Normal (its pattern is not
       modelled, in RGB either) *)
    Check(Near(C, 164, 153, 103, Tol + 1), 'Dissolve at 50 %: as Normal, half way in Lab: ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render (Dissolve)' + T);
    E.Mode := bmHue;
    D.Changed;
    Check(not LabFxSupported(D[1]), 'Hue is still drawn on the RGB copy' + T);
  finally
    D.Free;
  end;
end;

{ ---------- knockouts with effects or clipped layers ---------- }

function KnockDoc(Bits: Integer): TImgDocument;
var
  L: TLayerSpecs;
begin
  SetLength(L, 4);
  L[0] := Spec(0, 0, 40, 40, 128, 228, 28, 255);
  L[1] := Spec(0, 0, 40, 40, 60, 128, 128, 255);
  L[2] := Spec(12, 12, 28, 28, 200, 100, 150, 255);
  L[3] := Spec(12, 12, 20, 28, 180, 160, 60, 255);
  Result := LoadBytes(MakeLabPsd(40, 40, Bits, L));
  Result[0].Name := 'Background';
end;

procedure TestKnockFx(Bits: Integer);
var
  D: TImgDocument;
  Fx: TLayerFx;
  E: TLayerEffect;
  C: TCodes;
  T: string;
  Tol: Integer;
begin
  T := Format(' (%d bits)', [Bits]);
  if Bits = 16 then Tol := 1 else Tol := 0;
  (* a deep knockout at fill 0 with a drop shadow: the shape shows the
     Background, the shadow lies outside it *)
  D := KnockDoc(Bits);
  try
    D.DeleteObject(3);
    Fx := EnsureObjFx(D[2]);
    Fx.FillOpacity := 0;
    Fx.Knockout := 2;
    E := NewFx(D[2], fxDropShadow, bmNormal);
    E.Color := MakePixel(0, 0, 0);
    E.Distance := 6;
    E.UseGlobal := False;
    E.Angle := 135;
    E.Size := 0;
    E.Spread := 0;
    D.Changed;
    Check(LabFxSupported(D[2]), 'a knockout with effects is drawn in Lab' + T);
    LabAt(D, 15, 15, C);
    Check(Near(C, 128, 228, 28, Tol), 'its shape shows the Background''s Lab: ' + CodesTxt(C) + T);
    LabAt(D, 31, 31, C);
    Check(Near(C, 0, 128, 128, Tol + 1), 'its shadow beside it: ' + CodesTxt(C) + T);
    LabAt(D, 5, 5, C);
    Check(Near(C, 60, 128, 128, Tol), 'elsewhere the layer below: ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render (knockout with effects)' + T);
  finally
    D.Free;
  end;
  (* a deep knockout base with a clipped layer *)
  D := KnockDoc(Bits);
  try
    D[3].Clipped := True;
    Fx := EnsureObjFx(D[2]);
    Fx.FillOpacity := 255;
    Fx.Knockout := 2;
    D.Changed;
    LabAt(D, 15, 15, C);
    Check(Near(C, 180, 160, 60, Tol), 'a knockout base: its clipped layer over it: ' + CodesTxt(C) + T);
    LabAt(D, 24, 15, C);
    Check(Near(C, 200, 100, 150, Tol), 'the base beside it: ' + CodesTxt(C) + T);
    Fx.FillOpacity := 0;
    D.Changed;
    LabAt(D, 24, 15, C);
    Check(Near(C, 128, 228, 28, Tol), 'at fill 0 the clipping group knocks out to the Background: ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render (knockout with clipped layers)' + T);
  finally
    D.Free;
  end;
end;

procedure RunBits(Bits: Integer);
begin
  WriteLn(Format('-- gradient maps in Lab, %d bits', [Bits]));
  TestGradMap(Bits);
  WriteLn(Format('-- photo filter in Lab, %d bits', [Bits]));
  TestPhoto(Bits);
  WriteLn(Format('-- adjustments on sRGB in Lab, %d bits', [Bits]));
  TestRgbKinds(Bits);
  WriteLn(Format('-- effects in Color / Luminosity / Dissolve, %d bits', [Bits]));
  TestFxModes(Bits);
  WriteLn(Format('-- knockouts with effects or clipped layers, %d bits', [Bits]));
  TestKnockFx(Bits);
end;

begin
  Passed := 0;
  Failed := 0;
  WriteLn('-- adjustment vector masks');
  TestVecMask;
  RunBits(8);
  RunBits(16);
  WriteLn(Format('TestLab15: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
