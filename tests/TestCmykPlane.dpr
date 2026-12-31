program TestCmykPlane;

(*
  FMXPaint - engine tests for the CMYK channels kept with each object
  (ImgCmykPlane) and the compositing of CMYK documents from them
  (ImgCmykComp):
    - a CMYK PSD (made here, 8 and 16 bits) keeps every layer's C, M, Y, K
      values exactly;
    - the planes stay valid while the pixels do: a move and a duplicate
      keep them, a changed pixel or a resize drops them for good;
    - blends, opacity, fill opacity, masks and groups composited from the
      inks, against values worked out here from the formulas (in the
      inks) and converted with the same ICC transform;
    - adjustments (Invert, Posterize, Threshold, Brightness/Contrast,
      Selective Color) on the inks;
    - an object without inks keeps its exact RGB where it covers;
    - documents the unit does not composite fall back (effects in
      Darker / Lighter Color, no inks);
    - PSD ('fxCK') and .fxp ('CMYP') round trips: the channels byte for
      byte, the composite unchanged; a changed layer writes none;
    - threaded row bands give the same result as one band, 8 and 16 bits.
  The match with Photoshop itself is TestPsdFidelity's job.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgLayersHi, ImgFile, ImgAdjust,
  ImgAdjustMore, ImgAdjustPs, ImgTone, ImgHiBit, ImgHiPar, ImgPsd, ImgPsdLayers, ImgCmyk, ImgWorkSpace,
  ImgCmykPlane, ImgCmykComp, ImgLayerFx, ImgBlendOpts, ImgMaskFx;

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

{ ---------- a CMYK PSD made here ---------- }

type
  TInk = array[0..3] of Integer;    (* stored values (max = no ink) *)
  TLayerSpec = record
    Name: string;
    L, T, W, H: Integer;
    Ink: array of TInk;             (* W * H *)
    Alpha: array of Integer;        (* W * H *)
    BlendKey: string;
    Opacity: Byte;
    Fill: Integer;                  (* 255 = none *)
  end;
  TLayerSpecs = array of TLayerSpec;

procedure W8(S: TStream; V: Integer);
var
  B: Byte;
begin
  B := V and $FF;
  S.WriteBuffer(B, 1);
end;

procedure W16(S: TStream; V: Integer);
begin
  W8(S, V shr 8);
  W8(S, V);
end;

procedure W32(S: TStream; V: Cardinal);
begin
  W8(S, V shr 24);
  W8(S, V shr 16);
  W8(S, V shr 8);
  W8(S, V);
end;

procedure WStr(S: TStream; const K: string);
var
  I: Integer;
begin
  for I := 1 to Length(K) do W8(S, Ord(K[I]));
end;

(* the pixel value at the depth from a 16-bit-scale stored value *)
procedure WSample(S: TStream; V, Depth: Integer);
begin
  if Depth = 16 then W16(S, V) else W8(S, V);
end;

function MakeCmykPsd(const Specs: TLayerSpecs; DW, DH, Depth: Integer): TBytes;
var
  S, LI, Ex: TMemoryStream;
  I, J, C, N, Bpp, NLen, Pad: Integer;
  Merged: array of TInk;
begin
  S := TMemoryStream.Create;
  LI := TMemoryStream.Create;
  try
    if Depth = 16 then Bpp := 2 else Bpp := 1;
    WStr(S, '8BPS');
    W16(S, 1);
    for I := 1 to 6 do W8(S, 0);
    W16(S, 4);
    W32(S, DH);
    W32(S, DW);
    W16(S, Depth);
    W16(S, 4);
    W32(S, 0); (* colour mode data *)
    W32(S, 0); (* resources *)
    (* layer info *)
    W16(LI, Length(Specs));
    for I := 0 to High(Specs) do
      with Specs[I] do
      begin
        W32(LI, T);
        W32(LI, L);
        W32(LI, T + H);
        W32(LI, L + W);
        W16(LI, 5);
        W16(LI, $FFFF);
        W32(LI, 2 + W * H * Bpp);
        for C := 0 to 3 do
        begin
          W16(LI, C);
          W32(LI, 2 + W * H * Bpp);
        end;
        WStr(LI, '8BIM');
        WStr(LI, BlendKey);
        W8(LI, Opacity);
        W8(LI, 0);
        W8(LI, 0);
        W8(LI, 0);
        Ex := TMemoryStream.Create;
        try
          W32(Ex, 0);
          W32(Ex, 0);
          NLen := Length(Name);
          W8(Ex, NLen);
          WStr(Ex, Name);
          Pad := ((NLen + 1 + 3) and not 3) - (NLen + 1);
          for J := 1 to Pad do W8(Ex, 0);
          if Fill < 255 then
          begin
            WStr(Ex, '8BIM');
            WStr(Ex, 'iOpa');
            W32(Ex, 4);
            W8(Ex, Fill);
            W8(Ex, 0);
            W8(Ex, 0);
            W8(Ex, 0);
          end;
          W32(LI, Ex.Size);
          LI.CopyFrom(Ex, 0);
        finally
          Ex.Free;
        end;
      end;
    for I := 0 to High(Specs) do
      with Specs[I] do
      begin
        N := W * H;
        W16(LI, 0);
        for J := 0 to N - 1 do WSample(LI, Alpha[J], Depth);
        for C := 0 to 3 do
        begin
          W16(LI, 0);
          for J := 0 to N - 1 do WSample(LI, Ink[J][C], Depth);
        end;
      end;
    if LI.Size mod 2 <> 0 then W8(LI, 0);
    W32(S, LI.Size + 4 + 4);
    W32(S, LI.Size);
    S.CopyFrom(LI, 0);
    W32(S, 0); (* global mask *)
    (* merged image: the bottom layer (only for the reader's checks) *)
    SetLength(Merged, DW * DH);
    for J := 0 to DW * DH - 1 do
      for C := 0 to 3 do
        if Depth = 16 then Merged[J][C] := 65535 else Merged[J][C] := 255;
    W16(S, 0);
    for C := 0 to 3 do
      for J := 0 to DW * DH - 1 do WSample(S, Merged[J][C], Depth);
    Result := nil;
    SetLength(Result, S.Size);
    S.Position := 0;
    S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
    LI.Free;
  end;
end;

function LoadBytes(const B: TBytes): TImgDocument;
var
  M: TMemoryStream;
begin
  M := TMemoryStream.Create;
  try
    M.WriteBuffer(B[0], Length(B));
    M.Position := 0;
    Result := LoadPsdFromStream(M);
  finally
    M.Free;
  end;
end;

(* a W x H layer: ink chosen per pixel by Fn's index pattern *)
function Spec(const Name, Key: string; L, T, W, H: Integer; Op: Byte; Fill: Integer;
  Seed, Depth: Integer): TLayerSpec;
var
  I, C, Mx: Integer;
begin
  Result.Name := Name;
  Result.BlendKey := Key;
  Result.L := L;
  Result.T := T;
  Result.W := W;
  Result.H := H;
  Result.Opacity := Op;
  Result.Fill := Fill;
  if Depth = 16 then Mx := 65535 else Mx := 255;
  SetLength(Result.Ink, W * H);
  SetLength(Result.Alpha, W * H);
  for I := 0 to W * H - 1 do
  begin
    for C := 0 to 3 do
      Result.Ink[I][C] := (((I + 1) * (37 + 11 * C) + Seed * 53 + C * 71) mod 256) * Mx div 255;
    (* rich colours: some pixels with heavy black *)
    if I mod 3 = 0 then Result.Ink[I][3] := Mx div 5;
    if Depth = 16 then
      for C := 0 to 3 do Result.Ink[I][C] := Min(65535, Result.Ink[I][C] + (I * 7 + C) mod 200);
    Result.Alpha[I] := Mx;
  end;
end;

{ ---------- expected values ---------- }

function InkRgb(C, M, Y, K: Double): TPixel;
var
  B: array[0..3] of Byte;
begin
  B[0] := Round(Min(1, Max(0, C)) * 255);
  B[1] := Round(Min(1, Max(0, M)) * 255);
  B[2] := Round(Min(1, Max(0, Y)) * 255);
  B[3] := Round(Min(1, Max(0, K)) * 255);
  Result := clTransparentPx;
  CmykToBGRA(@B[0], @Result, 1, nil, True);
  Result.A := 255;
end;

function Q8(V: Double): Double;
begin
  Result := Round(Min(1, Max(0, V)) * 255) / 255;
end;

function Comp(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

function SameRgb(const A, B: TPixel): Boolean;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B);
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then
  begin
    Result := 999;
    Exit;
  end;
  for I := 0 to A.Width * A.Height - 1 do
  begin
    Result := Max(Result, Abs(A.Data[I].R - B.Data[I].R));
    Result := Max(Result, Abs(A.Data[I].G - B.Data[I].G));
    Result := Max(Result, Abs(A.Data[I].B - B.Data[I].B));
    Result := Max(Result, Abs(A.Data[I].A - B.Data[I].A));
  end;
end;

function Burn(B, S: Double): Double;
begin
  if B >= 1 then Result := 1
  else if S <= 0 then Result := 0
  else Result := 1 - Min(1, (1 - B) / S);
end;

(* the Selective Color of TestAdjust (absolute; whites: cyan +20, black
   +10; neutrals: magenta -30), the ranges from the colour the inks make
   in the simple model (stored C, M, Y times K) *)
procedure SelExpect(const B: array of Double; var E: array of Double);
var
  R, G, Bl, Mx, Mn, Wh, Ne: Double;
  C: Integer;
begin
  R := B[0] * B[3];
  G := B[1] * B[3];
  Bl := B[2] * B[3];
  Mx := Max(R, Max(G, Bl));
  Mn := Min(R, Min(G, Bl));
  if Mn > 0.5 then Wh := (Mn - 0.5) * 2 else Wh := 0;
  Ne := Max(0, 1 - (Abs(Mx - 0.5) + Abs(Mn - 0.5)));
  for C := 0 to 3 do E[C] := B[C];
  E[0] := 1 - Min(1, Max(0, (1 - B[0]) + Wh * 0.2));
  E[3] := 1 - Min(1, Max(0, (1 - B[3]) + Wh * 0.1));
  E[1] := 1 - Min(1, Max(0, (1 - B[1]) - Ne * 0.3));
end;

{ ---------- tests ---------- }

procedure TestImport;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  P: TCmykPlane;
  I, X, Y, C, Bad, Depth: Integer;
  V: array[0..3] of Double;
begin
  WriteLn('import keeps the inks');
  for Depth := 0 to 1 do
  begin
    SetLength(Sp, 2);
    Sp[0] := Spec('Back', 'norm', 0, 0, 8, 6, 255, 255, 1, 8 + 8 * Depth);
    Sp[1] := Spec('Top', 'mul ', 2, 1, 5, 4, 200, 255, 2, 8 + 8 * Depth);
    D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 8 + 8 * Depth));
    try
      Check(D.CmykBlend and (D.Count = 2), Format('%d-bit: a CMYK document of 2 layers', [8 + 8 * Depth]));
      Bad := 0;
      for I := 0 to 1 do
      begin
        P := ObjCmykPlane(D[I]);
        if (P = nil) or (P.Width <> Sp[I].W) or (P.Height <> Sp[I].H) or (P.Bits <> 8 + 8 * Depth) then
        begin
          Inc(Bad, 1000);
          Continue;
        end;
        for Y := 0 to P.Height - 1 do
          for X := 0 to P.Width - 1 do
            for C := 0 to 3 do
              if P.Data[(Y * P.Width + X) * 4 + C] <> Sp[I].Ink[Y * Sp[I].W + X][C] then Inc(Bad);
        P.Sample(1, 1, V[0], V[1], V[2], V[3]);
        if Abs(V[3] * P.MaxValue - Sp[I].Ink[1 * Sp[I].W + 1][3]) > 1E-6 then Inc(Bad);
      end;
      Check(Bad = 0, Format('%d-bit: every C, M, Y, K value of both layers kept exactly (%d wrong)',
        [8 + 8 * Depth, Bad]));
      Check(CmykCompositeSupported(D), Format('%d-bit: composited from the inks', [8 + 8 * Depth]));
    finally
      D.Free;
    end;
  end;
end;

procedure TestValidity;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  O, Cl: TImgObject;
  P: TCmykPlane;
  R1, R2: TRaster;
begin
  WriteLn('validity');
  SetLength(Sp, 2);
  Sp[0] := Spec('Back', 'norm', 0, 0, 8, 6, 255, 255, 1, 8);
  Sp[1] := Spec('Top', 'norm', 2, 1, 5, 4, 255, 255, 2, 8);
  D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 8));
  try
    O := D[1];
    Check(ObjCmykPlane(O) <> nil, 'valid after reading');
    O.Left := O.Left + 2;
    O.Top := O.Top + 1;
    D.Changed;
    Check(ObjCmykPlane(O) <> nil, 'a move keeps the inks');
    R1 := Comp(D);
    try
      P := ObjCmykPlane(O);
      Check(SameRgb(R1[O.Left + 1, O.Top + 1], InkRgb(P.Data[(1 * 5 + 1) * 4] / 255,
        P.Data[(1 * 5 + 1) * 4 + 1] / 255, P.Data[(1 * 5 + 1) * 4 + 2] / 255, P.Data[(1 * 5 + 1) * 4 + 3] / 255)),
        'the moved layer is drawn from its inks at its new place');
    finally
      R1.Free;
    end;
    Cl := O.Clone;
    try
      Check((ObjCmykPlane(Cl) <> nil) and (ObjCmykPlane(Cl) <> ObjCmykPlane(O)), 'a duplicate has its own valid copy');
    finally
      Cl.Free;
    end;
    O.Raster.Pixels[0, 0] := MakePixel(1, 2, 3, 255);
    D.Changed;
    Check(ObjCmykPlane(O) = nil, 'a changed pixel drops the inks');
    Check((ObjCmykPlaneRaw(O) <> nil) and ObjCmykPlaneRaw(O).Dead, '... for good (dead)');
    Check(ObjCmykPlaneFor(D, D[0]) <> nil, 'the other layer keeps its inks');
    O := D[0];
    O.Raster.SetSize(4, 4);
    D.Changed;
    Check(ObjCmykPlane(O) = nil, 'a resized raster drops the inks');
    CmykDropStalePlanes(D);
    Check((D[0].CmykData = nil) and (D[1].CmykData = nil), 'CmykDropStalePlanes frees dropped planes');
    Check(not CmykCompositeSupported(D), 'no inks left: the general compositor');
  finally
    D.Free;
  end;
  (* the cached check follows the change stamp *)
  D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 8));
  try
    Check(ObjCmykPlaneFor(D, D[1]) <> nil, 'cached check: valid');
    D[1].Raster.Pixels[1, 1] := MakePixel(9, 9, 9, 255);
    D.Changed;
    Check(ObjCmykPlaneFor(D, D[1]) = nil, 'cached check: a change is seen after Changed');
    R1 := Comp(D);
    CmykCompositeEnabled := False;
    R2 := Comp(D);
    CmykCompositeEnabled := True;
    try
      Check(SameRgb(R1[3, 2], MakePixel(9, 9, 9, 255)) and SameRgb(R1[4, 3], D[1].Raster[2, 2]) and
        SameRgb(R1[3, 2], R2[3, 2]),
        'a layer without inks is drawn from RGB (its exact colour where it covers)');
    finally
      R1.Free;
      R2.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestBlend;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  R, R2: TRaster;
  I, X, Y, C, Bad, BadF, Diff: Integer;
  B, S, E: array[0..3] of Double;
  F: Double;
  PB, PT: TCmykPlane;
begin
  WriteLn('compositing from the inks');
  SetLength(Sp, 2);
  Sp[0] := Spec('Back', 'norm', 0, 0, 8, 6, 255, 255, 1, 8);
  Sp[1] := Spec('Top', 'mul ', 2, 1, 5, 4, 128, 255, 2, 8);
  D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 8));
  R := Comp(D);
  try
    PB := ObjCmykPlane(D[0]);
    PT := ObjCmykPlane(D[1]);
    Bad := 0;
    for Y := 0 to 5 do
      for X := 0 to 7 do
      begin
        PB.Sample(X, Y, B[0], B[1], B[2], B[3]);
        if (X >= 2) and (X < 7) and (Y >= 1) and (Y < 5) then
        begin
          PT.Sample(X - 2, Y - 1, S[0], S[1], S[2], S[3]);
          (* Multiply on the stored values, opacity 128 *)
          for C := 0 to 3 do E[C] := Q8(B[C] + (B[C] * S[C] - B[C]) * (128 / 255));
        end
        else
          for C := 0 to 3 do E[C] := B[C];
        if not SameRgb(R[X, Y], InkRgb(E[0], E[1], E[2], E[3])) then Inc(Bad);
      end;
    Check(Bad = 0, Format('Multiply at opacity 128: every pixel the ICC colour of the hand-mixed inks (%d off)', [Bad]));
    CmykCompositeEnabled := False;
    R2 := Comp(D);
    CmykCompositeEnabled := True;
    Diff := MaxDiff(R, R2);
    R2.Free;
    Check(Diff > 0, Format('... and not what inks rebuilt from RGB give (max difference %d)', [Diff]));
  finally
    R.Free;
    D.Free;
  end;
  (* fill opacity in a special mode: the inks move to the neutral one *)
  Sp[1] := Spec('Top', 'idiv', 0, 0, 8, 6, 255, 100, 3, 8);
  D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 8));
  R := Comp(D);
  try
    PB := ObjCmykPlane(D[0]);
    PT := ObjCmykPlane(D[1]);
    BadF := 0;
    F := 100 / 255;
    for I := 0 to 47 do
    begin
      X := I mod 8;
      Y := I div 8;
      PB.Sample(X, Y, B[0], B[1], B[2], B[3]);
      PT.Sample(X, Y, S[0], S[1], S[2], S[3]);
      for C := 0 to 3 do E[C] := Burn(B[C], 1 + (S[C] - 1) * F);
      if not SameRgb(R[X, Y], InkRgb(E[0], E[1], E[2], E[3])) then Inc(BadF);
    end;
    Check(BadF = 0, Format('Color Burn at fill 100: the inks moved towards no ink, then burnt (%d off)', [BadF]));
  finally
    R.Free;
    D.Free;
  end;
end;

(* a layer mask with density and feather (maskfeather) is applied by
   the ink compositor too: the composite equals the one with the
   effective mask baked into the mask's pixels, and differs from the
   plain mask *)
procedure TestMaskFx;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  M: TLayerMask;
  X, Y: Integer;
  RPlain, RFx, RBaked: TRaster;
begin
  WriteLn('mask density and feather on the inks');
  SetLength(Sp, 2);
  Sp[0] := Spec('Back', 'norm', 0, 0, 16, 12, 255, 255, 1, 8);
  Sp[1] := Spec('Top', 'mul ', 0, 0, 16, 12, 255, 255, 2, 8);
  D := LoadBytes(MakeCmykPsd(Sp, 16, 12, 8));
  RPlain := nil;
  RFx := nil;
  RBaked := nil;
  try
    Check(AddLayerMask(D, 1, miRevealAll), 'mask added');
    M := D[1].LayerMask;
    (* the left half hidden *)
    for Y := 0 to M.Raster.Height - 1 do
      for X := 0 to (M.Raster.Width div 2) - 1 do
        M.Raster[X, Y] := MakePixel(0, 0, 0, 255);
    Check(CmykCompositeSupported(D), 'masked CMYK document composited from the inks');
    RPlain := Comp(D);
    Check(SetMaskFx(D, 1, 128, 2.5), 'density 50 % and feather 2.5 px set');
    RFx := Comp(D);
    Check(MaxDiff(RPlain, RFx) > 0, 'density and feather change the ink composite');
    Check(BakeMaskFx(D, 1), 'effective mask baked into the pixels');
    RBaked := Comp(D);
    Check(MaxDiff(RFx, RBaked) <= 1, Format('ink composite with density and feather = with the baked mask (max %d)',
      [MaxDiff(RFx, RBaked)]));
  finally
    RPlain.Free;
    RFx.Free;
    RBaked.Free;
    D.Free;
  end;
end;

procedure TestAdjust;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  R: TRaster;
  A: TAdjustmentObject;
  P: TAdjustParams;
  PB: TCmykPlane;
  K, X, Y, C, Bad: Integer;
  B, E: array[0..3] of Double;
  L: Double;
  Lut: TToneLut;
const
  Names: array[0..4] of string = ('Invert', 'Posterize 4', 'Threshold 100', 'Brightness/Contrast legacy 20 / 30',
    'Selective Color absolute, whites and neutrals');

  function Post(V: Double; N: Integer): Double;
  begin
    Result := Min(N - 1, (Round(V * 255) * N) div 256) / (N - 1);
  end;

begin
  WriteLn('adjustments on the inks');
  for K := 0 to 4 do
  begin
    SetLength(Sp, 1);
    Sp[0] := Spec('Back', 'norm', 0, 0, 8, 6, 255, 255, 5, 8);
    D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 8));
    try
      case K of
        0: P := AdjustDefaults(akInvert);
        1: begin P := AdjustDefaults(akPosterize); P.PosterizeLevels := 4; end;
        2: begin P := AdjustDefaults(akThreshold); P.Threshold := 100; end;
        3: begin P := AdjustDefaults(akBrightContrast); P.Brightness := 20; P.Contrast := 30; P.BcModern := False; end;
      else
        P := AdjustDefaults(akSelectiveColor);
        P.More.SelAbsolute := True;
        P.More.Sel[6][0] := 20;
        P.More.Sel[6][3] := 10;
        P.More.Sel[7][1] := -30;
      end;
      A := TAdjustmentObject.CreateAdjust('Adj', 8, 6, P);
      D.AddObject(A);
      Check(CmykCompositeSupported(D) and CmykAdjustmentsOnInks(D), Names[K] + ': applied on the inks');
      R := Comp(D);
      try
        PB := ObjCmykPlane(D[0]);
        Bad := 0;
        for Y := 0 to 5 do
          for X := 0 to 7 do
          begin
            PB.Sample(X, Y, B[0], B[1], B[2], B[3]);
            case K of
              0: for C := 0 to 3 do E[C] := 1 - B[C];
              1: for C := 0 to 3 do E[C] := Post(B[C], 4);
              2:
                begin
                  L := (0.3 * B[0] + 0.59 * B[1] + 0.11 * B[2]) * B[3];
                  E[0] := 1;
                  E[1] := 1;
                  E[2] := 1;
                  if Round(L * 255) >= 100 then E[3] := 1 else E[3] := 0;
                end;
              3:
                begin
                  PsBCLut(20, 30, False, Lut);
                  for C := 0 to 3 do E[C] := Lut[Round(B[C] * 255)] / 255;
                end;
            else
              SelExpect(B, E);
            end;
            if not SameRgb(R[X, Y], InkRgb(E[0], E[1], E[2], E[3])) then Inc(Bad);
          end;
        Check(Bad = 0, Format('%s: every pixel as worked out on the inks (%d off)', [Names[K], Bad]));
      finally
        R.Free;
      end;
    finally
      D.Free;
    end;
  end;
end;

procedure TestNoInkCover;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  O: TImgObject;
  R: TRaster;
begin
  WriteLn('objects without inks');
  SetLength(Sp, 1);
  Sp[0] := Spec('Back', 'norm', 0, 0, 8, 6, 255, 255, 1, 8);
  D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 8));
  try
    O := TImgObject.Create('Painted', 8, 6);
    O.Raster.Clear(clTransparentPx);
    O.Raster.Pixels[2, 2] := MakePixel(250, 10, 30, 255);
    O.Raster.Pixels[3, 2] := MakePixel(20, 200, 90, 128);
    D.AddObject(O);
    Check(CmykCompositeSupported(D), 'a new RGB layer over inks: still composited from the inks');
    R := Comp(D);
    try
      Check(SameRgb(R[2, 2], MakePixel(250, 10, 30, 255)), 'an opaque RGB pixel keeps its exact colour (not round-tripped through inks)');
      Check(not SameRgb(R[3, 2], MakePixel(20, 200, 90, 255)), 'a half-covering one mixes in the inks');
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestFallback;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
begin
  WriteLn('documents left to the general compositor');
  SetLength(Sp, 2);
  Sp[0] := Spec('Back', 'norm', 0, 0, 8, 6, 255, 255, 1, 8);
  Sp[1] := Spec('Top', 'scrn', 1, 1, 5, 4, 255, 255, 2, 8);
  D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 8));
  try
    Check(CmykCompositeSupported(D), 'plain layers: supported');
    EnsureObjFx(D[1]).AddNew(fxDropShadow);
    D.Changed;
    (* cmyk12: effects in separable modes are drawn on the inks (ImgCmykFx) *)
    Check(CmykCompositeSupported(D), 'a drop shadow: supported (on the inks)');
    (* ---- cmyk13 ---- Hue, Saturation, Color, Luminosity are drawn on the
       inks too; Darker / Lighter Color are not *)
    ObjFx(D[1])[0].Mode := bmHue;
    D.Changed;
    Check(CmykCompositeSupported(D), 'an effect in Hue: supported (on the inks)');
    ObjFx(D[1])[0].Mode := bmDarkerColor;
    D.Changed;
    Check(CmykCompositeSupported(D), 'an effect in Darker Color: supported (cmyk14: ImgCmykFxMix)');
    (* ---- end cmyk13 ---- *)
    ClearObjFx(D[1]);
    D.Changed;
    Check(CmykCompositeSupported(D), '... supported again without it');
    CmykCompositeEnabled := False;
    Check(not CmykCompositeSupported(D), 'switched off: not supported');
    CmykCompositeEnabled := True;
    SetDocWorkSpace(D, wsRGB, nil);
    Check(not CmykCompositeSupported(D), 'an RGB working space: not supported');
  finally
    D.Free;
  end;
end;

function PlaneBytesEqual(A, B: TCmykPlane): Boolean;
var
  I: Integer;
begin
  Result := (A <> nil) and (B <> nil) and (A.Width = B.Width) and (A.Height = B.Height) and
    (A.Bits = B.Bits) and (Length(A.Data) = Length(B.Data));
  if not Result then Exit;
  for I := 0 to High(A.Data) do
    if A.Data[I] <> B.Data[I] then
    begin
      Result := False;
      Exit;
    end;
end;

function SaveTo(D: TImgDocument; Fxp: Boolean): TMemoryStream;
begin
  Result := TMemoryStream.Create;
  if Fxp then SaveNativeToStream(D, Result) else SavePsdToStream(D, Result);
  Result.Position := 0;
end;

function SameStreams(A, B: TMemoryStream): Boolean;
begin
  Result := (A.Size = B.Size) and CompareMem(A.Memory, B.Memory, A.Size);
end;

procedure TestRoundTrips;
var
  Sp: TLayerSpecs;
  D, D2, D3: TImgDocument;
  M, M2: TMemoryStream;
  R1, R2: TRaster;
  H1, H2: TRaster16;
  Depth, F, I, Bits: Integer;
  Ok: Boolean;
  Nm: string;
begin
  WriteLn('round trips');
  for Depth := 0 to 1 do
    for F := 0 to 1 do
    begin
      Bits := 8 + 8 * Depth;
      if F = 1 then Nm := Format('.fxp %d-bit', [Bits]) else Nm := Format('PSD %d-bit', [Bits]);
      SetLength(Sp, 3);
      Sp[0] := Spec('Back', 'norm', 0, 0, 8, 6, 255, 255, 1, Bits);
      Sp[1] := Spec('Mid', 'over', 1, 0, 6, 5, 180, 255, 2, Bits);
      Sp[2] := Spec('Top', 'div ', 3, 2, 4, 4, 255, 90, 3, Bits);
      D := LoadBytes(MakeCmykPsd(Sp, 8, 6, Bits));
      try
        M := SaveTo(D, F = 1);
        try
          if F = 1 then D2 := LoadNativeFromStream(M) else D2 := LoadPsdFromStream(M);
          try
            Ok := D2.Count = 3;
            for I := 0 to 2 do
              Ok := Ok and PlaneBytesEqual(ObjCmykPlane(D[I]), ObjCmykPlane(D2[I]));
            Check(Ok, Nm + ': every layer''s C, M, Y, K values back byte for byte, still valid');
            Check(D2.CmykBlend and CmykCompositeSupported(D2), Nm + ': still a CMYK document composited from the inks');
            if Depth = 0 then
            begin
              R1 := Comp(D);
              R2 := Comp(D2);
              try
                Check(MaxDiff(R1, R2) = 0, Nm + ': the same composite');
              finally
                R1.Free;
                R2.Free;
              end;
            end
            else
            begin
              H1 := TRaster16.Create(0, 0);
              H2 := TRaster16.Create(0, 0);
              try
                HiComposite(D, H1);
                HiComposite(D2, H2);
                Check((H1.Width = H2.Width) and CompareMem(H1.PixelPtr(0, 0), H2.PixelPtr(0, 0),
                  H1.Width * H1.Height * SizeOf(TPixel16)), Nm + ': the same composite');
              finally
                H1.Free;
                H2.Free;
              end;
            end;
            (* a second save is the same file *)
            M2 := SaveTo(D2, F = 1);
            try
              if F = 0 then
              begin
                M.Position := 0;
                Check(SameStreams(M, M2), Nm + ': saving the reloaded document again gives the same bytes');
              end
              else
              begin
                D3 := LoadNativeFromStream(M2);
                try
                  Ok := True;
                  for I := 0 to 2 do Ok := Ok and PlaneBytesEqual(ObjCmykPlane(D[I]), ObjCmykPlane(D3[I]));
                  Check(Ok, Nm + ': a second round trip keeps them too');
                finally
                  D3.Free;
                end;
              end;
            finally
              M2.Free;
            end;
            (* a changed layer saves no inks *)
            (* as a tool does: both the 8-bit and the 16-bit pixels *)
            D2[1].Raster.Pixels[0, 0] := MakePixel(1, 1, 1, 255);
            if D2.IsHiBit then
            begin
              ObjHi(D2[1]).PixelPtr(0, 0)^.R := 257;
              ObjHi(D2[1]).PixelPtr(0, 0)^.G := 257;
              ObjHi(D2[1]).PixelPtr(0, 0)^.B := 257;
            end;
            D2.Changed;
            M2 := SaveTo(D2, F = 1);
            try
              D3 := nil;
              if F = 1 then D3 := LoadNativeFromStream(M2) else D3 := LoadPsdFromStream(M2);
              try
                Check((ObjCmykPlane(D3[1]) = nil) and (ObjCmykPlane(D3[0]) <> nil) and (ObjCmykPlane(D3[2]) <> nil),
                  Nm + ': a changed layer is saved without inks, the others with');
              finally
                D3.Free;
              end;
            finally
              M2.Free;
            end;
          finally
            D2.Free;
          end;
        finally
          M.Free;
        end;
      finally
        D.Free;
      end;
    end;
end;

procedure Test16;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  H: TRaster16;
  P, Pt: TCmykPlane;
  X, Y, C, Bad, I: Integer;
  V, S: array[0..3] of Double;
  B8: array[0..3] of Byte;
  E: TPixel;
  Hp: PPixel16;
begin
  WriteLn('16 bits');
  SetLength(Sp, 2);
  Sp[0] := Spec('Back', 'norm', 0, 0, 8, 6, 255, 255, 7, 16);
  Sp[1] := Spec('Top', 'mul ', 0, 0, 8, 6, 128, 255, 8, 16);
  D := LoadBytes(MakeCmykPsd(Sp, 8, 6, 16));
  try
    Check(D.IsHiBit and (ObjCmykPlane(D[0]) <> nil) and (ObjCmykPlane(D[0]).Bits = 16), 'a 16-bit plane');
    H := TRaster16.Create(0, 0);
    try
      HiComposite(D, H);
      P := ObjCmykPlane(D[0]);
      Pt := ObjCmykPlane(D[1]);
      Bad := 0;
      for Y := 0 to 5 do
        for X := 0 to 7 do
        begin
          P.Sample(X, Y, V[0], V[1], V[2], V[3]);
          Pt.Sample(X, Y, S[0], S[1], S[2], S[3]);
          (* Multiply at opacity 128, kept at 16 bits, converted at 8 *)
          for C := 0 to 3 do
            B8[C] := Round(Round(Min(1, Max(0, V[C] + (V[C] * S[C] - V[C]) * (128 / 255))) * 65535) / 65535 * 255);
          E := clTransparentPx;
          CmykToBGRA(@B8[0], @E, 1, nil, True);
          Hp := H.PixelPtr(X, Y);
          if (Hp^.R <> E.R * 257) or (Hp^.G <> E.G * 257) or (Hp^.B <> E.B * 257) or (Hp^.A <> 65535) then
            Inc(Bad);
        end;
      Check(Bad = 0, Format('Multiply at 16 bits: the ICC colour of the 16-bit hand-mixed inks (%d off)', [Bad]));
      I := 0;
      for C := 0 to High(P.Data) do if P.Data[C] mod 257 <> 0 then Inc(I);
      Check(I > 0, 'the plane holds values between the 8-bit steps');
    finally
      H.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestThreads;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  R1, R2: TRaster;
  H1, H2: TRaster16;
  Bits, OldMin: Integer;
  P: TAdjustParams; (* hifx16 *)
begin
  WriteLn('threaded bands');
  OldMin := HiBandMinPixels;
  for Bits := 8 to 16 do
  begin
    if (Bits <> 8) and (Bits <> 16) then Continue;
    SetLength(Sp, 3);
    Sp[0] := Spec('Back', 'norm', 0, 0, 160, 120, 255, 255, 1, Bits);
    Sp[1] := Spec('Mid', 'mul ', 7, 5, 140, 100, 200, 255, 2, Bits);
    Sp[2] := Spec('Top', 'vLit', 20, 31, 120, 80, 255, 120, 3, Bits);
    D := LoadBytes(MakeCmykPsd(Sp, 160, 120, Bits));
    try
      D.AddObject(TAdjustmentObject.CreateAdjust('Inv', 160, 120, AdjustDefaults(akInvert))).Opacity := 140;
      HiBandMinPixels := 1;
      if Bits = 8 then
      begin
        HiParallelInstall(1);
        R1 := Comp(D);
        HiParallelInstall(4);
        R2 := Comp(D);
        try
          Check(MaxDiff(R1, R2) = 0, '8 bits: 4 threads give the same composite as one');
        finally
          R1.Free;
          R2.Free;
        end;
        (* ---- hifx16 ---- adjustments that go through RGB (their own
           tables, built before the bands) *)
        P := AdjustDefaults(akHueSat);
        P.Hue := 40;
        P.Saturation := -25;
        P.Lightness := 10;
        D.AddObject(TAdjustmentObject.CreateAdjust('HueSat', 160, 120, P)).Opacity := 200;
        P := AdjustDefaults(akCurves);
        SetLength(P.Curves.Points[tcMaster], 3);
        P.Curves.Points[tcMaster][0].X := 0;
        P.Curves.Points[tcMaster][0].Y := 0;
        P.Curves.Points[tcMaster][1].X := 90;
        P.Curves.Points[tcMaster][1].Y := 150;
        P.Curves.Points[tcMaster][2].X := 255;
        P.Curves.Points[tcMaster][2].Y := 255;
        D.AddObject(TAdjustmentObject.CreateAdjust('Curves', 160, 120, P));
        Check(CmykCompositeSupported(D) and not CmykAdjustmentsOnInks(D),
          '8 bits: Hue/Saturation and Curves go through RGB');
        HiParallelInstall(1);
        R1 := Comp(D);
        D.Changed;
        HiParallelInstall(4);
        R2 := Comp(D);
        try
          Check(MaxDiff(R1, R2) = 0, '8 bits, adjustments through RGB: 4 threads give the same composite as one');
        finally
          R1.Free;
          R2.Free;
        end;
        (* ---- end hifx16 ---- *)
      end
      else
      begin
        H1 := TRaster16.Create(0, 0);
        H2 := TRaster16.Create(0, 0);
        try
          HiParallelInstall(1);
          HiComposite(D, H1);
          HiParallelInstall(4);
          HiComposite(D, H2);
          Check((H1.Width = 160) and CompareMem(H1.PixelPtr(0, 0), H2.PixelPtr(0, 0), 160 * 120 * SizeOf(TPixel16)),
            '16 bits: 4 threads give the same composite as one');
        finally
          H1.Free;
          H2.Free;
        end;
      end;
    finally
      D.Free;
      HiParallelInstall(1);
      HiBandMinPixels := OldMin;
    end;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestImport;
  TestValidity;
  TestBlend;
  TestMaskFx;
  TestAdjust;
  TestNoInkCover;
  TestFallback;
  TestRoundTrips;
  Test16;
  TestThreads;
  WriteLn;
  WriteLn(Format('TestCmykPlane: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
