unit ImgLabFx;

(*
  FMXPaint - layer effects of a Lab document drawn in Lab (lab14).

  A Lab document composites with Lab buffers (ImgLabStore: the R, G, B
  fields of a pixel hold the L, a and b codes, as Photoshop stores them).
  Its layer effects used to be drawn by ImgLayerFx on an RGB copy of the
  buffer, which clipped every colour outside sRGB and mixed the effects
  in RGB. Photoshop draws them in Lab, with the blend rules it uses for
  layers there (ImgWorkSpace, TLabBlender): each separable mode applies
  its formula to each of L, a and b (on the 0..255 codes at 8 bits), but
  Multiply and Screen act on L only and mix a and b as Overlay.

  ImgLayerFx mixes each of R, G, B on its own with those same formulas,
  so the effects are drawn in Lab by running it on stand-ins, as
  ImgCmykFx does for CMYK inks: R, G, B carry the L, a, b codes of the
  content, of the backdrop and of the effect colours. Coverage (shapes,
  blur, contours, distance, noise, bevel shading) does not depend on the
  colours. Where an effect is in Multiply or Screen (a drop shadow, a
  bevel's highlight and shadow by default) the effects are drawn twice:
  pass 0 with the effects' own modes gives L, pass 1 with Multiply and
  Screen replaced by Overlay gives a and b. Otherwise one pass gives all
  three.

  The effect colours: the descriptor's own Lab ('LbCl' colours: 'Clr ',
  bevel 'hglC' / 'sdwC', gradient stops) while the effect still has the
  colour read from it, else the colour's Lab. Gradients: Classic mixes
  the stops' Lab channel by channel with Photoshop's smoothness spline
  (ImgLabGrad.LabGradientAt, fitted in round 13 on a Photoshop-made Lab
  fill), given to ImgLayerFx as a dense Classic gradient; Stripes holds
  each stop's Lab; Perceptual, Linear and Smooth gradients are mixed in
  RGB (ImgLayerFx's tables) and taken to Lab, corrected so that every
  stop keeps its own Lab (no Photoshop-made Lab file with them was
  found); noise gradients come from ImgNoiseGrad's channels: the Lab
  model as Lab, RGB and HSB read as Adobe RGB (1998) (fitted on psd-tools
  gradients/noise-gradient-lab.psd, a Photoshop-made fill, within one
  code). Patterns are taken to Lab pixel by pixel.

  NO PHOTOSHOP REFERENCE: no Photoshop-made Lab file with layer effects
  was found (searched: psd-tools, Patchy, psd-zoo, kimageformats, Krita,
  py-aep, GitHub code search); the rules are the layer rules above,
  checked by Patchy's group-records/lab.psd (Multiply and Screen groups,
  max 0) for layers only.

  ---- lab15 ---- effects in Color and Luminosity: Photoshop's Lab
  definitions (ImgWorkSpace.TLabBlender) take a, b from the effect and L
  from below (Color), or the reverse (Luminosity); the effect is drawn as
  Normal in the pass of the channels it sets and left out of the other.
  Dissolve effects: as Normal (ImgLayerFx draws them so in RGB too).
  NO PHOTOSHOP REFERENCE (no Photoshop-made Lab file with effects).
  ---- end lab15 ----

  Not drawn this way (LabFxSupported False: the RGB copy as before):
  effects in Hue and Saturation (their Lab rule mixes a and b together,
  which the stand-ins cannot), Darker / Lighter Color and the modes
  Photoshop does not offer in Lab (Darken, Lighten, the dodges and burns
  but Linear, Difference, Exclusion, Subtract, Divide); an object in
  Dissolve; a shape's own stroke under colour / gradient / pattern
  overlays (ImgVecFill paints it in RGB).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgPsdDesc, ImgLabGrad;

type
  (* the prepared effects of one object (by object index) *)
  TLabFxEntry = record
    P0, P1: TLayerFxPass;   (* pass 0 (L, or all when P1 = nil), pass 1 (a, b) *)
    O0, O1: TImgObject;     (* the stand-in objects the passes were made from *)
  end;
  TLabFxEntries = array of TLabFxEntry;

  TLabFxSet = class
  public
    Items: TLabFxEntries;
    constructor Create(N: Integer);
    destructor Destroy; override;
    function Has(K: Integer): Boolean;
  end;

(* O's effects can be drawn in Lab *)
function LabFxSupported(O: TImgObject): Boolean;
(* the effects need a second pass for a and b (a Multiply / Screen effect) *)
function LabFxTwoPass(Fx: TLayerFx): Boolean;
(* the stand-in effects of Fx for Pass (0: L or all, 1: a and b); nil when
   not supported *)
function LabFxProxy(Fx: TLayerFx; Pass: Integer): TLayerFx;
(* the stand-in object of O for Pass (its effects replaced; free it) *)
function LabFxProxyObject(O: TImgObject; Pass: Integer): TImgObject;

(* ---- merging the two passes ---- *)
(* Buf := L from A, a and b from B, alpha from A *)
procedure LabFxMerge8(Buf, A, B: TRaster);
procedure LabFxMerge16(Buf, A, B: TRaster16);
(* a new raster: L of SA, a and b of SB *)
function LabFxStyled8(SA, SB: TRaster): TRaster;
function LabFxStyled16(SA, SB: TRaster16): TRaster16;

(* ---- colours ---- *)
(* the Lab codes (ImgLabStore's 8-bit encoding) of an RGB colour *)
function LabCodesOf(const C: TPixel): TPixel;

(* ---- content (also ImgLabFillX) ---- *)
(* gradient G (its PSD content descriptor D, or nil) in Lab: N + 1 entries
   along it (L 0..100, a, b) and their opacity (0..1) *)
procedure LabFxGradientTable(D: TPsdDesc; const G: TFxGradient; const Method: string; N: Integer;
  out T: TLabVecArr; out Al: TFxSingleArray);
(* pattern P with its pixels as Lab codes (a new raster) *)
function LabFxPatternCodes(P: TRaster): TRaster;

implementation

uses
  ImgPsdVector, ImgLabStore, ImgNoiseGrad;

const
  DenseN = 256;

{ ---------- TLabFxSet ---------- }

constructor TLabFxSet.Create(N: Integer);
var
  I: Integer;
begin
  inherited Create;
  SetLength(Items, N);
  for I := 0 to N - 1 do
  begin
    Items[I].P0 := nil;
    Items[I].P1 := nil;
    Items[I].O0 := nil;
    Items[I].O1 := nil;
  end;
end;

destructor TLabFxSet.Destroy;
var
  I: Integer;
begin
  for I := 0 to High(Items) do
  begin
    Items[I].P0.Free;
    Items[I].P1.Free;
    Items[I].O0.Free;
    Items[I].O1.Free;
  end;
  Items := nil;
  inherited Destroy;
end;

function TLabFxSet.Has(K: Integer): Boolean;
begin
  Result := (Self <> nil) and (K >= 0) and (K < Length(Items)) and (Items[K].P0 <> nil);
end;

{ ---------- modes ---------- }

(* the modes an effect is drawn with in Lab: those whose Lab rule is a
   formula on each channel (Multiply / Screen: Overlay on a and b) *)
function LabSepMode(M: TBlendMode): Boolean;
begin
  Result := M in [bmNormal, bmMultiply, bmScreen, bmOverlay, bmSoftLight, bmHardLight,
    bmVividLight, bmLinearLight, bmPinLight, bmHardMix, bmLinearBurn, bmAdd,
    bmColor, bmLuminosity, bmDissolve (* lab15 *)];
end;

(* ---- lab15 ---- Photoshop's Lab Luminosity takes L from the effect and
   a, b from below, Color the reverse (ImgWorkSpace.TLabBlender): Normal
   in the pass of the channels it sets, nothing (Off) in the other.
   Dissolve: ImgLayerFx draws a Dissolve effect as Normal (in RGB too: its
   pattern is not modelled), the same in both passes. *)
const
  OffOpacity = 1e-4; (* drawn (the same extents) but adds nothing *)

function ModeOff(M: TBlendMode; Pass: Integer): Boolean;
begin
  Result := ((Pass = 1) and (M = bmLuminosity)) or ((Pass = 0) and (M = bmColor));
end;
(* ---- end lab15 ---- *)

function ModeFor(M: TBlendMode; Pass: Integer): TBlendMode;
begin
  Result := M;
  if (Pass = 1) and ((M = bmMultiply) or (M = bmScreen)) then Result := bmOverlay;
  if (M = bmColor) or (M = bmLuminosity) then Result := bmNormal; (* lab15 *)
end;

function NeedsAB(M: TBlendMode): Boolean;
begin
  Result := (M = bmMultiply) or (M = bmScreen) or (M = bmColor) or (M = bmLuminosity); (* lab15 *)
end;

function EffectOk(E: TLayerEffect): Boolean;
begin
  Result := True;
  if not E.Enabled then Exit;
  Result := LabSepMode(E.Mode);
  if Result and (E.Kind = fxBevel) then Result := LabSepMode(E.HiMode) and LabSepMode(E.ShMode);
end;

function LabFxSupported(O: TImgObject): Boolean;
var
  Fx: TLayerFx;
  I: Integer;
  Over: Boolean;
  V: TVecShape;
begin
  Result := False;
  if (O = nil) or O.IsAdjustment then Exit;
  if O.BlendMode = bmDissolve then Exit;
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

function LabFxTwoPass(Fx: TLayerFx): Boolean;
var
  I: Integer;
  E: TLayerEffect;
begin
  Result := False;
  if Fx = nil then Exit;
  for I := 0 to Fx.Count - 1 do
  begin
    E := Fx[I];
    if not E.Enabled then Continue;
    if NeedsAB(E.Mode) or ((E.Kind = fxBevel) and (NeedsAB(E.HiMode) or NeedsAB(E.ShMode))) then
    begin
      Result := True;
      Exit;
    end;
  end;
end;

{ ---------- colours ---------- }

function LabCodesOf(const C: TPixel): TPixel;
begin
  Result := C;
  LabPxFromRgb8(Result);
  Result.A := C.A;
end;

function CodeL(L: Double): Byte;
begin
  Result := EnsureRange(Round(EnsureRange(L, 0, 100) * 2.55), 0, 255);
end;

function CodeAB(V: Double): Byte;
begin
  Result := EnsureRange(Round(V + 128), 0, 255);
end;

function DescLabOf(C: TPsdDesc; out L, A, B: Double): Boolean;
begin
  Result := (C <> nil) and (C.ClassId = 'LbCl');
  if not Result then Exit;
  L := EnsureRange(C.GetNum('Lmnc', 0), 0, 100);
  A := EnsureRange(C.GetNum('A   ', 0), -128, 127);
  B := EnsureRange(C.GetNum('B   ', 0), -128, 127);
end;

function Near(const A, B: TPixel): Boolean;
begin
  Result := (Abs(A.R - B.R) <= 3) and (Abs(A.G - B.G) <= 3) and (Abs(A.B - B.B) <= 3);
end;

(* the codes of descriptor colour C when it is Lab and still the colour Cur *)
function DescCodes(C: TPsdDesc; const Cur: TPixel; out P: TPixel): Boolean;
var
  L, A, B: Double;
  Q: TPixel;
begin
  Result := DescLabOf(C, L, A, B);
  if not Result then Exit;
  P := MakePixel(CodeL(L), CodeAB(A), CodeAB(B));
  Q := P;
  LabPxToRgb8(Q);
  Result := Near(Q, Cur);
end;

function ProxyColor(D: TPsdDesc; const Key: string; const Cur: TPixel): TPixel;
var
  C: TPsdDesc;
begin
  C := nil;
  if D <> nil then C := D.GetObj(Key);
  if not DescCodes(C, Cur, Result) then Result := LabCodesOf(Cur);
  Result.A := 255;
end;

{ ---------- gradients ---------- }

function MixedInRgb(const G: TFxGradient; const Method: string): Boolean;
begin
  Result := G.Noise or (Method = 'Perc') or (Method = 'Lnr ') or (Method = 'Smoo');
end;

(* Lab (L 0..100, a, b) of the codes P *)
procedure CodesToLab(const P: TPixel; out V: TLabVec);
begin
  V[0] := P.R / 2.55;
  V[1] := P.G - 128;
  V[2] := P.B - 128;
end;

procedure DenseFrom(const G: TFxGradient; out DG: TFxGradient);
var
  I: Integer;
begin
  DG.Name := G.Name;
  DG.Smooth := 0;
  DG.Noise := False;
  SetLength(DG.Stops, DenseN + 1);
  SetLength(DG.Alphas, 0);
  for I := 0 to DenseN do
  begin
    DG.Stops[I].Loc := Round(I * 4096 / DenseN);
    DG.Stops[I].Mid := 50;
  end;
end;

{ ---------- noise gradients ---------- }

(* Adobe RGB (1998) to Lab (D50): Photoshop reads the RGB and HSB noise of
   a Lab document in that space (fitted on psd-tools
   gradients/noise-gradient-lab.psd, Photoshop-made: sRGB is 10 L codes
   off, Adobe RGB within one) *)
function LabF(T: Double): Double;
begin
  if T > 216 / 24389 then Result := Power(T, 1 / 3) else Result := (24389 / 27 * T + 16) / 116;
end;

procedure AdobeToLab(R, G, B: Double; out V: TLabVec);
const
  Gam = 563 / 256;
var
  X, Y, Z, Fx, Fy, Fz: Double;
begin
  R := Power(EnsureRange(R, 0, 1), Gam);
  G := Power(EnsureRange(G, 0, 1), Gam);
  B := Power(EnsureRange(B, 0, 1), Gam);
  X := 0.6097559 * R + 0.2052401 * G + 0.1492240 * B;
  Y := 0.3111242 * R + 0.6256560 * G + 0.0632197 * B;
  Z := 0.0194811 * R + 0.0608902 * G + 0.7448387 * B;
  Fx := LabF(X / 0.9642);
  Fy := LabF(Y);
  Fz := LabF(Z / 0.8249);
  V[0] := EnsureRange(116 * Fy - 16, 0, 100);
  V[1] := EnsureRange(500 * (Fx - Fy), -128, 127);
  V[2] := EnsureRange(200 * (Fy - Fz), -128, 127);
end;

procedure HsbToRgb01(H, S, Br: Double; out R, G, B: Double);
var
  I: Integer;
  Fr, P, Q, T: Double;
begin
  H := H - 360 * Floor(H / 360);
  H := H / 60;
  I := Trunc(H);
  Fr := H - I;
  P := Br * (1 - S);
  Q := Br * (1 - S * Fr);
  T := Br * (1 - S * (1 - Fr));
  case I mod 6 of
    0: begin R := Br; G := T; B := P; end;
    1: begin R := Q; G := Br; B := P; end;
    2: begin R := P; G := Br; B := T; end;
    3: begin R := P; G := Q; B := Br; end;
    4: begin R := T; G := P; B := Br; end;
  else
    begin R := Br; G := P; B := Q; end;
  end;
end;

(* the noise ramp in Lab: the model's channels (ImgNoiseGrad, drawn as
   RGB to keep them unconverted), Lab as they are, RGB and HSB through
   Adobe RGB *)
procedure NoiseLab(const G: TFxGradient; N: Integer; var T: TLabVecArr; var Al: TFxSingleArray);
var
  NT: TNoiseTable;
  I, K: Integer;
  R, Gg, B: Double;
begin
  NoiseGradientTable(G.NSeed, G.NRough, NoiseModelRGB, G.NRestrict, G.NTransp, G.NMin, G.NMax, NT);
  for I := 0 to N do
  begin
    K := EnsureRange(Round(I * (NoiseEntries - 1) / N), 0, NoiseEntries - 1);
    R := NT[K * 4];
    Gg := NT[K * 4 + 1];
    B := NT[K * 4 + 2];
    case G.NModel of
      NoiseModelLab:
        begin
          T[I][0] := R * 100;
          T[I][1] := Gg * 255 - 128;
          T[I][2] := B * 255 - 128;
        end;
      NoiseModelHSB:
        begin
          HsbToRgb01(R * 360, Gg, B, R, Gg, B);
          AdobeToLab(R, Gg, B, T[I]);
        end;
    else
      AdobeToLab(R, Gg, B, T[I]);
    end;
    Al[I] := NT[K * 4 + 3];
  end;
end;

{ ---------- gradients ---------- }

procedure LabFxGradientTable(D: TPsdDesc; const G: TFxGradient; const Method: string; N: Integer;
  out T: TLabVecArr; out Al: TFxSingleArray);
var
  Gd, L, C: TPsdDesc;
  Items: array of TPsdDesc;
  I, M, K, Ch: Integer;
  Codes: array of TPixel;
  Stops: TLabStopArr;
  RT: TFxSingleArray;
  V: TLabVec;
  Q: TPixel;
  Corr: array of TLabVec;
  Z, U, Dl: Double;
  Zs: array of Double;
  St: TLabStop;
begin
  T := nil;
  Al := nil;
  SetLength(T, N + 1);
  SetLength(Al, N + 1);
  for I := 0 to N do Al[I] := 1;
  if G.Noise then
  begin
    NoiseLab(G, N, T, Al);
    Exit;
  end;
  Items := nil;
  M := 0;
  Gd := nil;
  if D <> nil then Gd := D.GetObj('Grad');
  if Gd <> nil then
  begin
    L := Gd.GetList('Clrs');
    if L <> nil then
      for I := 0 to L.Count - 1 do
        if L[I].Kind = dkObject then
        begin
          SetLength(Items, M + 1);
          Items[M] := L[I];
          Inc(M);
        end;
  end;
  SetLength(Codes, Length(G.Stops));
  for I := 0 to High(G.Stops) do
  begin
    C := nil;
    if (M = Length(G.Stops)) and (Items[I].GetEnum('Type', 'UsrS') = 'UsrS') then C := Items[I].GetObj('Clr ');
    if not DescCodes(C, G.Stops[I].Color, Codes[I]) then Codes[I] := LabCodesOf(G.Stops[I].Color);
  end;
  if Length(G.Stops) = 0 then Exit;
  if Method = 'GIMs' then
  begin
    (* Stripes: each stop's own colour from its location on (ImgCmykGrad) *)
    for I := 0 to N do
    begin
      K := 0;
      for M := 0 to High(G.Stops) do
        if I / N * 4096 >= G.Stops[M].Loc - 1e-6 then K := M;
      CodesToLab(Codes[K], T[I]);
    end;
    Exit;
  end;
  if not MixedInRgb(G, Method) then
  begin
    (* Classic: the stops' Lab mixed channel by channel (ImgLabGrad) *)
    SetLength(Stops, Length(G.Stops));
    for I := 0 to High(G.Stops) do
    begin
      Stops[I].Loc := G.Stops[I].Loc;
      Stops[I].Mid := G.Stops[I].Mid;
      CodesToLab(Codes[I], Stops[I].Lab);
    end;
    (* sorted by location (stable) *)
    for I := 1 to High(Stops) do
    begin
      K := I;
      while (K > 0) and (Stops[K - 1].Loc > Stops[K].Loc) do
      begin
        St := Stops[K];
        Stops[K] := Stops[K - 1];
        Stops[K - 1] := St;
        Dec(K);
      end;
    end;
    for I := 0 to N do LabGradientAt(Stops, G.Smooth, I / N, T[I]);
    Exit;
  end;
  (* mixed in RGB (Perceptual, Linear, Smooth), taken to Lab; each stop
     moved onto its own Lab, the move spread between the stops *)
  FxGradientTable(G, Method, N, RT);
  for I := 0 to N do
  begin
    Q := MakePixel(EnsureRange(Round(RT[I * 4] * 255), 0, 255), EnsureRange(Round(RT[I * 4 + 1] * 255), 0, 255),
      EnsureRange(Round(RT[I * 4 + 2] * 255), 0, 255));
    CodesToLab(LabCodesOf(Q), T[I]);
    Al[I] := EnsureRange(RT[I * 4 + 3], 0, 1);
  end;
  M := Length(G.Stops);
  SetLength(Corr, M);
  SetLength(Zs, M);
  for K := 0 to M - 1 do
  begin
    Zs[K] := EnsureRange(G.Stops[K].Loc / 4096, 0, 1);
    CodesToLab(Codes[K], V);
    CodesToLab(LabCodesOf(G.Stops[K].Color), Corr[K]);
    for Ch := 0 to 2 do Corr[K][Ch] := V[Ch] - Corr[K][Ch];
  end;
  for I := 0 to N do
  begin
    Z := I / N;
    for Ch := 0 to 2 do
    begin
      if Z <= Zs[0] then Dl := Corr[0][Ch]
      else if Z >= Zs[M - 1] then Dl := Corr[M - 1][Ch]
      else
      begin
        K := 0;
        while (K < M - 2) and (Z >= Zs[K + 1]) do Inc(K);
        if Zs[K + 1] - Zs[K] > 1e-12 then U := (Z - Zs[K]) / (Zs[K + 1] - Zs[K]) else U := 1;
        Dl := Corr[K][Ch] + U * (Corr[K + 1][Ch] - Corr[K][Ch]);
      end;
      T[I][Ch] := T[I][Ch] + Dl;
    end;
  end;
end;

procedure ProxyGradient(D: TPsdDesc; var G: TFxGradient; var Method: string);
var
  I: Integer;
  DG: TFxGradient;
  T: TLabVecArr;
  Al: TFxSingleArray;
begin
  if (Method = 'GIMs') and not G.Noise then
  begin
    (* Stripes: each stop's own colour, unchanged *)
    LabFxGradientTable(D, G, 'GIMs', 4096, T, Al);
    for I := 0 to High(G.Stops) do
      G.Stops[I].Color := MakePixel(CodeL(T[EnsureRange(G.Stops[I].Loc, 0, 4096)][0]),
        CodeAB(T[EnsureRange(G.Stops[I].Loc, 0, 4096)][1]), CodeAB(T[EnsureRange(G.Stops[I].Loc, 0, 4096)][2]));
    Exit;
  end;
  LabFxGradientTable(D, G, Method, DenseN, T, Al);
  DenseFrom(G, DG);
  if MixedInRgb(G, Method) then
  begin
    SetLength(DG.Alphas, DenseN + 1);
    for I := 0 to DenseN do
    begin
      DG.Alphas[I].Loc := DG.Stops[I].Loc;
      DG.Alphas[I].Mid := 50;
      DG.Alphas[I].Opacity := Al[I] * 100;
    end;
  end
  else
    DG.Alphas := G.Alphas;
  for I := 0 to DenseN do
    DG.Stops[I].Color := MakePixel(CodeL(T[I][0]), CodeAB(T[I][1]), CodeAB(T[I][2]));
  G := DG;
  Method := 'Gcls';
end;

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

function LabFxPatternCodes(P: TRaster): TRaster;
var
  I: Integer;
  Q: PPixel;
  A: Byte;
begin
  Result := P.Clone;
  if Result.Width * Result.Height = 0 then Exit;
  Q := Result.PixelPtr(0, 0);
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    A := Q^.A;
    LabPxFromRgb8(Q^);
    Q^.A := A;
    Inc(Q);
  end;
end;

function LabFxProxy(Fx: TLayerFx; Pass: Integer): TLayerFx;
var
  I, P: Integer;
  E: TLayerEffect;
  D: TPsdDesc;
  T: TRaster;
begin
  Result := nil;
  if Fx = nil then Exit;
  for I := 0 to Fx.Count - 1 do
    if not EffectOk(Fx[I]) then Exit;
  Result := Fx.Clone;
  for I := 0 to Result.Count - 1 do
  begin
    E := Result[I];
    (* ---- lab15 ---- *)
    if ModeOff(E.Mode, Pass) then E.Opacity := OffOpacity;
    if E.Kind = fxBevel then
    begin
      if ModeOff(E.HiMode, Pass) then E.HiOpacity := OffOpacity;
      if ModeOff(E.ShMode, Pass) then E.ShOpacity := OffOpacity;
    end;
    (* ---- end lab15 ---- *)
    E.Mode := ModeFor(E.Mode, Pass);
    if E.Kind = fxBevel then
    begin
      E.HiMode := ModeFor(E.HiMode, Pass);
      E.ShMode := ModeFor(E.ShMode, Pass);
    end;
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
      E.Color := ProxyColor(D, 'Clr ', E.Color);
      if E.Kind = fxBevel then
      begin
        E.HiColor := ProxyColor(D, 'hglC', E.HiColor);
        E.ShColor := ProxyColor(D, 'sdwC', E.ShColor);
      end;
      if UsesGradient(E) then ProxyGradient(D, E.Gradient, E.Method);
      if UsesPattern(E) and (E.Pattern <> nil) then
      begin
        T := LabFxPatternCodes(E.Pattern);
        E.Pattern.Free;
        E.Pattern := T;
      end;
    finally
      D.Free;
    end;
  end;
  Result.DropCache;
end;

function LabFxProxyObject(O: TImgObject; Pass: Integer): TImgObject;
var
  F: TLayerFx;
begin
  Result := nil;
  F := LabFxProxy(ObjFx(O), Pass);
  if F = nil then Exit;
  try
    Result := O.Clone;
    EnsureObjFx(Result).Assign(F);
    ObjFx(Result).DropCache;
  finally
    F.Free;
  end;
end;

{ ---------- merging ---------- }

(* ---- lab15 ---- a pass that leaves an effect out (Color, Luminosity)
   has less alpha where nothing was below: there the other pass's values
   fill the rest of the alpha *)
function FillCh(V, Av, W, Aw: Double): Double;
begin
  if Aw <= 0 then Result := V else Result := (V * Av + W * (Aw - Av)) / Aw;
end;

procedure MergePx8(var P: TPixel; const PA, PB: TPixel);
begin
  P.R := PA.R;
  P.G := PB.G;
  P.B := PB.B;
  P.A := PA.A;
  if PA.A > PB.A then
  begin
    P.G := Round(FillCh(PB.G, PB.A, PA.G, PA.A));
    P.B := Round(FillCh(PB.B, PB.A, PA.B, PA.A));
  end
  else if PB.A > PA.A then
  begin
    P.R := Round(FillCh(PA.R, PA.A, PB.R, PB.A));
    P.A := PB.A;
  end;
end;

procedure MergePx16(var P: TPixel16; const PA, PB: TPixel16);
begin
  P.R := PA.R;
  P.G := PB.G;
  P.B := PB.B;
  P.A := PA.A;
  if PA.A > PB.A then
  begin
    P.G := Round(FillCh(PB.G, PB.A, PA.G, PA.A));
    P.B := Round(FillCh(PB.B, PB.A, PA.B, PA.A));
  end
  else if PB.A > PA.A then
  begin
    P.R := Round(FillCh(PA.R, PA.A, PB.R, PB.A));
    P.A := PB.A;
  end;
end;
(* ---- end lab15 ---- *)

procedure LabFxMerge8(Buf, A, B: TRaster);
var
  I: Integer;
  P, PA, PB: PPixel;
begin
  if Buf.Width * Buf.Height = 0 then Exit;
  P := Buf.PixelPtr(0, 0);
  PA := A.PixelPtr(0, 0);
  PB := B.PixelPtr(0, 0);
  for I := 0 to Buf.Width * Buf.Height - 1 do
  begin
    MergePx8(P^, PA^, PB^); (* lab15 *)
    Inc(P);
    Inc(PA);
    Inc(PB);
  end;
end;

procedure LabFxMerge16(Buf, A, B: TRaster16);
var
  I: Integer;
  P, PA, PB: PPixel16;
begin
  if Buf.Width * Buf.Height = 0 then Exit;
  P := Buf.PixelPtr(0, 0);
  PA := A.PixelPtr(0, 0);
  PB := B.PixelPtr(0, 0);
  for I := 0 to Buf.Width * Buf.Height - 1 do
  begin
    MergePx16(P^, PA^, PB^); (* lab15 *)
    Inc(P);
    Inc(PA);
    Inc(PB);
  end;
end;

function LabFxStyled8(SA, SB: TRaster): TRaster;
begin
  Result := SA.Clone;
  LabFxMerge8(Result, SA, SB);
end;

function LabFxStyled16(SA, SB: TRaster16): TRaster16;
begin
  Result := SA.Clone;
  LabFxMerge16(Result, SA, SB);
end;

end.
