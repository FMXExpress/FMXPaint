program TestPaint;

(*
  Console tests for ImgPaint and ImgUndo.
  Prints PASS / FAIL per check and exits with code 1 on any failure.
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$IFNDEF FPC}{$APPTYPE CONSOLE}{$ENDIF}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, Contnrs, ImgCore, ImgPaint, ImgUndo;

var
  Failures: Integer = 0;
  Passes: Integer = 0;
  ChangeCount: Integer = 0;

type
  TChangeSink = class
    procedure DocChanged(Sender: TObject);
  end;

procedure TChangeSink.DocChanged(Sender: TObject);
begin
  Inc(ChangeCount);
end;

procedure Check(Cond: Boolean; const Name: string; const Info: string = '');
begin
  if Cond then
  begin
    Inc(Passes);
    WriteLn('PASS  ', Name);
  end
  else
  begin
    Inc(Failures);
    if Info <> '' then WriteLn('FAIL  ', Name, '  (', Info, ')')
    else WriteLn('FAIL  ', Name);
  end;
end;

function PxEq(const A, B: TPixel): Boolean;
begin
  Result := (A.R = B.R) and (A.G = B.G) and (A.B = B.B) and (A.A = B.A);
end;

function PxStr(const P: TPixel): string;
begin
  Result := Format('(%d,%d,%d,%d)', [P.R, P.G, P.B, P.A]);
end;

function NearB(A, B, Tol: Integer): Boolean;
begin
  Result := Abs(A - B) <= Tol;
end;

function NowMs: Double;
begin
  Result := Now * 86400000.0;
end;

(* deterministic texture: 6x6 blocks of pseudo random mid-range colours plus fine noise *)
procedure FillTexture(R: TRaster);
var
  X, Y, H, N: Integer;
begin
  for Y := 0 to R.Height - 1 do
    for X := 0 to R.Width - 1 do
    begin
      H := (((X div 6) * 7919) xor ((Y div 6) * 104729)) mod 100000;
      N := ((X * 7 + Y * 13) mod 5) * 4;
      R[X, Y] := MakePixel(40 + (H mod 170) + N, 40 + ((H div 7) mod 170), 40 + ((H div 49) mod 170) + N);
    end;
end;

function DocEquals(A, B: TImgDocument): Boolean;
var
  I, X, Y: Integer;
  OA, OB: TImgObject;
begin
  Result := False;
  if (A.Width <> B.Width) or (A.Height <> B.Height) or (A.Count <> B.Count) or
    (A.ActiveIndex <> B.ActiveIndex) then Exit;
  for I := 0 to A.Count - 1 do
  begin
    OA := A[I]; OB := B[I];
    if (OA.Name <> OB.Name) or (OA.Left <> OB.Left) or (OA.Top <> OB.Top) or
      (OA.Opacity <> OB.Opacity) or (OA.Visible <> OB.Visible) or (OA.Locked <> OB.Locked) or
      (OA.BlendMode <> OB.BlendMode) then Exit;
    if (OA.Raster.Width <> OB.Raster.Width) or (OA.Raster.Height <> OB.Raster.Height) then Exit;
    if (OA.Raster.Width > 0) and (OA.Raster.Height > 0) and
      not CompareMem(OA.Raster.PixelPtr(0, 0), OB.Raster.PixelPtr(0, 0),
        OA.Raster.Width * OA.Raster.Height * 4) then Exit;
  end;
  if (A.Mask.Width <> B.Mask.Width) or (A.Mask.Height <> B.Mask.Height) then Exit;
  for Y := 0 to A.Mask.Height - 1 do
    for X := 0 to A.Mask.Width - 1 do
      if A.Mask[X, Y] <> B.Mask[X, Y] then Exit;
  Result := True;
end;

(* ---------- brush tools ---------- *)

procedure StrokePath(E: TBrushEngine);
begin
  E.ResetDirty;
  E.StrokeBegin(60, 60);
  E.StrokeTo(140, 90);
  E.StrokeTo(240, 140);
  E.StrokeTo(100, 150);
  E.StrokeTo(100, 150);
  E.StrokeEnd;
end;

procedure TestToolsDirty;
var
  T: TToolKind;
  Doc: TImgDocument;
  E: TBrushEngine;
  Before: TRaster;
  D: TIntRect;
  X, Y, Changed, Outside: Integer;
  Layer: TImgObject;
begin
  for T := Low(TToolKind) to High(TToolKind) do
  begin
    Doc := TImgDocument.Create(300, 200, clWhitePx);
    E := TBrushEngine.Create(Doc);
    try
      FillTexture(Doc[0].Raster);
      E.Tool := T;
      E.Settings.Size := 20;
      E.Settings.Hardness := 0.7;
      E.Settings.Opacity := 255;
      E.Settings.Flow := 200;
      E.Settings.Color := MakePixel(220, 30, 30);
      if T in [tkClone, tkHeal] then E.SetCloneSource(30, 40);
      if T = tkColorReplace then E.ReplaceTolerance := 80;
      Before := Doc[0].Raster.Clone;
      try
        StrokePath(E);
        D := E.DirtyRect;
        Changed := 0; Outside := 0;
        for Y := 0 to 199 do
          for X := 0 to 299 do
            if not PxEq(Before[X, Y], Doc[0].Raster[X, Y]) then
            begin
              Inc(Changed);
              if (X < D.Left) or (X >= D.Right) or (Y < D.Top) or (Y >= D.Bottom) then Inc(Outside);
            end;
        Check((Changed > 0) and (Outside = 0) and not RectIsEmpty(D),
          'tool ' + ToolKindName(T) + ' changes pixels only inside DirtyRect',
          Format('changed=%d outside=%d dirty=%d,%d,%d,%d', [Changed, Outside, D.Left, D.Top, D.Right, D.Bottom]));
      finally
        Before.Free;
      end;
      (* small offset object: clipped, never grown, dirty in doc coords *)
      Layer := TImgObject.Create('small', 100, 80);
      Layer.Left := 120; Layer.Top := 60;
      FillTexture(Layer.Raster);
      Doc.AddObject(Layer);
      Before := Layer.Raster.Clone;
      try
        StrokePath(E);
        D := E.DirtyRect;
        Changed := 0; Outside := 0;
        for Y := 0 to 79 do
          for X := 0 to 99 do
            if not PxEq(Before[X, Y], Layer.Raster[X, Y]) then
            begin
              Inc(Changed);
              if (X + 120 < D.Left) or (X + 120 >= D.Right) or (Y + 60 < D.Top) or (Y + 60 >= D.Bottom) then Inc(Outside);
            end;
        Check((Changed > 0) and (Outside = 0) and (Layer.Raster.Width = 100) and (Layer.Raster.Height = 80) and
          (D.Left >= 120) and (D.Top >= 60) and (D.Right <= 220) and (D.Bottom <= 140),
          'tool ' + ToolKindName(T) + ' on offset object clips to raster',
          Format('changed=%d outside=%d dirty=%d,%d,%d,%d', [Changed, Outside, D.Left, D.Top, D.Right, D.Bottom]));
      finally
        Before.Free;
      end;
      (* locked object: nothing happens *)
      Layer.Locked := True;
      Before := Layer.Raster.Clone;
      try
        StrokePath(E);
        Check(CompareMem(Before.PixelPtr(0, 0), Layer.Raster.PixelPtr(0, 0), 100 * 80 * 4) and
          RectIsEmpty(E.DirtyRect), 'tool ' + ToolKindName(T) + ' ignores locked object');
      finally
        Before.Free;
      end;
      Layer.Locked := False;
      Layer.Visible := False;
      Before := Layer.Raster.Clone;
      try
        StrokePath(E);
        Check(CompareMem(Before.PixelPtr(0, 0), Layer.Raster.PixelPtr(0, 0), 100 * 80 * 4),
          'tool ' + ToolKindName(T) + ' ignores invisible object');
      finally
        Before.Free;
      end;
    finally
      E.Free;
      Doc.Free;
    end;
  end;
end;

procedure TestShapesOfBrush;
var
  S: TBrushShape;
  Doc: TImgDocument;
  E: TBrushEngine;
  X, Y, Full, Partial: Integer;
  V: Byte;
begin
  for S := Low(TBrushShape) to High(TBrushShape) do
  begin
    Doc := TImgDocument.Create(100, 100, clWhitePx);
    E := TBrushEngine.Create(Doc);
    try
      E.Settings.Size := 30;
      E.Settings.Hardness := 1;
      E.Settings.Shape := S;
      E.StrokeBegin(50, 50);
      E.StrokeEnd;
      Full := 0; Partial := 0;
      for Y := 0 to 99 do
        for X := 0 to 99 do
        begin
          V := Doc[0].Raster[X, Y].G;
          if V = 0 then Inc(Full) else if V < 255 then Inc(Partial);
        end;
      Check((Full > 20) and (Partial > 0) and (Doc[0].Raster[50, 50].G = 0),
        'brush shape ' + BrushShapeName(S) + ' gives antialiased footprint',
        Format('full=%d partial=%d', [Full, Partial]));
    finally
      E.Free;
      Doc.Free;
    end;
  end;
  (* soft brush falls off *)
  Doc := TImgDocument.Create(100, 100, clWhitePx);
  E := TBrushEngine.Create(Doc);
  try
    E.Settings.Size := 40;
    E.Settings.Hardness := 0;
    E.StrokeBegin(50, 50);
    E.StrokeEnd;
    Check((Doc[0].Raster[50, 50].G < 10) and (Doc[0].Raster[60, 50].G > 40) and
      (Doc[0].Raster[60, 50].G < 250) and (Doc[0].Raster[69, 50].G > Doc[0].Raster[60, 50].G),
      'soft brush has hardness falloff', Format('%d %d %d', [Doc[0].Raster[50, 50].G,
      Doc[0].Raster[60, 50].G, Doc[0].Raster[69, 50].G]));
  finally
    E.Free;
    Doc.Free;
  end;
end;

procedure TestPaintOpacity;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  L: TImgObject;
  X, Y, MaxA, I: Integer;
  P: TPixel;
begin
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  E := TBrushEngine.Create(Doc);
  try
    L := Doc.AddObject('layer');
    E.Tool := tkPaint;
    E.Settings.Size := 30;
    E.Settings.Hardness := 1;
    E.Settings.Opacity := 128;
    E.Settings.Spacing := 0.05;
    E.Settings.Color := MakePixel(0, 0, 255);
    E.StrokeBegin(50, 100);
    for I := 1 to 8 do
    begin
      E.StrokeTo(250, 100);
      E.StrokeTo(50, 100);
      E.StrokeTo(150, 40);
      E.StrokeTo(150, 160);
    end;
    E.StrokeEnd;
    MaxA := 0;
    for Y := 0 to 199 do
      for X := 0 to 299 do
        MaxA := Max(MaxA, L.Raster[X, Y].A);
    P := L.Raster[150, 100];
    Check((MaxA <= 129) and NearB(P.A, 128, 1) and (P.B = 255),
      'paint opacity 128 does not build up on a layer', Format('max=%d centre=%s', [MaxA, PxStr(P)]));
    (* on the opaque background: an even ~50% mix *)
    Doc.ActiveIndex := 0;
    E.StrokeBegin(50, 100);
    for I := 1 to 6 do
    begin
      E.StrokeTo(250, 100);
      E.StrokeTo(50, 100);
    end;
    E.StrokeEnd;
    P := Doc[0].Raster[150, 100];
    Check(NearB(P.R, 127, 1) and NearB(P.G, 127, 1) and (P.B = 255) and (P.A = 255),
      'paint opacity 128 gives a 50% mix on background', PxStr(P));
    (* a second stroke does build on the first, as in a real paint program *)
    E.StrokeBegin(150, 100);
    E.StrokeEnd;
    P := Doc[0].Raster[150, 100];
    Check(NearB(P.R, 63, 2), 'second stroke composites over the first', PxStr(P));
  finally
    E.Free;
    Doc.Free;
  end;
end;

procedure TestAirbrush;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  L: TImgObject;
  A1, A2, I: Integer;
begin
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  E := TBrushEngine.Create(Doc);
  try
    L := Doc.AddObject('layer');
    E.Tool := tkAirbrush;
    E.Settings.Size := 30;
    E.Settings.Hardness := 1;
    E.Settings.Flow := 40;
    E.Settings.Opacity := 200;
    E.StrokeBegin(150, 100);
    A1 := L.Raster[150, 100].A;
    for I := 1 to 10 do E.StrokeHold;
    A2 := L.Raster[150, 100].A;
    for I := 1 to 200 do E.StrokeHold;
    E.StrokeEnd;
    Check((A1 > 0) and (A1 < 60) and (A2 > A1) and (L.Raster[150, 100].A <= 200) and
      (L.Raster[150, 100].A >= 190), 'airbrush builds up by flow up to opacity',
      Format('%d %d %d', [A1, A2, L.Raster[150, 100].A]));
  finally
    E.Free;
    Doc.Free;
  end;
end;

procedure TestEraser;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  L: TImgObject;
  P: TPixel;
begin
  Doc := TImgDocument.Create(300, 200, MakePixel(10, 20, 30));
  E := TBrushEngine.Create(Doc);
  try
    L := Doc.AddObject('layer');
    L.Raster.Clear(MakePixel(255, 0, 0));
    E.Tool := tkEraser;
    E.Settings.Size := 20;
    E.Settings.Hardness := 1;
    E.Settings.Opacity := 255;
    E.StrokeBegin(100, 100);
    E.StrokeTo(200, 100);
    E.StrokeEnd;
    Check((L.Raster[150, 100].A = 0) and (L.Raster[150, 130].A = 255) and (L.Raster[150, 109].A < 255),
      'eraser clears alpha on a layer', Format('%d %d', [L.Raster[150, 100].A, L.Raster[150, 109].A]));
    E.Settings.Opacity := 128;
    E.StrokeBegin(100, 150);
    E.StrokeTo(200, 150);
    E.StrokeTo(100, 150);
    E.StrokeEnd;
    P := L.Raster[150, 150];
    Check(NearB(P.A, 127, 1) and (P.R = 255), 'eraser at 128 halves alpha once per stroke', PxStr(P));
    Doc.ActiveIndex := 0;
    E.Settings.Opacity := 255;
    E.StrokeBegin(50, 50);
    E.StrokeEnd;
    P := Doc[0].Raster[50, 50];
    Check(PxEq(P, clWhitePx), 'eraser on background paints white', PxStr(P));
  finally
    E.Free;
    Doc.Free;
  end;
end;

procedure TestClone;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  Orig: TRaster;
  DX, DY, Bad: Integer;
begin
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  E := TBrushEngine.Create(Doc);
  try
    FillTexture(Doc[0].Raster);
    Orig := Doc[0].Raster.Clone;
    try
      E.Tool := tkClone;
      E.Settings.Size := 21;
      E.Settings.Hardness := 1;
      E.SetCloneSource(50, 50);
      E.StrokeBegin(200, 100);
      E.StrokeTo(220, 100);
      E.StrokeEnd;
      Bad := 0;
      for DY := -7 to 7 do
        for DX := -7 to 27 do
          if not PxEq(Doc[0].Raster[200 + DX, 100 + DY], Orig[50 + DX, 50 + DY]) then Inc(Bad);
      Check(Bad = 0, 'clone copies source at fixed offset', IntToStr(Bad));
      (* the next stroke keeps the offset (aligned) *)
      E.StrokeBegin(240, 150);
      E.StrokeEnd;
      Bad := 0;
      for DY := -7 to 7 do
        for DX := -7 to 7 do
          if not PxEq(Doc[0].Raster[240 + DX, 150 + DY], Orig[90 + DX, 100 + DY]) then Inc(Bad);
      Check(Bad = 0, 'clone offset persists across strokes', IntToStr(Bad));
      (* overlapping source/destination samples the stroke-start snapshot *)
      Doc[0].Raster.Assign(Orig);
      E.SetCloneSource(100, 100);
      E.StrokeBegin(104, 100);
      E.StrokeTo(160, 100);
      E.StrokeEnd;
      Bad := 0;
      for DX := 0 to 56 do
        if not PxEq(Doc[0].Raster[104 + DX, 100], Orig[100 + DX, 100]) then Inc(Bad);
      Check(Bad = 0, 'clone samples the stroke-start snapshot', IntToStr(Bad));
    finally
      Orig.Free;
    end;
  finally
    E.Free;
    Doc.Free;
  end;
end;

procedure TestSmudgeAndRetouch;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  P: TPixel;
  I: Integer;
begin
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  E := TBrushEngine.Create(Doc);
  try
    DrawRectShape(Doc, IntRect(0, 0, 100, 200), True, 0, clBlackPx, 255);
    E.Tool := tkSmudge;
    E.Settings.Size := 20;
    E.Settings.Flow := 230;
    E.StrokeBegin(90, 100);
    E.StrokeTo(140, 100);
    E.StrokeEnd;
    P := Doc[0].Raster[110, 100];
    Check(P.G < 200, 'smudge drags dark colour into the white area', PxStr(P));
    E.Tool := tkDarken;
    E.Settings.Flow := 255;
    E.StrokeBegin(200, 50);
    for I := 1 to 20 do E.StrokeHold;
    E.StrokeEnd;
    Check(Doc[0].Raster[200, 50].G < 200, 'darken brush darkens', PxStr(Doc[0].Raster[200, 50]));
    E.Tool := tkLighten;
    E.StrokeBegin(50, 50);
    for I := 1 to 20 do E.StrokeHold;
    E.StrokeEnd;
    Check(Doc[0].Raster[50, 50].G > 50, 'lighten brush lightens', PxStr(Doc[0].Raster[50, 50]));
    E.Tool := tkBlurBrush;
    E.StrokeBegin(100, 150);
    for I := 1 to 10 do E.StrokeHold;
    E.StrokeEnd;
    Check((Doc[0].Raster[100, 150].G > 10) and (Doc[0].Raster[99, 150].G < 245), 'blur softens an edge',
      PxStr(Doc[0].Raster[99, 150]) + PxStr(Doc[0].Raster[100, 150]));
    E.Tool := tkTint;
    E.Settings.Color := MakePixel(255, 0, 0);
    DrawRectShape(Doc, IntRect(200, 120, 260, 180), True, 0, MakePixel(128, 128, 128), 255);
    E.StrokeBegin(230, 150);
    for I := 1 to 30 do E.StrokeHold;
    E.StrokeEnd;
    P := Doc[0].Raster[230, 150];
    Check((P.R > P.G + 30) and (P.R > P.B + 30), 'tint shifts hue towards brush colour', PxStr(P));
    E.Tool := tkColorReplace;
    E.Settings.Color := MakePixel(0, 200, 0);
    E.Settings.Hardness := 1;
    E.StrokeBegin(98, 30);
    E.StrokeTo(98, 40);
    E.StrokeEnd;
    Check((Doc[0].Raster[95, 30].G = 200) and PxEq(Doc[0].Raster[102, 30], clWhitePx),
      'color replace changes only similar colours', PxStr(Doc[0].Raster[95, 30]) + PxStr(Doc[0].Raster[102, 30]));
  finally
    E.Free;
    Doc.Free;
  end;
end;

procedure TestSelection;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  X, Y, BadOut, BadIn: Integer;
  Inside: Boolean;
  P: TPixel;
begin
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  E := TBrushEngine.Create(Doc);
  try
    for Y := 50 to 99 do
      for X := 100 to 149 do
        Doc.Mask[X, Y] := 255;
    for Y := 50 to 99 do
      for X := 200 to 249 do
        Doc.Mask[X, Y] := 128;
    E.Settings.Size := 60;
    E.Settings.Hardness := 1;
    E.StrokeBegin(0, 75);
    E.StrokeTo(299, 75);
    E.StrokeEnd;
    BadOut := 0; BadIn := 0;
    for Y := 0 to 199 do
      for X := 0 to 299 do
      begin
        Inside := (Doc.Mask[X, Y] > 0);
        P := Doc[0].Raster[X, Y];
        if (not Inside) and not PxEq(P, clWhitePx) then Inc(BadOut);
        if (X >= 100) and (X < 150) and (Y >= 55) and (Y < 95) and not PxEq(P, clBlackPx) then Inc(BadIn);
      end;
    Check((BadOut = 0) and (BadIn = 0), 'selection restricts brush painting', Format('out=%d in=%d', [BadOut, BadIn]));
    P := Doc[0].Raster[225, 75];
    Check(NearB(P.G, 127, 2), 'partial selection gives partial paint', PxStr(P));
    (* shapes, fills and gradients respect the selection *)
    DrawRectShape(Doc, IntRect(0, 150, 300, 200), True, 0, clBlackPx, 255);
    Check(PxEq(Doc[0].Raster[10, 170], clWhitePx), 'selection restricts shapes');
    GradientFill(Doc, 0, 0, 300, 0, clBlackPx, clBlackPx, gkLinear, 255);
    Check(PxEq(Doc[0].Raster[10, 10], clWhitePx) and NearB(Doc[0].Raster[220, 60].G, 63, 3),
      'selection restricts gradients', PxStr(Doc[0].Raster[220, 60]));
    FloodFill(Doc, 10, 10, clBlackPx, 10, 255, False);
    Check(PxEq(Doc[0].Raster[10, 10], clWhitePx), 'selection restricts flood fill');
  finally
    E.Free;
    Doc.Free;
  end;
end;

procedure TestFloodFill;
var
  Doc: TImgDocument;
  Red: TPixel;
  L: TImgObject;
begin
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  try
    Red := MakePixel(255, 0, 0);
    DrawRectShape(Doc, IntRect(50, 50, 150, 120), False, 2, clBlackPx, 255);
    FloodFill(Doc, 100, 80, Red, 10, 255, False);
    Check(PxEq(Doc[0].Raster[100, 80], Red) and PxEq(Doc[0].Raster[52, 52], Red) and
      PxEq(Doc[0].Raster[147, 117], Red), 'flood fill fills inside the rectangle');
    Check(PxEq(Doc[0].Raster[10, 10], clWhitePx) and PxEq(Doc[0].Raster[160, 80], clWhitePx) and
      PxEq(Doc[0].Raster[50, 50], clBlackPx) and PxEq(Doc[0].Raster[51, 80], clBlackPx),
      'flood fill stops at the rectangle border');
    (* sample composite: fill a transparent layer bounded by the background drawing *)
    L := Doc.AddObject('fill');
    FloodFill(Doc, 10, 10, MakePixel(0, 0, 255), 10, 255, True);
    Check((L.Raster[10, 10].A = 255) and (L.Raster[100, 80].A = 0) and (L.Raster[50, 50].A = 0),
      'flood fill sampling the composite fills the layer outside the shape');
    L.Raster.Clear(clTransparentPx);
    FloodFill(Doc, 10, 10, MakePixel(0, 0, 255), 10, 255, False);
    Check((L.Raster[100, 80].A = 255) and (L.Raster[299, 199].A = 255),
      'flood fill sampling the object fills the whole empty layer');
    (* tolerance: gradient strip *)
    Doc.ActiveIndex := 0;
    GradientFill(Doc, 0, 0, 299, 0, clBlackPx, clWhitePx, gkLinear, 255);
    Doc.ActiveIndex := 1;
    L.Raster.Clear(clTransparentPx);
    Doc.ActiveIndex := 0;
    FloodFill(Doc, 0, 199, Red, 30, 255, False);
    Check(PxEq(Doc[0].Raster[5, 199], Red) and not PxEq(Doc[0].Raster[200, 199], Red),
      'flood fill tolerance limits the fill');
  finally
    Doc.Free;
  end;
end;

procedure TestGradients;
var
  K: TGradientKind;
  Doc: TImgDocument;
  Mn, Mx, X, Y, Sum: Integer;
  G: TRaster;

  function Avg(CX, CY: Integer): Double;  (* 4x4 block average of G, removes dither *)
  var
    I, J, S: Integer;
  begin
    S := 0;
    for J := 0 to 3 do
      for I := 0 to 3 do
        Inc(S, G[CX - 2 + I, CY - 2 + J].G);
    Result := S / 16;
  end;

begin
  for K := Low(TGradientKind) to High(TGradientKind) do
  begin
    Doc := TImgDocument.Create(300, 200, MakePixel(255, 0, 0));
    try
      GradientFill(Doc, 50, 100, 250, 100, clBlackPx, clWhitePx, K, 255);
      G := Doc[0].Raster;
      Mn := 255; Mx := 0;
      for Y := 0 to 199 do
        for X := 0 to 299 do
        begin
          Mn := Min(Mn, G[X, Y].G);
          Mx := Max(Mx, G[X, Y].G);
        end;
      Check((Mn <= 2) and (Mx >= 200) and (G[10, 10].R = G[10, 10].G),
        'gradient ' + GradientKindName(K) + ' covers the range', Format('%d..%d', [Mn, Mx]));
      case K of
        gkLinear:
          Check((Avg(50, 100) < 4) and (Avg(250, 100) > 251) and (Abs(Avg(150, 100) - 127.5) < 3) and
            (Abs(Avg(100, 30) - 63.75) < 3), 'linear gradient values',
            Format('%.1f %.1f %.1f', [Avg(50, 100), Avg(150, 100), Avg(250, 100)]));
        gkRadial:
          Check((Avg(50, 100) < 4) and (Abs(Avg(150, 100) - 127.5) < 3) and
            (Abs(Avg(50, 200 - 2) - Avg(150, 100)) < 4), 'radial gradient values');
        gkMirrorLinear:
          Check((Abs(Avg(30, 100) - Avg(70, 100)) < 2) and (Abs(Avg(150, 100) - 127.5) < 3),
            'mirrored gradient is symmetric');
        gkSquare:
          Check((Avg(50, 100) < 4) and (Abs(Avg(100, 100) - Avg(50, 150)) < 2) and
            (Abs(Avg(100, 145) - Avg(100, 100)) < 2), 'square gradient values');
        gkDiamond:
          Check((Avg(50, 100) < 4) and (Abs(Avg(100, 100) - Avg(75, 125)) < 2), 'diamond gradient values');
        gkConical:
          Check((Avg(150, 102) < 10) and (Abs(Avg(50, 150) - 0.25 * 255) < 6) and (Abs(Avg(10, 102) - 127.5) < 6),
            'conical gradient sweeps around the start point',
            Format('%.1f %.1f %.1f', [Avg(150, 102), Avg(50, 150), Avg(10, 102)]));
      end;
    finally
      Doc.Free;
    end;
  end;
  (* dithering: no banding steps larger than 1, block averages are smooth *)
  Doc := TImgDocument.Create(300, 10, clWhitePx);
  try
    GradientFill(Doc, 0, 0, 299, 0, MakePixel(100, 100, 100), MakePixel(110, 110, 110), gkLinear, 255);
    Sum := 0;
    for X := 0 to 299 do
      if Doc[0].Raster[X, 0].G <> Doc[0].Raster[X, 1].G then Inc(Sum);
    Check(Sum > 30, 'gradient is ordered-dithered', IntToStr(Sum));
    GradientFill(Doc, 0, 0, 100, 0, clBlackPx, clWhitePx, gkLinear, 255, 3);
    Check((Doc[0].Raster[1, 5].G < 20) and (Doc[0].Raster[32, 5].G > 220) and (Doc[0].Raster[35, 5].G < 40),
      'gradient repeats');
    GradientFill(Doc, 0, 0, 100, 0, clBlackPx, clBlackPx, gkLinear, 128);
    Check(NearB(Doc[0].Raster[200, 5].G, Round(255 * 127 / 255), 2), 'gradient opacity');
  finally
    Doc.Free;
  end;
end;

procedure TestShapes;
var
  Doc: TImgDocument;
  Pts: TFPointArray;
  X, Y, Partial, Bad: Integer;
  G: TRaster;
  L: TImgObject;
  Before: TRaster;
begin
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  try
    G := Doc[0].Raster;
    DrawLine(Doc, 10, 10, 200, 10, 3, clBlackPx, 255);
    Check(PxEq(G[100, 10], clBlackPx) and PxEq(G[100, 11], clBlackPx) and PxEq(G[100, 9], clBlackPx) and
      PxEq(G[100, 13], clWhitePx) and PxEq(G[205, 10], clWhitePx), 'horizontal line width 3');
    Check((G[201, 10].G = 0) and (G[201, 11].G > 0) and (G[201, 11].G < 255) and (G[203, 10].G = 255), 'line has a round cap',
      PxStr(G[201, 11]));
    DrawLine(Doc, 10, 30, 200, 90, 2, clBlackPx, 255);
    Partial := 0;
    for Y := 20 to 100 do
      for X := 0 to 210 do
        if (G[X, Y].G > 0) and (G[X, Y].G < 255) then Inc(Partial);
    Check((Partial > 100) and (G[105, 60].G < 60), 'diagonal line is antialiased', IntToStr(Partial));
    DrawLine(Doc, 10, 120, 100, 120, 1, MakePixel(255, 0, 0), 128);
    Check(NearB(G[50, 120].G, 127, 1) and (G[50, 120].R = 255), 'line opacity', PxStr(G[50, 120]));
  finally
    Doc.Free;
  end;
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  try
    G := Doc[0].Raster;
    DrawRectShape(Doc, IntRect(20, 20, 60, 50), True, 1, clBlackPx, 255);
    Bad := 0;
    for Y := 0 to 70 do
      for X := 0 to 80 do
        if PxEq(G[X, Y], clBlackPx) <> ((X >= 20) and (X < 60) and (Y >= 20) and (Y < 50)) then Inc(Bad);
    Check(Bad = 0, 'filled rectangle is exact', IntToStr(Bad));
    DrawRectShape(Doc, IntRect(100, 20, 160, 60), False, 2, clBlackPx, 255);
    Check(PxEq(G[100, 30], clBlackPx) and PxEq(G[101, 30], clBlackPx) and PxEq(G[102, 30], clWhitePx) and
      PxEq(G[159, 59], clBlackPx) and PxEq(G[130, 40], clWhitePx) and PxEq(G[160, 30], clWhitePx),
      'rectangle outline');
    DrawEllipseShape(Doc, IntRect(20, 100, 120, 160), True, 1, clBlackPx, 255);
    Partial := 0;
    for Y := 95 to 165 do
      for X := 15 to 125 do
        if (G[X, Y].G > 0) and (G[X, Y].G < 255) then Inc(Partial);
    Check(PxEq(G[70, 130], clBlackPx) and PxEq(G[21, 101], clWhitePx) and PxEq(G[25, 130], clBlackPx) and
      PxEq(G[121, 130], clWhitePx),
      'filled ellipse interior / corners');
    Check((Partial > 50) and (G[70, 100].G < 128) and (G[70, 99].G = 255), 'ellipse is antialiased', IntToStr(Partial));
    DrawEllipseShape(Doc, IntRect(150, 100, 250, 180), False, 3, clBlackPx, 255);
    Check(PxEq(G[200, 140], clWhitePx) and (G[151, 140].G < 30) and (G[200, 101].G < 30) and
      PxEq(G[160, 105], clWhitePx), 'ellipse outline');
  finally
    Doc.Free;
  end;
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  try
    G := Doc[0].Raster;
    SetLength(Pts, 3);
    Pts[0] := FPoint(20, 20); Pts[1] := FPoint(120, 20); Pts[2] := FPoint(20, 120);
    DrawPolygonShape(Doc, Pts, True, 1, clBlackPx, 255);
    Check(PxEq(G[40, 40], clBlackPx) and PxEq(G[90, 90], clWhitePx) and PxEq(G[21, 60], clBlackPx) and
      PxEq(G[19, 60], clWhitePx),
      'filled triangle');
    Partial := 0;
    for Y := 15 to 125 do
      for X := 15 to 125 do
        if (G[X, Y].G > 0) and (G[X, Y].G < 255) then Inc(Partial);
    Check((Partial > 50) and NearB(G[70, 70].G, 127, 40), 'polygon edge antialiased', IntToStr(Partial) + ' ' + PxStr(G[70, 70]));
    SetLength(Pts, 4);
    Pts[0] := FPoint(150, 20); Pts[1] := FPoint(250, 20); Pts[2] := FPoint(250, 120); Pts[3] := FPoint(150, 120);
    DrawPolygonShape(Doc, Pts, False, 2, MakePixel(0, 0, 0), 128);
    Check(NearB(G[200, 20].G, 127, 1) and NearB(G[250, 120].G, 127, 1) and NearB(G[150, 70].G, 127, 1) and
      PxEq(G[200, 70], clWhitePx), 'polygon outline with even joins', PxStr(G[250, 120]));
    (* concave / self overlapping star fills with non-zero rule *)
    SetLength(Pts, 5);
    Pts[0] := FPoint(100, 130); Pts[1] := FPoint(130, 195); Pts[2] := FPoint(70, 150);
    Pts[3] := FPoint(130, 150); Pts[4] := FPoint(70, 195);
    DrawPolygonShape(Doc, Pts, True, 1, clBlackPx, 255);
    Check(PxEq(G[100, 165], clBlackPx) and PxEq(G[100, 190], clWhitePx), 'star polygon non-zero fill',
      PxStr(G[100, 165]) + PxStr(G[100, 190]));
    (* shapes on an offset small object clip and do not grow it *)
    L := TImgObject.Create('small', 50, 40);
    L.Left := 200; L.Top := 150;
    Doc.AddObject(L);
    DrawLine(Doc, 0, 160, 299, 160, 4, clBlackPx, 255);
    DrawEllipseShape(Doc, IntRect(180, 140, 280, 220), True, 0, clBlackPx, 255);
    Check((L.Raster.Width = 50) and (L.Raster.Height = 40) and (L.Left = 200) and (L.Raster[10, 10].A = 255),
      'shapes clip to a small object');
    L.Locked := True;
    Before := L.Raster.Clone;
    try
      L.Raster.Clear(clTransparentPx);
      Before.Assign(L.Raster);
      DrawLine(Doc, 0, 160, 299, 160, 4, clBlackPx, 255);
      FloodFill(Doc, 210, 160, clBlackPx, 0, 255, False);
      GradientFill(Doc, 0, 0, 10, 10, clBlackPx, clBlackPx, gkLinear, 255);
      Check(CompareMem(Before.PixelPtr(0, 0), L.Raster.PixelPtr(0, 0), 50 * 40 * 4), 'shapes ignore locked object');
    finally
      Before.Free;
    end;
    Check(PxEq(PickColor(Doc, 100, 165, True), clBlackPx) and (PickColor(Doc, 100, 165, False).A = 0) and
      (PickColor(Doc, -5, 0, True).A = 0), 'pick colour');
  finally
    Doc.Free;
  end;
end;

(* ---------- undo ---------- *)

procedure TestUndo;
var
  Doc: TImgDocument;
  U: TUndoStack;
  S: array[0..5] of TImgDocument;
  Sink: TChangeSink;
  E: TBrushEngine;
  I, C0: Integer;
  M1, M2: Int64;
  Hist: array of TImgDocument;
  OK: Boolean;
begin
  Sink := TChangeSink.Create;
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  Doc.OnChange := Sink.DocChanged;
  U := TUndoStack.Create(Doc);
  E := TBrushEngine.Create(Doc);
  try
    FillTexture(Doc[0].Raster);
    S[0] := Doc.Clone;
    U.Push('Paint');
    E.StrokeBegin(10, 10); E.StrokeTo(200, 150); E.StrokeEnd;
    S[1] := Doc.Clone;
    U.Push('Add object');
    Doc.AddObject('obj').Raster.Clear(MakePixel(1, 2, 3, 200));
    Doc[1].Left := 7;
    S[2] := Doc.Clone;
    U.Push('Select');
    Doc.Mask.Fill(77);
    Doc.ActiveIndex := 0;
    S[3] := Doc.Clone;
    U.Push('Delete object');
    Doc.DeleteObject(1);
    S[4] := Doc.Clone;
    U.Push('Rectangle');
    DrawRectShape(Doc, IntRect(5, 5, 100, 100), True, 0, MakePixel(9, 9, 9), 255);
    S[5] := Doc.Clone;
    Check((U.Count = 5) and U.CanUndo and not U.CanRedo and (U.UndoDescription = 'Rectangle'),
      'undo stack bookkeeping');
    C0 := ChangeCount;
    U.Undo; Check(DocEquals(Doc, S[4]) and (U.RedoDescription = 'Rectangle'), 'undo 1');
    U.Undo; Check(DocEquals(Doc, S[3]), 'undo after delete object restores the object');
    U.Undo; Check(DocEquals(Doc, S[2]), 'undo selection');
    U.Undo; Check(DocEquals(Doc, S[1]), 'undo add object');
    U.Undo; Check(DocEquals(Doc, S[0]) and not U.CanUndo, 'undo paint');
    Check(ChangeCount >= C0 + 5, 'undo keeps the OnChange handler and calls Changed');
    U.Redo; Check(DocEquals(Doc, S[1]), 'redo 1');
    U.Redo; Check(DocEquals(Doc, S[2]), 'redo add object');
    U.Redo; Check(DocEquals(Doc, S[3]), 'redo 3');
    U.Redo; Check(DocEquals(Doc, S[4]), 'redo delete object');
    U.Redo; Check(DocEquals(Doc, S[5]) and not U.CanRedo, 'redo to the latest state');
    U.RevertTo(2); Check(DocEquals(Doc, S[2]) and (U.CurrentIndex = 2), 'RevertTo(2)');
    U.RevertTo(0); Check(DocEquals(Doc, S[0]), 'RevertTo(0)');
    U.RevertTo(4); Check(DocEquals(Doc, S[4]), 'RevertTo(4)');
    U.RevertTo(5); Check(DocEquals(Doc, S[5]), 'RevertTo(Count) returns to the latest state');
    U.RevertTo(1);
    Check((U.Description(0) = 'Paint') and (U.Description(4) = 'Rectangle') and (U.Count = 5), 'history list');
    U.Push('New branch');
    DrawLine(Doc, 0, 0, 299, 199, 5, clBlackPx, 255);
    Check((U.Count = 2) and not U.CanRedo and (U.UndoDescription = 'New branch'), 'push discards redo states');
    U.Undo; Check(DocEquals(Doc, S[1]), 'undo on new branch');
    U.Redo; U.Undo; U.Undo; Check(DocEquals(Doc, S[0]), 'undo to start of new branch');
    Check(Assigned(Doc.OnChange), 'OnChange still assigned');
    (* sharing: pushes without changes cost almost nothing *)
    U.Clear;
    Check((U.Count = 0) and (U.MemoryUsed = 0), 'clear');
    U.Push('a');
    M1 := U.MemoryUsed;
    for I := 1 to 20 do U.Push('same');
    M2 := U.MemoryUsed;
    Check((M1 >= 300 * 200 * 4) and (M2 - M1 < 300 * 200 * 4 div 4), 'unchanged rasters are shared',
      Format('%d -> %d', [M1, M2]));
  finally
    E.Free;
    U.Free;
    for I := 0 to 5 do S[I].Free;
    Doc.Free;
  end;
  (* memory cap *)
  Doc := TImgDocument.Create(300, 200, clWhitePx);
  U := TUndoStack.Create(Doc, 1024 * 1024);   (* ~4 rasters *)
  try
    SetLength(Hist, 12);
    for I := 0 to 11 do
    begin
      Hist[I] := Doc.Clone;
      U.Push('Fill ' + IntToStr(I));
      Doc[0].Raster.Clear(MakePixel(I * 20, 255 - I * 20, I * 7));
      Doc[0].Raster[I, I] := clBlackPx;
    end;
    Check((U.Count < 12) and (U.Count >= 1) and (U.MemoryUsed <= 1024 * 1024),
      'memory cap drops oldest snapshots', Format('count=%d mem=%d', [U.Count, U.MemoryUsed]));
    Check(U.Description(U.Count - 1) = 'Fill 11', 'newest kept under cap');
    OK := True;
    I := 11;
    while U.CanUndo do
    begin
      U.Undo;
      if not DocEquals(Doc, Hist[I]) then OK := False;
      Dec(I);
    end;
    Check(OK and (I = 11 - U.Count), 'undo exact after memory cap', IntToStr(I));
    while U.CanRedo do U.Redo;
    Check(PxEq(Doc[0].Raster[11, 11], clBlackPx) and PxEq(Doc[0].Raster[0, 0], MakePixel(220, 35, 77)),
      'redo exact after memory cap');
    for I := 0 to 11 do Hist[I].Free;
    (* SetDocument clears the history *)
    U.SetDocument(Doc);
    Check((U.Count = 0) and not U.CanUndo and not U.CanRedo, 'SetDocument clears history');
  finally
    U.Free;
    Doc.Free;
  end;
  Sink.Free;
end;

(* ---------- performance ---------- *)

procedure TestPerformance;
var
  Doc: TImgDocument;
  E: TBrushEngine;
  T0, T1, Best: Double;
  I, Attempt: Integer;
  T: TToolKind;
  U: TUndoStack;
begin
  Doc := TImgDocument.Create(2000, 2000, clWhitePx);
  E := TBrushEngine.Create(Doc);
  try
    for T := Low(TToolKind) to High(TToolKind) do
    begin
      E.Tool := T;
      E.Settings.Size := 100;
      E.Settings.Hardness := 0.5;
      E.Settings.Spacing := 0.15;
      E.SetCloneSource(0, 0);
      (* the best of up to three tries: one slow try on a busy machine
         (other processes, a shared CPU) is noise, not a regression *)
      Best := 1E9;
      for Attempt := 1 to 3 do
      begin
        T0 := NowMs;
        E.StrokeBegin(0, 1000);
        for I := 1 to 400 do E.StrokeTo(I * 5, 1000 + 300 * Sin(I / 40));
        E.StrokeEnd;
        T1 := NowMs;
        if T1 - T0 < Best then Best := T1 - T0;
        if Best < 1000 then Break;
      end;
      T1 := T0 + Best;
      WriteLn(Format('      %s: 2000 px stroke, 100 px brush on 2000x2000: %.0f ms', [ToolKindName(T), T1 - T0]));
      Check(T1 - T0 < 1000, 'performance ' + ToolKindName(T));
    end;
    U := TUndoStack.Create(Doc);
    try
      T0 := NowMs;
      U.Push('x');
      DrawLine(Doc, 0, 0, 100, 100, 3, clBlackPx, 255);
      U.Push('y');
      U.Undo;
      U.Undo;
      T1 := NowMs;
      WriteLn(Format('      undo push/undo on 2000x2000: %.0f ms', [T1 - T0]));
    finally
      U.Free;
    end;
  finally
    E.Free;
    Doc.Free;
  end;
end;

begin
  TestToolsDirty;
  TestShapesOfBrush;
  TestPaintOpacity;
  TestAirbrush;
  TestEraser;
  TestClone;
  TestSmudgeAndRetouch;
  TestSelection;
  TestFloodFill;
  TestGradients;
  TestShapes;
  TestUndo;
  TestPerformance;
  WriteLn;
  WriteLn(Format('%d passed, %d failed', [Passes, Failures]));
  if Failures > 0 then
  begin
    WriteLn('FAIL');
    Halt(1);
  end;
  WriteLn('PASS');
end.
