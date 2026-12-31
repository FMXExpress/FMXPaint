program TestFx16;

(*
  FMXPaint - fx16: the outer half of a smooth pillow emboss, a stroke
  emboss over a centred stroke, and a stroke emboss on the outside
  stroke's own colour (ImgLayerFx, ImgFxBevel), on small synthetic
  documents and planes.

  The rules were fitted on Photoshop-made files (psd-tools'
  layer_params.psd / .psb, MIT; the PhotoCraft corpus bevel-stroke-*
  files, MIT); these checks pin them down without the files:
  - a smooth pillow emboss's outer half (beside the layer) ends half the
    size, not rounded, from the layer: the Chebyshev distance from the
    centre of the nearest covered pixel less its coverage (size 5: the
    third pixel out is clear; size 10: the fifth is still shaded);
  - a stroke emboss over a centred stroke lights the emboss's surface
    (half the size each side): the band's outermost pixels get about
    half the shading of the next ones, where an outside stroke's do not;
  - a stroke emboss shades the outside stroke's own colour, which then
    meets the backdrop by the stroke's coverage: on a half-covered rim
    pixel the highlight keeps the strength it has inside the band.

  Exit code 1 when a check fails.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX}cthreads,{$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgLayerFx, ImgFxBevel, ImgLayers;

var
  NPass, NFail: Integer;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then Inc(NPass)
  else
  begin
    Inc(NFail);
    WriteLn('FAIL: ', Msg);
  end;
end;

{ ---- FxPillowOuterCut on planes ---- }

const
  PW = 30;
  PH = 30;

(* a plane, opaque for x < 10 (column 10 of alpha Edge), every pixel shaded
   1; returns which of the pixels of row 15 beside it keep their shading *)
function CutRow(Edge, Reach: Double; out Kept: Integer): Boolean;
var
  Shape, Hi, Sh: TFxSingleArray;
  X, Y: Integer;
begin
  SetLength(Shape, PW * PH);
  SetLength(Hi, PW * PH);
  SetLength(Sh, PW * PH);
  for Y := 0 to PH - 1 do
    for X := 0 to PW - 1 do
    begin
      if X < 10 then Shape[Y * PW + X] := 1
      else if X = 10 then Shape[Y * PW + X] := Edge
      else Shape[Y * PW + X] := 0;
      Hi[Y * PW + X] := 1;
      Sh[Y * PW + X] := 1;
    end;
  FxPillowOuterCut(Shape, PW, PH, Reach, Hi, Sh);
  Kept := 0;
  Result := True;
  for X := 10 to PW - 1 do
    if Shape[15 * PW + X] <= 0 then
    begin
      if (Hi[15 * PW + X] > 0) <> (Sh[15 * PW + X] > 0) then Result := False;
      if Hi[15 * PW + X] > 0 then Inc(Kept);
    end;
  (* the layer's own pixels are never touched *)
  for X := 0 to 10 do
    if (Shape[15 * PW + X] > 0) and (Hi[15 * PW + X] <> 1) then Result := False;
end;

(* a square 0..9 x 0..9: whether the pixel (X, Y) keeps its shading *)
function CutCorner(X, Y: Integer; Reach: Double): Boolean;
var
  Shape, Hi, Sh: TFxSingleArray;
  I, J: Integer;
begin
  SetLength(Shape, PW * PH);
  SetLength(Hi, PW * PH);
  SetLength(Sh, PW * PH);
  for J := 0 to PH - 1 do
    for I := 0 to PW - 1 do
    begin
      if (I < 10) and (J < 10) then Shape[J * PW + I] := 1 else Shape[J * PW + I] := 0;
      Hi[J * PW + I] := 1;
      Sh[J * PW + I] := 0;
    end;
  FxPillowOuterCut(Shape, PW, PH, Reach, Hi, Sh);
  Result := Hi[Y * PW + X] > 0;
end;

procedure TestPillowCut;
var
  K: Integer;
  Same: Boolean;
begin
  (* a hard edge at x = 10: pixel centres 0.5, 1.5, 2.5 ... out *)
  Same := CutRow(0, 2.5, K);
  Check(Same and (K = 2), Format('size 5 (reach 2.5): two pixels beside a hard edge keep their shading (%d)', [K]));
  Same := CutRow(0, 5, K);
  Check(Same and (K = 5), Format('size 10 (reach 5): five pixels keep their shading (%d)', [K]));
  Same := CutRow(0, 4.5, K);
  Check(Same and (K = 4), Format('size 9 (reach 4.5): four pixels (%d)', [K]));
  (* a column of 30 % at x = 10: the next pixels are 1.2, 2.2, 3.2 out *)
  Same := CutRow(0.3, 2.5, K);
  Check(Same and (K = 2), Format('a 30 %% edge column: 1.2 and 2.2 out kept, 3.2 cleared (%d)', [K]));
  (* a column of 70 %: 0.8, 1.8, 2.8 out *)
  Same := CutRow(0.7, 2.5, K);
  Check(Same and (K = 2), Format('a 70 %% edge column: 0.8 and 1.8 out kept (%d)', [K]));
  (* past a corner the distance is the chessboard's *)
  Check(CutCorner(11, 11, 2.5), 'corner: the pixel diagonally 2 away keeps its shading (chessboard 1.5)');
  Check(not CutCorner(12, 12, 2.5), 'corner: diagonally 3 away is cleared (chessboard 2.5)');
  Check(CutCorner(14, 14, 5), 'corner, reach 5: diagonally 5 away keeps its shading (chessboard 4.5)');
end;

{ ---- rendered documents ---- }

const
  DW = 64;
  DH = 64;

(* a document of colour Bg with an opaque square 20..43 (its right column
   of alpha EdgeA); the layer's effects are left to the caller *)
function SquareDoc(const Bg: TPixel; EdgeA: Byte; out O: TImgObject): TImgDocument;
var
  X, Y: Integer;
begin
  Result := TImgDocument.Create(DW, DH, Bg);
  O := Result.AddObject('s');
  O.Raster.Clear(MakePixel(0, 0, 0, 0));
  for Y := 20 to 43 do
    for X := 20 to 43 do
      if X = 43 then O.Raster[X, Y] := MakePixel(90, 120, 170, EdgeA)
      else O.Raster[X, Y] := MakePixel(90, 120, 170, 255);
end;

function Render(D: TImgDocument): TRaster;
begin
  D.Changed;
  Result := TRaster.Create(D.Width, D.Height);
  D.Composite(Result, False);
end;

function AddBevel(O: TImgObject; Style, Technique: Integer; Size, Angle: Double): TLayerEffect;
begin
  Result := EnsureObjFx(O).AddNew(fxBevel);
  Result.BevelStyle := Style;
  Result.Technique := Technique;
  Result.Size := Size;
  Result.UseGlobal := False;
  Result.Angle := Angle;
end;

function AddStroke(O: TImgObject; Size: Double; Position: Integer; const C: TPixel): TLayerEffect;
begin
  Result := EnsureObjFx(O).AddNew(fxStroke);
  Result.Size := Size;
  Result.Position := Position;
  Result.Color := C;
end;

(* a smooth pillow emboss of Size on a grey backdrop, light from the left:
   how many pixels right of the square (x = 44 ...) on row 32 differ from
   the backdrop *)
function PillowReach(Size: Double): Integer;
var
  D: TImgDocument;
  O: TImgObject;
  R: TRaster;
  X: Integer;
  P: TPixel;
begin
  Result := 0;
  D := SquareDoc(MakePixel(128, 128, 128, 255), 255, O);
  try
    AddBevel(O, 3, 0, Size, 180);
    R := Render(D);
    try
      for X := 44 to DW - 1 do
      begin
        P := R[X, 32];
        if (P.R <> 128) or (P.G <> 128) or (P.B <> 128) then Result := X - 43;
      end;
    finally
      R.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestPillowRender;
begin
  Check(PillowReach(5) = 2, Format('smooth pillow size 5: the outer half shades 2 pixels (%d)', [PillowReach(5)]));
  Check(PillowReach(10) = 5, Format('smooth pillow size 10: the outer half shades 5 pixels (%d)', [PillowReach(10)]));
end;

(* a stroke emboss, Chisel Soft size 8, light from above, over a grey
   stroke of StrokeSize at Position: the shading (the change from the
   unembossed render) of the column x = 30 at rows Y0 and Y1 *)
procedure EmbossBand(StrokeSize: Double; Position, Y0, Y1: Integer; out S0, S1: Double);
var
  D: TImgDocument;
  O: TImgObject;
  A, B: TRaster;
begin
  D := SquareDoc(MakePixel(255, 255, 255, 255), 255, O);
  try
    AddStroke(O, StrokeSize, Position, MakePixel(128, 128, 128));
    A := Render(D);
    AddBevel(O, 4, 2, 8, 90);
    B := Render(D);
    try
      S0 := B[30, Y0].R - A[30, Y0].R;
      S1 := B[30, Y1].R - A[30, Y1].R;
    finally
      A.Free;
      B.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestCentredStrokeEmboss;
var
  S0, S1: Double;
begin
  (* a centred stroke of 10 on the top edge (y = 20): the band is 15..24 *)
  EmbossBand(10, 2, 15, 16, S0, S1);
  Check((S1 > 10) and (S0 > 0.3 * S1) and (S0 < 0.7 * S1),
    Format('centred stroke: the band''s outermost pixel has about half the highlight (%.0f of %.0f)', [S0, S1]));
  EmbossBand(10, 2, 24, 23, S0, S1);
  Check((S1 > 10) and (S0 > 0.3 * S1) and (S0 < 0.7 * S1),
    Format('centred stroke: so has its innermost (%.0f of %.0f)', [S0, S1]));
  (* an outside stroke of 6 (band 14..19): its outermost pixel is lit in full *)
  EmbossBand(6, 0, 14, 15, S0, S1);
  Check((S1 > 10) and (Abs(S0 - S1) <= 2),
    Format('outside stroke: the band''s outermost pixel is lit as the next (%.0f, %.0f)', [S0, S1]));
end;

(* a stroke emboss (Chisel Hard 10, light from the left) over a black
   outside stroke of 3 beside a square whose right column is half
   covered: the highlight's share t = (lit - unlit) / (255 - unlit) on the
   stroke's half-covered rim pixel (x = 46) and inside the band (x = 45) *)
procedure RimHighlight(out TRim, TIn: Double);
var
  D: TImgDocument;
  O: TImgObject;
  A, B: TRaster;
  function T(X: Integer): Double;
  var
    U: Integer;
  begin
    U := A[X, 32].R;
    if U >= 255 then T := 0 else T := (B[X, 32].R - U) / (255 - U);
  end;
begin
  D := SquareDoc(MakePixel(255, 255, 255, 255), 128, O);
  try
    AddStroke(O, 3, 0, MakePixel(0, 0, 0));
    A := Render(D);
    AddBevel(O, 4, 1, 10, 0);
    B := Render(D);
    try
      TRim := T(46);
      TIn := T(45);
    finally
      A.Free;
      B.Free;
    end;
  finally
    D.Free;
  end;
end;

procedure TestStrokeColourShaded;
var
  TRim, TIn: Double;
begin
  RimHighlight(TRim, TIn);
  Check((TIn > 0.1) and (Abs(TRim - TIn) < 0.06),
    Format('stroke emboss: the highlight keeps its strength on the stroke''s rim (rim %.2f, band %.2f)', [TRim, TIn]));
end;

begin
  NPass := 0;
  NFail := 0;
  TestPillowCut;
  TestPillowRender;
  TestCentredStrokeEmboss;
  TestStrokeColourShaded;
  WriteLn(Format('TestFx16: %d passed, %d failed', [NPass, NFail]));
  if NFail > 0 then Halt(1);
end.
