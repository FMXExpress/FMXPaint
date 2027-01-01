program TestHiPaint;

(*
  Console tests for ImgHiPaint: painting in 16-bit documents.

  1. Soft, low-opacity strokes (paint, airbrush) on a dark 16-bit gradient
     keep far more than 256 levels; the same strokes through the 8-bit code
     keep at most 256.
  2. Every brush tool, the shapes, flood fill and gradients in a 16-bit
     document, rounded to 8 bits, are within 1-2 levels of the same edit in
     an 8-bit document (dodge / burn / tint, whose 8-bit steps are coarsely
     quantised, are reported and allowed a little more).
  3. Clone, smudge and dodge keep 16-bit values (clone copies them exactly).
  4. Undo / redo restore Obj.Hi exactly.
  5. After every tool the proxy equals Hi rounded and Doc.SyncHi rebuilds
     nothing (HiPrecisionLost stays 0), so no precision warning.
  6. Selections, a stale Hi after an 8-bit edit, new (text) objects.
  7. Timing of a long stroke on a large 16-bit image.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgPaint, ImgUndo, ImgHiBit, ImgHiPaint, ImgHeal, ImgHiHeal;

var
  Passed: Integer = 0;
  Failed: Integer = 0;

procedure Check(Cond: Boolean; const Msg: string);
begin
  if Cond then
    Inc(Passed)
  else
  begin
    Inc(Failed);
    WriteLn('FAIL: ', Msg);
  end;
end;

function IfS(B: Boolean; const T, F: string): string;
begin
  if B then Result := T else Result := F;
end;

function NowMs: Double;
begin
  Result := Now * 86400000.0;
end;

const
  W = 240;
  H = 160;

(* dark 16-bit gradient: R 0..~9000 left to right, G along Y, B mixed *)
function GradPixel(X, Y: Integer): TPixel16;
begin
  Result.R := (X * 9000) div (W - 1);
  Result.G := 1000 + (Y * 6000) div (H - 1);
  Result.B := 500 + ((X + Y) * 4000) div (W + H);
  Result.A := 65535;
end;

(* the gradient as a 16-bit document; Wide8: widened from its 8-bit rounding
   (so the 8-bit and 16-bit documents start from identical values) *)
function MakeDoc16(Wide8: Boolean): TImgDocument;
var
  Hi: TRaster16;
  X, Y: Integer;
  P: TPixel16;
begin
  Hi := TRaster16.Create(W, H);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
    begin
      P := GradPixel(X, Y);
      if Wide8 then P := Px8To16(Px16To8(P));
      Hi[X, Y] := P;
    end;
  Result := HiNewDocument(Hi);
end;

function MakeDoc8: TImgDocument;
var
  X, Y: Integer;
begin
  Result := TImgDocument.Create(W, H, clBlackPx);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Result[0].Raster[X, Y] := Px16To8(GradPixel(X, Y));
end;

(* adds a half-transparent object, the same in both documents *)
procedure AddLayer(D: TImgDocument);
var
  O: TImgObject;
  X, Y: Integer;
begin
  O := TImgObject.Create('layer', 160, 100);
  O.Left := 40; O.Top := 30;
  for Y := 0 to 99 do
    for X := 0 to 159 do
      O.Raster[X, Y] := MakePixel(60 + X, 40 + Y, 90, 80 + (X + Y) mod 170);
  D.AddObject(O);
  if D.IsHiBit then D.SyncHi;
end;

function ProxyMatches(D: TImgDocument): Boolean;
var
  I, X, Y: Integer;
  Hi: TRaster16;
  A, B: TPixel;
begin
  Result := True;
  for I := 0 to D.Count - 1 do
  begin
    Hi := ObjHi(D[I]);
    if Hi = nil then Exit(False);
    for Y := 0 to Hi.Height - 1 do
      for X := 0 to Hi.Width - 1 do
      begin
        A := Px16To8(Hi[X, Y]);
        B := D[I].Raster[X, Y];
        if (A.R <> B.R) or (A.G <> B.G) or (A.B <> B.B) or (A.A <> B.A) then Exit(False);
      end;
  end;
end;

(* max channel difference between the 8-bit rasters of two documents *)
function MaxDiff(A, B: TImgDocument; out Count: Integer): Integer;
var
  I, X, Y, D: Integer;
  P, Q: TPixel;
begin
  Result := 0; Count := 0;
  for I := 0 to A.Count - 1 do
    for Y := 0 to A[I].Raster.Height - 1 do
      for X := 0 to A[I].Raster.Width - 1 do
      begin
        P := A[I].Raster[X, Y]; Q := B[I].Raster[X, Y];
        D := Max(Max(Abs(P.R - Q.R), Abs(P.G - Q.G)), Max(Abs(P.B - Q.B), Abs(P.A - Q.A)));
        if D > 1 then Inc(Count);
        if D > Result then Result := D;
      end;
end;

function HiEqual(A, B: TRaster16): Boolean;
begin
  Result := (A.Width = B.Width) and (A.Height = B.Height) and
    ((Length(A.Data) = 0) or CompareMem(@A.Data[0], @B.Data[0], Length(A.Data) * SizeOf(TPixel16)));
end;

(* distinct 16-bit values of channel R inside R (raster coords) *)
function Levels(Hi: TRaster16; const R: TIntRect): Integer;
var
  Seen: array of Boolean;
  X, Y: Integer;
begin
  SetLength(Seen, 65536);
  Result := 0;
  for Y := R.Top to R.Bottom - 1 do
    for X := R.Left to R.Right - 1 do
      if not Seen[Hi[X, Y].R] then
      begin
        Seen[Hi[X, Y].R] := True;
        Inc(Result);
      end;
end;

(* distinct R values among pixels that changed against Before *)
function ChangedLevels(Hi, Before: TRaster16; out NChanged: Integer): Integer;
var
  Seen: array of Boolean;
  I: Integer;
begin
  SetLength(Seen, 65536);
  Result := 0; NChanged := 0;
  for I := 0 to High(Hi.Data) do
    if (Hi.Data[I].R <> Before.Data[I].R) or (Hi.Data[I].G <> Before.Data[I].G) or
      (Hi.Data[I].B <> Before.Data[I].B) then
    begin
      Inc(NChanged);
      if not Seen[Hi.Data[I].R] then
      begin
        Seen[Hi.Data[I].R] := True;
        Inc(Result);
      end;
    end;
end;

procedure SetBrush(E: TBrushEngine; K: TToolKind; Size, Hard: Single; Opacity, Flow: Byte; const C: TPixel);
begin
  E.Tool := K;
  E.Settings := DefaultBrushSettings;
  E.Settings.Size := Size;
  E.Settings.Hardness := Hard;
  E.Settings.Opacity := Opacity;
  E.Settings.Flow := Flow;
  E.Settings.Spacing := 0.1;
  E.Settings.Color := C;
end;

procedure Strokes(E: TBrushEngine);
begin
  if E.Tool in [tkClone, tkHeal] then E.SetCloneSource(30, 40);
  E.StrokeBegin(20, 30); E.StrokeTo(120, 80); E.StrokeTo(220, 40); E.StrokeEnd;
  if E.Tool in [tkClone, tkHeal] then E.SetCloneSource(200, 20);
  E.StrokeBegin(60, 140); E.StrokeTo(140, 10); E.StrokeHold; E.StrokeHold; E.StrokeEnd;
  E.StrokeBegin(30, 100); E.StrokeTo(200, 120); E.StrokeEnd;
end;

(* ---------- 1. levels ---------- *)

procedure TestLevels;
var
  D: TImgDocument;
  E: TBrushEngine;
  Before: TRaster16;
  N, L16, L8, I: Integer;
  K: TToolKind;
begin
  for K := tkPaint to tkAirbrush do
  begin
    (* 16 bits *)
    D := MakeDoc16(False);
    Before := ObjHi(D[0]).Clone;
    E := TBrushEngine.Create(D);
    SetBrush(E, K, 70, 0, 18, 25, MakePixel(40, 40, 40));
    for I := 0 to 3 do Strokes(E);
    L16 := ChangedLevels(ObjHi(D[0]), Before, N);
    Check(L16 > 256, Format('%s: 16-bit soft low-opacity strokes keep %d levels (> 256)', [ToolKindName(K), L16]));
    Check(N > 10000, Format('%s: the strokes changed %d pixels', [ToolKindName(K), N]));
    Check(D.HiPrecisionLost = 0, ToolKindName(K) + ': no precision lost while painting');
    D.SyncHi;
    Check(D.HiPrecisionLost = 0, ToolKindName(K) + ': SyncHi rebuilds nothing after the strokes');
    Check(ProxyMatches(D), ToolKindName(K) + ': proxy = Hi rounded');
    WriteLn(Format('  %-10s 16-bit: %d distinct R levels in %d changed pixels', [ToolKindName(K), L16, N]));
    E.Free; D.Free; Before.Free;
    (* the same through the 8-bit code: at most 256 *)
    HiPaintEnabled := False;
    try
      D := MakeDoc16(False);
      Before := ObjHi(D[0]).Clone;
      E := TBrushEngine.Create(D);
      SetBrush(E, K, 70, 0, 18, 25, MakePixel(40, 40, 40));
      for I := 0 to 3 do Strokes(E);
      D.SyncHi;
      L8 := ChangedLevels(ObjHi(D[0]), Before, N);
      Check(L8 <= 256, Format('%s: 8-bit path keeps %d levels (<= 256)', [ToolKindName(K), L8]));
      Check(D.HiPrecisionLost > 0, ToolKindName(K) + ': 8-bit path loses precision (warning case)');
      WriteLn(Format('  %-10s  8-bit: %d distinct R levels, %d pixels rebuilt by SyncHi',
        [ToolKindName(K), L8, D.HiPrecisionLost]));
      E.Free; D.Free; Before.Free;
    finally
      HiPaintEnabled := True;
    end;
  end;
end;

(* ---------- 2. same edit in 8 and 16 bits ---------- *)

type
  TEdit = procedure(D: TImgDocument);

procedure CompareEdit(const Name: string; Edit: TEdit; Tol: Integer; Layer: Boolean);
var
  D8, D16: TImgDocument;
  M, N: Integer;
begin
  D8 := MakeDoc8;
  D16 := MakeDoc16(True);
  try
    if Layer then
    begin
      AddLayer(D8);
      AddLayer(D16);
    end;
    Edit(D8);
    Edit(D16);
    Check(D16.HiPrecisionLost = 0, Name + ': no precision lost');
    Check(ProxyMatches(D16), Name + ': proxy = Hi rounded');
    D16.SyncHi;
    Check(D16.HiPrecisionLost = 0, Name + ': SyncHi rebuilds nothing');
    M := MaxDiff(D8, D16, N);
    WriteLn(Format('  %-26s max diff vs 8-bit %d level(s), %d pixels > 1', [Name, M, N]));
    Check(M <= Tol, Format('%s: within %d levels of the 8-bit edit (got %d)', [Name, Tol, M]));
    if Tol <= 2 then
      Check(N <= (W * H) div 15, Format('%s: %d pixels differ by more than 1 level', [Name, N]));
  finally
    D8.Free;
    D16.Free;
  end;
end;

var
  GTool: TToolKind;
  GShape: TBrushShape;
  GHard: Single;
  GSel: Boolean;

procedure SelectSome(D: TImgDocument);
var
  X, Y: Integer;
begin
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      D.Mask[X, Y] := Min(255, Max(0, (X - 30) * 3));
end;

procedure EditBrush(D: TImgDocument);
var
  E: TBrushEngine;
begin
  if GSel then SelectSome(D);
  E := TBrushEngine.Create(D);
  try
    SetBrush(E, GTool, 23, GHard, 160, 120, MakePixel(220, 120, 40));
    E.Settings.Shape := GShape;
    E.EraseColor := MakePixel(250, 240, 230);
    Strokes(E);
  finally
    E.Free;
  end;
end;

(* one healing stroke *)
procedure EditHealOnce(D: TImgDocument);
var
  E: TBrushEngine;
begin
  E := TBrushEngine.Create(D);
  try
    SetBrush(E, GTool, 23, GHard, 255, 255, MakePixel(220, 120, 40));
    if GTool = tkHeal then E.SetCloneSource(60, 40);
    E.StrokeBegin(150, 90); E.StrokeTo(190, 110); E.StrokeEnd;
  finally
    E.Free;
  end;
end;

procedure EditShapes(D: TImgDocument);
var
  Pts: TFPointArray;
begin
  if GSel then SelectSome(D);
  DrawLine(D, 3, 4, 200, 150, 5.5, MakePixel(10, 200, 30), 180);
  DrawRectShape(D, IntRect(10, 10, 120, 90), False, 3, MakePixel(200, 0, 0), 200);
  DrawEllipseShape(D, IntRect(30, 20, 210, 150), True, 2, MakePixel(0, 0, 200, 128), 100);
  SetLength(Pts, 4);
  Pts[0] := FPoint(5, 150); Pts[1] := FPoint(120, 3); Pts[2] := FPoint(235, 155); Pts[3] := FPoint(100, 100);
  DrawPolygonShape(D, Pts, True, 1, MakePixel(90, 90, 0), 220);
  DrawPolygonShape(D, Pts, False, 2.5, MakePixel(0, 90, 90), 220);
end;

procedure EditFlood(D: TImgDocument);
begin
  if GSel then SelectSome(D);
  FloodFill(D, 5, 5, MakePixel(1, 2, 250), 12, 160, False);
  FloodFill(D, 200, 140, MakePixel(250, 2, 1), 30, 200, True);
end;

var
  GGrad: TGradientKind;

procedure EditGradient(D: TImgDocument);
begin
  if GSel then SelectSome(D);
  GradientFill(D, 10 + Ord(GGrad) * 5, 10, 190, 140, MakePixel(0, 50, 100, 255), MakePixel(255, 200, 0, 140),
    GGrad, 90, 1 + Ord(GGrad) mod 3);
end;

procedure EditGradients(D: TImgDocument);
var
  G: TGradientKind;
begin
  for G := Low(TGradientKind) to High(TGradientKind) do
  begin
    GGrad := G;
    EditGradient(D);
  end;
end;

procedure TestCompare;
var
  K: TToolKind;
  Tol: Integer;
  L, Sel: Boolean;
  Sh: TBrushShape;
  Gk: TGradientKind;
begin
  (* three strokes (one with airbrush dwell) per tool *)
  for L := False to True do
    for K := Low(TToolKind) to High(TToolKind) do
    begin
      GTool := K; GShape := bsRound; GHard := 0.4; GSel := False;
      Tol := 2;
      (* dodge / burn / tint: the 8-bit code rounds every per-dab step to a
         whole level (lighten skips steps under half a level, tint truncates),
         and that drift adds up over the overlapping dabs; the 16-bit result
         follows the unquantised curve *)
      if K in [tkLighten, tkDarken] then Tol := 6;
      if K = tkTint then Tol := 10;
      (* smudge on a half-transparent layer: the 8-bit carry buffer is
         re-rounded at every dab and drags its error along the stroke *)
      if (K = tkSmudge) and L then Tol := 4;
      (* colour replace: pixels whose distance is near the tolerance edge
         fall on different sides of it *)
      if K = tkColorReplace then Tol := 5;
      (* healing brushes over three strokes: each later stroke heals from a
         slightly different start (the 16-bit result of the earlier ones),
         which moves the solver's border decisions / the patch search *)
      if (K = tkHeal) and L then Tol := 6;
      if K = tkSpotHeal then Tol := 6;
      CompareEdit(ToolKindName(K) + IfS(L, ' (layer)', ''), EditBrush, Tol, L);
    end;
  (* one healing stroke: within a level on an opaque object; on the
     half-transparent layer (alpha down to 80) the 8-bit solver's
     premultiply / unpremultiply rounding is magnified up to 3x *)
  for L := False to True do
  begin
    if L then Tol := 6 else Tol := 1;
    GTool := tkHeal; GHard := 0.5;
    CompareEdit('Healing, one stroke' + IfS(L, ' (layer)', ''), EditHealOnce, Tol, L);
    GTool := tkSpotHeal;
    CompareEdit('Spot Healing, one stroke' + IfS(L, ' (layer)', ''), EditHealOnce, Tol, L);
  end;
  GTool := tkPaint; GHard := 0.8;
  for Sh := Low(TBrushShape) to High(TBrushShape) do
  begin
    GShape := Sh;
    CompareEdit('Paint shape ' + BrushShapeName(GShape), EditBrush, 2, False);
  end;
  GShape := bsRound; GSel := True;
  GTool := tkPaint; CompareEdit('Paint, selection', EditBrush, 2, True);
  GTool := tkClone; CompareEdit('Clone, selection', EditBrush, 2, False);
  GTool := tkSmudge; CompareEdit('Smudge, selection', EditBrush, 2, False);
  GTool := tkEraser; CompareEdit('Eraser, selection', EditBrush, 2, True);
  for Sel := False to True do
  begin
    GSel := Sel;
    CompareEdit('Shapes' + IfS(GSel, ', selection', ''), EditShapes, 2, False);
    CompareEdit('Shapes on layer' + IfS(GSel, ', selection', ''), EditShapes, 2, True);
    CompareEdit('Flood fill' + IfS(GSel, ', selection', ''), EditFlood, 1, False);
    for Gk := Low(TGradientKind) to High(TGradientKind) do
    begin
      GGrad := Gk;
      CompareEdit('Gradient ' + GradientKindName(GGrad) + IfS(GSel, ', selection', ''), EditGradient, 2, False);
      CompareEdit('Gradient ' + GradientKindName(GGrad) + ' on layer' + IfS(GSel, ', selection', ''),
        EditGradient, 2, True);
    end;
    (* six gradients over each other: the 8-bit result re-rounds the
       half-transparent colour's coverage at every pass *)
    CompareEdit('Six gradients stacked' + IfS(GSel, ', selection', ''), EditGradients, 6, False);
  end;
  GSel := False;
end;

(* ---------- 3. clone / smudge / dodge keep 16 bits ---------- *)

function NonMultiples(Hi: TRaster16; const R: TIntRect): Integer;
var
  X, Y: Integer;
begin
  Result := 0;
  for Y := R.Top to R.Bottom - 1 do
    for X := R.Left to R.Right - 1 do
      if Hi[X, Y].R mod 257 <> 0 then Inc(Result);
end;

procedure TestTools16;
var
  D: TImgDocument;
  E: TBrushEngine;
  Hi, Before: TRaster16;
  X, Y, Bad, N, L: Integer;
  K: TToolKind;
begin
  (* clone at full opacity with a hard brush copies the 16-bit source exactly *)
  D := MakeDoc16(False);
  Hi := ObjHi(D[0]);
  Before := Hi.Clone;
  E := TBrushEngine.Create(D);
  SetBrush(E, tkClone, 21, 1, 255, 255, clBlackPx);
  E.SetCloneSource(50, 60);
  E.StrokeBegin(150, 80);
  E.StrokeEnd;
  Bad := 0;
  for Y := 72 to 88 do
    for X := 142 to 158 do
      if (Sqr(X - 150) + Sqr(Y - 80) <= 81) and
        ((Hi[X, Y].R <> Before[X - 100, Y - 20].R) or (Hi[X, Y].G <> Before[X - 100, Y - 20].G) or
         (Hi[X, Y].B <> Before[X - 100, Y - 20].B)) then Inc(Bad);
  Check(Bad = 0, Format('clone copies 16-bit values exactly (%d mismatches)', [Bad]));
  Check(NonMultiples(Hi, IntRect(142, 72, 159, 89)) > 100, 'cloned area holds 16-bit (non x257) values');
  D.SyncHi;
  Check(D.HiPrecisionLost = 0, 'clone: SyncHi rebuilds nothing');
  E.Free; D.Free; Before.Free;

  (* smudge, dodge, burn, blur on the dark gradient (with some texture) keep many levels *)
  for K := Low(TToolKind) to High(TToolKind) do
  begin
    if not (K in [tkSmudge, tkLighten, tkDarken, tkBlurBrush, tkSharpenBrush, tkClone, tkTint,
      tkHeal, tkSpotHeal]) then Continue;
    D := MakeDoc16(False);
    Hi := ObjHi(D[0]);
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        Hi.PixelPtr(X, Y)^.R := Hi[X, Y].R + ((X * 7 + Y * 13) mod 5) * 300;
    HiUpdateProxy(D[0]);
    Before := ObjHi(D[0]).Clone;
    E := TBrushEngine.Create(D);
    SetBrush(E, K, 60, 0.2, 60, 60, MakePixel(250, 180, 90));
    Strokes(E);
    L := ChangedLevels(ObjHi(D[0]), Before, N);
    WriteLn(Format('  %-10s 16-bit: %d distinct R levels in %d changed pixels', [ToolKindName(K), L, N]));
    Check(L > 256, Format('%s keeps %d levels (> 256)', [ToolKindName(K), L]));
    Check(NonMultiples(ObjHi(D[0]), IntRect(0, 0, W, H)) > 1000, ToolKindName(K) + ': result is not 8-bit widened');
    Check(D.HiPrecisionLost = 0, ToolKindName(K) + ': no precision lost');
    D.SyncHi;
    Check(D.HiPrecisionLost = 0, ToolKindName(K) + ': SyncHi rebuilds nothing');
    Check(ProxyMatches(D), ToolKindName(K) + ': proxy = Hi rounded');
    E.Free; D.Free; Before.Free;
  end;

  (* low-flow dodge on a flat dark area builds up smoothly: every pass
     changes the 16-bit values, even where an 8-bit step would round to 0 *)
  D := MakeDoc16(False);
  Hi := ObjHi(D[0]);
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      Hi[X, Y] := MakePixel16(3000, 3000, 3000);
  HiUpdateProxy(D[0]);
  E := TBrushEngine.Create(D);
  SetBrush(E, tkLighten, 80, 0, 30, 30, clWhitePx);
  for X := 0 to 5 do
  begin
    E.StrokeBegin(20, 80); E.StrokeTo(220, 80); E.StrokeEnd;
  end;
  L := Levels(Hi, IntRect(0, 40, W, 121));
  Check(L > 256, Format('dodge build-up on a flat area: %d levels across the soft edge', [L]));
  D.SyncHi;
  Check(D.HiPrecisionLost = 0, 'dodge build-up: SyncHi rebuilds nothing');
  E.Free; D.Free;
end;

(* large spot-heal strokes take the tiled path *)
procedure TestSpotTiles;
var
  Hi, Before: TRaster16;
  D: TImgDocument;
  E: TBrushEngine;
  X, Y, N, L: Integer;
begin
  Hi := TRaster16.Create(520, 400);
  for Y := 0 to 399 do
    for X := 0 to 519 do
      Hi[X, Y] := MakePixel16(X * 17, 2000 + Y * 9, 1000 + ((X * 7 + Y * 13) mod 5) * 400);
  D := HiNewDocument(Hi);
  Before := Hi.Clone;
  E := TBrushEngine.Create(D);
  try
    SetBrush(E, tkSpotHeal, 150, 0.5, 255, 255, clBlackPx);
    E.StrokeBegin(120, 200); E.StrokeTo(400, 200); E.StrokeEnd;
    L := ChangedLevels(ObjHi(D[0]), Before, N);
    WriteLn(Format('  Spot Healing, tiled path: %d distinct R levels in %d changed pixels', [L, N]));
    Check(N > 40000, Format('large spot heal changed %d pixels (tiled path)', [N]));
    Check(L > 256, Format('large spot heal keeps %d levels', [L]));
    Check(ProxyMatches(D), 'large spot heal: proxy = Hi rounded');
    D.SyncHi;
    Check(D.HiPrecisionLost = 0, 'large spot heal: SyncHi rebuilds nothing');
  finally
    E.Free; D.Free; Before.Free;
  end;
end;

(* ---------- content-aware fill ---------- *)

procedure TestContentFill;
var
  D16, D8: TImgDocument;
  Hi, Before: TRaster16;
  Opt: TContentFillOptions;
  X, Y, M, Diff, N, L, NonMul: Integer;
  A, B: TPixel;
begin
  D16 := MakeDoc16(False);
  D8 := MakeDoc8;
  try
    Hi := ObjHi(D16[0]);
    (* some texture so the patch search has something to match *)
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        Hi.PixelPtr(X, Y)^.G := Hi[X, Y].G + ((X * 7 + Y * 13) mod 5) * 600;
    HiUpdateProxy(D16[0]);
    D8[0].Raster.Assign(D16[0].Raster);
    Before := Hi.Clone;
    for Y := 60 to 99 do
      for X := 90 to 139 do
      begin
        D16.Mask[X, Y] := 255;
        D8.Mask[X, Y] := 255;
      end;
    Opt := DefaultContentFillOptions;
    Check(ContentAwareFill(D8[0].Raster, D8.Mask, 0, 0, Opt, nil), 'content-aware fill (8 bits) runs');
    Check(HiContentAwareFill(D16[0].Raster, Hi, D16.Mask, 0, 0, Opt, nil), 'content-aware fill (16 bits) runs');
    Check(ProxyMatches(D16), 'content-aware fill: proxy = Hi rounded');
    D16.SyncHi;
    Check(D16.HiPrecisionLost = 0, 'content-aware fill: SyncHi rebuilds nothing');
    M := 0; N := 0; NonMul := 0;
    for Y := 60 to 99 do
      for X := 90 to 139 do
      begin
        A := D16[0].Raster[X, Y]; B := D8[0].Raster[X, Y];
        Diff := Max(Max(Abs(A.R - B.R), Abs(A.G - B.G)), Abs(A.B - B.B));
        if Diff > M then M := Diff;
        if Hi[X, Y].R mod 257 <> 0 then Inc(NonMul);
      end;
    L := ChangedLevels(Hi, Before, N);
    WriteLn(Format('  content-aware fill: max diff vs 8-bit %d level(s); %d distinct R levels in %d changed pixels',
      [M, L, N]));
    Check(M <= 1, Format('content-aware fill rounds to the 8-bit fill (max diff %d)', [M]));
    Check(NonMul > 1000, Format('content-aware fill keeps 16-bit values (%d not x257)', [NonMul]));
    Check(L > 256, Format('content-aware fill: %d levels (> 256)', [L]));
    for Y := 0 to H - 1 do
      for X := 0 to W - 1 do
        if ((X < 90) or (X >= 140) or (Y < 60) or (Y >= 100)) and
          ((Hi[X, Y].R <> Before[X, Y].R) or (Hi[X, Y].G <> Before[X, Y].G)) then Inc(M, 1000);
    Check(M <= 1, 'content-aware fill: nothing outside the selection changes');
    Before.Free;
  finally
    D16.Free;
    D8.Free;
  end;
end;

(* ---------- 4. undo ---------- *)

procedure TestUndo;
var
  D: TImgDocument;
  U: TUndoStack;
  E: TBrushEngine;
  H0, H1: TRaster16;
  K: TToolKind;
begin
  for K := Low(TToolKind) to High(TToolKind) do
  begin
    D := MakeDoc16(False);
    AddLayer(D);
    U := TUndoStack.Create(D);
    E := TBrushEngine.Create(D);
    try
      H0 := ObjHi(D.Active).Clone;
      U.Push(ToolKindName(K));
      SetBrush(E, K, 31, 0.3, 120, 120, MakePixel(200, 10, 90));
      Strokes(E);
      H1 := ObjHi(D.Active).Clone;
      Check(not HiEqual(H0, H1), ToolKindName(K) + ': the stroke changed Hi');
      U.Undo;
      Check(HiEqual(H0, ObjHi(D.Active)), ToolKindName(K) + ': undo restores Hi exactly');
      Check(ProxyMatches(D), ToolKindName(K) + ': undo: proxy = Hi rounded');
      U.Redo;
      Check(HiEqual(H1, ObjHi(D.Active)), ToolKindName(K) + ': redo restores the stroke exactly');
      D.SyncHi;
      Check(D.HiPrecisionLost = 0, ToolKindName(K) + ': undo / redo: SyncHi rebuilds nothing');
      H0.Free; H1.Free;
    finally
      E.Free; U.Free; D.Free;
    end;
  end;
  (* shapes, fill and gradient too *)
  D := MakeDoc16(False);
  U := TUndoStack.Create(D);
  try
    H0 := ObjHi(D[0]).Clone;
    U.Push('Shapes');
    EditShapes(D);
    U.Push('Fill');
    EditFlood(D);
    U.Push('Gradient');
    EditGradients(D);
    H1 := ObjHi(D[0]).Clone;
    U.Undo; U.Undo; U.Undo;
    Check(HiEqual(H0, ObjHi(D[0])), 'shapes / fill / gradient: undo restores Hi exactly');
    U.Redo; U.Redo; U.Redo;
    Check(HiEqual(H1, ObjHi(D[0])), 'shapes / fill / gradient: redo restores Hi exactly');
    H0.Free; H1.Free;
  finally
    U.Free; D.Free;
  end;
end;

(* ---------- 5./6. sync, selection, stale Hi, new objects ---------- *)

procedure TestMisc;
var
  D: TImgDocument;
  E: TBrushEngine;
  Hi, Before: TRaster16;
  X, Y, Bad: Integer;
  O: TImgObject;
  Lost: Int64;
begin
  (* nothing outside the selection changes *)
  D := MakeDoc16(False);
  Hi := ObjHi(D[0]);
  Before := Hi.Clone;
  for Y := 0 to H - 1 do
    for X := 0 to W - 1 do
      if X >= 120 then D.Mask[X, Y] := 255 else D.Mask[X, Y] := 0;
  E := TBrushEngine.Create(D);
  SetBrush(E, tkPaint, 40, 0, 200, 200, clWhitePx);
  Strokes(E);
  Bad := 0;
  for Y := 0 to H - 1 do
    for X := 0 to 119 do
      if (Hi[X, Y].R <> Before[X, Y].R) or (Hi[X, Y].G <> Before[X, Y].G) then Inc(Bad);
  Check(Bad = 0, 'selection: no pixel outside it changes');
  Check(not HiEqual(Hi, Before), 'selection: pixels inside it change');
  Check(not RectIsEmpty(E.DirtyRect), 'dirty rectangle reported');
  E.Free; D.Free; Before.Free;

  (* an 8-bit edit not yet synchronised is kept by the next 16-bit stroke *)
  D := MakeDoc16(False);
  for Y := 0 to H - 1 do
    for X := 0 to 30 do
      D[0].Raster[X, Y] := MakePixel(255, 0, 0);
  E := TBrushEngine.Create(D);
  SetBrush(E, tkPaint, 10, 1, 255, 255, clBlackPx);
  E.StrokeBegin(200, 100); E.StrokeEnd;
  Check(D.HiPrecisionLost = W * 0 + 31 * H, Format('stale Hi: the 8-bit edit is counted (%d)', [D.HiPrecisionLost]));
  Check((D[0].Raster[10, 10].R = 255) and (ObjHi(D[0])[10, 10].R = 65535), 'stale Hi: the 8-bit edit is kept');
  Lost := D.HiPrecisionLost;
  D.SyncHi;
  Check(D.HiPrecisionLost = Lost, 'stale Hi: nothing more to rebuild');
  E.Free; D.Free;

  (* a new object without Hi (e.g. rasterised text) is widened exactly *)
  D := MakeDoc16(False);
  O := TImgObject.Create('Text', 50, 20);
  for Y := 0 to 19 do
    for X := 0 to 49 do
      O.Raster[X, Y] := MakePixel(0, 0, 0, (X * 5) and 255);
  O.Left := 20; O.Top := 20;
  D.AddObject(O);
  E := TBrushEngine.Create(D);
  SetBrush(E, tkPaint, 12, 0, 100, 100, MakePixel(250, 0, 0));
  E.StrokeBegin(25, 25); E.StrokeTo(60, 30); E.StrokeEnd;
  Check(O.Hi <> nil, 'new object: Hi created for the stroke');
  Check(D.HiPrecisionLost = 0, 'new object: no precision lost');
  D.SyncHi;
  Check(D.HiPrecisionLost = 0, 'new object: SyncHi rebuilds nothing');
  Check(ProxyMatches(D), 'new object: proxy = Hi rounded');
  E.Free; D.Free;

  (* an 8-bit document is not given any 16-bit data *)
  D := MakeDoc8;
  E := TBrushEngine.Create(D);
  SetBrush(E, tkPaint, 12, 0, 100, 100, MakePixel(250, 0, 0));
  Strokes(E);
  EditShapes(D);
  Check(D[0].Hi = nil, '8-bit document: no Hi');
  E.Free; D.Free;

  (* helpers *)
  Check(HiPaintSupportsTool(tkSmudge) and HiPaintSupportsTool(tkColorReplace), 'supported tools');
  Check(MixPixelPremul16(MakePixel16(0, 0, 0), MakePixel16(65535, 65535, 65535), 32768).R = 32768,
    'MixPixelPremul16 midpoint');
  Check(LerpPixel16(MakePixel16(100, 0, 0), MakePixel16(200, 0, 0), 65535).R = 200, 'LerpPixel16 end');
end;

(* ---------- 7. timing ---------- *)

procedure TestSpeed;
const
  BW = 6000;
  BH = 4000;
var
  Hi: TRaster16;
  D: TImgDocument;
  E: TBrushEngine;
  X, Y, I: Integer;
  T0, T1, T8, Len: Double;
  Row: PPixel16Array;
begin
  Hi := TRaster16.Create(BW, BH);
  for Y := 0 to BH - 1 do
  begin
    Row := Hi.Scanline(Y);
    for X := 0 to BW - 1 do
      Row^[X] := MakePixel16(X * 10, Y * 16, 20000);
  end;
  D := HiNewDocument(Hi);
  E := TBrushEngine.Create(D);
  try
    SetBrush(E, tkPaint, 100, 0, 60, 60, clWhitePx);
    E.Settings.Spacing := 0.15;
    T0 := NowMs;
    E.StrokeBegin(100, 100);
    for I := 1 to 200 do E.StrokeTo(100 + I * 28, 100 + (I mod 40) * 90);
    E.StrokeEnd;
    T1 := NowMs - T0;
    Len := 0;
    for I := 1 to 200 do
      Len := Len + Hypot(28, ((I mod 40) - ((I - 1) mod 40)) * 90);
    (* the same through the 8-bit code on the same document size *)
    HiPaintEnabled := False;
    T0 := NowMs;
    E.StrokeBegin(100, 200);
    for I := 1 to 200 do E.StrokeTo(100 + I * 28, 200 + (I mod 40) * 90);
    E.StrokeEnd;
    T8 := NowMs - T0;
    HiPaintEnabled := True;
    WriteLn(Format('  6000x4000, 100 px soft brush, %.0f px stroke: 16-bit %.0f ms, 8-bit code %.0f ms',
      [Len, T1, T8]));
    Check(T1 < 4000, Format('long 16-bit stroke on 6000x4000 takes %.0f ms', [T1]));
    E.Settings.Size := 30;
    T0 := NowMs;
    E.StrokeBegin(100, 100);
    for I := 1 to 200 do E.StrokeTo(100 + I * 28, 100 + (I mod 40) * 90);
    E.StrokeEnd;
    WriteLn(Format('  30 px brush: 16-bit %.0f ms', [NowMs - T0]));
  finally
    E.Free;
    D.Free;
  end;
end;

begin
  TestLevels;
  TestCompare;
  TestTools16;
  TestContentFill;
  TestSpotTiles;
  TestUndo;
  TestMisc;
  if ParamStr(1) <> 'quick' then TestSpeed;
  WriteLn(Format('TestHiPaint: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then ExitCode := 1;
end.
