unit ImgLayerFxPsd;

(*
  FMXPaint - layer effects in Photoshop files (ImgPsd calls these).

  Read: 'lfx2' (descriptor based, CS and later), 'lmfx' (several effects of
  one kind, CC 2015 and later; it wins over lfx2 when present), else the
  legacy 'lrFX' (shadows, glows, bevel, solid fill); 'fxrp' (the effects
  reference point, where linked patterns start) and 'infx' ("Blend interior
  effects as group"); fill opacity ('iOpa') is passed in. Patterns come
  from the document's 'Patt' / 'Pat2' / 'Pat3' blocks, the global light
  from image resources 1037 (angle) and 1049 (altitude).
  Write: the raw blocks as read while the effects are unchanged (the
  parameter signature taken when the file was read still matches), else a
  new 'lfx2' (and 'lmfx' when a kind is used more than once) built on each
  effect's own descriptor (keys this program does not model are kept),
  'iOpa', 'fxrp'; a 'Patt' block with the patterns the file does not hold
  yet; resources 1037 / 1049.

  Reasons: what is drawn here differently from Photoshop (approximations,
  noise, texture...), for ImgPsd's open option.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgPsdDesc,
  ImgNoiseGrad; (* pat13 *)

(* called by ImgPsd's reader *)
procedure PsdFxBeginLoad;
procedure PsdFxResource(Id: Integer; const D: TBytes; Ofs, Len: Integer);
(* a layer's effect blocks (PsdKeep format, see ImgPsdLayers) to an
   object's effects; False when they cannot be read (then the caller keeps
   the blocks raw). Reasons gets what will look different. *)
function PsdFxAttach(Doc: TImgDocument; O: TImgObject; const Blocks: TBytes; FillOp: Integer;
  const GlobalKeep, Keep: TBytes; AllowLegacy: Boolean; var Reasons: string): Boolean;
(* the document's global light, as read (after PsdFxBeginLoad) *)
procedure PsdFxApplyGlobal(Doc: TImgDocument);
(* the blocks to write for an object (PsdKeep format; empty when none) *)
function PsdFxBlocks(Doc: TImgDocument; O: TImgObject): TBytes;
(* document-level blocks (PsdKeep format): patterns used by effects that
   the document's kept blocks do not have *)
function PsdFxGlobalBlocks(Doc: TImgDocument): TBytes;
(* image resources 1037 / 1049 (complete resource blocks), empty when the
   document has no effects *)
function PsdFxResources(Doc: TImgDocument): TBytes;
(* the keys the reader hands to PsdFxAttach instead of keeping them *)
function PsdFxIsFxKey(const Key: string): Boolean;

(* patterns of a 'Patt' block (exposed for tests) *)
function PsdReadPatterns(const D: TBytes; Ofs, Len: Integer; Ids, Names: TStrings): TList;
function PsdWritePattern(R: TRaster; const Id, Name: string): TBytes;

(* ---- vecshape ---- the content of a fill or shape layer (its 'SoCo' /
   'GdFl' / 'PtFl' block, or the 'vscg' of a shape with a stroke) and of a
   shape's own stroke (the 'strokeStyleContent' of its 'vstk', with the
   stroke's opacity and blend mode) as a colour / gradient / pattern
   overlay; nil when there is none or it cannot be read. Keep: the layer's
   blocks (PsdKeep format); patterns come from GlobalKeep. *)
function PsdFillContentEffect(Doc: TImgDocument; const Keep, GlobalKeep: TBytes): TLayerEffect;
function PsdStrokeContentEffect(Doc: TImgDocument; const Keep, GlobalKeep: TBytes): TLayerEffect;
(* the dash pattern of a shape's own stroke (lengths in stroke widths) and
   its offset; empty when solid *)
procedure PsdStrokeDashes(const Keep: TBytes; out Dashes: TFxSingleArray; out Offset: Double);
(* ---- end vecshape ---- *)
(* ---- shapeedit ---- the content of a fill or shape layer, or of a
   shape's own stroke, written into D (a 'SoCo' / 'GdFl' / 'PtFl'
   descriptor, or a 'strokeStyleContent'): from E, a colour / gradient /
   pattern overlay; keys D holds already keep their place and, when
   unchanged, their exact values *)
procedure PsdContentToDesc(Doc: TImgDocument; E: TLayerEffect; D: TPsdDesc);
(* the content of a descriptor as an overlay (Kind: 'SoCo' / 'GdFl' /
   'PtFl', or '' to tell by its keys); patterns from GlobalKeep *)
function PsdContentFromDesc(Doc: TImgDocument; D: TPsdDesc; const Kind: string;
  const GlobalKeep: TBytes): TLayerEffect;
(* ---- end shapeedit ---- *)

implementation

uses
  ImgPsdLayers, ImgPsd,
  ImgPsdVector, (* vecstroke *)
  ImgFxStroke, (* pat12 *)
  ImgCmykGrad; (* cmyk13: a CMYK pattern's inks *)

var
  GAngle: Integer = 120;
  GAltitude: Integer = 30;

function PsdFxIsFxKey(const Key: string): Boolean;
begin
  Result := (Key = 'lfx2') or (Key = 'lmfx') or (Key = 'lfxs') or (Key = 'lrFX') or (Key = 'fxrp');
end;

procedure PsdFxBeginLoad;
begin
  GAngle := 120;
  GAltitude := 30;
end;

function BI32(const D: TBytes; P: Integer): Integer;
begin
  Result := Integer((Cardinal(D[P]) shl 24) or (Cardinal(D[P + 1]) shl 16) or
    (Cardinal(D[P + 2]) shl 8) or Cardinal(D[P + 3]));
end;

function BU16(const D: TBytes; P: Integer): Integer;
begin
  Result := (D[P] shl 8) or D[P + 1];
end;

function BF64(const D: TBytes; P: Integer): Double;
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  for I := 0 to 7 do B[7 - I] := D[P + I];
  Move(B, Result, 8);
end;

procedure PsdFxResource(Id: Integer; const D: TBytes; Ofs, Len: Integer);
begin
  if Len < 4 then Exit;
  if Id = 1037 then
  begin
    GAngle := BI32(D, Ofs);
  end
  else if Id = 1049 then
  begin
    GAltitude := BI32(D, Ofs);
  end;
end;

procedure PsdFxApplyGlobal(Doc: TImgDocument);
begin
  Doc.FxGlobalAngle := GAngle;
  Doc.FxGlobalAltitude := GAltitude;
end;

{ ---- writing helpers ---- }

type
  TOut = record
    B: TBytes;
    N: Integer;
  end;

procedure O8(var O: TOut; V: Integer);
begin
  if O.N >= Length(O.B) then SetLength(O.B, Length(O.B) * 2 + 256);
  O.B[O.N] := V and $FF;
  Inc(O.N);
end;

procedure O16(var O: TOut; V: Integer);
begin
  O8(O, V shr 8);
  O8(O, V);
end;

procedure O32(var O: TOut; V: Cardinal);
begin
  O8(O, V shr 24);
  O8(O, V shr 16);
  O8(O, V shr 8);
  O8(O, V);
end;

procedure OKey(var O: TOut; const K: string);
var
  I: Integer;
begin
  for I := 1 to 4 do
    if I <= Length(K) then O8(O, Ord(K[I])) else O8(O, 32);
end;

procedure OBytes(var O: TOut; const B: TBytes);
var
  I: Integer;
begin
  for I := 0 to High(B) do O8(O, B[I]);
end;

procedure OF64(var O: TOut; V: Double);
var
  B: array[0..7] of Byte;
  I: Integer;
begin
  Move(V, B, 8);
  for I := 7 downto 0 do O8(O, B[I]);
end;

function OResult(var O: TOut): TBytes;
begin
  Result := Copy(O.B, 0, O.N);
end;

{ ---- descriptor <-> effect ---- }

const
  DescBlend: array[TBlendMode] of string = ('Nrml', 'Mltp', 'Scrn', 'Ovrl', 'Drkn',
    'Lghn', 'Dfrn', 'linearDodge', 'blendSubtraction', 'CDdg', 'CBrn',
    'SftL', 'HrdL', 'vividLight', 'linearLight', 'pinLight', 'hardMix', 'Xclu', 'blendDivide',
    'linearBurn', 'darkerColor', 'lighterColor', 'H   ', 'Strt', 'Clr ', 'Lmns', 'Dslv', 'Nrml');

const
  DescBlendLong: array[TBlendMode] of string = ('normal', 'multiply', 'screen', 'overlay',
    'darken', 'lighten', 'difference', 'linearDodge', 'blendSubtraction', 'colorDodge', 'colorBurn',
    'softLight', 'hardLight', 'vividLight', 'linearLight', 'pinLight', 'hardMix', 'exclusion',
    'blendDivide', 'linearBurn', 'darkerColor', 'lighterColor', 'hue', 'saturation', 'color',
    'luminosity', 'dissolve', 'passThrough');

function DescToBlend(const S: string; Def: TBlendMode): TBlendMode;
var
  M: TBlendMode;
begin
  if S = 'Sbtr' then
  begin
    Result := bmSubtract;
    Exit;
  end;
  for M := Low(TBlendMode) to Pred(High(TBlendMode)) do
    if (DescBlend[M] = S) or (DescBlendLong[M] = S) then
    begin
      Result := M;
      Exit;
    end;
  (* ---- fxbevel ---- some files name the mode by the layer record's key
     ('lddg' for Linear Dodge, ...) *)
  if (Length(S) = 4) and (S <> 'pass') and PsdKnownBlendKey(S) then
  begin
    Result := PsdKeyToBlend(S);
    Exit;
  end;
  (* ---- end fxbevel ---- *)
  Result := Def;
end;

(* a blend mode enum, kept as written while it names the same mode *)
procedure SetBlend(D: TPsdDesc; const Key: string; M: TBlendMode);
var
  Old: string;
begin
  Old := D.GetEnum(Key, '');
  if (Old <> '') and (DescToBlend(Old, bmPassThrough) = M) then Exit;
  D.SetEnum(Key, 'BlnM', DescBlend[M]);
end;

function StripNul(const S: UnicodeString): string;
var
  T: UnicodeString;
begin
  T := S;
  while (Length(T) > 0) and (T[Length(T)] = #0) do SetLength(T, Length(T) - 1);
  {$IFDEF FPC}
  Result := UTF8Encode(T);
  {$ELSE}
  Result := T;
  {$ENDIF}
end;

function WithNul(const S: string): UnicodeString;
begin
  {$IFDEF FPC}
  Result := UTF8Decode(S) + #0;
  {$ELSE}
  Result := S + #0;
  {$ENDIF}
end;

function ColorOf(C: TPsdDesc; const Def: TPixel): TPixel;
var
  R, G, B, L, A, Bb, H, S, V, Cc, M, Y, K: Double;
  HI: Integer;
  F, P, Q, T: Double;
begin
  Result := Def;
  if C = nil then Exit;
  if C.ClassId = 'RGBC' then
  begin
    if C.Find('redFloat') <> nil then
    begin
      R := C.GetNum('redFloat', 0) * 255;
      G := C.GetNum('greenFloat', 0) * 255;
      B := C.GetNum('blueFloat', 0) * 255;
    end
    else
    begin
      R := C.GetNum('Rd  ', 0);
      G := C.GetNum('Grn ', 0);
      B := C.GetNum('Bl  ', 0);
    end;
    Result := MakePixel(ClampF255(R), ClampF255(G), ClampF255(B));
  end
  else if C.ClassId = 'Grsc' then
  begin
    V := 255 * (1 - C.GetNum('Gry ', 0) / 100);
    Result := MakePixel(ClampF255(V), ClampF255(V), ClampF255(V));
  end
  else if C.ClassId = 'HSBC' then
  begin
    H := C.GetNum('H   ', 0) / 60;
    S := C.GetNum('Strt', 0) / 100;
    V := C.GetNum('Brgh', 0) / 100;
    HI := Floor(H) mod 6;
    if HI < 0 then Inc(HI, 6);
    F := H - Floor(H);
    P := V * (1 - S);
    Q := V * (1 - S * F);
    T := V * (1 - S * (1 - F));
    case HI of
      0: begin R := V; G := T; B := P; end;
      1: begin R := Q; G := V; B := P; end;
      2: begin R := P; G := V; B := T; end;
      3: begin R := P; G := Q; B := V; end;
      4: begin R := T; G := P; B := V; end;
    else
      R := V; G := P; B := Q;
    end;
    Result := MakePixel(ClampF255(R * 255), ClampF255(G * 255), ClampF255(B * 255));
  end
  else if C.ClassId = 'CMYC' then
  begin
    Cc := C.GetNum('Cyn ', 0) / 100;
    M := C.GetNum('Mgnt', 0) / 100;
    Y := C.GetNum('Ylw ', 0) / 100;
    K := C.GetNum('Blck', 0) / 100;
    Result := MakePixel(ClampF255(255 * (1 - Cc) * (1 - K)), ClampF255(255 * (1 - M) * (1 - K)),
      ClampF255(255 * (1 - Y) * (1 - K)));
  end
  else if C.ClassId = 'LbCl' then
  begin
    L := C.GetNum('Lmnc', 0);
    A := C.GetNum('A   ', 0);
    Bb := C.GetNum('B   ', 0);
    PsdLabToRgb(L, A, Bb, R, G, B);
    Result := MakePixel(ClampF255(R * 255), ClampF255(G * 255), ClampF255(B * 255));
  end;
end;

procedure SetColor(D: TPsdDesc; const Key: string; const C: TPixel);
var
  O: TPsdDesc;
begin
  O := D.GetObj(Key);
  if (O <> nil) and (O.ClassId = 'RGBC') and (O.Find('redFloat') = nil) and
    (Round(O.GetNum('Rd  ', -1)) = C.R) and (Round(O.GetNum('Grn ', -1)) = C.G) and
    (Round(O.GetNum('Bl  ', -1)) = C.B) then Exit;  (* unchanged: keep its exact value *)
  if (O <> nil) and (ColorOf(O, MakePixel(0, 0, 1)).R = C.R) and (ColorOf(O, MakePixel(0, 0, 1)).G = C.G) and
    (ColorOf(O, MakePixel(0, 0, 1)).B = C.B) then Exit;
  O := D.SetObj(Key, 'RGBC');
  O.SetDouble('Rd  ', C.R);
  O.SetDouble('Grn ', C.G);
  O.SetDouble('Bl  ', C.B);
end;

function ContourOf(C: TPsdDesc): TFxContour;
var
  L: TPsdDesc;
  I, N: Integer;
begin
  Result.Name := 'Linear';
  Result.Pts := nil;
  if C = nil then Exit;
  Result.Name := StripNul(C.GetText('Nm  ', ''));
  L := C.GetList('Crv ');
  if L = nil then Exit;
  N := 0;
  for I := 0 to L.Count - 1 do
    if L[I].Kind = dkObject then
    begin
      SetLength(Result.Pts, N + 1);
      Result.Pts[N].X := L[I].GetNum('Hrzn', 0);
      Result.Pts[N].Y := L[I].GetNum('Vrtc', 0);
      Result.Pts[N].Corner := not L[I].GetBool('Cnty', True);
      Inc(N);
    end;
end;

procedure SetContour(D: TPsdDesc; const Key: string; const C: TFxContour);
var
  O, L, P: TPsdDesc;
  I: Integer;
  Old: TFxContour;
  Same: Boolean;
  Pts: TFxContourPtArray;
begin
  O := D.GetObj(Key);
  Pts := C.Pts;
  if Length(Pts) = 0 then
  begin
    SetLength(Pts, 2);
    Pts[0].X := 0; Pts[0].Y := 0; Pts[0].Corner := False;
    Pts[1].X := 255; Pts[1].Y := 255; Pts[1].Corner := False;
  end;
  if O <> nil then
  begin
    Old := ContourOf(O);
    Same := Length(Old.Pts) = Length(Pts);
    if Same then
      for I := 0 to High(Pts) do
        if (Abs(Old.Pts[I].X - Pts[I].X) > 1e-6) or (Abs(Old.Pts[I].Y - Pts[I].Y) > 1e-6) or
          (Old.Pts[I].Corner <> Pts[I].Corner) then Same := False;
    if Same then Exit;
  end;
  O := D.SetObj(Key, 'ShpC');
  if C.Name <> '' then O.SetText('Nm  ', WithNul(C.Name)) else O.SetText('Nm  ', WithNul('Custom'));
  L := O.SetList('Crv ');
  for I := 0 to High(Pts) do
  begin
    P := NewPsdListObject('CrPt');
    P.SetDouble('Hrzn', Pts[I].X);
    P.SetDouble('Vrtc', Pts[I].Y);
    if Pts[I].Corner then P.SetBool('Cnty', False);
    L.Add(P);
  end;
end;

(* ---- pat13 ---- *)
function ItemNum(D: TPsdDesc): Double;
begin
  case D.Kind of
    dkDouble, dkUnitFloat: Result := D.Num;
    dkLong, dkLargeInt: Result := D.Int;
  else
    Result := 0;
  end;
end;

function NewLongItem(V: Integer): TPsdDesc;
begin
  Result := TPsdDesc.Create(dkLong, 'long');
  Result.Int := V;
end;

procedure PsdNoiseOf(G: TPsdDesc; var R: TFxGradient);
var
  L: TPsdDesc;
  I: Integer;
  V: Double;
begin
  V := G.GetNum('RndS', 0);
  if V < 0 then V := V + 4294967296.0;
  R.NSeed := Cardinal(Round(EnsureRange(V, 0, 4294967295.0)));
  R.NRough := EnsureRange(G.GetNum('Smth', 2048) / 4096, 0, 1);
  R.NModel := NoiseModelOf(G.GetEnum('ClrS', 'RGBC'));
  R.NRestrict := G.GetBool('VctC', False);
  R.NTransp := G.GetBool('ShTr', False);
  L := G.GetList('Mnm ');
  if L <> nil then
    for I := 0 to Min(L.Count, 4) - 1 do R.NMin[I] := EnsureRange(ItemNum(L[I]) / 100, 0, 1);
  L := G.GetList('Mxm ');
  if L <> nil then
    for I := 0 to Min(L.Count, 4) - 1 do R.NMax[I] := EnsureRange(ItemNum(L[I]) / 100, 0, 1);
end;

procedure PsdSetNoise(O: TPsdDesc; const G: TFxGradient);
var
  L: TPsdDesc;
  I: Integer;
begin
  O.SetBool('ShTr', G.NTransp);
  O.SetBool('VctC', G.NRestrict);
  O.SetEnum('ClrS', 'ClrS', NoiseModelKey(G.NModel));
  O.SetLong('RndS', Integer(G.NSeed));
  O.SetLong('Smth', Round(G.NRough * 4096));
  L := O.SetList('Mnm ');
  for I := 0 to 3 do L.Add(NewLongItem(Round(G.NMin[I] * 100)));
  L := O.SetList('Mxm ');
  for I := 0 to 3 do L.Add(NewLongItem(Round(G.NMax[I] * 100)));
end;
(* ---- end pat13 ---- *)

function GradientOf(G: TPsdDesc): TFxGradient;
var
  L, C: TPsdDesc;
  I, N: Integer;
begin
  Result := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255));
  if G = nil then Exit;
  Result.Name := StripNul(G.GetText('Nm  ', ''));
  Result.Noise := G.GetEnum('GrdF', 'CstS') = 'ClNs';
  Result.Smooth := G.GetNum('Intr', 4096) / 4096 * 100;
  L := G.GetList('Clrs');
  if L <> nil then
  begin
    Result.Stops := nil;
    N := 0;
    for I := 0 to L.Count - 1 do
    begin
      C := L[I];
      if C.Kind <> dkObject then Continue;
      SetLength(Result.Stops, N + 1);
      Result.Stops[N].Loc := EnsureRange(Round(C.GetNum('Lctn', 0)), 0, 4096);
      Result.Stops[N].Mid := EnsureRange(Round(C.GetNum('Mdpn', 50)), 0, 100);
      Result.Stops[N].Color := ColorOf(C.GetObj('Clr '), MakePixel(0, 0, 0));
      if C.GetEnum('Type', 'UsrS') = 'BckC' then Result.Stops[N].Color := MakePixel(255, 255, 255)
      else if C.GetEnum('Type', 'UsrS') = 'FrgC' then
      begin
        if C.GetObj('Clr ') = nil then Result.Stops[N].Color := MakePixel(0, 0, 0);
      end;
      Inc(N);
    end;
  end;
  L := G.GetList('Trns');
  if L <> nil then
  begin
    Result.Alphas := nil;
    N := 0;
    for I := 0 to L.Count - 1 do
    begin
      C := L[I];
      if C.Kind <> dkObject then Continue;
      SetLength(Result.Alphas, N + 1);
      Result.Alphas[N].Loc := EnsureRange(Round(C.GetNum('Lctn', 0)), 0, 4096);
      Result.Alphas[N].Mid := EnsureRange(Round(C.GetNum('Mdpn', 50)), 0, 100);
      Result.Alphas[N].Opacity := EnsureRange(C.GetNum('Opct', 100), 0, 100);
      Inc(N);
    end;
  end;
  if Result.Noise then
  begin
    (* the stops are unused: a ramp between black and white *)
    Result.Stops := FxGradientDefault(MakePixel(0, 0, 0), MakePixel(255, 255, 255)).Stops;
    (* ---- pat13 ---- the generator's settings (ImgNoiseGrad) *)
    PsdNoiseOf(G, Result);
    (* ---- end pat13 ---- *)
  end;
end;

function SameGradient(const A, B: TFxGradient): Boolean;
var
  I: Integer;
begin
  Result := (A.Name = B.Name) and (Abs(A.Smooth - B.Smooth) < 1e-6) and (A.Noise = B.Noise) and
    (* ---- pat13 ---- *)
    (not A.Noise or ((A.NSeed = B.NSeed) and (Abs(A.NRough - B.NRough) < 1e-6) and (A.NModel = B.NModel) and
      (A.NRestrict = B.NRestrict) and (A.NTransp = B.NTransp) and
      (Abs(A.NMin[0] - B.NMin[0]) + Abs(A.NMin[1] - B.NMin[1]) + Abs(A.NMin[2] - B.NMin[2]) + Abs(A.NMin[3] - B.NMin[3]) +
       Abs(A.NMax[0] - B.NMax[0]) + Abs(A.NMax[1] - B.NMax[1]) + Abs(A.NMax[2] - B.NMax[2]) + Abs(A.NMax[3] - B.NMax[3]) < 1e-6))) and
    (* ---- end pat13 ---- *)
    (Length(A.Stops) = Length(B.Stops)) and (Length(A.Alphas) = Length(B.Alphas));
  if not Result then Exit;
  for I := 0 to High(A.Stops) do
    if (A.Stops[I].Loc <> B.Stops[I].Loc) or (A.Stops[I].Mid <> B.Stops[I].Mid) or
      (A.Stops[I].Color.R <> B.Stops[I].Color.R) or (A.Stops[I].Color.G <> B.Stops[I].Color.G) or
      (A.Stops[I].Color.B <> B.Stops[I].Color.B) then Result := False;
  for I := 0 to High(A.Alphas) do
    if (A.Alphas[I].Loc <> B.Alphas[I].Loc) or (A.Alphas[I].Mid <> B.Alphas[I].Mid) or
      (Abs(A.Alphas[I].Opacity - B.Alphas[I].Opacity) > 1e-6) then Result := False;
end;

procedure SetGradient(D: TPsdDesc; const G: TFxGradient);
var
  O, L, C: TPsdDesc;
  I: Integer;
begin
  O := D.GetObj('Grad');
  if (O <> nil) and SameGradient(GradientOf(O), G) then Exit;
  O := D.SetObj('Grad', 'Grdn');
  O.SetText('Nm  ', WithNul(G.Name));
  (* ---- pat13 ---- a noise gradient keeps its generator *)
  if G.Noise then
  begin
    O.SetEnum('GrdF', 'GrdF', 'ClNs');
    PsdSetNoise(O, G);
    Exit;
  end;
  (* ---- end pat13 ---- *)
  O.SetEnum('GrdF', 'GrdF', 'CstS');
  O.SetDouble('Intr', Round(G.Smooth / 100 * 4096));
  L := O.SetList('Clrs');
  for I := 0 to High(G.Stops) do
  begin
    C := NewPsdListObject('Clrt');
    SetColor(C, 'Clr ', G.Stops[I].Color);
    C.SetEnum('Type', 'Clry', 'UsrS');
    C.SetLong('Lctn', G.Stops[I].Loc);
    C.SetLong('Mdpn', G.Stops[I].Mid);
    L.Add(C);
  end;
  L := O.SetList('Trns');
  for I := 0 to High(G.Alphas) do
  begin
    C := NewPsdListObject('TrnS');
    C.SetUnit('Opct', '#Prc', G.Alphas[I].Opacity);
    C.SetLong('Lctn', G.Alphas[I].Loc);
    C.SetLong('Mdpn', G.Alphas[I].Mid);
    L.Add(C);
  end;
end;

{ ---- patterns ---- }

function UnPackBits(const D: TBytes; var P: Integer; Lim, Need: Integer; var Out_: TBytes; OutOfs: Integer): Boolean;
var
  N, K, Got: Integer;
begin
  Got := 0;
  while (Got < Need) and (P < Lim) do
  begin
    N := D[P];
    Inc(P);
    if N > 128 then N := N - 256;
    if N >= 0 then
    begin
      for K := 0 to N do
      begin
        if (P >= Lim) or (Got >= Need) then Break;
        Out_[OutOfs + Got] := D[P];
        Inc(P);
        Inc(Got);
      end;
    end
    else if N <> -128 then
    begin
      if P >= Lim then Break;
      for K := 0 to -N do
        if Got < Need then
        begin
          Out_[OutOfs + Got] := D[P];
          Inc(Got);
        end;
      Inc(P);
    end;
  end;
  Result := Got = Need;
end;

(* one channel of a virtual memory array list: W*H bytes or nil *)
function ReadVmaChannel(const D: TBytes; var P: Integer; Lim, W, H: Integer; out Written: Boolean): TBytes;
var
  Len, E, Depth, CW, CH, Comp, Y, Q, BPP, X: Integer;
  Rows: array of Integer;
  Tmp: TBytes;
begin
  Result := nil;
  Written := False;
  if P + 4 > Lim then Exit;
  Written := BI32(D, P) <> 0;
  Inc(P, 4);
  if not Written then Exit;
  Len := BI32(D, P);
  Inc(P, 4);
  if Len = 0 then
  begin
    Written := False;
    Exit;
  end;
  E := P + Len;
  if (Len < 23) or (E > Lim) then
  begin
    P := Lim;
    Exit;
  end;
  Depth := BI32(D, P);
  CH := BI32(D, P + 12) - BI32(D, P + 4);
  CW := BI32(D, P + 16) - BI32(D, P + 8);
  Comp := D[P + 22];
  Q := P + 23;
  P := E;
  if (CW <> W) or (CH <> H) or (W <= 0) or (H <= 0) then Exit;
  BPP := Max(1, Depth div 8);
  SetLength(Tmp, W * H * BPP);
  if Comp = 0 then
  begin
    if Q + W * H * BPP > E then Exit;
    Move(D[Q], Tmp[0], W * H * BPP);
  end
  else
  begin
    SetLength(Rows, H);
    if Q + H * 2 > E then Exit;
    for Y := 0 to H - 1 do Rows[Y] := BU16(D, Q + Y * 2);
    Q := Q + H * 2;
    for Y := 0 to H - 1 do
    begin
      X := Q;
      if not UnPackBits(D, X, Min(E, Q + Rows[Y]), W * BPP, Tmp, Y * W * BPP) then Exit;
      Q := Q + Rows[Y];
    end;
  end;
  SetLength(Result, W * H);
  (* ---- cmyk13 ---- 16 bits: Photoshop's own 0..32768 (TwelveMonkeys
     fruit-cmyk-MeSa: each of the four channels of its 16-bit pattern
     reaches exactly 32768), not 0..65535 *)
  if BPP = 2 then
  begin
    for X := 0 to W * H - 1 do
      Result[X] := Min(255, ((Tmp[X * 2] shl 8 + Tmp[X * 2 + 1]) * 255 + 16384) div 32768);
    Exit;
  end;
  (* ---- end cmyk13 ---- *)
  for X := 0 to W * H - 1 do Result[X] := Tmp[X * BPP];
end;

function ReadPattern(const D: TBytes; P, Lim: Integer; out Id, Name: string): TRaster;
var
  Mode, W, H, N, I, NCh, K, VLen, VEnd, NColor: Integer;
  US: UnicodeString;
  Pal: array[0..767] of Byte;
  Planes: array of TBytes;
  Written: Boolean;
  Ch: TBytes;
  Idx: Integer;
begin
  Result := nil;
  Id := '';
  Name := '';
  if P + 12 > Lim then Exit;
  if BI32(D, P) <> 1 then Exit;
  Mode := BI32(D, P + 4);
  (* the point (height, width) at P + 8 is repeated by the image's own rect *)
  P := P + 12;
  N := BI32(D, P);
  Inc(P, 4);
  if (N < 0) or (P + N * 2 > Lim) then Exit;
  SetLength(US, N);
  for I := 1 to N do US[I] := WideChar(BU16(D, P + (I - 1) * 2));
  P := P + N * 2;
  {$IFDEF FPC}
  Name := UTF8Encode(US);
  {$ELSE}
  Name := US;
  {$ENDIF}
  while (Length(Name) > 0) and (Name[Length(Name)] = #0) do SetLength(Name, Length(Name) - 1);
  if P >= Lim then Exit;
  N := D[P];
  Inc(P);
  if P + N > Lim then Exit;
  for I := 0 to N - 1 do Id := Id + Char(D[P + I]);
  P := P + N;
  if Mode = 2 then
  begin
    if P + 768 + 4 > Lim then Exit;
    Move(D[P], Pal[0], 768);
    P := P + 768 + 4;
  end;
  (* virtual memory array list *)
  if P + 8 > Lim then Exit;
  if BI32(D, P) <> 3 then Exit;
  VLen := BI32(D, P + 4);
  P := P + 8;
  VEnd := Min(Lim, P + VLen);
  if P + 20 > VEnd then Exit;
  H := BI32(D, P + 8) - BI32(D, P);
  W := BI32(D, P + 12) - BI32(D, P + 4);
  NCh := BI32(D, P + 16);
  P := P + 20;
  if (W <= 0) or (H <= 0) or (Int64(W) * H > 16 * 1024 * 1024) or (NCh < 0) or (NCh > 56) then Exit;
  SetLength(Planes, NCh + 2);
  for K := 0 to NCh + 1 do
  begin
    Ch := ReadVmaChannel(D, P, VEnd, W, H, Written);
    if Written then Planes[K] := Ch else Planes[K] := nil;
  end;
  case Mode of
    1, 8: NColor := 1;  (* grey, duotone *)
    2: NColor := 1;
    4: NColor := 4;
  else
    NColor := 3;
  end;
  (* ---- bevel11 ---- a multichannel pattern (Photoshop's Clouds) with
     one channel written reads as grey *)
  if (Mode = 7) and (NCh >= 1) and (Planes[0] <> nil) and ((NCh < 3) or (Planes[1] = nil) or (Planes[2] = nil)) then
  begin
    Mode := 1;
    NColor := 1;
  end;
  (* ---- end bevel11 ---- *)
  for K := 0 to Min(NColor, NCh) - 1 do
    if Planes[K] = nil then Exit;
  Result := TRaster.Create(W, H);
  for I := 0 to W * H - 1 do
  begin
    case Mode of
      2:
        begin
          Idx := Planes[0][I];
          Result.Data[I] := MakePixel(Pal[Idx * 3], Pal[Idx * 3 + 1], Pal[Idx * 3 + 2]);
        end;
      1, 8: Result.Data[I] := MakePixel(Planes[0][I], Planes[0][I], Planes[0][I]);
      (* ---- cmyk13 ---- CMYK in the stored values, as image data (255 =
         no ink; psd-tools' compositor puts them on its canvas as layer
         data): a plain conversion here, the inks kept (ImgCmykGrad) *)
      4: Result.Data[I] := MakePixel(Planes[0][I] * Planes[3][I] div 255,
          Planes[1][I] * Planes[3][I] div 255, Planes[2][I] * Planes[3][I] div 255);
      (* ---- end cmyk13 ---- *)
    else
      Result.Data[I] := MakePixel(Planes[0][I], Planes[1][I], Planes[2][I]);
    end;
    (* the last slot holds transparency *)
    if Planes[NCh + 1] <> nil then Result.Data[I].A := Planes[NCh + 1][I];
  end;
  (* ---- cmyk13 ---- *)
  if Mode = 4 then CmykPatternRegisterPlanes(Result, Planes[0], Planes[1], Planes[2], Planes[3]);
  (* ---- end cmyk13 ---- *)
end;

function PsdReadPatterns(const D: TBytes; Ofs, Len: Integer; Ids, Names: TStrings): TList;
var
  P, E, N: Integer;
  R: TRaster;
  Id, Name: string;
begin
  Result := TList.Create;
  P := Ofs;
  E := Ofs + Len;
  while P + 4 <= E do
  begin
    N := BI32(D, P);
    Inc(P, 4);
    if (N <= 0) or (P + N > E) then Break;
    R := ReadPattern(D, P, P + N, Id, Name);
    if R <> nil then
    begin
      Result.Add(R);
      Ids.Add(Id);
      Names.Add(Name);
    end;
    P := P + ((N + 3) and not 3);
  end;
end;

function PsdWritePattern(R: TRaster; const Id, Name: string): TBytes;
var
  O, V: TOut;
  US: UnicodeString;
  I, C, K: Integer;
  B: TBytes;
begin
  O.B := nil;
  O.N := 0;
  O32(O, 1);
  O32(O, 3);
  O16(O, R.Height);
  O16(O, R.Width);
  US := WithNul(Name);
  O32(O, Length(US));
  for I := 1 to Length(US) do O16(O, Ord(US[I]));
  O8(O, Length(Id));
  for I := 1 to Length(Id) do O8(O, Ord(Id[I]));
  V.B := nil;
  V.N := 0;
  O32(V, 0);
  O32(V, 0);
  O32(V, R.Height);
  O32(V, R.Width);
  O32(V, 3);
  for C := 0 to 4 do
  begin
    if C = 3 then
    begin
      O32(V, 0); (* user mask slot: empty *)
      Continue;
    end;
    O32(V, 1);
    O32(V, 23 + R.Width * R.Height);
    O32(V, 8);
    O32(V, 0);
    O32(V, 0);
    O32(V, R.Height);
    O32(V, R.Width);
    O16(V, 8);
    O8(V, 0);
    for K := 0 to R.Width * R.Height - 1 do
      case C of
        0: O8(V, R.Data[K].R);
        1: O8(V, R.Data[K].G);
        2: O8(V, R.Data[K].B);
      else
        O8(V, R.Data[K].A);
      end;
  end;
  B := OResult(V);
  O32(O, 3);
  O32(O, Length(B));
  OBytes(O, B);
  Result := OResult(O);
end;

type
  TPatternTable = class
  public
    Ids, Names: TStringList;
    List: TList;
    constructor Create(const GlobalKeep: TBytes);
    destructor Destroy; override;
    function Find(const Id: string): TRaster;
  end;

constructor TPatternTable.Create(const GlobalKeep: TBytes);
var
  I, Ofs, Len, K: Integer;
  Sig, Key: string;
  L: TList;
begin
  inherited Create;
  Ids := TStringList.Create;
  Names := TStringList.Create;
  List := TList.Create;
  I := 0;
  while PsdKeepBlock(GlobalKeep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if (Key = 'Patt') or (Key = 'Pat2') or (Key = 'Pat3') then
    begin
      L := PsdReadPatterns(GlobalKeep, Ofs, Len, Ids, Names);
      for K := 0 to L.Count - 1 do List.Add(L[K]);
      L.Free;
    end;
  end;
end;

destructor TPatternTable.Destroy;
var
  I: Integer;
begin
  for I := 0 to List.Count - 1 do TRaster(List[I]).Free;
  List.Free;
  Ids.Free;
  Names.Free;
  inherited;
end;

function TPatternTable.Find(const Id: string): TRaster;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to Ids.Count - 1 do
    if Ids[I] = Id then
    begin
      Result := TRaster(List[I]);
      Exit;
    end;
end;

{ ---- reading effects ---- }

function Pct(D: TPsdDesc; const Key: string; Def: Double): Double;
begin
  Result := D.GetNum(Key, Def);
end;

procedure ReadPatternRef(E: TLayerEffect; D: TPsdDesc; Pats: TPatternTable);
var
  P: TPsdDesc;
  R: TRaster;
begin
  P := D.GetObj('Ptrn');
  if P = nil then Exit;
  E.PatternName := StripNul(P.GetText('Nm  ', ''));
  E.PatternId := StripNul(P.GetText('Idnt', ''));
  R := Pats.Find(E.PatternId);
  FreeAndNil(E.Pattern);
  if R <> nil then E.Pattern := R.Clone;
end;

function EffectFromDesc(Doc: TImgDocument; K: TFxKind; D: TPsdDesc; Pats: TPatternTable;
  var Reasons: string): TLayerEffect;
var
  E: TLayerEffect;
  S: string;
begin
  E := TLayerEffect.Create(K);
  Result := E;
  E.Enabled := D.GetBool('enab', True);
  E.Mode := DescToBlend(D.GetEnum('Md  ', DescBlend[E.Mode]), E.Mode);
  E.Opacity := Pct(D, 'Opct', E.Opacity);
  E.Color := ColorOf(D.GetObj('Clr '), E.Color);
  E.UseGlobal := D.GetBool('uglg', E.UseGlobal);
  E.Angle := D.GetNum('lagl', E.Angle);
  E.Altitude := D.GetNum('Lald', E.Altitude);
  E.Distance := D.GetNum('Dstn', E.Distance);
  E.Size := D.GetNum('blur', E.Size);
  E.Spread := D.GetNum('Ckmt', E.Spread);
  E.Noise := Pct(D, 'Nose', 0);
  E.Range := Pct(D, 'Inpr', E.Range);
  E.Jitter := Pct(D, 'ShdN', 0);
  E.AntiAlias := D.GetBool('AntA', False);
  E.Knockout := D.GetBool('layerConceals', True);
  if K in [fxSatin, fxBevel] then E.Contour := ContourOf(D.GetObj('MpgS'))
  else E.Contour := ContourOf(D.GetObj('TrnS'));
  case K of
    fxOuterGlow, fxInnerGlow:
      begin
        if D.GetEnum('GlwT', 'SfBL') = 'PrBL' then E.Technique := 1 else E.Technique := 0;
        E.Source := Ord(D.GetEnum('glwS', 'SrcE') = 'SrcC');
        E.UseGradient := D.GetObj('Grad') <> nil;
        if E.UseGradient then E.Gradient := GradientOf(D.GetObj('Grad'));
      end;
    fxBevel:
      begin
        S := D.GetEnum('bvlT', 'SfBL');
        if S = 'PrBL' then E.Technique := 1 else if S = 'Slmt' then E.Technique := 2 else E.Technique := 0;
        S := D.GetEnum('bvlS', 'InrB');
        if S = 'OtrB' then E.BevelStyle := 0
        else if S = 'Embs' then E.BevelStyle := 2
        else if S = 'PlEb' then E.BevelStyle := 3
        else if S = 'strokeEmboss' then E.BevelStyle := 4
        else E.BevelStyle := 1;
        E.Depth := Pct(D, 'srgR', 100);
        E.Up := D.GetEnum('bvlD', 'In  ') <> 'Out ';
        E.Soften := D.GetNum('Sftn', 0);
        E.HiMode := DescToBlend(D.GetEnum('hglM', 'Scrn'), bmScreen);
        E.HiColor := ColorOf(D.GetObj('hglC'), MakePixel(255, 255, 255));
        E.HiOpacity := Pct(D, 'hglO', 75);
        E.ShMode := DescToBlend(D.GetEnum('sdwM', 'Mltp'), bmMultiply);
        E.ShColor := ColorOf(D.GetObj('sdwC'), MakePixel(0, 0, 0));
        E.ShOpacity := Pct(D, 'sdwO', 75);
        E.Gloss := ContourOf(D.GetObj('TrnS'));
        E.GlossAA := D.GetBool('antialiasGloss', False); (* bevel12 *)
        E.UseTexture := D.GetBool('useTexture', False);
        (* ---- shapeedit ---- the bevel's contour and texture *)
        E.UseShape := D.GetBool('useShape', False);
        if D.GetObj('Ptrn') <> nil then
        begin
          E.TexPatternName := StripNul(D.GetObj('Ptrn').GetText('Nm  ', ''));
          E.TexPatternId := StripNul(D.GetObj('Ptrn').GetText('Idnt', ''));
          FreeAndNil(E.TexPattern);
          if Pats.Find(E.TexPatternId) <> nil then E.TexPattern := Pats.Find(E.TexPatternId).Clone;
        end;
        E.TexScale := EnsureRange(Pct(D, 'Scl ', 100), 1, 1000);
        E.TexDepth := EnsureRange(Pct(D, 'textureDepth', 100), -1000, 1000);
        E.TexInvert := D.GetBool('InvT', False);
        E.TexLink := D.GetBool('Algn', True);
        if D.GetObj('phase') <> nil then
        begin
          E.TexPhaseX := D.GetObj('phase').GetNum('Hrzn', 0);
          E.TexPhaseY := D.GetObj('phase').GetNum('Vrtc', 0);
        end;
        (* ---- end shapeedit ---- *)
      end;
    fxSatin:
      E.Invert := D.GetBool('Invr', True);
    fxGradientOverlay:
      begin
        E.FillType := 1;
        E.Gradient := GradientOf(D.GetObj('Grad'));
        E.Angle := D.GetNum('Angl', 90);
        E.Method := D.GetEnum('gs99', 'Gcls');
      end;
    fxPatternOverlay:
      begin
        E.FillType := 2;
        ReadPatternRef(E, D, Pats);
        E.PatAngle := D.GetNum('Angl', 0);
        E.Link := D.GetBool('Algn', True);
      end;
    fxStroke:
      begin
        S := D.GetEnum('Styl', 'OutF');
        if S = 'InsF' then E.Position := 1 else if S = 'CtrF' then E.Position := 2 else E.Position := 0;
        S := D.GetEnum('PntT', 'SClr');
        if S = 'GrFl' then E.FillType := 1 else if S = 'Ptrn' then E.FillType := 2 else E.FillType := 0;
        E.Size := D.GetNum('Sz  ', 3);
        if E.FillType = 1 then
        begin
          E.Gradient := GradientOf(D.GetObj('Grad'));
          E.Angle := D.GetNum('Angl', 90);
          E.Method := D.GetEnum('gradientsInterpolationMethod', 'Gcls');
        end
        else if E.FillType = 2 then
        begin
          ReadPatternRef(E, D, Pats);
          E.PatAngle := D.GetNum('Angl', 0);
          E.Link := D.GetBool('Lnkd', True);
        end;
      end;
  end;
  if (K = fxGradientOverlay) or ((K = fxStroke) and (E.FillType = 1)) then
  begin
    S := D.GetEnum('Type', 'Lnr ');
    if S = 'Rdl ' then E.GradStyle := 1
    else if S = 'Angl' then E.GradStyle := 2
    else if S = 'Rflc' then E.GradStyle := 3
    else if S = 'Dmnd' then E.GradStyle := 4
    else E.GradStyle := 0;
    E.Reverse := D.GetBool('Rvrs', False);
    E.Dither := D.GetBool('Dthr', False);
    E.Align := D.GetBool('Algn', True);
    E.Scale := Pct(D, 'Scl ', 100);
    if D.GetObj('Ofst') <> nil then
    begin
      E.OffX := D.GetObj('Ofst').GetNum('Hrzn', 0);
      E.OffY := D.GetObj('Ofst').GetNum('Vrtc', 0);
    end;
  end;
  if (K = fxPatternOverlay) or ((K = fxStroke) and (E.FillType = 2)) then
  begin
    E.Scale := Pct(D, 'Scl ', 100);
    if D.GetObj('phase') <> nil then
    begin
      E.PhaseX := D.GetObj('phase').GetNum('Hrzn', 0);
      E.PhaseY := D.GetObj('phase').GetNum('Vrtc', 0);
    end;
  end;
  E.PsdDesc := PsdWriteDescriptor(D);
end;

const
  SingleKeys: array[TFxKind] of string = ('DrSh', 'IrSh', 'OrGl', 'IrGl', 'ebbl', 'ChFX',
    'SoFi', 'GrFl', 'patternFill', 'FrFX');
  MultiKeys: array[TFxKind] of string = ('dropShadowMulti', 'innerShadowMulti', '', '', '', '',
    'solidFillMulti', 'gradientFillMulti', '', 'frameFXMulti');
  DescClass: array[TFxKind] of string = ('DrSh', 'IrSh', 'OrGl', 'IrGl', 'ebbl', 'ChFX',
    'SoFi', 'GrFl', 'patternFill', 'FrFX');

procedure ReadFxDesc(Doc: TImgDocument; Fx: TLayerFx; Top: TPsdDesc; Pats: TPatternTable;
  var Reasons: string);
var
  K: TFxKind;
  D, L: TPsdDesc;
  I, J: Integer;
begin
  Fx.ScaleFx := Top.GetNum('Scl ', 100);
  (* ---- vecstroke ---- Photoshop stores the document resolution over 72
     dpi here ('Scl ' 208.33 at 150 dpi) and draws the effects at their
     stated sizes: that is no scaling (the raw block keeps the value) *)
  if (Doc <> nil) and (Doc.DPI > 0) and (Abs(Fx.ScaleFx - Doc.DPI / 72 * 100) < 0.5) then
    Fx.ScaleFx := 100;
  (* ---- end vecstroke ---- *)
  Fx.Master := Top.GetBool('masterFXSwitch', True);
  for J := 0 to High(FxPanelOrder) do
  begin
    K := FxPanelOrder[J];
    L := nil;
    if MultiKeys[K] <> '' then L := Top.GetList(MultiKeys[K]);
    if L <> nil then
    begin
      for I := 0 to L.Count - 1 do
        if L[I].Kind = dkObject then Fx.Add(EffectFromDesc(Doc, K, L[I], Pats, Reasons));
    end
    else
    begin
      D := Top.GetObj(SingleKeys[K]);
      if D <> nil then Fx.Add(EffectFromDesc(Doc, K, D, Pats, Reasons));
    end;
  end;
end;

(* legacy 'lrFX' *)
function LegacyColor(const D: TBytes; P: Integer): TPixel;
begin
  (* colour space (0 = RGB), then four u16 components *)
  Result := MakePixel(D[P + 2], D[P + 4], D[P + 6]);
end;

function LegacyNum(V: Integer): Double;
begin
  if Abs(V) >= 65536 then Result := V / 65536 else Result := V;
end;

procedure ReadLegacy(Fx: TLayerFx; const D: TBytes; Ofs, Len: Integer);
var
  P, E, N, I, BLen, Q: Integer;
  Key: string;
  Ef: TLayerEffect;
  St: Integer;
begin
  P := Ofs;
  E := Ofs + Len;
  if P + 4 > E then Exit;
  N := BU16(D, P + 2);
  P := P + 4;
  for I := 0 to N - 1 do
  begin
    if P + 12 > E then Exit;
    Key := Char(D[P + 4]) + Char(D[P + 5]) + Char(D[P + 6]) + Char(D[P + 7]);
    BLen := BI32(D, P + 8);
    Q := P + 12;
    P := Q + BLen;
    if P > E then Exit;
    Ef := nil;
    if ((Key = 'dsdw') or (Key = 'isdw')) and (BLen >= 41) then
    begin
      if Key = 'dsdw' then Ef := TLayerEffect.Create(fxDropShadow) else Ef := TLayerEffect.Create(fxInnerShadow);
      Ef.Size := LegacyNum(BI32(D, Q + 4));
      Ef.Angle := LegacyNum(BI32(D, Q + 12));
      Ef.Distance := LegacyNum(BI32(D, Q + 16));
      Ef.Color := LegacyColor(D, Q + 20);
      Ef.Mode := PsdKeyToBlend(Char(D[Q + 34]) + Char(D[Q + 35]) + Char(D[Q + 36]) + Char(D[Q + 37]));
      Ef.Enabled := D[Q + 38] <> 0;
      Ef.UseGlobal := D[Q + 39] <> 0;
      Ef.Opacity := D[Q + 40] / 255 * 100;
    end
    else if ((Key = 'oglw') or (Key = 'iglw')) and (BLen >= 32) then
    begin
      if Key = 'oglw' then Ef := TLayerEffect.Create(fxOuterGlow) else Ef := TLayerEffect.Create(fxInnerGlow);
      Ef.Size := LegacyNum(BI32(D, Q + 4));
      Ef.Color := LegacyColor(D, Q + 12);
      Ef.Mode := PsdKeyToBlend(Char(D[Q + 26]) + Char(D[Q + 27]) + Char(D[Q + 28]) + Char(D[Q + 29]));
      Ef.Enabled := D[Q + 30] <> 0;
      Ef.Opacity := D[Q + 31] / 255 * 100;
      if (Key = 'iglw') and (BLen >= 33) then Ef.Source := Ord(D[Q + 32] <> 0);
    end
    else if (Key = 'bevl') and (BLen >= 58) then
    begin
      Ef := TLayerEffect.Create(fxBevel);
      Ef.Angle := LegacyNum(BI32(D, Q + 4));
      Ef.Depth := LegacyNum(BI32(D, Q + 8));
      Ef.Size := LegacyNum(BI32(D, Q + 12));
      Ef.HiMode := PsdKeyToBlend(Char(D[Q + 20]) + Char(D[Q + 21]) + Char(D[Q + 22]) + Char(D[Q + 23]));
      Ef.ShMode := PsdKeyToBlend(Char(D[Q + 28]) + Char(D[Q + 29]) + Char(D[Q + 30]) + Char(D[Q + 31]));
      Ef.HiColor := LegacyColor(D, Q + 32);
      Ef.ShColor := LegacyColor(D, Q + 42);
      St := D[Q + 52];
      case St of
        1: Ef.BevelStyle := 0;
        2: Ef.BevelStyle := 1;
        3: Ef.BevelStyle := 2;
        4: Ef.BevelStyle := 3;
      else
        Ef.BevelStyle := 1;
      end;
      Ef.HiOpacity := D[Q + 53] / 255 * 100;
      Ef.ShOpacity := D[Q + 54] / 255 * 100;
      Ef.Enabled := D[Q + 55] <> 0;
      Ef.UseGlobal := D[Q + 56] <> 0;
      Ef.Up := D[Q + 57] = 0;
    end
    else if (Key = 'sofi') and (BLen >= 24) then
    begin
      Ef := TLayerEffect.Create(fxColorOverlay);
      Ef.Mode := PsdKeyToBlend(Char(D[Q + 8]) + Char(D[Q + 9]) + Char(D[Q + 10]) + Char(D[Q + 11]));
      Ef.Color := LegacyColor(D, Q + 12);
      Ef.Opacity := D[Q + 22] / 255 * 100;
      Ef.Enabled := D[Q + 23] <> 0;
    end;
    if Ef <> nil then Fx.Add(Ef);
  end;
end;

procedure AddReasons(O: TImgObject; Fx: TLayerFx; IsShape: Boolean; var Reasons: string);
var
  I: Integer;
  E: TLayerEffect;
begin
  if not Fx.Master then Exit;
  for I := 0 to Fx.Count - 1 do
  begin
    E := Fx[I];
    if not E.Enabled then Continue;
    (* ---- fxbevel ---- what ImgFxBevel draws as Photoshop does: smooth
       bevels and embosses (inner, outer, emboss, pillow) with a linear
       gloss, no texture, lit in the plain or linear modes; satin with a linear contour; inner shadows and
       edge-lit soft inner glows with no choke in the plain modes *)
    case E.Kind of
      fxBevel:
        if (E.Technique <> 0) or (E.BevelStyle = 4) or E.UseTexture or
          not FxContourIsLinear(E.Gloss) or (E.UseShape and not FxContourIsLinear(E.Contour)) or
          not (E.HiMode in [bmNormal, bmScreen, bmMultiply, bmAdd, bmLinearBurn]) or
          not (E.ShMode in [bmNormal, bmScreen, bmMultiply, bmAdd, bmLinearBurn]) then
          PsdAddReason(Reasons, 'layer effects: bevel and emboss is drawn approximately');
      fxSatin:
        if not FxContourIsLinear(E.Contour) then
          PsdAddReason(Reasons, 'layer effects: satin is drawn approximately');
      fxInnerShadow, fxInnerGlow:
        if (E.Spread > 0) or not (E.Mode in [bmNormal, bmMultiply, bmScreen]) or
          ((E.Kind = fxInnerGlow) and ((E.Technique = 1) or (E.Source = 1))) then
          PsdAddReason(Reasons, 'layer effects: inner shadows and glows are drawn approximately');
    end;
    (* ---- end fxbevel ---- *)
    if (E.Kind in [fxDropShadow, fxInnerShadow, fxOuterGlow, fxInnerGlow]) and (E.Noise > 0) then
      PsdAddReason(Reasons, 'layer effects: noise');
    (* ---- pat13 ---- gradient glows without jitter follow Photoshop
       (ImgFxGlow: PhotoCraft outer-glow-gradient max 9, mean 1.1;
       the fade-in's size law is fitted on two files) *)
    if (E.Kind in [fxOuterGlow, fxInnerGlow]) and (E.Jitter > 0) then
      PsdAddReason(Reasons, 'layer effects: glow jitter');
    (* ---- end pat13 ---- *)
    if (E.Kind in [fxDropShadow, fxInnerShadow, fxOuterGlow, fxInnerGlow]) and
      not FxContourIsLinear(E.Contour) then
      PsdAddReason(Reasons, 'layer effects: contours');
    (* ---- pat13 ---- noise gradients follow Photoshop's generator now (ImgNoiseGrad) *)
    if (E.FillType = 2) and (E.Kind in [fxPatternOverlay, fxStroke]) and (E.Pattern = nil) then
      PsdAddReason(Reasons, 'layer effects: a pattern the file does not hold');
    (* what is drawn close to Photoshop but not the same *)
    (* ---- vecstroke ---- strokes follow the path (ImgPsdVector) *)
    (* ---- fxbevel ---- overlays on a shape cover its pixels, which hold
       the path's antialiased coverage (and the gradient box is the path's
       bounds, floored): drawn as Photoshop does; a stroke inside a shape
       is not quite at its sharp corners *)
    if IsShape and (E.Kind = fxStroke) and (E.Position = 1) then
      PsdAddReason(Reasons, 'layer effects: strokes inside a vector shape are drawn slightly differently at its corners');
    (* ---- end fxbevel ---- *)
    if IsShape and (E.Kind = fxStroke) and (ObjVecShape(O) = nil) then
      PsdAddReason(Reasons, 'layer effects: on a vector shape they follow its path, here its pixels');
    (* ---- end vecstroke ---- *)
    (* ---- fxedge ---- spread, Precise glows, the glow range and the soft
       modes follow Photoshop now (ImgFxEdge); a soft Dissolve is unchecked *)
    if (E.Kind in [fxDropShadow, fxOuterGlow]) and (E.Size > 0) and (E.Mode = bmDissolve) then
      PsdAddReason(Reasons, 'layer effects: soft shadows and glows in Dissolve are unchecked');
    (* ---- end fxedge ---- *)
    (* ---- pat13 ---- Smooth gradients follow Photoshop now (turning stops
       and hard edges: ImgLayerFx SmoothTable, ImgFxStroke) *)
    if (E.FillType = 2) and (E.Kind in [fxPatternOverlay, fxStroke]) and (Abs(E.PatAngle) > 1e-9) and
      (Abs(E.Scale - 100) > 1e-9) and not FxPatternTurnChecked(E.PatAngle, E.Scale / 100) (* pat12 *) then
      PsdAddReason(Reasons, 'layer effects: rotated, scaled patterns are resampled differently');
    (* ---- fxedge ---- raster strokes follow Photoshop's distance now
       (ImgFxEdge); 1 - 2 px strokes along a vector shape's path and
       gradient strokes on shapes still differ a little *)
    if IsShape and (E.Kind = fxStroke) and (E.Size <= 2) then
      PsdAddReason(Reasons, 'layer effects: 1-2 px strokes on vector shapes are antialiased slightly differently');
    (* ---- shapestroke ---- gradient strokes on shapes follow Photoshop now
       (Classic stops the colour turns back at: ImgFxStroke) *)
    (* ---- end fxedge ---- *)
  end;
end;

function PsdFxAttach(Doc: TImgDocument; O: TImgObject; const Blocks: TBytes; FillOp: Integer;
  const GlobalKeep, Keep: TBytes; AllowLegacy: Boolean; var Reasons: string): Boolean;
var
  Fx: TLayerFx;
  I, Ofs, Len, P: Integer;
  Sig, Key: string;
  Top: TPsdDesc;
  Pats: TPatternTable;
  Got2, GotM, GotS: Boolean;
  Raw: TBytes;
begin
  Result := True;
  if (Length(Blocks) = 0) and (FillOp >= 255) then Exit;
  Fx := TLayerFx.Create;
  Pats := TPatternTable.Create(GlobalKeep);
  Raw := nil;
  try
    try
      Fx.FillOpacity := EnsureRange(FillOp, 0, 255);
      Got2 := False;
      GotM := False;
      GotS := False;
      I := 0;
      while PsdKeepBlock(Blocks, I, Sig, Key, Ofs, Len) do
      begin
        Inc(I);
        if Key = 'lmfx' then GotM := True;
        if Key = 'lfx2' then Got2 := True;
        if Key = 'lfxs' then GotS := True;
      end;
      I := 0;
      while PsdKeepBlock(Blocks, I, Sig, Key, Ofs, Len) do
      begin
        Inc(I);
        if Key = 'fxrp' then
        begin
          if Len >= 16 then
          begin
            Fx.HasRef := True;
            Fx.RefX := BF64(Blocks, Ofs) - O.Left;
            Fx.RefY := BF64(Blocks, Ofs + 8) - O.Top;
          end;
          Continue;
        end;
        (* 'lfxs': an older spelling of 'lfx2', same layout *)
        if (Key = 'lmfx') or ((Key = 'lfx2') and not GotM) or
          ((Key = 'lfxs') and not GotM and not Got2) then
        begin
          if Len < 8 then Continue;
          P := Ofs + 8; (* object effects version, descriptor version *)
          Top := PsdReadDescriptor(Blocks, P, Ofs + Len);
          try
            ReadFxDesc(Doc, Fx, Top, Pats, Reasons);
          finally
            Top.Free;
          end;
        end
        else if (Key = 'lrFX') and not Got2 and not GotM and not GotS and AllowLegacy then
          ReadLegacy(Fx, Blocks, Ofs, Len);
        if Key <> 'fxrp' then PsdKeepAdd(Raw, Sig, Key, Blocks, Ofs, Len);
      end;
      (* "Blend interior effects as group" ('infx', kept with the layer) *)
      I := 0;
      while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
      begin
        Inc(I);
        if (Key = 'infx') and (Len >= 1) then Fx.BlendInterior := Keep[Ofs] <> 0;
        if (Key = 'clbl') and (Len >= 1) then Fx.ClipsOver := Keep[Ofs] = 0;
      end;
      AddReasons(O, Fx, (O.PsdKind = 3) and (PsdKeepHas(Keep, 'vmsk') or PsdKeepHas(Keep, 'vsms')), Reasons);
      (* ---- compose2 ---- blending kept to some channels ('brst', Advanced
         Blending's channel checkboxes) is drawn now (ImgBlendOpts reads it,
         ImgChanBlend draws it) *)
      Fx.PsdRaw := Raw;
      Fx.PsdSig := Fx.Signature;
    except
      Result := False;
      Fx.Free;
      Exit;
    end;
  finally
    Pats.Free;
  end;
  FreeAndNil(O.LayerFx);
  if (Fx.Count = 0) and (Fx.FillOpacity >= 255) and (Length(Raw) = 0) then Fx.Free
  else O.LayerFx := Fx;
end;

{ ---- writing effects ---- }

procedure EffectToDesc(Doc: TImgDocument; E: TLayerEffect; D: TPsdDesc);
var
  O: TPsdDesc;
  S: string;
begin
  D.SetBool('enab', E.Enabled);
  if D.Find('present') <> nil then D.SetBool('present', True);
  if (E.Kind <> fxBevel) then SetBlend(D, 'Md  ', E.Mode);
  if E.Kind in [fxDropShadow, fxInnerShadow, fxOuterGlow, fxInnerGlow, fxSatin, fxColorOverlay, fxStroke] then
    if not ((E.Kind in [fxOuterGlow, fxInnerGlow]) and E.UseGradient) then
      SetColor(D, 'Clr ', E.Color);
  if E.Kind <> fxBevel then D.SetUnit('Opct', '#Prc', E.Opacity);
  case E.Kind of
    fxDropShadow, fxInnerShadow:
      begin
        D.SetBool('uglg', E.UseGlobal);
        D.SetUnit('lagl', '#Ang', E.Angle);
        D.SetUnit('Dstn', '#Pxl', E.Distance);
        D.SetUnit('Ckmt', '#Pxl', E.Spread);
        D.SetUnit('blur', '#Pxl', E.Size);
        D.SetUnit('Nose', '#Prc', E.Noise);
        D.SetBool('AntA', E.AntiAlias);
        SetContour(D, 'TrnS', E.Contour);
        if E.Kind = fxDropShadow then D.SetBool('layerConceals', E.Knockout);
      end;
    fxOuterGlow, fxInnerGlow:
      begin
        if E.UseGradient then SetGradient(D, E.Gradient) else D.Remove('Grad');
        if E.Technique = 1 then D.SetEnum('GlwT', 'BETE', 'PrBL') else D.SetEnum('GlwT', 'BETE', 'SfBL');
        D.SetUnit('Ckmt', '#Pxl', E.Spread);
        D.SetUnit('blur', '#Pxl', E.Size);
        D.SetUnit('Nose', '#Prc', E.Noise);
        D.SetUnit('ShdN', '#Prc', E.Jitter);
        D.SetBool('AntA', E.AntiAlias);
        SetContour(D, 'TrnS', E.Contour);
        D.SetUnit('Inpr', '#Prc', E.Range);
        if E.Kind = fxInnerGlow then
        begin
          if E.Source = 1 then D.SetEnum('glwS', 'IGSr', 'SrcC') else D.SetEnum('glwS', 'IGSr', 'SrcE');
        end;
      end;
    fxBevel:
      begin
        SetBlend(D, 'hglM', E.HiMode);
        SetColor(D, 'hglC', E.HiColor);
        D.SetUnit('hglO', '#Prc', E.HiOpacity);
        SetBlend(D, 'sdwM', E.ShMode);
        SetColor(D, 'sdwC', E.ShColor);
        D.SetUnit('sdwO', '#Prc', E.ShOpacity);
        case E.Technique of
          1: S := 'PrBL';
          2: S := 'Slmt';
        else
          S := 'SfBL';
        end;
        D.SetEnum('bvlT', 'bvlT', S);
        case E.BevelStyle of
          0: S := 'OtrB';
          2: S := 'Embs';
          3: S := 'PlEb';
          4: S := 'strokeEmboss';
        else
          S := 'InrB';
        end;
        D.SetEnum('bvlS', 'BESl', S);
        D.SetBool('uglg', E.UseGlobal);
        D.SetUnit('lagl', '#Ang', E.Angle);
        D.SetUnit('Lald', '#Ang', E.Altitude);
        D.SetUnit('srgR', '#Prc', E.Depth);
        D.SetUnit('blur', '#Pxl', E.Size);
        if E.Up then D.SetEnum('bvlD', 'BESs', 'In  ') else D.SetEnum('bvlD', 'BESs', 'Out ');
        SetContour(D, 'TrnS', E.Gloss);
        if E.GlossAA or (D.Find('antialiasGloss') <> nil) then D.SetBool('antialiasGloss', E.GlossAA); (* bevel12 *)
        D.SetUnit('Sftn', '#Pxl', E.Soften);
        D.SetBool('AntA', E.AntiAlias);
        SetContour(D, 'MpgS', E.Contour);
        (* ---- shapeedit ---- the bevel's contour and texture *)
        if E.UseShape or (D.Find('useShape') <> nil) then D.SetBool('useShape', E.UseShape);
        if E.UseShape or (D.Find('Inpr') <> nil) then D.SetUnit('Inpr', '#Prc', E.Range);
        if E.UseTexture or (D.Find('useTexture') <> nil) then D.SetBool('useTexture', E.UseTexture);
        if E.UseTexture or (D.Find('Ptrn') <> nil) then
        begin
          O := D.GetObj('Ptrn');
          if (O = nil) or (StripNul(O.GetText('Idnt', '')) <> E.TexPatternId) then
          begin
            O := D.SetObj('Ptrn', 'Ptrn');
            O.SetText('Nm  ', WithNul(E.TexPatternName));
            O.SetText('Idnt', WithNul(E.TexPatternId));
          end;
          D.SetUnit('Scl ', '#Prc', E.TexScale);
          D.SetUnit('textureDepth', '#Prc', E.TexDepth);
          D.SetBool('InvT', E.TexInvert);
          D.SetBool('Algn', E.TexLink);
          O := D.GetObj('phase');
          if (O = nil) or (Abs(O.GetNum('Hrzn', 0) - E.TexPhaseX) > 1e-9) or
            (Abs(O.GetNum('Vrtc', 0) - E.TexPhaseY) > 1e-9) then
          begin
            O := D.SetObj('phase', 'Pnt ');
            O.SetDouble('Hrzn', E.TexPhaseX);
            O.SetDouble('Vrtc', E.TexPhaseY);
          end;
        end;
        (* ---- end shapeedit ---- *)
      end;
    fxSatin:
      begin
        D.SetBool('AntA', E.AntiAlias);
        D.SetBool('Invr', E.Invert);
        D.SetUnit('lagl', '#Ang', E.Angle);
        D.SetUnit('Dstn', '#Pxl', E.Distance);
        D.SetUnit('blur', '#Pxl', E.Size);
        SetContour(D, 'MpgS', E.Contour);
      end;
    fxStroke:
      begin
        case E.Position of
          1: D.SetEnum('Styl', 'FStl', 'InsF');
          2: D.SetEnum('Styl', 'FStl', 'CtrF');
        else
          D.SetEnum('Styl', 'FStl', 'OutF');
        end;
        case E.FillType of
          1: D.SetEnum('PntT', 'FrFl', 'GrFl');
          2: D.SetEnum('PntT', 'FrFl', 'Ptrn');
        else
          D.SetEnum('PntT', 'FrFl', 'SClr');
        end;
        D.SetUnit('Sz  ', '#Pxl', E.Size);
      end;
  end;
  if (E.Kind = fxGradientOverlay) or ((E.Kind = fxStroke) and (E.FillType = 1)) then
  begin
    SetGradient(D, E.Gradient);
    D.SetUnit('Angl', '#Ang', E.Angle);
    case E.GradStyle of
      1: S := 'Rdl ';
      2: S := 'Angl';
      3: S := 'Rflc';
      4: S := 'Dmnd';
    else
      S := 'Lnr ';
    end;
    D.SetEnum('Type', 'GrdT', S);
    D.SetBool('Rvrs', E.Reverse);
    D.SetBool('Dthr', E.Dither);
    D.SetBool('Algn', E.Align);
    D.SetUnit('Scl ', '#Prc', E.Scale);
    O := D.GetObj('Ofst');
    if (O = nil) or (Abs(O.GetNum('Hrzn', 0) - E.OffX) > 1e-9) or (Abs(O.GetNum('Vrtc', 0) - E.OffY) > 1e-9) then
    begin
      O := D.SetObj('Ofst', 'Pnt ');
      O.SetUnit('Hrzn', '#Prc', E.OffX);
      O.SetUnit('Vrtc', '#Prc', E.OffY);
    end;
    if E.Kind = fxGradientOverlay then
    begin
      if (E.Method <> 'Gcls') or (D.Find('gs99') <> nil) then D.SetEnum('gs99', 'gradientInterpolationMethodType', E.Method);
    end
    else if (E.Method <> 'Gcls') or (D.Find('gradientsInterpolationMethod') <> nil) then
      D.SetEnum('gradientsInterpolationMethod', 'gradientInterpolationMethodType', E.Method);
  end;
  if (E.Kind = fxPatternOverlay) or ((E.Kind = fxStroke) and (E.FillType = 2)) then
  begin
    O := D.GetObj('Ptrn');
    if (O = nil) or (StripNul(O.GetText('Idnt', '')) <> E.PatternId) then
    begin
      O := D.SetObj('Ptrn', 'Ptrn');
      O.SetText('Nm  ', WithNul(E.PatternName));
      O.SetText('Idnt', WithNul(E.PatternId));
    end;
    D.SetUnit('Scl ', '#Prc', E.Scale);
    D.SetUnit('Angl', '#Ang', E.PatAngle);
    if E.Kind = fxStroke then D.SetBool('Lnkd', E.Link) else D.SetBool('Algn', E.Link);
    O := D.GetObj('phase');
    if (O = nil) or (Abs(O.GetNum('Hrzn', 0) - E.PhaseX) > 1e-9) or (Abs(O.GetNum('Vrtc', 0) - E.PhaseY) > 1e-9) then
    begin
      O := D.SetObj('phase', 'Pnt ');
      O.SetDouble('Hrzn', E.PhaseX);
      O.SetDouble('Vrtc', E.PhaseY);
    end;
  end;
end;

function DescOfEffect(Doc: TImgDocument; E: TLayerEffect): TPsdDesc;
var
  P: Integer;
begin
  Result := nil;
  if Length(E.PsdDesc) > 0 then
  begin
    P := 0;
    try
      Result := PsdReadDescriptor(E.PsdDesc, P, Length(E.PsdDesc));
    except
      Result := nil;
    end;
  end;
  if Result = nil then
  begin
    Result := NewPsdObject(DescClass[E.Kind]);
    Result.SetBool('enab', True);
    Result.SetBool('present', True);
    Result.SetBool('showInDialog', True);
  end;
  EffectToDesc(Doc, E, Result);
end;

function BuildTop(Doc: TImgDocument; Fx: TLayerFx; Multi: Boolean): TPsdDesc;
var
  J, I, N: Integer;
  K: TFxKind;
  D, L: TPsdDesc;
  E: TLayerEffect;
begin
  Result := NewPsdObject('null');
  Result.SetUnit('Scl ', '#Prc', Fx.ScaleFx);
  Result.SetBool('masterFXSwitch', Fx.Master);
  for J := 0 to High(FxPanelOrder) do
  begin
    K := FxPanelOrder[J];
    N := 0;
    for I := 0 to Fx.Count - 1 do
      if Fx[I].Kind = K then Inc(N);
    if N = 0 then Continue;
    if Multi and (MultiKeys[K] <> '') then
    begin
      L := Result.SetList(MultiKeys[K]);
      for I := 0 to Fx.Count - 1 do
        if Fx[I].Kind = K then
        begin
          D := DescOfEffect(Doc, Fx[I]);
          D.Key := '';
          L.Add(D);
        end;
    end
    else
    begin
      E := Fx.FirstOf(K);
      D := DescOfEffect(Doc, E);
      D.Key := SingleKeys[K];
      D.KeyLong := Length(D.Key) <> 4;
      Result.Add(D);
    end;
  end;
end;

function FxBlockData(Top: TPsdDesc): TBytes;
var
  O: TOut;
begin
  O.B := nil;
  O.N := 0;
  O32(O, 0);
  O32(O, 16);
  OBytes(O, PsdWriteDescriptor(Top));
  while O.N mod 4 <> 0 do O8(O, 0);
  Result := OResult(O);
end;

function PsdFxBlocks(Doc: TImgDocument; O: TImgObject): TBytes;
var
  Fx: TLayerFx;
  Top: TPsdDesc;
  B: TBytes;
  I: Integer;
  Multi: Boolean;
  K: TFxKind;
  N: Integer;
  Ob: TOut;
begin
  Result := nil;
  Fx := ObjFx(O);
  if Fx = nil then Exit;
  if (Length(Fx.PsdRaw) > 0) and (Fx.PsdSig = Fx.Signature) then
  begin
    (* unchanged since the file was read: as read *)
    Result := Copy(Fx.PsdRaw, 0, Length(Fx.PsdRaw));
  end
  else if Fx.Count > 0 then
  begin
    Multi := False;
    for K := Low(TFxKind) to High(TFxKind) do
    begin
      N := 0;
      for I := 0 to Fx.Count - 1 do
        if Fx[I].Kind = K then Inc(N);
      if (N > 1) and (MultiKeys[K] <> '') then Multi := True;
    end;
    Top := BuildTop(Doc, Fx, False);
    try
      B := FxBlockData(Top);
      PsdKeepAdd(Result, '8BIM', 'lfx2', B, 0, Length(B));
    finally
      Top.Free;
    end;
    if Multi then
    begin
      Top := BuildTop(Doc, Fx, True);
      try
        B := FxBlockData(Top);
        PsdKeepAdd(Result, '8BIM', 'lmfx', B, 0, Length(B));
      finally
        Top.Free;
      end;
    end;
  end;
  if Fx.FillOpacity < 255 then
  begin
    SetLength(B, 4);
    B[0] := Fx.FillOpacity;
    B[1] := 0;
    B[2] := 0;
    B[3] := 0;
    PsdKeepAdd(Result, '8BIM', 'iOpa', B, 0, 4);
  end;
  if Fx.HasRef then
  begin
    Ob.B := nil;
    Ob.N := 0;
    OF64(Ob, Fx.RefX + O.Left);
    OF64(Ob, Fx.RefY + O.Top);
    B := OResult(Ob);
    PsdKeepAdd(Result, '8BIM', 'fxrp', B, 0, Length(B));
  end;
end;

function PsdFxGlobalBlocks(Doc: TImgDocument): TBytes;
var
  Pats: TPatternTable;
  I, J: Integer;
  E: TLayerEffect;
  Fx: TLayerFx;
  O: TOut;
  B: TBytes;
  Done: TStringList;
begin
  Result := nil;
  if not DocHasLayerFx(Doc) then Exit;
  Pats := TPatternTable.Create(Doc.PsdGlobalKeep);
  Done := TStringList.Create;
  O.B := nil;
  O.N := 0;
  try
    for I := 0 to Doc.Count - 1 do
    begin
      Fx := ObjFx(Doc[I]);
      if Fx = nil then Continue;
      for J := 0 to Fx.Count - 1 do
      begin
        E := Fx[J];
        (* ---- shapeedit ---- a bevel's texture *)
        if (E.Kind = fxBevel) and (E.TexPattern <> nil) and (E.TexPatternId <> '') and
          (Pats.Find(E.TexPatternId) = nil) and (Done.IndexOf(E.TexPatternId) < 0) then
        begin
          Done.Add(E.TexPatternId);
          B := PsdWritePattern(E.TexPattern, E.TexPatternId, E.TexPatternName);
          O32(O, Length(B));
          OBytes(O, B);
          while O.N mod 4 <> 0 do O8(O, 0);
        end;
        (* ---- end shapeedit ---- *)
        if (E.Pattern = nil) or (E.FillType <> 2) then Continue;
        if E.PatternId = '' then Continue;
        if (Pats.Find(E.PatternId) <> nil) or (Done.IndexOf(E.PatternId) >= 0) then Continue;
        Done.Add(E.PatternId);
        B := PsdWritePattern(E.Pattern, E.PatternId, E.PatternName);
        O32(O, Length(B));
        OBytes(O, B);
        while O.N mod 4 <> 0 do O8(O, 0);
      end;
    end;
    if O.N > 0 then
    begin
      B := OResult(O);
      PsdKeepAdd(Result, '8BIM', 'Patt', B, 0, Length(B));
    end;
  finally
    Done.Free;
    Pats.Free;
  end;
end;

function PsdFxResources(Doc: TImgDocument): TBytes;
var
  O: TOut;
begin
  Result := nil;
  if not DocHasLayerFx(Doc) then Exit;
  O.B := nil;
  O.N := 0;
  OKey(O, '8BIM');
  O16(O, 1037);
  O16(O, 0);
  O32(O, 4);
  O32(O, Cardinal(Round(Doc.FxGlobalAngle)));
  OKey(O, '8BIM');
  O16(O, 1049);
  O16(O, 0);
  O32(O, 4);
  O32(O, Cardinal(Round(Doc.FxGlobalAltitude)));
  Result := OResult(O);
end;


(* ---- vecshape ---- fill layers and shape strokes drawn from their path *)

function ContentEffect(Doc: TImgDocument; D: TPsdDesc; const Kind: string; Pats: TPatternTable): TLayerEffect;
var
  K: TFxKind;
  Why: string;
begin
  if (Kind = 'GdFl') or ((Kind = '') and (D.GetObj('Grad') <> nil)) then K := fxGradientOverlay
  else if (Kind = 'PtFl') or ((Kind = '') and (D.GetObj('Ptrn') <> nil)) then K := fxPatternOverlay
  else K := fxColorOverlay;
  Why := '';
  Result := EffectFromDesc(Doc, K, D, Pats, Why);
  Result.Enabled := True;
  Result.Mode := bmNormal;
  Result.Opacity := 100;
  if K = fxGradientOverlay then
  begin
    (* a fill's gradient: 'gs99' when it has one, else classic *)
    Result.Method := D.GetEnum('gs99', D.GetEnum('gradientsInterpolationMethod', 'Gcls'));
    (* a fill without an angle runs left to right *)
    Result.Angle := D.GetNum('Angl', 0);
  end;
end;

function ReadContent(Doc: TImgDocument; const Keep, GlobalKeep: TBytes; Stroke: Boolean): TLayerEffect;
var
  I, Ofs, Len, P: Integer;
  Sig, Key, Kind: string;
  Top, C: TPsdDesc;
  Pats: TPatternTable;
begin
  Result := nil;
  Pats := TPatternTable.Create(GlobalKeep);
  try
    I := 0;
    while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
    begin
      Inc(I);
      Kind := '';
      if Stroke then
      begin
        if Key <> 'vstk' then Continue;
        P := Ofs + 4;
      end
      else if (Key = 'SoCo') or (Key = 'GdFl') or (Key = 'PtFl') then
      begin
        Kind := Key;
        P := Ofs + 4;
      end
      else if (Key = 'vscg') and (Len >= 8) then
      begin
        Kind := Chr(Keep[Ofs]) + Chr(Keep[Ofs + 1]) + Chr(Keep[Ofs + 2]) + Chr(Keep[Ofs + 3]);
        P := Ofs + 8;
      end
      else
        Continue;
      if P >= Ofs + Len then Continue;
      try
        Top := PsdReadDescriptor(Keep, P, Ofs + Len);
      except
        Continue;
      end;
      try
        if Stroke then
        begin
          C := Top.GetObj('strokeStyleContent');
          if C <> nil then
          begin
            Result := ContentEffect(Doc, C, '', Pats);
            Result.Opacity := Top.GetNum('strokeStyleOpacity', 100);
            Result.Mode := DescToBlend(Top.GetEnum('strokeStyleBlendMode', 'Nrml'), bmNormal);
          end;
        end
        else
          Result := ContentEffect(Doc, Top, Kind, Pats);
      finally
        Top.Free;
      end;
      if Result <> nil then Exit;
    end;
  finally
    Pats.Free;
  end;
end;

function PsdFillContentEffect(Doc: TImgDocument; const Keep, GlobalKeep: TBytes): TLayerEffect;
begin
  Result := ReadContent(Doc, Keep, GlobalKeep, False);
end;

function PsdStrokeContentEffect(Doc: TImgDocument; const Keep, GlobalKeep: TBytes): TLayerEffect;
begin
  Result := ReadContent(Doc, Keep, GlobalKeep, True);
end;

(* ---- shapeedit ---- *)
procedure PsdContentToDesc(Doc: TImgDocument; E: TLayerEffect; D: TPsdDesc);
var
  O: TPsdDesc;
  S: string;
begin
  if E.Kind = fxGradientOverlay then
  begin
    SetGradient(D, E.Gradient);
    D.SetUnit('Angl', '#Ang', E.Angle);
    case E.GradStyle of
      1: S := 'Rdl ';
      2: S := 'Angl';
      3: S := 'Rflc';
      4: S := 'Dmnd';
    else
      S := 'Lnr ';
    end;
    D.SetEnum('Type', 'GrdT', S);
    if E.Reverse or (D.Find('Rvrs') <> nil) then D.SetBool('Rvrs', E.Reverse);
    if E.Dither or (D.Find('Dthr') <> nil) then D.SetBool('Dthr', E.Dither);
    D.SetBool('Algn', E.Align);
    D.SetUnit('Scl ', '#Prc', E.Scale);
    O := D.GetObj('Ofst');
    if (O = nil) or (Abs(O.GetNum('Hrzn', 0) - E.OffX) > 1e-9) or (Abs(O.GetNum('Vrtc', 0) - E.OffY) > 1e-9) then
    begin
      O := D.SetObj('Ofst', 'Pnt ');
      O.SetUnit('Hrzn', '#Prc', E.OffX);
      O.SetUnit('Vrtc', '#Prc', E.OffY);
    end;
    if (E.Method <> 'Gcls') or (D.Find('gs99') <> nil) then
      D.SetEnum('gs99', 'gradientInterpolationMethodType', E.Method);
    D.Remove('Clr ');
    D.Remove('Ptrn');
  end
  else if E.Kind = fxPatternOverlay then
  begin
    O := D.GetObj('Ptrn');
    if (O = nil) or (StripNul(O.GetText('Idnt', '')) <> E.PatternId) then
    begin
      O := D.SetObj('Ptrn', 'Ptrn');
      O.SetText('Nm  ', WithNul(E.PatternName));
      O.SetText('Idnt', WithNul(E.PatternId));
    end;
    D.SetUnit('Scl ', '#Prc', E.Scale);
    if (Abs(E.PatAngle) > 1e-9) or (D.Find('Angl') <> nil) then D.SetUnit('Angl', '#Ang', E.PatAngle);
    D.SetBool('Algn', E.Link);
    O := D.GetObj('phase');
    if (O = nil) or (Abs(O.GetNum('Hrzn', 0) - E.PhaseX) > 1e-9) or (Abs(O.GetNum('Vrtc', 0) - E.PhaseY) > 1e-9) then
    begin
      O := D.SetObj('phase', 'Pnt ');
      O.SetDouble('Hrzn', E.PhaseX);
      O.SetDouble('Vrtc', E.PhaseY);
    end;
    D.Remove('Clr ');
    D.Remove('Grad');
  end
  else
  begin
    SetColor(D, 'Clr ', E.Color);
    D.Remove('Grad');
    D.Remove('Ptrn');
  end;
end;

function PsdContentFromDesc(Doc: TImgDocument; D: TPsdDesc; const Kind: string;
  const GlobalKeep: TBytes): TLayerEffect;
var
  Pats: TPatternTable;
begin
  Pats := TPatternTable.Create(GlobalKeep);
  try
    Result := ContentEffect(Doc, D, Kind, Pats);
  finally
    Pats.Free;
  end;
end;
(* ---- end shapeedit ---- *)

procedure PsdStrokeDashes(const Keep: TBytes; out Dashes: TFxSingleArray; out Offset: Double);
var
  I, Ofs, Len, P, K, N: Integer;
  Sig, Key: string;
  Top, L: TPsdDesc;
begin
  Dashes := nil;
  Offset := 0;
  I := 0;
  while PsdKeepBlock(Keep, I, Sig, Key, Ofs, Len) do
  begin
    Inc(I);
    if (Key <> 'vstk') or (Len < 8) then Continue;
    P := Ofs + 4;
    try
      Top := PsdReadDescriptor(Keep, P, Ofs + Len);
    except
      Exit;
    end;
    try
      Offset := Top.GetNum('strokeStyleLineDashOffset', 0);
      L := Top.GetList('strokeStyleLineDashSet');
      if L <> nil then
      begin
        N := 0;
        SetLength(Dashes, L.Count);
        for K := 0 to L.Count - 1 do
          if L[K].Kind in [dkDouble, dkUnitFloat, dkLong] then
          begin
            if L[K].Kind = dkLong then Dashes[N] := L[K].Int else Dashes[N] := L[K].Num;
            Inc(N);
          end;
        SetLength(Dashes, N);
      end;
    finally
      Top.Free;
    end;
    Exit;
  end;
end;
(* ---- end vecshape ---- *)

end.
