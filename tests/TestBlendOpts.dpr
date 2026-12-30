program TestBlendOpts;

(*
  FMXPaint - tests for Advanced Blending (ImgBlendOpts, ImgBlendOptsCmd):

  - fill opacity, per blend mode, at 8 and 16 bits, against values worked
    out here from the formulas in ImgBlendOpts' header (the special eight
    with "Transparency shapes layer" on and off, plain modes, groups);
  - CMYK documents: the special fill blends in the inks;
  - "Blend clipped layers as group" off, against hand values;
  - knockout: shallow and deep, in an isolated and a Pass Through group, at
    the top level with and without a Background layer, with fill; a group
    that knocks out;
  - 16 bits in bands on several threads = one band (hiperf);
  - .fxp and PSD round trips of the options; a PSD with them read, saved
    and read again keeps its bytes;
  - undo / redo of the commands, the macro commands and the query, bad
    parameters refused;
  - files of the psd-tools corpus (when PSD_CORPUS or FMX_PSD_CORPUS names
    its psd_files folder): the composite matches the merged image Photoshop
    stored, with no reason given.

  Build: fpc -Mdelphi -O2 -Fu<wt>/src -Fi<wt>/src -FU<dir> -FE<dir> tests/TestBlendOpts.dpr
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgUndo, ImgFile, ImgJson, ImgMacro, ImgHiBit, ImgHiPar,
  ImgLayers, ImgLayersHi, ImgLayerFx, ImgPsd, ImgPsdLayers, ImgWorkSpace, ImgBlendOpts,
  ImgBlendOptsCmd, ImgAdjust;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Name: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Name);
  end;
end;

(* ---------------------------------------------------------------------- *)
(* the formulas, worked out independently                                  *)
(* ---------------------------------------------------------------------- *)

function Clamp01(V: Double): Double;
begin
  Result := Max(0, Min(1, V));
end;

function ModeFn(M: TBlendMode; B, S: Double): Double;
begin
  case M of
    bmMultiply: Result := B * S;
    bmScreen: Result := 1 - (1 - B) * (1 - S);
    bmColorBurn: if S <= 0 then Result := 0 else Result := 1 - Min(1, (1 - B) / S);
    bmLinearBurn: Result := Clamp01(B + S - 1);
    bmColorDodge: if S >= 1 then Result := 1 else Result := Min(1, B / (1 - S));
    bmAdd: Result := Clamp01(B + S);
    bmVividLight:
      if S < 0.5 then
      begin
        if S <= 0 then Result := 0 else Result := 1 - Min(1, (1 - B) / (2 * S));
      end
      else if S >= 1 then Result := 1
      else Result := Min(1, B / (2 * (1 - S)));
    bmLinearLight: Result := Clamp01(B + 2 * S - 1);
    bmDifference: Result := Abs(B - S);
  else
    Result := S;
  end;
end;

function Neutral(M: TBlendMode): Double;
begin
  case M of
    bmColorBurn, bmLinearBurn: Result := 1;
    bmVividLight, bmLinearLight: Result := 0.5;
  else
    Result := 0;
  end;
end;

function Special(M: TBlendMode): Boolean;
begin
  Result := M in [bmColorBurn, bmLinearBurn, bmColorDodge, bmAdd, bmVividLight, bmLinearLight,
    bmDifference];
end;

(* the result over an opaque backdrop B of a layer S (alpha A) in mode M,
   opacity O, fill F (0..1); TS: "Transparency shapes layer" *)
function Expect(M: TBlendMode; B, S, A, O, F: Double; TS: Boolean): Double;
var
  Sp, Cov: Double;
begin
  if Special(M) then
  begin
    if TS then
    begin
      Sp := Neutral(M) + (S - Neutral(M)) * F;
      Cov := A * O;
    end
    else
    begin
      Sp := Neutral(M) + (S - Neutral(M)) * F * A;
      if A > 0 then Cov := O else Cov := 0;
    end;
  end
  else
  begin
    Sp := S;
    Cov := A * O * F;
  end;
  Result := B + (ModeFn(M, B, Sp) - B) * Cov;
end;

(* ---------------------------------------------------------------------- *)
(* documents                                                               *)
(* ---------------------------------------------------------------------- *)

const
  W = 24;

function BVal(X: Integer): Double;
begin
  Result := 0.12 + 0.76 * X / (W - 1);
end;

function SVal(X, C: Integer): Double;
begin
  Result := 0.15 + 0.7 * Frac(X * 0.37 + C * 0.29);
end;

function AVal(X: Integer): Double;
begin
  Result := 0.25 + 0.75 * ((X * 7) mod W) / (W - 1);
end;

function B8(V: Double): Byte;
begin
  Result := EnsureRange(Round(V * 255), 0, 255);
end;

(* a 1-row document: an opaque backdrop and a layer in Mode *)
function FillDoc(Mode: TBlendMode; Opacity, Fill: Byte; TS: Boolean; Bits: Integer): TImgDocument;
var
  X: Integer;
  O: TImgObject;
  B: TBlendOptions;
begin
  Result := TImgDocument.Create(W, 1, clWhitePx);
  for X := 0 to W - 1 do
    Result[0].Raster[X, 0] := MakePixel(B8(BVal(X)), B8(1 - BVal(X)), B8(BVal(X) * 0.5 + 0.3), 255);
  O := Result.AddObject('L');
  for X := 0 to W - 1 do
    O.Raster[X, 0] := MakePixel(B8(SVal(X, 0)), B8(SVal(X, 1)), B8(SVal(X, 2)), B8(AVal(X)));
  O.BlendMode := Mode;
  O.Opacity := Opacity;
  B := GetBlendOptions(O);
  B.Fill := Fill;
  B.TransShapes := TS;
  SetBlendOptions(O, B);
  if Bits = 16 then HiSetDocumentDepth(Result, 16);
  Result.Changed;
end;

function Comp8(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(0, 0);
  D.Composite(Result, False);
end;

function Comp16(D: TImgDocument): TRaster16;
begin
  Result := TRaster16.Create(0, 0);
  HiComposite(D, Result);
end;

function Chan8(const P: TPixel; C: Integer): Byte;
begin
  case C of
    0: Result := P.R;
    1: Result := P.G;
  else
    Result := P.B;
  end;
end;

function Chan16(const P: TPixel16; C: Integer): Word;
begin
  case C of
    0: Result := P.R;
    1: Result := P.G;
  else
    Result := P.B;
  end;
end;

(* the expected value uses the layer's and the backdrop's 8-bit values *)
procedure CheckFillDoc(Mode: TBlendMode; Opacity, Fill: Byte; TS: Boolean; Bits: Integer;
  Tol8, Tol16: Integer);
var
  D: TImgDocument;
  R: TRaster;
  H: TRaster16;
  X, C, Worst: Integer;
  Bk, Ly: TPixel;
  E: Double;
  Name: string;
begin
  D := FillDoc(Mode, Opacity, Fill, TS, Bits);
  R := nil;
  H := nil;
  try
    Worst := 0;
    if Bits = 16 then H := Comp16(D) else R := Comp8(D);
    for X := 0 to W - 1 do
    begin
      Bk := D[0].Raster[X, 0];
      Ly := D[1].Raster[X, 0];
      for C := 0 to 2 do
      begin
        E := Expect(Mode, Chan8(Bk, C) / 255, Chan8(Ly, C) / 255, Ly.A / 255, Opacity / 255,
          Fill / 255, TS);
        if Bits = 16 then Worst := Max(Worst, Abs(Round(E * 65535) - Chan16(H.PixelPtr(X, 0)^, C)))
        else Worst := Max(Worst, Abs(Round(E * 255) - Chan8(R[X, 0], C)));
      end;
    end;
    Name := Format('fill %s op %d fill %d ts %d at %d bits', [BlendModeName(Mode), Opacity, Fill,
      Ord(TS), Bits]);
    if Bits = 16 then Check(Worst <= Tol16, Name + Format(' (off by %d / 65535)', [Worst]))
    else Check(Worst <= Tol8, Name + Format(' (off by %d)', [Worst]));
  finally
    R.Free;
    H.Free;
    D.Free;
  end;
end;

procedure TestFillModes;
const
  Modes: array[0..9] of TBlendMode = (bmNormal, bmMultiply, bmScreen, bmColorBurn, bmLinearBurn,
    bmColorDodge, bmAdd, bmVividLight, bmLinearLight, bmDifference);
var
  I, Bits: Integer;
begin
  for Bits := 0 to 1 do
    for I := 0 to High(Modes) do
    begin
      CheckFillDoc(Modes[I], 255, 128, True, 8 + 8 * Bits, 2, 2 * 257);
      CheckFillDoc(Modes[I], 200, 51, True, 8 + 8 * Bits, 2, 2 * 257);
      CheckFillDoc(Modes[I], 255, 204, False, 8 + 8 * Bits, 2, 2 * 257);
      CheckFillDoc(Modes[I], 255, 0, True, 8 + 8 * Bits, 2, 2 * 257);
    end;
  (* the old way of drawing fill as opacity, for the plain modes: identical *)
  Check(ObjFillOpacity(nil) = 255, 'no object: fill 255');
end;

(* fill 255 changes nothing: identical to an object without options *)
procedure TestFillNeutral;
var
  D, E: TImgDocument;
  A, B: TRaster;
  I: Integer;
  Same: Boolean;
begin
  D := FillDoc(bmColorDodge, 255, 255, True, 8);
  E := FillDoc(bmColorDodge, 255, 255, True, 8);
  ClearObjFx(E[1]);
  A := Comp8(D);
  B := Comp8(E);
  try
    Same := True;
    for I := 0 to W - 1 do
      if PCardinal(@A.Data[I])^ <> PCardinal(@B.Data[I])^ then Same := False;
    Check(Same, 'fill 255 = no fill');
    Check(ObjFx(D[1]) = nil, 'default options keep no layer-effects object');
  finally
    A.Free;
    B.Free;
    D.Free;
    E.Free;
  end;
end;

(* a group's fill acts as its opacity (Pass Through and isolated) *)
procedure TestGroupFill;
var
  D, E: TImgDocument;
  A, B: TRaster;
  I, K, Worst: Integer;
  Opt: TBlendOptions;
begin
  for K := 0 to 1 do
  begin
    D := FillDoc(bmMultiply, 255, 255, True, 8);
    D.ActiveIndex := 1;
    GroupActive(D, 'G');
    if K = 1 then D[2].BlendMode := bmNormal;
    E := FillDoc(bmMultiply, 255, 255, True, 8);
    E.ActiveIndex := 1;
    GroupActive(E, 'G');
    if K = 1 then E[2].BlendMode := bmNormal;
    Opt := GetBlendOptions(D[2]);
    Opt.Fill := 100;
    SetBlendOptions(D[2], Opt);
    E[2].Opacity := 100;
    D.Changed;
    E.Changed;
    A := Comp8(D);
    B := Comp8(E);
    try
      Worst := 0;
      for I := 0 to W - 1 do
        Worst := Max(Worst, Max(Abs(A.Data[I].R - B.Data[I].R), Abs(A.Data[I].G - B.Data[I].G)));
      Check(Worst <= 1, Format('group fill = group opacity (%d)', [K]));
    finally
      A.Free;
      B.Free;
      D.Free;
      E.Free;
    end;
  end;
end;

(* a CMYK document: the special fill blends in the inks (differs from the
   RGB rule; checked against a direct working-space computation) *)
procedure TestCmykFill;
var
  D: TImgDocument;
  R: TRaster;
  Ws: TWsBlender;
  X, Worst: Integer;
  V, Bv, Res: TWsVec;
  I: Integer;
  RR, GG, BB: Byte;
  Bk, Ly: TPixel;
  F: Double;
begin
  D := FillDoc(bmColorBurn, 255, 128, True, 8);
  try
    SetDocWorkSpace(D, wsCmyk, nil);
    D.Changed;
    R := Comp8(D);
    try
      Ws := WsBlenderFor(D, bmColorBurn);
      Check((Ws <> nil) and (Ws.Space = wsCmyk), 'CMYK: a CMYK blender');
      if Ws = nil then Exit;
      F := 128 / 255;
      Worst := 0;
      for X := 0 to W - 1 do
      begin
        Bk := D[0].Raster[X, 0];
        Ly := D[1].Raster[X, 0];
        Ws.ToSpace8(Bk.R, Bk.G, Bk.B, Bv);
        Ws.ToSpace8(Ly.R, Ly.G, Ly.B, V);
        for I := 0 to Ws.Channels - 1 do V[I] := 1 + (V[I] - 1) * F;
        Ws.BlendVec(Bv, V, bmColorBurn, Res);
        for I := 0 to Ws.Channels - 1 do Res[I] := Bv[I] + (Res[I] - Bv[I]) * Ly.A / 255;
        for I := Ws.Channels to 3 do Res[I] := 0;
        Ws.FromSpace8(Res, RR, GG, BB);
        Worst := Max(Worst, Max(Abs(RR - R[X, 0].R), Max(Abs(GG - R[X, 0].G), Abs(BB - R[X, 0].B))));
      end;
      Check(Worst <= 2, Format('CMYK: the fill moves the inks (off by %d)', [Worst]));
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* clipped layers                                                          *)
(* ---------------------------------------------------------------------- *)

(* bg, base (soft alpha, Normal or Multiply), a clipped Screen layer:
   "Blend clipped layers as group" off: X = bg with the base opaque, then
   the clip over X; result = bg mixed with X by the base's alpha *)
procedure TestClipsSeparate;
var
  D: TImgDocument;
  O, Base: TImgObject;
  R: TRaster;
  H: TRaster16;
  X, C, Bits, Worst, K: Integer;
  Bk, Bs, Cl: TPixel;
  Xv, Bv, Res: Double;
  Opt: TBlendOptions;
  BaseMode: TBlendMode;
begin
  for Bits := 0 to 1 do
    for K := 0 to 1 do
    begin
      if K = 0 then BaseMode := bmNormal else BaseMode := bmMultiply;
      D := TImgDocument.Create(W, 1, clWhitePx);
      try
        for X := 0 to W - 1 do
          D[0].Raster[X, 0] := MakePixel(B8(BVal(X)), 60, 200, 255);
        Base := D.AddObject('base');
        for X := 0 to W - 1 do
          Base.Raster[X, 0] := MakePixel(230, 120, 40, B8(AVal(X)));
        Base.BlendMode := BaseMode;
        O := D.AddObject('clip');
        for X := 0 to W - 1 do
          O.Raster[X, 0] := MakePixel(B8(SVal(X, 0)), 220, 60, 200);
        O.BlendMode := bmScreen;
        O.Clipped := True;
        Opt := GetBlendOptions(Base);
        Opt.BlendClips := False;
        SetBlendOptions(Base, Opt);
        if Bits = 1 then HiSetDocumentDepth(D, 16);
        D.Changed;
        R := nil;
        H := nil;
        if Bits = 1 then H := Comp16(D) else R := Comp8(D);
        try
          Worst := 0;
          for X := 0 to W - 1 do
          begin
            Bk := D[0].Raster[X, 0];
            Bs := Base.Raster[X, 0];
            Cl := O.Raster[X, 0];
            for C := 0 to 2 do
            begin
              Bv := Chan8(Bk, C) / 255;
              Xv := ModeFn(BaseMode, Bv, Chan8(Bs, C) / 255);
              Xv := Xv + (ModeFn(bmScreen, Xv, Chan8(Cl, C) / 255) - Xv) * Cl.A / 255;
              Res := Bv + (Xv - Bv) * Bs.A / 255;
              if Bits = 1 then
                Worst := Max(Worst, Abs(Round(Res * 255) - Round(Chan16(H.PixelPtr(X, 0)^, C) / 257)))
              else Worst := Max(Worst, Abs(Round(Res * 255) - Chan8(R[X, 0], C)));
            end;
          end;
          Check(Worst <= 2, Format('clipped layers not blended as a group, base %s, %d bits (off by %d)',
            [BlendModeName(BaseMode), 8 + 8 * Bits, Worst]));
        finally
          R.Free;
          H.Free;
        end;
      finally
        D.Free;
      end;
    end;
end;

(* ---------------------------------------------------------------------- *)
(* knockout                                                                *)
(* ---------------------------------------------------------------------- *)

const
  BgPx: TPixel = (B: 200; G: 50; R: 30; A: 255);
  MidPx: TPixel = (B: 40; G: 180; R: 220; A: 255);

(* 0 'Background' (cyan-ish), 1 'mid' (orange), 2 'ko' inside group 3:
   ko is a Multiply layer, opaque in x < W/2, half transparent beyond,
   with fill Fill and knockout Ko; group: Pass Through or Normal *)
function KoDoc(Ko: Byte; PassThrough, NamedBg: Boolean; Fill: Byte; Bits: Integer): TImgDocument;
var
  X: Integer;
  O: TImgObject;
  Opt: TBlendOptions;
begin
  Result := TImgDocument.Create(W, 1, BgPx);
  if NamedBg then Result[0].Name := 'Background' else Result[0].Name := 'base';
  O := Result.AddObject('mid');
  for X := 0 to W - 1 do O.Raster[X, 0] := MidPx;
  O := Result.AddObject('ko');
  for X := 0 to W - 1 do
    if X < W div 2 then O.Raster[X, 0] := MakePixel(250, 250, 120, 255)
    else O.Raster[X, 0] := MakePixel(250, 250, 120, 128);
  O.BlendMode := bmMultiply;
  Opt := GetBlendOptions(O);
  Opt.Knockout := Ko;
  Opt.Fill := Fill;
  SetBlendOptions(O, Opt);
  Result.ActiveIndex := 2;
  GroupActive(Result, 'G');
  if PassThrough then Result[3].BlendMode := bmPassThrough else Result[3].BlendMode := bmNormal;
  if Bits = 16 then HiSetDocumentDepth(Result, 16);
  Result.Changed;
end;

function PxNear(const A, B: TPixel; Tol: Integer): Boolean;
begin
  Result := (Abs(A.R - B.R) <= Tol) and (Abs(A.G - B.G) <= Tol) and (Abs(A.B - B.B) <= Tol) and
    (Abs(A.A - B.A) <= Tol);
end;

function Mul(const B, S: TPixel; Cov: Double): TPixel;
begin
  Result.R := Round(B.R + (B.R * S.R / 255 - B.R) * Cov);
  Result.G := Round(B.G + (B.G * S.G / 255 - B.G) * Cov);
  Result.B := Round(B.B + (B.B * S.B / 255 - B.B) * Cov);
  Result.A := 255;
end;

function Mix(const B, T: TPixel; K: Double): TPixel;
begin
  Result.R := Round(B.R + (T.R - B.R) * K);
  Result.G := Round(B.G + (T.G - B.G) * K);
  Result.B := Round(B.B + (T.B - B.B) * K);
  Result.A := 255;
end;

function Px16To8(const P: TPixel16): TPixel;
begin
  Result := MakePixel(Round(P.R / 257), Round(P.G / 257), Round(P.B / 257), Round(P.A / 257));
end;

function CompAt(D: TImgDocument; X: Integer): TPixel;
var
  R: TRaster;
  H: TRaster16;
begin
  if D.BitDepth = 16 then
  begin
    H := Comp16(D);
    try
      Result := Px16To8(H.PixelPtr(X, 0)^);
    finally
      H.Free;
    end;
  end
  else
  begin
    R := Comp8(D);
    try
      Result := R[X, 0];
    finally
      R.Free;
    end;
  end;
end;

procedure TestKnockout;
var
  D: TImgDocument;
  Bits, Xo, Xh: Integer;
  Ko, Px: TPixel;
  BitsS: string;
begin
  Ko := MakePixel(250, 250, 120, 255);
  Xo := 2;
  Xh := W - 3;
  for Bits := 0 to 1 do
  begin
    BitsS := Format(' (%d bits)', [8 + 8 * Bits]);
    (* none: plain Multiply over mid *)
    D := KoDoc(KnockNone, True, True, 255, 8 + 8 * Bits);
    try
      Check(PxNear(CompAt(D, Xo), Mul(MidPx, Ko, 1), 1), 'knockout none' + BitsS);
    finally
      D.Free;
    end;
    (* deep, Pass Through group: onto the Background *)
    D := KoDoc(KnockDeep, True, True, 255, 8 + 8 * Bits);
    try
      Check(PxNear(CompAt(D, Xo), Mul(BgPx, Ko, 1), 1), 'deep knockout shows the Background' + BitsS);
      Px := CompAt(D, Xh);
      Check(PxNear(Px, Mix(MidPx, Mul(BgPx, Ko, 1), 128 / 255), 2),
        'deep knockout: soft alpha mixes' + BitsS);
    finally
      D.Free;
    end;
    (* deep without a Background layer: transparent below, Multiply onto
       nothing is the colour *)
    D := KoDoc(KnockDeep, True, False, 255, 8 + 8 * Bits);
    try
      Check(PxNear(CompAt(D, Xo), Ko, 1), 'deep knockout without Background: transparent' + BitsS);
    finally
      D.Free;
    end;
    (* deep with fill 0 shows the Background itself *)
    D := KoDoc(KnockDeep, True, True, 0, 8 + 8 * Bits);
    try
      Check(PxNear(CompAt(D, Xo), BgPx, 1), 'deep knockout, fill 0: the Background' + BitsS);
    finally
      D.Free;
    end;
    (* shallow in a Pass Through group: the backdrop when the group began *)
    D := KoDoc(KnockShallow, True, True, 0, 8 + 8 * Bits);
    try
      Check(PxNear(CompAt(D, Xo), MidPx, 1), 'shallow knockout, Pass Through group, fill 0' + BitsS);
    finally
      D.Free;
    end;
    (* shallow in an isolated group: transparent; the group over mid *)
    D := KoDoc(KnockShallow, False, True, 0, 8 + 8 * Bits);
    try
      Check(PxNear(CompAt(D, Xo), MidPx, 1), 'shallow knockout, isolated group, fill 0: a hole' + BitsS);
    finally
      D.Free;
    end;
    D := KoDoc(KnockShallow, False, True, 255, 8 + 8 * Bits);
    try
      Check(PxNear(CompAt(D, Xo), Ko, 1), 'shallow knockout, isolated group: the colour alone' + BitsS);
    finally
      D.Free;
    end;
    (* deep in an isolated group stops there *)
    D := KoDoc(KnockDeep, False, True, 255, 8 + 8 * Bits);
    try
      Check(PxNear(CompAt(D, Xo), Ko, 1), 'deep knockout stops at an isolated group' + BitsS);
    finally
      D.Free;
    end;
  end;
end;

(* the group itself knocks out (deep): its composite onto the Background *)
procedure TestGroupKnockout;
var
  D: TImgDocument;
  Opt: TBlendOptions;
begin
  D := KoDoc(KnockNone, False, True, 255, 8);
  try
    Opt := GetBlendOptions(D[3]);
    Opt.Knockout := KnockDeep;
    SetBlendOptions(D[3], Opt);
    D[2].BlendMode := bmNormal;
    D.Changed;
    Check(PxNear(CompAt(D, 2), MakePixel(250, 250, 120, 255), 1), 'a knocking-out group: opaque part');
    Check(PxNear(CompAt(D, W - 3), Mix(MidPx, MakePixel(250, 250, 120, 255), 128 / 255), 2),
      'a knocking-out group: soft part');
  finally
    D.Free;
  end;
end;

(* 16 bits, bands on 3 threads = one band *)
procedure TestBands;
var
  D: TImgDocument;
  A, B: TRaster16;
  X, Y, I: Integer;
  O: TImgObject;
  Opt: TBlendOptions;
  Same: Boolean;
begin
  D := TImgDocument.Create(64, 48, BgPx);
  try
    D[0].Name := 'Background';
    O := D.AddObject('mid');
    for Y := 0 to 47 do
      for X := 0 to 63 do O.Raster[X, Y] := MakePixel(X * 4, Y * 5, 90, 255);
    O := D.AddObject('ko');
    for Y := 0 to 47 do
      for X := 0 to 63 do O.Raster[X, Y] := MakePixel(250 - X, 200, Y * 5, (X * 4 + Y) mod 256);
    O.BlendMode := bmColorDodge;
    Opt := GetBlendOptions(O);
    Opt.Knockout := KnockShallow;
    Opt.Fill := 140;
    SetBlendOptions(O, Opt);
    O := D.AddObject('clip');
    for Y := 0 to 47 do
      for X := 0 to 63 do O.Raster[X, Y] := MakePixel(30, X * 3, 200, 180);
    O.Clipped := True;
    D.ActiveIndex := 3;
    GroupRange(D, 2, 3, 'G');
    D[4].BlendMode := bmPassThrough;
    Opt := GetBlendOptions(D[2]);
    Opt.BlendClips := False;
    Opt.Knockout := KnockNone;
    SetBlendOptions(D[2], Opt);
    HiSetDocumentDepth(D, 16);
    D.Changed;
    A := TRaster16.Create(0, 0);
    B := TRaster16.Create(0, 0);
    try
      HiBandMinPixels := 65536;
      HiParallelInstall(1);
      HiLayersRender(D, A, IntRect(0, 0, 64, 48));
      HiBandMinPixels := 1;
      HiParallelInstall(3);
      HiLayersRender(D, B, IntRect(0, 0, 64, 48));
      Same := (A.Width = B.Width) and (A.Height = B.Height);
      if Same then
        for I := 0 to Length(A.Data) - 1 do
          if (A.Data[I].R <> B.Data[I].R) or (A.Data[I].G <> B.Data[I].G) or
            (A.Data[I].B <> B.Data[I].B) or (A.Data[I].A <> B.Data[I].A) then Same := False;
      Check(Same, '16 bits: bands on 3 threads = one band (knockout, clipping, fill)');
      (* a sub-rectangle renders the same pixels *)
      HiLayersRender(D, B, IntRect(10, 7, 50, 40));
      Same := (B.Width = 40) and (B.Height = 33);
      if Same then
        for Y := 0 to 32 do
          for X := 0 to 39 do
            if PCardinal(@B.PixelPtr(X, Y)^)^ <> PCardinal(@A.PixelPtr(X + 10, Y + 7)^)^ then
              Same := False;
      Check(Same, '16 bits: a part renders as the whole');
    finally
      HiParallelInstall(1);
      HiBandMinPixels := 65536;
      A.Free;
      B.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* files                                                                   *)
(* ---------------------------------------------------------------------- *)

function OptStr(O: TImgObject): string;
var
  B: TBlendOptions;
begin
  B := GetBlendOptions(O);
  Result := Format('%d/%d/%d/%d/%d', [B.Fill, B.Knockout, Ord(B.BlendClips), Ord(B.BlendInterior),
    Ord(B.TransShapes)]);
end;

function OptDoc: TImgDocument;
var
  Opt: TBlendOptions;
begin
  Result := KoDoc(KnockDeep, True, True, 77, 8);
  Opt := GetBlendOptions(Result[1]);
  Opt.BlendClips := False;
  Opt.TransShapes := False;
  Opt.BlendInterior := True;
  Opt.Fill := 33;
  SetBlendOptions(Result[1], Opt);
  Opt := GetBlendOptions(Result[3]);
  Opt.Fill := 150;
  Opt.Knockout := KnockShallow;
  SetBlendOptions(Result[3], Opt);
  Result.Changed;
end;

procedure TestFxp;
var
  D, B: TImgDocument;
  S: TMemoryStream;
  I: Integer;
  Ok: Boolean;
begin
  D := OptDoc;
  S := TMemoryStream.Create;
  try
    SaveImageToStream(D, S, '.fxp');
    S.Position := 0;
    B := LoadImageFromStream(S, '.fxp');
    try
      Ok := B.Count = D.Count;
      if Ok then
        for I := 0 to D.Count - 1 do
          if OptStr(B[I]) <> OptStr(D[I]) then Ok := False;
      Check(Ok, '.fxp: the blending options survive');
      Check(ObjFx(B[0]) = nil, '.fxp: an object without options has none');
      Check(PxNear(CompAt(B, 2), CompAt(D, 2), 0), '.fxp: the same composite');
    finally
      B.Free;
    end;
  finally
    S.Free;
    D.Free;
  end;
end;

procedure TestPsdTrip;
var
  D, B, C: TImgDocument;
  S, S2: TMemoryStream;
  I: Integer;
  Ok: Boolean;
begin
  D := OptDoc;
  S := TMemoryStream.Create;
  S2 := TMemoryStream.Create;
  B := nil;
  C := nil;
  try
    SavePsdToStream(D, S);
    S.Position := 0;
    B := LoadPsdFromStream(S);
    Ok := B.Count = D.Count;
    if Ok then
      for I := 0 to D.Count - 1 do
        if OptStr(B[I]) <> OptStr(D[I]) then
        begin
          WriteLn('  ', I, ' ', OptStr(B[I]), ' <> ', OptStr(D[I]));
          Ok := False;
        end;
    Check(Ok, 'PSD: the blending options survive');
    Check(PxNear(CompAt(B, 2), CompAt(D, 2), 1) and PxNear(CompAt(B, W - 3), CompAt(D, W - 3), 1),
      'PSD: the same composite');
    (* read and written again: the same bytes *)
    SavePsdToStream(B, S2);
    S2.Position := 0;
    C := LoadPsdFromStream(S2);
    S.Clear;
    SavePsdToStream(C, S);
    Check((S.Size = S2.Size) and CompareMem(S.Memory, S2.Memory, S.Size),
      'PSD: written, read and written again: the same bytes');
    (* a changed option is written in its kept block *)
    SetBlendOptions(C[1], DefaultBlendOptions);
    S.Clear;
    SavePsdToStream(C, S);
    S.Position := 0;
    B.Free;
    B := LoadPsdFromStream(S);
    Check(OptStr(B[1]) = OptStr(C[1]), 'PSD: options set back to the defaults are written');
  finally
    S.Free;
    S2.Free;
    B.Free;
    C.Free;
    D.Free;
  end;
end;

function CorpusDir: string;
begin
  Result := GetEnvironmentVariable('FMX_PSD_CORPUS');
  if Result = '' then Result := GetEnvironmentVariable('PSD_CORPUS');
  if (Result <> '') and not DirectoryExists(Result) then Result := '';
end;

(* a corpus file read, saved and read: the same bytes the second time *)
procedure TestCorpusBytes(const Dir: string);
const
  Files: array[0..3] of string = ('transparency/knockout-deep-nested.psd',
    'fill-scaled-blend/colorburn-flag1-fill128-baseclip-ca128-u.psd',
    'fill-scaled-blend/vivid-flag0-fill128.psd', 'clipping-order/clipping-independent.psd');
var
  I: Integer;
  D, E: TImgDocument;
  S, S2: TMemoryStream;
  FN: string;
begin
  for I := 0 to High(Files) do
  begin
    FN := IncludeTrailingPathDelimiter(Dir) + StringReplace(Files[I], '/', PathDelim, [rfReplaceAll]);
    if not FileExists(FN) then Continue;
    D := LoadImageFile(FN);
    S := TMemoryStream.Create;
    S2 := TMemoryStream.Create;
    E := nil;
    try
      SavePsdToStream(D, S);
      S.Position := 0;
      E := LoadPsdFromStream(S);
      SavePsdToStream(E, S2);
      Check((S.Size = S2.Size) and CompareMem(S.Memory, S2.Memory, S.Size),
        'corpus: ' + Files[I] + ' keeps its bytes');
    finally
      S.Free;
      S2.Free;
      E.Free;
      D.Free;
    end;
  end;
end;

function OverWhite(D: TImgDocument): TRaster;
var
  I: Integer;
  P, Wh: TPixel;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
  for I := 0 to Result.Width * Result.Height - 1 do
  begin
    P := Result.Data[I];
    Wh := MakePixel(255, 255, 255, 255);
    BlendPixel(Wh, P, bmNormal, 255);
    Result.Data[I] := Wh;
  end;
end;

procedure TestCorpus(const Dir: string);
const
  Files: array[0..21] of string = (
    'fill-scaled-blend/colorburn-flag0-fill128-16bit.psd',
    'fill-scaled-blend/colorburn-flag1-fill128-gray.psd',
    'fill-scaled-blend/colorburn-flag1-fill204-16bit.psd',
    'fill-scaled-blend/colordodge-flag0-fill204-clip-grad.psd',
    'fill-scaled-blend/colordodge-flag1-fill128-baseclip-multiply-g.psd',
    'fill-scaled-blend/linearburn-flag1-fill128-clip-a128.psd',
    'fill-scaled-blend/lineardodge-flag0-fill204-clip-a128.psd',
    'fill-scaled-blend/lineardodge-flag1-fill128-baseclip-ldodge-u.psd',
    'fill-scaled-blend/vivid-flag1-fill128-gray.psd',
    'fill-scaled-blend/vivid-flag0-fill128-baseclip-ca255-g.psd',
    'fill-scaled-blend/linearburn-deep-flag1-fill204-knockout.psd',
    'fill-scaled-blend/lineardodge-shallow-flag1-fill128-knockout-group.psd',
    'fill-scaled-blend/colorburn-flag1-fill128-clip-grad-ungrouped.psd',
    'transparency/knockout-deep-nested.psd',
    'transparency/knockout-deep-nobg.psd',
    'transparency/knockout-shallow-nested-pt.psd',
    'transparency/knockout-isolated-groups.psd',
    'clipping-order/clipping-independent-no-shapes-fill.psd',
    'clipping-order/clipping-independent-multiply-base-half-opacity.psd',
    'clipping-order/clipping-independent.psd',
    'overlay-blend-mode/grad-scrn-dodge-fill128-lop255.psd',
    'inner-effect-blend-mode/vivid-nrml-flag1-fill128-ov50.psd');
var
  I, K, Dm, Big, N: Integer;
  Ed, Pv: TImgDocument;
  A, B: TRaster;
  FN, Reasons: string;
  Sum: Double;
begin
  for I := 0 to High(Files) do
  begin
    FN := IncludeTrailingPathDelimiter(Dir) + StringReplace(Files[I], '/', PathDelim, [rfReplaceAll]);
    if not FileExists(FN) then
    begin
      Check(False, 'corpus file missing: ' + Files[I]);
      Continue;
    end;
    Ed := LoadImageFile(FN);
    Reasons := PsdLastReasons;
    PsdForcePreview := True;
    try
      Pv := LoadImageFile(FN);
    finally
      PsdForcePreview := False;
    end;
    A := OverWhite(Ed);
    B := OverWhite(Pv);
    try
      Big := 0;
      Sum := 0;
      N := Min(Length(A.Data), Length(B.Data));
      for K := 0 to N - 1 do
      begin
        Dm := Max(Abs(A.Data[K].R - B.Data[K].R), Max(Abs(A.Data[K].G - B.Data[K].G),
          Abs(A.Data[K].B - B.Data[K].B)));
        Sum := Sum + Dm;
        if Dm > 8 then Inc(Big);
      end;
      Check((N > 0) and (Reasons = '') and (Big * 100.0 / N < 0.5) and (Sum / N < 1.5),
        Format('corpus: %s matches Photoshop (mean %.2f, >8 %.2f%%, reasons "%s")',
        [Files[I], Sum / Max(N, 1), Big * 100.0 / Max(N, 1), Reasons]));
    finally
      A.Free;
      B.Free;
      Ed.Free;
      Pv.Free;
    end;
  end;
end;

(* ---------------------------------------------------------------------- *)
(* commands                                                                *)
(* ---------------------------------------------------------------------- *)

var
  LastError: string;

function RunCmd(D: TImgDocument; U: TUndoStack; const Id: string; P: TMacroParams): Boolean;
var
  Cmd: TMacroCommand;
  R: TMacroParams;
begin
  Result := False;
  LastError := '';
  Cmd := FindMacroCommand(Id);
  if Cmd = nil then
  begin
    LastError := 'unknown command ' + Id;
    Exit;
  end;
  try
    R := ResolveMacroParams(Cmd, P);
  except
    on E: EMacroError do
    begin
      LastError := E.Message;
      Exit;
    end;
  end;
  try
    U.Push(Cmd.Caption);
    try
      Cmd.Exec(Cmd, D, R, nil);
    except
      on E: EMacroError do
      begin
        LastError := E.Message;
        U.Undo;
        Exit;
      end;
    end;
    D.Changed;
    MacroRecorder.Add(Id, R);
    Result := True;
  finally
    R.Free;
  end;
end;

function Params(const NV: array of string): TMacroParams;
var
  I: Integer;
begin
  Result := TMacroParams.Create;
  I := 0;
  while I + 1 <= High(NV) do
  begin
    Result.SetStr(NV[I], NV[I + 1]);
    Inc(I, 2);
  end;
end;

procedure TestCommands;
var
  D, E: TImgDocument;
  U: TUndoStack;
  P: TMacroParams;
  S0, S1, Q: string;
  J: TJsonNode;
  M: TMacro;
  I: Integer;
begin
  D := KoDoc(KnockNone, True, True, 255, 8);
  U := TUndoStack.Create(D);
  try
    D.ActiveIndex := 2;
    S0 := OptStr(D[2]);
    P := Params(['fill', '100']);
    try
      Check(RunCmd(D, U, FillOpacityId, P) and (ObjFillOpacity(D[2]) = 100), 'object.fill-opacity');
    finally
      P.Free;
    end;
    P := Params(['knockout', 'deep', 'blend-clipped', 'false', 'transparency-shapes', 'false']);
    try
      Check(RunCmd(D, U, BlendingId, P) and (ObjKnockout(D[2]) = KnockDeep) and
        not GetBlendOptions(D[2]).BlendClips and not GetBlendOptions(D[2]).TransShapes and
        (ObjFillOpacity(D[2]) = 100), 'object.blending sets what is given, keeps the rest');
    finally
      P.Free;
    end;
    S1 := OptStr(D[2]);
    U.Undo;
    Check(ObjKnockout(D[2]) = KnockNone, 'undo object.blending');
    U.Undo;
    Check(OptStr(D[2]) = S0, 'undo object.fill-opacity');
    U.Redo;
    U.Redo;
    Check(OptStr(D[2]) = S1, 'redo both');
    (* index picks another object *)
    P := Params(['fill', '10', 'index', '1']);
    try
      Check(RunCmd(D, U, BlendingId, P) and (ObjFillOpacity(D[1]) = 10) and (D.ActiveIndex = 2),
        'index picks the object, the active one stays');
    finally
      P.Free;
    end;
    (* the query *)
    P := Params(['index', '2']);
    try
      Q := RunMacroQuery(D, BlendingGetId, P);
    finally
      P.Free;
    end;
    J := JsonParse(Q);
    try
      Check(J.GetBool('ok', False) and (J.GetInt('fill', -1) = 100) and
        (J.GetStr('knockout', '') = 'deep') and not J.GetBool('blend-clipped', True) and
        not J.GetBool('transparency-shapes', True) and not J.GetBool('background', True),
        'object.blending-get: ' + Q);
    finally
      J.Free;
    end;
    P := Params(['index', '0']);
    try
      Q := RunMacroQuery(D, BlendingGetId, P);
      Check(Pos('"background":true', Q) > 0, 'object.blending-get: the Background layer');
    finally
      P.Free;
    end;
    (* refused, nothing changes *)
    S0 := OptStr(D[2]);
    P := Params(['knockout', 'sideways']);
    try
      Check(not RunCmd(D, U, BlendingId, P) and (OptStr(D[2]) = S0), 'a bad knockout is refused');
    finally
      P.Free;
    end;
    P := Params(['fill', '50', 'index', '9']);
    try
      Check(not RunCmd(D, U, FillOpacityId, P) and (LastError <> ''), 'no such object');
    finally
      P.Free;
    end;
    (* record -> replay on a fresh document: the same options *)
    MacroRecorder.Start('blend');
    P := Params(['fill', '64', 'knockout', 'shallow']);
    try
      RunCmd(D, U, BlendingId, P);
    finally
      P.Free;
    end;
    M := MacroRecorder.Stop;
    try
      E := KoDoc(KnockNone, True, True, 255, 8);
      try
        E.ActiveIndex := 2;
        for I := 0 to M.Count - 1 do
          RunCmd(E, U, M[I].CommandId, M[I].Params);
        Check((ObjFillOpacity(E[2]) = 64) and (ObjKnockout(E[2]) = KnockShallow),
          'recorded and replayed');
      finally
        E.Free;
      end;
    finally
      M.Free;
    end;
  finally
    U.Free;
    D.Free;
  end;
end;

procedure TestAdjustmentRefused;
var
  D: TImgDocument;
  U: TUndoStack;
  P: TMacroParams;
begin
  D := KoDoc(KnockNone, True, True, 255, 8);
  U := TUndoStack.Create(D);
  try
    D.ActiveIndex := D.Count - 1;
    AddAdjustmentLayer(D, AdjustDefaults(akInvert));
    P := Params(['fill', '50']);
    try
      Check(not RunCmd(D, U, FillOpacityId, P), 'an adjustment layer has no fill opacity');
    finally
      P.Free;
    end;
  finally
    U.Free;
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestFillModes;
  TestFillNeutral;
  TestGroupFill;
  TestCmykFill;
  TestClipsSeparate;
  TestKnockout;
  TestGroupKnockout;
  TestBands;
  TestFxp;
  TestPsdTrip;
  TestCommands;
  TestAdjustmentRefused;
  if CorpusDir <> '' then
  begin
    TestCorpus(CorpusDir);
    TestCorpusBytes(CorpusDir);
  end
  else
    WriteLn('(PSD_CORPUS not set: the corpus checks are skipped)');
  WriteLn(Format('TestBlendOpts: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
