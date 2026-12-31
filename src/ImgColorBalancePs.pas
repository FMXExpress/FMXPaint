unit ImgColorBalancePs;

(*
  FMXPaint - Photoshop's Color Balance adjustment as one Levels record per
  channel (comp12).

  The model is the MIT-licensed Patchy editor's (docs/adjustments-
  calibration.md, "Color Balance"; color_balance_channel_levels /
  color_balance_transfer), which its authors fitted on a Photoshop 2026
  probe of 783,360 values and report exact on all but 49 (off by one).
  Copyright (c) the Patchy authors, MIT licence. S, M, H are the shadows,
  midtones and highlights triples (cyan-red, magenta-green, yellow-blue):

  - Preserve Luminosity off, channel c: input black max(0, -S[c]), input
    white 255 - max(0, H[c]), exponent e = M[c] + S[c] div 2 + H[c] div 2;
  - on: input black max(S) - S[c], input white 255 - (H[c] - min(H)),
    e = M[c] - (max(M) + min(M)) div 2 (divisions truncated toward 0);
  - gamma = 2^(e / 100) rounded to two decimals, through Photoshop's
    Levels gamma (a cubic toe near black for gammas above 1);
  - at 8 bits the black / white point stage rounds to a whole level before
    the gamma, and the output rounds half up.
  A channel's output depends only on its own input, so it is a table.

  FMXPaint's earlier Color Balance (a weighted shift per tone and a
  luminance restore) was 4 to 10 levels off fill_adjustments.psd.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

type
  TCbBalance = array[0..2, 0..2] of Integer; (* [shadows, midtones, highlights][R, G, B] *)
  TCbRecord = record
    Black, White, Expo: Integer;
  end;

procedure CbChannelRecord(const B: TCbBalance; Preserve: Boolean; C: Integer; out Rec: TCbRecord);
(* V 0..255 (unrounded at 16 bits); BytePoints: the 8-bit rounding *)
function CbTransfer(V: Double; const Rec: TCbRecord; BytePoints: Boolean): Double;
(* Photoshop's Levels gamma on 0..1 *)
function PsLevelsGamma(N, Gamma: Double): Double;

implementation

uses
  Math;

function PsLevelsGamma(N, Gamma: Double): Double;
var
  Ig, TE, EV, ES, SS, U, U2, U3: Double;
begin
  if N <= 0 then
  begin
    Result := 0;
    Exit;
  end;
  if Gamma <= 1 then
  begin
    Result := Power(N, 1 / Gamma);
    Exit;
  end;
  Ig := 1 / Gamma;
  TE := Power(2, -Gamma - 1 / (Gamma - 1));
  if N >= TE then
  begin
    Result := Power(N, Ig);
    Exit;
  end;
  EV := Power(TE, Ig);
  ES := Ig * EV / TE;
  SS := Power(2, Gamma);
  U := N / TE;
  U2 := U * U;
  U3 := U2 * U;
  Result := (U3 - 2 * U2 + U) * TE * SS + (3 * U2 - 2 * U3) * EV + (U3 - U2) * TE * ES;
end;

function Clamp100(V: Integer): Integer;
begin
  Result := EnsureRange(V, -100, 100);
end;

procedure CbChannelRecord(const B: TCbBalance; Preserve: Boolean; C: Integer; out Rec: TCbRecord);
var
  S, M, H: array[0..2] of Integer;
  I: Integer;
begin
  for I := 0 to 2 do
  begin
    S[I] := Clamp100(B[0, I]);
    M[I] := Clamp100(B[1, I]);
    H[I] := Clamp100(B[2, I]);
  end;
  if Preserve then
  begin
    Rec.Black := Max(S[0], Max(S[1], S[2])) - S[C];
    Rec.White := 255 - (H[C] - Min(H[0], Min(H[1], H[2])));
    Rec.Expo := M[C] - (Max(M[0], Max(M[1], M[2])) + Min(M[0], Min(M[1], M[2]))) div 2;
  end
  else
  begin
    Rec.Black := Max(0, -S[C]);
    Rec.White := 255 - Max(0, H[C]);
    Rec.Expo := M[C] + S[C] div 2 + H[C] div 2;
  end;
  if Rec.White < Rec.Black + 1 then Rec.White := Rec.Black + 1;
end;

function CbTransfer(V: Double; const Rec: TCbRecord; BytePoints: Boolean): Double;
var
  N, G: Double;
begin
  N := EnsureRange((V - Rec.Black) / (Rec.White - Rec.Black), 0, 1);
  if BytePoints and ((Rec.Black <> 0) or (Rec.White <> 255)) then
    N := Floor(N * 255 + 0.5) / 255;
  if Rec.Expo <> 0 then
  begin
    G := Floor(100 * Power(2, Rec.Expo / 100) + 0.5) / 100;
    N := PsLevelsGamma(N, G);
  end;
  Result := N * 255;
end;

end.
