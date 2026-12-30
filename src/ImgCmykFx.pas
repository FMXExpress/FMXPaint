unit ImgCmykFx;

(*
  FMXPaint - layer effects of a CMYK document drawn on its inks.

  Photoshop draws layer effects in a CMYK document channel by channel:
  each effect's colour is a CMYK colour, and every separable blend mode
  (Normal, Multiply, Screen, Overlay, the burns and dodges...) applies its
  formula to each stored channel (1 = no ink), as ImgWorkSpace blends
  layers. ImgLayerFx draws effects in RGB, where each channel is mixed
  on its own with the same formulas; so the effects of an object are drawn
  on the inks by running ImgLayerFx twice on stand-ins (ImgCmykComp):

    pass 0: R, G, B carry the stored C, M, Y of the content, backdrop and
            effect colours;
    pass 1: R, G, B all carry the stored K.

  Coverage (shapes, blur, contours, distance, noise, bevel shading) does
  not depend on the colours, so both passes cover the same pixels; the
  results are read back as C, M, Y from pass 0 and K from pass 1.

  The effect colours: the descriptor's own CMYK ('CMYC' colours in the
  effect's PSD descriptor: 'Clr ', bevel 'hglC' / 'sdwC', gradient stops)
  while the effect still has the colour read from it, else the colour's
  inks rebuilt from RGB through the document's working space; patterns'
  pixels rebuilt from RGB. A Classic gradient ('Gcls', or Stripes 'GIMs')
  then mixes the inks channel by channel, as Photoshop's CMYK gradients do
  (ImgCmykFill). The ink of a colour is rounded as Photoshop rounds it
  (to even: 30 % -> 76 of 255).

  Not drawn this way (CmykFxSupported False: the document goes to the
  general compositor, as before): effects or objects in non-separable
  modes (Hue, Saturation, Color, Luminosity, Darker / Lighter Color) or
  Dissolve, gradients mixed in other ways (Perceptual, Linear, Smooth) and
  noise gradients, groups with effects, and a shape's own stroke under
  colour / gradient / pattern overlays (ImgVecFill paints it in RGB).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgWorkSpace;

(* O's effects can be drawn on the inks *)
function CmykFxSupported(O: TImgObject): Boolean;
(* the stand-in effects of Fx for pass Channel (0: C M Y, 1: K); nil when
   not supported. Ws: the document's CMYK blender *)
function CmykFxProxy(Fx: TLayerFx; Ws: TWsBlender; Channel: Integer): TLayerFx;

(* the stand-in colour of the stored values S (0..1, 1 = no ink) *)
function CmykFxProxyPixel(const S: TWsVec; Channel: Integer): TPixel;

implementation

uses
  ImgPsdDesc, ImgPsdVector;

function SeparableMode(M: TBlendMode): Boolean;
begin
  Result := not (M in [bmDarkerColor, bmLighterColor, bmHue, bmSaturation, bmColor, bmLuminosity,
    bmDissolve]);
end;

function GradOk(const E: TLayerEffect): Boolean;
begin
  Result := not E.Gradient.Noise and ((E.Method = 'Gcls') or (E.Method = 'GIMs') or (E.Method = ''));
end;

(* the effect uses its gradient / its pattern *)
function UsesGradient(E: TLayerEffect): Boolean;
begin
  case E.Kind of
    fxGradientOverlay: Result := True;
    fxOuterGlow, fxInnerGlow: Result := E.UseGradient;
    fxStroke: Result := E.FillType = 1;
  else
    Result := False;
  end;
end;

function UsesPattern(E: TLayerEffect): Boolean;
begin
  Result := (E.Kind = fxPatternOverlay) or ((E.Kind = fxStroke) and (E.FillType = 2));
end;

function EffectOk(E: TLayerEffect): Boolean;
begin
  Result := True;
  if not E.Enabled then Exit;
  Result := False;
  if not SeparableMode(E.Mode) then Exit;
  if (E.Kind = fxBevel) and not (SeparableMode(E.HiMode) and SeparableMode(E.ShMode)) then Exit;
  if UsesGradient(E) and not GradOk(E) then Exit;
  Result := True;
end;

function CmykFxSupported(O: TImgObject): Boolean;
var
  Fx: TLayerFx;
  I: Integer;
  Over: Boolean;
  V: TVecShape;
begin
  Result := False;
  if (O = nil) or O.IsGroup or O.IsAdjustment then Exit;
  if not SeparableMode(O.BlendMode) then Exit;
  Fx := ObjFx(O);
  if Fx = nil then Exit;
  Over := False;
  for I := 0 to Fx.Count - 1 do
  begin
    if not EffectOk(Fx[I]) then Exit;
    if Fx[I].Enabled and (Fx[I].Kind in [fxColorOverlay, fxGradientOverlay, fxPatternOverlay]) then
      Over := True;
  end;
  if Over then
  begin
    V := ObjVecShape(O);
    if (V <> nil) and not V.Disabled and VecHasStroke(V) then Exit;
  end;
  Result := True;
end;

function CmykFxProxyPixel(const S: TWsVec; Channel: Integer): TPixel;
  function B(V: Double): Byte;
  begin
    (* the ink rounded (to even), as Photoshop *)
    B := 255 - EnsureRange(Round((1 - EnsureRange(V, 0, 1)) * 255), 0, 255);
  end;
begin
  if Channel = 0 then Result := MakePixel(B(S[0]), B(S[1]), B(S[2]))
  else Result := MakePixel(B(S[3]), B(S[3]), B(S[3]));
end;

{ ---------- the descriptor's CMYK colours ---------- }

function NaiveOf(C: TPsdDesc): TPixel;
var
  Cc, M, Y, K: Double;
begin
  Cc := C.GetNum('Cyn ', 0) / 100;
  M := C.GetNum('Mgnt', 0) / 100;
  Y := C.GetNum('Ylw ', 0) / 100;
  K := C.GetNum('Blck', 0) / 100;
  Result := MakePixel(EnsureRange(Round(255 * (1 - Cc) * (1 - K)), 0, 255),
    EnsureRange(Round(255 * (1 - M) * (1 - K)), 0, 255), EnsureRange(Round(255 * (1 - Y) * (1 - K)), 0, 255));
end;

function Near(const A, B: TPixel): Boolean;
begin
  Result := (Abs(A.R - B.R) <= 1) and (Abs(A.G - B.G) <= 1) and (Abs(A.B - B.B) <= 1);
end;

(* the stored values of colour object C when it is CMYK and still the
   colour Cur (read from it) *)
function DescStored(C: TPsdDesc; const Cur: TPixel; out S: TWsVec): Boolean;
begin
  Result := (C <> nil) and (C.ClassId = 'CMYC') and Near(NaiveOf(C), Cur);
  if not Result then Exit;
  S[0] := 1 - EnsureRange(C.GetNum('Cyn ', 0) / 100, 0, 1);
  S[1] := 1 - EnsureRange(C.GetNum('Mgnt', 0) / 100, 0, 1);
  S[2] := 1 - EnsureRange(C.GetNum('Ylw ', 0) / 100, 0, 1);
  S[3] := 1 - EnsureRange(C.GetNum('Blck', 0) / 100, 0, 1);
end;

function ProxyColor(D: TPsdDesc; const Key: string; const Cur: TPixel; Ws: TWsBlender;
  Channel: Integer): TPixel;
var
  S: TWsVec;
  C: TPsdDesc;
begin
  C := nil;
  if D <> nil then C := D.GetObj(Key);
  if not DescStored(C, Cur, S) then Ws.ToSpace8(Cur.R, Cur.G, Cur.B, S);
  Result := CmykFxProxyPixel(S, Channel);
end;

procedure ProxyGradient(D: TPsdDesc; var G: TFxGradient; Ws: TWsBlender; Channel: Integer);
var
  Gd, L, C: TPsdDesc;
  Items: array of TPsdDesc;
  I, N: Integer;
  S: TWsVec;
begin
  Items := nil;
  N := 0;
  Gd := nil;
  if D <> nil then Gd := D.GetObj('Grad');
  if Gd <> nil then
  begin
    L := Gd.GetList('Clrs');
    if L <> nil then
      for I := 0 to L.Count - 1 do
        if L[I].Kind = dkObject then
        begin
          SetLength(Items, N + 1);
          Items[N] := L[I];
          Inc(N);
        end;
  end;
  for I := 0 to High(G.Stops) do
  begin
    C := nil;
    if (N = Length(G.Stops)) and (Items[I].GetEnum('Type', 'UsrS') = 'UsrS') then C := Items[I].GetObj('Clr ');
    if not DescStored(C, G.Stops[I].Color, S) then
      Ws.ToSpace8(G.Stops[I].Color.R, G.Stops[I].Color.G, G.Stops[I].Color.B, S);
    G.Stops[I].Color := CmykFxProxyPixel(S, Channel);
  end;
end;

function ProxyPattern(P: TRaster; Ws: TWsBlender; Channel: Integer): TRaster;
var
  X, Y: Integer;
  S, D: PPixel;
  V: TWsVec;
  A: Byte;
begin
  Result := TRaster.Create(P.Width, P.Height);
  for Y := 0 to P.Height - 1 do
  begin
    S := P.PixelPtr(0, Y);
    D := Result.PixelPtr(0, Y);
    for X := 0 to P.Width - 1 do
    begin
      A := S^.A;
      Ws.ToSpace8(S^.R, S^.G, S^.B, V);
      D^ := CmykFxProxyPixel(V, Channel);
      D^.A := A;
      Inc(S);
      Inc(D);
    end;
  end;
end;

function CmykFxProxy(Fx: TLayerFx; Ws: TWsBlender; Channel: Integer): TLayerFx;
var
  I, P: Integer;
  E: TLayerEffect;
  D: TPsdDesc;
  T: TRaster;
begin
  Result := nil;
  if (Fx = nil) or (Ws = nil) then Exit;
  for I := 0 to Fx.Count - 1 do
    if not EffectOk(Fx[I]) then Exit;
  Result := Fx.Clone;
  for I := 0 to Result.Count - 1 do
  begin
    E := Result[I];
    D := nil;
    if Length(E.PsdDesc) > 0 then
    begin
      P := 0;
      try
        D := PsdReadDescriptor(E.PsdDesc, P, Length(E.PsdDesc));
      except
        D := nil;
      end;
    end;
    try
      E.Color := ProxyColor(D, 'Clr ', E.Color, Ws, Channel);
      if E.Kind = fxBevel then
      begin
        E.HiColor := ProxyColor(D, 'hglC', E.HiColor, Ws, Channel);
        E.ShColor := ProxyColor(D, 'sdwC', E.ShColor, Ws, Channel);
      end;
      if UsesGradient(E) then ProxyGradient(D, E.Gradient, Ws, Channel);
      if UsesPattern(E) and (E.Pattern <> nil) then
      begin
        T := ProxyPattern(E.Pattern, Ws, Channel);
        E.Pattern.Free;
        E.Pattern := T;
      end;
    finally
      D.Free;
    end;
  end;
  Result.DropCache;
end;

end.
