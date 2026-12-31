unit ImgCmykFxMix;

(*
  FMXPaint - layer effects of a CMYK document in Darker Color and Lighter
  Color, on the inks (cmyk14).

  ImgCmykComp draws a CMYK object's effects by running ImgLayerFx on two
  stand-ins (ImgCmykFx: R G B = the stored C M Y, then K): every
  separable mode works channel by channel, so each pass gets its own
  channels right. Darker Color and Lighter Color do not: Photoshop picks
  one whole colour, the backdrop's or the source's, by comparing (30 C +
  59 M + 11 Y) K of the stored values (Patchy's MIT docs/blend-modes-
  cmyk.md, pinned there on 512 colour pairs; TCmykBlender.BlendVec). The
  pass of C M Y does not know K, the pass of K does not know C M Y.

  So for an object whose effects use one of those modes (any effect, or
  its interior effects over the backdrop on their own in such a mode),
  the two passes are still prepared by ImgLayerFx (coverage, colours,
  contours, everything that does not depend on the backdrop), and then
  painted here together: each step of ImgLayerFx's painting (the outer
  effects onto the backdrop, the interior effects into the object's
  pixels, interior effects over the backdrop on their own, the Inner
  Shadow over clipped layers) is done on both stand-ins pixel by pixel,
  with exactly ImgLayerFx's arithmetic for every separable mode, and
  for Darker / Lighter Color with the choice made once from the four
  stored values and applied to both. The ports follow ImgLayerFx's
  PaintOuter8 / 16, CanvasPixel(Abs), SeparatePixel, LayerFxOverClips8 /
  16; a change there must be made here too (TestCmyk14 checks that a
  separable object painted here gives what the passes give).

  No Photoshop-made CMYK file with an effect in these modes was found
  (searched: the psdhunt catalogue's 47 CMYK files, the web); the
  selection rule is Patchy's, the rest ImgLayerFx's.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgWorkSpace;

(* tests: paint every object with effects here (the ports against
   ImgLayerFx's own painting) *)
var
  CmykMixForce: Boolean = False;

(* Mode picks a whole colour (Darker / Lighter Color) *)
function CmykMixCoupledMode(M: TBlendMode): Boolean;
(* the prepared pass P (either stand-in) must be painted here: a layer it
   paints, or its own interior blend over the backdrop, picks whole
   colours; False also when it uses what is not ported (linear light) *)
function CmykMixNeeded(P: TLayerFxPass): Boolean;

(* the styled pixels of both prepared passes again, together, from the
   stand-in contents CA, CB (as given to LayerFxPrepare8 / 16; O: the
   stand-in object A, for "Transparency shapes layer"); Mode as given *)
procedure CmykMixStyled8(PA, PB: TLayerFxPass; OA: TImgObject; CA, CB: TRaster; CL, CT: Integer;
  Mode: TBlendMode; Ws: TWsBlender);
procedure CmykMixStyled16(PA, PB: TLayerFxPass; OA: TImgObject; CA, CB: TRaster16; CL, CT: Integer;
  Mode: TBlendMode; Ws: TWsBlender);

(* LayerFxApply8 / 16 of both: the outer effects onto the stand-ins A, B
   of the backdrop (covering CR) together; the passes to blend and end *)
(* Band (nil: none): the coverage (0..1, BandW wide from document pixel
   BandL, BandT) the outer effects that share the edge with the object
   (TFxLayer.Band) give way to, in place of the styled pixels' alpha: a
   knockout's shape (ImgCmykComp) *)
procedure CmykMixApply8(PrepA, PrepB: TLayerFxPass; A, B: TRaster; const CR: TIntRect; Ws: TWsBlender;
  out PA, PB: TLayerFxPass; const Band: TFxSingleArray; BandW, BandL, BandT: Integer);
procedure CmykMixApply16(PrepA, PrepB: TLayerFxPass; A, B: TRaster16; const CR: TIntRect; Ws: TWsBlender;
  out PA, PB: TLayerFxPass; const Band: TFxSingleArray; BandW, BandL, BandT: Integer);
(* LayerFxEnd8 / 16 of both, together *)
procedure CmykMixEnd8(PA, PB: TLayerFxPass; A, B: TRaster; const CR: TIntRect; Ws: TWsBlender);
procedure CmykMixEnd16(PA, PB: TLayerFxPass; A, B: TRaster16; const CR: TIntRect; Ws: TWsBlender);
(* LayerFxOverClips8 / 16 of both, together *)
procedure CmykMixOverClips8(PA, PB: TLayerFxPass; SA, SB: TRaster; const CR: TIntRect; Ws: TWsBlender);
procedure CmykMixOverClips16(PA, PB: TLayerFxPass; SA, SB: TRaster16; const CR: TIntRect; Ws: TWsBlender);

implementation

uses
  ImgBlend, ImgBlendOpts, ImgFxBevel, ImgFxEdge;

type
  TViews = array of TFxLayerView;
  TTri = array[0..1, 0..2] of Double; (* stand-in A: C M Y; stand-in B: K K K *)

function CmykMixCoupledMode(M: TBlendMode): Boolean;
begin
  Result := (M = bmDarkerColor) or (M = bmLighterColor);
end;

function Views(P: TLayerFxPass): TViews;
var
  K: Integer;
begin
  Result := nil;
  SetLength(Result, LayerFxViewCount(P));
  for K := 0 to High(Result) do LayerFxView(P, K, Result[K]);
end;

function CmykMixNeeded(P: TLayerFxPass): Boolean;
var
  V: TViews;
  K: Integer;
  WR: TIntRect;
  Sh: TFxSingleArray;
  HA, HF, Lin: Boolean;
begin
  Result := False;
  if (P = nil) or not LayerFxViewRender(P, WR, Sh, HA, HF, Lin) or Lin then Exit;
  if CmykMixForce then
  begin
    Result := True;
    Exit;
  end;
  V := Views(P);
  for K := 0 to High(V) do
    if CmykMixCoupledMode(V[K].Mode) and (V[K].Opacity > 0) then
    begin
      Result := True;
      Exit;
    end;
  (* the interior effects over the backdrop on their own, in the object's
     mode *)
  if P.Separate and CmykMixCoupledMode(P.Mode) then Result := True;
end;

(* the colour of Mode for the backdrop Bk and the source Sr on both
   stand-ins: whole colours picked from the four stored values (coupled
   modes), else ImgBlend's formula on each *)
procedure Blend2(Ws: TWsBlender; Mode: TBlendMode; const Bk, Sr: TTri; out Bl: TTri);
var
  DV, SV, Res: TWsVec;
  T: Integer;
  Cb, Cs, Cr: TBlendRGB;
begin
  if CmykMixCoupledMode(Mode) then
  begin
    DV[0] := Bk[0, 0]; DV[1] := Bk[0, 1]; DV[2] := Bk[0, 2]; DV[3] := Bk[1, 0];
    SV[0] := Sr[0, 0]; SV[1] := Sr[0, 1]; SV[2] := Sr[0, 2]; SV[3] := Sr[1, 0];
    Ws.BlendVec(DV, SV, Mode, Res);
    Bl[0, 0] := Res[0]; Bl[0, 1] := Res[1]; Bl[0, 2] := Res[2];
    Bl[1, 0] := Res[3]; Bl[1, 1] := Res[3]; Bl[1, 2] := Res[3];
    Exit;
  end;
  for T := 0 to 1 do
  begin
    Cb.R := Bk[T, 0]; Cb.G := Bk[T, 1]; Cb.B := Bk[T, 2];
    Cs.R := Sr[T, 0]; Cs.G := Sr[T, 1]; Cs.B := Sr[T, 2];
    BlendRGBF(Mode, Cb, Cs, Cr);
    Bl[T, 0] := Cr.R; Bl[T, 1] := Cr.G; Bl[T, 2] := Cr.B;
  end;
end;

(* the colour of layer L at I on stand-in T (0..1) *)
procedure LayerColor(const LA, LB: TFxLayerView; I: Integer; out E: TTri);
begin
  if LA.Solid then
  begin
    E[0, 0] := LA.Color.R / 255; E[0, 1] := LA.Color.G / 255; E[0, 2] := LA.Color.B / 255;
  end
  else
  begin
    E[0, 0] := LA.Col[I * 3]; E[0, 1] := LA.Col[I * 3 + 1]; E[0, 2] := LA.Col[I * 3 + 2];
  end;
  if LB.Solid then
  begin
    E[1, 0] := LB.Color.R / 255; E[1, 1] := LB.Color.G / 255; E[1, 2] := LB.Color.B / 255;
  end
  else
  begin
    E[1, 0] := LB.Col[I * 3]; E[1, 1] := LB.Col[I * 3 + 1]; E[1, 2] := LB.Col[I * 3 + 2];
  end;
end;

function MaskAt(M: TLayerMask; X, Y: Integer): Double;
begin
  if M = nil then Result := 1 else Result := M.ValueAt(X, Y) / 255;
end;

function BandAt(const Band: TFxSingleArray; W, L, T, X, Y: Integer): Double;
var
  I: Integer;
begin
  Result := 0;
  if (W <= 0) or (X < L) or (Y < T) or (X >= L + W) then Exit;
  I := (Y - T) * W + (X - L);
  if I <= High(Band) then Result := Band[I];
end;

function AbsAt(const VA: TViews; HasAbs: Boolean; I: Integer): Boolean;
var
  K: Integer;
begin
  Result := False;
  if not HasAbs then Exit;
  for K := 0 to High(VA) do
    if VA[K].AbsCov and (VA[K].Cov[I] > 0) then
    begin
      Result := True;
      Exit;
    end;
end;

{ ---------- the object's own canvas (ImgLayerFx CanvasPixel / Abs) ---------- }

procedure CanvasPixel2(const VA, VB: TViews; HasFold: Boolean; I: Integer; Fill: Double; Separate: Boolean;
  Ws: TWsBlender; var C: TTri; out ARel: Double; Filter: Integer);
var
  K, T, Ch: Integer;
  W, W0, A2: Double;
  E, Bl, N: TTri;
  Folding: Boolean;
begin
  ARel := Fill;
  if Separate then Exit;
  Folding := HasFold and (Filter <> 2);
  if Folding then ARel := 1;
  for K := 0 to High(VA) do
  begin
    if VA[K].Outer then Continue;
    if (Filter = 1) and VA[K].OverClips then Continue;
    if (Filter = 2) and not VA[K].OverClips then Continue;
    if Folding and not VA[K].Fold then
    begin
      ARel := ARel * Fill;
      Folding := False;
    end;
    W := VA[K].Cov[I] * VA[K].Opacity;
    if W <= 0 then Continue;
    if VA[K].Cut then
    begin
      ARel := ARel * (1 - Min(W, 1));
      Continue;
    end;
    LayerColor(VA[K], VB[K], I, E);
    if VA[K].Neutral and (ARel >= 1 - 1e-6) then
    begin
      W0 := W;
      for T := 0 to 1 do
      begin
        W := W0;
        FxNeutralMix(VA[K].Mode, E[T, 0], E[T, 1], E[T, 2], W);
      end;
    end;
    if (ARel <= 0) or (VA[K].Mode in [bmNormal, bmDissolve, bmPassThrough]) then N := E
    else
    begin
      Blend2(Ws, VA[K].Mode, C, E, Bl);
      for T := 0 to 1 do
        for Ch := 0 to 2 do N[T, Ch] := (1 - ARel) * E[T, Ch] + ARel * Bl[T, Ch];
    end;
    if W > 1 then W := 1;
    A2 := W + (1 - W) * ARel;
    if A2 > 0 then
      for T := 0 to 1 do
        for Ch := 0 to 2 do C[T, Ch] := (W * N[T, Ch] + (1 - W) * ARel * C[T, Ch]) / A2;
    ARel := A2;
  end;
  if Folding then ARel := ARel * Fill;
end;

procedure CanvasPixelAbs2(const VA, VB: TViews; I: Integer; Fill, SA: Double; Separate: Boolean;
  Ws: TWsBlender; var C: TTri; out A: Double; Filter: Integer);
var
  K, T, Ch: Integer;
  W, Wa, Keep, Fr, A2, W0: Double;
  E, Bl, N: TTri;
  Neut: Boolean;
begin
  A := Fill * SA;
  if Separate then Exit;
  for K := 0 to High(VA) do
  begin
    if (Filter = 1) and VA[K].OverClips then Continue;
    if (Filter = 2) and not VA[K].OverClips then Continue;
    if VA[K].Outer then Continue;
    W := VA[K].Cov[I] * VA[K].Opacity;
    if W <= 0 then Continue;
    if W > 1 then W := 1;
    if VA[K].Cut then
    begin
      A := A * (1 - W);
      Continue;
    end;
    if VA[K].AbsCov then
    begin
      Wa := W;
      Keep := 1 - W;
      Fr := A;
    end
    else
    begin
      if SA <= 0 then Continue;
      Wa := W * SA;
      Keep := 1 - W;
      Fr := A / SA;
    end;
    if Fr > 1 then Fr := 1;
    LayerColor(VA[K], VB[K], I, E);
    if VA[K].Neutral and (Fr >= 1 - 1e-6) and (A >= 1 - 1e-6) and (VA[K].AbsCov or (SA >= 1 - 1e-6)) then
    begin
      Neut := False;
      W0 := W;
      for T := 0 to 1 do
      begin
        W := W0;
        if FxNeutralMix(VA[K].Mode, E[T, 0], E[T, 1], E[T, 2], W) then Neut := True;
      end;
      if Neut then
      begin
        Wa := 1;
        Keep := 0;
      end;
    end;
    if (Fr <= 0) or (VA[K].Mode in [bmNormal, bmDissolve, bmPassThrough]) then N := E
    else
    begin
      Blend2(Ws, VA[K].Mode, C, E, Bl);
      for T := 0 to 1 do
        for Ch := 0 to 2 do N[T, Ch] := (1 - Fr) * E[T, Ch] + Fr * Bl[T, Ch];
    end;
    A2 := Wa + Keep * A;
    if A2 > 0 then
      for T := 0 to 1 do
        for Ch := 0 to 2 do C[T, Ch] := (Wa * N[T, Ch] + Keep * A * C[T, Ch]) / A2;
    A := A2;
  end;
end;

procedure FillNeut2(P: TLayerFxPass; var C: TTri);
var
  T: Integer;
begin
  if not P.SpecFill then Exit;
  for T := 0 to 1 do FillNeutralize(P.SpecN, P.SpecF, C[T, 0], C[T, 1], C[T, 2]);
end;

procedure CmykMixStyled8(PA, PB: TLayerFxPass; OA: TImgObject; CA, CB: TRaster; CL, CT: Integer;
  Mode: TBlendMode; Ws: TWsBlender);
var
  VA, VB: TViews;
  WR, SR: TIntRect;
  Sh: TFxSingleArray;
  HasAbs, HasFold, Lin: Boolean;
  SubA, SubB: TRaster;
  X, Y, W, I: Integer;
  SrcA, SrcB: TPixel;
  DA, DB: PPixel;
  C: TTri;
  ARel, Fill: Double;
begin
  if (PA.Styled = nil) or (PB.Styled = nil) then Exit;
  if not LayerFxViewRender(PA, WR, Sh, HasAbs, HasFold, Lin) then Exit;
  (* "Transparency shapes layer" off: the content LayerFxPrepare8 used *)
  SubA := FillShapesContent8(OA, CA, CL, CT, Mode);
  SubB := FillShapesContent8(OA, CB, CL, CT, Mode);
  try
    if SubA <> nil then CA := SubA;
    if SubB <> nil then CB := SubB;
    VA := Views(PA);
    VB := Views(PB);
    Fill := PA.Fx.FillOpacity / 255;
    if PA.SpecFill then Fill := 1;
    SR := PA.SR;
    W := RectWidth(WR);
    for Y := SR.Top to SR.Bottom - 1 do
    begin
      DA := PA.Styled.PixelPtr(0, Y - SR.Top);
      DB := PB.Styled.PixelPtr(0, Y - SR.Top);
      for X := SR.Left to SR.Right - 1 do
      begin
        SrcA := CA.PixelPtr(X - CL, Y - CT)^;
        SrcB := CB.PixelPtr(X - CL, Y - CT)^;
        I := (Y - WR.Top) * W + (X - WR.Left);
        if HasAbs then
        begin
          if (SrcA.A <> 0) or AbsAt(VA, True, I) then
          begin
            C[0, 0] := SrcA.R / 255; C[0, 1] := SrcA.G / 255; C[0, 2] := SrcA.B / 255;
            C[1, 0] := SrcB.R / 255; C[1, 1] := SrcB.G / 255; C[1, 2] := SrcB.B / 255;
            FillNeut2(PA, C);
            CanvasPixelAbs2(VA, VB, I, Fill, SrcA.A / 255, PA.Separate, Ws, C, ARel, Ord(PA.SkipOver));
            DA^ := MakePixel(ClampF255(C[0, 0] * 255), ClampF255(C[0, 1] * 255), ClampF255(C[0, 2] * 255),
              ClampF255(ARel * 255));
            DB^ := MakePixel(ClampF255(C[1, 0] * 255), ClampF255(C[1, 1] * 255), ClampF255(C[1, 2] * 255),
              ClampF255(ARel * 255));
          end
          else
          begin
            DA^ := clTransparentPx;
            DB^ := clTransparentPx;
          end;
        end
        else if SrcA.A <> 0 then
        begin
          C[0, 0] := SrcA.R / 255; C[0, 1] := SrcA.G / 255; C[0, 2] := SrcA.B / 255;
          C[1, 0] := SrcB.R / 255; C[1, 1] := SrcB.G / 255; C[1, 2] := SrcB.B / 255;
          FillNeut2(PA, C);
          CanvasPixel2(VA, VB, HasFold, I, Fill, PA.Separate, Ws, C, ARel, Ord(PA.SkipOver));
          DA^ := MakePixel(ClampF255(C[0, 0] * 255), ClampF255(C[0, 1] * 255), ClampF255(C[0, 2] * 255),
            ClampF255(ARel * SrcA.A));
          DB^ := MakePixel(ClampF255(C[1, 0] * 255), ClampF255(C[1, 1] * 255), ClampF255(C[1, 2] * 255),
            ClampF255(ARel * SrcA.A));
        end
        else
        begin
          DA^ := clTransparentPx;
          DB^ := clTransparentPx;
        end;
        Inc(DA);
        Inc(DB);
      end;
    end;
  finally
    SubA.Free;
    SubB.Free;
  end;
end;

function W16(V: Double): Word;
begin
  Result := ClampD65535(V * 65535);
end;

procedure CmykMixStyled16(PA, PB: TLayerFxPass; OA: TImgObject; CA, CB: TRaster16; CL, CT: Integer;
  Mode: TBlendMode; Ws: TWsBlender);
var
  VA, VB: TViews;
  WR, SR: TIntRect;
  Sh: TFxSingleArray;
  HasAbs, HasFold, Lin: Boolean;
  SubA, SubB: TRaster16;
  X, Y, W, I: Integer;
  SrcA, SrcB: TPixel16;
  DA, DB: PPixel16;
  C: TTri;
  ARel, Fill: Double;
  procedure Put(var D: TPixel16; Tt: Integer; Al: Double);
  begin
    D.R := W16(C[Tt, 0]);
    D.G := W16(C[Tt, 1]);
    D.B := W16(C[Tt, 2]);
    D.A := ClampD65535(Al);
  end;
  procedure Clear(var D: TPixel16);
  begin
    D.R := 0; D.G := 0; D.B := 0; D.A := 0;
  end;
begin
  if (PA.Styled16 = nil) or (PB.Styled16 = nil) then Exit;
  if not LayerFxViewRender(PA, WR, Sh, HasAbs, HasFold, Lin) then Exit;
  SubA := FillShapesContent16(OA, CA, CL, CT, Mode);
  SubB := FillShapesContent16(OA, CB, CL, CT, Mode);
  try
    if SubA <> nil then CA := SubA;
    if SubB <> nil then CB := SubB;
    VA := Views(PA);
    VB := Views(PB);
    Fill := PA.Fx.FillOpacity / 255;
    if PA.SpecFill then Fill := 1;
    SR := PA.SR;
    W := RectWidth(WR);
    for Y := SR.Top to SR.Bottom - 1 do
    begin
      DA := PA.Styled16.PixelPtr(0, Y - SR.Top);
      DB := PB.Styled16.PixelPtr(0, Y - SR.Top);
      for X := SR.Left to SR.Right - 1 do
      begin
        SrcA := CA.PixelPtr(X - CL, Y - CT)^;
        SrcB := CB.PixelPtr(X - CL, Y - CT)^;
        I := (Y - WR.Top) * W + (X - WR.Left);
        if (HasAbs and ((SrcA.A <> 0) or AbsAt(VA, True, I))) or (not HasAbs and (SrcA.A <> 0)) then
        begin
          C[0, 0] := SrcA.R / 65535; C[0, 1] := SrcA.G / 65535; C[0, 2] := SrcA.B / 65535;
          C[1, 0] := SrcB.R / 65535; C[1, 1] := SrcB.G / 65535; C[1, 2] := SrcB.B / 65535;
          FillNeut2(PA, C);
          if HasAbs then
          begin
            CanvasPixelAbs2(VA, VB, I, Fill, SrcA.A / 65535, PA.Separate, Ws, C, ARel, Ord(PA.SkipOver));
            Put(DA^, 0, ARel * 65535);
            Put(DB^, 1, ARel * 65535);
          end
          else
          begin
            CanvasPixel2(VA, VB, HasFold, I, Fill, PA.Separate, Ws, C, ARel, Ord(PA.SkipOver));
            Put(DA^, 0, ARel * SrcA.A);
            Put(DB^, 1, ARel * SrcA.A);
          end;
        end
        else
        begin
          Clear(DA^);
          Clear(DB^);
        end;
        Inc(DA);
        Inc(DB);
      end;
    end;
  finally
    SubA.Free;
    SubB.Free;
  end;
end;

{ ---------- the outer effects (ImgLayerFx PaintOuter8 / 16) ---------- }

(* Darker / Lighter Color over D with coverage Cov (BlendPixel's integer
   rule): the source when it is picked, else the colour BlendPixel would
   mix (the backdrop where the backdrop is), blended as Normal *)
function Picked(Ws: TWsBlender; Mode: TBlendMode; const DA, DB, SA, SB: TPixel): Boolean;
var
  DV, SV, Res: TWsVec;
begin
  DV[0] := DA.R / 255; DV[1] := DA.G / 255; DV[2] := DA.B / 255; DV[3] := DB.R / 255;
  SV[0] := SA.R / 255; SV[1] := SA.G / 255; SV[2] := SA.B / 255; SV[3] := SB.R / 255;
  Ws.BlendVec(DV, SV, Mode, Res);
  Result := (Res[0] = SV[0]) and (Res[1] = SV[1]) and (Res[2] = SV[2]) and (Res[3] = SV[3]);
end;

procedure CoupledPixel8(var D: TPixel; const S: TPixel; Take: Boolean; Cov: Byte);
var
  P: TPixel;
begin
  P := S;
  if not Take then
  begin
    P.R := S.R + ((D.R - S.R) * D.A) div 255;
    P.G := S.G + ((D.G - S.G) * D.A) div 255;
    P.B := S.B + ((D.B - S.B) * D.A) div 255;
  end;
  BlendPixel(D, P, bmNormal, Cov);
end;

procedure NeutralOuter8(Mode: TBlendMode; R, G, B, W: Double; Opacity: Byte; var D: TPixel);
var
  S: TPixel;
begin
  FxNeutralMix(Mode, R, G, B, W);
  S := MakePixel(ClampF255(R * 255), ClampF255(G * 255), ClampF255(B * 255));
  S.A := 255;
  if Opacity > 0 then BlendPixelPs(D, S, Mode, Opacity); (* cmyk15: as ImgLayerFx (prec14) *)
end;

procedure PaintOuter2x8(P: TLayerFxPass; PB: TLayerFxPass; A, B: TRaster; const CR: TIntRect; Ws: TWsBlender;
  const Band: TFxSingleArray; BandW, BandL, BandT: Integer);
var
  VA, VB: TViews;
  WR, R: TIntRect;
  Sh: TFxSingleArray;
  HasAbs, HasFold, Lin: Boolean;
  K, X, Y, W, I, Cov: Integer;
  C, Cv: Double;
  E: TTri;
  SA, SB: TPixel;
  DA, DB: PPixel;
  Take: Boolean;
begin
  if not LayerFxViewRender(P, WR, Sh, HasAbs, HasFold, Lin) then Exit;
  VA := Views(P);
  VB := Views(PB);
  W := RectWidth(WR);
  R := IntersectIntRect(WR, CR);
  if RectIsEmpty(R) then Exit;
  for K := 0 to High(VA) do
  begin
    if not VA[K].Outer then Continue;
    for Y := R.Top to R.Bottom - 1 do
    begin
      DA := A.PixelPtr(R.Left - CR.Left, Y - CR.Top);
      DB := B.PixelPtr(R.Left - CR.Left, Y - CR.Top);
      for X := R.Left to R.Right - 1 do
      begin
        I := (Y - WR.Top) * W + (X - WR.Left);
        C := VA[K].Cov[I];
        if (C > 0) and VA[K].Band then
        begin
          Cv := 0;
          if Band <> nil then Cv := BandAt(Band, BandW, BandL, BandT, X, Y) * MaskAt(P.Mask, X, Y) * P.Opacity / 255
          else if (P.Styled <> nil) and (X >= P.SR.Left) and (X < P.SR.Right) and (Y >= P.SR.Top) and (Y < P.SR.Bottom) then
            Cv := P.Styled.PixelPtr(X - P.SR.Left, Y - P.SR.Top)^.A / 255 * MaskAt(P.Mask, X, Y) * P.Opacity / 255;
          if Cv >= 1 then C := 0 else C := Min(C / (1 - Cv), 1);
        end;
        Cov := Round(C * VA[K].Opacity * P.Opacity);
        if VA[K].Neutral and FillIsSpecial(VA[K].Mode) and (DA^.A = 255) and (C * VA[K].Opacity > 0) then
        begin
          LayerColor(VA[K], VB[K], I, E);
          NeutralOuter8(VA[K].Mode, E[0, 0], E[0, 1], E[0, 2], C * VA[K].Opacity, P.Opacity, DA^);
          NeutralOuter8(VA[K].Mode, E[1, 0], E[1, 1], E[1, 2], C * VA[K].Opacity, P.Opacity, DB^);
        end
        else if Cov > 0 then
        begin
          if VA[K].Solid then SA := VA[K].Color
          else SA := MakePixel(ClampF255(VA[K].Col[I * 3] * 255), ClampF255(VA[K].Col[I * 3 + 1] * 255),
            ClampF255(VA[K].Col[I * 3 + 2] * 255));
          if VB[K].Solid then SB := VB[K].Color
          else SB := MakePixel(ClampF255(VB[K].Col[I * 3] * 255), ClampF255(VB[K].Col[I * 3 + 1] * 255),
            ClampF255(VB[K].Col[I * 3 + 2] * 255));
          SA.A := 255;
          SB.A := 255;
          if VA[K].Soft then
          begin
            FxEdgeSoft8(DA^, SA, VA[K].Mode, C * VA[K].Opacity * P.Opacity / 255);
            FxEdgeSoft8(DB^, SB, VA[K].Mode, C * VA[K].Opacity * P.Opacity / 255);
          end
          else if CmykMixCoupledMode(VA[K].Mode) then
          begin
            Take := Picked(Ws, VA[K].Mode, DA^, DB^, SA, SB);
            CoupledPixel8(DA^, SA, Take, Min(Cov, 255));
            CoupledPixel8(DB^, SB, Take, Min(Cov, 255));
          end
          else
          begin
            (* cmyk15: rounded as ImgLayerFx's PaintOuter8 (prec14) *)
            BlendPixelPsAt(DA^, SA, VA[K].Mode, Min(Cov, 255), X, Y);
            BlendPixelPsAt(DB^, SB, VA[K].Mode, Min(Cov, 255), X, Y);
          end;
        end;
        Inc(DA);
        Inc(DB);
      end;
    end;
  end;
end;

function Picked16(Ws: TWsBlender; Mode: TBlendMode; const DA, DB, SA, SB: TPixel16): Boolean;
var
  DV, SV, Res: TWsVec;
begin
  DV[0] := DA.R / 65535; DV[1] := DA.G / 65535; DV[2] := DA.B / 65535; DV[3] := DB.R / 65535;
  SV[0] := SA.R / 65535; SV[1] := SA.G / 65535; SV[2] := SA.B / 65535; SV[3] := SB.R / 65535;
  Ws.BlendVec(DV, SV, Mode, Res);
  Result := (Res[0] = SV[0]) and (Res[1] = SV[1]) and (Res[2] = SV[2]) and (Res[3] = SV[3]);
end;

function CI16(V: Int64): Word;
begin
  if V < 0 then Result := 0 else if V > 65535 then Result := 65535 else Result := V;
end;

procedure CoupledPixel16(var D: TPixel16; const S: TPixel16; Take: Boolean; Cov: Word);
var
  P: TPixel16;
begin
  P := S;
  if not Take then
  begin
    P.R := CI16(S.R + ((Int64(D.R) - S.R) * D.A) div 65535);
    P.G := CI16(S.G + ((Int64(D.G) - S.G) * D.A) div 65535);
    P.B := CI16(S.B + ((Int64(D.B) - S.B) * D.A) div 65535);
  end;
  BlendPixel16(D, P, bmNormal, Cov);
end;

function Px16(R, G, B: Double): TPixel16;
begin
  Result.R := ClampD65535(R * 65535);
  Result.G := ClampD65535(G * 65535);
  Result.B := ClampD65535(B * 65535);
  Result.A := 65535;
end;

procedure NeutralOuter16(Mode: TBlendMode; R, G, B, W: Double; Opacity: Byte; var D: TPixel16);
var
  S: TPixel16;
begin
  FxNeutralMix(Mode, R, G, B, W);
  S := Px16(R, G, B);
  if Opacity > 0 then BlendPixel16(D, S, Mode, Round(Opacity / 255 * 65535));
end;

procedure PaintOuter2x16(P: TLayerFxPass; PB: TLayerFxPass; A, B: TRaster16; const CR: TIntRect; Ws: TWsBlender;
  const Band: TFxSingleArray; BandW, BandL, BandT: Integer);
var
  VA, VB: TViews;
  WR, R: TIntRect;
  Sh: TFxSingleArray;
  HasAbs, HasFold, Lin: Boolean;
  K, X, Y, W, I, Cov: Integer;
  C, Cv: Double;
  E: TTri;
  SA, SB: TPixel16;
  DA, DB: PPixel16;
  Take: Boolean;
begin
  if not LayerFxViewRender(P, WR, Sh, HasAbs, HasFold, Lin) then Exit;
  VA := Views(P);
  VB := Views(PB);
  W := RectWidth(WR);
  R := IntersectIntRect(WR, CR);
  if RectIsEmpty(R) then Exit;
  for K := 0 to High(VA) do
  begin
    if not VA[K].Outer then Continue;
    for Y := R.Top to R.Bottom - 1 do
    begin
      DA := A.PixelPtr(R.Left - CR.Left, Y - CR.Top);
      DB := B.PixelPtr(R.Left - CR.Left, Y - CR.Top);
      for X := R.Left to R.Right - 1 do
      begin
        I := (Y - WR.Top) * W + (X - WR.Left);
        C := VA[K].Cov[I];
        if (C > 0) and VA[K].Band then
        begin
          Cv := 0;
          if Band <> nil then Cv := BandAt(Band, BandW, BandL, BandT, X, Y) * MaskAt(P.Mask, X, Y) * P.Opacity / 255
          else if (P.Styled16 <> nil) and (X >= P.SR.Left) and (X < P.SR.Right) and (Y >= P.SR.Top) and (Y < P.SR.Bottom) then
            Cv := P.Styled16.PixelPtr(X - P.SR.Left, Y - P.SR.Top)^.A / 65535 * MaskAt(P.Mask, X, Y) * P.Opacity / 255;
          if Cv >= 1 then C := 0 else C := Min(C / (1 - Cv), 1);
        end;
        Cov := Round(C * VA[K].Opacity * P.Opacity / 255 * 65535);
        if VA[K].Neutral and FillIsSpecial(VA[K].Mode) and (DA^.A = 65535) and (C * VA[K].Opacity > 0) then
        begin
          LayerColor(VA[K], VB[K], I, E);
          NeutralOuter16(VA[K].Mode, E[0, 0], E[0, 1], E[0, 2], C * VA[K].Opacity, P.Opacity, DA^);
          NeutralOuter16(VA[K].Mode, E[1, 0], E[1, 1], E[1, 2], C * VA[K].Opacity, P.Opacity, DB^);
        end
        else if Cov > 0 then
        begin
          if VA[K].Solid then SA := Px8To16(VA[K].Color)
          else SA := Px16(VA[K].Col[I * 3], VA[K].Col[I * 3 + 1], VA[K].Col[I * 3 + 2]);
          if VB[K].Solid then SB := Px8To16(VB[K].Color)
          else SB := Px16(VB[K].Col[I * 3], VB[K].Col[I * 3 + 1], VB[K].Col[I * 3 + 2]);
          SA.A := 65535;
          SB.A := 65535;
          if VA[K].Soft then
          begin
            FxEdgeSoft16(DA^, SA, VA[K].Mode, C * VA[K].Opacity * P.Opacity / 255);
            FxEdgeSoft16(DB^, SB, VA[K].Mode, C * VA[K].Opacity * P.Opacity / 255);
          end
          else if VA[K].Mode = bmDissolve then
          begin
            (* ---- cmyk15 ---- whole pixels where the position's threshold
               is below the coverage (ImgLayerFx's PaintOuter16) *)
            if DissolveKeep16(X, Y, Min(Cov, 65535)) then
            begin
              BlendPixel16(DA^, SA, bmNormal, 65535);
              BlendPixel16(DB^, SB, bmNormal, 65535);
            end;
            (* ---- end cmyk15 ---- *)
          end
          else if CmykMixCoupledMode(VA[K].Mode) then
          begin
            Take := Picked16(Ws, VA[K].Mode, DA^, DB^, SA, SB);
            CoupledPixel16(DA^, SA, Take, Min(Cov, 65535));
            CoupledPixel16(DB^, SB, Take, Min(Cov, 65535));
          end
          else
          begin
            BlendPixel16(DA^, SA, VA[K].Mode, Min(Cov, 65535));
            BlendPixel16(DB^, SB, VA[K].Mode, Min(Cov, 65535));
          end;
        end;
        Inc(DA);
        Inc(DB);
      end;
    end;
  end;
end;

{ ---------- apply ---------- }

const
  NoRect: TIntRect = (Left: 0; Top: 0; Right: 0; Bottom: 0);

procedure CmykMixApply8(PrepA, PrepB: TLayerFxPass; A, B: TRaster; const CR: TIntRect; Ws: TWsBlender;
  out PA, PB: TLayerFxPass; const Band: TFxSingleArray; BandW, BandL, BandT: Integer);
begin
  (* the passes, painting nothing (an empty rectangle) *)
  PA := LayerFxApply8(PrepA, A, NoRect);
  PB := LayerFxApply8(PrepB, B, NoRect);
  if RectIsEmpty(PA.TB) then Exit;
  PaintOuter2x8(PA, PB, A, B, CR, Ws, Band, BandW, BandL, BandT);
  if PA.Separate then
  begin
    PA.BR := IntersectIntRect(PA.SR, CR);
    PB.BR := PA.BR;
    if not RectIsEmpty(PA.BR) then
    begin
      PA.Backdrop := TRaster.Create(RectWidth(PA.BR), RectHeight(PA.BR));
      PA.Backdrop.CopyRect(A, IntRect(PA.BR.Left - CR.Left, PA.BR.Top - CR.Top,
        PA.BR.Right - CR.Left, PA.BR.Bottom - CR.Top), 0, 0);
      PB.Backdrop := TRaster.Create(RectWidth(PB.BR), RectHeight(PB.BR));
      PB.Backdrop.CopyRect(B, IntRect(PB.BR.Left - CR.Left, PB.BR.Top - CR.Top,
        PB.BR.Right - CR.Left, PB.BR.Bottom - CR.Top), 0, 0);
    end;
  end;
end;

procedure CmykMixApply16(PrepA, PrepB: TLayerFxPass; A, B: TRaster16; const CR: TIntRect; Ws: TWsBlender;
  out PA, PB: TLayerFxPass; const Band: TFxSingleArray; BandW, BandL, BandT: Integer);
begin
  PA := LayerFxApply16(PrepA, A, NoRect);
  PB := LayerFxApply16(PrepB, B, NoRect);
  if RectIsEmpty(PA.TB) then Exit;
  PaintOuter2x16(PA, PB, A, B, CR, Ws, Band, BandW, BandL, BandT);
  if PA.Separate then
  begin
    PA.BR := IntersectIntRect(PA.SR, CR);
    PB.BR := PA.BR;
    if not RectIsEmpty(PA.BR) then
    begin
      PA.Backdrop16 := TRaster16.Create(RectWidth(PA.BR), RectHeight(PA.BR));
      PA.Backdrop16.CopyRect(A, IntRect(PA.BR.Left - CR.Left, PA.BR.Top - CR.Top,
        PA.BR.Right - CR.Left, PA.BR.Bottom - CR.Top), 0, 0);
      PB.Backdrop16 := TRaster16.Create(RectWidth(PB.BR), RectHeight(PB.BR));
      PB.Backdrop16.CopyRect(B, IntRect(PB.BR.Left - CR.Left, PB.BR.Top - CR.Top,
        PB.BR.Right - CR.Left, PB.BR.Bottom - CR.Top), 0, 0);
    end;
  end;
end;

{ ---------- interior effects over the backdrop (ImgLayerFx SeparatePixel) ---------- }

procedure SeparatePixel2(P: TLayerFxPass; const VA, VB: TViews; const Sh: TFxSingleArray; I: Integer;
  const Lc: TTri; SA, M: Double; const Bd: TTri; BdA: Double; Ws: TWsBlender; out Res: TTri; out ResA: Double);
var
  K, T, Ch: Integer;
  Op, Fill, Paint, Cover, Alpha, W, D, Cv: Double;
  Full, Painted, Delta, Color, E, Bl, Own: TTri;
begin
  Op := P.Opacity / 255;
  Fill := P.Fx.FillOpacity / 255;
  if P.SpecFill then Fill := 1;
  Paint := SA * M * Op;
  Cover := Sh[I] * Op;
  Blend2(Ws, P.Mode, Bd, Lc, Full);
  for T := 0 to 1 do
    for Ch := 0 to 2 do
    begin
      Painted[T, Ch] := Bd[T, Ch] + Fill * (Full[T, Ch] - Bd[T, Ch]);
      Delta[T, Ch] := Paint * (Full[T, Ch] - Bd[T, Ch]);
    end;
  Alpha := Paint;
  Color := Lc;
  for K := 0 to High(VA) do
  begin
    if VA[K].Outer then Continue;
    W := VA[K].Cov[I] * VA[K].Opacity;
    if W <= 0 then Continue;
    if W > 1 then W := 1;
    if VA[K].Cut then
    begin
      Alpha := Alpha * (1 - W);
      for T := 0 to 1 do
        for Ch := 0 to 2 do Delta[T, Ch] := (1 - W) * Delta[T, Ch];
      Continue;
    end;
    LayerColor(VA[K], VB[K], I, E);
    Blend2(Ws, VA[K].Mode, Painted, E, Bl);
    Blend2(Ws, VA[K].Mode, Color, E, Own);
    if VA[K].AbsCov then Cv := Op else Cv := Cover;
    D := (1 - W) * Alpha + W * Cv;
    for T := 0 to 1 do
      for Ch := 0 to 2 do
      begin
        if D > 0 then Color[T, Ch] := ((1 - W) * Alpha * Color[T, Ch] + W * Cv * Own[T, Ch]) / D
        else Color[T, Ch] := Own[T, Ch];
        Delta[T, Ch] := (1 - W) * Delta[T, Ch] + W * Cv * (Bl[T, Ch] - Bd[T, Ch]);
        Painted[T, Ch] := (1 - W) * Painted[T, Ch] + W * Bl[T, Ch];
      end;
    Alpha := D;
  end;
  Alpha := EnsureRange(Alpha, 0, 1);
  if Alpha <= 0 then
  begin
    Res := Bd;
    ResA := BdA;
    Exit;
  end;
  ResA := Alpha + BdA * (1 - Alpha);
  for T := 0 to 1 do
    for Ch := 0 to 2 do
    begin
      Own[T, Ch] := (1 - BdA) * Color[T, Ch] + BdA * (Bd[T, Ch] + Delta[T, Ch] / Alpha);
      Res[T, Ch] := (Alpha * Own[T, Ch] + (1 - Alpha) * BdA * Bd[T, Ch]) / ResA;
    end;
end;

procedure CmykMixEnd8(PA, PB: TLayerFxPass; A, B: TRaster; const CR: TIntRect; Ws: TWsBlender);
var
  VA, VB: TViews;
  WR: TIntRect;
  Sh: TFxSingleArray;
  HasAbs, HasFold, Lin: Boolean;
  X, Y, W, I: Integer;
  SA, SB, BA, BB: TPixel;
  DA, DB: PPixel;
  Lc, Bd, Res: TTri;
  ResA: Double;
begin
  if not PA.Separate or (PA.Backdrop = nil) or (PA.Styled = nil) or (PB.Backdrop = nil) or (PB.Styled = nil) then Exit;
  if not LayerFxViewRender(PA, WR, Sh, HasAbs, HasFold, Lin) then Exit;
  VA := Views(PA);
  VB := Views(PB);
  W := RectWidth(WR);
  for Y := PA.BR.Top to PA.BR.Bottom - 1 do
  begin
    DA := A.PixelPtr(PA.BR.Left - CR.Left, Y - CR.Top);
    DB := B.PixelPtr(PA.BR.Left - CR.Left, Y - CR.Top);
    for X := PA.BR.Left to PA.BR.Right - 1 do
    begin
      SA := PA.Styled.PixelPtr(X - PA.OutL, Y - PA.OutT)^;
      SB := PB.Styled.PixelPtr(X - PB.OutL, Y - PB.OutT)^;
      I := (Y - WR.Top) * W + (X - WR.Left);
      if (SA.A <> 0) or AbsAt(VA, HasAbs, I) then
      begin
        BA := PA.Backdrop.PixelPtr(X - PA.BR.Left, Y - PA.BR.Top)^;
        BB := PB.Backdrop.PixelPtr(X - PB.BR.Left, Y - PB.BR.Top)^;
        Lc[0, 0] := SA.R / 255; Lc[0, 1] := SA.G / 255; Lc[0, 2] := SA.B / 255;
        Lc[1, 0] := SB.R / 255; Lc[1, 1] := SB.G / 255; Lc[1, 2] := SB.B / 255;
        Bd[0, 0] := BA.R / 255; Bd[0, 1] := BA.G / 255; Bd[0, 2] := BA.B / 255;
        Bd[1, 0] := BB.R / 255; Bd[1, 1] := BB.G / 255; Bd[1, 2] := BB.B / 255;
        SeparatePixel2(PA, VA, VB, Sh, I, Lc, SA.A / 255, MaskAt(PA.Mask, X, Y), Bd, BA.A / 255, Ws, Res, ResA);
        DA^ := MakePixel(ClampF255(Res[0, 0] * 255), ClampF255(Res[0, 1] * 255), ClampF255(Res[0, 2] * 255),
          ClampF255(ResA * 255));
        DB^ := MakePixel(ClampF255(Res[1, 0] * 255), ClampF255(Res[1, 1] * 255), ClampF255(Res[1, 2] * 255),
          ClampF255(ResA * 255));
      end;
      Inc(DA);
      Inc(DB);
    end;
  end;
end;

procedure CmykMixEnd16(PA, PB: TLayerFxPass; A, B: TRaster16; const CR: TIntRect; Ws: TWsBlender);
var
  VA, VB: TViews;
  WR: TIntRect;
  Sh: TFxSingleArray;
  HasAbs, HasFold, Lin: Boolean;
  X, Y, W, I: Integer;
  SA, SB, BA, BB: TPixel16;
  DA, DB: PPixel16;
  Lc, Bd, Res: TTri;
  ResA: Double;
begin
  if not PA.Separate or (PA.Backdrop16 = nil) or (PA.Styled16 = nil) or (PB.Backdrop16 = nil) or
    (PB.Styled16 = nil) then Exit;
  if not LayerFxViewRender(PA, WR, Sh, HasAbs, HasFold, Lin) then Exit;
  VA := Views(PA);
  VB := Views(PB);
  W := RectWidth(WR);
  for Y := PA.BR.Top to PA.BR.Bottom - 1 do
  begin
    DA := A.PixelPtr(PA.BR.Left - CR.Left, Y - CR.Top);
    DB := B.PixelPtr(PA.BR.Left - CR.Left, Y - CR.Top);
    for X := PA.BR.Left to PA.BR.Right - 1 do
    begin
      SA := PA.Styled16.PixelPtr(X - PA.OutL, Y - PA.OutT)^;
      SB := PB.Styled16.PixelPtr(X - PB.OutL, Y - PB.OutT)^;
      I := (Y - WR.Top) * W + (X - WR.Left);
      if (SA.A <> 0) or AbsAt(VA, HasAbs, I) then
      begin
        BA := PA.Backdrop16.PixelPtr(X - PA.BR.Left, Y - PA.BR.Top)^;
        BB := PB.Backdrop16.PixelPtr(X - PB.BR.Left, Y - PB.BR.Top)^;
        Lc[0, 0] := SA.R / 65535; Lc[0, 1] := SA.G / 65535; Lc[0, 2] := SA.B / 65535;
        Lc[1, 0] := SB.R / 65535; Lc[1, 1] := SB.G / 65535; Lc[1, 2] := SB.B / 65535;
        Bd[0, 0] := BA.R / 65535; Bd[0, 1] := BA.G / 65535; Bd[0, 2] := BA.B / 65535;
        Bd[1, 0] := BB.R / 65535; Bd[1, 1] := BB.G / 65535; Bd[1, 2] := BB.B / 65535;
        SeparatePixel2(PA, VA, VB, Sh, I, Lc, SA.A / 65535, MaskAt(PA.Mask, X, Y), Bd, BA.A / 65535, Ws, Res, ResA);
        DA^ := Px16(Res[0, 0], Res[0, 1], Res[0, 2]);
        DA^.A := ClampD65535(ResA * 65535);
        DB^ := Px16(Res[1, 0], Res[1, 1], Res[1, 2]);
        DB^.A := ClampD65535(ResA * 65535);
      end;
      Inc(DA);
      Inc(DB);
    end;
  end;
end;

{ ---------- the Inner Shadow over clipped layers (LayerFxOverClips8 / 16) ---------- }

procedure CmykMixOverClips8(PA, PB: TLayerFxPass; SA, SB: TRaster; const CR: TIntRect; Ws: TWsBlender);
var
  VA, VB: TViews;
  WR, BR: TIntRect;
  Sh: TFxSingleArray;
  HasAbs, HasFold, Lin: Boolean;
  X, Y, W, I: Integer;
  DA, DB: PPixel;
  C: TTri;
  ARel: Double;
begin
  if (PA = nil) or not PA.SkipOver or RectIsEmpty(PA.TB) then Exit;
  if not LayerFxViewRender(PA, WR, Sh, HasAbs, HasFold, Lin) then Exit;
  VA := Views(PA);
  VB := Views(PB);
  W := RectWidth(WR);
  BR := IntersectIntRect(IntersectIntRect(PA.TB, WR), CR);
  for Y := BR.Top to BR.Bottom - 1 do
  begin
    DA := SA.PixelPtr(BR.Left - CR.Left, Y - CR.Top);
    DB := SB.PixelPtr(BR.Left - CR.Left, Y - CR.Top);
    for X := BR.Left to BR.Right - 1 do
    begin
      if DA^.A <> 0 then
      begin
        I := (Y - WR.Top) * W + (X - WR.Left);
        C[0, 0] := DA^.R / 255; C[0, 1] := DA^.G / 255; C[0, 2] := DA^.B / 255;
        C[1, 0] := DB^.R / 255; C[1, 1] := DB^.G / 255; C[1, 2] := DB^.B / 255;
        CanvasPixel2(VA, VB, HasFold, I, 1, False, Ws, C, ARel, 2);
        DA^.R := ClampF255(C[0, 0] * 255); DA^.G := ClampF255(C[0, 1] * 255); DA^.B := ClampF255(C[0, 2] * 255);
        DB^.R := ClampF255(C[1, 0] * 255); DB^.G := ClampF255(C[1, 1] * 255); DB^.B := ClampF255(C[1, 2] * 255);
      end;
      Inc(DA);
      Inc(DB);
    end;
  end;
end;

procedure CmykMixOverClips16(PA, PB: TLayerFxPass; SA, SB: TRaster16; const CR: TIntRect; Ws: TWsBlender);
var
  VA, VB: TViews;
  WR, BR: TIntRect;
  Sh: TFxSingleArray;
  HasAbs, HasFold, Lin: Boolean;
  X, Y, W, I: Integer;
  DA, DB: PPixel16;
  C: TTri;
  ARel: Double;
begin
  if (PA = nil) or not PA.SkipOver or RectIsEmpty(PA.TB) then Exit;
  if not LayerFxViewRender(PA, WR, Sh, HasAbs, HasFold, Lin) then Exit;
  VA := Views(PA);
  VB := Views(PB);
  W := RectWidth(WR);
  BR := IntersectIntRect(IntersectIntRect(PA.TB, WR), CR);
  for Y := BR.Top to BR.Bottom - 1 do
  begin
    DA := SA.PixelPtr(BR.Left - CR.Left, Y - CR.Top);
    DB := SB.PixelPtr(BR.Left - CR.Left, Y - CR.Top);
    for X := BR.Left to BR.Right - 1 do
    begin
      if DA^.A <> 0 then
      begin
        I := (Y - WR.Top) * W + (X - WR.Left);
        C[0, 0] := DA^.R / 65535; C[0, 1] := DA^.G / 65535; C[0, 2] := DA^.B / 65535;
        C[1, 0] := DB^.R / 65535; C[1, 1] := DB^.G / 65535; C[1, 2] := DB^.B / 65535;
        CanvasPixel2(VA, VB, HasFold, I, 1, False, Ws, C, ARel, 2);
        DA^.R := W16(C[0, 0]); DA^.G := W16(C[0, 1]); DA^.B := W16(C[0, 2]);
        DB^.R := W16(C[1, 0]); DB^.G := W16(C[1, 1]); DB^.B := W16(C[1, 2]);
      end;
      Inc(DA);
      Inc(DB);
    end;
  end;
end;

end.
