unit ImgGradMapFx;

(*
  FMXPaint - draws the Gradient Map adjustment's solid gradients with the
  gradient engine of the layer effects (ImgLayerFx.FxGradientTable:
  Classic, Linear, Perceptual and Smooth as derived from Photoshop's
  gradient overlays), by setting ImgGradMap.GmTableHook at start-up (a
  hook, so that ImgAdjust does not depend on ImgLayerFx and the start-up
  order of the units stays as it was).

  Pure Object Pascal: compiles with Free Pascal (Delphi mode) and Delphi.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$R-}{$Q-}

interface

uses
  SysUtils, Classes, Math, ImgCore, ImgGradMap, ImgLayerFx;

(* X as ImgLayerFx's gradient (smoothness in %) *)
function GmToFxGradient(const X: TGradMapX): TFxGradient;
procedure GmFxTable(const X: TGradMapX; N: Integer; out T: TGmTable);

implementation

function GmToFxGradient(const X: TGradMapX): TFxGradient;
var
  I: Integer;
begin
  Result := FxGradientDefault(clBlackPx, clWhitePx);
  Result.Name := GmName(X);
  Result.Smooth := EnsureRange(X.Smooth, 0, 4096) / 4096 * 100;
  Result.Noise := False;
  SetLength(Result.Stops, Length(X.Stops));
  for I := 0 to High(X.Stops) do
  begin
    Result.Stops[I].Loc := X.Stops[I].Loc;
    Result.Stops[I].Mid := X.Stops[I].Mid;
    Result.Stops[I].Color := X.Stops[I].Color;
  end;
  SetLength(Result.Alphas, Length(X.Alphas));
  for I := 0 to High(X.Alphas) do
  begin
    Result.Alphas[I].Loc := X.Alphas[I].Loc;
    Result.Alphas[I].Mid := X.Alphas[I].Mid;
    Result.Alphas[I].Opacity := X.Alphas[I].Opacity / 255 * 100;
  end;
end;

procedure GmFxTable(const X: TGradMapX; N: Integer; out T: TGmTable);
var
  G: TGradMapX;
  F: TFxSingleArray;
  I: Integer;
begin
  G := GmCopy(X);
  GmNormalize(G);
  FxGradientTable(GmToFxGradient(G), G.Method, N, F);
  SetLength(T, (N + 1) * 3);
  for I := 0 to N do
  begin
    T[I * 3] := F[I * 4];
    T[I * 3 + 1] := F[I * 4 + 1];
    T[I * 3 + 2] := F[I * 4 + 2];
  end;
end;

initialization
  GmTableHook := GmFxTable;

end.
