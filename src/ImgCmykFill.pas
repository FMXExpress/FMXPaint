unit ImgCmykFill;

(*
  FMXPaint - fill and shape layers of a CMYK file drawn in inks.

  Photoshop may store a fill layer (solid colour, gradient) or a shape
  layer without pixels (all of them in 16-bit CMYK files). ImgVecFill
  draws such a layer from its path and fill in RGB; in a CMYK file this
  unit then gives the object the inks Photoshop would have drawn
  (ImgCmykPlane), so that ImgCmykComp composites it on the real inks:

  - a solid colour: the descriptor's own C, M, Y, K ('CMYC'), exactly;
  - a gradient (Classic interpolation, 'Gcls'): the stops' own C, M, Y, K,
    mixed channel by channel in the stored values with the stops'
    midpoints and the smoothness bend, exactly as the RGB Classic mixes
    R, G and B (ImgLayerFx StopsAt; turning stops tested on the inks).
    The place along the gradient comes from ImgVecFill itself: the layer
    drawn again with a black-to-white ramp, whose value is the position.
    Patchy cmyk-render smart-gradient-16 (a linear gradient made in
    CMYK, its fill stored without pixels) then matches Photoshop's merged
    image. psd-tools 4x4_8bit_cmyk / 4x4_16bit_cmyk were converted from
    the RGB file of the same name: their stops are the RGB stops
    converted, and their pixels the RGB gradient converted (mixed in RGB,
    e.g. half-way from red to yellow C 0 M 48 Y 94.5, not the inks' mean
    C 4.7 M 48 Y 88.6); Photoshop does not draw such a fill again after
    the mode change, so gradient fills drawn here are named with a
    reason;
  - a shape's own stroke of a solid colour: its inks, mixed with the
    fill's by the share of the stroke in each pixel (ImgVecFill drawn
    again with a white fill and a black stroke).
  Other content (patterns, the other gradient interpolations, colours
  given in RGB / Lab / HSB, transparent gradients under a stroke) keeps
  inks rebuilt from RGB, as before.

  The RGB pixels are then the inks converted through the file's ICC
  transform (CmykFillRecolour, once the document's working space is
  known), as the file's own CMYK layers are when they are read.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgPsdVector, ImgCmykPlane;

type
  (* a plane drawn here: its RGB pixels still to be converted from it *)
  TCmykFillPlane = class(TCmykPlane)
  public
    NeedRgb: Boolean;
  end;

(* ImgVecFill (a CMYK file): O was just drawn by RenderVecFill(O, V, OX,
   OY, Fill, Stroke, ..., Canvas, GradBox, PatAX, PatAY, Hi) from the
   content in Keep; gives it the inks of that content where it can *)
function CmykFillInks(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi: Boolean; const Keep: TBytes; var Reasons: string): Boolean;

(* ImgPsd, after the document's CMYK working space is set: the RGB pixels
   of the objects drawn here, from their inks through the file's profile *)
procedure CmykFillRecolour(Doc: TImgDocument);

type
  TCmykInk = array[0..3] of Double; (* C, M, Y, K ink 0..1 (1 = full ink) *)
  TCmykInkArr = array of TCmykInk;

(* tests: the inks of a Classic gradient with stop inks Inks at Z (0..1) *)
procedure CmykGradientInkAt(const G: TFxGradient; const Inks: TCmykInkArr; Z: Double; out Ink: TCmykInk);

implementation

uses
  ImgPsdDesc, ImgPsdLayers, ImgVecFill, ImgCmyk, ImgFxStroke;

const
  GradReason = 'gradient fill layers in CMYK files: a file converted from RGB keeps the colours Photoshop mixed in RGB';

{ ---------- the content's inks ---------- }

function DescInk(C: TPsdDesc; out Ink: TCmykInk): Boolean;
begin
  Result := (C <> nil) and (C.ClassId = 'CMYC');
  if not Result then Exit;
  Ink[0] := EnsureRange(C.GetNum('Cyn ', 0) / 100, 0, 1);
  Ink[1] := EnsureRange(C.GetNum('Mgnt', 0) / 100, 0, 1);
  Ink[2] := EnsureRange(C.GetNum('Ylw ', 0) / 100, 0, 1);
  Ink[3] := EnsureRange(C.GetNum('Blck', 0) / 100, 0, 1);
end;

(* the fill's ('SoCo' / 'GdFl', or 'vscg') or the stroke's ('vstk')
   content descriptor; nil when none (the caller frees it) *)
function ContentDesc(const Keep: TBytes; Stroke: Boolean): TPsdDesc;
var
  I, Ofs, Len, P: Integer;
  Sig, Key: string;
  Top: TPsdDesc;
begin
  Result := nil;
  I := 0;
  while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if Stroke then
    begin
      if Key <> 'vstk' then Continue;
      P := Ofs + 4;
    end
    else if (Key = 'SoCo') or (Key = 'GdFl') or (Key = 'PtFl') then P := Ofs + 4
    else if (Key = 'vscg') and (Len >= 8) then P := Ofs + 8
    else Continue;
    if P >= Ofs + Len then Continue;
    try
      Top := PsdReadDescriptor(Keep, P, Ofs + Len);
    except
      Continue;
    end;
    if Stroke then
    begin
      Result := Top.GetObj('strokeStyleContent');
      if Result <> nil then Result := Result.Clone;
      Top.Free;
    end
    else
      Result := Top;
    Exit;
  end;
end;

(* the stops' inks, in the order ImgLayerFxPsd reads the stops *)
function GradientInks(D: TPsdDesc; out Inks: TCmykInkArr): Boolean;
var
  G, L, C: TPsdDesc;
  I, N: Integer;
  T: string;
begin
  Result := False;
  Inks := nil;
  G := D.GetObj('Grad');
  if G = nil then Exit;
  L := G.GetList('Clrs');
  if L = nil then Exit;
  N := 0;
  for I := 0 to L.Count - 1 do
  begin
    C := L[I];
    if C.Kind <> dkObject then Continue;
    SetLength(Inks, N + 1);
    T := C.GetEnum('Type', 'UsrS');
    if T = 'BckC' then
    begin
      Inks[N][0] := 0; Inks[N][1] := 0; Inks[N][2] := 0; Inks[N][3] := 0;
    end
    else if not DescInk(C.GetObj('Clr '), Inks[N]) then Exit;
    Inc(N);
  end;
  Result := N > 0;
end;

{ ---------- Classic gradients on the inks ---------- }

(* ImgLayerFx's segment bend: midpoint, then the smoothness *)
function Bend(U: Double; Mid: Integer; BendK: Double): Double;
var
  M: Double;
begin
  U := EnsureRange(U, 0, 1);
  if (Mid <> 50) and (Mid > 0) and (Mid < 100) then
  begin
    M := Mid / 100;
    U := Power(U, Ln(0.5) / Ln(M));
  end;
  Result := (1 - BendK) * U + BendK * U * U * (3 - 2 * U);
end;

(* ImgFxStroke.FxClassicTurn on the inks: the colour turns back at stop I *)
function InkTurn(const G: TFxGradient; const Inks: TCmykInkArr; I: Integer): Boolean;
var
  K: Integer;
  A, B: TCmykInk;
  NA, NB, Dot: Double;
begin
  Result := False;
  if (I <= 0) or (I >= High(G.Stops)) then Exit;
  if (G.Stops[I].Loc <= G.Stops[I - 1].Loc) or (G.Stops[I + 1].Loc <= G.Stops[I].Loc) then Exit;
  NA := 0;
  NB := 0;
  Dot := 0;
  for K := 0 to 3 do
  begin
    A[K] := Inks[I][K] - Inks[I - 1][K];
    B[K] := Inks[I + 1][K] - Inks[I][K];
    NA := NA + A[K] * A[K];
    NB := NB + B[K] * B[K];
    Dot := Dot + A[K] * B[K];
  end;
  if (NA < 1e-18) or (NB < 1e-18) then Exit;
  Result := Dot / Sqrt(NA * NB) < -0.9;
end;

procedure CmykGradientInkAt(const G: TFxGradient; const Inks: TCmykInkArr; Z: Double; out Ink: TCmykInk);
var
  I, N, K, C: Integer;
  U, X0, X1, BendK: Double;
  T0, T1: Boolean;
begin
  N := Min(Length(G.Stops), Length(Inks));
  for C := 0 to 3 do Ink[C] := 0;
  if N = 0 then Exit;
  BendK := EnsureRange(G.Smooth / 100, 0, 1) / 2;
  if (N = 1) or (Z * 4096 <= G.Stops[0].Loc) then
  begin
    Ink := Inks[0];
    Exit;
  end;
  if Z * 4096 >= G.Stops[N - 1].Loc then
  begin
    Ink := Inks[N - 1];
    Exit;
  end;
  K := 0;
  for I := 0 to N - 2 do
    if Z * 4096 >= G.Stops[I].Loc then K := I;
  X0 := G.Stops[K].Loc / 4096;
  X1 := G.Stops[K + 1].Loc / 4096;
  if X1 - X0 > 1e-12 then U := (Z - X0) / (X1 - X0) else U := 1;
  T0 := InkTurn(G, Inks, K);
  T1 := InkTurn(G, Inks, K + 1);
  if (BendK > 0) and (T0 or T1) then
    U := FxClassicBend(Bend(U, G.Stops[K + 1].Mid, 0), BendK, T0, T1)
  else
    U := Bend(U, G.Stops[K + 1].Mid, BendK);
  for C := 0 to 3 do
    Ink[C] := EnsureRange(Inks[K][C] + U * (Inks[K + 1][C] - Inks[K][C]), 0, 1);
end;

{ ---------- drawing ---------- }

(* the object drawn again with proxy content: Hi's red channel (0..1) at
   each pixel, and its alpha *)
type
  TProbe = record
    L, T, W, H: Integer;
    V, A: TFxSingleArray;
  end;

function Probe(V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect; const Dashes: TFxSingleArray;
  DashOffset: Double; const Canvas, GradBox: TIntRect; PatAX, PatAY: Double; out P: TProbe): Boolean;
var
  T: TImgObject;
  H: TRaster16;
  X, Y, I: Integer;
  Q: PPixel16;
begin
  Result := False;
  T := TImgObject.Create('', 1, 1);
  try
    RenderVecFill(T, V, OX, OY, Fill, Stroke, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, True, False);
    H := ObjHi(T);
    if H = nil then Exit;
    P.L := T.Left;
    P.T := T.Top;
    P.W := H.Width;
    P.H := H.Height;
    SetLength(P.V, P.W * P.H);
    SetLength(P.A, P.W * P.H);
    for Y := 0 to P.H - 1 do
    begin
      Q := H.PixelPtr(0, Y);
      for X := 0 to P.W - 1 do
      begin
        I := Y * P.W + X;
        P.V[I] := Q^.R / 65535;
        P.A[I] := Q^.A / 65535;
        Inc(Q);
      end;
    end;
    Result := True;
  finally
    T.Free;
  end;
end;

function ProbeAt(const P: TProbe; DX, DY: Integer; out V: Double): Boolean;
var
  X, Y: Integer;
begin
  X := DX - P.L;
  Y := DY - P.T;
  Result := (X >= 0) and (Y >= 0) and (X < P.W) and (Y < P.H);
  if Result then V := P.V[Y * P.W + X] else V := 0;
end;

function CmykFillInks(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi: Boolean; const Keep: TBytes; var Reasons: string): Boolean;
var
  FD, SD: TPsdDesc;
  FInk, SInk, Ink: TCmykInk;
  Inks: TCmykInkArr;
  IsGrad: Boolean;
  PF, PS, PSt: TLayerEffect;
  Pos, Share: TProbe;
  Pl: TCmykFillPlane;
  W, H, X, Y, C, I, MaxV: Integer;
  Z, S: Double;
begin
  Result := False;
  if (Fill = nil) and (Stroke = nil) then Exit;
  FD := nil;
  SD := nil;
  PF := nil;
  PS := nil;
  PSt := nil;
  IsGrad := False;
  try
    if Fill <> nil then
    begin
      FD := ContentDesc(Keep, False);
      if FD = nil then Exit;
      case Fill.Kind of
        fxColorOverlay:
          if not DescInk(FD.GetObj('Clr '), FInk) then Exit;
        fxGradientOverlay:
          begin
            if (Fill.Method <> 'Gcls') or Fill.Gradient.Noise then Exit;
            if not GradientInks(FD, Inks) or (Length(Inks) <> Length(Fill.Gradient.Stops)) then Exit;
            IsGrad := True;
          end;
      else
        Exit;
      end;
    end;
    if Stroke <> nil then
    begin
      if Stroke.Kind <> fxColorOverlay then Exit;
      SD := ContentDesc(Keep, True);
      if (SD = nil) or not DescInk(SD.GetObj('Clr '), SInk) then Exit;
      if IsGrad then
        for I := 0 to High(Fill.Gradient.Alphas) do
          if Fill.Gradient.Alphas[I].Opacity < 100 then Exit;
    end;
    (* the place along the gradient: a black-to-white ramp drawn the same way *)
    if IsGrad then
    begin
      PF := Fill.Clone;
      PF.Gradient := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
      PF.Gradient.Smooth := 0;
      SetLength(PF.Gradient.Alphas, 0);
      PF.Method := 'Gcls';
      if not Probe(V, OX, OY, PF, nil, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, Pos) then Exit;
    end;
    (* the stroke's share: a white fill under a black stroke *)
    if (Stroke <> nil) and (Fill <> nil) then
    begin
      PS := TLayerEffect.Create(fxColorOverlay);
      PS.Color := MakePixel(255, 255, 255);
      PSt := Stroke.Clone;
      PSt.Color := MakePixel(0, 0, 0);
      if not Probe(V, OX, OY, PS, PSt, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, Share) then Exit;
    end;
    W := O.Raster.Width;
    H := O.Raster.Height;
    if Hi then Pl := TCmykFillPlane.CreatePlane(W, H, 16) else Pl := TCmykFillPlane.CreatePlane(W, H, 8);
    MaxV := Pl.MaxValue;
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        if Fill <> nil then
        begin
          if IsGrad then
          begin
            ProbeAt(Pos, O.Left + X, O.Top + Y, Z);
            CmykGradientInkAt(Fill.Gradient, Inks, Round(Z * 4096) / 4096, FInk);
          end;
          Ink := FInk;
          if Stroke <> nil then
          begin
            ProbeAt(Share, O.Left + X, O.Top + Y, S);
            for C := 0 to 3 do Ink[C] := S * FInk[C] + (1 - S) * SInk[C];
          end;
        end
        else
          Ink := SInk;
        I := (Y * W + X) * 4;
        for C := 0 to 3 do
          (* Photoshop rounds a colour's ink (to even: solidcolorfill_cmyk
             M 30 % = 179, Y 10 % = 229), a gradient's stored value
             (smart-gradient exact) *)
          if IsGrad and (Stroke = nil) then Pl.Data[I + C] := EnsureRange(Round((1 - Ink[C]) * MaxV), 0, MaxV)
          else Pl.Data[I + C] := MaxV - EnsureRange(Round(Ink[C] * MaxV), 0, MaxV);
      end;
    Pl.Fresh := True;
    Pl.NeedRgb := True;
    if IsGrad then PsdAddReason(Reasons, GradReason);
    SetObjCmykPlaneKeepSig(O, Pl);
    Result := True;
  finally
    FD.Free;
    SD.Free;
    PF.Free;
    PS.Free;
    PSt.Free;
  end;
end;

procedure CmykFillRecolour(Doc: TImgDocument);
var
  I, N, K, X, Y: Integer;
  P: TCmykPlane;
  O: TImgObject;
  Ink: TBytes;
  Rgb: array of TPixel;
  Px: PPixel;
  H: TRaster16;
  Q: PPixel16;
begin
  if (Doc = nil) or not Doc.CmykBlend then Exit;
  for I := 0 to Doc.Count - 1 do
  begin
    O := Doc[I];
    P := ObjCmykPlaneRaw(O);
    if not (P is TCmykFillPlane) or not TCmykFillPlane(P).NeedRgb then Continue;
    TCmykFillPlane(P).NeedRgb := False;
    if (P.Width <> O.Raster.Width) or (P.Height <> O.Raster.Height) then Continue;
    N := P.Width * P.Height;
    if N = 0 then Continue;
    SetLength(Ink, N * 4);
    SetLength(Rgb, N);
    for K := 0 to N * 4 - 1 do
      if P.Bits = 16 then Ink[K] := (P.Data[K] + 128) div 257 else Ink[K] := P.Data[K];
    if not CmykToBGRA(@Ink[0], @Rgb[0], N, Doc.CmykBlendIcc, True) then Continue;
    H := ObjHi(O);
    if (H <> nil) and ((H.Width <> P.Width) or (H.Height <> P.Height)) then H := nil;
    for Y := 0 to P.Height - 1 do
    begin
      Px := O.Raster.PixelPtr(0, Y);
      if H <> nil then Q := H.PixelPtr(0, Y) else Q := nil;
      for X := 0 to P.Width - 1 do
      begin
        K := Y * P.Width + X;
        Px^.R := Rgb[K].R;
        Px^.G := Rgb[K].G;
        Px^.B := Rgb[K].B;
        Inc(Px);
        if Q <> nil then
        begin
          Q^.R := Rgb[K].R * 257;
          Q^.G := Rgb[K].G * 257;
          Q^.B := Rgb[K].B * 257;
          Inc(Q);
        end;
      end;
    end;
  end;
end;

end.
