program TestCmyk14;

(*
  FMXPaint - engine tests for the cmyk14 workstream, on CMYK PSDs made
  here (8 and 16 bits):
    - effects painted by ImgCmykFxMix (both stand-ins at once) give what
      ImgLayerFx's own two passes give for separable modes (the ports);
    - a colour overlay in Darker / Lighter Color is what a clipped layer
      of that colour in that mode gives (one whole colour chosen by
      (30 C + 59 M + 11 Y) K of the stored values); an outside stroke in
      Darker Color over the backdrop; an object in Darker Color whose
      interior effect goes over the backdrop on its own;
    - effects in Dissolve on the inks: every pixel the effect's inks or
      the content's (8 bits: the same pixels as the general compositor);
    - a Classic gradient's inks with Smoothness (Catmull-Rom, as round 13
      in RGB) and the midpoint (piecewise linear);
    - a noise gradient in the Lab model in a CMYK file;
    - a shape whose stroke is a Perceptual gradient over a solid or a
      Perceptual fill: drawn in inks;
    - four row bands give what one band gives.
  The match with Photoshop itself: TestPsdFidelity and the reference
  files of the report.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgLayersHi, ImgFile, ImgHiBit, ImgHiPar, ImgPsd,
  ImgPsdLayers, ImgPsdDesc, ImgCmyk, ImgWorkSpace, ImgCmykPlane, ImgCmykComp, ImgCmykFill, ImgCmykFx,
  ImgCmykGrad, ImgCmykFxMix, ImgLayerFx, ImgBlendOpts, ImgNoiseGrad, ImgPsdVector, ImgShapeEdit,
  ImgVecFill;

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

procedure TestParity(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
  F: TFxSpecs;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('ImgCmykFxMix: separable effects as the two passes' + Tag);
  SetLength(Sp, 4);
  Sp[0] := Layer('Back', 'norm', 0, 0, 40, 30, 20, 10, 60, 5, Depth);
  Sp[1] := Layer('L', 'norm', 6, 6, 16, 12, 70, 20, 10, 25, Depth);
  SetLength(F, 5);
  F[0] := FxS('DrSh', 'Mltp', 75, 0, 0, 0, 100, 4, 3, '');
  F[1] := FxS('IrGl', 'Scrn', 60, 0, 30, 90, 0, 3, 0, '');
  F[2] := FxS('SoFi', 'Ovrl', 60, 10, 80, 40, 5, 0, 0, '');
  F[3] := FxS('FrFX', 'Nrml', 100, 100, 0, 0, 0, 2, 0, 'OutF');
  F[4] := FxS('OrGl', 'CBrn', 50, 0, 50, 100, 0, 5, 0, '');
  Sp[1].Extra := Cat(FxBlock(F, False), FillOp(150));
  (* a Multiply object: its interior effects over the backdrop on their own *)
  Sp[2] := Layer('M', 'mul ', 20, 10, 14, 14, 10, 60, 30, 0, Depth);
  SetLength(F, 2);
  F[0] := FxS('IrSh', 'Nrml', 80, 0, 0, 0, 80, 3, 2, '');
  F[1] := FxS('SoFi', 'Scrn', 50, 60, 0, 20, 0, 0, 0, '');
  Sp[2].Extra := FxBlock(F, False);
  Sp[3] := Layer('I', 'scrn', 2, 18, 20, 10, 5, 5, 70, 10, Depth);
  SetLength(F, 2);
  F[0] := FxS('FrFX', 'Nrml', 100, 0, 100, 0, 0, 3, 0, 'CtrF');
  F[1] := FxS('SoFi', 'Mltp', 70, 50, 0, 0, 0, 0, 0, '');
  Sp[3].Extra := FxBlock(F, True);
  D := LoadBytes(MakeCmykPsd(Sp, 40, 30, Depth));
  A := nil;
  B := nil;
  try
    Check(LayerFxActive(D[1]) and LayerFxActive(D[2]) and LayerFxActive(D[3]), 'the effects read' + Tag);
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    A := CompMix(D, False);
    B := CompMix(D, True);
    Check(MaxDiff(A, B) <= 1, Format('painted together = the two passes%s (%d)', [Tag, MaxDiff(A, B)]));
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

procedure TestCoupledOverlay(Depth: Integer);
const
  Keys: array[0..1] of string = ('dkCl', 'lgCl');
  FxModes: array[0..1] of string = ('darkerColor', 'lighterColor');
var
  Sp: TLayerSpecs;
  D1, D2: TImgDocument;
  A, B: TRaster;
  Tag: string;
  M, P: Integer;
  F: TFxSpecs;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('overlays in Darker / Lighter Color on the inks' + Tag);
  for M := 0 to 1 do
    for P := 0 to 1 do
    begin
      SetLength(Sp, 2);
      Sp[0] := Layer('Back', 'norm', 0, 0, 12, 10, 0, 0, 0, 0, Depth);
      (* two contents: one darker than the overlay by 4-ink lum, one lighter *)
      if P = 0 then Sp[1] := Layer('L', 'norm', 2, 2, 8, 6, 70, 20, 10, 25, Depth)
      else Sp[1] := Layer('L', 'norm', 2, 2, 8, 6, 5, 10, 5, 0, Depth);
      SetLength(F, 1);
      F[0] := FxS('SoFi', FxModes[M], 100, 10, 80, 40, 5, 0, 0, '');
      Sp[1].Extra := FxBlock(F, False);
      D1 := LoadBytes(MakeCmykPsd(Sp, 12, 10, Depth));
      SetLength(Sp, 3);
      Sp[1].Extra := nil;
      Sp[2] := Layer('C', Keys[M], 2, 2, 8, 6, 10, 80, 40, 5, Depth);
      Sp[2].Clip := 1;
      D2 := LoadBytes(MakeCmykPsd(Sp, 12, 10, Depth));
      A := nil;
      B := nil;
      try
        Check(LayerFxActive(D1[1]) and (ObjFx(D1[1])[0].Mode = D2[2].BlendMode), 'the overlay''s mode read: ' +
          Keys[M] + Tag);
        Check(CmykCompositeSupported(D1), 'composited from the inks: ' + Keys[M] + Tag);
        A := Comp(D1);
        B := Comp(D2);
        Check(MaxDiff(A, B) <= 1, Format('as a clipped %s layer%s %d (%d)', [Keys[M], Tag, P, MaxDiff(A, B)]));
      finally
        A.Free;
        B.Free;
        D1.Free;
        D2.Free;
      end;
    end;
end;

procedure TestCoupledOuter(Depth: Integer);
const
  FxModes: array[0..1] of string = ('darkerColor', 'lighterColor');
  Modes: array[0..1] of TBlendMode = (bmDarkerColor, bmLighterColor);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A: TRaster;
  Tag: string;
  M, P: Integer;
  F: TFxSpecs;
  Bk, St: TWsVec;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('an outside stroke in Darker / Lighter Color over the backdrop' + Tag);
  for M := 0 to 1 do
    for P := 0 to 1 do
    begin
      SetLength(Sp, 2);
      if P = 0 then
      begin
        Sp[0] := Layer('Back', 'norm', 0, 0, 16, 12, 20, 10, 60, 0, Depth);
        Bk := Vec4(20, 10, 60, 0);
      end
      else
      begin
        Sp[0] := Layer('Back', 'norm', 0, 0, 16, 12, 60, 70, 20, 40, Depth);
        Bk := Vec4(60, 70, 20, 40);
      end;
      Sp[1] := Layer('L', 'norm', 4, 4, 8, 4, 0, 0, 0, 0, Depth);
      SetLength(F, 1);
      F[0] := FxS('FrFX', FxModes[M], 100, 0, 100, 0, 0, 2, 0, 'OutF');
      Sp[1].Extra := FxBlock(F, False);
      D := LoadBytes(MakeCmykPsd(Sp, 16, 12, Depth));
      A := nil;
      try
        Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
        A := Comp(D);
        St := Vec4(0, 100, 0, 0);
        Check(Diff(A[3, 6], VRgb(Mixed4(Modes[M], Bk, St))) <= 1,
          Format('the stroke: one whole colour by 4-ink lum (%s %d%s)', [FxModes[M], P, Tag]));
        Check(Diff(A[1, 1], VRgb(Bk)) <= 1, 'the backdrop outside' + Tag);
        Check(Diff(A[8, 6], VRgb(Vec4(0, 0, 0, 0))) <= 1, 'the layer inside' + Tag);
      finally
        A.Free;
        D.Free;
      end;
    end;
end;

procedure TestSeparateCoupled(Depth: Integer);
var
  Sp: TLayerSpecs;
  D1, D2: TImgDocument;
  A, B: TRaster;
  Tag: string;
  F: TFxSpecs;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('an object in Darker Color: its overlay over the backdrop on its own' + Tag);
  SetLength(Sp, 2);
  Sp[0] := Layer('Back', 'norm', 0, 0, 12, 10, 30, 20, 50, 10, Depth);
  Sp[1] := Layer('L', 'dkCl', 2, 2, 8, 6, 5, 5, 5, 0, Depth);
  SetLength(F, 1);
  F[0] := FxS('SoFi', 'Nrml', 100, 10, 80, 40, 5, 0, 0, '');
  Sp[1].Extra := FxBlock(F, False);
  D1 := LoadBytes(MakeCmykPsd(Sp, 12, 10, Depth));
  Sp[1] := Layer('L', 'dkCl', 2, 2, 8, 6, 10, 80, 40, 5, Depth);
  D2 := LoadBytes(MakeCmykPsd(Sp, 12, 10, Depth));
  A := nil;
  B := nil;
  try
    Check(CmykCompositeSupported(D1), 'composited from the inks' + Tag);
    A := Comp(D1);
    B := Comp(D2);
    Check(MaxDiff(A, B) <= 1, Format('as a layer of the overlay''s inks in Darker Color%s (%d)', [Tag, MaxDiff(A, B)]));
    Check(Diff(A[5, 5], VRgb(Mixed4(bmDarkerColor, Vec4(30, 20, 50, 10), Vec4(10, 80, 40, 5)))) <= 1,
      'one whole colour' + Tag);
  finally
    A.Free;
    B.Free;
    D1.Free;
    D2.Free;
  end;
end;

procedure TestDissolve(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
  F: TFxSpecs;
  X, Y, NS, NB, NOther, NSame: Integer;
  Bk, St: TPixel;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('effects in Dissolve on the inks' + Tag);
  SetLength(Sp, 3);
  Sp[0] := Layer('Back', 'norm', 0, 0, 40, 30, 20, 10, 60, 0, Depth);
  Sp[1] := Layer('L', 'norm', 10, 8, 20, 14, 0, 0, 0, 0, Depth);
  SetLength(F, 1);
  F[0] := FxS('FrFX', 'Dslv', 50, 0, 100, 0, 0, 6, 0, 'OutF');
  Sp[1].Extra := FxBlock(F, False);
  (* an object in Dissolve with an effect *)
  Sp[2] := Layer('Dv', 'diss', 0, 26, 40, 4, 80, 0, 0, 0, Depth);
  Sp[2].Opacity := 128;
  SetLength(F, 1);
  F[0] := FxS('SoFi', 'Nrml', 100, 0, 0, 100, 0, 0, 0, '');
  Sp[2].Extra := FxBlock(F, False);
  D := LoadBytes(MakeCmykPsd(Sp, 40, 30, Depth));
  A := nil;
  B := nil;
  try
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Bk := VRgb(Vec4(20, 10, 60, 0));
    St := VRgb(Vec4(0, 100, 0, 0));
    NS := 0; NB := 0; NOther := 0; NSame := 0;
    for Y := 3 to 5 do
      for X := 12 to 28 do
      begin
        if Diff(A[X, Y], St) <= 1 then Inc(NS)
        else if Diff(A[X, Y], Bk) <= 1 then Inc(NB)
        else Inc(NOther);
        if ((Diff(A[X, Y], St) <= 1) = (Diff(B[X, Y], St) < Diff(B[X, Y], Bk))) then Inc(NSame);
      end;
    (* cmyk15: at 16 bits too (ImgLayerFx used to draw an outer Dissolve
       as Normal at 16 bits) *)
    Check(NOther = 0, Format('the stroke: its inks or the backdrop''s (%d other)%s', [NOther, Tag]));
    Check((NS > 10) and (NB > 10), Format('about half of each (%d, %d)%s', [NS, NB, Tag]));
    Check(NSame = 51, Format('the general compositor''s pattern (%d of 51)%s', [NSame, Tag]));
    (* the general compositor: the same pixels, the colour rebuilt from RGB *)
    Check(MaxDiff(A, B) <= 130, Format('near the general compositor%s (%d)', [Tag, MaxDiff(A, B)]));
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

procedure TestClassicInks;
var
  G: TFxGradient;
  Inks: TCmykInkArr;
  Ink, Ink2: TCmykInk;
  Ok: Boolean;
  I, C: Integer;
begin
  WriteLn('a Classic gradient''s inks: Smoothness (Catmull-Rom) and the midpoint');
  G := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  SetLength(G.Stops, 3);
  G.Stops[0].Loc := 0; G.Stops[0].Mid := 50;
  G.Stops[1].Loc := 1024; G.Stops[1].Mid := 50;
  G.Stops[2].Loc := 4096; G.Stops[2].Mid := 25;
  SetLength(Inks, 3);
  Inks[0][0] := 0.0; Inks[0][1] := 1.0; Inks[0][2] := 0.2; Inks[0][3] := 0.0;
  Inks[1][0] := 0.5; Inks[1][1] := 0.2; Inks[1][2] := 0.2; Inks[1][3] := 0.3;
  Inks[2][0] := 1.0; Inks[2][1] := 0.0; Inks[2][2] := 0.9; Inks[2][3] := 0.1;
  G.Smooth := 0;
  (* the midpoint: piecewise linear, half-way at the midpoint *)
  CmykGradientInkAt(G, Inks, 0.25 + 0.75 * 0.25, Ink);
  Check(Abs(Ink[0] - 0.75) < 1e-6, Format('the midpoint at 25 %%: half-way there (%.4f)', [Ink[0]]));
  CmykGradientInkAt(G, Inks, 0.125, Ink);
  Check(Abs(Ink[1] - 0.6) < 1e-6, 'linear without smoothness');
  G.Smooth := 100;
  Ok := True;
  for I := 0 to 2 do
  begin
    CmykGradientInkAt(G, Inks, G.Stops[I].Loc / 4096, Ink);
    for C := 0 to 3 do if Abs(Ink[C] - Inks[I][C]) > 1e-6 then Ok := False;
  end;
  Check(Ok, 'smooth: every stop keeps its inks');
  CmykGradientInkAt(G, Inks, 0.125, Ink);
  G.Smooth := 0;
  CmykGradientInkAt(G, Inks, 0.125, Ink2);
  Check(Abs(Ink[0] - Ink2[0]) > 1e-4, 'smooth: not the straight line');
  Check((Ink[1] >= 0.2 - 1e-9) and (Ink[1] <= 1 + 1e-9), 'smooth: held to the segment''s two values');
  G.Smooth := 100;
  (* a straight run stays straight (Catmull-Rom tangents on a line) *)
  Inks[0][2] := 0.2; Inks[1][2] := 0.2; Inks[2][2] := 0.2;
  CmykGradientInkAt(G, Inks, 0.6, Ink);
  Check(Abs(Ink[2] - 0.2) < 1e-6, 'smooth: a constant ink stays constant');
end;

procedure TestNoiseLab;
var
  G, DG: TFxGradient;
  Inks: TCmykInkArr;
  Ws: TWsBlender;
  V: TWsVec;
  I, C: Integer;
  Err, ErrR: Double;
begin
  WriteLn('noise gradients in a CMYK file: the Lab and RGB models separated');
  Ws := WsBlenderOf(wsCmyk, nil);
  Check(Ws <> nil, 'the default CMYK transform');
  if Ws = nil then Exit;
  G := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  G.Noise := True;
  G.NSeed := 12345;
  G.NRough := 0.5;
  G.NRestrict := False;
  G.NTransp := False;
  (* Lab 50 0 0 everywhere: the grey of L 50 (sRGB 119) *)
  G.NModel := NoiseModelLab;
  G.NMin[0] := 0.5; G.NMin[1] := 128 / 255; G.NMin[2] := 128 / 255; G.NMin[3] := 0;
  G.NMax := G.NMin;
  G.NMax[3] := 0;
  CmykDenseGradient(G, 'Gcls', Ws, nil, DG, Inks);
  Ws.ToSpace(119 / 255, 119 / 255, 119 / 255, V);
  Err := 0;
  for I := 0 to High(Inks) do
    for C := 0 to 3 do Err := Max(Err, Abs(Inks[I][C] - (1 - V[C])));
  Check(Err < 0.05, Format('Lab model: the separation of L 50 (%.3f)', [Err]));
  (* the RGB model: Adobe RGB (1998) 50 % grey, near sRGB 50 % grey *)
  G.NModel := NoiseModelRGB;
  G.NMin[0] := 0.5; G.NMin[1] := 0.5; G.NMin[2] := 0.5;
  G.NMax := G.NMin;
  CmykDenseGradient(G, 'Gcls', Ws, nil, DG, Inks);
  Ws.ToSpace(0.5, 0.5, 0.5, V);
  ErrR := 0;
  for I := 0 to High(Inks) do
    for C := 0 to 3 do ErrR := Max(ErrR, Abs(Inks[I][C] - (1 - V[C])));
  Check(ErrR < 0.05, Format('RGB model: the separation of a 50 %% grey (%.3f)', [ErrR]));
  (* an Adobe RGB red is redder than sRGB's: more magenta and yellow
     than what sRGB 255 0 0 needs is not possible; at least not less cyan *)
  G.NMin[0] := 0.8; G.NMin[1] := 0.4; G.NMin[2] := 0.2;
  G.NMax := G.NMin;
  CmykDenseGradient(G, 'Gcls', Ws, nil, DG, Inks);
  Ws.ToSpace(0.8, 0.4, 0.2, V);
  Check(Inks[0][0] <= (1 - V[0]) + 0.02, 'RGB model: Adobe RGB, no more cyan than sRGB''s');
end;

(* a shape (rectangle 4,4 - 36,20) with a solid or a Perceptual gradient
   fill and a Perceptual gradient stroke, in a CMYK file *)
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

function ShapeDoc(Depth: Integer; GradFill, ClassicStroke: Boolean): TImgDocument;
var
  Sp: TLayerSpecs;
  Desc, St, Ct: TPsdDesc;
  V: TVecShape;
  Ex: TBytes;
  Method: string;
begin
  SetLength(Sp, 2);
  Sp[0] := Layer('Back', 'norm', 0, 0, 40, 24, 0, 0, 0, 0, Depth);
  Sp[1] := Layer('Shape', 'norm', 0, 0, 0, 0, 0, 0, 0, 0, Depth);
  if GradFill then
  begin
    Desc := NewPsdObject('null');
    GradInto(Desc, 15, 85, 30, 10, 80, 5, 60, 35, 'Perc');
    try
      Ex := Block('GdFl', Desc, 1, 16);
    finally
      Desc.Free;
    end;
  end
  else
  begin
    Desc := NewPsdObject('null');
    try
      Cmyc(Desc, 'Clr ', 0, 20, 90, 0);
      Ex := Block('SoCo', Desc, 1, 16);
    finally
      Desc.Free;
    end;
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
    if ClassicStroke then Method := 'Gcls' else Method := 'Perc';
    Ct := St.SetObj('strokeStyleContent', 'gradientLayer');
    GradInto(Ct, 100, 0, 0, 0, 0, 0, 0, 100, Method);
    Ex := Cat(Ex, Block('vstk', St, 1, 16));
  finally
    St.Free;
  end;
  Sp[1].Extra := Ex;
  Result := LoadBytes(MakeCmykPsd(Sp, 40, 24, Depth));
end;

procedure TestMixedStroke(Depth: Integer);
var
  D: TImgDocument;
  P: TCmykPlane;
  Mx, I, F: Integer;
  Tag: string;
  Rs: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a Perceptual gradient stroke over a fill, in inks' + Tag);
  if Depth = 16 then Mx := 65535 else Mx := 255;
  for F := 0 to 2 do
  begin
    D := ShapeDoc(Depth, F >= 1, F = 2);
    try
      Rs := PsdLastReasons;
      Check(Pos('inks rebuilt from RGB', Rs) = 0, Format('drawn in inks%s %d: %s', [Tag, F, Rs]));
      Check(ObjVecShapeRaw(D[1]) <> nil, 'the path read' + Tag);
      P := ObjCmykPlane(D[1]);
      Check(P <> nil, 'the shape has inks' + Tag);
      if P = nil then Continue;
      (* the stroke at the left: cyan; at the right: black *)
      I := ((12 - D[1].Top) * P.Width + (5 - D[1].Left)) * 4;
      Check(Abs((1 - P.Data[I] / Mx) - 1) < 0.08, Format('the stroke''s left end: cyan%s %d (%.3f)',
        [Tag, F, 1 - P.Data[I] / Mx]));
      I := ((12 - D[1].Top) * P.Width + (34 - D[1].Left)) * 4;
      Check(Abs((1 - P.Data[I + 3] / Mx) - 1) < 0.1, Format('the stroke''s right end: black%s %d (%.3f)',
        [Tag, F, 1 - P.Data[I + 3] / Mx]));
      I := ((12 - D[1].Top) * P.Width + (20 - D[1].Left)) * 4;
      if F = 0 then
        Check((Abs((1 - P.Data[I + 2] / Mx) - 0.9) < 0.01) and (Abs((1 - P.Data[I + 1] / Mx) - 0.2) < 0.01),
          'the solid fill''s own inks inside' + Tag)
      else
        Check(Abs((1 - P.Data[I + 1] / Mx) - 0.45) < 0.2, Format('the Perceptual fill inside%s (%.3f)',
          [Tag, 1 - P.Data[I + 1] / Mx]));
      Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    finally
      D.Free;
    end;
  end;
end;

procedure SetKo(O: TImgObject; V: Byte);
var
  B: TBlendOptions;
begin
  B := GetBlendOptions(O);
  B.Knockout := V;
  SetBlendOptions(O, B);
end;

procedure TestKnockouts(Depth: Integer);
var
  Sp: TLayerSpecs;
  D, D2: TImgDocument;
  A, B, A2: TRaster;
  Tag: string;
  F: TFxSpecs;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('knockout with effects: a group, a clipping base, clipped layers' + Tag);
  (* a group with a stroke that knocks out to the Background, fill 40 % *)
  SetLength(Sp, 5);
  Sp[0] := Layer('Background', 'norm', 0, 0, 30, 20, 20, 10, 60, 0, Depth);
  Sp[1] := Layer('Mid', 'norm', 0, 0, 30, 20, 0, 90, 90, 0, Depth);
  Sp[2] := Divider(Depth);
  Sp[3] := Layer('L', 'norm', 8, 5, 14, 10, 70, 20, 0, 10, Depth);
  Sp[4] := Folder('Group', 'norm', Depth);
  SetLength(F, 1);
  F[0] := FxS('FrFX', 'Nrml', 100, 0, 0, 0, 100, 2, 0, 'OutF');
  Sp[4].Extra := Cat(Cat(Sp[4].Extra, FxBlock(F, False)), Cat(Knock(KnockDeep), FillOp(102)));
  D := LoadBytes(MakeCmykPsd(Sp, 30, 20, Depth));
  (* the same without the layer it knocks out *)
  Sp[1] := Layer('Mid', 'norm', 0, 0, 1, 1, 0, 90, 90, 0, Depth);
  Sp[1].Opacity := 0;
  D2 := LoadBytes(MakeCmykPsd(Sp, 30, 20, Depth));
  A := nil;
  A2 := nil;
  B := nil;
  try
    Check(D[D.Count - 1].IsGroup and (ObjKnockout(D[D.Count - 1]) = KnockDeep), 'the group knocks out' + Tag);
    Check(CmykCompositeSupported(D), 'a group with effects that knocks out: on the inks' + Tag);
    A := CompBy(D, True);
    A2 := CompBy(D2, True);
    Check(Diff(A[15, 10], A2[15, 10]) <= 1, 'under the group: the Background, not the layer between' + Tag);
    Check(Diff(A[2, 2], VRgb(Vec4(0, 90, 90, 0))) <= 3, 'outside: the layer between' + Tag);
    Check(Diff(A[7, 10], VRgb(Vec4(0, 0, 0, 100))) <= 1, 'the group''s stroke' + Tag);
  finally
    A.Free;
    A2.Free;
    D.Free;
    D2.Free;
  end;
  (* a clipping base with a stroke; a layer clipped to it knocks out with
     fill 0 (cmyk15: to the base, Photoshop's rule as Patchy pins it,
     not to the Background) *)
  SetLength(Sp, 4);
  Sp[0] := Layer('Background', 'norm', 0, 0, 30, 20, 20, 10, 60, 0, Depth);
  Sp[1] := Layer('Mid', 'norm', 0, 0, 30, 20, 0, 90, 90, 0, Depth);
  Sp[2] := Layer('Base', 'norm', 5, 4, 20, 12, 70, 20, 0, 10, Depth);
  SetLength(F, 1);
  F[0] := FxS('FrFX', 'Nrml', 100, 0, 0, 0, 100, 2, 0, 'OutF');
  Sp[2].Extra := FxBlock(F, False);
  Sp[3] := Layer('Hole', 'norm', 10, 0, 6, 20, 50, 50, 50, 50, Depth);
  Sp[3].Clip := 1;
  Sp[3].Extra := Cat(Knock(KnockDeep), FillOp(0));
  D := LoadBytes(MakeCmykPsd(Sp, 30, 20, Depth));
  A := nil;
  B := nil;
  try
    Check(D[3].Clipped and (ObjKnockout(D[3]) = KnockDeep), 'clipped, knocks out' + Tag);
    Check(CmykCompositeSupported(D), 'a clipped knockout under a base with effects: on the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(Diff(A[12, 10], VRgb(Vec4(70, 20, 0, 10))) <= 3, 'the clipped layer: a hole to the base' + Tag);
    Check(Diff(A[7, 10], VRgb(Vec4(70, 20, 0, 10))) <= 3, 'the base beside it' + Tag);
    Check(Diff(A[12, 0], VRgb(Vec4(0, 90, 90, 0))) <= 3, 'outside the base: the layer between' + Tag);
    Check(Diff(A[7, 10], B[7, 10]) <= 2, 'as the general compositor beside it' + Tag);
    (* the base knocks out itself *)
    D[2].Name := 'Base';
    SetKo(D[2], KnockDeep);
    D.Changed;
    Check(CmykCompositeSupported(D), 'a base with effects that knocks out: on the inks' + Tag);
    (* shallow: to the group's backdrop; in a Pass Through group that is a
       band's copy: not prepared before the bands *)
    SetKo(D[2], KnockNone);
    SetKo(D[3], KnockShallow);
    D.Changed;
    Check(CmykCompositeSupported(D), 'shallow at the top level: on the inks' + Tag);
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
  SetLength(Sp, 6);
  Sp[0] := Layer('Background', 'norm', 0, 0, 30, 20, 20, 10, 60, 0, Depth);
  Sp[1] := Divider(Depth);
  Sp[2] := Layer('Base', 'norm', 5, 4, 20, 12, 70, 20, 0, 10, Depth);
  SetLength(F, 1);
  F[0] := FxS('FrFX', 'Nrml', 100, 0, 0, 0, 100, 2, 0, 'OutF');
  Sp[2].Extra := FxBlock(F, False);
  Sp[3] := Layer('Hole', 'norm', 10, 0, 6, 20, 50, 50, 50, 50, Depth);
  Sp[3].Clip := 1;
  Sp[3].Extra := Cat(Knock(KnockShallow), FillOp(0));
  Sp[4] := Folder('Pass', 'pass', Depth);
  Sp[5] := Layer('Top', 'norm', 0, 18, 30, 2, 10, 10, 10, 10, Depth);
  D := LoadBytes(MakeCmykPsd(Sp, 30, 20, Depth));
  A := nil;
  try
    (* cmyk15: the clipped layer reveals the base wherever the group is *)
    Check(CmykCompositeSupported(D), 'shallow inside a Pass Through group: on the inks' + Tag);
    A := CompBy(D, True);
    Check(Diff(A[12, 10], VRgb(Vec4(70, 20, 0, 10))) <= 3, 'in a Pass Through group: the base' + Tag);
    FreeAndNil(A);
    Check(D[3].IsGroup, 'the group' + Tag);
    D[3].BlendMode := bmNormal;
    D.Changed;
    Check(CmykCompositeSupported(D), 'shallow inside an isolated group: on the inks' + Tag);
    A := CompBy(D, True);
    Check(Diff(A[12, 10], VRgb(Vec4(70, 20, 0, 10))) <= 3, 'in an isolated group: the base' + Tag);
  finally
    A.Free;
    D.Free;
  end;
end;

(* a layer that knocks out, fill 0, with an outside stroke: the stroke
   that shares its soft edge gives way to its shape (TwelveMonkeys
   fruit-cmyk-MeSa: the stroke's inner edge mean 0.53 -> 0.11) *)
procedure TestKnockEdge(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A: TRaster;
  Tag: string;
  F: TFxSpecs;
  P: TPixel;
  Bk, St, Md: TWsVec;
  I: Integer;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a knockout''s soft edge under its outside stroke' + Tag);
  SetLength(Sp, 3);
  Sp[0] := Layer('Background', 'norm', 0, 0, 30, 20, 0, 0, 0, 0, Depth);
  Sp[1] := Layer('Mid', 'norm', 0, 0, 30, 20, 0, 90, 90, 0, Depth);
  Sp[2] := Layer('K', 'norm', 10, 4, 10, 12, 70, 20, 0, 10, Depth);
  Sp[2].EdgeA := 128;
  SetLength(F, 1);
  F[0] := FxS('FrFX', 'Nrml', 100, 100, 0, 100, 0, 2, 0, 'OutF');
  Sp[2].Extra := Cat(FxBlock(F, False), Cat(Knock(KnockDeep), FillOp(0)));
  D := LoadBytes(MakeCmykPsd(Sp, 30, 20, Depth));
  A := nil;
  try
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    A := CompBy(D, True);
    (* the half-covered column: half the Background, half the stroke,
       none of the layer between *)
    Bk := Vec4(0, 0, 0, 0);
    St := Vec4(100, 0, 100, 0);
    for I := 0 to 3 do Md[I] := (Bk[I] + St[I]) / 2;
    P := A[10, 10];
    Check(Diff(P, VRgb(Md)) <= 6, Format('half the Background, half the stroke%s (%d)', [Tag, Diff(P, VRgb(Md))]));
    Check(Diff(A[14, 10], VRgb(Bk)) <= 1, 'inside: the Background' + Tag);
    Check(Diff(A[9, 10], VRgb(St)) <= 3, Format('outside: the stroke%s (%d)', [Tag, Diff(A[9, 10], VRgb(St))]));
  finally
    A.Free;
    D.Free;
  end;
end;

procedure TestClipsOver(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B, M: TRaster;
  Tag: string;
  F: TFxSpecs;
  I: Integer;
  Same: Boolean;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('''clips over'': the base''s Inner Shadow over its clipped layers, on the inks' + Tag);
  SetLength(Sp, 3);
  Sp[0] := Layer('Background', 'norm', 0, 0, 40, 30, 30, 40, 0, 60, Depth);
  Sp[1] := Layer('Base', 'norm', 6, 5, 28, 20, 10, 20, 70, 40, Depth);
  SetLength(F, 2);
  (* white effects: the same colour in RGB and in inks *)
  F[0] := FxS('IrSh', 'Scrn', 90, 0, 0, 0, 0, 3, 4, '');
  F[1] := FxS('FrFX', 'Nrml', 100, 0, 0, 0, 0, 2, 0, 'OutF');
  (* "Blend clipped layers as group" off, "Blend interior effects as group" on *)
  Sp[1].Extra := Cat(Cat(FxBlock(F, True), RawBlock('clbl', [0, 0, 0, 0])), FillOp(180));
  Sp[2] := Layer('Clip', 'mul ', 10, 0, 20, 30, 60, 0, 10, 0, Depth);
  Sp[2].Clip := 1;
  D := LoadBytes(MakeCmykPsd(Sp, 40, 30, Depth));
  A := nil;
  B := nil;
  M := nil;
  try
    Check(LayerFxClipsOver(D[1]), 'clips over read' + Tag);
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    (* the mixes differ only by the profile's curve (stored values vs RGB) *)
    Check(MaxDiff(A, B) <= 12, Format('near the general compositor (white effects)%s (%d)', [Tag, MaxDiff(A, B)]));
    (* the shadow falls on the clipped layer near the base's top left *)
    Check(A[11, 6].G > A[20, 15].G + 20, 'the Inner Shadow over the clipped layer' + Tag);
    M := CompMix(D, True);
    Check(MaxDiff(A, M) <= 1, Format('ImgCmykFxMix: as the two passes%s (%d)', [Tag, MaxDiff(A, M)]));
    FreeAndNil(A);
    FreeAndNil(B);
    A := TRaster.Create(D.Width, D.Height);
    B := TRaster.Create(D.Width, D.Height);
    HiBandMinPixels := 1;
    HiParallelInstall(1);
    D.Changed;
    D.Composite(A, False);
    HiParallelInstall(4);
    D.Changed;
    D.Composite(B, False);
    HiParallelInstall(1);
    Same := True;
    for I := 0 to D.Width * D.Height - 1 do
      if (A.Data[I].R <> B.Data[I].R) or (A.Data[I].G <> B.Data[I].G) or (A.Data[I].B <> B.Data[I].B) then
        Same := False;
    Check(Same, 'four bands as one' + Tag);
  finally
    A.Free;
    B.Free;
    M.Free;
    D.Free;
  end;
end;

procedure TestBands(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
  Same: Boolean;
  I: Integer;
  F: TFxSpecs;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('row bands: Darker / Lighter Color and Dissolve effects' + Tag);
  SetLength(Sp, 4);
  Sp[0] := Layer('Background', 'norm', 0, 0, 40, 40, 20, 10, 60, 0, Depth);
  Sp[1] := Layer('A', 'norm', 5, 5, 20, 20, 70, 20, 0, 10, Depth);
  SetLength(F, 3);
  F[0] := FxS('DrSh', 'darkerColor', 90, 0, 0, 80, 40, 3, 4, '');
  F[1] := FxS('SoFi', 'lighterColor', 100, 5, 10, 70, 0, 0, 0, '');
  F[2] := FxS('FrFX', 'Dslv', 60, 0, 100, 100, 0, 3, 0, 'OutF');
  Sp[1].Extra := FxBlock(F, False);
  Sp[2] := Layer('B', 'lgCl', 15, 15, 20, 20, 10, 60, 30, 0, Depth);
  SetLength(F, 2);
  F[0] := FxS('IrGl', 'darkerColor', 80, 90, 0, 0, 20, 4, 0, '');
  F[1] := FxS('OrGl', 'lighterColor', 70, 0, 0, 40, 0, 5, 0, '');
  Sp[2].Extra := FxBlock(F, False);
  Sp[3] := Layer('C', 'norm', 0, 30, 40, 10, 30, 30, 0, 0, Depth);
  SetLength(F, 1);
  F[0] := FxS('FrFX', 'darkerColor', 100, 0, 0, 0, 100, 2, 0, 'CtrF');
  Sp[3].Extra := FxBlock(F, True);
  D := LoadBytes(MakeCmykPsd(Sp, 40, 40, Depth));
  A := TRaster.Create(0, 0);
  B := TRaster.Create(0, 0);
  try
    HiBandMinPixels := 1;
    HiParallelInstall(1);
    A.SetSize(D.Width, D.Height);
    D.Changed;
    D.Composite(A, False);
    HiParallelInstall(4);
    B.SetSize(D.Width, D.Height);
    D.Changed;
    D.Composite(B, False);
    HiParallelInstall(1);
    Same := True;
    for I := 0 to D.Width * D.Height - 1 do
      if (A.Data[I].R <> B.Data[I].R) or (A.Data[I].G <> B.Data[I].G) or (A.Data[I].B <> B.Data[I].B) or
        (A.Data[I].A <> B.Data[I].A) then Same := False;
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    Check(Same, 'four bands as one' + Tag);
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestParity(8);
    TestParity(16);
    TestCoupledOverlay(8);
    TestCoupledOverlay(16);
    TestCoupledOuter(8);
    TestCoupledOuter(16);
    TestSeparateCoupled(8);
    TestSeparateCoupled(16);
    TestDissolve(8);
    TestDissolve(16);
    TestClassicInks;
    TestNoiseLab;
    TestMixedStroke(8);
    TestMixedStroke(16);
    TestKnockouts(8);
    TestKnockouts(16);
    TestKnockEdge(8);
    TestKnockEdge(16);
    TestClipsOver(8);
    TestClipsOver(16);
    TestBands(8);
    TestBands(16);
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestCmyk14: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
