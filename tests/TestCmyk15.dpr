program TestCmyk15;

(*
  FMXPaint - engine tests for the cmyk15 workstream, on CMYK PSDs made
  here (8 and 16 bits): what used to send a CMYK document to the general
  compositor, now on its inks (ImgCmykComp):
    - layers clipped to a base whose clipped layers blend as a group
      knock out to the base (shallow and deep), at the top level, in a
      Pass Through group and in an isolated group, with and without
      effects on the base (Photoshop's rule as Patchy pins it with COM
      captures; Patchy's own test compositor_knockout_clipped_member_
      reveals_base, in inks);
    - a 'clips over' base (Blend clipped layers as group off, Blend
      interior effects as group on) that knocks out;
    - outer effects in Dissolve at 16 bits: whole pixels (ImgLayerFx's
      PaintOuter16 and ImgCmykFxMix's port), on the inks and in the
      general compositor;
    - a Pass Through group as a clipping base; layers clipped to an
      adjustment; an adjustment in Dissolve; an adjustment that goes
      through RGB at 16 bits; text mixed with a gamma; a shape's own
      stroke over the layers clipped to it;
    - four row bands give what one band gives;
    - what still goes to the general compositor is named
      (CmykFallbackReason).
  The match with Photoshop itself: TestPsdFidelity and the CMYK
  reference set of the report (none of these cases has a Photoshop-made
  file: see ImgCmykComp).
*)











{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayersHi, ImgFile, ImgHiBit, ImgHiPar, ImgPsd,
  ImgPsdLayers, ImgPsdDesc, ImgCmyk, ImgWorkSpace, ImgCmykPlane, ImgCmykComp, ImgCmykFill, ImgCmykFx,
  ImgCmykGrad, ImgCmykFxMix, ImgLayerFx, ImgBlendOpts, ImgNoiseGrad, ImgPsdVector, ImgShapeEdit,
  ImgVecFill, ImgAdjust, ImgTone;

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
    Clip: Byte;                     (* 1: clipped to the layer below *)
    Extra: TBytes;                  (* tagged blocks *)
    EdgeA: Integer;                 (* cmyk14: the first column's alpha (0..255), -1: opaque *)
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
        W8(LI, Clip);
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
        for J := 0 to N - 1 do
          if (EdgeA >= 0) and (J mod W = 0) then WSample(LI, Round(EdgeA / 255 * Mx), Depth)
          else WSample(LI, Mx, Depth);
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
  Result.Clip := 0;
  (* C, M, Y, K: ink in % *)
  Result.Ink[0] := Mx - Round(C / 100 * Mx);
  Result.Ink[1] := Mx - Round(M / 100 * Mx);
  Result.Ink[2] := Mx - Round(Y / 100 * Mx);
  Result.Ink[3] := Mx - Round(K / 100 * Mx);
  Result.Extra := nil;
  Result.EdgeA := -1;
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

function RawBlock(const Key: string; const Data: array of Byte): TBytes;
var
  I, N: Integer;
begin
  N := Length(Data);
  Result := nil;
  SetLength(Result, 12 + N + (N and 1));
  for I := 0 to High(Result) do Result[I] := 0;
  for I := 1 to 4 do Result[I - 1] := Ord(('8BIM')[I]);
  for I := 1 to 4 do Result[3 + I] := Ord(Key[I]);
  Result[8] := (N shr 24) and $FF;
  Result[9] := (N shr 16) and $FF;
  Result[10] := (N shr 8) and $FF;
  Result[11] := N and $FF;
  for I := 0 to N - 1 do Result[12 + I] := Data[I];
end;

function Cat(const A, B: TBytes): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(A) + Length(B));
  if Length(A) > 0 then Move(A[0], Result[0], Length(A));
  if Length(B) > 0 then Move(B[0], Result[Length(A)], Length(B));
end;

(* a group's two records: the divider (below the children) and the folder *)
function Divider(Depth: Integer): TLayerSpec;
begin
  Result := Layer('</Layer group>', 'norm', 0, 0, 0, 0, 0, 0, 0, 0, Depth);
  Result.Extra := RawBlock('lsct', [0, 0, 0, 3]);
end;

function Folder(const Name, Key: string; Depth: Integer): TLayerSpec;
begin
  Result := Layer(Name, Key, 0, 0, 0, 0, 0, 0, 0, 0, Depth);
  Result.Extra := RawBlock('lsct', [0, 0, 0, 1, Ord('8'), Ord('B'), Ord('I'), Ord('M'),
    Ord(Key[1]), Ord(Key[2]), Ord(Key[3]), Ord(Key[4])]);
end;

function Knock(V: Byte): TBytes;
begin
  Result := RawBlock('knko', [V, 0, 0, 0]);
end;

function FillOp(V: Byte): TBytes;
begin
  Result := RawBlock('iOpa', [V, 0, 0, 0]);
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

(* an lfx2 block: a colour overlay of inks C M Y K (%) in Mode *)
function OverlayBlock(const Mode: string; C, M, Y, K: Double): TBytes;
var
  Fx, E: TPsdDesc;
begin
  Fx := NewFx;
  try
    E := NewEffect(Fx, 'SoFi', Mode, 100);
    Cmyc(E, 'Clr ', C, M, Y, K);
    Result := Block('lfx2', Fx, 2, 16);
  finally
    Fx.Free;
  end;
end;

(* an lfx2 block: a 1-pixel outside stroke of inks C M Y K (%) *)
function StrokeBlock(C, M, Y, K: Double): TBytes;
var
  Fx, E: TPsdDesc;
begin
  Fx := NewFx;
  try
    E := NewEffect(Fx, 'FrFX', 'Nrml', 100);
    Cmyc(E, 'Clr ', C, M, Y, K);
    E.SetUnit('Sz  ', '#Pxl', 1);
    E.SetEnum('Styl', 'FStl', 'OutF');
    Result := Block('lfx2', Fx, 2, 16);
  finally
    Fx.Free;
  end;
end;

function Stored(Pct: Double): Double;
begin
  Result := 1 - Pct / 100;
end;

(* the composite by the CMYK compositor (Ink) or the general one *)
function CompBy(D: TImgDocument; Ink: Boolean): TRaster;
begin
  CmykCompositeEnabled := Ink;
  try
    D.Changed;
    Result := Comp(D);
  finally
    CmykCompositeEnabled := True;
    D.Changed;
  end;
end;

function MaxDiff(A, B: TRaster): Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to A.Width * A.Height - 1 do Result := Max(Result, Diff(A.Data[I], B.Data[I]));
end;

{ ---------- tests ---------- }

(* an lfx2 block of the effects built by Add (one call per effect) *)
type
  TFxSpec = record
    Key, Mode: string;
    Opacity: Double;
    C, M, Y, K: Double;
    Size, Dist: Double;
    Style: string;              (* a stroke's 'OutF' / 'InsF' / 'CtrF' *)
  end;
  TFxSpecs = array of TFxSpec;

function FxS(const Key, Mode: string; Opacity, C, M, Y, K, Size, Dist: Double; const Style: string): TFxSpec;
begin
  Result.Key := Key;
  Result.Mode := Mode;
  Result.Opacity := Opacity;
  Result.C := C;
  Result.M := M;
  Result.Y := Y;
  Result.K := K;
  Result.Size := Size;
  Result.Dist := Dist;
  Result.Style := Style;
end;

function FxBlock(const S: TFxSpecs; BlendInterior: Boolean): TBytes;
var
  Fx, E: TPsdDesc;
  I: Integer;
begin
  Fx := NewFx;
  try
    for I := 0 to High(S) do
    begin
      E := NewEffect(Fx, S[I].Key, S[I].Mode, S[I].Opacity);
      Cmyc(E, 'Clr ', S[I].C, S[I].M, S[I].Y, S[I].K);
      if S[I].Key = 'FrFX' then
      begin
        E.SetUnit('Sz  ', '#Pxl', S[I].Size);
        E.SetEnum('Styl', 'FStl', S[I].Style);
        E.SetEnum('PntT', 'FrFl', 'SClr');
      end
      else if (S[I].Key = 'DrSh') or (S[I].Key = 'IrSh') then
      begin
        E.SetBool('uglg', False);
        E.SetUnit('lagl', '#Ang', 120);
        E.SetUnit('Dstn', '#Pxl', S[I].Dist);
        E.SetUnit('Ckmt', '#Pxl', 0);
        E.SetUnit('blur', '#Pxl', S[I].Size);
      end
      else if (S[I].Key = 'OrGl') or (S[I].Key = 'IrGl') then
      begin
        E.SetUnit('Ckmt', '#Pxl', 0);
        E.SetUnit('blur', '#Pxl', S[I].Size);
      end;
    end;
    Result := Block('lfx2', Fx, 2, 16);
  finally
    Fx.Free;
  end;
  (* "Blend interior effects as group" *)
  if BlendInterior then Result := Cat(Result, RawBlock('infx', [1, 0, 0, 0]));
end;

function Vec4(C, M, Y, K: Double): TWsVec;
begin
  Result[0] := Stored(C);
  Result[1] := Stored(M);
  Result[2] := Stored(Y);
  Result[3] := Stored(K);
end;

(* the stored values of Mode over D *)
function Mixed4(Mode: TBlendMode; const D, S: TWsVec): TWsVec;
var
  Ws: TWsBlender;
begin
  Ws := WsBlenderOf(wsCmyk, nil);
  Ws.BlendVec(D, S, Mode, Result);
end;

function VRgb(const V: TWsVec): TPixel;
begin
  Result := InkRgb([V[0], V[1], V[2], V[3]]);
end;

(* the composite with ImgCmykFxMix forced on every object with effects *)
function CompMix(D: TImgDocument; Force: Boolean): TRaster;
begin
  CmykMixForce := Force;
  try
    D.Changed;
    Result := Comp(D);
  finally
    CmykMixForce := False;
    D.Changed;
  end;
end;


procedure GradInto(Result: TPsdDesc; C0, M0, Y0, K0, C1, M1, Y1, K1: Double; const Method: string);
var
  G, L, S: TPsdDesc;
begin
  Result.SetEnum('gradientsInterpolationMethod', 'gradientInterpolationMethodType', Method);
  Result.SetUnit('Angl', '#Ang', 0);
  Result.SetEnum('Type', 'GrdT', 'Lnr ');
  G := Result.SetObj('Grad', 'Grdn');
  G.SetEnum('GrdF', 'GrdF', 'CstS');
  G.SetDouble('Intr', 4096);
  L := G.SetList('Clrs');
  S := NewPsdListObject('Clrt');
  L.Add(S);
  Cmyc(S, 'Clr ', C0, M0, Y0, K0);
  S.SetEnum('Type', 'Clry', 'UsrS');
  S.SetLong('Lctn', 0);
  S.SetLong('Mdpn', 50);
  S := NewPsdListObject('Clrt');
  L.Add(S);
  Cmyc(S, 'Clr ', C1, M1, Y1, K1);
  S.SetEnum('Type', 'Clry', 'UsrS');
  S.SetLong('Lctn', 4096);
  S.SetLong('Mdpn', 50);
end;


(* one band and four give the same composite *)
function BandsSame(D: TImgDocument): Boolean;
var
  A, B: TRaster;
  I: Integer;
begin
  A := TRaster.Create(D.Width, D.Height);
  B := TRaster.Create(D.Width, D.Height);
  try
    HiBandMinPixels := 1;
    HiParallelInstall(1);
    D.Changed;
    D.Composite(A, False);
    HiParallelInstall(4);
    D.Changed;
    D.Composite(B, False);
    HiParallelInstall(1);
    Result := True;
    for I := 0 to D.Width * D.Height - 1 do
      if (A.Data[I].R <> B.Data[I].R) or (A.Data[I].G <> B.Data[I].G) or (A.Data[I].B <> B.Data[I].B) or
        (A.Data[I].A <> B.Data[I].A) then Result := False;
  finally
    A.Free;
    B.Free;
  end;
end;

function Mix4(const A, B: TWsVec; F: Double): TWsVec;
var
  I: Integer;
begin
  for I := 0 to 3 do Result[I] := A[I] + (B[I] - A[I]) * F;
end;

{ ---------- clipped knockouts reveal the base ---------- }

(* Patchy's compositor_knockout_clipped_member_reveals_base in inks: a
   cyan Background, a magenta base (its first column half covered), a
   yellow layer and a blue one (fill 50 %, knocking out) clipped to it.
   Where: 0 the top level, 1 a Pass Through group, 2 an isolated group *)
procedure TestClipFloor(Depth, Where: Integer; Deep, Fx: Boolean);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A: TRaster;
  Tag: string;
  F: TFxSpecs;
  N, B0: Integer;
  Fl: Double;
  Base, Cut, Bg, Grp: TWsVec;
begin
  Tag := Format(' (%d bits, where %d, deep %d, effects %d)', [Depth, Where, Ord(Deep), Ord(Fx)]);
  if Where = 0 then N := 4 else N := 6;
  SetLength(Sp, N);
  Sp[0] := Layer('Background', 'norm', 0, 0, 30, 6, 100, 0, 0, 0, Depth);
  B0 := 1;
  if Where > 0 then
  begin
    Sp[1] := Divider(Depth);
    B0 := 2;
  end;
  Sp[B0] := Layer('Base', 'norm', 5, 0, 25, 6, 0, 100, 0, 0, Depth);
  Sp[B0].EdgeA := 128;
  if Fx then
  begin
    SetLength(F, 1);
    F[0] := FxS('FrFX', 'Nrml', 100, 0, 0, 0, 100, 1, 0, 'OutF');
    Sp[B0].Extra := FxBlock(F, False);
  end;
  Sp[B0 + 1] := Layer('Green', 'norm', 0, 0, 30, 6, 0, 0, 100, 0, Depth);
  Sp[B0 + 1].Clip := 1;
  Sp[B0 + 2] := Layer('Cut', 'norm', 0, 0, 30, 6, 100, 100, 0, 0, Depth);
  Sp[B0 + 2].Clip := 1;
  if Deep then Sp[B0 + 2].Extra := Cat(Knock(KnockDeep), FillOp(128))
  else Sp[B0 + 2].Extra := Cat(Knock(KnockShallow), FillOp(128));
  if Where = 1 then Sp[5] := Folder('Pass', 'pass', Depth)
  else if Where = 2 then Sp[5] := Folder('Iso', 'norm', Depth);
  D := LoadBytes(MakeCmykPsd(Sp, 30, 6, Depth));
  A := nil;
  try
    Check(CmykCompositeSupported(D), 'on the inks' + Tag + ': ' + CmykFallbackReason(D));
    A := CompBy(D, True);
    Fl := 128 / 255;
    Bg := Vec4(100, 0, 0, 0);
    Base := Vec4(0, 100, 0, 0);
    Cut := Vec4(100, 100, 0, 0);
    Grp := Mix4(Base, Cut, Fl);
    Check(Diff(A[15, 3], VRgb(Grp)) <= 3, 'the base with the blue at fill 50 %, no yellow' + Tag);
    (* (with the stroke, it covers part of that column) *)
    if not Fx then
      Check(Diff(A[5, 3], VRgb(Mix4(Bg, Grp, Fl))) <= 4, 'the half-covered column: no wider transparency' + Tag);
    Check(Diff(A[1, 3], VRgb(Bg)) <= 2, 'outside the base: the Background' + Tag);
    Check(BandsSame(D), 'four bands as one' + Tag);
  finally
    A.Free;
    D.Free;
  end;
end;

{ ---------- a 'clips over' base that knocks out ---------- }

procedure TestClipsOverKnock(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A: TRaster;
  Tag: string;
  F: TFxSpecs;
  K: Integer;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a ''clips over'' base that knocks out, on the inks' + Tag);
  for K := 0 to 1 do
  begin
    SetLength(Sp, 4);
    Sp[0] := Layer('Background', 'norm', 0, 0, 40, 30, 20, 10, 60, 0, Depth);
    Sp[1] := Layer('Mid', 'norm', 0, 0, 40, 30, 0, 90, 90, 0, Depth);
    Sp[2] := Layer('Base', 'norm', 6, 5, 28, 20, 10, 20, 70, 40, Depth);
    SetLength(F, 2);
    F[0] := FxS('IrSh', 'Scrn', 90, 0, 0, 0, 0, 3, 4, '');
    F[1] := FxS('FrFX', 'Nrml', 100, 0, 0, 0, 100, 2, 0, 'OutF');
    Sp[2].Extra := Cat(Cat(FxBlock(F, True), RawBlock('clbl', [0, 0, 0, 0])), FillOp(0));
    if K = 1 then Sp[2].Extra := Cat(Sp[2].Extra, Knock(KnockDeep));
    Sp[3] := Layer('Clip', 'norm', 10, 0, 16, 30, 60, 0, 10, 0, Depth);
    Sp[3].Clip := 1;
    D := LoadBytes(MakeCmykPsd(Sp, 40, 30, Depth));
    A := nil;
    try
      Check(LayerFxClipsOver(D[2]), 'clips over read' + Tag);
      Check(CmykCompositeSupported(D), Format('on the inks%s %d: %s', [Tag, K, CmykFallbackReason(D)]));
      A := CompBy(D, True);
      if K = 1 then
        Check(Diff(A[31, 18], VRgb(Vec4(20, 10, 60, 0))) <= 3, 'inside the base, fill 0: the Background' + Tag)
      else
        Check(Diff(A[31, 18], VRgb(Vec4(0, 90, 90, 0))) <= 3, 'without the knockout: the layer between' + Tag);
      Check(Diff(A[4, 15], VRgb(Vec4(0, 0, 0, 100))) <= 3, 'its stroke' + Tag);
      Check(Diff(A[2, 15], VRgb(Vec4(0, 90, 90, 0))) <= 3, 'outside: the layer between' + Tag);
      Check(BandsSame(D), 'four bands as one' + Tag);
    finally
      A.Free;
      D.Free;
    end;
  end;
end;

{ ---------- outer effects in Dissolve at 16 bits ---------- }

procedure TestDissolve16;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B: TRaster;
  F: TFxSpecs;
  X, Y, NS, NB, NOther, NSame, NG, NGO: Integer;
  Bk, St, BkG, StG: TPixel;
begin
  WriteLn('outer effects in Dissolve at 16 bits: whole pixels');
  SetLength(Sp, 2);
  Sp[0] := Layer('Back', 'norm', 0, 0, 40, 30, 20, 10, 60, 0, 16);
  Sp[1] := Layer('L', 'norm', 10, 8, 20, 14, 0, 0, 0, 0, 16);
  SetLength(F, 1);
  F[0] := FxS('FrFX', 'Dslv', 50, 0, 100, 0, 0, 6, 0, 'OutF');
  Sp[1].Extra := FxBlock(F, False);
  D := LoadBytes(MakeCmykPsd(Sp, 40, 30, 16));
  A := nil;
  B := nil;
  try
    Check(CmykCompositeSupported(D), 'on the inks (16 bits)');
    A := CompBy(D, True);
    B := CompBy(D, False);
    Bk := VRgb(Vec4(20, 10, 60, 0));
    St := VRgb(Vec4(0, 100, 0, 0));
    (* the general compositor's own two colours (rebuilt from RGB): the
       backdrop's, and the first other one in the band *)
    BkG := B[1, 1];
    StG := BkG;
    for Y := 3 to 5 do
      for X := 12 to 28 do
        if (Diff(StG, BkG) <= 2) and (Diff(B[X, Y], BkG) > 2) then StG := B[X, Y];
    NS := 0; NB := 0; NOther := 0; NSame := 0; NG := 0; NGO := 0;
    for Y := 3 to 5 do
      for X := 12 to 28 do
      begin
        if Diff(A[X, Y], St) <= 1 then Inc(NS)
        else if Diff(A[X, Y], Bk) <= 1 then Inc(NB)
        else Inc(NOther);
        if ((Diff(A[X, Y], St) <= 1) = (Diff(B[X, Y], St) < Diff(B[X, Y], Bk))) then Inc(NSame);
        if (Diff(B[X, Y], BkG) <= 1) or (Diff(B[X, Y], StG) <= 1) then Inc(NG) else Inc(NGO);
      end;
    Check(NOther = 0, Format('inks: the stroke''s or the backdrop''s (%d other)', [NOther]));
    Check((NS > 10) and (NB > 10), Format('inks: about half of each (%d, %d)', [NS, NB]));
    Check(NSame = 51, Format('the general compositor''s pattern (%d of 51)', [NSame]));
    Check(NGO = 0, Format('ImgLayerFx at 16 bits: whole pixels too (%d mixed)', [NGO]));
    Check(BandsSame(D), 'four bands as one (16 bits)');
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

{ ---------- a Pass Through group as a clipping base ---------- }

procedure TestPassBase(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
  Bg, Bs, Cl: TWsVec;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a Pass Through group as a clipping base, on the inks' + Tag);
  SetLength(Sp, 5);
  Sp[0] := Layer('Background', 'norm', 0, 0, 30, 10, 20, 10, 60, 0, Depth);
  Sp[1] := Divider(Depth);
  Sp[2] := Layer('M', 'mul ', 5, 0, 20, 10, 0, 50, 0, 0, Depth);
  Sp[3] := Folder('Pass', 'pass', Depth);
  Sp[4] := Layer('Clip', 'norm', 0, 0, 30, 10, 60, 0, 0, 0, Depth);
  Sp[4].Clip := 1;
  Sp[4].Opacity := 128;
  D := LoadBytes(MakeCmykPsd(Sp, 30, 10, Depth));
  A := nil;
  B := nil;
  try
    Check(D[2].IsGroup and (D[2].BlendMode = bmPassThrough) and D[3].Clipped, 'the structure' + Tag);
    Check(CmykCompositeSupported(D), 'on the inks' + Tag + ': ' + CmykFallbackReason(D));
    A := CompBy(D, True);
    B := CompBy(D, False);
    Bg := Vec4(20, 10, 60, 0);
    Bs := Mixed4(bmMultiply, Bg, Vec4(0, 50, 0, 0));
    Cl := Vec4(60, 0, 0, 0);
    Check(Diff(A[12, 5], VRgb(Mix4(Bs, Cl, 128 / 255))) <= 3,
      'the group''s colour over the backdrop, the clipped layer over it' + Tag);
    Check(Diff(A[2, 5], VRgb(Bg)) <= 2, 'outside the group: the backdrop' + Tag);
    Check(MaxDiff(A, B) <= 10, Format('near the general compositor%s (%d)', [Tag, MaxDiff(A, B)]));
    Check(BandsSame(D), 'four bands as one' + Tag);
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

{ ---------- adjustments ---------- }

function TwoLayerDoc(Depth: Integer): TImgDocument;
var
  Sp: TLayerSpecs;
begin
  SetLength(Sp, 2);
  Sp[0] := Layer('Background', 'norm', 0, 0, 30, 10, 20, 10, 60, 0, Depth);
  Sp[1] := Layer('C', 'norm', 10, 0, 10, 10, 60, 0, 0, 0, Depth);
  Result := LoadBytes(MakeCmykPsd(Sp, 30, 10, Depth));
end;

procedure TestAdjClips(Depth: Integer);
var
  D: TImgDocument;
  A: TRaster;
  Adj: TAdjustmentObject;
  Tag: string;
  Bg, Inv, Cl: TWsVec;
  X, Y, NI, NB, NO: Integer;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('layers clipped to an adjustment; an adjustment in Dissolve' + Tag);
  D := TwoLayerDoc(Depth);
  A := nil;
  try
    Adj := TAdjustmentObject.CreateAdjust('Inv', 30, 10, AdjustDefaults(akInvert));
    D.InsertObjectAt(1, Adj);
    D[2].Clipped := True;
    D.Changed;
    Check(D[1].IsAdjustment and D[2].Clipped, 'the structure' + Tag);
    Check(CmykCompositeSupported(D), 'on the inks' + Tag + ': ' + CmykFallbackReason(D));
    Bg := Vec4(20, 10, 60, 0);
    Inv := Vec4(80, 90, 40, 100);
    Cl := Vec4(60, 0, 0, 0);
    A := CompBy(D, True);
    Check(Diff(A[5, 5], VRgb(Inv)) <= 2, 'the backdrop inverted' + Tag);
    Check(Diff(A[15, 5], VRgb(Cl)) <= 2, 'the clipped layer over the inverted colours' + Tag);
    FreeAndNil(A);
    Adj.Opacity := 128;
    D.Changed;
    A := CompBy(D, True);
    Check(Diff(A[5, 5], VRgb(Mix4(Bg, Inv, 128 / 255))) <= 3, 'at 50 %: half inverted' + Tag);
    Check(Diff(A[15, 5], VRgb(Mix4(Bg, Cl, 128 / 255))) <= 3, 'at 50 %: the clipped layer half in' + Tag);
    Check(BandsSame(D), 'four bands as one' + Tag);
    FreeAndNil(A);
    (* Dissolve, nothing clipped *)
    D[2].Clipped := False;
    D[2].Visible := False;
    Adj.BlendMode := bmDissolve;
    D.Changed;
    Check(CmykCompositeSupported(D), 'an adjustment in Dissolve: on the inks' + Tag);
    A := CompBy(D, True);
    NI := 0; NB := 0; NO := 0;
    for Y := 0 to 9 do
      for X := 0 to 29 do
        if Diff(A[X, Y], VRgb(Inv)) <= 2 then Inc(NI)
        else if Diff(A[X, Y], VRgb(Bg)) <= 2 then Inc(NB)
        else Inc(NO);
    Check(NO = 0, Format('Dissolve: whole pixels (%d mixed)%s', [NO, Tag]));
    Check((NI > 60) and (NB > 60), Format('Dissolve: about half of each (%d, %d)%s', [NI, NB, Tag]));
    Check(BandsSame(D), 'Dissolve: four bands as one' + Tag);
  finally
    A.Free;
    D.Free;
  end;
end;

(* an RGB layer (no inks), black, at the right of the document *)
function BlackObj: TImgObject;
begin
  Result := TImgObject.Create('K', 10, 10);
  Result.Raster.Clear(MakePixel(0, 0, 0, 255));
  Result.Left := 20;
  Result.Top := 0;
end;

procedure TestAdjRgb16(Depth: Integer);
var
  D: TImgDocument;
  A, B: TRaster;
  P: TAdjustParams;
  Tag: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('an adjustment through RGB, mixed in RGB, on the inks' + Tag);
  D := TwoLayerDoc(Depth);
  A := nil;
  B := nil;
  try
    P := AdjustDefaults(akHueSat);
    P.Hue := 40;
    P.Saturation := -25;
    P.Lightness := 10;
    D.InsertObjectAt(2, TAdjustmentObject.CreateAdjust('HueSat', 30, 10, P));
    D[2].Opacity := 200;
    D.Changed;
    Check(CmykCompositeSupported(D) and not CmykAdjustmentsOnInks(D), 'Hue/Saturation: through RGB, on the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(MaxDiff(A, B) <= 3, Format('as the general compositor%s (%d)', [Tag, MaxDiff(A, B)]));
    Check(Diff(A[5, 5], VRgb(Vec4(20, 10, 60, 0))) > 6, 'the colours changed' + Tag);
    Check(BandsSame(D), 'four bands as one' + Tag);
    (* and layers clipped to it *)
    D[2].Opacity := 255;
    D.InsertObjectAt(3, BlackObj);
    D[3].Clipped := True;
    D.Changed;
    Check(CmykCompositeSupported(D), 'a layer clipped to it: on the inks ' + CmykFallbackReason(D));
    FreeAndNil(A);
    A := CompBy(D, True);
    Check(Diff(A[25, 5], MakePixel(0, 0, 0, 255)) <= 1, 'the clipped layer over the adjusted colours' + Tag);
    Check(BandsSame(D), 'clipped: four bands as one' + Tag);
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

{ ---------- text gamma ---------- }

procedure TestTextGamma(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A: TRaster;
  Tag: string;
  S, Bg, E, Pl: TWsVec;
  I: Integer;
  WS, G: Double;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('text mixed with a gamma, on the inks' + Tag);
  SetLength(Sp, 2);
  Sp[0] := Layer('Background', 'norm', 0, 0, 10, 4, 20, 10, 60, 0, Depth);
  Sp[1] := Layer('T', 'norm', 0, 0, 10, 4, 0, 0, 0, 100, Depth);
  Sp[1].EdgeA := 128;
  D := LoadBytes(MakeCmykPsd(Sp, 10, 4, Depth));
  A := nil;
  try
    G := 1.45;
    D[1].TextGammaBlend := True;
    D.TextGamma := G;
    D.Changed;
    Check(CmykCompositeSupported(D), 'on the inks' + Tag + ': ' + CmykFallbackReason(D));
    A := CompBy(D, True);
    S := Vec4(0, 0, 0, 100);
    Bg := Vec4(20, 10, 60, 0);
    WS := 128 / 255;
    for I := 0 to 3 do E[I] := Power(Power(S[I], G) * WS + Power(Bg[I], G) * (1 - WS), 1 / G);
    Pl := Mix4(Bg, S, WS);
    Check(Diff(A[0, 1], VRgb(E)) <= 2, 'the edge mixed in gamma space' + Tag);
    Check(Diff(A[0, 1], VRgb(Pl)) > 4, 'not the plain mix' + Tag);
    Check(Diff(A[5, 1], VRgb(S)) <= 1, 'inside: the text' + Tag);
    Check(BandsSame(D), 'four bands as one' + Tag);
  finally
    A.Free;
    D.Free;
  end;
end;

{ ---------- a shape's own stroke over its clipped layers ---------- }

function StrokedBaseDoc(Depth: Integer): TImgDocument;
var
  Sp: TLayerSpecs;
  Desc, St, Ct: TPsdDesc;
  V: TVecShape;
  Ex: TBytes;
begin
  SetLength(Sp, 3);
  Sp[0] := Layer('Back', 'norm', 0, 0, 40, 24, 0, 0, 0, 0, Depth);
  (* the shape's pixels (its fill; the path holds for them) *)
  Sp[1] := Layer('Shape', 'norm', 4, 4, 36, 20, 0, 20, 90, 0, Depth);
  Desc := NewPsdObject('null');
  try
    Cmyc(Desc, 'Clr ', 0, 20, 90, 0);
    Ex := Block('SoCo', Desc, 1, 16);
  finally
    Desc.Free;
  end;
  V := VecRectPath(4, 4, 36, 20);
  try
    Ex := Cat(Ex, RawBlock('vmsk', PsdVecBlock(V, 40, 24, 0, 0)));
  finally
    V.Free;
  end;
  St := NewPsdObject('strokeStyle');
  try
    St.SetLong('strokeStyleVersion', 2);
    St.SetBool('strokeEnabled', True);
    St.SetBool('fillEnabled', True);
    St.SetUnit('strokeStyleLineWidth', '#Pxl', 4);
    St.SetEnum('strokeStyleLineAlignment', 'strokeStyleLineAlignment', 'strokeStyleAlignInside');
    St.SetUnit('strokeStyleOpacity', '#Prc', 100);
    Ct := St.SetObj('strokeStyleContent', 'solidColorLayer');
    Cmyc(Ct, 'Clr ', 100, 0, 0, 0);
    Ex := Cat(Ex, Block('vstk', St, 1, 16));
  finally
    St.Free;
  end;
  Sp[1].Extra := Ex;
  Sp[2] := Layer('Clip', 'norm', 0, 0, 40, 24, 0, 100, 0, 0, Depth);
  Sp[2].Clip := 1;
  Result := LoadBytes(MakeCmykPsd(Sp, 40, 24, Depth));
end;

procedure TestStrokedBase(Depth: Integer);
var
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a shape''s own stroke over its clipped layers, on the inks' + Tag);
  D := StrokedBaseDoc(Depth);
  A := nil;
  B := nil;
  try
    Check((ObjVecShape(D[1]) <> nil) and D[2].Clipped, 'the structure' + Tag);
    Check(CmykCompositeSupported(D), 'on the inks' + Tag + ': ' + CmykFallbackReason(D));
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(Diff(A[20, 12], VRgb(Vec4(0, 100, 0, 0))) <= 3, 'inside: the clipped layer' + Tag);
    Check(Diff(A[5, 12], VRgb(Vec4(100, 0, 0, 0))) <= 3, 'the stroke over it, in its inks' + Tag);
    (* the general compositor draws the stroke from its RGB colour, not
       its inks: the same where it is *)
    Check(Diff(B[5, 12], MakePixel(0, 255, 255, 255)) <= 2, 'the general compositor: the stroke over it' + Tag);
    Check(Diff(B[20, 12], A[20, 12]) <= 3, 'the general compositor: the clipped layer inside' + Tag);
    Check(Diff(A[1, 1], VRgb(Vec4(0, 0, 0, 0))) <= 1, 'outside: the backdrop' + Tag);
    Check(BandsSame(D), 'four bands as one' + Tag);
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

{ ---------- every reason left ---------- }

procedure TestReasons;
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  F: TFxSpecs;
begin
  WriteLn('what still goes to the general compositor, named');
  (* a Pass Through group with effects as a clipping base *)
  SetLength(Sp, 5);
  Sp[0] := Layer('Background', 'norm', 0, 0, 30, 10, 20, 10, 60, 0, 8);
  Sp[1] := Divider(8);
  Sp[2] := Layer('M', 'mul ', 5, 0, 20, 10, 0, 50, 0, 0, 8);
  Sp[3] := Folder('Pass', 'pass', 8);
  SetLength(F, 1);
  F[0] := FxS('FrFX', 'Nrml', 100, 0, 0, 0, 100, 1, 0, 'OutF');
  Sp[3].Extra := Cat(Sp[3].Extra, FxBlock(F, False));
  Sp[4] := Layer('Clip', 'norm', 0, 0, 30, 10, 60, 0, 0, 0, 8);
  Sp[4].Clip := 1;
  D := LoadBytes(MakeCmykPsd(Sp, 30, 10, 8));
  try
    Check(not CmykCompositeSupported(D) and (Pos('Pass Through group with effects', CmykFallbackReason(D)) > 0),
      'a Pass Through base with effects: named (' + CmykFallbackReason(D) + ')');
  finally
    D.Free;
  end;
  D := TwoLayerDoc(8);
  try
    Check(CmykFallbackReason(D) = '', 'a plain document: no reason');
  finally
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    WriteLn('clipped knockouts reveal the clipping base');
    TestClipFloor(8, 0, False, False);
    TestClipFloor(8, 0, True, False);
    TestClipFloor(8, 1, False, False);
    TestClipFloor(8, 1, True, False);
    TestClipFloor(8, 2, False, False);
    TestClipFloor(8, 2, True, False);
    TestClipFloor(8, 0, True, True);
    TestClipFloor(8, 1, False, True);
    TestClipFloor(8, 2, True, True);
    TestClipFloor(16, 0, True, False);
    TestClipFloor(16, 1, False, True);
    TestClipFloor(16, 2, True, True);
    TestClipsOverKnock(8);
    TestClipsOverKnock(16);
    TestDissolve16;
    TestPassBase(8);
    TestPassBase(16);
    TestAdjClips(8);
    TestAdjClips(16);
    TestAdjRgb16(8);
    TestAdjRgb16(16);
    TestTextGamma(8);
    TestTextGamma(16);
    TestStrokedBase(8);
    TestStrokedBase(16);
    TestReasons;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestCmyk15: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
