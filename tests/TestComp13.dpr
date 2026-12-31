program TestComp13;

(*
  FMXPaint - checks for the comp13 work, at 8 and 16 bits:
  - Classic gradients with more than two stops (ImgComp13.ClassicCrChannel,
    after Patchy's MIT gradient_color): each channel on a Catmull-Rom
    curve through the neighbouring stops, scaled by the smoothness; at 0 %
    the straight blend, and the stops themselves are kept;
  - a Pass Through group whose only effects are a drop shadow is not
    isolated by them: its Multiply layer multiplies what is below the
    group, the shadow goes under the layer and is cut out where the
    group's layers are (Patchy's photoshop-group-fx-passthrough.psd and its
    Photoshop render);
  - a Multiply layer with an outer glow: the glow and the layer each act
    on the backdrop they both met (added up), not the layer over the glow:
    where the opaque layer is, the plain Multiply of the backdrop; where
    it is half transparent, the sum (Patchy's
    photoshop-interior-exterior-blending.psd, "glowMult");
  - an inside stroke at 0 % still cuts the layer out under it (Patchy's
    photoshop-shadow-conceals.psd, whose strokes are at 0 %).
  All fixtures are made here; no external file is read.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayers, ImgHiBit, ImgLayersHi, ImgLayerFx, ImgComp13;

var
  Passed, Failed: Integer;
  Bits: Integer = 8;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL ', Msg);
  end;
end;

function Tag: string;
begin
  Result := Format(' [%d-bit]', [Bits]);
end;

function Near(const P: TPixel; R, G, B, Tol: Integer): Boolean;
begin
  Result := (Abs(P.R - R) <= Tol) and (Abs(P.G - G) <= Tol) and (Abs(P.B - B) <= Tol);
end;

function PxStr(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d)', [P.R, P.G, P.B]);
end;

function NewDoc(const C: TPixel): TImgDocument;
begin
  Result := TImgDocument.Create(60, 40, C);
  Result[0].Raster.Clear(C);
end;

function Box(D: TImgDocument; const Name: string; L, T, W, H: Integer; const C: TPixel): TImgObject;
begin
  Result := TImgObject.Create(Name, W, H);
  Result.Left := L;
  Result.Top := T;
  Result.Raster.Clear(C);
  D.AddObject(Result);
end;

function AddFx(O: TImgObject; K: TFxKind): TLayerEffect;
begin
  Result := EnsureObjFx(O).AddNew(K);
  Result.UseGlobal := False;
end;

function Render(D: TImgDocument; X, Y: Integer): TPixel;
var
  R: TRaster;
begin
  if Bits = 16 then HiSetDocumentDepth(D, 16);
  D.Changed;
  R := TRaster.Create(D.Width, D.Height);
  try
    D.Composite(R, False);
    Result := R[X, Y];
  finally
    R.Free;
  end;
end;

procedure TestClassicCr;
var
  V: Double;
begin
  (* smoothness 0: the straight blend *)
  V := ClassicCrChannel(0, 100, 200, 200, 0.25, 0);
  Check(Abs(V - 125) < 1e-9, Format('classic 0 %%: %.4f, expected 125', [V]));
  (* the stops are kept *)
  V := ClassicCrChannel(0, 100, 200, 200, 0, 1);
  Check(Abs(V - 100) < 1e-9, Format('classic at a stop: %.4f, expected 100', [V]));
  V := ClassicCrChannel(0, 100, 200, 200, 1, 1);
  Check(Abs(V - 200) < 1e-9, Format('classic at the next stop: %.4f, expected 200', [V]));
  (* Catmull-Rom through 0, 100, 200, 200 at t = 0.5: 156.25 *)
  V := ClassicCrChannel(0, 100, 200, 200, 0.5, 1);
  Check(Abs(V - 156.25) < 1e-9, Format('classic 100 %%: %.4f, expected 156.25', [V]));
  (* halfway smoothness: halfway between the two *)
  V := ClassicCrChannel(0, 100, 200, 200, 0.5, 0.5);
  Check(Abs(V - 153.125) < 1e-9, Format('classic 50 %%: %.4f, expected 153.125', [V]));
end;

procedure TestPassOuter;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  P: TPixel;
begin
  D := NewDoc(MakePixel(200, 200, 200));
  try
    O := Box(D, 'Mul', 10, 10, 20, 20, MakePixel(255, 128, 0));
    O.BlendMode := bmMultiply;
    D.ActiveIndex := 1;
    GroupActive(D, 'G');
    D[2].BlendMode := bmPassThrough;
    E := AddFx(D[2], fxDropShadow);
    E.Color := MakePixel(0, 0, 0);
    E.Opacity := 100;
    E.Angle := 180; (* light from the left: the shadow to the right *)
    E.Distance := 5;
    E.Size := 0;
    P := Render(D, 20, 20);
    Check(Near(P, 200, 100, 0, 1), 'pass through group, its Multiply layer over the backdrop: ' +
      PxStr(P) + ', expected (200,100,0)' + Tag);
    P := Render(D, 28, 20);
    Check(Near(P, 200, 100, 0, 1), 'pass through group, the shadow cut out under its layers: ' +
      PxStr(P) + ', expected (200,100,0)' + Tag);
    P := Render(D, 32, 20);
    Check(Near(P, 0, 0, 0, 1), 'pass through group, its shadow beside its layers: ' +
      PxStr(P) + ', expected (0,0,0)' + Tag);
    P := Render(D, 50, 20);
    Check(Near(P, 200, 200, 200, 0), 'pass through group, the backdrop: ' + PxStr(P) + Tag);
  finally
    D.Free;
  end;
end;

procedure TestMultiplyGlow;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  P: TPixel;
begin
  D := NewDoc(MakePixel(200, 200, 200));
  try
    O := Box(D, 'Mul', 20, 10, 20, 20, MakePixel(128, 64, 255));
    O.BlendMode := bmMultiply;
    E := AddFx(O, fxOuterGlow);
    E.Color := MakePixel(255, 0, 0);
    E.Mode := bmScreen;
    E.Opacity := 100;
    E.Size := 8;
    P := Render(D, 30, 20);
    Check(Near(P, 100, 50, 200, 1), 'Multiply layer with an outer glow, inside: ' + PxStr(P) + Tag);
    P := Render(D, 18, 20);
    Check((P.R > 220) and (P.G = 200) and (P.B = 200), 'Multiply layer with an outer glow, the glow beside it: ' +
      PxStr(P) + Tag);
  finally
    D.Free;
  end;
end;

(* the same layer half transparent: the glow (full there, cut by half)
   and the layer's Multiply add up against the backdrop:
   200 + (255 - 200) * (1 - a) + (200 * 128 / 255 - 200) * a = 177.4 ...
   (the glow drawn first and the layer over it gives 191) *)
procedure TestMultiplyGlowHalf;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  P: TPixel;
begin
  D := NewDoc(MakePixel(200, 200, 200));
  try
    O := Box(D, 'Mul', 20, 10, 20, 20, MakePixel(128, 64, 255, 128));
    O.BlendMode := bmMultiply;
    E := AddFx(O, fxOuterGlow);
    E.Color := MakePixel(255, 0, 0);
    E.Mode := bmScreen;
    E.Opacity := 100;
    E.Size := 8;
    P := Render(D, 30, 20);
    Check(Near(P, 177, 125, 200, 2), 'half transparent Multiply layer with an outer glow: ' +
      PxStr(P) + ', expected (177,125,200)' + Tag);
  finally
    D.Free;
  end;
end;

procedure TestZeroStroke;
var
  D: TImgDocument;
  O: TImgObject;
  E: TLayerEffect;
  P: TPixel;
begin
  D := NewDoc(MakePixel(255, 255, 255));
  try
    O := Box(D, 'Grey', 10, 10, 30, 20, MakePixel(110, 110, 110));
    E := AddFx(O, fxStroke);
    E.Position := 1;
    E.Size := 5;
    E.Opacity := 0;
    E.Color := MakePixel(255, 0, 0);
    P := Render(D, 12, 20);
    Check(Near(P, 255, 255, 255, 1), 'an inside stroke at 0 % cuts the layer: ' + PxStr(P) + Tag);
    P := Render(D, 25, 20);
    Check(Near(P, 110, 110, 110, 1), 'an inside stroke at 0 %, inside it: ' + PxStr(P) + Tag);
  finally
    D.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  TestClassicCr;
  Bits := 8;
  while Bits <= 16 do
  begin
    TestPassOuter;
    TestMultiplyGlow;
    TestMultiplyGlowHalf;
    TestZeroStroke;
    Inc(Bits, 8);
  end;
  WriteLn(Format('TestComp13: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
