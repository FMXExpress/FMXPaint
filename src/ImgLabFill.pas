unit ImgLabFill;

(*
  FMXPaint - fill layers of a Lab file drawn in Lab (lab13).

  Photoshop may store a fill layer (solid colour, gradient) without pixels
  (all of them in 16-bit files). ImgVecFill draws such a layer from its
  fill in RGB, which clips colours outside sRGB and mixes a gradient's
  stops in RGB. In a Lab file this unit then gives the object the Lab
  values Photoshop would have drawn (an ImgLabPlane plane, which the Lab
  compositor takes instead of the RGB pixels):

  - a solid colour given in Lab ('LbCl'): its L, a, b, exactly;
  - a gradient (Classic interpolation, 'Gcls') whose stops are Lab
    colours: the stops mixed channel by channel on L, a, b. Photoshop's
    Classic smoothness is a cubic Hermite spline in each channel: on the
    segment from stop i to stop i + 1 (u 0..1, after the midpoint's
    power), with the chord C = P[i+1] - P[i], the tangent at an end stop
    of the gradient is (1 - k) C and at an inner stop j
    (1 - 2k) C + 2k T[j] * (Z[i+1] - Z[i]), T[j] the slope
    (P[j+1] - P[j-1]) / (Z[j+1] - Z[j-1]) and k = smoothness / 200.
    Worked out on psd-tools colormodes/4x4_8bit_lab.psd, whose gradient
    fill (stops L 19.07 / 54.29 / 96.84 at 0 / 50 / 100 %, smoothness
    100 %) has pixels: at a quarter and three quarters this model gives
    L, a, b codes 86.76 / 200.49 / 118.96 and 198.30 / 162.98 / 219.07,
    the file's 86.75 / 200.49 / 118.97 and 198.30 / 162.97 / 219.06 (its
    16-bit merged image); mixing the stops linearly in Lab is 7 codes off
    (93.5 / 194.5 / 120.4), mixing in RGB more. With two stops the model
    is ImgLayerFx's (1 - k) u + k smoothstep(u) bend; at a stop where the
    colour turns back it gives ImgFxStroke's tangent 1 - 2k. The spacing
    rule of T for unevenly spaced stops (the central difference) is not
    checked against a Photoshop file.
    The place along the gradient comes from ImgVecFill itself: the layer
    drawn again with a black-to-white ramp (as ImgCmykFill).
  Other content (strokes, patterns, other interpolations, noise, stops or
  colours given in RGB / HSB / CMYK / grey, the foreground and background
  colour) keeps its RGB pixels, as before.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgPsdVector, ImgLabPlane;

type
  TLabVec = array[0..2] of Double;   (* L 0..100, a, b *)
  TLabVecArr = array of TLabVec;
  TLabStop = record
    Loc, Mid: Integer;               (* 0..4096, 0..100 *)
    Lab: TLabVec;
  end;
  TLabStopArr = array of TLabStop;

(* ImgVecFill (a Lab file): O was just drawn by RenderVecFill(O, V, OX, OY,
   Fill, Stroke, ..., Canvas, GradBox, PatAX, PatAY, Hi) from the content
   in Keep; gives it the Lab values of that content where it can *)
function LabFillPlane(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi: Boolean; const Keep: TBytes): Boolean;

(* a Classic gradient of Lab stops (sorted by Loc) at Z (0..1); Smooth
   0..100 *)
procedure LabGradientAt(const Stops: TLabStopArr; Smooth, Z: Double; out Lab: TLabVec);

implementation

uses
  ImgPsdDesc, ImgPsdLayers, ImgVecFill;

{ ---------- the content ---------- }

function DescLab(C: TPsdDesc; out Lab: TLabVec): Boolean;
begin
  Result := (C <> nil) and (C.ClassId = 'LbCl');
  if not Result then Exit;
  Lab[0] := EnsureRange(C.GetNum('Lmnc', 0), 0, 100);
  Lab[1] := EnsureRange(C.GetNum('A   ', 0), -128, 127);
  Lab[2] := EnsureRange(C.GetNum('B   ', 0), -128, 127);
end;

(* the fill's content descriptor ('SoCo' / 'GdFl', or 'vscg'); nil when
   none (the caller frees it) *)
function ContentDesc(const Keep: TBytes): TPsdDesc;
var
  I, Ofs, Len, P: Integer;
  Sig, Key: string;
begin
  Result := nil;
  I := 0;
  while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if (Key = 'SoCo') or (Key = 'GdFl') then P := Ofs + 4
    else if (Key = 'vscg') and (Len >= 8) then P := Ofs + 8
    else Continue;
    if P >= Ofs + Len then Continue;
    try
      Result := PsdReadDescriptor(Keep, P, Ofs + Len);
    except
      Result := nil;
      Continue;
    end;
    Exit;
  end;
end;

function GradientStops(D: TPsdDesc; out Stops: TLabStopArr): Boolean;
var
  G, L, C: TPsdDesc;
  I, J, N: Integer;
  T: TLabStop;
begin
  Result := False;
  Stops := nil;
  G := D.GetObj('Grad');
  if G = nil then Exit;
  if G.GetEnum('GrdF', 'CstS') <> 'CstS' then Exit; (* noise *)
  L := G.GetList('Clrs');
  if L = nil then Exit;
  N := 0;
  for I := 0 to L.Count - 1 do
  begin
    C := L[I];
    if C.Kind <> dkObject then Continue;
    if C.GetEnum('Type', 'UsrS') <> 'UsrS' then Exit;
    SetLength(Stops, N + 1);
    if not DescLab(C.GetObj('Clr '), Stops[N].Lab) then Exit;
    Stops[N].Loc := EnsureRange(Round(C.GetNum('Lctn', 0)), 0, 4096);
    Stops[N].Mid := EnsureRange(Round(C.GetNum('Mdpn', 50)), 0, 100);
    Inc(N);
  end;
  if N = 0 then Exit;
  (* in place along the gradient (stable) *)
  for I := 1 to N - 1 do
  begin
    T := Stops[I];
    J := I - 1;
    while (J >= 0) and (Stops[J].Loc > T.Loc) do
    begin
      Stops[J + 1] := Stops[J];
      Dec(J);
    end;
    Stops[J + 1] := T;
  end;
  Result := True;
end;

{ ---------- Classic gradients in Lab ---------- }

procedure LabGradientAt(const Stops: TLabStopArr; Smooth, Z: Double; out Lab: TLabVec);
var
  I, N, K, C: Integer;
  U, U2, U3, X0, X1, Len, Kb, M, Ch, M0, M1, Tz: Double;
begin
  N := Length(Stops);
  for C := 0 to 2 do Lab[C] := 0;
  if N = 0 then Exit;
  if (N = 1) or (Z * 4096 <= Stops[0].Loc) then
  begin
    Lab := Stops[0].Lab;
    Exit;
  end;
  if Z * 4096 >= Stops[N - 1].Loc then
  begin
    Lab := Stops[N - 1].Lab;
    Exit;
  end;
  K := 0;
  for I := 0 to N - 2 do
    if Z * 4096 >= Stops[I].Loc then K := I;
  X0 := Stops[K].Loc / 4096;
  X1 := Stops[K + 1].Loc / 4096;
  Len := X1 - X0;
  if Len > 1e-12 then U := (Z - X0) / Len else U := 1;
  U := EnsureRange(U, 0, 1);
  M := Stops[K + 1].Mid;
  if (M <> 50) and (M > 0) and (M < 100) then U := Power(U, Ln(0.5) / Ln(M / 100));
  Kb := EnsureRange(Smooth / 100, 0, 1) / 2;
  U2 := U * U;
  U3 := U2 * U;
  for C := 0 to 2 do
  begin
    Ch := Stops[K + 1].Lab[C] - Stops[K].Lab[C];
    (* the tangent at the segment's start *)
    if (K = 0) or (Stops[K + 1].Loc <= Stops[K - 1].Loc) then M0 := (1 - Kb) * Ch
    else
    begin
      Tz := (Stops[K + 1].Lab[C] - Stops[K - 1].Lab[C]) / ((Stops[K + 1].Loc - Stops[K - 1].Loc) / 4096);
      M0 := (1 - 2 * Kb) * Ch + 2 * Kb * Tz * Len;
    end;
    (* and at its end *)
    if (K + 1 = N - 1) or (Stops[K + 2].Loc <= Stops[K].Loc) then M1 := (1 - Kb) * Ch
    else
    begin
      Tz := (Stops[K + 2].Lab[C] - Stops[K].Lab[C]) / ((Stops[K + 2].Loc - Stops[K].Loc) / 4096);
      M1 := (1 - 2 * Kb) * Ch + 2 * Kb * Tz * Len;
    end;
    Lab[C] := Stops[K].Lab[C] + Ch * (3 * U2 - 2 * U3) + M0 * (U3 - 2 * U2 + U) + M1 * (U3 - U2);
  end;
  Lab[0] := EnsureRange(Lab[0], 0, 100);
  Lab[1] := EnsureRange(Lab[1], -128, 127);
  Lab[2] := EnsureRange(Lab[2], -128, 127);
end;

{ ---------- drawing ---------- }

(* the object drawn again with a black-to-white ramp: the place along the
   gradient at each pixel *)
type
  TProbe = record
    L, T, W, H: Integer;
    V: TFxSingleArray;
  end;

function Probe(V: TVecShape; OX, OY: Integer; Fill: TLayerEffect; const Dashes: TFxSingleArray;
  DashOffset: Double; const Canvas, GradBox: TIntRect; PatAX, PatAY: Double; out P: TProbe): Boolean;
var
  T: TImgObject;
  H: TRaster16;
  X, Y: Integer;
  Q: PPixel16;
begin
  Result := False;
  T := TImgObject.Create('', 1, 1);
  try
    RenderVecFill(T, V, OX, OY, Fill, nil, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, True, False);
    H := ObjHi(T);
    if H = nil then Exit;
    P.L := T.Left;
    P.T := T.Top;
    P.W := H.Width;
    P.H := H.Height;
    SetLength(P.V, P.W * P.H);
    for Y := 0 to P.H - 1 do
    begin
      Q := H.PixelPtr(0, Y);
      for X := 0 to P.W - 1 do
      begin
        P.V[Y * P.W + X] := Q^.R / 65535;
        Inc(Q);
      end;
    end;
    Result := True;
  finally
    T.Free;
  end;
end;

function ProbeAt(const P: TProbe; DX, DY: Integer): Double;
var
  X, Y: Integer;
begin
  X := DX - P.L;
  Y := DY - P.T;
  if (X >= 0) and (Y >= 0) and (X < P.W) and (Y < P.H) then Result := P.V[Y * P.W + X]
  else Result := 0;
end;

procedure PutLab(Pl: TLabPlane; I: Integer; const Lab: TLabVec);
begin
  if Pl.Bits = 16 then
  begin
    Pl.Codes[I * 3] := EnsureRange(Round(Lab[0] / 100 * 65535), 0, 65535);
    Pl.Codes[I * 3 + 1] := EnsureRange(Round(Lab[1] * 256 + 32768), 0, 65535);
    Pl.Codes[I * 3 + 2] := EnsureRange(Round(Lab[2] * 256 + 32768), 0, 65535);
  end
  else
  begin
    Pl.Codes[I * 3] := EnsureRange(Round(Lab[0] * 2.55), 0, 255);
    Pl.Codes[I * 3 + 1] := EnsureRange(Round(Lab[1] + 128), 0, 255);
    Pl.Codes[I * 3 + 2] := EnsureRange(Round(Lab[2] + 128), 0, 255);
  end;
end;

function LabFillPlane(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi: Boolean; const Keep: TBytes): Boolean;
var
  FD: TPsdDesc;
  Lab: TLabVec;
  Stops: TLabStopArr;
  IsGrad: Boolean;
  PF: TLayerEffect;
  Pos: TProbe;
  Pl: TLabPlane;
  W, H, X, Y, Bits: Integer;
begin
  Result := False;
  if (Fill = nil) or (Stroke <> nil) or (O = nil) then Exit;
  FD := nil;
  PF := nil;
  IsGrad := False;
  try
    FD := ContentDesc(Keep);
    if FD = nil then Exit;
    case Fill.Kind of
      fxColorOverlay:
        if not DescLab(FD.GetObj('Clr '), Lab) then Exit;
      fxGradientOverlay:
        begin
          if (Fill.Method <> 'Gcls') or Fill.Gradient.Noise then Exit;
          if not GradientStops(FD, Stops) then Exit;
          IsGrad := True;
        end;
    else
      Exit;
    end;
    W := O.Raster.Width;
    H := O.Raster.Height;
    if (W <= 0) or (H <= 0) then Exit;
    if Hi then Bits := 16 else Bits := 8;
    if not IsGrad then
    begin
      Pl := LabPlaneConst(W, H, Bits, Lab[0], Lab[1], Lab[2]);
      SetObjLabPlane(O, Pl);
      Result := True;
      Exit;
    end;
    (* the place along the gradient: a black-to-white ramp drawn the same way *)
    PF := Fill.Clone;
    PF.Gradient := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
    PF.Gradient.Smooth := 0;
    SetLength(PF.Gradient.Alphas, 0);
    PF.Method := 'Gcls';
    if not Probe(V, OX, OY, PF, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, Pos) then Exit;
    Pl := TLabPlane.CreatePlane(W, H, Bits);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        LabGradientAt(Stops, Fill.Gradient.Smooth, ProbeAt(Pos, O.Left + X, O.Top + Y), Lab);
        PutLab(Pl, Y * W + X, Lab);
      end;
    SetObjLabPlane(O, Pl);
    Result := True;
  finally
    FD.Free;
    PF.Free;
  end;
end;

end.
