unit ImgLabAdjX;

(*
  FMXPaint - more adjustment layers of a Lab document drawn in Lab
  (lab15), beside ImgWorkSpaceAdj's kernels (Curves, Levels, Invert,
  Posterize, Threshold, Brightness/Contrast, Gradient Map: ImgLabAdj).
  ImgLabStore runs these on whole buffers of Lab values.

  - Photo Filter: Photoshop's filter is defined in CIE XYZ under D50
    (Patchy, MIT, docs/adjustment-kinds.md, fitted on Photoshop 2026 RGB
    files: source * (1 - d + d * filter / white) per XYZ component).
    Photoshop stores the filter colour as Lab ('phfl' version 2, colour
    space 7). In a Lab file the pixel goes to XYZ straight from its L, a,
    b (no sRGB clip), is filtered and comes back to Lab; Preserve
    Luminosity keeps L*. NO PHOTOSHOP REFERENCE: Patchy's
    adjustment-records/lab.psd has a Photo Filter, but hidden, so its
    merged image does not show it; the L* rule is FMXPaint's analogue
    of Photoshop's RGB luma restore.
  - Hue/Saturation, Color Balance, Color Lookup, and the kinds Photoshop
    does not offer in a Lab document (Exposure, Vibrance, Black & White,
    Channel Mixer, Selective Color; a Lab file can still hold them, e.g.
    converted from RGB): these are defined on RGB. Each pixel's L, a, b
    is taken to sRGB (ImgPsdLayers' conversion) and the adjustment's RGB
    kernel runs on that; a pixel whose colour it does not change keeps its
    Lab values exactly, an in-gamut pixel gets the change as a Lab
    difference added to its own L, a, b (no round-trip loss), and a pixel
    outside sRGB takes the adjusted colour's Lab (it was clipped to be
    adjusted). NO PHOTOSHOP REFERENCE: what Photoshop computes for these
    in Lab is not published and no Photoshop-made Lab file showing them
    has been found (Patchy's lab.psd keeps its Hue/Saturation, Color
    Balance and Color Lookup hidden; the last two are identity there).
    Photoshop greys out Exposure (Adobe community, "not available in Lab
    Color mode") and, by Patchy's Photoshop-made Lab fixture (which leaves
    out the Exposure, Vibrance, Black & White, Channel Mixer, Selective
    Color and Clarity layers its RGB twin has), the others; what Photoshop
    shows for such a layer in a Lab file is unknown.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgHiBit, ImgAdjust;

type
  (* ImgWorkSpace's Lab encoding: L / 100, a / 256 + 0.5, b / 256 + 0.5 *)
  TLabXVec = array[0..2] of Double;
  TLabXVecArr = array of TLabXVec;

  TLabAdjXKind = (lxPhoto, lxRgb);

  TLabAdjX = class
  private
    FKind: TLabAdjXKind;
    FParams: TAdjustParams;
    FObj: TAdjustmentObject;     (* lxRgb at 16 bits: the kernel's object *)
    FGain: array[0..2] of Double;
    FPreserve: Boolean;
  public
    destructor Destroy; override;
    (* V (N values): adjusted at full strength, in place; Hi: the buffer is
       16-bit (the RGB kernel works at 16 bits) *)
    procedure Run(var V: TLabXVecArr; N: Integer; Hi: Boolean);
    property Kind: TLabAdjXKind read FKind;
  end;

  TLabRgbKernel16 = procedure(A: TAdjustmentObject; R: TRaster16);

var
  (* ImgLayersHi's 16-bit RGB kernel (set there at start-up) *)
  LabRgbKernel16: TLabRgbKernel16 = nil;
  (* tests: off = these kinds are left to the RGB copy as before *)
  LabAdjXOn: Boolean = True;

(* the kernel of O in a Lab document, or nil *)
function LabAdjXNew(O: TImgObject): TLabAdjX;
(* the kinds drawn here *)
function LabAdjXKind(K: TAdjustKind): Boolean;

(* Photo Filter: the filter's Lab from a 'phfl' block (version 2, colour
   space 7); False when the block does not hold one *)
function LabPhotoFilterLab(const Data: TBytes; out L, A, B: Double): Boolean;

implementation

uses
  ImgPsdLayers, ImgWorkSpaceAdj;

const
  WhiteX = 0.9642;
  WhiteZ = 0.8249;

function LabAdjXKind(K: TAdjustKind): Boolean;
begin
  Result := K in [akPhotoFilter, akHueSat, akColorBalance, akColorLookup, akExposure, akVibrance,
    akBlackWhite, akChannelMixer, akSelectiveColor];
end;

function SignedW(W: Integer): Integer;
begin
  if W >= 32768 then Result := W - 65536 else Result := W;
end;

function LabPhotoFilterLab(const Data: TBytes; out L, A, B: Double): Boolean;
begin
  Result := (Length(Data) >= 10) and (Data[0] = 0) and (Data[1] = 2) and (Data[2] = 0) and (Data[3] = 7);
  if not Result then Exit;
  L := ((Data[4] shl 8) or Data[5]) / 100;
  A := SignedW((Data[6] shl 8) or Data[7]) / 100;
  B := SignedW((Data[8] shl 8) or Data[9]) / 100;
end;

function LabFInv(T: Double): Double;
const
  D = 6 / 29;
begin
  if T > D then Result := T * T * T
  else Result := 3 * D * D * (T - 4 / 29);
end;

function LabF(T: Double): Double;
const
  D = 6 / 29;
begin
  if T > D * D * D then Result := Power(T, 1 / 3)
  else Result := T / (3 * D * D) + 4 / 29;
end;

procedure LabToXyz(L, A, B: Double; out X, Y, Z: Double);
var
  FY: Double;
begin
  FY := (L + 16) / 116;
  X := WhiteX * LabFInv(FY + A / 500);
  Y := LabFInv(FY);
  Z := WhiteZ * LabFInv(FY - B / 200);
end;

procedure XyzToLab(X, Y, Z: Double; out L, A, B: Double);
var
  FX, FY, FZ: Double;
begin
  FX := LabF(Max(X, 0) / WhiteX);
  FY := LabF(Max(Y, 0));
  FZ := LabF(Max(Z, 0) / WhiteZ);
  L := 116 * FY - 16;
  A := 500 * (FX - FY);
  B := 200 * (FY - FZ);
end;

function LabAdjXNew(O: TImgObject): TLabAdjX;
var
  A: TAdjustmentObject;
  P: TAdjustParams;
  Space: Integer;
  Key: string;
  Data: TBytes;
  FL, FA, FB, X, Y, Z, D: Double;
begin
  Result := nil;
  if not LabAdjXOn or not (O is TAdjustmentObject) or (O.BlendMode = bmDissolve) then Exit;
  A := TAdjustmentObject(O);
  P := A.Params;
  if not LabAdjXKind(P.Kind) then Exit;
  Result := TLabAdjX.Create;
  Result.FParams := AdjustParamsCopy(P);
  if P.Kind = akPhotoFilter then
  begin
    Result.FKind := lxPhoto;
    (* the filter's Lab as Photoshop stored it, else its colour's *)
    if not (WsKeptPsdBlock(A, Space, Key, Data) and (Key = 'phfl') and LabPhotoFilterLab(Data, FL, FA, FB)) then
      PsdRgbToLab(P.PhotoColor.R / 255, P.PhotoColor.G / 255, P.PhotoColor.B / 255, FL, FA, FB);
    LabToXyz(EnsureRange(FL, 0, 100), FA, FB, X, Y, Z);
    D := EnsureRange(P.PhotoDensity, 0, 100) / 100;
    Result.FGain[0] := 1 - D + D * X / WhiteX;
    Result.FGain[1] := 1 - D + D * Y;
    Result.FGain[2] := 1 - D + D * Z / WhiteZ;
    Result.FPreserve := P.PhotoPreserveLum;
  end
  else
  begin
    Result.FKind := lxRgb;
    Result.FObj := TAdjustmentObject.CreateAdjust('', 1, 1, P);
  end;
end;

destructor TLabAdjX.Destroy;
begin
  FObj.Free;
  inherited;
end;

procedure TLabAdjX.Run(var V: TLabXVecArr; N: Integer; Hi: Boolean);
var
  I: Integer;
  L, A, B, X, Y, Z, R, G, Bl, L0, A0, B0, L1, A1, B1: Double;
  In_: array of Boolean;
  R8: TRaster;
  R16: TRaster16;
  P: PPixel;
  Q: PPixel16;
  Before8: array of TPixel;
  Before16: array of TPixel16;
  Same: Boolean;
begin
  if N <= 0 then Exit;
  if FKind = lxPhoto then
  begin
    for I := 0 to N - 1 do
    begin
      L := V[I][0] * 100;
      A := (V[I][1] - 0.5) * 256;
      B := (V[I][2] - 0.5) * 256;
      LabToXyz(L, A, B, X, Y, Z);
      XyzToLab(X * FGain[0], Y * FGain[1], Z * FGain[2], L1, A1, B1);
      if FPreserve then L1 := L;
      V[I][0] := EnsureRange(L1, 0, 100) / 100;
      V[I][1] := EnsureRange(A1, -128, 127) / 256 + 0.5;
      V[I][2] := EnsureRange(B1, -128, 127) / 256 + 0.5;
    end;
    Exit;
  end;
  (* lxRgb: the RGB kernel on the pixels' sRGB *)
  SetLength(In_, N);
  R8 := nil;
  R16 := nil;
  P := nil;
  Q := nil;
  try
    if Hi then
    begin
      R16 := TRaster16.Create(N, 1);
      SetLength(Before16, N);
      Q := R16.PixelPtr(0, 0);
    end
    else
    begin
      R8 := TRaster.Create(N, 1);
      SetLength(Before8, N);
      P := R8.PixelPtr(0, 0);
    end;
    for I := 0 to N - 1 do
    begin
      L := V[I][0] * 100;
      A := (V[I][1] - 0.5) * 256;
      B := (V[I][2] - 0.5) * 256;
      PsdLabToRgb(L, A, B, R, G, Bl);
      (* PsdLabToRgb clips to sRGB: in gamut when the colour comes back *)
      PsdRgbToLab(R, G, Bl, L0, A0, B0);
      In_[I] := (Abs(L0 - L) < 0.25) and (Abs(A0 - A) < 0.25) and (Abs(B0 - B) < 0.25);
      if Hi then
      begin
        Q^.R := Round(EnsureRange(R, 0, 1) * 65535);
        Q^.G := Round(EnsureRange(G, 0, 1) * 65535);
        Q^.B := Round(EnsureRange(Bl, 0, 1) * 65535);
        Q^.A := 65535;
        Before16[I] := Q^;
        Inc(Q);
      end
      else
      begin
        P^.R := Round(EnsureRange(R, 0, 1) * 255);
        P^.G := Round(EnsureRange(G, 0, 1) * 255);
        P^.B := Round(EnsureRange(Bl, 0, 1) * 255);
        P^.A := 255;
        Before8[I] := P^;
        Inc(P);
      end;
    end;
    if Hi then
    begin
      if Assigned(LabRgbKernel16) then LabRgbKernel16(FObj, R16)
      else Exit;
      Q := R16.PixelPtr(0, 0);
    end
    else
    begin
      ApplyAdjustParams(R8, FParams);
      P := R8.PixelPtr(0, 0);
    end;
    for I := 0 to N - 1 do
    begin
      if Hi then
      begin
        Same := (Q^.R = Before16[I].R) and (Q^.G = Before16[I].G) and (Q^.B = Before16[I].B);
        if not Same then
        begin
          PsdRgbToLab(Q^.R / 65535, Q^.G / 65535, Q^.B / 65535, L1, A1, B1);
          PsdRgbToLab(Before16[I].R / 65535, Before16[I].G / 65535, Before16[I].B / 65535, L0, A0, B0);
        end;
        Inc(Q);
      end
      else
      begin
        Same := (P^.R = Before8[I].R) and (P^.G = Before8[I].G) and (P^.B = Before8[I].B);
        if not Same then
        begin
          PsdRgbToLab(P^.R / 255, P^.G / 255, P^.B / 255, L1, A1, B1);
          PsdRgbToLab(Before8[I].R / 255, Before8[I].G / 255, Before8[I].B / 255, L0, A0, B0);
        end;
        Inc(P);
      end;
      if Same then Continue;
      if In_[I] then
      begin
        L := V[I][0] * 100 + (L1 - L0);
        A := (V[I][1] - 0.5) * 256 + (A1 - A0);
        B := (V[I][2] - 0.5) * 256 + (B1 - B0);
      end
      else
      begin
        L := L1;
        A := A1;
        B := B1;
      end;
      V[I][0] := EnsureRange(L, 0, 100) / 100;
      V[I][1] := EnsureRange(A, -128, 127) / 256 + 0.5;
      V[I][2] := EnsureRange(B, -128, 127) / 256 + 0.5;
    end;
  finally
    R8.Free;
    R16.Free;
  end;
end;

end.
