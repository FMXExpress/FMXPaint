program TestCmyk13;

(*
  FMXPaint - engine tests for the cmyk13 workstream, on CMYK PSDs made
  here (8 and 16 bits):
    - the merged image of a CMYK file with transparency is matted over
      white in the stored inks; un-matting gives the inks back;
    - knockout (deep to the Background, shallow in a group) on the inks
      gives what the general compositor gives;
    - effects on a group and on a clipping base, drawn on the
      group's (clipping group's) composite in inks;
    - a colour overlay in Hue mode is what a clipped Hue layer of the same
      colour gives (Hue, Saturation, Color, Luminosity on the inks);
    - gradients mixed as light (Perceptual, Linear, Smooth) as a dense
      Classic gradient whose stops keep their own inks; Stripes; a
      Perceptual gradient fill layer without pixels gets inks;
    - a pattern's registered inks;
    - a frame's stroke drawn by the CMYK compositor;
    - four row bands give what one band gives (groups and clipping bases
      with effects, knockout).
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
  ImgCmykGrad, ImgLayerFx, ImgBlendOpts, ImgFrame;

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
        for J := 0 to N - 1 do WSample(LI, Mx, Depth);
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

procedure TestUnmatte;
var
  C, A, A8: TBytes;
  I, V, Al: Integer;
  Ok: Boolean;
begin
  WriteLn('un-matting the merged image (matted over white in the stored inks)');
  SetLength(C, 256);
  SetLength(A, 256);
  Ok := True;
  for I := 0 to 255 do
  begin
    V := (I * 37) mod 256;
    Al := 1 + (I * 101) mod 255;
    (* over white, in stored values: 255 = no ink *)
    C[I] := Round((V * Al + 255 * (255 - Al)) / 255);
    A[I] := Al;
  end;
  CmykUnmattePlane8(C, A, 256);
  for I := 0 to 255 do
  begin
    V := (I * 37) mod 256;
    Al := A[I];
    if Abs(C[I] - V) > 255 / Al + 1 then Ok := False;
  end;
  Check(Ok, 'every value back (within the rounding of its alpha)');
  SetLength(C, 2);
  SetLength(A, 1);
  C[0] := 200;
  C[1] := 255;
  A[0] := 0;
  CmykUnmattePlane8(C, A, 2);
  Check(C[0] = 200, 'no alpha: left as it is');
  (* 16 bits, big-endian *)
  SetLength(C, 4);
  SetLength(A, 4);
  A8 := nil;
  V := 20000;
  Al := 40000;
  I := Round((V * Al + 65535.0 * (65535 - Al)) / 65535);
  C[0] := I shr 8;
  C[1] := I and $FF;
  C[2] := $FF;
  C[3] := $FF;
  A[0] := Al shr 8;
  A[1] := Al and $FF;
  A[2] := $FF;
  A[3] := $FF;
  CmykUnmattePlane16(C, A, A8, 2);
  Al := Integer(C[0]) shl 8 + C[1];
  Check(Abs(Al - V) <= 2, Format('16 bits: %d back (%d)', [V, Al]));
  Check((C[2] = $FF) and (C[3] = $FF), '16 bits: opaque no ink stays');
end;

procedure TestKnockout(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('knockout on the inks' + Tag);
  (* deep, to the Background, through a layer below; fill 0 *)
  SetLength(Sp, 3);
  Sp[0] := Layer('Background', 'norm', 0, 0, 16, 12, 20, 10, 60, 0, Depth);
  Sp[1] := Layer('Mid', 'norm', 2, 2, 12, 8, 70, 20, 0, 10, Depth);
  Sp[2] := Layer('Top', 'norm', 5, 4, 5, 4, 0, 90, 90, 0, Depth);
  Sp[2].Extra := Cat(Knock(KnockDeep), FillOp(0));
  D := LoadBytes(MakeCmykPsd(Sp, 16, 12, Depth));
  A := nil;
  B := nil;
  try
    Check(ObjKnockout(D[2]) = KnockDeep, 'deep knockout read' + Tag);
    Check(CmykCompositeSupported(D), 'deep: composited from the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(Diff(A[6, 5], A[0, 0]) <= 1, 'deep, fill 0: the Background shows' + Tag);
    Check(Diff(A[3, 3], InkRgb([Stored(70), Stored(20), Stored(0), Stored(10)])) <= 2, 'the layer below elsewhere' + Tag);
    Check(MaxDiff(A, B) <= 2, Format('as the general compositor%s (%d)', [Tag, MaxDiff(A, B)]));
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
  (* the same with a stroke effect: the stroke drawn, the inside knocked out *)
  Sp[2].Extra := Cat(Cat(Knock(KnockDeep), FillOp(0)), StrokeBlock(0, 0, 0, 100));
  D := LoadBytes(MakeCmykPsd(Sp, 16, 12, Depth));
  A := nil;
  B := nil;
  try
    Check(LayerFxActive(D[2]), 'the stroke is read' + Tag);
    Check(CmykCompositeSupported(D), 'deep with effects: composited from the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(Diff(A[6, 5], A[0, 0]) <= 1, 'with effects, fill 0: the Background inside' + Tag);
    Check(Diff(A[4, 5], InkRgb([1, 1, 1, Stored(100)])) <= 1, 'the stroke outside, in its inks' + Tag);
    Check(Diff(A[3, 3], InkRgb([Stored(70), Stored(20), Stored(0), Stored(10)])) <= 2, 'the layer below elsewhere' + Tag);
    (* the general compositor does not knock out with effects (its reason
       'knockout'); Photoshop does (TwelveMonkeys fruit-cmyk-MeSa) *)
    Check(Diff(B[6, 5], B[3, 3]) <= 2, 'the general compositor: no knockout with effects' + Tag);
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
  (* shallow in a Normal (isolated) group: to transparent, what is below
     the group shows *)
  SetLength(Sp, 5);
  Sp[0] := Layer('Back', 'norm', 0, 0, 16, 12, 20, 10, 60, 0, Depth);
  Sp[1] := Divider(Depth);
  Sp[2] := Layer('Mid', 'norm', 2, 2, 12, 8, 70, 20, 0, 10, Depth);
  Sp[3] := Layer('Top', 'norm', 5, 4, 5, 4, 0, 90, 90, 0, Depth);
  Sp[3].Extra := Cat(Knock(KnockShallow), FillOp(0));
  Sp[4] := Folder('Group', 'norm', Depth);
  D := LoadBytes(MakeCmykPsd(Sp, 16, 12, Depth));
  A := nil;
  B := nil;
  try
    Check(D.Count = 4, 'the group read' + Tag);
    Check(CmykCompositeSupported(D), 'shallow: composited from the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(Diff(A[6, 5], A[0, 0]) <= 1, 'shallow in an isolated group: below the group shows' + Tag);
    Check(MaxDiff(A, B) <= 2, Format('as the general compositor%s (%d)', [Tag, MaxDiff(A, B)]));
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

procedure TestGroupAndClipFx(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('effects on groups and clipping bases' + Tag);
  (* a colour overlay on a Pass Through group *)
  SetLength(Sp, 4);
  Sp[0] := Layer('Back', 'norm', 0, 0, 16, 12, 0, 0, 0, 0, Depth);
  Sp[1] := Divider(Depth);
  Sp[2] := Layer('L', 'norm', 3, 3, 6, 5, 70, 20, 0, 10, Depth);
  Sp[3] := Folder('Group', 'pass', Depth);
  Sp[3].Extra := Cat(Sp[3].Extra, OverlayBlock('Nrml', 5, 60, 80, 15));
  D := LoadBytes(MakeCmykPsd(Sp, 16, 12, Depth));
  A := nil;
  B := nil;
  try
    Check(D[D.Count - 1].IsGroup and LayerFxActive(D[D.Count - 1]), 'the group''s overlay read' + Tag);
    Check(CmykCompositeSupported(D), 'a group with effects: composited from the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(Diff(A[5, 5], InkRgb([Stored(5), Stored(60), Stored(80), Stored(15)])) <= 1,
      'the overlay''s own inks over the group''s content' + Tag);
    Check(Diff(A[1, 1], InkRgb([1, 1, 1, 1])) <= 1, 'white outside' + Tag);
    (* the general compositor: the overlay's colour rebuilt from RGB *)
    Check(MaxDiff(A, B) <= 40, Format('near the general compositor%s (%d)', [Tag, MaxDiff(A, B)]));
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
  (* a clipping base with an overlay; a Multiply layer clipped to it *)
  SetLength(Sp, 3);
  Sp[0] := Layer('Back', 'norm', 0, 0, 16, 12, 0, 0, 0, 0, Depth);
  Sp[1] := Layer('Base', 'norm', 3, 3, 8, 6, 70, 20, 0, 10, Depth);
  Sp[1].Extra := OverlayBlock('Nrml', 10, 50, 20, 0);
  Sp[2] := Layer('Clip', 'mul ', 6, 2, 8, 8, 40, 0, 30, 20, Depth);
  Sp[2].Clip := 1;
  D := LoadBytes(MakeCmykPsd(Sp, 16, 12, Depth));
  A := nil;
  B := nil;
  try
    Check(D[2].Clipped, 'clipped' + Tag);
    Check(CmykCompositeSupported(D), 'a clipping base with effects: composited from the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(Diff(A[4, 4], InkRgb([Stored(10), Stored(50), Stored(20), Stored(0)])) <= 1, 'the base''s overlay' + Tag);
    (* the base's overlay goes over the clipping group's composite, as in
       the general compositor *)
    Check(Diff(A[8, 5], A[4, 4]) <= 1, 'the overlay over the clipped layer too' + Tag);
    Check(Diff(A[13, 5], InkRgb([1, 1, 1, 1])) <= 1, 'clipped to the base' + Tag);
    Check(MaxDiff(A, B) <= 40, Format('near the general compositor%s (%d)', [Tag, MaxDiff(A, B)]));
  finally
    A.Free;
    B.Free;
    D.Free;
  end;
end;

procedure TestHueOverlay(Depth: Integer);
const
  Modes: array[0..3] of string = ('hue ', 'sat ', 'colr', 'lum ');
  FxModes: array[0..3] of string = ('H   ', 'Strt', 'Clr ', 'Lmns');
var
  Sp: TLayerSpecs;
  D1, D2: TImgDocument;
  A, B: TRaster;
  Tag: string;
  M: Integer;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('overlays in Hue, Saturation, Color, Luminosity on the inks' + Tag);
  for M := 0 to 3 do
  begin
    SetLength(Sp, 2);
    Sp[0] := Layer('Back', 'norm', 0, 0, 12, 10, 0, 0, 0, 0, Depth);
    Sp[1] := Layer('L', 'norm', 2, 2, 8, 6, 70, 20, 10, 25, Depth);
    Sp[1].Extra := OverlayBlock(FxModes[M], 10, 80, 40, 5);
    D1 := LoadBytes(MakeCmykPsd(Sp, 12, 10, Depth));
    SetLength(Sp, 3);
    Sp[1].Extra := nil;
    Sp[2] := Layer('C', Modes[M], 2, 2, 8, 6, 10, 80, 40, 5, Depth);
    Sp[2].Clip := 1;
    D2 := LoadBytes(MakeCmykPsd(Sp, 12, 10, Depth));
    A := nil;
    B := nil;
    try
      Check(LayerFxActive(D1[1]) and (ObjFx(D1[1])[0].Mode = D2[2].BlendMode),
        'the overlay''s mode read: ' + Modes[M] + Tag);
      Check(CmykCompositeSupported(D1), 'composited from the inks: ' + Modes[M] + Tag);
      A := Comp(D1);
      B := Comp(D2);
      Check(MaxDiff(A, B) <= 1, Format('as a clipped %s layer%s (%d)', [Modes[M], Tag, MaxDiff(A, B)]));
    finally
      A.Free;
      B.Free;
      D1.Free;
      D2.Free;
    end;
  end;
end;

procedure TestGradients;
var
  G, DG: TFxGradient;
  Inks, DInks: TCmykInkArr;
  Ink: TCmykInk;
  Ws: TWsBlender;
  C, M: Integer;
  Ok: Boolean;
const
  Methods: array[0..2] of string = ('Perc', 'Lnr ', 'Smoo');
begin
  WriteLn('gradients mixed as light; Stripes');
  G := FxGradientDefault(MakePixel(200, 30, 60), MakePixel(20, 120, 220));
  G.Smooth := 0;
  Check(not CmykGradMixedInRgb(G, 'Gcls') and not CmykGradMixedInRgb(G, 'GIMs'), 'Classic, Stripes: on the inks');
  Check(CmykGradMixedInRgb(G, 'Perc') and CmykGradMixedInRgb(G, 'Lnr ') and CmykGradMixedInRgb(G, 'Smoo'),
    'Perceptual, Linear, Smooth: mixed as light');
  G.Noise := True;
  Check(CmykGradMixedInRgb(G, 'Gcls'), 'noise: mixed as light');
  G.Noise := False;
  SetLength(Inks, 2);
  Inks[0][0] := 0.1; Inks[0][1] := 0.9; Inks[0][2] := 0.7; Inks[0][3] := 0.05;
  Inks[1][0] := 0.85; Inks[1][1] := 0.45; Inks[1][2] := 0.0; Inks[1][3] := 0.2;
  Ws := WsBlenderOf(wsCmyk, nil);
  Check(Ws <> nil, 'the default CMYK transform');
  if Ws = nil then Exit;
  for M := 0 to 2 do
  begin
    CmykDenseGradient(G, Methods[M], Ws, Inks, DG, DInks);
    Check(Length(DG.Stops) = Length(DInks), 'one ink per dense stop: ' + Methods[M]);
    Ok := True;
    CmykGradientInkAt(DG, DInks, 0, Ink);
    for C := 0 to 3 do if Abs(Ink[C] - Inks[0][C]) > 1e-6 then Ok := False;
    CmykGradientInkAt(DG, DInks, 1, Ink);
    for C := 0 to 3 do if Abs(Ink[C] - Inks[1][C]) > 1e-6 then Ok := False;
    Check(Ok, 'the stops keep their own inks: ' + Methods[M]);
    Ok := True;
    CmykGradientInkAt(DG, DInks, 0.5, Ink);
    for C := 0 to 3 do if (Ink[C] < -1e-9) or (Ink[C] > 1 + 1e-9) then Ok := False;
    Check(Ok, 'inks in range half-way: ' + Methods[M]);
  end;
  (* Stripes: each stop's ink from its location on *)
  G.Stops[1].Loc := 2048;
  CmykStripesInkAt(G, Inks, 0.3, Ink);
  Check(Abs(Ink[0] - Inks[0][0]) < 1e-9, 'Stripes: the first stop''s ink before the second');
  CmykStripesInkAt(G, Inks, 0.7, Ink);
  Check(Abs(Ink[0] - Inks[1][0]) < 1e-9, 'Stripes: the second stop''s ink after it');
end;

procedure TestMixedFill(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  Desc, G, L, S: TPsdDesc;
  P: TCmykPlane;
  Mx, I: Integer;
  Tag: string;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a Perceptual gradient fill layer without pixels' + Tag);
  if Depth = 16 then Mx := 65535 else Mx := 255;
  SetLength(Sp, 2);
  Sp[0] := Layer('Back', 'norm', 0, 0, 40, 4, 0, 0, 0, 0, Depth);
  Sp[1] := Layer('Grad', 'norm', 0, 0, 0, 0, 0, 0, 0, 0, Depth);
  Desc := NewPsdObject('null');
  try
    Desc.SetEnum('gradientsInterpolationMethod', 'gradientInterpolationMethodType', 'Perc');
    Desc.SetUnit('Angl', '#Ang', 0);
    Desc.SetEnum('Type', 'GrdT', 'Lnr ');
    G := Desc.SetObj('Grad', 'Grdn');
    G.SetEnum('GrdF', 'GrdF', 'CstS');
    G.SetDouble('Intr', 4096);
    L := G.SetList('Clrs');
    S := NewPsdListObject('Clrt');
    L.Add(S);
    Cmyc(S, 'Clr ', 15, 85, 30, 10);
    S.SetEnum('Type', 'Clry', 'UsrS');
    S.SetLong('Lctn', 0);
    S.SetLong('Mdpn', 50);
    S := NewPsdListObject('Clrt');
    L.Add(S);
    Cmyc(S, 'Clr ', 80, 5, 60, 35);
    S.SetEnum('Type', 'Clry', 'UsrS');
    S.SetLong('Lctn', 4096);
    S.SetLong('Mdpn', 50);
    Sp[1].Extra := Block('GdFl', Desc, 1, 16);
  finally
    Desc.Free;
  end;
  D := LoadBytes(MakeCmykPsd(Sp, 40, 4, Depth));
  try
    Check(Pos('inks rebuilt from RGB', PsdLastReasons) = 0, 'drawn in inks' + Tag + ': ' + PsdLastReasons);
    Check(Pos('Perceptual', PsdLastReasons) > 0, 'its reason named (no Photoshop reference)' + Tag);
    P := ObjCmykPlane(D[1]);
    Check(P <> nil, 'the fill has inks' + Tag);
    if P = nil then Exit;
    Check(Abs((1 - P.Data[1] / Mx) - 0.85) < 0.06, 'the left end near the first stop''s magenta' + Tag);
    I := (P.Width - 1) * 4;
    Check(Abs((1 - P.Data[I] / Mx) - 0.80) < 0.06, 'the right end near the last stop''s cyan' + Tag);
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
  finally
    D.Free;
  end;
end;

procedure TestPatternInks;
var
  P, Q: TRaster;
  St: TFxSingleArray;
  C, M, Y, K: TBytes;
  I: Integer;
  Ws: TWsBlender;
begin
  WriteLn('a pattern''s registered inks');
  P := TRaster.Create(3, 2);
  Q := TRaster.Create(3, 2);
  try
    SetLength(C, 6);
    SetLength(M, 6);
    SetLength(Y, 6);
    SetLength(K, 6);
    for I := 0 to 5 do
    begin
      C[I] := 10 * I;
      M[I] := 255 - 7 * I;
      Y[I] := 128;
      K[I] := 200 + I;
      P.Data[I] := MakePixel(C[I] * K[I] div 255, M[I] * K[I] div 255, Y[I] * K[I] div 255);
      Q.Data[I] := MakePixel(I, 2 * I, 3 * I);
    end;
    Check(not CmykPatternHasInks(P), 'not registered yet');
    CmykPatternRegisterPlanes(P, C, M, Y, K);
    Check(CmykPatternHasInks(P), 'registered');
    St := CmykPatternStored(P, nil);
    Check((Length(St) = 24) and (Abs(St[4 * 4] - 40 / 255) < 1e-6) and (Abs(St[5 * 4 + 1] - 220 / 255) < 1e-6) and
      (Abs(St[2 * 4 + 3] - 202 / 255) < 1e-6), 'the stored values back');
    Ws := WsBlenderOf(wsCmyk, nil);
    Check(not CmykPatternHasInks(Q), 'another pattern: none');
    if Ws <> nil then
    begin
      St := CmykPatternStored(Q, Ws);
      Check(Length(St) = 24, 'another pattern: separated');
    end;
  finally
    P.Free;
    Q.Free;
  end;
end;

procedure TestFrameStroke(Depth: Integer);
var
  Sp: TLayerSpecs;
  D: TImgDocument;
  A, B: TRaster;
  Tag: string;
  G: TImgObject;
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('a frame''s stroke in a CMYK file' + Tag);
  SetLength(Sp, 4);
  Sp[0] := Layer('Back', 'norm', 0, 0, 20, 16, 0, 0, 0, 0, Depth);
  Sp[1] := Divider(Depth);
  Sp[2] := Layer('Image', 'norm', 2, 2, 16, 12, 60, 10, 20, 0, Depth);
  Sp[3] := Folder('Frame', 'pass', Depth);
  D := LoadBytes(MakeCmykPsd(Sp, 20, 16, Depth));
  A := nil;
  B := nil;
  try
    G := D[D.Count - 1];
    Check(G.IsGroup, 'the group' + Tag);
    MakeFrame(G, FrameRect_, IntRect(4, 4, 16, 12), 2, 2, MakePixel(0, 0, 0));
    Check(ObjFrame(G) <> nil, 'made a frame' + Tag);
    Check(CmykCompositeSupported(D), 'composited from the inks' + Tag);
    A := CompBy(D, True);
    B := CompBy(D, False);
    Check(Diff(A[3, 8], B[3, 8]) <= 2, 'the stroke drawn' + Tag);
    Check(Diff(A[3, 8], A[10, 8]) > 20, 'the stroke differs from the image' + Tag);
    Check(MaxDiff(A, B) <= 3, Format('as the general compositor%s (%d)', [Tag, MaxDiff(A, B)]));
  finally
    A.Free;
    B.Free;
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
begin
  Tag := Format(' (%d bits)', [Depth]);
  WriteLn('row bands: groups and clipping bases with effects, knockout' + Tag);
  SetLength(Sp, 8);
  Sp[0] := Layer('Background', 'norm', 0, 0, 40, 40, 20, 10, 60, 0, Depth);
  Sp[1] := Divider(Depth);
  Sp[2] := Layer('Base', 'norm', 3, 3, 30, 20, 70, 20, 0, 10, Depth);
  Sp[2].Extra := StrokeBlock(0, 100, 0, 0);
  Sp[3] := Layer('Clip', 'mul ', 6, 2, 20, 30, 40, 0, 30, 20, Depth);
  Sp[3].Clip := 1;
  Sp[4] := Layer('Knock', 'norm', 10, 10, 20, 20, 0, 90, 90, 0, Depth);
  Sp[4].Extra := Cat(Cat(Knock(KnockDeep), FillOp(40)), OverlayBlock('H   ', 0, 50, 100, 0));
  Sp[5] := Folder('Group', 'norm', Depth);
  Sp[5].Extra := Cat(Sp[5].Extra, StrokeBlock(100, 0, 0, 0));
  Sp[6] := Layer('Top', 'scrn', 0, 30, 40, 10, 30, 30, 0, 0, Depth);
  Sp[6].Extra := OverlayBlock('Lmns', 0, 0, 0, 50);
  Sp[7] := Layer('Top2', 'norm', 30, 0, 10, 40, 10, 10, 10, 10, Depth);
  Sp[7].Extra := Knock(KnockShallow);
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
    ObjFx(D[D.Count - 2])[0].Mode := bmDarkerColor;
    D.Changed;
    Check(not CmykCompositeSupported(D), 'an effect in Darker Color: the general compositor' + Tag);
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
    TestUnmatte;
    TestKnockout(8);
    TestKnockout(16);
    TestGroupAndClipFx(8);
    TestGroupAndClipFx(16);
    TestHueOverlay(8);
    TestHueOverlay(16);
    TestGradients;
    TestMixedFill(8);
    TestMixedFill(16);
    TestPatternInks;
    TestFrameStroke(8);
    TestFrameStroke(16);
    TestBands(8);
    TestBands(16);
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestCmyk13: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
