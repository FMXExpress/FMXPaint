program TestLab14;

(*
  FMXPaint - engine tests for layer effects, knockouts and adjustments of a
  Lab document drawn in Lab (lab14: ImgLabFx, the Lab paths of ImgLayers /
  ImgLayersHi, ImgLabAdj), at 8 and 16 bits:
    - effect colours given in Lab (descriptor 'LbCl' colours) keep their
      L, a, b, also outside sRGB (colour overlay, stroke, on a layer, a
      group and a clipping base);
    - Multiply / Screen effects act on L by their formula and on a, b as
      Overlay (Photoshop's Lab rule for layers, ImgWorkSpace): a black
      Multiply drop shadow darkens L and keeps the backdrop's chroma;
    - knockouts (shallow, deep) show the backdrop's own Lab values;
    - banded and whole renders agree;
    - adjustments: Levels / Curves leave the composite record out (Patchy's
      MIT docs), Threshold compares L, Brightness / Contrast on L only
      with its Lab flag, Gradient Map takes L as its input.
  Expected values come from the Lab encodings and the blend formulas, not
  from the compositor. No Photoshop-made Lab file with layer effects or
  knockouts was found to compare with: these check the model, not
  Photoshop.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayersHi, ImgFile, ImgHiBit, ImgPsd,
  ImgPsdLayers, ImgWorkSpace, ImgLabStore, ImgLabPlane, ImgLayerFx, ImgPsdDesc, ImgBlendOpts,
  ImgLabFx, ImgTone, ImgAdjust, ImgAdjustPs, ImgWorkSpaceAdj, ImgGradMap,
  ImgVecFill, ImgLabFillX, ImgNoiseGrad;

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

{ ---------- layer effects ---------- }

procedure TestOverlay(Bits: Integer);
var
  D: TImgDocument;
  E: TLayerEffect;
  C: TCodes;
  P: TPixel;
  T: string;
  Tol: Integer;
begin
  T := Format(' (%d bits)', [Bits]);
  if Bits = 16 then Tol := 1 else Tol := 0;
  D := BaseDoc(Bits);
  try
    E := NewFx(D[1], fxColorOverlay, bmNormal);
    E.Color := MakePixel(0, 100, 200);
    D.Changed;
    P := LabCodesOf(E.Color);
    LabAt(D, 20, 20, C);
    Check(Near(C, P.R, P.G, P.B, 1), 'colour overlay (RGB colour): its Lab ' + CodesTxt(C) + T);
    (* a Lab colour outside sRGB *)
    SetLabColor(E, 60, -90, 80);
    D.Changed;
    LabAt(D, 20, 20, C);
    Check(Near(C, 153, 38, 208, Tol), 'colour overlay in Lab outside sRGB keeps L 60 a -90 b 80: ' + CodesTxt(C) + T);
    (* Multiply: L multiplied, a and b as Overlay *)
    E.Mode := bmMultiply;
    SetLabColor(E, 50, 50, -50);
    D.Changed;
    LabAt(D, 20, 20, C);
    Check(Near(C, Round(Mul(200, 128)), Round(Ovl(128, 178)), Round(Ovl(128, 78)), 1),
      Format('Multiply overlay: L %d (multiply), a %d b %d (as Overlay): ', [Round(Mul(200, 128)),
      Round(Ovl(128, 178)), Round(Ovl(128, 78))]) + CodesTxt(C) + T);
    E.Mode := bmScreen;
    D.Changed;
    LabAt(D, 20, 20, C);
    Check(Near(C, Round(255 - (255 - 200) * (255 - 128) / 255), Round(Ovl(128, 178)), Round(Ovl(128, 78)), 1),
      'Screen overlay: L screened, a b as Overlay: ' + CodesTxt(C) + T);
    E.Mode := bmOverlay;
    E.Opacity := 50;
    D.Changed;
    LabAt(D, 20, 20, C);
    Check(Near(C, Round((200 + Ovl(200, 128)) / 2), Round((128 + Ovl(128, 178)) / 2), Round((128 + Ovl(128, 78)) / 2), 1),
      'Overlay at 50 %: each channel half way: ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render' + T);
  finally
    D.Free;
  end;
end;

procedure TestShadowStroke(Bits: Integer);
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
    (* a hard black Multiply shadow around the square *)
    E := NewFx(D[1], fxDropShadow, bmMultiply);
    E.Color := MakePixel(0, 0, 0);
    E.Distance := 0;
    E.Size := 4;
    E.Spread := 100;
    E.UseGlobal := False;
    D.Changed;
    LabAt(D, 10, 20, C);
    Check(Near(C, 0, Round(Ovl(228, 128)), Round(Ovl(28, 128)), 1),
      'black Multiply drop shadow: L 0, the backdrop''s a and b kept (Overlay with 0): ' + CodesTxt(C) + T);
    LabAt(D, 2, 2, C);
    Check(Near(C, 128, 228, 28, Tol), 'outside the shadow: the backdrop''s own Lab ' + CodesTxt(C) + T);
    LabAt(D, 20, 20, C);
    Check(Near(C, 200, 128, 128, Tol), 'the layer itself unchanged ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render (two passes)' + T);
    EnsureObjFx(D[1]).Clear;
    (* an outside stroke in a Lab colour outside sRGB *)
    E := NewFx(D[1], fxStroke, bmNormal);
    E.Size := 3;
    E.Position := 0;
    E.FillType := 0;
    SetLabColor(E, 80, -80, 90);
    D.Changed;
    LabAt(D, 10, 20, C);
    Check(Near(C, 204, 48, 218, Tol), 'outside stroke keeps L 80 a -80 b 90: ' + CodesTxt(C) + T);
    LabAt(D, 20, 20, C);
    Check(Near(C, 200, 128, 128, Tol), 'inside the stroke: the layer ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
end;

(* effects on a group and on a clipping base *)
procedure TestGroupClip(Bits: Integer);
var
  D: TImgDocument;
  G: TImgObject;
  E: TLayerEffect;
  C: TCodes;
  L: TLayerSpecs;
  T: string;
  Tol: Integer;
begin
  T := Format(' (%d bits)', [Bits]);
  if Bits = 16 then Tol := 1 else Tol := 0;
  D := BaseDoc(Bits);
  try
    GroupRange(D, 1, 1, 'G');
    G := D[2];
    G.BlendMode := bmPassThrough;
    E := NewFx(G, fxStroke, bmNormal);
    E.Size := 3;
    E.Position := 0;
    SetLabColor(E, 80, -80, 90);
    D.Changed;
    LabAt(D, 10, 20, C);
    Check(Near(C, 204, 48, 218, Tol), 'a group''s outside stroke in Lab: ' + CodesTxt(C) + T);
    LabAt(D, 20, 20, C);
    Check(Near(C, 200, 128, 128, Tol), 'the group''s layer inside ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render (group)' + T);
  finally
    D.Free;
  end;
  (* a clipping base with a stroke and a layer clipped to it *)
  SetLength(L, 3);
  L[0] := Spec(0, 0, 40, 40, 128, 228, 28, 255);
  L[1] := Spec(12, 12, 28, 28, 200, 128, 128, 255);
  L[2] := Spec(0, 0, 40, 40, 60, 170, 100, 255);
  D := LoadBytes(MakeLabPsd(40, 40, Bits, L));
  try
    D[2].Clipped := True;
    E := NewFx(D[1], fxStroke, bmNormal);
    E.Size := 3;
    E.Position := 0;
    SetLabColor(E, 80, -80, 90);
    E := NewFx(D[1], fxInnerShadow, bmMultiply);
    E.Color := MakePixel(0, 0, 0);
    E.Distance := 0;
    E.Size := 2;
    E.Spread := 100;
    E.UseGlobal := False;
    D.Changed;
    LabAt(D, 10, 20, C);
    Check(Near(C, 204, 48, 218, Tol), 'a clipping base''s stroke around the clipping group: ' + CodesTxt(C) + T);
    LabAt(D, 20, 20, C);
    Check(Near(C, 60, 170, 100, Tol), 'the clipped layer inside ' + CodesTxt(C) + T);
    LabAt(D, 12, 20, C);
    Check(Near(C, 0, Round(Ovl(170, 128)), Round(Ovl(100, 128)), 1),
      'the base''s inner shadow (Multiply) on the clipped colour: L 0, a b kept: ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render (clipping base)' + T);
  finally
    D.Free;
  end;
end;

(* a mode Lab effects do not draw: the RGB copy as before *)
procedure TestFallback(Bits: Integer);
var
  D: TImgDocument;
  E: TLayerEffect;
  C: TCodes;
  T: string;
begin
  T := Format(' (%d bits)', [Bits]);
  D := BaseDoc(Bits);
  try
    E := NewFx(D[1], fxColorOverlay, bmHue); (* lab15: Color is drawn in Lab now *)
    E.Color := MakePixel(255, 0, 0);
    Check(not LabFxSupported(D[1]), 'an effect in Hue mode is not drawn in Lab' + T);
    D.Changed;
    LabAt(D, 20, 20, C);
    Check(Near(C, 200, 128, 128, 1), 'it is still drawn (on the RGB copy): a grey keeps no hue ' + CodesTxt(C) + T); (* lab15 *)
  finally
    D.Free;
  end;
end;

{ ---------- knockouts ---------- }

procedure TestKnockout(Bits: Integer);
var
  D: TImgDocument;
  G: TImgObject;
  L: TLayerSpecs;
  C: TCodes;
  T: string;
  Tol, Mode: Integer;
  Fx: TLayerFx;
begin
  T := Format(' (%d bits)', [Bits]);
  if Bits = 16 then Tol := 1 else Tol := 0;
  for Mode := 1 to 2 do
  begin
    SetLength(L, 3);
    L[0] := Spec(0, 0, 40, 40, 128, 228, 28, 255);
    L[1] := Spec(0, 0, 40, 40, 60, 128, 128, 255);
    L[2] := Spec(12, 12, 28, 28, 200, 100, 150, 255);
    D := LoadBytes(MakeLabPsd(40, 40, Bits, L));
    try
      D[0].Name := 'Background';
      GroupRange(D, 1, 2, 'G');
      G := D[3];
      if Mode = 1 then G.BlendMode := bmPassThrough else G.BlendMode := bmNormal;
      Fx := EnsureObjFx(D[2]);
      Fx.FillOpacity := 0;
      Fx.Knockout := Mode;
      D.Changed;
      Check(LabStoreFor(D), 'a document with a knockout composites in Lab' + T);
      LabAt(D, 20, 20, C);
      if Mode = 1 then
        Check(Near(C, 128, 228, 28, Tol), 'shallow knockout in a Pass Through group shows the backdrop''s Lab: ' + CodesTxt(C) + T)
      else
        Check(Near(C, 128, 228, 28, Tol), 'deep knockout shows the Background''s Lab: ' + CodesTxt(C) + T);
      LabAt(D, 5, 5, C);
      Check(Near(C, 60, 128, 128, Tol), 'beside it the group''s layer ' + CodesTxt(C) + T);
      (* half fill: half way to the layer's own colour *)
      Fx.FillOpacity := 128;
      D.Changed;
      LabAt(D, 20, 20, C);
      Check(Near(C, Round(128 + (200 - 128) * 128 / 255), Round(228 + (100 - 228) * 128 / 255),
        Round(28 + (150 - 28) * 128 / 255), 1), 'knockout at fill 50 %: mixed in Lab ' + CodesTxt(C) + T);
      Check(BandsAgree(D), 'banded render = whole Lab render (knockout)' + T);
    finally
      D.Free;
    end;
  end;
end;

{ ---------- adjustments ---------- }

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

function BritData(B, C: Integer; Lab: Boolean): TBytes;
begin
  Result := nil;
  SetLength(Result, 8);
  FillChar(Result[0], 8, 0);
  Result[0] := (B shr 8) and $FF;
  Result[1] := B and $FF;
  Result[2] := (C shr 8) and $FF;
  Result[3] := C and $FF;
  Result[5] := 127;
  if Lab then Result[6] := 1;
end;

(* Levels: the composite record (slot 0) outputs 0..100, a* (slot 2)
   outputs 0..200, the others identity *)
function LevelsData: TBytes;
var
  I, Q: Integer;
  D: TBytes;
begin
  SetLength(D, 2 + 29 * 10);
  FillChar(D[0], Length(D), 0);
  D[1] := 2;
  Q := 2;
  for I := 0 to 28 do
  begin
    D[Q + 3] := 255;               (* input 0..255 *)
    if I = 0 then D[Q + 7] := 100  (* output 0..100 *)
    else if I = 2 then D[Q + 7] := 200
    else D[Q + 7] := 255;
    D[Q + 9] := 100;               (* gamma 1.00 *)
    Inc(Q, 10);
  end;
  Result := D;
end;

procedure PutW(var B: TBytes; P, V: Integer);
begin
  B[P] := (V shr 8) and $FF;
  B[P + 1] := V and $FF;
end;

procedure TestAdjust(Bits: Integer);
var
  D: TImgDocument;
  P: TAdjustParams;
  C: TCodes;
  T: string;
  Lut: TToneLut;
  X, X2: TGradMapX;
  Rev, Ex: Boolean;
  B: TBytes;
  Q: Integer;
begin
  T := Format(' (%d bits)', [Bits]);
  (* Levels: slot 0 left out *)
  P := AdjustDefaults(akLevels);
  D := AdjDoc(Bits, 200, 160, 90, P, 'levl', LevelsData);
  try
    LabAt(D, 3, 3, C);
    Check(Near(C, 200, Round(160 * 200 / 255), 90, 1),
      'Levels in Lab: L* and b* untouched, a* by its own record, the composite record left out: ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  (* Threshold on L* *)
  P := AdjustDefaults(akThreshold);
  P.Threshold := 129;
  D := AdjDoc(Bits, 128, 200, 40, P, '', nil);
  try
    LabAt(D, 3, 3, C);
    Check(Near(C, 0, 128, 128, 0), 'Threshold 129 on L code 128: black, neutral a* b* ' + CodesTxt(C) + T);
    P.Threshold := 128;
    TAdjustmentObject(D[1]).Params := P;
    D.Changed;
    LabAt(D, 3, 3, C);
    Check(Near(C, 255, 128, 128, 0), 'Threshold 128 on L code 128: white ' + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  (* Brightness/Contrast: the Lab flag *)
  P := AdjustDefaults(akBrightContrast);
  P.Brightness := 40;
  P.Contrast := 20;
  P.BcModern := False;
  PsBCLut(40, 20, False, Lut);
  D := AdjDoc(Bits, 120, 180, 60, P, 'brit', BritData(40, 20, True));
  try
    LabAt(D, 3, 3, C);
    Check(Near(C, Lut[120], 180, 60, 1), Format('Brightness/Contrast with its Lab flag: L* only (%d 180 60): ', [Lut[120]]) + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  D := AdjDoc(Bits, 120, 180, 60, P, 'brit', BritData(40, 20, False));
  try
    LabAt(D, 3, 3, C);
    Check(Near(C, Lut[120], Lut[180], Lut[60], 1), Format('without it: the curve on all three (%d %d %d): ', [Lut[120], Lut[180], Lut[60]]) + CodesTxt(C) + T);
  finally
    D.Free;
  end;
  (* Gradient Map: input L*, Lab stops per channel *)
  X := GmTwoStops(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  X.Smooth := 0;
  B := GmPsdWrite(X, False);
  (* the two stops' colours as Photoshop's Lab words (space 7) *)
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
  Check(GmPsdRead(B, 0, Length(B), X2, Rev, Ex) and (X2.Stops[0].PsdSpace = 7), 'a gradient of Lab stops');
  P := AdjustDefaults(akGradientMap);
  P.GradX := X2;
  P.GradStart := GmFirstColor(X2);
  P.GradEnd := GmLastColor(X2);
  P.GradReverse := False;
  (* the RGB colour of L code 64 is a grey of its own; the ramp's input is
     L* 25.1: L 25.1, a* 80 - 160 * 0.251, b* the opposite *)
  D := AdjDoc(Bits, 64, 200, 40, P, '', nil);
  try
    LabAt(D, 3, 3, C);
    Check(Near(C, 64, Round(128 + 80 - 160 * 64 / 255), Round(128 - 80 + 160 * 64 / 255), Bits div 16),
      'Gradient Map in Lab: L* in, the Lab stops interpolated per channel: ' + CodesTxt(C) + T);
    X2.Method := GmMethodPerceptual;
    P.GradX := X2;
    TAdjustmentObject(D[1]).Params := P;
    D.Changed;
    Check(LabAdjustNew(D, D[1]) <> nil, 'a Perceptual Gradient Map is drawn in Lab (lab15)' + T);
  finally
    D.Free;
  end;
end;

{ ---------- fill layers (ImgLabFillX) ---------- }

(* D[1] drawn again from Fill as a fill layer (it then covers the canvas),
   its Lab given by ImgLabFillX (no PSD blocks: the colours' own Lab) *)
function FillSquare(D: TImgDocument; Fill: TLayerEffect): Boolean;
var
  O: TImgObject;
  Cv: TIntRect;
begin
  O := D[1];
  Cv := IntRect(0, 0, D.Width, D.Height);
  RenderVecFill(O, nil, O.Left, O.Top, Fill, nil, nil, 0, Cv, O.DocRect, 0, 0, D.BitDepth = 16, False);
  Result := LabFillPlaneAll(O, nil, O.Left, O.Top, Fill, nil, nil, 0, Cv, O.DocRect, 0, 0,
    D.BitDepth = 16, nil);
  D.Changed;
end;

procedure TestFills(Bits: Integer);
var
  D: TImgDocument;
  Own: TImgObject;
  E: TLayerEffect;
  C: TCodes;
  P1, P2: TPixel;
  T: string;
  I: Integer;
  Pat: TRaster;
begin
  T := Format(' (%d bits)', [Bits]);
  Own := TImgObject.Create('fx', 1, 1);
  D := BaseDoc(Bits);
  try
    P1 := LabCodesOf(MakePixel(230, 30, 20));
    P2 := LabCodesOf(MakePixel(20, 60, 230));
    (* Stripes: each stop's colour from its location on *)
    E := EnsureObjFx(Own).AddNew(fxGradientOverlay);
    E.Gradient := FxGradientDefault(MakePixel(230, 30, 20), MakePixel(20, 60, 230));
    E.Gradient.Stops[1].Loc := 2048;
    E.Method := 'GIMs';
    E.Angle := 0;
    Check(FillSquare(D, E), 'a Stripes gradient fill drawn in Lab' + T);
    LabAt(D, 13, 20, C);
    Check(Near(C, P1.R, P1.G, P1.B, 1), 'Stripes: the first stop''s Lab ' + CodesTxt(C) + T);
    LabAt(D, 26, 20, C);
    Check(Near(C, P2.R, P2.G, P2.B, 1), 'Stripes: the second stop''s Lab from its place on ' + CodesTxt(C) + T);
    (* Perceptual: the ends are the stops' own Lab *)
    E.Gradient.Stops[1].Loc := 4096;
    E.Method := 'Perc';
    Check(FillSquare(D, E), 'a Perceptual gradient fill drawn in Lab' + T);
    LabAt(D, 0, 20, C);
    Check(Near(C, P1.R, P1.G, P1.B, 3), 'Perceptual: its start at the first stop''s Lab ' + CodesTxt(C) + T);
    LabAt(D, 39, 20, C);
    Check(Near(C, P2.R, P2.G, P2.B, 3), 'Perceptual: its end at the last stop''s Lab ' + CodesTxt(C) + T);
    (* noise, Lab model, one fixed colour outside sRGB: L 60, a +101, b -103 *)
    E.Gradient.Noise := True;
    E.Gradient.NModel := NoiseModelLab;
    E.Gradient.NSeed := 7;
    E.Gradient.NRough := 0.5;
    E.Gradient.NRestrict := False;
    E.Gradient.NTransp := False;
    for I := 0 to 3 do
    begin
      E.Gradient.NMin[I] := 0;
      E.Gradient.NMax[I] := 1;
    end;
    E.Gradient.NMin[0] := 0.6;
    E.Gradient.NMax[0] := 0.6;
    E.Gradient.NMin[1] := 0.9;
    E.Gradient.NMax[1] := 0.9;
    E.Gradient.NMin[2] := 0.1;
    E.Gradient.NMax[2] := 0.1;
    Check(FillSquare(D, E), 'a noise gradient fill drawn in Lab' + T);
    LabAt(D, 20, 20, C);
    Check(Near(C, 153, 229, 25, 1), 'noise in the Lab model: its channels as Lab, outside sRGB ' + CodesTxt(C) + T);
    (* noise, RGB model: read as Adobe RGB (1998): (204, 102, 51) is L 59.6 a 49.1 b 56.6 *)
    E.Gradient.NModel := NoiseModelRGB;
    E.Gradient.NMin[0] := 0.8;
    E.Gradient.NMax[0] := 0.8;
    E.Gradient.NMin[1] := 0.4;
    E.Gradient.NMax[1] := 0.4;
    E.Gradient.NMin[2] := 0.2;
    E.Gradient.NMax[2] := 0.2;
    Check(FillSquare(D, E), 'an RGB noise gradient fill drawn in Lab' + T);
    LabAt(D, 20, 20, C);
    Check(Near(C, 152, 177, 185, 1), 'noise in the RGB model through Adobe RGB ' + CodesTxt(C) + T);
    (* a pattern: its pixels' Lab *)
    E := EnsureObjFx(Own).AddNew(fxPatternOverlay);
    Pat := TRaster.Create(4, 4, MakePixel(40, 180, 90));
    E.Pattern := Pat;
    P1 := LabCodesOf(MakePixel(40, 180, 90));
    Check(FillSquare(D, E), 'a pattern fill drawn in Lab' + T);
    LabAt(D, 20, 20, C);
    Check(Near(C, P1.R, P1.G, P1.B, 1), 'pattern fill: its pixels'' Lab ' + CodesTxt(C) + T);
    Check(BandsAgree(D), 'banded render = whole Lab render (fills)' + T);
  finally
    D.Free;
    Own.Free;
  end;
end;

var
  B: Integer;
begin
  Passed := 0;
  Failed := 0;
  for B := 0 to 1 do
  begin
    WriteLn('-- layer effects in Lab, ', 8 + 8 * B, ' bits');
    TestOverlay(8 + 8 * B);
    TestShadowStroke(8 + 8 * B);
    TestGroupClip(8 + 8 * B);
    TestFallback(8 + 8 * B);
    WriteLn('-- knockouts in Lab, ', 8 + 8 * B, ' bits');
    TestKnockout(8 + 8 * B);
    WriteLn('-- adjustments in Lab, ', 8 + 8 * B, ' bits');
    TestAdjust(8 + 8 * B);
    WriteLn('-- fill layers in Lab, ', 8 + 8 * B, ' bits');
    TestFills(8 + 8 * B);
  end;
  WriteLn(Format('TestLab14: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
