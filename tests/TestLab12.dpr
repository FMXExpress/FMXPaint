program TestLab12;

(*
  FMXPaint - engine tests for Lab pixel storage in the compositors
  (ImgLabStore, ImgLayers / ImgLayersHi Lab paths): a Lab document keeps
  L, a, b between layers, so colours outside sRGB survive the stack; the
  8-bit buffers hold Photoshop's Lab codes; what is not drawn natively in
  Lab (RGB-only adjustments, modes Photoshop does not offer in Lab) gives
  what the RGB storage gave; RGB documents are not touched. Expected values
  come from the Lab formulas and conversions, not from the compositor.

  Optional: LAB12_REF = a Photoshop-made Lab PSD (e.g. Patchy's
  adjustment-records/lab.psd, MIT) prints the composite's distance from the
  file's merged image with and without Lab storage (no check: the file is
  not part of the corpus).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgBlend, ImgLayers, ImgLayersHi, ImgFile,
  ImgAdjust, ImgHiBit, ImgHiPar, ImgPsd, ImgPsdLayers, ImgWorkSpace, ImgLabStore;

var
  Passed, Failed: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
  begin
    Inc(Passed);
    WriteLn('  ok   ', Msg);
  end
  else
  begin
    Inc(Failed);
    WriteLn('  FAIL ', Msg);
  end;
end;

function Px(R, G, B: Integer): TPixel;
begin
  Result := MakePixel(R, G, B, 255);
end;

function Comp(D: TImgDocument): TRaster;
begin
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

(* the composite at 16 bits, rounded to 8 *)
function Comp16(D: TImgDocument): TRaster;
var
  H: TRaster16;
  X, Y: Integer;
  P: PPixel16;
begin
  H := TRaster16.Create(0, 0);
  try
    HiComposite(D, H);
    Result := TRaster.Create(H.Width, H.Height);
    for Y := 0 to H.Height - 1 do
      for X := 0 to H.Width - 1 do
      begin
        P := H.PixelPtr(X, Y);
        Result.PixelPtr(X, Y)^ := MakePixel((P^.R * 255 + 32767) div 65535,
          (P^.G * 255 + 32767) div 65535, (P^.B * 255 + 32767) div 65535,
          (P^.A * 255 + 32767) div 65535);
      end;
  finally
    H.Free;
  end;
end;

function Diff(const P, Q: TPixel): Integer;
begin
  Result := Max(Abs(P.R - Q.R), Max(Abs(P.G - Q.G), Abs(P.B - Q.B)));
end;

function MaxDiff(A, B: TRaster): Integer;
var
  X, Y: Integer;
begin
  Result := 0;
  for Y := 0 to A.Height - 1 do
    for X := 0 to A.Width - 1 do
      Result := Max(Result, Diff(A[X, Y], B[X, Y]));
end;

(* the composite with Lab storage on and off *)
procedure Both(D: TImgDocument; Bits: Integer; out OnR, OffR: TRaster);
begin
  LabStoreOn := True;
  if Bits = 16 then OnR := Comp16(D) else OnR := Comp(D);
  LabStoreOn := False;
  if Bits = 16 then OffR := Comp16(D) else OffR := Comp(D);
  LabStoreOn := True;
end;

function NewLab(W, H: Integer; const Back: TPixel; Bits: Integer): TImgDocument;
begin
  Result := TImgDocument.Create(W, H, Back);
  SetDocWorkSpace(Result, wsLab, nil);
  if Bits = 16 then HiSetDocumentDepth(Result, 16);
end;

function AddLayer(D: TImgDocument; const C: TPixel; Mode: TBlendMode; Opacity: Byte): TImgObject;
begin
  Result := TImgObject.Create('L' + IntToStr(D.Count), D.Width, D.Height);
  Result.Raster.Clear(C);
  Result.BlendMode := Mode;
  Result.Opacity := Opacity;
  D.AddObject(Result);
end;

(* Lab codes of an sRGB colour (Photoshop's 8-bit encoding) *)
procedure Codes(const P: TPixel; out L, A, B: Integer);
var
  LL, AA, BB: Double;
begin
  PsdRgbToLab(P.R / 255, P.G / 255, P.B / 255, LL, AA, BB);
  L := EnsureRange(Round(LL * 2.55), 0, 255);
  A := EnsureRange(Round(AA + 128), 0, 255);
  B := EnsureRange(Round(BB + 128), 0, 255);
end;

function CodesRgb(L, A, B: Integer): TPixel;
var
  R, G, Bl: Double;
begin
  PsdLabToRgb(L / 2.55, A - 128, B - 128, R, G, Bl);
  Result := Px(Round(EnsureRange(R, 0, 1) * 255), Round(EnsureRange(G, 0, 1) * 255),
    Round(EnsureRange(Bl, 0, 1) * 255));
end;

(* ---------- out-of-gamut colours survive ---------- *)

procedure TestInvertTwice(Bits: Integer);
var
  D: TImgDocument;
  OnR, OffR: TRaster;
  Blue: TPixel;
  E1, E0: Integer;
begin
  (* Invert in Lab turns sRGB blue into an L 68, a -80, b +107 green far
     outside sRGB; a second Invert gives the blue back, if nothing clipped
     it in between *)
  Blue := Px(0, 0, 255);
  D := NewLab(8, 8, Blue, Bits);
  try
    AddAdjustmentLayer(D, AdjustDefaults(akInvert));
    AddAdjustmentLayer(D, AdjustDefaults(akInvert));
    Both(D, Bits, OnR, OffR);
    try
      E1 := Diff(OnR[3, 3], Blue);
      E0 := Diff(OffR[3, 3], Blue);
      Check(E1 <= 1, Format('%d-bit: Invert twice gives sRGB blue back (off by %d)', [Bits, E1]));
      Check(E0 >= 20, Format('%d-bit: ... where the RGB storage clipped the inverted colour (off by %d)', [Bits, E0]));
    finally
      OnR.Free;
      OffR.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestMixOutOfGamut(Bits: Integer);
var
  D: TImgDocument;
  OnR, OffR: TRaster;
  L, A, B, GL, GA, GB, E1, E0: Integer;
  Want: TPixel;
  L1, A1, B1, L2, A2, B2, R1, G1, Bl1: Double;
begin
  (* the inverted blue mixed 50 % with grey: the mix of the two Lab colours *)
  D := NewLab(8, 8, Px(0, 0, 255), Bits);
  try
    AddAdjustmentLayer(D, AdjustDefaults(akInvert));
    AddLayer(D, Px(128, 128, 128), bmNormal, 128);
    Codes(Px(0, 0, 255), L, A, B);
    L := 255 - L;
    A := 255 - A;
    B := 255 - B;
    Codes(Px(128, 128, 128), GL, GA, GB);
    Want := CodesRgb(Round((L * 127 + GL * 128) / 255), Round((A * 127 + GA * 128) / 255),
      Round((B * 127 + GB * 128) / 255));
    if Bits = 16 then
    begin
      (* 16 bits: no codes; Invert is 1 - v on ImgWorkSpace's encoding *)
      PsdRgbToLab(0, 0, 1, L1, A1, B1);
      PsdRgbToLab(128 / 255, 128 / 255, 128 / 255, L2, A2, B2);
      PsdLabToRgb(((100 - L1) * 127 + L2 * 128) / 255, (-A1 * 127 + A2 * 128) / 255,
        (-B1 * 127 + B2 * 128) / 255, R1, G1, Bl1);
      Want := Px(Round(EnsureRange(R1, 0, 1) * 255), Round(EnsureRange(G1, 0, 1) * 255),
        Round(EnsureRange(Bl1, 0, 1) * 255));
    end;
    Both(D, Bits, OnR, OffR);
    try
      E1 := Diff(OnR[2, 2], Want);
      E0 := Diff(OffR[2, 2], Want);
      Check(E1 <= 2, Format('%d-bit: an out-of-gamut colour mixed 50 %% with grey in Lab (off by %d)', [Bits, E1]));
      Check(E0 > E1, Format('%d-bit: ... the RGB storage was further off (%d)', [Bits, E0]));
    finally
      OnR.Free;
      OffR.Free;
    end;
  finally
    D.Free;
  end;
end;

(* ---------- 8-bit codes ---------- *)

procedure TestCodes;
var
  D: TImgDocument;
  R: TRaster;
  L, A, B, Sa, Want, I, N, Bad, MaxE, E: Integer;
  P: TPixel;
begin
  (* Screen over white: L 100; a and b as Overlay on the codes, where 128
     (a = 0) is in the upper half (screen); Photoshop's own Lab file
     (Patchy group-records/lab.psd) gives a = 64 for its (0, 200, 43) *)
  D := NewLab(4, 4, Px(255, 255, 255), 8);
  try
    AddLayer(D, Px(0, 200, 43), bmScreen, 255);
    R := RenderRangeLab(D, 0, D.Count - 1, 0, IntRect(0, 0, 4, 4));
    try
      Codes(Px(0, 200, 43), L, Sa, B);
      Want := Round(255 - 2 * (255 - 128) * (255 - Sa) / 255);
      Check(R <> nil, 'RenderRangeLab gives the Lab codes of a Lab document');
      if R <> nil then
        Check((R[1, 1].R = 255) and (Abs(R[1, 1].G - Want) <= 0),
          Format('Screen on white: L 255, a %d (want %d, the code of the layer %d)', [R[1, 1].G, Want, Sa]));
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
  D := TImgDocument.Create(4, 4, Px(1, 2, 3));
  try
    Check(RenderRangeLab(D, 0, 0, 0, IntRect(0, 0, 4, 4)) = nil, 'RenderRangeLab: nil for an RGB document');
  finally
    D.Free;
  end;
  (* an opaque layer's sRGB colour comes back through the codes *)
  N := 0;
  Bad := 0;
  MaxE := 0;
  D := NewLab(16, 16, Px(0, 0, 0), 8);
  try
    for I := 0 to 255 do
      D[0].Raster.PixelPtr(I mod 16, I div 16)^ := Px((I * 37) mod 256, (I * 101 + 17) mod 256, (I * 59 + 90) mod 256);
    R := Comp(D);
    try
      for I := 0 to 255 do
      begin
        P := D[0].Raster[I mod 16, I div 16];
        E := Diff(P, R[I mod 16, I div 16]);
        Inc(N);
        if E > 0 then Inc(Bad);
        MaxE := Max(MaxE, E);
      end;
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
  Check(MaxE <= 3, Format('an opaque layer''s colours through 8-bit Lab codes: %d of %d changed, max %d levels', [Bad, N, MaxE]));
  Codes(Px(120, 140, 90), L, A, B);
  P := CodesRgb(L, A, B);
  Check(Diff(P, Px(120, 140, 90)) <= 1, 'the codes and their RGB agree with ImgPsdLayers'' Lab conversion');
end;

(* ---------- what the RGB storage did in gamut ---------- *)

procedure TestSameInGamut(Bits: Integer);
var
  D: TImgDocument;
  OnR, OffR: TRaster;
  P: TAdjustParams;
  O: TImgObject;
  E: Integer;
begin
  (* in-gamut stacks: Lab storage gives what the RGB storage gave, within
     the 8-bit codes' rounding *)
  D := NewLab(8, 8, Px(180, 140, 110), Bits);
  try
    AddLayer(D, Px(90, 120, 160), bmMultiply, 200);
    AddLayer(D, Px(200, 190, 60), bmOverlay, 128);
    AddLayer(D, Px(60, 80, 70), bmDarken, 150); (* not offered in Lab: RGB *)
    Both(D, Bits, OnR, OffR);
    E := MaxDiff(OnR, OffR);
    Check(E <= 3, Format('%d-bit: Multiply, Overlay and Darken (RGB) as with RGB storage (off by %d)', [Bits, E]));
    OnR.Free;
    OffR.Free;
    (* an RGB-only adjustment (Hue/Saturation) is drawn on an RGB copy *)
    P := AdjustDefaults(akHueSat);
    P.Saturation := 30;
    P.Hue := 20;
    AddAdjustmentLayer(D, P);
    Both(D, Bits, OnR, OffR);
    E := MaxDiff(OnR, OffR);
    Check(E <= 3, Format('%d-bit: an RGB adjustment over them as with RGB storage (off by %d)', [Bits, E]));
    OnR.Free;
    OffR.Free;
    (* a Pass Through group at 60 % with a clipped layer inside *)
    O := AddLayer(D, Px(30, 160, 90), bmScreen, 255);
    O.Raster.SetSize(4, 4);
    O.Raster.Clear(Px(30, 160, 90));
    O.Left := 2;
    O.Top := 2;
    O := AddLayer(D, Px(220, 40, 40), bmNormal, 255);
    O.Clipped := True;
    GroupRange(D, D.Count - 2, D.Count - 1, 'G');
    D[D.Count - 1].BlendMode := bmPassThrough;
    D[D.Count - 1].Opacity := 153;
    Both(D, Bits, OnR, OffR);
    E := MaxDiff(OnR, OffR);
    Check(E <= 3, Format('%d-bit: a Pass Through group with a clipping group (off by %d)', [Bits, E]));
    Check(Diff(OnR[0, 0], OnR[3, 3]) > 10, Format('%d-bit: ... which draws where its layer is', [Bits]));
    OnR.Free;
    OffR.Free;
    D[D.Count - 1].BlendMode := bmNormal;
    Both(D, Bits, OnR, OffR);
    E := MaxDiff(OnR, OffR);
    Check(E <= 3, Format('%d-bit: the same group isolated (off by %d)', [Bits, E]));
    OnR.Free;
    OffR.Free;
  finally
    D.Free;
  end;
end;

procedure TestRgbUntouched;
var
  D: TImgDocument;
  OnR, OffR: TRaster;
begin
  D := TImgDocument.Create(8, 8, Px(0, 0, 255));
  try
    AddAdjustmentLayer(D, AdjustDefaults(akInvert));
    AddLayer(D, Px(100, 50, 20), bmMultiply, 128);
    Check(not LabStoreFor(D), 'an RGB document does not composite in Lab');
    Both(D, 8, OnR, OffR);
    Check(MaxDiff(OnR, OffR) = 0, 'an RGB document: the same pixels');
    OnR.Free;
    OffR.Free;
    SetDocWorkSpace(D, wsCmyk, nil);
    Check(not LabStoreFor(D), 'a CMYK working space does not composite in Lab');
  finally
    D.Free;
  end;
end;

(* ---------- bands ---------- *)

procedure TestBands(Bits: Integer);
var
  D: TImgDocument;
  A, B: TRaster;
  O: TImgObject;
  X, Y, E: Integer;
  T0, T1: Int64;
begin
  (* the composite in row bands on several threads equals one band *)
  D := NewLab(320, 240, Px(0, 0, 255), Bits);
  try
    O := AddLayer(D, Px(0, 0, 0), bmNormal, 255);
    for Y := 0 to 239 do
      for X := 0 to 319 do
        O.Raster.PixelPtr(X, Y)^ := MakePixel(X * 255 div 319, Y * 255 div 239, 128, (X + Y) mod 256);
    AddAdjustmentLayer(D, AdjustDefaults(akInvert));
    AddLayer(D, Px(250, 200, 30), bmSoftLight, 180);
    HiBandMinPixels := 1;
    T0 := GetTickCount64;
    if Bits = 16 then A := Comp16(D) else A := Comp(D);
    T1 := GetTickCount64;
    HiBandMinPixels := MaxInt;
    if Bits = 16 then B := Comp16(D) else B := Comp(D);
    HiBandMinPixels := 65536;
    E := MaxDiff(A, B);
    Check(E = 0, Format('%d-bit: bands on several threads = one band (off by %d; %d ms)', [Bits, E, T1 - T0]));
    A.Free;
    B.Free;
  finally
    D.Free;
  end;
end;

procedure TestRef;
var
  F: string;
  Pv, D: TImgDocument;
  RP, R: TRaster;
  X, Y, I, MaxD: Integer;
  Sum: Double;
begin
  F := GetEnvironmentVariable('LAB12_REF');
  if (F = '') or not FileExists(F) then Exit;
  WriteLn('reference ', F);
  LabStoreOn := False;
  PsdForcePreview := True;
  Pv := LoadImageFile(F);
  PsdForcePreview := False;
  RP := Comp(Pv);
  D := LoadImageFile(F);
  for I := 0 to 1 do
  begin
    LabStoreOn := I = 0;
    R := Comp(D);
    Sum := 0;
    MaxD := 0;
    for Y := 0 to R.Height - 1 do
      for X := 0 to R.Width - 1 do
      begin
        Sum := Sum + Abs(R[X, Y].R - RP[X, Y].R) + Abs(R[X, Y].G - RP[X, Y].G) + Abs(R[X, Y].B - RP[X, Y].B);
        MaxD := Max(MaxD, Diff(R[X, Y], RP[X, Y]));
      end;
    WriteLn(Format('       Lab storage %s: mean %.2f max %d', [BoolToStr(LabStoreOn, 'on', 'off'), Sum / (3 * R.Width * R.Height), MaxD]));
    R.Free;
  end;
  LabStoreOn := True;
  RP.Free;
  Pv.Free;
  D.Free;
end;

var
  B: Integer;
begin
  Passed := 0;
  Failed := 0;
  try
    WriteLn('8-bit codes');
    TestCodes;
    for B := 0 to 1 do
    begin
      WriteLn(IntToStr(8 + 8 * B), ' bits');
      TestInvertTwice(8 + 8 * B);
      TestMixOutOfGamut(8 + 8 * B);
      TestSameInGamut(8 + 8 * B);
      TestBands(8 + 8 * B);
    end;
    WriteLn('RGB and CMYK');
    TestRgbUntouched;
    TestRef;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL exception: ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestLab12: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
