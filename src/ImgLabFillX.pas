unit ImgLabFillX;

(*
  FMXPaint - the rest of a Lab file's fill and shape layers drawn in Lab
  (lab14; ImgLabFill keeps lab13's exact solid colours and Classic
  gradients of a fill alone).

  Like ImgCmykFill for inks: ImgVecFill draws the layer in RGB, then this
  unit gives it the Lab values of its content (an ImgLabPlane plane, which
  the Lab compositor takes instead of the RGB pixels):
  - a colour: its Lab ('LbCl') when the descriptor gives one, else the
    RGB colour's Lab;
  - a gradient of any method (ImgLabFx.LabFxGradientTable): Classic mixed
    on L, a, b; Stripes each stop's own Lab; Perceptual, Linear and
    Smooth mixed in RGB and corrected so that every stop keeps its own
    Lab; noise from ImgNoiseGrad's channels, a Lab model taken as it is,
    RGB and HSB through Adobe RGB (1998). The place along the gradient
    comes from ImgVecFill itself (the layer drawn again with a
    black-to-white ramp);
  - a pattern: its pixels as Lab codes, drawn the same way;
  - a shape's own stroke of any of these over its fill of any of these,
    each with its own alpha (each drawn alone).

  References: the noise gradient's Adobe RGB reading and the Lab model are
  fitted on psd-tools gradients/noise-gradient-lab.psd (Photoshop-made,
  its layers redrawn: within one code). NO PHOTOSHOP REFERENCE for
  Perceptual / Linear / Smooth / Stripes gradients, patterns and strokes
  in Lab files beyond psd-tools descriptors/stroke-color-descriptors-lab
  (solid strokes).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgLayerFx, ImgPsdVector;

(* ImgVecFill (a Lab file): O was just drawn by RenderVecFill(O, V, OX, OY,
   Fill, Stroke, ..., Canvas, GradBox, PatAX, PatAY, Hi) from the content
   in Keep; gives it the Lab values of that content where it can *)
function LabFillPlaneAll(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi: Boolean; const Keep: TBytes): Boolean;

implementation

uses
  ImgPsdDesc, ImgPsdLayers, ImgVecFill, ImgLabPlane, ImgLabGrad, ImgLabStore, ImgLabFx;

const
  TabN = 4096;
  KColour = 0;
  KTable = 1;
  KPattern = 2;

type
  TProbe = record
    L, T, W, H: Integer;
    V, VG, VB, A: TFxSingleArray;
  end;

  TContent = record
    Kind: Integer;
    Lab: TLabVec;
    Tab: TLabVecArr;
    Pos: TProbe;           (* the place along the gradient (R) *)
  end;

function DescLab(C: TPsdDesc; out Lab: TLabVec): Boolean;
begin
  Result := (C <> nil) and (C.ClassId = 'LbCl');
  if not Result then Exit;
  Lab[0] := EnsureRange(C.GetNum('Lmnc', 0), 0, 100);
  Lab[1] := EnsureRange(C.GetNum('A   ', 0), -128, 127);
  Lab[2] := EnsureRange(C.GetNum('B   ', 0), -128, 127);
end;

(* the fill's ('SoCo' / 'GdFl' / 'PtFl', or 'vscg') or the stroke's
   ('vstk') content descriptor; nil when none (the caller frees it) *)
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
    SetLength(P.VG, P.W * P.H);
    SetLength(P.VB, P.W * P.H);
    SetLength(P.A, P.W * P.H);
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

(* the index of document pixel (DX, DY) in P, or -1 *)
function ProbeIndex(const P: TProbe; DX, DY: Integer): Integer;
var
  X, Y: Integer;
begin
  X := DX - P.L;
  Y := DY - P.T;
  if (X >= 0) and (Y >= 0) and (X < P.W) and (Y < P.H) then Result := Y * P.W + X else Result := -1;
end;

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

function KindOf(E: TLayerEffect): Integer;
begin
  case E.Kind of
    fxColorOverlay: Result := 0;
    fxGradientOverlay: Result := 1;
    fxPatternOverlay: Result := 2;
  else
    if E.Kind = fxStroke then Result := EnsureRange(E.FillType, 0, 2) else Result := -1;
  end;
end;

function PrepContent(E: TLayerEffect; D: TPsdDesc; IsStroke: Boolean; V: TVecShape; OX, OY: Integer;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect; PatAX, PatAY: Double;
  out CI: TContent): Boolean;
var
  PE: TLayerEffect;
  Px: TPixel;
  Al: TFxSingleArray;
  K: Integer;
begin
  Result := False;
  CI.Tab := nil;
  K := KindOf(E);
  case K of
    0:
      begin
        CI.Kind := KColour;
        if (D = nil) or not DescLab(D.GetObj('Clr '), CI.Lab) then
        begin
          Px := LabCodesOf(E.Color);
          CI.Lab[0] := Px.R / 2.55;
          CI.Lab[1] := Px.G - 128;
          CI.Lab[2] := Px.B - 128;
        end;
      end;
    1:
      begin
        CI.Kind := KTable;
        LabFxGradientTable(D, E.Gradient, E.Method, TabN, CI.Tab, Al);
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
    2:
      begin
        if E.Pattern = nil then Exit;
        CI.Kind := KPattern;
        PE := E.Clone;
        try
          PE.Pattern.Free;
          PE.Pattern := LabFxPatternCodes(E.Pattern);
          if not ProbeContent(V, OX, OY, PE, IsStroke, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY,
            CI.Pos) then Exit;
        finally
          PE.Free;
        end;
      end;
  else
    Exit;
  end;
  Result := True;
end;

(* the content's Lab at document pixel (DX, DY) *)
procedure ContentLabAt(const CI: TContent; DX, DY: Integer; out Lab: TLabVec);
var
  I: Integer;
  Z: Double;
begin
  case CI.Kind of
    KTable:
      begin
        I := ProbeIndex(CI.Pos, DX, DY);
        if I >= 0 then Z := CI.Pos.V[I] else Z := 0;
        Lab := CI.Tab[EnsureRange(Round(Z * TabN), 0, TabN)];
      end;
    KPattern:
      begin
        I := ProbeIndex(CI.Pos, DX, DY);
        if I < 0 then
        begin
          Lab[0] := 0;
          Lab[1] := 0;
          Lab[2] := 0;
          Exit;
        end;
        Lab[0] := CI.Pos.V[I] * 100;
        Lab[1] := CI.Pos.VG[I] * 255 - 128;
        Lab[2] := CI.Pos.VB[I] * 255 - 128;
      end;
  else
    Lab := CI.Lab;
  end;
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

function LabFillPlaneAll(O: TImgObject; V: TVecShape; OX, OY: Integer; Fill, Stroke: TLayerEffect;
  const Dashes: TFxSingleArray; DashOffset: Double; const Canvas, GradBox: TIntRect;
  PatAX, PatAY: Double; Hi: Boolean; const Keep: TBytes): Boolean;
var
  FD, SD: TPsdDesc;
  FC, SC: TContent;
  FAP, SAP: TProbe;
  FL, SL, Lab: TLabVec;
  Pl: TLabPlane;
  W, H, X, Y, C, I, Bits: Integer;
  Fa, Sa, Wt: Double;
begin
  Result := False;
  if ((Fill = nil) and (Stroke = nil)) or (O = nil) then Exit;
  W := O.Raster.Width;
  H := O.Raster.Height;
  if (W <= 0) or (H <= 0) then Exit;
  FD := nil;
  SD := nil;
  try
    FD := ContentDesc(Keep, False);
    SD := ContentDesc(Keep, True);
    if (Fill <> nil) and not PrepContent(Fill, FD, False, V, OX, OY, Dashes, DashOffset, Canvas, GradBox,
      PatAX, PatAY, FC) then Exit;
    if (Stroke <> nil) and not PrepContent(Stroke, SD, True, V, OX, OY, Dashes, DashOffset, Canvas, GradBox,
      PatAX, PatAY, SC) then Exit;
    (* both: each one's own alpha, the stroke over the fill *)
    if (Fill <> nil) and (Stroke <> nil) then
    begin
      if not ProbeContent(V, OX, OY, Fill, False, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, FAP) then Exit;
      if not ProbeContent(V, OX, OY, Stroke, True, Dashes, DashOffset, Canvas, GradBox, PatAX, PatAY, SAP) then Exit;
    end;
    if Hi then Bits := 16 else Bits := 8;
    Pl := TLabPlane.CreatePlane(W, H, Bits);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
      begin
        if Fill <> nil then ContentLabAt(FC, O.Left + X, O.Top + Y, FL);
        if Stroke <> nil then ContentLabAt(SC, O.Left + X, O.Top + Y, SL);
        if (Fill <> nil) and (Stroke <> nil) then
        begin
          I := ProbeIndex(FAP, O.Left + X, O.Top + Y);
          if I >= 0 then Fa := FAP.A[I] else Fa := 0;
          I := ProbeIndex(SAP, O.Left + X, O.Top + Y);
          if I >= 0 then Sa := SAP.A[I] else Sa := 0;
          Wt := Sa + Fa * (1 - Sa);
          if Wt > 0 then
            for C := 0 to 2 do Lab[C] := (SL[C] * Sa + FL[C] * Fa * (1 - Sa)) / Wt
          else
            Lab := FL;
        end
        else if Fill <> nil then Lab := FL
        else Lab := SL;
        PutLab(Pl, Y * W + X, Lab);
      end;
    SetObjLabPlane(O, Pl);
    Result := True;
  finally
    FD.Free;
    SD.Free;
  end;
end;

end.
