unit ImgNoiseGrad;

(*
  FMXPaint - Photoshop's noise gradients (a gradient whose form is
  'ClNs': Roughness, Color Model, Restrict Colors, Add Transparency, the
  channel ranges and the random seed).

  The generator follows the one decoded clean-room from Photoshop's own
  renders by PhotoSplice (github.com/eolix/PhotoSplice,
  crates/io/src/noise_gradient.rs, dual MIT / Apache-2.0 licensed;
  adapted here under the MIT licence, with thanks). That project reports
  it matches Photoshop's ramps within one 8-bit level, most entries
  exactly, over seeds, roughness, the three models, ranges, Restrict
  Colors and Add Transparency:

  - Draws come from the Park-Miller minimal standard generator
    (x := 16807 x mod (2^31 - 1), started from the seed 'RndS', u = x /
    (2^31 - 1); seed 0 stays 0). Each of 51 terms takes eight draws: the
    amplitudes of the four channels (the model's three, then
    transparency), then their phases.
  - A channel over the ramp's locations p = 0..4096 is
    127.5 + sum_j 127.5 q^j (1 - 2 a_j) sin 2 pi (0.12 1.18^j p / 4096 + ph_j),
    q = (0.2 + 0.7 roughness)^0.15 (roughness = 'Smth' / 4096); 1.18 is
    taken in single precision. The sine is a 4096-step table, its step
    truncated towards the half turn.
  - Restrict Colors pulls a colour farther than 127.5 from mid grey back
    onto that sphere; the channels then clip to 0..255 and are scaled into
    their 'Mnm '..'Mxm ' range (percent).
  - HSB maps the three channels to hue (0..360), saturation, brightness;
    Lab to L 0..100, a and b -128..127. Every entry is held to whole 8-bit
    levels (a value half way between two takes the lower one).

  Checked here against the merged image of the psd-tools corpus file
  effect-stroke-gradient.psd (a noise gradient stroke): see TestPat13.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math;

const
  NoiseEntries = 4097;   (* locations 0..4096 *)
  NoiseModelRGB = 0;
  NoiseModelHSB = 1;
  NoiseModelLab = 2;

type
  TNoiseRange = array[0..3] of Double;   (* 0..1: the model's three channels, then transparency *)
  TNoiseTable = array of Double;          (* NoiseEntries x R G B A, 0..1 *)

(* the ramp: NoiseEntries entries R G B A (0..1, whole 8-bit levels) *)
procedure NoiseGradientTable(Seed: Cardinal; Roughness: Double; Model: Integer;
  Restrict, Transparency: Boolean; const MinC, MaxC: TNoiseRange; out T: TNoiseTable);

(* the model of a PSD 'ClrS' enumeration ('RGBC', 'HSBl' / 'HSBC', 'LbCl') *)
function NoiseModelOf(const ClrS: string): Integer;
function NoiseModelKey(Model: Integer): string;

(* ---- cmyk14 ---- the same ramp in the model's own values before they
   become RGB: R G B = the model's three channels (0..1: RGB; HSB as hue
   / 360, saturation, brightness; Lab as L / 100, (a + 128) / 255,
   (b + 128) / 255), A as NoiseGradientTable. A CMYK document separates
   these itself (ImgCmykGrad) *)
procedure NoiseGradientModelTable(Seed: Cardinal; Roughness: Double; Model: Integer;
  Restrict, Transparency: Boolean; const MinC, MaxC: TNoiseRange; out T: TNoiseTable);
(* ---- end cmyk14 ---- *)

implementation

const
  Terms = 51;
  Modulus = 2147483647;
  Steps = 4096;

function NoiseModelOf(const ClrS: string): Integer;
begin
  if (ClrS = 'HSBl') or (ClrS = 'HSBC') then Result := NoiseModelHSB
  else if ClrS = 'LbCl' then Result := NoiseModelLab
  else Result := NoiseModelRGB;
end;

function NoiseModelKey(Model: Integer): string;
begin
  case Model of
    NoiseModelHSB: Result := 'HSBl';
    NoiseModelLab: Result := 'LbCl';
  else
    Result := 'RGBC';
  end;
end;

function Level(V: Double): Double;
begin
  if IsNan(V) then V := 0;
  V := EnsureRange(V, 0, 1);
  Result := EnsureRange(Ceil(V * 255 - 0.5), 0, 255) / 255;
end;

procedure HsbToRgbN(H, S, V: Double; out R, G, B: Double);
var
  HI: Integer;
  F, P, Q, T: Double;
begin
  H := H / 60;
  H := H - 6 * Floor(H / 6);
  HI := Floor(H);
  if HI > 5 then HI := 5;
  F := H - HI;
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
    begin R := V; G := P; B := Q; end;
  end;
end;

function LinToSrgbN(C: Double): Double;
begin
  if C <= 0.0031308 then Result := 12.92 * C
  else Result := 1.055 * Power(C, 1 / 2.4) - 0.055;
  Result := EnsureRange(Result, 0, 1);
end;

(* CIE Lab (D50, as Photoshop's Lab) to sRGB, Bradford-adapted to D65 *)
procedure LabToRgbN(L, A, Bb: Double; out R, G, B: Double);
var
  FX, FY, FZ, X, Y, Z: Double;
  function FInv(T: Double): Double;
  begin
    if T > 6 / 29 then FInv := T * T * T
    else FInv := 3 * Sqr(6 / 29) * (T - 4 / 29);
  end;
begin
  FY := (L + 16) / 116;
  FX := FY + A / 500;
  FZ := FY - Bb / 200;
  X := 0.96422 * FInv(FX);
  Y := FInv(FY);
  Z := 0.82521 * FInv(FZ);
  (* XYZ (D50) to linear sRGB *)
  R := LinToSrgbN(3.1338561 * X - 1.6168667 * Y - 0.4906146 * Z);
  G := LinToSrgbN(-0.9787684 * X + 1.9161415 * Y + 0.0334540 * Z);
  B := LinToSrgbN(0.0719453 * X - 0.2289914 * Y + 1.4052427 * Z);
end;

procedure NoiseTableCore(Seed: Cardinal; Roughness: Double; Model: Integer;
  Restrict, Transparency: Boolean; const MinC, MaxC: TNoiseRange; Raw: Boolean; out T: TNoiseTable); (* cmyk14: Raw *)
var
  Draws: array[0..Terms * 8 - 1] of Double;
  Sine: array[0..Steps - 1] of Double;
  Freq, Weight: array[0..Terms - 1] of Double;
  X: Int64;
  I, J, C, K: Integer;
  Lac, Falloff, P, F, Turns, Len, Kk, Lo, Hi: Double;
  V: array[0..3] of Double;
  D: array[0..2] of Double;
  R, G, B: Double;
  L32: Single;
begin
  SetLength(T, NoiseEntries * 4);
  X := Int64(Seed) mod Modulus;
  for I := 0 to Terms * 8 - 1 do
  begin
    X := (X * 16807) mod Modulus;
    Draws[I] := X / Modulus;
  end;
  for I := 0 to Steps - 1 do
    Sine[I] := Sin(2 * Pi * ((I - Steps / 2) / Steps + 0.5));
  if IsNan(Roughness) then Roughness := 0.5;
  Roughness := EnsureRange(Roughness, 0, 1);
  Falloff := Power(0.2 + 0.7 * Roughness, 0.15);
  L32 := 1.18;
  Lac := L32;
  for J := 0 to Terms - 1 do
  begin
    Freq[J] := 0.12 * IntPower(Lac, J) / 4096;
    Weight[J] := 127.5 * IntPower(Falloff, J);
  end;
  for I := 0 to NoiseEntries - 1 do
  begin
    P := I;
    for C := 0 to 3 do
    begin
      V[C] := 127.5;
      if (C = 3) and not Transparency then Continue;
      for J := 0 to Terms - 1 do
      begin
        Turns := Freq[J] * P + Draws[8 * J + 4 + C];
        F := Turns - Floor(Turns);
        K := Trunc((F - 0.5) * Steps) + Steps div 2;
        if (K >= 0) and (K < Steps) then
          V[C] := V[C] + Weight[J] * (1 - 2 * Draws[8 * J + C]) * Sine[K];
      end;
    end;
    if Restrict then
    begin
      for C := 0 to 2 do D[C] := V[C] - 127.5;
      Len := Sqrt(D[0] * D[0] + D[1] * D[1] + D[2] * D[2]);
      if Len > 127.5 then
      begin
        Kk := 127.5 / Len;
        for C := 0 to 2 do V[C] := 127.5 + D[C] * Kk;
      end;
    end;
    for C := 0 to 3 do
    begin
      Lo := EnsureRange(MinC[C], 0, 1);
      Hi := Max(EnsureRange(MaxC[C], 0, 1), Lo);
      V[C] := Lo + (Hi - Lo) * EnsureRange(V[C], 0, 255) / 255;
    end;
    (* ---- cmyk14 ---- *)
    if Raw then
    begin
      T[I * 4] := V[0];
      T[I * 4 + 1] := V[1];
      T[I * 4 + 2] := V[2];
      if Transparency then T[I * 4 + 3] := Level(V[3]) else T[I * 4 + 3] := 1;
      Continue;
    end;
    (* ---- end cmyk14 ---- *)
    case Model of
      NoiseModelHSB: HsbToRgbN(V[0] * 360, V[1], V[2], R, G, B);
      NoiseModelLab: LabToRgbN(V[0] * 100, V[1] * 255 - 128, V[2] * 255 - 128, R, G, B);
    else
      begin R := V[0]; G := V[1]; B := V[2]; end;
    end;
    T[I * 4] := Level(R);
    T[I * 4 + 1] := Level(G);
    T[I * 4 + 2] := Level(B);
    if Transparency then T[I * 4 + 3] := Level(V[3]) else T[I * 4 + 3] := 1;
  end;
end;

(* ---- cmyk14 ---- *)
procedure NoiseGradientTable(Seed: Cardinal; Roughness: Double; Model: Integer;
  Restrict, Transparency: Boolean; const MinC, MaxC: TNoiseRange; out T: TNoiseTable);
begin
  NoiseTableCore(Seed, Roughness, Model, Restrict, Transparency, MinC, MaxC, False, T);
end;

procedure NoiseGradientModelTable(Seed: Cardinal; Roughness: Double; Model: Integer;
  Restrict, Transparency: Boolean; const MinC, MaxC: TNoiseRange; out T: TNoiseTable);
begin
  NoiseTableCore(Seed, Roughness, Model, Restrict, Transparency, MinC, MaxC, True, T);
end;
(* ---- end cmyk14 ---- *)

end.
