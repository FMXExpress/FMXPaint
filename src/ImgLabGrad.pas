unit ImgLabGrad;

(*
  FMXPaint - Classic gradients of Lab stops (lab13's ImgLabFill.LabGradientAt,
  moved here in lab14 so that ImgLabFx and ImgLabAdj can use it without
  ImgLabFill's dependencies). The interpolation was fitted in round 13 on
  psd-tools colormodes/4x4_8bit_lab.psd (Photoshop-made); see ImgLabFill's
  header.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math;

type
  TLabVec = array[0..2] of Double;   (* L 0..100, a, b *)
  TLabVecArr = array of TLabVec;
  TLabStop = record
    Loc, Mid: Integer;               (* 0..4096, 0..100 *)
    Lab: TLabVec;
  end;
  TLabStopArr = array of TLabStop;

(* a Classic gradient of Lab stops (sorted by Loc) at Z (0..1); Smooth
   0..100 *)
procedure LabGradientAt(const Stops: TLabStopArr; Smooth, Z: Double; out Lab: TLabVec);

implementation

procedure LabGradientAt(const Stops: TLabStopArr; Smooth, Z: Double; out Lab: TLabVec);
var
  I, N, K, C: Integer;
  U, U2, U3, X0, X1, Len, Kb, M, Ch, M0, M1, Tz: Double;
begin
  N := Length(Stops);
  for C := 0 to 2 do Lab[C] := 0;
  if N = 0 then Exit;
  if (N = 1) or (Z * 4096 <= Stops[0].Loc) then
  begin
    Lab := Stops[0].Lab;
    Exit;
  end;
  if Z * 4096 >= Stops[N - 1].Loc then
  begin
    Lab := Stops[N - 1].Lab;
    Exit;
  end;
  K := 0;
  for I := 0 to N - 2 do
    if Z * 4096 >= Stops[I].Loc then K := I;
  X0 := Stops[K].Loc / 4096;
  X1 := Stops[K + 1].Loc / 4096;
  Len := X1 - X0;
  if Len > 1e-12 then U := (Z - X0) / Len else U := 1;
  U := EnsureRange(U, 0, 1);
  M := Stops[K + 1].Mid;
  if (M <> 50) and (M > 0) and (M < 100) then U := Power(U, Ln(0.5) / Ln(M / 100));
  Kb := EnsureRange(Smooth / 100, 0, 1) / 2;
  U2 := U * U;
  U3 := U2 * U;
  for C := 0 to 2 do
  begin
    Ch := Stops[K + 1].Lab[C] - Stops[K].Lab[C];
    (* the tangent at the segment's start *)
    if (K = 0) or (Stops[K + 1].Loc <= Stops[K - 1].Loc) then M0 := (1 - Kb) * Ch
    else
    begin
      Tz := (Stops[K + 1].Lab[C] - Stops[K - 1].Lab[C]) / ((Stops[K + 1].Loc - Stops[K - 1].Loc) / 4096);
      M0 := (1 - 2 * Kb) * Ch + 2 * Kb * Tz * Len;
    end;
    (* and at its end *)
    if (K + 1 = N - 1) or (Stops[K + 2].Loc <= Stops[K].Loc) then M1 := (1 - Kb) * Ch
    else
    begin
      Tz := (Stops[K + 2].Lab[C] - Stops[K].Lab[C]) / ((Stops[K + 2].Loc - Stops[K].Loc) / 4096);
      M1 := (1 - 2 * Kb) * Ch + 2 * Kb * Tz * Len;
    end;
    Lab[C] := Stops[K].Lab[C] + Ch * (3 * U2 - 2 * U3) + M0 * (U3 - 2 * U2 + U) + M1 * (U3 - U2);
  end;
  Lab[0] := EnsureRange(Lab[0], 0, 100);
  Lab[1] := EnsureRange(Lab[1], -128, 127);
  Lab[2] := EnsureRange(Lab[2], -128, 127);
end;

end.
