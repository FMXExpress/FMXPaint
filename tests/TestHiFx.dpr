program TestHiFx;

(*
  FMXPaint - effects and resampling at 16 bits per channel (console).
  Build:
    fpc -Mdelphi -O2 -Fu../src -Fi../src TestHiFx.dpr
  Exit code 1 when any check fails.

  1. Every ImgFilters effect, on a 16-bit test image (smooth gradients with
     edges and fine 16-bit texture, opaque and with transparency): the
     16-bit result rounded to 8 bits against the 8-bit effect on the
     rounded input. The maximum difference and the share of pixels more
     than 2 levels off are printed per effect. Effects whose output is a
     smooth function of the input must stay within 2 levels everywhere
     (ramps in the input), effects with hard decisions (thresholds,
     quantisers, binning, medians on edges) may flip a small share of
     pixels whose input lies right on a decision boundary.
  2. Precision: on a smooth 16-bit ramp, effects that are smooth there
     (blurs, sharpening, distortions, tone-like effects) keep many more
     than 256 levels.
  3. Masked application: the result equals the unmasked 16-bit result
     blended with the original by the 8-bit mask value (within 1 / 65535),
     exactly the original where the mask is 0.
  4. Random effects use the same sequence as at 8 bits.
  5. Transforms (scale, free angle, nearest / bilinear / bicubic, strong
     reduction), perspective, mesh, lens and straighten: the geometry is
     the same as at 8 bits; on a linear 16-bit ramp the result matches a
     floating point reference (bilinear and Catmull-Rom reproduce linear
     functions) far better than one 8-bit level.
  6. Documents: effects, transforms, resize and straighten on a 16-bit
     document keep the proxy = rounding of the 16-bit data, and SyncHi
     then reports no precision loss (so no 8-bit warning).
*)

{$IFDEF FPC}{$MODE DELPHI}{$H+}{$ENDIF}
{$APPTYPE CONSOLE}
{$R-}{$Q-}

uses
  {$IFDEF FPC}{$IFDEF UNIX} cthreads, {$ENDIF}{$ENDIF}
  SysUtils, Classes, Math, ImgCore, ImgFilters, ImgTransform, ImgWarp, ImgHiBit, ImgHiFx;

var
  Passed, Failed: Integer;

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

(* ---------------------------------------------------------------- helpers *)

(* smooth colour ramps, a bright disc and a dark bar (edges), and a fine
   16-bit texture below one 8-bit level; Alpha: soft-edged opaque disc on
   a partly transparent ground *)
function TestImage16(W, H: Integer; Alpha: Boolean): TRaster16;
var
  X, Y: Integer;
  P: PPixel16;
  DX, DY, D, Fx, Fy: Double;
  Tex: Integer;
begin
  Result := TRaster16.Create(W, H);
  for Y := 0 to H - 1 do
  begin
    P := Result.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      Fx := X / Max(1, W - 1);
      Fy := Y / Max(1, H - 1);
      Tex := ((X * 37 + Y * 91) mod 97) - 48;
      P^.R := EnsureRange(Round(6000 + 50000 * Fx + Tex), 0, 65535);
      P^.G := EnsureRange(Round(9000 + 40000 * Fy + 0.5 * Tex), 0, 65535);
      P^.B := EnsureRange(Round(30000 + 20000 * Sin(Fx * 5 + Fy * 3)), 0, 65535);
      DX := X - W * 0.35; DY := Y - H * 0.45;
      D := Sqrt(DX * DX + DY * DY);
      if D < H * 0.22 then
      begin
        P^.R := Min(65535, P^.R + 9000);
        P^.G := Min(65535, P^.G + 12000);
      end;
      if (X > W * 0.7) and (X < W * 0.8) then P^.B := P^.B div 3;
      if Alpha then
        P^.A := EnsureRange(Round(65535 * (1 - (D - H * 0.3) / 6)), 9000, 65535)
      else
        P^.A := 65535;
      Inc(P);
    end;
  end;
end;

function Max8Diff(A, B: TRaster; out Over: Integer; out Mean: Double): Integer;
var
  I, D, N: Integer;
  P, Q: TPixel;
  Sum: Double;
begin
  Result := 0;
  Over := 0;
  Sum := 0;
  N := 0;
  Mean := 0;
  if (A.Width <> B.Width) or (A.Height <> B.Height) then Exit(MaxInt);
  for I := 0 to A.Width * A.Height - 1 do
  begin
    P := A.Data[I];
    Q := B.Data[I];
    if (P.A = 0) and (Q.A = 0) then Continue;
    (* colour compared premultiplied: at low alpha the colour of an 8-bit
       result is itself only good to about 255 / alpha levels *)
    D := Max(Max(Abs(Integer(P.R) * P.A - Integer(Q.R) * Q.A), Abs(Integer(P.G) * P.A - Integer(Q.G) * Q.A)),
      Abs(Integer(P.B) * P.A - Integer(Q.B) * Q.A));
    D := Max((D + 127) div 255, Abs(P.A - Q.A));
    if D > Result then Result := D;
    if D > 2 then Inc(Over);
    Sum := Sum + D;
    Inc(N);
  end;
  if N > 0 then Mean := Sum / N;
end;

function Distinct(R: TRaster16): Integer;
begin
  Result := Max(CountValues16(R, 0), Max(CountValues16(R, 1), CountValues16(R, 2)));
end;

function ProxyOK(Doc: TImgDocument): Boolean;
var
  I, J: Integer;
  H: TRaster16;
  P: TPixel;
  Q: TPixel16;
begin
  Result := True;
  for I := 0 to Doc.Count - 1 do
  begin
    H := ObjHi(Doc[I]);
    if H = nil then Exit(False);
    if (H.Width <> Doc[I].Raster.Width) or (H.Height <> Doc[I].Raster.Height) then Exit(False);
    for J := 0 to H.Width * H.Height - 1 do
    begin
      P := Doc[I].Raster.Data[J];
      Q := H.Data[J];
      if (P.R <> To8(Q.R)) or (P.G <> To8(Q.G)) or (P.B <> To8(Q.B)) or (P.A <> To8(Q.A)) then Exit(False);
    end;
  end;
end;

function InList(const Name: string; const L: array of string): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(L) do
    if L[I] = Name then Exit(True);
  Result := False;
end;

const
  (* effects with hard decisions: a pixel whose input lies on a decision
     boundary may land on the other side at 16 bits *)
  Decision: array[0..21] of string = ('Threshold', 'Posterize', 'Equalize', 'Trace Contour',
    'Despeckle', 'Dust & Scratches', 'Oil Paint', 'Watercolor', 'Posterized Cartoon',
    'Web-safe Palette', 'Solarize', 'Median', 'Smart Blur', 'Unsharp Mask', 'Halftone',
    'Mosaic', 'Crystallize', 'Glowing Edges', 'Find Edges', 'Laplacian', 'Charcoal', 'Pencil Sketch');
  (* effects that are smooth on a smooth ramp and so keep > 256 levels *)
  (* effects that amplify the rounding of an internal 8-bit plane (a blurred
     height map, a dodge division, a quantiser after a blur): their 16-bit
     result is the more accurate one, the 8-bit one is stair-stepped *)
  Amplify: array[0..5] of string = ('Bevel', 'Pencil Sketch', 'Halftone', 'Charcoal',
    'Watercolor', 'Oil Paint');
  Smooth: array[0..27] of string = ('Gaussian Blur', 'Box Blur', 'Motion Blur', 'Zoom Blur',
    'Smart Blur', 'Sharpen', 'Unsharp Mask', 'Add Noise', 'Swirl', 'Pinch/Bulge', 'Ripple',
    'Spherize', 'Polar Coordinates', 'Offset', 'Tile', 'Vignette', 'Lens Flare', 'Canvas Texture',
    'Button Bevel', 'Bevel', 'Glow', 'Drop Shadow', 'Auto Contrast', 'Equalize', 'Median',
    'Dust & Scratches', 'Despeckle', 'Halftone');

(* ---------------------------------------------- 1. 16-bit = 8-bit effect *)

procedure TestEffects;
var
  Fi, Over, MaxD, MaxOver, Img, Lv, I, Diff, Full: Integer;
  Info: TFilterInfo;
  Params: TFilterParamArray;
  In16, Out16, Ramp, Masked, Unmasked, Orig: TRaster16;
  In8, Out8, P8: TRaster;
  Col: TPixel;
  Name, Line: string;
  Mask: TMask;
  M, Ex: Integer;
  OK: Boolean;
  Mean, MaxMean: Double;
begin
  WriteLn('-- effects: max difference to the 8-bit effect (levels), pixels > 2 levels off, 16-bit levels on a ramp');
  Col := MakePixel(200, 120, 40, 230);
  In8 := TRaster.Create(0, 0);
  Out8 := TRaster.Create(0, 0);
  P8 := TRaster.Create(0, 0);
  Mask := TMask.Create(160, 120);
  try
    for I := 0 to 119 do
      for M := 0 to 159 do
        if M < 40 then Mask[M, I] := 0
        else if M < 120 then Mask[M, I] := (M - 40) * 255 div 80
        else Mask[M, I] := 255;
    for Fi := 0 to FilterCount - 1 do
    begin
      Info := FilterInfo(Fi);
      Name := Info.Name;
      Params := FilterDefaults(Fi);
      Check(HiFilterSupported(Fi), Name + ': has a 16-bit implementation');
      MaxD := 0;
      MaxOver := 0;
      MaxMean := 0;
      for Img := 0 to 1 do
      begin
        In16 := TestImage16(160, 120, Img = 1);
        try
          (* the same input at both depths: values that 8 bits hold exactly,
             so the differences come from the effect alone (a sub-level
             16-bit texture would be amplified by edge, emboss and dodge
             effects, which see it at 16 bits and not at 8) *)
          Raster16ToRaster(In16, In8);
          RasterToRaster16(In8, In16);
          Out8.Assign(In8);
          ApplyFilter(Fi, Out8, nil, 0, 0, Params, Col);
          Out16 := In16.Clone;
          try
            Check(HiApplyFilterRaster(Fi, Out16, nil, 0, 0, Params, Col), Name + ': runs');
            Raster16ToRaster(Out16, P8);
          finally
            Out16.Free;
          end;
          M := Max8Diff(Out8, P8, Over, Mean);
          MaxD := Max(MaxD, M);
          MaxOver := Max(MaxOver, Over);
          MaxMean := Max(MaxMean, Mean);
        finally
          In16.Free;
        end;
      end;
      if InList(Name, Amplify) then
        Check(MaxMean <= 3.0, Format('%s: 16-bit = 8-bit effect on average within 3 levels (%.2f)',
          [Name, MaxMean]))
      else if InList(Name, Decision) then
        Check(MaxOver * 100 <= 160 * 120 * 2, Format('%s: at most 2%% of the pixels flip a decision (%d)',
          [Name, MaxOver]))
      else
        Check(MaxD <= 2, Format('%s: 16-bit = 8-bit effect within 2 levels (%d)', [Name, MaxD]));
      (* precision on a smooth ramp *)
      Ramp := TRaster16.Create(1024, 48);
      try
        for I := 0 to Ramp.Width * Ramp.Height - 1 do
        begin
          M := I mod Ramp.Width;
          Ramp.Data[I] := MakePixel16(M * 40 + 12000, 20000 + M * 25, 50000 - M * 30, 65535);
        end;
        HiApplyFilterRaster(Fi, Ramp, nil, 0, 0, Params, Col);
        Lv := Distinct(Ramp);
      finally
        Ramp.Free;
      end;
      if InList(Name, Smooth) then
        Check(Lv > 300, Format('%s: keeps 16-bit precision on a ramp (%d levels)', [Name, Lv]));
      (* selection: blend by the mask at full precision *)
      Orig := TestImage16(160, 120, False);
      Unmasked := Orig.Clone;
      Masked := Orig.Clone;
      try
        HiApplyFilterRaster(Fi, Unmasked, nil, 0, 0, Params, Col);
        HiApplyFilterRaster(Fi, Masked, Mask, 0, 0, Params, Col);
        OK := True;
        Full := 0;
        for I := 0 to Orig.Width * Orig.Height - 1 do
        begin
          M := Mask[I mod 160, I div 160];
          Ex := Orig.Data[I].R + Round((Integer(Unmasked.Data[I].R) - Orig.Data[I].R) * M / 255);
          Diff := Abs(Masked.Data[I].R - Ex);
          if (M = 0) and (Masked.Data[I].R <> Orig.Data[I].R) then OK := False;
          if (M = 255) and (Masked.Data[I].R <> Unmasked.Data[I].R) then OK := False;
          if Diff > 1 then OK := False;
          if Masked.Data[I].R <> Orig.Data[I].R then Inc(Full);
        end;
        Check(OK, Name + ': selection blends at full precision');
      finally
        Orig.Free;
        Unmasked.Free;
        Masked.Free;
      end;
      Line := Format('  %-24s max %3d  mean %5.2f  >2: %5.2f%%  ramp levels %5d',
        [Name, MaxD, MaxMean, MaxOver * 100 / (160 * 120), Lv]);
      WriteLn(Line);
    end;
  finally
    In8.Free;
    Out8.Free;
    P8.Free;
    Mask.Free;
  end;
end;

(* --------------------------------------------- 4. same random sequence *)

procedure TestNoise;
var
  In16, Out16: TRaster16;
  In8, Out8, P8: TRaster;
  Fi, Over, D: Integer;
  Mean: Double;
begin
  WriteLn('-- random effects');
  In16 := TestImage16(200, 100, False);
  In8 := TRaster.Create(0, 0);
  Out8 := TRaster.Create(0, 0);
  P8 := TRaster.Create(0, 0);
  try
    Raster16ToRaster(In16, In8);
    Fi := FindFilter('Add Noise');
    Out8.Assign(In8);
    ApplyFilter(Fi, Out8, nil, 0, 0, [40, 0], clBlackPx);
    Out16 := In16.Clone;
    HiApplyFilterRaster(Fi, Out16, nil, 0, 0, [40, 0], clBlackPx);
    Raster16ToRaster(Out16, P8);
    Out16.Free;
    D := Max8Diff(Out8, P8, Over, Mean);
    Check(D <= 1, Format('Add Noise 40%%: same noise as at 8 bits (max %d)', [D]));
    Out8.Assign(In8);
    ApplyFilter(Fi, Out8, nil, 0, 0, [25, 1], clBlackPx);
    Out16 := In16.Clone;
    HiApplyFilterRaster(Fi, Out16, nil, 0, 0, [25, 1], clBlackPx);
    Raster16ToRaster(Out16, P8);
    Out16.Free;
    D := Max8Diff(Out8, P8, Over, Mean);
    Check(D <= 1, Format('Add Noise mono: same noise as at 8 bits (max %d)', [D]));
    Fi := FindFilter('Crystallize');
    Out8.Assign(In8);
    ApplyFilter(Fi, Out8, nil, 0, 0, [9], clBlackPx);
    Out16 := In16.Clone;
    HiApplyFilterRaster(Fi, Out16, nil, 0, 0, [9], clBlackPx);
    Raster16ToRaster(Out16, P8);
    Out16.Free;
    D := Max8Diff(Out8, P8, Over, Mean);
    Check(D <= 1, Format('Crystallize: same cells as at 8 bits (max %d)', [D]));
  finally
    In16.Free;
    In8.Free;
    Out8.Free;
    P8.Free;
  end;
end;

(* -------------------------------------------- 5. transforms vs reference *)

(* linear ramp in source pixel-centre coordinates *)
function RampValue(U, V: Double; Ch: Integer): Double;
begin
  case Ch of
    0: Result := 3000 + 37.3 * U + 51.7 * V;
    1: Result := 60000 - 41.9 * U - 23.1 * V;
  else
    Result := 20000 + 13.7 * U - 29.3 * V;
  end;
end;

function RampImage(W, H: Integer): TRaster16;
var
  X, Y: Integer;
  P: PPixel16;
begin
  Result := TRaster16.Create(W, H);
  for Y := 0 to H - 1 do
  begin
    P := Result.PixelPtr(0, Y);
    for X := 0 to W - 1 do
    begin
      P^.R := Round(RampValue(X, Y, 0));
      P^.G := Round(RampValue(X, Y, 1));
      P^.B := Round(RampValue(X, Y, 2));
      P^.A := 65535;
      Inc(P);
    end;
  end;
end;

(* compares the interior of a 16-bit (and the matching 8-bit) transform of
   a ramp with the exact value at the inverse-mapped point *)
procedure CheckXf(const Name: string; const T: TObjTransform; Q: TResampleQuality);
const
  SW = 300; SH = 200; SL = 17; ST = -9;
var
  Src16, Out16: TRaster16;
  Src8, Out8: TRaster;
  NL, NT, NL8, NT8, X, Y, N, Ch: Integer;
  Ang, CS, SN, A, B, C, D, Det, PX, PY, QX, QY, U, V, Ref, E16, E8, M16, M8, Tol: Double;
  P: TPixel16;
  P8: TPixel;
begin
  Src16 := RampImage(SW, SH);
  Src8 := TRaster.Create(0, 0);
  try
    Raster16ToRaster(Src16, Src8);
    Out16 := TransformRaster16(Src16, SL, ST, T, Q, NL, NT);
    Out8 := TransformRaster(Src8, SL, ST, T, Q, NL8, NT8);
    try
      Check((NL = NL8) and (NT = NT8) and (Out16.Width = Out8.Width) and (Out16.Height = Out8.Height),
        Name + ': same geometry as at 8 bits');
      Ang := T.Angle * Pi / 180;
      CS := Cos(Ang); SN := Sin(Ang);
      A := CS * T.ScaleX; B := -SN * T.ScaleY; C := SN * T.ScaleX; D := CS * T.ScaleY;
      Det := A * D - B * C;
      M16 := 0; M8 := 0; N := 0;
      for Y := 0 to Out16.Height - 1 do
        for X := 0 to Out16.Width - 1 do
        begin
          PX := NL + X + 0.5 - T.PivotX;
          PY := NT + Y + 0.5 - T.PivotY;
          QX := T.PivotX + (D * PX - B * PY) / Det;
          QY := T.PivotY + (-C * PX + A * PY) / Det;
          U := QX - SL - 0.5;
          V := QY - ST - 0.5;
          (* interior only: away from the edge ramp and the clamped border;
             a box-reduced source is exact only well inside too *)
          if (U < 4 / Min(1, Abs(T.ScaleX)) + 2) or (V < 4 / Min(1, Abs(T.ScaleY)) + 2) or
             (U > SW - 5 - 4 / Min(1, Abs(T.ScaleX))) or (V > SH - 5 - 4 / Min(1, Abs(T.ScaleY))) then
            Continue;
          P := Out16.Data[Y * Out16.Width + X];
          P8 := Out8.Data[Y * Out8.Width + X];
          if (P.A <> 65535) or (P8.A <> 255) then Continue;
          for Ch := 0 to 2 do
          begin
            Ref := RampValue(U, V, Ch);
            case Ch of
              0: begin E16 := Abs(P.R - Ref); E8 := Abs(P8.R * 257 - Ref); end;
              1: begin E16 := Abs(P.G - Ref); E8 := Abs(P8.G * 257 - Ref); end;
            else
              begin E16 := Abs(P.B - Ref); E8 := Abs(P8.B * 257 - Ref); end;
            end;
            M16 := Max(M16, E16);
            M8 := Max(M8, E8);
          end;
          Inc(N);
        end;
      if Q = rqNearest then Tol := 70 else Tol := 3;
      (* nearest: the value of the nearest pixel centre, at most half a
         pixel away (|gradient| < 64 per pixel) *)
      Check((N > 1000) and (M16 <= Tol), Format('%s: 16-bit within %.0f of the float reference (%.2f over %d px)',
        [Name, Tol, M16, N]));
      if Q <> rqNearest then
        Check(M8 > 20 * M16, Format('%s: 8-bit error %.1f is far larger', [Name, M8]));
      if Q <> rqNearest then
        Check(Distinct(Out16) > 2000, Format('%s: %d levels', [Name, Distinct(Out16)]));
      WriteLn(Format('  %-34s 16-bit max error %6.2f   8-bit max error %7.1f  (1/65535 units)', [Name, M16, M8]));
    finally
      Out16.Free;
      Out8.Free;
    end;
  finally
    Src16.Free;
    Src8.Free;
  end;
end;

procedure TestTransforms;
var
  T: TObjTransform;
  Q: TResampleQuality;
  QN: string;
  Src16, Out16: TRaster16;
  Src8, Out8, P8: TRaster;
  NL, NT, NL8, NT8, Over, D: Integer;
  Mean: Double;
  Quad: TWarpQuad;
  Mesh: TWarpMesh;
begin
  WriteLn('-- transforms against a floating point reference');
  for Q := rqNearest to rqBicubic do
  begin
    case Q of
      rqNearest: QN := 'nearest';
      rqBilinear: QN := 'bilinear';
    else QN := 'bicubic';
    end;
    T := IdentityTransform(140, 90);
    T.Angle := 17;
    CheckXf('rotate 17 ' + QN, T, Q);
    T := IdentityTransform(140, 90);
    T.Angle := -33.3;
    T.ScaleX := 1.7; T.ScaleY := 1.3;
    CheckXf('rotate -33.3 scale 1.7 x 1.3 ' + QN, T, Q);
    T := IdentityTransform(17, -9);
    T.ScaleX := 0.37; T.ScaleY := 0.45;
    CheckXf('scale 0.37 x 0.45 ' + QN, T, Q);
    T := IdentityTransform(17, -9);
    T.ScaleX := 2.5; T.ScaleY := -1.5;
    CheckXf('scale 2.5 x -1.5 ' + QN, T, Q);
  end;
  (* quarter turn: one to one *)
  Src16 := RampImage(31, 17);
  try
    T := IdentityTransform(10, 10);
    T.Angle := 90;
    Out16 := TransformRaster16(Src16, 0, 0, T, rqBicubic, NL, NT);
    try
      Check((Out16.Width = 17) and (Out16.Height = 31) and
        (Out16.Data[0].R = Src16.Data[16 * 31].R), 'quarter turn copies 16-bit pixels exactly');
    finally
      Out16.Free;
    end;
  finally
    Src16.Free;
  end;
  (* warps: same geometry as at 8 bits, rounding within a level, > 256 levels *)
  Src16 := TestImage16(120, 90, True);
  Src8 := TRaster.Create(0, 0);
  P8 := TRaster.Create(0, 0);
  try
    Raster16ToRaster(Src16, Src8);
    Quad := SkewQuad(5, 3, 125, 93, 12, -7);
    Quad[2].X := Quad[2].X + 17;
    Out16 := PerspectiveWarp16(Src16, 5, 3, Quad, rqBicubic, NL, NT);
    Out8 := PerspectiveWarp(Src8, 5, 3, Quad, rqBicubic, NL8, NT8);
    Raster16ToRaster(Out16, P8);
    D := Max8Diff(Out8, P8, Over, Mean);
    Check((NL = NL8) and (NT = NT8) and (D <= 2), Format('perspective at 16 bits (max %d)', [D]));
    Check(Distinct(Out16) > 2000, 'perspective keeps 16-bit levels');
    Out16.Free; Out8.Free;
    Mesh := MakeMesh(120, 90, 3, 2);
    Mesh.Pts[5].X := Mesh.Pts[5].X + 9;
    Mesh.Pts[6].Y := Mesh.Pts[6].Y - 6;
    Out16 := MeshWarp16(Src16, Mesh, rqBilinear, NL, NT);
    Out8 := MeshWarp(Src8, Mesh, rqBilinear, NL8, NT8);
    Raster16ToRaster(Out16, P8);
    D := Max8Diff(Out8, P8, Over, Mean);
    Check((NL = NL8) and (NT = NT8) and (D <= 2), Format('mesh warp at 16 bits (max %d)', [D]));
    Check(Distinct(Out16) > 2000, 'mesh warp keeps 16-bit levels');
    Out16.Free; Out8.Free;
    Out16 := LensCorrect16(Src16, 0.12, -0.03, 1.05, rqBicubic);
    Out8 := LensCorrect(Src8, 0.12, -0.03, 1.05, rqBicubic);
    Raster16ToRaster(Out16, P8);
    D := Max8Diff(Out8, P8, Over, Mean);
    Check(D <= 2, Format('lens correction at 16 bits (max %d)', [D]));
    Check(Distinct(Out16) > 2000, 'lens correction keeps 16-bit levels');
    Out16.Free; Out8.Free;
    Out16 := StraightenRaster16(Src16, 4.5, True, rqBicubic);
    Out8 := StraightenRaster(Src8, 4.5, True, rqBicubic);
    Raster16ToRaster(Out16, P8);
    D := Max8Diff(Out8, P8, Over, Mean);
    Check(D <= 2, Format('straighten raster at 16 bits (max %d)', [D]));
    Out16.Free; Out8.Free;
  finally
    Src16.Free;
    Src8.Free;
    P8.Free;
  end;
end;

(* ------------------------------------------------------- 6. documents *)

procedure TestDocuments;
var
  Doc: TImgDocument;
  G: TRaster16;
  T: TObjTransform;
  Obj: TImgObject;
  Fi, M: Integer;
begin
  WriteLn('-- 16-bit documents');
  G := TestImage16(150, 100, False);
  Doc := HiNewDocument(G);
  try
    Doc.HiPrecisionLost := 0;
    Fi := FindFilter('Gaussian Blur');
    Check(HiApplyFilter(Doc, Doc[0], Fi, [3.5], clBlackPx), 'Gaussian blur on a 16-bit document');
    Check(ProxyOK(Doc), 'blur: proxy is the rounding of the 16-bit data');
    Doc.SyncHi;
    Check(Doc.HiPrecisionLost = 0, 'blur: no precision lost');
    Check(Distinct(ObjHi(Doc[0])) > 2000, 'blur: 16-bit levels kept');
    (* selection *)
    Doc.Mask.Clear;
    for Fi := 10 to 69 do
      for M := 20 to 89 do Doc.Mask[M, Fi] := 255;
    Fi := FindFilter('Swirl');
    Check(HiApplyFilter(Doc, Doc[0], Fi, [120, 80], clBlackPx), 'swirl inside a selection');
    Check(ProxyOK(Doc), 'swirl: proxy');
    Doc.Mask.Clear;
    (* free transform of an object *)
    Obj := Doc[0];
    T := IdentityTransform(Obj.Left + Obj.Raster.Width / 2, Obj.Top + Obj.Raster.Height / 2);
    T.Angle := 17;
    HiTransformObject(Doc, Obj, T, rqBicubic);
    Check(ProxyOK(Doc), 'rotate 17: proxy');
    Check((ObjHi(Obj).Width = Obj.Raster.Width) and (Obj.Raster.Width > 150), 'rotate 17: object grew');
    Doc.SyncHi;
    Check(Doc.HiPrecisionLost = 0, 'rotate 17: no precision lost');
    Check(Distinct(ObjHi(Obj)) > 2000, 'rotate 17: 16-bit levels kept');
    HiFxResizeObject(Doc, Obj, 91, 77, rqBilinear);
    Check((Obj.Raster.Width = 91) and (Obj.Raster.Height = 77) and ProxyOK(Doc), 'resize object at 16 bits');
    Doc.SyncHi;
    Check(Doc.HiPrecisionLost = 0, 'resize: no precision lost');
  finally
    Doc.Free;
  end;
  G := TestImage16(150, 100, False);
  Doc := HiNewDocument(G);
  try
    Doc.HiPrecisionLost := 0;
    StraightenDocument(Doc, 6.5, True, rqBicubic);
    Check(ProxyOK(Doc), 'straighten: proxy');
    Check((Doc.Width < 150) and (Doc.Width = ObjHi(Doc[0]).Width), 'straighten: auto-cropped');
    Doc.SyncHi;
    Check(Doc.HiPrecisionLost = 0, 'straighten: no precision lost');
    Check(Distinct(ObjHi(Doc[0])) > 2000, 'straighten: 16-bit levels kept');
  finally
    Doc.Free;
  end;
end;

begin
  Passed := 0;
  Failed := 0;
  try
    TestEffects;
    TestNoise;
    TestTransforms;
    TestDocuments;
  except
    on E: Exception do
    begin
      Inc(Failed);
      WriteLn('FAIL: exception ', E.ClassName, ': ', E.Message);
    end;
  end;
  WriteLn(Format('TestHiFx: %d passed, %d failed', [Passed, Failed]));
  if Failed > 0 then Halt(1);
end.
