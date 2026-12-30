unit ImgExposure;

(*
  FMXPaint - the Exposure adjustment's formula (adjmore workstream).

  8 and 16-bit documents (gamma-encoded values v 0..1), as before and as
  Photoshop does for them (the image's tone curve approximated by 2.2):
      l   = v ^ 2.2
      out = (max(0, l 2^Exposure + Offset)) ^ (1 / Gamma) ^ (1 / 2.2)

  32-bit documents (Linear = True): Photoshop applies exposure, offset and
  gamma straight to the linear-light floats:
      out = (max(0, v 2^Exposure + Offset)) ^ (1 / Gamma)
  FMXPaint opens a 32-bit file as a 16-bit document holding the linear
  values (ImgPsd), and an Exposure layer read from such a file is set to
  Linear. Values above 1 are clipped when the file is read, so a negative
  exposure cannot bring back highlights that were brighter than white in
  the 32-bit file (Photoshop keeps them).

  Gamma is clamped to 0.01 .. 9.99 as Photoshop does.

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Math;

const
  ExpGammaMin = 0.01;
  ExpGammaMax = 9.99;

(* V 0..1 -> 0..1 *)
function ExposureMap(V, Exposure, Offset, Gamma: Double; Linear: Boolean): Double;

implementation

function ExposureMap(V, Exposure, Offset, Gamma: Double; Linear: Boolean): Double;
var
  M, G, L: Double;
begin
  M := Power(2, EnsureRange(Exposure, -20, 20));
  G := EnsureRange(Gamma, ExpGammaMin, ExpGammaMax);
  if V < 0 then V := 0;
  if Linear then
  begin
    L := V * M + Offset;
    if L <= 0 then Exit(0);
    Result := Power(L, 1 / G);
  end
  else
  begin
    L := Power(V, 2.2) * M + Offset;
    if L <= 0 then Exit(0);
    Result := Power(Power(L, 1 / 2.2), 1 / G);
  end;
  if Result > 1 then Result := 1;
end;

end.
