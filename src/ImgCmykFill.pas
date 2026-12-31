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
    midpoints and the smoothness (cmyk14: pat13's Catmull-Rom rule), as the RGB Classic mixes
    R, G and B (ImgLayerFx StopsAt; turning stops tested on the inks).
    The place along the gradient comes from ImgVecFill itself: the layer
    drawn again with a black-to-white ramp, whose value is the position.
    Patchy cmyk-render smart-gradient-16 (a linear gradient made in
    CMYK, its fill stored without pixels) then matches Photoshop's merged
    image. (cmyk14) With the Classic rule of round 13 (midpoints mapped
    linearly to half way, Catmull-Rom smoothness) psd-tools
    4x4_8bit_cmyk / 4x4_16bit_cmyk match too (max 3 / 1 of 255; with the
    old power-curve midpoint they were 37 / 36 off, which had been put
    down to a conversion from RGB), so gradient fills drawn here no
    longer carry a reason;
  - a shape's own stroke of a solid colour: its inks, mixed with the
    fill's by the share of the stroke in each pixel (cmyk13: the fill and
    the stroke each drawn alone, the stroke over the fill by their alpha).
  cmyk13 (ImgCmykGrad):
  - Stripes ('GIMs'): each stop's inks held from its location on;
  - Perceptual, Linear, Smooth and noise gradients: mixed in RGB and
    separated through the file's profile (once it is known:
    CmykFillRecolour), corrected so that each stop keeps its own inks
    (Photoshop's noise gradient in a CMYK file round-trips through the
    profile: psd-tools gradients/noise-gradient-cmyk; no Photoshop file
    checks the other three, so they are named with a reason);
  - a pattern stored in CMYK (ImgLayerFxPsd registers its inks): drawn
    twice with stand-ins (R G B = stored C M Y, then K);
  - a stroke of any of these over a fill of any of these (Perceptual,
    Linear, Smooth and noise excepted): the stroke over the fill with each
    one's own alpha (each drawn alone), so a fill that is not opaque
    under the stroke is right too.
  Other content (colours given in RGB / Lab / HSB, a pattern stored in
  another mode) keeps inks rebuilt from RGB, as before.

  The RGB pixels are then the inks converted through the file's ICC
  transform (CmykFillRecolour, once the document's working space is
  known), as the file's own CMYK layers are when they are read.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgPsdVector, ImgCmykPlane,
  ImgCmykGrad; (* cmyk13 *)

type
  (* a plane drawn here: its RGB pixels still to be converted from it *)
  TCmykFillPlane = class(TCmykPlane)
  public
    NeedRgb: Boolean;
    (* ---- cmyk13 ---- a gradient mixed as light (ImgCmykGrad): its inks
       need the document's profile, so they are worked out with the RGB
       pixels (CmykFillRecolour) from the place along the gradient of each
       pixel (Z, -1 = none) *)
    Mixed: Boolean;
    MixG: TFxGradient;
    MixMethod: string;
    MixStopInks: TCmykInkArr;
    MixZ: TFxSingleArray;
    (* ---- end cmyk13 ---- *)
    (* ---- cmyk14 ---- a stroke mixed as light (MixS: MixGS, ...), and a
       fill and a stroke both drawn (MixBoth): each one's alpha (MixFa,
       MixSa) and the inks of the one not mixed as light (MixFixed, 4 a
       pixel, 1 = full ink) *)
    MixF, MixS, MixBoth: Boolean;
    MixGS: TFxGradient;
    MixMethodS: string;
    MixStopInksS: TCmykInkArr;
    MixZS, MixFa, MixSa, MixFixed: TFxSingleArray;
    (* ---- end cmyk14 ---- *)
  end;

(* ImgVecFill (a CMYK file): O was just drawn by RenderVecFill(O, V, OX,
   OY, Fill, Stroke, ..., Canvas, GradBox, PatAX, PatAY, Hi) from the
   content in Keep; gives it the inks of that content where it can *)
function CmykFillInks(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi: Boolean; const Keep: TBytes; var Reasons: string): Boolean;

(* ImgPsd, after the document's CMYK working space is set: the RGB pixels
   of the objects drawn here, from their inks through the file's profile *)
(* ---- cmyk13 ---- a 'vstk' block's (a frame's stroke) colour inks;
   False when its content is not a CMYK colour *)
function CmykStrokeColourInk(const Vstk: TBytes; out Ink: TCmykInk): Boolean;
(* ---- end cmyk13 ---- *)
procedure CmykFillRecolour(Doc: TImgDocument);

type
  TCmykInk = ImgCmykGrad.TCmykInk; (* C, M, Y, K ink 0..1 (1 = full ink); cmyk13: ImgCmykGrad's *)
  TCmykInkArr = ImgCmykGrad.TCmykInkArr;

(* tests: the inks of a Classic gradient with stop inks Inks at Z (0..1) *)
procedure CmykGradientInkAt(const G: TFxGradient; const Inks: TCmykInkArr; Z: Double; out Ink: TCmykInk);

implementation

uses
  ImgPsdDesc, ImgPsdLayers, ImgVecFill, ImgCmyk, ImgFxStroke,
  ImgWorkSpace; (* cmyk13 *)

const
  (* cmyk13 *)
  MixReason = 'Perceptual, Linear and Smooth gradient fills in CMYK files: mixed as in RGB and separated (no Photoshop reference)';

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

(* ---- cmyk14 ---- the Classic rule of ImgLayerFx (pat13) on the inks:
   the midpoint maps each side of it linearly to half way; with
   smoothness, each ink is a cubic Hermite curve between its stops whose
   tangents are Catmull-Rom's pulled towards the chord by the smoothness
   (ImgFxStroke.FxClassicValue), held to the segment's two values *)
function MidMap(U: Double; Mid: Integer): Double;
var
  M: Double;
begin
  U := EnsureRange(U, 0, 1);
  if (Mid <> 50) and (Mid > 0) and (Mid < 100) then
  begin
    M := Mid / 100;
    if U <= M then U := U / (2 * M) else U := 0.5 + (U - M) / (2 * (1 - M));
  end;
  Result := U;
end;

procedure CmykGradientInkAt(const G: TFxGradient; const Inks: TCmykInkArr; Z: Double; out Ink: TCmykInk);
var
  I, N, K, C: Integer;
  U, X0, X1, S, Prev, Next: Double;
begin
  N := Min(Length(G.Stops), Length(Inks));
  for C := 0 to 3 do Ink[C] := 0;
  if N = 0 then Exit;
  S := EnsureRange(G.Smooth / 100, 0, 1);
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
  U := MidMap(U, G.Stops[K + 1].Mid);
  for C := 0 to 3 do
  begin
    if S > 0 then
    begin
      if K > 0 then Prev := Inks[K][C] - Inks[K - 1][C] else Prev := 0;
      if K + 2 <= N - 1 then Next := Inks[K + 2][C] - Inks[K + 1][C] else Next := 0;
      Ink[C] := FxClassicValue(Inks[K][C], Inks[K + 1][C], Prev, Next, U, S);
    end
    else
      Ink[C] := Inks[K][C] + U * (Inks[K + 1][C] - Inks[K][C]);
    Ink[C] := EnsureRange(Ink[C], 0, 1);
  end;
end;
(* ---- end cmyk14 ---- *)

{ ---------- drawing ---------- }

(* the object drawn again with proxy content: Hi's red channel (0..1) at
   each pixel, and its alpha *)
type
  TProbe = record
    L, T, W, H: Integer;
    V, A: TFxSingleArray;
    VG, VB: TFxSingleArray; (* cmyk13: green and blue *)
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
    SetLength(P.VG, P.W * P.H);
    SetLength(P.VB, P.W * P.H);
    for Y := 0 to P.H - 1 do
    begin
      Q := H.PixelPtr(0, Y);
      for X := 0 to P.W - 1 do
      begin
        I := Y * P.W + X;
        P.V[I] := Q^.R / 65535;
        P.VG[I] := Q^.G / 65535;
        P.VB[I] := Q^.B / 65535;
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

(* ---- cmyk14 ---- the probe's alpha at document pixel (DX, DY) *)
function ProbeAlpha(const P: TProbe; DX, DY: Integer): Double;
begin
  if (DX - P.L >= 0) and (DY - P.T >= 0) and (DX - P.L < P.W) and (DY - P.T < P.H) then
    Result := P.A[(DY - P.T) * P.W + (DX - P.L)]
  else
    Result := 0;
end;

(* ---- cmyk13 ---- the inks of a fill's or a stroke's content at every
   pixel: a colour, a gradient (Classic, Stripes; mixed as light: worked
   out later, CmykFillRecolour) or a pattern with its own CMYK inks *)
type
  TContentInks = record
    Kind: Integer;           (* 0 colour, 1 Classic, 2 Stripes, 3 mixed as light, 4 pattern *)
    Ink: TCmykInk;
    G: TFxGradient;
    Method: string;
    Inks: TCmykInkArr;
    Pos: TProbe;             (* the place along the gradient (R) *)
    PA, PB: TProbe;          (* a pattern drawn with its stored C M Y as R G B, and K *)
  end;

const
  CkColour = 0;
  CkClassic = 1;
  CkStripes = 2;
  CkMixed = 3;
  CkPattern = 4;

(* E drawn alone (as the fill, or as the stroke when IsStroke) *)
function ProbeContent(V: TVecShape; OX, OY: Integer; E: TLayerEffect; IsStroke: Boolean;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect; PatAX, PatAY: Double;
  out P: TProbe): Boolean;
begin
  if IsStroke then
    Result := Probe(V, OX, OY, nil, E, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, P)
  else
    Result := Probe(V, OX, OY, E, nil, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, P);
end;

(* a pattern of stand-in colours: R G B = the stored C M Y (Channel 0) or
   K (Channel 1), from the pattern's registered inks *)
function PatternProxy(P: TRaster; Channel: Integer): TRaster;
var
  I: Integer;
  St: TFxSingleArray;
  function B(V: Double): Byte;
  begin
    B := EnsureRange(Round(V * 255), 0, 255);
  end;
begin
  St := CmykPatternStored(P, nil);
  Result := TRaster.Create(P.Width, P.Height);
  for I := 0 to P.Width * P.Height - 1 do
  begin
    if Channel = 0 then Result.Data[I] := MakePixel(B(St[I * 4]), B(St[I * 4 + 1]), B(St[I * 4 + 2]))
    else Result.Data[I] := MakePixel(B(St[I * 4 + 3]), B(St[I * 4 + 3]), B(St[I * 4 + 3]));
    Result.Data[I].A := P.Data[I].A;
  end;
end;

function PrepContent(E: TLayerEffect; D: TPsdDesc; IsStroke: Boolean; V: TVecShape; OX, OY: Integer;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect; PatAX, PatAY: Double;
  out CI: TContentInks): Boolean;
var
  PE: TLayerEffect;
  Ch: Integer;
begin
  Result := False;
  CI.Inks := nil;
  case E.Kind of
    fxColorOverlay:
      begin
        if not DescInk(D.GetObj('Clr '), CI.Ink) then Exit;
        CI.Kind := CkColour;
      end;
    fxGradientOverlay:
      begin
        if not E.Gradient.Noise and not GradientInks(D, CI.Inks) then Exit;
        if not E.Gradient.Noise and (Length(CI.Inks) <> Length(E.Gradient.Stops)) then Exit;
        CI.G := E.Gradient;
        CI.Method := E.Method;
        if CmykGradMixedInRgb(E.Gradient, E.Method) then CI.Kind := CkMixed
        else if E.Method = 'GIMs' then CI.Kind := CkStripes
        else if (E.Method = 'Gcls') or (E.Method = '') then CI.Kind := CkClassic
        else Exit;
        (* the place along the gradient: a black-to-white ramp drawn the
           same way *)
        PE := E.Clone;
        try
          PE.Gradient := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
          PE.Gradient.Smooth := 0;
          SetLength(PE.Gradient.Alphas, 0);
          PE.Method := 'Gcls';
          if not ProbeContent(V, OX, OY, PE, IsStroke, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY,
            CI.Pos) then Exit;
        finally
          PE.Free;
        end;
      end;
    fxPatternOverlay:
      begin
        (* only a pattern Photoshop stored in CMYK: one of another mode is
           converted by Photoshop, as the RGB pixels are here *)
        if (E.Pattern = nil) or not CmykPatternHasInks(E.Pattern) then Exit;
        CI.Kind := CkPattern;
        for Ch := 0 to 1 do
        begin
          PE := E.Clone;
          try
            PE.Pattern.Free;
            PE.Pattern := PatternProxy(E.Pattern, Ch);
            if Ch = 0 then
            begin
              if not ProbeContent(V, OX, OY, PE, IsStroke, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY,
                CI.PA) then Exit;
            end
            else if not ProbeContent(V, OX, OY, PE, IsStroke, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY,
              CI.PB) then Exit;
          finally
            PE.Free;
          end;
        end;
      end;
  else
    Exit;
  end;
  Result := True;
end;

(* the content's ink at document pixel (DX, DY); False: none (mixed) *)
function ContentInkAt(const CI: TContentInks; DX, DY: Integer; out Ink: TCmykInk): Boolean;
var
  Z, C, M, Y, K: Double;
  I: Integer;
begin
  Result := True;
  case CI.Kind of
    CkColour: Ink := CI.Ink;
    CkClassic:
      begin
        ProbeAt(CI.Pos, DX, DY, Z);
        CmykGradientInkAt(CI.G, CI.Inks, Round(Z * 4096) / 4096, Ink);
      end;
    CkStripes:
      begin
        ProbeAt(CI.Pos, DX, DY, Z);
        CmykStripesInkAt(CI.G, CI.Inks, Round(Z * 4096) / 4096, Ink);
      end;
    CkPattern:
      begin
        ProbeAt(CI.PB, DX, DY, K);
        if not ProbeAt(CI.PA, DX, DY, C) then
        begin
          for I := 0 to 3 do Ink[I] := 0;
          Exit;
        end;
        I := (DY - CI.PA.T) * CI.PA.W + (DX - CI.PA.L);
        M := CI.PA.VG[I];
        Y := CI.PA.VB[I];
        Ink[0] := 1 - C;
        Ink[1] := 1 - M;
        Ink[2] := 1 - Y;
        Ink[3] := 1 - K;
      end;
  else
    Result := False;
  end;
end;

function CmykFillInks(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi: Boolean; const Keep: TBytes; var Reasons: string): Boolean;
var
  FD, SD: TPsdDesc;
  FInk, SInk, Ink: TCmykInk;
  FC, SC: TContentInks;
  FAP, SAP: TProbe;
  Pl: TCmykFillPlane;
  W, H, X, Y, C, I, MaxV: Integer;
  Fa, Sa, Wt, Z: Double;
  Grad, Mixed: Boolean;
begin
  Result := False;
  if (Fill = nil) and (Stroke = nil) then Exit;
  FD := nil;
  SD := nil;
  try
    if Fill <> nil then
    begin
      FD := ContentDesc(Keep, False);
      if (FD = nil) or not PrepContent(Fill, FD, False, V, OX, OY, Dashes, DashOffset, Canvas, GradBox,
        PatAX, PatAY, FC) then Exit;
    end;
    if Stroke <> nil then
    begin
      SD := ContentDesc(Keep, True);
      if (SD = nil) or not PrepContent(Stroke, SD, True, V, OX, OY, Dashes, DashOffset, Canvas, GradBox,
        PatAX, PatAY, SC) then Exit;
    end;
    (* ---- cmyk14 ---- a fill or a stroke mixed as light: its inks once
       the profile is known (MixedInks), the other one's now *)
    Mixed := ((Fill <> nil) and (FC.Kind = CkMixed)) or ((Stroke <> nil) and (SC.Kind = CkMixed));
    (* ---- end cmyk14 ---- *)
    (* both: each one's own alpha, the stroke over the fill *)
    if (Fill <> nil) and (Stroke <> nil) then
    begin
      if not ProbeContent(V, OX, OY, Fill, False, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, FAP) then Exit;
      if not ProbeContent(V, OX, OY, Stroke, True, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, SAP) then Exit;
    end;
    Grad := (Stroke = nil) and (FC.Kind in [CkClassic, CkStripes, CkMixed, CkPattern]);
    W := O.Raster.Width;
    H := O.Raster.Height;
    if Hi then Pl := TCmykFillPlane.CreatePlane(W, H, 16) else Pl := TCmykFillPlane.CreatePlane(W, H, 8);
    MaxV := Pl.MaxValue;
    if Mixed then
    begin
      (* ---- cmyk14 ---- *)
      Pl.Mixed := True;
      Pl.MixF := (Fill <> nil) and (FC.Kind = CkMixed);
      Pl.MixS := (Stroke <> nil) and (SC.Kind = CkMixed);
      Pl.MixBoth := (Fill <> nil) and (Stroke <> nil);
      if Pl.MixF then
      begin
        Pl.MixG := FC.G;
        Pl.MixMethod := FC.Method;
        Pl.MixStopInks := FC.Inks;
        SetLength(Pl.MixZ, W * H);
      end;
      if Pl.MixS then
      begin
        Pl.MixGS := SC.G;
        Pl.MixMethodS := SC.Method;
        Pl.MixStopInksS := SC.Inks;
        SetLength(Pl.MixZS, W * H);
      end;
      if Pl.MixBoth then
      begin
        SetLength(Pl.MixFa, W * H);
        SetLength(Pl.MixSa, W * H);
        if not (Pl.MixF and Pl.MixS) then SetLength(Pl.MixFixed, W * H * 4);
      end;
      (* ---- end cmyk14 ---- *)
    end;
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        I := (Y * W + X) * 4;
        (* ---- cmyk14 ---- *)
        if Mixed then
        begin
          if Pl.MixF then
          begin
            if ProbeAt(FC.Pos, O.Left + X, O.Top + Y, Z) then Pl.MixZ[I div 4] := Round(Z * 4096) / 4096
            else Pl.MixZ[I div 4] := -1;
          end;
          if Pl.MixS then
          begin
            if ProbeAt(SC.Pos, O.Left + X, O.Top + Y, Z) then Pl.MixZS[I div 4] := Round(Z * 4096) / 4096
            else Pl.MixZS[I div 4] := -1;
          end;
          if Pl.MixBoth then
          begin
            Pl.MixFa[I div 4] := ProbeAlpha(FAP, O.Left + X, O.Top + Y);
            Pl.MixSa[I div 4] := ProbeAlpha(SAP, O.Left + X, O.Top + Y);
            if not Pl.MixF then
            begin
              ContentInkAt(FC, O.Left + X, O.Top + Y, Ink);
              for C := 0 to 3 do Pl.MixFixed[I + C] := Ink[C];
            end
            else if not Pl.MixS then
            begin
              ContentInkAt(SC, O.Left + X, O.Top + Y, Ink);
              for C := 0 to 3 do Pl.MixFixed[I + C] := Ink[C];
            end;
          end;
          for C := 0 to 3 do Pl.Data[I + C] := MaxV;
          Continue;
        end;
        (* ---- end cmyk14 ---- *)
        if Fill <> nil then ContentInkAt(FC, O.Left + X, O.Top + Y, FInk);
        if Stroke <> nil then ContentInkAt(SC, O.Left + X, O.Top + Y, SInk);
        if (Fill <> nil) and (Stroke <> nil) then
        begin
          Fa := ProbeAlpha(FAP, O.Left + X, O.Top + Y); (* cmyk14 *)
          Sa := ProbeAlpha(SAP, O.Left + X, O.Top + Y);
          (* the stroke over the fill, straight alpha *)
          Wt := Sa + Fa * (1 - Sa);
          if Wt > 0 then
            for C := 0 to 3 do Ink[C] := (SInk[C] * Sa + FInk[C] * Fa * (1 - Sa)) / Wt
          else
            Ink := FInk;
        end
        else if Fill <> nil then Ink := FInk
        else Ink := SInk;
        for C := 0 to 3 do
          (* Photoshop rounds a colour's ink (to even: solidcolorfill_cmyk
             M 30 % = 179, Y 10 % = 229), a gradient's stored value
             (smart-gradient exact) *)
          if Grad then Pl.Data[I + C] := EnsureRange(Round((1 - Ink[C]) * MaxV), 0, MaxV)
          else Pl.Data[I + C] := MaxV - EnsureRange(Round(Ink[C] * MaxV), 0, MaxV);
      end;
    Pl.Fresh := True;
    Pl.NeedRgb := True;
    (* cmyk14: the fill's or the stroke's *)
    if ((Fill <> nil) and (FC.Kind = CkMixed) and not FC.G.Noise) or
      ((Stroke <> nil) and (SC.Kind = CkMixed) and not SC.G.Noise) then PsdAddReason(Reasons, MixReason);
    if ((Fill <> nil) and (FC.Kind = CkMixed) and FC.G.Noise) or
      ((Stroke <> nil) and (SC.Kind = CkMixed) and SC.G.Noise) then
      PsdAddReason(Reasons, 'noise gradient fill layers in CMYK files: the noise is not Photoshop''s');
    SetObjCmykPlaneKeepSig(O, Pl);
    Result := True;
  finally
    FD.Free;
    SD.Free;
  end;
end;
(* ---- end cmyk13 ---- *)

(* ---- cmyk13 ---- *)
function CmykStrokeColourInk(const Vstk: TBytes; out Ink: TCmykInk): Boolean;
var
  D: TPsdDesc;
begin
  D := ContentDesc(Vstk, True);
  try
    Result := (D <> nil) and DescInk(D.GetObj('Clr '), Ink);
  finally
    D.Free;
  end;
end;

procedure MixedInks(Doc: TImgDocument; P: TCmykFillPlane);
var
  Ws: TWsBlender;
  DG, DGS: TFxGradient;
  DInks, DInksS: TCmykInkArr;
  I, C, MaxV: Integer;
  Ink, FInk, SInk: TCmykInk;
  Fa, Sa, Wt: Double;
  Has: Boolean;
begin
  P.Mixed := False;
  Ws := WsBlenderOf(wsCmyk, Doc.CmykBlendIcc);
  if Ws = nil then Exit;
  (* cmyk14: the fill's and / or the stroke's (MixF / MixS; a plane of
     round 13 had only MixZ, the fill's) *)
  if not P.MixF and not P.MixS then P.MixF := Length(P.MixZ) > 0;
  if P.MixF then CmykDenseGradient(P.MixG, P.MixMethod, Ws, P.MixStopInks, DG, DInks);
  if P.MixS then CmykDenseGradient(P.MixGS, P.MixMethodS, Ws, P.MixStopInksS, DGS, DInksS);
  MaxV := P.MaxValue;
  for I := 0 to P.Width * P.Height - 1 do
  begin
    for C := 0 to 3 do
    begin
      FInk[C] := 0;
      SInk[C] := 0;
    end;
    Has := False;
    if P.MixF and (I <= High(P.MixZ)) and (P.MixZ[I] >= 0) then
    begin
      CmykGradientInkAt(DG, DInks, P.MixZ[I], FInk);
      Has := True;
    end;
    if P.MixS and (I <= High(P.MixZS)) and (P.MixZS[I] >= 0) then
    begin
      CmykGradientInkAt(DGS, DInksS, P.MixZS[I], SInk);
      Has := True;
    end;
    if P.MixBoth and (I <= High(P.MixFa)) then
    begin
      if Length(P.MixFixed) > I * 4 + 3 then
      begin
        if P.MixF then
          for C := 0 to 3 do SInk[C] := P.MixFixed[I * 4 + C]
        else
          for C := 0 to 3 do FInk[C] := P.MixFixed[I * 4 + C];
      end;
      Fa := P.MixFa[I];
      Sa := P.MixSa[I];
      Wt := Sa + Fa * (1 - Sa);
      if Wt <= 0 then Continue;
      for C := 0 to 3 do Ink[C] := (SInk[C] * Sa + FInk[C] * Fa * (1 - Sa)) / Wt;
    end
    else if not Has then Continue
    else if P.MixF then Ink := FInk
    else Ink := SInk;
    for C := 0 to 3 do P.Data[I * 4 + C] := EnsureRange(Round((1 - Ink[C]) * MaxV), 0, MaxV);
  end;
  P.MixZ := nil;
  P.MixZS := nil;
  P.MixFa := nil;
  P.MixSa := nil;
  P.MixFixed := nil;
end;
(* ---- end cmyk13 ---- *)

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
    (* ---- cmyk13 ---- a gradient mixed as light: its inks now *)
    if TCmykFillPlane(P).Mixed then MixedInks(Doc, TCmykFillPlane(P));
    (* ---- end cmyk13 ---- *)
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
