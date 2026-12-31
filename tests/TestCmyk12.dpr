program TestCmyk12;

(*
  FMXPaint - engine tests for CMYK fill layers drawn in inks
  (ImgCmykFill) and layer effects drawn on the inks (ImgCmykFx,
  ImgCmykComp), on CMYK PSDs made here (8 and 16 bits):
    - Classic gradients mix the stops' inks channel by channel, with the
      midpoint and smoothness bends;
    - a solid colour fill layer stored without pixels gets the
      descriptor's own inks (rounded as Photoshop rounds them), and the
      composite is those inks through the ICC transform;
    - a gradient fill layer without pixels: every pixel's four inks lie on
      the line between the stops' inks, ends included;
    - a drop shadow (Multiply), a colour overlay (Normal) and an outer
      glow (Screen) in CMYK colours, worked out here on the stored values
      and converted with the same transform;
    - threaded row bands give the same result as one band;
    - effects this does not draw (Darker / Lighter Color) leave the
      document to the general compositor.
  The match with Photoshop itself: TestPsdFidelity and the reference
  files of the report.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayersHi, ImgFile, ImgHiBit, ImgHiPar, ImgPsd,
  ImgPsdLayers, ImgPsdDesc, ImgCmyk, ImgWorkSpace, ImgCmykPlane, ImgCmykComp, ImgCmykFill, ImgCmykFx,
  ImgLayerFx;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('  FAIL ', Msg);
  end;
end;

{ ---------- a CMYK PSD made here ---------- }

type
  TInk = array[0..3] of Integer;
  TLayerSpec = record
    Name: string;
    L, T, W, H: Integer;
    Ink: TInk;                      (* every pixel *)
    BlendKey: string;
    Opacity: Byte;
    Extra: TBytes;                  (* tagged blocks *)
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

procedure WSample(S: TStream; V, Depth: Integer);
begin
  if Depth = 16 then W16(S, V) else W8(S, V);
end;

(* a tagged block '8BIM' Key: Pre (version words) then the descriptor *)
function Block(const Key: string; D: TPsdDesc; NPre: Integer; PreLast: Cardinal): TBytes;
var
  S: TMemoryStream;
  B: TBytes;
  I: Integer;
begin
  Result := nil;
  S := TMemoryStream.Create;
  try
    B := PsdWriteDescriptor(D);
    WStr(S, '8BIM');
    WStr(S, Key);
    W32(S, 4 * NPre + Length(B) + (Length(B) and 1));
    for I := 1 to NPre - 1 do W32(S, 0);
    W32(S, PreLast);
    S.WriteBuffer(B[0], Length(B));
    if Odd(Length(B)) then W8(S, 0);
    SetLength(Result, S.Size);
    S.Position := 0;
    S.ReadBuffer(Result[0], S.Size);
  finally
    S.Free;
  end;
end;

function MakeCmykPsd(const Specs: TLayerSpecs; DW, DH, Depth: Integer): TBytes;
var
  S, LI, Ex: TMemoryStream;
  I, J, C, N, Bpp, NLen, Pad, Mx: Integer;
begin
  Result := nil;
  S := TMemoryStream.Create;
  LI := TMemoryStream.Create;
  try
    if Depth = 16 then Bpp := 2 else Bpp := 1;
    if Depth = 16 then Mx := 65535 else Mx := 255;
    WStr(S, '8BPS');
    W16(S, 1);
    for I := 1 to 6 do W8(S, 0);
    W16(S, 4);
    W32(S, DH);
    W32(S, DW);
    W16(S, Depth);
    W16(S, 4);
    W32(S, 0);
    W32(S, 0);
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
          if Length(Extra) > 0 then Ex.WriteBuffer(Extra[0], Length(Extra));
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
        for J := 0 to N - 1 do WSample(LI, Mx, Depth);
        for C := 0 to 3 do
        begin
          W16(LI, 0);
          for J := 0 to N - 1 do WSample(LI, Ink[C], Depth);
        end;
      end;
    if LI.Size mod 2 <> 0 then W8(LI, 0);
    W32(S, LI.Size + 4 + 4);
    W32(S, LI.Size);
    S.CopyFrom(LI, 0);
    W32(S, 0);
    W16(S, 0);
    for C := 0 to 3 do
      for J := 0 to DW * DH - 1 do WSample(S, Mx, Depth);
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

function Layer(const Name, Key: string; L, T, W, H, C, M, Y, K, Depth: Integer): TLayerSpec;
var
  Mx: Integer;
begin
  if Depth = 16 then Mx := 65535 else Mx := 255;
  Result.Name := Name;
  Result.BlendKey := Key;
  Result.L := L;
  Result.T := T;
  Result.W := W;
  Result.H := H;
  Result.Opacity := 255;
  (* C, M, Y, K: ink in % *)
  Result.Ink[0] := Mx - Round(C / 100 * Mx);
  Result.Ink[1] := Mx - Round(M / 100 * Mx);
  Result.Ink[2] := Mx - Round(Y / 100 * Mx);
  Result.Ink[3] := Mx - Round(K / 100 * Mx);
  Result.Extra := nil;
end;

function Cmyc(D: TPsdDesc; const Key: string; C, M, Y, K: Double): TPsdDesc;
begin
  Result := D.SetObj(Key, 'CMYC');
  Result.SetDouble('Cyn ', C);
  Result.SetDouble('Mgnt', M);
  Result.SetDouble('Ylw ', Y);
  Result.SetDouble('Blck', K);
end;

{ ---------- expected values ---------- }

(* stored values 0..1 (1 = no ink) to RGB through the document's transform *)
function InkRgb(const S: array of Double): TPixel;
var
  B: array[0..3] of Byte;
  I: Integer;
begin
  for I := 0 to 3 do B[I] := Round(Min(1, Max(0, S[I])) * 255);
  Result := clTransparentPx;
  CmykToBGRA(@B[0], @Result, 1, nil, True);
  Result.A := 255;
end;

function Comp(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

function Diff(const A, B: TPixel): Integer;
begin
  Result := Max(Abs(A.R - B.R), Max(Abs(A.G - B.G), Abs(A.B - B.B)));
end;

{ ---------- tests ---------- }

procedure TestGradientMath;
var
  G: TFxGradient;
  Inks: TCmykInkArr;
  Ink: TCmykInk;
  C: Integer;
  Ok: Boolean;
begin
  WriteLn('Classic gradients on the inks');
  G := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  G.Smooth := 0;
  SetLength(Inks, 2);
  Inks[0][0] := 0.1; Inks[0][1] := 0.9; Inks[0][2] := 0.3; Inks[0][3] := 0.0;
  Inks[1][0] := 0.7; Inks[1][1] := 0.1; Inks[1][2] := 0.5; Inks[1][3] := 0.4;
  CmykGradientInkAt(G, Inks, 0.25, Ink);
  Ok := True;
  for C := 0 to 3 do
    if Abs(Ink[C] - (Inks[0][C] + 0.25 * (Inks[1][C] - Inks[0][C]))) > 1e-9 then Ok := False;
  Check(Ok, 'linear: a quarter of the way, every ink');
  CmykGradientInkAt(G, Inks, 0, Ink);
  Check(Abs(Ink[1] - 0.9) < 1e-9, 'the first stop');
  CmykGradientInkAt(G, Inks, 1, Ink);
  Check(Abs(Ink[3] - 0.4) < 1e-9, 'the last stop');
  (* a midpoint at 25 %: half of the mix there *)
  G.Stops[1].Mid := 25;
  CmykGradientInkAt(G, Inks, 0.25, Ink);
  Check(Abs(Ink[0] - (0.1 + 0.5 * 0.6)) < 1e-9, 'midpoint 25 %: half-way at a quarter');
  G.Stops[1].Mid := 50;
  (* smoothness 100 %: the bend (1 - k) u + k u^2 (3 - 2 u), k = 0.5 *)
  G.Smooth := 100;
  CmykGradientInkAt(G, Inks, 0.25, Ink);
  Check(Abs(Ink[2] - (0.3 + (0.5 * 0.25 + 0.5 * 0.0625 * 2.5) * 0.2)) < 1e-9, 'smoothness 100 %');
end;

procedure TestSolidFill(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  Desc: TPsdDesc;
  P: TCmykPlane;
  R: TRaster;
  Mx: Integer;
  Tag: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a solid colour fill layer without pixels' + Tag);
  if Depth = 16 then Mx := 65535 else Mx := 255;
  SetLength(Sp, 2);
  Sp[0] := Layer('Back', 'norm', 0, 0, 8, 6, 0, 0, 0, 0, Depth);
  Sp[1] := Layer('Fill', 'norm', 0, 0, 0, 0, 0, 0, 0, 0, Depth);
  Desc := NewPsdObject('null');
  try
    Cmyc(Desc, 'Clr ', 80, 30, 10, 5);
    Sp[1].Extra := Block('SoCo', Desc, 1, 16);
  finally
    Desc.Free;
  end;
  D := LoadBytes(MakeCmykPsd(Sp, 8, 6, Depth));
  R := nil;
  try
    Check(Pos('without pixels', PsdLastReasons) = 0, 'drawn' + Tag + ': ' + PsdLastReasons);
    P := ObjCmykPlane(D[1]);
    Check(P <> nil, 'the fill has inks' + Tag);
    if P = nil then Exit;
    Check((P.Width = 8) and (P.Height = 6), 'over the canvas' + Tag);
    (* the ink rounded to even: 30 % of 255 = 76.5 -> 76 *)
    Check((P.Data[0] = Mx - Round(0.8 * Mx)) and (P.Data[1] = Mx - Round(0.3 * Mx)) and
      (P.Data[2] = Mx - Round(0.1 * Mx)) and (P.Data[3] = Mx - Round(0.05 * Mx)), 'the descriptor''s inks' + Tag);
    if Depth = 8 then
      Check((P.Data[1] = 179) and (P.Data[2] = 229), 'rounded as Photoshop (179, 229)');
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    R := Comp(D);
    Check(Diff(R[3, 2], InkRgb([P.Data[0] / Mx, P.Data[1] / Mx, P.Data[2] / Mx, P.Data[3] / Mx])) <= 1,
      'the composite: the inks through the transform' + Tag);
    Check(Diff(D[1].Raster[3, 2], R[3, 2]) <= 1, 'the layer''s RGB pixels from the same inks' + Tag);
  finally
    R.Free;
    D.Free;
  end;
end;

procedure TestGradientFill(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  Desc, G, L, S: TPsdDesc;
  P: TCmykPlane;
  X, Y, C, Mx, I: Integer;
  A, B: array[0..3] of Double;
  U, UC, Worst: Double;
  Tag: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a gradient fill layer without pixels' + Tag);
  if Depth = 16 then Mx := 65535 else Mx := 255;
  SetLength(Sp, 2);
  Sp[0] := Layer('Back', 'norm', 0, 0, 20, 4, 0, 0, 0, 0, Depth);
  Sp[1] := Layer('Grad', 'norm', 0, 0, 0, 0, 0, 0, 0, 0, Depth);
  Desc := NewPsdObject('null');
  try
    Desc.SetEnum('gradientsInterpolationMethod', 'gradientInterpolationMethodType', 'Gcls');
    Desc.SetUnit('Angl', '#Ang', 0);
    Desc.SetEnum('Type', 'GrdT', 'Lnr ');
    G := Desc.SetObj('Grad', 'Grdn');
    G.SetEnum('GrdF', 'GrdF', 'CstS');
    G.SetDouble('Intr', 4096);
    L := G.SetList('Clrs');
    S := NewPsdListObject('Clrt');
    L.Add(S);
    Cmyc(S, 'Clr ', 15, 85, 30, 10);
    S.SetEnum('Type', 'Clry', 'UsrS');
    S.SetLong('Lctn', 0);
    S.SetLong('Mdpn', 50);
    S := NewPsdListObject('Clrt');
    L.Add(S);
    Cmyc(S, 'Clr ', 80, 5, 60, 35);
    S.SetEnum('Type', 'Clry', 'UsrS');
    S.SetLong('Lctn', 4096);
    S.SetLong('Mdpn', 50);
    Sp[1].Extra := Block('GdFl', Desc, 1, 16);
  finally
    Desc.Free;
  end;
  A[0] := 0.15; A[1] := 0.85; A[2] := 0.30; A[3] := 0.10;
  B[0] := 0.80; B[1] := 0.05; B[2] := 0.60; B[3] := 0.35;
  D := LoadBytes(MakeCmykPsd(Sp, 20, 4, Depth));
  try
    Check(Pos('without pixels', PsdLastReasons) = 0, 'drawn' + Tag);
    P := ObjCmykPlane(D[1]);
    Check(P <> nil, 'the fill has inks' + Tag);
    if P = nil then Exit;
    Worst := 0;
    for Y := 0 to P.Height - 1 do
      for X := 0 to P.Width - 1 do
      begin
        I := (Y * P.Width + X) * 4;
        (* the share of the way from the cyan ink *)
        U := ((1 - P.Data[I] / Mx) - A[0]) / (B[0] - A[0]);
        for C := 1 to 3 do
        begin
          UC := A[C] + U * (B[C] - A[C]);
          Worst := Max(Worst, Abs((1 - P.Data[I + C] / Mx) - UC));
        end;
      end;
    Check(Worst <= 1.5 / 255, Format('every pixel on the line between the stops'' inks%s (%.4f)', [Tag, Worst]));
    Check(Abs((1 - P.Data[0] / Mx) - A[0]) < 0.05, 'the left end near the first stop' + Tag);
    I := (P.Width - 1) * 4;
    Check(Abs((1 - P.Data[I] / Mx) - B[0]) < 0.05, 'the right end near the last stop' + Tag);
  finally
    D.Free;
  end;
end;

(* a 12 x 10 document, white, with a 4 x 3 layer at (2, 1) of inks
   C 10 M 70 Y 20 K 0 and the effect Fx (lfx2 descriptor) *)
function FxDoc(Depth: Integer; Fx: TPsdDesc): TImgDocument;
var
  Sp: TLayerSpecs;
begin
  SetLength(Sp, 2);
  Sp[0] := Layer('Back', 'norm', 0, 0, 12, 10, 0, 0, 0, 0, Depth);
  Sp[1] := Layer('Top', 'norm', 2, 1, 4, 3, 10, 70, 20, 0, Depth);
  Sp[1].Extra := Block('lfx2', Fx, 2, 16);
  Result := LoadBytes(MakeCmykPsd(Sp, 12, 10, Depth));
end;

function NewFx: TPsdDesc;
begin
  Result := NewPsdObject('null');
  Result.SetUnit('Scl ', '#Prc', 100);
  Result.SetBool('masterFXSwitch', True);
end;

function NewEffect(Fx: TPsdDesc; const Key, Mode: string; Opacity: Double): TPsdDesc;
begin
  Result := Fx.SetObj(Key, Key);
  Result.SetBool('enab', True);
  Result.SetEnum('Md  ', 'BlnM', Mode);
  Result.SetUnit('Opct', '#Prc', Opacity);
end;

function Stored(Pct: Double): Double;
begin
  Result := 1 - Pct / 100;
end;

procedure TestEffects(Depth: Integer);
var
  Fx, E: TPsdDesc;
  D: TImgDocument;
  R: TRaster;
  S: array[0..3] of Double;
  Sh, Lay: array[0..3] of Double;
  C: Integer;
  Tag: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('layer effects on the inks' + Tag);
  Lay[0] := Stored(10); Lay[1] := Stored(70); Lay[2] := Stored(20); Lay[3] := Stored(0);
  (* a hard drop shadow, 3 pixels down, Multiply 50 % *)
  Fx := NewFx;
  try
    E := NewEffect(Fx, 'DrSh', 'Mltp', 50);
    Cmyc(E, 'Clr ', 20, 30, 40, 50);
    E.SetBool('uglg', False);
    E.SetUnit('lagl', '#Ang', 90);
    E.SetUnit('Dstn', '#Pxl', 3);
    E.SetUnit('Ckmt', '#Pxl', 0);
    E.SetUnit('blur', '#Pxl', 0);
    D := FxDoc(Depth, Fx);
  finally
    Fx.Free;
  end;
  R := nil;
  try
    Check(LayerFxActive(D[1]), 'the shadow is read' + Tag);
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    R := Comp(D);
    (* Multiply on white leaves the shadow's own value, half of it *)
    Sh[0] := Stored(20); Sh[1] := Stored(30); Sh[2] := Stored(40); Sh[3] := Stored(50);
    for C := 0 to 3 do S[C] := 1 + 0.5 * (Sh[C] - 1);
    Check(Diff(R[3, 5], InkRgb(S)) <= 1, Format('the shadow alone%s: %d,%d,%d', [Tag, R[3, 5].R, R[3, 5].G, R[3, 5].B]));
    Check(Diff(R[3, 2], InkRgb(Lay)) <= 1, 'the layer over its shadow' + Tag);
    Check(Diff(R[10, 8], InkRgb([1, 1, 1, 1])) <= 1, 'white elsewhere' + Tag);
  finally
    R.Free;
    D.Free;
  end;
  (* a colour overlay, Normal 100 % *)
  Fx := NewFx;
  try
    E := NewEffect(Fx, 'SoFi', 'Nrml', 100);
    Cmyc(E, 'Clr ', 0, 40, 90, 15);
    D := FxDoc(Depth, Fx);
  finally
    Fx.Free;
  end;
  R := nil;
  try
    Check(CmykCompositeSupported(D), 'an overlay: composited from the inks' + Tag);
    R := Comp(D);
    S[0] := Stored(0); S[1] := Stored(40); S[2] := Stored(90); S[3] := Stored(15);
    Check(Diff(R[3, 2], InkRgb(S)) <= 1, 'the overlay''s own inks' + Tag);
  finally
    R.Free;
    D.Free;
  end;
  (* an overlay in Multiply at 60 %: per stored channel *)
  Fx := NewFx;
  try
    E := NewEffect(Fx, 'SoFi', 'Mltp', 60);
    Cmyc(E, 'Clr ', 50, 0, 25, 30);
    D := FxDoc(Depth, Fx);
  finally
    Fx.Free;
  end;
  R := nil;
  try
    R := Comp(D);
    Sh[0] := Stored(50); Sh[1] := Stored(0); Sh[2] := Stored(25); Sh[3] := Stored(30);
    for C := 0 to 3 do S[C] := Lay[C] + 0.6 * (Lay[C] * Sh[C] - Lay[C]);
    Check(Diff(R[3, 2], InkRgb(S)) <= 1, 'an overlay in Multiply, each ink' + Tag);
  finally
    R.Free;
    D.Free;
  end;
  (* an outer glow in Screen: stored 1 - (1 - b)(1 - s), where it is solid *)
  Fx := NewFx;
  try
    E := NewEffect(Fx, 'OrGl', 'Scrn', 100);
    Cmyc(E, 'Clr ', 0, 0, 0, 100);
    E.SetUnit('blur', '#Pxl', 2);
    E.SetUnit('Ckmt', '#Pxl', 100);
    E.SetEnum('GlwT', 'BETE', 'PrBL');
    D := FxDoc(Depth, Fx);
  finally
    Fx.Free;
  end;
  R := nil;
  try
    Check(CmykCompositeSupported(D), 'a glow: composited from the inks' + Tag);
    R := Comp(D);
    (* Screen of black (K 100) on white: white *)
    Check(Diff(R[1, 2], InkRgb([1, 1, 1, 1])) <= 1, 'Screen of black ink on white: white' + Tag);
    Check(Diff(R[3, 2], InkRgb(Lay)) <= 1, 'the layer unchanged' + Tag);
  finally
    R.Free;
    D.Free;
  end;
end;

procedure TestThreadsAndFallback(Depth: Integer);
var
  Fx, E: TPsdDesc;
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
  Same: Boolean;
  I: Integer;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('row bands and fallback' + Tag);
  Fx := NewFx;
  try
    E := NewEffect(Fx, 'DrSh', 'Mltp', 75);
    Cmyc(E, 'Clr ', 75, 68, 67, 90);
    E.SetUnit('Dstn', '#Pxl', 2);
    E.SetUnit('blur', '#Pxl', 3);
    E := NewEffect(Fx, 'IrSh', 'Mltp', 75);
    Cmyc(E, 'Clr ', 0, 100, 0, 0);
    E.SetUnit('Dstn', '#Pxl', 1);
    E.SetUnit('blur', '#Pxl', 2);
    E := NewEffect(Fx, 'FrFX', 'Nrml', 100);
    Cmyc(E, 'Clr ', 100, 0, 0, 0);
    E.SetUnit('Sz  ', '#Pxl', 1);
    E.SetEnum('Styl', 'FStl', 'OutF');
    D := FxDoc(Depth, Fx);
  finally
    Fx.Free;
  end;
  A := TRaster.Create(0, 0);
  B := TRaster.Create(0, 0);
  try
    HiBandMinPixels := 1;
    HiParallelInstall(1);
    A.SetSize(D.Width, D.Height);
    D.Changed;
    D.Composite(A, False);
    HiParallelInstall(4);
    B.SetSize(D.Width, D.Height);
    D.Changed;
    D.Composite(B, False);
    HiParallelInstall(1);
    Same := True;
    for I := 0 to D.Width * D.Height - 1 do
      if (A.Data[I].R <> B.Data[I].R) or (A.Data[I].G <> B.Data[I].G) or (A.Data[I].B <> B.Data[I].B) or
        (A.Data[I].A <> B.Data[I].A) then Same := False;
    Check(CmykCompositeSupported(D), 'shadow, inner shadow, stroke: composited from the inks' + Tag);
    Check(Same, 'four bands as one' + Tag);
    (* ---- cmyk13 ---- Hue is drawn on the inks now; Darker Color is not *)
    ObjFx(D[1])[0].Mode := bmDarkerColor;
    D.Changed;
    Check(not CmykCompositeSupported(D), 'an effect in Darker Color: the general compositor' + Tag);
    (* ---- end cmyk13 ---- *)
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestGradientMath;
    TestSolidFill(8);
    TestSolidFill(16);
    TestGradientFill(8);
    TestGradientFill(16);
    TestEffects(8);
    TestEffects(16);
    TestThreadsAndFallback(8);
    TestThreadsAndFallback(16);
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestCmyk12: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
