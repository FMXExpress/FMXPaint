program MakeDemo;

(*
  Builds the layered demo document shown in the README screenshots from the
  PNGs that make_layers.py writes, using only FMXPaint's engine (src/):

    fpc -Mdelphi -O2 -Fu<repo>/src -Fi<repo>/src -FU<tmp> -FE<tmp> MakeDemo.dpr
    <tmp>/MakeDemo <layers dir> <out dir>

  Writes <out>/lake-at-dusk.fxp and <out>/lake-at-dusk.psd:

    Sky
    Sun                    Screen
    Mountains (group)      Far ridge (85 %), Near ridge with a layer mask
    Lake                   layer mask fading into the shore
    Pines                  smart object with a Gaussian Blur smart filter
    Colour grade (group)   Curves and Hue/Saturation adjustment layers
    Title card (group)     Card (drop shadow, stroke, bevel),
                           Star (outer glow, stroke)

  and <out>/blend-modes.psd: twelve discs, one per blend mode, in a group
  over a colour field.

  The structure is built with the same macro commands the app records
  (object.group, object.to-smart, adjust.add, ...); pixels and layer effects
  are set directly.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFile, ImgPng, ImgPsd, ImgPsdLayers,
  ImgLayers, ImgLayersHi, ImgAdjust, ImgAdjustMore, ImgAdjustCmd, ImgHiBit,
  ImgFilters, ImgMacro, ImgSmartObj, ImgLayerFx, ImgLayerFxCmd;

var
  LayerDir, OutDir: string;
  Doc: TImgDocument;

(* runs one macro command: 'id a=1 b="x y"'; Key / Value: one more
   parameter given as raw text (JSON) *)
procedure Run(const Line: string; const Key: string = ''; const Value: string = '');
var
  M: TMacro;
  P: TMacroParams;
  Sp: Integer;
begin
  M := TMacro.Create;
  P := TMacroParams.Create;
  try
    Sp := Pos(' ', Line + ' ');
    P.Decode(Trim(Copy(Line, Sp + 1, MaxInt)));
    if Key <> '' then P.SetStr(Key, Value);
    M.Add(Copy(Line, 1, Sp - 1), P);
    PlayMacro(M, Doc);
  finally
    P.Free;
    M.Free;
  end;
end;

function IndexOfObj(O: TImgObject): Integer;
begin
  Result := Doc.Count - 1;
  while (Result > 0) and (Doc[Result] <> O) do Dec(Result);
end;

(* adds a layer from a PNG above the active object; X, Y = its position *)
function AddLayer(const FileName, AName: string; X, Y: Integer): TImgObject;
var
  R: TRaster;
begin
  R := LoadRasterFromFile(IncludeTrailingPathDelimiter(LayerDir) + FileName);
  Result := TImgObject.Create(AName, 1, 1);
  Result.Raster.Free;
  Result.Raster := R;
  Result.Left := X;
  Result.Top := Y;
  Doc.AddObject(Result);
  Doc.ActiveIndex := IndexOfObj(Result);
end;

(* a vertical ramp mask: 0 above Y0 rising to 255 at Y1 (Y0 < Y1); Invert
   swaps black and white *)
procedure RampMask(O: TImgObject; Y0, Y1: Integer; Invert: Boolean);
var
  V: TBytes;
  X, Y, A: Integer;
  R: TIntRect;
begin
  R := IntRect(0, 0, Doc.Width, Doc.Height);
  SetLength(V, Doc.Width * Doc.Height);
  for Y := 0 to Doc.Height - 1 do
  begin
    A := Round(EnsureRange((Y - Y0) / Max(1, Y1 - Y0), 0, 1) * 255);
    if Invert then A := 255 - A;
    for X := 0 to Doc.Width - 1 do V[Y * Doc.Width + X] := A;
  end;
  O.LayerMask.Free;
  O.LayerMask := MakeLayerMask(V, R, 0);
end;

procedure Build;
var
  O: TImgObject;
  Fx: TLayerFx;
  E: TLayerEffect;
begin
  Doc := TImgDocument.Create(1200, 800, MakePixel(255, 255, 255));
  Doc.FileName := 'lake-at-dusk.fxp';
  Doc[0].Raster.Free;
  Doc[0].Raster := LoadRasterFromFile(IncludeTrailingPathDelimiter(LayerDir) + 'sky.png');
  Doc[0].Name := 'Sky';

  O := AddLayer('sun.png', 'Sun', 0, 0);
  O.BlendMode := bmScreen;

  O := AddLayer('mountains-far.png', 'Far ridge', 0, 0);
  O.Opacity := 217;
  O := AddLayer('mountains-near.png', 'Near ridge', 0, 0);
  RampMask(O, 560, 700, True);      (* fades into the mist at its foot *)
  Run('object.group name=Mountains objects="Far ridge,Near ridge"');

  O := AddLayer('lake.png', 'Lake', 0, 0);
  RampMask(O, 585, 640, False);
  O := AddLayer('pines.png', 'Pines', 0, 0);
  Run('object.to-smart');
  Run('object.smart-filter-add filter="Gaussian Blur" p0=1.5');

  Run('adjust.add kind=curves name="Warm curves"', 'settings',
    '{"kind":"curves","rgb":[[0,0],[64,52],[180,196],[255,255]],' +
    '"red":[[0,0],[128,142],[255,255]]}');
  Run('adjust.add kind=hue-saturation name="Saturation" saturation=12');
  Run('object.group name="Colour grade" objects="Warm curves,Saturation"');

  O := AddLayer('badge.png', 'Card', 70, 60);
  Fx := EnsureObjFx(O);
  E := Fx.AddNew(fxDropShadow);
  E.Opacity := 55; E.Distance := 12; E.Size := 22; E.Color := MakePixel(30, 20, 60);
  E := Fx.AddNew(fxBevel);
  E.Depth := 120; E.Size := 9; E.Soften := 2;
  E := Fx.AddNew(fxStroke);
  E.Size := 4; E.Color := MakePixel(232, 150, 70); E.Position := 1;
  O := AddLayer('star.png', 'Star', 405, 18);
  Fx := EnsureObjFx(O);
  E := Fx.AddNew(fxOuterGlow);
  E.Size := 28; E.Opacity := 80; E.Color := MakePixel(255, 230, 140);
  E := Fx.AddNew(fxStroke);
  E.Size := 3; E.Color := MakePixel(120, 60, 30); E.Position := 0;
  Run('object.group name="Title card" objects="Card,Star"');
  Doc.ActiveIndex := IndexOfObj(O);
end;

(* ---- the blend-modes sheet: 12 discs, one per mode, over a colour field ---- *)

function HueColor(H, V: Double): TPixel;
var
  R, G, B: Double;
begin
  R := EnsureRange(Abs(H * 6 - 3) - 1, 0, 1);
  G := EnsureRange(2 - Abs(H * 6 - 2), 0, 1);
  B := EnsureRange(2 - Abs(H * 6 - 4), 0, 1);
  (* soften towards grey and darken with V *)
  Result := MakePixel(Round((0.35 + 0.65 * R) * V * 255), Round((0.35 + 0.65 * G) * V * 255),
    Round((0.35 + 0.65 * B) * V * 255));
end;

function DiscRaster(Size: Integer): TRaster;
var
  X, Y: Integer;
  D, T, A: Double;
begin
  Result := TRaster.Create(Size, Size);
  for Y := 0 to Size - 1 do
    for X := 0 to Size - 1 do
    begin
      D := Hypot(X + 0.5 - Size / 2, Y + 0.5 - Size / 2);
      A := EnsureRange(Size / 2 - D, 0, 1);
      T := (X + Y) / (2 * Size);
      Result[X, Y] := MakePixel(Round(250 - 200 * T), Round(150 + 20 * T), Round(40 + 180 * T),
        Round(A * 255));
    end;
end;

procedure BuildBlendModes;
const
  Modes: array[0..11] of TBlendMode = (bmMultiply, bmScreen, bmOverlay, bmSoftLight,
    bmHardLight, bmColorDodge, bmColorBurn, bmDifference, bmExclusion, bmHue, bmColor,
    bmLuminosity);
  Names: array[0..11] of string = ('Multiply', 'Screen', 'Overlay', 'Soft Light',
    'Hard Light', 'Colour Dodge', 'Colour Burn', 'Difference', 'Exclusion', 'Hue',
    'Colour', 'Luminosity');
var
  X, Y, I: Integer;
  O: TImgObject;
  List: string;
begin
  Doc := TImgDocument.Create(1200, 800, MakePixel(255, 255, 255));
  Doc.FileName := 'blend-modes.psd';
  for Y := 0 to Doc.Height - 1 do
    for X := 0 to Doc.Width - 1 do
      Doc[0].Raster[X, Y] := HueColor(X / Doc.Width, 1 - 0.6 * Y / Doc.Height);
  Doc[0].Name := 'Colour field';
  List := '';
  for I := 0 to 11 do
  begin
    O := TImgObject.Create(Names[I], 1, 1);
    O.Raster.Free;
    O.Raster := DiscRaster(210);
    O.Left := (I mod 4) * 300 + 45;
    O.Top := (I div 4) * 266 + 28;
    O.BlendMode := Modes[I];
    Doc.AddObject(O);
    Doc.ActiveIndex := IndexOfObj(O);
    if List <> '' then List := List + ',';
    List := List + Names[I];
  end;
  Run('object.group name="Blend modes"', 'objects', List);
end;

begin
  if ParamCount < 2 then
  begin
    WriteLn('usage: MakeDemo <layers dir> <out dir>');
    Halt(2);
  end;
  LayerDir := ParamStr(1);
  OutDir := IncludeTrailingPathDelimiter(ParamStr(2));
  ForceDirectories(OutDir);
  Build;
  try
    SaveImageFile(Doc, OutDir + 'lake-at-dusk.fxp');
    SaveImageFile(Doc, OutDir + 'lake-at-dusk.psd');
    WriteLn('MakeDemo: ', Doc.Count, ' objects written to ', OutDir);
  finally
    Doc.Free;
  end;
  BuildBlendModes;
  try
    SaveImageFile(Doc, OutDir + 'blend-modes.psd');
  finally
    Doc.Free;
  end;
end.
