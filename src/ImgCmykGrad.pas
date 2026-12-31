unit ImgCmykGrad;

(*
  FMXPaint - gradients and patterns of a CMYK document on its inks
  (cmyk13), shared by fill layers (ImgCmykFill) and layer effects
  (ImgCmykFx).

  Gradients. How the colours between the stops are mixed depends on the
  gradient's interpolation:
  - Classic ('Gcls') mixes each stored channel on its own (fitted in
    round 12 on Patchy cmyk-render smart-gradient-16): the stops' own
    inks, channel by channel;
  - Stripes ('GIMs') holds each stop's colour up to the next stop: the
    stops' own inks, unchanged;
  - Perceptual ('Perc'), Linear ('Lnr ') and Smooth ('Smoo') mix colours
    as light (OKLab, linear light, an OKLab spline), which needs a colour
    space with light in it; and a noise gradient picks its colours in
    RGB, HSB or Lab. These are mixed as in an RGB document (ImgLayerFx's
    tables) and each mixed colour separated through the document's
    profile. At every stop the separation is moved onto the stop's own
    inks, the move spread linearly between the stops (so a stop keeps
    its exact inks, and the black generation does not jump there).
    Evidence: the noise gradients of psd-tools gradients/noise-gradient-
    cmyk (RGB and HSB colour models) hold inks that survive a round trip
    through the profile (max 1 and 3 levels of 255): Photoshop separated
    RGB colours there. Its Lab-model noise does not (K off by 24 levels:
    Photoshop separates Lab directly), and no Photoshop-made CMYK file
    with a Perceptual, Linear or Smooth gradient was found: those follow
    the model above without a reference.
  A gradient mixed in RGB is given to the drawing code as a dense Classic
  gradient (CmykDenseN + 1 stops, no smoothness), whose stops' inks are
  the mixed colours' separations: Classic then mixes the inks linearly
  between neighbouring samples.

  Patterns. A pattern Photoshop saved in a CMYK file is stored in CMYK
  (its 'Patt' record has mode 4, e.g. TwelveMonkeys fruit-cmyk-MeSa's
  "Bubbles"), in the stored values (255 = no ink), as image data is.
  The reader (ImgLayerFxPsd) gives the effect an RGB raster; its inks are
  registered here (CmykPatternRegister), keyed by the RGB pixels, so
  that the drawing code can use the inks themselves. A pattern without
  registered inks (RGB, grey) is separated pixel by pixel through the
  document's profile, which is what Photoshop does when it fills a CMYK
  document with a pattern of another mode (the pattern is converted to
  the document's mode first).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgWorkSpace;

type
  TCmykInk = array[0..3] of Double; (* C, M, Y, K ink 0..1 (1 = full ink) *)
  TCmykInkArr = array of TCmykInk;

const
  CmykDenseN = 256;

(* the gradient's colours are mixed as light / picked in a colour model
   (Perceptual, Linear, Smooth, noise): separated from RGB *)
function CmykGradMixedInRgb(const G: TFxGradient; const Method: string): Boolean;
(* G (Method) as a dense Classic gradient DG and the inks of its stops;
   StopInks: the inks of G's stops (or nil: separations only) *)
procedure CmykDenseGradient(const G: TFxGradient; const Method: string; Ws: TWsBlender;
  const StopInks: TCmykInkArr; out DG: TFxGradient; out Inks: TCmykInkArr);
(* the Stripes ink at Z (0..1): each stop's ink from its location on *)
procedure CmykStripesInkAt(const G: TFxGradient; const Inks: TCmykInkArr; Z: Double; out Ink: TCmykInk);

(* ---- patterns ---- *)
(* the RGB pattern P (as read) has the stored CMYK values Data (W * H * 4,
   C M Y K, 0..255, 255 = no ink) *)
procedure CmykPatternRegister(P: TRaster; const Data: TBytes);
(* the same from the four planes (W * H bytes each) *)
procedure CmykPatternRegisterPlanes(P: TRaster; const C, M, Y, K: TBytes);
(* the stored values (0..1, 1 = no ink) of pattern P's pixels, W * H * 4;
   from the registered inks, else separated through Ws *)
function CmykPatternStored(P: TRaster; Ws: TWsBlender): TFxSingleArray;
(* the pattern has registered inks *)
function CmykPatternHasInks(P: TRaster): Boolean;

(* ---- a frame's stroke (set by ImgFrame): group O's stroke drawn (nil:
   none), its blend mode, and the inks of its colour when it is a CMYK
   colour (HasInk) ---- *)
type
  TCmykFrameStroke = function(Doc: TImgDocument; O: TImgObject; out Mode: TBlendMode;
    out HasInk: Boolean; out Ink: TCmykInk): TImgObject;
var
  CmykFrameStrokeHook: TCmykFrameStroke = nil;

implementation

uses
  ImgIcc, ImgCmyk, ImgNoiseGrad; (* cmyk14: noise gradients separated as Photoshop does *)

{ ---------- gradients ---------- }

(* ---- cmyk14 ---- a noise gradient in a CMYK document. Photoshop picks
   the colours in the gradient's model and converts them to the
   document's inks itself; psd-tools gradients/noise-gradient-cmyk,
   noise-gradient-lab and noise-gradient-rgb (one seed, the three models)
   show how: an RGB or HSB colour is taken in the working RGB space (Adobe
   RGB (1998) there: in the Lab file the RGB-model ramp is Adobe RGB's
   colours, within 2 levels of 255, and in the RGB file, tagged Adobe RGB,
   the Lab-model ramp is the Lab colour in Adobe RGB), and a Lab colour
   as it is; each then goes through the CMYK profile (the file's
   rendering intent and black point compensation, as its layers).
   GAdobeM holds that working space. *)
var
  GLabSrc: TBytes = nil; (* linear ProPhoto RGB: Lab carried into a transform *)
  GLabM: TIccMat3;        (* its XYZ (D50) to linear RGB *)
  GAdobeM: TIccMat3;      (* linear Adobe RGB to XYZ (D50) *)
  GSrgbM: TIccMat3;       (* XYZ (D50) to linear sRGB *)
  GLabLock: TMultiReadExclusiveWriteSynchronizer = nil;

function LabSource: TBytes;
var
  M: TIccMat3;
begin
  GLabLock.BeginWrite;
  try
    if Length(GLabSrc) = 0 then
    begin
      GAdobeM := IccPrimariesToD50(0.64, 0.33, 0.21, 0.71, 0.15, 0.06, 0.3127, 0.3290);
      M := IccPrimariesToD50(0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290);
      IccInvert3(M, GSrgbM);
      M := IccPrimariesToD50(0.7347, 0.2653, 0.1596, 0.8404, 0.0366, 0.0001, 0.3457, 0.3585);
      if IccInvert3(M, GLabM) then
        GLabSrc := IccMakeRGBProfile('Lab carrier', 0.7347, 0.2653, 0.1596, 0.8404, 0.0366, 0.0001,
          0.3457, 0.3585, IccCurveIdentity);
    end;
    Result := GLabSrc;
  finally
    GLabLock.EndWrite;
  end;
end;

(* a ramp entry of the RGB / HSB models (CmykNoiseRgb, 0..1) as XYZ (D50) *)
procedure NoiseRgbToXYZ(R, G, B: Double; out XYZ: TIccVec3);
var
  L: array[0..2] of Double;
  C: Integer;
begin
  L[0] := Power(EnsureRange(R, 0, 1), 563 / 256);
  L[1] := Power(EnsureRange(G, 0, 1), 563 / 256);
  L[2] := Power(EnsureRange(B, 0, 1), 563 / 256);
  for C := 0 to 2 do XYZ[C] := GAdobeM[C][0] * L[0] + GAdobeM[C][1] * L[1] + GAdobeM[C][2] * L[2];
end;

function SrgbEnc(V: Double): Double;
begin
  if V <= 0 then Result := 0
  else if V >= 1 then Result := 1
  else if V <= 0.0031308 then Result := 12.92 * V
  else Result := 1.055 * Power(V, 1 / 2.4) - 0.055;
end;

(* the inks (1 = full ink) of the noise gradient G at CmykDenseN + 1
   evenly spaced places. Through the CMYK profile's own B2A table when it
   has one, else (an untagged file: ImgCmyk's default profile, which has
   none) the colour taken to sRGB (clipped) and separated as the
   document's other colours are (Ws). *)
function NoiseInks(const G: TFxGradient; Ws: TWsBlender; out Inks: TCmykInkArr): Boolean;
var
  Prof, Src: TBytes;
  X: TIccTransform;
  NT: TNoiseTable;
  I, E, C: Integer;
  Inp, Outp: TIccChanVec;
  Lab, XYZ: TIccVec3;
  V: TWsVec;
  Lin: array[0..2] of Double;
begin
  Result := False;
  Inks := nil;
  Prof := WsCmykProfile(Ws);
  if (Length(Prof) = 0) or (Length(LabSource) = 0) then Exit;
  if G.NModel = NoiseModelLab then
    NoiseGradientModelTable(G.NSeed, G.NRough, G.NModel, G.NRestrict, G.NTransp, G.NMin, G.NMax, NT)
  else
    NoiseGradientTable(G.NSeed, G.NRough, G.NModel, G.NRestrict, G.NTransp, G.NMin, G.NMax, NT);
  (* the colour as XYZ (D50) carried in linear ProPhoto RGB *)
  Src := LabSource;
  X := IccCachedTransform(Src, Prof, CmykIntent, CmykBPC);
  if (X <> nil) and (X.OutputChannels <> 4) then X := nil;
  for I := 0 to High(Inp) do Inp[I] := 0;
  SetLength(Inks, CmykDenseN + 1);
  for I := 0 to CmykDenseN do
  begin
    E := (I * (NoiseEntries - 1)) div CmykDenseN;
    if G.NModel = NoiseModelLab then
    begin
      Lab[0] := NT[E * 4] * 100;
      Lab[1] := NT[E * 4 + 1] * 255 - 128;
      Lab[2] := NT[E * 4 + 2] * 255 - 128;
      IccLabToXYZ(Lab, XYZ);
    end
    else
      NoiseRgbToXYZ(NT[E * 4], NT[E * 4 + 1], NT[E * 4 + 2], XYZ);
    if X <> nil then
    begin
      for C := 0 to 2 do
        Inp[C] := Max(0, GLabM[C][0] * XYZ[0] + GLabM[C][1] * XYZ[1] + GLabM[C][2] * XYZ[2]);
      X.EvalFloat(Inp, Outp);
      for C := 0 to 3 do Inks[I][C] := EnsureRange(Outp[C], 0, 1);
    end
    else
    begin
      for C := 0 to 2 do
        Lin[C] := GSrgbM[C][0] * XYZ[0] + GSrgbM[C][1] * XYZ[1] + GSrgbM[C][2] * XYZ[2];
      Ws.ToSpace(SrgbEnc(Lin[0]), SrgbEnc(Lin[1]), SrgbEnc(Lin[2]), V);
      for C := 0 to 3 do Inks[I][C] := 1 - EnsureRange(V[C], 0, 1);
    end;
  end;
  Result := True;
end;
(* ---- end cmyk14 ---- *)

function CmykGradMixedInRgb(const G: TFxGradient; const Method: string): Boolean;
begin
  Result := G.Noise or (Method = 'Perc') or (Method = 'Lnr ') or (Method = 'Smoo');
end;

procedure CmykDenseGradient(const G: TFxGradient; const Method: string; Ws: TWsBlender;
  const StopInks: TCmykInkArr; out DG: TFxGradient; out Inks: TCmykInkArr);
var
  T: TFxSingleArray;
  I, K, C, NS: Integer;
  V: TWsVec;
  Corr: TCmykInkArr;
  Zs: array of Double;
  Z, U: Double;
  D: TCmykInk;
begin
  FxGradientTable(G, Method, CmykDenseN, T);
  if not (G.Noise and NoiseInks(G, Ws, Inks)) then (* cmyk14 *)
  begin
  SetLength(Inks, CmykDenseN + 1);
  for I := 0 to CmykDenseN do
  begin
    Ws.ToSpace(T[I * 4], T[I * 4 + 1], T[I * 4 + 2], V);
    for C := 0 to 3 do Inks[I][C] := 1 - EnsureRange(V[C], 0, 1);
  end;
  end; (* cmyk14 *)
  (* the stops' own inks: the separation moved onto them *)
  NS := Length(G.Stops);
  if (not G.Noise) and (NS > 0) and (Length(StopInks) = NS) then
  begin
    SetLength(Corr, NS);
    SetLength(Zs, NS);
    for K := 0 to NS - 1 do
    begin
      Zs[K] := EnsureRange(G.Stops[K].Loc / 4096, 0, 1);
      (* the separation of the stop's colour where it stands *)
      Ws.ToSpace(G.Stops[K].Color.R / 255, G.Stops[K].Color.G / 255, G.Stops[K].Color.B / 255, V);
      for C := 0 to 3 do Corr[K][C] := StopInks[K][C] - (1 - EnsureRange(V[C], 0, 1));
    end;
    for I := 0 to CmykDenseN do
    begin
      Z := I / CmykDenseN;
      if Z <= Zs[0] then D := Corr[0]
      else if Z >= Zs[NS - 1] then D := Corr[NS - 1]
      else
      begin
        K := 0;
        while (K < NS - 2) and (Z >= Zs[K + 1]) do Inc(K);
        if Zs[K + 1] - Zs[K] > 1e-12 then U := (Z - Zs[K]) / (Zs[K + 1] - Zs[K]) else U := 1;
        for C := 0 to 3 do D[C] := Corr[K][C] + U * (Corr[K + 1][C] - Corr[K][C]);
      end;
      for C := 0 to 3 do Inks[I][C] := EnsureRange(Inks[I][C] + D[C], 0, 1);
    end;
  end;
  DG.Name := G.Name;
  DG.Smooth := 0;
  DG.Noise := False;
  SetLength(DG.Stops, CmykDenseN + 1);
  SetLength(DG.Alphas, CmykDenseN + 1);
  for I := 0 to CmykDenseN do
  begin
    DG.Stops[I].Loc := Round(I * 4096 / CmykDenseN);
    DG.Stops[I].Mid := 50;
    DG.Stops[I].Color := MakePixel(EnsureRange(Round(T[I * 4] * 255), 0, 255),
      EnsureRange(Round(T[I * 4 + 1] * 255), 0, 255), EnsureRange(Round(T[I * 4 + 2] * 255), 0, 255));
    DG.Alphas[I].Loc := DG.Stops[I].Loc;
    DG.Alphas[I].Mid := 50;
    DG.Alphas[I].Opacity := EnsureRange(T[I * 4 + 3], 0, 1) * 100;
  end;
end;

procedure CmykStripesInkAt(const G: TFxGradient; const Inks: TCmykInkArr; Z: Double; out Ink: TCmykInk);
var
  I, N, K, C: Integer;
begin
  N := Min(Length(G.Stops), Length(Inks));
  for C := 0 to 3 do Ink[C] := 0;
  if N = 0 then Exit;
  (* the pixel at a stop's location already has its colour *)
  K := 0;
  for I := 0 to N - 1 do
    if Z * 4096 >= G.Stops[I].Loc - 1e-6 then K := I;
  Ink := Inks[K];
end;

{ ---------- patterns ---------- }

type
  TPatInks = class
  public
    W, H: Integer;
    Sig: UInt64;
    Data: TBytes;
  end;

var
  GPats: TList = nil;
  GPatLock: TMultiReadExclusiveWriteSynchronizer = nil;

function RasterSig(P: TRaster): UInt64;
var
  I: Integer;
  S: UInt64;
  Px: TPixel;
begin
  S := UInt64(1469598103934665603);
  for I := 0 to P.Width * P.Height - 1 do
  begin
    Px := P.Data[I];
    S := (S xor Px.B) * UInt64(1099511628211);
    S := (S xor Px.G) * UInt64(1099511628211);
    S := (S xor Px.R) * UInt64(1099511628211);
    S := (S xor Px.A) * UInt64(1099511628211);
  end;
  Result := S xor (UInt64(P.Width) shl 32) xor UInt64(P.Height);
end;

function FindPat(P: TRaster): TPatInks;
var
  I: Integer;
  S: UInt64;
  Q: TPatInks;
begin
  Result := nil;
  if (P = nil) or (GPats = nil) or (P.Width * P.Height = 0) then Exit;
  S := RasterSig(P);
  GPatLock.BeginRead;
  try
    for I := 0 to GPats.Count - 1 do
    begin
      Q := TPatInks(GPats[I]);
      if (Q.Sig = S) and (Q.W = P.Width) and (Q.H = P.Height) then
      begin
        Result := Q;
        Exit;
      end;
    end;
  finally
    GPatLock.EndRead;
  end;
end;

procedure CmykPatternRegister(P: TRaster; const Data: TBytes);
var
  Q: TPatInks;
begin
  if (P = nil) or (Length(Data) < P.Width * P.Height * 4) or (P.Width * P.Height = 0) then Exit;
  if FindPat(P) <> nil then Exit;
  Q := TPatInks.Create;
  Q.W := P.Width;
  Q.H := P.Height;
  Q.Sig := RasterSig(P);
  Q.Data := Copy(Data, 0, P.Width * P.Height * 4);
  GPatLock.BeginWrite;
  try
    GPats.Add(Q);
    (* a bounded registry: the oldest go first *)
    while GPats.Count > 256 do
    begin
      TPatInks(GPats[0]).Free;
      GPats.Delete(0);
    end;
  finally
    GPatLock.EndWrite;
  end;
end;

procedure CmykPatternRegisterPlanes(P: TRaster; const C, M, Y, K: TBytes);
var
  D: TBytes;
  I, N: Integer;
begin
  if P = nil then Exit;
  N := P.Width * P.Height;
  if (Length(C) < N) or (Length(M) < N) or (Length(Y) < N) or (Length(K) < N) then Exit;
  SetLength(D, N * 4);
  for I := 0 to N - 1 do
  begin
    D[I * 4] := C[I];
    D[I * 4 + 1] := M[I];
    D[I * 4 + 2] := Y[I];
    D[I * 4 + 3] := K[I];
  end;
  CmykPatternRegister(P, D);
end;

function CmykPatternHasInks(P: TRaster): Boolean;
begin
  Result := FindPat(P) <> nil;
end;

function CmykPatternStored(P: TRaster; Ws: TWsBlender): TFxSingleArray;
var
  I, C, N: Integer;
  Q: TPatInks;
  V: TWsVec;
  Px: TPixel;
begin
  Result := nil;
  if P = nil then Exit;
  N := P.Width * P.Height;
  SetLength(Result, N * 4);
  Q := FindPat(P);
  for I := 0 to N - 1 do
    if Q <> nil then
      for C := 0 to 3 do Result[I * 4 + C] := Q.Data[I * 4 + C] / 255
    else
    begin
      Px := P.Data[I];
      Ws.ToSpace8(Px.R, Px.G, Px.B, V);
      for C := 0 to 3 do Result[I * 4 + C] := EnsureRange(V[C], 0, 1);
    end;
end;

procedure FreePats;
var
  I: Integer;
begin
  if GPats <> nil then
    for I := 0 to GPats.Count - 1 do TPatInks(GPats[I]).Free;
  FreeAndNil(GPats);
  FreeAndNil(GPatLock);
end;

initialization
  GPats := TList.Create;
  GPatLock := TMultiReadExclusiveWriteSynchronizer.Create;
  GLabLock := TMultiReadExclusiveWriteSynchronizer.Create; (* cmyk14 *)

finalization
  FreePats;
  FreeAndNil(GLabLock); (* cmyk14 *)

end.
