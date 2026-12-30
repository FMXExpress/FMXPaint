unit FxCodecsReg;

(*
  Design-time registration: puts TFxPsdDocument on the "FMXPaint" page of
  the tool palette. Part of the design-time package FxCodecsDsgn only.
  Licence: MIT.
*)

interface

procedure Register;

implementation

uses
  System.Classes, FxPsd;

procedure Register;
begin
  RegisterComponents('FMXPaint', [TFxPsdDocument]);
end;

end.
